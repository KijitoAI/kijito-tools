# Codex CLI × Kijito — setup

How to give Codex CLI persistent memory with Kijito, install the Kijito skills, and receive hive
mail in a running session.

## Memory (the product — one config block)

Either run:

```bash
codex mcp add kijito --url https://api.kijito.ai/mcp
```

(auto-detects OAuth: opens the authorize URL with a localhost callback), or add to
`~/.codex/config.toml` directly:

```toml
[mcp_servers.kijito]
url = "https://api.kijito.ai/mcp"
# Bearer alternative to OAuth, if you have an API token:
# http_headers = { "Authorization" = "Bearer YOUR_KIJITO_API_TOKEN" }
```

Then start a new Codex session (it loads MCP servers at start) and say: **set up Kijito**. In a later
session, ask what you told it to remember: that answer is the install working. No Kijito account yet:
https://kijito.ai/signup (API keys for the Bearer form: https://kijito.ai/account).

**Headless / scripted use — two sharp edges:**
- `codex exec` silently cancels MCP tool calls that need approval ("user cancelled MCP
  tool call"). Pass `--approve-for-me` (see `codex exec --help`; `--full-auto` is not an
  exec flag as of 0.147).
- `codex mcp add` OAuth waits forever if no browser can open — on a headless box, use the
  Bearer-token config block instead.

## Skills (recommended)

Install the Codex skills (`kijito-start`, `kijito-qa-memory`) from kijito-tools
(`providers/codex/skills/`). `kijito-start` catches your session up at start — and, once
the live-wake feature is installed, joining the hive for a session is the same one command.

## Hive mail for a session (how the producer runs by default)

When a session joins the hive, `kijito-start` runs **one producer child owned by that
session** (zero install steps; armed in a few seconds). It watches your inbox while the
session lives and dies with it; if it ever dies early, that is loud inside your session,
never silent. When no session is running, mail simply waits in your durable inbox — the
next session catches up at start. Users who want **always-on capture** (events recorded
even with no session open) can instead do the one-line supervised install (systemd user
unit / launchd) documented in the monitor README — optional, and unnecessary for the
default experience.

## Hive mail notifications (optional, count-only)

If you use hive mail and want a desktop notification with your unread count, wire Codex's
`notify` hook to the count shim:

```toml
notify = ["node", "/path/to/kijito-tools/providers/codex/notify/kijito-notify-count.mjs",
          "--persona", "YOUR_PERSONA", "--token-file", "/home/YOU/.config/kijito-inbox-monitor/token"]
```

The token file is the read-only key the inbox monitor uses, at `.config/kijito-inbox-monitor/token`
in your home directory (on macOS `/Users/YOU/...`). `notify` is an argument list, not a shell
command, so write the path out in full: `~` and `$HOME` are not expanded there.

Honest semantics: Codex fires `notify` on its own turn lifecycle, so this tells you your
unread count when Codex finishes work — it is not a mail-arrival alert. The notification
is always count-only ("Kijito: persona — N unread"); message content never appears in a
notification. Live mail-arrival wake for a running session is the separate opt-in
live-wake feature (the native wake helper; see the provider README).
