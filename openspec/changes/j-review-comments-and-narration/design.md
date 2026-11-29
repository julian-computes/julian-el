# Design

## Context

The core viewer already has two extension points:
- `j-review-after-rewrite-hook` receives one event plist per successful rewrite, and each listener is wrapped in `condition-case`.
- Context providers are registered by ID.

Nothing reports movement, hide, resume, or session end. The header is drawn by `j-review--draw-header` once per move, so it can't show a running clock. The command map, the `j-review--actions` transient, and `j-review-evil.el` all come from `j-review-evil-keys`, which is applied but not yet archived. In the command map, `c` is the commit context scope.

Requirements are in `specs/j-review/spec.md`, `specs/j-review-comments/spec.md`, and `specs/j-review-narrate/spec.md`.

## Goals / Non-Goals

**Goals:**
- Make a comment the shared unit, so typed comments and voice clips use one record, one log, one renderer, and one export path.
- Keep engines and recorders swappable so the user can try transcription programs without editing the library.
- Build the transcript as a pure function of the saved log and clip results, so reopening, reordering, and comparing engines need nothing that was only in memory.

**Non-Goals:**
- Streaming partial results while the user speaks. The engine interface leaves room for it.
- Showing comments in the context pane. A provider over the session's comments can be added later without changing the record.
- Voice activity detection, audio processing, managing models, or installing programs.

## Decisions

### Three layers, each depending only on the one below

- **Core (`j-review`):** reports review events and has a header slot. It knows nothing about comments.
- **Comments (`j-review-comments`):** sessions, the log, anchors, typed comments, editing and deleting, following rewrites, the renderer, the transcript buffer, reopening, and comment keys. It listens to the core's `rewrite` and `end` events.
- **Narrate (`j-review-narrate`):** the recorder, engines, transcription queue, action logging, splitting clips, re-transcribing, retrying, header status, and narration keys. It listens to `move`, `hide`, `resume`, and `edit`, and adds comments and log entries through the comments interface.

Alternative: one library with optional audio. That puts the recorder and engine settings in front of users who only type, and makes the comments code harder to test on its own.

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

A session's log is a sequence of entries, and comments are one kind of entry. A comment has `:id`, `:time`, `:source` (`typed`, `voice`, or another library's label), `:anchor`, and a body state: `(:text S)`, `(:segments ...)`, `(:pending)`, or `(:failed REASON)`. Changes are new entries rather than rewrites: `comment-resolve`, `comment-edit`, and `comment-delete` name the comment's ID. The renderer folds them, so the latest entry wins.

The interface for other libraries:
- `j-review-comments-add` takes a source, an anchor or the current position, and an optional body, and returns an ID.
- `j-review-comments-resolve` takes an ID and a body.
- `j-review-comments-log` takes an entry type and a plist, and stores a timed action entry.

Each function creates the session if needed.

Alternative: mutable comment objects saved as a whole. That makes crash safety and keeping history harder for no gain.

### Anchors are snapshots

An anchor saves commit ID and subject, old and new paths, line range, hunk position, and an excerpt, taken when the comment is made. The selection comes from the region in a review pane when the mark is active, and otherwise the current hunk's new-side range, or its old-side range for a deletion. Snapshots mean reopening never needs Git and works after a rewrite or `git gc`. `j-review-comments-excerpt-lines` (default 15) caps the excerpt.

### Storage layout

Each session lives in `<git-common-dir>/j-review/sessions/<YYYYMMDDTHHMMSS>/`. The common directory is used rather than the worktree's own Git directory, so sessions from a linked worktree survive removing that worktree. The directory holds:
- `events.eld`, owned by comments: one `prin1`ed plist per line, appended and flushed per entry. A crash loses at most a partial last line, which the reader skips.
- `clip-NNN.wav` and `clip-NNN.<engine>.eld`, owned by narrate, so the results of different engines sit side by side.

The directory is created by the first `add` or `log` call, so a review with no comments leaves nothing.

Alternative: a single JSON file rewritten after each entry. That's harder to keep consistent when Emacs crashes.

### Typed comment buffer

`j-review-comment` takes the anchor first, then pops up `*j-review comment*` in `text-mode` plus a minor mode. `C-c C-c` saves and `C-c C-k` cancels. The header line names the anchor, the same way Magit's commit buffer shows what is being committed. Editing reuses the buffer, prefilled with the comment's latest text. `j-review-comment-edit` and `j-review-comment-delete` choose with `completing-read` and list comments at the current position first.

### Renderer and transcript buffer

The renderer is a pure function of the entries, any engine results, the rewrite mappings, and an order (`time` or `location`). It applies mappings in order, so a commit amended twice shows its newest ID with its original ID noted. Location order sorts by the commit's index in the review, then by file index, then by starting line, and leaves out action entries. Narrate hands the renderer the segment-splitting result as already-anchored pieces, so the renderer has no audio knowledge.

`C-c r t` shows a read-only live view, re-rendered on each new entry. `C-c r T` finishes the session. After that the buffer is editable, stops re-rendering so edits are never overwritten, and the session takes no new entries. A prefix argument on either command asks for the order, and the default comes from `j-review-comments-order` (default `time`). The buffer uses `markdown-mode` when it's available and `text-mode` otherwise. Copying uses `kill-new` and saving uses `write-region`. `j-review-comments-reopen` lists saved sessions and renders the one chosen.

### Recorder

`j-review-narrate-record-command` is a list of strings, with `%f` replaced by the clip's audio path. The default is `("rec" "-q" "-c" "1" "-r" "16000" "-b" "16" "%f")`, which gives 16 kHz mono WAV, the input whisper.cpp expects. The command runs through `make-process`. Stopping a clip calls `interrupt-process` so `rec` finishes the WAV header, and waits for the process to exit before the file is queued.

### Engine interface

`j-review-narrate-register-engine` takes an ID, a name, and a function `(AUDIO-FILE CALLBACK)`. The function returns at once. It calls `CALLBACK` once with one of three plists:
- `(:text STRING)`
- `(:segments ((START END TEXT) ...))`, with times in seconds from the clip start
- `(:error STRING)`

It may return a function that cancels the work. `j-review-narrate-engine` selects the engine by ID. Streaming could be added later as optional `(:partial ...)` calls before the final one.

The built-in shell engine uses `j-review-narrate-shell-command`, a list with `%f` for the audio file and `%o` for an output prefix in a temporary directory. After a zero exit status, it reads `%o.json`, then `%o.txt`, then stdout. It recognizes whisper.cpp JSON (`transcription[].offsets.from/to` in ms) and OpenAI Whisper JSON (`segments[].start/end` in seconds), and treats anything else as text. A non-zero exit status gives `:error` with the last lines of stderr.

Tests register a stub engine that returns fixed text or segments. There's no typed engine for users, because typed comments cover that need.

Clips are transcribed one at a time in a FIFO queue, because local Whisper uses all the CPU it gets.

### Splitting clips at moves

A segment is anchored to the last move whose time is at or before the clip start plus the segment's START. Times come from `float-time` in Emacs, and segment times are offsets from when the recorder process started. The few hundred milliseconds of recorder startup are an accepted skew.

### Browsing outside the review is watched by narrate

While the layout is hidden during a narration, narrate adds a `window-buffer-change-functions` listener. When the selected window shows a file-visiting buffer, it logs the path and the point's line, at most once per buffer change and never the contents. This stays in narrate because only action logging needs it.

### Header status

The core adds `(:eval (j-review--header-extras))` to the review header, joining the non-nil strings returned by `j-review-header-functions`. Narrate adds `● 00:07 · 2 pending`. A one-second timer calls `force-mode-line-update` only while a clip is recording.

### Keys and menu

- On load, comments binds `;`, `t`, and `T` in `j-review-command-map` and adds a "Comment" group to `j-review--actions` with `transient-append-suffix`.
- Narrate binds `m` and `M` and adds a "Narrate" group the same way.
- `j-review-evil.el` has a table with one entry per optional library. It binds an entry's keys once Evil is set up and the library is loaded, checking again from `after-load-functions`, because package-lint rejects `with-eval-after-load` in packages. The narrate entry binds `gm` in the read-only and source maps, the same way the movement keys are bound. Comments gets no Evil key, because `gc` is the comment operator in Doom and evil-commentary.

## Risks / Trade-offs

- [`gm` replaces Evil's `evil-middle-of-visual-line` in review windows] → It applies only in review windows, and the README names the key it replaces.
- [macOS blocks microphone access for Emacs, or for the terminal it runs in, and `rec` records silence instead of failing] → The README covers granting permission, and a recorder failure message points at it. Detecting silent clips is left for later if it turns out to be a real problem.
- [Local transcription is slow on long clips and the queue backs up] → The header shows the pending count, and transcription never blocks review. Push-to-talk keeps clips short.
- [Audio fills disk over many sessions] → At 16 kHz mono, a minute is about 2 MB. Records are never removed automatically, so the README says where they live and how to delete them.
- [Edits made in the finished transcript buffer are not written back to the session] → This is intended: the buffer is the thing the user hands on. The comment edit command changes the session itself.
- [Edit events grow the core's live-source bookkeeping] → Ranges are collected only when `j-review-event-functions` is non-nil.

## Open Questions

- The default whisper.cpp model and invocation in the README can be settled while the user experiments. That affects only documentation and defaults.
