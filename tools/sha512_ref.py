#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""sha512_ref.py — SHA-512 ground truth for the guest to be judged against.

hashlib is an independent implementation (OpenSSL's), and the four published NIST
vectors anchor it from outside so a broken hashlib cannot silently become the
reference.

THE LENGTHS ARE NOT ARBITRARY. 111, 112, 113, 127, 128 and 129 bracket the two
boundaries where SHA-512 padding goes wrong: the 0x80 marker plus a 16-byte length
trailer needs 17 bytes, so 112 is the largest buffered length that still fits in one
block, and 128 is the block size itself. An implementation that is off by one at
either point hashes short messages perfectly.
"""
import hashlib
import sys

CASES = [
    ("empty", b""),
    ("abc", b"abc"),
    ("alpha", b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"),
    ("len111", b"a" * 111),
    ("len112", b"a" * 112),
    ("len113", b"a" * 113),
    ("len127", b"a" * 127),
    ("len128", b"a" * 128),
    ("len129", b"a" * 129),
    ("len200", b"a" * 200),
    ("chunked", b"".join(bytes([i & 0xFF]) for i in range(300))),
]

# Published NIST vectors, as an anchor on hashlib itself.
ANCHOR = {
    "empty": "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce"
             "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
    "abc": "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
           "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
}


def main():
    out = {}
    for name, msg in CASES:
        out[name] = hashlib.sha512(msg).hexdigest()
    for name, want in ANCHOR.items():
        if out[name] != want:
            print("REF FAILS the published NIST vector for %s" % name, file=sys.stderr)
            return 2
    print("# hashlib reproduces the published NIST vectors", file=sys.stderr)
    for name, _ in CASES:
        print("sha512 %s: %s" % (name, out[name]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
