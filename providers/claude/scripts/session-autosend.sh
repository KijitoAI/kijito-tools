#!/usr/bin/env bash
# Delayed self-send of the catch-up prompt INTO a tmux pane → instigates the first turn.
# Called (detached, via nohup &) by the SessionStart hook ONLY when the pane is armed + in tmux.
# Args: $1 = target pane id (lc_self_pane: tmux "%N", or wtmux "wtmux-<PID>-<PANE>" on native Windows). Fixed-delay approach.
#       $2 = the SessionStart source (startup|clear|compact; optional). On `compact` the prompt says to measure now
#            and recycle only at or past the target (your own KIJITO_AUTOCATCHUP_PROMPT is sent as is).
# Needs Kijito: OPTIONAL — set KIJITO_AUTOCATCHUP_PROMPT for your own text, or KIJITO_MODE=off for a
#   generic (non-Kijito) default prompt.
set -u
# Resolve the shared lib NEXT TO THIS SCRIPT so the repo copy is runnable/testable in place, and
# fall back to the installed location for a stray single-file copy. KIJITO_LC_LIB overrides both.
_kjt_lib="${KIJITO_LC_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lifecycle-lib.sh}"
[ -f "$_kjt_lib" ] || _kjt_lib="$HOME/.claude/lifecycle-lib.sh"
. "$_kjt_lib"
pane="${1:?target pane required}"
src="${2:-}"
# The multiplexer that owns the pane must exist; lifecycle-lib routes every call by the id's shape.
if _lc_wt_valid "$pane"; then command -v wtmux >/dev/null 2>&1 || exit 0
else command -v tmux >/dev/null 2>&1 || exit 0; fi
lc_stopped && { lc_log AUTOSEND_SKIP "kill switch"; exit 0; }

if [ -n "${KIJITO_AUTOCATCHUP_PROMPT:-}" ]; then
  prompt="$KIJITO_AUTOCATCHUP_PROMPT"
elif [ "${KIJITO_MODE:-on}" = "off" ]; then
  # standalone (no Kijito): catch up against whatever notes/handoff you keep
  prompt="Catch up on this project's context and any handoff / next-steps notes from the prior session, then CONTINUE the active work to its DONE-WHEN without waiting for further instruction. If there's no active work, report ready."
else
  # Invoke the packaged catch-up routine (~/.claude/skills/kijito-start) by name — prose-invoked
  # rather than send-keys'ing a literal "/kijito-start" (the TUI slash-autocomplete menu is an
  # extra failure mode this path doesn't need). The skill covers catch-up + inbox-arm + new-persona
  # setup; the trailing directive carries the autonomous-resume mandate.
  # ⛔ "ARM THE INBOX" ONLY WHERE ONE IS SET UP. Setting the inbox up is the person's one-time step (the start
  # script needs the monitor and a key file, and the loop's allow list leaves it to prompt), so this prompt must
  # not send an unattended pane to do it: the pane would stop on a permission menu nobody answers.
  prompt="Run the kijito-start skill (Skill: kijito-start) and follow it fully — catch up deeply on memory, arm the inbox if it is set up (if it is not, never set it up yourself: say 'inbox not set up' in your report and carry on), and if this is a brand-new project with no persona yet, set that up per CLAUDE.md. Then, if the current-state / next-steps pointer shows ACTIVE WORK in progress, CONTINUE it autonomously without waiting for further instruction — work to its DONE-WHEN criteria, stopping only for a genuine gate. If there is no active work to resume, report ready."
fi
# A compaction on an armed pane: measure now, and recycle only at or past the target. It used to say "compacted
# before a measured self-clear: ... at the next clean boundary, run ... self-clear.sh", which is wrong after an idle
# compaction or a 1M model's default compaction near 400K, and argued with the snippet's 60% rule (right after a
# compaction myctx.sh reads a few percent; the fifth cold eval, 2026-12-16). The hook's catch-up text says the
# same; the prompt says it too, because it is what the agent acts on first.
if [ "$src" = compact ] && [ -z "${KIJITO_AUTOCATCHUP_PROMPT:-}" ]; then
  if [ "${KIJITO_MODE:-on}" = "off" ]; then
    prompt="$prompt This pane's context was just compacted: measure now with ~/.claude/myctx.sh, and only if the figure is at or past the self-clear target (about 60%), at the next clean boundary write your handoff, record the pass (~/.claude/kijito-qa-pass.sh) and run ~/.claude/self-clear.sh; under it, carry on with the work."
  else
    prompt="$prompt This pane's context was just compacted: measure now with ~/.claude/myctx.sh, and only if the figure is at or past the self-clear target (about 60%), at the next clean boundary run the memory pass (kijito-qa-memory skill) and then ~/.claude/self-clear.sh; under it, carry on with the work."
  fi
fi

delay="${KIJITO_AUTOCATCHUP_DELAY:-4.0}"     # seconds for the TUI to become input-ready
sleep "$delay"
lc_stopped             && { lc_log AUTOSEND_ABORT "stop appeared"; exit 0; }
lc_pane_alive "$pane"  || { lc_log AUTOSEND_ABORT "pane gone"; exit 0; }
# NOTE: do NOT gate on pane_current_command — it's unreliable (reports "bash" for a wrapped
# claude, the version for an exec'd one). send-keys reaches the pane's TTY (claude) regardless.
lc_send_text "$pane" "$prompt"

# ⛔ THE ENTER NEEDS A GAP AFTER THE TEXT, AND WITHOUT ONE THE WHOLE AUTONOMOUS LOOP SILENTLY DIES.
# Sent back-to-back, the injected start prompt is entered into the input but remains unsent. The TUI is
# an Ink app that
# buffers a fast burst of characters as a PASTE, and an Enter arriving inside that burst is taken as
# a NEWLINE IN THE BUFFER rather than as submit. The prompt then sits in the input box, complete and
# unsent, forever.
#
# ★ WHY THIS IS THE WORST POSSIBLE PLACE FOR A SILENT FAILURE: this send is the ONLY thing that
# restarts work after a /clear. A self-clear with a broken re-send does not degrade the loop, it
# ENDS it — and it ends it in the state that looks most like success, because /clear ran, the pane
# is alive, and the prompt is visibly right there on screen.
settle="${KIJITO_SEND_SETTLE:-1.2}"          # let the TUI finish ingesting the paste
sleep "$settle"

# ⚠️ AND SENDING ENTER IS NOT THE SAME AS HAVING SENT THE PROMPT, so verify rather than hope.
# After a successful submit the input box is empty and the text has moved up into the transcript, so
# the prompt's TAIL disappears from the BOTTOM few lines. If it is still down there, the Enter did
# not take — retry a bounded number of times rather than leaving the loop dead.
#
# The probe is the prompt's LAST 40 characters: the tail is what remains visible in a wrapped input
# box, and matching a fixed string with -F avoids any regex metacharacter in the prompt.
probe=$(printf '%s' "$prompt" | tail -c 40)
sent=0
for _try in 1 2 3; do
  lc_send_enter "$pane"
  sleep 1.5
  if ! lc_capture "$pane" | tail -6 | grep -qF -- "$probe"; then
    sent=1; break
  fi
  lc_log AUTOSEND_RETRY "enter did not submit (attempt $_try)"
done

if [ "$sent" = 1 ]; then
  lc_log AUTOSEND_FIRE "delay=$delay settle=$settle"
else
  # ⚠️ UNCONFIRMED, NOT FAILED — the same distinction as BLOCKED vs FAIL. The probe reads the BOTTOM of the pane, so it can only observe that
  # the prompt's tail is still down there. That is strong evidence in the real TUI (a submitted
  # message scrolls up and the input box empties) but it is not proof: any host whose display keeps
  # the text visible at the bottom — a plain shell echoing input, a narrow pane, an unusual theme —
  # produces a false negative on a delivery that actually worked.
  # ⇒ Say what was observed, never more. Claiming "the loop is NOT running" when the loop may be
  # perfectly fine is exactly the wrong-diagnosis-costs-more failure this log exists to
  # avoid; a confident wrong log entry sends the next reader hunting the wrong thing.
  lc_log AUTOSEND_UNCONFIRMED "sent 3 Enters; prompt tail still visible at the bottom of the pane — delivery NOT confirmed (it may still have worked; check the pane before acting)"
fi
exit 0
