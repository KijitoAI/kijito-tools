#!/usr/bin/env bash
# One recycle target everywhere: about 60% of the MEASURED context window.
#
# WHY THIS EXISTS. The CLAUDE.md snippet said "~75-80%+" and "X% of 1M", the status line's comment said
# refresh-before-70 with yellow at 60 and red at 80, the README said "high", and the owner's rule is about
# 60%. An agent reading any two of them got two different numbers. The snippet carries the trigger, so it
# is the source; the status line colours, the heartbeat nudge, the installer and the README say the same.
#
#   bash tests/recycle_target_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
SNIP="$REPO/providers/claude/CLAUDE.md.snippet"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM

echo "the number, in every place that states it:"
grep -q 'about 60% of the measured window' "$SNIP" && grn "the snippet: about 60% of the measured window" || red "the snippet does not say about 60%"
for f in "$SNIP" "$REPO/README.md" "$SD/heartbeat-watchdog.sh" "$SD/statusline-context.sh" "$SD/recycle-hint.sh" "$REPO/providers/claude/install.sh"; do
  rel=${f#"$REPO/"}
  if grep -qE '75-80|75–80|refresh-before-70|of 1M`' "$f"; then red "$rel still states another target: $(grep -nE '75-80|75–80|refresh-before-70|of 1M`' "$f" | head -1)"
  else grn "$rel states no other target"; fi
done
grep -q 'self-clear target of about 60% of your window' "$SD/heartbeat-watchdog.sh" && grn "the heartbeat nudge names about 60%" || red "the heartbeat nudge has no number"
grep -q '^TARGET=60 ' "$SD/recycle-hint.sh" && grep -q 'self-clear target of about 60%' "$SD/recycle-hint.sh" \
  && grn "the recycle hint acts at 60% and says about 60%" || red "the recycle hint states another target"
grep -q 'about 60% of the measured' "$REPO/README.md" && grn "the README names about 60% of the measured window" || red "the README has no number"
grep -q 'about 60% of the measured context window' "$REPO/providers/claude/install.sh" && grn "the installer names it where it mentions the loop" || red "the installer has no number"

echo "the status line colours agree with it (green below 60, yellow from 60, red from 70):"
colour() {  # $1 = percent of a 1M window -> the ANSI colour code in front of the figure
  printf '{"model":{"display_name":"M"},"context_window":{"used_tokens":%d,"total_tokens":1000000}}' "$(( $1 * 10000 ))" \
    | (cd "$T" && env -u TMUX_PANE HOME=/nonexistent bash "$SD/statusline-context.sh" 2>/dev/null) \
    | sed -n 's/.*ctx \x1b\[\([0-9]*\)m.*/\1/p'
}
for case in "59 32 green" "60 33 yellow" "69 33 yellow" "70 31 red" "85 31 red"; do
  set -- $case
  got=$(colour "$1")
  [ "$got" = "$2" ] && grn "$1% is $3" || red "$1% shows colour '$got', want $3 ($2)"
done

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
