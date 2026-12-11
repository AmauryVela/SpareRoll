#!/bin/bash
# Lint: Swift (swift format, shipped with Xcode) + Python syntax + Spanish string catalogs. Exit 1 on any finding.
# The layout rules (line breaks, indent, line length, spacing, trailing commas) flag ~800 lines of the compact house style,
# so they are skipped unless you pass --strict.
cd "$(dirname "$0")/.." || exit 1
layout='\[(AddLines|RemoveLine|Indentation|LineLength|Spacing|TrailingComma)\]'
out=$(swift format lint --recursive Sources Tests 2>&1)
[ "$1" = "--strict" ] || out=$(grep -vE "$layout" <<<"$out")
[ -n "$out" ] && { echo "$out"; fail=1; }
python3 -m py_compile scripts/*.py tools/*.py || fail=1
scripts/check-strings.sh || fail=1
find scripts tools -name __pycache__ -prune -exec rm -rf {} +
[ -z "$fail" ] && echo "lint OK"
exit ${fail:-0}
