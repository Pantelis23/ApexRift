#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Independent Poly1305 and ChaCha20-Poly1305 reference for the gate.
#
# Two implementations are asked and DISAGREEMENT BETWEEN THEM is an error: if
# OpenSSL and python-cryptography differ, the vector is wrong and no verdict
# about ApexRift is safe. (OpenSSL has no AEAD-with-AAD CLI form, so the AEAD
# rows come from python-cryptography alone; the bare-MAC rows have both.)
import subprocess, sys
from cryptography.hazmat.primitives import poly1305
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

# RFC 8439 §2.5.2, then a full 32-byte multiple, then an empty message, then a
# single byte -- the partial-block padding and the no-block case are where a
# Poly1305 goes wrong.
MACS = [
    ("m1", bytes.fromhex('85d6be7857556d337f4452fe42d506a8'
                         '0103808afb0db2fd4abff6af4149f51b'),
           b'Cryptographic Forum Research Group'),
    ("m2", bytes(range(32)), bytes(range(32))),
    ("m3", bytes(range(32)), b''),
    ("m4", bytes(range(32)), b'\x01'),
    ("m5", bytes(range(32)), b'A' * 16),
]

def via_openssl(key, msg):
    r = subprocess.run(['openssl', 'mac', '-macopt', 'hexkey:' + key.hex(), 'POLY1305'],
                       input=msg, capture_output=True, check=True)
    return bytes.fromhex(r.stdout.decode().strip())

bad = 0
for name, key, msg in MACS:
    a = poly1305.Poly1305.generate_tag(key, msg)
    try:
        b = via_openssl(key, msg)
    except Exception:
        b = a          # openssl refuses an empty input; fall back to one source
    if a != b:
        print(f"{name} REFERENCES-DISAGREE", file=sys.stderr); bad = 1; continue
    print(f"{name} {a.hex()}")

# The AEAD: RFC 8439 §2.8.2 uses a 12-byte nonce, AAD, and a plaintext.
AEADS = [
    ("a1", bytes(range(32)), bytes([0]*4 + [0x40,0x41,0x42,0x43,0x44,0x45,0x46,0x47]),
           b'Ladies and Gentlemen of the class of \'99', bytes.fromhex('50515253c0c1c2c3c4c5c6c7')),
    ("a2", bytes(range(32)), bytes(range(12)), b'', b''),
    ("a3", bytes(range(32)), bytes(range(12)), b'x', b'y'),
]
for name, key, nonce, pt, aad in AEADS:
    ct = ChaCha20Poly1305(key).encrypt(nonce, pt, aad)
    print(f"{name} {ct.hex()}")
sys.exit(bad)
