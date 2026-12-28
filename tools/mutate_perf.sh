#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the perf instruments (arch/x86_64/perf_x86.kr, the hooks in core/arena.kr,
# core/heap_core.kr, core/syscall.kr and kernel.kr, and tools/allocreplay.kr), judged by
# tools/check_perf.sh (rows P1-P10; test.sh section perf).
#
# THE MUTATION PHASE RUNS ONLY IN A SCRATCH COPY (git archive HEAD | tar -x): restore() is
# `cp orig $F` and would eat uncommitted edits in a live worktree, so it refuses while $DIR/.git
# exists. MUTATE_BASELINE_ONLY=1 stops after the baseline, before that refusal.
#
# A kill is a check_perf row that went red; a mutant that does not compile is NOT a kill. Every
# mutant names the row expected to kill it, and the kill is counted only if THAT row is the one
# that failed -- a mutant killed by an unrelated row would prove nothing about the row it targets.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
echo "=== baseline ==="
OUT="$(bash tools/check_perf.sh 2>&1)" || { echo "  baseline: FAIL"; printf '%s\n' "$OUT"; exit 1; }
echo "  baseline: PASS ($(printf '%s\n' "$OUT" | tail -1))"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0
if [ -e "$DIR/.git" ]; then
    echo "mutate_perf: $DIR/.git exists -- the mutation phase runs only in a git-archive scratch copy"
    exit 2
fi
FILES="arch/x86_64/perf_x86.kr core/arena.kr core/heap_core.kr core/syscall.kr kernel.kr tools/allocreplay.kr"
ORIG="$(mktemp -d)"
for f in $FILES; do mkdir -p "$ORIG/$(dirname "$f")"; cp "$DIR/$f" "$ORIG/$f"; done
restore() { local rf; for rf in $FILES; do cp "$ORIG/$rf" "$DIR/$rf"; done; }
trap 'restore; rm -rf "$ORIG"' EXIT
KILLED=0; SURV=0; N=0
# mutate "<row> <name>" <file> 'old' 'new'
mutate() {
    local name="$1" f="$2" old="$3" new="$4" out row="${1%% *}"
    N=$((N+1))
    restore
    OLD="$old" NEW="$new" python3 - "$DIR/$f" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    out="$(bash tools/check_perf.sh 2>&1)"
    if printf '%s\n' "$out" | grep -q 'does not compile'; then
        echo "  $name: DID NOT COMPILE (not a kill)"; SURV=$((SURV+1)); return
    fi
    if printf '%s\n' "$out" | grep -q "^$row: FAIL"; then
        echo "  $name: killed by $row ($(printf '%s\n' "$out" | grep -c ': FAIL') row(s) red)"; KILLED=$((KILLED+1))
    else
        echo "  $name: SURVIVED ($row stayed green; red: $(printf '%s\n' "$out" | grep ': FAIL' | cut -d: -f1 | tr '\n' ' '))"
        SURV=$((SURV+1))
    fi
}
mutate "P1 the pre-hook stops counting" arch/x86_64/perf_x86.kr \
'    perf_sc_n[slot] = perf_sc_n[slot] + 1
    perf_sys_t0 = rdtsc()' '    perf_sys_t0 = rdtsc()'
mutate "P2 every number lands in slot 0" arch/x86_64/perf_x86.kr \
'    if slot >= PERF_SLOTS { slot = 0 }
    return slot' '    slot = 0
    return slot'
mutate "P2b a call's cycles go to the slot of the call before (the slot is never taken)" arch/x86_64/perf_x86.kr \
'    perf_sys_cur = slot
' ''
mutate "P2b the handler's cycles are never added" arch/x86_64/perf_x86.kr \
'+ (t1 - perf_sys_t0)' '+ 0'
mutate "P2b every call's cycles are charged to slot 0" arch/x86_64/perf_x86.kr \
'    perf_sc_cyc[perf_sys_cur] = perf_sc_cyc[perf_sys_cur] + (t1 - perf_sys_t0)' \
'    perf_sc_cyc[0] = perf_sc_cyc[0] + (t1 - perf_sys_t0)'
mutate "P3 the replay's target digest is the heap at dump time, not at perf off" arch/x86_64/perf_x86.kr \
'            perf_trc_digest_set = 1
' ''
mutate "P3 frees go untraced" core/arena.kr \
'    arena_trace_put(2, p - arena_heap_lo(), 0)
' ''
mutate "P3 the snapshot records each block 16 bytes long" core/arena.kr \
'        arena_trace_put(8, sz, load64(b + 8))' '        arena_trace_put(8, sz + 16, load64(b + 8))'
mutate "P5 an allocation is traced with the rounded size" core/arena.kr \
'    arena_trace_put(1, n, off)' '    arena_trace_put(1, (n + 15) & 0xFFFFFFFFFFFFFFF0, off)'
mutate "P4 the replay stops checking offsets" tools/allocreplay.kr \
'            if off != rec_b(k) { diverged(k, ' '            if 0 != 0 { diverged(k, '
mutate "P4 the replay stops checking the final digest" tools/allocreplay.kr \
'    if dg != want_dg { diverged(rp_trn, "the final heap digest", want_dg, dg) }
' ''
mutate "P5 poisoned bytes counted as one header" core/heap_core.kr \
'        if p != 0 { heap_perf_poison_bytes = heap_perf_poison_bytes + load64(p - 16) }' \
'        if p != 0 { heap_perf_poison_bytes = heap_perf_poison_bytes + 16 }'
mutate "P5 the poison is never timed" core/heap_core.kr \
'        heap_perf_poison_cyc = heap_perf_poison_cyc + (heap_perf_now() - t1)
' ''
mutate "P6 every sampler interrupt is also a tick" arch/x86_64/perf_x86.kr \
'    if perf_sub >= perf_div { perf_sub = 0  return 1 }' '    if perf_sub >= 1 { perf_sub = 0  return 1 }'
mutate "P6 the sampler records nothing" arch/x86_64/perf_x86.kr \
'                perf_smp_n = perf_smp_n + 1
' ''
mutate "P7 the sample is the frame's rax, not its rip" arch/x86_64/perf_x86.kr \
'                store64(perf_smp_buf + perf_smp_n * 8, load64(frame + 120))' \
'                store64(perf_smp_buf + perf_smp_n * 8, load64(frame + 112))'
mutate "P7 the image base is not captured" arch/x86_64/perf_x86.kr \
'    perf_img_base = arx_last_prot_base()
' ''
mutate "P8 syscalls are counted with perf off" arch/x86_64/perf_x86.kr \
'    if perf_sys_on == 0 { return }
    uint64 slot = perf_sys_slot(frame)' '    uint64 slot = perf_sys_slot(frame)'
mutate "P8b perf off leaves the PIT at the sampling rate" arch/x86_64/perf_x86.kr \
'    perf_sub = 0
    pit_init()
' '    perf_sub = 0
'
mutate "P8b perf off leaves the arena's clock hook set" arch/x86_64/perf_x86.kr \
'        perf_sys_on = 0
        arena_perf_clk = 0' '        perf_sys_on = 0'
mutate "P9 a rate the tick cannot divide is taken" arch/x86_64/perf_x86.kr \
'    if (hz % 100) != 0 { return E_PERF_HZ }
' ''
mutate "P10 the int 0x80 loop runs nops" arch/x86_64/perf_x86.kr \
'    perf_tb_int80 = perf_tb_median(code, 0xCD, 0x80)' '    perf_tb_int80 = perf_tb_median(code, 0x90, 0x90)'
mutate "P10 the SYSCALL bench goes through int 0x80" arch/x86_64/perf_x86.kr \
'perf_tb_sysc = perf_tb_median(code, 0x0F, 0x05)' 'perf_tb_sysc = perf_tb_median(code, 0xCD, 0x80)'
restore
echo "=== $KILLED killed, $SURV survived (of $N) ==="
[ "$SURV" = 0 ] && [ "$KILLED" = "$N" ]
