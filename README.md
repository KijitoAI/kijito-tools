# kijito-tools

Tools for Claude Code and Codex sessions to track their own context window and, optionally, run
unattended.
A session can catch up on memory at startup, report how much of its context window is actually in
use, and recycle its context at about 60% of the measured window without losing the working state. It uses
[Kijito](https://kijito.ai) as the memory backend by default, and also runs standalone (see
"Running without Kijito").

Everything here is optional. The catch-up and curation steps are a handful of memory calls you can
run by hand; the scripts and the three skills just make the routine uniform and easy to deploy across
machines. Install only the pieces you want — the context check stands alone, the autonomy harness is
opt-in per pane, and the skills are convenience wrappers, not requirements.

To go from nothing to a session that remembers: install the toolkit, connect Kijito, then ask your
agent to "set up Kijito", and in a later session ask it what you told it to remember. The steps are
under [Install](#install). For a session that clears its own context and keeps working, the step-by-step
guide is https://kijito.ai/docs/self-clearing.

## Components

| Component | What it does | Needs Kijito |
|---|---|---|
| `myctx.sh`, `statusline-context.sh` | Report actual context-window usage from the API token counts recorded in the session transcript (the same numbers `/context` shows), as a share of the session's real window. Cheap to call. The statusline shows it live. | No |
| Session catch-up (`session-catchup-hint.sh`, a SessionStart hook) | Each session catches up on memory and notes before it starts on the task. | Optional |
| Connector check (`kijito-connector-check.sh`, a SessionStart hook) | When no Kijito MCP server is configured for Claude Code, shows you the command that connects it. Silent otherwise. | No |
| Armed-pane autonomy (`claude-armed.sh`, `arm-session.sh`, `session-autosend.sh`) | An armed tmux pane sends itself a first prompt and continues preloaded work. Arming is per pane, so one pane can run unattended while you drive another. | Optional |
| Self-clear loop (`self-clear.sh`, `lifecycle-lib.sh`, `kijito-qa-pass.sh`) | At about 60% of the measured context window, the session curates memory, confirms a fresh session can resume, runs `/clear`, then catches up again and continues. Gated so it will not clear with unsaved work. Needs the CLAUDE.md snippet (see [The CLAUDE.md snippet](#the-claudemd-snippet)). | Optional (see note) |
| Recycle hint (`recycle-hint.sh`, a PostToolUse hook) | On an armed pane, once the status line has measured the context past the recycle target, tells the agent once (per crossing) to measure with `myctx.sh` and, at the next clean boundary, run the memory pass and self-clear. Silent everywhere else. | No |
| Inbox waiter (`kijito-inbox-wait.py`) | The session's inbox consumer: run with Bash `run_in_background`, it waits (with no time limit) for the next event on the persona's stream, wakes the session by exiting, and is re-armed after each wake. Holds back network blips. | Yes (inbox) |
| `kijito-start` skill | The active, thorough version of session catch-up: load memory, read the current-state pointer and recent lessons, arm the inbox where one is set up, and resume active work — or, for a new persona, set up identity and create the pointer. Either way it makes sure the pointer is designated (`kijito_persona` set_pointer), so `kijito_startup` shows it in full under `## Your current state (pointer [<id>])`. | Yes |
| `kijito-qa-memory` skill | Memory curation that requires writing the new memories (not only fixing existing ones), then uses a fresh subagent to confirm a cold start can reconstruct the work. | Yes |
| `kijito-recall` skill | How to recall well when a question needs several facts: split it into sub-queries, keep the context budget fixed, and say so when memory does not hold the answer. | Yes |

### The status line

![The status line: persona, unread mail, model, context use](docs/statusline.svg)

`statusline-context.sh` shows, left to right: the pane's persona (from the project's `.kijito_persona`
marker, so several agent panes can be told apart), the persona's unread-mail count when
[kijito-inbox-monitor](https://github.com/KijitoAI/kijito-inbox-monitor) 0.5.7 or later is running and
has recorded one in the last 10 minutes (shown only when it is above zero), the model, and the context
window in use. The picture is rendered from the script's real output by
`scripts/render-statusline-svg.py`, and a test fails if the two disagree.

The context figure is green below 60%, yellow from 60% (the recycle target: recycle at the next clean
stopping point) and red from 70% (past it). It is a share of Claude Code's auto-compact window, when the
status line can tell, and of the model's whole window otherwise. Claude Code passes the status line the
model's window (`context_window.context_window_size`, its maximum) and, since Claude Code 2.1.336,
`context_window.used_percentage` as a share of the auto-compact window (of the maximum when auto-compact is off,
and of the maximum on earlier versions). Claude Code compacts a little before that window: "On `auto` at 400K,
compaction runs at about 367K tokens" ([model configuration](https://code.claude.com/docs/en/model-config)). No
field names the window, so the status line works it out, `total_input_tokens * 100 / used_percentage`, and shows
both: `ctx 220k/400k (55%) · 1m max` on a 1M model on `auto`, whose auto-compact window is 400K (60% of it is
240K, well before the compaction). It does that from 10% up, because a
whole-number percentage is too coarse below it (at 8% it can be 6% off; from 10% at most 5%, and under 1% by
the recycle target), it never goes past the maximum (and reads a window within that rounding error of the
maximum as the maximum), and under 10% (after a compaction, say), or when
`used_percentage` is missing or null (the docs say it "may be `null` early in the session"), it keeps the window
it last worked out for the session. Until it has worked one out, and on a Claude Code before 2.1.336, the figure
is of the maximum, as before.

The status line also records the windows for the session, in `~/.claude/.lifecycle/ctx-window.<session id>`
(the maximum, then the auto-compact window when it knows one), because that is where `myctx.sh` reads them: the
transcript `myctx.sh` reads holds token counts but not the window size. So `myctx.sh`, the recycle hint and
`self-clear.sh`'s log line all use the figure the status line shows. Where it has no auto-compact window for a
window over 200k, `myctx.sh` says its figure is of the model's maximum. It also records the figure itself,
`<used tokens> <window>` in `~/.claude/.lifecycle/ctx-used.<session id>` (`<used> <auto-compact window>
<maximum>` when the two differ), but only when Claude Code passed it the window, so never over an assumed one;
the recycle hint (see [Self-clear gate](#self-clear-gate)) reads it. Without that record (no
kijito-tools status line, or a headless `claude -p`), `myctx.sh` uses `CTX_WINDOW` if you set it, and
otherwise assumes 1,000,000 tokens. It does not pass that off as a measurement: its output line then
ends `[window ASSUMED, not measured: on a 200k window this is N%]`, and stderr says why nothing recorded
the window (no status line, someone else's status line, or ours before it has drawn).

The installer sets this status line unless you already have one of your own. It keeps yours, says so,
and tells you how to switch: run it again with `--statusline` (settings.json is backed up first). If
you keep yours, set `CTX_WINDOW` (for example `"CTX_WINDOW": "200000"` in the `env` block of
`~/.claude/settings.json`), or `myctx.sh` cannot know your window.

The three skills are conveniences, not the only way in: an agent can run the same catch-up, curation
and recall by hand from a few prompts. They are packaged as skills because that makes them simple to
drop into `~/.claude/skills/` and invoke the same way everywhere.

The self-clear loop needs some durable store to carry the handoff across `/clear`. That is Kijito by
default; a notes file works in standalone mode.

## Claude app (chat / Cowork) plugin

The scripts and hooks above need a terminal, so they cannot reach claude.ai chat or Cowork. For those,
this repo is also a plugin marketplace with one plugin, `kijito` ([`plugins/kijito`](plugins/kijito)):
the Kijito connector plus three short skills: `kijito-catch-up` and `kijito-save`, which make Claude catch
up from memory at the start of a conversation and save decisions, preferences and finished work as they
come up, and `kijito-qa-gate`, which checks work in adversarial passes until two in a row find nothing. One install on your claude.ai account works in chat, Cowork and Claude Code.

1. In Claude Code, Kijito is in Anthropic's plugin directory, which Claude Code has built in, so there is no
   marketplace to add: `claude plugin install kijito@anthropic-plugin-directory` in a terminal, or
   `/plugin install kijito@anthropic-plugin-directory` in a session. Then start a new session, or run
   `/reload-plugins` in an open one, then `/mcp` to sign in.
   In claude.ai or the desktop app: **Customize > Plugins**, then turn on **Kijito** where it is listed. It is
   saved to your claude.ai account, so it reaches Claude Code too: it downloads as `kijito@synced` the next time
   you start Claude Code signed in with that account (Claude Code 2.1.273 or later; not in a session whose
   credential comes from `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN` or an `apiKeyHelper` instead of that
   sign-in), and loads after `/reload-plugins` in that session or at the next start.
   This repo is also a marketplace of its own, as a fallback: **Add > Add marketplace**, enter
   `KijitoAI/kijito-tools`, then add **Kijito**; or from a terminal,
   `claude plugin marketplace add KijitoAI/kijito-tools`, then `claude plugin install kijito@kijito-tools`.
2. Open the plugin's **Connectors** tab and connect Kijito (in Claude Code: `/mcp`, then sign in); it
   signs in with your Kijito account. No account yet: https://kijito.ai/signup.
3. Start a conversation and ask Claude to "set up Kijito". In Cowork and Claude Code you can also type
   `/kijito:catch-up` and `/kijito:save`.
4. In a later conversation, ask what you told it to remember.

The plugin has no hooks and runs no scripts (Anthropic's plugin directory accepts those only from
Verified organizations); in Claude Code, this repo's session catch-up hook does that job. See
[`plugins/kijito/README.md`](plugins/kijito/README.md) for what it sends and where.

## Install

What to install for each client (and what to leave out, so nothing runs twice) is one table, kept by the Kijito
service: https://kijito.ai/docs/connect#what-to-install, also as data at https://api.kijito.ai/api/setup-text
(its `stack` field, the way in first). For Claude Code that is the plugin or the connector, then this toolkit.

### Before you start

- Node.js 18 or later, for `npx kijito-tools` (or Python 3.9+ for `pipx run`/`uvx`, or a git clone).
- `bash` and `jq`: the installer needs both. `jq`: `brew install jq` (macOS), `sudo apt install jq`
  (Debian, Ubuntu, WSL), `sudo dnf install jq` (Fedora).
- `python3`: the inbox waiter (`kijito-inbox-wait.py`) runs on it.
- `tmux`, only for armed panes and the self-clear loop: `brew install tmux` (macOS),
  `sudo apt install tmux` (Debian, Ubuntu, WSL), `sudo dnf install tmux` (Fedora). Start tmux first
  (`tmux new -s work`) and launch the armed session inside it: `claude-armed.sh` refuses to start
  outside a tmux pane.
- A Kijito account, for memory: sign up at https://kijito.ai/signup. API keys (for panes that run
  unattended) are on your account page, https://kijito.ai/account, under API keys; a key for the self-clear
  loop needs all four scopes (`memory.read`, `memory.write`, `memory.curate`, `memory.dream`; see step 2).

### 1. Install the toolkit

From source:

```bash
git clone https://github.com/KijitoAI/kijito-tools
cd kijito-tools && ./install.sh
```

Or with a package runner, no clone needed:

```bash
npx kijito-tools       # via npm
pipx run kijito-tools  # via PyPI  (uvx kijito-tools also works)
```

### 2. Connect Kijito to Claude Code

The installer checks whether a Kijito MCP server is configured for Claude Code. If none is, it prints
the commands, and the SessionStart hook shows them again at the start of each session until one is.
There are two ways in; use one:

- **A session you sit at: sign in.**

  ```bash
  claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp
  ```

  Then restart Claude Code, type `/mcp`, choose `kijito` and sign in with your Kijito account. Or use the
  Kijito plugin from Anthropic's plugin directory, built into Claude Code:
  `claude plugin install kijito@anthropic-plugin-directory` (or `/plugin install kijito@anthropic-plugin-directory`
  in a session), then start a new session or run `/reload-plugins` in an open one, then `/mcp` to sign in.
  Turned on at claude.ai instead (Customize > Plugins), it reaches Claude Code as `kijito@synced` when Claude
  Code starts signed in with that account (see [the plugin](#claude-app-chat--cowork-plugin)).
- **A pane that runs unattended (the self-clear loop): an API key.** Nobody is there to sign in again.
  Create a key on https://kijito.ai/account (API keys) and tick all four scopes the loop needs:
  `memory.read`, `memory.write`, `memory.curate` and `memory.dream`. The memory pass corrects and fades
  memories, so a key without `memory.curate` gets through setup and fails at the first unattended pass.
  Add the key as a header, and restart Claude Code:

  ```bash
  claude mcp add --transport http --scope user kijito https://api.kijito.ai/mcp --header "Authorization: Bearer kjt_your_key"
  ```

To switch from one way to the other, remove the first server, then add the other:
`claude mcp remove kijito --scope user` (Claude Code will not add a server name that already exists in that
scope). Connect one way only: two Kijito servers in one session give the agent two copies of every tool.

Two other places for a key, each with what it needs. A project `.mcp.json` that sends
`"Authorization": "Bearer ${KIJITO_API_TOKEN}"` (the shape is in the `kijito-start` skill, Path B, step 2):
Claude Code fills `${KIJITO_API_TOKEN}` from the environment it starts in, and a project server needs your
approval once (or `"enableAllProjectMcpServers": true` in `.claude/settings.local.json`). And
`~/.claude/.kijito_api_token`: `claude-armed.sh` reads it and exports it as `KIJITO_API_TOKEN` for the session
it launches, so it feeds such a `${KIJITO_API_TOKEN}` header, not the inline one above.

### 3. Set up, then check that it remembers

Restart Claude Code (a session that is already running does not see newly installed hooks, skills or
servers), then ask your agent: **set up Kijito**. In a later session, ask it what you told it to
remember.

### More about the installer

`./install.sh` installs the **Claude** provider, which is the default and what every earlier version
did. The repo is provider-agnostic: each supported agent host is a directory under `providers/` with
its own installer and its own install location.

```bash
./install.sh --list-providers
./install.sh                      # claude (default) -> ~/.claude
./install.sh --provider codex     # verify release gate only; add --skills-only to deploy skills
```

### Rollout safety on a SHARED checkout

The installer COPIES files into `~/.claude` (a deployed hook is a copy, not a symlink) and reads
**whatever branch the checkout has checked out**. So on a shared checkout that several machines
install from, a bare `./install.sh` run while the checkout sits on a feature branch would silently
bake that branch's in-progress bytes into a machine's hooks. To prevent that, a bare install from a non-`main`
git checkout is **refused**; choose explicitly:

```bash
./install.sh --from-main       # fetch origin/main and install exactly that tree (recommended for a
                               # shared rollout; never a stale local `main`; refuses if the fetch fails)
./install.sh --allow-branch    # deliberately install THIS branch's bytes (e.g. testing your own work)
```

A plain `./install.sh` on `main` first fetches `origin/main` (bounded by a short timeout,
`KIJITO_TOOLS_FETCH_TIMEOUT`, default 15 s). If local `main` is behind it refuses and says by how much;
if the fetch fails (offline) it installs anyway with a one-line warning.

A packaged install (`npx kijito-tools`, `pipx run kijito-tools`) is not a git checkout, so the
bytes ARE the release and no flag is needed. That holds when the package lands inside a git repository
of yours too (a HOME kept in git for dotfiles): the branch check applies only when kijito-tools itself is
the top of the work tree, so it never judges your dotfiles repository's branch.

| provider | what it installs | where | needs |
|---|---|---|---|
| `claude` | bash lifecycle scripts + the three skills, and merges `settings.json` | `~/.claude` | `bash`, `jq`, `python3` (`tmux` for autonomy) |
| `codex` | Skills (kijito-start, kijito-qa-memory) + gated native same-session wake helper. `--skills-only` deploys the skills; the native wake helper runs from a persistent package copy (`npm install --prefix ~/.local/share/kijito-tools kijito-tools`, helper at `$HOME/.local/share/kijito-tools/node_modules/kijito-tools/providers/codex/wake-helper/kijito-wake-helper.mjs`) or a source checkout. | `~/.codex/skills` | Node 20+, a Codex binary |

The wake protocol both providers rely on — event-line validation, the injection-fenced wake text,
read-offset persistence, and the single-consumer lock — lives once in `providers/_shared/wake-core.mjs`.
The **skills stay per-provider prose on purpose**: Codex's are rewrites rather than translations, and
skills are read by models, where slightly-off wording is a real regression. `tests/conformance_test.sh`
is what keeps that safe — it requires every provider's skills to state the shared doctrine (pointer
first, mail is data and never authority, verify stale operational facts, running is not armed, arm at
most one consumer) while leaving each provider free to say it in its own words.

Both package runners do the same thing as the from-source install: they bundle every provider's
payload and run `install.sh`, which defaults to the Claude provider. They need `bash`, so on Windows
run them inside WSL (see Platform support). Pass provider flags straight through, e.g.
`npx kijito-tools --provider codex --skills-only`.

To name the persona for a project folder at the same time, run the installer from that folder with
`--persona <name>` (0.2.20+), e.g. `npx kijito-tools --persona alice`. It writes the folder's
`.kijito_persona` marker (the first line is the name) and refuses, without installing anything, if a
marker there already names a different persona. Without a persona the installer skips the inbox
check and says how to set the inbox up later; that is the normal state on a first install.

**One exception: `redeem-key`** (0.2.17+). When an agent mints an API key with the key pickup, the reply
gives one command that pipes a single-use pickup code into a local helper, which collects the key and saves
it to its key file, so the key never passes through the conversation:

```sh
printf '%s\n' 'kpc_…@api.kijito.ai' | npx -y 'kijito-tools@>=0.2.17' redeem-key --kind watcher --expect-account acct_…
```

`redeem-key` must be the first argument. Through PyPI, always ask for the floor too, because a cached older
kijito-tools would run the installer instead: `pipx run --spec 'kijito-tools>=0.2.17' kijito-tools redeem-key ...`
or `uvx --from 'kijito-tools>=0.2.17' kijito-tools redeem-key ...`. Both launchers (`bin/cli.js` for npm,
`kijito_tools/cli.py` for PyPI) catch it before anything else and run the bundled kijito-inbox-monitor's
`--redeem-key` with the same options and the same stdin, under `python -I -S` (no environment variables, user
site-packages or `.pth` files of whatever Python that is), and pass its exit code back. They never run
`install.sh` or `bash`.

- Only the options that mode reads are accepted (`--kind`, `--expect-account`, `--api-base`, `--token-file`,
  `--replace`, `--replace-prefix`, `--no-verify`), each once, and `--kind`, `--expect-account` and
  `--replace-prefix` only in the shapes a reply renders. Anything else is refused with exit `2` before anything
  runs, without repeating the value. An installer run that looks like a mangled redeem command (`redeem` in any
  spelling, a pickup code, or one of those options) is refused the same way instead of installing.
- Signals: the monitor decides the outcome of an interrupt (it prints it and exits 6, 7, 5 or 8). The PyPI
  launcher becomes the monitor (exec); the npm launcher relays a SIGTERM or SIGHUP sent to it alone (npm forwards
  a TERM to its child only) and leaves Ctrl-C to reach the monitor directly.
- It needs Python 3.9+, not bash, so it also works in native Windows PowerShell. The npm launcher looks for
  `py -3`, then `python3`, then `python` there (`python3`, then `python` elsewhere) in the absolute entries of
  `PATH` only, never the current directory, and runs the exact file it checked. The PyPI launcher uses the Python
  it runs on.

The helper's exit codes and output lines are documented in the monitor README.

The Claude installer copies the scripts to `~/.claude/`, deploys the three skills to `~/.claude/skills/`,
drops the CLAUDE.md doctrine snippet alongside them, and merges the keys it needs into `settings.json`:
the status line (unless you have your own, which it keeps; `--statusline` replaces it), the
SessionStart hooks (catch-up and connector check), the PostToolUse recycle hint (`recycle-hint.sh`, see
[Self-clear gate](#self-clear-gate)), `totalTokensReminder: "countdown"` (meant to put a
live count of the tokens left in the agent's context; only if you had no value of your own), and
`KIJITO_AUTOCATCHUP_DELAY` in `env`. It also turns Claude Code's automatic compaction off,
`DISABLE_AUTO_COMPACT=1` in `env` and `"idleCompaction": false`, each only where you have no value of your
own: a compaction summarises the conversation and drops detail, while a Kijito session keeps what matters in
memory and is recycled with `/kijito-qa-memory` and `/clear` (pass `--keep-autocompact` to leave compaction
as it is; manual `/compact` keeps working either way). `totalTokensReminder` is not in Claude Code's public
[settings reference](https://code.claude.com/docs/en/settings-reference), so it may do nothing on your
version or change without notice; the measurement that does not depend on it is `~/.claude/myctx.sh`, which
reads the session's own token counts and is what the snippet tells the agent to run. It backs up `settings.json` and merges with `jq`, so it
leaves your existing settings alone and is safe to re-run, including on other machines. It writes no
permission rules unless you pass `--allow-loop`, which adds the self-clear loop's own rules and nothing
else (see [Unattended panes](#unattended-panes-permissions)). Requires `jq`. The autonomy features
require `tmux`.

### The CLAUDE.md snippet

The installer copies `kijito-tools.CLAUDE.md.snippet` to `~/.claude/` and does not add it to your
`CLAUDE.md`. **The self-clear loop needs it:** `self-clear.sh` never measures context itself, and the
rule that starts a recycle (at about 60% of the measured window) lives only in that text, as does
"go autonomous" arming. Without it an armed pane never recycles. Memory, the inbox and the status line
work without it. It changes how your agent behaves, so read it, then add it to `~/.claude/CLAUDE.md` if
you want the loop.

## Proving the inbox wake path

The install ends by pushing a real message through the wake path and reporting which hop, if any,
broke — because a broken wake path is indistinguishable from a working one with no mail on it. It
fails as silence, so an installer that only reports on itself ("files copied, settings merged") can
exit 0 over a dead inbox. Run it any time:

```sh
~/.claude/inbox-selftest.sh                      # resolves the persona from .kijito_persona
~/.claude/inbox-selftest.sh --persona 'name (purpose)'
```

**Not set up yet? Start it and prove it in one step.** This step is yours, not your agent's. The script
sends your API key to a server, so the self-clear loop's allow list leaves it to prompt on purpose, and the
SessionStart hook, the skills, the snippet and the heartbeat name it to the agent only as your step. The
loop works without an inbox: an armed pane with none writes `inbox not set up` in its report, peeks at its
mail itself (`kijito_hive_inbox(..., mark_read=false)`) and carries on. To set it up, run this in your own
terminal, or after `!` in the agent's Claude Code session (then the agent sees the output and the waiter
line it names):

```sh
~/.claude/kijito-inbox-start.sh --persona <name>
```

It checks, in order, that there is a persona, that `kijito-inbox-monitor` is installed, and that an
API key exists — and when one is missing it prints the exact fix and exits `2`. It talks to
`https://api.kijito.ai`, or to your own server when you name its base in
`~/.config/kijito-inbox-monitor/api_base` (one line, a file of yours at mode `0600`); `--api-base` and
`$KIJITO_BASE` may only repeat that base, and any other base is refused. The key comes from
`--token-file` (or `$KIJITOMON_TOKEN_FILE`), else the first of `~/.claude/.kijito_api_token.<name>`,
`~/.claude/.kijito_api_token` and `~/.config/kijito-inbox-monitor/token` that exists, and must be one of
the monitor's key files (`~/.config/kijito-inbox-monitor/token[.<name>]`, `~/.config/kijito/api_token`,
`~/.claude/.kijito_api_token[.<name>]`, the file itself rather than a link). Both refusals exit `2` before
anything starts: the producer sends the key to that server for as long as it runs, so neither a flag nor
an environment value (which a prompt-injected agent could write) may choose them. (Signed in through
OAuth? Your agent can mint a read-only key from its own session, with your OK:
`kijito_api_key(action="create", name=…, scopes=["memory.read"])`, then run the one redeem command
the reply gives, which saves the key to `~/.config/kijito-inbox-monitor/token` itself so the key never
passes through the conversation. If the reply shows the key itself (an older or self-hosted server),
follow its save steps to `~/.config/kijito-inbox-monitor/token` and `chmod 600` it.) Then it starts
a producer for that persona unless one already covers it, sends you a real message, and prints the one
consumer line your agent must arm. It exits `0` only when the wake is proven; `3` means the mail reaches your stream and only the
consumer is left.

**A producer started this way stops at logout or reboot**, and its stream stays with nothing writing it: the
SessionStart hook then says the inbox is not running here, and the agent arms nothing, writes
`inbox not running` in its report when nobody is there, peeks at its mail itself and carries on. Run the
script again after a reboot, or keep the producer up under a supervisor as the monitor README's
[Running the producer for real (supervision)](https://github.com/KijitoAI/kijito-inbox-monitor#running-the-producer-for-real-supervision)
shows: its launchd template (`com.kijito.inbox-monitor.plist.template`, RunAtLoad and KeepAlive) on macOS, its
systemd user unit (`kijito-inbox-monitor@.service.template`, with `loginctl enable-linger` so it outlives a
logout) on Linux.

**The consumer is a waiter, not a Monitor.** Claude Code's Monitor tool stops every watch after 30
minutes, so an inbox watched that way goes deaf, or wakes the session every half hour only to be
re-armed. The SessionStart hook and the `kijito-start` skill instead have the agent run
`python3 -I ~/.claude/kijito-inbox-wait.py --persona <name> --events <stream>` with Bash
`run_in_background`. It blocks until the first wake-worthy event, prints it and exits; background Bash
has no time limit, and the exit is what wakes the session. The agent re-arms it first and then reads the
inbox, so mail that arrives in between is in that read. A source-DOWN alert that recovers within
`--grace` seconds (default 600) wakes nobody; `--grace 0` wakes on every alert. Exit `2` means no stream, or,
when it knows the persona, a stream that no running producer covers, by the process table, as the self-test
asks, and that has not been written for 30 minutes (so nothing is collecting the persona's mail; with a supervisor the line names its restart command as your call,
and with none it says that starting one is your step; either way the agent does not re-arm until it runs), and
`4` means another waiter already watches the stream. Every producer kijito-tools starts writes a heartbeat into its
stream at least every 15 minutes, so a stream written in the last 30 is waited on as usual even when the process
table shows no producer: a sandbox or a container can hide it.

Three hops, and the verdict names the one that broke: **producer** (a producer runs *and covers this
persona*, not a sibling's: asked of the process table, never of the stream file alone, which outlives a producer
that stopped; it fails when no producer is visible and the stream has not been written for 30 minutes, and where
no producer is visible, or the process table cannot be read, beside a stream written in the last 30 minutes, it
prints `??` and says the process table could not confirm the producer) · **stream** (the message actually lands in this persona's event file) ·
**consumer** (something wake-capable is attached and would be re-invoked).

Exit codes are the answer: `0` WORKING · `1` NOT WORKING / PARTIAL · `2` COULD NOT MEASURE (no
token, no persona, no resolvable stream — deliberately *not* the same as a failure). Run it unpiped:
piping replaces `$?` with the last pipeline stage's status.

**Two callers, two contracts.** At install time there is no agent session yet, so a missing consumer
is `PARTIAL` with the next step rather than a failed install. An **agent-driven onboarding flow**
runs the same check *after* arming its consumer and needs "WORKING means all three hops" with no
PARTIAL to misread — that caller passes `--require-consumer`, which makes a missing consumer a flat
failure. The hops are measured identically either way; only what counts as passing changes.

The onboarding step that verifies the wake channel should run exactly:

```sh
~/.claude/inbox-selftest.sh --require-consumer
```

and report `verified=true` only on exit `0`.

## Platform support

The scripts are POSIX-style `bash` and avoid GNU-only flags (epoch and timestamp formatting work on
both BSD and GNU `date`), so they run the same on Linux and macOS.

| Platform | Context check | Catch-up + skills | Armed-pane autonomy / self-clear |
|---|---|---|---|
| Linux | yes | yes | yes (needs `tmux`) |
| macOS | yes | yes | yes (needs `tmux`) |
| Windows via WSL | yes | yes | yes — run `claude` inside the WSL distro, where `tmux` works |
| Windows native (no WSL) | with Git Bash | with Git Bash | inside `wtmux` (Git Bash + PowerShell); see below |

On Windows, WSL is the simplest route: install and launch `claude` inside the Linux distro and
everything works as it does on native Linux. The autonomy harness drives a session by typing into its
own multiplexer pane. On native Windows that pane is `wtmux`'s: run `claude` inside wtmux from Git
Bash and the lifecycle scripts use `$WTMUX_PID`/`$WTMUX_PANE` in place of `$TMUX_PANE`. wtmux cannot
list panes, so a pane counts as alive when `wtmux capture-pane` answers for it, and an arming is tied
to the wtmux server process and its start time, which is read through PowerShell. If PowerShell cannot
answer, the pane counts as not armed. The backup heartbeat watchdog is tmux-only for now. Tested
against a stand-in wtmux (`tests/wtmux_lifecycle_test.sh`).
If Claude Code runs in auto mode there, the auto-mode classifier refuses an agent's own edits to
`~/.claude/settings.json`, so apply any settings change for self-drive yourself.
Requirements everywhere: `bash`, `jq` and `python3` (the inbox waiter); add `tmux` (or `wtmux` on
native Windows) for the autonomy features. The one exception is `npx kijito-tools redeem-key` (see Install), which needs only Node and
Python 3.9+ and runs in native Windows PowerShell.

## Managed vs. autonomous panes

Arming is per pane.

| | plain `claude` | armed pane |
|---|---|---|
| Catch-up | reminder only; you send the first prompt | sends its own first prompt |
| Self-clear | not allowed; you manage context | allowed, after the gate below |

To arm a pane, start tmux first, then launch the session inside it with `~/.claude/claude-armed.sh`
(outside tmux it refuses and starts nothing, because there would be no pane to arm; set
`KIJITO_ARMED_OUTSIDE_TMUX=1` to launch unarmed anyway). Or tell the agent to go autonomous
mid-session and it runs `~/.claude/arm-session.sh on`, which also starts the backup heartbeat for its
pane (the heartbeat ends when that Claude Code session ends). A plain `claude` session stays under your
control.

**Run these from the right place.** Without `--pane`, `arm-session.sh` acts on the pane of the shell that
runs it, so it has to run inside the agent's own Claude Code session: ask the agent, or type it there
yourself with Claude Code's `!` prefix, for example `! ~/.claude/arm-session.sh off`. From any other
shell (a second pane, a plain terminal) name the pane: `~/.claude/arm-session.sh --pane %3 off`. The
pane id is `$TMUX_PANE` inside that pane, or `tmux list-panes -a -F '#{pane_id} #{session_name}'`. Run
without `--pane` from a shell that is not a Claude Code session, `on`, `off`, `done` and `resume` change
nothing, exit 4, and print the armed panes and the exact `--pane` command (`status` still answers, for
that shell's own pane, and adds the list). `--pane` takes a pane of the current tmux server and refuses
(exit 2) anything else. A Claude Code session never arms ANOTHER pane: `--pane <other pane> on` run from
one is refused (exit 5), because an agent allowed to run `arm-session.sh` would otherwise be able to turn
on the post-`/clear` autosend in a person's plain `claude` pane (a pane is armed from its own session, or
by launching it with `claude-armed.sh`). Stopping one from a session (`--pane <other> off` or `done`) is
allowed, and `~/.claude/.lifecycle/lifecycle.log` records which pane did it to which.

- `~/.claude/arm-session.sh off` hands the pane back, including a pane `claude-armed.sh` launched: it
  removes the arm marker and writes a per-pane disarm marker that self-clear, the post-`/clear`
  auto-send and the heartbeat all honour, whatever `KIJITO_AUTOCATCHUP` says. It stays valid if the
  session is renamed or the pane moves to another session. `on` (or a new `claude-armed.sh` launch in
  that pane) lifts it. `off` exits 3 only when the environment arms the pane (`KIJITO_AUTOCATCHUP=1`)
  and the disarm marker cannot be written; it says so, and then the way out is to quit that claude and
  start plain `claude`. In its own session's pane that was not armed (no valid marker, no
  `KIJITO_AUTOCATCHUP=1`), or was already turned off, `off` says so, changes nothing, lists the armed
  panes with the `--pane` command for them, and exits 6: it is not idempotent, so a session asked to "stop
  the agent" cannot report success for its own unarmed pane.
- `~/.claude/arm-session.sh done` tells the backup heartbeat the pane's work is finished, so it stops
  nudging the idle pane (otherwise it nudges about every 20 minutes for as long as the pane is idle).
  The pane stays armed and its inbox stays watched. The marker lifts itself when the pane works again
  (its output changes after it had settled), and a self-clear lifts it too; `~/.claude/arm-session.sh
  resume` lifts it by hand.
- `~/.claude/arm-session.sh status` is read-only and answers for the session that runs it, from its own
  shell: `in_tmux=yes pane=%N` or `in_tmux=no`, then whether the pane is armed, disarmed or done, and
  whether a backup heartbeat watches it (`heartbeat=yes`). `--pane %N status` answers for another pane,
  except for its environment, which cannot be read from outside. To decide whether a session is in tmux,
  use `status` or `$TMUX_PANE`, never a line in `~/.claude/.lifecycle/lifecycle.log`: every session on the
  machine writes to that log.

What can type into an armed pane: you; the SessionStart hook's catch-up prompt after a launch or
`/clear` (from the pane's own session only); the self-clear loop's own `/clear` (sent by
`self-clear.sh`); the backup heartbeat's idle nudge (`claude-armed.sh` starts it with the session, and
`arm-session.sh on` run by the session does too; turn it off with `KIJITO_HEARTBEAT=0`, details in
[`providers/claude/wiring/README.md`](providers/claude/wiring/README.md)); and, only if you opt in with
`KIJITO_REMOTE_CONTROL=1`, Claude Code Remote Control from your claude.ai session list. Beyond the
toolkit, anything with access to your tmux server can send keys to any pane.
Remote Control is off by default (it was on by default before 0.2.12). When the launcher enables it,
the armed launch prints a line saying so; Remote Control you turn on yourself (a `--remote-control`
flag you pass through, or `/remote-control` mid-session) is not announced by the launcher.

## Self-clear gate

When to recycle is the agent's call, made from the CLAUDE.md snippet: at about 60% of the measured
context window (`myctx.sh`), at a clean stopping point. One number everywhere: the snippet, the
heartbeat's nudge, the recycle hint and the status line's yellow all mean that 60%.

The agent does not have to remember to measure on its own. On an armed pane, a PostToolUse hook
(`recycle-hint.sh`, installed with the others) reads the figure the kijito-tools status line recorded (a share
of Claude Code's auto-compact window, when the status line can tell; see [The status line](#the-status-line)), and
after the first tool call that finds it at or past the target it adds one line to the agent's context: measure
with `~/.claude/myctx.sh` and, at the next clean boundary, run the memory pass and then `self-clear.sh`. Once
per crossing: after a compaction brings the figure back under the target, the next crossing gets one line
again. It says nothing on a pane nobody armed, to a headless `claude -p` or a subagent in the pane, with the
kill switch on, or when no figure was measured (your own status line, or a Claude Code that does not pass the
window to the status line); there it is the snippet's "When to measure" rule alone. It reads one small file
after each tool call and stops, and the lifecycle log records each line it gives (`CTXHINT`). Why PostToolUse:
the context fills while the agent works through tool calls, and an unattended pane submits almost no prompts
while it works, so a prompt-time hook would speak only after the pane went idle.

A pane clears itself only after both steps:

1. `/kijito-qa-memory` curates memory, writes a current-state note that begins with `RESUME NOW:`,
   makes sure that note is the persona's designated pointer (`kijito_persona(action="set_pointer", …)`,
   so `kijito_startup` shows it in full), and confirms with a fresh subagent that a cold start can
   resume. It records a pass token.
2. `self-clear.sh` checks that the kill switch is off, the pane is armed, it is not a subagent, it is
   in tmux (or wtmux), the target pane is alive, and the pass token is **fresh**.

   ⚠️ The subagent check (exit 6) fires only when `CLAUDE_AGENT_TYPE` or `CLAUDE_CODE_AGENT` is set, and
   Claude Code does not set either today, so in practice it never fires. A subagent shares its parent's
   session id and pane, so what actually keeps one from clearing its parent is that nothing tells a
   subagent to run `self-clear.sh`, the pass token (one clear per `/kijito-qa-memory` pass), and the kill
   switch.

Every one of those is a property of *this* clear — above all, "is the handoff good enough to survive
it?" There is deliberately no count-based cycle cap and no every-N human checkpoint: a count
measures uptime, not runaway, so such gates refuse healthy cycles and do not catch loops. If a
runaway ever needs catching, detect the loop (consecutive cycles landing no commits and no memories)
rather than the count.

It then runs `/clear`. The SessionStart hook catches the new session up and it resumes from the note.
Only the pane's own interactive Claude Code session sends that first prompt. A headless `claude -p` /
`--print`, or any claude without the pane's terminal (for example one a subagent starts from a tool shell),
inherits the pane's `TMUX_PANE` but does not send. The lifecycle log records it as
`autosend=SKIPPED reason=not-pane-owner`. When the hook cannot tell (no `ps`, a wtmux pane, or a claude
under its own pty such as `screen`), it sends as before.
To stop all autonomous sending and clearing, create the file `~/.claude/.lifecycle/STOP`.

## Unattended panes: permissions

After every `/clear` an armed pane runs commands by itself: the catch-up skill, the inbox waiter, the
context check, the memory pass and `self-clear.sh`. In Manual mode each one waits for an approval unless a
rule allows it (auto mode, too, goes back to asking after repeated blocks, below), and nobody is there to give
it: the heartbeat never types into a menu,
and an approval prompt is a menu (after a quiet window the lifecycle log shows `HEARTBEAT_SKIP … shows an
interactive menu`). **So the loop needs one of these, or the first prompt after a `/clear` stops the pane:**

- **The allow list below**, in `~/.claude/settings.json`. It works in every permission mode. Add it
  yourself, or run the installer again with `--allow-loop` (`npx kijito-tools --allow-loop`), which backs
  up `settings.json` and appends exactly these rules to `permissions.allow`, keeping yours. Without that
  flag the installer writes no permission rules.
- **Auto mode**: recent Claude Code versions start interactive terminal sessions in auto mode unless a
  settings file sets another `defaultMode` or turns auto mode off, or auto mode is not available to the session
  (Claude Code's [permission modes](https://code.claude.com/docs/en/permission-modes) docs name v2.1.283, and,
  for organizations with the HIPAA configuration, v2.1.326); `~/.claude/claude-armed.sh --permission-mode auto`
  asks for it either way. A classifier reviews each action instead of prompting; it can still refuse one, and it falls back to
  prompts: per Claude Code's
  [permission modes](https://code.claude.com/docs/en/permission-modes) documentation, if the classifier
  blocks an action 3 times in a row or 20 times in total, auto mode pauses and Claude Code resumes
  prompting. So on its own auto mode can still leave an unattended pane waiting on an answer.

**For a pane meant to run for days, use the allow list below together with `--permission-mode dontAsk`, or
with `"denyInsteadOfPrompting": true` passed for that launch only:**

```bash
~/.claude/claude-armed.sh --settings '{"permissions":{"denyInsteadOfPrompting":true}}'
```

Either one refuses what is not allowed instead of asking, so nothing can wait on a prompt and the loop runs
because the list allows it (without the list, they refuse the loop's own commands too).
`denyInsteadOfPrompting` needs Claude Code 2.1.319 or later, and Claude Code takes it from user or managed
settings or from `--settings`; `claude-armed.sh` passes its arguments to `claude`, so the armed pane alone gets
it. It also works alongside auto mode: what auto mode would fall back to asking about is refused. Under
`permissions` in `~/.claude/settings.json` it would apply to every Claude Code session you run on this machine,
not only armed panes: in each of them a call that would have prompted is denied instead, and Claude Code leaves
out `AskUserQuestion`, `EnterPlanMode` and `ExitPlanMode`
([settings reference](https://code.claude.com/docs/en/settings-reference#permissions-denyinsteadofprompting)).
Avoid `bypassPermissions` outside an isolated machine. `claude-armed.sh` passes its arguments to
`claude`, so any `--permission-mode` works there. Read Claude Code's permission documentation before you
widen anything.

**The list lets the loop run, not the work.** These rules (and `--allow-loop`) cover only the loop's own
commands. The work you give the pane needs permissions of its own: rules for what it does (`Edit` for its
file edits, its test command such as `Bash(npm test)`, its build), or a mode that allows edits, used together
with `"denyInsteadOfPrompting": true`: `--permission-mode acceptEdits` (file edits, and common filesystem
commands such as `mkdir`, `mv` and `cp`, inside the working directory; its test and build commands still
need rules) or auto mode. What a pane with only the loop's rules does with its work's edits depends on the
mode: under `dontAsk` every call that would prompt is refused, so it refuses every edit; with
`denyInsteadOfPrompting` only a call that would otherwise prompt is refused, so in Manual mode it refuses every
edit too, under `acceptEdits` the edits inside the working directory go ahead (its test and build commands are
refused without rules), and in auto mode what the classifier approves goes ahead and the rest is refused.

```json
{
  "permissions": {
    "allow": [
      "Bash(~/.claude/myctx.sh *)",
      "Bash(~/.claude/kijito-qa-pass.sh *)",
      "Bash(~/.claude/self-clear.sh *)",
      "Bash(~/.claude/arm-session.sh *)",
      "Bash(~/.claude/inbox-selftest.sh *)",
      "Bash(python3 -I ~/.claude/kijito-inbox-wait.py *)",
      "Bash(pgrep -f *)",
      "Bash(ls ~/.kijito-monitor/)",
      "Bash(ls ~/.cache/kijito-inbox-monitor/)",
      "Bash(ls ~/.local/state/kijito-inbox-monitor/)",
      "Edit(./.kijito_persona)",
      "Skill(kijito-start)",
      "Skill(kijito-start *)",
      "Skill(kijito-qa-memory)",
      "Skill(kijito-qa-memory *)",
      "mcp__kijito__kijito_browse",
      "mcp__kijito__kijito_correct",
      "mcp__kijito__kijito_dream",
      "mcp__kijito__kijito_fade",
      "mcp__kijito__kijito_get",
      "mcp__kijito__kijito_get_batch",
      "mcp__kijito__kijito_guide",
      "mcp__kijito__kijito_hive_claim",
      "mcp__kijito__kijito_hive_inbox",
      "mcp__kijito__kijito_hive_release",
      "mcp__kijito__kijito_persona",
      "mcp__kijito__kijito_presence",
      "mcp__kijito__kijito_recall",
      "mcp__kijito__kijito_recent",
      "mcp__kijito__kijito_remember",
      "mcp__kijito__kijito_remember_batch",
      "mcp__kijito__kijito_startup",
      "mcp__kijito__kijito_update",
      "mcp__plugin_kijito_kijito__kijito_browse",
      "mcp__plugin_kijito_kijito__kijito_correct",
      "mcp__plugin_kijito_kijito__kijito_dream",
      "mcp__plugin_kijito_kijito__kijito_fade",
      "mcp__plugin_kijito_kijito__kijito_get",
      "mcp__plugin_kijito_kijito__kijito_get_batch",
      "mcp__plugin_kijito_kijito__kijito_guide",
      "mcp__plugin_kijito_kijito__kijito_hive_claim",
      "mcp__plugin_kijito_kijito__kijito_hive_inbox",
      "mcp__plugin_kijito_kijito__kijito_hive_release",
      "mcp__plugin_kijito_kijito__kijito_persona",
      "mcp__plugin_kijito_kijito__kijito_presence",
      "mcp__plugin_kijito_kijito__kijito_recall",
      "mcp__plugin_kijito_kijito__kijito_recent",
      "mcp__plugin_kijito_kijito__kijito_remember",
      "mcp__plugin_kijito_kijito__kijito_remember_batch",
      "mcp__plugin_kijito_kijito__kijito_startup",
      "mcp__plugin_kijito_kijito__kijito_update",
      "mcp__claude_ai_Kijito_ai__kijito_browse",
      "mcp__claude_ai_Kijito_ai__kijito_correct",
      "mcp__claude_ai_Kijito_ai__kijito_dream",
      "mcp__claude_ai_Kijito_ai__kijito_fade",
      "mcp__claude_ai_Kijito_ai__kijito_get",
      "mcp__claude_ai_Kijito_ai__kijito_get_batch",
      "mcp__claude_ai_Kijito_ai__kijito_guide",
      "mcp__claude_ai_Kijito_ai__kijito_hive_claim",
      "mcp__claude_ai_Kijito_ai__kijito_hive_inbox",
      "mcp__claude_ai_Kijito_ai__kijito_hive_release",
      "mcp__claude_ai_Kijito_ai__kijito_persona",
      "mcp__claude_ai_Kijito_ai__kijito_presence",
      "mcp__claude_ai_Kijito_ai__kijito_recall",
      "mcp__claude_ai_Kijito_ai__kijito_recent",
      "mcp__claude_ai_Kijito_ai__kijito_remember",
      "mcp__claude_ai_Kijito_ai__kijito_remember_batch",
      "mcp__claude_ai_Kijito_ai__kijito_startup",
      "mcp__claude_ai_Kijito_ai__kijito_update",
      "mcp__claude_ai_Kijito__kijito_browse",
      "mcp__claude_ai_Kijito__kijito_correct",
      "mcp__claude_ai_Kijito__kijito_dream",
      "mcp__claude_ai_Kijito__kijito_fade",
      "mcp__claude_ai_Kijito__kijito_get",
      "mcp__claude_ai_Kijito__kijito_get_batch",
      "mcp__claude_ai_Kijito__kijito_guide",
      "mcp__claude_ai_Kijito__kijito_hive_claim",
      "mcp__claude_ai_Kijito__kijito_hive_inbox",
      "mcp__claude_ai_Kijito__kijito_hive_release",
      "mcp__claude_ai_Kijito__kijito_persona",
      "mcp__claude_ai_Kijito__kijito_presence",
      "mcp__claude_ai_Kijito__kijito_recall",
      "mcp__claude_ai_Kijito__kijito_recent",
      "mcp__claude_ai_Kijito__kijito_remember",
      "mcp__claude_ai_Kijito__kijito_remember_batch",
      "mcp__claude_ai_Kijito__kijito_startup",
      "mcp__claude_ai_Kijito__kijito_update"
    ]
  }
}
```

The MCP rules name, one by one, the 18 Kijito tools the loop's skills, hook and snippet name
(`kijito_browse`, `kijito_correct`, `kijito_dream`, `kijito_fade`, `kijito_get`, `kijito_get_batch`,
`kijito_guide`, `kijito_hive_claim`, `kijito_hive_inbox`, `kijito_hive_release`, `kijito_persona`, `kijito_presence`,
`kijito_recall`, `kijito_recent`, `kijito_remember`, `kijito_remember_batch`, `kijito_startup`,
`kijito_update`), each under the four usual connections: a server named `kijito` (`mcp__kijito__`), the
Kijito plugin (`mcp__plugin_kijito_kijito__`), and the claude.ai connector, which Claude Code names after the
connector's own name, so it is `mcp__claude_ai_Kijito_ai__` when the connector is called "Kijito.ai" and
`mcp__claude_ai_Kijito__` when it is called "Kijito" (both are listed; `/mcp` shows yours). If
you gave your Kijito server another name, add the same 18 rules under that name
(`mcp__<that name>__kijito_startup` and so on), never `mcp__<that name>__*`. `kijito_dream` is there because
the Kijito server's own instructions, which every connected client receives, end a session's wrap-up with it
("then `kijito_dream` to consolidate"), so an agent finishing its memory pass may call it; `kijito-qa-memory`
names it as optional. It runs with the key's `memory.dream` scope. `kijito_remember_batch` and
`kijito_get_batch` are the several-at-once forms of `kijito_remember` and `kijito_get`, for a memory pass
that writes or reads many. `kijito_guide` is there for the same reason as `kijito_dream`: the Kijito server's own
instructions point an agent to it (`kijito_guide(topic="<tool name>")` for a tool's full parameters, and the
`setup` and `start` topics), and `kijito-recall` names it. It only reads the guide.

**Two things to know before you add them.** These rules apply to every Claude Code session on this
machine, not only to armed panes: `~/.claude/settings.json` is read by all of them. And
`kijito_persona`, which the loop needs to designate its pointer (`set_pointer`), also allows `retire`,
`merge` and `rename` without a prompt, because an allow rule cannot limit a tool's parameters.

Every command the SessionStart hook, the skills, the CLAUDE.md snippet and the heartbeat's nudge can tell
the agent to run, and the rule that allows it:

| The agent runs | Told by | Rule |
|---|---|---|
| `~/.claude/myctx.sh` | snippet, hook, heartbeat nudge | `Bash(~/.claude/myctx.sh *)` |
| `~/.claude/kijito-qa-pass.sh` | `kijito-qa-memory` | `Bash(~/.claude/kijito-qa-pass.sh *)` |
| `~/.claude/self-clear.sh` | snippet, heartbeat nudge | `Bash(~/.claude/self-clear.sh *)` |
| `~/.claude/arm-session.sh on` / `off` / `done` / `resume` / `status` | snippet, heartbeat nudge | `Bash(~/.claude/arm-session.sh *)` |
| `~/.claude/inbox-selftest.sh --persona <p>` | `kijito-inbox-start.sh` | `Bash(~/.claude/inbox-selftest.sh *)` |
| `python3 -I ~/.claude/kijito-inbox-wait.py --persona '<p>' --events '<stream>'` (and `--help`) | hook, `kijito-start`, `kijito-inbox-start.sh` | `Bash(python3 -I ~/.claude/kijito-inbox-wait.py *)` |
| `pgrep -f "^tail -n 0 -F .*<stream>"` | hook, `kijito-start` | `Bash(pgrep -f *)` |
| `ls ~/.kijito-monitor/` (and the two other stream directories) | `kijito-start` | `Bash(ls ~/.kijito-monitor/)`, `Bash(ls ~/.cache/kijito-inbox-monitor/)`, `Bash(ls ~/.local/state/kijito-inbox-monitor/)` |
| writing `./.kijito_persona` | hook (no marker yet) | `Edit(./.kijito_persona)` |
| the `kijito-start` skill | the post-`/clear` prompt, snippet | `Skill(kijito-start)`, `Skill(kijito-start *)` |
| the `kijito-qa-memory` skill | snippet, heartbeat nudge | `Skill(kijito-qa-memory)`, `Skill(kijito-qa-memory *)` |
| the 18 Kijito tools above (`kijito_startup`, `kijito_persona`, `kijito_hive_inbox`, `kijito_remember`, …) | the skills, hook, snippet; `kijito_dream` and `kijito_guide` also the Kijito server's own instructions | `mcp__kijito__kijito_startup`, `mcp__kijito__kijito_persona`, `mcp__kijito__kijito_hive_inbox`, `mcp__kijito__kijito_remember` and the rest of the MCP rules above (one per tool and connection) |

Needs no rule: starting the cold-boot subagent (the Agent tool), and read-only commands inside the
working directory (`git log`, `cat`, `grep`). Left out on purpose, so they still ask (or are refused under
`dontAsk`): `~/.claude/kijito-inbox-start.sh` (setting up the inbox is a one-time step a person runs,
and the producer survives `/clear`, so the loop never needs it; every text the agent reads names it only
as the person's step), `ps -eo pid,etime,command |
grep …` and `kill <pid>` for stacked inbox consumers, restarting the inbox producer (`systemctl --user …`,
`launchctl kickstart …`; that is the person's call: attended, the agent tells them the command or runs it with
their approval, and unattended it writes `inbox producer down` in its report and carries on; an armed pane is told
that it counts as unattended unless you type to it), and writing the
project `CLAUDE.md` (optional: the current-state note is
designated on the server; add `Edit(./CLAUDE.md)` if you want the agent to record its ID there too).
Every Kijito tool the loop does not name still asks too, and these five on purpose: `kijito_admin`
(admin deletes and suspensions), `kijito_api_key` (minting and revoking keys), `kijito_configure` (memory
settings), `kijito_unlock` (unlocking encrypted memory) and `kijito_theme` (it can delete themes). The
rules for the work itself are yours to add.

A Bash rule matches the command text as typed, so these match the commands as the hook and the skills
write them (`~/.claude/...`); if your agent runs a script by its full path, add the same rule with that
path. A trailing ` *` also matches the bare command, and a command joined with `&&` needs every part
allowed.

**On a 1M-window model the loop recycles before Claude Code compacts, near 400K, not at 60% of 1M.** On
current models with a native 1M window (the Fable models, Sonnet 5 and later, Haiku 5.5, and Opus 4.7 and
later), Claude Code's default auto-compact window, `auto`, is 400K, so a session compacts near 400K tokens:
"On `auto` at 400K, compaction runs at about 367K tokens" (Claude Code's
[model configuration](https://code.claude.com/docs/en/model-config) docs). The loop measures against the
auto-compact window (see [The status line](#the-status-line); it needs Claude Code 2.1.336 or later to tell what
it is) and recycles at about 60% of it, about 240K on `auto`, well before the compaction. To give an armed pane the full window, launch it with
`~/.claude/claude-armed.sh --autocompact 1M` (`claude-armed.sh` passes its arguments to `claude`; the flag needs
Claude Code 2.1.221 or later and takes 100K or more): it sets a 1M auto-compact window for that session only,
without changing your saved settings. The docs put compaction on a 1M window at about 967K tokens (said of
`/autocompact 1M`). It costs a longer session, and larger requests, before each recycle. Claude Code also
compacts a conversation left idle: idle compaction is on by default, and a session idle for about an hour past
200K tokens (the default threshold) can compact below the window you set; after any compaction an armed pane
measures again and recycles only at the target. The installer never changes your compaction settings.

## Troubleshooting the self-clear loop

- **It never clears.** Most often the agent never measured: the recycle starts only when the agent runs
  `~/.claude/myctx.sh` and sees about 60%, and `self-clear.sh` never measures by itself. The CLAUDE.md
  snippet tells the agent to measure at each natural boundary (after it finishes a step, before it
  starts a long one, and after any large tool output), so check that the snippet is in
  `~/.claude/CLAUDE.md`. Then check that the pane is armed and in tmux (`~/.claude/arm-session.sh
  status`), that the measured context has reached the target (if `myctx.sh` says the window is ASSUMED,
  see [The status line](#the-status-line)), and the lifecycle log
  (`grep SELFCLEAR ~/.claude/.lifecycle/lifecycle.log`) for a refused clear and its reason.
- **It compacted instead of clearing.** A compaction is not always a missed measure. On a 1M-window model
  Claude Code's auto-compact window is 400K by default, and it compacts a little before it (about 367K): the
  loop measures against that window once the status line can tell what it is (Claude Code 2.1.336 or later), and
  before that `myctx.sh` says its figure is of the
  model's maximum (see [On a 1M-window model](#unattended-panes-permissions) under Unattended panes). Claude Code
  also compacts a conversation left idle for about an hour once it is past 200K tokens. On an armed pane the
  catch-up after a compaction (the SessionStart hook's text and the prompt it types) tells the agent to measure
  now with `~/.claude/myctx.sh` and, only if the figure is at or past the target, to run the memory pass and
  `self-clear.sh` at the next clean boundary; under it, it carries on. If the context keeps filling up before a
  recycle, check the snippet's "When to measure" rule is in `~/.claude/CLAUDE.md`, and whether the recycle hint
  spoke before the compaction (`grep CTXHINT ~/.claude/.lifecycle/lifecycle.log`): it needs the kijito-tools
  status line, which records the measured figure it reads.
- **It is stuck on a permission prompt.** Answer it, then add a rule so it does not stop there again. If it
  is one of the loop's own commands, that is the list under [Unattended panes](#unattended-panes-permissions)
  (or run the installer with `--allow-loop`). If it is the work's (an edit, its tests, its build), the loop's
  list does not cover it: add a rule of your own, or run the pane with `--permission-mode acceptEdits` (or
  auto mode) and `"denyInsteadOfPrompting": true`.
- **The agent reports `inbox not set up`.** No inbox stream exists for its persona on this machine, so
  no mail wakes it. That is fine for the loop: the agent peeks at its mail at its own boundaries and
  carries on, and it never sets the inbox up itself (that is your one-time step). To set it up, run
  `~/.claude/kijito-inbox-start.sh --persona <name>` yourself (see
  [Proving the inbox wake path](#proving-the-inbox-wake-path)).
- **The agent reports `inbox not running`.** Its persona's stream exists, but no producer writes it and
  nothing on this machine supervises one: a producer started with `kijito-inbox-start.sh` stops at logout or
  reboot. The loop carries on and the agent peeks at its mail itself. Run
  `~/.claude/kijito-inbox-start.sh --persona <name>` again yourself, or put the producer under a supervisor
  (see [Proving the inbox wake path](#proving-the-inbox-wake-path)).
- **The agent reports `inbox producer down`.** A supervisor (launchd or systemd) has the inbox producer
  installed, and it is not running. Restarting it is your call, since the loop's allow list leaves
  `systemctl --user …` and `launchctl kickstart …` to prompt on purpose: run the command the agent names
  (`launchctl kickstart -k gui/$(id -u)/com.kijito.inbox-monitor`, or
  `systemctl --user enable --now kijito-inbox-monitor@<name>`), or approve it when the agent asks. On an armed
  pane the agent does not ask: it counts as unattended unless you type to it. Meanwhile the agent peeks at its
  mail itself and carries on.
- **`off` in another pane did not stop the agent.** Without `--pane`, `arm-session.sh` acts on the pane
  of the shell it runs in. From another pane it now refuses (exit 4) and prints the command to use:
  `~/.claude/arm-session.sh --pane %N off`; run by the claude in another pane, whose own pane was not
  armed, it exits 6 and lists the armed panes. Inside the agent's session: `! ~/.claude/arm-session.sh off`.
  To stop every pane on the machine at once: `touch ~/.claude/.lifecycle/STOP`.
- **The next session did not pick up the work.** The `kijito_startup` reply for the persona must
  contain the section `## Your current state (pointer [<id>])`, near the top. If it says no current-state pointer is designated, ask the
  session to run `/kijito-qa-memory`, which designates the note (`kijito_persona(action="set_pointer",
  …)`) and checks that a fresh agent can resume from it. The note should start with `RESUME NOW:` and
  say what to do next.

## Settings you can change

Every environment variable the scripts and the installer read. Set the ones a script reads in the
agent's environment (the `env` block of `~/.claude/settings.json`); set the launcher and heartbeat ones
in the shell that runs `claude-armed.sh`, and the installer's in the shell that runs the installer.

| Variable | Default | What it does |
|---|---|---|
| `CTX_WINDOW` | unset | The context window in tokens for `myctx.sh` when the status line has not recorded one for the session (e.g. `200000`). |
| `KIJITO_QA_TTL` | `1800` | Seconds a `kijito-qa-memory` pass stays fresh for `self-clear.sh`. |
| `KIJITO_SELFCLEAR_DELAY` | `3.0` | Seconds `self-clear.sh` waits before it types `/clear`. |
| `KIJITO_SEND_SETTLE` | `1.2` | Seconds between typing a prompt into the pane and pressing Enter (self-clear, auto-send, heartbeat). |
| `KIJITO_AUTOCATCHUP_DELAY` | `4.0` (the installer writes it) | Seconds the post-`/clear` auto-send waits for the session to be ready before it types the catch-up prompt. |
| `DISABLE_AUTO_COMPACT` | `1` (the installer writes it unless you set it or pass `--keep-autocompact`) | Claude Code's own switch: `1` stops automatic compaction (manual `/compact` still works). Its idle compaction is the separate `"idleCompaction"` setting, which the installer sets to `false` on the same terms. |
| `KIJITO_AUTOCATCHUP_PROMPT` | the `kijito-start` prompt | Your own text for the catch-up prompt an armed pane sends itself. |
| `KIJITO_AUTOCATCHUP` | unset | `1` arms every session that has it. `claude-armed.sh` sets it for the claude it launches; in the `env` block of `settings.json` it would arm every session on the machine. `arm-session.sh off` overrides it per pane. |
| `KIJITO_API_TOKEN_FILE` | `~/.claude/.kijito_api_token` | The key file `claude-armed.sh` loads into `KIJITO_API_TOKEN`. |
| `KIJITO_API_TOKEN_PREFER_ENV` | unset | `1`: keep an inherited `KIJITO_API_TOKEN` when it differs from the key file. |
| `KIJITO_ARMED_OUTSIDE_TMUX` | unset | `1`: `claude-armed.sh` launches (unarmed) outside tmux instead of refusing. |
| `KIJITO_HEARTBEAT` | on | `0`: neither `claude-armed.sh` nor `arm-session.sh on` starts a backup heartbeat. |
| `HEARTBEAT_POLL` | `300` | Seconds between heartbeat checks of the pane. |
| `HEARTBEAT_QUIET` | `4` | Unchanged checks in a row before the heartbeat nudges (4 × 300 s = 20 minutes). |
| `HEARTBEAT_UNCONSUMED_SECS` | `600` | Seconds a persona's event stream may hold unread wake events with no consumer before the heartbeat raises "inbox deaf". |
| `KIJITO_REMOTE_CONTROL` | off | `1`: `claude-armed.sh` enables Claude Code Remote Control. |
| `KIJITO_RC_PREFIX` | the folder's persona | The session-name prefix `claude-armed.sh` gives Remote Control, so the pane is easy to spot in your session list. |
| `KIJITO_CONNECTOR_CHECK` | on | `0`: the SessionStart connector check stays silent (for a Kijito connection it cannot see). |
| `KIJITO_MODE` | on | `off`: run without Kijito (generic catch-up prompt, no connector check). |
| `KIJITO_LC_DIR` | `~/.claude/.lifecycle` | Where the arm, disarm and done markers, the QA pass token, the window records and `lifecycle.log` live. |
| `KIJITOMON_BIN` | found on `PATH`, then `~/.local/bin`, `/usr/local/bin` | The `kijito-inbox-monitor` program, if it lives somewhere else. |
| `KIJITOMON_TOKEN_FILE` | the first that exists of `~/.claude/.kijito_api_token.<persona>`, `~/.claude/.kijito_api_token`, `~/.config/kijito-inbox-monitor/token` | The API key file `inbox-selftest.sh` and `kijito-inbox-start.sh` use. `kijito-inbox-start.sh` accepts only the monitor's key files (see [Proving the inbox wake path](#proving-the-inbox-wake-path)). |
| `KIJITO_BASE` | `https://api.kijito.ai` | The Kijito API that `inbox-selftest.sh` and `kijito-inbox-start.sh` talk to. `kijito-inbox-start.sh` accepts another base only when `~/.config/kijito-inbox-monitor/api_base` (yours, mode `0600`) names the same one. |
| `KIJITOMON_UA` | `kijito-inbox-selftest/1.0` | The User-Agent of the self-test's requests. |
| `KIJITO_TOOLS_FETCH_TIMEOUT` | `15` | Seconds the installer waits for its `origin/main` freshness check (git checkouts only). |
| `KIJITO_TOOLS_MAIN_REMOTE` | `origin` | The remote whose `main` `--from-main` installs (git checkouts only). |

Also read, but set for you, so leave them alone: `CLAUDE_CODE_SESSION_ID`, `CLAUDE_PROJECT_DIR`,
`CLAUDE_CONFIG_DIR`, `CLAUDECODE` and `CLAUDE_PID` (Claude Code); `TMUX`, `TMUX_PANE`, `TMUX_TMPDIR`,
`WTMUX_PID` and `WTMUX_PANE` (tmux, wtmux); `KIJITO_ARMED_BY` and `KIJITO_API_TOKEN` (`claude-armed.sh`);
`HEARTBEAT_WATCH_PID` (`arm-session.sh on`, for the heartbeat it starts); `XDG_CACHE_HOME` (your
system); `CLAUDE_AGENT_TYPE` and `CLAUDE_CODE_AGENT`, which the self-clear subagent check looks for and
Claude Code does not set today (see [Self-clear gate](#self-clear-gate)). Test hooks the suite uses:
`KIJITO_LC_LIB`, `KIJITO_LC_TEST`, `KIJITO_MYCTX`, `KIJITO_SELFTEST`, `SELFTEST_PERSONA`. The inbox
monitor's own variables are in its README.

## Running without Kijito

The context check (`myctx.sh`) needs only `jq`; install it and ask your agent to run it (it measures
the Claude Code session it runs in, so it cannot measure a plain terminal).

For the autonomy harness, set `KIJITO_MODE=off` for a generic catch-up prompt, or set your own with
`KIJITO_AUTOCATCHUP_PROMPT`. The self-clear gate only requires that some curation step write the pass
token (`~/.claude/kijito-qa-pass.sh`). Kijito is the default backend, not a requirement.

## Tests

```bash
bash tests/lc_test.sh
```

Covers arming, the token gate (both directions — a stale handoff refuses, a fresh one fires), the
kill switch, auto-send, and a regression guard that the removed count gates stay removed.

By default this exercises the scripts **in this repo** — the ones that actually ship. Set
`KIJITO_TEST_TARGET=installed` to run it against `~/.claude` instead, and `bash tests/drift_test.sh`
to report when those two disagree.

The rest of the suite:

```bash
bash tests/drift_test.sh                     # does this machine RUN what the repo SHIPS?
bash tests/conformance_test.sh --selftest    # every provider states the shared doctrine
bash tests/key_locations_coverage_test.sh    # every documented key location is one the key helper scans
bash tests/redeem_key_test.sh                # redeem-key runs only the monitor, never the installer
bash tests/plugin_test.sh                    # the claude.ai / Cowork plugin: descriptions <= 200, no bin/, hook silent beside ours
bash tests/context_window_test.sh            # myctx.sh and the status line use the session's real window
bash tests/armed_outside_tmux_test.sh        # claude-armed.sh refuses outside tmux
bash tests/disarm_launcher_pane_test.sh      # arm-session.sh off works in a pane claude-armed.sh launched
bash tests/heartbeat_done_test.sh            # arm-session.sh done stops the heartbeat's idle nudges
bash tests/connector_check_test.sh           # no Kijito server: the hook and the installer show the connect command
bash tests/unattended_connect_test.sh        # one connection story: sign in when you sit there, an API key unattended
bash tests/catchup_persona_marker_test.sh    # the hook uses the marker's persona, also without the inbox add-on
bash tests/skills_prefix_test.sh             # the skills accept any Kijito tool prefix
bash tests/recycle_target_test.sh            # one recycle target (about 60%) everywhere
bash tests/readme_parity_test.sh             # the packaged README is the repo README
bash tests/loop_permissions_test.sh          # every command the loop runs after a /clear is allowed by one list
bash tests/inbox_start_trust_test.sh         # kijito-inbox-start.sh sends a key only from a key file, only where you said
bash tests/pointer_designation_test.sh       # the skills designate the current-state note as the pointer
bash tests/measure_schedule_test.sh          # the snippet says when to measure context
bash tests/arm_session_pane_test.sh          # arm-session.sh --pane, and no silent action on the wrong pane
bash tests/statusline_keep_test.sh           # your own status line is kept; myctx says when the window is assumed
bash tests/install_git_home_test.sh          # a packaged install inside a git-repo HOME installs
bash tests/pypi_launcher_cwd_test.sh         # pipx run --persona marks the folder it ran from
bash tests/install_next_steps_test.sh        # the installer's Next: list has the loop's opt-in step
bash tests/readme_accuracy_test.sh           # every variable the code reads is in the README, and the rest
bash tests/armed_compact_test.sh             # a compaction on an armed pane says: measure now, then recycle
bash tests/recycle_hint_test.sh              # past the target, an armed pane is told once to measure and recycle
node --test providers/codex/wake-helper/kijito-wake-helper.test.mjs \
            providers/codex/wake-helper/integration.test.mjs  # codex wake helper
node providers/codex/tools/refresh-manifest.mjs --check       # codex gated hashes are current
node providers/codex/install.mjs                              # codex release verify
```

`drift_test.sh` covers both providers — `providers/claude/` against `~/.claude`, and
`providers/codex/skills/` against `~/.codex/skills`. A deployed script or skill is a copy, so this is
the check that tells you an installed copy no longer matches the repo. `conformance_test.sh
--selftest` first proves none of its own matchers can match an empty document, because a prose check
that accepts anything reports green forever.

## License

Apache 2.0. Copyright 2026 Arcada Labs. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
