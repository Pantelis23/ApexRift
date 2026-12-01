#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""gen_sha512_consts.py — derive SHA-512's constants instead of transcribing them.

FIPS 180-4 defines the 80 round constants as the first 64 bits of the fractional
parts of the cube roots of the first 80 primes, and the initial state words the
same way from the square roots of the first 8. That is 88 sixty-four-bit hex
literals, and 88 chances to introduce a typo that yields a digest which is wrong
but perfectly stable -- the kind of defect that passes every self-consistency check
and fails only against the rest of the world.

So they are computed here with exact integer arithmetic (no floating point, which
cannot represent 64 fractional bits reliably) and anchored against four published
values. Run with --check to re-verify what is in crypto/sha512.kr.
"""
import os
import re
import sys
from math import isqrt


def icbrt(n):
    """Integer cube root by Newton's method."""
    if n == 0:
        return 0
    x = 1 << ((n.bit_length() + 2) // 3 + 1)
    while True:
        y = (2 * x + n // (x * x)) // 3
        if y >= x:
            return x
        x = y


def primes(k):
    out, n = [], 2
    while len(out) < k:
        if all(n % p for p in out if p * p <= n):
            out.append(n)
        n += 1
    return out


def constants():
    P = primes(80)
    K = [icbrt(p << 192) - (icbrt(p) << 64) for p in P]
    H = [isqrt(p << 128) - (isqrt(p) << 64) for p in P[:8]]
    # SHA-384's initial state, FIPS 180-4 s5.3.4: the SAME derivation over the
    # 9th to 16th primes instead of the first eight. Derived rather than
    # transcribed for the reason the rest of this file exists -- eight 64-bit
    # literals typed by hand are eight chances to be self-consistent and wrong,
    # and a digest built on a bad IV matches nothing while looking fine.
    H384 = [isqrt(p << 128) - (isqrt(p) << 64) for p in P[8:16]]
    # Published anchors, FIPS 180-4. If these fail the derivation is wrong, not
    # the transcription.
    assert K[0] == 0x428A2F98D728AE22
    assert K[79] == 0x6C44198C4A475817
    assert H[0] == 0x6A09E667F3BCC908
    assert H[7] == 0x5BE0CD19137E2179
    assert H384[0] == 0xCBBB9D5DC1059ED8
    assert H384[7] == 0x47B5481DBEFA4FA4
    return K, H, H384


def main():
    K, H, H384 = constants()
    if "--check" in sys.argv:
        # RELATIVE TO THIS FILE, not to the caller's directory. It was
        # open("crypto/sha512.kr"), which resolves only when the caller happens to
        # stand in the tree root and raises FileNotFoundError everywhere else.
        # Back when this tree lived in apex-kr/ that meant it passed locally and
        # failed in CI on the same commit -- CI invoked the gate from the
        # repository root, one level up. The layout has since changed and the
        # tree IS the root, which would make the old bug invisible again rather
        # than fixed: it would work until the next time anything ran the gate
        # from somewhere else. Anchored to __file__, the answer does not depend
        # on the caller at all, which is the only version of this that stays
        # correct across a move.
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        src = open(os.path.join(root, "crypto/sha512.kr")).read()
        got_k = [int(m, 16) for m in re.findall(r"store64\(k \+ \d+, 0x([0-9a-f]{16})\)", src)]
        got_h = [int(m, 16) for m in
                 re.findall(r"store64\(ctx \+ SHA512_OFF_H \+ \d+, 0x([0-9a-f]{16})\)", src)]
        # BOTH INITIAL STATES, IN FILE ORDER: sha512_init comes first and
        # sha384_init follows it, so the sixteen matches split eight and eight.
        # Checking only the first eight would let SHA-384's IV drift silently,
        # and it is the one constant SHA-384 does not share with SHA-512 --
        # running the 512 IV and truncating gives a DIFFERENT function that
        # agrees with nothing.
        bad = []
        if got_k != K:
            bad.append("round constants differ (%d found)" % len(got_k))
        if got_h != H + H384:
            if len(got_h) != 16:
                bad.append("expected 16 initial words (8 for SHA-512, 8 for SHA-384), found %d"
                           % len(got_h))
            else:
                if got_h[:8] != H:
                    bad.append("SHA-512 initial state differs")
                if got_h[8:] != H384:
                    bad.append("SHA-384 initial state differs")
        if bad:
            print("=== sha512 constants: FAIL ===")
            for b in bad:
                print("  " + b)
            return 1
        print("  PASS: all 80 round constants and both initial states "
              "(SHA-512 and SHA-384) match the derivation")
        print("=== sha512 constants: PASS ===")
        return 0
    for i, v in enumerate(K):
        print("    store64(k + %d, 0x%016x)" % (i * 8, v))
    return 0


if __name__ == "__main__":
    sys.exit(main())
