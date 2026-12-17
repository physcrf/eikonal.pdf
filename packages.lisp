;;; The PDF viewer package.  The public surface is re-exported here; tests and
;;; the REPL use the same names the commands do.
(cl:defpackage #:pdf
  (:use #:common-lisp)
  (:local-nicknames
   (#:api #:eikonal.editor.api)
   (#:clim #:eikonal.clim)
   (#:clime #:eikonal.clim.extensions)
   (#:ts #:eikonal.typesetting)
   (#:tsclim #:eikonal.typesetting.clim)
   (#:doc #:eikonal.document)
   (#:export #:eikonal.export)
   (#:climi #:eikonal.clim.internals))

  (:export
   ;; backend protocol and conditions
   #:pdf-error
   #:pdf-write-error
   #:pdf-write-error-message
   #:pdf-write-error-stage
   #:pdf-write-error-object
   #:pdf-error-message
   #:pdf-backend-unavailable
   #:pdf-open-error
   #:pdf-render-error
   #:pdf-encrypted-error
   #:pdf-page-range-error
   #:pdf-backend
   #:pdf-backend-name
   #:pdf-backend-available-p
   #:pdf-open-document
   #:pdf-close-document
   #:pdf-page-count
   #:pdf-page-size
   #:write-pdf
   #:write-text-pdf
   #:write-plain-text
   #:write-svg
   #:pdf-render-page
   #:pdf-backend-metadata
   #:pdf-backend-render-page
   #:*pdf-pdfinfo-program*
   #:*pdf-pdftoppm-program*
   #:*pdf-mutool-program*
   #:pdf-cli-backend
   #:make-cli-backend
   #:find-pdf-backend
   #:pdf-require-backend
   #:*pdf-backend*
   #:pdf-cli-backend-renderer
   #:pdf-cli-backend-pdfinfo
   #:pdf-cli-backend-pdftoppm
   #:pdf-cli-backend-mutool
   #:pdf-cli-backend-render-count

   ;; the document
   #:pdf-document
   #:pdf-document-path
   #:pdf-document-page-count
   #:pdf-document-backend
   #:pdf-document-cache-directory
   #:pdf-document-encrypted-p
   #:pdf-document-mtime
   #:pdf-document-size
   #:pdf-document-page-sizes
   #:pdf-document-page-size
   #:pdf-document-source-changed-p
   #:pdf-file-size

   ;; cache and rendering
   #:*pdf-cache-directory*
   #:*pdf-cache-limit*
   #:*pdf-max-page-pixels*
   #:pdf-default-cache-directory
   #:pdf-cache-key
   #:pdf-cache-directory
   #:pdf-page-png-path
   #:pdf-page-cache-path
   #:pdf-clear-page-cache
   #:pdf-prune-cache
   #:pdf-png-dimensions
   #:pdf-png-file-p
   #:pdf-dpi-levels
   #:pdf-next-dpi
   #:pdf-previous-dpi

   ;; the page object
   #:pdf-page
   #:make-pdf-page
   #:pdf-page-document
   #:pdf-page-number
   #:pdf-page-dpi
   #:pdf-page-png
   #:pdf-page-width
   #:pdf-page-height
   #:pdf-page-pattern
   #:pdf-page-release
   #:pdf-page-decode-error

   ;; pdf-image: lightweight page reference for documents
   #:pdf-image
   #:pdf
   #:make-pdf-image
   #:pdf-image-path
   #:pdf-image-page
   #:pdf-image-dpi
   #:pdf-image-page-object
   #:pdf-image-error
   #:pdf-image-release-page
   #:pdf-image-resolved-path

   ;; mode / buffer-local state
   #:pdf-mode
   #:pdf-mode-table
   #:pdf-buffer-document
   #:pdf-buffer-page-number
   #:pdf-buffer-dpi
   #:pdf-buffer-page
   #:pdf-buffer-page-count
   #:pdf-buffer-path
   #:pdf-buffer-p

   ;; commands and the buffer entry points behind them
   #:pdf-open
   #:pdf-open-external
   #:pdf-next-page
   #:pdf-previous-page
   #:pdf-goto-page
   #:pdf-zoom-in
   #:pdf-zoom-out
   #:pdf-zoom-reset
   #:pdf-fit-width
   #:pdf-reload
   #:pdf-reload-page
   #:pdf-close
   #:pdf-make-buffer
   #:pdf-show-page
   #:pdf-coerce-page-number
   #:pdf-page-status-string
   #:pdf-resolve-input-path

   ;; external viewer
   #:*pdf-external-viewer*
   #:pdf-external-viewer-command
   #:pdf-launch-external
   #:pdf-default-external-viewer))
