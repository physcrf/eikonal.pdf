# eikonal.pdf

Read-only PDF page viewing and native PDF export for
[eikonal](https://github.com/physcrf/eikonal).

`eikonal.pdf` is an installable eikonal package (`pdf`, version 1.0.0, eikonal
API 13). The viewer rasterizes one page at a time with an external tool and
displays it as a CLIM bitmap. Export is implemented in Common Lisp from
eikonal's document and typesetting models; it does not invoke LaTeX, XeLaTeX or
cl-pdf.

English | [简体中文](README.zh-CN.md)

> **Status:** 1.0.0 — active, breaking development. The public eikonal tree does
> not promise API, file-format or behavior compatibility between versions.

## Features

- A read-only PDF page viewer with page navigation, page jump, DPI zoom,
  fit-to-width, reload, and an external-viewer command.
- `eikonal FILE.pdf`, `C-x C-f`, and `M-x pdf-open` open PDFs in the viewer
  instead of treating them as text.
- PDF pages as document image objects: `(eikonal.image:make-image "paper.pdf"
  :page 3)`, the `.eikon` form `(pdf "paper.pdf" :page 3)`, and Lisp helpers
  `make-pdf-image` / `pdf-image`.
- A `:pdf-page` platform provider for rendering a page and querying a PDF's
  page count. The package validates and renders; the provider is unregistered
  on teardown.
- Native PDF export from eikonal documents: multi-page output, page ranges,
  page numbers, metadata, outline/bookmarks, links, images, formulas, font
  embedding, and compression.

## Requirements

- 64-bit SBCL on Linux and the eikonal core checkout.
- The viewer needs `eikonal.clim` and either:
  - `poppler-utils` (`pdfinfo`, `pdftoppm`), preferred, or
  - `mupdf-tools` (`mutool`).
- Displaying page pixels uses the optional `eikonal.clim.bitmaps` system
  (Opticl), loaded on first use. Without it, pages are drawn as placeholders
  rather than aborting the buffer.
- Native export needs no external PDF or TeX tools. Fonts, images and
  typesetting come from eikonal.
- `eikonal.harness` is not required for PDF functionality; it is the default
  chat/agent backend for the editor.

## Installation

The public eikonal checkouts are designed to sit side by side:

```sh
mkdir -p ~/quicklisp/local-projects
cd ~/quicklisp/local-projects
git clone https://github.com/physcrf/eikonal.git
git clone https://github.com/physcrf/eikonal.clim.git
git clone https://github.com/physcrf/eikonal.harness.git # default editor workflow
git clone https://github.com/physcrf/eikonal.pdf.git
cd eikonal
EIKONAL_PACKAGE_AUTO_LOAD=all ./run.sh
```

The package is discovered through `eikonal-package.sexp`. The editor's default
auto-load mode is `:selected`; install/select `pdf` through the package manager
(`M-x list-packages`), or use `EIKONAL_PACKAGE_AUTO_LOAD=all` in a trusted local
workspace. See the [eikonal package system
documentation](https://github.com/physcrf/eikonal/blob/master/documentation/package-system.md).

## Viewing PDFs

From the editor, use `M-x pdf-open` or `C-x C-f`. From the shell:

```sh
eikonal paper.pdf
```

`pdf-mode` is read-only. It has no text selection, search or annotation
support; pages are displayed as bitmaps.

| Command | Default key in `pdf-mode` | Effect |
| :--- | :--- | :--- |
| `pdf-next-page` | `n`, `Space`, `PageDown` | Next page |
| `pdf-previous-page` | `p`, `Backspace`, `PageUp` | Previous page |
| `pdf-goto-page` | `g` | Jump to a page |
| `pdf-zoom-in` | `+` | Increase the DPI |
| `pdf-zoom-out` | `-` | Decrease the DPI |
| `pdf-zoom-reset` | `0` | Reset to the default DPI |
| `pdf-fit-width` | `f` | Fit the page to the pane width |
| `pdf-reload-page` | `r` | Re-render the current page |
| `pdf-open-external` | `e`, `E` | Open in the system viewer |
| `pdf-close` | `q` | Close the PDF buffer |

The other commands are available through `M-x`: `pdf-open`, `pdf-reload` and
`pdf-export`; `pdf-open-external` prompts for a file when no PDF buffer is
current.

Rendered pages are cached under `~/.eikonal.d/cache/pdf/`, keyed by the
absolute path, modification time and size. Bind `pdf:*pdf-cache-directory*` to
use a different location; `pdf-clear-page-cache` and `pdf-prune-cache` are also
available.

## PDF pages in documents

A PDF page can be used as a lazy document image object:

```lisp
(pdf:make-pdf-image "paper.pdf" :page 3 :dpi 96)
```

The same object can be written in an `.eikon` page as:

```lisp
(pdf "paper.pdf" :page 3 :dpi 96)
```

The page is rendered when it is measured or drawn. The object's export spec
keeps `:format :pdf`, rather than rasterizing it until an exporter needs pixels.
The package also registers the `:PDF` screen provider consumed by
`eikonal.image:make-image`.

## Native PDF export

Use `M-x pdf-export` to export the current document. The default output path is
the document's directory and basename with the `.pdf` suffix; a document without
a path falls back to `~/eikonal.pdf`.

From Lisp:

```lisp
(pdf:write-pdf document #p"paper.pdf"
              :page-size :a4
              :pages :all
              :bookmarks t
              :links t
              :page-numbers t)
```

`write-pdf` accepts:

- `:page-size` — a keyword or `(width height)` in points.
- `:margins` — `(top right bottom left)` in points.
- `:pages` — `:all`, a single page number, or a list of page numbers.
- `:metadata` — title/author/subject/keywords/creator/producer/creation-date.
- `:bookmarks`, `:links`, `:page-numbers`, `:compress`, and
  `:font-fallbacks`.

The exporter runs eikonal's document → typesetting → pagination pipeline, then
writes PDF objects, page content, fonts, images, links, bookmarks and metadata.
It writes a temporary file and atomically replaces the target. On failure it
removes the temporary file, leaves the old PDF untouched, and signals
`pdf-write-error` with `pdf-write-error-stage` / `pdf-write-error-object`
accessors. It returns the written pathname.

### Coverage

- **Text and fonts:** TrueType/TTC fonts are parsed and subset-embedded with
  Identity-H, widths and ToUnicode, with per-character Latin/CJK/symbol
  fallback. CFF/OTF fonts (for example Noto CJK or Latin Modern Math) are drawn
  as PDF paths through FreeType; they display correctly but are not
  selectable/searchable yet. A missing glyph or font is reported, not silently
  dropped.
- **Structure:** code cards, tables, quote bars, rules and card boxes use the
  existing `eikonal.typesetting.clim` drawing code. Formulas, inline objects and
  hyperlinks are translated through CLIM output records; formulas use
  `eikonal.math` outline records and are written as vector outlines, not
  selectable text.
- **Images:** PNG (including alpha/SMask) and JPEG (`DCTDecode`) are embedded
  directly. Other `eikonal.image:image-object` sources (SVG, PDF pages, DSL,
  etc.) are rasterized before embedding. Missing or undecodable images raise
  `pdf-write-error` with stage `:image`.
- **Document level:** multi-page output, page ranges, page numbers, external
  URI links, internal links (`#label` matching a heading's `:label`/`:id`),
  heading outline/bookmarks, metadata, and Flate compression.
- `write-text-pdf`, `write-plain-text` and `write-svg` keep their older minimal
  behavior.

## Development and tests

Run the package tests from the repository root:

```sh
make test
```

The tests load a sibling eikonal checkout. Export checks cross-check the written
PDF with `pdfinfo`, `pdftotext`, `pdffonts`, `pdfimages` and `mutool`; those
external tools are used by tests, not by the exporter. `make dist` builds the
`dist/pdf-1.0.0/` package archive.

## Related

- [physcrf/eikonal](https://github.com/physcrf/eikonal) — editor core, document
  model, typesetting and `.eikon` rendering.
- [physcrf/eikonal.clim](https://github.com/physcrf/eikonal.clim) — CLIM/SDL3
  GUI used by the viewer.
- [physcrf/eikonal.harness](https://github.com/physcrf/eikonal.harness) — default
  chat/agent runtime for the editor.
- [physcrf/eikonal.latex](https://github.com/physcrf/eikonal.latex) and
  [physcrf/eikonal.knowledge](https://github.com/physcrf/eikonal.knowledge) —
  LaTeX import/export and the knowledge-base packages.

## License and support

The package is licensed under the BSD 2-Clause License; see
[`LICENSE`](LICENSE). The ASDF system declares `:license "BSD"`.

Issues and pull requests are welcome, but this is a personal project: responses
and merges are not guaranteed. The project is under breaking development;
compatibility with earlier versions is not promised.
