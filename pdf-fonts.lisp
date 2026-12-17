;;;; TrueType 解析、子集化与 PDF 字体对象（PDF1.3）。
;;;;
;;;; 主文本走 TrueType：完整解析 cmap/hmtx/loca/glyf，按用到的字形子集化后
;;;; 以 CIDFontType2 + Identity-H 嵌入，并写 ToUnicode。CFF/OTF（Noto CJK、
;;;; LM Math、Inter 等）第一版不嵌入字体程序，用 FreeType 已有的轮廓接口
;;;; 把字形画成 PDF 路径（显示正确，保留后续可选中方案的入口）。
(cl:in-package #:pdf)

;;; ---------------------------------------------------------------------------
;;; Small binary reader
;;; ---------------------------------------------------------------------------

(defun %u8 (data offset)
  (aref data offset))

(defun %u16 (data offset)
  (logior (ash (aref data offset) 8) (aref data (1+ offset))))

(defun %s16 (data offset)
  (let ((value (%u16 data offset)))
    (if (>= value #x8000) (- value #x10000) value)))

(defun %u32 (data offset)
  (logior (ash (aref data offset) 24)
          (ash (aref data (+ offset 1)) 16)
          (ash (aref data (+ offset 2)) 8)
          (aref data (+ offset 3))))

(defun %put-u16 (vector offset value)
  (setf (aref vector offset) (ldb (byte 8 8) value)
        (aref vector (1+ offset)) (ldb (byte 8 0) value)))

(defun %put-s16 (vector offset value)
  (%put-u16 vector offset (logand #xFFFF value)))

(defun %put-u32 (vector offset value)
  (setf (aref vector offset) (ldb (byte 8 24) value)
        (aref vector (+ offset 1)) (ldb (byte 8 16) value)
        (aref vector (+ offset 2)) (ldb (byte 8 8) value)
        (aref vector (+ offset 3)) (ldb (byte 8 0) value)))

(defun %tag= (data offset tag)
  (and (<= (+ offset 4) (length data))
       (loop for index from 0 below 4
             always (= (aref data (+ offset index))
                       (char-code (char tag index))))))

(defun %tag-string (data offset)
  (coerce (loop for index from 0 below 4
                collect (code-char (aref data (+ offset index))))
          'string))

(defun %read-file-octets (path)
  (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
    (let ((bytes (make-array (file-length in)
                             :element-type '(unsigned-byte 8))))
      (read-sequence bytes in)
      bytes)))

;;; ---------------------------------------------------------------------------
;;; TrueType font
;;; ---------------------------------------------------------------------------

(defstruct (pdf-ttf-font (:constructor %make-pdf-ttf-font))
  path
  data
  face-index
  (tables nil)                  ; tag string -> (offset . length)
  units-per-em
  num-glyphs
  index-to-loc-format
  loca-offsets
  glyf-offset
  glyf-length
  advance-widths
  ascender
  descender
  bbox-x-min bbox-y-min bbox-x-max bbox-y-max
  postscript-name
  italic-angle
  cap-height
  (%cmap nil))

(defun %ttf-table (ttf tag)
  (cdr (assoc tag (pdf-ttf-font-tables ttf) :test #'string=)))

(defun %ttf-table-data (ttf tag)
  (let ((entry (%ttf-table ttf tag)))
    (when entry
      (destructuring-bind (offset . length) entry
        (subseq (pdf-ttf-font-data ttf) offset (+ offset length))))))

(defun %parse-cmap-format4 (data offset)
  "格式 4 子表 → (values table) 哈希，char-code → glyph-id。"
  (let* ((length (%u16 data (+ offset 2)))
         (seg-count-x2 (%u16 data (+ offset 6)))
         (seg-count (ash seg-count-x2 -1))
         (end-code-base (+ offset 14))
         (start-code-base (+ end-code-base (* 2 seg-count) 2))
         (id-delta-base (+ start-code-base (* 2 seg-count)))
         (id-range-offset-base (+ id-delta-base (* 2 seg-count)))
         (glyph-id-array-base (+ id-range-offset-base (* 2 seg-count)))
         (table (make-hash-table :test #'eql)))
    (loop for index below seg-count
          for start = (%u16 data (+ start-code-base (* 2 index)))
          for end = (%u16 data (+ end-code-base (* 2 index)))
          for delta = (%s16 data (+ id-delta-base (* 2 index)))
          for range-offset = (%u16 data (+ id-range-offset-base (* 2 index)))
          do (unless (and (= start #xFFFF) (= end #xFFFF))
               (loop for code from start to (min end #xFFFE)
                     do (let* ((glyph
                                 (if (zerop range-offset)
                                     (let ((raw (logand #xFFFF (+ code delta))))
                                       raw)
                                     (let* ((address (+ (+ id-range-offset-base
                                                           (* 2 index))
                                                        range-offset
                                                        (* 2 (- code start))))
                                            (raw (%u16 data address)))
                                       (if (zerop raw)
                                           0
                                           (logand #xFFFF (+ raw delta)))))))
                          (when (plusp glyph)
                            (setf (gethash code table) glyph))))))
    table))

(defun %parse-cmap-format12 (data offset)
  (let* ((group-count (%u32 data (+ offset 12)))
         (groups-base (+ offset 16))
         (table (make-hash-table :test #'eql)))
    (loop for index below group-count
          for base = (+ groups-base (* 12 index))
          for start = (%u32 data base)
          for end = (%u32 data (+ base 4))
          for start-glyph = (%u32 data (+ base 8))
          do (loop for code from start to end
                   for glyph from start-glyph
                   when (plusp glyph)
                     do (setf (gethash code table) glyph)))
    table))

(defun %parse-cmap (data offset)
  "选一个最完整的 cmap 子表解析。返回 char-code → glyph-id 哈希。"
  (let* ((count (%u16 data (+ offset 2)))
         (records (loop for index below count
                        for base = (+ offset 4 (* 8 index))
                        for platform = (%u16 data base)
                        for encoding = (%u16 data (+ base 2))
                        for sub-offset = (%u32 data (+ base 4))
                        collect (list platform encoding sub-offset)))
         (candidates
           (sort records
                 (lambda (left right)
                   (flet ((score (record)
                            (destructuring-bind (platform encoding sub-offset) record
                              (declare (ignore sub-offset))
                              (cond
                                ((and (= platform 3) (= encoding 10)) 100)
                                ((and (= platform 0) (= encoding 4)) 95)
                                ((and (= platform 3) (= encoding 1)) 90)
                                ((and (= platform 0) (= encoding 3)) 85)
                                ((and (= platform 0) (= encoding 0)) 80)
                                ((and (= platform 3) (= encoding 0)) 70)
                                (t 0)))))
                     (> (score left) (score right)))))))
    (or (loop for record in candidates
              for sub-offset = (third record)
              for absolute = (+ offset sub-offset)
              for format = (%u16 data absolute)
              when (= format 12)
                return (%parse-cmap-format12 data absolute)
              when (= format 4)
                return (%parse-cmap-format4 data absolute))
        (make-hash-table :test #'eql))))

(defun %parse-name (data offset)
  "name 表 → PostScript 名（nameID 6 优先，退回 full name 4）。"
  (handler-case
      (let* ((count (%u16 data (+ offset 2)))
             (string-offset (%u16 data (+ offset 4)))
             (strings-base (+ offset string-offset))
             (entries
               (loop for index below count
                     for base = (+ offset 6 (* 12 index))
                     for platform = (%u16 data base)
                     for encoding = (%u16 data (+ base 2))
                     for name-id = (%u16 data (+ base 6))
                     for length = (%u16 data (+ base 8))
                     for start = (%u16 data (+ base 10))
                     collect (list platform encoding name-id length start)))
             (rank (lambda (entry)
                     (destructuring-bind (platform encoding name-id length start) entry
                       (declare (ignore length start))
                       (+ (case name-id (6 100) (4 50) (t 0))
                          (cond ((and (= platform 3) (= encoding 1)) 10)
                                ((= platform 1) 8)
                                ((= platform 0) 6)
                                (t 0))))))
             (best (car (sort (copy-list entries) #'> :key (lambda (entry)
                                                           (funcall rank entry))))))
        (when best
          (destructuring-bind (platform encoding name-id length start) best
            (declare (ignore name-id))
            (let* ((start (+ strings-base start))
                   (slice (subseq data start (+ start length))))
              (if (= platform 3)
                  (coerce
                   (loop for index from 0 below (length slice) by 2
                         for code = (%u16 slice index)
                         collect (code-char code))
                   'string)
                  (map 'string #'code-char slice))))))
    (error () nil)))

(defun %parse-post-italic-angle (data offset)
  (handler-case (/ (%s16 data (+ offset 4)) 65536.0) (error () 0.0)))

(defun %parse-cap-height (data os2-offset hhea-ascender)
  (let ((version (and os2-offset (%u16 data os2-offset))))
    (if (and version (>= version 2) os2-offset
             (>= (+ os2-offset 90) 4))
        (let ((height (ignore-errors (%s16 data (+ os2-offset 88)))))
          (and height (plusp height) height))
        hhea-ascender)))

(defun %parse-ttf (path &key (face-index 0))
  "解析 TrueType 字体；不是 glyf TrueType（CFF/OTF、损坏）时返回 NIL。"
  (handler-case
      (let* ((data (%read-file-octets path))
             (base
               (cond
                 ((%tag= data 0 "ttcf")
                  (let* ((count (%u32 data 8))
                         (offset (+ 12 (* 4 face-index))))
                    (when (< face-index count)
                      (%u32 data offset))))
                 (t 0)))
             (sfnt-version (and base (%u32 data base))))
        (unless (and sfnt-version
                     (or (= sfnt-version #x00010000)
                         (%tag= data base "true")))
          (return-from %parse-ttf nil))
        (let* ((num-tables (%u16 data (+ base 4)))
               (tables
                 (loop for index below num-tables
                       for record = (+ base 12 (* 16 index))
                       for tag = (%tag-string data record)
                       for offset = (%u32 data (+ record 8))
                       for length = (%u32 data (+ record 12))
                       collect (cons tag (cons offset length))))
               (lookup (lambda (tag)
                         (cdr (assoc tag tables :test #'string=)))))
          ;; CFF/OTF 不是 TrueType glyf；没有 glyf/loca 时按不支持处理。
          (unless (and (funcall lookup "head")
                       (funcall lookup "hhea")
                       (funcall lookup "maxp")
                       (funcall lookup "hmtx")
                       (funcall lookup "loca")
                       (funcall lookup "glyf")
                       (funcall lookup "cmap"))
            (return-from %parse-ttf nil))
          (let* ((head (car (funcall lookup "head")))
                 (hhea (car (funcall lookup "hhea")))
                 (maxp (car (funcall lookup "maxp")))
                 (hmtx (car (funcall lookup "hmtx")))
                 (loca (car (funcall lookup "loca")))
                 (cmap (car (funcall lookup "cmap")))
                 (os2 (car (funcall lookup "OS/2")))
                 (post (car (funcall lookup "post")))
                 (units-per-em (%u16 data (+ head 18)))
                 (num-glyphs (%u16 data (+ maxp 4)))
                 (index-to-loc-format (%s16 data (+ head 50)))
                 (number-of-h-metrics (%u16 data (+ hhea 34)))
                 (ascender (%s16 data (+ hhea 4)))
                 (descender (%s16 data (+ hhea 6)))
                 (glyph-bbox-x-min (%s16 data (+ head 36)))
                 (glyph-bbox-y-min (%s16 data (+ head 38)))
                 (glyph-bbox-x-max (%s16 data (+ head 40)))
                 (glyph-bbox-y-max (%s16 data (+ head 42))))
            (when (or (zerop units-per-em) (zerop num-glyphs))
              (return-from %parse-ttf nil))
            (let* ((loca-offsets
                     (make-array (1+ num-glyphs) :initial-element 0))
                   (glyph-offsets
                     (if (= index-to-loc-format 0)
                         (loop for index from 0 to num-glyphs
                               collect (* 2 (%u16 data (+ loca (* 2 index)))))
                         (loop for index from 0 to num-glyphs
                               collect (%u32 data (+ loca (* 4 index)))))))
              (loop for index from 0 to num-glyphs
                    do (setf (aref loca-offsets index)
                             (nth index glyph-offsets)))
              (let* ((advance-widths (make-array num-glyphs :initial-element 0))
                     (last-advance 0))
                (loop for glyph below num-glyphs
                      for metric = (min glyph (1- number-of-h-metrics))
                      do (when (< metric number-of-h-metrics)
                           (setf last-advance
                                 (%u16 data (+ hmtx (* 4 metric)))))
                         (setf (aref advance-widths glyph) last-advance))
                (%make-pdf-ttf-font
                 :path (pathname path)
                 :data data
                 :face-index face-index
                 :tables tables
                 :units-per-em units-per-em
                 :num-glyphs num-glyphs
                 :index-to-loc-format index-to-loc-format
                 :loca-offsets loca-offsets
                 :glyf-offset (car (funcall lookup "glyf"))
                 :glyf-length (cdr (funcall lookup "glyf"))
                 :advance-widths advance-widths
                 :ascender ascender
                 :descender (- descender)
                 :bbox-x-min glyph-bbox-x-min
                 :bbox-y-min glyph-bbox-y-min
                 :bbox-x-max glyph-bbox-x-max
                 :bbox-y-max glyph-bbox-y-max
                 :postscript-name (or (%parse-name data (car (funcall lookup "name")))
                                      (pathname-name path))
                 :italic-angle (if post
                                   (%parse-post-italic-angle data post)
                                   0.0)
                 :cap-height (or (%parse-cap-height data os2 ascender)
                                 ascender)))))))
    (error (condition)
      (declare (ignore condition))
      nil)))

(defun pdf-ttf-glyph-id (ttf character)
  "字符 → glyph id；没有映射返回 NIL（不是 0：0 是 .NOTDEF）。"
  (let* ((cmap-offset (car (%ttf-table ttf "cmap")))
         (cmap (or (pdf-ttf-font-%cmap ttf)
                   (setf (pdf-ttf-font-%cmap ttf)
                         (and cmap-offset (%parse-cmap (pdf-ttf-font-data ttf)
                                                       cmap-offset))))))
    (and cmap (gethash (char-code character) cmap))))

(defun pdf-ttf-glyph-advance (ttf glyph-id &optional (size 12))
  "字体单位里的 advance → 当前字号下的像素/p。"
  (let ((units (pdf-ttf-font-advance-widths ttf)))
    (if (and glyph-id (< glyph-id (length units)))
        (* size (/ (aref units glyph-id)
                   (pdf-ttf-font-units-per-em ttf)))
        0)))

;;; ---------------------------------------------------------------------------
;;; Subsetting
;;; ---------------------------------------------------------------------------

(defun %glyph-components (ttf glyph-id)
  "复合字形的直接组件 glyph-id 列表（简单字形返回 NIL）。"
  (let* ((start (aref (pdf-ttf-font-loca-offsets ttf) glyph-id))
         (end (aref (pdf-ttf-font-loca-offsets ttf) (1+ glyph-id)))
         (data (pdf-ttf-font-data ttf))
         (base (+ (pdf-ttf-font-glyf-offset ttf) start)))
    (when (< end start) (return-from %glyph-components nil))
    (when (< (- end start) 10) (return-from %glyph-components nil))
    (let ((contours (%s16 data base)))
      (unless (< contours 0)
        (return-from %glyph-components nil))
      (let ((position (+ base 10))
            (components '()))
        (loop
          (let ((flags (%u16 data position))
                (component (%u16 data (+ position 2))))
            (push component components)
            (incf position 4)
            (incf position (if (logbitp 0 flags) 4 2))
            (cond ((logbitp 3 flags) (incf position 2))
                  ((logbitp 6 flags) (incf position 4))
                  ((logbitp 7 flags) (incf position 8)))
            (unless (logbitp 5 flags)
              (return components))))))))

(defun %ttf-component-offsets (ttf glyph-id)
  "复合字形里 glyphIndex 字段的 (相对 glyf 起点 . 旧 glyph-id)。"
  (let* ((start (aref (pdf-ttf-font-loca-offsets ttf) glyph-id))
         (end (aref (pdf-ttf-font-loca-offsets ttf) (1+ glyph-id)))
         (data (pdf-ttf-font-data ttf))
         (base (+ (pdf-ttf-font-glyf-offset ttf) start)))
    (when (or (< end start) (< (- end start) 10)
              (>= (%s16 data base) 0))
      (return-from %ttf-component-offsets nil))
    (let ((position (+ base 10))
          (result '()))
      (loop
        (let ((flags (%u16 data position))
              (component (%u16 data (+ position 2))))
          (push (cons (- position base) component) result)
          (incf position 4)
          (incf position (if (logbitp 0 flags) 4 2))
          (cond ((logbitp 3 flags) (incf position 2))
                ((logbitp 6 flags) (incf position 4))
                ((logbitp 7 flags) (incf position 8)))
          (unless (logbitp 5 flags)
            (return (nreverse result))))))))

(defun %collect-used-glyphs (ttf used)
  "USED 是旧 glyph-id 集合；把复合字形的组件递归收进来，返回排序后的集合。"
  (let ((seen (make-hash-table :test #'eql))
        (queue (loop for glyph being the hash-keys of used collect glyph)))
    (setf (gethash 0 seen) t)
    (loop while queue
          for glyph = (pop queue)
          do (unless (gethash glyph seen)
               (setf (gethash glyph seen) t)
               (dolist (component (%glyph-components ttf glyph))
                 (unless (gethash component seen)
                   (push component queue)))))
    (sort (loop for glyph being the hash-keys of seen collect glyph) #'<)))

(defun %make-new-glyf (ttf old->new used-glyphs)
  "重建 glyf/loca；返回 (values glyf-vector loca-vector)。"
  (let* ((data (pdf-ttf-font-data ttf))
         (glyf-offset (pdf-ttf-font-glyf-offset ttf))
         (loca (pdf-ttf-font-loca-offsets ttf))
         (count (length used-glyphs))
         (glyf-stream (make-array 0 :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))
         (offsets (make-array (1+ count) :initial-element 0)))
    (loop for new-glyph below count
          for old-glyph = (aref used-glyphs new-glyph)
          do (setf (aref offsets new-glyph) (fill-pointer glyf-stream))
             (let* ((start (aref loca old-glyph))
                    (end (aref loca (1+ old-glyph)))
                    (raw (if (< start end)
                             (copy-seq (subseq data (+ glyf-offset start)
                                               (+ glyf-offset end)))
                             (make-array 0 :element-type '(unsigned-byte 8))))
                    (contours (if (>= (length raw) 10)
                                  (logior (ash (aref raw 0) 8) (aref raw 1))
                                  0)))
               (when (>= contours #x8000)
                 (setf contours (- contours #x10000)))
               (when (< contours 0)
                 (let ((position 10))
                   (loop
                     (when (> (+ position 4) (length raw))
                       (return))
                     (let ((flags (logior (ash (aref raw position) 8)
                                          (aref raw (1+ position))))
                           (old-component (logior (ash (aref raw (+ position 2)) 8)
                                                  (aref raw (+ position 3)))))
                       (let ((new-component (gethash old-component old->new)))
                         (when new-component
                           (setf (aref raw (+ position 2))
                                 (ldb (byte 8 8) new-component)
                                 (aref raw (+ position 3))
                                 (ldb (byte 8 0) new-component))))
                       (incf position 4)
                       (incf position (if (logbitp 0 flags) 4 2))
                       (cond ((logbitp 3 flags) (incf position 2))
                             ((logbitp 6 flags) (incf position 4))
                             ((logbitp 7 flags) (incf position 8)))
                       (unless (logbitp 5 flags)
                         (return))))))
               (loop for byte across raw
                     do (vector-push-extend byte glyf-stream))
               (let ((padding (mod (- 4 (mod (fill-pointer glyf-stream) 4)) 4)))
                 (dotimes (index padding)
                   (declare (ignore index))
                   (vector-push-extend 0 glyf-stream)))))
    (setf (aref offsets count) (fill-pointer glyf-stream))
    (let ((loca-vector (make-array (* 4 (1+ count))
                                   :element-type '(unsigned-byte 8))))
      (loop for index from 0 to count
            do (%put-u32 loca-vector (* 4 index) (aref offsets index)))
      (values (copy-seq glyf-stream) loca-vector))))

(defun %make-new-hmtx (ttf used-glyphs)
  (let* ((old-advances (pdf-ttf-font-advance-widths ttf))
         (data (make-array (* 4 (length used-glyphs))
                           :element-type '(unsigned-byte 8))))
    (loop for new-glyph below (length used-glyphs)
          for old-glyph = (aref used-glyphs new-glyph)
          do (%put-u16 data (* 4 new-glyph)
                       (if (< old-glyph (length old-advances))
                           (aref old-advances old-glyph)
                           0))
             (%put-s16 data (+ (* 4 new-glyph) 2) 0))
    data))

(defun %make-cmap (glyph-unicode old->new)
  "构造最小 cmap（format 4 + format 12）。glyph-unicode: old gid → 字符。"
  (let ((new-to-code (make-hash-table :test #'eql)))
    (maphash (lambda (old-gid char)
               (let ((new-gid (gethash old-gid old->new)))
                 (when new-gid
                   (setf (gethash new-gid new-to-code) (char-code char)))))
             glyph-unicode)
    (let* ((pairs (sort (loop for new-gid being the hash-keys of new-to-code
                              collect (cons (gethash new-gid new-to-code) new-gid))
                        #'< :key #'car))
           (bmp-pairs (remove-if (lambda (pair) (> (car pair) #xFFFE)) pairs))
           ;; 每组：(start-code . end-code . delta)
           (segments
             (let ((result '()) (current nil))
               (dolist (pair bmp-pairs)
                 (destructuring-bind (code . gid) pair
                   (let ((delta (logand #xFFFF (- gid code))))
                     (if (and current
                              (= code (1+ (second current)))
                              (= delta (third current)))
                         (setf (second current) code)
                         (progn
                           (when current (push current result))
                           (setf current (list code code delta)))))))
               (when current (push current result))
               (nreverse result)))
           ;; 每组：(start-glyph . start-code . end-code)
           (groups
             (let ((result '()) (current nil))
               (dolist (pair pairs)
                 (destructuring-bind (code . gid) pair
                   (if (and current
                            (= code (1+ (third current)))
                            (= gid (1+ (first current))))
                       (setf (third current) code)
                       (progn
                         (when current (push current result))
                         (setf current (list gid code code))))))
               (when current (push current result))
               (nreverse result)))
           (format-4
             (let* ((seg-count (1+ (length segments)))
                    (end-base 14)
                    (start-base (+ end-base (* 2 seg-count) 2))
                    (delta-base (+ start-base (* 2 seg-count)))
                    (range-base (+ delta-base (* 2 seg-count)))
                    (length (+ range-base (* 2 seg-count)))
                    (vector (make-array length :initial-element 0))
                    (power 1)
                    (entry-selector 0))
               (loop while (<= (* 2 power) seg-count)
                     do (setf power (* 2 power)) (incf entry-selector))
               (%put-u16 vector 0 4)
               (%put-u16 vector 2 length)
               (%put-u16 vector 6 (* 2 seg-count))
               (%put-u16 vector 8 (* 2 power))
               (%put-u16 vector 10 entry-selector)
               (%put-u16 vector 12 (- (* 2 seg-count) (* 2 power)))
               (loop for (start end delta) in segments
                     for index from 0
                     do (%put-u16 vector (+ end-base (* 2 index)) end)
                        (%put-u16 vector (+ start-base (* 2 index)) start)
                        (%put-s16 vector (+ delta-base (* 2 index)) delta))
               (let ((index (1- seg-count)))
                 (%put-u16 vector (+ end-base (* 2 index)) #xFFFF)
                 (%put-u16 vector (+ start-base (* 2 index)) #xFFFF)
                 (%put-s16 vector (+ delta-base (* 2 index)) 1))
               vector))
           (format-12
             (let* ((vector (make-array (+ 16 (* 12 (length groups)))
                                        :initial-element 0)))
               (%put-u16 vector 0 12)
               (%put-u16 vector 2 0)
               (%put-u32 vector 4 (length vector))
               (%put-u32 vector 8 0)
               (%put-u32 vector 12 (length groups))
               (loop for (start-glyph start end) in groups
                     for index from 0
                     for base = (+ 16 (* 12 index))
                     do (%put-u32 vector base start)
                        (%put-u32 vector (+ base 4) end)
                        (%put-u32 vector (+ base 8) start-glyph))
               vector)))
      (let* ((offset-4 (+ 4 (* 2 8)))
             (offset-12 (+ offset-4 (length format-4)))
             (vector (make-array (+ offset-12 (length format-12))
                                 :initial-element 0)))
        (%put-u16 vector 0 0)
        (%put-u16 vector 2 2)
        (%put-u16 vector 4 3)
        (%put-u16 vector 6 1)
        (%put-u32 vector 8 offset-4)
        (%put-u16 vector 12 3)
        (%put-u16 vector 14 10)
        (%put-u32 vector 16 offset-12)
        (replace vector format-4 :start1 offset-4)
        (replace vector format-12 :start1 offset-12)
        vector))))

(defun %make-post ()
  (let ((vector (make-array 32 :initial-element 0)))
    (%put-u32 vector 0 #x00030000)
    vector))

(defun %table-checksum (bytes &optional (start 0) (end (length bytes)))
  (let ((sum 0))
    (loop for index from start below end by 4
          do (let ((word 0))
               (dotimes (offset 4)
                 (let ((position (+ index offset)))
                   (setf word (logior (ash word 8)
                                      (if (< position end)
                                          (aref bytes position)
                                          0)))))
               (setf sum (logand #xFFFFFFFF (+ sum word)))))
    sum))

(defun %build-sfnt (tables)
  "TABLES 是 (tag . octet-vector) 的名单；返回完整 sfnt octet 向量。"
  (let* ((sorted (sort (copy-list tables) #'string< :key #'car))
         (count (length sorted))
         (power 1) (entry-selector 0))
    (loop while (<= (* 2 power) count)
          do (setf power (* 2 power)) (incf entry-selector))
    (let* ((header-size (+ 12 (* 16 count)))
           (offsets (make-array count))
           (offset header-size))
      (loop for (tag . data) in sorted
            for index from 0
            do (setf (aref offsets index) offset)
               (incf offset (+ (length data) (mod (- 4 (mod (length data) 4)) 4))))
      (let ((font (make-array offset :initial-element 0)))
        (%put-u32 font 0 #x00010000)
        (%put-u16 font 4 count)
        (%put-u16 font 6 (* 16 power))
        (%put-u16 font 8 entry-selector)
        (%put-u16 font 10 (- (* 16 count) (* 16 power)))
        (loop for (tag . data) in sorted
              for index from 0
              for start = (aref offsets index)
              do (loop for char across tag
                       for position from 0
                       do (setf (aref font (+ 12 (* 16 index) position))
                                (char-code char)))
                 (%put-u32 font (+ 12 (* 16 index) 4)
                           (%table-checksum data))
                 (%put-u32 font (+ 12 (* 16 index) 8) start)
                 (%put-u32 font (+ 12 (* 16 index) 12) (length data))
                 (replace font data :start1 start))
        ;; head.checkSumAdjustment = 0xB1B0AFBA - whole font checksum
        (let ((head-index (position "head" sorted :test #'string= :key #'car)))
          (when head-index
            (let ((head-start (aref offsets head-index)))
              (loop for index below (length font)
                    do (setf (aref font index) (aref font index)))
              (let* ((sum (%table-checksum font))
                     (adjustment (logand #xFFFFFFFF (- #xB1B0AFBA sum))))
                (%put-u32 font (+ head-start 8) adjustment)))))
        font))))

(defun %subset-ttf (ttf used-glyphs glyph-unicode)
  "生成子集字体 sfnt；返回 (values font-bytes old->new)。"
  (let* ((included (%collect-used-glyphs ttf used-glyphs))
         (old->new (make-hash-table :test #'eql)))
    (loop for old-glyph in included
          for new-glyph from 0
          do (setf (gethash old-glyph old->new) new-glyph))
    (let* ((included-vector (coerce included 'vector))
           (hmtx (make-array (* 4 (length included))
                             :element-type '(unsigned-byte 8)))
           (head (copy-seq (%ttf-table-data ttf "head")))
           (hhea (copy-seq (%ttf-table-data ttf "hhea")))
           (maxp (copy-seq (%ttf-table-data ttf "maxp")))
           (name (copy-seq (%ttf-table-data ttf "name")))
           (os2 (ignore-errors (copy-seq (%ttf-table-data ttf "OS/2"))))
           (cvt (ignore-errors (copy-seq (%ttf-table-data ttf "cvt "))))
           (fpgm (ignore-errors (copy-seq (%ttf-table-data ttf "fpgm"))))
           (prep (ignore-errors (copy-seq (%ttf-table-data ttf "prep"))))
           (gasp (ignore-errors (copy-seq (%ttf-table-data ttf "gasp")))))
      (multiple-value-bind (glyf loca)
          (%make-new-glyf ttf old->new included-vector)
        (loop for new-glyph below (length included)
              for old-glyph = (aref included-vector new-glyph)
              do (%put-u16 hmtx (* 4 new-glyph)
                           (if (< old-glyph (length (pdf-ttf-font-advance-widths ttf)))
                               (aref (pdf-ttf-font-advance-widths ttf) old-glyph)
                               0))
                 (%put-s16 hmtx (+ (* 4 new-glyph) 2) 0))
        (%put-u16 head 50 1)          ; indexToLocFormat = long
        (%put-u32 head 8 0)           ; checkSumAdjustment，构建 sfnt 时重算
        (%put-u16 hhea 34 (length included))
        (%put-u16 maxp 4 (length included))
        (let ((tables
                (remove nil
                        (list
                         (cons "head" head)
                         (cons "hhea" hhea)
                         (cons "maxp" maxp)
                         (cons "hmtx" hmtx)
                         (cons "cmap" (%make-cmap glyph-unicode old->new))
                         (cons "loca" loca)
                         (cons "glyf" glyf)
                         (cons "name" name)
                         (cons "post" (%make-post))
                         (when os2 (cons "OS/2" os2))
                         (when cvt (cons "cvt " cvt))
                         (when fpgm (cons "fpgm" fpgm))
                         (when prep (cons "prep" prep))
                         (when gasp (cons "gasp" gasp))))))
          (values (%build-sfnt tables) old->new))))))

;;; ---------------------------------------------------------------------------
;;; Registry and style → font candidates
;;; ---------------------------------------------------------------------------

(defstruct (pdf-ttf-entry (:constructor %make-pdf-ttf-entry))
  path
  face-index
  ttf
  (used-glyphs (make-hash-table :test #'eql))
  (glyph-unicode (make-hash-table :test #'eql))
  (object-id nil)
  (subset-prefix nil)
  (base-name nil))

(defstruct (pdf-font-candidate (:constructor make-pdf-font-candidate))
  kind                              ; :ttf or :outline
  size
  path
  face-index
  ttf
  outline-font)

(defstruct (pdf-font-registry (:constructor %make-pdf-font-registry))
  (ttf-entries (make-hash-table :test #'equal))
  (variation-cache (make-hash-table :test #'equal))
  (style-cache (make-hash-table :test #'equal))
  (port nil)
  (font-fallbacks nil)
  (next-subset 0))

(defun make-pdf-font-registry (&key port font-fallbacks)
  (%make-pdf-font-registry :port port :font-fallbacks font-fallbacks))

(defun pdf-registry-ttf-entry (registry path &optional (face-index 0))
  (let* ((key (cons (namestring (pathname path)) face-index))
         (existing (gethash key (pdf-font-registry-ttf-entries registry))))
    (or existing
        (let ((ttf (%parse-ttf path :face-index face-index)))
          (when ttf
            (setf (gethash key (pdf-font-registry-ttf-entries registry))
                  (%make-pdf-ttf-entry :path (pathname path)
                                       :face-index face-index
                                       :ttf ttf
                                       :base-name (pdf-ttf-font-postscript-name ttf))))))))

(defun pdf-registry-outline-font (registry path size &optional (face-index 0))
  (let* ((key (list (namestring (pathname path)) face-index size))
         (existing (gethash key (pdf-font-registry-variation-cache registry))))
    (or existing
        (let* ((port (pdf-font-registry-port registry))
               (font (eikonal.clim.truetype:ensure-freetype-font
                      port path size :index face-index)))
          (setf (gethash key (pdf-font-registry-variation-cache registry))
                font)))))

(defun pdf-clim-font-source-info (font)
  "CLIM 字体对象 → (values path face-index kind)。"
  (cond
    ((typep font 'eikonal.clim.truetype:freetype-font)
     (values (ignore-errors (eikonal.clim.truetype::freetype-font-path font))
             (or (ignore-errors (eikonal.clim.truetype::freetype-font-index font)) 0)
             :freetype))
    ((typep font 'eikonal.clim.truetype:truetype-font)
     (let* ((face (ignore-errors (eikonal.clim.truetype::font-face font)))
            (loader (ignore-errors
                     (and face (eikonal.clim.truetype::zpb-ttf-font-loader face))))
            (stream (ignore-errors (and loader (zpb-ttf::input-stream loader)))))
       (values (ignore-errors (and stream (pathname stream)))
               0
               :truetype)))
    (t (values nil 0 nil))))

(defun %source-path (source)
  (if (consp source) (car source) source))

(defun %source-index (source)
  (cond
    ((consp source)
     (let ((value (cdr source)))
       (cond ((integerp value) value)
             ((getf value :index) (getf value :index))
             (t 0))))
    (t 0)))

(defun pdf-style-font-candidates (registry style &optional base-style)
  "STYLE → 候选字体列表（主字体在前，回退链在后）。

主字体经 CLIM 的 TEXT-STYLE-MAPPING 解析，因此和窗口使用同一套 fontconfig/
字体 profile；回退来源依次是字体自己的 fallback-sources、registry 的
FONT-FALLBACKS，以及 eikonal.clim 的 TrueType/FreeType 全局回退。"
  (let* ((key (list (eikonal.clim:text-style-family style)
                    (eikonal.clim:text-style-face style)
                    (eikonal.clim:text-style-size style)
                    (and base-style
                         (list (eikonal.clim:text-style-family base-style)
                               (eikonal.clim:text-style-face base-style)
                               (eikonal.clim:text-style-size base-style))))))
    (or (gethash key (pdf-font-registry-style-cache registry))
        (let* ((port (pdf-font-registry-port registry))
               (font (handler-case (eikonal.clim:text-style-mapping port style)
                       (error (condition)
                         (error 'pdf-write-error
                                :stage :font
                                :object style
                                :message (format nil "找不到字体：~a" condition)))))
               (size (or (and (numberp (eikonal.clim:text-style-size style))
                              (eikonal.clim:text-style-size style))
                         (and base-style
                              (numberp (eikonal.clim:text-style-size base-style))
                              (eikonal.clim:text-style-size base-style))
                         12))
               (font-specific (ignore-errors
                                (eikonal.clim.truetype::font-fallback-sources font)))
               (fallback-sources
                 (remove-duplicates
                  (append (pdf-font-registry-font-fallbacks registry)
                          font-specific
                          (list eikonal.clim.truetype:*fallback-font-pathname*
                                eikonal.clim.truetype:*freetype-fallback-font-source*)
                          eikonal.clim.truetype:*fallback-font-pathnames*
                          eikonal.clim.truetype:*freetype-fallback-font-sources*
                          (list eikonal.clim.truetype:*truetype-fallback-font-pathname*)
                          eikonal.clim.truetype:*truetype-fallback-font-pathnames*)
                  :test #'equal))
               (primary (multiple-value-bind (path index kind)
                            (pdf-clim-font-source-info font)
                          (declare (ignore kind))
                          (let ((ttf (and path
                                          (pdf-registry-ttf-entry registry path index))))
                            (if ttf
                                (make-pdf-font-candidate :kind :ttf :size size
                                                         :path path :face-index index
                                                         :ttf (pdf-ttf-entry-ttf ttf))
                                (let ((source (pdf-clim-font-source-info font)))
                                  (if path
                                      (make-pdf-font-candidate
                                       :kind :outline :size size
                                       :path path :face-index index
                                       :outline-font font)
                                      (error 'pdf-write-error
                                             :stage :font
                                             :object style
                                             :message "无法确定字体文件。")))))))
               (fallbacks
                 (loop for source in fallback-sources
                       for path = (%source-path source)
                       when (and path (probe-file path))
                         collect (let* ((index (%source-index source))
                                        (ttf (pdf-registry-ttf-entry registry path index)))
                                   (if ttf
                                       (make-pdf-font-candidate :kind :ttf :size size
                                                                :path path :face-index index
                                                                :ttf (pdf-ttf-entry-ttf ttf))
                                       (make-pdf-font-candidate
                                        :kind :outline :size size
                                        :path path :face-index index
                                        :outline-font
                                        (pdf-registry-outline-font registry path size index))))))
               (result (cons primary fallbacks)))
          (setf (gethash key (pdf-font-registry-style-cache registry)) result)
          result))))

;;; ---------------------------------------------------------------------------
;;; PDF font objects (finalized after all pages are painted)
;;; ---------------------------------------------------------------------------

(defun pdf-unicode-hex (string)
  "字符串 → UTF-16BE 十六进制文本（不含 BOM）。"
  (with-output-to-string (out)
    (loop for char across string
          for code = (char-code char)
          do (if (<= code #xFFFF)
                 (format out "~4,'0X" code)
                 (let* ((value (- code #x10000))
                        (high (+ #xD800 (ash value -10)))
                        (low (+ #xDC00 (logand value #x3FF))))
                   (format out "~4,'0X~4,'0X" high low))))))

(defun pdf-subset-prefix (registry)
  (let ((number (pdf-font-registry-next-subset registry)))
    (incf (pdf-font-registry-next-subset registry))
    (coerce
     (loop for shift from 25 downto 0 by 5
           collect (char "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                         (ldb (byte 5 shift) number)))
     'string)))

(defun %sanitize-font-name (name)
  (let ((text (or name "Font")))
    (loop for char across text
          collect (if (alphanumericp char) char #\-))
    (let ((result (coerce
                   (loop for char across text
                         collect (if (alphanumericp char) char #\-))
                   'string)))
      (if (plusp (length result)) result "Font"))))

(defun pdf-finalize-ttf-entry (registry writer entry)
  (let* ((ttf (pdf-ttf-entry-ttf entry))
         (used (pdf-ttf-entry-used-glyphs entry))
         (unicode (pdf-ttf-entry-glyph-unicode entry))
         (subset-old->new nil)
         (prefix (pdf-subset-prefix registry))
         (base-name (format nil "~a+~a" prefix
                            (%sanitize-font-name (pdf-ttf-entry-base-name entry))))
         (subset-data (multiple-value-bind (data old->new)
                          (%subset-ttf ttf used unicode)
                        (setf subset-old->new old->new)
                        data))
         (font-file-id (pdf-writer-add
                        writer
                        (make-pdf-stream
                         subset-data
                         :dict (list (cons "Length1" (length subset-data))))))
         (font-bbox (pdf-array
                     (round (* 1000 (/ (pdf-ttf-font-bbox-x-min ttf)
                                       (pdf-ttf-font-units-per-em ttf))))
                     (round (* 1000 (/ (pdf-ttf-font-bbox-y-min ttf)
                                       (pdf-ttf-font-units-per-em ttf))))
                     (round (* 1000 (/ (pdf-ttf-font-bbox-x-max ttf)
                                       (pdf-ttf-font-units-per-em ttf))))
                     (round (* 1000 (/ (pdf-ttf-font-bbox-y-max ttf)
                                       (pdf-ttf-font-units-per-em ttf))))))
         (ascent (round (* 1000 (/ (pdf-ttf-font-ascender ttf)
                                   (pdf-ttf-font-units-per-em ttf)))))
         (descent (round (* 1000 (/ (pdf-ttf-font-descender ttf)
                                    (pdf-ttf-font-units-per-em ttf)))))
         (cap-height (round (* 1000 (/ (pdf-ttf-font-cap-height ttf)
                                       (pdf-ttf-font-units-per-em ttf)))))
         (descriptor-id
           (pdf-writer-add
            writer
            (pdf-dict
             "Type" (pdf-name "FontDescriptor")
             "FontName" (pdf-name base-name)
             "Flags" 4
             "FontBBox" font-bbox
             "ItalicAngle" (pdf-ttf-font-italic-angle ttf)
             "Ascent" ascent
             "Descent" descent
             "CapHeight" cap-height
             "StemV" 80
             "FontFile2" (pdf-ref font-file-id))))
         (widths (let ((entries '()))
                   (maphash
                    (lambda (gid present)
                      (declare (ignore present))
                      (push (cons gid
                                  (round (* 1000
                                            (/ (aref (pdf-ttf-font-advance-widths ttf) gid)
                                               (pdf-ttf-font-units-per-em ttf)))))
                            entries))
                    used)
                   (apply #'pdf-array
                          (loop for (gid . width) in (sort entries #'< :key #'car)
                                collect gid collect (pdf-array width)))))
         (cid-font-id
           (pdf-writer-add
            writer
            (pdf-dict
             "Type" (pdf-name "Font")
             "Subtype" (pdf-name "CIDFontType2")
             "BaseFont" (pdf-name base-name)
             "CIDSystemInfo" (pdf-dict
                              "Registry" (pdf-string "Adobe")
                              "Ordering" (pdf-string "Identity")
                              "Supplement" 0)
             "FontDescriptor" (pdf-ref descriptor-id)
             "W" widths
             "DW" 1000
             "CIDToGIDMap" (pdf-ref (pdf-writer-add
                                     writer
                                     (make-pdf-stream
                                      (%make-cid-to-gid-map used subset-old->new)))))))
         (to-unicode-id
           (pdf-writer-add
            writer
            (make-pdf-stream (%make-to-unicode-cmap unicode) :compress t)))
         (type0-id
           (pdf-writer-add
            writer
            (pdf-dict
             "Type" (pdf-name "Font")
             "Subtype" (pdf-name "Type0")
             "BaseFont" (pdf-name base-name)
             "Encoding" (pdf-name "Identity-H")
             "DescendantFonts" (pdf-array (pdf-ref cid-font-id))
             "ToUnicode" (pdf-ref to-unicode-id)))))
    (setf (pdf-ttf-entry-subset-prefix entry) prefix
          (pdf-ttf-entry-object-id entry) type0-id)
    type0-id))

(defun %make-cid-to-gid-map (used-glyphs old->new)
  (let* ((max-cid (loop for gid being the hash-keys of used-glyphs maximize gid))
         (bytes (make-array (* 2 (1+ (or max-cid 0)))
                            :element-type '(unsigned-byte 8)
                            :initial-element 0)))
    ;; 子集字形的 old→new 由同一套包含组件规则决定（调用方已算好）；这里只映射
    ;; 真正被文字引用的 CID。
    (loop for gid being the hash-keys of used-glyphs
          for new-gid = (gethash gid old->new)
          when new-gid
            do (%put-u16 bytes (* 2 gid) new-gid))
    bytes))

(defun %make-to-unicode-cmap (glyph-unicode)
  "CID（旧 glyph-id）→ Unicode 的 ToUnicode CMap。"
  (let ((entries
          (sort (loop for gid being the hash-keys of glyph-unicode
                      for char = (gethash gid glyph-unicode)
                      when char
                        collect (cons gid (pdf-unicode-hex (string char))))
                #'< :key #'car)))
    (with-output-to-string (out)
      (write-string "/CIDInit /ProcSet findresource begin" out) (terpri out)
      (write-string "12 dict begin" out) (terpri out)
      (write-string "begincmap" out) (terpri out)
      (write-string "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def" out)
      (terpri out)
      (write-string "/CMapName /Adobe-Identity-UCS def" out) (terpri out)
      (write-string "/CMapType 2 def" out) (terpri out)
      (write-string "1 begincodespacerange" out) (terpri out)
      (write-string "<0000> <FFFF>" out) (terpri out)
      (write-string "endcodespacerange" out) (terpri out)
      (loop for start from 0 below (length entries) by 100
            for batch = (subseq entries start (min (+ start 100) (length entries)))
            do (format out "~d beginbfchar~%" (length batch))
               (dolist (pair batch)
                 (format out "<~4,'0X> <~a>~%" (car pair) (cdr pair)))
               (write-string "endbfchar" out) (terpri out))
      (write-string "endcmap" out) (terpri out)
      (write-string "CMapName currentdict /CMap defineresource pop" out) (terpri out)
      (write-string "end" out) (terpri out)
      (write-string "end" out) (terpri out))))

(defun pdf-finalize-fonts (registry writer)
  "给所有实际用过的 TrueType 字体建 PDF 对象；返回 registry。"
  (maphash (lambda (key entry)
             (declare (ignore key))
             (when (and (plusp (hash-table-count (pdf-ttf-entry-used-glyphs entry)))
                        (null (pdf-ttf-entry-object-id entry)))
               (pdf-finalize-ttf-entry registry writer entry)))
           (pdf-font-registry-ttf-entries registry))
  registry)

(defun pdf-page-use-ttf (context entry)
  "在页面资源里登记 ENTRY；返回该页的字体资源名（如 \"F1\"）。"
  (or (gethash entry (pdf-page-context-font-table context))
      (let ((name (format nil "F~d" (1+ (length (pdf-page-context-fonts context))))))
        (push (cons name entry) (pdf-page-context-fonts context))
        (setf (gethash entry (pdf-page-context-font-table context)) name)
        name)))

(defun pdf-ttf-use-glyph (entry glyph-id character)
  (setf (gethash glyph-id (pdf-ttf-entry-used-glyphs entry)) t)
  (unless (gethash glyph-id (pdf-ttf-entry-glyph-unicode entry))
    (setf (gethash glyph-id (pdf-ttf-entry-glyph-unicode entry)) character))
  entry)
