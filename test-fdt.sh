#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# The arch/arm64/fdt.kr witness: three implementations, one device tree, one answer.
#
# arch/arm64/fdt.kr's whole job is to read the framebuffer address MediaTek's LK leaves in
# the device tree on a Redmi Note 8 Pro -- a machine with no console, where a
# wrong answer and a crash and an infinite loop all look like a dark panel. It
# cannot be tested there. So it is tested here, and the test is built to be
# impossible to pass by accident:
#
#   * THE BLOB IS NOT OURS. QEMU generates it. A device tree this repo wrote
#     would only prove the parser agrees with the thing that wrote it.
#   * THE GUEST IS REAL ARM64, running the SAME functions boards/begonia/begonia.kr calls --
#     not a host reimplementation, not a copy in a harness.
#   * THE ANSWERS COME FROM A THIRD PLACE. tools/fdt_ref.py walks the same blob
#     from the DTB spec, deliberately without libfdt (which is what QEMU used to
#     WRITE the blob -- checking the producer against itself proves nothing).
#   * AND THEY ARE ANCHORED OUTSIDE ALL THREE: "linux,dummy-virt", 2, 2, and the
#     PL011 at 0x9000000 are fixed by the machine type and the documented map,
#     so two implementations sharing a misreading still fails.
#
# This caught a real bug on its first run: fdt_contains returned 0 for an empty
# haystack, so the ROOT NODE -- whose name is the empty string -- matched nothing,
# and asking for the root's `compatible` returned /psci's. A real string, from a
# real node, with no error anywhere. On the phone that is a framebuffer address
# read out of the wrong node and a screen that stays dark.
#
# Separate from test.sh because it needs qemu-system-aarch64. SKIPS loudly.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc

BIN="$DIR/fdt_witness.img"
LOG="$DIR/fdt_witness.log"
DTB="$DIR/fdt_witness.dtb"

echo "=== compile tests/fixtures/fdt_witness.kr (arm64) ==="
if ! "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/fdt_witness.kr" -o "$BIN"; then
    echo "  FAIL: tests/fixtures/fdt_witness.kr did not compile"
    exit 1
fi

if ! command -v qemu-system-aarch64 >/dev/null 2>&1; then
    echo "=== fdt witness: SKIPPED (no qemu-system-aarch64) ==="
    echo "    The compile above is then the only coverage; it witnesses NOTHING"
    echo "    about what arch/arm64/fdt.kr reads."
    exit 0
fi

# THE SAME MACHINE ARGUMENTS FOR BOTH, or the comparison is between two different
# device trees. -M/-cpu/-m all change what QEMU generates, so they are defined
# once and reused verbatim.
# -smp 2 IS LOAD-BEARING, not a performance choice. The witness asks for a `reg`
# on a node matching "cpu": the correct answer is "none", because /cpus has no reg
# of its own. With a single CPU there is no second /cpus/cpu@N sibling for a
# broken match-scope to latch onto, so the row passes whether the scope is right
# or wrong. Mutation testing found that; see tools/mutate_fdt.sh.
QARGS=(-M virt -cpu cortex-a72 -m 512 -smp 2)

echo "=== dump QEMU's own device tree (ground truth input) ==="
rm -f "$DTB"
if ! qemu-system-aarch64 "${QARGS[@]}" -machine "dumpdtb=$DTB" -display none >/dev/null 2>&1; then
    echo "  FAIL: -machine dumpdtb failed"
    exit 1
fi
echo "  $(stat -c%s "$DTB") bytes, $(python3 "$DIR/tools/fdt_ref.py" "$DTB" --header)"

# POLLED, NOT WAITED OUT. The guest ends on `while 1 { }` -- it never exits -- so
# a synchronous `timeout N` run costs exactly N seconds every time and reports
# nothing extra. That trap already cost this tree a 90-second fat-image boot, and
# it cost this script two measurements of 400s and 200s that were the timeouts
# rather than the work: the witness actually finishes in about a tenth of a second.
#
# The log is removed FIRST. A stale one matches instantly and reports the previous
# build's result as though it were this build's -- which is worse than being slow,
# because it is green.
rm -f "$LOG"
echo "=== run the witness on arm64 ==="
timeout 120 qemu-system-aarch64 "${QARGS[@]}" -display none \
    -serial "file:$LOG" -monitor none -kernel "$BIN" >/dev/null 2>&1 &
QPID=$!
# The poll budget is overridable so the mutation campaign (tools/mutate_fdt.sh)
# does not wait a full two minutes on each mutant that hangs -- and a mutant that
# hangs is a KILL, which is the outcome we are trying to reach quickly.
for _ in $(seq 1 "${FDT_POLL:-1200}"); do
    grep -qa "FDT WITNESS DONE" "$LOG" 2>/dev/null && break
    sleep 0.1
done
kill $QPID 2>/dev/null
wait $QPID 2>/dev/null

if [ ! -s "$LOG" ]; then
    echo "  FAIL: no serial output at all"
    exit 1
fi
sed 's/^/  /' "$LOG"

echo "=== compare guest against tools/fdt_ref.py ==="
python3 "$DIR/tools/fdt_compare.py" "$LOG" "$DTB"
exit $?
