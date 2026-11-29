;;; j-review.el --- Review committed Git changes -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;; Version: 0.1.0
;; URL: https://github.com/julian-computes/julian-el/tree/main/j-review
;; Package-Requires: ((emacs "31.1"))
;; Keywords: vc, tools

;;; Commentary:

;; Review Git revisions in an existing Emacs frame.
;;
;; This file holds the public interface: options, modes, keymaps,
;; commands, `j-review-open', and context provider registration.
;; `j-review-model' and `j-review-session' are private.  The optional
;; `j-review-notes' shows Git notes as review context.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'transient)
(require 'j-review-model)
(require 'j-review-session)

(defgroup j-review nil
  "Review committed Git changes."
  :group 'vc)

(define-error 'j-review-error "Cannot open Git review" 'user-error)

(defcustom j-review-synchronize-checkout t
  "Whether a new review synchronizes the existing Git checkout by default."
  :type 'boolean)

(defcustom j-review-default-base nil
  "Revision that recent commits are listed against, or nil to detect one.
When nil, j-review uses the first of HEAD's upstream, `origin/HEAD',
`main', and `master' that resolves to a commit."
  :type '(choice (const :tag "Detect" nil) (string :tag "Revision")))

(defcustom j-review-recent-commit-limit 30
  "Maximum number of commits that `j-review' offers to review."
  :type 'natnum)

(defcustom j-review-sidebar t
  "Whether new reviews show the file tree sidebar when it fits."
  :type 'boolean)

(defcustom j-review-sidebar-width 30
  "Width of the file tree sidebar in columns."
  :type 'natnum)

(defface j-review-sidebar-current
  '((t :inherit highlight))
  "Face for the current commit and file in the sidebar.")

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
  "o" #'j-review-overview
  "s" #'j-review-toggle-sidebar
  "a" #'j-review-amend
  "h" #'j-review-hide
  "q" #'j-review-end
  "?" #'j-review-dispatch)

(defvar-keymap j-review-repeat-map
  :doc "Movement keys that repeat after a review movement command.
They take effect when `repeat-mode' is on."
  :repeat t
  "n" #'j-review-next-hunk
  "p" #'j-review-previous-hunk
  "]" #'j-review-next-file
  "[" #'j-review-previous-file
  "}" #'j-review-next-commit
  "{" #'j-review-previous-commit)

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
           (keymap-unset j-review-mode-map (default-value symbol) t)
           (keymap-unset j-review--source-map (default-value symbol) t))
         (keymap-set j-review-mode-map key j-review-command-map)
         (keymap-set j-review--source-map key
                     `(menu-item "" ,j-review-command-map :filter j-review--source-prefix))
         (set-default symbol key)))

(defvar-keymap j-review--context-map
  :doc "Keymap for the buffers that show review context."
  :parent j-review-mode-map
  "TAB" #'forward-button
  "<backtab>" #'backward-button)

(define-derived-mode j-review-mode special-mode "j-review"
  "Major mode for read-only buffers owned by j-review.
Use the review prefix to move, change context, hide, or end the review.")

(defvar-keymap j-review-sidebar-mode-map
  :doc "Keymap for the review's file tree sidebar."
  :parent j-review-mode-map
  "RET" #'j-review-sidebar-select
  "<return>" #'j-review-sidebar-select
  "TAB" #'j-review-sidebar-fold
  "<tab>" #'j-review-sidebar-fold
  "<down-mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "<mouse-1>" #'j-review-sidebar-click
  "n" #'j-review-sidebar-next-row
  "p" #'j-review-sidebar-previous-row)

(define-derived-mode j-review-sidebar-mode j-review-mode "j-review sidebar"
  "Major mode for the review's file tree sidebar."
  (setq-local truncate-lines t)
  (setq-local mode-line-format nil)
  (setq-local window-size-fixed 'width))

(define-minor-mode j-review-view-mode
  "Provide the review keys in a historical buffer with a language mode."
  :lighter " j-review"
  :keymap j-review-mode-map)

;;; Amend and replay commits

(defvar j-review-after-rewrite-hook nil
  "Hook called with an event after a successful j-review branch update.
The event includes the repository, branch, old and new tips, and mapping.")

;;; Report review events

(defvar j-review-event-functions nil
  "Abnormal hook called with one plist per review event.
`:type' is `move' after a new position is shown, `hide' or `resume'
when the layout is hidden or shown again, `edit' after the live
source is saved, `rewrite' after a branch update, or `end' when the
review ends.  Every event has `:repository-root' and `:position', a
plist from `j-review--event-position'.  An `edit' event adds `:path'
and `:ranges', a list of (START . END) lines changed since the last
save.  A `rewrite' event adds the fields of `j-review-after-rewrite-hook'.
An `end' event adds `:interactive', non-nil when the user ended the
review.  A function that signals an error is reported and skipped.")

(defvar j-review-header-functions nil
  "Functions that add status text to the review header.
Each is called with the review's checkout root and returns a string or
nil.  The header shows the non-nil strings joined by spaces.  Call
`force-mode-line-update' to show a change before the next move.")

(defvar j-review-sidebar-annotation-functions nil
  "Functions that append short strings to sidebar commit and file rows.
Each is called with a plist containing `:repository-root' and
`:commit-id'.  File rows also have `:old-path' and `:new-path'.
Return a string or nil.  Results are cached until the context changes
or `j-review-refresh-context' is called.")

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

;;; Commands

(cl-defun j-review-open (&key repository commit range branch base
                             (checkout (if j-review-synchronize-checkout 'synchronized 'historical))
                             frame)
  "Open a review in FRAME for REPOSITORY and return a status plist.
Supply COMMIT, RANGE, or BRANCH with BASE.  RANGE uses BASE..TIP syntax.
CHECKOUT is `synchronized' or `historical'.  Its default is controlled
by `j-review-synchronize-checkout'.  FRAME defaults to the selected frame.
The result status is `opened', `resumed', or `blocked'.  A blocker includes
`:reason' and `:message'.  This entry point never prompts."
  (j-review--open :repository repository :commit commit :range range
                  :branch branch :base base :checkout checkout :frame frame))

(cl-defun j-review--open (&key repository commit range branch base since
                               (checkout (if j-review-synchronize-checkout 'synchronized 'historical))
                               frame)
  "Open a review like `j-review-open', also accepting SINCE.
SINCE is a start revision reviewed through HEAD, including itself.
REPOSITORY, COMMIT, RANGE, BRANCH, BASE, CHECKOUT, and FRAME are as
for `j-review-open'."
  (condition-case error-data
      (progn
        (unless (memq checkout '(historical synchronized))
          (j-review--fail 'invalid-checkout "Checkout mode must be historical or synchronized"))
        (let* ((target (or frame (selected-frame)))
               (worktree (j-review--repository repository))
               (key (cdr worktree))
               (existing (gethash key j-review--entries))
               (request (list :commit commit :range range :branch branch :base base
                              :since since))
               (selection (if existing
                              (j-review--session-selection (j-review--entry-session existing))
                            (j-review--selection-for repository request worktree)))
               (entry (or existing (j-review--make-entry
                                    :session (j-review--make-session
                                              :selection selection
                                              :position (j-review--edge-of-commit selection 0))))))
          (unless (frame-live-p target)
            (j-review--fail 'invalid-frame "Select a live Emacs frame"))
          (when (and existing
                     (or (not (j-review--same-request-p selection request))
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
          (if existing
              (j-review--resume-view entry target)
            (j-review--show entry target))
          (list :status (if existing 'resumed 'opened)
                :repository (j-review--selection-root selection)
                :commit-count (length (j-review--selection-commits selection)))))
    (j-review-error (list :status 'blocked :reason (nth 1 error-data) :message (nth 2 error-data)))
    (file-missing (list :status 'blocked :reason 'missing-program
                        :message (error-message-string error-data)))))

(defun j-review--command-open (arguments)
  "Open an interactive review with ARGUMENTS for `j-review--open'."
  (let ((result (apply #'j-review--open arguments)))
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

(defvar j-review--revision-history nil
  "Minibuffer history of revisions entered in j-review prompts.")

(defconst j-review--resume-candidate "Resume active review"
  "Picker candidate that resumes the checkout's active review.")

(defun j-review--commit-table (strings annotations)
  "Return a completion table for STRINGS kept in order.
ANNOTATIONS maps each candidate string to its annotation."
  (lambda (string predicate action)
    (if (eq action 'metadata)
        `(metadata (category . j-review-commit)
                   (display-sort-function . identity)
                   (cycle-sort-function . identity)
                   (annotation-function
                    . ,(lambda (candidate)
                         (when-let* ((annotation (gethash candidate annotations)))
                           (concat "  " (propertize annotation 'face 'completions-annotations))))))
      (complete-with-action action strings string predicate))))

(defun j-review--read-revision (prompt entries &optional resume)
  "Read a revision with PROMPT, completing from recent commit ENTRIES.
ENTRIES are lists (ID SUBJECT AUTHOR RELATIVE-DATE).  When RESUME is
non-nil, offer `j-review--resume-candidate' first and return `resume'
if it is chosen.  Return a commit ID for a candidate, or the trimmed
input otherwise.  The first candidate is the default."
  (let* ((annotations (make-hash-table :test #'equal))
         (choices (mapcar (pcase-lambda (`(,id ,subject ,author ,date))
                            (let ((string (format "%s %s" (substring id 0 7) subject)))
                              (puthash string (format "%s, %s" date author) annotations)
                              (cons string id)))
                          entries))
         (strings (append (when resume (list j-review--resume-candidate)) (mapcar #'car choices)))
         (input (string-trim
                 (completing-read prompt (j-review--commit-table strings annotations) nil nil nil
                                  'j-review--revision-history (car strings)))))
    (cond ((and resume (equal input j-review--resume-candidate)) 'resume)
          ((cdr (assoc input choices)))
          ((string-empty-p input) (user-error "Specify a revision to review"))
          (t input))))

(defun j-review--recent-entries (root)
  "Return recent commit entries for the checkout at ROOT."
  (j-review--recent-commits root (j-review--default-base root j-review-default-base)
                            j-review-recent-commit-limit))

(defun j-review--local-branches (root)
  "Return the names of local branches in the checkout at ROOT."
  (split-string (decode-coding-string
                 (j-review--git-read root "for-each-ref" "--format=%(refname:short)" "refs/heads")
                 'utf-8)
                "\n" t))

(defun j-review--pick (repository)
  "Choose a recent commit in REPOSITORY and review it through HEAD."
  (pcase-let* ((`(,root . ,key) (j-review--repository repository))
               (entries (j-review--recent-entries root))
               (active (gethash key j-review--entries)))
    (unless entries (user-error "No commits to review"))
    (let ((choice (j-review--read-revision "Review from commit: " entries active)))
      (cond ((eq choice 'resume) (j-review--resume-entry active))
            ((string-match-p "\\.\\." choice)
             (j-review--command-open (list :repository root :range choice)))
            (t (j-review--command-open (list :repository root :since choice)))))))

(defun j-review-commit (repository commit)
  "Review COMMIT from REPOSITORY."
  (interactive (let ((root (j-review--current-repository)))
                 (list root (j-review--read-revision
                             "Commit: " (j-review--recent-entries
                                         (car (j-review--repository root)))))))
  (j-review--command-open (list :repository repository :commit commit)))

(defun j-review-range (repository range)
  "Review RANGE from REPOSITORY."
  (interactive (list (j-review--current-repository) (read-string "Range (BASE..TIP): ")))
  (j-review--command-open (list :repository repository :range range)))

(defun j-review-branch (repository branch base)
  "Review BRANCH against BASE from REPOSITORY."
  (interactive
   (let* ((root (car (j-review--repository (j-review--current-repository))))
          (branches (j-review--local-branches root))
          (default (or (j-review--default-base root j-review-default-base) "main")))
     (list root
           (completing-read "Branch: " branches nil nil nil 'j-review--revision-history "HEAD")
           (completing-read (format-prompt "Base branch" default) branches nil nil nil
                            'j-review--revision-history default))))
  (j-review--command-open (list :repository repository :branch branch :base base)))

(defun j-review (&optional menu)
  "Review recent commits in the current checkout.
Choose a commit to review it and every later commit through HEAD, or
enter a revision or a BASE..TIP range.  With prefix argument MENU,
choose a commit, range, branch, or resume command instead."
  (interactive "P")
  (if menu
      (let ((commands '(("Commit" . j-review-commit) ("Range" . j-review-range)
                        ("Branch" . j-review-branch) ("Resume" . j-review-resume))))
        (call-interactively (cdr (assoc (completing-read "Review: " commands nil t) commands))))
    (j-review--pick (j-review--current-repository))))

(transient-define-prefix j-review--actions ()
  "Choose an action for the review in the selected frame."
  [["Move"
    ("n" "Next hunk" j-review-next-hunk :transient t)
    ("p" "Previous hunk" j-review-previous-hunk :transient t)
    ("]" "Next file" j-review-next-file :transient t)
    ("[" "Previous file" j-review-previous-file :transient t)
    ("}" "Next commit" j-review-next-commit :transient t)
    ("{" "Previous commit" j-review-previous-commit :transient t)]
   ["Context"
    ("f" "File" j-review-context-file)
    ("c" "Commit" j-review-context-commit)
    ("r" "Range" j-review-context-range)
    ("R" "Refresh" j-review-refresh-context)
    ("o" "Overview" j-review-overview)
    ("s" "Sidebar" j-review-toggle-sidebar)
    ("e" "Edit story" j-review-edit-story :if (lambda () (fboundp 'j-review-edit-story)))
    ("y" "Copy as Markdown" j-review-copy-context
     :if (lambda () (fboundp 'j-review-copy-context)))]
   ["Review"
    ("a" "Amend" j-review-amend)
    ("h" "Hide" j-review-hide)
    ("q" "End" j-review-end)]])

(defun j-review-dispatch ()
  "Choose a review action, or start a review when none is shown.
In a frame that shows a review, open a menu with one key per action.
Otherwise offer the commands of `j-review'."
  (interactive)
  (if (j-review--visible-entry (selected-frame))
      (call-interactively #'j-review--actions)
    (call-interactively #'j-review)))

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
  (let ((entry (or (j-review--visible-entry (selected-frame))
                   (user-error "This frame is not showing a review"))))
    (j-review--hide-view entry)
    (j-review--report entry 'hide)))

(defun j-review-end (&optional keep-checkout)
  "End the current review and release the resources it owns.
With KEEP-CHECKOUT or a prefix argument leave the current checkout in place."
  (interactive "P")
  (let* ((interactive (called-interactively-p 'interactive))
         (entry (j-review--choose-entry))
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
                      interactive
                      (y-or-n-p "HEAD changed outside j-review.  End and keep the current checkout? "))
           (signal (car failure) (cdr failure))))))
    (j-review--report entry 'end nil :interactive interactive)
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

(defun j-review-overview ()
  "Show range context in the full frame, or return to the review layout.
The overview lists every commit with its message and changed files.
Follow a commit or a path to review it."
  (interactive)
  (let* ((entry (or (j-review--visible-entry (selected-frame))
                    (user-error "Resume the review before showing the overview")))
         (view (j-review--entry-view entry)))
    (setf (j-review--view-overview view) (not (j-review--view-overview view)))
    (j-review--show entry (selected-frame))))

(defun j-review--follow (commit &optional file)
  "Move the review to COMMIT, an index, or to FILE, an index in COMMIT."
  (j-review--go (or (j-review--visible-entry (selected-frame))
                    (user-error "Resume the review before moving"))
                (lambda (selection _position)
                  (if file
                      (j-review--edge-of-file selection commit file)
                    (j-review--edge-of-commit selection commit)))))

(defun j-review-sidebar-select ()
  "Visit the commit or file at point, or fold or unfold a directory."
  (interactive)
  (let* ((node (get-text-property (point) 'j-review-sidebar-node))
         (commit (plist-get node :commit)))
    (pcase (plist-get node :kind)
      ('commit (j-review--follow commit))
      ('file (j-review--follow commit (plist-get node :file)))
      ('dir (j-review-sidebar-fold)))))

(defun j-review-sidebar-click (event)
  "Select the sidebar row clicked by EVENT."
  (interactive "e")
  (let* ((position (event-end event))
         (window (posn-window position))
         (point (posn-point position)))
    (when (and (windowp window) (integer-or-marker-p point))
      (select-window window)
      (goto-char point)
      (j-review-sidebar-select))))

(defun j-review-sidebar-fold ()
  "Fold or unfold the commit or directory row at point."
  (interactive)
  (when-let* ((node (get-text-property (point) 'j-review-sidebar-node))
              (key (plist-get node :fold))
              (entry (j-review--visible-entry (selected-frame))))
    (let* ((session (j-review--entry-session entry))
           (state (j-review--session-sidebar session))
           (folded (plist-get state :folded))
           (opened (plist-get state :opened))
           (line (line-number-at-pos)))
      (if (or (gethash key folded)
              (and (null (cdr key)) (not (gethash (car key) opened))))
          (progn
            (remhash key folded)
            (when (null (cdr key)) (puthash (car key) t opened)))
        (puthash key t folded))
      (j-review--draw-sidebar (j-review--entry-view entry) session (j-review--session-position session))
      (goto-char (point-min))
      (forward-line (1- line)))))

(defun j-review-sidebar-next-row (count)
  "Move COUNT rows forward in the sidebar."
  (interactive "p")
  (beginning-of-line)
  (forward-line count)
  (when (and (eobp) (not (bobp)))
    (forward-line -1)))

(defun j-review-sidebar-previous-row (count)
  "Move COUNT rows backward in the sidebar."
  (interactive "p")
  (j-review-sidebar-next-row (- count)))

(defun j-review-toggle-sidebar ()
  "Toggle the file tree sidebar for the visible review."
  (interactive)
  (let* ((entry (or (j-review--visible-entry (selected-frame))
                    (user-error "Resume the review before toggling the sidebar")))
         (session (j-review--entry-session entry))
         (view (j-review--entry-view entry))
         (state (j-review--session-sidebar session))
         (shown (not (plist-get state :shown))))
    (setf (plist-get state :shown) shown)
    (j-review--sync-sidebar view session (j-review--session-position session))
    (when (and shown (not (j-review--view-overview view))
               (not (window-live-p (j-review--view-sidebar view))))
      (message "Frame too narrow for the sidebar"))))

(defun j-review-refresh-context ()
  "Run the providers again for the current context scope."
  (interactive)
  (j-review--set-context-scope nil t))

(defun j-review-next-hunk (&optional count)
  "Move to the next hunk or file-level stop.
With COUNT, move that many hunks at once."
  (interactive "p")
  (j-review--move 'hunk 1 count))

(defun j-review-previous-hunk (&optional count)
  "Move to the previous hunk or file-level stop.
With COUNT, move that many hunks at once."
  (interactive "p")
  (j-review--move 'hunk -1 count))

(defun j-review-next-file (&optional count)
  "Move to the first reviewable position in the next changed file.
With COUNT, move that many files at once."
  (interactive "p")
  (j-review--move 'file 1 count))

(defun j-review-previous-file (&optional count)
  "Move to the first reviewable position in the previous changed file.
With COUNT, move that many files at once."
  (interactive "p")
  (j-review--move 'file -1 count))

(defun j-review-next-commit (&optional count)
  "Move to the next commit.
With COUNT, move that many commits at once."
  (interactive "p")
  (j-review--move 'commit 1 count))

(defun j-review-previous-commit (&optional count)
  "Move to the previous commit.
With COUNT, move that many commits at once."
  (interactive "p")
  (j-review--move 'commit -1 count))

(provide 'j-review)
;;; j-review.el ends here
