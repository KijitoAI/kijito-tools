#!/usr/bin/env bash
# Does the snippet tell the agent WHEN to measure its context, and does the README say what a pane that
# never measured looks like?
#
# WHY THIS EXISTS. self-clear.sh never measures context: the recycle starts only when the agent runs
# myctx.sh and sees the target. The snippet said to act "when your measured context is at about 60%" but
# gave no schedule, the heartbeat only nudges after 20 idle minutes, and a busy pane could run into
# auto-compact without ever measuring (eval 2026-12-16, stall 2). The README's troubleshooting did not
# name that cause.
#
# What must hold:
#   - the snippet's context section has ONE short rule: measure at each natural boundary (after finishing
#     a step, before a long one, after any large tool output), never estimate;
#   - the snippet stays short (a byte and line budget: it is pasted into every user's CLAUDE.md);
#   - the README's troubleshooting "It never clears" names "the agent never measured" and the boundaries.
#
#   bash tests/measure_schedule_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SNIP="$REPO/providers/claude/CLAUDE.md.snippet"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }

# The context self-check section of the snippet (to the next "## ").
CTX=$(awk '/^## Context self-check/ { on = 1; next } on && /^## / { exit } on { print }' "$SNIP" | tr '\n' ' ')
[ -n "$CTX" ] && grn "fixture: the snippet's context self-check section was found" || red "fixture: no context self-check section"
miss=""
for pat in 'When to measure' 'natural boundary' 'after you finish a step' 'before you start a +long one' \
           'after any large tool output' 'never estimate' 'myctx\.sh'; do
  grep -Eqi -- "$pat" <<<"$CTX" || miss="$miss [$pat]"
done
[ -z "$miss" ] && grn "the snippet says when to measure: each natural boundary (finish a step, before a long one, after large output), never estimate" \
  || red "the snippet's measuring rule is missing:$miss"
bytes=$(wc -c < "$SNIP" | tr -d ' '); lines=$(wc -l < "$SNIP" | tr -d ' ')
[ "$bytes" -le 3400 ] && [ "$lines" -le 42 ] && grn "the snippet stays short ($bytes bytes <= 3400, $lines lines <= 42)" \
  || red "the snippet grew past its budget: $bytes bytes, $lines lines"

TS=$(awk '/^## Troubleshooting/ { on = 1; next } on && /^## / { exit } on { print }' "$REPO/README.md" | tr '\n' ' ')
[ -n "$TS" ] && grn "the README has a troubleshooting section for the loop" || red "the README has no troubleshooting section"
NC=$(sed -n 's/.*\*\*It never clears\.\*\*\(.*\)/\1/p' <<<"$TS" | sed 's/ - \*\*.*//')
miss=""
for pat in 'never measured' 'myctx\.sh' 'after it finishes a step' 'before it +starts a long one' 'after any large tool output' 'snippet'; do
  grep -Eqi -- "$pat" <<<"$NC" || miss="$miss [$pat]"
done
[ -n "$NC" ] && [ -z "$miss" ] && grn "\"It never clears\" names the agent that never measured, and when it should have" \
  || red "\"It never clears\" entry: ${NC:-<absent>} missing:$miss"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
