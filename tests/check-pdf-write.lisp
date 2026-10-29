;;; 审计：最小 PDF 导出（T9b）。
;;;   sbcl --non-interactive --load tests/check-pdf-write.lisp
(cl:in-package #:cl-user)
(load (merge-pathnames "../../eikonal/dev/bootstrap.lisp" *load-truename*))
(handler-bind ((warning #'muffle-warning))
  (ql:quickload "eikonal.pdf" :silent t))
(load (merge-pathnames "../../eikonal/dev/audits/audit-support.lisp"
                       *load-truename*))

(let* ((path (merge-pathnames "eikonal-t9b-sample.pdf"
                              (uiop:temporary-directory)))
       (document (eikonal.document:make-text-document
                  (format nil "line one~%line two~%~%line four")))
       (pages (pdf:write-text-pdf path document))
       (header (with-open-file (in path :element-type '(unsigned-byte 8))
                 (let ((bytes (make-array 5 :element-type '(unsigned-byte 8))))
                   (read-sequence bytes in)
                   (map 'string #'code-char bytes)))))
  (unwind-protect
       (progn
         (check "write-text-pdf 返回页数" (plusp pages))
         (check "导出的文件是 PDF" (string= "%PDF-" header))
         (check "导出文件非空"
                (with-open-file (in path :element-type '(unsigned-byte 8))
                  (plusp (file-length in)))))
    (ignore-errors (delete-file path))))

(unless (report-audit :label "PDF 导出检查") (uiop:quit 1))
(format t "@@@ PDF-WRITE-OK~%")
(finish-output)
