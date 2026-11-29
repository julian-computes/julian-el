# Design

## Context

- `j-review` (`j-review.el`) runs `completing-read` over Commit/Range/Branch/Resume and then calls one of the `j-review-commit`, `j-review-range`, or `j-review-branch` commands. Each of those calls `j-review--read-repository`, which always asks for a directory, and then `read-string`.
- All interactive opens go through `j-review--command-open`, then `j-review-open`, then `j-review--selection-for`. `j-review-open` is the public keyword API (`:commit`, `:range`, `:branch` plus `:base`). The emacsclient handoff and the j-review skill depend on it.
- A selection records its `kind`, `labels`, `bases`, `tip`, and `commits`. `j-review--same-request-p` compares a new request with an active one using `kind` and `labels`. `j-review--remap-selection` rewrites `tip`, `bases`, and `commits` after an amend. Context providers receive `kind`, `labels`, and `bases`.

## Goals / Non-Goals

**Goals:**
- Make the usual review need one prompt and one `RET`, with no new package dependencies.
- Represent "X through HEAD" correctly when X is a root commit.

**Non-Goals:**
- A new public `j-review-open` keyword for the inclusive selection. It could be added later if agents need it.
- Marking candidates that have j-review notes, multi-select, or choosing an end commit in the picker.
- Changing `j-review-range`, which keeps free-text input.

## Decisions

### A `since` selection kind instead of encoding `X^..HEAD`

`j-review--selection-for` gains a `since` kind with labels `(START TIP)`. Its `bases` are the parents of START, which is empty for a root commit. Its commits are `rev-list --topo-order --reverse TIP --not BASES...`. With no bases this lists the whole history, so root commits need no special case. Entry checks that START is TIP or an ancestor of TIP (`merge-base --is-ancestor`) and fails with `not-an-ancestor` otherwise.

- *Alternative:* translate to the range `X^..HEAD`. This fails for root commits, which are likely in the fallback list of a small repository. It would also show providers a `range` labelled `X^`.
- Using the parents as bases means `j-review--remap-selection` stays correct when the start commit itself is amended. The parents are untouched, and the remapped commit IDs still sit between them and the tip.
- Like `X^..HEAD`, the selection includes commits from side branches merged after X. This matches the Git meaning of "since X" and the spec scenario ("excludes commits reachable from any parent of the start commit").

### An internal open path that carries `since`

Split the body of `j-review-open` into an internal `j-review--open` that accepts a selection request including `:since`. `j-review-open` keeps validating only its documented keywords and delegates. `j-review--command-open` calls `j-review--open`, so blocker handling (dirty checkout, active review) is unchanged for the picker. `j-review--same-request-p` gains a `since` clause that compares `(START TIP)` labels.

- *Alternative:* an undocumented `:since` keyword on `j-review-open`. Rejected because it would leak into the stable API before it is designed for callers.

### Candidate list and base detection in the model

- `j-review--default-base ROOT` returns `j-review-default-base` if set. Otherwise it returns the first of `@{upstream}`, `origin/HEAD`, `main`, and `master` that resolves to a commit, or nil.
- `j-review--recent-commits ROOT` returns a list of `(ID SUBJECT AUTHOR RELATIVE-DATE)` from one `git log` call. It uses `--format` with NUL/unit separators, `-n j-review-recent-commit-limit`, and `HEAD --not BASE` when HEAD is attached, a base exists, and that log is non-empty. Otherwise it uses plain `HEAD`. Detached HEAD is detected with `symbolic-ref -q HEAD`. An unborn HEAD returns nil, and the command then signals `user-error "No commits to review"`.

Keeping this in `j-review-model.el` lets ERT test it against temporary repositories without the minibuffer.

### Completion with metadata, not a framework

The picker uses `completing-read` with a completion table whose metadata sets `display-sort-function` and `cycle-sort-function` to `identity` and adds an `annotation-function` for the date and author. This keeps the Git order and annotations in the default UI and in Vertico, Ivy, or Helm through `completing-read`. Candidate strings are `"<abbrev> <subject>"`, mapped back to IDs through an alist. `REQUIRE-MATCH` is nil, so typed input passes through. Input containing `..` is a range. Any other input is a `since` start revision.

When an active review exists for this checkout, a "Resume active review" candidate is first and is passed as DEFAULT, so an empty `RET` resumes. The candidate is a string unlikely to collide with commit subjects because it carries no hash prefix. A match to it is checked before any revision parsing.

### Repository inference

A new `j-review--current-repository` returns the checkout root for `default-directory` (`rev-parse --show-toplevel`). If that fails, it falls back to `j-review--read-repository`. The picker and the three subcommands use it, so the subcommands stop asking needlessly when called from the prefix menu.

### Prefix argument

`(interactive "P")` on `j-review`. With a prefix argument it runs the existing menu code unchanged. Without one it runs the picker. Doom's `SPC g j` binding keeps working.

## Risks / Trade-offs

- [Providers that pattern-match `:selection-kind` see the new `since` value] → Document it in the README context-request section. Existing providers that ignore unknown kinds keep working.
- [`origin/HEAD` or `main` may be the wrong base in some repositories] → `j-review-default-base` overrides detection, free input covers one-off cases, and the fallback list still shows recent history.
- [A typed input that matches a revision but was meant as a candidate substring] → Exact candidate matches are checked first, and an unresolvable input fails with the existing `invalid-revision` message before anything changes.
- [Large histories] → `-n` caps the `git log` call, so cost is bounded by the limit.

## Migration Plan

This is additive. Users who prefer the old menu get it with `C-u`, and the subcommands remain. Rollback means reverting the commits, because no persistent state changes.
