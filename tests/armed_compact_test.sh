#!/usr/bin/env bash
# A compaction on an ARMED pane gets one line in the catch-up: the SessionStart hook adds it (measure now with
# myctx.sh; at or past the self-clear target of about 60%, the memory pass and self-clear at the next clean
# boundary; under it, carry on), and so does the auto-send prompt it fires. Never on startup or /clear, never on a
# pane nobody armed, never for a headless claude in an armed pane.
#
# WHY THIS EXISTS (the third cold eval, 2026-12-16, stall 3). The hook used to say only "Context was just
# compacted", the auto-send typed the plain catch-up prompt, and the pane carried on degraded, without a self-clear.
# AND WHY THE LINE CHANGED (the fifth cold eval, 2026-12-16). It then said every compaction meant "its context filled
# up before a measured self-clear" and to self-clear at the next clean boundary. Neither holds: Claude Code also
# compacts a conversation left idle (idleCompaction, on by default) and, on a current 1M-window model, near 400K by
# default; and right after a compaction myctx.sh reads a few percent, so "self-clear now" argued with the snippet's
# rule (recycle at about 60% or more). The line now says it is not always a missed measure, and to recycle only at
# or past the target.
#
# The REAL hook runs under a REAL pane of a private tmux server, as the child of a stand-in `claude` (the shape
# the harness gives it, as in autosend_owner_test.sh). The sender is replaced by a stub in a copy of the scripts
# dir, so the hook's hand-off (which source it passes) is read without typing into anything. The real sender is
# then run against a pane that reads one line into a file, so the prompt it types is read back exactly.
#
#   bash tests/armed_compact_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed."; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed - the hook parses its stdin with jq."; exit 0; }

T="$(mktemp -d)"; L="kjt_compact_$$"
trap 'tmux -L "$L" kill-server 2>/dev/null; rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/home" "$T/proj" "$T/lc" "$T/sd" "$T/bin" "$T/out"
echo tester > "$T/proj/.kijito_persona"
# Nothing named claude on the panes' PATH but a stub that refuses: no real CLI can start in this test.
printf '#!/usr/bin/env bash\necho "not the real claude" >&2; exit 1\n' > "$T/bin/claude"; chmod +x "$T/bin/claude"
# A copy of the scripts with the sender replaced by a stub that records its arguments.
cp "$SD"/* "$T/sd/"
# It runs detached (nohup &), so each record carries the case's TAG, which it inherits from the stand-in claude.
printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$TAG" "$*" >> "%s/out/autosend.args"\n' "$T" > "$T/sd/session-autosend.sh"

# A stand-in for Claude Code: its argv carries the flags, and it runs the SessionStart hook as its child
# with the source in $SRC, saving the hook's stdout as out/<tag>.
cat > "$T/claude" <<EOF
#!/usr/bin/env bash
printf '{"source":"%s","cwd":"%s"}' "\$SRC" "$T/proj" | bash "$T/sd/session-catchup-hint.sh" > "$T/out/\$TAG" 2>/dev/null
EOF
chmod +x "$T/claude"
cat > "$T/pane.sh" <<EOF
#!/usr/bin/env bash
export HOME="$T/home" KIJITO_LC_DIR="$T/lc" CLAUDE_PROJECT_DIR="$T/proj" PATH="$T/bin:\$PATH"
unset KIJITO_AUTOCATCHUP
bash "$T/sd/arm-session.sh" --pane "\$TMUX_PANE" on > "$T/arm.out" 2>&1   # a plain shell names its own pane
for s in startup clear compact; do SRC=\$s TAG=armed-\$s bash "$T/claude" --model opus; done
SRC=compact TAG=headless-compact bash "$T/claude" -p "do a thing"
bash "$T/sd/arm-session.sh" --pane "\$TMUX_PANE" off > "$T/disarm.out" 2>&1
SRC=compact TAG=unarmed-compact bash "$T/claude" --model opus
sleep 1; echo done > "$T/done"; sleep 30
EOF
chmod +x "$T/pane.sh"
tmux -L "$L" new-session -d -s hook -x 160 -y 40 "bash '$T/pane.sh'"
for _ in $(seq 1 150); do [ -f "$T/done" ] && break; sleep 0.1; done
[ -f "$T/done" ] || { red "the pane script never finished: $(cat "$T/arm.out" 2>/dev/null)"; echo; echo "passed: $pass   failed: $fail"; exit 1; }
grep -q "AUTONOMY ON" "$T/arm.out" || red "could not arm the test pane: $(cat "$T/arm.out")"

LINE='its context was just compacted'
echo "the hook's catch-up text:"
o=$(cat "$T/out/armed-compact")
if grep -q "$LINE" <<<"$o" && grep -qF 'Measure now with ~/.claude/myctx.sh' <<<"$o" && grep -qF '/kijito-qa-memory' <<<"$o" \
   && grep -qF '~/.claude/self-clear.sh' <<<"$o" && [ "$(grep -c "$LINE" <<<"$o")" = 1 ]; then
  grn "compact on an armed pane: one line (measure now with myctx.sh; memory pass, then self-clear)"
else red "compact on an armed pane: $(head -3 <<<"$o")"; fi
l=$(grep "$LINE" <<<"$o")
if grep -qF 'At or past the self-clear target (about 60%)' <<<"$l" && grep -qF 'under it, carry on with the work' <<<"$l"; then
  grn "the line agrees with the snippet's rule: self-clear only at or past about 60%, under it carry on"
else red "the line does not say to recycle only at the target: '$l'"; fi
if grep -qF 'not always a missed measure' <<<"$l" && grep -q 'idle for about an hour' <<<"$l" && grep -q 'near 400K' <<<"$l" \
   && ! grep -q 'filled up before a measured self-clear' <<<"$o"; then
  grn "it no longer calls every compaction a missed measure (idle compaction; a 1M model's default near 400K)"
else red "the old 'filled up before a measured self-clear' framing: '$l'"; fi
grep -q 'Context was just compacted' <<<"$o" && grn "the compaction line sits with the compaction notice" || red "no compaction notice: $(head -2 <<<"$o")"
for c in armed-startup armed-clear headless-compact unarmed-compact; do
  if [ ! -s "$T/out/$c" ]; then red "$c: the hook printed nothing"
  elif grep -q "$LINE" "$T/out/$c"; then red "$c: the compaction line is there: $(grep "$LINE" "$T/out/$c")"
  else grn "$c: no compaction line"; fi
done
# Both commands it names are allowed by the loop's list, as written.
for r in 'Bash(~/.claude/myctx.sh *)' 'Bash(~/.claude/self-clear.sh *)'; do
  jq -e --arg r "$r" '.allow | index($r) != null' "$REPO/providers/claude/loop-permissions.json" >/dev/null \
    && grn "the loop's allow list has $r" || red "the loop's allow list lacks $r"
done

echo "the hook hands the source to the sender:"
args() { awk -v t="$1" '$1==t { $1=""; sub(/^ /, ""); print }' "$T/out/autosend.args" 2>/dev/null; }
for s in startup clear compact; do
  a=$(args armed-$s)
  case "$a" in "%"*" $s") grn "$s: the sender gets the pane and the source ($a)" ;; *) red "$s: sender args '$a'" ;; esac
done
[ -z "$(args headless-compact)" ] && [ -z "$(args unarmed-compact)" ] && grn "headless or unarmed: no send at all" \
  || red "a send for headless/unarmed: '$(args headless-compact)' '$(args unarmed-compact)'"

echo "the sender's prompt (typed into a pane that reads one line):"
SOCK=$(tmux -L "$L" display-message -p '#{socket_path}')
sent() {  # $1 = tag, $2 = source ('' = none), rest = env; prints the line the pane received
  local tag=$1 src=$2 p; shift 2
  tmux -L "$L" new-session -d -s "r$tag" -x 400 -y 20 "bash --norc -c 'IFS= read -r l; printf %s \"\$l\" > \"$T/out/recv.$tag\"; sleep 30'"
  sleep 0.3
  p=$(tmux -L "$L" list-panes -t "r$tag" -F '#{pane_id}' | head -1)
  env TMUX="$SOCK,0,0" KIJITO_LC_DIR="$T/lc" HOME="$T/home" KIJITO_AUTOCATCHUP_DELAY=0.2 KIJITO_SEND_SETTLE=0.3 "$@" \
    bash "$SD/session-autosend.sh" "$p" ${src:+"$src"} >/dev/null 2>&1
  for _ in $(seq 1 30); do [ -s "$T/out/recv.$tag" ] && break; sleep 0.1; done
  cat "$T/out/recv.$tag" 2>/dev/null
}
r=$(sent compact compact)
if grep -q "^Run the kijito-start skill" <<<"$r" && grep -q "context was just compacted" <<<"$r" \
   && grep -qF 'measure now with ~/.claude/myctx.sh' <<<"$r" && grep -q 'kijito-qa-memory skill' <<<"$r" && grep -qF '~/.claude/self-clear.sh' <<<"$r"; then
  grn "compact: the catch-up prompt plus the compaction sentence"
else red "compact: '$r'"; fi
if grep -qF 'only if the figure is at or past the self-clear target (about 60%)' <<<"$r" && grep -qF 'under it, carry on with the work' <<<"$r" \
   && ! grep -q 'compacted before a measured self-clear' <<<"$r"; then
  grn "compact: the prompt recycles only at or past the target, as the snippet does"
else red "compact: the prompt still self-clears regardless of the figure: '$r'"; fi
for c in clear none; do
  r=$(sent "$c" "$([ $c = none ] || echo $c)")
  if grep -q "^Run the kijito-start skill" <<<"$r" && ! grep -q "compacted" <<<"$r"; then grn "$c: the plain catch-up prompt"
  else red "$c: '$r'"; fi
done
r=$(sent custom compact KIJITO_AUTOCATCHUP_PROMPT='MY_OWN_PROMPT')
[ "$r" = MY_OWN_PROMPT ] && grn "a prompt of your own (KIJITO_AUTOCATCHUP_PROMPT) is sent as it is, also on compact" || red "custom prompt: '$r'"
r=$(sent off compact KIJITO_MODE=off)
grep -q "^Catch up on this project" <<<"$r" && grep -q "context was just compacted" <<<"$r" && grep -qF 'at or past the self-clear target' <<<"$r" && ! grep -q "kijito-qa-memory" <<<"$r" \
  && grn "KIJITO_MODE=off: the standalone prompt with a standalone compaction sentence" || red "KIJITO_MODE=off: '$r'"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
