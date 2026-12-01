#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Roughtime, in Python, checked against a real server.

    roughtime_model.py                 talk to the default server
    roughtime_model.py <host> <port> <base64 long-term key>

WHY A MODEL FIRST, and it is the same argument tools/ec_model.py makes: the
parts of this that can be wrong are wrong SILENTLY. A Merkle tree built with
the wrong hash WIDTH produces a perfectly well-formed root that matches
nothing; a signature context string off by its trailing NUL verifies nothing
and looks like a bad server. Neither is visible from inside an implementation
that agrees with itself.

So the protocol is written here first and pointed at a server that already
speaks it. What survives is a description of the wire that something other than
this project has agreed to.

WHAT THE SERVER PROVES THAT A FIXTURE CANNOT: that the tag layout, the
signature contexts, the Merkle construction and the certificate delegation are
all as understood, TOGETHER. Any one of them wrong and the whole thing fails
closed -- which is the right failure, and the reason this is worth doing before
writing it in KernRift where a failure says much less about which part.

THE TIME IS NOT TRUSTED FROM ONE SERVER. Roughtime's value is that responses
are signed and nonce-chained, so a lying server can be PROVED to have lied by
showing its signature beside another's. This model verifies one response; the
cross-check across servers is the operator's, and the kernel side keeps the
signatures so it remains possible.
"""
import base64
import hashlib
import os
import socket
import struct
import sys

CERT_CONTEXT = b"RoughTime v1 delegation signature--\x00"
RESP_CONTEXT = b"RoughTime v1 response signature\x00"

# roughtime.int08h.com, whose long-term key int08h publishes. Chosen as the
# default because it answered when this was measured; it is not an endorsement
# and the kernel side ships a named list, not a single server.
DEFAULT_HOST = "roughtime.int08h.com"
DEFAULT_PORT = 2002
DEFAULT_KEY = "AW5uAoTSTDfG5NfY1bTh08GUnOqlRb+HVhbJ3ODJvsE="


def tagnum(t):
    return struct.unpack("<I", t)[0]


def encode(pairs):
    """A Roughtime message: count, offsets, tags, values.

    TAGS ARE SORTED BY THEIR LITTLE-ENDIAN NUMERIC VALUE, not lexically. That
    is the sort a parser relies on to find a tag without scanning, and getting
    it wrong produces a message a server rejects without saying why."""
    pairs = sorted(pairs, key=lambda kv: tagnum(kv[0]))
    out = struct.pack("<I", len(pairs))
    off = 0
    for _, v in pairs[:-1]:
        off += len(v)
        out += struct.pack("<I", off)
    for k, _ in pairs:
        out += k
    for _, v in pairs:
        out += v
    return out


def decode(buf):
    """Returns {tag: value}. Every bound is checked: this parses bytes from the
    network before anything has been verified."""
    if len(buf) < 4:
        raise ValueError("short message")
    n = struct.unpack_from("<I", buf, 0)[0]
    if n == 0 or n > 1024:
        raise ValueError("implausible tag count %d" % n)
    need = 4 + 4 * (n - 1) + 4 * n
    if len(buf) < need:
        raise ValueError("header past end")
    offsets = [0]
    for i in range(n - 1):
        offsets.append(struct.unpack_from("<I", buf, 4 + 4 * i)[0])
    tags = [buf[4 + 4 * (n - 1) + 4 * i: 4 + 4 * (n - 1) + 4 * i + 4] for i in range(n)]
    vals = buf[need:]
    out = {}
    for i, t in enumerate(tags):
        start = offsets[i]
        end = offsets[i + 1] if i + 1 < n else len(vals)
        if start > end or end > len(vals):
            raise ValueError("value bounds for %r" % t)
        out[t] = vals[start:end]
    return out


# THE HASHES ARE FULL SHA-512, SIXTY-FOUR BYTES, NOT TRUNCATED TO 32. This was
# the one thing the model got wrong, and it is exactly the kind of wrong it
# exists to catch: both signatures verified, the delegation checked out, and
# only the root disagreed -- a truncated tree produces a perfectly well-formed
# value that matches nothing. Measured against a live server, where an empty
# PATH at index 0 makes the root equal the leaf hash and says so unambiguously.
HASH_LEN = 64


def leaf_hash(nonce):
    """SHA-512 of 0x00 || nonce.

    The prefix byte is what separates a leaf from an interior node, and it is
    the whole of the second-preimage defence: without it an interior node could
    be presented as a leaf."""
    return hashlib.sha512(b"\x00" + nonce).digest()


def node_hash(left, right):
    return hashlib.sha512(b"\x01" + left + right).digest()


def merkle_root(nonce, index, path):
    """Walk the path from the leaf to the root.

    THE BIT OF `index` CHOOSES THE SIDE. A path applied with the sides swapped
    produces a valid-looking hash that equals the real root only by accident,
    so this is exactly the kind of thing the server has to confirm."""
    h = leaf_hash(nonce)
    if len(path) % HASH_LEN != 0:
        raise ValueError("PATH is not a whole number of hashes")
    for i in range(len(path) // HASH_LEN):
        sibling = path[i * HASH_LEN:(i + 1) * HASH_LEN]
        if (index >> i) & 1:
            h = node_hash(sibling, h)
        else:
            h = node_hash(h, sibling)
    return h


def verify(reply, nonce, longterm_pub):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    from cryptography.exceptions import InvalidSignature

    top = decode(reply)
    for t in (b"SIG\x00", b"SREP", b"CERT", b"INDX", b"PATH"):
        if t not in top:
            raise ValueError("response has no %r" % t)

    # 1. The certificate delegates from the long-term key to a short-lived one.
    cert = decode(top[b"CERT"])
    dele_bytes = cert[b"DELE"]
    Ed25519PublicKey.from_public_bytes(longterm_pub).verify(
        cert[b"SIG\x00"], CERT_CONTEXT + dele_bytes)

    dele = decode(dele_bytes)
    mint = struct.unpack("<Q", dele[b"MINT"])[0]
    maxt = struct.unpack("<Q", dele[b"MAXT"])[0]
    pubk = dele[b"PUBK"]

    # 2. The response is signed by the DELEGATED key, not the long-term one.
    srep_bytes = top[b"SREP"]
    Ed25519PublicKey.from_public_bytes(pubk).verify(
        top[b"SIG\x00"], RESP_CONTEXT + srep_bytes)

    srep = decode(srep_bytes)
    midp = struct.unpack("<Q", srep[b"MIDP"])[0]
    radi = struct.unpack("<I", srep[b"RADI"])[0]
    root = srep[b"ROOT"]

    # 3. OUR nonce is in the tree the server signed. Without this the signature
    #    is over somebody else's request and a replay is indistinguishable.
    index = struct.unpack("<I", top[b"INDX"])[0]
    got = merkle_root(nonce, index, top[b"PATH"])
    if got != root:
        raise ValueError("Merkle root mismatch: our nonce is not in the signed tree")

    # 4. The delegation has to cover the time it is being used to assert.
    if not (mint <= midp <= maxt):
        raise ValueError("MIDP %d outside the delegation [%d, %d]" % (midp, mint, maxt))
    return midp, radi, mint, maxt


def main(argv):
    host = argv[1] if len(argv) > 1 else DEFAULT_HOST
    port = int(argv[2]) if len(argv) > 2 else DEFAULT_PORT
    key = base64.b64decode(argv[3] if len(argv) > 3 else DEFAULT_KEY)

    nonce = os.urandom(64)
    req = encode([(b"NONC", nonce), (b"PAD\xff", b"")])
    if len(req) < 1024:
        req = encode([(b"NONC", nonce), (b"PAD\xff", b"\x00" * (1024 - len(req)))])
    assert len(req) >= 1024, "a short request is a reflection amplifier and is refused"

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(5)
    s.sendto(req, (socket.gethostbyname(host), port))
    reply, _ = s.recvfrom(4096)
    s.close()

    midp, radi, mint, maxt = verify(reply, nonce, key)
    import datetime
    when = datetime.datetime.fromtimestamp(midp / 1e6, datetime.timezone.utc)
    print("%s:%d -- %d bytes, VERIFIED" % (host, port, len(reply)))
    print("  midpoint %d us  = %s UTC" % (midp, when.isoformat()))
    print("  radius   %d us  (+/- %.3f s)" % (radi, radi / 1e6))
    print("  delegation valid [%d, %d]" % (mint, maxt))
    drift = midp / 1e6 - __import__("time").time()
    print("  this machine is %+.3f s from it" % -drift)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
