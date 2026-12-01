#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# build-krc-image.sh — build and boot a machine whose entire purpose is to BE
# the KernRift compiler, then prove that what it produced is byte-identical to
# what the hosted compiler produces from the same input.
#
#   ./tools/build-krc-image.sh                 x86_64, the embedded 2 KB program
#   ./tools/build-krc-image.sh --arch=arm64    the same, on arm64
#   ./tools/build-krc-image.sh --self-compile  krc.kr + the ARX shim, 3.1 MB
#   ./tools/build-krc-image.sh --kernel        kernel.kr + its 29 imports -> apexrift.img
#
# --kernel IS THE ONE THAT NEEDS IMPORTS. The other two inputs have none --
# krc.kr is a single generated blob -- so until this mode existed, krc's import
# machinery had never run inside the image. kernel.kr's 28 imports resolve to 30
# files across two directories, file-relative through file_open, which here is
# ArFS. The blob therefore carries a TREE (tools/krcimg-blob.py).
#
# NOT WIRED INTO test.sh OR test-arm64.sh, deliberately. The default run boots
# QEMU for a few seconds and would be affordable; --self-compile is minutes and
# is not. Splitting them would put half a proof in the gate, and the half left
# out is the interesting half. This follows KernRift's examples/images/, which
# is standalone for the same reason. Run it by hand, or from CI on a schedule.
#
# THE THREE THINGS IT CHECKS, each of which can fail independently:
#   1. the image boots and the compiler inside it exits 0
#   2. the sha256 the guest printed equals the sha256 of the host's artifact
#   3. the bytes the guest dumped, reassembled, are `cmp`-identical to the
#      host's file -- because a hash comparison alone cannot say WHERE two
#      artifacts differ, and the first attempt at this did differ
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"

# The PINNED toolchain, not the developer's working tree. Mixing them is what
# broke self-hosting once already (see tools/run-krc-in-apexrift.sh): the source
# under test came from the pin while the compiler came from next door, so the
# two halves of the fixed point were different programs and the checksums
# disagreed -- which reads as "self-hosting broke" rather than "you used two
# compilers". Override with KRC= and KRCSRC= to test a working tree deliberately.
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
KRCSRC="${KRCSRC:-$DIR/ci/.krc/kernrift/build/krc.kr}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -f "$KRCSRC" ] || KRCSRC="$DIR/../KernRift/build/krc.kr"

ARCH=x86_64
MODE=demo
KEEP=0
for a in "$@"; do
    case "$a" in
        --arch=*)       ARCH="${a#--arch=}" ;;
        --self-compile) MODE=self ;;
        --kernel)       MODE=kernel ;;
        --keep)         KEEP=1 ;;
        *) echo "unknown argument: $a"; exit 2 ;;
    esac
done

WORK="$DIR/build-krcimg"
mkdir -p "$WORK"

# The arch-specific facts, all four of them, in one place. Every number here is
# argued in krcimg_board_<arch>.kr; this only has to agree with it.
if [ "$ARCH" = x86_64 ]; then
    HEAD="$DIR/krcimg/krcimg_x86.kr"
    LOAD=0x400000
    STACK=0x3F0000
    BLOB=0x800000
    LOADREAL=0x400000
    IMGFLAGS="--arch=x86_64"
    QEMU=qemu-system-x86_64
    QEMUARGS="-m 512 -no-reboot"
elif [ "$ARCH" = arm64 ]; then
    HEAD="$DIR/krcimg/krcimg_arm64.kr"
    LOAD=0x40080000
    STACK=0x44000000
    BLOB=0x40800000
    # THE IMAGE DOES NOT LAND AT --load-addr ON arm64, and that is measured
    # rather than assumed. `--image-header` writes an arm64 Image header whose
    # text_offset field is 0, and QEMU's virt loader then places the image at
    # RAM base + 2 MiB = 0x40200000 -- confirmed by reading the first word of
    # guest memory at three candidate addresses and matching it against the
    # file. Nothing breaks, because arm64 code here is entirely PC-relative
    # (ADRP), which is exactly why the discrepancy can sit there unnoticed.
    #
    # It matters for ONE thing: the blob's file offset. Computing it from
    # --load-addr would put the blob 1.5 MiB away from where the image expects
    # it, and the magic check in kri_blob_len would then silently fall back to
    # the embedded array -- a run that passes while testing the wrong input.
    LOADREAL=0x40200000
    IMGFLAGS="--freestanding --arch=arm64 --image-header"
    QEMU=qemu-system-aarch64
    QEMUARGS="-M virt -cpu cortex-a72 -m 512 -monitor none"
else
    echo "unsupported --arch=$ARCH (x86_64 or arm64)"; exit 2
fi

IMG="$WORK/krcimg-$ARCH.img"
LOG="$WORK/krcimg-$ARCH.log"
UNIT="$DIR/krcimg/_krcimg_$ARCH.kr"

# --- 1. one compilation unit -------------------------------------------------
#
# CONCATENATED, NOT IMPORTED, and the order is forced in both directions:
#   * the import list must be FIRST -- a mid-file import in this language is
#     silently ignored, with no diagnostic;
#   * krcimg/krcimg.kr must be AFTER krc.kr -- it assigns cli_argc/cli_argv, statics
#     declared inside krc.kr, and a static must be declared before use.
# krc.kr's own imports are stripped below, which is what makes this legal.
#
# THE UNIT IS WRITTEN INTO krcimg/, NOT THE REPO ROOT, and the directory is
# load-bearing: imports resolve RELATIVE TO THE IMPORTING FILE, and $HEAD's
# import lines are spelled from krcimg/ (`../core/heap_core.kr`,
# `../std/uart_16550.kr`). Written one level up, every one of those `..` escapes
# the repository -- ../core/heap_core.kr resolves to Work/core/heap_core.kr --
# and all nine imports fail.
#
# THAT IS NOT HYPOTHETICAL. It is what this script did from the blockdev
# dispatcher refactor until 2026-08-31, and the reason it went unnoticed for
# that long is the failure path below, which printed `tail -20` of a log whose
# first eighteen lines were the import errors. What survived into view was the
# LAST thing to go wrong -- "'write' is not available on bare metal" -- pointing
# at std/uart_16550.kr, which is exactly the import that had failed to load. The
# diagnostic was accurate and the tail was what made it unreadable.
#
# It is in .gitignore (`_krcimg_*.kr`, which has no slash and so matches at any
# depth).
echo "=== unit: krcimg_$ARCH.kr + krc.kr + krcimg/krcimg.kr ==="
# STRIP krc.kr's OWN import LINES, exactly as KernRift's Makefile does when it
# generates that file. This is not cosmetic. The pinned cache
# (ci/.krc/kernrift/build/krc.kr) still carries 25 of them while a freshly
# generated one carries none, and here they land MID-FILE, after $HEAD's
# imports. Older krc silently ignored a misplaced import -- which is why this
# built fine and why the comment above said krc.kr has none -- but krc now
# treats it as an error, so the moment the pin advances this breaks with 25
# diagnostics that have nothing to do with the image. Ignoring them was always
# harmless (the concatenation already contains everything they name); relying on
# them being ignored was not.
{ cat "$HEAD"; grep -v '^import "' "$KRCSRC"; cat "$DIR/krcimg/krcimg.kr"; } > "$UNIT"
echo "  $(stat -c%s "$UNIT") bytes  (krc.kr: $KRCSRC)"

# --- 2. compile the machine --------------------------------------------------
echo "=== compile ($($KRC --version)) ==="
if ! "$KRC" --asm-strict $IMGFLAGS --target=none --emit=image \
        --stack-top=$STACK --load-addr=$LOAD "$UNIT" -o "$IMG" 2>"$WORK/compile.log"; then
    # THE HEAD OF THE LOG FIRST, and import failures explicitly. A compile
    # that lost its imports fails LAST at whatever builtin the missing file was
    # providing, so the tail names a symptom and the head names the cause.
    if grep -q 'cannot open import' "$WORK/compile.log"; then
        echo "  imports did not resolve -- the unit is in the wrong directory:"
        grep 'cannot open import' "$WORK/compile.log" | sed 's/^/    /'
    fi
    echo "  --- last 20 lines ---"
    tail -20 "$WORK/compile.log"
    echo "  FAIL: the image did not compile"
    exit 1
fi
grep -E "^(image:|[0-9]+ tokens)" "$WORK/compile.log" | sed 's/^/  /'
grep -aE "^[0-9]+ error\(s\)" "$WORK/compile.log" | sed "s/^/  /"
[ $KEEP -eq 1 ] || rm -f "$UNIT"

# --- 3. the input, and the host's answer for it ------------------------------
#
# The host compiles the SAME BYTES with the SAME FLAGS. --arch=x86_64 in every
# mode even when the image is running on arm64: that makes the expected artifact
# independent of which machine ran the compiler, so a difference is a real
# host-architecture dependency in codegen rather than a difference in what was
# asked for.
#
# MANIFEST is the list the guest is expected to report back: one
# `sha256 size guestpath` line per materialised file, in blob order. The image
# prints exactly those three fields, read back OUT of ArFS, so the comparison
# below is a diff. For --kernel it has 30 rows.
#
# WHAT THE MANIFEST CANNOT CATCH, measured by mutation rather than reasoned
# about: it is generated from the SAME list that is packed, so it says "the tree
# arrived intact", never "the right tree was chosen". Dropping std/pci.kr from
# the closure, and flattening std/*.kr to the root, both left this row GREEN --
# 29 of 29 and 30 of 30 agreed. Both were caught, loudly, by the compile inside
# the guest failing on undeclared identifiers, which is the check that actually
# covers tree SELECTION. Two independent rows, two different failures; neither
# subsumes the other and this one must not be read as covering both.
MANIFEST="$WORK/manifest-$ARCH.txt"
SPECS=()
CMDLINE=""
EXT=arx
if [ $MODE = self ]; then
    IN="$WORK/self_in.kr"
    cat "$KRCSRC" "$DIR/tools/krc_shim.kr" > "$IN"
    HOSTFLAGS=(--arch=x86_64 --target=none --emit=arx)
    SPECS=("/in.kr=$IN")
    # NO COMMAND LINE IN THE BLOB, deliberately, and it is the only mode like
    # that with a blob: it keeps the image's built-in default argv on a path
    # that also has a blob, which is otherwise untested.
elif [ $MODE = kernel ]; then
    IN="$DIR/kernel.kr"
    HOSTFLAGS=(--arch=x86_64 --target=none --emit=image
               --stack-top=0x3F0000 --load-addr=0x400000)
    while read -r rel; do
        SPECS+=("/$rel=$DIR/$rel")
    done < <(python3 "$DIR/tools/krcimg-blob.py" closure "$DIR" kernel.kr)
    [ ${#SPECS[@]} -gt 1 ] || { echo "  FAIL: the import walk found no imports"; exit 1; }
    EXT=img
    CMDLINE="--arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000 /kernel.kr -o /out.img"
else
    IN="$DIR/tools/inner_prog.kr"
    HOSTFLAGS=(--arch=x86_64 --target=none --emit=arx)
    # No blob at all: the source is the byte array compiled into the image, and
    # it lands at /in.kr. The manifest is written by hand because there is no
    # packer run to write one.
    printf '%s %s /in.kr\n' "$(sha256sum "$IN" | cut -d' ' -f1)" "$(stat -c%s "$IN")" > "$MANIFEST"
fi
HOSTOUT="$WORK/host-$ARCH.$EXT"
echo "=== host reference: krc ${HOSTFLAGS[*]} $(basename "$IN") ==="
if ! "$KRC" --asm-strict "${HOSTFLAGS[@]}" "$IN" -o "$HOSTOUT" >"$WORK/host.log" 2>&1; then
    tail -20 "$WORK/host.log"; echo "  FAIL: the host reference compile failed"; exit 1
fi
echo "  in:  $(stat -c%s "$IN") bytes  sha256 $(sha256sum "$IN" | cut -c1-16)..."
echo "  out: $(stat -c%s "$HOSTOUT") bytes  sha256 $(sha256sum "$HOSTOUT" | cut -d' ' -f1)"

# --- 4. append the source tree, when it is too big to bake in ----------------
#
# See krcimg/krcimg.kr's kri_blob_files for the mechanism and why the default image
# does not use it. The offset arithmetic is the whole risk, so the packer
# asserts it: an image that had grown past the blob address would otherwise be
# overwritten by its own input at boot.
if [ ${#SPECS[@]} -gt 0 ]; then
    python3 "$DIR/tools/krcimg-blob.py" pack \
        "$IMG" "$LOADREAL" "$BLOB" "$CMDLINE" "${SPECS[@]}" || exit 1
    cp "$IMG.manifest" "$MANIFEST"
fi
echo "  image: $(stat -c%s "$IMG") bytes"

# --- 5. boot ------------------------------------------------------------------
#
# SERIAL TO A FILE, NOT A PIPE, and this is not a style preference. This guest
# NEVER EXITS -- it parks on `while 1 {}` because there is nothing under main()
# on bare metal -- so it is always killed by a timeout, and QEMU block-buffers
# its stdout when stdout is a pipe. SIGTERM discards that buffer, so a
# completely successful run reports an EMPTY LOG. That cost this project a long
# false hunt into a loader and a UART that were both fine.
#
# Polled rather than slept-out, because the two modes differ by two orders of
# magnitude in run time and picking one timeout would either flake the fast case
# or waste minutes on it.
if ! command -v "$QEMU" >/dev/null 2>&1; then
    echo "=== boot: SKIPPED (no $QEMU) ==="
    echo "  The compile above is then the only coverage; it does NOT witness anything."
    exit 0
fi
# --- 4b. arm64 only: is there an FPU at all? ---------------------------------
#
# RUN BEFORE THE COMPILER, because otherwise the answer arrives as fifteen
# minutes of silence. A64 resets with CPACR_EL1.FPEN = 0 and nothing in this
# toolchain turns FP/SIMD on; krc contains floating point, so it traps, and with
# no vector table installed the CPU spins on the zeroed slot at VBAR+0x200 at
# 100% CPU forever. That is indistinguishable from a slow emulator until you
# attach a debugger. tests/fixtures/arm64_fp_witness.kr is 1,160 bytes and answers it in five
# seconds. See that file for the full measurement.
if [ "$ARCH" = arm64 ]; then
    echo "=== arm64 precondition: floating point ==="
    FPIMG="$WORK/arm64_fp_witness.img"
    FPLOG="$WORK/arm64_fp_witness.log"
    if "$KRC" --asm-strict $IMGFLAGS --target=none --emit=image --stack-top=0x40800000 \
            --load-addr=$LOAD "$DIR/tests/fixtures/arm64_fp_witness.kr" -o "$FPIMG" >/dev/null 2>&1; then
        rm -f "$FPLOG"; : > "$FPLOG"
        timeout 15 $QEMU $QEMUARGS -display none -serial "file:$FPLOG" \
            -kernel "$FPIMG" >/dev/null 2>&1
        if grep -qa "FPWITNESS OK" "$FPLOG"; then
            echo "  PASS: a64_fp_enable() works -- FP/SIMD usable after the enable"
        else
            echo "  FAIL: FP/SIMD still traps after a64_fp_enable()."
            echo "        The witness printed: '$(tr -d '\r\n' < "$FPLOG")'"
            echo "        krc contains floating point, so the compile below would"
            echo "        hang at 100% CPU with no output -- see the witness header."
            echo "        Check arch/arm64/a64_fp.kr: raw-hex asm is NOT arch-checked,"
            echo "        so a wrong encoding assembles silently into something else."
            ARM64_FP_BLOCKED=1
        fi
    else
        echo "  FAIL: tests/fixtures/arm64_fp_witness.kr did not compile"; exit 1
    fi
fi

BUDGET=900
[ "${ARM64_FP_BLOCKED:-0}" = 1 ] && BUDGET=60
echo "=== boot ($QEMU, up to ${BUDGET}s) ==="
rm -f "$LOG"; : > "$LOG"
timeout $BUDGET $QEMU $QEMUARGS -display none -serial "file:$LOG" -kernel "$IMG" >/dev/null 2>&1 &
QPID=$!
SECS=0
while [ $SECS -lt $BUDGET ]; do
    sleep 1; SECS=$((SECS + 1))
    grep -qa "KRCIMG OK\|KRCIMG FAIL\|KRCIMG OOM" "$LOG" 2>/dev/null && break
    kill -0 $QPID 2>/dev/null || break
done
kill $QPID 2>/dev/null; wait $QPID 2>/dev/null
echo "  guest ran for ${SECS}s"
if [ ! -s "$LOG" ]; then echo "  FAIL: no serial output at all"; exit 1; fi
# The banner and the verdict, without the hex dump in between.
grep -av '^[0-9a-f]\{16,\}$' "$LOG" | sed 's/^/  /'

# --- 6. the proof -------------------------------------------------------------
fail=0
check () {  # check <ok?> <description>
    if [ "$1" = 1 ]; then echo "  PASS: $2"; else echo "  FAIL: $2"; fail=1; fi
}
echo "=== proof ==="

# The harness half, which is separable from the compiler half and on arm64 is
# the only half that runs. Asserting it on its own is what makes "arm64 boots,
# formats a filesystem and materialises the source correctly, then dies inside
# the compiler" a measurement rather than an excuse.
grep -qa "^in.file: " "$LOG" && r=1 || r=0
check $r "the harness booted: UART, ramdisk, ArFS and the source are all up"

grep -qa "KRCIMG OK" "$LOG" && r=1 || r=0
check $r "the image booted and the compiler inside it exited 0"

# The tree the guest actually read back out of its own filesystem, against the
# tree the packer put in. A wrong answer from a correct compiler fed a corrupted
# source is the failure this separates out -- and with 30 files it also catches
# "one import materialised at the wrong path", which would otherwise surface
# only as an undeclared-identifier error from inside the compiler.
#
# ORDER IS PART OF THE CHECK: both sides are in blob order, so a diff also
# notices a tree walked in the wrong sequence.
grep -a '^in.file: ' "$LOG" | sed 's/^in.file: //' | tr -d '\r' > "$WORK/guest-in.txt"
if diff -q "$WORK/guest-in.txt" "$MANIFEST" >/dev/null 2>&1; then r=1; else r=0; fi
check $r "all $(wc -l < "$MANIFEST") source file(s) in the guest's filesystem are the host's, byte for byte"
[ "$r" = 1 ] || diff "$MANIFEST" "$WORK/guest-in.txt" | head -20 | sed 's/^/        /'

GSHA=$(grep -a '^out.sha256: ' "$LOG" | tail -1 | cut -d' ' -f2)
HSHA=$(sha256sum "$HOSTOUT" | cut -d' ' -f1)
[ -n "$GSHA" ] && [ "$GSHA" = "$HSHA" ] && r=1 || r=0
check $r "sha256 of the guest's artifact == sha256 of the host's"
echo "        guest=$GSHA"
echo "        host =$HSHA"

GSZ=$(grep -a '^out.size: ' "$LOG" | tail -1 | cut -d' ' -f2)
HSZ=$(stat -c%s "$HOSTOUT")
[ "$GSZ" = "$HSZ" ] && r=1 || r=0
check $r "the two artifacts are the same length ($GSZ vs $HSZ)"

# The hex dump is bounded (see kri_dump), so beyond the budget this row is
# reported as not-applicable rather than silently skipped or falsely passed.
if grep -qa '^hexdump: skipped' "$LOG"; then
    echo "  n/a : byte-for-byte cmp -- $(grep -a '^hexdump: skipped' "$LOG" | head -1)"
else
    awk '/^out\.sha256:/{f=1;next} /^heap\.peak:/{f=0} f' "$LOG" | tr -dc '0-9a-f' > "$WORK/guest.hex"
    GUESTART="$WORK/guest-$ARCH.$EXT"
    python3 -c "
import sys
h = open('$WORK/guest.hex').read()
open('$GUESTART','wb').write(bytes.fromhex(h))
" 2>/dev/null
    if cmp -s "$GUESTART" "$HOSTOUT"; then r=1; else r=0; fi
    check $r "the guest's bytes, reassembled, are cmp-identical to the host's file"
    [ "$r" = 1 ] || cmp "$GUESTART" "$HOSTOUT" | sed 's/^/        /'
fi

# What the compile actually cost, so the heap in krcimg_board_*.kr is sized from
# a measurement rather than an estimate. See that file for why peak RSS on Linux
# is the wrong quantity to size a bare-metal heap from.
grep -a '^heap.peak: ' "$LOG" | tail -1 | sed 's/^/  /'

if [ $fail -eq 0 ]; then
    echo "=== krc-as-a-machine ($ARCH, $MODE): PASS ==="
else
    echo "=== krc-as-a-machine ($ARCH, $MODE): FAIL ==="
fi
exit $fail
