;;; The document model: one PDF file, its page count, and the cache identity
;;; derived from the file itself.
;;;
;;; Nothing here parses PDF.  The path/mtime/size triple is the cache key, and
;;; the backend supplies page count and (best effort) page size.  Changing the
;;; file changes the key, so an old page PNG can never be shown for a new
;;; version of the same path.
(cl:in-package #:pdf)

(defparameter *pdf-cache-directory* nil
  "Root of the page cache, or NIL for ~/.eikonal.d/cache/pdf/.

A test or a user who wants the cache elsewhere binds this before opening a PDF.")

(defparameter *pdf-cache-limit* (* 256 1024 1024)
  "Soft upper bound for the PNG cache, in bytes.  NIL disables pruning.")

(defun pdf-default-cache-directory ()
  "The cache root from DESIGN §5.2: ~/.eikonal.d/cache/pdf/."
  (merge-pathnames "cache/pdf/"
                   (merge-pathnames ".eikonal.d/" (user-homedir-pathname))))

(defun pdf-file-size (path)
  "PATH's size in bytes, or NIL when it cannot be read."
  (handler-case
      (with-open-file (stream path :direction :input
                                   :element-type '(unsigned-byte 8))
        (file-length stream))
    (error () nil)))

;;; ---------------------------------------------------------------------------
;;; Cache identity
;;; ---------------------------------------------------------------------------

(defun pdf-fnv1a-64 (string)
  "A deterministic 64-bit FNV-1a hash of STRING.

SXHASH would be cheaper but is only stable inside one Lisp image, and the cache
outlives the image."
  (loop with hash = #xCBF29CE484222325
        for character across string
        for byte = (char-code character)
        do (setf hash (logand #xFFFFFFFFFFFFFFFF
                              (* (logxor hash byte) #x100000001B3)))
        finally (return hash)))

(defun pdf-hex-string (integer &optional (width 16))
  "INTEGER in lower-case hex, left-padded to WIDTH characters."
  (let ((text (format nil "~(~x~)" integer)))
    (if (>= (length text) width)
        text
        (concatenate 'string (make-string (- width (length text))
                                          :initial-element #\0)
                     text))))

(defun pdf-safe-cache-name (name)
  "NAME reduced to something safe and readable in a cache directory name."
  (let ((stream (make-string-output-stream)))
    (loop for character across (or name "document")
          do (write-char (if (or (alphanumericp character)
                                 (member character '(#\- #\_)))
                             (char-downcase character)
                             #\-)
                         stream))
    (let ((text (string-trim "-" (get-output-stream-string stream))))
      (subseq (if (plusp (length text)) text "document")
              0 (min 40 (length text))))))

(defun pdf-cache-key (path mtime size)
  "The directory name for one version of PATH.

The key includes the absolute path, the modification time and the file size:
two PDFs with the same basename never share a directory, and editing a PDF in
place invalidates every page rendered from the old version."
  (let ((identity (format nil "~a|~a|~a"
                          (namestring path)
                          (or mtime 0)
                          (or size 0))))
    (format nil "~a-~a"
            (pdf-safe-cache-name (pathname-name path))
            (pdf-hex-string (pdf-fnv1a-64 identity)))))

(defun pdf-cache-directory (path mtime size)
  "The cache directory for PATH's current version."
  (merge-pathnames
   (format nil "~a/" (pdf-cache-key path mtime size))
   (uiop:ensure-directory-pathname (or *pdf-cache-directory*
                                       (pdf-default-cache-directory)))))

;;; ---------------------------------------------------------------------------
;;; The document
;;; ---------------------------------------------------------------------------

(defclass pdf-document ()
  ((path :initarg :path :reader pdf-document-path)
   (page-count :initarg :page-count :reader pdf-document-page-count)
   (backend :initarg :backend :reader pdf-document-backend)
   (cache-directory :initarg :cache-directory :reader pdf-document-cache-directory)
   (encrypted-p :initarg :encrypted-p :initform nil :reader pdf-document-encrypted-p)
   (mtime :initarg :mtime :reader pdf-document-mtime)
   (size :initarg :size :reader pdf-document-size)
   ;; ((page width-points height-points) ...); may be empty or only page 1.
   (page-sizes :initarg :page-sizes :initform '() :reader pdf-document-page-sizes))
  (:documentation "One open PDF; pages are rendered on demand, never held here."))

(defmethod print-object ((document pdf-document) stream)
  (print-unreadable-object (document stream :type t)
    (format stream "~s ~d page~:p"
            (file-namestring (pdf-document-path document))
            (pdf-document-page-count document))))

(defmethod pdf-open-document ((backend pdf-backend) path)
  "Open PATH through BACKEND after reading its metadata.

The returned document is a plain value: the CLI backend keeps no handle open, so
the file can be replaced or deleted while the viewer keeps its old pages."
  (let* ((path (handler-case (probe-file path) (error () nil)))
         (path (or path
                   (error 'pdf-open-error
                          :message (format nil "没有这个 PDF 文件：~a" path)))))
    (when (uiop:directory-exists-p path)
      (error 'pdf-open-error
             :message (format nil "这是一个目录，不是 PDF：~a" (namestring path))))
    (let* ((mtime (file-write-date path))
           (size (pdf-file-size path)))
      (unless size
        (error 'pdf-open-error
               :message (format nil "读不了这个文件：~a" (namestring path))))
      (multiple-value-bind (page-count encrypted-p page-sizes)
          (handler-case (pdf-backend-metadata backend path)
            (pdf-error (condition) (error condition))
            (error (condition)
              (error 'pdf-open-error
                     :message (format nil "读 PDF 信息失败：~a" condition))))
        (unless (and (integerp page-count) (plusp page-count))
          (error 'pdf-open-error
                 :message (format nil "这个 PDF 没有可显示的页面：~a"
                                  (namestring path))))
        (make-instance 'pdf-document
                       :path path
                       :page-count page-count
                       :backend backend
                       :cache-directory (pdf-cache-directory path mtime size)
                       :encrypted-p (not (null encrypted-p))
                       :mtime mtime
                       :size size
                       :page-sizes page-sizes)))))

(defmethod pdf-page-count ((document pdf-document))
  (pdf-document-page-count document))

(defmethod pdf-page-size ((document pdf-document) page)
  "PAGE's size in PDF points.  Falls back to US Letter when the backend did not
report a per-page box (pdfinfo only prints the first page's)."
  (let ((entry (assoc page (pdf-document-page-sizes document))))
    (if entry
        (values (second entry) (third entry))
        (let ((first (first (pdf-document-page-sizes document))))
          (if first
              (values (second first) (third first))
              (values 612 792))))))

(defmethod pdf-document-source-changed-p ((document pdf-document))
  "True when the file on disk is no longer the version DOCUMENT was opened from."
  (let* ((path (pdf-document-path document))
         (disk (handler-case (probe-file path) (error () nil))))
    (or (null disk)
        (let ((mtime (ignore-errors (file-write-date disk)))
              (size (pdf-file-size disk)))
          (or (null mtime)
              (null size)
              (/= mtime (pdf-document-mtime document))
              (/= size (pdf-document-size document)))))))
