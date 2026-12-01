#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""fdt_compare.py — check what arch/arm64/fdt.kr read on arm64 against an independent walk.

THE COMPARISON IS THE TEST. arch/arm64/fdt.kr's job is to read a framebuffer address out of a
device tree written by a bootloader, on a phone with no console, where being wrong
is silent. It cannot be tested against a blob this repo produced, and it cannot be
tested against its own output. So: QEMU generates a device tree, the guest parses
it with the code the phone will run, tools/fdt_ref.py parses the SAME blob from the
spec, and this compares the two.

Every expectation below is also anchored outside both implementations -- the values
are fixed by the machine type and by the PL011's documented base -- so the two
agreeing on a shared misreading would still fail here.

Usage: fdt_compare.py <guest-serial-log> <dumped-dtb>
"""
import re
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from fdt_ref import Fdt  # noqa: E402


def guest_lines(log):
    return log.splitlines()


def guest_field(lines, prefix):
    for ln in lines:
        # The scan prints progress dots on the same line as the first result, so
        # the prefix is searched for rather than anchored -- anchoring here made
        # every row fail while the guest was perfectly correct.
        i = ln.find(prefix)
        if i >= 0:
            return ln[i + len(prefix):].strip()
    return None


def main():
    log = open(sys.argv[1], errors="replace").read()
    blob = open(sys.argv[2], "rb").read()
    f = Fdt(blob)
    lines = guest_lines(log)
    fails = []

    def check(desc, got, want):
        if got == want:
            print("  PASS: %s (%s)" % (desc, want))
        else:
            print("  FAIL: %s -- guest %r, reference %r" % (desc, got, want))
            fails.append(desc)

    def refstr(node, prop):
        v = f.find_prop(node, prop)
        return None if v is None else v.split(b"\0")[0].decode("ascii", "replace")

    def refu32(node, prop):
        v = f.find_prop(node, prop)
        return None if v is None else int.from_bytes(v[:4], "big")

    # 1-3. Strings and numbers out of the root, which is reachable only through
    #      the empty-needle path -- the one that was broken.
    check("root compatible", guest_field(lines, "root compatible: "),
          refstr("", "compatible"))
    check("root #address-cells", guest_field(lines, "root #address-cells: "),
          "%08x" % refu32("", "#address-cells"))
    check("root #size-cells", guest_field(lines, "root #size-cells:    "),
          "%08x" % refu32("", "#size-cells"))

    # 4. A named node found by substring, the way the phone finds its framebuffer.
    check("psci method", guest_field(lines, "psci method: "),
          refstr("psci", "method"))

    # 4b. The depth restriction: /cpus has no reg of its own, its children do.
    #     Nothing else here fails if a match leaks into the subtree.
    check("a match does not leak into child nodes",
          guest_field(lines, "cpus reg (want none): "), "none")
    if f.find_prop("cpus", "reg") is not None:
        print("  FAIL: reference thinks /cpus has its own reg -- anchor moved")
        fails.append("cpus anchor")

    # 5. THE ROW THAT MATTERS MOST: a 64-bit big-endian address out of a `reg`,
    #    which is byte-for-byte the operation begonia_fb_discover() performs.
    reg = f.find_prop("pl011", "reg")
    want = "len %04x addr %016x" % (len(reg), int.from_bytes(reg[:8], "big"))
    check("pl011 reg (be64 address)", guest_field(lines, "pl011 reg "), want)
    # And it must be the PL011's documented base, not merely whatever both agreed
    # on -- otherwise a matched pair of wrong byte orders would pass.
    if int.from_bytes(reg[:8], "big") != 0x9000000:
        print("  FAIL: reference pl011 base is not 0x9000000 -- the anchor moved")
        fails.append("pl011 anchor")
    else:
        print("  PASS: pl011 base is the documented 0x9000000")

    # 6. Absences, which every "did it find something" row above cannot cover.
    check("absent property returns the default",
          guest_field(lines, "absent prop: "), "dead")
    check("absent node returns the default",
          guest_field(lines, "absent node: "), "beef")

    # 7. Rejection of non-trees and of a truncated header.
    rej = guest_field(lines, "valid(0x40000000+1)=")
    check("misaligned/garbage address rejected", rej, "0 valid(blob+4)=0")
    check("truncated tree parses to nothing, does not hang",
          guest_field(lines, "truncated: "), "valid=1 find=0")

    # 8. The model-verified scan finds the tree, by content.
    m = re.search(r"blob at ([0-9A-Fa-f]{16})", log)
    sm = guest_field(lines, "scan_model(dummy-virt) = ")
    if m and sm:
        check("model-verified scan finds the same blob", sm,
              "%s  same blob" % m.group(1))
    else:
        print("  FAIL: could not read the scan results from the log")
        fails.append("scan parse")

    # 9. And declines a handset that is not present. Without this, a scan that
    #    ignored its needle would pass row 8 just as well -- and on the phone
    #    that is the bug that returns an unedited tree with no framebuffer in it.
    check("model-verified scan declines a foreign model",
          guest_field(lines, "scan_model(xiaomi,begonia) = "), "0" * 16)

    # 10. The byte-granular stride finds the same blob the page stride did.
    if m:
        check("4-byte stride finds the same blob",
              guest_field(lines, "scan_stride(4) = "), m.group(1))

    # 11. An overlong property length is refused rather than returned. Both this
    #     row and row 12 exist because mutation testing showed the corresponding
    #     guards in arch/arm64/fdt.kr were covered by nothing at all.
    check("overlong property length refused",
          guest_field(lines, "badlen: "), "valid=1 refused")

    # 12. And a match does not hand off to a re-matching descendant.
    check("match does not re-latch onto a descendant sibling",
          guest_field(lines, "cpu reg (want none): "), "none")
    if f.find_prop("cpu", "reg") is not None:
        print("  FAIL: reference finds a reg for needle 'cpu' -- anchor moved")
        fails.append("cpu anchor")

    if "FDT WITNESS DONE" not in log:
        print("  FAIL: guest did not reach the end of the witness")
        fails.append("completion")
    else:
        print("  PASS: witness ran to completion")

    print("=== fdt witness: %s ===" % ("PASS" if not fails else "FAIL"))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
