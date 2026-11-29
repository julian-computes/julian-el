# Tasks

## 1. Move by a count and repeat movement

- [x] 1.1 Give the six movement commands a numeric prefix with `(interactive "p")` and make `j-review--move` walk `j-review--destination` that many times before one checkout transition and one view update, stopping at a boundary with a message. Negative counts reverse direction. Verify with ERT in a temporary repository: a count of 3 lands three hunk stops ahead across a file boundary, an oversized count stops at the last stop, and a synchronized counted move across commits records a single HEAD change. Document counts in the README key table.
- [x] 1.2 Add `j-review-repeat-map` with `defvar-keymap :repeat t`, binding `n`, `p`, `]`, `[`, `}`, and `{` to the movement commands. Verify with ERT that each command's `repeat-map` property names the map and the map binds all six keys. Then, in Emacs with `repeat-mode` on, confirm that `C-c r n n n` moves three hunks. Document repeat-mode in the README.

## 2. Choose review actions from a menu

- [x] 2.1 Add `j-review-dispatch` to `j-review.el` using the built-in `transient`. It calls `j-review` when the selected frame shows no review, and otherwise opens a prefix with `f`, `c`, `r`, `R`, `a`, `h`, and `q`, plus movement suffixes that keep the menu open. Bind it to `?` under the review prefix. Verify with ERT that the no-review path calls the start menu (stubbed) and that the prefix binds each key to the intended command. Confirm the stock-load test still passes without Evil or Magit. Update the README's Doom example to bind `SPC g j` to `j-review-dispatch` and describe the menu.

## 3. Offer optional Evil bindings

- [x] 3.1 Confirm that Evil consults normal-state auxiliary bindings on `j-review--source-map`, which enters through `minor-mode-map-alist` under `j-review--source-window`. Record the outcome in this task, and switch to `evil-define-minor-mode-key` on that variable if it does not. Verify with a short ERT case gated on Evil being on the load path, like the Magit tests. Outcome: Evil consults the auxiliary map, and the `menu-item` filter limits it to the review window, so no fallback is needed. The Evil-gated test from 3.2 covers it.
- [x] 3.2 Write `j-review-evil.el`. It requires `j-review`, installs bindings inside `with-eval-after-load 'evil`, and binds `]d`/`[d`, `]f`/`[f`, `]r`/`[r`, and `q` (read-only panes only) as described in the design. Add it to the lint script's file list and confirm Checkdoc, byte compilation with warnings as errors, and package-lint pass without Evil on the load path. Verify with Evil-gated ERT cases that `3]d` moves three hunks in a historical pane, `]r` moves a commit in the live source pane, `q` hides from a read-only pane but not the live pane, and a second window on the live buffer keeps its ordinary binding for `]d`. Document loading the library in the README.

## 4. Verify in Doom

- [x] 4.1 In a Doom Emacs with Evil, load `j-review-evil` and bind `SPC g j` as the README shows. Open a synchronized and a historical review and confirm the bracket keys with counts, `q`, the menu from `SPC g j` with and without a visible review, and that Doom's `]d` and `]f` still work outside review windows. Run `make -C j-review check` and the Magit-enabled tests.
