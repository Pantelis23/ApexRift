#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Compare a begonia crypto-suite capture against an x86_64 one, line for line.

WHY A CROSS-ARCHITECTURE DIFF IS THE RIGHT JUDGE HERE. The crypto files are
pure arithmetic over byte arrays and are compiled for two very different
instruction sets by the same compiler. Every published test vector they check
is already checked by the x86_64 gate against RFC text and OpenSSL, so what
running them on the handset can add is not "are the algorithms right" -- it is
"does this compiler, on this architecture, produce the same arithmetic". A
mismatch on any line is a krc arm64 codegen bug or a portability bug, and
nothing else.

WHAT THIS DELIBERATELY DOES NOT CLAIM. A mutation of a crypto source file would
change BOTH captures identically and pass here. That is not a hole in this
check, it is the division of labour: the x86_64 gate anchors correctness against
external references, and this anchors the two architectures to each other.

Comparison is on RESULT LINES ONLY -- everything tagged with a suite prefix,
plus the DONE markers. Boot logs, prompts and timings legitimately differ
between the two and are not part of the claim. THE EXTRACTION IS CHECKED: an
empty or short side is reported as a failure rather than compared, because two
empty lists are equal and that is exactly how a check like this goes vacuous.
"""
import io
import re
import sys

TAG = re.compile(r'^(sha512|f25|x25519|ed25519|hkdf|der|rsa|p256|chain|tlsrec|tlshs|tlscl)\b')
# One per suite the `crypto` command runs. A capture missing any of them was
# truncated -- the failure mode that hid 2773 dropped bytes the first time.
SUITES = ["SHA512TEST", "F25TEST", "X25519TEST", "ED25519TEST", "HKDFTEST",
          "DERTEST", "RSATEST", "P256TEST", "CHAINTEST", "TLSRECTEST",
          "TLSHSTEST", "TLSCLIENTTEST"]
MIN_LINES = 400


def payload(path):
    out = []
    for line in io.open(path, encoding="utf-8", errors="replace"):
        s = line.rstrip()
        if TAG.match(s) or s.endswith("TEST DONE"):
            out.append(s)
    return out


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: crypto_parity.py <x86_64-capture> <arm64-capture>")
    xs, ar = payload(sys.argv[1]), payload(sys.argv[2])
    bad = 0
    for name, rows, path in (("x86_64", xs, sys.argv[1]), ("arm64", ar, sys.argv[2])):
        if len(rows) < MIN_LINES:
            print("  FAIL: %s capture has %d result lines, expected >= %d (%s)"
                  % (name, len(rows), MIN_LINES, path))
            bad = 1
        missing = [s for s in SUITES if (s + " DONE") not in rows]
        if missing:
            print("  FAIL: %s capture never finished: %s" % (name, ", ".join(missing)))
            bad = 1
    if bad:
        return 1
    if xs == ar:
        print("  PASS: %d crypto result lines identical on x86_64 and arm64" % len(xs))
        return 0
    import difflib
    print("  FAIL: the two architectures disagree")
    shown = 0
    for d in difflib.unified_diff(xs, ar, "x86_64", "arm64", lineterm="", n=1):
        print("    " + d)
        shown += 1
        if shown > 40:
            print("    ... (truncated)")
            break
    return 1


sys.exit(main())
