#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""x25519_ref.py — X25519 ground truth from two independent implementations.

WHY TWO. The guest prints what its ladder computed; comparing that against values
hardcoded next to the ladder would only prove it agrees with itself. And this
failure mode is not hypothetical: the first version of ApexRift's ladder implemented
`z2 = E*(AA + a24*E)` as `E*(BB + a24*E)`, which is short by exactly E. It produced a
Diffie-Hellman that AGREED WITH ITSELF -- both parties derived the same wrong shared
secret -- so every internal consistency check passed and only external vectors caught it.

So this computes everything twice:

  1. From RFC 7748 s5's pseudocode, transcribed directly into Python integers. This
     shares no design decision with the KernRift code: no limbs, no 26/25 radix, no
     carry propagation -- Python's arbitrary-precision ints throughout.
  2. From python-cryptography (OpenSSL-backed), if installed.

If (1) and (2) disagree, this exits non-zero rather than emitting anything, because
two disagreeing references are worse than none. Both are then checked against the
RFC's own published test vectors, which anchors them from outside.

Output: `x25519 <name>: <hex>` lines, matching what cmd_x25519test prints.
"""
import sys

P = 2**255 - 19
A24 = 121665


# --- implementation 1: straight from RFC 7748 s5, in plain integers --------------
def _clamp(k):
    k = bytearray(k)
    k[0] &= 248
    k[31] &= 127
    k[31] |= 64
    return int.from_bytes(bytes(k), "little")


def _cswap(swap, a, b):
    dummy = swap * ((a - b) % P)
    return (a - dummy) % P, (b + dummy) % P


def x25519_rfc(scalar32, u32):
    k = _clamp(scalar32)
    u = int.from_bytes(bytes(u32), "little") & ((1 << 255) - 1)
    x1, x2, z2, x3, z3, swap = u, 1, 0, u, 1, 0
    for t in range(254, -1, -1):
        kt = (k >> t) & 1
        swap ^= kt
        x2, x3 = _cswap(swap, x2, x3)
        z2, z3 = _cswap(swap, z2, z3)
        swap = kt
        A = (x2 + z2) % P
        AA = A * A % P
        B = (x2 - z2) % P
        BB = B * B % P
        E = (AA - BB) % P
        C = (x3 + z3) % P
        D = (x3 - z3) % P
        DA = D * A % P
        CB = C * B % P
        x3 = (DA + CB) * (DA + CB) % P
        z3 = x1 * ((DA - CB) * (DA - CB) % P) % P
        x2 = AA * BB % P
        z2 = E * ((AA + A24 * E) % P) % P
    x2, x3 = _cswap(swap, x2, x3)
    z2, z3 = _cswap(swap, z2, z3)
    res = x2 * pow(z2, P - 2, P) % P
    return res.to_bytes(32, "little")


# --- implementation 2: python-cryptography, i.e. OpenSSL ------------------------
def x25519_openssl(scalar32, u32):
    from cryptography.hazmat.primitives.asymmetric.x25519 import (
        X25519PrivateKey, X25519PublicKey)
    sk = X25519PrivateKey.from_private_bytes(bytes(scalar32))
    pk = X25519PublicKey.from_public_bytes(bytes(u32))
    return sk.exchange(pk)


def h(b):
    return bytes(b).hex()


def main():
    S1 = bytes.fromhex("a546e36bf0527c9d3b16154b82465edd"
                       "62144c0ac1fc5a18506a2244ba449ac4")
    U1 = bytes.fromhex("e6db6867583030db3594c1a424b15f7c"
                       "726624ec26b3353b10a903a6d0ab1c4c")
    S2 = bytes.fromhex("4b66e9d4d1b4673c5ad22691957d6af5"
                       "c11b6421e0ea01d42ca4169e7918ba0d")
    U2 = bytes.fromhex("e5210f12786811d3f4b7959d0538ae2c"
                       "31dbe7106fc03c3efc4cd549c715a493")
    AP = bytes.fromhex("77076d0a7318a57d3c16c17251b26645"
                       "df4c2f87ebc0992ab177fba51db92c2a")
    BP = bytes.fromhex("5dab087e624a8a4b79e17f8b83800ee6"
                       "6f3bb1292618b6fd1c2f8b27ff88e0eb")
    BASE = b"\x09" + b"\x00" * 31
    ONE = b"\x01" + b"\x00" * 31
    ZERO = b"\x00" * 32

    # The RFC's own published answers. If either implementation misses these, the
    # implementation is wrong -- not the guest.
    RFC = {
        "v1": "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552",
        "v2": "95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957",
        "apub": "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
        "bpub": "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f",
        "k1": "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742",
    }

    work = [
        ("v1", S1, U1),
        ("v2", S2, U2),
        ("apub", AP, BASE),
        ("bpub", BP, BASE),
        ("clamp1", ONE, BASE),
    ]

    out = {}
    for name, s, u in work:
        out[name] = h(x25519_rfc(s, u))

    apub = bytes.fromhex(out["apub"])
    bpub = bytes.fromhex(out["bpub"])
    out["k1"] = h(x25519_rfc(AP, bpub))
    out["k2"] = h(x25519_rfc(BP, apub))
    out["lowu"] = h(x25519_rfc(AP, ZERO))

    # Cross-check against OpenSSL where it will answer. Note it REFUSES the
    # all-zero result by design (RFC 7748 s6.1 contributory behaviour), so that
    # case is checked by expecting the refusal rather than a value.
    try:
        for name, s, u in work:
            if x25519_openssl(s, u) != bytes.fromhex(out[name]):
                print("REF MISMATCH: rfc-pseudocode and OpenSSL disagree on %s" % name,
                      file=sys.stderr)
                return 2
        if x25519_openssl(AP, bpub) != bytes.fromhex(out["k1"]):
            print("REF MISMATCH: k1", file=sys.stderr)
            return 2
        try:
            x25519_openssl(AP, ZERO)
            print("REF MISMATCH: OpenSSL accepted an all-zero X25519 result",
                  file=sys.stderr)
            return 2
        except ValueError:
            pass            # expected: it rejects low-order points
        crosschecked = "yes"
    except ImportError:
        crosschecked = "no (python-cryptography absent)"

    for name, want in RFC.items():
        if out[name] != want:
            print("REF FAILS RFC 7748 VECTOR %s:\n  got  %s\n  want %s"
                  % (name, out[name], want), file=sys.stderr)
            return 3

    print("# cross-checked against OpenSSL: %s" % crosschecked, file=sys.stderr)
    print("# all RFC 7748 published vectors reproduced", file=sys.stderr)
    for name in ("v1", "v2", "apub", "bpub", "k1", "k2", "clamp1", "lowu"):
        print("x25519 %s: %s" % (name, out[name]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
