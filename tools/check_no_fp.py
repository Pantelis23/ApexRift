#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""The begonia kernel touches no FP/SIMD register (phone-observe Task 5 review M1).

WHY. The exception stubs (arch/arm64/a64_svc.kr a64_stub_build) save the 31
general registers, ELR and SPSR, and NO floating-point state. That is correct
only while no kernel code -- a service, or the liveness hook that runs from the
timer interrupt over EL0 code -- ever touches a V register, FPCR or FPSR: a
program that uses floats would otherwise come back from a tick or a service
with its FP state silently changed. It is true of every image built so far
(Fable decoded e435b05: zero hits); this row makes it fail on drift, for
instance a kernel helper that does one f64 add.

WHAT IS DECODED. Every 32-bit word from the end of the 64-byte arm64 Image
header (when its "ARM\\x64" magic is present) up to and including the LAST
`ret` (0xD65F03C0). Data follows the code in a krc image, and it is full of
bit patterns that look like FP instructions; a word of data before the last
`ret` would turn this red, which is the safe direction.

A word is refused if it is in any of three classes (Arm ARM top-level decode):
  * SIMD/FP data processing: op0 = bits[28:25] = x111;
  * a load or store of a V register: op0 = x1x0 with bit 26 (V) set;
  * an MRS/MSR of FPCR or FPSR (any Rt).

Usage: check_no_fp.py <image>. Prints PASS/FAIL, exits 0 on PASS.
"""
import struct
import sys

RET = 0xD65F03C0
FPCR = 0xD51B4400   # msr fpcr, x0; bit 21 (L, mrs) and Rt are masked off
FPSR = 0xD51B4420


def classify(w):
    op0 = (w >> 25) & 0xF
    if op0 & 0x7 == 0x7:
        return "SIMD/FP data processing"
    if op0 & 0x5 == 0x4 and (w >> 26) & 1:
        return "load/store of a V register"
    if w & 0xFFDFFFE0 in (FPCR, FPSR):
        return "FPCR/FPSR access"
    return None


def main():
    if len(sys.argv) != 2:
        print("usage: check_no_fp.py <image>")
        return 2
    data = open(sys.argv[1], "rb").read()
    start = 64 if data[56:60] == b"ARM\x64" else 0
    n = len(data) // 4
    words = struct.unpack("<%dI" % n, data[:n * 4])
    last = -1
    for i in range(n - 1, start // 4 - 1, -1):
        if words[i] == RET:
            last = i
            break
    if last < 0:
        print("  FAIL: no ret found in %s -- nothing was decoded" % sys.argv[1])
        return 1
    hits = []
    for i in range(start // 4, last + 1):
        why = classify(words[i])
        if why:
            hits.append((i * 4, words[i], why))
    if hits:
        for off, w, why in hits[:10]:
            print("    0x%06x: %08x  %s" % (off, w, why))
        print("  FAIL: %d FP/SIMD word(s) in the kernel's code (0x%x..0x%x)" % (len(hits), start, last * 4 + 3))
        return 1
    print("  PASS: no FP/SIMD in the kernel's code (%d words decoded, 0x%x..0x%x)"
          % (last + 1 - start // 4, start, last * 4 + 3))
    return 0


if __name__ == "__main__":
    sys.exit(main())
