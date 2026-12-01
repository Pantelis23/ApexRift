#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""check_spdx.py -- every source file says what licence it is under.

    check_spdx.py <tree> [--kernrift-std <dir>]

A file passes if it carries an `SPDX-License-Identifier: <id>` line in its first
lines, or if it is listed in <tree>/.reuse/dep5 -- the manifest of files whose
bytes are pinned (vendored copies, generated output, fixtures, documents), which
cannot carry a line of their own. Not both: one file, one place that names its
licence, so the two can never disagree.

It refuses (one `FAIL: <kind> <path> ...` line each, exit 1):
  NO-SPDX    a source file with neither an SPDX line nor a manifest entry
  BAD-ID     an identifier outside ALLOWED, in a file or in the manifest
  NO-TEXT    an allowed identifier in use whose LICENSES/<id>.txt is missing
  STALE      a manifest entry that names no file (a removed or renamed file)
  BOTH       a file with an SPDX line that the manifest also lists
  KR-NOT-APACHE  (with --kernrift-std) a std/ file the pinned KernRift also
             ships, licensed as anything but Apache-2.0
and on success prints `ok <n> files: <count> <id>, ...` with the manifest's share.

WHY THE FILE LIST IS A WALK AND NOT `git ls-files`. The gate runs in `git
archive` scratches with no .git, so the list is every file under the tree with a
source extension, minus the directories and names the build writes into the
tree (.gitignore's build-*/, ci/.krc/ and generated scratch sources). A source
file the build creates and never commits would need adding to GENERATED below;
the alternative -- trusting a VCS that is not there -- would check nothing.
"""
import fnmatch
import os
import re
import sys

ALLOWED = ("GPL-3.0-only", "Apache-2.0", "LicenseRef-ISRG-root-certificates")

# What counts as a source file: by extension, plus a few names with none.
EXTS = (".kr", ".sh", ".py", ".s", ".yml", ".yaml", ".rules", ".strokes",
        ".md", ".pem", ".txt")
NAMES = ("ci/KERNRIFT_PIN", ".gitignore")
# The licence files themselves, and the manifest.
LICENCE_FILES = ("LICENSE", "LICENSE-EXCEPTION", "NOTICE", ".reuse/dep5")
# Written into the tree by a build or a gate run, never committed (.gitignore).
GENERATED = ("_krcimg_*.kr", "uefi_krc_arx.kr", ".apex_only_run.*.sh", "*_out.txt",
             "serial.txt", "st_serial.txt", "gfx_serial.txt", "t.txt", "uefi_*.txt",
             "fat_uefi.txt", "fdt_witness_run.txt", "arm64_gate_run.txt",
             "arsh_loopback_run.txt", "arsh_windows_run.txt")
# Pruned directories: VCS, the toolchain cache, build output, editor state.
PRUNE_TOP = ("ci/.krc", "docs/superpowers")
HEAD_LINES = 40
SPDX = re.compile(r"^\s*(?://|#|<!--)\s*SPDX-License-Identifier:\s*(\S+)")


def walk(root):
    out = []
    for d, dirs, files in os.walk(root):
        rel = os.path.relpath(d, root)
        rel = "" if rel == "." else rel + "/"
        keep = []
        for x in sorted(dirs):
            p = rel + x
            if x == "__pycache__" or p in PRUNE_TOP:
                continue
            if rel == "" and (x.startswith("build") or (x.startswith(".") and x not in (".github", ".reuse"))):
                continue
            keep.append(x)
        dirs[:] = keep
        for f in files:
            p = rel + f
            if p in LICENCE_FILES or p.startswith("LICENSES/"):
                continue
            if rel == "" and any(fnmatch.fnmatchcase(f, g) for g in GENERATED):
                continue
            if p in NAMES or f.endswith(EXTS):
                out.append(p)
    return sorted(out)


def read_dep5(path):
    """[(globs, licence, first line number)] for every paragraph with Files:."""
    paras, cur, field = [], None, None
    for n, line in enumerate(open(path, encoding="utf-8"), 1):
        line = line.rstrip("\n")
        if not line.strip():
            if cur and cur["files"]:
                paras.append(cur)
            cur, field = None, None
            continue
        if cur is None:
            cur = {"files": [], "licence": None, "line": n}
        if line[0] in " \t":
            if field == "Files":
                cur["files"] += line.split()
            continue
        field, _, val = line.partition(":")
        if field == "Files":
            cur["files"] += val.split()
        elif field == "License":
            cur["licence"] = val.strip()
    if cur and cur["files"]:
        paras.append(cur)
    return paras


def main(argv):
    krstd = None
    if len(argv) == 4 and argv[2] == "--kernrift-std":
        krstd = argv[3]
    elif len(argv) != 2:
        print("usage: check_spdx.py <tree> [--kernrift-std <dir>]", file=sys.stderr)
        return 2
    root = argv[1]
    fails = []
    files = walk(root)
    dep5 = os.path.join(root, ".reuse/dep5")
    if not os.path.isfile(dep5):
        print("FAIL: NO-MANIFEST .reuse/dep5 is missing")
        return 1
    manifest = {}
    for p in read_dep5(dep5):
        lic = p["licence"]
        if lic not in ALLOWED:
            fails.append("BAD-ID .reuse/dep5:%d %r" % (p["line"], lic))
        for g in p["files"]:
            hit = [f for f in files if fnmatch.fnmatchcase(f, g)]
            if not hit and not os.path.isfile(os.path.join(root, g)):
                fails.append("STALE .reuse/dep5:%d %s names no file" % (p["line"], g))
            for f in hit:
                manifest[f] = lic
    licence = {}
    for f in files:
        ident = None
        with open(os.path.join(root, f), encoding="utf-8", errors="replace") as fh:
            for _, line in zip(range(HEAD_LINES), fh):
                m = SPDX.match(line)
                if m:
                    ident = m.group(1)
                    break
        if ident is not None and f in manifest:
            fails.append("BOTH %s has an SPDX line and a manifest entry" % f)
        elif ident is not None:
            if ident not in ALLOWED:
                fails.append("BAD-ID %s %r" % (f, ident))
            licence[f] = ident
        elif f in manifest:
            licence[f] = manifest[f]
        else:
            fails.append("NO-SPDX %s" % f)
    for ident in sorted(set(licence.values()) & set(ALLOWED)):
        if not os.path.isfile(os.path.join(root, "LICENSES", ident + ".txt")):
            fails.append("NO-TEXT LICENSES/%s.txt" % ident)
    if krstd is not None:
        for f in files:
            if f.startswith("std/") and f.count("/") == 1 and os.path.isfile(os.path.join(krstd, f[4:])):
                if licence.get(f) != "Apache-2.0":
                    fails.append("KR-NOT-APACHE %s is %s" % (f, licence.get(f)))
    if fails:
        for x in fails:
            print("FAIL: " + x)
        return 1
    counts = {}
    for v in licence.values():
        counts[v] = counts.get(v, 0) + 1
    print("ok %d files: %s; %d of them through .reuse/dep5" % (
        len(licence), ", ".join("%d %s" % (counts[k], k) for k in sorted(counts)), len(manifest)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
