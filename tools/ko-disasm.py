#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Disassemble one named function from an aarch64 kernel module, relocations resolved.

    tools/ko-disasm.py wmt_drv.ko mtk_wcn_consys_hw_reg_ctrl

WHY NOT objdump. Two reasons, both of which produce confident nonsense rather
than an error. First, the objdump on this host has no aarch64 support at all
(llvm-objdump and python-capstone do). Second and worse: a .ko is a RELOCATABLE
object, so every address, constant and call target reads as zero until
`.rela.text` is applied. A raw disassembly shows `bl #0xbc94` at address 0xbc94
— which looks like an infinite self-loop and is really a placeholder waiting for
a relocation that names the callee. Anyone reading that literally would conclude
the wrong thing about the code.

So this annotates each instruction with the relocation that lands on it, which
is what turns a wall of zeroes into a call graph.

WHAT IT IS FOR. begonia's connectivity subsystem has no published power
sequence: not in Xiaomi's open kernel, not in the boot kernel, not in mainline.
It exists only inside MediaTek's prebuilt wmt_drv.ko on the phone's vendor
partition. This is how that is read. See docs/RADIO.md.

The module itself is not in this repository and should not be — it is
proprietary. `vendor dump` on the phone plus tools/vendor-pull.py fetch it
verifiably when it is needed.
"""
import argparse
import struct
import sys

try:
    import capstone
except ImportError:
    sys.exit("python capstone is required: pip install capstone")


class Elf:
    def __init__(self, path):
        self.d = open(path, 'rb').read()
        d = self.d
        if d[:4] != b'\x7fELF':
            sys.exit(f"{path}: not an ELF")
        self.shoff = struct.unpack('<Q', d[0x28:0x30])[0]
        self.shent = struct.unpack('<H', d[0x3a:0x3c])[0]
        self.shnum = struct.unpack('<H', d[0x3c:0x3e])[0]
        self.shstrndx = struct.unpack('<H', d[0x3e:0x40])[0]
        self.sh = [self._sh(i) for i in range(self.shnum)]
        # Field 4 is sh_offset and field 5 is sh_size; getting those one apart
        # is how the first version of this decoded the string table as data.
        self.shstr = self.sh[self.shstrndx][4]
        self.byname = {self.secname(s[0]): s for s in self.sh}

    def _sh(self, i):
        o = self.shoff + i * self.shent
        return struct.unpack('<IIQQQQIIQQ', self.d[o:o + 64])

    def _cstr(self, base, off):
        e = self.d.index(b'\0', base + off)
        return self.d[base + off:e].decode('utf-8', 'replace')

    def secname(self, x):
        return self._cstr(self.shstr, x)

    def symbols(self):
        sym = self.byname['.symtab']
        off, size, link = sym[4], sym[5], sym[6]
        strtab = self.sh[link][4]
        out = []
        for o in range(off, off + size, 24):
            n, info, other, shndx, value, sz = struct.unpack('<IBBHQQ', self.d[o:o + 24])
            out.append((self._cstr(strtab, n), value, sz, shndx))
        return out

    def relocs(self, secname='.rela.text'):
        if secname not in self.byname:
            return []
        r = self.byname[secname]
        off, size = r[4], r[5]
        out = []
        for o in range(off, off + size, 24):
            r_off, r_info, r_add = struct.unpack('<QQq', self.d[o:o + 24])
            out.append((r_off, r_info >> 32, r_info & 0xffffffff, r_add))
        return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('module')
    ap.add_argument('function', nargs='?',
                    help='a symbol name; omit and use --addr for a static function')
    # THE INTERESTING FUNCTIONS OFTEN HAVE NO SYMBOL. wmt_drv.ko's per-SoC CONSYS
    # operations are 41 static functions in .text 0x3874-0x6434 with nothing in
    # the symbol table pointing at them -- they are reachable only through the
    # consys_ic_ops table, by address. A tool that could only take a name could
    # not read the part that matters.
    ap.add_argument('--addr', help='hex address within the section')
    # base 0, so --size 0x30 means 48 and not an argparse error.
    ap.add_argument('--size', type=lambda x: int(x, 0), default=256)
    ap.add_argument('--section', default='.text')
    args = ap.parse_args()

    elf = Elf(args.module)
    syms = elf.symbols()

    if args.addr:
        addr = int(args.addr, 16)
        size = args.size
        shndx = elf.sh.index(elf.byname[args.section])
        label = f"{args.section}+0x{addr:x}"
    else:
        if not args.function:
            sys.exit("give a function name or --addr")
        target = None
        for name, value, sz, sh_i in syms:
            if name == args.function:
                target = (value, sz, sh_i)
                break
        if target is None:
            sys.exit(f"{args.function}: not in this module's symbol table")
        addr, size, shndx = target
        if size == 0:
            sys.exit(f"{args.function}: zero size — nothing to disassemble")
        label = args.function

    sec = elf.sh[shndx]
    secoff = sec[4]
    code = elf.d[secoff + addr: secoff + addr + size]

    # Relocations that land inside this function, keyed by address.
    relsec = '.rela' + elf.secname(sec[0])
    here = {}
    for r_off, sidx, rtype, r_add in elf.relocs(relsec):
        if addr <= r_off < addr + size:
            n = syms[sidx][0] if sidx < len(syms) else '?'
            if not n:
                n = '(section %d)' % syms[sidx][3]
            here.setdefault(r_off, []).append((n, r_add))

    print(f"{label}  @ {elf.secname(sec[0])}+0x{addr:x}  ({size} bytes)")
    print("  relocations are shown against the instruction they patch;")
    print("  an operand printed as 0 or as its own address is a placeholder.\n")

    md = capstone.Cs(capstone.CS_ARCH_ARM64, capstone.CS_MODE_LITTLE_ENDIAN)
    for ins in md.disasm(code, addr):
        line = f"  {ins.address:06x}  {ins.mnemonic:<8} {ins.op_str}"
        if ins.address in here:
            tags = ", ".join(
                n + (f" + 0x{a:x}" if a else "") for n, a in here[ins.address])
            line = f"{line:<52} ; {tags}"
        print(line)
    return 0


if __name__ == '__main__':
    sys.exit(main())
