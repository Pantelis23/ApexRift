#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# How often does a hot swap wedge, and under what conditions?
#
# WHY THIS EXISTS. The mute swap was recorded for two years as an intermittent
# failure and then for two days as a deterministic function of the image's code
# size. Both readings came from swapping by hand and remembering the outcome.
# On 2026-09-24 ten swaps at ONE filesz -- code held identical, only the build
# stamp moving -- came out two wedged and eight clean, which no image property
# can produce and no informal tally was ever going to establish.
#
# So the tally is mechanical. Each round rebuilds (the stamp changes, filesz
# does not), swaps, records the outcome and reads the USB counters back. The
# rate is the output, not an anecdote.
#
# Usage: APEX_HANDSET=1 tools/begonia-swapstress.sh [-n rounds] [--radio]
#
#   --radio  bring the connsys radio up before each swap. Both wedges seen so
#            far had it up and all eight cleans had it down, and WPDMA's rings
#            share a 2 MiB Device-nGnRE block with MTU3's GPD ring -- a motive,
#            not a conviction. This is how it gets tested rather than argued.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" talk || exit 5
cd "$DIR" || exit 1
N=10
RADIO=0
while [ $# -gt 0 ]; do
    case "$1" in
        -n) N="$2"; shift 2 ;;
        --radio) RADIO=1; shift ;;
        *) echo "unknown option $1"; exit 1 ;;
    esac
done
KRCON="$(tools/build-krconsole.sh)" || { echo "[stress] krconsole build failed"; exit 1; }
say() { echo "[stress] $*"; }
# One console round trip. ^U first, the same way begonia-swap.sh does it, so a
# half-typed line left by anything else does not prefix the command.
# krconsole's SECOND ARGUMENT IS THE OUTPUT FILE, not a stream to discard.
# Passing /dev/null there sent the reply to /dev/null and returned nothing, so
# the first twelve rounds recorded their outcome and an empty counter column.
RUNOUT="$(mktemp)"
trap 'rm -f "$RUNOUT"' EXIT
run() { "$KRCON" "$1" "$RUNOUT" --cmd $'\025\r'"$2"$'\r' >/dev/null 2>&1; tr -d '\r' < "$RUNOUT"; }

CLEAN=0; WEDGED=0; OTHER=0
say "$N rounds, radio $([ "$RADIO" = 1 ] && echo up || echo down)"
for i in $(seq 1 "$N"); do
    ./tools/build-begonia-boot.sh >/dev/null 2>&1 || { say "round $i: BUILD FAILED"; exit 1; }
    FS=$(grep -oP 'filesz=\K[0-9]+' <(./tools/build-begonia-boot.sh 2>&1) | head -1)
    if [ "$RADIO" = 1 ]; then
        while read -r c; do run 12 "$c" >/dev/null; done <<'PRE'
wifi on
vendor mount
fw ram
fw emi
consys up
btif btup
btif func 3
fw dl
fw cmd 0 set
fw cmd 2 set 12
fw bss
PRE
    fi
    timeout 400 ./tools/begonia-swap.sh --no-build > "/tmp/swapstress-$i.log" 2>&1
    rc=$?
    # THE COUNTERS AFTER, NOT JUST THE OUTCOME. A clean swap whose txrekick is
    # non-zero is a swap that wedged and recovered -- which is the whole point
    # of the recovery in mtu3_bulk_service and is invisible in the exit code.
    D=$(run 8 "diag" | tr -d '\r' | grep -aE "^(txstuck|txrekick|txcsrlive) " | tr '\n' ' ')
    case "$rc" in
        0) CLEAN=$((CLEAN+1));  printf '  round %2d  filesz %s  CLEAN   %s\n' "$i" "$FS" "$D" ;;
        6) WEDGED=$((WEDGED+1)); printf '  round %2d  filesz %s  WEDGED  %s\n' "$i" "$FS" "$D" ;;
        *) OTHER=$((OTHER+1));  printf '  round %2d  filesz %s  rc=%s (see /tmp/swapstress-%s.log)\n' "$i" "$FS" "$rc" "$i" ;;
    esac
done
say "$CLEAN clean / $WEDGED wedged / $OTHER other, out of $N"
