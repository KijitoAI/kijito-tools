#!/usr/bin/env bash
# Turn THIS session's autonomy on/off via INTERACTION. The agent runs this when the user says
# "enable self-clear" / "go autonomous" (on), or "I'll manage this one" (off). It arms the current
# tmux PANE: self-clear becomes permitted, and post-/clear SessionStarts auto-catch-up + resume.
# Same marker claude-armed.sh uses, so launch-time and interaction-time arming are identical.
#   on | off | status    arm, disarm (also in a pane claude-armed.sh launched), report
#   done | resume        the work is finished: stop / restart the backup heartbeat's idle nudges
# Resolve the shared lib NEXT TO THIS SCRIPT so the repo copy is runnable/testable in place, and
# fall back to the installed location for a stray single-file copy. KIJITO_LC_LIB overrides both.
_kjt_lib="${KIJITO_LC_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lifecycle-lib.sh}"
[ -f "$_kjt_lib" ] || _kjt_lib="$HOME/.claude/lifecycle-lib.sh"
. "$_kjt_lib"
action="${1:-on}"
# A tmux pane, or a wtmux pane on native Windows (see lc_self_pane in lifecycle-lib.sh).
# ⛔ `status` ANSWERS FOR THIS SESSION ONLY, FROM THIS SHELL'S OWN ENVIRONMENT. An agent that cannot
# read $TMUX may read the shared lifecycle.log instead, take ANOTHER session's `tmux=y pane=%0` line
# for its own, and tell the human "you are in tmux" when they are not. So status must give a plain
# answer outside a pane too, exit 0 like every other status, and never consult the log: every
# Claude Code session on the machine writes to that log.
if ! PANE=$(lc_self_pane); then
  if [ "$action" = status ]; then
    echo "in_tmux=no — this session is not running inside tmux or wtmux (its own shell has no TMUX_PANE)."
    echo "not armed (human-managed) — arming needs a tmux or wtmux pane."
    exit 0
  fi
  case "$action" in
    on)          echo "not in tmux or wtmux — autonomy needs a multiplexer pane; nothing armed." ;;
    off)         echo "not in tmux or wtmux — outside a multiplexer pane nothing is armed, so there is nothing to turn off." ;;
    done|resume) echo "not in tmux or wtmux — '$action' marks a multiplexer pane, and this shell is not in one; nothing changed." ;;
    *)           echo "usage: arm-session.sh [on|off|status|done|resume]"; exit 2 ;;
  esac
  exit 1
fi
marker="$KIJITO_LC_DIR/arm.$PANE"
# Where KIJITO_AUTOCATCHUP=1 came from, for the one message that has to name it.
_env_source() {
  if [ "${KIJITO_ARMED_BY:-}" = claude-armed.sh ]; then
    echo "this claude was started by ~/.claude/claude-armed.sh, which sets it for the claude it launches"
  else
    echo "it comes from ~/.claude/claude-armed.sh (any version: older ones do not say so) or from the env block of ~/.claude/settings.json, which arms every session"
  fi
}
case "$action" in
  # The marker carries PROVENANCE (session name + #{session_created}) and is validated against the
  # live tmux server on every read — see lifecycle-lib.sh. A zero-byte touch would arm nothing.
  # `on` also lifts an earlier `off` (the disarm marker) and an earlier `done`: arming is a fresh start.
  on)     if ! lc_marker_write "$PANE"; then
            echo "could not arm: pane $PANE is not a live tmux/wtmux pane (or the multiplexer did not answer). Nothing armed." >&2
            lc_log ARM "on FAILED pane=$PANE — no live pane fingerprint"; exit 1
          fi
          lc_disarm_clear "$PANE"; lc_done_clear "$PANE"
          lc_log ARM "on pane=$PANE"
          echo "AUTONOMY ON (pane $PANE): self-clear permitted; after any /clear this pane auto-catches-up + resumes. Turn off: ~/.claude/arm-session.sh off" ;;
  # ⛔ `off` MUST NOT REPORT SUCCESS IT CANNOT DELIVER. Removing the marker alone disarms NOTHING while
  # KIJITO_AUTOCATCHUP=1 is in this session's environment (claude-armed.sh sets it; so can the env block
  # of settings.json), and a process cannot unset an env var for itself. So `off` removes the marker AND
  # writes a per-pane disarm marker, which every gate honours over both inputs (lc_is_armed). Only when
  # that marker cannot be written does it refuse, loudly, with a non-zero exit, naming what still works.
  off)    rm -f "$marker"
          if lc_disarm_write "$PANE"; then
            lc_log ARM "off pane=$PANE marker_removed disarm_marker_written"
            echo "AUTONOMY OFF (pane $PANE): human-managed; self-clear refused, no auto-send after /clear, no heartbeat nudges. Turn back on: ~/.claude/arm-session.sh on"
            if lc_env_armed; then
              echo "  KIJITO_AUTOCATCHUP=1 is still set in this session's environment ($(_env_source)); this pane's disarm marker overrides it."
            fi
            exit 0
          fi
          lc_log ARM "off pane=$PANE marker_removed disarm_marker_FAILED"
          if lc_env_armed; then
            lc_log ARM "off REFUSED pane=$PANE env=KIJITO_AUTOCATCHUP=1"
            cat >&2 <<EOF
⛔ STILL ARMED — 'off' COULD NOT DISARM PANE $PANE.
   Its arm marker was removed, but KIJITO_AUTOCATCHUP=1 is set in this session's environment
   ($(_env_source)), and a running session cannot unset it. The per-pane disarm marker that overrides
   it could not be written: $PANE did not answer as a live tmux/wtmux pane. self-clear is STILL PERMITTED here.
   To hand this pane back: quit this claude session and start plain 'claude' in its place.
   To stop all autonomous sending and clearing on this machine now:  touch $KIJITO_LC_STOP
   (undo with:                                                       rm -f $KIJITO_LC_STOP )
EOF
            exit 3
          fi
          echo "AUTONOMY OFF (pane $PANE): human-managed; self-clear refused." ;;
  # `done`: the work is finished. The backup heartbeat stops nudging this pane (it would otherwise nudge
  # an idle, finished pane about every 20 minutes, forever). Nothing else changes; `resume` undoes it.
  done)   if ! lc_done_write "$PANE"; then
            echo "could not mark pane $PANE done: it is not a live tmux/wtmux pane (or the multiplexer did not answer). The heartbeat will keep nudging it." >&2
            lc_log ARM "done FAILED pane=$PANE"; exit 1
          fi
          lc_log ARM "done pane=$PANE"
          echo "WORK DONE (pane $PANE): the backup heartbeat stops nudging this idle pane. It stays armed and its inbox stays watched. The heartbeat lifts this when the pane works again (and a self-clear lifts it); to lift it yourself: ~/.claude/arm-session.sh resume" ;;
  resume) lc_done_clear "$PANE"; lc_log ARM "resume pane=$PANE"
          echo "RESUMED (pane $PANE): the backup heartbeat nudges this pane again when it sits idle." ;;
  # status prints EVERY input — a status that reports only the marker gives the wrong answer in
  # both directions on a machine where the env var is set.
  status) m=no; e=no; d=no; w=no
          lc_marker_armed "$PANE" && m=yes
          lc_env_armed && e=yes
          lc_disarmed "$PANE" && d=yes
          lc_pane_done "$PANE" && w=yes
          # ⚠️ "no" has three different causes and only one of them means "you never armed this".
          # Saying which is the difference between a status and a riddle.
          if [ "$m" = no ]; then
            if lc_marker_legacy "$PANE"; then
              m="no (LEGACY marker: written before markers carried provenance, so it cannot prove it
              belongs to THIS session — pane ids recycle. Re-arm with 'arm-session.sh on'.)"
            elif [ -f "$marker" ]; then
              m="no (marker exists but its session fingerprint does NOT match this pane's live tmux
              session — it was left by a DIFFERENT session that had this pane id. Re-arm to claim it.)"
            fi
          fi
          echo "in_tmux=yes pane=$PANE — from this session's own shell, not from any log."
          echo "pane=$PANE marker=$m (arm.$PANE) env=$e (KIJITO_AUTOCATCHUP=${KIJITO_AUTOCATCHUP:-unset}) disarm=$d done=$w"
          if lc_is_armed "$PANE"; then
            echo "armed (autonomous) — armed by: $( [ "$m" = yes ] && printf 'marker '; [ "$e" = yes ] && printf 'env')"
            lc_stopped && echo "…but the kill switch is SET ($KIJITO_LC_STOP) — self-clear will refuse."
            [ "$w" = yes ] && echo "…work marked done: the backup heartbeat does not nudge this pane ('arm-session.sh resume' undoes it)."
          elif [ "$d" = yes ]; then
            echo "not armed (human-managed) — disarmed by 'arm-session.sh off'; 'arm-session.sh on' re-arms it"
          else
            echo "not armed (human-managed)"
          fi
          exit 0 ;;   # status always exits 0 (it REPORTS; it does not assert). Read the text, not $?.
  *)      echo "usage: arm-session.sh [on|off|status|done|resume]"; exit 2 ;;
esac
