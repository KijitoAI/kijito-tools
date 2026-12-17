#!/usr/bin/env bash
# An ARMED pane is told that it counts as unattended. Wherever the SessionStart hook or the inbox waiter hands the
# agent a person's step about the inbox ("if someone is attending, tell them ...; unattended, write ... in your
# report"), the armed pane's own session also gets one sentence: "This pane is armed: treat it as unattended unless
# the person types to you." Once per text. Never on a pane nobody armed, and never for a headless claude -p in the
# armed pane. (A subagent runs no SessionStart hook; the waiter cannot tell a subagent's Bash from its parent's,
# and for a subagent in an armed pane the sentence is just as true.)
#
# WHY THIS EXISTS (the fifth cold eval, 2026-12-16, stall 3). With a supervised producer down, the hook, the waiter's
# NO STREAM line and kijito-start all said "if someone is attending, tell them the one command (launchctl
# kickstart ...), or run it if they approve the prompt; unattended, write "inbox producer down" ...". In the armed
# pane nothing said the pane was armed, and the auto-send then typed "CONTINUE it autonomously": an agent that read
# that prompt as someone attending ran the restart and, in Manual mode, waited on a prompt nobody answered. The
# hook already knew the pane was armed.
#
# The REAL hook and the REAL waiter run under a REAL pane of a private tmux server (its own -S socket), as children
# of a stand-in `claude` whose argv carries the flags the ownership check reads (as in armed_compact_test.sh).
# Shims stand in for pgrep (no producer, no consumer), systemctl (a supervised unit, or none) and the monitor's
# --safe-persona; nothing is started and nothing is installed.
#
#   bash tests/armed_unattended_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed."; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed - the hook parses its stdin with jq."; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed - the waiter runs on it."; exit 0; }

T="$(mktemp -d)"; SOCK="$T/t.sock"
tm() { env -u TMUX -u TMUX_PANE tmux -S "$SOCK" "$@"; }   # the private server, and only it
trap 'tm kill-server 2>/dev/null; rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/home" "$T/proj" "$T/lc" "$T/bin" "$T/shims" "$T/shims-sd" "$T/out" "$T/sd"
echo tester > "$T/proj/.kijito_persona"
NOTE='This pane is armed: treat it as unattended unless the person types to you.'
# A copy of the scripts with the sender replaced by a no-op (nothing may type into the pane).
cp "$SD"/* "$T/sd/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/sd/session-autosend.sh"
# Nothing named claude on the pane's PATH but a stub that refuses: no real CLI can start in this test.
printf '#!/usr/bin/env bash\necho "not the real claude" >&2; exit 1\n' > "$T/bin/claude"; chmod +x "$T/bin/claude"
# Shims: no producer and no consumer run; no launchd; systemd knows no unit (shims) or one for the persona (shims-sd).
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/shims/pgrep"
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/shims/launchctl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/shims/systemctl"
for c in uv pipx; do printf '#!/usr/bin/env bash\necho "$0 $*" >> "%s/out/ran"\nexit 1\n' "$T" > "$T/shims/$c"; done
cp "$T/shims/"* "$T/shims-sd/"
cat > "$T/shims-sd/systemctl" <<'SHIM'
#!/usr/bin/env bash
case "$*" in *list-unit-files*) echo "kijito-inbox-monitor@tester.service enabled enabled" ;; esac
exit 0
SHIM
# The monitor answers --safe-persona only (the stream's file name); it never runs as a producer here.
printf '#!/usr/bin/env bash\n[ "${1:-}" = --safe-persona ] && { printf "%%s" "$2"; exit 0; }\nexit 1\n' > "$T/bin/kijito-inbox-monitor"
chmod +x "$T/shims/"* "$T/shims-sd/"* "$T/bin/"*
EV="$T/home/.local/state/kijito-inbox-monitor/events.tester.ndjson"

# A stand-in for Claude Code: its argv carries the flags, and it runs the hook (HOOK=1, source clear) or the waiter
# as its child, saving stdout as out/<tag>.
cat > "$T/claude" <<EOF
#!/usr/bin/env bash
if [ -n "\${HOOK:-}" ]; then
  printf '{"source":"clear","cwd":"%s"}' "$T/proj" | bash "$T/sd/session-catchup-hint.sh" > "$T/out/\$TAG" 2>/dev/null
else
  python3 -I "$T/sd/kijito-inbox-wait.py" --persona tester --events "$T/no-such-stream.ndjson" --max-wait 2 > "$T/out/\$TAG" 2>&1
  echo \$? > "$T/out/\$TAG.rc"
fi
EOF
chmod +x "$T/claude"
cat > "$T/pane.sh" <<EOF
#!/usr/bin/env bash
export HOME="$T/home" KIJITO_LC_DIR="$T/lc" CLAUDE_PROJECT_DIR="$T/proj" KIJITOMON_BIN="$T/bin/kijito-inbox-monitor"
unset KIJITO_AUTOCATCHUP CLAUDE_CODE_SESSION_ID
P0="$T/shims:$T/bin:\$PATH"; PSD="$T/shims-sd:$T/bin:\$PATH"
cd "$T/proj"
# Each case: \$1 = tag, \$2 = PATH, \$3 = hook|waiter, rest = the stand-in's flags.
case_() { local tag=\$1 path=\$2 what=\$3; shift 3
  if [ "\$what" = hook ]; then PATH="\$path" HOOK=1 TAG="\$tag" bash "$T/claude" "\$@"; else PATH="\$path" TAG="\$tag" bash "$T/claude" "\$@"; fi; }
round() {  # \$1 = armed | unarmed | headless
  local w=\$1 f="--model opus"; [ "\$w" = headless ] && f="-p do-a-thing"
  rm -f "$EV"
  case_ "\$w-nostream"  "\$P0"  hook   \$f         # no stream, no supervisor: inbox not set up
  case_ "\$w-sdown"     "\$PSD" hook   \$f         # a supervised producer that is down: inbox producer down
  case_ "\$w-wait-sd"   "\$PSD" waiter \$f         # the waiter's exit 2, supervised
  case_ "\$w-wait-man"  "\$P0"  waiter \$f         # the waiter's exit 2, no supervisor
  mkdir -p "\$(dirname "$EV")"; printf '{"event": "armed", "persona": "tester"}\n' > "$EV"
  case_ "\$w-dead"      "\$P0"  hook   \$f         # a stream nobody writes, no supervisor: inbox not running
  rm -f "$EV"
}
PATH="\$P0" bash "$T/sd/arm-session.sh" --pane "\$TMUX_PANE" on > "$T/arm.out" 2>&1   # a plain shell names its own pane
round armed
round headless
PATH="\$P0" bash "$T/sd/arm-session.sh" --pane "\$TMUX_PANE" off > "$T/disarm.out" 2>&1
round unarmed
sleep 1; echo done > "$T/done"; sleep 30
EOF
chmod +x "$T/pane.sh"
tm new-session -d -s una -x 200 -y 40 "env -i HOME='$T/home' PATH='/usr/bin:/bin:/usr/sbin:/sbin:${PATH}' TMUX=\"\$TMUX\" TMUX_PANE=\"\$TMUX_PANE\" bash --noprofile --norc '$T/pane.sh'"
for _ in $(seq 1 600); do [ -f "$T/done" ] && break; sleep 0.1; done
[ -f "$T/done" ] || { red "the pane script never finished: $(cat "$T/arm.out" 2>/dev/null)"; echo; echo "passed: $pass   failed: $fail"; exit 1; }
grep -q "AUTONOMY ON" "$T/arm.out" && grn "the test pane is armed (arm-session.sh on)" || red "could not arm the test pane: $(cat "$T/arm.out")"
[ -e "$T/out/ran" ] && red "something ran an installer: $(cat "$T/out/ran")"

n() { grep -oF "$NOTE" "$T/out/$1" 2>/dev/null | grep -c .; }

echo "the fixtures reach the texts they are about:"
grep -q 'INBOX WAKE — no inbox here yet' "$T/out/unarmed-nostream" && grn "no stream: the 'inbox not set up' block" || red "no stream: $(head -c 300 "$T/out/unarmed-nostream")"
grep -q "Restarting it is the person's call" "$T/out/unarmed-sdown" && grep -q 'inbox producer down' "$T/out/unarmed-sdown" \
  && grn "a supervised producer down: the person's restart step ('inbox producer down')" || red "supervised down: $(grep -n 'producer' "$T/out/unarmed-sdown" | head -3)"
grep -q 'INBOX WAKE — the inbox is not running here' "$T/out/unarmed-dead" && grn "a stream nobody writes: the 'inbox not running' block" \
  || red "dead stream: $(grep -n 'INBOX WAKE' "$T/out/unarmed-dead")"
for w in wait-sd wait-man; do
  [ "$(cat "$T/out/unarmed-$w.rc" 2>/dev/null)" = 2 ] && grep -q 'NO STREAM' "$T/out/unarmed-$w" && grn "the waiter ($w): exit 2, NO STREAM" \
    || red "the waiter ($w): rc=$(cat "$T/out/unarmed-$w.rc" 2>/dev/null) '$(cat "$T/out/unarmed-$w")'"
done
grep -q "Restarting it is the person's call" "$T/out/unarmed-wait-sd" && grn "the waiter, supervised: the person's restart step" || red "waiter supervised: '$(cat "$T/out/unarmed-wait-sd")'"

echo "the armed pane's own session gets the sentence, once per text:"
for c in nostream:"inbox not set up (the hook)" sdown:"inbox producer down (the hook)" dead:"inbox not running (the hook)" \
         wait-sd:"the waiter's exit 2, supervised" wait-man:"the waiter's exit 2, no supervisor"; do
  tag=${c%%:*}; what=${c#*:}
  [ "$(n "armed-$tag")" = 1 ] && grn "armed: $what" || red "armed, $what: the sentence appears $(n "armed-$tag") times: $(head -c 400 "$T/out/armed-$tag")"
done
# Where it stands: in front of the person's step it qualifies.
grep -qF "$NOTE Restarting it is the person's call" "$T/out/armed-sdown" && grn "supervised: the sentence comes right before 'Restarting it is the person's call'" \
  || red "supervised: not in front of the step: $(grep -n 'armed' "$T/out/armed-sdown")"
grep -qF "$NOTE If someone is attending this session, tell them once" "$T/out/armed-nostream" \
  && grn "not set up: the sentence comes right before 'If someone is attending this session'" || red "not set up: $(grep -n 'armed' "$T/out/armed-nostream")"
grep -qF "$NOTE If someone is attending this session, tell them that once" "$T/out/armed-dead" \
  && grn "not running: the sentence comes right before 'If someone is attending this session'" || red "not running: $(grep -n 'armed' "$T/out/armed-dead")"

echo "nobody else gets it:"
for w in unarmed headless; do
  for tag in nostream sdown dead wait-sd wait-man; do
    if [ ! -s "$T/out/$w-$tag" ]; then red "$w $tag: nothing ran"
    elif [ "$(n "$w-$tag")" = 0 ]; then grn "$w ($tag): no sentence"
    else red "$w ($tag): the sentence is there: $(grep -oF "$NOTE" "$T/out/$w-$tag" | head -1)"; fi
  done
done

echo "kijito-start says it too:"
grep -q 'an armed pane counts as unattended unless the person types to you' "$REPO/providers/claude/skills/kijito-start/SKILL.md" \
  && grn "kijito-start step 4: an armed pane counts as unattended unless the person types to it" || red "kijito-start says nothing about armed panes"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
