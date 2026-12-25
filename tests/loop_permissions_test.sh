#!/usr/bin/env bash
# Can an unattended pane run the self-clear loop without stopping on a permission prompt?
#
# WHY THIS EXISTS. After every /clear an armed pane runs commands by itself: the catch-up skill, the inbox
# waiter, myctx, the memory pass, self-clear. In Claude Code's default mode each one waits for an approval
# that nobody is there to give, and the heartbeat never answers a prompt. The README's allow list covered
# only some of them, and two scripts printed commands with an ABSOLUTE path
# ('/Users/<you>/.claude/kijito-inbox-start.sh', python3 -I /Users/<you>/.claude/kijito-inbox-wait.py), which a
# `Bash(~/.claude/… *)` rule does not match because a Bash rule matches the command text as typed. So a pane
# that followed the README literally worked for one /clear and stalled on the next.
#
# What must hold:
#   A. the installed SessionStart hook and kijito-inbox-start.sh print the installed scripts as ~/.claude/…;
#   B. ONE list: README's JSON block == providers/claude/loop-permissions.json, and every row of the README's
#      command -> rule table is matched by its rule under Claude Code's matching rules;
#   C. every command the hook, the skills, the CLAUDE.md snippet, kijito-inbox-start.sh and the heartbeat's
#      nudges tell the agent to run is matched by that list, or is named in the README as left out on purpose;
#      kijito-inbox-start.sh itself is left out (it hands a key file to a server: a one-time setup step a
#      person runs, and the producer it starts survives /clear), and no rule in the list matches it;
#   F. and nothing the agent reads tells it to run kijito-inbox-start.sh: every mention is the PERSON's step,
#      and the texts that say "arm the inbox" say it only for an inbox that is set up (the third cold eval,
#      2026-12-16, stall 1: after every /clear the hook told the agent to run it, the list left it to prompt,
#      and an unattended pane stopped on a permission menu nobody answers). Checked on the hook's output with a
#      persona marker and no stream, with no stream and the monitor installed, and with a stream and no
#      producer; on the waiter's no-stream line, the lib's sentence, the skills, the snippet, the autosend
#      prompt and the heartbeat's nudges. Controls: the 0.2.27 wording of each fails, the person's step passes.
#   G. a SUPERVISED producer that is down is the person's to restart: every text that names systemctl/launchctl
#      for it (the hook's producer lines, the waiter's NO STREAM line, kijito-start, the lib) makes it the person's
#      call (attended: tell them, or run it with their approval; unattended: "inbox producer down" in the report,
#      peek, carry on), never "restart THAT" / "Start it: <command>" (the fourth cold eval: the allow list leaves
#      those to prompt on purpose, so an unattended pane told to restart one stopped on a menu), and no rule in
#      the list matches either command.
#   D. the installer writes no permission rule without --allow-loop, and with it appends exactly the list
#      (keeping the user's rules and their order, no duplicates on a re-run), and says once that the rules
#      apply to every session and that kijito_persona also allows retire, merge and rename;
#   E. the MCP rules are per tool: the tool names are DERIVED from the text of the skills, the hook and the
#      snippet, and each one is allowed under each of the four connections the README names, with no
#      wildcard and nothing that reaches kijito_admin, kijito_api_key, kijito_configure, kijito_unlock or
#      kijito_theme (those five are named in the README as left out). A new mention without a rule fails.
#      kijito_dream is among them (the fourth cold eval, 2026-12-16, stall 2): the Kijito server's own MCP
#      instructions end a session's wrap-up with "then `kijito_dream` to consolidate", so an armed pane that
#      follows them at the end of its memory pass met a permission menu; kijito-qa-memory names it as optional,
#      and kijito_remember_batch / kijito_get_batch (the several-at-once forms) are named and allowed too.
#
#   bash tests/loop_permissions_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD="$REPO/providers/claude/scripts"
RULES="$REPO/providers/claude/loop-permissions.json"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed"; exit 0; }

T="$(mktemp -d)"
cleanup() { pkill -f "$T/bin/kijito-inbox-monitor" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT INT TERM
mkdir -p "$T/bin" "$T/shims" "$T/inst/.claude" "$T/proj" "$T/out"
# The INSTALLED layout: the scripts sit in $HOME/.claude, which is what makes ~/.claude/… the right spelling.
cp "$SD/"* "$T/inst/.claude/"
printf 'alice\n' > "$T/proj/.kijito_persona"
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/shims/pgrep"; chmod +x "$T/shims/pgrep"   # nothing running
# No supervisor here, whatever this machine runs: a Mac with a real launchd job (or a box with a kijito unit)
# would otherwise make the supervisor probe answer for the host instead of the fixture.
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/shims/launchctl"; chmod +x "$T/shims/launchctl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/shims/systemctl"; chmod +x "$T/shims/systemctl"   # knows no units
# The hook's text NAMES an install command; it must never RUN one (a stray backtick in that text once did).
for c in uv pipx; do printf '#!/usr/bin/env bash\necho "$0 $*" >> "%s/out/ran-installer"\nexit 1\n' "$T" > "$T/shims/$c"; chmod +x "$T/shims/$c"; done

hook() {  # $1 = HOME, rest = extra env; the installed hook's stdout for a session in $T/proj
  local h="$1"; shift
  printf '{"source":"clear","cwd":"%s"}' "$T/proj" \
    | (cd "$T/proj" && env -u TMUX -u TMUX_PANE -u KIJITO_AUTOCATCHUP -u KIJITOMON_BIN -u CLAUDE_CODE_SESSION_ID \
        PATH="$T/shims:/usr/bin:/bin:${PATH}" HOME="$h" CLAUDE_PROJECT_DIR="$T/proj" "$@" \
        bash "$h/.claude/session-catchup-hint.sh" 2>/dev/null)
}

echo "A. the installed scripts print themselves as ~/.claude/…"
out=$(hook "$T/inst"); printf '%s\n' "$out" > "$T/out/hook-nostream.txt"
# The command is still printed (for the person to run), spelled as the person would type it.
if grep -qF "~/.claude/kijito-inbox-start.sh --persona 'alice'" <<<"$out"; then
  grn "hook, no stream yet: the person's command is written ~/.claude/kijito-inbox-start.sh --persona 'alice'"
else red "hook, no stream yet: $(grep -n 'kijito-inbox-start' <<<"$out")"; fi
grep -qF "$T/inst/.claude/" <<<"$out" && red "hook, no stream yet: an absolute ~/.claude path is printed: $(grep -nF "$T/inst/.claude/" <<<"$out" | head -2)" \
  || grn "hook, no stream yet: no absolute /…/.claude/ path anywhere in the text"
[ -e "$T/out/ran-installer" ] && red "hook, no stream yet: the hook RAN an installer: $(cat "$T/out/ran-installer")" \
  || grn "hook, no stream yet: it names the install command and runs nothing (no uv, no pipx)"

# A stream that resolves: a producer that answers --safe-persona, and the stream file it names.
cat > "$T/bin/kijito-inbox-monitor" <<'SHIM'
#!/usr/bin/env bash
[ "${1:-}" = --safe-persona ] && { printf '%s' "$2"; exit 0; }
ev=""; p=""
while [ $# -gt 0 ]; do case "$1" in --events-file) ev=$2; shift 2 ;; --persona) p=$2; shift 2 ;; *) shift ;; esac; done
printf '{"event": "armed", "persona": "%s", "cursor": 1}\n' "$p" >> "$ev"
sleep 300 & wait
SHIM
chmod +x "$T/bin/kijito-inbox-monitor"
out=$(hook "$T/inst" KIJITOMON_BIN="$T/bin/kijito-inbox-monitor"); printf '%s\n' "$out" > "$T/out/hook-nostream-monitor.txt"
mkdir -p "$T/inst/.local/state/kijito-inbox-monitor"
printf '{"event": "armed", "persona": "alice"}\n' > "$T/inst/.local/state/kijito-inbox-monitor/events.alice.ndjson"
out=$(hook "$T/inst" KIJITOMON_BIN="$T/bin/kijito-inbox-monitor"); printf '%s\n' "$out" > "$T/out/hook-stream.txt"
# The same stream with its producer running (a pgrep that answers for the producer, and for no consumer): the
# arming block, whose waiter line must be the installed spelling. (With no producer and no supervisor the stream
# is a dead one, and the hook arms nothing there: part F.)
mkdir -p "$T/shims-up"; cp "$T/shims/"* "$T/shims-up/"
printf '#!/usr/bin/env bash\ncase "$*" in *tail*) exit 1 ;; *monitor*) echo 4242; exit 0 ;; esac\nexit 1\n' > "$T/shims-up/pgrep"
chmod +x "$T/shims-up/pgrep"
out=$(hook "$T/inst" KIJITOMON_BIN="$T/bin/kijito-inbox-monitor" PATH="$T/shims-up:/usr/bin:/bin:${PATH}"); printf '%s\n' "$out" > "$T/out/hook-stream-up.txt"
grep -qF 'Bash(command="python3 -I ~/.claude/kijito-inbox-wait.py --persona' <<<"$out" && grep -q "producer: UP for 'alice'" <<<"$out" \
  && grn "hook, stream known and its producer up: the waiter is python3 -I ~/.claude/kijito-inbox-wait.py" \
  || red "hook, stream known: $(grep -n -e 'kijito-inbox-wait' -e 'producer:' <<<"$out")"
# The waiter's own NO STREAM line (installed copy, no supervisor): the agent reads it when it arms on nothing.
out=$(cd "$T/proj" && env -u CLAUDE_PROJECT_DIR -u KIJITOMON_BIN HOME="$T/inst" PATH="$T/shims:/usr/bin:/bin:${PATH}" \
      python3 -I "$T/inst/.claude/kijito-inbox-wait.py" --persona alice --events "$T/inst/no-such-stream.ndjson" 2>&1); rc=$?
printf '%s\n' "$out" > "$T/out/waiter-nostream.txt"
[ "$rc" = 2 ] && grn "waiter, no stream: exit 2 (its line is checked in part F)" || red "waiter, no stream: rc=$rc $out"

# kijito-inbox-start.sh, installed, to its exit-3 text (stream proven, consumer left). The self-test is
# shimmed AT the installed path, so the line it prints is the installed one (no network).
cat > "$T/inst/.claude/inbox-selftest.sh" <<'SHIM'
#!/usr/bin/env bash
echo "  ok    stream: the message reached x after ~1s"; echo "  FAIL  consumer: nothing reads x"; exit 1
SHIM
chmod +x "$T/inst/.claude/inbox-selftest.sh"
IH="$T/inst"     # the installed HOME, named so a path below it reads as home-relative (key_locations_coverage)
mkdir -p "$IH/.config/kijito-inbox-monitor"; printf 'kjt_x' > "$IH/.config/kijito-inbox-monitor/token"
chmod 600 "$IH/.config/kijito-inbox-monitor/token"
rm -f "$T/inst/.local/state/kijito-inbox-monitor/events.alice.ndjson"
out=$(cd "$T/proj" && env -u KIJITOMON_TOKEN_FILE -u CLAUDE_PROJECT_DIR -u KIJITO_BASE -u KIJITO_SELFTEST HOME="$T/inst" \
      PATH="$T/bin:/usr/bin:/bin" bash "$T/inst/.claude/kijito-inbox-start.sh" --persona alice 2>&1); rc=$?
printf '%s\n' "$out" > "$T/out/inbox-start.txt"
pkill -f "$T/bin/kijito-inbox-monitor" 2>/dev/null
if [ "$rc" = 3 ] && grep -qF 'python3 -I ~/.claude/kijito-inbox-wait.py --persona alice --events' <<<"$out" \
   && grep -qF '~/.claude/inbox-selftest.sh --persona alice' <<<"$out"; then
  grn "kijito-inbox-start.sh (installed, exit 3): the waiter and the self-test are printed as ~/.claude/…"
else red "kijito-inbox-start.sh: rc=$rc $(grep -n -E 'kijito-inbox-wait|inbox-selftest' <<<"$out")"; fi

echo "B. one list, in the installer's file and in the README"
python3 - "$REPO/README.md" "$RULES" <<'PY' > "$T/out/b.txt"; rc=$?
import json, re, sys
readme, rules = open(sys.argv[1]).read(), json.load(open(sys.argv[2]))["allow"]
sec = readme.split("## Unattended panes: permissions", 1)[1].split("\n## ", 1)[0]
blocks = re.findall(r"```json\n(.*?)```", sec, re.S)
ok = True
got = None
for b in blocks:
    try:
        d = json.loads(b)
    except ValueError:
        continue
    if "permissions" in d:
        got = d["permissions"].get("allow")
if got == rules:
    print("ok    the README's allow list is exactly loop-permissions.json (%d rules)" % len(rules))
else:
    ok = False; print("FAIL  README allow list %r != loop-permissions.json %r" % (got, rules))
print("RULES " + json.dumps(rules))
rows = [l for l in sec.splitlines() if l.startswith("| ") and not l.startswith("| The agent runs") and not l.startswith("|---")]
if len(rows) < 10:
    ok = False; print("FAIL  the command -> rule table has %d rows" % len(rows))
for l in rows:
    cells = [c.strip() for c in l.strip().strip("|").split("|")]
    if len(cells) != 3:
        ok = False; print("FAIL  table row is not 3 cells: " + l); continue
    cmds = re.findall(r"`([^`]+)`", cells[0]); rr = re.findall(r"`([^`]+)`", cells[2])
    for r in rr:
        if r not in rules:
            ok = False; print("FAIL  the table names a rule that is not in the list: " + r)
    print("ROW " + json.dumps({"cmds": cmds, "rules": rr, "what": cells[0]}))
sys.exit(0 if ok else 1)
PY
grep -E '^(ok|FAIL) ' "$T/out/b.txt" | while IFS= read -r l; do echo "  $l"; done
pass=$((pass + $(grep -c '^ok ' "$T/out/b.txt"))); fail=$((fail + $(grep -c '^FAIL ' "$T/out/b.txt")))

# The matcher: Claude Code's documented Bash rule matching (a rule without * is one exact command; * stands
# for any text; a trailing " *" that is the only wildcard also matches the bare command; a compound command
# needs every part allowed). Placeholders like <p> are filled in before matching.
cat > "$T/match.py" <<'PY'
import json, re, sys
rules = json.loads(sys.argv[1])
def bash_match(rule, cmd):
    m = re.fullmatch(r"Bash\((.*)\)", rule)
    if not m:
        return False
    spec = m.group(1)
    if "*" not in spec:
        return cmd == spec
    if spec.endswith(" *") and spec.count("*") == 1 and cmd == spec[:-2]:
        return True
    rx = "".join(".*" if ch == "*" else re.escape(ch) for ch in spec)
    return re.fullmatch(rx, cmd, re.S) is not None
def parts(cmd):
    out, cur, q, i = [], "", None, 0
    while i < len(cmd):
        c = cmd[i]
        if q:
            cur += c
            if c == q: q = None
        elif c in "'\"":
            q = c; cur += c
        elif cmd[i:i+2] in ("&&", "||"):
            out.append(cur); cur = ""; i += 1
        elif c in ";|\n":
            out.append(cur); cur = ""
        else:
            cur += c
        i += 1
    out.append(cur)
    return [p.strip() for p in out if p.strip()]
def fill(cmd):
    cmd = re.sub(r"<[a-zA-Z ][^<>]*>", "x", cmd)
    cmd = cmd.replace("…", "x").replace("$STREAM", "/s").replace('"$STREAM"', "/s")
    return re.sub(r"\s+#.*$", "", cmd).strip()
def allowed(cmd):
    cmd = fill(cmd)
    for p in parts(cmd):
        p = re.sub(r"\s+2?>\s*/dev/null$", "", p)
        if not any(bash_match(r, p) for r in rules):
            return False
    return True
if __name__ == "__main__":
    bad = 0
    for line in sys.stdin:
        line = line.rstrip("\n")
        if not line: continue
        src, cmd = line.split("\t", 1)
        print(("ok  " if allowed(cmd) else "NO  ") + src + "\t" + cmd)
PY
RULES_JSON=$(jq -c '.allow' "$RULES")
# Every row of the README table: each command is matched by a rule the row names.
cat > "$T/rows.py" <<'PY'
import json, sys, importlib.util
spec = importlib.util.spec_from_file_location("m", sys.argv[2]); m = importlib.util.module_from_spec(spec)
sys.argv = [sys.argv[0], sys.argv[1]]; spec.loader.exec_module(m)
for line in sys.stdin:
    row = json.loads(line)
    bash = [r for r in row["rules"] if r.startswith("Bash(")]
    for c in row["cmds"]:
        if not c.startswith(("~/", "python3", "pgrep", "ls ")):
            continue
        hit = any(m.bash_match(r, m.fill(c)) for r in bash)
        print(("ok    " if hit else "FAIL  ") + "table row: %s  <-  %s" % (c, " / ".join(bash)))
PY
grep '^ROW ' "$T/out/b.txt" | sed 's/^ROW //' | python3 "$T/rows.py" "$RULES_JSON" "$T/match.py" > "$T/out/rows.txt"
while IFS= read -r l; do echo "  $l"; done < "$T/out/rows.txt"
pass=$((pass + $(grep -c '^ok ' "$T/out/rows.txt"))); fail=$((fail + $(grep -c '^FAIL ' "$T/out/rows.txt")))

echo "C. every command the loop is told to run is allowed, or named as left out on purpose"
# Collect "source<TAB>command" lines from everything that tells the agent what to run.
python3 - "$REPO" "$T/out" <<'PY' > "$T/out/cmds.tsv"
import re, sys, os
repo, out = sys.argv[1], sys.argv[2]
cl = os.path.join(repo, "providers", "claude")
def rd(p): return open(p, encoding="utf-8").read()
src = {
    "snippet": rd(os.path.join(cl, "CLAUDE.md.snippet")),
    "kijito-start": rd(os.path.join(cl, "skills", "kijito-start", "SKILL.md")),
    "kijito-qa-memory": rd(os.path.join(cl, "skills", "kijito-qa-memory", "SKILL.md")),
    "hook(no stream)": rd(os.path.join(out, "hook-nostream.txt")),
    "hook(stream, no producer)": rd(os.path.join(out, "hook-stream.txt")),
    "hook(stream, producer up)": rd(os.path.join(out, "hook-stream-up.txt")),
    "hook(no stream, monitor)": rd(os.path.join(out, "hook-nostream-monitor.txt")),
    "waiter(no stream)": rd(os.path.join(out, "waiter-nostream.txt")),
    "kijito-inbox-start": rd(os.path.join(out, "inbox-start.txt")),
}
# The heartbeat's nudge texts (the prompt="…" assignments in the watchdog).
hb = rd(os.path.join(cl, "scripts", "heartbeat-watchdog.sh"))
src["heartbeat nudge"] = "\n".join(re.findall(r'prompt="([^"]*)"', hb))
# A person runs these, never the agent: the launcher, the kill switch, files named as places, not commands.
HUMAN = ("claude-armed.sh", ".lifecycle/STOP", "CLAUDE.md", "settings.json", "skills/", ".kijito_api_token",
         "kijito-tools.CLAUDE.md.snippet", "heartbeat-watchdog.sh")
CMD_START = re.compile(r"^(~/\.claude/|python3 |pgrep |ls |ps |kill |systemctl |launchctl |git |touch |rm )")
seen = set()
def emit(s, c):
    c = c.strip().rstrip(".,;:")
    if not c or (s, c) in seen: return
    if any(h in c for h in HUMAN) and not c.startswith(("python3", "pgrep")): return
    seen.add((s, c)); print(s + "\t" + c)
for s, text in src.items():
    # 1. Bash(command="…") calls the hook prints.
    for c in re.findall(r'Bash\(command="([^"]*)"', text): emit(s, c)
    # 2. fenced shell blocks, one command per non-comment line.
    for blk in re.findall(r"```(?:bash|sh)\n(.*?)```", text, re.S):
        for line in blk.splitlines():
            line = re.sub(r"\s+#.*$", "", line).strip()
            if line and not line.startswith("#") and CMD_START.match(line): emit(s, line)
    # 3. inline code spans that are commands.
    for c in re.findall(r"`([^`\n]+)`", text):
        if CMD_START.match(c): emit(s, c)
    # 4. bare ~/.claude/<script> mentions in running text (the hook and the nudges write them unquoted).
    for m in re.finditer(r"(?:python3 (?:-I )?)?~/\.claude/[A-Za-z0-9._-]+\.(?:sh|py)(?: (?:--?[a-z][a-z-]*|on|off|done|resume|status)(?: '[^']*'| [A-Za-z0-9_./-]+)?)*", text):
        emit(s, m.group(0))
PY
python3 "$T/match.py" "$RULES_JSON" < "$T/out/cmds.tsv" > "$T/out/verdicts.txt"
# Left out on purpose: each such command word must be named in the README's "Left out on purpose" sentence.
LEFT_OUT=$(python3 - "$REPO/README.md" <<'PY'
import sys
s = open(sys.argv[1]).read().split("## Unattended panes: permissions", 1)[1].split("\n## ", 1)[0]
print(s.split("Left out on purpose", 1)[1].split("\n\n", 1)[0] if "Left out on purpose" in s else "")
PY
)
n_ok=0
while IFS=$'\t' read -r verdict cmd; do
  src="${verdict#* }"; src="${src#"${src%%[![:space:]]*}"}"
  case "$verdict" in
    ok*) n_ok=$((n_ok+1)) ;;
    *)
      word="${cmd%% *}"
      case "$word" in
        '~/.claude/kijito-inbox-start.sh')
          if grep -qF '`~/.claude/kijito-inbox-start.sh`' <<<"$LEFT_OUT"; then
            grn "left out on purpose (a setup step a person runs) and named in the README: [$src] $cmd"
          else red "[$src] '$cmd' is not allowed and the README does not name it as left out"; fi ;;
        ps|kill|systemctl|launchctl)
          if grep -qF "\`$word " <<<"$LEFT_OUT"; then grn "left out on purpose and named in the README: [$src] $cmd"
          else red "[$src] '$cmd' is neither allowed nor named in the README as left out"; fi ;;
        git)
          grn "read-only git, allowed by Claude Code without a rule inside the working directory: [$src] $cmd" ;;
        *) red "NOT ALLOWED by the list: [$src] $cmd" ;;
      esac ;;
  esac
done < "$T/out/verdicts.txt"
[ "$n_ok" -ge 12 ] && grn "$n_ok commands the loop is told to run are matched by the list" || red "only $n_ok commands matched: $(cat "$T/out/verdicts.txt")"
for must in '~/.claude/myctx.sh' '~/.claude/self-clear.sh' '~/.claude/kijito-qa-pass.sh' '~/.claude/arm-session.sh done' \
            'python3 -I ~/.claude/kijito-inbox-wait.py' '~/.claude/kijito-inbox-start.sh' 'pgrep -f' \
            'ls ~/.kijito-monitor/' 'ls ~/.local/state/kijito-inbox-monitor/'; do
  grep -qF -- "$must" "$T/out/cmds.tsv" && grn "the scan found '$must' (the scan is not blind)" || red "the scan did not find '$must'"
done
# kijito-inbox-start.sh sends a key file to the server it is given and leaves a producer running: no rule in
# the list may match it, with or without arguments (an unattended agent would run it unprompted).
ctl=$(printf 'x\t%s\nx\t%s\n' "~/.claude/kijito-inbox-start.sh" \
      "~/.claude/kijito-inbox-start.sh --persona a --api-base https://example.invalid --token-file ~/.ssh/key" \
      | python3 "$T/match.py" "$RULES_JSON" | grep -c '^NO ')
[ "$ctl" = 2 ] && grn "no rule in the list matches ~/.claude/kijito-inbox-start.sh (bare or with --api-base/--token-file)" \
  || red "a rule in the list matches kijito-inbox-start.sh ($ctl of 2 refused)"
# The stream-directory listings are exact rules: they match the three `ls <dir>/` commands the skill writes and
# never an `ls` that names another path (a `*` after the directory would match `ls <dir>/ <anything>`).
ctl=$(printf 'x\t%s\nx\t%s\nx\t%s\n' "ls ~/.kijito-monitor/ ~/.ssh" "ls ~/.cache/kijito-inbox-monitor/x /etc" \
      "ls ~/.local/state/kijito-inbox-monitor/../../.ssh" | python3 "$T/match.py" "$RULES_JSON" | grep -c '^NO ')
okl=$(printf 'x\t%s\nx\t%s\nx\t%s\n' "ls ~/.kijito-monitor/" "ls ~/.cache/kijito-inbox-monitor/" "ls ~/.local/state/kijito-inbox-monitor/" \
      | python3 "$T/match.py" "$RULES_JSON" | grep -c '^ok ')
[ "$ctl" = 3 ] && [ "$okl" = 3 ] && grn "the ls rules match the three stream-directory listings and no ls of another path" \
  || red "ls rules: $okl of 3 listings allowed, $ctl of 3 other-path listings refused"
for sk in kijito-start kijito-qa-memory; do
  jq -e --arg a "Skill($sk)" --arg b "Skill($sk *)" '.allow | index($a) != null and index($b) != null' "$RULES" >/dev/null \
    && grn "Skill($sk) and Skill($sk *): the skill is allowed with and without arguments" || red "Skill rules for $sk: $(jq -c .allow "$RULES")"
done
# A control: the matcher rejects what it must reject.
ctl=$(printf 'x\t%s\nx\t%s\nx\t%s\n' "/Users/me/.claude/kijito-inbox-start.sh --persona a" "python3 ~/.claude/kijito-inbox-wait.py --help" \
      "~/.claude/myctx.sh && rm -rf x" | python3 "$T/match.py" "$RULES_JSON" | grep -c '^NO ')
[ "$ctl" = 3 ] && grn "control: an absolute path, python3 without -I, and an && rm are all refused by the matcher" \
  || red "control: the matcher accepted something it must refuse ($ctl of 3 refused)"

echo "D. the installer writes permission rules only with --allow-loop"
H="$T/h"; mkdir -p "$H"
inst() { (cd "$T/proj" && env -u TMUX -u TMUX_PANE HOME="$H" PATH="/usr/bin:/bin:${PATH}" bash "$REPO/providers/claude/install.sh" "$@" 2>&1); }
inst >/dev/null; rc=$?
[ "$rc" = 0 ] && jq -e 'has("permissions") | not' "$H/.claude/settings.json" >/dev/null \
  && grn "a plain install writes no permissions block" || red "plain install: rc=$rc $(jq -c '.permissions' "$H/.claude/settings.json")"
jq '.permissions = {allow: ["Bash(npm test)", "Bash(~/.claude/myctx.sh *)"], deny: ["Bash(rm *)"]}' "$H/.claude/settings.json" > "$H/s" \
  && mv "$H/s" "$H/.claude/settings.json"
inst >/dev/null
jq -e '.permissions.allow == ["Bash(npm test)", "Bash(~/.claude/myctx.sh *)"] and .permissions.deny == ["Bash(rm *)"]' "$H/.claude/settings.json" >/dev/null \
  && grn "a plain re-install leaves the user's own rules exactly as they were" || red "plain re-install changed permissions: $(jq -c .permissions "$H/.claude/settings.json")"
out=$(inst --allow-loop); rc=$?; out_allow=$out
want=$(jq -c '["Bash(npm test)", "Bash(~/.claude/myctx.sh *)"] + (.allow - ["Bash(~/.claude/myctx.sh *)"])' "$RULES")
got=$(jq -c '.permissions.allow' "$H/.claude/settings.json")
[ "$rc" = 0 ] && [ "$got" = "$want" ] && grn "--allow-loop appends exactly the list after the user's rules (order kept, nothing doubled)" \
  || red "--allow-loop: rc=$rc got=$got want=$want"
jq -e '.permissions.deny == ["Bash(rm *)"]' "$H/.claude/settings.json" >/dev/null && grn "--allow-loop leaves deny rules alone" || red "deny rules changed"
grep -q 'added the self-clear loop' <<<"$out" && grep -qF 'Bash(pgrep -f *)' <<<"$out" && ! grep -qF '      Bash(~/.claude/myctx.sh *)' <<<"$out" \
  && grn "it prints the rules it added (and not one that was already there)" || red "--allow-loop output: $out"
out=$(inst --allow-loop)
[ "$(jq -c '.permissions.allow' "$H/.claude/settings.json")" = "$want" ] && grep -q 'already in permissions.allow' <<<"$out" \
  && grn "a second --allow-loop adds nothing and says so" || red "second --allow-loop: $(jq -c .permissions.allow "$H/.claude/settings.json") $out"
# GNU stat first, and judge the RESULT: GNU's `stat -f` means "filesystem" and succeeds (installer comment).
mode=$(stat -c '%a' "$H/.claude/settings.json" 2>/dev/null); case "$mode" in ''|*[!0-7]*) mode=$(stat -f '%Lp' "$H/.claude/settings.json" 2>/dev/null) ;; esac
[ "$mode" = 600 ] && grn "settings.json stays mode 0600" || red "settings.json mode changed: '$mode'"
grep -q 'apply to EVERY Claude Code session on this machine, not only to armed panes' <<<"$out" \
  && grep -q 'also allows retire, merge' <<<"$out" && grep -q 'and rename without a prompt' <<<"$out" \
  && [ "$(grep -c 'EVERY Claude Code session' <<<"$out")" = 1 ] \
  && grn "--allow-loop says once: the rules apply to every session, and kijito_persona also allows retire, merge and rename" \
  || red "--allow-loop output lacks the every-session / kijito_persona note: $out"
out=$(inst)
# The installer's own lines wrap, so read them as one text. Auto mode is offered only with its fallback (the
# fourth cold eval, stall 5: "or run the pane in auto mode: …" offered it as an equal way out, with no caveat).
flat=$(tr '\n' ' ' <<<"$out" | tr -s ' ')
if grep -q -- '--allow-loop' <<<"$out" \
   && grep -qF 'Auto mode (~/.claude/claude-armed.sh --permission-mode auto) is not enough on its own' <<<"$flat" \
   && grep -qF 'if its classifier blocks an action 3 times in a row or 20 times in total, auto mode pauses and Claude Code resumes prompting' <<<"$flat" \
   && ! grep -qF 'or run the pane in auto mode:' <<<"$out"; then
  grn "a plain install says the loop needs its commands allowed (--allow-loop), and auto mode only with its fallback to prompts"
else red "plain install output (--allow-loop, auto mode's fallback): $out"; fi
# denyInsteadOfPrompting is recommended PER LAUNCH (the fifth cold eval, stall 2): under permissions in
# ~/.claude/settings.json it reaches every Claude Code session on the machine, and the installer and README used
# to put it there with no word about that. Claude Code also takes it from --settings, and claude-armed.sh passes
# its arguments on.
PERLAUNCH="~/.claude/claude-armed.sh --settings '{\"permissions\":{\"denyInsteadOfPrompting\":true}}'"
for o in plain allow; do
  if [ "$o" = plain ]; then f=$flat; else f=$(tr '\n' ' ' <<<"$out_allow" | tr -s ' '); fi
  grep -qF 'For a pane meant to run for days, use the allow list together with --permission-mode dontAsk, or with "denyInsteadOfPrompting": true (Claude Code 2.1.319 or later) passed for that launch only:' <<<"$f" \
    && grep -qF "$PERLAUNCH" <<<"$f" \
    && grep -qF 'anything not allowed is then refused instead of waited on' <<<"$f" \
    && grep -qF 'Under permissions in ~/.claude/settings.json it would apply to every Claude Code session you run on this machine' <<<"$f" \
    && ! grep -qF '"denyInsteadOfPrompting": true under permissions in ~/.claude/settings.json (' <<<"$f" \
    && grn "$o install: for a days-long pane, dontAsk or denyInsteadOfPrompting per launch (--settings); user settings would reach every session" \
    || red "$o install: no per-launch denyInsteadOfPrompting recommendation: $f"
done
python3 - "$REPO/README.md" "$PERLAUNCH" <<'PY' && grn "README: denyInsteadOfPrompting per launch with --settings, and what the user-settings form does to every session" \
  || red "README: the per-launch denyInsteadOfPrompting paragraph is missing or incomplete"
import sys
s = " ".join(open(sys.argv[1]).read().split("## Unattended panes: permissions", 1)[1].split("\n## ", 1)[0].split())
need = ["`\"denyInsteadOfPrompting\": true` passed for that launch only", sys.argv[2], "Claude Code 2.1.319 or later",
        "from user or managed settings or from `--settings`",
        "Under `permissions` in `~/.claude/settings.json` it would apply to every Claude Code session you run on this machine",
        "a call that would have prompted is denied instead"]
miss = [n for n in need if n not in s]
bad = "(Claude Code 2.1.319 or later, in your user settings)" in s
if miss or bad:
    print("missing:", miss, "old wording:", bad, file=sys.stderr); sys.exit(1)
PY
# ...and the command as a person types it reaches claude with the JSON intact, after claude-armed.sh inserts its
# --session-id: the shell's quoting, then the launcher's argument handling, then a stand-in claude's argv.
mkdir -p "$T/argv-bin"
printf '#!/usr/bin/env bash\nfor a in "$@"; do printf "%%s\\0" "$a"; done > "%s/out/claude-argv"\n' "$T" > "$T/argv-bin/claude"; chmod +x "$T/argv-bin/claude"
cmd=${PERLAUNCH/\~\/.claude\/claude-armed.sh/bash \"\$ARMED\"}
rm -f "$T/out/claude-argv"
(cd "$T/proj" && env -u TMUX -u TMUX_PANE -u WTMUX_PANE -u KIJITO_REMOTE_CONTROL ARMED="$SD/claude-armed.sh" HOME="$T/h" \
   PATH="$T/argv-bin:/usr/bin:/bin:${PATH}" KIJITO_LC_DIR="$T/lc-argv" KIJITO_ARMED_OUTSIDE_TMUX=1 KIJITO_HEARTBEAT=0 \
   bash -c "$cmd" >/dev/null 2>&1)
python3 - "$T/out/claude-argv" <<'PY' && grn "the per-launch command reaches claude as --settings and one intact JSON argument (after --session-id)" \
  || red "the per-launch command's argv: $(tr '\0' ' ' < "$T/out/claude-argv" 2>/dev/null)"
import json, sys
a = open(sys.argv[1], "rb").read().decode().split("\0")[:-1]
i = a.index("--settings")
ok = a[0] == "--session-id" and json.loads(a[i + 1]) == {"permissions": {"denyInsteadOfPrompting": True}}
sys.exit(0 if ok else 1)
PY
# The list is the LOOP's, not the work's (the fourth cold eval, stall 1): with only these rules a default-mode pane
# stops on the first edit or test run of its task, and under dontAsk or denyInsteadOfPrompting every one of them is
# refused. The installer (with and without --allow-loop) and the README say so, and name the ways out.
for o in plain allow; do
  if [ "$o" = plain ]; then f=$flat; else f=$(tr '\n' ' ' <<<"$out_allow" | tr -s ' '); fi
  grep -qF "Those rules let the loop run, not the work: the work you give the pane needs its own rules (its edits, its test and build commands), or --permission-mode acceptEdits (or auto mode) together with \"denyInsteadOfPrompting\": true. With only the loop's rules, under dontAsk every edit its work needs is refused; with denyInsteadOfPrompting only a call that would otherwise prompt is refused: every edit in Manual mode, none inside the working directory under acceptEdits, and in auto mode what the classifier does not approve." <<<"$f" \
    && grn "$o install: the loop's rules are not the work's (its own rules, or acceptEdits/auto with denyInsteadOfPrompting)" \
    || red "$o install: no 'the loop, not the work' paragraph: $f"
done
python3 - "$REPO/README.md" <<'PY' && grn "README: the list lets the loop run, not the work (rules for the work, or acceptEdits/auto with denyInsteadOfPrompting; refused under dontAsk)" \
  || red "README: the 'loop, not the work' paragraph is missing or incomplete"
import sys
s = " ".join(open(sys.argv[1]).read().split("## Unattended panes: permissions", 1)[1].split("\n## ", 1)[0].split())
p = s.split("**The list lets the loop run, not the work.**", 1)
ok = len(p) == 2
t = p[1].split("```", 1)[0] if ok else ""
need = ["`--allow-loop`", "`Edit`", "`Bash(npm test)`", "`--permission-mode acceptEdits`", "auto mode",
        '`"denyInsteadOfPrompting": true`', "under `dontAsk` every call that would prompt is refused, so it refuses every edit",
        "with `denyInsteadOfPrompting` only a call that would otherwise prompt is refused, so in Manual mode it refuses every edit too",
        "under `acceptEdits` the edits inside the working directory go ahead",
        "in auto mode what the classifier approves goes ahead and the rest is refused", "its test and build commands still need rules"]
miss = [n for n in need if n not in t]
if miss: print("missing:", miss)
sys.exit(0 if ok and not miss else 1)
PY

H2="$T/h2"; mkdir -p "$H2/.claude"; printf '{"permissions": {"allow": "Bash(npm test)"}}\n' > "$H2/.claude/settings.json"
before=$(cat "$H2/.claude/settings.json")
out=$( (cd "$T/proj" && env -u TMUX -u TMUX_PANE HOME="$H2" PATH="/usr/bin:/bin:${PATH}" bash "$REPO/providers/claude/install.sh" --allow-loop 2>&1) ); rc=$?
[ "$rc" = 2 ] && grep -q 'is not a list' <<<"$out" && [ "$(cat "$H2/.claude/settings.json")" = "$before" ] \
  && grn "--allow-loop over a permissions.allow that is not a list: refused (2), settings.json unchanged" || red "non-list allow: rc=$rc $out"

echo "E. the MCP rules name each Kijito tool the loop names, and nothing else"
cat > "$T/mcp.py" <<'PY'
import json, re, sys
rules_path, readme_path, out_dir, cl = sys.argv[1:5]
extra = sys.argv[5:]                       # planted text or rules (the controls)
rules = json.load(open(rules_path))["allow"]
for a in extra:
    if a.startswith("RULE:"):
        rules.append(a[5:])
PREFIXES = ("mcp__kijito__", "mcp__plugin_kijito_kijito__", "mcp__claude_ai_Kijito_ai__", "mcp__claude_ai_Kijito__")
NEVER = ("kijito_admin", "kijito_api_key", "kijito_configure", "kijito_unlock", "kijito_theme")
def rd(p): return open(p, encoding="utf-8").read()
src = {
    "snippet": rd(cl + "/CLAUDE.md.snippet"),
    "kijito-start": rd(cl + "/skills/kijito-start/SKILL.md"),
    "kijito-qa-memory": rd(cl + "/skills/kijito-qa-memory/SKILL.md"),
    "kijito-recall": rd(cl + "/skills/kijito-recall/SKILL.md"),
    "hook(no stream)": rd(out_dir + "/hook-nostream.txt"),
    "hook(stream, no producer)": rd(out_dir + "/hook-stream.txt"),
    "hook(stream, producer up)": rd(out_dir + "/hook-stream-up.txt"),
    "hook(no stream, monitor)": rd(out_dir + "/hook-nostream-monitor.txt"),
    "waiter(no stream)": rd(out_dir + "/waiter-nostream.txt"),
    "heartbeat nudge": "\n".join(re.findall(r'prompt="([^"]*)"', rd(cl + "/scripts/heartbeat-watchdog.sh"))),
}
for i, a in enumerate(extra):
    if a.startswith("TEXT:"):
        src["planted %d" % i] = a[5:]
# A tool name: kijito_<word>[_<word>...], not part of a file name (.kijito_persona), a path or a longer
# identifier (mcp__plugin_kijito_kijito__).
TOOL = re.compile(r"(?<![A-Za-z0-9_./-])kijito_[a-z]+(?:_[a-z]+)*(?![A-Za-z0-9_-])")
named = {}
for where, text in src.items():
    for m in TOOL.finditer(text):
        named.setdefault(m.group(0), set()).add(where)
ok = True
def say(good, msg):
    global ok
    ok = ok and good
    print(("ok    " if good else "FAIL  ") + msg)
must = ("kijito_startup", "kijito_persona", "kijito_hive_inbox", "kijito_remember", "kijito_update", "kijito_correct")
say(len(named) >= 10 and all(t in named for t in must),
    "the scan found %d tool names in the loop's text (it is not blind): %s" % (len(named), " ".join(sorted(named))))
for t in sorted(named):
    if t in NEVER:
        continue
    missing = [p + t for p in PREFIXES if p + t not in rules]
    say(not missing, "%s (named by %s) is allowed under all %d connections%s"
        % (t, ", ".join(sorted(named[t])), len(PREFIXES), "" if not missing else ": MISSING " + " ".join(missing)))
mcp = [r for r in rules if r.startswith("mcp__")]
for r in mcp:
    pre = next((p for p in PREFIXES if r.startswith(p)), None)
    tool = r[len(pre):] if pre else None
    if pre is None or "*" in r or tool not in named or tool in NEVER:
        say(False, "rule %s is not one tool the loop names under one of the %d connections" % (r, len(PREFIXES)))
n_tools = len([t for t in named if t not in NEVER])
say(len(mcp) == len(PREFIXES) * n_tools, "%d MCP rules = %d tools x %d connections, no wildcard" % (len(mcp), n_tools, len(PREFIXES)))
# Claude Code's MCP rule forms: mcp__<server> (the whole server), mcp__<server>__*, mcp__<server>__<prefix>*,
# and one exact tool.
def reaches(rule, tool_full):
    if rule == tool_full:
        return True
    if rule.endswith("*"):
        return tool_full.startswith(rule[:-1])
    return tool_full.startswith(rule + "__")
for t in NEVER:
    hit = sorted(set(r for r in rules for p in PREFIXES if reaches(r, p + t)))
    say(not hit, "no rule reaches %s under any of the %d connections%s" % (t, len(PREFIXES), "" if not hit else ": " + " ".join(hit)))
sec = rd(readme_path).split("## Unattended panes: permissions", 1)[1].split("\n## ", 1)[0]
say(all("`%s`" % p in sec for p in PREFIXES), ("the README names the %d connections by prefix: " % len(PREFIXES)) + ", ".join(PREFIXES))
left = sec.split("Left out on purpose", 1)[1].split("\n\n", 1)[0] if "Left out on purpose" in sec else ""
miss = [t for t in NEVER if "`%s`" % t not in left]
say(not miss, "the README's 'Left out on purpose' names the five tools no rule allows%s"
    % ("" if not miss else ": missing " + " ".join(miss)))
flat = " ".join(sec.split())
m = re.search(r"The MCP rules name, one by one, the (\d+) Kijito tools[^)]*\)", flat)
listed = set(re.findall(r"`(kijito_[a-z_]+)`", m.group(0))) if m else set()
want = set(t for t in named if t not in NEVER)
say(m is not None and int(m.group(1)) == len(want) and listed == want,
    "the README lists exactly the %d tools the rules name%s" % (len(want), "" if m and listed == want else
    ": README has %s, the loop names %s" % (sorted(listed), sorted(want))))
say("apply to every Claude Code session on this machine, not only to armed panes" in flat
    and re.search(r"`kijito_persona`.*also allows `retire`, `merge` and `rename`", flat) is not None,
    "the README says the rules apply to every session, and that kijito_persona also allows retire, merge and rename")
sys.exit(0 if ok else 1)
PY
CL="$REPO/providers/claude"
python3 "$T/mcp.py" "$RULES" "$REPO/README.md" "$T/out" "$CL" > "$T/out/e.txt"; rc=$?
while IFS= read -r l; do echo "  $l"; done < "$T/out/e.txt"
pass=$((pass + $(grep -c '^ok ' "$T/out/e.txt"))); fail=$((fail + $(grep -c '^FAIL ' "$T/out/e.txt")))
[ "$rc" = 0 ] || [ "$(grep -c '^FAIL ' "$T/out/e.txt")" -gt 0 ] || red "the MCP check exited $rc with no FAIL line"
for t in kijito_dream kijito_remember_batch kijito_get_batch kijito_guide; do
  miss=""
  for p in mcp__kijito__ mcp__plugin_kijito_kijito__ mcp__claude_ai_Kijito_ai__ mcp__claude_ai_Kijito__; do
    jq -e --arg r "$p$t" '.allow | index($r) != null' "$RULES" >/dev/null || miss="$miss $p$t"
  done
  [ -z "$miss" ] && grn "$t is allowed under all four connections" || red "$t is not allowed:$miss"
done
python3 - "$REPO/README.md" <<'PY' && grn "the README says kijito_dream is there because the server's own instructions end the wrap-up with it" \
  || red "the README does not say why kijito_dream is allowed"
import sys
s = " ".join(open(sys.argv[1]).read().split("## Unattended panes: permissions", 1)[1].split("\n## ", 1)[0].split())
sys.exit(0 if "`kijito_dream` is there because the Kijito server's own instructions" in s and "`memory.dream`" in s else 1)
PY
# kijito_guide (the fifth cold eval's UNVERIFIED item, verified by river): the Kijito server's MCP instructions
# point an agent to kijito_guide(topic=...) and kijito-recall names it, so an armed pane may call it. Read-only.
python3 - "$REPO/README.md" <<'PY' && grn "the README says why kijito_guide is allowed (the server's own instructions; kijito-recall; read-only)" \
  || red "the README does not say why kijito_guide is allowed"
import sys
s = " ".join(open(sys.argv[1]).read().split("## Unattended panes: permissions", 1)[1].split("\n## ", 1)[0].split())
sys.exit(0 if "`kijito_guide` is there for the same reason as `kijito_dream`: the Kijito server's own instructions point an agent to it" in s
         and "It only reads the guide." in s else 1)
PY
# Controls: the check must fail for a new mention with no rule, for a wildcard, and for a prefix rule.
out=$(python3 "$T/mcp.py" "$RULES" "$REPO/README.md" "$T/out" "$CL" 'TEXT:then run `kijito_goals(persona="<P>")`'); rc=$?
[ "$rc" = 1 ] && grep -q '^FAIL  kijito_goals (named by planted' <<<"$out" \
  && grn "control: a new tool mention with no rule fails (kijito_goals planted in the loop's text)" || red "control (planted mention) passed: $out"
out=$(python3 "$T/mcp.py" "$RULES" "$REPO/README.md" "$T/out" "$CL" 'RULE:mcp__kijito__*'); rc=$?
[ "$rc" = 1 ] && grep -q '^FAIL  no rule reaches kijito_admin' <<<"$out" \
  && grn "control: a wildcard rule (mcp__kijito__*) fails: it reaches kijito_admin and the rest" || red "control (wildcard) passed: $out"
out=$(python3 "$T/mcp.py" "$RULES" "$REPO/README.md" "$T/out" "$CL" 'RULE:mcp__kijito__kijito_hive_*'); rc=$?
[ "$rc" = 1 ] && grep -qF 'FAIL  rule mcp__kijito__kijito_hive_* is not one tool' <<<"$out" \
  && grn "control: a prefix rule (mcp__kijito__kijito_hive_*) fails" || red "control (prefix) passed: $out"

echo "F. kijito-inbox-start.sh is the person's step: nothing tells the agent to run it"
cat > "$T/person.py" <<'PY'
import re, sys
# person.py <label>=<file> ...   (each file one agent-facing text); prints ok/FAIL lines, exit 1 on any FAIL.
# A RUNNABLE mention: ~/.claude/kijito-inbox-start.sh, or a quoted absolute path to it (a repo copy).
MENTION = re.compile(r"(?:~/\.claude/|'/[^'\s]*/)kijito-inbox-start\.sh'?")
PERSON = re.compile(r"\b(?:the|a) person\b", re.I)
NOT_AGENT = re.compile(r"\b(?:never|not) (?:you|yours|for you|an agent|an agent's|the agent|for an agent)\b"
                       r"|\bnever (?:set|run) it(?: up)? yourself\b", re.I)
# An order in front of the command: "Start it: <cmd>", "Start one: <cmd>", "Run: <cmd>", "restarted: <cmd>",
# "start one and prove it end to end with <cmd>", "To start the inbox ...: <cmd>" (the 0.2.27 wordings).
ORDER = re.compile(r"(?:\b(?:start it|start one|run|restart the producer|restarted|should be running)\s*:"
                   r"|start one and prove it end to end with|to start the inbox[^.]*:)\s*[`'\"]?\s*$", re.I)
def sentence(text, a, b):
    """The sentence around text[a:b]: back to the last sentence end, blank line or list item, forward to the next."""
    pre = text[max(0, a - 600):a]
    cut = max([m.end() for m in re.finditer(r"[.?](?:\s|$)|\n\s*\n|\n\s*[-*] ", pre)] or [0])
    post = text[b:b + 600]
    m = re.search(r"[.?](?:\s|$)|\n\s*\n", post)
    return pre[cut:] + text[a:b] + (post[:m.end()] if m else post)
bad = 0
for arg in sys.argv[1:]:
    label, path = arg.split("=", 1)
    text = open(path, encoding="utf-8").read()
    n = 0
    for m in MENTION.finditer(text):
        n += 1
        sent = " ".join(sentence(text, m.start(), m.end()).split())
        lead = text[max(0, m.start() - 80):m.start()].replace("\n", " ")
        ok = bool(PERSON.search(sent)) and bool(NOT_AGENT.search(sent)) and not ORDER.search(lead)
        bad += 0 if ok else 1
        shown = sent if not ok else sent[:150] + ("…" if len(sent) > 150 else "")
        print(("ok    " if ok else "FAIL  ") + "[%s] the person's step, never the agent's: %s" % (label, shown))
    print("COUNT %s %d" % (label, n))
sys.exit(1 if bad else 0)
PY
cat > "$T/arm.py" <<'PY'
import re, sys
# arm.py <kind>=<file> ...  kind = snippet | autosend | heartbeat | kijito-start. "Arm the inbox" only for an inbox
# that is set up, and, for one that is not, the person's step, the note and the peek.
NEED = {"snippet": ["inbox not set up", "the loop works without an inbox", "mark_read=false"],
        "autosend": ["inbox not set up", "never set it up yourself"],
        "heartbeat": ["never yours", "do not set it up", "mark_read=false"],
        "kijito-start": ["inbox not set up", "The loop works without an inbox", "you never set it up yourself",
                         'kijito_hive_inbox(persona="<P>", unread_only=true, mark_read=false)']}
bad = 0
for arg in sys.argv[1:]:
    kind, path = arg.split("=", 1)
    t = " ".join(open(path, encoding="utf-8").read().split())
    if kind == "heartbeat":
        t = t.split("YOUR INBOX IS DEAF")[0]          # the deaf-inbox nudge is about a stream that exists
    arms = [m.start() for m in re.finditer(r"\barm (?:your|the) inbox\b|\bconsumer is armed\b", t, re.I)]
    uncond = [t[max(0, a - 40):a + 60] for a in arms
              if not re.search(r"if (?:it is|it's|one is) set up|inbox is set up", t[max(0, a - 60):a + 60], re.I)]
    ok = bool(arms) and not uncond
    print(("ok    " if ok else "FAIL  ") + "[%s] says to arm the inbox only if it is set up%s"
          % (kind, "" if ok else ": %r" % (uncond or "no arm sentence found")))
    bad += 0 if ok else 1
    miss = [w for w in NEED[kind] if w not in t]
    print(("ok    " if not miss else "FAIL  ") + "[%s] with no inbox: %s%s"
          % (kind, "; ".join(NEED[kind]), "" if not miss else " (missing: %s)" % miss))
    bad += 1 if miss else 0
sys.exit(1 if bad else 0)
PY
# The agent-facing texts. The autosend prompt and the heartbeat's nudges are the prompt="…" strings in the scripts.
python3 - "$REPO" "$T/out" <<'PY'
import os, re, sys
repo, out = sys.argv[1:3]
cl = os.path.join(repo, "providers", "claude")
def rd(p): return open(p, encoding="utf-8").read()
open(os.path.join(out, "autosend-prompts.txt"), "w").write(
    "\n".join(re.findall(r'prompt="([^"$]*)"', rd(os.path.join(cl, "scripts", "session-autosend.sh")))))
open(os.path.join(out, "heartbeat-prompts.txt"), "w").write(
    "\n".join(re.findall(r'prompt="([^"]*)"', rd(os.path.join(cl, "scripts", "heartbeat-watchdog.sh")))))
PY
(cd "$T/proj" && env -u CLAUDE_PROJECT_DIR HOME="$T/inst" PATH="$T/shims:/usr/bin:/bin:${PATH}" \
   bash -c '. "$1"; kijito_restart_hint manual alice' _ "$T/inst/.claude/kijito-persona-lib.sh") > "$T/out/lib-manual.txt" 2>&1
CL="$REPO/providers/claude"
python3 "$T/person.py" "hook(no stream)=$T/out/hook-nostream.txt" "hook(no stream, monitor)=$T/out/hook-nostream-monitor.txt" \
  "hook(stream, no producer)=$T/out/hook-stream.txt" "waiter(no stream)=$T/out/waiter-nostream.txt" \
  "lib(kijito_restart_hint manual)=$T/out/lib-manual.txt" "kijito-start=$CL/skills/kijito-start/SKILL.md" \
  "kijito-qa-memory=$CL/skills/kijito-qa-memory/SKILL.md" "snippet=$CL/CLAUDE.md.snippet" \
  "autosend prompt=$T/out/autosend-prompts.txt" "heartbeat nudges=$T/out/heartbeat-prompts.txt" > "$T/out/f.txt"
while IFS= read -r l; do case "$l" in COUNT*) ;; *) echo "  $l" ;; esac; done < "$T/out/f.txt"
pass=$((pass + $(grep -c '^ok ' "$T/out/f.txt"))); fail=$((fail + $(grep -c '^FAIL ' "$T/out/f.txt")))
# The scan is not blind: the texts that must name the command (for the person) do.
for src in "hook(no stream)" "hook(no stream, monitor)" "hook(stream, no producer)" "waiter(no stream)" \
           "lib(kijito_restart_hint manual)" "kijito-start" "snippet"; do
  n=$(grep -F "COUNT $src " "$T/out/f.txt" | awk '{print $NF}')
  [ "${n:-0}" -ge 1 ] && grn "[$src] names the command, for the person ($n mention(s))" || red "[$src] does not name kijito-inbox-start.sh at all"
done
# With no stream the hook arms nothing (a waiter or a Monitor there waits on a file nothing writes), says the loop
# works without an inbox, has the agent note it and peek at its own mail, and carry on.
for f in hook-nostream hook-nostream-monitor; do
  o=$(cat "$T/out/$f.txt")
  if ! grep -q 'Bash(command=' <<<"$o" && ! grep -q 'Monitor(command=' <<<"$o" && grep -q 'the loop works without one' <<<"$o" \
     && grep -q '"inbox not set up"' <<<"$o" && grep -qF 'kijito_hive_inbox(persona="alice", unread_only=true, mark_read=false)' <<<"$o" \
     && grep -q 'carry on with the work' <<<"$o"; then
    grn "[$f] no stream: arm nothing, note \"inbox not set up\", peek with mark_read=false, carry on"
  else red "[$f] no stream: $(sed -n '/INBOX WAKE/,$p' <<<"$o")"; fi
done
# A stream file with NO producer writing it and no supervisor (the person ran kijito-inbox-start.sh, then logged out
# or rebooted: the fourth cold eval, stall 4). The hook used to print the arm block for it, so the agent waited on
# a file nothing writes and told nobody. Now: what the no-stream case says, with "inbox not running".
o=$(cat "$T/out/hook-stream.txt")
if ! grep -q 'Bash(command=' <<<"$o" && ! grep -q 'Monitor(command=' <<<"$o" && ! grep -q 'arm exactly one' <<<"$o" \
   && grep -q 'INBOX WAKE — the inbox is not running here; the loop works without it' <<<"$o" \
   && grep -q '^2) The inbox is not running here for this persona' <<<"$o" \
   && grep -q '"inbox not running"' <<<"$o" && grep -qF 'kijito_hive_inbox(persona="alice", unread_only=true, mark_read=false)' <<<"$o" \
   && grep -q 'carry on with the work' <<<"$o" && grep -q "producer: NOT running for 'alice'" <<<"$o" \
   && [ "$(grep -c 'kijito-inbox-start.sh' <<<"$o")" = 1 ]; then
  grn "[hook(stream, no producer)] a stream nobody writes, no supervisor: arm nothing, \"inbox not running\", the person's step once, peek, carry on"
else red "[hook(stream, no producer)] dead stream: $(sed -n '/^2)/p;/INBOX WAKE/,$p' <<<"$o")"; fi
f=$(tr '\n' ' ' < "$REPO/providers/claude/skills/kijito-start/SKILL.md")
grep -qF 'arm nothing on it and see "Producer down"' <<<"$f" && grep -qF '`inbox not running` when a stream exists but nothing writes it' <<<"$f" \
  && grn "[kijito-start] a stream nothing writes: arm nothing on it, and \`inbox not running\` in the report" \
  || red "[kijito-start] says nothing about a stream nothing writes"
grep -q '^\[INBOX WAKE — how mail reaches this session\]' "$T/out/hook-stream-up.txt" \
  && grn "[hook(stream, producer up)] a stream its producer writes: the arming block, as before" \
  || red "[hook(stream, producer up)] $(grep 'INBOX WAKE' "$T/out/hook-stream-up.txt")"
grep -q 'producer: DOWN — no events will arrive until one is started.' "$T/out/hook-nostream-monitor.txt" \
  && ! grep -qiE 'systemctl|launchctl' "$T/out/hook-nostream-monitor.txt" \
  && grn "[hook(no stream, monitor)] the monitor is installed and nothing supervises it: DOWN, no supervisor command" \
  || red "[hook(no stream, monitor)] producer line: $(grep 'producer:' "$T/out/hook-nostream-monitor.txt")"
grep -q 'do not re-arm this waiter' "$T/out/waiter-nostream.txt" \
  && grep -qF 'kijito_hive_inbox(persona="alice", unread_only=true, mark_read=false)' "$T/out/waiter-nostream.txt" \
  && grn "[waiter(no stream)] no supervisor: do not re-arm, peek with mark_read=false" || red "[waiter(no stream)] $(cat "$T/out/waiter-nostream.txt")"
python3 "$T/arm.py" "snippet=$CL/CLAUDE.md.snippet" "autosend=$T/out/autosend-prompts.txt" \
  "heartbeat=$T/out/heartbeat-prompts.txt" "kijito-start=$CL/skills/kijito-start/SKILL.md" > "$T/out/f3.txt"
while IFS= read -r l; do echo "  $l"; done < "$T/out/f3.txt"
pass=$((pass + $(grep -c '^ok ' "$T/out/f3.txt"))); fail=$((fail + $(grep -c '^FAIL ' "$T/out/f3.txt")))
# Controls: the 0.2.27 wording of each fails its check, and the person's step passes.
cat > "$T/out/ctl-old-hook.txt" <<'EOF'
inbox stream for it exists here yet. To start the inbox and prove it with a real message (it names
anything missing): ~/.claude/kijito-inbox-start.sh --persona 'alice'
EOF
printf '%s\n' "kijito-inbox-wait: NO STREAM (x) - the inbox producer is not running for 'alice', so nothing could ever wake you. Start it: ~/.claude/kijito-inbox-start.sh --persona alice  (starts a producer by hand; it stops at logout/reboot - see the monitor README for supervision) - then arm this waiter again." > "$T/out/ctl-old-waiter.txt"
printf '%s\n' '**If none is installed**, start one and prove it end to end with `~/.claude/kijito-inbox-start.sh --persona <P>` (it names exactly what is missing).' > "$T/out/ctl-old-skill.txt"
printf '%s\n' "inbox-monitor producer: DOWN — no events will arrive until restarted: ~/.claude/kijito-inbox-start.sh --persona alice  (starts a producer by hand)" > "$T/out/ctl-old-down.txt"
printf '%s\n' "Starting it is the person's step, never an agent's: the person runs ~/.claude/kijito-inbox-start.sh --persona alice in their own terminal." > "$T/out/ctl-person.txt"
for c in old-hook old-waiter old-skill old-down; do
  python3 "$T/person.py" "$c=$T/out/ctl-$c.txt" >/dev/null && red "control: the 0.2.27 wording ($c) passes the check" \
    || grn "control: the 0.2.27 wording ($c) fails the check"
done
python3 "$T/person.py" "person=$T/out/ctl-person.txt" >/dev/null && grn "control: the person's step passes the check" \
  || red "control: the person's step fails the check: $(python3 "$T/person.py" "person=$T/out/ctl-person.txt")"
printf '%s\n' 'catch up on memory/notes and arm your inbox. If you were auto-started' > "$T/out/ctl-old-snippet.txt"
printf '%s\n' 'Backup heartbeat: this pane has been idle. Make sure your wake-capable inbox consumer is armed (a usage-limit outage ends it silently).' > "$T/out/ctl-old-nudge.txt"
for c in snippet:old-snippet heartbeat:old-nudge; do
  python3 "$T/arm.py" "${c%%:*}=$T/out/ctl-${c#*:}.txt" >/dev/null && red "control: the 0.2.27 wording (${c#*:}) passes the arm check" \
    || grn "control: the 0.2.27 wording (${c#*:}) fails the arm check"
done

echo "G. a supervised producer that is down: restarting it is the person's call"
# A systemd user unit is installed for the persona (a systemctl that lists one), and no producer runs.
mkdir -p "$T/shims-sd"; cp "$T/shims/"* "$T/shims-sd/"
cat > "$T/shims-sd/systemctl" <<'SHIM'
#!/usr/bin/env bash
case "$*" in *list-unit-files*kijito-inbox-monitor*) echo "kijito-inbox-monitor@.service indirect enabled"; exit 0 ;; esac
exit 1
SHIM
chmod +x "$T/shims-sd/systemctl"
mkdir -p "$T/inst/.local/state/kijito-inbox-monitor"
printf '{"event": "armed", "persona": "alice"}\n' > "$T/inst/.local/state/kijito-inbox-monitor/events.alice.ndjson"
hook "$T/inst" KIJITOMON_BIN="$T/bin/kijito-inbox-monitor" PATH="$T/shims-sd:/usr/bin:/bin:${PATH}" > "$T/out/hook-sup-stream.txt"
rm -f "$T/inst/.local/state/kijito-inbox-monitor/events.alice.ndjson"
hook "$T/inst" KIJITOMON_BIN="$T/bin/kijito-inbox-monitor" PATH="$T/shims-sd:/usr/bin:/bin:${PATH}" > "$T/out/hook-sup-nostream.txt"
(cd "$T/proj" && env -u CLAUDE_PROJECT_DIR -u KIJITOMON_BIN HOME="$T/inst" PATH="$T/shims-sd:/usr/bin:/bin:${PATH}" \
   python3 -I "$T/inst/.claude/kijito-inbox-wait.py" --persona alice --events "$T/inst/no-such-stream.ndjson" > "$T/out/waiter-sup.txt" 2>&1); rc=$?
[ "$rc" = 2 ] && grn "waiter, supervised producer down, no stream: exit 2" || red "waiter (supervised): rc=$rc $(cat "$T/out/waiter-sup.txt")"
for sup in systemd launchd task; do
  (env -u CLAUDE_PROJECT_DIR HOME="$T/inst" bash -c '. "$1"; kijito_supervised_down_step "$2" alice' _ "$T/inst/.claude/kijito-persona-lib.sh" "$sup") \
    > "$T/out/lib-sup-$sup.txt" 2>&1
done
cat > "$T/sup.py" <<'PY'
import re, sys
# sup.py <label>=<file> ...: every mention of a supervisor's restart command must sit in text that makes it the
# PERSON's call and names the unattended report, with no order in front of it. Prints ok/FAIL lines and a COUNT.
MENTION = re.compile(r"systemctl --user (?:restart|enable --now) kijito-inbox-monitor@|launchctl kickstart -k |schtasks /Run ")
ORDER = re.compile(r"(?:restart THAT\W*|\b(?:start it|start one|run|restart the producer|restarted|until restarted)\s*:\s*[`'\"(]?\s*)$", re.I)
bad = 0
for arg in sys.argv[1:]:
    label, path = arg.split("=", 1)
    text = open(path, encoding="utf-8").read()
    n = 0
    for m in MENTION.finditer(text):
        n += 1
        win = " ".join(text[max(0, m.start() - 700):m.end() + 700].split())
        lead = " ".join(text[max(0, m.start() - 60):m.start()].split())
        ok = ("person's call" in win and "inbox producer down" in win and "mark_read=false" in win
              and not ORDER.search(lead))
        bad += 0 if ok else 1
        print(("ok    " if ok else "FAIL  ") + "[%s] the person's call, \"inbox producer down\" unattended: …%s" % (label, " ".join(text[max(0, m.start() - 90):m.end() + 40].split())))
    print("COUNT %s %d" % (label, n))
sys.exit(1 if bad else 0)
PY
python3 "$T/sup.py" "hook(supervised, stream, down)=$T/out/hook-sup-stream.txt" "hook(supervised, no stream)=$T/out/hook-sup-nostream.txt" \
  "waiter(supervised, no stream)=$T/out/waiter-sup.txt" "kijito-start=$CL/skills/kijito-start/SKILL.md" \
  "lib(systemd)=$T/out/lib-sup-systemd.txt" "lib(launchd)=$T/out/lib-sup-launchd.txt" "lib(task)=$T/out/lib-sup-task.txt" > "$T/out/g.txt"
while IFS= read -r l; do case "$l" in COUNT*) ;; *) echo "  $l" ;; esac; done < "$T/out/g.txt"
pass=$((pass + $(grep -c '^ok ' "$T/out/g.txt"))); fail=$((fail + $(grep -c '^FAIL ' "$T/out/g.txt")))
for src in "hook(supervised, stream, down)" "hook(supervised, no stream)" "waiter(supervised, no stream)" "kijito-start" "lib(systemd)" "lib(launchd)" "lib(task)"; do
  n=$(grep -F "COUNT $src " "$T/out/g.txt" | awk '{print $NF}')
  [ "${n:-0}" -ge 1 ] && grn "[$src] names the restart command ($n mention(s); the scan is not blind)" || red "[$src] names no restart command"
done
grep -q "producer: DOWN" "$T/out/hook-sup-stream.txt" && grep -q 'systemctl --user enable --now kijito-inbox-monitor@alice' "$T/out/hook-sup-stream.txt" \
  && grn "hook, supervised: still DOWN, still the supervisor's own command" || red "hook, supervised: $(grep 'producer:' "$T/out/hook-sup-stream.txt")"
grep -q 'do not re-arm this waiter' "$T/out/waiter-sup.txt" && ! grep -q 'Start it:' "$T/out/waiter-sup.txt" \
  && grn "waiter, supervised: no \"Start it:\", and do not re-arm until it runs" || red "waiter, supervised: $(cat "$T/out/waiter-sup.txt")"
# Neither command is allowed by the list, whatever its arguments: the person approves it, or runs it.
ctl=$(printf 'x\t%s\nx\t%s\nx\t%s\n' "systemctl --user restart kijito-inbox-monitor@alice" "systemctl --user enable --now kijito-inbox-monitor@alice" \
      "launchctl kickstart -k gui/501/com.kijito.inbox-monitor" | python3 "$T/match.py" "$RULES_JSON" | grep -c '^NO ')
[ "$ctl" = 3 ] && grn "no rule in the list matches systemctl --user restart/enable or launchctl kickstart (they still prompt)" \
  || red "a rule in the list matches a supervisor restart ($ctl of 3 refused)"
# Controls: the 0.2.28 wordings fail the check.
printf '%s\n' '**If a supervised producer is installed for your persona, restart THAT** (`systemctl --user restart kijito-inbox-monitor@<P>` on systemd).' > "$T/out/ctl-sup-skill.txt"
printf '%s\n' 'inbox-monitor producer: DOWN — no events will arrive until restarted: systemctl --user enable --now kijito-inbox-monitor@alice' > "$T/out/ctl-sup-hook.txt"
printf '%s\n' "kijito-inbox-wait: NO STREAM (x) - the inbox producer is not running for 'alice', so nothing could ever wake you. Start it: launchctl kickstart -k gui/\$(id -u)/com.kijito.inbox-monitor - then arm this waiter again." > "$T/out/ctl-sup-waiter.txt"
for c in sup-skill sup-hook sup-waiter; do
  python3 "$T/sup.py" "$c=$T/out/ctl-$c.txt" >/dev/null && red "control: the 0.2.28 wording ($c) passes the check" \
    || grn "control: the 0.2.28 wording ($c) fails the check"
done

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
