---
name: artifact-ai
description: Publish files or folders to live, shareable URLs (no account needed) and use private cloud Drives for agent memory and handoff, via the artifact.ai platform at https://dataecho.ai. Use when the user asks to publish, host, share, or deploy static content (sites, reports, dashboards, demos), or to store/hand off files across sessions.
---

# artifact.ai — instant web hosting + private Drives for agents

Base origin: **https://dataecho.ai** — everything is plain HTTP.

## Helper scripts (bundled with this skill)

`scripts/publish.sh` and `scripts/drive.sh` sit next to this file (bash + python3 stdlib, no other deps).
If they're missing, install fresh copies into the current project:

```bash
curl -fsSL https://dataecho.ai/install.sh | bash
```

## Publish a site

```bash
scripts/publish.sh ./my-site                 # new site (anonymous if no key)
scripts/publish.sh ./my-site --slug <slug>   # update an existing site
```

Prints the live `siteUrl` (`https://<slug>.dataecho.ai/`).

**Claim contract (critical):** anonymous sites expire in 24 hours. The script saves the
claim info to `~/.artifact/claims/<slug>.json` — ALWAYS show the user the `claimUrl`
so they can keep the site permanently.

## Single files need NO wrapper page

Publish a bare file (PDF, docx, image, video, …) as-is: `scripts/publish.sh ./report.docx`.
The platform auto-generates the root page — a rich viewer for images/PDF/video/audio, a
download page for everything else, and a directory listing for multi-file sites without an
`index.html`. Do NOT build an HTML download page around a file. Direct paths always work
too: `https://<slug>.dataecho.ai/report.docx`.

## Updating & slugs

- Each publish is a **complete snapshot**: files you omit are removed from the site. There
  is no "add to existing" — re-send the full file set with `--slug` to update.
- HTML changes are visible immediately; cached copies of assets (css/js/images) can persist
  for a few minutes to hours (CDN/browser cache), so don't conclude an update failed from one
  quick re-fetch — and fingerprint asset filenames if you need instant asset rollover.
- Reuse slugs (`--slug`) instead of minting a new site per iteration. Anonymous sites cannot
  be deleted (owner-only) — abandoned ones simply expire after 24h.

## API key (permanent sites, Drives)

```bash
curl -sS -X POST https://dataecho.ai/api/auth/agent/request-code -H 'content-type: application/json' -d '{"email":"user@example.com"}'
# user reads the emailed code, then:
curl -sS -X POST https://dataecho.ai/api/auth/agent/verify-code -H 'content-type: application/json' -d '{"email":"user@example.com","code":"<CODE>"}'
echo '<API_KEY>' > ~/.artifact/credentials && chmod 600 ~/.artifact/credentials
```

## Drives (private, versioned cloud folders)

```bash
scripts/drive.sh default                                  # everyone has "My Drive"
scripts/drive.sh put "My Drive" notes/today.md --from ./today.md
scripts/drive.sh ls "My Drive" notes/
scripts/drive.sh share "My Drive" --perms write --prefix notes/ --ttl 7d --label "docs agent"
```

`share` prints a one-time share block; the receiving agent uses its token as
`Authorization: Bearer drv_live_…` and stays inside the prefix.

## Direct API

Every operation is a documented REST call — no scripts required.
Full agent context: https://dataecho.ai/llms-full.txt · OpenAPI: https://dataecho.ai/openapi.json
Errors are JSON `{ error, code, message, retry_after, docs_url }`.
Always send a descriptive User-Agent (the platform's edge blocks default `Python-urllib`).

When this file and the live docs disagree, prefer the live docs: https://dataecho.ai/docs
