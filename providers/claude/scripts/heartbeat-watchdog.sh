#!/usr/bin/env bash
# BACKUP heartbeat for an armed autonomous pane.
#
#   ~/.claude/heartbeat-watchdog.sh %3 [<tmux socket>] &   # or under systemd/launchd; see WIRING below
#
# The optional second argument is the socket path of the tmux server the pane lives on (claude-armed.sh and
# `arm-session.sh on` pass it). A pane id is only unique within one server, so the socket in the argv is what
# lets lc_heartbeat_running tell this watchdog's %3 from another server's %3. Without it the watchdog talks to
# whatever server $TMUX names, else the default one.
#
# WHAT THE PRIMARY IS, so this stays a BACKUP and never competes with it: after a /clear the
# SessionStart hook runs `session-autosend.sh`, which injects the catch-up prompt and restarts the
# loop. That path owns the normal case. This covers only what it cannot — the pane going QUIET
# WITHOUT a /clear: a turn that ended without queueing the next one, a crashed send, an agent that
# reported and then simply stopped.
#
# ⛔ THE DANGER IS FIRING WHILE THE AGENT IS ALIVE, so every guard is biased toward NOT sending. A
# spurious nudge injects a prompt into a working session; a missed nudge costs idle time. Those are
# not symmetric.
#   * ARMED-ONLY, FAIL CLOSED. An unarmed pane is human-managed and must never be poked; if
#     armed-ness cannot be established, do nothing.
#   * KILL SWITCH honoured every cycle, not just at startup.
#   * IDLE = the pane's visible output byte-identical for QUIET_CHECKS consecutive polls (default
#     4 x 300s = 20 min). A working session repaints constantly — spinner, tool output, streaming
#     text — so 20 minutes unchanged is a strong signal, deliberately far above any normal gap.
#   * DONE PANES ARE LEFT ALONE. `arm-session.sh done` (the agent runs it when no work is left) stops the
#     idle nudge until `arm-session.sh resume` or a re-arm; the deaf-inbox nudge below still fires.
#   * ONE NUDGE PER QUIET WINDOW — not one per episode, and the distinction is deliberate. After a
#     nudge the counter resets and the baseline is retaken, so a pane that STAYS idle is nudged
#     again one full window later (20 min at defaults), not on every poll. That is the right
#     behaviour for a heartbeat: if the first nudge did not restart anything, the pane is still
#     stuck and still needs help. At test speeds (POLL=1, QUIET=2) that is 3 nudges in ~11s, i.e.
#     one per window, which is exactly one per 20 min at default settings.
#
# ⚠️ THE PROMPT IT SENDS IS SAFE TO RECEIVE AT ANY MOMENT — it asks the agent to continue from its
# own pointer, which is nearly a no-op for a session already doing that. That property is what makes
# a false positive cheap; do not replace it with a directive that assumes idleness.
#
# WIRING (either host; the script itself is host-agnostic):
#   Linux/systemd :  systemd --user unit with ExecStart=%h/.claude/heartbeat-watchdog.sh <pane>
#   macOS/launchd :  a LaunchAgent with the same ExecStart, or simply `nohup ... &` from the pane.
set -u

PANE="${1:-}"
# The socket, when given as an absolute path (anything else, e.g. a test's marker word, is ignored).
hb_sock=""
case "${2:-}" in /*) hb_sock=$2; export TMUX="$hb_sock,0,0" ;; esac
POLL="${HEARTBEAT_POLL:-300}"
QUIET_CHECKS="${HEARTBEAT_QUIET:-4}"
# How long a persona's event stream may carry unread wake events with NO consumer before this
# says so. Default 10 min: longer than a waiter or Monitor re-arm gap, far shorter than a usage-limit outage.
UNCONSUMED_SECS="${HEARTBEAT_UNCONSUMED_SECS:-600}"
# The Claude Code process this heartbeat belongs to, when one started it (`arm-session.sh on` passes it).
# The watchdog exits once that process is gone, so it never outlives the session that armed the pane and
# never types into the shell left behind. claude-armed.sh passes none: it stops its own heartbeat on exit.
WATCH_PID="${HEARTBEAT_WATCH_PID:-}"
case "$WATCH_PID" in *[!0-9]*) WATCH_PID="" ;; esac

_kjt_lib="${KIJITO_LC_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lifecycle-lib.sh}"
[ -f "$_kjt_lib" ] || _kjt_lib="$HOME/.claude/lifecycle-lib.sh"
# shellcheck disable=SC1090
. "$_kjt_lib" 2>/dev/null || { echo "heartbeat-watchdog: cannot source lifecycle-lib" >&2; exit 2; }

_kjt_plib="$(dirname "$_kjt_lib")/kijito-persona-lib.sh"
[ -f "$_kjt_plib" ] || _kjt_plib="$HOME/.claude/kijito-persona-lib.sh"
# shellcheck disable=SC1090
. "$_kjt_plib" 2>/dev/null || true      # optional: without it the stream check is skipped, not faked

command -v tmux >/dev/null 2>&1 || { lc_log HEARTBEAT_SKIP "no tmux"; exit 0; }
[ -n "$PANE" ] || { echo "usage: heartbeat-watchdog.sh <tmux-pane-id> [<tmux socket path>]   (e.g. %3)" >&2; exit 2; }

# Change detection only — `cksum` is POSIX and present on both BSD and GNU userland, unlike md5sum
# (absent on macOS, where it is `md5`). We need "did this differ", not a cryptographic digest.
# ⛔ CLAUDE CODE REPAINTS AN IDLE PANE BY ITSELF, AND THAT IS NOT WORK. About 75 minutes after a turn ends it
# redraws its notice line in place with "new task? /clear to save <N>k tokens" in front of any notice already
# there (measured 2026-12-30 on a Mac pane). Hashed raw, that repaint read as "the pane is working again": it
# lifted every `done` marker after ~80 minutes and restarted the idle nudges. So the hash drops that hint and
# each line's leading/trailing blanks (the notice is right-aligned, so the hint shifts its padding). LC_ALL=C:
# byte-wise and never "illegal byte sequence" on BSD sed; [^·] then excludes the separator's two bytes.
_pane_norm() { LC_ALL=C sed -E 's#(new task\? )?/clear to save [^·]*(· )?##; s/^[[:space:]]+//; s/[[:space:]]+$//'; }
_pane_hash() { tmux capture-pane -p -t "$1" 2>/dev/null | tail -40 | _pane_norm | cksum | awk '{print $1"-"$2}'; }

# The degraded wake nonce, used only when /dev/urandom cannot be read: cksum's CRC of the clock, zero-padded
# to exactly 11 digits. cksum prints the CRC as 1-10 decimal digits, so the old form (every digit of
# `cksum` output, cut to 11) was 10 digits whenever the CRC was under 10^8, about 2% of runs (the 0.2.35
# `test` run went red on it). ~32 bits, BELOW the >=64-bit floor, which is why the caller logs
# HEARTBEAT_NONCE_DEGRADED. tests/heartbeat_nonce_test.sh extracts and runs THIS function (the
# kj_fallback_nonce BEGIN/END lines), so keep it on those lines and free of outside state.
# kj_fallback_nonce BEGIN
kj_fallback_nonce() { printf '%011d' "$(date +%s%N | cksum | cut -d' ' -f1)"; }
# kj_fallback_nonce END

# ── THE UNCONSUMED-STREAM CHECK ──────────────────────────────────────────────────────────────────
# WHY: a Claude usage-limit hit ends the agent's turn loop, and the wake-capable consumer (the inbox
# waiter's tail, or a Monitor's) dies, expires or fires with nobody left to re-arm it. When the limit clears NOTHING re-arms it: the producer keeps writing
# events, nobody reads them, and the session is permanently deaf while every health signal reads
# green (producer up, heartbeat fresh, mail landing). That is DIFFERENT from the producer's "dormant
# inbox" notice, which is about mail nobody has READ on the server; this is about a local stream
# nobody is CONSUMING — and it has a different fix (re-arm the consumer), so it gets its own name.
#
# RAISED WHEN: this pane's persona has an event stream, no `tail` consumer has been attached for
# UNCONSUMED_SECS, AND at least one wake-worthy event was appended since the consumer went missing
# (no events = nothing missed = nothing to alarm about; the heartbeat rows the producer writes every
# minute are excluded by the same filter a consumer uses).
# SURFACED AS: an `HEARTBEAT_UNCONSUMED_STREAM` lifecycle-log line, a flag file the status line shows
# (`unconsumed.<pane>`), and a nudge prompt that says to re-arm the consumer FIRST. Cleared (with a
# `HEARTBEAT_STREAM_CONSUMED` line) the moment a consumer is attached again.
WAKE_EVENTS='"event": ?"(new|alert|recovered|state_corrupt|baseline_skipped|seed_ahead|replay_capped|persona_added|still_unread)"'
UNCONSUMED_FLAG="$KIJITO_LC_DIR/unconsumed.$PANE"
st_missing_since=""; st_offset=""; st_alerted=0; st_path=""

_stream_check() {
  command -v kijito_stream_for_persona >/dev/null 2>&1 || return 0
  local dir persona path now size n
  dir=$(tmux display-message -p -t "$PANE" '#{pane_current_path}' 2>/dev/null)
  persona=$(kijito_persona_from_marker "$dir" 2>/dev/null) || persona=""
  [ -n "$persona" ] || return 0
  path=$(kijito_stream_for_persona "$persona" 2>/dev/null) || path=""
  [ -n "$path" ] && [ -f "$path" ] || return 0
  if kijito_stream_consumed "$path"; then
    if [ "$st_alerted" = 1 ]; then lc_log HEARTBEAT_STREAM_CONSUMED "target_pane=$PANE persona=$persona stream=$path"; fi
    rm -f "$UNCONSUMED_FLAG" 2>/dev/null
    st_missing_since=""; st_offset=""; st_alerted=0; st_path=""
    return 0
  fi
  now=$(lc_now); size=$(wc -c < "$path" 2>/dev/null | tr -d ' ')
  if [ -z "$st_missing_since" ] || [ "$path" != "$st_path" ]; then
    st_missing_since=$now; st_offset=$size; st_path=$path; return 0
  fi
  # the producer self-rotates its stream; a shrunken file means everything in it is new
  [ "${size:-0}" -lt "${st_offset:-0}" ] && st_offset=0
  [ "$st_alerted" = 0 ] || return 0
  [ $((now - st_missing_since)) -ge "$UNCONSUMED_SECS" ] || return 0
  n=$(tail -c +"$((st_offset + 1))" "$path" 2>/dev/null | grep -cE -- "$WAKE_EVENTS")
  [ "${n:-0}" -gt 0 ] || return 0
  st_alerted=1
  lc_log HEARTBEAT_UNCONSUMED_STREAM "target_pane=$PANE persona=$persona stream=$path events=$n no_consumer_for=$((now - st_missing_since))s"
  printf 'persona=%s\nstream=%s\nevents=%s\nsince=%s\n' "$persona" "$path" "$n" "$st_missing_since" > "$UNCONSUMED_FLAG" 2>/dev/null
}

lc_log HEARTBEAT_START "pane=$PANE${hb_sock:+ socket=$hb_sock} poll=${POLL}s quiet=$QUIET_CHECKS${WATCH_PID:+ watch_pid=$WATCH_PID}"
last=""; unchanged=0; was_done=0; done_base=""; done_settled=0; done_stamp=""

while true; do
  sleep "$POLL"

  # First, before the kill switch: an orphan must leave even while STOP holds every other step back.
  if [ -n "$WATCH_PID" ] && ! kill -0 "$WATCH_PID" 2>/dev/null; then
    lc_log HEARTBEAT_EXIT "target_pane=$PANE the session that started this heartbeat (pid $WATCH_PID) has ended"; exit 0
  fi

  lc_stopped && { lc_log HEARTBEAT_SKIP "kill switch"; unchanged=0; continue; }

  # lc_pane_alive enumerates real pane ids. A liveness check that returned true for any string would
  # leave this loop running forever against a pane that no longer exists.
  lc_pane_alive "$PANE" || { lc_log HEARTBEAT_EXIT "pane $PANE gone"; exit 0; }

  lc_is_armed "$PANE" || { lc_log HEARTBEAT_SKIP "pane $PANE not armed"; unchanged=0; continue; }

  _stream_check

  # ── DONE: `arm-session.sh done` says the pane's work is finished. Without this an armed pane whose work
  # is complete is nudged once per quiet window (about every 20 minutes) forever, each nudge costing a
  # turn that ends in "nothing to do". A finished pane gets no IDLE nudge while it stays finished. The
  # DEAF-INBOX nudge still fires: a finished pane must still hear mail.
  # ⛔ AND "DONE" MUST NOT OUTLIVE THE QUIET IT DESCRIBES. A done pane that later picks up new work (mail
  # woke it, a person typed) would otherwise lose this backup for good, and nothing reminds an agent to
  # run `resume`. So once the pane has SETTLED after `done` (its output unchanged for one poll, which lets
  # the agent's last reply finish), that output is the baseline; if it changes while the marker is set,
  # the pane is working again: the marker is lifted and idle counting starts over.
  # ⛔ A NEWER done_at IS A NEW EPISODE, NOT NEW WORK. An agent that wakes for mail, works for a minute, marks
  # done again and prints its last reply can do all of it between two polls; judged against the FIRST
  # episode's settled baseline, that reply read as new work and lifted the marker it had just written
  # (measured 2026-12-30). So the marker's done_at is remembered with the baseline, and a changed stamp
  # re-baselines (and waits for the pane to settle again) instead of lifting.
  is_done=0; lc_pane_done "$PANE" && is_done=1
  if [ "$is_done" = 1 ] && [ "$st_alerted" != 1 ]; then
    cur="$(_pane_hash "$PANE")"
    stamp=$(awk -F= '$1=="done_at"{print $2}' "$KIJITO_LC_DIR/done.$PANE" 2>/dev/null)
    if [ "$was_done" != 1 ]; then
      lc_log HEARTBEAT_SKIP "target_pane=$PANE work marked done (arm-session.sh done); no idle nudges until it works again or arm-session.sh resume"
      was_done=1; done_base="$cur"; done_settled=0; done_stamp="$stamp"
    elif [ "$stamp" != "$done_stamp" ]; then
      done_stamp="$stamp"; done_base="$cur"; done_settled=0   # marked done again: a fresh episode
    elif [ -z "$done_base" ]; then
      done_base="$cur"; done_settled=0                   # re-baseline after this watchdog's own nudge
    elif [ "$done_settled" != 1 ]; then
      if [ -n "$cur" ] && [ "$cur" = "$done_base" ]; then done_settled=1; else done_base="$cur"; fi
    elif [ -n "$cur" ] && [ "$cur" != "$done_base" ]; then
      lc_done_clear "$PANE"
      lc_log HEARTBEAT_RESUME "target_pane=$PANE the done pane is working again (its output changed); done marker lifted, idle nudges back on"
      was_done=0; done_base=""; done_settled=0; done_stamp=""; unchanged=0; last="$cur"
      continue
    fi
    unchanged=0; last=""
    continue
  fi
  if [ "$was_done" = 1 ] && [ "$is_done" = 0 ]; then
    lc_log HEARTBEAT_RESUME "target_pane=$PANE done marker gone; idle nudges back on"; was_done=0; done_base=""; done_settled=0; done_stamp=""
  fi

  cur="$(_pane_hash "$PANE")"
  [ -n "$cur" ] || { unchanged=0; continue; }
  if [ "$cur" = "$last" ]; then unchanged=$((unchanged+1)); else unchanged=0; last="$cur"; fi
  [ "$unchanged" -ge "$QUIET_CHECKS" ] || continue

  # ⛔ NEVER TYPE INTO A MENU. The folder-trust dialog's second option is "No, exit"; an Enter
  # there does not deliver the nudge, it can END the session. Checked AFTER the idle window so a
  # quiet pane sitting on a dialog is logged once per window, not on every poll — and nothing is sent.
  if lc_pane_at_menu "$PANE"; then
    lc_log HEARTBEAT_SKIP "target_pane=$PANE shows an interactive menu (e.g. folder trust, where Enter = No, exit); not typing into it"
    unchanged=0; last="$(_pane_hash "$PANE")"
    continue
  fi

  # ── WAKE NONCE ────────────────────────────────────────────────────────────
  # Every nudge carries an identity. Without one, EVERY heartbeat nudge is
  # BYTE-IDENTICAL to every other heartbeat nudge, which breaks three things:
  #   1. A wake log cannot tell nudge #1 from nudge #47, so nudges are
  #      invisible to any per-wake accounting by construction.
  #   2. Content-identity attribution collapses them onto one another (the
  #      duplicate-payload hazard).
  #   3. Byte-identical NUDGE log lines at the same timestamp cannot be
  #      resolved into "two panes coinciding" vs "one pane double-firing",
  #      so a double-fire is a real bug the log is structurally unable to
  #      reveal.
  #
  # RANDOM, not derived -- and this is the ONE place in the design where that
  # is correct. Producer events derive their nonce: they have an `event_id`
  # to derive FROM and an equivalence class where a re-delivery is the SAME
  # wake. A nudge has no event and no dedupe key: one EMISSION is one wake
  # (signal-class), so a per-emission identity is the right semantics.
  #
  # 11 base62 chars matches the producer's wake nonce exactly: 10 chars is
  # 59.5 bits (under the >=64-bit floor), 12 breaks the <=11 ceiling.
  _nonce="$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 11)"
  if [ ${#_nonce} -ne 11 ]; then
    # DEGRADED GENERATOR -- and it must ANNOUNCE itself. The fallback is
    # `date+cksum` (kj_fallback_nonce), ~32 bits, BELOW the >=64-bit floor. A weak nonce is
    # byte-indistinguishable from a strong one at the point of use, so a
    # silent downgrade is the false-calm shape this whole file exists to
    # remove: collisions would surface far downstream as two wakes that look
    # like one, and nothing would point back here.
    _nonce="$(kj_fallback_nonce)"
    lc_log HEARTBEAT_NONCE_DEGRADED "urandom unavailable; ~32-bit fallback nonce=$_nonce"
  fi

  # The pane goes in the MESSAGE BODY, not just the lc_log prefix: that prefix
  # is built from $TMUX_PANE/$CLAUDE_CODE_SESSION_ID, which a systemd unit does
  # not have, so it renders `pane=? sid=?` in production. The one context where
  # the prefix IS populated is a hand-run, which is the one context that never
  # runs in production.
  #
  # ⚠️ IT IS `target_pane=`, NOT `pane=`, AND THAT IS NOT COSMETIC. lc_log
  # ALWAYS emits `pane=` in its prefix, so a body
  # field of the same name puts TWO `pane=` on one line:
  #     … sid=? pane=?  HEARTBEAT_NUDGE  pane=%4 nonce=…
  # and `grep -o 'pane=[^ ]*'` returns the PREFIX one -- `pane=?` -- because
  # it comes first. A consumer parsing naively would read "pane unknown" on
  # precisely the lines this change exists to make attributable. That is one
  # label with two meanings on a single line, a recurring defect class; a
  # distinct name avoids it without touching the shared lc_log prefix, whose
  # blast radius is every log line we emit.
  lc_log HEARTBEAT_NUDGE "target_pane=$PANE nonce=$_nonce idle ~$((unchanged*POLL))s"
  # ⛔ "MAKE SURE YOUR INBOX IS ARMED" ONLY WHERE THERE IS ONE. With no inbox stream for the persona, setting it
  # up is the person's one-time step (kijito-inbox-start.sh needs the monitor and a key file, and the loop's
  # allow list leaves it to prompt), so an unconditional "make sure it is armed" sent an idle unattended pane
  # off to set it up and onto a permission menu nobody answers. The loop works without an inbox.
  prompt="Backup heartbeat [wake-nonce: $_nonce]: this pane has been idle. If your persona's inbox is set up, make sure its wake-capable consumer is armed (a usage-limit outage ends it silently); if it is not, arm nothing and do not set it up (that is the person's one-time step, never yours): peek with kijito_hive_inbox(persona=<yours>, unread_only=true, mark_read=false) and carry on. Re-read your current-state pointer by ID (never by recall) and CONTINUE the active work autonomously to its DONE-WHEN. If your measured context (~/.claude/myctx.sh) is at or past the self-clear target of about 60% of your window, run the kijito-qa-memory skill and then self-clear. If there is genuinely no active work left, run ~/.claude/arm-session.sh done (this heartbeat then stops nudging this pane), say so and stop."
  if [ "$st_alerted" = 1 ]; then
    prompt="Backup heartbeat [wake-nonce: $_nonce]: YOUR INBOX IS DEAF - the event stream $st_path has unread wake events and NO consumer is reading it. FIRST re-arm your wake-capable inbox consumer on that file (a usage-limit outage ends it silently), then read your inbox. Then re-read your current-state pointer by ID (never by recall) and CONTINUE the active work to its DONE-WHEN. If your measured context (~/.claude/myctx.sh) is at or past the self-clear target of about 60% of your window, run the kijito-qa-memory skill and then self-clear. If the mail brings new work and you had run arm-session.sh done, run ~/.claude/arm-session.sh resume."
  fi

  # Same paste-buffer discipline as session-autosend: a gap before the Enter, then verify, because
  # an Enter inside the TUI's ingest burst is absorbed as a newline and the nudge would sit unsent —
  # a backup heartbeat that silently fails to fire is worse than none, since it is trusted.
  tmux send-keys -t "$PANE" -l -- "$prompt" 2>/dev/null
  sleep "${KIJITO_SEND_SETTLE:-1.2}"
  probe=$(printf '%s' "$prompt" | tail -c 40)
  for _try in 1 2 3; do
    tmux send-keys -t "$PANE" Enter 2>/dev/null
    sleep 1.5
    tmux capture-pane -p -t "$PANE" 2>/dev/null | tail -6 | grep -qF -- "$probe" || break
  done

  unchanged=0
  last="$(_pane_hash "$PANE")"
  # The nudge just changed the pane itself: a done pane (deaf-inbox nudge) re-settles before its output
  # can count as new work.
  done_base=""; done_settled=0
done
