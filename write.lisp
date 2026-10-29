;;;; 最小 PDF 导出：document -> typeset 分页 -> 文本 PDF。
;;;;
;;;; 只支持 Helvetica 文本；用于 T9b 的 `.eikon` 页面示例与回归，不替代查看器。
(cl:in-package #:pdf)

(defun %pdf-escape (string)
  (with-output-to-string (out)
    (loop for char across string
          do (case char
               (#\\ (write-string "\\\\" out))
               (#\( (write-string "\\(" out))
               (#\) (write-string "\\)" out))
               (t (write-char (if (< (char-code char) 128) char #\?) out))))))

(defun %pdf-content (layout page &key (margin 48))
  "把一页的 line-box/text-box 变成 PDF 文本操作符。"
  (let ((out (make-string-output-stream))
        (y-offset (api:page-y0 page)))
    (format out "BT /F1 12 Tf~%")
    (loop for line-index from (api:page-start-line page)
            below (api:page-end-line page)
          for line = (aref (api:layout-lines layout) line-index)
          do (dolist (box (api:line-box-boxes line))
               (when (typep box 'api:text-box)
                 (let ((x (+ margin (api:box-x box)))
                       (y (- 792 margin
                             (- (+ (api:line-box-y line)
                                   (api:line-box-ascent line))
                                y-offset))))
                   (format out "1 0 0 1 ~,2f ~,2f Tm (~a) Tj~%"
                           x y (%pdf-escape (api:text-box-string box)))))))
    (format out "ET~%")
    (get-output-stream-string out)))

(defun write-text-pdf (path document &key (page-height 792) (width 516))
  "把 DOCUMENT 排成固定度量文本并写 PATH；返回页数。"
  (let* ((metrics (eikonal.typesetting:make-fixed-metrics))
         (layout (api:typeset-document document metrics :width width))
         (pages (api:paginate layout page-height))
         (page-count (length pages))
         (max-id (+ 4 (* 2 page-count)))
         (offsets (make-array (1+ max-id) :initial-element 0)))
    (with-open-file (out path :direction :output :if-exists :supersede
                              :external-format :ascii)
      (labels ((object (id body)
                 (setf (aref offsets id) (file-position out))
                 (format out "~d 0 obj~%~a~%endobj~%" id body)))
        (format out "%PDF-1.4~%")
        (object 1 "<< /Type /Catalog /Pages 2 0 R >>")
        (object 2
                (format nil "<< /Type /Pages /Kids [~{~d 0 R~^ ~}] /Count ~d >>"
                        (loop for i below page-count collect (+ 4 (* 2 i)))
                        page-count))
        (object 3
                "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        (loop for page in pages
              for i from 0
              for page-id = (+ 4 (* 2 i))
              for content-id = (1+ page-id)
              do (object page-id
                         (format nil
                                 "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents ~d 0 R >>"
                                 content-id))
                 (let ((content (%pdf-content layout page)))
                   (object content-id
                           (format nil "<< /Length ~d >>~%stream~%~a~%endstream"
                                   (length content) content))))
        (let ((xref (file-position out)))
          (format out "xref~%0 ~d~%0000000000 65535 f~%" (1+ max-id))
          (loop for id from 1 to max-id
                do (format out "~10,'0d 00000 n~%" (aref offsets id)))
          (format out "trailer~%<< /Size ~d /Root 1 0 R >>~%startxref~%~d~%%%%EOF~%"
                  (1+ max-id) xref))))
    page-count))
