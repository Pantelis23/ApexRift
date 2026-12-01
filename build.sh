#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build + boot the ApexRift KernRift kernel under QEMU. Zero Rust.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
# The PINNED toolchain first, then a sibling KernRift checkout, then whatever is
# on PATH -- the same precedence test.sh documents. This used to default straight
# to an absolute path in one developer's home directory, which made the default
# build depend on that tree's uncommitted state and made the script unrunnable
# for anyone else. Assignments follow DIR because they now reference it; the old
# literal did not, which is why `set -u` never objected.
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc
SRC="${1:-$DIR/kernel.kr}"
IMG="$DIR/apexrift.img"
SER="$DIR/serial.txt"

STACK_TOP=0x3F0000
LOAD_ADDR=0x400000

echo "=== compiling $SRC ==="
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
    --stack-top=$STACK_TOP --load-addr=$LOAD_ADDR \
    "$SRC" -o "$IMG" || { echo "COMPILE FAILED"; exit 1; }
ls -l "$IMG"

echo "=== booting (serial -> $SER, 6s) ==="
rm -f "$SER"
timeout 6 qemu-system-x86_64 -no-reboot -display none \
    -serial "file:$SER" -kernel "$IMG" >/dev/null 2>"$SER.err"
echo "=== serial output ==="
cat "$SER" 2>/dev/null
echo "=== (qemu stderr) ==="
head -5 "$SER.err" 2>/dev/null
