# Design

## Context

The core viewer already has two extension points:
- `j-review-after-rewrite-hook` receives one event plist per successful rewrite, and each listener is wrapped in `condition-case`.
- Context providers are registered by ID.

The core command map and review menu come from `j-review-evil-keys`. The comments library listens for successful rewrites and the end of a review.

Requirements are in `specs/j-review/spec.md` and `specs/j-review-comments/spec.md`.

## Goals / Non-Goals

**Goals:**
- Capture typed feedback with a snapshot of its code location.
- Render a portable transcript from the saved log.
- Reopen earlier sessions and show the text already saved with their comments.

**Out of scope:**
- Showing comments in the context pane or sending transcripts automatically.

## Decisions

### Core and optional comments library

- **Core (`j-review`):** reports review events and provides a slot for header status.
- **Comments (`j-review-comments`):** sessions, the append-only log, anchors, typed drafts, edits and deletions, following rewrites, transcripts, and comment keys.

### Core reports events through one abnormal hook

`j-review-event-functions` is called with one plist per event. Its `:type` is one of `move`, `hide`, `resume`, `edit`, `rewrite`, or `end`, and it carries `:repository-root`, `:position` (commit ID, old and new paths, and hunk index with its line ranges), and fields specific to the type. Each listener runs under the same `condition-case` wrapper that `j-review--notify-rewrite` uses, so a failing listener is reported and skipped.

Where events come from:
- `move`: after a view is shown at a new position.
- `hide` and `resume`: from the commands of those names.
- `edit`: from a buffer-local `after-save-hook` installed next to the existing `j-review--notice-live-edit`. It carries the path and the line ranges changed since the last save, collected only when the hook has listeners.
- `rewrite`: from `j-review--notify-rewrite`, so both hooks see the same mapping.
- `end`: from `j-review-end`, before teardown, with `:interactive` set when the user ran it.

Alternative: advising the movement commands. That ties listeners to command names and misses moves made by resume and reanchoring.

### Comment records and an append-only log

A session's log is a sequence of entries, and comments are one kind of entry. A comment has `:id`, `:time`, `:source` (`typed`, another library's label, or a label saved by an earlier version), `:anchor`, and a body state: `(:text S)`, `(:segments ...)`, `(:pending)`, or `(:failed REASON)`. Changes are new entries rather than rewrites: `comment-resolve`, `comment-edit`, and `comment-delete` name the comment's ID. The renderer folds them, so the latest entry wins.

The interface for other libraries:
- `j-review-comments-add` takes a source, an anchor or the current position, and an optional body, and returns an ID.
- `j-review-comments-resolve` takes an ID and a body.
- `j-review-comments-log` takes an entry type and a plist, and stores a timed action entry.

Adding a comment or a log entry can create a session. Resolving a comment uses its existing session ID.

Alternative: mutable comment objects saved as a whole. That makes crash safety and keeping history harder for no gain.

### Anchors are snapshots

An anchor saves commit ID and subject, old and new paths, line range, hunk position, and an excerpt, taken when the comment is made. The selection comes from the region in a review pane when the mark is active, and otherwise the current hunk's new-side range, or its old-side range for a deletion. Snapshots mean reopening never needs Git and works after a rewrite or `git gc`. `j-review-comments-excerpt-lines` (default 15) caps the excerpt.

### Storage layout

Each session lives in `<git-common-dir>/j-review/sessions/<YYYYMMDDTHHMMSS>/`. The common directory is used rather than the worktree's own Git directory, so sessions from a linked worktree survive removing that worktree. Each `events.eld` entry is one printed plist, appended and flushed as it is saved. The reader skips a partial last line.

The directory is created by the first `add` or `log` call, so a review with no comments leaves nothing.

Alternative: a single JSON file rewritten after each entry. That's harder to keep consistent when Emacs crashes.

### Typed comment buffer

`j-review-comment` takes the anchor first, then pops up `*j-review comment*` in `text-mode` plus a minor mode. `C-c C-c` saves and `C-c C-k` cancels. The header line names the anchor, the same way Magit's commit buffer shows what is being committed. Each new comment or edit opens its own draft buffer. An edit is prefilled with the comment's latest text. `j-review-comment-edit` and `j-review-comment-delete` choose with `completing-read` and list comments at the current position first.

### Renderer and transcript buffer

The renderer folds the saved entries and applies rewrite mappings in order, so a commit amended twice shows its newest ID with its original ID noted. Location order sorts by the commit's index in the review, then by file index, then by starting line, and omits action entries. When an earlier session contains timed text segments, the renderer joins the saved text at the original comment anchor.

`C-c r t` shows a read-only live view, re-rendered on each new entry. `C-c r T` finishes the session. After that the buffer is editable, stops re-rendering so edits are never overwritten, and the session takes no new entries. A prefix argument on either command asks for the order, and the default comes from `j-review-comments-order` (default `time`). The buffer uses `markdown-mode` when it's available and `text-mode` otherwise. Copying uses `kill-new` and saving uses `write-region`. `j-review-comments-reopen` lists saved sessions and renders the one chosen.

Saved sessions open in a separate editable buffer, so reopening leaves edits to an already open transcript intact.

### Header status

The review header shows the strings returned by `j-review-header-functions`. A provider receives the checkout root and can request a redraw after changing its status.

### Keys and menu

Loading comments binds `;`, `t`, and `T` under the review prefix and adds a Comment group to the review menu. Evil uses these commands through the same review prefix.

## Risks / Trade-offs

- Edits to a finished transcript belong to that buffer. Use the comment edit command to change the session record.
- Live-source edit ranges are collected only while review event listeners are registered.
