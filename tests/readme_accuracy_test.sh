#!/usr/bin/env bash
# Does the README say what the code does: every environment variable, the skill count, the subagent gate,
# the prerequisites, and where the self-clearing guide is?
#
# WHY THIS EXISTS (eval 2026-12-16, docs vs code). The README claimed to list "every environment variable
# the scripts read" but missed KIJITO_LC_DIR, KIJITO_RC_PREFIX, KIJITOMON_BIN, KIJITO_BASE and
# HEARTBEAT_UNCONSUMED_SECS; its provider table said "the two skills" while three install; the self-clear
# refusal for a subagent (exit 6) can only fire on variables Claude Code does not set, and nothing said so;
# the prerequisites named neither Node.js (for npx) nor how to install tmux; and nothing linked the guide.
#
# The variable check DERIVES the list from the code (every ${VAR:-…}-style read in the Claude provider's
# scripts and installers, and every os.environ read in its Python), so a variable added later without a
# README line fails here. Script-local names and the system's own are listed below, by name.
#
#   bash tests/readme_accuracy_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
README="$REPO/README.md"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
echo "every environment variable the code reads is in the README:"
# (The Python goes to a file first: bash 3.2 mis-parses quotes inside a here-document within $( ).)
cat > "$T/scan.py" <<'PY'
import glob, os, re, sys
repo = sys.argv[1]
cl = os.path.join(repo, "providers", "claude")
files = sorted(glob.glob(os.path.join(cl, "scripts", "*.sh"))) + [os.path.join(repo, "install.sh"), os.path.join(cl, "install.sh")]
# Assigned and read inside one script (not inputs), and the system's own variables.
LOCAL = {"API_BASE", "EVENTS", "PERSONA", "SELF", "WATCH_PID", "KIJITO_CONNECTED"}
SYSTEM = {"HOME", "PATH", "PWD", "TMPDIR", "SHELL", "USER"}
found = {}
for f in files:
    for m in re.finditer(r"\$\{([A-Z][A-Z0-9_]*)(?::-|-|:\+|\+|:\?|\?)", open(f).read()):
        found.setdefault(m.group(1), set()).add(os.path.basename(f))
for f in glob.glob(os.path.join(cl, "scripts", "*.py")):
    for m in re.finditer(r"""os\.(?:environ(?:\.get\(|\[)|getenv\()\s*["']([A-Z][A-Z0-9_]*)""", open(f).read()):
        found.setdefault(m.group(1), set()).add(os.path.basename(f))
readme = open(os.path.join(repo, "README.md")).read()
names = sorted(k for k in found if k not in LOCAL | SYSTEM)
print("COUNT %d" % len(names))
for k in names:
    print(("ok    " if "`%s`" % k in readme else "MISS  ") + "%s (read by %s)" % (k, ", ".join(sorted(found[k]))))
PY
out=$(python3 "$T/scan.py" "$REPO")
n=$(sed -n 's/^COUNT //p' <<<"$out")
[ "${n:-0}" -ge 40 ] && grn "the scan found $n variables (it is not blind)" || red "the scan found only ${n:-0} variables"
miss=$(grep '^MISS' <<<"$out")
[ -z "$miss" ] && grn "all $n are named in the README" || while IFS= read -r l; do red "not in the README: ${l#MISS  }"; done <<<"$miss"
for v in KIJITO_LC_DIR KIJITO_RC_PREFIX KIJITOMON_BIN KIJITO_BASE HEARTBEAT_UNCONSUMED_SECS; do
  grep -q "^| \`$v\` |" "$README" && grn "$v has a row in the settings table" || red "$v has no row in the settings table"
done

echo "the rest of what the eval found:"
grep -q 'the two skills' "$README" && red "the README still says 'the two skills'" || grn "no 'the two skills'"
grep -q '^| `claude` | bash lifecycle scripts + the three skills' "$README" && grn "the provider table says three skills" || red "the provider table does not say three skills"
n_sk=$(ls -d "$REPO"/providers/claude/skills/*/ | wc -l | tr -d ' ')
[ "$n_sk" = 3 ] && grn "and three skills are what the provider ships" || red "the provider ships $n_sk skills"
GATE=$(awk '/^## Self-clear gate/ { on = 1; next } on && /^## / { exit } on' "$README" | tr '\n' ' ')
grep -q 'CLAUDE_AGENT_TYPE' <<<"$GATE" && grep -q 'CLAUDE_CODE_AGENT' <<<"$GATE" && grep -q 'does not set either today' <<<"$GATE" \
  && grn "the self-clear gate says the subagent check only fires on variables Claude Code does not set" || red "the subagent caveat is missing from Self-clear gate"
grep -q 'CLAUDE_AGENT_TYPE.*CLAUDE_CODE_AGENT' "$REPO/providers/claude/scripts/lifecycle-lib.sh" \
  && grn "control: those are the two variables lc_is_child reads" || red "control: lc_is_child reads something else now; update the README"
PRE=$(awk '/^### Before you start/ { on = 1; next } on && /^##/ { exit } on' "$README" | tr '\n' ' ')
miss=""
for pat in 'Node\.js' 'npx' 'python3' '`jq`' 'brew install tmux' 'apt install tmux' 'dnf install tmux' 'tmux new'; do
  grep -q -- "$pat" <<<"$PRE" || miss="$miss [$pat]"
done
[ -z "$miss" ] && grn "prerequisites name Node.js (npx), python3, jq, and how to install tmux on each OS" || red "prerequisites missing:$miss"
head -20 "$README" | grep -qF 'https://kijito.ai/docs/self-clearing' && grn "the self-clearing guide is linked near the top" || red "no link to https://kijito.ai/docs/self-clearing in the first 20 lines"

echo "what the third cold eval (2026-12-16) found:"
# Auto mode is not a way out of prompts on its own: Claude Code's permission-modes page says the classifier's
# repeated blocks (3 in a row or 20 in total) make it resume prompting. A pane meant to run for days needs the
# allow list with dontAsk or denyInsteadOfPrompting.
UP=$(awk '/^## Unattended panes: permissions/ { on = 1; next } on && /^## / { exit } on' "$README" | tr '\n' ' ' | tr -s ' ')
grep -q '3 times in a row or 20 times in total' <<<"$UP" && grep -q 'resumes prompting' <<<"$UP" \
  && grep -qF 'https://code.claude.com/docs/en/permission-modes' <<<"$UP" \
  && grn "Unattended panes: auto mode falls back to prompts (3 in a row or 20 in total, from Claude Code's docs)" \
  || red "Unattended panes does not say auto mode falls back to prompts after 3 blocks in a row or 20 in total"
# (Since the fifth cold eval, stall 2, denyInsteadOfPrompting is recommended per launch, with --settings: in user
# settings it reaches every Claude Code session on the machine. tests/loop_permissions_test.sh part D pins that.)
grep -qE 'For a pane meant to run for days, use the allow list below together with `--permission-mode dontAsk`, or with `"denyInsteadOfPrompting": true` passed for that launch only' <<<"$UP" \
  && grn "Unattended panes recommends the allow list with dontAsk or denyInsteadOfPrompting for days-long panes" \
  || red "no days-long recommendation (allow list + dontAsk or denyInsteadOfPrompting)"
# totalTokensReminder is not in Claude Code's public settings reference: wherever the README presents it, it says
# so and names myctx.sh as the measurement that does not depend on it.
python3 - "$README" > "$T/ttr.txt" <<'PY'
import re, sys
paras = re.split(r"\n\s*\n", open(sys.argv[1], encoding="utf-8").read())
hits = [" ".join(p.split()) for p in paras if "totalTokensReminder" in p]
print("COUNT %d" % len(hits))
for p in hits:
    ok = "not in Claude Code's public" in p and "settings-reference" in p and "~/.claude/myctx.sh" in p
    print(("ok    " if ok else "FAIL  ") + "a README paragraph presenting totalTokensReminder says it is undocumented and names myctx.sh: " + p[:120])
PY
n=$(sed -n 's/^COUNT //p' "$T/ttr.txt")
[ "${n:-0}" -ge 1 ] && grn "the README mentions totalTokensReminder ($n paragraph(s)) - the check is not blind" || red "the README no longer mentions totalTokensReminder: update this check"
while IFS= read -r l; do case "$l" in ok*) grn "${l#ok    }" ;; FAIL*) red "${l#FAIL  }" ;; esac; done < <(grep -E '^(ok|FAIL) ' "$T/ttr.txt")

echo "what the fifth cold eval (2026-12-16) found in the docs:"
# Auto mode is the built-in starting mode of recent Claude Code versions for interactive terminal sessions
# (permission-modes docs: v2.1.283, and v2.1.326 under the HIPAA configuration), unless a settings file sets another
# defaultMode or turns auto mode off. The README framed Manual as the default and auto mode as an opt-in "where your
# plan has it".
UP=$(awk '/^## Unattended panes: permissions/ { on = 1; next } on && /^## / { exit } on' "$README" | tr '\n' ' ' | tr -s ' ')
grep -qF 'recent Claude Code versions start interactive terminal sessions in auto mode unless a settings file sets another `defaultMode` or turns auto mode off' <<<"$UP" \
  && ! grep -qF '(where your plan has it)' <<<"$UP" && ! grep -qF "In Claude Code's default mode each one waits" <<<"$UP" \
  && grn "Unattended panes: recent versions start in auto mode; Manual is not called the default, auto mode not an opt-in by plan" \
  || red "Unattended panes still frames Manual as the default or auto mode as 'where your plan has it'"
# "refuses every edit" was said of dontAsk and denyInsteadOfPrompting alike; denyInsteadOfPrompting refuses only what
# would otherwise prompt, so acceptEdits and auto mode's classifier still let a call through (settings reference).
grep -qF 'under `acceptEdits` the edits inside the working directory go ahead' <<<"$UP" \
  && ! grep -qF 'Under `dontAsk` or `denyInsteadOfPrompting`, anything no rule or mode allows is refused rather than asked, so a pane with only the loop' <<<"$UP" \
  && grn "Unattended panes: what is refused is said per mode (dontAsk, and denyInsteadOfPrompting in Manual, acceptEdits, auto)" \
  || red "Unattended panes still says denyInsteadOfPrompting refuses every edit whatever the mode"
echo "one command for one step (the fifth cold eval, 2026-12-16):"
# One command for one step: kijito-start and the README's troubleshooting restart a systemd producer with the
# lib's command (kijito_restart_hint), the one the hook, the waiter and the self-test print.
lib_cmd=$(bash -c '. "$1"; kijito_restart_hint systemd "<P>"' _ "$REPO/providers/claude/scripts/kijito-persona-lib.sh")
skill="$REPO/providers/claude/skills/kijito-start/SKILL.md"
[ "$lib_cmd" = 'systemctl --user enable --now kijito-inbox-monitor@<P>' ] && grep -qF "\`$lib_cmd\`" "$skill" \
  && grep -qF "\`${lib_cmd/<P>/<name>}\`" "$README" && ! grep -q 'systemctl --user restart kijito-inbox-monitor' "$skill" "$README" \
  && grn "kijito-start and the README name the lib's systemd command ($lib_cmd), never 'systemctl --user restart'" \
  || red "the systemd restart command differs from the lib's ('$lib_cmd'): $(grep -n 'systemctl --user' "$skill" "$README" | cut -c1-120)"
# The troubleshooting entry for "inbox producer down" says what the hook and the waiter tell an armed pane (a review,
# 2026-12-17; the site list's item 16): it does not ask, it counts as unattended unless the person types to it.
note=$(bash -c '. "$1"; kijito_armed_unattended_note' _ "$REPO/providers/claude/scripts/kijito-persona-lib.sh")
TS=$(awk '/^- \*\*The agent reports `inbox producer down`/ { on = 1 } on && /^- \*\*/ && !/inbox producer down/ { exit } on' "$README" | tr '\n' ' ' | tr -s ' ')
[ -n "$note" ] && grep -qF 'On an armed pane the agent does not ask: it counts as unattended unless you type to it.' <<<"$TS" \
  && grn "troubleshooting 'inbox producer down': on an armed pane the agent does not ask (it counts as unattended unless you type to it)" \
  || red "troubleshooting 'inbox producer down' lacks the armed-pane sentence: '$TS'"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
