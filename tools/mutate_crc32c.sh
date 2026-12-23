#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for crypto/crc32c.kr, crypto/crc32c_x86.kr and crypto/crc32c_nohw.kr, judged by
# tools/check_crc32c.sh (the KAT row and the hardware/table agreement row; A1-A2 by its --arm64 row,
# the arm64 build under qemu-aarch64).
#
# THE MUTATION PHASE RUNS ONLY IN A SCRATCH COPY (git archive HEAD | tar -x): restore() is
# `cp orig $F` and would eat uncommitted edits in a live worktree, so it refuses while $DIR/.git
# exists. MUTATE_BASELINE_ONLY=1 (hardtest.sh section 4, run from the checkout itself) stops after
# the baseline, before that refusal and before anything is snapshotted: it reads the tree and
# writes nothing in it.
#
# A kill is a row that went red; a mutant that does not compile is NOT a kill.
# M6 (the guard flag never set) is EQUIVALENT: the table is rebuilt on every call, with the
# same values, so every answer is unchanged. It must PASS, and is not counted as a kill.
# M7 (the 32-bit mask dropped from crc32c) is EQUIVALENT BY CONSTRUCTION, found by running it:
# crc32c_update masks its input and every table entry is 32-bit, so its result is already
# < 2^32, and crc32c seeds it with the constant 0xFFFFFFFF, so no input can ever carry high
# bits to the final xor. The mask is defence in depth for the documented "masked to 32 bits"
# contract; no observable behaviour can kill it. Reported to the controller.
# H1-H4 (Task 2H) mutate the hardware path. H1 tests bit 19 (SSE4.1, which this host ALSO has,
# so crc32c_hw_available() stays 1): it is killed by the bit test on exact values, not by the
# availability line. The fifth Task 2H mutant (the encoder's REX.W dropped) is in KernRift and
# is killed by KernRift's own rows (x86_crc32_encoding_llvm); it is not run here.
# C1/C2 mutate the CPUID probe itself (leaf 1 -> 7; EBX returned in place of ECX): killed by
# the raw-ECX bits the agreement row compares with /proc/cpuinfo.
# MUTATE_QEMU=1 adds the crcbench stage (Q1): kernel.kr with the timed crc32c() deleted from
# cmd_crcbench, booted with the test.sh crcbench row's own QEMU command (-cpu max, a blank
# 16 MiB virtio disk, `fs format`). Killed = E521 printed and no CRCBENCH line. Its baseline (the
# unmutated kernel) must print a CRCBENCH line and no E521, or the stage is vacuous.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
echo "=== baseline ==="
OUT="$(bash tools/check_crc32c.sh)" || { echo "  baseline: FAIL"; echo "$OUT"; exit 1; }
echo "  baseline: PASS"
# BASELINE-ONLY MODE, for hardtest.sh: before the scratch refusal, and before any snapshot.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0
if [ -e "$DIR/.git" ]; then
    echo "mutate_crc32c: $DIR/.git exists -- the mutation phase runs only in a git-archive scratch copy"
    exit 2
fi
F0="$DIR/crypto/crc32c.kr"
FX="$DIR/crypto/crc32c_x86.kr"
FN="$DIR/crypto/crc32c_nohw.kr"
F="$F0"
ORIG="$(mktemp -d)"; cp "$F0" "$ORIG/kr"; cp "$FX" "$ORIG/x86"; cp "$FN" "$ORIG/nohw"
FK="$DIR/kernel.kr"
cp "$FK" "$ORIG/kernel"
restore() { cp "$ORIG/kr" "$F0"; cp "$ORIG/x86" "$FX"; cp "$ORIG/nohw" "$FN"; cp "$ORIG/kernel" "$FK"; }
JUDGE=""        # "--arm64" for the A mutants: check_crc32c.sh builds the arm64 entry and runs it under qemu-aarch64
trap 'restore; rm -rf "$ORIG"' EXIT
KILLED=0; SURV=0; EQUIV=0
# mutate "name" 'old' 'new' [equiv]
mutate() {
    local name="$1" old="$2" new="$3" equiv="${4:-}" out
    if [ -n "$JUDGE" ] && [ "${A64_OK:-0}" != 1 ]; then echo "  $name: SKIPPED (no static qemu-aarch64; not counted)"; return; fi
    restore
    OLD="$old" NEW="$new" python3 - "$F" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    out="$(bash tools/check_crc32c.sh $JUDGE)"
    if printf '%s\n' "$out" | grep -q 'does not compile'; then
        echo "  $name: DID NOT COMPILE (not a kill)"; SURV=$((SURV+1)); return
    fi
    if printf '%s\n' "$out" | grep -q '^  FAIL: '; then
        if [ -n "$equiv" ]; then echo "  $name: FAILED but is documented equivalent"; SURV=$((SURV+1))
        else echo "  $name: killed"; KILLED=$((KILLED+1)); fi
    else
        if [ -n "$equiv" ]; then echo "  $name: passes, EQUIVALENT (not counted as a kill)"; EQUIV=$((EQUIV+1))
        else echo "  $name: SURVIVED"; SURV=$((SURV+1)); fi
    fi
}
mutate "M1 poly is IEEE's 0xEDB88320" 'const u64 CRC32C_POLY = 0x82F63B78' 'const u64 CRC32C_POLY = 0xEDB88320'
mutate "M2 no final xor" 'return (crc32c_update(0xFFFFFFFF, buf, len) ^ 0xFFFFFFFF) & 0xFFFFFFFF' 'return crc32c_update(0xFFFFFFFF, buf, len) & 0xFFFFFFFF'
mutate "M3 init 0" 'return (crc32c_update(0xFFFFFFFF, buf, len)' 'return (crc32c_update(0, buf, len)'
mutate "M4 table index from crc >> 24" 'uint64 idx = (c ^ load8(buf + i)) & 0xFF' 'uint64 idx = ((c >> 24) ^ load8(buf + i)) & 0xFF'
mutate "M5 loop stops at len - 1" '    while i < len {
        uint64 idx' '    while i + 1 < len {
        uint64 idx'
mutate "M6 guard flag never set (EQUIVALENT)" '    atomic_store(crc32c_ready, 1)
}' '    atomic_store(crc32c_ready, 0)
}' equiv
mutate "M7 32-bit mask dropped from crc32c (EQUIVALENT)" 'return (crc32c_update(0xFFFFFFFF, buf, len) ^ 0xFFFFFFFF) & 0xFFFFFFFF' 'return (crc32c_update(0xFFFFFFFF, buf, len) ^ 0xFFFFFFFF)' equiv
F="$FX"
mutate "H1 CPUID bit 20 -> 19 (SSE4.1)" 'return (ecx >> 20) & 1' 'return (ecx >> 19) & 1'
mutate "H2 the 8-byte loop's byte tail dropped" '    while i < len {
        uint64 b = load8(buf + i)
        asm { "crc32 rax, cl" } in(c -> rax, b -> rcx) out(rax -> c)
        i = i + 1
    }
' ''
mutate "H3 hardware path seeded with the inversion the table path does not apply" '    uint64 c = crc & 0xFFFFFFFF
    uint64 i = 0
    while i + 8 <= len {' '    uint64 c = (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF
    uint64 i = 0
    while i + 8 <= len {'
mutate "C1 CPUID leaf 1 -> 7" '    uint64 leaf = 1
' '    uint64 leaf = 7
'
mutate "C2 the probe returns EBX, not ECX" '    return c & 0xFFFFFFFF' '    return _b & 0xFFFFFFFF'
F="$F0"
mutate "H4 forced fallback: the hardware is never chosen" 'if crc32c_hw_probe() != 0 { h = 2 }' 'if crc32c_hw_probe() != 0 { h = 1 }'
WANT=11
# A1-A2: THE ARM64 BUILD (tools/crc32c_check_a64.kr over crypto/crc32c_nohw.kr), judged by
# `check_crc32c.sh --arm64` under the static qemu-aarch64. A1 proves its row checks the TABLE as
# arm64 code against the reference (M4's defect, on arm64); A2 proves it checks the probe line (the
# table still answers through crc32c_hw_update, so only line 51 can see it). Without a static
# qemu-aarch64 the judge would FAIL every mutant, which is not a kill: mutate() then reports the
# mutant SKIPPED, uncounted, and WANT stays 11.
. "$DIR/tools/qemu-user.sh"
A64_OK=0
if qemu_aarch64_user; then A64_OK=1; WANT=13; else echo "  A1-A2 will be SKIPPED: no static qemu-aarch64 ($QEMU_AARCH64_WHY)"; fi
JUDGE="--arm64"
F="$F0"
mutate "A1 arm64: table index from crc >> 24" 'uint64 idx = (c ^ load8(buf + i)) & 0xFF' 'uint64 idx = ((c >> 24) ^ load8(buf + i)) & 0xFF'
F="$FN"
mutate "A2 arm64: crc32c_nohw.kr's probe says 1" '    return 0
}' '    return 1
}'
F="$F0"
JUDGE=""
if [ -n "${MUTATE_QEMU:-}" ]; then
    WANT=12
    KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
    # crcbench_boot <tag>: build kernel.kr, boot it on a blank disk, print the serial output
    crcbench_boot() {
        "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000 \
            "$FK" -o "$ORIG/$1.img" >"$ORIG/$1.cc" 2>&1 || { echo "BUILD FAILED"; return; }
        head -c 16777216 /dev/zero >"$ORIG/$1.disk"
        printf '\nfs format\nYES\ncrcbench\npoweroff\n' | timeout 120 qemu-system-x86_64 -cpu max -m 512 -nic none -no-reboot \
            -display none -serial stdio -kernel "$ORIG/$1.img" -drive if=virtio,format=raw,file="$ORIG/$1.disk" 2>/dev/null \
            | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g'
        rm -f "$ORIG/$1.disk" "$ORIG/$1.img"
    }
    restore
    QB="$(crcbench_boot base)"
    if printf '%s\n' "$QB" | grep -aq '^CRCBENCH crc_ns=' && ! printf '%s\n' "$QB" | grep -aq '(E521)'; then
        echo "  Q baseline: PASS ($(printf '%s\n' "$QB" | grep -a '^CRCBENCH' | head -1))"
    else
        echo "  Q baseline: FAIL (no CRCBENCH line, or E521, from the unmutated kernel)"; SURV=$((SURV+1))
    fi
    OLD='        crcb_sink = crc32c(crcb_buf, 4096)
        uint64 b = rdtsc()
        crcb_crc[i] = (b - a) * 1000000000 / hz' NEW='        uint64 b = rdtsc()
        crcb_crc[i] = (b - a) * 1000000000 / hz' python3 - "$FK" <<'PY' || { echo "  Q1: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    QM="$(crcbench_boot q1)"
    if printf '%s\n' "$QM" | grep -q '^BUILD FAILED$'; then
        echo "  Q1 crcbench empty timing loop: DID NOT COMPILE (not a kill)"; SURV=$((SURV+1))
    elif printf '%s\n' "$QM" | grep -aqE '^crcbench: .*\(E521\)$' && ! printf '%s\n' "$QM" | grep -aq '^CRCBENCH '; then
        echo "  Q1 crcbench empty timing loop: killed ($(printf '%s\n' "$QM" | grep -a '(E521)' | head -1))"; KILLED=$((KILLED+1))
    else
        echo "  Q1 crcbench empty timing loop: SURVIVED"; SURV=$((SURV+1))
    fi
    restore
fi
echo "=== $KILLED killed, $SURV survived, $EQUIV equivalent ==="
[ "$SURV" = 0 ] && [ "$KILLED" = "$WANT" ] && [ "$EQUIV" = 2 ]
