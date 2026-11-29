# Proposal

## Why

The review header names the current file and its position among the commit's changed files, but it doesn't show the other files or how they're laid out. A reviewer moving file by file can't see what's left in the commit, or jump to a file without stepping through the ones before it. GitLab's merge request view solves this with a file tree beside the diff, and j-review should offer the same map.

## What Changes

- The review layout gains a sidebar along the left edge of the frame, for the full height of the frame. Its width is set by `j-review-sidebar-width`, 30 columns by default.
- The sidebar shows every commit in the review as a foldable node, oldest first. The current commit is expanded. Other commits stay collapsed until the user opens them, and a commit opens when the review moves into it.
- Under each commit, changed files are nested under their directories. A directory chain with a single child collapses into one row, and directories start expanded. Files appear in the same order that file movement visits them.
- Each file row shows its status letter, its name, and its added and removed line counts. A rename shows its old and new names. Binary, mode-only, and rename-only changes have no counts. A commit with no changed files shows one dimmed "No changed files" row.
- The current commit and file are highlighted, and point in the sidebar follows the review as it moves.
- RET or a mouse click on a file row moves the review to that file. On a commit row it moves to that commit. TAB folds or unfolds a node, and `n` and `p` move between rows. With `j-review-evil` loaded, the same keys work in normal state, and `q` and `o` behave as they do in other read-only panes.
- `C-c r s` and a `s` entry in the review menu toggle the sidebar for the current review. Focus stays where it was. `j-review-sidebar` chooses whether a review starts with the sidebar shown, and defaults to shown.
- Other libraries can annotate rows. With `j-review-notes-mode` on, commits with a note summary and files with a `## File:` section get a marker.
- When the frame is too narrow for both the sidebar and the review layout, the layout is shown without the sidebar instead of being blocked. The full-frame overview doesn't show the sidebar. It returns with the layout.
- Out of scope: marking files as viewed or visited, filtering or searching the tree, and comment counts from the comment sessions change. The annotation interface leaves room for comment counts later.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `j-review`: Adds requirements for the sidebar's layout and contents, following the review, moving the review from the sidebar, toggling it, fitting it into small frames and the overview, and row annotations shown by review notes.

## Impact

- `j-review/j-review-session.el`: builds the sidebar window after the rest of the layout, keeps the sidebar buffer and its fold state on the view, and redraws it on each move. Commit details gain lazily loaded line counts.
- `j-review/j-review.el`: the `j-review-sidebar` and `j-review-sidebar-width` options, the `j-review-toggle-sidebar` command bound to `s` in the command map, a menu entry, and a public row annotation hook.
- `j-review/j-review-notes.el`: registers an annotation that marks commits and files with notes.
- `j-review/j-review-evil.el`: normal state bindings for the sidebar.
- `j-review/test/j-review-test.el`: ERT coverage for the tree, folding, following, movement, toggling, narrow frames, the overview, and note markers.
- `j-review/README.md`: a section on the sidebar.
- No new dependencies. The comments and narration change touches the same command map and menu, but uses different keys.
