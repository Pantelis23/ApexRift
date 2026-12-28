#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# tools/perf_rank.py -- the ranked "where the time goes" table from one tools/perf-selfcompile.sh
# output directory.
#
# usage: tools/perf_rank.py <OUT> <tcg|kvm>        (TOPN=<n> krc functions listed apart, default 10)
#
# THE KERNEL ROWS are exact rdtsc accounting from one instrumented run: the syscall handlers and
# the allocator's split. Both the counted run (perf on) and the profiled run (perf trace + prof)
# carry them; the one whose cycles sit nearer the instruments-off median is used (TCG pays for
# 1000 Hz sampling far more than KVM does, and KVM's console cost swings with the host), and its
# name is printed. THE TRAP ROW is the null round trip `perf trapbench` measured in the timed runs
# (median, its empty loop subtracted) times the syscall count. THE USER ROWS split what is left by
# the profiled run's samples, leaving out samples taken right after `int 0x80` (deferred kernel
# time; see tools/perf_report.py). Shares are of that run's cycles.
import os, re, statistics, sys
if len(sys.argv) != 3 or sys.argv[2] not in ("tcg", "kvm"):
    print("usage: tools/perf_rank.py <OUT> <tcg|kvm>")
    sys.exit(2)
out, acc = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_report as P

def dump(tag):
    return P.read_dump(os.path.join(out, "%s-%s.dump" % (acc, tag)))

def die(msg):
    print("perf_rank: " + msg)
    sys.exit(1)

def text(tag):
    try:
        return open(os.path.join(out, "%s-%s.txt" % (acc, tag))).read()
    except OSError:
        return ""

def runcyc(tag):
    m = re.search(r'^perf last_run_cycles +(\d+)$', text(tag), re.M)
    return int(m.group(1)) if m else None

# A TIMED RUN THAT FAULTED has no cycles line (or no trapbench line): it is
# named and left out, never fed to a median as None.
meds, tb, skipped = [], [], []
i = 1
while os.path.exists(os.path.join(out, "%s-time%d.txt" % (acc, i))):
    t = text("time%d" % i)
    rc = runcyc("time%d" % i)
    m = re.search(r'^perf trapbench n=\d+ int80=(\d+) syscall=(\d+) loop=(\d+)$', t, re.M)
    if rc is None or m is None:
        skipped.append("%s-time%d" % (acc, i))
    else:
        meds.append(rc)
        tb.append(tuple(int(x) for x in m.groups()))
    i += 1
if skipped:
    print("left out (no cycles or no trapbench line, see their logs): " + " ".join(skipped))
if not meds:
    die("no timed run in %s finished with both a cycles line and a trapbench line" % out)
med = statistics.median(meds)
cands = [t for t in ("count", "prof") if runcyc(t) is not None and os.path.exists(os.path.join(out, "%s-%s.dump" % (acc, t)))]
if "prof" not in cands:
    die("the profiled run (%s-prof) has no cycles line or no dump" % acc)
SRC = min(cands, key=lambda t: abs(runcyc(t) - med))
c = dump(SRC)
h = dict(zip(P.HDR, c[P.tag("PHDR")]))
if h["version"] != 2:
    die("%s-%s.dump is format version %d; this ranker takes 2 (one rip per sample; v1 interleaved callers)" % (acc, SRC, h["version"]))
sc = c[P.tag("PYSC")]; al = dict(zip(P.ALOC, c[P.tag("PALOC")]))
n = [sc[2*i] for i in range(17)]; cy = [sc[2*i+1] for i in range(17)]
run = h["run_cyc"]
i80 = statistics.median(x[0] for x in tb); sysc = statistics.median(x[1] for x in tb); loop = statistics.median(x[2] for x in tb)
trap = (i80 - loop) * sum(n)
rows = []
rows.append(("kernel: int 0x80 trap entry+exit (%d calls x %d cyc, trapbench)" % (sum(n), i80 - loop), trap))
rows.append(("kernel: arena poison (0xFF over every allocated block)", al["poison_cyc"]))
rows.append(("kernel: arena peak update (arena_note_peak: a compare since Task 2; a whole-list walk per alloc before)", al["peak_cyc"]))
rows.append(("kernel: arena first-fit search + split (heap_fit_in)", al["fit_cyc"]))
rows.append(("kernel: arena coalesce", al["coal_cyc"]))
rows.append(("kernel: mem_alloc handler, rest (dispatch, arena_alloc wrapper, timing)", cy[7] - al["alloc_cyc"]))
rows.append(("kernel: mem_free handler", cy[8]))
rows.append(("kernel: con_write handler (%d calls)" % n[1], cy[1]))
oth = sum(cy) - cy[1] - cy[7] - cy[8]
rows.append(("kernel: other handlers (file I/O, cmdline, ...)", oth))
kern = trap + sum(cy)
user = run - kern
# user split from the profile
p = dump("prof")
ph = dict(zip(P.HDR, p[P.tag("PHDR")]))
if ph["version"] != 2:
    die("%s-prof.dump is format version %d; this ranker takes 2 (one rip per sample; v1 interleaved callers)" % (acc, ph["version"]))
smp = p[P.tag("PSMPL")]
syms, dead, code, memoff = P.symbol_map(os.path.join(out, "krc.arx"), os.path.join(out, "krc.s"))
import bisect
starts = [s for s, _, _ in syms]; base = ph["img_base"]
cnt = {}; aft = 0; outside = 0
for rip in smp:
    off = rip - base; k = bisect.bisect_right(starts, off) - 1
    if k < 0 or off >= syms[k][1]:
        outside += 1; continue
    co = off - memoff
    if co >= 2 and code[co-2] == 0xCD and code[co-1] == 0x80:
        aft += 1; continue
    cnt[syms[k][2]] = cnt.get(syms[k][2], 0) + 1
us = sum(cnt.values())
top = sorted(cnt.items(), key=lambda x: -x[1])
TOPN = int(os.environ.get("TOPN", "8"))
for nm, k in top[:TOPN]:
    rows.append(("user: krc %s" % nm, user * k / us))
rest = sum(k for _, k in top[TOPN:])
rows.append(("user: the rest of krc (%d more functions)" % (len(top) - TOPN), user * rest / us))
rows.sort(key=lambda r: -r[1])
print("instruments-off median %d cycles over %d runs; kernel rows from the %s run (%+.1f%%)" % (med, len(meds), SRC, 100.0 * (run - med) / med))
print("%s run %d cycles; kernel %d (%.2f%%), user %d (%.2f%%); samples %d (after int 0x80 %d = %.2f%%, outside %d)"
      % (SRC, run, kern, 100.0*kern/run, user, 100.0*user/run, len(smp), aft, 100.0*aft/len(smp), outside))
print("trapbench medians: int80 %d syscall %d loop %d" % (i80, sysc, loop))
print("| rank | where | cycles | share of the compile |")
print("|---|---|---|---|")
for r, (nm, v) in enumerate(rows, 1):
    print("| %d | %s | %.0f | %.2f %% |" % (r, nm, v, 100.0 * v / run))
