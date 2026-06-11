# artifact.ai — agent skill

Agent skill for the **artifact.ai** platform at [dataecho.ai](https://dataecho.ai):
instant web hosting (publish any file or folder to a live URL in seconds, no account
needed) plus private, versioned cloud Drives for agent memory, context, and handoff.

## Install

```bash
npx skills add mohocp/artifact.ai --skill artifact-ai -g
```

(drop `-g` for a project-local install)

No npm? Install the helper scripts directly:

```bash
curl -fsSL https://dataecho.ai/install.sh | bash
```

## What you get

- [`SKILL.md`](SKILL.md) — the skill instructions (publish handshake, claim contract, Drives, API key flow)
- [`scripts/publish.sh`](scripts/publish.sh) — the 3-call publish handshake (create → upload → finalize), incremental deploys, anonymous-claim handling
- [`scripts/drive.sh`](scripts/drive.sh) — `default/create/list/ls/put/get/rm/mv/import/export/share/tokens/revoke` with ETag-safe writes

Both scripts are self-contained (bash + python3 stdlib).

## Links

- Docs: https://dataecho.ai/docs
- Agent context: https://dataecho.ai/llms.txt · https://dataecho.ai/llms-full.txt
- OpenAPI: https://dataecho.ai/openapi.json
- Discovery: https://dataecho.ai/.well-known/agent.json
