#!/usr/bin/env bash
# The Kijito plugin for the Claude app (plugins/kijito) still installs on claude.ai and Cowork, and it
# stays within what Anthropic's plugin directory accepts from an unverified organization.
#
# WHY THIS EXISTS. Each check below is a way the plugin breaks on a surface nobody tests by hand:
#   • claude.ai caps a skill description at 200 characters. A longer one is a skill that does not
#     load in chat, and Claude Code accepts it without a word.
#   • A top-level bin/ inside the plugin folder makes claude.ai and Cowork refuse the whole plugin.
#     The REPO root has a bin/ (the npm CLI), which is fine only because the marketplace points at the
#     plugin subfolder, so that pointer is checked too.
#   • The plugin's .mcp.json reaches every person who installs it, so it must carry no header or key.
#   • The directory refuses hooks, scripts and the network field from an unverified organization.
#
#   bash tests/plugin_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="$REPO/plugins/kijito"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }

echo "== descriptions: every skill and command has one, on one line, at most 200 characters =="
# Python counts characters, not bytes, which is what the cap is about.
desc_report="$(python3 -I - "$PLUGIN" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
files = sorted(root.glob("skills/*/SKILL.md")) + sorted(root.glob("commands/*.md"))
if not files:
    print("FAIL|no skills or commands found under " + str(root))
for f in files:
    rel = f.relative_to(root)
    lines = f.read_text(encoding="utf-8").splitlines()
    if not lines or lines[0].strip() != "---":
        print(f"FAIL|{rel}: no frontmatter"); continue
    try:
        end = lines.index("---", 1)
    except ValueError:
        print(f"FAIL|{rel}: frontmatter is not closed"); continue
    front = lines[1:end]
    desc = [l for l in front if l.startswith("description:")]
    if len(desc) != 1:
        print(f"FAIL|{rel}: expected one description line, found {len(desc)}"); continue
    value = desc[0][len("description:"):].strip()
    # A block scalar (> or |) continues on later lines, so the one-line value would undercount.
    if value[:1] in (">", "|"):
        print(f"FAIL|{rel}: description is a YAML block scalar; keep it on one line"); continue
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        value = value[1:-1]
    if not value:
        print(f"FAIL|{rel}: description is empty"); continue
    verdict = "ok" if len(value) <= 200 else "FAIL"
    print(f"{verdict}|{rel}: description is {len(value)} characters (cap 200)")
    if f.name == "SKILL.md":
        names = [l[len("name:"):].strip() for l in front if l.startswith("name:")]
        if names and names[0] != f.parent.name:
            print(f"FAIL|{rel}: name '{names[0]}' does not match its folder '{f.parent.name}'")
PY
)"
while IFS='|' read -r verdict msg; do
  [ -n "$verdict" ] || continue
  if [ "$verdict" = ok ]; then grn "$msg"; else red "$msg"; fi
done <<EOF
$desc_report
EOF

echo "== the plugin folder installs on claude.ai and Cowork =="
if [ -e "$PLUGIN/bin" ]; then
  red "plugins/kijito/bin exists: claude.ai and Cowork refuse a plugin with a top-level bin/"
else
  grn "plugins/kijito has no top-level bin/"
fi
python3 -I - "$REPO" <<'PY' && grn "marketplace lists plugin 'kijito' at ./plugins/kijito, and the names agree" \
                                || red "marketplace entry and plugins/kijito/.claude-plugin/plugin.json disagree"
import json, pathlib, sys
repo = pathlib.Path(sys.argv[1])
market = json.loads((repo / ".claude-plugin/marketplace.json").read_text())
manifest = json.loads((repo / "plugins/kijito/.claude-plugin/plugin.json").read_text())
entries = [p for p in market["plugins"] if p["name"] == "kijito"]
assert len(entries) == 1, entries
assert entries[0]["source"] == "./plugins/kijito", entries[0]["source"]
assert manifest["name"] == "kijito", manifest["name"]
PY
python3 -I - "$PLUGIN/.mcp.json" <<'PY' && grn ".mcp.json is one remote http server with no headers or credentials" \
                                         || red ".mcp.json must be a plain http URL with no headers, token or key"
import json, re, sys
raw = open(sys.argv[1]).read()
servers = json.loads(raw)["mcpServers"]
assert list(servers) == ["kijito"], list(servers)
s = servers["kijito"]
assert s == {"type": "http", "url": "https://api.kijito.ai/mcp"}, s
assert not re.search(r"bearer|token|api[_-]?key|authorization|secret", raw, re.I)
PY

echo "== directory rules for an unverified organization: no hooks, no scripts, no network field =="
# Anthropic's plugin directory refuses hooks, scripts and fields outside its allowed list from an
# organization that is not Verified (portal validation, 2026-12-08), so the plugin ships none of them.
[ ! -e "$PLUGIN/hooks" ] && grn "no hooks/ folder" || red "hooks/ is back: the directory refuses hooks from an unverified organization"
scripts=$(find "$PLUGIN" -type f \( -name '*.sh' -o -name '*.py' -o -name '*.js' -o -name '*.mjs' -o -perm -u+x \) | sed "s|$PLUGIN/||")
[ -z "$scripts" ] && grn "no scripts or executable files" || red "scripts in the plugin: $scripts"
python3 -I - "$PLUGIN/.claude-plugin/plugin.json" <<'PY' && grn "plugin.json has no hooks or network field" || red "plugin.json carries hooks or network"
import json, sys
d = json.load(open(sys.argv[1]))
assert "hooks" not in d and "network" not in d, sorted(d)
PY

echo
echo "plugin_test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
