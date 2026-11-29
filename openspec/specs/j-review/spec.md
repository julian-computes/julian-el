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
