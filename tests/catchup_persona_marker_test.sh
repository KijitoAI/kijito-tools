#!/usr/bin/env bash
# The SessionStart hook uses the persona the folder's .kijito_persona marker names, also when the inbox
# add-on (kijito-inbox-monitor) is not installed, and it fills that persona into the catch-up call.
#
# WHY THIS EXISTS. Two defects, reproduced in a cold evaluation of the public install:
#   · with a marker but no kijito-inbox-monitor on the machine, the hook said "No .kijito_persona marker in
#     this project" and printed a <persona> template, because that branch was shared with the no-marker case;
#   · the catch-up line always read kijito_startup(persona=<the persona setup recorded>), even when the hook
#     had just resolved the persona from the marker.
# With no marker at all, the hook must still say so, and say how to record one, rather than assume
# CLAUDE.md names a persona nobody wrote.
#
# The hook runs with TMUX, TMUX_PANE and KIJITO_AUTOCATCHUP unset and a throwaway HOME (inside a live
# armed pane it could otherwise auto-send into the terminal), and a shim pgrep that sees no producer.
#
#   bash tests/catchup_persona_marker_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$REPO/providers/claude/scripts/session-catchup-hint.sh"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed — the hook parses its stdin with jq."; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/shims" "$T/home" "$T/marked" "$T/unmarked"
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/shims/pgrep"; chmod +x "$T/shims/pgrep"     # no producer, no consumer
printf 'alice\n' > "$T/marked/.kijito_persona"
run() {  # $1 = project dir -> the hook's stdout
  printf '{"source":"startup","cwd":"%s"}' "$1" \
    | (cd "$1" && env -u TMUX -u TMUX_PANE -u KIJITO_AUTOCATCHUP -u KIJITOMON_BIN -u CLAUDE_CODE_SESSION_ID \
        PATH="$T/shims:$PATH" HOME="$T/home" CLAUDE_PROJECT_DIR="$1" bash "$HOOK" 2>/dev/null)
}
command -v kijito-inbox-monitor >/dev/null 2>&1 && echo "note: a kijito-inbox-monitor is on PATH here; the 'not installed' checks may not apply"

echo "a marker, and no inbox add-on installed:"
out=$(run "$T/marked")
grep -q 'No .kijito_persona marker' <<<"$out" && red "it claims there is no marker: $(grep -n 'marker' <<<"$out" | head -2)" \
  || grn "it does not claim the marker is missing"
grep -qF 'kijito_startup(persona="alice")' <<<"$out" && grn "the catch-up call names the persona: kijito_startup(persona=\"alice\")" \
  || red "the catch-up call does not name the persona: $(grep -n 'kijito_startup' <<<"$out")"
grep -q '<the persona setup recorded>' <<<"$out" && red "it still prints the persona placeholder" || grn "no persona placeholder"
grep -qF -- "--persona 'alice'" <<<"$out" && ! grep -qF -- '--persona <persona>' <<<"$out" \
  && grn "the waiter command names the persona, not a template" || red "the waiter command: $(grep -n 'kijito-inbox-wait' <<<"$out")"
grep -qF "kijito-inbox-start.sh' --persona 'alice'" <<<"$out" && grn "it gives the start-and-prove command for this persona" \
  || red "no kijito-inbox-start.sh command for the persona"
grep -q 'not installed' <<<"$out" && grn "it says the inbox add-on is not installed" || red "it does not say the add-on is missing"
grep -q 'project=<name> ONLY if setup recorded a project' <<<"$out" && grep -q 'never derive it from the directory name' <<<"$out" \
  && grn "the project rule is unchanged" || red "the project rule changed"

grep -q 'Monitor(command="tail -n 0 -F [^ ]*events\.alice\.ndjson' <<<"$out" && grn "the Monitor fallback names alice's stream (a name the producer's rule leaves unchanged)" \
  || red "the Monitor fallback: $(grep -n 'Monitor(' <<<"$out")"
mkdir -p "$T/marked2"; printf 'Bob Smith\n' > "$T/marked2/.kijito_persona"
out2=$(run "$T/marked2")
grep -q 'events\.<persona>\.ndjson' <<<"$out2" && ! grep -q 'events\.Bob' <<<"$out2" \
  && grn "a name the producer would change (case, space) stays a <persona> placeholder in the Monitor line, never a guess" \
  || red "the Monitor line guessed a filename for 'Bob Smith': $(grep -n 'Monitor(' <<<"$out2")"

echo "no marker:"
out=$(run "$T/unmarked")
grep -q 'No .kijito_persona marker' <<<"$out" && grn "it says there is no marker" || red "no-marker case lost its note"
grep -q 'No persona is recorded for this folder' <<<"$out" && grep -q 'ask the user' <<<"$out" && grep -q 'one line in ./.kijito_persona' <<<"$out" \
  && grn "it says no persona is recorded, and how to record one" || red "no-marker catch-up line: $(grep -n 'persona' <<<"$out" | head -3)"
grep -qF 'kijito_startup(persona="' <<<"$out" && red "it invented a persona" || grn "it names no persona it does not have"

echo "the installed hook writes the waiter the way the README's allow rule names it:"
mkdir -p "$T/inst/.claude"; cp "$REPO/providers/claude/scripts/"* "$T/inst/.claude/"
out=$(printf '{"source":"startup","cwd":"%s"}' "$T/marked" \
  | (cd "$T/marked" && env -u TMUX -u TMUX_PANE -u KIJITO_AUTOCATCHUP -u KIJITOMON_BIN -u CLAUDE_CODE_SESSION_ID \
      PATH="$T/shims:$PATH" HOME="$T/inst" CLAUDE_PROJECT_DIR="$T/marked" bash "$T/inst/.claude/session-catchup-hint.sh" 2>/dev/null))
cmd=$(grep -o 'Bash(command="[^"]*"' <<<"$out" | head -1 | sed 's/^Bash(command="//; s/"$//')
rule=$(grep -o 'Bash(python3 -I ~/.claude/kijito-inbox-wait.py \*)' "$REPO/README.md" | head -1)
[ -n "$rule" ] && grn "the README names the rule Bash(python3 -I ~/.claude/kijito-inbox-wait.py *)" || red "the README no longer names the waiter rule"
case "$cmd" in
  "python3 -I ~/.claude/kijito-inbox-wait.py "*) grn "the hook's arm command starts with that prefix, so the rule matches it: $cmd" ;;
  *) red "the hook's arm command does not match the README rule: '$cmd'" ;;
esac

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
