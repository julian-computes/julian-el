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
  context-key context-results)

(cl-defstruct (j-review--entry (:constructor j-review--make-entry))
  session view checkout)

(defvar j-review--entries (make-hash-table :test #'equal)
  "Review entries indexed by canonical worktree Git directory.")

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

(defun j-review--selection-for (repository commit range branch base)
  "Resolve a committed selection in REPOSITORY.
Supply COMMIT, RANGE, or BRANCH with BASE."
  (unless (and (= 1 (length (delq nil (list commit range branch))))
               (eq (not (null branch)) (not (null base)))
               (cl-every (lambda (value) (or (null value) (and (stringp value)
                                                              (not (string-empty-p value)))))
                         (list commit range branch base)))
    (j-review--fail 'invalid-selection "Specify a commit, a BASE..TIP range, or a branch and base"))
  (pcase-let* ((`(,root . ,git-directory) (j-review--repository repository))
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

(defun j-review--native-hunk-count (before after)
  "Count the regions reported by `diff' between BEFORE and AFTER."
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
            (how-many "^[0-9]+\\(,[0-9]+\\)?[acd][0-9]+" (point-min) (point-max))))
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
              (j-review--make-comparison :kind 'metadata :hunks 0))
             (t
              (pcase-let ((`(,before . ,after) (j-review--file-bytes selection file)))
                (if (or (string-search "\0" before) (string-search "\0" after))
                    (j-review--make-comparison :kind 'binary :hunks 0)
                  (j-review--make-comparison
                   :kind 'text :hunks (j-review--native-hunk-count before after)))))))))

;;; Move through the review

(defun j-review--edge-of-file (selection commit file &optional last)
  "Return the first review position in FILE of COMMIT in SELECTION.
Use the last hunk when LAST is non-nil."
  (let* ((position (j-review--make-position commit file))
         (entry (j-review--file-at selection position))
         (count (and entry (j-review--comparison-hunks
                            (j-review--comparison-for selection entry)))))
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
         (if (and next (<= 0 next (1- (j-review--comparison-hunks
                                       (j-review--comparison-for selection entry)))))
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
  "h" #'j-review-hide
  "q" #'j-review-end)

(defvar-keymap j-review-mode-map
  :doc "Keymap for read-only j-review buffers."
  :parent special-mode-map)

(defcustom j-review-key-prefix "C-c r"
  "Key prefix for commands in the review windows."
  :type 'string
  :set (lambda (symbol key)
         (unless (key-valid-p key)
           (user-error "Invalid review key prefix: %s" key))
         (when (boundp symbol)
           (keymap-unset j-review-mode-map (default-value symbol) t))
         (keymap-set j-review-mode-map key j-review-command-map)
         (set-default symbol key)))

(define-derived-mode j-review-mode special-mode "j-review"
  "Major mode for read-only buffers owned by j-review.
Use the review prefix to move, change context, hide, or end the review.")

(defun j-review--new-buffer (view label root text)
  "Create a read-only buffer for VIEW named with LABEL.
Set its default directory to ROOT and fill it with TEXT."
  (let ((buffer (generate-new-buffer (format "*j-review %s*" label))))
    (push buffer (j-review--view-buffers view))
    (with-current-buffer buffer
      (setq default-directory root)
      (insert text)
      (goto-char (point-min))
      (j-review-mode)
      (setq-local buffer-file-coding-system 'utf-8-unix))
    buffer))

(defun j-review--close-comparison (view)
  "Release the comparison and buffers owned by VIEW."
  (let ((control (j-review--view-control view)))
    (when (buffer-live-p control)
      (with-current-buffer control
        ;; Ediff's cleanup keeps both compared buffers and skips the quit prompt.
        (let ((ediff-grab-mouse nil)
              (ediff-keep-variants t)
              (ediff-cleanup-hook nil)
              (ediff-after-quit-hook-internal nil)
              (ediff-quit-hook '(ediff-cleanup-mess)))
          (ediff-really-quit nil)))))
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
        (j-review--view-file view) nil))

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
         (control (ediff-buffers left right)))
    (setf (j-review--view-control view) control)
    (with-current-buffer control
      (setf (j-review--view-left view) ediff-window-A
            (j-review--view-right view) ediff-window-B
            (j-review--view-context view) ediff-control-window)
      (use-local-map j-review-mode-map))
    (dolist (buffer (list left right))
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

(defun j-review--show-file (view selection file comparison)
  "Build the windows for FILE and COMPARISON in VIEW for SELECTION."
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
         (left (j-review--new-buffer view "before" root (car texts)))
         (right (j-review--new-buffer view "after" root (cdr texts))))
    (if (and comparison (> (j-review--comparison-hunks comparison) 0))
        (j-review--show-ediff view left right)
      (j-review--show-static view left right root))
    (when bytes
      (cl-mapc (lambda (buffer path)
                 (when path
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

(defun j-review--header (selection position commit file comparison)
  "Format the review header for POSITION in SELECTION.
Use details from COMMIT and the optional FILE and COMPARISON."
  (let ((id (j-review--commit-id commit))
        (hunk (j-review--position-hunk position)))
    (format "\n   Historical   Commit %d/%d%s%s   %s%s\n   %s\n"
            (1+ (j-review--position-commit position))
            (length (j-review--selection-commits selection))
            (if (j-review--commit-merge commit) "  Merge" "")
            (if file
                (format "   File %d/%d" (1+ (j-review--position-file position))
                        (length (j-review--commit-files commit)))
              "")
            (cond (hunk (format "Hunk %d/%d" (1+ hunk)
                                (j-review--comparison-hunks comparison)))
                  ((eq (and comparison (j-review--comparison-kind comparison)) 'binary)
                   "Binary")
                  (file "No text hunks")
                  (t "No changed files"))
            (if file (format "   %s" (capitalize (symbol-name (j-review--file-kind file)))) "")
            (concat (substring id 0 (min 10 (length id))) "  " (j-review--commit-subject commit)))))

(defun j-review--view-windows-current-p (view)
  "Return non-nil when VIEW's windows still show its buffers."
  (and (j-review--view-window-buffers view)
       (cl-every (lambda (window buffer)
                   (and (window-live-p window) (eq (window-buffer window) buffer)))
                 (list (j-review--view-header view) (j-review--view-left view)
                       (j-review--view-right view) (j-review--view-context view))
                 (j-review--view-window-buffers view))))

(defun j-review--update-view (view session position)
  "Show POSITION of SESSION in VIEW and highlight the current hunk."
  (let* ((selection (j-review--session-selection session))
         (commit (j-review--commit-at selection (j-review--position-commit position)))
         (file (j-review--file-at selection position))
         (comparison (and file (j-review--comparison-for selection file)))
         (hunk (j-review--position-hunk position))
         (header (j-review--header selection position commit file comparison)))
    (unless (and (eq file (j-review--view-file view)) (j-review--view-windows-current-p view))
      (j-review--close-comparison view)
      (j-review--show-file view selection file comparison))
    (when hunk
      (with-current-buffer (j-review--view-control view)
        (unless (= ediff-number-of-differences (j-review--comparison-hunks comparison))
          (j-review--fail 'diff-error "Ediff and the committed comparison have different hunk counts"))
        (ediff-jump-to-difference (1+ hunk))))
    (with-current-buffer (window-buffer (j-review--view-header view))
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize header 'face 'bold))
        (goto-char (point-min))
        (set-buffer-modified-p nil)))
    (cl-mapc
     (lambda (window side path)
       (with-current-buffer (window-buffer window)
         (setq-local header-line-format
                     (string-replace "%" "%%"
                                     (if file (format " %s   %s" side (j-review--label-path path))
                                       side)))))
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
          (j-review--update-view view session (or position (j-review--session-position session)))
        (error
         (j-review--hide-view entry)
         (if (eq (car error-data) 'j-review-error)
             (signal (car error-data) (cdr error-data))
           (j-review--fail 'display-error (error-message-string error-data))))))))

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

;;; Commands

(defun j-review--same-selection-p (left right)
  "Return non-nil when LEFT and RIGHT identify the same review selection."
  (and (eq (j-review--selection-kind left) (j-review--selection-kind right))
       (equal (j-review--selection-labels left) (j-review--selection-labels right))
       (equal (j-review--selection-commits left) (j-review--selection-commits right))
       (equal (j-review--selection-bases left) (j-review--selection-bases right))))

(cl-defun j-review-open (&key repository commit range branch base (checkout 'historical) frame)
  "Open a review in FRAME for REPOSITORY and return a status plist.
Supply COMMIT, RANGE, or BRANCH with BASE.  RANGE uses BASE..TIP syntax.
CHECKOUT is `historical' in this build.  FRAME defaults to the selected frame.
The result status is `opened', `resumed', or `blocked'.  A blocker includes
`:reason' and `:message'.  This entry point never prompts."
  (condition-case error-data
      (progn
        (unless (memq checkout '(historical synchronized))
          (j-review--fail 'invalid-checkout "Checkout mode must be historical or synchronized"))
        (when (eq checkout 'synchronized)
          (j-review--fail 'synchronization-unavailable "This build supports historical review only"))
        (let* ((target (or frame (selected-frame)))
               (selection (j-review--selection-for repository commit range branch base))
               (key (j-review--selection-git-directory selection))
               (existing (gethash key j-review--entries))
               (entry (or existing (j-review--make-entry
                                    :session (j-review--make-session
                                              :selection selection
                                              :position (j-review--edge-of-commit selection 0))))))
          (unless (frame-live-p target)
            (j-review--fail 'invalid-frame "Select a live Emacs frame"))
          (when (and existing (not (j-review--same-selection-p
                                    selection (j-review--session-selection
                                               (j-review--entry-session existing)))))
            (j-review--fail 'active-review "This checkout already has a different active review"))
          (when (and (j-review--visible-entry target)
                     (not (eq entry (j-review--visible-entry target))))
            (j-review--fail 'frame-in-use "This frame already shows another review"))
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
      (if (and (eq (plist-get result :reason) 'active-review)
               (y-or-n-p "A different review is active for this checkout.  Resume it? "))
          (let* ((key (cdr (j-review--repository (plist-get arguments :repository))))
                 (entry (gethash key j-review--entries)))
            (j-review--resume-entry entry))
        (user-error "%s" (plist-get result :message))))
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

(defun j-review-hide ()
  "Hide the review and restore the previous window configuration."
  (interactive)
  (j-review--hide-view (or (j-review--visible-entry (selected-frame))
                           (user-error "This frame is not showing a review"))))

(defun j-review-end ()
  "End the current review and release the resources it owns."
  (interactive)
  (let* ((entry (j-review--choose-entry))
         (selection (j-review--session-selection (j-review--entry-session entry))))
    (j-review--hide-view entry)
    (remhash (j-review--selection-git-directory selection) j-review--entries)))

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
         (next (j-review--destination (j-review--session-selection session)
                                     (j-review--session-position session) unit direction)))
    (if next
        (progn
          (j-review--show entry frame next)
          (setf (j-review--session-position session) next))
      (message "No %s %s in this review" (if (> direction 0) "next" "previous") unit))))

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
