#!/usr/bin/env bash
# "How full am I, really?" — hard data vs. gut. Run this when you FEEL full.
# Bulletproof: finds THIS session's transcript via CLAUDE_CODE_SESSION_ID (no
# "newest file" guessing), then reads the API's own token ledger (== /context).
#
# ⛔ NEVER PRINT A CONFIDENT `0.0%` WHEN THE LEDGER CANNOT BE READ: THAT IS WRONG IN THE ONE
# DIRECTION THAT COSTS SOMETHING. On the FIRST tool call of a session the transcript carries no
# assistant row with `.message.usage` yet; `last // {}` then yields `{}`, the arithmetic gives 0,
# and a naive output would read:
#     context: 0 tok = 0.0% of 1000k   (free: 100.0%, ~1000000 tok)
# The ONE caller whose entire job is deciding whether to recycle would be told it had a full window.
#
# ★ 0 IS NOT A POSSIBLE ANSWER IN A LIVE SESSION — the system prompt alone is thousands of tokens —
# so a 0 here can only mean "I could not read the ledger". A meter that cannot distinguish
# EMPTY from CANNOT-MEASURE is worse than no meter, because the felt-sense it exists to override is
# at least known to be unreliable. ⇒ REFUSE, LOUDLY, ON STDERR, WITH A NON-ZERO EXIT: "I could not
# check" is BLOCKED, never a green number.
set -u

command -v jq >/dev/null 2>&1 || {
  echo "myctx: UNMEASURABLE — jq is not on PATH, so the token ledger cannot be read." >&2; exit 1; }

# It measures the Claude Code session it runs in, so it needs that session's id, which Claude Code puts
# in the environment of the commands it runs. A plain terminal has none: say what to do instead.
sid="${CLAUDE_CODE_SESSION_ID:-}"
if [ -z "$sid" ]; then
  echo "myctx: run this inside a Claude Code session: ask your agent to run ~/.claude/myctx.sh." >&2
  echo "       It measures the session it runs in, and this shell is not one (CLAUDE_CODE_SESSION_ID is not set)." >&2
  exit 1
fi
# Quote the search root: an unquoted ~/.claude/projects breaks on a HOME containing spaces, which
# is not exotic on macOS.
f=$(find "$HOME/.claude/projects" -name "$sid.jsonl" 2>/dev/null | head -1)
[ -z "$f" ] && { echo "myctx: UNMEASURABLE — no transcript for session $sid" >&2; exit 1; }

# ── THE WINDOW: the real one, never a guess that looks like a measurement ──────────────────────────
#   1. what the status line recorded for this session ($KIJITO_LC_DIR/ctx-window.<session id>): Claude
#      Code hands the status line context_window.context_window_size, and statusline-context.sh writes it;
#   2. else CTX_WINDOW (tokens, e.g. 200000), for sessions without the kijito-tools status line;
#   3. else 1,000,000, with a note on stderr saying it is assumed.
# On a 1M session all three agree, so its figure is unchanged. On a 200k session step 1 or 2 turns
# "15% of 1000k" into "75% of 200k", which is the number the recycle target is about.
# ⛔ AND THE WINDOW IS THE AUTO-COMPACT WINDOW when the status line could tell (line 2 of the record; see
# statusline-context.sh's header): on a 1M model on `auto` it is 400K, and compaction runs a little before it
# (about 367K), so 60% of the 1M maximum lies past the compaction (the fifth cold eval, stall 1). The status line,
# recycle-hint.sh and this script then divide by the same window, so self-clear.sh, which logs this figure, logs
# the one the status line showed. The free figure is what is left IN THAT WINDOW, not before compaction, which
# comes a little sooner (a review, 2026-12-17).
win=""; cwin=""; maxw=""
case "$sid" in *[!A-Za-z0-9_-]*) ;; *)
  rec="${KIJITO_LC_DIR:-$HOME/.claude/.lifecycle}/ctx-window.$sid"
  if [ -r "$rec" ]; then
    w=$(head -n1 "$rec" 2>/dev/null | tr -d '[:space:]')
    case "$w" in ''|*[!0-9]*) ;; *) [ "$w" -gt 0 ] 2>/dev/null && win=$w ;; esac
    c=$(sed -n 2p "$rec" 2>/dev/null | tr -d '[:space:]')
    case "$c" in ''|*[!0-9]*) ;; *) [ -n "$win" ] && [ "$c" -gt 0 ] 2>/dev/null && [ "$c" -le "$win" ] && cwin=$c ;; esac
  fi ;;
esac
# The maximum stays in the line when the auto-compact window is smaller.
[ -n "$cwin" ] && [ "$cwin" -lt "$win" ] && { maxw=$win; win=$cwin; }
if [ -z "$win" ] && [ -n "${CTX_WINDOW:-}" ]; then
  case "$CTX_WINDOW" in
    *[!0-9]*) echo "myctx: ignoring CTX_WINDOW='$CTX_WINDOW' (not a whole number of tokens)" >&2 ;;
    *) [ "$CTX_WINDOW" -gt 0 ] 2>/dev/null && win=$CTX_WINDOW ;;
  esac
fi
# ⛔ AN ASSUMED WINDOW MUST NOT READ LIKE A MEASURED ONE. On a 200k session "15.0% of 1000k" is a real
# token count over a guessed denominator, and the true share is five times that. A note on stderr alone
# was not enough: the figure on stdout looked exactly like a measurement. So when the window is assumed,
# the stdout line itself says so and adds the 200k reading, and stderr says WHY nothing recorded the
# window (so the person can fix the cause, not just the symptom).
assumed=""
if [ -z "$win" ]; then
  win=1000000; assumed=1
  _set="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  _sl=$(jq -r 'if (.statusLine | type) == "object" then (.statusLine.command // "") elif .statusLine == null then "" else (.statusLine | tostring) end' "$_set" 2>/dev/null)
  case "$_sl" in
    *statusline-context.sh*) _why="the kijito-tools status line has not recorded a window for this session yet (it records it each time it draws; a headless claude -p never draws one, and a Claude Code too old to pass context_window_size never sends it)" ;;
    '') _why="no status line is configured, so nothing records the window (the kijito-tools status line does: npx kijito-tools --statusline)" ;;
    *)  _why="your status line is not kijito-tools', so nothing records the window (to switch: npx kijito-tools --statusline)" ;;
  esac
  echo "myctx: window assumed 1000k, NOT measured: $_why. Set CTX_WINDOW=<tokens> (e.g. 200000) in the env block of settings.json if yours is smaller." >&2
fi
used=$(jq -s 'map(select(.type=="assistant" and .message.usage!=null).message.usage)|last // {}
              |(.input_tokens//0)+(.cache_read_input_tokens//0)+(.cache_creation_input_tokens//0)' "$f")

# Refuse rather than report. `0` is folded in with empty/null deliberately — see the header.
case "$used" in
  ''|null|0)
    echo "myctx: UNMEASURABLE — this session's token ledger is not populated yet (no assistant turn" >&2
    echo "       has been flushed to the transcript). NORMAL on the first tool call of a session." >&2
    echo "       Read the live <total_tokens> count instead. DO NOT read this as 0%." >&2
    exit 1 ;;
  *[!0-9]*)
    echo "myctx: UNMEASURABLE — non-numeric ledger value ('$used')" >&2
    exit 1 ;;
esac

# A window over 200k that the status line recorded with no auto-compact window (no used_percentage in its feed, or a
# Claude Code before v2.1.336): the figure is of the maximum, and Claude Code may compact well before it. Say so,
# truly for every version (a review, 2026-12-17): the 400K `auto` window on a 1M model starts at 2.1.334 (model-config:
# "You run a Claude Code version before v2.1.334 | 1M", among other cases that raise it), and a session launched with
# --autocompact 1M has a 1M window too.
unknown=""; [ -z "$assumed" ] && [ -z "$cwin" ] && [ "$win" -gt 200000 ] && unknown=1
awk -v u="$used" -v w="$win" -v a="$assumed" -v m="$maxw" -v k="$unknown" 'BEGIN{
  if (m != "") printf "context: %d tok = %.1f%% of %dk, this session'"'"'s auto-compact window (model maximum %dk; Claude Code compacts a little before the window)   (free: %.1f%%, ~%d tok left in the auto-compact window)", u, u/w*100, w/1000, m/1000, (1-u/w)*100, w-u
  else printf "context: %d tok = %.1f%% of %dk   (free: %.1f%%, ~%d tok)", u, u/w*100, w/1000, (1-u/w)*100, w-u
  if (k != "") printf "   [of the model'"'"'s maximum window, not of the auto-compact window, which it did not report: on Claude Code 2.1.334 or later a 1M model on auto usually has a 400k auto-compact window, so there the recycle target is about 240k tokens; before 2.1.334, or launched with --autocompact 1M, the window is the 1M maximum]"
  # No "=" in this suffix: self-clear.sh reads the figure after the line'"'"'s only "=".
  if (a != "") { if (u <= 200000) printf "   [window ASSUMED, not measured: on a 200k window this is %.1f%%]", u/200000*100
                 else printf "   [window ASSUMED, not measured: more than 200k tokens, so not a 200k window]" }
  printf "\n" }'
