---
tags: [j-review]
max_turns: 40
timeout_seconds: 900
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

/j-review in ./shop, apply() raises when the percent is out of range. I'd rather it clamp the percent to 0-100. make that change and add a test, as two commits on a new branch `clamp`. write the j-review change story for it too, then give me the markdown for the merge request. don't open a review and don't push. j-review is at ~/projects/julian-el/j-review/j-review.el
