# Spec Delta

## MODIFIED Requirements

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

## ADDED Requirements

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
