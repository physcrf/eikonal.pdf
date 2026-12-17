;;;; 原生 PDF 对象模型与写出器（PDF1.1）。
;;;;
;;;; 这里只关心 PDF 语法：对象、间接引用、stream、xref、trailer、Info。
;;;; 页面/字体/图片的业务语义在 pdf-export / pdf-fonts / pdf-images 里；
;;;; 本文件不依赖 cl-pdf，也不生成任何页面内容。
(cl:in-package #:pdf)

(define-condition pdf-write-error (pdf-error)
  ((stage :initarg :stage :initform :write :reader pdf-write-error-stage)
   (object :initarg :object :initform nil :reader pdf-write-error-object))
  (:report (lambda (condition stream)
             (format stream "写 PDF 失败（~(~a~)~@[：~a~]）：~a"
                     (pdf-write-error-stage condition)
                     (pdf-write-error-object condition)
                     (pdf-error-message condition))))
  (:documentation "写出阶段的错误；MESSAGE 是用户可读的原因，STAGE 说明失败在哪一步。"))

;;; ---------------------------------------------------------------------------
;;; Values
;;; ---------------------------------------------------------------------------

(defstruct (pdf-name (:constructor make-pdf-name (name)))
  name)

(defstruct (pdf-string (:constructor make-pdf-string (string)))
  string)

(defun pdf-name (name) (make-pdf-name name))
(defun pdf-string (string) (make-pdf-string string))

(defstruct (pdf-hex-string (:constructor make-pdf-hex-string (bytes)))
  bytes)

(defstruct (pdf-dict (:constructor %make-pdf-dict (entries)))
  entries)

(defun pdf-dict (&rest entries)
  "构造字典：接受 KEY VALUE ... 平铺对，或单个 (KEY . VALUE) 的 alist。"
  (%make-pdf-dict
   (cond
     ((and entries (every #'consp entries))
      (loop for (key . value) in entries
            collect (cons (string key) value)))
     ((and (= (length entries) 1)
           (listp (first entries))
           (every #'consp (first entries)))
      (loop for (key . value) in (first entries)
            collect (cons (string key) value)))
     (t
      (loop for (key value) on entries by #'cddr
            collect (cons (string key) value))))))

(defstruct (pdf-array (:constructor pdf-array (&rest items)))
  items)

(defstruct (pdf-ref (:constructor pdf-ref (id)))
  id)

(defstruct (pdf-stream (:constructor %make-pdf-stream (data dict compress)))
  data
  dict
  (compress t))

(defun make-pdf-stream (data &key (dict nil) (compress t))
  "DATA 为字符串或 octet 向量；DICT 是额外的 stream 字典项。"
  (%make-pdf-stream (if (stringp data) (string-to-octets data) data)
                    dict compress))

(defun pdf-utf16-string (string)
  "UTF-16BE 十六进制字符串（带 BOM），用于中文元数据。"
  (let ((bytes (make-array (+ 2 (* 2 (length string)))
                           :element-type '(unsigned-byte 8)))
        (index 2))
    (setf (aref bytes 0) #xFE (aref bytes 1) #xFF)
    (loop for char across string
          for code = (char-code char)
          do (if (<= code #xFFFF)
                 (progn
                   (setf (aref bytes index) (ldb (byte 8 8) code)
                         (aref bytes (1+ index)) (ldb (byte 8 0) code))
                   (incf index 2))
                 (let* ((value (- code #x10000))
                        (high (+ #xD800 (ash value -10)))
                        (low (+ #xDC00 (logand value #x3FF))))
                   (setf (aref bytes index) (ldb (byte 8 8) high)
                         (aref bytes (1+ index)) (ldb (byte 8 0) high)
                         (aref bytes (+ index 2)) (ldb (byte 8 8) low)
                         (aref bytes (+ index 3)) (ldb (byte 8 0) low))
                   (incf index 4))))
    (make-pdf-hex-string bytes)))

;;; ---------------------------------------------------------------------------
;;; Byte helpers
;;; ---------------------------------------------------------------------------

(defun string-to-octets (string)
  (let ((bytes (make-array (length string) :element-type '(unsigned-byte 8))))
    (loop for char across string
          for index from 0
          for code = (char-code char)
          do (setf (aref bytes index) (logand #xFF code)))
    bytes))

(defun %write-ascii (stream string)
  (write-sequence (string-to-octets string) stream))

(defun octet-vector-p (object)
  (typep object '(simple-array (unsigned-byte 8) (*))))

(defun ensure-octets (bytes)
  "把向量收成 simple octet 向量（SALZA2 的压缩入口要求）。"
  (cond
    ((typep bytes '(simple-array (unsigned-byte 8) (*))) bytes)
    ((stringp bytes) (string-to-octets bytes))
    (t
     (let ((copy (make-array (length bytes) :element-type '(unsigned-byte 8))))
       (loop for index below (length bytes)
             do (setf (aref copy index) (aref bytes index)))
       copy))))

(defun %hex-digit (value)
  (char "0123456789ABCDEF" value))

(defun %write-name (name stream)
  (write-byte (char-code #\/) stream)
  (loop for char across name
        for code = (char-code char)
        do (if (or (<= code 32) (> code 126)
                   (find char "()<>[]{}/%#"))
               (progn
                 (write-byte (char-code #\#) stream)
                 (write-byte (char-code (%hex-digit (ldb (byte 4 4) code))) stream)
                 (write-byte (char-code (%hex-digit (ldb (byte 4 0) code))) stream))
               (write-byte (char-code char) stream))))

(defun %write-literal-string (string stream)
  (write-byte (char-code #\() stream)
  (loop for char across string
        for code = (char-code char)
        do (cond
             ((or (= code (char-code #\\)) (= code (char-code #\()))
              (write-byte (char-code #\\) stream)
              (write-byte (char-code char) stream))
             ((= code (char-code #\)))
              (write-byte (char-code #\\) stream)
              (write-byte (char-code char) stream))
             ((or (< code 32) (> code 126))
              (let ((octet (if (< code 256) code ?\?)))
                (%write-ascii stream (format nil "\\~3,'0o" octet))))
             (t (write-byte (char-code char) stream))))
  (write-byte (char-code #\)) stream))

(defun %write-hex-bytes (bytes stream)
  (write-byte (char-code #\<) stream)
  (loop for byte across bytes
        do (write-byte (char-code (%hex-digit (ldb (byte 4 4) byte))) stream)
           (write-byte (char-code (%hex-digit (ldb (byte 4 0) byte))) stream))
  (write-byte (char-code #\>) stream))

(defun %write-string-value (string stream)
  "含非 Latin-1 字符时自动改用 UTF-16BE 十六进制。"
  (if (some (lambda (char) (> (char-code char) 255)) string)
      (%write-hex-bytes (pdf-hex-string-bytes (pdf-utf16-string string)) stream)
      (%write-literal-string string stream)))

(defun %write-pdf-number (number stream)
  (cond
    ((integerp number)
     (%write-ascii stream (format nil "~d" number)))
    ((realp number)
     (let ((value (coerce number 'double-float)))
       (if (= value (fround value))
           (%write-ascii stream (format nil "~d" (round value)))
           (%write-ascii stream (format nil "~,4f" value)))))
    (t (error 'pdf-write-error
              :stage :serialize
              :message (format nil "不是 PDF 数字：~s" number)))))

(defun %write-pdf-value (writer value stream &key (indirect-p nil))
  (declare (ignore writer indirect-p))
  (typecase value
    (null (%write-ascii stream "null"))
    (pdf-name (%write-name (pdf-name-name value) stream))
    (pdf-string (%write-string-value (pdf-string-string value) stream))
    (pdf-hex-string (%write-hex-bytes (pdf-hex-string-bytes value) stream))
    (pdf-ref (%write-ascii stream (format nil "~d 0 R" (pdf-ref-id value))))
    (pdf-array
     (write-byte (char-code #\[) stream)
     (loop for item in (pdf-array-items value)
           for first = t then nil
           do (unless first (write-byte 32 stream))
              (%write-pdf-value writer item stream))
     (write-byte (char-code #\]) stream))
    (pdf-dict
     (%write-ascii stream "<<")
     (loop for (key . item) in (pdf-dict-entries value)
           do (write-byte 32 stream)
              (%write-name key stream)
              (write-byte 32 stream)
              (%write-pdf-value writer item stream))
     (%write-ascii stream ">>"))
    (pdf-stream
     (%write-pdf-stream writer value stream))
    ((or integer float rational)
     (%write-pdf-number value stream))
    (t
     (error 'pdf-write-error
            :stage :serialize
            :message (format nil "无法序列化的 PDF 值：~s" (if (consp value) (list :cons (subseq value 0 (min 3 (length value)))) value))))))

(defun %write-pdf-stream (writer stream-object stream)
  (declare (ignore writer))
  (let* ((raw (ensure-octets (pdf-stream-data stream-object)))
         (compress (and (pdf-stream-compress stream-object)
                        *pdf-writer-compress-streams*))
         (data (if compress
                   (salza2:compress-data raw 'salza2:zlib-compressor)
                   raw))
         (dict-entries (copy-list (pdf-stream-dict stream-object)))
         (dict-entries
           (if compress
               (append (list (cons "Filter" (pdf-name "FlateDecode")))
                       dict-entries)
               dict-entries)))
    (%write-ascii stream "<<")
    (loop for (key . item) in dict-entries
          do (write-byte 32 stream)
             (%write-name key stream)
             (write-byte 32 stream)
             (%write-pdf-value nil item stream))
    (%write-ascii stream (format nil " /Length ~d >>~%stream~%" (length data)))
    (write-sequence data stream)
    (write-byte 10 stream)
    (%write-ascii stream "endstream")))

;;; The stream writer is recursive through PDF-STREAM; keep the compression
;;; choice dynamic so nested serialization does not need a separate writer.
(defvar *pdf-writer-compress-streams* t)

;;; ---------------------------------------------------------------------------
;;; Writer
;;; ---------------------------------------------------------------------------

(defstruct (pdf-writer (:constructor %make-pdf-writer))
  (objects (make-array 16 :adjustable t :fill-pointer 0))
  (compress t)
  (info nil)
  (root nil)
  (id-count 0))

(defun make-pdf-writer (&key (compress t))
  (let ((writer (%make-pdf-writer :compress compress)))
    writer))

(defun pdf-writer-reserve (writer)
  "预留一个对象号（1 起），返回 ID。"
  (vector-push-extend nil (pdf-writer-objects writer))
  (incf (pdf-writer-id-count writer)))

(defun pdf-writer-set (writer id value)
  (setf (aref (pdf-writer-objects writer) (1- id)) value)
  id)

(defun pdf-writer-add (writer value)
  (pdf-writer-set writer (pdf-writer-reserve writer) value))

(defun pdf-writer-count (writer)
  (pdf-writer-id-count writer))

(defun pdf-writer-write (writer pathname)
  "把 WRITER 写到 PATHNAME（二进制，经典 xref）。返回 PATHNAME。"
  (let ((pathname (pathname pathname)))
    (ensure-directories-exist pathname)
    (with-open-file (out pathname :direction :output :if-exists :supersede
                                  :if-does-not-exist :create
                                  :element-type '(unsigned-byte 8))
      (let ((*pdf-writer-compress-streams* (pdf-writer-compress writer)))
        (write-sequence (string-to-octets "%PDF-1.7") out)
        (write-sequence (vector 10 37 226 227 207 211 10) out)
        (let ((offsets (make-array (1+ (pdf-writer-id-count writer))
                                   :initial-element 0)))
          (loop for id from 1 to (pdf-writer-id-count writer)
                for value = (aref (pdf-writer-objects writer) (1- id))
                do (unless value
                     (error 'pdf-write-error
                            :stage :serialize
                            :object id
                            :message (format nil "对象 ~d 没有填值。" id)))
                   (setf (aref offsets id) (file-position out))
                   (%write-ascii out (format nil "~d 0 obj~%" id))
                   (%write-pdf-value writer value out)
                   (%write-ascii out (format nil "~%endobj~%")))
          (let ((xref-position (file-position out))
                (size (1+ (pdf-writer-id-count writer))))
            (%write-ascii out (format nil "xref~%0 ~d~%0000000000 65535 f~%" size))
            (loop for id from 1 below size
                  do (%write-ascii out (format nil "~10,'0d 00000 n~%" (aref offsets id))))
            (%write-ascii out (format nil "trailer~%<< /Size ~d /Root ~d 0 R~@[ /Info ~d 0 R~] >>~%startxref~%~d~%%EOF~%"
                                      size (pdf-writer-root writer)
                                      (pdf-writer-info writer)
                                      xref-position))))))
    pathname))
