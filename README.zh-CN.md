# eikonal.pdf

[English](README.md) | 简体中文

为 [eikonal](https://github.com/physcrf/eikonal) 提供只读 PDF 页面查看与原生 PDF 导出。

`eikonal.pdf` 是一个可安装的 eikonal 包（`pdf`，版本 1.0.0，eikonal API 13）。
查看器用外部工具一次渲染一页，再作为 CLIM 位图显示；导出则在 Common Lisp 内
基于 eikonal 的 document 与排版模型生成 PDF，不调用 LaTeX、XeLaTeX，也不依赖
cl-pdf。

> **状态：** 1.0.0 —— 活跃开发中，可能破坏兼容性。公开的 eikonal 代码树不承诺
> API、文件格式或行为在不同版本之间保持兼容。

## 功能

- 只读 PDF 页面查看器：翻页、跳页、DPI 缩放、适合窗宽、重新载入，以及交给系统
  查看器。
- `eikonal FILE.pdf`、`C-x C-f`、`M-x pdf-open` 直接进入查看器，不把 PDF 当文本读。
- PDF 页作为文档图片对象：`(eikonal.image:make-image "paper.pdf" :page 3)`、
  `.eikon` 写法 `(pdf "paper.pdf" :page 3)`，以及 Lisp 构造器 `make-pdf-image`
  / `pdf-image`。
- `:pdf-page` 平台 provider，用于渲染单页和查询页数；本包负责校验与渲染，并在
  teardown 时反注册该 provider。
- 从 eikonal 文档原生导出 PDF：多页、页码范围、页码、元数据、标题大纲/书签、链接、
  图片、公式、字体嵌入与压缩。

## 要求

- Linux 上的 64 位 SBCL，以及 eikonal 核心 checkout。
- 查看器需要 `eikonal.clim`，以及以下任意一项：
  - `poppler-utils`（`pdfinfo`、`pdftoppm`），优先；
  - `mupdf-tools`（`mutool`）。
- 显示页面像素需要可选的 `eikonal.clim.bitmaps` 系统（Opticl），首次使用时加载。
  没有它时页面会显示为占位图，而不是让缓冲区失败。
- 原生导出不需要外部 PDF 或 TeX 工具；字体、图片和排版都来自 eikonal。
- `eikonal.harness` 不是 PDF 功能所需；它是编辑器默认的聊天/agent 后端。

## 安装

公开的 eikonal 仓库按同级目录放置：

```sh
mkdir -p ~/quicklisp/local-projects
cd ~/quicklisp/local-projects
git clone https://github.com/physcrf/eikonal.git
git clone https://github.com/physcrf/eikonal.clim.git
git clone https://github.com/physcrf/eikonal.harness.git # 默认编辑器工作流需要
git clone https://github.com/physcrf/eikonal.pdf.git
cd eikonal
EIKONAL_PACKAGE_AUTO_LOAD=all ./run.sh
```

包通过 `eikonal-package.sexp` 被发现。编辑器默认的自动加载模式是 `:selected`；
可以通过包管理器安装/选择 `pdf`（`M-x list-packages`），或在可信的本地工作区用
`EIKONAL_PACKAGE_AUTO_LOAD=all`。详见 [eikonal 包系统文档](https://github.com/physcrf/eikonal/blob/master/documentation/package-system.md)。

## 查看 PDF

在编辑器里用 `M-x pdf-open` 或 `C-x C-f`；在 shell 里：

```sh
eikonal paper.pdf
```

`pdf-mode` 是只读的：不支持文字选择、搜索或注释；页面以位图显示。

| 命令 | `pdf-mode` 默认按键 | 作用 |
| :--- | :--- | :--- |
| `pdf-next-page` | `n`、`Space`、`PageDown` | 下一页 |
| `pdf-previous-page` | `p`、`Backspace`、`PageUp` | 上一页 |
| `pdf-goto-page` | `g` | 跳到指定页 |
| `pdf-zoom-in` | `+` | 提高 DPI |
| `pdf-zoom-out` | `-` | 降低 DPI |
| `pdf-zoom-reset` | `0` | 恢复默认 DPI |
| `pdf-fit-width` | `f` | 适合窗格宽度 |
| `pdf-reload-page` | `r` | 重新渲染当前页 |
| `pdf-open-external` | `e`、`E` | 交给系统查看器 |
| `pdf-close` | `q` | 关闭 PDF 缓冲区 |

其他命令可通过 `M-x` 使用：`pdf-open`、`pdf-reload`、`pdf-export`；
`pdf-open-external` 在当前没有 PDF 缓冲区时会提示输入文件。

渲染出的页面缓存在 `~/.eikonal.d/cache/pdf/`，以绝对路径、修改时间和文件大小作为
缓存键。绑定 `pdf:*pdf-cache-directory*` 可以换位置；`pdf-clear-page-cache` 和
`pdf-prune-cache` 也由本包导出。

## 文档中的 PDF 页

PDF 页可以作为惰性文档图片对象使用：

```lisp
(pdf:make-pdf-image "paper.pdf" :page 3 :dpi 96)
```

在 `.eikon` 页面里可以写成：

```lisp
(pdf "paper.pdf" :page 3 :dpi 96)
```

页面在度量或绘制时才渲染；其导出 spec 保留 `:format :pdf`，不会在导出器真正需要
像素前就栅格化。本包还注册 `:PDF` 屏幕 provider，供
`eikonal.image:make-image` 使用。

## 原生 PDF 导出

用 `M-x pdf-export` 导出当前文档。默认输出路径是文档所在目录、同名 `.pdf`；没有
路径的文档回退到 `~/eikonal.pdf`。

Lisp 入口：

```lisp
(pdf:write-pdf document #p"paper.pdf"
              :page-size :a4
              :pages :all
              :bookmarks t
              :links t
              :page-numbers t)
```

`write-pdf` 接受：

- `:page-size` —— 关键字，或 `(宽 高)`（pt）。
- `:margins` —— `(上 右 下 左)`（pt）。
- `:pages` —— `:all`、单页页号，或页号列表。
- `:metadata` —— title/author/subject/keywords/creator/producer/creation-date。
- `:bookmarks`、`:links`、`:page-numbers`、`:compress`、`:font-fallbacks`。

导出器走 eikonal 的 document → typesetting → 分页流程，再写出 PDF 对象、页面内容、
字体、图片、链接、书签和元数据。它先写临时文件，再原子替换目标。失败时删除临时
文件、旧 PDF 保持不变，并发出 `pdf-write-error`（带
`pdf-write-error-stage` / `pdf-write-error-object`）；成功返回写出的 pathname。

### 覆盖范围

- **文本与字体：** TrueType/TTC 字体完整解析并以 Identity-H、宽度和 ToUnicode
  做子集嵌入，按字符做拉丁/中文/符号回退。CFF/OTF 字体（如 Noto CJK、Latin
  Modern Math）通过 FreeType 画成 PDF 路径，显示正确但目前不可选中/搜索。找不到
  字形或字体会明确报错，不静默丢字。
- **结构：** 代码卡、表格、引用条、规则线和卡片框沿用
  `eikonal.typesetting.clim` 的绘制代码；公式、行内对象和超链接通过 CLIM output
  record 翻译；公式使用 `eikonal.math` 的轮廓记录，写成矢量轮廓，不可选中。
- **图片：** PNG（含透明通道/SMask）和 JPEG（`DCTDecode`）直接嵌入；其他
  `eikonal.image:image-object` 来源（SVG、PDF 页、DSL 等）先栅格化再嵌入。缺图片
  或无法解码时以 stage `:image` 发 `pdf-write-error`。
- **文档级：** 多页、页码范围、页码、外部 URI 链接、内部链接（`#label` 对应标题的
  `:label`/`:id`）、标题大纲/书签、元数据、Flate 压缩。
- `write-text-pdf`、`write-plain-text`、`write-svg` 保留旧的最小行为。

## 开发与测试

在仓库根运行：

```sh
make test
```

测试需要同级的 eikonal checkout。导出检查会用 `pdfinfo`、`pdftotext`、`pdffonts`、
`pdfimages` 和 `mutool` 交叉校验写出的 PDF；这些外部工具只用于测试，不参与导出。
`make dist` 生成 `dist/pdf-1.0.0/` 包归档。

## 相关仓库

- [physcrf/eikonal](https://github.com/physcrf/eikonal) —— 编辑器核心、document
  模型、排版与 `.eikon` 渲染。
- [physcrf/eikonal.clim](https://github.com/physcrf/eikonal.clim) —— 查看器使用的
  CLIM/SDL3 GUI。
- [physcrf/eikonal.harness](https://github.com/physcrf/eikonal.harness) —— 编辑器
  默认的聊天/agent 运行时。
- [physcrf/eikonal.latex](https://github.com/physcrf/eikonal.latex) 与
  [physcrf/eikonal.knowledge](https://github.com/physcrf/eikonal.knowledge) ——
  LaTeX 导入/导出与知识库相关包。

## 许可与支持

本包采用 BSD 2-Clause 许可；见 [`LICENSE`](LICENSE)。ASDF 系统声明
`:license "BSD"`。

欢迎提交 issue 和 pull request，但这是个人项目：回复与合并没有保证。项目仍在
破坏性开发中，不承诺与旧版本兼容。
