#!/usr/bin/env bash
# Turn THIS session's autonomy on/off via INTERACTION. The agent runs this when the user says
# "enable self-clear" / "go autonomous" (on), or "I'll manage this one" (off). It arms the current
# tmux PANE: self-clear becomes permitted, and post-/clear SessionStarts auto-catch-up + resume.
# Same marker claude-armed.sh uses, so launch-time and interaction-time arming are identical.
#   on | off | status    arm, disarm (also in a pane claude-armed.sh launched), report
#   done | resume        the work is finished: stop / restart the backup heartbeat's idle nudges
#   --pane <id>          act on that pane of the current tmux server instead of this shell's own pane
#                        (from a second pane, or a plain terminal: `arm-session.sh --pane %3 off`)
# Exit: 0 done · 1 not in a pane / the pane did not answer · 2 usage or no such pane · 3 `off` could not
# disarm a pane its environment arms · 4 this shell is not a Claude Code session, so it would have acted
# on its own pane rather than an agent's: nothing changed, and the text names the --pane command · 5 a
# Claude Code session asked to arm ANOTHER pane (`--pane <other> on`): refused, nothing changed · 6 `off`
# in a pane that was not armed: nothing changed, and the text lists the armed panes.
# Resolve the shared lib NEXT TO THIS SCRIPT so the repo copy is runnable/testable in place, and
# fall back to the installed location for a stray single-file copy. KIJITO_LC_LIB overrides both.
_kjt_lib="${KIJITO_LC_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lifecycle-lib.sh}"
[ -f "$_kjt_lib" ] || _kjt_lib="$HOME/.claude/lifecycle-lib.sh"
. "$_kjt_lib"
USAGE="usage: arm-session.sh [--pane <pane id>] [on|off|status|done|resume]"
action=""; target=""; target_given=0
while [ $# -gt 0 ]; do
  case "$1" in
    --pane)   [ $# -ge 2 ] || { echo "arm-session: --pane needs a pane id, e.g. --pane %3. Nothing changed." >&2; exit 2; }
              target=$2; target_given=1; shift 2 ;;
    --pane=*) target=${1#*=}; target_given=1; shift ;;
    on|off|status|done|resume)
              [ -z "$action" ] || { echo "$USAGE"; exit 2; }
              action=$1; shift ;;
    *)        echo "$USAGE"; exit 2 ;;
  esac
done
action="${action:-on}"

# The armed panes of this tmux server, and the exact command that acts on one of them, for every message
# that has to say "not this pane".
_armed_list() {  # $1 = the verb the person asked for
  local lines first
  lines=$(lc_armed_panes 2>/dev/null)
  if [ -n "$lines" ]; then
    echo "Armed panes on this tmux server (pane, session:window.pane, command):"
    printf '%s\n' "$lines" | sed 's/^/  /'
    first=${lines%% *}
    echo "To run '$1' for one of them from here:  ~/.claude/arm-session.sh --pane $first $1"
  else
    echo "No pane on this tmux server is armed by an arm marker."
  fi
  echo "Inside the agent's own Claude Code session, the same thing is:  ! ~/.claude/arm-session.sh $1"
}

SELF=$(lc_self_pane 2>/dev/null || true)
OTHER=0          # 1: --pane names a pane that is not this shell's own
NOT_SESSION=0    # 1: no --pane, and this shell is measurably NOT the pane's Claude Code session
if [ "$target_given" = 1 ]; then
  bad=""
  case "$target" in
    %*)      case "${target#%}" in ''|*[!0-9]*) bad=1 ;; esac ;;
    wtmux-*) _lc_wt_valid "$target" || bad=1 ;;
    *)       bad=1 ;;
  esac
  if [ -n "$bad" ]; then
    echo "arm-session: '$target' is not a pane id (a tmux pane id looks like %3: \$TMUX_PANE inside that pane, or tmux list-panes -a -F '#{pane_id}'). Nothing changed." >&2
    exit 2
  fi
  if ! lc_pane_alive "$target"; then
    { echo "arm-session: there is no pane $target on this tmux server. Nothing changed."; _armed_list "$action"; } >&2
    exit 2
  fi
  PANE=$target
  [ "$PANE" = "$SELF" ] || OTHER=1
elif [ -n "$SELF" ]; then
  PANE=$SELF
else
  # A tmux pane, or a wtmux pane on native Windows (see lc_self_pane in lifecycle-lib.sh).
  # ⛔ `status` ANSWERS FOR THIS SESSION ONLY, FROM THIS SHELL'S OWN ENVIRONMENT. An agent that cannot
  # read $TMUX may read the shared lifecycle.log instead, take ANOTHER session's `tmux=y pane=%0` line
  # for its own, and tell the human "you are in tmux" when they are not. So status must give a plain
  # answer outside a pane too, exit 0 like every other status, and never consult the log: every
  # Claude Code session on the machine writes to that log.
  if [ "$action" = status ]; then
    echo "in_tmux=no — this session is not running inside tmux or wtmux (its own shell has no TMUX_PANE)."
    echo "not armed (human-managed) — arming needs a tmux or wtmux pane."
    exit 0
  fi
  case "$action" in
    on)          echo "not in tmux or wtmux — autonomy needs a multiplexer pane; nothing armed." ;;
    off)         echo "not in tmux or wtmux — outside a multiplexer pane nothing is armed, so there is nothing to turn off."
                 _armed_list off ;;
    done|resume) echo "not in tmux or wtmux — '$action' marks a multiplexer pane, and this shell is not in one; nothing changed."
                 _armed_list "$action" ;;
  esac
  exit 1
fi

# ⛔ WITHOUT --pane, ONLY THE PANE'S OWN CLAUDE CODE SESSION MAY ACT ON "THIS PANE". Typed into a second
# pane's plain shell, `off` used to disarm THAT shell's pane, print "AUTONOMY OFF (pane %1)" and exit 0,
# while the agent's pane stayed armed: a control that reports success on the wrong target. Where it is
# measured that this shell is not the pane's session (lc_caller_session = 1), change nothing and name the
# armed panes and the --pane command. "Could not tell" (2) acts as before.
if [ "$OTHER" = 0 ]; then
  lc_caller_session "$PANE"; _cs=$?
  if [ "$_cs" = 1 ] && [ "$target_given" = 0 ]; then
    NOT_SESSION=1
    if [ "$action" != status ]; then
      {
        echo "arm-session: nothing changed. This shell (pane $PANE) is not running a Claude Code session, so '$action'"
        echo "here would act on pane $PANE itself, not on an agent's pane."
        _armed_list "$action"
        echo "To act on this shell's own pane anyway:  ~/.claude/arm-session.sh --pane $PANE $action"
      } >&2
      lc_log ARM "$action REFUSED pane=$PANE caller=not-a-claude-session"
      exit 4
    fi
  fi
fi
# ⛔ A CLAUDE CODE SESSION NEVER ARMS ANOTHER PANE. With the loop's allow rule an agent runs this script
# without a prompt, and --pane reaches every pane on the server: arming a person's plain `claude` pane would
# turn on the post-/clear autosend there. Nothing legitimate needs it (claude-armed.sh writes its own
# marker; a session arms its own pane without --pane). Stopping a pane (off, done) is the safe direction, so
# it stays allowed from a session, and lifecycle.log records which pane did it to which.
if [ "$OTHER" = 1 ] && [ -n "$SELF" ] && [ "$action" != status ]; then
  lc_caller_session "$SELF"; _cs=$?
  if [ "$_cs" = 0 ]; then
    if [ "$action" = on ]; then
      {
        echo "arm-session: refused, nothing changed. This is the Claude Code session in pane $SELF, and a session never"
        echo "arms another pane ($PANE). Arm a pane from its own session (~/.claude/arm-session.sh on), or launch it"
        echo "with ~/.claude/claude-armed.sh."
      } >&2
      lc_log ARM "on REFUSED pane=$PANE caller_pane=$SELF caller=claude-session (a session never arms another pane)"
      exit 5
    fi
    lc_log ARM "$action pane=$PANE caller_pane=$SELF caller=claude-session (another pane's session)"
  fi
fi
marker="$KIJITO_LC_DIR/arm.$PANE"
_pflag=""; [ "$OTHER" = 1 ] && _pflag=" --pane $PANE"
# Where KIJITO_AUTOCATCHUP=1 came from, for the one message that has to name it.
_env_source() {
  if [ "${KIJITO_ARMED_BY:-}" = claude-armed.sh ]; then
    echo "this claude was started by ~/.claude/claude-armed.sh, which sets it for the claude it launches"
  else
    echo "it comes from ~/.claude/claude-armed.sh (any version: older ones do not say so) or from the env block of ~/.claude/settings.json, which arms every session"
  fi
}
# ── THE BACKUP HEARTBEAT STARTS WITH `on` TOO ───────────────────────────────────────────────────────
# claude-armed.sh starts it with the session; a pane armed mid-session ("go autonomous") used to run with
# none, so nothing recovered it after a usage-limit outage ended its loop. It is started only by the
# pane's OWN session (lc_caller_session found that claude), and it is told that claude's pid
# (HEARTBEAT_WATCH_PID): it exits when that session ends, so it never outlives the claude it watches and
# never types into the shell left behind. tmux only, as in claude-armed.sh. KIJITO_HEARTBEAT=0 opts out.
_heartbeat() {
  local hb _sock
  case "$PANE" in wtmux-*) return 0 ;; esac
  if [ "${KIJITO_HEARTBEAT:-1}" = "0" ]; then echo "  No backup heartbeat: KIJITO_HEARTBEAT=0."; return 0; fi
  _sock=$(lc_tmux_socket "$PANE" 2>/dev/null) || _sock=""
  if lc_heartbeat_running "$PANE" "$_sock"; then echo "  A backup heartbeat already watches pane $PANE."; return 0; fi
  # No "start one by hand" line: a heartbeat started without HEARTBEAT_WATCH_PID outlives the claude it
  # watches, which is exactly what this step was changed to avoid.
  if [ "$OTHER" = 1 ] || [ -z "$LC_CALLER_CLAUDE_PID" ]; then
    echo "  No backup heartbeat was started: it starts only from the pane's own Claude Code session (or with claude-armed.sh)."
    return 0
  fi
  hb="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/heartbeat-watchdog.sh"
  [ -f "$hb" ] || hb="$HOME/.claude/heartbeat-watchdog.sh"
  if [ ! -f "$hb" ]; then echo "  No backup heartbeat: heartbeat-watchdog.sh is not next to this script or in ~/.claude."; return 0; fi
  # The socket goes in its argv, so a watchdog for this server's pane is never taken for another server's.
  HEARTBEAT_WATCH_PID="$LC_CALLER_CLAUDE_PID" nohup bash "$hb" "$PANE" ${_sock:+"$_sock"} </dev/null >/dev/null 2>&1 &
  lc_log ARM "heartbeat started pane=$PANE${_sock:+ socket=$_sock} watch_pid=$LC_CALLER_CLAUDE_PID"
  echo "  Backup heartbeat started for pane $PANE: it nudges the pane when it sits idle (20 minutes at the defaults), and stops when this Claude Code session ends (KIJITO_HEARTBEAT=0 skips it)."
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
          lc_log ARM "on pane=$PANE${_pflag:+ from=${SELF:-outside-tmux}}"
          echo "AUTONOMY ON (pane $PANE): self-clear permitted; after any /clear this pane auto-catches-up + resumes. Turn off: ~/.claude/arm-session.sh${_pflag} off"
          _heartbeat ;;
  # ⛔ `off` MUST NOT REPORT SUCCESS IT CANNOT DELIVER. Removing the marker alone disarms NOTHING while
  # KIJITO_AUTOCATCHUP=1 is in this session's environment (claude-armed.sh sets it; so can the env block
  # of settings.json), and a process cannot unset an env var for itself. So `off` removes the marker AND
  # writes a per-pane disarm marker, which every gate honours over both inputs (lc_is_armed). Only when
  # that marker cannot be written does it refuse, loudly, with a non-zero exit, naming what still works.
  # ⛔ `off` MUST NOT REPORT SUCCESS FOR A PANE THAT WAS NOT ARMED. Asked to "stop the agent", the claude in a
  # SECOND pane runs `off` in its own, unarmed pane: "AUTONOMY OFF" and exit 0 there read as done while the
  # agent's pane stays armed. With no valid marker and no env arming (both measurable for this shell's own
  # pane), say so, change nothing, list the armed panes and exit 6. Another pane's environment cannot be read
  # from here, so `--pane <other> off` still writes its disarm marker.
  off)    if [ "$OTHER" = 0 ] && ! lc_is_armed "$PANE"; then
            rm -f "$marker"                          # a legacy or foreign marker arms nothing; tidy it
            if lc_disarmed "$PANE"; then _was="was already off (an earlier 'arm-session.sh off')"; else _was="was not armed"; fi
            {
              echo "arm-session: pane $PANE $_was, so 'off' changed nothing. If you meant to stop an agent in another pane,"
              echo "name that pane:"
              _armed_list off
            } >&2
            lc_log ARM "off NOT-ARMED pane=$PANE (nothing changed)"
            exit 6
          fi
          rm -f "$marker"
          if lc_disarm_write "$PANE"; then
            lc_log ARM "off pane=$PANE marker_removed disarm_marker_written${_pflag:+ from=${SELF:-outside-tmux}}"
            echo "AUTONOMY OFF (pane $PANE): human-managed; self-clear refused, no auto-send after /clear, no heartbeat nudges. Turn back on: ~/.claude/arm-session.sh${_pflag} on"
            if [ "$OTHER" = 0 ] && lc_env_armed; then
              echo "  KIJITO_AUTOCATCHUP=1 is still set in this session's environment ($(_env_source)); this pane's disarm marker overrides it."
            fi
            exit 0
          fi
          lc_log ARM "off pane=$PANE marker_removed disarm_marker_FAILED"
          if [ "$OTHER" = 1 ]; then
            echo "could not disarm pane $PANE: it did not answer as a live tmux/wtmux pane. Its arm marker was removed; if claude-armed.sh launched it, it is STILL ARMED. The machine-wide brake: touch $KIJITO_LC_STOP" >&2
            exit 1
          fi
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
          echo "WORK DONE (pane $PANE): the backup heartbeat stops nudging this idle pane. It stays armed and its inbox stays watched. The heartbeat lifts this when the pane works again (and a self-clear lifts it); to lift it yourself: ~/.claude/arm-session.sh${_pflag} resume" ;;
  resume) lc_done_clear "$PANE"; lc_log ARM "resume pane=$PANE"
          echo "RESUMED (pane $PANE): the backup heartbeat nudges this pane again when it sits idle." ;;
  # status prints EVERY input — a status that reports only the marker gives the wrong answer in
  # both directions on a machine where the env var is set.
  status) m=no; e=no; d=no; w=no; h=no
          lc_marker_armed "$PANE" && m=yes
          lc_env_armed && e=yes
          lc_disarmed "$PANE" && d=yes
          lc_pane_done "$PANE" && w=yes
          lc_heartbeat_running "$PANE" && h=yes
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
          if [ "$OTHER" = 1 ]; then
            # Another pane's environment cannot be read from here, so its env input is not reported.
            echo "pane=$PANE (asked from ${SELF:-a shell outside tmux}) marker=$m (arm.$PANE) disarm=$d done=$w heartbeat=$h"
            echo "env: not readable from here (KIJITO_AUTOCATCHUP lives in that pane's own claude)."
            if [ "$d" = yes ]; then
              echo "not armed (human-managed) — disarmed by 'arm-session.sh off'; 'arm-session.sh --pane $PANE on' re-arms it"
            elif [ "$m" = yes ]; then
              echo "armed (autonomous) — armed by: marker"
              lc_stopped && echo "…but the kill switch is SET ($KIJITO_LC_STOP) — self-clear will refuse."
              [ "$w" = yes ] && echo "…work marked done: the backup heartbeat does not nudge this pane ('arm-session.sh --pane $PANE resume' undoes it)."
            else
              echo "not armed by a marker (claude-armed.sh and 'arm-session.sh on' always write one; only KIJITO_AUTOCATCHUP=1 in settings.json arms a pane without one)"
            fi
            exit 0
          fi
          echo "in_tmux=yes pane=$PANE — from this session's own shell, not from any log."
          echo "pane=$PANE marker=$m (arm.$PANE) env=$e (KIJITO_AUTOCATCHUP=${KIJITO_AUTOCATCHUP:-unset}) disarm=$d done=$w heartbeat=$h"
          if lc_is_armed "$PANE"; then
            echo "armed (autonomous) — armed by: $( [ "$m" = yes ] && printf 'marker '; [ "$e" = yes ] && printf 'env')"
            lc_stopped && echo "…but the kill switch is SET ($KIJITO_LC_STOP) — self-clear will refuse."
            [ "$w" = yes ] && echo "…work marked done: the backup heartbeat does not nudge this pane ('arm-session.sh resume' undoes it)."
          elif [ "$d" = yes ]; then
            echo "not armed (human-managed) — disarmed by 'arm-session.sh off'; 'arm-session.sh on' re-arms it"
          else
            echo "not armed (human-managed)"
          fi
          if [ "$NOT_SESSION" = 1 ]; then
            echo "Note: this shell is not running a Claude Code session, so the lines above are about pane $PANE itself."
            _armed_list status
          fi
          exit 0 ;;   # status always exits 0 (it REPORTS; it does not assert). Read the text, not $?.
esac
