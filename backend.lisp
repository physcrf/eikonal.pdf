;;; The backend protocol: what the UI needs from a PDF renderer.
;;;
;;; The first version has exactly one implementation, PDF-CLI-BACKEND, which
;;; shells out to poppler/mupdf.  The protocol exists so that the viewer never
;;; learns how page counts or pixels are produced.  A future object-level
;;; backend can implement it without touching MODE.LISP or COMMANDS.LISP.
(cl:in-package #:pdf)

;;; ---------------------------------------------------------------------------
;;; Conditions
;;; ---------------------------------------------------------------------------

(define-condition pdf-error (error)
  ((message :initarg :message
            :initform "PDF 操作失败。"
            :reader pdf-error-message))
  (:report (lambda (condition stream)
             (write-string (pdf-error-message condition) stream)))
  (:documentation "所有 PDF 层错误的基类；MESSAGE 是直接给用户看的中文。"))

(define-condition pdf-backend-unavailable (pdf-error) ()
  (:documentation "没有可用的外部渲染后端。"))

(define-condition pdf-open-error (pdf-error) ()
  (:documentation "文件打不开、不是 PDF，或 pdfinfo/mutool 读不了它。"))

(define-condition pdf-render-error (pdf-error) ()
  (:documentation "后端没能把页面栅格化成 PNG。"))

(define-condition pdf-encrypted-error (pdf-open-error) ()
  (:documentation "PDF 需要密码；第一版不支持解密。"))

(define-condition pdf-page-range-error (pdf-error)
  ((page :initarg :page :reader pdf-page-range-error-page)
   (page-count :initarg :page-count :reader pdf-page-range-error-page-count))
  (:report (lambda (condition stream)
             (format stream "页码 ~d 超出范围（1..~d）。"
                     (pdf-page-range-error-page condition)
                     (pdf-page-range-error-page-count condition)))))

;;; ---------------------------------------------------------------------------
;;; The protocol
;;; ---------------------------------------------------------------------------

(defclass pdf-backend ()
  ()
  (:documentation "A source of page counts and rendered pages.  See BACKEND-CLI."))

(defgeneric pdf-backend-name (backend)
  (:documentation "Short name for messages, e.g. \"pdftoppm\".")
  (:method ((backend pdf-backend))
    (declare (ignore backend))
    "pdf"))

(defgeneric pdf-backend-available-p (backend)
  (:documentation "True when BACKEND can actually be used right now.")
  (:method ((backend pdf-backend))
    (declare (ignore backend))
    nil))

(defgeneric pdf-backend-metadata (backend path)
  (:documentation
   "Read PATH's metadata without opening a viewer document.
Returns three values: page count, encrypted-p, and page sizes as
\((page width-points height-points) ...).")
  (:method ((backend pdf-backend) path)
    (declare (ignore backend path))
    (error 'pdf-backend-unavailable
           :message "这个 PDF 后端不提供元数据。")))

(defgeneric pdf-open-document (backend path)
  (:documentation "Make a PDF-DOCUMENT for PATH; the default method is in DOCUMENT.LISP."))

(defgeneric pdf-close-document (backend document)
  (:documentation "Release anything BACKEND holds for DOCUMENT.  The CLI backend holds nothing.")
  (:method ((backend pdf-backend) document)
    (declare (ignore backend document))
    nil))

(defgeneric pdf-page-count (document)
  (:documentation "Number of pages in DOCUMENT.  The method is in DOCUMENT.LISP."))

(defgeneric pdf-page-size (document page)
  (:documentation
   "PAGE's MediaBox in PDF points, as (values width height).  The CLI backend
only knows the first page's size, so this is a best effort used by FIT-WIDTH.
The method is in DOCUMENT.LISP."))

(defgeneric pdf-render-page (document page &key dpi output)
  (:documentation
   "Return a PNG path for PAGE of DOCUMENT at DPI.
With OUTPUT, render exactly there; otherwise use the cache and render only on a
miss.  The default method is in RENDER.LISP."))

(defgeneric pdf-document-source-changed-p (document)
  (:documentation
   "True when DOCUMENT's file is no longer the mtime/size it was opened from.
The method is in DOCUMENT.LISP."))

(defgeneric pdf-backend-render-page (backend document page dpi output)
  (:documentation
   "Rasterize PAGE into OUTPUT (a PNG path).  BACKEND must write the file or
signal PDF-RENDER-ERROR; the caller owns atomic replacement and validation."))

(defvar *pdf-backend* nil
  "The last backend FIND-PDF-BACKEND chose, reused while it stays available.")

