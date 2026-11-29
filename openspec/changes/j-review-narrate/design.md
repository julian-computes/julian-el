# Design

## Context

The core viewer already has two extension points:
- `j-review-after-rewrite-hook` receives one event plist per successful rewrite, and each listener is wrapped in `condition-case`.
- Context providers are registered by ID.

Nothing reports movement, hide, resume, or session end. The header is drawn by `j-review--draw-header` once per move, so it can't show a running clock. The command map, the `j-review--actions` transient, and `j-review-evil.el` all come from `j-review-evil-keys`, which is applied but not yet archived. This change builds on that code.

Requirements are in `specs/j-review-narrate/spec.md` and `specs/j-review/spec.md`.

## Goals / Non-Goals

**Goals:**
- Keep engines and recorders swappable so the user can try transcription programs without editing the library.
- Build the transcript as a pure function of the saved log and the clip results, so rebuilding and comparing engines need nothing that was only in memory.

**Non-Goals:**
- Streaming partial results while the user speaks. The engine interface leaves room for it (see Decisions).
- Voice activity detection, noise handling, or audio processing of any kind.
- Managing models or installing transcription programs.

## Decisions

### Core reports events through one abnormal hook

`j-review-event-functions` is called with one plist per event. Its `:type` is one of `move`, `hide`, `resume`, `edit`, `rewrite`, or `end`, and it carries `:repository-root`, `:position` (commit ID, old and new paths, and hunk index with its line ranges), and fields specific to the type. Each listener runs under the same `condition-case` wrapper that `j-review--notify-rewrite` uses, so a failing listener is reported and skipped.

Where events come from:
- `move`: after a view is shown at a new position.
- `hide` and `resume`: from the commands of those names.
- `edit`: from a buffer-local `after-save-hook` installed next to the existing `j-review--notice-live-edit`. It carries the path and the line ranges changed since the last save.
- `rewrite`: from `j-review--notify-rewrite`, so both hooks see the same mapping.
- `end`: from `j-review-end`, before teardown, with `:interactive` set when the user ran it.

Alternative: narrate could advise the movement commands. That ties it to command names and misses moves made by resume and reanchoring. A hook is also the only way to meet the spec's "no dependency on listeners" rule.

### Header status through a header function hook

The core adds `(:eval (j-review--header-extras))` to the header line, which joins the non-nil strings returned by `j-review-header-functions`. Narrate adds a function that returns `● 00:07 · 2 pending`. While a clip is recording, a one-second timer calls `force-mode-line-update` on the review windows. No timer runs otherwise.

### Browsing outside the review is watched by narrate, not the core

While the layout is hidden, narrate adds a `window-buffer-change-functions` listener. When the selected window shows a file-visiting buffer, it records the path and the point's line. It records nothing more often than once per buffer change, and never the contents. This stays in narrate because only narration cares about it.

### Storage layout

Each narration lives in `<git-common-dir>/j-review/narrations/<YYYYMMDDTHHMMSS>/`. Using the common directory rather than the worktree's own Git directory means narrations made in a linked worktree survive removing that worktree. The directory holds:
- `events.eld`: one `prin1`ed plist per line, appended and flushed per event. A crash loses at most a partial last line, which the reader skips.
- `clip-NNN.wav`: the audio for each clip.
- `clip-NNN.<engine>.eld`: each engine's result for that clip, so engines' results sit side by side.

Each `move` and `clip-start` event stores a snapshot of the anchor's excerpt, commit subject, and line range. Rebuilding then never needs Git, and it still works after a rewrite or `git gc`.

Alternative: a single JSON file rewritten after each event. That's harder to keep consistent when Emacs crashes.

### Recorder

`j-review-narrate-record-command` is a list of strings, with `%f` replaced by the clip's audio path. The default is `("rec" "-q" "-c" "1" "-r" "16000" "-b" "16" "%f")`, which gives 16 kHz mono WAV, the input whisper.cpp expects. The command runs through `make-process`. Stopping a clip calls `interrupt-process` so that `rec` finishes the WAV header, and waits for the process to exit before handing the file to the engine. A value of nil means no audio, which pairs with the typed engine.

### Engine interface

`j-review-narrate-register-engine` takes an ID, a name, and a function `(AUDIO-FILE CALLBACK)`. The function returns at once. It calls `CALLBACK` once with one of three plists:
- `(:text STRING)`
- `(:segments ((START END TEXT) ...))`, with times in seconds from the clip start
- `(:error STRING)`

The return value may be a function that cancels the work. `j-review-narrate-engine` selects the engine by ID.

Streaming could be added later as an optional `(:partial ...)` call before the final one, without breaking existing engines.

Two engines come built in:
- **Shell.** `j-review-narrate-shell-command` is a list with `%f` for the audio file and `%o` for an output prefix in a temporary directory. After a zero exit status, the engine reads `%o.json`, then `%o.txt`, then stdout. It recognizes whisper.cpp JSON (`transcription[].offsets.from/to` in ms) and OpenAI Whisper JSON (`segments[].start/end` in seconds), and treats anything else as text. A non-zero exit status gives `:error` with the last lines of stderr. The README documents a whisper.cpp setup.
- **Typed.** Prompts with `read-string` when the clip stops, and the prompt names the clip's anchor. It ignores the audio, so it works with a nil recorder.

Clips are transcribed one at a time in a FIFO queue, because local Whisper uses all the CPU it gets.

Alternative: a single shell-command variable without the engine registry. That makes the typed engine and future streaming or cloud engines special cases.

### Splitting clips at moves

A segment is anchored to the last move whose time is at or before the clip start plus the segment's START. With plain text, the whole clip goes to its starting anchor, followed by `→` lines for each move. Times come from `float-time` in Emacs, and segment times are offsets from when the recorder process started. The few hundred milliseconds of recorder startup are an accepted skew.

### Transcript buffer

The renderer is a pure function of the parsed log, the engine results, and the rewrite mappings. It applies mappings in order, so a commit amended twice shows its newest ID with its original ID noted. While a narration is in progress, the buffer is a read-only live view that is re-rendered when an event or result arrives. Finishing makes it editable and stops re-rendering, so later edits are never overwritten. The buffer uses `markdown-mode` when it's available and `text-mode` otherwise. The copy command calls `kill-new` on the buffer text, which reaches the system clipboard through the usual select-enable-clipboard path. The save command calls `write-region` to a file the user picks. Rebuilding opens a new buffer named after the narration and the engine.

The excerpt limit is `j-review-narrate-excerpt-lines` (default 15). A selection at clip start replaces the hunk as the excerpt.

### Keys and menu

On load, narrate binds `m` and `M` in `j-review-command-map` and adds a "Narrate" group to `j-review--actions` with `transient-append-suffix`. `j-review-evil.el` binds `gm` with `with-eval-after-load 'j-review-narrate`, in both the read-only and source maps, the same way it binds the movement keys.

## Risks / Trade-offs

- [`gm` replaces Evil's `evil-middle-of-visual-line` in review windows] → It applies only while a review window is selected, and the README names the key it replaces.
- [macOS blocks microphone access for Emacs, or for the terminal it runs in, and `rec` records silence instead of failing] → The README covers granting permission, and a recorder failure message points at it. Detecting silent clips is left for later if it turns out to be a real problem.
- [Local transcription is slow on long clips and the queue backs up] → The header shows the pending count, and transcription never blocks review. Push-to-talk keeps clips short.
- [Audio fills disk over many narrations] → At 16 kHz mono, a minute is about 2 MB. Records are never removed automatically, so the README says where they live and how to delete them.
- [Edit events in the core grow the live-source bookkeeping] → Ranges are collected only when `j-review-event-functions` is non-nil.

## Open Questions

- The default whisper.cpp model and invocation in the README can be settled while the user experiments. That affects only documentation and defaults.
