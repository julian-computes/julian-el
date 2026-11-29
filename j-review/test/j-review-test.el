;;; j-review-test.el --- Tests for j-review -*- lexical-binding: t; -*-

(require 'ert)
(require 'j-review)
(require 'j-review-notes)
(require 'j-review-evil)
(require 'j-review-comments)
(require 'j-review-narrate)

;; Stubbing minibuffer primitives does not need native compiler trampolines.
(setq native-comp-enable-subr-trampolines nil)

(defvar magit-no-confirm)
(defvar magit-save-repository-buffers)
(defvar magit-auto-revert-mode)
(defvar server-name)
(defvar evil-mode)
(defvar evil-state)
(declare-function evil-mode "evil-core" (&optional arg))
(declare-function evil-normal-state "evil-states" (&optional arg))

(defun j-review-test--git (&rest args)
  (with-temp-buffer
    (let ((status (apply #'process-file "git" nil t nil args)))
      (unless (equal status 0)
        (error "git %S failed: %s" args (buffer-string)))
      (string-remove-suffix "\n" (buffer-string)))))

(defmacro j-review-test--with-repo (&rest body)
  (declare (indent 0))
  `(let* ((directory (make-temp-file "j-review-test-" t))
          (default-directory (file-name-as-directory directory))
          (j-review--entries (make-hash-table :test #'equal))
          (process-environment (copy-sequence process-environment)))
     (unwind-protect
         (progn
           (setenv "GIT_CONFIG_NOSYSTEM" "1")
           (setenv "GIT_CONFIG_GLOBAL" "/dev/null")
           (j-review-test--git "init" "-q" "-b" "main")
           (j-review-test--git "config" "user.name" "Review Test")
           (j-review-test--git "config" "user.email" "review@example.test")
           ,@body)
       (maphash (lambda (_ entry) (ignore-errors (j-review--hide-view entry)))
                j-review--entries)
       (dolist (buffer (j-review--visiting-buffers (file-name-as-directory directory)))
         (with-current-buffer buffer (set-buffer-modified-p nil))
         (kill-buffer buffer))
       (delete-directory directory t))))

(defun j-review-test--write (path contents)
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region contents nil path nil 'silent)))

(defun j-review-test--commit (subject)
  (j-review-test--git "add" "-A")
  (j-review-test--git "commit" "-qm" subject "--allow-empty")
  (j-review-test--git "rev-parse" "HEAD"))

(defun j-review-test--select (&optional commit range branch base since)
  (j-review--selection-for default-directory
                           (list :commit commit :range range :branch branch :base base
                                 :since since)))

(ert-deftest j-review-test-stock-load ()
  (let ((executable (expand-file-name invocation-name invocation-directory))
        (library (locate-library "j-review")))
    (should (equal
             0 (call-process executable nil nil nil "-Q" "--batch"
                                           "-L" (file-name-directory library) "-l" library "--eval"
                             "(kill-emacs (if (and (featurep 'j-review) (not (or (featurep 'magit) (featurep 'evil)))) 0 1))")))))

(ert-deftest j-review-test-selection ()
  (j-review-test--with-repo
    (j-review-test--write "a" "root\n")
    (let ((root (j-review-test--commit "root")))
      (j-review-test--git "branch" "base")
      (let* ((empty (j-review-test--commit "empty"))
             (picked (j-review-test--select root))
             (range (j-review-test--select nil "base..main"))
             (branch (j-review-test--select nil nil "main" "base")))
        (should (equal (j-review--selection-commits picked) (vector root)))
        (should (equal (j-review--selection-commits range) (vector empty)))
        (should (equal (j-review--selection-commits branch) (vector empty)))
        (should (equal (j-review--selection-bases branch) (list root)))
        (should-not (j-review--commit-parent (j-review--commit-at picked 0)))
        (should (= 1 (length (j-review--commit-files (j-review--commit-at picked 0)))))
        (should (= 0 (length (j-review--commit-files (j-review--commit-at range 0)))))
        (should-error (j-review-test--select "missing") :type 'j-review-error)
        (should-error (j-review-test--select nil "main..main") :type 'j-review-error)
        (should-error (j-review-test--select nil "main...base") :type 'j-review-error)))))

;; A review that includes its start commit.
(ert-deftest j-review-test-since-selection ()
  (j-review-test--with-repo
    (j-review-test--write "a" "root\n")
    (let* ((root (j-review-test--commit "root"))
           (one (j-review-test--commit "one"))
           (two (j-review-test--commit "two"))
           (middle (j-review-test--select nil nil nil nil one))
           (head (j-review-test--select nil nil nil nil "HEAD"))
           (whole (j-review-test--select nil nil nil nil root)))
      (should (eq (j-review--selection-kind middle) 'since))
      (should (equal (j-review--selection-labels middle) (list one "HEAD")))
      (should (equal (j-review--selection-bases middle) (list root)))
      (should (equal (j-review--selection-commits middle) (vector one two)))
      (should (equal (j-review--selection-commits head) (vector two)))
      (should-not (j-review--selection-bases whole))
      (should (equal (j-review--selection-commits whole) (vector root one two)))
      (j-review-test--git "switch" "-q" "-c" "side" root)
      (let ((side (j-review-test--commit "side")))
        (j-review-test--git "switch" "-q" "main")
        (should (eq (cadr (should-error (j-review-test--select nil nil nil nil side)
                                        :type 'j-review-error))
                    'not-an-ancestor)))
      (should-error (j-review-test--select one nil nil nil one) :type 'j-review-error))))

(ert-deftest j-review-test-since-request-and-remap ()
  (j-review-test--with-repo
    (j-review-test--write "a" "root\n")
    (let* ((root (j-review-test--commit "root"))
           (one (progn (j-review-test--write "a" "one\n") (j-review-test--commit "one")))
           (two (progn (j-review-test--write "b" "two\n") (j-review-test--commit "two")))
           (selection (j-review-test--select nil nil nil nil one)))
      (should (j-review--same-request-p selection (list :since one)))
      (should-not (j-review--same-request-p selection (list :since two)))
      (should-not (j-review--same-request-p selection (list :commit one)))
      ;; Amend the start commit and replay its successor, as j-review-amend does.
      (j-review-test--git "switch" "-q" "--detach" one)
      (j-review-test--write "a" "amended\n")
      (let* ((new-one (progn (j-review-test--git "commit" "-qa" "--amend" "-m" "one amended")
                             (j-review-test--git "rev-parse" "HEAD")))
             (new-two (progn (j-review-test--git "cherry-pick" two)
                             (j-review-test--git "rev-parse" "HEAD")))
             (updated (j-review--remap-selection
                       selection (list (cons one new-one) (cons two new-two)))))
        (should (equal (j-review--selection-bases updated) (list root)))
        (should (equal (j-review--selection-tip updated) new-two))
        (should (equal (j-review--selection-commits updated) (vector new-one new-two)))
        (should (equal (split-string (j-review-test--git "rev-list" "--topo-order" "--reverse"
                                                         new-two "--not" root))
                       (list new-one new-two)))))))

(ert-deftest j-review-test-default-base ()
  (j-review-test--with-repo
    (j-review-test--commit "root")
    (should (equal (j-review--default-base default-directory) "main"))
    (should (equal (j-review--default-base default-directory "custom") "custom"))
    (j-review-test--git "update-ref" "refs/remotes/origin/dev" "HEAD")
    (j-review-test--git "symbolic-ref" "refs/remotes/origin/HEAD" "refs/remotes/origin/dev")
    (should (equal (j-review--default-base default-directory) "origin/HEAD"))
    (j-review-test--git "branch" "trunk")
    (j-review-test--git "switch" "-q" "-c" "feature")
    (j-review-test--git "branch" "--set-upstream-to=trunk")
    (should (equal (j-review--default-base default-directory) "trunk"))
    (j-review-test--git "branch" "--unset-upstream")
    (j-review-test--git "update-ref" "-d" "refs/remotes/origin/HEAD")
    (j-review-test--git "branch" "-m" "main" "master")
    (should (equal (j-review--default-base default-directory) "master"))
    (j-review-test--git "branch" "-m" "master" "old")
    (should-not (j-review--default-base default-directory))))

(ert-deftest j-review-test-recent-commits ()
  (j-review-test--with-repo
    (should-not (j-review--recent-commits default-directory "main" 30))
    (let* ((root (j-review-test--commit "root"))
           (one (j-review-test--commit "one"))
           (ids (lambda (entries) (mapcar #'car entries))))
      (should (equal (funcall ids (j-review--recent-commits default-directory "main" 30))
                     (list one root)))
      (j-review-test--git "switch" "-q" "-c" "feature")
      (let* ((two (j-review-test--commit "two"))
             (three (j-review-test--commit "three"))
             (entries (j-review--recent-commits default-directory "main" 30)))
        (should (equal (funcall ids entries) (list three two)))
        (should (equal (cdr (car entries)) (list "three" "Review Test" (nth 3 (car entries)))))
        (should (string-match-p "ago" (nth 3 (car entries))))
        (should (equal (funcall ids (j-review--recent-commits default-directory "main" 1))
                       (list three)))
        (should (equal (funcall ids (j-review--recent-commits default-directory nil 30))
                       (list three two one root)))
        (j-review-test--git "switch" "-q" "--detach")
        (should (equal (funcall ids (j-review--recent-commits default-directory "main" 2))
                       (list three two)))
        (should (equal (funcall ids (j-review--recent-commits default-directory "main" 30))
                       (list three two one root)))
        (should-error (j-review--recent-commits default-directory "missing" 30)
                      :type 'j-review-error)))))

(ert-deftest j-review-test-multiple-merge-bases ()
  (j-review-test--with-repo
    (let* ((root (j-review-test--commit "root"))
           (tree (j-review-test--git "rev-parse" "HEAD^{tree}"))
           (a (j-review-test--git "commit-tree" tree "-p" root "-m" "a"))
           (b (j-review-test--git "commit-tree" tree "-p" root "-m" "b"))
           (one (j-review-test--git "commit-tree" tree "-p" a "-p" b "-m" "one"))
           (two (j-review-test--git "commit-tree" tree "-p" b "-p" a "-m" "two"))
           (orphan (j-review-test--git "commit-tree" tree "-m" "orphan"))
           (selection (j-review-test--select nil nil one two))
           (merge (j-review--commit-at selection 0)))
      (should (equal (sort (copy-sequence (j-review--selection-bases selection)) #'string<)
                     (sort (list a b) #'string<)))
      (should (equal (j-review--selection-commits selection) (vector one)))
      (should (j-review--commit-merge merge))
      (should (equal (j-review--commit-parent merge) a))
      (should-error (j-review-test--select nil nil one orphan) :type 'j-review-error))))

(ert-deftest j-review-test-session-without-view-or-checkout ()
  (j-review-test--with-repo
    (j-review-test--commit "root")
    (let* ((selection (j-review-test--select "HEAD"))
           (entry (j-review--make-entry :session (j-review--make-session :selection selection)))
           (key (j-review--selection-git-directory selection)))
      (puthash key entry j-review--entries)
      (should (eq (gethash key j-review--entries) entry))
      (should-not (j-review--entry-view entry))
      (should-not (j-review--entry-checkout entry)))))

(ert-deftest j-review-test-navigation-and-file-stops ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\nkeep\nthree\n")
    (j-review-test--write "delete" "gone\n")
    (j-review-test--write "old name" "rename only\n")
    (j-review-test--write "mode" "mode only\n")
    (j-review-test--commit "base")
    (j-review-test--git "branch" "base")
    (j-review-test--write "a" "one \nkeep\nthree changed\n")
    (j-review-test--write "binary" (concat "before" (string 0) "after"))
    (j-review-test--write "new\nname" "added\n")
    (rename-file "old name" "renamed")
    (delete-file "delete")
    (set-file-modes "mode" #o755)
    (j-review-test--commit "files")
    (j-review-test--commit "empty")
    (j-review-test--write "last" "last\n")
    (let* ((head (j-review-test--commit "last"))
           (selection (j-review-test--select nil "base..HEAD"))
           (first (j-review--edge-of-commit selection 0))
           (files (j-review--commit-files (j-review--commit-at selection 0)))
           (route (list first))
           (position first)
           next)
      (while (setq next (j-review--destination selection position 'hunk 1))
        (push next route)
        (setq position next))
      (should (= (length route) 8))
      (should (= (j-review--position-hunk (nth 1 (reverse route))) 1))
      (should (equal position (j-review--make-position 2 0 0)))
      (dolist (previous (cdr route))
        (should (equal previous (j-review--destination selection position 'hunk -1)))
        (setq position previous))
      (should-not (j-review--destination selection position 'hunk -1))
      (should (equal (j-review--destination selection first 'commit 1)
                     (j-review--make-position 1)))
      (should (equal (j-review--destination selection (car route) 'file -1)
                     (j-review--make-position 0 (1- (length files)))))
      (should (cl-find "new\nname" files :key #'j-review--file-new-path :test #'equal))
      (should (cl-find 'deleted files :key #'j-review--file-kind))
      (should (cl-find 'renamed files :key #'j-review--file-kind))
      (should (equal (j-review-test--git "rev-parse" "HEAD") head)))))

(ert-deftest j-review-test-historical-layout-and-resume ()
  (j-review-test--with-repo
    (j-review-test--write "a%file" "one\nkeep\nthree\n")
    (j-review-test--commit "base")
    (j-review-test--git "branch" "base")
    (j-review-test--write "a%file" "one \nkeep\nthree changed\n")
    (j-review-test--commit "change")
    (j-review-test--write "b" (string 0 1 2))
    (let* ((head (j-review-test--commit "binary"))
           (original (current-window-configuration))
           (live (find-file-noselect (expand-file-name "a%file")))
           (display-line-numbers-type 'relative)
           (ediff-diff-options "-w"))
      (unwind-protect
          (progn
            (j-review-test--write "staged" "staged\n")
            (j-review-test--git "add" "staged")
            (j-review-test--write "staged" "unstaged\n")
            (with-current-buffer live (goto-char (point-max)) (insert "unsaved\n"))
            (split-window-right)
            (let ((status-before (j-review-test--git "status" "--porcelain"))
                  (index-before (j-review-test--git "diff" "--cached"))
                  (worktree-before (j-review-test--git "diff"))
                  (prior-windows (mapcar (lambda (window)
                                          (list (window-buffer window) (window-left-column window)
                                                (window-total-width window)))
                                        (window-list))))
              (should (eq (plist-get (j-review-open :repository directory :range "base..HEAD"
                                                    :checkout 'historical)
                                     :status) 'opened))
              (let* ((entry (j-review--visible-entry (selected-frame)))
                     (session (j-review--entry-session entry))
                     (view (j-review--entry-view entry))
                     (left (j-review--view-left view))
                     (right (j-review--view-right view))
                     (context (j-review--view-context view)))
                (should (= (window-top-line left) (window-top-line right)))
                (should (< (window-left-column left) (window-left-column right)))
                (should (>= (window-top-line context)
                            (+ (window-top-line left) (window-total-height left))))
                (with-current-buffer (window-buffer (j-review--view-header view))
                  (should (string-prefix-p "\n   Historical" (buffer-string)))
                  (should (string-match-p "Commit 1/2.*File 1/1.*Hunk 1/2" (buffer-string))))
                (should (>= (window-total-height context) 6))
                (should-not (eq (window-buffer right) live))
                (with-current-buffer (window-buffer left)
                  (should (derived-mode-p 'j-review-mode))
                  (should (eq display-line-numbers 'relative)))
                (with-current-buffer (window-buffer right)
                  (should buffer-read-only)
                  (should (derived-mode-p 'j-review-mode))
                  (should (eq display-line-numbers 'relative))
                  (should (string-match-p "a%%file" header-line-format))
                  (should (eq (key-binding (kbd "C-c r n")) #'j-review-next-hunk)))
                (with-current-buffer (window-buffer context)
                  (should buffer-read-only)
                  (should (eq major-mode 'ediff-mode))
                  (should (eq (key-binding (kbd "C-c r f")) #'j-review-context-file))
                  (should (string-match-p "No review context" (buffer-string))))
                (with-current-buffer (j-review--view-control view)
                  (should (= ediff-number-of-differences 2))
                  (should (= ediff-current-difference 0)))
                (j-review-next-hunk)
                (should (= (j-review--position-hunk (j-review--session-position session)) 1))
                (with-current-buffer (j-review--view-control view)
                  (should (= ediff-current-difference 1)))
                (set-window-dedicated-p context nil)
                (set-window-buffer context live)
                (j-review-resume)
                (should-not (eq (window-buffer (j-review--view-context view)) live))
                (j-review-hide)
                (should (equal prior-windows
                               (mapcar (lambda (window)
                                         (list (window-buffer window) (window-left-column window)
                                               (window-total-width window)))
                                       (window-list))))
                (switch-to-buffer live)
                (j-review-resume)
                (should (= (j-review--position-hunk (j-review--session-position session)) 1))
                (j-review-next-hunk)
                (should (equal (j-review--session-position session)
                               (j-review--make-position 1 0)))
                (should-not (j-review--view-control view))
                (with-current-buffer (window-buffer (j-review--view-left view))
                  (should (string-match-p "(absent)" header-line-format))
                  (should (equal (buffer-string) "This side has no file.\n")))
                (with-current-buffer (window-buffer (j-review--view-right view))
                  (should (string-match-p "Object " (buffer-string))))
                (j-review-previous-hunk)
                (should (equal (j-review--session-position session)
                               (j-review--make-position 0 0 1)))
                (should (eq (plist-get (j-review-open :repository directory :range "base..HEAD"
                                                      :checkout 'historical)
                                       :status) 'resumed))
                (should (eq (plist-get (j-review-open :repository directory :commit "HEAD"
                                                      :checkout 'historical)
                                       :reason) 'active-review))
                (j-review-end)
                (should (eq (window-buffer) live))
                (should (= (hash-table-count j-review--entries) 0))
                (should (equal status-before (j-review-test--git "status" "--porcelain")))
                (should (equal index-before (j-review-test--git "diff" "--cached")))
                (should (equal worktree-before (j-review-test--git "diff")))
                (should (equal head (j-review-test--git "rev-parse" "HEAD")))
                (should (equal ediff-diff-options "-w"))
                (with-current-buffer live
                  (should (buffer-modified-p))
                  (should (string-suffix-p "unsaved\n" (buffer-string)))))))
        (when (buffer-live-p live)
          (with-current-buffer live (set-buffer-modified-p nil))
          (kill-buffer live))
        (set-window-configuration original)))))

(ert-deftest j-review-test-historical-language-mode ()
  (j-review-test--with-repo
    (j-review-test--write "source.el" ";; -*- mode: text -*-\n(defun one () 1)\n")
    (j-review-test--commit "base")
    (j-review-test--write "source.el" ";; -*- mode: text -*-\n(defun two () 2)\n")
    (j-review-test--commit "change")
    (save-window-excursion
      (let* ((hook-runs 0)
             (global-visual-line-mode t)
             (emacs-lisp-mode-hook (list (lambda () (setq hook-runs (1+ hook-runs))))))
        (should (eq (plist-get (j-review-open :repository directory :commit "HEAD"
                                              :checkout 'historical)
                               :status)
                    'opened))
        (let ((view (j-review--entry-view (j-review--visible-entry (selected-frame)))))
          (dolist (window (list (j-review--view-left view) (j-review--view-right view)))
            (with-selected-window window
              (should (eq major-mode 'emacs-lisp-mode))
              (should j-review-view-mode)
              (should visual-line-mode)
              (should buffer-read-only)
              (should-not buffer-file-name)
              (should-not (buffer-modified-p))
              (should (eq (key-binding (kbd "C-c r n")) #'j-review-next-hunk))
              (font-lock-ensure)
              (goto-char (point-min))
              (search-forward "defun")
              (should (eq (get-text-property (match-beginning 0) 'face)
                          'font-lock-keyword-face)))))
        (should (= hook-runs 0))
        (j-review-end)))))

(ert-deftest j-review-test-small-frame-is-resumable ()
  (j-review-test--with-repo
    (j-review-test--commit "empty")
    (save-window-excursion
      (cl-letf (((symbol-function 'j-review--frame-room-p) (lambda (_) nil)))
        (should (eq (plist-get (j-review-open :repository directory :commit "HEAD"
                                              :checkout 'historical) :reason)
                    'frame-too-small))
        (should-not (j-review--visible-entry (selected-frame))))
      (j-review-resume)
      (should (j-review--visible-entry (selected-frame)))
      (j-review-end))))

(ert-deftest j-review-test-custom-prefix-in-review-mode ()
  (let ((original j-review-key-prefix))
    (unwind-protect
        (with-temp-buffer
          (j-review-mode)
          (setopt j-review-key-prefix "C-c v")
          (should (eq (key-binding (kbd "C-c v n")) #'j-review-next-hunk))
          (should-not (eq (key-binding (kbd "C-c r n")) #'j-review-next-hunk)))
      (setopt j-review-key-prefix original))))

(ert-deftest j-review-test-open-blockers ()
  (j-review-test--with-repo
    (j-review-test--commit "empty")
    (let ((configuration (current-window-configuration)))
      (should (eq (plist-get (j-review-open :repository directory :range "HEAD..HEAD") :reason)
                  'empty-range))
      (should (eq (plist-get (j-review-open :repository directory :commit "HEAD"
                                          :checkout 'unknown) :reason)
                  'invalid-checkout))
      (should (= (hash-table-count j-review--entries) 0))
      (should (compare-window-configurations configuration (current-window-configuration))))))

(ert-deftest j-review-test-open-since-is-internal ()
  (j-review-test--with-repo
    (let ((first (j-review-test--commit "first")))
      (j-review-test--commit "second")
      (should-error (j-review-open :repository directory :since first))
      (save-window-excursion
        (let ((result (j-review--open :repository directory :since first
                                      :checkout 'historical)))
          (should (eq (plist-get result :status) 'opened))
          (should (= (plist-get result :commit-count) 2)))
        (should (eq (plist-get (j-review--open :repository directory :since first
                                               :checkout 'historical)
                               :status)
                    'resumed))
        (should (eq (plist-get (j-review--open :repository directory :since "HEAD"
                                               :checkout 'historical)
                               :reason)
                    'active-review))))))

(ert-deftest j-review-test-current-repository ()
  (j-review-test--with-repo
    (j-review-test--commit "root")
    (let ((root (car (j-review--repository directory))))
      (cl-letf (((symbol-function 'read-directory-name) (lambda (&rest _) (error "Prompted"))))
        (make-directory "sub" t)
        (let ((default-directory (expand-file-name "sub/" directory)))
          (should (equal (j-review--current-repository) root))))
      (let ((outside (make-temp-file "j-review-outside-" t)))
        (unwind-protect
            (cl-letf (((symbol-function 'read-directory-name) (lambda (&rest _) directory)))
              (let ((default-directory (file-name-as-directory outside)))
                (should (equal (j-review--current-repository) directory))))
          (delete-directory outside t))))))

(ert-deftest j-review-test-commit-completion-table ()
  (let* ((annotations (make-hash-table :test #'equal))
         (table (j-review--commit-table '("bbbbbbb second" "aaaaaaa first") annotations))
         (metadata (completion-metadata "" table nil)))
    (puthash "bbbbbbb second" "2 hours ago, Review Test" annotations)
    (should (eq (completion-metadata-get metadata 'display-sort-function) #'identity))
    (should (eq (completion-metadata-get metadata 'cycle-sort-function) #'identity))
    (should (string-match-p "2 hours ago, Review Test"
                            (funcall (completion-metadata-get metadata 'annotation-function)
                                     "bbbbbbb second")))
    (should-not (funcall (completion-metadata-get metadata 'annotation-function) "aaaaaaa first"))
    (should (equal (all-completions "" table) '("bbbbbbb second" "aaaaaaa first")))))

(defmacro j-review-test--with-prompts (answer &rest body)
  "Run BODY answering `completing-read' with ANSWER and recording opens.
ANSWER is called with the prompt, the candidate strings, and the default.
Bind `opened' to the list of opened argument plists and `prompts' to
the recorded (PROMPT CANDIDATES DEFAULT) lists, newest first."
  (declare (indent 1))
  `(let (opened prompts)
     (cl-letf (((symbol-function 'j-review--command-open)
                (lambda (arguments) (push arguments opened) (list :status 'opened)))
               ((symbol-function 'read-directory-name) (lambda (&rest _) (error "Prompted")))
               ((symbol-function 'completing-read)
                (lambda (prompt collection &optional _predicate _require _initial _history default
                                &rest _)
                  (let ((candidates (all-completions "" collection)))
                    (push (list prompt candidates default) prompts)
                    (funcall ,answer prompt candidates default)))))
       ,@body)))

(ert-deftest j-review-test-picker-dispatch ()
  (j-review-test--with-repo
    (should-error (j-review-test--with-prompts (lambda (&rest _) "HEAD") (j-review))
                  :type 'user-error)
    (let* ((root (j-review-test--commit "root"))
           (one (j-review-test--commit "one"))
           (two (j-review-test--commit "two"))
           (top (car (j-review--repository directory)))
           (pick (lambda (answer)
                   (j-review-test--with-prompts answer
                     (j-review)
                     (list (car opened) (car prompts))))))
      (pcase-let ((`(,arguments (,prompt ,candidates ,default))
                   (funcall pick (lambda (_prompt _candidates default) default))))
        (should (equal prompt "Review from commit: "))
        (should (equal candidates (list (concat (substring two 0 7) " two")
                                        (concat (substring one 0 7) " one")
                                        (concat (substring root 0 7) " root"))))
        (should (equal default (car candidates)))
        (should (equal arguments (list :repository top :since two))))
      (should (equal (car (funcall pick (lambda (_p candidates _d) (nth 1 candidates))))
                     (list :repository top :since one)))
      (should (equal (car (funcall pick (lambda (&rest _) " HEAD~1..HEAD ")))
                     (list :repository top :range "HEAD~1..HEAD")))
      (should (equal (car (funcall pick (lambda (&rest _) "HEAD~2")))
                     (list :repository top :since "HEAD~2")))
      (let ((j-review-recent-commit-limit 1))
        (should (equal (nth 1 (cadr (funcall pick (lambda (_p _c default) default))))
                       (list (concat (substring two 0 7) " two")))))
      ;; An active review for this checkout is offered first and is the default.
      (let ((entry (j-review--make-entry
                    :session (j-review--make-session :selection (j-review-test--select "HEAD"))))
            resumed)
        (puthash (cdr (j-review--repository directory)) entry j-review--entries)
        (cl-letf (((symbol-function 'j-review--resume-entry) (lambda (value) (setq resumed value))))
          (pcase-let ((`(,arguments (,_ ,candidates ,default))
                       (funcall pick (lambda (_prompt _candidates default) default))))
            (should (equal (car candidates) j-review--resume-candidate))
            (should (equal default j-review--resume-candidate))
            (should-not arguments)
            (should (eq resumed entry)))
          (setq resumed nil)
          (should (equal (car (funcall pick (lambda (_p candidates _d) (nth 1 candidates))))
                         (list :repository top :since two)))
          (should-not resumed))))))

(ert-deftest j-review-test-prefix-menu-and-subcommand-prompts ()
  (j-review-test--with-repo
    (j-review-test--commit "root")
    (let ((head (j-review-test--commit "head"))
          (top (car (j-review--repository directory))))
      (j-review-test--git "branch" "feature")
      (j-review-test--with-prompts
          (lambda (prompt _candidates default)
            (if (equal prompt "Review: ") "Commit" default))
        (let ((current-prefix-arg '(4)))
          (call-interactively #'j-review))
        (should (equal (car opened) (list :repository top :commit head)))
        (should (equal (mapcar #'car prompts) '("Commit: " "Review: "))))
      (j-review-test--with-prompts
          (lambda (prompt _candidates default)
            (if (equal prompt "Branch: ") "feature" default))
        (call-interactively #'j-review-branch)
        (should (equal (car opened) (list :repository top :branch "feature" :base "main")))
        (pcase-let ((`(,prompt ,candidates ,default) (car prompts)))
          (should (string-prefix-p "Base branch" prompt))
          (should (equal default "main"))
          (should (equal (sort (copy-sequence candidates) #'string<) '("feature" "main")))))
      (let ((j-review-default-base "feature"))
        (j-review-test--with-prompts (lambda (_prompt _candidates default) default)
          (call-interactively #'j-review-branch)
          (should (equal (plist-get (car opened) :base) "feature"))))
      (j-review-test--git "branch" "-m" "main" "trunk")
      (j-review-test--with-prompts (lambda (_prompt _candidates default) default)
        (call-interactively #'j-review-branch)
        (should (equal (plist-get (car opened) :base) "main"))))))

(ert-deftest j-review-test-context-provider-order-and-isolation ()
  (let ((j-review--context-providers nil)
        (j-review--context-generation 0)
        (request (list :scope 'file :commit-id (copy-sequence "abc"))))
    (j-review-register-context-provider 'first "Old heading" '(file) (lambda (_) "old"))
    (j-review-register-context-provider 'empty "Empty" '(file) (lambda (_) nil))
    (j-review-register-context-provider 'broken "Broken" '(file) (lambda (_) (error "Failed")))
    (j-review-register-context-provider 'range "Range" '(range)
                                        (lambda (_) (error "Wrong scope")))
    (j-review-register-context-provider
     'last "Last" '(file) (lambda (value) (plist-get value :commit-id)))
    (j-review-register-context-provider
     'first "First" '(file)
     (lambda (value)
       (aset (plist-get value :commit-id) 0 ?x)
       (propertize "replacement" 'keymap (make-sparse-keymap))))
    (let ((results (j-review--collect-context request)))
      (should (equal (mapcar #'car results) '("First" "Broken" "Last")))
      (should (equal (cdr (car results)) "replacement"))
      (should-not (text-properties-at 0 (cdr (car results))))
      (should (string-match-p "Failed" (cdr (nth 1 results))))
      (should (equal (cdr (nth 2 results)) "abc")))
    (should (equal (plist-get request :commit-id) "abc"))
    (j-review-unregister-context-provider 'first)
    (should (equal (mapcar #'car (j-review--collect-context request)) '("Broken" "Last")))))

(ert-deftest j-review-test-context-follows-scope-and-file ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\nkeep\nthree\n")
    (j-review-test--write "old name" "rename only\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "one changed\nkeep\nthree changed\n")
      (rename-file "old name" "renamed")
      (let ((tip (j-review-test--commit "changed"))
            (j-review--context-providers nil)
            (j-review--context-generation 0)
            requests)
        (j-review-register-context-provider
         'notes "Notes" '(file commit range)
         (lambda (request)
           (push request requests)
           (format "Text for %s" (plist-get request :scope))))
        (save-window-excursion
          (should (eq (plist-get (j-review-open :repository directory
                                               :range (concat base ".." tip) :checkout 'historical)
                                 :status) 'opened))
          (unwind-protect
              (let* ((entry (j-review--visible-entry (selected-frame)))
                     (view (j-review--entry-view entry)))
                (should (eq (plist-get (car requests) :scope) 'file))
                (should (equal (plist-get (car requests) :new-path) "a"))
                (with-current-buffer (window-buffer (j-review--view-context view))
                  (should buffer-read-only)
                  (should (string-match-p "Notes\nText for file" (buffer-string))))
                (j-review-next-hunk)
                (should (= (length requests) 1))
                (j-review-next-file)
                (with-current-buffer (window-buffer (j-review--view-header view))
                  (should (string-match-p "Commit 1/1.*File 2/2" (buffer-string))))
                (should (equal (plist-get (car requests) :old-path) "old name"))
                (should (equal (plist-get (car requests) :new-path) "renamed"))
                (j-review-context-commit)
                (should (eq (plist-get (car requests) :scope) 'commit))
                (should (equal (plist-get (car requests) :parent-id) base))
                (should-not (plist-member (car requests) :old-path))
                (j-review-context-range)
                (should (equal (plist-get (car requests) :commit-ids) (list tip)))
                (should-not (plist-member (car requests) :commit-id))
                (j-review-previous-file)
                (j-review-hide)
                (j-review-resume)
                (should (= (length requests) 4))
                (with-current-buffer (window-buffer (j-review--view-context view))
                  (should (string-match-p "Text for range" (buffer-string))))
                (j-review-refresh-context)
                (should (= (length requests) 5)))
            (j-review-end)))))))

;; Return the context text shown for the visible review.
(defun j-review-test--context-text ()
  (with-current-buffer (window-buffer (j-review--view-context
                                       (j-review--entry-view (j-review--visible-entry (selected-frame)))))
    (buffer-substring-no-properties (point-min) (point-max))))

;; Push the button whose label is LABEL in the visible context or overview buffer.
(defun j-review-test--push (buffer label)
  (with-current-buffer buffer
    (goto-char (point-min))
    (let ((button (cl-loop for found = (next-button (point))
                           while found
                           when (equal (button-label found) label) return found
                           do (goto-char (button-start found)))))
      (should button)
      (push-button (button-start button)))))

(ert-deftest j-review-test-commit-messages-in-context ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\n")
    (j-review-test--write "old" "rename me\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "two\n")
      (rename-file "old" "new")
      (j-review-test--git "add" "-A")
      (j-review-test--git "commit" "-qm" "pkg: edit a and rename old"
                          "-m" "First paragraph.\nSecond line." "-m" "Second paragraph.")
      (j-review-test--write "b" "added\n")
      (j-review-test--commit "pkg: add b")
      (let ((first (j-review-test--git "rev-parse" "HEAD~1"))
            (second (j-review-test--git "rev-parse" "HEAD"))
            (j-review--context-providers nil)
            (j-review--context-generation 0))
        (j-review-register-context-provider 'extra "Extra" '(commit range) (lambda (_) "provided"))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (progn
                (j-review-context-commit)
                (should (string-match-p
                         (concat "Commit context\n\npkg: edit a and rename old\n\n"
                                 "First paragraph.\nSecond line.\n\nSecond paragraph.\n\nExtra\nprovided")
                         (j-review-test--context-text)))
                (j-review-next-commit)
                (should (string-match-p "Commit context\n\npkg: add b\n\nExtra\nprovided"
                                        (j-review-test--context-text)))
                (j-review-context-range)
                (let ((text (j-review-test--context-text)))
                  (should (string-match-p "Extra\nprovided\n\nCommits\n\n" text))
                  (should (< (string-search (substring first 0 10) text)
                             (string-search (substring second 0 10) text))))
                (j-review-unregister-context-provider 'extra)
                (j-review-refresh-context)
                (let ((text (j-review-test--context-text)))
                  (should (string-match-p
                           (concat "Range context\n\nCommits\n\n"
                                   (substring first 0 10) "  pkg: edit a and rename old\n\n"
                                   "  First paragraph.\n  Second line.\n\n  Second paragraph.\n\n"
                                   "  M a\n  R old -> new\n\n"
                                   (substring second 0 10) "  pkg: add b\n  A b\n")
                           text))))
            (j-review-end)))
        (save-window-excursion
          (j-review-open :repository directory :commit base :checkout 'historical)
          (unwind-protect
              (progn
                (j-review-context-range)
                (should (string-match-p "  base\n  A a\n  A old\n" (j-review-test--context-text))))
            (j-review-end)))))))

(ert-deftest j-review-test-follow-range-entries ()
  (j-review-test--with-repo
    (j-review-test--write "a" "a\n")
    (j-review-test--write "b" "b\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "a1\n")
      (j-review-test--write "b" "b1\n")
      (let ((first (j-review-test--commit "first")))
        (j-review-test--write "a" "a2\n")
        (let ((second (j-review-test--commit "second"))
              (j-review--context-providers nil))
          (save-window-excursion
            (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
            (let* ((entry (j-review--visible-entry (selected-frame)))
                   (session (j-review--entry-session entry))
                   (context (lambda () (window-buffer (j-review--view-context (j-review--entry-view entry))))))
              (unwind-protect
                  (progn
                    (j-review-context-range)
                    (with-current-buffer (funcall context)
                      (should (eq (keymap-lookup (current-local-map) "TAB") #'forward-button)))
                    (j-review-test--push (funcall context) "b")
                    (should (equal (j-review--session-position session) (j-review--make-position 0 1 0)))
                    (j-review-test--push (funcall context) (substring second 0 10))
                    (should (equal (j-review--session-position session) (j-review--make-position 1 0 0))))
                (j-review-end))))
          (let ((switches 0))
            (save-window-excursion
              (j-review-open :repository directory :range (concat base "..HEAD"))
              (let ((entry (j-review--visible-entry (selected-frame)))
                    (switch (symbol-function 'j-review--switch)))
                (unwind-protect
                    (progn
                      (should (equal (j-review--head default-directory) (cons nil first)))
                      (j-review-context-range)
                      (cl-letf (((symbol-function 'j-review--switch)
                                 (lambda (&rest arguments) (setq switches (1+ switches))
                                   (apply switch arguments))))
                        (j-review-test--push (window-buffer (j-review--view-context (j-review--entry-view entry)))
                                             (substring second 0 10)))
                      (should (= switches 1))
                      (should (equal (j-review--head default-directory) (cons nil second))))
                  (j-review-end))))))))))

(ert-deftest j-review-test-overview ()
  (j-review-test--with-repo
    (j-review-test--write "a" "a\n")
    (j-review-test--write "b" "b\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "a1\n")
      (j-review-test--write "b" "b1\n")
      (j-review-test--commit "first")
      (j-review-test--write "a" "a2\n")
      (let ((second (j-review-test--commit "second"))
            (j-review--context-providers nil))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (let* ((entry (j-review--visible-entry (selected-frame)))
                 (session (j-review--entry-session entry))
                 (view (j-review--entry-view entry)))
            (unwind-protect
                (progn
                  (should (eq (keymap-lookup j-review-command-map "o") #'j-review-overview))
                  (j-review-next-file)
                  (j-review-context-commit)
                  (j-review-overview)
                  (should (= (length (window-list)) 1))
                  (should (string-match-p "Range context\n\nCommits"
                                          (with-current-buffer (window-buffer) (buffer-string))))
                  (should (eq (j-review--session-context-scope session) 'commit))
                  (j-review-overview)
                  (should (j-review--view-windows-current-p view))
                  (should (equal (j-review--session-position session) (j-review--make-position 0 1 0)))
                  (should (string-match-p "Commit context" (j-review-test--context-text)))
                  ;; Moving from the overview returns the layout.
                  (j-review-overview)
                  (j-review-next-file)
                  (should (j-review--view-windows-current-p view))
                  (should (equal (j-review--session-position session) (j-review--make-position 1 0 0)))
                  ;; Following an entry returns the layout.
                  (j-review-overview)
                  (j-review-test--push (window-buffer) "b")
                  (should (j-review--view-windows-current-p view))
                  (should (equal (j-review--session-position session) (j-review--make-position 0 1 0)))
                  ;; Hiding from the overview resumes in the layout.
                  (j-review-overview)
                  (j-review-hide)
                  (j-review-resume)
                  (should (j-review--view-windows-current-p view))
                  (should-not (j-review--view-overview view))
                  (should (equal (j-review--session-position session) (j-review--make-position 0 1 0)))
                  (should (not (equal second base))))
              (j-review-end))))))))

(ert-deftest j-review-test-notes-mode-reads-summary-and-file-sections ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\n")
    (j-review-test--write "old" "rename me\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "two\n")
      (rename-file "old" "new")
      (let* ((first (j-review-test--commit "first"))
             (second (progn (j-review-test--write "b" "added\n")
                            (j-review-test--commit "second")))
             (j-review--context-providers nil)
             (j-review--context-generation 0)
             (j-review-notes-mode nil)
             (request (lambda (scope &rest fields)
                        (append (list :repository-root default-directory :scope scope
                                      :commit-ids (list first second))
                                fields))))
        (j-review-test--git "notes" "--ref=j-review" "add" "-m"
                            "Why: rename and edit.\n\n## File: a\nCheck the edit.\n\n## File: old\nRenamed only."
                            first)
        (j-review-test--git "notes" "--ref=j-review" "add" "-m" "## File: b\nNew file." second)
        (j-review-test--git "notes" "add" "-m" "Default ref is ignored." base)
        (j-review-notes-mode 1)
        (unwind-protect
            (progn
              (should (assq 'j-review-notes j-review--context-providers))
              (should (equal (j-review--notes-context
                              (funcall request 'file :commit-id first :old-path "a" :new-path "a"))
                             "Check the edit."))
              (should (equal (j-review--notes-context
                              (funcall request 'file :commit-id first :old-path "old" :new-path "new"))
                             "Renamed only."))
              (should-not (j-review--notes-context
                           (funcall request 'file :commit-id second :old-path "a" :new-path "a")))
              (should-not (j-review--notes-context
                           (funcall request 'commit :commit-id base)))
              (should (equal (j-review--notes-context (funcall request 'commit :commit-id first))
                             "Why: rename and edit."))
              (should (equal (j-review--notes-context (funcall request 'commit :commit-id second))
                             "File notes: b"))
              (should (equal (j-review--notes-context (funcall request 'range))
                             (format "%s\nWhy: rename and edit.\n\n%s\nFile notes: b\n\n"
                                     (substring first 0 10) (substring second 0 10)))))
          (j-review-notes-mode -1))
        (should-not (assq 'j-review-notes j-review--context-providers))))))

(ert-deftest j-review-test-notes-story-sources ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\n")
    (let* ((base (j-review-test--commit "base"))
           (tip (progn (j-review-test--write "a" "two\n") (j-review-test--commit "tip")))
           (j-review--context-providers nil)
           (j-review--context-generation 0)
           (range (lambda (&optional start-branch)
                    (j-review--notes-context
                     (list :repository-root default-directory :scope 'range
                           :commit-ids (list tip) :tip-id tip :start-branch start-branch)))))
      ;; main points at the tip but has no description.
      (should-not (funcall range "main"))
      (j-review-test--git "config" "branch.main.description" "pkg: main story\n\nBody.\n")
      (should (equal (funcall range "main") "pkg: main story\n\nBody."))
      ;; Two branches at the tip: the start branch wins, then ref-name order.
      (j-review-test--git "branch" "feature")
      (j-review-test--git "config" "branch.feature.description" "pkg: feature story")
      (should (equal (funcall range "feature") "pkg: feature story"))
      (should (equal (funcall range nil) "pkg: feature story"))
      (should (equal (funcall range "elsewhere") "pkg: feature story"))
      ;; With no branch at the tip, the story is a note on the tip.
      (j-review-test--git "checkout" "-q" "--detach" tip)
      (j-review-test--git "branch" "-q" "-f" "main" base)
      (j-review-test--git "branch" "-q" "-f" "feature" base)
      (should-not (funcall range nil))
      (j-review-test--git "notes" "--ref=j-review" "add" "-m" "File notes are not a story." tip)
      (j-review-test--git "notes" "--ref=j-review-change" "add" "-m" "pkg: note story" tip)
      (should (equal (funcall range nil) (concat "pkg: note story\n\n"
                                                 (substring tip 0 10)
                                                 "\nFile notes are not a story.\n\n")))
      (should (equal (plist-get (j-review--notes-story default-directory tip nil) :note) tip))
      ;; The selection records the branch checked out when it is resolved.
      (j-review-test--git "checkout" "-q" "main")
      (should (equal (plist-get (j-review--context-request
                                 (j-review-test--select "HEAD") 'range nil nil)
                                :start-branch)
                     "main")))))

(ert-deftest j-review-test-notes-stray-file-sections ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\n")
    (j-review-test--write "old" "rename me\n")
    (let* ((root-commit (j-review-test--commit "root"))
           (tip (progn (j-review-test--write "a" "two\n")
                       (rename-file "old" "new")
                       (j-review-test--commit "tip")))
           (diff-trees 0)
           (git (symbol-function 'j-review--git))
           (context (lambda (scope commit)
                      (j-review--notes-context
                       (list :repository-root default-directory :scope scope :commit-id commit
                             :commit-ids (list root-commit tip))))))
      (j-review-test--git "notes" "--ref=j-review" "add" "-m"
                          "## File: a\nEdited.\n\n## File: old\nRenamed.\n\n## File: new\nRenamed.\n\n## File: ghost\nNot here."
                          tip)
      (j-review-test--git "notes" "--ref=j-review" "add" "-m" "## File: a\nAdded.\n\n## File: b\nNo." root-commit)
      (should (equal (funcall context 'commit tip)
                     "File notes: a, old, new, ghost\n\nNotes for files this commit doesn't change:\n  ghost"))
      (should (equal (funcall context 'commit root-commit)
                     "File notes: a, b\n\nNotes for files this commit doesn't change:\n  b"))
      (should (string-suffix-p
               (format "Notes for files these commits don't change:\n  %s  b\n  %s  ghost"
                       (substring root-commit 0 10) (substring tip 0 10))
               (funcall context 'range nil)))
      ;; A note without file sections runs no diff.
      (j-review-test--git "notes" "--ref=j-review" "add" "-f" "-m" "Only a summary." tip)
      (cl-letf (((symbol-function 'j-review--git)
                 (lambda (directory &rest arguments)
                   (when (equal (car arguments) "diff-tree") (setq diff-trees (1+ diff-trees)))
                   (apply git directory arguments))))
        (should (equal (funcall context 'commit tip) "Only a summary.")))
      (should (= diff-trees 0)))))

(ert-deftest j-review-test-edit-story ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\n")
    (let* ((base (j-review-test--commit "base"))
           (tip (progn (j-review-test--write "a" "two\n") (j-review-test--commit "tip")))
           (j-review--context-providers nil)
           (j-review--context-generation 0)
           (j-review-notes-mode nil)
           (edit (lambda (text save)
                   (j-review-edit-story)
                   (with-current-buffer "*j-review story*"
                     (erase-buffer)
                     (insert text)
                     (if save (j-review-story-save) (j-review-story-cancel)))))
           (description (lambda ()
                          (pcase-let ((`(,status . ,output)
                                       (j-review--git default-directory "config" "--get"
                                                      "branch.main.description")))
                            (and (equal status 0) output)))))
      (should (eq (keymap-lookup j-review-command-map "e") #'j-review-edit-story))
      (j-review-notes-mode 1)
      (unwind-protect
          (progn
            (save-window-excursion
              (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
              (unwind-protect
                  (progn
                    (j-review-context-range)
                    (funcall edit "pkg: first story\n\nWhy it exists.\n\n" t)
                    (should (equal (funcall description) "pkg: first story\n\nWhy it exists.\n"))
                    (should (string-match-p "Review notes\npkg: first story\n\nWhy it exists."
                                            (j-review-test--context-text)))
                    (j-review-edit-story)
                    (with-current-buffer "*j-review story*"
                      (should (equal (buffer-string) "pkg: first story\n\nWhy it exists.")))
                    (j-review-story-cancel)
                    (funcall edit "discarded" nil)
                    (should (equal (funcall description) "pkg: first story\n\nWhy it exists.\n"))
                    (funcall edit "  \n" t)
                    (should-not (funcall description))
                    (should-not (string-match-p "Review notes" (j-review-test--context-text))))
                (j-review-end)))
            ;; With no branch at the tip, the story is a note on the tip.
            (j-review-test--git "checkout" "-q" "--detach" tip)
            (j-review-test--git "branch" "-q" "-f" "main" base)
            (save-window-excursion
              (j-review-open :repository directory :range (concat base ".." tip) :checkout 'historical)
              (unwind-protect
                  (progn
                    (funcall edit "pkg: note story" t)
                    (should (equal (j-review-test--git "notes" "--ref=j-review-change" "show" tip)
                                   "pkg: note story"))
                    (funcall edit "" t)
                    (should-not (equal 0 (car (j-review--git default-directory "notes"
                                                             "--ref=j-review-change" "show" tip)))))
                (j-review-end))))
        (j-review-notes-mode -1)))))

(ert-deftest j-review-test-context-markdown ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "two\n")
      (j-review-test--git "add" "-A")
      (j-review-test--git "commit" "-qm" "pkg: change a" "-m" "Body of the first commit.")
      (j-review-test--write "b" "added\n")
      (let* ((second (j-review-test--commit "pkg: add b"))
             (first (j-review-test--git "rev-parse" "HEAD~1"))
             (range (concat base "..HEAD"))
             (expected
              (concat "## " (substring first 0 10) " pkg: change a\n\n"
                      "Body of the first commit.\n\n"
                      "## " (substring second 0 10) " pkg: add b\n\n"
                      "### b\n\nA new file.\n")))
        (j-review-test--git "notes" "--ref=j-review" "add" "-m" "## File: b\nA new file." second)
        (should (equal (j-review-context-markdown directory :range range) expected))
        (j-review-test--git "config" "branch.main.description" "pkg: the story\n\nWhy it exists.")
        (should (equal (j-review-context-markdown directory :range range)
                       (concat "# pkg: the story\n\nWhy it exists.\n\n" expected)))
        (j-review-test--git "notes" "--ref=j-review" "add" "-m" "A legacy summary." first)
        (should (string-match-p "Body of the first commit.\n\nA legacy summary.\n\n## "
                                (j-review-context-markdown directory :range range)))
        (should (eq (cadr (should-error (j-review-context-markdown directory :commit "nope")
                                        :type 'j-review-error))
                    'invalid-revision))
        (should (eq (cadr (should-error (j-review-context-markdown directory :range "HEAD..HEAD")
                                        :type 'j-review-error))
                    'empty-range))
        (should (eq (keymap-lookup j-review-command-map "y") #'j-review-copy-context))
        (save-window-excursion
          (j-review-open :repository directory :range range :checkout 'historical)
          (unwind-protect
              (let ((kill-ring nil))
                (j-review-copy-context)
                (should (equal (car kill-ring) (j-review-context-markdown directory :range range))))
            (j-review-end)))))))

(ert-deftest j-review-test-frame-ownership-and-recovery ()
  (j-review-test--with-repo
    (j-review-test--commit "empty")
    (let ((other (expand-file-name "other" directory))
          (frame (selected-frame)))
      (j-review-test--git "clone" "-q" directory other)
      (save-window-excursion
        (should (eq (plist-get (j-review-open :repository directory :commit "HEAD"
                                              :checkout 'historical) :status)
                    'opened))
        (let* ((entry (j-review--visible-entry frame))
               (view (j-review--entry-view entry))
               (buffers (j-review--view-buffers view)))
          (should (eq (plist-get (j-review-open :repository other :commit "HEAD"
                                                :checkout 'historical) :reason)
                      'frame-in-use))
          (should (= (hash-table-count j-review--entries) 1))
          (j-review--frame-deleted frame)
          (should-not (cl-some #'buffer-live-p buffers))
          (should-not (j-review--visible-entry frame))
          (j-review-resume)
          (should (eq (j-review--visible-entry frame) entry))
          (j-review-end))))))

(ert-deftest j-review-test-synchronized-checkout-move-and-restore ()
  (j-review-test--with-repo
    (j-review-test--write "tracked" "base\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "tracked" "first\n")
      (let ((first (j-review-test--commit "first")))
        (j-review-test--write "tracked" "tip\n")
        (let ((tip (j-review-test--commit "tip")))
          (save-window-excursion
            (should (eq (plist-get (j-review-open :repository directory
                                                 :range (concat base "..HEAD")) :status)
                        'opened))
            (unwind-protect
                (progn
                  (should (equal (j-review--head default-directory) (cons nil first)))
                  (should (eq (plist-get (j-review-open :repository directory
                                                       :range (concat base "..HEAD")) :status)
                              'resumed))
                  (j-review-hide)
                  (should (equal (j-review--head default-directory) (cons nil first)))
                  (j-review-resume)
                  (j-review-next-commit)
                  (should (equal (j-review--head default-directory) (cons nil tip)))
                  (j-review-test--git "switch" "-q" "main")
                  (should-error (j-review-previous-commit) :type 'j-review-error)
                  (should (equal (j-review--head default-directory) (cons "refs/heads/main" tip)))
                  (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
                    (j-review-resynchronize))
                  (should (equal (j-review--head default-directory) (cons nil tip)))
                  (j-review-previous-commit)
                  (should (equal (j-review--head default-directory) (cons nil first))))
              (j-review-end))
            (should (equal (j-review--head default-directory) (cons "refs/heads/main" tip)))))))))

(ert-deftest j-review-test-counted-moves ()
  (j-review-test--with-repo
    (j-review-test--write "a" "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
    (j-review-test--write "b" "b\n")
    (j-review-test--write "c" "c\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "one\n2\n3\n4\n5\n6\n7\n8\n9\nten\n")
      (j-review-test--write "b" "bee\n")
      (let ((first (j-review-test--commit "first")))
        (j-review-test--write "c" "sea\n")
        (let ((second (j-review-test--commit "second")))
          (save-window-excursion
            (should (eq (plist-get (j-review-open :repository directory :range (concat base "..HEAD")
                                                  :checkout 'historical)
                                   :status)
                        'opened))
            (let* ((session (j-review--entry-session (j-review--visible-entry (selected-frame))))
                   (shown 0)
                   (show (symbol-function 'j-review--show)))
              (unwind-protect
                  (progn
                    (cl-letf (((symbol-function 'j-review--show)
                               (lambda (&rest arguments) (setq shown (1+ shown)) (apply show arguments))))
                      (j-review-next-hunk 3))
                    (should (= shown 1))
                    (should (equal (j-review--session-position session) (j-review--make-position 1 0 0)))
                    (let (said)
                      (cl-letf (((symbol-function 'message)
                                 (lambda (format &rest arguments)
                                   (setq said (and format (apply #'format-message format arguments))))))
                        (j-review-previous-hunk 10)
                        (should (equal (j-review--session-position session)
                                       (j-review--make-position 0 0 0)))
                        (should (equal said "Moved 3 of 10: no earlier hunk in this review"))
                        (j-review-previous-hunk)
                        (should (equal said "No previous hunk in this review"))
                        (j-review-next-hunk 10)
                        (should (equal (j-review--session-position session)
                                       (j-review--make-position 1 0 0)))
                        (should (equal said "Moved 3 of 10: no further hunk in this review"))))
                    (j-review-next-hunk -2)
                    (should (equal (j-review--session-position session) (j-review--make-position 0 0 1)))
                    (j-review-previous-file)
                    (j-review-next-file 2)
                    (should (equal (j-review--session-position session) (j-review--make-position 1 0 0))))
                (j-review-end))))
          (j-review-test--write "c" "tide\n")
          (let ((third (j-review-test--commit "third"))
                (switches 0))
            (save-window-excursion
              (should (eq (plist-get (j-review-open :repository directory :range (concat base "..HEAD"))
                                     :status)
                          'opened))
              (unwind-protect
                  (let ((switch (symbol-function 'j-review--switch)))
                    (should (equal (j-review--head default-directory) (cons nil first)))
                    (cl-letf (((symbol-function 'j-review--switch)
                               (lambda (&rest arguments) (setq switches (1+ switches))
                                 (apply switch arguments))))
                      (j-review-next-commit 2))
                    (should (= switches 1))
                    (should (equal (j-review--head default-directory) (cons nil third)))
                    (should (not (equal second third))))
                (j-review-end)))))))))

(ert-deftest j-review-test-repeat-map ()
  (dolist (binding '(("n" . j-review-next-hunk) ("p" . j-review-previous-hunk)
                     ("]" . j-review-next-file) ("[" . j-review-previous-file)
                     ("}" . j-review-next-commit) ("{" . j-review-previous-commit)))
    (should (eq (keymap-lookup j-review-repeat-map (car binding)) (cdr binding)))
    (should (eq (get (cdr binding) 'repeat-map) 'j-review-repeat-map)))
  (j-review-test--with-repo
    (j-review-test--write "a" "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "one\n2\n3\n4\n5\n6\n7\n8\n9\nten\n")
      (j-review-test--write "b" "added\n")
      (j-review-test--commit "change")
      (save-window-excursion
        (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
        (let ((session (j-review--entry-session (j-review--visible-entry (selected-frame))))
              (repeat-was repeat-mode))
          (unwind-protect
              (progn
                (repeat-mode 1)
                (execute-kbd-macro (kbd "C-c r n n"))
                (should (equal (j-review--session-position session) (j-review--make-position 0 1 0)))
                (execute-kbd-macro (kbd "C-c r p"))
                (should (equal (j-review--session-position session) (j-review--make-position 0 0 1))))
            (repeat-exit)
            (repeat-mode (if repeat-was 1 -1))
            (j-review-end)))))))

(ert-deftest j-review-test-dispatch-menu ()
  (dolist (binding '(("f" . j-review-context-file) ("c" . j-review-context-commit)
                     ("r" . j-review-context-range) ("R" . j-review-refresh-context)
                     ("a" . j-review-amend) ("h" . j-review-hide) ("q" . j-review-end)
                     ("n" . j-review-next-hunk) ("{" . j-review-previous-commit)))
    (should (eq (plist-get (cdr (transient-get-suffix 'j-review--actions (car binding))) :command)
                (cdr binding))))
  (should (plist-get (cdr (transient-get-suffix 'j-review--actions "n")) :transient))
  (should-not (plist-get (cdr (transient-get-suffix 'j-review--actions "q")) :transient))
  (should (eq (keymap-lookup j-review-command-map "?") #'j-review-dispatch))
  (dolist (binding '(("o" . j-review-overview) ("e" . j-review-edit-story)
                     ("y" . j-review-copy-context)))
    (should (eq (plist-get (cdr (transient-get-suffix 'j-review--actions (car binding))) :command)
                (cdr binding))))
  (let (called)
    (cl-letf (((symbol-function 'j-review--visible-entry) (lambda (_) nil))
              ((symbol-function 'j-review) (lambda () (interactive) (setq called 'start)))
              ((symbol-function 'j-review--actions) (lambda () (interactive) (setq called 'menu))))
      (j-review-dispatch)
      (should (eq called 'start))
      (cl-letf (((symbol-function 'j-review--visible-entry) (lambda (_) 'entry)))
        (j-review-dispatch)
        (should (eq called 'menu))))))

(defun j-review-test--events-of (type events)
  "Return the events of TYPE in EVENTS, oldest first."
  (reverse (cl-remove-if-not (lambda (event) (eq (plist-get event :type) type)) events)))

(ert-deftest j-review-test-review-events ()
  (j-review-test--with-repo
    (j-review-test--write "a" "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
    (j-review-test--write "b" "b\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "a" "one\n2\n3\n4\n5\n6\n7\n8\n9\nten\n")
      (j-review-test--write "b" "bee\n")
      (let* ((first (j-review-test--commit "first"))
             (second (progn (j-review-test--write "c" "sea\n") (j-review-test--commit "second")))
             (root (car (j-review--repository directory)))
             events said
             (j-review-event-functions
              (list (lambda (_) (error "Listener broke"))
                    (lambda (event) (push event events)))))
        (save-window-excursion
          (cl-letf (((symbol-function 'message)
                     (lambda (format &rest arguments)
                       (when format (push (apply #'format-message format arguments) said)))))
            (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
            (unwind-protect
                (let ((moves (lambda () (j-review-test--events-of 'move events))))
                  (should (= (length (funcall moves)) 1))
                  (j-review-next-hunk)
                  (let ((position (plist-get (car events) :position)))
                    (should (= (length (funcall moves)) 2))
                    (should (equal (plist-get (car events) :repository-root) root))
                    (should (equal (plist-get position :commit-id) first))
                    (should (equal (plist-get position :new-path) "a"))
                    (should (= (plist-get position :hunk) 1))
                    (should (equal (plist-get position :old-lines) '(10 . 10)))
                    (should (equal (plist-get position :new-lines) '(10 . 10))))
                  (j-review-next-hunk 2)
                  (should (= (length (funcall moves)) 3))
                  (let ((position (plist-get (car events) :position)))
                    (should (equal (plist-get position :commit-id) second))
                    (should (equal (plist-get position :new-path) "c"))
                    (should-not (plist-get position :old-path))
                    (should (equal (plist-get position :old-lines) '(1 . 0)))
                    (should (equal (plist-get position :new-lines) '(1 . 1))))
                  (should (member "j-review event listener failed: Listener broke" said))
                  (j-review-hide)
                  (should (eq (plist-get (car events) :type) 'hide))
                  (j-review-resume)
                  (should (eq (plist-get (car events) :type) 'resume))
                  (should (= (length (funcall moves)) 3))
                  (j-review-open :repository directory :range (concat base "..HEAD")
                                 :checkout 'historical)
                  (should (eq (plist-get (car events) :type) 'resume))
                  (j-review-hide)
                  (j-review-open :repository directory :range (concat base "..HEAD")
                                 :checkout 'historical)
                  (should (eq (plist-get (car events) :type) 'resume))
                  (should (= (length (j-review-test--events-of 'resume events)) 2)))
              (j-review-end)
              (should (eq (plist-get (car events) :type) 'end))
              (should-not (plist-get (car events) :interactive)))))))))

(ert-deftest j-review-test-rewrite-event ()
  (j-review-test--with-magit
    (j-review-test--with-repo
      (j-review-test--write "file" "base\n")
      (let ((tip (j-review-test--commit "tip"))
            events)
        (let ((j-review-event-functions (list (lambda (event) (push event events)))))
          (save-window-excursion
            (j-review-open :repository directory :commit tip)
            (j-review-test--write "file" "changed\n")
            (magit-stage-files '("file"))
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
              (j-review-amend "main"))
            (let ((rewrite (car (j-review-test--events-of 'rewrite events))))
              (should (equal (caar (plist-get rewrite :mapping)) tip))
              (should (equal (plist-get (plist-get rewrite :position) :commit-id)
                             (plist-get rewrite :new-tip))))
            (j-review-end)))))))

(ert-deftest j-review-test-edit-event ()
  (j-review-test--with-repo
    (j-review-test--write "source.txt" "1\n2\n3\n4\n5\n6\n7\n8\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "source.txt" "one\n2\n3\n4\n5\n6\n7\n8\n")
      (j-review-test--commit "change")
      (let (events)
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD"))
          (unwind-protect
              (let ((right (j-review--view-right (j-review--entry-view (j-review--choose-entry)))))
                (with-selected-window right
                  (goto-char (point-min))
                  (let ((j-review-event-functions nil))
                    (insert "unreported\n"))
                  (let ((j-review-event-functions (list (lambda (event) (push event events)))))
                    (save-buffer)
                    (should-not (j-review-test--events-of 'edit events))
                    (forward-line 2)
                    (insert "inserted\n")
                    (forward-line 4)
                    (end-of-line)
                    (insert " x")
                    (forward-line -1)
                    (insert "y")
                    (save-buffer)
                    (save-buffer)))
                (let ((edits (j-review-test--events-of 'edit events)))
                  (should (= (length edits) 1))
                  (should (equal (plist-get (car edits) :path) "source.txt"))
                  (should (equal (plist-get (car edits) :ranges) '((4 . 4) (8 . 9))))))
            (j-review-end t)))))))

(ert-deftest j-review-test-header-functions ()
  (j-review-test--with-repo
    (j-review-test--write "a" "one\n")
    (let ((base (j-review-test--commit "base"))
          (root nil)
          (value "● 00:07 · 2 pending")
          (j-review-header-functions nil))
      (j-review-test--write "a" "two\n")
      (j-review-test--commit "change")
      (save-window-excursion
        (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
        (unwind-protect
            (let* ((header (lambda () (window-buffer (j-review--view-header
                                                      (j-review--entry-view (j-review--choose-entry))))))
                   (text (with-current-buffer (funcall header) (buffer-string))))
              (with-current-buffer (funcall header)
                (should-not header-line-format))
              (setq j-review-header-functions
                    (list (lambda (directory) (setq root directory) value)
                          (lambda (_) nil)))
              (j-review-hide)
              (j-review-resume)
              ;; Batch Emacs formats every mode line construct as "", so
              ;; evaluate the header line's `:eval' form directly.
              (with-current-buffer (funcall header)
                (should (equal (buffer-string) text))
                (should (equal header-line-format '(:eval (j-review--header-extras))))
                (should (string-match-p (regexp-quote value) (eval (cadr header-line-format) t))))
              (should (equal root (car (j-review--repository directory))))
              (setq value nil)
              (with-current-buffer (funcall header)
                (should (equal (buffer-string) text))
                (should-not (eval (cadr header-line-format) t))))
          (j-review-end))))))

;;; Comments

(defun j-review-test--batch (form &rest directories)
  "Run FORM in a fresh batch Emacs and return its exit status.
The package and DIRECTORIES are on its load path."
  (apply #'call-process (expand-file-name invocation-name invocation-directory) nil
         (get-buffer-create "*j-review batch*") nil "-Q" "--batch"
         (append (mapcan (lambda (directory) (list "-L" directory))
                         (cons (file-name-directory (locate-library "j-review")) directories))
                 (list "--eval" (prin1-to-string form)))))

(defmacro j-review-test--with-comments (&rest body)
  "Run BODY with empty comment session tables."
  (declare (indent 0))
  `(let ((j-review-comments--sessions (make-hash-table :test #'equal))
         (j-review-comments--by-directory (make-hash-table :test #'equal))
         (j-review-comments--last-buffers (make-hash-table :test #'equal))
         (j-review-comments-order 'time))
     (unwind-protect (progn ,@body)
       (dolist (buffer (buffer-list))
         (when (string-prefix-p "*j-review comment" (buffer-name buffer))
           (kill-buffer buffer))))))

(defun j-review-test--comment-fixture ()
  "Commit a review fixture in the current repository and return its base.
The first commit changes lines 1-2 of a, deletes its line 5, changes
its line 10, and changes the mode of mode.  The second commit is empty."
  (j-review-test--write "a" "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
  (j-review-test--write "mode" "mode\n")
  (prog1 (j-review-test--commit "base")
    (j-review-test--write "a" "one\ntwo\n3\n4\n6\n7\n8\n9\nten\n")
    (set-file-modes "mode" #o755)
    (j-review-test--commit "first")
    (j-review-test--commit "second")))

(defun j-review-test--session-directories ()
  "Return the saved comment session directories of the current repository."
  (let ((parent (expand-file-name ".git/j-review/sessions")))
    (and (file-directory-p parent) (directory-files parent t "\\`[0-9]"))))

(defun j-review-test--types (entries)
  "Return the types of log ENTRIES."
  (mapcar (lambda (entry) (plist-get entry :type)) entries))

(defun j-review-test--file-bytes (file)
  "Return the contents of FILE as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(ert-deftest j-review-test-optional-library-keys ()
  (should
   (equal 0 (j-review-test--batch
             '(let ((bound (lambda (key) (keymap-lookup j-review-command-map key)))
                    (menu (lambda (key) (ignore-errors (transient-get-suffix 'j-review--actions key))))
                    (step 0))
                (dolist (check
                         (list (lambda () (require 'j-review) t)
                               (lambda () (not (or (featurep 'j-review-comments)
                                                   (featurep 'j-review-narrate))))
                               (lambda () (not (cl-some bound '(";" "t" "T" "m" "M"))))
                               (lambda () (not (cl-some menu '(";" "t" "T" "m" "M"))))
                               (lambda () (eq (funcall bound "c") 'j-review-context-commit))
                               (lambda () (require 'j-review-comments) t)
                               (lambda () (eq (funcall bound ";") 'j-review-comment))
                               (lambda () (eq (funcall bound "t") 'j-review-comments-transcript))
                               (lambda () (eq (funcall bound "T") 'j-review-comments-finish))
                               (lambda () (eq (plist-get (cdr (funcall menu ";")) :command)
                                              'j-review-comment))
                               (lambda () (not (or (funcall bound "m") (funcall menu "m"))))
                               (lambda () (load "j-review-comments" nil t) t)
                               (lambda ()
                                 (let ((layout (prin1-to-string
                                                (get 'j-review--actions 'transient--layout))))
                                   (= 1 (cl-loop with start = 0
                                                 while (string-match "j-review-comments-finish"
                                                                     layout start)
                                                 count t
                                                 do (setq start (match-end 0))))))
                               (lambda () (let ((exec-path nil)) (require 'j-review-narrate)) t)
                               (lambda () (eq (funcall bound "m") 'j-review-narrate-talk))
                               (lambda () (eq (funcall bound "M") 'j-review-narrate-stop))
                               (lambda () (eq (plist-get (cdr (funcall menu "m")) :command)
                                              'j-review-narrate-talk))
                               (lambda () (eq (plist-get (cdr (funcall menu "M")) :command)
                                              'j-review-narrate-stop))
                               (lambda () (eq (funcall bound ";") 'j-review-comment))))
                  (setq step (1+ step))
                  (unless (ignore-errors (funcall check))
                    (kill-emacs step)))
                (kill-emacs 0))))))

(ert-deftest j-review-test-comments-session-lifecycle ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (j-review-next-hunk)
          (j-review-hide)
          (j-review-resume)
          (j-review-end))
        (should-not (file-exists-p ".git/j-review"))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (progn
                (j-review-comments-add 'typed :body '(:text "one"))
                (j-review-hide)
                (j-review-resume)
                (j-review-comments-add 'typed :body '(:text "two"))
                (let* ((directories (j-review-test--session-directories))
                       (log (j-review-comments--log-file (car directories))))
                  (should (= (length directories) 1))
                  (should (equal (j-review-test--types (j-review-comments--read-log (car directories)))
                                 '(session comment comment)))
                  (let ((coding-system-for-write 'utf-8-unix))
                    (write-region "(:type comment :id 9 :time 1.0 :body (:te" nil log 'append 'silent))
                  (should (equal (j-review-test--types (j-review-comments--read-log (car directories)))
                                 '(session comment comment)))
                  (should (equal (plist-get (car (j-review-comments--read-log (car directories)))
                                            :repository)
                                 (car (j-review--repository directory))))))
            (j-review-end)))))))

(ert-deftest j-review-test-comment-anchors ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let* ((entry (j-review--visible-entry (selected-frame)))
                     (view (j-review--entry-view entry))
                     (first (j-review-test--git "rev-parse" "HEAD~1"))
                     (anchor (j-review-comments-anchor)))
                (should (eq (plist-get anchor :kind) 'hunk))
                (should (equal (plist-get anchor :commit-id) first))
                (should (equal (plist-get anchor :subject) "first"))
                (should (equal (plist-get anchor :new-path) "a"))
                (should (equal (list (plist-get anchor :side) (plist-get anchor :start)
                                     (plist-get anchor :end) (plist-get anchor :excerpt))
                               '(new 1 2 "one\ntwo")))
                (let ((j-review-comments-excerpt-lines 1))
                  (let ((capped (j-review-comments-anchor)))
                    (should (equal (plist-get capped :excerpt) "one"))
                    (should (= (plist-get capped :omitted) 1))))
                (j-review-next-hunk)
                (let ((deletion (j-review-comments-anchor)))
                  (should (equal (list (plist-get deletion :side) (plist-get deletion :start)
                                       (plist-get deletion :end) (plist-get deletion :excerpt))
                                 '(old 5 5 "5"))))
                (with-selected-window (j-review--view-right view)
                  (goto-char (point-min))
                  (forward-line 2)
                  (set-mark (point))
                  (forward-line 2)
                  (activate-mark)
                  (let ((selected (j-review-comments-anchor)))
                    (should (eq (plist-get selected :kind) 'selection))
                    (should (equal (list (plist-get selected :side) (plist-get selected :start)
                                         (plist-get selected :end) (plist-get selected :excerpt))
                                   '(new 3 4 "3\n4"))))
                  (deactivate-mark))
                (with-selected-window (j-review--view-left view)
                  (goto-char (point-min))
                  (set-mark (point))
                  (forward-line 1)
                  (end-of-line)
                  (activate-mark)
                  (should (equal (plist-get (j-review-comments-anchor) :side) 'old))
                  (should (equal (plist-get (j-review-comments-anchor) :excerpt) "1\n2"))
                  (deactivate-mark))
                (j-review-next-file)
                (let ((file (j-review-comments-anchor)))
                  (should (eq (plist-get file :kind) 'file))
                  (should (equal (plist-get file :new-path) "mode"))
                  (should-not (plist-get file :excerpt)))
                (j-review-next-commit)
                (let ((commit (j-review-comments-anchor)))
                  (should (eq (plist-get commit :kind) 'commit))
                  (should (equal (plist-get commit :subject) "second"))
                  (should-not (plist-get commit :new-path))
                  (should-not (plist-get commit :excerpt))))
            (j-review-end)))))))

(ert-deftest j-review-test-comments-interface ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let* ((root (car (j-review--repository directory)))
                     (render (lambda () (j-review-comments-render
                                         (j-review-comments-session-entries root) 'time)))
                     (heard (j-review-comments-add 'voice))
                     (failed (j-review-comments-add 'voice :body '(:pending))))
                (should (string-match-p "_Pending._" (funcall render)))
                (j-review-comments-resolve heard '(:text "Heard this."))
                (should (string-match-p "Spoken comment[^#]*Heard this\\." (funcall render)))
                (j-review-comments-resolve failed '(:failed "engine broke"))
                (should (string-match-p "_Failed: engine broke_" (funcall render)))
                (should-not (string-match-p "_Pending._" (funcall render)))
                (let* ((before (float-time))
                       (logged (j-review-comments-log 'note '(:summary "Looked around"))))
                  (should (eq (plist-get logged :type) 'note))
                  (should (<= before (plist-get logged :time) (float-time)))
                  (should (eq (car (last (j-review-comments-session-entries root))) logged)))
                (should (string-match-p "^- [0-9:]+ Looked around$" (funcall render)))
                (should-error (j-review-comments-resolve heard '(:words "x")))
                (should-error (j-review-comments-resolve '("/nowhere/" . 1) '(:text "x"))
                              :type 'user-error))
            (j-review-end)))))))

(ert-deftest j-review-test-comments-follow-rewrites ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let* ((root (car (j-review--repository directory)))
                     (first (j-review-test--git "rev-parse" "HEAD~1"))
                     (amended (make-string 40 ?b))
                     (again (make-string 40 ?c)))
                (j-review-comments-add 'typed :body '(:text "Before the amends."))
                (dolist (mapping (list (list (cons first amended)) (list (cons amended again))))
                  (j-review-comments--on-event
                   (list :type 'rewrite :repository-root root :branch "refs/heads/main"
                         :mapping mapping)))
                (let ((entries (j-review-comments-session-entries root)))
                  (should (equal (j-review-test--types entries) '(session comment rewrite rewrite)))
                  (should (string-match-p
                           (format "Commit `%s` first (originally `%s`)"
                                   (substring again 0 10) (substring first 0 10))
                           (j-review-comments-render entries 'time)))))
            (j-review-end)))))))

(ert-deftest j-review-test-typed-comment-buffer ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture)))
        (should-error (j-review-comment) :type 'user-error)
        (should-not (get-buffer "*j-review comment*"))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let ((root (car (j-review--repository directory)))
                    (opened (float-time)))
                (let ((draft (save-window-excursion (j-review-comment))))
                  (with-current-buffer draft
                    (should j-review-comment-mode)
                    (should (string-match-p (concat "Comment on "
                                                    (substring (j-review-test--git "rev-parse" "HEAD~1") 0 10)
                                                    " a lines 1-2")
                                            header-line-format))
                    (insert "Rename this.\n"))
                  (let ((another (j-review-comment)))
                    (should-not (eq draft another))
                    (should (string-empty-p (buffer-string)))
                    (j-review-comment-cancel))
                  (pop-to-buffer draft)
                  (j-review-comment-save))
                (should-not (get-buffer-window "*j-review comment*"))
                (let ((comments (j-review-comments--fold (j-review-comments-session-entries root))))
                  (should (= (length comments) 1))
                  (should (eq (plist-get (car comments) :source) 'typed))
                  (should (equal (plist-get (car comments) :body) '(:text "Rename this.")))
                  (should (<= opened (plist-get (car comments) :time)))
                  (should (equal (plist-get (plist-get (car comments) :anchor) :start) 1)))
                (j-review-comment)
                (with-current-buffer "*j-review comment*"
                  (insert "Never mind.")
                  (j-review-comment-cancel))
                (should (= (length (j-review-comments-session-entries root)) 2)))
            (j-review-end)))))))

(ert-deftest j-review-test-edit-and-delete-comments ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let ((root (car (j-review--repository directory)))
                    edit-prompt)
                (j-review-comments-add 'typed :body '(:text "On the first hunk."))
                (j-review-next-hunk)
                (j-review-comments-add 'typed :body '(:text "On the deletion."))
                (j-review-comments-add 'voice)
                (j-review-test--with-prompts (lambda (_prompt _candidates default) default)
                  (j-review-comment-edit)
                  (setq edit-prompt (car prompts)))
                (should (string-match-p "On the deletion" (car (nth 1 edit-prompt))))
                (should (= (length (nth 1 edit-prompt)) 2))
                (with-current-buffer "*j-review comment*"
                  (should (equal (buffer-string) "On the deletion."))
                  (should (string-match-p "Edit comment" header-line-format))
                  (erase-buffer)
                  (insert "Restore line 5.")
                  (j-review-comment-save))
                (let ((comments (j-review-comments--fold (j-review-comments-session-entries root))))
                  (should (equal (plist-get (nth 1 comments) :body) '(:text "Restore line 5."))))
                (should (string-match-p "Restore line 5\\."
                                        (j-review-comments-render (j-review-comments-session-entries root)
                                                                  'time)))
                (j-review-previous-hunk)
                (j-review-test--with-prompts (lambda (_prompt _candidates default) default)
                  (j-review-comment-delete))
                (let ((entries (j-review-comments-session-entries root)))
                  (should (equal (j-review-test--types entries)
                                 '(session comment comment comment comment-edit comment-delete)))
                  (should (equal (mapcar (lambda (comment) (plist-get comment :id))
                                         (j-review-comments--fold entries))
                                 '(2 3)))
                  (should-not (string-match-p "On the first hunk"
                                              (j-review-comments-render entries 'time)))))
            (j-review-end)))))))

(defconst j-review-test--render-entries
  (let ((later (list :kind 'hunk :commit-index 0 :commit-id "aaaaaaaaaaaa" :subject "first"
                     :file-index 1 :old-path "b.el" :new-path "b.el" :hunk 0 :hunk-count 2
                     :side 'new :start 3 :end 4 :excerpt "(b)\n```(c)" :omitted 2))
        (earlier (list :kind 'selection :commit-index 0 :commit-id "aaaaaaaaaaaa" :subject "first"
                       :file-index 0 :old-path "a.el" :new-path "a.el" :hunk nil :hunk-count 1
                       :side 'old :start 7 :end 7 :excerpt "(a)" :omitted 0))
        (commit (list :kind 'commit :commit-index 1 :commit-id "cccccccccccc" :subject "second")))
    (list (list :type 'session :version 1 :time 1000.0 :repository "/repo/"
                :selection '(:kind range :labels ("main" "HEAD") :commit-count 2))
          (list :type 'comment :id 1 :time 1010.0 :source 'typed :anchor later
                :body '(:text "Later file first."))
          (list :type 'move :time 1015.0 :summary "Moved" :anchor earlier)
          (list :type 'comment :id 2 :time 1020.0 :source 'voice :anchor earlier :body '(:pending))
          (list :type 'rewrite :time 1025.0 :mapping '(("aaaaaaaaaaaa" . "bbbbbbbbbbbb")))
          (list :type 'comment-resolve :id 2 :time 1030.0 :body '(:text "Earlier file."))
          (list :type 'comment :id 3 :time 1040.0 :source 'voice :anchor commit
                :body '(:failed "exit 1"))
          (list :type 'clip :time 1041.0 :id 3)))
  "Fixed log entries for rendering tests.")

(ert-deftest j-review-test-render-transcript ()
  (let* ((clock (lambda (time) (format-time-string "%H:%M:%S" time)))
         (header (lambda (order)
                   (concat "# Review comments\n\n- Repository: `/repo/`\n"
                           "- Reviewed: range `main..HEAD`, 2 commits\n"
                           "- Started: " (format-time-string "%Y-%m-%d %H:%M:%S %z" 1000.0) "\n"
                           "- Order: " order "\n\n")))
         (later-location "Commit `bbbbbbbbbb` first (originally `aaaaaaaaaa`), `b.el`, lines 3-4, hunk 1 of 2")
         (earlier-location "Commit `bbbbbbbbbb` first (originally `aaaaaaaaaa`), `a.el`, selected old line 7"))
    (should (equal (j-review-comments-render j-review-test--render-entries 'time)
                   (concat (funcall header "time")
                           "## Typed comment · " (funcall clock 1010.0) "\n\n"
                           later-location "\n\n"
                           "````\n(b)\n```(c)\n````\n\n(2 more lines)\n\n"
                           "Later file first.\n\n"
                           "- " (funcall clock 1015.0) " Moved: " earlier-location "\n\n"
                           "## Spoken comment · " (funcall clock 1020.0) "\n\n"
                           earlier-location "\n\n"
                           "```\n(a)\n```\n\n"
                           "Earlier file.\n\n"
                           "## Spoken comment · " (funcall clock 1040.0) "\n\n"
                           "Commit `cccccccccc` second\n\n"
                           "_Failed: exit 1_\n")))
    (should (equal (j-review-comments-render j-review-test--render-entries 'location)
                   (concat (funcall header "location")
                           "## Commit `bbbbbbbbbb` first (originally `aaaaaaaaaa`)\n\n"
                           "### `a.el`\n\n"
                           "#### Selected old line 7 · Spoken comment · " (funcall clock 1020.0) "\n\n"
                           "```\n(a)\n```\n\n"
                           "Earlier file.\n\n"
                           "### `b.el`\n\n"
                           "#### Lines 3-4, hunk 1 of 2 · Typed comment · " (funcall clock 1010.0) "\n\n"
                           "````\n(b)\n```(c)\n````\n\n(2 more lines)\n\n"
                           "Later file first.\n\n"
                           "## Commit `cccccccccc` second\n\n"
                           "#### Commit · Spoken comment · " (funcall clock 1040.0) "\n\n"
                           "_Failed: exit 1_\n")))
    (should (string-match-p "\nNo comments\\.\n\\'"
                            (j-review-comments-render (list (car j-review-test--render-entries)) 'time)))
    (should (string-match-p "Replaced\\."
                            (j-review-comments-render j-review-test--render-entries 'time
                                                      '((3 . (:text "Replaced."))))))))

(ert-deftest j-review-test-transcript-buffer ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture))
            (kill-ring nil))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let ((root (car (j-review--repository directory))))
                (should-error (j-review-comments-transcript) :type 'user-error)
                (should-error (j-review-comments-finish) :type 'user-error)
                (let ((pending (j-review-comments-add 'voice))
                      (live (save-window-excursion (j-review-comments-transcript))))
                  (with-current-buffer live
                    (should buffer-read-only)
                    (should j-review-comments-transcript-mode)
                    (should (string-match-p "_Pending._" (buffer-string))))
                  (j-review-comments-add 'typed :body '(:text "A first commnet."))
                  (with-current-buffer live
                    (should (string-match-p "A first commnet\\." (buffer-string))))
                  (j-review-test--with-prompts (lambda (&rest _) "location")
                    (save-window-excursion (j-review-comments-transcript t)))
                  (with-current-buffer live
                    (should (string-match-p "Order: location" (buffer-string))))
                  (let* ((log (j-review-comments--log-file (car (j-review-test--session-directories))))
                         (finished (save-window-excursion (j-review-comments-finish))))
                    (should (eq finished live))
                    (with-current-buffer finished
                      (should-not buffer-read-only)
                      (goto-char (point-min))
                      (search-forward "commnet")
                      (replace-match "comment"))
                    (j-review-comments-resolve pending '(:text "Late transcription."))
                    (let ((reopened (save-window-excursion
                                      (j-review-comments-reopen (file-name-directory log) 'time))))
                      (should-not (eq reopened finished))
                      (with-current-buffer reopened
                        (should (string-match-p "A first commnet\\." (buffer-string)))
                        (should (string-match-p "Late transcription\\." (buffer-string)))))
                    (should (buffer-modified-p finished))
                    (should (equal (j-review-test--types
                                    (j-review-comments--read-log (file-name-directory log)))
                                   '(session comment comment finish comment-resolve)))
                    (j-review-comments-add 'typed :body '(:text "In a new session."))
                    (should (= (length (j-review-test--session-directories)) 2))
                    (should-not (member 'comment (nthcdr 3 (j-review-test--types
                                                            (j-review-comments--read-log
                                                             (file-name-directory log))))))
                    (with-current-buffer finished
                      (should (string-match-p "A first comment\\." (buffer-string)))
                      (should-not (string-match-p "Late transcription\\|new session" (buffer-string)))
                      (j-review-comments-copy)
                      (should (equal (car kill-ring) (buffer-string)))
                      (let ((file (make-temp-file "j-review-transcript-" nil ".md")))
                        (unwind-protect
                            (progn
                              (j-review-comments-save file)
                              (should (equal (with-temp-buffer
                                               (insert-file-contents file)
                                               (buffer-string))
                                             (buffer-string))))
                          (delete-file file))))
                    (should (string-match-p "Late transcription\\."
                                            (j-review-comments-render
                                             (j-review-comments--read-log (file-name-directory log))
                                             'time)))
                    (should (gethash root j-review-comments--sessions)))))
            (j-review-end)))))))

(ert-deftest j-review-test-reopen-saved-session ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (j-review-comments-add 'typed :body '(:text "Kept after gc."))
          (j-review-end))
        (j-review-test--git "reset" "-q" "--hard" base)
        (j-review-test--git "reflog" "expire" "--expire=now" "--all")
        (j-review-test--git "gc" "-q" "--prune=now")
        (should-not (equal 0 (car (j-review--git default-directory "cat-file" "-e" "HEAD@{1}"))))
        (let* ((saved (car (j-review-test--session-directories)))
               (log (j-review-comments--log-file saved))
               (bytes (j-review-test--file-bytes log)))
          (dolist (order '(time location))
            (with-current-buffer (save-window-excursion (j-review-comments-reopen saved order))
              (should-not buffer-read-only)
              (should (string-match-p "Kept after gc\\." (buffer-string)))
              (should (string-match-p "```\none\ntwo\n```" (buffer-string)))
              (should (string-match-p (format "Order: %s" order) (buffer-string)))))
          (j-review-test--with-prompts (lambda (_prompt candidates _default) (car candidates))
            (save-window-excursion (call-interactively #'j-review-comments-reopen)))
          (should (equal (j-review-test--file-bytes log) bytes)))))))

(ert-deftest j-review-test-comments-at-review-end ()
  (j-review-test--with-repo
    (j-review-test--with-comments
      (let* ((base (j-review-test--comment-fixture))
             (root (car (j-review--repository directory)))
             (review (lambda (body)
                       (save-window-excursion
                         (j-review-open :repository directory :range (concat base "..HEAD")
                                        :checkout 'historical)
                         (funcall body))))
             (end-interactively (lambda (answer)
                                  (cl-letf (((symbol-function 'called-interactively-p) (lambda (_) t))
                                            ((symbol-function 'y-or-n-p) (lambda (_) answer)))
                                    (j-review-end))))
             (timer-list timer-list))
        (funcall review (lambda ()
                          (j-review-comments-add 'typed :body '(:text "Yes please."))
                          (funcall end-interactively t)))
        (let ((buffer (gethash root j-review-comments--last-buffers)))
          (should (buffer-live-p buffer))
          (with-current-buffer buffer
            (should-not buffer-read-only)
            (should (string-match-p "Yes please\\." (buffer-string)))))
        (should-not (gethash root j-review-comments--sessions))
        (clrhash j-review-comments--last-buffers)
        (funcall review (lambda ()
                          (j-review-comments-add 'typed :body '(:text "Not now."))
                          (funcall end-interactively nil)))
        (should-not (gethash root j-review-comments--last-buffers))
        (should-not (gethash root j-review-comments--sessions))
        (should (= (length (j-review-test--session-directories)) 2))
        (funcall review (lambda ()
                          (j-review-comments-log 'note '(:summary "No comments here"))
                          (cl-letf (((symbol-function 'called-interactively-p) (lambda (_) t))
                                    ((symbol-function 'y-or-n-p) (lambda (_) (error "Asked"))))
                            (j-review-end))))
        (should-not (gethash root j-review-comments--sessions))
        (funcall review (lambda ()
                          (j-review-comments-add 'typed :body '(:text "Batch end."))
                          (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (error "Asked"))))
                            (j-review-end))))
        (should-not (gethash root j-review-comments--sessions))
        (should (= (length (j-review-test--session-directories)) 4))))))

;;; Narration

(defvar j-review-test--engine-calls nil
  "Calls of the deferred test engine as (FILE . CALLBACK), newest first.")

(defun j-review-test--script (directory name body)
  "Write an executable shell script NAME with BODY in DIRECTORY.
Return its path."
  (let ((file (expand-file-name name directory)))
    (with-temp-file file
      (insert "#!/bin/sh\n" body))
    (set-file-modes file #o755)
    file))

(defun j-review-test--wait-for (predicate)
  "Wait up to five seconds for PREDICATE to return non-nil, and return it."
  (let ((deadline (+ (float-time) 5)))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.02))
    (funcall predicate)))

(defmacro j-review-test--with-narration (&rest body)
  "Run BODY with fresh narration and comment state and a fake recorder.
The recorder writes RIFF, appends done on SIGINT, and exits.  The
`deferred' engine records its calls in `j-review-test--engine-calls'
and is selected.  Bind `scripts' to a temporary directory for scripts."
  (declare (indent 0))
  `(let* ((scripts (make-temp-file "j-review-scripts-" t))
          (j-review-narrate--narrations (make-hash-table :test #'equal))
          (j-review-narrate--queue nil)
          (j-review-narrate--current nil)
          (j-review-narrate--timer nil)
          (j-review-narrate--engines j-review-narrate--engines)
          (j-review-test--engine-calls nil)
          (j-review-narrate-engine 'deferred)
          (j-review-narrate-record-command
           (list (j-review-test--script
                  scripts "recorder"
                  "trap 'printf done >> \"$1\"; exit 0' INT\nprintf RIFF > \"$1\"\nwhile :; do sleep 0.02; done\n")
                 "%f")))
     (j-review-narrate-register-engine 'deferred "Deferred test engine"
                                       (lambda (file callback)
                                         (push (cons file callback) j-review-test--engine-calls)
                                         nil))
     (unwind-protect
         (j-review-test--with-comments ,@body)
       (maphash (lambda (_root narration)
                  (when-let* ((recorder (j-review-narrate--narration-recorder narration)))
                    (delete-process recorder)))
                j-review-narrate--narrations)
       (when j-review-narrate--timer
         (cancel-timer j-review-narrate--timer))
       (remove-hook 'window-buffer-change-functions #'j-review-narrate--window-change)
       (delete-directory scripts t))))

(defun j-review-test--recording-p (narration)
  "Return non-nil once NARRATION's recorder has written audio."
  (let ((file (j-review-narrate--narration-file narration)))
    (and (j-review-narrate--narration-recorder narration) file
         (file-attribute-size (file-attributes file))
         (> (file-attribute-size (file-attributes file)) 0))))

(defun j-review-test--record-clip (root)
  "Record one short clip in the review at ROOT and return its narration."
  (j-review-narrate-talk)
  (let ((narration (gethash root j-review-narrate--narrations)))
    (should (j-review-test--wait-for (lambda () (j-review-test--recording-p narration))))
    (j-review-narrate-talk)
    narration))

(defun j-review-test--last-entry (root type)
  "Return the last entry of TYPE in the session of the review at ROOT."
  (car (last (cl-remove-if-not (lambda (entry) (eq (plist-get entry :type) type))
                               (j-review-comments-session-entries root)))))

(defun j-review-test--voice-comments (root)
  "Return the folded spoken comments of the review at ROOT."
  (cl-remove-if-not (lambda (comment) (eq (plist-get comment :source) 'voice))
                    (j-review-comments--fold (j-review-comments-session-entries root))))

(ert-deftest j-review-test-narration-lifecycle ()
  (j-review-test--with-repo
    (j-review-test--with-narration
      (let ((base (j-review-test--comment-fixture)))
        (should-error (j-review-narrate-talk) :type 'user-error)
        (should-error (j-review-narrate-start) :type 'user-error)
        (should-error (j-review-narrate-stop) :type 'user-error)
        (should (zerop (hash-table-count j-review-narrate--narrations)))
        (should-not (j-review-test--session-directories))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let* ((root (car (j-review--repository directory)))
                     (narration (progn (j-review-narrate-start)
                                       (gethash root j-review-narrate--narrations))))
                (should narration)
                (j-review-narrate-start)
                (should (eq (gethash root j-review-narrate--narrations) narration))
                (j-review-comments-add 'typed :body '(:text "Typed while narrating."))
                (j-review-narrate-talk)
                (should (j-review-test--wait-for (lambda () (j-review-test--recording-p narration))))
                (j-review-next-hunk)
                (j-review-narrate-talk)
                (should-not (j-review-narrate--narration-recorder narration))
                (should (= (length j-review-test--engine-calls) 1))
                (funcall (cdar j-review-test--engine-calls) '(:text " Spoken while narrating. "))
                (let* ((session-directory (j-review-comments-directory root))
                       (entries (j-review-comments-session-entries root))
                       (voice (car (j-review-test--voice-comments root)))
                       (clip (j-review-test--last-entry root 'clip)))
                  (should (equal (plist-get voice :body) '(:text "Spoken while narrating.")))
                  (should (equal (plist-get (plist-get voice :anchor) :hunk) 0))
                  (should (equal (plist-get clip :id) (plist-get voice :id)))
                  (should (equal (plist-get clip :file) "clip-001.wav"))
                  (should (equal (plist-get clip :start) (plist-get voice :time)))
                  (should (> (plist-get clip :length) 0))
                  (should (equal (j-review-test--file-bytes
                                  (expand-file-name "clip-001.wav" session-directory))
                                 "RIFFdone"))
                  (should (equal (j-review-narrate--read-result
                                  (expand-file-name "clip-001.deferred.eld" session-directory))
                                 '(:text " Spoken while narrating. ")))
                  (should (equal (plist-get (plist-get (j-review-test--last-entry root 'move) :anchor)
                                            :hunk)
                                 1))
                  (let ((text (j-review-comments-render entries 'time)))
                    (should (string-match-p "Started narrating" text))
                    (should (string-match-p "Typed while narrating\\." text))
                    (should (string-match-p "Spoken comment · .*\n\n.*\n\n```\none\ntwo\n```\n\nSpoken while narrating\\." text))))
                (j-review-narrate-stop)
                (should-not (gethash root j-review-narrate--narrations))
                (should (gethash root j-review-comments--sessions))
                (should (eq (plist-get (car (last (j-review-comments-session-entries root))) :type)
                            'narrate-stop))
                (should-error (j-review-narrate-stop) :type 'user-error))
            (j-review-end)))))))

(ert-deftest j-review-test-narration-recorder-failures ()
  (j-review-test--with-repo
    (j-review-test--with-narration
      (let ((base (j-review-test--comment-fixture))
            messages)
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let ((root (car (j-review--repository directory))))
                (let* ((j-review-narrate-record-command '("j-review-no-such-recorder" "%f"))
                       (failure (should-error (j-review-narrate-talk) :type 'user-error)))
                  (should (string-match-p "j-review-no-such-recorder was not found" (cadr failure)))
                  (should (string-match-p "Microphone" (cadr failure))))
                (should-not (gethash root j-review-narrate--narrations))
                (let ((j-review-narrate-record-command
                       (list (j-review-test--script scripts "broken"
                                                    "echo 'no input device' >&2\nexit 1\n")
                             "%f")))
                  (cl-letf (((symbol-function 'message)
                             (lambda (format &rest arguments)
                               (when format (push (apply #'format-message format arguments) messages)))))
                    (j-review-narrate-talk)
                    (let ((narration (gethash root j-review-narrate--narrations)))
                      (should (j-review-test--wait-for
                               (lambda () (not (j-review-narrate--narration-recorder narration))))))))
                (should (cl-some (lambda (message)
                                   (string-match-p "status 1: no input device.*Microphone" message))
                                 messages))
                (should-not j-review-narrate--timer)
                (should-not (j-review-test--voice-comments root))
                (should-not (directory-files (j-review-comments-directory root) nil "\\.wav\\'")))
            (j-review-end)))))))

(ert-deftest j-review-test-narration-transcription-queue ()
  (j-review-test--with-repo
    (j-review-test--with-narration
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let* ((root (car (j-review--repository directory)))
                     (session (j-review--entry-session (j-review--visible-entry (selected-frame))))
                     (narration (progn (j-review-test--record-clip root)
                                       (j-review-test--record-clip root))))
                (should (= (length j-review-test--engine-calls) 1))
                (should (string-suffix-p "/clip-001.wav" (caar j-review-test--engine-calls)))
                (should (= (j-review-narrate--narration-pending narration) 2))
                (should (equal (j-review-narrate--header root) "Narrating · 2 pending"))
                (j-review-next-hunk)
                (should (equal (j-review--session-position session) (j-review--make-position 0 0 1)))
                (funcall (cdar j-review-test--engine-calls) '(:error "engine broke"))
                (should (= (length j-review-test--engine-calls) 2))
                (should (string-suffix-p "/clip-002.wav" (caar j-review-test--engine-calls)))
                (funcall (cdar j-review-test--engine-calls) '(:segments ((0.0 1.0 " Second clip."))))
                (should (zerop (j-review-narrate--narration-pending narration)))
                (should (equal (mapcar (lambda (comment) (plist-get comment :body))
                                       (j-review-test--voice-comments root))
                               '((:failed "engine broke") (:segments ((0.0 1.0 " Second clip."))))))
                (should (equal (j-review-narrate--read-result
                                (expand-file-name "clip-001.deferred.eld" (j-review-comments-directory root)))
                               '(:error "engine broke")))
                (let ((text (j-review-comments-render (j-review-comments-session-entries root) 'time)))
                  (should (string-match-p "_Failed: engine broke_" text))
                  (should (string-match-p "\n\nSecond clip\\.\n" text)))
                (j-review-narrate-retry)
                (should (= (length j-review-test--engine-calls) 3))
                (should (string-suffix-p "/clip-001.wav" (caar j-review-test--engine-calls)))
                (should (equal (plist-get (car (j-review-test--voice-comments root)) :body) '(:pending)))
                (funcall (cdar j-review-test--engine-calls) '(:text "First clip."))
                (should (equal (plist-get (car (j-review-test--voice-comments root)) :body)
                               '(:text "First clip.")))
                (should-error (j-review-narrate-retry) :type 'user-error)
                (let ((j-review-narrate-engine 'broken))
                  (j-review-narrate-register-engine 'broken "Broken" (lambda (_file _callback)
                                                                       (error "No model")))
                  (j-review-test--record-clip root))
                (should (equal (plist-get (car (last (j-review-test--voice-comments root))) :body)
                               '(:failed "No model")))
                (should-not j-review-narrate--current))
            (j-review-end)))))))

(defun j-review-test--shell-result (command &optional file)
  "Return the shell engine's result for COMMAND on audio FILE."
  (let ((j-review-narrate-shell-command command)
        result)
    (j-review-narrate--shell-engine (or file "/tmp/clip.wav") (lambda (value) (setq result value)))
    (j-review-test--wait-for (lambda () result))))

(ert-deftest j-review-test-narration-shell-engine ()
  (let ((scripts (make-temp-file "j-review-scripts-" t)))
    (unwind-protect
        (progn
          (should (string-match-p "j-review-narrate-shell-command"
                                  (plist-get (j-review-test--shell-result nil) :error)))
          (should (equal (j-review-test--shell-result
                          (list (j-review-test--script
                                 scripts "whisper-cpp"
                                 "cat > \"$2.json\" <<'EOF'
{\"transcription\": [{\"offsets\": {\"from\": 0, \"to\": 1500}, \"text\": \" Hello\"},
                     {\"offsets\": {\"from\": 1500, \"to\": 3000}, \"text\": \" there.\"},
                     {\"offsets\": {\"from\": 3000, \"to\": 3100}, \"text\": \" \"}]}
EOF
echo ignored
")
                                "%f" "%o"))
                         '(:segments ((0.0 1.5 "Hello") (1.5 3.0 "there.")))))
          (should (equal (j-review-test--shell-result
                          (list (j-review-test--script
                                 scripts "openai"
                                 "cat <<'EOF'
{\"text\": \" Hi all.\", \"segments\": [{\"start\": 0, \"end\": 2.5, \"text\": \" Hi all.\"}]}
EOF
")))
                         '(:segments ((0.0 2.5 "Hi all.")))))
          (should (equal (j-review-test--shell-result
                          (list (j-review-test--script scripts "text-file"
                                                       "printf ' Plain words.\\n' > \"$1.txt\"\n")
                                "%o"))
                         '(:text "Plain words.")))
          (should (equal (j-review-test--shell-result
                          (list (j-review-test--script scripts "stdout" "echo \"read $1\"\n")
                                "--file=%f"))
                         '(:text "read --file=/tmp/clip.wav")))
          (should (equal (j-review-test--shell-result
                          (list (j-review-test--script scripts "braces" "echo '{not json'\n")))
                         '(:text "{not json")))
          (let ((result (j-review-test--shell-result
                         (list (j-review-test--script scripts "failing"
                                                      "echo 'loading' >&2\necho 'model missing' >&2\nexit 3\n")))))
            (should (string-match-p "failing exited with status 3: loading  model missing\\'"
                                    (plist-get result :error))))
          (should (plist-get (j-review-test--shell-result '("j-review-no-such-transcriber" "%f")) :error)))
      (delete-directory scripts t))))

(defun j-review-test--anchor (hunk start end)
  "Return a hunk anchor for test logs."
  (list :kind 'hunk :side 'new :start start :end end :excerpt (format "line %d" start) :omitted 0
        :commit-index 0 :commit-id "0123456789abcdef" :subject "Change" :file-index 0
        :old-path "a" :new-path "a" :hunk hunk :hunk-count 2))

(ert-deftest j-review-test-narration-splits-clips-at-moves ()
  (let* ((first (j-review-test--anchor 0 1 2))
         (second (j-review-test--anchor 1 9 9))
         (base (list (list :type 'session :version 1 :time 1000.0 :repository "/repo/"
                           :selection '(:kind commit :labels ("0123456789") :commit-count 1))
                     (list :type 'comment :id 1 :time 1010.0 :source 'voice :anchor first
                           :body '(:pending))
                     (list :type 'move :time 1013.0 :summary "Moved" :anchor second)
                     (list :type 'clip :id 1 :clip 1 :file "clip-001.wav" :start 1010.0 :length 6.0)
                     (list :type 'move :time 1030.0 :summary "Moved" :anchor first)))
         (segmented (append base (list (list :type 'comment-resolve :id 1 :time 1020.0
                                             :body '(:segments ((0.0 2.0 " This rename")
                                                                (2.0 2.9 " is fine.")
                                                                (3.5 5.0 " This check is wrong.")))))))
         (plain (append base (list (list :type 'comment-resolve :id 1 :time 1020.0
                                         :body '(:text "All of it."))))))
    (let ((pieces (j-review-narrate--pieces (car (j-review-comments--fold segmented)) segmented)))
      (should (equal (mapcar (lambda (piece) (plist-get piece :text)) pieces)
                     '("This rename is fine." "This check is wrong.")))
      (should (equal (mapcar (lambda (piece) (plist-get (plist-get piece :anchor) :hunk)) pieces)
                     '(0 1)))
      (should (equal (mapcar (lambda (piece) (plist-get piece :time)) pieces) '(1010.0 1013.5))))
    (let ((text (j-review-comments-render segmented 'location)))
      (should (string-match-p "#### Lines 1-2, hunk 1 of 2 · Spoken comment · [0-9:]+\n\n```\nline 1\n```\n\nThis rename is fine\\.\n"
                              text))
      (should (string-match-p "#### Line 9, hunk 2 of 2 · Spoken comment · [0-9:]+\n\n```\nline 9\n```\n\nThis check is wrong\\.\n"
                              text)))
    (let ((text (j-review-comments-render plain 'location)))
      (should (string-match-p "All of it\\.\n\n- [0-9:]+ moved to Commit `0123456789` Change, `a`, line 9, hunk 2 of 2\n"
                              text))
      (should-not (string-match-p "1030" text))
      (should-not (string-match-p "#### Line 9" text)))
    (let ((text (j-review-comments-render plain 'time)))
      (should (string-match-p "All of it\\.\n\n- [0-9:]+ Moved: Commit `0123456789` Change, `a`, line 9"
                              text)))))

(ert-deftest j-review-test-narration-transcribe-saved-session ()
  (j-review-test--with-narration
    (let* ((session (make-temp-file "j-review-session-" t))
           (log (expand-file-name "events.eld" session))
           (audio (expand-file-name "clip-001.wav" session))
           (first (expand-file-name "clip-001.deferred.eld" session))
           (second (expand-file-name "clip-001.second.eld" session)))
      (unwind-protect
          (progn
            (with-temp-file log
              (dolist (entry (list (list :type 'session :version 1 :time 1000.0 :repository "/repo/"
                                         :selection '(:kind commit :labels ("0123456789")
                                                            :commit-count 1))
                                   (list :type 'comment :id 1 :time 1010.0 :source 'voice
                                         :anchor (j-review-test--anchor 0 1 2) :body '(:pending))
                                   (list :type 'clip :id 1 :clip 1 :file "clip-001.wav"
                                         :start 1010.0 :length 2.0)))
                (prin1 entry (current-buffer))
                (insert "\n")))
            (with-temp-file audio (insert "RIFF"))
            (with-temp-file first (prin1 '(:text "First engine.") (current-buffer)))
            (let ((before (mapcar #'j-review-test--file-bytes (list log audio first)))
                  (original (j-review-comments-render-saved session 'time)))
              (with-current-buffer original
                (goto-char (point-max))
                (insert "\nUnsaved correction.\n"))
              (j-review-narrate-register-engine
               'second "Second test engine"
               (lambda (file callback)
                 (funcall callback (list :text (format "Second engine read %s."
                                                       (file-name-nondirectory file))))))
              (let ((transcript (save-window-excursion
                                  (j-review-narrate-transcribe-session session 'second 'time)
                                  (current-buffer))))
                (should-not (eq original transcript))
                (with-current-buffer transcript
                  (should (string-match-p "Second engine read clip-001\\.wav\\." (buffer-string)))
                  (should-not (string-match-p "Pending" (buffer-string)))))
              (with-current-buffer original
                (should (buffer-modified-p))
                (should (string-match-p "Unsaved correction\\." (buffer-string))))
              (should (equal (mapcar #'j-review-test--file-bytes (list log audio first)) before))
              (should (equal (j-review-narrate--read-result second)
                             '(:text "Second engine read clip-001.wav.")))
              (should-error (j-review-narrate-transcribe-session session 'missing) :type 'user-error)))
        (delete-directory session t)))))

(ert-deftest j-review-test-narration-logs-review-actions ()
  (j-review-test--with-repo
    (j-review-test--with-narration
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let ((root (car (j-review--repository directory))))
                (j-review-next-hunk)
                (should-not (j-review-test--session-directories))
                (j-review-narrate-start)
                (j-review-next-hunk)
                (let ((move (j-review-test--last-entry root 'move)))
                  (should (equal (plist-get move :summary) "Moved"))
                  (should (numberp (plist-get move :time)))
                  (should (equal (plist-get (plist-get move :anchor) :hunk) 2))
                  (should (equal (plist-get (plist-get move :anchor) :new-path) "a"))
                  (should (equal (plist-get (plist-get move :anchor) :start) 9)))
                (j-review-hide)
                (should (j-review-test--last-entry root 'hide))
                (should (memq #'j-review-narrate--window-change
                              (default-value 'window-buffer-change-functions)))
                (j-review-test--write "notes.txt" "first\nsecond\nsecret contents\n")
                (make-symbolic-link root (expand-file-name "checkout-link"))
                (let ((window (split-window))
                      (buffer (find-file-noselect (expand-file-name "checkout-link/notes.txt"))))
                  (set-window-buffer window buffer)
                  (set-window-point window (with-current-buffer buffer
                                             (goto-char (point-min))
                                             (line-beginning-position 2)))
                  (select-window window)
                  (run-hook-with-args 'window-selection-change-functions (selected-frame))
                  (should (equal (plist-get (j-review-test--last-entry root 'visit) :path)
                                 "notes.txt"))
                  (run-hook-with-args 'window-buffer-change-functions (selected-frame)))
                (let ((visits (cl-remove-if-not (lambda (entry) (eq (plist-get entry :type) 'visit))
                                                (j-review-comments-session-entries root))))
                  (should (= (length visits) 1))
                  (should (equal (plist-get (car visits) :summary) "Visited `notes.txt` line 2"))
                  (should (equal (plist-get (car visits) :line) 2))
                  (should-not (string-match-p "secret" (prin1-to-string visits))))
                (j-review-resume)
                (should (j-review-test--last-entry root 'resume))
                (should-not (memq #'j-review-narrate--window-change
                                  (default-value 'window-buffer-change-functions)))
                (should-not (memq #'j-review-narrate--window-change
                                  (default-value 'window-selection-change-functions)))
                (j-review-narrate--on-event (list :type 'edit :repository-root root :path "a"
                                                  :ranges '((4 . 4) (8 . 9))))
                (should (equal (plist-get (j-review-test--last-entry root 'edit) :summary)
                               "Edited `a` lines 4, 8-9"))
                (j-review-narrate--on-event (list :type 'rewrite :repository-root root :branch "main"
                                                  :mapping '(("0123456789abc" . "fedcba9876543"))))
                (should (equal (plist-get (j-review-test--last-entry root 'amend) :summary)
                               "Rewrote `main`: `0123456789` → `fedcba9876`"))
                (let ((text (j-review-comments-render (j-review-comments-session-entries root) 'time)))
                  (should (string-match-p "Moved: Commit `[0-9a-f]+` first, `a`, line 9, hunk 3 of 3" text))
                  (should (string-match-p "Left the review\n.*Visited `notes.txt` line 2\n.*Returned to the review"
                                          text))))
            (j-review-end)))))))

(ert-deftest j-review-test-narration-header-status ()
  (j-review-test--with-repo
    (j-review-test--with-narration
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let* ((root (car (j-review--repository directory)))
                     (view (j-review--entry-view (j-review--visible-entry (selected-frame)))))
                (should-not (j-review-narrate--header root))
                (j-review-narrate-talk)
                (let ((narration (gethash root j-review-narrate--narrations)))
                  (should (j-review-test--wait-for (lambda () (j-review-test--recording-p narration))))
                  (should (string-match-p "\\`● 00:0[0-9]\\'" (j-review-narrate--header root)))
                  (setf (j-review-narrate--narration-pending narration) 2
                        (j-review-narrate--narration-start narration) (- (float-time) 7.2))
                  (should (equal (j-review-narrate--header root) "● 00:07 · 2 pending"))
                  (with-current-buffer (window-buffer (j-review--view-header view))
                    (should (string-match-p "● 00:07 · 2 pending" (eval (cadr header-line-format) t))))
                  (should (memq j-review-narrate--timer timer-list))
                  (let ((timer j-review-narrate--timer))
                    (j-review-narrate-talk)
                    (should-not j-review-narrate--timer)
                    (should-not (memq timer timer-list)))
                  (should (equal (j-review-narrate--header root) "Narrating · 3 pending"))))
            (j-review-end)))))))

(ert-deftest j-review-test-narration-stops-with-the-session ()
  (j-review-test--with-repo
    (j-review-test--with-narration
      (let ((base (j-review-test--comment-fixture)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let ((root (car (j-review--repository directory))))
                (j-review-narrate-talk)
                (let ((narration (gethash root j-review-narrate--narrations)))
                  (should (j-review-test--wait-for (lambda () (j-review-test--recording-p narration))))
                  (save-window-excursion (j-review-comments-finish))
                  (should-not (j-review-narrate--narration-recorder narration)))
                (should-not (gethash root j-review-narrate--narrations))
                (should (equal (last (j-review-test--types
                                      (j-review-comments--read-log
                                       (car (j-review-test--session-directories))))
                                     4)
                               '(comment clip narrate-stop finish))))
            (j-review-end)))
        (save-window-excursion
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (let* ((root (car (j-review--repository directory)))
                 (before (j-review-test--session-directories))
                 (narration (progn (j-review-narrate-talk)
                                   (gethash root j-review-narrate--narrations))))
            (should (j-review-test--wait-for (lambda () (j-review-test--recording-p narration))))
            (j-review-end)
            (should-not (j-review-narrate--narration-recorder narration))
            (should-not (gethash root j-review-narrate--narrations))
            (should-not (gethash root j-review-comments--sessions))
            (let ((new (cl-set-difference (j-review-test--session-directories) before :test #'equal)))
              (should (= (length new) 1))
              (should (equal (last (j-review-test--types (j-review-comments--read-log (car new))) 3)
                             '(comment clip narrate-stop))))))))))

(ert-deftest j-review-test-evil-narration-key ()
  (skip-unless (locate-library "evil"))
  (let ((directories (delq nil (mapcar (lambda (library)
                                         (when-let* ((file (locate-library library)))
                                           (file-name-directory file)))
                                       '("evil" "goto-chg"))))
        (gm '(with-temp-buffer
               (j-review-mode)
               (evil-local-mode 1)
               (evil-normal-state)
               (key-binding (kbd "gm")))))
    (should (equal 0 (apply #'j-review-test--batch
                            `(progn (require 'evil) (require 'j-review-narrate) (require 'j-review-evil)
                                    (evil-mode 1)
                                    (kill-emacs (if (eq ,gm 'j-review-narrate-talk) 0 1)))
                            directories)))
    (should (equal 0 (apply #'j-review-test--batch
                            `(progn (require 'j-review-evil) (require 'evil) (evil-mode 1)
                                    (require 'j-review-narrate)
                                    (kill-emacs (if (eq ,gm 'j-review-narrate-talk) 0 1)))
                            directories)))
    (should (equal 0 (apply #'j-review-test--batch
                            `(progn (require 'evil) (require 'j-review-evil) (evil-mode 1)
                                    (kill-emacs (if (eq ,gm 'evil-middle-of-visual-line) 0 1)))
                            directories)))))

(ert-deftest j-review-test-readme-names-defined-symbols ()
  (let ((readme (expand-file-name "README.md" (file-name-directory (locate-library "j-review"))))
        missing)
    (with-temp-buffer
      (insert-file-contents readme)
      (while (re-search-forward "`\\(?:M-x \\)?\\(j-review[-a-z0-9]*\\)`" nil t)
        (let ((symbol (intern (match-string 1))))
          (unless (or (fboundp symbol) (boundp symbol) (featurep symbol)
                      (get symbol 'error-conditions))
            (push symbol missing)))))
    (should-not (delete-dups missing))))

(ert-deftest j-review-test-evil-keys ()
  (skip-unless (require 'evil nil t))
  (let ((evil-was evil-mode))
    (unwind-protect
        (j-review-test--with-repo
          (evil-mode 1)
          (j-review-test--write "a.el" ";; 1\n;; 2\n;; 3\n;; 4\n;; 5\n;; 6\n;; 7\n;; 8\n")
          (j-review-test--write "b.el" ";; b\n")
          (let ((base (j-review-test--commit "base")))
            (j-review-test--write "a.el" ";; one\n;; 2\n;; 3\n;; 4\n;; 5\n;; 6\n;; 7\n;; eight\n")
            (j-review-test--write "b.el" ";; bee\n")
            (j-review-test--commit "first")
            (j-review-test--write "b.el" ";; sea\n")
            (j-review-test--commit "second")
            (save-window-excursion
              (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
              (let ((session (j-review--entry-session (j-review--visible-entry (selected-frame)))))
                (unwind-protect
                    (progn
                      (evil-normal-state)
                      (execute-kbd-macro (kbd "3]d"))
                      (should (equal (j-review--session-position session) (j-review--make-position 1 0 0)))
                      (execute-kbd-macro (kbd "[r"))
                      (should (equal (j-review--session-position session) (j-review--make-position 0 0 0)))
                      (execute-kbd-macro (kbd "]f"))
                      (should (equal (j-review--session-position session) (j-review--make-position 0 1 0)))
                      (execute-kbd-macro (kbd "]r"))
                      (should (equal (j-review--session-position session) (j-review--make-position 1 0 0)))
                      (should buffer-read-only)
                      (execute-kbd-macro (kbd "o"))
                      (should (j-review--view-overview (j-review--entry-view
                                                        (j-review--visible-entry (selected-frame)))))
                      (should (= (length (window-list)) 1))
                      (with-current-buffer (window-buffer)
                        (evil-normal-state)
                        (execute-kbd-macro (kbd "o")))
                      (should (j-review--view-windows-current-p
                               (j-review--entry-view (j-review--visible-entry (selected-frame)))))
                      (execute-kbd-macro (kbd "q"))
                      (should-not (j-review--visible-entry (selected-frame))))
                  (j-review-end))))
            ;; Put the live buffer in normal state before the review attaches it,
            ;; as it is when the user already has the file open.
            (with-current-buffer (find-file-noselect (expand-file-name "a.el"))
              (evil-normal-state))
            (save-window-excursion
              (j-review-open :repository directory :range (concat base "..HEAD"))
              (let* ((entry (j-review--visible-entry (selected-frame)))
                     (session (j-review--entry-session entry))
                     (right (j-review--view-right (j-review--entry-view entry))))
                (unwind-protect
                    (progn
                      (should (buffer-file-name (window-buffer right)))
                      (with-selected-window right
                        (should (eq evil-state 'normal))
                        (should (eq (key-binding (kbd "]r")) #'j-review-next-commit))
                        (should-not (eq (key-binding (kbd "q")) #'j-review-hide))
                        (should-not (eq (key-binding (kbd "o")) #'j-review-overview))
                        (execute-kbd-macro (kbd "]r"))
                        (should (equal (j-review--session-position session)
                                       (j-review--make-position 1 0 0))))
                      (let* ((live (window-buffer (j-review--view-right (j-review--entry-view entry))))
                             (outside (split-window (j-review--view-right (j-review--entry-view entry))
                                                    nil 'below)))
                        (unwind-protect
                            (with-selected-window outside
                              (set-window-buffer outside live)
                              (evil-normal-state)
                              (should-not (eq (key-binding (kbd "]d")) #'j-review-next-hunk)))
                          (delete-window outside))))
                  (j-review-end))))))
      (unless evil-was (evil-mode -1)))))

(ert-deftest j-review-test-dirty-checkout-blocks-with-historical-retry ()
  (j-review-test--with-repo
    (j-review-test--write "tracked" "base\n")
    (let ((tip (j-review-test--commit "base"))
          (arguments (list :repository directory :commit "HEAD")))
      (j-review-test--write "untracked" "preserve\n")
      (save-window-excursion
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (error "Unexpected prompt"))))
          (should (eq (plist-get (apply #'j-review-open arguments) :reason) 'dirty-checkout)))
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) nil)))
          (j-review--command-open arguments)
          (should-not (j-review--visible-entry (selected-frame))))
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
          (should (eq (plist-get (j-review--command-open arguments) :status) 'opened)))
        (should-not (j-review--entry-checkout (j-review--visible-entry (selected-frame))))
        (j-review-end)
        (should (equal (j-review--head default-directory) (cons "refs/heads/main" tip)))
        (should (file-exists-p "untracked"))))))

(ert-deftest j-review-test-ignored-checkout-collision-is-preserved ()
  (j-review-test--with-repo
    (j-review-test--write "cache" "tracked\n")
    (let ((old (j-review-test--commit "tracked")))
      (delete-file "cache")
      (let ((tip (j-review-test--commit "remove")))
        (j-review-test--write ".git/info/exclude" "/cache\n")
        (j-review-test--write "cache" "local cache\n")
        (should (eq (plist-get (j-review-open :repository directory :commit old) :reason)
                    'checkout-failed))
        (should (equal (j-review--head default-directory) (cons "refs/heads/main" tip)))
        (should (equal (with-temp-buffer (insert-file-contents "cache") (buffer-string))
                       "local cache\n"))
        (should (= (hash-table-count j-review--entries) 0))))))

(ert-deftest j-review-test-restore-missing-branch-and-detached-head ()
  (j-review-test--with-repo
    (let* ((old (j-review-test--commit "old"))
           (tip (j-review-test--commit "tip")))
      (save-window-excursion
        (should (eq (plist-get (j-review-open :repository directory :commit old) :status)
                    'opened))
        (j-review-test--git "branch" "-D" "main")
        (should-error (j-review-end) :type 'j-review-error)
        (should (j-review--visible-entry (selected-frame)))
        (j-review-test--git "branch" "main" tip)
        (j-review-end)
        (should (equal (j-review--head default-directory) (cons "refs/heads/main" tip)))
        (j-review-test--git "switch" "-q" "--detach" tip)
        (should (eq (plist-get (j-review-open :repository directory :commit old) :status)
                    'opened))
        (j-review-end)
        (should (equal (j-review--head default-directory) (cons nil tip)))))))

(ert-deftest j-review-test-live-source-keeps-mode-keys-and-committed-anchors ()
  (j-review-test--with-repo
    (j-review-test--write "source.el" ";; one\n;; keep\n;; three\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "source.el" ";; first\n;; keep\n;; second\n")
      (j-review-test--commit "review")
      (j-review-test--write "source.el" ";; tip\n")
      (j-review-test--commit "tip")
      (let ((buffer (find-file-noselect (expand-file-name "source.el"))))
        (unwind-protect
            (save-window-excursion
              (with-current-buffer buffer
                (setq-local mode-line-format '("custom"))
                (setq-local header-line-format "User header"))
              (should (eq (plist-get (j-review-open :repository directory
                                                   :range (concat base "..HEAD")) :status)
                          'opened))
              (let* ((entry (j-review--visible-entry (selected-frame)))
                     (session (j-review--entry-session entry))
                     (view (j-review--entry-view entry))
                     (right (j-review--view-right view)))
                (should (eq (window-buffer right) buffer))
                (with-selected-window right
                  (should (eq major-mode 'emacs-lisp-mode))
                  (should-not buffer-read-only)
                  (should (equal (buffer-string) ";; first\n;; keep\n;; second\n"))
                  (should (equal mode-line-format '("custom")))
                  (should (equal header-line-format "User header"))
                  (should (eq (key-binding (kbd "C-c r n")) #'j-review-next-hunk))
                  (goto-char (point-min))
                  (insert ";; unrelated insertion\n"))
                (with-current-buffer (window-buffer (j-review--view-header view))
                  (should (string-match-p "Live edits" (buffer-string))))
                (let ((outside (split-window right nil 'below)))
                  (unwind-protect
                      (with-selected-window outside
                        (set-window-buffer outside buffer)
                        (should-not (eq (key-binding (kbd "C-c r n")) #'j-review-next-hunk)))
                    (delete-window outside)))
                (j-review-next-hunk)
                (should (= (j-review--position-hunk (j-review--session-position session)) 1))
                (with-current-buffer (window-buffer (j-review--view-header view))
                  (should (string-match-p "Live edits" (buffer-string)))
                  (should (string-match-p "Hunk 2/2" (buffer-string))))
                (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Discard")))
                  (should-error (j-review-next-commit) :type 'user-error))
                (j-review-hide)
                (with-current-buffer buffer
                  (should (buffer-modified-p))
                  (should (string-prefix-p ";; unrelated insertion" (buffer-string)))
                  (should (equal mode-line-format '("custom")))
                  (should-not j-review--source-window)
                  (revert-buffer 'ignore-auto 'noconfirm 'preserve-modes))
                (j-review-resume)
                (should (= (j-review--position-hunk (j-review--session-position session)) 1))
                (j-review-end)))
          (with-current-buffer buffer (set-buffer-modified-p nil))
          (kill-buffer buffer))))))

(ert-deftest j-review-test-discard-needs-confirmation-and-only-touches-selected-paths ()
  (j-review-test--with-repo
    (j-review-test--write "one" "base\n")
    (j-review-test--write "two" "base\n")
    (let ((base (j-review-test--commit "base")))
      (j-review-test--write "one" "first\n")
      (let ((first (j-review-test--commit "first")))
        (j-review-test--write "two" "tip\n")
        (j-review-test--commit "tip")
        (save-window-excursion
          (should (eq (plist-get (j-review-open :repository directory
                                               :range (concat base "..HEAD")) :status)
                      'opened))
          (j-review-test--write "one" "staged\n")
          (j-review-test--git "add" "one")
          (j-review-test--write "one" "unstaged\n")
          (j-review-test--write "untracked" "keep\n")
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Cancel")))
            (should-error (j-review-next-commit) :type 'user-error))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Discard"))
                    ((symbol-function 'completing-read-multiple) (lambda (&rest _) '("MM one")))
                    ((symbol-function 'yes-or-no-p) (lambda (_) nil)))
            (should-error (j-review-next-commit) :type 'user-error))
          (should (member '("MM" . "one") (j-review--checkout-status default-directory)))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Discard"))
                    ((symbol-function 'completing-read-multiple) (lambda (&rest _) '("MM one")))
                    ((symbol-function 'yes-or-no-p) (lambda (_) t)))
            (should-error (j-review-next-commit) :type 'j-review-error))
          (should (equal (j-review--checkout-status default-directory) '(("??" . "untracked"))))
          (should (equal (j-review--head default-directory) (cons nil first)))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Discard"))
                    ((symbol-function 'completing-read-multiple) (lambda (&rest _) '("?? untracked")))
                    ((symbol-function 'yes-or-no-p) (lambda (_) t)))
            (j-review-next-commit))
          (should-not (file-exists-p "untracked"))
          (j-review-end))))))

(ert-deftest j-review-test-discard-protects-untracked-replacement ()
  (j-review-test--with-repo
    (j-review-test--write "file" "tracked\n")
    (let ((tip (j-review-test--commit "tip")))
      (save-window-excursion
        (should (eq (plist-get (j-review-open :repository directory :commit tip) :status) 'opened))
        (j-review-test--git "rm" "-q" "--cached" "file")
        (let* ((view (j-review--entry-view (j-review--choose-entry)))
               (source (j-review--view-source view)))
          (with-current-buffer source
            (erase-buffer)
            (insert "untracked replacement\n")
            (save-buffer)))
        (let ((entry (j-review--choose-entry))
              (changes (j-review--checkout-status default-directory)))
          (cl-letf (((symbol-function 'completing-read-multiple) (lambda (&rest _) '("D  file")))
                    ((symbol-function 'yes-or-no-p) (lambda (_) t)))
            (should-error (j-review--discard-changes entry changes) :type 'user-error))
          (should (equal (j-review--checkout-status default-directory) changes))
          (should (equal (with-temp-buffer (insert-file-contents "file") (buffer-string))
                         "untracked replacement\n"))
          (cl-letf (((symbol-function 'completing-read-multiple)
                     (lambda (&rest _) '("D  file" "?? file")))
                    ((symbol-function 'yes-or-no-p) (lambda (_) t)))
            (j-review--discard-changes entry changes))
          (should (equal (with-temp-buffer (insert-file-contents "file") (buffer-string))
                         "tracked\n"))
          (j-review-end))))))

(defmacro j-review-test--with-magit (&rest body)
  (declare (indent 0))
  `(progn
     (unless (locate-library "magit") (ert-skip "Magit is not on load-path"))
     (require 'magit)
     (let ((magit-no-confirm t)
           (magit-save-repository-buffers nil)
           (magit-auto-revert-mode nil))
       ,@body)))

(ert-deftest j-review-test-linear-rewrite-eligibility ()
  (j-review-test--with-repo
    (let* ((base (j-review-test--commit "base"))
           (tree (j-review-test--git "rev-parse" "HEAD^{tree}"))
           (one (j-review-test--git "commit-tree" tree "-p" base "-m" "one"))
           (two (j-review-test--git "commit-tree" tree "-p" base "-m" "two"))
           (merge (j-review-test--git "commit-tree" tree "-p" one "-p" two "-m" "merge"))
           (selection (j-review-test--select base)))
      (j-review-test--git "branch" "merged" merge)
      (j-review-test--git "branch" "one" one)
      (should-error (j-review--linear-successors selection (j-review--commit-at selection 0)
                                                 "refs/heads/merged" merge)
                    :type 'j-review-error)
      (should-error (j-review--linear-successors selection (j-review--commit-at
                                                          (j-review-test--select two) 0)
                                                 "refs/heads/one" one)
                    :type 'j-review-error)
      (should-error (j-review--linear-successors selection (j-review--commit-at
                                                          (j-review-test--select merge) 0)
                                                 "refs/heads/merged" merge)
                    :type 'j-review-error)
      (let ((other (make-temp-file "j-review-worktree-" t)))
        (unwind-protect
            (progn
              (j-review-test--git "worktree" "add" "-q" other "one")
              (should-error (j-review--linear-successors selection (j-review--commit-at selection 0)
                                                         "refs/heads/one" one)
                            :type 'j-review-error))
          (j-review-test--git "worktree" "remove" other))))))

(ert-deftest j-review-test-intermediate-amend-replays-beyond-range-and-reanchors ()
  (j-review-test--with-magit
    (j-review-test--with-repo
      (j-review-test--write "one" "base\n")
      (let ((base (j-review-test--commit "base")))
        (j-review-test--write "one" "first\n")
        (let ((first (j-review-test--commit "first")))
          (j-review-test--write "two" "later\n")
          (let* ((later (j-review-test--commit "later"))
                 (tip (j-review-test--commit "empty successor"))
                 (j-review-after-rewrite-hook (list (lambda (_) (error "A provider failed"))))
                 events)
            (j-review-test--git "branch" "untouched" tip)
            (j-review-test--write ".git/hooks/post-rewrite"
                                  "#!/bin/sh\nprintf '%s\\n' \"$1\" >> .git/rewrite-log\ncat >> .git/rewrite-log\n")
            (set-file-modes ".git/hooks/post-rewrite" #o755)
            (add-hook 'j-review-after-rewrite-hook (lambda (event) (push event events)) t)
            (save-window-excursion
              (should (eq (plist-get (j-review-open :repository directory
                                                    :range (concat base ".." first)) :status)
                          'opened))
              (j-review-test--write "one" "base\n")
              (magit-stage-files '("one"))
              (j-review-test--write "untracked" "preserve me\n")
              (should-error (j-review-amend "main") :type 'j-review-error)
              (should (equal (j-review--ref-id default-directory "refs/heads/main") tip))
              (should (member '("M " . "one") (j-review--checkout-status default-directory)))
              (delete-file "untracked")
              (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
                (j-review-amend "main"))
              (let* ((event (car events))
                     (mapping (plist-get event :mapping))
                     (new-first (cdar mapping))
                     (new-tip (plist-get event :new-tip))
                     (session (j-review--entry-session (j-review--visible-entry (selected-frame)))))
                (should (= (length events) 1))
                (should (equal (mapcar #'car mapping) (list first later tip)))
                (should (equal (j-review--head default-directory) (cons nil new-first)))
                (should (equal (j-review--ref-id default-directory "refs/heads/untouched") tip))
                (should (equal (j-review--session-position session) (j-review--make-position 0)))
                (should (equal (j-review--selection-commits (j-review--session-selection session))
                               (vector new-first)))
                (should (equal (j-review-test--git "show" "-s" "--format=%s" new-tip)
                               "empty successor"))
                (with-temp-buffer
                  (insert-file-contents (expand-file-name ".git/rewrite-log" directory))
                  (should (string-match-p "^amend$" (buffer-string)))
                  (should (string-match-p "^rebase$" (buffer-string))))
                (should (equal (j-review-test--git "for-each-ref" "refs/j-review") ""))
                (j-review-end)
                (should (equal (j-review--head default-directory) (cons "refs/heads/main" new-tip)))))))))))

(ert-deftest j-review-test-tip-amend-preserves-unstaged-edits-and-composes-mappings ()
  (j-review-test--with-magit
    (j-review-test--with-repo
      (j-review-test--write "one" "base\n")
      (j-review-test--write "two" "base\n")
      (j-review-test--commit "base")
      (j-review-test--write "one" "tip\n")
      (let ((tip (j-review-test--commit "tip"))
            (j-review-after-rewrite-hook nil)
            events)
        (add-hook 'j-review-after-rewrite-hook (lambda (event) (push event events)))
        (j-review-test--git "switch" "-q" "--detach" tip)
        (save-window-excursion
          (should (eq (plist-get (j-review-open :repository directory :commit tip) :status)
                      'opened))
          (j-review-test--write "one" "amended\n")
          (magit-stage-files '("one"))
          (j-review-test--write "two" "unstaged\n")
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
            (j-review-amend "main"))
          (let ((first (plist-get (car events) :new-tip)))
            (should (equal (j-review--checkout-status default-directory) '((" M" . "two"))))
            (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Cancel")))
              (should-error (j-review-end) :type 'user-error))
            (should (equal (j-review--head default-directory) (cons nil first)))
            (j-review-test--write "two" "base\n")
            (j-review-test--write "one" "amended again\n")
            (magit-stage-files '("one"))
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
              (j-review-amend "main"))
            (should (= (length events) 2))
            (should (equal (plist-get (car events) :old-tip) first))
            (j-review-end)
            (should (equal (j-review--head default-directory)
                           (cons nil (plist-get (car events) :new-tip))))))))))

(ert-deftest j-review-test-replay-retains-newly-empty-equivalent-successor ()
  (j-review-test--with-magit
    (j-review-test--with-repo
      (j-review-test--write "same" "base\n")
      (j-review-test--commit "base")
      (j-review-test--write "separate" "review\n")
      (let ((first (j-review-test--commit "review")))
        (j-review-test--write "same" "equivalent\n")
        (let* ((old-tip (j-review-test--commit "equivalent"))
               (j-review-after-rewrite-hook nil)
               event)
          (add-hook 'j-review-after-rewrite-hook (lambda (value) (setq event value)))
          (save-window-excursion
            (should (eq (plist-get (j-review-open :repository directory :commit first) :status)
                        'opened))
            (j-review-test--write "same" "equivalent\n")
            (magit-stage-files '("same"))
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
              (j-review-amend "main"))
            (let ((mapping (plist-get event :mapping)))
              (should (equal (mapcar #'car mapping) (list first old-tip)))
              (should-not (equal (cdar mapping) (cdadr mapping)))
              (should (equal (j-review-test--git "rev-parse" "refs/heads/main^{tree}")
                             (j-review-test--git "rev-parse" "refs/heads/main^1^{tree}"))))
            (j-review-end)))))))

(ert-deftest j-review-test-intermediate-amend-protects-ignored-replay-path ()
  (j-review-test--with-magit
    (j-review-test--with-repo
      (j-review-test--write "source" "review\n")
      (let ((first (j-review-test--commit "review")))
        (j-review-test--write "cache" "tracked by successor\n")
        (j-review-test--commit "track cache")
        (delete-file "cache")
        (let ((tip (j-review-test--commit "remove cache")))
          (j-review-test--write ".git/info/exclude" "/cache\n")
          (j-review-test--write "cache" "ignored build output\n")
          (save-window-excursion
            (should (eq (plist-get (j-review-open :repository directory :commit first) :status)
                        'opened))
            (j-review-test--write "source" "amended\n")
            (magit-stage-files '("source"))
            (should (eq (nth 1 (should-error (j-review-amend "main") :type 'j-review-error))
                        'ignored-collision))
            (should (equal (j-review--ref-id default-directory "refs/heads/main") tip))
            (should (equal (with-temp-buffer (insert-file-contents "cache") (buffer-string))
                           "ignored build output\n"))
            (should (j-review--checkout-status default-directory))
            (j-review-end t)))))))

(ert-deftest j-review-test-publication-survives-view-failure ()
  (j-review-test--with-magit
    (j-review-test--with-repo
      (j-review-test--write "file" "base\n")
      (let ((tip (j-review-test--commit "tip"))
            (j-review-after-rewrite-hook nil)
            events)
        (add-hook 'j-review-after-rewrite-hook (lambda (event) (push event events)))
        (save-window-excursion
          (should (eq (plist-get (j-review-open :repository directory :commit tip) :status) 'opened))
          (j-review-test--write "file" "changed\n")
          (magit-stage-files '("file"))
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t))
                    ((symbol-function 'j-review--return-to-rewrite-view)
                     (lambda (&rest _) (error "Injected display failure"))))
            (j-review-amend "main"))
          (let* ((entry (j-review--choose-entry))
                 (checkout (j-review--entry-checkout entry))
                 (new (j-review--ref-id default-directory "refs/heads/main")))
            (should (eq (j-review--checkout-paused checkout) 'recovery))
            (should-not (j-review--checkout-rewrite checkout))
            (should (equal (j-review--selection-tip
                            (j-review--session-selection (j-review--entry-session entry)))
                           new))
            (should (= (length events) 1))
            (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
              (j-review-resynchronize))
            (should (= (length events) 1))
            (j-review-end)
            (should (equal (j-review--head default-directory) (cons "refs/heads/main" new)))))))))

(defun j-review-test--replay-conflict (decision)
  (j-review-test--with-magit
    (j-review-test--with-repo
      (j-review-test--write "conflict" "base\n")
      (let ((first (j-review-test--commit "first")))
        (j-review-test--write "conflict" "tip\n")
        (let ((tip (j-review-test--commit "tip"))
              (j-review-after-rewrite-hook nil)
              events)
          (add-hook 'j-review-after-rewrite-hook (lambda (event) (push event events)))
          (save-window-excursion
            (should (eq (plist-get (j-review-open :repository directory :commit first) :status)
                        'opened))
            (j-review-test--write "conflict" "amend\n")
            (magit-stage-files '("conflict"))
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
              (j-review-amend "main"))
            (let* ((entry (j-review--choose-entry))
                   (checkout (j-review--entry-checkout entry))
                   (rewrite (j-review--checkout-rewrite checkout))
                   (refs (j-review--rewrite-refs rewrite)))
              (should (eq (j-review--rewrite-phase rewrite) 'replaying))
              (should (magit-rebase-in-progress-p))
              (should (equal (j-review--ref-id default-directory "refs/heads/main") tip))
              (should (equal (j-review--ref-id default-directory (concat refs "/original")) tip))
              (should (j-review--ref-id default-directory (concat refs "/amended")))
              (should-error (j-review-end t) :type 'user-error)
              (when (eq decision 'race)
                (j-review-test--git "update-ref" "refs/heads/main" first tip))
              (pcase decision
                ('abort (magit-rebase-abort))
                ('skip (magit-rebase-skip))
                (_ (with-current-buffer (find-file-noselect (expand-file-name "conflict"))
                     (should (string-match-p "<<<<<<<" (buffer-string)))
                     (erase-buffer)
                     (insert "resolved\n")
                     (save-buffer))
                   (magit-stage-files '("conflict"))
                   (magit-rebase-continue t)))
              (let ((deadline (+ (float-time) 8)))
                (while (and (j-review--checkout-rewrite checkout) (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (should-not (j-review--checkout-rewrite checkout))
              (cond
               ((eq decision 'continue)
                (should (= (length events) 1))
                (should (equal (mapcar #'car (plist-get (car events) :mapping)) (list first tip)))
                (j-review-end)
                (should (equal (j-review--head default-directory)
                               (cons "refs/heads/main" (plist-get (car events) :new-tip))))
                (should (equal (j-review-test--git "show" "HEAD:conflict") "resolved")))
               (t
                (should-not events)
                (should (equal (j-review--ref-id default-directory "refs/heads/main")
                               (if (eq decision 'race) first tip)))
                (should (j-review--ref-id default-directory (concat refs "/amended")))
                (should (if (eq decision 'abort)
                            (equal (j-review--head default-directory) (cons nil first))
                          (j-review--checkout-paused checkout)))
                (j-review-end t))))))))))

(ert-deftest j-review-test-magit-continues-aborts-and-rejects-skip-and-ref-race ()
  (skip-unless (getenv "J_REVIEW_TEST_MAGIT"))
  (require 'server)
  (setq server-name (format "j-review-test-%d" (emacs-pid)))
  (dolist (decision '(continue abort skip race))
    (j-review-test--replay-conflict decision)))

;;; Sidebar

(defun j-review-test--tree-file-indexes (nodes)
  (cl-loop for node in nodes
           if (eq (j-review--tree-node-kind node) 'file)
           collect (j-review--tree-node-index node)
           else append (j-review-test--tree-file-indexes (j-review--tree-node-children node))))

(defun j-review-test--sidebar-fixture ()
  "Make a review range with nested files, a binary file, and an empty commit."
  (make-directory "a/b" t)
  (j-review-test--write "a/b/c.el" "1\n2\n3\n4\n5\n6\n7\n8\n9\n")
  (prog1 (j-review-test--commit "base")
    (j-review-test--write "a/b/c.el" "one\n2\n3\n4\n5\n6\n7\n8\nnine\n")
    (j-review-test--write "a/b/payload" "binary\0")
    (j-review-test--write "z.el" "(z)\n")
    (j-review-test--commit "nested")
    (j-review-test--write "new.el" "(new)\n")
    (j-review-test--commit "another file")
    (j-review-test--commit "empty")))

(defun j-review-test--sidebar-row (window)
  "Return the sidebar row and its highlight at WINDOW's point."
  (with-current-buffer (window-buffer window)
    (let ((position (window-point window)))
      (list (get-text-property position 'j-review-sidebar-node)
            (mapcar (lambda (overlay) (overlay-get overlay 'face)) (overlays-at position))))))

(ert-deftest j-review-test-sidebar-layout ()
  (j-review-test--with-repo
    (let ((base (j-review-test--sidebar-fixture))
          (j-review-sidebar-width 24))
      (save-window-excursion
        (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
        (unwind-protect
            (let* ((entry (j-review--visible-entry (selected-frame)))
                   (session (j-review--entry-session entry))
                   (view (j-review--entry-view entry))
                   (sidebar (j-review--view-sidebar view))
                   (state (j-review--session-sidebar session))
                   (folded (plist-get state :folded)))
              (should (window-dedicated-p sidebar))
              (should (= (window-total-width sidebar) j-review-sidebar-width))
              (should (= (window-total-height sidebar) (window-total-height (frame-root-window))))
              (with-current-buffer (window-buffer sidebar)
                (should (derived-mode-p 'j-review-mode))
                (should (string-match-p "a/b/\n    M c\\.el \\+2 −2\n    A payload\n"
                                        (buffer-string)))
                (save-excursion
                  (goto-char (point-min))
                  (search-forward "M c.el")
                  (should (eq (get-text-property (point) 'mouse-face) 'highlight))
                  (should (= (next-single-property-change (point) 'mouse-face)
                             (line-end-position)))
                  (should (get-text-property (line-end-position) 'j-review-sidebar-node))
                  (should (eq (get-text-property (1+ (line-end-position)) 'mouse-face) 'highlight)))
                (should (string-match-p "▸ [0-9a-f]+ empty\n" (buffer-string)))
                (should-not (string-match-p "No changed files" (buffer-string))))
              (should (equal (j-review-test--sidebar-row sidebar)
                             '((:kind file :commit 0 :file 0) (j-review-sidebar-current))))
              (j-review-next-hunk)
              (should (eq sidebar (j-review--view-sidebar view)))
              (puthash '(0 . "a/b") t folded)
              (j-review--sync-sidebar view session (j-review--session-position session))
              (should (equal (j-review-test--sidebar-row sidebar)
                             '((:kind dir :commit 0 :fold (0 . "a/b")) (j-review-sidebar-current))))
              (j-review-next-file 2)
              (should (equal (j-review-test--sidebar-row (j-review--view-sidebar view))
                             '((:kind file :commit 0 :file 2) (j-review-sidebar-current))))
              (j-review--follow 2)
              (setq sidebar (j-review--view-sidebar view))
              (with-current-buffer (window-buffer sidebar)
                (should (string-match-p "▾ [0-9a-f]+ empty\n  No changed files\n" (buffer-string)))
                (should (string-match-p "▸ [0-9a-f]+ another file\n" (buffer-string))))
              (j-review--follow 0)
              (j-review-overview)
              (should-not (window-live-p (j-review--view-sidebar view)))
              (should (one-window-p))
              (j-review-overview)
              (should (window-live-p (j-review--view-sidebar view)))
              (j-review-hide)
              (j-review-resume)
              (should (equal (j-review-test--sidebar-row (j-review--view-sidebar view))
                             '((:kind dir :commit 0 :fold (0 . "a/b")) (j-review-sidebar-current)))))
          (j-review-end))))))

(ert-deftest j-review-test-sidebar-narrow-frame ()
  (j-review-test--with-repo
    (let ((base (j-review-test--sidebar-fixture))
          (j-review-sidebar-width 24))
      (save-window-excursion
        (cl-letf (((symbol-function 'frame-width) (lambda (&optional _) 60)))
          (should (eq (plist-get (j-review-open :repository directory :range (concat base "..HEAD")
                                               :checkout 'historical) :status)
                      'opened)))
        (unwind-protect
            (let ((view (j-review--entry-view (j-review--visible-entry (selected-frame)))))
              (should-not (window-live-p (j-review--view-sidebar view)))
              (should (window-live-p (j-review--view-right view))))
          (j-review-end))))))

(defun j-review-test--sidebar-goto (view text)
  "Select VIEW's sidebar and move point to the row containing TEXT."
  (select-window (j-review--view-sidebar view))
  (goto-char (point-min))
  (search-forward text)
  (beginning-of-line))

(ert-deftest j-review-test-sidebar-commands ()
  (j-review-test--with-repo
    (let ((base (j-review-test--sidebar-fixture))
          (j-review-sidebar-width 24)
          (j-review-sidebar nil))
      (save-window-excursion
        (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
        (unwind-protect
            (let* ((entry (j-review--visible-entry (selected-frame)))
                   (session (j-review--entry-session entry))
                   (view (j-review--entry-view entry))
                   (after (j-review--view-right view))
                   (control (j-review--view-control view)))
              (should (eq (keymap-lookup j-review-command-map "s") #'j-review-toggle-sidebar))
              (should (eq (plist-get (cdr (transient-get-suffix 'j-review--actions "s")) :command)
                          #'j-review-toggle-sidebar))
              (should-not (j-review--view-sidebar view))
              (j-review-toggle-sidebar)
              (should (window-live-p (j-review--view-sidebar view)))
              (should (eq after (selected-window)))
              (j-review-toggle-sidebar)
              (should-not (j-review--view-sidebar view))
              (should (eq after (selected-window)))
              (should (eq control (j-review--view-control view)))
              (j-review-next-file)
              (should-not (j-review--view-sidebar view))
              (j-review-toggle-sidebar)
              (j-review-test--sidebar-goto view "a/b/")
              (call-interactively (key-binding (kbd "RET")))
              (should-not (string-match-p "c\\.el" (buffer-string)))
              (call-interactively (key-binding (kbd "TAB")))
              (should (string-match-p "c\\.el" (buffer-string)))
              (j-review-test--sidebar-goto view "another file")
              (call-interactively (key-binding (kbd "TAB")))
              (should (string-match-p "new\\.el" (buffer-string)))
              (should (eq (key-binding (kbd "n")) #'j-review-sidebar-next-row))
              (call-interactively (key-binding (kbd "n")))
              (should (equal (get-text-property (point) 'j-review-sidebar-node)
                             '(:kind file :commit 1 :file 0)))
              (should (eq (key-binding (kbd "p")) #'j-review-sidebar-previous-row))
              (call-interactively (key-binding (kbd "p")))
              (call-interactively (key-binding (kbd "TAB")))
              (should-not (string-match-p "new\\.el" (buffer-string)))
              (call-interactively (key-binding (kbd "TAB")))
              (j-review-test--sidebar-goto view "new.el")
              (call-interactively (key-binding (kbd "RET")))
              (should (equal (j-review--session-position session) (j-review--make-position 1 0 0)))
              (should (eq (selected-window) (j-review--view-right view)))
              (j-review-test--sidebar-goto view "c.el")
              (should (eq (key-binding (kbd "<down-mouse-1>")) #'ignore))
              (should (eq (key-binding (kbd "<drag-mouse-1>")) #'ignore))
              (let ((click (list (selected-window) (point) '(0 . 0) 0))
                    (after (j-review--view-right view)))
                (select-window after)
                (execute-kbd-macro (vector (list 'down-mouse-1 click)))
                (should (eq (selected-window) after))
                (should (equal (j-review--session-position session) (j-review--make-position 1 0 0)))
                (execute-kbd-macro (vector (list 'mouse-1 click))))
              (should (equal (j-review--session-position session) (j-review--make-position 0 0 0)))
              (j-review-test--sidebar-goto view "nested")
              (j-review-toggle-sidebar)
              (should (eq (selected-window) (j-review--view-right view))))
          (j-review-end))))))

(ert-deftest j-review-test-sidebar-pending-edits ()
  (j-review-test--with-repo
    (let ((base (j-review-test--sidebar-fixture))
          (j-review-sidebar-width 24))
      (save-window-excursion
        (j-review-open :repository directory :range (concat base "..HEAD"))
        (unwind-protect
            (let* ((entry (j-review--visible-entry (selected-frame)))
                   (session (j-review--entry-session entry))
                   (view (j-review--entry-view entry)))
              (j-review-test--write "local-change" "pending\n")
              (unwind-protect
                  (progn
                    (j-review-test--sidebar-goto view "another file")
                    (j-review-sidebar-fold)
                    (j-review-test--sidebar-goto view "new.el")
                    (j-review-test--with-prompts (lambda (_prompt _choices _default) "Cancel")
                      (should-error (j-review-sidebar-select) :type 'user-error)
                      (should (equal (caar prompts) "Pending edits: ")))
                    (should (= 0 (j-review--position-commit (j-review--session-position session)))))
                (delete-file "local-change")))
          (j-review-end))))))

(ert-deftest j-review-test-sidebar-evil ()
  (skip-unless (require 'evil nil t))
  (let ((evil-was evil-mode))
    (unwind-protect
        (j-review-test--with-repo
          (evil-mode 1)
          (require 'j-review-evil)
          (let ((base (j-review-test--sidebar-fixture))
                (j-review-sidebar-width 24))
            (save-window-excursion
              (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
              (unwind-protect
                  (let* ((entry (j-review--visible-entry (selected-frame)))
                         (session (j-review--entry-session entry))
                         (view (j-review--entry-view entry)))
                    (j-review-test--sidebar-goto view "another file")
                    (evil-normal-state)
                    (should (eq (key-binding (kbd "<down-mouse-1>")) #'ignore))
                    (execute-kbd-macro (kbd "TAB"))
                    (j-review-test--sidebar-goto view "new.el")
                    (execute-kbd-macro (kbd "RET"))
                    (should (equal (j-review--session-position session) (j-review--make-position 1 0 0)))
                    (j-review-test--sidebar-goto view "new.el")
                    (execute-kbd-macro (kbd "q"))
                    (should-not (j-review--visible-entry (selected-frame))))
                (j-review-end)))))
      (unless evil-was (evil-mode -1)))))

(ert-deftest j-review-test-sidebar-annotations ()
  (j-review-test--with-repo
    (let* ((base (j-review-test--sidebar-fixture))
           (j-review-sidebar-width 24)
           (calls 0)
           (failures 0)
           (j-review-sidebar-annotation-functions
            (list (lambda (_) (error "Broken provider"))
                  (lambda (request)
                    (cl-incf calls)
                    (should (equal (plist-get request :repository-root)
                                   (car (j-review--repository directory))))
                    (unless (plist-member request :new-path) "mark"))
                  (lambda (_) "+"))))
      (save-window-excursion
        (cl-letf (((symbol-function 'message)
                   (lambda (format &rest _)
                     (when (equal format "j-review sidebar annotation failed: %s")
                       (cl-incf failures)))))
          (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
          (unwind-protect
              (let* ((entry (j-review--visible-entry (selected-frame)))
                     (view (j-review--entry-view entry))
                     (buffer (window-buffer (j-review--view-sidebar view)))
                     (first-calls calls))
                (with-current-buffer buffer
                  (should (string-match-p "nested mark \\+\n" (buffer-string))))
                (should (= failures 1))
                (j-review-next-hunk)
                (should (= calls first-calls))
                (should (= failures 1))
                (j-review-refresh-context)
                (should (= calls (* 2 first-calls)))
                (should (= failures 2)))
            (j-review-end)))))))

(ert-deftest j-review-test-sidebar-notes ()
  (j-review-test--with-repo
    (let ((base (j-review-test--sidebar-fixture))
          (j-review-sidebar-width 26)
          (j-review-sidebar-annotation-functions nil)
          (j-review--context-providers nil)
          (j-review-notes-mode nil))
      (j-review-test--git "notes" "--ref=j-review" "add" "-m"
                          "Summary\n\n## File: a/b/c.el\nFile note." "HEAD~2")
      (save-window-excursion
        (j-review-notes-mode 1)
        (j-review-open :repository directory :range (concat base "..HEAD") :checkout 'historical)
        (unwind-protect
            (let* ((entry (j-review--visible-entry (selected-frame)))
                   (view (j-review--entry-view entry))
                   (buffer (window-buffer (j-review--view-sidebar view))))
              (with-current-buffer buffer
                (should (= 2 (how-many "✎" (point-min) (point-max))))
                (should (string-match-p "nested ✎\n" (buffer-string)))
                (should (string-match-p "c\\.el ✎ " (buffer-string))))
              (j-review-notes-mode -1)
              (j-review-refresh-context)
              (with-current-buffer buffer
                (should-not (string-match-p "✎" (buffer-string)))))
          (j-review-end))))))

(ert-deftest j-review-test-file-tree ()
  (let* ((files (vector
                 (j-review--make-file :kind 'modified :old-path "a/b/c.el" :new-path "a/b/c.el")
                 (j-review--make-file :kind 'modified :old-path "a/b/d.el" :new-path "a/b/d.el")
                 (j-review--make-file :kind 'deleted :old-path "dead/gone.el" :new-path nil)
                 (j-review--make-file :kind 'modified :old-path "e.el" :new-path "e.el")
                 (j-review--make-file :kind 'renamed :old-path "old/from.el" :new-path "new/sub/to.el")
                 (j-review--make-file :kind 'added :old-path nil :new-path "x/top.el")
                 (j-review--make-file :kind 'added :old-path nil :new-path "x/deep/mid/leaf.el")))
         (tree (j-review--file-tree files)))
    (should-not (j-review--file-tree []))
    ;; Top-level order: a/b, dead, e.el, new/sub, x
    (should (equal (mapcar #'j-review--tree-node-name tree)
                   '("a/b" "dead" "e.el" "new/sub" "x")))
    (should (equal (mapcar #'j-review--tree-node-kind tree)
                   '(dir dir file dir dir)))
    ;; Combined a/b/ contains c.el and d.el.
    (let ((ab (nth 0 tree)))
      (should (equal (j-review--tree-node-path ab) "a/b"))
      (should (equal (mapcar #'j-review--tree-node-name (j-review--tree-node-children ab))
                     '("c.el" "d.el"))))
    ;; Deletion uses old-path.
    (let ((dead (nth 1 tree)))
      (should (equal (j-review--tree-node-path dead) "dead"))
      (should (equal (mapcar #'j-review--tree-node-name (j-review--tree-node-children dead))
                     '("gone.el"))))
    ;; Rename across directories groups under new-path.
    (let ((new-sub (nth 3 tree)))
      (should (equal (j-review--tree-node-path new-sub) "new/sub"))
      (should (equal (mapcar #'j-review--tree-node-name (j-review--tree-node-children new-sub))
                     '("to.el"))))
    ;; Nested chain inside x/ combines deep/mid while keeping full path x/deep/mid.
    (let* ((x (nth 4 tree))
           (deep (nth 1 (j-review--tree-node-children x))))
      (should (equal (j-review--tree-node-name deep) "deep/mid"))
      (should (equal (j-review--tree-node-path deep) "x/deep/mid")))
    ;; Flattened reading order matches the file vector indexes.
    (should (equal (j-review-test--tree-file-indexes tree) '(0 1 2 3 4 5 6)))))

(ert-deftest j-review-test-commit-stats ()
  (j-review-test--with-repo
    (j-review-test--write "text.txt" "one\ntwo\nthree\n")
    (j-review-test--write "old.txt" "line1\nline2\nline3\nline4\n")
    (let ((root (j-review-test--commit "root")))
      (j-review-test--write "text.txt" "one\nTWO\nthree\nfour\nfive\n")
      (rename-file "old.txt" "new.txt")
      (j-review-test--write "new.txt" "line1\nline2\nline3\nline4\nline5\n")
      (let ((coding-system-for-write 'no-conversion))
        (write-region (string 0 1 2 3) nil "bin.dat" nil 'silent))
      (let* ((change (j-review-test--commit "change"))
             (selection (j-review-test--select nil nil nil nil root))
             (root-commit (j-review--commit-at selection 0))
             (change-commit (j-review--commit-at selection 1))
             (root-files (j-review--commit-files root-commit))
             (root-stats (j-review--commit-stats root-commit))
             (change-files (j-review--commit-files change-commit))
             (change-stats (j-review--commit-stats change-commit)))
        (should (equal (j-review--commit-id change-commit) change))
        ;; Root commit stats.
        (should (= (length root-stats) (length root-files)))
        (let ((text-pos (cl-position "text.txt" root-files :test #'equal :key #'j-review--file-new-path))
              (old-pos (cl-position "old.txt" root-files :test #'equal :key #'j-review--file-new-path)))
          (should (equal (aref root-stats text-pos) '(3 . 0)))
          (should (equal (aref root-stats old-pos) '(4 . 0))))
        ;; Text change, binary file, and rename with edits.
        (should (= (length change-stats) (length change-files)))
        (let ((bin-pos (cl-position "bin.dat" change-files :test #'equal :key #'j-review--file-new-path))
              (new-pos (cl-position "new.txt" change-files :test #'equal :key #'j-review--file-new-path))
              (text-pos (cl-position "text.txt" change-files :test #'equal :key #'j-review--file-new-path)))
          (should-not (aref change-stats bin-pos))
          (should (equal (aref change-stats new-pos) '(1 . 0)))
          (should (equal (aref change-stats text-pos) '(3 . 1))))
        ;; Length mismatch drops the stats vector.
        (let ((fresh (j-review-test--select change)))
          (cl-letf (((symbol-function 'j-review--parse-numstat) (lambda (_) [(1 . 0)])))
            (should-not (j-review--commit-stats (j-review--commit-at fresh 0)))))))))

(ert-deftest j-review-test-file-stats-metadata-check ()
  (j-review-test--with-repo
    (j-review-test--write "mode.sh" "#!/bin/sh\necho hi\n")
    (j-review-test--write "old.txt" "unchanged\n")
    (j-review-test--write "text.txt" "one\n")
    (let ((base (j-review-test--commit "base")))
      (set-file-modes "mode.sh" #o755)
      (rename-file "old.txt" "moved.txt")
      (j-review-test--write "text.txt" "one\ntwo\n")
      (let* ((change (j-review-test--commit "metadata and text"))
             (selection (j-review-test--select change))
             (commit (j-review--commit-at selection 0))
             (files (j-review--commit-files commit))
             (diff-called nil)
             (blob-called nil))
        (should-not (equal base change))
        (cl-letf (((symbol-function 'j-review--native-hunks)
                   (lambda (&rest _) (setq diff-called t) []))
                  ((symbol-function 'j-review--file-bytes)
                   (lambda (&rest _) (setq blob-called t) (cons "" ""))))
          (let ((mode-pos (cl-position "mode.sh" files :test #'equal :key #'j-review--file-new-path))
                (moved-pos (cl-position "moved.txt" files :test #'equal :key #'j-review--file-new-path))
                (text-pos (cl-position "text.txt" files :test #'equal :key #'j-review--file-new-path)))
            (should-not (j-review--file-stats commit mode-pos))
            (should-not (j-review--file-stats commit moved-pos))
            (should (equal (j-review--file-stats commit text-pos) '(1 . 0)))
            (should-not diff-called)
            (should-not blob-called)))))))

;;; j-review-test.el ends here
