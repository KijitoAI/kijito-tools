#!/usr/bin/env bash
# kijito-tools — the CLAUDE provider's installer. Deploys the toolkit into ~/.claude and merges
# settings.json. Idempotent + non-destructive: backs up settings.json, jq-merges keys (no clobber),
# de-dups the hook. Also the cross-machine installer: clone the repo on any machine and run this.
#
# Normally reached through the repo-root dispatcher (`./install.sh`, which defaults to this
# provider); running it directly works too. Its assets are resolved relative to THIS file.
set -euo pipefail
PROVIDER_ROOT="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.claude"

# ── --persona <name>: write THIS folder's persona marker ─────────────────────────────────────────
# Without it, an agent has to write .kijito_persona itself, its client may refuse the write, and by
# then the installer has already looked for the marker, found none and printed an alarming
# "COULD NOT MEASURE". The human already said yes to running the installer, so the installer writes
# the marker. Validated BEFORE anything is installed, so a bad name or a conflicting marker leaves
# nothing half-done. Other arguments are ignored here, as they always were.
PERSONA_ARG=""; PERSONA_GIVEN=0
# --allow-loop: merge the self-clear loop's own permission rules (loop-permissions.json, next to this
# file) into permissions.allow. ⛔ OPT-IN ONLY: without the flag this installer writes no permission rule.
ALLOW_LOOP=0
# --statusline: use the kijito-tools status line even where settings.json already has one of the user's
# own. Without it a status line that is not ours is kept (README: the installer leaves your settings alone).
STATUSLINE_FORCE=0
# --keep-autocompact: leave Claude Code's automatic compaction on. Without it the installer turns it off
# (DISABLE_AUTO_COMPACT=1 in env, and "idleCompaction": false), but only where settings.json has no value of
# its own for either: a compaction summarises the conversation and drops detail, while Kijito keeps it in
# memory and recycles the session with /kijito-qa-memory and /clear instead (Jason, 2026-12-22).
KEEP_AUTOCOMPACT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --persona)   [ $# -ge 2 ] || { echo "ERROR: --persona needs a name. Nothing was installed." >&2; exit 2; }
                 PERSONA_ARG="$2"; PERSONA_GIVEN=1; shift 2 ;;
    --persona=*) PERSONA_ARG="${1#*=}"; PERSONA_GIVEN=1; shift ;;
    --allow-loop) ALLOW_LOOP=1; shift ;;
    --statusline) STATUSLINE_FORCE=1; shift ;;
    --keep-autocompact) KEEP_AUTOCOMPACT=1; shift ;;
    *)           shift ;;
  esac
done
LOOP_RULES="$PROVIDER_ROOT/loop-permissions.json"
if [ "$ALLOW_LOOP" = 1 ] && ! jq -e '.allow | type == "array" and length > 0' "$LOOP_RULES" >/dev/null 2>&1; then
  echo "ERROR: --allow-loop: $LOOP_RULES is missing or unreadable (is jq installed?). Nothing was installed." >&2; exit 2
fi
MARKER="$PWD/.kijito_persona"
if [ "$PERSONA_GIVEN" = 1 ]; then
  # The marker rule (kijito-persona-lib.sh): the payload is the first line with the ENDS trimmed.
  # So trim the ends here too, and refuse anything that rule would read back differently.
  case "$PERSONA_ARG" in
    *$'\n'*|*$'\r'*) echo "ERROR: --persona must be one line of text. Nothing was installed." >&2; exit 2 ;;
  esac
  if [ "$(printf '%s' "$PERSONA_ARG" | LC_ALL=C tr -d '[:cntrl:]')" != "$PERSONA_ARG" ]; then
    echo "ERROR: --persona must be plain text (it contains a control character). Nothing was installed." >&2; exit 2
  fi
  p="${PERSONA_ARG#"${PERSONA_ARG%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"
  case "$p" in
    '')  echo "ERROR: --persona needs a name (it was blank). Nothing was installed." >&2; exit 2 ;;
    -*)  echo "ERROR: --persona '$p' starts with '-', so it looks like a flag that was taken as the name. Nothing was installed." >&2; exit 2 ;;
  esac
  if [ -f "$MARKER" ]; then
    have=$(head -n1 "$MARKER" 2>/dev/null | tr -d '\r\n')
    have="${have#"${have%%[![:space:]]*}"}"; have="${have%"${have##*[![:space:]]}"}"
    if [ -n "$have" ] && [ "$have" != "$p" ]; then
      echo "ERROR: $MARKER already names the persona '$have', not '$p'." >&2
      echo "       It was left unchanged and nothing was installed. If '$p' is right, delete that file and run again." >&2
      exit 2
    fi
  fi
  PERSONA_ARG="$p"
fi

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required."; exit 1; }
command -v tmux >/dev/null 2>&1 || echo "note: tmux not found — only the OPTIONAL armed-pane autonomy needs it. Memory, the inbox and the context self-check work without it."

mkdir -p "$DEST/skills" "$DEST/.lifecycle"

# 1) scripts → ~/.claude (executable)
# *.py too: kijito-inbox-wait.py is the inbox waiter the SessionStart hook names by this path.
for s in "$PROVIDER_ROOT"/scripts/*.sh "$PROVIDER_ROOT"/scripts/*.py; do
  [ -f "$s" ] || continue
  install -m 0755 "$s" "$DEST/$(basename "$s")"
done
echo "✓ scripts installed → $DEST"

# 2) skills (optional helpers — every skill in skills/ gets deployed)
for d in "$PROVIDER_ROOT"/skills/*/; do
  name="$(basename "$d")"
  [ -f "$d/SKILL.md" ] || continue
  mkdir -p "$DEST/skills/$name"
  install -m 0644 "$d/SKILL.md" "$DEST/skills/$name/SKILL.md"
  echo "✓ skill: $name"
done

# 2b) the CLAUDE.md doctrine snippet — copied alongside so npx/pipx users (who never cloned
# the repo) still have it to paste into ~/.claude/CLAUDE.md.
if [ -f "$PROVIDER_ROOT/CLAUDE.md.snippet" ]; then
  install -m 0644 "$PROVIDER_ROOT/CLAUDE.md.snippet" "$DEST/kijito-tools.CLAUDE.md.snippet"
  echo "✓ doctrine snippet → $DEST/kijito-tools.CLAUDE.md.snippet"
fi

# 3) settings.json — merge statusLine / totalTokensReminder / env / SessionStart + PostToolUse hooks (idempotent)
#
# ⚠️ MODE IS PART OF THE CONTRACT, NOT A DETAIL. This file's `env` block is where a
# KIJITO_API_TOKEN lives — a bearer token for the whole account's memory graph — so it must be
# owner-only. Every write below goes through a file we chmod 0600 BEFORE it becomes settings.json.
# The defect this guards: `jq ... > tmp` then `mv tmp settings.json` creates tmp under the AMBIENT
# UMASK and mv carries that mode over, silently downgrading an existing 0600 to 0664 (umask 002) or
# 0644 (umask 022). Because the installer is advertised as safe to re-run, it re-armed on every
# run — a user who fixed the mode by hand lost the fix at the next install, with no warning.
SET="$DEST/settings.json"

# ⚠️ FOLLOW A SYMLINK INSTEAD OF REPLACING IT.
# `mv tmp settings.json` REPLACES a symlink with a regular file. The live config ends up correct, so
# nothing looks wrong — but a dotfiles-managed setup (settings.json -> ~/dotfiles/claude/settings.json)
# is silently de-linked, future dotfile updates stop reaching Claude, AND the abandoned target keeps
# a copy of the KIJITO_API_TOKEN at its old mode in its old location. That is the same mode defect,
# just relocated. Resolve the link and write THROUGH it.
#
# Portable resolver: BSD `readlink` has no -f (macOS < 12), so walk the chain by hand. Bounded at 10
# hops so a symlink loop cannot hang the installer.
_resolve_link() {
  _rl_p="$1"; _rl_i=0
  while [ -L "$_rl_p" ] && [ "$_rl_i" -lt 10 ]; do
    _rl_t="$(readlink "$_rl_p")"
    case "$_rl_t" in
      /*) _rl_p="$_rl_t" ;;
      *)  _rl_p="$(dirname "$_rl_p")/$_rl_t" ;;
    esac
    _rl_i=$((_rl_i+1))
  done
  printf '%s' "$_rl_p"
}
SET_REAL="$(_resolve_link "$SET")"
[ "$SET_REAL" = "$SET" ] || echo "  note: settings.json is a symlink → writing through to $SET_REAL"

# Portable mode read. ⚠️ NOT `stat -f … || stat -c …`: GNU's -f means "filesystem", SUCCEEDS, and the
# fallback never fires (the exact trap fixed in tests/drift_test.sh). Try GNU, then VALIDATE THE
# RESULT rather than the exit status.
_mode_of() {
  _mo="$(stat -c '%a' "$1" 2>/dev/null)"
  case "$_mo" in ''|*[!0-7]*) _mo="$(stat -f '%Lp' "$1" 2>/dev/null)" ;; esac
  case "$_mo" in ''|*[!0-7]*) _mo="" ;; esac
  printf '%s' "$_mo"
}

FRESH=0
if [ ! -e "$SET_REAL" ]; then
  FRESH=1
  # Create it locked down FIRST, then write — never the other way round, or the token-bearing
  # file exists world-readable for the window in between.
  : > "$SET_REAL"; chmod 0600 "$SET_REAL"; echo '{}' > "$SET_REAL"
fi
PREV_MODE="$(_mode_of "$SET_REAL")"

# Back up only a PRE-EXISTING file. Backing up a fresh install would leave a `settings.json.bak.<ts>`
# containing `{}` — pure noise that makes the backup directory harder to read at the moment it
# matters, and implies a prior config that never existed.
# ⛔ NEVER OVER AN EARLIER BACKUP. The name is to the second, so two runs in the same second (the installer and then
# --allow-loop, or a script) wrote the second backup over the first, and the original file was gone: the one left
# held the file after the first run (the fifth cold eval, 2026-12-16). So the name is claimed with noclobber, and a
# taken name gets .1, .2, ... after it. The new file is made 0600 BEFORE the copy goes in (a backup of a secret is
# still a secret).
BAK=""
if [ "$FRESH" = 0 ]; then
  _bak_ts=$(date +%Y%m%d%H%M%S); BAK="$SET_REAL.bak.$_bak_ts"; _bak_n=0
  until ( set -C; : > "$BAK" ) 2>/dev/null; do
    _bak_n=$((_bak_n + 1))
    if [ "$_bak_n" -gt 999 ]; then
      echo "✗ could not create a new backup of $SET_REAL next to it (every name up to $SET_REAL.bak.$_bak_ts.999 is taken, or the directory is not writable); nothing was changed." >&2
      exit 1
    fi
    BAK="$SET_REAL.bak.$_bak_ts.$_bak_n"
  done
  chmod 0600 "$BAK"
  cat "$SET_REAL" > "$BAK"
fi
# One SessionStart group, two commands: the catch-up hint, and the connector check, which says so (to the
# person and to the agent) when no Kijito MCP server is configured, and prints nothing otherwise.
HOOK=$(jq -n --arg cmd "bash $DEST/session-catchup-hint.sh" --arg kc "bash $DEST/kijito-connector-check.sh" \
  '{matcher:"startup|clear|compact", hooks:[{type:"command", command:$cmd}, {type:"command", command:$kc}]}')
# One PostToolUse group: recycle-hint.sh, which tells an ARMED pane once per crossing that the status line measured
# its context past the recycle target. Silent everywhere else; after a tool call it reads one small file at most
# before it stops. The timeout keeps a host whose process table answers slowly from holding a tool call.
PTU_HOOK=$(jq -n --arg cmd "bash $DEST/recycle-hint.sh" \
  '{matcher:"*", hooks:[{type:"command", command:$cmd, timeout:10}]}')
# --allow-loop: the loop's own rules, appended to permissions.allow after whatever is there already (order
# kept, nothing removed, no duplicates, so a re-run adds nothing). Without the flag $loop is empty and
# the permissions block is not touched at all.
LOOP_JSON='[]'
[ "$ALLOW_LOOP" = 1 ] && LOOP_JSON="$(jq -c '.allow' "$LOOP_RULES")"
if [ "$ALLOW_LOOP" = 1 ] && ! jq -e '(.permissions // {}) | type == "object" and ((.allow // []) | type == "array")' "$SET_REAL" >/dev/null 2>&1; then
  echo "ERROR: --allow-loop: permissions.allow in $SET_REAL is not a list, so the loop's rules cannot be added to it." >&2
  echo "       settings.json was not changed (the scripts and skills above are installed). Fix that key and run again." >&2
  exit 2
fi
LOOP_ADDED="$(jq -r --argjson loop "$LOOP_JSON" '$loop - ((.permissions.allow // []) | if type == "array" then . else [] end) | .[]' "$SET_REAL" 2>/dev/null || true)"
# ⛔ THE STATUS LINE: OURS, OR THE USER'S OWN, NEVER SILENTLY REPLACED. This used to overwrite any
# statusLine, although the README says the installer leaves your settings alone (the backup kept it, but
# nothing said so). Now: none, or ours (statusline-context.sh) → set ours; someone else's → keep it,
# unless --statusline. Keeping it has a cost the person should know about, because only our status line
# records the window size myctx.sh divides by, so the install says so and how to switch.
SL_OLD="$(jq -r 'if .statusLine == null then "" elif (.statusLine | type) == "object" then (.statusLine.command // (.statusLine | tostring)) else (.statusLine | tostring) end' "$SET_REAL" 2>/dev/null || true)"
# "Ours" is the exact shape this installer writes (bash <dir>/statusline-context.sh), so a command of
# the user's own that merely calls our script inside a longer command line is theirs, and is kept.
SL_OURS=0
case "$SL_OLD" in
  *[\;\&\|\`\$\(\)\<\>]*) ;;                                     # a composite command: the user's own
  "bash "*/statusline-context.sh) SL_OURS=1 ;;
esac
SL_KEEP=false
[ -n "$SL_OLD" ] && [ "$SL_OURS" = 0 ] && [ "$STATUSLINE_FORCE" = 0 ] && SL_KEEP=true
KEEP_AC=false; [ "$KEEP_AUTOCOMPACT" = 1 ] && KEEP_AC=true
jq --arg home "$DEST" --argjson hook "$HOOK" --argjson ptu "$PTU_HOOK" --argjson loop "$LOOP_JSON" --argjson keepsl "$SL_KEEP" --argjson keepac "$KEEP_AC" '
  .statusLine = (if $keepsl then .statusLine
                 else {type:"command", command:("bash " + $home + "/statusline-context.sh"), padding:0} end)
  | .totalTokensReminder = (.totalTokensReminder // "countdown")
  | .env = ((.env // {}) + {KIJITO_AUTOCATCHUP_DELAY: ((.env.KIJITO_AUTOCATCHUP_DELAY) // "4.0")})
  | if $keepac then . else
      .env = (.env + {DISABLE_AUTO_COMPACT: ((.env.DISABLE_AUTO_COMPACT) // "1")})
      | .idleCompaction = (if has("idleCompaction") then .idleCompaction else false end)
    end
  | .hooks = (.hooks // {})
  | .hooks.SessionStart = (
      ((.hooks.SessionStart // [])
        | map(select([ (.hooks[]?.command // "") ] | any(test("session-catchup-hint|kijito-connector-check")) | not)))
      + [$hook] )
  | .hooks.PostToolUse = (
      ((.hooks.PostToolUse // [])
        | map(select([ (.hooks[]?.command // "") ] | any(test("recycle-hint")) | not)))
      + [$ptu] )
  | if ($loop | length) > 0 then
      .permissions = (.permissions // {})
      | .permissions.allow = ((.permissions.allow // []) as $a | $a + ($loop - $a))
    else . end
' "$SET_REAL" > "$SET_REAL.tmp"
jq -e . "$SET_REAL.tmp" >/dev/null
# chmod the temp file BEFORE the rename, not settings.json after it: mv is atomic, so there is
# never a moment where the live file exists with the wrong mode. Doing it after would leave a
# readable window, and would silently do nothing at all if the mv failed.
chmod 0600 "$SET_REAL.tmp"
mv "$SET_REAL.tmp" "$SET_REAL"

# ⚠️ SAY SO WHEN THE MODE CHANGED. Tightening 0644 → 0600 is correct (a settings.json holding a
# bearer token has no legitimate other-reader), but doing it SILENTLY is wrong: the output would
# read "mode 0600" identically whether it had been 0600 all along or had just been changed
# underneath the user. A deliberate loosening should be visibly reverted, not quietly undone —
# otherwise the installer is making a policy decision the user cannot see.
# ⛔ AND SAY ONLY WHAT IS TRUE. Do not claim the file "holds a bearer token" on every tighten: the
# env block may hold nothing but KIJITO_AUTOCATCHUP_DELAY. Name the credential-looking keys when
# there are some (never a value).
if [ -n "$PREV_MODE" ] && [ "$PREV_MODE" != "600" ] && [ "$FRESH" = 0 ]; then
  CRED_KEYS=$(jq -r '(.env // {}) | keys | map(select(test("TOKEN|SECRET|PASSWORD|API_?KEY"; "i"))) | join(", ")' "$SET_REAL" 2>/dev/null || true)
  if [ -n "$CRED_KEYS" ]; then
    echo "  ⚠️  tightened settings.json $PREV_MODE → 600 (its env holds a credential: $CRED_KEYS; no other user should read it)"
  else
    echo "  ⚠️  tightened settings.json $PREV_MODE → 600 (it is where credentials such as KIJITO_API_TOKEN go, so it is kept owner-only)"
  fi
fi
if [ "$FRESH" = 1 ]; then
  echo "✓ settings.json created, mode 0600"
else
  echo "✓ settings.json merged, mode 0600 (backup: $BAK)"
fi
echo "  (it sets the status line unless you have your own, the SessionStart hooks, a PostToolUse hook that tells an"
echo "  armed pane once when its measured context passes the recycle target, totalTokensReminder \"countdown\" if you"
echo "  had none, and KIJITO_AUTOCATCHUP_DELAY)"
if [ "$KEEP_AUTOCOMPACT" = 1 ]; then
  echo "→ Left automatic compaction as it was (--keep-autocompact)."
else
  _ac=$(jq -r '"DISABLE_AUTO_COMPACT=\((.env.DISABLE_AUTO_COMPACT) // "unset"), idleCompaction=\(if has("idleCompaction") then .idleCompaction else "unset" end)"' "$SET_REAL" 2>/dev/null || true)
  echo "→ Automatic compaction: off unless you had set it yourself ($_ac). A compaction summarises the"
  echo "  conversation and drops detail; with Kijito the session keeps what matters in memory and is recycled"
  echo "  with /kijito-qa-memory and /clear instead. Run the installer with --keep-autocompact to leave it on."
fi
_sl_show=$(printf '%s' "$SL_OLD" | head -c 120)
if [ "$SL_KEEP" = true ]; then
  echo "→ Kept your own status line ($_sl_show)."
  echo "  The kijito-tools status line shows the context figure, and it is what records the window size"
  echo "  ~/.claude/myctx.sh divides by; without it myctx.sh assumes 1M tokens and says so, unless you set"
  echo "  CTX_WINDOW in the env block of settings.json (e.g. \"CTX_WINDOW\": \"200000\")."
  echo "  To use the kijito-tools status line instead, run the installer again with --statusline"
  echo "  (e.g. npx kijito-tools --statusline); settings.json is backed up first."
elif [ "$STATUSLINE_FORCE" = 1 ] && [ -n "$SL_OLD" ] && [ "$SL_OURS" = 0 ] && [ -n "$BAK" ]; then
  echo "✓ --statusline: replaced your status line ($_sl_show) with kijito-tools'; yours is in $BAK"
fi
if [ "$ALLOW_LOOP" = 1 ]; then
  if [ -n "$LOOP_ADDED" ]; then
    echo "✓ --allow-loop: added the self-clear loop's own rules to permissions.allow (nothing else was changed):"
    printf '%s\n' "$LOOP_ADDED" | sed 's/^/      /'
    echo "  To take them out again, delete those lines from permissions.allow in $SET_REAL."
  else
    echo "✓ --allow-loop: the self-clear loop's rules were already in permissions.allow; nothing added."
  fi
  # Said once, plainly, because neither is visible in the rule text: settings.json is read by every session,
  # and an allow rule names a tool, not what it may do with its arguments.
  echo "  These rules apply to EVERY Claude Code session on this machine, not only to armed panes. And"
  echo "  kijito_persona, which the loop needs to designate its pointer (set_pointer), also allows retire, merge"
  echo "  and rename without a prompt: an allow rule cannot limit a tool's parameters. No rule allows"
  echo "  kijito_admin, kijito_api_key, kijito_configure, kijito_unlock or kijito_theme."
fi

# ── IS KIJITO CONNECTED? ─────────────────────────────────────────────────────────────────────────
# Everything above installs the toolkit; none of it is memory. Memory needs a Kijito MCP server in Claude
# Code, and an installer that ends without saying whether there is one leaves a GitHub or npm visitor
# with no path to an account. So ask, by the same check the SessionStart hook runs (read-only: it never
# prints or reads out a value, only where a connection was found), and when there is none print the
# exact command.
echo
echo "── Kijito connection ──────────────────────────────────────────────────────────────────────"
KC_STATUS=""
if [ -r "$DEST/kijito-connector-check.sh" ]; then
  KC_STATUS="$(bash "$DEST/kijito-connector-check.sh" --status "$PWD" 2>/dev/null || true)"
fi
case "$KC_STATUS" in
  found:*)
    KIJITO_CONNECTED=1
    echo "✓ Kijito is configured for Claude Code: ${KC_STATUS#found: }." ;;
  *)
    KIJITO_CONNECTED=0
    # ONE STORY, the guide's: sign in for a session you sit at; an API key as a header for a pane that runs
    # unattended (the self-clear loop), where nobody is there to sign in again. Switching needs a remove first:
    # Claude Code will not add a server name that already exists in that scope.
    echo "→ Kijito is not connected to Claude Code yet. Two ways in; use one."
    echo "  For a session you sit at, sign in. Run:"
    echo "      claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp"
    echo "  then start Claude Code, type /mcp, choose kijito and sign in."
    # The plugin: Kijito is listed in Anthropic's plugin directory, which Claude Code has built in
    # (`claude plugin marketplace list` shows anthropic-plugin-directory with the source "Built in (Anthropic
    # Directory)"; that is why the name is reserved for anyone else), so the install needs no marketplace added
    # first. Turned on at claude.ai instead, it reaches Claude Code by account sync, as kijito@synced.
    echo "  Or use the Kijito plugin instead, from Anthropic's plugin directory (built into Claude Code):"
    echo "      claude plugin install kijito@anthropic-plugin-directory"
    echo "  (or /plugin install kijito@anthropic-plugin-directory in a session), then start a new session or run"
    echo "  /reload-plugins in an open one, then /mcp to sign in. Turned on at claude.ai (Customize > Plugins), it"
    echo "  syncs into Claude Code as kijito@synced when you start Claude Code signed in with that account."
    echo "  For a pane that runs unattended (the self-clear loop), use an API key from https://kijito.ai/account"
    echo "  (API keys) instead, with all four scopes: memory.read, memory.write, memory.curate and memory.dream"
    echo "  (the memory pass corrects and fades, so a key without memory.curate fails at the first unattended"
    echo "  pass). Add it as a header, then restart Claude Code:"
    echo "      claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp --header \"Authorization: Bearer kjt_your_key\""
    echo "  To switch from one to the other later, first: claude mcp remove kijito --scope user"
    echo "  No Kijito account yet? https://kijito.ai/signup" ;;
esac

# ── PROVE THE WAKE PATH RATHER THAN DECLARING IT ─────────────────────────────────────────────────
# An installer that prints ✓ lines and exits 0 has reported on ITSELF. The thing the user actually
# wants is that a message wakes their agent, and that is a different claim with a different failure
# mode: it fails as SILENCE. The inbox can fail to arm so that the first real message wakes no one
# and the HUMAN has to notice the quiet and ask for a diagnosis — while every ✓ printed above is
# true.
if [ -n "$PERSONA_ARG" ]; then
  if [ -f "$MARKER" ]; then
    echo "✓ persona '$PERSONA_ARG' was already set for this folder ($MARKER)"
  else
    printf '%s\n' "$PERSONA_ARG" > "$MARKER.tmp.$$" && chmod 0644 "$MARKER.tmp.$$" && mv "$MARKER.tmp.$$" "$MARKER"
    echo "✓ persona '$PERSONA_ARG' set for this folder → $MARKER"
  fi
fi
# The persona the inbox check is about: --persona, else the marker the SessionStart hook reads.
SELFTEST_PERSONA="${SELFTEST_PERSONA:-$PERSONA_ARG}"
INBOX_STREAM=""
if [ -r "$DEST/kijito-persona-lib.sh" ]; then
  # shellcheck source=/dev/null
  . "$DEST/kijito-persona-lib.sh"
  [ -n "$SELFTEST_PERSONA" ] || SELFTEST_PERSONA="$(kijito_persona_from_marker || true)"
  [ -z "$SELFTEST_PERSONA" ] || INBOX_STREAM="$(kijito_stream_for_persona "$SELFTEST_PERSONA" || true)"
fi
# Is the inbox add-on (kijito-inbox-monitor) on this machine at all? Same candidates the persona lib
# asks, so the two cannot disagree about where the monitor lives.
MONITOR_INSTALLED=0
for c in "${KIJITOMON_BIN:-}" "$(command -v kijito-inbox-monitor 2>/dev/null || true)" \
         "$HOME/.local/bin/kijito-inbox-monitor" "/usr/local/bin/kijito-inbox-monitor"; do
  if [ -n "$c" ] && [ -x "$c" ]; then MONITOR_INSTALLED=1; break; fi
done

echo
echo "── inbox wake path ────────────────────────────────────────────────────────────────────────"
if [ -z "$SELFTEST_PERSONA" ]; then
  # ⛔ NO PERSONA IS NOT A FAILURE. On a first install the persona usually does not exist yet, and
  # "COULD NOT MEASURE … NOT set up" reads as an install problem. There is no inbox to check until a
  # persona is named, so say that, and name the step that sets it up.
  echo "→ Inbox check skipped: no persona is set for this folder yet, so there is no inbox to check."
  echo "  That is expected on a first install. Once you have picked a persona name, either run the"
  echo "  installer again with --persona <name>, or start and prove the inbox directly:"
  echo "      $DEST/kijito-inbox-start.sh --persona <name>"
elif [ -z "$INBOX_STREAM" ] && [ "$MONITOR_INSTALLED" = 0 ]; then
  # ⛔ AN INBOX THAT WAS NEVER SET UP IS NOT A BROKEN ONE. The inbox is a separate, optional
  # add-on (kijito-inbox-monitor). When it is not on this machine and no stream exists for the
  # persona, nothing was ever set up to collect this persona's mail, so the self-test would print
  # "THE INBOX WAKE PATH IS BROKEN" and exit 1 on every first install that named a persona.
  # ⚠️ ONLY THAT CASE. Once the monitor is installed, a missing stream is a real fault and the
  # self-test below still fails the install for it (never exit 0 over a dead wake path the user
  # set up).
  echo "→ Inbox not set up yet for '$SELFTEST_PERSONA': the inbox add-on (kijito-inbox-monitor) is not on"
  echo "  this machine, so messages to it will NOT reach your agent until you run this. It names anything"
  echo "  still missing (the monitor, an API key), starts the inbox, and is not done until a message you"
  echo "  send yourself wakes your agent:"
  echo "      $DEST/kijito-inbox-start.sh --persona $SELFTEST_PERSONA"
  echo "  That is your step, not your agent's; the self-clear loop works without an inbox (the agent says"
  echo "  \"inbox not set up\" in its report and checks its mail itself)."
elif [ -x "$DEST/inbox-selftest.sh" ]; then
  set +e
  "$DEST/inbox-selftest.sh" ${SELFTEST_PERSONA:+--persona "$SELFTEST_PERSONA"}
  st=$?
  set -e
  # ⛔ WHICH HOPS ARE THE INSTALLER'S TO FAIL ON, AND WHY IT IS NOT ALL OF THEM. Producer and stream
  # are this installer's business and a failure there means the install did not work - exit non-zero
  # so any automation sees it. The CONSUMER hop is armed by an agent SESSION, which does not exist
  # yet at install time; failing the install for it would make every correct first install look
  # broken. So a consumer-only failure is reported loudly as the required next step and does not
  # fail the install. The one thing that must never happen - and the reason this block exists - is
  # the install reporting success while the wake path is dead.
  if [ "$st" -eq 0 ]; then
    echo "✓ wake path PROVEN end to end (a real message reached your stream and a consumer read it)."
  elif [ "$st" -eq 2 ]; then
    # ⛔ NAME THE LAST STEP, NOT JUST THE GAP. Otherwise a new user stops here with
    # "COULD NOT MEASURE: no persona" and a monitor that is installed but never started.
    echo "⚠️  The inbox is NOT set up yet - installed is not the same as working (see above)."
    echo "    To start the inbox monitor for your persona and prove it with a real message, run:"
    echo "      $DEST/kijito-inbox-start.sh --persona <name>"
    echo "    It names exactly what is missing (persona, the monitor, an API key), and it is not done"
    echo "    until a message you send yourself wakes your agent."
  elif "$DEST/inbox-selftest.sh" --no-send ${SELFTEST_PERSONA:+--persona "$SELFTEST_PERSONA"} \
         >/dev/null 2>&1; then
    # --no-send passing means producer+stream are fine and only the consumer hop is missing: the
    # normal state of a correct fresh install.
    echo "→ Install is complete and proven as far as your event stream. The WAKE is not proven yet:"
    echo "  arm a consumer in your first session (the SessionStart hint prints the exact command),"
    echo "  then re-run:  $DEST/inbox-selftest.sh"
  else
    echo "✗ THE INBOX WAKE PATH IS BROKEN - the verdict above names the failing hop."
    echo "  Fix it before relying on this install: mail will not wake your agent, and the failure"
    echo "  is silent, so nothing else will tell you."
    exit 1
  fi
else
  echo "⚠️  inbox-selftest.sh was not installed, so the wake path was NOT verified."
fi

# ── THE SELF-CLEAR LOOP NEEDS THE SNIPPET ────────────────────────────────────────────────────────────
# ⛔ SAY WHAT IT IS FOR, AND DO NOT PUSH IT AT EVERYONE. The snippet is doctrine for autonomous agents:
# nothing above needs it for memory, the inbox or the status line, and it changes how an agent behaves.
# But it is REQUIRED for the self-clear loop: self-clear.sh never measures context itself, so the
# "recycle at about 60%" trigger lives only in that text. This used to be offered as wholly "optional",
# and an install that followed it never recycled, with nothing saying why.
echo
echo "── self-clear loop (only if you want it) ──────────────────────────────────────────────────"
echo "The self-clear loop needs the CLAUDE.md snippet: $DEST/kijito-tools.CLAUDE.md.snippet"
echo "Its trigger (recycle at about 60% of the measured context window) lives there, so without it an"
echo "armed pane never recycles. Memory, the inbox and the status line work without it. It changes how"
echo "your agent behaves, so read it first; add it to ~/.claude/CLAUDE.md only if you want the loop."
echo "Armed panes also need tmux: start tmux first, then launch with ~/.claude/claude-armed.sh."
echo "Connect unattended panes with an API key, not the sign-in (https://kijito.ai/docs/self-clearing, step 1)."
# ⛔ AND THE LOOP'S OWN COMMANDS MUST NOT WAIT ON A PROMPT. After every /clear the pane runs the catch-up
# skill, the inbox waiter, myctx, the memory pass and self-clear by itself; in Claude Code's default mode
# each one stops on an approval nobody is there to give, and the heartbeat never answers a prompt.
# ⛔ AUTO MODE IS NOT AN EQUAL WAY OUT. Its classifier falls back to prompting after 3 blocks in a row or 20 in
# total (Claude Code's permission-modes docs, not configurable), so on its own it can still leave an unattended
# pane waiting on a menu. This line used to offer it beside --allow-loop with no caveat (the fourth cold eval,
# stall 5); it now says what the README says, and recommends what keeps a days-long pane from waiting at all.
if [ "$ALLOW_LOOP" = 1 ]; then
  echo "The loop's own commands are allowed (--allow-loop, above), so an unattended pane does not stop on them."
else
  echo "The loop also needs its own commands allowed, or the first permission prompt after a /clear stops"
  echo "the pane: run the installer again with --allow-loop (it adds exactly the rules the README lists under"
  echo "\"Unattended panes\"). Auto mode (~/.claude/claude-armed.sh --permission-mode auto) is not enough on its"
  echo "own: if its classifier blocks an action 3 times in a row or 20 times in total, auto mode pauses and"
  echo "Claude Code resumes prompting."
fi
# ⛔ denyInsteadOfPrompting PER LAUNCH, NOT IN USER SETTINGS (the fifth cold eval, stall 2). This line used to put it
# under permissions in ~/.claude/settings.json, which every Claude Code session on the machine reads: each of them
# then has a call that would have prompted denied instead, and goes without AskUserQuestion and the plan-mode tools
# (settings-reference, permissions.denyInsteadOfPrompting). Claude Code also accepts it from --settings, and
# claude-armed.sh passes its arguments to claude, so the armed pane alone can have it.
echo "For a pane meant to run for days, use the allow list together with --permission-mode dontAsk, or with"
echo "\"denyInsteadOfPrompting\": true (Claude Code 2.1.319 or later) passed for that launch only:"
echo "    ~/.claude/claude-armed.sh --settings '{\"permissions\":{\"denyInsteadOfPrompting\":true}}'"
echo "Either way anything not allowed is then refused instead of waited on. Under permissions in"
echo "~/.claude/settings.json it would apply to every Claude Code session you run on this machine: in each, a call"
echo "that would have prompted is denied instead, and AskUserQuestion and the plan-mode tools are left out."
# ⛔ THE LOOP'S RULES ARE NOT THE WORK'S (the fourth cold eval, stall 1). With only --allow-loop, a default-mode
# pane stops on the first edit or test run of its task after a /clear, and under dontAsk or
# denyInsteadOfPrompting every one of them is refused. Say so here, where the person chooses the setup.
echo "Those rules let the loop run, not the work: the work you give the pane needs its own rules (its edits,"
echo "its test and build commands), or --permission-mode acceptEdits (or auto mode) together with"
echo "\"denyInsteadOfPrompting\": true. With only the loop's rules, under dontAsk every edit its work needs is"
echo "refused; with denyInsteadOfPrompting only a call that would otherwise prompt is refused: every edit in"
echo "Manual mode, none inside the working directory under acceptEdits, and in auto mode what the classifier"
echo "does not approve."

# ── END AT THE PAYOFF ────────────────────────────────────────────────────────────────────────────────
# ⚠️ SAY THE RESTART PLAINLY, AND SAY WHAT IT AFFECTS. Otherwise the skills simply do not appear, and
# nothing tells the user that a RUNNING session cannot pick them up.
# ⛔ AND END WHERE THE PERSON SEES IT WORK, NOT AT A TOOL CHECK. This used to end at "Verify context
# self-check now: ~/.claude/myctx.sh", which fails in the plain terminal the installer runs in (myctx
# measures a Claude Code session, and a terminal is not one). The point of the install is a second
# session that remembers the first, so the last lines walk there.
echo
echo "⚠️  RESTART CLAUDE CODE NOW. Hooks, skills and the status line are read at session START:"
echo "    a session that is already running will NOT see anything installed above, and the skills"
echo "    will look missing rather than broken. Quit and relaunch before judging the install."
echo "    (The context meter measures the session it runs in: ask your agent to run ~/.claude/myctx.sh.)"
# The self-clear loop's own steps go in the list too (an opt-in, never pushed), before the payoff line:
# a list that stopped at "set up Kijito" left a person who wanted the loop with no next step for it.
_loop_step() {  # $1 = item number
  echo "  $1. Only if you want the self-clear loop: paste $DEST/kijito-tools.CLAUDE.md.snippet into ~/.claude/CLAUDE.md,"
  if [ "$ALLOW_LOOP" = 1 ]; then
    echo "     then start tmux and run ~/.claude/claude-armed.sh (the loop's commands are allowed: --allow-loop)."
  else
    echo "     allow the loop's commands (run the installer again with --allow-loop), then in tmux: ~/.claude/claude-armed.sh"
  fi
  echo "     Guide: https://kijito.ai/docs/self-clearing"
}
echo
echo "Next:"
if [ "${KIJITO_CONNECTED:-0}" = 1 ]; then
  echo "  1. Start a new Claude Code session and type:  set up Kijito"
  _loop_step 2
  echo "  3. In a later session, ask:  what did I tell you to remember?"
else
  echo "  1. Connect Kijito with one of the claude mcp add commands above, then start Claude Code"
  echo "     (after the sign-in one, type /mcp and sign in)."
  echo "  2. In that new session, type:  set up Kijito"
  _loop_step 3
  echo "  4. In a later session, ask:  what did I tell you to remember?"
fi
