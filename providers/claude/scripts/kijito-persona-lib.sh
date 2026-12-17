#!/usr/bin/env bash
# ONE place that turns a project directory into a persona NAME. Sourced, never executed.
#
# WHY THIS FILE EXISTS. Copies drift, in two ways: a hook and the producer can disagree about how a
# persona name becomes a FILENAME, and a hook can mangle the NAME itself before any of that
# (`tr -d '[:space:]'` deletes interior spaces, so `name (purpose)` becomes `name(purpose)`). The
# filename half is owned by the producer and published as `kijito-inbox-monitor --safe-persona`.
# This file owns the other half — reading the marker — so that the status line, the hook, and
# anything added later cannot drift apart.
#
# ⛔ THE RULE, AND IT IS THE WHOLE FILE: A MARKER'S PAYLOAD IS ITS FIRST LINE WITH THE ENDS TRIMMED.
# Anything stricter silently RENAMES the user's persona, and the rename is invisible — it surfaces
# later as "your mail is not being collected", pointing at a file nobody writes.

# kijito_persona_from_marker [dir ...] -> prints the persona, or nothing.
# Searches the given directories in order; defaults to $CLAUDE_PROJECT_DIR then $PWD.
kijito_persona_from_marker() {
  local d p
  if [ "$#" -eq 0 ]; then set -- "${CLAUDE_PROJECT_DIR:-}" "$PWD"; fi
  for d in "$@"; do
    [ -n "$d" ] || continue
    [ -f "$d/.kijito_persona" ] || continue
    # first line, CR/LF stripped — NOT all whitespace (see the rule above)
    p=$(head -n1 "$d/.kijito_persona" 2>/dev/null | tr -d '\r\n')
    p="${p#"${p%%[![:space:]]*}"}"   # leading blanks
    p="${p%"${p##*[![:space:]]}"}"   # trailing blanks
    if [ -n "$p" ]; then printf '%s' "$p"; return 0; fi
  done
  return 1
}

# kijito_truncate <string> <max> -> prints the string, ellipsised if longer than max.
# A status line shares a terminal with everything else, so a long persona must not push the context
# figure off the edge — the figure is the thing the user was watching before the persona existed.
kijito_truncate() {
  local s=$1 max=$2
  if [ "${#s}" -le "$max" ]; then printf '%s' "$s"; return 0; fi
  [ "$max" -le 1 ] && { printf '%s' "${s:0:$max}"; return 0; }
  printf '%s…' "${s:0:$((max-1))}"
}

# kijito_stream_for_persona <persona> -> prints the producer's event-stream path for it, or nothing.
# TWO NON-GUESSING ROUTES, in order (shared here so the heartbeat watchdog and the self-test cannot
# drift apart):
#   1. ask the producer: `kijito-inbox-monitor --safe-persona` publishes the persona->filename rule;
#   2. read the streams: the producer stamps every event with the persona it was written for, so the
#      file itself says whose mail it holds — works on a machine whose producer predates --safe-persona.
kijito_stream_for_persona() {
  local want=${1:-} km="" c safe="" cand
  [ -n "$want" ] || return 1
  for c in "${KIJITOMON_BIN:-}" "$(command -v kijito-inbox-monitor 2>/dev/null)" \
           "$HOME/.local/bin/kijito-inbox-monitor" "/usr/local/bin/kijito-inbox-monitor"; do
    if [ -n "$c" ] && [ -x "$c" ]; then km=$c; break; fi
  done
  [ -n "$km" ] && safe=$("$km" --safe-persona "$want" 2>/dev/null)
  if [ -n "$safe" ]; then
    # THREE layouts: the classic systemd units (~/.kijito-monitor), the launchd plist, and the monitor's
    # own shipped systemd template (~/.local/state, XDG state). Missing the last one would leave a Linux
    # user who installed the unit from the monitor repo with a stream nothing here would find.
    for cand in "$HOME/.kijito-monitor/$safe.jsonl" "$HOME/.cache/kijito-inbox-monitor/events.$safe.ndjson" \
                "$HOME/.local/state/kijito-inbox-monitor/events.$safe.ndjson"; do
      [ -e "$cand" ] && { printf '%s' "$cand"; return 0; }
    done
  fi
  command -v python3 >/dev/null 2>&1 || return 1
  cand=$(KJ_WANT="$want" python3 - <<'PYSCAN' 2>/dev/null
import glob, json, os, sys
want = os.environ["KJ_WANT"].casefold(); home = os.path.expanduser("~"); hits = []
for pat in (os.path.join(home, ".kijito-monitor", "*.jsonl"),
            os.path.join(home, ".cache", "kijito-inbox-monitor", "events.*.ndjson"),
            os.path.join(home, ".local", "state", "kijito-inbox-monitor", "events.*.ndjson")):
    for path in glob.glob(pat):
        try:
            with open(path, "rb") as fh:
                who = json.loads(fh.readline(65536)).get("persona")
        except Exception:
            continue
        if isinstance(who, str) and who.casefold() == want:
            hits.append(path)
if len(hits) == 1:
    sys.stdout.write(hits[0])
PYSCAN
)
  [ -n "$cand" ] && { printf '%s' "$cand"; return 0; }
  return 1
}

# kijito_unread_for_persona <persona> -> prints the persona's unread count, or nothing.
# The producer (kijito-inbox-monitor >= 0.5.7) writes `unread` into the persona's STATE file on every poll
# that had a count, and omits it when it had none. Nothing is printed unless a FRESH state file for this
# persona holds one: a stale or missing figure is a confident wrong number on a pane, which is worse than none.
# ⛔ THE FILE IS FOUND BY WHAT IT SAYS, NOT BY ITS NAME. Re-deriving the persona->filename rule here would be
# another copy of it to drift; every state file records its own watched persona in `identity`, so one
# jq pass over the known layouts asks the files instead. Newest first, and the NEWEST match decides: if it
# holds no count (unknown), an older file's figure must not stand in for it.
kijito_unread_for_persona() {
  local want=${1:-} f n files=()
  [ -n "$want" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  # rewritten every poll, so anything older than 10 min is a producer that has stopped writing it
  while IFS= read -r f; do [ -n "$f" ] && files+=("$f"); done < <(
    find "$HOME/.kijito-monitor" "$HOME/.cache/kijito-inbox-monitor" "$HOME/.local/state/kijito-inbox-monitor" \
         -maxdepth 1 -type f \( -name '*.state' -o -name 'hive.*.json' -o -name 'state.*.json' \) -mmin -10 \
         2>/dev/null)
  [ "${#files[@]}" -gt 0 ] || return 1
  # shellcheck disable=SC2012  # the paths come from find above; ls is only ordering them by mtime
  n=$(ls -t "${files[@]}" 2>/dev/null | tr '\n' '\0' | xargs -0 jq -rn --arg w "$(printf '%s' "$want" | tr '[:upper:]' '[:lower:]')" '
        first(inputs | select((try (.identity[4] | map(select(.[0] == "persona")) | .[0][1] | ascii_downcase)
                               catch null) == $w)) | .unread // empty' 2>/dev/null)
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$n"
}

# ── NATIVE WINDOWS (Git Bash / MSYS / Cygwin). On a real Windows 11 machine, Git Bash has no `pgrep`,
# and MSYS `ps` cannot see native Windows processes at all, so a naive process probe answers
# "not running" — the hook would say "producer: DOWN" beside a producer that is delivering mail, and
# suggest launchctl/systemctl, neither of which exists there. ⛔ THE FIX IS A THIRD ANSWER, NOT A
# GUESS: when a host gives us no way to look, the probes return 2 = COULD NOT MEASURE, and callers must
# say so instead of reporting DOWN. On Windows we ask the OS itself (Win32_Process via PowerShell).
kijito_host_is_windows() {
  case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; esac
  return 1
}

# _kijito_win_count <Where-Object filter> -> prints how many native Windows processes match; returns 2
# (and prints nothing) when PowerShell is absent or its answer is not a number.
# ⛔ THE FILTER IS CODE: never interpolate a caller-supplied value into it (a persona from a cloned repo's
# .kijito_persona interpolated into `-like '*--persona $p*'` lets `x' -or (iwr …|iex) -or 'y` run inside
# Where-Object). Pass the value in $KIJITO_PS_ARG and read it as $env:KIJITO_PS_ARG -
# PowerShell then treats it as data, and [regex]::Escape / .Contains keep it literal.
_kijito_win_count() {
  local psh n
  psh=$(command -v powershell.exe 2>/dev/null || command -v powershell 2>/dev/null \
        || command -v pwsh 2>/dev/null) || return 2
  n=$("$psh" -NoProfile -NonInteractive -Command \
      "@(Get-CimInstance Win32_Process | Where-Object { $1 }).Count" 2>/dev/null | tr -d '\r[:space:]')
  case "$n" in ''|*[!0-9]*) return 2 ;; esac
  printf '%s' "$n"
}

# kijito_producer_running -> 0 a producer process is running on this host, 1 none is, 2 COULD NOT MEASURE.
# ⚠️ The pattern must not match a CONSUMER: a tail's own argv can contain "kijito-inbox-monitor" (the
# macOS stream path does), so anchor on how the EXECUTABLE appears, and on Windows also exclude the
# shells and tools whose command lines merely mention it (including the PowerShell asking the question).
kijito_producer_running() {
  local n
  if kijito_host_is_windows; then
    n=$(_kijito_win_count '$_.CommandLine -match "kijito_inbox_monitor\.py|kijito-inbox-monitor\.exe|bin[\\/]kijito-inbox-monitor" -and @("tail.exe","grep.exe","bash.exe","sh.exe","powershell.exe","pwsh.exe") -notcontains $_.Name') || return 2
    [ "$n" -gt 0 ] && return 0
    return 1
  fi
  command -v pgrep >/dev/null 2>&1 || return 2
  pgrep -f "kijito_inbox_monitor\.py|bin/kijito-inbox-monitor" >/dev/null 2>&1 && return 0
  pgrep -f "kijito-inbox-monitor .*--persona" >/dev/null 2>&1 && return 0
  return 1
}

# kijito_inbox_person_step <persona> -> the one sentence that names kijito-inbox-start.sh, always as the PERSON's
# step. ⛔ AN AGENT NEVER RUNS IT. It sends the person's API key to a server and leaves a producer running, so the
# self-clear loop's allow list leaves it to prompt on purpose, and an unattended pane told to run it stops on a
# permission menu nobody answers (the third cold eval, 2026-12-16, stall 1). Every agent-facing text that names
# the command says the same (pinned by tests/loop_permissions_test.sh, part F); text with no supervisor to offer
# prints this sentence rather than putting "Start it:" or "Run:" in front of the command.
kijito_inbox_person_step() {
  printf "Starting it is the person's step, never an agent's (it sends their API key to a server): the person runs ~/.claude/kijito-inbox-start.sh --persona %s in a terminal or after ! in Claude Code. That producer stops at logout or reboot (see the monitor README)." "${1:-<persona>}"
}

# kijito_restart_hint <launchd|systemd|task|manual> [persona] -> the command that (re)starts a producer there;
# for manual (no supervisor) the person's step above, a whole sentence, so print it without a lead-in.
kijito_restart_hint() {
  case "${1:-}" in
    launchd) printf 'launchctl kickstart -k gui/$(id -u)/com.kijito.inbox-monitor' ;;
    # Windows: MANUAL start first: these hosts are often personal PCs whose owners want the
    # monitor started by hand. A Scheduled Task is the opt-in autostart, never the default suggestion.
    task)    printf 'start it by hand from a normal (non-sandboxed) shell: kijito-inbox-monitor --persona %s  (or your supervisor script); if you opted into autostart, run its Scheduled Task instead: schtasks /Run /TN "<task name>"' "${2:-<persona>}" ;;
    # No supervisor on this host: the one-command start, which is the PERSON's (see kijito_inbox_person_step).
    manual)  kijito_inbox_person_step "${2:-<persona>}" ;;
    *)       printf 'systemctl --user enable --now kijito-inbox-monitor@%s' "${2:-<persona>}" ;;
  esac
}

# kijito_armed_unattended_note -> the one sentence that tells an ARMED pane's own session it counts as unattended.
# ⛔ The person-step lines below say "if someone is attending ...; unattended, ...", and an armed pane is driven by
# its own catch-up prompt ("CONTINUE it autonomously"), which an agent can read as someone attending: it then ran
# the restart and, in Manual mode, waited on a prompt nobody answered (the fifth cold eval, 2026-12-16, stall 3).
# The SessionStart hook and the inbox waiter add this sentence where they can tell the pane is armed.
kijito_armed_unattended_note() {
  printf '%s' "This pane is armed: treat it as unattended unless the person types to you."
}

# kijito_supervised_down_step <launchd|systemd|task> <persona> -> what an agent does about a SUPERVISED producer
# that is down: restarting it is the PERSON's call. ⛔ The self-clear loop's allow list leaves `systemctl --user …`
# and `launchctl kickstart …` to prompt on purpose, so an unattended pane told to "restart THAT" stopped on a
# permission menu nobody answers (the fourth cold eval, 2026-12-16; plan C left it). Attended: tell the person the
# one command, or run it if they approve the prompt. Unattended: "inbox producer down" in the report, and do not
# run it. Either way: peek at the mail at your own boundaries and carry on. Pinned by tests/loop_permissions_test.sh.
# A third argument "armed" (the caller knows this is the armed pane's own session) puts kijito_armed_unattended_note
# in front: an armed pane counts as unattended unless the person types to it (the fifth cold eval, stall 3).
kijito_supervised_down_step() {
  local p=${2:-<persona>}
  [ "${3:-}" = armed ] && printf '%s ' "$(kijito_armed_unattended_note)"
  printf '%s' "Restarting it is the person's call: if someone is attending, tell them the one command ($(kijito_restart_hint "${1:-systemd}" "$p")), or run it if they approve the prompt; unattended, write \"inbox producer down\" in your report and do not run it (the loop's allow list leaves it to prompt on purpose). Either way, peek at your mail at your own boundaries with kijito_hive_inbox(persona=\"$p\", unread_only=true, mark_read=false), and carry on."
}

# kijito_stream_recent <stream-path> -> 0 the stream file was written in the last KIJITO_PRODUCER_QUIET_MIN minutes,
# 1 it was not (or does not exist). THE SECOND HALF OF "NOTHING WRITES THIS STREAM": an empty answer from
# kijito_producer_covers (1) is not proof of a dead producer wherever this process cannot see the producer's process
# (Claude Code's Linux Bash sandbox, a PID namespace, hidepid, a container with the stream bind-mounted from the
# host); review 1 of plan E (2026-12-17, H1) found the waiter then refusing a healthy inbox. Every producer this
# package starts or documents writes a heartbeat into its stream: the systemd unit every 900 s
# (kijito-inbox-monitor@.service.template), the launchd job and kijito-inbox-start.sh every 120 s
# (com.kijito.inbox-monitor.plist.template, kijito-inbox-start.sh), so a live one touches the file at least every
# 15 minutes. 30 = twice the slowest. The waiter (kijito-inbox-wait.py, PRODUCER_QUIET_SECONDS) and the self-test's
# producer hop refuse only when BOTH say so: no producer visible AND a stream quiet past this.
KIJITO_PRODUCER_QUIET_MIN=30
kijito_stream_recent() {
  [ -n "${1:-}" ] && [ -e "$1" ] && [ -n "$(find "$1" -mmin "-${KIJITO_PRODUCER_QUIET_MIN}" 2>/dev/null)" ]
}

# kijito_producer_covers <persona> [stream-path] -> 0 a RUNNING producer covers this persona, 1 none does,
# 2 COULD NOT MEASURE. Evidence comes only from a live process's own argv - any one of: the resolved stream
# path verbatim (systemd's --events-file), `--persona <p>` as a whole argument (a per-persona unit), or
# `--all-personas` (one producer for every persona; launchd passes a TEMPLATE, not the path).
# ⛔ A STREAM FILE IS NOT A PRODUCER. Taking "written in the last 10 min" as proof lets a producer that
# has just died block its own restart for 10 minutes; the SessionStart hook follows the same rule.
# ⛔ And a process that merely MENTIONS the
# producer (a grep, a checker shell) is not the producer: only a python process or the console script.
kijito_producer_covers() {
  local p=${1:-} ev=${2:-} line n
  [ -n "$p" ] || return 1
  if kijito_host_is_windows; then
    # --persona as a WHOLE argument ('*--persona ann*' would also match 'anna'), optionally quoted.
    n=$(KIJITO_PS_ARG="$p" _kijito_win_count "\$_.CommandLine -match 'kijito_inbox_monitor\.py|kijito-inbox-monitor\.exe|bin[\\/]kijito-inbox-monitor' -and @('tail.exe','grep.exe','bash.exe','sh.exe','powershell.exe','pwsh.exe') -notcontains \$_.Name -and (\$_.CommandLine -match ('--persona[\s=]+\"?' + [regex]::Escape(\$env:KIJITO_PS_ARG) + '\"?(\s|\$)') -or \$_.CommandLine -like '*--all-personas*')") || return 2
    [ "$n" -gt 0 ] && return 0
    return 1
  fi
  command -v pgrep >/dev/null 2>&1 || return 2
  # ⚠️ NOT `pgrep -af`: macOS pgrep has no -a (usage `pgrep [-Lfilnoqvx]`), so it prints nothing and
  # every macOS host would answer "not covered" - inbox-start would then start a DUPLICATE producer on
  # each run. Take the
  # pids from `pgrep -f` and read each argv with `ps -o command=`, which both platforms support.
  local pid
  while IFS= read -r line; do
    case "$line" in *[Pp]ython*|*/kijito-inbox-monitor\ *|*/kijito-inbox-monitor) ;; *) continue ;; esac
    case "$line" in *" grep "*|*session-catchup-hint*|*kijito-inbox-start*) continue ;; esac
    # whole-argument match: "--persona ann" must not match "--persona anna"
    case "$line " in *" --persona $p "*|*" --persona=$p "*|*" --all-personas "*) return 0 ;; esac
    [ -n "$ev" ] && case "$line " in *" $ev "*) return 0 ;; esac
    # A producer started with NO --persona watches every persona IN ITS ACCOUNT (the launchd job passes
    # only --events-file-template). Its argv cannot say which account, so it covers THIS persona only when
    # this persona's stream lives where it writes: the stream's directory is in its argv. Without that
    # constraint a shared all-persona producer would "cover" any name at all, and inbox-start would skip
    # starting one.
    if [ -n "$ev" ]; then
      case "$line " in *" --persona "*|*" --persona="*) ;; *" $(dirname "$ev")/"*) return 0 ;; esac
    fi
  done < <(for pid in $(pgrep -f "kijito[-_]inbox[-_]monitor" 2>/dev/null); do
             line=$(ps -o command= -p "$pid" 2>/dev/null) && [ -n "$line" ] && printf '%s %s\n' "$pid" "$line"
           done)
  return 1
}

# kijito_supervisor_for <persona> -> prints task | systemd | launchd | manual: the supervisor that is
# ACTUALLY present for the inbox producer on this host.
# ⚠️ WHY: guessing the supervisor from which stream PATH exists reports a producer started by hand on
# a box with no systemd as "UP (systemd)" and offers a systemctl restart line that cannot work, or
# offers launchctl on Linux. The question is
# not "which layout is this file in" but "what would restart it here", and only the supervisors can say.
kijito_supervisor_for() {
  local p=${1:-}
  if kijito_host_is_windows; then echo task; return 0; fi
  # systemd: a kijito-inbox-monitor USER unit (per-persona instance or the template) is installed. A box
  # with no systemd, or no user bus (containers), answers nothing here and falls through.
  if command -v systemctl >/dev/null 2>&1 \
     && [ -n "$(systemctl --user list-unit-files 'kijito-inbox-monitor*' --no-legend 2>/dev/null)" ]; then
    echo systemd; return 0
  fi
  if [ "$(uname -s 2>/dev/null)" = Darwin ] \
     && { [ -f "$HOME/Library/LaunchAgents/com.kijito.inbox-monitor.plist" ] \
          || launchctl list com.kijito.inbox-monitor >/dev/null 2>&1; }; then
    echo launchd; return 0
  fi
  echo manual
}

# kijito_stream_consumed <stream-path> -> 0 if a wake-capable consumer (`tail -n 0 -F …`) reads it,
# 1 if none does, 2 COULD NOT MEASURE (no way to list processes on this host). `if kijito_stream_consumed`
# treats 2 as "not consumed", exactly as before; callers that can say "unknown" should test for 2.
# ⚠️ ANCHOR ON WHAT THE PROCESS *IS*. An unanchored pgrep on the events path SELF-MATCHES the producer
# (its own argv contains that path), and the harness's `bash -c … eval` wrappers carry the same argv —
# armed-looking and deaf. Only a process whose comm is `tail` counts.
kijito_stream_consumed() {
  local s=${1:-} p b n
  [ -n "$s" ] || return 1
  b=$(basename "$s")
  if kijito_host_is_windows; then
    # Only tail.exe counts (the same anchor as below); its command line must carry the follow flags and
    # this stream's basename. A basename is a literal, so match it with -like, never as a regex.
    n=$(KIJITO_PS_ARG="$b" _kijito_win_count "\$_.Name -eq 'tail.exe' -and \$_.CommandLine -match '-n\s+0\s+-F' -and \$_.CommandLine.Contains(\$env:KIJITO_PS_ARG)") || return 2
    [ "$n" -gt 0 ] && return 0
    return 1
  fi
  command -v pgrep >/dev/null 2>&1 || return 2
  for p in $(pgrep -f "tail -n 0 -F.*$b" 2>/dev/null); do
    [ "$(ps -o comm= -p "$p" 2>/dev/null)" = tail ] && return 0
  done
  return 1
}

# _kijito_etime_secs <[[dd-]hh:]mm:ss> -> seconds. `ps -o etime=` is the one age column Linux and
# macOS both have (macOS ps has no `etimes`).
_kijito_etime_secs() {
  local t=${1//[[:space:]]/} d=0 h=0 m=0 s=0
  case "$t" in *-*) d=${t%%-*}; t=${t#*-} ;; esac
  IFS=: read -r a b c <<<"$t"
  if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c; else m=$a; s=${b:-0}; fi
  echo $(( 10#$d*86400 + 10#$h*3600 + 10#$m*60 + 10#$s ))
}

# kijito_stream_consumers <stream-path> -> prints one "<pid> <age-seconds>" line per wake-capable
# consumer (same anchor as kijito_stream_consumed: only a real `tail` counts). Returns 0 if any, 1 if
# none, 2 COULD NOT MEASURE.
# ⚠️ WHY THE AGE: a consumer's EXISTENCE does not prove it can wake anyone. The Claude Code Monitor
# tool caps a watch at 30 min, and on Windows/Git Bash an expired Monitor LEAKS its
# tail (dozens of live orphans can pile up) — so "a tail exists" would read as "armed"
# forever. Callers compare the age with that cap; they cannot know ownership, so they report, not kill.
# An inbox WAITER's tail (kijito-inbox-wait.py, the default consumer) has no cap and can be any age:
# ask kijito_stream_waiter before reading an old tail as an orphan.
kijito_stream_consumers() {
  local s=${1:-} p b psh out e found=1
  [ -n "$s" ] || return 1
  b=$(basename "$s")
  if kijito_host_is_windows; then
    psh=$(command -v powershell.exe 2>/dev/null || command -v powershell 2>/dev/null \
          || command -v pwsh 2>/dev/null) || return 2
    out=$(KIJITO_PS_ARG="$b" "$psh" -NoProfile -NonInteractive -Command \
      "Get-CimInstance Win32_Process | Where-Object { \$_.Name -eq 'tail.exe' -and \$_.CommandLine -match '-n\s+0\s+-F' -and \$_.CommandLine.Contains(\$env:KIJITO_PS_ARG) } | ForEach-Object { '{0} {1}' -f \$_.ProcessId, [int]((Get-Date) - \$_.CreationDate).TotalSeconds }" \
      2>/dev/null | tr -d '\r') || return 2
    while read -r p e; do
      case "$p" in ''|*[!0-9]*) continue ;; esac
      case "$e" in ''|*[!0-9]*) continue ;; esac
      echo "$p $e"; found=0
    done <<<"$out"
    return $found
  fi
  command -v pgrep >/dev/null 2>&1 || return 2
  for p in $(pgrep -f "tail -n 0 -F.*$b" 2>/dev/null); do
    [ "$(ps -o comm= -p "$p" 2>/dev/null)" = tail ] || continue
    e=$(ps -o etime= -p "$p" 2>/dev/null) || continue
    echo "$p $(_kijito_etime_secs "$e")"; found=0
  done
  return $found
}

# kijito_stream_waiter <stream-path> -> 0 if a kijito-inbox-wait.py process is waiting on this stream,
# 1 if none is, 2 COULD NOT MEASURE. The waiter follows the stream through a `tail -n 0 -F` child that
# has NO time limit, so an old tail on a stream with a live waiter is that waiter's, not a leaked
# Monitor orphan. Evidence is the waiter's own argv naming the stream (--events <path>); a waiter
# started with only --persona cannot be tied to a stream here and is not counted.
# ⛔ Only a python process counts: a shell or grep whose command line merely mentions the waiter is not one.
kijito_stream_waiter() {
  local s=${1:-} b n pid line
  [ -n "$s" ] || return 1
  b=$(basename "$s")
  if kijito_host_is_windows; then
    # The path spelling differs between Git Bash (/c/...) and Windows (C:\...), so match the basename,
    # passed as data (never interpolated into the filter).
    n=$(KIJITO_PS_ARG="$b" _kijito_win_count "\$_.Name -match 'python' -and \$_.CommandLine -match 'kijito-inbox-wait' -and \$_.CommandLine.Contains(\$env:KIJITO_PS_ARG)") || return 2
    [ "$n" -gt 0 ] && return 0
    return 1
  fi
  command -v pgrep >/dev/null 2>&1 || return 2
  for pid in $(pgrep -f "kijito-inbox-wait" 2>/dev/null); do
    # The EXECUTABLE must be python: the harness's wrapper shell carries the same command text (including
    # "python3 -I …"), so testing the command line alone would count the shell too.
    case "$(ps -o comm= -p "$pid" 2>/dev/null)" in *[Pp]ython*) ;; *) continue ;; esac
    line=$(ps -o command= -p "$pid" 2>/dev/null) || continue
    case "$line " in *" --events $s "*|*" --events=$s "*) return 0 ;; esac
  done
  return 1
}
