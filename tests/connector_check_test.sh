#!/usr/bin/env bash
# With no Kijito MCP server configured, the person is shown the exact connect command: by the
# SessionStart hook at the start of a session, and by the installer, which then ends at the payoff.
#
# WHY THIS EXISTS. The catch-up hook asks every session for kijito_startup. With no Kijito connector the
# agent has no such tool, and nothing told the person what was missing or what to type; the installer
# ended at "Verify context self-check now: ~/.claude/myctx.sh" with no path to an account at all.
# kijito-connector-check.sh answers "is Kijito configured?" from Claude Code's own config files (read only,
# never printing a value), and the hook output follows Claude Code's hook contract: ONE JSON object whose
# `systemMessage` the person sees and whose hookSpecificOutput.additionalContext the agent sees.
#
#   bash tests/connector_check_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KC="$REPO/providers/claude/scripts/kijito-connector-check.sh"
INSTALLER="$REPO/install.sh"
CMD='claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp'
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
SECRET="kjt_PLANTEDsecret_0123456789abcdef"     # planted where keys live; must never be printed
fresh() {  # a new empty HOME + project; prints "HOME PROJ" (mktemp: a counter would not survive the $( ) subshell)
  local h; h=$(mktemp -d "$T/h.XXXXXX"); mkdir -p "$h/.claude" "$h/proj"; printf '%s %s' "$h" "$h/proj"
}
hook() {  # $1 HOME, $2 project, $3 source, rest = extra env; prints the hook's stdout
  local h=$1 p=$2 src=$3; shift 3
  printf '{"source":"%s","cwd":"%s"}' "$src" "$p" \
    | (cd "$p" && env -u KIJITO_CONNECTOR_CHECK -u KIJITO_MODE -u CLAUDE_CONFIG_DIR HOME="$h" CLAUDE_PROJECT_DIR="$p" "$@" bash "$KC" 2>/dev/null)
}

echo "no Kijito connector configured:"
read -r H P <<<"$(fresh)"
out=$(hook "$H" "$P" startup)
if printf '%s' "$out" | jq -e 'type == "object"' >/dev/null 2>&1; then grn "the hook prints one JSON object"
else red "the hook output is not one JSON object: $out"; fi
sm=$(printf '%s' "$out" | jq -r '.systemMessage // empty' 2>/dev/null)
ac=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)
ev=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName // empty' 2>/dev/null)
grep -qF "$CMD" <<<"$sm" && grn "systemMessage (shown to the person) has the exact connect command" || red "systemMessage: $sm"
grep -q '/mcp' <<<"$sm" && grep -q 'set up Kijito' <<<"$sm" && grep -q 'https://kijito.ai/signup' <<<"$sm" \
  && grn "it says /mcp to sign in, then 'set up Kijito', and where to sign up" || red "systemMessage next steps: $sm"
[ "$ev" = SessionStart ] && grn "hookSpecificOutput.hookEventName is SessionStart" || red "hookEventName: '$ev'"
grep -qF "$CMD" <<<"$ac" && grep -q 'first reply' <<<"$ac" && grep -q 'does not apply' <<<"$ac" \
  && grn "additionalContext gives the agent the command and says the person may only learn it from the first reply" || red "additionalContext: $ac"
grep -qiE '(^|[.:] )(tell|skip|run|ignore|give) ' <<<"$ac" && red "additionalContext is phrased as orders: $ac" \
  || grn "additionalContext is factual statements, not orders (the hook docs advise facts)"
[ "${#sm}" -lt 10000 ] && [ "${#ac}" -lt 10000 ] && grn "both fields are under the 10,000-character hook cap (${#sm}, ${#ac})" || red "a field is over the hook cap"
out=$(hook "$H" "$P" clear)
if printf '%s' "$out" | jq -e '(has("systemMessage") | not) and (.hookSpecificOutput.additionalContext | length > 0)' >/dev/null 2>&1; then
  grn "after /clear the agent is told again, the person is not"
else red "after /clear: $out"; fi
[ -z "$(hook "$H" "$P" startup KIJITO_CONNECTOR_CHECK=0)" ] && grn "KIJITO_CONNECTOR_CHECK=0 silences it" || red "KIJITO_CONNECTOR_CHECK=0 ignored"
[ -z "$(hook "$H" "$P" startup KIJITO_MODE=off)" ] && grn "KIJITO_MODE=off silences it" || red "KIJITO_MODE=off ignored"
s=$(cd "$P" && env -u CLAUDE_CONFIG_DIR HOME="$H" bash "$KC" --status "$P"); rc=$?
[ "$rc" = 1 ] && [ "$s" = none ] && grn "--status: none (exit 1)" || red "--status on an empty HOME: rc=$rc '$s'"

echo "a server that is not Kijito, carrying a key, does not count, and nothing is printed from it:"
read -r H P <<<"$(fresh)"
printf '{"mcpServers":{"github":{"type":"http","url":"https://api.example.com/mcp","headers":{"Authorization":"Bearer %s-kijito"}}}}' "$SECRET" > "$H/.claude.json"
out=$(hook "$H" "$P" startup)
printf '%s' "$out" | jq -e '.systemMessage' >/dev/null 2>&1 && grn "a non-Kijito server (even with 'kijito' in a header) is not a Kijito connection" \
  || red "a header mentioning kijito counted as a connection"
grep -q "$SECRET" <<<"$out" && red "the hook printed a header value" || grn "no header value is printed"

echo "each way Kijito can be configured is recognised (and the hook is then silent):"
check_found() {  # $1 label, $2 HOME, $3 project, rest = extra env
  local label=$1 h=$2 p=$3; shift 3
  local out; out=$(hook "$h" "$p" startup "$@")
  if [ -z "$out" ]; then grn "$label: silent"; else red "$label: the hook still says not connected"; fi
}
read -r H P <<<"$(fresh)"; printf '{"mcpServers":{"kijito":{"type":"http","url":"https://api.kijito.ai/mcp"}}}' > "$H/.claude.json"
check_found "user scope (claude mcp add --scope user)" "$H" "$P"
read -r H P <<<"$(fresh)"; printf '{"mcpServers":{"memory":{"type":"http","url":"https://api.kijito.ai/mcp/"}}}' > "$H/.claude.json"
check_found "a server under another name, by its URL" "$H" "$P"
read -r H P <<<"$(fresh)"; jq -n --arg p "$P" '{projects: {($p): {mcpServers: {kijito: {type: "http", url: "https://api.kijito.ai/mcp"}}}}}' > "$H/.claude.json"
check_found "this project's local scope" "$H" "$P"
read -r H P <<<"$(fresh)"
printf '{"mcpServers":{"kijito":{"type":"http","url":"https://api.kijito.ai/mcp/?session=${CLAUDE_CODE_SESSION_ID}","headers":{"Authorization":"Bearer %s"}}}}' "$SECRET" > "$P/.mcp.json"
check_found "the project's .mcp.json" "$H" "$P"
read -r H P <<<"$(fresh)"; printf '{"enabledPlugins":{"kijito@anthropic-plugin-directory":true}}' > "$H/.claude/settings.json"
check_found "the enabled Kijito plugin" "$H" "$P"
read -r H P <<<"$(fresh)"; mkdir -p "$H/.claude/plugins/synced/abc/kijito"; printf '{}' > "$H/.claude/plugins/synced/abc/kijito/.mcp.json"
check_found "a Kijito plugin synced from claude.ai" "$H" "$P"
read -r H P <<<"$(fresh)"; printf '{"claudeAiMcpEverConnected":["claude.ai Gmail","claude.ai Kijito.ai"]}' > "$H/.claude.json"
check_found "a claude.ai Kijito connector" "$H" "$P"
read -r H P <<<"$(fresh)"; mkdir -p "$T/cfg"; printf '{"mcpServers":{"kijito":{"type":"http","url":"https://api.kijito.ai/mcp"}}}' > "$T/cfg/.claude.json"
check_found "CLAUDE_CONFIG_DIR" "$H" "$P" CLAUDE_CONFIG_DIR="$T/cfg"
read -r H P <<<"$(fresh)"; printf '{"enabledPlugins":{"kijito@anthropic-plugin-directory":false}}' > "$H/.claude/settings.json"
out=$(hook "$H" "$P" startup)
[ -n "$out" ] && grn "a DISABLED Kijito plugin does not count" || red "a disabled plugin counted as connected"
read -r H P <<<"$(fresh)"; printf '{"mcpServers":{"kijito":{"type":"http","url":"https://api.kijito.ai/mcp"}}}' > "$H/.claude.json"
s=$(cd "$P" && env -u CLAUDE_CONFIG_DIR HOME="$H" bash "$KC" --status "$P"); rc=$?
[ "$rc" = 0 ] && [[ "$s" == "found: user MCP settings"* ]] && grn "--status: found, and where (exit 0)" || red "--status found: rc=$rc '$s'"

echo "the installer, in a HOME with no Kijito server:"
read -r H P <<<"$(fresh)"
printf '{"env":{"KIJITO_API_TOKEN":"%s"}}\n' "$SECRET" > "$H/.claude/settings.json"; chmod 600 "$H/.claude/settings.json"
out=$( (cd "$P" && env -u KIJITO_API_TOKEN -u CLAUDE_CONFIG_DIR HOME="$H" bash "$INSTALLER" --allow-branch 2>&1) ); rc=$?
[ "$rc" = 0 ] && grn "the install succeeds" || red "install exited $rc"
grep -qxF "      $CMD" <<<"$out" && grn "it prints the exact connect command on its own line" || red "no connect command: $(grep -i 'connect' <<<"$out" | head -3)"
grep -q 'type /mcp, choose kijito and sign in' <<<"$out" && grn "then /mcp → sign in" || red "no /mcp sign-in step"
grep -qxF '      claude plugin install kijito@anthropic-plugin-directory' <<<"$out" \
  && grep -qF '/plugin install kijito@anthropic-plugin-directory in a session' <<<"$out" \
  && grep -qF 'start a new session or run' <<<"$out" && grep -qF '/reload-plugins in an open one, then /mcp to sign in' <<<"$out" \
  && grep -qF 'Turned on at claude.ai (Customize > Plugins)' <<<"$out" && grep -qF 'kijito@synced' <<<"$out" \
  && grn "and names the plugin route: the built-in directory install (shell or /plugin), a new session or /reload-plugins, /mcp; claude.ai sync second" \
  || red "no plugin route: $(grep -n 'plugin' <<<"$out")"
INSTALL_OUT=$out
grep -qF 'https://kijito.ai/signup' <<<"$out" && grep -qF 'https://kijito.ai/account' <<<"$out" && grn "and where to get an account and keys" || red "no signup/account links"
last=$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | tail -1)
[[ "$last" == *"In a later session, ask:  what did I tell you to remember?"* ]] && grn "the last line is the payoff: a later session that remembers" || red "last line: '$last'"
grep -q 'set up Kijito' <<<"$out" && grn "the next step names 'set up Kijito'" || red "no 'set up Kijito' step"
grep -q 'Verify context self-check now' <<<"$out" && red "it still ends by telling a terminal to run myctx.sh" || grn "it no longer sends a terminal to myctx.sh"
grep -q "$SECRET" <<<"$out" && red "the installer printed a key value" || grn "no key value is printed"
cmds=$(jq -r '[.hooks.SessionStart[].hooks[].command] | map(select(test("kijito-connector-check|session-catchup-hint"))) | length' "$H/.claude/settings.json")
[ "$cmds" = 2 ] && grn "settings.json runs both SessionStart hooks (catch-up + connector check)" || red "SessionStart commands: $cmds"
(cd "$P" && env -u KIJITO_API_TOKEN -u CLAUDE_CONFIG_DIR HOME="$H" bash "$INSTALLER" --allow-branch >/dev/null 2>&1)
cmds=$(jq -r '[.hooks.SessionStart[].hooks[].command] | map(select(test("kijito-connector-check|session-catchup-hint"))) | length' "$H/.claude/settings.json")
[ "$cmds" = 2 ] && grn "a re-run does not duplicate them" || red "after a re-run: $cmds commands"

echo "the installer, in a HOME that has one:"
read -r H P <<<"$(fresh)"; printf '{"mcpServers":{"kijito":{"type":"http","url":"https://api.kijito.ai/mcp"}}}' > "$H/.claude.json"
out=$( (cd "$P" && env -u KIJITO_API_TOKEN -u CLAUDE_CONFIG_DIR HOME="$H" bash "$INSTALLER" --allow-branch 2>&1) )
grep -q '✓ Kijito is configured for Claude Code' <<<"$out" && ! grep -qF "$CMD" <<<"$out" \
  && grn "it says Kijito is configured and does not ask to add a second server" || red "connected HOME: $(grep -i kijito <<<"$out" | head -4)"
last=$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | tail -1)
[[ "$last" == *"what did I tell you to remember?"* ]] && grn "and still ends at the payoff" || red "last line: '$last'"

echo "the plugin installs from Anthropic's plugin directory, which Claude Code has built in:"
# `claude plugin marketplace list` shows anthropic-plugin-directory with the source "Built in (Anthropic
# Directory)" (that is why the name is reserved for anyone else), and `claude plugin list --available` lists
# kijito@anthropic-plugin-directory, so the install needs no marketplace added first. The plugin's name is the
# one .claude-plugin/marketplace.json gives.
name=$(jq -r '.plugins[] | select(.name == "kijito") | .name' "$REPO/.claude-plugin/marketplace.json")
want_id="$name@anthropic-plugin-directory"
[ "$want_id" = kijito@anthropic-plugin-directory ] && grn "the install id is kijito@anthropic-plugin-directory (plugin name from marketplace.json)" || red "install id: '$want_id'"
read -r H P <<<"$(fresh)"
sm=$(hook "$H" "$P" startup | jq -r '.systemMessage // empty')
grep -qF "for the Kijito plugin instead: claude plugin install $want_id, then a new session or /reload-plugins" <<<"$sm" \
  && grep -qF 'turned on at claude.ai under Customize > Plugins, it syncs into Claude Code as kijito@synced' <<<"$sm" \
  && grn "the hook's message to the person leads with the directory install, then names the claude.ai sync" || red "hook plugin route: $sm"
# No shipped text may call the directory's name unusable: that belief replaced the one command that works.
for f in "$REPO/README.md" "$REPO/providers/claude/install.sh" "$KC" "$REPO/providers/claude/skills/kijito-start/SKILL.md"; do
  n=$(grep -ciE 'reserves that marketplace|documents no install|against it is documented|not installable' "$f")
  [ "$n" = 0 ] && grn "$(basename "$f"): no sentence calling anthropic-plugin-directory reserved or not installable" || red "$(basename "$f"): still says so ($n)"
  grep -qF "plugin install $want_id" "$f" && grn "$(basename "$f"): names 'plugin install $want_id'" || red "$(basename "$f"): no directory install"
done
python3 - "$REPO/README.md" "$want_id" <<'PY' && grn "README: the directory install leads (shell and /plugin), then a new session or /reload-plugins and /mcp; the claude.ai sync (kijito@synced) after it (both places)" \
  || red "README plugin routes incomplete or out of order"
import sys
s = " ".join(open(sys.argv[1]).read().split())
plug = s.split("## Claude app (chat / Cowork) plugin", 1)[1].split("## Install", 1)[0]
conn = s.split("### 2. Connect Kijito to Claude Code", 1)[1].split("To switch from one way", 1)[0]
need = ["`claude plugin install %s`" % sys.argv[2], "`/plugin install %s`" % sys.argv[2], "`/reload-plugins`", "`/mcp`", "`kijito@synced`"]
bad = []
for where, t in (("plugin section", plug), ("connect step", conn)):
    miss = [n for n in need if n not in t]
    bad += [(where, n) for n in miss]
    if not miss and t.index(need[0]) > t.index("`kijito@synced`"):
        bad.append((where, "the directory install does not lead"))
if bad: print(bad, file=sys.stderr); sys.exit(1)
PY
# The shell route, as far as a stand-in claude allows: the plugin command as the installer prints it reaches claude
# with exactly these arguments (nothing is installed; no real claude runs).
mkdir -p "$T/fc"; printf '#!/usr/bin/env bash\nprintf "%%s|" "$@" >> "%s/fc/argv"; echo >> "%s/fc/argv"\n' "$T" "$T" > "$T/fc/claude"; chmod +x "$T/fc/claude"
: > "$T/fc/argv"
grep -E '^      claude plugin ' <<<"$INSTALL_OUT" | while IFS= read -r c; do PATH="$T/fc:$PATH" bash -c "$c"; done
[ "$(cat "$T/fc/argv")" = "plugin|install|kijito@anthropic-plugin-directory|" ] \
  && grn "the printed plugin command reaches a stand-in claude as: plugin install kijito@anthropic-plugin-directory (and is the only one)" \
  || red "stand-in claude argv: $(cat "$T/fc/argv")"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
