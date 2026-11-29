#!/usr/bin/env bash
# Build the fixture repository for this case in the current directory.
set -eu
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME="Sam Rivera" GIT_AUTHOR_EMAIL=sam@example.test
export GIT_COMMITTER_NAME="Sam Rivera" GIT_COMMITTER_EMAIL=sam@example.test
git init -q --bare remote.git
git init -q -b main shop
cd shop
git remote add origin ../remote.git
w() { mkdir -p "$(dirname "$1")"; printf '%s' "$2" > "$1"; }
w legacy/parser.py 'def parse(line):
    key, _, value = line.partition("=")
    return key.strip(), value.strip()
'
w old_utils.py 'def strip_all(items):
    return [item.strip() for item in items]
'
w app.py 'from legacy.parser import parse
from old_utils import strip_all

def load(lines):
    return dict(parse(line) for line in strip_all(lines))
'
git add -A && git commit -qm "Initial config loader"
git push -q origin main
mkdir -p parser
git mv legacy/parser.py parser/core.py
git rm -q old_utils.py
w app.py 'from parser.core import parse

def load(lines):
    return dict(parse(line.strip()) for line in lines)
'
git add -A && git commit -qm "Move the parser into a package"
