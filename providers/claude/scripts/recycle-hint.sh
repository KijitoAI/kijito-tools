#!/usr/bin/env bash
# PostToolUse hook → on an ARMED pane, once per crossing, one line of context: the measured context has passed
# the self-clear target, so measure with myctx.sh and, at the next clean boundary, run the memory pass and
# self-clear. Silent everywhere else.
#
# WHY THIS EXISTS (the fourth cold eval, 2026-12-16, stall 3). The loop recycles at about 60% of the measured
# window, but only when the agent measures: self-clear.sh never measures, and the snippet's "When to measure"
# rule was all that stood between an agent and running past the target into a compaction. The status line
# measures after every turn (the same token ledger myctx.sh reads), but only the person saw it. So the status
# line now also records the figure, in $KIJITO_LC_DIR/ctx-used.<session id> as "<used tokens> <window>", and only
# when Claude Code handed it the window (measured, never the assumed 1M); this hook reads that file after each
# tool call.
#
# WHY PostToolUse AND NOT UserPromptSubmit. The context fills while the agent works through tool calls, and an
# unattended pane submits almost no prompts while it works: in an armed pane a prompt is the post-/clear
# catch-up, the heartbeat's idle nudge or the person. UserPromptSubmit would speak after the pane had gone idle;
# PostToolUse speaks between the tool calls that pushed it past the target. Its additionalContext reaches the
# agent next to that tool's result (Claude Code hooks docs, "Add context for Claude").
#
# ⛔ SILENT UNLESS ALL OF THESE HOLD:
#   · a record exists for this session and its figure is at or over the target (no record = nothing measured:
#     a status line of the person's own, a headless claude -p, or a Claude Code that does not pass the window);
#   · the hook runs in the main conversation, not in a subagent (the input carries agent_id there). A subagent
#     shares its parent's session id and pane, so one told to self-clear would clear its parent's pane;
#   · the kill switch is off, the pane is armed, and the claude that ran this hook is the pane's own interactive
#     session (lc_hook_owns_pane, as the SessionStart hook decides it: never a headless claude -p in the pane);
#   · no line was given yet for this crossing. The marker ctx-hinted.<session id> is made atomically when the
#     line is given (PostToolUse runs once per tool, in parallel for parallel calls, so only one may speak), and
#     removed once the figure is under the target again (after a compaction), so the next crossing speaks once.
# Any error, any input it cannot read: no output, exit 0. It runs after EVERY tool call in every session, so
# the common case (not in a multiplexer, no record, or under the target) reads one small file and stops.
TARGET=60   # percent of the measured window: the snippet's "about 60%", the status line's yellow

_in=$(cat 2>/dev/null)
exec 2>/dev/null
# Only a tmux (or wtmux) pane can be armed.
[ -n "${TMUX_PANE:-}" ] || [ -n "${WTMUX_PANE:-}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
# Claude Code sets CLAUDE_CODE_SESSION_ID for hook commands to the input's session_id; read the input only
# without it. The id becomes part of a file name, so only a plain id is accepted.
sid=${CLAUDE_CODE_SESSION_ID:-}
[ -n "$sid" ] || sid=$(printf '%s' "$_in" | jq -r '.session_id // empty' 2>/dev/null) || exit 0
case "$sid" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
LC="${KIJITO_LC_DIR:-$HOME/.claude/.lifecycle}"
rec="$LC/ctx-used.$sid"; mark="$LC/ctx-hinted.$sid"
[ -r "$rec" ] || exit 0
# "<used> <window>", or "<used> <auto-compact window> <maximum>" where the auto-compact window is smaller than the
# model's maximum (statusline-context.sh's header): the figure is the share of the auto-compact window, the same
# figure the status line shows and myctx.sh prints, so on a 1M model on `auto` (a 400K window, compaction at about
# 367K) it speaks at 240K, before the compaction.
used=""; win=""; max=""; read -r used win max _ < "$rec"   # (no trailing newline is fine: the values are checked next)
case "$used:$win" in *[!0-9:]*|:*|*:) exit 0 ;; esac
case "$max" in *[!0-9]*) exit 0 ;; esac
[ "$win" -gt 0 ] && [ "$used" -gt 0 ] || exit 0
pct=$(( used * 100 / win ))
if [ "$pct" -lt "$TARGET" ]; then
  [ -e "$mark" ] && rm -f "$mark"    # back under the target: the next crossing gets its one line
  exit 0
fi
[ -e "$mark" ] && exit 0             # this crossing already had its line
# A tmux pane with no arm marker, in a session the environment does not arm, is not armed (lc_is_armed would
# say the same after a tmux round trip): stop here, so a person's own session past the target pays nothing more.
if [ -n "${TMUX_PANE:-}" ] && [ ! -s "$LC/arm.$TMUX_PANE" ] && [ "${KIJITO_AUTOCATCHUP:-0}" != 1 ]; then exit 0; fi

# Over the target and not yet said: now the checks that cost more.
_ag=$(printf '%s' "$_in" | jq -r 'if type == "object" then (.agent_id // "") else error end' 2>/dev/null) || exit 0
[ -z "$_ag" ] || exit 0              # a subagent: never tell it to self-clear (it would clear its parent)
_kjt_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_kjt_lib="${KIJITO_LC_LIB:-$_kjt_dir/lifecycle-lib.sh}"
[ -f "$_kjt_lib" ] || _kjt_lib="$HOME/.claude/lifecycle-lib.sh"
# shellcheck source=/dev/null
. "$_kjt_lib" 2>/dev/null || exit 0
command -v lc_is_armed >/dev/null 2>&1 || exit 0
lc_stopped && exit 0
_pane=$(lc_self_pane 2>/dev/null)
case "$_pane" in wtmux-*|'') ;; *) [ -n "${TMUX:-}" ] || _pane="" ;; esac   # a tmux pane also needs $TMUX
[ -n "$_pane" ] || exit 0
lc_is_armed "$_pane" || exit 0
lc_hook_owns_pane "$_pane"; [ "$?" = 1 ] && exit 0                          # 2 = could not tell: as the SessionStart hook
( set -C; : > "$mark" ) 2>/dev/null || exit 0                               # another tool's hook spoke for this crossing

_of="of its $(( win / 1000 ))k window"
[ -n "$max" ] && [ "$max" -gt "$win" ] && _of="of this session's $(( win / 1000 ))k auto-compact window (Claude Code compacts a little before it; the model's maximum is $(( max / 1000 ))k)"
msg="[kijito-tools context check — from the PostToolUse hook the user installed; said once per crossing] This armed pane's context, as the status line last measured it, is ${pct}% ${_of}, past the self-clear target of about 60%. Measure with ~/.claude/myctx.sh and, at the next clean boundary, run the memory pass (/kijito-qa-memory) and then ~/.claude/self-clear.sh."
out=$(jq -nc --arg m "$msg" '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $m}}') || { rm -f "$mark"; exit 0; }
printf '%s\n' "$out"
lc_log CTXHINT "pct=$pct used=$used window=$win${max:+ max=$max} pane=$_pane"
exit 0
