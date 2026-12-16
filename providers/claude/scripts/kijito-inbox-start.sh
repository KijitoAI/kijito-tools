#!/usr/bin/env bash
# Start the Kijito inbox monitor for ONE persona and prove, with a real message, that mail reaches it.
#
#   ~/.claude/kijito-inbox-start.sh --persona <name> [--token-file <file>] [--api-base <url>]
#
# The API is https://api.kijito.ai. Another server is used only when ~/.config/kijito-inbox-monitor/api_base,
# a one-line file YOU write (yours, mode 0600), names it; --api-base or $KIJITO_BASE may repeat that base,
# and one that names any other base is refused. The key file (--token-file or $KIJITOMON_TOKEN_FILE; by
# default the first of ~/.claude/.kijito_api_token.<persona>, ~/.claude/.kijito_api_token and
# ~/.config/kijito-inbox-monitor/token that exists) must be one of the monitor's key files:
# ~/.config/kijito-inbox-monitor/token[.*], ~/.config/kijito/api_token* or ~/.claude/.kijito_api_token*.
# The producer and the self-test both get the base.
#
# WHY THE BASE AND THE KEY FILE ARE PINNED (the monitor's --redeem-key rule): this script sends the key
# file's contents as a bearer token to whatever base it is given, and starts a producer that keeps sending
# it after the session ends. Under prompt injection a flag and an environment value are both written by
# the attacker, so neither may choose the server or the file; only the person can, by writing the
# owner-only api_base file. Every refusal happens before anything is started or sent.
#
# WHY THIS EXISTS. Installing the monitor does not start it: without this step nothing ever STARTS it,
# the installer's self-test says "COULD NOT MEASURE: no persona", and no message is ever sent.
# Installed is not the same as working, and the gap fails as silence. This script
# is the missing last step: persona -> token -> a running producer -> a self-sent message that lands in the
# event stream -> the one consumer line your agent must arm so the message WAKES it.
#
# It starts nothing silently: you run it, it says what it started and where, and a producer started here
# does NOT survive a reboot or logout (see the monitor README, "Running the producer for real").
# Exit: 0 = the WAKE is proven end to end · 3 = the stream is proven and only your agent's consumer is left
# (NOT done - the text says what to arm) · 1 = a hop failed · 2 = could not run (no persona, no monitor, no
# token, or a server or key file it will not use), with the exact fix printed. Never 0 before the wake is
# proven: an agent reads 0 as "done".
set -u
PERSONA=""; TOKEN_FILE="${KIJITOMON_TOKEN_FILE:-}"; TOKEN_FROM=""; API_BASE=""; API_FROM=""
[ -n "$TOKEN_FILE" ] && TOKEN_FROM="\$KIJITOMON_TOKEN_FILE"
while [ $# -gt 0 ]; do
  case "$1" in
    --api-base) API_BASE=${2:-}; API_FROM="--api-base"; shift 2 ;;
    --api-base=*) API_BASE=${1#*=}; API_FROM="--api-base"; shift ;;
    --persona) PERSONA=${2:-}; shift 2 ;;
    --persona=*) PERSONA=${1#*=}; shift ;;
    --token-file) TOKEN_FILE=${2:-}; TOKEN_FROM="--token-file"; shift 2 ;;
    --token-file=*) TOKEN_FILE=${1#*=}; TOKEN_FROM="--token-file"; shift ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done
_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_lib="$_dir/kijito-persona-lib.sh"; [ -r "$_lib" ] || _lib="$HOME/.claude/kijito-persona-lib.sh"
# shellcheck source=/dev/null
. "$_lib" || { echo "COULD NOT RUN: cannot source kijito-persona-lib.sh"; exit 2; }
SELFTEST="${KIJITO_SELFTEST:-$_dir/inbox-selftest.sh}"; [ -x "$SELFTEST" ] || SELFTEST="$HOME/.claude/inbox-selftest.sh"
WAITER="$_dir/kijito-inbox-wait.py"; [ -f "$WAITER" ] || WAITER="$HOME/.claude/kijito-inbox-wait.py"
# The lines printed for the AGENT name the installed copies as ~/.claude/…, the way the SessionStart hook
# and the skills write them: a Bash allow rule matches the command text as typed, so an absolute
# /Users/<you>/.claude/… line matched no `Bash(python3 -I ~/.claude/kijito-inbox-wait.py *)` rule and an
# unattended pane stopped on a permission prompt. Any other location (a repo copy) stays absolute.
# shellcheck disable=SC2088  # the ~ is meant literally: the agent's shell expands it
_tilde() { case "$1" in "$HOME/.claude/"*) printf '~/.claude/%s' "${1#"$HOME/.claude/"}" ;; *) printf '%s' "$1" ;; esac; }

# ── 0. which API ───────────────────────────────────────────────────────────────────────────────────
# The hosted API is always allowed. Any other base - loopback included, since an injected command can start
# a local fake server too - only when it equals the api_base file, and only when that file is a regular file
# of yours at mode 0600 (the check kijito-inbox-monitor --redeem-key makes on the same file): an agent must
# not be able to point this script's key at a server by writing a flag or an environment value.
DEFAULT_BASE="https://api.kijito.ai"
API_FILE="$HOME/.config/kijito-inbox-monitor/api_base"
# shellcheck disable=SC2088  # printed for the person; the ~ is not expanded on purpose
API_FILE_SHOWN="~/.config/kijito-inbox-monitor/api_base"
if [ "$API_FROM" = "--api-base" ] && [ -z "$API_BASE" ]; then
  echo "COULD NOT RUN: --api-base is empty. Leave it out to use $DEFAULT_BASE."; exit 2
fi
if [ -z "$API_FROM" ] && [ -n "${KIJITO_BASE:-}" ]; then API_BASE=$KIJITO_BASE; API_FROM="\$KIJITO_BASE"; fi
# The file: trusted only as a regular file (not a link) of this user at exactly 0600. Its one line, ends
# trimmed; a second line or inner whitespace makes it no base at all, as it does for the monitor.
FILE_BASE=""; FILE_STATE=absent
if [ -e "$API_FILE" ] || [ -L "$API_FILE" ]; then
  if [ -n "$(find "$API_FILE" -maxdepth 0 -type f -user "$(id -u)" -perm 600 2>/dev/null)" ]; then
    FILE_STATE=trusted
    FILE_BASE=$(cat "$API_FILE" 2>/dev/null); FILE_BASE=${FILE_BASE#"${FILE_BASE%%[![:space:]]*}"}
    FILE_BASE=${FILE_BASE%"${FILE_BASE##*[![:space:]]}"}
    case "$FILE_BASE" in *[[:space:]]*) FILE_STATE=invalid ;; esac
    FILE_BASE=${FILE_BASE%/}
    [ -n "$FILE_BASE" ] || FILE_STATE=absent       # an empty file names no server
  else
    FILE_STATE=untrusted
  fi
fi
if [ -z "$API_FROM" ] && [ "$FILE_STATE" != absent ]; then API_BASE=$FILE_BASE; API_FROM=$API_FILE_SHOWN; fi
API_BASE=${API_BASE%/}
_refuse_base() {  # $1 = why; nothing has been started or sent
  echo "COULD NOT RUN: $1"
  echo "  Nothing was started and nothing was sent: this script hands your API key to the server it is given,"
  echo "  so a server other than $DEFAULT_BASE is used only when you name it in $API_FILE_SHOWN."
  echo "  For your own Kijito server, write its base there yourself (one line, e.g. https://kijito.example.org)"
  echo "  and chmod 600 it; an agent must not create or change that file. Then run this again, with no"
  echo "  --api-base (or with the same base)."
  exit 2
}
if [ "$FILE_STATE" = untrusted ] && { [ "$API_FROM" = "$API_FILE_SHOWN" ] || [ "$API_BASE" != "$DEFAULT_BASE" ]; }; then
  _refuse_base "$API_FILE_SHOWN is not a regular file of yours with mode 0600, so it cannot name a server (fix: chmod 600 it, and make sure it is yours and not a link)."
fi
if [ "$FILE_STATE" = invalid ] && { [ "$API_FROM" = "$API_FILE_SHOWN" ] || [ "$API_BASE" != "$DEFAULT_BASE" ]; }; then
  _refuse_base "$API_FILE_SHOWN does not hold one API base on one line."
fi
if [ -n "$API_BASE" ]; then
  case "$API_BASE" in
    http://*|https://*) ;;
    *) echo "COULD NOT RUN: the API base from $API_FROM is not an http(s) URL."
       echo "  Fix: put the server's address (e.g. https://kijito.example.org) in $API_FILE_SHOWN (one line, chmod 600)."
       exit 2 ;;
  esac
  if [ "$API_BASE" != "$DEFAULT_BASE" ] && [ "$API_FROM" != "$API_FILE_SHOWN" ]; then
    if [ "$FILE_STATE" = absent ]; then
      _refuse_base "$API_FROM names $API_BASE, which is not $DEFAULT_BASE, and $API_FILE_SHOWN does not exist (or names no server)."
    elif [ "$API_BASE" != "$FILE_BASE" ]; then
      _refuse_base "$API_FROM names $API_BASE, but $API_FILE_SHOWN allows only $FILE_BASE."
    fi
  fi
  export KIJITO_BASE="$API_BASE"
fi

# ── 1. persona ─────────────────────────────────────────────────────────────────────────────────────
[ -n "$PERSONA" ] || PERSONA=$(kijito_persona_from_marker 2>/dev/null || true)
if [ -z "$PERSONA" ]; then
  cat <<'EOF'
COULD NOT RUN: no persona. The monitor watches ONE persona's inbox - the name your agent passes as
persona= on every Kijito write (for a first project, the project's name works well).
  Fix: ~/.claude/kijito-inbox-start.sh --persona <name>
       (or write that name on one line into a .kijito_persona file in your project root)
EOF
  exit 2
fi

# ── 2. the monitor itself ──────────────────────────────────────────────────────────────────────────
KM=""
for c in "${KIJITOMON_BIN:-}" "$(command -v kijito-inbox-monitor 2>/dev/null)" "$HOME/.local/bin/kijito-inbox-monitor"; do
  if [ -n "$c" ] && [ -x "$c" ]; then KM=$c; break; fi
done
if [ -z "$KM" ]; then
  cat <<'EOF'
COULD NOT RUN: kijito-inbox-monitor is not installed.
  Fix: uv tool install kijito-inbox-monitor      (or: pipx install kijito-inbox-monitor)
       then run this again.
EOF
  exit 2
fi

# ── 3. a token the monitor can use ─────────────────────────────────────────────────────────────────
# The monitor polls the REST API, so it needs an API key even when your agent signed in through OAuth.
if [ -z "$TOKEN_FILE" ]; then
  for tf in "$HOME/.claude/.kijito_api_token.$PERSONA" "$HOME/.claude/.kijito_api_token" \
            "$HOME/.config/kijito-inbox-monitor/token"; do
    [ -s "$tf" ] && { TOKEN_FILE=$tf; TOKEN_FROM="the default key file"; break; }
  done
fi
# THE KEY FILE IS ONE OF THE MONITOR'S OWN KEY FILES, whoever named it. The producer sends the file's
# contents, whatever they are, as a bearer token, so a --token-file pointing anywhere else would mail out any
# one-line secret on the disk. KEY_LOCATIONS is a copy of KEY_LOCATIONS in kijito_inbox_monitor.py, relative to
# your home (tests/inbox_start_trust_test.sh fails when the two differ). A location's directory is compared
# after resolving links, so a linked ~/.claude still counts; the file itself must not be a link (the
# monitor's rule for these files).
KEY_LOCATIONS=(
  ".config/kijito-inbox-monitor/token"
  ".config/kijito/api_token"
  ".config/kijito-inbox-monitor/token.*"
  ".config/kijito/api_token*"
  ".claude/.kijito_api_token*"
)
_key_location_ok() {  # $1 = path; 0 when it names a file at one of KEY_LOCATIONS
  local p=$1 d b pat pd
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  case "$p" in */) return 1 ;; esac
  d=$(cd -P -- "$(dirname -- "$p")" 2>/dev/null && pwd -P) || return 1
  b=$(basename -- "$p")
  for pat in "${KEY_LOCATIONS[@]}"; do
    pd=$(cd -P -- "$HOME/${pat%/*}" 2>/dev/null && pwd -P) || continue
    [ "$d" = "$pd" ] || continue
    # shellcheck disable=SC2254  # the location's last part is a glob on purpose
    case "$b" in ${pat##*/}) return 0 ;; esac
  done
  return 1
}
if [ -n "$TOKEN_FILE" ]; then
  if ! _key_location_ok "$TOKEN_FILE" || [ -L "$TOKEN_FILE" ]; then
    cat <<EOF
COULD NOT RUN: $TOKEN_FROM names $TOKEN_FILE, which is not one of the monitor's key files.
  Nothing was started and nothing was sent: the producer sends the file's contents to the server as your
  API key, so it reads a key only from ~/.config/kijito-inbox-monitor/token (or token.<persona>),
  ~/.config/kijito/api_token, or ~/.claude/.kijito_api_token[.<persona>] - the file itself, not a link.
  Fix: move the key to one of those (chmod 600), then run this again with that path or with no --token-file.
EOF
    exit 2
  fi
fi
if [ -z "$TOKEN_FILE" ] || [ ! -s "$TOKEN_FILE" ]; then
  cat <<EOF
COULD NOT RUN: no Kijito API key for the monitor. If your agent signed in through OAuth (/mcp), there is
no key on disk yet - the agent can mint a READ-ONLY one from its own session, with your OK:
  1. kijito_api_key(action="create", name="inbox monitor on $(hostname 2>/dev/null || echo this-host)",
                    scopes=["memory.read"], persona="$PERSONA")
     (a durable, revocable, read-only key. The monitor only READS mail, so this is all it needs. With it,
      this script cannot send its own test message; it will ask your agent to send one instead.)
  2. run the one redeem command the reply gives: it saves the key to ~/.config/kijito-inbox-monitor/token
     itself, so the key never passes through the conversation. If the reply shows the key itself instead
     (an older or self-hosted server), follow its save steps to ~/.config/kijito-inbox-monitor/token and
     chmod 600 it - never into a memory or a message.
  3. run this again
EOF
  exit 2
fi

echo "kijito inbox start [persona=$PERSONA]"
[ -n "$API_BASE" ] && echo "  api   $API_BASE (from $API_FROM)"
# ── 4. a producer for this persona ─────────────────────────────────────────────────────────────────
EVENTS=$(kijito_stream_for_persona "$PERSONA" 2>/dev/null || true)
# Is a RUNNING producer already covering THIS persona? "Some producer runs on this host" is not the question
# (on a multi-persona machine it answers for somebody else), and "its stream was written recently" is not
# either: that would let a producer which had just died block its own restart for 10 minutes.
# Ask the process table (kijito_producer_covers). Only where it cannot be read at all (2) fall back to
# the stream's age, and say so.
_covered() {
  local rc=0
  kijito_producer_covers "$PERSONA" "$EVENTS" || rc=$?
  [ "$rc" = 0 ] && return 0
  if [ "$rc" = 2 ] && [ -n "$EVENTS" ] && [ -n "$(find "$EVENTS" -mmin -10 2>/dev/null)" ]; then
    echo "  ??    could not list processes on this host; the stream was written in the last 10 min, so assuming a producer covers $PERSONA"
    return 0
  fi
  return 1
}
if _covered; then
  echo "  ok    a producer already covers $PERSONA${EVENTS:+ (stream: $EVENTS)} - leaving it alone"
else
  SAFE=$("$KM" --safe-persona "$PERSONA" 2>/dev/null)
  [ -n "$SAFE" ] || { echo "  FAIL  the monitor could not name a stream file for '$PERSONA' (is it older than 0.5.4? upgrade it)"; exit 1; }
  D="$HOME/.local/state/kijito-inbox-monitor"; mkdir -p "$D"; chmod 700 "$D" 2>/dev/null
  # Reuse a stream this persona already has (the self-test looks there first); otherwise the monitor's own
  # XDG-state layout, which the self-test and the SessionStart hook also know.
  [ -n "$EVENTS" ] || EVENTS="$D/events.$SAFE.ndjson"
  LOG="$D/producer.$SAFE.log"
  n0=0; [ -f "$EVENTS" ] && n0=$(wc -l < "$EVENTS")
  nohup "$KM" --persona "$PERSONA" --token-file "$TOKEN_FILE" ${API_BASE:+--api-base "$API_BASE"} \
        --events-file "$EVENTS" --state-file "$D/hive.$SAFE.json" --heartbeat 120 >> "$LOG" 2>&1 &
  pid=$!
  echo "  ..    started the producer (pid $pid) -> $EVENTS   (log: $LOG)"
  armed=0
  for _ in $(seq 1 60); do
    kill -0 "$pid" 2>/dev/null || break
    if [ -f "$EVENTS" ] && tail -n +"$((n0+1))" "$EVENTS" | grep -Eq '"event": ?"armed"'; then armed=1; break; fi
    sleep 1
  done
  if [ "$armed" != 1 ]; then
    echo "  FAIL  the producer did not arm within 60 s. Last log lines:"; tail -n 5 "$LOG" 2>/dev/null | sed 's/^/          /'
    exit 1
  fi
  echo "  ok    producer armed for $PERSONA"
  echo "        (it runs until you log out or reboot; to keep it running, see the monitor README:"
  echo "         \"Running the producer for real (supervision)\")"
fi

# ── 5. prove it with a real message, then name the one step left ───────────────────────────────────
echo
out=$(KIJITOMON_TOKEN_FILE="$TOKEN_FILE" "$SELFTEST" --persona "$PERSONA" 2>&1); st=$?
printf '%s\n' "$out"
echo
if [ "$st" = 0 ]; then
  echo "✓ PROVEN: a real message reached your stream and woke a consumer."
  exit 0
fi
# The self-test could not EXERCISE the path (exit 2: e.g. a read-only key cannot send the test message).
# That is "something is missing, and the fix is printed above" - NOT "the monitor is not working", which
# would be a false verdict on a monitor that may be working.
if [ "$st" = 2 ]; then
  echo "? NOT PROVEN YET: the self-test could not run its test (see above for exactly what is missing)."
  exit 2
fi
# Only a CONSUMER-only failure is the expected state here; a message that never reached the stream is not.
if ! printf '%s\n' "$out" | grep -q '^  ok    stream:'; then
  echo "✗ The test message did NOT reach your stream (see above). The monitor is not working yet."
  exit 1
fi
cat <<EOF
The monitor is running and your stream is receiving mail. The WAKE is not proven until your agent reads
the stream. In Claude Code, have your agent run this with the Bash tool and run_in_background=true, and
re-arm it each time it wakes (it exits on the first event, which is what wakes the agent; background Bash
has no time limit, while the Monitor tool stops every watch after 30 minutes):
  python3 -I $(_tilde "$WAITER") --persona $(printf '%q' "$PERSONA") --events $(printf '%q' "$EVENTS")
then send itself one message (kijito_hive_send to "$PERSONA") and confirm it was woken - or re-run:
  $(_tilde "$SELFTEST") --persona $(printf '%q' "$PERSONA")
Not done until that says the wake is PROVEN.
EOF
exit 3
