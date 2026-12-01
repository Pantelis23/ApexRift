#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Reassemble a file pulled off begonia with `vendor dump`, and prove it arrived.

    tools/vendor-pull.py --out bt_drv.ko --want-len 86888 \\
        --want-fnv 9b2af50779a2ebb1 capture1.txt capture2.txt ...

WHY THIS IS A TOOL AND NOT A SHELL ONE-LINER. Getting the connectivity firmware
and the CONSYS driver off this handset means moving megabytes through a console
that has already been caught dropping characters, in chunks, across several
captures. That is a pipeline with several ways to be silently wrong -- a missing
chunk, a chunk captured twice, a truncated window -- and every one of them
produces a file that looks like a file.

SO THE CHECK IS THE POINT, NOT THE REASSEMBLY. `vendor sum` computes FNV-1a over
the whole file ON THE PHONE; this recomputes it over what arrived. A length
match is not byte-exactness and neither is "the ELF header looks right": both
pass on a file with a hole in the middle. Without --want-fnv this script says so
rather than implying the output is verified.

THE CAPTURES ARE RAW CONSOLE TRANSCRIPTS, ANSI escapes and prompts included, so
the parsing is deliberately strict: hex lines are taken only between the `DUMP
len` header and the `DUMP END` marker, only if they are entirely hex digits, and
a capture missing either marker is refused rather than partially used. A chunk
whose window closed early is exactly the case that must not silently contribute
half its bytes.
"""
import argparse
import re
import sys

ANSI = re.compile(r'\x1b\[[0-9;]*[a-zA-Z]')
HEXLINE = re.compile(r'\A[0-9a-fA-F]+\Z')
FNV_OFFSET = 14695981039346656037
FNV_PRIME = 1099511628211
MASK = (1 << 64) - 1


def fnv1a(data: bytes) -> int:
    h = FNV_OFFSET
    for b in data:
        h = ((h ^ b) * FNV_PRIME) & MASK
    return h


def parse_capture(path):
    """Return (offset, declared_len, payload_bytes) from one console capture."""
    raw = open(path, 'rb').read().decode('utf-8', 'replace')
    raw = ANSI.sub('', raw).replace('\r', '')
    lines = raw.split('\n')

    off = declared = None
    start = end = None
    for i, line in enumerate(lines):
        s = line.strip()
        if s.startswith('DUMP off'):
            off = int(s.split()[-1])
        elif s.startswith('DUMP len'):
            declared = int(s.split()[-1])
            start = i + 1
        elif 'DUMP END' in s:
            end = i
            break

    if off is None or declared is None:
        raise SystemExit(f"{path}: no `DUMP off`/`DUMP len` header -- not a dump capture")
    if end is None:
        # A window that closed before the device finished. Refused rather than
        # used: half a chunk in the right place is the hardest corruption to see.
        raise SystemExit(f"{path}: no `DUMP END` -- the capture was cut short, re-run this chunk")

    body = []
    for line in lines[start:end]:
        s = line.strip()
        if not s:
            continue
        if not HEXLINE.match(s):
            # The shell prints nothing else between the markers, so anything
            # that is not hex means the transcript is interleaved with
            # something -- a prompt, a fault report, dropped bytes.
            raise SystemExit(f"{path}: non-hex line between markers: {s[:60]!r}")
        body.append(s)

    data = bytes.fromhex(''.join(body))
    if len(data) != declared:
        raise SystemExit(
            f"{path}: header declared {declared} bytes, {len(data)} arrived")
    return off, declared, data


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('captures', nargs='+')
    ap.add_argument('--out', required=True)
    ap.add_argument('--want-len', type=int)
    ap.add_argument('--want-fnv', help='hex, as `vendor sum` prints it')
    args = ap.parse_args()

    chunks = [parse_capture(p) for p in args.captures]
    chunks.sort(key=lambda c: c[0])

    # CONTIGUITY IS CHECKED, NOT ASSUMED. Chunks are pulled by hand across many
    # minutes; a missed one leaves a hole and a repeated one leaves an overlap,
    # and concatenating in sorted order hides both.
    out = bytearray()
    for off, ln, data in chunks:
        if off != len(out):
            raise SystemExit(
                f"chunk at offset {off} does not follow {len(out)} -- "
                f"{'gap' if off > len(out) else 'overlap'} of {abs(off - len(out))} bytes")
        out += data

    open(args.out, 'wb').write(bytes(out))
    print(f"wrote {args.out}: {len(out)} bytes from {len(chunks)} chunk(s)")

    ok = True
    if args.want_len is not None:
        good = len(out) == args.want_len
        ok &= good
        print(f"  length {len(out)} vs phone {args.want_len}: {'OK' if good else 'MISMATCH'}")
    got = fnv1a(bytes(out))
    if args.want_fnv:
        want = int(args.want_fnv, 16)
        good = got == want
        ok &= good
        print(f"  fnv1a {got:016x} vs phone {want:016x}: {'OK' if good else 'MISMATCH'}")
    else:
        print(f"  fnv1a {got:016x}  (NOT VERIFIED -- no --want-fnv given)")

    if out[:4] == b'\x7fELF':
        print("  ELF header present")

    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
