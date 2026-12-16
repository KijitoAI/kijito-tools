#!/usr/bin/env bash
# Shared helpers for Kijito session-lifecycle scripts. SOURCE this (`. lifecycle-lib.sh`), don't exec.
KIJITO_LC_DIR="${KIJITO_LC_DIR:-$HOME/.claude/.lifecycle}"
mkdir -p "$KIJITO_LC_DIR" 2>/dev/null
KIJITO_LC_LOG="$KIJITO_LC_DIR/lifecycle.log"
KIJITO_LC_STOP="$KIJITO_LC_DIR/STOP"

lc_now() { date +%s; }                                   # epoch (portable BSD/GNU)

lc_log() {                                               # audit log:  action [detail]
  printf '%s sid=%s pane=%s %s %s\n' \
    "$(date '+%Y-%m-%dT%H:%M:%S')" "${CLAUDE_CODE_SESSION_ID:-?}" "$(lc_self_pane 2>/dev/null || echo '?')" "$1" "${2:-}" \
    >> "$KIJITO_LC_LOG" 2>/dev/null
}

lc_stopped() { [ -f "$KIJITO_LC_STOP" ]; }              # kill switch: `touch ~/.claude/.lifecycle/STOP` halts all

# Best-effort subagent guard. A subagent shares the parent's CLAUDE_CODE_SESSION_ID /
# CLAUDE_CODE_CHILD_SESSION / ENTRYPOINT, so there is NO reliable env discriminator today. This only
# trips on FUTURE markers and NEVER false-positives the main session (both are unset now). The real
# protection against a subagent clearing its parent = the consumable QA token + the kill switch.
# (There is no cycle cap; it does not discriminate — see self-clear.sh. Do not cite one as protection.)
lc_is_child() { [ -n "${CLAUDE_AGENT_TYPE:-}" ] || [ -n "${CLAUDE_CODE_AGENT:-}" ]; }

# ── WHICH MULTIPLEXER IS THIS PANE IN: tmux, or wtmux (native Windows) ──────────────────────────
# Everything below speaks in PANE IDS, and a pane id now says which multiplexer owns it:
#   tmux   "%12"                  ($TMUX_PANE; the id tmux itself uses)
#   wtmux  "wtmux-<PID>-<PANE>"   ($WTMUX_PID + $WTMUX_PANE, e.g. wtmux-8812-1.1)
# ⛔ THE wtmux ID MUST CARRY THE SERVER PID. wtmux pane ids ("1.1") restart in every wtmux instance, so
# a marker keyed on "1.1" alone is exactly the recycled-key hazard the fingerprint below exists to stop.
# Measured on wtmux 4.0.3 (native Windows): no list-panes / has-session, and
# `display-message -t` fails even for a live pane — but `capture-pane -p -t PANE` exits 0 for a live
# pane and 1 for a missing one, and `send-keys -t PANE ...` delivers. Those two verbs are all we use.
# Every wtmux call needs MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' under Git Bash, or MSYS rewrites
# "/clear" into "C:/Program Files/Git/clear" before wtmux ever sees it.
# ⚠️ tmux is keyed on $TMUX_PANE ALONE, exactly as arm-session / claude-armed / the log / the cycle file
# always were. self-clear.sh and the SessionStart hook ALSO require $TMUX for a tmux pane and check it
# themselves; folding that into this helper silently changed what every other caller accepted.
lc_self_pane() {                                         # prints THIS process's pane id; 1 = in none
  if [ -n "${TMUX_PANE:-}" ]; then printf '%s\n' "$TMUX_PANE"; return 0; fi
  if [ -n "${WTMUX_PANE:-}" ] && [ -n "${WTMUX_PID:-}" ]; then
    _lc_wt_valid "wtmux-$WTMUX_PID-$WTMUX_PANE" || return 1
    printf 'wtmux-%s-%s\n' "$WTMUX_PID" "$WTMUX_PANE"; return 0
  fi
  return 1
}
# A wtmux id is accepted only in its exact shape: a decimal pid and a dotted-decimal pane. The pane part
# reaches a command line, so nothing else may pass.
_lc_wt_valid() {
  case "$1" in wtmux-*-*) ;; *) return 1 ;; esac
  local r="${1#wtmux-}"; local pid="${r%%-*}" pn="${r#*-}"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  case "$pn" in ''|*[!0-9.]*|.*|*.) return 1 ;; esac
  return 0
}
_lc_wt_pid()  { local r="${1#wtmux-}"; printf '%s' "${r%%-*}"; }
_lc_wt_pane() { local r="${1#wtmux-}"; printf '%s' "${r#*-}"; }
_lc_wtmux()   { MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' wtmux "$@"; }
# A wtmux command addresses the wtmux instance this process runs under; there is no verb to reach
# another one. So an id naming a DIFFERENT server pid cannot be measured from here: fail closed.
_lc_wt_reachable() {
  _lc_wt_valid "$1" || return 1
  command -v wtmux >/dev/null 2>&1 || return 1
  [ "$(_lc_wt_pid "$1")" = "${WTMUX_PID:-}" ]
}
# The start time of a native Windows process, as .NET ticks (UTC). MSYS `ps` cannot see native
# processes, so ask PowerShell. Empty output = could not measure (the caller fails closed).
_lc_proc_start() {
  local ps
  ps=$(command -v powershell.exe 2>/dev/null || command -v pwsh 2>/dev/null) || return 1
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  "$ps" -NoProfile -NonInteractive -Command \
    "(Get-Process -Id $1 -ErrorAction Stop).StartTime.ToUniversalTime().Ticks" 2>/dev/null \
    | tr -d '\r' | awk 'NF { v = $1 } END { if (v ~ /^[0-9]+$/) print v; else exit 1 }'
}
lc_capture() {                                           # $1 = pane id; the pane's text on stdout
  if _lc_wt_valid "${1:-}"; then
    _lc_wt_reachable "$1" || return 1
    _lc_wtmux capture-pane -p -t "$(_lc_wt_pane "$1")" 2>/dev/null
  else
    tmux capture-pane -p -t "$1" 2>/dev/null
  fi
}
# Type TEXT into the pane without submitting it. tmux types it literally (-l). wtmux gets it as ONE
# argument without -l: on a real Windows machine `send-keys -t P "/clear" Enter` works, and `-l` is
# accepted by wtmux 4.0.3 but its effect is unmeasured, so it is not relied on.
lc_send_text() {                                         # $1 = pane id, $2 = text
  if _lc_wt_valid "${1:-}"; then
    _lc_wt_reachable "$1" || return 1
    _lc_wtmux send-keys -t "$(_lc_wt_pane "$1")" "$2" 2>/dev/null
  else
    tmux send-keys -t "$1" -l -- "$2" 2>/dev/null
  fi
}
lc_send_enter() {                                        # $1 = pane id
  if _lc_wt_valid "${1:-}"; then
    _lc_wt_reachable "$1" || return 1
    _lc_wtmux send-keys -t "$(_lc_wt_pane "$1")" Enter 2>/dev/null
  else
    tmux send-keys -t "$1" Enter 2>/dev/null
  fi
}

# ⛔ DO NOT ASK display-message WHETHER A PANE EXISTS. Asking
# `tmux display-message -p -t "$1" '#{session_name}'` and reading its EXIT CODE returns TRUE FOR
# EVERY INPUT, INCLUDING GARBAGE (measured on Linux tmux 3.4 AND macOS tmux 3.6a) — display-message
# EXITS 0 FOR A NONEXISTENT PANE, it simply prints empty fields:
#     $ tmux display-message -p -t %999 'sess=#{session_name}'   ->  "sess="   rc=0
# so `lc_pane_alive %999`, and even `lc_pane_alive nonsense`, would both be TRUE.
#
# ★ Such a check survives if it is only ever exercised against a LIVE pane — the one input incapable
# of exposing it. A control verified solely in the direction it was designed to move is not verified
# at all; the tests assert %999 and "nonsense" FALSE and a real pane TRUE.
#
# ⚠️ BOUNDED HONESTLY: `send-keys` itself refuses on a dead pane, so a dead-pane /clear lands in NO
# pane and could not misfire into a sibling's session on a shared machine. Such a gate is
# decorative, not dangerous — but it must still refuse.
#
# ENUMERATE, DON'T ASK. `list-panes -a` is the authoritative set; `grep -Fqx` matches a whole line
# literally, so `%1` cannot match `%11` and a metacharacter in the argument cannot act as a pattern.
# Portable across BSD and GNU userland.
lc_pane_alive() {
  [ -n "${1:-}" ] || return 1
  # wtmux cannot enumerate; its capture-pane EXIT CODE is the measured liveness answer (0 live, 1 gone).
  if _lc_wt_valid "$1"; then _lc_wt_reachable "$1" && lc_capture "$1" >/dev/null; return; fi
  command -v tmux >/dev/null 2>&1 || return 1
  tmux list-panes -a -F '#{pane_id}' 2>/dev/null | grep -Fqx -- "$1"
}

# A running claude pane reports pane_current_command as its VERSION (e.g. "2.1.190"), NOT
# "claude"/"node". So check "not a bare shell" instead of whitelisting claude.
lc_pane_usable() {
  [ "${KIJITO_LC_TEST:-0}" = "1" ] && return 0          # test-harness escape hatch
  local c; c=$(tmux display-message -p -t "$1" '#{pane_current_command}' 2>/dev/null)
  case "$c" in ""|zsh|bash|sh|-zsh|-bash|-sh|fish|tcsh|dash) return 1 ;; *) return 0 ;; esac
}

# Arming has TWO INDEPENDENT INPUTS, and they are ORed. Keep them as separate named predicates:
# anything that REPORTS on arming, or claims to change it, must be able to say WHICH one is in force.
#   (1) per-pane marker — claude-armed.sh / arm-session.sh drop a file keyed to the pane; the hook
#       (which reliably has TMUX_PANE) reads it. Session-scoped, removable by the agent.
#   (2) KIJITO_AUTOCATCHUP=1 — an env var: claude-armed.sh sets it for the claude it launches, and it
#       can also be set machine-wide in ~/.claude/settings.json. A running process CANNOT unset it for
#       itself.
# ⛔ WHY THE SPLIT EXISTS: while (2) is in force, deleting the marker changes NOTHING. `arm-session.sh
# off` that only deletes the marker and prints "AUTONOMY OFF" is a control that reports success
# without acting, which is worse than one that errors (with KIJITO_AUTOCATCHUP=1 live,
# `lc_is_armed %99999` — a pane that does not exist — returns ARMED).
# So `off` ALSO writes a per-pane disarm marker (lc_disarm_write, below), which lc_is_armed honours
# over both inputs. When that marker cannot be written (the pane is not live), `off` refuses and says
# so; the brakes that always work are quitting that claude, and the kill switch: touch "$KIJITO_LC_DIR/STOP".
# ⛔ A ZERO-BYTE MARKER FILE IS NOT EVIDENCE THAT *YOU* ARMED *THIS* SESSION — AND tmux PANE IDS
# RESTART AT %0 WHEN THE SERVER RESTARTS, AND RECYCLE. Stale `arm.*` markers accumulate (an old
# `arm.%2` can match a LIVE, UNRELATED pane). Markers are never garbage-collected, so without
# provenance a fresh session landing on a low-numbered pane would silently INHERIT an arming
# performed weeks ago by a different agent — and arming gates an IRREVERSIBLE `/clear`.
# ★ THE FIX IS NOT A BETTER KEY, IT IS EVIDENCE IN THE CONTENT. Any key recycles eventually (pane
# ids recycle across server restarts; session NAMES recycle too — kill and recreate reuses the name). So
# the marker records the fingerprint it was written against, and `lc_marker_armed` re-derives it from
# the live tmux server on EVERY read. That is now the SERVER instance (#{pid} #{start_time},
# see _lc_srv_fp below): within one server a pane id is never reused, so a server restart yields a
# different value and the stale marker stops validating, while renaming the session or moving the pane
# does not. Markers from older releases carry the session fingerprint (#{session_created} is immutable
# per session instance) and are still validated that way — no GC required either way.
# ⛔ FAIL CLOSED, DELIBERATELY: no file, an EMPTY (legacy, pre-provenance) file, an unreadable
# fingerprint, a dead pane, or any mismatch ⇒ NOT ARMED. Not-armed is the safe state — an agent that
# wants autonomy re-arms in one second, whereas a falsely-inherited arming gates a one-way wipe.
# ⚠️ UPGRADE NOTE: legacy zero-byte markers therefore stop counting. That is intended, it is the safe
# direction, and `arm-session.sh status` says so explicitly rather than reporting a bare "not armed".
# ⚠️ NOT part of the fingerprint: $CLAUDE_CODE_SESSION_ID. It ROTATES on every /clear, so validating
# against it would disarm the pane at exactly the moment the self-clear loop needs it. It is recorded
# for the audit trail only.
# wtmux has no session_name/session_created (display-message answers them EMPTY), so its fingerprint is
# the wtmux SERVER process and that process's start time: a restarted wtmux gets a new pid or, if the pid
# is reused, a new start time, and either one stops a stale marker validating.
_lc_sess_fp() {                                          # "<session_name> <session_created>"
  if _lc_wt_valid "${1:-}"; then
    local st; _lc_wt_reachable "$1" || return 1
    st=$(_lc_proc_start "$(_lc_wt_pid "$1")") || return 1
    [ -n "$st" ] || return 1
    printf 'wtmux-%s %s\n' "$(_lc_wt_pid "$1")" "$st"; return 0
  fi
  command -v tmux >/dev/null 2>&1 || return 1
  tmux display-message -p -t "$1" '#{session_name} #{session_created}' 2>/dev/null
}

# _lc_srv_fp <pane> -> "<server pid> <server start time>": the multiplexer SERVER INSTANCE that owns the
# pane. Within one tmux server a pane id is never reused, so "pane id + server instance" names one pane
# for its whole life: it survives renaming the session and moving the pane to another session, and a
# server restart (when ids start again at %0) changes it. wtmux's session fingerprint above already IS
# its server instance (pid + start time), so wtmux uses that.
_lc_srv_fp() {
  local fp
  if _lc_wt_valid "${1:-}"; then _lc_sess_fp "$1"; return; fi
  command -v tmux >/dev/null 2>&1 || return 1
  fp=$(tmux display-message -p -t "$1" '#{pid} #{start_time}' 2>/dev/null) || return 1
  case "$fp" in *[!0-9\ ]*|' '*|*' '|'') return 1 ;; esac      # exactly two numbers, or nothing
  case "$fp" in *' '*) printf '%s\n' "$fp" ;; *) return 1 ;; esac
}

# _lc_fp_write <kind> <pane> / _lc_fp_valid <kind> <pane>: a per-pane marker file "<kind>.<pane>" that
# carries the fingerprint of what it was written against, and the check that re-derives it on every read.
# Kinds: "arm" (claude-armed.sh, arm-session.sh on), "disarm" (arm-session.sh off), "done"
# (arm-session.sh done). None of them can be inherited by a later pane that lands on a recycled id.
# ⛔ THE FINGERPRINT IS THE SERVER INSTANCE (server_pid + server_start), NOT THE SESSION. A session
# fingerprint (session name + session_created) changed when the session was renamed or the pane moved
# to another session: a DISARMED pane then silently re-armed through KIJITO_AUTOCATCHUP=1, and an armed
# one silently disarmed. The session fields are still written, for the audit trail and so that a marker
# written by an older release (session fields only) still validates the way it always did.
_lc_fp_write() {                                         # $1 = kind, $2 = pane id (default: this pane)
  local kind="$1" pane="${2:-$(lc_self_pane 2>/dev/null)}" fp sfp at="$1_at"
  [ "$kind" = arm ] && at=armed_at
  [ -n "$pane" ] || return 1
  lc_pane_alive "$pane" || return 1                      # enumerates; display-message alone exits 0 on a dead pane
  fp=$(_lc_sess_fp "$pane") || return 1
  case "$fp" in ''|' ') return 1 ;; esac
  sfp=$(_lc_srv_fp "$pane") || sfp=""                    # unreadable: write the older, session-only shape
  { echo "v=2"; echo "pane=$pane"
    echo "session=${fp% *}"; echo "session_created=${fp##* }"
    [ -n "$sfp" ] && { echo "server_pid=${sfp% *}"; echo "server_start=${sfp##* }"; }
    echo "claude_session=${CLAUDE_CODE_SESSION_ID:-}"; echo "$at=$(lc_now)"
  } > "$KIJITO_LC_DIR/$kind.$pane" 2>/dev/null
}

_lc_fp_valid() {                                         # $1 = kind, $2 = pane id (default: this pane)
  local kind="$1" pane="${2:-$(lc_self_pane 2>/dev/null || echo x)}" f fp want_s want_c want_p want_t
  f="$KIJITO_LC_DIR/$kind.$pane"
  [ -s "$f" ] || return 1                                # missing OR legacy zero-byte → fail closed
  want_p=$(awk -F= '$1=="server_pid"{sub(/^[^=]*=/,"");print}' "$f" 2>/dev/null)
  want_t=$(awk -F= '$1=="server_start"{print $2}' "$f" 2>/dev/null)
  if [ -n "$want_p" ] && [ -n "$want_t" ]; then
    lc_pane_alive "$pane" || return 1
    fp=$(_lc_srv_fp "$pane") || return 1
    [ -n "$fp" ] || return 1
    [ "$want_p" = "${fp% *}" ] && [ "$want_t" = "${fp##* }" ]
    return
  fi
  # A marker from an older release carries only the session fingerprint: validate it the way it always was.
  want_s=$(awk -F= '$1=="session"{sub(/^[^=]*=/,"");print}' "$f" 2>/dev/null)
  want_c=$(awk -F= '$1=="session_created"{print $2}' "$f" 2>/dev/null)
  [ -n "$want_c" ] || return 1
  lc_pane_alive "$pane" || return 1
  fp=$(_lc_sess_fp "$pane") || return 1
  [ -n "$fp" ] || return 1
  [ "$want_c" = "${fp##* }" ] && [ "$want_s" = "${fp% *}" ]
}

lc_marker_write() { _lc_fp_write arm "${1:-}"; }          # $1 = pane id (default: this pane)
lc_marker_armed() { _lc_fp_valid arm "${1:-}"; }

# ── DISARM: `arm-session.sh off` IN A PANE THE ENVIRONMENT ARMS ──────────────────────────────────
# KIJITO_AUTOCATCHUP=1 (input 2 below) is set for the claude that claude-armed.sh launches, or
# machine-wide in the env block of ~/.claude/settings.json, and a running session cannot unset it for
# itself. So `off` also writes a per-pane DISARM marker, and lc_is_armed treats a valid one as "not
# armed" whatever the environment says. It can only ever REMOVE arming, never grant it: every gate that
# asks lc_is_armed (self-clear, the SessionStart autosend, the heartbeat) gets stricter, never looser.
# Same fingerprint rule as the arm marker: a disarm marker left by an EARLIER session on a recycled pane
# id does not validate, so it cannot silently stop a later launch's loop. `arm-session.sh on` and a new
# claude-armed.sh launch remove it.
lc_disarm_write() { _lc_fp_write disarm "${1:-}"; }
lc_disarmed()     { _lc_fp_valid disarm "${1:-}"; }
lc_disarm_clear() { rm -f "$KIJITO_LC_DIR/disarm.${1:-$(lc_self_pane 2>/dev/null || echo x)}" 2>/dev/null; return 0; }

# ── DONE: THE PANE'S WORK IS FINISHED, SO THE BACKUP HEARTBEAT STOPS NUDGING IT ──────────────────
# `arm-session.sh done` writes it; `arm-session.sh resume`, `arm-session.sh on` and a new
# claude-armed.sh launch remove it. Nothing else reads it: the pane stays armed, the inbox stays
# watched, and a self-clear still needs every gate in self-clear.sh. Only the heartbeat's idle nudge
# is skipped (its deaf-inbox nudge is not: a finished pane must still hear new mail).
lc_done_write()   { _lc_fp_write "done" "${1:-}"; }
lc_pane_done()    { _lc_fp_valid "done" "${1:-}"; }
lc_done_clear()   { rm -f "$KIJITO_LC_DIR/done.${1:-$(lc_self_pane 2>/dev/null || echo x)}" 2>/dev/null; return 0; }

lc_marker_legacy() {                                     # exists but carries no provenance
  local f="$KIJITO_LC_DIR/arm.${1:-$(lc_self_pane 2>/dev/null || echo x)}"
  [ -f "$f" ] && [ ! -s "$f" ]
}

# ── NEVER TYPE INTO A MENU ───────────────────────────────────────────────────────────────────────
# Anything that sends keys into a pane (the heartbeat nudge above all) must first ask whether the pane
# is showing an interactive MENU rather than the chat input. The case that makes this a hard rule:
# Claude Code's folder-trust dialog, whose second option is "No, exit" — a nudge's Enter there does
# not deliver a prompt, it can QUIT the session, turning a stuck-but-recoverable pane into a dead one.
# Any numbered selection menu has the same shape (Enter picks whatever is highlighted), so the rule is
# stated for menus, with the trust dialog as the case pinned by a test.
# Reads pane TEXT on stdin (pure, so a test can drive it with fixtures); 0 = a menu is showing.
lc_text_is_menu() {
  grep -Eq -- 'No, exit|Do you trust|trust (the files in )?this folder|Enter to confirm|❯ ?[0-9]+\.'
}
lc_pane_at_menu() {                                      # $1 = pane id; the last 20 NON-BLANK-ended lines
  # ⚠️ capture-pane returns the WHOLE pane height, blank rows included, and a dialog drawn in a fresh
  # pane sits at the TOP — so a bare `tail -20` of a 50-row pane reads twenty blank lines and misses the
  # trust dialog entirely (the menu test pins this). Trim trailing blank rows first.
  lc_capture "$1" \
    | awk '{ l[NR] = $0 } NF { last = NR } END { s = (last > 20) ? last - 19 : 1; for (i = s; i <= last; i++) print l[i] }' \
    | lc_text_is_menu
}

# ── IS A BACKUP HEARTBEAT ALREADY WATCHING THIS PANE? ────────────────────────────────────────────
# A pane id names a pane of ONE tmux server: every server numbers its panes from %0, so a machine with a
# second server (a `-L`/`-S` socket) has two %3s. So a watchdog's argv is `…/heartbeat-watchdog.sh %N
# <socket>` - the pane, then the physical path of its server's socket - and a watchdog counts for a pane only
# when both match. A watchdog started with no socket (a systemd or launchd unit, a hand-run one, or one an
# older kijito-tools started) talks to the DEFAULT server, so it counts only for a pane there; where the
# caller's socket cannot be told at all it counts (a skipped start, never a double one).
# _lc_phys <path>: the path with its directory resolved through links (/tmp -> /private/tmp on macOS).
_lc_phys() {
  local d
  d=$(cd -P -- "$(dirname -- "$1")" 2>/dev/null && pwd -P) || { printf '%s' "$1"; return 0; }
  printf '%s/%s' "$d" "$(basename -- "$1")"
}
# lc_tmux_socket [pane] -> the physical socket path of the tmux server this shell reaches (the pane's).
lc_tmux_socket() {
  local s
  s=$(tmux display-message -p ${1:+-t "$1"} '#{socket_path}' 2>/dev/null)
  [ -n "$s" ] || s=${TMUX%%,*}
  [ -n "$s" ] || return 1
  _lc_phys "$s"
}
lc_heartbeat_running() {                                 # $1 = pane id, $2 = its server's socket (default: asked)
  local pane=${1:-} sock=${2:-} def pid i other
  local -a argv=()
  [ -n "$pane" ] || return 1
  [ -n "$sock" ] || sock=$(lc_tmux_socket "$pane" 2>/dev/null) || sock=""
  def=$(_lc_phys "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/default")
  for pid in $(pgrep -f "heartbeat-watchdog\.sh ${pane}( |\$)" 2>/dev/null); do
    _lc_argv "$pid"
    other=""; i=0
    while [ "$i" -lt "${#argv[@]}" ]; do
      case "${argv[$i]}" in
        *heartbeat-watchdog.sh) [ "${argv[$((i + 1))]:-}" = "$pane" ] && { other=${argv[$((i + 2))]:-none}; break; } ;;
      esac
      i=$((i + 1))
    done
    case "$other" in
      '') ;;                                             # the pane id appeared elsewhere in the line
      /*) { [ -z "$sock" ] || [ "$(_lc_phys "$other")" = "$sock" ]; } && return 0 ;;
      *)  { [ -z "$sock" ] || [ "$sock" = "$def" ]; } && return 0 ;;   # no socket: the default server
    esac
  done
  return 1
}

lc_env_armed()    { [ "${KIJITO_AUTOCATCHUP:-0}" = "1" ]; }
# A valid disarm marker (arm-session.sh off) outranks both inputs; see lc_disarm_write above.
lc_is_armed()     { lc_disarmed "${1:-}" && return 1; lc_marker_armed "${1:-}" || lc_env_armed; }

# ── ONLY THE PANE'S OWN CLAUDE MAY AUTOSEND ──────────────────────────────────────────────────────
# lc_hook_owns_pane <pane> -> 0 the Claude Code process that ran this hook is the pane's own interactive
# session, 1 it is NOT (headless `-p`/`--print`, or a claude with no controlling tty - a child of some tool
# shell), 2 COULD NOT MEASURE (wtmux pane, no ps, no claude ancestor found, tmux silent, a real tty that is not
# the pane's): callers keep their old behaviour on 2, so this can only ever REMOVE a send, never block the
# loop on a host it cannot read.
# ⚠️ WHY: headless `claude -p` sessions run by a subagent in an ARMED pane inherit TMUX_PANE, so
# without this each one's SessionStart hook would autosend the catch-up prompt into the live
# conversation.
# ⛔ NOT BY SESSION ID: /clear rotates CLAUDE_CODE_SESSION_ID (above), and the post-/clear session is the one
# that MUST autosend. What survives /clear is the terminal: the pane's claude holds #{pane_tty}; a claude
# started from a Bash-tool shell has no controlling tty at all (measured: those shells show tty "?").
lc_hook_owns_pane() {
  local pane=${1:-} p=$PPID i=0 found="" comm tty ptty tok
  local -a argv=()
  case "$pane" in ''|wtmux-*) return 2 ;; esac
  command -v ps >/dev/null 2>&1 && command -v tmux >/dev/null 2>&1 || return 2
  while [ "$i" -lt 16 ]; do
    case "$p" in ''|*[!0-9]*) return 2 ;; esac
    [ "$p" -gt 1 ] || break
    comm=$(ps -o comm= -p "$p" 2>/dev/null) || break
    _lc_argv "$p"
    # The claude PROGRAM: its own name, or the script/entry point an interpreter runs (node .../cli.js, a
    # wrapper script named claude). Never "claude" merely appearing in a command string: a Bash-tool shell
    # whose -c text mentions claude is not one.
    if [ "${comm##*/}" = claude ] || [ "${argv[0]##*/}" = claude ]; then found=1; break; fi
    case "${argv[0]##*/}" in
      node|bun|bash|sh|zsh|python|python3)
        case "${argv[1]:-}" in */claude|claude|*claude-code/cli*) found=1; break ;; esac ;;
    esac
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); i=$((i + 1))
  done
  [ -n "$found" ] || return 2
  # -p / --print as WHOLE argv tokens: a prompt that merely contains " -p " is one token, not the flag.
  for tok in "${argv[@]}"; do case "$tok" in -p|--print|--print=*) return 1 ;; esac; done
  tty=$(ps -o tty= -p "$p" 2>/dev/null | tr -d ' ')
  case "$tty" in ''|'?'|'??'|-) return 1 ;; esac            # Linux "?", macOS "??": no controlling tty
  ptty=$(tmux display-message -p -t "$pane" '#{pane_tty}' 2>/dev/null)
  [ -n "$ptty" ] || return 2
  [ "/dev/${tty#/dev/}" = "$ptty" ] && return 0
  # A REAL tty that is not the pane's (claude under screen/script inside tmux): neither ownership signal, so
  # "could not tell" - behave as before rather than silently stall an armed owner's loop.
  return 2
}

# ── IS THE CALLER THIS PANE'S OWN CLAUDE CODE SESSION? ───────────────────────────────────────────
# lc_caller_session <pane> -> 0 the process running this is the Claude Code session that owns <pane> (a
# claude among its ancestors - found by its name, or as the CLAUDE_PID Claude Code exports when that pid is
# an ancestor - whose tty is the pane's tty); sets LC_CALLER_CLAUDE_PID to that claude.
#   1 it is NOT: a plain shell (no claude among its ancestors and no CLAUDECODE in its environment), a
#     headless claude (-p/--print, or no tty), or a CLAUDECODE inherited from a session that is alive but
#     is not an ancestor (a tmux server started from inside Claude Code hands its environment to every pane).
#   2 COULD NOT TELL: a wtmux pane, no ps or tmux, a claude under its own pty (screen/script), or a
#     CLAUDECODE whose session cannot be seen (a sandbox that hides the process tree). Callers behave as
#     before on 2, so this can only ever add a refusal where the answer was measured.
# ⚠️ WHY: `arm-session.sh off` typed into a SECOND pane's shell acted on that shell's own pane, printed
# "AUTONOMY OFF (pane %1)" and exited 0 while the agent's pane stayed armed.
# KIJITO_LC_TEST=1 answers 0 (the test-harness escape hatch, as in lc_pane_usable), with no claude pid.
# shellcheck disable=SC2034  # read by the scripts that source this lib (arm-session.sh)
LC_CALLER_CLAUDE_PID=""
lc_caller_session() {
  local pane=${1:-} p=$PPID i=0 found="" walked="" ancestors=" " comm tty ptty tok cp
  local -a argv=()
  LC_CALLER_CLAUDE_PID=""
  [ "${KIJITO_LC_TEST:-0}" = "1" ] && return 0
  case "$pane" in ''|wtmux-*) return 2 ;; esac
  command -v ps >/dev/null 2>&1 && command -v tmux >/dev/null 2>&1 || return 2
  while [ "$i" -lt 24 ]; do
    case "$p" in ''|*[!0-9]*) break ;; esac
    [ "$p" -gt 1 ] || { walked=1; break; }
    ancestors="$ancestors$p "
    comm=$(ps -o comm= -p "$p" 2>/dev/null) || break
    _lc_argv "$p"
    if [ "${comm##*/}" = claude ] || [ "${argv[0]##*/}" = claude ]; then found=$p; break; fi
    case "${argv[0]##*/}" in
      node|bun|bash|sh|zsh|python|python3)
        case "${argv[1]:-}" in */claude|claude|*claude-code/cli*) found=$p; break ;; esac ;;
    esac
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); i=$((i + 1))
  done
  # THE NAME IS A HEURISTIC; CLAUDE_PID AMONG OUR OWN ANCESTORS IS A MEASUREMENT. Claude Code sets
  # CLAUDECODE=1 and CLAUDE_PID (its own pid) for the commands it runs. A claude whose process is not named
  # claude (a versioned binary, a renamed wrapper, exec -a) is walked past above; when CLAUDE_PID is one of
  # the pids just walked, that pid IS the session, and the -p and tty checks below apply to it. Only a
  # CLAUDE_PID that is alive and NOT an ancestor reads as inherited (further down).
  if [ -z "$found" ] && [ "${CLAUDECODE:-}" = "1" ]; then
    cp=${CLAUDE_PID:-}
    case "$cp" in
      ''|*[!0-9]*) ;;
      *) case "$ancestors" in *" $cp "*) found=$cp; _lc_argv "$cp" ;; esac ;;
    esac
  fi
  if [ -n "$found" ]; then
    for tok in "${argv[@]}"; do case "$tok" in -p|--print|--print=*) return 1 ;; esac; done
    tty=$(ps -o tty= -p "$found" 2>/dev/null | tr -d ' ')
    case "$tty" in ''|'?'|'??'|-) return 1 ;; esac
    ptty=$(tmux display-message -p -t "$pane" '#{pane_tty}' 2>/dev/null)
    [ -n "$ptty" ] || return 2
    # shellcheck disable=SC2034  # read by the scripts that source this lib (arm-session.sh)
    if [ "/dev/${tty#/dev/}" = "$ptty" ]; then LC_CALLER_CLAUDE_PID=$found; return 0; fi
    return 2
  fi
  [ -n "$walked" ] || return 2
  if [ "${CLAUDECODE:-}" = "1" ]; then
    cp=${CLAUDE_PID:-}
    case "$cp" in ''|*[!0-9]*) return 2 ;; esac
    ps -o comm= -p "$cp" >/dev/null 2>&1 && return 1     # alive and visible, yet not our ancestor: inherited
    return 2
  fi
  return 1
}

# lc_armed_panes -> one line per pane whose arm marker validates on the live multiplexer and that is not
# disarmed: "<pane> <session:window.pane> <command>". Only marker-armed panes: a pane armed solely through
# KIJITO_AUTOCATCHUP=1 in settings.json has no marker to find (claude-armed.sh always writes one).
lc_armed_panes() {
  local f p where
  for f in "$KIJITO_LC_DIR"/arm.*; do
    [ -f "$f" ] || continue
    p=${f##*/arm.}
    lc_marker_armed "$p" || continue
    lc_disarmed "$p" && continue
    where=""
    _lc_wt_valid "$p" || where=$(tmux display-message -p -t "$p" '#{session_name}:#{window_index}.#{pane_index} #{pane_current_command}' 2>/dev/null)
    printf '%s %s\n' "$p" "${where:-?}"
  done
}

# _lc_argv <pid> -> sets the array argv to that process's arguments: exact tokens from /proc (Linux), else
# the ps command line split on whitespace (macOS; a quoted argument with spaces splits, which only matters
# for a prompt that contains a bare -p - a known residual edge).
_lc_argv() {
  argv=()
  if [ -r "/proc/$1/cmdline" ]; then
    local a
    while IFS= read -r -d '' a; do argv+=("$a"); done < "/proc/$1/cmdline"
    [ "${#argv[@]}" -gt 0 ] && return 0
  fi
  read -r -a argv <<<"$(ps -o args= -p "$1" 2>/dev/null)"
}

# qa-token is SESSION-keyed (correct: each post-/clear session must earn its OWN fresh QA pass).
lc_qa_token()   { echo "$KIJITO_LC_DIR/qa-pass.${CLAUDE_CODE_SESSION_ID:-nosession}"; }
# The cycle counter is PANE-keyed: /clear ROTATES CLAUDE_CODE_SESSION_ID (the same pane gets a new
# id after each clear), so a session-keyed counter would reset every clear and never accumulate
# across the self-clear loop. The pane persists across clears → accumulates correctly.
# ⚠️ This counter is TELEMETRY ONLY — nothing gates on it (see self-clear.sh).
# It stays because the cycle number is useful in the audit log; it is not a limit.
lc_cycle_file() { echo "$KIJITO_LC_DIR/cycles.$(lc_self_pane 2>/dev/null || echo "${CLAUDE_CODE_SESSION_ID:-nosession}")"; }
