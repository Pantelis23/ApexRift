#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Every mutation anchor must match its target file exactly once.

WHY. The scripts apply a mutant with `text.replace(old, new, 1)`, which takes the FIRST
match. An anchor that matches twice therefore mutates whichever copy comes first in the
file -- and adding a function EARLIER in that file silently moves the mutant somewhere it
was never about. That is not hypothetical: adding bn_add to crypto/bignum.kr for P-256 moved
two long-standing mutants off bn_dbl_mod, and they came back reported as survivors. They
were not survivors; they were pointing at the wrong code.

The campaigns now refuse an ambiguous anchor at runtime, but a campaign takes half an hour
and this takes a second, so drift is caught between runs instead of during one.

REPORTS WHAT IT COULD NOT PARSE. A checker that quietly skips what it does not understand
is worse than no checker -- it reports success over the part it read. Unparsed invocations
are counted and printed, and they fail the run.

Paths resolve relative to THIS FILE: CI runs the gate from the repository root.

DO NOT RUN THIS WHILE A CAMPAIGN IS RUNNING. The campaigns mutate their target files in
place and restore them at the end, so a check that lands mid-run reads a mutated file and
reports an anchor that "matches 0 times". That is the checker being right about the file in
front of it and wrong about the tree. There is no reliable way to tell a campaign's edit
from an honest one, so this is a note rather than a guard.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Two invocation shapes exist in this tree:
#   mutate "name" target.kr 'old' 'new'      (rsa, p256 -- more than one target file)
#   mutate "name" 'old' 'new'                (the rest -- one target, held in F=)
# Single quotes cannot nest in bash, so ' delimits the anchors unambiguously.
CALL4 = re.compile(
    r"^[ \t]*mutate\s+\"([^\"]*)\"\s*\\?\s*\n?\s*([\w./]+\.kr)\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
CALL3 = re.compile(
    r"^[ \t]*mutate\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
# mutate "$F" "name" 'old' 'new'  -- x25519 passes the target as the first argument, by
# variable, because it mutates two files.
CALLV = re.compile(
    r"^[ \t]*mutate\s+\"\$(\w+)\"\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
# An anchor containing an apostrophe cannot be single-quoted in bash, so a few are written
# with double quotes instead. Both forms are real; parsing only one of them would put the
# checker back in the position it exists to prevent -- reporting success over the part it
# happened to read.
CALL3DQ = re.compile(
    r"^[ \t]*mutate\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"\"((?:[^\"]|\n)*?)\"\s*\\?\s*\n?\s*\"((?:[^\"]|\n)*?)\"",
    re.M)
# mutate <how> "$VAR" "name" 'old' 'new'  -- mutate_health.sh, whose first argument says
# WHICH check must kill the mutant (hltest|order|handset|desktop) and whose second names the
# target by variable. Neither shape above matches it, and the declared-invocation count
# below did not count it either, so all 151 of that campaign's anchors went unread: three
# had drifted into no-ops (found by a full campaign run on 2026-11-24, not by this checker).
CALLK = re.compile(
    r"^[ \t]*mutate\s+(\w+)\s+\"\$(\w+)\"\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
# Its targets are not all .kr (SW is tools/begonia-swap.sh), so a kinded call resolves its
# variable against any $DIR/ assignment -- only names a kinded call actually uses are looked
# up, so a scratch directory variable can never become a target.
KVAR = re.compile(r'^(\w+)="\$DIR/([^"]+)"', re.M)
# The single-target scripts name it in a variable at the top; which variable varies.
FVAR = re.compile(r'^(?:F|SRC)="\$DIR/(.*?)"', re.M)
# Any `NAME="$DIR/path.kr"` assignment, so a target passed by variable can be resolved.
ANYVAR = re.compile(r'^(\w+)="\$DIR/([^"]*\.kr)"', re.M)
# tools/mutate_ui.sh mutates more than .kr: test.sh, .strokes sources, docs, bash tools. Its
# targets are named F_<something>, so a second pattern takes any extension for an F_ name
# only. Widening ANYVAR itself would also catch scratch paths such as UW="$DIR/.uihost" and
# resolve an anchor against a directory.
FANYVAR = re.compile(r'^(F_\w+)="\$DIR/([^"]+)"', re.M)


def resolve(target):
    for cand in [os.path.join(ROOT, d, target) for d in
                 ("std", "crypto", "core", "net", "arch/arm64", "krcimg",
                  "boards/begonia", "tests", "tests/fixtures", "tools", "")]:
        if os.path.exists(cand):
            return cand
    return None


def main():
    total = 0
    bad = []
    unparsed = []
    scripts = sorted(glob.glob(os.path.join(ROOT, "tools/mutate_*.sh")))
    for script in scripts:
        text = open(script).read()
        name = os.path.basename(script)
        # The `mutate () {` definition is not an invocation.
        # SHAPE-INDEPENDENT: every line that starts (after blanks) with the word
        # `mutate` and is not the function's own definition. A count tied to one
        # shape is what let mutate_health.sh's 151 calls and mutate_ui.sh:3381's
        # indented call go unread; any shape the patterns miss is now UNPARSED.
        declared = len(re.findall(r"^[ \t]*mutate[ \t]+(?!\(\))", text, re.M))
        fm = FVAR.search(text)
        default = os.path.join(ROOT, fm.group(1)) if fm else None
        vars_ = {k: os.path.join(ROOT, v) for k, v in ANYVAR.findall(text)}
        vars_.update({k: os.path.join(ROOT, v) for k, v in FANYVAR.findall(text)})

        seen = set()
        calls = []
        kvars = dict(KVAR.findall(text))
        for m in CALLK.finditer(text):
            seen.add(m.start())
            v = kvars.get(m.group(2))
            calls.append((m.group(3), os.path.join(ROOT, v) if v else None, m.group(4)))
        for m in CALLV.finditer(text):
            seen.add(m.start())
            calls.append((m.group(2), vars_.get(m.group(1)), m.group(3)))
        for m in CALL4.finditer(text):
            if m.start() in seen:
                continue
            seen.add(m.start())
            calls.append((m.group(1), resolve(m.group(2)), m.group(3)))
        for m in CALL3.finditer(text):
            if m.start() in seen:
                continue
            seen.add(m.start())
            calls.append((m.group(1), default, m.group(2)))
        for m in CALL3DQ.finditer(text):
            if m.start() in seen:
                continue
            calls.append((m.group(1), default, m.group(2)))

        if len(calls) != declared:
            unparsed.append("%s: %d of %d invocations parsed" % (name, len(calls), declared))
        for mname, path, old in calls:
            total += 1
            if path is None or not os.path.exists(path):
                bad.append("%s: \"%s\" -> no target file" % (name, mname[:40]))
                continue
            n = open(path).read().count(old)
            if n != 1:
                bad.append("%s: \"%s\" matches %s %d times"
                           % (name, mname[:50], os.path.basename(path), n))

    for u in unparsed:
        print("  UNPARSED " + u)
    for b in bad:
        print("  " + b)
    if bad or unparsed:
        print("=== mutation anchors: FAIL ===")
        return 1
    print("  PASS: %d anchors across %d campaigns, each matching its target exactly once"
          % (total, len(scripts)))
    print("=== mutation anchors: PASS ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
