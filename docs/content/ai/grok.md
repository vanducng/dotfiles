---
title: "Grok"
---

Grok CLI configuration is managed from this repository with GNU Stow, following the official Grok config and hooks layout under `~/.grok/`.

## Install

```bash
make stow-grok
```

This links:

- `dotfiles/grok/.grok/config.toml` → `~/.grok/config.toml`
- `dotfiles/grok/.grok/hooks/` → `~/.grok/hooks/`

Runtime state stays local and unstowed: `auth.json`, `sessions/`, `marketplace-cache/`, logs, and credentials.

:::note
If `~/.grok/config.toml` already exists as a real file, back it up before the first stow so Stow can create the symlink.
:::

## Managed Settings

- Default model `grok-4.7` (web search and fork secondary use the same model) with auto permission mode (fewer prompts, deny rules and hooks still apply).
- Vim scrollback navigation on (`vim_mode = true`); prompt stays readline (`simple_mode = true`).
- Attention sounds and Telegram notify are not wired. Lifecycle hooks do not call `afplay` or `agent-notify.py`.
- Claude/Cursor **skills, rules, agents, and MCPs** stay enabled via `[compat.*]`.
- Claude/Cursor **hooks** are disabled (`hooks = false`) so native `~/.grok/hooks` own lifecycle automation and do not double-fire.
- Extra skill root: `~/skills`.
- Native MCP servers: `miudb`, `playwright`, and `paper` (`$HOME/.paper/bin/paper mcp`, no secrets in the managed file). Hosts without Paper Desktop cannot start that server; use `https://mcp.paper.design` there instead of adding a second Paper server.
- Status line: `[ui.status_line]` runs `~/.local/bin/agent-statusline`, the same line as Claude Code (see [Claude Code](/ai/claude-code/#status-line)). Grok reads it at startup, and the row shows once the first prompt opens the agent view.

## Hooks

Native hooks live in `~/.grok/hooks/lifecycle.json` (official discovery path: `~/.grok/hooks/*.json`).

| Event | Purpose |
|-------|---------|
| `SessionStart` | `session-init.py`, herdr agent-state |
| `UserPromptSubmit` | herdr pane rename, dev-rules reminder |
| `PreToolUse` | `pr-merge-guard`, `scout-block` (via camelCase adapter) |
| `SubagentStart` | team context + subagent init |

Grok emits camelCase tool envelopes. `hooks/bin/claude-compat-stdin.py` normalizes them to the Claude Code shape so shared scripts under `~/.claude/hooks` keep working.

## miudb MCP

```toml
[mcp_servers.miudb]
command = "miudb"
args = ["mcp", "serve", "--transport", "stdio"]
enabled = true
```

Secret-bearing servers (for example Atlassian tokens) stay on Claude/Cursor MCP sources so they are not committed into the stow package. Prefer `${ENV_VAR}` expansion if you promote them into `~/.grok/config.toml` later.

## Checks

```bash
make stow-grok
./scripts/ci/test-grok-config.sh
grok inspect
grok mcp list
grok mcp doctor
```

In a Grok session, run `/hooks` to confirm global hooks loaded from `~/.grok/hooks`.

## Local State

Only `config.toml` and `hooks/` under `~/.grok/` are repo-managed.

:::danger
Do not commit `~/.grok/auth.json`, sessions, marketplace caches, MCP credentials, or logs.
:::
