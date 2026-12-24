;;;; PDF 内容流与坐标辅助（PDF1.2）。
;;;;
;;;; 这里的坐标系仍是 CLIM 的 y-down 页面坐标；真正输出 PDF 操作符时由
;;;; PDF-Y-TO-PDF 翻成键盘可读的 PDF y-up。所有绘制都从排版盒的几何出发，
;;;; 不在这里重新计算断行或字体度量。
(cl:in-package #:pdf)

;;; ---------------------------------------------------------------------------
;;; Page-local resources
;;; ---------------------------------------------------------------------------

(defstruct (pdf-page-context (:constructor make-pdf-page-context))
  ;; 页面内容流（ASCII 文本；文本本身用十六进制 CID 串）。
  (stream (make-string-output-stream))
  ;; 资源名 -> 字体/图片条目；同一页同一资源只登记一次。
  (fonts nil)
  (font-table (make-hash-table :test #'eq))
  (images nil)
  (image-table (make-hash-table :test #'eq))
  ;; 页面的 Link 注释对象（在 finalize 时转成间接对象）。
  (annotations nil)
  (annotation-count 0))

(defun pdf-emit (context control &rest args)
  "把控制串写进 CONTEXT 的页面内容流；CONTROL 是 format 控制串。"
  (apply #'format (pdf-page-context-stream context) control args))

(defun pdf-content-string (context)
  "当前页面内容流的字符串（尚未压缩）。"
  (get-output-stream-string (pdf-page-context-stream context)))

(defun pdf-bin (number)
  "把数字格式化成紧凑的 PDF 数：整数不带小数点，其它最多三位小数。"
  (let ((value (coerce number 'double-float)))
    (cond
      ((not (realp value)) "0")
      ((= value (fround value)) (format nil "~d" (round value)))
      (t (let* ((text (format nil "~,3f" value))
                (dot (position #\. text)))
           ;; 只能裁小数部分末尾的 0："460.000" 必须写成 460，不能像旧的
           ;; STRING-RIGHT-TRIM 那样把整数部分末尾的 0 也裁掉、写成 46。
           (if dot
               (let ((end (length text)))
                 (loop while (and (> end (1+ dot))
                                  (char= (char text (1- end)) #\0))
                       do (decf end))
                 (when (= end (1+ dot))
                   (decf end))
                 (subseq text 0 end))
               text))))))

(defun pdf-css-color->rgb (ink &optional (fallback 0.0))
  "CLIM ink → (values r g b alpha)，以 0..1 表示。"
  (handler-case
      (multiple-value-bind (red green blue alpha)
          (clime:color-rgba ink)
        (values (or red fallback) (or green fallback) (or blue fallback)
                (or alpha 1.0)))
    (error ()
      (values fallback fallback fallback 1.0))))

(defun pdf-ink-visible-p (ink)
  "INK 的 alpha 是否大于 0；用于跳过 CLIM 的透明 presentation 背景。"
  (multiple-value-bind (red green blue alpha)
      (pdf-css-color->rgb ink)
    (declare (ignore red green blue))
    (plusp alpha)))

(defun pdf-set-fill-color (context ink)
  (multiple-value-bind (red green blue alpha)
      (pdf-css-color->rgb ink)
    (declare (ignore alpha))
    (pdf-emit context "~a ~a ~a rg~%"
              (pdf-bin red) (pdf-bin green) (pdf-bin blue))))

(defun pdf-set-stroke-color (context ink)
  (multiple-value-bind (red green blue alpha)
      (pdf-css-color->rgb ink)
    (declare (ignore alpha))
    (pdf-emit context "~a ~a ~a RG~%"
              (pdf-bin red) (pdf-bin green) (pdf-bin blue))))

(defun pdf-set-line-width (context width)
  (pdf-emit context "~a w~%" (pdf-bin (or width 1))))

;;; ---------------------------------------------------------------------------
;;; Paths (coordinates are already PDF user space, y up)
;;; ---------------------------------------------------------------------------

(defun pdf-move-to (context x y)
  (pdf-emit context "~a ~a m~%" (pdf-bin x) (pdf-bin y)))

(defun pdf-line-to (context x y)
  (pdf-emit context "~a ~a l~%" (pdf-bin x) (pdf-bin y)))

(defun pdf-curve-to (context x1 y1 x2 y2 x3 y3)
  (pdf-emit context "~a ~a ~a ~a ~a ~a c~%"
            (pdf-bin x1) (pdf-bin y1) (pdf-bin x2) (pdf-bin y2)
            (pdf-bin x3) (pdf-bin y3)))

(defun pdf-close-path (context)
  (pdf-emit context "h~%"))

(defun pdf-fill-path (context)
  (pdf-emit context "f~%"))

(defun pdf-stroke-path (context)
  (pdf-emit context "S~%"))

(defun pdf-fill-stroke-path (context)
  (pdf-emit context "B~%"))

(defun pdf-rect-path (context x y width height)
  "矩形路径；左上角 (X, Y) 仍在调用方给的坐标空间里。"
  (pdf-emit context "~a ~a ~a ~a re~%"
            (pdf-bin x) (pdf-bin y) (pdf-bin width) (pdf-bin height)))

(defun pdf-rounded-rect-path (context x top width height radius)
  "y-up 坐标里的圆角矩形路径；X/TOP 是左上角（TOP 较大）。"
  (let* ((x1 x) (x2 (+ x width))
         (y1 (- top height)) (y2 top)
         (radius (min radius (/ width 2) (/ height 2)))
         (k (* radius 0.5522847498)))
    (declare (type real x1 y1 x2 y2 radius k))
    (pdf-move-to context (+ x1 radius) y2)
    (pdf-line-to context (- x2 radius) y2)
    (pdf-curve-to context (+ (- x2 radius) k) y2 x2 (+ y2 (- radius) k) x2 (- y2 radius))
    (pdf-line-to context x2 (+ y1 radius))
    (pdf-curve-to context x2 (- (+ y1 radius) k) (+ (- x2 radius) k) y1 (- x2 radius) y1)
    (pdf-line-to context (+ x1 radius) y1)
    (pdf-curve-to context (- (+ x1 radius) k) y1 x1 (+ y1 radius (- k)) x1 (+ y1 radius))
    (pdf-line-to context x1 (- y2 radius))
    (pdf-curve-to context x1 (+ (- y2 radius) k) (+ (+ x1 radius) (- k)) y2 (+ x1 radius) y2)
    (pdf-close-path context)))

;;; ---------------------------------------------------------------------------
;;; Page context markup
;;; ---------------------------------------------------------------------------

(defun pdf-clim-y (page-height clim-y)
  "CLIM y-down → PDF y-up。"
  (- page-height clim-y))

(defun pdf-register-page-annotation (context annotation)
  "把一个已构造的注释字典（尚未分配对象号的 DESCRIPTION）挂到页上。"
  (push annotation (pdf-page-context-annotations context))
  (incf (pdf-page-context-annotation-count context))
  annotation)


;;; ---------------------------------------------------------------------------
;;; Export state / page assembly
;;; ---------------------------------------------------------------------------

(defstruct (pdf-export-page (:constructor %make-pdf-export-page))
  ;; eikonal.export:page（排版结果）
  source
  (index 0)
  (page-id nil)
  context
  (bookmarks nil)
  (links nil))

(defstruct (pdf-export-state (:constructor %make-pdf-export-state))
  writer
  font-registry
  image-registry
  base-text-style
  raster-device
  raster-stream
  (pages nil)
  (options nil)
  (font-fallbacks nil)
  ;; 排版结果里发现的标题目标：document path -> (page . y)
  (targets (make-hash-table :test #'equalp))
  ;; 标题 label -> (page . y)，供内部链接 #label 使用
  (labels (make-hash-table :test #'equal))
  (next-name 0))
