#!/usr/bin/env bash
# artifact.ai publish helper — the three-call handshake (create → upload → finalize).
#
# usage:
#   publish.sh <dir-or-file> [options]
#   publish.sh claim <slug> [--token TOKEN]   # make a prior anonymous site permanent
# options:
#   --slug SLUG        update an existing site instead of creating a new one
#   --api-key KEY      bearer key (else $ARTIFACT_API_KEY, else ~/.artifact/credentials)
#   --client NAME      X-Artifact-Client attribution header
#   --title T --desc D viewer metadata (used when there is no index.html)
#   --spa              enable SPA fallback routing
#   --ttl SECONDS      expiry for authenticated sites
#
# Anonymous publishes (no key) expire in 24h; the claimToken/claimUrl are
# printed AND saved to ~/.artifact/claims/<slug>.json — surface the claimUrl!
# After the user signs in (you have an API key), run:  publish.sh claim <slug>
# to transfer that anonymous site to their account and drop the 24h expiry.
set -euo pipefail
export ARTIFACT_BASE_URL="${ARTIFACT_BASE_URL:-https://dataecho.ai}"
exec python3 - "$@" <<'PYEOF'
import sys, os, json, hashlib, mimetypes, urllib.request, urllib.error, pathlib

BASE = os.environ["ARTIFACT_BASE_URL"].rstrip("/")
SKIP_DIRS = {".git", "node_modules", "__pycache__", ".next"}
SKIP_FILES = {".DS_Store"}

def fail(msg, code=1):
    print(f"publish.sh: {msg}", file=sys.stderr); sys.exit(code)

def parse_args(argv):
    opts = {"target": None, "slug": None, "api_key": None, "client": None,
            "title": None, "desc": None, "spa": False, "ttl": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--slug": i += 1; opts["slug"] = argv[i]
        elif a == "--api-key": i += 1; opts["api_key"] = argv[i]
        elif a == "--client": i += 1; opts["client"] = argv[i]
        elif a == "--title": i += 1; opts["title"] = argv[i]
        elif a == "--desc": i += 1; opts["desc"] = argv[i]
        elif a == "--ttl": i += 1; opts["ttl"] = int(argv[i])
        elif a == "--spa": opts["spa"] = True
        elif a.startswith("--"): fail(f"unknown option {a}")
        elif opts["target"] is None: opts["target"] = a
        else: fail(f"unexpected argument {a}")
        i += 1
    if not opts["target"]: fail("usage: publish.sh <dir-or-file> [--slug SLUG] [--api-key KEY] ...")
    return opts

def resolve_key(flag):
    if flag: return flag
    if os.environ.get("ARTIFACT_API_KEY"): return os.environ["ARTIFACT_API_KEY"].strip()
    cred = pathlib.Path.home() / ".artifact" / "credentials"
    if cred.is_file():
        v = cred.read_text().strip()
        if v: return v
    return None

def content_type(path):
    ct, _ = mimetypes.guess_type(path)
    if not ct: return "application/octet-stream"
    if ct.startswith("text/") or ct in ("application/json", "application/javascript", "image/svg+xml"):
        return f"{ct}; charset=utf-8"
    return ct

def collect(target):
    p = pathlib.Path(target)
    if p.is_file():
        return [(p.name, p)]
    if not p.is_dir(): fail(f"{target} is not a file or directory")
    out = []
    for root, dirs, files in os.walk(p):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for f in files:
            if f in SKIP_FILES: continue
            full = pathlib.Path(root) / f
            rel = full.relative_to(p).as_posix()
            out.append((rel, full))
    if not out: fail("no files found to publish")
    return sorted(out)

def req(method, url, body=None, key=None, client=None, content=None):
    data = None
    # Cloudflare blocks the default Python-urllib user agent — always identify.
    headers = {"User-Agent": "artifact-skill/1.1 publish.sh"}
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if content is not None:
        data = content
        headers["Content-Type"] = "application/octet-stream"
    if key: headers["Authorization"] = f"Bearer {key}"
    if client: headers["X-Artifact-Client"] = client
    r = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(r) as resp:
            return json.loads(resp.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        try: err = json.loads(e.read().decode())
        except Exception: err = {"error": str(e)}
        fail(f"{method} {url} → {e.code}: {err.get('error', err)}")

def put_file(url, headers, path):
    data = path.read_bytes()
    r = urllib.request.Request(url, data=data, method="PUT",
                               headers={"Content-Type": headers.get("Content-Type", "application/octet-stream"),
                                        "User-Agent": "artifact-skill/1.1 publish.sh"})
    try:
        urllib.request.urlopen(r).read()
    except urllib.error.HTTPError as e:
        fail(f"upload of {path} failed → {e.code}: {e.read().decode()[:200]}")

def cmd_claim(argv):
    # publish.sh claim <slug> [--token TOKEN] [--api-key KEY]
    slug = token = api_key = None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--token": i += 1; token = argv[i]
        elif a == "--api-key": i += 1; api_key = argv[i]
        elif not slug: slug = a
        i += 1
    if not slug: fail("usage: publish.sh claim <slug> [--token TOKEN]")
    key = resolve_key(api_key)
    if not key: fail("claim needs an API key — sign in first (request-code/verify-code) and save it to ~/.artifact/credentials")
    if not token:
        cf = pathlib.Path.home() / ".artifact" / "claims" / f"{slug}.json"
        if cf.is_file(): token = json.loads(cf.read_text()).get("claimToken")
    if not token: fail(f"no claimToken for {slug}: pass --token, or have ~/.artifact/claims/{slug}.json")
    req("POST", f"{BASE}/api/v1/publish/{slug}/claim", {"claimToken": token}, key)
    print(f"✓ claimed: https://{slug}.{BASE.split('//')[-1]}/ is now permanent under your account")
    cf = pathlib.Path.home() / ".artifact" / "claims" / f"{slug}.json"
    try: cf.unlink()
    except Exception: pass

def main():
    if sys.argv[1:2] == ["claim"]:
        return cmd_claim(sys.argv[2:])
    o = parse_args(sys.argv[1:])
    key = resolve_key(o["api_key"])
    files = collect(o["target"])

    manifest = []
    by_path = {}
    for rel, full in files:
        data = full.read_bytes()
        manifest.append({"path": rel, "size": len(data),
                         "contentType": content_type(rel),
                         "hash": hashlib.sha256(data).hexdigest()})
        by_path[rel] = full

    body = {"files": manifest}
    viewer = {}
    if o["title"]: viewer["title"] = o["title"]
    if o["desc"]: viewer["description"] = o["desc"]
    if viewer: body["viewer"] = viewer
    if o["spa"]: body["spaMode"] = True
    if o["ttl"]: body["ttlSeconds"] = o["ttl"]

    if o["slug"]:
        # update: anonymous sites need the saved claimToken
        if not key:
            claim = pathlib.Path.home() / ".artifact" / "claims" / f"{o['slug']}.json"
            if claim.is_file():
                body["claimToken"] = json.loads(claim.read_text())["claimToken"]
        created = req("PUT", f"{BASE}/api/v1/publish/{o['slug']}", body, key, o["client"])
    else:
        created = req("POST", f"{BASE}/api/v1/publish", body, key, o["client"])

    up = created["upload"]
    skipped = up.get("skipped", [])
    todo = up.get("uploads", [])
    print(f"site: {created['slug']}  ({len(todo)} to upload, {len(skipped)} unchanged)")
    for u in todo:
        put_file(u["url"], u.get("headers", {}), by_path[u["path"]])
        print(f"  uploaded {u['path']}")

    fin_body = {"versionId": up["versionId"]}
    if created.get("anonymous") and body.get("claimToken"):
        fin_body["claimToken"] = body["claimToken"]
    fin = req("POST", up["finalizeUrl"], fin_body, key, o["client"])

    # Container app: poll the build until live/failed.
    if created.get("kind") == "app" or fin.get("kind") == "app":
        import time
        slug = created["slug"]
        print(f"\nbuilding container app {slug} (Dockerfile detected)…")
        deadline = time.time() + 600
        last = None
        while time.time() < deadline:
            st = req("GET", f"{BASE}/api/v1/publish/{slug}/app?logs=0", key=key)
            s = (st.get("app") or {}).get("status")
            if s != last:
                print(f"  status: {s}")
                last = s
            if s == "live":
                print(f"\n✓ app live: {fin['siteUrl']}")
                break
            if s == "failed":
                print(f"\n✗ build failed: {(st.get('app') or {}).get('error')}")
                print(f"  build logs: {BASE}/api/v1/publish/{slug}/app  (or the dashboard)")
                sys.exit(1)
            time.sleep(3)
        else:
            print(f"  still building — check later: {BASE}/api/v1/publish/{slug}/app")
        return

    print(f"\n✓ live: {fin['siteUrl']}")
    if o["slug"]:
        print("note: each publish replaces the whole site (removed files are gone).")
        print("      HTML updates show immediately; cached assets may lag (CDN/browser).")
    if created.get("anonymous"):
        claims = pathlib.Path.home() / ".artifact" / "claims"
        claims.mkdir(parents=True, exist_ok=True)
        (claims / f"{created['slug']}.json").write_text(json.dumps({
            "slug": created["slug"], "siteUrl": fin["siteUrl"],
            "claimToken": created["claimToken"], "claimUrl": created["claimUrl"],
            "expiresAt": created["expiresAt"]}, indent=2))
        print(f"⚠ anonymous — expires {created['expiresAt']}")
        print(f"  claim to keep: {created['claimUrl']}")
        print(f"  (claim info saved to ~/.artifact/claims/{created['slug']}.json)")

main()
PYEOF
