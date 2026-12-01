#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Compare ApexRift's polytest output against tools/poly_ref.py.
#
# Takes both as FILES rather than one on stdin: a heredoc script and a piped
# input cannot coexist, and the version that tried read nothing while reporting
# every vector as missing -- a failure that looks exactly like a broken cipher.
import re, sys

ref = dict(l.split() for l in open(sys.argv[1]) if l.strip())
text = open(sys.argv[2]).read()

macs, cts, tags = {}, {}, {}
for line in text.splitlines():
    m = re.match(r'\s*poly (m\d+): ([0-9a-f]+)\s*$', line)
    if m: macs[m.group(1)] = m.group(2)
    m = re.match(r'\s*aead a(\d+): ([0-9a-f]+)\s*$', line)
    if m: cts[m.group(1)] = m.group(2)
    m = re.match(r'\s*aead t(\d+): ([0-9a-f]+)\s*$', line)
    if m: tags[m.group(1)] = m.group(2)

got = dict(macs)
# The AEAD output is ciphertext||tag, and a vector with an empty plaintext has no
# ciphertext line at all -- so a missing ct is legitimately the empty string.
for n, tag in tags.items():
    got['a' + n] = cts.get(n, '') + tag

bad = [k for k in sorted(ref) if got.get(k) != ref[k]]
if not bad:
    print("OK")
else:
    print("BAD:" + ",".join(f"{k}" for k in bad))
    for k in bad:
        print(f"  {k}\n    want {ref[k]}\n    got  {got.get(k, '(absent)')}", file=sys.stderr)
    sys.exit(1)
