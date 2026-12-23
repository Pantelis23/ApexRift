#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# check_crc32c.sh -- crypto/crc32c.kr against a bitwise reference and the RFC 3720 values,
# and its two paths (SSE4.2 `crc32`, crypto/crc32c_x86.kr, and the table) against each other.
#
# Builds tools/crc32c_check.kr for the host and compares its lines with what Python computes
# with an independent shift/xor loop (no table, no library). Prints two rows:
#   the KAT row: the vectors through crc32c() and through the table alone, and crcbench's
#     pure half (blocks A, B, C of the harness);
#   the agreement row: the CPUID bit-20 test on exact values, four bits of the raw leaf-1 ECX
#     against /proc/cpuinfo (sse4_2, sse4_1, pni, popcnt), crc32c_hw_available() == 1, the
#     1033 hardware-vs-table comparisons with 0 disagreements, and the vectors through the
#     hardware alone (blocks D, E). On a CPU whose /proc/cpuinfo has no sse4_2 the row is a
#     declared SKIP naming the bit, and the harness must then say 0.
#
# `check_crc32c.sh --arm64` (test-arm64.sh) builds tools/crc32c_check_a64.kr instead: the same
# blocks A, B and C over crypto/crc32c_nohw.kr, the half the phone imports, built --arch=arm64 and
# run under the static qemu-aarch64 (tools/qemu-user.sh). One row: the same KAT comparison, plus
# crc32c_hw_available() == 0 as line 51 and nothing after it. Without a static qemu-aarch64 it
# FAILS rather than passing: the caller checks for one first and declares a counted SKIP.
# Mutants: tools/mutate_crc32c.sh.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || { echo "  FAIL: the pinned compiler $KRC is missing"; exit 1; }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
ROW="crc32c matches the bitwise reference and the RFC 3720 check values"
ROW2="crc32c hardware and table paths agree"
ARCH=x86_64; RUN=""; SRC="tools/crc32c_check.kr"; TMO=60
if [ "${1:-}" = "--arm64" ]; then
    ROW="crc32c on arm64 (the table, crypto/crc32c_nohw.kr) matches the bitwise reference and the RFC 3720 check values, and the probe says 0"
    . "$DIR/tools/qemu-user.sh"
    qemu_aarch64_user || { echo "  FAIL: $ROW: --arm64 needs a static qemu-aarch64 ($QEMU_AARCH64_WHY)"; exit 1; }
    ARCH=arm64; RUN="$QEMU_AARCH64"; SRC="tools/crc32c_check_a64.kr"; TMO=300
fi
"$KRC" --asm-strict --arch=$ARCH --target=linux --emit=elfexe "$DIR/$SRC" -o "$W/t" >"$W/cc" 2>&1 \
    || { echo "  FAIL: $ROW: $SRC does not compile"; tail -4 "$W/cc"; exit 1; }
timeout $TMO $RUN "$W/t" >"$W/out" 2>&1; rc=$?
python3 -I - >"$W/vec" <<'PY'
def crc(data, reg=0xFFFFFFFF, final=True):
    for b in data:
        reg ^= b
        for _ in range(8):
            reg = (reg >> 1) ^ 0x82F63B78 if reg & 1 else reg >> 1
    return reg ^ 0xFFFFFFFF if final else reg
def pat(n): return bytes((i * 7 + 0x5A) & 0xFF for i in range(n))
vs = [b"123456789", bytes(32), b"\xff" * 32, bytes(range(32)), bytes(range(31, -1, -1))]
vs += [pat(n) for n in (0, 1, 3, 4, 7, 8, 63, 64, 4095, 4096)]
for v in vs: print("%016x" % crc(v))
w = crc(pat(4096))
for _ in range(3): print("%016x" % w)   # three split runs must equal the one-shot
print("%016x" % w)
PY
# crcbench: verdict (25/100 WITHIN, 26/100 OVER, 2599/10000 WITHIN, 2600/10000 OVER, 0 ns read OVER),
# ratio 7*100//3 and the zero-read guard, medians 20, unchanged 30, 5, 132 and the empty 0
for v in 0 1 0 1 1 233 0 20 30 5 132 0; do printf '%016x\n' "$v"; done >"$W/bench"
cat "$W/vec" "$W/bench" "$W/vec" >"$W/ref"            # A (crc32c), B (crcbench), C (the table alone)
# the standard values, asserted literally as well, independent of the reference
LIT="00000000e3069283 000000008a9136aa 0000000062a8ab43 0000000046dd794e 00000000113fdb5c"
GOT="$(head -5 "$W/out" | tr '\n' ' ' | sed 's/ $//')"
GOTC="$(sed -n '32,36p' "$W/out" | tr '\n' ' ' | sed 's/ $//')"
head -50 "$W/out" >"$W/abc"
TAIL_OK=1
if [ "$ARCH" = arm64 ]; then
    # line 51 is crc32c_hw_available() over crc32c_nohw.kr, and it is the last line
    [ "$(sed -n '51p' "$W/out")" = 0000000000000000 ] && [ "$(wc -l <"$W/out")" = 51 ] || TAIL_OK=0
fi
if [ "$rc" = 0 ] && cmp -s "$W/abc" "$W/ref" && [ "$GOT" = "$LIT" ] && [ "$GOTC" = "$LIT" ] && [ "$TAIL_OK" = 1 ]; then
    echo "  PASS: $ROW"
else
    echo "  FAIL: $ROW: exit $rc, got [$(tr '\n' ' ' <"$W/abc")] want [$(tr '\n' ' ' <"$W/ref")], after them [$(sed -n '51,$p' "$W/out" | tr '\n' ' ')]"
    exit 1
fi
[ "$ARCH" = arm64 ] && exit 0      # no hardware half on arm64: blocks D and E are x86_64's
# D: bit 20 alone 1, bit 19 alone 0, all but bit 20 0, all 1; then THIS CPU's raw leaf-1 ECX
# bits 20, 19, 0, 23, which must agree with sse4_2, sse4_1, pni and popcnt in /proc/cpuinfo (so
# the probe reads leaf 1's ECX and nothing else); then crc32c_hw_available().
FLAGS=" $(grep -m1 '^flags' /proc/cpuinfo 2>/dev/null | sed 's/^flags[[:space:]]*:[[:space:]]*//') "
{ printf '%016x\n' 1 0 0 1
  for f in sse4_2 sse4_1 pni popcnt; do case "$FLAGS" in *" $f "*) printf '%016x\n' 1 ;; *) printf '%016x\n' 0 ;; esac; done
} >"$W/bits"
[ "$FLAGS" = "  " ] && { echo "  FAIL: $ROW2: no flags line in /proc/cpuinfo to check the CPUID bits against"; exit 1; }
sed -n '51,58p' "$W/out" >"$W/gotbits"
HW="$(sed -n '59p' "$W/out")"
if ! grep -qw sse4_2 /proc/cpuinfo 2>/dev/null; then
    if cmp -s "$W/gotbits" "$W/bits" && [ "$HW" = 0000000000000000 ] && [ "$(wc -l <"$W/out")" = 59 ]; then
        echo "  SKIP: $ROW2 (this CPU has no SSE4.2: CPUID.1:ECX bit 20 is clear, so only the table runs)"
        exit 0
    fi
    echo "  FAIL: $ROW2: no sse4_2 in /proc/cpuinfo, but the harness said [$(sed -n '51,$p' "$W/out" | tr '\n' ' ')]"
    exit 1
fi
# E: the vectors through the hardware alone, after the count (1033 = 0x409) and 0 disagreements.
{ cat "$W/bits"; printf '%016x\n' 1 1033 0; cat "$W/vec"; } >"$W/ref2"
sed -n '51,$p' "$W/out" >"$W/de"
if [ "$rc" = 0 ] && cmp -s "$W/de" "$W/ref2"; then
    echo "  PASS: $ROW2"
else
    echo "  FAIL: $ROW2: got [$(tr '\n' ' ' <"$W/de")] want [$(tr '\n' ' ' <"$W/ref2")]"
    exit 1
fi
