# Proposal

## Why

j-review carries context from an agent to the reviewer through Git notes, but nothing carries the reviewer's thoughts back. Typing comments breaks the flow of a review. Speaking while moving through the changes is faster, and a record of what the reviewer said and where they were gives an agent the reviewer's live reaction to the changeset.

## What Changes

- A new optional library, `j-review-narrate.el`, records a narrated review session. The user starts a narration explicitly, speaks in push-to-talk clips, and j-review logs where the user was and what they did between and during clips.
- Each clip is transcribed in the background as soon as recording stops. Recording and transcription are pluggable. The library ships a shell-command engine that reads plain text or Whisper-style JSON, and a typed engine that reads text from the minibuffer. A configurable recording command defaults to `rec` from SoX.
- Ending a narration opens a self-contained Markdown transcript in an editable buffer, with commands to copy it to the clipboard or save it to a file. Each spoken piece names its commit, path, line range, and a short code excerpt. When the engine returns timed segments, a clip is split at the moves the user made while speaking.
- Commit IDs in the transcript follow amends made during the narration.
- Each narration keeps its event log and audio under `.git/j-review/narrations/` until the user deletes them. A saved narration can be reopened and its transcript rebuilt, optionally with a different engine.
- Failed clips stay in the transcript with the reason and can be retried.
- The review header shows when a clip is recording and how many clips await transcription. Keys: `C-c r m` toggles talking, `C-c r M` ends the narration, the review menu gains matching entries, and `gm` toggles talking in Evil normal state in review windows.
- The core package reports review events to a public hook. It still records, transcribes, and sends nothing itself.
- Nothing is sent to an agent automatically. Streaming to an agent, agent replies, and showing comments in the context pane are out of scope.

## Capabilities

### New Capabilities

- `j-review-narrate`: Narrated review sessions, including clip recording, pluggable transcription, anchoring speech to review positions, the transcript and its export, saved narrations, and failure recovery.

### Modified Capabilities

- `j-review`: Adds a requirement that the viewer reports review events (movement, hide and resume, edits to the live source, amends, and session end) to listeners, without depending on any listener.

## Impact

- New `j-review/j-review-narrate.el`, loaded explicitly by users who want narration.
- `j-review/j-review.el` and `j-review/j-review-session.el`: a public review event hook, called on movement, hide, resume, live-source edits, successful rewrites, and session end. The header gains a slot that optional libraries can fill.
- `j-review/j-review-evil.el`: binds `gm` when narration is loaded.
- The review menu from `j-review-evil-keys` gains narration entries when the library is loaded. This change builds on that one.
- External programs, all optional and configurable: SoX `rec` for recording, and any transcription command such as `whisper.cpp`. Neither is needed to load the package or run the tests.
- Lint and ERT cover the new file. Tests use the typed engine and a fake recorder.
- README sections for narration setup, including the macOS microphone permission for Emacs.
