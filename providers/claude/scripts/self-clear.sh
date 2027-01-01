#!/usr/bin/env bash
# AGENT-INVOKED self-/clear — the agent's FINAL action, only after /kijito-qa-memory passed.
# Hard gates (all must hold): kill-switch off · armed · not-a-subagent · in tmux or wtmux · pane alive ·
# FRESH qa-pass token. Never auto-fired. (There is deliberately no cycle cap or every-N checkpoint —
# see the cycle counter below.)
set -u
# Resolve the shared lib NEXT TO THIS SCRIPT so the repo copy is runnable/testable in place, and
# fall back to the installed location for a stray single-file copy. KIJITO_LC_LIB overrides both.
_kjt_lib="${KIJITO_LC_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lifecycle-lib.sh}"
[ -f "$_kjt_lib" ] || _kjt_lib="$HOME/.claude/lifecycle-lib.sh"
. "$_kjt_lib"
refuse(){ echo "self-clear REFUSED: $1" >&2; lc_log SELFCLEAR_REFUSED "$1"; exit "${2:-3}"; }

lc_stopped && refuse "kill switch present ($KIJITO_LC_STOP) — rm it to re-enable" 9
lc_is_child && refuse "subagent marker set — would clear the PARENT pane" 6
# ⚠️ THE TMUX CHECK MUST PRECEDE THE ARMED CHECK. Outside tmux there is no TMUX_PANE, so lc_is_armed
# falls back to a placeholder and would refuse with "not an armed pane — launch via claude-armed.sh".
# But arming is PANE-KEYED and arm-session.sh itself exits 1 outside tmux, so that refusal would
# point at a remedy which cannot work. It is the familiar shape: COULD-NOT-MEASURE wearing the
# costume of THE-CLAIM-IS-FALSE. Ask the question that can actually be answered first.
# The pane is tmux's ($TMUX_PANE) or wtmux's on native Windows ($WTMUX_PID + $WTMUX_PANE); lifecycle-lib
# speaks both, and everything below uses the id it returns.
PANE=$(lc_self_pane) || refuse "not in tmux or wtmux (TMUX/TMUX_PANE and WTMUX_PID/WTMUX_PANE unset)" 4
case "$PANE" in wtmux-*) ;; *) [ -n "${TMUX:-}" ] || refuse "not in tmux (TMUX unset)" 4 ;; esac
lc_pane_alive "$PANE" || refuse "target pane $PANE no longer exists" 4
lc_is_armed "$PANE" || refuse "not an armed pane — self-clear only runs in autonomous sessions (launch via ~/.claude/claude-armed.sh, or ~/.claude/arm-session.sh on); plain 'claude' is human-managed" 3
# (no pane_current_command gate — unreliable label; send-keys reaches the TTY regardless)

# Require a FRESH /kijito-qa-memory pass for THIS session
tok="$(lc_qa_token)"; ttl="${KIJITO_QA_TTL:-1800}"
[ -f "$tok" ] || refuse "no kijito-qa-memory pass — run /kijito-qa-memory first (it cold-boot-verifies, then records the token)" 5
age=$(( $(lc_now) - $(cat "$tok" 2>/dev/null || echo 0) ))
# A negative age (a token dated in the future: the clock stepped back, or the token was written under a
# skewed clock) is NOT fresh: it would otherwise pass every check below until real time caught up.
[ "$age" -ge 0 ] || refuse "kijito-qa-memory pass is dated in the future (${age}s; the clock moved back?) — re-run /kijito-qa-memory" 5
[ "$age" -le "$ttl" ] || refuse "kijito-qa-memory pass is stale (${age}s > ${ttl}s) — re-run /kijito-qa-memory" 5

# Cycle COUNTER, telemetry only. NOT a gate.
#
# ⛔ THERE IS DELIBERATELY NO CYCLE CAP AND NO EVERY-N HUMAN CHECKPOINT. Both are
# COUNT-based, and a count cannot distinguish a runaway loop from a productive
# day — it measures UPTIME. In practice count gates account for most refusals and
# never catch a loop: they fire hardest on the most productive days, and the cost
# is a degraded session sitting at high context waiting for a human to type rm.
#
# ★ THE REAL GATES ARE ALL ABOVE and none of them is a counter: kill-switch,
# armed pane, not-a-subagent, in-tmux, pane alive, and a FRESH cold-boot-verified
# qa-pass token. Those check a PROPERTY of this clear ("is the handoff good enough
# to survive it?") rather than how many times it has happened before. A thin
# handoff still cannot self-clear, which is the protection that ever mattered.
#
# ⚠️ If a genuine runaway ever needs catching, detect the LOOP, not the count:
# consecutive cycles that land no commits and no memories. Do not reintroduce a
# counter — it is the same defect class as a stranded-mail check that measures
# broadcast frequency instead of neglect.
cf="$(lc_cycle_file)"; cyc=$(( $(cat "$cf" 2>/dev/null || echo 0) + 1 )); echo "$cyc" > "$cf"

# Consume the token (one clear per QA pass) and fire as the LAST action
rm -f "$tok"
# A pane that recycles is working: whatever `arm-session.sh done` said before belongs to the session
# being cleared, and the next one must keep the heartbeat as its backup.
lc_done_clear "$PANE"
delay="${KIJITO_SELFCLEAR_DELAY:-3.0}"

# RECORD THE CONTEXT LEVEL WE RECYCLED AT. OBSERVABILITY, NOT A GATE.
# ⛔ THE RULE IS NUMERIC, SO RECORD THE NUMBER. Without it `lifecycle.log` can say THAT a pane
# recycled and WHEN, but not whether it went at 20% or 78% — so "do panes actually recycle near
# the target?" is unanswerable, including retrospectively. You could not spot a pane looping at
# 15%, nor one running to 80% and doing its worst work in the tail.
#
# ⛔ AND IT IS DELIBERATELY NOT A GATE, which is the more important half. The obvious version —
# "refuse to self-clear when context is UNMEASURABLE" — makes jq, $CLAUDE_CODE_SESSION_ID and a
# readable transcript into three new halt conditions for every autonomous loop. That is a
# STRICTLY LARGER outage than the risk it removes. ★ The blast radius a new gate on this path may
# have is "can stop ONE cycle"; that one is "can stop EVERY cycle on EVERY machine".
#
# ✅ WHY THE NUMBER IS THE RIGHT ONE: myctx inside a SUBAGENT reports the PARENT's context (a real
# number about the wrong subject), so this would be worse than useless if this script ran in a
# different session context than the pane's agent. The shell this script runs in resolves the
# same CLAUDE_CODE_SESSION_ID as the pane's agent, and myctx there agrees with the agent's own live
# counter to within the tokens spent between the two reads. ⚠️ A WRONG number in an audit log is
# worse than an absent one, so if this ever moves to a different execution context, RE-MEASURE that
# agreement before trusting the field.
ctx="UNMEASURABLE"
# KIJITO_MYCTX exists so the SUCCESS branch is testable. Without it a test can only ever exercise
# the failure path (a fixture session has no transcript), and a branch that is only ever tested in
# the direction it fails is not tested — the exact defect that let lc_pane_alive return TRUE for
# every input.
_myctx="${KIJITO_MYCTX:-$HOME/.claude/myctx.sh}"
if [ -x "$_myctx" ]; then
  _m=$("$_myctx" 2>/dev/null) && case "$_m" in
    *%*) ctx=$(printf '%s' "$_m" | sed -n 's/.*= *\([0-9.]*%\).*/\1/p'); [ -n "$ctx" ] || ctx="UNPARSED" ;;
  esac
  # ⛔ AN ASSUMED WINDOW GETS BOTH FIGURES. When nothing recorded the window, myctx divides by an assumed
  # 1M and adds the 200k reading, and the snippet tells the agent to act on the 200k one. Logging only the
  # first would record a pane that recycled at 75% as one that went at 15%: a wrong number in the audit log.
  case "$ctx" in
    *%) case "$_m" in
          *ASSUMED*"on a 200k window this is "*)
            _a=$(printf '%s' "$_m" | sed -n 's/.*on a 200k window this is \([0-9.]*%\).*/\1/p')
            ctx="$ctx(window-assumed-1M;${_a:-unparsed}@200k)" ;;
          *ASSUMED*) ctx="$ctx(window-assumed-1M;over-200k-tokens)" ;;
        esac ;;
  esac
fi
lc_log SELFCLEAR_FIRE "cycle=$cyc delay=$delay ctx=$ctx"
( sleep "$delay"
  lc_stopped               && { lc_log SELFCLEAR_ABORT "stop during delay"; exit 0; }
  lc_pane_alive "$PANE" || { lc_log SELFCLEAR_ABORT "pane gone during delay"; exit 0; }
  # ⛔ BRANCH ON DELIVERY. Logging `SELFCLEAR_DONE` unconditionally, with both send-keys calls
  # discarding stderr and nothing reading their status, would write DONE for a REFUSED delivery. An
  # audit log asserting an action that did not occur is the one thing an audit log must never do:
  # gate passes, delivery fails, log says DONE, token is consumed — the loop believes it recycled
  # and did not.
  #
  # ★ THE TWO FAILURES ARE LOGGED SEPARATELY ON PURPOSE: "not typed" and "typed but not submitted"
  # are different states with different causes, and the second is a real failure of
  # session-autosend. Collapsing them would hide the one the settle-sleep below addresses.
  if lc_send_text "$PANE" "/clear"; then
    # Same paste-buffer race that broke session-autosend — an Enter arriving inside the TUI's ingest
    # burst is taken as a newline rather than as submit. "/clear" is short and rarely hits it, so
    # this gap is hardening rather than a repair; the cost of failing here is the same dead loop.
    # ⛔ NO RETRY LOOP, DELIBERATELY — THE OPPOSITE CHOICE FROM session-autosend. There a second
    # Enter is free. Here a second "/clear" would land in the session the first already cleared,
    # wiping the auto-resume prompt the SessionStart hook had just injected — stopping the loop by
    # way of the very mechanism meant to protect it. Fire once.
    sleep "${KIJITO_SEND_SETTLE:-1.2}"
    if lc_send_enter "$PANE"; then
      lc_log SELFCLEAR_DONE "cycle=$cyc"
    else
      lc_log SELFCLEAR_FAILED "cycle=$cyc Enter refused pane=$PANE — /clear typed, NOT submitted"
    fi
  else
    lc_log SELFCLEAR_FAILED "cycle=$cyc send-keys refused pane=$PANE — NOT cleared"
  fi
) >/dev/null 2>&1 &
echo "self-clear scheduled (cycle $cyc, uncapped): /clear → $PANE in ${delay}s. This MUST be your FINAL action — stop now; SessionStart re-catches-up and resumes the preloaded work."
exit 0
