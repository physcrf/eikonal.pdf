# eikonal.pdf

PDF 事务归口包：**只读页面查看器** + **原生 PDF 导出**。查看仍用外部 CLI 把单页
渲染成图像；导出在包内用纯 Common Lisp 写出 PDF，不经过 LaTeX/XeLaTeX，也不依赖
cl-pdf。五个可安装包之一。

## 查看

`M-x pdf-open` 打开 PDF，支持翻页/跳页、DPI 缩放、适合窗宽、重新载入、交给系统
查看器。注册 `:pdf-page` 平台工具（core 的 `platform-render-page` 通过 provider
分派，本包校验/渲染并在 teardown 时反注册）与 `:PDF` 屏幕 provider
（`image-provider.lisp`，使 `(make-image "paper.pdf" :page N)` 成为
`eikonal.image:image-object`；`.eikon` 写法 `(pdf …)`，Lisp 用 `pdf-image`/
`make-pdf-image`）。渲染后端优先 `poppler-utils`（`pdfinfo` + `pdftoppm`），回退
`mupdf-tools`（`mutool`）；显示像素需要可选 CLIM 位图扩展 `eikonal.clim.bitmaps`。
清单不声明 `eikon` 依赖；ASDF 需要 core 的 `eikonal.api`、`eikonal.image`、
`eikonal.editor.api`、`eikonal.typesetting`、`eikonal.export`、`eikonal.clim` 等
系统与 `salza2`、`bordeaux-threads`。

## 原生导出

`(pdf:write-pdf document pathname &key :page-size :margins :pages :metadata :bookmarks
:links :page-numbers :compress :font-fallbacks)`；`:page-size` 可用关键字或
`(宽 高)`（pt），`:margins` 为上右下左，`:pages` 为 `:all`、单页或页号列表。

在 `eikonal.pdf` 内完成：`eikonal.document` → `eikonal.typesetting` 排版/分页 → PDF
对象、页面内容、字体、图片、链接、书签、元数据，写出临时文件后原子替换目标。失败发
`pdf-write-error`（`pdf-write-error-stage`/`pdf-write-error-object`），清理临时文件，
旧 PDF 保持不动；返回写出的 pathname。

### 覆盖范围

- **文本/字体**：TrueType/TTC 完整解析并子集化嵌入（Identity-H、宽度、ToUnicode），
  按字符做拉丁/中文/符号回退；CFF/OTF（Noto CJK、Latin Modern Math 等）用 FreeType
  轮廓画成 PDF 路径，显示正确但不可选中/搜索（CFF 嵌入与不可见文本层后续补）；找不到
  字形或字体明确报错，不静默丢字。
- **结构**：块框（代码卡/表格/引用条/规则线/卡片）走现有
  `eikonal.typesetting.clim` 绘制代码；公式、行内对象、超链接通过 CLIM output
  record 翻译，不重算公式几何。公式字形是 `eikonal.math` 的轮廓输出记录
  （`OUTLINE-CONTOURS-OUTPUT-RECORD`）：导出器把一条记录里的多条轮廓一次写成
  PDF 路径并做非零环绕填充，分数/根号线仍走矩形记录。公式在 PDF 中是矢量轮廓，
  不可选中/搜索。
- **图片**：PNG/透明通道（SMask）、JPEG 直接 `DCTDecode` 嵌入；
  `eikonal.image:image-object`（含 SVG、PDF 页、DSL 等可解码来源）栅格化后嵌入；
  缺图片/无法解码走 `pdf-write-error(:image)`。
- **文档级**：多页、页码范围、页码、外部 URI 链接、内部链接（`#label` 对应标题的
  `:label`/`:id`）、标题大纲/书签、元数据、Flate 压缩。
- `write-text-pdf`/`write-plain-text`/`write-svg` 保留旧的最小行为；`M-x pdf-export`
  导出当前文档，有路径时默认输出同目录同名 `.pdf`，无路径回退 `~/eikonal.pdf`。

## 文件与测试

查看器与导出源码在本目录；清单为 `eikonal.pdf.asd`、`eikonal-package.sexp`、
`Makefile`。在仓库根运行 `make test`（`tests/check-*.lisp`）。
`tests/check-pdf-export.lisp` 用 `pdfinfo`/`pdftotext`/`pdffonts`/`pdfimages`/`mutool`
交叉校验文本/字体/图片/公式/链接/书签/范围/错误路径/压缩/原子覆盖/命令存在性（外部
工具只在测试里使用）；其中公式检查会把只含公式的页面栅格化，确认字形确实写进了
PDF（不是只留下分数线）。其余检查覆盖查看器、`:PDF` provider 与旧的最小文本导出。
