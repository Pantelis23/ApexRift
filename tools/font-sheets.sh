#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/font-sheets.sh -- regenerate std/font_data_{16,24,32}.kr from the strokes and write
# the six specimen sheets of the style sample (SPEC 6.6) to <tree>/build/font/, then print
# their six absolute paths.
#
#     tools/font-sheets.sh            (no argument)
#     KRC=<path to krc2> tools/font-sheets.sh
#
# THIS EDITS THE TREE (std/font_data_*): never run it while a gate of this worktree runs.
# It resolves its tree from its own location (the mutate_hostsys.sh shape), so a copy of
# the script under some other directory runs against that copy.
#
# Refusals are one line on stderr, `font-sheets.sh: E<code> <NAME>: <detail>`, no suffix;
# usage (464) prints the usage text after it and exits 2, every other code exits 1. The
# codes are the Host tools block of docs/ERRORS.md. Passing fontgen's or fontspec's own
# exit status through is deliberately codeless (propagation does not allocate a code). The one
# failure of its own that is not a refusal above, build/font (and the scratch directory inside
# it) that cannot be created, is 463: the registry's "a specimen PNG cannot be created, the
# output directory missing included". There is no mktemp: the tools are built in
# build/font/.work.<pid>, so there is one mkdir and one failure.
E_SHEETS_USAGE=464
E_SHEETS_COVERAGE=465
E_SHEETS_COMPILE=466
E_TOOL_NO_KRC=467
E_FONTSPEC_PNG_WRITE=463
set -u

DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"

refuse () {  # refuse <code> <NAME> <detail> <exit>
    printf 'font-sheets.sh: E%s %s: %s\n' "$1" "$2" "$3" >&2
    exit "$4"
}

if [ $# -ne 0 ]; then
    printf 'font-sheets.sh: E%s E_SHEETS_USAGE: takes no argument, got %s\n' "$E_SHEETS_USAGE" "$#" >&2
    echo 'usage: tools/font-sheets.sh   (KRC=<krc2> to choose the compiler)' >&2
    exit 2
fi
if [ ! -f "$KRC" ] || [ ! -x "$KRC" ]; then
    refuse "$E_TOOL_NO_KRC" E_TOOL_NO_KRC "KRC=$KRC is not an executable file" 1
fi
NCOV="$(grep -cE '^coverage: (partial|complete)$' "$DIR/docs/FONT.md" 2>/dev/null)"
if [ "$NCOV" != 1 ]; then
    refuse "$E_SHEETS_COVERAGE" E_SHEETS_COVERAGE "docs/FONT.md has ${NCOV:-0} lines matching '^coverage: (partial|complete)\$', want exactly 1" 1
fi
PART=()
grep -qx 'coverage: partial' "$DIR/docs/FONT.md" && PART=(--partial)

WORK="$DIR/build/font/.work.$$"
if ! mkdir -p "$WORK"; then
    refuse "$E_FONTSPEC_PNG_WRITE" E_FONTSPEC_PNG_WRITE "cannot create $DIR/build/font" 1
fi
trap 'rm -rf "$WORK"' EXIT
KFLAGS=(--asm-strict --arch=x86_64 --target=linux --emit=elfexe)

build () {  # build <tools/x.kr> <out>
    if ! "$KRC" "${KFLAGS[@]}" "$DIR/$1" -o "$2" >"$WORK/krc.txt" 2>&1; then
        cat "$WORK/krc.txt" >&2
        refuse "$E_SHEETS_COMPILE" E_SHEETS_COMPILE "krc refused $1" 1
    fi
}

build tools/fontgen.kr "$WORK/fontgen"
"$WORK/fontgen" "$DIR/tools/fonts/apexsans.strokes" "$DIR/std" "${PART[@]}" || exit $?
build tools/fontspec.kr "$WORK/fontspec"
"$WORK/fontspec" "$DIR/build/font" || exit $?
for n in 16 24 32; do
    for k in grid text; do
        echo "$DIR/build/font/specimen_${n}_${k}.png"
    done
done
