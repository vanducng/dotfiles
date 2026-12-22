---
title: "CLI Proxy model status"
---

Last checked: 2026-10-05. Refresh this page by invoking `/cli-proxy-models` from the dotfiles repo.

Chat ids are probed with `ccx <id> -p` and tools turned off. Image ids use `POST /v1/images/generations`. Video ids use `POST /v1/videos/generations`. A returned request id counts as accepted, and the file is not downloaded. The API key stays in the environment.

40 chat models returned text through `ccx`; since 2026-11-17 the 8 plain GPT ids among them no longer answer (see Account groups). 5 are still listed and fail upstream. 1 returned text from the gateway and printed blank in `ccx`. 8 image models returned an image. 3 video models accepted a job.

## Account groups

The gateway can put a group of accounts behind a model prefix and force it. A grouped account's ids then look like `<prefix>/<model>`, for example `<prefix>/gpt-6.1-sol`, and a plain id such as `gpt-6.1-sol` reaches only accounts without a prefix. When every account of a family sits in a group, that family's plain ids stop working. Since 2026-11-17 that is the case for GPT: a plain `gpt-*` id returns `unknown provider`, so `dotfiles/pi/.pi/agent/models.json` lists no GPT model under `cpa`. Use GPT through the tool's own ChatGPT login instead (Pi's `openai-codex`, Codex's default provider). The other models stay plain; a setup that uses a group adds the prefixed copies on top.

## Chat

### Claude

`claude-fable-5`, `claude-fable-5-1`, `claude-haiku-4-5-20251001`, `claude-opus-4-5-20251101`, `claude-opus-4-6`, `claude-opus-4-7`, `claude-opus-4-8`, `claude-opus-5`, `claude-opus-5-5`, `claude-sonnet-4-5-20250929`, `claude-sonnet-4-6`, `claude-sonnet-5`, `claude-sonnet-5-5`

Added 2026-12-20: `claude-opus-5-6` and `claude-sonnet-5-6` are listed by `/v1/models`, plain and with the `cnb/` prefix, and the plain ids passed a Pi tool call (bash, then write). Their `models.json` window and output limits copy the 5.5 entries until Anthropic's numbers are checked. The `cnb/` ids returned "All credentials ... are cooling down" (rate limit) on their first call that day.

Added 2026-11-10: `claude-fable-5-2` is listed by `/v1/models` and answers on `/v1/messages` and `/v1/responses` once the gateway presents Claude Code 2.1.290 or newer. Before that it returned `claude_code_version_too_old`. It is not in the counts above, which come from the 2026-10-05 probe run.

### GLM

`glm-5.2`, `glm-5.3`

### Grok

`grok-3-mini`, `grok-3-mini-fast`, `grok-4.20-0309-non-reasoning`, `grok-4.20-0309-reasoning`, `grok-4.3`, `grok-4.5`, `grok-4.6`, `grok-4.7`, `grok-4.7-build-fast`, `grok-build-0.1`, `grok-composer-2.5-fast`

Owner check 2026-10-12: `grok-4.7` and `grok-4.7-build-fast` are the xAI account. Cursor-only chat ids on that day were `composer-2` and `composer-2.5`. `claude-opus-5-5` stayed on the Anthropic account.

### Muse

`muse-spark-1.1`, `muse-spark-1.2`, `muse-spark-1.2-contributor`, `muse-spark-1.3`, `muse-spark-1.3-contributor`

### Other

`codex-auto-review`

### Gaps

| ID | Status | Detail |
| --- | --- | --- |
| `claude-3-5-haiku-20241022` | missing | Retired 2026-02-19. Upstream model not found. |
| `claude-3-7-sonnet-20250219` | missing | Retired 2026-02-19. Upstream model not found. |
| `claude-opus-4-1-20250805` | missing | Upstream model not found. |
| `claude-opus-4-20250514` | missing | Upstream model not found. |
| `claude-sonnet-4-20250514` | missing | Retired 2026-06-15. Upstream model not found. |
| `grok-4.20-multi-agent-0309` | blank | Gateway returned text. ccx printed a blank line. |
| `gpt-5.5`, `gpt-5.6-luna`, `gpt-5.6-sol`, `gpt-5.6-terra`, `gpt-6-astra`, `gpt-6-luna`, `gpt-6-sol`, `gpt-6.1-sol` | grouped | Answered on 2026-10-05. Since 2026-11-17 a plain id returns `unknown provider`: every GPT account sits in a group. |

## Images

`gpt-image-1.5`, `gpt-image-2`, `gpt-image-2.5`, `gpt-image-2.5-flare`, `gpt-image-2.5-sunburst`, `grok-imagine-image`, `grok-imagine-image-2.0`, `grok-imagine-image-quality`

## Videos

| ID | Status | Detail |
| --- | --- | --- |
| `grok-imagine-video` | accepted | Accepted. Request id returned. The file was not downloaded. |
| `grok-imagine-video-1.5` | accepted | Accepted. Request id returned. The file was not downloaded. |
| `grok-imagine-video-1.5-preview` | accepted | Accepted. Request id returned. The file was not downloaded. |

## Documented launches

| Command | Status | Reply |
| --- | --- | --- |
| `ccx claude-opus-5-5 --autocompact 1M --effort high` | ok | hi |
| `ccx grok-4.7-build-fast --autocompact 500k --effort high` | ok | hi |
| `ccx glm-5.3 --autocompact 1M --effort high` | ok | hi |
| `ccx muse-spark-1.3-contributor --autocompact 1M --effort high` | ok | hi |
