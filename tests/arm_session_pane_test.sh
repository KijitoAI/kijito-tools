#!/usr/bin/env bash
# Stopping (or arming) ONE pane: `arm-session.sh` acts on the agent's pane, never silently on the wrong one.
#
# WHY THIS EXISTS. arm-session.sh acted only on the caller's own $TMUX_PANE. A person who typed
# `~/.claude/arm-session.sh off` into a SECOND pane got "AUTONOMY OFF (pane %1)" and exit 0, while the
# agent's pane %0 stayed armed (eval 2026-12-16, stall 4). And `arm-session.sh on` mid-session started no
# backup heartbeat, which only claude-armed.sh did.
#
# What must hold (each through REAL panes on a PRIVATE tmux server, its own socket, always named with -S):
#   1. the agent's own session (a stand-in claude in pane A runs the command) acts on pane A, and `on`
#      starts a backup heartbeat that is tied to that claude and exits when it ends;
#   2. a plain shell in pane B: on/off/done/resume without --pane change NOTHING, exit 4, list the armed
#      panes and print the exact --pane command; status still answers (exit 0) and adds the list;
#   3. --pane %N acts on that pane (validated: a non-id and a pane that does not exist are refused, exit 2);
#      `--pane <A> off` from pane B really disarms A, so A's self-clear refuses;
#   4. a CLAUDECODE inherited from a live session that is not an ancestor does not count as a session;
#   6. a session whose claude is NOT named claude (a versioned binary, a renamed wrapper) still counts when
#      its CLAUDE_PID is an ancestor: `on` from it succeeds and its heartbeat is tied to that pid.
#
#   bash tests/arm_session_pane_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
ARM="$SD/arm-session.sh"; LIB="$SD/lifecycle-lib.sh"; SC="$SD/self-clear.sh"; QP="$SD/kijito-qa-pass.sh"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v tmux >/dev/null 2>&1 || { echo "SKIP: no tmux (this test needs a real tmux server)"; exit 0; }

T="$(mktemp -d)"
SOCK="$T/tmux.sock"
tm() { env -u TMUX -u TMUX_PANE -u CLAUDECODE -u CLAUDE_PID tmux -S "$SOCK" "$@"; }   # the private server, and only it
cleanup() {
  [ -n "${HB:-}" ] && kill "$HB" 2>/dev/null
  tm kill-server 2>/dev/null; rm -rf "$T"
}
trap cleanup EXIT INT TERM
LC="$T/lc"; mkdir -p "$LC" "$T/home" "$T/bin" "$T/out"
# What every pane gets: a scratch HOME and lifecycle dir, the repo's lib, a fast heartbeat that never nudges.
ENVS="HOME='$T/home' KIJITO_LC_DIR='$LC' KIJITO_LC_LIB='$LIB' HEARTBEAT_POLL=1 HEARTBEAT_QUIET=999999 CLAUDE_CODE_SESSION_ID=apt"
# A stand-in for Claude Code: a program named claude that runs each line typed into it as its own child
# (as the Bash tool does) and records the output. When told to quit, it exits and leaves the pane alive.
cat > "$T/bin/claude" <<'FAKE'
#!/usr/bin/env bash
out=$1
echo "fake claude ready"
while IFS= read -r line; do
  [ "$line" = quit-fake-claude ] && exit 0
  bash -c "$line" >> "$out" 2>&1; echo "[rc=$?]" >> "$out"
done
FAKE
chmod +x "$T/bin/claude"
# The same stand-in under a name that is not claude (Claude Code's own binary can be named for its version,
# or run through a renamed wrapper), exporting what Claude Code exports to the commands it runs:
# CLAUDECODE=1 and CLAUDE_PID, its own pid.
sed 's/^out=\$1$/export CLAUDECODE=1 CLAUDE_PID=$$; out=$1/' "$T/bin/claude" > "$T/bin/2.1.348"
chmod +x "$T/bin/2.1.348"
# Pane ids of a fresh server start at %0, and a host may run a heartbeat for its own %0..%N (a watchdog is
# found by its pane id alone). Burn ids until the next one is free of host watchdogs, so "a heartbeat
# watches this pane" can only mean ours.
tm new-session -d -s burn -x 120 -y 30 "sleep 600"
for _ in $(seq 1 60); do
  n=$(( $(tm list-panes -a -F '#{pane_id}' | tr -d '%' | sort -n | tail -1) + 1 ))
  pgrep -f "heartbeat-watchdog\.sh %$n\$" >/dev/null 2>&1 || pgrep -f "heartbeat-watchdog\.sh %$((n+1))\$" >/dev/null 2>&1 \
    || pgrep -f "heartbeat-watchdog\.sh %$((n+2))\$" >/dev/null 2>&1 || break
  tm new-window -t burn "sleep 600"
done
tm new-session -d -s agent -x 200 -y 30 "env $ENVS bash -c \"'$T/bin/claude' '$T/out/a.out'; exec sleep 600\""
PA=$(tm list-panes -t agent -F '#{pane_id}' | head -1)
tm new-session -d -s human -x 200 -y 30 "env $ENVS bash --norc -i"
PB=$(tm list-panes -t human -F '#{pane_id}' | head -1)
tm new-session -d -s versioned -x 200 -y 30 "env $ENVS bash -c \"'$T/bin/2.1.348' '$T/out/v.out'; exec sleep 600\""
PV=$(tm list-panes -t versioned -F '#{pane_id}' | head -1)
[ -n "$PA" ] && [ -n "$PB" ] && grn "fixture: agent pane $PA (a stand-in claude) and a plain shell pane $PB" || { red "fixture: no panes"; exit 1; }
sleep 0.5
FAKEPID=$(pgrep -f "^bash $T/bin/claude" | head -1)
[ -n "$FAKEPID" ] && grn "fixture: the stand-in claude runs as pid $FAKEPID" || red "fixture: cannot find the stand-in claude"

# run_in <pane> <outfile> <command>: type the command into the pane and wait for its "[rc=N]" line.
# A stand-in claude's pane records into its own file (a.out, v.out); a plain shell's into <outfile>.
run_in() {
  local pane=$1 f=$2 cmd=$3 i=0 rec=""
  : > "$f"
  [ "$pane" = "$PA" ] && rec="$T/out/a.out"
  [ "$pane" = "$PV" ] && rec="$T/out/v.out"
  if [ -n "$rec" ]; then
    : > "$rec"; tm send-keys -t "$pane" -l -- "$cmd"; tm send-keys -t "$pane" Enter
    while [ "$i" -lt 100 ] && ! grep -q '^\[rc=' "$rec"; do sleep 0.1; i=$((i+1)); done
    cp "$rec" "$f"
  else
    tm send-keys -t "$pane" -l -- "{ $cmd; } > '$f.tmp' 2>&1; echo \"[rc=\$?]\" >> '$f.tmp'; mv '$f.tmp' '$f'"
    tm send-keys -t "$pane" Enter
    while [ "$i" -lt 100 ] && ! grep -q '^\[rc=' "$f" 2>/dev/null; do sleep 0.1; i=$((i+1)); done
  fi
}
rc_of() { sed -n 's/^\[rc=\([0-9]*\)\]$/\1/p' "$1" | tail -1; }
armed() { env -u KIJITO_AUTOCATCHUP TMUX="$SOCK,0,0" KIJITO_LC_DIR="$LC" bash -c ". '$LIB'; lc_is_armed '$1'"; }
hb_pid() { pgrep -f "heartbeat-watchdog\.sh $PA\$" | head -1; }

echo "1. the agent's own session arms its pane, and gets a heartbeat tied to it:"
run_in "$PA" "$T/out/1" "bash '$ARM' on"
[ "$(rc_of "$T/out/1")" = 0 ] && grep -q "AUTONOMY ON (pane $PA)" "$T/out/1" && grn "on from the agent's session arms $PA" || red "on: $(cat "$T/out/1")"
grep -q "Backup heartbeat started for pane $PA" "$T/out/1" && grn "it starts a backup heartbeat and says so" || red "no heartbeat started: $(cat "$T/out/1")"
sleep 0.5; HB=$(hb_pid)
[ -n "$HB" ] && grn "a heartbeat-watchdog for $PA is running (pid $HB)" || red "no heartbeat process for $PA"
grep -q "heartbeat started pane=$PA watch_pid=$FAKEPID" "$LC/lifecycle.log" && grn "it watches the agent's claude (pid $FAKEPID)" \
  || red "heartbeat not tied to the claude: $(grep heartbeat "$LC/lifecycle.log")"
run_in "$PA" "$T/out/1b" "bash '$ARM' on"
grep -q "A backup heartbeat already watches pane $PA" "$T/out/1b" && [ "$(pgrep -f "heartbeat-watchdog\.sh $PA\$" | wc -l | tr -d ' ')" = 1 ] \
  && grn "a second on starts no second heartbeat" || red "second on: $(cat "$T/out/1b")"
armed "$PA" && grn "control: $PA is armed" || red "control: $PA not armed after on"

echo "2. a plain shell in another pane changes nothing without --pane:"
for v in off on done resume; do
  run_in "$PB" "$T/out/2$v" "bash '$ARM' $v"
  rc=$(rc_of "$T/out/2$v")
  if [ "$rc" = 4 ] && grep -q 'nothing changed' "$T/out/2$v" && grep -q "not running a Claude Code session" "$T/out/2$v" \
     && grep -q "^  $PA agent:" "$T/out/2$v" && grep -qF -- "~/.claude/arm-session.sh --pane $PA $v" "$T/out/2$v"; then
    grn "$v from $PB: exit 4, nothing changed, lists $PA and prints ~/.claude/arm-session.sh --pane $PA $v"
  else red "$v from $PB: rc=$rc $(cat "$T/out/2$v")"; fi
done
grep -qF -- '! ~/.claude/arm-session.sh off' "$T/out/2off" && grn "it names the ! form for the agent's own session" || red "no ! form: $(cat "$T/out/2off")"
armed "$PA" && grn "$PA is still armed (the refused off did not touch it)" || red "$PA lost its arming"
[ ! -e "$LC/disarm.$PB" ] && [ ! -e "$LC/arm.$PB" ] && [ ! -e "$LC/done.$PB" ] && grn "and nothing was written for $PB" || red "markers for $PB: $(ls "$LC")"
run_in "$PB" "$T/out/2s" "bash '$ARM' status"
[ "$(rc_of "$T/out/2s")" = 0 ] && grep -q "pane=$PB" "$T/out/2s" && grep -q 'not running a Claude Code session' "$T/out/2s" && grep -q "^  $PA agent:" "$T/out/2s" \
  && grn "status from $PB still answers (exit 0) for $PB, says so, and lists $PA" || red "status from $PB: $(cat "$T/out/2s")"

echo "3. --pane names the pane, and is validated:"
for bad in nonsense %abc '%'; do
  run_in "$PB" "$T/out/3b" "bash '$ARM' --pane '$bad' off"
  [ "$(rc_of "$T/out/3b")" = 2 ] && grep -q 'is not a pane id' "$T/out/3b" && grn "--pane '$bad': refused, exit 2" || red "--pane '$bad': $(cat "$T/out/3b")"
done
run_in "$PB" "$T/out/3m" "bash '$ARM' --pane %99999 off"
[ "$(rc_of "$T/out/3m")" = 2 ] && grep -q 'no pane %99999 on this tmux server' "$T/out/3m" && grep -q "^  $PA agent:" "$T/out/3m" \
  && grn "--pane %99999: no such pane, exit 2, and the armed panes are listed" || red "--pane %99999: $(cat "$T/out/3m")"
run_in "$PB" "$T/out/3n" "bash '$ARM' --pane"
[ "$(rc_of "$T/out/3n")" = 2 ] && grn "--pane with no id: exit 2" || red "--pane alone: $(cat "$T/out/3n")"
run_in "$PB" "$T/out/3s" "bash '$ARM' --pane $PA status"
[ "$(rc_of "$T/out/3s")" = 0 ] && grep -q "pane=$PA (asked from $PB) marker=yes" "$T/out/3s" && grep -q 'heartbeat=yes' "$T/out/3s" \
  && grep -q 'armed (autonomous)' "$T/out/3s" && grn "--pane $PA status from $PB: armed by its marker, heartbeat running" || red "--pane status: $(cat "$T/out/3s")"
run_in "$PB" "$T/out/3o" "bash '$ARM' --pane $PA off"
[ "$(rc_of "$T/out/3o")" = 0 ] && grep -q "AUTONOMY OFF (pane $PA)" "$T/out/3o" && grep -qF -- "arm-session.sh --pane $PA on" "$T/out/3o" \
  && grn "--pane $PA off from $PB: AUTONOMY OFF for $PA, and names --pane $PA on" || red "--pane off: $(cat "$T/out/3o")"
armed "$PA" && red "$PA is still armed after --pane off" || grn "$PA is no longer armed"
run_in "$PA" "$T/out/3c" "KIJITO_SELFCLEAR_DELAY=0.1 KIJITO_MYCTX=/nonexistent bash '$QP' >/dev/null; KIJITO_MYCTX=/nonexistent bash '$SC'"
[ "$(rc_of "$T/out/3c")" = 3 ] && grep -q 'not an armed pane' "$T/out/3c" && grn "$PA's own self-clear now refuses (3), with a fresh QA token" || red "self-clear in $PA: $(cat "$T/out/3c")"
run_in "$PB" "$T/out/3on" "bash '$ARM' --pane $PA on"
[ "$(rc_of "$T/out/3on")" = 0 ] && armed "$PA" && grep -q "already watches pane $PA" "$T/out/3on" \
  && grn "--pane $PA on from $PB re-arms it (and starts no second heartbeat)" || red "--pane on: $(cat "$T/out/3on")"
run_in "$PB" "$T/out/3own" "bash '$ARM' --pane $PB on"
[ "$(rc_of "$T/out/3own")" = 0 ] && armed "$PB" && grep -q 'No backup heartbeat was started' "$T/out/3own" \
  && grn "--pane $PB (its own pane) from a plain shell acts, and starts no heartbeat without a claude to tie it to" || red "--pane own: $(cat "$T/out/3own")"
run_in "$PB" "$T/out/3off" "bash '$ARM' --pane $PB off"

echo "4. an inherited CLAUDECODE does not make a plain shell a session:"
run_in "$PB" "$T/out/4" "CLAUDECODE=1 CLAUDE_PID=$FAKEPID bash '$ARM' off"
[ "$(rc_of "$T/out/4")" = 4 ] && grn "CLAUDECODE=1 from a live session that is not an ancestor: still refused (4)" || red "inherited env: $(cat "$T/out/4")"
run_in "$PB" "$T/out/4b" "CLAUDECODE=1 bash '$ARM' status"
grep -q 'not running a Claude Code session' "$T/out/4b" && red "CLAUDECODE=1 with no visible session was judged 'not a session': $(cat "$T/out/4b")" \
  || grn "CLAUDECODE=1 whose session cannot be seen (a sandbox) counts as could-not-tell: it acts as before"

echo "5. the heartbeat ends with the session that started it:"
HB=$(hb_pid)
tm send-keys -t "$PA" -l -- quit-fake-claude; tm send-keys -t "$PA" Enter
i=0; while [ "$i" -lt 60 ] && kill -0 "$HB" 2>/dev/null; do sleep 0.1; i=$((i+1)); done
tm list-panes -a -F '#{pane_id}' | grep -qx -- "$PA" && grn "fixture: pane $PA is still alive after its claude quit" || red "fixture: pane $PA closed"
kill -0 "$HB" 2>/dev/null && red "the heartbeat outlived the claude it watches (pid $HB)" || grn "the heartbeat exited when its claude did"
grep -q "HEARTBEAT_EXIT target_pane=$PA the session that started this heartbeat (pid $FAKEPID) has ended" "$LC/lifecycle.log" \
  && grn "and the lifecycle log says why" || red "no exit line: $(grep HEARTBEAT "$LC/lifecycle.log" | tail -3)"
HB=""

echo "6. a session whose claude is not named claude still counts, through its CLAUDE_PID:"
VPID=$(pgrep -f "^bash $T/bin/2\.1\.348" | head -1)
[ -n "$VPID" ] && [ "$(ps -o comm= -p "$VPID" | sed 's|.*/||')" != claude ] \
  && grn "fixture: the stand-in runs as pid $VPID, and its process is not named claude" || red "fixture: no versioned stand-in"
run_in "$PV" "$T/out/6" "bash '$ARM' on"
[ "$(rc_of "$T/out/6")" = 0 ] && grep -q "AUTONOMY ON (pane $PV)" "$T/out/6" && armed "$PV" \
  && grn "on from it arms $PV (exit 0), as from a claude named claude" || red "on from a versioned claude: $(cat "$T/out/6")"
grep -q "heartbeat started pane=$PV watch_pid=$VPID" "$LC/lifecycle.log" \
  && grn "its heartbeat is tied to CLAUDE_PID ($VPID), the session itself" || red "heartbeat not tied to $VPID: $(grep "pane=$PV" "$LC/lifecycle.log")"
run_in "$PV" "$T/out/6o" "bash '$ARM' off"
[ "$(rc_of "$T/out/6o")" = 0 ] && grep -q "AUTONOMY OFF (pane $PV)" "$T/out/6o" && grn "off from it disarms $PV (exit 0)" || red "off from a versioned claude: $(cat "$T/out/6o")"
# Its heartbeat ends with it (HEARTBEAT_WATCH_PID): never pkill by pane id, a host may watch the same id.
tm send-keys -t "$PV" -l -- quit-fake-claude; tm send-keys -t "$PV" Enter

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
