#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""rfc8448_extract.py — pull labelled hex blocks out of RFC 8448 and emit them as a
Python module of vectors.

WHY THIS EXISTS RATHER THAN A HAND-TYPED TABLE. A vector transcribed by hand is a
vector that can be wrong, and a wrong vector costs more than no vector: this tree has
already lost an afternoon to a mistyped RFC 8032 signature. Every byte here comes out
of the published text by machine, and the octet count the RFC states beside each block
is checked against what was actually parsed -- so a truncated or over-greedy extraction
fails here rather than downstream.

The text itself is not in the tree -- tls_hs_vectors.py is, so nothing at gate time
needs it. To regenerate:

    curl -sO https://www.rfc-editor.org/rfc/rfc8448.txt
    tools/rfc8448_extract.py rfc8448.txt > tools/tls_hs_vectors.py

The md5 below is checked, so a different revision of the text fails loudly instead of
quietly extracting different bytes.

Usage:  rfc8448_extract.py <rfc8448.txt> > tls_hs_vectors.py
"""
import hashlib
import re
import sys

# Each block looks like:
#     ClientHello (196 octets):  01 00 00 c0 03 03 cb 34 ...
#        <continuation lines of hex>
HEAD = re.compile(r"^\s{3,}([A-Za-z][A-Za-z0-9 _/{}-]*?) \((\d+) octets\):\s*(.*)$")
HEXLINE = re.compile(r"^\s+((?:[0-9a-f]{2}[ \n]*)+)$")

# The exact digest of the text these line numbers refer to. Pinning it is the whole
# point: line numbers are only meaningful for one version of one file, and a silently
# different download would otherwise extract silently different bytes.
RFC8448_MD5 = "42b2ad0ebb7b27b186343db66fa597f3"

# The blocks this tree needs, as (line number of the header, rfc label, stated octet
# count, name to emit).
#
# ADDRESSED BY LINE, AND ALL THREE ARE CHECKED. Neither of the obvious keys is unique:
# RFC 8448 contains five handshakes that reuse every label (so "the third ServerHello"
# depends on which blocks happened to parse -- the first attempt at this quietly pulled
# the wrong handshake's messages and looked perfectly healthy), and lengths collide too
# (there are two distinct 90-octet ServerHellos, at lines 241 and 2440). The line pins
# it; the label and the count then have to agree, so an edit that shifts the file is a
# failure here rather than a wrong vector downstream.
WANTED = [
    ( 177, "ClientHello",        196, "CH_SIMPLE"),      # s3, simple 1-RTT
    ( 241, "ServerHello",         90, "SH_SIMPLE"),      # s3
    ( 376, "EncryptedExtensions", 40, "EE_SIMPLE"),
    ( 382, "Certificate",        445, "CERT_SIMPLE"),
    ( 415, "CertificateVerify",  136, "CV_SIMPLE"),
    ( 441, "Finished",            36, "FIN_SIMPLE"),
    (1609, "ClientHello",        180, "CH_HRR"),         # s5, the hello that is retried
    (1656, "ServerHello",        176, "SH_HRR"),         # s5, the HelloRetryRequest
    (1710, "ClientHello",        512, "CH_HRR2"),        # s5, the corrected hello
    (1828, "ServerHello",        123, "SH_AFTER_HRR"),   # s5, the real ServerHello
]

# The published secrets of the s3 handshake, as (line, expected label, name). RFC 8448
# prints every intermediate of the key schedule, which is what makes the whole schedule
# testable offline: no packets, no peer, and no way for a mistake to be self-consistent.
#
# Labelled by what the RFC calls them: an HKDF-Extract output is `secret`, an
# HKDF-Expand-Label output is `expanded`, a transcript hash is `hash`, a Finished MAC is
# `finished`, and the keying material going into an extract is `IKM` -- which for the
# handshake secret IS the ECDHE shared secret, the only place the trace publishes it.
SECRETS = [
    ( 162, "private key", "C_PRIV"),          # the client's ephemeral x25519 key
    ( 165, "public key",  "C_PUB"),
    ( 233, "private key", "S_PRIV"),
    ( 236, "public key",  "S_PUB"),
    ( 219, "secret",      "EARLY_SECRET"),
    ( 259, "expanded",    "DERIVED1"),        # Derive-Secret(early, "derived", "")
    ( 267, "IKM",         "ECDHE"),           # the x25519 shared secret
    ( 270, "secret",      "HANDSHAKE_SECRET"),
    ( 287, "hash",        "TH_SH"),           # transcript: ClientHello..ServerHello
    ( 294, "expanded",    "C_HS_TRAFFIC"),
    ( 309, "expanded",    "S_HS_TRAFFIC"),
    ( 324, "expanded",    "DERIVED2"),
    ( 343, "secret",      "MASTER_SECRET"),
    ( 433, "expanded",    "S_FINISHED_KEY"),
    ( 436, "finished",    "S_VERIFY_DATA"),
    ( 537, "hash",        "TH_SFIN"),         # transcript: ..server Finished
    ( 544, "expanded",    "C_AP_TRAFFIC"),
    ( 567, "expanded",    "S_AP_TRAFFIC"),
    ( 582, "expanded",    "EXP_MASTER"),
    ( 684, "expanded",    "C_FINISHED_KEY"),
    ( 687, "finished",    "C_VERIFY_DATA"),
    ( 725, "hash",        "TH_CFIN"),         # transcript: ..client Finished
    ( 739, "expanded",    "RES_MASTER"),
]


# Lines the RFC's pagination inserts in the middle of a hex block: a page footer, a
# form feed, the running header of the next page, and the blank lines around them.
PAGINATION = re.compile(r"^(\s*|\f.*|RFC 8448.*|.*\[Page \d+\]\s*)$")


def blocks(text):
    """Every labelled hex block in the text, as (line number, label, bytes).

    Consumes until the STATED octet count is reached rather than until the hex stops,
    because a 445-octet certificate spans a page break -- and a scan that ends at the
    first non-hex line drops it silently. Anything that is neither hex nor pagination
    aborts the block instead of being skipped, so a run-on into the next paragraph
    fails rather than producing a longer vector.
    """
    out = []
    # split on \n only: the RFC text contains form feeds, and splitlines() would
    # treat each page break as a line and shift every number below it.
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        m = HEAD.match(lines[i])
        if not m:
            i += 1
            continue
        lineno = i + 1
        label, count, first = m.group(1).strip(), int(m.group(2)), m.group(3)
        raw = first.split()
        j = i + 1
        ok = True
        while len(raw) < count:
            if j >= len(lines):
                ok = False
                break
            ln = lines[j]
            if HEXLINE.match(ln):
                raw += ln.split()
            elif PAGINATION.match(ln):
                pass
            else:
                ok = False
                break
            j += 1
        i = j
        if not ok or len(raw) != count:
            continue
        if not all(re.fullmatch(r"[0-9a-f]{2}", b) for b in raw):
            continue
        out.append((lineno, label, bytes.fromhex("".join(raw))))
    return out


def main():
    text = open(sys.argv[1]).read()
    digest = hashlib.md5(text.encode()).hexdigest()
    found = blocks(text)
    if digest != RFC8448_MD5:
        sys.exit("this is not the RFC 8448 text the line numbers were taken from:\n"
                 "  expected md5 %s\n  got      md5 %s" % (RFC8448_MD5, digest))
    by_line = {ln: (label, data) for ln, label, data in found}
    got = {}
    for want_line, want_label, want_len, name in WANTED:
        hit = by_line.get(want_line)
        if hit is None:
            sys.exit("%s: no hex block starts at line %d" % (name, want_line))
        label, data = hit
        if label != want_label or len(data) != want_len:
            sys.exit("%s: line %d holds %s of %d octets, expected %s of %d"
                     % (name, want_line, label, len(data), want_label, want_len))
        # THE REAL CHECK, now that consumption is length-driven: every one of these is
        # a TLS handshake message, whose own 3-byte length field must account for
        # exactly what was extracted. Hex pulled from the wrong place, or a block that
        # lost a line to pagination, does not satisfy its own header.
        body = (data[1] << 16) | (data[2] << 8) | data[3]
        if body + 4 != len(data):
            sys.exit("%s: line %d does not satisfy its own handshake header: "
                     "declares %d body octets, extracted %d"
                     % (name, want_line, body, len(data) - 4))
        got[name] = data

    print("# GENERATED by tools/rfc8448_extract.py -- do not edit by hand.")
    print("# Source: RFC 8448 plain text, md5 %s" % digest)
    print('"""RFC 8448 handshake messages, extracted by machine from the published text.')
    print()
    print("Every value here is a byte-for-byte quote of a real TLS 1.3 handshake produced")
    print("by an implementation that is not this one. That makes them the only vectors in")
    print("the tree whose correctness owes nothing to anything ApexRift believes.")
    print('"""')
    for want_line, want_label, name in SECRETS:
        hit = by_line.get(want_line)
        if hit is None:
            sys.exit("%s: no hex block starts at line %d" % (name, want_line))
        label, data = hit
        if label != want_label:
            sys.exit("%s: line %d is labelled %s, expected %s"
                     % (name, want_line, label, want_label))
        if len(data) != 32:
            sys.exit("%s: line %d holds %d octets, expected 32" % (name, want_line, len(data)))
        got[name] = data

    for _, _, _, name in WANTED:
        d = got[name]
        print()
        print("# %d octets" % len(d))
        print("%s = bytes.fromhex(" % name)
        h = d.hex()
        for j in range(0, len(h), 64):
            print('    "%s"' % h[j:j + 64])
        print(")")
    for _, _, name in SECRETS:
        d = got[name]
        print()
        print("%s = bytes.fromhex(\"%s\")" % (name, d.hex()))


main()
