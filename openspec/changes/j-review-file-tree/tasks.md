# Tasks

## 1. File tree and line counts in the model

- [x] 1.1 Add `j-review--file-tree` in `j-review-model.el`. It takes a commit's file vector and returns nested directory and file nodes. It groups by new path, falling back to the old path, orders children by first appearance, and combines single-child directory chains. Verify with ERT tests for nesting, combining `a/b/`, a deletion, a rename across directories, and order matching the file vector.
- [x] 1.2 Add a `stats` slot to `j-review--commit`, loaded in `j-review--commit-at` from `git diff-tree --numstat -r -M -z` with the same arguments as the raw listing. Match entries by position, use nil for binary, and drop the vector on a length mismatch. Verify with ERT tests for a text change's counts, a binary file, a rename with edits, and a root commit.
- [x] 1.3 Add a helper that reports whether a file has line counts to show, using only the metadata check of `j-review--comparison-for` and never reading blobs. Verify with ERT tests that mode-only and rename-only changes have none and that no `diff` process runs.

## 2. Sidebar window and rendering

- [x] 2.1 Add `j-review-sidebar` (default t) and `j-review-sidebar-width` (default 30) to `j-review.el`, the `j-review-sidebar-current` face, and a `sidebar` slot on the session holding `:shown`, `:folded`, and `:opened`. Verify that `make -C j-review lint` passes.
- [x] 2.2 Add `j-review-sidebar-mode`, derived from `j-review-mode`, and `j-review--draw-sidebar`. It renders commit, directory, file, and "No changed files" rows with `j-review-sidebar-node` properties, status letters, rename labels, and counts. Verify with ERT tests on the drawn buffer text for a range with a nested commit, an empty commit, and a binary file.
- [x] 2.3 Add the sidebar window to the layout after `j-review--show-file`. Split the frame's root window to the left when the session shows it and the frame still passes `j-review--frame-room-p` without its width. Record it on the view, dedicate it, and fix its width. Verify with ERT tests that the window spans the frame's height at the configured width, that a frame of 60 columns opens without it, and that hunk movement inside one file keeps the same sidebar window.
- [x] 2.4 Redraw the sidebar at the end of `j-review--update-view`. Unfold the current commit, add it to `:opened`, highlight the current commit and file rows or the nearest visible ancestor, and set the window's point there. Verify with ERT tests that next-file moves the highlight, that moving into a folded commit unfolds only it, and that a file in a folded directory highlights the directory.
- [x] 2.5 Verify with an ERT test that the overview has no sidebar window and that returning to the layout restores it. Verify with another test that hiding and resuming keep a folded directory folded.

## 3. Sidebar interaction and toggle

- [x] 3.1 Bind `RET`, `mouse-1`, `TAB`, `n`, and `p` in `j-review-sidebar-mode-map`. Selecting a file or commit row calls `j-review--follow`, selecting a directory or pressing `TAB` folds it, and `n` and `p` move by row. Verify with ERT tests that RET on a file in another commit shows that file's first stop, and that TAB folds and unfolds a commit and a directory.
- [x] 3.2 Verify with an ERT test that selecting a file in another commit with pending edits in a synchronized review goes through the same pending-edit prompt as commit movement.
- [x] 3.3 Add `j-review-toggle-sidebar`, bound to `s` in `j-review-command-map` and listed as `s` "Sidebar" in `j-review--actions`. It deletes or adds the sidebar window without rebuilding Ediff, keeps the selected window, and falls back to the after pane when the sidebar was selected. It reports when the frame is too narrow. Verify with ERT tests that toggling twice from the after pane keeps it selected, that the state persists across a file move, and that `j-review-sidebar` set to nil starts hidden.
- [x] 3.4 Bind `RET`, `<return>`, and `TAB` for `j-review-sidebar-mode-map` in normal and motion states in `j-review-evil.el`. Verify with an ERT test, skipped without Evil, that RET in normal state on a file row moves the review and that `q` hides it.

## 4. Row annotations and notes markers

- [x] 4.1 Add `j-review-sidebar-annotation-functions` to `j-review.el`, called per commit and file row under `condition-case`, with results cached on the view by context generation and commit ID. Verify with ERT tests that an annotation appears after the row, that a failing function is reported once and skipped, and that `j-review-refresh-context` calls functions again.
- [x] 4.2 Register a notes annotation in `j-review-notes-mode` that marks commits with a note summary and files with a `## File:` section by new or old path. Disabling the mode removes it. Verify with ERT tests that only the noted file and commit show the marker, and that no marker shows with the mode off.

## 5. Documentation and checks

- [x] 5.1 Add a "Sidebar" section to `j-review/README.md`. Cover its contents, folding, keys including `C-c r s` and the Evil keys, the two options, narrow frames, the overview, and the annotation hook. Add `C-c r s` to the movement table. Verify that each documented command, key, and variable exists.
- [x] 5.2 Run `make -C j-review check PACKAGE_LINT_DIR=…` and verify that Checkdoc, package-lint, byte compilation, and ERT all pass. ERT reported 83 passes and one opt-in Magit test skipped.
- [x] 5.3 Open a review of this repository in a running Emacs and check the sidebar by hand. Check that it survives Ediff hunk movement, follows `]`, jumps on click, and toggles. In graphical Emacs, a historical review of `4ef35ec..c714ec4` kept the sidebar through hunk movement, followed `C-c r ]`, jumped on a mouse event at a file row, and toggled without changing focus.
