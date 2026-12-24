"""Read-only. For npm node_modules folders listed on stdin: how many packages can be proven identical
to npm's cached original, and how do install times cluster for the rest?"""
import base64, hashlib, json, os, sys, tarfile
cache = os.path.expanduser("~/.npm/_cacache/content-v2/sha512/")
seen = {}
def original(integrity):
    for part in integrity.split():
        if part.startswith("sha512-"):
            h = base64.b64decode(part[7:]).hex(); p = cache + h[:2] + "/" + h[2:4] + "/" + h[4:]
            return p if os.path.exists(p) else None
for nm in map(str.strip, sys.stdin):
    try: have = json.load(open(nm + "/.package-lock.json"))["packages"]
    except OSError: print("no record", nm); continue
    n = cached = same = 0; bad = []; births = []
    for k, v in have.items():
        d = os.path.dirname(nm) + "/" + k
        if v.get("link") or not os.path.isdir(d): continue
        n += 1
        t = original(v.get("integrity", ""))
        births.append((os.stat(d).st_birthtime, k))
        if not t: continue
        cached += 1
        if t not in seen:
            with tarfile.open(t) as tar:
                seen[t] = {m.name.split("/", 1)[1]: hashlib.sha256(tar.extractfile(m).read()).digest() for m in tar if m.isfile() and "/" in m.name}
        want, ok = seen[t], True
        for r, ds, fs in os.walk(d):
            if r == d and "node_modules" in ds: ds.remove("node_modules")
            for f in fs:
                p = os.path.join(r, f); rel = os.path.relpath(p, d)
                if os.path.islink(p) or f == ".DS_Store": continue
                if want.get(rel) != hashlib.sha256(open(p, "rb").read()).digest(): ok = False; bad.append(k + "/" + rel)
        same += ok
    births.sort(); groups = 1 + sum(b[0] - a[0] > 60 for a, b in zip(births, births[1:]))
    print(f"{n:5} packages {cached:5} cached {same:5} identical  {groups} install times  {nm[-60:]}  {bad[:3]}")
