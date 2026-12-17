;;;; 图片嵌入（PDF1.4）。
;;;;
;;;; JPEG 直接以 DCTDecode 原样嵌入；其它能解码成 CLIM pattern 的来源（PNG、
;;;; 透明通道、PDF 页、SVG/DSL 栅格化结果）导出为 RGB 像素 + Flate，
;;;; 有透明度时再加 DeviceGray SMask。图片对象自身仍是 eikonal.image 的对象。
(cl:in-package #:pdf)

(defstruct (pdf-image-entry (:constructor %make-pdf-image-entry))
  width
  height
  ;; :jpeg / :rgb
  kind
  color-space            ; "DeviceRGB" / "DeviceGray" / "DeviceCMYK"
  data                   ; octet vector（JPEG 原样或 RGB 像素）
  smask                  ; 可选：每像素 alpha（octet 向量）
  (object-id nil)
  (name nil))

(defstruct (pdf-image-registry (:constructor %make-pdf-image-registry))
  (entries (make-hash-table :test #'eq)))

(defun make-pdf-image-registry ()
  (%make-pdf-image-registry))

;;; ---------------------------------------------------------------------------
;;; JPEG header → dimensions / components
;;; ---------------------------------------------------------------------------

(defun %jpeg-info (bytes)
  "读 JPEG 的 SOF 段，返回 (values width height components)；不是 JPEG 返回 NIL。"
  (when (and (>= (length bytes) 4)
             (= (aref bytes 0) #xFF) (= (aref bytes 1) #xD8))
    (let ((position 2)
          (length (length bytes)))
      (loop while (< (1+ position) length)
            do (if (/= (aref bytes position) #xFF)
                   (incf position)
                   (let ((marker (aref bytes (1+ position))))
                     (cond
                       ((= marker #xFF)
                        (incf position))
                       ((member marker '(#xD8 #xD9 #x01 #xD0 #xD1 #xD2 #xD3
                                         #xD4 #xD5 #xD6 #xD7))
                        (incf position 2))
                       ((member marker '(#xC0 #xC1 #xC2 #xC3 #xC5 #xC6 #xC7
                                         #xC9 #xCA #xCB #xCD #xCE #xCF))
                        (let* ((body (+ position 4)))
                          (when (<= (+ body 8) length)
                            (return-from %jpeg-info
                              (values (logior (ash (aref bytes (+ body 3)) 8)
                                              (aref bytes (+ body 4)))
                                      (logior (ash (aref bytes (+ body 1)) 8)
                                              (aref bytes (+ body 2)))
                                      (aref bytes (+ body 5))))))
                        (return-from %jpeg-info nil))
                       ((or (= marker #xDA) (= marker #xD9))
                        (return-from %jpeg-info nil))
                       (t
                        (when (> (+ position 4) length)
                          (return-from %jpeg-info nil))
                        (let ((segment-length
                                (logior (ash (aref bytes (+ position 2)) 8)
                                        (aref bytes (+ position 3)))))
                          (when (< segment-length 2)
                            (return-from %jpeg-info nil))
                          (incf position (+ 2 segment-length))))))))
      nil)))

;;; ---------------------------------------------------------------------------
;;; Pattern → RGB + alpha
;;; ---------------------------------------------------------------------------

(defun %pattern-rgb (pattern)
  "CLIM image pattern → (values width height rgb-bytes smask-or-nil)。"
  (let* ((array (clime:pattern-array pattern))
         (height (array-dimension array 0))
         (width (array-dimension array 1))
         (rgb (make-array (* 3 width height) :element-type '(unsigned-byte 8)))
         (alpha (make-array (* width height) :element-type '(unsigned-byte 8)))
         (has-alpha nil))
    (loop for y below height
          for row = (* y width)
          do (loop for x below width
                   for index = (+ row x)
                   for pixel = (aref array y x)
                   for a = (ldb (byte 8 24) pixel)
                   do (unless (= a #xFF) (setf has-alpha t))
                      (setf (aref rgb (* 3 index)) (ldb (byte 8 16) pixel)
                            (aref rgb (+ (* 3 index) 1)) (ldb (byte 8 8) pixel)
                            (aref rgb (+ (* 3 index) 2)) (ldb (byte 8 0) pixel)
                            (aref alpha index) a)))
    (values width height rgb (and has-alpha alpha))))

(defun %pattern-image-entry (pattern)
  (multiple-value-bind (width height rgb alpha) (%pattern-rgb pattern)
    (%make-pdf-image-entry :width width :height height :kind :rgb
                           :color-space "DeviceRGB" :data rgb :smask alpha)))

(defun %jpeg-image-entry (bytes)
  (multiple-value-bind (width height components) (%jpeg-info bytes)
    (unless width
      (error 'pdf-write-error
             :stage :image
             :message "无法读取 JPEG 文件头。"))
    (%make-pdf-image-entry
     :width width :height height :kind :jpeg
     :color-space (case components (1 "DeviceGray") (3 "DeviceRGB") (4 "DeviceCMYK")
                    (t (error 'pdf-write-error
                              :stage :image
                              :message (format nil "不支持的 JPEG 通道数：~d" components))))
     :data bytes)))

(defun %read-octets (path)
  (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
    (let ((bytes (make-array (file-length in)
                             :element-type '(unsigned-byte 8))))
      (read-sequence bytes in)
      bytes)))

;;; ---------------------------------------------------------------------------
;;; Registry
;;; ---------------------------------------------------------------------------

(defun pdf-registry-image-entry (registry source)
  "SOURCE 是 eikonal.image:image-object 或 CLIM pattern；返回/缓存图片条目。"
  (or (gethash source (pdf-image-registry-entries registry))
      (setf (gethash source (pdf-image-registry-entries registry))
            (cond
              ((typep source 'eikonal.image:image-object)
               (let ((format (eikonal.image:image-object-format source)))
                 (if (member format '(:jpeg :jpg))
                     (let ((bytes
                             (cond
                               ((eikonal.image:image-object-bytes-p source)
                                (eikonal.image:image-object-source source))
                               ((eikonal.image:image-object-resolved-source source)
                                (%read-octets (eikonal.image:image-object-resolved-source source)))
                               (t
                                (error 'pdf-write-error
                                       :stage :image
                                       :object source
                                       :message "JPEG 没有可读的来源。")))))
                       (%jpeg-image-entry (ensure-octets bytes)))
                     (let ((pattern (or (eikonal.image:image-object-pattern source)
                                        (error 'pdf-write-error
                                               :stage :image
                                               :object source
                                               :message "图片无法解码（缺文件/位图后端/格式不支持）。"))))
                       (%pattern-image-entry pattern)))))
              ((typep source 'clime:pattern)
               (%pattern-image-entry source))
              (t
               (error 'pdf-write-error
                      :stage :image
                      :object source
                      :message "无法识别的图片对象。"))))))

(defun pdf-page-use-image (context entry)
  "在当前页资源里登记图片；返回资源名（如 \"Im1\"）。"
  (or (gethash entry (pdf-page-context-image-table context))
      (let ((name (format nil "Im~d" (1+ (length (pdf-page-context-images context))))))
        (push (cons name entry) (pdf-page-context-images context))
        (setf (gethash entry (pdf-page-context-image-table context)) name)
        name)))

(defun pdf-finalize-images (registry writer)
  "为每个图片建 XObject；返回 registry。"
  (maphash
   (lambda (source entry)
     (declare (ignore source))
     (unless (pdf-image-entry-object-id entry)
       (let* ((data (pdf-image-entry-data entry))
              (jpeg-p (eq (pdf-image-entry-kind entry) :jpeg))
              (dict
                (append
                 (list (cons "Type" (pdf-name "XObject"))
                       (cons "Subtype" (pdf-name "Image"))
                       (cons "Width" (pdf-image-entry-width entry))
                       (cons "Height" (pdf-image-entry-height entry))
                       (cons "ColorSpace" (pdf-name (pdf-image-entry-color-space entry)))
                       (cons "BitsPerComponent" 8))
                 (when jpeg-p
                   (list (cons "Filter" (pdf-name "DCTDecode"))))
                 (when (pdf-image-entry-smask entry)
                   nil)))
              (image-id
                (pdf-writer-add
                 writer
                 (make-pdf-stream data
                                  :dict dict
                                  :compress (not jpeg-p)))))
         (when (pdf-image-entry-smask entry)
           (let* ((mask-id
                    (pdf-writer-add
                     writer
                     (make-pdf-stream
                      (pdf-image-entry-smask entry)
                      :dict (list (cons "Type" (pdf-name "XObject"))
                                  (cons "Subtype" (pdf-name "Image"))
                                  (cons "Width" (pdf-image-entry-width entry))
                                  (cons "Height" (pdf-image-entry-height entry))
                                  (cons "ColorSpace" (pdf-name "DeviceGray"))
                                  (cons "BitsPerComponent" 8)))))
                  (image-dict (and (typep (aref (pdf-writer-objects writer)
                                               (1- image-id))
                                          'pdf-stream)
                                   (pdf-stream-dict (aref (pdf-writer-objects writer)
                                                         (1- image-id))))))
             ;; 给图片 stream 的字典追加 SMask；用 PDF 引用对象。
             (setf (pdf-stream-dict (aref (pdf-writer-objects writer) (1- image-id)))
                   (append (pdf-stream-dict (aref (pdf-writer-objects writer) (1- image-id)))
                           (list (cons "SMask" (pdf-ref mask-id)))))))
         (setf (pdf-image-entry-object-id entry) image-id))))
   (pdf-image-registry-entries registry))
  registry)
