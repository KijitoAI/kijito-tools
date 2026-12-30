#!/usr/bin/env bash
# A pane whose work is DONE stops getting heartbeat nudges, and gets them again after `resume`.
#
# WHY THIS EXISTS. The backup heartbeat nudges an armed pane that has been idle for a full quiet window
# (20 minutes at the defaults). An armed pane whose work is finished is idle by definition, so it was
# nudged about every 20 minutes forever, each nudge costing a turn that ends in "nothing to do".
# `arm-session.sh done` (which the nudge itself and the CLAUDE.md snippet tell the agent to run) now stops
# the idle nudges until `arm-session.sh resume` or a re-arm. The deaf-inbox nudge is NOT stopped: a
# finished pane must still hear new mail.
#
# Drives the REAL heartbeat-watchdog.sh against a PRIVATE tmux server (its own socket under a temp dir,
# always named with -S) at test speed (1 s polls, 2 quiet polls). The watchdog is started with an extra
# trailing argument so its command line cannot be mistaken for a host watchdog of the same pane id.
#
#   bash tests/heartbeat_done_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
WD="$SD/heartbeat-watchdog.sh"; ARM="$SD/arm-session.sh"; LIB="$SD/lifecycle-lib.sh"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v tmux >/dev/null 2>&1 || { echo "SKIP: no tmux (this test needs a real tmux server)"; exit 0; }

T="$(mktemp -d)"
SOCK="$T/tmux.sock"; TM="$SOCK,0,0"
tm() { env -u TMUX -u TMUX_PANE tmux -S "$SOCK" "$@"; }       # the private server, and only it
WDPIDS=()
cleanup() {
  for p in "${WDPIDS[@]+"${WDPIDS[@]}"}"; do kill "$p" 2>/dev/null; done
  [ -n "${CONS:-}" ] && kill "$CONS" 2>/dev/null
  tm kill-server 2>/dev/null; rm -rf "$T"
}
trap cleanup EXIT INT TERM
P0="hbdone$$"
LC="$T/lc"; mkdir -p "$LC" "$T/home/.kijito-monitor" "$T/proj" "$T/state"
STREAM="$T/home/.kijito-monitor/$P0.jsonl"
printf '{"event": "armed", "persona": "%s"}\n' "$P0" > "$STREAM"
printf '%s\n' "$P0" > "$T/proj/.kijito_persona"

# The fake armed session: it records every line typed into it and otherwise sits idle. The pane is 20 rows,
# all inside the 40 the watchdog hashes, so output anywhere in it counts as a change.
cat > "$T/agent.sh" <<'AGENT'
#!/usr/bin/env bash
echo "fake agent ready"
while IFS= read -r line; do printf '%s\n' "$line" >> "$1/received"; echo "noted"; done
AGENT
tm new-session -d -s done -x 200 -y 20 -c "$T/proj" "bash '$T/agent.sh' '$T/state'"
PA=$(tm list-panes -t done -F '#{pane_id}' | head -1)
# KIJITO_LC_TEST=1: the test process stands in for the pane's own Claude Code session (arm-session.sh
# otherwise refuses a caller it can measure is not one; tests/arm_session_pane_test.sh covers that).
inpane() { env -u WTMUX_PANE -u WTMUX_PID -u KIJITO_AUTOCATCHUP TMUX="$TM" TMUX_PANE="$PA" HOME="$T/home" KIJITO_LC_DIR="$LC" KIJITO_LC_LIB="$LIB" KIJITO_LC_TEST=1 "$@"; }
nudges() { local n; n=$(grep -c 'Backup heartbeat' "$T/state/received" 2>/dev/null); echo "${n:-0}"; }
wait_for() { local i=0; while [ "$i" -lt "$2" ]; do eval "$1" && return 0; sleep 1; i=$((i+1)); done; return 1; }
start_wd() {
  env -u TMUX_PANE TMUX="$TM" HOME="$T/home" KIJITO_LC_DIR="$LC" KIJITO_AUTOCATCHUP=1 HEARTBEAT_POLL=1 HEARTBEAT_QUIET=2 \
    HEARTBEAT_UNCONSUMED_SECS=2 KIJITO_SEND_SETTLE=0.3 bash "$WD" "$PA" under-test >/dev/null 2>&1 &
  WDPIDS+=("$!")
}

echo "a finished pane is left alone:"
tail -n 0 -F "$STREAM" >/dev/null 2>&1 & CONS=$!       # the inbox is watched: only the idle nudge is in play
out=$(inpane bash "$ARM" done 2>&1); rc=$?
[ "$rc" = 0 ] && grn "arm-session.sh done (exit 0)" || red "done: rc=$rc $out"
start_wd
sleep 9                                                # four-plus quiet windows at test speed
[ "$(nudges)" = 0 ] && grn "no idle nudge reached the done pane in ~9 s (control below shows it would)" || red "a done pane was nudged $(nudges) time(s)"
n=$(grep -c "HEARTBEAT_SKIP target_pane=$PA work marked done" "$LC/lifecycle.log" 2>/dev/null)
[ "$n" = 1 ] && grn "the skip is logged once, not on every poll" || red "skip log lines: $n"

echo "resume brings the nudges back:"
out=$(inpane bash "$ARM" resume 2>&1); rc=$?
[ "$rc" = 0 ] && grn "arm-session.sh resume (exit 0)" || red "resume: rc=$rc $out"
wait_for '[ "$(nudges)" -ge 1 ]' 20 && grn "after resume the idle pane is nudged again (the control)" || red "no nudge after resume"
grep -q "HEARTBEAT_RESUME target_pane=$PA" "$LC/lifecycle.log" && grn "the resume is logged" || red "no HEARTBEAT_RESUME line"
grep 'Backup heartbeat' "$T/state/received" | head -1 | grep -q 'arm-session.sh done' \
  && grn "the nudge tells a finished agent to run arm-session.sh done" || red "the nudge does not name arm-session.sh done"
grep 'Backup heartbeat' "$T/state/received" | head -1 | grep -q 'about 60% of your window' \
  && grn "the nudge names the self-clear target (about 60%)" || red "the nudge does not name the 60% target"
for p in "${WDPIDS[@]}"; do kill "$p" 2>/dev/null; done; WDPIDS=()

echo "a done pane that starts working again gets its nudges back without resume:"
: > "$T/state/received"
inpane bash "$ARM" done >/dev/null 2>&1
start_wd
sleep 4                                                # the done pane settles: its output is the baseline
[ "$(nudges)" = 0 ] && grn "control: the settled done pane is not nudged" || red "a settled done pane was nudged"
tm send-keys -t "$PA" -l -- "new work arrived"; tm send-keys -t "$PA" Enter     # the pane works again
wait_for '[ ! -e "$LC/done.$PA" ]' 15 && grn "its output changed, so the heartbeat lifted the done marker" || red "the done marker outlived new work"
grep -q "HEARTBEAT_RESUME target_pane=$PA the done pane is working again" "$LC/lifecycle.log" \
  && grn "the lift is logged as HEARTBEAT_RESUME" || red "no HEARTBEAT_RESUME for the lift"
wait_for '[ "$(nudges)" -ge 1 ]' 20 && grn "and when it goes idle again it is nudged (the backup is back)" || red "no nudge after the done pane worked again"
for p in "${WDPIDS[@]}"; do kill "$p" 2>/dev/null; done; WDPIDS=()

echo "Claude Code's own idle hint is not work (a settled done pane stays done):"
# Measured 2026-12-30 (river, Mac seat): about 75 minutes after a turn ends, Claude Code repaints its notice
# line in place, adding "new task? /clear to save <N>k tokens" before any notice already there. That repaint
# changed the pane hash, so the done marker lifted and the idle nudges came back about every 80 minutes.
: > "$T/state/received"
inpane bash "$ARM" done >/dev/null 2>&1
resumes_before=$(grep -c "HEARTBEAT_RESUME target_pane=$PA" "$LC/lifecycle.log")
PTY=$(tm display-message -p -t "$PA" '#{pane_tty}')
printf '%40s%s\n' '' '✔ Update installed · /restart to apply' > "$PTY"        # a notice line, drawn right-aligned
start_wd
sleep 4                                                # settles with the notice line as its baseline
printf '\033[1A\r\033[2K%s\n' '  new task? /clear to save 239k toke… · ✔ Update installed · /restart to apply' > "$PTY"
sleep 6
[ -s "$LC/done.$PA" ] && [ "$(grep -c "HEARTBEAT_RESUME target_pane=$PA" "$LC/lifecycle.log")" = "$resumes_before" ] \
  && grn "the idle hint repainting the notice line did not lift the done marker" || red "Claude Code's idle hint lifted the done marker"
[ "$(nudges)" = 0 ] && grn "and the done pane was not nudged" || red "the idle hint led to $(nudges) nudge(s)"
printf '\n' > "$PTY"                                   # step onto a blank row (the capture does not change)
sleep 2
printf '\033[1A\r\033[2K%s\n' '  new task? /clear to save 240k tokens' > "$PTY"   # the hint alone repaints that blank row
sleep 4
[ -s "$LC/done.$PA" ] && grn "the hint on its own line does not lift it either" || red "the bare idle hint lifted the done marker"
printf '%s\n' 'real output from new work' > "$PTY"                               # the control: real output
wait_for '[ ! -e "$LC/done.$PA" ]' 15 && grn "control: real output still lifts the done marker" || red "real output no longer lifts the done marker"
for p in "${WDPIDS[@]}"; do kill "$p" 2>/dev/null; done; WDPIDS=()

echo "marking done AGAIN after a short burst of work starts a fresh baseline:"
# Measured 2026-12-30 (river, Mac seat): a settled done pane woke for mail, worked for a few minutes, ran
# `arm-session.sh done` again and printed its last reply, all between two polls. The watchdog still held the
# FIRST episode's settled baseline, saw the changed screen and lifted the new marker three minutes after it
# was written, so the idle nudge came back. A newer done_at in the marker is a new episode, not new work.
: > "$T/state/received"
inpane bash "$ARM" done >/dev/null 2>&1
resumes_before=$(grep -c "HEARTBEAT_RESUME target_pane=$PA" "$LC/lifecycle.log")
start_wd
sleep 4                                                # the first episode settles
sleep 1                                                # done_at has 1 s resolution: make the new stamp differ
inpane bash "$ARM" done >/dev/null 2>&1                # the agent marks done again ...
printf '%s\n' 'the last reply after done' > "$PTY"     # ... and its final reply lands after the marker
sleep 6
[ -s "$LC/done.$PA" ] && [ "$(grep -c "HEARTBEAT_RESUME target_pane=$PA" "$LC/lifecycle.log")" = "$resumes_before" ] \
  && grn "a fresh done (newer done_at) re-baselines instead of lifting" || red "the watchdog lifted a done marker written after the work it saw"
[ "$(nudges)" = 0 ] && grn "and the re-marked pane was not nudged" || red "the re-marked pane got $(nudges) nudge(s)"
printf '%s\n' 'genuinely new work' > "$PTY"            # the control: output after the new episode settled
wait_for '[ ! -e "$LC/done.$PA" ]' 15 && grn "control: new output after the fresh episode settles still lifts it" || red "new output no longer lifts the re-marked done"
for p in "${WDPIDS[@]}"; do kill "$p" 2>/dev/null; done; WDPIDS=()

echo "a done pane whose inbox goes deaf still gets the deaf-inbox nudge:"
: > "$T/state/received"
inpane bash "$ARM" done >/dev/null 2>&1
resumes_before=$(grep -c "HEARTBEAT_RESUME target_pane=$PA" "$LC/lifecycle.log")
kill "$CONS" 2>/dev/null; wait "$CONS" 2>/dev/null; CONS=""     # the consumer dies (a usage-limit outage)
start_wd
sleep 2
printf '{"event": "new", "id": 1, "persona": "%s"}\n' "$P0" >> "$STREAM"
wait_for 'grep -q "INBOX IS DEAF" "$T/state/received" 2>/dev/null' 25 \
  && grn "the deaf-inbox nudge reaches a done pane" || red "a done pane with a deaf inbox was left deaf"
grep -q 'INBOX IS DEAF' "$T/state/received" 2>/dev/null && grep 'INBOX IS DEAF' "$T/state/received" | head -1 | grep -q 'arm-session.sh resume' \
  && grn "and it says to run arm-session.sh resume if the mail brings new work" || red "deaf nudge does not mention resume"
[ "$(grep -c "HEARTBEAT_RESUME target_pane=$PA" "$LC/lifecycle.log")" = "$resumes_before" ] && [ -s "$LC/done.$PA" ] \
  && grn "the deaf nudge did not log a resume or lift the done marker" || red "a deaf nudge logged HEARTBEAT_RESUME or lifted the marker"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
