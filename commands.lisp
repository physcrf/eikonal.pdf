;;; Commands, buffer lifecycle, and the small amount of glue between them.
;;;
;;; The viewer keeps one buffer per PDF path in *PDF-BUFFERS*.  A buffer holds
;;; one PDF-PAGE item; changing page clears the buffer and inserts the new page
;;; rather than accumulating items, which is also what makes the read-only buffer
;;; cheap for long PDFs.
(cl:in-package #:pdf)

(defvar *pdf-buffers* (make-hash-table :test #'equal)
  "Absolute PDF pathname string -> the buffer showing it.")

;;; ---------------------------------------------------------------------------
;;; Paths and page numbers
;;; ---------------------------------------------------------------------------

(defun pdf-resolve-input-path (input)
  "Resolve INPUT (typed in the minibuffer) against the process directory.

Only the common `~` and `~/...` forms are expanded; `~user` is left to the OS."
  (let* ((text (string-trim '(#\Space #\Tab #\Return #\Newline) input))
         (expanded
           (cond
             ((string= text "~")
              (namestring (user-homedir-pathname)))
             ((and (> (length text) 1)
                   (char= (char text 0) #\~)
                   (char= (char text 1) #\/))
              (namestring (merge-pathnames (subseq text 2)
                                           (user-homedir-pathname))))
             (t text)))
         (path (uiop:parse-native-namestring expanded)))
    (if (uiop:absolute-pathname-p path)
        path
        (merge-pathnames path (uiop:getcwd)))))

(defun pdf-coerce-page-number (document number)
  "NUMBER when it is a page of DOCUMENT, otherwise NIL."
  (when (and (integerp number)
             (<= 1 number (pdf-page-count document)))
    number))

(defun pdf-page-status-string-for (document page dpi)
  "The status line for PAGE of DOCUMENT at DPI."
  (let ((path (pdf-document-path document)))
    (format nil "~a  第 ~d/~d 页  ~d%（~d DPI）"
            (if path (file-namestring path) "PDF")
            page (pdf-page-count document)
            (round (* 100 dpi) 96)
            dpi)))

(defun pdf-page-status-string (buffer)
  "The line shown after opening/turning/zooming: file, page, percentage, DPI."
  (pdf-page-status-string-for (pdf-buffer-document buffer)
                              (pdf-buffer-page-number buffer)
                              (pdf-buffer-dpi buffer)))

;;; ---------------------------------------------------------------------------
;;; Putting a page into a buffer
;;; ---------------------------------------------------------------------------

(defun %erase-pdf-buffer (buffer)
  (api:document-delete
   buffer
   (api:make-document-range
    (api:make-document-position 0 0)
    (api:document-end-position buffer)))
  (eikonal.text.editing:move-cursor-to-line (api:point buffer) 0 0)
  buffer)

(defun %replace-pdf-page (buffer page header)
  "Replace BUFFER's contents with HEADER on line 0 and PAGE on line 1.

The header is ordinary text, so the caret on line 0 is a normal-height block
instead of a bar the full height of the page.  Both edits happen with the
read-only flag temporarily lifted; it is restored on the way out."
  (let ((read-only (eikonal.editor.api:buffer-read-only-p buffer)))
    (unwind-protect
         (progn
           (setf (eikonal.editor.api:buffer-read-only-p buffer) nil)
           (%erase-pdf-buffer buffer)
           (api:insert-nodes-at-cursor
            buffer (api:point buffer)
            (list (api:make-text-run header)
                  (api:make-line-break)
                  (api:make-inline-object page)))
           (eikonal.text.editing:move-cursor-to-line (api:point buffer) 0 0))
      (setf (eikonal.editor.api:buffer-read-only-p buffer) read-only)))
  buffer)

(defun pdf-show-page (buffer page &key dpi (message t) (refresh t))
  "Show PAGE of BUFFER's document, rendering it if needed.

The new page is rendered before anything is removed, so a backend failure leaves
the previous page on screen.  DPI defaults to the buffer's current value."
  (let* ((document (or (pdf-buffer-document buffer)
                       (error 'pdf-error
                              :message "这个缓冲区没有 PDF 文档。")))
         (page (or (pdf-coerce-page-number document page)
                   (error 'pdf-page-range-error
                          :page page
                          :page-count (pdf-page-count document))))
         (dpi (or dpi (pdf-buffer-dpi buffer)))
         (old-page (pdf-buffer-page buffer))
         (new-page (make-pdf-page document page :dpi dpi)))
    (%replace-pdf-page buffer new-page
                       (pdf-page-status-string-for document page dpi))
    (setf (pdf-buffer-page buffer) new-page
          (pdf-buffer-page-number buffer) page
          (pdf-buffer-dpi buffer) dpi)
    (pdf-page-release old-page)
    (when refresh
      (api:refresh-current-pane))
    (when message
      (api:display-message "~a" (pdf-page-status-string buffer)))
    new-page))

(defun %usable-frame-p (frame)
  "True for a real eikonal frame, not CLIM's DEFAULT-APPLICATION placeholder.

Outside the GUI, *APPLICATION-FRAME* is a default application that has no main
surface pane.  Treating that as a frame made PDF-MAKE-BUFFER fail in REPL tests;
a NIL frame means \"do not attach a view\", which is exactly what we want then.
The accessor is the public one: eikonal.editor.api exports it, so this package
no longer reaches into esclados."
  (and frame
       (handler-case
           (progn (api:frame-main-surface-pane frame) t)
         (error () nil))))

(defun pdf-make-buffer (document &key (page 1) (dpi 96)
                                      (frame eikonal.clim:*application-frame*))
  "Create a read-only PDF buffer for DOCUMENT, without showing it."
  (let* ((frame (and frame (%usable-frame-p frame) frame))
         (path (pdf-document-path document))
         (base-name (format nil "*PDF: ~a*" (file-namestring path)))
         (buffer (eikonal.base:make-empty-text-buffer)))
    (setf (api:buffer-name buffer)
          (api:unique-buffer-name frame base-name))
    (setf (pdf-buffer-document buffer) document
          (pdf-buffer-page-number buffer) page
          (pdf-buffer-dpi buffer) dpi)
    (eikonal.editor.api:set-buffer-mode buffer pdf-mode frame)
    (pdf-show-page buffer page :dpi dpi :message nil :refresh nil)
    (eikonal.editor.api:enable-minor-mode buffer eikonal.editor.api:read-only-mode)
    buffer))

;;; ---------------------------------------------------------------------------
;;; Opening / reloading
;;; ---------------------------------------------------------------------------

(defun %ensure-editor-visible (frame)
  "Reveal the editor column when the PDF is opened while chat fills the frame.

Opening a file is a request to look at it; the editor is hidden by default (the
chat column takes the whole frame), so leaving it hidden would show the minibuffer
status but no page.  SWITCH-TO-BUFFER-BY-NAME does the same for C-x b."
  (when (and frame (%usable-frame-p frame))
    ;; The layout can only be resized once the frame has a window.  A command
    ;; normally runs long after that; a REPL call before RUN-FRAME-TOP-LEVEL is
    ;; the one case where it cannot, and that call should still open the buffer.
    (ignore-errors
     (unless (api:frame-editor-visible-p frame)
       (api:set-editor-visible frame t))))
  frame)

(defun %show-pdf-buffer (buffer &optional (frame eikonal.clim:*application-frame*))
  (when (and frame (%usable-frame-p frame))
    (%ensure-editor-visible frame)
    (api:show-buffer buffer frame))
  buffer)

(defun pdf-refresh-document (buffer)
  "Re-read BUFFER's file; keep the page and DPI, clamping the page if needed."
  (let* ((old (or (pdf-buffer-document buffer)
                  (error 'pdf-error :message "这个缓冲区没有 PDF 文档。")))
         (document (pdf-open-document (pdf-document-backend old)
                                      (pdf-document-path old)))
         (page (min (pdf-buffer-page-number buffer)
                    (pdf-page-count document))))
    (setf (pdf-buffer-document buffer) document)
    (pdf-show-page buffer page
                   :dpi (pdf-buffer-dpi buffer)
                   :message nil
                   :refresh nil)
    document))

(defun pdf-open (path)
  "Open PATH in a read-only PDF buffer and show it.

Returns the buffer.  Reuses an existing buffer for the same truename; if the
file changed on disk since it was read, the document and page are refreshed."
  (let* ((given (if (pathnamep path)
                    path
                    (pdf-resolve-input-path path)))
         (resolved (handler-case (probe-file given) (error () nil)))
         (path (or resolved
                   (error 'pdf-open-error
                          :message (format nil "没有这个 PDF 文件：~a"
                                           (namestring given))))))
    (when (uiop:directory-exists-p path)
      (error 'pdf-open-error
             :message (format nil "这是一个目录，不是 PDF：~a" (namestring path))))
    (let* ((key (namestring path))
           (frame (and (%usable-frame-p eikonal.clim:*application-frame*)
                       eikonal.clim:*application-frame*))
           (existing (gethash key *pdf-buffers*)))
      (when (and existing (pdf-buffer-document existing))
        (when (pdf-document-source-changed-p (pdf-buffer-document existing))
          (pdf-refresh-document existing))
        (%show-pdf-buffer existing frame)
        (api:display-message "~a" (pdf-page-status-string existing))
        (return-from pdf-open existing))
      (when existing
        (remhash key *pdf-buffers*))
      (let* ((backend (pdf-require-backend))
             (document (pdf-open-document backend path))
             (buffer (pdf-make-buffer document :frame frame)))
        (setf (gethash key *pdf-buffers*) buffer)
        (%show-pdf-buffer buffer frame)
        (api:display-message "~a" (pdf-page-status-string buffer))
        buffer))))

;;; `eikonal file.pdf` and `C-x C-f` go through the generic file opener registry;
;;; without this the core reads the PDF as UTF-8 text and falls back to an empty
;;; scratch buffer.
(eikonal.base:register-file-opener '("pdf") #'pdf-open)

;;; ---------------------------------------------------------------------------
;;; Navigation / zoom
;;; ---------------------------------------------------------------------------

(defun %current-pdf-buffer ()
  (let ((buffer (api:current-buffer)))
    (unless buffer
      (error 'pdf-error :message "当前没有缓冲区。"))
    (unless (pdf-buffer-document buffer)
      (error 'pdf-error :message "当前缓冲区不是 PDF。"))
    buffer))

(defun pdf-next-page (&optional buffer)
  (let* ((buffer (or buffer (%current-pdf-buffer)))
         (page (pdf-buffer-page-number buffer))
         (count (pdf-buffer-page-count buffer)))
    (if (>= page count)
        (progn
          (api:display-message "已经是最后一页（~d/~d）。" page count)
          nil)
        (pdf-show-page buffer (1+ page)))))

(defun pdf-previous-page (&optional buffer)
  (let* ((buffer (or buffer (%current-pdf-buffer)))
         (page (pdf-buffer-page-number buffer))
         (count (pdf-buffer-page-count buffer)))
    (if (<= page 1)
        (progn
          (api:display-message "已经是第一页（1/~d）。" count)
          nil)
        (pdf-show-page buffer (1- page)))))

(defun pdf-goto-page (page &optional buffer)
  (let* ((buffer (or buffer (%current-pdf-buffer)))
         (document (pdf-buffer-document buffer)))
    (if (pdf-coerce-page-number document page)
        (pdf-show-page buffer page)
        (progn
          (api:display-message "页码 ~d 超出范围（1..~d）。"
                               page (pdf-page-count document))
          nil))))

(defun %pdf-pane-width ()
  (let* ((frame eikonal.clim:*application-frame*)
         (pane (and frame
                    (ignore-errors
                     (api:editor-window frame)))))
    (and pane
         (ignore-errors
          (round (eikonal.clim:bounding-rectangle-width pane))))))

(defun pdf-zoom-in (&optional buffer)
  (let* ((buffer (or buffer (%current-pdf-buffer)))
         (dpi (pdf-buffer-dpi buffer))
         (levels (pdf-dpi-levels))
         (maximum (car (last levels))))
    (if (>= dpi maximum)
        (progn
          (api:display-message "已经是最大缩放（~d DPI）。" dpi)
          nil)
        (pdf-show-page buffer (pdf-buffer-page-number buffer)
                       :dpi (pdf-next-dpi dpi)))))

(defun pdf-zoom-out (&optional buffer)
  (let* ((buffer (or buffer (%current-pdf-buffer)))
         (dpi (pdf-buffer-dpi buffer))
         (minimum (first (pdf-dpi-levels))))
    (if (<= dpi minimum)
        (progn
          (api:display-message "已经是最小缩放（~d DPI）。" dpi)
          nil)
        (pdf-show-page buffer (pdf-buffer-page-number buffer)
                       :dpi (pdf-previous-dpi dpi)))))

(defun pdf-zoom-reset (&optional buffer)
  (let ((buffer (or buffer (%current-pdf-buffer))))
    (pdf-show-page buffer (pdf-buffer-page-number buffer) :dpi 96)))

(defun pdf-fit-width (&optional buffer)
  "Choose a DPI at which the current page fits the editor pane's width."
  (let* ((buffer (or buffer (%current-pdf-buffer)))
         (document (pdf-buffer-document buffer))
         (page (pdf-buffer-page-number buffer))
         (width (or (%pdf-pane-width)
                    (error 'pdf-error :message "量不到编辑窗格的宽度。"))))
    (multiple-value-bind (points-wide points-high)
        (pdf-page-size document page)
      (declare (ignore points-high))
      (let* ((target (- width 48))
             (dpi (and (plusp target) (plusp points-wide)
                       (round (* 72.0 target) points-wide))))
        (if (and dpi (>= dpi 24))
            (pdf-show-page buffer page :dpi (min dpi 600))
            (error 'pdf-error :message "编辑窗格太窄，放不下一页。"))))))

(defun pdf-reload-page (&optional buffer)
  "Render the current page again, replacing its cached PNG atomically.

Rendering to the cache path with OUTPUT forces a miss but still goes through a
temporary file and rename, so a backend failure leaves the old page available."
  (let* ((buffer (or buffer (%current-pdf-buffer)))
         (document (pdf-buffer-document buffer))
         (page (pdf-buffer-page-number buffer))
         (dpi (pdf-buffer-dpi buffer)))
    (pdf-render-page document page
                     :dpi dpi
                     :output (pdf-page-cache-path document page dpi))
    (pdf-show-page buffer page :dpi dpi)))

(defun pdf-reload (&optional buffer)
  "Re-read the PDF from disk, keeping the current page when it still exists."
  (let ((buffer (or buffer (%current-pdf-buffer))))
    (pdf-refresh-document buffer)
    (api:display-message "~a" (pdf-page-status-string buffer))
    buffer))

(defun pdf-close (&optional buffer)
  "Close BUFFER (default: the current one) through the editor's normal path."
  (let ((buffer (or buffer (api:current-buffer))))
    (when (and buffer (pdf-buffer-document buffer))
      (api:close-buffer buffer)))
  nil)

;;; ---------------------------------------------------------------------------
;;; External viewer
;;; ---------------------------------------------------------------------------

(defun pdf-open-external (&optional path)
  "Open PATH (or the current PDF) in the system viewer."
  (let* ((buffer (api:current-buffer))
         (path (or path
                   (and buffer (pdf-buffer-document buffer)
                        (pdf-buffer-path buffer))
                   (error 'pdf-error
                          :message "当前缓冲区不是 PDF；请用 M-x pdf-open 打开一个。")))
         (path (if (pathnamep path)
                   path
                   (pdf-resolve-input-path path))))
    (pdf-launch-external path)
    (api:display-message "已交给外部查看器：~a" (file-namestring path))
    path))

;;; ---------------------------------------------------------------------------
;;; Closing hooks
;;; ---------------------------------------------------------------------------

(defun pdf-buffer-closed (buffer &optional path)
  "Drop *PDF-BUFFERS* entries and release the decoded page when BUFFER closes."
  (declare (ignore path))
  (let ((document (pdf-buffer-document buffer))
        (page (pdf-buffer-page buffer)))
    (when page
      (pdf-page-release page))
    (when document
      (ignore-errors
       (pdf-close-document (pdf-document-backend document) document)))
    (let ((keys '()))
      (maphash (lambda (key value)
                 (when (eq value buffer)
                   (push key keys)))
               *pdf-buffers*)
      (dolist (key keys)
        (remhash key *pdf-buffers*)))
    (setf (pdf-buffer-page buffer) nil
          (pdf-buffer-document buffer) nil))
  nil)

(eikonal.editor.api:add-hook 'eikonal.editor.api:buffer-closed-hook #'pdf-buffer-closed)

;;; ---------------------------------------------------------------------------
;;; Commands
;;; ---------------------------------------------------------------------------

(defmacro %with-pdf-errors (&body body)
  "Run BODY; report PDF and unexpected errors in the minibuffer.

A command that lets a condition escape freezes the window (the command loop has
no debugger), which is exactly what a corrupt PDF must not do."
  `(handler-case
       (progn ,@body)
     (pdf-error (condition)
       (api:display-message "~a" condition)
       nil)
     (error (condition)
       (api:display-message "PDF 操作失败：~a" condition)
       nil)))

(api:define-command (com-pdf-open :name "pdf-open" :command-table api:global-table) ()
  "Open a PDF read-only in the current window."
  (%with-pdf-errors
   (let* ((frame eikonal.clim:*application-frame*)
          (input (api:read-minibuffer-line
                  (eikonal.clim:frame-standard-input frame)
                  "PDF 文件: ")))
     (cond ((null input)
            (api:display-message "取消。"))
           ((zerop (length (string-trim '(#\Space #\Tab) input)))
            (api:display-message "没有输入路径，取消。"))
           (t
            (pdf-open (pdf-resolve-input-path input)))))))

(api:define-command (com-pdf-open-external
                     :name "pdf-open-external"
                     :command-table api:global-table) ()
  "Open a PDF with the system viewer instead of the page viewer."
  (%with-pdf-errors
   (let* ((buffer (api:current-buffer))
          (current (and buffer (pdf-buffer-document buffer)))
          (input (unless current
                   (api:read-minibuffer-line
                    (eikonal.clim:frame-standard-input
                     eikonal.clim:*application-frame*)
                    "PDF 文件（外部打开）: "))))
     (cond
       (current
        (pdf-open-external (pdf-buffer-path buffer)))
       ((or (null input) (zerop (length (string-trim '(#\Space #\Tab) input))))
        (api:display-message "没有输入路径，取消。"))
       (t
        (pdf-open-external (pdf-resolve-input-path input)))))))

(defun pdf-default-export-path (document)
  "当前文档的默认 PDF 输出路径：文档同目录 `<basename>.pdf`。"
  (let ((path (ignore-errors (eikonal.document:document-pathname document))))
    (if (and path (plusp (length (namestring path))))
        (let ((directory (uiop:pathname-directory-pathname path))
              (base (or (pathname-name path) "document")))
          (merge-pathnames (format nil "~a.pdf" base) directory))
        (merge-pathnames "eikonal.pdf" (user-homedir-pathname)))))

(api:define-command (com-pdf-export :name "pdf-export"
                                    :command-table api:global-table) ()
  "Export the current document as a native PDF."
  (%with-pdf-errors
   (let* ((session (api:current-document-session))
          (document (and session (api:session-document session))))
     (unless document
       (error 'pdf-error :message "当前没有可导出的文档。"))
     (let* ((default (namestring (pdf-default-export-path document)))
            (input (api:read-minibuffer-line
                    (eikonal.clim:frame-standard-input
                     eikonal.clim:*application-frame*)
                    "PDF 输出路径: "
                    :default default)))
       (cond ((null input)
              (api:display-message "取消。"))
             ((zerop (length (string-trim '(#\Space #\Tab) input)))
              (api:display-message "没有输入路径，取消。"))
             (t
              (let* ((path (pdf-resolve-input-path input))
                     (written (write-pdf document path)))
                (api:display-message "已导出 PDF：~a" (namestring written)))))))))

(api:define-command (com-pdf-next-page :name "pdf-next-page"
                                       :command-table api:global-table) ()
  (%with-pdf-errors (pdf-next-page)))

(api:define-command (com-pdf-previous-page :name "pdf-previous-page"
                                           :command-table api:global-table) ()
  (%with-pdf-errors (pdf-previous-page)))

(api:define-command (com-pdf-goto-page :name "pdf-goto-page"
                                       :command-table api:global-table) ()
  (%with-pdf-errors
   (let* ((buffer (%current-pdf-buffer))
          (count (pdf-buffer-page-count buffer))
          (input (api:read-minibuffer-line
                  (eikonal.clim:frame-standard-input
                   eikonal.clim:*application-frame*)
                  (format nil "页码（1-~d）: " count)
                  :default (princ-to-string (pdf-buffer-page-number buffer)))))
     (when input
       (let ((page (parse-integer input :junk-allowed t)))
         (if page
             (pdf-goto-page page buffer)
             (api:display-message "不是页码：~a" input)))))))

(api:define-command (com-pdf-zoom-in :name "pdf-zoom-in"
                                     :command-table api:global-table) ()
  (%with-pdf-errors (pdf-zoom-in)))

(api:define-command (com-pdf-zoom-out :name "pdf-zoom-out"
                                      :command-table api:global-table) ()
  (%with-pdf-errors (pdf-zoom-out)))

(api:define-command (com-pdf-zoom-reset :name "pdf-zoom-reset"
                                        :command-table api:global-table) ()
  (%with-pdf-errors (pdf-zoom-reset)))

(api:define-command (com-pdf-fit-width :name "pdf-fit-width"
                                       :command-table api:global-table) ()
  (%with-pdf-errors (pdf-fit-width)))

(api:define-command (com-pdf-reload :name "pdf-reload"
                                    :command-table api:global-table) ()
  (%with-pdf-errors (pdf-reload)))

(api:define-command (com-pdf-reload-page :name "pdf-reload-page"
                                         :command-table api:global-table) ()
  (%with-pdf-errors (pdf-reload-page)))

(api:define-command (com-pdf-quit :name "pdf-close"
                                  :command-table api:global-table) ()
  "Close the current PDF buffer."
  (%with-pdf-errors (pdf-close)))

;;; ---------------------------------------------------------------------------
;;; Keys in PDF mode
;;; ---------------------------------------------------------------------------

(api:bind-key 'pdf-mode-table '(#\n) 'com-pdf-next-page)
(api:bind-key 'pdf-mode-table '(#\Space) 'com-pdf-next-page)
(api:bind-key 'pdf-mode-table '(:next) 'com-pdf-next-page)
(api:bind-key 'pdf-mode-table '(#\p) 'com-pdf-previous-page)
(api:bind-key 'pdf-mode-table '(#\Backspace) 'com-pdf-previous-page)
(api:bind-key 'pdf-mode-table '(:prior) 'com-pdf-previous-page)
(api:bind-key 'pdf-mode-table '(#\g) 'com-pdf-goto-page)
(api:bind-key 'pdf-mode-table '(#\+) 'com-pdf-zoom-in)
(api:bind-key 'pdf-mode-table '(#\-) 'com-pdf-zoom-out)
(api:bind-key 'pdf-mode-table '(#\0) 'com-pdf-zoom-reset)
(api:bind-key 'pdf-mode-table '(#\f) 'com-pdf-fit-width)
(api:bind-key 'pdf-mode-table '(#\r) 'com-pdf-reload-page)
(api:bind-key 'pdf-mode-table '(#\E) 'com-pdf-open-external)
(api:bind-key 'pdf-mode-table '(#\e) 'com-pdf-open-external)
(api:bind-key 'pdf-mode-table '(#\q) 'com-pdf-quit)
