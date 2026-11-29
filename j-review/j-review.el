;;; j-review.el --- Review committed Git changes -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;; Version: 0.1.0
;; URL: https://github.com/julian-computes/julian-el/tree/main/j-review
;; Package-Requires: ((emacs "31.1"))
;; Keywords: vc, tools

;;; Commentary:

;; Review Git revisions in an existing Emacs frame.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'ediff)

(defgroup j-review nil
  "Review committed Git changes."
  :group 'vc)

(define-error 'j-review-error "Cannot open Git review" 'user-error)

(defun j-review--fail (reason message)
  "Report a review blocker with symbolic REASON and descriptive MESSAGE."
  (signal 'j-review-error (list reason message)))

(cl-defstruct (j-review--selection (:constructor j-review--make-selection))
  root git-directory kind labels bases tip commits details)

(cl-defstruct (j-review--commit (:constructor j-review--make-commit))
  id parent merge subject files)

(cl-defstruct (j-review--file (:constructor j-review--make-file))
  kind old-path new-path old-mode new-mode old-id new-id comparison)

(cl-defstruct (j-review--comparison (:constructor j-review--make-comparison))
  kind hunks)

(cl-defstruct (j-review--position (:constructor j-review--make-position (commit &optional file hunk)))
  commit file hunk)

(cl-defstruct (j-review--session (:constructor j-review--make-session))
  selection position (context-scope 'file))

(cl-defstruct (j-review--view (:constructor j-review--make-view))
  frame configuration buffers control header left right context window-buffers file
  source source-tick dirty-source context-key context-results)

(cl-defstruct (j-review--entry (:constructor j-review--make-entry))
  session view checkout)

(cl-defstruct (j-review--checkout (:constructor j-review--make-checkout))
  original expected paused rewrite)

(cl-defstruct (j-review--rewrite (:constructor j-review--make-rewrite))
  branch old-tip old-commit successors refs frame amended (phase 'preparing))

(defvar j-review--entries (make-hash-table :test #'equal)
  "Review entries indexed by canonical worktree Git directory.")

(defcustom j-review-synchronize-checkout t
  "Whether a new review synchronizes the existing Git checkout by default."
  :type 'boolean)

(defvar j-review--context-providers nil
  "Providers keyed by identifier in registration order.")

(defvar j-review--context-generation 0
  "Counter used to refresh the view after provider registration changes.")

(defvar-local j-review--shown-context nil
  "Context key last drawn in this buffer.")

;;; Read committed changes

(defun j-review--git (directory &rest arguments)
  "Run read-only Git ARGUMENTS in DIRECTORY, returning (STATUS . BYTES)."
  (let ((default-directory directory)
        (coding-system-for-read 'no-conversion)
        (coding-system-for-write 'utf-8-unix)
        (process-environment (copy-sequence process-environment)))
    ;; Keep partial-clone object reads offline by disabling on-demand fetches.
    (setenv "GIT_NO_LAZY_FETCH" "1")
    ;; Skip optional writes and locks, such as refreshing the index for status.
    (setenv "GIT_OPTIONAL_LOCKS" "0")
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (let ((status (apply #'process-file "git" nil (list t nil) nil arguments)))
        (cons status (buffer-string))))))

(defun j-review--git-write (directory &rest arguments)
  "Run Git ARGUMENTS in DIRECTORY, reporting failure with Git's output."
  (let ((default-directory directory)
        (process-environment (copy-sequence process-environment)))
    (setenv "GIT_NO_LAZY_FETCH" "1")
    (setenv "GIT_TERMINAL_PROMPT" "0")
    (with-temp-buffer
      (let ((status (apply #'process-file "git" nil (list t t) nil arguments)))
        (cons status (string-trim-right (buffer-string)))))))

(defun j-review--git-read (directory &rest arguments)
  "Return the output of Git ARGUMENTS in DIRECTORY or report a blocker."
  (pcase-let ((`(,status . ,output) (apply #'j-review--git directory arguments)))
    (unless (equal status 0)
      (j-review--fail 'git-error
                      (format "Git %s failed (status %s)" (car arguments) status)))
    output))

(defun j-review--decode-path (bytes)
  "Decode Git path BYTES using the local file name coding system."
  (decode-coding-string bytes (or file-name-coding-system
                                  default-file-name-coding-system 'utf-8-unix)))

(defun j-review--repository (path)
  "Return the canonical checkout root and Git directory for PATH."
  (unless (and (stringp path) (not (file-remote-p path)) (file-directory-p path))
    (j-review--fail 'invalid-repository "Specify an existing local checkout directory"))
  (let* ((directory (file-name-as-directory (expand-file-name path)))
         (top (j-review--git directory "rev-parse" "--show-toplevel")))
    (unless (equal (car top) 0)
      (j-review--fail 'invalid-repository "Directory is outside a Git checkout"))
    (let ((root (j-review--decode-path (string-remove-suffix "\n" (cdr top))))
          (git-dir (j-review--git-read directory "rev-parse" "--absolute-git-dir")))
      (cons (file-name-as-directory (file-truename root))
            (file-truename (j-review--decode-path (string-remove-suffix "\n" git-dir)))))))

(defun j-review--resolve (root revision)
  "Resolve REVISION to a commit object ID in the checkout at ROOT."
  (pcase-let ((`(,status . ,output)
               (j-review--git root "rev-parse" "--verify" "--end-of-options"
                              (concat revision "^{commit}"))))
    (unless (equal status 0)
      (j-review--fail 'invalid-revision (format "Cannot resolve %S to a commit" revision)))
    (string-remove-suffix "\n" output)))

(defun j-review--selection-for (repository commit range branch base &optional worktree)
  "Resolve a committed selection in REPOSITORY.
Supply COMMIT, RANGE, or BRANCH with BASE.
Use WORKTREE if the checkout root and Git directory have been resolved."
  (unless (and (= 1 (length (delq nil (list commit range branch))))
               (eq (not (null branch)) (not (null base)))
               (cl-every (lambda (value) (or (null value) (and (stringp value)
                                                              (not (string-empty-p value)))))
                         (list commit range branch base)))
    (j-review--fail 'invalid-selection "Specify a commit, a BASE..TIP range, or a branch and base"))
  (pcase-let* ((`(,root . ,git-directory) (or worktree (j-review--repository repository)))
               (kind (cond (commit 'commit) (range 'range) (t 'branch)))
               (labels (pcase kind
                         ('commit (list commit))
                         ('branch (list base branch))
                         ('range
                          (unless (string-match "\\`\\(.+?\\)\\.\\.\\(.+\\)\\'" range)
                            (j-review--fail 'invalid-selection "Use BASE..TIP for an explicit range"))
                          (let ((left (match-string 1 range))
                                (right (match-string 2 range)))
                            (when (or (string-suffix-p "." left) (string-prefix-p "." right))
                              (j-review--fail 'invalid-selection "Use BASE..TIP for an explicit range"))
                            (list left right)))))
               (tip (j-review--resolve root (car (last labels))))
               (bases (pcase kind
                        ('range (list (j-review--resolve root (car labels))))
                        ('branch
                         (let* ((base-id (j-review--resolve root base))
                                (result (j-review--git root "merge-base" "--all" base-id tip)))
                           (when (equal (car result) 1)
                             (j-review--fail 'unrelated-branches "Branches have no common ancestor"))
                           (unless (equal (car result) 0)
                             (j-review--fail 'git-error "Git could not find a merge base"))
                           (split-string (cdr result) "\n" t)))))
               (ids (if commit (list tip)
                      (split-string
                       (apply #'j-review--git-read root "rev-list" "--topo-order" "--reverse"
                              tip "--not" bases)
                       "\n" t))))
    (unless ids
      (j-review--fail 'empty-range "The review range contains no commits"))
    (j-review--make-selection :root root :git-directory git-directory :kind kind
                              :labels labels :bases bases :tip tip :commits (vconcat ids)
                              :details (make-hash-table :test #'equal))))

(defun j-review--parse-files (bytes)
  "Parse NUL-delimited Git diff output BYTES into a vector of changed files."
  (let ((fields (split-string bytes "\0" t))
        files)
    (while fields
      (let* ((header (split-string (pop fields) " " t))
             (old-mode (string-remove-prefix ":" (nth 0 header)))
             (new-mode (nth 1 header))
             (status (aref (nth 4 header) 0))
             (source (j-review--decode-path (pop fields)))
             (destination (if (memq status '(?R ?C))
                              (j-review--decode-path (pop fields)) source)))
        (push (j-review--make-file
               :kind (pcase status
                       (?A 'added) (?D 'deleted) (?R 'renamed) (?C 'copied)
                       (?T 'type-changed) (_ 'modified))
               :old-path (unless (= status ?A) source)
               :new-path (unless (= status ?D) destination)
               :old-mode old-mode :new-mode new-mode
               :old-id (nth 2 header) :new-id (nth 3 header))
              files)))
    (vconcat (nreverse files))))

(defun j-review--commit-at (selection index)
  "Return details for the commit at INDEX in SELECTION, loading on demand."
  (let* ((id (aref (j-review--selection-commits selection) index))
         (cache (j-review--selection-details selection))
         (root (j-review--selection-root selection)))
    (or (gethash id cache)
        (pcase-let* ((`(,parents ,subject)
                      (split-string (j-review--git-read root "show" "-s" "--no-notes"
                                                        "--format=%P%x00%s" id) "\0"))
                     (parent-ids (split-string parents " " t))
                     (parent (car parent-ids))
                     (arguments (if parent (list parent id) (list "--root" id)))
                     (raw (apply #'j-review--git-read root "diff-tree" "--no-commit-id"
                                 "--no-ext-diff" "--no-textconv" "--no-abbrev"
                                 "--raw" "-r" "-M" "-z" arguments)))
          (puthash id (j-review--make-commit
                       :id id :parent parent :merge (not (null (cdr parent-ids)))
                       :subject (decode-coding-string (string-remove-suffix "\n" subject)
                                                      'utf-8-unix)
                       :files (j-review--parse-files raw))
                   cache)))))

(defun j-review--file-at (selection position)
  "Return the changed file at POSITION in SELECTION, or nil for an empty commit."
  (when-let* ((index (j-review--position-file position)))
    (aref (j-review--commit-files
           (j-review--commit-at selection (j-review--position-commit position)))
          index)))

(defun j-review--regular-mode-p (mode)
  "Return non-nil when Git file MODE denotes a regular file."
  (string-prefix-p "100" mode))

(defun j-review--file-bytes (selection file)
  "Return the before and after bytes of FILE in SELECTION.
Represent an absent side with an empty string."
  (let ((root (j-review--selection-root selection)))
    (cons (if (j-review--file-old-path file)
              (j-review--git-read root "cat-file" "blob" (j-review--file-old-id file))
            "")
          (if (j-review--file-new-path file)
              (j-review--git-read root "cat-file" "blob" (j-review--file-new-id file))
            ""))))

(defun j-review--native-hunks (before after)
  "Return the before and after line anchors from `diff' on BEFORE and AFTER."
  (let ((left (make-temp-file "j-review-before-"))
        right
        (coding-system-for-write 'no-conversion))
    (unwind-protect
        (progn
          (setq right (make-temp-file "j-review-after-"))
          (write-region before nil left nil 'silent)
          (write-region after nil right nil 'silent)
          (with-temp-buffer
            (let ((status (call-process "diff" nil t nil left right)))
              (unless (memq status '(0 1))
                (j-review--fail 'diff-error "diff could not compare the historical blobs")))
            (goto-char (point-min))
            (let (hunks)
              (while (re-search-forward
                      "^\\([0-9]+\\)\\(?:,[0-9]+\\)?\\([acd]\\)\\([0-9]+\\)" nil t)
                (let ((left (string-to-number (match-string 1)))
                      (right (string-to-number (match-string 3)))
                      (kind (aref (match-string 2) 0)))
                  (push (cons (+ left (if (= kind ?a) 1 0))
                              (+ right (if (= kind ?d) 1 0)))
                        hunks)))
              (vconcat (nreverse hunks)))))
      (delete-file left)
      (when right (delete-file right)))))

(defun j-review--comparison-for (selection file)
  "Return the comparison kind and hunk count of FILE in SELECTION."
  (or (j-review--file-comparison file)
      (setf (j-review--file-comparison file)
            (cond
             ((or (and (j-review--file-old-path file)
                       (not (j-review--regular-mode-p (j-review--file-old-mode file))))
                  (and (j-review--file-new-path file)
                       (not (j-review--regular-mode-p (j-review--file-new-mode file))))
                  (equal (j-review--file-old-id file) (j-review--file-new-id file)))
              (j-review--make-comparison :kind 'metadata))
             (t
              (pcase-let ((`(,before . ,after) (j-review--file-bytes selection file)))
                (if (or (string-search "\0" before) (string-search "\0" after))
                    (j-review--make-comparison :kind 'binary)
                  (j-review--make-comparison
                   :kind 'text :hunks (j-review--native-hunks before after)))))))))

;;; Move through the review

(defun j-review--edge-of-file (selection commit file &optional last)
  "Return the first review position in FILE of COMMIT in SELECTION.
Use the last hunk when LAST is non-nil."
  (let* ((position (j-review--make-position commit file))
         (entry (j-review--file-at selection position))
         (count (and entry (length (j-review--comparison-hunks
                                    (j-review--comparison-for selection entry))))))
    (when (and count (> count 0))
      (setf (j-review--position-hunk position) (if last (1- count) 0)))
    position))

(defun j-review--edge-of-commit (selection commit &optional last-file last-hunk)
  "Return the first review position in COMMIT in SELECTION.
Choose the last file if LAST-FILE is non-nil and its last hunk if
LAST-HUNK is non-nil."
  (let* ((details (j-review--commit-at selection commit))
         (count (length (j-review--commit-files details))))
    (j-review--edge-of-file selection commit (when (> count 0) (if last-file (1- count) 0))
                            last-hunk)))

(defun j-review--neighbor-file (selection position direction &optional last)
  "Find the file adjacent to POSITION in SELECTION in DIRECTION.
DIRECTION is 1 for forward and -1 for backward.  Land on the last hunk
when LAST is non-nil."
  (let* ((commit (j-review--position-commit position))
         (file (j-review--position-file position))
         (limit (length (j-review--selection-commits selection)))
         (index (+ (or file (if (> direction 0) -1 0)) direction))
         (count (length (j-review--commit-files (j-review--commit-at selection commit)))))
    (if (<= 0 index (1- count))
        (j-review--edge-of-file selection commit index last)
      (cl-loop for next = (+ commit direction) then (+ next direction)
               while (<= 0 next (1- limit))
               for edge = (j-review--edge-of-commit selection next (< direction 0) last)
               when (j-review--position-file edge) return edge))))

(defun j-review--destination (selection position unit direction)
  "Find the review position one UNIT away from POSITION in SELECTION.
UNIT is a commit, file, or hunk.  DIRECTION is 1 for forward or -1 for
backward.  Return nil at the boundary."
  (let ((commit (j-review--position-commit position))
        (file (j-review--position-file position))
        (hunk (j-review--position-hunk position)))
    (pcase unit
      ('commit
       (let ((next (+ commit direction)))
         (when (<= 0 next (1- (length (j-review--selection-commits selection))))
           (j-review--edge-of-commit selection next))))
      ('file (j-review--neighbor-file selection position direction))
      ('hunk
       (let* ((next (and hunk (+ hunk direction)))
              (entry (and next (j-review--file-at selection position))))
         (if (and next (<= 0 next (1- (length (j-review--comparison-hunks
                                               (j-review--comparison-for selection entry))))))
             (j-review--make-position commit file next)
           (j-review--neighbor-file selection position direction (< direction 0))))))))

;;; Show the review

(defvar-keymap j-review-command-map
  :doc "Keymap under `j-review-key-prefix' in review windows."
  "n" #'j-review-next-hunk
  "p" #'j-review-previous-hunk
  "]" #'j-review-next-file
  "[" #'j-review-previous-file
  "}" #'j-review-next-commit
  "{" #'j-review-previous-commit
  "f" #'j-review-context-file
  "c" #'j-review-context-commit
  "r" #'j-review-context-range
  "a" #'j-review-amend
  "h" #'j-review-hide
  "q" #'j-review-end)

(defvar-keymap j-review-mode-map
  :doc "Keymap for read-only j-review buffers."
  :parent special-mode-map)

(defvar-local j-review--source-window nil
  "Review window that displays this visiting buffer.")

(defvar-keymap j-review--source-map
  :doc "Window-scoped review prefix for a visiting source buffer.")

(defun j-review--source-prefix (map)
  "Return MAP only when the selected window is this buffer's review window."
  (when (eq (selected-window) j-review--source-window) map))

(add-to-list 'minor-mode-map-alist (cons 'j-review--source-window j-review--source-map))

(defcustom j-review-key-prefix "C-c r"
  "Key prefix for commands in the review windows."
  :type 'string
  :set (lambda (symbol key)
         (unless (key-valid-p key)
           (user-error "Invalid review key prefix: %s" key))
         (when (boundp symbol)
           (keymap-unset j-review-mode-map (default-value symbol) t)
           (keymap-unset j-review--source-map (default-value symbol) t))
         (keymap-set j-review-mode-map key j-review-command-map)
         (keymap-set j-review--source-map key
                     `(menu-item "" ,j-review-command-map :filter j-review--source-prefix))
         (set-default symbol key)))

(define-derived-mode j-review-mode special-mode "j-review"
  "Major mode for read-only buffers owned by j-review.
Use the review prefix to move, change context, hide, or end the review.")

(define-minor-mode j-review-view-mode
  "Provide the review keys in a historical buffer with a language mode."
  :lighter " j-review"
  :keymap j-review-mode-map)

(defun j-review--set-language-mode (file)
  "Select the major mode for FILE by its name in the current empty buffer.
Mode hooks stay delayed, so tools meant for visiting buffers do not start.
Use `j-review-mode' when no text or programming mode applies."
  (condition-case nil
      (let ((buffer-file-name file)
            (delay-mode-hooks t)
            (enable-local-variables nil))
        (set-auto-mode))
    (error nil))
  (kill-local-variable 'delayed-mode-hooks)
  (if (not (derived-mode-p 'prog-mode 'text-mode 'conf-mode))
      (j-review-mode)
    (j-review-view-mode 1)
    ;; Delaying mode hooks also holds back `global-font-lock-mode'.
    (when global-font-lock-mode
      (font-lock-mode 1))))

(defun j-review--new-buffer (view label root text &optional path)
  "Create a read-only buffer for VIEW named with LABEL.
Set its default directory to ROOT and fill it with TEXT.  When PATH is
non-nil, use the language mode for that file name relative to ROOT."
  (let ((buffer (generate-new-buffer (format "*j-review %s*" label))))
    (push buffer (j-review--view-buffers view))
    (with-current-buffer buffer
      (setq default-directory root)
      (if path
          (j-review--set-language-mode (expand-file-name path root))
        (j-review-mode))
      (let ((inhibit-read-only t))
        (insert text))
      (goto-char (point-min))
      (setq buffer-read-only t)
      (set-buffer-modified-p nil)
      (setq-local buffer-file-coding-system 'utf-8-unix))
    buffer))

(defun j-review--close-comparison (view)
  "Release the comparison and buffers owned by VIEW."
  (let ((control (j-review--view-control view))
        (source (j-review--view-source view)))
    (when (buffer-live-p source)
      (with-current-buffer source
        (kill-local-variable 'j-review--source-window)
        (remove-hook 'after-change-functions #'j-review--notice-live-edit t)))
    (when (buffer-live-p control)
      (j-review--preserve-source-settings
       source
       (lambda ()
         (with-current-buffer control
           ;; Keep both compared buffers and skip Ediff's quit prompt.
           (let ((ediff-grab-mouse nil)
                 (ediff-keep-variants t)
                 (ediff-cleanup-hook nil)
                 (ediff-after-quit-hook-internal nil)
                 (ediff-quit-hook '(ediff-cleanup-mess)))
             (ediff-really-quit nil)))))))
  (dolist (buffer (j-review--view-buffers view))
    (when (buffer-live-p buffer)
      (kill-buffer buffer)))
  (setf (j-review--view-control view) nil
        (j-review--view-buffers view) nil
        (j-review--view-header view) nil
        (j-review--view-left view) nil
        (j-review--view-right view) nil
        (j-review--view-context view) nil
        (j-review--view-window-buffers view) nil
        (j-review--view-source view) nil
        (j-review--view-source-tick view) nil
        (j-review--view-dirty-source view) nil
        (j-review--view-file view) nil))

(defun j-review--preserve-source-settings (source function)
  "Call FUNCTION and retain SOURCE's editing flags and mode line settings."
  (if (not (buffer-live-p source))
      (funcall function)
    (let ((modified (buffer-modified-p source))
          (settings (with-current-buffer source
                      (mapcar (lambda (variable)
                                (list variable (local-variable-p variable) (symbol-value variable)))
                              '(buffer-read-only mode-line-format mode-line-buffer-identification)))))
      (unwind-protect
          (funcall function)
        (when (buffer-live-p source)
          (with-current-buffer source
            (dolist (setting settings)
              (if (nth 1 setting)
                  (set (make-local-variable (car setting)) (nth 2 setting))
                (kill-local-variable (car setting))))
            (set-buffer-modified-p modified)))))))

(defun j-review--show-ediff (view left right)
  "Display the LEFT and RIGHT buffers using Ediff in VIEW."
  (let* ((ediff-window-setup-function #'ediff-setup-windows-plain)
         (ediff-split-window-function #'split-window-horizontally)
         (ediff-select-control-window-on-setup nil)
         (ediff-diff-program "diff")
         (ediff-diff-options "")
         (ediff-actual-diff-options "")
         (ediff-ignore-case nil)
         (ediff-grab-mouse nil)
         (ediff-before-setup-hook nil)
         (ediff-prepare-buffer-hook nil)
         (ediff-startup-hook nil)
         (ediff-after-setup-windows-hook nil)
         (ediff-before-setup-windows-hook
          (list (lambda () (setf (j-review--view-control view) (current-buffer)))))
         (display-buffer-overriding-action
          '(display-buffer-in-direction (direction . bottom) (pop-up-frames . nil)))
         (source (j-review--view-source view))
         (control (j-review--preserve-source-settings source
                                                      (lambda () (ediff-buffers left right)))))
    (setf (j-review--view-control view) control)
    (with-current-buffer control
      (setf (j-review--view-left view) ediff-window-A
            (j-review--view-right view) ediff-window-B
            (j-review--view-context view) ediff-control-window)
      (use-local-map j-review-mode-map))
    (dolist (buffer (delq source (list left right)))
      (with-current-buffer buffer
        (setq buffer-read-only t)))))

(defun j-review--show-static (view left right root)
  "Display the LEFT and RIGHT buffers in VIEW without an Ediff session.
Use ROOT as the default directory of the context buffer."
  (delete-other-windows)
  (let* ((left-window (selected-window))
         (context-window (split-window left-window -5 'below))
         (right-window (split-window left-window nil 'right))
         (context (j-review--new-buffer view "context" root "")))
    (set-window-dedicated-p left-window nil)
    (set-window-buffer left-window left)
    (set-window-buffer right-window right)
    (set-window-buffer context-window context)
    (setf (j-review--view-left view) left-window
          (j-review--view-right view) right-window
          (j-review--view-context view) context-window)))

(defun j-review--label-path (path)
  "Return a display label for PATH, or an absence label for nil."
  (if path
      (replace-regexp-in-string "[[:cntrl:]]" (lambda (character) (format "\\x%02x" (aref character 0)))
                                path t t)
    "(absent)"))

(defun j-review--side-summary (path mode id)
  "Format metadata for PATH with Git MODE and object ID."
  (if path
      (format "%s\n\nMode   %s\nObject %s\n" (j-review--label-path path) mode id)
    "This side has no file.\n"))

(defun j-review--find-source (selection file comparison)
  "Find a visiting buffer for FILE in SELECTION when COMPARISON permits it."
  (when (and file (j-review--file-new-path file)
             (j-review--regular-mode-p (j-review--file-new-mode file))
             (not (eq (j-review--comparison-kind comparison) 'binary)))
    (let* ((root (j-review--selection-root selection))
           (path (expand-file-name (j-review--file-new-path file) root)))
      (when (and (file-regular-p path) (not (file-symlink-p path))
                 (file-in-directory-p path root)
                 (or (eq (j-review--comparison-kind comparison) 'text)
                     (not (string-search "\0" (j-review--git-read root "cat-file" "blob"
                                                                  (j-review--file-new-id file))))))
        (let* ((enable-local-variables :safe)
               (enable-local-eval nil)
               (buffer (or (find-buffer-visiting path) (find-file-noselect path))))
          (with-current-buffer buffer
            (unless (or (verify-visited-file-modtime buffer) (buffer-modified-p buffer))
              (revert-buffer 'ignore-auto 'noconfirm 'preserve-modes)))
          buffer)))))

(defun j-review--source-dirty-p (source selection file)
  "Return non-nil if SOURCE differs from the after side of FILE in SELECTION."
  (and source
       (let ((contents (j-review--git-read (j-review--selection-root selection)
                                          "cat-file" "blob" (j-review--file-new-id file))))
         (with-current-buffer source
           (or (buffer-modified-p)
               (not (equal (encode-coding-string
                            (save-restriction (widen) (buffer-substring-no-properties
                                                       (point-min) (point-max)))
                            buffer-file-coding-system)
                           contents)))))))

(defun j-review--show-file (view selection file comparison source)
  "Build the windows for FILE in VIEW from SELECTION, COMPARISON, and SOURCE."
  (let* ((root (j-review--selection-root selection))
         (kind (and comparison (j-review--comparison-kind comparison)))
         (bytes (when (eq kind 'text) (j-review--file-bytes selection file)))
         (texts (cond
                 (bytes (cons (decode-coding-string (car bytes) 'utf-8-unix)
                              (decode-coding-string (cdr bytes) 'utf-8-unix)))
                 (file (cons (j-review--side-summary (j-review--file-old-path file)
                                                    (j-review--file-old-mode file)
                                                    (j-review--file-old-id file))
                             (j-review--side-summary (j-review--file-new-path file)
                                                    (j-review--file-new-mode file)
                                                    (j-review--file-new-id file))))
                 (t (cons "No changed files in this commit.\n" ""))))
         (left (j-review--new-buffer view "before" root (car texts)
                                     (and bytes (j-review--file-old-path file))))
         (right (or source
                    (j-review--new-buffer view "after" root (cdr texts)
                                          (and bytes (j-review--file-new-path file))))))
    (setf (j-review--view-source view) source
          (j-review--view-source-tick view) (and source (buffer-chars-modified-tick source))
          (j-review--view-dirty-source view) (j-review--source-dirty-p source selection file))
    (if (and comparison (> (length (j-review--comparison-hunks comparison)) 0))
        (j-review--show-ediff view left right)
      (j-review--show-static view left right root))
    (when source
      (with-current-buffer source
        (setq-local j-review--source-window (j-review--view-right view))
        (add-hook 'after-change-functions #'j-review--notice-live-edit nil t)))
    (when bytes
      (cl-mapc (lambda (buffer path)
                 (when (and path (not (eq buffer source)))
                   (with-current-buffer buffer
                     (display-line-numbers-mode 1))))
               (list left right)
               (list (j-review--file-old-path file) (j-review--file-new-path file))))
    (let* ((header (j-review--new-buffer view "header" root ""))
           (window (split-window (window-parent (j-review--view-left view)) -5 'above)))
      (with-current-buffer header
        (setq-local mode-line-format nil)
        (setq-local truncate-lines t))
      (set-window-buffer window header)
      (setf (j-review--view-header view) window))
    (let* ((window (j-review--view-context view))
           (needed (- 7 (window-total-height window))))
      (with-current-buffer (window-buffer window)
        (setq-local mode-line-format nil)
        (setq-local truncate-lines nil))
      (when (> needed 0)
        (let ((growth (window-resizable window needed)))
          (when (> growth 0)
            (window-resize window growth)))))
    (setf (j-review--view-file view) file
          (j-review--view-window-buffers view)
          (list (window-buffer (j-review--view-header view))
                left right (window-buffer (j-review--view-context view))))))

(defun j-review--header (selection position commit file comparison checkout view)
  "Format the review header for POSITION in SELECTION.
Use COMMIT, FILE, COMPARISON, CHECKOUT, and VIEW for status details."
  (let ((id (j-review--commit-id commit))
        (hunk (j-review--position-hunk position)))
    (format "\n   %s   Commit %d/%d%s%s   %s%s\n   %s\n"
            (cond ((and checkout (j-review--checkout-rewrite checkout)) "Rewrite paused")
                  ((and checkout (j-review--checkout-paused checkout)) "Checkout paused")
                  ((j-review--view-dirty-source view) "Detached · Live edits")
                  (checkout "Detached")
                  (t "Historical"))
            (1+ (j-review--position-commit position))
            (length (j-review--selection-commits selection))
            (if (j-review--commit-merge commit) "  Merge" "")
            (if file
                (format "   File %d/%d" (1+ (j-review--position-file position))
                        (length (j-review--commit-files commit)))
              "")
            (cond (hunk (format "Hunk %d/%d" (1+ hunk)
                                (length (j-review--comparison-hunks comparison))))
                  ((eq (and comparison (j-review--comparison-kind comparison)) 'binary)
                   "Binary")
                  (file "No text hunks")
                  (t "No changed files"))
            (if file (format "   %s" (capitalize (symbol-name (j-review--file-kind file)))) "")
            (concat (substring id 0 (min 10 (length id))) "  " (j-review--commit-subject commit)))))

(defun j-review--draw-header (view selection position commit file comparison checkout)
  "Draw the header in VIEW for SELECTION and POSITION.
Use COMMIT, FILE, COMPARISON, and CHECKOUT for status details."
  (with-current-buffer (window-buffer (j-review--view-header view))
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (propertize (j-review--header selection position commit file comparison checkout view)
                          'face 'bold))
      (goto-char (point-min))
      (set-buffer-modified-p nil))))

(defun j-review--notice-live-edit (&rest _)
  "Mark the current source comparison dirty after an edit."
  (when-let* ((window j-review--source-window)
              (entry (and (window-live-p window)
                          (j-review--visible-entry (window-frame window))))
              (checkout (j-review--entry-checkout entry))
              (view (j-review--entry-view entry)))
    (when (and (not (or (j-review--checkout-paused checkout)
                        (j-review--checkout-rewrite checkout)
                        (j-review--view-dirty-source view)))
               (j-review--view-windows-current-p view))
      (let* ((session (j-review--entry-session entry))
             (selection (j-review--session-selection session))
             (position (j-review--session-position session))
             (commit (j-review--commit-at selection (j-review--position-commit position)))
             (file (j-review--view-file view)))
        (setf (j-review--view-dirty-source view) t)
        (j-review--draw-header view selection position commit file
                               (j-review--file-comparison file) checkout)))))

(defun j-review--view-windows-current-p (view)
  "Return non-nil when VIEW's windows still show its buffers."
  (and (j-review--view-window-buffers view)
       (cl-every (lambda (window buffer)
                   (and (window-live-p window) (eq (window-buffer window) buffer)))
                 (list (j-review--view-header view) (j-review--view-left view)
                       (j-review--view-right view) (j-review--view-context view))
                 (j-review--view-window-buffers view))))

(defun j-review--show-hunk (view comparison hunk)
  "Highlight the committed HUNK of COMPARISON in VIEW."
  (let ((control (j-review--view-control view)))
    (with-current-buffer control
      (if (j-review--view-source view)
          (let* ((anchor (aref (j-review--comparison-hunks comparison) hunk))
                 (live-region
                  (cl-loop for index below ediff-number-of-differences
                           for begin = (ediff-get-diff-posn 'A 'beg index)
                           for end = (ediff-get-diff-posn 'A 'end index)
                           when (with-current-buffer ediff-buffer-A
                                  (<= (line-number-at-pos begin) (car anchor)
                                      (line-number-at-pos (max begin (1- end)))))
                           return index)))
            ;; A live edit can remove the committed difference altogether.
            (if live-region
                (ediff-jump-to-difference (1+ live-region))
              (ediff-jump-to-difference 0)
              (cl-mapc (lambda (window line)
                         (with-selected-window window
                           (goto-char (point-min))
                           (forward-line (1- line))
                           (recenter)))
                       (list (j-review--view-left view) (j-review--view-right view))
                       (list (car anchor) (cdr anchor)))))
        (unless (= ediff-number-of-differences (length (j-review--comparison-hunks comparison)))
          (j-review--fail 'diff-error "Ediff and the committed comparison have different hunk counts"))
        (ediff-jump-to-difference (1+ hunk))))))

(defun j-review--update-view (view entry position)
  "Show POSITION of ENTRY in VIEW and highlight the current hunk."
  (let* ((session (j-review--entry-session entry))
         (checkout (j-review--entry-checkout entry))
         (selection (j-review--session-selection session))
         (commit (j-review--commit-at selection (j-review--position-commit position)))
         (file (j-review--file-at selection position))
         (comparison (and file (j-review--comparison-for selection file)))
         (source (when (and checkout
                            (not (or (j-review--checkout-paused checkout)
                                     (j-review--checkout-rewrite checkout)))
                            (equal (j-review--checkout-expected checkout)
                                   (cons nil (j-review--commit-id commit))))
                   (j-review--find-source selection file comparison)))
         (hunk (j-review--position-hunk position)))
    (unless (and (eq file (j-review--view-file view))
                 (eq source (j-review--view-source view))
                 (equal (and source (buffer-chars-modified-tick source))
                        (j-review--view-source-tick view))
                 (j-review--view-windows-current-p view))
      (j-review--close-comparison view)
      (j-review--show-file view selection file comparison source))
    (when hunk
      (j-review--preserve-source-settings source
                                          (lambda () (j-review--show-hunk view comparison hunk))))
    (j-review--draw-header view selection position commit file comparison checkout)
    (cl-mapc
     (lambda (window side path)
       (unless (eq (window-buffer window) source)
         (with-current-buffer (window-buffer window)
           (setq-local header-line-format
                       (string-replace "%" "%%"
                                       (if file (format " %s   %s" side (j-review--label-path path))
                                         side))))))
     (list (j-review--view-left view) (j-review--view-right view))
     '("Before" "After")
     (list (and file (j-review--file-old-path file)) (and file (j-review--file-new-path file))))
    (j-review--show-context view session commit file)
    (select-window (j-review--view-right view))))

(defun j-review--visible-entry (frame)
  "Return the review visible in FRAME, or nil when no review is shown."
  (cl-loop for entry being the hash-values of j-review--entries
           for view = (j-review--entry-view entry)
           when (and view (eq frame (j-review--view-frame view))
                     (j-review--view-configuration view))
           return entry))

(defun j-review--hide-view (entry &optional deleting-frame)
  "Close the view of ENTRY while retaining its review position.
Skip restoring the frame layout when DELETING-FRAME is non-nil."
  (when-let* ((view (j-review--entry-view entry))
              (frame (j-review--view-frame view))
              (configuration (j-review--view-configuration view)))
    (unwind-protect
        (if (frame-live-p frame)
            (with-selected-frame frame (j-review--close-comparison view))
          (j-review--close-comparison view))
      (when (and (frame-live-p frame) (not deleting-frame))
        (set-window-configuration configuration t))
      (setf (j-review--view-configuration view) nil))))

(defun j-review--frame-deleted (frame)
  "Release the review layout owned by FRAME before it closes."
  (when-let* ((entry (j-review--visible-entry frame)))
    (j-review--hide-view entry t)))

(defun j-review--frame-room-p (frame)
  "Return non-nil when FRAME has room for the review layout."
  (and (>= (frame-width frame) 52) (>= (frame-height frame) 18)))

(defun j-review--show (entry frame &optional position)
  "Show review ENTRY in FRAME at POSITION or its saved position."
  (let* ((existing (j-review--entry-view entry))
         (session (j-review--entry-session entry))
         (checkout (j-review--entry-checkout entry))
         (view (or existing (j-review--make-view)))
         (visible (j-review--visible-entry frame)))
    (when (and visible (not (eq visible entry)))
      (j-review--fail 'frame-in-use "This frame already shows another review"))
    (when (and (j-review--view-configuration view)
               (not (eq frame (j-review--view-frame view)))
               (frame-live-p (j-review--view-frame view)))
      (j-review--fail 'review-in-other-frame "This review is visible in another frame"))
    (unless (j-review--frame-room-p frame)
      (j-review--fail 'frame-too-small "The frame is too small for the side-by-side review"))
    (setf (j-review--entry-view entry) view
          (j-review--view-frame view) frame)
    (add-hook 'delete-frame-functions #'j-review--frame-deleted)
    (with-selected-frame frame
      (unless (j-review--view-configuration view)
        (setf (j-review--view-configuration view) (current-window-configuration)))
      (condition-case error-data
          (progn
            (when (and checkout (not (j-review--checkout-rewrite checkout)))
              (condition-case failure
                  (j-review--require-expected-head checkout (j-review--session-selection session))
                (j-review-error (message "%s" (nth 2 failure)))))
            (j-review--update-view view entry (or position (j-review--session-position session))))
        (error
         (j-review--hide-view entry)
         (if (eq (car error-data) 'j-review-error)
             (signal (car error-data) (cdr error-data))
           (j-review--fail 'display-error (error-message-string error-data))))))))

;;; Switch the checkout

(defun j-review--head (root)
  "Return the symbolic branch and commit of HEAD in ROOT as a cons."
  (pcase-let ((`(,status . ,ref) (j-review--git root "symbolic-ref" "--quiet" "HEAD")))
    (unless (memq status '(0 1))
      (j-review--fail 'git-error "Git could not determine how HEAD is attached"))
    (cons (when (= status 0) (string-remove-suffix "\n" ref))
          (j-review--resolve root "HEAD"))))

(defun j-review--head-label (head)
  "Describe HEAD, a cons of branch and object ID, for the user."
  (format "%s at %s" (or (car head) "detached HEAD") (substring (cdr head) 0 10)))

(defun j-review--ongoing-operation (selection)
  "Return the name of any ongoing Git operation in SELECTION's checkout."
  (let ((directory (j-review--selection-git-directory selection)))
    (cl-find-if (lambda (name) (file-exists-p (expand-file-name name directory)))
                '("rebase-merge" "rebase-apply" "sequencer" "MERGE_HEAD"
                  "CHERRY_PICK_HEAD" "REVERT_HEAD" "BISECT_START"))))

(defun j-review--checkout-status (root)
  "Return staged, unstaged, and untracked status/path pairs in ROOT."
  (mapcar (lambda (entry)
            (cons (substring entry 0 2) (j-review--decode-path (substring entry 3))))
          (split-string (j-review--git-read root "status" "--porcelain=v1" "-z"
                                          "--no-renames" "--untracked-files=all"
                                          "--ignore-submodules=none")
                        "\0" t)))

(defun j-review--visiting-buffers (root)
  "Return local buffers visiting files in checkout ROOT."
  (cl-remove-if-not
   (lambda (buffer)
     (let ((path (buffer-file-name buffer)))
       (and path (not (file-remote-p path))
            (or (string-prefix-p root (expand-file-name path))
                (file-in-directory-p path root)))))
   (buffer-list)))

(defun j-review--require-clean-checkout (selection)
  "Require a clean checkout and no ongoing Git operation for SELECTION."
  (when-let* ((operation (j-review--ongoing-operation selection)))
    (j-review--fail 'git-operation (format "A Git operation is in progress (%s)" operation)))
  (let* ((root (j-review--selection-root selection))
         (modified (cl-find-if #'buffer-modified-p (j-review--visiting-buffers root)))
         (changes (unless modified (j-review--checkout-status root))))
    (cond (modified
           (j-review--fail 'dirty-checkout
                           (format "Unsaved source buffer: %s" (buffer-name modified))))
          (changes
           (j-review--fail 'dirty-checkout
                           (format "Checkout has local changes (%s %s)"
                                   (caar changes) (j-review--label-path (cdar changes))))))))

(defun j-review--refresh-visiting-buffers (root)
  "Refresh stale, unmodified visiting buffers for existing files in ROOT."
  (dolist (buffer (j-review--visiting-buffers root))
    (with-current-buffer buffer
      (when (and (file-regular-p buffer-file-name)
                 (not (verify-visited-file-modtime buffer)))
        (unless (buffer-modified-p)
          (revert-buffer 'ignore-auto 'noconfirm 'preserve-modes))))))

(defun j-review--require-expected-head (checkout selection)
  "Require CHECKOUT's expected HEAD in SELECTION and pause on drift."
  (let* ((root (j-review--selection-root selection))
         (expected (j-review--checkout-expected checkout))
         (actual (condition-case nil (j-review--head root)
                   (j-review-error nil))))
    (unless (equal actual expected)
      (setf (j-review--checkout-paused checkout) 'external)
      (j-review--fail 'checkout-moved
                      (format "Expected %s, found %s.  Use j-review-resynchronize or end while keeping the checkout"
                              (j-review--head-label expected)
                              (if actual (j-review--head-label actual) "unavailable HEAD"))))))

(defun j-review--check-review-head (entry)
  "Require the expected checkout for ENTRY, updating visible status on drift."
  (let* ((selection (j-review--session-selection (j-review--entry-session entry)))
         (checkout (j-review--entry-checkout entry))
         (view (j-review--entry-view entry)))
    (condition-case failure
        (j-review--require-expected-head checkout selection)
      (j-review-error
       (when (and view (j-review--view-configuration view))
         (j-review--show entry (j-review--view-frame view)))
       (signal (car failure) (cdr failure))))))

(defun j-review--record-switch (checkout from target actual)
  "Record ACTUAL after switching CHECKOUT from FROM to TARGET."
  (cond ((equal actual target)
         (setf (j-review--checkout-expected checkout) actual
               (j-review--checkout-paused checkout) 'recovery))
        ((not (equal actual from))
         (setf (j-review--checkout-paused checkout) 'external))))

(defun j-review--switch (checkout selection ref commit)
  "Switch CHECKOUT in SELECTION to REF at COMMIT or detach at COMMIT."
  (j-review--require-clean-checkout selection)
  (j-review--require-expected-head checkout selection)
  (let* ((root (j-review--selection-root selection))
         (target (cons ref commit))
         (previous (j-review--checkout-expected checkout)))
    (unless (equal previous target)
      (condition-case failure
          (pcase-let* ((arguments (if ref
                                      (list "--no-guess" "--" (string-remove-prefix "refs/heads/" ref))
                                    (list "--detach" commit)))
                       (`(,status . ,output)
                        (apply #'j-review--git-write root "switch" "--quiet" "--no-overwrite-ignore"
                               "--no-recurse-submodules" arguments))
                       (actual (j-review--head root)))
            (j-review--record-switch checkout previous target actual)
            (unless (and (equal status 0) (equal actual target))
              (j-review--fail 'checkout-failed
                              (if (string-empty-p output) "Git did not reach the requested checkout"
                                output))))
        ((file-error j-review-error quit)
         (let ((inhibit-quit t))
           (j-review--record-switch checkout previous target (ignore-errors (j-review--head root))))
         (signal (car failure) (cdr failure)))))
    (condition-case failure
        (j-review--refresh-visiting-buffers root)
      ((error quit)
       (setf (j-review--checkout-paused checkout) 'recovery)
       (j-review--fail 'buffer-refresh-failed (error-message-string failure))))
    (setf (j-review--checkout-paused checkout) nil)))

(defun j-review--start-checkout (entry selection)
  "Start synchronized review ENTRY of SELECTION and record its original HEAD."
  (j-review--require-clean-checkout selection)
  (let* ((head (j-review--head (j-review--selection-root selection)))
         (checkout (j-review--make-checkout :original head :expected head))
         (target (aref (j-review--selection-commits selection) 0)))
    (setf (j-review--entry-checkout entry) checkout)
    (j-review--switch checkout selection nil target)))

(defun j-review--restore-checkout (checkout selection)
  "Restore the original CHECKOUT in SELECTION."
  (pcase-let* ((`(,ref . ,original) (j-review--checkout-original checkout))
               (root (j-review--selection-root selection))
               (target (if ref (j-review--resolve root ref) original)))
    (j-review--switch checkout selection ref target)))

(defun j-review--discard-changes (entry changes)
  "Discard explicitly selected and confirmed CHANGES in ENTRY."
  (let* ((selection (j-review--session-selection (j-review--entry-session entry)))
         (root (j-review--selection-root selection))
         (choices (mapcar (lambda (change)
                            (cons (format "%s %s" (car change)
                                          (string-replace "," "\\x2c"
                                                          (j-review--label-path
                                                           (string-replace "\\" "\\\\" (cdr change)))))
                                  change))
                          changes))
         (labels (when choices
                   (completing-read-multiple "Discard path(s), separated by commas: " choices nil t)))
         (selected (mapcar (lambda (label) (cdr (assoc label choices))) labels)))
    (unless selected (user-error "No paths selected for discard"))
    (unless (yes-or-no-p (format "Selected paths:\n%s\nDiscard their staged and working changes? "
                                 (mapconcat #'identity labels "\n")))
      (user-error "Discard canceled"))
    (j-review--check-review-head entry)
    (when (j-review--ongoing-operation selection)
      (user-error "Finish the active Git operation before discarding changes"))
    (when (cl-some #'buffer-modified-p (j-review--visiting-buffers root))
      (user-error "Resolve unsaved source buffers before discarding working files"))
    (let ((current (j-review--checkout-status root))
          tracked untracked)
      (dolist (change selected)
        (unless (member change current)
          (user-error "Checkout changed after selecting paths to discard"))
        (let* ((path (cdr change))
               (file (expand-file-name path root)))
          (when (and (file-directory-p file) (not (file-symlink-p file)))
            (user-error "Use Magit to handle directory or submodule %s" (j-review--label-path path)))
          (if (equal (car change) "??")
              (let ((parent (file-name-as-directory (file-truename (file-name-directory file)))))
                (unless (or (equal parent root)
                            (file-in-directory-p parent root))
                  (user-error "Untracked path is outside the checkout: %s" (j-review--label-path path)))
                (push file untracked))
            (when (and (= (aref (car change) 0) ?D)
                       (or (file-exists-p file) (file-symlink-p file))
                       (not (member (cons "??" path) selected)))
              (user-error "Select the untracked replacement as well to restore %s"
                          (j-review--label-path path)))
            (push path tracked))))
      (dolist (file untracked) (delete-file file))
      (when tracked
        (pcase-let ((`(,status . ,output)
                     (apply #'j-review--git-write root "--literal-pathspecs" "restore" "--source=HEAD"
                            "--staged" "--worktree" "--no-recurse-submodules" "--" tracked)))
          (unless (equal status 0)
            (j-review--fail 'discard-failed output))))
      (j-review--refresh-visiting-buffers root))))

(defun j-review--prepare-to-leave (entry)
  "Resolve pending edits before moving or ending synchronized review ENTRY."
  (let* ((checkout (j-review--entry-checkout entry))
         (selection (j-review--session-selection (j-review--entry-session entry)))
         (root (j-review--selection-root selection)))
    (when (j-review--checkout-rewrite checkout)
      (user-error "Finish or abort the replay in Magit before leaving this commit"))
    (j-review--check-review-head entry)
    (when (j-review--ongoing-operation selection)
      (user-error "Finish the active Git operation before leaving this commit"))
    (let ((changes (j-review--checkout-status root))
          (unsaved (cl-some #'buffer-modified-p (j-review--visiting-buffers root))))
      (when (or changes unsaved)
        (pcase (completing-read "Pending edits: " '("Amend" "Discard" "Cancel") nil t nil nil "Cancel")
          ("Amend"
           (j-review--amend entry nil))
          ("Discard"
           (when unsaved (user-error "Resolve unsaved source buffers before discarding working files"))
           (j-review--discard-changes entry changes))
          (_ (user-error "Review movement canceled")))))
    (when (j-review--checkout-rewrite checkout)
      (user-error "Finish or abort the replay in Magit before leaving this commit"))
    (when (j-review--checkout-paused checkout)
      (user-error "Checkout is paused.  Use j-review-resynchronize to continue"))
    (j-review--require-clean-checkout (j-review--session-selection (j-review--entry-session entry)))))

;;; Amend and replay commits

(declare-function magit-status-setup-buffer "ext:magit-status" (&optional directory))

(defvar j-review-after-rewrite-hook nil
  "Hook called with an event after a successful j-review branch update.
The event includes the repository, branch, old and new tips, and mapping.")

(defun j-review--ref-id (root ref)
  "Return the commit ID of exact REF in ROOT, or nil if it is missing."
  (pcase-let ((`(,status . ,output)
               (j-review--git root "show-ref" "--verify" "--hash" ref)))
    (when (equal status 0) (string-remove-suffix "\n" output))))

(defun j-review--require-free-branch (root branch)
  "Require that BRANCH in ROOT is free of checked-out worktrees."
  (when (equal 0 (car (j-review--git root "symbolic-ref" "--quiet" branch)))
    (j-review--fail 'ineligible-branch "Select a direct local branch ref"))
  (let ((fields (split-string
                 (j-review--git-read root "worktree" "list" "--porcelain" "-z")
                 "\0" t)))
    (when (member (concat "branch " branch) fields)
      (j-review--fail 'branch-checked-out
                      (format "%s is checked out in a worktree" branch)))))

(defun j-review--destination-branch (selection explicit)
  "Return the local destination ref for SELECTION, honoring EXPLICIT branch."
  (let* ((root (j-review--selection-root selection))
         (refs (split-string (j-review--git-read root "for-each-ref" "--format=%(refname)"
                                                "refs/heads/")
                             "\n" t))
         (choices (mapcar (lambda (ref) (string-remove-prefix "refs/heads/" ref)) refs))
         (proposed (when (eq (j-review--selection-kind selection) 'branch)
                     (string-remove-prefix "refs/heads/" (cadr (j-review--selection-labels selection)))))
         (name (or explicit
                   (when choices
                     (completing-read "Branch to rewrite: " choices nil t nil nil
                                      (and (member proposed choices) proposed)))))
         (ref (when (and name (not (string-empty-p name)))
                (if (string-prefix-p "refs/heads/" name) name (concat "refs/heads/" name)))))
    (unless (member ref refs)
      (j-review--fail 'ineligible-branch "Select an existing local branch to rewrite"))
    ref))

(defun j-review--linear-successors (selection commit branch tip)
  "Return the linear successors between COMMIT and TIP on BRANCH in SELECTION."
  (let ((root (j-review--selection-root selection))
        (id (j-review--commit-id commit)))
    (j-review--require-free-branch root branch)
    (when (j-review--commit-merge commit)
      (j-review--fail 'ineligible-commit "Amend is unavailable for a merge commit"))
    (let* ((rows (split-string (j-review--git-read root "rev-list" "--first-parent" "--parents"
                                                  "--reverse" (concat id ".." tip))
                               "\n" t))
           (parent id)
           successors)
      (dolist (row rows)
        (pcase (split-string row " " t)
          ((and `(,next ,previous) (guard (equal previous parent)))
           (push next successors)
           (setq parent next))
          (_ (j-review--fail 'ineligible-commit
                             "The commit must be on a linear first-parent path to the branch tip"))))
      (unless (equal parent tip)
        (j-review--fail 'ineligible-commit
                        "The commit is outside the branch's first-parent history"))
      (nreverse successors))))

(defun j-review--require-replay-remainder (root)
  "Reject changes in ROOT that would obstruct replay after staging."
  (when-let* ((change (cl-find-if (lambda (item) (not (= (aref (car item) 1) ?\s)))
                                 (j-review--checkout-status root))))
    (j-review--fail 'replay-dirty
                    (format "Resolve unstaged or untracked changes before replay (%s)"
                            (j-review--label-path (cdr change))))))

(defun j-review--require-no-ignored-collisions (root commits)
  "Reject ignored working paths that could be overwritten by COMMITS in ROOT."
  (let ((ignored (mapcar (lambda (path) (string-remove-suffix "/" path))
                         (split-string
                          (j-review--git-read root "ls-files" "--others" "--ignored"
                                              "--exclude-standard" "--directory" "-z")
                          "\0" t))))
    (when ignored
      ;; Replay starts at the old tip, resets to the amend, then applies successors.
      (let ((previous (car (last commits))))
        (dolist (commit commits)
          (dolist (tracked (split-string (j-review--git-read root "diff-tree" "--no-commit-id"
                                                            "--no-renames" "--name-only" "-r" "-z"
                                                            previous commit)
                                         "\0" t))
            (when-let* ((path (cl-find-if (lambda (item)
                                          (or (equal item tracked)
                                              (string-prefix-p (concat item "/") tracked)
                                              (string-prefix-p (concat tracked "/") item)))
                                        ignored)))
              (j-review--fail 'ignored-collision
                              (format "Replay could overwrite ignored path %s"
                                      (j-review--label-path (j-review--decode-path path))))))
          (setq previous commit))))))

(defun j-review--set-ref (root ref id expected)
  "In ROOT set REF to ID when its old value matches EXPECTED."
  (pcase-let ((`(,status . ,output)
               (j-review--git-write root "update-ref" "--no-deref" ref id expected)))
    (unless (equal status 0)
      (j-review--fail 'ref-update-failed (format "Could not update %s: %s" ref output)))))

(defun j-review--delete-rewrite-refs (root prefix)
  "Clean up the private refs below PREFIX in ROOT."
  (dolist (row (split-string (j-review--git-read root "for-each-ref"
                                                "--format=%(refname) %(objectname)" (concat prefix "/"))
                             "\n" t))
    (pcase-let* ((`(,ref ,id) (split-string row " " t))
                 (`(,status . ,output) (j-review--git-write root "update-ref" "-d" ref id)))
      (unless (equal status 0)
        (message "Could not clean up %s: %s" ref output)))))

(defun j-review--run-replay (root rewrite)
  "Replay REWRITE's fixed sequence in ROOT and return Git's status and output."
  (let ((plan (make-temp-file "j-review-replay-"))
        (prefix (j-review--rewrite-refs rewrite))
        (process-environment (copy-sequence process-environment)))
    (unwind-protect
        (progn
          (with-temp-file plan
            (dolist (id (j-review--rewrite-successors rewrite))
              (insert (format "pick %s\nexec git update-ref %s/map/%s HEAD\n" id prefix id)))
            (insert (format "exec git update-ref %s/candidate HEAD\n" prefix)))
          (setenv "GIT_SEQUENCE_EDITOR" (concat "cp " (shell-quote-argument plan)))
          (setenv "GIT_EDITOR" "true")
          (j-review--git-write root "rebase" "--interactive" "--keep-empty" "--empty=keep"
                              "--reapply-cherry-picks" "--no-update-refs" "--no-rebase-merges"
                              "--no-autosquash" "--no-autostash" "--no-reschedule-failed-exec"
                              "--onto" (j-review--rewrite-amended rewrite)
                              (j-review--rewrite-old-commit rewrite)))
      (delete-file plan))))

(defun j-review--verified-mapping (root rewrite candidate)
  "Verify CANDIDATE in ROOT and return REWRITE's full old-to-new mapping."
  (let* ((amended (j-review--rewrite-amended rewrite))
         (previous amended)
         (mapping (list (cons (j-review--rewrite-old-commit rewrite) amended)))
         (prefix (j-review--rewrite-refs rewrite)))
    (unless (and candidate (equal (j-review--head root) (cons nil candidate)))
      (j-review--fail 'unverified-replay "Replay did not finish at its recorded candidate"))
    (dolist (old (j-review--rewrite-successors rewrite))
      (let ((new (j-review--ref-id root (concat prefix "/map/" old))))
        (unless (and new
                     (not (equal new previous))
                     (equal (split-string (j-review--git-read root "show" "-s" "--no-notes"
                                                              "--format=%P" new) "[ \n]+" t)
                            (list previous)))
          (j-review--fail 'unverified-replay "A successor was skipped or the replay sequence changed"))
        (push (cons old new) mapping)
        (setq previous new)))
    (unless (equal previous candidate)
      (j-review--fail 'unverified-replay "Replay tip differs from the verified successor chain"))
    (nreverse mapping)))

(defun j-review--remap-selection (selection mapping)
  "Return a copy of SELECTION updated using the old-to-new MAPPING."
  (let ((updated (copy-j-review--selection selection))
        (cache (copy-hash-table (j-review--selection-details selection))))
    (dolist (pair mapping) (remhash (car pair) cache))
    (setf (j-review--selection-tip updated)
          (alist-get (j-review--selection-tip selection) mapping (j-review--selection-tip selection)
                     nil #'equal)
          (j-review--selection-bases updated)
          (mapcar (lambda (id) (alist-get id mapping id nil #'equal)) (j-review--selection-bases selection))
          (j-review--selection-commits updated)
          (vconcat (mapcar (lambda (id) (alist-get id mapping id nil #'equal))
                           (j-review--selection-commits selection)))
          (j-review--selection-details updated) cache)
    updated))

(defun j-review--reanchor (previous updated position)
  "Find POSITION from PREVIOUS in UPDATED.  Return (POSITION . FALLBACK)."
  (let* ((index (j-review--position-commit position))
         (old-file (j-review--file-at previous position))
         (old-hunk (j-review--position-hunk position))
         (files (j-review--commit-files (j-review--commit-at updated index))))
    (if (zerop (length files))
        (cons (j-review--make-position index) (and old-file t))
      (let* ((old-path (and old-file (j-review--file-old-path old-file)))
             (new-path (and old-file (j-review--file-new-path old-file)))
             (matched (or (and new-path (cl-position new-path files :test #'equal
                                                     :key #'j-review--file-new-path))
                          (and old-path (cl-position old-path files :test #'equal
                                                     :key #'j-review--file-old-path))))
             (file-index (or matched (min (or (j-review--position-file position) 0)
                                                 (1- (length files)))))
             (next (j-review--edge-of-file updated index file-index))
             (anchor (when (and matched old-hunk)
                       (aref (j-review--comparison-hunks
                              (j-review--comparison-for previous old-file)) old-hunk)))
             (hunks (and anchor
                         (j-review--comparison-hunks
                          (j-review--comparison-for updated (aref files file-index))))))
        (when (> (length hunks) 0)
          (let ((best-distance most-positive-fixnum))
            (cl-loop for candidate across hunks for hunk from 0
                     for distance = (+ (abs (- (car candidate) (car anchor)))
                                       (abs (- (cdr candidate) (cdr anchor))))
                     when (< distance best-distance)
                     do (setq best-distance distance)
                     and do (setf (j-review--position-hunk next) hunk))))
        (cons next
              (or (not matched)
                  (and anchor (or (null hunks) (zerop (length hunks))
                                  (not (equal anchor (aref hunks (j-review--position-hunk next))))))))))))

(defun j-review--notify-rewrite (root rewrite candidate mapping)
  "Notify rewrite hooks about MAPPING and CANDIDATE from REWRITE in ROOT."
  (let ((event (list :repository-root root :branch (j-review--rewrite-branch rewrite)
                     :old-tip (j-review--rewrite-old-tip rewrite) :new-tip candidate
                     :mapping (mapcar (lambda (pair)
                                         (cons (copy-sequence (car pair)) (copy-sequence (cdr pair))))
                                       mapping))))
    (run-hook-wrapped 'j-review-after-rewrite-hook
                      (lambda (function)
                        (condition-case failure
                            (funcall function (copy-tree event))
                          (error (message "j-review rewrite hook failed: %s" (error-message-string failure))))
                        nil))))

(defun j-review--return-to-rewrite-view (entry rewrite)
  "Restore ENTRY's layout on the frame recorded by REWRITE when possible."
  (let ((frame (j-review--rewrite-frame rewrite)))
    (when (and (frame-live-p frame)
               (memq (j-review--visible-entry frame) (list nil entry)))
      (j-review--show entry frame))))

(defun j-review--publish-rewrite (entry rewrite candidate)
  "Publish REWRITE at CANDIDATE and update review ENTRY once."
  (let* ((session (j-review--entry-session entry))
         (previous (j-review--session-selection session))
         (checkout (j-review--entry-checkout entry))
         (root (j-review--selection-root previous))
         (branch (j-review--rewrite-branch rewrite))
         (prefix (j-review--rewrite-refs rewrite))
         (mapping (j-review--verified-mapping root rewrite candidate))
         (updated (j-review--remap-selection previous mapping))
         (anchor (j-review--reanchor previous updated (j-review--session-position session)))
         (amended (j-review--rewrite-amended rewrite))
         (original (j-review--checkout-original checkout)))
    (j-review--require-free-branch root branch)
    (unless (equal (j-review--head root) (cons nil candidate))
      (j-review--fail 'checkout-moved "HEAD moved before replay publication"))
    (j-review--set-ref root branch candidate (j-review--rewrite-old-tip rewrite))
    (setf (j-review--session-selection session) updated
          (j-review--session-position session) (car anchor)
          (j-review--checkout-rewrite checkout) nil
          (j-review--checkout-expected checkout) (cons nil candidate)
          (j-review--checkout-paused checkout) 'recovery)
    (when (not (car original))
      (setf (j-review--checkout-original checkout)
            (cons nil (alist-get (cdr original) mapping (cdr original) nil #'equal))))
    (j-review--notify-rewrite root rewrite candidate mapping)
    (condition-case failure
        (progn
          (if (equal amended candidate)
              (progn
                (j-review--require-expected-head checkout updated)
                (setf (j-review--checkout-paused checkout) nil))
            (j-review--switch checkout updated nil amended))
          (j-review--return-to-rewrite-view entry rewrite)
          (j-review--delete-rewrite-refs root prefix)
          (if (cdr anchor)
              (message "Updated %s and selected the closest remaining review position" branch)
            (message "Updated %s" branch)))
      (error
       (setf (j-review--checkout-paused checkout) 'recovery)
       (message "%s was updated.  Review restoration needs attention: %s.  Recovery refs: %s/"
                branch (error-message-string failure) prefix)))))

(defun j-review--finish-replay (entry)
  "Reconcile ENTRY after Magit or Git finishes the replay."
  (let* ((session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (checkout (j-review--entry-checkout entry))
         (rewrite (and checkout (j-review--checkout-rewrite checkout)))
         (root (j-review--selection-root selection)))
    (when (and rewrite (eq (j-review--rewrite-phase rewrite) 'replaying)
               (not (j-review--ongoing-operation selection)))
      (setf (j-review--rewrite-phase rewrite) 'finishing)
      (let ((prefix (j-review--rewrite-refs rewrite))
            recorded head)
        (condition-case failure
            (progn
              (setq recorded (j-review--ref-id root (concat prefix "/candidate"))
                    head (j-review--head root))
              (if (and (not recorded) (equal head (cons nil (j-review--rewrite-old-tip rewrite))))
                  (progn
                    (setf (j-review--checkout-rewrite checkout) nil
                          (j-review--checkout-expected checkout) head
                          (j-review--checkout-paused checkout) 'recovery)
                    (j-review--switch checkout selection nil (j-review--rewrite-old-commit rewrite))
                    (j-review--return-to-rewrite-view entry rewrite)
                    (message "Replay aborted.  Recovery refs: %s/" prefix))
                (j-review--publish-rewrite entry rewrite recorded)))
          (error
           (when (eq (j-review--checkout-rewrite checkout) rewrite)
             (setf (j-review--checkout-rewrite checkout) nil
                   (j-review--checkout-paused checkout) 'recovery)
             (when (and recorded (equal head (cons nil recorded)))
               (setf (j-review--checkout-expected checkout) head)))
           (message "Review paused: %s.  Recovery refs: %s/" (error-message-string failure) prefix)))))))

(defun j-review--after-magit-refresh ()
  "Schedule a review update after Magit finishes a paused replay."
  (maphash (lambda (_ entry)
             (when-let* ((checkout (j-review--entry-checkout entry))
                         (rewrite (j-review--checkout-rewrite checkout)))
               (when (eq (j-review--rewrite-phase rewrite) 'replaying)
                 (run-at-time 0 nil #'j-review--finish-replay entry))))
           j-review--entries))

(defun j-review--amend (entry branch)
  "Amend the current commit in ENTRY and rewrite local BRANCH."
  (let* ((checkout (or (j-review--entry-checkout entry)
                       (user-error "Amend requires a synchronized review")))
         (session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (root (j-review--selection-root selection))
         (commit (j-review--commit-at selection
                                      (j-review--position-commit (j-review--session-position session))))
         (id (j-review--commit-id commit))
         (view (j-review--entry-view entry)))
    (when (or (j-review--checkout-rewrite checkout) (j-review--ongoing-operation selection))
      (user-error "Finish or abort the active Git operation first"))
    (j-review--check-review-head entry)
    (unless (and (not (j-review--checkout-paused checkout))
                 (equal (j-review--checkout-expected checkout) (cons nil id)))
      (user-error "Resynchronize the checkout before amending"))
    (when (cl-some #'buffer-modified-p (j-review--visiting-buffers root))
      (user-error "Save or resolve unsaved source buffers before amending"))
    (unless (and (require 'magit nil t) (require 'git-rebase nil t))
      (user-error "Install Magit to stage edits and resolve replay conflicts"))
    (let* ((ref (j-review--destination-branch selection branch))
           (tip (or (j-review--ref-id root ref) (user-error "The selected branch disappeared")))
           (successors (j-review--linear-successors selection commit ref tip))
           (staged (j-review--git-read root "diff" "--cached" "--raw" "--no-abbrev" "-z" id))
           (prefix (make-temp-name "refs/j-review/rewrite-"))
           (zero (make-string (length id) ?0))
           (rewrite (j-review--make-rewrite
                     :branch ref :old-tip tip :old-commit id :successors successors
                     :refs prefix :frame (or (and view (j-review--view-frame view)) (selected-frame)))))
      (when (string-empty-p staged)
        (magit-status-setup-buffer root)
        (user-error "Stage the intended edits in Magit, then run j-review-amend again"))
      (when successors
        (j-review--require-replay-remainder root)
        (j-review--require-no-ignored-collisions root (cons id successors)))
      (unless (yes-or-no-p (format "Amend %s and replay %d successor(s) through %s at %s? "
                                   (substring id 0 10) (length successors) ref (substring tip 0 10)))
        (user-error "Amend canceled"))
      (j-review--check-review-head entry)
      (j-review--require-free-branch root ref)
      (unless (and (equal tip (j-review--ref-id root ref))
                   (equal staged (j-review--git-read root "diff" "--cached" "--raw" "--no-abbrev" "-z" id))
                   (not (j-review--ongoing-operation selection))
                   (not (cl-some #'buffer-modified-p (j-review--visiting-buffers root))))
        (user-error "Review state or staged changes changed during confirmation"))
      (when successors (j-review--require-replay-remainder root))
      (j-review--set-ref root (concat prefix "/original") tip zero)
      (setf (j-review--checkout-rewrite checkout) rewrite)
      (condition-case failure
          (pcase-let* ((`(,status . ,output)
                        (j-review--git-write root "commit" "--amend" "--no-edit" "--allow-empty"))
                       (head (j-review--head root)))
            (unless (and (equal status 0) (null (car head)))
              (j-review--fail 'amend-failed (if (string-empty-p output) "Git did not amend detached HEAD" output)))
            (setf (j-review--rewrite-amended rewrite) (cdr head)
                  (j-review--checkout-expected checkout) head)
            (j-review--set-ref root (concat prefix "/amended") (cdr head) zero)
            (if successors
                (progn
                  (j-review--require-no-ignored-collisions root (cons (cdr head) successors))
                  (j-review--switch checkout selection nil tip)
                  (setf (j-review--rewrite-phase rewrite) 'replaying)
                  (add-hook 'magit-post-refresh-hook #'j-review--after-magit-refresh)
                  (pcase-let ((`(,replay-status . ,replay-output) (j-review--run-replay root rewrite)))
                    (cond ((j-review--ongoing-operation selection)
                           (j-review--hide-view entry)
                           (j-review--refresh-visiting-buffers root)
                           (magit-status-setup-buffer root)
                           (message "Replay paused.  Resolve or abort in Magit.  Recovery refs: %s/" prefix))
                          ((equal replay-status 0) (j-review--finish-replay entry))
                          (t (j-review--fail 'replay-failed replay-output)))))
              (j-review--publish-rewrite entry rewrite (cdr head))))
        ((error quit)
         (unless (j-review--ongoing-operation selection)
           (when (eq (j-review--checkout-rewrite checkout) rewrite)
             (setf (j-review--checkout-rewrite checkout) nil
                   (j-review--checkout-paused checkout) 'recovery)))
         (j-review--fail 'rewrite-paused
                         (format "%s.  Recovery refs: %s/" (error-message-string failure) prefix)))))))

;;; Get review context

(defun j-review-register-context-provider (id heading scopes function)
  "Register a provider with symbol ID, display HEADING, SCOPES, and FUNCTION.
SCOPES contains any of `file', `commit', and `range'.  FUNCTION takes
one request plist and returns a string or nil.  Registering the same
ID again replaces that provider in place."
  (unless (and id (symbolp id) (stringp heading) (not (string-empty-p heading))
               (consp scopes) (proper-list-p scopes)
               (cl-every (lambda (scope) (memq scope '(file commit range))) scopes)
               (functionp function))
    (user-error "Specify a provider ID, heading, supported scopes, and function"))
  (let* ((provider (list (substring-no-properties heading) (copy-sequence scopes) function))
         (existing (assq id j-review--context-providers)))
    (if existing
        (setcdr existing provider)
      (setq j-review--context-providers
            (append j-review--context-providers (list (cons id provider))))))
  (cl-incf j-review--context-generation)
  id)

(defun j-review-unregister-context-provider (id)
  "Remove the context provider with identifier ID."
  (when (assq id j-review--context-providers)
    (setq j-review--context-providers (assq-delete-all id j-review--context-providers))
    (cl-incf j-review--context-generation)))

(defun j-review--context-request (selection scope commit file)
  "Build a context request for SELECTION at SCOPE, COMMIT, and FILE."
  (append
   (list :repository-root (j-review--selection-root selection)
         :scope scope
         :selection-kind (j-review--selection-kind selection)
         :selection-labels (j-review--selection-labels selection)
         :base-ids (j-review--selection-bases selection)
         :tip-id (j-review--selection-tip selection)
         :commit-ids (append (j-review--selection-commits selection) nil))
   (when (memq scope '(file commit))
     (list :commit-id (j-review--commit-id commit)
           :parent-id (j-review--commit-parent commit)))
   (when (eq scope 'file)
     (list :old-path (j-review--file-old-path file)
           :new-path (j-review--file-new-path file)
           :change-kind (j-review--file-kind file)))))

(defun j-review--copy-context-value (value)
  "Copy mutable parts of VALUE before passing it to a context provider."
  (cond ((stringp value) (copy-sequence value))
        ((consp value) (mapcar #'j-review--copy-context-value value))
        (t value)))

(defun j-review--collect-context (request)
  "Return provider headings and results for REQUEST in registration order."
  (cl-loop for (_id heading scopes function) in j-review--context-providers
           when (memq (plist-get request :scope) scopes)
           append
           (condition-case failure
               (let ((text (funcall function (j-review--copy-context-value request))))
                 (cond ((or (null text) (equal text "")) nil)
                       ((stringp text) (list (cons heading (substring-no-properties text))))
                       (t (list (cons heading "Provider must return text or nil.")))))
             (error (list (cons heading (format "Provider error: %s" (error-message-string failure))))))))

(defun j-review--show-context (view session commit file)
  "Render context for SESSION in VIEW at COMMIT and FILE."
  (let* ((selection (j-review--session-selection session))
         (scope (j-review--session-context-scope session))
         (key (list j-review--context-generation selection scope
                    (pcase scope ('commit commit) ('file file))))
         (changed (not (equal key (j-review--view-context-key view))))
         (window (j-review--view-context view)))
    (when changed
      (setf (j-review--view-context-results view)
            (when (and j-review--context-providers (or file (not (eq scope 'file))))
              (j-review--collect-context (j-review--context-request selection scope commit file)))
            (j-review--view-context-key view) key))
    (with-current-buffer (window-buffer window)
      (when (or changed (not (equal key j-review--shown-context)))
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (propertize (format "  %s context\n\n" (capitalize (symbol-name scope)))
                              'face 'bold))
          (if-let* ((results (j-review--view-context-results view)))
              (dolist (result results)
                (insert (propertize (car result) 'face 'bold) "\n" (string-trim-right (cdr result)) "\n\n"))
            (insert "No review context."))
          (goto-char (point-min))
          (set-window-start window (point-min))
          (set-buffer-modified-p nil)
          (setq j-review--shown-context key))))))

(defcustom j-review-notes-ref "refs/notes/j-review"
  "Git notes ref read by `j-review-notes-mode'."
  :type 'string)

(defun j-review--notes-sections (text)
  "Split note TEXT into its summary and its file sections.
Return (SUMMARY . SECTIONS), where SECTIONS is an alist from path to
text.  A line of the form \"## File: PATH\" starts a file section."
  (let ((parts (split-string text "^## File:[ \t]*" nil)))
    (cons (string-trim (car parts))
          (mapcar (lambda (part)
                    (let ((newline (or (string-search "\n" part) (length part))))
                      (cons (string-trim (substring part 0 newline))
                            (string-trim (substring part newline)))))
                  (cdr parts)))))

(defun j-review--note (root commit)
  "Return the note text for COMMIT in ROOT from `j-review-notes-ref', or nil."
  (pcase-let ((`(,status . ,output)
               (j-review--git root "notes" (concat "--ref=" j-review-notes-ref) "show" commit)))
    (when (equal status 0)
      (decode-coding-string output 'utf-8-unix))))

(defun j-review--note-summary (sections)
  "Return the summary of note SECTIONS, or list the noted files instead."
  (cond ((not (string-empty-p (car sections))) (car sections))
        ((cdr sections)
         (concat "File notes: " (mapconcat #'j-review--label-path (mapcar #'car (cdr sections)) ", ")))))

(defun j-review--notes-context (request)
  "Return review notes for context REQUEST from `j-review-notes-ref'."
  (let ((root (plist-get request :repository-root)))
    (pcase (plist-get request :scope)
      ('range
       (let ((lines (mapconcat
                     (lambda (id)
                       (when-let* ((text (j-review--note root id))
                                   (summary (j-review--note-summary (j-review--notes-sections text))))
                         (format "%s\n%s\n\n" (substring id 0 (min 10 (length id))) summary)))
                     (plist-get request :commit-ids) "")))
         (unless (string-empty-p lines) lines)))
      (scope
       (when-let* ((text (j-review--note root (plist-get request :commit-id))))
         (let ((sections (j-review--notes-sections text)))
           (if (eq scope 'commit)
               (j-review--note-summary sections)
             (cdr (or (assoc (plist-get request :new-path) (cdr sections))
                      (assoc (plist-get request :old-path) (cdr sections)))))))))))

;;;###autoload
(define-minor-mode j-review-notes-mode
  "Show Git notes from `j-review-notes-ref' as review context.
A note on a commit starts with a summary for commit and range context.
Each later \"## File: PATH\" section is the file context for PATH."
  :global t
  :group 'j-review
  (if j-review-notes-mode
      (j-review-register-context-provider 'j-review-notes "Review notes" '(file commit range)
                                          #'j-review--notes-context)
    (j-review-unregister-context-provider 'j-review-notes)))

;;; Commands

(defun j-review--same-request-p (selection commit range branch base)
  "Match COMMIT, RANGE, or BRANCH with BASE to the frozen SELECTION inputs."
  (let ((labels (j-review--selection-labels selection)))
    (pcase (j-review--selection-kind selection)
      ('commit (and (not (or range branch base)) (equal (list commit) labels)))
      ('range (and (not (or commit branch base)) (equal range (string-join labels ".."))))
      ('branch (and (not (or commit range)) (equal (list base branch) labels))))))

(cl-defun j-review-open (&key repository commit range branch base
                             (checkout (if j-review-synchronize-checkout 'synchronized 'historical))
                             frame)
  "Open a review in FRAME for REPOSITORY and return a status plist.
Supply COMMIT, RANGE, or BRANCH with BASE.  RANGE uses BASE..TIP syntax.
CHECKOUT is `synchronized' or `historical'.  Its default is controlled
by `j-review-synchronize-checkout'.  FRAME defaults to the selected frame.
The result status is `opened', `resumed', or `blocked'.  A blocker includes
`:reason' and `:message'.  This entry point never prompts."
  (condition-case error-data
      (progn
        (unless (memq checkout '(historical synchronized))
          (j-review--fail 'invalid-checkout "Checkout mode must be historical or synchronized"))
        (let* ((target (or frame (selected-frame)))
               (worktree (j-review--repository repository))
               (key (cdr worktree))
               (existing (gethash key j-review--entries))
               (selection (if existing
                              (j-review--session-selection (j-review--entry-session existing))
                            (j-review--selection-for repository commit range branch base worktree)))
               (entry (or existing (j-review--make-entry
                                    :session (j-review--make-session
                                              :selection selection
                                              :position (j-review--edge-of-commit selection 0))))))
          (unless (frame-live-p target)
            (j-review--fail 'invalid-frame "Select a live Emacs frame"))
          (when (and existing
                     (or (not (j-review--same-request-p selection commit range branch base))
                         (not (eq (eq checkout 'synchronized)
                                  (not (null (j-review--entry-checkout existing)))))))
            (j-review--fail 'active-review "This checkout already has a different active review"))
          (when (and (j-review--visible-entry target)
                     (not (eq entry (j-review--visible-entry target))))
            (j-review--fail 'frame-in-use "This frame already shows another review"))
          (when (and (not existing) (eq checkout 'synchronized))
            (unless (j-review--frame-room-p target)
              (j-review--fail 'frame-too-small "The frame is too small for the side-by-side review"))
            (condition-case failure
                (j-review--start-checkout entry selection)
              ((j-review-error file-error quit)
               (when (and (j-review--entry-checkout entry)
                          (j-review--checkout-paused (j-review--entry-checkout entry)))
                 (puthash key entry j-review--entries))
               (signal (car failure) (cdr failure)))))
          (puthash key entry j-review--entries)
          (j-review--show entry target)
          (list :status (if existing 'resumed 'opened)
                :repository (j-review--selection-root selection)
                :commit-count (length (j-review--selection-commits selection)))))
    (j-review-error (list :status 'blocked :reason (nth 1 error-data) :message (nth 2 error-data)))
    (file-missing (list :status 'blocked :reason 'missing-program
                        :message (error-message-string error-data)))))

(defun j-review--choose-entry ()
  "Choose the active review, prompting when several are possible."
  (or (j-review--visible-entry (selected-frame))
      (let (entries preferred)
        (maphash (lambda (_ entry)
                   (let* ((view (j-review--entry-view entry))
                          (root (j-review--selection-root
                                 (j-review--session-selection (j-review--entry-session entry)))))
                     (when (and view (eq (selected-frame) (j-review--view-frame view)))
                       (push entry preferred))
                     (push (cons root entry) entries)))
                 j-review--entries)
        (cond
         ((null entries) (user-error "No active review"))
         ((= (length entries) 1) (cdar entries))
         ((= (length preferred) 1) (car preferred))
         (t (cdr (assoc (completing-read "Review checkout: " entries nil t) entries)))))))

(defun j-review--command-open (arguments)
  "Open an interactive review with ARGUMENTS for `j-review-open'."
  (let ((result (apply #'j-review-open arguments)))
    (when (eq (plist-get result :status) 'blocked)
      (pcase (plist-get result :reason)
        ('dirty-checkout
         (if (y-or-n-p (format "%s.  Open a historical review? " (plist-get result :message)))
             (setq result (j-review--command-open (plist-put arguments :checkout 'historical)))
           (message "Review canceled")))
        ('active-review
         (when (y-or-n-p "A different review is active for this checkout.  Resume it? ")
           (let* ((key (cdr (j-review--repository (plist-get arguments :repository))))
                  (entry (gethash key j-review--entries)))
             (j-review--resume-entry entry))))
        (_ (user-error "%s" (plist-get result :message)))))
    result))

(defun j-review--read-repository ()
  "Read a Git checkout directory from the minibuffer."
  (read-directory-name "Git checkout: " default-directory nil t))

(defun j-review-commit (repository commit)
  "Review COMMIT from REPOSITORY."
  (interactive (list (j-review--read-repository) (read-string "Commit: " nil nil "HEAD")))
  (j-review--command-open (list :repository repository :commit commit)))

(defun j-review-range (repository range)
  "Review RANGE from REPOSITORY."
  (interactive (list (j-review--read-repository) (read-string "Range (BASE..TIP): ")))
  (j-review--command-open (list :repository repository :range range)))

(defun j-review-branch (repository branch base)
  "Review BRANCH against BASE from REPOSITORY."
  (interactive (list (j-review--read-repository)
                     (read-string "Branch: " nil nil "HEAD")
                     (read-string "Base branch: " nil nil "main")))
  (j-review--command-open (list :repository repository :branch branch :base base)))

(defun j-review ()
  "Choose a review command."
  (interactive)
  (let ((commands '(("Commit" . j-review-commit) ("Range" . j-review-range)
                    ("Branch" . j-review-branch) ("Resume" . j-review-resume))))
    (call-interactively (cdr (assoc (completing-read "Review: " commands nil t) commands)))))

(defun j-review--resume-entry (entry)
  "Show ENTRY in its visible frame or the selected frame."
  (j-review--finish-replay entry)
  (let* ((view (j-review--entry-view entry))
         (owner (and view (j-review--view-frame view)))
         (frame (if (and (frame-live-p owner) (eq entry (j-review--visible-entry owner)))
                    owner (selected-frame))))
    (j-review--show entry frame)
    (when (and (not (eq frame (selected-frame))) (display-graphic-p frame))
      (select-frame-set-input-focus frame))))

(defun j-review-resume ()
  "Resume an active review at its saved position."
  (interactive)
  (j-review--resume-entry (j-review--choose-entry)))

(defun j-review-amend (&optional branch)
  "Amend the reviewed commit with staged edits on a local BRANCH."
  (interactive)
  (j-review--amend (j-review--choose-entry) branch))

(defun j-review-hide ()
  "Hide the review and restore the previous window configuration."
  (interactive)
  (j-review--hide-view (or (j-review--visible-entry (selected-frame))
                           (user-error "This frame is not showing a review"))))

(defun j-review-end (&optional keep-checkout)
  "End the current review and release the resources it owns.
With KEEP-CHECKOUT or a prefix argument leave the current checkout in place."
  (interactive "P")
  (let* ((entry (j-review--choose-entry))
         (session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (checkout (j-review--entry-checkout entry)))
    (when (and checkout (j-review--checkout-rewrite checkout))
      (user-error "Finish or abort the replay in Magit before ending the review"))
    (when (and checkout (not keep-checkout))
      (condition-case failure
          (progn
            (j-review--prepare-to-leave entry)
            (setq selection (j-review--session-selection session))
            (j-review--restore-checkout checkout selection))
        (j-review-error
         (unless (and (eq (nth 1 failure) 'checkout-moved)
                      (called-interactively-p 'interactive)
                      (y-or-n-p "HEAD changed outside j-review.  End and keep the current checkout? "))
           (signal (car failure) (cdr failure))))))
    (j-review--hide-view entry)
    (remhash (j-review--selection-git-directory selection) j-review--entries)))

(defun j-review-resynchronize ()
  "Return the checkout to the saved review commit when it is safe."
  (interactive)
  (let* ((entry (j-review--choose-entry))
         (session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (position (j-review--session-position session))
         (checkout (or (j-review--entry-checkout entry)
                       (user-error "This is a historical review")))
         (actual (j-review--head (j-review--selection-root selection)))
         (target (aref (j-review--selection-commits selection) (j-review--position-commit position))))
    (when (j-review--checkout-rewrite checkout)
      (user-error "Finish or abort the replay in Magit before resynchronizing"))
    (j-review--require-clean-checkout selection)
    (when (y-or-n-p (format "Switch from %s to reviewed commit %s? "
                           (j-review--head-label actual) (substring target 0 10)))
      (setf (j-review--checkout-expected checkout) actual)
      (j-review--switch checkout selection nil target)
      (j-review--resume-entry entry))))

(defun j-review--set-context-scope (scope &optional refresh)
  "Select context SCOPE in the current review or REFRESH the current scope."
  (let* ((entry (or (j-review--visible-entry (selected-frame))
                    (user-error "Resume the review before changing context")))
         (session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (position (j-review--session-position session))
         (view (j-review--entry-view entry)))
    (if refresh
        (setf (j-review--view-context-key view) nil)
      (setf (j-review--session-context-scope session) scope))
    (if (j-review--view-windows-current-p view)
        (j-review--show-context view session
                                (j-review--commit-at selection (j-review--position-commit position))
                                (j-review--file-at selection position))
      (j-review--show entry (selected-frame)))))

(defun j-review-context-file ()
  "Show context for the current changed file."
  (interactive)
  (j-review--set-context-scope 'file))

(defun j-review-context-commit ()
  "Show context for the current commit."
  (interactive)
  (j-review--set-context-scope 'commit))

(defun j-review-context-range ()
  "Show context for the current revision selection."
  (interactive)
  (j-review--set-context-scope 'range))

(defun j-review-refresh-context ()
  "Run the providers again for the current context scope."
  (interactive)
  (j-review--set-context-scope nil t))

(defun j-review--move (unit direction)
  "Move by UNIT in DIRECTION and show the new review position.
UNIT is a commit, file, or hunk.  DIRECTION is 1 for forward or -1 for
backward."
  (let* ((frame (selected-frame))
         (entry (or (j-review--visible-entry frame)
                    (user-error "Resume the review before moving")))
         (session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (position (j-review--session-position session))
         (checkout (j-review--entry-checkout entry))
         (next (j-review--destination selection position unit direction)))
    (when checkout
      (when (j-review--checkout-rewrite checkout)
        (user-error "Finish or abort the replay in Magit before moving"))
      (j-review--check-review-head entry)
      (when (j-review--checkout-paused checkout)
        (user-error "Checkout is paused.  Use j-review-resynchronize to continue")))
    (when (and checkout next (/= (j-review--position-commit next)
                                  (j-review--position-commit position)))
      (j-review--prepare-to-leave entry)
      (setq selection (j-review--session-selection session)
            position (j-review--session-position session)
            next (j-review--destination selection position unit direction))
      (when (and next (/= (j-review--position-commit next) (j-review--position-commit position)))
        (j-review--switch checkout selection nil
                          (aref (j-review--selection-commits selection)
                                (j-review--position-commit next)))))
    (if (not next)
        (message "No %s %s in this review" (if (> direction 0) "next" "previous") unit)
      (when checkout
        (setf (j-review--session-position session) next))
      (j-review--show entry frame next)
      (setf (j-review--session-position session) next))))

(defun j-review-next-hunk ()
  "Move to the next hunk or file-level stop."
  (interactive)
  (j-review--move 'hunk 1))

(defun j-review-previous-hunk ()
  "Move to the previous hunk or file-level stop."
  (interactive)
  (j-review--move 'hunk -1))

(defun j-review-next-file ()
  "Move to the first reviewable position in the next changed file."
  (interactive)
  (j-review--move 'file 1))

(defun j-review-previous-file ()
  "Move to the first reviewable position in the previous changed file."
  (interactive)
  (j-review--move 'file -1))

(defun j-review-next-commit ()
  "Move to the next commit."
  (interactive)
  (j-review--move 'commit 1))

(defun j-review-previous-commit ()
  "Move to the previous commit."
  (interactive)
  (j-review--move 'commit -1))

(provide 'j-review)
;;; j-review.el ends here
