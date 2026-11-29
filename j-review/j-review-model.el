;;; j-review-model.el --- Committed changes for j-review -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Private part of j-review: resolve revisions, read changed files and
;; hunks from Git, compute review positions, and collect provider context.
;; It opens no windows and changes no repository state.
;; Load `j-review' instead of this file.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defun j-review--fail (reason message)
  "Report a review blocker with symbolic REASON and descriptive MESSAGE."
  (signal 'j-review-error (list reason message)))

(cl-defstruct (j-review--selection (:constructor j-review--make-selection))
  root git-directory kind labels bases tip commits details start-branch)

(cl-defstruct (j-review--commit (:constructor j-review--make-commit))
  id parent merge subject body files stats)

(cl-defstruct (j-review--file (:constructor j-review--make-file))
  kind old-path new-path old-mode new-mode old-id new-id comparison)

(cl-defstruct (j-review--comparison (:constructor j-review--make-comparison))
  kind hunks ranges)

(cl-defstruct (j-review--tree-node (:constructor j-review--make-tree-node))
  kind name path index file children)

(cl-defstruct (j-review--position (:constructor j-review--make-position (commit &optional file hunk)))
  commit file hunk)

(defvar j-review--context-providers nil
  "Providers keyed by identifier in registration order.")

(defvar j-review--context-generation 0
  "Counter used to refresh the view after provider registration changes.")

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

(defun j-review--selection-for (repository request &optional worktree)
  "Resolve a committed selection in REPOSITORY for REQUEST.
REQUEST is a plist with exactly one of `:commit', `:range', `:branch'
with `:base', or `:since'.  `:since' names a start revision reviewed
through HEAD, including the start revision itself.
Use WORKTREE if the checkout root and Git directory have been resolved."
  (let ((commit (plist-get request :commit))
        (range (plist-get request :range))
        (branch (plist-get request :branch))
        (base (plist-get request :base))
        (since (plist-get request :since)))
    (unless (and (= 1 (length (delq nil (list commit range branch since))))
                 (eq (not (null branch)) (not (null base)))
                 (cl-every (lambda (value) (or (null value) (and (stringp value)
                                                                (not (string-empty-p value)))))
                           (list commit range branch base since)))
      (j-review--fail 'invalid-selection
                      "Specify a commit, a BASE..TIP range, a branch and base, or a start commit"))
    (pcase-let* ((`(,root . ,git-directory) (or worktree (j-review--repository repository)))
                 (kind (cond (commit 'commit) (range 'range) (branch 'branch) (t 'since)))
                 (labels (pcase kind
                           ('commit (list commit))
                           ('branch (list base branch))
                           ('since (list since "HEAD"))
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
                             (split-string (cdr result) "\n" t)))
                          ('since (j-review--since-bases root (j-review--resolve root since) tip))))
                 (ids (if commit (list tip)
                        (split-string
                         (apply #'j-review--git-read root "rev-list" "--topo-order" "--reverse"
                                tip "--not" bases)
                         "\n" t))))
      (unless ids
        (j-review--fail 'empty-range "The review range contains no commits"))
      (j-review--make-selection :root root :git-directory git-directory :kind kind
                                :labels labels :bases bases :tip tip :commits (vconcat ids)
                                :details (make-hash-table :test #'equal)
                                :start-branch (j-review--current-branch root)))))

(defun j-review--current-branch (root)
  "Return the short name of the branch checked out in ROOT, or nil."
  (pcase-let ((`(,status . ,output) (j-review--git root "symbolic-ref" "--quiet" "--short" "HEAD")))
    (when (equal status 0)
      (decode-coding-string (string-remove-suffix "\n" output) 'utf-8-unix))))

(defun j-review--since-bases (root start tip)
  "Return the parents of START after checking it is TIP or its ancestor in ROOT.
The parents exclude everything before START, so a root START has none."
  (pcase (car (j-review--git root "merge-base" "--is-ancestor" start tip))
    (0 (split-string (j-review--git-read root "rev-parse" (concat start "^@")) "\n" t))
    (1 (j-review--fail 'not-an-ancestor "The start commit is not on HEAD's history"))
    (_ (j-review--fail 'git-error "Git could not compare the start commit with HEAD"))))

(defun j-review--revision-p (root revision)
  "Return non-nil if REVISION resolves to a commit in the checkout at ROOT."
  (equal 0 (car (j-review--git root "rev-parse" "--verify" "--quiet" "--end-of-options"
                               (concat revision "^{commit}")))))

(defun j-review--default-base (root &optional configured)
  "Return the base revision for recent commits in ROOT, or nil.
Return CONFIGURED when it is non-nil.  Otherwise return the first of
HEAD's upstream, `origin/HEAD', `main', and `master' that resolves."
  (or configured
      (cl-loop for candidate in '("@{upstream}" "origin/HEAD" "main" "master")
               when (j-review--revision-p root candidate)
               return (if (string-prefix-p "@" candidate)
                          (string-remove-suffix
                           "\n" (j-review--git-read root "rev-parse" "--abbrev-ref" candidate))
                        candidate))))

(defun j-review--log-entries (root limit &rest revisions)
  "Return up to LIMIT log entries for REVISIONS in ROOT, newest first.
Each entry is a list (ID SUBJECT AUTHOR RELATIVE-DATE)."
  (mapcar (lambda (record) (split-string record "\x1f"))
          (split-string
           (decode-coding-string
            (apply #'j-review--git-read root "log" "-z" "--no-show-signature"
                   (format "--max-count=%d" limit) "--format=%H%x1f%s%x1f%an%x1f%ar"
                   revisions)
            'utf-8)
           "\0" t)))

(defun j-review--recent-commits (root base limit)
  "Return up to LIMIT recent commits of HEAD in ROOT, newest first.
List the commits that BASE lacks when HEAD is on a branch and has any.
Otherwise list HEAD's history.  Return nil when HEAD has no commits.
Each entry is a list (ID SUBJECT AUTHOR RELATIVE-DATE)."
  (when (j-review--revision-p root "HEAD")
    (let ((base-id (and base (j-review--resolve root base))))
      (or (and base-id
               (equal 0 (car (j-review--git root "symbolic-ref" "--quiet" "HEAD")))
               (j-review--log-entries root limit "HEAD" "--not" base-id "--"))
          (j-review--log-entries root limit "HEAD" "--")))))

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

(defun j-review--parse-numstat (bytes)
  "Parse NUL-delimited Git `--numstat -z' BYTES into a vector of counts.
Each element is (ADDED . REMOVED), or nil for a binary entry.  Return
nil when BYTES does not match the expected numstat format."
  (let ((fields (split-string bytes "\0" t))
        stats
        (valid t))
    (while (and fields valid)
      (let* ((entry (pop fields))
             (tab1 (string-search "\t" entry))
             (tab2 (and tab1 (string-search "\t" entry (1+ tab1)))))
        (if (not tab2)
            (setq valid nil)
          (let ((added (substring entry 0 tab1))
                (removed (substring entry (1+ tab1) tab2))
                (path (substring entry (1+ tab2))))
            ;; Renames and copies emit an empty path after the second tab,
            ;; followed by two NUL-terminated paths.
            (when (string-empty-p path)
              (if (< (length fields) 2)
                  (setq valid nil)
                (setq fields (cddr fields))))
            (when valid
              (push (unless (or (equal added "-") (equal removed "-"))
                      (cons (string-to-number added) (string-to-number removed)))
                    stats))))))
    (when valid (vconcat (nreverse stats)))))

(defun j-review--commit-at (selection index)
  "Return details for the commit at INDEX in SELECTION, loading on demand."
  (let* ((id (aref (j-review--selection-commits selection) index))
         (cache (j-review--selection-details selection))
         (root (j-review--selection-root selection)))
    (or (gethash id cache)
        (pcase-let* ((`(,parents ,subject ,body)
                      (split-string (j-review--git-read root "show" "-s" "--no-notes"
                                                        "--format=%P%x00%s%x00%b" id) "\0"))
                     (parent-ids (split-string parents " " t))
                     (parent (car parent-ids))
                     (arguments (if parent (list parent id) (list "--root" id)))
                     (raw (apply #'j-review--git-read root "diff-tree" "--no-commit-id"
                                 "--no-ext-diff" "--no-textconv" "--no-abbrev"
                                 "--raw" "-r" "-M" "-z" arguments))
                     (numstat (apply #'j-review--git-read root "diff-tree" "--no-commit-id"
                                     "--no-ext-diff" "--no-textconv"
                                     "--numstat" "-r" "-M" "-z" arguments))
                     (files (j-review--parse-files raw))
                     (parsed-stats (j-review--parse-numstat numstat))
                     (stats (when (and parsed-stats (= (length parsed-stats) (length files)))
                              parsed-stats)))
          (puthash id (j-review--make-commit
                       :id id :parent parent :merge (not (null (cdr parent-ids)))
                       :subject (decode-coding-string (string-remove-suffix "\n" subject)
                                                      'utf-8-unix)
                       :body (string-trim (decode-coding-string (or body "") 'utf-8-unix))
                       :files files :stats stats)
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
  "Return the line anchors and ranges from `diff' on BEFORE and AFTER.
The result is (ANCHORS . RANGES), two vectors with one element per hunk.
An anchor is (OLD-START . NEW-START).  A range is a list (OLD-START
OLD-END NEW-START NEW-END) of inclusive line numbers, where an end
before its start marks a side with no lines."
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
            (let (hunks ranges)
              (while (re-search-forward
                      (concat "^\\([0-9]+\\)\\(?:,\\([0-9]+\\)\\)?\\([acd]\\)"
                              "\\([0-9]+\\)\\(?:,\\([0-9]+\\)\\)?$")
                      nil t)
                (let* ((left (string-to-number (match-string 1)))
                       (left-end (if (match-string 2) (string-to-number (match-string 2)) left))
                       (right (string-to-number (match-string 4)))
                       (right-end (if (match-string 5) (string-to-number (match-string 5)) right))
                       (kind (aref (match-string 3) 0))
                       (old-start (+ left (if (= kind ?a) 1 0)))
                       (new-start (+ right (if (= kind ?d) 1 0))))
                  (push (cons old-start new-start) hunks)
                  (push (list old-start (if (= kind ?a) left left-end)
                              new-start (if (= kind ?d) right right-end))
                        ranges)))
              (cons (vconcat (nreverse hunks)) (vconcat (nreverse ranges))))))
      (delete-file left)
      (when right (delete-file right)))))

(defun j-review--metadata-only-p (file)
  "Return non-nil when FILE's metadata alone rules out a text diff."
  (or (and (j-review--file-old-path file)
           (not (j-review--regular-mode-p (j-review--file-old-mode file))))
      (and (j-review--file-new-path file)
           (not (j-review--regular-mode-p (j-review--file-new-mode file))))
      (equal (j-review--file-old-id file) (j-review--file-new-id file))))

(defun j-review--file-stats (commit file-index)
  "Return (ADDED . REMOVED) line counts for FILE-INDEX in COMMIT, or nil.
Return nil for binary, mode-only, rename-only, or non-regular files,
or when line counts are unavailable."
  (let ((stats (j-review--commit-stats commit))
        (file (aref (j-review--commit-files commit) file-index)))
    (when (and stats (not (j-review--metadata-only-p file)))
      (aref stats file-index))))

(defun j-review--comparison-for (selection file)
  "Return the comparison kind and hunk count of FILE in SELECTION."
  (or (j-review--file-comparison file)
      (setf (j-review--file-comparison file)
            (cond
             ((j-review--metadata-only-p file)
              (j-review--make-comparison :kind 'metadata))
             (t
              (pcase-let ((`(,before . ,after) (j-review--file-bytes selection file)))
                (if (or (string-search "\0" before) (string-search "\0" after))
                    (j-review--make-comparison :kind 'binary)
                  (let ((hunks (j-review--native-hunks before after)))
                    (j-review--make-comparison :kind 'text :hunks (car hunks)
                                               :ranges (cdr hunks))))))))))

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

(defun j-review--label-path (path)
  "Return a display label for PATH, or an absence label for nil."
  (if path
      (replace-regexp-in-string "[[:cntrl:]]" (lambda (character) (format "\\x%02x" (aref character 0)))
                                path t t)
    "(absent)"))

(defun j-review--compact-tree (nodes)
  "Reverse NODES and combine single-child directory chains."
  (mapcar (lambda (node)
            (if (eq (j-review--tree-node-kind node) 'file)
                node
              (let ((children (j-review--compact-tree (j-review--tree-node-children node)))
                    (name (j-review--tree-node-name node))
                    (path (j-review--tree-node-path node)))
                (while (and (= (length children) 1)
                            (eq (j-review--tree-node-kind (car children)) 'dir))
                  (let ((child (car children)))
                    (setq name (concat name "/" (j-review--tree-node-name child))
                          path (j-review--tree-node-path child)
                          children (j-review--tree-node-children child))))
                (j-review--make-tree-node :kind 'dir :name name :path path :children children))))
          (nreverse nodes)))

(defun j-review--file-tree (files)
  "Build a nested directory tree for FILES, a commit's file vector.
Group each file by its new path, falling back to its old path.  Order
children by first appearance in FILES and combine any directory whose
only child is another directory."
  (let ((root (j-review--make-tree-node :kind 'dir :name "" :path "")))
    (dotimes (index (length files))
      (let* ((file (aref files index))
             (full-path (or (j-review--file-new-path file)
                            (j-review--file-old-path file)))
             (parts (split-string full-path "/"))
             (parent root)
             (prefix nil))
        (while (cdr parts)
          (let* ((segment (pop parts))
                 (dir-path (if prefix (concat prefix "/" segment) segment))
                 (existing (cl-find-if
                            (lambda (child)
                              (and (eq (j-review--tree-node-kind child) 'dir)
                                   (equal (j-review--tree-node-name child) segment)))
                            (j-review--tree-node-children parent))))
            (unless existing
              (setq existing (j-review--make-tree-node :kind 'dir :name segment :path dir-path))
              (push existing (j-review--tree-node-children parent)))
            (setq parent existing
                  prefix dir-path)))
        (push (j-review--make-tree-node :kind 'file :name (car parts) :path full-path
                                        :index index :file file)
              (j-review--tree-node-children parent))))
    (j-review--compact-tree (j-review--tree-node-children root))))

;;; Get review context

(defun j-review--context-request (selection scope commit file)
  "Build a context request for SELECTION at SCOPE, COMMIT, and FILE."
  (append
   (list :repository-root (j-review--selection-root selection)
         :scope scope
         :selection-kind (j-review--selection-kind selection)
         :selection-labels (j-review--selection-labels selection)
         :base-ids (j-review--selection-bases selection)
         :tip-id (j-review--selection-tip selection)
         :commit-ids (append (j-review--selection-commits selection) nil)
         :start-branch (j-review--selection-start-branch selection))
   (when (memq scope '(file commit))
     (list :commit-id (j-review--commit-id commit)
           :parent-id (j-review--commit-parent commit)))
   (when (eq scope 'file)
     (list :old-path (j-review--file-old-path file)
           :new-path (j-review--file-new-path file)
           :change-kind (j-review--file-kind file)))))

(defun j-review--event-position (selection position)
  "Describe POSITION in SELECTION as a plist for review event listeners.
The plist has the commit's index, ID, and subject, the file's index,
paths, and kind, and the hunk's index with its old and new line ranges
as (START . END) conses.  File fields are nil for a commit without
changed files, and hunk fields are nil at a file-level stop."
  (let* ((index (j-review--position-commit position))
         (commit (j-review--commit-at selection index))
         (file (j-review--file-at selection position))
         (hunk (j-review--position-hunk position))
         (comparison (and file (j-review--comparison-for selection file)))
         (range (and hunk (aref (j-review--comparison-ranges comparison) hunk))))
    (list :commit-index index
          :commit-count (length (j-review--selection-commits selection))
          :commit-id (j-review--commit-id commit)
          :subject (j-review--commit-subject commit)
          :file-index (j-review--position-file position)
          :file-count (length (j-review--commit-files commit))
          :old-path (and file (j-review--file-old-path file))
          :new-path (and file (j-review--file-new-path file))
          :change-kind (and file (j-review--file-kind file))
          :hunk hunk
          :hunk-count (and comparison (length (j-review--comparison-hunks comparison)))
          :old-lines (and range (cons (nth 0 range) (nth 1 range)))
          :new-lines (and range (cons (nth 2 range) (nth 3 range))))))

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

(provide 'j-review-model)
;;; j-review-model.el ends here
