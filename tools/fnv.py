#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# FNV-1a 64, the same fold ApexRift's `get` prints, so a fetch can be compared
# byte-for-byte against what a known-good client received.
import sys
h = 14695981039346656037
for b in sys.stdin.buffer.read():
    h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
print(f"{h:016x}")
