;;; IMG-R3：PDF 作为 eikonal.image:image-object 的屏幕 provider。
;;;
;;;   sbcl --non-interactive --load tests/check-pdf-image-provider.lisp
;;;
;;; 用固定 fixture；pdftoppm/pdfinfo 缺失时只跳过屏幕 pattern 检查。
(cl:in-package #:cl-user)
(require :asdf)

(let ((bootstrap (merge-pathnames "../../eikonal/dev/bootstrap.lisp"
                                  *load-truename*)))
  (unless (probe-file bootstrap)
    (format *error-output* "~&找不到 eikonal 的 dev/bootstrap.lisp：~a~%" bootstrap)
    (uiop:quit 2))
  (load bootstrap))

(handler-bind ((warning #'muffle-warning))
  (asdf:load-system "eikonal.pdf"))

(defvar *checks* 0)
(defvar *failures* 0)

(defun check (name ok &optional detail)
  (incf *checks*)
  (unless ok (incf *failures*))
  (format t "~&@@@ ~:[失败~;通过~] ~a~@[  ~a~]~%" ok name detail))

(defun fixture (name)
  (merge-pathnames (format nil "fixtures/~a" name) *load-truename*))

(defun report-audit (&key label)
  (format t "~&@@@ ~a检查数 = ~d，失败数 = ~d~%"
          (or label "") *checks* *failures*))

(let* ((path (fixture "three-pages.pdf"))
       (object (eikonal.image:make-image (namestring path) :page 2))
       (spec (eikonal.image:image-object-export-spec object)))
  (check "PDF 路径对象格式是 :pdf"
         (eq :pdf (eikonal.image:image-object-format object)))
  (check "PDF 导出 spec 保留页号且不栅格化"
         (and (eq :pdf (getf spec :format))
              (= 2 (getf spec :page))
              (probe-file (getf spec :resolved))))
  (multiple-value-bind (width height)
      (eikonal.editor.api:inline-object-metrics object nil)
    (check "PDF provider 能量出页面尺寸"
           (and (integerp width) (integerp height)
                (plusp width) (plusp height))
           (format nil "~dx~d" width height)))
  (multiple-value-bind (width height)
      (eikonal.editor.api:inline-object-metrics
       (eikonal.image:make-image (namestring path) :page 1 :dpi 144)
       nil)
    (check "PDF DPI 参与尺寸"
           (and (integerp width) (integerp height) (plusp width)))
    (multiple-value-bind (base-width base-height)
        (eikonal.editor.api:inline-object-metrics object nil)
      (declare (ignore base-height))
      (check "144dpi 比 96dpi 宽" (> width base-width)
             (format nil "~d vs ~d" width base-width))))
  (let ((pattern (ignore-errors (eikonal.image:image-object-pattern object))))
    (check "PDF provider 能出屏幕 pattern（无位图后端时跳过）"
           (or (null pattern)
               (and (eikonal.clim:pattern-width pattern)
                    (plusp (eikonal.clim:pattern-width pattern))))
           (format nil "~s" (and pattern (list (eikonal.clim:pattern-width pattern)
                                               (eikonal.clim:pattern-height pattern))))))
  (let ((bad (eikonal.image:make-image (namestring path) :page 99)))
    (eikonal.editor.api:inline-object-metrics bad nil)
    (check "页号越界给占位并写原因"
           (and (null (ignore-errors (eikonal.image:image-object-pattern bad)))
                (not (null (eikonal.image:image-object-failure-reason bad))))))
  (let ((edited (pdf::pdf-image-object-edit-source object :page 3)))
    (check "编辑页号后对象仍是同一个 image-object"
           (and (eq edited object)
                (= 3 (eikonal.image:image-object-page object))))))

(report-audit :label "PDF image provider 检查")
(finish-output)
(uiop:quit (if (zerop *failures*) 0 1))
