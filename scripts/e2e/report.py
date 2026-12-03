#!/usr/bin/env python3
"""docs/e2e/latest/summary.md from results.tsv and the files the runner left beside it."""
import glob, os, sys, collections
out = sys.argv[1]
rows = [l.rstrip("\n").split("\t") for l in open(os.path.join(out, "results.tsv")) if l.strip()]
rows = [r + [""] * (6 - len(r)) for r in rows]
def rd(name, default=""):
    p = os.path.join(out, name)
    return open(p).read().strip() if os.path.exists(p) else default
c = collections.Counter(r[2] for r in rows)
o = ["# E2E run", "", "| Result | Count |", "| --- | --- |"]
for k in ("PASS", "FAIL", "SKIP"):
    o.append("| %s | %d |" % (k, c.get(k, 0)))
o += ["", "| ID | Area | Result | Check | Screenshots | Detail |", "| --- | --- | --- | --- | --- | --- |"]
for r in rows:
    shots = ", ".join("shots/" + s for s in r[4].split()) if r[4] else ""
    o.append("| %s | %s | %s | %s | %s | %s |" % (r[0], r[1], r[2], r[3], shots, r[5].replace("|", "/")))
peak = int(rd("peak_rss_kb", "0") or 0)
o += ["", "## Resources and focus", "", "| Item | Value |", "| --- | --- |",
      "| Peak resident memory of the test app | %.0f MB |" % (peak / 1024),
      "| Free disk used during the run (df delta) | %.1f MB |" % (int(rd("disk_delta_kb", "0") or 0) / 1024),
      "| docs/e2e/latest | %.1f MB |" % (int(rd("out_kb", "0") or 0) / 1024),
      "| Test data folder | %.1f MB |" % (int(rd("home_kb", "0") or 0) / 1024),
      "| zig-out-e2e build | %.1f MB |" % (int(rd("build_kb", "0") or 0) / 1024),
      "| Focus guard checks | %s |" % rd("guard_count", "0"),
      "| MeowTerm ever front app | %s |" % ("YES, run aborted" if os.path.exists(os.path.join(out, "BLOCKED")) else "no"),
      "| App active at the end | %s |" % (rd("focus.log").split("active_at_end=")[-1].split()[0] if "active_at_end=" in rd("focus.log") else "n/a")]
ref = sorted(glob.glob(os.path.join(out, "reference", "ref-*.png")))
if ref:
    o += ["", "## Reference captures", "", "| File |", "| --- |"] + ["| reference/%s |" % os.path.basename(k) for k in ref]
print("\n".join(o))
