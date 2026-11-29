;;; j-review-notes.el --- Git notes as j-review context -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Show Git notes from `j-review-notes-ref' in the review context pane.
;; Load this file and enable `j-review-notes-mode'.

;;; Code:

(require 'j-review)

;;; Get review context

(defcustom j-review-notes-ref "refs/notes/j-review"
  "Git notes ref read by `j-review-notes-mode'."
  :type 'string
  :group 'j-review)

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

(provide 'j-review-notes)
;;; j-review-notes.el ends here
