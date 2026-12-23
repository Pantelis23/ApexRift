# SPDX-License-Identifier: GPL-3.0-only
# tools/handset_guard.sh -- sourced by every script that can reach the phone.
#
#     . "$DIR/tools/handset_guard.sh" talk   || exit 5   # types at the console, or swaps a kernel
#     . "$DIR/tools/handset_guard.sh" mutant || exit 5   # swaps in kernels that are broken on purpose
#     . "$DIR/tools/handset_guard.sh" flash  || exit 5   # writes the boot partition
#
# The `|| exit 5` is for the day this file is missing: `.` then only fails, and the script
# would carry on unguarded.
#
# WHY (2026-12-14). Two campaigns were added to a gate that ran with APEX_NO_HANDSET=1. Only
# hardtest.sh read that variable, so they flashed the phone ten times, and one of their
# mutants wiped the superblock of its volume (docs/PHONE.md).
#
#   APEX_NO_HANDSET set (to anything)   every one of these scripts refuses.
#   APEX_FLASH=1                        needed as well for the ones that flash.
#   APEX_MUTANT=1                       needed as well for a campaign that swaps mutants in.
#
# A REBOOT DOES NOT UNDO A SWAP. It brings the flashed kernel back, and nothing else: whatever
# the swapped kernel wrote to the volume stays, and begonia-swap.sh itself writes the image to
# /staged.img on the way. `talk` is for kernels somebody means to run.
#
# IT RUNS BEFORE ANYTHING ELSE, so a refusal costs nothing: no build, no console opened, no
# source file touched. tools/check_handset_guard.py holds every script to that. Exit 5.
case "${1:-}" in
    talk|mutant|flash) ;;
    *) echo "REFUSED: handset_guard.sh needs 'talk', 'mutant' or 'flash', got '${1:-}'" >&2; exit 5 ;;
esac
if [ -n "${APEX_NO_HANDSET:-}" ]; then
    echo "REFUSED: $(basename "$0") reaches the phone, and APEX_NO_HANDSET is set" >&2; exit 5
fi
if [ "$1" = mutant ] && [ "${APEX_MUTANT:-}" != 1 ]; then
    echo "REFUSED: $(basename "$0") runs mutated kernels on the phone. Set APEX_MUTANT=1 to allow it" >&2; exit 5
fi
if [ "$1" = flash ] && [ "${APEX_FLASH:-}" != 1 ]; then
    echo "REFUSED: $(basename "$0") flashes the phone's boot partition. Set APEX_FLASH=1 to allow it" >&2; exit 5
fi
