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
git config user.name "Sam Rivera"
git config user.email sam@example.test
w() { mkdir -p "$(dirname "$1")"; printf '%s' "$2" > "$1"; }
w discounts.py 'def apply(price, percent):
    if not 0 <= percent <= 100:
        raise ValueError("percent must be between 0 and 100")
    return price * (100 - percent) / 100
'
w test_discounts.py 'from discounts import apply

def test_ten_percent():
    assert apply(100, 10) == 90
'
git add -A && git commit -qm "Add percentage discounts"
git push -q origin main
