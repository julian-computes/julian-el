# Proposal

Typed comments and transcripts are supported. The recording and transcription sections below describe the original implementation, which was later removed.

## Why

j-review carries context from an agent to the reviewer through Git notes, but nothing carries the reviewer's thoughts back. A reviewer should be able to leave comments anchored to the code, by typing or by speaking while moving through the changes. Collected together with where the reviewer was, those comments give an agent the reviewer's reaction to the changeset.

## What Changes

- A new optional library, `j-review-comments.el`, keeps one comment session per review. The user adds typed comments in a multi-line buffer. Each comment is anchored to the selected lines, or the current hunk when nothing is selected, and can be edited or deleted later.
- Each session saves its log under `.git/j-review/sessions/` as it goes and keeps it until the user deletes it. Commit IDs in the session follow amends made during the review.
- A session becomes a self-contained Markdown transcript, ordered by time or by location. Each comment names its commit, path, line range, and a short code excerpt. The transcript opens in a buffer, with commands to copy it to the clipboard or save it to a file. Saved sessions can be reopened.
- A second optional library, `j-review-narrate.el`, builds on comments. It records push-to-talk clips and transcribes each one in the background as a spoken comment. It also logs where the reviewer moved and what they did during the narration. When the engine returns timed segments, a clip is split at the moves the user made while speaking.
- Recording and transcription are pluggable. Narration ships a shell-command engine that reads plain text or Whisper-style JSON. A configurable recording command defaults to `rec` from SoX. Saved clips can be transcribed again with a different engine. Failed clips stay in the transcript with the reason and can be retried.
- Keys:
  - `C-c r ;` adds a comment, `C-c r t` shows the transcript, and `C-c r T` finishes the session.
  - With narration loaded, `C-c r m` toggles talking, `C-c r M` stops the narration, and `gm` toggles talking in Evil normal state in review windows.
  - The review menu gains matching entries.
- The review header shows when a clip is recording and how many clips await transcription.
- The core package reports review events to a public hook. It still stores, records, transcribes, and sends nothing itself.
- Nothing is sent to an agent automatically. Streaming to an agent, agent replies, and showing comments in the context pane are out of scope.

## Capabilities

### New Capabilities

- `j-review-comments`: Review comment sessions, including typed comments, anchors, editing and deleting, following rewrites, transcripts in time and location order, export, saved sessions, and an interface for other libraries to add comments.
- `j-review-narrate`: Narrated review, including push-to-talk clips, pluggable recording and transcription, action logging, splitting clips at moves, recording status, retrying, and re-transcribing.

### Modified Capabilities

- `j-review`: Adds a requirement that the viewer reports review events (movement, hide and resume, edits to the live source, amends, and session end) to listeners, without depending on any listener.

## Impact

- New `j-review/j-review-comments.el` and `j-review/j-review-narrate.el`, each loaded explicitly. Narration requires comments.
- `j-review/j-review.el` and `j-review/j-review-session.el`: a public review event hook, called on movement, hide, resume, live-source edits, successful rewrites, and session end. The header gains a slot that optional libraries can fill.
- `j-review/j-review-evil.el`: binds `gm` when narration is loaded.
- The review menu from `j-review-evil-keys` gains comment and narration entries when those libraries are loaded. This change builds on that one.
- External programs, all optional and configurable: SoX `rec` for recording, and any transcription command such as `whisper.cpp`. Neither is needed to load the package, use typed comments, or run the tests.
- Lint and ERT cover the new files. Narration tests use a stub engine and a fake recorder.
- README sections for comments and narration, including the macOS microphone permission for Emacs.
