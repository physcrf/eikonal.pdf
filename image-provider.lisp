;;;; PDF 作为 IMAGE-OBJECT 的屏幕 provider（IMG-R3）。
;;;;
;;;; eikonal.image 只认识 :PDF format / 页号 / export spec；屏幕栅格化与页尺寸
;;;; 留在本包（可选依赖）。没加载 eikonal.pdf 时文档里的 PDF 对象仍可保存/导出，
;;;; 只是屏幕画占位并写明原因。
(cl:in-package #:pdf)

(defvar *pdf-image-provider-size-cache* (make-hash-table :test #'equal)
  "PDF 路径+mtime+size+page+dpi → (WIDTH . HEIGHT)；避免每次排版都重开文件。")

(defun %image-provider-path (object)
  (or (eikonal.image:image-object-resolved-source object)
      (let ((source (eikonal.image:image-object-source object)))
        (and (stringp source)
             (merge-pathnames (pathname source) *default-pathname-defaults*)))))

(defun %pdf-image-provider-key (object)
  (let ((path (%image-provider-path object)))
    (and path
         (list (namestring path)
               (ignore-errors (file-write-date path))
               (ignore-errors (with-open-file (in path :element-type '(unsigned-byte 8))
                                (file-length in)))
               (eikonal.image:image-object-page object)
               (eikonal.image:image-object-dpi object)))))

(defun pdf-image-object-intrinsic-size (object)
  "OBJECT 那一页在 IMAGE-OBJECT-DPI 下的像素尺寸；缺文件/后端给 NIL。"
  (let* ((path (%image-provider-path object))
         (key (%pdf-image-provider-key object))
         (cached (and key (gethash key *pdf-image-provider-size-cache*))))
    (cond
      (cached (values (car cached) (cdr cached)))
      ((null path) (values nil nil))
      (t
       (handler-case
           (let* ((dpi (or (eikonal.image:image-object-dpi object) 96))
                  (document (pdf-open-document (pdf-require-backend) path))
                  (page (eikonal.image:image-object-page object)))
             (multiple-value-bind (points-wide points-high)
                 (pdf-page-size document page)
               (let* ((width (ceiling (* points-wide dpi) 72))
                      (height (ceiling (* points-high dpi) 72)))
                 (when key
                   (setf (gethash key *pdf-image-provider-size-cache*)
                         (cons width height)))
                 (values width height))))
         (error () (values nil nil)))))))

(defun pdf-image-object-pattern (object)
  "把 OBJECT 那一页栅格化成 CLIM pattern；失败让 IMAGE 记失败原因。"
  (let* ((path (%image-provider-path object))
         (dpi (or (eikonal.image:image-object-dpi object) 96))
         (number (eikonal.image:image-object-page object)))
    (unless path
      (error "PDF 对象没有路径"))
    (let* ((document (pdf-open-document (pdf-require-backend) path))
           (page (make-pdf-page document number :dpi dpi))
           (pattern (pdf-page-pattern page)))
      (unless pattern
        (error "PDF 第 ~d 页没有可用的 pattern：~a"
               number
               (or (ignore-errors (pdf-page-decode-error page)) "未知原因")))
      pattern)))

(defun pdf-image-object-export-spec (object)
  (list :format :pdf
        :source (eikonal.image:image-object-source object)
        :resolved (%image-provider-path object)
        :page (eikonal.image:image-object-page object)
        :dpi (eikonal.image:image-object-dpi object)
        :width (eikonal.image:image-object-width object)
        :max-width (eikonal.image:image-object-max-width object)
        :alt (eikonal.image:image-object-alt object)))

(defun pdf-image-object-edit-source (object &key page dpi)
  "编辑 PDF 对象的页号/DPI；返回 OBJECT。"
  (when page
    (setf (eikonal.image:image-object-page object) page))
  (when dpi
    (setf (eikonal.image:image-object-dpi object) dpi))
  (eikonal.image:refresh-image-object object)
  object)

(eikonal.image:register-image-format-provider
 :pdf
 :name "pdf"
 :package "eikonal.pdf"
 :intrinsic-size #'pdf-image-object-intrinsic-size
 :render-screen #'pdf-image-object-pattern
 :export-spec #'pdf-image-object-export-spec
 :edit-source #'pdf-image-object-edit-source)
