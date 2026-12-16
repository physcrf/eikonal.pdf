# eikonal.pdf

只读 PDF 页面查看器：用外部 CLI 把 PDF 单页渲染成图像，在只读 buffer 中按页浏览。
不实现原生 PDF 解析；批注、书签、文本选择、搜索、表单和编辑不在范围内。四个可安装
包之一。

## 能力

- `M-x pdf-open` 打开 PDF；逐页显示，支持上一页/下一页/跳页、DPI 缩放、适合窗宽、
  重新载入、交给系统查看器。
- 注册 `:pdf-page` 平台工具：core 的 `platform-render-page` 通过 provider 分派，
  本包负责校验/渲染并在 teardown 时反注册。
- 注册 `:PDF` 屏幕 provider（`image-provider.lisp`），使
  `(make-image "paper.pdf" :page N)` 成为 `eikonal.image:image-object`；
  `.eikon` 页面写法是 `(pdf …)`；Lisp 侧仍用 `pdf-image` / `make-pdf-image`
  构造对象。
- 渲染后端：优先 `poppler-utils`（`pdfinfo` + `pdftoppm`），回退 `mupdf-tools`
  （`mutool`）；真正显示像素需要可选 CLIM 位图扩展 `eikonal.clim.bitmaps`。
- 本包清单不声明 eikon 依赖，避免加载 pdf 包时顺带加载 eikon 文档模式；ASDF 需要
  core 的 `eikonal.image` 系统在盘上。

## 文件与测试

- 源码：`backend-cli.lisp`、`backend.lisp`、`document.lisp`、`mode.lisp`、
  `commands.lisp`、`page-object.lisp`、`image-provider.lisp`、`pdf-image.lisp`、
  `platform.lisp`、`render.lisp`、`write.lisp`
- 构建清单：`eikonal.pdf.asd`、`eikonal-package.sexp`、`Makefile`
- 测试：在仓库根运行 `make test`

本仓库只保留本 README 一页简报；旧 docs/design 与归档文档已清理。
