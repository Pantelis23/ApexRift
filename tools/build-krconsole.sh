#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build tools/krconsole.kr into build-tools/krconsole, and verify the two bets
# it makes about krc's codegen before handing it over.
#
# REBUILT ONLY WHEN STALE, because every caller of this runs it. Staleness is by
# mtime against both sources; a compiler change is not detected and does not
# need to be -- the ABI check runs on every invocation regardless, which is the
# part that a compiler change could break.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
OUTDIR="$DIR/build-tools"
BIN="$OUTDIR/krconsole"
mkdir -p "$OUTDIR"

stale=0
[ -x "$BIN" ] || stale=1
for src in "$DIR/tools/krconsole.kr" "$DIR/tools/hostsys.kr" \
           "$DIR/std/cstr.kr" "$DIR/std/io.kr"; do
    [ "$src" -nt "$BIN" ] && stale=1
done

if [ "$stale" = 1 ]; then
    "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
        "$DIR/tools/krconsole.kr" -o "$BIN" >/dev/null 2>&1 || {
        echo "krconsole: BUILD FAILED"
        "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
            "$DIR/tools/krconsole.kr" -o "$BIN" 2>&1 | grep -E 'error' | head -10
        exit 1; }
    chmod +x "$BIN"
fi

# A BUILD THAT DOES NOT ASK FOR THE YES IS NOT HANDED OUT (2026-12-28). The tool
# refuses with exit 5 unless APEX_HANDSET is exactly 1; a binary built before
# that check went in would not, and the mtime test above misses it whenever the
# binary is newer than a source that has the check (a copied tree, a clock, a
# build-tools/ carried over). So the binary is ASKED, with neither variable set
# and NO ARGUMENTS: every krconsole.kr ever committed (since ac5c84c) ends with
# a usage error at `cli_argc < 2` before it opens anything, so an old build
# answers exit 2 and opens nothing, and a current one answers the refusal.
# A wrong answer rebuilds once; a second wrong answer refuses this build.
kc_asks() {
    local out rc=0
    out="$(env -u APEX_HANDSET -u APEX_NO_HANDSET "$BIN" 2>&1)" || rc=$?
    [ "$rc" = 5 ] && [ "$out" = "REFUSED: krconsole reaches the phone. Set APEX_HANDSET=1 to allow it" ]
}
if ! kc_asks; then
    "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
        "$DIR/tools/krconsole.kr" -o "$BIN" >/dev/null 2>&1 && chmod +x "$BIN"
    kc_asks || { echo "krconsole: this build does not refuse without APEX_HANDSET=1 -- refusing to use it"; exit 1; }
fi

# THE WITNESS IS NOT OPTIONAL AND NOT CACHED. hostsys.kr's syscall numbers are
# constants, and a wrong one is a perfectly formed syscall that no static check
# can see -- syscall 17 instead of 16 compiles and runs. So the layer is
# EXERCISED before it is used: bytes read back matching bytes written, ENOTTY
# from an ioctl on a regular file, and h_tty_raw run against a real /dev/ptmx
# with every flag read back. A build that cannot pass that must not be used.
#
# It also costs a compile, which is why it is behind the same staleness check as
# the tool -- except that it runs whenever the tool was rebuilt, and a compiler
# change rebuilds nothing, so the witness is rebuilt unconditionally. It takes a
# second and it is the only thing standing between a wrong constant and a tool
# that quietly reads the wrong device.
WITNESS="$OUTDIR/hostsys_witness"
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/tools/hostsys_witness.kr" -o "$WITNESS" >/dev/null 2>&1 || {
    echo "krconsole: the hostsys witness would not BUILD -- refusing this build"
    exit 1; }
chmod +x "$WITNESS"
"$WITNESS" >/dev/null 2>&1 || {
    echo "krconsole: the hostsys witness FAILED -- refusing to use this build"
    "$WITNESS" 2>&1 | grep -E 'FAIL'
    exit 1; }

echo "$BIN"
