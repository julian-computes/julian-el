# Proposal

This change covers the retained text-comment workflow. Git history records the earlier narration implementation and its removal.

## Why

j-review carries context from an agent to the reviewer through Git notes. Typed comments give the reviewer a way to send feedback with the relevant code and a record of where each comment was made.

## What Changes

- A new optional library, `j-review-comments.el`, keeps one comment session per review. The user adds typed comments in a multi-line buffer. Each comment is anchored to the selected lines, or the current hunk when nothing is selected, and can be edited or deleted later.
- Each session saves its log under `.git/j-review/sessions/` as it goes and keeps it until the user deletes it. Commit IDs in the session follow amends made during the review.
- A session becomes a self-contained Markdown transcript, ordered by time or by location. Each comment names its commit, path, line range, and a short code excerpt. The transcript opens in a buffer, with commands to copy it to the clipboard or save it to a file. Saved sessions can be reopened.
- `C-c r ;` adds a comment, `C-c r t` shows the transcript, and `C-c r T` finishes the session. The review menu gains matching entries.
- The core package reports review events and lets optional libraries add status to the review header.
- Saved sessions from the earlier implementation can still display their saved spoken text at its original comment anchor.
- The reviewer chooses when to copy or save the transcript.

## Capabilities

### New Capabilities

- `j-review-comments`: Review comment sessions, including typed comments, anchors, editing and deleting, following rewrites, transcripts in time and location order, export, saved sessions, and an interface for other libraries to add comments.

### Modified Capabilities

- `j-review`: Adds review event listeners for movement, hide and resume, edits to the live source, amends, and session end, plus optional header status functions.

## Impact

- `j-review/j-review-comments.el`, loaded explicitly, provides typed comments and transcripts.
- `j-review/j-review.el` and `j-review/j-review-session.el`: a public review event hook, called on movement, hide, resume, live-source edits, successful rewrites, and session end. The header gains a slot that optional libraries can fill.
- The review menu from `j-review-evil-keys` gains comment entries when the library is loaded.
- The package checks and README cover comment commands, transcript rendering and export, and saved sessions.
