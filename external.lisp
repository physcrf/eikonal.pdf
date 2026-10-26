;;; Hand a PDF to the system's own viewer.
;;;
;;; This is the fallback that always exists, even when poppler/mupdf are not
;;; installed.  It is deliberately not used for pages: the editor never waits
;;; for it and it does not participate in the page cache.
(cl:in-package #:pdf)

(defparameter *pdf-external-viewer* nil
  "Command for M-x pdf-open-external.

NIL means the platform default (xdg-open on Linux, open on macOS, cmd /c start
on Windows).  A string is the executable; a list is the executable followed by
fixed arguments.  The PDF path is always appended as the last argument.")

(defun pdf-default-external-viewer ()
  "The platform's default opener as a command list."
  #+darwin '("open")
  #+win32 '("cmd" "/c" "start" "")
  #-(or darwin win32) '("xdg-open"))

(defun pdf-external-viewer-command (path)
  "The argv list for opening PATH with *PDF-EXTERNAL-VIEWER*.

Kept separate from PDF-LAUNCH-EXTERNAL so the audit can check the construction
without starting a process."
  (let* ((viewer (or *pdf-external-viewer* (pdf-default-external-viewer)))
         (arguments (etypecase viewer
                      (string (list viewer))
                      (list (mapcar (lambda (argument)
                                      (etypecase argument
                                        (string argument)
                                        (pathname (namestring argument))))
                                    viewer))))
         (path (namestring path)))
    (append arguments (list path))))

(defun pdf-launch-external (path)
  "Start the external viewer for PATH without waiting for it."
  (let ((path (handler-case (probe-file path) (error () nil))))
    (unless path
      (error 'pdf-error
             :message (format nil "没有这个文件：~a" path)))
    (handler-case
        (progn
          (uiop:launch-program (pdf-external-viewer-command path) :wait nil)
          path)
      (error (condition)
        (error 'pdf-error
               :message (format nil "启动外部查看器失败：~a" condition))))))
