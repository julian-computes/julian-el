# Spec Delta

## ADDED Requirements

### Requirement: Show a sidebar of the review
The review layout SHALL include a sidebar along the left edge of the frame, for the full height of the frame, beside the header, the side-by-side panes, and the context pane. Its width SHALL be configurable. The sidebar SHALL list every commit in the review, oldest first, with each commit's changed files beneath it.

#### Scenario: Open a review
- **WHEN** the user opens a review with the sidebar enabled in a frame wide enough for it
- **THEN** the sidebar occupies the left edge of the frame at the configured width, and the rest of the layout is to its right.

#### Scenario: Commit rows
- **WHEN** the sidebar is shown for a review of several commits
- **THEN** it lists one row per commit, in review order, naming the commit's abbreviated ID and subject.

### Requirement: Arrange changed files as a tree
Under each commit, the sidebar SHALL nest changed files under their directories. A directory with exactly one child, where that child is a directory, SHALL be combined with it into one row. Files SHALL appear in the order file movement visits them. A renamed file SHALL appear under its new path.

#### Scenario: Nested directories
- **WHEN** a commit changes `a/b/c.el`, `a/b/d.el`, and `e.el`
- **THEN** the sidebar shows one `a/b/` row containing `c.el` and `d.el`, and an `e.el` row beside it.

#### Scenario: Order matches file movement
- **WHEN** the user reads a commit's file rows from top to bottom
- **THEN** they appear in the order that next-file movement visits them.

### Requirement: Describe each changed file
Each file row SHALL show the file's status letter and name, and its added and removed line counts for a text change. A rename or copy SHALL show its old and new names. A binary, mode-only, or rename-only change SHALL show no line counts. A commit with no changed files SHALL show a single row saying so.

#### Scenario: Text change
- **WHEN** a commit modifies a text file, adding 4 lines and removing 2
- **THEN** its row shows `M`, the file name, and the counts 4 and 2.

#### Scenario: Rename without content change
- **WHEN** a commit renames a file without changing its content
- **THEN** its row shows `R`, the old and new names, and no counts.

#### Scenario: Empty commit
- **WHEN** a commit in the review changes no files
- **THEN** its only child row says that it has no changed files.

### Requirement: Fold sidebar nodes
Commit and directory rows SHALL fold and unfold. The current commit SHALL be unfolded when the sidebar is first shown, and other commits folded. Moving the review into a commit SHALL unfold it. Directories SHALL start unfolded. Other fold changes SHALL last until the review ends, including across layout rebuilds, hiding, and resuming.

#### Scenario: Initial folding
- **WHEN** the sidebar is first shown for a review of three commits, positioned on the second
- **THEN** only the second commit's files are visible.

#### Scenario: Move into a folded commit
- **WHEN** the user moves the review into a commit whose row is folded
- **THEN** that commit's row unfolds, and other commits keep their fold state.

#### Scenario: Fold state survives hiding
- **WHEN** the user folds a directory, hides the review, and resumes it
- **THEN** the directory is still folded.

### Requirement: Follow the review in the sidebar
The sidebar SHALL highlight the current commit's row and the current file's row, and SHALL keep the current file's row visible with point on it. If the current file is inside a folded directory, the sidebar SHALL highlight the nearest visible ancestor row.

#### Scenario: Move to the next file
- **WHEN** the user moves to the next file
- **THEN** the highlight and point in the sidebar move to that file's row.

#### Scenario: Current file is folded away
- **WHEN** the current file lies in a folded directory
- **THEN** the directory's row is highlighted and the folds don't change.

### Requirement: Move the review from the sidebar
RET or a mouse click on a file row SHALL move the review to the first stop of that file. On a commit row, it SHALL move to the first stop of that commit. On a directory row, RET SHALL fold or unfold it. TAB SHALL fold or unfold the node at point. The sidebar SHALL provide keys that move point to the next and previous rows. Moving from the sidebar SHALL follow the same rules as other review movement, including pending-edit protection in a synchronized review.

#### Scenario: Jump to a file
- **WHEN** the user presses RET on a file row in another commit
- **THEN** the review shows that commit and file at its first stop.

#### Scenario: Pending edits
- **WHEN** a synchronized review has pending edits and the user selects a file row in another commit
- **THEN** the viewer asks how to handle the edits, as it does for commit movement.

### Requirement: Toggle the sidebar
The viewer SHALL provide a command and a review menu entry that hide or show the sidebar for the current review, without changing the selected window. A user option SHALL choose whether new reviews start with the sidebar shown. It SHALL default to shown. The choice for a review SHALL last until it ends.

#### Scenario: Hide and show
- **WHEN** the user runs the toggle command twice from the after pane
- **THEN** the sidebar disappears and then returns, and the after pane stays selected.

#### Scenario: Start hidden
- **WHEN** the user option is off and the user opens a review
- **THEN** the layout appears without the sidebar until the user toggles it.

### Requirement: Fit the sidebar to the frame
When the frame is too narrow to show both the sidebar and the review layout, the viewer SHALL show the layout without the sidebar instead of refusing to open the review. The full-frame overview SHALL not show the sidebar. Returning to the layout SHALL show it again, if it is enabled for the review.

#### Scenario: Narrow frame
- **WHEN** the frame is wide enough for the review layout but not for the sidebar as well
- **THEN** the review opens without the sidebar.

#### Scenario: Overview
- **WHEN** the user shows the overview and then returns to the layout
- **THEN** the overview fills the frame without the sidebar, and the sidebar returns with the layout.

### Requirement: Annotate sidebar rows
The viewer SHALL let optional libraries add a short annotation to commit and file rows, and SHALL show annotations from every registered source. With review notes enabled, a commit with a note summary and a file with a note section SHALL each show a marker.

#### Scenario: File note marker
- **WHEN** review notes are enabled and a commit's note has a section for one of its files
- **THEN** that file's row shows a marker and the commit's other file rows do not.

#### Scenario: Notes disabled
- **WHEN** review notes are not enabled
- **THEN** no row shows a note marker.

### Requirement: Use the sidebar with Evil
With the optional Evil bindings loaded, the sidebar's row, fold, and selection keys SHALL work in normal state. `q` and `o` SHALL hide the review and toggle the overview, as in other read-only panes.

#### Scenario: Select a file in normal state
- **WHEN** the Evil bindings are loaded and the user presses RET on a file row in normal state
- **THEN** the review moves to that file.
