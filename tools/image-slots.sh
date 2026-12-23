#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# image-slots.sh <Image> -- does this begonia Image carry its three baked-in blobs?
#
# WHY. tools/build-begonia-boot.sh places three blobs at fixed addresses after
# the kernel: the on-phone compiler (krc_begonia.arx), the KernRift runner
# (kr_begonia.arx) and the kernel's own source (self_begonia.kr). All three are
# gitignored inputs in build-phone/, so a build from a git-archive scratch has
# none of them: begoniapack notes "its slot stays empty" and the Image comes out
# 10,035,256 B instead of 13,510,212. The kernel boots and works -- and `krc`,
# `kr` and self-compilation on the phone have nothing. That image went to the
# handset once (2026-12-07, boot 708) and nothing said so.
#
# HOW. Each slot is `len`-kind: an 8-byte little-endian length, then the blob.
# The slot's offset in the Image is its begonia.kr address minus the Image's
# base, 0x40000000 + the header's text_offset (offset 8). A length of 0, or an
# Image that ends before the length word, is an empty slot.
#
# Prints one WARNING per empty slot, naming the blob and what the phone will
# lack, and exits 3; exits 0 when all three are present, 2 on a usage error.
# It warns and never refuses: the Image is a valid kernel.
set -u
IMG="${1:-}"
[ -n "$IMG" ] && [ -f "$IMG" ] || { echo "usage: image-slots.sh <Image>"; exit 2; }
DIR="$(cd "$(dirname "$0")/.." && pwd)"
BEG="$DIR/boards/begonia/begonia.kr"
SZ=$(stat -c%s "$IMG")
TOFF=$(od -An -tu8 -j8 -N8 "$IMG" | tr -d ' ')
BASE=$(( 0x40000000 + ${TOFF:-0} ))
missing=""
for e in "BEG_KRC_BLOB|krc_begonia.arx|the on-phone compiler (krc)" \
         "BEG_KR_BLOB|kr_begonia.arx|the KernRift runner (kr)" \
         "BEG_SRC_BLOB|self_begonia.kr|the kernel's own source (self-compilation)"; do
    IFS='|' read -r c f what <<<"$e"
    a=$(sed -n "s/^static uint64 $c *= *\(0x[0-9A-Fa-f_]*\).*/\1/p" "$BEG" | head -1 | tr -d '_')
    [ -n "$a" ] || { echo "image-slots: $c not found in $BEG"; exit 2; }
    off=$(( a - BASE ))
    len=0
    if [ "$off" -ge 0 ] && [ $(( off + 8 )) -le "$SZ" ]; then
        len=$(od -An -tu8 -j"$off" -N8 "$IMG" | tr -d ' ')
    fi
    if [ "${len:-0}" = 0 ]; then
        missing="$missing $f"
        echo "WARNING: $IMG has no $f (slot $c at $a is empty) -- the phone will boot without $what"
    fi
done
[ -z "$missing" ] && exit 0
echo "WARNING: build-phone/ lacked:$missing. They are gitignored, so a git-archive build cannot supply them;"
echo "WARNING: copy them into build-phone/ and rebuild for a complete image. Swapping this one anyway."
exit 3
