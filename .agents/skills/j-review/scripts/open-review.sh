#!/usr/bin/env bash
# Open committed changes in a running Emacs server with j-review.
#
# Usage: open-review.sh [-s SOCKET] [-l LIBRARY] REPOSITORY SELECTION
#
#   SELECTION  BASE..TIP for a range, or a single commit.
#   -s SOCKET  Emacs server name or socket path (default: the default server).
#   -l LIBRARY Path to j-review.el. Loads it and the j-review files beside it, so
#              the server runs that copy. Without it, the server must already be
#              able to (require 'j-review-notes).
#
# Prints the j-review-open result plist and the first lines of the context
# pane.  Exits 2 when no server answers, and 1 when the review is blocked.

set -euo pipefail

socket=()
library=""
while getopts "s:l:" option; do
  case "$option" in
    s) socket=(-s "$OPTARG") ;;
    l) library=$(cd "$(dirname "$OPTARG")" && pwd)/$(basename "$OPTARG") ;;
    *) sed -n '2,14p' "$0"; exit 64 ;;
  esac
done
shift $((OPTIND - 1))
if [ $# -ne 2 ]; then
  sed -n '2,14p' "$0"
  exit 64
fi
repository=$(cd "$1" && pwd)
selection=$2

if ! emacsclient ${socket[@]+"${socket[@]}"} --eval t >/dev/null 2>&1; then
  echo "No Emacs server answered${socket[*]:+ on ${socket[1]}}." >&2
  echo "Ask the user to run M-x server-start in their Emacs, then retry." >&2
  exit 2
fi

result=$(emacsclient ${socket[@]+"${socket[@]}"} --eval -- '
  (let* ((library (pop server-eval-args-left))
         (repository (pop server-eval-args-left))
         (selection (pop server-eval-args-left))
         (frame (or (seq-find (lambda (frame)
                                (and (frame-visible-p frame) (display-graphic-p frame)))
                              (frame-list))
                    (selected-frame))))
    (if (string-empty-p library)
        (require (quote j-review-notes))
      ;; Reload every file so the server runs the copy in that directory.
      (let ((directory (file-name-directory library)))
        (add-to-list (quote load-path) directory)
        (dolist (name (quote ("j-review-model" "j-review-session" "j-review" "j-review-notes")))
          (let ((file (expand-file-name (concat name ".el") directory)))
            (when (file-exists-p file)
              (load file nil t t))))))
    (j-review-notes-mode 1)
    (let ((result (apply (function j-review-open)
                         :repository repository :checkout (quote historical) :frame frame
                         (if (string-search ".." selection)
                             (list :range selection)
                           (list :commit selection)))))
      (when (memq (plist-get result :status) (quote (opened resumed)))
        (select-frame-set-input-focus frame))
      result))' "$library" "$repository" "$selection")
echo "$result"

case "$result" in
  *":status blocked"*) exit 1 ;;
esac

echo "Context pane:"
emacsclient ${socket[@]+"${socket[@]}"} --eval '
  (let* ((entry (j-review--visible-entry
                 (or (seq-find (lambda (frame)
                                 (and (frame-visible-p frame) (display-graphic-p frame)))
                               (frame-list))
                     (selected-frame))))
         (view (and entry (j-review--entry-view entry))))
    (if view
        (with-current-buffer (window-buffer (j-review--view-context view))
          (truncate-string-to-width (buffer-string) 600))
      "No review is visible."))'
