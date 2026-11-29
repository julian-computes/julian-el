# j-review Specification

## Purpose

Let GNU Emacs users inspect committed Git changes, explore and edit source in the existing checkout, and view optional context from local extensions.

## Requirements

### Requirement: Review committed revisions
The viewer SHALL support a single commit, an explicit `BASE..TIP` range, and a branch relative to a base. It SHALL resolve inputs to commit IDs at entry and present ranges oldest-first in topological order.

#### Scenario: Explicit range
- **WHEN** the user reviews `BASE..TIP`
- **THEN** the viewer includes commits reachable from TIP and excludes commits reachable from BASE.

#### Scenario: Branch review
- **WHEN** the user reviews a branch against a base branch
- **THEN** the viewer includes commits reachable from the review branch tip and excludes commits reachable from any best merge base.

#### Scenario: Invalid or empty selection
- **WHEN** a revision cannot be resolved, a branch pair has no shared ancestor, or a range contains no commits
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
