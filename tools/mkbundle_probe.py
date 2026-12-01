#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Generate the bundle-window probe used by test.sh.

    mkbundle_probe.py <outdir>    -> writes copy.bin, prints TILES and the sum

TILES identical copies of copy.bin are bundled back to back, so that between
them they cover the first TILES*COPY bytes of the bundle window as one
unbroken run. Every copy must read back with the printed FNV-1a; a boot-time
write anywhere in that window lands inside exactly one of them and reddens it.

WHY TILING RATHER THAN ONE BIG FILE: a single payload of the same length would
prove as much about corruption, but a wrong answer would name only "the file",
while eight names locate the write to a 256 KiB window without another boot.
And the host's own value is what each is compared against, so eight copies
agreeing with each other but not with the host is still a failure.

BUNDLE_BASE IS READ FROM kernel.kr, not repeated here: the point of the probe
is that the window is clear wherever it starts, and a copy of the constant
would keep testing the old address after someone moved it.
"""
import re
import sys

COPY = 0x40000              # 256 KiB per tile
TILES = 8                   # 2 MiB covered in total; must be <= BUNDLE_MAX
ENTRY = 24
HEADER = 8 + 8 + ENTRY * TILES


def fnv1a(data):
    h = 0xCBF29CE484222325
    for b in data:
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h


def main(argv):
    if len(argv) != 2:
        sys.exit(__doc__)
    out = argv[1].rstrip("/")

    src = open(f"{sys.path[0]}/../kernel.kr").read()
    m = re.search(r"^static uint64 BUNDLE_BASE\s*=\s*(0x[0-9A-Fa-f]+)", src, re.M)
    if not m:
        sys.exit("mkbundle_probe: no BUNDLE_BASE in kernel.kr")
    base = int(m.group(1), 16)

    # AN LCG, NOT A COUNTING PATTERN. The corruption this catches is a short
    # ASCII write at one address; any byte source would reveal that. A pattern
    # with a 256-byte period would not reveal a whole-period displacement, and
    # picking a source with no period at this length costs nothing.
    x, buf = 0x2545F4914F6CDD1D, bytearray(COPY)
    for i in range(COPY):
        x = (x * 6364136223846793005 + 1442695040888963407) & 0xFFFFFFFFFFFFFFFF
        buf[i] = (x >> 33) & 0xFF
    data = bytes(buf)
    open(f"{out}/copy.bin", "wb").write(data)

    print(TILES)
    print(f"{fnv1a(data):016x}")
    print(f"{base + HEADER:#x}")
    print(f"{base + HEADER + TILES * COPY:#x}")


if __name__ == "__main__":
    main(sys.argv)
