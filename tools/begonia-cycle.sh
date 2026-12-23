#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build, flash and come back up -- with no human touching the handset.
#
# THIS ONLY WORKS BECAUSE `fastboot` EXISTS ON THE CONSOLE. Before that command,
# every iteration cost somebody holding volume-down and power, which is why the
# phone work moved in single flashes with long gaps. The console marks the
# PMIC's RTC fast-boot bit and resets; LK reads it and stops in the bootloader.
#
# Falls back to asking only if the phone is neither booted nor already in
# fastboot -- that is the one state this cannot get itself out of.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" flash || exit 5
cd "$DIR" || exit 1

in_fastboot() { [ -n "$(timeout 8 fastboot devices 2>/dev/null)" ]; }
console_up()  { [ -e /dev/apexrift ]; }

# The console reader is tools/krconsole.kr, compiled from KernRift source. The
# build is cached and the syscall-ABI check is not; see tools/build-krconsole.sh.
KRCON="$(tools/build-krconsole.sh)" || { echo "[cycle] krconsole build failed"; exit 1; }

echo "[cycle] building"
./tools/build-begonia-boot.sh >/tmp/cycle-build.txt 2>&1 || {
    echo "[cycle] BUILD FAILED"; tail -20 /tmp/cycle-build.txt; exit 1; }
grep -m1 'boot image:' /tmp/cycle-build.txt

if ! in_fastboot; then
    if console_up; then
        # DISARM BEFORE FLASHING, OR THIS SCRIPT LIES ABOUT WHAT IT DID.
        #
        # `kstage arm` makes the handset boot the image on its own storage: the
        # flashed kernel comes up, reads staged.arm, and jumps into the staged
        # image instead. So after an armed flash the phone is running something
        # this script did not write, while reporting "up after Ns" -- and every
        # campaign that flashes and then checks what is running fails for a
        # reason nowhere near the thing it was testing. mutate_shsplit and
        # mutate_ufs_window both reported "CYCLE FAILED" on 2026-09-07 with the
        # phone armed.
        #
        # Unconditional and harmless when nothing is armed: `kstage disarm`
        # clears the PMIC arm bit first and says so, then removes staged.arm if
        # a volume is mounted. It does NOT delete staged.img, so re-arming is
        # one word and nothing staged is lost.
        echo "[cycle] disarming any staged image first"
        "$KRCON" 20 /tmp/cycle-disarm.txt --cmd $'\025\rkstage disarm\r' --delay 3 >/dev/null 2>&1
        echo "[cycle] asking the phone to reboot into fastboot"
        # ^U FIRST, BECAUSE THIS CANNOT ASSUME THE PROMPT IS EMPTY. Whatever
        # the last session left half-typed is still on the line, and `fastboot`
        # appended to it is one unknown command -- which is how a flash cycle
        # ends up needing hands. Discarding the line costs one byte and makes
        # the request independent of what came before it.
        "$KRCON" 25 /tmp/cycle-fb.txt --cmd $'\025\rfastboot\r' --delay 3 >/dev/null 2>&1
    else
        echo "[cycle] phone is neither booted nor in fastboot -- needs hands"; exit 2
    fi
    for _ in $(seq 1 20); do sleep 5; in_fastboot && break; done
fi

in_fastboot || { echo "[cycle] never reached fastboot"; exit 3; }
echo "[cycle] flashing"
timeout 120 fastboot flash boot build-phone/boot_apexrift_begonia.img 2>&1 | grep -E 'OKAY|FAILED' | tail -2
timeout 60 fastboot reboot >/dev/null 2>&1

echo "[cycle] waiting for the console"
UP=0
for i in $(seq 1 20); do sleep 8; console_up && { echo "[cycle] up after $((i*8))s"; UP=1; break; }; done
[ "$UP" = 1 ] || { echo "[cycle] console never appeared"; exit 4; }

# AND THEN CHECK WHAT ACTUALLY BOOTED, which this script did not do for months.
#
# console_up() only asks whether /dev/apexrift EXISTS. A flash that lands, boots
# and is immediately handed off to some OTHER image satisfies that perfectly and
# was reported as success -- so `[cycle] up after 16s` meant "a device
# enumerated", never "the kernel you flashed is running".
#
# THAT IS NOT HYPOTHETICAL AND IT COST MOST OF A DAY. On 2026-09-24 the handset
# had a staged image armed in the PMIC's RTC bit, which survives a power cycle.
# The disarm above is sent OVER THE CONSOLE, and the console was dead -- so it
# never landed, every boot ran kstage_autoboot and jumped into a stale staged
# image, and six consecutive flashes of six different kernels all reported
# success while the same old build kept running. Every conclusion drawn from
# those flashes was drawn about a kernel that never executed.
#
# The build id is already known ($WANT-style, from the image just sent), so the
# check costs one console round trip and turns a silent lie into a named
# failure. If the console cannot answer, say THAT rather than claiming success.
# THE BUILD SCRIPT ALREADY PRINTS IT ("build id: ..."), so read that rather
# than digging the stamp back out of the image with `strings` -- one fewer tool
# to be installed and one fewer pattern to drift.
WANT="$(sed -n 's/^build id: *//p' /tmp/cycle-build.txt | tail -1)"
if [ -z "$WANT" ]; then
    echo "[cycle] flashed, but this script could not read the build id it sent -- not verified"
    exit 0
fi
# SECONDS FIRST, like every other call in this file. The first version of this
# check passed the device path in that slot -- the same mistake that produced a
# day of "0 bytes" readings -- so the verification it added could never succeed.
# krconsole now refuses that form outright, which is how this was caught.
# RETRIED, BECAUSE THE HANDSET MAY BE TALKING TO ITSELF. `wifi auto` fires a
# few seconds after the prompt when net.cfg exists and holds the console for
# the twenty seconds it takes to download firmware and associate -- straight
# through the window this check used to use. The first version reported
# FLASHED BUT UNVERIFIED on a flash that had landed perfectly, which is a false
# alarm in the one place that exists to stop false confidence.
#
# Four tries at eight seconds covers the whole bring-up. A handset that is
# genuinely mute still fails, just later.
GOT=""
for _v in 1 2 3 4; do
    "$KRCON" 8 /tmp/cycle-ver.txt --cmd $'\025\rversion\r' --delay 2 >/dev/null 2>&1
    GOT="$(tr -d '\r' < /tmp/cycle-ver.txt 2>/dev/null | sed -n 's/^build //p' | tail -1)"
    [ -n "$GOT" ] && break
done
if [ -z "$GOT" ]; then
    echo "[cycle] FLASHED BUT UNVERIFIED: the console did not answer \`version\`."
    echo "[cycle]   The image was written; what is running is unknown. If the handset"
    echo "[cycle]   has a staged image armed, the disarm above went down the same dead"
    echo "[cycle]   console and did nothing -- type \`kstage disarm\` on the panel."
    exit 5
fi
if [ "$GOT" != "$WANT" ]; then
    echo "[cycle] FLASHED BUT NOT RUNNING: sent $WANT, the handset reports $GOT."
    echo "[cycle]   Something handed the boot to another image. The usual cause is an"
    echo "[cycle]   armed staged image (\`kstage disarm\`) or a known-good slot the"
    echo "[cycle]   chooser preferred (\`good\`); both survive a power cycle."
    exit 6
fi
echo "[cycle] verified: running $GOT"
exit 0
