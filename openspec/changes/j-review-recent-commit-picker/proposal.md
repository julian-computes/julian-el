# Proposal

## Why

Starting a review in Emacs takes too many steps for the usual case of "look at what I just committed here." `M-x j-review` asks for a review kind, then a checkout directory, then a revision typed with no completion, so you have to know the revision name before you start. The picker makes the usual case one prompt and one choice. Ranges, branches, and arbitrary revisions are still available.

## What Changes

- Plain `M-x j-review` opens a picker of recent commits in the current buffer's repository instead of the Commit/Range/Branch/Resume menu. It asks for a checkout only when the current buffer is not inside one.
- The picker lists the commits on HEAD that the base does not have, newest first. The base is detected automatically. If the branch has no commits of its own, or HEAD is detached, the picker lists HEAD's most recent commits. A limit caps both lists.
- Each candidate shows its abbreviated hash and subject, with the relative date and author as an annotation. Candidates keep Git's order.
- Choosing commit X reviews X and every later commit through HEAD, oldest first. Choosing HEAD reviews that single commit. A root commit can be chosen.
- The picker accepts free input. A single revision reviews from that revision through HEAD. `BASE..TIP` opens that explicit range.
- When the checkout already has an active review, "Resume active review" is the first candidate and the default.
- `C-u M-x j-review` shows the existing Commit/Range/Branch/Resume menu.
- `j-review-commit` completes from the same recent-commit list. `j-review-branch` completes local branch names, and its base prompt defaults to the detected base instead of the hardcoded `main`.
- New user options: `j-review-recent-commit-limit` (default 30) and `j-review-default-base` (default nil, which means automatic detection: `@{upstream}`, then `origin/HEAD`, then `main`, then `master`).
- Context providers can receive a new `:selection-kind` value, `since`, for reviews that include their start commit. `j-review-open` keeps its public keywords unchanged.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `j-review`: "Review committed revisions" gains a selection that includes its start commit and runs through HEAD. A new requirement covers the interactive recent-commit picker, its candidate list, base detection, free input, resume default, and the prefix-argument menu.

## Impact

- `j-review/j-review.el`: the `j-review` command, the `j-review-commit` and `j-review-branch` interactive specs, the new user options, and an internal open path that can carry the new selection.
- `j-review/j-review-model.el`: the `since` selection kind in `j-review--selection-for`, base detection, and listing candidate commits.
- `j-review/j-review-session.el`: `j-review--same-request-p` for the new kind, and repository inference in place of always prompting.
- `j-review/test/j-review-test.el`: ERT coverage for candidates, base detection, the new selection, and picker dispatch.
- `j-review/README.md`: usage of `M-x j-review`, the new options, and the new `:selection-kind` value.
- There are no new package dependencies. Completion uses `completing-read` metadata only, so it works with the default completion UI, Vertico, and similar frameworks.
