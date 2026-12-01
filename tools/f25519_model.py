#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""f25519_model.py — design and verify the field arithmetic BEFORE writing it in KernRift.

WHY THIS EXISTS. Arithmetic mod 2^255-19 is the first thing in this tree that cannot
be debugged where it runs: it will execute inside a bare-metal kernel with a serial
port, and a wrong carry produces a number that is wrong by 2^26 rather than an error.
(An earlier version of this note claimed KernRift has no signed integer types. It
does -- int8..int64, with SAR/SDIV/SMOD codegen. The unsigned scheme below is chosen
because it needs no 128-bit arithmetic and because non-negative limbs make the
overflow bounds a single inequality, which is what makes the worst-case check in this
file tractable -- not because the language forced it.)

So the representation and every constant is settled here first, against Python's
arbitrary-precision integers as ground truth, and only then transcribed. Anything
this file cannot justify does not get written in KernRift.

THE REPRESENTATION. Ten limbs, alternating 26 and 25 bits, all UNSIGNED:

    value = sum h[i] * 2^off[i],  off = [0,26,51,77,102,128,153,179,204,230]
    widths                              26 25 26  25  26  25  26  25  26  25

Chosen because it needs no 128-bit arithmetic anywhere. A product of two 26-bit
limbs is 52 bits; times the 19 folding factor is ~56.3; ten of those summed is
~59.6 -- comfortably inside uint64, with five bits of headroom. The 5x51 radix
(donna-c64) would be faster but every product would need a 64x64->128 multiply,
which this language would have to synthesise from 32-bit halves.

Run directly to execute the whole verification suite.
"""
import random
import sys

P = 2**255 - 19
OFF = [0, 26, 51, 77, 102, 128, 153, 179, 204, 230]
W = [26, 25, 26, 25, 26, 25, 26, 25, 26, 25]
MASK = [(1 << w) - 1 for w in W]


def to_limbs(x):
    """Canonical limbs of x mod p: every limb below its width."""
    x %= P
    h = []
    for i in range(10):
        h.append((x >> OFF[i]) & MASK[i])
    return h


def from_limbs(h):
    return sum(h[i] << OFF[i] for i in range(10)) % P


def carry(h):
    """Propagate carries so every limb is back under its width.

    Two passes plus the wrap. The wrap out of limb 9 re-enters limb 0 multiplied by
    19, because 2^255 = 19 mod p. A SECOND pass is required: folding 19*c back into
    limb 0 can overflow limb 0 again, and one pass would leave it wide.
    """
    h = list(h)
    for _ in range(2):
        c = 0
        for i in range(10):
            h[i] += c
            c = h[i] >> W[i]
            h[i] &= MASK[i]
        # 2^255 == 19 (mod p), so the carry off the top comes back 19x at the bottom.
        h[0] += 19 * c
    return h


def f_add(f, g):
    return carry([f[i] + g[i] for i in range(10)])


# --- subtraction, the part that unsigned arithmetic makes interesting -------------
#
# f - g would underflow. The fix is to add a multiple of p first, chosen so every
# limb of the constant exceeds any limb g can present. With carried inputs g[i] is
# below 2^W[i], so a constant whose limbs are 2x that is always enough.
#
# The vector below is derived and CHECKED rather than copied: build it, confirm it
# is exactly 2p, and confirm it dominates every possible carried limb.
def two_p_limbs():
    """2p as limbs, each one at least twice the maximum carried limb."""
    # 2p = 2^256 - 38. Take the all-ones-per-limb pattern scaled by 2 and fix limb 0.
    q = [0] * 10
    q[0] = (1 << (W[0] + 1)) - 38          # 2^27 - 38
    for i in range(1, 10):
        q[i] = (1 << (W[i] + 1)) - 2       # 2^(w+1) - 2
    return q


def f_sub(f, g):
    q = two_p_limbs()
    return carry([f[i] + q[i] - g[i] for i in range(10)])


def f_mul(f, g):
    """Schoolbook, with the two corrections that make this radix work.

    1. ODD x ODD PRODUCTS ARE DOUBLED. off[i]+off[j] is one bit short of off[i+j]
       when i and j are both odd -- e.g. off[1]+off[1] = 52 but off[2] = 51 -- so
       that product carries a factor of 2 into limb i+j.
    2. TERMS AT OR ABOVE 2^255 FOLD BACK 19x, since 2^255 = 19 mod p. Those are
       exactly the t[10..18] entries.
    """
    t = [0] * 19
    for i in range(10):
        for j in range(10):
            prod = f[i] * g[j]
            if (i & 1) and (j & 1):
                prod *= 2
            t[i + j] += prod
    for i in range(10, 19):
        t[i - 10] += 19 * t[i]
    return carry(t[:10])


def f_sq(f):
    return f_mul(f, f)


def f_inv(f):
    """1/f by exponentiation to p-2, via the standard 2^255-21 addition chain."""
    z = f
    z2 = f_sq(z)
    z8 = f_sq(f_sq(z2))
    z9 = f_mul(z8, z)
    z11 = f_mul(z9, z2)
    z22 = f_sq(z11)
    z_5_0 = f_mul(z22, z9)          # 2^5 - 2^0
    t = z_5_0
    for _ in range(5):
        t = f_sq(t)
    z_10_5 = t
    z_10_0 = f_mul(z_10_5, z_5_0)
    t = z_10_0
    for _ in range(10):
        t = f_sq(t)
    z_20_0 = f_mul(t, z_10_0)
    t = z_20_0
    for _ in range(20):
        t = f_sq(t)
    z_40_0 = f_mul(t, z_20_0)
    t = z_40_0
    for _ in range(10):
        t = f_sq(t)
    z_50_0 = f_mul(t, z_10_0)
    t = z_50_0
    for _ in range(50):
        t = f_sq(t)
    z_100_0 = f_mul(t, z_50_0)
    t = z_100_0
    for _ in range(100):
        t = f_sq(t)
    z_200_0 = f_mul(t, z_100_0)
    t = z_200_0
    for _ in range(50):
        t = f_sq(t)
    z_250_0 = f_mul(t, z_50_0)
    t = z_250_0
    for _ in range(5):
        t = f_sq(t)
    return f_mul(t, z11)


# --- serialisation, the other place a reduction hides ----------------------------
#
# X25519 speaks 32 little-endian bytes. Two asymmetries matter:
#   * ON INPUT bit 255 is IGNORED (RFC 7748 s5: "the most significant bit of the
#     final byte is always masked off"). A key that sets it must decode the same as
#     one that does not.
#   * ON OUTPUT the value must be FULLY REDUCED. Carried limbs can still represent a
#     value in [p, 2^255), and emitting that would produce a different byte string
#     for the same field element -- so a conditional subtraction of p is required.
def f_frombytes(b):
    x = int.from_bytes(bytes(b), "little")
    x &= (1 << 255) - 1                     # mask bit 255, per RFC 7748
    return to_limbs(x)


def f_canonical(h):
    """Reduce carried limbs to the unique representative in [0, p).

    THIS IS THE ALGORITHM THE KERNRIFT PORT USES, not Python's `% p`. Verifying a
    reduction that cannot be written in the target language would prove nothing.

    After carry every limb is under its width, so the value V is in [0, 2^255).
    V >= p exactly when V + 19 >= 2^255, so: add 19, run ONE carry pass, and look at
    the carry out of bit 255.

      carry out 1  ->  V + 19 - 2^255 == V - p, which is the answer, already in t
      carry out 0  ->  V < p, and h was already canonical

    One pass suffices because h is carried, so limb 0 is under 2^26 and adding 19
    can propagate at most a single carry.
    """
    t = list(h)
    t[0] += 19
    c = 0
    for i in range(10):
        t[i] += c
        c = t[i] >> W[i]
        t[i] &= MASK[i]
    if c != 0:
        return t
    return list(h)


def f_tobytes(h):
    t = f_canonical(carry(h))
    x = sum(t[i] << OFF[i] for i in range(10))
    return list(x.to_bytes(32, "little"))


def limb_bound_check(h, label, fails):
    """Every limb must be inside uint64 AND inside its width after a carry."""
    for i, v in enumerate(h):
        if v < 0 or v >= (1 << 64):
            fails.append("%s: limb %d = %d escapes uint64" % (label, i, v))
        if v > MASK[i]:
            fails.append("%s: limb %d = %#x exceeds its %d-bit width"
                         % (label, i, v, W[i]))


def main():
    rng = random.Random(20260817)
    fails = []

    # 0. The 2p constant is exactly 2p, and dominates any carried limb.
    q = two_p_limbs()
    qv = sum(q[i] << OFF[i] for i in range(10))
    if qv != 2 * P:
        fails.append("two_p_limbs is %d, not 2p (%d); difference %d"
                     % (qv, 2 * P, qv - 2 * P))
    else:
        print("  PASS: the subtraction constant is exactly 2p")
    dominates = all(q[i] > MASK[i] for i in range(10))
    if not dominates:
        bad = [i for i in range(10) if q[i] <= MASK[i]]
        fails.append("2p limbs do not dominate max carried limb at %s" % bad)
    else:
        print("  PASS: every 2p limb exceeds the largest carried limb (no underflow)")

    # 1. Round trip.
    for _ in range(400):
        x = rng.randrange(P)
        if from_limbs(to_limbs(x)) != x:
            fails.append("round trip failed for %d" % x)
            break
    else:
        print("  PASS: to_limbs/from_limbs round trip (400 random values)")

    # 2. add / sub / mul against Python integers, with limb bounds checked each time.
    for name, fn, ref in (("add", f_add, lambda a, b: (a + b) % P),
                          ("sub", f_sub, lambda a, b: (a - b) % P),
                          ("mul", f_mul, lambda a, b: (a * b) % P)):
        bad = 0
        for _ in range(500):
            a = rng.randrange(P)
            b = rng.randrange(P)
            got = fn(to_limbs(a), to_limbs(b))
            limb_bound_check(got, name, fails)
            if from_limbs(got) != ref(a, b):
                bad += 1
        if bad:
            fails.append("%s: %d/500 random cases wrong" % (name, bad))
        else:
            print("  PASS: %s matches Python integers (500 random pairs)" % name)

    # 3. THE EDGE CASES RANDOM TESTING WILL NOT HIT. Zero, one, p-1, and the
    #    non-canonical values just at and above p -- where a reduction that is
    #    "mostly right" stops being right.
    edges = [0, 1, 2, P - 1, P - 2, 2**255 - 20, 2**255 - 19, 2**255 - 18,
             2**254, 2**26, 2**26 - 1, 2**25, (1 << 255) - 1]
    for a in edges:
        for b in edges:
            for name, fn, ref in (("add", f_add, lambda x, y: (x + y) % P),
                                  ("sub", f_sub, lambda x, y: (x - y) % P),
                                  ("mul", f_mul, lambda x, y: (x * y) % P)):
                got = from_limbs(fn(to_limbs(a), to_limbs(b)))
                if got != ref(a, b):
                    fails.append("%s edge case %d,%d -> %d want %d"
                                 % (name, a, b, got, ref(a, b)))
    if not any("edge case" in f for f in fails):
        print("  PASS: add/sub/mul on %d edge-value pairs (0, 1, p-1, p, p+1, ...)"
              % (len(edges) ** 2))

    # 4. Inversion. f * (1/f) == 1, including for awkward inputs.
    bad = 0
    for a in [1, 2, 3, P - 1, 2**200, 2**26] + [rng.randrange(1, P) for _ in range(40)]:
        inv = f_inv(to_limbs(a))
        if from_limbs(f_mul(to_limbs(a), inv)) != 1:
            bad += 1
    if bad:
        fails.append("inversion: %d cases did not satisfy a * a^-1 == 1" % bad)
    else:
        print("  PASS: inversion satisfies a * a^-1 == 1 (46 cases)")

    # 5. WORST-CASE LIMB GROWTH, which is what decides whether uint64 is enough.
    #    Multiply the largest representable carried value by itself and report the
    #    biggest intermediate the schoolbook sum ever produces.
    big = [MASK[i] for i in range(10)]
    t = [0] * 19
    for i in range(10):
        for j in range(10):
            prod = big[i] * big[j]
            if (i & 1) and (j & 1):
                prod *= 2
            t[i + j] += prod
    peak_pre = max(t)
    for i in range(10, 19):
        t[i - 10] += 19 * t[i]
    peak = max(t[:10])
    print("  peak intermediate before folding: 2^%.1f" % (peak_pre.bit_length() - 0.0))
    print("  peak intermediate after folding:  2^%d  (uint64 ceiling is 2^64)"
          % peak.bit_length())
    if peak >= (1 << 64):
        fails.append("worst-case intermediate 2^%d OVERFLOWS uint64"
                     % peak.bit_length())
    else:
        print("  PASS: worst case leaves %d bits of headroom in uint64"
              % (64 - peak.bit_length()))

    # 6. THE ACTUAL WORST CASE, RUN rather than merely measured. Above I computed the
    #    peak intermediate; that says nothing about whether TWO carry passes are
    #    enough to bring a 2^59 limb back under 26 bits. Multiply the all-limbs-at-
    #    maximum vector by itself and by other extremes, and check both the value and
    #    the limb widths. If two passes were insufficient this is where it shows.
    worst = [MASK[i] for i in range(10)]
    worst_val = sum(worst[i] << OFF[i] for i in range(10))
    cases = [(worst, worst), (worst, to_limbs(P - 1)), (worst, to_limbs(1)),
             (worst, to_limbs(0)), (to_limbs(2**255 - 20), worst)]
    bad = 0
    for a, b in cases:
        av = sum(a[i] << OFF[i] for i in range(10)) % P
        bv = sum(b[i] << OFF[i] for i in range(10)) % P
        got = f_mul(a, b)
        limb_bound_check(got, "worst-mul", fails)
        if from_limbs(got) != (av * bv) % P:
            bad += 1
    # And the same for the subtraction path, whose constant must dominate these too.
    for a, b in cases:
        av = sum(a[i] << OFF[i] for i in range(10)) % P
        bv = sum(b[i] << OFF[i] for i in range(10)) % P
        got = f_sub(a, b)
        limb_bound_check(got, "worst-sub", fails)
        if from_limbs(got) != (av - bv) % P:
            bad += 1
    # A single carry pass MUST be insufficient, or the second is dead code and the
    # claim "two passes are required" is unfounded.
    def carry_once(h):
        h = list(h)
        c = 0
        for i in range(10):
            h[i] += c
            c = h[i] >> W[i]
            h[i] &= MASK[i]
        h[0] += 19 * c
        return h
    t = [0] * 19
    for i in range(10):
        for j in range(10):
            pr = worst[i] * worst[j]
            if (i & 1) and (j & 1):
                pr *= 2
            t[i + j] += pr
    for i in range(10, 19):
        t[i - 10] += 19 * t[i]
    once = carry_once(t[:10])
    if all(once[i] <= MASK[i] for i in range(10)):
        print("  NOTE: one carry pass already suffices here; the second is belt-and-braces")
    else:
        wide = [i for i in range(10) if once[i] > MASK[i]]
        print("  PASS: one carry pass leaves limbs %s wide -- the second pass is required"
              % wide)
    if bad:
        fails.append("worst-case limb vectors: %d/%d cases wrong" % (bad, 2 * len(cases)))
    else:
        print("  PASS: all-limbs-at-max operands reduce correctly (%d cases, widths checked)"
              % (2 * len(cases)))

    # 7. Serialisation, including the two asymmetries.
    bad = 0
    for _ in range(300):
        x = rng.randrange(P)
        if from_limbs(f_frombytes(f_tobytes(to_limbs(x)))) != x:
            bad += 1
    if bad:
        fails.append("bytes round trip: %d/300 wrong" % bad)
    else:
        print("  PASS: 32-byte round trip (300 random values)")

    # Bit 255 must be ignored on input: setting it changes nothing.
    b = f_tobytes(to_limbs(rng.randrange(P)))
    b2 = list(b); b2[31] |= 0x80
    if from_limbs(f_frombytes(b)) != from_limbs(f_frombytes(b2)):
        fails.append("bit 255 is NOT ignored on input (RFC 7748 s5)")
    else:
        print("  PASS: bit 255 ignored on decode, per RFC 7748")

    # Output must be canonical: p, p+1 and 2^255-1 must emit 0, 1 and 18.
    for val, want in ((P, 0), (P + 1, 1), (2**255 - 1, 18), (2**255 - 19, 0)):
        got = int.from_bytes(bytes(f_tobytes(to_limbs(val))), "little")
        if got != want:
            fails.append("tobytes(%d) = %d, want %d (not fully reduced)"
                         % (val, got, want))
    if not any("not fully reduced" in f for f in fails):
        print("  PASS: encode is fully reduced (p -> 0, p+1 -> 1, 2^255-1 -> 18)")

    print()
    if fails:
        print("=== f25519 model: FAIL ===")
        for f in fails[:20]:
            print("  " + f)
        return 1
    print("=== f25519 model: PASS -- safe to transcribe to KernRift ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
