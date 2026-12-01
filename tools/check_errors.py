#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Check docs/ERRORS.md against the tree, because nothing did.

The registry's one job is that no two conditions share a number, and it had no gate at all.
The consequence was already sitting in the file: "Next free code" said 211 while 211 through
226 were in use, so anyone following the pointer would have collided with a live code -- the
exact failure the registry exists to prevent, in the field that exists to prevent it.

Three checks, cheapest first:

  1. NO DUPLICATE NUMBERS in the table.
  2. THE POINTER IS ACTUALLY FREE, and is exactly one past the highest code. The gaps below
     it are not free space: codes are allocated per layer, in blocks.
  3. EVERY `static uint64 E_* = N` IN THE TREE HAS ITS ROW, with the same number and the
     same name -- and every `E_NAME=N` line of a bash tool in tools/*.sh. This is the one that catches real drift -- a code raised by the kernel and
     documented nowhere, or documented under a different number than it is raised with.
  4. AND THE REVERSE: every row marked `live` HAS a constant. Check 3 only looked one way,
     so a documented live code that nothing declares was invisible -- and there was exactly
     one: E_HEAP_EXHAUSTED = 174, whose number appeared in the tree only inside the sentence
     `"PANIC: heap exhausted (E174)"`. Renumbering the row would have left that message
     quietly wrong, which is the precise failure this file exists to prevent. Rows marked
     `future`, `reserved` or `retired` are exempt by construction: they are documented
     BECAUSE nothing raises them.

Paths resolve relative to THIS FILE, not the caller: CI runs the gate from the repository
root and a bare relative open is how a check ends up measuring its own working directory.
"""
import collections
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STATUS_WORDS = re.compile(r"^(?:live(?: \(.+\))?|future|reserved|retired|silent)$")
SH_LOOSE = r"^\s*(?:(?:readonly|export|local|declare|typeset)(?:\s+-\w+)*\s+)?E_[A-Z_0-9]+="


def main():
    doc = open(os.path.join(ROOT, "docs/ERRORS.md")).read()
    rows = re.findall(r"^\| (\d+) \| `?(E_[A-Z_0-9]+)`?", doc, re.M)
    table = {int(n): name for n, name in rows}
    nums = [int(n) for n, _ in rows]

    bad = []

    dup = [n for n, c in collections.Counter(nums).items() if c > 1]
    if dup:
        bad.append("duplicate codes in the table: %s" % sorted(dup))

    m = re.search(r"^## Next free code: \*\*(\d+)\*\*", doc, re.M)
    if not m:
        bad.append("no 'Next free code' pointer")
    else:
        nxt = int(m.group(1))
        if nxt in table:
            bad.append("next-free pointer %d is already taken by %s" % (nxt, table[nxt]))
        elif nums and nxt != max(nums) + 1:
            bad.append("next-free pointer is %d; the highest code is %d, so it should be %d"
                       % (nxt, max(nums), max(nums) + 1))

    # Retired codes keep their row and are deliberately not raised by anything.
    #
    # BOTH SPELLINGS. The table marks a retirement two ways -- an old `*(retired)*` in the
    # name column and a `retired` in the status column -- and this only ever read the first,
    # so two of the three retired codes were invisible to it. A checker that quietly covers
    # less than it claims is the failure this file exists to prevent.
    retired = set(re.findall(r"^\| (\d+) \| \*\(retired\)\*", doc, re.M))
    retired |= set(re.findall(r"^\| (\d+) \|.*\|\s*retired\s*\|\s*$", doc, re.M))

    # The status column, for check 4. Anything starting `live` must be declared; `live
    # (warning)` and `live (\`FS_ERR\`; ...)` are still live.
    status = {}
    for m in re.finditer(r"^\| (\d+) \| `?(E_[A-Z_0-9]+)`?.*\|([^|]*)\|\s*$", doc, re.M):
        status[int(m.group(1))] = m.group(3).strip()
    # EVERY ROW HAS A READABLE STATUS. A row whose trailing `|` is missing renders the same
    # on GitHub, but the regex above cannot read it, so check 4 and the `live (host)` guard
    # below would both skip it in silence -- a `live` row with no constant, or a kernel code
    # relabelled host, would then pass. test.sh's errdoc_codes treats such a row as a
    # kernel row; this makes it a failure outright.
    for num, name in sorted(table.items()):
        if num not in status:
            bad.append("row %d %s: status column unreadable (no trailing `|`?)" % (num, name))
        # AND READABLE MEANS ONE OF THE WORDS THE TABLE USES. An EMPTY cell (`| live ||`)
        # parses as "", which check 4 and the host guard both skip, so a live row with no
        # constant passed. Anything outside the vocabulary is the same slip spelled
        # differently (`liv`, `Live`), and fails the same way.
        elif not STATUS_WORDS.match(status[num]):
            bad.append("row %d %s: status '%s' is not one of live, live (...), future, "
                       "reserved, retired, silent" % (num, name, status[num]))
    declared = {}
    # EVERY declaring path per name, for the `live (host)` guard: `declared` keeps one (the
    # last), and a shadow declaration in tools/ must not stand in for a kernel one. A name
    # declared in several files is normal (E_KSTAGE_TOO_BIG is in both kstage entries).
    declared_at = collections.defaultdict(list)
    for path in glob.glob(os.path.join(ROOT, "**/*.kr"), recursive=True):
        if "/ci/" in path or "/build" in path:
            continue
        text = open(path).read()
        # WHITESPACE-TOLERANT, and counted both ways. The first version demanded exactly one
        # space before the `=`, so eight aligned declarations in crypto/chain.kr were skipped in
        # silence and the check reported PASS over the part it had read. A checker that
        # quietly covers less than it claims is the failure this file exists to prevent, so
        # it now compares a strict parse against a loose one and fails on any difference.
        strict = re.findall(r"^static uint64 (E_[A-Z_0-9]+)\s*=\s*(\d+)", text, re.M)
        loose = re.findall(r"^static uint64 +E_[A-Z_0-9]+", text, re.M)
        if len(strict) != len(loose):
            bad.append("%s: %d of %d E_ declarations parsed"
                       % (os.path.relpath(path, ROOT), len(strict), len(loose)))
        for name, num in strict:
            declared[name] = (int(num), os.path.relpath(path, ROOT))
            declared_at[name].append((int(num), os.path.relpath(path, ROOT)))
    # THE BASH TOOLS DECLARE THEIRS TOO (SP1: tools/font-sheets.sh, tools/build-app.sh), as
    # `E_NAME=N` at line start, the whole line. Same strict-against-loose guard as above: a
    # declaration this cannot parse (`E_X=12 # note`, `E_X="12"`, `E_X=$((..))`, `E_X=012`,
    # `readonly E_X=12`, `local -r E_X=12`, `typeset E_X=12`, an indented one) is a
    # failure, never a code read as absent. Only tools/*.sh: that is where a tool lives,
    # and the mutation campaigns (tools/mutate_*.sh) hold no E_ assignments to misread.
    for path in sorted(glob.glob(os.path.join(ROOT, "tools/*.sh"))):
        text = open(path).read()
        # STRICT: bare, at line start, no leading zero. LOOSE: anything that looks like an
        # assignment to an E_ name, prefixed (readonly/export/local/declare/typeset, each
        # with any flags) or indented
        # included, so a declaration written any other way is named, not missed.
        strict = re.findall(r"^(E_[A-Z_0-9]+)=([1-9][0-9]*)\s*$", text, re.M)
        loose = re.findall(SH_LOOSE, text, re.M)
        if len(strict) != len(loose):
            bad.append("%s: %d of %d E_ declarations parsed"
                       % (os.path.relpath(path, ROOT), len(strict), len(loose)))
        for name, num in strict:
            declared[name] = (int(num), os.path.relpath(path, ROOT))
            declared_at[name].append((int(num), os.path.relpath(path, ROOT)))

    by_name = {v: k for k, v in table.items()}
    for name, (num, path) in sorted(declared.items()):
        if str(num) in retired:
            bad.append("%s = %d in %s, but %d is retired" % (name, num, path, num))
        elif num not in table:
            bad.append("%s = %d in %s has no row" % (name, num, path))
        elif table[num] != name:
            bad.append("%d is %s in the table but %s in %s" % (num, table[num], name, path))
        elif by_name.get(name) != num:
            bad.append("%s is %d in %s and %d in the table" % (name, num, path, by_name[name]))

    # A `live (host)` ROW IS A DESKTOP TOOL'S CODE, so it must be declared under tools/. The
    # status alone is what exempts a row from both ladder rows (test.sh errdoc_codes), so
    # without this a kernel code relabelled `live (host)` and stripped of its ar_strerror
    # rung is green everywhere: check 3 still finds its constant, check 4 still finds it
    # declared, and both ladders stop asking about it. The reverse is allowed: a tools/
    # file may declare a plain `live` kernel code (arshcli's 393-396), and the ladders then
    # demand its rung.
    # ALL of its declarations: one under tools/ does not excuse another in core/.
    for num, name in sorted(table.items()):
        if status.get(num, "") != "live (host)":
            continue
        for dnum, dpath in sorted(declared_at.get(name, [])):
            if dnum == num and not dpath.startswith("tools/"):
                bad.append("%d %s is `live (host)` but is declared in %s, not under tools/"
                           % (num, name, dpath))

    declared_nums = {num for num, _ in declared.values()}
    for num, name in sorted(table.items()):
        if not status.get(num, "").startswith("live"):
            continue
        if num not in declared_nums:
            bad.append("%d %s is marked live and no `static uint64 %s = %d` (or `%s=%d` in "
                       "tools/*.sh) declares it"
                       % (num, name, name, num, name, num))

    if bad:
        print("=== ERRORS.md: FAIL ===")
        for b in bad:
            print("  " + b)
        return 1
    nlive = sum(1 for n in table if status.get(n, "").startswith("live"))
    print("  PASS: %d rows (%d live, all declared), %d constants, pointer free and one past "
          "the highest" % (len(table), nlive, len(declared)))
    print("=== ERRORS.md: PASS ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
