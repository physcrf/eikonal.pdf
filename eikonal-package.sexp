(:name "pdf"
 :version "1.0.0"
 :api-version 13
 :kind :runtime
 :description "Read-only PDF viewer for eikonal"
 :summary "只读 PDF 页面查看器"
 :systems ("eikonal.pdf")
 :entry-system "eikonal.pdf"
 :requires ()
 :provides (:modes ("pdf-mode")
            :file-types ())
 :commands (com-pdf-fit-width
            com-pdf-goto-page
            com-pdf-next-page
            com-pdf-open
            com-pdf-open-external
            com-pdf-previous-page
            com-pdf-quit
            com-pdf-reload
            com-pdf-reload-page
            com-pdf-zoom-in
            com-pdf-zoom-out
            com-pdf-zoom-reset)
)
