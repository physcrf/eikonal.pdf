;;;; eikonal.pdf 原生导出入口（PDF1.5/1.6）。
;;;;
;;;; WRITE-PDF 把 eikonal.document 排版成页面，再经 PDF1.1 的 writer / PDF1.2
;;;; 的 painter / PDF1.3 的字体 / PDF1.4 的图片写成一份完整 PDF：
;;;; 多页、页码、链接、书签、元数据、页码范围、压缩。失败时删临时文件并保留旧 PDF。
(cl:in-package #:pdf)

;;; ---------------------------------------------------------------------------
;;; Options and helpers
;;; ---------------------------------------------------------------------------

(defun %pdf-normalize-font-fallbacks (fallbacks)
  (mapcar (lambda (source)
            (cond
              ((consp source)
               (let ((value (cdr source)))
                 (if (and (consp value) (getf value :index))
                     (cons (car source) (getf value :index))
                     (cons (car source) (or (and (integerp value) value) 0)))))
              (t source)))
          fallbacks))

(defun %pdf-select-pages (pages selection)
  (let* ((total (length pages))
        (indexes
          (cond
            ((eq selection :all) (loop for i from 1 to total collect i))
            ((integerp selection) (list selection))
            ((listp selection) selection)
            (t (error 'pdf-write-error
                      :stage :pages
                      :object selection
                      :message "PAGES 必须是 :ALL、页号或页号列表。")))))
    (loop for index in indexes
          do (unless (and (integerp index) (<= 1 index total))
               (error 'pdf-write-error
                      :stage :pages
                      :object index
                      :message (format nil "页号 ~s 超出范围（共 ~d 页，从 1 开始）。"
                                       index total)))
          collect (nth (1- index) pages))))

(defun %pdf-date-string (&optional (universal-time (get-universal-time)))
  "PDF 日期格式 D:YYYYMMDDHHmmSS+HH'MM'。"
  (if (stringp universal-time)
      universal-time
      (multiple-value-bind (second minute hour day month year weekday daylight-p zone)
          (decode-universal-time universal-time)
        (declare (ignore weekday daylight-p))
        (format nil "D:~4,'0d~2,'0d~2,'0d~2,'0d~2,'0d~2,'0d~@[~a~]"
                year month day hour minute second
                (if (zerop zone)
                    "Z"
                    (format nil "~a~2,'0d'~2,'0d'"
                            (if (minusp zone) "-" "+")
                            (abs (truncate zone 1))
                            (round (* 60 (abs (mod zone 1))))))))))

(defun %pdf-info-dict (document metadata)
  (let* ((title (or (getf metadata :title)
                    (ignore-errors (doc:document-display-title document))))
         (author (getf metadata :author))
         (subject (getf metadata :subject))
         (keywords (getf metadata :keywords))
         (creator (or (getf metadata :creator) "eikonal.pdf"))
         (producer (or (getf metadata :producer) "eikonal.pdf"))
         (creation-date (or (getf metadata :creation-date) (get-universal-time)))
         (mod-date (or (getf metadata :mod-date) creation-date))
         (entries
           (append
            (list "Producer" (pdf-string producer)
                  "Creator" (pdf-string creator)
                  "CreationDate" (pdf-string (%pdf-date-string creation-date))
                  "ModDate" (pdf-string (%pdf-date-string mod-date)))
            (when title (list "Title" (pdf-string title)))
            (when author (list "Author" (pdf-string author)))
            (when subject (list "Subject" (pdf-string subject)))
            (when keywords
              (list "Keywords"
                    (pdf-string (if (listp keywords)
                                    (format nil "~{~a~^, ~}" keywords)
                                    keywords)))))))
    (apply #'pdf-dict entries)))

;;; ---------------------------------------------------------------------------
;;; Headings / outlines
;;; ---------------------------------------------------------------------------

(defstruct (pdf-outline-node (:constructor %make-pdf-outline-node))
  title level page y id children parent (count 0))

(defun %pdf-collect-headings (document)
  "按文档顺序返回 ((path level title) ...)。"
  (let ((result '()))
    (labels ((walk (nodes base-path)
               (loop for node in nodes
                     for index from 0
                     for path = (concatenate 'vector base-path (list index))
                     do (when (eq (doc:node-kind node) :block)
                          (when (eq (doc:node-block-kind node) :heading)
                            (let ((attributes (doc:node-attributes node)))
                              (push (list path
                                          (or (getf attributes :heading-level)
                                              (getf attributes :level)
                                              1)
                                          (string-trim
                                           '(#\Space #\Tab #\Newline #\Return)
                                           (doc:node-plain-text node))
                                          (or (getf attributes :label)
                                              (getf attributes :id)))
                                    result)))
                          (walk (doc:node-children node) path)))))
      (walk (doc:document-nodes document)
            (make-array 0 :adjustable t :fill-pointer 0)))
    (nreverse (remove-if (lambda (entry) (zerop (length (third entry)))) result))))

(defun %pdf-outline-tree (state document)
  (let* ((targets (pdf-export-state-targets state))
         (root (%make-pdf-outline-node :title "root" :level 0 :page 0 :y 0))
         (stack (list root)))
    (dolist (entry (%pdf-collect-headings document))
      (destructuring-bind (path level title label) entry
        (declare (ignore label))
        (let ((target (gethash path targets)))
          (when target
            (destructuring-bind (page-index y) target
              (let ((node (%make-pdf-outline-node
                           :title title :level level :page page-index :y y)))
                (loop while (>= (pdf-outline-node-level (first stack)) level)
                      do (pop stack))
                (setf (pdf-outline-node-parent node) (first stack))
                (push node (pdf-outline-node-children (first stack)))
                (push node stack)))))))
    (labels ((finish (node)
               (setf (pdf-outline-node-children node)
                     (nreverse (pdf-outline-node-children node)))
               (let ((count 0))
                 (dolist (child (pdf-outline-node-children node))
                   (incf count (1+ (finish child))))
                 (setf (pdf-outline-node-count node) count)
                 count)))
      (finish root))
    root))

(defun %pdf-count-outline (node)
  (+ (pdf-outline-node-count node)
     (length (pdf-outline-node-children node))))

(defun %pdf-write-outlines (writer root page-ids heights)
  "写全部 outline 对象并填根 /Outlines；返回根对象 ID。"
  (labels ((reserve (node)
             (dolist (child (pdf-outline-node-children node))
               (setf (pdf-outline-node-id child) (pdf-writer-reserve writer))
               (reserve child)))
           (write-node (node parent-ref)
             (let* ((children (pdf-outline-node-children node))
                    (id (pdf-outline-node-id node))
                    (page-id (aref page-ids (1- (pdf-outline-node-page node))))
                    (page-height (aref heights (1- (pdf-outline-node-page node))))
                    (first (first children))
                    (last (car (last children)))
                    (entries
                      (append
                       (list (cons "Title" (pdf-string (pdf-outline-node-title node)))
                             (cons "Parent" parent-ref)
                             (cons "Dest" (pdf-array (pdf-ref page-id)
                                                     (pdf-name "XYZ")
                                                     0
                                                     (- page-height
                                                        (pdf-outline-node-y node))
                                                     0)))
                       (when children
                         (list (cons "First" (pdf-ref (pdf-outline-node-id first)))
                               (cons "Last" (pdf-ref (pdf-outline-node-id last)))
                               (cons "Count" (pdf-outline-node-count node)))))))
               (pdf-writer-set writer id (apply #'pdf-dict entries))))
           (link-siblings (children parent-ref)
             (loop for child in children
                   for previous = nil then child
                   for next = (second (member child children))
                   do (let ((id (pdf-outline-node-id child)))
                        (pdf-writer-set
                         writer id
                         (apply #'pdf-dict
                                (append
                                 (list "Title" (pdf-string
                                                (pdf-outline-node-title child))
                                       "Parent" parent-ref
                                       "Dest" (pdf-array
                                                (pdf-ref (aref page-ids
                                                               (1- (pdf-outline-node-page child))))
                                                (pdf-name "XYZ")
                                                0
                                                (- (aref heights
                                                         (1- (pdf-outline-node-page child)))
                                                   (pdf-outline-node-y child))
                                                0))
                                 (when previous
                                   (list "Prev" (pdf-ref (pdf-outline-node-id previous))))
                                 (when next
                                   (list "Next" (pdf-ref (pdf-outline-node-id next))))
                                 (when (pdf-outline-node-children child)
                                   (let ((grandchildren
                                           (pdf-outline-node-children child)))
                                     (list "First" (pdf-ref (pdf-outline-node-id
                                                             (first grandchildren)))
                                           "Last" (pdf-ref (pdf-outline-node-id
                                                            (car (last grandchildren))))
                                           "Count" (pdf-outline-node-count child)))))))
                        (when (pdf-outline-node-children child)
                          (link-siblings (pdf-outline-node-children child)
                                         (pdf-ref id)))))))
    (setf (pdf-outline-node-id root) (pdf-writer-reserve writer))
    (reserve root)
    (let* ((children (pdf-outline-node-children root))
           (first (first children))
           (last (car (last children))))
      (link-siblings children (pdf-ref (pdf-outline-node-id root)))
      (pdf-writer-set
       writer (pdf-outline-node-id root)
       (pdf-dict "Type" (pdf-name "Outlines")
                 "First" (pdf-ref (pdf-outline-node-id first))
                 "Last" (pdf-ref (pdf-outline-node-id last))
                 "Count" (pdf-outline-node-count root)))
      (pdf-outline-node-id root))))

;;; ---------------------------------------------------------------------------
;;; Page resources / annotations
;;; ---------------------------------------------------------------------------

(defun %pdf-page-resource-dict (context)
  (let ((font-entries (pdf-page-context-fonts context))
        (image-entries (pdf-page-context-images context)))
    (pdf-dict
     "Font" (apply #'pdf-dict
                   (loop for (name . entry) in font-entries
                         collect name
                         collect (pdf-ref (pdf-ttf-entry-object-id entry))))
     "XObject" (apply #'pdf-dict
                      (loop for (name . entry) in image-entries
                            collect name
                            collect (pdf-ref (pdf-image-entry-object-id entry)))))))

(defun %pdf-page-annotations (writer page state)
  "为 PAGE 的链接注释建间接对象；返回引用列表。"
  (loop for annotation in (reverse (pdf-page-context-annotations
                                    (pdf-export-page-context page)))
        for kind = (getf annotation :kind)
        for rect = (getf annotation :rect)
        for action
          = (case kind
              (:uri
               (pdf-dict "S" (pdf-name "URI")
                         "URI" (pdf-string (getf annotation :url))))
              (:dest
               (let ((target (gethash (string-downcase (getf annotation :label))
                                      (pdf-export-state-labels state))))
                 (when target
                   (destructuring-bind (target-index target-y) target
                     (let ((target-page
                             (nth (1- target-index)
                                  (pdf-export-state-pages state))))
                       (when target-page
                         (list target-page target-y)))))))
              (t nil))
        when action
          collect
          (pdf-ref
           (pdf-writer-add
            writer
            (%make-pdf-dict
             (append
              (list (cons "Type" (pdf-name "Annot"))
                    (cons "Subtype" (pdf-name "Link"))
                    (cons "Rect" (pdf-array (first rect) (second rect)
                                            (third rect) (fourth rect)))
                    (cons "Border" (pdf-array 0 0 0))
                    (cons "P" (pdf-ref (pdf-export-page-page-id page))))
              (if (eq kind :dest)
                  (destructuring-bind (target-page target-y) action
                    (list (cons "Dest"
                                (pdf-array
                                 (pdf-ref (pdf-export-page-page-id target-page))
                                 (pdf-name "XYZ")
                                 0
                                 (- (export:page-height
                                     (pdf-export-page-source target-page))
                                    target-y)
                                 0))))
                  (list (cons "A" action)))))))))

;;; ---------------------------------------------------------------------------
;;; Public API
;;; ---------------------------------------------------------------------------

(defun write-pdf (document pathname
                  &key (page-size export:*default-page-size*) margins
                       (pages :all) metadata (bookmarks t) (links t)
                       (page-numbers nil) (compress t) font-fallbacks)
  "把 DOCUMENT 写成 PATHNAME；返回 PATHNAME。

KEY：
  :PAGE-SIZE       纸张关键字（:A4/:LETTER…）或 (宽 高)，单位 pt
  :MARGINS         (上 右 下 左)，单位 pt
  :PAGES           :ALL、单页或页号列表（1 起）
  :METADATA        plist：:title/:author/:subject/:keywords/:creator/:producer/:creation-date
  :BOOKMARKS       是否写标题大纲（默认 T）
  :LINKS           是否写外部链接注释（默认 T）
  :PAGE-NUMBERS    是否在页脚居中写页码（默认 NIL）
  :COMPRESS        是否压缩内容/图片/字体流（默认 T）
  :FONT-FALLBACKS  额外的回退字体（路径或 (路径 . 索引)）

失败时去掉临时文件，旧文件保持不动；错误类型是 PDF-WRITE-ERROR。"
  (let ((pathname (pathname pathname)))
    (when (uiop:directory-pathname-p pathname)
      (error 'pdf-write-error :stage :path :object pathname
                              :message "输出路径是目录。"))
    (let ((temporary nil) (device nil))
      (unwind-protect
           (handler-case
               (progn
                 (multiple-value-bind (page-width page-height)
                     (export:page-size page-size)
                   (let* ((margins (or margins export:*default-margins*))
                          (device (setf device
                                        (eikonal.clim.raster-image:make-raster-device
                                         :width (max 16 (ceiling page-width))
                                         :height (max 16 (ceiling page-height))
                                         :scale 1)))
                          (stream (clim:medium-sheet (clim:device-medium device)))
                          (base-style (clim:make-text-style
                                       :sans-serif :roman
                                       tsclim:*typeset-base-font-size*))
                          (port (clim:port (clim:device-medium device)))
                          (writer (make-pdf-writer :compress compress))
                          (registry (make-pdf-font-registry
                                     :port port
                                     :font-fallbacks
                                     (%pdf-normalize-font-fallbacks font-fallbacks)))
                          (images (make-pdf-image-registry))
                          (state (%make-pdf-export-state
                                  :writer writer
                                  :font-registry registry
                                  :image-registry images
                                  :base-text-style base-style
                                  :raster-device device
                                  :raster-stream stream
                                  :options (list :bookmarks bookmarks :links links
                                                 :page-numbers page-numbers
                                                 :metadata metadata))))
                     (setf (clim:medium-text-style stream) base-style)
                     (let* ((all-pages (export:document-pages
                                       document
                                       :page-size page-size
                                       :margins margins
                                       :stream stream))
                            (selected-pages (%pdf-select-pages all-pages pages))
                            (export-pages
                              (loop for source in selected-pages
                                    for index from 1
                                    collect (%make-pdf-export-page
                                             :source source
                                             :index index
                                             :context (make-pdf-page-context)))))
                       (setf (pdf-export-state-pages state) export-pages)
                       ;; --- PDF1.2: paint every selected page ------------------
                       (dolist (page export-pages)
                         (let* ((source (pdf-export-page-source page))
                                (layout (export:page-layout source))
                                (context (pdf-export-page-context page))
                                (painter (make-instance 'pdf-painter
                                                        :state state
                                                        :page page
                                                        :stream stream
                                                        :x (export:page-content-x source)
                                                        :y (- (export:page-content-y source)
                                                              (export:page-y0 source))
                                                        :baseline 0)))
                           (tsclim:paint-typeset-layout
                            layout stream
                            :painter painter
                            :x (export:page-content-x source)
                            :y (- (export:page-content-y source)
                                  (export:page-y0 source))
                            :clip-y0 (export:page-y0 source)
                            :clip-y1 (export:page-y1 source))
                           ;; 页码放页脚（内容区底部以下、页面底边以内）。
                           (when page-numbers
                             (let* ((style (clim:make-text-style
                                            :sans-serif :roman 9))
                                    (label (format nil "~d" (pdf-export-page-index page)))
                                    (width (clim:with-drawing-options
                                               (stream :text-style style)
                                             (clim:stream-string-width stream label)))
                                    (margins (export:page-margins source))
                                    (bottom (third margins))
                                    (pdf-x (/ (- (pdf-export-page-width page) width) 2))
                                    (clim-y (- (pdf-export-page-height page)
                                               (max 12 (/ bottom 2)))))
                               (pdf-draw-text state page context label pdf-x clim-y
                                              style :ink clim:+black+)))))
                       ;; 内部链接：标题 label -> (页 . y)。
                       (let ((labels (pdf-export-state-labels state))
                             (targets (pdf-export-state-targets state)))
                         (dolist (entry (%pdf-collect-headings document))
                           (destructuring-bind (path level title label) entry
                             (declare (ignore level title))
                             (let ((target (gethash path targets)))
                               (when (and label target)
                                 (setf (gethash label labels) target
                                       (gethash (string-downcase label) labels) target))))))
                       ;; --- PDF1.3/1.4: finalize fonts/images ----------------
                       (pdf-finalize-fonts registry writer)
                       (pdf-finalize-images images writer)
                       ;; --- PDF1.5/1.6: objects, pages, annotations ----------
                       (let* ((pages-id (pdf-writer-reserve writer))
                              (page-ids (coerce
                                         (loop for page in export-pages
                                               collect (let ((id (pdf-writer-reserve writer)))
                                                         (setf (pdf-export-page-page-id page) id)
                                                         id))
                                         'vector))
                              (heights (coerce
                                        (loop for page in export-pages
                                              collect (pdf-export-page-height page))
                                        'vector))
                              (annotation-refs nil))
                         (dolist (page export-pages)
                           (let* ((context (pdf-export-page-context page))
                                  (content (pdf-content-string context))
                                  (annotations (when links
                                                 (%pdf-page-annotations writer page state)))
                                  (content-id (pdf-writer-add
                                               writer
                                               (make-pdf-stream content)))
                                  (entries
                                    (append
                                     (list (cons "Type" (pdf-name "Page"))
                                           (cons "Parent" (pdf-ref pages-id))
                                           (cons "MediaBox"
                                                 (pdf-array 0 0
                                                            (export:page-width
                                                             (pdf-export-page-source page))
                                                            (export:page-height
                                                             (pdf-export-page-source page))))
                                           (cons "Resources"
                                                 (%pdf-page-resource-dict context))
                                           (cons "Contents" (pdf-ref content-id)))
                                     (when annotations
                                       (list (cons "Annots"
                                                   (apply #'pdf-array annotations)))))))
                             (pdf-writer-set writer (pdf-export-page-page-id page)
                                             (apply #'pdf-dict entries))))
                         (let* ((outline-id
                                  (when bookmarks
                                    (let ((root (%pdf-outline-tree state document)))
                                      (when (plusp (length (pdf-outline-node-children root)))
                                        (%pdf-write-outlines writer root page-ids heights)))))
                                (catalog-id
                                  (pdf-writer-add
                                   writer
                                   (apply #'pdf-dict
                                          (append
                                           (list "Type" (pdf-name "Catalog")
                                                 "Pages" (pdf-ref pages-id))
                                           (when outline-id
                                             (list "Outlines" (pdf-ref outline-id)
                                                   "PageMode" (pdf-name "UseOutlines")))))))
                                (info-id (pdf-writer-add
                                          writer
                                          (%pdf-info-dict document
                                                          (or metadata '())))))
                           (pdf-writer-set
                            writer pages-id
                            (pdf-dict "Type" (pdf-name "Pages")
                                      "Kids" (apply #'pdf-array
                                                    (loop for id across page-ids
                                                          collect (pdf-ref id)))
                                      "Count" (length export-pages)))
                           (setf (pdf-writer-root writer) catalog-id
                                 (pdf-writer-info writer) info-id))
                         (ensure-directories-exist pathname)
                         (setf temporary
                               (merge-pathnames
                                (format nil ".~a-~d-~d.tmp"
                                        (or (pathname-name pathname) "pdf")
                                        (get-universal-time)
                                        (random 1000000))
                                (uiop:pathname-directory-pathname pathname)))
                         (pdf-writer-write writer temporary)
                         ;; 原子改名：旧 PDF 只有在完整写成功后才被替换。
                         (uiop:rename-file-overwriting-target temporary pathname)
                         (setf temporary nil)
                         pathname)))))
             (pdf-write-error (condition)
               (error condition))
             (export:export-error (condition)
               (error 'pdf-write-error
                      :stage :layout
                      :message (export:export-error-message condition)))
             (error (condition)
               (error 'pdf-write-error
                      :stage :write
                      :message (princ-to-string condition))))
        (when (and temporary (probe-file temporary))
          (ignore-errors (delete-file temporary)))
        (when device
          (ignore-errors (clim:device-end device)))))))
