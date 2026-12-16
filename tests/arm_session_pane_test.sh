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
#   5. a Claude Code session never arms ANOTHER pane (`--pane <other> on` exits 5, nothing armed); it may still
#      stop one (`--pane <other> off|done`), and lifecycle.log names the caller's pane and the target;
#   6. `off` in a session's own pane that was not armed says so, changes nothing, lists the armed panes and
#      exits 6 (it used to print "AUTONOMY OFF" with exit 0 for a pane that never was);
#   7. two tmux servers whose panes have the SAME id each get their own heartbeat: a watchdog's argv names
#      its server's socket, so the first server's %0 watchdog is not taken for the second server's %0
#      (which is also why no pane ids are burned here any more: the host's watchdogs belong to the default
#      server, never to these private ones);
#   8. the heartbeat ends with the session that started it;
#   9. a session whose claude is NOT named claude (a versioned binary, a renamed wrapper) still counts when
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
  [ -n "${LEG:-}" ] && kill "$LEG" 2>/dev/null
  tm kill-server 2>/dev/null
  env -u TMUX -u TMUX_PANE tmux -S "$T/tmux2.sock" kill-server 2>/dev/null
  rm -rf "$T"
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
# Pane ids of a fresh server start at %0, as the host's do. No ids are burned: a watchdog names its server's
# socket in its argv, and the host's watchdogs belong to the default server (section 7).
tm new-session -d -s agent -x 200 -y 30 "env $ENVS bash -c \"'$T/bin/claude' '$T/out/a.out'; exec sleep 600\""
PA=$(tm list-panes -t agent -F '#{pane_id}' | head -1)
tm new-session -d -s human -x 200 -y 30 "env $ENVS bash --norc -i"
PB=$(tm list-panes -t human -F '#{pane_id}' | head -1)
tm new-session -d -s versioned -x 200 -y 30 "env $ENVS bash -c \"'$T/bin/2.1.348' '$T/out/v.out'; exec sleep 600\""
PV=$(tm list-panes -t versioned -F '#{pane_id}' | head -1)
tm new-session -d -s agent2 -x 200 -y 30 "env $ENVS bash -c \"'$T/bin/claude' '$T/out/c.out'; exec sleep 600\""
PC=$(tm list-panes -t agent2 -F '#{pane_id}' | head -1)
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
  [ "$pane" = "$PC" ] && rec="$T/out/c.out"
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
# phys <path>: its directory resolved through links, as lc_tmux_socket reports a socket (the path as given
# when its directory does not exist, as the lib does: on a CI runner with no default server, /tmp/tmux-<uid>).
phys() { local d; d=$(cd -P -- "$(dirname -- "$1")" 2>/dev/null && pwd -P) || { printf '%s' "$1"; return; }; printf '%s/%s' "$d" "$(basename -- "$1")"; }
S1=$(phys "$SOCK")
# hb_pids <pane> <socket>: the watchdogs whose argv ends with exactly that pane and that server's socket. A
# watchdog's command substitutions are short-lived copies of it with the same argv, so only a match whose
# parent is not itself a match counts. The needle travels in the environment: in awk's argv it would make
# the awk process itself a match.
hb_pids() {
  ps -A -ww -o pid= -o ppid= -o args= | HB_NEEDLE="heartbeat-watchdog.sh $1 $2" awk '
    { w = ENVIRON["HB_NEEDLE"]; pid = $1; ppid = $2; line = $0; sub(/^ *[0-9]+ +[0-9]+ +/, "", line)
      n = length(line); m = length(w); if (n >= m && substr(line, n - m + 1) == w) hit[pid] = ppid }
    END { for (p in hit) if (!(hit[p] in hit)) print p }'
}
hb_pid() { hb_pids "$PA" "$S1" | head -1; }

echo "1. the agent's own session arms its pane, and gets a heartbeat tied to it:"
run_in "$PA" "$T/out/1" "bash '$ARM' on"
[ "$(rc_of "$T/out/1")" = 0 ] && grep -q "AUTONOMY ON (pane $PA)" "$T/out/1" && grn "on from the agent's session arms $PA" || red "on: $(cat "$T/out/1")"
grep -q "Backup heartbeat started for pane $PA" "$T/out/1" && grn "it starts a backup heartbeat and says so" || red "no heartbeat started: $(cat "$T/out/1")"
sleep 0.5; HB=$(hb_pid)
[ -n "$HB" ] && grn "a heartbeat-watchdog for $PA is running (pid $HB)" || red "no heartbeat process for $PA"
grep -q "heartbeat started pane=$PA socket=$S1 watch_pid=$FAKEPID" "$LC/lifecycle.log" && grn "it watches the agent's claude (pid $FAKEPID), on this server ($S1)" \
  || red "heartbeat not tied to the claude: $(grep heartbeat "$LC/lifecycle.log")"
run_in "$PA" "$T/out/1b" "bash '$ARM' on"
grep -q "A backup heartbeat already watches pane $PA" "$T/out/1b" && [ "$(hb_pids "$PA" "$S1" | grep -c .)" = 1 ] \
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
grep -qi 'by hand\|nohup' "$T/out/3own" && red "it still suggests starting a heartbeat by hand (one not tied to a claude): $(cat "$T/out/3own")" \
  || grn "and it no longer suggests starting one by hand"
run_in "$PB" "$T/out/3off" "bash '$ARM' --pane $PB off"

echo "4. an inherited CLAUDECODE does not make a plain shell a session:"
run_in "$PB" "$T/out/4" "CLAUDECODE=1 CLAUDE_PID=$FAKEPID bash '$ARM' off"
[ "$(rc_of "$T/out/4")" = 4 ] && grn "CLAUDECODE=1 from a live session that is not an ancestor: still refused (4)" || red "inherited env: $(cat "$T/out/4")"
run_in "$PB" "$T/out/4b" "CLAUDECODE=1 bash '$ARM' status"
grep -q 'not running a Claude Code session' "$T/out/4b" && red "CLAUDECODE=1 with no visible session was judged 'not a session': $(cat "$T/out/4b")" \
  || grn "CLAUDECODE=1 whose session cannot be seen (a sandbox) counts as could-not-tell: it acts as before"

echo "5. a Claude Code session never arms ANOTHER pane; it may still stop one, and the log says who did:"
run_in "$PA" "$T/out/5on" "bash '$ARM' --pane $PB on"
[ "$(rc_of "$T/out/5on")" = 5 ] && grep -q "a session never" "$T/out/5on" && grep -q "arms another pane ($PB)" "$T/out/5on" \
  && grep -q 'nothing changed' "$T/out/5on" && grn "--pane $PB on from $PA's session: refused (5), nothing changed" || red "--pane on from a session: $(cat "$T/out/5on")"
armed "$PB" && red "$PB was armed by another pane's session" || grn "$PB is not armed"
grep -q "ARM on REFUSED pane=$PB caller_pane=$PA caller=claude-session" "$LC/lifecycle.log" \
  && grn "lifecycle.log: the refusal names the target ($PB) and the caller's pane ($PA)" || red "no refusal line: $(grep ARM "$LC/lifecycle.log" | tail -3)"
run_in "$PA" "$T/out/5done" "bash '$ARM' --pane $PB done"
[ "$(rc_of "$T/out/5done")" = 0 ] && grep -q "WORK DONE (pane $PB)" "$T/out/5done" \
  && grep -q "ARM done pane=$PB caller_pane=$PA caller=claude-session" "$LC/lifecycle.log" \
  && grn "--pane $PB done from $PA's session: allowed (0), and one log line names both panes" || red "--pane done from a session: $(cat "$T/out/5done")"
run_in "$PA" "$T/out/5off" "bash '$ARM' --pane $PB off"
[ "$(rc_of "$T/out/5off")" = 0 ] && grep -q "AUTONOMY OFF (pane $PB)" "$T/out/5off" \
  && grep -q "ARM off pane=$PB caller_pane=$PA caller=claude-session" "$LC/lifecycle.log" \
  && grn "--pane $PB off from $PA's session: allowed (0), and one log line names both panes" || red "--pane off from a session: $(cat "$T/out/5off")"
run_in "$PA" "$T/out/5s" "bash '$ARM' --pane $PB status"
[ "$(rc_of "$T/out/5s")" = 0 ] && grep -q "pane=$PB (asked from $PA)" "$T/out/5s" && grn "--pane $PB status from a session still answers" || red "--pane status from a session: $(cat "$T/out/5s")"
armed "$PA" && grn "control: $PA itself is still armed" || red "control: $PA lost its arming"

echo "6. 'off' in a pane that was not armed says so, changes nothing and lists the armed panes:"
run_in "$PC" "$T/out/6n" "bash '$ARM' off"
[ "$(rc_of "$T/out/6n")" = 6 ] && grep -q "pane $PC was not armed, so 'off' changed nothing" "$T/out/6n" \
  && grep -q "^  $PA agent:" "$T/out/6n" && grep -qF -- "~/.claude/arm-session.sh --pane $PA off" "$T/out/6n" \
  && ! grep -q 'AUTONOMY OFF' "$T/out/6n" \
  && grn "off in $PC (a session, never armed): exit 6, 'was not armed', lists $PA and the --pane $PA off command" || red "off, never armed: $(cat "$T/out/6n")"
[ ! -e "$LC/disarm.$PC" ] && [ ! -e "$LC/arm.$PC" ] && grn "nothing was written for $PC" || red "markers for $PC: $(ls "$LC")"
armed "$PA" && grn "$PA, the armed pane, is untouched" || red "$PA lost its arming"
run_in "$PC" "$T/out/6on" "KIJITO_HEARTBEAT=0 bash '$ARM' on"; run_in "$PC" "$T/out/6off" "bash '$ARM' off"
[ "$(rc_of "$T/out/6on")" = 0 ] && [ "$(rc_of "$T/out/6off")" = 0 ] && grep -q "AUTONOMY OFF (pane $PC)" "$T/out/6off" \
  && grn "control: off in $PC after on is a real off (exit 0)" || red "on/off in $PC: $(cat "$T/out/6on" "$T/out/6off")"
run_in "$PC" "$T/out/6again" "bash '$ARM' off"
[ "$(rc_of "$T/out/6again")" = 6 ] && grep -q "pane $PC was already off" "$T/out/6again" \
  && grn "a second off: exit 6, 'was already off'" || red "second off: $(cat "$T/out/6again")"
tm send-keys -t "$PC" -l -- quit-fake-claude; tm send-keys -t "$PC" Enter

echo "7. two tmux servers with the SAME pane id each get their own heartbeat:"
SOCK2="$T/tmux2.sock"; LC2="$T/lc2"; mkdir -p "$LC2"
tm2() { env -u TMUX -u TMUX_PANE -u CLAUDECODE -u CLAUDE_PID tmux -S "$SOCK2" "$@"; }
ENVS2="HOME='$T/home' KIJITO_LC_DIR='$LC2' KIJITO_LC_LIB='$LIB' HEARTBEAT_POLL=1 HEARTBEAT_QUIET=999999 CLAUDE_CODE_SESSION_ID=apt2"
tm2 new-session -d -s agent -x 200 -y 30 "env $ENVS2 bash -c \"'$T/bin/claude' '$T/out/s2.out'; exec sleep 600\""
P2=$(tm2 list-panes -t agent -F '#{pane_id}' | head -1)
sleep 0.5
S2=$(phys "$SOCK2")
[ "$P2" = "$PA" ] && grn "fixture: the second server's agent pane is $P2 too" || red "fixture: pane ids differ ($P2 vs $PA)"
[ "$(hb_pids "$PA" "$S1" | grep -c .)" = 1 ] && grn "fixture: a heartbeat watches $PA on the first server" || red "fixture: no heartbeat for $PA on $S1"
run_in2() {  # the second server's stand-in claude
  local f=$1 cmd=$2 i=0
  : > "$T/out/s2.out"; tm2 send-keys -t "$P2" -l -- "$cmd"; tm2 send-keys -t "$P2" Enter
  while [ "$i" -lt 100 ] && ! grep -q '^\[rc=' "$T/out/s2.out"; do sleep 0.1; i=$((i+1)); done
  cp "$T/out/s2.out" "$f"
}
run_in2 "$T/out/7on" "bash '$ARM' on"
[ "$(rc_of "$T/out/7on")" = 0 ] && grep -q "Backup heartbeat started for pane $P2" "$T/out/7on" && ! grep -q 'already watches' "$T/out/7on" \
  && grn "on in the second server's $P2 starts its own heartbeat (the first server's $PA watchdog is not taken for it)" || red "second server on: $(cat "$T/out/7on")"
sleep 0.5
[ "$(hb_pids "$P2" "$S2" | grep -c .)" = 1 ] && [ "$(hb_pids "$PA" "$S1" | grep -c .)" = 1 ] \
  && grn "one watchdog per server, each with its socket in its argv ($S1, $S2)" || red "watchdogs: s1=[$(hb_pids "$PA" "$S1")] s2=[$(hb_pids "$P2" "$S2")]"
run_in2 "$T/out/7on2" "bash '$ARM' on"
grep -q "A backup heartbeat already watches pane $P2" "$T/out/7on2" && [ "$(hb_pids "$P2" "$S2" | grep -c .)" = 1 ] \
  && grn "a second on in the second server finds its own watchdog and starts none" || red "second on, second server: $(cat "$T/out/7on2")"
run_in2 "$T/out/7s" "bash '$ARM' status"
grep -q 'heartbeat=yes' "$T/out/7s" && grn "status in the second server: heartbeat=yes" || red "second server status: $(cat "$T/out/7s")"
# The legacy shape (no socket: a systemd/launchd unit or an older kijito-tools) is the DEFAULT server's pane.
# A harmless stand-in process carries that argv, for a pane id no real server here has.
mkdir -p "$T/legacy"; printf '#!/usr/bin/env bash\nsleep 60\n' > "$T/legacy/heartbeat-watchdog.sh"
bash "$T/legacy/heartbeat-watchdog.sh" %99990 & LEG=$!
sleep 0.3
DEF=$(phys "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/default")
libhb() { env -u TMUX -u TMUX_PANE bash -c ". '$LIB'; lc_heartbeat_running '$1' '$2'"; }
if ! libhb %99990 "$S1" && libhb %99990 "$DEF"; then
  grn "a watchdog started without a socket counts for the default server's pane only"
else red "legacy watchdog: for $S1 $(libhb %99990 "$S1" && echo running || echo not), for the default $(libhb %99990 "$DEF" && echo running || echo not)"; fi
kill "$LEG" 2>/dev/null; wait "$LEG" 2>/dev/null
tm2 send-keys -t "$P2" -l -- quit-fake-claude; tm2 send-keys -t "$P2" Enter

echo "8. the heartbeat ends with the session that started it:"
HB=$(hb_pid)
tm send-keys -t "$PA" -l -- quit-fake-claude; tm send-keys -t "$PA" Enter
i=0; while [ "$i" -lt 60 ] && kill -0 "$HB" 2>/dev/null; do sleep 0.1; i=$((i+1)); done
tm list-panes -a -F '#{pane_id}' | grep -qx -- "$PA" && grn "fixture: pane $PA is still alive after its claude quit" || red "fixture: pane $PA closed"
kill -0 "$HB" 2>/dev/null && red "the heartbeat outlived the claude it watches (pid $HB)" || grn "the heartbeat exited when its claude did"
grep -q "HEARTBEAT_EXIT target_pane=$PA the session that started this heartbeat (pid $FAKEPID) has ended" "$LC/lifecycle.log" \
  && grn "and the lifecycle log says why" || red "no exit line: $(grep HEARTBEAT "$LC/lifecycle.log" | tail -3)"
HB=""

echo "9. a session whose claude is not named claude still counts, through its CLAUDE_PID:"
VPID=$(pgrep -f "^bash $T/bin/2\.1\.348" | head -1)
[ -n "$VPID" ] && [ "$(ps -o comm= -p "$VPID" | sed 's|.*/||')" != claude ] \
  && grn "fixture: the stand-in runs as pid $VPID, and its process is not named claude" || red "fixture: no versioned stand-in"
run_in "$PV" "$T/out/9" "bash '$ARM' on"
[ "$(rc_of "$T/out/9")" = 0 ] && grep -q "AUTONOMY ON (pane $PV)" "$T/out/9" && armed "$PV" \
  && grn "on from it arms $PV (exit 0), as from a claude named claude" || red "on from a versioned claude: $(cat "$T/out/9")"
grep -q "heartbeat started pane=$PV socket=$S1 watch_pid=$VPID" "$LC/lifecycle.log" \
  && grn "its heartbeat is tied to CLAUDE_PID ($VPID), the session itself" || red "heartbeat not tied to $VPID: $(grep "pane=$PV" "$LC/lifecycle.log")"
run_in "$PV" "$T/out/9o" "bash '$ARM' off"
[ "$(rc_of "$T/out/9o")" = 0 ] && grep -q "AUTONOMY OFF (pane $PV)" "$T/out/9o" && grn "off from it disarms $PV (exit 0)" || red "off from a versioned claude: $(cat "$T/out/9o")"
# Its heartbeat ends with it (HEARTBEAT_WATCH_PID): never pkill by pane id, a host may watch the same id.
tm send-keys -t "$PV" -l -- quit-fake-claude; tm send-keys -t "$PV" Enter

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
