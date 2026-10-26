;;; PDF mode and its per-buffer state.
;;;
;;; The buffer contains exactly one PDF-PAGE item, is read-only, and keeps the
;;; document, page number and DPI in buffer-local properties.  No second copy of
;;; the document lives in the mode: switching pages replaces the item.
(cl:in-package #:pdf)

(eikonal.clim:define-command-table pdf-mode-table
  :inherit-from (api:fundamental-table))

;;; ---------------------------------------------------------------------------
;;; Buffer-local state
;;; ---------------------------------------------------------------------------

(defun pdf-buffer-document (buffer)
  "BUFFER's open PDF-DOCUMENT, or NIL."
  (and buffer
       (api:buffer-local-value buffer :pdf-document)))

(defun (setf pdf-buffer-document) (value buffer)
  (setf (api:buffer-local-value buffer :pdf-document) value))

(defun pdf-buffer-page-number (buffer)
  "The 1-based page currently shown in BUFFER; defaults to 1."
  (or (and buffer (api:buffer-local-value buffer :pdf-page-number)) 1))

(defun (setf pdf-buffer-page-number) (value buffer)
  (setf (api:buffer-local-value buffer :pdf-page-number) value))

(defun pdf-buffer-dpi (buffer)
  "The current render DPI of BUFFER; defaults to 96."
  (or (and buffer (api:buffer-local-value buffer :pdf-dpi)) 96))

(defun (setf pdf-buffer-dpi) (value buffer)
  (setf (api:buffer-local-value buffer :pdf-dpi) value))

(defun pdf-buffer-page (buffer)
  "The PDF-PAGE object currently in BUFFER, or NIL."
  (and buffer
       (api:buffer-local-value buffer :pdf-page)))

(defun (setf pdf-buffer-page) (value buffer)
  (setf (api:buffer-local-value buffer :pdf-page) value))

(defun pdf-buffer-page-count (buffer)
  (let ((document (pdf-buffer-document buffer)))
    (if document (pdf-page-count document) 0)))

(defun pdf-buffer-path (buffer)
  (let ((document (pdf-buffer-document buffer)))
    (and document (pdf-document-path document))))

(defun pdf-buffer-p (buffer)
  (not (null (pdf-buffer-document buffer))))

;;; ---------------------------------------------------------------------------
;;; Mode
;;; ---------------------------------------------------------------------------

(api:define-mode pdf-mode
    (:description "PDF"
     :lighter "PDF"
     :command-table 'pdf-mode-table
     :leave-hook 'pdf-mode-leave-hook)
  nil)

(defun pdf-mode-leave (buffer &optional mode)
  "Release the current page and clear the per-buffer PDF state."
  (declare (ignore mode))
  (when buffer
    (let ((page (pdf-buffer-page buffer)))
      (when page
        (pdf-page-release page)))
    (setf (pdf-buffer-page buffer) nil)
    (setf (pdf-buffer-document buffer) nil))
  nil)

(api:add-hook 'pdf-mode-leave-hook #'pdf-mode-leave)
