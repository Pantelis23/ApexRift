#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# The ARX arm64 runtime witness. See tests/fixtures/arm64_witness.kr for what it proves and
# docs/ARX_FORMAT.md ("arm64 and ADRP") for why the invariant needs proving at
# run time rather than by inspection.
#
# Separate from test.sh because it needs qemu-system-aarch64, which test.sh's
# machine is not required to have. SKIPS loudly rather than passing silently.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
# KRC_LOCAL=1 opts IN to the sibling KernRift working tree. Deliberate, and a
# NAMED act rather than a consequence of a directory existing next door: the
# pinned cache is what CI measures and what makes one gate result comparable to
# another, so preferring a working tree has to be something someone chose.
# An explicit KRC=... still wins over both.
if [ -n "${KRC_LOCAL:-}" ] && [ -z "${KRC:-}" ]; then
    KRC="$DIR/../KernRift/build/krc2"
    [ -x "$KRC" ] || { echo "KRC_LOCAL=1 but $KRC is not built -- run 'make build' in KernRift" >&2; exit 1; }
fi
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc
# Every run says what compiled it. See ci/krc-provenance.sh for why a gate that
# can use more than one compiler has to.
"$DIR/ci/krc-provenance.sh" "$KRC" || true

BIN="$DIR/arm64_witness.img"
LOG="$DIR/arm64_witness.log"

if ! command -v qemu-system-aarch64 >/dev/null 2>&1; then
    echo "=== ARX arm64 witness: SKIPPED (no qemu-system-aarch64) ==="
    echo "    The compile below is then the only coverage; it does NOT witness ADRP."
fi

echo "=== compile (krc --arch=arm64 --emit=image --image-header) ==="
"$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
    --stack-top=0x41000000 --load-addr=0x40080000 \
    "$DIR/tests/fixtures/arm64_witness.kr" -o "$BIN" || exit 1

# arch/arm64/a64_sysreg.kr's witness, compiled here rather than down with the
# rest of its block. A machine without qemu-system-aarch64 exits at the guard
# right below and never reaches that block at all -- so a compile placed there
# would go completely uncovered on such a machine, exactly the regression
# class the comment at test.sh's arm64 delegation site exists to prevent.
RECWBIN="$DIR/arm64_rec_witness.img"
RECWLOG="$DIR/arm64_rec_witness.log"
VECBIN="$DIR/arm64_vec_witness.img"
VECLOG="$DIR/arm64_vec_witness.log"
echo "=== compile (arch/arm64/a64_vectors.kr witness) ==="
"$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
    --stack-top=0x41000000 --load-addr=0x40080000 \
    "$DIR/tests/fixtures/a64_vec_witness.kr" -o "$VECBIN" || exit 1
echo "=== compile (arch/arm64/a64_sysreg.kr witness) ==="
"$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
    --stack-top=0x41000000 --load-addr=0x40080000 \
    "$DIR/tests/fixtures/arm64_rec_witness.kr" -o "$RECWBIN" || exit 1

# Runs on EVERY machine, qemu or not: this is the static half of the x0/x1
# bet a64_sysreg.kr documents in its header, and a qemu-less runner would
# otherwise get zero coverage of it at all (see F4 in the final review).
# A separate variable, not `fail` -- that one is (re)initialised to 0 further
# down and would silently swallow this result on a machine that DOES have
# qemu.
abi_fail=0
python3 "$DIR/tools/check_mmu_abi.py" "$RECWBIN" || abi_fail=1
# CHECK_MMU_ABI TELLS the raw word from compiled code (its SIGNATURE rule, perf-mem Task 2 and its review
# M1): synthetic images, words verified with llvm-mc, and each SUMMARY count pinned.
#   clob_before  prologue, an x0 write, `mrs x1, cntvct_el0`, `str x1, [x0]`     FAIL, checked 1 skipped 0
#   clob_daif    prologue, an x0 write, mrs x1, `msr daifset, #2`, str           FAIL, checked 1 skipped 0
#   rng          prologue, mrs x1, `mrs x2, nzcv`, str (rng_hw_a64's shape)       PASS, checked 1 skipped 0
#   compiled     `add x0, x26, #8; mov x1, #0; str x1, [x0]` (arena_reclaim)      PASS, checked 0 skipped 1
#   mixed        a clean raw site, then the compiled sequence                     PASS, checked 1 skipped 1
#   parambet     prologue, nop, str: no mrs right before -- skipped like compiled code, which is why the
#                source rule below exists (every raw `str x1, [x0]` must follow an mrs x1)
# Review N3: x0 written by forms the old writer list did not name -- each FAIL, checked 1 skipped 0:
#   mrs0_before  prologue, `mrs x0, cntvct_el0`, mrs x1, str (passed as "none write x0" before N3)
#   mrs0_between prologue, mrs x1, `mrs x0, cntvct_el0`, str (was skipped as a NOTE before N3)
#   csel_before  prologue, `csel x0, x1, x2, eq`, mrs x1, str
#   ldur_before  prologue, `ldur x0, [x1, #-8]`, mrs x1, str
#   ldrb_before  prologue, `ldrb w0, [x1]`, mrs x1, str
#   call_before  prologue, `bl` (a call returns in x0), mrs x1, str
#   wback_before prologue, `ldr x1, [x0], #8` (post-index writeback moves x0), mrs x1, str
MMU_T="$(mktemp -d)"
P='\xff\x43\x00\xd1'; MRS1='\x41\xe0\x3b\xd5'; MOV0='\x00\x00\x80\xd2'; STR='\x01\x00\x00\xf9'
DAIF='\xdf\x42\x03\xd5'; MRS2='\x02\x42\x3b\xd5'; NOP='\x1f\x20\x03\xd5'; CMP='\x40\x23\x00\x91\x01\x00\x80\xd2'
printf "$P$MOV0$MRS1$STR" > "$MMU_T/clob_before.bin"
printf "$P$MOV0$MRS1$DAIF$STR" > "$MMU_T/clob_daif.bin"
printf "$P$MRS1$MRS2$STR" > "$MMU_T/rng.bin"
printf "$NOP$CMP$STR" > "$MMU_T/compiled.bin"
printf "$P$MRS1$STR$NOP$CMP$STR" > "$MMU_T/mixed.bin"
printf "$P$NOP$STR" > "$MMU_T/parambet.bin"
MRS0='\x40\xe0\x3b\xd5'
printf "$P$MRS0$MRS1$STR" > "$MMU_T/mrs0_before.bin"
printf "$P$MRS1$MRS0$STR" > "$MMU_T/mrs0_between.bin"
printf "$P\x20\x00\x82\x9a$MRS1$STR" > "$MMU_T/csel_before.bin"
printf "$P\x20\x80\x5f\xf8$MRS1$STR" > "$MMU_T/ldur_before.bin"
printf "$P\x20\x00\x40\x39$MRS1$STR" > "$MMU_T/ldrb_before.bin"
printf "$P\xfe\xff\xff\x97$MRS1$STR" > "$MMU_T/call_before.bin"
printf "$P\x01\x84\x40\xf8$MRS1$STR" > "$MMU_T/wback_before.bin"
MMU_BAD=""
mmu_case() {  # <image> <want rc 0|1> <checked> <skipped>
    python3 "$DIR/tools/check_mmu_abi.py" "$MMU_T/$1.bin" > "$MMU_T/$1.out" 2>&1; local rc=$?
    [ "$rc" -ne 0 ] && rc=1
    grep -qxF "  SUMMARY: str x1, [x0] checked $3 skipped $4" "$MMU_T/$1.out" && [ "$rc" = "$2" ] \
        || MMU_BAD="$MMU_BAD $1(rc $rc, $(grep -o 'SUMMARY.*' "$MMU_T/$1.out"))"
}
mmu_case clob_before 1 1 0
mmu_case clob_daif 1 1 0
mmu_case rng 0 1 0
mmu_case compiled 0 0 1
mmu_case mixed 0 1 1
mmu_case parambet 0 0 1
for c in mrs0_before mrs0_between csel_before ldur_before ldrb_before call_before wback_before; do mmu_case $c 1 1 0; done
if [ -z "$MMU_BAD" ]; then
    echo "  PASS: check_mmu_abi tells the raw word from compiled code and sees every x0 writer: 13 synthetic images, each SUMMARY count pinned"
else
    echo "  FAIL: check_mmu_abi tells the raw word from compiled code:$MMU_BAD"; abi_fail=1
fi
rm -rf "$MMU_T"
# AND EVERY RAW `str x1, [x0]` IN THE SOURCE HAS THAT SHAPE (review M1 (b)): in its asm block the statements
# right before it are system-register reads into other registers or `msr daifset`, ending at `mrs x1, ...`.
# With this, a NOTE from the checker can only ever be compiled code: a raw site that stored a parameter
# instead of an mrs result would be refused here, not skipped there.
MMU_SRC="$(python3 - "$DIR" <<'PYEOF'
import os, re, sys
root, bad, n = sys.argv[1], [], 0
for d in ('arch', 'boards', 'core'):
    for dp, _, fs in os.walk(os.path.join(root, d)):
        for f in fs:
            if not f.endswith('.kr'): continue
            path = os.path.join(dp, f)
            src = open(path).read()
            for m in re.finditer(r'asm\s*\{(.*?)\}', src, re.S):
                stmts = re.findall(r'"([^"]*)"', re.sub(r'//[^\n]*', '', m.group(1)))
                for i, st in enumerate(stmts):
                    if st.strip() != 'str x1, [x0]': continue
                    n += 1
                    k, ok = i - 1, False
                    while k >= 0:
                        t = stmts[k].strip().lower()
                        if re.match(r'mrs x1,', t): ok = True; break
                        if re.match(r'mrs x([2-9]|[12][0-9]|30),', t) or t.startswith('msr daifset'): k -= 1; continue
                        break
                    if not ok: bad.append(os.path.relpath(path, root))
print('%d %s' % (n, ' '.join(bad) or 'none'))
PYEOF
)"
MMU_SN="${MMU_SRC%% *}"; MMU_SB="${MMU_SRC#* }"
if [ "${MMU_SN:-0}" -ge 20 ] && [ "$MMU_SB" = none ]; then
    echo "  PASS: every raw str x1, [x0] in the source ($MMU_SN) follows an mrs x1 in its asm block"
else
    echo "  FAIL: raw str x1, [x0] sites not after an mrs x1: $MMU_SB (of $MMU_SN)"; abi_fail=1
fi

# It reads the scripts and runs none of them. See tools/handset_guard.sh.
echo "=== no script reaches the phone without asking ==="
python3 "$DIR/tools/check_handset_guard.py" || { echo "  FAIL: tools/check_handset_guard.py"; abi_fail=1; }

# --- the board sources compile at all -----------------------------------------
#
# NOTHING IN EITHER GATE BUILT THESE, and that was found the hard way rather
# than by reading: boards/begonia/*.kr is compiled only by
# tools/build-begonia-boot.sh, which needs a machine-local phone-os-project
# checkout for the stock boot image and the touch firmware. So on any machine
# without that tree -- CI included -- begonia.kr could be broken by an edit to
# anything it imports and both gates would stay green. core/record.kr, which it
# now imports, is edited from the x86 side regularly.
#
# The PACKAGING needs phone-os-project. The COMPILE does not, which is the whole
# reason this is cheap: krc2 builds every one of these standalone, and a compile
# error is exactly the failure class that would otherwise cost a flash cycle to
# discover on hardware with no console.
#
# Not a run: these are board programs for one handset and there is no emulator
# for it. Type-checking is the coverage available, and it is not nothing --
# "undefined function" after an interface change is the regression that has
# actually happened here before, on the arm64 witness, for a whole project.
echo "=== compile (boards/begonia -- every board program) ==="
board_fail=0
for b in "$DIR"/boards/begonia/*.kr; do
    grep -q '^fn main' "$b" || continue          # the modules are built via their entries
    if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x41000000 --load-addr=0x40080000 \
        "$b" -o "$DIR/board_compile.img" >/dev/null 2>&1; then
        echo "  PASS: $(basename "$b") compiles"
    else
        echo "  FAIL: $(basename "$b") does not compile:"
        "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
            --stack-top=0x41000000 --load-addr=0x40080000 \
            "$b" -o "$DIR/board_compile.img" 2>&1 | sed 's/^/    /' | head -20
        board_fail=1
    fi
done
# The x0 bet again, on the image that actually gets flashed. The packager runs
# this too, but only where phone-os-project exists; a bad prologue here is a
# phone that shows a bootloader splash forever.
#
# ITS NON-VACUITY IS INHERITED, NOT SEPARATELY DEMONSTRATED, and that is worth
# stating rather than implying. check_mmu_abi.py itself was proven to redden by
# putting a real x0 write ahead of rec_persist's raw word (it reported
# "FAIL: dc cvac, x0"). This line runs that same checker over a different image.
# An attempt to redden THIS one by adding a statement to mmu_msr_mair did not
# work -- krc allocated the temporary somewhere other than x0, so the check
# correctly stayed green at "11 instructions from prologue, none write x0". That
# is the checker being right, not the row being asleep; but it does mean the
# begonia image has no mutation of its own behind it yet.
if [ $board_fail -eq 0 ]; then
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x41000000 --load-addr=0x40080000 \
        "$DIR/boards/begonia/begonia.kr" -o "$DIR/board_compile.img" >/dev/null 2>&1
    # AND ITS COUNTS ARE PINNED (review N3 (b)): 40 raw `str x1, [x0]` sites checked, 1 compiled
    # occurrence skipped (arena_reclaim's store64). A raw site turned into a NOTE, or a new compiled
    # match, changes the pair and goes red here; a deliberate change re-pins it with the reason.
    BEG_MMU="$(python3 "$DIR/tools/check_mmu_abi.py" "$DIR/board_compile.img" 2>&1)" \
        && echo "  PASS: begonia.kr's raw asm words still get x0 unclobbered" \
        || { echo "  FAIL: check_mmu_abi on begonia.kr"; board_fail=1; }
    if printf '%s\n' "$BEG_MMU" | grep -qxF "  SUMMARY: str x1, [x0] checked 40 skipped 1"; then
        echo "  PASS: check_mmu_abi on begonia checked 40 raw str x1 sites and skipped 1 compiled one (pinned)"
    else
        echo "  FAIL: check_mmu_abi on begonia: the str x1 counts drifted from 'checked 40 skipped 1' ($(printf '%s\n' "$BEG_MMU" | grep -o 'SUMMARY: str x1.*')) -- re-pin with the reason"
        board_fail=1
    fi
    # NO FP/SIMD IN THE KERNEL (phone-observe Task 5 review M1). The exception
    # stubs save the general registers and no FP state, which is right only
    # while no service and no interrupt-side hook touches a V register, FPCR or
    # FPSR; a program using floats would otherwise come back from a tick with
    # its FP state changed. Decoded from the image's own words, up to the last
    # `ret`. Its mutant (B35, a f64 add in beg_run_report) is in
    # tools/mutate_phobs.sh.
    python3 "$DIR/tools/check_no_fp.py" "$DIR/board_compile.img" \
        || { echo "  FAIL: begonia.kr's kernel code touches FP/SIMD state"; board_fail=1; }
fi
rm -f "$DIR/board_compile.img"
# The handset fixture (phone-observe Task 6). progs/obs.kr is an EL0 program, not
# a board entry, so the loop above never sees it; it is built the way the phone
# builds it (build-phone/obs.arx). Type-checking is the coverage a desktop has:
# what it DOES is measured by USER STOPs 1 and 3-5 on the handset.
OBS_TMP="$(mktemp -d)"
if "$KRC" --asm-strict --arch=arm64 --target=none --emit=arx "$DIR/progs/obs.kr" -o "$OBS_TMP/obs.arx" >/dev/null 2>&1; then
    echo "  PASS: progs/obs.kr compiles (the handset fixture)"
else
    echo "  FAIL: progs/obs.kr does not compile:"
    "$KRC" --asm-strict --arch=arm64 --target=none --emit=arx "$DIR/progs/obs.kr" -o "$OBS_TMP/obs.arx" 2>&1 | sed 's/^/    /' | head -20
    board_fail=1
fi
rm -rf "$OBS_TMP"
[ $board_fail -eq 0 ] || abi_fail=1

# --- the handset's run-observability wiring (phone-observe) ---------------------
#
# The pieces are proven under QEMU further down (the obs witness, the preempt and
# remote harnesses). What connects them on the phone -- begonia registering the
# flush hook, flushing after `running...` and `on core`, gating every push on
# DTR -- runs only on the handset, so it is pinned as source rules here, before
# the qemu guard, so a qemu-less runner still checks it. Every rule has a mutant
# in tools/mutate_phobs.sh, and the checker fails on a drifted row count.
echo "=== the handset's run-observability wiring ==="
python3 "$DIR/tools/check_phobs_wiring.py" || { echo "  FAIL: tools/check_phobs_wiring.py"; abi_fail=1; }

# --- the handset's run / working-directory wiring (phone-run) --------------------
#
# The same shape, for phone-run: tests/arm64_phrun.kr proves the pure units under
# QEMU below; what connects them on the phone -- one launch path (beg_launch) for
# every program, the shared load, later `run`, `/bin`, `cd` and `save` -- is
# pinned as source rules, before the qemu guard. Every rule has a mutant in
# tools/mutate_phrun.sh, and the checker fails on a drifted row count.
echo "=== the handset's run / working-directory wiring ==="
python3 "$DIR/tools/check_phrun_wiring.py" || { echo "  FAIL: tools/check_phrun_wiring.py"; abi_fail=1; }

# The kernel swap's stale cache lines, under this tree's own emulator: no qemu, no phone
# image. Its mutants are TW44-TW75 in tools/mutate_phobs.sh.
echo "=== the stale cache lines of a kernel swap ==="
bash "$DIR/tools/check_adopt.sh" || { echo "  FAIL: tools/check_adopt.sh"; abi_fail=1; }

# The superblock repair `ufs rescue` runs, on whole volumes on the host. Mutants:
# tools/mutate_fsrescue.sh.
echo "=== rebuilding a lost superblock ==="
bash "$DIR/tools/check_fsrescue.sh" || { echo "  FAIL: tools/check_fsrescue.sh"; abi_fail=1; }

# CRC32C (ArFS integrity stage 1) against a bitwise reference, on the host. Mutants: tools/mutate_crc32c.sh.
echo "=== CRC32C known answers ==="
bash "$DIR/tools/check_crc32c.sh" || { echo "  FAIL: tools/check_crc32c.sh"; abi_fail=1; }

# The fsck planner (ArFS integrity stage 1, Task 3), CHECK mode, on whole volumes on the host.
# Mutants: tools/mutate_fsck.sh.
echo "=== fsck plans every structural check ==="
bash "$DIR/tools/check_fsck.sh" || { echo "  FAIL: tools/check_fsck.sh"; abi_fail=1; }

# THE SAME TWO HARNESSES AS ARM64 CODE. The two calls above build --arch=x86_64; the phone runs
# the arm64 build of fsck and the table CRC, and KernRift has miscompiled arm64 twice. So both are
# built again --arch=arm64 --target=linux and run under the static qemu-aarch64
# (tools/qemu-user.sh, as test.sh's arm64 store rows): every fsck row and image, and the RFC 3720
# answers through crypto/crc32c_nohw.kr (tools/crc32c_check_a64.kr), against the Python reference
# rather than against the same table. Without the emulator they are a DECLARED, COUNTED skip.
. "$DIR/tools/qemu-user.sh"
if qemu_aarch64_user; then
    echo "=== CRC32C known answers, arm64 build under qemu-aarch64 ==="
    bash "$DIR/tools/check_crc32c.sh" --arm64 || { echo "  FAIL: tools/check_crc32c.sh --arm64"; abi_fail=1; }
    echo "=== fsck plans every structural check, arm64 build under qemu-aarch64 ==="
    bash "$DIR/tools/check_fsck.sh" --arm64 || { echo "  FAIL: tools/check_fsck.sh --arm64"; abi_fail=1; }
else
    echo "  SKIP: 2 arm64 host rows, CRC32C known answers and fsck ($QEMU_AARCH64_WHY)"
    A64_SKIPPED="${A64_SKIPPED:-}${A64_SKIPPED:+; }2 arm64 host rows (no static qemu-aarch64)"
fi

if ! command -v qemu-system-aarch64 >/dev/null 2>&1; then
    [ -n "${A64_SKIPPED:-}" ] && echo "=== arm64 host rows SKIPPED: $A64_SKIPPED ==="
    exit $abi_fail
fi

# SERIAL TO A FILE, NOT A PIPE. qemu block-buffers its stdout when that stdout
# is a pipe, and this guest never exits -- it parks on `b .` and is killed by
# `timeout`. SIGTERM discards the unflushed buffer, so a piped run reports an
# EMPTY LOG for a guest that printed everything correctly. That cost a long
# false hunt into the loader and the UART, both of which were fine.
rm -f "$LOG"
echo "=== run (qemu-system-aarch64 -M virt) ==="
# Polled: this guest parks on `b .` too, so a synchronous run costs the whole
# timeout. It was the last 60 seconds of this script's runtime.
timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
    -display none -serial "file:$LOG" -monitor none -kernel "$BIN" >/dev/null 2>&1 &
WQ=$!
for _ in $(seq 1 600); do
    grep -qa "WITNESS OK" "$LOG" 2>/dev/null && break
    grep -qa "WITNESS FAIL" "$LOG" 2>/dev/null && break
    sleep 0.1
done
kill $WQ 2>/dev/null; wait $WQ 2>/dev/null

if [ ! -s "$LOG" ]; then
    echo "  FAIL: no serial output at all"
    exit 1
fi
cat "$LOG" | sed 's/^/  /'

fail=$abi_fail
check () {  # check <needle> <description>
    if grep -qa -- "$1" "$LOG"; then
        echo "  PASS: $2"
    else
        echo "  FAIL: $2"
        fail=1
    fi
}

# Each row is a distinct claim; "WITNESS OK" alone would pass on a guest that
# reached the banner and skipped the payload.
check "=== ARX arm64 runtime witness ===" "witness image boots on arm64"
check "payload returned 0000000000005EED" "payload read its global through ADRP"
check "krc arm64 container returned 0000000000007121" "krc --emit=arx --arch=arm64 output loads and runs"
check "WITNESS OK"                        "all witness assertions hold"

if grep -qa "FAIL" "$LOG"; then
    echo "  FAIL: the witness reported a failure"
    fail=1
fi

# --- the portable subsystems, on the other architecture -----------------------
#
# core/arfs.kr, core/blockdev.kr and core/blockdev_ram.kr are pure portable
# logic -- no inline asm and no port I/O, on any of the three -- and until
# this ran they had exactly one architecture's worth of evidence. The
# harness calls the SAME fstest() and errtest() the x86_64 gate calls, so a
# difference in outcome is a difference between the backends rather than between
# two test harnesses. THAT DOES NOT COVER A MULTI-LEAF FILE: fstest and errtest
# reach ArFS's double-indirect tier only by surgery (3 blocks) on a 2048-block
# ramdisk, so a real multi-leaf write is proven only by x86_64's `dindtest`
# (test.sh) and the handset staging measurement (docs/PHONE.md, "The 4 MiB cap
# came from the filesystem").
SELF_BIN="$DIR/arm64_selftest.img"
SELF_LOG="$DIR/arm64_selftest.log"
echo "=== compile + run portable self-tests on arm64 ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_selftest.kr" -o "$SELF_BIN" >/dev/null 2>&1; then
    rm -f "$SELF_LOG"
    # POLLED, NOT WAITED OUT. This guest ends on `while 1 { }` and never exits, so a
    # synchronous `timeout 180` costs the full 180 seconds every run for a result
    # that is on disk in under a second. Measured: the whole suite finishes in ~1 s.
    # Same trap as the fat-image boot in test.sh and the fdt witness -- if a
    # duration equals a timeout you set, it IS the timeout.
    timeout 180 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$SELF_LOG" -monitor none -kernel "$SELF_BIN" >/dev/null 2>&1 &
    SQ=$!
    for _ in $(seq 1 900); do
        grep -qa "SELFTEST OK" "$SELF_LOG" 2>/dev/null && break
        grep -qa "SELFTEST FAIL" "$SELF_LOG" 2>/dev/null && break
        sleep 0.1
    done
    kill $SQ 2>/dev/null; wait $SQ 2>/dev/null
    if [ -s "$SELF_LOG" ]; then
        sed 's/^/  /' "$SELF_LOG"
        # Each row separately: "SELFTEST OK" alone would pass on a run that
        # skipped both suites because bd_init failed.
        for pair in "blockdev ramdisk initialises:blockdev: 2048 blocks" \
                    "ArFS fstest passes on arm64:FSTEST OK" \
                    "ArFS errtest passes on arm64:ERRTEST OK" \
                    "FS journal engine passes on arm64:JFSTEST PASS" \
                    "ansi recogniser passes on arm64:ANSITEST OK" \
                    "portable self-tests all green:SELFTEST OK"; do
            d="${pair%%:*}"; n="${pair#*:}"
            if grep -qaF "$n" "$SELF_LOG"; then echo "  PASS: $d"
            else echo "  FAIL: $d  (missing '$n')"; fail=1; fi
        done
    else
        echo "  FAIL: portable self-tests produced no output"; fail=1
    fi
else
    echo "  FAIL: tests/arm64_selftest.kr did not compile"; fail=1
fi

# --- a second CPU, through PSCI CPU_ON ---------------------------------------
#
# THIS ROW EXISTS BECAUSE THE COMPILER LEARNED `hvc`. PSCI is reached through
# whichever conduit the platform publishes: begonia's firmware answers `smc`,
# and QEMU's virt machine publishes `hvc` for a guest at EL1 with no EL3. Until
# KernRift could spell `hvc` (G19) the one piece of this tree that starts a
# second CPU had no emulated home, so every iteration of it cost a flash cycle
# on the handset -- four bugs were found that way, at about two minutes each.
#
# -smp 4 IS THE POINT. Without the cores CPU_ON returns INVALID_PARAMETERS and
# the row would pass or fail for a reason that has nothing to do with the code.
# Two working secondaries, because each started core owns a slot (block and
# stack) and a stub that ignored its context id would pass with one; a third
# started with no GIC frame, to prove it is refused work. gic-version=3, because
# a posted job wakes a core with an SGI.
SMP_BIN="$DIR/arm64_smp.img"
SMP_LOG="$DIR/arm64_smp.log"
echo "=== other CPUs, and work on them (PSCI CPU_ON, -smp 4, GICv3) ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_smp.kr" -o "$SMP_BIN" >/dev/null 2>&1; then
    rm -f "$SMP_LOG"
    timeout 60 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -smp 4 -m 512 \
        -display none -serial "file:$SMP_LOG" -monitor none -kernel "$SMP_BIN" >/dev/null 2>&1 &
    MQ=$!
    for _ in $(seq 1 300); do
        grep -qa "SMP OK" "$SMP_LOG" 2>/dev/null && break
        grep -qa "SMP FAIL" "$SMP_LOG" 2>/dev/null && break
        sleep 0.1
    done
    kill $MQ 2>/dev/null; wait $MQ 2>/dev/null
    if [ -s "$SMP_LOG" ]; then
        sed 's/^/  /' "$SMP_LOG"
        # Separately, because "SMP OK" alone would pass a run where the request
        # was accepted and no core ever arrived.
        for pair in "cpu_on is accepted:cpu_on(1) status 0x0000000000000000" \
                    "the second core reports in:secondary mpidr 0x0000000000000001" \
                    "a third core reports in, in its own slot:secondary mpidr 0x0000000000000002" \
                    "each secondary brings up its own GIC interface, to be woken by an SGI:SMP GIC UP OK" \
                    "a job posted to core 1 runs there, once:job 0x0000000000000001 core1 ran on 0x0000000000000001 runs 0x0000000000000001" \
                    "and one posted to core 2 runs there, once:job 0x0000000000000001 core2 ran on 0x0000000000000002 runs 0x0000000000000001" \
                    "the cores come back for a second job:job 0x0000000000000002 core2 ran on 0x0000000000000002 runs 0x0000000000000001" \
                    "every job returned the hash the boot core computes:SMP WORK OK" \
                    "a post over a running job is refused:SMP BUSY REFUSED OK" \
                    "starting a running slot is refused and it keeps working:SMP RESTART REFUSED OK" \
                    "the running-core mask counts started and already-on cores, not refused starts:SMP ON MASK OK" \
                    "a secondary has FP and SIMD on:SMP FP OK" \
                    "a fault on a secondary is recorded as EL1 sync, undefined instruction:fault vector 0x0000000000000005 ec 0x0000000000000000" \
                    "and the fault names its instruction and spares the other core:SMP FAULT RECORDED OK" \
                    "a core nothing can wake is refused work:SMP UNWAKEABLE REFUSED OK" \
                    "the bring-up completes:SMP OK"; do
            d="${pair%%:*}"; n="${pair#*:}"
            if grep -qaF "$n" "$SMP_LOG"; then echo "  PASS: $d"
            else echo "  FAIL: $d  (missing '$n')"; fail=1; fi
        done
    else
        echo "  FAIL: the SMP bring-up produced no output"; fail=1
    fi
else
    echo "  FAIL: tests/arm64_smp.kr did not compile"; fail=1
fi

# --- the fat image: one file, both architectures -----------------------------
#
# Built here and booted on arm64; test.sh boots THE SAME FILE on x86_64. Neither
# gate alone proves anything interesting -- the claim is that one artefact does
# both, so the two halves are deliberately checked against one hash.
FAT="$DIR/apexrift-fat.img"
FATLOG="$DIR/fat_arm64.log"
echo "=== fat image (x86_64 + arm64 in one file) ==="
if python3 "$DIR/tools/mkfatimage.py" >/dev/null 2>&1; then
    echo "  built: $(sha256sum "$FAT" | cut -c1-16)...  $(stat -c%s "$FAT") bytes"
    rm -f "$FATLOG"
    # Polled for the same reason as above.
    timeout 180 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$FATLOG" -monitor none -kernel "$FAT" >/dev/null 2>&1 &
    FQ2=$!
    for _ in $(seq 1 900); do
        grep -qa "SELFTEST OK" "$FATLOG" 2>/dev/null && break
        grep -qa "SELFTEST FAIL" "$FATLOG" 2>/dev/null && break
        sleep 0.1
    done
    kill $FQ2 2>/dev/null; wait $FQ2 2>/dev/null
    if grep -qa "SELFTEST OK" "$FATLOG" 2>/dev/null; then
        echo "  PASS: fat image boots the arm64 slice"
    else
        echo "  FAIL: fat image did not reach SELFTEST OK on arm64"; fail=1
    fi
else
    echo "  FAIL: mkfatimage.py failed"; fail=1
fi

# --- the device-tree reader --------------------------------------------------
#
# Its own script because it needs QEMU's generated device tree dumped separately
# and compared against an independent Python walk; see the header there. Run from
# here so that everything arm64 is reachable from one entry point.
# NOT `if script | sed`. A pipeline's exit status is its LAST command's, so
# piping through sed for indentation would report sed's success and the witness
# could fail forever without anyone noticing -- a green lie, which is the failure
# mode this tree keeps paying for. The output is captured, then judged.
echo "=== arch/arm64/fdt.kr witness (delegated to test-fdt.sh) ==="
FDTOUT="$DIR/fdt_witness_run.txt"
"$DIR/test-fdt.sh" >"$FDTOUT" 2>&1
fdtrc=$?
sed 's/^/  /' "$FDTOUT"
if [ $fdtrc -eq 0 ]; then
    echo "  PASS: arch/arm64/fdt.kr agrees with an independent walk of QEMU's device tree"
else
    echo "  FAIL: arch/arm64/fdt.kr witness (exit $fdtrc)"; fail=1
fi

# --- PCI over ECAM ------------------------------------------------------------
#
# std/pci.kr was x86-only: the 0xCF8/0xCFC port mechanism, which arm64 does not
# have at all. It is now a facade over std/pci_port.kr (that transport) and
# std/pci_core.kr (enumeration, BAR decoding), with std/pci_ecam.kr as the
# memory-mapped transport this witness exercises.
#
# WHY IT NEEDS A LIVE BUS: an ECAM address formula that is off by one shift
# still compiles and still returns 0xFFFF for every device, which is
# indistinguishable from an empty machine. Only reading a known device's real
# identity can tell a working transport from a silent one.
#
# TWO MACHINES, AND BOTH ARE LOAD-BEARING. QEMU's `virt` has two ECAM
# geometries and they disagree about the base AS WELL AS the size:
#
#     -M virt                     0x40_10000000  256 MiB  256 buses
#     -M virt,highmem-ecam=off      0x3F000000    16 MiB   16 buses
#
# so a hard-coded window is wrong on one of them -- which is why the witness
# reads the window out of the device tree with arch/arm64/fdt.kr instead. The
# 16-bus machine is the only one that can observe the enumeration layer's bus
# bound at all: on the 256-bus machine that bound is 256 either way, and
# deleting it changes nothing. It is also the machine where a missing transport
# guard does NOT fault -- bus 16 lands in DRAM at 0x40000000 and returns memory
# dressed as configuration space, which is the quieter and worse failure.
#
# -nodefaults is load-bearing too: without it QEMU adds a virtio-net at 00:01.0
# and every device slides down one. The witness finds the controller by class
# rather than by slot, so it survives either way, but the machine is pinned so
# that a failure means the transport and not the topology.
PCIBIN="$DIR/build-pci/arm64_pci_witness.img"
PCIDISK="$DIR/build-pci/ufs_scratch.img"
echo "=== PCI over ECAM on arm64 ==="
mkdir -p "$DIR/build-pci"
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x41000000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/arm64_pci_witness.kr" -o "$PCIBIN" >/dev/null 2>&1; then
    qemu-img create -f raw "$PCIDISK" 64M >/dev/null 2>&1
    # machine : tag : expected ecam line the witness must print
    for spec in "virt:highmem:  ecam base=0000004010000000 size=0000000010000000" \
                "virt,highmem-ecam=off:lowmem:  ecam base=000000003F000000 size=0000000001000000"; do
        mach="${spec%%:*}"; rest="${spec#*:}"; tag="${rest%%:*}"; want="${rest#*:}"
        PCILOG="$DIR/build-pci/arm64_pci_${tag}.log"
        rm -f "$PCILOG"
        # Polled: this guest ends on `while 1 { }` and never exits.
        timeout 60 qemu-system-aarch64 -M "$mach" -cpu cortex-a72 -m 512 -nodefaults \
            -display none -serial "file:$PCILOG" -monitor none -kernel "$PCIBIN" \
            -device ufs,id=ufs0 \
            -drive file="$PCIDISK",if=none,id=pd0,format=raw \
            -device ufs-lu,drive=pd0,bus=ufs0,lun=0 >/dev/null 2>&1 &
        PQ=$!
        for _ in $(seq 1 600); do
            grep -qa "PCI WITNESS" "$PCILOG" 2>/dev/null && break
            sleep 0.1
        done
        kill $PQ 2>/dev/null; wait $PQ 2>/dev/null
        echo "  --- -M $mach ---"
        if [ -s "$PCILOG" ]; then
            sed 's/^/    /' "$PCILOG"
            # The geometry is pinned FROM OUTSIDE. The witness is deliberately
            # machine-agnostic -- it asserts only that the transport agrees with
            # whatever the tree said -- so without this row a device tree that
            # reported nonsense would pass, self-consistently.
            if grep -qaF "$want" "$PCILOG"; then echo "    PASS: ECAM window read from the tree matches this machine"
            else echo "    FAIL: wrong ECAM window  (wanted '$want')"; fail=1; fi
            for pair in "ECAM refuses reads before init:ok   ready-before-init" \
                        "bus count derives from the tree, not a constant:ok   buscount-from-dtb" \
                        "host bridge identity reads back as 1b36/0008:ok   hostbridge-device" \
                        "read8 discriminates offsets 0x09/0x0A/0x0B:ok   ufs-progif" \
                        "find-by-class and find-by-device agree:ok   find-device-agree" \
                        "an exhaustive scan probes no bus outside the window:ok   scan-stays-in-win" \
                        "a bus past the end of the window is refused:ok   past-end-refused" \
                        "all PCI ECAM assertions hold:PCI WITNESS OK"; do
                d="${pair%%:*}"; n="${pair#*:}"
                if grep -qaF "$n" "$PCILOG"; then echo "    PASS: $d"
                else echo "    FAIL: $d  (missing '$n')"; fail=1; fi
            done
            if grep -qa "FAIL " "$PCILOG"; then
                echo "    FAIL: the PCI witness reported a failing row"; fail=1
            fi
        else
            echo "    FAIL: PCI witness produced no output on -M $mach"; fail=1
        fi
    done
else
    echo "  FAIL: tests/fixtures/arm64_pci_witness.kr did not compile"; fail=1
fi

# --- arm64 sysreg primitives, and core/record.kr running on arm64 -----------
#
# core/record.kr needs save_flags_cli/restore_flags/rdtsc/rec_persist. On
# x86_64 the first three come from std/x86.kr and the fourth from
# arch/x86_64/x86_cache.kr; on arm64 all four come from
# arch/arm64/a64_sysreg.kr. record.kr imports NEITHER and takes whatever the
# entry supplied, so this witness is not testing the primitives in isolation
# any more -- it imports record.kr itself and drives the real thing.
#
# THE HALF THAT IS NOT HERE: rec_dump_fault and rec_boot_banner call
# idt_mnemonic(), which renders Intel vector mnemonics and has no AArch64
# counterpart yet. krc2's reachability-based codegen means an entry that never
# calls them links fine without std/idt.kr, which is why this witness builds.
# See a64_sysreg.kr's header.
#
# WHY IT NEEDS QEMU: KernRift cannot currently read an arm64 system register
# into a variable (in/out constraints take x86 register names only, @naked is
# rejected on a value-returning function, and a raw asm word leaves its result
# unreachable). a64_sysreg.kr works around this by storing the register to
# memory from asm and reading it back with load64 -- a compile that type-checks
# proves nothing about whether that idiom actually moved a real value, only a
# live run does. (The compile itself already happened above, before the
# no-qemu guard, so it is covered on every machine.)
echo "=== arm64 sysreg primitives (a64_sysreg.kr) ==="
rm -f "$RECWLOG"
# Polled: this guest ends on `while 1 { }` and never exits.
timeout 40 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 -nodefaults \
    -display none -serial "file:$RECWLOG" -monitor none -kernel "$RECWBIN" >/dev/null 2>&1 &
RQ=$!
for _ in $(seq 1 300); do
    grep -qa "REC WITNESS" "$RECWLOG" 2>/dev/null && break
    sleep 0.1
done
kill $RQ 2>/dev/null; wait $RQ 2>/dev/null
if [ -s "$RECWLOG" ]; then
    sed 's/^/  /' "$RECWLOG"
    # Each row a distinct claim; "REC WITNESS OK" alone would pass on a guest
    # that reached the banner and skipped every check. "save reports old" is
    # its own row because f == 0x340 is the entire difference between
    # save_flags_cli and a bare "mask irqs" -- without it, a save_flags_cli
    # that never reads DAIF and returns a constant is indistinguishable from
    # a correct one.
    for pair in "cntvct reads a nonzero counter:ok   cntvct nonzero" \
                "cntvct advances between two reads:ok   cntvct advances" \
                "save_flags_cli reports the pre-mask DAIF:ok   save reports old" \
                "save_flags_cli masks irq:ok   cli masks irq" \
                "restore_flags restores the reported value, not just unmasks:ok   restore unmasks" \
                "a base that is not cache-line aligned is refused:ok   misaligned absent" \
                "a refused base leaves no region claimed:ok   misaligned unset" \
                "record.kr reads COLD on a blank arm64 region:ok   cold on first" \
                "rec_base reports the address rec_reserve was given:ok   base is what set" \
                "rec_event advances the sequence on arm64:ok   event moves seq" \
                "a second rec_init reads WARM, not COLD:ok   warm on re-init" \
                "the ring head survives re-initialisation:ok   ring survived" \
                "a corrupted header reads CLOBBERED:ok   clobbered detect" \
                "the ring ends exactly at rec_footprint():ok   ring ends at foot" \
                "rec_footprint is smaller than the padded rec_size:ok   footprint < size" \
                "all sysreg witness assertions hold:REC WITNESS OK"; do
        d="${pair%%:*}"; n="${pair#*:}"
        if grep -qaF "$n" "$RECWLOG"; then echo "  PASS: $d"
        else echo "  FAIL: $d  (missing '$n')"; fail=1; fi
    done
    if grep -qa "FAIL " "$RECWLOG"; then
        echo "  FAIL: the sysreg witness reported a failing row"; fail=1
    fi
else
    echo "  FAIL: arm64 sysreg witness produced no output"; fail=1
fi

# --- exception vectors ------------------------------------------------------
#
# WHY THIS NEEDS QEMU, AND WHY IT IS NOT OPTIONAL COVERAGE. Everything about
# arch/arm64/a64_vectors.kr is a claim about what the CPU does with words this
# tree wrote into a data array: that VBAR_EL1 accepts the address, that the
# hardware fetches instructions from it, that a fault is DELIVERED there instead
# of parking the core, and that ESR/ELR/FAR describe the fault that actually
# happened. A compile proves none of it. Before this file, a fault on arm64
# produced nothing at all -- no message, no record, no reset.
echo "=== arm64 exception vectors (a64_vectors.kr) ==="
rm -f "$VECLOG"
# Polled: the guest ends inside the fault handler's halt and never exits.
timeout 40 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 -nodefaults \
    -display none -serial "file:$VECLOG" -monitor none -kernel "$VECBIN" >/dev/null 2>&1 &
VQ=$!
for _ in $(seq 1 300); do
    grep -qa "halted" "$VECLOG" 2>/dev/null && break
    grep -qa "WITHOUT faulting" "$VECLOG" 2>/dev/null && break
    sleep 0.1
done
kill $VQ 2>/dev/null; wait $VQ 2>/dev/null
if [ -s "$VECLOG" ]; then
    sed 's/^/  /' "$VECLOG"
    for pair in "nothing installs vectors before this file:VBAR_EL1 starts at 0" \
                "a table is installed:a64_vectors_init installed a table" \
                "it is 2048-byte aligned as VBAR_EL1 requires:the table is 2048-byte aligned" \
                "VBAR_EL1 reads back the address written:VBAR_EL1 reads back the address written" \
                "the generated entry is the movz intended:entry 4 begins with movz x0, #4" \
                "and is followed by an unconditional branch:continues with an unconditional b" \
                "a fault is DELIVERED rather than parking the core:*** EXCEPTION ***" \
                "it arrives on the right vector entry:current EL, SPx, synchronous" \
                "ESR_EL1 classifies it correctly:data abort, same EL" \
                "FAR holds the exact address touched:0x00000000dead0000" \
                "the report names the EL it was taken at:(at EL1)"; do
        d="${pair%%:*}"; n="${pair#*:}"
        if grep -qaF "$n" "$VECLOG"; then echo "  PASS: $d"
        else echo "  FAIL: $d  (missing '$n')"; fail=1; fi
    done
    # THE NEGATIVE ROW, AND IT IS THE LOAD-BEARING ONE. Every row above would
    # still be green on a build where the deliberate load simply did not fault --
    # the table would be installed, correct, and never exercised. The witness
    # prints this line only if execution continued past the fault, so its
    # PRESENCE is the failure.
    if grep -qa "WITHOUT faulting" "$VECLOG"; then
        echo "  FAIL: execution continued past the deliberate fault -- the fault path is UNPROVEN"
        fail=1
    else
        echo "  PASS: execution did not continue past the fault (the handler took it)"
    fi
    if grep -qa "FAIL:" "$VECLOG"; then
        echo "  FAIL: the vectors witness reported a failing row"; fail=1
    fi
else
    echo "  FAIL: arm64 vectors witness produced no output"; fail=1
fi

# --- the arm64 program launcher ----------------------------------------------
#
# arch/arm64/arxsvc_a64.kr switches stacks, calls into a program, and unwinds
# back from arbitrary depth in hand-written AAPCS64. Compiling it proves
# nothing; this runs it.
SVCW_BIN="$DIR/arm64_svc_witness.img"
SVCW_LOG="$DIR/arm64_svc_witness.log"
echo "=== arm64 program launcher (svc_trampoline / svc_exit_asm) ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/arm64_svc_witness.kr" -o "$SVCW_BIN" >/dev/null 2>&1; then
    rm -f "$SVCW_LOG"; : > "$SVCW_LOG"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$SVCW_LOG" -monitor none -kernel "$SVCW_BIN" >/dev/null 2>&1 &
    for _ in $(seq 1 300); do
        grep -qa "SVCWITNESS DONE" "$SVCW_LOG" 2>/dev/null && break
        sleep 0.2
    done
    pkill -f "kernel $SVCW_BIN" >/dev/null 2>&1
    for r in returns arg-arrived stackswitch exit caller-frame-intact after kernel-sp-restored; do
        if grep -qa "PASS $r" "$SVCW_LOG"; then
            echo "  PASS: launcher row '$r'"
        else
            echo "  FAIL: launcher row '$r'"; fail=1
        fi
    done
    if ! grep -qa "SVCWITNESS DONE" "$SVCW_LOG"; then
        echo "  FAIL: the launcher witness never finished"; fail=1
    fi
else
    echo "  FAIL: the arm64 launcher witness did not compile"; fail=1
fi

# THE FRAME LAYOUTS MUST AGREE, CHECKED IN THE SOURCE.
#
# svc_trampoline pushes a frame and svc_exit_asm pops it from arbitrary depth
# inside a program. If one offset drifts, the exit path restores callee-saved
# registers from the wrong slots -- and NO RUNTIME ROW CATCHES THAT. It was
# tried: eight locals live across the launcher, then values planted directly in
# x21/x22, and the mutant survived both. Which registers hold which values is
# the compiler's choice, so a test cannot pin it; what CAN be pinned is that the
# two lists in the source say the same thing.
echo "=== launcher frame layout ==="
# SPACES STRIPPED FIRST, THEN normalised -- the pre-index push and the
# post-index pop spell the same slot differently ([sp,#-80]! against [sp],#80),
# and doing the substitutions before `tr` made them silently never match, which
# read as the two frames disagreeing when they did not.
lay_a=$(sed -n '/fn svc_trampoline/,/^}/p' "$DIR/arch/arm64/arxsvc_a64.kr" \
        | grep -oE 'stp x[0-9]+, x[0-9]+, \[sp[^"]*' | tr -d ' ' \
        | sed 's/\[sp,#-80\]!/[sp,#0]/' | sort)
lay_b=$(sed -n '/fn svc_exit_asm/,/^}/p' "$DIR/arch/arm64/arxsvc_a64.kr" \
        | grep -oE 'ldp x[0-9]+, x[0-9]+, \[sp[^"]*' | tr -d ' ' \
        | sed 's/^ldp/stp/; s/\[sp\],#80/[sp,#0]/' | sort)
lay_a_s="$lay_a"
if [ -n "$lay_a" ] && [ "$lay_a_s" = "$lay_b" ]; then
    echo "  PASS: svc_trampoline and svc_exit_asm agree on all $(printf '%s\n' "$lay_a" | wc -l) frame slots"
else
    echo "  FAIL: the launcher's push and pop frames DISAGREE"
    echo "    stp: $(printf '%s ' $lay_a)"
    echo "    ldp: $(printf '%s ' $lay_b)"
    fail=1
fi

# THE EL0 TRAMPOLINE PUSHES THE SAME FRAME TOO, and it must: svc_exit_asm is
# reached from a program that entered through EITHER launcher and cannot ask
# which. arch/arm64/a64_svc.kr's a64_el0_trampoline is a third function that has
# to agree with the two above, and it is the one most likely to drift -- it
# lives in a different file and pushes an extra register the others only carry
# for its benefit.
lay_c=$(sed -n '/fn a64_el0_trampoline/,/^}/p' "$DIR/arch/arm64/a64_svc.kr" \
        | grep -oE 'stp x[0-9]+, x[0-9]+, \[sp[^"]*' | tr -d ' ' \
        | sed 's/\[sp,#-80\]!/[sp,#0]/' | sort)
if [ "$lay_c" = "$lay_a" ]; then
    echo "  PASS: a64_el0_trampoline pushes the same frame"
else
    echo "  FAIL: a64_el0_trampoline's frame differs from svc_trampoline's"
    echo "    el0: $(printf '%s ' $lay_c)"
    fail=1
fi

# --- an ARX program calling back into the kernel, on arm64 --------------------
#
# The launcher rows above prove a program can be entered and left. This proves
# it can DO something: a container built for arm64, written to an ArFS volume,
# loaded back off it, handed the services table, and checked by comparing the
# file IT wrote against the one the kernel put there. That last row is the one
# that matters -- a return value alone passes on a program that computed the
# right number and touched nothing.
SVCP_BIN="$DIR/arm64_svcprog.img"
SVCP_LOG="$DIR/arm64_svcprog.log"
echo "=== ARX services on arm64 ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_svcprog.kr" -o "$SVCP_BIN" >/dev/null 2>&1; then
    rm -f "$SVCP_LOG"; : > "$SVCP_LOG"
    timeout 120 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$SVCP_LOG" -monitor none -kernel "$SVCP_BIN" >/dev/null 2>&1 &
    for _ in $(seq 1 600); do
        grep -qa "SVCPROG DONE" "$SVCP_LOG" 2>/dev/null && break
        sleep 0.2
    done
    pkill -f "kernel $SVCP_BIN" >/dev/null 2>&1
    for r in arena-ready blockdev mkfs mkfs-lostfound input-create input-write arx-create arx-write svc-table \
             svc-stack-in-arena arx-load wants-services-flag direct-call-result \
             program-result output-exists output-length output-matches-input \
             no-pointer-refusals vectors svc-gate-installed el0-arx-write \
             previous-output-removed el0-load el0-program-result \
             el0-syscalls-were-taken el0-output-exists el0-output-matches-input; do
        if grep -qa "PASS $r" "$SVCP_LOG"; then
            echo "  PASS: svc row '$r'"
        else
            echo "  FAIL: svc row '$r'"; fail=1
        fi
    done
    # The program's own console output, through svc_con_write. Its ABSENCE with
    # every row above green would mean the services table was never reached.
    if grep -qa "SVCHELLO" "$SVCP_LOG"; then
        echo "  PASS: the program reached the console through the services table"
    else
        echo "  FAIL: no SVCHELLO -- the program never called back into the kernel"; fail=1
    fi
    if ! grep -qa "SVCPROG OK" "$SVCP_LOG"; then
        echo "  FAIL: the ARX services witness did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the ARX services witness did not compile"; fail=1
fi

# --- the MMU at EL1 ----------------------------------------------------------
#
# arch/arm64/mmu_arm64.kr is EL-aware, and until this row its EL1 half had NEVER
# EXECUTED: every file importing it lives under boards/begonia/, and that handset
# ran at EL2. mmu_enable1, mmu_msr_mair1/tcr1/ttbr01, mmu_tlbi_all1 and the
# TCR_EL1 value -- a different layout from TCR_EL2 -- were written, committed and
# never run.
#
# It matters now because begonia drops to EL1 at entry, so this IS the path the
# phone boots through. QEMU virt enters at EL1 and costs no power button.
MMU1_BIN="$DIR/a64_mmu_el1.img"
MMU1_LOG="$DIR/a64_mmu_el1.log"
echo "=== arm64 MMU at EL1 ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_mmu_el1_witness.kr" -o "$MMU1_BIN" >/dev/null 2>&1; then
    rm -f "$MMU1_LOG"; : > "$MMU1_LOG"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$MMU1_LOG" -monitor none -kernel "$MMU1_BIN" >/dev/null 2>&1 &
    for _ in $(seq 1 300); do
        grep -qa "MMUEL1 DONE" "$MMU1_LOG" 2>/dev/null && break
        sleep 0.2
    done
    pkill -f "kernel $MMU1_BIN" >/dev/null 2>&1
    for r in vectors-installed "running at EL1" "mmu_ap_fix is 0 at EL1" \
             "mmu-on (SCTLR.M)" probe-value-survived probe-self-address-survived \
             write-after-enable-reads-back; do
        if grep -qa "PASS $r" "$MMU1_LOG"; then
            echo "  PASS: mmu-el1 row '$r'"
        else
            echo "  FAIL: mmu-el1 row '$r'"; fail=1
        fi
    done
    if ! grep -qa "MMUEL1 OK" "$MMU1_LOG"; then
        echo "  FAIL: the EL1 MMU witness did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the EL1 MMU witness did not compile"; fail=1
fi

# --- preemption: taking the machine back from a program -----------------------
#
# GICv3 IS REQUESTED, not taken as it comes. `-M virt` defaults to a GICv2, whose
# CPU interface is MMIO and whose driver shares nothing with this one -- and
# begonia's MT6785 is a GICv3, so running the gate on the default would mean
# gating a driver the handset never executes.
PRE_BIN="$DIR/a64_preempt.img"
PRE_LOG="$DIR/a64_preempt.log"
echo "=== arm64 preemption (GICv3 + generic timer) ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_preempt.kr" -o "$PRE_BIN" >/dev/null 2>&1; then
    rm -f "$PRE_LOG"; : > "$PRE_LOG"
    timeout 90 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 \
        -display none -serial "file:$PRE_LOG" -monitor none -kernel "$PRE_BIN" >/dev/null 2>&1 &
    for _ in $(seq 1 400); do
        grep -qa "PREEMPT DONE" "$PRE_LOG" 2>/dev/null && break
        sleep 0.2
    done
    pkill -f "kernel $PRE_BIN" >/dev/null 2>&1
    # THE REDISTRIBUTOR SEARCH IS CHECKED AGAINST FRAMES BUILT IN RAM, because
    # QEMU virt has ONE core and no booted row can distinguish "found this core's
    # frame" from "returned the base it was handed". That is not hypothetical: on
    # begonia the array starts at 0x0c040000 and pointing at 0x0c080000 -- core
    # 2's, powered down -- passed the identity probe, took every write, read them
    # all back as zero and delivered nothing.
    for r in "redistributor search" \
             gic-init gic-ready irq-vectors-installed timer-start \
             "the timer interrupt is delivered" \
             "a spinning EL0 program is killed" "and the overrun was counted" \
             "still runs programs after a kill" "a normal program is NOT killed" \
             "live: selftest" "live: service calls are counted exactly" \
             "flush: once per returned service" "flush: services run with IRQs masked" \
             "flush: it runs inside the service" "live: the hook itself runs at EL1" \
             "live: the count restarts at each launch" \
             "live: the hook runs while a program spins" "live: it runs only over EL0 code" \
             "live: a spinner makes no service calls" "live: never with no program loaded"; do
        if grep -qa "PASS $r" "$PRE_LOG"; then
            echo "  PASS: preempt row '$r'"
        else
            echo "  FAIL: preempt row '$r'"; fail=1
        fi
    done
    # NO SPURIOUS INTERRUPTS. 1023 is the controller saying it had nothing to
    # give; a run full of them would mean the PPI is enabled and the timer is
    # not, and the tick rows could still pass on whatever else fired.
    if grep -qa "spurious 0" "$PRE_LOG"; then
        echo "  PASS: preempt row 'no spurious interrupts'"
    else
        echo "  FAIL: preempt saw spurious interrupts"; fail=1
    fi
    if ! grep -qa "PREEMPT OK" "$PRE_LOG"; then
        echo "  FAIL: the preemption witness did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the preemption witness did not compile"; fail=1
fi

# --- the handset fixture progs/obs.kr, RUN (phone-observe Task 6, review I2) -----
#
# The compile row above says obs.kr builds. This runs the real container at EL0
# through the real service path and checks what USER STOPs 3-5 depend on: quiet and
# spin make no service call during their burn, partial leaves its line open, tick
# polls the clock, flood writes 64-byte lines, and the exit values. Its own image,
# not part of arm64_preempt (a64emu replays that one on an instruction clock).
#
# THE FIXTURE IS GENERATED, so a DRIFT row first: regenerate it from progs/obs.kr
# and compare (line 2 is the regenerate command, which names the output path and is
# not part of the bytes). A stale fixture would make every behaviour row below prove
# a program that is no longer the one the handset runs.
OBSP_DECLARED=7
echo "=== the handset fixture obs.arx at EL0 ==="
OBSP_TMP="$(mktemp -d)"
if ARCH=arm64 SRC=progs/obs.kr OUT="$OBSP_TMP/fx.kr" PREFIX=OBS_PROG FN=obs_prog_build EXPECT=0 \
        "$DIR/tools/gen-svc-fixture.sh" >/dev/null 2>&1 \
   && diff <(sed 2d "$OBSP_TMP/fx.kr") <(sed 2d "$DIR/tests/fixtures/obs_prog_fixture.kr") >/dev/null; then
    echo "  PASS: obs fixture row 'obs-fixture-drift' (tests/fixtures/obs_prog_fixture.kr is progs/obs.kr's container)"
else
    echo "  FAIL: obs fixture row 'obs-fixture-drift': regenerate with the command in the fixture's header"; fail=1
fi
rm -rf "$OBSP_TMP"
OBSP_BIN="$DIR/a64_obsprog.img"
OBSP_LOG="$DIR/a64_obsprog.log"
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_obsprog.kr" -o "$OBSP_BIN" >/dev/null 2>&1; then
    rm -f "$OBSP_LOG"; : > "$OBSP_LOG"
    timeout 90 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 \
        -display none -serial "file:$OBSP_LOG" -monitor none -kernel "$OBSP_BIN" >/dev/null 2>&1 &
    OBSP_Q=$!
    for _ in $(seq 1 400); do
        grep -qa "OBSPROG DONE" "$OBSP_LOG" 2>/dev/null && break
        sleep 0.2
    done
    kill $OBSP_Q >/dev/null 2>&1; wait $OBSP_Q 2>/dev/null
    OBSP_N=0
    for r in obs-tick-lines obs-tick-svcs obs-quiet-silent-burn obs-partial-open \
             obs-spin-killed obs-flood-64 obs-usage; do
        OBSP_N=$((OBSP_N + 1))
        if grep -qa "^PASS $r\$" "$OBSP_LOG"; then
            echo "  PASS: obs fixture row '$r'"
        else
            echo "  FAIL: obs fixture row '$r'"; fail=1
        fi
    done
    # THE DECLARED COUNT, so a row added to the harness and not to this list (or the
    # reverse) fails here instead of going unchecked.
    OBSP_PASS="$(grep -ac "^PASS " "$OBSP_LOG")"
    if [ "$OBSP_N" -eq "$OBSP_DECLARED" ] && [ "$OBSP_PASS" -eq "$OBSP_DECLARED" ] \
       && ! grep -qa '^FAIL' "$OBSP_LOG" && grep -qa "OBSPROG OK" "$OBSP_LOG"; then
        echo "  PASS: the obs fixture harness printed exactly the $OBSP_DECLARED declared PASS rows"
    else
        echo "  FAIL: the obs fixture harness: declared $OBSP_DECLARED, listed $OBSP_N, passed $OBSP_PASS, or it did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the obs fixture harness did not compile"; fail=1
fi

# --- phone run: the /bin rule, the working directory, the mount generation ----
#
# begonia.kr runs only on the handset, so what is a DECISION rather than a device
# access was split into pure files (core/shpath.kr, core/cwd.kr) and is proven
# here over ArFS on a RAM disk: the /bin path rule, three per-session working
# directories validated against the ArFS mount generation (a stale directory is
# refused with 507, never silently re-rooted), and an EL0 program loaded relative
# to a directory. tools/mutate_phrun.sh names, for every row, the mutant that must
# turn it red.
PHR_DECLARED=45
echo "=== phone run: /bin, the working directory and the file loader ==="
PHR_BIN="$DIR/arm64_phrun.img"
PHR_LOG="$DIR/arm64_phrun.log"
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_phrun.kr" -o "$PHR_BIN" >/dev/null 2>&1; then
    rm -f "$PHR_LOG"; : > "$PHR_LOG"
    timeout 90 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 \
        -display none -serial "file:$PHR_LOG" -monitor none -kernel "$PHR_BIN" >/dev/null 2>&1 &
    PHR_Q=$!
    for _ in $(seq 1 400); do
        grep -qa "PHRUN DONE" "$PHR_LOG" 2>/dev/null && break
        sleep 0.2
    done
    kill $PHR_Q >/dev/null 2>&1; wait $PHR_Q 2>/dev/null
    PHR_N=0
    for r in shp-bare shp-slash shp-empty shp-cap shp-dots shp-label-basename shp-label-cap shp-hex-byte-ok shp-hex-byte-bad cwd-default-root cwd-cd-dir \
             cwd-cd-file-145 cwd-cd-missing cwd-slots-independent cwd-path cwd-path-depth-142 \
             cwd-stale-507 cwd-stale-mount cwd-root-no-stale load-relative \
             claim-forgets-kernel-blocks claim-resets-heap arena-reinit-after-overwrite arena-live-matches-walk arena-forged-free \
             load-no-buffer-506 load-buffer-freed load-module-283 \
             rmdir-empty-ok rmdir-nonempty-92 rmdir-root-91 rmdir-own-cwd-91 \
             rmdir-other-cwd-508 rmdir-other-ancestor-508 rmdir-other-stale-ok \
             rmdir-file-145 save-new-ok save-exists-64 save-dir-64 save-noparent \
             save-full-unlinks write-full-keeps-code flush-failure-counted \
             insmod-before-launch insmod-leaves-upload; do
        PHR_N=$((PHR_N + 1))
        if grep -qa "^PASS $r\$" "$PHR_LOG"; then
            echo "  PASS: phone-run row '$r'"
        else
            echo "  FAIL: phone-run row '$r'"; fail=1
        fi
    done
    # THE DECLARED COUNT, so a row added to the harness and not to this list (or the
    # reverse) fails here instead of going unchecked.
    PHR_PASS="$(grep -ac "^PASS " "$PHR_LOG")"
    if [ "$PHR_N" -eq "$PHR_DECLARED" ] && [ "$PHR_PASS" -eq "$PHR_DECLARED" ] \
       && ! grep -qa '^FAIL' "$PHR_LOG" && grep -qa "PHRUN OK" "$PHR_LOG"; then
        echo "  PASS: the phone-run harness printed exactly the $PHR_DECLARED declared PASS rows"
    else
        echo "  FAIL: the phone-run harness: declared $PHR_DECLARED, listed $PHR_N, passed $PHR_PASS, or it did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the phone-run harness did not compile"; fail=1
fi

# --- a program on another core, its services served here ----------------------
#
# On the handset the compiler runs on a Cortex-A76 while the boot core serves its
# console, file and memory calls. This is the gated half: EL0 programs on cores 1
# and 2 under QEMU with the MMU on, GICv3 and the timer running. See the header
# of tests/arm64_remote_prog.kr for what each row proves.
RP_BIN="$DIR/arm64_remote_prog.img"
RP_LOG="$DIR/arm64_remote_prog.log"
echo "=== a program on another core (forwarded services) ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_remote_prog.kr" -o "$RP_BIN" >/dev/null 2>&1; then
    rm -f "$RP_LOG"; : > "$RP_LOG"
    timeout 90 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -smp 3 -m 512 \
        -display none -serial "file:$RP_LOG" -monitor none -kernel "$RP_BIN" >/dev/null 2>&1 &
    RPQ=$!
    for _ in $(seq 1 400); do
        grep -qa "REMOTE DONE" "$RP_LOG" 2>/dev/null && break
        sleep 0.2
    done
    kill $RPQ 2>/dev/null; wait $RPQ 2>/dev/null
    for r in "core 1 started" "core 2 started" "core 1 arrived" "core 2 arrived" \
             "a program on core 1 exits with the console call's result" \
             "its console write and its allocation were forwarded" \
             "a fault on core 1 kills the program with the fault's exit code" \
             "the kernel on core 1 did not fault" \
             "core 1 runs a program again after one was killed" \
             "an executable page runs on core 1" \
             "the same page made non-executable is refused on core 1" \
             "the timer kept running here" \
             "this core's tick did not kill a program on core 2" \
             "and the program is still running there" \
             "live: a remote program's service calls are counted" \
             "live: the hook never runs for a program on another core" \
             "flush: never on the program's core"; do
        if grep -qaF "PASS $r" "$RP_LOG"; then echo "  PASS: remote: $r"
        else echo "  FAIL: remote: $r"; fail=1; fi
    done
    # THE PROGRAM'S CORE PRINTS NOTHING. Exactly two kill notices -- the two
    # programs killed, each printed by this core after its run -- and no fault report: the harness never asks
    # for one, so a report in the log was printed by the core running the program.
    rpk=$(grep -ac "program killed, kernel continues" "$RP_LOG")
    if [ "$rpk" = 2 ]; then echo "  PASS: remote: each kill notice is printed once, by the boot core"
    else echo "  FAIL: remote: kill notices printed $rpk times, want 2 (one per killed program)"; fail=1; fi
    if grep -qaF "*** EXCEPTION ***" "$RP_LOG"; then echo "  FAIL: remote: a fault report was printed by the program's core"; fail=1
    else echo "  PASS: remote: no fault report from the program's core"; fi
    if ! grep -qa "REMOTE OK" "$RP_LOG"; then echo "  FAIL: the remote-program witness did not finish clean"; fail=1; fi
else
    echo "  FAIL: tests/arm64_remote_prog.kr did not compile"; fail=1
fi

# --- EL0 isolation, with the MMU actually on ---------------------------------
#
# tests/arm64_svcprog.kr has run programs at EL0 since the SVC gate landed and
# every row passes -- with TRANSLATION OFF, where there are no access
# permissions at all. The privilege level was real and the isolation was zero.
# This witness turns the MMU on first and asks whether the separation exists.
EL0I_BIN="$DIR/a64_el0_iso.img"
EL0I_LOG="$DIR/a64_el0_iso.log"
echo "=== arm64 EL0 isolation ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/arm64_el0_isolation.kr" -o "$EL0I_BIN" >/dev/null 2>&1; then
    rm -f "$EL0I_LOG"; : > "$EL0I_LOG"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$EL0I_LOG" -monitor none -kernel "$EL0I_BIN" >/dev/null 2>&1 &
    for _ in $(seq 1 300); do
        grep -qa "EL0ISO DONE" "$EL0I_LOG" 2>/dev/null && break
        sleep 0.2
    done
    pkill -f "kernel $EL0I_BIN" >/dev/null 2>&1
    for r in "mmu-on (SCTLR.M)" refuse-device-block refuse-kernel-text \
             refuse-absurd-length \
             refusals-changed-nothing open-window window-block-0-open \
             beyond-window-closed kernel-text-closed \
             writer-exited-0x55 writer-store-landed \
             reader-did-NOT-reach-its-exit reader-killed-by-data-abort \
             kernel-survived-the-kill still-runs-programs-after-a-kill \
             text-is-read-only text-is-el0-executable text-is-el1-no-execute \
             read-only-text-still-executes write-to-own-text-refused \
             write-to-own-text-is-data-abort data-is-el0-no-execute \
             execute-own-data-refused execute-own-data-is-insn-abort \
             split-really-happened; do
        if grep -qa "PASS $r" "$EL0I_LOG"; then
            echo "  PASS: el0-iso row '$r'"
        else
            echo "  FAIL: el0-iso row '$r'"; fail=1
        fi
    done
    # THE KILL MUST BE A PERMISSION FAULT, not any old abort. A window that was
    # never opened would also stop the program -- with a TRANSLATION fault, and
    # every row above would still be green over an isolation that was really an
    # unmapped address.
    if grep -qa "permission fault" "$EL0I_LOG"; then
        echo "  PASS: el0-iso killed by a PERMISSION fault, not a missing mapping"
    else
        echo "  FAIL: el0-iso fault was not a permission fault"; fail=1
    fi
    # W^X IS ENFORCED AT THE 4 KiB LEVEL, and saying so costs one grep. A
    # "permission fault, level 2" is the 2 MiB window doing its job; W^X needs
    # level 3, and a run showing only level 2 would mean the split never happened
    # while every row above still passed on the window alone.
    if grep -qa "permission fault, level 3" "$EL0I_LOG"; then
        echo "  PASS: el0-iso W^X faults at level 3 (the 4 KiB page, not the block)"
    else
        echo "  FAIL: el0-iso never faulted at level 3 -- no 4 KiB split"; fail=1
    fi
    if ! grep -qa "EL0ISO OK" "$EL0I_LOG"; then
        echo "  FAIL: the EL0 isolation witness did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the EL0 isolation witness did not compile"; fail=1
fi

# --- the battery path's arithmetic ------------------------------------------
#
# boards/begonia/pwrap.kr had no test of any kind: it runs on one handset and
# was only ever checked by reading numbers off a USB console. That is how a
# stale AUXADC result register got reported as a live battery voltage -- the
# value was plausible and nothing could say the sample had not been taken.
#
# The conversion still needs the phone. The ENCODING does not, and the encoding
# is what silently rots when a register map is edited, so it is pinned here.
PWRAP_BIN="$DIR/a64_pwrap.img"
PWRAP_LOG="$DIR/a64_pwrap.log"
echo "=== arm64 PWRAP battery encoding ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_pwrap_witness.kr" -o "$PWRAP_BIN" >/dev/null 2>&1; then
    rm -f "$PWRAP_LOG"; : > "$PWRAP_LOG"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$PWRAP_LOG" -monitor none -kernel "$PWRAP_BIN" >/dev/null 2>&1 &
    for _ in $(seq 1 300); do
        grep -qa "PWRAP DONE" "$PWRAP_LOG" 2>/dev/null && break
        sleep 0.2
    done
    pkill -f "kernel $PWRAP_BIN" >/dev/null 2>&1
    for r in rqst-bit-ch0 rqst-bit-ch15 rqst-bit-ch16-refused \
             result-reg-ch0 result-reg-ch15 result-reg-ch16-refused \
             mv-full-scale mv-handset-sample pct-midpoint pct-at-empty \
             empty-burst-mean empty-burst-not-live empty-burst-spread \
             live-empty-beats-all live-busy-alone live-movement-alone \
             live-neither-is-stale selftest-aggregate; do
        if grep -qa "PASS $r " "$PWRAP_LOG"; then
            echo "  PASS: pwrap row '$r'"
        else
            echo "  FAIL: pwrap row '$r'"; fail=1
        fi
    done
    if ! grep -qa "PWRAP OK" "$PWRAP_LOG"; then
        echo "  FAIL: the PWRAP witness did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the PWRAP witness did not compile"; fail=1
fi

# --- phone observability: the pure halves ------------------------------------
#
# core/txpush.kr (and, as later tasks land, proglive and kimg) are pure: no device,
# no kernel, only arithmetic and function pointers. So the whole contract is proven
# here under QEMU rather than on the handset, and the handset only has to prove the
# real USB timing. The label list is DECLARED and the PASS count must equal its
# length, so a row that silently stops printing fails instead of vanishing.
OBS_BIN="$DIR/a64_obs.img"
OBS_LOG="$DIR/a64_obs.log"
echo "=== phone observability: pure halves (txpush, proglive, kimg) ==="
if "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_obs_witness.kr" -o "$OBS_BIN" >/dev/null 2>&1; then
    rm -f "$OBS_LOG"; : > "$OBS_LOG"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$OBS_LOG" -monitor none -kernel "$OBS_BIN" >/dev/null 2>&1 &
    OBS_QPID=$!
    for _ in $(seq 1 300); do
        grep -qa "OBS DONE" "$OBS_LOG" 2>/dev/null && break
        sleep 0.2
    done
    kill "$OBS_QPID" >/dev/null 2>&1; wait "$OBS_QPID" 2>/dev/null
    OBS_ROWS="txp-empty-no-call txp-empty-unlatches txp-reader-drains
              txp-no-reader-bounded txp-blocked-one-call txp-blocked-resumed
              txp-blocked-partial
              txr-restart-stays-latched txr-stuck-run-entered txr-latched-next-push-one-call
              txr-flood-bounded txr-reader-drains-pending
              txr-full-flush-healthy-host txr-latched-stays-uncounted
              txr-full-counts-while-latched
              live-not-due-before live-due-at-period live-not-twice
              live-next-from-now live-svc-change-resets-since
              live-svc-same-keeps-since live-period-zero-off live-fmt-exact
              live-fmt-tenths live-fmt-zero live-fmt-large live-fmt-cap
              kimg-equal-ok kimg-longer-ok kimg-short-refused kimg-zero-refused
              kimg-header-cut kimg-header-whole-ok kimg-offset-16 kimg-text-485 kimg-text-484
              txr-restart-loses-nothing txr-replay-then-delivers-all txr-replay-counted
              txr-replay-only-a-real-packet txr-inflight-only-is-pending
              txr-replay-run-counts-and-resets txr-new-session-ends-run
              txw-below-floor-is-wedge txw-at-floor-cannot-tell txw-attach-bytes-reset
              txw-poll-healthy-never-wedged txw-poll-restart-reaches-old-packet txw-poll-true-wedge-judged
              txw-slow-reader-never-wedged txw-second-restart-gets-grace
              txw-idle-active-asks-nothing txw-idle-resume-then-reinit txw-idle-active-restarts-ladder
              txw-idle-model-revived-without-a-host txw-idle-uncured-still-judged"
    obs_n=0
    for r in $OBS_ROWS; do
        obs_n=$((obs_n+1))
        if grep -qa "^PASS $r " "$OBS_LOG"; then
            echo "  PASS: obs row '$r'"
        else
            echo "  FAIL: obs row '$r'"; fail=1
        fi
    done
    if grep -qa "^FAIL " "$OBS_LOG"; then
        echo "  FAIL: the OBS witness printed a FAIL row"; fail=1
    fi
    obs_pass="$(grep -ac '^PASS ' "$OBS_LOG")"
    if [ "$obs_pass" -ne "$obs_n" ]; then
        echo "  FAIL: OBS printed $obs_pass PASS rows, the declared list has $obs_n"; fail=1
    else
        echo "  PASS: obs PASS count equals the declared list ($obs_n)"
    fi
    if ! grep -qa "^OBS OK" "$OBS_LOG"; then
        echo "  FAIL: the OBS witness did not finish clean"; fail=1
    fi
else
    echo "  FAIL: the OBS witness did not compile"; fail=1
fi

# --- a64emu against QEMU -------------------------------------------------------
#
# THESE COMPARISONS EXISTED AND NOTHING RAN THEM. tools/emu-vs-qemu.sh has been
# in the tree, passing when invoked by hand, and gated by nothing -- so four
# byte-for-byte agreements could have regressed silently, which is the same as
# not having them. A check that is not run is not a check.
#
# a64_ttbr1_witness IS THE UPPER HALF, which nothing in ApexRift uses: TTBR1_EL1
# is written nowhere and mmu_tcr_value() sets EPD1 on every image. It exists so
# a64emu's TTBR1 support is exercised rather than asserted, and it earns its
# place by being hard to satisfy -- the mapping is deliberately NOT identity, and
# T1SZ deliberately differs from T0SZ, because with either of those the same as
# the low half the mutations pass. Four are confirmed to kill it: EPD1 ignored,
# the upper half walked through TTBR0, T1SZ read from the T0SZ field, and the
# table index taken from the unmasked VA.
#
# a64_timer_witness IS THE INTERRUPT HALF, and it is why a64emu now has a GICv3
# and a generic timer at all. Building it found three bugs that no other fixture
# could reach: `msr daifclr` was decoded as a hint and silently discarded, so
# interrupts never unmasked; `eret` fell into the register-branch group with
# Rn = 31 and branched to address ZERO; and neither had ever been executed,
# because every exception the emulator could take parked in a reporter instead
# of returning. Four mutations of the new model are confirmed to kill it: TVAL
# held as storage rather than a view of CVAL, an eret that does not restore
# DAIF, delivery that ignores PSTATE.I, and a redistributor that never wakes.
#
# Its output is deliberately free of counts. QEMU counts wall-clock time and
# a64emu advances CNTVCT with instructions, so a printed tick count would differ
# on every run and fail a byte-for-byte comparison while both sides worked.
#
# a64_el0_witness IS THE ONE THAT PROVES PRIVILEGE. The exception-level support
# in a64emu -- banked SPs, SP_EL0, CurrentEL, SVC, and eret's level restore --
# was written with nothing exercising it, and tests/arm64_preempt.kr produced
# BYTE-IDENTICAL output before and after, because it hangs in an EL0 spin long
# before reaching a syscall. This fixture drops to EL0, executes one
# instruction, and svc's back; against an emulator without the work it halts on
# an undefined instruction, which was confirmed by running it against exactly
# that.
#
# a64_mmu_l3_witness IS THE ONE THAT CAN FAIL. The other four are identity-mapped,
# so they agreed with QEMU byte-for-byte even when a64emu performed NO address
# translation at all, and they still agree when its table index is masked to
# eight bits. That fixture builds a level 3 table and swaps two page entries
# whose indices differ in bit 8, so a wrong index, a dropped page offset, or a
# page descriptor mistaken for a table each break it. Three mutations of the
# walk were confirmed to kill it; the other four fixtures survive all three.
#
# The budgets are cut down because the witnesses park in `while 1 { }` after
# printing, so the timeouts are the entire cost of a comparison rather than
# anything the guests do. Cutting both sides short is safe precisely because the
# transcripts are compared against each other: output lost to a short budget
# shows up as a difference, never as a pass.
# arm64_preempt IS NOT A WITNESS, IT IS A WHOLE TEST, and it is the one this
# emulator was built toward. It discovers the interrupt controller through the
# DEVICE TREE -- the path the handset takes, because begonia's GIC is not at
# QEMU's address -- then takes timer interrupts, drops to EL0, and kills a
# spinning program. For a month it could not run here at all, and the recorded
# reason was "a64emu has no DTB support"; that was true and it was not the
# blocker. See tools/a64emu.kr's notes on EMU_RAM_SIZE and PIDR2 for what
# actually stopped it, and for why the symptom named the wrong thing twice.
#
# It needs a bigger budget than the witnesses: they print and park, this one
# runs programs to completion.
echo "=== a64emu vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    for f in a64emu_smoke a64_vec_witness a64_mmu_el1_witness a64_mmu_l3_witness a64_ttbr1_witness a64_pwrap_witness a64_timer_witness a64_el0_witness; do
        out="$(QEMU_SECS=12 EMU_STEPS=3000000 "$DIR/tools/emu-vs-qemu.sh" \
               "$DIR/tests/fixtures/$f.kr" 2>&1)"
        if printf '%s' "$out" | grep -q '^PASS:'; then
            echo "  PASS: $f agrees with qemu byte for byte"
        else
            echo "  FAIL: $f differs from qemu"; fail=1
            printf '%s\n' "$out" | sed 's/^/      /' | head -12
        fi
    done
    preout="$(QEMU_SECS=25 EMU_STEPS=800000000 "$DIR/tools/emu-vs-qemu.sh" \
              "$DIR/tests/arm64_preempt.kr" 2>&1)"
    if printf '%s' "$preout" | grep -q '^PASS:'; then
        echo "  PASS: arm64_preempt agrees with qemu byte for byte"
    else
        echo "  FAIL: arm64_preempt differs from qemu"; fail=1
        printf '%s\n' "$preout" | sed 's/^/      /' | head -14
    fi
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the comparison cannot run"; fail=1
fi


# --- a64emu: the acquire/release and exclusive instructions ----------------------
#
# A SEPARATE SECTION, NOT A TENTH ENTRY IN THE LOOP ABOVE. Those nine are this
# emulator's regression guard and are deliberately left exactly as they are.
#
# THE HOLE THIS CLOSES WAS FOUND BY AN IMAGE, NOT BY A ROW, which is the reason
# the row exists now. No arm64 fixture in this tree used an atomic, so a64emu
# having no load/store-exclusive family at all was invisible: under
# --machine=begonia the real handset image ran 121,577,789 instructions and
# halted on 0xc89ffe98 -- STLR X24, [X20], which KernRift emits for
# atomic_store. The same family carries LDAR, the LDAXR/STLXR retry loops behind
# atomic_add/sub/and/or/xor and atomic_cas, and the narrow STLRB/STLRH/LDARB/
# LDARH the volatile device accessors compile to.
#
# AND IT IS COMPARED AGAINST QEMU, because "a64emu no longer halts" would be
# satisfied by a decoder that skipped the instruction. What matters is that
# STLXR reports 0 on success and 1 on failure, that the read-modify-writes
# return the OLD value, and that the narrow forms touch exactly their own width
# and zero-extend -- and QEMU is an implementation nobody here wrote.
echo "=== a64emu atomics vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    atout="$(QEMU_SECS=12 EMU_STEPS=3000000 "$DIR/tools/emu-vs-qemu.sh" \
             "$DIR/tests/fixtures/a64_atomic_witness.kr" 2>&1)"
    if printf '%s' "$atout" | grep -q '^PASS:'; then
        echo "  PASS: the acquire/release and exclusive family agrees with qemu"
    else
        echo "  FAIL: a64emu's atomics differ from qemu"; fail=1
        printf '%s\n' "$atout" | sed 's/^/      /' | head -14
    fi
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the atomics comparison cannot run"; fail=1
fi

# --- the kernel's lock, on the architecture it is for -------------------------
#
# core/spin.kr is checked on the build host by tools/spin_check.kr, which is an
# x86_64 program -- tools/hostsys.kr carries x86_64 syscall numbers and says so.
# On arm64 `atomic_cas` is not one instruction but an LDAXR/STLXR retry loop, a
# different construction on a different memory model, so nothing in that gate
# has exercised the lowering the handset actually runs.
#
# COMPARED AGAINST QEMU, not merely run. A row that only said "it did not halt"
# would be satisfied by a decoder that skipped the instruction; what matters is
# that STLXR reports 0 on success, that the retry loop terminates, and that the
# lock's holder word survives a release -- and QEMU is an implementation nobody
# here wrote. Contention between real cores is still not tested by this and
# cannot be: that is `spin` on the handset, with `spin nolock` as its control.
echo "=== the lock on arm64, vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    spout="$(QEMU_SECS=12 EMU_STEPS=3000000 "$DIR/tools/emu-vs-qemu.sh" \
             "$DIR/tests/fixtures/a64_spin_witness.kr" 2>&1)"
    if printf '%s' "$spout" | grep -q '^PASS:'; then
        echo "  PASS: the lock and the atomics under it agree with qemu"
    else
        echo "  FAIL: a64emu and qemu disagree about core/spin.kr"; fail=1
        printf '%s\n' "$spout" | sed 's/^/      /' | head -14
    fi
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the lock comparison cannot run"; fail=1
fi

# AND THE LOCK'S WITNESS MUST ACTUALLY ASSERT SOMETHING, the same hole the run
# queue's row below closes and for the same reason: emu-vs-qemu.sh proves a64emu
# and QEMU produce the SAME transcript and never reads what it says. Delete every
# row from a64_spin_witness and both sides still agree -- on nothing -- and the
# comparison above stays green. This row was owed to the lock from the day it was
# written and is added now that the queue made the gap obvious.
echo "=== the lock's witness asserts what it claims ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    SPWW="$(mktemp -d)"
    if "$KRC" --asm-strict --freestanding --arch=arm64 --target=none --emit=image \
              --image-header --stack-top=0x40800000 --load-addr=0x40080000 \
              "$DIR/tests/fixtures/a64_spin_witness.kr" -o "$SPWW/img" >/dev/null 2>&1; then
        timeout 20 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 \
            -monitor none -display none -serial "file:$SPWW/out.txt" -kernel "$SPWW/img" \
            >/dev/null 2>&1
        # NOT `grep -c ... || echo 0`: grep -c prints 0 AND exits 1 when it matches
        # nothing, so the fallback makes the variable "0\n0" and the comparison
        # below fails on a correct run. The queue's row fell in exactly that.
        spn=$(grep -c '^PASS ' "$SPWW/out.txt" 2>/dev/null); spn=${spn:-0}
        spf=$(grep -c '^FAIL ' "$SPWW/out.txt" 2>/dev/null); spf=${spf:-0}
        # DONE as well as OK: a witness cut off by the timeout after its last PASS
        # would otherwise look complete.
        if [ "$spn" = "21" ] && [ "$spf" = "0" ] && grep -q '^SPIN OK$' "$SPWW/out.txt" \
           && grep -q '^SPIN DONE$' "$SPWW/out.txt"; then
            echo "  PASS: all 21 lock assertions ran on arm64 and passed"
        else
            echo "  FAIL: the lock's witness ($spn PASS rows want 21, $spf FAIL rows want 0)"; fail=1
            sed 's/^/      /' "$SPWW/out.txt" 2>/dev/null | head -8
        fi
    else
        echo "  FAIL: a64_spin_witness.kr did not compile for arm64"; fail=1
    fi
    rm -rf "$SPWW"
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the lock's witness cannot be judged"; fail=1
fi

# --- the run queue on arm64, vs qemu -------------------------------------------
#
# core/sched.kr is what core/spin.kr's header said was coming, and it has only
# ever EXECUTED on x86_64: tools/sched_check.kr is a host tool because
# tools/hostsys.kr carries x86_64 syscall numbers. Every lock acquisition inside
# the queue lowers to an LDAXR/STLXR retry loop on arm64 rather than a single x86
# LOCK CMPXCHG -- a different construction on a weaker memory model -- so a queue
# proved on x86_64 is a queue that has not been proved where it will run.
#
# THIS IS NOT THE HANDSET TEST EITHER. `sched` on the phone proves several cores
# really do pull from one queue, and cannot run anywhere else. This row runs on
# every gate with no hardware and is compared against QEMU byte for byte, so the
# arm64 lowering of everything the queue rests on is judged by an implementation
# nobody here wrote.
#
# MORE STEPS THAN THE LOCK ROW NEEDS. The witness drains 64 jobs and each claim
# scans 64 slots, so the instruction count is a couple of orders above
# a64_spin_witness's; 3000000 steps is not enough and the failure would read as a
# disagreement rather than as a truncated run.
echo "=== the run queue on arm64, vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    scout="$(QEMU_SECS=25 EMU_STEPS=200000000 "$DIR/tools/emu-vs-qemu.sh" \
             "$DIR/tests/fixtures/a64_sched_witness.kr" 2>&1)"
    if printf '%s' "$scout" | grep -q '^PASS:'; then
        echo "  PASS: the run queue and the atomics under it agree with qemu"
    else
        echo "  FAIL: a64emu and qemu disagree about core/sched.kr"; fail=1
        printf '%s\n' "$scout" | sed 's/^/      /' | head -14
    fi
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the queue comparison cannot run"; fail=1
fi

# AND THE WITNESS MUST ACTUALLY ASSERT SOMETHING, which the comparison above
# cannot tell you. emu-vs-qemu.sh proves a64emu and QEMU produce the SAME
# transcript; it does not read what the transcript says. Delete every row from the
# witness and both sides still agree -- on nothing -- and that row stays green.
# So this one runs the witness under QEMU alone and pins the count and the
# verdict. The same hole existed for a64_spin_witness and the row above closes it
# -- that one was owed to the lock from the day it was written, and only became
# obvious when this witness needed the same guard.
echo "=== the run queue's witness asserts what it claims ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    SCW="$(mktemp -d)"
    if "$KRC" --asm-strict --freestanding --arch=arm64 --target=none --emit=image \
              --image-header --stack-top=0x40800000 --load-addr=0x40080000 \
              "$DIR/tests/fixtures/a64_sched_witness.kr" -o "$SCW/img" >/dev/null 2>&1; then
        timeout 25 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 \
            -monitor none -display none -serial "file:$SCW/out.txt" -kernel "$SCW/img" \
            >/dev/null 2>&1
        # `grep -c ... || echo 0` IS A TRAP AND THIS ROW FELL IN IT. grep -c
        # prints "0" and ALSO exits 1 when it matches nothing, so the fallback
        # appends a second zero and the variable becomes "0\n0" -- which then
        # fails `[ "$scf" = "0" ]` and reported "0 FAIL rows want 0". Let grep's
        # own count stand and swallow only its exit status.
        scn=$(grep -c '^PASS ' "$SCW/out.txt" 2>/dev/null); scn=${scn:-0}
        scf=$(grep -c '^FAIL ' "$SCW/out.txt" 2>/dev/null); scf=${scf:-0}
        # DONE is required as well as OK: a witness cut off by the timeout after
        # its last PASS would otherwise look complete.
        if [ "$scn" = "52" ] && [ "$scf" = "0" ] && grep -q '^SCHED OK$' "$SCW/out.txt" \
           && grep -q '^SCHED DONE$' "$SCW/out.txt"; then
            echo "  PASS: all 52 run-queue assertions ran on arm64 and passed"
        else
            echo "  FAIL: the run-queue witness ($scn PASS rows want 52, $scf FAIL rows want 0)"; fail=1
            sed 's/^/      /' "$SCW/out.txt" 2>/dev/null | head -8
        fi
    else
        echo "  FAIL: a64_sched_witness.kr did not compile for arm64"; fail=1
    fi
    rm -rf "$SCW"
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the witness cannot be judged"; fail=1
fi

# --- per-device decision logging ------------------------------------------------
#
# THE PROPERTY THAT MAKES THE FEATURE USABLE is that turning it on changes
# nothing the guest can see. a64emu's whole worth rests on its stdout matching
# QEMU byte for byte; a log on that stream would have to be off during the only
# test that matters, which is the same as not having it. So it goes to stderr and
# this row requires stdout to be IDENTICAL with and without --devlog.
#
# AND IT MUST SAY SOMETHING. "Identical stdout" is satisfied perfectly by a flag
# that does nothing, so the log has to contain both kinds of decision: one the
# model ACCEPTED and one it DROPPED. The dropped one is the reason the feature
# exists -- a64_timer_witness configures the PL011's baud divisors and control
# register, this model implements only the data register, and every one of those
# writes disappears. Nothing inside the guest can tell that from hardware that
# accepted them, and QEMU will not tell you either.
echo "=== a64emu device logging ==="
KRC_E="$DIR/ci/.krc/kernrift/build/krc2"
[ -x "$KRC_E" ] || KRC_E="$DIR/../KernRift/build/krc2"
DW="$(mktemp -d)"
if "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header         --stack-top=0x40800000 --load-addr=0x40080000         "$DIR/tests/fixtures/a64_timer_witness.kr" -o "$DW/img" >/dev/null 2>&1    && "$KRC_E" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/a64emu.kr"         -o "$DW/emu" >/dev/null 2>&1; then
    "$DW/emu" "$DW/img" 0x40200000 3000000 >"$DW/plain.out" 2>"$DW/plain.err"
    "$DW/emu" --devlog "$DW/img" 0x40200000 3000000 >"$DW/log.out" 2>"$DW/log.err"
    if cmp -s "$DW/plain.out" "$DW/log.out"; then
        echo "  PASS: --devlog leaves the guest transcript byte-identical"
    else
        echo "  FAIL: --devlog changed the guest transcript"; fail=1
    fi
    nacc="$(grep -c 'DR: character emitted' "$DW/log.err" 2>/dev/null || true)"
    ndrop="$(grep -c 'IGNORED: only DR is modelled' "$DW/log.err" 2>/dev/null || true)"
    if [ "${nacc:-0}" -gt 0 ] && [ "${ndrop:-0}" -gt 0 ]; then
        echo "  PASS: the log names both accepted ($nacc) and dropped ($ndrop) device writes"
    else
        echo "  FAIL: the log has accepted=$nacc dropped=$ndrop -- it must show both"; fail=1
        head -5 "$DW/log.err" | sed 's/^/      /'
    fi
    # THE INTERRUPT REASONS, which are the "queued, dropped, and why" half.
    # "My timer interrupt never fires" has eight answers in emu_irq_why and they
    # send a reader to eight different places; a bare "not pending" makes the
    # emulator as unhelpful as the silicon. Both a NOT-YET reason and the
    # delivering state must appear, so a log that only ever prints one of them --
    # which is what a stuck reason code looks like -- fails.
    nque="$(grep -c 'queued: CVAL is in the future' "$DW/log.err" 2>/dev/null || true)"
    ndel="$(grep -c 'DELIVERABLE: every gate is open' "$DW/log.err" 2>/dev/null || true)"
    if [ "${nque:-0}" -gt 0 ] && [ "${ndel:-0}" -gt 0 ]; then
        echo "  PASS: the log names why an interrupt waits ($nque) and when it goes ($ndel)"
    else
        echo "  FAIL: interrupt reasons queued=$nque deliverable=$ndel -- both must appear"; fail=1
        grep '^\[irq\]' "$DW/log.err" | head -5 | sed 's/^/      /'
    fi

    # WITHOUT THE FLAG IT MUST BE SILENT, or the row above would pass on an
    # emulator that logs unconditionally -- which would break every comparison.
    if ! grep -qE '^\[(dev|irq)\]' "$DW/plain.err" 2>/dev/null; then
        echo "  PASS: no device log without the flag"
    else
        echo "  FAIL: a64emu logs devices even without --devlog"; fail=1
    fi
else
    echo "  FAIL: could not build a64emu or the timer witness for the device-log row"; fail=1
fi
rm -rf "$DW"

# --- a64emu --machine=begonia ---------------------------------------------------
#
# A SECOND MACHINE IN THE SAME EMULATOR, so an image can be run on the desktop
# before it is swapped onto a handset that has no console to explain itself with.
# The profile is the phone's window and the phone's clock; the stubs and the
# verdict come later.
#
# THE FIRST ROW HERE IS THE ONE PROTECTING EVERYTHING ABOVE. The nine QEMU
# comparisons are run with -m 512 and they are this emulator's only external
# evidence, so the default machine must stay exactly what it was: a 512 MiB
# window at 0x40000000, 62.5 MHz, and a device tree in x0. --machine=begonia
# moves all three, and a profile that leaked into the default would break every
# comparison in a way that reads as an emulator bug rather than as a flag.
#
# THE WINDOW IS 1 GiB BECAUSE OF THE FRAMEBUFFER, and the numbers come out of
# boards/begonia/board_begonia.kr rather than out of prose: BEGONIA_FB_BASE
# 0x7E605000 minus BEGONIA_FB_SCANOUT_OFFSET 0x269C50 is 0x7E39B3B0, and
# BEGONIA_VRAM 0x17E8000 bytes of paint end at 0x7FB833B0 -- outside the 512 MiB
# the comparisons use, inside 1 GiB.
#
# 13 MHz IS NOT COSMETIC. CNTVCT advances with instructions here, so CNTFRQ is
# the exchange rate between a timed wait in the guest and host seconds, and the
# boot path this profile exists to run is full of timed waits.
#
# dtb none IS A CLAIM ABOUT THE BOOT PROTOCOL. This handset's bootloader passes
# no tree -- boards/begonia harvests one out of the stock boot image instead --
# so the profile must hand the guest nothing and x0 must be zero. It is reported
# in the trailer because it is otherwise unobservable: the guest overwrites x0
# within a few instructions of entry.
echo "=== a64emu --machine=begonia ==="
MW="$(mktemp -d)"
# GATE STRUCTURAL INVARIANT: a row added to this section with no mutant behind
# it goes unnoticed by everything else here, because nothing else counts rows.
# So the section's own PASS count is asserted against a number declared below,
# and DRIFT -- one more or one fewer PASS line than expected -- fails on its
# own, whether the change was a row added without a mutant, a row silently
# dropped, or a row that stopped being reached. Captured via `tee` through a
# duplicated fd rather than a manual counter next to each row, because a
# manual counter is exactly the kind of bookkeeping a new row's author forgets
# in the same way they might forget a mutant.
BEGONIA_ROWS="$MW.rows"
: > "$BEGONIA_ROWS"
exec 5>&1
exec 1> >(tee -a "$BEGONIA_ROWS" >&5)
# THE PROCESS SUBSTITUTION ABOVE RUNS ASYNCHRONOUSLY, AND THAT IS A RACE, NOT
# A DETAIL. Closing fd 1 back to fd 5 below only signals EOF to `tee`; it does
# not wait for `tee` to have read and flushed the section's own output before
# `grep -c` below reads $BEGONIA_ROWS. Without this $! + wait, the row count
# is read while tee may still be mid-flush, and the failure is exactly the
# kind that looks like nothing is wrong: reproduced statistically, a synthetic
# of this same shape pinned to one CPU (`taskset -c 0`) miscounted in 383 of
# 400 runs, and the real section here miscounted in 6 of 120 -- silent on an
# idle multi-core host, which is why it went unnoticed the first time. `$!`
# right after the process substitution is `tee`'s own PID; waiting on it after
# the redirect is restored forces this shell to block until every byte is on
# disk, and the same adversarial run (`taskset -c 0`, 400 iterations) shows
# 0 miscounts with this fix in place.
BEGONIA_TEE_PID=$!
# Whether the per-block rows run at all is environment-dependent (the local
# phone-os-project checkout), so the expected count has two values, not one --
# still a declared number either way, never inferred from what happened to run.
PHONE_OS_DIR_PRECHECK="${APEX_PHONE_OS:-$DIR/../../phone-os-project}"
if [ -f "$DIR/build-phone/Image" ] && [ -d "$PHONE_OS_DIR_PRECHECK" ]; then
    BEGONIA_PASS_EXPECT=16
else
    BEGONIA_PASS_EXPECT=7
    # COUNTED, AND NAMED ON THE LAST LINE. Nine begonia-machine rows do not run
    # without the image, and the section used to end PASS with nothing on the
    # tally to say so -- the shape hardtest's PHONE_IMAGE_CAMPAIGNS fixed for the
    # campaign (krc-repin re-review R-3). A reader of the last line alone now
    # sees which kind of run this was.
    A64_SKIPPED="${A64_SKIPPED:-}${A64_SKIPPED:+; }9 begonia-machine rows (no build-phone/Image or phone-os-project)"
fi
if "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64emu_smoke.kr" -o "$MW/img" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_unmodelled_witness.kr" -o "$MW/unimg" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_beg_window_witness.kr" -o "$MW/bwimg" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/a64emu.kr" \
        -o "$MW/emu" >/dev/null 2>&1; then
    "$MW/emu" "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/virt.err"
    "$MW/emu" --machine=begonia "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/beg.err"
    if grep -q '^  machine virt  ram 0x40000000+0x20000000  cntfrq 62500000  dtb 0x48000000$' "$MW/virt.err"; then
        echo "  PASS: the default machine is still virt, 512 MiB, 62.5 MHz, with a tree"
    else
        echo "  FAIL: the default machine moved -- every qemu comparison runs against it"; fail=1
        grep '^  machine ' "$MW/virt.err" | sed 's/^/      /'
    fi
    if grep -q '^  machine begonia  ram 0x40000000+0x40000000  cntfrq 13000000  dtb none$' "$MW/beg.err"; then
        echo "  PASS: --machine=begonia is a 1 GiB window at 13 MHz with no device tree"
    else
        echo "  FAIL: the begonia profile is not the window, the clock or the tree it claims"; fail=1
        grep '^  machine ' "$MW/beg.err" | sed 's/^/      /'
    fi
    # AN UNKNOWN PROFILE IS REFUSED, NOT DEFAULTED. Falling back to virt would
    # run a phone image against QEMU's board and hand back a stopping point that
    # means nothing -- a typo would come back as a result. So it must exit 2 AND
    # it must not have run: a refusal that still emulated is a refusal in name.
    "$MW/emu" --machine=nosuch "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/bad.err"
    badrc=$?
    if [ $badrc -eq 2 ] && grep -q 'unknown --machine' "$MW/bad.err" && ! grep -q '^  machine ' "$MW/bad.err"; then
        echo "  PASS: an unknown --machine is refused and nothing is run"
    else
        echo "  FAIL: --machine=nosuch exited $badrc instead of refusing"; fail=1
        head -3 "$MW/bad.err" | sed 's/^/      /'
    fi
    # THE FLAG PASSED TWICE MUST LEAVE A PURE virt, NOT A HYBRID. Nothing above
    # exercises this: every other row here passes --machine once. It is exactly
    # where Task 4's wrapper would build a command line programmatically and get
    # it wrong -- `--machine=begonia --machine=virt` used to leave the run
    # LABELLED virt while the window, the GIC bases and (once this task widened
    # the profile) the GIC size all stayed begonia's, which is the hybrid the
    # `-m 512` comparison exists to rule out. The assertion is the SAME line as
    # "the default machine is still virt" above -- byte for byte -- because
    # that is the whole claim: selecting begonia and then virt must be
    # indistinguishable from never having selected begonia at all.
    "$MW/emu" --machine=begonia --machine=virt "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/toggle.err"
    if grep -q '^  machine virt  ram 0x40000000+0x20000000  cntfrq 62500000  dtb 0x48000000$' "$MW/toggle.err" \
       && grep -q '^  gic  gicd 0x08000000  gicr 0x080a0000  gicd-size 0x00010000$' "$MW/toggle.err"; then
        echo "  PASS: --machine=begonia --machine=virt restores a pure virt (window, GIC, clock)"
    else
        echo "  FAIL: --machine=begonia --machine=virt left a hybrid machine"; fail=1
        grep '^  machine \|^  gic ' "$MW/toggle.err" | sed 's/^/      /'
    fi
    # A MISSING FILE MUST SAY SO, NOT "IMAGE LARGER THAN 16 MiB". file_open
    # returns a negative errno (a huge u64) on failure, not 0 -- std/io.kr's
    # read_file already knew this. `if h == 0` never fired for a missing path,
    # so file_size(h) ran on a bogus handle and came back large enough to trip
    # the size guard instead: a missing-file problem wearing a size message.
    # PRE-EXISTING, NEWLY REACHABLE: `--machine begonia` (a space typo for
    # `--machine=begonia`, unrecognised as a flag) makes "--machine" itself
    # the positional image path -- a file that does not exist, reproduced
    # here exactly as it would happen by accident.
    "$MW/emu" --machine begonia "$MW/img" 0x40200000 3000000 >"$MW/typo.out" 2>"$MW/typo.err"
    typorc=$?
    if [ $typorc -eq 1 ] \
       && grep -q '^a64emu: cannot open --machine$' "$MW/typo.err" \
       && ! grep -q 'image larger than 16 MiB' "$MW/typo.err"; then
        echo "  PASS: a missing image (here, a --machine typo) says cannot open, not a size error"
    else
        echo "  FAIL: a missing image was misdiagnosed"; fail=1
        echo "      rc=$typorc"
        cat "$MW/typo.err" | sed 's/^/      /'
    fi
    # THE IMAGE BUFFER IS A STATIC AND THE PHONE IMAGE GREW INTO IT. a64emu reads
    # the whole image into one fixed array, so the profile stops working the day
    # build-phone/Image passes it -- silently, as "cannot open"-adjacent noise
    # rather than as the size problem it is.
    #
    # ONE LITERAL, NOT TWO TO KEEP IN SYNC BY HAND. This row used to also grep
    # the array's own declared size and fail on DRIFT if it disagreed with
    # EMU_IMG_MAX, because the array bracket was believed to accept only an
    # integer literal -- "KernRift's grammar is `"[" INT_LIT "]"`". That claim
    # was FALSE (a fix round's review compiled it: `static u8[EMU_IMG_MAX]
    # EMU_IMG` builds clean and byte-identical to the literal form), and
    # tools/a64emu.kr's array declaration now reads EMU_IMG_MAX directly. So
    # there is no second literal left to drift, and the agreement check this
    # comment used to describe is retired along with the row it motivated.
    #
    # LOCAL ONLY: build-phone/Image is produced by tools/build-begonia-boot.sh,
    # which needs a machine-local phone-os-project checkout for the stock boot
    # image and the touch firmware. CI has neither, so this skips loudly.
    #
    # THE CHECKOUT, NOT JUST THE FILE. build-phone/Image can outlive the tree
    # that built it -- delete or move phone-os-project and a stale Image is
    # still sitting there, so a file-only guard would keep running this row
    # against bytes nobody can reproduce or refresh. build-begonia-boot.sh's
    # own default (APEX_PHONE_OS, else a phone-os-project checkout two levels
    # above this repo) is reproduced here rather than imported, because this is
    # a bash gate and that default lives in Python; if the two ever disagree,
    # this comment is the place that would need to change.
    PHONE_OS_DIR="${APEX_PHONE_OS:-$DIR/../../phone-os-project}"
    IMGMAXCONST="$(sed -n 's/^const uint64 EMU_IMG_MAX = \([0-9]*\)$/\1/p' "$DIR/tools/a64emu.kr")"
    if [ -z "${IMGMAXCONST:-}" ]; then
        echo "  FAIL: could not read EMU_IMG_MAX out of tools/a64emu.kr"; fail=1
    elif [ -f "$DIR/build-phone/Image" ] && [ -d "$PHONE_OS_DIR" ]; then
        IMGSZ="$(stat -c %s "$DIR/build-phone/Image")"
        if [ "$IMGSZ" -le "$IMGMAXCONST" ]; then
            echo "  PASS: build-phone/Image ($IMGSZ B) fits a64emu's $IMGMAXCONST B buffer (EMU_IMG is sized from EMU_IMG_MAX directly)"
        else
            echo "  FAIL: build-phone/Image is $IMGSZ B and a64emu's buffer is $IMGMAXCONST B"; fail=1
        fi
        # THE POWER WRAPPER'S WACS2 HANDSHAKE IS ANSWERED, WHICH IS WHAT LETS
        # THE RUN LEAVE THE PMIC PROBE AT ALL. boards/begonia/pwrap.kr reads the
        # wrapper's state machine out of bits 18:16 of WACS2_RDATA, so a register
        # answering zero says IDLE for ever: pwrap_read16 waits 200,000 polls for
        # WFVLDCLR, gives up, and the next read does it again. Measured before
        # this block existed: 24 PMIC transactions in 200 M instructions.
        #
        # THE WITNESS IS THE VLDCLR WRITE, not the command. boards/begonia's
        # pwrap_read16 only reaches `pwrap_wr(PWRAP_WACS2_VLDCLR, 1)` AFTER
        # pwrap_wait_fsm(PWRAP_FSM_WFVLDCLR) has returned, so that line in the
        # log is the guest saying the handshake completed -- a command accepted
        # and a data register read prove nothing on their own.
        #
        # AND THE COUNT, because one completed transaction would satisfy the log
        # while a broken FSM still cost 200,000 polls for the next. Twenty in
        # forty thousand instructions is roughly thirty instructions per PMIC
        # register, which is the whole point of modelling this block.
        "$MW/emu" --devlog --machine=begonia "$DIR/build-phone/Image" 0x40080000 40000 \
            >/dev/null 2>"$MW/pwrap.err"
        PWR="$(sed -n 's/^  pwrap  pmic-r \([0-9]*\)  pmic-w .*$/\1/p' "$MW/pwrap.err")"
        if grep -q 'WACS2_CMD: PMIC read accepted; FSM -> WFVLDCLR' "$MW/pwrap.err" \
           && grep -q 'WACS2_RDATA: FSM in bits 18:16' "$MW/pwrap.err" \
           && grep -q 'WACS2_VLDCLR: valid cleared; FSM -> IDLE' "$MW/pwrap.err" \
           && [ -n "${PWR:-}" ] && [ "$PWR" -ge 20 ]; then
            echo "  PASS: the power wrapper answers the WACS2 handshake ($PWR PMIC reads in 40k steps)"
        else
            echo "  FAIL: the WACS2 handshake is not answered -- the PMIC probe still polls"; fail=1
            grep -E '^\[dev\] pwrap|^  pwrap ' "$MW/pwrap.err" | head -6 | sed 's/^/      /'
        fi
        # BLOCK 2: THE I2C BUS ANSWERS AT ONCE, AND WHAT IT ANSWERS IS "NOBODY
        # IS THERE". With the power wrapper answered, the next thing the boot
        # got stuck in was i2c5 at 0x11016000: 2,000,012 accesses, because
        # mtk_i2c.kr polls I2C_INTR_STAT `while spins < 2000000` and a status
        # register reading zero sets neither TRANSAC_COMP nor ACKERR -- so the
        # guest cannot tell "nobody answered" from "not finished yet".
        #
        # THE ROW IS ABOUT THE POLL COUNT, because a model that completed the
        # transfer expensively would satisfy every grep here. One start against
        # one status poll is the property; the bound is four per transfer so a
        # reordering of the driver's own acknowledge does not read as a
        # regression.
        #
        # AND ABOUT THE VALUE 2, which is I2C_ACKERR. Answering TRANSAC_COMP
        # instead would also terminate cheaply and would be a LIE: mt6360's own
        # test is that DEV_INFO's top nibble is 5, so a completed transfer with
        # an empty FIFO reports a chip that answered with a bad signature rather
        # than no chip at all.
        "$MW/emu" --devlog --machine=begonia "$DIR/build-phone/Image" 0x40080000 600000 \
            >/dev/null 2>"$MW/i2c.err"
        I2CS="$(sed -n 's/^  i2c  starts \([0-9]*\)  polls .*$/\1/p' "$MW/i2c.err")"
        I2CP="$(sed -n 's/^  i2c  starts [0-9]*  polls \([0-9]*\)  other .*$/\1/p' "$MW/i2c.err")"
        if grep -q 'I2C_START: transaction runs at once and NACKs' "$MW/i2c.err" \
           && grep -q 'i2c +0x0000000c R 0x00000002' "$MW/i2c.err" \
           && [ -n "${I2CS:-}" ] && [ "$I2CS" -ge 1 ] \
           && [ -n "${I2CP:-}" ] && [ "$I2CP" -le $(( 4 * I2CS )) ]; then
            echo "  PASS: the i2c bus NACKs at once ($I2CS transfer, $I2CP status poll)"
        else
            echo "  FAIL: the i2c transfer does not NACK at once -- the bus still spins"; fail=1
            grep -E '^\[dev\] i2c|^  i2c ' "$MW/i2c.err" | head -6 | sed 's/^/      /'
        fi
        # BLOCK 4: THE WATCHDOG, WHICH COSTS NOTHING AND IS MODELLED ANYWAY.
        # Zero already terminated here -- the boot touches TOPRGU eight times in
        # a whole run and never waits on it -- so this block is not about speed.
        # It is about the log being able to say WHICH of those eight accesses
        # armed a watchdog, which pet it, and which read a reset source, instead
        # of calling all eight "block not modelled".
        #
        # AND IT IS FALSIFIABLE, which is why it gets a row rather than a
        # comment. Three of the model's decisions change what the guest does:
        # MODE's 0x22 key (board_begonia.kr: "a write without 0x22 in the top
        # byte is ignored, so a disable that forgets it silently leaves the
        # watchdog armed"), RESTART's 0x1971 pet key, and -- the interesting one
        # -- NONRST starting COLD AND UNTAGGED. begonia_boot_attempts() reads
        # that register and treats an untagged value as zero; a model that
        # STARTED tagged 3 would send the boot down the "three failed boots,
        # stop trying" path, which disables the watchdog and marks the PMIC for
        # fastboot. So `arm 1` is a statement that the profile presents a COLD
        # machine, not just that a register exists. The register is no longer
        # DROPPED on write, though (see the dedicated read-after-write probe in
        # a64_unmodelled_witness.kr below): within this one boot it now behaves
        # like ordinary memory, which is what stops the emulated machine from
        # disagreeing with itself about how many boots it has seen.
        "$MW/emu" --devlog --machine=begonia "$DIR/build-phone/Image" 0x40080000 1000000 \
            >/dev/null 2>"$MW/wdt.err"
        if grep -q 'NONRST: cold at boot; read-after-write honoured within this run' "$MW/wdt.err" \
           && grep -q 'NONRST: stored -- cold at the next boot, honoured within this one' "$MW/wdt.err" \
           && grep -q 'MODE: watchdog ARMED' "$MW/wdt.err" \
           && grep -q 'RESTART: pet' "$MW/wdt.err" \
           && grep -q '^  toprgu  arm 1  disable 0  pet 1  other 0$' "$MW/wdt.err"; then
            echo "  PASS: the watchdog is armed and pet on a cold machine, and the log says so"
        else
            echo "  FAIL: the watchdog block is not named, or the boot took the failed-boot path"; fail=1
            grep -E '^\[dev\] toprgu|^  toprgu ' "$MW/wdt.err" | head -8 | sed 's/^/      /'
        fi
        # BLOCK 5: THE TOUCH PROBE, WHICH IS FOUR ADDRESS RANGES AND ONE
        # SEQUENCE. boards/begonia/nvt.kr's nvt_probe() ungates SPI5's clock in
        # INFRACFG_AO at 0x10001000, biases GPIO 1 in the iocfg block at
        # 0x11F20000, muxes four pins through the pin controller at 0x10005000,
        # and then talks to SPI5 at 0x11019000. Naming two of the four would
        # leave the log calling the others "block not modelled" in the middle of
        # a sequence whose whole interest is its order.
        #
        # THE BUDGET IS 130 MILLION BECAUSE THAT IS WHERE THE PROBE IS. The boot
        # spends about a hundred million instructions before it, and this row
        # costs the seven seconds that takes -- which is also the first honest
        # measurement of what a pre-flight will cost a swap.
        #
        # THE POLL COUNT IS AN ASSERTION THAT THE MODEL DOES NOT INVENT A CHIP.
        # There is no NT36672A here, so SPI_STATUS0's done bit must never set
        # and spi_wait_done must give up after its 200 ms. A model that
        # completed the transfer would hand nvt_read_chip_id six zero bytes, and
        # nvt_id_plausible reads all-zero as "MISO is not muxed" -- a specific
        # wrong statement about the wiring instead of the true one, that nothing
        # answered. So a LOW poll count is the failure here, not the success.
        #
        # ONE 130 M RUN SERVES TWO ROWS. The GIC row below reads the same
        # capture: by 130 million instructions the boot has probed the
        # controller and taken hundreds of timer interrupts, so asking for it
        # separately would cost another seven seconds to learn nothing new.
        "$MW/emu" --machine=begonia "$DIR/build-phone/Image" 0x40080000 130000000 \
            >/dev/null 2>"$MW/deep.err"
        # READ AND WRITE, SEPARATELY. A single combined counter per block
        # cannot tell a dispatch that lost its READ half from one that lost
        # its WRITE half -- the other direction keeps the counter moving
        # either way. That is how three mutants (P1-P3) survived the first
        # version of this row, and the fix was to check both directions here
        # rather than to make the mutants remove both (Task 2 review Minor 6).
        TACT="$(sed -n 's/^  touch  spi-act \([0-9]*\)  spi-poll .*$/\1/p' "$MW/deep.err")"
        TPOLL="$(sed -n 's/^  touch  spi-act [0-9]*  spi-poll \([0-9]*\)  pio-r .*$/\1/p' "$MW/deep.err")"
        TPIOR="$(sed -n 's/^  touch  .*  pio-r \([0-9]*\)  pio-w .*$/\1/p' "$MW/deep.err")"
        TPIOW="$(sed -n 's/^  touch  .*  pio-w \([0-9]*\)  iocfg-r .*$/\1/p' "$MW/deep.err")"
        TIOCR="$(sed -n 's/^  touch  .*  iocfg-r \([0-9]*\)  iocfg-w .*$/\1/p' "$MW/deep.err")"
        TIOCW="$(sed -n 's/^  touch  .*  iocfg-w \([0-9]*\)  cg-r .*$/\1/p' "$MW/deep.err")"
        TCGR="$(sed -n 's/^  touch  .*  cg-r \([0-9]*\)  cg-w .*$/\1/p' "$MW/deep.err")"
        TCGW="$(sed -n 's/^  touch  .*  cg-w \([0-9]*\)$/\1/p' "$MW/deep.err")"
        if [ -n "${TACT:-}" ] && [ "$TACT" -ge 1 ] \
           && [ -n "${TPOLL:-}" ] && [ "$TPOLL" -ge 1000 ] \
           && [ -n "${TPIOR:-}" ] && [ "$TPIOR" -ge 1 ] \
           && [ -n "${TPIOW:-}" ] && [ "$TPIOW" -ge 1 ] \
           && [ -n "${TIOCR:-}" ] && [ "$TIOCR" -ge 1 ] \
           && [ -n "${TIOCW:-}" ] && [ "$TIOCW" -ge 1 ] \
           && [ -n "${TCGR:-}" ] && [ "$TCGR" -ge 1 ] \
           && [ -n "${TCGW:-}" ] && [ "$TCGW" -ge 1 ]; then
            echo "  PASS: the touch probe reaches all four blocks and times out ($TACT transfers, $TPOLL polls)"
        else
            echo "  FAIL: the touch probe did not reach its four blocks (both directions), or a transfer completed"; fail=1
            grep -E '^  touch |^  unmodelled ' "$MW/deep.err" | sed 's/^/      /'
        fi
        # BLOCK 7: THE USB CONTROLLER, THE LAST BLOCK THIS BOOT PATH TOUCHES.
        # boards/begonia/mtu3.kr's mtu3_wait_bit0 polls a status bit `while i <
        # MTU3_SETTLE_CAP`, which is 2,000,000, twice per bring-up, and the boot
        # re-runs the bring-up while it waits for a host. Measured before this
        # block: 30,275,450 reads of the ippc window in a 1,000,000,000
        # instruction run.
        #
        # THE TWO NUMBERS SAY OPPOSITE THINGS ON PURPOSE. sts-poll must be SMALL:
        # the power-up handshake has to finish, or nothing downstream of it
        # happens. host-poll must be LARGE: MAC_COMMON_INTR is "the bits a host
        # causes", nothing here causes any of them, and a model that answered
        # otherwise would invent a host and send the boot down a path no swap
        # onto an unplugged phone takes.
        #
        # 100,000 RATHER THAN 1, AND THE NUMBER IS MEASURED. The no-host wait is
        # BEG_NOHOST_SECS of emulated time and the guest polls this register
        # through all of it, so a clean run is still waiting when the budget
        # ends: 459,948 polls in 130 M instructions. A model that answers
        # CI_RESET|CI_CONN (mtu3.kr's bits 2 and 4) lets the guest leave the
        # wait, and the count collapses to 8,096 -- which is why a bound of 1
        # would not have caught it, and did not.
        #
        # AND THE THIRD NUMBER IS THE TASK'S OWN RESULT. With this block
        # modelled, every device address this boot touches is answered by name:
        # the unmodelled count over the same run is ONE, the redistributor frame
        # at 0x0c08ffe8 that begonia.kr probes by hand and prints. A bound of
        # four rather than an equality, so that a board that adds a diagnostic
        # read does not fail a row about the USB controller.
        MU="$(grep '^  mtu3  ippc ' "$MW/deep.err")"
        MSTS="$(sed -n 's/^  mtu3  ippc [0-9]*  sts-poll \([0-9]*\)  mac .*$/\1/p' "$MW/deep.err")"
        MIPPC="$(sed -n 's/^  mtu3  ippc \([0-9]*\)  sts-poll .*$/\1/p' "$MW/deep.err")"
        MHOST="$(sed -n 's/^  mtu3  .*  host-poll \([0-9]*\)  phy .*$/\1/p' "$MW/deep.err")"
        MUNM="$(sed -n 's/^  unmodelled  r \([0-9]*\)  w .*$/\1/p' "$MW/deep.err")"
        if [ -n "${MIPPC:-}" ] && [ "$MIPPC" -ge 1 ] \
           && [ -n "${MSTS:-}" ] && [ "$MSTS" -le 20 ] \
           && [ -n "${MHOST:-}" ] && [ "$MHOST" -ge 100000 ] \
           && [ -n "${MUNM:-}" ] && [ "$MUNM" -le 4 ]; then
            echo "  PASS: USB powers up in $MSTS polls, finds no host in $MHOST, and $MUNM access is left unmodelled"
        else
            echo "  FAIL: the USB power-up did not settle, or a host was invented, or a block is unmodelled"; fail=1
            echo "      ${MU:-no mtu3 line}"
            grep '^  unmodelled ' "$MW/deep.err" | sed 's/^/      /'
        fi
        # BLOCK 6: THE GIC, WHICH IS A RE-BASE AND NOT A NEW DEVICE. a64emu has
        # modelled a GICv3 since the preemption work; begonia's is at different
        # addresses, and that is the whole difference the guest can see.
        # boards/begonia/begonia.kr names both and names them twice over -- once
        # as the fallback for when LK's device tree turns out not to be there
        # (which on this handset it never is), and once in a comment that cost a
        # working configuration: "0x0c040000, NOT 0x0c080000."
        #
        # THE ASSERTION IS THAT INTERRUPTS ARRIVE, not that a register answered.
        # `irqs` in the trailer is the end of a long chain: GICD's PIDR2 said
        # GICv3, GICR_TYPER's affinity word matched this core, the
        # redistributor woke, the vectors installed, the timer started and the
        # controller forwarded. Any link broken and the count is zero -- which
        # is what the profile reported before this block, and what the handset
        # reported for a month while pointing at core 2's frame.
        GICLINE="$(grep '^  gic  gicd ' "$MW/deep.err" | head -1)"
        GIRQ="$(sed -n 's/^  el .*  irqs \([0-9]*\)  svcs .*$/\1/p' "$MW/deep.err")"
        if [ "$GICLINE" = "  gic  gicd 0x0c000000  gicr 0x0c040000  gicd-size 0x00040000" ] \
           && [ -n "${GIRQ:-}" ] && [ "$GIRQ" -gt 0 ]; then
            echo "  PASS: the GICv3 is found at begonia's addresses and delivers ($GIRQ interrupts)"
        else
            echo "  FAIL: the GIC is not re-based, or nothing was delivered"; fail=1
            echo "      ${GICLINE:-no gic line}  irqs=${GIRQ:-none}"
        fi

        # --- THE ROW THE EMULATOR PLAN OWED: THE GUEST REACHES ITS SHELL ------
        #
        # Nothing in this gate asserted the headline fact the begonia profile
        # exists to establish. The deepest row above runs 130,000,000 steps;
        # `KX SHELL` lands past 550,000,000, so a regression in any of the seven
        # blocks between them would lose the result with every other row still
        # green. The plan says so in as many words -- "TASK 3 OWES THIS ROW" --
        # and it could not be written until the handoff-log reader existed.
        #
        # THE TAG IS COMPARED AS A u64, NOT GREPPED AS TEXT. store64 writes the
        # characters reversed, so "KX SHELL" appears nowhere in the guest's
        # memory as a byte string; 0x4B58205348454C4C is the value.
        #
        # IT COSTS ABOUT A MINUTE, and that is the price of the only row that
        # proves bring-up completes. 550,959,202 steps in 56 s when measured.
        # Local-only for the same reason as the block it sits in: CI has no
        # phone-os-project checkout and so no Image to run.
        "$MW/emu" --machine=begonia --until-hlog=0x4B58205348454C4C \
            "$DIR/build-phone/Image" 0x40080000 700000000 \
            >/dev/null 2>"$MW/shell.err"
        SHRC=$?
        if grep -q 'handoff tag reached' "$MW/shell.err" \
           && grep -q '0x4b58205348454c4c  FOUND' "$MW/shell.err" \
           && [ "$SHRC" = 0 ]; then
            SHSTEPS="$(sed -n 's/^  steps \([0-9]*\)$/\1/p' "$MW/shell.err" | head -1)"
            SHTAGS="$(sed -n 's/^  hlog  \([0-9]*\) tags$/\1/p' "$MW/shell.err")"
            echo "  PASS: the begonia image boots to KX SHELL under a64emu ($SHSTEPS steps, $SHTAGS tags)"
        else
            echo "  FAIL: the begonia image did not reach KX SHELL under a64emu (exit $SHRC)"; fail=1
            grep -E '^--- a64emu|^  want|^  hlog ' "$MW/shell.err" | sed 's/^/      /'
        fi

        # AND A TRUNCATED IMAGE MUST NOT REACH IT. Without this the row above
        # could pass on a reader that answered FOUND for anything -- the tag is
        # read out of guest memory, and a reader that mistook a stale page, or
        # ignored the magic, would say yes to an image that never got there.
        # Two megabytes: past the header, nowhere near bring-up.
        head -c 2000000 "$DIR/build-phone/Image" > "$MW/trunc.img"
        "$MW/emu" --machine=begonia --until-hlog=0x4B58205348454C4C \
            "$MW/trunc.img" 0x40080000 40000000 >/dev/null 2>"$MW/trunc.err"
        if grep -q '0x4b58205348454c4c  NOT FOUND' "$MW/trunc.err" \
           && ! grep -q 'handoff tag reached' "$MW/trunc.err"; then
            echo "  PASS: a truncated begonia image does not reach KX SHELL"
        else
            echo "  FAIL: a truncated image was reported as reaching KX SHELL"; fail=1
            grep -E '^--- a64emu|^  want' "$MW/trunc.err" | sed 's/^/      /'
        fi
    else
        if [ ! -f "$DIR/build-phone/Image" ]; then
            echo "  SKIP: build-phone/Image is absent (no phone-os-project checkout)"
        else
            echo "  SKIP: build-phone/Image exists but $PHONE_OS_DIR does not -- a stale file, not a checkout"
        fi
        echo "        so the image-fits and per-block rows did not run."
    fi
    # AN UNMODELLED BLOCK MUST ANSWER, NOT HALT -- AND ONLY UNDER THIS PROFILE.
    # Halting at the first address the model does not know is right for a
    # fixture built for this emulator's own machine: every address such an image
    # touches is one somebody meant to model, so an access to anything else is a
    # bug and stopping on it is the diagnosis. It is the wrong answer for a
    # phone, which touches MediaTek blocks this file will never model.
    #
    # THE WITNESS IS A FIXTURE, NOT THE REAL IMAGE, and it used to be the real
    # image. That row asserted the boot MET something unmodelled inside a step
    # budget, and it got weaker with every block this task modelled -- it went
    # red when the watchdog was named, not because the rule broke but because
    # the boot stopped meeting an unmodelled block in a million instructions. A
    # row that fails for the right reason and reads as the wrong one is worse
    # than no row. 0x13000000 is the Mali GPU: nothing models it and nothing
    # will.
    #
    # BOTH SIDES, because "answers zero" alone would be satisfied by an emulator
    # that answered zero everywhere and had lost its abort path entirely.
    #
    # THE FIXTURE'S OWN STDOUT IS NO LONGER EVIDENCE UNDER begonia, AND THAT IS
    # A SECOND THING THIS ROW NOW PROVES. This witness prints its progress
    # through std/uart_pl011.kr, which drives the SAME 0x09000000 PL011 virt
    # models -- and emu_in_uart used to answer it under EVERY profile, begonia
    # included, because nothing gated it by machine. That meant an image built
    # for the wrong board that happened to write character data to virt's UART
    # got a WORKING CONSOLE under the phone profile instead of the "block not
    # modelled" every other address gets -- looking alive when it should not.
    # Fixed by gating emu_in_uart to virt only, and the fixture's own printed
    # lines are the casualty: under begonia they now take the exact same
    # DROPPED/ZERO path as the deliberate Mali GPU touches, so "UNMODELLED
    # survived" never reaches stdout there -- which is why the unmodelled
    # COUNT, not stdout text, is this row's evidence for begonia now. Measured
    # before this fix: 1 read, 1 write (the Mali touches alone). After: 92 of
    # each, because every polled status read and printed byte joins them. The
    # bound is 50 -- comfortably above what Mali alone could ever produce and
    # comfortably below the measured 92, so a partial regression still trips it.
    "$MW/emu" --devlog --machine=begonia "$MW/unimg" 0x40200000 200000 \
        >"$MW/un.out" 2>"$MW/un.err"
    unrc=$?
    "$MW/emu" "$MW/unimg" 0x40200000 200000 >"$MW/unv.out" 2>"$MW/unv.err"
    unvrc=$?
    UNMR="$(sed -n 's/^  unmodelled  r \([0-9]*\)  w .*$/\1/p' "$MW/un.err")"
    UNMW="$(sed -n 's/^  unmodelled  r [0-9]*  w \([0-9]*\)$/\1/p' "$MW/un.err")"
    if [ $unrc -eq 0 ] \
       && grep -q 'DROPPED: block not modelled by --machine=begonia' "$MW/un.err" \
       && grep -q 'ZERO: block not modelled by --machine=begonia' "$MW/un.err" \
       && grep -q '^\[dev\] gicd +0x00010000 R 0x00000000 -> ZERO: register not modelled$' "$MW/un.err" \
       && grep -q '^\[dev\] toprgu +0x00000020 W 0xa5000005 -> NONRST: stored -- cold at the next boot, honoured within this one$' "$MW/un.err" \
       && grep -q '^\[dev\] toprgu +0x00000020 R 0xa5000005 -> NONRST: cold at boot; read-after-write honoured within this run$' "$MW/un.err" \
       && [ -n "${UNMR:-}" ] && [ "$UNMR" -ge 50 ] \
       && [ -n "${UNMW:-}" ] && [ "$UNMW" -ge 50 ] \
       && [ $unvrc -ne 0 ] \
       && grep -q 'access outside RAM and outside any device' "$MW/unv.err" \
       && grep -q '^UNMODELLED witness start$' "$MW/unv.out" \
       && ! grep -q '^UNMODELLED survived$' "$MW/unv.out"; then
        echo "  PASS: an unmodelled block answers zero under begonia ($UNMR r / $UNMW w, uart included) and aborts under virt"
    else
        fail=1
        # DISTINGUISHABLE MESSAGES, NOT ONE SHARED ONE. This row bundles
        # several independent probes (the generic unmodelled path, the GICD
        # gap, NONRST's read-after-write, the uart leak, virt's own abort)
        # behind a single PASS line to avoid a whole extra fixture build per
        # probe -- but a single shared FAIL message meant the mutation
        # campaign could not tell WHICH assertion a mutant actually broke:
        # T2, T3 and W2 all matched the same substring, so a future edit that
        # made one of them vacuous would still report "killed" via whichever
        # other condition still failed. Each cause below gets its own text.
        if [ $unrc -ne 0 ]; then
            REASON="begonia's own run did not complete cleanly (rc=$unrc) -- an unmodelled access must answer zero, not fault"
        elif ! grep -q '^\[dev\] gicd +0x00010000 R 0x00000000 -> ZERO: register not modelled$' "$MW/un.err"; then
            REASON="begonia's GICD gap (0x0c010000) fell back to the generic unmodelled path instead of its own 0x40000 span"
        elif ! grep -q '^\[dev\] toprgu +0x00000020 W 0xa5000005 -> NONRST: stored -- cold at the next boot, honoured within this one$' "$MW/un.err" \
           || ! grep -q '^\[dev\] toprgu +0x00000020 R 0xa5000005 -> NONRST: cold at boot; read-after-write honoured within this run$' "$MW/un.err"; then
            REASON="NONRST dropped the write again -- the emulated machine disagreed with itself within one run"
        elif [ -z "${UNMR:-}" ] || [ "$UNMR" -lt 50 ] || [ -z "${UNMW:-}" ] || [ "$UNMW" -lt 50 ]; then
            REASON="virt's PL011 answered under begonia again -- the unmodelled r/w counts collapsed toward the Mali-only ~2 (r=${UNMR:-none} w=${UNMW:-none})"
        elif [ $unvrc -eq 0 ] \
           || ! grep -q 'access outside RAM and outside any device' "$MW/unv.err" \
           || ! grep -q '^UNMODELLED witness start$' "$MW/unv.out" \
           || grep -q '^UNMODELLED survived$' "$MW/unv.out"; then
            REASON="virt did not abort on the unmodelled access the way it must"
        else
            REASON="the profile did not carry on past an unmodelled block"
        fi
        echo "  FAIL: $REASON"
        echo "      begonia rc=$unrc unmodelled r=${UNMR:-none} w=${UNMW:-none}  virt rc=$unvrc"
        tail -2 "$MW/un.out" | sed 's/^/      beg: /'
        tail -2 "$MW/unv.out" | sed 's/^/      virt: /'
    fi
    # THE 1 GiB WINDOW, PROVEN BY A LOAD, NOT TRUSTED FROM THE TRAILER STRING
    # OR FROM AN EXIT CODE ALONE. "ram 0x40000000+0x40000000" is a printed
    # number; EMU_RAM_SIZE actually being that big -- so the framebuffer's own
    # last byte does not fault -- is a different claim, and until this row
    # existed only a hand-run of a64emu had ever checked it.
    #
    # bwrc -eq 0 BY ITSELF IS NOT EVIDENCE, and a review of this row proved it
    # two ways: a build with the begonia branch's window swapped for virt's
    # still exits rc 0 (measured), and the committed campaign's own M1 mutant
    # (the window stays 512 MiB) left this exact check green while being
    # credited to a different row. The reason is architectural, not a bug in
    # this row alone: under --machine=begonia an access outside RAM and
    # outside every modelled device is UNMODELLED, not a fault -- it answers
    # zero and the run carries on, by design, so a shrunken window at
    # 0x7FB833A8 produces a quiet zero-answer instead of the abort that would
    # make bwrc nonzero. The devlog is what actually tells the two apart: run
    # with --devlog and assert there is no "none +0x7fb833a8" line, which is
    # what the unmodelled path logs when it catches this address. Verified
    # directly: under the shrunk-window build, --devlog shows exactly
    # "[dev] none +0x7fb833a8 W ... -> DROPPED: block not modelled by
    # --machine=begonia" followed by the R line; under the real 1 GiB window
    # neither line appears, because the address is ordinary RAM and never
    # reaches the unmodelled dispatch at all.
    "$MW/emu" --devlog --machine=begonia "$MW/bwimg" 0x40200000 200000 >/dev/null 2>"$MW/bw.err"
    bwrc=$?
    "$MW/emu" "$MW/bwimg" 0x40200000 200000 >"$MW/bwv.out" 2>"$MW/bwv.err"
    bwvrc=$?
    if [ $bwrc -eq 0 ] \
       && [ $bwvrc -ne 0 ] \
       && grep -q '^BEG WINDOW witness start$' "$MW/bwv.out" \
       && grep -q 'access outside RAM and outside any device' "$MW/bwv.err" \
       && ! grep -q '^BEG WINDOW survived$' "$MW/bwv.out" \
       && ! grep -q 'none +0x7fb833a8' "$MW/bw.err"; then
        echo "  PASS: the 1 GiB window really holds the framebuffer's last byte -- 0x7FB833A8 is ordinary RAM under begonia (no unmodelled-access log line for it), and virt's 512 MiB faults on it"
    else
        echo "  FAIL: the 1 GiB window does not actually reach 0x7FB833A8 without going through the unmodelled path, or virt's 512 MiB does not fault on it"; fail=1
        echo "      begonia rc=$bwrc virt rc=$bwvrc"
        echo "      begonia unmodelled-0x7fb833a8 hits: $(grep -c 'none +0x7fb833a8' "$MW/bw.err")"
        tail -3 "$MW/bw.err" | sed 's/^/      beg: /'
        tail -3 "$MW/bwv.err" | sed 's/^/      virt: /'
    fi
else
    echo "  FAIL: could not build a64emu or the smoke fixture for the machine rows"; fail=1
fi
exec 1>&5 5>&-
wait "$BEGONIA_TEE_PID" 2>/dev/null
BEGONIA_PASS_N="$(grep -c '^  PASS: ' "$BEGONIA_ROWS")"
if [ "$BEGONIA_PASS_N" -eq "$BEGONIA_PASS_EXPECT" ]; then
    echo "  PASS: the begonia section printed exactly $BEGONIA_PASS_EXPECT PASS rows"
else
    echo "  FAIL: the begonia section printed $BEGONIA_PASS_N PASS rows, expected $BEGONIA_PASS_EXPECT -- a row was added, removed, or stopped running without this count being updated"; fail=1
fi
rm -f "$BEGONIA_ROWS"
rm -rf "$MW"

# --- begonia's cold-boot FP path, entered at EL2 (krc-repin re-review R-5) ---
# Since KernRift 23ee9d8 the entry stub enables FP itself on an EL1 entry, so on
# every other row here a64_fp_enable() could be deleted with nothing going red.
# On begonia's cold path LK enters at EL2, the stub opens CPTR_EL2 but leaves
# CPACR_EL1 alone, main drops to EL1 -- and the first FP instruction traps
# unless a64_fp_enable() ran. -M virt,virtualization=on enters at EL2, so this
# is that path, and the only ApexRift run of the stub's EL2 branch off the phone.
# TWO RUNS: the fixture must reach EL2FP OK; a copy with the call deleted must
# reach the FPU and NOT get past it. The second is what makes the first mean
# something.
echo "=== EL2 entry, drop to EL1, FP (tests/fixtures/a64_el2_fp_witness.kr) ==="
E2W="$(mktemp -d)"
E2SRC="$DIR/tests/fixtures/a64_el2_fp_witness.kr"
E2MUT="$DIR/tests/fixtures/a64_el2_fp_mut_tmp.kr"   # beside the fixture: imports are relative
sed '/^    a64_fp_enable()$/d' "$E2SRC" > "$E2MUT"
e2_built=1
for E2 in "$E2SRC:$E2W/el2.img" "$E2MUT:$E2W/el2m.img"; do
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x41000000 --load-addr=0x40080000 "${E2%%:*}" -o "${E2#*:}" >/dev/null 2>&1 || e2_built=0
done
rm -f "$E2MUT"
e2_run() {  # <image> <log>: poll up to 20 s for a verdict line, then stop qemu
    timeout 30 qemu-system-aarch64 -M virt,virtualization=on -cpu cortex-a72 -m 512 \
        -display none -serial "file:$2" -monitor none -kernel "$1" >/dev/null 2>&1 &
    local q=$!
    for _ in $(seq 1 200); do
        grep -qa "EL2FP OK\|EL2FP WRONG" "$2" 2>/dev/null && break
        sleep 0.1
    done
    kill $q 2>/dev/null; wait $q 2>/dev/null
}
if [ $e2_built -eq 0 ]; then
    echo "  FAIL: the EL2 FP witness or its mutant did not build"; fail=1
elif ! command -v qemu-system-aarch64 >/dev/null 2>&1; then
    echo "  FAIL: the EL2 FP rows need qemu-system-aarch64"; fail=1
elif [ "$(sed -n '/^    a64_fp_enable()$/p' "$E2SRC" | wc -l)" != 1 ]; then
    echo "  FAIL: the EL2 FP mutant's anchor (one 'a64_fp_enable()' line) drifted -- the mutant would be the fixture"; fail=1
else
    e2_run "$E2W/el2.img" "$E2W/el2.log"
    e2_run "$E2W/el2m.img" "$E2W/el2m.log"
    if grep -qa "entered at EL2" "$E2W/el2.log" && grep -qa "now at EL1" "$E2W/el2.log" \
       && grep -qa "EL2FP OK" "$E2W/el2.log"; then
        echo "  PASS: entered at EL2, dropped to EL1, a64_fp_enable() made the FPU usable (EL2FP OK)"
    else
        echo "  FAIL: the EL2 entry -> EL1 -> FP path did not reach EL2FP OK"; fail=1
        sed 's/^/      /' "$E2W/el2.log" | head -8
    fi
    if grep -qa "now at EL1" "$E2W/el2m.log" && grep -qa "about to touch the FPU" "$E2W/el2m.log" \
       && ! grep -qa "EL2FP" "$E2W/el2m.log"; then
        echo "  PASS: without a64_fp_enable() the same path traps at the first FP instruction"
    else
        echo "  FAIL: with a64_fp_enable() deleted the EL2 path still got past the FPU -- the row above proves nothing"; fail=1
        sed 's/^/      /' "$E2W/el2m.log" | head -8
    fi
fi
rm -rf "$E2W"

if [ $fail -eq 0 ]; then
    if [ -n "${A64_SKIPPED:-}" ]; then
        echo "=== arm64 witness: PASS, SKIPPED: $A64_SKIPPED ==="
    else
        echo "=== arm64 witness: PASS ==="
    fi
else
    echo "=== arm64 witness: FAIL ==="
fi
exit $fail
