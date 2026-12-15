#!/usr/bin/env bash
# myctx.sh measures against the session's REAL context window, not an assumed 1M.
#
# WHY THIS EXISTS. myctx.sh is the number an agent acts on ("recycle at about 60%"). It read the token
# count from the transcript and divided by CTX_WINDOW, default 1,000,000, so a 200k session at 150k tokens
# read "15.0% of 1000k" and never reached the target before auto-compact. The status line, which Claude
# Code hands the real window (context_window.context_window_size), also read the wrong field names and
# showed "/1m". Fixtures here are a 200k and a 1M session; the 1M figure must be byte-identical to what it
# was before the fix.
# Also pinned: outside a Claude Code session myctx.sh says to run it inside one (the installer used to end
# by telling a person to run it in a plain terminal, where it failed with "CLAUDE_CODE_SESSION_ID not set").
#
#   bash tests/context_window_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
H="$T/home"; LC="$H/.claude/.lifecycle"; mkdir -p "$H/.claude/projects/p" "$T/cwd"
ledger() {  # $1 = session id, $2 = tokens in the last assistant turn
  printf '{"type":"user"}\n{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":%d,"cache_creation_input_tokens":0}}}\n' \
    "$(( $2 - 1000 ))" > "$H/.claude/projects/p/$1.jsonl"
}
status_line() {  # $1 = session id, $2 = window, $3 = tokens -> the status line, colours stripped
  printf '{"session_id":"%s","model":{"display_name":"M"},"transcript_path":"%s","context_window":{"context_window_size":%s,"total_input_tokens":%s,"used_percentage":1}}' \
    "$1" "$H/.claude/projects/p/$1.jsonl" "$2" "$3" \
    | (cd "$T/cwd" && env -u TMUX_PANE -u KIJITO_LC_DIR -u CLAUDE_PROJECT_DIR HOME="$H" bash "$SD/statusline-context.sh" 2>/dev/null) \
    | sed 's/\x1b\[[0-9;]*m//g'
}
myctx() {  # extra env as args; stdout and stderr together
  (cd "$T/cwd" && env -u KIJITO_LC_DIR -u CTX_WINDOW -u CLAUDE_CODE_SESSION_ID HOME="$H" "$@" bash "$SD/myctx.sh" 2>&1)
}

echo "a 200k session:"
ledger s200 150000
out=$(status_line s200 200000 150000)
[[ "$out" == *"ctx 150k/200k (75%)"* ]] && grn "the status line shows 150k/200k (75%)" || red "status line on a 200k session: '$out'"
[ "$(cat "$LC/ctx-window.s200" 2>/dev/null)" = 200000 ] && grn "the status line recorded the window for the session" \
  || red "no window record: $(ls "$LC" 2>/dev/null | tr '\n' ' ')"
out=$(myctx CLAUDE_CODE_SESSION_ID=s200)
[[ "$out" == "context: 150000 tok = 75.0% of 200k   (free: 25.0%, ~50000 tok)" ]] && grn "myctx reports 75.0% of 200k" \
  || red "myctx on a 200k session: '$out'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s200 CTX_WINDOW=1000000)
[[ "$out" == *"75.0% of 200k"* ]] && grn "the recorded window outranks CTX_WINDOW" || red "CTX_WINDOW beat the record: '$out'"

echo "a 1M session (the figure must not change):"
ledger s1m 420000
out=$(status_line s1m 1000000 420000)
[[ "$out" == *"ctx 420k/1m (42%)"* ]] && grn "the status line shows 420k/1m (42%)" || red "status line on a 1M session: '$out'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s1m)
# Exactly what myctx printed for this ledger before the change (default window 1,000,000), and no note.
[ "$out" = "context: 420000 tok = 42.0% of 1000k   (free: 58.0%, ~580000 tok)" ] && grn "myctx on a 1M session is unchanged, with no note" \
  || red "myctx on a 1M session changed: '$out'"

echo "no window recorded:"
ledger snorec 150000
out=$(myctx CLAUDE_CODE_SESSION_ID=snorec CTX_WINDOW=200000)
[[ "$out" == "context: 150000 tok = 75.0% of 200k"* ]] && grn "CTX_WINDOW=200000 is used when nothing is recorded" || red "CTX_WINDOW ignored: '$out'"
out=$(myctx CLAUDE_CODE_SESSION_ID=snorec)
if [[ "$out" == *"15.0% of 1000k"* ]] && grep -q 'window assumed 1000k' <<<"$out" && grep -q 'CTX_WINDOW' <<<"$out"; then
  grn "nothing recorded and no CTX_WINDOW: 1M, and it says the window is assumed and how to set it"
else red "the 1M fallback is silent or wrong: '$out'"; fi
out=$(myctx CLAUDE_CODE_SESSION_ID=snorec CTX_WINDOW=lots)
[[ "$out" == *"ignoring CTX_WINDOW"* && "$out" == *"of 1000k"* ]] && grn "a CTX_WINDOW that is not a number is ignored, out loud" || red "bad CTX_WINDOW: '$out'"
printf 'garbage\n' > "$LC/ctx-window.snorec"
out=$(myctx CLAUDE_CODE_SESSION_ID=snorec CTX_WINDOW=200000)
[[ "$out" == *"75.0% of 200k"* ]] && grn "a record that is not a number is ignored" || red "garbage record used: '$out'"

echo "the record is safe and cheap:"
before=$(ls "$LC" | sort | tr '\n' ' ')
printf '{"session_id":"../../escape","model":{"display_name":"M"},"context_window":{"context_window_size":200000}}' \
  | (cd "$T/cwd" && env -u TMUX_PANE -u KIJITO_LC_DIR HOME="$H" bash "$SD/statusline-context.sh" >/dev/null 2>&1)
after=$(ls "$LC" | sort | tr '\n' ' ')
[ "$before" = "$after" ] && [ ! -e "$H/.claude/escape" ] && [ ! -e "$H/escape" ] && grn "a session id with path characters writes no record" \
  || red "an unsafe session id wrote a file: $after"
touch -t 202001010000 "$LC/ctx-window.s200"
status_line s200 200000 150000 >/dev/null
[ -z "$(find "$LC/ctx-window.s200" -newer "$H/.claude/projects/p/s200.jsonl" 2>/dev/null)" ] \
  && grn "an unchanged window is not rewritten on every render" || red "the record was rewritten although nothing changed"
status_line s200 1000000 150000 >/dev/null
[ "$(cat "$LC/ctx-window.s200")" = 1000000 ] && grn "a changed window is rewritten" || red "a changed window was not recorded"
out=$(printf '{"model":{"display_name":"Opus 5"},"context_window":{"used_tokens":420000,"total_tokens":1000000}}' \
  | (cd "$T/cwd" && env -u TMUX_PANE HOME="$H" bash "$SD/statusline-context.sh" 2>/dev/null) | sed 's/\x1b\[[0-9;]*m//g')
[ "$out" = "Opus 5 · ctx 420k/1m (42%)" ] && grn "the older used_tokens / total_tokens fields still work" || red "older field names: '$out'"

echo "outside a Claude Code session:"
out=$(myctx); rc=$?
if [ "$rc" != 0 ] && grep -q 'run this inside a Claude Code session' <<<"$out" && grep -q 'ask your agent to run ~/.claude/myctx.sh' <<<"$out"; then
  grn "no session id: it says to run it inside a Claude Code session (exit $rc)"
else red "no session id: rc=$rc '$out'"; fi

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
