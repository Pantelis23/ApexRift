#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for preemption (core/arxsvc.kr, core/syscall.kr, kernel.kr).
#
# WHY. Every row that covers this passed the first time it ran, and the property
# under test is "a machine that used to hang no longer does" -- which a broken
# guard reproduces as a PASS by simply never being reached. One branch in
# particular, "never kill a program while it is inside a service", cannot be
# reached by any runtime row: its absence shows up as a half-written volume, not
# as a red row. That is exactly what prog_kill_verdict was split out for, and
# these mutants are how the split earns its place.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
TMP="${TMPDIR:-/tmp}/mutpre.$$"
mkdir -p "$TMP"
for f in core/arxsvc.kr core/syscall.kr kernel.kr; do cp "$f" "$TMP/$(basename $f).orig"; done
trap 'for f in core/arxsvc.kr core/syscall.kr kernel.kr; do cp "$TMP/$(basename $f).orig" "$f"; done; rm -rf "$TMP"' EXIT
KILLED=0; SURV=0

# ring3hang, plus a SECOND program afterwards. The second one matters: a mutant
# that masks the PIC on the way out preempts once and never again, and a run that
# only launched one program would score that as a pass.
guest() {
    bash build.sh >/dev/null 2>&1 || { echo "BUILD-FAILED"; return; }
    # ORDER MATTERS HERE. ring3test FIRST: its program exits through the trap,
    # which is the path that never reaches svc_service_leave -- so a missing
    # per-launch reset leaves the count raised and the ring3hang after it never
    # preempts. ring3busy SECOND: it is the only thing that notices the service
    # bracket going away. Two hangs to catch a masked PIC, and a final ring3test
    # to catch a kernel that survived but stopped running programs.
    printf 'ring3test\nring3busy\nring3hang\nring3hang\nring3test\necho ALIVE\npoweroff\n' \
        | timeout 90 qemu-system-x86_64 -no-reboot -display none -serial stdio \
          -kernel "$DIR/apexrift.img" 2>/dev/null \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g' > "$TMP/g.log"
    grep -qa 'ALIVE' "$TMP/g.log" || { echo "guest never reached the end (hung)"; return; }
    local n
    n="$(grep -ca 'preempted: yes' "$TMP/g.log")"
    [ "$n" = "2" ] || { echo "preempted-yes seen $n times, expected 2"; return; }
    grep -qa 'preempt selftest failures: 0' "$TMP/g.log" || { echo "selftest failed"; return; }
    grep -qa 'busy survived: yes' "$TMP/g.log" || { echo "a syscall-making program was killed"; return; }
    grep -qa 'RING3TEST DONE' "$TMP/g.log" || { echo "a normal program stopped working"; return; }
    echo "clean"
}

run() {
    local name="$1" file="$2" old="$3" new="${4:-    // MUTANT}"
    for f in core/arxsvc.kr core/syscall.kr kernel.kr; do cp "$TMP/$(basename $f).orig" "$f"; done
    OLD="$old" NEW="$new" python3 - "$file" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import io,os,sys
p=sys.argv[1]; old=os.environ["OLD"]; new=os.environ["NEW"]
s=io.open(p,encoding='utf-8').read()
assert s.count(old)==1, "pattern not unique (%d)" % s.count(old)
io.open(p,'w',encoding='utf-8').write(s.replace(old,new,1))
PY
    local out; out="$(guest)"
    if [ "$out" = "clean" ]; then
        echo "  $name: SURVIVED"; SURV=$((SURV+1))
    else
        echo "  $name: killed ($out)"; KILLED=$((KILLED+1))
    fi
}

A=core/arxsvc.kr
K=kernel.kr
S=core/syscall.kr
echo "=== baseline (must be clean, or every kill below is meaningless) ==="
for f in core/arxsvc.kr core/syscall.kr kernel.kr; do cp "$TMP/$(basename $f).orig" "$f"; done
BASE="$(guest)"
if [ "$BASE" = "clean" ]; then echo "  baseline: PASS"
else echo "  baseline: FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline has gone stale
# prints a wall of kills that mean nothing, which is how a broken expectation
# survives for commits at a time. The hard gate runs every campaign this far and
# no further, so that is caught in minutes instead of whenever someone next sits
# through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

echo "=== preemption mutants ==="

# The verdict's own branches. The service guard is the one no runtime row reaches.
run P1_no_service_guard   "$A" '    if in_svc != 0 { return 0 }         // the kernel is working on its behalf'
run P2_no_program_guard   "$A" '    if ksp == 0 { return 0 }            // no program is running'
run P3_no_budget_disable  "$A" '    if budget == 0 { return 0 }         // preemption disabled'
run P4_never_due          "$A" '    if now < deadline { return 0 }' '    return 0'
run P5_always_due         "$A" '    if now < deadline { return 0 }'
# The timer must actually act on the verdict.
run P6_timer_ignores      "$K" '    if prog_tick(sys_ticks()) != 0 {
        prog_kill_mark(PROG_EXIT_OVERRUN)
        svc_proc_exit(PROG_EXIT_OVERRUN)
    }'
# EOI BEFORE the unwind, or the PIC stays masked and nothing is preempted again.
run P7_eoi_after_kill     "$K" '    outb(0x20, 0x20)                 // EOI to the master PIC' '    // MUTANT: EOI moved below the kill'
# The per-launch reset. Without it, proc_exit leaves the count raised and the
# NEXT program is unpreemptible -- a hang that only appears after a normal exit.
# Only the count's reset is dropped. prog_deadline's reset below it needs no mutant of its
# own, because one would be equivalent: every way out of a program already zeroes the
# deadline (service 9 at svc_service_enter, the overrun kill in prog_tick, every other kill
# in prog_kill_mark, and any tick with no program running). A stale value therefore lives
# less than one tick, and it can only shorten the next budget by that tick, never kill.
run P8_no_launch_reset    "$A" '    svc_in_service = 0
' '    // MUTANT
'
# And the bracket itself: without it nothing is ever marked in-service.
run P9_no_service_bracket "$S" '    svc_service_enter()
    perf_sys_pre(frame)
    uint64 r = sys_dispatch_body(frame)
    perf_sys_post()
    svc_service_leave()
    return r' '    perf_sys_pre(frame)
    uint64 r = sys_dispatch_body(frame)
    perf_sys_post()
    return r'

echo "=== killed $KILLED, survived $SURV ==="
[ "$SURV" -eq 0 ]
