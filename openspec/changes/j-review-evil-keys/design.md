# Design

## Context

Review keys live in two keymaps. `j-review-mode-map` serves the read-only panes: it is the major-mode map of `j-review-mode`, the minor-mode map of `j-review-view-mode` in highlighted historical panes, and the local map of the Ediff control buffer. The live source buffer in synchronized mode gets the prefix from `j-review--source-map`, an entry in `minor-mode-map-alist` keyed by the buffer-local `j-review--source-window`, whose filter enables it only in the review's own window. Each movement command calls `j-review--move` once, which computes one destination with `j-review--destination`, runs checkout checks, and shows the result. See [proposal.md](proposal.md) for motivation and the [spec delta](specs/j-review/spec.md) for required behavior.

## Goals / Non-Goals

**Goals:**
- Reuse the existing window scoping for every new binding.
- Keep the core free of Evil and Doom at load and compile time.

**Non-Goals:**
- Binding Doom's leader or localleader from the package. The README shows the opt-in `SPC g j` line, as it does today.
- Single-letter keys in the live source pane, where they would shadow editing commands.
- Changing the start menu of `M-x j-review`.

## Decisions

**Counted movement.** Each movement command reads a numeric prefix with `(interactive "p")`, and negative counts reverse direction. `j-review--move` takes the count, walks `j-review--destination` that many times on the committed data without displaying anything, and stops early at a boundary with a message. Checkout checks and the view update then run once for the final position, so a synchronized move switches HEAD a single time. Evil passes a count to non-motion commands as the prefix argument, so `3]d` works without extra code. Calling the command several times was rejected: it would redraw and switch the checkout for each intermediate position.

**Repeat map.** A `j-review-repeat-map` defined with `defvar-keymap :repeat t` binds `n`, `p`, `]`, `[`, `}`, and `{` to the six movement commands and marks them with the `repeat-map` property. This is stock Emacs and does nothing unless the user turns on `repeat-mode`. A transient with sticky suffixes was considered instead, but it would take over the keyboard while the user reads code.

**Action menu.** `j-review-dispatch`, in `j-review.el`, checks `j-review--visible-entry` for the selected frame. With no review it calls `j-review` and keeps its existing start menu. Otherwise it opens a transient prefix with `f`, `c`, and `r` for context scope, `R` for refresh, `a` for amend, `h` for hide, and `q` for end. The movement commands appear too, as transient suffixes that keep the menu open. `transient` ships with Emacs 31.1, the package's minimum, so requiring it adds no dependency. The command is also bound to `?` under the review prefix. A `completing-read` menu was rejected because it needs more keys per action.

**Evil library.** `j-review-evil.el` requires `j-review` and calls `evil-define-key*` through a declared function. It never requires Evil. Loaded after Evil, it binds the keys at once. Otherwise it binds them from `evil-mode-hook` the first time Evil mode starts, so loading it before Evil is harmless. This avoids `with-eval-after-load`, which package-lint rejects in packages. The read-only panes get normal-state auxiliary bindings on `j-review-mode-map`: the six bracket keys and `q` for `j-review-hide`. The live source pane gets the six bracket keys, without `q`, through auxiliary bindings on `j-review--source-map`. Each key there is a `menu-item` filtered by `j-review--source-prefix`, so other windows showing the buffer see the user's own bindings. Evil caches each buffer's active keymaps when the buffer enters a state, and a live buffer is usually already in normal state when the review attaches it. The session therefore runs a private `j-review--source-change-hook` after attaching or releasing a live buffer, and the Evil library adds `evil-normalize-keymaps` to it. The core still makes no reference to Evil.

## Risks / Trade-offs

- [Evil may not consult auxiliary maps for a keymap that enters through `minor-mode-map-alist` under a non-mode variable] → Verify this first in a test with Evil. If it fails, bind the keys with `evil-define-minor-mode-key` keyed on `j-review--source-window` and keep the same filter.
- [`]d` and `]f` shadow Doom's vc-gutter hunk and next-file keys inside review windows] → The meaning carries over (next hunk, next file), and windows outside the review keep Doom's bindings.
- [The menu's sticky movement suffixes and repeat-mode overlap] → Both are opt-in, and they apply to different situations: one is an open menu, the other a short burst after a prefixed key.
- [Lint may flag calls into Evil from a file whose package does not declare Evil] → Keep them behind `declare-function`, and bind the keys from `evil-mode-hook` when Evil is not yet loaded. package-lint accepts this form.

## Migration Plan

Nothing to migrate. Existing `C-c r` keys keep working. Users opt in with `(require 'j-review-evil)`, before or after Evil loads, and, in Doom, by binding `SPC g j` to `j-review-dispatch` in place of `j-review`.
