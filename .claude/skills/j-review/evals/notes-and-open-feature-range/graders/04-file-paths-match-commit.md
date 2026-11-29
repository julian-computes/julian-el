---
type: llm
focus: trace
weight: 1
---

If any note in refs/notes/j-review has `## File: PATH` lines, every PATH names a path that the same commit changed, spelled exactly as `git diff-tree --no-commit-id --name-only -r` reports it. Commits without notes pass.
