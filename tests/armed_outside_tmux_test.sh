#!/usr/bin/env bash
# claude-armed.sh refuses to start outside tmux, and inside tmux it launches armed and says so to the session.
#
# WHY THIS EXISTS. Arming, the self-clear loop and the post-/clear resume all work per tmux (or wtmux) pane.
# Run from a plain terminal, claude-armed.sh used to start claude UNARMED without a word, and a warning
# would not have helped: claude's full-screen interface takes the terminal the moment it starts. So it
# refuses (exit 4, nothing started) and names the one step that fixes it: start tmux first.
# KIJITO_ARMED_OUTSIDE_TMUX=1 is the deliberate way to launch anyway.
# Inside a pane it launches claude with KIJITO_AUTOCATCHUP=1 and KIJITO_ARMED_BY=claude-armed.sh, and
# clears a stale disarm/done marker. That pane is on a PRIVATE tmux server (its own socket under a temp
# dir, always named with -S), so no live pane on the host can be touched.
#
#   bash tests/armed_outside_tmux_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARMED="$REPO/providers/claude/scripts/claude-armed.sh"
LIB="$REPO/providers/claude/scripts/lifecycle-lib.sh"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }

T="$(mktemp -d)"
SOCK="$T/tmux.sock"
tm() { env -u TMUX -u TMUX_PANE tmux -S "$SOCK" "$@"; }       # the private server, and only it
cleanup() { tm kill-server 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT INT TERM
mkdir -p "$T/bin" "$T/home/.claude" "$T/proj" "$T/lc"
# The stand-in claude records that it ran, and the arming environment it was given.
cat > "$T/bin/claude" <<STUB
#!/usr/bin/env bash
printf 'ran\nKIJITO_AUTOCATCHUP=%s\nKIJITO_ARMED_BY=%s\n' "\${KIJITO_AUTOCATCHUP:-}" "\${KIJITO_ARMED_BY:-}" > "$T/ran"
STUB
chmod +x "$T/bin/claude"
nomux() {  # extra env as args; prints stderr; the stand-in's record lands in $T/ran
  rm -f "$T/ran"
  ( cd "$T/proj" && env -u TMUX -u TMUX_PANE -u WTMUX_PANE -u WTMUX_PID -u KIJITO_ARMED_OUTSIDE_TMUX -u KIJITO_REMOTE_CONTROL \
      HOME="$T/home" PATH="$T/bin:$PATH" KIJITO_LC_DIR="$T/lc" KIJITO_HEARTBEAT=0 "$@" bash "$ARMED" 2>&1 >/dev/null )
}

echo "outside tmux:"
err=$(nomux); rc=$?
[ "$rc" = 4 ] && grn "refuses with exit 4" || red "outside tmux it exited $rc (want 4)"
[ ! -e "$T/ran" ] && grn "claude was NOT started" || red "claude was started unarmed outside tmux"
if grep -q 'NOT started' <<<"$err" && grep -q 'Start tmux first' <<<"$err" && grep -q 'tmux new' <<<"$err" \
   && grep -q 'claude-armed.sh' <<<"$err"; then grn "says it did not start, and to start tmux first (with the commands)"
else red "the refusal does not say what to do: ${err:-<nothing>}"; fi
grep -q 'plain `claude`' <<<"$err" && grn "names plain claude for a session you drive yourself" || red "no pointer to plain claude: $err"

err=$(nomux KIJITO_ARMED_OUTSIDE_TMUX=1); rc=$?
[ "$rc" = 0 ] && [ -e "$T/ran" ] && grn "KIJITO_ARMED_OUTSIDE_TMUX=1 launches anyway" || red "the override did not launch: rc=$rc $err"
err=$(nomux KIJITO_ARMED_OUTSIDE_TMUX=yes); rc=$?
[ "$rc" = 4 ] && [ ! -e "$T/ran" ] && grn "only exactly 1 overrides" || red "KIJITO_ARMED_OUTSIDE_TMUX=yes overrode the refusal"

echo "inside a tmux pane (private server):"
if ! command -v tmux >/dev/null 2>&1; then
  echo "  SKIP: no tmux"
else
  tm new-session -d -s armtest -x 120 -y 30 "sleep 60"
  P=$(tm list-panes -t armtest -F '#{pane_id}' | head -1)
  TM="$SOCK,0,0"        # what $TMUX looks like inside that server's panes: the scripts reach it through this
  # Stale markers an earlier session left in this pane: a new armed launch is a fresh start.
  env TMUX="$TM" TMUX_PANE="$P" KIJITO_LC_DIR="$T/lc" bash -c ". '$LIB'; lc_disarm_write '$P' && lc_done_write '$P'" \
    && grn "fixture: a disarm and a done marker were stamped for the pane" || red "fixture: could not stamp markers"
  rm -f "$T/ran"
  ( cd "$T/proj" && env -u WTMUX_PANE -u WTMUX_PID TMUX="$TM" TMUX_PANE="$P" HOME="$T/home" PATH="$T/bin:$PATH" \
      KIJITO_LC_DIR="$T/lc" KIJITO_HEARTBEAT=0 bash "$ARMED" >/dev/null 2>&1 ); rc=$?
  [ "$rc" = 0 ] && grep -qx ran "$T/ran" 2>/dev/null && grn "in a pane it launches claude" || red "in a pane: rc=$rc"
  grep -qx 'KIJITO_AUTOCATCHUP=1' "$T/ran" 2>/dev/null && grep -qx 'KIJITO_ARMED_BY=claude-armed.sh' "$T/ran" 2>/dev/null \
    && grn "claude gets KIJITO_AUTOCATCHUP=1 and KIJITO_ARMED_BY=claude-armed.sh" || red "arming env: $(cat "$T/ran" 2>/dev/null)"
  [ ! -e "$T/lc/disarm.$P" ] && [ ! -e "$T/lc/done.$P" ] && grn "the launch cleared the stale disarm and done markers" \
    || red "a stale marker survived the new armed launch: $(ls "$T/lc")"
fi

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
