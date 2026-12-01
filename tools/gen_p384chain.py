#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Build a P-384 / ecdsa-with-SHA384 certificate chain for tools/chain_check.kr.

    gen_p384chain.py out.arb

Writes an `ARB1` bundle of leaf, intermediate, root in that order.

WHY GENERATED AND NOT THE REAL ONE. kernrift.org's chain is what proved this
code works and it is the right thing to check by hand -- but it is the wrong
thing to put in a gate. It expires, it needs the network, and it changes
whenever the CA rotates, so a red row would mean "Let's Encrypt reissued"
far more often than "the verifier broke". A chain minted here has none of
those properties and exercises the same code.

WHAT IT PINS THAT A VECTOR DOES NOT. tools/p384_check.kr checks the curve
arithmetic against signatures a library made. This checks the PATH: the DER
walk, the AlgorithmIdentifier dispatch that has to tell 1.2.840.10045.4.3.3
from .4.3.2 by its LAST BYTE, the secp384r1 curve OID in the
SubjectPublicKeyInfo (five bytes, where P-256's is eight), the SHA-384 digest
choice, and the 97-byte point parser.

THE ROOT IS SELF-SIGNED, so the last link checks a key against its own
signature -- which is the shape a trust anchor actually has.
"""
import datetime
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID


def name(cn):
    return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])


def main(argv):
    if len(argv) < 2:
        sys.stderr.write(__doc__)
        return 2
    now = datetime.datetime.utcnow()
    # Ten years, so a gate run in 2030 does not fail on expiry rather than on
    # anything this file is about.
    far = now + datetime.timedelta(days=3650)

    root_k = ec.generate_private_key(ec.SECP384R1())
    mid_k = ec.generate_private_key(ec.SECP384R1())
    leaf_k = ec.generate_private_key(ec.SECP384R1())

    root = (x509.CertificateBuilder()
            .subject_name(name("ArTest P384 Root"))
            .issuer_name(name("ArTest P384 Root"))
            .public_key(root_k.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now).not_valid_after(far)
            .add_extension(x509.BasicConstraints(ca=True, path_length=1), critical=True)
            .sign(root_k, hashes.SHA384()))

    mid = (x509.CertificateBuilder()
           .subject_name(name("ArTest P384 Intermediate"))
           .issuer_name(root.subject)
           .public_key(mid_k.public_key())
           .serial_number(x509.random_serial_number())
           .not_valid_before(now).not_valid_after(far)
           .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
           .sign(root_k, hashes.SHA384()))

    leaf = (x509.CertificateBuilder()
            .subject_name(name("p384.kernrift.test"))
            .issuer_name(mid.subject)
            .public_key(leaf_k.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now).not_valid_after(far)
            .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
            .add_extension(x509.SubjectAlternativeName(
                [x509.DNSName("p384.kernrift.test")]), critical=False)
            .sign(mid_k, hashes.SHA384()))

    # kernrift.test, per RFC 6761: reserved, resolves nowhere. The same rule the
    # TLS fixtures follow, so a name here can never be a real host.
    from cryptography.hazmat.primitives.serialization import Encoding
    ders = [c.public_bytes(Encoding.DER) for c in (leaf, mid, root)]
    blob = b"ARB1" + len(ders).to_bytes(4, "big")
    for d in ders:
        blob += len(d).to_bytes(4, "big") + d
    open(argv[1], "wb").write(blob)
    print("%s: %d certificates, %d bytes (P-384, ecdsa-with-SHA384)"
          % (argv[1], len(ders), len(blob)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
