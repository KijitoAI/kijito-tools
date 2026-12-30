# Changelog

## 0.2.35

- **Marking done again starts fresh.** A finished pane that woke for mail, worked briefly, ran
  `arm-session.sh done` again and printed its last reply could do all of it between two heartbeat polls; the
  heartbeat compared the reply with the earlier settled screen, read it as new work and lifted the marker it had
  just been given. The marker's `done_at` now travels with the baseline, so a newer one starts a new baseline
  instead. Output after that still lifts the marker (#36).

## 0.2.34

- **A finished pane stays finished.** About 75 minutes after a turn ends, Claude Code repaints its notice line with
  "new task? /clear to save <N>k tokens". The backup heartbeat read that repaint as new work, so every
  `arm-session.sh done` marker lifted after about 80 minutes and the idle nudges came back. The heartbeat now
  ignores that hint (and the padding it shifts) when it decides whether the pane changed; real output still lifts
  the marker. `tests/heartbeat_done_test.sh` drives the real watchdog through it (#34).
- **The loop permissions also cover a claude.ai connector named `Kijito`.** Claude Code names a connector's tools
  after the connector, so a connector called `Kijito` gives `mcp__claude_ai_Kijito__kijito_*`, which none of the
  `mcp__claude_ai_Kijito_ai__` rules matched: an unattended pane installed with `--allow-loop` stopped on its
  first Kijito call. The rules now list both names (#33).

## 0.2.33

- **The skills confirm a pointer designation without starting a session.** `kijito-start` (Path A and Path B)
  and `kijito-qa-memory` Phase 3 used to run `kijito_startup` again to check that the current-state pointer was
  designated, and the server counts every startup as a session. They now read it with
  `kijito_persona(action="get_pointer")` (REST `GET /api/persona/pointer`), live on api.kijito.ai since
  2026-12-23, and fall back to `kijito_startup` on a server without that action. The Phase 4 cold boot still runs
  `kijito_startup` on purpose. `tests/pointer_designation_test.sh` checks all three places (#31).
- **The README links the per-client install table.** The Install section points to
  kijito.ai/docs/connect#what-to-install and its data source, `GET /api/setup-text` (`stack`), so what to
  install for each client is kept in one place.

## 0.2.32

- **The installer turns Claude Code's automatic compaction off.** Claude Code compacts automatically by default
  now, and a compaction summarises the conversation and drops detail. A Kijito session keeps what matters in
  memory instead, and is recycled with `/kijito-qa-memory` and `/clear`. Claude Code has two automatic
  compactions, so the installer sets both: `DISABLE_AUTO_COMPACT=1` in `env` (manual `/compact` still works)
  and `"idleCompaction": false`. Each one is written only where `settings.json` has no value of its own.
  `--keep-autocompact` leaves both alone, and the installer prints what it did. The README's install section
  and settings table say so. `tests/install_autocompact_test.sh` runs the real installer in throwaway homes
  (fresh install, your values kept, `--keep-autocompact`, re-run), and its `--mutation` mode proves the checks
  fail without the change. It runs in CI.

## 0.2.31

- **The plugin installs from Anthropic's plugin directory again: `claude plugin install
  kijito@anthropic-plugin-directory`.** 0.2.30 replaced that command, believing the marketplace name was reserved
  and could not be installed from. It is reserved because Claude Code has that directory built in:
  `claude plugin marketplace list` shows `anthropic-plugin-directory` with the source "Built in (Anthropic
  Directory)", and `claude plugin list --available` lists `kijito@anthropic-plugin-directory`, so the install
  works for any Claude Code user with no marketplace to add. The README (the plugin section and the connect
  step), the installer, the connector check and `kijito-start` now lead with it (or
  `/plugin install kijito@anthropic-plugin-directory` in a session), then a new session or `/reload-plugins` in an
  open one, then `/mcp` to sign in. Turning Kijito on at claude.ai (Customize > Plugins), which syncs into Claude
  Code as `kijito@synced`, comes second. This repository's own marketplace (`kijito@kijito-tools`) stays only in
  the README's plugin section, as a fallback. `tests/connector_check_test.sh` pins the new text in all four
  places, the absence of the "reserved / not installable" sentences, and the printed command's arguments as a
  stand-in `claude` receives them.

## 0.2.30

- **The README no longer frames Manual as Claude Code's default and auto mode as an opt-in.** Claude Code's
  permission-modes docs make auto mode the built-in starting mode of interactive terminal sessions on recent
  versions (they name v2.1.283, and v2.1.326 under the HIPAA configuration), unless a settings file sets another
  `defaultMode` or turns auto mode off (fifth cold eval, "Docs vs code"). "Unattended panes" now says so, and no
  longer says "where your plan has it". `readme_accuracy_test.sh` pins it, and the per-mode refusal text.
- **One systemd command for restarting a supervised producer.** `kijito-start` and the README's troubleshooting said
  `systemctl --user restart kijito-inbox-monitor@<P>`, while the hook, the waiter and the lib say
  `systemctl --user enable --now kijito-inbox-monitor@<P>` (fifth cold eval, "Docs vs code"). Both now say the
  lib's; `readme_accuracy_test.sh` takes it from `kijito_restart_hint` and checks both files.
- **What `denyInsteadOfPrompting` refuses is said per mode.** The README and the installer said a pane with only
  the loop's rules "refuses every edit its work needs" under `dontAsk` or `denyInsteadOfPrompting` alike (fifth
  cold eval, "Docs vs code"). True under `dontAsk`, and under `denyInsteadOfPrompting` in Manual mode; but that
  key refuses only a call that would otherwise prompt, so under `acceptEdits` the edits inside the working
  directory go ahead, and in auto mode what the classifier approves does. `loop_permissions_test.sh` part D pins
  the new text.
- **The plugin install command is one Claude Code documents.** The README, the installer, the connector check
  and `kijito-start` said `claude plugin install kijito@anthropic-plugin-directory`; Claude Code reserves that
  marketplace name and documents no install against it (fifth cold eval, stall 4). They now give the
  documented routes: add Kijito on claude.ai (Customize > Plugins), which reaches Claude Code by account sync as
  `kijito@synced` when it starts signed in with that account; or from the shell, this repository's marketplace,
  `claude plugin marketplace add KijitoAI/kijito-tools`, then `claude plugin install kijito@kijito-tools`; then a
  new session or `/reload-plugins`. `tests/connector_check_test.sh` pins the routes in all four places, derives
  the install id from `.claude-plugin/marketplace.json`, and runs the printed commands against a stand-in
  `claude`.
- **`kijito_guide` is on the loop's allow list.** The Kijito server's own MCP instructions point an agent to
  `kijito_guide(topic=...)` (a tool's full parameters, the `setup` and `start` topics), and `kijito-recall` names
  it, so an armed pane may call it and would meet a permission menu (the fifth cold eval's UNVERIFIED item,
  verified by river: a listed MCP tool, read-only, no REST twin). `--allow-loop` and the README's list now name it
  under all three connections: 18 tools, 69 rules (was 17 and 66). `tests/loop_permissions_test.sh` part E now
  reads `kijito-recall` among the loop's texts and checks the rule and the README's reason.
- **`denyInsteadOfPrompting` is recommended per launch, not in user settings.** The installer and the README put
  it under `permissions` in `~/.claude/settings.json`, with no word that every Claude Code session on the machine
  reads that file (fifth cold eval, stall 2): in each of them a call that would have prompted is then denied, and
  `AskUserQuestion` and the plan-mode tools are left out. Claude Code also takes the key from `--settings`, and
  `claude-armed.sh` passes its arguments on, so both now recommend
  `~/.claude/claude-armed.sh --settings '{"permissions":{"denyInsteadOfPrompting":true}}'` and say what the
  user-settings form does. `tests/loop_permissions_test.sh` part D pins the installer's and the README's text and
  checks that the command reaches `claude` with the JSON intact after the launcher adds `--session-id`.
- **A stream nobody writes no longer passes the self-test's producer hop, and the waiter says so.** The hop
  printed "ok producer: covers <persona>" whenever the stream file existed, and a waiter armed on that file
  waited without a word (fifth cold eval, stall 5). `inbox-selftest.sh` now asks the process table
  (`kijito_producer_covers`, as `kijito-inbox-start.sh` does), and `kijito-inbox-wait.py` asks the same at start
  when it knows the persona. Both refuse only on positive evidence that nothing writes the stream: no producer
  visible AND a stream not written for 30 minutes (every producer kijito-tools starts writes a heartbeat at least
  every 15), because a process table that cannot see the producer (Claude Code's Linux Bash sandbox, a PID
  namespace, a container) also answers "none" (a review, 2026-12-17). Then the hop fails and the waiter exits 2
  (`INBOX NOT RUNNING`) with the person's step: `inbox not running` with no supervisor, the supervisor's restart
  as the person's call with one. No producer visible beside a fresh stream: the waiter waits as before, and the
  hop prints `??` saying the process table could not confirm the producer. Tests: `inbox_selftest_test.sh`,
  `inbox_wait_test.sh` (including a `pgrep` that runs and sees nothing).
- **An armed pane is told that it counts as unattended.** The inbox person-step lines say "if someone is
  attending, tell them ... or run it if they approve the prompt; unattended, write ... in your report", and an
  armed pane is driven by its own catch-up prompt, which an agent can read as someone attending (fifth cold
  eval, stall 3). On the armed pane's own session, the SessionStart hook now adds "This pane is armed: treat it
  as unattended unless the person types to you." to the `inbox not set up`, `inbox not running` and
  `inbox producer down` lines, and so does the inbox waiter's exit-2 line (it asks the same question the hook
  does). Never on an unarmed pane or for a headless `claude -p` in the pane. `kijito-start` step 4 says the
  same. `tests/armed_unattended_test.sh` (new, in CI) runs the real hook and waiter in a real armed pane.
- **The recycle target is a share of Claude Code's auto-compact window, not of the model's maximum.** On a
  current 1M-window model Claude Code's auto-compact window is 400K by default (`auto`), and it compacts a little
  before it ("On `auto` at 400K, compaction runs at about 367K tokens"), so 60% of the 1M maximum lay past the
  compaction: the recycle hint never spoke and every cycle began with a compaction (fifth cold eval, stall 1). Since Claude Code 2.1.336 the status line's
  `context_window.used_percentage` is `total_input_tokens` as a share of the auto-compact window, so the status
  line now works that window out (`total_input_tokens * 100 / used_percentage`, from 10% up, capped at the
  maximum and read as it within the rounding error of a whole-number percentage, kept for the session under 10%
  and when `used_percentage` is null or missing), shows `ctx 220k/400k (55%) · 1m max`, and records it on line 2
  of `ctx-window.<session id>` and in `ctx-used.<session id>` (`<used> <auto-compact window> <maximum>`).
  `myctx.sh`, `recycle-hint.sh` and `self-clear.sh`'s log line use the same figure, and call it the auto-compact
  window, which Claude Code compacts a little before (a review, 2026-12-17). Until a window is worked out, and before
  2.1.336, the figure is of the maximum as before, and `myctx.sh` says so on a window over 200k (a note true on
  every version: before 2.1.334 a 1M model's window is 1M). The
  README's "Unattended panes" says how to give an armed pane the full window for one session
  (`~/.claude/claude-armed.sh --autocompact 1M`) and what idle compaction does. The text after a compaction no
  longer calls every compaction a missed measure, and both the hook and the auto-send prompt say to recycle only
  at or past the target, as the snippet does. Tests: `context_window_test.sh`, `recycle_hint_test.sh`,
  `armed_compact_test.sh`.
- **The installer never writes a settings backup over an earlier one.** The backup was named
  `settings.json.bak.<YYYYmmddHHMMSS>`, so two runs in the same second (the install, then `--allow-loop`) left
  one backup, holding the file after the first run, and the original was gone (fifth cold eval, "Docs vs code").
  The name is now claimed with noclobber, and a name already taken gets `.1`, `.2`, ... after it.
  `tests/install_mode_test.sh` runs the installer twice in one second (a `date` that always answers the same
  second) and requires the original among the backups.

## 0.2.29

- **An armed pane is told when its measured context passes the recycle target.** Measuring was the agent's
  job alone: the snippet's "When to measure" rule was all that stood between an agent and running past about
  60% into a compaction (fourth cold eval, stall 3), and the status line computed the figure but only the
  person saw it. The status line now also records it (`~/.claude/.lifecycle/ctx-used.<session id>`, only when
  Claude Code passed it the window, so never over an assumed one), and a new PostToolUse hook,
  `recycle-hint.sh`, reads it after each tool call. On an armed pane's own session, the first tool call that
  finds the figure at or past the target adds one line of context: measure with `~/.claude/myctx.sh` and, at
  the next clean boundary, run the memory pass and then `self-clear.sh`. Once per crossing (a marker, made
  atomically, since parallel tool calls run the hook at the same time; removed when a compaction brings the
  figure back under the target). Silent and exit 0 everywhere else: an unarmed pane, a headless `claude -p` or
  a subagent in the pane, the kill switch, no measured figure, input it cannot read. The installer merges it
  into `hooks.PostToolUse` like the SessionStart hooks (backup, `jq`, idempotent, your own hooks kept).
  `tests/recycle_hint_test.sh` runs it under a real pane of a private tmux server.
- **`kijito_dream` and the batch twins are on the loop's allow list.** The Kijito server's own instructions,
  which every connected client receives, end a session's wrap-up with "then `kijito_dream` to consolidate",
  so an armed pane that followed them at the end of its memory pass met a permission menu (fourth cold eval,
  stall 2). `--allow-loop` and the README's list now name `kijito_dream`, `kijito_remember_batch` and
  `kijito_get_batch` under all three connections: 17 tools, 66 rules (was 14 and 57). `kijito-qa-memory`
  names `kijito_dream` as optional (it cannot retire a false fact, so it never replaces the corrections and
  fades) and `kijito_remember_batch` for writing several memories at once, and `kijito-start` names
  `kijito_get_batch`. `kijito_dream` runs with the key's `memory.dream` scope, the fourth of the four the guide
  asks for.
- **The installer no longer offers auto mode as an equal way out.** Run without `--allow-loop`, its self-clear
  section said "or run the pane in auto mode" with no caveat (fourth cold eval, stall 5). It now says what the
  README says: auto mode is not enough on its own, because after 3 blocks in a row or 20 in total it pauses and
  Claude Code resumes prompting. Both with and without `--allow-loop` it recommends, for a pane meant to run for
  days, the allow list together with `--permission-mode dontAsk` or `"denyInsteadOfPrompting": true`.
- **The loop's allow list lets the loop run, not the work, and the README and installer say so.** The list (and
  `--allow-loop`) covers only the loop's own commands, so in default mode a pane stopped on the first edit or
  test run of its task after a `/clear`, and under `dontAsk` or `denyInsteadOfPrompting` every one of them was
  refused (fourth cold eval, stall 1). README "Unattended panes" and the installer's self-clear section now say
  the work needs its own rules (its edits, its test and build commands), or `--permission-mode acceptEdits`
  (or auto mode) together with `"denyInsteadOfPrompting": true`, and that under `dontAsk` or
  `denyInsteadOfPrompting` a pane with only the loop's rules refuses every edit. The troubleshooting entry for
  a pane stuck on a prompt tells the loop's commands from the work's.
- **A stream nobody writes is not an inbox to arm.** The person runs `kijito-inbox-start.sh`, then logs out or
  reboots: that producer is gone, its stream file stays, and with no supervisor nothing restarts it. The
  SessionStart hook still printed the arm block for that file, so the agent waited on a stream nothing writes
  and told nobody (fourth cold eval, stall 4). With no supervisor and a stream that no running producer writes,
  the hook now says what it says with no stream: the inbox is not running here; starting it again is the
  person's step; unattended, write "inbox not running" in the report; either way peek with
  `kijito_hive_inbox(..., mark_read=false)` at your own boundaries and carry on. No waiter and no Monitor line.
  A supervised producer's text is unchanged, and "could not check" is never read as down. `kijito-start` says
  the same, and the README's "Proving the inbox wake path" says that a producer started by
  `kijito-inbox-start.sh` stops at logout or reboot and how to supervise one (the monitor's launchd template or
  systemd user unit), with a troubleshooting entry for `inbox not running`.
- **A supervised producer that is down is the person's to restart.** `kijito-start` told the agent to "restart
  THAT" (`systemctl --user …` / `launchctl kickstart …`), and the hook's producer lines and the waiter's NO
  STREAM line put "Start it:" or "until restarted:" in front of the command, while the loop's allow list leaves
  both to prompt on purpose: an unattended pane that obeyed stopped on a permission menu. All of them now say
  the same (the lib's `kijito_supervised_down_step`): restarting it is the person's call; if someone is
  attending, tell them the one command, or run it if they approve the prompt; unattended, write
  "inbox producer down" in the report and do not run it; either way peek at the mail at your own boundaries and
  carry on, and never start a second, unsupervised producer beside it. Neither command was added to the allow
  list. `tests/loop_permissions_test.sh` part G pins it on the hook, the waiter, `kijito-start` and the lib.

## 0.2.28

- **The post-publish README check waits for the registry.** npm accepts a publish minutes before its CDN
  serves the tarball (about 2.5 minutes for 0.2.26 and 5.5 for 0.2.27), and `check-readme-parity.py
  --published` gave up after about 2.5, so the publish-npm run of both releases ended red although both
  published correctly. Each registry fetch now keeps trying for 10 minutes (`--wait <seconds>` overrides it)
  and says how long it waited when it fails.
- **An agent never sets up the inbox; the self-clear loop works without one.** With a persona marker and no
  inbox stream, the SessionStart hook told the agent, after every `/clear`, to run
  `~/.claude/kijito-inbox-start.sh`, which the loop's allow list leaves to prompt on purpose (it sends the
  person's API key to a server, and needs `uv tool install kijito-inbox-monitor` and a key file), so an
  unattended pane that followed it stopped on a permission menu nobody answers (third cold eval, stall 1). The
  hook, the `kijito-start` skill, the CLAUDE.md snippet, the post-`/clear` prompt, the heartbeat's idle nudge,
  the waiter's NO STREAM line and the self-test now agree: setting the inbox up is a one-time step the person
  runs (in a terminal, or after `!` in the session); the agent tells them once when someone is there, writes
  "inbox not set up" in its report, peeks at its mail with `kijito_hive_inbox(..., mark_read=false)` at its own
  boundaries and carries on. With no stream the hook no longer prints a waiter or a Monitor line (either would
  wait on a file nothing writes), and the waiter says not to re-arm. Arming a stream that exists is unchanged;
  a supervised producer that is down is still restarted with its own command.
  `tests/loop_permissions_test.sh` part F pins that every mention of the command, in every text the agent
  reads, is the person's step, and that the hook names the install command without running it.
- **A compaction on an armed pane says it was a missed measure.** The loop recycles at about 60% of the
  measured window, well before Claude Code compacts, so on an armed pane a compaction means the context filled
  up before the agent measured (third cold eval, stall 3), and the pane carried on degraded. When the
  SessionStart source is `compact` on the armed pane's own session, the hook's catch-up text and the prompt
  the auto-send types (the hook now passes it the source) add one line: measure now with
  `~/.claude/myctx.sh` and, at the next clean boundary, run the memory pass and then `self-clear.sh`. Not on
  startup or `/clear`, not on an unarmed pane or a headless claude, and a `KIJITO_AUTOCATCHUP_PROMPT` of your
  own is sent as it is. `tests/armed_compact_test.sh` (new, in CI).
- **One way to connect an unattended pane.** The self-clearing guide connects unattended panes with an API key
  added as a header, while the installer and the connector-check hook printed only the sign-in, the README led
  with the sign-in and sent key users to a project `.mcp.json`, and `kijito-start` put the key in the env
  block of `settings.json` (third cold eval, stall 5). All four now tell one story: sign in for a session you
  sit at; for a pane that runs unattended, `claude mcp add --transport http --scope user kijito
  https://api.kijito.ai/mcp --header "Authorization: Bearer kjt_your_key"`; to switch, `claude mcp remove
  kijito --scope user` first (Claude Code will not add a name that already exists in that scope). A project
  `.mcp.json` with `${KIJITO_API_TOKEN}` (filled from the environment Claude Code starts in, and approved once)
  and the key file `claude-armed.sh` exports are named as alternatives, each with what it needs; the
  settings.json env block is no longer suggested (Claude Code's docs do not say it reaches `${VAR}`).
  `tests/unattended_connect_test.sh` (new, in CI).
- **The scopes an API key for the loop needs.** Wherever a text tells someone to create a key (README, the
  `kijito-start` skill, the installer, the connector-check hook) it now names all four: `memory.read`,
  `memory.write`, `memory.curate` and `memory.dream` (Kijito's default connector scopes), and says why
  `memory.curate` matters: the memory pass corrects and fades, so a key without it gets through setup and
  fails at the first unattended pass (third cold eval, stall 2). Checked in `tests/unattended_connect_test.sh`.
- **README: auto mode falls back to prompts.** Per Claude Code's permission-modes documentation, after 3
  classifier blocks in a row or 20 in total auto mode pauses and Claude Code resumes prompting (third cold
  eval, stall 4). "Unattended panes" says so, and recommends for a pane meant to run for days the allow list
  together with `--permission-mode dontAsk` or `"denyInsteadOfPrompting": true`.
- **README: `totalTokensReminder` is not a documented Claude Code setting.** It is absent from Claude Code's
  public settings reference, so the README no longer presents it as a live count the agent can rely on, and
  names `~/.claude/myctx.sh` as the measurement that does not depend on it.

## 0.2.27

- **Vendored inbox monitor re-imported** (kijito-inbox-monitor a10d9f49 = v0.6.3: docs, and its
  release gate fixed for a C locale; no behaviour change in the monitor itself).
- **`kijito-inbox-start.sh` sends your key only where you said.** It sends a key file to an API base and
  leaves a producer sending it, and it took both from `--token-file` and `--api-base` (or the environment),
  checking only that the base was an http(s) URL: one command, which a prompt-injected agent can write, could
  send any one-line secret on the disk to any https host. It now applies the monitor's `--redeem-key` rule: a
  base other than `https://api.kijito.ai` only when it equals `~/.config/kijito-inbox-monitor/api_base` (a
  file of yours at mode `0600`), and a key file only at the monitor's key locations (`KEY_LOCATIONS`, not a
  link). Each refusal exits 2 before anything starts or sends. The loop's allow list no longer includes the
  script: starting the producer is a one-time setup step a person runs, and the producer survives `/clear`.
- **The self-clear loop's own permissions, as one list.** After every `/clear` an armed pane runs commands
  by itself, and in default mode each one waited for an approval nobody was there to give. The README's
  "Unattended panes" now has one complete allow list (`providers/claude/loop-permissions.json`) and a table of
  every command the hook, skills, snippet and heartbeat can tell the agent to run with the rule that matches
  it, and says plainly that the loop needs that list or auto mode (`dontAsk` and `denyInsteadOfPrompting`
  keep a pane moving only by refusing, so they need the list too). `install.sh --allow-loop` appends exactly
  that list to `permissions.allow` (backup first, your rules kept); without the flag the installer writes no
  permission rule. The SessionStart hook and `kijito-inbox-start.sh` now print the installed scripts as
  `~/.claude/…` (they printed an absolute path, which a `~/.claude/…` rule does not match). The MCP rules
  name, one by one, the 14 Kijito tools the loop's skills, hook and snippet name, under each of the three
  usual connections, never a wildcard: `kijito_admin`, `kijito_api_key`, `kijito_configure`,
  `kijito_unlock` and `kijito_theme` still ask. The README and the installer say that these rules apply to
  every Claude Code session on the machine, and that `kijito_persona` (needed for `set_pointer`) also
  allows retire, merge and rename. `tests/loop_permissions_test.sh` derives the tool names from the
  loop's text, so a new mention without a rule fails CI.
- **The current-state note is designated as the persona's pointer.** `kijito-start` (new persona) and
  `kijito-qa-memory` designate it with `kijito_persona(action="set_pointer", persona, memory_id)` (REST
  `POST /api/persona/pointer`) and check that `kijito_startup` then shows
  `## Your current state (pointer [<id>])`; `kijito-start` designates an existing but undesignated note
  instead of writing a second one. Recording the id in the project `CLAUDE.md` is now optional.
- **When to measure.** The CLAUDE.md snippet says to run `myctx.sh` at each natural boundary (after a step,
  before a long one, after any large tool output), never estimating; the README has a troubleshooting
  section ("It never clears": the agent never measured).
- **`arm-session.sh --pane %N`** acts on a named pane of the current tmux server. Without it, `on`/`off`/
  `done`/`resume` run from a shell that is not the pane's own Claude Code session change nothing, exit 4,
  and print the armed panes and the exact `--pane` command (it used to report "AUTONOMY OFF" for the wrong
  pane). The session is recognised by its `claude` process, or, when that process has another name (a
  versioned binary, a renamed wrapper), by the `CLAUDE_PID` Claude Code exports, when that pid is one of the
  caller's ancestors. `arm-session.sh on` run by the session also starts the backup heartbeat, which exits
  when that session's `claude` does (`HEARTBEAT_WATCH_PID`).
- **`arm-session.sh` after review.** A Claude Code session never arms another pane: `--pane <other> on` from
  one exits 5 and changes nothing; `--pane <other> off` and `done` stay allowed and write one
  `lifecycle.log` line naming the caller's pane and the target. `off` in its own session's pane that was not
  armed (or was already off) says so, changes nothing, lists the armed panes and exits 6, instead of
  "AUTONOMY OFF" and 0. The "start a heartbeat by hand" hint is gone (such a heartbeat outlived its claude).
- **A backup heartbeat names its tmux server.** Pane ids repeat across tmux servers, so a watchdog for one
  server's `%3` read as watching another server's `%3`. `claude-armed.sh` and `arm-session.sh on` now pass
  the server's socket as the watchdog's second argument, and the "already watched" check matches socket and
  pane; a watchdog with no socket (a systemd or launchd unit) counts for the default server only.
- **The self-clear log line keeps both context figures** when `myctx.sh` had to assume the window:
  `ctx=15.0%(window-assumed-1M;75.0%@200k)`, so a pane that recycled at 75% is not recorded as 15%.
- **The pointer's place in `kijito_startup`'s reply is never assumed.** The skills and the README say to
  look for the section `## Your current state (pointer [<id>])` (engine versions differ in where it sits),
  that the designated pointer is authoritative (another pointer-looking note is not a tie: report it), and
  that a faded note is refused with the advice to designate a live memory.
- **Smaller rule fixes.** `Skill(kijito-start *)` and `Skill(kijito-qa-memory *)` join the exact `Skill(...)`
  rules (a skill call with arguments is a different match), and the three stream-directory rules are exact
  (`Bash(ls ~/.kijito-monitor/)` and its two siblings): `kijito-start` now lists those directories, so no
  `*` is left that would also match an `ls` of any other path.
- **Your own status line is kept** unless you pass `--statusline` (it was replaced). When no window is
  recorded, `myctx.sh` now says so on its output line (`[window ASSUMED, not measured: on a 200k window this
  is N%]`) and names the cause on stderr; the snippet says to act on the 200k figure unless the window is
  known to be 1M.
- **A packaged install inside a git-repo HOME installs**: the branch check applies only when kijito-tools is
  the top of the work tree (a dotfiles HOME made the npx copy look like a branch and refused it). The PyPI
  launcher runs the installer in your folder, so `pipx run kijito-tools --persona <name>` marks your project
  (it wrote the marker inside the package).
- The installer's closing "Next:" list has the loop's opt-in step; the README lists every environment
  variable the scripts read, says three skills, says the subagent check (exit 6) cannot fire today, names
  Node.js and how to install tmux, and links https://kijito.ai/docs/self-clearing.

## 0.2.26

- **Vendored inbox monitor re-imported** (kijito-inbox-monitor f560c234, README only): the Claude Code
  consumer it documents is the background-Bash inbox waiter, its event filter includes `still_unread`, and
  it links the account page.
- **From a repo or a package to a session that remembers.** The installer now checks whether a Kijito MCP
  server is configured for Claude Code (user and project MCP settings, enabled plugins, claude.ai
  connectors; read-only, it prints only where it found one). With none it prints the exact command,
  `claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp`, then `/mcp` to sign in,
  the plugin route, and https://kijito.ai/signup and https://kijito.ai/account. It ends at the payoff:
  restart, type "set up Kijito", and in a later session ask what you told it to remember (it used to end at
  `~/.claude/myctx.sh`, which fails in a plain terminal). A second SessionStart hook,
  `kijito-connector-check.sh`, shows the person the same command (`systemMessage`) and tells the agent to
  repeat it in its first reply, and is silent when Kijito is configured (`KIJITO_CONNECTOR_CHECK=0` turns it
  off). The README's Install section now starts with prerequisites (tmux, python3, jq), an account, and the
  connect step, and every path ends with "set up Kijito".
- **`myctx.sh` uses the session's real context window.** It assumed 1M, so a 200k session at 150k tokens read
  "15% of 1000k". The status line now reads the window from the field Claude Code actually sends
  (`context_window.context_window_size`; it read `total_tokens`, which Claude Code does not send, so it showed
  `/1m` too) and records it per session; `myctx.sh` uses that, then `CTX_WINDOW`, then 1M with a note on
  stderr. A 1M session's figure is unchanged. Run outside a Claude Code session, `myctx.sh` now says to run it
  inside one.
- **One recycle target: about 60% of the measured window.** The CLAUDE.md snippet (which said ~75-80%), the
  heartbeat nudge, the README and the installer say the same number; the status line is green below 60%,
  yellow from 60%, red from 70% (it was red from 80%). The README and the installer now say the snippet is
  required for the self-clear loop (its trigger lives there); memory, the inbox and the status line still
  work without it.
- **`claude-armed.sh` refuses to start outside tmux** (exit 4, with "start tmux first"); it used to start
  claude unarmed without a word. `KIJITO_ARMED_OUTSIDE_TMUX=1` launches anyway.
- **`arm-session.sh off` works in a pane `claude-armed.sh` launched.** It writes a per-pane disarm marker
  that self-clear, the post-/clear auto-send and the heartbeat honour over `KIJITO_AUTOCATCHUP=1`; `on` or a
  new armed launch lifts it. Where the marker cannot be written while the environment arms the pane it still
  refuses (exit 3), now naming the launcher and saying to quit that claude.
- **Pane markers name the tmux server instance** (`#{pid} #{start_time}`), not the session: arm, disarm and
  done markers now survive renaming the session and moving the pane to another session (a disarmed pane
  used to re-arm, and an armed one to disarm), and a server restart still invalidates them. Markers written
  by earlier releases (session fingerprint only) are validated as before.
- **`arm-session.sh done` / `resume`.** A finished armed pane was nudged by the heartbeat about every 20
  minutes forever; `done` stops the idle nudge (the deaf-inbox nudge still fires). It lifts itself: once the
  pane has settled, any change in its output (new work) lifts it, and so does a self-clear; `resume` lifts it
  by hand. The nudge and the snippet tell the agent to run it.
- **SessionStart hook: the persona from `.kijito_persona` is used.** With a marker but no
  kijito-inbox-monitor installed, the hook said there was no marker and printed a `<persona>` template; it now
  names the persona, the `kijito-inbox-start.sh` command for it, and that the add-on is not installed. The
  catch-up line fills in `kijito_startup(persona="<the marker's persona>")`; with no marker it says no persona
  is recorded and how to record one. The installed waiter is written `python3 -I ~/.claude/kijito-inbox-wait.py`,
  so the README's allow rule matches what the agent runs.
- **Skills accept any Kijito tool prefix** (`mcp__kijito__*`, `mcp__plugin_kijito_kijito__*`,
  `mcp__claude_ai_Kijito_ai__*`); kijito-start no longer tells someone with working Kijito tools to add a
  second server.
- **Docs:** the README names the three skills, the plugin id from Anthropic's built-in directory
  (`kijito@anthropic-plugin-directory`), what the installer writes (including `totalTokensReminder:
  "countdown"`), the permissions an unattended pane needs (the installer writes none), `KIJITO_HEARTBEAT=0`,
  and a table of the environment variables. `--help` no longer recommends `--from-main` for packaged installs.
  The plugin README and the Codex setup doc end at the payoff.
- **The packaged README must be the repo's.** `scripts/check-readme-parity.py` compares the npm tarball, wheel
  and sdist with README.md (CI and both publish workflows), and the published release with the tag's README
  after publishing.
- **Plugin 0.1.1, for the Claude directory's policy check.** The directory refused 0.1.0 (plugin path
  `plugins/kijito`) for "files with commands or web addresses": the check reads the repository's top-level
  README, and this one is the npm/PyPI package README, full of install steps, hook names and file names.
  The directory submission now tracks the `claude-directory` branch: only the marketplace file, `plugins/kijito`,
  a plain-prose README and the license. Keep that branch's `plugins/kijito` identical to main's (copy it
  across after any plugin change). Also: the qa-gate skill no longer suggests starting a separate agent as a
  reviewer (the check flags steps that start another AI agent); it suggests a person who has not seen the
  reasoning instead.
- **A Kijito plugin for the Claude app (chat and Cowork), not only Claude Code.** `plugins/kijito`,
  listed by a new `.claude-plugin/marketplace.json`, so `KijitoAI/kijito-tools` can be added as a
  marketplace in **Customize > Plugins** (install id `kijito@kijito-tools`). Plugin version 0.1.0. It
  bundles the Kijito connector (`https://api.kijito.ai/mcp`, no key; each user connects it on the
  plugin's Connectors tab), three skills written for a host with no files and no hooks
  (`kijito-catch-up`, `kijito-save`, and `kijito-qa-gate`: adversarial passes from new angles until two in
  a row find nothing, with the gate's state and lessons kept in Kijito), the commands
  `/kijito:catch-up`, `/kijito:save` and `/kijito:qa-gate`, and a
  SessionStart reminder for Cowork and Claude Code that stays silent when this repo's
  `session-catchup-hint.sh` hook is installed. `tests/plugin_test.sh` keeps every skill and command
  description at or under claude.ai's 200-character cap, keeps `bin/` out of the plugin folder (claude.ai
  and Cowork refuse a plugin that has one), and checks the hook in both directions, including against
  the real installer. The plugin is not part of the npm or PyPI packages.

## 0.2.25

- **Fix: a project with a `.kijito_persona` marker was told it had none.** On a host whose
  kijito-inbox-monitor predates `--safe-persona`, the SessionStart hook found the persona's stream by
  the persona stamped in its events and reported the producer UP for that persona, yet still printed
  "No .kijito_persona marker in this project" with the `<persona>` template, and skipped the
  already-watched check (so a session with a live waiter was told to arm another, which then refused
  with exit 4). The check and the arming block now use the stream whenever it is known.

## 0.2.24

- **The SessionStart hook is about 1,000 characters shorter again.** 0.2.23 grew its output from about
  1,930 to 2,940 characters in every session for every user. The common case is now about 1,800 (at
  most 2,000, pinned by `tests/catchup_size_budget_test.sh`). It still gives the one arm command, the
  re-arm-first-then-read rule, what exit 2 means and the capped Monitor fallback; the full detail (exit
  codes, the blip debounce and `--grace`, why a bare tail cannot wake anyone) moved to
  `kijito-inbox-wait.py --help` and the `kijito-start` skill.
- **`./install.sh --from-main` installs origin/main, never a stale local `main`.** It fetches
  `origin/main` and installs exactly that commit from a clean extract; if the fetch fails it refuses
  (exit 3) and installs nothing. A local `main` checked out in an old worktree could not be
  fast-forwarded, and the install silently downgraded `~/.claude`.
- **A plain `./install.sh` on `main` checks that `main` is current.** If local `main` is behind
  `origin/main` it refuses (exit 3) and names `--from-main`; if origin cannot be reached it installs
  with a one-line warning, so offline installs keep working.

## 0.2.23

- **The inbox watch no longer dies after 30 minutes.** Claude Code's Monitor tool caps every watch at
  30 minutes and has no persistent option, so the `Monitor(..., persistent=true)` line the SessionStart
  hook and the `kijito-start` skills recommended left every user's inbox deaf after half an hour (or
  woke the session every half hour only to re-arm it). The recommended consumer is now a one-shot
  waiter, `~/.claude/kijito-inbox-wait.py`, run with Bash `run_in_background`: background Bash has no
  time limit, and the waiter wakes the session by exiting on the first wake-worthy event. The agent
  re-arms it first and then reads the inbox, so nothing falls in the gap. The Monitor line remains only
  as the fallback for hosts without background Bash, with its 30-minute cap stated.
- The waiter refuses to wait on a missing stream (exit 2, with the command that starts the producer),
  because `tail -F` on a missing file waits forever and that silence reads as "no mail". It allows one
  waiter per stream (exit 4), follows the stream through a real `tail -n 0 -F` child so every existing
  consumer check still sees it, and takes `--max-wait` for callers that want a bound (exit 3).
- **Network blips no longer wake the agent.** A source-DOWN `alert` followed by `recovered` within
  `--grace` seconds (default 600) wakes nobody; one that does not recover wakes the agent with the alert
  when the window ends. Only the source-DOWN alert is held: mail, `still_unread` and every other alert
  or diagnostic wake at once. `--grace 0` restores the old behaviour.
- `inbox-selftest.sh` also checks for a consumer before it sends the test message, because the
  one-shot waiter exits on that message (its exit is the wake); a check made only afterwards called a
  working wake path NOT WORKING. On Windows the SessionStart hook no longer calls an old tail an orphan
  when a live waiter owns it. `kijito-inbox-start.sh` prints the waiter line.

## 0.2.22

- **Fix: the inbox self-test reported a working wake path as unmeasured.** Since Kijito's change of
  2026-10-28, a hive message whose sender is its own recipient is refused (409 `self_send_refused`)
  unless it carries `force: true`, because that pair is usually a mistyped sender. The install
  self-test sends one message to the agent's own persona on purpose, so it now sends `force: true`;
  before this fix every new install printed "COULD NOT MEASURE ... HTTP 409". The fallback hint for a
  read-only key now shows `force=true` as well.

## 0.2.21

kijito-tools installs a session toolkit for Claude Code and Codex agents, with
[Kijito](https://kijito.ai) as the default memory backend. This release includes:

- **Context tracking**: `myctx.sh` reports the context window actually in use from the session's
  recorded token counts, and `statusline-context.sh` shows it live alongside the pane's persona and
  its unread-mail count.
- **Session catch-up**: a SessionStart hook and the `kijito-start` skill load memory, the
  current-state pointer and recent lessons, arm the inbox, and resume active work.
- **Memory curation**: the `kijito-qa-memory` skill writes what is missing, corrects what is stale,
  and confirms with a fresh subagent that a cold start can resume the work.
- **Opt-in autonomy for tmux (and wtmux) panes**: `claude-armed.sh` / `arm-session.sh` arm a pane;
  the self-clear loop recycles context only after a fresh curation pass; a backup heartbeat watchdog
  nudges an armed pane that has gone quiet and flags an inbox stream nobody is consuming;
  `~/.claude/.lifecycle/STOP` halts all of it.
- **Inbox wake path**: `kijito-inbox-start.sh` starts a producer from the bundled
  kijito-inbox-monitor, and `inbox-selftest.sh` proves the wake end to end and names the hop that
  broke.
- **Codex provider**: the skills deploy to `~/.codex/skills`, and a hash-gated native wake helper
  wakes a running Codex session when hive mail arrives.
- **`redeem-key`**: `npx kijito-tools redeem-key …` / `pipx run kijito-tools redeem-key …` collects
  a pickup key into its key file without the key passing through the conversation.
- **Installer**: `npx kijito-tools`, `pipx run kijito-tools` or `./install.sh`, with `--persona` to
  name a folder's persona, and rollout safety for shared git checkouts (`--from-main`,
  `--allow-branch`).
