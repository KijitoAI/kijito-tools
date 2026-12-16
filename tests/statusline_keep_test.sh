#!/usr/bin/env bash
# The installer keeps a status line that is the user's own, and myctx.sh says when its window is a guess.
#
# WHY THIS EXISTS. The README says the installer "leaves your existing settings alone", but it replaced any
# statusLine with its own (the backup kept the old one; nothing said so) (eval 2026-12-16, docs vs code).
# Keeping the user's status line has a cost, though: only ours records the window size myctx.sh divides
# by, so without it myctx assumed 1M, printed a confident "15.0% of 1000k" on a 200k session (really 75%),
# and said so only on stderr.
#
# What must hold:
#   installer  none or ours -> ours; someone else's -> kept, said so, with the way to switch; --statusline
#              -> ours, said so, the old one in the backup; nothing else in settings.json changes;
#   myctx.sh   a recorded window -> the line it always printed; no record -> the line itself says ASSUMED
#              and gives the 200k reading, and stderr names why nothing recorded the window;
#   self-clear logs the measured figure, and from an ASSUMED line both figures
#              (ctx=15.0%(window-assumed-1M;75.0%@200k)): the snippet has the agent act on the 200k one, so
#              logging 15% alone would record a pane that recycled at 75% as one that went at 15%. Checked
#              with a stub line and with the real myctx.sh over a scratch transcript.
#
#   bash tests/statusline_keep_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

T="$(mktemp -d)"; SOCK="$T/tmux.sock"
tm() { env -u TMUX -u TMUX_PANE tmux -S "$SOCK" "$@"; }       # the private server, and only it
trap 'tm kill-server 2>/dev/null; rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/proj"
inst() {  # $1 = HOME, rest = installer args
  local h="$1"; shift
  (cd "$T/proj" && env -u TMUX -u TMUX_PANE -u CLAUDE_CONFIG_DIR HOME="$h" PATH="/usr/bin:/bin:${PATH}" bash "$REPO/providers/claude/install.sh" "$@" 2>&1)
}
sl() { jq -c '.statusLine' "$1/.claude/settings.json"; }
OURS_RE='statusline-context\.sh'

echo "the installer and the status line:"
H1="$T/h1"; mkdir -p "$H1"
inst "$H1" >/dev/null
sl "$H1" | grep -q "$OURS_RE" && grn "a fresh install sets the kijito-tools status line" || red "fresh install: $(sl "$H1")"

H2="$T/h2"; mkdir -p "$H2/.claude"
cat > "$H2/.claude/settings.json" <<'JSON'
{"statusLine": {"type": "command", "command": "~/bin/my-status.sh", "padding": 2},
 "permissions": {"allow": ["Bash(npm test)"]}, "env": {"FOO": "bar"}, "model": "opus"}
JSON
out=$(inst "$H2")
[ "$(sl "$H2")" = '{"type":"command","command":"~/bin/my-status.sh","padding":2}' ] \
  && grn "someone else's status line is kept, byte for byte" || red "custom status line changed: $(sl "$H2")"
grep -q 'Kept your own status line (~/bin/my-status.sh)' <<<"$out" && grep -q -- '--statusline' <<<"$out" && grep -q 'CTX_WINDOW' <<<"$out" \
  && grn "the install says it kept it, what that costs (the window for myctx.sh) and how to switch (--statusline)" || red "keep message: $out"
jq -e '.permissions.allow == ["Bash(npm test)"] and .env.FOO == "bar" and .model == "opus"' "$H2/.claude/settings.json" >/dev/null \
  && grn "the rest of settings.json is untouched" || red "other keys changed: $(cat "$H2/.claude/settings.json")"
out=$(inst "$H2" --statusline)
sl "$H2" | grep -q "$OURS_RE" && grn "--statusline replaces it with ours" || red "--statusline: $(sl "$H2")"
bak=$(ls -t "$H2/.claude/"settings.json.bak.* 2>/dev/null | head -1)
grep -q 'replaced your status line (~/bin/my-status.sh)' <<<"$out" && [ -n "$bak" ] && grep -q 'my-status.sh' "$bak" \
  && grn "and says so, with the old one in the backup it names" || red "--statusline message/backup: $out"
out=$(inst "$H2")
sl "$H2" | grep -q "$OURS_RE" && ! grep -q 'Kept your own' <<<"$out" && grn "a re-install keeps ours as ours (no 'kept' message)" || red "re-install over ours: $out"

H3="$T/h3"; mkdir -p "$H3/.claude"
printf '{"statusLine": {"type": "command", "command": "bash /old/home/.claude/statusline-context.sh"}}\n' > "$H3/.claude/settings.json"
inst "$H3" >/dev/null
sl "$H3" | grep -qF "bash $H3/.claude/statusline-context.sh" && grn "an older copy of ours is updated to this install's path" || red "old ours: $(sl "$H3")"

H4="$T/h4"; mkdir -p "$H4/.claude"
printf '{"statusLine": {"type": "command", "command": "bash ~/bin/mine.sh; bash ~/.claude/statusline-context.sh"}}\n' > "$H4/.claude/settings.json"
inst "$H4" >/dev/null
sl "$H4" | grep -qF 'bash ~/bin/mine.sh; bash ~/.claude/statusline-context.sh' && grn "a command of the user's own that calls ours inside it is theirs: kept" \
  || red "composite status line replaced: $(sl "$H4")"

echo "myctx.sh with and without a recorded window:"
H="$T/m"; mkdir -p "$H/.claude/projects/p" "$H/.claude/.lifecycle"
ledger() { printf '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":%d,"cache_creation_input_tokens":0}}}\n' \
  "$(( $2 - 1000 ))" > "$H/.claude/projects/p/$1.jsonl"; }
myctx() { (cd "$T/proj" && env -u KIJITO_LC_DIR -u CTX_WINDOW -u CLAUDE_CONFIG_DIR HOME="$H" CLAUDE_CODE_SESSION_ID="$1" bash "$SD/myctx.sh" 2>"$T/err"); }
ledger rec 150000; printf '200000\n' > "$H/.claude/.lifecycle/ctx-window.rec"
[ "$(myctx rec)" = "context: 150000 tok = 75.0% of 200k   (free: 25.0%, ~50000 tok)" ] && [ ! -s "$T/err" ] \
  && grn "a recorded window: the same line as before, and nothing on stderr" || red "recorded: '$(myctx rec)' err='$(cat "$T/err")'"
ledger norec 150000
printf '{"statusLine": {"type": "command", "command": "~/bin/my-status.sh"}}\n' > "$H/.claude/settings.json"
out=$(myctx norec)
[[ "$out" == "context: 150000 tok = 15.0% of 1000k   (free: 85.0%, ~850000 tok)   [window ASSUMED, not measured: on a 200k window this is 75.0%]" ]] \
  && grn "no record: the line itself says the window is ASSUMED and gives the 200k reading (75.0%)" || red "assumed line: '$out'"
grep -q "window assumed 1000k, NOT measured: your status line is not kijito-tools'" "$T/err" && grep -q -- '--statusline' "$T/err" && grep -q 'CTX_WINDOW' "$T/err" \
  && grn "stderr: someone else's status line records nothing, and the two fixes" || red "stderr (custom status line): $(cat "$T/err")"
printf '{}\n' > "$H/.claude/settings.json"; myctx norec >/dev/null
grep -q 'no status line is configured' "$T/err" && grn "stderr: no status line at all" || red "stderr (none): $(cat "$T/err")"
printf '{"statusLine": {"type": "command", "command": "bash ~/.claude/statusline-context.sh"}}\n' > "$H/.claude/settings.json"; myctx norec >/dev/null
grep -q 'the kijito-tools status line has not recorded a window for this session yet' "$T/err" && grn "stderr: ours, not drawn yet (or claude -p)" || red "stderr (ours): $(cat "$T/err")"
ledger big 420000; out=$(myctx big)
[[ "$out" == *"42.0% of 1000k"*"[window ASSUMED, not measured: more than 200k tokens, so not a 200k window]" ]] \
  && grn "past 200k tokens it says the window cannot be 200k" || red "big: '$out'"

echo "self-clear logs the measured figure, and both figures from an ASSUMED line:"
if command -v tmux >/dev/null 2>&1; then
  LC="$T/lc"; mkdir -p "$LC"
  tm new-session -d -s sc -x 120 -y 20 "cat > /dev/null"
  P=$(tm list-panes -t sc -F '#{pane_id}' | head -1)
  printf '#!/usr/bin/env bash\necho "%s"\n' "context: 150000 tok = 15.0% of 1000k   (free: 85.0%, ~850000 tok)   [window ASSUMED, not measured: on a 200k window this is 75.0%]" > "$T/myctx-stub"
  chmod +x "$T/myctx-stub"
  # sc <session id> <myctx> -> self-clear's rc; the ctx= value it logged is in $got.
  sc_env() { env -u KIJITO_AUTOCATCHUP -u CTX_WINDOW -u CLAUDE_CONFIG_DIR TMUX="$SOCK,0,0" TMUX_PANE="$P" HOME="$T/m" KIJITO_LC_DIR="$LC" \
    KIJITO_LC_LIB="$SD/lifecycle-lib.sh" KIJITO_SELFCLEAR_DELAY=0.1 KIJITO_SEND_SETTLE=0.1 "$@"; }
  sc_env bash -c ". '$SD/lifecycle-lib.sh'; lc_marker_write '$P'"
  sc() {
    sc_env CLAUDE_CODE_SESSION_ID="$1" bash "$SD/kijito-qa-pass.sh" >/dev/null
    sc_env CLAUDE_CODE_SESSION_ID="$1" KIJITO_MYCTX="$2" bash "$SD/self-clear.sh" >/dev/null 2>&1; local rc=$?
    got=$(grep 'SELFCLEAR_FIRE' "$LC/lifecycle.log" | tail -1 | sed 's/.* ctx=//'); return "$rc"
  }
  sc sc1 "$T/myctx-stub"; rc=$?
  [ "$rc" = 0 ] && [ "$got" = '15.0%(window-assumed-1M;75.0%@200k)' ] \
    && grn "an ASSUMED line (stub): self-clear logged ctx=$got" || red "stub ASSUMED line: rc=$rc ctx=[$got]"
  # The real myctx.sh over scratch transcripts (ledger, above), with your own status line and no record.
  printf '{"statusLine": {"type": "command", "command": "~/bin/my-status.sh"}}\n' > "$T/m/.claude/settings.json"
  ledger sc2 150000; sc sc2 "$SD/myctx.sh"; rc=$?
  [ "$rc" = 0 ] && [ "$got" = '15.0%(window-assumed-1M;75.0%@200k)' ] \
    && grn "real myctx.sh, 150k tokens, no window record: self-clear logged ctx=$got" || red "real myctx, no record: rc=$rc ctx=[$got]"
  ledger sc3 420000; sc sc3 "$SD/myctx.sh"; rc=$?
  [ "$rc" = 0 ] && [ "$got" = '42.0%(window-assumed-1M;over-200k-tokens)' ] \
    && grn "real myctx.sh, 420k tokens, no window record: self-clear logged ctx=$got" || red "real myctx, over 200k: rc=$rc ctx=[$got]"
  ledger sc4 150000; printf '200000\n' > "$LC/ctx-window.sc4"; sc sc4 "$SD/myctx.sh"; rc=$?
  [ "$rc" = 0 ] && [ "$got" = '75.0%' ] \
    && grn "real myctx.sh, a recorded 200k window: self-clear logged ctx=$got (one figure, as before)" || red "real myctx, recorded: rc=$rc ctx=[$got]"
else echo "  (skipped: no tmux)"; fi

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
