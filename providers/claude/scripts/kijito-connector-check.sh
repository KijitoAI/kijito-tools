#!/usr/bin/env bash
# Is a Kijito MCP server configured for Claude Code on this machine? Two callers:
#
#   SessionStart hook (no arguments; the hook JSON on stdin)
#       Silent when a Kijito connection is found. When none is, it prints ONE JSON object: a
#       `systemMessage`, which Claude Code shows to the PERSON, naming the exact connect command, and an
#       `additionalContext` note telling the agent that its Kijito tools are missing and to repeat that
#       command to the person in its first reply (in case the systemMessage is not shown on their
#       client). The systemMessage is sent on `startup` only, so a /clear or a compaction does not
#       repeat it; the agent note is sent every time, because the agent forgets at /clear.
#   kijito-connector-check.sh --status [project-dir ...]
#       For the installer: prints `found: <where>` and exits 0, or prints `none` and exits 1.
#
# WHY. The catch-up hook asks every session for kijito_startup. With no Kijito server configured the
# agent has no such tool, and the person who just installed kijito-tools saw nothing that said what
# was missing or what to type: memory simply never started.
#
# WHAT COUNTS AS CONFIGURED (any one is enough; the check is read-only):
#   · an MCP server whose NAME, URL, command or arguments mention "kijito", at user scope or this
#     project's local scope (~/.claude.json, or $CLAUDE_CONFIG_DIR/.claude.json), in the project's
#     .mcp.json, or in a managed-mcp.json;
#   · an enabled Kijito plugin (`kijito@...` in enabledPlugins), or one synced from claude.ai;
#   · a claude.ai connector named like Kijito that has connected in Claude Code before.
# ⛔ It never prints a value it read, and it never looks at an MCP server's headers or env, which is
# where a key would be. It reports only WHERE it found a connection.
#
# Off switches: KIJITO_CONNECTOR_CHECK=0 (you connect Kijito some way this cannot see), or
# KIJITO_MODE=off (you run kijito-tools without Kijito).
set -u

KC_CMD='claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp'
# The Kijito plugin from the shell: this repository's own marketplace (its .claude-plugin/marketplace.json is named
# kijito-tools). On claude.ai it is added under Customize > Plugins and reaches Claude Code by account sync. Never
# kijito@anthropic-plugin-directory: Claude Code reserves that marketplace name and documents no install against it
# (the fifth cold eval, stall 4).
KC_PLUGIN='claude plugin marketplace add KijitoAI/kijito-tools && claude plugin install kijito@kijito-tools'
# A pane that runs unattended connects with an API key added as a header, never the sign-in: nobody is there
# to sign in again (the self-clearing guide's step 1, in the form Claude Code's MCP docs give).
KC_KEY_CMD='claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp --header "Authorization: Bearer kjt_your_key"'

# jq: does this MCP server map hold a Kijito server? Names, URLs, commands and args only.
KC_DEFS='def kj: (type == "string") and test("kijito"; "i");
def kserver: (.key | kj) or ((.value | type) == "object" and
  ([.value.url, .value.command] + (if (.value.args | type) == "array" then .value.args else [] end) | any(kj)));
def hask: (type == "object") and (to_entries | any(kserver));'

_kc_jq() {  # $1 = file, $2 = jq expression (after KC_DEFS), rest = jq args; true when it yields true
  local f="$1" e="$2"; shift 2
  [ -r "$f" ] || return 1
  jq -e "$@" "$KC_DEFS $e" "$f" >/dev/null 2>&1
}

# kc_found [project-dir ...] -> prints where a Kijito connection is configured; returns 1 when none.
# With --any-project as the first argument, a local-scope server for ANY project counts (the installer
# runs outside any session, so it cannot know which project the person will open).
kc_found() {
  local any=0 cfg d s seen=""
  [ "${1:-}" = --any-project ] && { any=1; shift; }
  for cfg in "${CLAUDE_CONFIG_DIR:-}" "$HOME"; do
    [ -n "$cfg" ] || continue
    case " $seen " in *" $cfg "*) continue ;; esac
    seen="$seen $cfg"
    _kc_jq "$cfg/.claude.json" '.mcpServers | hask' && { echo "user MCP settings ($cfg/.claude.json)"; return 0; }
    for d in "$@"; do
      [ -n "$d" ] || continue
      _kc_jq "$cfg/.claude.json" '.projects[$d].mcpServers | hask' --arg d "$d" \
        && { echo "this project's local MCP settings ($cfg/.claude.json)"; return 0; }
    done
    if [ "$any" = 1 ] && _kc_jq "$cfg/.claude.json" '[(.projects // {})[] | .mcpServers] | any(hask)'; then
      echo "a project's local MCP settings ($cfg/.claude.json)"; return 0
    fi
    _kc_jq "$cfg/.claude.json" '(.claudeAiMcpEverConnected // []) | any(kj)' \
      && { echo "a claude.ai connector"; return 0; }
    for s in "$cfg/.claude/settings.json" "$cfg/settings.json"; do
      _kc_jq "$s" '(.enabledPlugins // {}) | to_entries | any((.key | startswith("kijito@")) and .value == true)' \
        && { echo "the Kijito plugin ($s)"; return 0; }
    done
    for s in "$cfg"/.claude/plugins/synced/*/kijito/.mcp.json "$cfg"/plugins/synced/*/kijito/.mcp.json; do
      [ -f "$s" ] && { echo "the Kijito plugin (synced from claude.ai)"; return 0; }
    done
  done
  for d in "$@"; do
    [ -n "$d" ] || continue
    _kc_jq "$d/.mcp.json" '.mcpServers | hask' && { echo "the project's .mcp.json ($d/.mcp.json)"; return 0; }
    for s in "$d/.claude/settings.json" "$d/.claude/settings.local.json"; do
      _kc_jq "$s" '(.enabledPlugins // {}) | to_entries | any((.key | startswith("kijito@")) and .value == true)' \
        && { echo "the Kijito plugin ($s)"; return 0; }
    done
  done
  for s in "/Library/Application Support/ClaudeCode/managed-mcp.json" "/etc/claude-code/managed-mcp.json"; do
    _kc_jq "$s" '.mcpServers | hask' && { echo "managed MCP settings ($s)"; return 0; }
  done
  return 1
}

if [ "${1:-}" = --status ]; then
  shift
  command -v jq >/dev/null 2>&1 || { echo "unknown (jq is not installed)"; exit 2; }
  if where=$(kc_found --any-project "$@"); then echo "found: $where"; exit 0; fi
  echo none; exit 1
fi

# ── the SessionStart hook ──────────────────────────────────────────────────────────────────────────
[ "${KIJITO_CONNECTOR_CHECK:-1}" = 0 ] && exit 0
[ "${KIJITO_MODE:-on}" = off ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0          # cannot check: say nothing rather than guess
_in=$(cat 2>/dev/null)
src=$(printf '%s' "$_in" | jq -r '.source // "startup"' 2>/dev/null); [ -n "$src" ] || src=startup
cwd=$(printf '%s' "$_in" | jq -r '.cwd // empty' 2>/dev/null)
kc_found "${CLAUDE_PROJECT_DIR:-}" "$cwd" "$PWD" >/dev/null && exit 0

person="Kijito is not connected to Claude Code here, so memory cannot start. To connect, run one of these in a terminal.
For a session you sit at, sign in:
  $KC_CMD
(or, for the Kijito plugin instead: add Kijito on claude.ai under Customize > Plugins, which reaches Claude
Code when it starts signed in with that account; or run: $KC_PLUGIN)
then restart Claude Code, type /mcp, choose kijito, sign in, and type: set up Kijito
For a pane that runs unattended, an API key from https://kijito.ai/account (API keys) with all four scopes,
memory.read, memory.write, memory.curate and memory.dream (the memory pass corrects and fades, so a key
without memory.curate fails at the first unattended pass), added as a header:
  $KC_KEY_CMD
then restart Claude Code and type: set up Kijito
No Kijito account yet: https://kijito.ai/signup"
# Factual statements, not orders: text phrased as out-of-band commands reads like an injection to a careful
# agent (the hook documentation advises facts). What the person needs, and where it may not have reached
# them, is stated; the agent decides.
agent="[kijito-tools connector check] No Kijito MCP server is configured for Claude Code on this machine (checked: user and project MCP settings, enabled plugins, claude.ai connectors). Without one there are no kijito_* tools, so the Kijito catch-up steps above cannot run in this session. The way to connect for a session someone sits at: \`$KC_CMD\` in a terminal, then a restart of Claude Code, /mcp, kijito, sign in, then the request: set up Kijito (no account yet: https://kijito.ai/signup). For a pane that runs unattended, the way is an API key from https://kijito.ai/account with all four scopes (memory.read, memory.write, memory.curate, memory.dream; the memory pass corrects and fades, so a key without memory.curate fails at the first unattended pass), added as a header instead: \`$KC_KEY_CMD\`, then a restart. Both commands were shown to the person as a hook message at session start; not every client shows hook messages, so the person may only learn them from your first reply. If kijito_* tools are present after all, this note does not apply."

if [ "$src" = startup ]; then
  jq -n --arg p "$person" --arg a "$agent" \
    '{systemMessage: $p, hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $a}}'
else
  jq -n --arg a "$agent" '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $a}}'
fi
exit 0
