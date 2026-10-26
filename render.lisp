;;; Page rasterization and the on-disk cache.
;;;
;;; The cache file is page-<n>-<dpi>.png under the document's cache directory.
;;; A render writes a sibling temporary file first and renames it only after the
;;; PNG header validates, so a failed backend can never leave a half-written
;;; page that a later open would trust.
(cl:in-package #:pdf)

(defparameter +pdf-dpi-levels+ '(72 96 120 144 192 240)
  "Discrete zoom levels from DESIGN §6.2.  FIT-WIDTH may pick any DPI between
them; +/- then snap to the neighboring standard level.")

(defparameter *pdf-max-page-pixels* 100000000
  "Refuse pages whose rendered pixel count would exceed this.

A PDF is untrusted input.  A page claiming an enormous MediaBox at a high DPI
must not be allowed to make the backend allocate gigabytes; 100 MP is far above
a 240-DPI A4/Letter page and still leaves room for plotters.")

(defun pdf-dpi-levels ()
  "A fresh copy of the standard DPI levels."
  (copy-list +pdf-dpi-levels+))

(defun pdf-next-dpi (dpi)
  (or (find-if (lambda (level) (> level dpi)) +pdf-dpi-levels+)
      (car (last +pdf-dpi-levels+))))

(defun pdf-previous-dpi (dpi)
  (or (find-if (lambda (level) (< level dpi)) (reverse +pdf-dpi-levels+))
      (first +pdf-dpi-levels+)))

;;; ---------------------------------------------------------------------------
;;; PNG headers
;;; ---------------------------------------------------------------------------

(defun %read-u32 (stream)
  (let ((value 0))
    (loop repeat 4
          do (let ((byte (read-byte stream nil nil)))
               (unless byte (return-from %read-u32 nil))
               (setf value (logior (ash value 8) byte))))
    value))

(defun %read-png-type (stream)
  (let ((bytes (make-array 4 :element-type '(unsigned-byte 8))))
    (unless (= (read-sequence bytes stream) 4)
      (return-from %read-png-type nil))
    (map 'string #'code-char bytes)))

(defun pdf-png-dimensions (path)
  "Read PATH's PNG IHDR without decoding pixels.
Returns (values width height), or NIL when PATH is not a PNG."
  (handler-case
      (with-open-file (stream path :direction :input
                                   :element-type '(unsigned-byte 8)
                                   :if-does-not-exist nil)
        (when stream
          (let ((signature (make-array 8 :element-type '(unsigned-byte 8))))
            (unless (= (read-sequence signature stream) 8)
              (return-from pdf-png-dimensions nil))
            (unless (equalp signature #(137 80 78 71 13 10 26 10))
              (return-from pdf-png-dimensions nil))
            (let ((length (%read-u32 stream))
                  (type (%read-png-type stream)))
              (declare (ignore length))
              (when (equal type "IHDR")
                (let ((width (%read-u32 stream))
                      (height (%read-u32 stream)))
                  (when (and width height (plusp width) (plusp height))
                    (values width height))))))))
    (error () nil)))

(defun pdf-png-file-p (path)
  "True when PATH looks like a complete-enough PNG (signature and IHDR)."
  (and (probe-file path)
       (multiple-value-bind (width height) (pdf-png-dimensions path)
         (and width height (plusp width) (plusp height)))))

;;; ---------------------------------------------------------------------------
;;; Cache paths and pruning
;;; ---------------------------------------------------------------------------

(defun pdf-page-cache-path (document page dpi)
  "The cache path for PAGE at DPI; the file may not exist yet."
  (merge-pathnames
   (format nil "page-~d-~d.png" page dpi)
   (uiop:ensure-directory-pathname
    (pdf-document-cache-directory document))))

(defun pdf-page-png-path (document page dpi)
  (pdf-page-cache-path document page dpi))

(defun pdf-clear-page-cache (document page dpi)
  "Delete the cached PNG for PAGE at DPI; return its path."
  (let ((path (pdf-page-cache-path document page dpi)))
    (when (probe-file path)
      (ignore-errors (delete-file path)))
    path))

(defun %cache-png-files (directory)
  (when (uiop:directory-exists-p directory)
    (handler-case
        (append (uiop:directory-files directory "*.png")
                (mapcan #'%cache-png-files (uiop:subdirectories directory)))
      (error () '()))))

(defun pdf-prune-cache (&optional (root (or *pdf-cache-directory*
                                             (pdf-default-cache-directory)))
                                  keep)
  "Delete the oldest PNGs until the cache is under *PDF-CACHE-LIMIT*.

KEEP (the page just written) is never deleted, even when it alone is bigger than
the limit.  A NIL or non-positive limit disables pruning."
  (when (and *pdf-cache-limit* (plusp *pdf-cache-limit*))
    (let* ((root (uiop:ensure-directory-pathname root))
           (files (remove-if (lambda (path)
                               (and keep (equal (namestring path)
                                                (namestring keep))))
                             (%cache-png-files root)))
           (total (reduce #'+ files
                          :key (lambda (path) (or (pdf-file-size path) 0))
                          :initial-value (if keep
                                             (or (pdf-file-size keep) 0)
                                             0))))
      (when (> total *pdf-cache-limit*)
        (dolist (file (sort files #'< :key (lambda (path)
                                             (or (ignore-errors
                                                  (file-write-date path))
                                                 0))))
          (when (<= total *pdf-cache-limit*)
            (return))
          (let ((size (or (pdf-file-size file) 0)))
            (when (ignore-errors (delete-file file) t)
              (decf total size)))))))
  (values))

;;; ---------------------------------------------------------------------------
;;; Per-file locks
;;; ---------------------------------------------------------------------------

(defvar *pdf-render-locks* (make-hash-table :test #'equal))
(defvar *pdf-render-locks-lock* (bt:make-lock "pdf render lock table"))

(defun %render-lock (key)
  (bt:with-lock-held (*pdf-render-locks-lock*)
    (or (gethash key *pdf-render-locks*)
        (setf (gethash key *pdf-render-locks*)
              (bt:make-lock "pdf page render")))))

;;; ---------------------------------------------------------------------------
;;; Rendering
;;; ---------------------------------------------------------------------------

(defun %temporary-png (target)
  "A hidden sibling of TARGET that pdftoppm's PREFIX.png convention can produce.

The name must not contain a dot: SBCL escapes such a dot as a backslash when it
prints the prefix for the external command, and pdftoppm then writes a file
literally named `.page\\.part.png`.  A hyphen keeps the prefix clean, and using a
fixed prefix (rather than TARGET's name) also handles output paths that contain
dots.
"
  (let ((directory (uiop:pathname-directory-pathname target)))
    (merge-pathnames
     (make-pathname :name (format nil ".pdf-page-part-~d-~d"
                                  (get-universal-time) (random 1000000))
                    :type "png")
     directory)))

(defun %check-page (document page)
  (unless (and (integerp page)
               (<= 1 page (pdf-page-count document)))
    (error 'pdf-page-range-error
           :page page
           :page-count (pdf-page-count document))))

(defun %cache-valid-p (path)
  (pdf-png-file-p path))

(defmethod pdf-render-page ((document pdf-document) page
                            &key (dpi 96) output)
  "Return a PNG for PAGE at DPI, rendering only when the cache misses."
  (%check-page document page)
  (unless (and (integerp dpi) (plusp dpi))
    (error 'pdf-render-error
           :message (format nil "DPI 必须是正整数：~s" dpi)))
  (multiple-value-bind (points-wide points-high) (pdf-page-size document page)
    (let ((pixels (* (ceiling (* points-wide dpi) 72)
                     (ceiling (* points-high dpi) 72))))
      (when (and *pdf-max-page-pixels*
                 (> pixels *pdf-max-page-pixels*))
        (error 'pdf-render-error
               :message (format nil "页面在 ~d DPI 下约 ~d 像素，超过安全上限 ~d。"
                                dpi pixels *pdf-max-page-pixels*)))))
  (let* ((target (if output
                     (pathname output)
                     (pdf-page-cache-path document page dpi)))
         (force (not (null output)))
         (key (namestring target))
         (lock (%render-lock key))
         (rendered-p nil))
    (unless (and (not force) (%cache-valid-p target))
      (bt:with-lock-held (lock)
        (unless (and (not force) (%cache-valid-p target))
          ;; A corrupt old file must not be mistaken for a hit after the
          ;; backend fails: remove it before rendering so the next attempt
          ;; starts from a clean cache.
          (when (and (not force) (probe-file target))
            (ignore-errors (delete-file target)))
          (ensure-directories-exist target)
          (let ((temporary (%temporary-png target)))
            (unwind-protect
                 (progn
                   (pdf-backend-render-page
                    (pdf-document-backend document)
                    document page dpi temporary)
                   (unless (%cache-valid-p temporary)
                     (error 'pdf-render-error
                            :message (format nil "后端写出的不是有效 PNG：~a"
                                             (namestring temporary))))
                   (multiple-value-bind (width height)
                       (pdf-png-dimensions temporary)
                     (when (and *pdf-max-page-pixels*
                                (> (* width height) *pdf-max-page-pixels*))
                       (error 'pdf-render-error
                              :message (format nil "页面图 ~dx~d 超过安全上限。"
                                               width height))))
                   (uiop:rename-file-overwriting-target temporary target)
                   (setf rendered-p t))
              (ignore-errors (delete-file temporary)))))))
    (when (and rendered-p (not force))
      (pdf-prune-cache (pdf-document-cache-directory document) target))
    target))
