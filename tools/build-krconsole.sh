#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build tools/krconsole.kr into build-tools/krconsole, and verify the two bets
# it makes about krc's codegen before handing it over.
#
# REBUILT ON EVERY CALL (since 2026-12-28; it used to be by mtime), because the
# file already at build-tools/krconsole is never trusted -- see below. A compile
# is well under a second, and every caller is about to spend far longer on the
# phone. The ABI witness runs on every invocation too.
#
# KRCONSOLE_OUT=<dir> builds into <dir> instead of build-tools/ (the tool, its
# witness and the temporary build all go there; the directory is created).
# GATES SET IT, to a temporary directory: a build empties its output path for
# its whole length (see below), and a gate in the same checkout must never pull
# build-tools/krconsole out from under a phone script that is mid-sequence with
# it. Phone scripts leave it unset and use build-tools/, one at a time.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
OUTDIR="${KRCONSOLE_OUT:-$DIR/build-tools}"
BIN="$OUTDIR/krconsole"
mkdir -p "$OUTDIR"

# BUILT EVERY TIME, AND ONLY WHAT WAS JUST BUILT IS EVER RUN (2026-12-28).
# The tool refuses with exit 5 unless APEX_HANDSET is exactly 1, and a build is
# handed out only after it is seen to refuse. This script never executes a file
# it found at $BIN: that file may come from an uncommitted tree, another
# checkout or machine, or anywhere, and running it would be an unguarded run of
# an unknown console tool. So the source is compiled to a fresh file beside it
# on every call (one more compile; the witness below is compiled every call too)
# and THAT file is asked twice, each under `timeout 10` so a probe that hangs
# cannot hang every phone script:
#   1. with no arguments, APEX_HANDSET removed and APEX_NO_HANDSET=1: the first,
#      safe stop. It must answer with the APEX_NO_HANDSET refusal.
#   2. with NEITHER variable, which is the default no itself: a build whose
#      APEX_HANDSET test was weakened passes probe 1 and fails here. Its
#      arguments point the only device it can open at a path that does not
#      exist: --dev replaces the port outright (the default /dev/apexrift and
#      the /dev/ttyACM0 fallback are consulted only when --dev is absent), the
#      capture goes to /dev/null and --no-log writes no session log. So a build
#      that does let it through fails on that open. It must answer with the
#      "Set APEX_HANDSET=1" refusal.
# A LIMIT, STATED: probe 2 trusts this tree's source to honour --dev. A source
# edited both to break the default no AND to ignore --dev would open the real
# port on probe 2, without the yes; only a probe run with no /dev at all (a
# mount namespace) would close that.
#
# NOTHING IS AT $BIN WHILE THIS SCRIPT RUNS, AND ONLY A FINISHED RUN PUTS
# ANYTHING THERE. $BIN is deleted first, before the compile, and the fresh build
# is moved into place as the very last step, after both probes and the witness.
# So a failed compile, a wrong answer to either probe, a witness that will not
# build or fails -- and a run that is KILLED part way (a power cut, a caller's
# timeout, Ctrl-C) -- all leave nothing at $BIN. $BIN is only ever a build of
# the current source that has just refused and passed the witness, or absent --
# never "the console that worked yesterday" for somebody to type. (A kill can
# leave $NEW behind, the EXIT trap cannot run on SIGKILL; nothing runs $NEW.)
rm -f "$BIN"
NEW="$BIN.new.$$"
trap 'rm -f "$NEW"' EXIT
kc_fail() { echo "krconsole: $1"; exit 1; }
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
    kc_fail "this build does not refuse while APEX_NO_HANDSET is set -- refusing to use it"
fi
kc_rc=0
kc_out="$(env -u APEX_HANDSET -u APEX_NO_HANDSET timeout 10 "$NEW" 1 /dev/null --no-log --dev /nonexistent/kb-probe 2>&1)" || kc_rc=$?
if [ "$kc_rc" != 5 ] || [ "$kc_out" != "REFUSED: krconsole reaches the phone. Set APEX_HANDSET=1 to allow it" ]; then
    kc_fail "this build does not refuse without APEX_HANDSET=1 -- refusing to use it"
fi

# THE WITNESS IS NOT OPTIONAL AND NOT CACHED. hostsys.kr's syscall numbers are
# constants, and a wrong one is a perfectly formed syscall that no static check
# can see -- syscall 17 instead of 16 compiles and runs. So the layer is
# EXERCISED before it is used: bytes read back matching bytes written, ENOTTY
# from an ioctl on a regular file, and h_tty_raw run against a real /dev/ptmx
# with every flag read back. A build that cannot pass that must not be used,
# so it runs BEFORE the build is moved into place.
#
# It costs a compile, like the tool, and is rebuilt unconditionally, like the
# tool. It takes a second and it is the only thing standing between a wrong
# constant and a tool that quietly reads the wrong device.
WITNESS="$OUTDIR/hostsys_witness"
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/tools/hostsys_witness.kr" -o "$WITNESS" >/dev/null 2>&1 \
    || kc_fail "the hostsys witness would not BUILD -- refusing this build"
chmod +x "$WITNESS"
"$WITNESS" >/dev/null 2>&1 || {
    "$WITNESS" 2>&1 | grep -E 'FAIL'
    kc_fail "the hostsys witness FAILED -- refusing to use this build"; }

mv -f "$NEW" "$BIN"
echo "$BIN"
