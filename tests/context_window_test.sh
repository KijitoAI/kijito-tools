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
status_line() {  # $1 = session id, $2 = window, $3 = tokens, [$4 = used_percentage, default 1] -> the status line, colours stripped
  printf '{"session_id":"%s","model":{"display_name":"M"},"transcript_path":"%s","context_window":{"context_window_size":%s,"total_input_tokens":%s,"used_percentage":%s}}' \
    "$1" "$H/.claude/projects/p/$1.jsonl" "$2" "$3" "${4:-1}" \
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
out=$(status_line s1m 1000000 420000 42)   # compacting at the full window: used_percentage is 42 of 1M
[[ "$out" == *"ctx 420k/1m (42%)"* ]] && grn "the status line shows 420k/1m (42%)" || red "status line on a 1M session: '$out'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s1m)
# Exactly what myctx printed for this ledger before the change (default window 1,000,000), and no note.
[ "$out" = "context: 420000 tok = 42.0% of 1000k   (free: 58.0%, ~580000 tok)" ] && grn "myctx on a 1M session is unchanged, with no note" \
  || red "myctx on a 1M session changed: '$out'"

echo "a 1M model on auto: a 400K auto-compact window, as Claude Code's docs give it:"
# WHY (the fifth cold eval, 2026-12-16, stall 1). Everything divided by the model's maximum, so on a 1M model the
# 60% target (600K) lay past the compaction: at 367K the status line read 37% and the hint never spoke. Since
# Claude Code 2.1.336 used_percentage is total_input_tokens as a share of the auto-compact window, so the window
# it implies is the auto-compact window, and every figure is a share of that one.
# ⚠️ THE AUTO-COMPACT WINDOW IS NOT WHERE CLAUDE CODE COMPACTS (a review, 2026-12-17). On `auto` the window is 400K
# and "compaction runs at about 367K tokens" (model-config docs), so a docs-faithful feed sends
# total_input_tokens * 100 / 400000: 55 at 220,200 and 60 at 240,000. Those are the fixtures here; the texts call
# the window the auto-compact window and say Claude Code compacts a little before it.
feed() {  # $1 = session id, $2 = window, $3 = tokens, $4 = context_window extras, $5 = top-level extras
  printf '{"session_id":"%s","model":{"display_name":"M"},"transcript_path":"%s","context_window":{"context_window_size":%s,"total_input_tokens":%s%s}%s}' \
    "$1" "$H/.claude/projects/p/$1.jsonl" "$2" "$3" "${4:-}" "${5:-}" \
    | (cd "$T/cwd" && env -u TMUX_PANE -u KIJITO_LC_DIR -u CLAUDE_PROJECT_DIR HOME="$H" bash "$SD/statusline-context.sh" 2>/dev/null) \
    | sed 's/\x1b\[[0-9;]*m//g'
}
ledger s400 220200
out=$(feed s400 1000000 220200 ',"used_percentage":55' ',"version":"2.1.340"')
[[ "$out" == *"ctx 220k/400k (55%) · 1m max"* ]] && grn "220,200 tokens, Claude Code reports 55%: the status line shows 220k/400k (55%) and the 1m maximum ('$out')" \
  || red "status line, 1M on auto at 220,200 (55%): '$out'"
[ "$(head -n1 "$LC/ctx-window.s400")" = 1000000 ] && [ "$(sed -n 2p "$LC/ctx-window.s400" 2>/dev/null)" = 400364 ] \
  && grn "the record: the maximum on line 1 (older readers), the auto-compact window on line 2 (400364: 55% is a whole number)" \
  || red "record at 55%: '$(cat "$LC/ctx-window.s400" 2>/dev/null)'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s400)
[[ "$out" == "context: 220200 tok = 55.0% of 400k, this session's auto-compact window (model maximum 1000k; Claude Code compacts a little before the window)"* ]] \
  && grn "myctx.sh agrees with the status line: 55.0% of the 400k auto-compact window, the maximum named, compaction a little before it" \
  || red "myctx, 1M on auto at 220,200: '$out'"
grep -qF "left in the auto-compact window)" <<<"$out" && ! grep -q "before compaction" <<<"$out" \
  && grn "myctx's free figure is what is left in the auto-compact window, not 'before compaction'" || red "myctx free figure: '$out'"
ledger s400 240000
out=$(feed s400 1000000 240000 ',"used_percentage":60' ',"version":"2.1.340"')
[[ "$out" == *"ctx 240k/400k (60%) · 1m max"* ]] && [ "$(sed -n 2p "$LC/ctx-window.s400")" = 400000 ] \
  && grn "240,000 tokens, Claude Code reports 60%: 240k/400k (60%), the record's window 400000 (the recycle target)" \
  || red "1M on auto at 240,000 (60%): '$out' record '$(cat "$LC/ctx-window.s400")'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s400)
[[ "$out" == "context: 240000 tok = 60.0% of 400k, this session's auto-compact window"* ]] && grep -qF "~160000 tok left in the auto-compact window" <<<"$out" \
  && grn "myctx at 240,000: 60.0% of 400k, ~160000 tok left in the auto-compact window" || red "myctx at 240,000: '$out'"
[ "$(grep -o '=' <<<"$out" | grep -c .)" = 1 ] && grn "still exactly one '=' in myctx's line (self-clear.sh reads the figure after it)" || red "more than one '=': '$out'"
ledger s400 20000
out=$(feed s400 1000000 20000 ',"used_percentage":5' ',"version":"2.1.340"')
[[ "$out" == *"/400k ("*"· 1m max"* ]] && [ "$(sed -n 2p "$LC/ctx-window.s400")" = 400000 ] \
  && grn "after a compaction (5%, too coarse to work out a window) the session keeps its 400k window" || red "after a compaction: '$out' record '$(cat "$LC/ctx-window.s400")'"
# A used_percentage that is null (the docs: it "may be `null` early in the session"; after /compact the usage reads
# null or zeros until the next API call) or missing, on a 2.1.336+ feed, keeps the kept window (a review, 2026-12-17).
ledger s400 30000
out=$(feed s400 1000000 0 ',"used_percentage":null' ',"version":"2.1.340"')
[[ "$out" == *"ctx 30k/400k (8%) · 1m max"* ]] && [ "$(sed -n 2p "$LC/ctx-window.s400")" = 400000 ] \
  && grn "used_percentage null after a derived window: the 400k window is kept ('$out')" || red "null after a derived window: '$out' record '$(cat "$LC/ctx-window.s400")'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s400)
[[ "$out" == "context: 30000 tok = 7.5% of 400k, this session's auto-compact window"* ]] && ! grep -qF "of the model's maximum window" <<<"$out" \
  && grn "myctx after that null render: still of the 400k window, no 'maximum' note" || red "myctx after null: '$out'"
ledger s400 250000
out=$(feed s400 1000000 250000 '' ',"version":"2.1.340"')
[[ "$out" == *"ctx 250k/400k (62%) · 1m max"* ]] && [ "$(cat "$LC/ctx-used.s400")" = "250000 400000 1000000" ] \
  && grn "used_percentage missing at high usage: the window kept, ctx-used '250000 400000 1000000'" || red "missing at high usage: '$out' ctx-used '$(cat "$LC/ctx-used.s400")'"
ledger s400 25000
out=$(feed s400 1000000 25000 ',"used_percentage":null' ',"version":"2.1.335"')
[[ "$out" == *"ctx 25k/1m (2%)"* ]] && [ -z "$(sed -n 2p "$LC/ctx-window.s400")" ] \
  && grn "only a feed naming a version before 2.1.336 drops it" || red "v2.1.335 null: '$out' record '$(cat "$LC/ctx-window.s400")'"
# Near the maximum, a whole-number percentage at 10-20% is too coarse to tell a window from the maximum (a review,
# 2026-12-17): `--autocompact 1M` at 96,000 tokens (9.6%, sent as 10) implied 960,000 and showed "/960k · 1m max".
ledger sac 96000
out=$(feed sac 1000000 96000 ',"used_percentage":10' ',"version":"2.1.340"')
[[ "$out" == *"ctx 96k/1m (10%)" ]] && [ "$(sed -n 2p "$LC/ctx-window.sac")" = 1000000 ] \
  && grn "--autocompact 1M at 96,000 tokens (10%): the maximum, no '/960k · 1m max' ('$out')" || red "1M window at 10%: '$out' record '$(cat "$LC/ctx-window.sac")'"
out=$(myctx CLAUDE_CODE_SESSION_ID=sac)
[[ "$out" == "context: 96000 tok = 9.6% of 1000k   (free: 90.4%, ~904000 tok)" ]] && grn "myctx there: 9.6% of 1000k, no compaction claim" || red "myctx, 1M window at 10%: '$out'"
ledger sac12 115200
out=$(feed sac12 1000000 115200 ',"used_percentage":12' ',"version":"2.1.340"')
[[ "$out" == *"ctx 115k/1m (12%)" ]] && grn "the same at 12% (11.52 sent as 12 implies 960,000): the maximum" || red "1M window at 12%: '$out' record '$(cat "$LC/ctx-window.sac12")'"
ledger s900 180000
out=$(feed s900 1000000 180000 ',"used_percentage":20' ',"version":"2.1.340"')
[[ "$out" == *"ctx 180k/900k (20%) · 1m max"* ]] && grn "a real 900k window at 20% is still told apart from the maximum ('$out')" || red "900k at 20%: '$out'"
ledger s40 40000
out=$(feed s40 1000000 40000 ',"used_percentage":10' ',"version":"2.1.340"')
[[ "$out" == *"ctx 40k/400k (10%) · 1m max"* ]] && grn "a 400k window at 10% is still derived ('$out')" || red "400k at 10%: '$out'"
# Any window the feed implies is used as it comes, not only 400K: a feed implying 367K gives 367k.
ledger s367 220200
out=$(feed s367 1000000 220200 ',"used_percentage":60' ',"version":"2.1.340"')
[[ "$out" == *"ctx 220k/367k (60%) · 1m max"* ]] && [ "$(sed -n 2p "$LC/ctx-window.s367" 2>/dev/null)" = 367000 ] \
  && grn "any window the feed implies (here 367k): the status line and the record use it ('$out')" || red "a 367k-implying feed: '$out' record '$(cat "$LC/ctx-window.s367" 2>/dev/null)'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s367)
[[ "$out" == "context: 220200 tok = 60.0% of 367k, this session's auto-compact window (model maximum 1000k"* ]] \
  && grn "myctx.sh agrees: 60.0% of 367k" || red "myctx, a 367k-implying feed: '$out'"

ledger snof 220200
out=$(feed snof 1000000 220200)
[[ "$out" == *"ctx 220k/1m (22%)" ]] && grn "the same feed without used_percentage: the maximum, as before ('$out')" || red "no used_percentage: '$out'"
out=$(myctx CLAUDE_CODE_SESSION_ID=snof)
[[ "$out" == "context: 220200 tok = 22.0% of 1000k"* ]] && grep -qF "[of the model's maximum window, not of the auto-compact window" <<<"$out" \
  && grn "myctx.sh: 22.0% of 1000k, marked as a share of the maximum window" || red "myctx without a compaction window: '$out'"
grep -qF "on Claude Code 2.1.334 or later a 1M model on auto usually has a 400k auto-compact window" <<<"$out" \
  && grep -qF "before 2.1.334, or launched with --autocompact 1M, the window is the 1M maximum" <<<"$out" \
  && ! grep -qF "a 1M model compacts near 400k by default" <<<"$out" && [ "$(grep -o '=' <<<"$out" | grep -c .)" = 1 ] \
  && grn "the note is true on every version: 400k from 2.1.334 on auto, the maximum before it or with --autocompact 1M (a review, 2026-12-17)" \
  || red "the unknown-window note: '$out'"
ledger sold 220200
out=$(feed sold 1000000 220200 ',"used_percentage":22' ',"version":"2.1.335"')
[[ "$out" == *"ctx 220k/1m (22%)" ]] && [ -z "$(sed -n 2p "$LC/ctx-window.sold")" ] \
  && grn "before v2.1.336 used_percentage is of the maximum: no auto-compact window is claimed" || red "v2.1.335: '$out' record '$(cat "$LC/ctx-window.sold")'"
ledger slow 32000
out=$(feed slow 1000000 32000 ',"used_percentage":8')
[[ "$out" == *"ctx 32k/1m (3%)" ]] && [ -z "$(sed -n 2p "$LC/ctx-window.slow")" ] \
  && grn "at 8% no window is worked out (a whole-number percentage is too coarse there)" || red "8%: '$out' record '$(cat "$LC/ctx-window.slow")'"
ledger stiny 50000
out=$(feed stiny 1000000 50000 ',"used_percentage":60')
[ -z "$(sed -n 2p "$LC/ctx-window.stiny")" ] && grn "a window under 100K (the smallest Claude Code accepts) is not believed" || red "tiny window recorded: '$(cat "$LC/ctx-window.stiny")'"
ledger s200c 150000
out=$(feed s200c 200000 150000 ',"used_percentage":75')
[[ "$out" == *"ctx 150k/200k (75%)" ]] && grn "a 200k model whose auto-compact window is its maximum: unchanged ('$out')" || red "200k model: '$out'"
out=$(myctx CLAUDE_CODE_SESSION_ID=s200c)
[ "$out" = "context: 150000 tok = 75.0% of 200k   (free: 25.0%, ~50000 tok)" ] && grn "myctx on that 200k model: unchanged, no note" || red "myctx 200k: '$out'"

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
