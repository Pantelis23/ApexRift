#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Sign an ARX container -- append a SIGTAB (kind 7) and re-checksum.

    tools/arxsign.py in.arx out.arx [--seed HEX]
    tools/arxsign.py --pubkey [--seed HEX]      print the public key as hex

WHY A SIGNATURE AND NOT THE CHECKSUM. The container's `checksum` field is FNV-1a:
it catches a truncated download and nothing else, because FNV is invertible and
anybody who can edit the file recomputes it in the same pass. A MODULE is entered
at kernel privilege with the kernel's own service table in its first argument, out
of a filesystem the operator can write -- integrity was never the property that
mattered there.

THE DIRECTORY MOVES; NOTHING ELSE DOES. A krc container puts its directory at
offset 64 with the first table's data immediately behind it, so the array cannot
simply grow. But `table_off` is a header field, and the payload is page-aligned,
so there is a kilobyte of padding between the last table's data and the first
segment -- the whole directory is relocated into that gap with one more entry,
and every `off` and `file_off` in the file keeps its value.

That is deliberately the boring option. Growing the array in place would mean
shifting every offset in the container, and silently rewriting `file_off` fields
is exactly the kind of clever that produces a file which loads and is subtly
wrong. If no gap is big enough this refuses instead.

WHAT IS SIGNED: bytes [0, sig_off) with the eight checksum bytes zeroed -- the
same normalisation the checksum itself uses. Both live inside the region the
other covers, so without it they would be mutually circular. The signature data
must be the LAST bytes of the file, so no byte of the container is outside it.

THE SEED IS PUBLISHED AND IS A TEST KEY. It is in this file, in a public
repository, and it must never sign anything an operator relies on -- see
docs/ARX_FORMAT.md. Pass --seed to use your own.
"""
import hashlib
import struct
import sys

try:
    from cryptography.hazmat.primitives.asymmetric import ed25519
except ImportError:
    sys.exit("arxsign: needs python-cryptography")

# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# PUBLISHED. A fixed seed so the gate's fixtures are reproducible, and worthless
# as a secret the moment this file was committed.
TEST_SEED = bytes(range(0xA0, 0xC0))

H_TABCOUNT, H_TABOFF, H_CKSUM = 12, 16, 48
T_ENTSZ = 24
KIND_SIGTAB = 7
SIG_SIZE = 96


def fnv1a(buf):
    """FNV-1a over the buffer with the eight checksum bytes treated as zero."""
    h = 0xCBF29CE484222325
    for i, b in enumerate(buf):
        if H_CKSUM <= i < H_CKSUM + 8:
            b = 0
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h


def sign(raw, seed):
    b = bytearray(raw)
    if b[:4] != b"\x7fARX":
        sys.exit("arxsign: not an ARX container")
    tabcount = struct.unpack_from("<I", b, H_TABCOUNT)[0]
    taboff = struct.unpack_from("<Q", b, H_TABOFF)[0]
    if tabcount >= 32:
        sys.exit("arxsign: table directory is already full")

    # Every byte the container already spoken for: the header, each table's data,
    # and each segment's file range. The directory itself is NOT included -- it is
    # what is being moved.
    used = [(0, 64)]
    tables = []
    segoff = segsize = None
    for i in range(tabcount):
        k, f, o, sz = struct.unpack_from("<IIQQ", b, taboff + i * T_ENTSZ)
        if k == KIND_SIGTAB:
            sys.exit("arxsign: already signed")
        tables.append((k, f, o, sz))
        used.append((o, o + sz))
        if k == 1:
            segoff, segsize = o, sz
    if segoff is None:
        sys.exit("arxsign: no SEGMENT table")
    for i in range(segsize // 40):
        fo, mo, fsz, msz = struct.unpack_from("<4Q", b, segoff + i * 40)
        if fsz:
            used.append((fo, fo + fsz))

    need = (tabcount + 1) * T_ENTSZ
    used.sort()
    spot = None
    cur = 0
    for lo, hi in used:
        if lo - cur >= need:
            spot = (cur + 7) & ~7
            if spot + need <= lo:
                break
            spot = None
        cur = max(cur, hi)
    if spot is None:
        sys.exit("arxsign: no gap large enough to relocate the table directory")

    sig_off = len(b)
    for i, (k, f, o, sz) in enumerate(tables):
        struct.pack_into("<IIQQ", b, spot + i * T_ENTSZ, k, f, o, sz)
    struct.pack_into("<IIQQ", b, spot + tabcount * T_ENTSZ,
                     KIND_SIGTAB, 0, sig_off, SIG_SIZE)
    struct.pack_into("<I", b, H_TABCOUNT, tabcount + 1)
    struct.pack_into("<Q", b, H_TABOFF, spot)

    key = ed25519.Ed25519PrivateKey.from_private_bytes(seed)
    pub = key.public_key().public_bytes_raw()
    keyid = hashlib.sha256(pub).digest()

    # Sign the covered region with the checksum field zeroed, exactly as the
    # checksum is computed. Order does not matter after this, which is the point.
    covered = bytearray(b[:sig_off])
    covered[H_CKSUM:H_CKSUM + 8] = b"\x00" * 8
    sig = key.sign(bytes(covered))

    b += keyid + sig
    struct.pack_into("<Q", b, H_CKSUM, fnv1a(b))
    return bytes(b), pub


def main():
    args = sys.argv[1:]
    seed = TEST_SEED
    if "--seed" in args:
        i = args.index("--seed")
        seed = bytes.fromhex(args[i + 1])
        del args[i:i + 2]
    if args and args[0] == "--pubkey":
        key = ed25519.Ed25519PrivateKey.from_private_bytes(seed)
        pub = key.public_key().public_bytes_raw()
        print(pub.hex())
        return
    if len(args) != 2:
        sys.exit(__doc__)
    raw = open(args[0], "rb").read()
    out, pub = sign(raw, seed)
    open(args[1], "wb").write(out)
    sys.stderr.write("arxsign: %d -> %d bytes, key %s\n"
                     % (len(raw), len(out), hashlib.sha256(pub).hexdigest()[:16]))


if __name__ == "__main__":
    main()
