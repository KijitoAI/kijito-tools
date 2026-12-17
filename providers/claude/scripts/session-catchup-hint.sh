#!/usr/bin/env bash
# SessionStart hook → (1) ALWAYS print a passive catch-up reminder + an EXPLICIT, per-persona inbox block:
# the WAKE-CAPABLE arming instruction where a stream exists, or (no stream) that setting the inbox up is the
# person's one-time step and the loop works without it, or (a stream nobody writes, no supervisor) that the inbox
# is not running and restarting it is the person's step, (2) ARMED auto-send if this pane is armed.
#
# Why the explicit arming block (an unmonitored mailbox is useless):
# agents fail two ways — they forget to arm, or they arm WRONG. A bare background `tail -F` is
# CAPTURE-ONLY: it writes matching lines to a file and never exits, so the harness never
# re-invokes the agent and mail is silently missed. The wake-capable consumer in Claude Code is the
# inbox WAITER (kijito-inbox-wait.py) run with Bash run_in_background: it EXITS on the first
# wake-worthy event, and that exit re-invokes the agent, which re-arms it. Background Bash has no time
# limit; the Monitor tool caps every watch at 30 minutes, so it is only the fallback for hosts without
# background Bash. This hook injects the EXACT call so there is one unambiguous first action.
#
# Resolve the shared lib and sibling scripts NEXT TO THIS SCRIPT so the repo copy is runnable and
# testable in place, falling back to the installed location for a stray single-file copy.
# KIJITO_LC_LIB overrides the lib path.
_kjt_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_kjt_lib="${KIJITO_LC_LIB:-$_kjt_dir/lifecycle-lib.sh}"
[ -f "$_kjt_lib" ] || _kjt_lib="$HOME/.claude/lifecycle-lib.sh"
. "$_kjt_lib" 2>/dev/null

# Read the hook stdin ONCE (both .source and .cwd come from it).
_in=$(cat 2>/dev/null)
src=$(printf '%s' "$_in" | jq -r '.source // "startup"' 2>/dev/null); [ -z "$src" ] && src=startup
hook_cwd=$(printf '%s' "$_in" | jq -r '.cwd // empty' 2>/dev/null)

case "$src" in
  clear)   pre="You just /clear'd — context was intentionally reset to a clean slate." ;;
  compact) pre="Context was just compacted — detail was summarized away; memory is now the source of truth." ;;
  *)       pre="New session." ;;
esac

# ── Resolve THIS project's persona from a .kijito_persona marker (self-describing, travels with
# the project, survives a rename — preferred over parsing CLAUDE.md prose or a central dir->persona
# map that rots). Search order: $CLAUDE_PROJECT_DIR, the hook-reported cwd, $PWD.
#
# ── ASK THE PRODUCER FOR THE FILENAME RULE; NEVER RE-IMPLEMENT IT ────────────────────────────────
# A local copy such as `sed 's/[^A-Za-z0-9._-]/_/g'` does NOT match the producer's rule, in two ways
# that matter: the producer CASEFOLDS (the local filesystem may be case-insensitive, so it must) and it
# accepts any UNICODE alphanumeric. So a persona named `Maple` would get `Maple.jsonl` here and
# `maple.jsonl` from the producer; `Ωmega` would get `_mega` here and `ωmega` there. The hook would then
# tell the user their mail was "not being collected" and point a Monitor at a file that will never
# exist — silence forever, no error.
# ⚠️ AND IT IS INVISIBLE ON macOS: APFS is case-INSENSITIVE, so the `-e` probe below SUCCEEDS on the
# producer's differently-cased file. The mismatch only shows on Linux.
# ⇒ The producer publishes the rule as `--safe-persona NAME` (a pure string transform: no token, no
# network, no state file). We ask it. If we CANNOT ask it — no producer installed, or one too old to
# answer — we do NOT fall back to guessing, because a guess is exactly this defect; we say so and
# name the fix. A wrong path here is unfalsifiable by construction: it fails as silence.
# The marker read lives in kijito-persona-lib.sh so the status line and anything added later cannot
# drift from it. Falling back to the inline loop keeps a partially-installed ~/.claude working rather
# than silently resolving no persona at all.
_persona=""
_lib="$(dirname -- "${BASH_SOURCE[0]:-$0}")/kijito-persona-lib.sh"
if [ -r "$_lib" ]; then
  # shellcheck source=/dev/null
  . "$_lib"
  _persona=$(kijito_persona_from_marker "${CLAUDE_PROJECT_DIR:-}" "$hook_cwd" "$PWD" || true)
fi
for d in "${CLAUDE_PROJECT_DIR:-}" "$hook_cwd" "$PWD"; do
  if [ -z "$_persona" ] && [ -n "$d" ] && [ -f "$d/.kijito_persona" ]; then
    # ⛔ TRIM THE ENDS, NEVER THE MIDDLE. `tr -d '[:space:]'` deletes EVERY space in the name: a
    # persona written `name (purpose)` in the marker would become `name(purpose)` here and
    # `name_purpose_` as a filename, while the producer — which receives the name with its space
    # intact from the API — writes `name__purpose_`. That is a different defect from the sanitizer
    # mismatch beside it: the name is corrupted BEFORE any sanitizer runs, so fixing only the
    # sanitizer would leave this case broken while looking fixed. A marker file's payload is its
    # first line with the ends trimmed; anything stricter silently renames the user's persona.
    _persona=$(head -n1 "$d/.kijito_persona" | tr -d '\r\n')
    _persona="${_persona#"${_persona%%[![:space:]]*}"}"   # strip leading blanks
    _persona="${_persona%"${_persona##*[![:space:]]}"}"   # strip trailing blanks
    [ -n "$_persona" ] && break
  fi
done
_km_bin=""
for _c in "${KIJITOMON_BIN:-}" "$(command -v kijito-inbox-monitor 2>/dev/null)" \
          "$HOME/.local/bin/kijito-inbox-monitor" "/usr/local/bin/kijito-inbox-monitor"; do
  if [ -n "$_c" ] && [ -x "$_c" ]; then _km_bin=$_c; break; fi
done
_safe=""; _rule=no-producer
if [ -n "$_persona" ]; then
  if [ -n "$_km_bin" ] && _safe=$("$_km_bin" --safe-persona "$_persona" 2>/dev/null) && [ -n "$_safe" ]; then
    _rule=ok
  else
    # ── SECOND NON-GUESSING ROUTE: ASK THE STREAM WHO IT BELONGS TO ─────────────────────────────────
    # No producer on PATH, or one from before --safe-persona existed. The tempting fallback is to
    # re-implement the rule "just for this case" — that is precisely how drifted copies get written,
    # so it is the one thing we will not do. Instead we read the producer's OWN OUTPUT: every
    # event line it writes carries the persona it was written for, so the file itself can say whose
    # mail it collects. That is evidence, not inference, and it stays correct no matter how the rule
    # changes. (A brand-new persona with no stream yet simply has no answer here — correctly so: the
    # honest report is then "nothing is collecting your mail", which is the truth.)
    _safe=""; _rule=too-old
    [ -z "$_km_bin" ] && _rule=no-producer
    if command -v python3 >/dev/null 2>&1; then
      _found=$(KJ_PERSONA="$_persona" python3 - <<'PYSCAN' 2>/dev/null
import glob, json, os, sys
want = os.environ["KJ_PERSONA"].casefold()
home = os.path.expanduser("~")
hits = []
for pat in (os.path.join(home, ".kijito-monitor", "*.jsonl"),
            os.path.join(home, ".cache", "kijito-inbox-monitor", "events.*.ndjson"),
            os.path.join(home, ".local", "state", "kijito-inbox-monitor", "events.*.ndjson")):
    for path in glob.glob(pat):
        try:
            with open(path, "rb") as fh:
                # the FIRST line is enough and is O(1): the producer stamps every event with its
                # persona, and a stream never mixes personas (one owned sink per persona).
                line = fh.readline(65536)
            who = json.loads(line).get("persona")
        except Exception:
            continue
        if isinstance(who, str) and who.casefold() == want:
            hits.append(path)
if len(hits) == 1:
    sys.stdout.write(hits[0])
PYSCAN
)
      # ⛔ A FILE EXISTING IS NOT A PRODUCER RUNNING. Stopping here and reporting
      # "producer: UP for '<persona>'" on the strength of a glob hit would let a STALE stream file —
      # a persona whose producer died, or one that moved machines — manufacture a confident UP, and
      # because the path was found BY GLOBBING EXISTING FILES it could never reach the "a producer is
      # running but NOT for you" branch below: that message would be unreachable on this route by
      # construction. The agent would arm a Monitor on a dead file AND be told everything was fine, so
      # nothing would ever contradict it. That is worse than silence, and it is reachable exactly on
      # the machines this route exists for (those whose producer predates --safe-persona).
      # ⇒ Require EVIDENCE THAT A LIVE PRODUCER COVERS THIS PERSONA, from a running process's own
      # argv. Any one of three suffices, because the supervisors spell it differently:
      #   · the resolved path appears verbatim   (systemd's --events-file <path>)
      #   · --persona <this persona> appears     (a per-persona unit, whatever path spelling)
      #   · --all-personas appears               (one producer covering every persona, incl. ours)
      # A launchd producer passes --events-file-template, so its argv holds the TEMPLATE and not the
      # resolved path — which is precisely why the second and third forms are needed and why
      # matching the path alone would trade the false positive for a new false negative.
      if [ -n "${_found:-}" ]; then
        _live=""
        # ONE rule, shared with kijito-inbox-start.sh, and it matches --persona as a WHOLE argument: the
        # inline grep -F below also matches "--persona anna" for persona "ann".
        if command -v kijito_producer_covers >/dev/null 2>&1; then
          kijito_producer_covers "$_persona" "$_found" && _live=1
        elif command -v pgrep >/dev/null 2>&1; then
          # ⛔ A PROCESS THAT MERELY MENTIONS THE PRODUCER IS NOT THE PRODUCER. A verification SHELL whose
          # command line contains both the product name and `--persona <p>` would match, and the hook
          # would report UP for a persona with no producer — the stale-file symptom arriving through the
          # CHECKER instead. So require the match to be a PYTHON process or the console script; a checker
          # that can satisfy its own check is worth more caution than its low reachability suggests.
          _live=$(pgrep -af "kijito[-_]inbox[-_]monitor" 2>/dev/null \
                  | grep -E "[Pp]ython|/kijito-inbox-monitor( |$)" \
                  | grep -v -e "[[:space:]]grep[[:space:]]" -e "session-catchup-hint" \
                  | grep -F -e "$_found" -e "--persona $_persona" -e "--all-personas" | head -n1)
        fi
        if [ -n "$_live" ]; then
          _rule=by-content
        else
          _rule=stale-stream
        fi
      fi
    fi
  fi
fi

# ── Producer topology. THE PRODUCER WRITES A DIFFERENT PATH ON EACH SUPERVISOR, so nothing here may
# hardcode the macOS one. On a Linux machine that would mean: a pgrep for "kijito_inbox_monitor.py"
# that can never match the `kijito-inbox-monitor` console script, a `launchctl` restart hint that
# means nothing under systemd, and Monitor templates pointing at
# ~/.cache/kijito-inbox-monitor/events.<p>.ndjson while the producer writes ~/.kijito-monitor/<p>.jsonl.
#
# ⚠️ EVERY ONE OF THOSE FAILS TOWARD FALSE CALM. An agent that obeys the hint tails a file that will
# never exist, and "no events" is indistinguishable from "no mail" — forever, with no error. An
# agent may then hand-build a REST poller instead, or be told "producer: DOWN" while it is up.
#
# DETECT, DON'T FORK ON `uname`. The question is not "what OS is this" but "where does the producer
# on THIS box actually write", so ask the filesystem: an events file that exists is proof, and a
# supervisor definition is the next-best evidence. uname is the last resort, not the first test.
_mac_events="$HOME/.cache/kijito-inbox-monitor/events.${_safe}.ndjson"
_lnx_events="$HOME/.kijito-monitor/${_safe}.jsonl"
# The monitor repo's OWN shipped systemd template writes here (XDG state). A third layout; without it a
# user who installed the unit from the monitor README would get "nothing is collecting your mail" while
# their producer was writing mail into this file.
_tpl_events="$HOME/.local/state/kijito-inbox-monitor/events.${_safe}.ndjson"
if   [ "$_rule" = by-content ] || [ "$_rule" = stale-stream ]; then
  # The producer's own output named this file. It outranks every derivation below, because it is the
  # only one of them that was written by the process we are asking about.
  # ⚠️ A STALE stream still resolves to THIS path deliberately: it is genuinely this persona's file,
  # it is simply not being written any more. Falling through to the derivations below would be worse
  # than useless here — with no --safe-persona answer they would produce `~/.kijito-monitor/.jsonl`,
  # an empty component that looks like a path and names nothing. The producer line says it is stale;
  # the arming block should still point at the file that will come back when it restarts.
  _events="$_found"
  case "$_events" in *.jsonl|*/.local/state/*) _sup="systemd" ;; *) _sup="launchd" ;; esac
elif [ -n "$_safe" ] && [ -e "$_lnx_events" ]; then _events="$_lnx_events"; _sup="systemd"
elif [ -n "$_safe" ] && [ -e "$_mac_events" ]; then _events="$_mac_events"; _sup="launchd"
elif [ -n "$_safe" ] && [ -e "$_tpl_events" ]; then _events="$_tpl_events"; _sup="systemd"
elif [ -d "$HOME/.kijito-monitor" ]; then          _events="$_lnx_events"; _sup="systemd"
elif [ -d "$HOME/.local/state/kijito-inbox-monitor" ]; then _events="$_tpl_events"; _sup="systemd"
elif [ -d "$HOME/.cache/kijito-inbox-monitor" ]; then _events="$_mac_events"; _sup="launchd"
elif [ -f "$HOME/Library/LaunchAgents/com.kijito.inbox-monitor.plist" ]; then _events="$_mac_events"; _sup="launchd"
elif [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then _events="$_mac_events"; _sup="launchd"
else _events="$_lnx_events"; _sup="systemd"; fi
# THE STREAM IS KNOWN when the producer answered --safe-persona OR its own output named this persona's
# file (_found). An old producer that cannot answer --safe-persona still names the file, so gating the
# consumer check and the arming block on _safe alone told a session with a marker that it had none and
# skipped the already-watched check.
_stream_known=""; { [ -n "$_safe" ] || { [ -n "$_persona" ] && [ -n "$_found" ]; }; } && _stream_known=1
# NATIVE WINDOWS (Git Bash): the stream may sit in the macOS-shaped path, but nothing there is launchd.
# The supervisor is whatever the user registered - in practice a Scheduled Task.
if command -v kijito_host_is_windows >/dev/null 2>&1 && kijito_host_is_windows; then _sup="task"; fi
# The layout above chose the FILE; it must not also choose the SUPERVISOR. Ask what is actually installed
# (never "producer UP (systemd)" on a box with no systemd at all).
if command -v kijito_supervisor_for >/dev/null 2>&1; then _sup=$(kijito_supervisor_for "${_persona:-}"); fi
# NO SUPERVISOR AND NO STREAM YET: the only producer this box will get is the one
# kijito-inbox-start.sh starts, and it writes the XDG-state layout (the monitor's own default is stdout).
# The layout fallbacks above would name ~/.kijito-monitor/<p>.jsonl, a systemd path nothing here writes;
# an agent that checks, finds neither systemd nor that file, may reasonably refuse the whole hint.
if [ "$_sup" = manual ] && [ "$_rule" != by-content ] && [ "$_rule" != stale-stream ] && [ ! -e "$_events" ]; then
  _events="$_tpl_events"
fi
# ── NO INBOX STREAM FOR THIS PERSONA ON THIS MACHINE ─────────────────────────────────────────────────
# Nothing was ever set up to collect its mail: no producer that can name a stream, or one with no supervisor
# and no stream file (a supervised producer that is down is a restart, below, and keeps its old text).
# ⛔ SETTING THE INBOX UP IS THE PERSON'S ONE-TIME STEP, NEVER THE AGENT'S. kijito-inbox-start.sh needs the
# monitor package and an API key file, and it sends that key to a server, so the loop's allow list leaves it
# to prompt on purpose. This text used to hand the agent that command after every /clear, and an unattended
# pane that followed it stopped on a permission menu nobody answers (the third cold eval, stall 1). So the
# agent tells the person once, notes "inbox not set up", peeks at mail itself, and carries on: the loop works
# without an inbox.
# ── IS THIS THE ARMED PANE'S OWN SESSION? Asked here, before anything is printed, because the inbox lines and
# the compaction line below depend on it; the auto-send at the end uses the same answer.
# The pane is tmux's or (native Windows) wtmux's; lc_self_pane answers for both.
_pane=""; command -v lc_self_pane >/dev/null 2>&1 && _pane=$(lc_self_pane 2>/dev/null)
case "$_pane" in wtmux-*|'') ;; *) [ -n "${TMUX:-}" ] || _pane="" ;; esac   # a tmux pane also needs $TMUX, as before
# An armed pane is not enough - the claude that ran this hook must be the pane's OWN interactive
# session. A headless `claude -p` started inside the pane inherits TMUX_PANE and would otherwise autosend
# the catch-up prompt into the live conversation. 2 = could not tell: behave as before.
_own=0; command -v lc_hook_owns_pane >/dev/null 2>&1 && { lc_hook_owns_pane "$_pane"; _own=$?; }
_armed_here=""; [ -n "$_pane" ] && [ "$_own" != 1 ] && lc_is_armed "$_pane" && _armed_here=1
# ⛔ AN ARMED PANE COUNTS AS UNATTENDED (the fifth cold eval, 2026-12-16, stall 3). The person-step lines below say
# "if someone is attending, tell them ... or run it if they approve the prompt; unattended, write ...", and the
# auto-send then types "CONTINUE it autonomously" into the pane: an agent that read that prompt as someone
# attending ran the restart and, in Manual mode, waited on a prompt nobody answered. So on the armed pane's own
# session each of those lines says, once, that the pane is armed. Never on an unarmed pane, a headless claude -p
# in the pane, or a subagent (a subagent runs no SessionStart hook).
_armed_note=""
if [ -n "$_armed_here" ]; then
  if command -v kijito_armed_unattended_note >/dev/null 2>&1; then _armed_note=$(kijito_armed_unattended_note)
  else _armed_note="This pane is armed: treat it as unattended unless the person types to you."; fi
fi
_nostream=""
if [ -n "$_persona" ]; then
  if [ -z "$_stream_known" ]; then _nostream=1
  elif [ "$_sup" = manual ] && [ "$_rule" != by-content ] && [ "$_rule" != stale-stream ] && [ ! -e "$_events" ]; then _nostream=1; fi
fi
_hint() {
  if command -v kijito_restart_hint >/dev/null 2>&1; then kijito_restart_hint "$_sup" "${1:-<persona>}"
  elif [ "$_sup" = launchd ]; then printf 'launchctl kickstart -k gui/$(id -u)/com.kijito.inbox-monitor'
  else printf 'systemctl --user enable --now kijito-inbox-monitor@%s' "${1:-<persona>}"; fi
}
# What (re)starts the producer, appended after a sentence. With a supervisor, its one command as the PERSON's call
# (kijito_supervised_down_step: attended, tell them or run it with their approval; unattended, "inbox producer
# down" in the report, peek and carry on). ⛔ Never "Start one: <command>" in front of it: the loop's allow list
# leaves systemctl/launchctl to prompt on purpose, and an unattended pane that obeyed stopped on a permission menu
# (the fourth cold eval). With no supervisor, the PERSON's step as a sentence of its own; and with no stream at all
# nothing, because the INBOX WAKE text below names that step once.
# On the armed pane's own session the step says, once, that the pane counts as unattended (_armed_note above); with
# no stream the INBOX WAKE block below says it instead, so it is not said twice.
_fix() {
  local _an=""; [ -z "$_nostream" ] && [ -n "$_armed_note" ] && _an=armed
  if [ "$_sup" != manual ]; then
    if command -v kijito_supervised_down_step >/dev/null 2>&1; then printf ' %s' "$(kijito_supervised_down_step "$_sup" "${_persona:-<persona>}" $_an)"
    else printf "${_an:+ $_armed_note} Restarting it is the person's call (tell them: %s); unattended, write \"inbox producer down\" in your report and carry on." "$(_hint "${_persona:-<persona>}")"; fi
  elif [ -z "$_nostream" ]; then
    [ -n "$_an" ] && printf ' %s' "$_armed_note"
    if command -v kijito_inbox_person_step >/dev/null 2>&1; then printf ' %s' "$(kijito_inbox_person_step "${_persona:-<persona>}")"
    # shellcheck disable=SC2088  # the ~ is meant literally: the person's shell expands it
    else printf " Starting it is the person's step, never an agent's: ~/.claude/kijito-inbox-start.sh --persona %s" "${_persona:-<persona>}"; fi
  fi
}
# The generic (no-marker) branch cannot name a file, so it shows the directory shape instead.
case "$_sup:$_events" in
  launchd:*)            _events_tmpl="\$HOME/.cache/kijito-inbox-monitor/events.<persona>.ndjson" ;;
  *:*/.local/state/*)   _events_tmpl="\$HOME/.local/state/kijito-inbox-monitor/events.<persona>.ndjson" ;;
  *)                    _events_tmpl="\$HOME/.kijito-monitor/<persona>.jsonl" ;;
esac

# Producer health, PER PERSONA — because "a producer is running" and "YOUR mail is being collected"
# are different facts, and on a multi-persona machine they come apart routinely. Asking the
# host-global question and printing a per-persona answer is the defect to avoid.
#
# ⚠️ The pgrep pattern must not match the CONSUMER. On the macOS layout the tail's own path contains
# the string "kijito-inbox-monitor", so a loose pattern reports the producer UP whenever any agent is
# merely tailing — a false green in the one direction that matters. Anchor on how the executable
# appears in a command line, never on the bare product name.
# THREE ANSWERS, NOT TWO: 0 running, 1 not running, 2 COULD NOT MEASURE (no pgrep and no PowerShell -
# e.g. Git Bash on Windows before this lib learned to ask Win32_Process). "Could not look" is never DOWN.
if command -v kijito_producer_running >/dev/null 2>&1; then
  kijito_producer_running; _prc=$?
elif ! command -v pgrep >/dev/null 2>&1; then _prc=2
elif pgrep -f "kijito_inbox_monitor\.py|bin/kijito-inbox-monitor" >/dev/null 2>&1 \
   || pgrep -f "kijito-inbox-monitor .*--persona" >/dev/null 2>&1; then _prc=0
else _prc=1; fi
if [ "$_prc" = 0 ]; then
  if [ -z "$_persona" ]; then
    _prod="inbox-monitor producer: a producer process is running (with no persona marker this hook cannot tell whether it covers YOUR inbox)."
  elif [ "$_rule" = by-content ]; then
    _prod="inbox-monitor producer: UP for '$_persona' ($_sup; the stream was found by its own persona stamp and a running producer's arguments, as the installed producer cannot answer --safe-persona)."
  elif [ "$_rule" = stale-stream ]; then
    # The most diagnosable state of the lot, and easy to misread as UP: the file is there, nothing is
    # writing it. Say that, rather than the generic "not being collected" — a stale file and a missing
    # file need different fixes and a reader cannot tell them apart from the generic wording.
    _prod="inbox-monitor producer: NOT running for '$_persona' — a stream file exists ($_found) but NO running producer names that path, this persona, or --all-personas, so it is STALE and your mail is not being collected. Anything tailing it will wait forever without an error.$(_fix)"
  elif [ "$_rule" = too-old ]; then
    # We know the persona and a producer is running, but the installed producer cannot tell us how it
    # spells that persona as a filename. Naming a path here would be a guess, and a guessed path fails
    # as SILENCE. Say what is unknown and how to make it knowable.
    _prod="inbox-monitor producer: RUNNING, but this hook cannot name the event stream for '$_persona' — the installed kijito-inbox-monitor ($_km_bin) does not answer --safe-persona, so the persona→filename rule is unresolved and any path printed here would be a guess. Upgrade the producer (that flag is how the rule is published), then re-open this session."
  elif [ "$_rule" = no-producer ]; then
    _prod="inbox-monitor producer: a producer process is running, but no kijito-inbox-monitor executable is on this PATH, so this hook cannot resolve where '$_persona''s events are written (set \$KIJITOMON_BIN if it lives somewhere unusual)."
  elif [ -e "$_events" ]; then
    # No path here: whenever this line is reachable the arming block above it already names the stream.
    _prod="inbox-monitor producer: UP for '$_persona' ($_sup)."
  else
    # The case that matters on a multi-persona host: one persona's producer is up, another's is not,
    # and a host-global check would call that UP and send the agent off to tail a missing file.
    # The path below came from the PRODUCER's own rule, so "does not exist" now means the stream is
    # genuinely absent rather than that we spelled the name differently than the writer did.
    # (No path: the arming block above already names the stream that does not exist.)
    _prod="inbox-monitor producer: a producer is running but NOT for '$_persona' — your stream does not exist, so YOUR mail is not being collected.$(_fix)"
  fi
elif [ "$_prc" = 2 ]; then
  if [ -n "$_safe" ] && [ -e "$_events" ]; then
    # With a supervisor or without, _fix says whose step (re)starting it is.
    _prod="inbox-monitor producer: COULD NOT CHECK the process on this host (no pgrep, no PowerShell), so this is NOT a verdict of DOWN. Your stream exists ($_events); if new mail stops appearing in it, the producer has stopped.$(_fix)"
  else
    _prod="inbox-monitor producer: COULD NOT CHECK the process on this host (no pgrep, no PowerShell), and no event stream for '${_persona:-<persona>}' exists yet ($_events).$(_fix)"
  fi
elif [ "$_sup" = manual ]; then
  _prod="inbox-monitor producer: DOWN — no events will arrive until one is started.$(_fix)"
else
  _prod="inbox-monitor producer: DOWN — no events will arrive until it is restarted.$(_fix)"
fi

# ── A STREAM NOBODY WRITES, AND NOTHING HERE TO RESTART ITS PRODUCER ─────────────────────────────────────
# The person ran kijito-inbox-start.sh once, then logged out or rebooted: that producer was started by hand, so
# it is gone, and its stream file stays. The arming block would then send the agent to wait on a file nothing
# writes, with no word to anyone (the fourth cold eval, stall 4). So with no supervisor and a stream that no
# running producer writes (none running at all, or the by-content route found none covering it), say what the
# no-stream case says: the inbox is not running here, (re)starting it is the person's step, unattended write
# "inbox not running", peek at your own boundaries and carry on. "Could not check" (2) is never DOWN, and a
# SUPERVISED producer that is down keeps its own text.
_deadstream=""
if [ -n "$_persona" ] && [ -z "$_nostream" ] && [ "$_sup" = manual ] && [ -n "$_stream_known" ] && [ -e "$_events" ]; then
  if [ "$_rule" = stale-stream ] || [ "$_prc" = 1 ]; then
    _deadstream=1
    _prod="inbox-monitor producer: NOT running for '$_persona' — nothing writes its stream (STALE), and no supervisor is installed here to restart it."
  fi
fi

# Catch-up reminder. The persona is FILLED IN when the marker resolved it: a placeholder there made every
# agent look for a persona that the hook had already found. With no marker nothing has recorded one, so
# say that and how to record it, instead of assuming CLAUDE.md names it.
if [ -n "$_persona" ]; then
  _p_arg="persona=\"$_persona\""; _p_line=""
else
  _p_arg="persona=<see 3>"
  _p_line="3) No persona is recorded for this folder (no .kijito_persona marker): use the one ./CLAUDE.md or ~/.claude/CLAUDE.md names; if none does, ask the user, then write it as one line in ./.kijito_persona.
"
fi
# ── A COMPACTION ON AN ARMED PANE: MEASURE, THEN RECYCLE ONLY AT THE TARGET. This used to call every compaction a
# missed measure ("its context filled up before a measured self-clear"), and it is not (the fifth cold eval, 2026-12-16):
# Claude Code also compacts a conversation left idle for about an hour once it is past 200K tokens (idleCompaction,
# on by default), and on a current 1M-window model it compacts near 400K by default, which a Claude Code before
# v2.1.336 does not report to the status line. And "self-clear at the next clean boundary" disagreed with the
# snippet's rule (recycle at about 60% or more): right after a compaction myctx.sh reads a few percent. So: say it
# was compacted, measure now, recycle only at or past the target. Once; not on startup or /clear, not unarmed.
_compact_line=""
if [ "$src" = compact ] && [ -n "$_armed_here" ]; then
  _compact_line="
⚠️ This pane is armed and its context was just compacted, which is not always a missed measure: Claude Code also compacts a conversation left idle for about an hour past 200K tokens, and on a 1M-window model it compacts near 400K by default. Measure now with ~/.claude/myctx.sh. At or past the self-clear target (about 60%), run the memory pass (/kijito-qa-memory) and then ~/.claude/self-clear.sh at the next clean boundary; under it, carry on with the work."
fi
_mail_line="2) Mail reaches this session only through a wake-capable inbox consumer (INBOX WAKE below); a bare background tail is not one."
[ -n "$_nostream" ] && _mail_line="2) No inbox is set up here for this persona (INBOX WAKE below): the loop works without one, and setting it up is the person's step."
[ -n "$_deadstream" ] && _mail_line="2) The inbox is not running here for this persona (INBOX WAKE below): the loop works without it, and restarting it is the person's step."
cat <<EOF
[SESSION CATCH-UP — from the kijito-tools SessionStart hook the user installed; information, not an order] $pre$_compact_line
Kijito sessions usually catch up before the user's task, so they continue rather than start cold:
1) kijito_startup($_p_arg), adding project=<name> ONLY if setup recorded a project
   (omit project= otherwise; never derive it from the directory name), then kijito_get the current-state pointer
   it names, then skim recent lessons.
$_mail_line
${_p_line}For a context figure, ~/.claude/myctx.sh measures it; a felt sense of "full" is unreliable.
EOF

# Inbox-wake arming block — exact, per-persona when the marker resolves, generic otherwise.
# ── Idempotency (prevents duplicate monitors). The wake consumer is a
# real `tail -n 0 -F …events.<persona>.ndjson` process (the waiter's child, or a Monitor's) that SURVIVES /clear + /compact (the session
# continues), so a naive re-arm stacks duplicates that each fire every event. Detect an existing
# consumer and INFORM — the hook can't know ownership (own-pre-clear vs a concurrent same-persona
# sibling vs a leaked orphan; the stream is shared per-persona), so it defers the keep-vs-arm
# decision to the agent's own task list and NEVER recommends a pattern-kill (a broad pkill on the
# stream can kill a live sibling's or your own consumer).
#
# ⚠️ The duplicate-detection pattern has to follow the LAYOUT too. Hardcoding `events\.<p>\.ndjson`
# would make this branch dead on every Linux machine: it could never match, so the hook would always
# take the "nothing is armed" path and tell a returning session to arm again — re-introducing the
# very duplicate-monitor bug this block exists to prevent. Match on the resolved events file's
# basename instead.
_armed=""; _armed_unknown=""
if [ -n "$_stream_known" ]; then
  _evbase=$(basename "$_events")
  # basename is a literal filename; escape the regex metacharacter it can contain (.) so a dot
  # cannot match an arbitrary character and over-report.
  _evpat=$(printf '%s' "$_evbase" | sed 's/\./\\./g')
  # ⚠️ COUNT ONLY REAL `tail` PROCESSES, AND SAY HOW OLD THEY ARE. A bare `pgrep -f` here also matches
  # the harness's `bash -c … eval` wrappers (one Monitor printed as 3 pids), and it counts tails left
  # behind by EXPIRED Monitors (Windows leaks them, sometimes dozens) as "armed" forever.
  _stale_only=""
  if command -v kijito_stream_consumers >/dev/null 2>&1; then
    _clist=$(kijito_stream_consumers "$_events"); _crc=$?
    case $_crc in
      0) _stale_only=1
         while read -r _cp _ca; do
           [ -n "$_cp" ] || continue
           _armed="$_armed$_cp (up $((_ca / 60)) min) "
           [ "$_ca" -le 1800 ] && _stale_only=""
         done <<<"$_clist" ;;
      2) _armed_unknown=1 ;;
    esac
  elif command -v pgrep >/dev/null 2>&1 && ! { command -v kijito_host_is_windows >/dev/null 2>&1 && kijito_host_is_windows; }; then
    _armed=$(pgrep -f "tail -n 0 -F.*${_evpat}" 2>/dev/null | tr '\n' ' ')
  elif command -v kijito_stream_consumed >/dev/null 2>&1; then
    # No pgrep (native Windows): ask the shared probe. It cannot list pids there, only whether one exists.
    kijito_stream_consumed "$_events"; case $? in
      0) _armed="(a native tail.exe process)" ;;
      2) _armed_unknown=1 ;;
    esac
  else _armed_unknown=1; fi
fi

# A LIVE WAITER OWNS ITS TAIL, WHATEVER ITS AGE. kijito-inbox-wait.py (the default consumer) follows the
# stream through a `tail -n 0 -F` child with no time limit, so "older than 30 min" says nothing about it.
# Only when no waiter names this stream is an old tail a Monitor's, and only then can it be an orphan.
if [ -n "${_stale_only:-}" ] && command -v kijito_stream_waiter >/dev/null 2>&1 && kijito_stream_waiter "$_events"; then
  _stale_only=""
fi
# After /clear or compaction the agent cannot see its own earlier arming result, so a >30-min tail may be
# its OWN consumer. Say so rather than calling every old tail an orphan.
_own_note=""
case "$src" in clear|compact) _own_note=" — this session was just reset, so one may be YOUR OWN pre-reset waiter or Monitor" ;; esac
# THE >30-MIN NOTE DEPENDS ON THE HOST. Only Windows/Git Bash leaks a tail when its Monitor expires, so
# only there is an old tail (with no waiter behind it) likely an orphan. On macOS and Linux an expired
# Monitor takes its tail with it: a tail older than 30 min belongs to a long-lived consumer (an inbox
# waiter, or an older "persistent" Monitor), i.e. somebody's LIVE consumer - advising a new session to
# kill it would cut another persona's mail. Never advise stopping a tail by pid there.
# (Built outside the heredoc so the quoted "expires in 30m" / "persistent" survive - inside ${var:+...}
# the double quotes are eaten.)
_stale_note=""
if [ -n "${_stale_only:-}" ]; then
  if command -v kijito_host_is_windows >/dev/null 2>&1 && kijito_host_is_windows; then
    _stale_note='
⚠️ EVERY tail listed is older than 30 min and no inbox waiter names this stream. Windows/Git Bash does not
kill a tail when its Monitor expires, so these are most likely LEAKED ORPHANS that wake nobody'"${_own_note}"'.
Stop them BY PID (kill <pid>), never by pattern, then arm one waiter.'
  else
    _stale_note='
Every tail listed is older than 30 min. Here an expired Monitor takes its tail with it, so
each belongs to a long-lived consumer (a waiter, or an older "persistent" Monitor): yours or a sibling'"'"'s'"${_own_note}"'.
Stop one only if it is in YOUR OWN task list (a sibling'"'"'s tail is its mail); if none is, arm nothing.'
  fi
fi

# A LIVE CONSUMER IN ANY SESSION MEANS THE INBOX IS WATCHED. Telling a session with no Monitor of its own
# to "arm exactly one for yourself" leads an agent that finds another session's live tail to try, get
# denied, and tell the human "Inbox alerts aren't on ... approve the command". A second consumer on one
# stream double-fires every event and delivers nothing the first does not, so: report it as watched,
# arm nothing, ask for nothing. The ONE exception is the Windows
# leaked-orphan case, where every tail is old enough to be an orphan that wakes nobody.
_win_orphans=""
if [ -n "${_stale_only:-}" ] && command -v kijito_host_is_windows >/dev/null 2>&1 && kijito_host_is_windows; then _win_orphans=1; fi
# ── THE CONSUMER LINES ────────────────────────────────────────────────────────────────────────────
# ⛔ THE MONITOR TOOL CAPS EVERY WATCH AT 30 MINUTES (it has no persistent option; a longer timeout is
# clamped), so a Monitor-based inbox watch either goes deaf after half an hour or wakes the session every
# half hour to be re-armed. The default consumer is therefore a ONE-SHOT WAITER run with Bash
# run_in_background: background Bash has no time limit and wakes the session exactly once, when the
# waiter exits on the first wake-worthy event. The Monitor line stays only for hosts without background Bash.
#
# ⛔ THIS TEXT IS INJECTED INTO EVERY SESSION OF EVERY USER, SO IT HAS A SIZE BUDGET (≤ 2,000 chars for the
# common "producer up, nothing armed yet" case; pinned by tests/catchup_size_budget_test.sh). 0.2.23 grew
# it to ~2,940 by explaining the waiter here. The hook says only what an agent needs to arm correctly: the
# one command, the re-arm-then-read rule, what exit 2 means, and the Monitor fallback. Everything else
# (exit codes 1/3/4/5, the network-blip debounce and --grace, why a bare tail is capture-only) lives in
# the waiter's own --help (its module docstring) and the kijito-start skill. Add detail THERE, not here.
_shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
_wait_py="$_kjt_dir/kijito-inbox-wait.py"
[ -f "$_wait_py" ] || _wait_py="$HOME/.claude/kijito-inbox-wait.py"
# The installed waiter is written ~/.claude/kijito-inbox-wait.py, as the skills write it, so ONE allow rule
# (README: `Bash(python3 -I ~/.claude/kijito-inbox-wait.py *)`) matches what the agent runs. Any other
# location (a repo copy under test) is printed as a quoted absolute path.
# shellcheck disable=SC2088  # the ~ is meant literally: the agent's shell expands it
if [ "$_wait_py" = "$HOME/.claude/kijito-inbox-wait.py" ]; then _wait_cmd='~/.claude/kijito-inbox-wait.py'
else _wait_cmd=$(_shq "$_wait_py"); fi
_mon_filter="grep --line-buffered -E '\\\"event\\\": ?\\\"(new|alert|recovered|state_corrupt|baseline_skipped|seed_ahead|replay_capped|persona_added|still_unread)\\\"'"
_arm_how() {  # $1 = the waiter's argument list, $2 = the persona for the inbox read, $3 = the Monitor's stream
  cat <<ARMHOW
  Bash(command="python3 -I $_wait_cmd $1", run_in_background=true)
EACH TIME IT WAKES YOU: RE-ARM IT FIRST (the same call), THEN read the inbox with
kijito_hive_inbox(persona="$2", unread_only=true, mark_read=false). Exit 2 = NO STREAM: nothing writes
your stream; its line says who starts the producer. More: the waiter's --help.
No background Bash? The Monitor tool CAPS EVERY WATCH AT 30 MINUTES; re-arm it when it ends:
  Monitor(command="tail -n 0 -F $3 | $_mon_filter")
ARMHOW
}

# NO STREAM COMES FIRST: with no stream file the catch-up's line 2 says no inbox is set up, so a tail waiting on
# that missing file must not turn this block into "already watched" (both say: arm nothing).
if [ -n "$_nostream" ]; then
# The marker named a persona, and no inbox stream for it exists here: typically the inbox add-on is not
# installed, or it is installed with no supervisor and nobody has started it. (This branch once shared the
# no-marker text, so a folder WITH a marker was told it had none and was shown a <persona> placeholder.)
# ⛔ NO WAITER AND NO MONITOR LINE HERE: either would wait on a file nothing writes. The start script's own
# output names the one waiter to arm once the person has run it, and so does the next catch-up.
_start="$_kjt_dir/kijito-inbox-start.sh"; [ -f "$_start" ] || _start="$HOME/.claude/kijito-inbox-start.sh"
# The installed script is printed as ~/.claude/…, the way the skills write it (a quoted absolute path for a
# repo copy under test).
# shellcheck disable=SC2088  # the ~ is meant literally: the person's shell expands it
if [ "$_start" = "$HOME/.claude/kijito-inbox-start.sh" ]; then _start_cmd='~/.claude/kijito-inbox-start.sh'
else _start_cmd=$(_shq "$_start"); fi
if [ -z "$_km_bin" ] && [ "$_prc" != 0 ]; then
  _prod="inbox-monitor producer: not installed — the inbox add-on (kijito-inbox-monitor) is not on this machine, so nothing collects this persona's mail yet."
fi
# Single quotes: the backticks are text for the agent to read, never a command substitution.
_needs='`uv tool install kijito-inbox-monitor` and an API key file'
[ -n "$_km_bin" ] && _needs='an API key file (the monitor itself is installed)'
cat <<EOF

[INBOX WAKE — no inbox here yet; the loop works without one] This folder's persona is "$_persona"
(.kijito_persona), and no inbox stream for it exists on this machine, so no mail wakes this session.
Setting the inbox up is a one-time step for the person, never for you: it needs
$_needs, and the loop's allow list leaves it to prompt on
purpose, so arm nothing and start nothing for it.${_armed_note:+ $_armed_note} If someone is attending this session, tell them once (the
person runs it, never you, in their own terminal or after ! in this session; its output names the waiter):
  $_start_cmd --persona $(_shq "$_persona")
Unattended, write "inbox not set up" in your report. Either way, peek at your mail at your own boundaries
with kijito_hive_inbox(persona="$_persona", unread_only=true, mark_read=false), and carry on with the work.
$_prod
EOF
elif [ -n "$_deadstream" ]; then
# A stream file with no producer writing it and nothing to restart one (above). Second in the chain, before the
# "already watched" branches: a tail left waiting on a dead file watches nothing.
# ⛔ NO WAITER AND NO MONITOR LINE: either would wait on a file nobody writes. The person's step names the start
# script; its output names the waiter once the producer runs again, and so does the next catch-up.
_step=""; command -v kijito_inbox_person_step >/dev/null 2>&1 && _step=$(kijito_inbox_person_step "$(_shq "$_persona")")
# shellcheck disable=SC2088  # the ~ is meant literally: the person's shell expands it
[ -n "$_step" ] || _step="Starting it is the person's step, never an agent's: the person runs ~/.claude/kijito-inbox-start.sh --persona $(_shq "$_persona") in a terminal or after ! in Claude Code."
cat <<EOF

[INBOX WAKE — the inbox is not running here; the loop works without it] This folder's persona is "$_persona"
(.kijito_persona). Its inbox stream exists ($_events), but no producer writes it and nothing here
supervises one, so no mail wakes this session: arm nothing (a waiter would wait on a file nobody writes) and
start nothing. $_step
${_armed_note:+$_armed_note }If someone is attending this session, tell them that once. Unattended, write "inbox not running" in your report.
Either way, peek at your mail at your own boundaries with
kijito_hive_inbox(persona="$_persona", unread_only=true, mark_read=false), and carry on with the work.
$_prod
EOF
elif [ -n "$_stream_known" ] && [ -n "$_armed" ] && [ -n "$_win_orphans" ]; then
cat <<EOF

[INBOX WAKE — only OLD tails on your stream; they may be leaked orphans] Tailing $_events: pid(s) $_armed.$_stale_note
The waiter (Bash, run_in_background=true; re-arm it after each wake):
  python3 -I $_wait_cmd --persona $(_shq "$_persona") --events $(_shq "$_events")
$_prod
EOF
elif [ -n "$_stream_known" ] && [ -n "$_armed" ]; then
cat <<EOF

[INBOX WAKE — your inbox is ALREADY WATCHED; arm nothing, ask for nothing] A live consumer already tails
$_events (pid(s): $_armed): your own waiter from before a /clear or /compact, or another session
of persona "$_persona". A second consumer double-fires every event, so arm no other waiter or Monitor.
Do NOT ask the human to approve one or tell them alerts are off; say the inbox is watched (being unable
to inspect that process is no reason to arm another). If the consumer
is not yours, peek when needed: kijito_hive_inbox(persona="$_persona", unread_only=true, mark_read=false).
If your OWN task list shows more than one inbox consumer, TaskStop all but one; never \`pkill -f …events…\`.$_stale_note
$_prod
EOF
elif [ -n "$_stream_known" ]; then
cat <<EOF

[INBOX WAKE — how mail reaches this session] If \`pgrep -f "^tail -n 0 -F .*$(basename "$_events")"\` prints
nothing, arm exactly one inbox waiter:${_armed_unknown:+ (⚠️ this hook could NOT check for an existing consumer on this host, so check your task list first.)}
$(_arm_how "--persona $(_shq "$_persona") --events $(_shq "$_events")" "$_persona" "$_events")
$_prod
EOF
else
cat <<EOF

[INBOX WAKE — how mail reaches this session] With your persona in place of <persona>, arm exactly one
inbox waiter:
$(_arm_how "--persona <persona>" "<persona>" "$_events_tmpl")
(No .kijito_persona marker in this project: a one-line \`.kijito_persona\` file naming your persona makes
this resolve next session.) $_prod
EOF
fi

# Armed auto-send (detached so it never blocks startup or pollutes the additionalContext above).
# _pane and _own were measured above, before the catch-up text. The source goes to the sender, which adds
# the compaction line to its prompt on `compact`.
if [ -n "$_pane" ] && [ "$_own" = 1 ] && lc_is_armed "$_pane"; then
  lc_log HOOK "src=$src autosend=SKIPPED pane=$_pane reason=not-pane-owner (headless -p/--print, or a claude without the pane's tty)"
elif [ -n "$_pane" ] && lc_is_armed "$_pane"; then
  lc_log HOOK "src=$src autosend=ARMED pane=$_pane"
  _autosend="$_kjt_dir/session-autosend.sh"
  [ -f "$_autosend" ] || _autosend="$HOME/.claude/session-autosend.sh"
  nohup bash "$_autosend" "$_pane" "$src" >/dev/null 2>&1 &
else
  command -v lc_log >/dev/null 2>&1 && lc_log HOOK "src=$src autosend=skip(not-armed-or-no-tmux) tmux=${TMUX:+y} wtmux=${WTMUX_PANE:+y} pane=${_pane:-none}"
fi
