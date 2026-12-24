;;;; 文本/行内对象绘制与 CLIM output record 翻译（PDF1.2/1.3/1.4 的绘制面）。
;;;;
;;;; 普通文档文本直接从 TEXT-BOX 输出：字符位置用排版盒自带的 OFFSETS，
;;;; 字体用 pdf-fonts 解析（TrueType 嵌入 / CFF 轮廓）。
;;;; 公式、引用、链接等行内对象以及块框仍然走现有绘制代码：把它们的
;;;; DRAW-* 记录进离屏 CLIM 设备，再把 draw-text/line/polygon/rectangle 记录
;;;; 翻成 PDF 内容和图像。这样公式几何、撇号剪切、块框外观不在这里重算。
(cl:in-package #:pdf)

;;; ---------------------------------------------------------------------------
;;; Coordinates
;;; ---------------------------------------------------------------------------

(defun pdf-export-page-height (page)
  (export:page-height (pdf-export-page-source page)))

(defun pdf-export-page-width (page)
  (export:page-width (pdf-export-page-source page)))

(defun pdf-y-pdf (page clim-y)
  (- (pdf-export-page-height page) clim-y))

(defun pdf-style (state style)
  (or style (pdf-export-state-base-text-style state)))

;;; ---------------------------------------------------------------------------
;;; Glyph lookup / text output
;;; ---------------------------------------------------------------------------

(defun pdf-lookup-glyph (registry style character)
  "在 STYLE 的候选字体里找 CHARACTER。

返回 (values KIND CANDIDATE GLYPH-ID ADVANCE OUTLINE-SEGMENTS)，找不到返回 NIL。
KIND 是 :ttf 或 :outline；ADVANCE 是当前字号下的像素 advance。"
  (dolist (candidate (pdf-style-font-candidates registry style))
    (cond
      ((eq (pdf-font-candidate-kind candidate) :ttf)
       (let* ((ttf (pdf-font-candidate-ttf candidate))
              (glyph-id (pdf-ttf-glyph-id ttf character)))
         (when glyph-id
           (return (values :ttf candidate glyph-id
                           (pdf-ttf-glyph-advance ttf glyph-id
                                                  (pdf-font-candidate-size candidate))
                           nil)))))
      ((eq (pdf-font-candidate-kind candidate) :outline)
       (let ((values (multiple-value-list
                      (eikonal.clim.truetype:font-glyph-outline
                       (pdf-font-candidate-outline-font candidate)
                       character))))
         (when values
           (return (values :outline candidate nil (second values)
                           (first values)))))))
    nil))

(defun pdf-clim-transformation-matrix (transformation)
  "CLIM 变换（可能是 NIL）→ (values a b c d e f)。"
  (if (null transformation)
      (values 1 0 0 1 0 0)
      (multiple-value-bind (x10 y10) (clim:transform-position transformation 1 0)
        (multiple-value-bind (x01 y01) (clim:transform-position transformation 0 1)
          (multiple-value-bind (e f) (clim:transform-position transformation 0 0)
            (values (- x10 e) (- y10 f)
                    (- x01 e) (- y01 f)
                    e f))))))

(defun pdf-text-matrix (page transformation origin-x origin-y local-x)
  "文字记录/文本盒在局部 x 偏移 LOCAL-X 处的 PDF 文本矩阵。

返回 (values a b c d e f)，可直接写进 PDF 的 `cm`/`Tm`。CLIM 的 y-down
页面坐标在这里翻成 PDF y-up；字形自身 y-up 的坐标经过 S*T 处理后不反。"
  (multiple-value-bind (a b c d e f)
      (pdf-clim-transformation-matrix transformation)
    (declare (ignore e f))
    (multiple-value-bind (cx cy)
        (if transformation
            (clim:transform-position transformation origin-x origin-y)
            (values origin-x origin-y))
      (values a (- b) (- c) d
              (+ cx (* a local-x))
              (+ (- (pdf-export-page-height page) cy) (- (* b local-x)))))))

(defun pdf-emit-ttf-glyph (state page context character candidate glyph-id size
                           tx ty matrix)
  "输出一个 TrueType 字形（文字资源）。MATRIX 是 (a b c d)，由调用方算好。"
  (declare (ignore page))
  (let* ((registry (pdf-export-state-font-registry state))
         (entry (pdf-registry-ttf-entry registry
                                       (pdf-font-candidate-path candidate)
                                       (pdf-font-candidate-face-index candidate)))
         (name (pdf-page-use-ttf context entry)))
    (pdf-ttf-use-glyph entry glyph-id character)
    (pdf-emit context "BT /~a ~a Tf ~a ~a ~a ~a ~a ~a Tm <~4,'0X> Tj ET~%"
              name (pdf-bin size)
              (pdf-bin (first matrix)) (pdf-bin (second matrix))
              (pdf-bin (third matrix)) (pdf-bin (fourth matrix))
              (pdf-bin tx) (pdf-bin ty) glyph-id)))

(defun pdf-emit-outline-glyph (page context segments advance tx ty matrix)
  "输出 CFF/OTF 字形的轮廓路径。MATRIX 是 (a b c d)。"
  (declare (ignore page advance))
  (when segments
    (pdf-emit context "q ~a ~a ~a ~a ~a ~a cm~%"
              (pdf-bin (first matrix)) (pdf-bin (second matrix))
              (pdf-bin (third matrix)) (pdf-bin (fourth matrix))
              (pdf-bin tx) (pdf-bin ty))
    (let ((current nil))
      (dolist (segment segments)
        (case (first segment)
          (:move
           (setf current (cdr segment))
           (pdf-move-to context (first current) (second current)))
          (:line
           (setf current (cdr segment))
           (pdf-line-to context (first current) (second current)))
          (:quad
           (destructuring-bind (cx cy x y) (cdr segment)
             (if current
                 (let* ((px (first current)) (py (second current))
                        (x1 (+ px (* 2/3 (- cx px))))
                        (y1 (+ py (* 2/3 (- cy py))))
                        (x2 (+ x (* 2/3 (- cx x))))
                        (y2 (+ y (* 2/3 (- cy y)))))
                   (pdf-curve-to context x1 y1 x2 y2 x y))
                 (pdf-line-to context x y))
             (setf current (list x y))))
          (:cubic
           (destructuring-bind (c1x c1y c2x c2y x y) (cdr segment)
             (pdf-curve-to context c1x c1y c2x c2y x y)
             (setf current (list x y))))
          (:close
           (pdf-close-path context))))
      (pdf-fill-path context))
    (pdf-emit context "Q~%")))

(defun pdf-draw-text (state page context string clim-x clim-y style
                      &key offsets transformation rise ink (size nil))
  "输出 STRING；坐标/变换是 CLIM 页面坐标或记录的局部坐标。

OFFSETS（可选）是 TEXT-BOX 自带的每字符 x；给了就严格按它摆放。
没有 OFFSETS 时按字形 advance 累加。"
  (let* ((style (pdf-style state style))
         (ink (or ink clim:+black+))
         (matrix nil)
         (local-x 0)
         (clim-y (- clim-y (or rise 0))))
    (pdf-set-fill-color context ink)
    (loop for character across string
          for index from 0
          do (let ((code (char-code character)))
               (when (and (> code 31) (not (member code '(#x200B #xFEFF))))
                 (multiple-value-bind (kind candidate glyph-id advance segments)
                     (pdf-lookup-glyph (pdf-export-state-font-registry state)
                                       style character)
                   (unless kind
                     (error 'pdf-write-error
                            :stage :font
                            :object character
                            :message (format nil "字体里没有字符 ~a（U+~4,'0X）。"
                                             character code)))
                   (let* ((dx (if offsets (aref offsets index) local-x))
                          (font-size (or size
                                         (pdf-font-candidate-size candidate)
                                         (and (numberp (clim:text-style-size style))
                                              (clim:text-style-size style))
                                         12)))
                     (multiple-value-bind (a b c d e f)
                         (pdf-text-matrix page transformation clim-x clim-y dx)
                       (setf matrix (list a b c d))
                       (cond
                         ((eq kind :ttf)
                          (pdf-emit-ttf-glyph state page context character
                                              candidate glyph-id font-size
                                              e f matrix))
                         ((eq kind :outline)
                          (pdf-emit-outline-glyph page context segments advance
                                                  e f matrix))))
                     (unless offsets
                       (incf local-x advance)))))))
    nil))

;;; ---------------------------------------------------------------------------
;;; Inline object records
;;; ---------------------------------------------------------------------------

(defun pdf-capture-records (state thunk)
  "在状态自带的离屏 CLIM 流上录一段绘制，返回 output record。"
  (let ((stream (pdf-export-state-raster-stream state)))
    (clim:with-output-to-output-record (stream)
      (funcall thunk))))

(defun pdf-emit-draw-text-record (state page context record)
  (let* ((string (slot-value record 'climi::string))
         (style (slot-value record 'climi::text-style))
         (ink (ignore-errors (climi::graphics-state-ink record)))
         (transformation (ignore-errors
                           (climi::graphics-state-transformation record)))
         (x (slot-value record 'climi::origin-x))
         (y (slot-value record 'climi::origin-y)))
    (when (and (stringp string) (plusp (length string)))
      (pdf-draw-text state page context string x y style
                     :transformation transformation
                     :ink (or ink clim:+black+)))))

(defun pdf-emit-polygon-record (state page context record)
  (declare (ignore state page))
  (let* ((coords (slot-value record 'climi::coord-seq))
         (filled (slot-value record 'climi::filled))
         (closed (slot-value record 'climi::closed))
         (ink (or (ignore-errors (climi::graphics-state-ink record))
                  clim:+black+))
         (height (pdf-export-page-height page)))
    (when (and (plusp (length coords))
               (pdf-ink-visible-p ink))
      (if filled
          (pdf-set-fill-color context ink)
          (progn (pdf-set-stroke-color context ink) (pdf-set-line-width context 1)))
      (loop for i from 0 below (length coords) by 2
            for x = (aref coords i)
            for y = (aref coords (1+ i))
            do (if (zerop i)
                   (pdf-move-to context x (- height y))
                   (pdf-line-to context x (- height y))))
      (when (or closed filled)
        (pdf-close-path context))
      (if filled (pdf-fill-path context) (pdf-stroke-path context)))))

(defun pdf-emit-rectangle-record (state page context record)
  (declare (ignore state))
  (let* ((left (slot-value record 'climi::left))
         (top (slot-value record 'climi::top))
         (right (slot-value record 'climi::right))
         (bottom (slot-value record 'climi::bottom))
         (filled (slot-value record 'climi::filled))
         (ink (or (ignore-errors (climi::graphics-state-ink record))
                  clim:+black+))
         (height (pdf-export-page-height page))
         (x1 (min left right))
         (x2 (max left right))
         (y1 (min (- height top) (- height bottom)))
         (y2 (max (- height top) (- height bottom))))
    (when (pdf-ink-visible-p ink)
      (if filled
        (pdf-set-fill-color context ink)
        (progn (pdf-set-stroke-color context ink) (pdf-set-line-width context 1)))
    (pdf-rect-path context x1 y1 (- x2 x1) (- y2 y1))
    (if filled (pdf-fill-path context) (pdf-stroke-path context)))))

(defun pdf-emit-ellipse-record (state page context record)
  (declare (ignore state))
  (let* ((cx (slot-value record 'climi::center-x))
         (cy (slot-value record 'climi::center-y))
         (r1dx (slot-value record 'climi::radius-1-dx))
         (r1dy (slot-value record 'climi::radius-1-dy))
         (r2dx (slot-value record 'climi::radius-2-dx))
         (r2dy (slot-value record 'climi::radius-2-dy))
         (filled (slot-value record 'climi::filled))
         (ink (or (ignore-errors (climi::graphics-state-ink record))
                  clim:+black+))
         (height (pdf-export-page-height page)))
    (when (pdf-ink-visible-p ink)
      (if filled
          (pdf-set-fill-color context ink)
          (progn (pdf-set-stroke-color context ink) (pdf-set-line-width context 1)))
      (loop for step from 0 to 32
          for angle = (* 2 pi (/ step 32))
          for x = (+ cx (* (cos angle) r1dx) (* (sin angle) r2dx))
          for y = (+ cy (* (cos angle) r1dy) (* (sin angle) r2dy))
          do (if (zerop step)
                 (pdf-move-to context x (- height y))
                 (pdf-line-to context x (- height y))))
      (pdf-close-path context)
      (if filled (pdf-fill-path context) (pdf-stroke-path context)))))

(defun pdf-emit-pattern-record (state page context record)
  (let* ((pattern (slot-value record 'climi::pattern))
         (x (slot-value record 'climi::x))
         (y (slot-value record 'climi::y))
         (height (pdf-export-page-height page))
         (entry (pdf-registry-image-entry
                 (pdf-export-state-image-registry state)
                 pattern)))
    (pdf-draw-image-entry context entry x (- height (+ y (pdf-image-entry-height entry)))
                          (pdf-image-entry-width entry)
                          (pdf-image-entry-height entry))))

(defun pdf-emit-outline-contours-record (state page context record contours)
  "公式轮廓记录 → 一个非零环绕填充的 PDF 路径。

公式字形在录制流上是一整条 OUTLINE-CONTOURS-OUTPUT-RECORD（一个字形一条，
多轮廓字形也只有一条记录）。轮廓坐标已在录制时变换到流坐标；多条轮廓必须
一次填充（与 SVG 导出的 fill-rule=\"nonzero\" 一致），否则 x 这类笔画相交的
字形会被错误的填充规则挖空。"
  (declare (ignore state))
  (let* ((ink (or (ignore-errors (climi::graphics-state-ink record))
                  clim:+black+))
         (height (pdf-export-page-height page)))
    (when (pdf-ink-visible-p ink)
      (pdf-set-fill-color context ink)
      (dolist (contour contours)
        (let ((length (length contour)))
          (when (plusp length)
            (loop for index from 0 below length by 2
                  for x = (aref contour index)
                  for y = (aref contour (1+ index))
                  do (if (zerop index)
                         (pdf-move-to context x (- height y))
                         (pdf-line-to context x (- height y))))
            (pdf-close-path context))))
      (pdf-fill-path context))))

(defun pdf-emit-record (state page context record)
  "把一条 CLIM output record 翻成 PDF 内容。"
  (typecase record
    (climi::draw-text-output-record
     (pdf-emit-draw-text-record state page context record))
    (climi::draw-line-output-record
     (let* ((ink (or (ignore-errors (climi::graphics-state-ink record))
                     clim:+black+))
            (x1 (slot-value record 'climi::point-x1))
            (y1 (slot-value record 'climi::point-y1))
            (x2 (slot-value record 'climi::point-x2))
            (y2 (slot-value record 'climi::point-y2))
            (height (pdf-export-page-height page)))
       (when (pdf-ink-visible-p ink)
         (pdf-set-stroke-color context ink)
         (pdf-set-line-width context 1)
         (pdf-move-to context x1 (- height y1))
         (pdf-line-to context x2 (- height y2))
         (pdf-stroke-path context))))
    (climi::draw-polygon-output-record
     (pdf-emit-polygon-record state page context record))
    (climi::draw-rectangle-output-record
     (pdf-emit-rectangle-record state page context record))
    (climi::draw-ellipse-output-record
     (pdf-emit-ellipse-record state page context record))
    (climi::draw-pattern-output-record
     (pdf-emit-pattern-record state page context record))
    (t
     (let ((contours (export:outline-contours-output-record-contours record)))
       (if contours
           (pdf-emit-outline-contours-record state page context record contours)
           (clim:map-over-output-records
            (lambda (child) (pdf-emit-record state page context child))
            record)))))
  nil)

;;; ---------------------------------------------------------------------------
;;; Images
;;; ---------------------------------------------------------------------------

(defun pdf-draw-image-entry (context entry pdf-x pdf-y width height)
  (let ((name (pdf-page-use-image context entry)))
    (pdf-emit context "q ~a 0 0 ~a ~a ~a cm /~a Do Q~%"
              (pdf-bin width) (pdf-bin height)
              (pdf-bin pdf-x) (pdf-bin pdf-y) name)))

;;; ---------------------------------------------------------------------------
;;; Painter
;;; ---------------------------------------------------------------------------

(defclass pdf-painter (tsclim:typeset-painter)
  ((state :initarg :state :reader pdf-painter-state)
   (page :initarg :page :reader pdf-painter-page)))

(defmethod tsclim:typeset-painter-subpainter
    ((painter pdf-painter) &key (x (tsclim:typeset-painter-x painter))
                            (y (tsclim:typeset-painter-y painter))
                            (baseline (tsclim:typeset-painter-baseline painter)))
  (make-instance 'pdf-painter
                 :state (pdf-painter-state painter)
                 :page (pdf-painter-page painter)
                 :stream (tsclim:typeset-painter-stream painter)
                 :x x :y y :baseline baseline))

(defun pdf-painter-context (painter)
  (pdf-export-page-context (pdf-painter-page painter)))

(defmethod tsclim:paint-typeset-text
    ((painter pdf-painter) (box ts:text-box) x baseline)
  (let* ((state (pdf-painter-state painter))
         (page (pdf-painter-page painter))
         (context (pdf-painter-context painter))
         (style (or (ts:text-box-style box)
                    (pdf-export-state-base-text-style state)))
         (context-plist (ts:text-box-context box))
         (ink (or (ts:text-box-ink box) (getf context-plist :ink) clim:+black+))
         (rise (ts:text-box-rise box))
         (height (pdf-export-page-height page))
         (ascent (ts:text-box-ascent box))
         (descent (ts:text-box-descent box))
         (width (ts:box-width box))
         (pdf-baseline (- height (- baseline rise)))
         (inline-code (and (getf context-plist :code)
                           (not (getf context-plist :code-block)))))
    ;; 行内代码 chip 背景。
    (when (and inline-code (getf context-plist :background-ink))
      (let ((inset (max 3 (round (max 1 (+ ascent descent)) 14)))
            (radius (max 3 (round (+ ascent descent) 6))))
        (pdf-set-fill-color context (getf context-plist :background-ink))
        (pdf-rounded-rect-path context x
                               (+ pdf-baseline ascent (- inset))
                               width
                               (max 0 (- (+ ascent descent) (* 2 inset)))
                               radius)
        (pdf-fill-path context)))
    (pdf-draw-text state page context (ts:text-box-string box) x baseline style
                   :offsets (ts:text-box-offsets box)
                   :rise rise
                   :ink ink)
    (when (getf context-plist :underline)
      (let ((line-y (+ pdf-baseline (max 1 (round (max 1 descent) 4)))))
        (pdf-set-stroke-color context ink)
        (pdf-set-line-width context 1)
        (pdf-move-to context x line-y)
        (pdf-line-to context (+ x width) line-y)
        (pdf-stroke-path context)))
    (when (getf context-plist :strikethrough)
      (let ((line-y (- pdf-baseline (round ascent 2))))
        (pdf-set-stroke-color context ink)
        (pdf-set-line-width context 1)
        (pdf-move-to context x line-y)
        (pdf-line-to context (+ x width) line-y)
        (pdf-stroke-path context)))
    box))

(defun pdf-draw-object-box (painter box x baseline)
  (let* ((state (pdf-painter-state painter))
         (page (pdf-painter-page painter))
         (context (pdf-painter-context painter))
         (object (tsclim:typeset-object-box-object box))
         (width (ts:box-width box))
         (height (ts:box-height box))
         (depth (ts:box-depth box)))
    (cond
      ((typep object 'eikonal.image:image-object)
       (let ((entry (pdf-registry-image-entry
                     (pdf-export-state-image-registry state) object)))
         (pdf-draw-image-entry context entry x
                               (- (pdf-export-page-height page) (+ baseline depth))
                               width (+ height depth))))
      ((typep object 'clime:pattern)
       (let ((entry (pdf-registry-image-entry
                     (pdf-export-state-image-registry state) object)))
         (pdf-draw-image-entry context entry x
                               (- (pdf-export-page-height page) (+ baseline depth))
                               width (+ height depth))))
      (t
       (let ((stream (pdf-export-state-raster-stream state)))
         (let ((record
                 (clim:with-output-to-output-record (stream)
                   (tsclim:draw-typeset-inline-object object stream x baseline height))))
           (pdf-emit-record state page context record))
         ;; 链接对象额外生成 Link 注释；绘制本身仍走已录下来的文字/装饰。
         (let ((target (ignore-errors (doc:document-object-link-target object))))
           (when (and (stringp target) (plusp (length target)))
             (if (and (plusp (length target)) (char= (char target 0) #\#))
                 (pdf-register-page-annotation
                  context
                  (list :kind :dest :label (subseq target 1)
                        :rect (list x
                                    (- (pdf-export-page-height page) (+ baseline depth))
                                    (+ x width)
                                    (- (pdf-export-page-height page) (- baseline height)))))
                 (pdf-register-page-annotation
                  context
                  (list :kind :uri :url target
                        :rect (list x
                                    (- (pdf-export-page-height page) (+ baseline depth))
                                    (+ x width)
                                    (- (pdf-export-page-height page) (- baseline height)))))))))))
    box))

(defmethod tsclim:paint-typeset-object
    ((painter pdf-painter) (box tsclim:typeset-object-box) x baseline)
  (pdf-draw-object-box painter box x baseline))

(defmethod tsclim:paint-typeset-piece
    ((painter pdf-painter) (box tsclim:typeset-object-piece-box) x baseline)
  (let* ((state (pdf-painter-state painter))
         (page (pdf-painter-page painter))
         (context (pdf-painter-context painter))
         (object (tsclim:typeset-object-piece-box-object box))
         (piece (tsclim:typeset-object-piece-box-piece box))
         (height (ts:box-height box))
         (stream (pdf-export-state-raster-stream state)))
    (let ((record
            (clim:with-output-to-output-record (stream)
              (tsclim:paint-inline-object-piece object piece stream x baseline height))))
      (pdf-emit-record state page context record))
    box))

;;; ---------------------------------------------------------------------------
;;; Block frames (code/table/card/quote/rule)
;;; ---------------------------------------------------------------------------

(defmethod ts:paint-block-frame
    ((painter pdf-painter) (box ts:block-box))
  (let* ((page (pdf-painter-page painter))
         (context (pdf-painter-context painter))
         (x (tsclim:typeset-painter-x painter))
         (y (tsclim:typeset-painter-y painter))
         (width (ts:box-width box))
         (height (+ (ts:box-height box) (ts:box-depth box)))
         (height-pdf height)
         (top-pdf (- (pdf-export-page-height page) y))
         (bottom-pdf (- top-pdf height-pdf))
         (kind (ts:block-box-kind box))
         (radius 6)
         (ink (lambda (face attribute fallback)
                (tsclim:block-frame-ink face attribute fallback))))
    (when (and (plusp width) (plusp height))
      (flet ((fill-rounded (fill radius)
               (pdf-rounded-rect-path context x top-pdf width height-pdf radius)
               (pdf-set-fill-color context fill)
               (pdf-fill-path context))
             (stroke-rounded (stroke radius)
               (pdf-rounded-rect-path context x top-pdf width height-pdf radius)
               (pdf-set-stroke-color context stroke)
               (pdf-set-line-width context 1)
               (pdf-stroke-path context))
             (fill-rect (fill x1 y1 x2 y2)
               (let ((pdf-y1 (pdf-y-pdf page y1))
                     (pdf-y2 (pdf-y-pdf page y2)))
                 (pdf-set-fill-color context fill)
                 (pdf-rect-path context x1 (min pdf-y1 pdf-y2)
                                (- x2 x1) (abs (- pdf-y1 pdf-y2)))
                 (pdf-fill-path context))))
        (case kind
          (:code
           (fill-rounded (funcall ink :chat-code :background
                                   (clim:make-gray-color 0.955)) radius)
           (let ((language (ts:block-box-language box)))
             (when language
               (let ((header-height (min height 18)))
                 (fill-rect (funcall ink :chat-code-header :background
                                     (clim:make-gray-color 0.92))
                            x y (+ x width) (+ y header-height))
                 ;; 用真实的小号代码字体输出语言标签。
                 (pdf-draw-text (pdf-painter-state painter) page context
                                (string-downcase (string language))
                                (+ x 8) (+ y header-height -5)
                                (clim:make-text-style :fix :roman 11)
                                :ink (funcall ink :shadow :foreground
                                              (clim:make-gray-color 0.45))))))
           (stroke-rounded (funcall ink :chat-code-border :foreground
                                    (clim:make-gray-color 0.88)) radius))
          (:card
           (let ((decorations (and (typep box 'ts:card-box)
                                   (ts:card-box-decorations box))))
             (fill-rounded (funcall ink :chat-code :background
                                    (clim:make-gray-color 0.97))
                           (or (and decorations (getf decorations :radius)) 8))
             (stroke-rounded (funcall ink :chat-code-border :foreground
                                      (clim:make-gray-color 0.88))
                             (or (and decorations (getf decorations :radius)) 8))))
          (:quote
           (fill-rect (funcall ink :chat-table-accent :foreground
                               (clim:make-rgb-color 0.72 0.79 0.91))
                      x y (+ x 2) (+ y height)))
          (:rule
           (pdf-set-stroke-color context
                                 (funcall ink :chat-table-border :foreground
                                          (clim:make-gray-color 0.78)))
           (pdf-set-line-width context 1)
           (pdf-move-to context x (+ bottom-pdf (/ height-pdf 2)))
           (pdf-line-to context (+ x width) (+ bottom-pdf (/ height-pdf 2)))
           (pdf-stroke-path context))
          (:table-row
           (let ((path (ts:block-box-path box)))
             (when (and (>= (length path) 2)
                        (zerop (aref path (1- (length path)))))
               (fill-rect (funcall ink :chat-table-header :background
                                   (clim:make-gray-color 0.95))
                          x y (+ x width) (+ y height)))))
          (:table
           (when (> height (* 2 radius))
             (fill-rect (funcall ink :chat-table-accent :foreground
                                 (clim:make-rgb-color 0.72 0.79 0.91))
                        (+ x 1) (+ y radius) (+ x 3) (- (+ y height) radius)))
           (stroke-rounded (funcall ink :chat-table-border :foreground
                                    (clim:make-gray-color 0.78))
                           radius))
          (:table-cell
           (pdf-set-stroke-color context
                                 (funcall ink :chat-table-border :foreground
                                          (clim:make-gray-color 0.82)))
           (pdf-set-line-width context 1)
           (pdf-move-to context (+ x width) (- (pdf-export-page-height page) y))
           (pdf-line-to context (+ x width) (- (pdf-export-page-height page) (+ y height)))
           (pdf-move-to context x (- (pdf-export-page-height page) (+ y height)))
           (pdf-line-to context (+ x width) (- (pdf-export-page-height page) (+ y height)))
           (pdf-stroke-path context))))
      ;; 标题书签目标：记录块路径 → (页 . y)。
      (when (eq kind :heading)
        (let* ((state (pdf-painter-state painter))
               (path (ts:block-box-path box))
               (targets (pdf-export-state-targets state)))
          (unless (gethash path targets)
            (setf (gethash path targets)
                  (list (pdf-export-page-index page) y))))))
    box))
