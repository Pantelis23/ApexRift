#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the UFS write window (boards/begonia/ufs.kr).
#
# THE WINDOW IS THE LAST GUARD BEFORE AN ARBITRARY WRITE TO THE OWNER'S PHONE,
# and in normal operation it refuses nothing -- every write the block layer
# issues is in range. So a guard that always returned 1 would be invisible.
# `ufs wincheck` interrogates it with pure logic and no I/O; this file proves
# that check can fail.
#
# `ufs wincheck` itself writes nothing. THE REST OF THE RUN IS NOT HARMLESS: each case
# flashes the boot partition, and a kernel with a guard removed then boots, mounts the
# owner's volume and writes its log. APEX_HANDSET=1 APEX_FLASH=1, and only with the owner's word.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" flash || exit 5
cd "$DIR" || exit 1
F=boards/begonia/ufs.kr
cp "$F" /tmp/ufs.orig
trap 'cp /tmp/ufs.orig "$F"' EXIT
KRCON="$(tools/build-krconsole.sh)" || exit 1
KILLED=0; SURV=0; FAIL=0

run() {
    local name="$1" old="$2" expect="$3"   # expect: kill | survive
    cp /tmp/ufs.orig "$F"
    python3 - "$F" "$old" <<'PY'
import io,sys
p,old=sys.argv[1],sys.argv[2]
s=io.open(p,encoding='utf-8').read()
assert s.count(old)==1, "pattern not unique: "+old
io.open(p,'w',encoding='utf-8').write(s.replace(old,"    // MUTANT",1))
PY
    [ $? -eq 0 ] || { echo "  $name: patch failed"; FAIL=$((FAIL+1)); return; }
    tools/begonia-cycle.sh >/tmp/mw-cycle.txt 2>&1 || { echo "  $name: cycle failed"; FAIL=$((FAIL+1)); return; }
    "$KRCON" 45 /tmp/mw.txt --cmd '\r\r\rufs wincheck\r' --delay 9 >/dev/null 2>&1
    local outcome detail
    if grep -q 'write-window cases correct 10' /tmp/mw.txt; then
        outcome=survive; detail="wincheck still says 10/10"; SURV=$((SURV+1))
    else
        outcome=kill; detail="$(grep -o 'write-window cases correct [0-9]*' /tmp/mw.txt | head -1)"; KILLED=$((KILLED+1))
    fi
    if [ "$outcome" = "$expect" ]; then
        echo "  $name: $outcome as expected ($detail)"
    else
        echo "  $name: $outcome -- EXPECTED $expect ($detail)"
        FAIL=$((FAIL+1))
    fi
}

echo "=== baseline (the unmutated build must answer 10/10) ==="
cp /tmp/ufs.orig "$F"
tools/begonia-cycle.sh >/tmp/mw-cycle.txt 2>&1 \
    || { echo "  baseline: FAIL (flash cycle failed)"; exit 1; }
"$KRCON" 45 /tmp/mw.txt --cmd '\r\r\rufs wincheck\r' --delay 9 >/dev/null 2>&1
if grep -q 'write-window cases correct 10' /tmp/mw.txt; then echo "  baseline: PASS"
else
    echo "  baseline: FAIL ($(grep -o 'write-window cases correct [0-9]*' /tmp/mw.txt | head -1)) -- fix that before mutating"
    exit 1
fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline has gone stale
# prints a wall of kills that mean nothing, which is how a broken expectation
# survives for commits at a time. The hard gate runs every campaign this far and
# no further, so that is caught in minutes instead of whenever someone next sits
# through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# M1 is the one guard wincheck can see fail: deleting the length bound admits a
# write that runs off the end of the window, and a case catches it.
run M1_length_bound   '    if blocks > ufs_win_count - off { return 0 }' kill
# M2 and M3 are the deliberately redundant guards ufs_write_allowed documents in
# place: deleting either changes NO answer, because `off >= ufs_win_count`
# already catches count==0 (off >= 0) and lba < ufs_win_first (the unsigned
# subtraction underflows to ~2^64). They are EQUIVALENT mutants -- no wincheck
# case can distinguish them -- so they MUST survive. A kill here would mean that
# redundancy no longer holds and the code comment has gone stale; that is worth
# a red row, which is why they stay in the campaign as expected survivors.
run M2_empty_window   '    if ufs_win_count == 0 { return 0 }' survive
run M3_lower_bound    '    if lba < ufs_win_first { return 0 }' survive

cp /tmp/ufs.orig "$F"
echo "=== reflashing the unmutated build ==="
tools/begonia-cycle.sh >/tmp/mw-cycle.txt 2>&1 || echo "  REFLASH FAILED -- the phone still has a mutant"
echo "=== $KILLED killed / $SURV survived / $FAIL unexpected ==="
[ "$FAIL" -eq 0 ]
