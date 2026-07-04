#!/usr/bin/env bash
# DataEcho memory helper — durable agent memory on a private cloud drive.
#
# Model: one drive ("Agent Memory") holding MEMORY.md (the index — one line per
# memory) plus memories/<slug>.md (one fact per file, YAML frontmatter + body).
# Every mutation commits fact + index in ONE atomic batch (CAS on the drive
# version, retried on conflict) — the index can never disagree with the files.
#
# usage:
#   memory.sh recall [QUERY] [--scope KEY] [--full] [--limit N]
#   memory.sh remember SLUG [--type user|decision|insight|task|reference]
#                           [--scope KEY] [--desc "…"] [--body "…" | --from FILE | stdin]
#   memory.sh forget SLUG
#   memory.sh reindex
#   memory.sh history
#   memory.sh restore VERSION_ID
#   memory.sh handoff [--write] [--ttl 7d] [--label L]
#   memory.sh tokens | revoke dtok_xxx
#   memory.sh init
#
# Auth: --api-key / $ARTIFACT_API_KEY / $ARTIFACT_DRIVE_TOKEN / ~/.artifact/credentials.
# Drive: $MEMORY_DRIVE (name or drv_… id), default "Agent Memory" (auto-created).
set -euo pipefail
export ARTIFACT_BASE_URL="${ARTIFACT_BASE_URL:-https://dataecho.ai}"
# fd 3 carries the caller's stdin past the heredoc (which occupies fd 0 for python)
exec python3 - "$@" 3<&0 <<'PYEOF'
import sys, os, json, re, hashlib, time, urllib.request, urllib.error, urllib.parse, pathlib

BASE = os.environ["ARTIFACT_BASE_URL"].rstrip("/")
INDEX = "MEMORY.md"
FACT_DIR = "memories/"
TYPES = ("user", "decision", "insight", "task", "reference")
DASH = "—"  # em dash used in index lines
LINE_RE = re.compile(r"^- (\S+) \[(\w+)\] \((\S+)\) " + DASH + r" (.*)$")
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
HEADER = (
    "# Agent Memory " + DASH + " index\n\n"
    "One line per memory: `- slug [type] (scope) " + DASH + " description`.\n"
    "Managed by memory.sh " + DASH + " safe to edit by hand; rebuild anytime with `memory.sh reindex`.\n\n"
)
BODY_WARN_BYTES = 8000
CAS_ATTEMPTS = 4

def fail(msg, code=1):
    print(f"memory.sh: {msg}", file=sys.stderr); sys.exit(code)

class Conflict(Exception):
    pass

def resolve_key(args):
    if "--api-key" in args:
        i = args.index("--api-key"); v = args[i+1]; del args[i:i+2]; return v
    for env in ("ARTIFACT_API_KEY", "ARTIFACT_DRIVE_TOKEN"):
        if os.environ.get(env): return os.environ[env].strip()
    cred = pathlib.Path.home() / ".artifact" / "credentials"
    if cred.is_file() and cred.read_text().strip(): return cred.read_text().strip()
    fail("no credential: pass --api-key, set ARTIFACT_API_KEY, or write ~/.artifact/credentials\n"
         "  (no account yet? see the Setup section of SKILL.md " + DASH + " one email-code handshake)")

def req(method, path, key=None, body=None, raw=False, data=None, headers=None, allow409=False):
    url = path if path.startswith("http") else BASE + path
    h = dict(headers or {})
    h.setdefault("User-Agent", "dataecho-memory/1.0 memory.sh")
    if key: h["Authorization"] = f"Bearer {key}"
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
        if e.code == 409 and allow409: raise Conflict(err.get("message", "conflict"))
        fail(f"{method} {url} → {e.code}: {err.get('message', err.get('error', err))}")

def enc(path): return "/".join(urllib.parse.quote(s, safe="") for s in path.split("/"))

def resolve_drive(key, create=True):
    ref = os.environ.get("MEMORY_DRIVE", "").strip() or "Agent Memory"
    if ref.startswith("drv_"): return ref
    if key.startswith("drv_live_"):
        fail("drive tokens can't list drives by name " + DASH + " set MEMORY_DRIVE to the drv_… id from the share block")
    for d in req("GET", "/api/v1/drives", key)["drives"]:
        if d["name"] == ref: return d["id"]
    if not create: return None
    d = req("POST", "/api/v1/drives", key, body={"name": ref})["drive"]
    print(f"(created memory drive \"{ref}\" {DASH} {d['id']})", file=sys.stderr)
    return d["id"]

def drive_state(key, drive):
    out = req("GET", f"/api/v1/drives/{drive}/files", key)
    return out["currentVersionId"], {f["path"]: f["etag"] for f in out["files"]}

def read_file(key, drive, path):
    return req("GET", f"/api/v1/drives/{drive}/files/{enc(path)}", key, raw=True).decode()

def stage(key, drive, path, text):
    data = text.encode()
    s = req("POST", f"/api/v1/drives/{drive}/files/uploads", key,
            body={"path": path, "contentType": "text/markdown; charset=utf-8",
                  "size": len(data), "hash": hashlib.sha256(data).hexdigest()})
    req("PUT", s["url"], raw=True, data=data, headers={"Content-Type": s["headers"]["Content-Type"]})
    return s["uploadId"]

def batch(key, drive, ops, base_version):
    return req("PATCH", f"/api/v1/drives/{drive}/files", key,
               body={"baseVersionId": base_version, "operations": ops}, allow409=True)

# ---------- index ----------

def parse_index(text):
    header, entries, tail = [], [], []
    for line in text.splitlines():
        m = LINE_RE.match(line)
        if m:
            entries.append({"slug": m.group(1), "type": m.group(2), "scope": m.group(3), "desc": m.group(4)})
        elif entries:
            if line.strip(): tail.append(line)
        else:
            header.append(line)
    return "\n".join(header).rstrip("\n") + "\n\n" if header else HEADER, entries, tail

def entry_line(e):
    return f"- {e['slug']} [{e['type']}] ({e['scope']}) {DASH} {e['desc']}"

def render_index(header, entries, tail):
    out = header + "\n".join(entry_line(e) for e in entries) + "\n"
    if tail: out += "\n" + "\n".join(tail) + "\n"
    return out

# ---------- facts ----------

def make_fact(slug, type_, scope, desc, created, updated, body):
    return (f"---\nname: {slug}\ntype: {type_}\nscope: {scope}\ndescription: {desc}\n"
            f"created: {created}\nupdated: {updated}\n---\n\n{body.strip()}\n")

def parse_fact(text):
    meta, body = {}, text
    if text.startswith("---"):
        parts = text.split("---", 2)
        if len(parts) >= 3:
            for line in parts[1].splitlines():
                if ":" in line:
                    k, v = line.split(":", 1); meta[k.strip()] = v.strip()
            body = parts[2]
    return meta, body.strip()

def derive_desc(body):
    line = next((l for l in body.strip().splitlines() if l.strip()), "")
    line = re.sub(r"[#*`_\[\]]", "", line).strip()
    return (line[:97] + "…") if len(line) > 100 else (line or "(no description)")

def today(): return time.strftime("%Y-%m-%d", time.gmtime())

def tokens_of(*texts):
    # crude singular/plural + -ing folding so "tabs"~"tab", "choosing"~"choose" collide
    toks = set()
    for x in texts:
        for t in re.split(r"[^a-z0-9]+", x.lower()):
            if len(t) <= 2: continue
            t = re.sub(r"(ing|es|s)$", "", t) or t
            if len(t) > 2: toks.add(t)
    return toks

def flag(args, name, default=None, boolean=False):
    if name in args:
        i = args.index(name)
        if boolean: del args[i:i+1]; return True
        v = args[i+1]; del args[i:i+2]; return v
    return False if boolean else default

# ---------- commands ----------

def cmd_recall(key, rest):
    scope = flag(rest, "--scope"); full = flag(rest, "--full", boolean=True)
    limit = int(flag(rest, "--limit", default="5"))
    query = rest[0] if rest else None
    drive = resolve_drive(key, create=False)
    if drive is None:
        print(f"No memory yet. Save the first one:\n  memory.sh remember <slug> --type insight --body \"…\""); return
    _, etags = drive_state(key, drive)
    if INDEX not in etags:
        print("No memories yet in this drive. `memory.sh remember <slug> …` creates the first."); return
    header, entries, tail = parse_index(read_file(key, drive, INDEX))
    if scope: entries = [e for e in entries if e["scope"] in ("global", scope)]
    if not query:
        if not entries: print("Memory index is empty."); return
        print(render_index(header, entries, tail).rstrip("\n"))
        print(f"\n({len(entries)} memories {DASH} `memory.sh recall <query>` loads matching facts)")
        if not full: return
        matched = entries
    else:
        q = query.lower()
        matched = [e for e in entries if q in entry_line(e).lower()
                   or tokens_of(q) <= tokens_of(e["slug"], e["desc"])]
        if not matched: print(f"No memories match \"{query}\"."); return
        for e in matched: print(entry_line(e))
    show = matched if full else matched[:limit]
    for e in show:
        print(f"\n{'─'*8} {e['slug']} {'─'*8}")
        try: print(read_file(key, drive, FACT_DIR + e["slug"] + ".md").strip())
        except SystemExit: print(f"(fact file missing {DASH} run `memory.sh reindex`)")
    if len(matched) > len(show):
        print(f"\n(+{len(matched)-len(show)} more matches {DASH} use --full or --limit)")

def cmd_remember(key, rest):
    if not rest: fail("remember needs a SLUG")
    slug = rest.pop(0)
    if not SLUG_RE.match(slug): fail(f"bad slug \"{slug}\" (lowercase-kebab, ≤64 chars, e.g. user-prefers-tabs)")
    type_ = flag(rest, "--type"); scope = flag(rest, "--scope")
    desc = flag(rest, "--desc"); body = flag(rest, "--body")
    src = flag(rest, "--from")
    if body is None and src: body = pathlib.Path(src).read_text()
    if body is None:
        try:  # caller's real stdin arrives on fd 3 (see the bash shim)
            with os.fdopen(3) as fd3:
                if not fd3.isatty():
                    piped = fd3.read()
                    if piped.strip(): body = piped
        except OSError:
            pass
    if type_ and type_ not in TYPES: fail(f"--type must be one of: {', '.join(TYPES)}")
    drive = resolve_drive(key)
    fact_path = FACT_DIR + slug + ".md"

    for attempt in range(CAS_ATTEMPTS):
        version, etags = drive_state(key, drive)
        existing = None
        if fact_path in etags:
            existing, old_body = parse_fact(read_file(key, drive, fact_path))
            if body is None: body = old_body
        if body is None or not body.strip():
            fail("no body: pass --body, --from FILE, or pipe it on stdin")
        f_type = type_ or (existing or {}).get("type", "insight")
        f_scope = scope or (existing or {}).get("scope", "global")
        f_desc = desc or ((existing or {}).get("description") if existing and body == old_body else None) or derive_desc(body)
        created = (existing or {}).get("created", today())
        index_text = read_file(key, drive, INDEX) if INDEX in etags else HEADER
        header, entries, tail = parse_index(index_text)
        entry = {"slug": slug, "type": f_type, "scope": f_scope, "desc": f_desc}
        if existing is None and attempt == 0:
            mine = tokens_of(slug, f_desc)
            similar = [e for e in entries if e["slug"] != slug and
                       len(mine & tokens_of(e["slug"], e["desc"])) >= max(2, min(len(mine), len(tokens_of(e["slug"], e["desc"]))) // 2)]
            if similar:
                print(f"⚠ similar existing memories {DASH} update one of these instead if it's the same fact:", file=sys.stderr)
                for e in similar[:3]: print("  " + entry_line(e), file=sys.stderr)
        idx = next((i for i, e in enumerate(entries) if e["slug"] == slug), None)
        if idx is None: entries.append(entry)
        else: entries[idx] = entry

        fact_text = make_fact(slug, f_type, f_scope, f_desc, created, today(), body)
        if len(fact_text.encode()) > BODY_WARN_BYTES:
            print(f"⚠ fact is {len(fact_text.encode())} bytes {DASH} consider splitting; big facts cost recall tokens", file=sys.stderr)
        ops = [{"op": "put", "path": fact_path, "uploadId": stage(key, drive, fact_path, fact_text)},
               {"op": "put", "path": INDEX, "uploadId": stage(key, drive, INDEX, render_index(header, entries, tail))}]
        if fact_path in etags: ops[0]["ifMatch"] = etags[fact_path]
        if INDEX in etags: ops[1]["ifMatch"] = etags[INDEX]
        try:
            batch(key, drive, ops, version)
            print(f"✓ {'updated' if existing else 'remembered'} {slug} [{f_type}] ({f_scope}) {DASH} {f_desc}")
            return
        except Conflict:
            time.sleep(0.3 * (attempt + 1))
    fail("memory is being written by another session; try again")

def cmd_forget(key, rest):
    if not rest: fail("forget needs a SLUG")
    slug = rest[0]; fact_path = FACT_DIR + slug + ".md"
    drive = resolve_drive(key, create=False) or fail("no memory drive yet")
    for attempt in range(CAS_ATTEMPTS):
        version, etags = drive_state(key, drive)
        header, entries, tail = parse_index(read_file(key, drive, INDEX)) if INDEX in etags else (HEADER, [], [])
        kept = [e for e in entries if e["slug"] != slug]
        if len(kept) == len(entries) and fact_path not in etags:
            fail(f"no memory named \"{slug}\"")
        ops = []
        if INDEX in etags:
            ops.append({"op": "put", "path": INDEX, "ifMatch": etags[INDEX],
                        "uploadId": stage(key, drive, INDEX, render_index(header, kept, tail))})
        if fact_path in etags:
            ops.append({"op": "delete", "path": fact_path, "ifMatch": etags[fact_path]})
        try:
            batch(key, drive, ops, version)
            print(f"✓ forgot {slug}"); return
        except Conflict:
            time.sleep(0.3 * (attempt + 1))
    fail("memory is being written by another session; try again")

def cmd_reindex(key, rest):
    drive = resolve_drive(key)
    for attempt in range(CAS_ATTEMPTS):
        version, etags = drive_state(key, drive)
        entries = []
        for path in sorted(p for p in etags if p.startswith(FACT_DIR) and p.endswith(".md")):
            slug = path[len(FACT_DIR):-3]
            meta, body = parse_fact(read_file(key, drive, path))
            entries.append({"slug": meta.get("name", slug), "type": meta.get("type", "insight"),
                            "scope": meta.get("scope", "global"),
                            "desc": meta.get("description") or derive_desc(body)})
        ops = [{"op": "put", "path": INDEX, "uploadId": stage(key, drive, INDEX, render_index(HEADER, entries, []))}]
        if INDEX in etags: ops[0]["ifMatch"] = etags[INDEX]
        try:
            batch(key, drive, ops, version)
            print(f"✓ index rebuilt from {len(entries)} fact files"); return
        except Conflict:
            time.sleep(0.3 * (attempt + 1))
    fail("memory is being written by another session; try again")

def cmd_history(key, rest):
    drive = resolve_drive(key, create=False) or fail("no memory drive yet")
    out = req("GET", f"/api/v1/drives/{drive}/versions", key)
    for v in out["versions"]:
        cur = "*" if v["isCurrent"] else " "
        print(f"{cur} {v['id']}  {v['operation']:8}  {v['fileCount']:3} files  {v['createdAt']}  [{v['createdBy']}]")
    print(f"\nrestore any point: memory.sh restore <versionId>")

def cmd_restore(key, rest):
    if not rest: fail("restore needs a VERSION_ID (see `memory.sh history`)")
    drive = resolve_drive(key, create=False) or fail("no memory drive yet")
    out = req("POST", f"/api/v1/drives/{drive}/versions/{rest[0]}/restore", key, body={})
    print(f"✓ restored {out['fileCount']} files from {rest[0]} (new version {out['versionId']})")

def cmd_handoff(key, rest):
    perms = "write" if flag(rest, "--write", boolean=True) else "read"
    body = {"perms": perms, "label": flag(rest, "--label", default="memory handoff")}
    ttl = flag(rest, "--ttl", default="7d")
    if ttl: body["ttl"] = ttl
    drive = resolve_drive(key)
    out = req("POST", f"/api/v1/drives/{drive}/tokens", key, body=body)
    print(f"⚠ secret shown ONCE {DASH} give this to the receiving agent:\n")
    print(json.dumps(out["shareBlock"], indent=2))
    print(f"\nReceiving agent runs:\n  export ARTIFACT_DRIVE_TOKEN='<token above>'\n"
          f"  export MEMORY_DRIVE='{drive}'\n  memory.sh recall")

def cmd_tokens(key, rest):
    drive = resolve_drive(key, create=False) or fail("no memory drive yet")
    for t in req("GET", f"/api/v1/drives/{drive}/tokens", key)["tokens"]:
        print(f"{t['id']}  {t['perms']:5}  label={t.get('label') or '-'}  expires={t.get('expiresAt') or 'never'}")

def cmd_revoke(key, rest):
    if not rest: fail("revoke needs a dtok_… id (see `memory.sh tokens`)")
    drive = resolve_drive(key, create=False) or fail("no memory drive yet")
    req("DELETE", f"/api/v1/drives/{drive}/tokens/{rest[0]}", key)
    print(f"✓ revoked {rest[0]}")

def cmd_init(key, rest):
    drive = resolve_drive(key)
    version, etags = drive_state(key, drive)
    if INDEX not in etags:
        ops = [{"op": "put", "path": INDEX, "uploadId": stage(key, drive, INDEX, HEADER)}]
        try: batch(key, drive, ops, version)
        except Conflict: pass  # someone else initialized concurrently — fine
        _, etags = drive_state(key, drive)
    facts = sum(1 for p in etags if p.startswith(FACT_DIR))
    print(f"✓ memory ready {DASH} drive {drive}, {facts} memories, base {BASE}")
    print(f"  start every session with: memory.sh recall")

def main():
    args = sys.argv[1:]
    if not args: fail("missing command (recall|remember|forget|reindex|history|restore|handoff|tokens|revoke|init)")
    key = resolve_key(args)
    cmd, rest = args[0], args[1:]
    fn = {"recall": cmd_recall, "remember": cmd_remember, "forget": cmd_forget,
          "reindex": cmd_reindex, "history": cmd_history, "restore": cmd_restore,
          "handoff": cmd_handoff, "tokens": cmd_tokens, "revoke": cmd_revoke,
          "init": cmd_init}.get(cmd)
    if not fn: fail(f"unknown command {cmd}")
    fn(key, rest)

main()
PYEOF
