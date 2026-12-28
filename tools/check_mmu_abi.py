#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""check_mmu_abi.py — the raw register writes that depend on x0, so prove it.

arch/arm64/mmu_arm64.kr's mmu_msr_mair/tcr/ttbr0 are written as a KernRift function taking one
argument whose body is a single instruction `msr <sysreg>, x0` (spelled as a
mnemonic since the pin moved to e10f4f9; it was a raw word before, and the
bytes are the same). That works only because krc's arm64 prologue does not
touch x0 before the first statement -- which is a property of its register
allocator, not a guarantee of anything.

arch/arm64/a64_sysreg.kr's functions make the same bet in a stronger form: x0
has to survive across TWO OR THREE raw words in the same function (an mrs, an
optional msr, then the str or msr that finally consumes it), not just to the
first one. Its final raw word in each function -- `str x1, [x0]` or
`msr daif, x0` -- is what actually reads x0, so that word is what this script
checks; the intervening mrs/msr words touch x1 and PSTATE, not x0, so they add
no new x0 hazard for this checker to look for. rec_persist is the same shape:
`dc cvac, x0` followed by a `dsb sy` that touches no register.

If any of this ever changes, the symptom is not a compile error. It is a phone
that configures its MMU -- or masks/restores its interrupts -- from whatever
happened to be in x0, faults or hangs, and shows a bootloader splash forever,
on hardware with no console. So it is checked here and the build fails instead.

Usage: check_mmu_abi.py <arm64 image>
"""
import re
import subprocess
import sys

# little-endian words, verified against llvm-mc.
TARGETS = {
    "msr mair_el1, x0":  "00a218d5",
    "msr tcr_el1, x0":   "402018d5",
    "msr ttbr0_el1, x0": "002018d5",
    # arch/arm64/a64_sysreg.kr. `str x1, [x0]` is emitted identically by THREE
    # functions (a64_st_cntvct, a64_st_daif, a64_st_daif_masked), so every
    # occurrence in the image is checked below, not just the first.
    "str x1, [x0]":      "010000f9",
    "msr daif, x0":       "20421bd5",
    # arch/arm64/a64_sysreg.kr's rec_persist, and arch/arm64/mmu_arm64.kr's
    # mmu_dc_cvac, which emit the same word. It makes the SAME x0 bet as
    # everything above and is the one whose failure is silent: a clean of the
    # wrong line does not fault, it just leaves the crash record in a dirty line
    # that the next reset discards, so the record reads COLD forever and looks
    # like a record bug rather than an ABI one.
    "dc cvac, x0":       "207a0bd5",
    # arch/arm64/mmu_arm64.kr's mmu_dc_civac, used by mmu_block_retag to empty a
    # block of cache lines BEFORE it stops being cacheable. Same x0 bet, and its
    # failure is silent in the same way: cleaning the wrong line leaves a stale
    # copy shadowing memory the CPU is about to read directly, which reads as a
    # benchmark result rather than as a fault.
    "dc civac, x0":      "207e0bd5",
    # arch/arm64/a64_sysreg.kr's a64_ld16. x0 arrives holding the scratch
    # pointer and is read TWICE -- once by the ldr that fetches the source
    # address out of it, once by the stp that writes the data back -- so it has
    # to survive the whole body, which is the longest this bet is made anywhere.
    # Its failure is the quietest of the lot: it does not fault, it times a read
    # of whatever x0 happened to point at and reports it as a benchmark.
    #
    # ONLY THE stp IS LISTED, AND THAT IS NOT A GAP. `ldr x1, [x0]` was listed
    # here first and the checker went red: krc emits that exact word in
    # ordinary compiled code too, once behind a `mov x0, #0`, so the word
    # cannot identify the function it was meant to guard. The stp is unique to
    # a64_ld16, it is the LAST reader of x0, and the window this checker walks
    # back from it to the prologue CONTAINS the ldr -- so the ldr's bet is
    # verified by checking the stp, and listing it separately only added a
    # false failure. A target word has to be one the compiler does not also
    # write by accident.
    "stp x2, x3, [x0, #8]": "028c00a9",
    # arch/arm64/a64_sysreg.kr's a64_cp16, the receive path's 16-byte move. x0
    # is consumed by this first instruction and never read again, so this word
    # is both the target and the whole of the window.
    "ldp x5, x6, [x0]":  "051840a9",
    # THE REST OF THE x0 BET, added in the krc-repin fix round (review M-2):
    # every other function in the tree whose asm consumes a parameter straight
    # out of x0 with no in() constraint. The vector-base writers decide where
    # every exception lands, the EL2 MMU writers configure the regime begonia
    # actually runs in when it stays at EL2, the PMU writers start the cycle
    # counter the DVFS measurements are taken with, and dc cvau/ic ivau are the
    # code-publishing pair a module load or a kexec depends on.
    "msr vbar_el1, x0":  "00c018d5",
    "msr vbar_el2, x0":  "00c01cd5",
    "msr mair_el2, x0":  "00a21cd5",
    "msr tcr_el2, x0":   "40201cd5",
    "msr ttbr0_el2, x0": "00201cd5",
    "msr pmcr_el0, x0":  "009c1bd5",
    "msr pmcntenset_el0, x0": "209c1bd5",
    "dc cvau, x0":       "207b0bd5",
    "ic ivau, x0":       "20750bd5",
    # a64_psci_cpu_on_smc/_hvc are NOT here: since the fix round they pass all
    # four arguments through in(fid -> x0, mpidr -> x1, entry -> x2, ctx -> x3)
    # and make no parameter-register bet at all.
}
# A TARGET WORD THE COMPILER ALSO WRITES BY ACCIDENT needs a second witness that
# the occurrence is the raw asm and not compiled code. `str x1, [x0]` is the case:
# a64_sysreg.kr's eight st_* functions emit it after `mrs x1, <sysreg>`, and
# compiled code emits the same word for `store64(p, 0)` whenever the allocator
# picks x0/x1 -- perf-mem Task 2's core/arena.kr change moved arena_reclaim's
# `store64(b + 8, 0)` onto exactly those registers and this checker refused the
# begonia image over a loop body with no prologue in reach. krc never emits an
# `mrs` or `msr` of its own, so an occurrence counts as the raw word only if the
# instructions IMMEDIATELY BEFORE IT, read backwards, are system-register
# instructions only -- any other `mrs` (into x0 too: it is then walked over and
# FAILS the x0 check, review N3), or `msr daifset` -- ending at `mrs x1, ...`. In the tree that is `mrs x1; str` (the st_* functions),
# `mrs x1; msr daifset; str` (a64_st_daif_masked) and `mrs x1; mrs x2; str`
# (rng_hw_a64's RNDR + NZCV). An asm block is emitted verbatim, so the compiler
# cannot put anything between its statements, and no compiled instruction can
# stand in the run. (An `mrs x1` merely somewhere in the
# window, the first version of this rule, would have let a future raw site that
# stores a parameter rather than an mrs result pass as a NOTE: review M1.) The x0
# check runs over the WHOLE window, prologue to word (writes_x0, below). Each
# target with a signature ends with a SUMMARY line of how many occurrences were
# checked and how many skipped, which test-arm64.sh's self-test pins.
SIGNATURE = {"str x1, [x0]": ("mrs", "x1")}


def is_op(ins, op, dest=None):
    if not ins.split() or ins.split()[0] != op:
        return False
    if dest is None:
        return True
    return ins[len(op):].strip().split(",")[0].strip() == dest


def raw_shape(body, sig):
    k = len(body) - 1
    while k >= 0:
        ins = body[k]
        if is_op(ins, sig[0], sig[1]):
            return True
        # any other mrs, x0 INCLUDED: krc never emits mrs, so walking over one
        # cannot mistake compiled code for the raw word, and an `mrs x0` here
        # then reaches the x0 check below and FAILS rather than being skipped
        # as a NOTE (review N3; it used to stop the walk).
        if is_op(ins, "mrs"):
            k -= 1
            continue
        if is_op(ins, "msr") and ins.split()[1].lower().startswith("daifset"):
            k -= 1
            continue
        return False
    return False

# WHICH INSTRUCTIONS WRITE x0 (review N3). This was an allow-list of writer
# mnemonics, and it had no `mrs` in it: `mrs x0, cntvct_el0` ahead of the raw
# word passed as "none write x0" -- exactly the hazard this script exists for.
# Now the rule is inverted: ANY instruction whose destination is x0/w0 is a
# writer, unless it is one of the forms that only READ their first operand.
# Spelled out, with where each form keeps its destination:
#   - stores read their first operand -- except the exclusive stores (stxr,
#     stlxr, stxp, ...), whose FIRST operand is the status register they write;
#   - compares, tests, msr, cache/TLB maintenance, prefetches, barriers and
#     branches write no general register (cbz/tbz READ theirs);
#   - pairs write BOTH listed registers (ldp x1, x0, [..]);
#   - the atomics swp*/ld<op>* write their SECOND operand (the old value);
#   - a call (bl/blr) returns in x0, so any call in the window is a writer;
#   - writeback addressing on base x0 ([x0, #8]! or [x0], #8) changes x0.
NON_WRITERS = {"cmp", "cmn", "tst", "ccmp", "ccmn", "fcmp", "fcmpe", "msr",
               "dc", "ic", "tlbi", "at", "prfm", "prfum", "b", "br", "ret",
               "cbz", "cbnz", "tbz", "tbnz", "nop", "hint", "dsb", "dmb",
               "isb", "sev", "sevl", "wfe", "wfi", "yield", "hvc", "svc",
               "smc", "brk", "hlt", "eret", "clrex", "bti", "paciasp",
               "autiasp", "sb", "csdb"}
PAIRS = {"ldp", "ldnp", "ldpsw", "ldxp", "ldaxp"}


def writes_x0(ins):
    parts = ins.split(None, 1)
    if not parts:
        return False
    op = parts[0].lower()
    rest = parts[1] if len(parts) > 1 else ""
    ops = [o.strip() for o in rest.split(",")]

    def x0(t):
        return t in ("x0", "w0")
    if re.search(r"\[\s*x0\b[^\]]*\]\s*!", rest) or re.search(r"\[\s*x0\s*\]\s*,", rest):
        return True
    if op in ("bl", "blr") or op.startswith("blra"):
        return True
    if op.startswith("st"):
        return bool(re.match(r"^stl?x(r[bh]?|p)$", op)) and x0(ops[0])
    if op in NON_WRITERS or op.startswith("b."):
        return False
    if re.match(r"^(swp|ld(add|clr|eor|set|smax|smin|umax|umin))", op):
        return len(ops) > 1 and x0(ops[1])
    if op in PAIRS:
        return x0(ops[0]) or (len(ops) > 1 and x0(ops[1]))
    return x0(ops[0])


def disasm(blob):
    # NAMED, NOT A TRACEBACK. llvm-mc is an external tool and CI did not have
    # it, so subprocess raised FileNotFoundError, python exited non-zero, and
    # test-arm64.sh passed that straight out as `exit 1` with nothing said. The
    # gate read "FAIL: the arm64 gate (exit 1)" for eleven days while the arm64
    # code was fine and the runner was simply missing a package.
    #
    # A HARD ERROR RATHER THAN A SKIP, deliberately, and against the pattern
    # test-arm64.sh uses for qemu. That skip is for a RUNTIME witness a machine
    # may genuinely be unable to run. This is the static half, and its own
    # comment says it "runs on EVERY machine, qemu or not" precisely so a
    # qemu-less runner still covers the x0/x1 ABI bet. Skipping it there would
    # give that runner zero coverage of the thing it was written to guarantee.
    try:
        r = subprocess.run(["llvm-mc", "-arch=aarch64", "-disassemble"],
                           input=" ".join("0x%02x" % b for b in blob),
                           capture_output=True, text=True)
    except FileNotFoundError:
        sys.exit("check_mmu_abi: llvm-mc not found -- install it (apt: llvm) and "
                 "re-run. This check disassembles the emitted bytes and cannot "
                 "be skipped: it is the only coverage of the x0/x1 prologue bet "
                 "on a machine without qemu-system-aarch64.")
    return [l.strip() for l in r.stdout.splitlines()
            if l.strip() and not l.startswith(".text")]


def main():
    data = open(sys.argv[1], "rb").read()
    fails = []
    for name, hexword in TARGETS.items():
        word = bytes.fromhex(hexword)
        # ALL occurrences, not just the first. `str x1, [x0]` is the identical
        # instruction in three different a64_sysreg.kr functions -- checking
        # only the first would leave the other two's prologue unverified.
        #
        # 4-BYTE ALIGNED ONLY. aarch64 instructions are fixed 4 bytes wide and
        # always instruction-aligned, so a match starting at an offset that is
        # not a multiple of 4 cannot be a real instruction -- it is four bytes
        # straddling two real ones that happen to match this word's bit
        # pattern by coincidence. Disassembling from such an offset would walk
        # a bogus window and could report a spurious FAIL, refusing a phone
        # build over a match that was never an instruction to begin with.
        offsets = []
        at = data.find(word)
        while at >= 0:
            if at % 4 == 0:
                offsets.append(at)
            at = data.find(word, at + 1)
        if not offsets:
            print("  SKIP: %s not present in this image" % name)
            continue
        checked = skipped = 0
        for n, at in enumerate(offsets):
            tag = name if len(offsets) == 1 else "%s  [occurrence %d/%d]" % (
                name, n + 1, len(offsets))
            # Walk back to the function prologue. `sub sp, sp, #N` opens every
            # krc arm64 frame, so it bounds the window that must not touch x0.
            window = disasm(data[max(0, at - 160):at])
            start = 0
            for i, ins in enumerate(window):
                if ins.startswith("sub") and "sp, sp," in ins:
                    start = i
            body = window[start:]
            sig = SIGNATURE.get(name)
            if sig is not None and not raw_shape(body, sig):
                print("  NOTE: %s -- compiled code, not the raw word (no %s %s right before it)"
                      % (tag, sig[0], sig[1]))
                skipped += 1
                continue
            checked += 1
            bad = [ins for ins in body if writes_x0(ins)]
            if bad:
                fails.append((tag, bad))
                print("  FAIL: %s -- x0 is written before the raw word:" % tag)
                for b in bad:
                    print("          %s" % b)
            else:
                print("  PASS: %s  (%d instructions from prologue, none write x0)"
                      % (tag, len(body)))
        if name in SIGNATURE:
            print("  SUMMARY: %s checked %d skipped %d" % (name, checked, skipped))
    if fails:
        print("=== mmu abi: FAIL -- krc's prologue now clobbers x0; "
              "arch/arm64/mmu_arm64.kr and/or arch/arm64/a64_sysreg.kr must "
              "pass the value explicitly ===")
        return 1
    print("=== mmu abi: PASS ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
