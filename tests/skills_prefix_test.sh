#!/usr/bin/env bash
# The skills accept Kijito tools under any prefix, and never tell someone who has them to add a second server.
#
# WHY THIS EXISTS. The Kijito tools are named by how Kijito is connected: mcp__kijito__* (a server named
# kijito), mcp__plugin_kijito_kijito__* (the Kijito plugin), mcp__claude_ai_Kijito_ai__* (a claude.ai
# connector). kijito-start only recognised mcp__kijito__*, so its Path B told a plugin user, who had working
# tools, to add a second key-based server (seen live). Two connections to one account give two copies of
# every tool.
#
#   bash tests/skills_prefix_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SK="$REPO/providers/claude/skills"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }

echo "no skill assumes one prefix:"
for f in "$SK"/*/SKILL.md "$REPO"/plugins/kijito/skills/*/SKILL.md; do
  rel=${f#"$REPO/"}
  if grep -q 'mcp__kijito__' "$f"; then
    if grep -q 'mcp__plugin_kijito_kijito__' "$f" && grep -q 'mcp__claude_ai_Kijito_ai__' "$f"; then
      grn "$rel names mcp__kijito__ only beside the plugin and claude.ai prefixes"
    else red "$rel names mcp__kijito__* as if it were the only prefix"; fi
  else grn "$rel names no single prefix"; fi
done
grep -q 'If `mcp__kijito__\*` tools are absent' "$SK/kijito-start/SKILL.md" \
  && red "kijito-start still keys the wiring step on mcp__kijito__* alone" || grn "kijito-start's wiring step is not keyed on one prefix"

echo "kijito-start Path B never adds a second server:"
F="$SK/kijito-start/SKILL.md"
grep -q 'under ANY prefix, Kijito is connected: use those tools and add nothing' "$F" && grn "any prefix counts as connected" || red "no 'any prefix counts' rule"
grep -q 'Never add a second Kijito server' "$F" && grn "it says never to add a second Kijito server" || red "no 'never add a second server' rule"
grep -qF 'claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp' "$F" \
  && grn "its connect command is the one the installer and the hook print" || red "connect command differs from the installer's"
grep -qF 'https://kijito.ai/signup' "$F" && grep -qF 'https://kijito.ai/account' "$F" && grn "it says where to get an account and a key" || red "no account / key links"
grep -q 'type `set up Kijito`' "$F" && grn "the manual path ends with 'set up Kijito'" || red "the manual path does not end with 'set up Kijito'"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
