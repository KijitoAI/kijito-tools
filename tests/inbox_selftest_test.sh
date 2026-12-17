#!/usr/bin/env bash
# Does the install PROVE the wake path, and does it name the hop that broke?
#
# WHY THIS EXISTS. An installer that prints ✓ lines and exits 0 has reported only on itself. An
# install can then fail exactly where nothing is looking: the inbox never arms, the first real
# message wakes nobody, and the human has to notice the SILENCE and ask for a diagnosis. A wake path that is broken is indistinguishable from a wake path with no mail on it,
# so the only honest end to an install is a known message pushed through it.
#
# ⚠️ WHAT THIS TEST IS CAREFUL ABOUT: it is easy to write a test that proves the installer PRINTS
# something. What matters is the EXIT STATUS and WHICH HOP the verdict names, because those are what
# a script and a new user respectively act on. Both are asserted below against the real scripts, run
# with a synthetic HOME rather than mocked internals.
#
#   bash tests/inbox_selftest_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SELFTEST="$REPO/providers/claude/scripts/inbox-selftest.sh"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }

echo "inbox self-test checks:"
# A stand-in producer: a python process whose argv names the persona as the real one's does, so the shared
# kijito_producer_covers (the producer hop's question) sees it. It never writes anything.
PRODS=""
producer() { python3 -c 'import time; time.sleep(120)' kijito-inbox-monitor --persona "$1" & PRODS="$PRODS $!"; sleep 0.3; }
stop_producers() { [ -n "$PRODS" ] && kill $PRODS 2>/dev/null; wait $PRODS 2>/dev/null; PRODS=""; }
trap stop_producers EXIT INT TERM

# 1. the canary must be clean — it is what proves each hop is NAMED, not merely that something broke
out="$("$SELFTEST" --canary 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "CANARY CLEAN"; then
  grn "canary clean (each broken hop is named; WORKING needs all three)"
else
  red "canary did not pass: $out"
fi

# 2. no persona resolvable => COULD NOT MEASURE (2), never a pass.
#    ⛔ This is the distinction the whole check turns on: "I could not test it" must not be reported
#    with the same exit code as "I tested it and it works".
H="$(mktemp -d)"
out="$(HOME="$H" CLAUDE_PROJECT_DIR="$H" "$SELFTEST" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -qi "could not measure"; then
  grn "no persona => exit 2 COULD NOT MEASURE (not a pass, not a failure)"
else
  red "no persona gave rc=$rc, wanted 2 with a could-not-measure line: $out"
fi
rm -rf "$H"

# 3. a persona with no producer at all => NOT WORKING naming the PRODUCER hop, exit non-zero.
H="$(mktemp -d)"
out="$(HOME="$H" "$SELFTEST" --persona nobody-here --timeout 3 2>&1)"; rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "failing hop: PRODUCER"; then
  grn "no producer => NOT WORKING naming the PRODUCER hop, non-zero"
else
  red "no producer gave rc=$rc without naming the producer hop: $out"
fi

# 4. ⭐ THE INSTALLER'S OWN BEHAVIOUR, end to end, with the real install.sh: a hard wake-path failure
#    must make the INSTALL exit non-zero. This is the regression that matters — an installer that
#    prints the bad verdict and still exits 0 has changed nothing about what automation believes.
#    The inbox add-on must be PRESENT for this to be a broken wake path rather than one never set up
#    (case 4b, below), so a stub monitor stands in for it: installed, but collecting nothing.
STUB="$H/stub-bin"; mkdir -p "$STUB"; printf '#!/bin/sh\nexit 1\n' > "$STUB/kijito-inbox-monitor"; chmod +x "$STUB/kijito-inbox-monitor"
out="$(HOME="$H" KIJITOMON_BIN="$STUB/kijito-inbox-monitor" SELFTEST_PERSONA=nobody-here bash "$REPO/providers/claude/install.sh" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "THE INBOX WAKE PATH IS BROKEN"; then
  grn "install with a broken wake path exits non-zero and says so"
else
  red "install with a broken wake path gave rc=$rc: $(printf '%s' "$out" | tail -5)"
fi
# 4b. the same persona with the inbox add-on NOT on the machine has no wake path to break yet.
#     That is the normal first install; it must not be called broken, and must still say mail will not
#     arrive and name the step that sets the inbox up.
H2="$(mktemp -d)"
out="$(HOME="$H2" SELFTEST_PERSONA=nobody-here bash "$REPO/providers/claude/install.sh" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -q "IS BROKEN" \
   && printf '%s' "$out" | grep -q "Inbox not set up yet for 'nobody-here'" \
   && printf '%s' "$out" | grep -q "kijito-inbox-start.sh --persona nobody-here"; then
  grn "no inbox add-on installed => 'not set up yet' with the next command, exit 0, not 'broken'"
else
  red "no-monitor install gave rc=$rc: $(printf '%s' "$out" | tail -5)"
fi
rm -rf "$H2"

# 5. and the restart line must be printed plainly — a user whose running session cannot see the new
#    skills thinks they are missing, and a restart note buried inside a sentence goes unread.
if printf '%s' "$out" | grep -q "RESTART CLAUDE CODE NOW"; then
  grn "the installer says plainly that Claude Code must be restarted"
else
  red "the installer does not state the restart requirement plainly"
fi
rm -rf "$H"

# 6. a READ-ONLY key cannot send the test message (a hive write needs memory.write). That is COULD NOT
#    MEASURE (2) with the way to finish - never "not working". The text offers no write key (under key
#    pickup a memory.read+memory.write key is a REST key saved to ~/.config/kijito/api_token, which the
#    monitor never reads); the agent sends the message.
H="$(mktemp -d)"; SH="$(mktemp -d)"
mkdir -p "$H/.kijito-monitor"
printf '{"event": "armed", "persona": "rotester", "cursor": 1}\n' > "$H/.kijito-monitor/rotester.jsonl"
printf 'kjt_readonly' > "$H/.claude_token"; chmod 600 "$H/.claude_token"
cat > "$SH/curl" <<'SHIM'
#!/usr/bin/env bash
# the send is refused for scope; -w '%{http_code}' prints the code, as real curl does without -f
printf '403'; exit 0
SHIM
chmod +x "$SH/curl"
producer rotester
out="$(HOME="$H" KIJITOMON_TOKEN_FILE="$H/.claude_token" KIJITOMON_BIN="$(type -P false)" PATH="$SH:$PATH" \
        "$SELFTEST" --persona rotester --timeout 3 2>&1)"; rc=$?
stop_producers
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q "cannot SEND" \
   && printf '%s' "$out" | grep -q 'kijito_hive_send(persona="rotester", to="rotester"' \
   && ! printf '%s' "$out" | grep -q 'scopes=' \
   && ! printf '%s' "$out" | grep -q 'kijito_api_key(' \
   && ! printf '%s' "$out" | grep -q "VERDICT: NOT WORKING"; then
  grn "read-only key => exit 2, the agent sends the test message, no write key offered (not NOT WORKING)"
else
  red "read-only key gave rc=$rc: $out"
fi
rm -rf "$H" "$SH"

# 7. the restart line names the supervisor that is INSTALLED. On a Linux box with no kijito unit (and a
#    systemctl that knows none) it must be the one-command start, never launchctl or systemctl, and it is the
#    PERSON's step (the start script sends their key to a server; an agent reads this line too), so it is
#    never behind "Run:".
H="$(mktemp -d)"; SH="$(mktemp -d)"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SH/systemctl"; chmod +x "$SH/systemctl"   # knows no units
printf '#!/usr/bin/env bash\nexit 1\n' > "$SH/launchctl"; chmod +x "$SH/launchctl"   # no launchd job (a Mac runner has a real one)
out="$(HOME="$H" PATH="$SH:$PATH" "$SELFTEST" --persona nobody-here --timeout 3 2>&1)"; rc=$?
if printf '%s' "$out" | grep -q "the person runs ~/.claude/kijito-inbox-start.sh --persona nobody-here" \
   && printf '%s' "$out" | grep -q "the person's step, never an agent's" \
   && ! printf '%s' "$out" | grep -qE "Run: (launchctl|systemctl|~/.claude/kijito-inbox-start)"; then
  grn "no supervisor installed => the restart line is kijito-inbox-start.sh, as the person's step (no launchctl/systemctl, no 'Run:')"
else
  red "restart line on a supervisor-less Linux box: $(printf '%s' "$out" | grep -E 'Run:|kijito-inbox-start')"
fi
rm -rf "$H" "$SH"

# 8. the self-test message is a deliberate note to SELF, so it must carry force:true. Since 2026-10-28
#    the service answers a self-send without it with 409 self_send_refused, and the install then reports
#    COULD NOT MEASURE for a wake path that works. The shim behaves like the service and records the body.
H="$(mktemp -d)"; SH="$(mktemp -d)"
mkdir -p "$H/.kijito-monitor"
printf '{"event": "armed", "persona": "selfsend", "cursor": 1}\n' > "$H/.kijito-monitor/selfsend.jsonl"
printf 'kjt_test' > "$H/.claude_token"; chmod 600 "$H/.claude_token"
cat > "$SH/curl" <<SHIM
#!/usr/bin/env bash
printf '%s\\n' "\$@" > "$H/curl-args"
case "\$*" in *'"force":true'*) printf '200' ;; *) printf '409' ;; esac
exit 0
SHIM
chmod +x "$SH/curl"
producer selfsend
out="$(HOME="$H" KIJITOMON_TOKEN_FILE="$H/.claude_token" KIJITOMON_BIN="$(type -P false)" PATH="$SH:$PATH" \
        "$SELFTEST" --persona selfsend --timeout 2 2>&1)"; rc=$?
stop_producers
if grep -q '"to":"selfsend","persona":"selfsend","force":true' "$H/curl-args" 2>/dev/null \
   && ! printf '%s' "$out" | grep -q "HTTP 409"; then
  grn "the self-test send to self carries force:true (no 409 self_send_refused)"
else
  red "self-test send without force:true (rc=$rc): $(cat "$H/curl-args" 2>/dev/null | tr '\n' ' ') :: $out"
fi
rm -rf "$H" "$SH"

# 9. THE ONE-SHOT WAITER IS A CONSUMER EVEN THOUGH THE TEST MESSAGE ENDS IT. kijito-inbox-wait.py exits on
#    the first event (that exit is the wake), so a consumer check made only AFTER the message lands would
#    find nothing and call a working wake path NOT WORKING. The shim stands in for the producer: the send
#    appends a `new` row to the stream, exactly what the real producer does a moment later.
H="$(mktemp -d)"; SH="$(mktemp -d)"
mkdir -p "$H/.kijito-monitor"; EV="$H/.kijito-monitor/waitee.jsonl"
printf '{"event": "armed", "persona": "waitee", "cursor": 1}\n' > "$EV"
printf 'kjt_test' > "$H/.claude_token"; chmod 600 "$H/.claude_token"
cat > "$SH/curl" <<SHIM
#!/usr/bin/env bash
printf '{"event": "new", "persona": "waitee", "id": 2, "wake_class": "mail"}\\n' >> "$EV"
printf '200'; exit 0
SHIM
chmod +x "$SH/curl"
XDG_CACHE_HOME="$H/xdg" python3 -I "$REPO/providers/claude/scripts/kijito-inbox-wait.py" --events "$EV" --max-wait 60 > "$H/waiter.out" 2>&1 &
WPID=$!
i=0; until pgrep -f "^tail -n 0 -F $EV\$" >/dev/null 2>&1 || [ $i -ge 50 ]; do sleep 0.1; i=$((i+1)); done
producer waitee
out="$(HOME="$H" KIJITOMON_TOKEN_FILE="$H/.claude_token" KIJITOMON_BIN="$(type -P false)" PATH="$SH:$PATH" \
        "$SELFTEST" --persona waitee --timeout 6 --require-consumer 2>&1)"; rc=$?
stop_producers
wait "$WPID"; wrc=$?
if [ "$rc" -eq 0 ] && [ "$wrc" -eq 0 ] && printf '%s' "$out" | grep -q "consumer was attached when the test message landed" \
   && grep -q '"id": 2' "$H/waiter.out"; then
  grn "a one-shot waiter that the test message woke counts as the consumer (WORKING, exit 0)"
else
  red "one-shot waiter: selftest rc=$rc waiter rc=$wrc: $out :: $(cat "$H/waiter.out")"
fi
rm -rf "$H" "$SH"

# 10. A STREAM NOBODY WRITES IS NOT A PRODUCER (the fifth cold eval, 2026-12-16, stall 5). The hop passed on the stream
#     FILE's existence, so a stream left behind when a hand-started producer stopped at a logout or reboot read
#     "ok producer: covers <persona>" while nothing wrote it. It now asks the process table, as
#     kijito-inbox-start.sh does (kijito_producer_covers). AND AN EMPTY PROCESS TABLE IS NOT A DEAD PRODUCER (a review,
#     2026-12-17): it fails only when no producer is visible AND the stream has not been written for 30 minutes;
#     beside a fresh stream it prints `??` (a sandbox can hide the producer). "Stale" below = an mtime in 2020.
H="$(mktemp -d)"; mkdir -p "$H/.kijito-monitor"
printf '{"event": "armed", "persona": "stale", "cursor": 1}\n' > "$H/.kijito-monitor/stale.jsonl"
touch -t 202001010000 "$H/.kijito-monitor/stale.jsonl"
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "failing hop: PRODUCER" \
   && printf '%s' "$out" | grep -q "FAIL  producer: the stream for stale exists" \
   && printf '%s' "$out" | grep -q "has not been written in 30 min, so nothing writes it" \
   && ! printf '%s' "$out" | grep -q "ok    producer"; then
  grn "a quiet stream with no running producer: the PRODUCER hop fails (not 'ok producer: covers'), non-zero"
else red "stale stream gave rc=$rc: $out"; fi
producer someone-else
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
stop_producers
printf '%s' "$out" | grep -q "failing hop: PRODUCER" && grn "a producer for another persona does not cover this one" || red "sibling producer counted: rc=$rc $out"
producer stale
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
stop_producers
printf '%s' "$out" | grep -q "ok    producer: covers stale" && ! printf '%s' "$out" | grep -q "failing hop: PRODUCER" \
  && grn "with a running producer for the persona: 'ok producer: covers stale'" || red "covered stream: rc=$rc $out"
# A BLIND process table (H1): a pgrep that runs and sees nothing (exit 1), as in a PID namespace or Claude Code's
# Linux Bash sandbox, while a producer writes the stream. Fresh stream -> `??`, never FAIL; quiet stream -> FAIL.
BP="$(mktemp -d)"; printf '#!/usr/bin/env bash\nexit 1\n' > "$BP/pgrep"; chmod +x "$BP/pgrep"
printf '{"event": "heartbeat", "persona": "stale", "cursor": 1}\n' >> "$H/.kijito-monitor/stale.jsonl"
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" PATH="$BP:$PATH" "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
if printf '%s' "$out" | grep -q "??    producer: the process table could not confirm a producer for stale: none is visible to this process, but the stream was written in the last 30 min" \
   && ! printf '%s' "$out" | grep -q "FAIL  producer" && ! printf '%s' "$out" | grep -q "failing hop: PRODUCER"; then
  grn "a blind process table, a fresh stream: '??' saying the process table could not confirm the producer, not FAIL"
else red "blind pgrep, fresh stream: rc=$rc $out"; fi
touch -t 202001010000 "$H/.kijito-monitor/stale.jsonl"
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" PATH="$BP:$PATH" "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "FAIL  producer: the stream for stale exists" && printf '%s' "$out" | grep -q "failing hop: PRODUCER" \
  && grn "a blind process table, a stream quiet for over 30 min: the PRODUCER hop fails" || red "blind pgrep, old stream: rc=$rc $out"
# ...and 29 minutes is still fresh, 31 is not (the threshold, both sides). `touch -d` is GNU-only: python sets the mtime.
aged() { python3 -c 'import os,sys,time; t=time.time()-int(sys.argv[1])*60; os.utime(sys.argv[2],(t,t))' "$1" "$2"; }
aged 29 "$H/.kijito-monitor/stale.jsonl"
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" PATH="$BP:$PATH" "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
printf '%s' "$out" | grep -q "??    producer: the process table could not confirm" && grn "blind, written 29 min ago: '??'" || red "blind, 29 min: rc=$rc $out"
aged 31 "$H/.kijito-monitor/stale.jsonl"
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" PATH="$BP:$PATH" "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
printf '%s' "$out" | grep -q "FAIL  producer: the stream for stale exists" && grn "blind, written 31 min ago: FAIL" || red "blind, 31 min: rc=$rc $out"
rm -rf "$BP"
# No way to list processes (no pgrep on PATH): the file decides, only if written in the last 30 minutes, and it says so.
NP="$(mktemp -d)"
for c in bash sh env cat head tr sed grep find dirname basename date mktemp rm mkdir chmod sleep uname ps awk wc cut printf python3 jq; do
  p=$(type -P "$c") && ln -s "$p" "$NP/$c"
done
touch "$H/.kijito-monitor/stale.jsonl"
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" PATH="$NP" bash "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
printf '%s' "$out" | grep -q "??    producer: could NOT list processes on this host; the stream was written in the last 30 min" \
  && grn "no process table, a fresh stream: the producer hop rests on the file, and says so" || red "no pgrep, fresh stream: rc=$rc $out"
touch -t 202001010000 "$H/.kijito-monitor/stale.jsonl"
out="$(HOME="$H" KIJITOMON_BIN="$(type -P false)" PATH="$NP" bash "$SELFTEST" --persona stale --no-send 2>&1)"; rc=$?
printf '%s' "$out" | grep -q "FAIL  producer: could NOT list processes on this host, and the stream for stale has not been written in 30 min" \
  && grn "no process table, an old stream: the producer hop fails, and says why" || red "no pgrep, old stream: rc=$rc $out"
rm -rf "$H" "$NP"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ] || exit 1
