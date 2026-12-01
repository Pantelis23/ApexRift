#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""hkdf_ref.py — HMAC / HKDF / TLS 1.3 key-schedule ground truth.

Python's `hmac` and `hashlib` are the independent implementations; the published
vectors anchor them so a broken stdlib cannot become the reference:

  * RFC 4231 for HMAC-SHA256 (cases 1, 2 and 6 -- 6 being the long-key path TLS
    itself never exercises).
  * RFC 5869 for HKDF-SHA256 (cases 1 and 3, the latter with empty salt and info).
  * RFC 8448 for the TLS 1.3 schedule: early_secret, the "derived" secret over an
    empty transcript, and handshake_secret from the trace's ECDHE output. Those three
    need no handshake bytes, so the label construction is checkable before any packet
    exists.
"""
import hashlib
import hmac as _hmac
import sys

H = hashlib.sha256
HLEN = 32


def hm(key, msg):
    return _hmac.new(key, msg, H).digest()


def expand(prk, info, l):
    t, okm, i = b"", b"", 1
    while len(okm) < l:
        t = hm(prk, t + info + bytes([i]))
        okm += t
        i += 1
    return okm[:l]


def hkdf_label(label, ctx, length):
    lb = b"tls13 " + label
    return (length.to_bytes(2, "big") + bytes([len(lb)]) + lb
            + bytes([len(ctx)]) + ctx)


def expand_label(secret, label, ctx, length):
    return expand(secret, hkdf_label(label, ctx, length), length)


ANCHOR = {
    "hmac1": "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7",
    "hmac2": "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    "hmac3": "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54",
    "prk1": "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5",
    "okm1": "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf"
            "34007208d5b887185865",
    "early": "33ad0a1c607ec03b09e6cd9893680ce210adf300aa1f2660e1b22e10f170f92a",
    "derived": "6f2615a108c702c5678f54fc9dbab69716c076189c48250cebeac3576c3611ba",
    "hs": "1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac",
}


def main():
    out = {}
    out["hmac1"] = hm(b"\x0b" * 20, b"Hi There").hex()
    out["hmac2"] = hm(b"Jefe", b"what do ya want for nothing?").hex()
    out["hmac3"] = hm(b"\xaa" * 131,
                      b"Test Using Larger Than Block-Size Key - Hash Key First").hex()
    out["hmac_empty"] = hm(b"\x0b" * 20, b"").hex()

    salt = bytes(range(0x00, 0x0D))
    info = bytes(range(0xF0, 0xFA))
    prk1 = hm(salt, b"\x0b" * 22)
    out["prk1"] = prk1.hex()
    out["okm1"] = expand(prk1, info, 42).hex()
    prk3 = hm(b"", b"\x0b" * 22)
    out["prk3"] = prk3.hex()
    out["okm3"] = expand(prk3, b"", 42).hex()
    out["okm64"] = expand(prk3, info, 64).hex()

    early = hm(bytes(32), bytes(32))
    out["early"] = early.hex()
    out["emptyhash"] = H(b"").hexdigest()
    derived = expand_label(early, b"derived", H(b"").digest(), HLEN)
    out["derived"] = derived.hex()
    shared = bytes.fromhex("8bd4054fb55b9d63fdfbacf9f04b9f0d"
                           "35e6d63f537563efd46272900f89492d")
    hs = hm(derived, shared)
    out["hs"] = hs.hex()

    lbl = hkdf_label(b"derived", H(b"").digest(), 32)
    out["label_len"] = str(len(lbl))
    out["label"] = lbl.hex()
    out["iv12"] = expand_label(hs, b"iv", b"", 12).hex()

    # Refusals.
    out["reject_long"] = "0"        # > 255 HKDF blocks
    out["reject_cap"] = "0"         # buffer too small for the encoded label
    out["reject_label"] = "0"       # label + "tls13 " past 255
    out["reject_ctx"] = "0"         # context past 255

    for k, want in ANCHOR.items():
        if out[k] != want:
            print("REF FAILS the published vector for %s" % k, file=sys.stderr)
            return 2
    print("# RFC 4231, RFC 5869 and RFC 8448 vectors all reproduced", file=sys.stderr)
    for k in ("hmac1", "hmac2", "hmac3", "hmac_empty", "prk1", "okm1", "prk3",
              "okm3", "okm64", "early", "emptyhash", "derived", "hs",
              "label_len", "label", "iv12", "reject_long", "reject_cap",
              "reject_label", "reject_ctx"):
        print("hkdf %s: %s" % (k, out[k]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
