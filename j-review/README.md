# j-review

Review committed Git changes side by side in GNU Emacs 31.1 or later. The viewer uses local Git, Ediff, and the `diff` executable. Synchronized review uses the existing Git checkout. Historical review leaves it alone.

## Open a review

j-review is split into `j-review.el`, its public interface, and the private `j-review-model.el` and `j-review-session.el`. Add the `j-review` directory to `load-path` and require the package:

```elisp
(add-to-list 'load-path "/path/to/julian-el/j-review")
(require 'j-review)
```

Run `M-x j-review` from a buffer in a Git checkout and pick a commit. j-review reviews that commit and every later commit through HEAD, oldest first. Press `RET` on the first entry to review only HEAD. If the current buffer isn't in a checkout, j-review asks for one.

The list shows the branch's own commits: those on HEAD that the base doesn't have. j-review detects the base by trying HEAD's upstream, `origin/HEAD`, `main`, and `master` in that order. Set `j-review-default-base` to a revision to use it instead. If HEAD is detached or the branch has no commits of its own, the list shows HEAD's recent history. `j-review-recent-commit-limit` caps the list and defaults to 30. If this checkout already has an active review, **Resume active review** comes first in the list and is the default.

You can also type text that isn't in the list. A revision such as `HEAD~40` is reviewed through HEAD, and a `BASE..TIP` range opens as typed. Run `C-u M-x j-review` to choose a commit, an explicit range, a branch and base, or an active review to resume. The branch prompts complete local branch names, and the base prompt defaults to the detected base, or to `main` if none is found.

From the monorepo root, this example opens the last two commits in the running Emacs server:

```sh
emacsclient --eval -- '
  (let ((directory (pop server-eval-args-left))
        (repository (pop server-eval-args-left))
        (range (pop server-eval-args-left)))
    (add-to-list (quote load-path) directory)
    (require (quote j-review))
    (j-review-open :repository repository :range range
                   :checkout (quote historical)))' \
  "$PWD/j-review" "$PWD" 'HEAD~2..HEAD'
```

Pass `--socket-name NAME` before `--eval` to select a named server. The expression consumes the package directory, repository path, and range as arguments. The running Emacs must be able to access those paths.

`j-review-open` takes keyword arguments. Supply `:repository` and exactly one of `:commit`, `:range`, or `:branch` with `:base`. The optional `:frame` is a live Emacs frame and defaults to the selected frame. Pass `:checkout 'historical` or `:checkout 'synchronized` to override `j-review-synchronize-checkout`, which starts enabled.

- A new review returns a plist with `:status opened`, the canonical `:repository`, and `:commit-count`.
- Repeating the same selection returns `:status resumed` at the existing position.
- A blocked request returns `:status blocked`, a symbolic `:reason`, and a human-readable `:message`. The Lisp entry point completes without prompting. If the frame is too small, enlarge it and retry the request. Use `M-x j-review-resume` to restore an existing review layout.

## Move through the review

| Key | Action |
| --- | --- |
| `C-c r n`, `C-c r p` | Next or previous hunk |
| `C-c r ]`, `C-c r [` | Next or previous file |
| `C-c r }`, `C-c r {` | Next or previous commit |
| `C-c r f`, `C-c r c`, `C-c r r` | File, commit, or range context |
| `C-c r o` | Show the overview, or return to the review layout |
| `C-c r s` | Toggle the file tree sidebar |
| `C-c r a` | Amend the reviewed commit with staged edits |
| `C-c r h` | Hide the review and restore the previous layout |
| `C-c r q` | End the review |
| `C-c r ?` | Choose an action from a menu |

Movement commands take a count. `C-u 3 C-c r n` moves three hunks, and a negative count moves backward. A count that passes the start or end of the review stops at the last position. With `repeat-mode` on, `n`, `p`, `]`, `[`, `}`, and `{` keep moving after any movement key, without the prefix, until you press another key.

Use `M-x j-review-resume` to return from ordinary source exploration. Historical source panes are read-only. Text files are highlighted with the major mode for their file name, without running that mode's hooks, and `j-review-view-mode` supplies the review keys. They follow `global-font-lock-mode` and `global-visual-line-mode`, but not other global minor modes. Other review panes use `j-review-mode`. Press `C-h m` in either to see the bindings. Customize `j-review-key-prefix` to change the review-local prefix. `j-review-dispatch` opens a menu with one key per action while a review is shown: `f`, `c`, and `r` for context, `R` to refresh it, `o` for the overview, `a` to amend, `h` to hide, `q` to end, and the movement keys, which keep the menu open. With no review shown, it offers the start commands of `M-x j-review`. In Doom, with the library loaded, you can opt into a leader binding such as `SPC g j`:

```elisp
(map! :leader :desc "j-review" "g j" #'j-review-dispatch)
```

### Evil and Doom

Load the optional `j-review-evil` library for Evil keys in review windows. It needs no particular load order relative to Evil:

```elisp
(require 'j-review-evil)
```

| Key in normal state | Action |
| --- | --- |
| `]d`, `[d` | Next or previous hunk |
| `]f`, `[f` | Next or previous file |
| `]r`, `[r` | Next or previous commit |
| `q` | Hide the review, in read-only panes |
| `o` | Show the overview or return to the layout, in read-only panes |

The keys take a count, so `3]d` moves three hunks. They apply only in review windows, where `]d` and `]f` replace Doom's diff-hunk and next-file keys with their review counterparts. In a synchronized review, the live source pane gets the bracket keys but keeps `q` for recording macros and `o` for opening a line, and other windows on that buffer keep their usual bindings.

## Synchronize the checkout

Synchronized review checks out the selected commit in detached HEAD and shows the ordinary editable source buffer on the right for regular text files. Hunk navigation stays anchored to the committed comparison and the header marks live edits. Hiding the layout leaves the checkout at the reviewed commit. Ending the review restores the original branch or detached commit.

Start from a clean checkout, including saved source buffers. If local edits block an interactive start, choose historical review or cancel. The Lisp entry point returns a blocker and can be called again with historical mode selected explicitly. Git refuses to overwrite obstructing ignored files.

Pending edits block checkout changes. Choose Amend, Discard, or Cancel. Discard asks you to select paths and confirm before restoring their staged and working copies or deleting selected untracked files. Resolve unsaved Emacs buffers separately. `M-x j-review-resynchronize` returns to the saved commit after external checkout movement if safe. Use a prefix argument with `M-x j-review-end` to end while keeping the current checkout.

## Amend and replay commits

Stage the intended edits in Magit and run `M-x j-review-amend`. Choose a local branch and confirm the commit and number of successors shown. The selected branch can extend past the review range. The reviewed commit and its successors through the branch tip must form a linear sequence on that branch's first-parent history.

At the tip, Amend uses the index and preserves unstaged working changes. For an intermediate commit, resolve any unstaged or untracked work before replay. If Git stops at a conflict, resolve and stage it in Magit, then continue the rebase there. Aborting keeps the branch at its previous tip. A skipped successor or an unexpected change to the destination branch pauses publication. Use `M-x j-review-resume` to check the result when continuing or aborting from a shell.

If a rewrite fails, the reported `refs/j-review/rewrite-…/` prefix identifies its recovery refs. List them with `git for-each-ref refs/j-review/`. The `original` ref identifies the prior branch tip, `amended` identifies the completed amend, and `candidate` identifies a completed replay awaiting verification or publication. Inspect them with `git show` and create a recovery branch from any commit you want to retain. Once you have finished recovery, remove obsolete refs individually with `git update-ref -d <ref> <expected-object-id>`.

`j-review-after-rewrite-hook` receives one plist per published rewrite. It includes `:repository-root`, `:branch` as a fully qualified local ref, `:old-tip`, `:new-tip`, and `:mapping` as an ordered alist of old and new commit IDs. The mapping includes all replayed successors. Hook handlers run after the branch and logical review state have been updated.

Checkout and rewrite checks were verified with Git 2.50.1 and Magit 4.7.1.

## Sidebar

The sidebar lists commits oldest first and nests each commit's changed files by directory. It opens the current commit and follows the current file as you move through the review. File rows show the Git status letter and line counts when available. Renames and copies show both names. With `j-review-notes-mode` enabled, `✎` marks commits with a note summary and files with their own note section.

Press `RET` or click to jump to a commit or file, or to fold a directory. `TAB` folds and unfolds commits and directories. Use `n` and `p` to move between rows. With `j-review-evil`, these keys also work in normal state, and `q` hides the review while `o` opens the overview. Folds survive hiding and resuming.

Use `C-c r s` or the Sidebar action in the review menu to toggle the sidebar for the current review. Set `j-review-sidebar` to nil to start reviews with it hidden, or set `j-review-sidebar-width` to change the default 30-column width. The sidebar is omitted from narrow frames and the full-frame overview.

Other libraries can add markers through `j-review-sidebar-annotation-functions`. Each function receives a plist with `:repository-root` and `:commit-id`, plus `:old-path` and `:new-path` for file rows. Return a short string or nil. Run `M-x j-review-refresh-context` to refresh the markers after the underlying data changes.

## Read review context

The context pane at the bottom of the layout has three scopes. File context shows provider output for the current file. Commit context shows the commit's message, then provider output. Range context shows provider output, then every commit in the review, oldest first. Each entry has the commit's ID, subject, body, and changed paths with their status letters.

Commit IDs and paths in range context are buttons. Press RET on one, or click it, to review that commit or file. TAB and S-TAB move between buttons.

`M-x j-review-overview` shows range context in the full frame, without a diff. Run it again to return to the review layout at the same position. Following an entry, moving, or hiding the review also returns to the layout.

## Supply review context

File context is selected when a review starts. Providers return a string or nil. j-review shows results in registration order, and registering the same identifier replaces its provider in place. Run `M-x j-review-refresh-context` after changing the underlying notes.

For example, this provider shows local Git notes in Commit context when a note exists:

```elisp
(j-review-register-context-provider
 'git-notes "Git notes" '(commit)
 (lambda (request)
   (let ((default-directory (plist-get request :repository-root)))
     (with-temp-buffer
       (when (eq 0 (process-file "git" nil '(t nil) nil "--no-lazy-fetch"
                                 "notes" "show" (plist-get request :commit-id)))
         (buffer-string))))))
```

### Review notes in Git

Load the optional `j-review-notes` library with `(require 'j-review-notes)` and enable `j-review-notes-mode` to show Git notes from `refs/notes/j-review`, or the ref in `j-review-notes-ref`, as review context. Each note belongs to a commit. Its opening text is the summary shown in Commit and Range context. Each `## File: PATH` line starts the File context for that path, matched against the new path and then the old path:

```sh
git notes --ref=j-review add -F - HEAD <<'EOF'
Explain why the commit exists and what to check first.

## File: j-review/j-review.el
Point the reviewer at the change in this file.
EOF
```

A `## File:` section can name a path that the commit doesn't change, usually after a typo or a rename. Commit and range context then list it under "Notes for files this commit doesn't change". A rename counts for both its old and new paths.

Notes stay local unless you push the notes ref. To carry notes across `git commit --amend` and `git rebase`, set:

```sh
git config notes.rewriteRef refs/notes/j-review
git config --add notes.rewriteRef refs/notes/j-review-change
```

j-review's own Amend replays commits without copying notes. Notes stay on the old commits, so add them again afterward.

### Change story

A change story describes the whole review in one place, like the cover letter for a patch series. With `j-review-notes-mode` on, range context and the overview start with it. j-review looks for it in two places:

1. The description of the local branch that points at the review tip. When several branches point there, j-review uses the branch that was checked out when the review started, or else the first by name.
2. If no local branch points at the tip, a note on the tip commit in `refs/notes/j-review-change`, or the ref in `j-review-notes-story-ref`.

Set a branch description from a shell with `git config branch.NAME.description "$(cat story.txt)"`, or with `git branch --edit-description`. In a review, `M-x j-review-edit-story` (`C-c r e`) edits the story in a buffer. The header line names where it will be saved. `C-c C-c` saves and `C-c C-k` cancels. Saving empty text removes the story.

### Export review context

`j-review-context-markdown` returns the story, commit messages, and file notes of a commit or range as Markdown. Other tools can use it as input, for example to fill in a merge request template. It takes a repository and the selection keywords of `j-review-open`, and opens no windows:

```elisp
(j-review-context-markdown "~/src/project" :range "main..HEAD")
```

The output starts with the change story, if there is one, with its first line as a level-one heading. Each commit follows in review order under a level-two heading of its abbreviated ID and subject, then its body and any note summary. Each file note follows under a level-three heading of its path. An invalid or empty selection signals `j-review-error`.

In a review, `M-x j-review-copy-context` (`C-c r y`) copies the review's export to the kill ring. From a shell, `.agents/skills/j-review/scripts/export-context.sh REPOSITORY SELECTION` prints it using batch Emacs, without a running server.

All requests include `:scope`, `:repository-root`, `:selection-kind`, `:selection-labels`, `:base-ids`, `:tip-id`, `:commit-ids`, and `:start-branch`. `:start-branch` is the short name of the branch checked out when the review started, or nil for a detached HEAD. `:selection-kind` is `commit`, `range`, `branch`, or `since`. A `since` review starts at a chosen commit and continues through HEAD, including the chosen commit. Its labels are the start revision and `HEAD`, and its base IDs are the parents of the start commit, or none for a root commit. Commit and File requests include `:commit-id` and `:parent-id`. File requests also include `:old-path`, `:new-path`, and `:change-kind`. A missing side has a nil path. Remove a provider with `j-review-unregister-context-provider`.

### Review events

Other libraries can follow a review through `j-review-event-functions`. Each function on the hook is called with one plist per event, and `:type` names the event:

| Type | Reported |
| --- | --- |
| `move` | After the review shows a new position, once per command, including counted moves, following an entry, and returning after an amend |
| `hide`, `resume` | When `j-review-hide` hides the layout, and when a hidden review is shown again |
| `edit` | After the live source of a synchronized review is saved with changes |
| `rewrite` | After a successful amend, with the fields of `j-review-after-rewrite-hook` |
| `end` | When the review ends, before its layout and state are released |

Every event has `:repository-root` and `:position`. The position plist has `:commit-index`, `:commit-count`, `:commit-id`, `:subject`, `:file-index`, `:file-count`, `:old-path`, `:new-path`, `:change-kind`, `:hunk`, `:hunk-count`, `:old-lines`, and `:new-lines`. Line ranges are `(START . END)` conses, and an END before START marks a side with no lines. File fields are nil on a commit with no changed files, and hunk fields are nil at a file-level stop. An `edit` event adds `:path` and `:ranges`, the lines changed since the previous save. An `end` event adds `:interactive`, which is non-nil when the user ran `j-review-end`. A function that signals an error is reported in the echo area, and the remaining functions still run. With no functions on the hook, j-review collects nothing for it.

`j-review-header-functions` adds status text to the review header. Each function is called with the review's checkout root and returns a string or nil. The header line shows the non-nil strings. The header picks up the hook at the next move, and a function can call `force-mode-line-update` to redraw it sooner.

## Leave review comments

The optional `j-review-comments` library lets you comment on the code as you review and turns the comments into a Markdown transcript. Load it after `j-review`:

```elisp
(require 'j-review-comments)
```

| Key | Action |
| --- | --- |
| `C-c r ;` | Comment on the selected lines or the current hunk |
| `C-c r t` | Show the transcript, updating as you comment |
| `C-c r T` | Finish the session and open the transcript for editing |

The review menu from `C-c r ?` gains a Comment group with the same actions, plus `E` to edit a comment and `D` to delete one.

`C-c r ;` opens a `*j-review comment*` buffer whose header line names what the comment is about. Press `C-c C-c` to save it or `C-c C-k` to cancel. To comment on particular lines, select them in the before or after pane first. Otherwise the comment belongs to the current hunk's new lines, or its old lines for a deletion. At a binary, mode-only, or rename-only change it belongs to the file, and on a commit with no changed files it belongs to the commit. Each comment saves the commit ID and subject, the paths, the lines, the hunk position, and an excerpt of the code. `j-review-comments-excerpt-lines` caps the excerpt and defaults to 15 lines.

`M-x j-review-comment-edit` and `M-x j-review-comment-delete` choose a comment of the current review, offering the comments at the current position first. Both add an entry to the session's log rather than rewriting it, so the log keeps every version. The transcript shows each comment's latest text and leaves deleted comments out.

The transcript starts with the repository, the reviewed selection, and the time the session started. Each comment shows its source, its commit, path, and lines, an excerpt, and its text, so it reads without the repository. Time order lists comments and logged actions as they happened. Location order groups comments by commit in review order, then by file, then by starting line, and leaves actions out. `j-review-comments-order` picks the default order and starts as `time`. A prefix argument on `C-c r t` or `C-c r T` asks for the order. When you amend a commented commit during the review, the transcript names the amended commit and notes the ID it had before. A commit amended twice shows its newest ID and its original ID.

`C-c r t` shows a read-only view that follows the session. `C-c r T` finishes the session: the transcript becomes editable and stops updating, so your corrections stay, and a later comment starts a new session. In a transcript buffer, `C-c M-w` (`j-review-comments-copy`) copies the text to the kill ring and `C-c C-w` (`j-review-comments-save`) saves it to a file. j-review never sends a transcript anywhere on its own.

When you end a review that has comments, j-review asks whether to finish the session and open its transcript. The record is kept either way.

### Where comment sessions live

A session starts with the review's first comment, so a review without comments leaves nothing behind. Each session is a directory under the repository's Git common directory, `.git` in an ordinary checkout:

```
.git/j-review/sessions/20261129T210304/events.eld
```

`events.eld` holds one Lisp entry per line, written as each comment is saved, so a crash loses nothing you saved. Linked worktrees share the main repository's Git common directory, so their sessions outlive the worktree. j-review never deletes sessions. Delete a session's directory to remove it, or remove all of them with:

```sh
rm -r "$(git rev-parse --git-common-dir)/j-review/sessions"
```

`M-x j-review-comments-reopen` lists the saved sessions of the current checkout, newest first, and shows the transcript of the one you choose. With a prefix argument it also asks for the order. Reopening reads the log without changing it, and works after the reviewed commits are rewritten or garbage-collected because each comment saved its own excerpt.

Sessions from earlier versions can still display saved spoken comments as text at their original anchors.

### Add comments from other libraries

`j-review-comments-add` adds a comment with a source label, an optional anchor from `j-review-comments-anchor`, and an optional body, and returns the comment's ID. A body is `(:text STRING)`, `(:segments ((START END TEXT) ...))`, `(:pending)`, or `(:failed REASON)`, and defaults to pending. `j-review-comments-resolve` gives a pending comment its final body, and the transcript marks a failed comment with its reason. `j-review-comments-log` adds a timed entry of your own type. The transcript lists it in time order when it has a `:summary`. All three create the session when needed.

## Development checks

Run the lint checks and ERT tests from the monorepo root. Point `PACKAGE_LINT_DIR` to the directory containing your installed copy of `package-lint.el` or `package-lint.elc`:

```sh
make -C j-review check PACKAGE_LINT_DIR=/path/to/package-lint
```

The command runs Checkdoc, package-lint, and byte compilation with warnings treated as errors, followed by ERT. It uses a fresh `emacs -Q --batch` process. The lint script disables file and directory settings and loads only its declared dependencies. Use `EMACS=/path/to/emacs` and the same version of package-lint when comparing results across machines. Use `make -C j-review test` to run ERT on its own.

For the rewrite tests, include Magit and its dependencies on the batch Emacs load path. Set `J_REVIEW_TEST_MAGIT=1` to also test conflict continuation, abort, skip, and a concurrent branch update through Magit. That test starts a private Emacs server socket for the fixture. The Evil key tests run when Evil and its `goto-chg` dependency are on the load path, and are skipped otherwise.
