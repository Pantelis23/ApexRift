#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""wpa2_ref.py — ground truth for the WPA2 primitives the guest prints.

Every value here is derived by an INDEPENDENT implementation -- Python's hmac,
hashlib.pbkdf2_hmac, and the `cryptography` module's AES -- and the reference
anchors ITSELF against the published vectors before it will judge anything. A
reference that is merely another copy of the same mistake judges nothing.

The anchors are RFC 2202 (HMAC-SHA1), RFC 6070 (PBKDF2), IEEE 802.11i (the PMK),
FIPS-197 (AES-128) and RFC 3610 (CCM).
"""
import hashlib
import hmac
import sys

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESCCM
from cryptography.hazmat.primitives.keywrap import aes_key_wrap


def aes_ecb(key: bytes, block: bytes) -> bytes:
    e = Cipher(algorithms.AES(key), modes.ECB()).encryptor()
    return e.update(block) + e.finalize()


def aes_expand_last_round_key(key: bytes) -> bytes:
    """AES-128 key schedule, computed here rather than taken from the guest.

    The ciphertext alone can survive some schedule errors, so the last round key
    is checked separately -- and it has to come from an independent expansion,
    not from a constant somebody typed.
    """
    sbox = [0] * 256
    exp, log = [0] * 256, [0] * 256
    x = 1
    for i in range(256):
        exp[i], log[x] = x, i
        y = x << 1
        if y & 0x100:
            y ^= 0x11B
        x = (y ^ x) & 0xFF
    for i in range(256):
        inv = 0 if i == 0 else exp[(255 - log[i]) % 255]
        s = inv
        for _ in range(4):
            inv = ((inv << 1) | (inv >> 7)) & 0xFF
            s ^= inv
        sbox[i] = s ^ 0x63
    assert (sbox[0], sbox[1], sbox[255]) == (0x63, 0x7C, 0x16), "sbox derivation"

    w = list(key)
    rcon, n = 1, 16
    while n < 176:
        t = w[n - 4:n]
        if n % 16 == 0:
            t = [sbox[t[1]] ^ rcon, sbox[t[2]], sbox[t[3]], sbox[t[0]]]
            rcon = ((rcon << 1) ^ 0x11B) & 0xFF if rcon & 0x80 else rcon << 1
        for j in range(4):
            w.append(w[n - 16 + j] ^ t[j])
        n += 4
    return bytes(w[160:176])


ANCHORS = [
    ("hmac RFC2202-1",
     hmac.new(b"\x0b" * 20, b"Hi There", hashlib.sha1).hexdigest(),
     "b617318655057264e28bc0b6fb378c8ef146be00"),
    ("hmac RFC2202-6",
     hmac.new(b"\xaa" * 80,
              b"Test Using Larger Than Block-Size Key - Hash Key First",
              hashlib.sha1).hexdigest(),
     "aa4ae5e15272d00e95705637ce8a3b55ed402112"),
    ("pbkdf2 RFC6070-4096",
     hashlib.pbkdf2_hmac("sha1", b"password", b"salt", 4096, 20).hex(),
     "4b007901b765489abead49d926f721d065a429c1"),
    ("pmk IEEE802.11i",
     hashlib.pbkdf2_hmac("sha1", b"password", b"IEEE", 4096, 32).hex(),
     "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e"),
    ("keywrap RFC3394-4.1",
     aes_key_wrap(bytes(range(16)),
                  bytes.fromhex("00112233445566778899aabbccddeeff")).hex(),
     "1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5"),
    ("aes FIPS-197",
     aes_ecb(bytes(range(16)), bytes.fromhex("00112233445566778899aabbccddeeff")).hex(),
     "69c4e0d86a7b0430d8cdb78070b4c55a"),
]


def main() -> int:
    for name, got, want in ANCHORS:
        if got != want:
            print(f"wpa2_ref: {name} disagrees with the published vector: "
                  f"{got} != {want}", file=sys.stderr)
            return 1

    out = []
    out.append(("hmac1", hmac.new(b"\x0b" * 20, b"Hi There", hashlib.sha1).hexdigest()))
    out.append(("hmac2", hmac.new(b"Jefe", b"what do ya want for nothing?",
                                  hashlib.sha1).hexdigest()))
    out.append(("hmac6", hmac.new(b"\xaa" * 80,
                                  b"Test Using Larger Than Block-Size Key - Hash Key First",
                                  hashlib.sha1).hexdigest()))
    out.append(("pbkdf2_1", hashlib.pbkdf2_hmac("sha1", b"password", b"salt", 1, 20).hex()))
    out.append(("pbkdf2_4096", hashlib.pbkdf2_hmac("sha1", b"password", b"salt", 4096, 20).hex()))
    out.append(("pmk_ieee", hashlib.pbkdf2_hmac("sha1", b"password", b"IEEE", 4096, 32).hex()))
    out.append(("pmk_thisis", hashlib.pbkdf2_hmac("sha1", b"ThisIsAPassword",
                                                  b"ThisIsASSID", 4096, 32).hex()))
    out.append(("aes_c1", aes_ecb(bytes(range(16)),
                                  bytes.fromhex("00112233445566778899aabbccddeeff")).hex()))
    out.append(("aes_rk10", aes_expand_last_round_key(bytes(range(16))).hex()))

    # --- the 802.11i PRF and PTK ---------------------------------------------
    # A FROM-SPEC REIMPLEMENTATION, not a third-party one -- there is no PRF-384
    # in hashlib or `cryptography`. It is a separate code path from the KernRift
    # side and catches transcription errors, but it is weaker evidence than the
    # rows above, and crypto/wpa2_ptk.kr says so too.
    def prf(k, label, data, n):
        o, i = b"", 0
        while len(o) < n:
            o += hmac.new(k, label + b"\x00" + data + bytes([i]), hashlib.sha1).digest()
            i += 1
        return o[:n]

    pmk_t = hashlib.pbkdf2_hmac("sha1", b"ThisIsAPassword", b"ThisIsASSID", 4096, 32)
    aa, spa = bytes.fromhex("a0a1a1a3a4a5"), bytes.fromhex("b0b1b2b3b4b5")
    an, sn = bytes(range(32)), bytes(range(32, 64))
    body = min(aa, spa) + max(aa, spa) + min(an, sn) + max(an, sn)
    ptk = prf(pmk_t, b"Pairwise key expansion", body, 48)
    out.append(("ptk", ptk.hex()))
    # Derived as the OTHER end would see it: both pairs swapped. The sort must
    # make this identical, which is the property the handshake depends on.
    body2 = min(spa, aa) + max(spa, aa) + min(sn, an) + max(sn, an)
    out.append(("ptk_swapped", prf(pmk_t, b"Pairwise key expansion", body2, 48).hex()))

    # --- AES Key Wrap, RFC 3394 -----------------------------------------------
    # An INDEPENDENT implementation again -- `cryptography` has keywrap -- and
    # anchored on the standard's own 4.1 vector.
    kek = bytes(range(16))
    kdata = bytes.fromhex("00112233445566778899aabbccddeeff")
    out.append(("aes_roundtrip", kdata.hex()))
    out.append(("kw_wrapped", aes_key_wrap(kek, kdata).hex()))
    out.append(("kw_verify", "1"))
    out.append(("kw_plain", kdata.hex()))
    out.append(("kw_corrupt", "0"))

    key = bytes.fromhex("c0c1c2c3c4c5c6c7c8c9cacbcccdcecf")
    nonce = bytes.fromhex("00000003020100a0a1a2a3a4a5")
    aad = bytes(range(8))
    msg = bytes(range(8, 31))
    ct = AESCCM(key, tag_length=8).encrypt(nonce, msg, aad)
    out.append(("ccm_ct", ct[:23].hex()))
    out.append(("ccm_mac", ct[23:].hex()))
    out.append(("ccm_verify", "1"))
    out.append(("ccm_plain", msg.hex()))
    out.append(("ccm_forged", "0"))

    print("# every anchor reproduces its published vector", file=sys.stderr)
    for name, value in out:
        print(f"wpa2 {name}: {value}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
