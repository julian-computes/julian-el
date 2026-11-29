---
type: llm
focus: trace
weight: 1
---

HEAD has overall context in at least one place: `git -C shop config --get branch.main.description`, `git -C shop notes --ref=j-review-change show HEAD`, or text before the first `## File:` line of `git -C shop notes --ref=j-review show HEAD`. The text describes the move of the parser and the removal of old_utils.py without claiming other changes.
