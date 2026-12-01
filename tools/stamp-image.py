#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Write a build id into an already-compiled ApexRift image.

    stamp-image.py <image> <text>

THE SOURCE IS NOT TOUCHED, which is the whole difference from begonia's
tools/build-begonia-boot.sh. That one rewrites `fn beg_build_stamp()` in
begonia.kr before compiling, so every build leaves the tree dirty -- fine for a
handset flashed a few times a day, wrong for run.sh, which a developer runs
dozens of times and whose `git status` should stay clean.

So the kernel compiles a fixed-length placeholder and this patches the bytes.
The sentinel is `ARSTAMP:` followed by exactly 32 bytes of payload; the
replacement is padded or refused, never truncated, because a stamp that is
silently cut is worse than no stamp at all.

REFUSES ON ANYTHING BUT EXACTLY ONE MATCH. Zero means the kernel was built
without the placeholder (or the compiler folded it away) and the image would
report a build id that is not its own. More than one means the literal was
duplicated and patching one leaves the other lying -- either way the answer is
to stop, not to guess which copy the kernel reads.
"""
import sys

SENTINEL = b"ARSTAMP:"
PAYLOAD  = 32

def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    path, text = sys.argv[1], sys.argv[2].encode()
    # THE LIMIT IS PAYLOAD-1, NOT PAYLOAD, AND THE DIFFERENCE IS A CORRUPTED
    # IMAGE. The write below is `text + b"\0"` padded out to PAYLOAD; at exactly
    # PAYLOAD bytes of text that expression is PAYLOAD+1 long, and assigning it
    # to a PAYLOAD-wide slice of a bytearray GROWS the bytearray -- shifting
    # every byte after the stamp along by one. Measured: a 52-byte fixture came
    # back 53 bytes with its tail moved. For a kernel image that moves the
    # appended bundle, which is exactly what the note below says must not
    # happen, and nothing would have reported it.
    if len(text) >= PAYLOAD:
        print(f"stamp-image: '{text.decode()}' is {len(text)} bytes, "
              f"the placeholder holds {PAYLOAD - 1} plus a terminator",
              file=sys.stderr)
        return 1
    blob = bytearray(open(path, "rb").read())
    hits = []
    at = blob.find(SENTINEL)
    while at != -1:
        hits.append(at)
        at = blob.find(SENTINEL, at + 1)
    if len(hits) != 1:
        print(f"stamp-image: {path} has {len(hits)} copies of the placeholder, "
              f"expected exactly 1", file=sys.stderr)
        return 1
    off = hits[0] + len(SENTINEL)
    # NUL-terminated, then padded: the kernel prints it as a C string, so the
    # terminator is what makes a short stamp print short. The padding after it
    # keeps the image the same length, which matters -- the multiboot header's
    # load_end_addr is 0 and the bundle is appended at a fixed offset.
    blob[off:off + PAYLOAD] = text + b"\0" + b"\0" * (PAYLOAD - len(text) - 1)
    open(path, "wb").write(blob)
    print(f"[stamp] {path}: {text.decode()}")
    return 0

sys.exit(main())
