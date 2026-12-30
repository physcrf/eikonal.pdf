;;; eikonal.pdf audit.
;;;
;;;   sbcl --non-interactive --load tests/check-pdf.lisp
;;;
;;; The fixtures are fixed PDFs; no TeX is needed.  pdftoppm/pdfinfo (or
;;; mutool) must be installed because the backend is external by design.
(cl:in-package #:cl-user)

(let ((bootstrap (merge-pathnames "../../eikonal/dev/bootstrap.lisp"
                                  *load-truename*)))
  (unless (probe-file bootstrap)
    (format *error-output*
            "~&找不到 eikonal 的 dev/bootstrap.lisp：~a~%~
             请把 eikonal.pdf 放在 eikonal checkout 同级。~%"
            bootstrap)
    (uiop:quit 2))
  (load bootstrap))

(handler-bind ((warning #'muffle-warning))
  (asdf:load-system "eikonal.pdf"))

(load (merge-pathnames "test-support.lisp"
                            (uiop:pathname-directory-pathname *load-truename*)))

(defun buffer-elements (buffer)
  "BUFFER 的页面元素：字符串、`:line` 与对象，按节点顺序（与 INSERT-DOCUMENT 同一套）。"
  (loop for index below (eikonal.document:document-node-count buffer)
        for node = (eikonal.document:document-node-at buffer index)
        for kind = (eikonal.document:node-kind node)
        collect (case kind
                  (:text (eikonal.document:node-text node))
                  (:line-break :line)
                  (:inline-object (eikonal.document:node-object node))
                  (t (eikonal.document:node-plain-text node)))))

(defun fixture (name)
  (merge-pathnames (format nil "fixtures/~a" name) *load-truename*))

(defun copy-bytes (source destination)
  (with-open-file (in source :element-type '(unsigned-byte 8))
    (with-open-file (out destination :direction :output
                                    :if-exists :supersede
                                    :if-does-not-exist :create
                                    :element-type '(unsigned-byte 8))
      (let ((buffer (make-array 8192 :element-type '(unsigned-byte 8))))
        (loop for count = (read-sequence buffer in)
              while (plusp count)
              do (write-sequence buffer out :end count)))))
  destination)

(defun write-bytes (path count)
  (ensure-directories-exist path)
  (with-open-file (out path :direction :output
                            :if-exists :supersede
                            :element-type '(unsigned-byte 8))
    (write-sequence (make-array count :element-type '(unsigned-byte 8)
                                     :initial-element 42)
                    out))
  path)

(defparameter *test-root*
  (merge-pathnames (format nil "eikonal-pdf-audit-~d/" (get-universal-time))
                   (uiop:temporary-directory)))

(defparameter *cache-root* (merge-pathnames "cache/" *test-root*))

(setf pdf:*pdf-cache-directory* *cache-root*)
(ensure-directories-exist (merge-pathnames "marker" *cache-root*))

(let ((backend (pdf:find-pdf-backend)))
  (check "找到外部 PDF 后端" (not (null backend))
         (and backend (pdf:pdf-backend-name backend)))
  (when backend
    (check "优先使用 pdftoppm" (string= "pdftoppm" (pdf:pdf-backend-name backend))))

  (when backend
    ;; ---------------------------------------------------------------------
    ;; Metadata / page count
    ;; ---------------------------------------------------------------------
    (let ((one (pdf:pdf-open-document backend (fixture "one-page.pdf")))
          (three (pdf:pdf-open-document backend (fixture "three-pages.pdf"))))
      (check "one-page 页数" (= 1 (pdf:pdf-page-count one)))
      (check "three-pages 页数" (= 3 (pdf:pdf-page-count three)))
      (multiple-value-bind (width height) (pdf:pdf-page-size one 1)
        (check "页面尺寸（pt）" (and (= 432 width) (= 576 height))
               (format nil "~ax~a" width height)))
      (multiple-value-bind (width height) (pdf:pdf-page-size three 1)
        (check "letter 页面尺寸（pt）" (and (= 612 width) (= 792 height))
               (format nil "~ax~a" width height)))

      ;; -------------------------------------------------------------------
      ;; Rendering / cache
      ;; -------------------------------------------------------------------
      (let* ((before (pdf:pdf-cli-backend-render-count backend))
             (page (pdf:make-pdf-page one 1 :dpi 96))
             (after-first (pdf:pdf-cli-backend-render-count backend))
             (path (pdf:pdf-page-png-path one 1 96)))
        (check "第一次渲染调用一次后端" (= (1+ before) after-first)
               (format nil "~d -> ~d" before after-first))
        (check "PNG 已写入缓存" (pdf:pdf-png-file-p path) (namestring path))
        (multiple-value-bind (width height) (pdf:pdf-png-dimensions path)
          (check "PNG 尺寸符合 DPI" (and (= 576 width) (= 768 height))
                 (format nil "~ax~a" width height)))
        (check "page 的 metrics 来自 PNG"
               (multiple-value-bind (width height)
                   (eikonal.editor.api:inline-object-metrics page nil)
                 (and (= width (pdf:pdf-page-width page))
                      (= height (pdf:pdf-page-height page)))))
        (let ((again (pdf:make-pdf-page one 1 :dpi 96)))
          (declare (ignore again))
          (check "缓存命中不重复调用后端"
                 (= after-first (pdf:pdf-cli-backend-render-count backend))
                 (format nil "~d -> ~d" after-first
                         (pdf:pdf-cli-backend-render-count backend))))

        (let ((pdf:*pdf-max-page-pixels* 1))
          (handler-case
              (progn (pdf:make-pdf-page one 1 :dpi 96)
                     (check "像素上限拒绝巨页" nil))
            (pdf:pdf-render-error ()
              (check "像素上限拒绝巨页" t))
            (error (condition)
              (check "像素上限拒绝巨页" nil (princ-to-string condition)))))

        ;; A page cache file that is not a PNG must not be trusted.
        (pdf:pdf-clear-page-cache one 1 96)
        (check "清缓存后文件消失" (not (probe-file path)))
        (let ((replacement (pdf:make-pdf-page one 1 :dpi 96)))
          (declare (ignore replacement))
          (check "清缓存后会重新渲染"
                 (> (pdf:pdf-cli-backend-render-count backend) after-first))))

      ;; -------------------------------------------------------------------
      ;; Page object / pattern
      ;; -------------------------------------------------------------------
      (handler-case (asdf:load-system "eikonal.clim.bitmaps")
        (error () nil))
      (let ((page (pdf:make-pdf-page one 1 :dpi 72)))
        (check "inline-object-p" (eikonal.editor.api:inline-object-p page))
        (check "page 记录页码与 DPI"
               (and (= 1 (pdf:pdf-page-number page))
                    (= 72 (pdf:pdf-page-dpi page))))
        (let ((pattern (pdf:pdf-page-pattern page)))
          (check "页面解码成 pattern 或记录失败原因"
                 (or (not (null pattern))
                     (not (null (pdf:pdf-page-decode-error page))))
                 (if pattern
                     (format nil "~ax~a"
                             (eikonal.clim:pattern-width pattern)
                             (eikonal.clim:pattern-height pattern))
                     (princ-to-string (pdf:pdf-page-decode-error page)))))
        (pdf:pdf-page-release page)
        (check "release 清掉解码尝试"
               (not (pdf::%pdf-page-pattern-tried-p page))))

      ;; -------------------------------------------------------------------
      ;; Buffer / paging
      ;; -------------------------------------------------------------------
      (let ((buffer (pdf:pdf-make-buffer three :frame nil)))
        (check "缓冲区名带 PDF 文件名"
               (string= "*PDF: three-pages.pdf*"
                        (eikonal.editor.api:buffer-name buffer)))
        (check "缓冲区是 pdf-mode"
               (eq (eikonal.editor.api:buffer-mode buffer) pdf:pdf-mode))
        (check "缓冲区只读" (eikonal.editor.api:buffer-read-only-p buffer))
        (let ((elements (buffer-elements buffer)))
          (check "缓冲区是 header + 一页对象"
                 (and (= 2 (1+ (count :line elements)))
                      (string= "three-pages.pdf  第 1/3 页  100%（96 DPI）"
                               (eikonal.editor.api:buffer-line-string buffer 0))
                      (= 1 (count-if (lambda (e) (typep e 'pdf:pdf-page)) elements))
                      (typep (pdf:pdf-buffer-page buffer) 'pdf:pdf-page)))
          (check "页面对象就是缓冲区第 1 行的元素"
                 (eq (pdf:pdf-buffer-page buffer)
                     (find-if (lambda (e) (typep e 'pdf:pdf-page)) elements))))

        (check "初始页号 1" (= 1 (pdf:pdf-buffer-page-number buffer)))
        (pdf:pdf-show-page buffer 2 :message nil :refresh nil)
        (let ((elements (buffer-elements buffer)))
          (check "翻页后仍只有一个页面对象"
                 (and (= 2 (pdf:pdf-buffer-page-number buffer))
                      (= 2 (1+ (count :line elements)))
                      (= 1 (count-if (lambda (e) (typep e 'pdf:pdf-page)) elements)))))
        (check "翻页后 header 更新"
               (search "第 2/3 页" (eikonal.editor.api:buffer-line-string buffer 0)))
        (check "翻页保留只读"
               (eikonal.editor.api:buffer-read-only-p buffer))

        (pdf:pdf-zoom-in buffer)
        (check "放大到下一档 DPI" (= 120 (pdf:pdf-buffer-dpi buffer))
               (princ-to-string (pdf:pdf-buffer-dpi buffer)))
        (pdf:pdf-zoom-out buffer)
        (check "缩小回 96" (= 96 (pdf:pdf-buffer-dpi buffer)))
        (let ((before (pdf:pdf-buffer-page buffer)))
          (pdf:pdf-reload-page buffer)
          (check "重新渲染当前页会换对象"
                 (not (eq before (pdf:pdf-buffer-page buffer)))))

        (let ((page-before (pdf:pdf-buffer-page buffer)))
          (handler-case
              (progn
                (pdf:pdf-show-page buffer 99 :message nil :refresh nil)
                (check "越界页码报错" nil))
            (pdf:pdf-page-range-error ()
              (check "越界页码报错" t))
            (error (condition)
              (check "越界页码报错" nil (princ-to-string condition))))
          (check "越界不改变当前页"
                 (and (= 2 (pdf:pdf-buffer-page-number buffer))
                      (eq page-before (pdf:pdf-buffer-page buffer)))))

        (pdf::pdf-buffer-closed buffer)
        (check "关闭缓冲区清掉文档状态"
               (null (pdf:pdf-buffer-document buffer))))

      ;; PDF-OPEN without a GUI frame still builds and registers a buffer; this
      ;; is also the path a REPL or init file would use.
      (let ((eikonal.clim:*application-frame* nil))
        (let ((buffer (pdf:pdf-open (fixture "one-page.pdf"))))
          (check "pdf-open 建出 pdf-mode 缓冲区"
                 (and (eq (eikonal.editor.api:buffer-mode buffer) pdf:pdf-mode)
                      (eikonal.editor.api:buffer-read-only-p buffer)
                      (= 1 (pdf:pdf-buffer-page-number buffer))))
          (check "同一路径复用缓冲区"
                 (eq buffer (pdf:pdf-open (fixture "one-page.pdf"))))
          (pdf::pdf-buffer-closed buffer)))

      ;; -------------------------------------------------------------------
      ;; Mutool fallback
      ;; -------------------------------------------------------------------
      (let ((mutool (pdf:make-cli-backend :pdfinfo nil :pdftoppm nil)))
        (check "只有 mutool 时选 mutool" (not (null mutool)))
        (when mutool
          (check "mutool 后端名" (string= "mutool" (pdf:pdf-backend-name mutool)))
          (let ((document (pdf:pdf-open-document mutool (fixture "one-page.pdf"))))
            (check "mutool 页数" (= 1 (pdf:pdf-page-count document)))
            (multiple-value-bind (width height) (pdf:pdf-page-size document 1)
              (check "mutool 页面尺寸" (and (= 432 width) (= 576 height))
                     (format nil "~ax~a" width height)))
            (let ((output (merge-pathnames "mutool-page.png" *test-root*)))
              (pdf:pdf-backend-render-page mutool document 1 72 output)
              (check "mutool 渲染出 PNG" (pdf:pdf-png-file-p output))
              (multiple-value-bind (width height) (pdf:pdf-png-dimensions output)
                (check "mutool PNG 尺寸" (and (= 432 width) (= 576 height))
                       (format nil "~ax~a" width height)))))))

      ;; -------------------------------------------------------------------
      ;; Corrupt / encrypted / missing tools
      ;; -------------------------------------------------------------------
      (handler-case
          (progn (pdf:pdf-open-document backend (fixture "corrupt.pdf"))
                 (check "损坏 PDF 报 open-error" nil))
        (pdf:pdf-open-error () (check "损坏 PDF 报 open-error" t))
        (error (condition)
          (check "损坏 PDF 报 open-error" nil (princ-to-string condition))))

      (handler-case
          (progn (pdf:pdf-open-document backend (fixture "encrypted.pdf"))
                 (check "加密 PDF 报 encrypted-error" nil))
        (pdf:pdf-encrypted-error (condition)
          (check "加密 PDF 报 encrypted-error"
                 (search "密码" (pdf:pdf-error-message condition))))
        (error (condition)
          (check "加密 PDF 报 encrypted-error" nil (princ-to-string condition))))

      (let ((pdf:*pdf-pdfinfo-program* "definitely-no-such-pdfinfo")
            (pdf:*pdf-pdftoppm-program* "definitely-no-such-pdftoppm")
            (pdf:*pdf-mutool-program* "definitely-no-such-mutool")
            (pdf:*pdf-backend* nil))
        (check "缺工具时检测不到后端" (null (pdf:find-pdf-backend :force t)))
        (handler-case
            (progn (pdf:pdf-require-backend)
                   (check "缺工具时给出明确错误" nil))
          (pdf:pdf-backend-unavailable (condition)
            (check "缺工具时给出明确错误"
                   (search "poppler" (pdf:pdf-error-message condition)))))))))

;;; ---------------------------------------------------------------------------
;;; File identity / cache invalidation
;;; ---------------------------------------------------------------------------

(let* ((directory (merge-pathnames "changed/" *test-root*))
       (copy (merge-pathnames "changed.pdf" directory)))
  (ensure-directories-exist copy)
  (copy-bytes (fixture "one-page.pdf") copy)
  (uiop:run-program (list "touch" "-d" "2020-01-01 00:00:00" (namestring copy))
                    :output :string :error-output :string)
  (let* ((backend (pdf:find-pdf-backend))
         (first (pdf:pdf-open-document backend copy)))
    (check "文件未变时 source-changed-p 为假"
           (not (pdf:pdf-document-source-changed-p first)))
    (uiop:run-program (list "touch" (namestring copy))
                      :output :string :error-output :string)
    (check "touch 后 source-changed-p 为真"
           (pdf:pdf-document-source-changed-p first))
    (let ((second (pdf:pdf-open-document backend copy)))
      (check "mtime 变化后缓存目录变化"
             (not (equal (namestring (pdf:pdf-document-cache-directory first))
                         (namestring (pdf:pdf-document-cache-directory second))))))))

;;; ---------------------------------------------------------------------------
;;; Cache pruning
;;; ---------------------------------------------------------------------------

(let* ((root (merge-pathnames "prune/" *test-root*))
       (old (write-bytes (merge-pathnames "old.png" root) 100))
       (new (write-bytes (merge-pathnames "new.png" root) 100)))
  (uiop:run-program (list "touch" "-d" "2020-01-01 00:00:00" (namestring old))
                    :output :string :error-output :string)
  (let ((pdf:*pdf-cache-limit* 150))
    (pdf:pdf-prune-cache root))
  (check "缓存上限触发按 mtime 删除"
         (and (not (probe-file old)) (probe-file new))))

;;; ---------------------------------------------------------------------------
;;; External viewer command construction
;;; ---------------------------------------------------------------------------

(let ((pdf:*pdf-external-viewer* "xdg-open")
      (path (fixture "one-page.pdf")))
  (check "字符串外部查看器命令"
         (equal (pdf:pdf-external-viewer-command path)
                (list "xdg-open" (namestring path))))
  (let ((pdf:*pdf-external-viewer* '("xdg-open" "--new-window")))
    (check "列表外部查看器命令"
           (equal (pdf:pdf-external-viewer-command path)
                  (list "xdg-open" "--new-window" (namestring path))))))

;;; ---------------------------------------------------------------------------
;;; Modes / commands / paths
;;; ---------------------------------------------------------------------------

(check "pdf-mode 已登记"
       (not (null (eikonal.editor.api:find-mode "pdf-mode"))))
(check "pdf-open 命令已定义" (fboundp 'pdf::com-pdf-open))
(check "pdf 路径分派给查看器"
       (let ((opener (eikonal.base:find-file-opener-for-pathname
                      (fixture "one-page.pdf"))))
         (and (functionp opener)
              (eq (symbol-function 'pdf:pdf-open) opener))))
(check "pdf-next-page 命令已定义" (fboundp 'pdf::com-pdf-next-page))
(check "命令表存在"
       (not (null (eikonal.clim:find-command-table 'pdf:pdf-mode-table
                                                   :errorp nil))))

(let ((path (pdf:pdf-resolve-input-path
             (namestring (fixture "one-page.pdf")))))
  (check "绝对路径解析" (uiop:absolute-pathname-p path)))

(format t "~&@@@ 检查数 = ~d，失败数 = ~d~%@@@ DONE~%" *checks* *failures*)
(finish-output)
(uiop:quit (if (zerop *failures*) 0 1))
