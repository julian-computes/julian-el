# Proposal

## Why

Every review action uses the `C-c r` prefix, so stepping through a review costs four keypresses per hunk. Evil and Doom users have conventions for this kind of movement, such as `]d` for the next diff hunk, that j-review does not follow.

## What Changes

- Movement commands accept a count, so `C-u 3 C-c r n` or `3]d` moves three hunks, files, or commits in one step.
- With `repeat-mode` on, `n`, `p`, `]`, `[`, `}`, and `{` repeat the last movement without the prefix.
- A new `j-review-dispatch` command opens a single-key menu of review actions while a review is visible, and the start menu otherwise. It is bound under the review prefix and suggested for Doom's `SPC g j`.
- A new optional library, `j-review-evil.el`, adds normal-state keys in review windows: `]d`/`[d` for hunks, `]f`/`[f` for files, and `]r`/`[r` for commits. In read-only review panes, `q` hides the review.
- The core package still loads and works without Evil or Doom.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `j-review`: Adds requirements for counted and repeatable movement, an action menu, and optional Evil bindings scoped to review windows.

## Impact

- `j-review/j-review.el`: counted movement commands, repeat map, dispatch command and its binding.
- `j-review/j-review-session.el`: movement across several positions with a single view update and checkout transition.
- New `j-review/j-review-evil.el`, loaded explicitly by users of Evil.
- Lint, tests, and the README. The lint script covers the new file, and Evil tests run only when Evil is on the load path.
- Uses `transient`, which ships with Emacs 31.1. Evil remains optional.
