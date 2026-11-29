# Tasks

## 1. Show commit messages as context

- [x] 1.1 Read commit bodies in one `git log --no-walk=unsorted` call and cache them by ID in the session. Render the commit's subject and body above provider output in commit context. Verify with ERT in a temporary repository: commit context shows a multi-paragraph body, a subject-only commit shows no empty body, and output with one provider puts the message first. Run the existing context tests unchanged.
- [x] 1.2 Render the commit list after provider output in range context: ID, subject, indented body, and status-letter paths, in review order. Verify with ERT with zero providers, with a provider, and with a root commit and a rename. Update the README's context section.

## 2. Follow entries and show the overview

- [x] 2.1 Split the checkout transition out of `j-review--move` into `j-review--go`. Make commit IDs and paths in range context buttons that call it, and bind TAB and S-TAB in the context buffer. Verify with ERT that following a commit lands on its first reviewable position, following a path lands on that file, and a synchronized follow across commits changes HEAD once. Run the existing movement and counted-movement tests unchanged.
- [x] 2.2 Add the view's overview flag and `j-review-overview`, bound to `o` under the review prefix and shown in the dispatch menu. Verify with ERT that toggling twice restores the layout with the earlier scope and position, and that following an entry, a movement command, and hide then resume each return the layout. Document the command in the README key table.
- [x] 2.3 Bind `o` to `j-review-overview` in read-only review panes in `j-review-evil.el`. Verify with the Evil-gated ERT cases that `o` toggles from a historical pane and doesn't change the live source pane. Update the file's commentary and the README's Evil key list.

## 3. Read and edit the change story

- [x] 3.1 Record the branch checked out at resolve time and pass it as `:start-branch` in context requests. Add `j-review-notes-story-ref`, and look up the story in the notes provider's range scope as the design describes. Verify with ERT: a branch description at the tip, two branches with the start branch preferred, two branches with neither checked out, the fallback note, and no story. Document the story sources and `:start-branch` in the README.
- [x] 3.2 Add `j-review-edit-story`, `j-review-story-mode`, and the `e` binding. Verify with ERT that saving writes a branch description or a fallback note, that empty text removes either one, that canceling changes nothing, and that an open review shows the new story without a manual refresh. Document the command in the README.

## 4. Check file notes

- [x] 4.1 List file sections that name paths a commit doesn't change, in commit and range context. Verify with ERT: a stray path is listed, a renamed file's old and new paths both count, a root commit works, and a note without file sections runs no extra Git command. Document the check in the README.

## 5. Export review context

- [x] 5.1 Add `j-review-context-markdown` and `j-review-copy-context` with the `y` binding. Verify with ERT: the exact Markdown for a two-commit range with a story and one file note, a range without a story, a legacy note summary, an invalid revision, and the kill ring after copying. Document the format in the README.
- [x] 5.2 Add `.claude/skills/j-review/scripts/export-context.sh`. Verify by running it against a temporary repository with no Emacs server running and comparing its output with the ERT expectation. Also run it with `-l` pointing at this checkout's `j-review/j-review.el`.

## 6. Update the j-review skill

- [x] 6.1 Rewrite the notes and messages sections of `SKILL.md` as the design describes. Use the four agreed texts as examples. Document the story in the branch description, the export script, and the `notes.rewriteRef` setting for both refs. Verify that every command in the skill runs as written against a temporary repository.
- [ ] 6.2 Update the evals. Replace the summary graders with graders for the commit-message rules. Allow commits without notes. Add a case where the agent writes a branch story for a two-commit range and exports it. Verify by running each eval once and recording the results in this task. Not done: the evals were written but not run, because the worktree session could not run the eval command. The change was archived with the user's approval.

## 7. Integration

- [x] 7.1 Run `make -C j-review check PACKAGE_LINT_DIR=…` and the Magit- and Evil-enabled tests. Then hand the branch off with the updated skill: commit messages in the new style, a branch story, and the open-review script. Review the overview in the user's Emacs as the final check of the writing rules.

## Workflow follow-up

- After the user approves in j-review, archive the change in a final commit on the branch and verify `openspec/specs/j-review/spec.md`.
- Fast-forward `main` to the branch, rebasing first if `main` moved. Push `main` to `origin` without the notes refs. Remove the worktree and the local branch.
