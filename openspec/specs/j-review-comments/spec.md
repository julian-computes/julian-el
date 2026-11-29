# j-review-comments Specification

## Purpose

Let a reviewer leave typed comments anchored to code during a j-review session and turn them into a Markdown transcript to share with an agent or another reviewer.

## Requirements

### Requirement: Load comments as an optional library
Comments SHALL be provided by a library that users load explicitly. The core viewer SHALL load and work without it.

#### Scenario: Core without comments
- **WHEN** a user loads j-review without the comments library
- **THEN** every review command works and no comment keys or menu entries appear.

### Requirement: Keep one comment session per review
Each active review SHALL have at most one comment session. The session SHALL begin with its first comment, or with the first comment from another library, and SHALL save nothing for a review with no comments. Hiding and resuming the layout SHALL keep the same session.

#### Scenario: Review without comments
- **WHEN** the user reviews and ends without adding a comment
- **THEN** no session record is created.

#### Scenario: Hide and resume
- **WHEN** the user adds a comment, hides the layout, resumes, and adds another
- **THEN** both comments belong to the same session.

### Requirement: Add a typed comment
In an active review, the user SHALL be able to open a multi-line comment buffer, write a comment, and either save it or cancel it. Saving SHALL add the comment to the session with its anchor and time. Canceling SHALL add nothing.

#### Scenario: Save a comment
- **WHEN** the user opens a comment buffer, writes text, and saves
- **THEN** the session gains one typed comment with that text, its anchor, and the time it was opened.

#### Scenario: Cancel a comment
- **WHEN** the user opens a comment buffer and cancels
- **THEN** the session is unchanged.

#### Scenario: Open another draft
- **WHEN** the user starts another comment or edit while an earlier draft is open
- **THEN** the new draft opens in its own buffer and the earlier draft retains its text and anchor.

#### Scenario: No active review
- **WHEN** the user runs the comment command outside an active review
- **THEN** the command explains that comments need an active review and opens nothing.

### Requirement: Anchor comments to the code
Each comment SHALL be anchored to the selected lines when there is a selection, and to the current hunk otherwise. At a file-level stop the anchor SHALL be the file, and on a commit with no changed files it SHALL be the commit. The anchor SHALL save the commit ID and subject, paths, line range, hunk position, and an excerpt of the code at the time of the comment.

#### Scenario: Selection
- **WHEN** the user selects lines in the after pane and adds a comment
- **THEN** the anchor names those lines and its excerpt is their text.

#### Scenario: File-level stop
- **WHEN** the user adds a comment at a binary, mode-only, or rename-only change
- **THEN** the anchor names the commit and paths and has no excerpt.

### Requirement: Edit and delete comments
The user SHALL be able to edit or delete a comment in the current session, choosing among comments with those anchored at the current position offered first. Edits and deletions SHALL be added to the session's log as new entries, and the transcript SHALL show each comment's latest text.

#### Scenario: Edit a comment
- **WHEN** the user edits a saved comment
- **THEN** the transcript shows the new text, and the log keeps both versions.

#### Scenario: Delete a comment
- **WHEN** the user deletes a comment
- **THEN** the transcript no longer shows it, and the log keeps it with a deletion entry.

### Requirement: Accept comments from other libraries
Other libraries SHALL be able to add a comment to the session with its own source label, anchor, and either a body or a pending state. They SHALL be able to resolve a pending comment later with text, timed segments, or a failure reason, and add timed entries of their own to the session's log.

#### Scenario: Pending comment resolves
- **WHEN** a library adds a pending comment and later resolves it with text
- **THEN** the transcript shows the comment as pending until it resolves, then shows the text.

#### Scenario: Pending comment fails
- **WHEN** a library resolves a pending comment with a failure reason
- **THEN** the transcript keeps the comment marked as failed with that reason.

### Requirement: Follow rewritten commits
When a branch rewrite succeeds during a session, the transcript SHALL name each anchored commit by its rewritten ID and note its earlier ID. A commit rewritten more than once SHALL show its newest ID and its original ID.

#### Scenario: Amend after commenting
- **WHEN** the user comments on a commit and then amends it
- **THEN** that comment's anchor shows the amended commit ID and notes the ID it had before the amend.

### Requirement: Produce a self-contained transcript
The transcript SHALL be Markdown. It SHALL begin with the repository, the reviewed selection, and the session's start time. Each comment SHALL show its source and anchor, followed by an excerpt of at most a configurable number of lines and then its text.

#### Scenario: Read without the repository
- **WHEN** a reader with no access to the repository reads a transcript
- **THEN** each comment shows the code it was about, along with its commit, path, and lines.

### Requirement: Order the transcript by time or by location
The user SHALL be able to render the transcript in time order or in location order. Time order SHALL list comments and other log entries as they happened. Location order SHALL group comments by commit in review order, then by file, then by starting line, and SHALL omit entries that are not comments.

#### Scenario: Location order
- **WHEN** the user renders a session in location order after commenting on a later file before an earlier one
- **THEN** the earlier file's comments come first, and moves and other actions are not listed.

### Requirement: Export the transcript only on request
While a session is in progress, the transcript SHALL be viewable as a read-only live view that updates as the session changes. Finishing the session SHALL open the transcript in an editable buffer. The user SHALL be able to copy the buffer's text to the clipboard or save it to a chosen file. The library SHALL NOT send a transcript anywhere on its own.

#### Scenario: Live view
- **WHEN** the user opens the transcript and then adds a comment
- **THEN** the view shows the new comment without being reopened.

#### Scenario: Edit then copy
- **WHEN** the user finishes the session, corrects a word in the transcript buffer, and runs the copy command
- **THEN** the clipboard holds the corrected transcript.

### Requirement: Keep session records
Each session SHALL save its log to its own directory under the repository's Git directory as it goes, so that a crash loses no saved comment. Records SHALL stay until the user deletes them.

#### Scenario: Emacs exits during a session
- **WHEN** Emacs exits after the user saved comments
- **THEN** the session's log remains on disk with every saved comment and can be reopened.

### Requirement: Reopen a saved session
The user SHALL be able to reopen a saved session and render its transcript in either order, without needing the reviewed commits to still exist. Reopening SHALL NOT change the saved log.

#### Scenario: Reopen after the commits are gone
- **WHEN** the user reopens a session whose commits were rewritten and garbage-collected
- **THEN** the transcript renders with the saved anchors and excerpts.

#### Scenario: Reopen while editing a finished transcript
- **WHEN** the user reopens a session while an edited transcript of it is already open
- **THEN** the saved session opens in a separate buffer and the existing edits remain intact.

#### Scenario: Reopen an earlier spoken comment
- **WHEN** an earlier session contains saved text segments for a spoken comment
- **THEN** the transcript joins the saved text and shows it at the original comment anchor.

### Requirement: Finish the session when the review ends
When the user ends a review whose session has comments, j-review SHALL ask whether to finish the session and open its transcript. The session's record SHALL be kept whatever the answer.

#### Scenario: Decline at review end
- **WHEN** the user ends a review with comments and declines to open the transcript
- **THEN** the review ends and the session can be reopened later.

### Requirement: Comment keys
With the comments library loaded, the review prefix SHALL offer keys to add a comment, show the transcript, and finish the session, and the review menu SHALL offer the same actions.

#### Scenario: Stock Emacs keys
- **WHEN** the comments library is loaded in a review window
- **THEN** `C-c r ;` adds a comment, `C-c r t` shows the transcript, and `C-c r T` finishes the session.
