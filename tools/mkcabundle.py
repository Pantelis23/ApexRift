#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Build ApexRift's CA bundle from PEM certificates.

    mkcabundle.py out.arb cert.pem [cert.pem ...]

THE FORMAT IS DELIBERATELY BORING:

    "ARB1"                 magic
    u32                    certificate count
    per certificate: u32   DER length, then that many bytes

All integers big-endian, matching every other length on the wire in this tree.

WHY NOT PEM DIRECTLY. The kernel would need base64 and a line-oriented scanner to read the
store, and both would run before any trust decision has been made -- on a file that, on a
shared machine, is exactly what an attacker would like the parser to choke on. A
length-prefixed binary store is read by four loads and a bounds check. The cost is that the
file is not human-readable, and this tool is the answer to that: it prints what it packed.

WHY A SINGLE FILE rather than a directory of certificates: ArFS has no directory iteration
that a boot-time reader can rely on, and a store that is one file is one read and one
integrity story rather than N of each.
"""
import base64
import re
import sys


def der_from_pem(text):
    out = []
    for m in re.finditer(r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----",
                         text, re.S):
        out.append(base64.b64decode(re.sub(r"\s+", "", m.group(1))))
    return out


def main(argv):
    if len(argv) < 3:
        sys.stderr.write(__doc__)
        return 2
    out, sources = argv[1], argv[2:]
    certs = []
    for path in sources:
        found = der_from_pem(open(path).read())
        if not found:
            sys.stderr.write("no certificate in %s\n" % path)
            return 1
        certs.extend(found)

    blob = b"ARB1" + len(certs).to_bytes(4, "big")
    for c in certs:
        blob += len(c).to_bytes(4, "big") + c
    open(out, "wb").write(blob)

    # Print what was packed, because the file itself cannot be read by eye.
    try:
        from cryptography import x509
        for c in certs:
            cert = x509.load_der_x509_certificate(c)
            print("  %4d bytes  %s" % (len(c), cert.subject.rfc4514_string()))
    except ImportError:
        for c in certs:
            print("  %4d bytes" % len(c))
    print("%s: %d certificates, %d bytes" % (out, len(certs), len(blob)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
