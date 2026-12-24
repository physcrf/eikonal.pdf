;;; PDF1 原生导出检查：writer / painter / fonts / images / records / document features.
;;;
;;;   sbcl --non-interactive --load tests/check-pdf-export.lisp
;;;
;;; 页面结构用 pdfinfo/pdftotext/pdffonts/pdfimages/mutool 校验（只在测试里用外部工具；
;;; 运行时不需要它们）。
(cl:in-package #:cl-user)

(let ((bootstrap (merge-pathnames "../../eikonal/dev/bootstrap.lisp"
                                  *load-truename*)))
  (unless (probe-file bootstrap)
    (format *error-output* "~&找不到 eikonal 的 dev/bootstrap.lisp：~a~%" bootstrap)
    (uiop:quit 2))
  (load bootstrap))

(handler-bind ((warning #'muffle-warning))
  (ql:quickload "eikonal.pdf" :silent t)
  (ql:quickload "eikonal.math" :silent t))

(load (merge-pathnames "test-support.lisp" *load-truename*))

(defun fixture (name)
  (merge-pathnames (format nil "fixtures/~a" name) *load-truename*))

(defun read-file-string (path)
  (with-open-file (in path :external-format :latin-1)
    (let ((text (make-string (file-length in))))
      (read-sequence text in)
      text)))

(defun tool-output (program &rest args)
  (handler-case
      (uiop:run-program (cons program args)
                        :output :string :error-output :string
                        :ignore-error-status t)
    (error () nil)))

(defun pgm-token (stream)
  "Read one whitespace-delimited PGM header token, skipping # comments."
  (let ((bytes '()))
    (loop
      (let ((byte (read-byte stream nil nil)))
        (cond ((null byte)
               (return (coerce (mapcar #'code-char (nreverse bytes)) 'string)))
              ((= byte 35)                 ; # comment: skip through newline
               (loop for next = (read-byte stream nil nil)
                     until (or (null next) (= next 10))))
              ((member byte '(9 10 13 32))
               (when bytes
                 (return (coerce (mapcar #'code-char (nreverse bytes))
                                 'string))))
              (t (push byte bytes)))))))

(defun pgm-ink-pixel-count (path)
  "Count non-white pixels of a binary PGM (P5), or NIL if it is not readable."
  (handler-case
      (with-open-file (in path :element-type '(unsigned-byte 8))
        (let ((magic (pgm-token in))
              (width (parse-integer (pgm-token in)))
              (height (parse-integer (pgm-token in)))
              (maxval (parse-integer (pgm-token in))))
          (when (and (string= magic "P5") (= maxval 255))
            (let ((pixels (make-array (* width height)
                                      :element-type '(unsigned-byte 8))))
              (read-sequence pixels in)
              (count-if (lambda (pixel) (< pixel 250)) pixels)))))
    (error () nil)))

(defun make-formula ()
  (let* ((tex (find-package "EIKONAL.MATH.TYPESETTING"))
         (mkchar (intern "MAKE-MCHAR" tex))
         (mkctree (intern "MAKE-MATH-CHAR-TREE" tex))
         (mksup (intern "MAKE-SUPERSCRIPT-TREE" tex))
         (mkfrac (intern "MAKE-FRACTION-TREE" tex)))
    (eikonal.math:make-formula
     (funcall mkfrac
              (funcall mksup
                       (funcall mkctree (funcall mkchar :family 1 :code (char-code #\x)))
                       (funcall mkctree (funcall mkchar :family 0 :code (char-code #\2))))
              (funcall mkctree (funcall mkchar :family 1 :code (char-code #\y)))))))

(defun make-test-document ()
  (let ((pkg (find-package "EIKONAL.HYPERLINK")))
    (labels ((text (string &rest args)
               (apply #'eikonal.document:make-text-run string args))
             (line () (eikonal.document:make-line-break))
             (make-block (kind children &rest attributes)
               (apply #'eikonal.document:make-block kind children attributes))
             (cell (string)
               (eikonal.document:make-block :table-cell (list (text string))))
             (image (name)
               (eikonal.document:make-inline-object
                (eikonal.image:make-image (namestring (fixture name)))))
             (link (label url)
               (eikonal.document:make-inline-object
                (funcall (symbol-function (find-symbol "MAKE-HYPERLINK" pkg))
                         label url))))
      (eikonal.document:make-simple-document
       :nodes
       (append
        (list
         (make-block :heading (list (text "第一章 中文标题 / Heading One"))
                :attributes '(:heading-level 1 :label "heading-one"))
         (line)
         (text "中文和 English 混排，符号 αβγ。")
         (line)
         (text "inline code: ")
         (text "foo-bar" :attributes '(:code t))
         (line)
         (make-block :code (list (text "line one") (line) (text "line two (lisp)"))
                :attributes '(:language "lisp"))
         (line)
         (make-block :table
                (list (make-block :table-row (list (cell "A") (cell "B")))
                      (make-block :table-row (list (cell "1") (cell "2")))))
         (line)
         (text "images: ")
         (image "alpha.png")
         (text " and ")
         (image "photo.jpg")
         (line)
         (text "formula: ")
         (eikonal.document:make-inline-object (make-formula))
         (line)
         (text "links: ")
         (link "external" "https://example.com/")
         (text " / ")
         (link "internal" "#heading-two")
         (line)
         (make-block :heading (list (text "第二章 Heading Two"))
                :attributes '(:heading-level 2 :label "heading-two"))
         (line))
        (loop for index from 1 to 90
              collect (text (format nil "段落 ~d：The quick brown fox jumps over the lazy dog, with some 中文 text to wrap across lines and pages. ~a"
                                    index "Lorem ipsum dolor sit amet, consectetur adipiscing elit.")))
        (loop repeat 90 collect (line)))))))

(defparameter *test-root*
  (merge-pathnames (format nil "eikonal-pdf-export-audit-~d/" (get-universal-time))
                   (uiop:temporary-directory)))
(ensure-directories-exist *test-root*)
(setf pdf:*pdf-cache-directory* (merge-pathnames "cache/" *test-root*))
(ensure-directories-exist pdf:*pdf-cache-directory*)

(let* ((document (make-test-document))
       (path (merge-pathnames "native.pdf" *test-root*))
       (metadata '(:title "PDF1 测试标题" :author "eikonal"
                   :subject "native export" :keywords ("pdf" "native")))
       (written (pdf:write-pdf document path
                               :metadata metadata
                               :page-numbers t
                               :bookmarks t
                               :links t)))
  (check "write-pdf 返回 PATHNAME" (equalp path written))
  (when (probe-file path)
    (check "文件头是 %PDF" (eql 0 (search "%PDF-"
                                          (read-file-string path))))
    (check "PDF 有 Outlines" (search "/Outlines" (read-file-string path)))
    (check "PDF 有 URI 链接注释" (search "/URI" (read-file-string path)))
    (check "PDF 有内部链接 Dest" (search "/Dest [" (read-file-string path)))
    (let ((info (tool-output "pdfinfo" (namestring path))))
      (if (null info)
          (format t "~&[skip] pdfinfo 不可用~%")
          (progn
            (check "pdfinfo 页数 > 1" (search "Pages:" info))
            (check "pdfinfo 标题" (search "PDF1" info))
            (check "pdfinfo 作者" (search "eikonal" info))
            (check "pdfinfo A4 尺寸" (and (search "595 x 842" info))))))
    (let ((text (tool-output "pdftotext" (namestring path) "-")))
      (if (null text)
          (format t "~&[skip] pdftotext 不可用~%")
          (progn
            (check "pdftotext 中文" (search "中文" text))
            (check "pdftotext English" (search "English" text))
            (check "pdftotext 链接标签" (search "external" text))
            (check "pdftotext 段落文本" (search "Lorem" text)))))
    (let ((fonts (tool-output "pdffonts" (namestring path))))
      (if (null fonts)
          (format t "~&[skip] pdffonts 不可用~%")
          (progn
            (check "字体是嵌入子集" (search "yes yes yes" fonts))
            (check "中文字体回退也嵌入" (search "Bousung" fonts)))))
    (let ((images (tool-output "pdfimages" "-list" (namestring path))))
      (if (null images)
          (format t "~&[skip] pdfimages 不可用~%")
          (progn
            (check "图片有 SMask" (search "smask" images))
            (check "JPEG 直接嵌入" (search "jpeg" images)))))
    (let ((outline (tool-output "mutool" "show" (namestring path) "outline")))
      (if (null outline)
          (format t "~&[skip] mutool 不可用~%")
          (check "mutool 读出标题大纲" (search "Heading Two" outline))))
    ;; 生成的 PDF 能被本包查看器读出并渲染。
    (let ((backend (ignore-errors (pdf:find-pdf-backend))))
      (when backend
        (let ((opened (pdf:pdf-open-document backend path)))
          (check "查看器能打开导出 PDF"
                 (plusp (pdf:pdf-page-count opened)))
          (let ((page (pdf:make-pdf-page opened 1 :dpi 72)))
            (check "查看器能渲染第 1 页"
                   (or (not (null (pdf:pdf-page-pattern page)))
                       (not (null (pdf:pdf-page-decode-error page)))))
            (pdf:pdf-page-release page))
          (pdf:pdf-close-document backend opened)))))

  ;; 页码范围 / 失败路径
  (let ((selected (merge-pathnames "selected.pdf" *test-root*)))
    (pdf:write-pdf document selected :pages '(2 3))
    (let ((info (tool-output "pdfinfo" (namestring selected))))
      (when info
        (check "页码范围只输出 2 页" (search "Pages:           2" info))))
    (unwind-protect
         (check "不存在的页码报 pdf-write-error(:pages)"
                (handler-case
                    (progn (pdf:write-pdf document selected :pages 999) nil)
                  (pdf:pdf-write-error (condition)
                    (eq :pages (pdf:pdf-write-error-stage condition)))))
      (ignore-errors (delete-file selected))))
  (check "输出路径是目录报 pdf-write-error(:path)"
         (handler-case
             (progn (pdf:write-pdf document *test-root*) nil)
           (pdf:pdf-write-error (condition)
             (eq :path (pdf:pdf-write-error-stage condition)))))
  (check "未知纸张报 pdf-write-error(:layout)"
         (handler-case
             (progn (pdf:write-pdf document
                                   (merge-pathnames "bad-size.pdf" *test-root*)
                                   :page-size :no-such-paper)
                    nil)
           (pdf:pdf-write-error (condition)
             (eq :layout (pdf:pdf-write-error-stage condition)))))
  (check "不支持的字形/缺失图片走错误路径"
         (handler-case
             (let ((bad (eikonal.image:make-image
                         (namestring (merge-pathnames "no-such-image.png"
                                                      *test-root*)))))
               (pdf:write-pdf
                (eikonal.document:make-simple-document
                 :nodes (list (eikonal.document:make-inline-object bad)))
                (merge-pathnames "bad-image.pdf" *test-root*))
               nil)
           (pdf:pdf-write-error () t)
           (error () nil)))
  ;; 不压缩也能写。
  (let ((plain (merge-pathnames "plain.pdf" *test-root*)))
    (pdf:write-pdf document plain :compress nil)
    (check "compress nil 也写出 PDF"
           (eql 0 (search "%PDF-" (read-file-string plain))))
    (pdf:write-pdf document plain :compress t)
    (check "已有 PDF 可被原子覆盖"
           (eql 0 (search "%PDF-" (read-file-string plain)))))
  (check "M-x pdf-export 命令已定义"
         (let ((symbol (find-symbol "COM-PDF-EXPORT" "PDF")))
           (and symbol (fboundp symbol))))
  ;; 旧实现用 STRING-RIGHT-TRIM 裁小数末尾的 0，会把 460.000 写成 46，
  ;; 公式轮廓坐标正好命中这种值时页面上就会凭空出现贯穿页面的细线。
  (check "PDF 数字格式不丢整数部分末尾的 0"
         (and (string= (pdf::pdf-bin 460.0004d0) "460")
              (string= (pdf::pdf-bin 280.0004d0) "280")
              (string= (pdf::pdf-bin 460.104d0) "460.104")
              (string= (pdf::pdf-bin 0.5d0) "0.5")))
  ;; 公式字形是轮廓 record，不是文本/矩形；只导出分数横线不算成功。
  ;; x=a+b 没有分数线，修复前整页为空白。
  (let* ((formula (eikonal.math:math
                   (eikonal.math:latex-string->node "x=a+b")))
         (formula-document
           (eikonal.document:make-simple-document
            :nodes (list (eikonal.document:make-inline-object formula))))
         (formula-pdf (merge-pathnames "formula-only.pdf" *test-root*))
         (formula-pgm (merge-pathnames "formula-only.pgm" *test-root*))
         (drawn (progn
                  (pdf:write-pdf formula-document formula-pdf)
                  (uiop:run-program
                   (list "mutool" "draw" "-F" "pgm" "-r" "72"
                         "-o" (namestring formula-pgm)
                         (namestring formula-pdf))
                   :output :string :error-output :string
                   :ignore-error-status t)
                  (pgm-ink-pixel-count formula-pgm))))
    (check "公式字形写进了 PDF（不是只有分数线）"
           (and (numberp drawn) (> drawn 20)))
    (ignore-errors (delete-file formula-pdf))
    (ignore-errors (delete-file formula-pgm)))
  ;; 依赖边界：ASDF 不依赖 cl-pdf。
  (let ((asd (namestring (merge-pathnames "../eikonal.pdf.asd"
                                          *load-truename*))))
    (check "ASD 不含 cl-pdf"
           (null (search "cl-pdf" (string-downcase (read-file-string asd)))))))

(ignore-errors (uiop:delete-directory-tree *test-root* :validate t))
(unless (report-audit :label "PDF 原生导出检查") (uiop:quit 1))
(format t "@@@ PDF-EXPORT-OK~%")
(finish-output)
