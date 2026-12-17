#!/usr/bin/env bash
# Claude Code statusline — model name + accurate context-window usage.
# Source of truth, in order:
#   WINDOW: context_window.context_window_size, the field Claude Code passes the status line
#      (context_window.total_tokens is accepted too; older fixtures use that name), else 1M.
#   USED: context_window.used_tokens when a caller supplies it, else the transcript's API usage
#      ledger — the same data /context is built on (input + cache_read + cache_creation of the last
#      assistant turn), and the same number myctx.sh reads, so the two agree.
# Reads the statusline JSON on stdin; prints one line. ~tens of ms; never enters the model's context.
#
# ⛔ IT ALSO RECORDS THE WINDOW, because nothing else can see it. myctx.sh (the number an agent acts on)
# reads only the transcript, which carries token counts but not the window size, so it assumed 1M: on a
# 200k session it reported 15% at 150k tokens, and the recycle target was never reached before
# auto-compact. The status line is the one place Claude Code hands the window to a script, so it writes
# it to $KIJITO_LC_DIR/ctx-window.<session_id> (only when it changed) and myctx.sh reads it from there.
# And the figure, measured only, in $KIJITO_LC_DIR/ctx-used.<session_id> ("<used> <window>"), which
# recycle-hint.sh reads to tell an armed pane once that it passed the recycle target.
#
# ⛔ THE WINDOW THE LOOP MEASURES AGAINST IS THE AUTO-COMPACT WINDOW, NOT THE MODEL'S MAXIMUM (the fifth cold eval,
# 2026-12-16, stall 1). On a current 1M-window model Claude Code's default auto-compact window (`auto`) is 400K,
# and it compacts a little before it: "On `auto` at 400K, compaction runs at about 367K tokens" (model-config
# docs). 60% of the 1M maximum (600K) lay past the compaction: the hint never spoke and every cycle began with a
# compaction. No field names the auto-compact window, but since Claude Code v2.1.336
# `context_window.used_percentage` is `total_input_tokens` as a share of it (of `context_window_size` when
# auto-compact is off, and of `context_window_size` on every earlier version; statusline docs). So the window it
# implies, total_input_tokens * 100 / used_percentage, is this session's auto-compact window (400K on `auto`, not
# the ~367K where compaction runs: 60% of it, 240K, is well before that), and it goes on line 2 of
# ctx-window.<session_id> (line 1 stays the maximum, for older readers); the figure every loop script acts on is
# the share of THAT window. ctx-used.<session_id> becomes "<used> <auto-compact window> <maximum>" when the two
# differ (a review of 2026-12-17 corrected this text: it said the derived window was where Claude Code compacts).
# Rounding: used_percentage may be a whole number, so at low usage the implied window is coarse (at 8% a
# whole-number percentage can be 6% off). A window is derived only from 10% up (at most
# 5% off there, under 1% by the recycle target), is capped at the maximum, read as the maximum when within that
# rounding error of it (50/p percent, at least 3%), and refused below 100K (the smallest window Claude Code accepts); under 10% the last window derived for this
# session and this maximum is kept, so a compaction does not drop it, and so is it when used_percentage is missing
# or null (only a feed naming a version before 2.1.336 has no window). Before v2.1.336, or before anything is
# derived (a feed that never carries the field included): the maximum, as before, and myctx.sh says so past 200K.
input=$(cat)

model=$(printf '%s' "$input" | jq -r '.model.display_name // "Claude"')

# ── WHICH PANE AM I? ─────────────────────────────────────────────────────────────────────────────
# A test message can "look lost" for minutes because the people watching are looking at the wrong
# terminal. A human running eight agent panes has NOTHING on screen saying which persona each one is;
# the status line is always visible, so it is where that belongs.
#
# ⛔ THE MARKER IS READ THROUGH THE SHARED HELPER, NEVER RE-PARSED HERE. A local copy that deletes
# interior spaces silently turns `name (purpose)` into a different persona. A copy in the status line
# would drift the same way, and here it would be worse — a status line that says the WRONG persona is
# a confident label on the wrong pane, which is the very confusion this label exists to end.
_sl_dir="$(dirname -- "${BASH_SOURCE[0]:-$0}")"
persona=""
if [ -r "$_sl_dir/kijito-persona-lib.sh" ]; then
  # shellcheck source=/dev/null
  . "$_sl_dir/kijito-persona-lib.sh"
  # The statusline JSON carries the pane's cwd; prefer it over $PWD, which is this script's.
  _sl_cwd=$(printf '%s' "$input" | jq -r '.workspace.current_dir // .cwd // empty')
  persona=$(kijito_persona_from_marker "${CLAUDE_PROJECT_DIR:-}" "$_sl_cwd" "$PWD" || true)
fi

# 1) Prefer the harness's own figures when present
used=$(printf '%s' "$input" | jq -r '.context_window.used_tokens // empty')
win=$(printf '%s'  "$input" | jq -r '.context_window.context_window_size // .context_window.total_tokens // empty')
case "$used" in *[!0-9]*) used="" ;; esac
case "$win"  in *[!0-9]*) win="" ;; esac
[ "${win:-0}" -gt 0 ] 2>/dev/null || win=""

# Record the window for myctx.sh (see the header). The id becomes part of a file name, so only a plain
# id is accepted, and the file is rewritten only when the value changes (the status line runs often).
_sl_sid=""; cwin=""
if [ -n "$win" ]; then
  _sl_sid=$(printf '%s' "$input" | jq -r '.session_id // empty')
  case "$_sl_sid" in ''|*[!A-Za-z0-9_-]*) _sl_sid="" ;; esac
  # The auto-compact window (header): from used_percentage and total_input_tokens, on v2.1.336 or later (or a feed
  # that names no version), from 10% up; under that, the one already recorded for this session and maximum.
  _sl_cw=$(printf '%s' "$input" | jq -r '[(.context_window.used_percentage // "" | tostring),
            (.context_window.total_input_tokens // "" | tostring), (.version // "" | tostring)] | join("|")' 2>/dev/null)
  IFS='|' read -r _sl_up _sl_ti _sl_ver <<<"$_sl_cw"
  # ⛔ ONLY AN EXPLICIT VERSION BEFORE 2.1.336 MEANS "NO WINDOW" (a review, 2026-12-17). A used_percentage that is
  # missing or null on a 2.1.336+ (or versionless) feed is a render with nothing to work out, not a session without
  # an auto-compact window: the docs say it "may be `null` early in the session", and current_usage is "null or all
  # zeros after `/compact` until the next API call", the very render after which the armed catch-up says "measure
  # now". Dropping the kept window there put myctx back on the maximum and, at high usage, wrote "<used> <maximum>"
  # to ctx-used, so recycle-hint.sh cleared its once-per-crossing marker and spoke twice for one crossing. Keep it.
  _sl_new=$(awk -v p="$_sl_up" -v t="$_sl_ti" -v w="$win" -v v="$_sl_ver" 'BEGIN {
    if (v != "" && split(v, a, ".") >= 3 && a[1] ~ /^[0-9]+$/ && a[2] ~ /^[0-9]+$/ && a[3] ~ /^[0-9]+/) {
      x = a[1] * 1000000 + a[2] * 1000 + (a[3] + 0); if (x < 2001336) { print "none"; exit } }   # before v2.1.336
    if (p !~ /^[0-9]+(\.[0-9]+)?$/ || t !~ /^[0-9]+$/) { print "keep"; exit }
    if (p + 0 < 10 || t + 0 <= 0) { print "keep"; exit }
    c = int(t * 100 / p + 0.5)
    # Read as the maximum within the rounding error a whole-number p can carry: up to 50/p percent (5% at 10%,
    # 2.5% at 20%), and never less than 3%. A flat 3% let `--autocompact 1M` at 96,000 tokens (9.6% sent as 10)
    # derive 960,000 and show "/960k · 1m max" (a review, 2026-12-17).
    tol = 50 / p; if (tol < 3) tol = 3
    if (c > w || c * 100 >= w * (100 - tol)) c = w
    if (c < 100000 && c < w) { print "keep"; exit }
    print c }')
  case "$_sl_new" in
    none) ;;
    keep) _sl_l1=""; _sl_l2=""
          [ -n "$_sl_sid" ] && { IFS= read -r _sl_l1; IFS= read -r _sl_l2; } 2>/dev/null \
            < "${KIJITO_LC_DIR:-$HOME/.claude/.lifecycle}/ctx-window.$_sl_sid"
          [ "$_sl_l1" = "$win" ] && case "$_sl_l2" in ''|*[!0-9]*) ;; *) cwin=$_sl_l2 ;; esac ;;
    *) cwin=$_sl_new ;;
  esac
  if [ -n "$_sl_sid" ]; then
    _sl_lc="${KIJITO_LC_DIR:-$HOME/.claude/.lifecycle}"
    _sl_rec="$_sl_lc/ctx-window.$_sl_sid"
    if [ "$(cat "$_sl_rec" 2>/dev/null)" != "$(printf '%s\n%s' "$win" "$cwin" | sed '/^$/d')" ]; then
      if [ ! -e "$_sl_rec" ]; then
        # A new session: drop records nobody has refreshed for a week (a live session rewrites its own):
        # the window, the figure below, and recycle-hint.sh's once-per-crossing marker.
        find "$_sl_lc" -maxdepth 1 \( -name 'ctx-window.*' -o -name 'ctx-used.*' -o -name 'ctx-hinted.*' \) \
          -mtime +7 -exec rm -f {} + 2>/dev/null
      fi
      mkdir -p "$_sl_lc" 2>/dev/null && printf '%s\n' "$win" $cwin > "$_sl_rec.$$" 2>/dev/null \
        && mv -f "$_sl_rec.$$" "$_sl_rec" 2>/dev/null
      rm -f "$_sl_rec.$$" 2>/dev/null
    fi
  fi
fi

# 2) Fallback: ground-truth from the transcript usage ledger
if [ -z "$used" ]; then
  tp=$(printf '%s' "$input" | jq -r '.transcript_path // empty')
  if [ -n "$tp" ] && [ -f "$tp" ]; then
    used=$(jq -s 'map(select(.type=="assistant" and .message.usage != null) | .message.usage) | last // {}
                  | (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)' \
          "$tp" 2>/dev/null)
  fi
fi
# ⛔ RECORD THE FIGURE TOO, MEASURED ONLY. recycle-hint.sh (a PostToolUse hook) reads it to tell an armed pane,
# once, that it has passed the recycle target, so the agent is not left to remember to measure. It is written
# only when Claude Code passed the window (never the assumed 1M below) and the ledger had a real count: a hint
# from an assumed window would be the guessed figure this file exists to keep out. Same rules as the window
# record: a plain session id only, rewritten only when the figure changes. Where the auto-compact window is smaller
# than the maximum (header), the record is "<used> <auto-compact window> <maximum>", so the hook divides by the same
# window.
_sl_line=""
if [ -n "$win" ] && [ -n "$_sl_sid" ] && [ "${used:-0}" -gt 0 ] 2>/dev/null; then
  _sl_line="$used $win"; [ -n "$cwin" ] && [ "$cwin" -lt "$win" ] && _sl_line="$used $cwin $win"
  _sl_used="$_sl_lc/ctx-used.$_sl_sid"
  _sl_old=""; [ -r "$_sl_used" ] && IFS= read -r _sl_old < "$_sl_used"
  if [ "$_sl_old" != "$_sl_line" ]; then
    mkdir -p "$_sl_lc" 2>/dev/null && printf '%s\n' "$_sl_line" > "$_sl_used.$$" 2>/dev/null \
      && mv -f "$_sl_used.$$" "$_sl_used" 2>/dev/null
    rm -f "$_sl_used.$$" 2>/dev/null
  fi
fi
[ -z "$used" ] && used=0
[ -z "$win"  ] && win=1000000

# The figure is the share of the auto-compact window when that is known and smaller than the maximum
# ("ctx 220k/400k (55%) · 1m max": a person reads both), else of the maximum, as before.
_kw() { awk -v w="$1" 'BEGIN { if (w>=1000000) printf "%gm", w/1000000; else printf "%.0fk", w/1000 }'; }
mx=""; dw=$win
if [ -n "$cwin" ] && [ "$cwin" -lt "$win" ] 2>/dev/null; then mx=" · $(_kw "$win") max"; dw=$cwin; fi
pct=$(awk -v u="$used" -v w="$dw" 'BEGIN { if (w>0) printf "%.0f", (u/w)*100; else print 0 }')
uk=$(awk  -v u="$used" 'BEGIN { if (u>=1000) printf "%.0fk", u/1000; else printf "%d", u }')
wk=$(_kw "$dw")

# The recycle target is about 60% of the measured window (see the CLAUDE.md snippet):
# green below it, yellow from 60% (recycle at the next clean stopping point), red from 70% (past it).
col=$(awk -v p="$pct" 'BEGIN { if (p>=70) printf "\033[31m"; else if (p>=60) printf "\033[33m"; else printf "\033[32m" }')
# ⚠️ THE PERSONA GOES FIRST AND IS TRUNCATED, NOT THE CONTEXT FIGURE. The figure is what people were
# already watching; a long persona must never push it off a narrow terminal. 18 chars fits
# "name (purpose)"-shaped names, which is what real users type.
if [ -n "$persona" ]; then
  printf '\033[36m%s\033[0m · ' "$(kijito_truncate "$persona" 18)"
fi
# The persona's unread count, from the producer's own state file (fresh only).
# Shown only when non-zero, so a quiet pane keeps the line it had.
if [ -n "$persona" ]; then
  unread=$(kijito_unread_for_persona "$persona" || true)
  if [ -n "$unread" ] && [ "$unread" -gt 0 ]; then
    printf '\033[33m✉ %s\033[0m · ' "$unread"
  fi
fi
# The heartbeat watchdog raises this flag when this pane's persona has unread wake events
# in its stream and NO consumer reading it (typically after a usage-limit outage ended the loop). It
# is the one place a human watching the pane will see it; the watchdog removes it on re-arm.
if [ -n "${TMUX_PANE:-}" ] && [ -f "${KIJITO_LC_DIR:-$HOME/.claude/.lifecycle}/unconsumed.$TMUX_PANE" ]; then
  printf '\033[31m⚠ inbox deaf\033[0m · '
fi
printf '%s · ctx %b%s/%s (%s%%)\033[0m%s' "$model" "$col" "$uk" "$wk" "$pct" "$mx"
