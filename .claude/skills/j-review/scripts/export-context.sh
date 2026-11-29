#!/bin/bash
# Print the j-review context of a revision or range as Markdown.
#
# Usage: export-context.sh [-l LIBRARY] REPOSITORY SELECTION
#
#   SELECTION  BASE..TIP for a range, or a single commit.
#   -l LIBRARY Path to j-review.el. Loads j-review from that directory.
#              Defaults to j-review/j-review.el in the checkout that holds
#              this script.
#
# The output has the change story, then each commit's message and file notes.
# It runs batch Emacs, so no Emacs server is needed.  Exits 1 with a message
# on standard error when the selection is invalid or empty.
set -euo pipefail

script_directory=$(cd "$(dirname "$0")" && pwd)
library="$script_directory/../../../../j-review/j-review.el"
while getopts "l:" option; do
  case "$option" in
    l) library=$OPTARG ;;
    *) sed -n '2,14p' "$0"; exit 64 ;;
  esac
done
shift $((OPTIND - 1))
if [ $# -ne 2 ]; then
  sed -n '2,14p' "$0"
  exit 64
fi
if [ ! -f "$library" ]; then
  echo "No j-review library at $library. Pass -l /path/to/j-review.el." >&2
  exit 64
fi
directory=$(cd "$(dirname "$library")" && pwd)
repository=$(cd "$1" && pwd)

exec "${EMACS:-emacs}" -Q --batch -L "$directory" -l j-review-notes --eval '
  (let ((repository (pop command-line-args-left))
        (selection (pop command-line-args-left))
        (coding-system-for-write (quote utf-8-unix)))
    (condition-case failure
        (princ (if (string-search ".." selection)
                   (j-review-context-markdown repository :range selection)
                 (j-review-context-markdown repository :commit selection)))
      (j-review-error
       (message "%s" (nth 2 failure))
       (kill-emacs 1))))' "$repository" "$2"
