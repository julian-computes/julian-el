---
name: j-review
description: Hand finished, committed changes to the user for review in their running GNU Emacs with j-review, with Git notes that explain each commit and file. Use this whenever you have committed work the user should look at before pushing or merging, or when they say "open it in j-review", "let me review the changes", "show me the diff in Emacs", "review before I push", or ask you to leave review notes or context on commits. Also use it to write or fix j-review notes (refs/notes/j-review) on existing commits.
---

# Hand off changes for review in j-review

j-review is an Emacs package that shows committed Git changes side by side, one hunk at a time, with a context pane at the bottom. You use it to hand work to the user: commit locally, leave notes that explain the change, and open the review in the Emacs they already have running. They read your reasoning next to the code instead of in scrollback.

The workflow has four steps: commit, write notes, open, report.

## 1. Commit, but do not push

j-review only shows commits, never uncommitted edits, so commit the work first. Use a local branch when you're on the default branch. Don't push: the point of the handoff is that the user reviews before anything leaves the machine.

Note the range you'll show, usually `main..HEAD` or `<base>..<tip>`. Use commit IDs when the branch may move.

## 2. Write review notes

Notes live in Git, under their own ref `refs/notes/j-review`, attached to commits. Keeping them out of the default `refs/notes/commits` stops them from appearing in every `git log`. They don't change commit IDs.

Each note has two parts:

```text
Why this commit exists and what to check first, in a few sentences.
Mention risk, trade-offs, and anything you could not verify.

## File: path/to/changed/file.el
What changed in this file and what deserves a careful look.

## File: README.md
Docs now describe the new option.
```

- **Summary**, everything before the first `## File:` line. It appears in Commit context, and in Range context, where the user sees every commit's summary at once. This is the high-level story, so write it for someone deciding where to look first.
- **File sections.** A line `## File: PATH` starts the notes for one file, shown in File context while the user is on that file. A review opens in File context on the first changed file in Git's order (sorted by path), so that file's note is the first thing the user reads, and a file without one shows "No review context". Use the exact repository-relative path from `git diff-tree --no-commit-id --name-status -r -M <commit>`. For a rename use the new path, and for a deletion use the old one.

Add a file section only where you have something to say beyond what the diff shows, such as intent, an invariant, a subtle line, or a test that covers it. A section repeating "updated the docs" wastes the reader's attention. Keep `## File:` lines out of the summary text, since a line starting that way begins a section.

Write each note from a file, so that quoting and newlines survive intact. `-f` replaces an existing note, which keeps re-runs safe:

```sh
git notes --ref=j-review add -f -F /path/to/note.md <commit>
git notes --ref=j-review show <commit>   # check it
```

Notes stay local unless someone pushes `refs/notes/j-review`, so don't push them unless the user asks. If you amend or rebase noted commits, notes are left behind on the old IDs. Either re-add them, or set `git config notes.rewriteRef refs/notes/j-review` so Git copies them.

## 3. Open the review in the user's Emacs

Use the bundled script. It checks for a server, loads j-review, turns on `j-review-notes-mode` (the built-in provider that shows these notes), and opens a historical review in a visible frame:

```sh
.claude/skills/j-review/scripts/open-review.sh -l <path-to>/j-review.el <repository> <BASE..TIP or commit>
```

- `-l` loads that copy of `j-review.el`, and the other j-review files beside it, into the server. In the julian-el repository, pass `j-review/j-review.el` so the review runs the code in the checkout, including any changes you just made to j-review itself. Elsewhere, omit `-l` if the user's Emacs already provides j-review. If you don't know, ask where the package lives.
- `-s NAME` targets a named server. When the default fails, look for sockets in `${TMPDIR:-/tmp}/emacs$(id -u)/` or `${XDG_RUNTIME_DIR}/emacs/` before concluding none is running.
- The script always uses **historical** mode, which never touches the checkout. Synchronized mode checks out a detached HEAD in the user's working tree, so use it only when the user asks.

The script prints the result plist and then the context pane, so you can confirm the notes appear.

| Result | What to do |
|---|---|
| `:status opened` / `resumed` | Done. Check that the context pane shows your file note for the first file. |
| Exit 2, no server | Ask the user to run `M-x server-start` (or add `(server-start)` to their config), then retry. Starting a separate Emacs instead is a fallback: offer it, since it would not be the Emacs they are working in. |
| `:reason active-review` / `frame-in-use` | A different review is already open for this checkout or frame. Ask before ending it (`emacsclient --eval '(j-review-end)'`), because it may be the user's own review in progress. |
| `:reason frame-too-small` | Ask the user to enlarge or maximize the frame, then retry. |
| Other blockers | Report the `:message`, which explains the cause (for example a bad revision or an empty range). |

If you change notes while the review is open, the user can press `M-x j-review-refresh-context` to see them.

## 4. Tell the user

Keep it short. Say what is open (range, commit count, branch) and that nothing was pushed, then give the keys:

- `C-c r n` / `C-c r p`: next and previous hunk
- `C-c r ]` / `C-c r [`: next and previous file
- `C-c r }` / `C-c r {`: next and previous commit
- `C-c r f` / `C-c r c` / `C-c r r`: file, commit, or range context
- `C-c r q`: end the review

Your notes carry the explanation, so don't repeat them in the reply. Say what you verified (tests, lint) and anything you couldn't.
