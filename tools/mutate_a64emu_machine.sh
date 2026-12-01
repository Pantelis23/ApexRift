#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for a64emu's --machine=begonia profile.
#
# WHAT THESE ROWS COULD BE VACUOUS ABOUT. The profile is three numbers and a
# refusal, and every one of them is the kind of thing that passes by accident:
# a window that was never widened still contains the fixture, a clock that was
# never changed still reports SOMETHING, a tree that is still built is invisible
# once the guest overwrites x0, and an unknown flag that quietly falls back to
# virt produces a run and an exit code just like a good one does. So each mutant
# below removes exactly one of them and the matching row must go red.
#
# IT RUNS THE GATE'S OWN TEXT, NOT A COPY. The rows live in test-arm64.sh; this
# script extracts that section and runs it, so a row edited there is the row
# mutated here and the two cannot drift into agreeing about different things.
# The nine QEMU comparisons are not re-run -- they take minutes and the row that
# guards them (the default machine is still virt, 512 MiB, 62.5 MHz, with a
# tree) is in the extracted section and is mutated below.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F=tools/a64emu.kr

# THE HAZARD: restore() below is `cp "$W/a64emu.orig" "$F"`, unconditionally,
# on every mutant and again on `trap ... EXIT`. It cannot tell "this is one of
# my own mutants" from "someone hand-edited $F for a good reason" -- it just
# overwrites. A fix round once lost a real, uncommitted fix to exactly this:
# the campaign's own snapshot predated the edit, so every restore() silently
# reverted it. So this campaign now REFUSES to start against a dirty $F
# unless told otherwise -- the risky moment is starting the campaign at all,
# not any one mutant, and refusing to start is the only point at which this
# script can still ask before it overwrites something.
if git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 \
   && ! git -C "$DIR" diff --quiet -- "$F" 2>/dev/null; then
    if [ -z "${MUTATE_ALLOW_DIRTY:-}" ]; then
        echo "refusing to run: $F has uncommitted changes." >&2
        echo "The snapshot below is taken FROM THE WORKING TREE, so changes present right now DO" >&2
        echo "survive a run that completes. Two things do not, and they are why this refuses:" >&2
        echo "  * any edit to $F made WHILE the campaign runs -- the snapshot predates it and" >&2
        echo "    restore() reverts it silently. A fix round lost a real fix exactly this way." >&2
        echo "  * a run killed before its EXIT trap, which leaves $F holding a mutation." >&2
        echo "Commit or stash first, or set MUTATE_ALLOW_DIRTY=1 and do not touch $F until it ends." >&2
        exit 1
    fi
    echo "MUTATE_ALLOW_DIRTY=1: running against a dirty $F. Its current contents are snapshotted and" >&2
    echo "restored, so they survive a completed run -- but do NOT edit $F until this finishes, and if" >&2
    echo "this is killed, run 'git diff -- $F' before trusting the tree." >&2
fi

W="$(mktemp -d)"
cp "$F" "$W/a64emu.orig"
restore() { cp "$W/a64emu.orig" "$F"; }
cleanup() {
    restore
    # SNAPSHOT-AND-COMPARE, THE OTHER HALF OF THE FIX. restore() believes its
    # own copy succeeded; this checks it. If $F does not come back byte-for-
    # byte identical to the pristine snapshot taken above, something in this
    # run (a race, an interrupted sed, a killed process leaving a mutation
    # applied) left the tree in a state restore() did not actually fix --
    # exactly the failure mode a silent `cp` cannot self-detect.
    if ! cmp -s "$F" "$W/a64emu.orig"; then
        echo "WARNING: $F does NOT match its pre-campaign snapshot after the final restore()." >&2
        echo "Run 'git diff -- $F' before trusting anything in this tree." >&2
    fi
    rm -rf "$W"
}
trap cleanup EXIT
KILLED=0; SURVIVED=0

# The preamble the extracted section needs: the compiler it builds with, the
# tree it reads from, and the flag it reports through.
extract() {
    {
        echo 'set -u'
        echo "DIR=\"$DIR\""
        echo 'KRC_E="$DIR/ci/.krc/kernrift/build/krc2"'
        echo '[ -x "$KRC_E" ] || KRC_E="$DIR/../KernRift/build/krc2"'
        echo 'fail=0'
        sed -n '/^echo "=== a64emu --machine=begonia ==="$/,/^rm -rf "\$MW"$/p' "$DIR/test-arm64.sh"
        echo 'exit $fail'
    } > "$W/rows.sh"
}

run_case() {
    local name="$1" want="$2" out
    extract
    out="$(bash "$W/rows.sh" 2>&1)"
    if printf '%s\n' "$out" | grep -q "FAIL.*$want"; then
        echo "  $name: killed"
        printf '%s\n' "$out" | grep -E '^  (PASS|FAIL|SKIP)' | sed 's/^/    /'
        KILLED=$((KILLED+1))
    else
        echo "  $name: SURVIVED -- the rows still pass"
        printf '%s\n' "$out" | grep -E '^  (PASS|FAIL|SKIP)' | sed 's/^/    /'
        SURVIVED=$((SURVIVED+1))
    fi
}

# THIS CAMPAIGN NEEDS build-phone/Image, AND REFUSES WITHOUT IT. Most of its
# mutants (M6, M8-M11, I1-I3, W1, W3, P1-P5, U1-U4, G1-G3, P9-P11) are killed
# ONLY by the rows that boot the real begonia image under --machine=begonia, and
# those rows SKIP when build-phone/Image is absent -- so in a scratch copy or on
# a CI runner the campaign used to report "21 killed, 31 survived": 31
# survivors that measured nothing, and a baseline that passed while proving
# nothing (2026-11-30, krc-repin: the same 31 survive on the old KernRift pin,
# and 0 survive on either pin once the image is built). An absent image is now
# BLOCKED (exit 3) in both modes, never a set of survivors and never a
# baseline PASS. Make the image with tools/build-begonia-boot.sh: it needs
# APEX_PHONE_OS (phone-os-project) and build-phone/{krc,kr}_begonia.arx and
# self_begonia.kr (tools/build-phone-arx.sh with KRTREE=ci/.krc/kernrift).
if [ ! -f "$DIR/build-phone/Image" ]; then
    echo "BLOCKED: build-phone/Image is absent. The begonia-machine rows this campaign's" >&2
    echo "  mutants are killed by would SKIP, so every one of them would survive vacuously." >&2
    echo "  Build it first: KRTREE=\$PWD/ci/.krc/kernrift tools/build-phone-arx.sh, then" >&2
    echo "  APEX_PHONE_OS=<phone-os-project> tools/build-begonia-boot.sh." >&2
    exit 3
fi
# WHICH IMAGE WAS MEASURED, ON THE FIRST LINE OF THE LOG. Existence is all the
# check above can see, and a build-phone/Image left over from an older pin (no
# new entry stub, an old spinlock) passes it just as well (krc-repin re-review
# R-2). The build id is the stamp build-begonia-boot.sh writes into the image;
# compare it with the build you meant to measure.
IMG_STAMP="$(grep -a -o 'APXSTMP:[A-Za-z0-9._:+-]*' "$DIR/build-phone/Image" | head -1)"
echo "=== measuring build-phone/Image: ${IMG_STAMP:-NO APXSTMP STAMP FOUND}, $(stat -c%s "$DIR/build-phone/Image") B, $(stat -c%y "$DIR/build-phone/Image" | cut -d. -f1) ==="

echo "=== baseline ==="
extract
if bash "$W/rows.sh"; then echo "  baseline: PASS"; else echo "  baseline: FAIL -- a clean tree is already red"; exit 1; fi
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

echo "=== mutants ==="

# M1 -- the profile keeps virt's 512 MiB window. The fixture still runs, the
# clock is still right, and nothing the smoke image does reaches past 512 MiB --
# but the phone's framebuffer ends at 0x7FB833B0 and would take an abort.
restore
sed -i 's/^        EMU_RAM_SIZE = EMU_BEG_RAM_SIZE$/        EMU_RAM_SIZE = EMU_RAM_SIZE/' "$F"
run_case "M1 window stays 512 MiB" "the begonia profile is not"
# THE SAME MUTATION, CREDITED TO THE WINDOW-WITNESS ROW TOO. A review found
# that row's `bwrc -eq 0` check alone is not evidence -- under this exact
# mutation the framebuffer's last byte falls outside the shrunk window, but
# a begonia out-of-window access is UNMODELLED, not a fault, so the old row
# stayed green while being credited only to the row above. The row now also
# asserts the devlog carries no "none +0x7fb833a8" line, and THIS is what
# catches M1 for that row specifically -- the fixture still exits 0, but the
# unmodelled dispatch now logs the address the fits-in-1-GiB claim rests on.
run_case "M1 also defeats the 1 GiB window witness" "does not actually reach 0x7FB833A8"

# M2 -- the profile reports QEMU's 62.5 MHz. Every timed wait on the boot path
# then costs nearly five times the instructions the hardware would take.
restore
sed -i 's/^        emu_cntfrq = EMU_CNTFRQ_BEG$/        emu_cntfrq = EMU_CNTFRQ_VIRT/' "$F"
run_case "M2 clock stays 62.5 MHz" "the begonia profile is not"

# M3 -- the tree is built for begonia too. This handset's bootloader passes
# none, so a guest handed one takes a path the hardware never takes -- and the
# only place it shows is the trailer, because x0 is overwritten immediately.
restore
sed -i 's/^    if emu_machine_id != EMU_MACHINE_BEGONIA { dtb = emu_dtb_build() }$/    dtb = emu_dtb_build()/' "$F"
run_case "M3 a tree is handed to begonia" "the begonia profile is not"

# M4 -- the DEFAULT machine becomes begonia. This is the mutant that stands for
# the nine QEMU comparisons: they run against -m 512 and a 62.5 MHz counter, and
# a profile that leaked into the default would break all of them.
restore
sed -i 's/^static uint64 emu_machine_id = 0$/static uint64 emu_machine_id = 1/' "$F"
run_case "M4 the default machine is begonia" "default machine moved"

# M5 -- an unknown --machine falls back to virt instead of refusing, so a typo
# comes back as a result.
restore
sed -i 's/^        else if cstr_starts_with(a, "--machine=") != 0 { emu_argerr = 1 }$/        else if cstr_starts_with(a, "--machine=") != 0 { emu_argerr = 0 }/' "$F"
run_case "M5 an unknown --machine is accepted" "instead of refusing"

# M6 -- the image buffer is halved. ONE SED LINE, NOT TWO. The array used to
# be its own literal (`static u8[16777216] EMU_IMG`) with EMU_IMG_MAX a
# SEPARATE literal that had to be kept in sync by hand -- that is what T1
# used to mutate, and what the now-retired agreement row used to catch before
# the fits check ever ran. A fix round's review proved the array bracket
# accepts EMU_IMG_MAX directly (compiled, byte-identical to the literal
# form), so the declaration is now `static u8[EMU_IMG_MAX] EMU_IMG` and there
# is only one number left to mutate: halving EMU_IMG_MAX halves BOTH the
# buffer and the runtime guard at once, which is what "drift is structurally
# impossible" means. build-phone/Image is 12.9 MiB, so it no longer fits.
restore
sed -i 's/^const uint64 EMU_IMG_MAX = 16777216$/const uint64 EMU_IMG_MAX = 8388608/' "$F"
run_case "M6 the image buffer is halved" "a64emu's buffer is"

# M7 -- an unmodelled block faults under begonia too. Every run of every image
# then stops at the first MediaTek register, which is a check that can only ever
# report one thing.
restore
python3 - "$F" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''    if emu_machine_id == EMU_MACHINE_BEGONIA {
        emu_unmod_r = emu_unmod_r + 1
        emu_dlog("none", a, 0, 0, "ZERO: block not modelled by --machine=begonia")
        return 0
    }
'''
assert s.count(old) == 1, "M7 anchor moved"
open(p, 'w').write(s.replace(old, '', 1))
PY
run_case "M7 an unmodelled read halts begonia too" "did not complete cleanly"

# M7b -- the same for the WRITE side, which takes a different path through the
# model. A profile that answered reads and faulted on writes would satisfy a
# read-only check, and the fixture writes before it reads for that reason.
restore
python3 - "$F" <<'PY7'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''    if emu_machine_id == EMU_MACHINE_BEGONIA {
        emu_unmod_w = emu_unmod_w + 1
        emu_dlog("none", a, 1, v, "DROPPED: block not modelled by --machine=begonia")
        return
    }
'''
assert s.count(old) == 1, "M7b anchor moved"
open(p, 'w').write(s.replace(old, '', 1))
PY7
run_case "M7b an unmodelled write halts begonia too" "did not complete cleanly"

# --- the flag toggled twice, and the fields it must restore --------------------
#
# `--machine=begonia --machine=virt` is the review finding neither of the two
# rows above could ever cover: they each pass the flag ONCE. Each mutant below
# removes exactly one field's restore in emu_machine_set's virt branch, and the
# fixture still runs and still prints a machine line -- only the wrong one.

# R1 -- the window stays begonia's 1 GiB.
restore
sed -i 's/^    EMU_RAM_SIZE = EMU_RAM_SIZE_VIRT$//' "$F"
run_case "R1 the toggle back to virt keeps begonia's window" "left a hybrid machine"

# R2 -- the distributor stays at begonia's address.
restore
sed -i 's/^    EMU_GICD_BASE = EMU_GICD_BASE_VIRT$//' "$F"
run_case "R2 the toggle back to virt keeps begonia's GICD base" "left a hybrid machine"

# R3 -- the redistributor array stays at begonia's address.
restore
sed -i 's/^    EMU_GICR_BASE = EMU_GICR_BASE_VIRT$//' "$F"
run_case "R3 the toggle back to virt keeps begonia's GICR base" "left a hybrid machine"

# R4 -- GICD_SIZE stays begonia's widened span, so an address in virt's real
# GICD but outside 64 KiB would misreport itself as GICD when it should not be
# (moot for virt's own board, but the field is meant to travel WITH the base).
restore
sed -i 's/^    EMU_GICD_SIZE = EMU_GICD_SIZE_VIRT$//' "$F"
run_case "R4 the toggle back to virt keeps begonia's GICD size" "left a hybrid machine"

# T1 IS RETIRED. It used to mutate EMU_IMG_MAX alone and prove it could drift
# from the array's own separate literal, catching that with a dedicated
# agreement row. A fix round's review proved the array bracket accepts
# EMU_IMG_MAX directly (`static u8[EMU_IMG_MAX] EMU_IMG`, compiled,
# byte-identical to the literal form), so tools/a64emu.kr now declares it
# that way: there is only ONE literal left, and mutating it is M6 above, which
# already halves both the buffer and the guard together. Two literals that
# could disagree no longer exist, so neither T1 nor the row it motivated has
# anything left to prove.

# T2 -- virt's PL011 answers under begonia again, i.e. the tree before this
# review round. An image that writes character data to 0x09000000 gets a
# working console instead of "block not modelled by --machine=begonia" -- and
# because THIS fixture's own diagnostic prints go through that same address,
# the unmodelled r/w counts collapse back toward the Mali-only ~2, which is
# what the row's >= 50 bound is there to catch.
restore
sed -i 's/^    if emu_machine_id == EMU_MACHINE_BEGONIA { return 0 }$//' "$F"
run_case "T2 virt's PL011 answers under begonia again" "PL011 answered under begonia again"

# T3 -- begonia's GICD gap (0x0c010000, inside EMU_BEG_GICD_SIZE's 0x40000 span
# but past CTLR/PIDR2) falls back to virt's 64 KiB, so the probe address
# becomes "block not modelled" again instead of "gicd, register not modelled".
restore
sed -i 's/^        EMU_GICD_SIZE = EMU_BEG_GICD_SIZE$//' "$F"
run_case "T3 begonia's GICD stays 64 KiB, not its own 0x40000" "fell back to the generic unmodelled path"

# T4 -- file_open's failure convention goes back to `h == 0`, which a missing
# path never satisfies (file_open returns a negative errno, not 0), so a
# missing image is misdiagnosed as "image larger than 16 MiB" instead of
# "cannot open".
restore
sed -i 's/^    if is_errno(h) != 0 {$/    if h == 0 {/' "$F"
run_case "T4 a missing image is misdiagnosed as too large" "a missing image was misdiagnosed"

# --- the power wrapper ---------------------------------------------------------
#
# THE WHOLE BLOCK IS A THREE-STATE HANDSHAKE, and each of the three transitions
# below is one a zero-answering model gets wrong in a different way. None of
# them produces an error: the guest just polls, times out, and carries on with
# 0xFFFFFFFF, which is exactly what it did before this block existed. So the row
# has to be about the COUNT and about the VLDCLR write, not about anything
# looking broken.

# M8 -- a read command leaves the FSM idle. pwrap_wait_fsm(WFVLDCLR) then never
# succeeds, every read costs PWRAP_POLL_CAP 200,000 polls, and no VLDCLR is ever
# written because the guest never gets that far.
restore
sed -i 's/^        emu_pwrap_fsm = EMU_PWRAP_FSM_WFVLDCLR$/        emu_pwrap_fsm = EMU_PWRAP_FSM_IDLE/' "$F"
run_case "M8 a PMIC read never reaches WFVLDCLR" "WACS2 handshake is not answered"

# M9 -- VLDCLR does not return the machine to idle. The FIRST read completes, so
# the log alone would still show all three decisions; the second one hangs on
# pwrap_wait_fsm(PWRAP_FSM_IDLE), which is why the row counts as well as greps.
restore
sed -i 's/^        emu_pwrap_fsm = EMU_PWRAP_FSM_IDLE$/        emu_pwrap_fsm = EMU_PWRAP_FSM_WFVLDCLR/' "$F"
run_case "M9 VLDCLR does not return to idle" "WACS2 handshake is not answered"

# M10 -- bit 31 is ignored, so a PMIC WRITE parks the machine in WFVLDCLR too.
# The first thing this boot does through the wrapper is a write (AUXADC_RQST0),
# and pwrap_write16 returns without clearing anything, so the very next
# transaction stalls on wait_fsm(IDLE).
restore
sed -i 's/^        if (v \& EMU_PWRAP_CMD_WRITE) != 0 {$/        if 0 != 0 {/' "$F"
run_case "M10 a PMIC write parks in WFVLDCLR" "WACS2 handshake is not answered"

# M11 -- the block is not dispatched at all, i.e. the tree as Task 1 left it.
# This is the mutant that proves the row is about THIS model rather than about
# the profile in general: every other row still passes.
restore
sed -i 's|^    if emu_in_pwrap(a) != 0 { return emu_pwrap_read(a) }$||' "$F"
run_case "M11 the power wrapper is not modelled" "WACS2 handshake is not answered"

# --- the i2c controllers ---------------------------------------------------------
#
# THE BUS IS EMPTY AND SAYS SO IMMEDIATELY. All three mutants below leave a run
# that produces output and exits normally; two of them just cost two million
# polls per transfer, and the third reports the wrong kind of failure.

# I1 -- I2C_START runs the transaction but raises nothing, which is the
# unmodelled behaviour with extra steps: mtk_i2c.kr's loop then runs to its
# 2,000,000 cap for every transfer.
restore
sed -i 's/^        emu_i2c_stat = EMU_I2C_ACKERR$/        emu_i2c_stat = 0/' "$F"
run_case "I1 a started transfer raises nothing" "i2c transfer does not NACK at once"

# I2 -- it completes SUCCESSFULLY instead of NACKing. Cheap, and a lie:
# mt6360_pmu_i2c.c accepts the chip only if DEV_INFO's top nibble is 5, so a
# completed transfer with an empty FIFO reports a chip with a bad signature
# instead of no chip.
restore
sed -i 's/^static uint64 EMU_I2C_ACKERR = 2$/static uint64 EMU_I2C_ACKERR = 1/' "$F"
run_case "I2 the bus reports success, not ACKERR" "i2c transfer does not NACK at once"

# I3 -- the block is not dispatched at all, i.e. the tree before this step.
restore
sed -i 's|^    if i2cw != 0 { emu_i2c_write(i2cw, a, v)  return }$||' "$F"
sed -i 's|^    if i2cr != 0 { return emu_i2c_read(i2cr, a) }$||' "$F"
run_case "I3 the i2c controllers are not modelled" "i2c transfer does not NACK at once"

# --- the watchdog ----------------------------------------------------------------
#
# THE ONLY BLOCK HERE THAT CHANGES NO TIMING, so every mutant below has to be
# caught by what the guest DOES rather than by how long it takes. Two of them
# arm nothing; the third sends the boot down its failed-boot path, which is the
# one that proves the profile presents a cold machine.

# W1 -- MODE's 0x22 key check is inverted, so the keyed writes the board
# actually makes are dropped and the watchdog is never armed. This is the
# hardware behaviour board_begonia.kr warns about, modelled backwards.
restore
sed -i 's/^        if (v \& 0xFF000000) != EMU_WDT_KEY {$/        if (v \& 0xFF000000) == EMU_WDT_KEY {/' "$F"
run_case "W1 MODE's key check is inverted" "watchdog block is not named"

# W2 -- NONRST DROPS THE WRITE AGAIN, i.e. the tree before the review fix
# that made this register cold-at-boot but HONOURED within one run.
# begonia_boot_attempts_set(1) then begonia_boot_attempts() must agree with
# itself inside a single emulated boot; dropping the write is exactly the bug
# that made the emulated machine disagree with itself instead. This mutant
# cannot be caught by the watchdog row below -- it only greps for the log
# MESSAGE, which does not change -- which is precisely why the dedicated
# read-after-write probe in a64_unmodelled_witness.kr (below, checking the
# exact VALUE read back) exists: it is the only row this kills.
restore
python3 - "$F" <<'PYW'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''        emu_wdt_nonrst = v & 0xFFFFFFFF
        emu_dlog("toprgu", off, 1, v, "NONRST: stored -- cold at the next boot, honoured within this one")'''
assert s.count(old) == 1, "W2 anchor moved"
s = s.replace(old, '''        emu_dlog("toprgu", off, 1, v, "NONRST: stored -- cold at the next boot, honoured within this one")''', 1)
open(p, 'w').write(s)
PYW
run_case "W2 NONRST drops the write again" "NONRST dropped the write again"

# W3 -- the block is not dispatched at all, i.e. the tree before this step.
restore
sed -i 's|^    if emu_in_wdt(a) != 0 { emu_wdt_write(a, v)  return }$||' "$F"
sed -i 's|^    if emu_in_wdt(a) != 0 { return emu_wdt_read(a) }$||' "$F"
run_case "W3 the watchdog is not modelled" "watchdog block is not named"

# --- the touch probe's four blocks -----------------------------------------------
#
# FOUR DISPATCH PAIRS AND ONE DECISION. The first four mutants each take one
# range back to "block not modelled"; the fifth is the one that matters, because
# it is the plausible mistake -- completing the transfer so the probe "works".
#
# EACH MUTANT REMOVES BOTH THE READ AND THE WRITE DISPATCH, and the first run of
# this section is why. Removing only the read left the write path claiming the
# range, the counter still moved, and P1 and P2 SURVIVED -- the row was counting
# "this range was dispatched" and half a dispatch satisfied it.

# P1 -- the pin controller is not modelled.
restore
sed -i 's|^    if emu_in_blk(EMU_PIO_BASE, a) != 0 { emu_pio_dlog(a - EMU_PIO_BASE, 1, v)  return }$||' "$F"
sed -i 's|^    if emu_in_blk(EMU_PIO_BASE, a) != 0 { emu_pio_dlog(a - EMU_PIO_BASE, 0, 0)  return 0 }$||' "$F"
run_case "P1 the pin controller is not modelled" "touch probe did not reach its four blocks"

# P2 -- the iocfg block is not modelled.
restore
sed -i 's|^    if emu_in_blk(EMU_IOCFG_BASE, a) != 0 { emu_iocfg_dlog(a - EMU_IOCFG_BASE, 1, v)  return }$||' "$F"
sed -i 's|^    if emu_in_blk(EMU_IOCFG_BASE, a) != 0 { emu_iocfg_dlog(a - EMU_IOCFG_BASE, 0, 0)  return 0 }$||' "$F"
run_case "P2 the iocfg block is not modelled" "touch probe did not reach its four blocks"

# P3 -- the clock gate is not modelled.
restore
sed -i 's|^    if emu_in_blk(EMU_INFRACFG_BASE, a) != 0 { emu_infracfg_write(a, v)  return }$||' "$F"
sed -i 's|^    if emu_in_blk(EMU_INFRACFG_BASE, a) != 0 { return emu_infracfg_read(a) }$||' "$F"
run_case "P3 the clock gate is not modelled" "touch probe did not reach its four blocks"

# P4 -- SPI5 is not modelled.
restore
sed -i 's|^    if emu_in_blk(EMU_SPI5_BASE, a) != 0 { emu_spi5_write(a, v)  return }$||' "$F"
sed -i 's|^    if emu_in_blk(EMU_SPI5_BASE, a) != 0 { return emu_spi5_read(a) }$||' "$F"
run_case "P4 SPI5 is not modelled" "touch probe did not reach its four blocks"

# --- one direction at a time --------------------------------------------------
#
# THE SPLIT READ/WRITE COUNTERS ABOVE THIS SCRIPT (test-arm64.sh's TPIOR/
# TPIOW/TIOCR/TIOCW/TCGR/TCGW) ARE REAL BUT WERE STILL UN-MUTATED. P1-P3 above
# remove BOTH directions together, so nothing in this campaign ever exercised
# a dispatch that lost only ONE half -- exactly the shape that survived the
# very first version of this row (see the comment above P1). A reviewer
# proved by hand that a single-direction removal is caught (`pio-r 0  pio-w
# 45`; `cg-r 0  cg-w 4`); these six mutants make that a real, committed kill
# instead of a hand measurement.
restore
sed -i 's|^    if emu_in_blk(EMU_PIO_BASE, a) != 0 { emu_pio_dlog(a - EMU_PIO_BASE, 0, 0)  return 0 }$||' "$F"
run_case "P1r the pin controller's read half only is not dispatched" "touch probe did not reach its four blocks"

restore
sed -i 's|^    if emu_in_blk(EMU_PIO_BASE, a) != 0 { emu_pio_dlog(a - EMU_PIO_BASE, 1, v)  return }$||' "$F"
run_case "P1w the pin controller's write half only is not dispatched" "touch probe did not reach its four blocks"

restore
sed -i 's|^    if emu_in_blk(EMU_IOCFG_BASE, a) != 0 { emu_iocfg_dlog(a - EMU_IOCFG_BASE, 0, 0)  return 0 }$||' "$F"
run_case "P2r the iocfg block's read half only is not dispatched" "touch probe did not reach its four blocks"

restore
sed -i 's|^    if emu_in_blk(EMU_IOCFG_BASE, a) != 0 { emu_iocfg_dlog(a - EMU_IOCFG_BASE, 1, v)  return }$||' "$F"
run_case "P2w the iocfg block's write half only is not dispatched" "touch probe did not reach its four blocks"

restore
sed -i 's|^    if emu_in_blk(EMU_INFRACFG_BASE, a) != 0 { return emu_infracfg_read(a) }$||' "$F"
run_case "P3r the clock gate's read half only is not dispatched" "touch probe did not reach its four blocks"

restore
sed -i 's|^    if emu_in_blk(EMU_INFRACFG_BASE, a) != 0 { emu_infracfg_write(a, v)  return }$||' "$F"
run_case "P3w the clock gate's write half only is not dispatched" "touch probe did not reach its four blocks"

# P5 -- THE PLAUSIBLE MISTAKE. SPI_STATUS0 reports the transfer done, so
# spi_wait_done returns at once and nvt_read_chip_id gets six zero bytes. The
# probe looks like it worked and the guest is told "MISO is not muxed" instead
# of "nothing answered". Cheap, and a lie.
restore
python3 - "$F" <<'PYP'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''        emu_dlog("spi5", off, 0, 0, "STATUS0: zero -- the transfer never completes, there is no device on this bus")
        return 0'''
assert s.count(old) == 1, "P5 anchor moved"
open(p, 'w').write(s.replace(old, '''        emu_dlog("spi5", off, 0, 0, "STATUS0: zero -- the transfer never completes, there is no device on this bus")
        return 1''', 1))
PYP
run_case "P5 the SPI transfer completes" "touch probe did not reach its four blocks"

# --- the USB controller ----------------------------------------------------------
#
# THE BLOCK WHERE THE TWO FAILURE DIRECTIONS ARE OPPOSITE. A model that never
# settles costs two million polls per bring-up; a model that invents a host
# costs nothing and sends the boot somewhere a swap onto an unplugged phone
# never goes. One row, four mutants, two of each kind.
#
# WHAT NO MUTANT HERE KILLS, and it is deliberate: the four measured handover
# values (PW_CTRL0 0x10411021 and friends, docs/USB.md's R7). They change no
# branch on this boot path -- mtu3_power_up reads CTRL0, clears bit 0 and never
# looks back -- so nothing can falsify them. They are in the model because
# starting from zero would make the driver's reset release a no-op and the one
# interesting transition in this block would never happen.

# U1 -- the power-up never settles. PW_STS1 and PW_STS2 report not-ready
# whatever PW_CTRL0 says, so mtu3_wait_bit0 runs to MTU3_SETTLE_CAP twice per
# bring-up. This is the tree exactly as it was before this step.
restore
sed -i 's/^    if (emu_ippc_ctrl0 \& 1) != 0 { return 0 }$/    if 1 != 0 { return 0 }/' "$F"
run_case "U1 the USB power-up never settles" "USB power-up did not settle"

# U2 -- THE MISTAKE THIS COMMIT ACTUALLY MADE. The mac window is a page instead
# of the device tree's 0x2e00, so MAC_COMMON_INTR at 0x241c falls outside it and
# becomes an unmodelled block again -- 2,699,927 reads that looked like a new
# device and were a window one thousand bytes too short.
restore
sed -i 's/^static uint64 EMU_MTU3_MAC_SIZE  = 11776$/static uint64 EMU_MTU3_MAC_SIZE  = 4096/' "$F"
run_case "U2 the mac window is a page, not 0x2e00" "USB power-up did not settle"

# U3 -- the mac window invents a host: MAC_COMMON_INTR answers CI_RESET|CI_CONN
# (mtu3.kr's bits 2 and 4, 0x14), so the guest is told a host has reset it and
# connected. Cheap, and a fiction: there is no cable.
#
# THE FIRST VERSION OF THIS MUTANT ANSWERED 1 AND SURVIVED, which is worth
# keeping. Bit 0 is not one of "the bits a host causes" -- the guest read it,
# learned nothing, and kept waiting -- so the mutant changed a number without
# changing a meaning. The row's bound was 1000 at the time and the honest
# behaviour is 459,948; answering the bits that DO mean something drops it to
# 8,096, so the bound is now 100,000 and the row says why.
restore
sed -i 's|^    if emu_in_mac(a) != 0 { emu_mtu3_mac_dlog(a - EMU_MTU3_MAC_BASE, 0, 0)  return 0 }$|    if emu_in_mac(a) != 0 { emu_mtu3_mac_dlog(a - EMU_MTU3_MAC_BASE, 0, 0)  return 20 }|' "$F"
run_case "U3 the mac window invents a host" "USB power-up did not settle"

# U4 -- the ippc window is not dispatched at all.
restore
sed -i 's|^    if emu_in_ippc(a) != 0 { emu_ippc_write(a, v)  return }$||' "$F"
sed -i 's|^    if emu_in_ippc(a) != 0 { return emu_ippc_read(a) }$||' "$F"
run_case "U4 the ippc window is not modelled" "USB power-up did not settle"

# --- the GIC re-base -------------------------------------------------------------
#
# THREE WAYS TO POINT AT THE WRONG GIC, and all three produce a run that looks
# fine: the guest prints "no GICv3 found: no preemption", carries on, and
# reaches the same place. The only difference is that nothing can ever be
# preempted, which is invisible unless the row counts interrupts.

# G1 -- the distributor stays at QEMU's 0x08000000, so PIDR2 at 0x0C00FFE8 reads
# zero and a64_gic_is_v3 refuses before looking at anything else.
restore
sed -i 's/^        EMU_GICD_BASE = EMU_BEG_GICD_BASE$//' "$F"
run_case "G1 the distributor is not re-based" "GIC is not re-based"

# G2 -- the redistributor ARRAY stays at QEMU's. The distributor is found, so
# the guest gets past the identity probe and then finds no frame -- which is
# the half-working shape a64_gic.kr's own comment is about.
restore
sed -i 's/^        EMU_GICR_BASE = EMU_BEG_GICR_BASE$//' "$F"
run_case "G2 the redistributor array is not re-based" "GIC is not re-based"

# G3 -- GICR_TYPER's affinity word names some other core. Both frames are at the
# right addresses and both identify as GICv3; the walk simply never finds one
# that belongs to this core, which is exactly the failure that had the handset
# writing every register into core 2's redistributor.
restore
python3 - "$F" <<'PYG'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''        emu_dlog("gicr", off, 0, 0, "TYPER high: affinity 0 -- this frame belongs to core 0, and there is only core 0")
        return 0'''
assert s.count(old) == 1, "G3 anchor moved"
open(p, 'w').write(s.replace(old, '''        emu_dlog("gicr", off, 0, 0, "TYPER high: affinity 0 -- this frame belongs to core 0, and there is only core 0")
        return 2''', 1))
PYG
run_case "G3 the redistributor belongs to another core" "GIC is not re-based"

# --- the acquire/release and exclusive family -----------------------------------
#
# A SECOND EXTRACTED SECTION, its own one-row gate, compared against QEMU. The
# three mutants are the three ways this family is got wrong in practice, and
# none of them makes a64emu print an error: two of them make the guest spin in a
# retry loop until the step budget runs out, which comes back as a TRUNCATED
# transcript rather than a wrong one.
#
# WHAT NO ROW HERE PROVES, said rather than left to be discovered: that the
# monitor REFUSES a store-exclusive to an address a load-exclusive did not
# claim. KernRift emits no such pair -- its retry loops always use one pointer --
# so nothing this compiler can produce reaches that branch. M-A3 proves the
# comparison is load-bearing in the other direction only.
extract_atomic() {
    {
        echo 'set -u'
        echo "DIR=\"$DIR\""
        echo 'fail=0'
        sed -n '/^echo "=== a64emu atomics vs qemu ==="$/,/^fi$/p' "$DIR/test-arm64.sh"
        echo 'exit $fail'
    } > "$W/atrows.sh"
}

run_atomic_case() {
    local name="$1" out
    extract_atomic
    out="$(bash "$W/atrows.sh" 2>&1)"
    if printf '%s\n' "$out" | grep -q "FAIL.*atomics differ from qemu"; then
        echo "  $name: killed"
        printf '%s\n' "$out" | grep -E '^  (PASS|FAIL)|^      ' | head -6 | sed 's/^/    /'
        KILLED=$((KILLED+1))
    else
        echo "  $name: SURVIVED -- the row still passes"
        printf '%s\n' "$out" | grep -E '^  (PASS|FAIL)' | sed 's/^/    /'
        SURVIVED=$((SURVIVED+1))
    fi
}

echo "=== atomics baseline ==="
restore
extract_atomic
if bash "$W/atrows.sh"; then echo "  atomics baseline: PASS"; else echo "  atomics baseline: FAIL"; exit 1; fi

# M-A1 -- STLXR's status is backwards: 1 on success, 0 on failure. KernRift's
# retry loops are `CBNZ w12, retry`, so a successful store reports failure and
# every atomic_add/cas spins until the step budget ends.
restore
python3 - "$F" <<'PYA'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''                        emu_excl_valid = 0
                        emu_setx(xrs, 0)'''
assert s.count(old) == 1, "M-A1 anchor moved"
s = s.replace(old, '''                        emu_excl_valid = 0
                        emu_setx(xrs, 1)''', 1)
open(p, 'w').write(s)
PYA
run_atomic_case "M-A1 STLXR reports failure on success"

# M-A2 -- a load-exclusive never claims the address, so every store-exclusive
# fails. Same spin, different cause, and the two are indistinguishable from
# inside the guest -- which is why both are mutated rather than one.
restore
sed -i 's/^                        emu_excl_valid = 1$/                        emu_excl_valid = 0/' "$F"
run_atomic_case "M-A2 a load-exclusive claims nothing"

# M-A3 -- the monitor never matches the address it was given.
restore
sed -i 's/^                    if emu_excl_addr == xaddr {$/                    if emu_excl_addr != xaddr {/' "$F"
run_atomic_case "M-A3 the monitor never matches"

# M-A4 -- CLREX falls into the generic barrier no-op again, i.e. the tree
# before this review round. A load-exclusive's claim survives a CLREX that
# should have dropped it, so a subsequent store-exclusive to that address
# SUCCEEDS where the architecture says it must fail.
restore
sed -i 's/^                if crn == 3 {$/                if crn == 99 {/' "$F"
run_atomic_case "M-A4 CLREX does not clear the monitor"

# M-A5 -- a FAILED store-exclusive (wrong address) leaves the ORIGINAL claim
# standing, i.e. the tree before this review round. A second store-exclusive
# to the address that WAS claimed then succeeds even though an exclusive
# attempt happened on a different address in between -- reachable only
# through the hand-built probe in a64_atomic_witness.kr, because KernRift's
# own retry loops never issue a store-exclusive to an address they did not
# just claim.
restore
python3 - "$F" <<'PYA5'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''                emu_excl_valid = 0
                emu_setx(xrs, 1)'''
assert s.count(old) == 1, "M-A5 anchor moved"
s = s.replace(old, '''                emu_setx(xrs, 1)''', 1)
open(p, 'w').write(s)
PYA5
run_atomic_case "M-A5 a failed store-exclusive leaves the claim standing"

restore

# --- THE HANDOFF-LOG READER AND --until-hlog ----------------------------------
#
# These three back the row the emulator plan owed: that a begonia image reaches
# KX SHELL. It runs 550,959,202 steps and takes about a minute, so each mutant
# here costs that minute -- which is the price of the only row proving bring-up
# completes, and cheap against discovering it does not on a handset.

# P9 -- the poll is removed, so --until-hlog never stops the run. The image
#       still boots and still writes the tag; nothing reads it.
restore
sed -i 's|^        if emu_until_on != 0 {$|        if 0 != 0 {|' "$F"
run_case "P9 --until-hlog never stops the run" "did not reach KX SHELL"

# P10 -- the tags are indexed from the COUNT word instead of from the first
#        slot, so every tag reads one position stale and the newest is never
#        seen. KX SHELL is the last tag written, which makes this exactly the
#        off-by-one that would pass every shallower check.
restore
sed -i 's|return emu_hlog_word(16 + i \* 8)|return emu_hlog_word(8 + i * 8)|' "$F"
run_case "P10 the tags are read one slot stale" "did not reach KX SHELL"

# P11 -- reaching the requested tag exits non-zero again. The trailer still says
#        FOUND, so a row that only grepped the text would stay green while every
#        caller -- the pre-flight wrapper first -- saw a failure.
restore
sed -i 's|^    if emu_halt_why_v() == 6 { return 0 }$||' "$F"
run_case "P11 reaching the tag exits as a failure" "did not reach KX SHELL"

restore
echo "=== a64emu machine mutants: $KILLED killed, $SURVIVED survived ==="
[ $SURVIVED -eq 0 ] || exit 1
exit 0
