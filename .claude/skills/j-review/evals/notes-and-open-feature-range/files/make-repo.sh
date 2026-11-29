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
w tax.py 'RATE = 0.08

def total(price):
    return round(price * (1 + RATE), 2)
'
w README.md '# Shop
'
git add -A && git commit -qm "Add tax calculation"
git push -q origin main
git switch -q -c discounts
w discounts.py 'def apply(price, percent):
    if not 0 <= percent <= 100:
        raise ValueError("percent must be between 0 and 100")
    return price * (100 - percent) / 100
'
w tax.py 'from discounts import apply

RATE = 0.08

def total(price, discount=0):
    return round(apply(price, discount) * (1 + RATE), 2)
'
git add -A && git commit -qm "Apply discounts before tax"
w test_tax.py 'from tax import total

def test_discount_before_tax():
    assert total(100, 10) == 97.2
'
w README.md '# Shop

`total(price, discount)` applies a percentage discount, then tax.
'
git add -A && git commit -qm "Test and document discounts"
