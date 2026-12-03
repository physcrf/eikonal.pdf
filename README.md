# eikonal.pdf

Read-only PDF page viewer for [eikonal](../eikonal/). 六个可安装包之一；版本/API/系统见
[eikonal 包索引](../eikonal/documentation/package-index.md)。

Status: **Phase 1 implemented** (2026-10-26). A PDF is opened with `M-x pdf-open`,
rendered one page at a time by an external CLI, and displayed as a CLIM pattern in
a read-only buffer. There is no native PDF parser yet; annotations, bookmarks,
text selection, search, forms, and editing remain out of scope.

The package also registers the `:pdf-page` platform tool (`platform.lisp`):
`platform-render-page` in core dispatches through `find-platform-provider`, and
the PDF package supplies validation/rendering and unregisters it on teardown.

Since IMG1 (2026-11-30) it also registers the `:PDF` screen provider for
`eikonal.image:image-object` (`image-provider.lisp`). Documents can therefore
store `(make-image "paper.pdf" :page N)` as a first-class image object: the
object saves/sorts without this package, while this package supplies page size
and the raster pattern. The older `pdf-image` / `make-pdf-image` object remains
for compatibility; `.eikon` pages use the short `pdf-image` constructor, which
serialization writes. `make-pdf-image` stays a Lisp constructor but is no longer
a page operator.

## Requirements

- SBCL and the sibling eikonal checkout (`eikonal.api`, `eikonal.clim`).
  `eikonal.image` 自 MG1（2026-12-03）起随 `../eikonal.eikon/` 分发，系统名不变；
  从目录归档安装本包时要把 `eikon` 一起装上（`pdf` 清单不声明 eikon 依赖，避免
  `load-package pdf` 顺带加载 eikon 文档模式；但 ASDF 需要 eikonal.image 系统在盘上）。
- One of:
  - `poppler-utils` (`pdfinfo` + `pdftoppm`), preferred; or
  - `mupdf-tools` (`mutool`), used when poppler is absent.
- For actual pixels on screen, the optional CLIM bitmap extension
  `eikonal.clim.bitmaps` (pulls in opticl). It is loaded on the first page draw;
  without it the page is measured from the PNG header and a placeholder explains
  why no bitmap is shown.
- `xdg-open` (Linux), `open` (macOS), or `cmd /c start` (Windows) for
  `M-x pdf-open-external`.

## Load

From a Lisp with ASDF/quicklisp:

```lisp
(asdf:load-system "eikonal.pdf")
```

As a normal eikonal package, the repository root has `eikonal-package.sexp`.
For a runtime-only load without copying anything into `~/.eikonal.d`, point
`EIKONAL_PACKAGE_PATH` at this checkout and load the package by name:

```sh
EIKONAL_PACKAGE_PATH="$HOME/.quicklisp/local-projects/eikonal.pdf" eikonal
```

```text
M-x load-package pdf
```

`M-x install-package` works too, but it expects a directory archive: put/copy
this checkout under `pdf-1.0.0/` inside one of the package archives
(`~/.eikonal.d/archives/<name>/`) first. Plain `(asdf:load-system "eikonal.pdf")`
remains the shortest path during development.

The manifest deliberately does **not** declare `:file-types ("pdf")`: eikonal's
file dispatcher currently sends unknown suffixes through the UTF-8 text reader,
so a PDF must be opened through `M-x pdf-open`, not `C-x C-f`. Registering a
binary file format belongs in a future `eikonal.api` entry point (design §8).

## Use

```text
M-x pdf-open               open a PDF
M-x pdf-open-external      hand the current PDF to the system viewer
M-x pdf-next-page          next page
M-x pdf-previous-page      previous page
M-x pdf-goto-page          jump to a page
M-x pdf-zoom-in/out/reset  discrete DPI levels 72..240
M-x pdf-fit-width          choose a DPI that fits the editor pane
M-x pdf-reload             re-read the file, keep the page if it still exists
M-x pdf-reload-page        render the current page again
M-x pdf-close              close the PDF buffer
```

In `pdf-mode` the same commands are bound to:

```text
n / SPC / PgDn    next page
p / Backspace     previous page
g                 go to page
+ / - / 0         zoom in / out / reset
f                 fit width
r                 re-render current page
E                 external viewer
q                 close
```

The buffer is named `*PDF: <file>*`, is read-only, and contains a one-line status
header (`file  第 n/N 页  NN%（NNN DPI）`) followed by exactly one page object.
Page changes replace both the header and the page instead of accumulating pages.

## Rendering and cache

Pages are rasterized by `pdftoppm -png` (or `mutool draw`) at the requested DPI.
The cache lives in `~/.eikonal.d/cache/pdf/<key>/page-<n>-<dpi>.png`, where the
key contains the absolute path, file mtime and file size. A failed render never
leaves a half-written page: the backend writes a temporary file and the viewer
renames it only after validating the PNG header. The default soft limit is
256 MB; oldest files by mtime are pruned first.

```lisp
(setf pdf:*pdf-cache-directory* #p"/tmp/pdf-cache/")
(setf pdf:*pdf-cache-limit* (* 512 1024 1024))
```

## Tests

The fixtures are fixed PDFs (one page, three pages, encrypted, corrupt); no TeX
is needed at test time.

```sh
sbcl --non-interactive --load tests/check-pdf.lisp
```

The audit checks backend selection, page counts and sizes, rendering, cache hits
and invalidation, the page object's metrics/pattern, buffer paging/read-only
state, corrupt/encrypted errors, missing tools, mutool fallback, cache pruning,
external-viewer argv, and command registration.

## Minimal text export

`pdf:write-text-pdf` lays a document out with the typeset kernel and writes a
minimal Helvetica text PDF (one page per typeset page). It is deliberately not a
full PDF writer: no fonts beyond Helvetica, no images, no `.eikon` parsing.

```lisp
(pdf:write-text-pdf #p"/tmp/page.pdf" document)
```

See `tests/check-pdf-write.lisp`.

## API boundary (v12)

The UI used to reach into `eikonal.editor.base::` for `show-buffer`,
`close-buffer`, `unique-buffer-name`, `editor-window` (fit-width), and
`set-editor-visible` / `frame-editor-visible-p` (opening a PDF reveals the
editor column when chat fills the frame). Since API v12 those six are exported
by `eikonal.api`, and `commands.lisp` calls them through that public surface —
no `::` reads remain. Buffer naming still uses `eikonal.esclados.utils:name`;
read-only/minor-mode and the buffer-closed hook come from `eikonal.base`. The
system therefore depends on `eikonal.editor`, `eikonal.esclados.utilities`,
`eikonal.text.editing` and `bordeaux-threads` explicitly. Everything else goes
through `eikonal.api`, `eikonal.clim`, and the backend protocol.

The design is in [docs/design.md](docs/design.md).
