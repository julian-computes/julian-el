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

(define-derived-mode j-review-mode special-mode "j-review"
  "Major mode for read-only buffers owned by j-review.
Use the review prefix to move, change context, hide, or end the review.")

(define-minor-mode j-review-view-mode
  "Provide the review keys in a historical buffer with a language mode."
  :lighter " j-review"
  :keymap j-review-mode-map)

;;; Amend and replay commits

(defvar j-review-after-rewrite-hook nil
  "Hook called with an event after a successful j-review branch update.
The event includes the repository, branch, old and new tips, and mapping.")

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
    ("R" "Refresh" j-review-refresh-context)]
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
