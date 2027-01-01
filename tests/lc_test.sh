#!/usr/bin/env bash
# Comprehensive test of the hardened lifecycle scripts. Isolated state; stand-in tmux panes.
# Arming model: per-pane marker (claude-armed.sh) OR KIJITO_AUTOCATCHUP=1. Self-clear uses lc_is_armed.
set -u
unset KIJITO_AUTOCATCHUP 2>/dev/null   # this shell may have it lingering; don't let it pollute tests
LCT="/tmp/lctest.$$"; rm -rf "$LCT"; mkdir -p "$LCT"
export KIJITO_LC_DIR="$LCT" CLAUDE_CODE_SESSION_ID=testsess KIJITO_LC_TEST=1
# ── WHICH COPY IS UNDER TEST ──
# A suite that tests the INSTALLED scripts, never the ones this repo ships, lets the repo pass while
# shipping something else entirely, and makes repo-vs-install drift invisible (it reports red
# against the repo's own tests for a change made only to the install).
# Default is the REPO copy, i.e. the thing that actually ships. Set KIJITO_TEST_TARGET=installed
# to exercise ~/.claude instead (what your machine is really running); tests/drift_test.sh reports
# when the two disagree.
SDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../providers/claude/scripts" && pwd)"
if [ "${KIJITO_TEST_TARGET:-repo}" = "installed" ]; then SDIR="$HOME/.claude"; fi
echo "== target: ${KIJITO_TEST_TARGET:-repo} ($SDIR) =="
LIB="$SDIR/lifecycle-lib.sh"; SC="$SDIR/self-clear.sh"; QP="$SDIR/kijito-qa-pass.sh"; AS="$SDIR/session-autosend.sh"
# The scripts resolve their own lib next to themselves; pin it so a repo run can never silently
# source the installed lib (the exact confusion this block exists to end).
export KIJITO_LC_LIB="$LIB"
pass=0; fail=0
chk(){ if [ "$2" = "$3" ]; then echo "  PASS: $1 (exit $3)"; pass=$((pass+1)); else echo "  FAIL: $1 (want $2 got $3)"; fail=$((fail+1)); fi; }
ok(){ echo "  PASS: $1"; pass=$((pass+1)); }
no(){ echo "  FAIL: $1"; fail=$((fail+1)); }

echo "== syntax =="
for f in "$LIB" "$SC" "$QP" "$AS" ~/.claude/session-catchup-hint.sh ~/.claude/myctx.sh ~/.claude/statusline-context.sh ~/.claude/claude-armed.sh; do
  bash -n "$f" && echo "  ok $(basename "$f")" || no "syntax $(basename "$f")"; done

echo "== self-clear refusals (no tmux) =="
# ⚠️ OUTSIDE TMUX THE ANSWER IS 4, NOT 3. Refusing 3 ("not an armed pane — launch via
# claude-armed.sh") would name a remedy which cannot work, because arming is PANE-KEYED and
# arm-session.sh itself exits 1 outside tmux: could-not-measure wearing the costume of
# the-claim-is-false. The tmux check runs first, so the honest answer outside tmux is 4. The genuine not-armed case is exercised below,
# inside a real pane, where the question can actually be answered.
( unset TMUX TMUX_PANE; bash "$SC" >/dev/null 2>&1 ); chk "no tmux beats not-armed (honest refusal)" 4 $?
( unset TMUX TMUX_PANE; KIJITO_AUTOCATCHUP=1 bash "$SC" >/dev/null 2>&1 ); chk "armed but no-tmux" 4 $?
( unset TMUX TMUX_PANE; touch "$LCT/STOP"; KIJITO_AUTOCATCHUP=1 bash "$SC" >/dev/null 2>&1; r=$?; rm -f "$LCT/STOP"; exit $r ); chk "kill-switch" 9 $?
( unset TMUX TMUX_PANE; CLAUDE_AGENT_TYPE=x KIJITO_AUTOCATCHUP=1 bash "$SC" >/dev/null 2>&1 ); chk "subagent-marker" 6 $?

echo "== stand-in tmux panes (armed via marker) =="
# ⛔ PASS A REAL PANE ID AS TMUX_PANE, NEVER A SESSION NAME. A liveness check that reads the exit code
# of `tmux display-message` (0 even for a nonexistent pane) is satisfied by ANY string — including
# "lc_sc_test". The gate enumerates real pane ids, so a session name is correctly rejected; and
# production passes $TMUX_PANE, which is always a pane id like "%42", never a session name.
# ★ A fixture that feeds the gate a session name could not catch the defect it would be standing on —
# it is the one kind of value that makes a broken gate look correct.
S=lc_sc_test; tmux kill-session -t $S 2>/dev/null; tmux new-session -d -s $S "bash --norc -i"; sleep 0.4
RS=$(tmux display-message -p '#{socket_path}'); TM="$RS,0,0"
P=$(tmux list-panes -t $S -F '#{pane_id}' | head -1)     # the REAL pane id, as production supplies
[ -n "$P" ] || { echo "FATAL: could not resolve a pane id for session $S"; exit 2; }
# ⛔ NOT `touch`. A zero-byte marker is exactly the defect: it cannot prove it belongs to
# THIS session, and pane ids recycle. The fixture must write what production writes, or it tests a
# marker format that no longer arms anything.
KIJITO_LC_DIR="$LCT" bash -c ". '$LIB'; lc_marker_write '$P'" || { echo "FATAL: fixture could not stamp an arm marker"; exit 2; }

# The genuine not-armed refusal, which the no-tmux case above can no longer reach: a REAL live pane
# with no arm marker and no KIJITO_AUTOCATCHUP must refuse 3.
( TMUX="$TM" TMUX_PANE="$P" KIJITO_LC_DIR="$LCT/unarmed" bash "$SC" >/dev/null 2>&1 ); chk "live pane, not armed" 3 $?

# And the liveness gate must refuse too: a well-formed but DEAD pane id must be rejected.
( TMUX="$TM" TMUX_PANE="%99999" KIJITO_AUTOCATCHUP=1 bash "$SC" >/dev/null 2>&1 ); chk "dead pane id refused" 4 $?
( TMUX="$TM" TMUX_PANE="not-a-pane" KIJITO_AUTOCATCHUP=1 bash "$SC" >/dev/null 2>&1 ); chk "malformed pane refused" 4 $?

KIJITO_AUTOCATCHUP=1 TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "armed,tmux,no-token" 5 $?
KIJITO_AUTOCATCHUP=1 bash "$QP" >/dev/null 2>&1   # writes token for testsess
CLAUDE_CODE_SESSION_ID=testsess KIJITO_AUTOCATCHUP=1 KIJITO_SELFCLEAR_DELAY=0.4 TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "armed+token FIRES" 0 $?
sleep 1.0
tmux capture-pane -t $S -p | grep -q "/clear" && ok "/clear delivered to pane" || no "/clear not in pane"
[ -f "$LCT/qa-pass.testsess" ] && no "token NOT consumed" || ok "token consumed"
KIJITO_AUTOCATCHUP=1 TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "no reuse without fresh token" 5 $?

# ── THERE ARE NO CYCLE-CAP OR EVERY-N CHECKPOINT TESTS HERE, DELIBERATELY. DO NOT ADD THEM. ──
# self-clear.sh has no count gates (see its cycle-counter comment): count gates account for most
# refusals and never catch a loop. A count cannot distinguish a runaway loop from a productive day,
# because it measures uptime.
#
# ⚠️ A deliberate removal and a regression look IDENTICAL at the test boundary, so the note lives
# here, next to the assertions, where a reader arriving from a failure will actually be standing.
#
# ⛔ If a genuine runaway ever needs catching, assert the LOOP, not the count: consecutive cycles
# landing no commits and no memories. Do not add a counter assertion back.
#
# What replaces them below is the property that ever did the protecting: a clear requires a FRESH
# cold-boot-verified handoff token, so a thin or stale handoff cannot self-clear.

echo "== self-clear is gated on handoff FRESHNESS, not on a cycle count =="
rm -f "$LCT"/cycles.*
# A STALE token must refuse (exit 5) even though every other gate passes — this is the real backstop.
KIJITO_AUTOCATCHUP=1 bash "$QP" >/dev/null 2>&1
tok_dir="$LCT"; stale=$(( $(date +%s) - 99999 ))
for f in "$tok_dir"/qa-pass.*; do [ -f "$f" ] && echo "$stale" > "$f"; done
KIJITO_AUTOCATCHUP=1 KIJITO_QA_TTL=1800 TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "stale handoff refused" 5 $?
# A token dated in the FUTURE (a backward clock step) has a negative age, which passed `age <= ttl`
# (kijito-tools QA note, OpenCode plan QA-7 L6): it must refuse the same way.
KIJITO_AUTOCATCHUP=1 bash "$QP" >/dev/null 2>&1
future=$(( $(date +%s) + 99999 ))
for f in "$tok_dir"/qa-pass.*; do [ -f "$f" ] && echo "$future" > "$f"; done
KIJITO_AUTOCATCHUP=1 KIJITO_QA_TTL=1800 TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "future-dated handoff refused" 5 $?
# And a FRESH token fires, proving the gate discriminates rather than always refusing (both
# directions — a gate that only ever refuses is not a gate, it is an outage).
KIJITO_AUTOCATCHUP=1 bash "$QP" >/dev/null 2>&1
KIJITO_AUTOCATCHUP=1 KIJITO_QA_TTL=1800 KIJITO_SELFCLEAR_DELAY=0.1 TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "fresh handoff fires" 0 $?

echo "== the cap is GONE: many consecutive cycles are permitted (regression guard on the removal) =="
rm -f "$LCT"/cycles.*
capfail=0
for i in 1 2 3 4 5 6 7; do
  KIJITO_AUTOCATCHUP=1 bash "$QP" >/dev/null 2>&1
  KIJITO_AUTOCATCHUP=1 KIJITO_SELFCLEAR_DELAY=0.05 TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1 || capfail=$?
done
[ "$capfail" -eq 0 ] && ok "7 consecutive cycles all fired (no count gate)" || no "a count gate refused at cycle >=1 (exit $capfail) — the cap was reintroduced"

echo "== pane-keyed cycle persists across sid change (the /clear-rotates-sid fix) =="
rm -f "$LCT"/cycles.*
CLAUDE_CODE_SESSION_ID=sidA TMUX_PANE="$S" bash -c '. '"$LIB"'; echo 3 > "$(lc_cycle_file)"'
v=$(CLAUDE_CODE_SESSION_ID=sidB TMUX_PANE="$S" bash -c '. '"$LIB"'; cat "$(lc_cycle_file)"')
[ "$v" = "3" ] && ok "cycle count survives sid change (pane-keyed)" || no "cycle reset on sid change (got $v)"

echo "== autosend delivers (no pane-usable guard) =="
# ⚠️ TIMING AND TARGET. The sender waits KIJITO_SEND_SETTLE (1.2s) before the Enter and then
# verifies with up to 3 x 1.5s probes, so a shorter wait would check the output file BEFORE delivery
# could possibly have happened — a fixture that fails an implementation which works. Target is a
# real pane id, matching production and the fixtures above.
# ⚠️ In THIS fixture the verify probe necessarily under-reports: a plain interactive shell echoes the
# typed line and leaves it on screen, so the sender will log AUTOSEND_UNCONFIRMED even on a delivery
# that demonstrably worked. That is why the assertion below reads the DELIVERED FILE — the ground
# truth — rather than the sender's own confidence.
S2=lc_as_test; tmux kill-session -t $S2 2>/dev/null
tmux new-session -d -s $S2 "bash --norc -i -c 'echo READY; IFS= read -r l; printf %s \"\$l\" > $LCT/as.out; sleep 30'"; sleep 0.5
P2=$(tmux list-panes -t $S2 -F '#{pane_id}' | head -1)
KIJITO_AUTOCATCHUP_DELAY=0.5 KIJITO_AUTOCATCHUP_PROMPT='AS_TEST_123' bash "$AS" "$P2"; sleep 1.0
grep -qx 'AS_TEST_123' "$LCT/as.out" 2>/dev/null && ok "autosend delivered" || no "autosend delivery"

echo "== kill switch blocks autosend =="
touch "$LCT/STOP"; rm -f "$LCT/as.out"
tmux kill-session -t $S2 2>/dev/null; tmux new-session -d -s $S2 "bash --norc -i -c 'IFS= read -r l; printf %s \"\$l\" > $LCT/as.out; sleep 1'"; sleep 0.3
KIJITO_AUTOCATCHUP_DELAY=0.3 KIJITO_AUTOCATCHUP_PROMPT='SHOULD_NOT_SEND' bash "$AS" "$S2"; sleep 0.6
[ -s "$LCT/as.out" ] && no "autosend fired despite STOP" || ok "STOP blocked autosend"
rm -f "$LCT/STOP"

echo "== arm markers carry PROVENANCE — an inherited marker must not arm a session =="
# ★ THE CASE THAT MATTERS IS THE THIRD ONE. Stale `arm.*` markers accumulate, and an old `arm.%2` can
# match a LIVE UNRELATED pane: markers are never GC'd and tmux pane ids restart at %0
# and recycle, so a fresh session on a low-numbered pane silently inherits an arming performed weeks
# ago by another agent — on the gate that authorises an IRREVERSIBLE /clear. A zero-byte file cannot
# distinguish those cases; a recorded session fingerprint can, and it is re-derived from the live
# tmux server on every read rather than trusted from disk.
_armed() { KIJITO_LC_DIR="$1" bash -c ". '$LIB'; lc_marker_armed '$2'"; }
PROV="$LCT/prov"; mkdir -p "$PROV"

KIJITO_LC_DIR="$PROV" bash -c ". '$LIB'; lc_marker_write '$P'"
_armed "$PROV" "$P" && ok "a marker written for THIS live session arms it" || no "provenance marker did not arm"

: > "$PROV/arm.$P"      # legacy: exists, zero bytes, no provenance
_armed "$PROV" "$P" && no "a LEGACY zero-byte marker still arms (fail-open)" || ok "a legacy zero-byte marker does NOT arm (fail closed)"

# The inheritance case: a well-formed marker for this pane id, stamped against a DIFFERENT tmux server
# instance. Pane ids are never reused within one server, so a recycled id means a restarted server: same
# pane id, but #{start_time} differs, which is precisely what a restart produces.
KIJITO_LC_DIR="$PROV" bash -c ". '$LIB'; lc_marker_write '$P'"
grep -q '^server_start=' "$PROV/arm.$P" && ok "a new marker records the server instance" || no "no server_start in a new marker"
awk -F= '$1=="server_start"{print "server_start=1"; next} {print}' "$PROV/arm.$P" > "$PROV/tmp" && mv "$PROV/tmp" "$PROV/arm.$P"
_armed "$PROV" "$P" && no "an INHERITED marker (recycled pane id) still arms — the hazard is live" \
                    || ok "an inherited marker (another server instance) does NOT arm"
# A marker written by an older release carries only the session fingerprint: it validates as it always
# did, and its own inheritance case (another session instance) still fails closed.
KIJITO_LC_DIR="$PROV" bash -c ". '$LIB'; lc_marker_write '$P'"
grep -v '^server_' "$PROV/arm.$P" > "$PROV/tmp" && mv "$PROV/tmp" "$PROV/arm.$P"
_armed "$PROV" "$P" && ok "an older session-fingerprint marker still arms its own session" || no "an older-format marker stopped arming"
awk -F= '$1=="session_created"{print "session_created=1"; next} {print}' "$PROV/arm.$P" > "$PROV/tmp" && mv "$PROV/tmp" "$PROV/arm.$P"
_armed "$PROV" "$P" && no "an older-format marker with a stale session fingerprint still arms" \
                    || ok "an older-format marker with a stale session fingerprint does NOT arm"

# And a marker for a pane that does not exist can never arm, however well-formed.
KIJITO_LC_DIR="$PROV" bash -c ". '$LIB'; lc_marker_write '%99999'" && no "wrote a marker for a dead pane" || ok "refuses to stamp a marker for a dead pane"
_armed "$PROV" "%99999" && no "a dead pane reads as armed" || ok "a dead pane never arms"
rm -rf "$PROV"

echo "== SELFCLEAR_FIRE records the context level — and NEVER blocks on it =="
# ⛔ OBSERVABILITY, NOT A GATE. The recycle rule is numeric, so the number must be recorded, or "do
# panes recycle near the target?" is unanswerable even in hindsight. But an unmeasurable context must
# NEVER stop a clear: myctx depends on jq, $CLAUDE_CODE_SESSION_ID and a readable transcript, and
# refusing on it would turn all three into halt conditions for every autonomous pane —
# a strictly larger outage than the risk removed. So BOTH directions are asserted here: the number
# is recorded when available, and its ABSENCE still fires.
_mk_ctx_stub() { printf '#!/bin/sh\necho "context: 412345 tok = %s of 1000k   (free: 58.8%%)"\n' "$1" > "$LCT/myctx-stub.sh"; chmod +x "$LCT/myctx-stub.sh"; }
: > "$LCT/lifecycle.log"
_mk_ctx_stub "41.2%"
KIJITO_MYCTX="$LCT/myctx-stub.sh" KIJITO_AUTOCATCHUP=1 bash "$QP" >/dev/null 2>&1
KIJITO_MYCTX="$LCT/myctx-stub.sh" KIJITO_AUTOCATCHUP=1 KIJITO_SELFCLEAR_DELAY=0.05 \
  TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "fires with a measurable context" 0 $?
grep -q 'SELFCLEAR_FIRE .*ctx=41.2%' "$LCT/lifecycle.log" && ok "logs the measured context level" \
  || { no "context level not in the audit log"; grep SELFCLEAR_FIRE "$LCT/lifecycle.log" | tail -1; }

: > "$LCT/lifecycle.log"
printf '#!/bin/sh\nexit 1\n' > "$LCT/myctx-broken.sh"; chmod +x "$LCT/myctx-broken.sh"
KIJITO_AUTOCATCHUP=1 bash "$QP" >/dev/null 2>&1
KIJITO_MYCTX="$LCT/myctx-broken.sh" KIJITO_AUTOCATCHUP=1 KIJITO_SELFCLEAR_DELAY=0.05 \
  TMUX="$TM" TMUX_PANE="$P" bash "$SC" >/dev/null 2>&1; chk "an UNMEASURABLE context does NOT block the clear" 0 $?
grep -q 'SELFCLEAR_FIRE .*ctx=UNMEASURABLE' "$LCT/lifecycle.log" && ok "records the absence honestly" \
  || no "did not record ctx=UNMEASURABLE"

echo "== arm-session.sh 'off' must not report a disarm it cannot deliver =="
# ⛔ REGRESSION GUARD FOR A CONTROL THAT COULD LIE. Arming is an OR of two inputs — the pane marker and
# KIJITO_AUTOCATCHUP=1 in the environment. An `off` that only deleted the marker and printed "AUTONOMY OFF:
# self-clear refused" would leave self-clear permitted where the env var is set, and a human handing a pane
# back would believe the pane was theirs. So off also writes a disarm marker, and refuses where it cannot.
# ★ Both directions, because that is the whole lesson: `off` must SUCCEED when the marker is the only
# input, and REFUSE when it is not. A test of only the refusal would pass against a script that
# always refuses — which is an outage, not a fix.
ARM="$SDIR/arm-session.sh"
# ⛔ NOT A SYNTHETIC PANE ID (`%77777`): `on` correctly refuses to stamp a marker for a pane that does
# not exist, so every assertion below would still PASS while exercising nothing — "marker removed by
# off" would be true because no marker was ever written. A test that passes for the wrong reason is
# worse than a missing one.
# ⇒ use the REAL live pane, in its own state dir so it cannot disturb the fixtures above.
APANE="$P"
LCA="$LCT/armtest"; mkdir -p "$LCA"
_armcheck() { KIJITO_LC_DIR="$LCA" bash -c ". '$LIB'; lc_marker_armed '$APANE'"; }
( env -u KIJITO_AUTOCATCHUP KIJITO_LC_DIR="$LCA" TMUX_PANE="$APANE" bash "$ARM" on >/dev/null 2>&1 )
out=$( env -u KIJITO_AUTOCATCHUP KIJITO_LC_DIR="$LCA" TMUX_PANE="$APANE" bash "$ARM" off 2>&1 ); r=$?
chk "off SUCCEEDS when the marker is the only input" 0 $r
case "$out" in *"AUTONOMY OFF"*) ok "off says AUTONOMY OFF when it is true" ;; *) no "off did not confirm the real disarm" ;; esac
[ -e "$LCA/arm.$APANE" ] && no "marker survived off" || ok "marker removed by off"

# With KIJITO_AUTOCATCHUP=1 in the environment (claude-armed.sh sets it for its claude), `off` disarms the
# pane with a per-pane disarm marker that lc_is_armed honours over the env (tests/disarm_launcher_pane_test.sh
# covers it end to end). It must still REFUSE where it cannot deliver that: a pane that is not live.
( env -u KIJITO_AUTOCATCHUP KIJITO_LC_DIR="$LCA" TMUX_PANE="$APANE" bash "$ARM" on >/dev/null 2>&1 )
out=$( KIJITO_AUTOCATCHUP=1 KIJITO_LC_DIR="$LCA" TMUX_PANE="$APANE" bash "$ARM" off 2>&1 ); r=$?
chk "off DISARMS a live pane even while KIJITO_AUTOCATCHUP=1 is set" 0 $r
[ -e "$LCA/arm.$APANE" ] && no "marker survived off" || ok "off removes the marker"
out=$( KIJITO_AUTOCATCHUP=1 KIJITO_LC_DIR="$LCA" TMUX_PANE="$APANE" bash "$ARM" status 2>&1 )
case "$out" in *"armed (autonomous)"*) no "still armed after off — the disarm did not take" ;; *) ok "not armed after off, env notwithstanding" ;; esac
case "$out" in *marker=*env=*disarm=*) ok "status prints every arming input" ;; *) no "status hides one of the arming inputs" ;; esac
( TMUX="$TM" TMUX_PANE="$APANE" KIJITO_LC_DIR="$LCA" KIJITO_AUTOCATCHUP=1 bash "$SC" >/dev/null 2>&1 ); chk "self-clear refuses the disarmed pane (not armed)" 3 $?
out=$( KIJITO_AUTOCATCHUP=1 KIJITO_LC_DIR="$LCA" TMUX_PANE="%99999" bash "$ARM" off 2>&1 ); r=$?
chk "off REFUSES (3) where it cannot write the disarm marker while KIJITO_AUTOCATCHUP=1 arms" 3 $r
case "$out" in *STOP*) ok "the refusal names the kill switch" ;; *) no "refusal did not name STOP" ;; esac
rm -rf "$LCA"

echo "== audit log =="
[ -s "$LCT/lifecycle.log" ] && ok "log has entries" || no "no audit log"

tmux kill-session -t $S 2>/dev/null; tmux kill-session -t $S2 2>/dev/null; rm -rf "$LCT"
echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" -eq 0 ]
