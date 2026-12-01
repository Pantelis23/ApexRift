#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Check docs/ERRORS.md against the error codes the source actually defines.

docs/ERRORS.md rule 1 is "every distinct failure has its own number" and rule 3 is
that a number is permanent and is never repointed at a different condition. Both
are properties of the PAIR (docs, source): reading either alone cannot tell you a
code was added without an entry, that a number was reused, that a name moved, or
that something started raising a code marked RETIRED.

ONLY CANONICAL DEFINITIONS COUNT -- `static uint64 E_NAME = <number>`, and in a
bash tool under tools/*.sh, the whole line `E_NAME=<number>`. A looser
grep for E_[A-Z_]+ matches RSA exponent variables in tests/rsatest.kr and comments
that name codes which were deleted; that is how a first attempt at this reported
six problems that did not exist.

THE SAME NAME DEFINED IN SEVERAL FILES IS NORMAL, not a fault. KernRift has no
cross-file statics without an import, so a shared code is redefined in each entry
that needs it. What this checks is that every definition of one name agrees on the
number, and that the number's registry row names that same code.

Prints the problems on line 1 (empty when there are none) and the number of
distinct codes on line 2, so the gate can tell "clean" from "could not read it".
"""
import re, sys, os, glob

root = sys.argv[1] if len(sys.argv) > 1 else "."
doc = open(os.path.join(root, "docs/ERRORS.md")).read()

# `| 224 | *(retired)* | ...` records a number whose code is gone; the value None
# distinguishes it from a live row so a resurrected code is caught.
docnum = {}
for n, nm in re.findall(r"^\| (\d+) \| (?:`(E_[A-Z0-9_]+)`|\*\(retired\)\*)", doc, re.M):
    docnum[int(n)] = nm or None

defs = {}
for f in glob.glob(os.path.join(root, "**/*.kr"), recursive=True):
    if "/.claude/" in f or "worktrees" in f:
        continue
    try:
        t = open(f).read()
    except OSError:
        continue
    for nm, v in re.findall(r"^static uint64 (E_[A-Z0-9_]+) = (\d+)", t, re.M):
        defs.setdefault(nm, set()).add(int(v))

bad = []
# THE BASH TOOLS' CODES, `E_NAME=N` at line start and the whole line (SP1:
# tools/font-sheets.sh, tools/build-app.sh), no leading zero. A loose match
# (indented, or after readonly/export/local/declare/typeset, with any flags) that the strict form does
# not parse is reported, so a declaration written another way is a problem on
# line 1 rather than a code this never saw.
for f in sorted(glob.glob(os.path.join(root, "tools/*.sh"))):
    try:
        t = open(f).read()
    except OSError:
        continue
    strict = re.findall(r"^(E_[A-Z0-9_]+)=([1-9][0-9]*)\s*$", t, re.M)
    loose = re.findall(r"^\s*(?:(?:readonly|export|local|declare|typeset)(?:\s+-\w+)*\s+)?E_[A-Z0-9_]+=", t, re.M)
    if len(strict) != len(loose):
        bad.append("%s(%d-of-%d-E_-declarations-parsed)"
                   % (os.path.relpath(f, root), len(strict), len(loose)))
    for nm, v in strict:
        defs.setdefault(nm, set()).add(int(v))

for nm, nums in sorted(defs.items()):
    if len(nums) > 1:
        bad.append("%s=%s(definitions-disagree)" % (nm, "/".join(str(x) for x in sorted(nums))))
        continue
    n = next(iter(nums))
    if n not in docnum:
        bad.append("%s=%d(absent-from-registry)" % (nm, n))
    elif docnum[n] is None:
        bad.append("%s=%d(registry-says-retired)" % (nm, n))
    elif docnum[n] != nm:
        bad.append("%d(source-says-%s-registry-says-%s)" % (n, nm, docnum[n]))

bynum = {}
for nm, nums in defs.items():
    for v in nums:
        bynum.setdefault(v, set()).add(nm)
for v, nms in sorted(bynum.items()):
    if len(nms) > 1:
        bad.append("%d(shared-by-%s)" % (v, "+".join(sorted(nms))))

print(" ".join(bad[:8]))
print(len(defs))
