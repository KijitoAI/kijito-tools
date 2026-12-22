#!/usr/bin/env bash
# Does the installer turn Claude Code's automatic compaction off, without overriding a value the user set?
#
# WHY THIS EXISTS (Jason, 2026-12-22: "make sure autocompact is turned off, Anthropic defaulted that to on for
# everyone a bit back (that goes for everyone using Kijito)"). A compaction summarises the conversation and drops
# detail; a Kijito session keeps what matters in memory and is recycled with /kijito-qa-memory and /clear. Claude
# Code has TWO automatic compactions: the threshold one (DISABLE_AUTO_COMPACT / autoCompactEnabled) and the idle
# one ("idleCompaction", on by default), so the installer sets both, each only where settings.json has no value.
#
# Runs the REAL installer end to end against throwaway HOMEs (never a copy of its jq logic).
#   bash tests/install_autocompact_test.sh              # run the checks
#   bash tests/install_autocompact_test.sh --mutation   # ALSO prove the checks fail on an installer without the change
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed — the installer requires it."; exit 0; }

inst() {  # $1 = provider installer, $2 = HOME, rest = installer flags
  local i="$1" h="$2"; shift 2
  ( umask 077; HOME="$h" bash "$i" --allow-branch "$@" >"$h/install.log" 2>&1 )
}
val() { jq -r "$2" "$1/.claude/settings.json" 2>/dev/null; }

# Returns 0 if every assertion held for this installer, 1 otherwise (so --mutation can require a failure).
check() {
  local i="$1" label="$2" bad=0 t
  t="$(mktemp -d)" || { red "$label: mktemp"; return 1; }
  mkdir -p "$t/a" "$t/b/.claude" "$t/c" "$t/d"

  # A: a fresh HOME gets both switches off
  inst "$i" "$t/a"
  [ "$(val "$t/a" '.env.DISABLE_AUTO_COMPACT')" = 1 ] && grn "$label A: fresh install writes DISABLE_AUTO_COMPACT=1" || { red "$label A: DISABLE_AUTO_COMPACT is '$(val "$t/a" '.env.DISABLE_AUTO_COMPACT')'"; bad=1; }
  [ "$(val "$t/a" '.idleCompaction')" = false ] && grn "$label A: fresh install writes idleCompaction=false" || { red "$label A: idleCompaction is '$(val "$t/a" '.idleCompaction')'"; bad=1; }
  grep -q "Automatic compaction: off" "$t/a/install.log" && grn "$label A: the installer says it turned compaction off" || { red "$label A: no 'Automatic compaction: off' line"; bad=1; }

  # B: values the user set are kept, the rest of env survives
  printf '{"env":{"DISABLE_AUTO_COMPACT":"0","MY_VAR":"x"},"idleCompaction":true}\n' > "$t/b/.claude/settings.json"; chmod 600 "$t/b/.claude/settings.json"
  inst "$i" "$t/b"
  [ "$(val "$t/b" '.env.DISABLE_AUTO_COMPACT')" = 0 ] && grn "$label B: the user's DISABLE_AUTO_COMPACT=0 is kept" || { red "$label B: user's DISABLE_AUTO_COMPACT overridden ('$(val "$t/b" '.env.DISABLE_AUTO_COMPACT')')"; bad=1; }
  [ "$(val "$t/b" '.idleCompaction')" = true ] && grn "$label B: the user's idleCompaction=true is kept" || { red "$label B: user's idleCompaction overridden"; bad=1; }
  [ "$(val "$t/b" '.env.MY_VAR')" = x ] && grn "$label B: the user's other env keys survive" || { red "$label B: MY_VAR lost"; bad=1; }

  # C: --keep-autocompact writes neither key
  inst "$i" "$t/c" --keep-autocompact
  [ "$(val "$t/c" '.env | has("DISABLE_AUTO_COMPACT")')" = false ] && [ "$(val "$t/c" 'has("idleCompaction")')" = false ] \
    && grn "$label C: --keep-autocompact writes neither key" || { red "$label C: --keep-autocompact still wrote a compaction key"; bad=1; }

  # D: a second run changes nothing (idempotent)
  inst "$i" "$t/d"; cp "$t/d/.claude/settings.json" "$t/d/first.json"
  inst "$i" "$t/d"
  [ "$(jq -S '{e:.env.DISABLE_AUTO_COMPACT,i:.idleCompaction}' "$t/d/first.json")" = "$(jq -S '{e:.env.DISABLE_AUTO_COMPACT,i:.idleCompaction}' "$t/d/.claude/settings.json")" ] \
    && grn "$label D: re-running keeps the same values" || { red "$label D: values changed on re-run"; bad=1; }

  rm -rf "$t"
  return $bad
}

echo "== installer at HEAD"
check "$REPO/providers/claude/install.sh" "HEAD"

if [ "${1:-}" = "--mutation" ]; then
  echo "== mutation: the installer WITHOUT the change must fail scenario A"
  m="$REPO/providers/claude/.install-mutant-$$.sh"
  sed -e '/if \$keepac then . else/,/^    end$/d' "$REPO/providers/claude/install.sh" > "$m"
  if grep -q DISABLE_AUTO_COMPACT\" "$m" 2>/dev/null && grep -q '.idleCompaction = ' "$m"; then red "mutation: sed did not remove the change"; fi
  before=$fail
  check "$m" "MUTANT" >/dev/null && { red "mutation: the checks PASSED on an installer that does not turn compaction off"; } \
    || { fail=$before; grn "mutation: the checks fail on an installer without the change"; }
  rm -f "$m"
fi
echo "install_autocompact_test: $pass passed, $fail failed"
[ "$fail" = 0 ]
