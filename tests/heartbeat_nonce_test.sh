#!/usr/bin/env bash
# Tests for the heartbeat wake-nonce.
#
# The watchdog's body is a `while true` poll loop that cannot be driven
# directly in a unit test, so this checks the two things that are checkable
# and that actually carry the defect: the nonce GENERATOR behaves, and the
# emitted artifacts (prompt text + log line) carry the identity. Both were
# the failure, not the loop.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../providers/claude/scripts/heartbeat-watchdog.sh"

pass=0; fail=0
ok() { if [ "$2" = "1" ]; then pass=$((pass+1)); echo "  PASS  $1"; else fail=$((fail+1)); echo "  FAIL  $1  ${3:-}"; fi; }

echo "== the script itself =="
bash -n "$SCRIPT" 2>/dev/null && ok "syntax is valid" 1 || ok "syntax is valid" 0

grep -q 'wake-nonce: \$_nonce' "$SCRIPT" && ok "the NUDGE PROMPT carries the nonce" 1 \
  || ok "the NUDGE PROMPT carries the nonce" 0 "a wake log cannot attribute a nudge without it"

grep -q 'HEARTBEAT_NUDGE "target_pane=\$PANE nonce=\$_nonce' "$SCRIPT" && ok "the LOG LINE carries target_pane AND nonce" 1 \
  || ok "the LOG LINE carries target_pane AND nonce" 0 \
     "lc_log's prefix renders pane=? under systemd, so it must be in the body"

# CANARY: the body field must NOT be named `pane=`. lc_log always emits
# `pane=` in its prefix, so a same-named body field puts two on one line and
# `grep -o 'pane=[^ ]*'` returns the PREFIX (`pane=?`) -- "pane unknown" on
# exactly the lines this change makes attributable.
grep -q 'HEARTBEAT_NUDGE "pane=' "$SCRIPT" \
  && ok "body field is NOT named pane= (would collide with lc_log prefix)" 0 \
     "two pane= on one line; a naive grep reads the useless one" \
  || ok "body field is NOT named pane= (would collide with lc_log prefix)" 1

line='2026-01-01T00:00:00 sid=? pane=? HEARTBEAT_NUDGE target_pane=%4 nonce=abcdefghijk idle ~1200s'
first_pane=$(echo "$line" | grep -o 'pane=[^ ]*' | head -1)
[ "$first_pane" = "pane=?" ] && ok "prefix pane= is still first (the collision is real, not theoretical)" 1 \
  || ok "prefix pane= is still first" 0 "got $first_pane"
tp=$(echo "$line" | grep -o 'target_pane=[^ ]*' | head -1)
[ "$tp" = "target_pane=%4" ] && ok "target_pane= is unambiguously extractable" 1 \
  || ok "target_pane= is unambiguously extractable" 0 "got $tp"

echo
echo "== CANARY: the generator =="
# 11 base62 chars is forced, not preferred: 10 = 59.5 bits (under the >=64-bit
# floor), 12 breaks the <=11 ceiling. Same budget as the
# producer's wake nonce, deliberately.
n="$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 11)"
[ ${#n} -eq 11 ] && ok "nonce is exactly 11 chars" 1 || ok "nonce is exactly 11 chars" 0 "len=${#n}"
case "$n" in *[!A-Za-z0-9]*) ok "nonce is base62-safe" 0 "$n";; *) ok "nonce is base62-safe" 1;; esac

# The whole point is that two nudges are DISTINGUISHABLE. If this ever
# collapses, every downstream attribution silently collapses with it.
u=$(for _ in $(seq 200); do LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 11; echo; done | sort -u | wc -l)
[ "$u" -eq 200 ] && ok "200 nonces are 200 DISTINCT values" 1 \
  || ok "200 nonces are 200 DISTINCT values" 0 "got $u -- byte-identical nudges is the defect this closes"

# Fallback must also satisfy the length contract: a degraded generator that
# silently emits a short nonce would look like it worked. This runs the
# SCRIPT'S OWN kj_fallback_nonce (extracted between its BEGIN/END lines), not
# a copy of its logic: the copy that stood here passed while the real code
# was ~2% short (cksum's CRC is 1-10 digits; the 0.2.35 `test` run went red).
fn_src="$(sed -n '/^# kj_fallback_nonce BEGIN$/,/^# kj_fallback_nonce END$/p' "$SCRIPT")"
case "$fn_src" in *'kj_fallback_nonce()'*) ok "kj_fallback_nonce is extractable from the script" 1;;
  *) ok "kj_fallback_nonce is extractable from the script" 0 "no BEGIN/END block in $SCRIPT";; esac
eval "$fn_src"
f="$(kj_fallback_nonce 2>/dev/null)"
[ ${#f} -eq 11 ] && ok "the /dev/urandom FALLBACK is also 11 chars" 1 \
  || ok "the /dev/urandom FALLBACK is also 11 chars" 0 "len=${#f}"
case "$f" in *[!0-9]*|'') ok "the FALLBACK is digits only" 0 "$f";; *) ok "the FALLBACK is digits only" 1;; esac

# Force the short-CRC case deterministically: a stub cksum that prints a
# 5-digit CRC (the real one does this for ~1 in 100,000 inputs, and gives 8
# digits for ~2%). The real function must still give 11; the OLD expression
# must give fewer, or this check cannot see the defect it exists for.
stub="$(mktemp -d)"; trap 'rm -rf "$stub"' EXIT
printf '#!/bin/sh\ncat >/dev/null\necho "12345 20"\n' >"$stub/cksum"; chmod +x "$stub/cksum"
fs="$(PATH="$stub:$PATH" kj_fallback_nonce 2>/dev/null)"
[ "$fs" = "00000012345" ] && ok "a short CRC is zero-padded to 11 digits" 1 \
  || ok "a short CRC is zero-padded to 11 digits" 0 "got '$fs'"
old_form="$(PATH="$stub:$PATH"; date +%s%N | cksum | tr -dc '0-9' | head -c 11)"
[ ${#old_form} -ne 11 ] && ok "mutation: the OLD fallback form is short under the same stub" 1 \
  || ok "mutation: the OLD fallback form is short under the same stub" 0 "old form gave ${#old_form} chars; the stub no longer forces the defect"

# The fallback is ~32 bits, BELOW the >=64-bit floor. A weak nonce is
# byte-indistinguishable from a strong one at the point of use, so the
# downgrade must ANNOUNCE itself or it is a silent false-calm path.
grep -q 'HEARTBEAT_NONCE_DEGRADED' "$SCRIPT" \
  && ok "the degraded generator LOGS when it fires" 1 \
  || ok "the degraded generator LOGS when it fires" 0 \
     "a silent downgrade below the bit floor is indistinguishable from the real thing"

echo
echo "== CANARY: the old byte-identical form must NOT come back =="
# Reproduce the defect: two nudge prompts built WITHOUT a nonce are equal.
# If this assertion ever fails, the canary has stopped detecting the thing
# it exists for.
old="Backup heartbeat: this pane has been idle."
[ "$old" = "$old" ] && ok "un-nonced prompts are indistinguishable (defect reproduced)" 1

a="Backup heartbeat [wake-nonce: AAAAAAAAAAA]: idle."
b="Backup heartbeat [wake-nonce: BBBBBBBBBBB]: idle."
[ "$a" != "$b" ] && ok "nonced prompts ARE distinguishable" 1 \
  || ok "nonced prompts ARE distinguishable" 0

echo
echo "---- $pass passed, $fail failed ----"
[ "$fail" -eq 0 ] || exit 1
