;;; The external CLI backend: pdfinfo / pdftoppm / mutool.
;;;
;;; No shell strings are built.  Every command is an argv list, and every
;;; temporary path is created by us in the cache/temp directory.  A missing or
;;; failing tool becomes a PDF-ERROR with the tool's own stderr in the message;
;;; it never reaches the command loop as a raw debugger.
(cl:in-package #:pdf)

(defparameter *pdf-pdfinfo-program* "pdfinfo"
  "pdfinfo executable name or path; NIL to leave it out of detection.")
(defparameter *pdf-pdftoppm-program* "pdftoppm"
  "pdftoppm executable name or path; NIL to leave it out of detection.")
(defparameter *pdf-mutool-program* "mutool"
  "mutool executable name or path; NIL to leave it out of detection.")

;;; ---------------------------------------------------------------------------
;;; Finding executables
;;; ---------------------------------------------------------------------------

(defun %path-directories ()
  (let ((path (or (uiop:getenv "PATH") "")))
    (loop for item in (uiop:split-string path :separator #+win32 ";" #-win32 ":")
          when (plusp (length item))
            collect item)))

(defun %program-path (designator)
  "DESIGNATOR (a name on PATH, or a path) as an absolute namestring, or NIL."
  (when designator
    (let* ((text (etypecase designator
                   (string designator)
                   (pathname (namestring designator))))
           (given (pathname text)))
      (when (plusp (length text))
        (cond
          ;; A path with a directory part is used as given.
          ((or (uiop:absolute-pathname-p given)
               (find #\/ text)
               #+win32 (find #\\ text))
           (let ((probe (probe-file given)))
             (and probe
                  (not (uiop:directory-exists-p probe))
                  (namestring probe))))
          (t
           (loop for directory in (%path-directories)
                 for candidate = (merge-pathnames
                                  text
                                  (uiop:ensure-directory-pathname directory))
                 for probe = (probe-file candidate)
                 when (and probe (not (uiop:directory-exists-p probe)))
                   return (namestring probe))))))))

;;; ---------------------------------------------------------------------------
;;; Running a tool
;;; ---------------------------------------------------------------------------

(defun %temporary-file (type)
  (let* ((directory (uiop:ensure-directory-pathname
                     (merge-pathnames "eikonal-pdf/"
                                      (uiop:temporary-directory)))))
    (ensure-directories-exist (merge-pathnames "marker" directory))
    (merge-pathnames (format nil "~d-~d.~a"
                             (get-universal-time) (random 1000000) type)
                     directory)))

(defun %read-output-file (path)
  (handler-case
      (with-open-file (stream path :direction :input
                                   :if-does-not-exist nil
                                   :external-format :utf-8)
        (if stream
            (with-output-to-string (out)
              (loop for line = (read-line stream nil nil)
                    while line
                    do (write-string line out)
                       (terpri out)))
            ""))
    (error () "")))

(defun %run-program (arguments)
  "Run ARGUMENTS (a list of strings), returning stdout, stderr and exit code.

Output goes to files rather than pipes so a chatty tool cannot deadlock us by
filling one pipe while we read the other."
  (let ((out (%temporary-file "out"))
        (err (%temporary-file "err")))
    (unwind-protect
         (handler-case
             (let ((process (uiop:launch-program
                             (mapcar (lambda (argument)
                                       (etypecase argument
                                         (string argument)
                                         (pathname (namestring argument))))
                                     arguments)
                             :output out
                             :error-output err
                             :if-output-exists :supersede
                             :if-error-output-exists :supersede)))
               (let ((code (uiop:wait-process process)))
                 (values (%read-output-file out)
                         (%read-output-file err)
                         code)))
           (error (condition)
             (values "" (princ-to-string condition) -1)))
      (ignore-errors (delete-file out))
      (ignore-errors (delete-file err)))))

(defun %clean-tool-error (text)
  (string-trim '(#\Space #\Tab #\Newline #\Return) (or text "")))

(defun %password-error-p (text)
  (or (search "password" text :test #'char-equal)
      (search "authenticate" text :test #'char-equal)
      (search "解密" text)))

(defun %cli-metadata-failure (tool error-text exit-code)
  (let ((detail (%clean-tool-error error-text)))
    (if (%password-error-p detail)
        (error 'pdf-encrypted-error
               :message "这个 PDF 需要密码，第一版不支持解密。")
        (error 'pdf-open-error
               :message (format nil "~a 读不了这个 PDF（退出码 ~d）~@[：~a~]"
                                tool exit-code
                                (and (plusp (length detail)) detail))))))

(defun %cli-render-failure (tool error-text exit-code)
  (let ((detail (%clean-tool-error error-text)))
    (if (%password-error-p detail)
        (error 'pdf-encrypted-error
               :message "这个 PDF 需要密码，第一版不支持解密。")
        (error 'pdf-render-error
               :message (format nil "~a 渲染页面失败（退出码 ~d）~@[：~a~]"
                                tool exit-code
                                (and (plusp (length detail)) detail))))))

;;; ---------------------------------------------------------------------------
;;; Parsing metadata
;;; ---------------------------------------------------------------------------

(defun %line-containing (text marker)
  (loop for start = 0 then (1+ end)
        for end = (position #\Newline text :start start)
        for line = (subseq text start (or end (length text)))
        when (search marker line)
          return line
        while end))

(defun %parse-pages (text)
  (let ((line (%line-containing text "Pages:")))
    (when line
      (let ((start (search "Pages:" line)))
        (when start
          (parse-integer line :start (+ start 6) :junk-allowed t))))))

(defun %parse-encrypted-p (text)
  (let ((line (%line-containing text "Encrypted:")))
    (and line
         (not (search " no" line :test #'char-equal)))))

(defun %parse-pdfinfo-page-size (text)
  "Return (width-points height-points) from pdfinfo's `Page size:' line."
  (let ((line (%line-containing text "Page size:")))
    (when line
      (let ((start (search "Page size:" line)))
        (when start
          (let* ((rest (subseq line (+ start (length "Page size:"))))
                 (width (parse-integer rest :junk-allowed t)))
            (when width
              (let ((x (position #\x rest :test #'char-equal)))
                (when x
                  (let ((height (parse-integer rest :start (1+ x)
                                                    :junk-allowed t)))
                    (when height
                      (list width height))))))))))))

(defun %parse-media-box (text)
  "Return (width-points height-points) from mutool's first Mediabox line."
  (let* ((head (%line-containing text "Mediaboxes"))
         (line (and head
                    (loop for start = 0 then (1+ end)
                          for end = (position #\Newline text :start start)
                          for candidate = (subseq text start (or end (length text)))
                          when (search "[" candidate)
                            return candidate
                          while end))))
    (when line
      (let ((start (position #\[ line)))
        (when start
          (with-input-from-string (stream (subseq line (1+ start)))
            (let ((*read-eval* nil)
                  (numbers (loop repeat 4
                                 for value = (read stream nil nil)
                                 while (realp value)
                                 collect value)))
              (when (= (length numbers) 4)
                (values (- (third numbers) (first numbers))
                        (- (fourth numbers) (second numbers)))))))))))

;;; ---------------------------------------------------------------------------
;;; The backend
;;; ---------------------------------------------------------------------------

(defclass pdf-cli-backend (pdf-backend)
  ((pdfinfo :initarg :pdfinfo :initform nil :reader pdf-cli-backend-pdfinfo)
   (pdftoppm :initarg :pdftoppm :initform nil :reader pdf-cli-backend-pdftoppm)
   (mutool :initarg :mutool :initform nil :reader pdf-cli-backend-mutool)
   (renderer :initarg :renderer :initform nil :reader pdf-cli-backend-renderer)
   ;; How many times a page was actually rasterized (cache misses only); the
   ;; audit uses it to prove that a second call is served from the cache.
   (render-count :initform 0 :accessor pdf-cli-backend-render-count))
  (:documentation "PDF backend implemented by poppler-utils or mupdf-tools."))

(defmethod print-object ((backend pdf-cli-backend) stream)
  (print-unreadable-object (backend stream :type t)
    (format stream "~a" (or (pdf-cli-backend-renderer backend) :unavailable))))

(defun make-cli-backend (&key
                           (pdfinfo *pdf-pdfinfo-program*)
                           (pdftoppm *pdf-pdftoppm-program*)
                           (mutool *pdf-mutool-program*))
  "Build a backend from whatever is on PATH, or NIL when nothing can render.

Poppler wins when both pdfinfo and pdftoppm are present; mutool alone is enough
for the fallback because it reports page counts as well as drawing."
  (let ((pdfinfo-path (%program-path pdfinfo))
        (pdftoppm-path (%program-path pdftoppm))
        (mutool-path (%program-path mutool)))
    (cond
      ((and pdfinfo-path pdftoppm-path)
       (make-instance 'pdf-cli-backend
                      :pdfinfo pdfinfo-path
                      :pdftoppm pdftoppm-path
                      :mutool mutool-path
                      :renderer :pdftoppm))
      (mutool-path
       (make-instance 'pdf-cli-backend
                      :pdfinfo pdfinfo-path
                      :pdftoppm pdftoppm-path
                      :mutool mutool-path
                      :renderer :mutool))
      (t nil))))

(defmethod pdf-backend-name ((backend pdf-cli-backend))
  (ecase (pdf-cli-backend-renderer backend)
    (:pdftoppm "pdftoppm")
    (:mutool "mutool")))

(defmethod pdf-backend-available-p ((backend pdf-cli-backend))
  (and (case (pdf-cli-backend-renderer backend)
         (:pdftoppm (and (pdf-cli-backend-pdfinfo backend)
                         (pdf-cli-backend-pdftoppm backend)
                         (probe-file (pdf-cli-backend-pdfinfo backend))
                         (probe-file (pdf-cli-backend-pdftoppm backend))))
         (:mutool (and (pdf-cli-backend-mutool backend)
                       (probe-file (pdf-cli-backend-mutool backend))))
         (t nil))
       t))

(defun find-pdf-backend (&key force)
  "Return a usable backend, reusing *PDF-BACKEND* while it stays available."
  (when force
    (setf *pdf-backend* nil))
  (let ((cached *pdf-backend*))
    (when (and cached (pdf-backend-available-p cached))
      (return-from find-pdf-backend cached)))
  (setf *pdf-backend* (make-cli-backend))
  *pdf-backend*)

(defun pdf-require-backend ()
  (or (find-pdf-backend)
      (error 'pdf-backend-unavailable
             :message
             "没有 PDF 渲染后端。安装 poppler-utils（pdfinfo、pdftoppm）或 mupdf-tools（mutool），或用 M-x pdf-open-external 交给系统查看器。")))

;;; ---------------------------------------------------------------------------
;;; Metadata
;;; ---------------------------------------------------------------------------

(defmethod pdf-backend-metadata ((backend pdf-cli-backend) path)
  (ecase (pdf-cli-backend-renderer backend)
    (:pdftoppm
     (let ((tool (pdf-cli-backend-pdfinfo backend)))
       (multiple-value-bind (out err code)
           (%run-program (list tool (namestring path)))
         (unless (zerop code)
           (%cli-metadata-failure tool err code))
         (let ((pages (%parse-pages out))
               (size (%parse-pdfinfo-page-size out)))
           (unless pages
             (%cli-metadata-failure tool err code))
           (values pages
                   (%parse-encrypted-p out)
                   (if size (list (list 1 (first size) (second size))) '()))))))
    (:mutool
     (let ((tool (pdf-cli-backend-mutool backend)))
       (multiple-value-bind (out err code)
           (%run-program (list tool "info" (namestring path)))
         (unless (zerop code)
           (%cli-metadata-failure tool err code))
         (let ((pages (%parse-pages out)))
           (unless pages
             (%cli-metadata-failure tool err code))
           (multiple-value-bind (width height) (%parse-media-box out)
             (values pages
                     nil
                     (if (and width height)
                         (list (list 1 width height))
                         '())))))))))

;;; ---------------------------------------------------------------------------
;;; Rendering
;;; ---------------------------------------------------------------------------

(defmethod pdf-backend-render-page
    ((backend pdf-cli-backend) document page dpi output)
  (incf (pdf-cli-backend-render-count backend))
  (let ((input (namestring (pdf-document-path document)))
        (page-text (princ-to-string page))
        (dpi-text (princ-to-string dpi)))
    (ecase (pdf-cli-backend-renderer backend)
      (:pdftoppm
       (let* ((tool (pdf-cli-backend-pdftoppm backend))
              ;; -singlefile writes PREFIX.png, so strip the .png from OUTPUT
              ;; and hand pdftoppm the prefix.
              (prefix (namestring (make-pathname :type nil :defaults output))))
         (multiple-value-bind (out err code)
             (%run-program (list tool "-png"
                                 "-r" dpi-text
                                 "-f" page-text
                                 "-l" page-text
                                 "-singlefile"
                                 input prefix))
           (declare (ignore out))
           (unless (zerop code)
             (%cli-render-failure tool err code)))))
      (:mutool
       (let ((tool (pdf-cli-backend-mutool backend)))
         (multiple-value-bind (out err code)
             (%run-program (list tool "draw" "-q"
                                 "-r" dpi-text
                                 "-o" (namestring output)
                                 input page-text))
           (declare (ignore out))
           (unless (zerop code)
             (%cli-render-failure tool err code))))))
    (unless (and (probe-file output) (plusp (or (pdf-file-size output) 0)))
      (error 'pdf-render-error
             :message (format nil "~a 没有写出页面图：~a"
                              (pdf-backend-name backend)
                              (namestring output))))
    output))
