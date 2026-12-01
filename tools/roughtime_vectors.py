#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Act as a Roughtime server and emit vectors for tools/rt_check.kr.

    roughtime_vectors.py [count] > vectors.txt

Four whitespace-separated hex fields per line:

    longterm_pubkey nonce response want

WHY A SERVER HERE AND NOT A CAPTURE. A recorded response is bound to the nonce
it answered, so a fixture can only ever be replayed -- and replay is precisely
what the nonce exists to prevent, so a suite built on one cannot test the check
that matters. Signing fresh means the Merkle path, the delegation window and
both signatures are new every run.

WHY IT IS NOT THE LIVE SERVER. tools/roughtime_model.py talks to a real one and
is the right thing to run by hand; it needs the network, it depends on somebody
else's uptime, and its answers move. A gate row built on it would go red for
reasons that have nothing to do with this code.

THE REFUSALS ARE MOST OF THE VECTORS, and they are the half a broken verifier
passes. Each one breaks exactly ONE of the four checks, so a row that goes red
names which:

  * delegation signature corrupted   -> the long-term key must refuse it
  * response signature corrupted     -> the delegated key must refuse it
  * response signed by the WRONG key -> a valid signature under a key the
                                        certificate never delegated to
  * a different nonce                -> our request is not in the signed tree
  * MIDP outside [MINT, MAXT]        -> a claim the long-term key never covered
"""
import os
import struct
import sys

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import (
    Encoding, PublicFormat)

CERT_CONTEXT = b"RoughTime v1 delegation signature--\x00"
RESP_CONTEXT = b"RoughTime v1 response signature\x00"


def tagnum(t):
    return struct.unpack("<I", t)[0]


def encode(pairs):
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


def raw_pub(sk):
    return sk.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)


def respond(nonce, midp=None, mint=0, maxt=(1 << 64) - 1,
            break_cert=False, break_srep=False, wrong_key=False):
    """Build a response the way a server would."""
    longterm = Ed25519PrivateKey.generate()
    online = Ed25519PrivateKey.generate()
    if midp is None:
        midp = 1790000000000000

    dele = encode([(b"MINT", struct.pack("<Q", mint)),
                   (b"MAXT", struct.pack("<Q", maxt)),
                   (b"PUBK", raw_pub(online))])
    cert_sig = longterm.sign(CERT_CONTEXT + dele)
    if break_cert:
        cert_sig = bytes([cert_sig[0] ^ 1]) + cert_sig[1:]
    cert = encode([(b"SIG\x00", cert_sig), (b"DELE", dele)])

    # A one-leaf tree: PATH is empty and INDX is 0, so ROOT is the leaf hash.
    import hashlib
    root = hashlib.sha512(b"\x00" + nonce).digest()

    srep = encode([(b"RADI", struct.pack("<I", 1000000)),
                   (b"MIDP", struct.pack("<Q", midp)),
                   (b"ROOT", root)])
    signer = Ed25519PrivateKey.generate() if wrong_key else online
    srep_sig = signer.sign(RESP_CONTEXT + srep)
    if break_srep:
        srep_sig = bytes([srep_sig[0] ^ 1]) + srep_sig[1:]

    reply = encode([(b"SIG\x00", srep_sig), (b"PATH", b""),
                    (b"SREP", srep), (b"CERT", cert),
                    (b"INDX", struct.pack("<I", 0)),
                    (b"NONC", nonce)])
    return raw_pub(longterm), reply


def main(argv):
    count = int(argv[1]) if len(argv) > 1 else 6
    out = []
    for _ in range(count):
        nonce = os.urandom(64)

        pk, r = respond(nonce)
        out.append(f"{pk.hex()} {nonce.hex()} {r.hex()} 01")

        pk, r = respond(nonce, break_cert=True)
        out.append(f"{pk.hex()} {nonce.hex()} {r.hex()} 00")

        pk, r = respond(nonce, break_srep=True)
        out.append(f"{pk.hex()} {nonce.hex()} {r.hex()} 00")

        pk, r = respond(nonce, wrong_key=True)
        out.append(f"{pk.hex()} {nonce.hex()} {r.hex()} 00")

        # Signed correctly, but for somebody else's request.
        pk, r = respond(os.urandom(64))
        out.append(f"{pk.hex()} {nonce.hex()} {r.hex()} 00")

        # MIDP below the delegation's own MINT.
        pk, r = respond(nonce, midp=1000, mint=2000, maxt=(1 << 64) - 1)
        out.append(f"{pk.hex()} {nonce.hex()} {r.hex()} 00")

    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
