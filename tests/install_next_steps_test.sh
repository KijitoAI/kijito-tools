#!/usr/bin/env bash
# The installer's closing "Next:" list includes the self-clear loop's steps (as an opt-in), and still ends
# at the payoff.
#
# WHY THIS EXISTS. The self-clear loop needs the CLAUDE.md snippet, and the installer said so in its own
# section, but its closing "Next:" list stopped at "set up Kijito" (eval 2026-12-16: "the installer's
# closing Next: omits it"). A person who wanted the loop had no next step for it where they looked last.
# The step must stay an opt-in ("only if you want"), never an instruction to add the doctrine, and the list
# must still END at the payoff (a later session that remembers).
#
#   bash tests/install_next_steps_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
inst() {  # $1 = HOME, rest = args -> the "Next:" block
  local h="$1"; shift; mkdir -p "$h/proj"
  (cd "$h/proj" && env -u TMUX -u TMUX_PANE -u CLAUDE_CONFIG_DIR -u KIJITO_API_TOKEN HOME="$h" PATH="/usr/bin:/bin:${PATH}" \
     bash "$REPO/providers/claude/install.sh" "$@" 2>&1) | awk '/^Next:/ { on = 1 } on'
}
check() {  # label, next-block, want-allow-loop(1/0)
  local label="$1" nx="$2" want="$3" nums last
  if grep -q 'Only if you want the self-clear loop' <<<"$nx" && grep -qF '.claude/kijito-tools.CLAUDE.md.snippet into ~/.claude/CLAUDE.md' <<<"$nx" \
     && grep -qF 'claude-armed.sh' <<<"$nx" && grep -qF 'https://kijito.ai/docs/self-clearing' <<<"$nx"; then
    grn "$label: the list has the loop step (snippet, claude-armed.sh in tmux, the guide), as an opt-in"
  else red "$label: no loop step in: $nx"; fi
  if [ "$want" = 1 ]; then
    grep -q 'run the installer again with --allow-loop' <<<"$nx" && grn "$label: it names --allow-loop for the loop's commands" || red "$label: no --allow-loop: $nx"
  else
    grep -q 'commands are allowed: --allow-loop' <<<"$nx" && grn "$label: it says the commands are already allowed" || red "$label: allowed note: $nx"
  fi
  nums=$(grep -oE '^  [0-9]+\.' <<<"$nx" | tr -d ' .' | tr '\n' ' ')
  case "$nums" in "1 2 3 "|"1 2 3 4 ") grn "$label: items numbered in order ($nums)" ;; *) red "$label: numbering '$nums'" ;; esac
  last=$(grep -v '^[[:space:]]*$' <<<"$nx" | tail -1)
  [[ "$last" == *"what did I tell you to remember?"* ]] && grn "$label: it still ends at the payoff" || red "$label: last line '$last'"
  grep -q 'Next: add the doctrine snippet' <<<"$nx" && red "$label: it pushes the doctrine" || grn "$label: it does not push the doctrine"
}
check "not connected" "$(inst "$T/a")" 1
mkdir -p "$T/b"; printf '{"mcpServers":{"kijito":{"type":"http","url":"https://api.kijito.ai/mcp"}}}' > "$T/b/.claude.json"
check "connected" "$(inst "$T/b")" 1
check "with --allow-loop" "$(inst "$T/c" --allow-loop)" 0

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
