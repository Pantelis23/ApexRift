#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build the ARX programs the begonia boot image carries: krc and kr.
#
# WHY THIS EXISTS. These two were built by hand and left in build-phone/, which
# is gitignored -- so nothing in the tree rebuilt them and nothing noticed when
# they went stale. That is not a hypothetical: converting the arm64 shim from the
# services table to `svc #0` left both binaries on the OLD ABI, and the next boot
# ran a krc that reached for a kernel-heap pointer from EL0 and was killed by a
# permission fault. The isolation caught it, which is the good outcome and not a
# substitute for building them.
#
# progs/batload.kr is NOT here: tools/build-begonia-boot.sh compiles that one
# itself, because it is four kilobytes of source in this repository. krc is a
# megabyte with a bootstrap behind it and needs KernRift's own build tree, so it
# stays a separate step rather than a dependency of every image build.
set -eu
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR"
KRC="$DIR/ci/.krc/kernrift/build/krc2"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
KR="${KRTREE:-$DIR/../KernRift}"
OUT="$DIR/build-phone"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"

# THE SHIM IS THE arm64 ONE, and that is the whole point of the file. It carries
# the `svc #0` call layer and the @builtin_override set that routes the
# compiler's own I/O into ApexRift's services; tools/krc_shim.kr is the x86_64
# twin and uses int 0x80.
build_one() {
    local name="$1" src="$2"
    [ -f "$src" ] || { echo "[arx] missing $src -- skipping $name"; return 0; }
    cat "$src" "$DIR/tools/krc_shim_a64.kr" > "$WORK/$name.kr"
    "$KRC" --asm-strict --arch=arm64 --target=none --emit=arx "$WORK/$name.kr" \
        -o "$OUT/${name}_begonia.arx" >/dev/null
    echo "[arx] ${name}_begonia.arx  $(stat -c%s "$OUT/${name}_begonia.arx") B"
}

build_one krc "$KR/build/krc.kr"
build_one kr  "$KR/build/kr-runner.kr"

# THE SAME CONCATENATION build_one COMPILES, kept as a file this time.
#
# krc self-compiling on the handset needs its own source ON the handset, and
# `--cmd` carries 64 KiB against a 3.4 MB input -- so the source travels in the
# boot image exactly as the containers do. It has to be the concatenation and
# not krc.kr alone: the shim assigns cli_argc/cli_argv, which --emit=arx leaves
# at zero, so a krc built without it compiles nothing and reports no error.
if [ -f "$KR/build/krc.kr" ]; then
    cat "$KR/build/krc.kr" "$DIR/tools/krc_shim_a64.kr" > "$OUT/self_begonia.kr"
    echo "[src] self_begonia.kr     $(stat -c%s "$OUT/self_begonia.kr") B"
else
    echo "[src] missing $KR/build/krc.kr -- skipping self_begonia.kr"
fi
