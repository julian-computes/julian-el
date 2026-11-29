---
tags: [j-review]
max_turns: 40
timeout_seconds: 900
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

/j-review Just committed a refactor at HEAD in ./shop: legacy/parser.py moved to parser/core.py, old_utils.py is gone, and app.py imports the new module. Add review context for j-review via git notes (overall summary + a note per file worth commenting on) and pop HEAD open in my running Emacs. My j-review checkout is ~/projects/julian-el/j-review.
