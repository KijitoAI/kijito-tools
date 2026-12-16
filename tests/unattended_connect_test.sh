#!/usr/bin/env bash
# One story for connecting Claude Code to Kijito, told the same way by the README, the kijito-start skill
# (Path B), the installer and the connector-check hook: sign in for a session you sit at; for a pane that runs
# unattended, an API key added as a header, with the scopes the loop needs; switching routes means removing the
# first server; the other key locations only as alternatives, each with what it needs.
#
# WHY THIS EXISTS (the third cold eval, 2026-12-16, stalls 2 and 5). The guide said "use an API key" with
# `claude mcp add … --header`; the installer and the connector check printed only the sign-in; the README led
# with the sign-in and sent key users to a project .mcp.json; kijito-start Path B put the key in the env block
# of settings.json (whether that value reaches a .mcp.json ${VAR} is not in Claude Code's docs). A stranger who
# followed the installer and then the guide got "MCP server kijito already exists". And no text said which
# scopes a key needs: a read+write key passes setup and fails at the first unattended memory pass, which
# corrects and fades (memory.curate). The four scopes are Kijito's DEFAULT_CONNECTOR_SCOPES.
#
#   bash tests/unattended_connect_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

SIGNIN='claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp'
KEYCMD='claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp --header "Authorization: Bearer kjt_your_key"'
REMOVE='claude mcp remove kijito --scope user'
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
flat() { tr '\n' ' ' | sed -e 's/\\ / /g' | tr -s ' '; }   # one line, a shell line continuation joined

# ── the four texts, captured ─────────────────────────────────────────────────────────────────────────────
awk '/^### 2\. Connect Kijito to Claude Code/ { on = 1; next } on && /^### / { exit } on' "$REPO/README.md" > "$T/readme.txt"
awk '/^## Path B/ { on = 1; next } on && /^## / { exit } on' "$REPO/providers/claude/skills/kijito-start/SKILL.md" \
  | awk '/^2\. / { on = 1 } on && /^3\. / { exit } on' > "$T/pathb.txt"
H="$T/h"; P="$H/proj"; mkdir -p "$H/.claude" "$P"
(cd "$P" && env -u KIJITO_API_TOKEN -u CLAUDE_CONFIG_DIR -u TMUX -u TMUX_PANE HOME="$H" bash "$REPO/install.sh" --allow-branch > "$T/install.txt" 2>&1)
printf '{"source":"startup","cwd":"%s"}' "$P" | (cd "$P" && env -u KIJITO_CONNECTOR_CHECK -u KIJITO_MODE -u CLAUDE_CONFIG_DIR \
  HOME="$H" CLAUDE_PROJECT_DIR="$P" bash "$REPO/providers/claude/scripts/kijito-connector-check.sh") > "$T/hook.json" 2>/dev/null
jq -r '.systemMessage // empty' "$T/hook.json" > "$T/hook-person.txt"
jq -r '.hookSpecificOutput.additionalContext // empty' "$T/hook.json" > "$T/hook-agent.txt"
for f in readme pathb install hook-person hook-agent; do
  [ -s "$T/$f.txt" ] || red "the $f text is empty: the capture measured nothing"
done

echo "one connection story:"
for f in readme pathb install hook-person hook-agent; do
  t=$(flat < "$T/$f.txt")
  grep -qF -- "$KEYCMD" <<<"$t" && grn "[$f] the unattended route is the API key as a header: $KEYCMD" || red "[$f] no '$KEYCMD'"
  grep -qF -- "$SIGNIN" <<<"$t" && grn "[$f] the sign-in command is still there" || red "[$f] no sign-in command"
  grep -qiE 'unattended' <<<"$t" && grep -qiE 'sit at|someone sits at|attended session' <<<"$t" \
    && grn "[$f] the sign-in is for a session someone sits at, the key for unattended panes" || red "[$f] the two routes are not labelled by who is there"
done
for f in readme pathb install; do
  grep -qF -- "$REMOVE" <<<"$(flat < "$T/$f.txt")" && grn "[$f] switching routes: $REMOVE first" || red "[$f] no '$REMOVE'"
done
# The alternatives, each with what it needs, and only what is true.
# (The skill says "its key file" and leaves the file's name to the README: no_operator_endpoints_test.sh keeps
# that name out of agent-facing text.)
for f in readme pathb; do
  t=$(flat < "$T/$f.txt")
  kf='~/.claude/.kijito_api_token'; [ "$f" = pathb ] && kf='its key file (the kijito-tools README names it)'
  if grep -qF -- "$kf" <<<"$t" && grep -qF 'claude-armed.sh' <<<"$t" && grep -qF '${KIJITO_API_TOKEN}' <<<"$t" \
     && grep -qF '.mcp.json' <<<"$t" && grep -qF 'enableAllProjectMcpServers' <<<"$t"; then
    grn "[$f] the alternatives: a project .mcp.json with \${KIJITO_API_TOKEN} (and its approval), the key file claude-armed.sh exports"
  else red "[$f] the alternatives or what they need are missing"; fi
  grep -qE 'env`? block of `?~/\.claude/settings\.json' <<<"$t" && red "[$f] still puts the key in the settings.json env block (not documented to reach \${VAR})" \
    || grn "[$f] the key is not put in the settings.json env block"
done
echo "the scopes a key for the loop needs:"
# Kijito's DEFAULT_CONNECTOR_SCOPES (core/capabilities.py): read, write, curate (correct + fade), dream. The memory
# pass corrects and fades, so a key without memory.curate fails at the first unattended pass, hours in.
for f in readme pathb install hook-person hook-agent; do
  t=$(flat < "$T/$f.txt")
  miss=""; for sc in memory.read memory.write memory.curate memory.dream; do grep -qF "$sc" <<<"$t" || miss="$miss $sc"; done
  [ -z "$miss" ] && grn "[$f] names the four scopes" || red "[$f] missing scopes:$miss"
  grep -qE 'corrects and fades' <<<"$t" && grep -qE 'without `?memory\.curate`? (fails|gets through setup and fails)' <<<"$t" \
    && grn "[$f] says why memory.curate matters (the memory pass corrects and fades)" || red "[$f] no reason for memory.curate"
done
grep -qF 'memory.curate' <<<"$(awk '/^### Before you start/ { on = 1; next } on && /^###/ { exit } on' "$REPO/README.md")" \
  && grn "[readme] Before you start says a loop key needs the four scopes" || red "[readme] Before you start says nothing about scopes"

# Controls: what the alternatives say is true of the code.
grep -qF '_kjt_file="${KIJITO_API_TOKEN_FILE:-$HOME/.claude/.kijito_api_token}"' "$REPO/providers/claude/scripts/claude-armed.sh" \
  && grep -qF 'export KIJITO_API_TOKEN="$_kjt_ftok"' "$REPO/providers/claude/scripts/claude-armed.sh" \
  && grn "control: claude-armed.sh reads ~/.claude/.kijito_api_token and exports KIJITO_API_TOKEN" \
  || red "control: claude-armed.sh no longer reads the key file the docs name"
grep -qF 'Bearer ${KIJITO_API_TOKEN}' "$T/pathb.txt" && grn "control: Path B's .mcp.json sends Bearer \${KIJITO_API_TOKEN}" || red "control: Path B's .mcp.json shape changed"
# The connected case still asks for nothing (no second server).
H2="$T/h2"; mkdir -p "$H2/.claude" "$H2/proj"; printf '{"mcpServers":{"kijito":{"type":"http","url":"https://api.kijito.ai/mcp"}}}' > "$H2/.claude.json"
out=$( (cd "$H2/proj" && env -u KIJITO_API_TOKEN -u CLAUDE_CONFIG_DIR -u TMUX -u TMUX_PANE HOME="$H2" bash "$REPO/install.sh" --allow-branch 2>&1) )
! grep -qF "claude mcp add" <<<"$out" && grep -qF 'Connect unattended panes with an API key, not the sign-in' <<<"$out" \
  && grn "connected: the installer adds no second server and points unattended panes at the guide" \
  || red "connected: $(grep -n 'claude mcp\|self-clearing' <<<"$out")"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
