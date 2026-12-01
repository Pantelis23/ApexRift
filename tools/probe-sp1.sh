#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# SP1 Plan A Task 0: the measurements the later tasks' shapes depend on.
#
#   LIT64K <arch> ok|FAIL   a 65 536-byte "\xHH" string literal compiles and
#                           reads back byte-exact (FNV-1a 64 against tools/fnv.py)
#   NUL ok|FAIL             a literal holds embedded \x00 bytes and is followed
#                           by a terminating zero (load8(lit()+65536) == 0)
#   DEADASM one-file|two-files
#                           whether one source can hold both arches' asm in
#                           get_arch_id() branches under --asm-strict
#
# Exit 0 iff all four verdicts were MEASURED. A FAIL verdict is a measurement;
# "not measured" is exit 1 (and, by D22, carries no registry code).
#
# Works only in mktemp -d /tmp/claude-1000/sp1a-t0.XXXX. Both guests run under
# QEMU with -serial file:, polled, the PID saved and killed by PID.
# Python 3 is the byte generator and independent judge only; it builds nothing
# that ships.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || { echo "probe-sp1: not measured: no krc at $KRC" >&2; exit 1; }
mkdir -p /tmp/claude-1000
W="$(mktemp -d /tmp/claude-1000/sp1a-t0.XXXX)" || { echo "probe-sp1: not measured: no scratch" >&2; exit 1; }
[ -n "$W" ] && [ -d "$W" ] || { echo "probe-sp1: not measured: no scratch" >&2; exit 1; }
QPID=""
cleanup() { [ -n "$QPID" ] && kill "$QPID" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT

# --- the literal: 65 536 LCG bytes, five forced to zero ----------------------
python3 -I - "$W" <<'PY' || { echo "probe-sp1: not measured: generator failed" >&2; exit 1; }
import sys
w = sys.argv[1]
x = 0; out = bytearray()
for _ in range(65536):
    x = (x * 6364136223846793005 + 1442695040888963407) & 0xFFFFFFFFFFFFFFFF
    out.append(x >> 56)
for i in (0, 1, 4095, 4096, 65535):
    out[i] = 0
open(w + "/lit.bin", "wb").write(out)
open(w + "/lit.kr", "w").write('fn lit() -> uint64 { return "' + "".join("\\x%02x" % b for b in out) + '" }\n')
PY
EXPECT="$(python3 "$DIR/tools/fnv.py" < "$W/lit.bin")"
case "$EXPECT" in
    *[!0-9a-f]*|"") echo "probe-sp1: not measured: tools/fnv.py gave no hash" >&2; exit 1;;
esac
[ "${#EXPECT}" = 16 ] || { echo "probe-sp1: not measured: tools/fnv.py gave no 16-digit hash" >&2; exit 1; }

cp "$DIR/std/serial.kr" "$DIR/std/x86.kr" "$DIR/std/uart_pl011.kr" "$W/"
cat > "$W/main_body.kr" <<'KR_EOF'
fn pr(uint64 s) { uint64 i = 0  while load8(s + i) != 0 { OUTC(load8(s + i))  i = i + 1 } }
fn hex16(uint64 v) {
    uint64 i = 16
    while i > 0 {
        i = i - 1
        uint64 n = (v >> (i * 4)) & 15
        if n < 10 { OUTC(48 + n) } else { OUTC(87 + n) }
    }
}
fn probe_main() {
    uint64 p = lit()
    uint64 h = 0xCBF29CE484222325
    uint64 k = 0
    while k < 65536 { h = (h ^ load8(p + k)) * 0x100000001B3  k = k + 1 }
    pr("LITFNV ")  hex16(h)  OUTC(10)
    if load8(p + 65536) == 0 { pr("LITNUL ok\n") } else { pr("LITNUL bad\n") }
    pr("DONE\n")
}
KR_EOF

verdict_x86=FAIL; fnv_x86=""; nul_x86=bad
verdict_a64=FAIL; fnv_a64=""; nul_a64=bad
unmeasured=0

run_guest() {  # arch; sets LOGF; returns 2 when krc refused the source
    local arch="$1" src="$W/g_$1.kr" img="$W/g_$1.img"
    LOGF="$W/g_$arch.log"; : > "$LOGF"
    if [ "$arch" = x86_64 ]; then
        { echo 'import "serial.kr"'; echo 'import "x86.kr"'; cat "$W/lit.kr"
          sed 's/OUTC(/serial_putc_raw(/g' "$W/main_body.kr"
          echo 'fn main() -> uint64 { serial_init()  probe_main()  while 1 == 1 { asm { "hlt" } }  return 0 }'; } > "$src"
        "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000 "$src" -o "$img" >"$W/c_$arch.txt" 2>&1 || return 2
        qemu-system-x86_64 -no-reboot -m 64 -display none -serial "file:$LOGF" -monitor none -kernel "$img" >/dev/null 2>&1 &
    else
        { echo 'import "uart_pl011.kr"'; cat "$W/lit.kr"
          sed 's/OUTC(/pl011_putc(/g' "$W/main_body.kr"
          echo 'fn main() -> uint64 { pl011_init()  probe_main()  while 1 == 1 { asm { "wfe" } }  return 0 }'; } > "$src"
        "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none --stack-top=0x41000000 --load-addr=0x40080000 "$src" -o "$img" >"$W/c_$arch.txt" 2>&1 || return 2
        qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 -display none -serial "file:$LOGF" -monitor none -kernel "$img" >/dev/null 2>&1 &
    fi
    QPID=$!
    for _ in $(seq 1 300); do grep -qa '^DONE' "$LOGF" 2>/dev/null && break; sleep 0.2; done
    kill "$QPID" 2>/dev/null; wait "$QPID" 2>/dev/null; QPID=""
    return 0
}

for arch in x86_64 arm64; do
    run_guest "$arch"; rc=$?
    if [ "$rc" = 2 ]; then
        # compile refused: a measured FAIL; krc's words are quoted
        echo "probe-sp1: $arch compile refused: $(head -c 300 "$W/c_$arch.txt" | tr '\n' ' ')" >&2
        continue
    fi
    grep -qa '^DONE' "$LOGF" || { echo "probe-sp1: not measured: $arch guest never finished" >&2; unmeasured=1; continue; }
    f="$(tr -d '\r' < "$LOGF" | sed -n 's/^LITFNV //p' | head -1)"
    n="$(tr -d '\r' < "$LOGF" | sed -n 's/^LITNUL //p' | head -1)"
    if [ "$arch" = x86_64 ]; then fnv_x86="$f"; nul_x86="$n"; [ "$f" = "$EXPECT" ] && verdict_x86=ok
    else fnv_a64="$f"; nul_a64="$n"; [ "$f" = "$EXPECT" ] && verdict_a64=ok; fi
done

# --- dead-arch asm -----------------------------------------------------------
# The verdict is read from the compiled ARX BYTES, never from an --emit=asm
# listing: a listing disassembles in the TARGET's ISA, so a foreign instruction
# only ever shows as bare bytes and a mnemonic grep can never fire (review I-1).
ARM_X86='if get_arch_id() == 9 { asm { "int 0x80" } in(n -> rax, a -> rdi) out(rax -> r) }'
ARM_A64='if get_arch_id() == 10 { asm { "svc #0" } in(n -> x8, a -> x0) out(x0 -> r) }'
HEX_SVC=010000d4     # svc #0, little-endian word 0xD4000001: the A64 bytes in an x86 image
HEX_INT80=cd80       # int 0x80 (cd 80): the x86 bytes in an A64 image, at a word-aligned offset
mk_dead() {  # file arm-lines...
    local f="$1"; shift
    { echo 'fn t1(uint64 n, uint64 a) -> uint64 {'; echo '    uint64 r = 0'
      for l in "$@"; do echo "    $l"; done
      echo '    return r'; echo '}'; echo '@export fn _start() -> uint64 { return t1(1, 2) }'; } > "$f"
}
arx() {  # arch src out; krc's words land in $W/ac.txt
    "$KRC" --asm-strict --arch="$1" --target=none --emit=arx -o "$3" "$2" > "$W/ac.txt" 2>&1
}
leak() {  # file hex align: true iff the byte string occurs at an offset that is a multiple of
          # align bytes (x86_64: 1, any byte; arm64: 4, an A64 image is word-aligned).
          # grep -ob counts nibbles, so a match must sit at a multiple of 2*align.
    od -An -v -tx1 "$1" | tr -d ' \n' | grep -ob "$2" | awk -F: -v m="$(( $3 * 2 ))" '$1 % m == 0 { f = 1 } END { exit !f }'
}
selftest_fail() { echo "probe-sp1: not measured: DEADASM $1" >&2; unmeasured=1; }

# Controls: each native-only source compiles for its own arch and carries no foreign bytes.
mk_dead "$W/cx.kr" "$ARM_X86"; mk_dead "$W/ca.kr" "$ARM_A64"
arx x86_64 "$W/cx.kr" "$W/cx.arx" || selftest_fail "x86_64 native-only control did not compile: $(head -c 200 "$W/ac.txt" | tr '\n' ' ')"
arx arm64  "$W/ca.kr" "$W/ca.arx" || selftest_fail "arm64 native-only control did not compile: $(head -c 200 "$W/ac.txt" | tr '\n' ' ')"
[ -s "$W/cx.arx" ] && leak "$W/cx.arx" "$HEX_SVC" 1 && selftest_fail "x86_64 control reads as a leak"
[ -s "$W/ca.arx" ] && leak "$W/ca.arx" "$HEX_INT80" 4 && selftest_fail "arm64 control reads as a leak"
# Classifier self-test: raw-byte fixtures that DO carry the foreign bytes must be detected.
mk_dead "$W/rx.kr" 'asm("0x01 0x00 0x00 0xD4")'
mk_dead "$W/ra.kr" 'asm("0xFFFF80CD")'
# Negative fixtures: the needle's TEXT occurs, but not at a legal offset, so it is not a leak.
#   x86_64: a0 10 00 0d 4b holds "010000d4" at a nibble offset (not a byte boundary).
#   arm64:  word 0x80CD0000 is 00 00 cd 80, "cd80" at byte 2 of a word (not word-aligned).
mk_dead "$W/nx.kr" 'asm("0xA0 0x10 0x00 0x0D 0x4B")'
mk_dead "$W/na.kr" 'asm("0x80CD0000")'
if arx x86_64 "$W/rx.kr" "$W/rx.arx" && arx arm64 "$W/ra.kr" "$W/ra.arx"; then
    leak "$W/rx.arx" "$HEX_SVC" 1   || selftest_fail "leak test missed svc #0's bytes in an x86_64 image"
    leak "$W/ra.arx" "$HEX_INT80" 4 || selftest_fail "leak test missed int 0x80's bytes in an arm64 image"
else
    selftest_fail "a raw-byte fixture did not compile: $(head -c 200 "$W/ac.txt" | tr '\n' ' ')"
fi
if arx x86_64 "$W/nx.kr" "$W/nx.arx" && arx arm64 "$W/na.kr" "$W/na.arx"; then
    leak "$W/nx.arx" "$HEX_SVC" 1   && selftest_fail "leak test counted a nibble-straddling match in an x86_64 image"
    leak "$W/na.arx" "$HEX_INT80" 4 && selftest_fail "leak test counted an unaligned cd80 in an arm64 image"
else
    selftest_fail "a negative fixture did not compile: $(head -c 200 "$W/ac.txt" | tr '\n' ' ')"
fi

dead=one-file; dmsg=""
mk_dead "$W/dead.kr" "$ARM_X86" "$ARM_A64"
if arx x86_64 "$W/dead.kr" "$W/dx.arx"; then
    leak "$W/dx.arx" "$HEX_SVC" 1 && { dead=two-files; dmsg="$dmsg [x86_64 image carries svc #0's bytes]"; }
else
    dead=two-files; dmsg="$dmsg [x86_64: $(head -c 300 "$W/ac.txt" | tr '\n' ' ')]"
    grep -q "svc" "$W/ac.txt" || selftest_fail "the x86_64 refusal does not name the foreign instruction (svc)"
fi
if arx arm64 "$W/dead.kr" "$W/da.arx"; then
    leak "$W/da.arx" "$HEX_INT80" 4 && { dead=two-files; dmsg="$dmsg [arm64 image carries int 0x80's bytes]"; }
else
    dead=two-files; dmsg="$dmsg [arm64: $(head -c 300 "$W/ac.txt" | tr '\n' ' ')]"
    grep -q "int 0x80" "$W/ac.txt" || selftest_fail "the arm64 refusal does not name the foreign instruction (int 0x80)"
fi
[ -n "$dmsg" ] && echo "probe-sp1: DEADASM detail:$dmsg" >&2

nul=FAIL
[ "$nul_x86" = ok ] && [ "$nul_a64" = ok ] && nul=ok
echo "LIT64K x86_64 $verdict_x86"
echo "LIT64K arm64 $verdict_a64"
echo "NUL $nul"
echo "DEADASM $dead"
echo "probe-sp1: fnv expected=$EXPECT x86_64=${fnv_x86:-none} arm64=${fnv_a64:-none}" >&2
[ "$unmeasured" = 0 ] || exit 1
exit 0
