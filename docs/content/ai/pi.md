---
title: "pi"
---

pi's user settings are managed by this repo: `dotfiles/pi/.pi/agent/settings.json` is
stowed to `~/.pi/agent/settings.json`, so the default provider/model, theme, and the
`packages` list (extensions) are all reproducible. Sessions, auth, and installed
package artifacts stay local.

## Footer

The stowed `statusline` extension replaces pi's stock footer with the status line
Claude Code and Grok show (see [Claude Code](/ai/claude-code/#status-line)): it sends
pi's model, thinking level, context use, folder and branch to
`~/.local/bin/agent-statusline`. Status text from other extensions (the standby
badge, ponytail, MCP) shows on a second row. It does nothing in RPC mode, which is
how OpenRig runs pi seats.

The model shows as `<provider>/<id prefix, if any>/<model>`, built from the model id rather
than its display name, so the account behind it is visible: `cpa/opus-5.5`,
`cpa/<prefix>/opus-5.5` for a prefixed gateway id, `openai-codex/sol-6.1`. The
vendor word goes, the version takes dots and the family comes first; an id that
doesn't fit that shape shows as it is (`cpa/glm-5.1`). Grok ids have no family word, so they
keep the vendor word: `cpa/grok-4.7`.
The rule lives in `extensions/lib/model-label.js`. `statusline.ts` loads it from its own real path, not
with a relative import, because an OpenRig seat links `statusline.ts` into its own agent dir, which has no
`lib/`, and Pi before 1.5.1 resolves a relative import from the link's folder.

## Footer standby

There is no built-in footer setting for "the captain is waiting on a crew." When this pane is
idle and another named Herdr agent is `working` or `blocked`, the stowed
`standby-status` extension writes `standby · <crew>` into the footer. No badge
means this session is idle and no sibling crew is running.

The badge is display only. On the captain pane (`FIRSTMATE_ROLE=captain`, or label
`firstmate:coordinator` / `firstmate:launcher`) a sibling going `working`/`blocked`
to `idle`/`done`, or newly `blocked`, also calls `pi.sendUserMessage` (as a follow-up
if this session is streaming) and `herdr notification show --sound done`. The first
poll seeds state and does not fire.

`/standby` prints the same state. `/reload` after stow. Herdr pane titles still
show a check when idle and a spinner when that pane is working.

## Corrupted tool names

A proxied model sometimes calls a built-in tool by a mangled name (`then_write` for `write`). Pi answers `Tool <name> not found` and the model repeats the call a turn later. The stowed `tool-name-aliases` extension registers each name in an explicit list as a tool that runs the real one with the same arguments, and keeps those names out of the tool list sent to the model (`prepareLoadout` hidden declarations), so the prompt does not grow. There is no fuzzy matching: a name that is not in the list fails as before.

The built-in list is `then_write` and `have_write` (write), `dignity_edit` and `ship_edit` (edit). Names that belong to one proxy setup go in `~/.pi/agent/tool-aliases.json` (or `$PI_TOOL_ALIASES_FILE`) as `{"<corrupted name>": "<bash|read|write|edit|grep|find|ls>"}`; bad entries are ignored with a message. `/reload` after changing it. `scripts/ci/test-pi-tool-aliases.sh` drives a real Pi session with a scripted model and checks that an aliased name reaches the tool, an unknown name still fails, and no alias is declared to the model.

## Home layout

`~/.pi` itself must be a **real directory** under `$HOME`. Do not replace it with a
symlink onto `~/work/store/pi` (or any other volume). That breaks two things:

1. Stow writes relative links for the theme and extensions. Those resolve from the
   real path of `~/.pi`, so a store symlink makes `rose-pine-moon` dangle and pi
   falls back to the dark theme.
2. Pi package and session paths are resolved below the real agent directory. Moving
   only runtime-heavy children keeps those paths stable across machines.

`make stow-install` and `make stow-pi` run `scripts/pi-home-layout.sh` on Linux and
macOS. The script is idempotent: a fresh home gets a real `~/.pi`, a wholesale
`~/.pi` symlink is unwrapped, and a second run is a no-op besides restow. It never
creates a runtime store. Nested `npm` / `sessions` / `git` links are added only when
the old symlink target already holds them, when `$HOME/work/store/pi` already has
that runtime, or when `PI_STORE` is set. On Linux, `relocate-stores` also moves only
those children onto the 970; it must not symlink the whole `~/.pi` tree.

```bash
make stow-pi
# or, with an explicit runtime store:
PI_STORE="$HOME/work/store/pi" make stow-pi
```

## Install

```bash
make stow-pi
```

pi does **not** auto-install user-level packages on a fresh machine - the stowed
`packages` list declares them, but each artifact needs one `pi install` to download.
Re-running the installs is idempotent and keeps the settings entries unchanged:

```bash
pi install npm:pi-web-access
pi install npm:pi-mcp-adapter
pi install npm:pi-langfuse
# ...one per entry in the stowed "packages" list
```

The subagent extension is owned directly in
`dotfiles/pi/.pi/agent/extensions/subagent/index.ts`; no package install is needed.
Its four agent prompts live in `dotfiles/pi/.pi/agent/agents/`. It intentionally keeps
only fresh foreground runs, one call or up to four parallel tasks, and the
`scout`/`worker`/`reviewer`/`oracle` roles. Dependent stages are sequenced by the parent.
Run `/reload` after changing the extension or an agent prompt.

## Structured MCP

Pi has no built-in MCP. The stowed package list includes `npm:pi-mcp-adapter`, which
bridges remote MCP servers into Pi as a single `mcp` proxy tool.

Structured (the daily planner) is configured in the stowed
`dotfiles/pi/.pi/agent/mcp.json` → `~/.pi/agent/mcp.json`:

```json
{
  "mcpServers": {
    "Structured": {
      "url": "https://mcp.structured.app/mcp",
      "oauth": {
        "scope": "email",
        "clientName": "Pi"
      }
    }
  }
}
```

The same file holds every pi MCP server, so there is no separate `mcp-adapter.json`: also `rex-community` (the read-only [Rex community MCP](https://www.superlogical.com/rex/docs/beta/community-mcp), signed in with the Rex Beta Discord account), `ticket`, `paper` (`$HOME/.paper/bin/paper mcp`), and `drawio` (the drawio-skill's file-only `diagramctl_mcp.py`; it never opens the desktop app). Paper needs Paper Desktop on that machine. Do not also add the remote Paper URL. Each server signs in once per machine with `mcp({ action: "auth-start", server: "<name>" })`; tokens stay in `~/.pi/agent/mcp-auth.json`, which is not tracked.

OAuth uses Structured Cloud (email OTP). Tokens live in the OS credential store,
not in this repo. `scope` must stay `email` - extra scopes fail on Structured's
Supabase authorization server. No `clientId` is pinned: the adapter registers a
public client at auth time (DCR). Structured does not list Pi as a first-party
host; if DCR tokens are rejected, fall back to a documented client ID from
[Structured's MCP setup](https://help.structured.app/en/articles/9871042) and set
`oauth.redirectUri` to that client's exact callback.

Do not import Claude Code MCP wholesale (`imports: ["claude-code"]`). That host
file also carries secret-bearing servers.

After `pi install npm:pi-mcp-adapter` and a Pi restart:

```text
/mcp-auth Structured
/mcp
mcp({ search: "timeline inbox task" })
```

Recurring-task tools need Structured Pro. Logout with `/mcp logout Structured`.

Mac and Linux use the same files. After pulling `main`:

```bash
make stow-pi
pi install npm:pi-mcp-adapter
```

Restart Pi, then `/mcp-auth Structured`. OAuth tokens live in the OS store, so a
working Mac login does not travel with git. Linux must sign in again.

On Linux the store is Secret Service (`libsecret`). If it is missing, or the
session keyring is locked, `/mcp-auth` fails closed with no plaintext fallback:

```bash
# Debian/Ubuntu
sudo apt install libsecret-1-0 gnome-keyring

# Fedora
sudo dnf install libsecret gnome-keyring
```

Unlock the keyring with a graphical login. Headless SSH/tmux sessions that
inherited a revoked session keyring need a fresh login before auth will stick.

## Langfuse tracing

Observability follows the official integration:
[Trace Pi Agent with Langfuse](https://langfuse.com/integrations/developer-tools/pi-agent).
The community `pi-langfuse` extension traces in-process: one trace per prompt, a root
agent observation, a generation per model request (tokens + cost), tool observations,
and trace-level scores. It also redacts common secrets and hashes local paths.

```bash
pi install npm:pi-langfuse
```

### Credentials

No config file is used - `~/.pi/agent/pi-langfuse/config.json` would hold the keys in
plaintext, so credentials come from the environment instead. They live in `~/.envrc`
(direnv, private, not in this repo):

```bash
export LANGFUSE_PUBLIC_KEY=pk-lf-...
export LANGFUSE_SECRET_KEY=sk-lf-...
export LANGFUSE_BASE_URL="https://us.cloud.langfuse.com"   # must match the key's region
```

Launch pi from a direnv-loaded shell and it prints
`📊 Langfuse: Tracing enabled → https://us.cloud.langfuse.com` at startup.

Resolution order (verified in the extension source): `config.json` wins, but only
when it contains **both** `publicKey` and `secretKey` - a partial file is ignored.
Otherwise env vars are used. Two consequences:

- **Never run `/langfuse-setup`** - it writes the keys to
  `~/.pi/agent/pi-langfuse/config.json` in plaintext, and that file then takes
  precedence over the environment. Keeping creds env-only is what makes this
  setup trackable in dotfiles without exposing secrets.
- The extension does not read `~/.envrc` itself (direnv must have loaded it).
  pi launched outside a direnv shell (GUI app, launchd) runs untraced silently.

### Capture policy

Default preset is `full-debug` (full inputs/outputs/tool I/O). Restrict with
`LANGFUSE_PRIVACY_PRESET` (`metadata-only`, `prompts-only`, `conversations`) for
sensitive sessions, or fine-grained `LANGFUSE_CAPTURE_*` flags.

### Verify

```bash
# inside pi
/langfuse-status   # host, masked key, capture policy
/langfuse-test     # checks host + keys

# from the shell, via the Langfuse skill's CLI
export LANGFUSE_HOST="$LANGFUSE_BASE_URL"
npx langfuse-cli api observations list --limit 5
```

### History

Before `pi-langfuse`, pi was traced by a custom extension in the skills repo
(`hooks/pi/langfuse-trace`) that spawned the shared Python exporter on
`agent_settled`. That lane is retired for pi - the official extension is richer -
but the exporter still handles Claude Code and Codex, and its `--agent pi` adapter
remains for backfilling old sessions. Don't register both for pi: every turn would
be traced twice.
