# Technical design

## Context

The [proposal](proposal.md) defines scope and the [requirements](specs/j-review/spec.md) define observable behavior. The package targets GNU Emacs. The historical viewer uses local Git and Emacs facilities, and the rewrite path uses Magit for staging and conflict handling. Doom and Evil can supply optional bindings.

## Goals / Non-Goals

Keep the review position independent of the active buffer and window configuration. Reuse normal visiting buffers for editable source to preserve major modes, project commands, and LSP. Keep revision selection, layout, and providers independent of the mechanism that mutates Git state. Session data is transient. Git recovery refs exist to keep interrupted rewrite objects reachable.

## Decisions

### Code sections and state

Keep production code in one file, `j-review/j-review.el`. Keep the package README and tests in the same package directory. Group the functions by the work they do.

| Section | Responsibility |
| --- | --- |
| Read committed changes | Resolve refs, list commits and changed files, and read historical file contents and committed hunks. |
| Move through the review | Find the next or previous hunk, file, or commit from prepared revision data. |
| Show the review | Own buffers and windows, display the header and context, highlight hunks through Ediff, and attach the visiting buffer once checkout and buffer checks pass. |
| Switch the checkout | Check for local edits and unexpected Git state, switch to the reviewed commit, and restore the original checkout at the end. |
| Amend and replay commits | Use Magit for staging and conflict resolution, protect the rewrite with recovery refs, and verify the result before updating the branch. Reuse checkout safety checks. |
| Get review context | Build the request for the selected scope, call providers in order, and return their text or errors to the view for display. |

Keep one registry entry per checkout, identified by the canonical root and worktree-specific Git directory. The session record holds the resolved selection, position, and context scope. The view holds the frame, saved window configuration, and owned buffers. A synchronized review also holds checkout state with the original and expected HEAD and attachment. An active rewrite has its own transaction record under checkout state. Historical reviews can run without checkout state. Load changed paths and historical buffers on demand.

Commands coordinate the steps directly. For example, `j-review-next-hunk` finds the destination, prepares the checkout if needed, records the new position after the checkout step succeeds, and refreshes the view. Keep the hunk identity in the committed data and let Ediff highlight it in the displayed buffers. Serialize checkout transitions for a session and guard them during conflict resolution or recovery. Verify shared branch refs across worktrees before publication.

### Read committed changes

Resolve and validate inputs before checkout changes. Enumerate explicit ranges as TIP minus reachability from BASE. Resolve branch review against all best merge bases and use them as exclusions. Materialize the commit list in reverse topological order and freeze it until the session updates it from a verified rewrite. Keep the input labels for display while using object IDs for lookups.

Compare each commit against its first parent, using the empty tree at a root. Get changed entries from Git with rename detection and NUL-delimited path output. Model each entry with status, old and new paths, and both tree sides. Use deterministic changed-file ordering for both directions. Pass revisions and paths as arguments without shell interpolation. Use Git or Emacs diff facilities for hunk discovery and Ediff for visual presentation. The command position must match the highlighted hunk. Disable whitespace suppression in review comparisons.

### Move through the review

Each textual file contributes ordered hunks. A changed file with no displayable textual hunks contributes one file-level stop. Hunk movement treats these as a single ordered sequence across commits. File movement crosses commit boundaries when necessary, landing at the first hunk or file-level stop. Commit movement lands at the first changed file or a commit-level empty state. A movement at either endpoint reports the boundary and leaves the selection unchanged. Compute the destination before touching checkout or rendering changes.

### Show the review

Save the owning frame's current window configuration when showing the review. Display a header above the comparison, left and right panes side by side, and a bottom context window. Show the short commit ID, subject, commit index and total, file index and total within the commit, old and new paths where relevant, and hunk index or status. Mark detached checkout, historical mode, dirty source, and rewrite pause in the layout. When the frame is too small to fit, report the layout constraint and keep the session resumable.

Pad the header above and below its text to separate it from the source panes. Show line numbers for historical text using the configured Emacs line-number style. Reserve enough space in the bottom pane to show its title, a provider heading, and the beginning of the provider text.

Use `ediff-buffers` with the plain single-frame layout and a horizontal split. The review uses the bottom Ediff control buffer for context text and drives the selection through `ediff-jump-to-difference`. Scope the comparison options and cleanup to each review's control buffer. The stock Emacs 31.1 development build prototype verified side-by-side windows, whitespace-sensitive hunks with surrounding Ediff configured to ignore whitespace, and preservation of a modified visiting buffer after teardown.

Use `j-review-mode`, derived from `special-mode`, for the read-only, non-visiting buffers owned by the review. The Ediff control buffer keeps `ediff-mode` and uses the review keymap. Show an explicit missing side for additions or deletions. Use the old path with the parent and the new path with the current commit for renames. For binary, metadata-only, or unsupported text representations, show file status and relevant metadata without trying to open binary payloads as text. Treat symlinks and submodule entries as historical metadata where visiting the path would follow a link or enter a different repository.

In synchronized mode, use the normal visiting buffer for an applicable regular file after verifying the checkout and buffer freshness. Keep commit-based navigation anchored to the committed diff even when the live right buffer has edits. Show the dirty state and avoid presenting the editable comparison as the committed revision. Refresh or map visual positions without silently shifting the review cursor to a new uncommitted change. Keep live buffers open on hide or end and dispose of review-owned historical and context buffers when finished.

Hide restores the window configuration from the last show operation and keeps the checkout and review position. Resume from any buffer on the owning frame saves the exploration layout before rebuilding the review. A frame closing must leave the session and recovery information accessible from another frame. Match keymap activation to review windows so ordinary visits to the same source buffer retain their editing bindings. Keep review-specific Ediff options local to the review.

### Commands and keybindings

The package and command prefix is `j-review`. All interactive commands are callable via `M-x` in stock Emacs. The review-local prefix defaults to `C-c r` and can be customized. The `j-review` entry menu includes all start commands and Resume. The package README shows an opt-in Doom binding at `SPC g j`, verified free in the local configuration where `SPC g R` runs `vc-revert`.

| Command suffix | Key after review prefix | Purpose |
| --- | --- | --- |
| `commit`, `range`, `branch` | Entry menu or `M-x` | Read the appropriate revision inputs and start a review. |
| `next-hunk`, `previous-hunk` | `n`, `p` | Move by hunk or file-level stop. |
| `next-file`, `previous-file` | `]`, `[` | Move by changed file. |
| `next-commit`, `previous-commit` | `}`, `{` | Move by commit. |
| `context-file`, `context-commit`, `context-range` | `f`, `c`, `r` | Select context scope. |
| `amend` | `a` | Select or confirm the destination, prepare the stage, and amend. |
| `hide`, `end` | `h`, `q` | Hide the layout temporarily or finish the session. |
| `resume` | Entry menu or `M-x` | Reopen the session from an exploration buffer. |
| `refresh-context`, `resynchronize` | `M-x` | Re-run providers or explicitly recover from unexpected checkout movement. |

Provide a customization option for synchronization, initially enabled, and a per-session override on entry. Document checkout effects, detached HEAD, behavior when hidden, historical exploration, staging, confirmation prompts, conflict recovery, and how to end while keeping an externally changed checkout.

### External launch

`j-review-open` is a public, noninteractive Lisp entry point callable through `emacsclient --eval` on a running Emacs server. Accept an explicit repository and revision selection plus optional checkout synchronization and frame settings. Share the selection, preflight, and rendering path with the interactive commands. Open in the selected live frame and report success or a specific blocker to the caller. Dirty-checkout preflight returns a blocker without opening a minibuffer prompt. The caller can request a historical view explicitly. Document how to select the server and pass repository paths and refs as data.

The entry point takes `:repository` and exactly one of `:commit`, `:range`, or `:branch` with `:base`. Optional `:frame` chooses a live Emacs frame. Optional `:checkout` accepts `historical` or `synchronized`. The historical viewer milestone defaults to `historical` and reports synchronized requests as unavailable. The full v1 default is synchronization. Return a property list with `:status opened` or `:status resumed`, the canonical `:repository`, and `:commit-count`, or with `:status blocked`, a symbolic `:reason`, and a `:message`.

The v1 external workflow ends when the review opens and the caller receives the result. The user navigates, edits, amends, and ends the session through the Emacs commands. A stable external interface for navigation or session queries can be added later. Context provider registration and the rewrite hook remain public extension points.

### Switch the checkout

1. Record the original symbolic branch or detached OID and check for ongoing Git operations. For synchronized entry, require a clean index, tracked worktree, unignored untracked set, and repository visiting buffers. When local edits block an interactive start, ask the user to open the requested revisions in historical mode or cancel. Noninteractive callers receive the blocker and can explicitly retry in historical mode. Preserve ignored infrastructure. Check for ignored paths that a target checkout would overwrite and use Git's no-overwrite behavior.
2. Detach at the first review commit using a non-forced checkout. For cross-commit movement, check expected HEAD and attachment, Git operation state, affected buffers, and changes before switching. After switching, verify the target and update stale unmodified buffers through normal revert mechanisms before display. Never automatically revert modified buffers. Keep unresolved buffer conflicts visible and pause the transition.
3. For pending edits, show Amend, Discard, and Cancel. Amend uses explicitly staged content and rechecks outstanding changes afterward. For Discard, show the exact paths and whether index contents, working files, or untracked files are affected. Act only on explicitly selected changes with confirmation. Require separate resolution of unsaved buffers before any operation that could invalidate their contents. If unrelated changes still obstruct checkout, preserve them and keep the review position.
4. Before ending a synchronized session, apply the same checks. Restore a named original branch at its current tip. Restore a detached original OID through the cumulative rewrite mapping if present. If the original branch was deleted or restore is otherwise unsafe, keep the session available for recovery. If HEAD or attachment changed outside a managed transition, pause writes until explicit resynchronization or let the user end while keeping that checkout.

Historical reviews leave HEAD, branch refs, index, and worktree untouched. Starting or returning to a historical view should work with dirty source buffers. Use expected-head checks after Git commands as well as before them and retain the prior position when a safe transition fails. The local package does not need to fetch missing objects for a review. Report required objects that are unavailable locally.

### Amend and replay commits

1. Resolve the explicit destination to a local branch. A branch review uses its named review branch as the proposed destination, with confirmation before rewriting. Commit and range reviews require branch selection. Verify the current review commit is on the destination's first-parent chain and that it and the replay suffix contain no merges. Reject a branch checked out in another worktree. Show the old tip, commit to amend, and successor count including commits outside the loaded range. Capture the expected destination tip at confirmation and recheck it before publication.
2. Use Magit staging to select the amend contents. Preserve commit metadata according to Git amend semantics and honor local hooks. For an intermediate amend, require the remainder after staging to be safe for replay, including absence of unstaged changes to partly staged paths. For a tip amend, preserve unstaged work and recheck before any later checkout. Protect the original tip with a temporary ref before rewriting and protect the new amend as soon as it is created.
3. Replay the exact ordered successor chain from the old tip onto the amended commit in the existing checkout, using Git's merge rebase backend on detached HEAD or on a private transaction ref. Disable automatic updates to other refs and preserve originally empty commits and commits that become empty. Prevent silent skipping of clean cherry-picks. During conflicts, maintain the transaction state and hand off to Magit. Respect user abort, and treat skipping, modifying the replay shape or an outcome that cannot be verified as a candidate requiring recovery rather than successful publication. The outcome and mapping must be verified before moving the destination. [Git rebase options](https://git-scm.com/docs/git-rebase)
4. Verify the resulting ancestry and that each expected old successor maps to the corresponding new commit, including unchanged identities if Git reused an object. Recheck destination worktree ownership. Update the branch via an expected-old-OID ref transaction. A concurrent move leaves the candidate recoverable and the review paused. Ordinary Git ref updates must not move branches other than the selected destination. [Git update-ref](https://git-scm.com/docs/git-update-ref)
5. Replace affected IDs in the frozen review sequence and resolved endpoints while preserving the set of reviewed positions. Invalidate affected caches. Re-anchor to the mapped commit, matching the old and new paths, then the nearest hunk by location. If the file disappeared, choose the closest remaining file by previous ordinal or the commit's empty state and report the fallback. Return to the mapped review commit when safe. If checkout or rendering fails after publication, record the new branch tip and mapped session state and enter recovery without repeating the ref update. Emit the success hook once after the branch and logical review state are updated.

On abort, restore the prior review position when safe and keep the original branch tip and any completed amend recoverable. On crash, Git state and transaction recovery refs let the user inspect or continue recovery through Git or Magit. Print the ref names and actual state when handing off or reporting partial failure. Remove temporary refs after verified success and keep refs needed for aborted or failed transactions until the user explicitly cleans them up.

### Get review context

The proposed API names are `j-review-register-context-provider` and `j-review-unregister-context-provider`. A registration has a unique identifier, display heading, supported scopes, and a function. Define duplicate registration behavior explicitly in the API, with replacement in place as the proposed default.

A provider receives a single read-only-by-contract request value with these fields. Pass values or fresh collections so provider code cannot mutate session state through them.

| Request field | Scope and meaning |
| --- | --- |
| `repository-root`, `scope` | Canonical checkout root and one of `range`, `commit`, or `file`. |
| `selection-kind`, `selection-labels` | Entry kind and names entered for display and lookup. |
| `base-ids`, `tip-id`, `commit-ids` | Resolved exclusions, resolved tip, and ordered frozen selection. Exclusions are empty for a single commit. |
| `commit-id`, `parent-id` | Commit and File scopes. Parent is absent at the root. |
| `old-path`, `new-path`, `change-kind` | File scope. Paths are repository-relative and a missing side is absent. |

Providers return a string or nil. Treat empty strings as missing. Run applicable providers synchronously in registration order on scope changes, relevant position changes, explicit refresh, and successful rewrite. A file context stays current as the user moves between hunks of the same file. If no file is selected, leave file context empty. Collect each provider's heading and text or concise error, then continue with the remaining providers. The view displays these results as inert text in the read-only context buffer. Providers choose their own storage and format.

### Rewrite hook

Call each function on `j-review-after-rewrite-hook` with one event containing the canonical repository root, fully qualified destination branch ref, old tip, new tip, and ordered old-to-new commit-ID pairs from the amended commit through the branch tip. Report pairs based on the actual published history. Repeated successful amendments emit per-transaction mappings, and the session composes them for restoration. Isolate hook errors from publication and other handlers. A failed or aborted rewrite emits no success event.

## Risks / Trade-offs

- Checkout affects every process using the repository. The review uses non-forced transitions, verifies expected state, and preserves recovery information when ownership is uncertain.
- Source buffers can contain uncommitted content during review. Committed navigation stays stable while the layout distinguishes the live comparison.
- Providers block Emacs during callbacks. Invoke them only when their inputs change or on explicit refresh. Providers can manage any caching they need.
- A Git ref update and an Emacs layout update cannot be committed atomically. Treat the verified Git update as publication and keep enough session data to retry checkout and rendering independently.

## Testing strategy

| Layer | Coverage |
| --- | --- |
| ERT unit tests | Revision and path parsing including unusual filenames, bidirectional boundary behavior, position re-anchoring, mapping composition, context scope request fields, provider order and error isolation, and hook arguments. |
| ERT with temporary local Git repositories | Root, merge and empty commits, diverged branches and multiple bases, added/deleted/renamed paths, whitespace, binaries and mode-only changes, offline historical review with dirty work, synchronized entry and restoration, non-forced checkout failures, ignored-path collisions, and external checkout movement. Assert refs, index, worktree contents, buffer state, and session position. |
| Rewrite integration tests | Amend a branch tip with leftover edits, amend an intermediate commit beyond the visible range, preserve empty and equivalent successors, reject an ineligible graph or a branch checked out elsewhere, handle ref races, continue a conflict and abort a second conflict, verify recovery refs, and assert one success hook with the full mapping. |
| Interactive Emacs checks | Use stock Emacs for all entry points and keys, confirm side-by-side and bottom windows, hide and resume from an ordinary source buffer, check that live editing and LSP remain usable, and resolve a conflict through Magit. Repeat with optional Doom/Evil bindings and a narrow frame. |
| Emacs server checks | Open a committed range through `emacsclient` in an existing frame. Verify the caller receives a result, a blocked synchronized request preserves the checkout and never prompts, and an explicit historical request works with the same dirty checkout. |

Use isolated fixtures and local Git configuration so tests never modify the developer's checkout or require a network connection. Include induced failure after publication to ensure that layout recovery does not replay the rewrite or duplicate its hook.

## Open Questions

- **Ediff and live edits.** Decide how to map committed hunk anchors onto a dirty visiting buffer when lines shift.
- **Magit continuation and mapping.** Test how Magit signals continue and abort for the chosen rebase invocation. Compare Git's rewrite records with explicit replay bookkeeping. Prove that the mechanism captures every expected pair, distinguishes success from abort or skip, and coexists with repository hooks.
- **Compatibility and recovery defaults.** The historical viewer requires GNU Emacs 31.1, based on the tested development build. Establish minimum Git and Magit versions from the integration prototypes. Choose concrete recovery-ref naming and cleanup instructions before documenting the public release.
