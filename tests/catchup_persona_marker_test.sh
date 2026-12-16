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
# With a marker and no stream, the hook names the start command as the PERSON's step and arms nothing (a
# waiter or a Monitor on a stream nothing writes waits forever); tests/loop_permissions_test.sh part F pins
# that the command is only ever the person's step.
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
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/shims/launchctl"; chmod +x "$T/shims/launchctl"   # no supervisor, even on a Mac with one
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/shims/systemctl"; chmod +x "$T/shims/systemctl"   # knows no units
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
  && grn "the command it names carries the persona, not a template" || red "the command: $(grep -n 'kijito-inbox' <<<"$out")"
grep -qF "kijito-inbox-start.sh' --persona 'alice'" <<<"$out" && tr '\n' ' ' <<<"$out" | grep -q 'the person runs it, never you' \
  && grn "it gives the start-and-prove command for this persona, as the person's step" \
  || red "no kijito-inbox-start.sh command for the persona, as the person's step: $(grep -n 'kijito-inbox-start' <<<"$out")"
grep -q 'not installed' <<<"$out" && grn "it says the inbox add-on is not installed" || red "it does not say the add-on is missing"
grep -q 'project=<name> ONLY if setup recorded a project' <<<"$out" && grep -q 'never derive it from the directory name' <<<"$out" \
  && grn "the project rule is unchanged" || red "the project rule changed"

! grep -q 'Bash(command=' <<<"$out" && ! grep -q 'Monitor(command=' <<<"$out" \
  && grn "no stream: no waiter and no Monitor line (either would wait on a file nothing writes)" \
  || red "no stream, but it arms something: $(grep -nE 'Bash\(command=|Monitor\(' <<<"$out")"
mkdir -p "$T/marked2"; printf 'Bob Smith\n' > "$T/marked2/.kijito_persona"
out2=$(run "$T/marked2")
grep -qF -- "--persona 'Bob Smith'" <<<"$out2" && ! grep -q 'events\.Bob' <<<"$out2" \
  && grn "a persona with a space is quoted whole in the command, and no stream filename is guessed for it" \
  || red "'Bob Smith': $(grep -n -- '--persona' <<<"$out2")"

echo "no marker:"
out=$(run "$T/unmarked")
grep -q 'No .kijito_persona marker' <<<"$out" && grn "it says there is no marker" || red "no-marker case lost its note"
grep -q 'No persona is recorded for this folder' <<<"$out" && grep -q 'ask the user' <<<"$out" && grep -q 'one line in ./.kijito_persona' <<<"$out" \
  && grn "it says no persona is recorded, and how to record one" || red "no-marker catch-up line: $(grep -n 'persona' <<<"$out" | head -3)"
grep -qF 'kijito_startup(persona="' <<<"$out" && red "it invented a persona" || grn "it names no persona it does not have"

echo "the installed hook writes the waiter the way the README's allow rule names it (a stream exists, its producer up):"
mkdir -p "$T/inst/.claude" "$T/inst/.local/state/kijito-inbox-monitor"; cp "$REPO/providers/claude/scripts/"* "$T/inst/.claude/"
printf '{"event": "armed", "persona": "alice"}\n' > "$T/inst/.local/state/kijito-inbox-monitor/events.alice.ndjson"
printf '#!/usr/bin/env bash\n[ "$1" = --safe-persona ] && printf %%s "$2"\n' > "$T/shims/kijito-inbox-monitor"; chmod +x "$T/shims/kijito-inbox-monitor"
# A producer is running (pgrep answers for it, and for no consumer): with none and no supervisor the stream is a
# dead one, and the hook arms nothing there (tests/loop_permissions_test.sh part F).
mkdir -p "$T/shims-up"; cp "$T/shims/"* "$T/shims-up/"
printf '#!/usr/bin/env bash\ncase "$*" in *tail*) exit 1 ;; *monitor*) echo 4242; exit 0 ;; esac\nexit 1\n' > "$T/shims-up/pgrep"; chmod +x "$T/shims-up/pgrep"
out=$(printf '{"source":"startup","cwd":"%s"}' "$T/marked" \
  | (cd "$T/marked" && env -u TMUX -u TMUX_PANE -u KIJITO_AUTOCATCHUP -u CLAUDE_CODE_SESSION_ID \
      KIJITOMON_BIN="$T/shims/kijito-inbox-monitor" PATH="$T/shims-up:$PATH" HOME="$T/inst" CLAUDE_PROJECT_DIR="$T/marked" \
      bash "$T/inst/.claude/session-catchup-hint.sh" 2>/dev/null))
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
