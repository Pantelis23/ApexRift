#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Does `poweroff` leave the handset off, and out of the host's /dev?
#
# THIS SCRIPT LEAVES THE PHONE OFF WHEN IT PASSES. That is the point of it, and
# it is why it is in no gate and is not run routinely: bringing the handset back
# afterwards needs a press of its power button, and nothing on this side can do
# it -- a handset in the charge state has no console and no USB, and LK only
# stops in fastboot if the RTC bit was set from a console that by then does not
# exist. Run it when the power path itself changed, and say so first.
#
# tools/mutate_poweroff.sh is the campaign that proves these assertions are not
# vacuous. Same rule, and about twenty minutes.
#
# TWO EARLIER VERSIONS OF THIS FILE GOT THE ASSERTION BACKWARDS IN OPPOSITE
# DIRECTIONS. The first required the USB device to re-enumerate and a fresh boot
# log to come back, and called that proof of a power-off -- those are exactly
# what a REBOOT produces, so its passing condition was the symptom of the bug.
# The second refused to certify anything, because nothing tried could tell a
# power-off from a reset with a cable attached.
#
# WHAT SETTLED IT was not a better guess at which register records the answer,
# but `pmicdump`: the whole PMIC space after each of ten restarts, seven reboots
# against three power-offs. Four registers separate the two groups with no
# exception, and two of them name themselves in mainline as the monitors for RF
# rails -- state a SoC reset leaves alone and only a re-run of the PMIC's own
# start-up sequence clears. LK's `fastboot oem poweroff` lands on the same
# values. See docs/PHONE.md.
#
# So the rails do drop, and the cable powers the board straight back up, because
# MediaTek's design notice for this PMIC lists charger insertion as a power-on
# condition with no software override. What ApexRift declines is not the wake --
# it cannot -- but BECOMING A SYSTEM: a boot that finds the RTC stay-off request
# set never initialises the framebuffer and never enumerates USB. The observable
# this script asserts is therefore the one the operator cares about: after
# `poweroff`, the handset does not come back into /dev.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" talk || exit 5
cd "$DIR" || exit 1
KRCON="$(tools/build-krconsole.sh)" || exit 1
[ -e /dev/apexrift ] || { echo "  no console before the test"; exit 1; }
echo "  console before: $(readlink -f /dev/apexrift)"

"$KRCON" 20 /tmp/pwroff-check.txt --cmd $'\025\rpoweroff\r' --delay 4 >/dev/null 2>&1

if grep -a -q "POWER-OFF FAILED" /tmp/pwroff-check.txt; then
    echo "  FAIL: the PMIC refused -- the machine never stopped:"
    grep -a -A4 "POWER-OFF FAILED" /tmp/pwroff-check.txt | sed 's/^/    /'
    exit 1
fi
grep -a -q "powering off through the PMIC" /tmp/pwroff-check.txt \
    || { echo "  FAIL: the command never ran"; exit 1; }

# THE STAY-OFF MARK IS PART OF THE CONTRACT, NOT DECORATION. Without it the
# rails still drop and the board still comes back as a full system, so a run in
# which the mark failed and the phone stayed away would be passing by luck.
if grep -a -q "WARNING: the RTC stay-off bit could not be set" /tmp/pwroff-check.txt; then
    echo "  FAIL: the RTC stay-off bit was refused -- the wake will boot a system"
    exit 1
fi
grep -a -q "stay-off marked in RTC_SPAR1" /tmp/pwroff-check.txt \
    || { echo "  FAIL: no stay-off mark reported"; exit 1; }
echo "  the machine stopped, with the stay-off request marked"

# LONG ENOUGH TO COVER THE WAKE AND THE BOOT BEHIND IT. The charger's power-on
# lands about 13 s after the rails drop and LK takes another 10 before anything
# of ours runs, so a window that stopped at 30 s would pass on a handset that
# was merely slow to come back.
T0=$(date +%s)
for _ in $(seq 1 40); do
    sleep 3
    [ -e /dev/apexrift ] && break
done

if [ ! -e /dev/apexrift ]; then
    echo "  the handset did not return to /dev within $(( $(date +%s) - T0 ))s"
    echo "  RESULT: off. Press the phone's power button to bring it back."
    exit 0
fi

echo "  it came back after $(( $(date +%s) - T0 ))s as $(readlink -f /dev/apexrift)"
echo
echo "  RESULT: FAIL -- the handset is a live system in /dev again."
echo "  The power-off itself is not in doubt; what failed is the charge state."
echo "  Check \`offflag\`: a retry count at the cap means the boot gave up and"
echo "  came up normally, which is the safety net doing its job and points at"
echo "  the power-key bit in TOPSTATUS rather than at the power-off."
exit 1
