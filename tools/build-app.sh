#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/build-app.sh -- build a UI app (SPEC 7.1): concatenate apps/<name>.kr with the toolkit
# and the trap file of the target architecture, and compile the result to an ARX container.
#
#     tools/build-app.sh <name> <x86_64|arm64>      -> build-app/<name>_<arch>.arx
#     KRC=<path to krc2> tools/build-app.sh hello x86_64
#
# THE CONCATENATION ORDER IS FIXED AND PINNED (test.sh S-CONCAT reads the list below):
#     apps/<name>.kr  std/ui.kr  std/font_aa.kr  std/font_data_16.kr  std/font_data_24.kr
#     std/font_data_32.kr  std/fb.kr  std/color.kr  std/font.kr  std/widget.kr
#     std/ui_trap_<x86|a64>.kr
# The app and every file have no imports, so the one source is import-free, and the trap file
# (which defines the entry, `_start`) comes last. It compiles with
# `--asm-strict --arch=<arch> --target=none --emit=arx`.
#
# It resolves its tree from its own location (the font-sheets.sh shape), so a copy of
# the script under some other directory builds that copy. It writes only under build-app/ of
# that tree (the concatenation and krc's log as build-app/.work.<pid>.*, removed on exit).
#
# Refusals are one line on stderr, `build-app.sh: E<code> <NAME>: <detail>`, no suffix. Usage
# (468) prints the usage text after it and exits 2; every other code exits 1. The codes are the
# Host tools block of docs/ERRORS.md. 470 is preceded by krc's own diagnostics. EVERY refusal
# has a code: 469 covers every input the build concatenates (the app and the ten toolkit files),
# 475 a build-app/ that cannot be made or a work file that cannot be written.
E_TOOL_NO_KRC=467
E_APP_USAGE=468
E_APP_NO_SOURCE=469
E_APP_COMPILE=470
E_TOOL_WRITE=475
set -u

DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"

refuse () {  # refuse <code> <NAME> <detail> <exit>
    printf 'build-app.sh: E%s %s: %s\n' "$1" "$2" "$3" >&2
    exit "$4"
}

usage () {  # usage <detail>
    printf 'build-app.sh: E%s E_APP_USAGE: %s\n' "$E_APP_USAGE" "$1" >&2
    echo 'usage: tools/build-app.sh <name> <x86_64|arm64>   (KRC=<krc2> to choose the compiler)' >&2
    exit 2
}

if [ $# -ne 2 ]; then
    usage "takes exactly two arguments, got $#"
fi
NAME="$1"
ARCH="$2"
case "$ARCH" in
    x86_64) TRAP=ui_trap_x86 ;;
    arm64)  TRAP=ui_trap_a64 ;;
    *) usage "the architecture is x86_64 or arm64, got '$ARCH'" ;;
esac
case "$NAME" in
    ""|*/*|.*) usage "the app name is a bare name (apps/<name>.kr), got '$NAME'" ;;
esac
if [ ! -f "$KRC" ] || [ ! -x "$KRC" ]; then
    refuse "$E_TOOL_NO_KRC" E_TOOL_NO_KRC "KRC=$KRC is not an executable file" 1
fi
SRC="$DIR/apps/$NAME.kr"
# every input, checked up front: the app, then the ten files of the fixed order
for IN in "$SRC" "$DIR/std/ui.kr" "$DIR/std/font_aa.kr" "$DIR/std/font_data_16.kr" "$DIR/std/font_data_24.kr" "$DIR/std/font_data_32.kr" "$DIR/std/fb.kr" "$DIR/std/color.kr" "$DIR/std/font.kr" "$DIR/std/widget.kr" "$DIR/std/$TRAP.kr"; do
    if [ ! -f "$IN" ] || [ ! -r "$IN" ]; then
        refuse "$E_APP_NO_SOURCE" E_APP_NO_SOURCE "${IN#"$DIR"/} does not exist or cannot be read" 1
    fi
done

OUT="$DIR/build-app"
if ! mkdir -p "$OUT"; then
    refuse "$E_TOOL_WRITE" E_TOOL_WRITE "cannot create $OUT" 1
fi
WORKKR="$OUT/.work.$$.kr"
WORKLOG="$OUT/.work.$$.log"
cleanup () { rm -f "$WORKKR" "$WORKLOG"; }
trap cleanup EXIT

if ! cat "$SRC" "$DIR/std/ui.kr" "$DIR/std/font_aa.kr" "$DIR/std/font_data_16.kr" "$DIR/std/font_data_24.kr" "$DIR/std/font_data_32.kr" "$DIR/std/fb.kr" "$DIR/std/color.kr" "$DIR/std/font.kr" "$DIR/std/widget.kr" "$DIR/std/$TRAP.kr" > "$WORKKR" 2>/dev/null; then
    refuse "$E_TOOL_WRITE" E_TOOL_WRITE "cannot write $WORKKR" 1
fi

if ! "$KRC" --asm-strict --arch="$ARCH" --target=none --emit=arx "$WORKKR" -o "$OUT/${NAME}_$ARCH.arx" >"$WORKLOG" 2>&1; then
    cat "$WORKLOG" >&2
    refuse "$E_APP_COMPILE" E_APP_COMPILE "krc refused apps/$NAME.kr" 1
fi
echo "$OUT/${NAME}_$ARCH.arx"
