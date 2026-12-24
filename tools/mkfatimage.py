#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Build ONE boot image with THREE boot paths: x86_64 multiboot, x86_64 UEFI,
and arm64.

A fat binary for boot images. Not polyglot machine code -- that would be a stunt
and is not what the problem needs. The observation that makes it tractable:

    OF THE FORMATS INVOLVED, ONLY arm64's `Image` EXECUTES FROM OFFSET 0,
    AND EVEN THERE BYTE 0 IS A BRANCH.

  * arm64 Image  -- loader places the file and jumps to its first byte. `code0`
                    is a branch, so it can reach anywhere in the file.
  * x86 multiboot -- the loader never looks at byte 0. It SCANS the first 8 KiB
                    for a magic and then honours `entry_addr`.

Two entry indirections pointing into two complete, independently compiled
slices. Each architecture carries the other's bytes as dead weight, which is
precisely what a fat binary is.

    offset 0x0000   DOS stub / arm64 Image header -- THE SAME 64 BYTES
                      code0 = 0x91005A4D: its low half is "MZ" for PE, and it
                              decodes as `add x13, x18, #0x16` for arm64
                      code1 = b <arm64 slice entry>
                      image_size at 16, flags at 24, ARMd at 56
                      e_lfanew at 60 -> the PE header, exactly where krc put it
    offset 0x0040   PE headers, untouched from krc --emit=uefi
    offset 0x0400   a standalone multiboot header, inside the 8 KiB scan window
    offset 0x1000   UEFI .text, untouched, PointerToRawData still 0x1000
    offset ...      x86_64 multiboot slice
    offset ...      arm64 slice

THE OFFSET-0 COLLISION, AND THE TRICK THAT DISSOLVES IT. PE demands "MZ" at
byte 0; arm64 executes byte 0. Linux resolved this years ago and the resolution
is the constant above: one 32-bit word whose first two bytes spell MZ and whose
AArch64 meaning is an add into a scratch register. arm64 executes it and falls
through to the branch at byte 4; a PE loader reads two characters and jumps to
e_lfanew. Verified rather than copied -- see the decode in the commit.

WHY THE UEFI SLICE IS THE BASE FILE. krc emits e_lfanew = 0x40 and one section
at PointerToRawData = 0x1000, so building the composite ON TOP of that output
leaves every PE file offset already correct and needs no section-table
rewriting. Only the DOS stub is overwritten, and a PE loader reads nothing there
but e_lfanew.

WHY THE HEADERS DO NOT COLLIDE. The arm64 header occupies bytes 0-63 and holds
no 4-byte-aligned word equal to the multiboot magic, so the x86 scan cannot
false-positive on it. The arm64 loader reads only those 64 bytes and byte 0's
branch, so nothing the x86 slice contains can disturb it. They are blind to each
other by construction, not by luck.

WHAT QEMU DOES NOT ENFORCE, measured by mutation rather than assumed. Setting
`image_size` to 64, and reverting the load_addr patch below, BOTH still boot
here: QEMU reads the whole file in either case. They are kept anyway, because
they are what the formats actually specify -- U-Boot and the arm64 boot protocol
do honour image_size, and a file that only works on a lenient loader is a file
that breaks on real hardware. The gate therefore cannot prove either field, and
says so rather than implying coverage it does not have. The one field that IS
load-bearing here is `code0`: replacing the branch with a NOP kills the arm64
boot and leaves x86_64 untouched.

THE ONE PATCH. krc sets the multiboot `header_addr` and `entry_addr` from
--load-addr, so building the x86 slice with --load-addr = BASE + 0x1000 already
gives both correct values for a slice sitting 0x1000 into the file. Only
`load_addr` needs rewriting, to BASE, so the loader pulls the file in from its
first byte rather than from the slice. Multiboot computes the file offset of
load_addr as (offset of header in file) - (header_addr - load_addr), which then
comes to zero -- the whole file, including the arm64 half.

UEFI IS x86_64 ONLY, and that is a property of PE rather than a shortcut. The
COFF header carries exactly ONE machine type and firmware checks it, so one PE
cannot serve both architectures. This file is therefore PE for x86_64 and raw
Image for arm64 -- three boot paths, not four. An arm64 UEFI boot would need a
second PE and there is nowhere for its machine type to live.
"""
from __future__ import annotations

import argparse
import os
import struct
import subprocess
import sys
from pathlib import Path

DIR = Path(__file__).resolve().parents[1]

MB_MAGIC = 0x1BADB002
ARM64_MAGIC = 0x644D5241

# Where each loader puts the file.
X86_BASE = 0x00400000          # multiboot load address
ARM_TEXT_OFFSET = 0            # QEMU virt: RAM base + this

# Slice placement inside the file.
MB_HDR_OFF = 0x400             # 4-byte aligned, inside the 8 KiB scan, before .text
MZ_ARM64_NOP = 0x91005A4D      # bytes 4D 5A = "MZ"; AArch64 add x13, x18, #0x16
ARM_ALIGN = 0x1000

# arm64 stack. Must clear the loaded image and the harness heap at 0x41000000.
ARM_STACK_TOP = 0x40800000
X86_STACK_TOP = 0x3F0000


def krc() -> str:
    # $KRC first, as test.sh and the shell tools do (KRC="${KRC:-...}")
    if os.environ.get("KRC"):
        return os.environ["KRC"]
    for c in (DIR / "ci/.krc/kernrift/build/krc2",
              Path(__file__).resolve().parent.parent.parent / "KernRift/build/krc2"):
        if c.is_file():
            return str(c)
    return "krc"


def build(args: list[str]) -> str:
    """Run krc and return its stdout+stderr (the `image:` line carries entry=)."""
    r = subprocess.run([krc(), "--asm-strict"] + args, capture_output=True, text=True)
    if r.returncode != 0:
        sys.stderr.write(r.stdout + r.stderr)
        raise SystemExit("krc failed")
    return r.stdout + r.stderr


def entry_of(out: str) -> int:
    for tok in out.split():
        if tok.startswith("entry="):
            return int(tok.split("=", 1)[1])
    raise SystemExit(f"no entry= in krc output:\n{out}")


def find_multiboot(blob: bytes) -> int:
    for off in range(0, min(8192, len(blob)) - 4, 4):
        if struct.unpack_from("<I", blob, off)[0] == MB_MAGIC:
            return off
    raise SystemExit("x86 slice has no multiboot header in its first 8 KiB")


def arm64_b(delta: int) -> int:
    """Encode `b #delta` (delta in BYTES, relative to the branch itself)."""
    if delta % 4:
        raise SystemExit("branch target must be 4-byte aligned")
    imm = delta // 4
    if not (-(1 << 25) <= imm < (1 << 25)):
        raise SystemExit("branch target out of B's +-128 MiB range")
    return 0x14000000 | (imm & 0x03FFFFFF)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--x86-src", default=str(DIR / "kernel.kr"))
    ap.add_argument("--arm64-src", default=str(DIR / "tests/arm64_selftest.kr"))
    ap.add_argument("-o", "--out", default=str(DIR / "apexrift-fat.img"))
    a = ap.parse_args()

    work = DIR / "build-fat"
    work.mkdir(exist_ok=True)
    efi_bin = work / "slice_uefi_x86_64.efi"
    mb_bin = work / "slice_multiboot_x86_64.bin"
    arm_bin = work / "slice_arm64.bin"

    # 1. The UEFI slice IS the base file: its PE offsets are already right.
    build(["--arch=x86_64", "--target=none", "--emit=uefi",
           a.x86_src, "-o", str(efi_bin)])
    img = bytearray(efi_bin.read_bytes())
    if img[:2] != b"MZ":
        raise SystemExit("uefi slice does not start with MZ")
    e_lfanew = struct.unpack_from("<I", img, 0x3C)[0]
    if img[e_lfanew:e_lfanew + 4] != b"PE\0\0":
        raise SystemExit("uefi slice has no PE signature at e_lfanew")
    # The arm64 Image header owns bytes 0-63, with e_lfanew itself living in its
    # reserved word at 60. The PE signature must therefore begin at 64 or later,
    # or the two headers would overlap.
    if e_lfanew < 64:
        raise SystemExit(f"e_lfanew is 0x{e_lfanew:X}; it must be >= 64 or the "
                         f"PE header overlaps the arm64 Image header")

    # 2. multiboot slice, placed after the UEFI image.
    mb_off = (len(img) + ARM_ALIGN - 1) & ~(ARM_ALIGN - 1)
    build(["--arch=x86_64", "--target=none", "--emit=image",
           f"--stack-top={hex(X86_STACK_TOP)}",
           f"--load-addr={hex(X86_BASE + mb_off)}",
           a.x86_src, "-o", str(mb_bin)])
    mb = mb_bin.read_bytes()
    inner = find_multiboot(mb)
    mb_entry = struct.unpack_from("<I", mb, inner + 28)[0]

    # 3. arm64 slice.
    arm_off = (mb_off + len(mb) + ARM_ALIGN - 1) & ~(ARM_ALIGN - 1)
    out = build(["--freestanding", "--arch=arm64", "--target=none", "--emit=image",
                 f"--stack-top={hex(ARM_STACK_TOP)}",
                 f"--load-addr={hex(0x40000000 + ARM_TEXT_OFFSET + arm_off)}",
                 a.arm64_src, "-o", str(arm_bin)])
    arm_entry = entry_of(out)
    arm = arm_bin.read_bytes()

    total = arm_off + len(arm)
    img.extend(b"\0" * (total - len(img)))
    img[mb_off:mb_off + len(mb)] = mb
    img[arm_off:arm_off + len(arm)] = arm

    # 4. The shared 64 bytes. Only the DOS stub is touched; a PE loader reads
    #    nothing here except e_lfanew, which is left exactly as krc wrote it.
    struct.pack_into("<I", img, 0, MZ_ARM64_NOP)                 # "MZ" + add x13
    struct.pack_into("<I", img, 4, arm64_b(arm_off + arm_entry - 4))
    struct.pack_into("<Q", img, 8, ARM_TEXT_OFFSET)
    struct.pack_into("<Q", img, 16, total)
    struct.pack_into("<Q", img, 24, 0xA)
    struct.pack_into("<I", img, 56, ARM64_MAGIC)
    struct.pack_into("<I", img, 0x3C, e_lfanew)                  # restore, byte-for-byte

    # 5. A STANDALONE multiboot header in the PE header padding. The one inside
    #    the multiboot slice sits far past the 8 KiB scan window, so the scan
    #    would never reach it; this is the copy the loader actually finds.
    flags = 0x00010000                                           # a.out kludge
    cksum = (-(MB_MAGIC + flags)) & 0xFFFFFFFF
    struct.pack_into("<8I", img, MB_HDR_OFF,
                     MB_MAGIC, flags, cksum,
                     X86_BASE + MB_HDR_OFF,                      # header_addr
                     X86_BASE,                                   # load_addr: whole file
                     0, 0,                                       # load_end, bss_end
                     mb_entry)                                   # entry_addr
    first = find_multiboot(bytes(img))
    if first != MB_HDR_OFF:
        raise SystemExit(f"a multiboot magic appears at 0x{first:X} before ours at 0x{MB_HDR_OFF:X}")
    if MB_HDR_OFF + 32 > 0x1000:
        raise SystemExit("multiboot header collides with the UEFI .text at 0x1000")

    Path(a.out).write_bytes(bytes(img))

    print(f"{a.out}: {len(img)} bytes")
    print(f"  x86_64 UEFI      : PE at 0x{e_lfanew:X}, .text at 0x1000 (krc layout, untouched)")
    print(f"  x86_64 multiboot : file 0x{mb_off:X}  {len(mb)} B  "
          f"hdr 0x{MB_HDR_OFF:X}  entry 0x{mb_entry:X}")
    print(f"  arm64            : file 0x{arm_off:X}  {len(arm)} B  "
          f"entry +0x{arm_off + arm_entry:X} via code1")


if __name__ == "__main__":
    main()
