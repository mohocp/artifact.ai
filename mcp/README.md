# @dataecho/mcp

MCP server for **[DataEcho](https://dataecho.ai)** — deploy anything an agent builds to a live URL (single files, static sites, or server-side apps via Dockerfile) and use private, versioned cloud Drives. 26 tools: the full publish handshake, site management & search, drives (read/write/share/history/restore), write-only variables, and self-serve email-code auth.

This package is a zero-dependency **stdio bridge** to the hosted Streamable-HTTP server at `https://dataecho.ai/mcp` — remote-capable clients can skip npm entirely and connect to that URL directly.

## Use the remote endpoint (preferred)

```json
{ "mcpServers": { "dataecho": { "type": "http", "url": "https://dataecho.ai/mcp" } } }
```

## Or run via stdio

```json
{ "mcpServers": { "dataecho": { "command": "npx", "args": ["-y", "@dataecho/mcp"] } } }
```

## Auth

Anonymous publishing works with no setup (sites expire in 24 h unless claimed — the tools return a `claimUrl`). For permanent sites, Drives, and variables, authenticate:

- Remote: send `Authorization: Bearer <API_KEY>` on the connection, or use the `request_login_code` / `verify_login_code` tools.
- Stdio: set `DATAECHO_API_KEY` (or `ARTIFACT_API_KEY`), or keep the key in `~/.artifact/credentials`.

Keys are free — email one-time-code flow, no password. Manage at https://dataecho.ai/dashboard.

## Env

| Var | Default | Purpose |
|---|---|---|
| `DATAECHO_MCP_URL` | `https://dataecho.ai/mcp` | Endpoint override (self-hosted platforms) |
| `DATAECHO_API_KEY` / `ARTIFACT_API_KEY` | — | Bearer key for authenticated tools |

MIT · Source: https://github.com/mohocp/dataecho (`mcp/`) · Skills variant: `npx skills add mohocp/dataecho`
