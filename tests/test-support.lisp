;;;; PDF 包测试的公共 check/report；不依赖 eikonal 仓已退役的 dev/audits。
(cl:in-package #:cl-user)

(defvar *checks* 0)
(defvar *failures* 0)

(defun check (name ok &optional detail)
  (incf *checks*)
  (unless ok
    (incf *failures*))
  (format t "~&@@@ ~:[失败~;通过~] ~a~@[  ~a~]~%" ok name detail))

(defun report-audit (&key label)
  (format t "~&@@@ ~a检查数 = ~d，失败数 = ~d~%"
          (or label "") *checks* *failures*)
  (zerop *failures*))
