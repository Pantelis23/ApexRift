#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the handset's power-off and charge state.
#
# WHAT THE CHECK SCRIPT ASSERTS IS EASY TO SATISFY BY ACCIDENT, and this file
# exists because two earlier versions of it did exactly that -- one asserted a
# re-enumeration as proof of a power-off, which is what a REBOOT produces, and
# one asserted nothing at all. So every claim it now makes gets a mutant that
# ought to break that claim and nothing else.
#
# THE MUTANTS ARE ALL HANDS-FREE, WHICH IS THE CONSTRAINT THAT SHAPED THEM. A
# handset in the charge state comes back only when somebody holds its power
# button, so a mutant that reached the charge state would stop the campaign
# dead. Each of these therefore breaks the chain BEFORE the charge state: the
# flag is refused, or never read, or the rails never drop, or the cap forbids
# entry. In every case the board is a live system again within half a minute and
# the next round can flash it.
#
# The unmutated build is the one case that DOES leave the phone off. It is not
# run here; tools/begonia-poweroff-check.sh is that case, and it says so.
# ON DEMAND, NOT ROUTINE, AND NOT IN ANY GATE. Five rounds is five builds, five
# flashes and five real power-offs -- about twenty minutes -- and if a round ever
# does reach the charge state the handset has no console and no USB, so nothing
# on this side can recover it and somebody has to hold its power button. Run it
# when the power path itself changed. Optional arguments select rounds:
#
#     APEX_HANDSET=1 APEX_FLASH=1 tools/mutate_poweroff.sh          # all of them
#     APEX_HANDSET=1 APEX_FLASH=1 tools/mutate_poweroff.sh M5       # just one
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" flash || exit 5
cd "$DIR" || exit 1

WANT="$*"
want() { [ -z "$WANT" ] && return 0; case " $WANT " in *" $1 "*) return 0;; esac; return 1; }

B=boards/begonia/begonia.kr
P=boards/begonia/pwrap.kr
cp "$B" /tmp/mutpo-begonia.orig
cp "$P" /tmp/mutpo-pwrap.orig
restore() { cp /tmp/mutpo-begonia.orig "$B"; cp /tmp/mutpo-pwrap.orig "$P"; }
trap restore EXIT

KRCON="$(tools/build-krconsole.sh)" || exit 1
KILLED=0; SURVIVED=0; ERRORS=0

# The handset has to be a live system before a round can flash it. If a previous
# round left it off, say so rather than looping on `fastboot devices`.
require_up() {
    for _ in $(seq 1 40); do
        [ -e /dev/apexrift ] && return 0
        [ -n "$(timeout 5 fastboot devices 2>/dev/null)" ] && return 0
        sleep 3
    done
    echo "  the handset is neither booted nor in fastboot -- it needs its power button"
    return 1
}

# CLEAR THE REQUEST BEFORE FLASHING THE NEXT ROUND, AND THIS IS NOT HYGIENE --
# it is the round that stopped the first run of this campaign. M2 disables
# rtc_stay_off_asked, which is also the branch that CLEARS the request after a
# boot, so M2 leaves the flag set in an RTC that outlives everything. The next
# build reads it, correctly enters the charge state, and the handset has no
# console for the flash after that. A mutant's leftovers are not allowed to be
# the next mutant's input, and the state here survives reflashing, so nothing
# but an explicit clear removes it.
clear_request() {
    [ -e /dev/apexrift ] || return 0
    timeout 30 "$KRCON" 8 /tmp/mutpo-clear.txt --cmd $'\025\roffflag clear\r' --delay 2 >/dev/null 2>&1
    grep -a -q 'stay-off asked 0' /tmp/mutpo-clear.txt && return 0
    echo "  WARNING: could not clear the stay-off request; the next round may not boot"
    return 1
}

run_case() {
    local name="$1" expect="$2"
    want "$name" || return 0
    # STOP, DO NOT SKIP. A stranded board makes every later round meaningless,
    # and the first run of this campaign printed two SKIPPED rows that looked
    # like results. There is no way back from here without a person.
    require_up || {
        echo
        echo "  STOPPED AT $name: the handset is not answering and cannot be"
        echo "  recovered from this side. HOLD ITS POWER BUTTON until the screen"
        echo "  lights, then re-run:  APEX_HANDSET=1 APEX_FLASH=1 tools/mutate_poweroff.sh $name"
        exit 2
    }
    clear_request
    if ! timeout 400 tools/begonia-cycle.sh >/tmp/mutpo-cycle.txt 2>&1; then
        # A MUTANT THAT DOES NOT BUILD IS AN ERROR, NOT A KILL. The compiler refusing it
        # says nothing about the check (M5's note below is why), so the round is void
        # and the campaign cannot pass until the mutant is fixed. The handset still holds
        # the last build that did flash; the reflash at the end puts the clean one back.
        if grep -q 'BUILD FAILED' /tmp/mutpo-cycle.txt; then
            echo "  $name: ERROR -- the mutant does not build, so this round proves nothing"
            ERRORS=$((ERRORS+1)); return
        fi
        echo "  $name: SURVIVED -- could not flash ($(tail -1 /tmp/mutpo-cycle.txt))"
        SURVIVED=$((SURVIVED+1)); return
    fi
    timeout 300 tools/begonia-poweroff-check.sh >/tmp/mutpo-check.txt 2>&1
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "  $name: SURVIVED -- the check still passed"
        SURVIVED=$((SURVIVED+1))
    elif grep -q "$expect" /tmp/mutpo-check.txt; then
        echo "  $name: killed ($(grep -m1 "$expect" /tmp/mutpo-check.txt | sed 's/^ *//'))"
        KILLED=$((KILLED+1))
    else
        # IT FAILED FOR THE WRONG REASON, WHICH IS NOT A KILL. A mutant that
        # trips some unrelated assertion says nothing about the one it targets.
        echo "  $name: SURVIVED -- failed, but not on the targeted claim:"
        tail -3 /tmp/mutpo-check.txt | sed 's/^/      /'
        SURVIVED=$((SURVIVED+1))
    fi
}

# BASELINE-ONLY MODE, AND THIS CAMPAIGN HAS NO BASELINE STAGE TO RUN.
#
# hardtest.sh globs tools/mutate_*.sh and runs every one of them with
# MUTATE_BASELINE_ONLY=1. Every sibling honours it; this file did not, so the
# hard gate ran the FULL campaign -- which contradicts this file's own header
# ("ON DEMAND, NOT ROUTINE, AND NOT IN ANY GATE") and cost a stranded handset on
# 2026-09-07. Each mutant here runs begonia-poweroff-check.sh, and that script
# LEAVES THE PHONE OFF WHEN IT PASSES; recovering it needs a finger on the power
# button, which no gate has.
#
# It exits rather than running a reduced check because there is nothing to
# reduce: unlike the other campaigns this one has no unmutated baseline round --
# the unmutated case is precisely the one that powers the handset off, which is
# why the header says it is not run here.
if [ -n "${MUTATE_BASELINE_ONLY:-}" ]; then
    echo "  mutate_poweroff: no baseline stage -- every round here needs a handset"
    echo "  and a finger on its power button. Run it directly, on purpose."
    exit 0
fi

echo "=== M1: the RTC stay-off write is refused ==="
restore
python3 - <<'PY'
p='boards/begonia/pwrap.kr'; s=open(p).read()
old="""fn rtc_stay_off_write_why(uint64 on, uint64 tries, uint64 why) -> uint64 {
    if pwrap_read_test_raw() != MT6359_READ_TEST_VAL { return 0 }"""
assert s.count(old)==1
open(p,'w').write(s.replace(old, old+"\n    if on != 0 { return 0 }"))
PY
run_case "M1" "stay-off bit was refused"

echo "=== M2: the boot never reads the stay-off request ==="
restore
python3 - <<'PY'
p='boards/begonia/pwrap.kr'; s=open(p).read()
old="""fn rtc_stay_off_asked() -> uint64 {
    if pwrap_read_test_raw() != MT6359_READ_TEST_VAL { return 0 }"""
assert s.count(old)==1
open(p,'w').write(s.replace(old, old+"\n    return 0"))
PY
run_case "M2" "came back after"

echo "=== M3: PWRHOLD is set instead of cleared ==="
restore
python3 - <<'PY'
p='boards/begonia/pwrap.kr'; s=open(p).read()
old="if pwrap_write16(MT6359_PPCCTL0, cur & ~PPCCTL0_PWRHOLD) == 0 { return 0 }"
assert s.count(old)==1
open(p,'w').write(s.replace(old,"if pwrap_write16(MT6359_PPCCTL0, cur | PPCCTL0_PWRHOLD) == 0 { return 0 }"))
PY
run_case "M3" "POWER-OFF FAILED"

echo "=== M4: the entry cap forbids the charge state ==="
restore
python3 - <<'PY'
p='boards/begonia/pwrap.kr'; s=open(p).read()
old="fn rtc_stay_off_tries_cap() -> uint64 { return 1 }"
assert s.count(old)==1
open(p,'w').write(s.replace(old,"fn rtc_stay_off_tries_cap() -> uint64 { return 0 }"))
PY
run_case "M4" "came back after"

echo "=== M5: the charge state falls straight through ==="
restore
python3 - <<'PYM5'
p='boards/begonia/begonia.kr'; s=open(p).read()
# NOT `return` AT THE TOP: that is unreachable-code and krc refuses it, which
# kills the mutant at the compiler and never exercises a single assertion in the
# check script. A kill that never ran the test is not evidence. Emptying the
# loop instead compiles, boots, and lets the charge state hand the machine back.
old = "    uint64 seen = 0\n    while 1 {"
assert s.count(old)==1
open(p,'w').write(s.replace(old, "    uint64 seen = 0\n    while 0 {"))
PYM5
run_case "M5" "came back after"

echo "=== reflashing the unmutated build ==="
restore
clear_request
require_up && timeout 400 tools/begonia-cycle.sh >/tmp/mutpo-cycle.txt 2>&1 \
    && echo "  the handset is back on the unmutated build" \
    || echo "  COULD NOT REFLASH -- reflash by hand before trusting the phone"

echo "=== $KILLED killed / $SURVIVED survived / $ERRORS did not build ==="
[ "$SURVIVED" -eq 0 ] && [ "$ERRORS" -eq 0 ]
