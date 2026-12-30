;;;; eikonal.pdf — a read-only PDF page viewer for eikonal.
;;;;
;;;; The UI (mode, commands, page object) is here.  PDF parsing is deliberately
;;;; absent: pages are rasterized by an external CLI (pdftoppm or mutool) and
;;;; shown as CLIM patterns.  A future object-level pdf-kit backend can replace
;;;; BACKEND-CLI without changing the UI.
(defsystem "eikonal.pdf"
  :version "1.0.0"
  :license "BSD"
  :description "Read-only PDF viewer for eikonal"
  ;; Everything goes through EIKONAL.EDITOR.API and CLIM: SHOW-BUFFER /
  ;; CLOSE-BUFFER / BUFFER-NAME / FRAME-MAIN-SURFACE-PANE are exported since
  ;; v12, so neither EIKONAL.EDITOR nor the vendored ESCLADOS internals are
  ;; direct dependencies any more.
  :depends-on ("eikonal.api"
               "eikonal.base"
               "eikonal.image"
               "eikonal.editor.api"
               "eikonal.typesetting"
               "eikonal.typesetting.clim"
               "eikonal.export"
               "eikonal.clim.raster-image"
               "eikonal.theme"
               "eikonal.clim"
               "eikonal.text.editing"
               "salza2"
               "bordeaux-threads")
  :serial t
  :components ((:file "packages")
               (:file "backend")
               (:file "document")
               (:file "backend-cli")
               (:file "render")
               (:file "page-object")
               (:file "pdf-image")
               (:file "image-provider")
               (:file "platform")
               (:file "external")
               (:file "mode")
               (:file "pdf-writer")
               (:file "pdf-graphics")
               (:file "pdf-fonts")
               (:file "pdf-images")
               (:file "pdf-records")
               (:file "pdf-export")
               (:file "write")
               (:file "commands")))
