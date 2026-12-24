"""Read-only. For every npm node_modules under a folder: would a change-time test work, i.e. are files untouched since install?"""
import os, sys
n = late = 0
for r, ds, fs in os.walk(sys.argv[1]):
    if os.path.basename(r) == "node_modules":
        ds[:] = []
        m = r + "/.package-lock.json"
        if not os.path.exists(m): continue
        t = max(os.stat(m).st_mtime, os.stat(m).st_ctime); worst = 0
        for a, b, c in os.walk(r):
            b[:] = [x for x in b if x not in (".cache", ".vite", ".vite-temp", ".prisma")]
            for f in c:
                if f == ".DS_Store": continue
                d = os.lstat(a + "/" + f).st_ctime - t
                if d > worst: worst, w = d, a + "/" + f
        n += 1
        if worst > 60: late += 1; print(round(worst), "s", w[-110:])
print(n, "folders,", late, "with a change time over 60 s after the install record")
