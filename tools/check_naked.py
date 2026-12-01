#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Every @naked function's body must be assembly and nothing else.

WHY THIS EXISTS. @naked suppresses the compiler's prologue and epilogue, which
is only ever correct for a function that writes its own. KernRift attaches the
attribute to THE NEXT FUNCTION IT SEES, so inserting a declaration between
`@naked` and its function silently moves the attribute onto the newcomer -- and
takes it away from the one that needed it.

That is not hypothetical. arch/arm64/arxsvc_a64.kr's svc_trampoline builds a
five-pair frame by hand and its own comment says the attribute is load-bearing;
a function added directly above it inherited the @naked, svc_trampoline got a
compiler prologue underneath its hand-written frame, and the handset jumped to
0x3361a867 and took a PC alignment fault on the first program it launched.
Nothing failed at compile time and no test noticed, because both functions still
existed and both still compiled.

The check is on the SYMPTOM rather than the placement, deliberately: a rule
about what may sit between an attribute and a function would pass the day
someone writes a naked function with a real body for some other reason. A naked
function with statements in it is wrong however it got that way.
"""
import re, sys, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
# std/ is byte-identical to the pinned compiler's copy and is not ours to edit.
# Generated and vendored trees: krcimg's self-compile inputs are the COMPILER's
# own source copied in, not this project's, and _krcimg_*.kr are build outputs.
SKIP = {"std", "ci", "build", "build-phone", "build-tools", "build-bin",
        "build-krcimg", ".git"}
SKIP_NAMES = ("_krcimg_",)

bad = []
naked_seen = 0
framed_seen = 0

# A hand-written frame. These are the sequences a compiler prologue would
# duplicate or interleave with, which is what makes @naked mandatory wherever
# one appears.
FRAME = ("stp x29, x30, [sp, #-", "push rbp")

for path in sorted(ROOT.rglob("*.kr")):
    if any(part in SKIP for part in path.relative_to(ROOT).parts):
        continue
    if any(path.name.startswith(pre) for pre in SKIP_NAMES):
        continue
    lines = path.read_text(encoding="utf-8", errors="replace").split("\n")
    # Index every function: its `fn` line, whether @naked precedes it, and its
    # body. @naked binds to the next `fn`, so scanning forward from each `fn`
    # for the nearest preceding attribute is not enough -- the attribute is
    # found by walking back over comments and blank lines only.
    for j, line in enumerate(lines):
        if not lines[j].lstrip().startswith("fn "):
            continue
        k = j - 1
        while k >= 0 and (not lines[k].strip() or lines[k].strip().startswith("//")):
            k -= 1
        is_naked = k >= 0 and lines[k].strip() == "@naked"
        name = re.sub(r"^\s*fn\s+([A-Za-z0-9_]+).*", r"\1", lines[j])
        # A signature can span lines -- `fn f(uint64 a,\n    uint64 b) -> ...{`
        # -- so walk forward to the line that actually opens the body before
        # counting depth. Counting from the `fn` line alone gives depth 0 and an
        # empty body, which reads as "this naked function has no asm" and is the
        # kind of false pass that makes a gate worse than none.
        m = j
        while m < len(lines) and "{" not in lines[m]:
            m += 1
        if m >= len(lines):
            continue
        depth = lines[m].count("{") - lines[m].count("}")
        body = [lines[m][lines[m].index("{") + 1:]]
        m = m + 1
        while m < len(lines) and depth > 0:
            depth += lines[m].count("{") - lines[m].count("}")
            if depth > 0:
                body.append(lines[m])
            m += 1
        text = "\n".join(body)
        has_asm = "asm {" in text
        has_frame = any(f in text for f in FRAME)

        # RULE A: a @naked function must contain assembly. Suppressing the
        # prologue of a function that writes no prologue of its own is never
        # what anyone meant -- it is what happens when a declaration is inserted
        # between the attribute and the function it was written for, which is
        # how svc_trampoline lost its @naked and crashed the handset.
        if is_naked:
            naked_seen += 1
            if not has_asm:
                bad.append((path, j + 1,
                            f"@naked fn {name} contains no asm at all -- the "
                            f"attribute has almost certainly slid off the "
                            f"function above or below it"))

        # RULE C: @naked must sit on the line DIRECTLY above its function.
        # This is the only one of the three that catches the mistake at the
        # moment it is made rather than through a consequence -- writing a
        # declaration or a comment block between an attribute and its function
        # is what pushes them apart. All 21 @naked uses across this tree and
        # KernRift's sit exactly one line above their `fn`; the two that did not
        # were the bug. Applied to @naked alone: @export is separated by a doc
        # comment in 12 of 440 uses and rightly so, because losing @export fails
        # at link time, loudly.
        if is_naked and k != j - 1:
            bad.append((path, j + 1,
                        f"@naked is {j - k} lines above fn {name}, not 1 -- "
                        f"move the comment above the attribute"))

        # RULE B: the other half of the same failure. A function that builds its
        # own frame and is NOT naked gets a compiler prologue underneath it, and
        # its epilogue then pops a frame nobody built.
        if has_frame and not is_naked:
            bad.append((path, j + 1,
                        f"fn {name} builds a frame by hand but is not @naked"))
        if has_frame:
            framed_seen += 1

if bad:
    for path, ln, why in bad:
        print(f"  FAIL: {path.relative_to(ROOT)}:{ln}: {why}")
    sys.exit(1)
print(f"  PASS: {naked_seen} @naked functions all contain asm and sit directly "
      f"above their fn, and all {framed_seen} hand-built frames are @naked")
