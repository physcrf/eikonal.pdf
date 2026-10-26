# eikonal.pdf

Read-only PDF viewer for [eikonal](../eikonal/).

Status: **design only** — the framework is specified in [docs/design.md](docs/design.md);
no system is loadable yet.

Planned first version:

- package name: `pdf`
- ASDF system: `eikonal.pdf`
- open a PDF and page through rendered pages read-only
- no native PDF parser yet; rendering goes through an external CLI backend
- no annotations, bookmarks, text selection, forms, or PDF editing yet
- future annotation/bookmark work will add a separate object-level backend; the
  UI package will not grow its own PDF parser

The package is intentionally a normal eikonal package: it will ship with an
`eikonal-package.sexp` and be installable from a local archive.
