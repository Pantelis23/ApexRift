#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# krcimg-blob.py — the host half of the compiler image's source channel.
#
# The image has no disk, no firmware interface and no hypervisor channel; the
# only way source gets in is by being PART OF THE IMAGE FILE. The build pads the
# file out to KRI_BLOB_ADDR - load-addr and appends a blob there, and the boot
# protocol's "load the whole file" rule puts it at that address in RAM. See
# krcimg/krcimg_board_x86.kr for why that rule holds (multiboot load_end_addr = 0,
# read out of the emitted header rather than assumed).
#
# WHY A TREE AND NOT A FILE. Everything the image compiled before this carried
# ZERO imports -- krc.kr is one generated blob -- so one appended file was
# enough. kernel.kr has 28 imports resolving to 30 files across two directories,
# and krc resolves them RELATIVE TO THE IMPORTING FILE through file_open. So the
# image has to be handed a tree with its relative paths intact, or the import
# machinery has nothing to resolve against.
#
#   closure ROOT ENTRY   print ENTRY's transitive imports, ROOT-relative, in
#                        krc's own order
#   pack IMG LOAD BLOB CMDLINE GUEST=HOST...   append the tree
#
# `pack` also writes IMG.manifest: one `sha256 size guestpath` line per file, in
# blob order, which is exactly the format the image prints back over the serial
# line. Comparing the two is then a `diff`, and it is a REAL check rather than a
# tautology because the guest's side is read back out of ArFS after the compiler
# has been near it, not echoed from the blob.

import hashlib
import os
import struct
import sys

MAGIC = b'KRCIMGT1'
HDR = 32


# --- the import closure ------------------------------------------------------
#
# This RE-IMPLEMENTS krc's import scanner, which is a duplication and therefore
# a risk: if the two ever disagree the image is handed a tree with a file
# missing. That is loud rather than silent (the compile inside the guest fails
# on undeclared identifiers), and the two were checked against each other with
# `strace -e trace=file` on the host compile of kernel.kr -- 30 files, same set,
# same order. Verify it that way again if this ever looks wrong.
#
# The rules, all of them from krc's import_process/import_resolve:
#   * only leading imports count -- whitespace and // comments may precede them,
#     and the FIRST line that is not an import stops the scan. A mid-file import
#     is silently ignored, which is a trap this tree has been bitten by.
#   * a name resolves against the DIRECTORY OF THE IMPORTING FILE.
#   * an already-seen file is not re-entered, so the order is depth-first with
#     first-visit wins.
def closure(root, entry):
    seen = []

    def dir_of(p):
        i = p.rfind('/')
        return p[:i + 1] if i >= 0 else ''

    def walk(rel):
        if rel in seen:
            return
        seen.append(rel)
        try:
            data = open(os.path.join(root, rel), 'rb').read()
        except OSError as e:
            sys.exit(f"krcimg-blob: cannot read import {rel}: {e}")
        pos = 0
        while pos < len(data):
            while True:
                skipped = False
                while pos < len(data) and data[pos] in b' \t\r\n':
                    pos += 1
                    skipped = True
                if data[pos:pos + 2] == b'//':
                    pos += 2
                    while pos < len(data) and data[pos] != 10:
                        pos += 1
                    skipped = True
                if not skipped:
                    break
            if data[pos:pos + 6] != b'import':
                break
            q = pos + 6
            while q < len(data) and data[q] in b' \t':
                q += 1
            if q >= len(data) or data[q] != 34:
                break
            q += 1
            ne = q
            while ne < len(data) and data[ne] != 34:
                ne += 1
            walk(dir_of(rel) + data[q:ne].decode())
            pos = ne + 1

    walk(entry)
    return seen


# --- the blob ----------------------------------------------------------------
#
# Header, 32 bytes:
#     0   "KRCIMGT1"
#     8   u64 file count
#     16  u64 offset of a NUL-terminated command line, or 0 for the image's own
#     24  u64 offset of the first entry
# Entry, 8-byte aligned:
#     0   u64 name length, excluding the NUL
#     8   u64 data length
#     16  name bytes + NUL, padded to 8
#     +   data bytes, padded to 8
#
# The name is NUL-TERMINATED IN THE BLOB even though its length is given, so the
# image can hand the pointer straight to fs_create with no copy and no stack
# buffer. The length is kept anyway because it is what makes the entry walkable
# without a strlen, and the walk is the part that must not run off the end.
#
# OFFSETS RATHER THAN A PACKED LAYOUT, as in the format this replaces: the
# builder can move the two payloads around and the image does not redo any
# arithmetic. The magic changed with the layout (it was "KRCIMGSR", one file)
# so that a stale image and a new script cannot silently misparse each other.
def align8(n):
    return (n + 7) & ~7


def pack(img, load, blob, cmdline, specs):
    off = blob - load
    d = open(img, 'rb').read()
    if len(d) > off:
        sys.exit(f"krcimg-blob: image is {len(d)} bytes but the blob offset is "
                 f"{off}; raise KRI_BLOB_ADDR in krcimg_board_*.kr")

    files = []
    for s in specs:
        if '=' not in s:
            sys.exit(f"krcimg-blob: expected guest=host, got {s!r}")
        guest, host = s.split('=', 1)
        if not guest.startswith('/'):
            sys.exit(f"krcimg-blob: guest path must be absolute: {guest!r}")
        files.append((guest.encode(), open(host, 'rb').read()))

    cmd = cmdline.encode() if cmdline else b''
    cmd_off = HDR if cmd else 0
    tree_off = align8(HDR + (len(cmd) + 1 if cmd else 0))

    body = bytearray(MAGIC + struct.pack('<QQQ', len(files), cmd_off, tree_off))
    if cmd:
        body += cmd + b'\0'
    body += b'\0' * (tree_off - len(body))
    for name, data in files:
        body += struct.pack('<QQ', len(name), len(data))
        body += name + b'\0'
        body += b'\0' * (align8(len(name) + 1) - (len(name) + 1))
        body += data
        body += b'\0' * (align8(len(data)) - len(data))

    with open(img, 'wb') as f:
        f.write(d + b'\0' * (off - len(d)) + bytes(body))

    with open(img + '.manifest', 'w') as f:
        for name, data in files:
            f.write(f"{hashlib.sha256(data).hexdigest()} {len(data)} "
                    f"{name.decode()}\n")

    total = sum(len(data) for _, data in files)
    print(f"  blob: {len(files)} file(s), {total} bytes of source at 0x{blob:x} "
          f"(file offset {off}, {off - len(d)} bytes of padding); "
          f"image is now {os.path.getsize(img)} bytes")
    if cmd:
        print(f"  command line in the blob: {cmd.decode()}")


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__ or "usage: krcimg-blob.py closure|pack ...")
    if argv[1] == 'closure':
        for rel in closure(argv[2], argv[3]):
            print(rel)
    elif argv[1] == 'pack':
        pack(argv[2], int(argv[3], 0), int(argv[4], 0), argv[5], argv[6:])
    else:
        sys.exit(f"krcimg-blob: unknown subcommand {argv[1]!r}")


if __name__ == '__main__':
    main(sys.argv)
