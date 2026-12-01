#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Independent ChaCha20 reference for the gate: OpenSSL and python-cryptography,
# neither of which shares code with crypto/chacha20.kr. Prints one line per vector.
# Both are asked, and DISAGREEMENT BETWEEN THEM is itself an error -- if the two
# references differ, the vector is wrong and no verdict about ApexRift is safe.
import subprocess, sys
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms

VECTORS = [
    ("c1",   bytes(range(32)),                1, bytes([0]*7 + [0x4a] + [0]*4), 64),
    ("c0",   bytes(range(32)),                0, bytes([0]*7 + [0x4a] + [0]*4), 64),
    ("c1x2", bytes(range(32)),                1, bytes([0]*7 + [0x4a] + [0]*4), 128),
    ("alt",  bytes(255 - i for i in range(32)), 7, bytes([1] + [0]*10 + [0xff]), 64),
]

def via_openssl(key, ctr, nonce, n):
    iv = ctr.to_bytes(4, 'little') + nonce
    r = subprocess.run(['openssl', 'enc', '-chacha20', '-K', key.hex(), '-iv', iv.hex()],
                       input=bytes(n), capture_output=True, check=True)
    return r.stdout[:n]

def via_cryptography(key, ctr, nonce, n):
    # python-cryptography takes the same 16-byte counter||nonce as the "nonce".
    iv = ctr.to_bytes(4, 'little') + nonce
    enc = Cipher(algorithms.ChaCha20(key, iv), mode=None).encryptor()
    return enc.update(bytes(n))

bad = 0
for name, key, ctr, nonce, n in VECTORS:
    a = via_openssl(key, ctr, nonce, n)
    b = via_cryptography(key, ctr, nonce, n)
    if a != b:
        print(f"{name} REFERENCES-DISAGREE", file=sys.stderr); bad = 1; continue
    print(f"{name} {a.hex()}")
sys.exit(bad)
