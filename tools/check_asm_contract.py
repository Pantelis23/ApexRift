#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""check_asm_contract.py -- every register a non-@naked asm block writes must be named.

THE CONTRACT (KernRift 2.11.1, #214; docs/LANGUAGE.md section 14 of the pinned
compiler). A variable keeps its value across an asm block unless the block names
its register, so every integer register the block WRITES has to be listed in
in(), out() or clobbers(). An unnamed write is undefined behaviour: the register
allocator is free to be keeping a live value in exactly that register, and the
block silently replaces it. Nothing fails to compile and nothing faults -- some
variable after the block simply holds the wrong number.

WHY A CHECKER AND NOT THE COMPILER. krc knows what its own inline assembler
writes but does not diagnose an unnamed write (reported to KernRift). The
krc-repin branch found 83 such blocks by scanning, annotated them with zero
bytes changed on every target, and this script is what keeps the next one from
being added silently.

WHAT IS MODELLED. Each string of an asm block is one instruction (the language
requires it). Written registers:
  arm64: the destination of every instruction that has one, both registers of
         ldp, the status register of stxr/stlxr, a pre/post-index base, blr
         (every caller-saved register plus x30), smc/hvc (x0-x3: SMCCC returns
         results there even when a call is refused).
  x86_64: cpuid (rax rbx rcx rdx), rdmsr/rdtsc (rax rdx), rdtscp (+rcx),
         syscall (rcx r11 by the instruction; rax by the convention), `int`
         (rcx: ApexRift's own int 0x80 stub ends `pop rcx`, see core/syscall.kr's
         syscall_stub), `call reg` (every caller-saved register), the destination
         of mov/movzx/lea/xor/add/sub/and/or/shl/shr/not/neg/inc/dec/in/pop, both
         xchg operands.
Raw-hex words cannot be decoded and are refused in a non-naked block.

THE ONE ALLOWLIST: `svc #0`. ApexRift's SVC stub (arch/arm64/a64_svc.kr,
a64_stub_build) saves x0-x30, ELR and SPSR and restores every one of them except
x0, the result -- so an svc block's only write is x0, and every svc block must
name x0 (out(x0 -> r)). The checker enforces that much.

@naked bodies are out of scope: nothing is allocated there, the body owns every
register (the language says so).

Usage: check_asm_contract.py [root]     (default: the tree this file is in)
Exit 0 = every block names what it writes; 1 = at least one does not.
"""
import os
import re
import sys

X86_SUB = {}
for _r in "abcd":
    for _n in ("r%sx", "e%sx", "%sx", "%sl", "%sh"):
        X86_SUB[_n % _r] = "r%sx" % _r
for _r in ("si", "di", "bp"):
    for _n in ("r" + _r, "e" + _r, _r, _r + "l"):
        X86_SUB[_n] = "r" + _r
for _i in range(8, 16):
    for _s in ("", "d", "w", "b"):
        X86_SUB["r%d%s" % (_i, _s)] = "r%d" % _i
X86_CALLER = {"rax", "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11"}
A64_CALLER = {"x%d" % i for i in range(19)} | {"x30"}
A64_NOWRITE = {"msr", "str", "stp", "dc", "ic", "tlbi", "br", "ret", "eret", "nop",
               "wfi", "wfe", "sev", "isb", "dsb", "dmb", "brk", "b", "cbz", "cbnz"}
A64_HINT = re.compile(r"\bx\d+\b|\b(mrs|msr|svc|smc|hvc|eret|dsb|dmb|isb|ldr|str|ldp|stp|"
                      r"movz|movk|dc|ic|tlbi|wfi|wfe|sev|blr|bic|orn)\b")


def x86_reg(t):
    return X86_SUB.get(t.strip().lower())


def a64_reg(t):
    m = re.fullmatch(r"x(\d+)", t.strip().lower())
    return t.strip().lower() if m and int(m.group(1)) <= 30 else None


def written_x86(ins):
    mn, _, rest = ins.partition(" ")
    ops = [o.strip() for o in rest.split(",")] if rest else []
    if mn == "cpuid":
        return {"rax", "rbx", "rcx", "rdx"}
    if mn in ("rdmsr", "rdtsc"):
        return {"rax", "rdx"}
    if mn == "rdtscp":
        return {"rax", "rdx", "rcx"}
    if mn == "syscall":
        return {"rax", "rcx", "r11"}
    if mn == "int":
        return {"rcx"}
    if mn == "call":
        return set(X86_CALLER)
    if mn == "xchg":
        return {r for r in (x86_reg(o) for o in ops) if r}
    if mn in ("in", "pop", "mov", "movzx", "lea", "xor", "add", "sub", "and", "or",
              "shl", "shr", "not", "neg", "inc", "dec") and ops:
        r = x86_reg(ops[0])
        return {r} if r else set()
    return set()


def written_a64(ins):
    mn, _, rest = ins.partition(" ")
    ops = [o.strip() for o in re.split(r",(?![^\[]*\])", rest)] if rest else []
    w = set()
    m = re.search(r"\[(x\d+)[^\]]*\]!", ins) or re.search(r"\[(x\d+)\]\s*,\s*#", ins)
    if m:
        w.add(m.group(1))
    if mn in ("smc", "hvc"):
        return w | {"x0", "x1", "x2", "x3"}
    if mn == "svc":
        return w | {"x0"}
    if mn == "blr":
        return w | A64_CALLER
    if mn in A64_NOWRITE:
        return w
    if mn in ("ldp", "ldxp", "ldaxp"):
        return w | {r for r in (a64_reg(o) for o in ops[:2]) if r}
    if ops:
        r = a64_reg(ops[0])
        if r:
            w.add(r)
    return w


def strip_comments(src):
    """Blank out // and /* */ comments, keeping strings and line numbers intact."""
    out, i, n, in_str = [], 0, len(src), False
    while i < n:
        c = src[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(src[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        if src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
            continue
        if src.startswith("/*", i):
            j = src.find("*/", i + 2)
            seg = src[i:(j + 2 if j >= 0 else n)]
            out.append("\n" * seg.count("\n"))
            i = j + 2 if j >= 0 else n
            continue
        out.append(c)
        i += 1
    return "".join(out)


ASM = re.compile(r"\basm\s*(\(|\{)")
CLAUSE = re.compile(r"\s*(in|out|clobbers)\s*\(([^)]*)\)", re.S)
FN = re.compile(r"^[ \t]*((?:@\w+[ \t]+)*)fn[ \t]+(\w+)", re.M)


def scan(path):
    src = strip_comments(open(path, encoding="utf-8", errors="replace").read())
    fns = []
    for m in FN.finditer(src):
        naked = "@naked" in m.group(1)
        # An attribute on the line(s) above binds to this fn (KernRift: the NEXT fn).
        prev = src[max(0, m.start() - 200):m.start()].rstrip().split("\n")
        if prev and prev[-1].strip().startswith("@naked"):
            naked = True
        fns.append((m.start(), m.group(2), naked))
    found = []
    for m in ASM.finditer(src):
        close = ")" if m.group(1) == "(" else "}"
        j, in_str = m.end(), False
        while j < len(src):
            c = src[j]
            if in_str:
                in_str = c != '"'
            elif c == '"':
                in_str = True
            elif c == close:
                break
            j += 1
        strs = re.findall(r'"([^"]*)"', src[m.end():j])
        named, k = set(), j + 1
        while True:
            cm = CLAUSE.match(src, k)
            if not cm:
                break
            for a in cm.group(2).split(","):
                a = a.strip()
                if not a:
                    continue
                if "->" in a:
                    lhs, rhs = (x.strip() for x in a.split("->", 1))
                    a = rhs if cm.group(1) == "in" else lhs
                named.add(a.lower())
            k = cm.end()
        fn = None
        for pos, name, naked in fns:
            if pos < m.start():
                fn = (name, naked)
        if fn and fn[1]:
            continue
        written, raw, is_svc = set(), [], False
        for s in strs:
            ins = re.sub(r"\s+", " ", s.strip().lower())
            if ins.startswith("0x"):
                raw.append(s)
                continue
            if ins.startswith("svc"):
                is_svc = True
            written |= written_a64(ins) if A64_HINT.search(ins) else written_x86(ins)
        line = src.count("\n", 0, m.start()) + 1
        found.append(dict(path=path, line=line, fn=fn[0] if fn else "?", strs=strs,
                          unnamed=sorted(written - named), raw=raw, svc=is_svc))
    return found


def main():
    root = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else \
        os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    files = []
    for d, dirs, fs in os.walk(root):
        rel = os.path.relpath(d, root)
        # ci/ holds the pinned KernRift tree; build-* and dot-dirs are products.
        dirs[:] = [x for x in dirs if not (rel == "." and (x == "ci" or x.startswith("build")))
                   and not x.startswith(".")]
        files += [os.path.join(d, f) for f in fs if f.endswith(".kr")]
    blocks = []
    for f in sorted(files):
        blocks += scan(f)
    bad = [b for b in blocks if b["unnamed"] or b["raw"]]
    svc = [b for b in blocks if b["svc"]]
    for b in bad:
        what = ("writes %s without naming it" % ",".join(b["unnamed"])) if b["unnamed"] \
            else "has a raw-hex word, which cannot be checked"
        print("  FAIL: %s:%d (fn %s) %s: %s" % (os.path.relpath(b["path"], root), b["line"],
              b["fn"], what, " ; ".join(b["strs"])[:120]))
    print("  %d non-naked asm blocks checked (%d svc #0 blocks: x0 only, see the header)"
          % (len(blocks), len(svc)))
    if bad:
        print("=== asm contract: FAIL -- list every register a block writes in "
              "in()/out()/clobbers() ===")
        return 1
    print("=== asm contract: PASS ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
