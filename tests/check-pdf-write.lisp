;;; 审计：最小 PDF 导出（T9b）。
;;;   sbcl --non-interactive --load tests/check-pdf-write.lisp
(cl:in-package #:cl-user)
(load (merge-pathnames "../../eikonal/dev/bootstrap.lisp" *load-truename*))
(handler-bind ((warning #'muffle-warning))
  (ql:quickload "eikonal.pdf" :silent t))
(load (merge-pathnames "test-support.lisp" *load-truename*))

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

(let* ((path (merge-pathnames "eikonal-card-sample.pdf"
                              (uiop:temporary-directory)))
       (card (eikonal.document:make-block
              :card (list (eikonal.document:make-text-run "card text"))))
       (document (eikonal.document:make-simple-document :nodes (list card)))
       (pages (pdf:write-text-pdf path document))
       (raw (with-open-file (in path :external-format :ascii)
              (let ((text (make-string (file-length in))))
                (read-sequence text in)
                text))))
  (unwind-protect
       (progn
         (check "卡片文档有页" (plusp pages))
         (check "PDF 里有卡片边框操作符" (search "re S" raw))
         (check "PDF 里仍有卡片文字（分盒输出）"
                (and (search "card" raw) (search "text" raw))))
    (ignore-errors (delete-file path))))

(let* ((path (merge-pathnames "eikonal-card.txt"
                              (uiop:temporary-directory)))
       (card (eikonal.document:make-block
              :card (list (eikonal.document:make-text-run "plain card"))))
       (document (eikonal.document:make-simple-document :nodes (list card))))
  (unwind-protect
       (progn
         (pdf:write-plain-text path document)
         (let ((raw (with-open-file (in path :external-format :utf-8)
                      (let ((text (make-string (file-length in))))
                        (read-sequence text in)
                        text))))
           (check "纯文本导出含卡片文字" (search "plain card" raw))
           (check "纯文本不含控制字符（黑方块来源）"
                  (every (lambda (char) (or (>= (char-code char) 32)
                                            (member char '(#\Newline #\Return #\Tab))))
                         raw))))
    (ignore-errors (delete-file path))))

(let* ((path (merge-pathnames "eikonal-card.svg"
                              (uiop:temporary-directory)))
       (card (eikonal.document:make-block
              :card (list (eikonal.document:make-text-run "svg <card>"))))
       (document (eikonal.document:make-simple-document :nodes (list card))))
  (unwind-protect
       (progn
         (pdf:write-svg path document)
         (let ((raw (with-open-file (in path :external-format :utf-8)
                      (let ((text (make-string (file-length in))))
                        (read-sequence text in)
                        text))))
           (check "SVG 有根元素" (search "<svg" raw))
           (check "SVG 有卡片边框" (search "<rect" raw))
           (check "SVG 文字已转义" (and (search "&lt;card&gt;" raw)
                                       (not (search "<card>" raw))))))
    (ignore-errors (delete-file path))))

(unless (report-audit :label "PDF 导出检查") (uiop:quit 1))
(format t "@@@ PDF-WRITE-OK~%")
(finish-output)
