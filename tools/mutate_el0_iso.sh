#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for EL0 isolation (arch/arm64/mmu_arm64.kr, arch/arm64/a64_svc.kr).
#
# WHY THIS FILE EXISTS. tests/arm64_el0_isolation.kr went green on its second
# run and every row in it is an assertion about a permission check -- the exact
# shape that passes for the wrong reason. The tree already has one example:
# tests/arm64_svcprog.kr has asserted that programs run at EL0 since the SVC gate
# landed, and it runs with the MMU OFF, so it was asserting a privilege level
# over an address space with no permissions in it at all. Nothing noticed.
#
# CHEAP: every mutant is checked under QEMU against the witness. No mutant here
# costs a flash cycle, and none of them touch the handset.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
W=tests/arm64_el0_isolation.kr
KRC="$DIR/ci/.krc/kernrift/build/krc2"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
TMP="${TMPDIR:-/tmp}/mutel0.$$"
mkdir -p "$TMP"
cp arch/arm64/mmu_arm64.kr "$TMP/mmu.orig"
cp arch/arm64/a64_svc.kr   "$TMP/svc.orig"
trap 'cp "$TMP/mmu.orig" arch/arm64/mmu_arm64.kr; cp "$TMP/svc.orig" arch/arm64/a64_svc.kr; rm -rf "$TMP"' EXIT
KILLED=0; SURV=0

witness() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$W" -o "$TMP/w.img" >/dev/null 2>&1 || { echo "COMPILE-FAILED"; return; }
    : > "$TMP/w.log"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$TMP/w.log" -monitor none -kernel "$TMP/w.img" >/dev/null 2>&1 &
    for _ in $(seq 1 250); do
        grep -qa "EL0ISO DONE" "$TMP/w.log" 2>/dev/null && break
        sleep 0.2
    done
    pkill -f "kernel $TMP/w.img" >/dev/null 2>&1
    grep -qa "EL0ISO DONE" "$TMP/w.log" 2>/dev/null || { echo "witness never finished"; return; }
    # THE LAST ROW MUST HAVE RUN, and requiring it is not belt-and-braces --
    # it caught a mutant this harness had already scored as survived. Removing
    # the program-kill branch makes the witness halt inside the fault handler,
    # which prints EL0ISO DONE from the a64_fault_after_report hook and never
    # reaches the rows after it. No FAIL line is emitted, so "no failures" read
    # as "every check passed" over a witness that had stopped running. Absence
    # of failure is not success when the thing can stop early.
    grep -qa "PASS and-they-still-work" "$TMP/w.log" 2>/dev/null || { echo "stopped before the final row"; return; }
    local f
    f="$(grep -oa '^FAIL [a-z0-9()., -]*' "$TMP/w.log" | sed 's/^FAIL //' | tr '\n' ';')"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

EXPECTED_SURV=0
run_expect_survive() {
    local name="$1"; shift
    ALLOW_SURVIVE=1 run "$name" "$@"
    ALLOW_SURVIVE=0
}

run() {
    local name="$1" file="$2" old="$3" new="${4:-    // MUTANT}"
    cp "$TMP/mmu.orig" arch/arm64/mmu_arm64.kr
    cp "$TMP/svc.orig" arch/arm64/a64_svc.kr
    OLD="$old" NEW="$new" python3 - "$file" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import io,os,sys
p=sys.argv[1]; old=os.environ["OLD"]; new=os.environ["NEW"]
s=io.open(p,encoding='utf-8').read()
assert s.count(old)==1, "pattern not unique (%d)" % s.count(old)
io.open(p,'w',encoding='utf-8').write(s.replace(old,new,1))
PY
    local out; out="$(witness)"
    if [ "$out" = "clean" ]; then
        if [ "${ALLOW_SURVIVE:-0}" = "1" ]; then
            echo "  $name: survived, as documented above (not a failure)"
            EXPECTED_SURV=$((EXPECTED_SURV+1))
        else
            echo "  $name: SURVIVED -- every row still passes"
            SURV=$((SURV+1))
        fi
    else
        echo "  $name: killed ($out)"
        KILLED=$((KILLED+1))
    fi
}

M=arch/arm64/mmu_arm64.kr
S=arch/arm64/a64_svc.kr
echo "=== baseline (must be clean, or every kill below is meaningless) ==="
cp "$TMP/mmu.orig" arch/arm64/mmu_arm64.kr
cp "$TMP/svc.orig" arch/arm64/a64_svc.kr
BASE="$(witness)"
if [ "$BASE" = "clean" ]; then echo "  baseline: PASS"
else echo "  baseline: FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline has gone stale
# prints a wall of kills that mean nothing, which is how a broken expectation
# survives for commits at a time. The hard gate runs every campaign this far and
# no further, so that is caught in minutes instead of whenever someone next sits
# through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

echo "=== EL0 isolation mutants ==="

# THE WINDOW IS WHAT LETS A PROGRAM RUN AT ALL. Without the AP bit the writer
# cannot reach its own memory, so this mutant proves the grant is load-bearing
# and not something the rows pass over.
run M1_no_ap_bit_granted   "$M" '        store64(a, load64(a) | MMU_AP_EL0)' '        store64(a, load64(a))'
# The other direction: grant everything. The reader then reaches the kernel and
# runs to its own exit, which is the failure this whole change exists to prevent.
run M2_grant_whole_l2      "$M" '    uint64 count = len / 0x200000' '    uint64 count = 512'
run M3_no_device_guard     "$M" '        if ((e >> 2) & 7) != 1 { return 0 }'
run M4_no_kernel_text_guard "$M" '    if here >= base {
        if here - base < len { return 0 }
    }'
run M5_no_alignment_guard  "$M" '    if (base & 0x1FFFFF) != 0 { return 0 }'
# EXPECTED TO SURVIVE, AND KEPT ANYWAY. Removing the range check does not change
# any answer this witness can see: a length running off the end of the L2 makes
# the validation pass read whatever follows the table, and that is not a valid
# Normal block descriptor, so the refusal happens one check later. What the range
# check actually prevents is the OUT-OF-BOUNDS READ ITSELF -- and on a layout
# where the memory after the table happened to look like valid descriptors, the
# out-of-bounds WRITE that would follow. No functional assertion on this table
# can distinguish "refused for the right reason" from "refused for the next
# reason", so it is recorded here rather than deleted or quietly tolerated.
run_expect_survive M6_no_range_guard "$M" '    if len > 0x80000000 - base { return 0 }'
# THE CONTAINMENT HALF. Without this branch a program that faults halts the
# machine -- the MMU stopped the access and the kernel died of it anyway.
run M7_no_program_kill     "$S" '        if svc_kernel_rsp != 0 {
            if a64_svc_forward == 0 { a64_fault_killed() }
            // Does not return. The launcher'"'"'s caller sees the exit code, and
            // FAULT_EXIT_BASE is what distinguishes "died of EC 0x24" from a
            // program that chose to return 0x24.
            return svc_proc_exit(FAULT_EXIT_BASE + ec)
        }'
# The exception-class check: without it a data abort is read as a syscall number
# and the program is resumed at the faulting instruction, forever.
run M8_no_ec_check         "$S" '    if ec != 0x15 {' '    if ec == 0xFFFF {'

# --- W^X inside the program ---------------------------------------------------
# The window separates a program from the kernel; these separate a program's code
# from its data. Both directions are mutated, because a kernel that marked
# everything RWX would pass any test that only checked one.
run N1_never_read_only  "$M" '        if w != 0 { e = e & ~MMU_AP_RO } else { e = e | MMU_AP_RO }' '        e = e & ~MMU_AP_RO'
run N2_never_no_execute "$M" '        if x != 0 { e = e & ~MMU_UXN }  else { e = e | MMU_UXN }' '        e = e & ~MMU_UXN'
# PXN is what stops the KERNEL fetching from a program page -- the SMEP analogue.
run N3_no_pxn           "$M" '        e = e | MMU_PXN'
# The split must carry the block's attributes down. Dropping the lower bits takes
# AP[1], the access flag and the memory type with them.
run N4_split_drops_attrs "$M" '    uint64 lower = e & 0xFFC' '    uint64 lower = 0'
# And the L2 entry must actually become a table, or protect writes into whatever
# the block descriptor happens to point at.
run N5_no_table_descriptor "$M" '    store64(l2 + idx * 8, l3 | MMU_TABLE_DESC)'
# Idempotence: a second protect on an already-split block must not re-split it.
run N6_split_not_idempotent "$M" '    if (e & 3) == 3 { return 1 }        // already a table: nothing to do'

echo "=== killed $KILLED, survived $SURV, survived-by-design $EXPECTED_SURV ==="
[ "$SURV" -eq 0 ]
