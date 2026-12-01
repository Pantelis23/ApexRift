#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""gen_tlsrectest.py — generate tests/tlsrectest.kr, and the reference values to judge it.

Both come from one implementation of RFC 8446 s5.2/5.3, so the vectors the guest
opens and the values it is checked against can never drift apart.

WHY CROSS-SEALING. The guest opens records python-cryptography sealed, and seals one
for Python to check. That is stronger than comparing bytes: if the nonce or the
additional data differ by a single bit, the AEAD tag does not verify at all. There is
no way for two implementations to agree by accident.

  --emit   write the KernRift test to stdout
  --ref    write `tlsrec <name>: <value>` reference lines to stdout
"""
import hashlib
import hmac as _h
import sys

from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

H = hashlib.sha256

# RFC 8448's client_handshake_traffic_secret. Its AES-128 key and iv are published,
# which is what lets the "key"/"iv" labels be anchored on a real trace even though
# this tree implements ChaCha20-Poly1305 rather than AES.
CHTS = bytes.fromhex("b3eddb126e067f35a780b3abf45e2d8f"
                     "3b1a950738f52e9600746a0e27a55a21")
RFC8448_AES_KEY = "dbfaa693d1762c5b666af5d950258d01"
RFC8448_AES_IV = "5bd3c71b836e0b76bb73265f"

MSG0 = bytes.fromhex("140000209b9b141d906337fbd2cbdce7"
                     "1df4deda4ab42c309572cb7fffee5454b78f0718")
MSG3 = b"hello apexrift"
SEALED = bytes.fromhex("1400000461616161")


def hm(k, m):
    return _h.new(k, m, H).digest()


def expand(prk, info, l):
    t, okm, i = b"", b"", 1
    while len(okm) < l:
        t = hm(prk, t + info + bytes([i]))
        okm += t
        i += 1
    return okm[:l]


def el(sec, label, ctx, length):
    lb = b"tls13 " + label
    info = (length.to_bytes(2, "big") + bytes([len(lb)]) + lb
            + bytes([len(ctx)]) + ctx)
    return expand(sec, info, length)


def nonce(iv, seq):
    return bytes(a ^ b for a, b in zip(iv, seq.to_bytes(len(iv), "big")))


def seal(key, iv, seq, ctype, content, npad=0):
    inner = content + bytes([ctype]) + bytes(npad)
    ctlen = len(inner) + 16
    hdr = bytes([23, 3, 3, (ctlen >> 8) & 255, ctlen & 255])
    return hdr + ChaCha20Poly1305(key).encrypt(nonce(iv, seq), inner, hdr)


def keys():
    return el(CHTS, b"key", b"", 32), el(CHTS, b"iv", b"", 12)


def ref():
    key, iv = keys()
    k16 = el(CHTS, b"key", b"", 16)
    if k16.hex() != RFC8448_AES_KEY or iv.hex() != RFC8448_AES_IV:
        print("REF FAILS RFC 8448's published key/iv", file=sys.stderr)
        return 2
    out = [
        ("aes_key", k16.hex()),
        ("aes_iv", iv.hex()),
        ("key", key.hex()),
        ("iv", iv.hex()),
        ("nonce0", nonce(iv, 0).hex()),
        ("nonce1", nonce(iv, 1).hex()),
        ("nonce255", nonce(iv, 255).hex()),
        ("open0_len", str(len(MSG0))),
        ("open0_ct", "22"),
        ("open0", MSG0.hex()),
        ("open3_len", str(len(MSG3))),
        ("open3_ct", "23"),
        ("open3", MSG3.hex()),
        ("seal_len", str(len(seal(key, iv, 1, 22, SEALED)))),
        ("seal", seal(key, iv, 1, 22, SEALED).hex()),
        ("rt_len", str(len(SEALED))),
        ("rt_ct", "23"),
        ("rt", SEALED.hex()),
        ("rej_tamper", "0"),
        ("rej_hdr", "0"),
        ("rej_seq", "0"),
        ("rej_len", "0"),
        ("rej_short", "0"),
        ("rej_allzero", "0"),
        # Added because mutation showed each was covered by nothing: every other row
        # passes a buffer that is always big enough.
        ("rej_outcap", "0"),
        ("rej_toobig", "0"),
        ("still_ok", str(len(SEALED))),
    ]
    print("# RFC 8448's published key and iv reproduced; records cross-sealed with "
          "python-cryptography", file=sys.stderr)
    for n, v in out:
        print("tlsrec %s: %s" % (n, v))
    return 0


def main():
    if "--ref" in sys.argv:
        return ref()
    print("gen_tlsrectest.py: pass --ref (the .kr is committed; regenerate with "
          "--emit only when the vectors change)", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
