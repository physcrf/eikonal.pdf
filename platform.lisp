;;;; eikonal.pdf — platform tool provider: render one PDF page to PNG.
;;;;
;;;; The editor's platform API only knows an abstract :PDF-PAGE tool.  This file
;;;; owns the actual validation and rendering, so core does not probe the PDF
;;;; package or call its symbols by name.
(cl:in-package #:pdf)

(defun platform-render-pdf-page (pdf page &key (dpi 96) root)
  "Render PAGE of PDF to PNG, returning (:PATH :PAGE :DPI).

PAGE and DPI must be positive integers.  When ROOT is given, PDF must live under
ROOT (the tool path fence); direct audit calls without ROOT skip that check."
  (unless (and (integerp page) (plusp page))
    (error "页号必须是正整数：~s" page))
  (unless (and (integerp dpi) (plusp dpi))
    (error "DPI 必须是正整数：~s" dpi))
  (when root
    (let ((truename (or (probe-file pdf)
                        (error "PDF 不存在：~a" pdf))))
      (unless (uiop:subpathp truename (uiop:ensure-directory-pathname root))
        (error "PDF 不在当前项目目录 ~a 下：~a" root pdf))))
  (let ((backend (find-pdf-backend)))
    (unless backend
      (error "没有可用的 PDF 后端（pdftoppm/mutool）。"))
    (let* ((document (pdf-open-document backend pdf))
           (count (pdf-page-count document)))
      (unless (<= 1 page count)
        (error "页号 ~a 超出范围 1..~a" page count))
      (list :path (namestring (pdf-render-page document page :dpi dpi))
            :page page
            :dpi dpi))))

(defun platform-pdf-page-count (pdf &key root)
  "Return PDF's page count through the same backend selection as rendering.

ROOT, when given, is the same path fence RENDER uses."
  (when root
    (let ((truename (or (probe-file pdf)
                        (error "PDF 不存在：~a" pdf))))
      (unless (uiop:subpathp truename (uiop:ensure-directory-pathname root))
        (error "PDF 不在当前项目目录 ~a 下：~a" root pdf))))
  (let ((backend (find-pdf-backend)))
    (unless backend
      (error "没有可用的 PDF 后端（pdftoppm/mutool）。"))
    (pdf-page-count (pdf-open-document backend pdf))))

(api:register-platform-provider :pdf-page
  :render #'platform-render-pdf-page
  :page-count #'platform-pdf-page-count)
