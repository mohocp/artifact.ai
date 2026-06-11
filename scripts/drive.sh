#!/usr/bin/env bash
# artifact.ai drive helper — private, versioned cloud folders for agents.
#
# usage:
#   drive.sh default
#   drive.sh create "Name"
#   drive.sh list
#   drive.sh ls DRIVE [PREFIX]
#   drive.sh put DRIVE REMOTE_PATH --from LOCAL_FILE
#   drive.sh get DRIVE REMOTE_PATH [--to LOCAL_FILE]
#   drive.sh rm DRIVE REMOTE_PATH
#   drive.sh mv DRIVE FROM TO
#   drive.sh import DRIVE REMOTE_PREFIX --from LOCAL_DIR
#   drive.sh export DRIVE [PREFIX] --to LOCAL_DIR
#   drive.sh share DRIVE [--perms read|write] [--prefix P] [--ttl 7d] [--label L] [--manage-tokens]
#   drive.sh tokens DRIVE
#   drive.sh revoke DRIVE dtok_xxx
#
# DRIVE is a drive id (drv_…) or a drive name (e.g. "My Drive").
# Auth: --api-key / $ARTIFACT_API_KEY / ~/.artifact/credentials. Drive tokens
# (drv_live_…) work the same way for their scoped drive.
set -euo pipefail
export ARTIFACT_BASE_URL="${ARTIFACT_BASE_URL:-https://dataecho.ai}"
exec python3 - "$@" <<'PYEOF'
import sys, os, json, hashlib, mimetypes, urllib.request, urllib.error, urllib.parse, pathlib

BASE = os.environ["ARTIFACT_BASE_URL"].rstrip("/")

def fail(msg, code=1):
    print(f"drive.sh: {msg}", file=sys.stderr); sys.exit(code)

def resolve_key(args):
    if "--api-key" in args:
        i = args.index("--api-key"); v = args[i+1]; del args[i:i+2]; return v
    for env in ("ARTIFACT_API_KEY", "ARTIFACT_DRIVE_TOKEN"):
        if os.environ.get(env): return os.environ[env].strip()
    cred = pathlib.Path.home() / ".artifact" / "credentials"
    if cred.is_file() and cred.read_text().strip(): return cred.read_text().strip()
    fail("no credential: pass --api-key, set ARTIFACT_API_KEY, or write ~/.artifact/credentials")

def req(method, path, body=None, headers=None, raw=False, data=None):
    url = path if path.startswith("http") else BASE + path
    h = dict(headers or {})
    # Cloudflare blocks the default Python-urllib user agent — always identify.
    h.setdefault("User-Agent", "artifact-skill/1.1 drive.sh")
    payload = data
    if body is not None:
        payload = json.dumps(body).encode(); h["Content-Type"] = "application/json"
    r = urllib.request.Request(url, data=payload, headers=h, method=method)
    try:
        with urllib.request.urlopen(r) as resp:
            b = resp.read()
            return b if raw else json.loads(b.decode() or "{}")
    except urllib.error.HTTPError as e:
        try: err = json.loads(e.read().decode())
        except Exception: err = {"error": str(e)}
        fail(f"{method} {url} → {e.code}: {err.get('error', err)}")

def auth(key): return {"Authorization": f"Bearer {key}"}

def enc(path): return "/".join(urllib.parse.quote(s, safe="") for s in path.split("/"))

def resolve_drive(key, ref):
    if ref.startswith("drv_"): return ref
    drives = req("GET", "/api/v1/drives", headers=auth(key))["drives"]
    for d in drives:
        if d["name"] == ref: return d["id"]
    fail(f'no drive named "{ref}" (have: {", ".join(x["name"] for x in drives)})')

def file_etag(key, drive, path):
    files = req("GET", f"/api/v1/drives/{drive}/files?prefix={urllib.parse.quote(path)}", headers=auth(key))["files"]
    for f in files:
        if f["path"] == path: return f["etag"]
    return None

def ctype(path):
    ct, _ = mimetypes.guess_type(path)
    return (ct + "; charset=utf-8") if ct and ct.startswith("text/") else (ct or "application/octet-stream")

def put_one(key, drive, remote, local):
    data = pathlib.Path(local).read_bytes()
    stage = req("POST", f"/api/v1/drives/{drive}/files/uploads",
                body={"path": remote, "contentType": ctype(remote), "size": len(data),
                      "hash": hashlib.sha256(data).hexdigest()}, headers=auth(key))
    req("PUT", stage["url"], raw=True, data=data,
        headers={"Content-Type": stage["headers"]["Content-Type"]})
    etag = file_etag(key, drive, remote)
    fin = {"uploadId": stage["uploadId"]}
    if etag: fin["ifMatch"] = etag
    else: fin["ifNoneMatch"] = "*"
    out = req("POST", f"/api/v1/drives/{drive}/files/finalize", body=fin, headers=auth(key))
    return out["file"]

def flag(args, name, default=None, boolean=False):
    if name in args:
        i = args.index(name)
        if boolean: del args[i:i+1]; return True
        v = args[i+1]; del args[i:i+2]; return v
    return False if boolean else default

def main():
    args = sys.argv[1:]
    if not args: fail("missing command (default|create|list|ls|put|get|rm|mv|import|export|share|tokens|revoke)")
    key = resolve_key(args)
    cmd, rest = args[0], args[1:]

    if cmd == "default":
        d = req("GET", "/api/v1/drives/default", headers=auth(key))["drive"]
        print(json.dumps(d, indent=2)); return
    if cmd == "create":
        d = req("POST", "/api/v1/drives", body={"name": rest[0]}, headers=auth(key))["drive"]
        print(json.dumps(d, indent=2)); return
    if cmd == "list":
        for d in req("GET", "/api/v1/drives", headers=auth(key))["drives"]:
            star = "*" if d["isDefault"] else " "
            print(f'{star} {d["id"]}  {d["name"]}  ({d["fileCount"]} files)')
        return

    drive = resolve_drive(key, rest[0]); rest = rest[1:]

    if cmd == "ls":
        prefix = rest[0] if rest else ""
        q = f"?prefix={urllib.parse.quote(prefix)}" if prefix else ""
        for f in req("GET", f"/api/v1/drives/{drive}/files{q}", headers=auth(key))["files"]:
            print(f'{f["size"]:>10}  {f["updatedAt"]}  {f["path"]}  [{f.get("lastModifiedBy") or "-"}]')
        return
    if cmd == "put":
        local = flag(rest, "--from") or fail("put needs --from LOCAL_FILE")
        f = put_one(key, drive, rest[0], local)
        print(f'✓ {f["path"]}  etag {f["etag"]}'); return
    if cmd == "get":
        to = flag(rest, "--to", default=os.path.basename(rest[0]))
        data = req("GET", f"/api/v1/drives/{drive}/files/{enc(rest[0])}", headers=auth(key), raw=True)
        pathlib.Path(to).parent.mkdir(parents=True, exist_ok=True)
        pathlib.Path(to).write_bytes(data)
        print(f"✓ {rest[0]} → {to} ({len(data)} bytes)"); return
    if cmd == "rm":
        etag = file_etag(key, drive, rest[0]) or fail(f"{rest[0]} not found")
        req("DELETE", f"/api/v1/drives/{drive}/files/{enc(rest[0])}",
            headers={**auth(key), "If-Match": etag})
        print(f"✓ deleted {rest[0]}"); return
    if cmd == "mv":
        etag = file_etag(key, drive, rest[0]) or fail(f"{rest[0]} not found")
        body = {"from": rest[0], "to": rest[1], "ifMatch": etag}
        dest = file_etag(key, drive, rest[1])
        if dest: body["overwriteIfMatch"] = dest
        req("POST", f"/api/v1/drives/{drive}/files/move", body=body, headers=auth(key))
        print(f"✓ {rest[0]} → {rest[1]}"); return
    if cmd == "import":
        src = flag(rest, "--from") or fail("import needs --from LOCAL_DIR")
        prefix = rest[0].rstrip("/") + "/" if rest else ""
        base = pathlib.Path(src)
        for root, dirs, files in os.walk(base):
            dirs[:] = [d for d in dirs if d not in (".git", "node_modules")]
            for fn in files:
                full = pathlib.Path(root) / fn
                remote = prefix + full.relative_to(base).as_posix()
                put_one(key, drive, remote, full)
                print(f"  ↑ {remote}")
        print("✓ import complete"); return
    if cmd == "export":
        to = flag(rest, "--to") or fail("export needs --to LOCAL_DIR")
        prefix = rest[0] if rest else ""
        q = f"?prefix={urllib.parse.quote(prefix)}" if prefix else ""
        for f in req("GET", f"/api/v1/drives/{drive}/files{q}", headers=auth(key))["files"]:
            data = req("GET", f"/api/v1/drives/{drive}/files/{enc(f['path'])}", headers=auth(key), raw=True)
            out = pathlib.Path(to) / f["path"]
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_bytes(data)
            print(f"  ↓ {f['path']}")
        print("✓ export complete"); return
    if cmd == "share":
        body = {"perms": flag(rest, "--perms", default="read"),
                "manageTokens": flag(rest, "--manage-tokens", boolean=True)}
        for k, fl in (("pathPrefix", "--prefix"), ("ttl", "--ttl"), ("label", "--label")):
            v = flag(rest, fl)
            if v: body[k] = v
        out = req("POST", f"/api/v1/drives/{drive}/tokens", body=body, headers=auth(key))
        print("⚠ secret shown ONCE — paste this share block into the receiving agent:\n")
        print(json.dumps(out["shareBlock"], indent=2)); return
    if cmd == "tokens":
        for t in req("GET", f"/api/v1/drives/{drive}/tokens", headers=auth(key))["tokens"]:
            print(f'{t["id"]}  {t["perms"]:5}  prefix={t.get("pathPrefix") or "-"}  '
                  f'label={t.get("label") or "-"}  expires={t.get("expiresAt") or "never"}')
        return
    if cmd == "revoke":
        req("DELETE", f"/api/v1/drives/{drive}/tokens/{rest[0]}", headers=auth(key))
        print(f"✓ revoked {rest[0]}"); return
    fail(f"unknown command {cmd}")

main()
PYEOF
