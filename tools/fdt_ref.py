#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""fdt_ref.py — an independent flattened-device-tree walker, for ground truth.

WHY THIS EXISTS. arch/arm64/fdt.kr reads the framebuffer address out of the device tree
MediaTek's LK leaves on a phone with no console. A wrong answer there is a black
screen, and so is a runaway loop, so the parser has to be known-correct BEFORE it
is trusted on hardware -- and a test written against a blob this repo generated
would only prove the parser agrees with itself.

This is written from the DTB spec (v0.4, §5) rather than by porting arch/arm64/fdt.kr, so
that when the two agree about a real blob the agreement means something. It
deliberately does NOT use pyfdt or libfdt: a wrapper around the same C library
QEMU used to WRITE the blob would be checking the producer against itself.

Usage:  fdt_ref.py <blob> <node-substring> <property>
        fdt_ref.py <blob> --dump          # every node path, one per line

`node-substring` matches the same way arch/arm64/fdt.kr's fdt_contains does -- the first
node whose NAME contains the needle, with "" matching the root -- because that
is the semantic the phone needs for `mblock-15-framebuffer`.
"""
import sys, struct

FDT_BEGIN_NODE, FDT_END_NODE, FDT_PROP, FDT_NOP, FDT_END = 1, 2, 3, 4, 9


def be32(b, o):
    return struct.unpack_from(">I", b, o)[0]


class Fdt:
    def __init__(self, blob):
        self.b = blob
        if be32(blob, 0) != 0xD00DFEED:
            raise ValueError("bad magic %#x" % be32(blob, 0))
        self.totalsize = be32(blob, 4)
        self.off_struct = be32(blob, 8)
        self.off_strings = be32(blob, 12)

    def string(self, off):
        e = self.b.index(b"\0", self.off_strings + off)
        return self.b[self.off_strings + off:e].decode("ascii", "replace")

    def walk(self):
        """Yield (event, depth, name_or_propname, value) in document order."""
        p = self.off_struct
        depth = 0
        while p < self.totalsize:
            tok = be32(self.b, p)
            p += 4
            if tok == FDT_BEGIN_NODE:
                e = self.b.index(b"\0", p)
                name = self.b[p:e].decode("ascii", "replace")
                p = (e + 1 + 3) & ~3
                depth += 1
                yield ("node", depth, name, None)
            elif tok == FDT_END_NODE:
                yield ("end", depth, None, None)
                depth -= 1
            elif tok == FDT_PROP:
                plen = be32(self.b, p)
                noff = be32(self.b, p + 4)
                p += 8
                val = self.b[p:p + plen]
                p = (p + plen + 3) & ~3
                yield ("prop", depth, self.string(noff), val)
            elif tok == FDT_NOP:
                continue
            elif tok == FDT_END:
                return
            else:
                raise ValueError("unknown token %#x at %#x" % (tok, p - 4))

    def find_prop(self, node_needle, prop):
        """The first node whose name contains `node_needle` and which has a
        property named `prop`, returning that property. Only the node's OWN
        properties count, not its descendants'.

        Matching arch/arm64/fdt.kr's semantic is necessary for the comparison to mean
        anything, but the shared answers are still anchored outside both: the
        values this walk produces for QEMU's tree ("linux,dummy-virt", 2, 2,
        0x9000000) are fixed by the machine type and the PL011's documented
        base, so agreement cannot come from a shared misreading."""
        in_match, match_depth = False, 0
        for ev, depth, name, val in self.walk():
            if ev == "node":
                if not in_match and node_needle in name:
                    in_match, match_depth = True, depth
            elif ev == "end":
                if in_match and depth == match_depth:
                    in_match = False
            elif ev == "prop" and in_match and depth == match_depth and name == prop:
                return val
        return None


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    blob = open(sys.argv[1], "rb").read()
    f = Fdt(blob)
    if sys.argv[2] == "--dump":
        path = []
        for ev, depth, name, val in f.walk():
            if ev == "node":
                path.append(name)
                print("/" + "/".join(x for x in path if x))
            elif ev == "end":
                path.pop()
        return 0
    if sys.argv[2] == "--header":
        print("totalsize %#x off_struct %#x off_strings %#x"
              % (f.totalsize, f.off_struct, f.off_strings))
        return 0
    v = f.find_prop(sys.argv[2], sys.argv[3])
    if v is None:
        print("<none>")
        return 1
    # Report both readings, since which one is right depends on the property and
    # a caller comparing against the guest needs to see the same bytes it saw.
    print("len=%d hex=%s" % (len(v), v.hex()))
    if len(v) >= 4:
        print("be32=%#x" % be32(v, 0))
    if len(v) >= 8:
        print("be64=%#x" % struct.unpack_from(">Q", v, 0)[0])
    if v.endswith(b"\0"):
        print("str=%r" % v.split(b"\0")[0].decode("ascii", "replace"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
