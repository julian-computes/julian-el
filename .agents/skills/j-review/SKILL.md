---
name: j-review
description: Hand finished, committed changes to the user for review in their running GNU Emacs with j-review, with clear commit messages, a change story for the range, and Git notes for files that need them. Use this whenever you have committed work the user should look at before pushing or merging, or when they say "open it in j-review", "let me review the changes", "show me the diff in Emacs", "review before I push", or ask you to leave review notes or context on commits. Also use it to write or fix commit messages, change stories, or j-review notes (refs/notes/j-review) on existing commits, and to export review context as Markdown for a merge request.
---

# Hand off changes for review in j-review

j-review is an Emacs package. It shows committed Git changes side by side, one hunk at a time. A context pane at the bottom shows the commit message, the change story, and file notes. The overview (`C-c r o`) shows the story and every commit message without a diff.

You use it to hand work to the user. Commit locally with clear messages. Write a story for a range of several commits. Add file notes only where they help. Then open the review in the Emacs they already have running.

The workflow has six steps: commit, write the story, add file notes, open, export if asked, report.

## 1. Commit with clear messages, but don't push

j-review only shows commits, never uncommitted edits. So commit the work first. Use a local branch when you're on the default branch. Don't push. The user reviews before anything leaves the machine.

The commit message is the main thing the user reads. Write it in the style of Linux kernel commits, with short sentences.

**Subject.** Write `<package>: <imperative behavior>`, under about 72 characters. Name what actually changes and the condition that triggers it. Don't use shorthand. "Enable line wrapping in historical buffers" is clear. "Wrap historical panes" is not, because a pane doesn't wrap, its lines do.

**Body.** Describe the problem first, then the fix.

- Open with what the code does and why, or with the symptom the user sees.
- Explain the cause one step per sentence.
- Then give the fix in the imperative: "Enable …", "Add …", "Read …".
- Justify the fix with existing code where you can: "font-lock-mode already works this way."
- Give each side effect, and anything that stays the same, its own sentence.
- Cite other commits by ID and subject, such as `Commit 1a2b3c4d5e ("pkg: add x")`.

**Sentences.**

- One clause per sentence by default. Add a second clause only when splitting the sentence would lose the link between two facts. Avoid chains like "so … which … so … but".
- State the reason for every constraint you mention. "Skips mode hooks" needs "because they start tools meant for files on disk".
- Give concrete examples for vague categories: "a language server or a linter", not "tools" or "artifacts".
- Use plain verbs over internal names. Use an internal name only where the reader needs it to match the text to the diff.
- Choose verbs precisely. "Skips" and "disables" mean different things.
- When a change involves a setting and the mechanism it controls, say which is which.
- Cut side issues that don't help the reader judge the change.

**Leave out** headings, bullet lists of decisions, "I", questions to the reviewer, and test results. CI covers verification. Never describe a change the diff doesn't contain. Before you commit, read `git diff --cached --stat` and remove any claim it doesn't support.

Write the message to a file and commit with `git commit -F /path/to/message.txt`. That keeps line breaks intact.

Example of a fix:

```text
j-review: enable line wrapping in historical buffers

j-review skips mode hooks in historical buffers. Those hooks often
start tools such as language servers. These tools expect a file on
disk. A historical buffer holds an old version from Git instead.

Global minor modes also start from a hook. So global-visual-line-mode
doesn't wrap lines in historical buffers.

Enable visual-line-mode in historical buffers when
global-visual-line-mode is on. font-lock-mode already works this way.
```

Example of a feature:

```text
j-review: show Git notes as review context

The context pane shows text from context providers. j-review ships no
provider. So there is no built-in place to explain a change.

Add j-review-notes-mode. It reads notes from refs/notes/j-review. Each
note belongs to one commit. The text before the first "## File: PATH"
line is the commit summary. Each "## File:" section is the context for
that file. A renamed file finds its note under either path.

Notes use their own ref. Notes on the default ref would appear in
git log. The mode is off by default.
```

Example of a refactor:

```text
j-review: split j-review.el into four files

j-review.el had grown to about 1,700 lines. It mixed the public
interface with Git parsing, window layout and branch rewriting.

Split it into four files:

  j-review.el          options, modes, commands and j-review-open
  j-review-model.el    reading changes from Git
  j-review-session.el  layout, checkout and rewriting
  j-review-notes.el    the Git notes provider

The code moves without changes. Load j-review by adding its directory
to load-path. Loading j-review.el alone no longer works. Users who load
from a checkout must now require j-review-notes.
```

Note the range you'll show, usually `main..HEAD` or `<base>..<tip>`. Use commit IDs when the branch may move.

## 2. Write the change story for a range

When the range has more than one commit, write a change story. It works like the cover letter for a patch series. Range context and the overview show it first.

Write it in the same style as a commit message:

- An imperative subject line.
- A short paragraph on the problem and the overall approach.
- One line per commit: the abbreviated ID and one clause.
- A short paragraph on any real trade-off, if there is one.

No headings.

```text
j-review: hand off agent changes with review notes

You can review an agent's commits in j-review. But the agent's reasons
stay in its terminal. This series moves them into Git notes. j-review
shows them next to the code.

  f1ad36b  read Git notes as review context
  f3d7ac1  teach agents to write notes and open a review
  95c4621  make notes an optional library
  a70bc1d  enable line wrapping found missing during review

The handoff always opens a historical review. It never changes your
checkout.
```

Store the story as the description of the branch whose tip is the range tip:

```sh
git config branch."$(git branch --show-current)".description "$(cat /path/to/story.txt)"
git config --get branch."$(git branch --show-current)".description   # check it
```

If no local branch points at the tip, store it as a note on the tip commit instead:

```sh
git notes --ref=j-review-change add -f -F /path/to/story.txt <tip>
```

Commit IDs in the story go stale when you amend or rebase. Update the story after rewriting commits.

## 3. Add file notes only where they help

A file note appears in File context while the user is on that file. Most commits need none, because the commit message carries the explanation. Add one only for something the message can't point at cleanly, such as a subtle line, an invariant, or the test that covers an edge case. A note that repeats the diff wastes the reader's attention.

Notes live in Git under `refs/notes/j-review`, attached to commits. Each section starts with a line `## File: PATH`:

```text
## File: j-review/j-review-notes.el
j-review--notes-sections splits on any line starting "## File:". So a
summary can't contain such a line.
```

Use the exact repository-relative path from `git diff-tree --no-commit-id --name-status -r -M <commit>`. For a rename use the new path, and for a deletion use the old one. j-review lists any section whose path the commit doesn't change, so a typo shows up.

Write each note from a file, so that quoting and newlines survive intact. `-f` replaces an existing note, which keeps re-runs safe:

```sh
git notes --ref=j-review add -f -F /path/to/note.md <commit>
git notes --ref=j-review show <commit>   # check it
```

Notes stay local unless someone pushes the notes refs, so don't push them unless the user asks. If you amend or rebase noted commits, notes stay behind on the old IDs. Either add them again, or set these so Git copies them:

```sh
git config notes.rewriteRef refs/notes/j-review
git config --add notes.rewriteRef refs/notes/j-review-change
```

## 4. Open the review in the user's Emacs

Use the bundled script. It checks for a server, loads j-review, and turns on `j-review-notes-mode`, the built-in provider that shows notes and stories. Then it opens a historical review in a visible frame:

```sh
.agents/skills/j-review/scripts/open-review.sh -l <path-to>/j-review.el <repository> <BASE..TIP or commit>
```

- `-l` loads that copy of `j-review.el` into the server, with the other j-review files beside it. In the julian-el repository, pass `j-review/j-review.el`. Then the review runs the code in the checkout, including any changes you just made to j-review itself. Elsewhere, omit `-l` if the user's Emacs already provides j-review. If you don't know, ask where the package lives.
- `-s NAME` targets a named server. When the default fails, look for sockets in `${TMPDIR:-/tmp}/emacs$(id -u)/` or `${XDG_RUNTIME_DIR}/emacs/` before concluding none is running.
- The script always uses **historical** mode, which never touches the checkout. Synchronized mode checks out a detached HEAD in the user's working tree, so use it only when the user asks.

The script prints the result plist and then the context pane, so you can confirm that the review opened.

| Result | What to do |
|---|---|
| `:status opened` / `resumed` | Done. |
| Exit 2, no server | Ask the user to run `M-x server-start`, or to add `(server-start)` to their config. Then retry. Starting a separate Emacs is a fallback. Offer it, since it wouldn't be the Emacs they're working in. |
| `:reason active-review` / `frame-in-use` | A different review is already open for this checkout or frame. Ask before ending it with `emacsclient --eval '(j-review-end)'`, because it may be the user's own review in progress. |
| `:reason frame-too-small` | Ask the user to enlarge or maximize the frame, then retry. |
| Other blockers | Report the `:message`. It explains the cause, such as a bad revision or an empty range. |

If you change notes or the story while the review is open, the user can run `M-x j-review-refresh-context` to see them.

## 5. Export the context as Markdown, if asked

To turn a review into a merge request description, or to give its context to another tool, export it:

```sh
.agents/skills/j-review/scripts/export-context.sh <repository> <BASE..TIP or commit>
```

It prints the story under a level-one heading. Each commit follows under a level-two heading of its ID and subject, then its body and file notes. It uses batch Emacs, so it needs no running server. Pass `-l <path-to>/j-review.el` outside the julian-el repository.

## 6. Tell the user

Keep it short. Say what is open (range, commit count, branch) and that nothing was pushed. Then give the keys:

- `C-c r n` / `C-c r p`: next and previous hunk
- `C-c r ]` / `C-c r [`: next and previous file
- `C-c r }` / `C-c r {`: next and previous commit
- `C-c r f` / `C-c r c` / `C-c r r`: file, commit, or range context
- `C-c r o`: the overview, with every commit message and no diff
- `C-c r e`: edit the change story
- `C-c r q`: end the review

The commit messages and story carry the explanation, so don't repeat them in the reply. Say anything you couldn't check.
