# Spec Delta

## Purpose

Let a reviewer narrate a j-review session aloud and turn what they said, and where they were when they said it, into a transcript they can hand to an agent or anyone else.

## ADDED Requirements

### Requirement: Load narration as an optional library
Narration SHALL be provided by a library that users load explicitly. The core viewer SHALL load and work without it, and loading it SHALL NOT require a microphone, a recording program, or a transcription program until the user records a clip.

#### Scenario: Core without narration
- **WHEN** a user loads j-review without the narration library
- **THEN** every review command works and no narration keys or menu entries appear.

#### Scenario: Load without audio tools
- **WHEN** a user loads the narration library on a system with no recording or transcription program
- **THEN** the library loads without error, and the missing program is reported only when the user starts a clip.

### Requirement: Start and end a narration within a review
A narration SHALL belong to one active review session and SHALL start only on an explicit user command. A session SHALL have at most one narration in progress. Hiding and resuming the layout SHALL NOT end the narration.

#### Scenario: No active review
- **WHEN** the user runs a narration command outside an active review
- **THEN** the command explains that narration needs an active review and starts nothing.

#### Scenario: Talking starts a narration
- **WHEN** the user starts a clip in a review with no narration in progress
- **THEN** a narration starts and the clip begins recording.

#### Scenario: Review ends during narration
- **WHEN** the user ends a review with a narration in progress
- **THEN** j-review asks whether to finish the narration and open its transcript, and the narration's saved record is kept in either case.

### Requirement: Record speech in push-to-talk clips
The user SHALL start and stop each clip with the same command. The narration SHALL record audio only between those two commands, and the first clip SHALL start recording only after the user's command, never on its own.

#### Scenario: Toggle a clip
- **WHEN** the user runs the talk command, speaks, and runs it again
- **THEN** one clip is saved with its start time, its length, and the review position at its start.

#### Scenario: Recording cannot start
- **WHEN** the recording program is missing or exits with an error when a clip starts
- **THEN** the user sees the reason, including a hint about the operating system's microphone permission for Emacs, and no clip is left recording.

### Requirement: Log review actions during a narration
While a narration is in progress, the narration SHALL record the time of each move to a hunk, file, or commit, each edit saved to the live source, each amend, each hide and resume, and each source location the user visits outside the review. It SHALL record the cursor position or selected lines when each clip starts.

#### Scenario: Move during a narration
- **WHEN** the user moves to another hunk while a narration is in progress
- **THEN** the narration log records the time and the destination commit, path, line range, and hunk position.

#### Scenario: Browse outside the review
- **WHEN** the user hides the layout and visits a file
- **THEN** the narration log records that the user left the review and the path and line visited, without recording the visited file's contents.

### Requirement: Transcribe each clip in the background
Each clip SHALL be sent to the selected transcription engine as soon as recording stops. Transcription SHALL NOT block editing or review navigation, and each result SHALL appear in the transcript when it arrives.

#### Scenario: Keep reviewing while transcription runs
- **WHEN** the user stops a clip and moves to the next hunk
- **THEN** the move happens at once and the clip's text appears in the transcript once the engine returns.

### Requirement: Select recording and transcription programs
The user SHALL be able to configure the recording command and choose the transcription engine. The library SHALL provide an engine that runs a configurable shell command and reads plain text or timed JSON segments from it, and an engine that reads the clip's text from the minibuffer. Other libraries SHALL be able to add engines.

#### Scenario: Shell command engine
- **WHEN** the configured command writes plain text for a clip's audio file
- **THEN** that text becomes the clip's transcript.
- **AND** when it writes Whisper-style JSON with timed segments, the segments and their times are kept.

#### Scenario: Typed engine
- **WHEN** the typed engine is selected and a clip stops
- **THEN** the user types the clip's text in the minibuffer and that text becomes its transcript.

### Requirement: Anchor speech to the review position
Each clip SHALL be anchored to the review position and cursor or selection when it started. When the user moves during a clip and the engine returns timed segments, the clip's text SHALL be split at each move and each part anchored to the position it was spoken at.

#### Scenario: Move without timed segments
- **WHEN** the user moves during a clip and the engine returns plain text
- **THEN** the whole text is anchored to the starting position and the moves are listed after it with their times.

#### Scenario: Move with timed segments
- **WHEN** the user moves during a clip and the engine returns timed segments
- **THEN** each segment is anchored to the position the user was at when the segment began.

### Requirement: Follow rewritten commits
When a branch rewrite succeeds during a narration, the transcript SHALL name each anchored commit by its rewritten ID and note its earlier ID.

#### Scenario: Amend after speaking
- **WHEN** the user speaks about a commit and then amends it
- **THEN** that clip's anchor shows the amended commit ID and notes the ID it had before the amend.

### Requirement: Show narration status
While a narration is in progress, the review header SHALL show whether a clip is recording, the current clip's length, and the number of clips awaiting transcription.

#### Scenario: Recording with pending clips
- **WHEN** the user is recording a clip and two earlier clips await transcription
- **THEN** the header shows a recording mark, the current clip's elapsed time, and two pending clips.

### Requirement: Produce a self-contained transcript
The transcript SHALL be Markdown. It SHALL begin with the repository, the reviewed selection, and the start time, and list clips and logged actions in time order. Each anchor SHALL name the commit ID and subject, path, line range, and hunk position, followed by an excerpt of at most a configurable number of lines.

#### Scenario: Read without the repository
- **WHEN** a reader with no access to the repository reads a transcript
- **THEN** each spoken piece shows the code it was about, along with its commit, path, and lines.

#### Scenario: Anchor without a hunk
- **WHEN** a clip starts on a binary, mode-only, or rename-only change or on a commit with no changed files
- **THEN** the anchor names the commit and path where applicable and omits the excerpt.

### Requirement: Export the transcript only on request
Finishing a narration SHALL open the transcript in an editable buffer. The user SHALL be able to copy the buffer's text to the clipboard or save it to a chosen file. The narration SHALL NOT send a transcript or audio anywhere on its own.

#### Scenario: Edit then copy
- **WHEN** the user corrects a word in the transcript buffer and runs the copy command
- **THEN** the clipboard holds the corrected transcript.

#### Scenario: View before finishing
- **WHEN** the user opens the transcript while the narration is still in progress
- **THEN** the buffer shows the clips and actions so far, and the narration keeps recording events.

### Requirement: Keep narration records
Each narration SHALL save its event log and clip audio to its own directory under the repository's Git directory as it goes, so that a crash or a failed engine loses no recorded clip. Records SHALL stay until the user deletes them.

#### Scenario: Emacs exits during a narration
- **WHEN** Emacs exits while a narration is in progress
- **THEN** the event log and every finished clip remain on disk and can be reopened.

### Requirement: Rebuild a saved narration
The user SHALL be able to reopen a saved narration and rebuild its transcript, optionally transcribing every clip again with a different engine. Rebuilding SHALL NOT change the saved audio or event log.

#### Scenario: Compare engines
- **WHEN** the user rebuilds a saved narration with a different engine
- **THEN** a transcript built from that engine's results opens, and the original clips and log are unchanged.

### Requirement: Recover failed clips
A clip whose transcription fails SHALL stay in the transcript, marked as failed with the reason. The user SHALL be able to retry a failed clip, and its saved audio SHALL be kept.

#### Scenario: Engine error
- **WHEN** the transcription command exits with an error for a clip
- **THEN** the transcript marks that clip as failed with the error, and the next clips are still transcribed.

#### Scenario: Retry
- **WHEN** the user retries a failed clip and the engine succeeds
- **THEN** the clip's text replaces the failure mark in the transcript.

### Requirement: Narration keys
With the narration library loaded, the review prefix SHALL offer a key to toggle talking and a key to finish the narration, and the review menu SHALL offer both actions. With the Evil integration also loaded, a normal-state key in review windows SHALL toggle talking.

#### Scenario: Stock Emacs keys
- **WHEN** the narration library is loaded in a review window
- **THEN** `C-c r m` toggles talking and `C-c r M` finishes the narration.

#### Scenario: Evil key
- **WHEN** the Evil integration and the narration library are both loaded
- **THEN** `gm` in normal state in a review window toggles talking.
