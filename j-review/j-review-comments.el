;;; j-review-comments.el --- Review comments for j-review -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Leave comments anchored to the code during a review, and turn them
;; into a Markdown transcript to hand to an agent or anyone else.
;; Load this file with (require 'j-review-comments).
;;
;; Each review has at most one comment session.  It starts with the
;; first comment and saves its log under
;; <git-common-dir>/j-review/sessions/ as it goes.  Other libraries add
;; comments and log entries through `j-review-comments-add',
;; `j-review-comments-resolve', and `j-review-comments-log'.

;;; Code:

(require 'j-review)

(defcustom j-review-comments-excerpt-lines 15
  "Maximum number of code lines saved with each comment's anchor."
  :type 'natnum
  :group 'j-review)

(defcustom j-review-comments-order 'time
  "Default order of comment transcripts.
`time' lists comments and other log entries as they happened.
`location' groups comments by commit, file, and starting line."
  :type '(choice (const :tag "Time" time) (const :tag "Location" location))
  :group 'j-review)

(defvar j-review-comments-piece-functions nil
  "Functions that split a comment into anchored transcript pieces.
Each is called with a folded comment plist and the session's log
entries.  It returns nil to leave the comment to the next function, or
a list of piece plists with `:anchor', `:time', `:text', and optional
`:notes', a list of strings shown after the text in location order.")

(defvar j-review-comments-finish-functions nil
  "Functions called with a checkout root just before its session stops.
A session stops when it is finished or when its review ends.  The
functions may still add entries to the session.")

;;; Sessions and the log

(cl-defstruct (j-review-comments--session (:constructor j-review-comments--make-session))
  root directory entries (next-id 1) finished buffer order)

(defvar j-review-comments--sessions (make-hash-table :test #'equal)
  "Comment sessions of active reviews, indexed by checkout root.")

(defvar j-review-comments--by-directory (make-hash-table :test #'equal)
  "Every comment session of this Emacs session, indexed by directory.")

(defvar j-review-comments--last-buffers (make-hash-table :test #'equal)
  "The transcript buffer of each root's last finished session.")

(defconst j-review-comments--internal-types
  '(session comment comment-resolve comment-edit comment-delete rewrite finish)
  "Log entry types that the transcript does not list as actions.")

(defun j-review-comments--entry (root)
  "Return the active review whose checkout root is ROOT, or nil."
  (cl-loop for entry being the hash-values of j-review--entries
           when (equal root (j-review--selection-root
                             (j-review--session-selection (j-review--entry-session entry))))
           return entry))

(defun j-review-comments--current-entry ()
  "Return the review shown in the selected frame, or the only active review."
  (or (j-review--visible-entry (selected-frame))
      (and (= (hash-table-count j-review--entries) 1)
           (cl-loop for entry being the hash-values of j-review--entries return entry))))

(defun j-review-comments--current-root (&optional noerror)
  "Return the checkout root of the current review.
Signal a user error when there is none, unless NOERROR is non-nil."
  (if-let* ((entry (j-review-comments--current-entry)))
      (j-review--selection-root (j-review--session-selection (j-review--entry-session entry)))
    (unless noerror
      (user-error "Comments need an active review"))))

(defun j-review-comments--sessions-directory (root)
  "Return the directory that holds comment sessions for checkout ROOT."
  (expand-file-name
   "j-review/sessions"
   (j-review--decode-path
    (string-trim-right (j-review--git-read root "rev-parse" "--path-format=absolute"
                                           "--git-common-dir")))))

(defun j-review-comments--selection-info (selection)
  "Describe SELECTION for a session's first log entry."
  (list :kind (j-review--selection-kind selection)
        :labels (copy-sequence (j-review--selection-labels selection))
        :commit-count (length (j-review--selection-commits selection))))

(defun j-review-comments--create (root)
  "Create and return the comment session for the active review at ROOT."
  (let* ((entry (or (j-review-comments--entry root)
                    (user-error "Comments need an active review")))
         (selection (j-review--session-selection (j-review--entry-session entry)))
         (parent (j-review-comments--sessions-directory root))
         (time (float-time))
         (stem (format-time-string "%Y%m%dT%H%M%S" time))
         (name stem)
         (suffix 1))
    (make-directory parent t)
    (while (file-exists-p (expand-file-name name parent))
      (setq suffix (1+ suffix)
            name (format "%s-%d" stem suffix)))
    (let* ((directory (file-name-as-directory (expand-file-name name parent)))
           (session (j-review-comments--make-session :root root :directory directory)))
      (make-directory directory)
      (puthash root session j-review-comments--sessions)
      (puthash directory session j-review-comments--by-directory)
      (j-review-comments--append
       session (list :type 'session :version 1 :time time :repository root
                     :selection (j-review-comments--selection-info selection)))
      session)))

(defun j-review-comments--session (root &optional create)
  "Return the comment session of the review at ROOT.
Create it when CREATE is non-nil and it does not exist yet."
  (or (gethash root j-review-comments--sessions)
      (and create (j-review-comments--create root))))

(defun j-review-comments--log-file (directory)
  "Return the log file of the session saved in DIRECTORY."
  (expand-file-name "events.eld" directory))

(defun j-review-comments--append (session entry)
  "Append ENTRY to SESSION's log on disk and in memory."
  (let ((print-length nil)
        (print-level nil)
        (print-circle nil)
        (print-escape-newlines t)
        (print-escape-control-characters t)
        (print-escape-multibyte nil)
        (coding-system-for-write 'utf-8-unix))
    (write-region (concat (prin1-to-string entry) "\n") nil
                  (j-review-comments--log-file (j-review-comments--session-directory session))
                  'append 'silent))
  (push entry (j-review-comments--session-entries session))
  (j-review-comments--refresh session)
  entry)

(defun j-review-comments--read-log (directory)
  "Return the log entries saved in DIRECTORY, oldest first.
Skip lines that do not read as an entry, such as a partial last line."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix))
      (insert-file-contents (j-review-comments--log-file directory)))
    (goto-char (point-min))
    (let (entries)
      (while (not (eobp))
        (let ((line (buffer-substring-no-properties (point) (line-end-position))))
          (condition-case nil
              (let ((read (read-from-string line)))
                (when (and (consp (car read)) (plist-get (car read) :type)
                           (string-blank-p (substring line (cdr read))))
                  (push (car read) entries)))
            ((error end-of-file) nil)))
        (forward-line 1))
      (nreverse entries))))

(defun j-review-comments--entries (session)
  "Return SESSION's log entries, oldest first."
  (reverse (j-review-comments--session-entries session)))

(defun j-review-comments--fold (entries)
  "Return the comments in log ENTRIES with their latest bodies, oldest first.
Deleted comments are left out."
  (let ((table (make-hash-table))
        order)
    (dolist (entry entries)
      (let* ((id (plist-get entry :id))
             (comment (and id (gethash id table))))
        (pcase (plist-get entry :type)
          ('comment
           (puthash id (copy-sequence entry) table)
           (push id order))
          ((or 'comment-resolve 'comment-edit)
           (when comment
             (puthash id (plist-put (copy-sequence comment) :body (plist-get entry :body)) table)))
          ('comment-delete (remhash id table)))))
    (delq nil (mapcar (lambda (id) (gethash id table)) (nreverse order)))))

(defun j-review-comments--session-of (id)
  "Return the session of comment ID, a cons of directory and number."
  (or (and (consp id) (gethash (car id) j-review-comments--by-directory))
      (user-error "Unknown comment: %S" id)))

(defun j-review-comments--check-body (body)
  "Signal an error unless BODY is a valid comment body."
  (unless (and (consp body) (memq (car body) '(:text :segments :pending :failed)))
    (error "Invalid comment body: %S" body)))

;;; Anchor comments to the code

(defun j-review-comments--lines (text start end)
  "Return lines START through END of TEXT, capped for an excerpt.
The result is (EXCERPT . OMITTED), where OMITTED counts the lines left
out by `j-review-comments-excerpt-lines'."
  (let* ((lines (split-string text "\n"))
         (wanted (cl-subseq lines (min (1- start) (length lines)) (min end (length lines))))
         (kept (cl-subseq wanted 0 (min (length wanted) j-review-comments-excerpt-lines))))
    (cons (string-join kept "\n") (- (length wanted) (length kept)))))

(defun j-review-comments--blob-text (selection file side)
  "Return the text of FILE's SIDE, `old' or `new', in SELECTION."
  (let ((bytes (j-review--file-bytes selection file)))
    (decode-coding-string (if (eq side 'old) (car bytes) (cdr bytes)) 'utf-8-unix)))

(defun j-review-comments--region-lines (entry)
  "Return the side and lines of the active region in ENTRY's review panes.
The result is (SIDE START END TEXT), or nil without such a region."
  (when-let* ((view (j-review--entry-view entry))
              ((and mark-active (mark t) (/= (point) (mark t))))
              (side (cond ((eq (selected-window) (j-review--view-left view)) 'old)
                          ((eq (selected-window) (j-review--view-right view)) 'new))))
    (save-restriction
      (widen)
      (let* ((begin (region-beginning))
             (end (region-end))
             (end (if (and (> end begin) (save-excursion (goto-char end) (bolp))) (1- end) end))
             (start-line (line-number-at-pos begin t))
             (end-line (line-number-at-pos end t)))
        (list side start-line end-line
              (buffer-substring-no-properties
               (save-excursion (goto-char begin) (line-beginning-position))
               (save-excursion (goto-char end) (line-end-position))))))))

(defun j-review-comments-anchor (&optional root position)
  "Return an anchor for the review at ROOT.
ROOT defaults to the current review.  POSITION is the `:position'
plist of a review event.  Without it, use the selected lines in a
review pane, or else the review's saved position.  The anchor saves
the commit, paths, line range, hunk position, and a code excerpt."
  (let* ((root (or root (j-review-comments--current-root)))
         (entry (or (j-review-comments--entry root) (user-error "Comments need an active review")))
         (selection (j-review--session-selection (j-review--entry-session entry)))
         (region (and (not position) (j-review-comments--region-lines entry)))
         (point (if position
                    (j-review--make-position (plist-get position :commit-index)
                                             (plist-get position :file-index)
                                             (plist-get position :hunk))
                  (j-review--session-position (j-review--entry-session entry))))
         (described (j-review--event-position selection point))
         (file (j-review--file-at selection point))
         (anchor (list :commit-index (plist-get described :commit-index)
                       :commit-id (plist-get described :commit-id)
                       :subject (plist-get described :subject)
                       :file-index (plist-get described :file-index)
                       :old-path (plist-get described :old-path)
                       :new-path (plist-get described :new-path)
                       :hunk (plist-get described :hunk)
                       :hunk-count (plist-get described :hunk-count))))
    (cond
     ((null file) (append (list :kind 'commit) anchor))
     (region
      (pcase-let* ((`(,side ,start ,end ,text) region)
                   (`(,excerpt . ,omitted) (j-review-comments--lines text 1 (1+ (- end start)))))
        (append (list :kind 'selection :side side :start start :end end
                      :excerpt excerpt :omitted omitted)
                anchor)))
     ((plist-get described :hunk)
      (let* ((new (plist-get described :new-lines))
             (side (if (>= (cdr new) (car new)) 'new 'old))
             (lines (if (eq side 'new) new (plist-get described :old-lines)))
             (excerpt (j-review-comments--lines (j-review-comments--blob-text selection file side)
                                                (car lines) (cdr lines))))
        (append (list :kind 'hunk :side side :start (car lines) :end (cdr lines)
                      :excerpt (car excerpt) :omitted (cdr excerpt))
                anchor)))
     (t (append (list :kind 'file) anchor)))))

;;; Accept comments from other libraries

(cl-defun j-review-comments-add (source &key anchor body root time)
  "Add a comment from SOURCE to the review's session and return its ID.
SOURCE is `typed', `voice', or another library's label.  ANCHOR comes
from `j-review-comments-anchor' and defaults to the current position.
BODY is (:text STRING), (:segments ((START END TEXT) ...)), (:pending),
or (:failed REASON), and defaults to (:pending).  ROOT names the
review's checkout and defaults to the current review.  TIME is when
the comment began, as from `float-time', and defaults to now.  Create
the session if needed.  The ID is a cons of the session directory and
the comment's number."
  (let* ((root (or root (j-review-comments--current-root)))
         (anchor (or anchor (j-review-comments-anchor root)))
         (body (or body (list :pending)))
         (session (progn (j-review-comments--check-body body)
                         (j-review-comments--session root t)))
         (number (j-review-comments--session-next-id session)))
    (cl-incf (j-review-comments--session-next-id session))
    (j-review-comments--append session (list :type 'comment :id number :time (or time (float-time))
                                             :source source :anchor anchor :body body))
    (cons (j-review-comments--session-directory session) number)))

(defun j-review-comments-resolve (id body)
  "Replace the body of comment ID with BODY.
BODY is (:text STRING), (:segments ((START END TEXT) ...)),
\(:pending), or (:failed REASON).  The change is saved even after the
session is finished, so late results stay in the record."
  (j-review-comments--check-body body)
  (j-review-comments--append (j-review-comments--session-of id)
                             (list :type 'comment-resolve :id (cdr id) :time (float-time) :body body)))

(defun j-review-comments-delete (id)
  "Delete comment ID from its session's transcript.
The log keeps the comment and adds a deletion entry."
  (j-review-comments--append (j-review-comments--session-of id)
                             (list :type 'comment-delete :id (cdr id) :time (float-time))))

(defun j-review-comments-log (type plist &optional root)
  "Add a timed entry of TYPE with the fields of PLIST to a session's log.
ROOT names the review's checkout and defaults to the current review.
Create the session if needed.  The transcript lists the entry in time
order when PLIST has `:summary', with the location of any `:anchor'."
  (j-review-comments--append (j-review-comments--session (or root (j-review-comments--current-root)) t)
                             (append (list :type type :time (float-time)) plist)))

(defun j-review-comments-directory (&optional root)
  "Return the directory of the session of the review at ROOT.
ROOT defaults to the current review.  Create the session if needed."
  (j-review-comments--session-directory
   (j-review-comments--session (or root (j-review-comments--current-root)) t)))

(defun j-review-comments-session-entries (&optional root)
  "Return the log entries of the session at ROOT, oldest first, or nil.
ROOT defaults to the current review."
  (when-let* ((session (gethash (or root (j-review-comments--current-root))
                                j-review-comments--sessions)))
    (j-review-comments--entries session)))

(defun j-review-comments-id (root number)
  "Return the ID of comment NUMBER in the session of the review at ROOT."
  (when-let* ((session (gethash root j-review-comments--sessions)))
    (cons (j-review-comments--session-directory session) number)))

;;; Produce the transcript

(defun j-review-comments--short (id)
  "Return the abbreviated commit ID."
  (substring id 0 (min 10 (length id))))

(defun j-review-comments--map-commit (id mappings)
  "Return commit ID after applying each old-to-new alist in MAPPINGS."
  (dolist (mapping mappings id)
    (setq id (alist-get id mapping id nil #'equal))))

(defun j-review-comments--commit-label (anchor mappings)
  "Describe ANCHOR's commit after MAPPINGS, noting its original ID."
  (let* ((original (plist-get anchor :commit-id))
         (current (j-review-comments--map-commit original mappings)))
    (concat (format "Commit `%s` %s" (j-review-comments--short current) (plist-get anchor :subject))
            (unless (equal current original)
              (format " (originally `%s`)" (j-review-comments--short original))))))

(defun j-review-comments--path-label (anchor)
  "Describe the paths of ANCHOR, or return nil when it has none."
  (let ((old (plist-get anchor :old-path))
        (new (plist-get anchor :new-path)))
    (cond ((and old new (not (equal old new)))
           (format "`%s` → `%s`" (j-review--label-path old) (j-review--label-path new)))
          (new (format "`%s`" (j-review--label-path new)))
          (old (format "`%s` (deleted)" (j-review--label-path old))))))

(defun j-review-comments--lines-label (anchor)
  "Describe the lines of ANCHOR, or return nil when it has none."
  (let ((start (plist-get anchor :start))
        (end (plist-get anchor :end))
        (hunk (plist-get anchor :hunk)))
    (pcase (plist-get anchor :kind)
      ('file "whole file")
      ((and kind (or 'hunk 'selection))
       (concat (if (eq kind 'selection) "selected " "")
               (if (eq (plist-get anchor :side) 'old) "old " "")
               (if (= start end) (format "line %d" start) (format "lines %d-%d" start end))
               (when hunk
                 (format ", hunk %d of %d" (1+ hunk) (plist-get anchor :hunk-count))))))))

(defun j-review-comments--location (anchor mappings)
  "Describe ANCHOR on one line after MAPPINGS."
  (string-join (delq nil (list (j-review-comments--commit-label anchor mappings)
                               (j-review-comments--path-label anchor)
                               (j-review-comments--lines-label anchor)))
               ", "))

(defun j-review-comments--fence (text)
  "Return a code fence longer than any backtick run in TEXT."
  (let ((longest 2)
        (start 0))
    (while (string-match "`+" text start)
      (setq longest (max longest (- (match-end 0) (match-beginning 0)))
            start (match-end 0)))
    (make-string (1+ longest) ?`)))

(defun j-review-comments--excerpt (anchor)
  "Return ANCHOR's excerpt as a fenced Markdown block, or nil."
  (when-let* ((excerpt (plist-get anchor :excerpt)))
    (let ((fence (j-review-comments--fence excerpt))
          (omitted (or (plist-get anchor :omitted) 0)))
      (concat fence "\n" excerpt "\n" fence
              (when (> omitted 0)
                (format "\n\n(%d more line%s)" omitted (if (= omitted 1) "" "s")))))))

(defun j-review-comments--source-label (source)
  "Describe comment SOURCE."
  (pcase source
    ('typed "Typed comment")
    ('voice "Spoken comment")
    (_ (format "Comment from %s" source))))

(defun j-review-comments--body-text (body)
  "Return the text of a resolved BODY, or nil for a pending or failed one."
  (pcase body
    (`(:text ,text) text)
    (`(:segments ,segments)
     (string-join (mapcar (lambda (segment) (string-trim (nth 2 segment))) segments) " "))))

(defun j-review-comments--body-status (body)
  "Return a Markdown note for a pending or failed BODY, or nil."
  (pcase body
    (`(:pending) "_Pending._")
    (`(:failed ,reason) (format "_Failed: %s_" reason))))

(defun j-review-comments--pieces (comment entries bodies)
  "Return the transcript pieces of COMMENT from log ENTRIES.
BODIES maps comment numbers to bodies that replace the logged ones."
  (let* ((override (assq (plist-get comment :id) bodies))
         (comment (if override (plist-put (copy-sequence comment) :body (cdr override)) comment))
         (body (plist-get comment :body)))
    (mapcar (lambda (piece) (append (list :comment comment) piece))
            (or (and (j-review-comments--body-text body)
                     (run-hook-with-args-until-success 'j-review-comments-piece-functions
                                                       comment entries))
                (list (list :anchor (plist-get comment :anchor) :time (plist-get comment :time)
                            :text (or (j-review-comments--body-text body)
                                      (j-review-comments--body-status body))))))))

(defun j-review-comments--clock (time)
  "Format TIME as a time of day."
  (format-time-string "%H:%M:%S" time))

(defun j-review-comments--selection-label (selection)
  "Describe the reviewed SELECTION plist from a session entry."
  (let ((labels (plist-get selection :labels))
        (count (plist-get selection :commit-count)))
    (format "%s, %d commit%s"
            (pcase (plist-get selection :kind)
              ('commit (format "commit `%s`" (car labels)))
              ('range (format "range `%s`" (string-join labels "..")))
              ('branch (format "branch `%s` against `%s`" (nth 1 labels) (nth 0 labels)))
              ('since (format "`%s` through `%s`" (nth 0 labels) (nth 1 labels)))
              (kind (format "%s %s" kind (string-join labels " "))))
            count (if (= count 1) "" "s"))))

(defun j-review-comments--header (info order)
  "Return the transcript header for session INFO in ORDER."
  (concat "# Review comments\n\n"
          (format "- Repository: `%s`\n" (plist-get info :repository))
          (format "- Reviewed: %s\n" (j-review-comments--selection-label (plist-get info :selection)))
          (format "- Started: %s\n" (format-time-string "%Y-%m-%d %H:%M:%S %z" (plist-get info :time)))
          (format "- Order: %s\n" order)))

(defun j-review-comments--piece-block (piece heading mappings &optional notes)
  "Return the Markdown block for PIECE under HEADING.
Name its location after MAPPINGS unless HEADING already does.  Show the
piece's notes when NOTES is non-nil."
  (let ((anchor (plist-get piece :anchor)))
    (string-join
     (delq nil (list heading
                     (when (string-prefix-p "## " heading)
                       (j-review-comments--location anchor mappings))
                     (j-review-comments--excerpt anchor)
                     (plist-get piece :text)
                     (when (and notes (plist-get piece :notes))
                       (mapconcat (lambda (note) (concat "- " note)) (plist-get piece :notes) "\n"))))
     "\n\n")))

(defun j-review-comments--piece-title (piece)
  "Return the source and time of PIECE for a heading."
  (format "%s · %s"
          (j-review-comments--source-label (plist-get (plist-get piece :comment) :source))
          (j-review-comments--clock (plist-get piece :time))))

(defun j-review-comments--render-time (pieces actions mappings)
  "Return the time-ordered blocks for PIECES and ACTIONS after MAPPINGS."
  (let ((items (sort (append (mapcar (lambda (piece) (cons (plist-get piece :time) piece)) pieces)
                             (mapcar (lambda (action) (cons (plist-get action :time) action)) actions))
                     (lambda (a b) (< (car a) (car b)))))
        blocks actions-run)
    (dolist (item items)
      (let ((value (cdr item)))
        (if (plist-member value :comment)
            (progn
              (when actions-run
                (push (string-join (nreverse actions-run) "\n") blocks)
                (setq actions-run nil))
              (push (j-review-comments--piece-block
                     value (concat "## " (j-review-comments--piece-title value)) mappings)
                    blocks))
          (push (concat "- " (j-review-comments--clock (plist-get value :time)) " "
                        (plist-get value :summary)
                        (when-let* ((anchor (plist-get value :anchor)))
                          (concat ": " (j-review-comments--location anchor mappings))))
                actions-run))))
    (when actions-run
      (push (string-join (nreverse actions-run) "\n") blocks))
    (nreverse blocks)))

(defun j-review-comments--location-key (piece)
  "Return the sort key of PIECE in location order."
  (let ((anchor (plist-get piece :anchor)))
    (list (or (plist-get anchor :commit-index) 0)
          (or (plist-get anchor :file-index) -1)
          (or (plist-get anchor :start) 0)
          (plist-get piece :time))))

(defun j-review-comments--key< (a b)
  "Return non-nil when sort key A comes before sort key B."
  (cl-loop for x in a for y in b
           if (< x y) return t
           if (> x y) return nil))

(defun j-review-comments--render-location (pieces mappings)
  "Return the location-ordered blocks for PIECES after MAPPINGS."
  (let ((sorted (sort (copy-sequence pieces)
                      (lambda (a b) (j-review-comments--key< (j-review-comments--location-key a)
                                                             (j-review-comments--location-key b)))))
        blocks commit file)
    (dolist (piece sorted)
      (let* ((anchor (plist-get piece :anchor))
             (key (j-review-comments--location-key piece)))
        (unless (equal (car key) commit)
          (setq commit (car key) file nil)
          (push (concat "## " (j-review-comments--commit-label anchor mappings)) blocks))
        (when (and (>= (nth 1 key) 0) (not (equal (nth 1 key) file)))
          (setq file (nth 1 key))
          (push (concat "### " (j-review-comments--path-label anchor)) blocks))
        (push (j-review-comments--piece-block
               piece
               (format "#### %s · %s"
                       (if (plist-get anchor :file-index)
                           (j-review-comments--capitalize (j-review-comments--lines-label anchor))
                         "Commit")
                       (j-review-comments--piece-title piece))
               mappings t)
              blocks)))
    (nreverse blocks)))

(defun j-review-comments--capitalize (string)
  "Return STRING with its first character in upper case."
  (if (string-empty-p string) string
    (concat (upcase (substring string 0 1)) (substring string 1))))

(defun j-review-comments-render (entries order &optional bodies)
  "Return the Markdown transcript of the session log ENTRIES in ORDER.
ORDER is `time' or `location'.  BODIES is an alist from comment number
to a body that replaces the logged one, such as another engine's result.
The result depends only on the arguments."
  (let* ((info (cl-find 'session entries :key (lambda (entry) (plist-get entry :type))))
         (mappings (delq nil (mapcar (lambda (entry)
                                       (and (eq (plist-get entry :type) 'rewrite)
                                            (plist-get entry :mapping)))
                                     entries)))
         (pieces (mapcan (lambda (comment) (j-review-comments--pieces comment entries bodies))
                         (j-review-comments--fold entries)))
         (actions (cl-remove-if (lambda (entry)
                                  (or (memq (plist-get entry :type) j-review-comments--internal-types)
                                      (not (plist-get entry :summary))))
                                entries))
         (blocks (if (eq order 'location)
                     (j-review-comments--render-location pieces mappings)
                   (j-review-comments--render-time pieces actions mappings))))
    (concat (j-review-comments--header info order)
            (if blocks
                (concat "\n" (string-join blocks "\n\n") "\n")
              "\nNo comments.\n"))))

;;; Export the transcript

(defvar-keymap j-review-comments-transcript-mode-map
  :doc "Keymap for review comment transcripts."
  "C-c C-w" #'j-review-comments-save
  "C-c M-w" #'j-review-comments-copy)

(define-minor-mode j-review-comments-transcript-mode
  "Copy or save a review comment transcript.
\\<j-review-comments-transcript-mode-map>\\[j-review-comments-copy] copies \
the transcript and \\[j-review-comments-save] saves it to a file."
  :lighter " Transcript")

(defun j-review-comments--new-transcript-buffer (directory)
  "Create a transcript buffer for the session saved in DIRECTORY."
  (generate-new-buffer (format "*j-review comments %s*"
                               (file-name-nondirectory (directory-file-name directory)))))

(defun j-review-comments--live-transcript-buffer (session)
  "Return SESSION's transcript buffer, creating it if needed."
  (let ((buffer (j-review-comments--session-buffer session)))
    (if (buffer-live-p buffer) buffer
      (j-review-comments--new-transcript-buffer (j-review-comments--session-directory session)))))

(defun j-review-comments--fill (buffer text editable)
  "Show transcript TEXT in BUFFER, editable when EDITABLE is non-nil."
  (with-current-buffer buffer
    (let ((line (line-number-at-pos))
          (inhibit-read-only t))
      (unless (derived-mode-p 'text-mode)
        (if (fboundp 'markdown-mode) (markdown-mode) (text-mode)))
      (j-review-comments-transcript-mode 1)
      (erase-buffer)
      (insert text)
      (goto-char (point-min))
      (forward-line (1- line))
      (set-buffer-modified-p nil)
      (setq buffer-read-only (not editable)))
    buffer))

(defun j-review-comments--refresh (session)
  "Render SESSION's live transcript again when it is shown."
  (let ((buffer (j-review-comments--session-buffer session)))
    (when (and (buffer-live-p buffer) (not (j-review-comments--session-finished session)))
      (j-review-comments--fill buffer
                               (j-review-comments-render (j-review-comments--entries session)
                                                         (j-review-comments--session-order session))
                               nil))))

(defun j-review-comments--read-order (ask)
  "Return a transcript order, prompting for it when ASK is non-nil."
  (if ask
      (intern (completing-read "Transcript order: " '("time" "location") nil t nil nil
                               (symbol-name j-review-comments-order)))
    j-review-comments-order))

(defun j-review-comments--finish (session order)
  "Finish SESSION and return its editable transcript buffer in ORDER."
  (let ((root (j-review-comments--session-root session))
        (buffer (j-review-comments--live-transcript-buffer session)))
    (run-hook-with-args 'j-review-comments-finish-functions root)
    (j-review-comments--append session (list :type 'finish :time (float-time)))
    (setf (j-review-comments--session-finished session) t
          (j-review-comments--session-order session) order
          (j-review-comments--session-buffer session) buffer)
    (when (eq (gethash root j-review-comments--sessions) session)
      (remhash root j-review-comments--sessions))
    (puthash root buffer j-review-comments--last-buffers)
    (j-review-comments--fill buffer (j-review-comments-render (j-review-comments--entries session) order) t)
    buffer))

(defun j-review-comments-transcript (&optional ask)
  "Show the transcript of the current review's comment session.
The view is read-only and updates as the session changes.  With prefix
argument ASK, choose time or location order instead of
`j-review-comments-order'."
  (interactive "P")
  (let* ((root (j-review-comments--current-root))
         (session (gethash root j-review-comments--sessions))
         (finished (gethash root j-review-comments--last-buffers)))
    (cond
     (session
      (let ((buffer (j-review-comments--live-transcript-buffer session)))
        (setf (j-review-comments--session-order session)
              (if (or ask (not (j-review-comments--session-order session)))
                  (j-review-comments--read-order ask)
                (j-review-comments--session-order session))
              (j-review-comments--session-buffer session) buffer)
        (j-review-comments--refresh session)
        (pop-to-buffer buffer)
        buffer))
     ((buffer-live-p finished) (pop-to-buffer finished) finished)
     (t (user-error "This review has no comments yet")))))

(defun j-review-comments-finish (&optional ask)
  "Finish the current review's comment session and open its transcript.
The transcript buffer is editable and no longer updates.  The session
takes no new entries, and a later comment starts a new session.  With
prefix argument ASK, choose time or location order."
  (interactive "P")
  (let* ((root (j-review-comments--current-root))
         (session (or (gethash root j-review-comments--sessions)
                      (user-error "This review has no comments to finish"))))
    (pop-to-buffer (j-review-comments--finish session (j-review-comments--read-order ask)))))

(defun j-review-comments-copy ()
  "Copy the text of this transcript buffer to the kill ring."
  (interactive)
  (kill-new (buffer-substring-no-properties (point-min) (point-max)))
  (message "Copied the transcript"))

(defun j-review-comments-save (file)
  "Save the text of this transcript buffer to FILE."
  (interactive
   (list (read-file-name "Save transcript to: " nil nil nil
                         (concat (string-trim (buffer-name) "\\*j-review comments "
                                              "\\*\\(?:<[0-9]+>\\)?")
                                 ".md"))))
  (when (and (called-interactively-p 'interactive) (file-exists-p file)
             (not (y-or-n-p (format "%s exists.  Replace it? " file))))
    (user-error "Transcript not saved"))
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region (point-min) (point-max) file nil 'silent))
  (message "Saved the transcript to %s" file))

;;; Reopen a saved session

(defun j-review-comments--saved-sessions (root)
  "Return the saved session directories for checkout ROOT, newest first."
  (let ((parent (j-review-comments--sessions-directory root)))
    (when (file-directory-p parent)
      (sort (cl-remove-if-not
             (lambda (directory) (file-exists-p (j-review-comments--log-file directory)))
             (directory-files parent t "\\`[0-9]\\{8\\}T[0-9]\\{6\\}"))
            (lambda (a b) (string> a b))))))

(defun j-review-comments--describe-saved (directory)
  "Describe the saved session in DIRECTORY for completion."
  (let* ((comments (j-review-comments--fold (j-review-comments--read-log directory)))
         (first (cl-some (lambda (comment) (j-review-comments--body-text (plist-get comment :body)))
                         comments)))
    (format "%d comment%s%s" (length comments) (if (= (length comments) 1) "" "s")
            (if first (concat ": " (truncate-string-to-width
                                    (car (split-string first "\n")) 50 nil nil "…"))
              ""))))

(defun j-review-comments-read-session (prompt)
  "Read a saved session of the current checkout with PROMPT.
Return its directory."
  (let* ((root (or (j-review-comments--current-root t)
                   (car (j-review--repository default-directory))))
         (directories (or (j-review-comments--saved-sessions root)
                          (user-error "No saved comment sessions in %s" root)))
         (choices (mapcar (lambda (directory)
                            (cons (format "%s  %s" (file-name-nondirectory directory)
                                          (j-review-comments--describe-saved directory))
                                  directory))
                          directories)))
    (cdr (assoc (completing-read prompt (j-review--commit-table (mapcar #'car choices)
                                                                (make-hash-table :test #'equal))
                                 nil t nil nil (caar choices))
                choices))))

(defun j-review-comments-render-saved (directory order &optional bodies)
  "Return a new transcript buffer for the session saved in DIRECTORY.
Render it in ORDER with BODIES as for `j-review-comments-render'.  The
saved log is only read."
  (let ((text (j-review-comments-render (j-review-comments--read-log directory) order bodies)))
    (j-review-comments--fill (j-review-comments--new-transcript-buffer directory) text t)))

(defun j-review-comments-reopen (directory &optional order)
  "Show the transcript of the comment session saved in DIRECTORY.
ORDER is `time' or `location' and defaults to `j-review-comments-order'.
Interactively, choose a session of the current checkout, and with a
prefix argument also choose the order.  The reviewed commits need not
exist, and the saved log is not changed."
  (interactive (list (j-review-comments-read-session "Reopen comment session: ")
                     (j-review-comments--read-order current-prefix-arg)))
  (pop-to-buffer (j-review-comments-render-saved directory (or order j-review-comments-order))))

;;; Typed comments

(defvar-keymap j-review-comment-mode-map
  :doc "Keymap for writing a review comment."
  "C-c C-c" #'j-review-comment-save
  "C-c C-k" #'j-review-comment-cancel)

(define-minor-mode j-review-comment-mode
  "Write a review comment.
\\<j-review-comment-mode-map>Press \\[j-review-comment-save] to save \
and \\[j-review-comment-cancel] to cancel."
  :lighter " Comment")

(defvar-local j-review-comments--draft nil
  "Where the comment in this buffer is saved, as a plist.")

(defun j-review-comments--anchor-label (anchor)
  "Describe ANCHOR briefly for a header line."
  (string-join (delq nil (list (j-review-comments--short (plist-get anchor :commit-id))
                               (let ((path (or (plist-get anchor :new-path) (plist-get anchor :old-path))))
                                 (and path (j-review--label-path path)))
                               (j-review-comments--lines-label anchor)))
               " "))

(defun j-review-comments--open-draft (draft text)
  "Open a new comment buffer for DRAFT, filled with TEXT."
  (let ((buffer (generate-new-buffer "*j-review comment*")))
    (with-current-buffer buffer
      (text-mode)
      (j-review-comment-mode 1)
      (erase-buffer)
      (insert text)
      (goto-char (point-min))
      (setq j-review-comments--draft draft)
      (setq header-line-format
            (string-replace
             "%" "%%"
             (substitute-command-keys
              (format " %s on %s   \\<j-review-comment-mode-map>\\[j-review-comment-save] saves, \
\\[j-review-comment-cancel] cancels"
                      (if (plist-get draft :edit) "Edit comment" "Comment")
                      (j-review-comments--anchor-label (plist-get draft :anchor)))))))
    (pop-to-buffer buffer)
    buffer))

(defun j-review-comment ()
  "Write a comment on the selected lines or the current hunk.
Select lines in a review pane to comment on them.  Otherwise the
comment is anchored to the current hunk, file, or commit."
  (interactive)
  (let* ((root (j-review-comments--current-root))
         (anchor (j-review-comments-anchor root)))
    (j-review-comments--open-draft (list :root root :anchor anchor :time (float-time)) "")))

(defun j-review-comment-save ()
  "Save the comment in this buffer to the review's session."
  (interactive)
  (let ((draft (or j-review-comments--draft (user-error "This buffer has no comment to save")))
        (text (string-trim (buffer-string))))
    (when (string-empty-p text)
      (user-error (substitute-command-keys
                   "Write a comment, or cancel with \\<j-review-comment-mode-map>\\[j-review-comment-cancel]")))
    (if-let* ((number (plist-get draft :edit)))
        (j-review-comments--append (plist-get draft :session)
                                   (list :type 'comment-edit :id number :time (float-time)
                                         :body (list :text text)))
      (j-review-comments-add 'typed :anchor (plist-get draft :anchor) :body (list :text text)
                             :root (plist-get draft :root) :time (plist-get draft :time)))
    (setq j-review-comments--draft nil)
    (quit-window t)
    (message "Saved the comment")))

(defun j-review-comment-cancel ()
  "Close this comment buffer without saving."
  (interactive)
  (setq j-review-comments--draft nil)
  (quit-window t))

(defun j-review-comments--here-p (comment anchor mappings)
  "Return non-nil when COMMENT is anchored at ANCHOR's position.
Compare commit IDs after MAPPINGS."
  (let ((other (plist-get comment :anchor)))
    (and (equal (j-review-comments--map-commit (plist-get other :commit-id) mappings)
                (j-review-comments--map-commit (plist-get anchor :commit-id) mappings))
         (equal (plist-get other :file-index) (plist-get anchor :file-index))
         (or (null (plist-get other :hunk)) (null (plist-get anchor :hunk))
             (equal (plist-get other :hunk) (plist-get anchor :hunk))))))

(defun j-review-comments--choose (prompt predicate)
  "Choose a comment of the current session with PROMPT.
Offer the comments that satisfy PREDICATE, those at the current
position first.  Return (SESSION . COMMENT)."
  (let* ((root (j-review-comments--current-root))
         (session (or (gethash root j-review-comments--sessions)
                      (user-error "This review has no comments")))
         (entries (j-review-comments--entries session))
         (mappings (delq nil (mapcar (lambda (entry) (plist-get entry :mapping)) entries)))
         (here (j-review-comments-anchor root))
         (comments (or (cl-remove-if-not predicate (j-review-comments--fold entries))
                       (user-error "No comments to choose from")))
         (ordered (append (cl-remove-if-not (lambda (comment)
                                              (j-review-comments--here-p comment here mappings))
                                            comments)
                          (cl-remove-if (lambda (comment)
                                          (j-review-comments--here-p comment here mappings))
                                        comments)))
         (choices (mapcar (lambda (comment)
                            (let ((body (plist-get comment :body)))
                              (cons (format "%d. %s  %s  %s" (plist-get comment :id)
                                            (j-review-comments--clock (plist-get comment :time))
                                            (j-review-comments--anchor-label (plist-get comment :anchor))
                                            (truncate-string-to-width
                                             (car (split-string
                                                   (or (j-review-comments--body-text body)
                                                       (j-review-comments--body-status body))
                                                   "\n"))
                                             50 nil nil "…"))
                                    comment)))
                          ordered)))
    (cons session
          (cdr (assoc (completing-read prompt (j-review--commit-table (mapcar #'car choices)
                                                                      (make-hash-table :test #'equal))
                                       nil t nil nil (caar choices))
                      choices)))))

(defun j-review-comment-edit ()
  "Edit a comment of the current review.
Comments at the current position are offered first.  The edit is
added to the session's log, and the transcript shows the new text."
  (interactive)
  (pcase-let ((`(,session . ,comment)
               (j-review-comments--choose "Edit comment: "
                                          (lambda (comment)
                                            (not (equal (plist-get comment :body) '(:pending)))))))
    (j-review-comments--open-draft
     (list :session session :edit (plist-get comment :id) :anchor (plist-get comment :anchor))
     (or (j-review-comments--body-text (plist-get comment :body)) ""))))

(defun j-review-comment-delete ()
  "Delete a comment of the current review.
Comments at the current position are offered first.  The log keeps
the comment and adds a deletion entry."
  (interactive)
  (pcase-let ((`(,session . ,comment) (j-review-comments--choose "Delete comment: " #'identity)))
    (j-review-comments-delete (cons (j-review-comments--session-directory session)
                                    (plist-get comment :id)))
    (message "Deleted comment %d" (plist-get comment :id))))

;;; Follow the review

(defun j-review-comments--has-comments (session)
  "Return non-nil when SESSION's log has a comment."
  (cl-some (lambda (entry) (eq (plist-get entry :type) 'comment))
           (j-review-comments--session-entries session)))

(defun j-review-comments--on-event (event)
  "Store rewrites and finish the session when the review in EVENT ends."
  (let* ((root (plist-get event :repository-root))
         (session (gethash root j-review-comments--sessions)))
    (when session
      (pcase (plist-get event :type)
        ('rewrite
         (j-review-comments--append session (list :type 'rewrite :time (float-time)
                                                  :branch (plist-get event :branch)
                                                  :mapping (plist-get event :mapping))))
        ('end
         (if (and (plist-get event :interactive)
                  (j-review-comments--has-comments session)
                  (y-or-n-p "Finish the comment session and open its transcript? "))
             (let ((buffer (j-review-comments--finish session j-review-comments-order)))
               ;; The review restores the previous window layout after this event.
               (run-at-time 0 nil (lambda () (when (buffer-live-p buffer) (pop-to-buffer buffer)))))
           (run-hook-with-args 'j-review-comments-finish-functions root)
           (remhash root j-review-comments--sessions)
           (when (j-review-comments--has-comments session)
             (message "Comments saved in %s.  Reopen them with M-x j-review-comments-reopen"
                      (abbreviate-file-name (j-review-comments--session-directory session))))))))))

(add-hook 'j-review-event-functions #'j-review-comments--on-event)

;;; Comment keys

(keymap-set j-review-command-map ";" #'j-review-comment)
(keymap-set j-review-command-map "t" #'j-review-comments-transcript)
(keymap-set j-review-command-map "T" #'j-review-comments-finish)

(unless (ignore-errors (transient-get-suffix 'j-review--actions ";"))
  (transient-append-suffix 'j-review--actions '(0 -1)
    ["Comment"
     (";" "Add" j-review-comment)
     ("E" "Edit" j-review-comment-edit)
     ("D" "Delete" j-review-comment-delete)
     ("t" "Transcript" j-review-comments-transcript)
     ("T" "Finish" j-review-comments-finish)]))

(provide 'j-review-comments)
;;; j-review-comments.el ends here
