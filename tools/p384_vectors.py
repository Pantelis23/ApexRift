#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Generate P-384 ECDSA vectors for tools/p384_check.kr, from a real implementation.

    p384_vectors.py [count] > vectors.txt
    p384_vectors.py | p384_check

Six whitespace-separated hex fields per line: qx qy digest r s want.

WHY A GENERATOR AND NOT A FIXED FILE. A committed vector file is a fine thing
and this tree has several, but they all share one weakness: they prove the code
agrees with what it agreed with when the file was written. Fresh keys every run
means the arithmetic is exercised over the whole field rather than at six points
someone happened to pick -- and a carry bug that only shows for one limb pattern
in a thousand is found by running it again, not by reading it again.

THE REFUSALS ARE HALF THE VECTORS, and they are the half a wrong verifier
passes. A verifier that returns 1 unconditionally satisfies every accept-only
suite ever written; one that returns 0 unconditionally satisfies every
reject-only suite. Each line carries its own expected answer so neither can hide.

THE FIVE WAYS TO SAY NO are the ones SEC 1 s4.1.4 enumerates plus the one the
curve imposes:
  * a digest that is not the signed one
  * an s that has been moved
  * a public key that is not on the curve      <- the curve's own requirement
  * r = 0, which is outside [1, n-1]
  * s = n, the off-by-one at the top of the range
"""
import sys

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, utils

N = 0xffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973
P = 0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff


def be(x, n=None):
    """Big-endian hex. Without n, the natural minimal width -- which is what a
    DER INTEGER yields once its sign byte is stripped, and is the width the
    verifier must cope with rather than a padded one."""
    if n is None:
        n = max(1, (x.bit_length() + 7) // 8)
    return x.to_bytes(n, "big").hex()


def line(qx, qy, digest, r, s, want):
    return f"{be(qx,48)} {be(qy,48)} {digest.hex()} {be(r)} {be(s)} {'01' if want else '00'}"


def main(argv):
    count = int(argv[1]) if len(argv) > 1 else 8
    out = []
    for i in range(count):
        sk = ec.generate_private_key(ec.SECP384R1())
        pub = sk.public_key().public_numbers()
        msg = b"p384 vector %d" % i
        der = sk.sign(msg, ec.ECDSA(hashes.SHA384()))
        r, s = utils.decode_dss_signature(der)

        h = hashes.Hash(hashes.SHA384())
        h.update(msg)
        digest = h.finalize()

        h2 = hashes.Hash(hashes.SHA384())
        h2.update(msg + b"!")
        other = h2.finalize()

        out.append(line(pub.x, pub.y, digest, r, s, True))
        out.append(line(pub.x, pub.y, other, r, s, False))
        out.append(line(pub.x, pub.y, digest, r, (s + 1) % N, False))
        out.append(line(pub.x, (pub.y + 1) % P, digest, r, s, False))
        out.append(line(pub.x, pub.y, digest, 0, s, False))
        out.append(line(pub.x, pub.y, digest, r, N, False))
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
