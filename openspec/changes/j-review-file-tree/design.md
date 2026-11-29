# Design

## Context

`j-review--show-file` builds the layout each time the current file changes. A text change goes through Ediff's plain window setup, which runs `delete-other-windows`. Other changes go through `j-review--show-static`, which also starts from `delete-other-windows`. Either way, a header window is then split above the panes and the context pane is grown to seven lines. `j-review--update-view` redraws the header and context on every move, and finishes by selecting the after pane. Buffers made with `j-review--new-buffer` are recorded on the view and killed by `j-review--close-comparison` when the layout is rebuilt or hidden.

Commit details come from `git diff-tree --raw -r -M -z`, loaded lazily per commit by `j-review--commit-at` and cached on the selection. They carry status, paths, modes, and object IDs, but no line counts. File order in a commit is Git's path order, which keeps every directory's entries contiguous.

`j-review--frame-room-p` requires 52 columns and 18 lines. Range context already lists every commit with clickable files through `j-review--follow`, and the sidebar reuses that path for movement. Context results are cached under `j-review--context-generation`, which provider registration and the story editor bump.

Requirements are in `specs/j-review/spec.md`.

## Goals / Non-Goals

**Goals:**
- Add the sidebar without changing how the Ediff panes, header, or context pane are built.
- Make redrawing cheap enough to run on every move, so the sidebar is always a pure rendering of the session's position and fold state.

**Non-Goals:**
- A general tree widget. The sidebar renders its own rows with text properties and has no dependency on treemacs, `hierarchy`, or `widget`.
- Showing the sidebar outside the review layout, for example while hidden or in the overview.

## Decisions

### Split the frame's root window after the layout is built

After `j-review--show-file` finishes, and when the sidebar is enabled and fits, the viewer splits `(frame-root-window)` to the left with the new window at `j-review-sidebar-width` columns. Splitting the root window gives a full-height column beside the header, both panes, and the context pane, without rebuilding them. The window is dedicated, has `window-size-fixed` set to `width`, and is recorded in a new `sidebar` slot on the view. It doesn't join `window-buffers`, so a sidebar window deleted by hand doesn't force a rebuild of the comparison.

Every rebuild of the layout adds the sidebar again, because Ediff's setup deletes it. The sidebar's buffer is made with `j-review--new-buffer`, so it is killed with the other layout buffers and needs no cleanup of its own.

Alternative: a side window through `display-buffer-in-side-window`. A side window survives `delete-other-windows`, but it shares the left side with the user's own side windows, such as treemacs or dired-sidebar. It is also saved into the window configuration that hiding restores. Splitting the root keeps the sidebar strictly inside the review layout.

### Fit check

The layout still requires `j-review--frame-room-p`. The sidebar is added only when the frame width minus the sidebar width still passes that check, so narrow frames lose the sidebar and never the review. The overview already calls `delete-other-windows` on the after pane, which removes the sidebar. Returning rebuilds the layout and adds it back.

### Fold and visibility state live on the session

A new `sidebar` slot on `j-review--session` holds a plist with these keys:
- `:shown`, initialized from `j-review-sidebar`.
- `:folded`, a hash of fold keys.
- `:opened`, the commit indexes the user has unfolded or moved into.

Fold keys are `(COMMIT-INDEX)` for commits and `(COMMIT-INDEX . DIRECTORY)` for directories. Indexes rather than IDs keep folds stable across amend and replay, which keep the commit count and order. The session outlives hiding and resuming, so folds do too. A commit is unfolded when it is in `:opened`, or when it is the current commit. Moving into a commit adds it to `:opened`.

### Rendering

`j-review--draw-sidebar` erases the buffer and inserts one line per visible row. Each line carries a `j-review-sidebar-node` text property naming its kind, commit index, file index, or directory, and its fold key. It runs at the end of every `j-review--update-view`, after the header, and after each fold change. The header, context, and sidebar are all small enough to redraw every time.

Rows:
- A commit row is a fold indicator, the 7-character ID, and the subject, truncated by `truncate-lines`.
- A directory row is indented by depth and shows the combined path with a trailing slash.
- A file row shows the status letter, the base name, or `old -> new` for a rename across directories, and right-aligned `+N −M` counts. Counts use the `diff-added` and `diff-removed` faces.
- A commit with no files gets one dimmed `No changed files` row.

The tree comes from a pure function, `j-review--file-tree`, which takes a commit's file vector and returns nested nodes. It groups by directory components of the new path, falling back to the old path for deletions. It orders children by first appearance in the file vector, so reading order equals next-file order. It combines a directory with its only child when that child is also a directory. Keeping this pure lets ERT check grouping, combining, and ordering without windows.

The current commit and file rows get an overlay with the `j-review-sidebar-current` face, which inherits from `highlight`. When the file is folded away, the overlay goes on the nearest visible ancestor. `set-window-point` moves the sidebar window to that row and `recenter` is not used, so the sidebar scrolls only when the row would leave the window.

### Line counts

Line counts load with the commit details, from `git diff-tree --numstat -r -M -z` with the same arguments. They are matched to files by position, because both commands list the same pairs in the same order with the same rename detection. A length mismatch drops the counts for that commit rather than guessing. Counts are stored in a new `stats` slot on `j-review--commit` as a vector parallel to `files`.

A file shows no counts when numstat reports `-` (binary), or when the cheap metadata check is true: a non-regular mode or identical object IDs. That covers mode-only and rename-only changes. Only the parts of `j-review--comparison-for` that need no blob read are used, so drawing never runs `diff`.

Commit details load for every commit as soon as the sidebar draws its rows, as range context already does. That is one `diff-tree` pair per commit, cached for the life of the review.

Alternative: count hunks from `j-review--native-hunks`. That runs `diff` on both blobs of every visible file and gives hunks, not lines.

### Movement and keys

`j-review-sidebar-mode` derives from `j-review-mode`, so the review prefix, `q`, and Evil's read-only pane keys come along. Its map adds the following bindings:
- `RET` and `mouse-1`/`follow-link`: select the row.
- `TAB`: fold or unfold.
- `n` and `p`: move to the next or previous row.

Selecting a file calls `j-review--follow` with the commit and file indexes, and selecting a commit calls it with the commit index. Pending-edit protection, checkout switching, and leaving the overview all come from `j-review--go`. As with any move, `j-review--update-view` then selects the after pane, so picking a file puts point in the code.

`j-review-toggle-sidebar` flips `:shown`. When hiding, it deletes the sidebar window. When showing, it splits the root window and draws. Either way it keeps the selected window, falling back to the after pane when the selected window was the sidebar. It doesn't rebuild the Ediff session. It is bound to `s` in `j-review-command-map` and appears as `s` "Sidebar" in the Context group of `j-review--actions`.

`j-review-evil.el` binds `RET`, `TAB`, and `<return>` in normal and motion states for `j-review-sidebar-mode-map`, because Evil's motion map would otherwise take `RET`. `j` and `k` already move by lines.

### Annotations

`j-review-sidebar-annotation-functions` is an abnormal hook. Each function is called with a plist of `:repository-root`, `:commit-id`, and either nothing else, for a commit row, or `:old-path` and `:new-path`, for a file row. It returns a short string or nil. Results are joined with spaces after the row text, and each call runs under `condition-case` so a failing function is reported once and skipped. Results are cached on the view under `j-review--context-generation` and the commit ID, so `j-review-refresh-context` and story edits clear them and a rewrite misses naturally.

`j-review-notes-mode` adds a function that reads the note once per commit with the existing `j-review--note` and `j-review--notes-sections`. It returns `✎` for a commit with a summary, and for a file whose new or old path has a section, mirroring the file context lookup. Disabling the mode removes it.

## Risks / Trade-offs

- [Ediff notices the extra window and re-sets up its windows on a later command, which would delete the sidebar] → `ediff-keep-window-config` compares only Ediff's own windows and buffers. An ERT test moves between hunks with the sidebar shown and asserts it survives. If it doesn't, the viewer redraws the sidebar from `ediff-after-setup-windows-hook`.
- [Large ranges cost a `diff-tree` and a `--numstat` per commit up front] → The same cost is already paid by range context and the overview, and results are cached. The picker caps ranges at 30 commits unless the user types a larger one.
- [A note read per commit on each draw is slow with notes on] → Annotations are cached per generation, so a note is read once per commit until context is refreshed.
- [Narrow frames that used to fit 52 columns now lose the sidebar silently] → This is the intended behavior. The toggle reports "Frame too narrow for the sidebar" when it can't show it.
- [Status letters and counts take room in 30 columns] → Names truncate before counts, and the width is customizable.

## Migration Plan

None. The sidebar is on by default. Users who don't want it set `j-review-sidebar` to nil.
