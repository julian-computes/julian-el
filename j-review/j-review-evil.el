;;; j-review-evil.el --- Evil keys for j-review -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Bind Evil normal-state keys in j-review windows:
;;
;;   ]d [d   next and previous hunk
;;   ]f [f   next and previous file
;;   ]r [r   next and previous commit
;;   q       hide the review, in read-only review panes only
;;   o       show the overview or return to the layout, in read-only
;;           review panes only
;;   gm      start or stop a narration clip, once j-review-narrate is
;;           loaded; it replaces `evil-middle-of-visual-line' in review
;;           windows only
;;
;; The keys take a count, so 3]d moves three hunks.  In the live source
;; pane of a synchronized review they apply only in the review's window,
;; so other windows on the same buffer keep their usual bindings.
;;
;; Load this file with (require 'j-review-evil).  It does not load Evil.
;; Loaded after Evil, it binds the keys at once; otherwise it binds them
;; when Evil mode first starts.

;;; Code:

(require 'j-review)

(declare-function evil-define-key* "evil-core" (state keymap key def &rest bindings))
(declare-function evil-normalize-keymaps "evil-core" (&optional state))

(defconst j-review-evil--movement-keys
  '(("]d" . j-review-next-hunk) ("[d" . j-review-previous-hunk)
    ("]f" . j-review-next-file) ("[f" . j-review-previous-file)
    ("]r" . j-review-next-commit) ("[r" . j-review-previous-commit))
  "Evil keys and the review movement commands they run.")

(defconst j-review-evil--library-keys
  '((j-review-narrate ("gm" . j-review-narrate-talk)))
  "Evil keys of optional j-review libraries, bound once each library loads.")

(defvar j-review-evil--bound nil
  "Non-nil once the review keys are bound in Evil's states.")

(defun j-review-evil--bind (key command)
  "Bind KEY to COMMAND in read-only review panes and the review's live source."
  (let ((key (kbd key)))
    (evil-define-key* '(normal motion) j-review-mode-map key command)
    ;; Read-only panes own `j-review-mode-map'.  The live source pane gets
    ;; the keys from the window-scoped source map, filtered to the review
    ;; window.
    (evil-define-key* '(normal motion) j-review--source-map key
                      `(menu-item "" ,command :filter j-review--source-prefix))))

(defun j-review-evil--bind-libraries (&optional _file)
  "Bind the keys of the optional j-review libraries that are loaded."
  (when j-review-evil--bound
    (dolist (library j-review-evil--library-keys)
      (when (featurep (car library))
        (dolist (binding (cdr library))
          (j-review-evil--bind (car binding) (cdr binding)))))))

(defun j-review-evil-setup ()
  "Bind the review keys in Evil's normal and motion states."
  (dolist (binding j-review-evil--movement-keys)
    (j-review-evil--bind (car binding) (cdr binding)))
  (evil-define-key* '(normal motion) j-review-mode-map "q" #'j-review-hide)
  (evil-define-key* '(normal motion) j-review-mode-map "o" #'j-review-overview)
  (evil-define-key* '(normal motion) j-review-sidebar-mode-map
    (kbd "RET") #'j-review-sidebar-select
    (kbd "<return>") #'j-review-sidebar-select
    (kbd "TAB") #'j-review-sidebar-fold
    (kbd "<tab>") #'j-review-sidebar-fold
    (kbd "<down-mouse-1>") #'ignore
    "n" #'j-review-sidebar-next-row
    "p" #'j-review-sidebar-previous-row)
  (setq j-review-evil--bound t)
  (j-review-evil--bind-libraries)
  (add-hook 'after-load-functions #'j-review-evil--bind-libraries)
  ;; Evil caches each buffer's keymaps, so refresh them when a live source
  ;; buffer joins or leaves a review.
  (add-hook 'j-review--source-change-hook #'evil-normalize-keymaps))

(defun j-review-evil--setup-once ()
  "Bind the review keys the first time Evil mode starts."
  (remove-hook 'evil-mode-hook #'j-review-evil--setup-once)
  (j-review-evil-setup))

(if (featurep 'evil)
    (j-review-evil-setup)
  (add-hook 'evil-mode-hook #'j-review-evil--setup-once))

(provide 'j-review-evil)
;;; j-review-evil.el ends here
