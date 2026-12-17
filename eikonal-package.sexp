(:name "pdf"
 :version "1.0.0"
 :api-version 13
 :kind :runtime
 :description "PDF viewer and native PDF exporter for eikonal"
 :summary "PDF 查看与原生导出"
 :systems ("eikonal.pdf")
 :entry-system "eikonal.pdf"
 :requires ()
 :provides (:modes ("pdf-mode")
            :file-types ())
 :commands (com-pdf-export
            com-pdf-fit-width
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
