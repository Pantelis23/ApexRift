#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/perf-selfcompile.sh -- the baseline: where krc's self-compile inside ApexRift spends its time.
#
# usage: tools/perf-selfcompile.sh [--accel tcg|kvm|both] [--runs N] [--hz HZ] [--redirect] [--out DIR]
#   --accel   tcg (what the gates run), kvm (-enable-kvm -cpu host, closer to hardware), or both (default)
#   --runs    timed runs per accelerator, all instruments OFF (default 3); the figure is their median
#   --hz      the sampling rate of the profile run (default 1000; 100..10000 in steps of 100)
#   --redirect  the compile's output (krc's warnings) goes to a file, `run ... > /krc.log`, not
#             the console. THE CONFIGURATION THE MEMORY TASKS ARE JUDGED IN: under KVM every byte
#             the console prints is a VM exit to QEMU's emulated VGA text window, CRTC cursor and
#             UART -- about half the compile, and swinging with the host's load -- which says
#             nothing about the kernel's allocator or traps and drowns their changes.
#   --out     where the logs, dumps and summary go (default: a new /var/tmp/ax-perf-run.XXXXXX)
#
# THE SAME COMPILE tools/selfhost-ring3.sh gates -- krc at ring 3 compiling its own source plus the
# shim -- and every run checks its output against the host compiler's, so a number never comes from
# a compile that went wrong. Per accelerator, each run in its own boot:
#
#   1. N TIMED runs, every instrument off. `perf show` gives the run's cycles (the always-on rdtsc
#      bracket around the program); `perf trapbench` the round trip of a null syscall from ring 3.
#      The baseline is the median of these.
#   2. one COUNTED run under `perf on`: syscalls per slot with their handler cycles, and the arena's
#      allocations split into search / poison / coalesce / peak walk. Its own run cycles are printed
#      beside the baseline so the instrument's cost is visible rather than assumed.
#   3. one PROFILED run under `perf trace` + `perf prof HZ`, dumped through -debugcon: the sampled
#      functions (tools/perf_report.py) and the allocation trace, replayed on the host
#      (tools/allocreplay.kr --stats, and --time for the host's own allocator cost).
#   4. the ranked table of where the time goes, tools/perf_rank.py, from all of the above.
#
# THE COMPILE IS THE FIRST THING EVERY BOOT DOES TO THE ARENA. `perf trapbench` allocates its code
# there and launches 15 ring-3 loops, and x86_64 never resets the arena's free list between
# programs (arena_reclaim only marks blocks free), so a bench run first would start the measured
# compile from another heap layout than the timed ones. It runs after the compile, after `perf off`
# (which also fixes the trace's final heap digest before the bench touches the heap).
#
# The load average is printed before every boot: this machine is shared, and a figure taken under
# load says so. Nothing here is a gate; it measures. summary.txt in --out has every figure.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
ACCEL=both; RUNS=3; HZ=1000; OUT=""; REDIRECT=0
usage() { echo "usage: tools/perf-selfcompile.sh [--accel tcg|kvm|both] [--runs N] [--hz HZ] [--redirect] [--out DIR]"; exit 2; }
while [ $# -gt 0 ]; do
    case "$1" in
        --accel) ACCEL="${2:-}"; shift 2 ;;
        --runs)  RUNS="${2:-}"; shift 2 ;;
        --hz)    HZ="${2:-}"; shift 2 ;;
        --out)   OUT="${2:-}"; shift 2 ;;
        --redirect) REDIRECT=1; shift ;;
        *) usage ;;
    esac
done
case "$ACCEL" in tcg|kvm|both) ;; *) usage ;; esac
case "$RUNS" in ''|*[!0-9]*) usage ;; esac
case "$HZ" in ''|*[!0-9]*) usage ;; esac
[ "$RUNS" -ge 1 ] || usage
[ -n "$OUT" ] || OUT="$(mktemp -d -p /var/tmp ax-perf-run.XXXXXX)"
mkdir -p "$OUT"
KR="${KERNRIFT:-$DIR/ci/.krc/kernrift}"
[ -f "$KR/Makefile" ] || KR="$DIR/../KernRift"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
command -v qemu-system-x86_64 >/dev/null 2>&1 || { echo "no qemu-system-x86_64"; exit 1; }

echo "=== building (output in $OUT) ==="
make -s -C "$KR" build/krc.kr >/dev/null || { echo "cannot make krc.kr"; exit 1; }
cat "$KR/build/krc.kr" "$DIR/tools/krc_shim.kr" > "$OUT/self.kr"
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$OUT/self.kr" -o "$OUT/krc.arx" >/dev/null 2>&1 || { echo "krc.arx does not build"; exit 1; }
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=asm "$OUT/self.kr" -o "$OUT/krc.s" >/dev/null 2>&1 || { echo "the krc listing does not build"; exit 1; }
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000 \
    "$DIR/kernel.kr" -o "$OUT/apexrift.img" >/dev/null 2>&1 || { echo "kernel.kr does not build"; exit 1; }
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/allocreplay.kr" -o "$OUT/allocreplay" >/dev/null 2>&1 || { echo "allocreplay does not build"; exit 1; }
WANT="$(python3 -I - "$OUT/krc.arx" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read()
h = 0xcbf29ce484222325
for b in d:
    h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
print("%016x  %d bytes" % (h, len(d)))
PY
)"
echo "host compiler's krc.arx: $WANT"

# A boot that faults leaves QEMU idle at a dead shell until this runs out. The slowest boot measured
# (TCG, perf trace + prof) is well under ten minutes on a loaded desktop; BOOT_SECS overrides.
BOOT_SECS="${BOOT_SECS:-1200}"
# boot <accel> <tag> <shell lines...>: one QEMU boot with krc and its source imported; the serial
# output goes to $OUT/<tag>.txt, the -debugcon stream to $OUT/<tag>.dump.
boot() {
    local accel="$1" tag="$2"; shift 2
    local acc=() script t0 t1
    [ "$accel" = kvm ] && acc=(-enable-kvm -cpu host)
    script="\nmkdir /bin\nimport opt/krc /bin/krc\nimport opt/self /self.kr\n"
    for l in "$@"; do script="$script$l\n"; done
    script="${script}poweroff\n"
    echo "  [$tag] load average before: $(cut -d' ' -f1-3 /proc/loadavg)"
    t0="$(date +%s%N)"
    printf "$script" | timeout "$BOOT_SECS" qemu-system-x86_64 "${acc[@]}" -m 1024 -no-reboot -display none -serial stdio -nic none \
        -kernel "$OUT/apexrift.img" -fw_cfg "name=opt/krc,file=$OUT/krc.arx" -fw_cfg "name=opt/self,file=$OUT/self.kr" \
        -debugcon "file:$OUT/$tag.dump" 2>/dev/null | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g' > "$OUT/$tag.txt"
    t1="$(date +%s%N)"
    echo "$(( (t1 - t0) / 1000000 ))" > "$OUT/$tag.wall_ms"
    if grep -qF "sum: $WANT  /r3.arx" "$OUT/$tag.txt"; then
        echo "  [$tag] output byte-identical to the host's; boot-to-poweroff $(cat "$OUT/$tag.wall_ms") ms"
    else
        echo "  [$tag] FAILED: the compile's output does not match the host's (see $OUT/$tag.txt)"
        grep -m1 '^EXCEPTION' "$OUT/$tag.txt" | sed "s/^/  [$tag]   the kernel faulted: /"
        return 1
    fi
}
COMPILE="run /bin/krc --arch=x86_64 --target=none --emit=arx /self.kr -o /r3.arx"
[ "$REDIRECT" = 1 ] && COMPILE="$COMPILE > /krc.log"
echo "console: $([ "$REDIRECT" = 1 ] && echo "redirected to /krc.log (--redirect)" || echo "the compile prints to the console")"
FAILED=0
ACCELS="$ACCEL"; [ "$ACCEL" = both ] && ACCELS="tcg kvm"
for A in $ACCELS; do
    echo "=== $A: $RUNS timed runs, instruments off ==="
    for i in $(seq 1 "$RUNS"); do
        boot "$A" "$A-time$i" "$COMPILE" "perf show" "perf trapbench" "sum /r3.arx" || FAILED=1
    done
    echo "=== $A: counted run (perf on) ==="
    boot "$A" "$A-count" "perf on" "$COMPILE" "perf off" "perf trapbench" "perf show" "perf dump" "sum /r3.arx" || FAILED=1
    echo "=== $A: profiled run (perf trace + perf prof $HZ) ==="
    boot "$A" "$A-prof" "perf trace" "perf prof $HZ" "$COMPILE" "perf off" "perf trapbench" "perf show" "perf dump" "sum /r3.arx" || FAILED=1
    python3 -I "$DIR/tools/perf_report.py" "$OUT/$A-count.dump" > "$OUT/$A-count.report" 2>&1
    python3 -I "$DIR/tools/perf_report.py" "$OUT/$A-prof.dump" --arx "$OUT/krc.arx" --asm "$OUT/krc.s" > "$OUT/$A-prof.report" 2>&1
    "$OUT/allocreplay" "$OUT/$A-prof.dump" --stats > "$OUT/$A-replay.txt" 2>&1 || FAILED=1
    "$OUT/allocreplay" "$OUT/$A-prof.dump" --time 5 2>&1 | tail -1 >> "$OUT/$A-replay.txt"
    python3 -I "$DIR/tools/perf_rank.py" "$OUT" "$A" > "$OUT/$A-rank.txt" 2>&1 || FAILED=1
done

# ---- the summary ----------------------------------------------------------------------------------
python3 -I - "$OUT" "$RUNS" $ACCELS > "$OUT/summary.txt" <<'PY'
import os, re, statistics, sys
out, runs, accels = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
def field(txt, key):
    m = re.search(r'^perf %s +(\d+)$' % re.escape(key), txt, re.M)
    return int(m.group(1)) if m else None
for a in accels:
    cyc, hz, wall, tb = [], [], [], []
    for i in range(1, runs + 1):
        t = open(os.path.join(out, "%s-time%d.txt" % (a, i))).read()
        cyc.append(field(t, "last_run_cycles")); hz.append(field(t, "tsc_hz"))
        wall.append(int(open(os.path.join(out, "%s-time%d.wall_ms" % (a, i))).read()))
        m = re.search(r'^perf trapbench n=\d+ int80=(\d+) syscall=(\d+) loop=(\d+)$', t, re.M)
        tb.append(tuple(int(x) for x in m.groups()) if m else (0, 0, 0))
    med = statistics.median(cyc); h = statistics.median(hz)
    print("== %s ==" % a)
    print("compile cycles, instruments off (%d runs): %s" % (runs, " ".join(str(c) for c in cyc)))
    print("  median %d cycles = %.0f ms at %.3f GHz TSC" % (med, 1000.0 * med / h, h / 1e9))
    print("  boot-to-poweroff wall ms: %s" % " ".join(str(w) for w in wall))
    print("  trapbench (int80 syscall loop) cycles per call: %s" % "  ".join("%d %d %d" % x for x in tb))
    ct = open(os.path.join(out, "%s-count.txt" % a)).read()
    cc = field(ct, "last_run_cycles")
    print("counted run (perf on): %d cycles = %+.1f%% against the median (the instrument's cost)" % (cc, 100.0 * (cc - med) / med))
    pt = open(os.path.join(out, "%s-prof.txt" % a)).read()
    pc = field(pt, "last_run_cycles")
    print("profiled run (perf trace + prof): %d cycles = %+.1f%% against the median" % (pc, 100.0 * (pc - med) / med))
    print()
    print("WHERE THE TIME GOES (tools/perf_rank.py):")
    print(open(os.path.join(out, "%s-rank.txt" % a)).read())
    print(open(os.path.join(out, "%s-count.report" % a)).read())
    print(open(os.path.join(out, "%s-prof.report" % a)).read())
    print(open(os.path.join(out, "%s-replay.txt" % a)).read())
PY
cat "$OUT/summary.txt"
echo "=== logs, dumps and summary in $OUT ==="
[ "$FAILED" = 0 ]
