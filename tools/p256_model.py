#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""The P-256 design, in Python, before it is written in KernRift.

Verifying afterwards does not work for curve arithmetic. Jacobian coordinates are
REDUNDANT -- (X:Y:Z) and (t^2*X : t^3*Y : t*Z) are the same affine point -- so a wrong
formula produces a point that is perfectly self-consistent, converts to affine without
complaint, and only disagrees with the rest of the world. The X25519 ladder bug in this
tree was exactly that shape. So the formulas are checked here against an INDEPENDENT
affine implementation using Python's big integers, where there is no representation to
be self-consistent in.

What this checks, in the order the bugs actually happen:

  1. Montgomery multiplication mod p and mod n, against Python's (a*b) % m. This mirrors
     crypto/bignum.kr's CIOS with 32-bit limbs, which is what the KernRift side calls.
  2. Field add/sub mod p, which bignum.kr does NOT have yet and this design needs.
  3. Jacobian double and add against affine formulas -- including every degenerate case
     a random test never reaches: P + P, P + (-P), P + infinity, and doubling infinity.
  4. Shamir's trick (u1*G + u2*Q in one loop) against two separate scalar multiplies.
  5. ECDSA verification against python-cryptography's signatures, plus the refusals:
     r or s out of [1, n-1], a public key not on the curve, and a tampered message.

Run:  python3 tools/p256_model.py
"""
import hashlib
import os
import random
import sys

# --- the curve ----------------------------------------------------------------------
# NIST P-256 / secp256r1 / prime256v1. a = -3, which is why the doubling formula below
# can use the (X-Z^2)(X+Z^2) factorisation.
P  = 0xffffffff00000001000000000000000000000000ffffffffffffffffffffffff
N  = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551
A  = P - 3
B  = 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b
GX = 0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296
GY = 0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5

LIMBS = 8           # 256 bits as 32-bit limbs, matching crypto/bignum.kr
MASK32 = 0xFFFFFFFF


# --- 1. Montgomery, mirroring crypto/bignum.kr's CIOS ------------------------------------
def to_limbs(x):
    return [(x >> (32 * i)) & MASK32 for i in range(LIMBS)]


def from_limbs(a):
    return sum(l << (32 * i) for i, l in enumerate(a))


def n0inv(m0):
    """-m[0]^-1 mod 2^32 by Newton, exactly as bn_n0inv does it."""
    inv = m0 & MASK32
    for _ in range(5):
        t = (m0 * inv) & MASK32
        t = (2 - t) & MASK32
        inv = (inv * t) & MASK32
    return (-inv) & MASK32


def mont_mul(a, b, m, mp):
    """CIOS. a, b, result are limb lists in the Montgomery domain."""
    t = [0] * (LIMBS + 2)
    for i in range(LIMBS):
        bi = b[i]
        c = 0
        for j in range(LIMBS):
            pj = t[j] + a[j] * bi + c
            assert pj < 1 << 64, "the 64-bit bound the whole representation rests on"
            t[j] = pj & MASK32
            c = pj >> 32
        s = t[LIMBS] + c
        t[LIMBS] = s & MASK32
        t[LIMBS + 1] = s >> 32

        mm = (t[0] * mp) & MASK32
        c = (t[0] + mm * m[0]) >> 32
        for j in range(1, LIMBS):
            pj = t[j] + mm * m[j] + c
            t[j - 1] = pj & MASK32
            c = pj >> 32
        s2 = t[LIMBS] + c
        t[LIMBS - 1] = s2 & MASK32
        t[LIMBS] = t[LIMBS + 1] + (s2 >> 32)

    out = t[:LIMBS]
    if t[LIMBS] != 0 or from_limbs(out) >= from_limbs(m):
        out = to_limbs((from_limbs(out) - from_limbs(m)) % (1 << 256))
    return out


class Mont:
    """One modulus' Montgomery context, as the KernRift side will hold it."""

    def __init__(self, mod):
        self.mod = mod
        self.m = to_limbs(mod)
        self.mp = n0inv(mod & MASK32)
        self.rr = to_limbs((1 << (64 * LIMBS)) % mod)   # R^2 mod m, R = 2^256

    def enter(self, x):
        return mont_mul(to_limbs(x % self.mod), self.rr, self.m, self.mp)

    def leave(self, a):
        return from_limbs(mont_mul(a, to_limbs(1), self.m, self.mp))

    def mul(self, a, b):
        return mont_mul(a, b, self.m, self.mp)

    # 2. add and sub mod m -- bignum.kr has neither, and this design needs both.
    def add(self, a, b):
        s = from_limbs(a) + from_limbs(b)
        if s >= self.mod:
            s -= self.mod
        return to_limbs(s)

    def sub(self, a, b):
        d = from_limbs(a) - from_limbs(b)
        if d < 0:
            d += self.mod
        return to_limbs(d)

    def inv(self, a):
        """Fermat: a^(m-2). bn_modexp already does this and is already tested."""
        return self.enter(pow(self.leave(a), self.mod - 2, self.mod))


FP = Mont(P)
FN = Mont(N)


def check_montgomery():
    random.seed(20260818)
    for ctx, name in ((FP, "p"), (FN, "n")):
        for _ in range(400):
            x = random.randrange(ctx.mod)
            y = random.randrange(ctx.mod)
            assert ctx.leave(ctx.mul(ctx.enter(x), ctx.enter(y))) == x * y % ctx.mod
            assert ctx.leave(ctx.add(ctx.enter(x), ctx.enter(y))) == (x + y) % ctx.mod
            assert ctx.leave(ctx.sub(ctx.enter(x), ctx.enter(y))) == (x - y) % ctx.mod
        # the edges a random draw will not hit
        for x, y in ((0, 0), (1, ctx.mod - 1), (ctx.mod - 1, ctx.mod - 1), (0, ctx.mod - 1)):
            assert ctx.leave(ctx.mul(ctx.enter(x), ctx.enter(y))) == x * y % ctx.mod
            assert ctx.leave(ctx.add(ctx.enter(x), ctx.enter(y))) == (x + y) % ctx.mod
            assert ctx.leave(ctx.sub(ctx.enter(x), ctx.enter(y))) == (x - y) % ctx.mod
        print("  montgomery mod %s: 400 random + 4 edge cases agree with Python" % name)


# --- 3. the independent affine implementation, in plain Python integers ---------------
# No representation, no domain, nothing to be self-consistent in. This is the witness.
def aff_add(p1, p2):
    if p1 is None:
        return p2
    if p2 is None:
        return p1
    (x1, y1), (x2, y2) = p1, p2
    if x1 == x2 and (y1 + y2) % P == 0:
        return None
    if p1 == p2:
        lam = (3 * x1 * x1 + A) * pow(2 * y1, P - 2, P) % P
    else:
        lam = (y2 - y1) * pow(x2 - x1, P - 2, P) % P
    x3 = (lam * lam - x1 - x2) % P
    return (x3, (lam * (x1 - x3) - y1) % P)


def aff_mul(k, pt):
    r = None
    while k:
        if k & 1:
            r = aff_add(r, pt)
        pt = aff_add(pt, pt)
        k >>= 1
    return r


# --- the Jacobian formulas the KernRift side will use ---------------------------------
# Z == 0 is the point at infinity. Stored in the Montgomery domain throughout: add and
# sub are linear so they are unaffected, and only the multiplications need mont_mul.
def jac_from_affine(pt):
    if pt is None:
        return (FP.enter(1), FP.enter(1), FP.enter(0))
    return (FP.enter(pt[0]), FP.enter(pt[1]), FP.enter(1))


def jac_to_affine(j):
    X, Y, Z = j
    if from_limbs(Z) == 0:
        return None
    zi = FP.inv(Z)
    zi2 = FP.mul(zi, zi)
    zi3 = FP.mul(zi2, zi)
    return (FP.leave(FP.mul(X, zi2)), FP.leave(FP.mul(Y, zi3)))


def jac_double(j):
    """a = -3: alpha = 3(X-Z^2)(X+Z^2) saves a multiplication over 3X^2 + aZ^4."""
    X, Y, Z = j
    if from_limbs(Z) == 0:
        return j
    delta = FP.mul(Z, Z)
    gamma = FP.mul(Y, Y)
    beta = FP.mul(X, gamma)
    t = FP.mul(FP.sub(X, delta), FP.add(X, delta))
    alpha = FP.add(FP.add(t, t), t)                       # 3t
    b2 = FP.add(beta, beta)
    b4 = FP.add(b2, b2)
    b8 = FP.add(b4, b4)
    X3 = FP.sub(FP.mul(alpha, alpha), b8)
    yz = FP.add(Y, Z)
    Z3 = FP.sub(FP.sub(FP.mul(yz, yz), gamma), delta)
    g2 = FP.mul(gamma, gamma)
    g8 = FP.add(FP.add(FP.add(g2, g2), FP.add(g2, g2)),
                FP.add(FP.add(g2, g2), FP.add(g2, g2)))   # 8 gamma^2
    Y3 = FP.sub(FP.mul(alpha, FP.sub(b4, X3)), g8)
    return (X3, Y3, Z3)


def jac_add(j1, j2):
    X1, Y1, Z1 = j1
    X2, Y2, Z2 = j2
    if from_limbs(Z1) == 0:
        return j2
    if from_limbs(Z2) == 0:
        return j1
    Z1Z1 = FP.mul(Z1, Z1)
    Z2Z2 = FP.mul(Z2, Z2)
    U1 = FP.mul(X1, Z2Z2)
    U2 = FP.mul(X2, Z1Z1)
    S1 = FP.mul(FP.mul(Y1, Z2), Z2Z2)
    S2 = FP.mul(FP.mul(Y2, Z1), Z1Z1)
    if from_limbs(U1) == from_limbs(U2):
        # THE CASE A RANDOM TEST NEVER REACHES. Same x: either the same point, where the
        # addition formula divides by zero and doubling is required, or P + (-P), which
        # is infinity. Getting this wrong is invisible until someone verifies a signature
        # where it happens.
        if from_limbs(S1) != from_limbs(S2):
            return (FP.enter(1), FP.enter(1), FP.enter(0))
        return jac_double(j1)
    H = FP.sub(U2, U1)
    I = FP.add(H, H)
    I = FP.mul(I, I)
    J = FP.mul(H, I)
    r = FP.sub(S2, S1)
    r = FP.add(r, r)
    V = FP.mul(U1, I)
    X3 = FP.sub(FP.sub(FP.mul(r, r), J), FP.add(V, V))
    s1j = FP.mul(S1, J)
    Y3 = FP.sub(FP.mul(r, FP.sub(V, X3)), FP.add(s1j, s1j))
    zz = FP.add(Z1, Z2)
    Z3 = FP.mul(FP.sub(FP.sub(FP.mul(zz, zz), Z1Z1), Z2Z2), H)
    return (X3, Y3, Z3)


def check_formulas():
    random.seed(7)
    G = (GX, GY)
    pts = [aff_mul(random.randrange(1, N), G) for _ in range(40)]
    for pt in pts:
        assert jac_to_affine(jac_double(jac_from_affine(pt))) == aff_add(pt, pt)
    for i in range(0, len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        assert jac_to_affine(jac_add(jac_from_affine(a), jac_from_affine(b))) == aff_add(a, b)
    print("  jacobian double/add: 40 doubles + 39 adds agree with affine")

    # The degenerate cases, every one of which a random pair misses.
    pt = pts[0]
    jp = jac_from_affine(pt)
    inf = jac_from_affine(None)
    neg = (pt[0], (-pt[1]) % P)
    assert jac_to_affine(jac_add(jp, jp)) == aff_add(pt, pt), "P + P must fall back to doubling"
    assert jac_to_affine(jac_add(jp, jac_from_affine(neg))) is None, "P + (-P) must be infinity"
    assert jac_to_affine(jac_add(jp, inf)) == pt, "P + O must be P"
    assert jac_to_affine(jac_add(inf, jp)) == pt, "O + P must be P"
    assert jac_to_affine(jac_double(inf)) is None, "2O must be O"
    assert jac_to_affine(jac_add(inf, inf)) is None, "O + O must be O"
    # A point whose Z is not 1, so the Z-normalisation in the formulas is exercised
    # rather than skipped by every input having Z == 1.
    scaled = jac_double(jac_double(jac_from_affine(pt)))
    assert jac_to_affine(jac_add(scaled, jp)) == aff_add(aff_mul(4, pt), pt)
    print("  degenerate cases: P+P, P+(-P), P+O, O+P, 2O, O+O, and Z != 1 all correct")


# --- 4. Shamir's trick ----------------------------------------------------------------
def shamir(u1, u2, Q):
    """u1*G + u2*Q in one pass, table {O, G, Q, G+Q} indexed by the bit pair."""
    G = (GX, GY)
    tbl = [jac_from_affine(None), jac_from_affine(G), jac_from_affine(Q),
           jac_from_affine(aff_add(G, Q))]
    acc = jac_from_affine(None)
    for i in range(255, -1, -1):
        acc = jac_double(acc)
        # Bit 0 of the index is u1's bit and selects G; bit 1 is u2's and selects Q --
        # matching the table order below. Building the index the other way round is a
        # silent swap of the two scalars, which still produces a point on the curve.
        idx = (((u2 >> i) & 1) << 1) | ((u1 >> i) & 1)
        if idx:
            acc = jac_add(acc, tbl[idx])
    return jac_to_affine(acc)


def check_shamir():
    random.seed(11)
    G = (GX, GY)
    for _ in range(12):
        u1 = random.randrange(1, N)
        u2 = random.randrange(1, N)
        Q = aff_mul(random.randrange(1, N), G)
        want = aff_add(aff_mul(u1, G), aff_mul(u2, Q))
        assert shamir(u1, u2, Q) == want
    # u1 = u2 = 0 gives infinity, and a verifier must not treat that as a valid R.
    assert shamir(0, 0, aff_mul(5, G)) is None
    print("  shamir: 12 random pairs match two separate multiplies, and 0,0 is infinity")


# --- 5. ECDSA verification -------------------------------------------------------------
def on_curve(pt):
    x, y = pt
    if not (0 <= x < P and 0 <= y < P):
        return False
    return (y * y - x * x * x - A * x - B) % P == 0


def ecdsa_verify(pub, msg, r, s):
    if not (1 <= r <= N - 1 and 1 <= s <= N - 1):
        return False
    if not on_curve(pub):
        return False
    e = int.from_bytes(hashlib.sha256(msg).digest(), "big") % N
    w = pow(s, N - 2, N)
    u1 = e * w % N
    u2 = r * w % N
    R = shamir(u1, u2, pub)
    if R is None:
        return False
    return R[0] % N == r


def check_ecdsa():
    try:
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import ec, utils
    except ImportError:
        print("  ecdsa: SKIPPED (no python-cryptography)")
        return
    random.seed(3)
    ok = 0
    for i in range(25):
        key = ec.generate_private_key(ec.SECP256R1())
        msg = os.urandom(1 + i * 7)
        der = key.sign(msg, ec.ECDSA(hashes.SHA256()))
        r, s = utils.decode_dss_signature(der)
        nums = key.public_key().public_numbers()
        pub = (nums.x, nums.y)
        assert ecdsa_verify(pub, msg, r, s), "a genuine signature must verify"
        assert not ecdsa_verify(pub, msg + b"x", r, s), "a tampered message must not"
        assert not ecdsa_verify(pub, msg, r, (s + 1) % N), "a tampered s must not"
        assert not ecdsa_verify(pub, msg, (r + 1) % N, s), "a tampered r must not"
        ok += 1
    print("  ecdsa: %d python-cryptography signatures verify, and 3 tampers each refused" % ok)

    # The refusals that are about the checks rather than the arithmetic.
    key = ec.generate_private_key(ec.SECP256R1())
    nums = key.public_key().public_numbers()
    pub = (nums.x, nums.y)
    msg = b"refusals"
    r, s = utils.decode_dss_signature(key.sign(msg, ec.ECDSA(hashes.SHA256())))
    assert not ecdsa_verify(pub, msg, 0, s), "r = 0 must be refused"
    assert not ecdsa_verify(pub, msg, r, 0), "s = 0 must be refused"
    assert not ecdsa_verify(pub, msg, N, s), "r = n must be refused"
    assert not ecdsa_verify(pub, msg, r, N), "s = n must be refused"
    assert not ecdsa_verify((pub[0], (pub[1] + 1) % P), msg, r, s), "an off-curve key must be refused"
    print("  ecdsa refusals: r/s at 0 and at n, and a public key off the curve")


def main():
    print("=== P-256 design model ===")
    check_montgomery()
    check_formulas()
    check_shamir()
    check_ecdsa()
    print("=== the design holds; it can be written now ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
