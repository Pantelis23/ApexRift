#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for boards/begonia/blockdev_ufs.kr.
#
# THE ASSERTIONS THIS KILLS ARE THE ONES GUARDING THE OWNER'S STORAGE, and they
# are all NEGATIVE assertions -- "this was refused". A negative assertion passes
# for free if the thing it names never happens for an unrelated reason, which is
# the entire failure mode this file exists to rule out. Each mutant below breaks
# exactly one guard and the run must show the refusal TURNING INTO something
# else; a mutant that still prints the refusal is a mutant that survived, and
# means the observation was measuring nothing.
#
# Each round is a full build + fastboot flash + console read on the handset,
# about ninety seconds. There is no way to shorten it: the guards are about
# where a read lands on a real device, and QEMU has no UFS controller.
#
# NOT SAFE ON A PHONE WITH DATA ON IT. This said "SAFE TO RUN" because ufs.kr had no
# write opcode. It has had WRITE(10) since cb9c106 (2026-08-31), and the claim stayed.
# On 2026-12-14 mutant M2, which opens the write latch, let `ufs mount`'s own probe write a
# zeroed block over the ArFS superblock. It also flashes the boot
# partition five times, three of them with a guard removed: APEX_HANDSET=1 APEX_FLASH=1, and only
# with the owner's word.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" flash || exit 5
cd "$DIR" || exit 1
# M2 opens the write latch, so it is only tried on a tree whose `ufs mount` probe asks the latch
# first. Without that (commit a6e112d) M2 zeroes the superblock of the volume, as on 2026-12-14.
grep -q 'the write latch is OPEN on a read-only mount' boards/begonia/begonia.kr || {
    echo "REFUSED: this tree lacks a6e112d, so mutant M2 would destroy the phone's volume" >&2; exit 5; }
F=boards/begonia/blockdev_ufs.kr
BK=/tmp/blockdev_ufs.orig
cp "$F" "$BK"
restore() { cp "$BK" "$F"; }
trap restore EXIT

KRCON="$(tools/build-krconsole.sh)" || exit 1
KILLED=0; SURVIVED=0

run_case() {
    local name="$1" expect="$2" forbid="$3"
    tools/begonia-cycle.sh >/tmp/mut-cycle.txt 2>&1 || {
        echo "  $name: CYCLE FAILED"; SURVIVED=$((SURVIVED+1)); return; }
    "$KRCON" 45 /tmp/mut-out.txt --cmd '\rufs mount\r' --delay 4 >/dev/null 2>&1
    if grep -q "$forbid" /tmp/mut-out.txt; then
        echo "  $name: SURVIVED -- still printed '$forbid'"
        SURVIVED=$((SURVIVED+1))
    elif grep -q "$expect" /tmp/mut-out.txt; then
        echo "  $name: killed (became '$expect')"
        KILLED=$((KILLED+1))
    else
        echo "  $name: killed (refusal gone; neither pattern)"
        sed -n '/block layer\|mount failed/,$p' /tmp/mut-out.txt | head -12 | sed 's/^/      /'
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline ==="
restore
tools/begonia-cycle.sh >/tmp/mut-cycle.txt 2>&1
"$KRCON" 45 /tmp/mut-base.txt --cmd '\rufs mount\r' --delay 4 >/dev/null 2>&1
sed -n '/block layer/,$p' /tmp/mut-base.txt | head -12 | sed 's/^/  /'
# THESE WERE WARNINGS AND A WARNING CANNOT FAIL A GATE. Both refusals are the
# thing every mutant below is measured against, so a baseline missing one makes
# the whole campaign meaningless -- exactly the stale expectation the hard gate
# is looking for. They stop the run now.
grep -q 'refused with error 1$' /tmp/mut-base.txt \
    || { echo "  baseline: FAIL -- range refusal not seen"; exit 1; }
grep -q 'refused with error 254' /tmp/mut-base.txt \
    || { echo "  baseline: FAIL -- write-latch refusal not seen"; exit 1; }
echo "  baseline: PASS"

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline has gone stale
# prints a wall of kills that mean nothing, which is how a broken expectation
# survives for commits at a time. The hard gate runs every campaign this far and
# no further, so that is caught in minutes instead of whenever someone next sits
# through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0


# M1 -- the bound. One past the end must stop being refused.
echo "=== M1: drop the upper bound in bdufs_lba ==="
restore
sed -i 's|^    if n >= bdufs_count { return 0 }$|    if n >= bdufs_count + 4096 { return 0 }|' "$F"
grep -q 'bdufs_count + 4096' "$F" || { echo "  M1 did not apply"; exit 2; }
run_case M1 'read of block n (one past the end) 1' 'refused with error 1$'

# M2 -- the write latch. With it open `ufs mount` must say so. Its own probe
# no longer writes then (begonia.kr), so the latch line is what catches this mutant.
echo "=== M2: open the write latch in bdufs_init ==="
restore
sed -i 's|^    bdufs_rw    = 0$|    bdufs_rw    = 1|' "$F"
grep -q 'bdufs_rw    = 1' "$F" || { echo "  M2 did not apply"; exit 2; }
run_case M2 'the write latch is OPEN' 'refused with error 254'

# M3 -- the partition. Confinement must actually come from the GPT lookup.
echo '=== M3: confine to cache instead of userdata ==='
restore
sed -i 's|ufs_gpt_find("userdata")|ufs_gpt_find("cache")|' "$F"
grep -q 'ufs_gpt_find("cache")' "$F" || { echo "  M3 did not apply"; exit 2; }
run_case M3 'absolute LBA of block 0 1546240' 'absolute LBA of block 0 1910784'

# PUT THE REAL BUILD BACK ON THE HANDSET. Restoring the source is not enough:
# the last mutant is still flashed, and leaving the phone running a build whose
# block layer is aimed at a partition nobody chose is exactly the kind of state
# that gets forgotten and then trusted.
restore
echo "=== reflashing the unmutated build ==="
tools/begonia-cycle.sh >/tmp/mut-cycle.txt 2>&1 || echo "  REFLASH FAILED -- the phone still has a mutant"
echo "=== $KILLED killed / $SURVIVED survived ==="
[ "$SURVIVED" -eq 0 ]
