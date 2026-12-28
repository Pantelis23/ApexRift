#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build tools/krconsole.kr into build-tools/krconsole, and verify the two bets
# it makes about krc's codegen before handing it over.
#
# REBUILT ON EVERY CALL (since 2026-12-28; it used to be by mtime), because the
# file already at build-tools/krconsole is never trusted -- see below. A compile
# is well under a second, and every caller is about to spend far longer on the
# phone. The ABI witness runs on every invocation too.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
OUTDIR="$DIR/build-tools"
BIN="$OUTDIR/krconsole"
mkdir -p "$OUTDIR"

# BUILT EVERY TIME, AND ONLY WHAT WAS JUST BUILT IS EVER RUN (2026-12-28).
# The tool refuses with exit 5 unless APEX_HANDSET is exactly 1, and a build is
# handed out only after it is seen to refuse. This script never executes a file
# it found at $BIN: that file may come from an uncommitted tree, another
# checkout or machine, or anywhere, and running it would be an unguarded run of
# an unknown console tool. So the source is compiled to a fresh file beside it
# on every call (the witness below is compiled on every call already; this is
# one more compile), and THAT file is asked, with no arguments, APEX_HANDSET
# removed and APEX_NO_HANDSET=1 set as a second stop: a tool built from this
# tree's source answers with the APEX_NO_HANDSET refusal before it reads an
# argument. Under `timeout 10`, so a probe that hangs cannot hang every phone
# script. Only a build that answers exactly that replaces $BIN. A build that
# does not refuse is deleted, and so is $BIN, and the script exits 1; a compile
# that fails exits 1 having run nothing.
NEW="$BIN.new.$$"
trap 'rm -f "$NEW"' EXIT
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/tools/krconsole.kr" -o "$NEW" >/dev/null 2>&1 || {
    echo "krconsole: BUILD FAILED"
    "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
        "$DIR/tools/krconsole.kr" -o "$NEW" 2>&1 | grep -E 'error' | head -10
    exit 1; }
chmod +x "$NEW"
kc_rc=0
kc_out="$(env -u APEX_HANDSET APEX_NO_HANDSET=1 timeout 10 "$NEW" 2>&1)" || kc_rc=$?
if [ "$kc_rc" != 5 ] || [ "$kc_out" != "REFUSED: krconsole reaches the phone, and APEX_NO_HANDSET is set" ]; then
    rm -f "$NEW" "$BIN"
    echo "krconsole: this build does not refuse without APEX_HANDSET=1 -- refusing to use it"
    exit 1
fi
mv -f "$NEW" "$BIN"

# THE WITNESS IS NOT OPTIONAL AND NOT CACHED. hostsys.kr's syscall numbers are
# constants, and a wrong one is a perfectly formed syscall that no static check
# can see -- syscall 17 instead of 16 compiles and runs. So the layer is
# EXERCISED before it is used: bytes read back matching bytes written, ENOTTY
# from an ioctl on a regular file, and h_tty_raw run against a real /dev/ptmx
# with every flag read back. A build that cannot pass that must not be used.
#
# It costs a compile, like the tool, and is rebuilt unconditionally, like the
# tool. It takes a second and it is the only thing standing between a wrong
# constant and a tool that quietly reads the wrong device.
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
