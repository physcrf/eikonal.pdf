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

(defun %pdf-frame-ops (layout page &key (margin 48))
  "卡片/表格/代码块的边框：在文本之前画，PDF 里也有框（DO1.5）。"
  (let ((out (make-string-output-stream))
        (y0 (api:page-y0 page))
        (y1 (eikonal.typesetting:page-y1 page)))
    (format out "0.80 0.80 0.80 RG 1 w~%")
    (eikonal.typesetting:map-box-tree
     layout
     (lambda (box x y line)
       (declare (ignore line))
       (when (and (typep box 'eikonal.typesetting:block-box)
                  (member (eikonal.typesetting:block-box-kind box) '(:card :table :code))
                  (< y y1)
                  (< y0 (+ y (api:box-height box) (api:box-depth box))))
         (let* ((height (+ (api:box-height box) (api:box-depth box)))
                (bottom (- 792 margin y height)))
           (format out "~,2f ~,2f ~,2f ~,2f re S~%"
                   (+ margin x) bottom (api:box-width box) height)))))
    (get-output-stream-string out)))

(defun %pdf-content (layout page &key (margin 48))
  "把一页的 line-box/text-box 变成 PDF 文本操作符。"
  (let ((out (make-string-output-stream))
        (y-offset (api:page-y0 page)))
    (write-string (%pdf-frame-ops layout page :margin margin) out)
    (format out "BT /F1 12 Tf~%")
    ;; 递归取文字盒：卡片/表格里的文字是嵌套块，不能只看行盒的直接子盒。
    (eikonal.typesetting:map-box-tree
     layout
     (lambda (box x y line)
       (declare (ignore line))
       (when (and (typep box 'api:text-box)
                  (<= y-offset y (eikonal.typesetting:page-y1 page)))
         (let ((pdf-x (+ margin x))
               (pdf-y (- 792 margin
                         (- (+ y (api:box-height box)) y-offset))))
           (format out "1 0 0 1 ~,2f ~,2f Tm (~a) Tj~%"
                   pdf-x pdf-y (%pdf-escape (api:text-box-string box)))))))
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


(defun write-plain-text (path document &key (width 80))
  "把 DOCUMENT 排成纯文本写 PATH；块盒只出文字，不出框/黑方块（DO1.5）。"
  (let* ((metrics (eikonal.typesetting:make-fixed-metrics))
         (layout (api:typeset-document document metrics :width width))
         (texts (make-hash-table :test #'eq))
         (order '()))
    (eikonal.typesetting:map-box-tree
     layout
     (lambda (box x y line)
       (declare (ignore y))
       (when (and line (typep box 'api:text-box))
         (unless (gethash line texts)
           (push line order))
         (push (cons (api:box-x box) (api:text-box-string box))
               (gethash line texts)))))
    (with-open-file (out path :direction :output :if-exists :supersede
                              :external-format :utf-8)
      (dolist (line (nreverse order))
        (let ((boxes (sort (copy-list (gethash line texts)) #'< :key #'car)))
          (format out "~a~%"
                  (string-right-trim
                   " "
                   (with-output-to-string (text)
                     (dolist (box boxes)
                       (write-string (cdr box) text))))))))
    path))


(defun %xml-escape (string)
  (with-output-to-string (out)
    (loop for char across string
          do (case char
               (#\& (write-string "&amp;" out))
               (#\< (write-string "&lt;" out))
               (#\> (write-string "&gt;" out))
               (#\" (write-string "&quot;" out))
               (t (write-char char out))))))

(defun write-svg (path document &key (width 516) (margin 24))
  "把 DOCUMENT 排成简单 SVG：块盒画矩形边框，text-box 画 <text>（DO1.5）。"
  (let* ((metrics (eikonal.typesetting:make-fixed-metrics))
         (layout (api:typeset-document document metrics :width width))
         (height (+ (eikonal.typesetting:layout-height layout) (* 2 margin))))
    (with-open-file (out path :direction :output :if-exists :supersede
                              :external-format :utf-8)
      (format out "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"~d\" height=\"~,1f\" viewBox=\"0 0 ~d ~,1f\">~%"
              (+ width (* 2 margin)) height (+ width (* 2 margin)) height)
      (format out "<rect width=\"100%\" height=\"100%\" fill=\"white\"/>~%")
      (eikonal.typesetting:map-box-tree
       layout
       (lambda (box x y line)
         (declare (ignore line))
         (cond
           ((and (typep box 'eikonal.typesetting:block-box)
                 (member (eikonal.typesetting:block-box-kind box)
                         '(:card :table :code)))
            (format out "<rect x=\"~,2f\" y=\"~,2f\" width=\"~,2f\" height=\"~,2f\" fill=\"none\" stroke=\"#cccccc\"/>~%"
                    (+ margin x) (+ margin y)
                    (api:box-width box)
                    (+ (api:box-height box) (api:box-depth box))))
           ((typep box 'api:text-box)
            (format out "<text x=\"~,2f\" y=\"~,2f\" font-family=\"monospace\" font-size=\"12\">~a</text>~%"
                    (+ margin x) (+ margin y (api:box-height box))
                    (%xml-escape (api:text-box-string box)))))))
      (format out "</svg>~%"))
    path))
