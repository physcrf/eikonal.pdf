;;;; eikonal.pdf — a read-only PDF page viewer for eikonal.
;;;;
;;;; The UI (mode, commands, page object) is here.  PDF parsing is deliberately
;;;; absent: pages are rasterized by an external CLI (pdftoppm or mutool) and
;;;; shown as CLIM patterns.  A future object-level pdf-kit backend can replace
;;;; BACKEND-CLI without changing the UI.
(defsystem "eikonal.pdf"
  :license "BSD"
  :description "Read-only PDF viewer for eikonal"
  ;; EIKONAL.EDITOR is still on the depends-on list.  The SHOW-BUFFER /
  ;; CLOSE-BUFFER / buffer-naming entry points it was originally added for are
  ;; exported by eikonal.api since v12, so this dependency is due a re-audit;
  ;; everything else goes through EIKONAL.API and CLIM.
  :depends-on ("eikonal.api"
               "eikonal.image"
               "eikonal.editor.api"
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
               (:file "image-provider")
               (:file "platform")
               (:file "external")
               (:file "mode")
               (:file "write")
               (:file "commands")))
