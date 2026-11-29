;;; j-review-lint.el --- Batch checks for j-review -*- lexical-binding: t; -*-

(require 'bytecomp)
(require 'checkdoc)

(setq enable-local-variables nil
      enable-dir-local-variables nil)

(unless (require 'package-lint nil t)
  (error "Set PACKAGE_LINT_DIR to the directory containing package-lint.el"))

(let ((sources '("j-review.el" "j-review-model.el" "j-review-session.el" "j-review-notes.el"
                 "j-review-evil.el" "j-review-comments.el"
                 "j-review-narrate.el"))
      (checkdoc-ok t))
  (let ((checkdoc-create-error-function
         (lambda (text start _end &optional _unfixable)
           (setq checkdoc-ok nil)
           (message "%s:%d: %s" (buffer-name) (line-number-at-pos start) text)
           nil)))
    (mapc #'checkdoc-file sources))
  (unless checkdoc-ok
    (kill-emacs 1))
  (dolist (source sources)
    (let* ((output (make-temp-file "j-review-lint-" nil ".elc"))
           (byte-compile-dest-file-function (lambda (_) output))
           (byte-compile-error-on-warn t)
           (compiled (unwind-protect
                         (byte-compile-file source)
                       (delete-file output))))
      (unless compiled
        (kill-emacs 1))))
  (let ((package-lint-main-file "j-review.el")
        (command-line-args-left sources))
    (package-lint-batch-and-exit)))

;;; j-review-lint.el ends here
