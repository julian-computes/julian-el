;;; j-review-notes.el --- Git notes as j-review context -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Show Git notes from `j-review-notes-ref' in the review context pane.
;; Load this file and enable `j-review-notes-mode'.
;;
;; Range context also starts with a change story: the description of
;; the local branch at the review tip, or else a note on the tip commit
;; in `j-review-notes-story-ref'.

;;; Code:

(require 'j-review)

;;; Get review context

(defcustom j-review-notes-ref "refs/notes/j-review"
  "Git notes ref read by `j-review-notes-mode'."
  :type 'string
  :group 'j-review)

(defcustom j-review-notes-story-ref "refs/notes/j-review-change"
  "Git notes ref that holds a change story on a review's tip commit.
j-review reads it only when no local branch points at the tip."
  :type 'string
  :group 'j-review)

(defun j-review--notes-story-branch (root tip start-branch)
  "Return the local branch in ROOT whose story belongs to TIP, or nil.
Prefer START-BRANCH when several branches point at TIP."
  (pcase-let ((`(,status . ,output)
               (j-review--git root "for-each-ref" "--points-at" tip
                              "--format=%(refname:short)" "refs/heads/")))
    (when (equal status 0)
      (let ((branches (split-string (decode-coding-string output 'utf-8-unix) "\n" t)))
        (if (member start-branch branches) start-branch (car branches))))))

(defun j-review--notes-story (root tip start-branch)
  "Return the change story for TIP in ROOT as a plist.
The plist has `:text', nil when there is no story, and the source:
`:branch' with a branch name, or `:note' with TIP.  START-BRANCH is the
branch that was checked out when the review started."
  (if-let* ((branch (j-review--notes-story-branch root tip start-branch)))
      (pcase-let ((`(,status . ,output)
                   (j-review--git root "config" "--get" (format "branch.%s.description" branch))))
        (list :branch branch
              :text (when (equal status 0)
                      (j-review--notes-nonempty (decode-coding-string output 'utf-8-unix)))))
    (list :note tip
          :text (let ((j-review-notes-ref j-review-notes-story-ref))
                  (when-let* ((text (j-review--note root tip)))
                    (j-review--notes-nonempty text))))))

(defun j-review--notes-nonempty (text)
  "Return TEXT without surrounding whitespace, or nil when nothing is left."
  (let ((trimmed (string-trim text)))
    (unless (string-empty-p trimmed) trimmed)))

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
       (let* ((tip (plist-get request :tip-id))
              (story (when tip
                       (plist-get (j-review--notes-story root tip (plist-get request :start-branch))
                                  :text)))
              (lines (mapconcat
                      (lambda (id)
                        (when-let* ((text (j-review--note root id))
                                    (summary (j-review--note-summary (j-review--notes-sections text))))
                          (format "%s\n%s\n\n" (substring id 0 (min 10 (length id))) summary)))
                      (plist-get request :commit-ids) ""))
              (parts (delq nil (list story (unless (string-empty-p lines) lines)))))
         (when parts
           (mapconcat #'identity parts "\n\n"))))
      (scope
       (when-let* ((text (j-review--note root (plist-get request :commit-id))))
         (let ((sections (j-review--notes-sections text)))
           (if (eq scope 'commit)
               (j-review--note-summary sections)
             (cdr (or (assoc (plist-get request :new-path) (cdr sections))
                      (assoc (plist-get request :old-path) (cdr sections)))))))))))

;;; Edit the change story

(defvar-local j-review--story-target nil
  "Where the story in this buffer is saved: a plist from `j-review--notes-story'.
It also holds `:root', the checkout root.")

(defvar-keymap j-review-story-mode-map
  :doc "Keymap for editing a change story."
  "C-c C-c" #'j-review-story-save
  "C-c C-k" #'j-review-story-cancel)

(define-derived-mode j-review-story-mode text-mode "j-review Story"
  "Edit the change story of a review.
\<j-review-story-mode-map>Press \[j-review-story-save] to save.
Press \[j-review-story-cancel] to cancel.")

(defun j-review--story-source-label (target)
  "Describe where TARGET, a story plist, is stored."
  (if-let* ((branch (plist-get target :branch)))
      (format "description of branch %s" branch)
    (format "note on %s in %s" (substring (plist-get target :note) 0 10) j-review-notes-story-ref)))

(defun j-review-edit-story ()
  "Edit the change story of the review shown in the selected frame.
The story is the description of the local branch at the review tip.
Without such a branch, it is a note on the tip commit in
`j-review-notes-story-ref'."
  (interactive)
  (let* ((entry (or (j-review--visible-entry (selected-frame))
                    (user-error "Resume the review before editing its story")))
         (selection (j-review--session-selection (j-review--entry-session entry)))
         (root (j-review--selection-root selection))
         (target (append (list :root root)
                         (j-review--notes-story root (j-review--selection-tip selection)
                                                (j-review--selection-start-branch selection))))
         (buffer (get-buffer-create "*j-review story*")))
    (with-current-buffer buffer
      (j-review-story-mode)
      (setq default-directory root)
      (erase-buffer)
      (insert (or (plist-get target :text) ""))
      (goto-char (point-min))
      (setq j-review--story-target target)
      (setq header-line-format
            (substitute-command-keys
             (format " Story: %s   \<j-review-story-mode-map>\[j-review-story-save] saves, \[j-review-story-cancel] cancels"
                     (j-review--story-source-label target)))))
    (pop-to-buffer buffer)))

(defun j-review--story-write (target text)
  "Save TEXT as the story at TARGET, removing the story when TEXT is empty."
  (let* ((root (plist-get target :root))
         (branch (plist-get target :branch))
         (key (and branch (format "branch.%s.description" branch)))
         (result
          (cond ((and branch text) (j-review--git-write root "config" key text))
                (branch
                 (let ((unset (j-review--git-write root "config" "--unset" key)))
                   ;; Status 5 means the description was already absent.
                   (if (equal (car unset) 5) (cons 0 "") unset)))
                (text
                 (let ((file (make-temp-file "j-review-story-")))
                   (unwind-protect
                       (let ((coding-system-for-write 'utf-8-unix))
                         (write-region (concat text "\n") nil file nil 'silent)
                         (j-review--git-write root "notes" (concat "--ref=" j-review-notes-story-ref)
                                              "add" "-f" "-F" file (plist-get target :note)))
                     (delete-file file))))
                (t (j-review--git-write root "notes" (concat "--ref=" j-review-notes-story-ref)
                                        "remove" "--ignore-missing" (plist-get target :note))))))
    (unless (equal (car result) 0)
      (user-error "Could not save the story: %s" (cdr result)))))

(defun j-review-story-save ()
  "Save the story in this buffer and show it in the review."
  (interactive)
  (let ((target (or j-review--story-target (user-error "This buffer has no story target")))
        (text (j-review--notes-nonempty (buffer-string))))
    (j-review--story-write target text)
    (quit-window t)
    (cl-incf j-review--context-generation)
    (when (j-review--visible-entry (selected-frame))
      (j-review-refresh-context))
    (message (if text "Saved the story to the %s" "Removed the story from the %s")
             (j-review--story-source-label target))))

(defun j-review-story-cancel ()
  "Close this story buffer without saving."
  (interactive)
  (quit-window t))

(keymap-set j-review-command-map "e" #'j-review-edit-story)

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

(provide 'j-review-notes)
;;; j-review-notes.el ends here
