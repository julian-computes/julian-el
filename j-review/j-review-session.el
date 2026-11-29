;;; j-review-session.el --- Review layout and checkout for j-review -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Private part of j-review: show the review layout, switch the checkout,
;; and amend and replay commits.  These steps call one another, so they
;; share a file.  Load `j-review' instead of this file.

;;; Code:

(require 'ediff)
(require 'j-review-model)

;; Defined in j-review.el, which loads this file first.
(defvar j-review-mode-map)
(defvar j-review--context-map)
(defvar j-review-after-rewrite-hook)
(defvar j-review-event-functions)
(defvar j-review-header-functions)
(defvar j-review-sidebar)
(defvar j-review-sidebar-width)
(defvar j-review-sidebar-annotation-functions)
(declare-function j-review-mode "j-review" ())
(declare-function j-review-sidebar-mode "j-review" ())
(declare-function j-review-view-mode "j-review" (&optional arg))

;;; Amend and replay commits

(declare-function magit-status-setup-buffer "ext:magit-status" (&optional directory))

(cl-defstruct (j-review--session (:constructor j-review--make-session))
  selection position (context-scope 'file) shown
  (sidebar (list :shown j-review-sidebar
                 :folded (make-hash-table :test #'equal)
                 :opened (make-hash-table))))

(cl-defstruct (j-review--view (:constructor j-review--make-view))
  frame configuration buffers control header left right context window-buffers file
  source source-tick dirty-source context-key context-results overview sidebar sidebar-buffer
  sidebar-annotation-key sidebar-annotation-cache sidebar-annotation-errors)

(cl-defstruct (j-review--entry (:constructor j-review--make-entry))
  session view checkout)

(cl-defstruct (j-review--checkout (:constructor j-review--make-checkout))
  original expected paused rewrite)

(cl-defstruct (j-review--rewrite (:constructor j-review--make-rewrite))
  branch old-tip old-commit successors refs frame amended (phase 'preparing))

(defvar j-review--entries (make-hash-table :test #'equal)
  "Review entries indexed by canonical worktree Git directory.")

(defvar-local j-review--shown-context nil
  "Context key last drawn in this buffer.")

;;; Read committed changes

(defun j-review--git-write (directory &rest arguments)
  "Run Git ARGUMENTS in DIRECTORY, reporting failure with Git's output."
  (let ((default-directory directory)
        (process-environment (copy-sequence process-environment)))
    (setenv "GIT_NO_LAZY_FETCH" "1")
    (setenv "GIT_TERMINAL_PROMPT" "0")
    (with-temp-buffer
      (let ((status (apply #'process-file "git" nil (list t t) nil arguments)))
        (cons status (string-trim-right (buffer-string)))))))

;;; Report review events

(defun j-review--run-listeners (hook label event)
  "Call each function on HOOK with a copy of EVENT.
Report a failing function with LABEL and continue with the rest."
  (run-hook-wrapped hook
                    (lambda (function)
                      (condition-case failure
                          (funcall function (copy-tree event))
                        (error (message "j-review %s failed: %s" label
                                        (error-message-string failure))))
                      nil)))

(defun j-review--report (entry type &optional position &rest fields)
  "Report a review event of TYPE for ENTRY with extra FIELDS.
POSITION defaults to the session's saved position.  Do nothing when
`j-review-event-functions' is empty."
  (when j-review-event-functions
    (condition-case failure
        (let* ((session (j-review--entry-session entry))
               (selection (j-review--session-selection session)))
          (j-review--run-listeners
           'j-review-event-functions "event listener"
           (append (list :type type
                         :repository-root (j-review--selection-root selection)
                         :position (j-review--event-position
                                    selection (or position (j-review--session-position session))))
                   fields)))
      (error (message "j-review could not report a %s event: %s" type
                      (error-message-string failure))))))

(defun j-review--report-move (entry position)
  "Report a move of ENTRY to POSITION unless that position was last shown."
  (let* ((session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (shown (list (aref (j-review--selection-commits selection)
                            (j-review--position-commit position))
                      (copy-j-review--position position))))
    (unless (equal shown (j-review--session-shown session))
      (setf (j-review--session-shown session) shown)
      (j-review--report entry 'move position))))

(defvar j-review--source-window)

(defvar-local j-review--edit-ranges nil
  "Marker pairs around the text changed in this live source since saving.")

(defun j-review--collect-edit (begin end _length)
  "Remember the lines between BEGIN and END for the next `edit' event."
  (when j-review-event-functions
    (save-excursion
      ;; Text that ends with a newline changes no line after it.
      (goto-char end)
      (when (and (> end begin) (bolp))
        (backward-char))
      (let ((stop (copy-marker (line-end-position) t)))
        (goto-char begin)
        (push (cons (copy-marker (line-beginning-position)) stop) j-review--edit-ranges)))))

(defun j-review--edit-line-ranges ()
  "Return the merged (START . END) lines in `j-review--edit-ranges'."
  (let (merged)
    (dolist (range (sort (mapcar (lambda (pair)
                                   (cons (line-number-at-pos (car pair) t)
                                         (line-number-at-pos (max (car pair) (cdr pair)) t)))
                                 j-review--edit-ranges)
                         (lambda (a b) (< (car a) (car b)))))
      (if (and merged (<= (car range) (1+ (cdar merged))))
          (setcdr (car merged) (max (cdr range) (cdar merged)))
        (push (cons (car range) (cdr range)) merged)))
    (nreverse merged)))

(defun j-review--clear-edit-ranges ()
  "Forget the edits collected in this buffer."
  (dolist (pair j-review--edit-ranges)
    (set-marker (car pair) nil)
    (set-marker (cdr pair) nil))
  (setq j-review--edit-ranges nil))

(defun j-review--report-edit ()
  "Report the edits saved in this live source as one `edit' event."
  (let ((ranges (save-restriction (widen) (j-review--edit-line-ranges))))
    (j-review--clear-edit-ranges)
    (when-let* ((ranges)
                (window j-review--source-window)
                (entry (and (window-live-p window)
                            (j-review--visible-entry (window-frame window))))
                (view (j-review--entry-view entry))
                (file (j-review--view-file view)))
      (j-review--report entry 'edit nil
                        :path (j-review--file-new-path file) :ranges ranges))))

;;; Show the review

(defvar-local j-review--source-window nil
  "Review window that displays this visiting buffer.")

(defvar-keymap j-review--source-map
  :doc "Window-scoped review prefix for a visiting source buffer.")

(defun j-review--source-prefix (map)
  "Return MAP only when the selected window is this buffer's review window."
  (when (eq (selected-window) j-review--source-window) map))

(add-to-list 'minor-mode-map-alist (cons 'j-review--source-window j-review--source-map))

(defvar j-review--source-change-hook nil
  "Hook run in a live source buffer after the review attaches or releases it.
Key binding layers that cache a buffer's active keymaps use it to refresh.")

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
    ;; Delaying mode hooks also holds back global modes, so apply the user's
    ;; highlighting and line wrapping choices here.
    (when global-font-lock-mode
      (font-lock-mode 1))
    (when (bound-and-true-p global-visual-line-mode)
      (visual-line-mode 1))))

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
        (run-hooks 'j-review--source-change-hook)
        (remove-hook 'after-change-functions #'j-review--notice-live-edit t)
        (remove-hook 'after-change-functions #'j-review--collect-edit t)
        (remove-hook 'after-save-hook #'j-review--report-edit t)
        (j-review--clear-edit-ranges)))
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
        (j-review--view-sidebar view) nil
        (j-review--view-sidebar-buffer view) nil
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
        (run-hooks 'j-review--source-change-hook)
        (add-hook 'after-change-functions #'j-review--notice-live-edit nil t)
        (add-hook 'after-change-functions #'j-review--collect-edit nil t)
        (add-hook 'after-save-hook #'j-review--report-edit nil t)))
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
      (set-buffer-modified-p nil))
    (setq-local header-line-format
                (and j-review-header-functions '(:eval (j-review--header-extras))))))

(defun j-review--header-extras ()
  "Return the strings of `j-review-header-functions' for this header buffer."
  (let ((root default-directory)
        strings)
    (run-hook-wrapped 'j-review-header-functions
                      (lambda (function)
                        (when-let* ((string (ignore-errors (funcall function root))))
                          (when (stringp string) (push string strings)))
                        nil))
    (when strings
      (concat "   " (string-replace "%" "%%" (string-join (nreverse strings) "   "))))))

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

;;; Show the file tree sidebar

(defvar j-review--sidebar-annotation-cache nil
  "Cache available to annotation providers while drawing a sidebar.")

(defun j-review--sidebar-prepare-annotations (view root)
  "Prepare VIEW's cached row annotations for repository ROOT."
  (let ((key (list root j-review--context-generation j-review-sidebar-annotation-functions)))
    (unless (equal key (j-review--view-sidebar-annotation-key view))
      (setf (j-review--view-sidebar-annotation-key view) key
            (j-review--view-sidebar-annotation-cache view) (make-hash-table :test #'equal)
            (j-review--view-sidebar-annotation-errors view) (make-hash-table :test #'eq)))))

(defun j-review--sidebar-annotation (view commit &optional file-index)
  "Return VIEW's annotation for COMMIT or FILE-INDEX in COMMIT."
  (when j-review-sidebar-annotation-functions
    (let* ((id (j-review--commit-id commit))
           (key (cons id file-index))
           (j-review--sidebar-annotation-cache (j-review--view-sidebar-annotation-cache view))
           (cached (gethash key j-review--sidebar-annotation-cache 'missing)))
      (if (not (eq cached 'missing))
          cached
        (let* ((file (and file-index (aref (j-review--commit-files commit) file-index)))
               (request (append (list :repository-root default-directory :commit-id id)
                                (when file (list :old-path (j-review--file-old-path file)
                                                 :new-path (j-review--file-new-path file)))))
               (errors (j-review--view-sidebar-annotation-errors view))
               strings)
          (run-hook-wrapped
           'j-review-sidebar-annotation-functions
           (lambda (function)
             (condition-case failure
                 (let ((value (funcall function (j-review--copy-context-value request))))
                   (when (and (stringp value) (not (string-blank-p value)))
                     (push (replace-regexp-in-string "[\r\n]+" " " value) strings)))
               (error
                (unless (gethash function errors)
                  (puthash function t errors)
                  (message "j-review sidebar annotation failed: %s" (error-message-string failure)))))
             nil))
          (puthash key (and strings (string-join (nreverse strings) " "))
                   j-review--sidebar-annotation-cache))))))

(defun j-review--sidebar-row (node label &optional current counts annotation)
  "Insert a sidebar row with NODE properties and LABEL.
Append COUNTS and ANNOTATION when supplied.
Highlight the row when CURRENT is non-nil.  Return its start."
  (let* ((start (point))
         (suffix (and annotation (concat " " annotation))))
    (when (or counts suffix)
      (let* ((width (window-body-width (get-buffer-window (current-buffer))))
             (reserved (+ (if counts (1+ (string-width counts)) 0) (string-width (or suffix "")))))
        (setq label (truncate-string-to-width label (max 1 (- width reserved)) nil nil t))))
    (insert label (or suffix ""))
    (when counts
      (insert (propertize " " 'display `(space :align-to (- right ,(string-width counts))))
              counts))
    (insert "\n")
    (put-text-property start (point) 'j-review-sidebar-node node)
    (unless (eq (plist-get node :kind) 'empty)
      ;; A newline without a mouse face separates adjacent hover regions.
      (put-text-property start (1- (point)) 'mouse-face 'highlight))
    (when current
      (overlay-put (make-overlay start (point)) 'face 'j-review-sidebar-current))
    start))

(defun j-review--sidebar-file-label (node)
  "Return the status and display name of file NODE."
  (let* ((file (j-review--tree-node-file node))
         (kind (j-review--file-kind file))
         (name (j-review--tree-node-name node)))
    (format "%c %s"
            (pcase kind
              ('added ?A) ('deleted ?D) ('renamed ?R) ('copied ?C) ('type-changed ?T) (_ ?M))
            (if (memq kind '(renamed copied))
                (let ((old (j-review--file-old-path file))
                      (new (j-review--file-new-path file)))
                  (format "%s → %s"
                          (j-review--label-path (if (equal (file-name-directory old)
                                                          (file-name-directory new))
                                                    (file-name-nondirectory old) old))
                          (j-review--label-path name)))
              (j-review--label-path name)))))

(defun j-review--sidebar-files (view nodes depth index commit folded current-file)
  "Insert VIEW's file tree NODES at DEPTH for COMMIT at INDEX.
Use FOLDED and CURRENT-FILE to choose visible rows and return the
position of the highlighted file or its nearest visible ancestor."
  (let ((indent (make-string (* depth 2) ?\s))
        target)
    (dolist (node nodes)
      (if (eq (j-review--tree-node-kind node) 'dir)
          (let* ((path (j-review--tree-node-path node))
                 (key (cons index path))
                 (closed (gethash key folded))
                 (current (and closed current-file
                               (string-prefix-p (concat path "/") (cdr current-file))))
                 (row (j-review--sidebar-row
                       (list :kind 'dir :commit index :fold key)
                       (concat indent (if closed "▸ " "▾ ")
                               (j-review--label-path (j-review--tree-node-name node)) "/")
                       current)))
            (if closed
                (when current (setq target row))
              (when-let* ((child (j-review--sidebar-files view (j-review--tree-node-children node)
                                                         (1+ depth) index commit folded current-file)))
                (setq target child))))
        (let* ((file-index (j-review--tree-node-index node))
               (current (and current-file (= file-index (car current-file))))
               (stats (j-review--file-stats commit file-index))
               (counts (and stats (concat (propertize (format "+%d" (car stats)) 'face 'diff-added)
                                          " " (propertize (format "−%d" (cdr stats)) 'face 'diff-removed))))
               (row (j-review--sidebar-row (list :kind 'file :commit index :file file-index)
                                            (concat indent (j-review--sidebar-file-label node))
                                            current counts
                                            (j-review--sidebar-annotation view commit file-index))))
          (when current (setq target row)))))
    target))

(defun j-review--draw-sidebar (view session position)
  "Draw SESSION's sidebar in VIEW and highlight POSITION."
  (let* ((window (j-review--view-sidebar view))
         (selection (j-review--session-selection session))
         (state (j-review--session-sidebar session))
         (folded (plist-get state :folded))
         (opened (plist-get state :opened))
         (current-commit (j-review--position-commit position))
         (file (j-review--file-at selection position))
         (current-file (and file (cons (j-review--position-file position)
                                       (or (j-review--file-new-path file) (j-review--file-old-path file)))))
         target)
    (with-current-buffer (window-buffer window)
      (j-review--sidebar-prepare-annotations view default-directory)
      (let ((inhibit-read-only t))
        (remove-overlays)
        (erase-buffer)
        (dotimes (index (length (j-review--selection-commits selection)))
          (let* ((commit (j-review--commit-at selection index))
                 (key (list index))
                 (closed (or (gethash key folded) (not (gethash index opened))))
                 (current (= index current-commit))
                 (row (j-review--sidebar-row (list :kind 'commit :commit index :fold key)
                                              (format "%s %.7s %s" (if closed "▸" "▾")
                                                      (j-review--commit-id commit)
                                                      (j-review--commit-subject commit))
                                              current nil (j-review--sidebar-annotation view commit))))
            (when current (setq target row))
            (unless closed
              (if-let* ((tree (j-review--file-tree (j-review--commit-files commit))))
                  (when-let* ((child (j-review--sidebar-files view tree 1 index commit folded
                                                              (and current current-file))))
                    (setq target child))
                (j-review--sidebar-row (list :kind 'empty :commit index)
                                       (propertize "  No changed files" 'face 'shadow))))))
        (set-buffer-modified-p nil)))
    (set-window-point window (or target 1))))

(defun j-review--sync-sidebar (view session position)
  "Match VIEW's sidebar to SESSION and draw it at POSITION if visible."
  (let ((window (j-review--view-sidebar view))
        (width j-review-sidebar-width)
        (frame (j-review--view-frame view)))
    (if (and (plist-get (j-review--session-sidebar session) :shown)
             (not (j-review--view-overview view))
             (>= width 2)
             (j-review--frame-room-p frame width))
        (progn
          (unless (window-live-p window)
            (when-let* ((split (ignore-errors (split-window (frame-root-window frame) (- width) 'left))))
              (let ((buffer (j-review--view-sidebar-buffer view)))
                (unless (buffer-live-p buffer)
                  (setq buffer (j-review--new-buffer
                                view "sidebar" (j-review--selection-root (j-review--session-selection session)) ""))
                  (with-current-buffer buffer (j-review-sidebar-mode))
                  (setf (j-review--view-sidebar-buffer view) buffer))
                (set-window-buffer split buffer)
                (set-window-dedicated-p split t)
                (setf (j-review--view-sidebar view) split
                      window split))))
          (when (window-live-p window)
            (j-review--draw-sidebar view session position)))
      (when (window-live-p window)
        (when (eq window (selected-window))
          (select-window (j-review--view-right view)))
        (delete-window window))
      (setf (j-review--view-sidebar view) nil))))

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
    (let* ((index (j-review--position-commit position))
           (previous (cadr (j-review--session-shown session)))
           (state (j-review--session-sidebar session)))
      (unless (and previous (= index (j-review--position-commit previous)))
        (puthash index t (plist-get state :opened))
        (remhash (list index) (plist-get state :folded))))
    (j-review--sync-sidebar view session position)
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
      (setf (j-review--view-configuration view) nil
            (j-review--view-overview view) nil))))

(defun j-review--resume-view (entry frame)
  "Show ENTRY in FRAME and report a resume when its layout was hidden."
  (let* ((view (j-review--entry-view entry))
         (hidden (not (and view (j-review--view-configuration view)))))
    (j-review--show entry frame)
    (when hidden
      (j-review--report entry 'resume))))

(defun j-review--frame-deleted (frame)
  "Release the review layout owned by FRAME before it closes."
  (when-let* ((entry (j-review--visible-entry frame)))
    (j-review--hide-view entry t)))

(defun j-review--frame-room-p (frame &optional reserved)
  "Return non-nil when FRAME fits the review layout after RESERVED columns."
  (and (>= (- (frame-width frame) (or reserved 0)) 52)
       (>= (frame-height frame) 18)))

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
            (j-review--update-view view entry (or position (j-review--session-position session)))
            (when (j-review--view-overview view)
              (j-review--show-overview view session))
            (j-review--report-move entry (or position (j-review--session-position session))))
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

(defun j-review--notify-rewrite (entry root rewrite candidate mapping)
  "Notify rewrite hooks about MAPPING and CANDIDATE from REWRITE in ROOT.
Also report a `rewrite' event for ENTRY."
  (let ((fields (list :branch (j-review--rewrite-branch rewrite)
                      :old-tip (j-review--rewrite-old-tip rewrite) :new-tip candidate
                      :mapping (mapcar (lambda (pair)
                                          (cons (copy-sequence (car pair)) (copy-sequence (cdr pair))))
                                        mapping))))
    (j-review--run-listeners 'j-review-after-rewrite-hook "rewrite hook"
                             (cons :repository-root (cons root fields)))
    (apply #'j-review--report entry 'rewrite nil fields)))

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
    (j-review--notify-rewrite entry root rewrite candidate mapping)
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

;; The commands that buttons call are defined in j-review.el.
(declare-function j-review--follow "j-review" (commit &optional file))


(defun j-review--file-status-letter (file)
  "Return a one-letter status for FILE, as `git diff --name-status' does."
  (pcase (j-review--file-kind file)
    ('added "A") ('deleted "D") ('renamed "R") ('copied "C") ('type-changed "T") (_ "M")))

(defun j-review--file-label (file)
  "Describe the path or paths of FILE for a list of changed files."
  (let ((old (j-review--file-old-path file))
        (new (j-review--file-new-path file)))
    (if (and old new (not (equal old new)))
        (format "%s -> %s" (j-review--label-path old) (j-review--label-path new))
      (j-review--label-path (or new old)))))

(defun j-review--insert-message (commit)
  "Insert the subject and body of COMMIT."
  (insert (propertize (j-review--commit-subject commit) 'face 'bold) "\n")
  (let ((body (j-review--commit-body commit)))
    (unless (string-empty-p body)
      (insert "\n" body "\n")))
  (insert "\n"))

(defun j-review--insert-commit-list (selection)
  "Insert every commit in SELECTION with its message and changed files.
Commit IDs and paths are buttons that move the review there."
  (insert (propertize "Commits" 'face 'bold) "\n\n")
  (dotimes (index (length (j-review--selection-commits selection)))
    (let* ((commit (j-review--commit-at selection index))
           (id (j-review--commit-id commit))
           (body (j-review--commit-body commit))
           (files (j-review--commit-files commit)))
      (insert-text-button (substring id 0 (min 10 (length id)))
                          'action (lambda (_) (j-review--follow index))
                          'follow-link t
                          'help-echo "Review this commit")
      (insert "  " (j-review--commit-subject commit) "\n")
      (unless (string-empty-p body)
        (insert "\n" (replace-regexp-in-string "^\\(.\\)" "  \\1" body) "\n\n"))
      (if (= (length files) 0)
          (insert "  No changed files\n")
        (dotimes (file-index (length files))
          (let ((file (aref files file-index)))
            (insert "  " (j-review--file-status-letter file) " ")
            (insert-text-button (j-review--file-label file)
                                'action (lambda (_) (j-review--follow index file-index))
                                'follow-link t
                                'help-echo "Review this file")
            (insert "\n"))))
      (insert "\n"))))

(defun j-review--insert-context (selection scope commit results)
  "Insert context for SCOPE in SELECTION at COMMIT with provider RESULTS."
  (insert (propertize (format "  %s context\n\n" (capitalize (symbol-name scope)))
                      'face 'bold))
  (when (eq scope 'commit)
    (j-review--insert-message commit))
  (dolist (result results)
    (insert (propertize (car result) 'face 'bold) "\n" (string-trim-right (cdr result)) "\n\n"))
  (pcase scope
    ('range (j-review--insert-commit-list selection))
    ('file (unless results (insert "No review context.")))))

(defun j-review--show-overview (view session)
  "Show range context for SESSION in VIEW in the full frame."
  (let* ((selection (j-review--session-selection session))
         (results (when j-review--context-providers
                    (j-review--collect-context
                     (j-review--context-request selection 'range nil nil))))
         (buffer (j-review--new-buffer view "overview" (j-review--selection-root selection) "")))
    (with-current-buffer buffer
      (use-local-map j-review--context-map)
      (setq-local header-line-format
                  " Overview   Follow an entry, or run j-review-overview to return")
      (let ((inhibit-read-only t))
        (j-review--insert-context selection 'range nil results))
      (goto-char (point-min))
      (set-buffer-modified-p nil))
    (let ((window (j-review--view-right view)))
      (select-window window)
      (delete-other-windows window)
      (set-window-dedicated-p window nil)
      (set-window-buffer window buffer))))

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
          (use-local-map j-review--context-map)
          (j-review--insert-context selection scope commit (j-review--view-context-results view))
          (goto-char (point-min))
          (set-window-start window (point-min))
          (set-buffer-modified-p nil)
          (setq j-review--shown-context key))))))

;;; Commands

(defun j-review--same-request-p (selection request)
  "Match the REQUEST plist to the frozen SELECTION inputs."
  (let ((labels (j-review--selection-labels selection))
        (commit (plist-get request :commit))
        (range (plist-get request :range))
        (branch (plist-get request :branch))
        (base (plist-get request :base))
        (since (plist-get request :since)))
    (pcase (j-review--selection-kind selection)
      ('commit (and (not (or range branch base since)) (equal (list commit) labels)))
      ('range (and (not (or commit branch base since)) (equal range (string-join labels ".."))))
      ('branch (and (not (or commit range since)) (equal (list base branch) labels)))
      ('since (and (not (or commit range branch base)) (equal (list since "HEAD") labels))))))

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

(defun j-review--read-repository ()
  "Read a Git checkout directory from the minibuffer."
  (read-directory-name "Git checkout: " default-directory nil t))

(defun j-review--current-repository ()
  "Return the checkout root of `default-directory', or read a checkout."
  (condition-case nil
      (car (j-review--repository default-directory))
    (j-review-error (j-review--read-repository))))

(defun j-review--resume-entry (entry)
  "Show ENTRY in its visible frame or the selected frame."
  (j-review--finish-replay entry)
  (let* ((view (j-review--entry-view entry))
         (owner (and view (j-review--view-frame view)))
         (frame (if (and (frame-live-p owner) (eq entry (j-review--visible-entry owner)))
                    owner (selected-frame))))
    (j-review--resume-view entry frame)
    (when (and (not (eq frame (selected-frame))) (display-graphic-p frame))
      (select-frame-set-input-focus frame))))

(defun j-review--set-context-scope (scope &optional refresh)
  "Select context SCOPE in the current review or REFRESH the current scope."
  (let* ((entry (or (j-review--visible-entry (selected-frame))
                    (user-error "Resume the review before changing context")))
         (session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (position (j-review--session-position session))
         (view (j-review--entry-view entry)))
    (if refresh
        (setf (j-review--view-context-key view) nil
              (j-review--view-sidebar-annotation-key view) nil)
      (setf (j-review--session-context-scope session) scope))
    (if (j-review--view-windows-current-p view)
        (progn
          (j-review--show-context view session
                                  (j-review--commit-at selection (j-review--position-commit position))
                                  (j-review--file-at selection position))
          (when refresh (j-review--sync-sidebar view session position)))
      (j-review--show entry (selected-frame)))))

(defun j-review--walk (selection position unit direction count)
  "Return the position COUNT UNITs from POSITION in SELECTION and the steps taken.
DIRECTION is 1 for forward or -1 for backward.  Stop early at a
boundary.  Return (DESTINATION . STEPS), with a nil DESTINATION when
no step was possible."
  (let ((steps 0)
        (current position)
        next)
    (while (and (< steps count)
                (setq next (j-review--destination selection current unit direction)))
      (setq current next
            steps (1+ steps)))
    (cons (and (> steps 0) current) steps)))

(defun j-review--go (entry destination)
  "Move review ENTRY to the position DESTINATION returns and show it.
DESTINATION takes the selection and the current position and returns a
new position, or nil when there is none.  It may be called again after
pending edits are amended, because an amend replaces commit IDs.
Return the new position, or nil."
  (let* ((frame (selected-frame))
         (session (j-review--entry-session entry))
         (selection (j-review--session-selection session))
         (position (j-review--session-position session))
         (checkout (j-review--entry-checkout entry))
         (next (funcall destination selection position)))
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
            next (funcall destination selection position))
      (when (and next (/= (j-review--position-commit next) (j-review--position-commit position)))
        (j-review--switch checkout selection nil
                          (aref (j-review--selection-commits selection)
                                (j-review--position-commit next)))))
    (when next
      (when-let* ((view (j-review--entry-view entry)))
        (setf (j-review--view-overview view) nil))
      (when checkout
        (setf (j-review--session-position session) next))
      (j-review--show entry frame next)
      (setf (j-review--session-position session) next))
    next))

(defun j-review--move (unit direction &optional count)
  "Move by COUNT UNITs in DIRECTION and show the new review position.
UNIT is a commit, file, or hunk.  DIRECTION is 1 for forward or -1 for
backward.  COUNT defaults to 1, and a negative COUNT reverses DIRECTION.
Intermediate positions are not displayed."
  (let* ((count (or count 1))
         (direction (if (< count 0) (- direction) direction))
         (count (max 1 (abs count)))
         (entry (or (j-review--visible-entry (selected-frame))
                    (user-error "Resume the review before moving")))
         (steps 0))
    (if (not (j-review--go entry
                           (lambda (selection position)
                             (let ((walk (j-review--walk selection position unit direction count)))
                               (setq steps (cdr walk))
                               (car walk)))))
        (message "No %s %s in this review" (if (> direction 0) "next" "previous") unit)
      (when (< steps count)
        (message "Moved %d of %d: no %s %s in this review" steps count
                 (if (> direction 0) "further" "earlier") unit)))))

(provide 'j-review-session)
;;; j-review-session.el ends here
