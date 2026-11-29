;;; j-review-narrate.el --- Narrate j-review sessions aloud -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Talk through a review in push-to-talk clips.  Each clip is recorded
;; by an external program into the review's comment session and
;; transcribed in the background into a spoken comment anchored where
;; the clip started.  While narrating, moves, edits, amends, and files
;; visited outside the review are logged with their times, so the timed
;; segments of a clip land where they were spoken.
;; Load this file with (require 'j-review-narrate).  Nothing is recorded
;; or run until the first clip.

;;; Code:

(require 'j-review-comments)

(defcustom j-review-narrate-record-command
  '("rec" "-q" "-c" "1" "-r" "16000" "-b" "16" "%f")
  "Command that records one clip, as a program and its arguments.
%f is replaced by the clip's audio file.  The command must record until
it receives SIGINT and then finish the file and exit.  The default runs
SoX's rec to write 16 kHz mono WAV, the input whisper.cpp expects."
  :type '(repeat string)
  :group 'j-review)

(defcustom j-review-narrate-engine 'shell
  "ID of the engine that transcribes clips.
Engines are added with `j-review-narrate-register-engine'.  The
built-in `shell' engine runs `j-review-narrate-shell-command'."
  :type 'symbol
  :group 'j-review)

(defcustom j-review-narrate-shell-command nil
  "Command that the `shell' engine runs to transcribe a clip.
A list of a program and its arguments.  %f is replaced by the clip's
audio file and %o by an output prefix in a temporary directory.  After
a zero exit status the engine reads %o.json, then %o.txt, then the
command's standard output.  It keeps the timed segments of whisper.cpp
and OpenAI Whisper JSON and treats any other output as text."
  :type '(choice (const :tag "Not set" nil) (repeat string))
  :group 'j-review)

(defconst j-review-narrate--permission-hint
  "If clips stay silent or fail on macOS, allow microphone access for \
Emacs, or for the terminal it runs in, under System Settings > Privacy & \
Security > Microphone"
  "Hint shown when recording fails.")

;;; Engines and the transcription queue

(defvar j-review-narrate--engines nil
  "Registered transcription engines as (ID NAME FUNCTION), newest first.")

(defun j-review-narrate-register-engine (id name function)
  "Register transcription engine ID, described by NAME and run by FUNCTION.
FUNCTION is called with an audio file and a callback, and returns at
once.  It calls the callback once with (:text STRING), with (:segments
\((START END TEXT) ...)) where the times are seconds from the start of
the clip, or with (:error STRING).  It may return a function that
cancels the work."
  (setq j-review-narrate--engines
        (cons (list id name function) (assq-delete-all id j-review-narrate--engines))))

(defun j-review-narrate--engine (id)
  "Return the registered engine ID."
  (or (assq id j-review-narrate--engines)
      (user-error "Unknown transcription engine: %s" id)))

(defun j-review-narrate--read-engine ()
  "Read the ID of a registered engine."
  (let ((choices (mapcar (lambda (engine) (cons (format "%s (%s)" (nth 1 engine) (car engine))
                                                (car engine)))
                         (reverse j-review-narrate--engines))))
    (cdr (assoc (completing-read "Transcription engine: " choices nil t nil nil
                                 (car (rassq j-review-narrate-engine choices)))
                choices))))

(defvar j-review-narrate--queue nil
  "Clips waiting for transcription, oldest first.")

(defvar j-review-narrate--current nil
  "The clip being transcribed, or nil.")

(defun j-review-narrate--result-file (directory clip engine)
  "Return the file of ENGINE's result for CLIP in session DIRECTORY."
  (expand-file-name (format "clip-%03d.%s.eld" clip engine) directory))

(defun j-review-narrate--valid-result (result)
  "Return engine RESULT, or an error result when it is malformed."
  (pcase result
    ((or `(:text ,(pred stringp)) `(:segments ,(pred listp)) `(:error ,(pred stringp))) result)
    (_ (list :error (format "The engine returned %S" result)))))

(defun j-review-narrate--write-data (file data)
  "Write DATA to FILE as one readable line."
  (let ((print-length nil)
        (print-level nil)
        (print-escape-newlines t)
        (coding-system-for-write 'utf-8-unix))
    (write-region (concat (prin1-to-string data) "\n") nil file nil 'silent)))

(defun j-review-narrate--read-result (file)
  "Return the engine result saved in FILE, or nil."
  (when (file-exists-p file)
    (ignore-errors
      (with-temp-buffer
        (let ((coding-system-for-read 'utf-8-unix))
          (insert-file-contents file))
        (j-review-narrate--valid-result (read (current-buffer)))))))

(defun j-review-narrate--enqueue (job)
  "Queue JOB for transcription.
JOB is a plist with `:directory', `:clip', `:file', `:engine', and
`:done', a function called with the result once it is saved."
  (setq j-review-narrate--queue (append j-review-narrate--queue (list job)))
  (j-review-narrate--next))

(defun j-review-narrate--next ()
  "Start transcribing the next queued clip unless one is running."
  (when (and (not j-review-narrate--current) j-review-narrate--queue)
    (let* ((job (pop j-review-narrate--queue))
           (delivered nil)
           (callback (lambda (result)
                       (unless delivered
                         (setq delivered t)
                         (j-review-narrate--deliver job result)))))
      (setq j-review-narrate--current job)
      (condition-case failure
          (funcall (nth 2 (j-review-narrate--engine (plist-get job :engine)))
                   (expand-file-name (plist-get job :file) (plist-get job :directory))
                   callback)
        (error (funcall callback (list :error (error-message-string failure))))))))

(defun j-review-narrate--deliver (job result)
  "Save RESULT for JOB, pass it on, and start the next clip."
  (let ((result (j-review-narrate--valid-result result)))
    (condition-case failure
        (progn
          (j-review-narrate--write-data
           (j-review-narrate--result-file (plist-get job :directory) (plist-get job :clip)
                                          (plist-get job :engine))
           result)
          (funcall (plist-get job :done) result))
      (error (message "j-review could not save the transcription of clip %d: %s"
                      (plist-get job :clip) (error-message-string failure))))
    (when (eq j-review-narrate--current job)
      (setq j-review-narrate--current nil))
    (j-review-narrate--next)))

(defun j-review-narrate--body (result)
  "Return the comment body for engine RESULT."
  (pcase result
    (`(:text ,text) (list :text (string-trim text)))
    (`(:segments ,segments) (list :segments segments))
    (`(:error ,reason) (list :failed reason))))

;;; The shell engine

(defun j-review-narrate--json-result (json)
  "Return the engine result for parsed Whisper JSON, or nil."
  (when (and (consp json) (consp (car json)) (symbolp (caar json)))
    (let ((segment (lambda (start end text)
                     (and (stringp text) (not (string-blank-p text))
                          (list (float start) (float end) (string-trim text))))))
      (cond
       ((alist-get 'transcription json)
        (list :segments
              (delq nil (mapcar (lambda (item)
                                  (let ((offsets (alist-get 'offsets item)))
                                    (funcall segment (/ (alist-get 'from offsets) 1000.0)
                                             (/ (alist-get 'to offsets) 1000.0)
                                             (alist-get 'text item))))
                                (alist-get 'transcription json)))))
       ((alist-get 'segments json)
        (list :segments
              (delq nil (mapcar (lambda (item)
                                  (funcall segment (alist-get 'start item) (alist-get 'end item)
                                           (alist-get 'text item)))
                                (alist-get 'segments json)))))
       ((stringp (alist-get 'text json))
        (list :text (string-trim (alist-get 'text json))))))))

(defun j-review-narrate-parse-transcription (output)
  "Return the engine result for transcription program OUTPUT.
Keep the timed segments of whisper.cpp and OpenAI Whisper JSON, and
treat any other output as text."
  (or (and (string-match-p "\\`[ \t\r\n]*{" output)
           (ignore-errors
             (j-review-narrate--json-result
              (json-parse-string output :object-type 'alist :array-type 'list
                                 :null-object nil :false-object nil))))
      (list :text (string-trim output))))

(defun j-review-narrate--file-text (file)
  "Return the text of FILE."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix))
      (insert-file-contents file))
    (buffer-string)))

(defun j-review-narrate--last-lines (buffer count)
  "Return the last COUNT non-empty lines of BUFFER as one string."
  (if (buffer-live-p buffer)
      (with-current-buffer buffer
        (string-join (last (split-string (buffer-string) "\n" t "[ \t\r]+") count) "  "))
    ""))

(defun j-review-narrate--shell-result (process prefix stdout stderr)
  "Return the engine result of the finished shell PROCESS.
PREFIX is the output prefix, and STDOUT and STDERR are its buffers."
  (if (not (and (eq (process-status process) 'exit) (zerop (process-exit-status process))))
      (let ((reason (j-review-narrate--last-lines stderr 3)))
        (list :error (format "%s %s %d%s" (car (process-command process))
                             (if (eq (process-status process) 'signal) "was killed by signal"
                               "exited with status")
                             (process-exit-status process)
                             (if (string-empty-p reason) "" (concat ": " reason)))))
    (let ((json (concat prefix ".json"))
          (text (concat prefix ".txt")))
      (j-review-narrate-parse-transcription
       (cond ((file-exists-p json) (j-review-narrate--file-text json))
             ((file-exists-p text) (j-review-narrate--file-text text))
             (t (with-current-buffer stdout (buffer-string))))))))

(defun j-review-narrate--shell-engine (file callback)
  "Transcribe audio FILE with `j-review-narrate-shell-command'.
Call CALLBACK with the result and return a function that cancels."
  (if (null j-review-narrate-shell-command)
      (funcall callback (list :error "Set `j-review-narrate-shell-command' to a transcription command"))
    (let* ((temporary (make-temp-file "j-review-narrate" t))
           (prefix (expand-file-name "out" temporary))
           (stdout (generate-new-buffer " *j-review transcription*"))
           (stderr (generate-new-buffer " *j-review transcription errors*"))
           (errors (make-pipe-process :name "j-review-transcription errors" :buffer stderr
                                      :noquery t :sentinel #'ignore))
           (command (mapcar (lambda (argument)
                              (replace-regexp-in-string
                               "%[fo]" (lambda (match) (if (equal match "%f") file prefix))
                               argument t t))
                            j-review-narrate-shell-command))
           (finish
            (lambda (process)
              (while (accept-process-output errors 0.05))
              (delete-process errors)
              (let ((result (condition-case failure
                                (j-review-narrate--shell-result process prefix stdout stderr)
                              (error (list :error (error-message-string failure))))))
                (kill-buffer stdout)
                (kill-buffer stderr)
                (delete-directory temporary t)
                (funcall callback result))))
           (process
            (condition-case failure
                (make-process :name "j-review-transcription" :buffer stdout :stderr errors
                              :command command :connection-type 'pipe :noquery t
                              :sentinel (lambda (process _event)
                                          (unless (process-live-p process)
                                            (funcall finish process))))
              (error
               (delete-process errors)
               (kill-buffer stdout)
               (kill-buffer stderr)
               (delete-directory temporary t)
               (funcall callback (list :error (error-message-string failure)))
               nil))))
      (when process
        (lambda () (when (process-live-p process) (delete-process process)))))))

(j-review-narrate-register-engine 'shell "Shell command" #'j-review-narrate--shell-engine)

;;; Narrations

(cl-defstruct (j-review-narrate--narration (:constructor j-review-narrate--make-narration))
  root recorder clip file start anchor (pending 0) watching visited)

(defvar j-review-narrate--narrations (make-hash-table :test #'equal)
  "Narrations in progress, indexed by checkout root.")

(defvar j-review-narrate--timer nil
  "Timer that redraws the review headers while a clip is recording.")

(defun j-review-narrate--root ()
  "Return the checkout root of the current review."
  (or (j-review-comments--current-root t)
      (user-error "Narration needs an active review")))

(defun j-review-narrate--hidden-p (root)
  "Return non-nil when the layout of the review at ROOT is hidden."
  (let ((view (j-review--entry-view (j-review-comments--entry root))))
    (not (and view (j-review--view-configuration view)))))

(defun j-review-narrate--log (root type summary &rest fields)
  "Log an entry of TYPE with SUMMARY and FIELDS in ROOT's session."
  (j-review-comments-log type (append (list :summary summary) fields) root))

(defun j-review-narrate--begin (root)
  "Return the narration of the review at ROOT, starting it if needed."
  (or (gethash root j-review-narrate--narrations)
      (let ((narration (j-review-narrate--make-narration :root root)))
        (j-review-narrate--log root 'narrate "Started narrating")
        (puthash root narration j-review-narrate--narrations)
        (when (j-review-narrate--hidden-p root)
          (j-review-narrate--watch narration))
        (force-mode-line-update t)
        narration)))

(defun j-review-narrate--end (narration)
  "Stop NARRATION, saving the clip being recorded."
  (let ((root (j-review-narrate--narration-root narration)))
    (when (j-review-narrate--narration-recorder narration)
      (j-review-narrate--stop-clip narration))
    (j-review-narrate--unwatch narration)
    (remhash root j-review-narrate--narrations)
    (when (gethash root j-review-comments--sessions)
      (j-review-narrate--log root 'narrate-stop "Stopped narrating"))
    (j-review-narrate--update-timer)
    (force-mode-line-update t)))

(defun j-review-narrate-start ()
  "Start narrating the current review without recording a clip yet.
While narrating, moves, edits, amends, and files visited with the
layout hidden are logged in the review's comment session."
  (interactive)
  (let ((root (j-review-narrate--root)))
    (if (gethash root j-review-narrate--narrations)
        (message "Already narrating this review")
      (j-review-narrate--begin root)
      (message "Narrating this review"))))

(defun j-review-narrate-stop ()
  "Stop narrating the current review.
Save the clip being recorded.  The comment session goes on."
  (interactive)
  (let ((narration (or (gethash (j-review-narrate--root) j-review-narrate--narrations)
                       (user-error "This review is not being narrated"))))
    (j-review-narrate--end narration)
    (message "Stopped narrating")))

;;; Recording clips

(defun j-review-narrate--next-clip (directory)
  "Return the number of the next clip in session DIRECTORY."
  (1+ (apply #'max 0 (mapcar (lambda (file)
                               (string-to-number (substring (file-name-nondirectory file) 5 8)))
                             (directory-files directory t "\\`clip-[0-9]\\{3\\}\\.wav\\'")))))

(defun j-review-narrate--record-command (file)
  "Return the recording command for audio FILE."
  (mapcar (lambda (argument) (string-replace "%f" file argument)) j-review-narrate-record-command))

(defun j-review-narrate--start-clip (root)
  "Start recording a clip in the review at ROOT."
  (let ((program (car j-review-narrate-record-command)))
    (unless (and program (executable-find program))
      (user-error "Cannot record: %s was not found.  Install it or set \
`j-review-narrate-record-command'.  %s"
                  (or program "no program") j-review-narrate--permission-hint)))
  (let* ((anchor (j-review-comments-anchor root))
         (narration (j-review-narrate--begin root))
         (directory (j-review-comments-directory root))
         (clip (j-review-narrate--next-clip directory))
         (file (expand-file-name (format "clip-%03d.wav" clip) directory))
         (buffer (generate-new-buffer " *j-review recorder*"))
         (recorder (condition-case failure
                       (make-process :name "j-review-recorder" :buffer buffer
                                     :command (j-review-narrate--record-command file)
                                     :connection-type 'pipe :noquery t
                                     :sentinel #'j-review-narrate--recorder-sentinel)
                     (error
                      (kill-buffer buffer)
                      (user-error "Cannot record: %s.  %s" (error-message-string failure)
                                  j-review-narrate--permission-hint)))))
    (process-put recorder 'j-review-narrate narration)
    (setf (j-review-narrate--narration-recorder narration) recorder
          (j-review-narrate--narration-clip narration) clip
          (j-review-narrate--narration-file narration) file
          (j-review-narrate--narration-start narration) (float-time)
          (j-review-narrate--narration-anchor narration) anchor)
    (j-review-narrate--update-timer)
    (force-mode-line-update t)
    (message "Recording clip %d" clip)))

(defun j-review-narrate--recorder-reason (recorder)
  "Describe how RECORDER exited."
  (let ((output (j-review-narrate--last-lines (process-buffer recorder) 3)))
    (format "%s exited with status %d%s" (car (process-command recorder))
            (process-exit-status recorder)
            (if (string-empty-p output) "" (concat ": " output)))))

(defun j-review-narrate--recorder-sentinel (recorder _event)
  "Report RECORDER exiting before its clip was stopped."
  (let ((narration (process-get recorder 'j-review-narrate)))
    (when (and (not (process-live-p recorder))
               (not (process-get recorder 'j-review-narrate-stopping))
               narration
               (eq (j-review-narrate--narration-recorder narration) recorder))
      (message "Recording stopped: %s.  %s" (j-review-narrate--recorder-reason recorder)
               j-review-narrate--permission-hint)
      (j-review-narrate--finish-clip narration recorder))))

(defun j-review-narrate--stop-clip (narration)
  "Stop the clip that NARRATION is recording and save it."
  (let ((recorder (j-review-narrate--narration-recorder narration))
        (deadline (+ (float-time) 5)))
    (process-put recorder 'j-review-narrate-stopping t)
    (when (process-live-p recorder)
      (interrupt-process recorder))
    (while (and (process-live-p recorder) (< (float-time) deadline))
      (accept-process-output recorder 0.05))
    (when (process-live-p recorder)
      (delete-process recorder))
    (j-review-narrate--finish-clip narration recorder)))

(defun j-review-narrate--finish-clip (narration recorder)
  "Save the clip that RECORDER made for NARRATION and queue it.
Return the clip's comment ID, or nil when no audio was recorded."
  (let* ((root (j-review-narrate--narration-root narration))
         (file (j-review-narrate--narration-file narration))
         (start (j-review-narrate--narration-start narration))
         (size (file-attribute-size (file-attributes file)))
         (reason (j-review-narrate--recorder-reason recorder)))
    (setf (j-review-narrate--narration-recorder narration) nil)
    (when (buffer-live-p (process-buffer recorder))
      (kill-buffer (process-buffer recorder)))
    (j-review-narrate--update-timer)
    (force-mode-line-update t)
    (if (not (and size (> size 0)))
        (progn
          (when (file-exists-p file)
            (delete-file file))
          (message "No audio was recorded: %s.  %s" reason j-review-narrate--permission-hint)
          nil)
      (let ((id (j-review-comments-add 'voice :anchor (j-review-narrate--narration-anchor narration)
                                       :root root :time start))
            (clip (j-review-narrate--narration-clip narration)))
        (j-review-comments-log 'clip (list :id (cdr id) :clip clip :file (file-name-nondirectory file)
                                           :start start :length (- (float-time) start))
                               root)
        (j-review-narrate--transcribe root id clip (file-name-nondirectory file))
        id))))

(defun j-review-narrate--transcribe (root id clip file)
  "Transcribe CLIP, saved as FILE, into comment ID of the review at ROOT."
  (let ((narration (gethash root j-review-narrate--narrations)))
    (when narration
      (cl-incf (j-review-narrate--narration-pending narration)))
    (j-review-narrate--enqueue
     (list :directory (car id) :clip clip :file file :engine j-review-narrate-engine
           :done (lambda (result)
                   (when narration
                     (cl-decf (j-review-narrate--narration-pending narration)))
                   (j-review-comments-resolve id (j-review-narrate--body result))
                   (force-mode-line-update t))))))

(defun j-review-narrate-talk ()
  "Start recording a clip, or stop the clip being recorded.
The first clip starts narrating the review.  A stopped clip becomes a
spoken comment anchored where it started and is transcribed in the
background."
  (interactive)
  (let* ((root (j-review-narrate--root))
         (narration (gethash root j-review-narrate--narrations)))
    (if (and narration (j-review-narrate--narration-recorder narration))
        (when (j-review-narrate--stop-clip narration)
          (message "Saved clip %d" (j-review-narrate--narration-clip narration)))
      (j-review-narrate--start-clip root))))

;;; Failed clips and saved sessions

(defun j-review-narrate--clips (entries)
  "Return the clip entries in session log ENTRIES."
  (cl-remove-if-not (lambda (entry) (eq (plist-get entry :type) 'clip)) entries))

(defun j-review-narrate--clip-of (number entries)
  "Return the clip entry of comment NUMBER in ENTRIES."
  (cl-find number (j-review-narrate--clips entries) :key (lambda (entry) (plist-get entry :id))))

(defun j-review-narrate-retry ()
  "Transcribe the failed clips of the current review again.
Each clip is read from its saved audio with `j-review-narrate-engine'."
  (interactive)
  (let* ((root (j-review-narrate--root))
         (entries (or (j-review-comments-session-entries root)
                      (user-error "This review has no comments")))
         (failed (cl-remove-if-not (lambda (comment)
                                     (eq (car (plist-get comment :body)) :failed))
                                   (j-review-comments--fold entries)))
         (count 0))
    (dolist (comment failed)
      (when-let* ((clip (j-review-narrate--clip-of (plist-get comment :id) entries))
                  (id (j-review-comments-id root (plist-get comment :id))))
        (cl-incf count)
        (j-review-comments-resolve id (list :pending))
        (j-review-narrate--transcribe root id (plist-get clip :clip) (plist-get clip :file))))
    (if (zerop count)
        (user-error "No failed clips to retry")
      (message "Transcribing %d clip%s again" count (if (= count 1) "" "s")))))

(defun j-review-narrate--saved-bodies (directory clips engine)
  "Return comment bodies from ENGINE's results for CLIPS in DIRECTORY."
  (delq nil (mapcar (lambda (clip)
                      (when-let* ((result (j-review-narrate--read-result
                                           (j-review-narrate--result-file
                                            directory (plist-get clip :clip) engine))))
                        (cons (plist-get clip :id) (j-review-narrate--body result))))
                    clips)))

(defun j-review-narrate-transcribe-session (directory engine &optional order)
  "Transcribe every clip of the session saved in DIRECTORY with ENGINE.
Then show a transcript built from ENGINE's results in ORDER, which
defaults to `j-review-comments-order'.  The audio, the log, and other
engines' results are not changed.  Interactively, choose a session of
the current checkout and an engine, and with a prefix argument also
choose the order."
  (interactive (list (j-review-comments-read-session "Transcribe session: ")
                     (j-review-narrate--read-engine)
                     (j-review-comments--read-order current-prefix-arg)))
  (j-review-narrate--engine engine)
  (let* ((clips (or (j-review-narrate--clips (j-review-comments--read-log directory))
                    (user-error "This session has no clips")))
         (remaining (length clips)))
    (message "Transcribing %d clip%s with %s" remaining (if (= remaining 1) "" "s") engine)
    (dolist (clip clips)
      (j-review-narrate--enqueue
       (list :directory directory :clip (plist-get clip :clip) :file (plist-get clip :file)
             :engine engine
             :done (lambda (_result)
                     (when (zerop (cl-decf remaining))
                       (pop-to-buffer
                        (j-review-comments-render-saved
                         directory (or order j-review-comments-order)
                         (j-review-narrate--saved-bodies directory clips engine))))))))))

;;; Split clips at moves

(defun j-review-narrate--pieces (comment entries)
  "Split spoken COMMENT at the moves logged in ENTRIES during its clip."
  (when-let* (((eq (plist-get comment :source) 'voice))
              (clip (j-review-narrate--clip-of (plist-get comment :id) entries))
              (start (plist-get clip :start))
              (end (+ start (plist-get clip :length)))
              (moves (cl-remove-if-not (lambda (entry)
                                         (and (eq (plist-get entry :type) 'move)
                                              (> (plist-get entry :time) start)
                                              (<= (plist-get entry :time) end)))
                                       entries)))
    (pcase (plist-get comment :body)
      (`(:segments ,segments)
       (let (pieces)
         (dolist (segment segments)
           (let* ((time (+ start (car segment)))
                  (move (car (last (cl-remove-if (lambda (move) (> (plist-get move :time) time))
                                                 moves))))
                  (anchor (if move (plist-get move :anchor) (plist-get comment :anchor)))
                  (text (string-trim (nth 2 segment))))
             (if (and pieces (equal (plist-get (car pieces) :anchor) anchor))
                 (setf (plist-get (car pieces) :text) (concat (plist-get (car pieces) :text) " " text))
               (push (list :anchor anchor :time (if pieces time (plist-get comment :time)) :text text)
                     pieces))))
         (nreverse pieces)))
      (body
       (let ((mappings (delq nil (mapcar (lambda (entry)
                                           (and (eq (plist-get entry :type) 'rewrite)
                                                (plist-get entry :mapping)))
                                         entries))))
         (list (list :anchor (plist-get comment :anchor) :time (plist-get comment :time)
                     :text (j-review-comments--body-text body)
                     :notes (mapcar (lambda (move)
                                      (format "%s moved to %s"
                                              (j-review-comments--clock (plist-get move :time))
                                              (j-review-comments--location (plist-get move :anchor)
                                                                           mappings)))
                                    moves))))))))

(add-hook 'j-review-comments-piece-functions #'j-review-narrate--pieces)

;;; Log the review

(defun j-review-narrate--lines (ranges)
  "Describe line RANGES, a list of (START . END)."
  (concat (if (and (= (length ranges) 1) (= (caar ranges) (cdar ranges))) "line " "lines ")
          (mapconcat (lambda (range)
                       (if (= (car range) (cdr range)) (number-to-string (car range))
                         (format "%d-%d" (car range) (cdr range))))
                     ranges ", ")))

(defun j-review-narrate--watch (narration)
  "Log the files that the user visits while NARRATION's layout is hidden."
  (setf (j-review-narrate--narration-watching narration) t
        (j-review-narrate--narration-visited narration) (window-buffer (selected-window)))
  (add-hook 'window-buffer-change-functions #'j-review-narrate--window-change)
  (add-hook 'window-selection-change-functions #'j-review-narrate--window-change))

(defun j-review-narrate--unwatch (narration)
  "Stop logging visited files for NARRATION."
  (setf (j-review-narrate--narration-watching narration) nil
        (j-review-narrate--narration-visited narration) nil)
  (unless (cl-loop for other being the hash-values of j-review-narrate--narrations
                   thereis (and (not (eq other narration))
                                (j-review-narrate--narration-watching other)))
    (remove-hook 'window-buffer-change-functions #'j-review-narrate--window-change)
    (remove-hook 'window-selection-change-functions #'j-review-narrate--window-change)))

(defun j-review-narrate--window-change (&optional _frame)
  "Log the file shown in the selected window for hidden narrations."
  (let* ((window (selected-window))
         (buffer (window-buffer window))
         (file (buffer-file-name buffer)))
    (maphash
     (lambda (root narration)
       (when (and (j-review-narrate--narration-watching narration)
                  (not (eq buffer (j-review-narrate--narration-visited narration))))
         (setf (j-review-narrate--narration-visited narration) buffer)
         (when file
           (with-demoted-errors "j-review narration could not log a visit: %S"
             (let ((path (if (file-in-directory-p file root)
                             (file-relative-name (file-truename file) (file-truename root))
                           (abbreviate-file-name file)))
                   (line (with-current-buffer buffer (line-number-at-pos (window-point window) t))))
               (j-review-narrate--log root 'visit (format "Visited `%s` line %d" path line)
                                      :path path :line line))))))
     j-review-narrate--narrations)))

(defun j-review-narrate--rewrite-summary (event)
  "Describe the rewrite in EVENT."
  (format "Rewrote `%s`: %s" (plist-get event :branch)
          (mapconcat (lambda (pair)
                       (format "`%s` → `%s`" (j-review-comments--short (car pair))
                               (j-review-comments--short (cdr pair))))
                     (plist-get event :mapping) ", ")))

(defun j-review-narrate--on-event (event)
  "Log the review action in EVENT while its review is narrated."
  (when-let* ((root (plist-get event :repository-root))
              (narration (gethash root j-review-narrate--narrations)))
    (pcase (plist-get event :type)
      ('move
       (j-review-narrate--log root 'move "Moved"
                              :anchor (j-review-comments-anchor root (plist-get event :position))))
      ('hide
       (j-review-narrate--log root 'hide "Left the review")
       (j-review-narrate--watch narration))
      ('resume
       (j-review-narrate--unwatch narration)
       (j-review-narrate--log root 'resume "Returned to the review"))
      ('edit
       (let ((path (plist-get event :path))
             (ranges (plist-get event :ranges)))
         (j-review-narrate--log root 'edit (format "Edited `%s` %s" (j-review--label-path path)
                                                   (j-review-narrate--lines ranges))
                                :path path :ranges ranges)))
      ('rewrite
       (j-review-narrate--log root 'amend (j-review-narrate--rewrite-summary event)
                              :branch (plist-get event :branch) :mapping (plist-get event :mapping)))
      ('end (j-review-narrate--end narration)))))

;; Run before the comments library, so a clip being recorded is saved
;; before the session stops.
(add-hook 'j-review-event-functions #'j-review-narrate--on-event -10)

(defun j-review-narrate--on-finish (root)
  "Stop narrating the review at ROOT when its comment session stops."
  (when-let* ((narration (gethash root j-review-narrate--narrations)))
    (j-review-narrate--end narration)))

(add-hook 'j-review-comments-finish-functions #'j-review-narrate--on-finish)

;;; Status in the review header

(defun j-review-narrate--clock (seconds)
  "Format SECONDS as minutes and seconds."
  (let ((seconds (floor seconds)))
    (format "%02d:%02d" (/ seconds 60) (% seconds 60))))

(defun j-review-narrate--header (root)
  "Return the narration status of the review at ROOT, or nil."
  (when-let* ((narration (gethash root j-review-narrate--narrations)))
    (let ((pending (j-review-narrate--narration-pending narration)))
      (string-join
       (delq nil (list (if (j-review-narrate--narration-recorder narration)
                           (concat "● " (j-review-narrate--clock
                                         (- (float-time) (j-review-narrate--narration-start narration))))
                         "Narrating")
                       (and (> pending 0) (format "%d pending" pending))))
       " · "))))

(add-hook 'j-review-header-functions #'j-review-narrate--header)

(defun j-review-narrate--update-timer ()
  "Run the header timer only while a clip is recording."
  (let ((recording (cl-loop for narration being the hash-values of j-review-narrate--narrations
                            thereis (j-review-narrate--narration-recorder narration))))
    (cond ((and recording (not j-review-narrate--timer))
           (setq j-review-narrate--timer (run-at-time 1 1 #'force-mode-line-update t)))
          ((and (not recording) j-review-narrate--timer)
           (cancel-timer j-review-narrate--timer)
           (setq j-review-narrate--timer nil)))))

;;; Narration keys

(keymap-set j-review-command-map "m" #'j-review-narrate-talk)
(keymap-set j-review-command-map "M" #'j-review-narrate-stop)

(unless (ignore-errors (transient-get-suffix 'j-review--actions "m"))
  (transient-append-suffix 'j-review--actions '(0 -1)
    ["Narrate"
     ("m" "Talk" j-review-narrate-talk)
     ("M" "Stop" j-review-narrate-stop)
     ("x" "Retry failed" j-review-narrate-retry)]))

(provide 'j-review-narrate)
;;; j-review-narrate.el ends here
