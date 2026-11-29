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
w hello.py 'print("hello")
'
git add -A && git commit -qm "Say hello"
