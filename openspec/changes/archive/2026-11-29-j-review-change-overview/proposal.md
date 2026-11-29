# Proposal

## Why

j-review shows context for one file, one commit, or the whole range. Range context only lists each commit's note summary. Nothing holds one story for a change that spans several commits. The context pane is also small and sits under the diff. You can't read the high-level context without a diff on screen.

Agent-written messages are also hard to read. They use template headings and long sentences. The j-review skill needs clear rules for writing them, and the output needs to work as input to a merge request.

## What Changes

- Commit context shows the commit message above provider output.
- Range context shows provider output, then a list of commits. Each entry shows the commit's subject, body, and changed files. Pressing RET on an entry moves the review to that commit or file.
- A new command, `j-review-overview` (`C-c r o`), shows range context in the full frame. Running it again restores the layout at the same position. With `j-review-evil` loaded, `o` runs it in read-only review panes.
- `j-review-notes-mode` reads a change story for the range. The story is the description of the local branch whose tip is the range tip. Without such a branch, it is a note on the tip commit under `refs/notes/j-review-change`.
- A new command, `j-review-edit-story`, edits the story in a buffer and saves it where it was read from.
- The notes provider lists `## File:` sections that name a file the commit doesn't change.
- A new function, `j-review-context-markdown`, returns the story, commit messages, and file notes for a revision or range as Markdown. A new command, `j-review-copy-context`, copies it for the current review. The skill gets a script that prints the same Markdown with batch Emacs.
- The j-review skill gets writing rules for commit messages, file notes, and change stories, with examples from this repository. Notes no longer need a summary, because the commit message carries it.
- The dispatch menu gains the overview, story editing, and copying.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `j-review`: new requirements cover commit messages in commit and range context, followable range entries, the full-frame overview, the change story and its editing, the note check, and Markdown export. Existing requirements keep their behavior.

## Impact

- `j-review/j-review.el`: the overview command, keymap and menu entries.
- `j-review/j-review-session.el`: context rendering, the commit list with buttons, and the full-frame overview.
- `j-review/j-review-model.el`: reading commit bodies.
- `j-review/j-review-notes.el`: story lookup and editing, the fallback notes ref, the note check, and Markdown export.
- `j-review/j-review-evil.el`: the `o` key.
- `j-review/test/j-review-test.el`, `j-review/README.md`.
- `.claude/skills/j-review/`: `SKILL.md`, a new export script, and updated evals.
- No new dependencies. Nothing contacts a hosting provider. Merge request creation stays out of this repository.
