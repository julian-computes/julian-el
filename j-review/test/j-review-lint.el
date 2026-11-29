;;; j-review-lint.el --- Batch checks for j-review -*- lexical-binding: t; -*-

(require 'bytecomp)
(require 'checkdoc)

(setq enable-local-variables nil
      enable-dir-local-variables nil)

(unless (require 'package-lint nil t)
  (error "Set PACKAGE_LINT_DIR to the directory containing package-lint.el"))

(let ((source "j-review.el")
      (checkdoc-ok t))
  (let ((checkdoc-create-error-function
         (lambda (text start _end &optional _unfixable)
           (setq checkdoc-ok nil)
           (message "%s:%d: %s" (buffer-name) (line-number-at-pos start) text)
           nil)))
    (checkdoc-file source))
  (unless checkdoc-ok
    (kill-emacs 1))
  (let* ((output (make-temp-file "j-review-lint-" nil ".elc"))
         (byte-compile-dest-file-function (lambda (_) output))
         (byte-compile-error-on-warn t)
         (compiled (unwind-protect
                       (byte-compile-file source)
                     (delete-file output))))
    (unless compiled
      (kill-emacs 1)))
  (let ((command-line-args-left (list source)))
    (package-lint-batch-and-exit)))

;;; j-review-lint.el ends here
