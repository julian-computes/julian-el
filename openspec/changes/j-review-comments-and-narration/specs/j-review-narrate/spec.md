# Spec Delta

## Purpose

Let a reviewer narrate a j-review session aloud, so that what they say becomes comments anchored to where they were, alongside a log of what they did.

## ADDED Requirements

### Requirement: Load narration as an optional library
Narration SHALL be provided by a library that users load explicitly and that builds on the comments library. Loading it SHALL NOT require a microphone, a recording program, or a transcription program until the user records a clip.

#### Scenario: Load without audio tools
- **WHEN** a user loads the narration library on a system with no recording or transcription program
- **THEN** the library loads without error, and the missing program is reported only when the user starts a clip.

### Requirement: Start and stop a narration within a review
A narration SHALL run within the review's comment session and SHALL start only on an explicit user command. A review SHALL have at most one narration in progress. Hiding and resuming the layout SHALL NOT stop it. Stopping a narration SHALL NOT finish the comment session.

#### Scenario: No active review
- **WHEN** the user runs a narration command outside an active review
- **THEN** the command explains that narration needs an active review and starts nothing.

#### Scenario: Talking starts a narration
- **WHEN** the user starts a clip in a review with no narration in progress
- **THEN** a narration starts and the clip begins recording.

#### Scenario: Typed and spoken comments together
- **WHEN** the user types a comment during a narration
- **THEN** the typed and spoken comments appear in one transcript.

### Requirement: Record speech in push-to-talk clips
The user SHALL start and stop each clip with the same command. Narration SHALL record audio only between those two commands. Each clip SHALL become a spoken comment anchored where the clip started, pending until its transcription returns.

#### Scenario: Toggle a clip
- **WHEN** the user runs the talk command, speaks, and runs it again
- **THEN** one clip is saved with its start time and length, and a pending spoken comment is added at the review position where it started.

#### Scenario: Recording cannot start
- **WHEN** the recording program is missing or exits with an error when a clip starts
- **THEN** the user sees the reason, including a hint about the operating system's microphone permission for Emacs, and no clip is left recording.

### Requirement: Log review actions during a narration
While a narration is in progress, narration SHALL log the time of each move to a hunk, file, or commit, each edit saved to the live source, each amend, each hide and resume, and each source location the user visits outside the review.

#### Scenario: Move during a narration
- **WHEN** the user moves to another hunk while a narration is in progress
- **THEN** the session log records the time and the destination commit, path, line range, and hunk position.

#### Scenario: Browse outside the review
- **WHEN** the user hides the layout during a narration and visits a file
- **THEN** the session log records that the user left the review and the path and line visited, without recording the visited file's contents.

### Requirement: Transcribe each clip in the background
Each clip SHALL be sent to the selected transcription engine as soon as recording stops. Transcription SHALL NOT block editing or review navigation, and each result SHALL resolve the clip's comment when it arrives.

#### Scenario: Keep reviewing while transcription runs
- **WHEN** the user stops a clip and moves to the next hunk
- **THEN** the move happens at once and the clip's text appears in the transcript once the engine returns.

### Requirement: Select recording and transcription programs
The user SHALL be able to configure the recording command and choose the transcription engine. Narration SHALL provide an engine that runs a configurable shell command and reads plain text or timed JSON segments from it. Other libraries SHALL be able to add engines.

#### Scenario: Plain text output
- **WHEN** the configured command writes plain text for a clip's audio file
- **THEN** that text becomes the clip's comment text.

#### Scenario: Timed segment output
- **WHEN** the configured command writes Whisper-style JSON with timed segments
- **THEN** the segments and their times are kept.

### Requirement: Split clips at moves
When the user moves during a clip and the engine returns timed segments, each segment SHALL be anchored to the position the user was at when the segment began. With plain text, the whole clip SHALL stay at its starting anchor and the moves SHALL be listed after it with their times.

#### Scenario: Move with timed segments
- **WHEN** the user moves during a clip and the engine returns timed segments
- **THEN** the transcript shows each segment under the position it was spoken at.

#### Scenario: Move without timed segments
- **WHEN** the user moves during a clip and the engine returns plain text
- **THEN** the whole text stays at the starting anchor and the moves follow it with their times.

### Requirement: Show narration status
While a narration is in progress, the review header SHALL show whether a clip is recording, the current clip's length, and the number of clips awaiting transcription.

#### Scenario: Recording with pending clips
- **WHEN** the user is recording a clip and two earlier clips await transcription
- **THEN** the header shows a recording mark, the current clip's elapsed time, and two pending clips.

### Requirement: Keep clip audio
Each clip's audio and each engine's result SHALL be saved in the session's record as soon as they exist, and kept until the user deletes the record.

#### Scenario: Emacs exits while clips are pending
- **WHEN** Emacs exits while clips await transcription
- **THEN** their audio remains in the session record and can be transcribed after reopening.

### Requirement: Recover failed clips
A clip whose transcription fails SHALL stay in the transcript, marked as failed with the reason. The user SHALL be able to retry it from its saved audio.

#### Scenario: Engine error
- **WHEN** the transcription command exits with an error for a clip
- **THEN** the transcript marks that clip as failed with the error, and the next clips are still transcribed.

#### Scenario: Retry
- **WHEN** the user retries a failed clip and the engine succeeds
- **THEN** the clip's text replaces the failure mark in the transcript.

### Requirement: Transcribe a saved session again
The user SHALL be able to reopen a saved session with a chosen engine and transcribe every clip again. Doing so SHALL NOT change the saved audio, the log, or other engines' results.

#### Scenario: Compare engines
- **WHEN** the user transcribes a saved session again with a different engine
- **THEN** a transcript built from that engine's results opens, and the original audio, log, and results are unchanged.

### Requirement: Narration keys
With the narration library loaded, the review prefix SHALL offer a key to toggle talking and a key to stop the narration, and the review menu SHALL offer both actions. With the Evil integration also loaded, a normal-state key in review windows SHALL toggle talking. Without the narration library, that Evil key SHALL keep its standard Evil meaning.

#### Scenario: Stock Emacs keys
- **WHEN** the narration library is loaded in a review window
- **THEN** `C-c r m` toggles talking and `C-c r M` stops the narration.

#### Scenario: Evil key
- **WHEN** the Evil integration and the narration library are both loaded, in either order
- **THEN** `gm` in normal state in a review window toggles talking.

#### Scenario: Evil without narration
- **WHEN** the Evil integration is loaded without the narration library
- **THEN** `gm` in a review window keeps its standard Evil meaning.
