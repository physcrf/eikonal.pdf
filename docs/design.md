# eikonal.pdf — 基础框架

> 状态：**Phase 1 已实现**（2026-10-26）。下面的设计保留为范围与取舍的依据；
> 实现注记见每节末尾的「实现」段和本文末尾的「实现状态」。
> 目标包：`pdf`；ASDF 系统：`eikonal.pdf`。

## 0. 一句话

**第一版是一个只读 PDF 页面查看器：用外部 CLI 把页面栅格化成 PNG，再用 eikonal 的
image object 显示；不解析 PDF 对象，不做批注/书签。**

> 实现：页面对象是 `PDF-PAGE`，直接实现 `EIKONAL.API` 的 inline object 协议，
> 不依赖 `eikonal.image` 包。PNG 解码仍交给 CLIM 的
> `MAKE-PATTERN-FROM-BITMAP-FILE`；可选的 `eikonal.clim.bitmaps` 在第一次绘制时
> 才加载，缺它时页面按 PNG 头尺寸留位并画占位框，不会让缓冲区打不开。


这是刻意的分层：

```text
eikonal.pdf      查看器 UI：模式、翻页、缩放、缓存
pdf-cli backend  外部进程：pdfinfo / pdftoppm / mutool
pdf-kit          以后做批注/书签时的对象级后端，不是第一版
```

## 1. 第一版范围

### 1.1 要做

- `M-x pdf-open` 打开一个 PDF；
- 读取页数；
- 只读页面视图；
- 上一页 / 下一页 / 跳页；
- 放大 / 缩小 / 适应窗口（基础级别）；
- 重新加载；
- 页面渲染缓存；
- 外部查看器 fallback；
- 缺少后端工具时给出明确提示；
- 损坏/加密 PDF 不崩溃。

### 1.2 明确不做

- 不解析 PDF 对象；
- 不做批注、高亮、便签、墨迹；
- 不做书签/outline；
- 不做文本选择、搜索、复制；
- 不做表单、链接、附件；
- 不做 PDF 编辑/导出；
- 不把 PDF 嵌进 `.eikon`；
- 不实现 native PDF 库；
- 不运行 PDF 里的 JavaScript。

## 2. 命名与目录

```text
eikonal.pdf/
  eikonal.pdf.asd
  packages.lisp
  backend.lisp          ; 后端协议与可用性检测
  backend-cli.lisp      ; pdfinfo / pdftoppm / mutool
  document.lisp         ; pdf-document、页数、路径、缓存
  render.lisp           ; 页面渲染、缓存、PNG 尺寸
  page-object.lisp      ; PDF 页面作为 inline object
  mode.lisp             ; pdf-mode
  commands.lisp         ; M-x pdf-open / pdf-next-page / ...
  external.lisp         ; xdg-open 等外部查看器
  eikonal-package.sexp
  tests/
    fixtures/
    check-pdf.lisp
  README.md
  docs/design.md
```

包清单：

```lisp
(:name "pdf"
 :version "1.0.0"
 :api-version 13
 :kind :runtime
 :description "Read-only PDF viewer for eikonal"
 :systems ("eikonal.pdf")
 :entry-system "eikonal.pdf"
 :requires ()
 ;; 第一版不声明 :file-types "pdf"：核心还没有二进制文件格式入口，
 ;; 由 M-x pdf-open 显式打开，避免 .pdf 被当 UTF-8 文本读。
 :provides (:modes ("pdf-mode")))
```

ASDF（实际顺序与依赖；`document` 放在 `backend-cli` 前面，后端方法要引用
`pdf-document` 类）：

```lisp
(defsystem "eikonal.pdf"
  :license "BSD"
  :description "Read-only PDF viewer for eikonal"
  ;; EIKONAL.EDITOR 只用于 SHOW-BUFFER / CLOSE-BUFFER / buffer 命名这几个
  ;; api 还没导出的入口；其余走 EIKONAL.API 与 CLIM。
  :depends-on ("eikonal.api" "eikonal.clim" "eikonal.editor"
               "eikonal.esclados.utilities" "eikonal.text.editing"
               "bordeaux-threads")
  :serial t
  :components ((:file "packages")
               (:file "backend")
               (:file "document")
               (:file "backend-cli")
               (:file "render")
               (:file "page-object")
               (:file "external")
               (:file "mode")
               (:file "commands")))
```

第一版只有一个系统。以后批注/书签的对象级后端拆成 `pdf-kit` 或
`eikonal.pdf.core`，不塞进这个 UI 系统。


## 3. 后端协议

第一版不直接依赖 PDF 解析库，只定义最小后端：

```lisp
(defgeneric pdf-backend-available-p (backend))
(defgeneric pdf-open-document (backend path))
(defgeneric pdf-close-document (backend document))

(defgeneric pdf-page-count (document))
(defgeneric pdf-page-size (document page))     ; 可选
(defgeneric pdf-render-page (document page &key dpi output))
```

第一版实现：

```text
pdf-cli-backend
  pdfinfo       → 页数、页面尺寸、加密状态
  pdftoppm      → 页面 PNG
  mutool draw   → pdftoppm 不可用时的 fallback
```

优先级：

```text
pdftoppm (poppler-utils)
  → mutool draw (mupdf-tools)
  → 外部查看器
  → 报错并给出安装提示
```

后端只产生：

- 页数；
- 页面尺寸（可选）；
- 指定页的 PNG 文件。

它不返回 PDF 对象树，也不支持批注/书签。
以后 `pdf-kit` 可以替换这一层，而不改 UI。

## 4. 文档与页面模型

```lisp
(defclass pdf-document ()
  ((path :initarg :path :reader pdf-document-path)
   (page-count :initarg :page-count :accessor pdf-document-page-count)
   (backend :initarg :backend :reader pdf-document-backend)
   (cache-directory :initarg :cache-directory :reader pdf-document-cache-directory)
   (encrypted-p :initform nil :accessor pdf-document-encrypted-p)
   (mtime :initform nil :accessor pdf-document-mtime)))

(defclass pdf-page (api:image-object)
  ((document :initarg :document :reader pdf-page-document)
   (number :initarg :number :reader pdf-page-number)       ; 1-based
   (dpi :initarg :dpi :accessor pdf-page-dpi)
   (png :initarg :png :reader pdf-page-png)
   (%pattern :initform nil :accessor pdf-page-pattern)
   (%width :initform nil :accessor pdf-page-width)
   (%height :initform nil :accessor pdf-page-height))
  (:documentation "一个 PDF 页面，作为 eikonal 的 inline object。"))
```

- `pdf-page` 实现 `eikonal.api` 的 inline object 协议：
  - `inline-object-p` → `t`
  - `inline-object-metrics` → PNG 的宽高
  - `draw-inline-object` → 画 PNG pattern
- 一个 `pdf-mode` 缓冲区第一版放一行状态 header + **当前一页**的 `pdf-page` 对象；
- 翻页时替换对象，不保留所有页的对象；
- 以后批注层可以在这个对象上叠加矢量绘制，不需要改文档模型。

## 5. 页面渲染与缓存

### 5.1 渲染

```text
pdf-render-page(document, page, dpi)
  → cache/<pdf-key>/page-<n>-<dpi>.png
```

- 先查缓存，存在且 mtime 匹配就直接用；
- 否则调用 `pdftoppm` / `mutool`；
- 写临时文件，成功后 rename；
- 失败保留原缓存，不写半成品；
- 同一页同一 DPI 只渲染一次。

### 5.2 缓存目录

```text
~/.eikonal.d/cache/pdf/<pdf-key>/
  page-1-96.png
  page-1-144.png
```

`pdf-key` 至少要包含：

- 绝对路径；
- 文件 mtime；
- 文件大小。

这样同名不同文件、文件更新后都不会误用旧图。

第一版不做复杂 LRU；可以加一个简单上限（例如 256 MB），超出时按 mtime 删旧文件。

### 5.3 页面尺寸

- 优先从 PNG 读出；
- 没有 PNG 时可用 `pdfinfo` 的页面尺寸 × DPI 估算；
- 页面旋转在渲染阶段由 `pdftoppm` 处理，第一版不单独建模。

## 6. UI

### 6.1 `pdf-mode`

一个只读文本缓冲区，里面只有一个 `pdf-page` 对象。

```text
*buffer*  PDF: paper.pdf  1/12  100%
```

第一版不要求连续滚动；一页一屏，翻页时替换对象。

> 实现：header 常驻在缓冲区第 0 行（普通文本），第 1 行是唯一的 `pdf-page` 对象。
> 这样光标落在 header 上是正常高度，不会在整页上画一根竖线；页码/百分比/DPI 同时
> 也由打开、翻页、缩放后的 minibuffer 状态消息显示。

按键：

```text
n / SPC / PgDn   下一页
p / Backspace    上一页
g                跳到指定页
+ / -            放大 / 缩小
0                重置缩放
f                适应窗口宽度（第一版可选）
r                重新渲染当前页
E                外部查看器打开
q                关闭
```

### 6.2 缩放

第一版使用离散 DPI：

```text
72 / 96 / 120 / 144 / 192 / 240
```

`+`/`-` 在这些档位之间移动；`0` 回到 96。
“适应窗口宽度”需要读取 pane 宽度，第一版可以作为可选命令。

### 6.3 翻页

- `pdf-next-page`：页号 +1，渲染，替换页面对象；
- `pdf-previous-page`：页号 -1；
- `pdf-goto-page`：读页号；
- 边界处只提示，不报错；
- 翻页时保留 DPI。

### 6.4 模式与缓冲区

- 缓冲区名：`*PDF: <file>*`；
- 主模式：`pdf-mode`；
- 只读：`read-only-mode`；
- 缓冲区本地保存：
  - `pdf-document`
  - 当前页号
  - DPI
- 关闭缓冲区时释放 pattern 缓存。

## 7. 命令

```text
M-x pdf-open              打开 PDF
M-x pdf-open-external     用外部查看器打开
M-x pdf-next-page
M-x pdf-previous-page
M-x pdf-goto-page
M-x pdf-zoom-in
M-x pdf-zoom-out
M-x pdf-zoom-reset
M-x pdf-reload
M-x pdf-fit-width          可选
```

`pdf-open`：

1. 读文件存在性；
2. 检测后端；
3. 读页数；
4. 打开/复用缓冲区；
5. 渲染第一页并显示。

没有后端工具时：

```text
没有 PDF 渲染后端。安装 poppler-utils（pdftoppm）或 mupdf-tools（mutool），
或用 M-x pdf-open-external 交给系统查看器。
```

## 8. 文件打开与 API 缺口

当前 eikonal 的文件格式分派登记 `.eikon`；旧 `.eik` 已退役按纯文本，其他后缀也按 UTF-8 文本读。
`.pdf` 直接 `C-x C-f` 会被当文本读，这是错误的。

第一版有两种处理：

1. **只提供 `M-x pdf-open`**，不把 `.pdf` 注册成文件格式；
2. 如果要在 `C-x C-f` 里直接识别 `.pdf`，需要先给 `eikonal.api` 增加二进制/自定义文件格式入口：

```lisp
eikonal.api:register-file-format
eikonal.api:open-buffer-for-format
```

当前建议第一版走 1，避免为 PDF 改核心文件格式机制。
等 PDF 包稳定后，再把 `:pdf` 文件格式提升成 API。

## 9. 外部查看器

`pdf-open-external`：

```lisp
(uiop:launch-program
 (list *pdf-external-viewer* path))
```

默认按平台选择：

```text
Linux: xdg-open
macOS: open
Windows: cmd /c start
```

`*pdf-external-viewer*` 可配置；命令不阻塞编辑器。
外部查看器是 fallback，不参与页面缓存。

## 10. 错误与安全

PDF 是不可信输入。第一版原则：

- 不解析 PDF 结构；只调用外部 CLI；
- 不在编辑器进程里执行 PDF JavaScript；
- 不打开附件/嵌入文件；
- 加密 PDF：
  - `pdfinfo` 能读页数就只读显示；
  - 需要密码时第一版不支持，明确提示；
- 损坏 PDF：
  - 后端错误显示在 minibuffer；
  - 不留半成品缓存；
- 外部命令参数使用列表，不拼 shell 字符串；
- 临时文件放缓存目录，权限默认用户可写。

## 11. 测试

fixtures：

```text
tests/fixtures/one-page.pdf
tests/fixtures/three-pages.pdf
tests/fixtures/encrypted.pdf       ; 只测错误路径，不要求解密
tests/fixtures/corrupt.pdf
```

测试不要求 TeX；PDF 用固定小文件。

断言：

- 后端检测：有 `pdftoppm` 用 `pdftoppm`，没有则 `mutool`；
- `pdfinfo` 页数解析；
- 渲染第 1 页产生 PNG；
- 缓存命中不重复调用后端；
- 文件 mtime 变化后缓存失效；
- 页面对象 metrics 来自 PNG；
- 翻页边界；
- 缺工具时给出明确错误；
- 损坏 PDF 不崩溃；
- 外部查看器命令构造正确（不实际启动）。

```sh
sbcl --non-interactive --load tests/check-pdf.lisp
```

## 12. 里程碑

### Phase 0：本设计

- 定只读查看器范围、CLI 后端、页面对象、缓存、命令。

### Phase 1：只读单页查看器

- `pdf-open`；
- 页数；
- 渲染第一页；
- 上下页/跳页；
- 缩放；
- 缓存；
- 外部查看器 fallback。

### Phase 2：阅读体验

- 连续滚动或双页；
- 适应窗口；
- 页面标签；
- 更细的缓存管理；
- `.pdf` 文件格式 API 接入。

### Phase 3：书签只读

需要对象级后端：

```text
pdf-kit outline → pdf-outline-mode → 跳转
```

### Phase 4：批注

需要对象级后端：

```text
pdf-kit annotations
  → 页面 overlay
  → 批注列表
  → 增量保存
```

Phase 3/4 不在 `eikonal.pdf` 里自己解析 PDF；届时引入 `pdf-kit`（PDFium /
Poppler / MuPDF 后端），`eikonal.pdf` 只保留 UI。

## 13. 最终边界

第一版最终目标：

> **一个只读、稳定、可缓存的 PDF 页面查看器。**

不追求：

- PDF 编辑器；
- 批注/书签（后续独立阶段）；
- 文本选择/搜索；
- 原生 PDF 渲染；
- PDF 导出；
- 完整阅读器。

## 14. 开放决策

1. 第一版是否只做单页视图？建议是；连续滚动后续。
2. `.pdf` 是否先不注册文件格式？建议是；用 `M-x pdf-open`，不在清单里声明
   `:file-types "pdf"`，等核心补二进制文件格式入口后再接。
3. 后端优先 `pdftoppm` 还是 `mutool`？建议 `pdftoppm`，`mutool` fallback。
4. 缓存目录是否放 `~/.eikonal.d/cache/pdf/`？建议是。
5. 是否需要 `pdf-fit-width` 进第一版？建议可选，不阻塞核心。

实现时五条都按建议落地；`pdf-fit-width` 也做了。

## 15. 实现状态（2026-10-26）

Phase 1 完成，代码与测试都在本仓库：

```text
backend.lisp       协议、条件、后端缓存
document.lisp      文档、mtime/size、缓存 key
backend-cli.lisp   pdfinfo / pdftoppm / mutool
render.lisp        原子渲染、PNG 头校验、缓存、锁、LRU
page-object.lisp   pdf-page（inline object）、延迟解码、占位
external.lisp      外部查看器 argv
mode.lisp          pdf-mode、缓冲区内状态
commands.lisp      命令、按键、缓冲区生命周期
tests/check-pdf.lisp
```

实际取舍与设计的小差异：

- 后端协议多了 `PDF-BACKEND-METADATA`（一次返回页数/加密/页面尺寸）和
  `PDF-BACKEND-RENDER-PAGE`（只负责把一页写成 PNG）；`PDF-RENDER-PAGE` 仍是对外的
  统一入口，管缓存和原子替换。
- `pdf-page` 的 PNG 解码是延迟的，且 `eikonal.clim.bitmaps` 可选；缺 bitmap reader
  时显示占位框，而不是报错。
- 页面状态放在 buffer-local properties（`pdf-buffer-document` /
  `pdf-buffer-page-number` / `pdf-buffer-dpi` / `pdf-buffer-page`），没有单独的
  mode-state 类；关闭缓冲区由 `buffer-closed-hook` 释放 pattern。
- `pdf-reload-page` 用 `:OUTPUT` 走临时文件 + rename，后端失败时旧缓存页仍在。
- `pdf-fit-width` 已实现，按第一页 MediaBox 与编辑窗格宽度算 DPI；页面尺寸只有
  pdfinfo 报的第一页，后续页按它估。
- `M-x pdf-open` 不注册 `.pdf` 文件类型，`C-x C-f` 仍会按文本读（设计 §8 的
  建议 1）。
- 已知 API 缺口：`show-buffer` / `close-buffer` / `unique-buffer-name` /
  `editor-window`，以及打开 PDF 时把收起的编辑区展开的 `set-editor-visible` /
  `frame-editor-visible-p`，仍从 `eikonal.editor.base` 内部调用；
  `eikonal.api` 补上这些入口后可以去掉 `eikonal.editor` 依赖。

测试：

```sh
sbcl --non-interactive --load tests/check-pdf.lisp
```

覆盖 56 项：后端选择、页数/尺寸、首次渲染、缓存命中、缓存失效、PNG 尺寸、
pattern、buffer 翻页/只读/单对象、损坏/加密、缺工具、mutool fallback、缓存裁剪、
外部查看器 argv、命令与模式注册。
