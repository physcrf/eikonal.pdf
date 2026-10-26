;;; A rendered PDF page as an eikonal inline object.
;;;
;;; The object knows its PNG path and pixel size immediately; decoding the PNG
;;; into a CLIM pattern is deferred until the first measurement or draw.  That
;;; keeps opening a PDF fast and, more importantly, lets a missing bitmap
;;; reader degrade to a placeholder instead of making the whole buffer fail.
(cl:in-package #:pdf)

(defparameter *pdf-bitmap-support* :unknown
  "Whether EIKONAL.CLIM.BITMAPS has been loaded: :UNKNOWN, :LOADED or :FAILED.

The bitmap reader is an optional CLIM extension (it pulls in opticl).  Loading
it on first use means the PDF package itself still loads in a build without it.")

(defun %ensure-bitmap-support ()
  (ecase *pdf-bitmap-support*
    (:loaded t)
    (:failed nil)
    (:unknown
     (handler-case
         (progn
           (asdf:load-system "eikonal.clim.bitmaps")
           (setf *pdf-bitmap-support* :loaded)
           t)
       (error ()
         (setf *pdf-bitmap-support* :failed)
         nil)))))

(defclass pdf-page (api:image-object)
  ((document :initarg :document :reader pdf-page-document)
   (number :initarg :number :reader pdf-page-number)
   (dpi :initarg :dpi :reader pdf-page-dpi)
   (png :initarg :png :reader pdf-page-png)
   (width :initarg :width :reader pdf-page-width)
   (height :initarg :height :reader pdf-page-height)
   (%pattern :initform nil :accessor %pdf-page-pattern)
   (%pattern-tried-p :initform nil :accessor %pdf-page-pattern-tried-p)
   (%decode-error :initform nil :accessor pdf-page-decode-error))
  (:documentation "One page of a PDF, sized in pixels and drawn as a bitmap."))

(defun make-pdf-page (document number &key (dpi 96))
  "Render NUMBER at DPI and wrap the PNG as a PDF-PAGE."
  (let ((png (pdf-render-page document number :dpi dpi)))
    (multiple-value-bind (width height) (pdf-png-dimensions png)
      (unless (and width height)
        (error 'pdf-render-error
               :message (format nil "页面图不是有效的 PNG：~a" (namestring png))))
      (make-instance 'pdf-page
                     :document document
                     :number number
                     :dpi dpi
                     :png png
                     :width width
                     :height height))))

(defun pdf-page-release (page)
  "Drop PAGE's decoded pattern and failure state (used when replacing/closing)."
  (when page
    (setf (%pdf-page-pattern page) nil
          (%pdf-page-pattern-tried-p page) nil
          (pdf-page-decode-error page) nil))
  page)

(defun pdf-page-pattern (page)
  "PAGE's decoded CLIM pattern, or NIL when no bitmap reader is available.

Decoding is attempted once; a failure is remembered so a missing reader does not
cost a retry on every redisplay.  PDF-PAGE-RELEASE clears the attempt."
  (unless (%pdf-page-pattern-tried-p page)
    (setf (%pdf-page-pattern-tried-p page) t)
    (handler-case
        (if (%ensure-bitmap-support)
            (setf (%pdf-page-pattern page)
                  (eikonal.clim:make-pattern-from-bitmap-file
                   (pdf-page-png page)))
            (setf (pdf-page-decode-error page)
                  (make-condition
                   'pdf-error
                   :message
                   "缺少 PNG 位图解码器；加载 eikonal.clim.bitmaps 后可显示页面。")))
      (error (condition)
        (setf (pdf-page-decode-error page) condition))))
  (%pdf-page-pattern page))

(defmethod print-object ((page pdf-page) stream)
  (print-unreadable-object (page stream :type t)
    (format stream "~d/~d @~d dpi ~ax~a"
            (pdf-page-number page)
            (pdf-page-count (pdf-page-document page))
            (pdf-page-dpi page)
            (pdf-page-width page)
            (pdf-page-height page))))

;;; ---------------------------------------------------------------------------
;;; Inline object protocol
;;; ---------------------------------------------------------------------------

(defmethod api:inline-object-p ((page pdf-page))
  (declare (ignore page))
  t)

(defmethod api:inline-object-metrics ((page pdf-page) stream)
  (declare (ignore stream))
  (values (pdf-page-width page)
          (pdf-page-height page)
          0))

(defmethod api:draw-inline-object ((page pdf-page) stream x y ascent)
  (let ((pattern (pdf-page-pattern page)))
    (if pattern
        (eikonal.clim:draw-pattern* stream pattern x (- y ascent))
        (%draw-page-placeholder page stream x (- y ascent)))))

(defun %draw-page-placeholder (page stream x y)
  (let* ((width (pdf-page-width page))
         (height (pdf-page-height page))
         (condition (pdf-page-decode-error page)))
    (eikonal.clim:draw-rectangle* stream x y (+ x width) (+ y height)
                                  :filled t :ink eikonal.clim:+white+)
    (eikonal.clim:draw-rectangle* stream x y (+ x width) (+ y height)
                                  :filled nil :ink eikonal.clim:+gray40+)
    (eikonal.clim:draw-text* stream
                             (format nil "PDF page ~d (~d dpi)"
                                     (pdf-page-number page) (pdf-page-dpi page))
                             (+ x 16) (+ y 16)
                             :ink eikonal.clim:+gray20+)
    (eikonal.clim:draw-text* stream
                             (if condition
                                 (let ((message (princ-to-string condition)))
                                   (format nil "PNG decode failed: ~a"
                                           (subseq message 0
                                                   (min 100 (length message)))))
                                 "No PNG bitmap reader loaded (eikonal.clim.bitmaps).")
                             (+ x 16) (+ y 44)
                             :ink eikonal.clim:+gray40+)))

(eikonal.clim:define-presentation-type pdf-page-type ()
  :inherit-from t)

(defmethod api:inline-object-presentation-type ((page pdf-page))
  (declare (ignore page))
  'pdf-page-type)

(defmethod api:insert-document-object (buffer cursor (page pdf-page))
  (api:insert-nodes-at-cursor
   buffer cursor (list (api:make-inline-object page)))
  :object)
