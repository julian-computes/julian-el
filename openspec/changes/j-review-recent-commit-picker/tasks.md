# Tasks

## 1. `since` selection kind

- [x] 1.1 Add the `since` kind to `j-review--selection-for` in `j-review-model.el`. Use labels `(START TIP)`, use the parents of START as bases (empty for a root commit), and fail with `not-an-ancestor` when START is neither TIP nor an ancestor of it. Verify with new ERT cases in `j-review-test.el` (via `j-review-test--with-repo`): a mid-history start, start equal to HEAD (one commit), a root start (whole history), and a non-ancestor (blocked).
- [x] 1.2 Extend `j-review--same-request-p` for `since`, and check that `j-review--remap-selection` keeps a `since` review valid after amending its start commit. Verify with ERT: re-requesting the same `since` resumes, a different request is `active-review`, and an amend of the start commit reanchors.
- [x] 1.3 Split `j-review-open` into an internal `j-review--open` that accepts `:since`. Make `j-review--command-open` call it, and leave `j-review-open` accepting only its documented keywords. Verify that the existing open and blocker tests pass and that a new test shows `j-review-open` rejects `:since`.
- [x] 1.4 Document the `since` value of `:selection-kind` in the context-request paragraph of `j-review/README.md`.

## 2. Base detection and candidate list

- [x] 2.1 Add the `j-review-default-base` (nil) and `j-review-recent-commit-limit` (30) defcustoms in `j-review.el`. Verify that `make -C j-review check` passes Checkdoc and package-lint.
- [x] 2.2 Implement `j-review--default-base` in `j-review-model.el` (configured value, then `@{upstream}`, `origin/HEAD`, `main`, `master`). Verify with ERT: a configured base wins, an upstream wins over `main`, `master` alone is found, and none gives nil.
- [x] 2.3 Implement `j-review--recent-commits` with one bounded `git log` call returning ID, subject, author, and relative date. It lists commits not on the base when HEAD is attached and has its own commits, and HEAD's history otherwise. Verify with ERT: a feature branch lists only its commits newest first, `main` with no own commits falls back, detached HEAD falls back, the limit caps both lists, and an unborn HEAD returns nil.

## 3. Picker command

- [x] 3.1 Add `j-review--current-repository` (checkout root of `default-directory`, else `j-review--read-repository`) and use it in the picker and in `j-review-commit`, `j-review-range`, and `j-review-branch`. Verify with ERT that no directory prompt occurs inside a repository and that one occurs outside, by stubbing `read-directory-name`.
- [x] 3.2 Implement the recent-commit completion table: `"<abbrev> <subject>"` candidates, an annotation with date and author, identity sort functions, and `REQUIRE-MATCH` nil. Verify with ERT that the table's metadata returns the identity sort and an annotation, and that `all-completions` keeps Git order.
- [x] 3.3 Make `j-review` take `(interactive "P")`. Without a prefix it runs the picker: a candidate opens `since` from that commit to HEAD, `A..B` opens a range, other input opens `since`, the "Resume active review" candidate comes first and is the default when the checkout has an active review, and no commits gives `user-error "No commits to review"`. With a prefix it runs the existing menu. Verify with ERT by stubbing `completing-read` for each dispatch path, including the resume default and the prefix menu.
- [x] 3.4 Give `j-review-commit` the same completion table, and give `j-review-branch` local-branch completion with its base defaulting to `j-review--default-base` (or `main` when that is nil). Verify with ERT by stubbing `completing-read` and checking the passed default.
- [x] 3.5 Update the `M-x j-review` usage section of `j-review/README.md` for the picker, free input, `C-u` menu, and the two new options. Verify that the documented defaults match the defcustoms.

## 4. Integration

- [x] 4.1 Run `make -C j-review check PACKAGE_LINT_DIR=...` and verify that Checkdoc, package-lint, byte compilation, and ERT all pass with no warnings.
- [ ] 4.2 In a running Emacs on a feature branch of this repository, run `M-x j-review` and accept the default. Verify that HEAD opens with no other prompt, and that choosing an older commit opens the expected commit count. Skipped at the user's request on 2026-11-29; not run.

## Workflow follow-up

- Archive the change after review, which merges the delta into `openspec/specs/j-review/spec.md`.
