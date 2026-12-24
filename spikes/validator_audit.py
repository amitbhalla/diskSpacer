"""Read-only audit of the items `dscli suggest` calls SAFE. Usage: python3 -I validator_audit.py <suggest output>"""
import os, re, sys, json, glob
home = os.path.expanduser("~"); safe = False; items = []
for l in open(sys.argv[1], errors="replace"):
    if l.startswith("==="): safe = "SAFE" in l
    m = re.match(r".*?\[([\w.]+)\] (.*?)  —  (.*?)  used", l)
    if m and safe: items.append((m[1], m[2], m[3].replace("~", home, 1)))
def load(p):
    try: return json.load(open(p))
    except Exception: return None
norm = lambda s: re.sub(r"[-_.]+", "-", s).lower()
for rule, title, loc in items:
    if rule == "node":
        nm = loc + "/node_modules"; out = []
        inst = load(nm + "/.package-lock.json"); lock = load(loc + "/package-lock.json")
        if inst is None: out.append("no .package-lock.json; other lockfiles: " + ",".join(f for f in ("pnpm-lock.yaml", "yarn.lock", "bun.lock") if os.path.exists(loc + "/" + f)))
        if inst and lock:
            w = lock.get("packages", {}); bad = [k for k, v in inst["packages"].items() if k in w and v.get("version") != w[k].get("version")]
            if bad: out.append(f"{len(bad)} version mismatches vs lockfile e.g. {bad[:3]}")
        dots = [d for d in os.listdir(nm) if d.startswith(".") and d not in (".bin", ".package-lock.json", ".cache", ".pnpm", ".modules.yaml", ".vite", ".DS_Store")]
        if dots: out.append(f"hidden entries {dots}")
        if inst:
            t0 = os.stat(nm + "/.package-lock.json").st_mtime; odd = []
            for r, ds, fs in os.walk(nm):
                ds[:] = [d for d in ds if d not in (".cache", ".vite", ".bin")]
                for f in fs:
                    s = os.lstat(r + "/" + f)
                    # npm unpacks files with the date 1985-10-26; anything else was written later by something
                    if s.st_mtime > 5e8 + 1e6 and f != ".package-lock.json": odd.append((round((s.st_mtime - t0) / 60), (r + "/" + f)[len(nm) + 1:]))
            if odd: out.append(f"{len(odd)} files not with npm's fixed date; latest (minutes after install): {sorted(odd)[-3:]}")
        links = [l for l in glob.glob(nm + "/*") + glob.glob(nm + "/@*/*") if os.path.islink(l) and "/node_modules/" not in os.path.realpath(l)]
        if links: out.append("links out: " + ", ".join(os.path.realpath(x) for x in links[:3]))
        if out: print("NODE", loc, *out, sep="\n    ")
    elif rule == "venv":
        v = loc + "/" + title.split(" (")[0]; have = {}
        for d in glob.glob(v + "/lib/python*/site-packages/*.dist-info"):
            n, _, ver = os.path.basename(d)[:-10].rpartition("-"); have[norm(n)] = ver
        req = {}
        for f in glob.glob(loc + "/requirements*.txt"):
            for l in open(f):
                m = re.match(r"([\w.-]+)(?:\[.*?\])?\s*==\s*([^\s;#]+)", l)
                if m: req[norm(m[1])] = m[2]
        locks = [f for f in ("uv.lock", "poetry.lock") if os.path.exists(loc + "/" + f)]
        tools = {"pip", "setuptools", "wheel"}
        print("VENV", v, f"{len(have)} installed, {len(req)} pinned, locks {locks}",
              "unpinned: " + str(sorted(k for k in have if k not in req and k not in tools)[:12]) if not locks else "",
              "wrong version: " + str([(k, have[k], req[k]) for k in have if k in req and have[k] != req[k]]), sep="\n    ")
    elif rule not in ("pycache",): print(rule, title, loc)
