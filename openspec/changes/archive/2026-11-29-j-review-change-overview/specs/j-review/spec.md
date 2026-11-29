# Spec Delta

## ADDED Requirements

### Requirement: Show commit messages as context
Commit context SHALL show the current commit's full message before provider output. Range context SHALL show provider output, then one entry per commit in review order. Each entry SHALL show the abbreviated commit ID, the subject, the body, and the changed paths. This SHALL work with zero providers.

#### Scenario: Commit context
- **WHEN** the user selects commit context
- **THEN** the pane shows the commit's subject and body, followed by any provider output.

#### Scenario: Range context without providers
- **WHEN** no provider is registered and the user selects range context
- **THEN** the pane lists every commit in the review with its ID, subject, body, and changed paths.

#### Scenario: Commit without a body
- **WHEN** a commit message has only a subject
- **THEN** its entry shows the ID, subject, and changed paths, with no empty body text.

### Requirement: Follow entries in range context
Each commit and each changed path in range context SHALL be followable. Following one SHALL move the review there, as file and commit movement do.

#### Scenario: Follow a commit
- **WHEN** the user follows a commit entry
- **THEN** the review moves to that commit's first reviewable position.

#### Scenario: Follow a path
- **WHEN** the user follows a changed path under a commit entry
- **THEN** the review moves to the first position of that file in that commit.

### Requirement: Show the overview in the full frame
The viewer SHALL provide a command that shows range context in the full review frame. Running it again SHALL restore the review layout at the same position, with the same selected context scope. Following an entry or moving through the review from the overview SHALL also restore the layout.

#### Scenario: Toggle the overview
- **WHEN** the user runs the overview command and then runs it again
- **THEN** the frame first shows only range context and then shows the review layout at the earlier position and scope.

#### Scenario: Move from the overview
- **WHEN** the overview is shown and the user follows an entry or runs a movement command
- **THEN** the review layout returns and shows the destination.

#### Scenario: Hide from the overview
- **WHEN** the user hides the review from the overview and later resumes it
- **THEN** the review layout returns at the saved position.

#### Scenario: Evil key
- **WHEN** the optional Evil bindings are loaded and the user presses `o` in normal state in a read-only review pane
- **THEN** the viewer toggles the overview.

### Requirement: Read a change story
With review notes enabled, range context SHALL start with the change story for the review. The story SHALL be the description of the local branch whose tip is the review tip. When no such branch exists, the story SHALL be the note on the tip commit in a separate change-story notes ref. A review without a story SHALL show no story.

#### Scenario: Branch description
- **WHEN** a local branch points at the review tip and has a description
- **THEN** range context starts with that description.

#### Scenario: Several branches at the tip
- **WHEN** several local branches point at the review tip
- **THEN** the viewer uses the branch that was checked out when the review started, and otherwise the first branch in ref-name order.

#### Scenario: Fallback note
- **WHEN** no local branch points at the review tip and the tip commit has a note in the change-story ref
- **THEN** range context starts with that note.

#### Scenario: No story
- **WHEN** neither source has a story
- **THEN** range context shows the commit list and provider output only.

### Requirement: Edit a change story
With review notes enabled, the viewer SHALL provide a command that edits the change story in a buffer. Saving SHALL write the text to the source the story was read from. A new story SHALL go to the branch description when a branch points at the tip, and to the change-story note otherwise. Saving empty text SHALL remove the story. Canceling SHALL change nothing.

#### Scenario: Save an edit
- **WHEN** the user edits the story and saves
- **THEN** the source holds the new text and range context shows it.

#### Scenario: Cancel an edit
- **WHEN** the user cancels the story buffer
- **THEN** the story source is unchanged.

#### Scenario: Remove a story
- **WHEN** the user saves an empty story
- **THEN** the branch description or note is removed.

### Requirement: Check file notes against the commit
With review notes enabled, commit and range context SHALL list file sections in a commit's note that name a path the commit doesn't change.

#### Scenario: Note names an unchanged path
- **WHEN** a commit's note has a file section for a path that the commit doesn't add, delete, rename, or modify
- **THEN** commit and range context list that path as not changed by the commit.

#### Scenario: Notes match the commit
- **WHEN** every file section names a changed path
- **THEN** no such list appears.

### Requirement: Export review context as Markdown
With review notes enabled, the viewer SHALL export the change story, commit messages, and file notes for a revision or range as Markdown. Export SHALL not need an open review or a running Emacs server. The viewer SHALL also copy the export for the current review.

#### Scenario: Export a range
- **WHEN** a caller exports `BASE..TIP`
- **THEN** the output starts with the change story, if any. Its first line is a level-one heading.
- **AND** each commit follows in review order under a level-two heading of its abbreviated ID and subject, then its body.
- **AND** each file note follows under a level-three heading of its path.

#### Scenario: Export from a shell
- **WHEN** an agent runs the export script with a repository and a selection
- **THEN** the script prints the same Markdown using batch Emacs, without a running server.

#### Scenario: Invalid selection
- **WHEN** the selection cannot be resolved or contains no commits
- **THEN** export reports the specific problem and produces no Markdown.

#### Scenario: Copy from a review
- **WHEN** the user runs the copy command in a review
- **THEN** the export for the review's selection is placed on the kill ring.
