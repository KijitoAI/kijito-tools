#!/usr/bin/env bash
# Once the status line has MEASURED an armed pane's context past the recycle target (about 60%), the
# PostToolUse hook recycle-hint.sh adds ONE line of context: measure with myctx.sh and, at the next clean
# boundary, run the memory pass and self-clear. Once per crossing per session, and nothing anywhere else: not
# under the target, not on an unarmed pane, not for a headless claude or a subagent in the pane, not when the
# window was assumed rather than measured (no record), not with the kill switch, and silent with exit 0 on any
# input it cannot read.
#
# WHY THIS EXISTS (the fourth cold eval, 2026-12-16, stall 3). Measuring was the agent's job alone: the
# snippet's "When to measure" rule was all that stood between an agent and running past the target into a
# compaction, and the status line computed the figure but only the person saw it.
#
# The REAL hook runs under a REAL pane of a private tmux server (its own -S socket), as the child of a stand-in
# `claude` whose argv carries the flags the ownership check reads (as in armed_compact_test.sh). The status line
# and the installer run for real in scratch homes.
#
#   bash tests/recycle_hint_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed."; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed - the hook writes its output with jq."; exit 0; }
[ -f "$SD/recycle-hint.sh" ] || { red "there is no providers/claude/scripts/recycle-hint.sh"; echo; echo "passed: $pass   failed: $fail"; exit 1; }

T="$(mktemp -d)"; SOCK="$T/t.sock"
tm() { env -u TMUX -u TMUX_PANE tmux -S "$SOCK" "$@"; }   # the private server, and only it
trap 'tm kill-server 2>/dev/null; rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/home" "$T/proj" "$T/lc" "$T/bin" "$T/out" "$T/in"
echo tester > "$T/proj/.kijito_persona"
# Nothing named claude on the panes' PATH but a stub that refuses: no real CLI can start in this test.
printf '#!/usr/bin/env bash\necho "not the real claude" >&2; exit 1\n' > "$T/bin/claude"; chmod +x "$T/bin/claude"
# A stand-in for Claude Code: its argv carries the flags; it runs the hook as its child with stdin from $IN and
# keeps the hook's stdout, stderr and exit code under out/<tag>.
cat > "$T/claude" <<EOF
#!/usr/bin/env bash
bash "$SD/recycle-hint.sh" < "\$IN" > "$T/out/\$TAG" 2> "$T/out/\$TAG.err"; echo \$? > "$T/out/\$TAG.rc"
EOF
chmod +x "$T/claude"
ptu() {  # $1 = session id, $2 = extra JSON fields -> a PostToolUse input as Claude Code sends it
  printf '{"session_id":"%s","transcript_path":"/nonexistent","cwd":"%s","permission_mode":"default","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"x","stderr":"","interrupted":false},"tool_use_id":"toolu_1"%s}' "$1" "$T/proj" "${2:-}"
}
for s in s1 s2 s3 s4 s5 s6 s7 s9 s10 s11 s12 s13 s14 s15 s16 s17 s18 s19; do ptu "$s" > "$T/in/$s.json"; done
ptu s4 ',"agent_id":"a4d2c8f1e0b3a297","agent_type":"Explore"' > "$T/in/s4sub.json"
printf 'this is not json {' > "$T/in/broken.txt"
printf '{"hook_event_name":"PostToolUse","tool_name":"Read"}' > "$T/in/nosid.json"
# A transcript whose last assistant turn used 150000 tokens, for the status line.
mkdir -p "$T/home/.claude/projects/p"
printf '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":140000,"cache_creation_input_tokens":9000}}}\n' > "$T/tr150.jsonl"
printf '{"type":"user","message":{"content":"hi"}}\n' > "$T/tr0.jsonl"
# 220200 tokens: 55% of a 400k auto-compact window, 22% of 1M; 240000 tokens: 60% of 400k (a 1M model on `auto`:
# Claude Code's auto-compact window is 400K and compaction runs at about 367K; model-config docs; a review, 2026-12-17).
printf '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":219200,"cache_creation_input_tokens":0}}}\n' > "$T/tr220.jsonl"
printf '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":239000,"cache_creation_input_tokens":0}}}\n' > "$T/tr240.jsonl"
printf '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":249000,"cache_creation_input_tokens":0}}}\n' > "$T/tr250.jsonl"
printf '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":251000,"cache_creation_input_tokens":0}}}\n' > "$T/tr252.jsonl"

cat > "$T/pane.sh" <<EOF
#!/usr/bin/env bash
export HOME="$T/home" KIJITO_LC_DIR="$T/lc" CLAUDE_PROJECT_DIR="$T/proj" PATH="$T/bin:\$PATH"
unset KIJITO_AUTOCATCHUP CLAUDE_CODE_SESSION_ID
cd "$T/proj"
rec() { printf '%s %s\n' "\$2" "\$3" > "$T/lc/ctx-used.\$1"; }
run() { local tag=\$1 in=\$2; shift 2; TAG=\$tag IN=\$in bash "$T/claude" "\$@"; }
# Not armed yet.
rec s1 130000 200000; run unarmed "$T/in/s1.json" --model opus
rec s14 130000 200000; KIJITO_AUTOCATCHUP=1 run envarmed "$T/in/s14.json" --model opus   # armed by the environment (claude-armed.sh)
rec s15 130000 200000; printf '130000 200000' > "$T/lc/ctx-used.s15"; KIJITO_AUTOCATCHUP=1 run nonewline "$T/in/s15.json" --model opus
bash "$SD/arm-session.sh" --pane "\$TMUX_PANE" on > "$T/arm.out" 2>&1   # a plain shell names its own pane
run cross1 "$T/in/s1.json" --model opus            # 65%: the line
run again "$T/in/s1.json" --model opus             # same crossing: nothing
rec s1 100000 200000; run under "$T/in/s1.json" --model opus     # 50% (after a compaction): nothing
rec s1 140000 200000; run cross2 "$T/in/s1.json" --model opus    # 70%: a new crossing, the line again
rec s2 150000 200000; run headless "$T/in/s2.json" -p "do a thing"
rec s4 150000 200000; run subagent "$T/in/s4sub.json" --model opus
[ -e "$T/lc/ctx-hinted.s4" ] && echo marker > "$T/out/s4mark"
run main4 "$T/in/s4.json" --model opus             # the same session's main conversation: the line
run norecord "$T/in/s3.json" --model opus          # nothing recorded the figure (an assumed window)
rec s5 150000 200000; CLAUDE_CODE_SESSION_ID=s5 run broken "$T/in/broken.txt" --model opus
rec s6 119999 200000; run below "$T/in/s6.json" --model opus      # 59.99%: under the target
rec s13 120000 200000; run at60 "$T/in/s13.json" --model opus     # exactly 60%: the line
printf 'garbage\n' > "$T/lc/ctx-used.s12"; run garbage "$T/in/s12.json" --model opus
rec s7 150000 200000; touch "$T/lc/STOP"; run stopped "$T/in/s7.json" --model opus; rm -f "$T/lc/STOP"
run unstopped "$T/in/s7.json" --model opus         # the kill switch gone: the line
rec s8 150000 200000; CLAUDE_CODE_SESSION_ID=s8 run envsid "$T/in/nosid.json" --model opus   # the id from the environment
# Parallel tool calls: PostToolUse runs once per tool, at the same time. Exactly one may speak.
rec s9 150000 200000
for i in 1 2 3 4 5 6; do run "par\$i" "$T/in/s9.json" --model opus & done; wait
# The status line records the figure, and the hook reads it (end to end).
printf '{"session_id":"s10","model":{"display_name":"M"},"context_window":{"context_window_size":200000},"transcript_path":"$T/tr150.jsonl"}' \
  | bash "$SD/statusline-context.sh" > /dev/null 2>&1
run e2e "$T/in/s10.json" --model opus
printf '{"session_id":"s11","model":{"display_name":"M"},"transcript_path":"$T/tr150.jsonl"}' \
  | bash "$SD/statusline-context.sh" > /dev/null 2>&1                       # no window passed: assumed 1M
run e2e-assumed "$T/in/s11.json" --model opus
# A 1M model on `auto`: Claude Code's used_percentage is of the 400K auto-compact window, as the docs give it
# (total_input_tokens * 100 / 400000): 60 at 240,000 (the line), 55 at 220,200 (under the target: nothing).
printf '{"session_id":"s16","version":"2.1.340","model":{"display_name":"M"},"context_window":{"context_window_size":1000000,"total_input_tokens":240000,"used_percentage":60},"transcript_path":"$T/tr240.jsonl"}' \
  | bash "$SD/statusline-context.sh" > /dev/null 2>&1
run e2e400 "$T/in/s16.json" --model opus
printf '{"session_id":"s18","version":"2.1.340","model":{"display_name":"M"},"context_window":{"context_window_size":1000000,"total_input_tokens":220200,"used_percentage":55},"transcript_path":"$T/tr220.jsonl"}' \
  | bash "$SD/statusline-context.sh" > /dev/null 2>&1
run e2e400-55 "$T/in/s18.json" --model opus
# One crossing, with a render whose used_percentage is null in the middle (a review, 2026-12-17): 60% of 400k (the
# line), then null at 250,000 (the window must be kept: 62%, same crossing), then 63% at 252,000. One line, not two.
sl19() { printf '{"session_id":"s19","version":"2.1.340","model":{"display_name":"M"},"context_window":{"context_window_size":1000000,"total_input_tokens":%s,"used_percentage":%s},"transcript_path":"%s"}' "\$1" "\$2" "\$3" | bash "$SD/statusline-context.sh" > /dev/null 2>&1; }
sl19 240000 60 "$T/tr240.jsonl"; run null1 "$T/in/s19.json" --model opus
sl19 250000 null "$T/tr250.jsonl"; run null2 "$T/in/s19.json" --model opus
sl19 252000 63 "$T/tr252.jsonl"; run null3 "$T/in/s19.json" --model opus
# The same feed without used_percentage: the maximum, as before (22% of 1M: under the target).
printf '{"session_id":"s17","model":{"display_name":"M"},"context_window":{"context_window_size":1000000,"total_input_tokens":220200},"transcript_path":"$T/tr220.jsonl"}' \
  | bash "$SD/statusline-context.sh" > /dev/null 2>&1
run e2e1m-nofield "$T/in/s17.json" --model opus
bash "$SD/arm-session.sh" --pane "\$TMUX_PANE" off > "$T/disarm.out" 2>&1
rec s3 150000 200000; run disarmed "$T/in/s3.json" --model opus
sleep 1; echo done > "$T/done"; sleep 30
EOF
chmod +x "$T/pane.sh"
tm new-session -d -s hint -x 160 -y 40 "env -i HOME='$T/home' PATH='$T/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH}' TMUX=\"\$TMUX\" TMUX_PANE=\"\$TMUX_PANE\" bash --noprofile --norc '$T/pane.sh'"
for _ in $(seq 1 300); do [ -f "$T/done" ] && break; sleep 0.1; done
[ -f "$T/done" ] || { red "the pane script never finished: $(cat "$T/arm.out" 2>/dev/null)"; echo; echo "passed: $pass   failed: $fail"; exit 1; }
grep -q "AUTONOMY ON" "$T/arm.out" && grn "the test pane is armed (arm-session.sh on)" || red "could not arm the test pane: $(cat "$T/arm.out")"

said() { [ -s "$T/out/$1" ]; }
rc0() { [ "$(cat "$T/out/$1.rc" 2>/dev/null)" = 0 ]; }

echo "the line, when it is due:"
o=$(cat "$T/out/cross1" 2>/dev/null)
if [ "$(printf '%s\n' "$o" | grep -c .)" = 1 ] \
   && jq -e '.hookSpecificOutput.hookEventName == "PostToolUse" and (.hookSpecificOutput.additionalContext | type == "string")
             and (keys == ["hookSpecificOutput"])' <<<"$o" >/dev/null 2>&1; then
  grn "armed, 65% of a measured 200k window: one JSON object, hookSpecificOutput.additionalContext for PostToolUse"
else red "armed, 65%: '$o'"; fi
ctx=$(jq -r '.hookSpecificOutput.additionalContext' <<<"$o" 2>/dev/null)
if [ "$(printf '%s' "$ctx" | grep -c '')" = 1 ] && grep -qF 'is 65% of its 200k window' <<<"$ctx" && grep -q 'about 60%' <<<"$ctx" \
   && grep -qF 'Measure with ~/.claude/myctx.sh' <<<"$ctx" && grep -qF 'at the next clean boundary' <<<"$ctx" \
   && grep -qF '/kijito-qa-memory' <<<"$ctx" && grep -qF '~/.claude/self-clear.sh' <<<"$ctx"; then
  grn "one line: 65% of 200k, past about 60%; measure with myctx.sh; at the next clean boundary, the memory pass, then self-clear"
else red "the line: '$ctx'"; fi
rc0 cross1 && grn "exit 0" || red "exit $(cat "$T/out/cross1.rc")"
said cross2 && grep -qF 'is 70% of its 200k window' "$T/out/cross2" && grn "back under the target, then over it again: a new crossing, the line again (70%)" \
  || red "the second crossing: '$(cat "$T/out/cross2")'"
said main4 && grn "the subagent's session, in its main conversation: the line (the subagent's silence was the agent_id)" \
  || red "main conversation after a subagent call: silent"
said unstopped && grn "the kill switch removed: the line (its silence was the kill switch)" || red "after the kill switch: silent"
said envarmed && grn "a pane the environment arms (KIJITO_AUTOCATCHUP=1, as claude-armed.sh sets it), with no arm marker: the line" \
  || red "env-armed pane: silent"
said nonewline && grn "a record without a trailing newline is read" || red "a record without a newline: silent"
said at60 && grn "exactly 60% (120000 of 200000) is past the target: the line" || red "60%: silent"
said envsid && grn "the session id from CLAUDE_CODE_SESSION_ID, which Claude Code sets for hook commands: the line" \
  || red "env session id: '$(cat "$T/out/envsid")'"
said e2e && grep -qF 'is 75% of its 200k window' "$T/out/e2e" \
  && grn "end to end: the status line recorded 150000 of 200000 and the hook said 75%" || red "end to end: '$(cat "$T/out/e2e")' record: '$(cat "$T/lc/ctx-used.s10" 2>/dev/null)'"
o=$(jq -r '.hookSpecificOutput.additionalContext' "$T/out/e2e400" 2>/dev/null)
grep -qF "is 60% of this session's 400k auto-compact window (Claude Code compacts a little before it; the model's maximum is 1000k)" <<<"$o" \
  && grn "a 1M model on auto (docs-shaped feed, 60% at 240,000): the hook spoke at 60% of the 400k auto-compact window (24% of 1M)" \
  || red "1M on auto at 240K: '$o' record: '$(cat "$T/lc/ctx-used.s16" 2>/dev/null)'"
! grep -qF 'compacts this session at' <<<"$o" && grn "the line no longer names the window as where Claude Code compacts" || red "old wording: '$o'"
grep -q 'CTXHINT pct=60 used=240000 window=400000 max=1000000' "$T/lc/lifecycle.log" 2>/dev/null \
  && grn "the lifecycle log names both windows (CTXHINT ... window=400000 max=1000000)" || red "CTXHINT line: $(grep CTXHINT "$T/lc/lifecycle.log" | tail -1)"
said null1 && ! said null2 && ! said null3 \
  && grn "one crossing with a null used_percentage render in it: one line (the kept window kept the crossing's marker)" \
  || red "null mid-crossing: null1=$(said null1 && echo spoke) null2=$(said null2 && echo spoke) null3=$(said null3 && echo spoke); ctx-used '$(cat "$T/lc/ctx-used.s19" 2>/dev/null)'"
n=0; for i in 1 2 3 4 5 6; do said "par$i" && n=$((n+1)); done
[ "$n" = 1 ] && grn "six parallel tool calls over the target: exactly one line" || red "parallel tool calls: $n lines"

echo "silent, exit 0, everywhere else:"
for c in unarmed:"an unarmed pane" again:"the same crossing a second time" under:"under the target (50%)" \
         headless:"a headless claude -p in the armed pane" subagent:"a subagent (agent_id in the input)" \
         norecord:"no record: nothing measured the window" broken:"input that is not JSON" below:"59.99%" \
         garbage:"a record that is not two numbers" stopped:"the kill switch" e2e-assumed:"the status line had no window (assumed 1M)" \
         e2e1m-nofield:"a 1M feed without used_percentage at 220k (22% of the maximum, as before)" \
         e2e400-55:"a 1M model on auto at 220,200 tokens (Claude Code reports 55% of 400k: under the target)" \
         disarmed:"a pane turned off (arm-session.sh off)"; do
  tag=${c%%:*}; what=${c#*:}
  if [ ! -e "$T/out/$tag.rc" ]; then red "$what: the hook never ran"
  elif said "$tag"; then red "$what: it spoke: $(cat "$T/out/$tag")"
  elif [ -s "$T/out/$tag.err" ]; then red "$what: it wrote to stderr: $(cat "$T/out/$tag.err")"
  elif rc0 "$tag"; then grn "$what: silent, exit 0"
  else red "$what: exit $(cat "$T/out/$tag.rc")"; fi
done
[ -e "$T/out/s4mark" ] && red "a subagent's call left a marker (the main session would never get its line)" \
  || grn "a subagent's call leaves no marker"
[ -e "$T/lc/ctx-hinted.s1" ] && grn "the crossing's marker is kept while over the target" || red "no marker after the second crossing"
[ ! -e "$T/lc/ctx-used.s11" ] && grn "the status line records no figure when Claude Code gave it no window" \
  || red "a figure was recorded over an assumed window: $(cat "$T/lc/ctx-used.s11")"

echo "the status line's record:"
sl() {  # $1 = session id, $2 = extra context_window fields, $3 = transcript
  printf '{"session_id":"%s","model":{"display_name":"M"},"context_window":{%s},"transcript_path":"%s"}' "$1" "$2" "$3" \
    | (cd "$T/h2" && env -u TMUX_PANE -u CLAUDE_PROJECT_DIR HOME="$T/h2" KIJITO_LC_DIR="$T/lc2" bash "$SD/statusline-context.sh" 2>/dev/null)
}
mkdir -p "$T/h2"
sl r1 '"context_window_size":200000' "$T/tr150.jsonl" > /dev/null
[ "$(cat "$T/lc2/ctx-used.r1" 2>/dev/null)" = "150000 200000" ] && grn "a measured window and a real count: '<used> <window>' in ctx-used.<session id>" \
  || red "record: '$(cat "$T/lc2/ctx-used.r1" 2>/dev/null)'"
sl r2 '"context_window_size":200000' "$T/tr0.jsonl" > /dev/null
[ ! -e "$T/lc2/ctx-used.r2" ] && grn "no assistant turn in the ledger yet: no figure recorded" || red "a zero figure was recorded: $(cat "$T/lc2/ctx-used.r2")"
sl '../x' '"context_window_size":200000' "$T/tr150.jsonl" > /dev/null
[ -z "$(find "$T" -name 'ctx-used.*x*' 2>/dev/null)" ] && grn "a session id with path characters writes no record" || red "unsafe id wrote: $(find "$T" -name 'ctx-used.*x*')"
touch -t 202001010000 "$T/lc2/ctx-used.r1"
sl r1 '"context_window_size":200000' "$T/tr150.jsonl" > /dev/null
[ -z "$(find "$T/lc2/ctx-used.r1" -newer "$T/tr150.jsonl" 2>/dev/null)" ] && grn "an unchanged figure is not rewritten on every render" \
  || red "the record was rewritten although nothing changed"
out=$(sl r3 '"context_window_size":200000' "$T/tr150.jsonl" | sed 's/\x1b\[[0-9;]*m//g')
[ "$out" = "M · ctx 150k/200k (75%)" ] && grn "the status line itself is unchanged: '$out'" || red "status line output: '$out'"

echo "outside tmux:"
printf '%s %s\n' 150000 200000 > "$T/lc/ctx-used.s1"; rm -f "$T/lc/ctx-hinted.s1"
o=$(env -u TMUX -u TMUX_PANE -u WTMUX_PANE HOME="$T/home" KIJITO_LC_DIR="$T/lc" bash "$SD/recycle-hint.sh" < "$T/in/s1.json" 2>&1); rc=$?
[ -z "$o" ] && [ "$rc" = 0 ] && [ ! -e "$T/lc/ctx-hinted.s1" ] && grn "no multiplexer pane: silent, exit 0, no marker" || red "outside tmux: rc=$rc '$o'"

echo "the installer merges the hook like the others:"
IH="$T/ih"; mkdir -p "$IH/.claude" "$T/iproj"
printf '{"hooks":{"PostToolUse":[{"matcher":"Edit|Write","hooks":[{"type":"command","command":"bash ~/bin/lint.sh"}]}]}}\n' > "$IH/.claude/settings.json"
inst() { (cd "$T/iproj" && env -u TMUX -u TMUX_PANE HOME="$IH" PATH="/usr/bin:/bin:${PATH}" bash "$REPO/providers/claude/install.sh" "$@" > "$T/out/install.txt" 2>&1); }
inst; rc=$?
ptu_hooks() { jq -c '[.hooks.PostToolUse[] | {m: .matcher, c: [.hooks[].command], t: [.hooks[].timeout]}]' "$IH/.claude/settings.json"; }
want="[{\"m\":\"Edit|Write\",\"c\":[\"bash ~/bin/lint.sh\"],\"t\":[null]},{\"m\":\"*\",\"c\":[\"bash $IH/.claude/recycle-hint.sh\"],\"t\":[10]}]"
[ "$rc" = 0 ] && [ "$(ptu_hooks)" = "$want" ] && grn "install: the user's own PostToolUse hook kept, ours added after it (matcher *, timeout 10)" \
  || red "install: rc=$rc $(ptu_hooks)"
[ -x "$IH/.claude/recycle-hint.sh" ] && grn "the hook script is installed to ~/.claude" || red "recycle-hint.sh not installed"
ls "$IH/.claude/"settings.json.bak.* >/dev/null 2>&1 && grn "settings.json was backed up first" || red "no backup of settings.json"
inst; rc=$?
[ "$rc" = 0 ] && [ "$(ptu_hooks)" = "$want" ] && grn "a second install adds nothing (no duplicate group)" || red "re-install: $(ptu_hooks)"
jq -e '[.hooks.SessionStart[].hooks[].command] | map(select(test("session-catchup-hint|kijito-connector-check"))) | length == 2' "$IH/.claude/settings.json" >/dev/null \
  && grn "the SessionStart hooks are still there" || red "SessionStart hooks: $(jq -c .hooks.SessionStart "$IH/.claude/settings.json")"
grep -q 'a PostToolUse hook that tells an' "$T/out/install.txt" && grn "the installer says it sets the PostToolUse hook" || red "installer output does not name the hook"

echo "the commands the line names are allowed by the loop's list:"
for r in 'Bash(~/.claude/myctx.sh *)' 'Bash(~/.claude/self-clear.sh *)' 'Skill(kijito-qa-memory)'; do
  jq -e --arg r "$r" '.allow | index($r) != null' "$REPO/providers/claude/loop-permissions.json" >/dev/null \
    && grn "the loop's allow list has $r" || red "the loop's allow list lacks $r"
done

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
