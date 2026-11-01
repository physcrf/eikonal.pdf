;;;; eikonal.pdf — a read-only PDF page viewer for eikonal.
;;;;
;;;; The UI (mode, commands, page object) is here.  PDF parsing is deliberately
;;;; absent: pages are rasterized by an external CLI (pdftoppm or mutool) and
;;;; shown as CLIM patterns.  A future object-level pdf-kit backend can replace
;;;; BACKEND-CLI without changing the UI.
(defsystem "eikonal.pdf"
  :license "BSD"
  :description "Read-only PDF viewer for eikonal"
  ;; EIKONAL.EDITOR is used for SHOW-BUFFER / CLOSE-BUFFER / buffer naming,
  ;; which eikonal.api does not export yet (see README, "API gap").  Everything
  ;; else goes through EIKONAL.API and CLIM.
  :depends-on ("eikonal.api"
               "eikonal.typesetting"
               "eikonal.clim"
               "eikonal.editor"
               "eikonal.esclados.utilities"
               "eikonal.text.editing"
               "bordeaux-threads")
  :serial t
  :components ((:file "packages")
               (:file "backend")
               (:file "document")
               (:file "backend-cli")
               (:file "render")
               (:file "page-object")
               (:file "pdf-image")
               (:file "platform")
               (:file "external")
               (:file "mode")
               (:file "write")
               (:file "commands")))
