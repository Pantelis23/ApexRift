#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# tools/strerr_check.py -- the judge of test.sh's S-STRERR row (SP1 Plan B, B3 fix round 2).
#
# usage: strerr_check.py <core/arfs.kr> <decoded.txt> <reference.txt> <REC_CODE_MAX>
#
# <decoded.txt> is `code:text` per line, what the host build of ar_strerror answered for every code
# 0..REC_CODE_MAX+5. Two checks:
#   (a) each answer is what ar_strerror_tab's `<code>:<text>\0` records say (text after the first `:`),
#       or "unknown error" for a code with no record; the records are read from the source, one per line,
#       and must each be well formed and unique;
#   (b) every code in <reference.txt> (the old `if code == N` rungs' own output, frozen when the ladder
#       became data) decodes to the same text.
# Prints `ok <codes checked> <records> <reference codes>` or `BAD <first problems>`.
import sys

src, got_f, ref_f, rcm = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
L = open(src).read().split("\n")
bad = []
recs = {}
try:
    i = L.index("fn ar_strerror_tab() -> uint64 {")
except ValueError:
    print("BAD core/arfs.kr has no fn ar_strerror_tab")
    sys.exit(0)
if L[i + 1] != '    return "':
    bad.append("ar_strerror_tab does not open its literal on the next line")
for ln in L[i + 2:]:
    if ln == '"':
        break
    if not ln.endswith("\\0") or ":" not in ln:
        bad.append("not a record: %r" % ln[:60])
        continue
    c, t = ln[:-2].split(":", 1)
    if not c.isdigit():
        bad.append("not a code: %r" % ln[:60])
        continue
    if int(c) in recs:
        bad.append("duplicate record %s" % c)
    recs[int(c)] = t
got = {}
for ln in open(got_f).read().split("\n"):
    if ":" in ln:
        c, t = ln.split(":", 1)
        if c.isdigit():
            got[int(c)] = t
n_ok = 0
for c in range(0, rcm + 6):
    want = recs.get(c, "unknown error")
    if got.get(c) != want:
        bad.append("code %d decodes [%s], the table says [%s]" % (c, got.get(c), want))
    else:
        n_ok += 1
ref = {}
for ln in open(ref_f).read().split("\n"):
    if ln.startswith("#") or ":" not in ln:
        continue
    c, t = ln.split(":", 1)
    ref[int(c)] = t
for c, t in sorted(ref.items()):
    if got.get(c) != t:
        bad.append("code %d decodes [%s], the old rung said [%s]" % (c, got.get(c), t))
if len(ref) != 337:
    bad.append("the reference holds %d codes, not 337" % len(ref))
if len(recs) < len(ref):
    bad.append("only %d records" % len(recs))
print(("ok %d %d %d" % (n_ok, len(recs), len(ref))) if not bad else "BAD " + "; ".join(bad[:4]))
