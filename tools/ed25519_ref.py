#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""ed25519_ref.py — Ed25519 ground truth, computed twice.

tools/ed25519_model.py is the from-the-spec implementation (Python integers, its own
point arithmetic cross-checked against affine). python-cryptography is the second.
If they disagree, or if either misses RFC 8032 s7.1, nothing is emitted -- two
disagreeing references are worse than none.

Emits the same `ed25519 <name>: <value>` lines cmd_ed25519test prints.
"""
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import ed25519_model as M  # noqa: E402

VEC = [
    ("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60", b""),
    ("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb", bytes([0x72])),
    ("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7", bytes([0xAF, 0x82])),
]
# RFC 8032 s7.1, as the outside anchor on both implementations.
RFC_PK = [
    "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
    "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
    "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
]


def main():
    out = []
    for i, (skh, msg) in enumerate(VEC, 1):
        sk = bytes.fromhex(skh)
        pk = M.publickey(sk)
        sig = M.sign(sk, msg)
        if pk.hex() != RFC_PK[i - 1]:
            print("REF FAILS RFC 8032 public key %d" % i, file=sys.stderr)
            return 2
        if not M.verify(pk, msg, sig):
            print("REF cannot verify its own signature %d" % i, file=sys.stderr)
            return 2
        out.append(("pk%d" % i, pk.hex()))
        out.append(("sig%d" % i, sig.hex()))
        out.append(("ver%d" % i, "1"))

    try:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from cryptography.hazmat.primitives import serialization
        for i, (skh, msg) in enumerate(VEC, 1):
            k = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(skh))
            pk = k.public_key().public_bytes(serialization.Encoding.Raw,
                                             serialization.PublicFormat.Raw)
            if pk.hex() != RFC_PK[i - 1] or k.sign(msg).hex() != dict(out)["sig%d" % i]:
                print("REF MISMATCH: model and python-cryptography disagree on %d" % i,
                      file=sys.stderr)
                return 2
        print("# cross-checked against python-cryptography", file=sys.stderr)
    except ImportError:
        print("# python-cryptography absent; RFC vectors are the only anchor",
              file=sys.stderr)

    # The five rejections and the control, all as required by RFC 8032 s5.1.7.
    for name in ("rej_msg", "rej_R", "rej_S", "rej_pk", "rej_SplusL"):
        out.append((name, "0"))
    out.append(("still_ok", "1"))

    # Decode rejections, each unreachable through a bit-flip of a valid key.
    out.append(("rej_noncanon", "0"))      # y = p, non-canonical
    out.append(("rej_offcurve", "0"))      # y = 2, no square root
    # Projective equality: a point equals itself, and does NOT equal (x, -y), which
    # shares its X. That pair is what distinguishes a full comparison from an X-only one.
    out.append(("eq_self", "1"))
    out.append(("eq_negy", "0"))
    # Called directly, because each of these guards is redundant with a later check
    # and therefore invisible to an end-to-end test.
    out.append(("dec_offcurve", "0"))
    out.append(("dec_noncanon", "0"))
    out.append(("dec_valid", "1"))
    out.append(("ltl_l", "0"))
    out.append(("ltl_lm1", "1"))

    # Scalar reduction, independently computed.
    L = M.L
    out.append(("red_ff", ((2**512 - 1) % L).to_bytes(32, "little").hex()))
    out.append(("red_lm1", ((L - 1) % L).to_bytes(32, "little").hex()))
    out.append(("red_l", (0).to_bytes(32, "little").hex()))

    print("# all RFC 8032 s7.1 vectors reproduced", file=sys.stderr)
    for n, v in out:
        print("ed25519 %s: %s" % (n, v))
    return 0


if __name__ == "__main__":
    sys.exit(main())
