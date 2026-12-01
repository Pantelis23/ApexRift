#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Append a program bundle to an ApexRift kernel image.

    mkbundle.py <image> <name>=<file> [<name>=<file> ...]

The image is padded to exactly PAD bytes and the bundle appended, so the bundle
always begins at load_addr + PAD = 0x640000. The kernel reads it from that fixed
address (see bundle_install in kernel.kr).

This works because the multiboot header sets load_end_addr = 0, meaning "load
the whole file" -- appended bytes are loaded contiguously with the kernel, with
no loader involvement. A fixed address beats scanning for the magic: a scan
would eventually match the kernel's own copy of that constant.

PAD PUTS THE BUNDLE ABOVE THE KERNEL'S FIXED BUFFERS, NOT MERELY ABOVE THE
KERNEL. It was 0x100000 -- one page short of nothing -- and the bundle therefore
started at 0x500000 and ran straight through the shell's buffers at 0x600000.
That was not theoretical: krc.arx is 1.2 MB, so `run /bin/krc` reported a
checksum mismatch on a container that was perfect on disk, because put_hex had
written into HEXBUF at 0x602000 during boot, before bundle_install copied the
payload out. The buffers end at 0x631400; 0x640000 clears them with a page of
margin either side of the round number.

BUNDLE_LIMIT is the other end. The bundle may grow until it reaches the three
page directories ar_mm_map4g builds at 0x1400000, and the check below is the
only thing standing between a large program and silently mapping garbage: the
overrun would corrupt the page tables, not the payload, and would not look like
a bundle problem from anywhere in the resulting crash.
"""
import struct
import sys

LOAD_ADDR = 0x400000    # multiboot load address; must match test.sh/run.sh
PAD = 0x240000          # image padded to 2.25 MiB -> bundle at 0x640000
BUNDLE_LIMIT = 0x1400000  # first fixed allocation above it: ar_mm_map4g's PDs
MAGIC = b"ARXBUND1"
NAME_LEN = 16
ENTRY = 24              # name[16] + off u32 + size u32
MAX_ENTRIES = 32        # must match BUNDLE_MAX in kernel.kr


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    img_path, specs = argv[1], argv[2:]
    if len(specs) > MAX_ENTRIES:
        sys.exit(f"mkbundle: {len(specs)} programs exceeds BUNDLE_MAX={MAX_ENTRIES}")

    img = bytearray(open(img_path, "rb").read())
    if len(img) > PAD:
        # Loud, not silent: past this point the bundle would start below
        # 0x640000 and the kernel would read the tail of the kernel as a header.
        sys.exit(f"mkbundle: kernel image is {len(img)} bytes, over the {PAD} pad. "
                 f"Raise PAD here AND BUNDLE_BASE in kernel.kr together.")
    img += b"\0" * (PAD - len(img))

    progs = []
    for spec in specs:
        if "=" not in spec:
            sys.exit(f"mkbundle: expected <name>=<file>, got {spec!r}")
        name, path = spec.split("=", 1)
        raw = name.encode()
        if not raw or len(raw) >= NAME_LEN:
            sys.exit(f"mkbundle: name {name!r} must be 1..{NAME_LEN - 1} bytes")
        progs.append((raw, open(path, "rb").read()))

    header = len(MAGIC) + 8 + ENTRY * len(progs)
    blob, entries, off = bytearray(), bytearray(), header
    for raw, data in progs:
        entries += raw.ljust(NAME_LEN, b"\0") + struct.pack("<II", off, len(data))
        blob += data
        off += len(data)

    bundle = MAGIC + struct.pack("<II", len(progs), 0) + bytes(entries) + bytes(blob)
    end = LOAD_ADDR + len(img) + len(bundle)
    if end > BUNDLE_LIMIT:
        # AT BUILD TIME, where it is a message, rather than at boot, where it is
        # a machine that maps the wrong pages. bundle_install repeats the check
        # against the same constant for a bundle this script did not produce.
        sys.exit(f"mkbundle: the bundle would end at {end:#x}, past the "
                 f"{BUNDLE_LIMIT:#x} window limit by {end - BUNDLE_LIMIT} bytes. "
                 f"Ship fewer or smaller programs, or move the page directories "
                 f"in ar_mm_map4g and raise BUNDLE_LIMIT here AND in kernel.kr.")
    open(img_path, "wb").write(bytes(img) + bundle)
    named = ", ".join(f"{r.decode()} ({len(d)}B)" for r, d in progs)
    print(f"[bundle] {len(progs)} file(s) at {LOAD_ADDR + PAD:#x}"
          f" (ends {end:#x}, limit {BUNDLE_LIMIT:#x}): {named}")


if __name__ == "__main__":
    main(sys.argv)
