#!/bin/bash
# Boot the compiler. Not an OS running a compiler — the compiler IS the machine.
#
#   ./run-krcimg.sh                    compile the built-in 2 KB demo program
#   ./run-krcimg.sh --self             krc compiles its own 3.1 MB source
#   ./run-krcimg.sh path/to/prog.kr    compile a file of your own, imports and all
#
#   --emit=image|arx|obj|...   what the compiler inside should emit  (default arx)
#   --inner-arch=arm64         what it should emit it FOR            (default x86_64)
#   --inner=--load-addr=0x...  any other flag to pass through, repeatable
#   --arch=arm64               which machine to BE      (boots, then see below)
#   --keep                     leave the generated compilation unit in place
#   --no-kvm                   force TCG
#
# The artifact the guest produces is pulled back out onto the host when it fits
# in the serial budget, so this is usable as a (very slow, very literal)
# compiler: `./run-krcimg.sh hello.kr` leaves the container in build-krcimg/.
#
# THE COMPANION IS tools/build-krc-image.sh, and the split is deliberate. That
# one PROVES things — it compiles the same input on the host and asserts the two
# artifacts are byte-identical, row by row. This one just runs the machine and
# shows you the output. Reach for that one when you want to know whether it is
# right; reach for this one when you want to watch it work.
#
# arm64 BOOTS BUT CANNOT COMPILE. A64 resets with CPACR_EL1.FPEN = 0, krc
# contains floating point, and nothing in this toolchain can enable the FPU —
# see tests/fixtures/arm64_fp_witness.kr. You get the banner, the ramdisk and the filesystem,
# and then silence. The flag is kept because that half is real and because the
# day KernRift emits an `msr cpacr_el1` this starts working with no change here.
# SPDX-License-Identifier: GPL-3.0-only
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"

# The PINNED toolchain, not a working tree: what is built here should be what
# the gate and CI build. Override with KRC=/KRCSRC= deliberately.
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
KRCSRC="${KRCSRC:-$DIR/ci/.krc/kernrift/build/krc.kr}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -f "$KRCSRC" ] || KRCSRC="$DIR/../KernRift/build/krc.kr"

ARCH=x86_64
INNER_ARCH=x86_64
EMIT=arx
SELF=0
KEEP=0
KVM=auto
SRCFILE=""
# Pass-through flags for the compiler INSIDE the image. Needed because some
# --emit= modes require more: `--emit=image` refuses without --load-addr, and
# before this existed that combination produced a compiler diagnostic the
# launcher could offer no way to satisfy.
INNER=()
for a in "$@"; do
    case "$a" in
        --self|--self-compile) SELF=1 ;;
        --arch=*)        ARCH="${a#--arch=}" ;;
        --inner-arch=*)  INNER_ARCH="${a#--inner-arch=}" ;;
        --inner=*)       INNER+=("${a#--inner=}") ;;
        --emit=*)        EMIT="${a#--emit=}" ;;
        --keep)          KEEP=1 ;;
        --no-kvm)        KVM=off ;;
        -h|--help)       sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)              echo "unknown option: $a" >&2; exit 2 ;;
        *)               SRCFILE="$a" ;;
    esac
done

WORK="$DIR/build-krcimg"; mkdir -p "$WORK"
IMG="$WORK/run-$ARCH.img"
LOG="$WORK/run-$ARCH.log"
UNIT="$DIR/_krcimg_$ARCH.kr"

if [ "$ARCH" = x86_64 ]; then
    HEAD="$DIR/krcimg/krcimg_x86.kr"; LOAD=0x400000; LOADREAL=0x400000
    STACK=0x3F0000; BLOB=0x800000
    IMGFLAGS="--arch=x86_64"; QEMU=qemu-system-x86_64
    QEMUARGS=(-m 512 -no-reboot)
elif [ "$ARCH" = arm64 ]; then
    # LOADREAL is not LOAD: --image-header writes text_offset 0 and QEMU's virt
    # loader then places the image at RAM base + 2 MiB. Only the blob's file
    # offset depends on it; the code is PC-relative. See tools/build-krc-image.sh.
    HEAD="$DIR/krcimg/krcimg_arm64.kr"; LOAD=0x40080000; LOADREAL=0x40200000
    STACK=0x44000000; BLOB=0x40800000
    IMGFLAGS="--freestanding --arch=arm64 --image-header"; QEMU=qemu-system-aarch64
    QEMUARGS=(-M virt -cpu cortex-a72 -m 512 -monitor none)
else
    echo "unsupported --arch=$ARCH (x86_64 or arm64)" >&2; exit 2
fi
command -v "$QEMU" >/dev/null 2>&1 || { echo "[krcimg] missing $QEMU" >&2; exit 1; }

# --- what to compile ---------------------------------------------------------
#
# Three sources, one mechanism. A file of your own and the self-compile both
# ride the appended blob (see krcimg/krcimg.kr's kri_blob_len); with no argument the
# image falls back to the byte array baked into tests/fixtures/krcimg_prog.kr and needs no
# blob at all. `IN` empty means "no blob".
#
# IMPORTS ARE FOLLOWED. A file given here is packed together with its transitive
# imports, at their paths relative to it, because that is the only way krc can
# resolve them: it opens `<dir of the importing file>/<name>` through file_open,
# which here is ArFS. `./run-krcimg.sh kernel.kr` therefore compiles 30 files,
# not one. tools/krcimg-blob.py does the walk; it re-implements krc's scanner
# and the two were checked against each other with strace.
IN=""
SPECS=()
GUESTIN="/in.kr"
OUTPATH="/out.$EMIT"
if [ $SELF -eq 1 ]; then
    IN="$WORK/self_in.kr"
    # krc.kr alone is not a runnable program: --target=none refuses its I/O
    # builtins. The shim is what makes it one, and it is the same shim
    # tools/run-krc-in-apexrift.sh uses, so both routes compile the same bytes.
    cat "$KRCSRC" "$DIR/tools/krc_shim.kr" > "$IN"
    SPECS=("/in.kr=$IN")
    echo "[krcimg] input: krc.kr + tools/krc_shim.kr ($(stat -c%s "$IN") bytes)"
elif [ -n "$SRCFILE" ]; then
    [ -f "$SRCFILE" ] || { echo "[krcimg] no such file: $SRCFILE" >&2; exit 1; }
    IN="$SRCFILE"
    SRCDIR="$(cd "$(dirname "$SRCFILE")" && pwd)"
    SRCBASE="$(basename "$SRCFILE")"
    SPECS=()
    while read -r rel; do
        SPECS+=("/$rel=$SRCDIR/$rel")
    done < <(python3 "$DIR/tools/krcimg-blob.py" closure "$SRCDIR" "$SRCBASE")
    [ ${#SPECS[@]} -gt 0 ] || { echo "[krcimg] could not walk imports" >&2; exit 1; }
    GUESTIN="/$SRCBASE"
    echo "[krcimg] input: $SRCFILE and ${#SPECS[@]} file(s) of transitive imports"
else
    echo "[krcimg] input: the built-in demo (tools/inner_prog.kr, baked in)"
fi

# --- build the machine -------------------------------------------------------
echo "[krcimg] compiling the image ($($KRC --version))"
cat "$HEAD" "$KRCSRC" "$DIR/krcimg/krcimg.kr" > "$UNIT"
if ! "$KRC" --asm-strict $IMGFLAGS --target=none --emit=image \
        --stack-top=$STACK --load-addr=$LOAD "$UNIT" -o "$IMG" 2>"$WORK/run-compile.log"; then
    tail -20 "$WORK/run-compile.log"; echo "[krcimg] the image did not compile" >&2
    [ $KEEP -eq 1 ] || rm -f "$UNIT"; exit 1
fi
[ $KEEP -eq 1 ] || rm -f "$UNIT"
grep -aE "^image:" "$WORK/run-compile.log" | sed 's/^/[krcimg] /'

if [ -n "$IN" ]; then
    CMDLINE="--arch=$INNER_ARCH --target=none --emit=$EMIT ${INNER[*]-} $GUESTIN -o $OUTPATH"
    python3 "$DIR/tools/krcimg-blob.py" pack \
        "$IMG" "$LOADREAL" "$BLOB" "$CMDLINE" "${SPECS[@]}" || exit 1
fi

# --- KVM ---------------------------------------------------------------------
#
# Only for x86_64-on-x86_64: KVM cannot run an arm64 guest here. Worth having --
# the self-compile is seconds under KVM and minutes under TCG -- and worth being
# able to turn off, because "does it still work without acceleration" is a
# different question from "does it work".
ACCEL=()
if [ "$ARCH" = x86_64 ] && [ "$KVM" != off ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    ACCEL=(-enable-kvm -cpu host)
    echo "[krcimg] KVM on"
else
    echo "[krcimg] TCG (no KVM)"
fi

# --- boot --------------------------------------------------------------------
#
# SERIAL TO A FILE AND `tail -f` ON TOP, rather than -serial stdio.
#
# The guest never exits: it parks on `while 1 {}` because there is nothing under
# main() on bare metal. QEMU block-buffers its stdout when stdout is a pipe, and
# the SIGTERM that eventually stops it discards that buffer -- so redirecting
# this script's output to a file would produce an EMPTY log for a completely
# successful run. That cost this project a long false hunt into a loader and a
# UART that were both fine. Going through a file makes the output survive
# whatever the caller does with stdout, and lets the script notice the verdict
# and shut the machine down by itself instead of waiting for a timeout.
rm -f "$LOG"; : > "$LOG"
echo "[krcimg] booting; Ctrl-C to stop early"
echo "----------------------------------------------------------------------"
"$QEMU" "${ACCEL[@]}" "${QEMUARGS[@]}" -display none \
        -serial "file:$LOG" -kernel "$IMG" >/dev/null 2>&1 &
QPID=$!
cleanup() { kill $QPID 2>/dev/null; wait $QPID 2>/dev/null; }
trap 'cleanup; echo; echo "[krcimg] stopped"; exit 130' INT TERM

tail -n +1 -f "$LOG" 2>/dev/null &
TPID=$!
START=$(date +%s)
while kill -0 $QPID 2>/dev/null; do
    grep -qa "KRCIMG OK\|KRCIMG FAIL\|KRCIMG OOM" "$LOG" 2>/dev/null && break
    sleep 0.5
done
sleep 0.5                      # let tail flush the last lines it is holding
kill $TPID 2>/dev/null; wait $TPID 2>/dev/null
cleanup
ELAPSED=$(( $(date +%s) - START ))
trap - INT TERM
echo "----------------------------------------------------------------------"
echo "[krcimg] guest ran for ${ELAPSED}s"

# --- bring the artifact back -------------------------------------------------
#
# The image dumps its output as hex over the serial line up to a 2 MiB budget
# (kri_dump), so for anything that fits, the bytes it produced can be
# reconstituted here. Beyond the budget only the hash crosses, and this says so
# rather than writing a truncated file that looks like the real thing.
ART="$WORK/out-$ARCH.${EMIT}"
if grep -qa '^hexdump: skipped' "$LOG"; then
    echo "[krcimg] $(grep -a '^hexdump: skipped' "$LOG" | head -1)"
elif grep -qa '^out.sha256: ' "$LOG"; then
    awk '/^out\.sha256:/{f=1;next} /^heap\.peak:/{f=0} f' "$LOG" | tr -dc '0-9a-f' > "$WORK/run.hex"
    python3 -c "
import sys
h = open('$WORK/run.hex').read()
open('$ART','wb').write(bytes.fromhex(h))
" && echo "[krcimg] artifact: $ART ($(stat -c%s "$ART" 2>/dev/null) bytes)"
    # Both hashes, so a corrupted transfer is visible here rather than in
    # whatever the file is used for next.
    echo "[krcimg]   guest said: $(grep -a '^out.sha256: ' "$LOG" | tail -1 | cut -d' ' -f2)"
    echo "[krcimg]   file is   : $(sha256sum "$ART" | cut -d' ' -f1)"
fi

grep -qa "KRCIMG OK" "$LOG" || { echo "[krcimg] the machine did not report success"; exit 1; }
echo "[krcimg] done. Full serial log: $LOG"
