;;; PDF-IMAGE：文档里的轻量 PDF 引用对象（不是查看器的 PDF-PAGE）。
;;;
;;; 只存 path/page/dpi；第一次度量或绘制时才打开 PDF、渲染那一页。这样 .eikon 页面
;;; 不需要 pdf 后端也能读回（缺后端时画占位），保存只写引用参数。
(cl:in-package #:pdf)

(defclass pdf-image ()
  ((path :initarg :path :reader pdf-image-path)
   (page :initarg :page :initform 1 :reader pdf-image-page)
   (dpi :initarg :dpi :initform 96 :reader pdf-image-dpi)
   (%page-object :initform nil :accessor %pdf-image-page-object)
   (%stamp :initform :none :accessor %pdf-image-stamp)
   (%error :initform nil :accessor pdf-image-error))
  (:documentation "A reference to one page of a PDF, drawn lazily."))

(defun make-pdf-image (path &key (page 1) (dpi 96))
  "造一个 PDF 引用对象；PATH 可以相对当前文档目录。"
  (make-instance 'pdf-image :path path :page page :dpi dpi))

(defun pdf-image (path &key (page 1) (dpi 96))
  "MAKE-PDF-IMAGE 的 Lisp 短构造器。

`MAKE-PDF-IMAGE` 仍是 Lisp 构造器，但不再是页面操作符：旧页面写 `make-pdf-image` 会得到占位，
读入时打一次退役告警；迁移脚本见 `tools/migrate-page-dialect.py`。
"
  (make-pdf-image path :page page :dpi dpi))

(defun pdf (path &key (page 1) (dpi 96))
  "页面写法 `(pdf PATH :page N :dpi D)` 的构造器；Lisp 侧仍可用 PDF-IMAGE。"
  (pdf-image path :page page :dpi dpi))

(defun pdf-image-stamp (object)
  (let ((path (ignore-errors (merge-pathnames
                              (pathname (pdf-image-path object))
                              *default-pathname-defaults*))))
    (and path
         (cons (ignore-errors (file-write-date path))
               (ignore-errors (with-open-file (in path :direction :input
                                                       :element-type '(unsigned-byte 8))
                                (file-length in)))))))

(defun pdf-image-resolved-path (object)
  (merge-pathnames (pathname (pdf-image-path object))
                   *default-pathname-defaults*))

(defun pdf-image-release-page (object)
  (when (%pdf-image-page-object object)
    (ignore-errors (pdf-page-release (%pdf-image-page-object object))))
  (setf (%pdf-image-page-object object) nil
        (%pdf-image-stamp object) :none)
  object)

(defun pdf-image-page-object (object)
  "Render/lazily fetch OBJECT's page; NIL when backend/file is unavailable."
  (let ((stamp (pdf-image-stamp object)))
    (unless (equal stamp (%pdf-image-stamp object))
      (pdf-image-release-page object)
      (setf (%pdf-image-stamp object) stamp))
    (unless (%pdf-image-page-object object)
      (handler-case
          (let* ((path (pdf-image-resolved-path object))
                 (document (pdf-open-document (pdf-require-backend) path)))
            (setf (%pdf-image-page-object object)
                  (make-pdf-page document (pdf-image-page object)
                                 :dpi (pdf-image-dpi object))
                  (pdf-image-error object) nil))
        (error (condition)
          (setf (pdf-image-error object) condition
                (%pdf-image-page-object object) nil))))
    (%pdf-image-page-object object)))

;;; ---------------------------------------------------------------------------
;;; inline object protocol
;;; ---------------------------------------------------------------------------

(defmethod api:inline-object-p ((object pdf-image)) t)

(defmethod api:inline-object-metrics ((object pdf-image) stream)
  (declare (ignore stream))
  (let ((page (pdf-image-page-object object)))
    (if page
        (api:inline-object-metrics page stream)
        (values 320 200 0))))

(defmethod api:inline-object-presentation-type ((object pdf-image))
  'pdf-image-type)

(defmethod api:draw-inline-object ((object pdf-image) stream x y ascent)
  (let ((page (pdf-image-page-object object)))
    (if page
        (api:draw-inline-object page stream x y ascent)
        (progn
          (eikonal.clim:draw-rectangle* stream x (- y ascent)
                                        (+ x 320) (+ y 200 (- ascent))
                                        :filled nil :ink eikonal.clim:+gray40+)
          (eikonal.clim:draw-text* stream
                                   (format nil "PDF ~a 第 ~d 页"
                                           (pdf-image-path object)
                                           (pdf-image-page object))
                                   (+ x 12) (+ y 18)
                                   :ink eikonal.clim:+gray20+)
          (when (pdf-image-error object)
            (eikonal.clim:draw-text* stream
                                     (princ-to-string (pdf-image-error object))
                                     (+ x 12) (+ y 40)
                                     :ink eikonal.clim:+red+))))))

(defmethod api:insert-document-object (buffer cursor (object pdf-image))
  (api:insert-nodes-at-cursor buffer cursor
                              (list (api:make-inline-object object)))
  :object)

(defmethod make-load-form ((object pdf-image) &optional environment)
  (declare (ignore environment))
  `(pdf
    ,(api:document-value-form (pdf-image-path object))
    :page ,(api:document-value-form (pdf-image-page object))
    :dpi ,(api:document-value-form (pdf-image-dpi object))))

(defmethod api:document-object-kind ((object pdf-image)) :pdf-image)

(defmethod api:document-object-display-text ((object pdf-image))
  "PDF 页在渲染文本里的样子（CM3 T5：显示投影，不是正文内容）。"
  (format nil "[pdf: ~a p~d]" (pdf-image-path object) (pdf-image-page object)))

(defmethod api:document-object-plain-text ((object pdf-image))
  "PDF 页不是文档正文文字：content 投影为空。"
  (declare (ignore object))
  "")

(eikonal.clim:define-presentation-type pdf-image-type ()
  :inherit-from t)

(api:register-document-object-kind :pdf-image :package "eikonal.pdf")

;; 包卸载时把对象类型摘掉；否则重建同名包会撞上旧 kind（见 EIKONAL.LINK 的 teardown）。
(api:register-package-lifecycle "pdf"
  :teardown (lambda (descriptor)
              (declare (ignore descriptor))
              (api:unregister-document-object-kind :pdf-image)
              (api:unregister-platform-provider :pdf-page)
              ;; 路径分派：摘掉 .pdf 的文件打开器。
              (eikonal.base:unregister-file-opener '("pdf"))
              ;; IMG-R3：摘掉 :PDF 屏幕 provider，避免包卸载后 image 还指向本包函数。
              (eikonal.image:unregister-image-format-provider :pdf)))

;;; `.eikon` 页面构造器登记（EF1 §3.6）。页面写 `(pdf …)`。
(eval-when (:load-toplevel :execute)
  (eikonal.page:define-page-operator 'pdf
                                     :provider :eikonal.pdf
                                     :documentation "造一个 PDF 页面图片对象。"))
