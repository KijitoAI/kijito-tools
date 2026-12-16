#!/usr/bin/env bash
# `arm-session.sh off` hands back a pane that claude-armed.sh launched, and every gate honours it.
#
# WHY THIS EXISTS. claude-armed.sh starts claude with KIJITO_AUTOCATCHUP=1, which arms the pane by itself,
# and a running session cannot unset its own environment. So `off` in such a pane used to remove the arm
# marker, change nothing, exit 3 "STILL ARMED", and blame settings.json: the only brake left was the
# machine-wide STOP file. Now `off` also writes a per-pane disarm marker (with the same session fingerprint
# the arm marker carries), and lc_is_armed honours it over the environment. It only ever REMOVES arming,
# so the self-clear gates stay as strict as before: armed panes only, a fresh QA token, the STOP switch.
# Also here: `done` / `resume` (the heartbeat's off switch for finished work) leave arming alone.
#
# Everything runs against a PRIVATE tmux server (its own socket under a temp dir, always named with -S).
#
#   bash tests/disarm_launcher_pane_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
LIB="$SD/lifecycle-lib.sh"; ARM="$SD/arm-session.sh"; SC="$SD/self-clear.sh"; QP="$SD/kijito-qa-pass.sh"
HOOK="$SD/session-catchup-hint.sh"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v tmux >/dev/null 2>&1 || { echo "SKIP: no tmux (this test needs a real tmux server)"; exit 0; }

T="$(mktemp -d)"
SOCK="$T/tmux.sock"
tm() { env -u TMUX -u TMUX_PANE tmux -S "$SOCK" "$@"; }       # the private server, and only it
cleanup() { tm kill-server 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT INT TERM
LC="$T/lc"; mkdir -p "$LC" "$T/home" "$T/proj"
tm new-session -d -s disarm -x 120 -y 30 "bash --norc -i"
P=$(tm list-panes -t disarm -F '#{pane_id}' | head -1)
TM="$SOCK,0,0"
[ -n "$P" ] || { echo "FATAL: no pane on the private server"; exit 2; }

# Run a lifecycle script as the pane's own session would: in pane $P, with extra env as leading args.
inpane() {
  env -u WTMUX_PANE -u WTMUX_PID -u KIJITO_AUTOCATCHUP -u KIJITO_ARMED_BY -u CLAUDE_AGENT_TYPE -u CLAUDE_CODE_AGENT \
    TMUX="$TM" TMUX_PANE="$P" HOME="$T/home" KIJITO_LC_DIR="$LC" KIJITO_LC_LIB="$LIB" KIJITO_LC_TEST=1 \
    CLAUDE_CODE_SESSION_ID=dtest KIJITO_SELFCLEAR_DELAY=0.1 KIJITO_SEND_SETTLE=0.1 KIJITO_MYCTX=/nonexistent "$@"
}
LAUNCHER="KIJITO_AUTOCATCHUP=1 KIJITO_ARMED_BY=claude-armed.sh"   # what claude-armed.sh gives its claude
armed() { inpane $LAUNCHER bash -c ". '$LIB'; lc_is_armed '$P'"; }

echo "a pane claude-armed.sh launched (KIJITO_AUTOCATCHUP=1 in its environment):"
armed && grn "control: the environment arms it" || red "control: the launcher environment did not arm the pane"
out=$(inpane $LAUNCHER bash "$ARM" off 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q 'AUTONOMY OFF' <<<"$out" && grn "off succeeds (exit 0, AUTONOMY OFF)" || red "off: rc=$rc $out"
grep -q 'claude-armed.sh' <<<"$out" && grn "it names where KIJITO_AUTOCATCHUP=1 came from (claude-armed.sh)" || red "launcher not named: $out"
grep -qi 'settings.json' <<<"$out" && red "it still blames settings.json in a launcher pane: $out" || grn "it does not blame settings.json"
[ -s "$LC/disarm.$P" ] && grn "a disarm marker was written for the pane" || red "no disarm marker"
armed && red "the pane is STILL armed after off" || grn "the pane is no longer armed, although the environment still says 1"
out=$(inpane $LAUNCHER bash "$ARM" status 2>&1)
grep -q 'disarm=yes' <<<"$out" && grep -q "disarmed by 'arm-session.sh off'" <<<"$out" && ! grep -q 'armed (autonomous)' <<<"$out" \
  && grn "status says disarmed, and how to re-arm" || red "status: $out"

echo "every gate honours it:"
inpane $LAUNCHER bash "$QP" >/dev/null 2>&1
out=$(inpane $LAUNCHER bash "$SC" 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q 'not an armed pane' <<<"$out" && grn "self-clear refuses (3) with a fresh token and KIJITO_AUTOCATCHUP=1" || red "self-clear: rc=$rc $out"
[ -f "$LC/qa-pass.dtest" ] && grn "the refused clear did not consume the token" || red "the token was consumed by a refused clear"
: > "$LC/lifecycle.log"
printf '{"source":"clear","cwd":"%s"}' "$T/proj" | inpane $LAUNCHER CLAUDE_PROJECT_DIR="$T/proj" bash "$HOOK" >/dev/null 2>&1
grep -q 'autosend=skip' "$LC/lifecycle.log" && ! grep -q 'autosend=ARMED' "$LC/lifecycle.log" \
  && grn "the SessionStart hook does not auto-send after a /clear" || red "hook: $(grep HOOK "$LC/lifecycle.log")"
out=$(env -u TMUX TMUX_TMPDIR="$T/none" KIJITO_LC_DIR="$LC" KIJITO_AUTOCATCHUP=1 TMUX="$TM" bash -c ". '$LIB'; lc_is_armed '$P' && echo ARMED || echo NOT")
[ "$out" = NOT ] && grn "the heartbeat's check (lc_is_armed for the pane, env armed) says not armed" || red "heartbeat view: $out"

echo "on lifts it:"
out=$(inpane $LAUNCHER bash "$ARM" on 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -e "$LC/disarm.$P" ] && grn "on re-arms and removes the disarm marker" || red "on: rc=$rc $out"
armed && grn "armed again" || red "not armed after on"
out=$(inpane $LAUNCHER bash "$SC" 2>&1); rc=$?
[ "$rc" = 0 ] && grn "self-clear fires again with the fresh token (the gate discriminates both ways)" || red "self-clear after on: rc=$rc $out"
out=$(inpane $LAUNCHER bash "$SC" 2>&1); rc=$?
[ "$rc" = 5 ] && grn "and the token was consumed: no second clear without a new QA pass" || red "second clear: rc=$rc $out"

echo "renaming the session or moving the pane keeps it disarmed (the marker names the server instance):"
inpane $LAUNCHER bash "$ARM" off >/dev/null 2>&1
tm rename-session -t disarm renamed
armed && red "the disarmed pane RE-ARMED when its session was renamed" || grn "still disarmed after rename-session"
tm new-session -d -s other -x 120 -y 30 "sleep 120"
tm move-window -s renamed:0 -t other:7
[ "$(tm display-message -p -t "$P" '#{session_name}')" = other ] && grn "fixture: the pane now lives in session 'other'" || red "fixture: move-window did not move the pane"
armed && red "the disarmed pane RE-ARMED when it moved to another session" || grn "still disarmed after move-window into another session"

echo "the arm and done markers survive the same moves:"
inpane $LAUNCHER bash "$ARM" on >/dev/null 2>&1
inpane bash "$ARM" done >/dev/null 2>&1
tm rename-session -t other moved
inpane bash -c ". '$LIB'; lc_marker_armed '$P'" && grn "the arm marker still arms after a rename (it used to fail closed)" || red "the arm marker stopped arming after a rename"
inpane bash -c ". '$LIB'; lc_pane_done '$P'" && grn "the done marker still holds after a rename" || red "the done marker stopped holding after a rename"
inpane bash "$ARM" resume >/dev/null 2>&1

echo "a disarm marker from an earlier server instance does not stop a later one:"
inpane $LAUNCHER bash "$ARM" off >/dev/null 2>&1
awk -F= '$1=="server_start"{print "server_start=1"; next} {print}' "$LC/disarm.$P" > "$LC/x" && mv "$LC/x" "$LC/disarm.$P"
armed && grn "a disarm marker from another server instance (a restart) is ignored" || red "a stale disarm marker disarmed a later server's pane"
rm -f "$LC/disarm.$P"

echo "when the disarm marker cannot be written, off refuses and says what works:"
out=$(inpane $LAUNCHER TMUX_PANE=%99999 bash "$ARM" off 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q 'STILL ARMED' <<<"$out" && grn "off refuses (3) where it cannot disarm" || red "dead-pane off: rc=$rc $out"
grep -q 'claude-armed.sh' <<<"$out" && grep -q 'quit this claude session' <<<"$out" && grep -q 'STOP' <<<"$out" \
  && grn "the refusal names the launcher, says to quit that claude, and names the STOP switch" || red "refusal text: $out"
out=$(inpane KIJITO_AUTOCATCHUP=1 TMUX_PANE=%99999 bash "$ARM" off 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q 'settings.json' <<<"$out" && grep -q 'claude-armed.sh (any version' <<<"$out" \
  && grn "without KIJITO_ARMED_BY (a pane launched before it existed) it names claude-armed.sh of any version, or settings.json" \
  || red "env-from-settings refusal: rc=$rc $out"

echo "outside any pane, each verb says what it did not do:"
nomux() { env -u TMUX -u TMUX_PANE -u WTMUX_PANE -u WTMUX_PID HOME="$T/home" KIJITO_LC_DIR="$LC" KIJITO_LC_LIB="$LIB" bash "$ARM" "$@" 2>&1; }
out=$(nomux off); rc=$?
[ "$rc" = 1 ] && grep -q 'nothing to turn off' <<<"$out" && grn "off: nothing is armed outside a pane, nothing to turn off" || red "off outside a pane: rc=$rc $out"
for v in done resume; do
  out=$(nomux "$v"); rc=$?
  [ "$rc" = 1 ] && grep -q "nothing changed" <<<"$out" && ! grep -q 'nothing armed' <<<"$out" && grn "$v outside a pane: nothing changed (not 'nothing armed')" || red "$v outside a pane: rc=$rc $out"
done

echo "a pane armed only by its marker (no environment):"
inpane bash "$ARM" on >/dev/null 2>&1
out=$(inpane bash "$ARM" off 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q 'AUTONOMY OFF' <<<"$out" && ! grep -q 'still set' <<<"$out" && grn "off still succeeds plainly" || red "marker-only off: rc=$rc $out"
inpane bash -c ". '$LIB'; lc_is_armed '$P'" && red "marker-only pane still armed after off" || grn "and the pane is not armed"

echo "done / resume (finished work) leave arming alone:"
inpane bash "$ARM" on >/dev/null 2>&1
out=$(inpane bash "$ARM" done 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q 'WORK DONE' <<<"$out" && [ -s "$LC/done.$P" ] && grn "done writes the done marker" || red "done: rc=$rc $out"
out=$(inpane bash "$ARM" status 2>&1)
grep -q 'done=yes' <<<"$out" && grep -q 'armed (autonomous)' <<<"$out" && grep -q 'work marked done' <<<"$out" \
  && grn "status: still armed, work marked done" || red "status after done: $out"
inpane bash "$QP" >/dev/null 2>&1
out=$(inpane bash "$SC" 2>&1); rc=$?
[ "$rc" = 0 ] && grn "a done pane can still self-clear (done is not a gate)" || red "self-clear on a done pane: rc=$rc $out"
[ ! -e "$LC/done.$P" ] && grn "the self-clear lifted the done marker (the next session keeps the heartbeat)" || red "done survived a self-clear"
inpane bash "$ARM" done >/dev/null 2>&1
out=$(inpane bash "$ARM" resume 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -e "$LC/done.$P" ] && grn "resume removes the done marker" || red "resume: rc=$rc $out"
inpane bash "$ARM" done >/dev/null 2>&1; inpane bash "$ARM" on >/dev/null 2>&1
[ ! -e "$LC/done.$P" ] && grn "on also removes it" || red "on left the done marker"
out=$(inpane bash "$ARM" nonsense 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q 'done|resume' <<<"$out" && grn "usage names done and resume" || red "usage: rc=$rc $out"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
