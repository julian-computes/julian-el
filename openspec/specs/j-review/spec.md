# j-review Specification

## Purpose

Let GNU Emacs users inspect committed Git changes, explore and edit source in the existing checkout, and view optional context from local extensions.

## Requirements

### Requirement: Review committed revisions
The viewer SHALL support a single commit, an explicit `BASE..TIP` range, a branch relative to a base, and a start commit through a tip, including the start commit. It SHALL resolve inputs to commit IDs at entry and present ranges oldest-first in topological order.

#### Scenario: Explicit range
- **WHEN** the user reviews `BASE..TIP`
- **THEN** the viewer includes commits reachable from TIP and excludes commits reachable from BASE.

#### Scenario: Branch review
- **WHEN** the user reviews a branch against a base branch
- **THEN** the viewer includes commits reachable from the review branch tip and excludes commits reachable from any best merge base.

#### Scenario: Start commit through tip
- **WHEN** the user reviews from a start commit that is an ancestor of the tip, or is the tip itself
- **THEN** the viewer includes the start commit and the commits reachable from the tip, and excludes commits reachable from any parent of the start commit.
- **AND** when the start commit is a root commit, the viewer includes every commit reachable from the tip.

#### Scenario: Invalid or empty selection
- **WHEN** a revision cannot be resolved, a branch pair has no shared ancestor, a start commit is not an ancestor of the tip, or a range contains no commits
- **THEN** the viewer explains the specific outcome before changing checkout or layout.

### Requirement: Show changes side by side
The viewer SHALL show the before and after versions in side-by-side panes. The header SHALL identify the current commit and its position in the range, the current file and its position among changed files in the commit, and the current hunk where applicable. The viewer SHALL show whitespace changes and represent added, deleted, and renamed paths.

#### Scenario: Root and merge commits
- **WHEN** the user reviews a root or merge commit
- **THEN** the viewer compares the root to an empty tree or the merge to its first parent and labels the merge.

#### Scenario: One side has no file
- **WHEN** the viewer displays an addition or deletion
- **THEN** it represents the absent side explicitly, and for a rename it identifies both paths.

### Requirement: Highlight historical source
Historical text panes SHALL be read-only, provide the review keys, and highlight syntax using the text, programming, or configuration mode selected by the file name.

#### Scenario: Historical source highlighting
- **WHEN** the viewer displays historical text whose file name selects a text, programming, or configuration mode
- **THEN** each present side uses the mode for its own path, with syntax highlighting where the user's Emacs enables it.
- **AND** file contents do not choose the mode or its settings, and the mode's hooks do not run.

#### Scenario: No applicable language mode
- **WHEN** a historical file name selects no text, programming, or configuration mode
- **THEN** the viewer shows the text read-only in `j-review-mode`.

### Requirement: Navigate the review by keyboard
The viewer SHALL provide next and previous commands for hunks, files, and commits. Hunk movement SHALL cross file and commit boundaries in both directions and stop at the endpoints. File and commit movement SHALL land at the first reviewable position in the destination.

#### Scenario: Cross a boundary
- **WHEN** the user moves forward from the last hunk or backward from the first hunk in a file
- **THEN** the viewer moves to the first or last position of the neighboring reviewable file, respectively, crossing commit boundaries as needed.

#### Scenario: No textual hunk
- **WHEN** the selection includes a binary, mode-only, or rename-only change
- **THEN** the change has a file-level stop, and commits with no changed files remain reachable through commit navigation.

### Requirement: Hide and resume the layout
The viewer SHALL let users hide the layout, browse arbitrary files using stock Emacs facilities and normal editing integrations, and resume at the saved position. It SHALL maintain transient review state and support one active review per checkout and one review layout per frame.

#### Scenario: Resume after source exploration
- **WHEN** the user hides the layout and then resumes
- **THEN** Emacs initially restores the previous layout and later shows the same review commit, file, hunk, and selected context scope, subject to changes caused by a rewrite.

#### Scenario: Duplicate session
- **WHEN** the user starts a review for a checkout that already has an active review
- **THEN** the viewer identifies the existing session and offers to resume it.

### Requirement: Synchronize the existing checkout
Synchronization SHALL default to enabled and be configurable. It SHALL use detached HEAD in the existing checkout and show the live source buffer on the right where applicable. When disabled, the viewer SHALL display historical buffers and leave the checkout available for exploration at its existing revision.

#### Scenario: Local edits block interactive entry
- **WHEN** an interactive synchronized start detects staged work, tracked changes, unignored untracked paths, or unsaved repository source buffers
- **THEN** j-review asks the user to open a historical review or cancel, preserving the current branch or detached checkout, index, working files, and unsaved buffers in either case.
- **AND** choosing historical review opens the requested committed revisions, while canceling leaves the current layout in place.

#### Scenario: Restore the original checkout
- **WHEN** a synchronized review ends safely
- **THEN** the viewer restores the original branch by name or the original detached commit, using the mapped commit if the session rewrote that detached revision.

#### Scenario: External checkout movement
- **WHEN** the viewer detects that HEAD or its attachment changed externally
- **THEN** it pauses, reports expected and actual state, and allows explicit safe resynchronization or exit that keeps the current checkout.

### Requirement: Protect pending edits
Before leaving a synchronized commit with pending edits, including at session end, the viewer SHALL offer Amend, Discard, and Cancel. Amend SHALL use the user's staged selection. Discard SHALL require confirmation of the affected changes. The viewer SHALL preserve unsaved buffers and unrelated changes.

#### Scenario: Edits remain after amend
- **WHEN** an amend at the branch tip succeeds but leaves unstaged edits that block checkout
- **THEN** the viewer keeps the edits and stays at the amended commit.

#### Scenario: Replay requires a clean remainder
- **WHEN** an intermediate amend has staged changes and other work would obstruct replay
- **THEN** the viewer preserves the staged selection and pauses before rewriting.

### Requirement: Rewrite a selected local branch
With synchronization enabled, the viewer SHALL amend an eligible commit using Magit staging and replay the linear successor chain through the tip of one explicitly selected local branch. It SHALL explain the affected branch and extent before proceeding and SHALL update the ref only if it still points to the expected tip.

#### Scenario: Successors extend beyond the visible range
- **WHEN** an amend targets an eligible commit and the branch tip extends beyond the visible range
- **THEN** the viewer replays those later commits too, including successors that become empty.

#### Scenario: Merge or nonlinearity prevents rewrite
- **WHEN** the reviewed commit is a merge, is outside the branch's first-parent chain, or the rewrite would cross a merge
- **THEN** Amend is unavailable with an explanation and the revisions remain inspectable.

#### Scenario: Conflict or abort
- **WHEN** replay conflicts or is interrupted
- **THEN** the viewer pauses and makes Magit available for resolution, continuation, or abort, and keeps the prior branch tip and any completed amend recoverable.
- **AND** abort leaves the destination branch at its prior tip.

### Requirement: Publish a successful rewrite
After a successful branch update, the viewer SHALL refresh the review using rewritten commit IDs, restore the closest valid review position, and call a post-rewrite hook once with the repository, destination branch, old and new branch tip, and full old-to-new commit mapping.

#### Scenario: Reanchor after removing a hunk
- **WHEN** a successful amend removes the file or hunk at the current position
- **THEN** the viewer stays on the mapped commit and reports the nearest remaining position.

#### Scenario: Ref changed concurrently
- **WHEN** the destination branch moved before publication
- **THEN** the viewer leaves that branch alone, keeps the candidate history recoverable, and emits no success hook.

### Requirement: Display provider context
The viewer SHALL show a read-only context pane with range, commit, and file scopes. File SHALL be the initial scope and the selected scope SHALL persist within the session. The viewer SHALL refresh context as relevant inputs change and support a session with zero providers.

#### Scenario: Multiple providers
- **WHEN** the viewer refreshes the selected scope
- **THEN** it calls registered providers synchronously in registration order and displays returned text under provider-identifying headings.
- **AND** it omits absent results and displays provider failures without preventing the remaining calls or navigation.

### Requirement: Run in GNU Emacs with local Git
The viewer SHALL expose named Emacs commands and configurable bindings, and SHALL operate locally without requiring an Emacs distribution, Evil, network access, a hosting provider, an agent, or a context storage format.

#### Scenario: Stock Emacs
- **WHEN** a user loads the package in GNU Emacs with its applicable dependencies and no Doom or Evil integration
- **THEN** the user can start, navigate, hide, resume, and end a review using the package commands.

### Requirement: Open a review from Emacs Lisp
The viewer SHALL expose `j-review-open` as a noninteractive entry point for opening a review in a running Emacs session. The caller SHALL be able to supply the repository and revision selection, override checkout synchronization, and select a frame.

#### Scenario: Open from emacsclient
- **WHEN** a caller invokes `j-review-open` through `emacsclient` with a valid revision selection and a frame available
- **THEN** j-review opens the review in that Emacs session and reports success to the caller.

#### Scenario: Noninteractive open is blocked
- **WHEN** a caller requests synchronized review but checkout preflight fails
- **THEN** j-review returns a specific blocker without prompting or changing the checkout.
- **AND** the caller can retry with historical mode selected explicitly.

### Requirement: Start a review from recent commits
The default interactive review command SHALL offer a list of recent commits from the current buffer's Git checkout. Choosing a commit SHALL review it and every later commit through HEAD. The command SHALL ask for a checkout only when the current buffer is not inside one.

#### Scenario: Review the latest commit
- **WHEN** the user runs the default review command in a checkout and accepts HEAD
- **THEN** the viewer opens a review of that single commit without asking for a review kind or a checkout directory.

#### Scenario: Review several recent commits
- **WHEN** the user chooses an older commit from the list
- **THEN** the viewer reviews that commit through HEAD, oldest first.

#### Scenario: Outside a checkout
- **WHEN** the user runs the default review command from a buffer that is not inside a Git checkout
- **THEN** the viewer asks for a checkout directory before listing commits.

#### Scenario: No commits
- **WHEN** the checkout has no commits
- **THEN** the viewer reports that there are no commits to review and opens nothing.

### Requirement: List recent commits relative to a base
The recent-commit list SHALL contain the commits on HEAD that the base does not have, newest first. It SHALL fall back to HEAD's most recent commits when no base is found, HEAD is detached, or HEAD has no commits of its own. A configurable limit, 30 by default, SHALL cap the list.

#### Scenario: Branch with its own commits
- **WHEN** HEAD is on a branch whose base is found and HEAD has commits the base lacks
- **THEN** the list contains only those commits, newest first, up to the limit.

#### Scenario: Automatic base detection
- **WHEN** the user has not configured a base
- **THEN** the viewer uses the first of HEAD's upstream, `origin/HEAD`, `main`, and `master` that resolves to a commit.

#### Scenario: Configured base
- **WHEN** the user has configured a base revision
- **THEN** the viewer uses that revision as the base instead of detecting one.

#### Scenario: Fallback list
- **WHEN** no base is found, HEAD is detached, or HEAD has no commits that the base lacks
- **THEN** the list contains HEAD's most recent commits, newest first, up to the limit.

#### Scenario: Candidate description
- **WHEN** the list is shown
- **THEN** each candidate shows the abbreviated commit ID and subject, annotated with its relative date and author, and the completion UI keeps the list in its Git order.

### Requirement: Accept typed revisions in the picker
The recent-commit picker SHALL accept input that matches no candidate. It SHALL treat a `BASE..TIP` input as an explicit range and any other input as a start revision reviewed through HEAD.

#### Scenario: Typed start revision
- **WHEN** the user enters a revision that is not in the list, such as `HEAD~40`
- **THEN** the viewer reviews from that revision through HEAD.

#### Scenario: Typed range
- **WHEN** the user enters `BASE..TIP`
- **THEN** the viewer opens that explicit range.

#### Scenario: Typed revision is not an ancestor
- **WHEN** the user enters a revision that is not HEAD or an ancestor of HEAD
- **THEN** the viewer explains that the revision is not on HEAD's history and opens nothing.

### Requirement: Offer to resume from the picker
When the checkout already has an active review, the recent-commit picker SHALL list resuming it as its first candidate and use it as the default.

#### Scenario: Resume by default
- **WHEN** the checkout has an active review and the user accepts the picker's default
- **THEN** the viewer resumes that review at its saved position.

#### Scenario: Choose a different commit
- **WHEN** the checkout has an active review and the user chooses a commit instead
- **THEN** the viewer identifies the existing session and offers to resume it, as for any duplicate session.

### Requirement: Reach other review kinds interactively
With a prefix argument, the default interactive review command SHALL offer the commit, range, branch, and resume choices. The commit prompt SHALL complete from the recent-commit list. The branch prompts SHALL complete local branch names and default the base to the base used by the recent-commit list.

#### Scenario: Prefix argument
- **WHEN** the user runs the default review command with a prefix argument
- **THEN** the viewer asks for the commit, range, branch, or resume choice.

#### Scenario: Branch base default
- **WHEN** the user reviews a branch interactively and accepts the default base
- **THEN** the viewer uses the configured or detected base, and uses `main` only when it finds neither.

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

### Requirement: Move by a count
Hunk, file, and commit movement SHALL accept a count and move that many units in the given direction as one step. Movement SHALL stop at the last reachable position when the count passes an endpoint.

#### Scenario: Move three hunks
- **WHEN** the user moves forward by hunk with a count of 3
- **THEN** the viewer shows the position three hunk stops ahead, crossing file and commit boundaries as needed, and the intermediate positions are not displayed.

#### Scenario: Count passes the end
- **WHEN** the count is larger than the number of remaining stops
- **THEN** the viewer moves to the last stop in that direction and reports that it reached the boundary.

#### Scenario: Synchronized checkout
- **WHEN** a counted move in a synchronized review lands on a different commit
- **THEN** the checkout changes once, directly to the destination commit, subject to the usual pending-edit checks.

### Requirement: Repeat movement without the prefix
When the user has enabled `repeat-mode`, the viewer SHALL let the next and previous hunk, file, and commit commands repeat through their single keys after any of them is invoked through the review prefix.

#### Scenario: Step through hunks
- **WHEN** `repeat-mode` is on and the user invokes the next hunk command through the review prefix
- **THEN** pressing `n` again moves to the next hunk, and the other movement keys continue the repetition until another key is pressed.

#### Scenario: Repeat mode off
- **WHEN** `repeat-mode` is off
- **THEN** each movement requires the review prefix, as before.

### Requirement: Choose review actions from a menu
The viewer SHALL provide a command that opens a menu of review actions with one key per action while the selected frame shows a review. The menu SHALL include context scope selection, context refresh, amend, hide, and end. Without a visible review, the command SHALL offer the start choices instead.

#### Scenario: Review visible
- **WHEN** the user runs the menu command in a frame that shows a review
- **THEN** the viewer lists the review actions with their keys, and a single key runs the chosen action.

#### Scenario: No review visible
- **WHEN** the user runs the menu command in a frame that shows no review
- **THEN** the viewer offers the commit, range, branch, and resume choices.

### Requirement: Offer optional Evil bindings
An optional library SHALL bind Evil normal-state keys in review windows: `]d` and `[d` for the next and previous hunk, `]f` and `[f` for files, and `]r` and `[r` for commits, each accepting a count. In read-only review panes, `q` SHALL hide the review. The bindings SHALL apply only in windows that belong to a visible review, and the core package SHALL not require Evil.

#### Scenario: Navigate with Evil keys
- **WHEN** Evil and the optional library are loaded and the user presses `3]d` in normal state in a review pane
- **THEN** the viewer moves three hunks forward.

#### Scenario: Same buffer outside the review
- **WHEN** the live source buffer from a synchronized review is also shown in a window outside the review layout
- **THEN** that window keeps the user's ordinary bindings for these keys, and `q` keeps its usual meaning in the live source pane.

#### Scenario: Without Evil
- **WHEN** the user loads j-review without Evil or the optional library
- **THEN** the review works with the review prefix, the menu command, and repeat-mode support.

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

### Requirement: Report review events to listeners
The viewer SHALL report each review event to registered listeners: a move to a new position, hiding and resuming the layout, an edit saved to the live source, a successful rewrite with its commit mapping, and the end of the session. Each event SHALL identify the repository and the review position. The viewer SHALL NOT depend on any listener.

#### Scenario: Listener receives a move
- **WHEN** a listener is registered and the user moves to the next hunk
- **THEN** the listener receives one move event naming the repository, commit, file paths, and hunk of the new position.

#### Scenario: Listener fails
- **WHEN** a listener signals an error while handling an event
- **THEN** the viewer reports the failure, completes the user's action, and still calls the remaining listeners.

#### Scenario: No listeners
- **WHEN** no listener is registered
- **THEN** the viewer behaves as it does without event reporting.

### Requirement: Show optional review header status
The viewer SHALL let registered functions provide short status strings for the review header. Each function SHALL receive the current review's checkout root.

#### Scenario: Status provider returns text
- **WHEN** a registered function returns a status string for the review
- **THEN** the review header displays that string.

#### Scenario: Status provider returns nil
- **WHEN** a registered function returns nil
- **THEN** the provider contributes no status text.
