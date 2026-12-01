#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""ed25519_model.py — design and verify Ed25519 before writing it in KernRift.

Same method as tools/f25519_model.py, for the same reason: this will run in a
bare-metal kernel where a wrong carry is not an error, only a number that is wrong.
It earned its keep on the field code, and Ed25519 has three parts that are each
easier to get subtly wrong than X25519's ladder:

  1. SCALAR ARITHMETIC MOD L, where L = 2^252 + 27742317777372353535851937790883648493.
     Not a nice Mersenne-like prime, so no cheap fold. The algorithm modelled here is
     TweetNaCl's `modL`, which works in base-256 limbs with SIGNED intermediates --
     available in KernRift (int8..int64, SAR/SDIV/SMOD), verified by compiling
     `i64 c = -(16*5*237); (c+128)>>8` and getting -74 in the freestanding kernel.
  2. TWISTED EDWARDS POINT ARITHMETIC in extended coordinates, cross-checked here
     against a plain affine implementation so a wrong formula cannot hide behind
     projective equivalence -- the exact trap that let X25519's ladder agree with
     itself while being wrong.
  3. POINT DECOMPRESSION, which needs a modular square root and a sign convention.
     Getting the sign backwards yields a valid point that is the negation of the
     intended one, and signatures then verify against nothing.

Ground truth is RFC 8032's own test vectors plus python-cryptography.
"""
import hashlib
import sys

P = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = (-121665 * pow(121666, P - 2, P)) % P
I = pow(2, (P - 1) // 4, P)                     # sqrt(-1) mod p


# --- scalar arithmetic mod L -----------------------------------------------------
#
# L's little-endian byte limbs, which the reduction subtracts multiples of.
L_LIMBS = [0xED, 0xD3, 0xF5, 0x5C, 0x1A, 0x63, 0x12, 0x58,
           0xD6, 0x9C, 0xF7, 0xA2, 0xDE, 0xF9, 0xDE, 0x14,
           0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
           0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10]


def mod_l(x):
    """Reduce a 64-limb base-256 value mod L, TweetNaCl's algorithm.

    Walks the high limbs down, and for each one subtracts that limb's contribution
    times L from the 32 limbs below it, keeping every limb near [-128,128) with a
    signed carry. THE SIGNED CARRY IS THE POINT: `x[j] += carry - 16*x[i]*L[...]`
    goes negative routinely, and `(x[j]+128) >> 8` must be an ARITHMETIC shift for
    the carry to be right. An unsigned shift here produces a huge positive carry and
    a result that is wrong only for some inputs.
    """
    x = list(x)
    for i in range(63, 31, -1):
        carry = 0
        j = i - 32
        while j < i - 12:
            x[j] += carry - 16 * x[i] * L_LIMBS[j - (i - 32)]
            carry = (x[j] + 128) >> 8
            x[j] -= carry * 256
            j += 1
        x[j] += carry
        x[i] = 0
    carry = 0
    for j in range(32):
        x[j] += carry - (x[31] >> 4) * L_LIMBS[j]
        carry = x[j] >> 8
        x[j] &= 255
    for j in range(32):
        x[j] -= carry * L_LIMBS[j]
    r = []
    for j in range(32):
        x[j + 1] += x[j] >> 8
        r.append(x[j] & 255)
    return r


def sc_reduce(b64):
    return bytes(mod_l(list(b64)))


def sc_muladd(a32, b32, c32):
    """(a*b + c) mod L, from 32-byte little-endian inputs."""
    a = list(a32)
    b = list(b32)
    x = [0] * 64
    for i in range(32):
        for j in range(32):
            x[i + j] += a[i] * b[j]
    for i in range(32):
        x[i] += c32[i]
    return bytes(mod_l(x))


# --- points, twisted Edwards -----------------------------------------------------
#
# Extended coordinates (X:Y:Z:T) with x = X/Z, y = Y/Z, xy = T/Z. This is what the
# KernRift port uses, so it is what gets modelled -- and it is cross-checked against
# affine arithmetic below, because two projective points can be equal while the
# formulas that produced them are wrong.
def ext_add(p1, p2):
    X1, Y1, Z1, T1 = p1
    X2, Y2, Z2, T2 = p2
    A = (Y1 - X1) * (Y2 - X2) % P
    B = (Y1 + X1) * (Y2 + X2) % P
    C = T1 * 2 * D * T2 % P
    Dd = Z1 * 2 * Z2 % P
    E = (B - A) % P
    F = (Dd - C) % P
    G = (Dd + C) % P
    H = (B + A) % P
    return (E * F % P, G * H % P, F * G % P, E * H % P)


def ext_double(p1):
    return ext_add(p1, p1)


def ext_to_affine(p):
    X, Y, Z, _ = p
    zi = pow(Z, P - 2, P)
    return (X * zi % P, Y * zi % P)


def affine_add(p1, p2):
    """Plain affine twisted Edwards addition -- the independent cross-check."""
    x1, y1 = p1
    x2, y2 = p2
    den = pow(1 + D * x1 * x2 * y1 * y2, P - 2, P)
    x3 = (x1 * y2 + x2 * y1) * den % P
    den2 = pow(1 - D * x1 * x2 * y1 * y2, P - 2, P)
    y3 = (y1 * y2 + x1 * x2) * den2 % P
    return (x3, y3)


BY = 4 * pow(5, P - 2, P) % P
BX = None       # filled in by recover_x


def recover_x(y, sign):
    """x from y on the curve, with `sign` selecting which root.

    x^2 = (y^2 - 1) / (d*y^2 + 1). The square root uses the p = 5 mod 8 recipe, so
    the candidate may be off by a factor of sqrt(-1); that is checked and corrected,
    and a y with no root at all is rejected rather than silently accepted.
    """
    xx = (y * y - 1) * pow(D * y * y + 1, P - 2, P) % P
    x = pow(xx, (P + 3) // 8, P)
    if x * x % P != xx % P:
        x = x * I % P
    if x * x % P != xx % P:
        return None                     # y is not on the curve
    if x % 2 != sign:
        x = P - x
    return x


BX = recover_x(BY, 0)
B_EXT = (BX, BY, 1, BX * BY % P)


def scalarmult(p, e):
    """Double-and-add over the extended point. Not constant time; see the note in
    the KernRift file about where that matters and where it does not."""
    q = (0, 1, 1, 0)                    # the neutral element
    for i in range(255, -1, -1):
        q = ext_double(q)
        if (e >> i) & 1:
            q = ext_add(q, p)
    return q


def encode_point(p):
    x, y = ext_to_affine(p)
    b = bytearray(y.to_bytes(32, "little"))
    b[31] |= (x & 1) << 7               # the sign of x rides in bit 255
    return bytes(b)


def decode_point(b):
    y = int.from_bytes(b, "little") & ((1 << 255) - 1)
    if y >= P:
        return None                     # non-canonical y is rejected
    sign = b[31] >> 7
    x = recover_x(y, sign)
    if x is None:
        return None
    return (x, y, 1, x * y % P)


# --- the scheme ------------------------------------------------------------------
def secret_expand(sk32):
    h = hashlib.sha512(sk32).digest()
    a = bytearray(h[:32])
    a[0] &= 248
    a[31] &= 127
    a[31] |= 64
    return int.from_bytes(bytes(a), "little"), h[32:]


def publickey(sk32):
    a, _ = secret_expand(sk32)
    return encode_point(scalarmult(B_EXT, a))


def sign(sk32, msg):
    a, prefix = secret_expand(sk32)
    A = encode_point(scalarmult(B_EXT, a))
    r = sc_reduce(hashlib.sha512(prefix + msg).digest())
    R = encode_point(scalarmult(B_EXT, int.from_bytes(r, "little")))
    k = sc_reduce(hashlib.sha512(R + A + msg).digest())
    S = sc_muladd(k, int.to_bytes(a, 32, "little"), r)
    return R + S


def verify(pk32, msg, sig):
    if len(sig) != 64:
        return False
    R = sig[:32]
    S = int.from_bytes(sig[32:], "little")
    if S >= L:
        return False                    # non-canonical S is rejected
    A = decode_point(pk32)
    Rp = decode_point(R)
    if A is None or Rp is None:
        return False
    k = int.from_bytes(sc_reduce(hashlib.sha512(R + pk32 + msg).digest()), "little")
    lhs = ext_to_affine(scalarmult(B_EXT, S))
    rhs = ext_to_affine(ext_add(Rp, scalarmult(A, k)))
    return lhs == rhs


def main():
    fails = []

    # 0. Constants.
    if D != 37095705934669439343138083508754565189542113879843219016388785533085940283555:
        fails.append("d is wrong")
    else:
        print("  PASS: d = -121665/121666 matches the published value")
    if (I * I - (P - 1)) % P != 0:
        fails.append("sqrt(-1) is wrong")
    else:
        print("  PASS: sqrt(-1) squares to -1")
    if BX != 15112221349535400772501151409588531511454012693041857206046113283949847762202:
        fails.append("base point x is wrong: %d" % BX)
    else:
        print("  PASS: base point recovered from y matches the published x")

    # 1. mod_l against Python's %, including the awkward inputs.
    import random
    rng = random.Random(20260817)
    bad = 0
    cases = [0, 1, L - 1, L, L + 1, 2**512 - 1, 2**256, 2**252]
    cases += [rng.randrange(2**512) for _ in range(300)]
    for v in cases:
        limbs = list(v.to_bytes(64, "little"))
        got = int.from_bytes(sc_reduce(limbs), "little")
        if got != v % L:
            bad += 1
    if bad:
        fails.append("mod_l: %d/%d wrong" % (bad, len(cases)))
    else:
        print("  PASS: mod_l matches Python's %% L (%d cases incl. L-1, L, L+1, 2^512-1)"
              % len(cases))

    # 2. sc_muladd.
    bad = 0
    for _ in range(200):
        a = rng.randrange(L)
        b = rng.randrange(L)
        c = rng.randrange(L)
        got = int.from_bytes(
            sc_muladd(a.to_bytes(32, "little"), b.to_bytes(32, "little"),
                      c.to_bytes(32, "little")), "little")
        if got != (a * b + c) % L:
            bad += 1
    if bad:
        fails.append("sc_muladd: %d/200 wrong" % bad)
    else:
        print("  PASS: sc_muladd computes (a*b + c) mod L (200 random triples)")

    # 3. THE EXTENDED FORMULAS AGAINST AFFINE. This is the check that would have
    #    caught the X25519 ladder bug: projective coordinates let a wrong formula
    #    produce a point that is self-consistent.
    bad = 0
    pts = [scalarmult(B_EXT, rng.randrange(1, L)) for _ in range(12)]
    for i in range(len(pts) - 1):
        e = ext_to_affine(ext_add(pts[i], pts[i + 1]))
        a = affine_add(ext_to_affine(pts[i]), ext_to_affine(pts[i + 1]))
        if e != a:
            bad += 1
        dbl = ext_to_affine(ext_double(pts[i]))
        aff = affine_add(ext_to_affine(pts[i]), ext_to_affine(pts[i]))
        if dbl != aff:
            bad += 1
    if bad:
        fails.append("extended vs affine: %d disagreements" % bad)
    else:
        print("  PASS: extended-coordinate add and double match affine arithmetic")

    # 4. Encode/decode round trip, and rejection of a y off the curve.
    bad = 0
    for p in pts:
        if ext_to_affine(decode_point(encode_point(p))) != ext_to_affine(p):
            bad += 1
    if bad:
        fails.append("point round trip: %d wrong" % bad)
    else:
        print("  PASS: point encode/decode round trip, sign bit included")
    offcurve = 0
    for _ in range(200):
        cand = rng.randrange(P).to_bytes(32, "little")
        if decode_point(cand) is None:
            offcurve += 1
    if offcurve == 0:
        fails.append("decode never rejected anything -- the curve check is absent")
    else:
        print("  PASS: decode rejects %d/200 random y values as off-curve" % offcurve)

    # 5. RFC 8032 s7.1 test vectors.
    VEC = [
        ("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
         "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
         "",
         "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555f"
         "b8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"),
        ("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
         "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
         "72",
         "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da0"
         "85ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"),
        ("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
         "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
         "af82",
         "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac1"
         "8ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"),
    ]
    bad = 0
    for skh, pkh, msgh, sigh in VEC:
        sk = bytes.fromhex(skh)
        msg = bytes.fromhex(msgh)
        if publickey(sk).hex() != pkh:
            bad += 1
            fails.append("public key differs for %s" % skh[:8])
        if sign(sk, msg).hex() != sigh:
            bad += 1
            fails.append("signature differs for %s" % skh[:8])
        if not verify(bytes.fromhex(pkh), msg, bytes.fromhex(sigh)):
            bad += 1
            fails.append("verify rejected a valid RFC signature")
    if not bad:
        print("  PASS: all 3 RFC 8032 vectors -- public key, signature and verify")

    # 6. Verification must REJECT. A suite that only checks acceptance passes with
    #    `return True`.
    sk = bytes.fromhex(VEC[1][0])
    pk = bytes.fromhex(VEC[1][1])
    msg = bytes.fromhex(VEC[1][2])
    sig = bytearray(bytes.fromhex(VEC[1][3]))
    if verify(pk, b"\x00" + msg, bytes(sig)):
        fails.append("verify accepted a modified message")
    flipped = bytearray(sig); flipped[0] ^= 1
    if verify(pk, msg, bytes(flipped)):
        fails.append("verify accepted a corrupted R")
    flipped = bytearray(sig); flipped[63] ^= 1
    if verify(pk, msg, bytes(flipped)):
        fails.append("verify accepted a corrupted S")
    badpk = bytearray(pk); badpk[0] ^= 1
    if verify(bytes(badpk), msg, bytes(sig)):
        fails.append("verify accepted a wrong public key")
    # S >= L must be refused, which is the malleability check.
    big = bytearray(sig[:32]) + bytearray(L.to_bytes(32, "little"))
    if verify(pk, msg, bytes(big)):
        fails.append("verify accepted S == L (malleable)")
    if not any("accepted" in f for f in fails):
        print("  PASS: verify rejects a modified message, corrupted R, corrupted S,")
        print("        wrong public key, and a non-canonical S == L")

    # 7. Cross-check the whole thing against python-cryptography.
    try:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import (
            Ed25519PrivateKey, Ed25519PublicKey)
        bad = 0
        for _ in range(20):
            sk = bytes(rng.randrange(256) for _ in range(32))
            m = bytes(rng.randrange(256) for _ in range(rng.randrange(0, 200)))
            k = Ed25519PrivateKey.from_private_bytes(sk)
            from cryptography.hazmat.primitives import serialization
            ref_pk = k.public_key().public_bytes(
                serialization.Encoding.Raw, serialization.PublicFormat.Raw)
            if publickey(sk) != ref_pk or sign(sk, m) != k.sign(m):
                bad += 1
        if bad:
            fails.append("python-cryptography disagrees on %d/20 random keys" % bad)
        else:
            print("  PASS: 20 random keys and messages agree with python-cryptography")
    except ImportError:
        print("  SKIP: python-cryptography absent, RFC vectors are the only anchor")

    print()
    if fails:
        print("=== ed25519 model: FAIL ===")
        for f in fails[:12]:
            print("  " + f)
        return 1
    print("=== ed25519 model: PASS -- safe to transcribe to KernRift ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
