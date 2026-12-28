# SPDX-License-Identifier: GPL-3.0-only
# tools/handset_guard.sh -- sourced by every script that can reach the phone.
#
#     . "$DIR/tools/handset_guard.sh" talk   || exit 5   # types at the console, or swaps a kernel
#     . "$DIR/tools/handset_guard.sh" mutant || exit 5   # swaps in kernels that are broken on purpose
#     . "$DIR/tools/handset_guard.sh" flash  || exit 5   # writes the boot partition
#
# A person runs them as   APEX_HANDSET=1 tools/begonia-swap.sh
#                         APEX_HANDSET=1 APEX_FLASH=1 tools/begonia-cycle.sh
#                         APEX_HANDSET=1 APEX_MUTANT=1 tools/mutate_begonia_journal.sh
#
# The `|| exit 5` is for the day this file is missing: `.` then only fails, and the script
# would carry on unguarded.
#
# WHY (2026-12-14). Two campaigns were added to a gate that ran with APEX_NO_HANDSET=1. Only
# hardtest.sh read that variable, so they flashed the phone ten times, and one of their
# mutants wiped the superblock of its volume (docs/PHONE.md).
#
#   APEX_HANDSET=1                      needed by every one of these scripts, whatever it does.
#                                       Exactly `1`: unset, empty, `0` or `yes` all refuse.
#   APEX_NO_HANDSET set (to anything)   every one of these scripts refuses, even with APEX_HANDSET=1.
#   APEX_FLASH=1                        needed as well for the ones that flash.
#   APEX_MUTANT=1                       needed as well for a campaign that swaps mutants in.
#
# DENY BY DEFAULT (user, 2026-12-21: "Require a yes"). Until 2026-12-28 `talk` went through
# unless APEX_NO_HANDSET was set, and tools/check_handset_guard.py was what kept a desktop-only
# gate off the phone. That check reads TEXT; it cannot follow a script name carried in a
# variable, a function argument or a name built at run time, and such routes kept turning up.
# So the run-time default is no: a script that reaches the phone by a route nobody saw is
# still refused here, because nobody typed APEX_HANDSET=1. The scan stays as a second line.
#
# THE CONSOLE TOOL ASKS FOR ITSELF. tools/krconsole.kr makes the same test at the top of main()
# and exits 5, so a script that never sources this file, or a person typing the tool's name,
# meets the same no. hardtest.sh takes the three variables out of its environment and hands
# them back only to the handset campaigns it lists.
#
# WHAT IS STILL OUTSIDE IT. fastboot and adb are system binaries this repo cannot make ask;
# begonia-cycle.sh is the only script that runs fastboot, and it sources this file (flash). A
# session to the phone over WiFi (ARSH) is not guarded either; no script opens one today.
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
if [ "${APEX_HANDSET:-}" != 1 ]; then
    echo "REFUSED: $(basename "$0") reaches the phone. Set APEX_HANDSET=1 to allow it" >&2; exit 5
fi
if [ "$1" = mutant ] && [ "${APEX_MUTANT:-}" != 1 ]; then
    echo "REFUSED: $(basename "$0") runs mutated kernels on the phone. Set APEX_MUTANT=1 to allow it" >&2; exit 5
fi
if [ "$1" = flash ] && [ "${APEX_FLASH:-}" != 1 ]; then
    echo "REFUSED: $(basename "$0") flashes the phone's boot partition. Set APEX_FLASH=1 to allow it" >&2; exit 5
fi
