# Design

## Context

Context lives in one buffer in the bottom window of the review layout. `j-review--show-context` renders it from provider results. Providers return plain text, and j-review strips text properties from it. The model keeps each commit's ID, parent, subject, and files, but not its body. Movement goes through `j-review--move`. That function handles checkout transitions, pending edits, and the final `j-review--show`.

`j-review-notes-mode` is the only built-in provider. It reads `refs/notes/j-review`. The Evil keys live in `j-review-evil.el` and bind keys in `j-review-mode-map` and the source map.

## Goals / Non-Goals

**Goals:**

- Make the commit message the main context. Kernel-style messages carry the story for each commit.
- Keep one rendering path for range context, whether it's shown in the bottom pane or full frame.
- Produce one Markdown format from one implementation, for Emacs and for agents.

**Non-Goals:**

- Creating merge requests, or anything specific to a hosting provider.
- Copying change-story notes or file notes when j-review amends and replays commits.
- Showing the first line of each file note in range context.

## Decisions

### Core renders commit messages, providers add to them

The viewer reads commit messages itself and renders them before provider output. Messages are Git data that j-review already reads. They aren't a context storage format, so the spec's zero-provider rule still holds. A built-in provider was the alternative. It can't make entries followable, because provider text loses its properties.

The body comes from the `git show` call that already reads each commit's parents and subject. It is cached with the rest of the commit's details, so it costs no extra Git command. A rewrite gives commits new IDs, so stale entries are never looked up again.

### Range context layout

```text
  Range context

Review notes
<change story>

Commits

1a2b3c4d5e  j-review: enable line wrapping in historical buffers
  <body, indented two spaces>
  M j-review/j-review-session.el
  M j-review/README.md
```

Provider sections come first, so the story is at the top. The commit list follows. Commit IDs and paths are buttons. TAB and S-TAB move between buttons in the context buffer. The buffer gets a local keymap whose parent is `j-review-mode-map`.

### Jumping to an entry

Split the transition part of `j-review--move` into `j-review--go (entry position)`. It checks the checkout, offers Amend, Discard, or Cancel for pending edits when the commit changes, switches the checkout, and shows the position. `j-review--move` computes a destination and calls it. Buttons call it with the commit's first reviewable position or the file's first position. This keeps one path for pending edits and rewrites.

### The overview is a view flag

The view gets an `overview` flag. `j-review-overview` toggles it and calls `j-review--show`. When the flag is set, `j-review--show` builds the layout as usual. Then it renders range context into a new overview buffer and shows that buffer alone in the frame. The session's context scope doesn't change. So turning the overview off shows the earlier scope again. `j-review--go` and hide clear the flag. The layout's windows no longer show their buffers, so the next `j-review--show` rebuilds the layout with the existing code.

The overview needs its own buffer. When a file has hunks, the context pane is Ediff's control buffer. Rendering the overview there would put range context into the control buffer and hide the compared windows behind it. The overview buffer joins the view's owned buffers, so hide and end kill it.

`j-review-evil.el` binds `o` in `j-review-mode-map` for normal and motion state, like `q`. Live source panes don't get it, because `o` opens a line there.

### Story lookup

The notes provider finds the story in its range scope:

1. List local branches at the tip with `git for-each-ref --points-at <tip> refs/heads/`.
2. Prefer the branch that was checked out when the review started. The selection records it at resolve time as `:start-branch` in context requests. That field is a new public request key, and the README documents it. Otherwise take the first branch in ref-name order.
3. Read `branch.<name>.description` with `git config --get`.
4. With no branch at the tip, read the note on the tip from `j-review-notes-story-ref`, which defaults to `refs/notes/j-review-change`.

A separate ref keeps a story apart from the tip commit's file notes. Using the branch description first means the story survives amends and rebases.

### Editing a story

`j-review-edit-story` decides the target when it opens. The target is the source the story came from. With no story, it is the preferred branch if one exists, and the fallback note otherwise. The command opens `*j-review story*` in `j-review-story-mode`, derived from `text-mode`. `C-c C-c` saves, and `C-c C-k` cancels. Saving trims trailing whitespace. It writes with `git config branch.<name>.description <text>`, or with `git notes --ref=<ref> add -f -F <temp file>`. Empty text runs `git config --unset` or `git notes remove`. After saving, the command increments the context generation and refreshes the visible review.

### Note check

For each commit whose note has file sections, the provider lists the commit's changed paths. It uses `git diff-tree -r -M --root --no-commit-id --name-status`, comparing against the first parent for merges. Old and new paths both count. Sections naming other paths appear under "Notes for files this commit doesn't change". Commits without file sections cost nothing.

### Markdown export

`j-review-context-markdown (repository &rest selection)` lives in `j-review-notes.el`. It takes the same selection keywords as `j-review-open`. It resolves the selection with the model and opens no windows. The output is the story, then each commit and its file notes, as in the spec. A legacy note summary follows the commit body. `j-review-copy-context` exports the visible review's selection to the kill ring.

`.claude/skills/j-review/scripts/export-context.sh [-l LIBRARY] REPOSITORY SELECTION` runs `emacs -Q --batch`, loads j-review from the directory of LIBRARY, and prints the result. LIBRARY defaults to the `j-review` directory of the checkout that contains the script. One Elisp implementation serves both paths. A shell version would duplicate the format.

### Keys and menu

The core map binds `o` to `j-review-overview`. `j-review-notes.el` binds `e` to `j-review-edit-story` and `y` to `j-review-copy-context` in `j-review-command-map` when it loads. The dispatch menu shows these entries only when their commands are defined.

### Skill

`SKILL.md` gets a writing section with the agreed rules:

- Subjects take the form `<package>: <imperative behavior>`.
- Bodies give the symptom, then the cause one step per sentence, then the fix.
- One clause per sentence, by default.
- Every constraint gets its reason, and vague categories get concrete examples.
- No headings, no "I", and no questions to the reviewer.

The four rewritten texts from the design discussion become its examples. Notes become file sections only, used rarely. The story goes in the branch description. The evals change to match. The grader that requires a summary before file sections becomes one that checks the commit message instead.

## Risks / Trade-offs

- [j-review's own amend and replay leave notes on the old commit IDs] → The branch description, the main story source, is unaffected. The README tells users to add both notes refs to `notes.rewriteRef`. That setting covers Git's own amend and rebase.
- [Long ranges render slowly in range context] → Bodies come from one Git call. The note check runs only for commits with file sections.
- [Branch descriptions are local Git config and aren't pushed] → That's intended. The export carries the story to other tools.
- [Several branches at the tip choose the wrong story] → The start branch wins. `j-review-edit-story` shows which source it edits in its header line.

## Migration Plan

Existing notes keep working. Their summaries still appear after the commit body. No data needs converting. Rolling back removes the new commands and leaves every branch description and note in place.
