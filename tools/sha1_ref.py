#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""sha1_ref.py — SHA-1 ground truth for the guest to be judged against.

hashlib is an independent implementation (OpenSSL's), and the published FIPS 180
vectors anchor it from outside so a broken hashlib cannot silently become the
reference. Same arrangement as tools/sha512_ref.py.

THE LENGTHS ARE NOT ARBITRARY. SHA-1's block is 64 bytes and its padding needs
the 0x80 marker plus an 8-byte length trailer -- 9 bytes -- so 55 is the largest
message that still fits in one block and 56 is the first that forces a second.
An implementation that is off by one at that boundary hashes short messages
perfectly and fails only in this window.
"""
import hashlib
import sys

CASES = [
    ("empty", b""),
    ("abc", b"abc"),
    ("alpha", b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
    ("len55", b"a" * 55),
    ("len56", b"a" * 56),
    ("len57", b"a" * 57),
    ("len63", b"a" * 63),
    ("len64", b"a" * 64),
    ("len65", b"a" * 65),
    ("len200", b"a" * 200),
    ("chunked", b"a" * 200),          # same bytes, fed to the guest in odd chunks
]

# FIPS 180 / RFC 3174 published digests. If hashlib ever disagrees with these the
# reference is wrong and the run must stop rather than judge the guest by it.
ANCHORS = {
    b"abc": "a9993e364706816aba3e25717850c26c9cd0d89d",
    b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq":
        "84983e441c3bd26ebaae4aa1f95129e5e54670f1",
    b"": "da39a3ee5e6b4b0d3255bfef95601890afd80709",
}

def main() -> int:
    for msg, want in ANCHORS.items():
        got = hashlib.sha1(msg).hexdigest()
        if got != want:
            print(f"sha1_ref: hashlib disagrees with the published vector for "
                  f"{msg!r}: {got} != {want}", file=sys.stderr)
            return 1
    print("# hashlib reproduces the published FIPS 180 vectors", file=sys.stderr)
    for name, msg in CASES:
        print(f"sha1 {name}: {hashlib.sha1(msg).hexdigest()}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
