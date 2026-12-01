#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""The short-Weierstrass ECDSA design, parameterised by curve, in Python.

    ec_model.py            check both curves
    ec_model.py p384       one of them

WHY THIS EXISTS, and it is the same argument tools/p256_model.py makes for the
curve it models: VERIFYING AFTERWARDS DOES NOT WORK FOR CURVE ARITHMETIC.
Jacobian coordinates are redundant -- (X:Y:Z) and (t^2 X : t^3 Y : tZ) are the
same affine point -- so a wrong formula yields a point that is self-consistent,
converts to affine without complaint, and disagrees only with the rest of the
world. A self-check cannot see that. Something that already knows the answer
has to.

WHY IT IS PARAMETERISED RATHER THAN COPIED. P-256 and P-384 are both short
Weierstrass curves with **a = -3**, which is the property the doubling formula
below is factored around. Every line of the point arithmetic is therefore
identical between them and only the field changes. Copying it would mean two
copies of the formulas p256_model.py's header records TWO REAL BUGS in -- the
doubling subtracting 4*beta where the formula wants 8, and Shamir's index built
against the wrong table order -- and the second copy would not have been
checked by the thing that caught them.

WHAT MAKES THIS STRONGER THAN THE ORIGINAL MODEL. p256_model.py had nothing to
compare a full verification against, so it checked its parts. `cryptography` is
installed here, so this checks the WHOLE of ecdsa_verify against a real
implementation on real signatures -- and then runs the identical code on P-256,
where the answers have been known-good since 2026-08-18. A parameterisation
that broke P-256 would be caught before it was ever believed about P-384.
"""
import sys

MASK32 = 0xFFFFFFFF


class Curve:
    def __init__(self, name, p, n, b, gx, gy, nbytes):
        self.name = name
        self.p = p
        self.n = n
        self.a = p - 3          # both curves; the doubling below depends on it
        self.b = b
        self.gx = gx
        self.gy = gy
        self.nbytes = nbytes
        # 32-bit limbs in 64-bit words, matching crypto/bignum.kr. The bound
        # that representation rests on is asserted inside mont_mul.
        self.limbs = nbytes * 8 // 32


P256 = Curve(
    "p256",
    0xffffffff00000001000000000000000000000000ffffffffffffffffffffffff,
    0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551,
    0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b,
    0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296,
    0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5,
    32,
)

# NIST P-384 / secp384r1. FIPS 186-4 D.1.2.4.
P384 = Curve(
    "p384",
    0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff,
    0xffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973,
    0xb3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef,
    0xaa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7,
    0x3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f,
    48,
)


def to_limbs(c, x):
    return [(x >> (32 * i)) & MASK32 for i in range(c.limbs)]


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


def mont_mul(c, a, b, m, mp):
    """CIOS, mirroring crypto/bignum.kr's bn_mont_mul."""
    L = c.limbs
    t = [0] * (L + 2)
    for i in range(L):
        bi = b[i]
        carry = 0
        for j in range(L):
            pj = t[j] + a[j] * bi + carry
            # THE BOUND THE WHOLE REPRESENTATION RESTS ON. (2^32-1)^2 plus two
            # carries is exactly 2^64-1, with nothing to spare -- which is why
            # bignum.kr uses 32-bit limbs in 64-bit words and not 64-bit limbs.
            assert pj < 1 << 64, "limb product overflowed a 64-bit word"
            t[j] = pj & MASK32
            carry = pj >> 32
        s = t[L] + carry
        t[L] = s & MASK32
        t[L + 1] = s >> 32

        u = (t[0] * mp) & MASK32
        carry = 0
        pj = t[0] + u * m[0] + carry
        carry = pj >> 32
        for j in range(1, L):
            pj = t[j] + u * m[j] + carry
            assert pj < 1 << 64, "reduction product overflowed a 64-bit word"
            t[j - 1] = pj & MASK32
            carry = pj >> 32
        s = t[L] + carry
        t[L - 1] = s & MASK32
        t[L] = t[L + 1] + (s >> 32)
    # THE TOP WORD IS PART OF THE RESULT, and leaving it out is how the first
    # version of this model was wrong on 466 of 2000 random pairs while looking
    # perfectly reasonable. CIOS leaves a value below 2n spread over t[0..L],
    # so t[L] can be 1 -- and a comparison against n that ignores it decides
    # the conditional subtraction on the low limbs alone.
    #
    # bn_mont_mul does it right and this now mirrors it exactly: a non-zero top
    # word means the value exceeds 2^(32L) > n, so subtract without comparing;
    # only when it is zero does the comparison decide.
    r = t[:L]
    if t[L] != 0:
        r = to_limbs(c, from_limbs(r) - from_limbs(m))
    elif from_limbs(r) >= from_limbs(m):
        r = to_limbs(c, from_limbs(r) - from_limbs(m))
    return r


class Field:
    """Montgomery arithmetic modulo one modulus, in limb form."""

    def __init__(self, c, mod):
        self.c = c
        self.mod = mod
        self.m = to_limbs(c, mod)
        self.mp = n0inv(self.m[0])
        # R^2 mod m, where R = 2^(32*limbs) -- what bn_mont_rr computes by
        # doubling, here by a modular power because Python has one.
        self.rr = to_limbs(c, pow(2, 2 * 32 * c.limbs, mod))

    def mul(self, a, b):
        return mont_mul(self.c, a, b, self.m, self.mp)

    def enter(self, x):
        return self.mul(to_limbs(self.c, x % self.mod), self.rr)

    def leave(self, a):
        return from_limbs(self.mul(a, to_limbs(self.c, 1)))

    def add(self, a, b):
        return to_limbs(self.c, (from_limbs(a) + from_limbs(b)) % self.mod)

    def sub(self, a, b):
        return to_limbs(self.c, (from_limbs(a) - from_limbs(b)) % self.mod)

    def inv(self, a):
        """Fermat: a^(m-2). The kernel does the same, for the same reason --
        no extended Euclid means no branch on secret-shaped data and no second
        algorithm to get wrong."""
        r = self.enter(1)
        base = a
        e = self.mod - 2
        while e:
            if e & 1:
                r = self.mul(r, base)
            base = self.mul(base, base)
            e >>= 1
        return r


def jac_from_affine(F, pt):
    if pt is None:
        return (F.enter(1), F.enter(1), F.enter(0))
    return (F.enter(pt[0]), F.enter(pt[1]), F.enter(1))


def jac_to_affine(F, j):
    X, Y, Z = j
    if from_limbs(Z) == 0:
        return None
    zi = F.inv(Z)
    zi2 = F.mul(zi, zi)
    zi3 = F.mul(zi2, zi)
    return (F.leave(F.mul(X, zi2)), F.leave(F.mul(Y, zi3)))


def jac_double(F, j):
    """a = -3: alpha = 3(X-Z^2)(X+Z^2) saves a multiplication over 3X^2 + aZ^4.

    THE 8*beta IS THE ONE TO WATCH. p256_model.py records that the first
    version of this subtracted 4*beta, which yields a point that is on the
    curve and wrong."""
    X, Y, Z = j
    if from_limbs(Z) == 0:
        return j
    delta = F.mul(Z, Z)
    gamma = F.mul(Y, Y)
    beta = F.mul(X, gamma)
    t = F.mul(F.sub(X, delta), F.add(X, delta))
    alpha = F.add(F.add(t, t), t)
    b2 = F.add(beta, beta)
    b4 = F.add(b2, b2)
    b8 = F.add(b4, b4)
    X3 = F.sub(F.mul(alpha, alpha), b8)
    yz = F.add(Y, Z)
    Z3 = F.sub(F.sub(F.mul(yz, yz), gamma), delta)
    g2 = F.mul(gamma, gamma)
    g4 = F.add(g2, g2)
    g8 = F.add(g4, g4)
    g8 = F.add(g8, g8)                                    # 8 gamma^2
    Y3 = F.sub(F.mul(alpha, F.sub(b4, X3)), g8)
    return (X3, Y3, Z3)


def jac_add(F, j1, j2):
    X1, Y1, Z1 = j1
    X2, Y2, Z2 = j2
    if from_limbs(Z1) == 0:
        return j2
    if from_limbs(Z2) == 0:
        return j1
    Z1Z1 = F.mul(Z1, Z1)
    Z2Z2 = F.mul(Z2, Z2)
    U1 = F.mul(X1, Z2Z2)
    U2 = F.mul(X2, Z1Z1)
    S1 = F.mul(F.mul(Y1, Z2), Z2Z2)
    S2 = F.mul(F.mul(Y2, Z1), Z1Z1)
    if from_limbs(U1) == from_limbs(U2):
        if from_limbs(S1) != from_limbs(S2):
            return (F.enter(1), F.enter(1), F.enter(0))
        return jac_double(F, j1)
    H = F.sub(U2, U1)
    I = F.mul(F.add(H, H), F.add(H, H))
    J = F.mul(H, I)
    r = F.add(F.sub(S2, S1), F.sub(S2, S1))
    V = F.mul(U1, I)
    X3 = F.sub(F.sub(F.mul(r, r), J), F.add(V, V))
    S1J = F.mul(S1, J)
    Y3 = F.sub(F.mul(r, F.sub(V, X3)), F.add(S1J, S1J))
    Z3 = F.mul(F.sub(F.mul(F.add(Z1, Z2), F.add(Z1, Z2)),
                     F.add(Z1Z1, Z2Z2)), H)
    return (X3, Y3, Z3)


def shamir(c, F, u1, u2, Q):
    """Both scalar multiplications interleaved over one bit loop.

    THE TABLE ORDER IS THE TRAP. p256_model.py records an index built against
    the wrong order, which SILENTLY SWAPS the two scalars and still lands on a
    point of the curve -- so the result verifies nothing and looks fine."""
    G = jac_from_affine(F, (c.gx, c.gy))
    Qj = jac_from_affine(F, Q)
    GQ = jac_add(F, G, Qj)
    table = [None, G, Qj, GQ]          # index = (u1 bit) | (u2 bit << 1)
    acc = jac_from_affine(F, None)
    for i in range(c.nbytes * 8 - 1, -1, -1):
        acc = jac_double(F, acc)
        idx = ((u1 >> i) & 1) | (((u2 >> i) & 1) << 1)
        if idx:
            acc = jac_add(F, acc, table[idx])
    return acc


def on_curve(c, pt):
    x, y = pt
    if not (0 <= x < c.p and 0 <= y < c.p):
        return False
    return (y * y - (x * x * x + c.a * x + c.b)) % c.p == 0


def ecdsa_verify(c, pub, digest, r, s):
    """SEC 1 v2 s4.1.4, on the exact arithmetic the kernel will use."""
    if not (1 <= r < c.n and 1 <= s < c.n):
        return False
    if not on_curve(c, pub):
        return False
    F = Field(c, c.p)
    # e is the leftmost nbytes*8 bits of the digest, per SEC 1 -- so a digest
    # longer than the order is TRUNCATED, not reduced. SHA-384 against P-384 is
    # the same width, which is exactly why this path is easy to get wrong on a
    # curve where it is not.
    e = int.from_bytes(digest[: c.nbytes], "big")
    if len(digest) * 8 > c.nbytes * 8:
        e = int.from_bytes(digest, "big") >> (len(digest) * 8 - c.nbytes * 8)
    w = pow(s, c.n - 2, c.n)
    u1 = (e * w) % c.n
    u2 = (r * w) % c.n
    pt = jac_to_affine(F, shamir(c, F, u1, u2, pub))
    if pt is None:
        return False
    return pt[0] % c.n == r % c.n


# --- the checks ----------------------------------------------------------------------

def check(c):
    import hashlib
    from cryptography.hazmat.primitives.asymmetric import ec, utils
    from cryptography.hazmat.primitives import hashes

    named = {"p256": ec.SECP256R1(), "p384": ec.SECP384R1()}[c.name]
    halg = {"p256": hashes.SHA256(), "p384": hashes.SHA384()}[c.name]
    hfun = {"p256": hashlib.sha256, "p384": hashlib.sha384}[c.name]

    # 1. the generator is on the curve, and the field agrees with Python's ints
    assert on_curve(c, (c.gx, c.gy)), f"{c.name}: G is not on the curve"
    F = Field(c, c.p)
    for v in (1, 2, 3, c.p - 1, c.gx, c.gy):
        assert F.leave(F.enter(v)) == v % c.p, f"{c.name}: Montgomery round trip"
    a, b = c.gx, c.gy
    assert F.leave(F.mul(F.enter(a), F.enter(b))) == (a * b) % c.p, \
        f"{c.name}: Montgomery multiply disagrees with Python"

    # 2. doubling and addition against the affine group law, which is a
    #    completely different computation and so cannot share a bug
    G = (c.gx, c.gy)
    jG = jac_from_affine(F, G)
    d = jac_to_affine(F, jac_double(F, jG))
    lam = (3 * c.gx * c.gx + c.a) * pow(2 * c.gy, c.p - 2, c.p) % c.p
    x2 = (lam * lam - 2 * c.gx) % c.p
    y2 = (lam * (c.gx - x2) - c.gy) % c.p
    assert d == (x2, y2), f"{c.name}: doubling disagrees with the affine law"
    t3 = jac_to_affine(F, jac_add(F, jac_double(F, jG), jG))
    lam2 = (y2 - c.gy) * pow(x2 - c.gx, c.p - 2, c.p) % c.p
    x3 = (lam2 * lam2 - x2 - c.gx) % c.p
    y3 = (lam2 * (x2 - x3) - y2) % c.p
    assert t3 == (x3, y3), f"{c.name}: addition disagrees with the affine law"

    # 3. the whole of ecdsa_verify, against a real implementation, on real
    #    signatures. This is what p256_model.py could not do.
    ok = bad = 0
    for i in range(6):
        sk = ec.generate_private_key(named)
        pub = sk.public_key().public_numbers()
        msg = b"ec_model vector %d" % i
        der = sk.sign(msg, ec.ECDSA(halg))
        r, s = utils.decode_dss_signature(der)
        dgst = hfun(msg).digest()
        assert ecdsa_verify(c, (pub.x, pub.y), dgst, r, s), \
            f"{c.name}: a valid signature was refused"
        ok += 1
        # and each of the ways it must say no
        assert not ecdsa_verify(c, (pub.x, pub.y), hfun(msg + b"!").digest(), r, s), \
            f"{c.name}: a tampered message was accepted"
        assert not ecdsa_verify(c, (pub.x, pub.y), dgst, r, (s + 1) % c.n), \
            f"{c.name}: a tampered s was accepted"
        assert not ecdsa_verify(c, (pub.x, (pub.y + 1) % c.p), dgst, r, s), \
            f"{c.name}: an off-curve key was accepted"
        assert not ecdsa_verify(c, (pub.x, pub.y), dgst, 0, s), \
            f"{c.name}: r = 0 was accepted"
        assert not ecdsa_verify(c, (pub.x, pub.y), dgst, r, c.n), \
            f"{c.name}: s = n was accepted"
        bad += 5
    print(f"  {c.name}: {ok} valid signatures verified, {bad} invalid refused, "
          f"formulas agree with the affine group law")


def main(argv):
    which = argv[1] if len(argv) > 1 else None
    curves = [P256, P384] if which is None else \
        [{"p256": P256, "p384": P384}[which]]
    print("=== the short-Weierstrass design, checked against cryptography ===")
    for c in curves:
        check(c)
    print("OK")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
