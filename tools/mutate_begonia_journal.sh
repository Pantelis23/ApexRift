#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the handset journal's RUNTIME checks (Task 4, rounds 1-2).
#
# NOTHING HERE TYPES A COMMAND THAT WRITES THE WHOLE PARTITION. Round 1's
# baseline proved the hand-write refusal by typing the format command itself,
# and a reviewer showed three changes (an extra early return in the gate, the
# flag set to 2, a miscompile) that pass every structural rule and would have
# made that baseline format the owner's volume. The refusal is now proven
# through `ufs perm`, which calls the same gate and writes nothing, and
# tools/check_begonia_journal.py fails if any file under tools/ or any gate
# script contains either partition-wide command at all.
#
# THE CHECKS, all read from the phone's console after a hot swap:
#   p0  `ufs perm` on a fresh boot is refused with 338 (runs first, before
#       anything in the boot can have typed `ufs mount rw`);
#   i0, i12abc, i10  `journal 0`, `journal 12abc` and `journal 1234567890` each
#       print the usage line and nothing else;
#   a   `kexec` with nothing uploaded leaves `WRN kexec 0 refused: nothing
#       uploaded` in the log file;
#   b   `fw join 99` (no scan results, so the radio is never touched) leaves
#       `ERR wifi 0 no such scan result ...`;
#   c1  `insmod nosuch.arxm` leaves `ERR insmod 60`;
#   m2  this boot's own BEGONIA1 record entry is a LIVE line;
#   r3  `journal` reports `recovered 0`: a hot-swapped kernel recovers nothing
#       its predecessor had not already journalled, so a nonzero count would be
#       live lines counted as recovered;
#   s   after the first loop-log tick (+60 s), no kind 8 or kind 9 line is in
#       the file;
#   d_rw  `ufs mount rw` with the journal open moves it to a NEW file;
#   p_rw  and `ufs perm` is then allowed;
#   d_ro  a plain `ufs mount` leaves the journal RAM-only;
#   p_ro  and `ufs perm` is refused again;
#   u     after `ufs mount rw` then `ufs umount`, the journal is RAM-only;
#   p_u   and `ufs perm` is refused.
#
# MUTANTS ARE BATCHED, and a batch combines only mutations whose checks are
# independent. Each mutation names the check it must turn red, and a batch is
# killed only if every named check is red. A hot swap is about 40 s.
#
# THE PHONE ENDS ON A FRESH BOOT OF THE UNMUTATED BUILD, from an EXIT trap, so
# it runs even when the campaign fails part way. The baseline's Image is saved
# right after it is built and swapped back in with --no-build, so what the
# phone ends on is exactly the build the baseline measured, and a fresh boot
# means the hand-write flag is clear. It is a FORCED swap (begonia-swap.sh
# --force, which requires `boot seq` to change), because in baseline-only mode
# the phone already runs that build and an ordinary swap would do nothing.
#
# WITH THE PHONE UNPLUGGED the baseline swap fails and this exits 3 (BLOCKED),
# so hardtest.sh's section 4 goes red. That matches the other handset
# campaigns: begonia-cycle.sh exits 2 with no phone, after which
# mutate_shsplit.sh stops with "CYCLE FAILED" and mutate_blockdev_ufs.sh fails
# its baseline, both non-zero.
#
# A RESTORE SWAP THAT FAILS FAILS THE RUN (exit 4), whatever the campaign had
# reported until then. Killing every mutant proves nothing if the phone is left
# running one of them.
#
# TESTING THAT BRANCH WITHOUT A PHONE: MUTATE_SWAP=<path> replaces
# tools/begonia-swap.sh for every swap here, and MUTATE_SELFTEST_FINISH=1 skips
# the campaign and goes straight to the exit path with a clean image recorded
# (the current build-phone/Image). With a stub swap that fails, the run must
# exit 4; with one that succeeds, 9.
#
# BOTH HOOKS ARE GUARDED, BECAUSE EITHER ONE ALONE CAN FAKE A PASS.
#
#   * MUTATE_SELFTEST_FINISH on its own skips all sixteen checks AND, with no
#     MUTATE_SWAP, force-swaps whatever build-phone/Image holds onto the real
#     phone through the real tools/begonia-swap.sh -- a run that measured
#     nothing and changed the handset. It is refused (exit 8) unless
#     MUTATE_SWAP is set too.
#   * Self-test mode ends in exit 9, NOT 0. hardtest.sh reads only the exit
#     code, so a mode that measures nothing must never produce the code a real
#     pass produces. 9 is reachable from nowhere else in this script.
#   * MUTATE_SWAP prints a banner on every run it affects AND REACHES. A stub
#     that exits 0 makes swap_in succeed without swapping anything, so the
#     checks then run against whatever the phone already happened to be booted
#     into; the banner is there so that never reads as a handset result in a
#     log. It prints after the two refusals below, never before: a refused run
#     swaps nothing, and the first thing its log must say is why it stopped --
#     hardtest.sh shows six lines of it and no more.
#
# AND A CAMPAIGN LAUNCHED FROM hardtest.sh REFUSES TO START WITH EITHER SET
# (exit 8). hardtest.sh runs every campaign as MUTATE_BASELINE_ONLY=1 and keeps
# only the exit status, so it cannot see a banner and cannot tell a stubbed run
# from a handset one. The alternative -- let it run and rely on the banner --
# puts the one reader that cannot read the banner in charge of the result. The
# combination is never wanted anyway: MUTATE_BASELINE_ONLY exists to prove the
# campaign still measures the phone, which is exactly what the two hooks
# suspend. Refusing costs a developer who exported MUTATE_SWAP earlier one
# `unset`, and it is loud.
#
# EXIT CODES: 0 campaign passed (or baseline-only passed) * 1 the baseline
# failed, or the source breaks a handset rule * 3 BLOCKED, no phone or it went
# quiet * 4 the restore swap failed, whatever else was reported * 8 a refused
# combination of the test hooks * 9 self-test mode reached the exit path.
#
# HOT SWAP ONLY (tools/begonia-swap.sh). No fastboot, no `kstage arm`, never a
# format. It needs APEX_HANDSET=1 APEX_MUTANT=1 (exit 5 without): it opens the volume for
# writing and then runs mutated kernels, which can damage the volume by themselves.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" mutant || exit 5
cd "$DIR" || exit 1
B="$DIR/boards/begonia/begonia.kr"
BAKB="$(mktemp)"; cp "$B" "$BAKB"
CLEANIMG="$(mktemp)"
CAP="$(mktemp)"
HAVE_CLEAN=0
SWAP="${MUTATE_SWAP:-tools/begonia-swap.sh}"
restore() { cp "$BAKB" "$B"; }
finish() {
    restore
    if [ "$HAVE_CLEAN" = 1 ]; then
        echo "=== swapping the unmutated build back in ==="
        cp "$CLEANIMG" build-phone/Image
        # kstage needs the volume mounted rw on this boot too; see swap_in.
        say 8 'ufs mount rw' > /dev/null
        if "$SWAP" --no-build --force > "$CAP.fin" 2>&1; then
            tail -1 "$CAP.fin"
        else
            tail -4 "$CAP.fin"
            echo "  RESTORE FAILED: THE PHONE MAY STILL RUN A MUTANT, OR A BOOT WITH THE FLAG SET"
            echo "  -- swap the clean build in by hand. This run FAILS (exit 4) whatever it reported above."
            rm -f "$BAKB" "$CLEANIMG" "$CAP" "$CAP.swap" "$CAP.fin" "$CAP.rules"
            exit 4
        fi
    fi
    rm -f "$BAKB" "$CLEANIMG" "$CAP" "$CAP.swap" "$CAP.fin" "$CAP.rules"
}
trap finish EXIT

# The test hooks, guarded. See the header for the argument behind each one.
#
# THE REFUSALS RUN BEFORE THE BANNER, and the order is the point rather than
# tidiness. hardtest.sh prints only `sed -n '1,6p'` of a failed campaign's log
# (hardtest.sh:378), so whatever comes first is the whole of what a developer
# sees. With the banner first, someone who had exported MUTATE_SWAP for an
# unrelated reason got six lines of override notice and never reached the
# REFUSED line or the `unset` that fixes it. The banner also claimed "every
# swap goes through '$SWAP'" on a run where no swap happens at all.
if [ -n "${MUTATE_BASELINE_ONLY:-}" ] \
   && { [ -n "${MUTATE_SWAP:-}" ] || [ -n "${MUTATE_SELFTEST_FINISH:-}" ]; }; then
    echo "REFUSED: MUTATE_BASELINE_ONLY is hardtest.sh's mode, and it keeps only the exit"
    echo "  code -- it cannot see the override banner. The hooks suspend exactly what that"
    echo "  mode exists to prove, so the two are not combined. unset MUTATE_SWAP /"
    echo "  MUTATE_SELFTEST_FINISH, or drop MUTATE_BASELINE_ONLY."
    exit 8
fi
if [ -n "${MUTATE_SELFTEST_FINISH:-}" ] && [ -z "${MUTATE_SWAP:-}" ]; then
    echo "REFUSED: MUTATE_SELFTEST_FINISH with no MUTATE_SWAP would skip all sixteen checks"
    echo "  and then force-swap build-phone/Image onto the real phone through the real"
    echo "  tools/begonia-swap.sh. Set MUTATE_SWAP to the stub you meant to exercise."
    exit 8
fi
# PRINTED ONLY ON A RUN THAT PROCEEDS -- everything above this line exits.
# Both surviving paths really do swap through $SWAP: the campaign for every
# mutant, and self-test mode through the EXIT trap's restore.
if [ -n "${MUTATE_SWAP:-}" ]; then
    echo "###############################################################################"
    echo "## MUTATE_SWAP OVERRIDE: every swap goes through '$SWAP',"
    echo "## not tools/begonia-swap.sh. A stub that exits 0 swaps NOTHING, so any check"
    echo "## below reports the build the phone already ran. THIS RUN IS NOT EVIDENCE"
    echo "## ABOUT THE HANDSET."
    echo "###############################################################################"
fi
if [ -n "${MUTATE_SELFTEST_FINISH:-}" ]; then
    cp build-phone/Image "$CLEANIMG" && HAVE_CLEAN=1
    echo "=== self-test: straight to the exit path, swap = $SWAP ==="
    # 9, NEVER 0: nothing was measured, so this must not be spellable as a pass.
    exit 9
fi
KRCON="$(tools/build-krconsole.sh)" || exit 1
killed=0; survived=0

# One command, its console output on stdout. ^U first, CRs stripped.
say() {
    rm -f "$CAP"
    "$KRCON" "$1" "$CAP" --cmd $'\025\r'"$2"$'\r' >/dev/null 2>&1
    tr -d '\r' < "$CAP" 2>/dev/null
}
phone_up() {
    [ -e /dev/apexrift ] || return 1
    say 6 version | grep -q '^build '
}

declare -A RES
mark() {  # mark <check> <0 green|1 red> <raw text>
    if [ "$2" -eq 0 ]; then RES[$1]=green; else RES[$1]=RED; fi
    printf '  [%s] %s\n' "$1" "${RES[$1]}"
    printf '%s\n' "$3" | sed '/^$/d; s/^/      | /' | head -60
}
refused() { printf '%s' "$1" | grep -q 'perm refused, error 338' && ! printf '%s' "$1" | grep -q ': allowed'; }
allowed() { printf '%s' "$1" | grep -q '^writes to the whole partition: allowed$' && ! printf '%s' "$1" | grep -q 'error 338'; }

checks() {  # every check, against the phone as it is now
    local o j n1 n2
    o="$(say 8 'ufs perm')"
    refused "$o"; mark p0 $? "$o"

    o="$(say 8 'journal 0')"
    printf '%s' "$o" | grep -q '^usage: journal \[n\]' && ! printf '%s' "$o" | grep -q '^journal: '
    mark i0 $? "$o"
    o="$(say 8 'journal 12abc')"
    printf '%s' "$o" | grep -q '^usage: journal \[n\]' && ! printf '%s' "$o" | grep -q '^journal: '
    mark i12abc $? "$o"
    o="$(say 8 'journal 1234567890')"
    printf '%s' "$o" | grep -q '^usage: journal \[n\]' && ! printf '%s' "$o" | grep -q '^journal: '
    mark i10 $? "$o"

    say 8 'kexec' > /dev/null
    say 8 'fw join 99' > /dev/null
    say 8 'insmod nosuch.arxm' > /dev/null
    sleep 2
    j="$(say 14 'journal 60')"
    printf '%s' "$j" | grep -q 'WRN kexec 0 refused: nothing uploaded'
    mark a $? "$(printf '%s' "$j" | grep -E '^journal:|kexec')"
    printf '%s' "$j" | grep -q 'ERR wifi 0 no such scan result'
    mark b $? "$(printf '%s' "$j" | grep -E '^journal:|wifi')"
    printf '%s' "$j" | grep -q 'ERR insmod 60 no such file'
    mark c1 $? "$(printf '%s' "$j" | grep -E '^journal:|insmod')"
    printf '%s' "$j" | grep -q '^  pending [0-9]*  to copy [0-9]*  suppressed [0-9]*  write failures [0-9]*  rotation failures [0-9]*  recovered 0$'
    mark r3 $? "$(printf '%s' "$j" | grep -E '^journal:|^  pending')"
    n1="$(printf '%s' "$j" | sed -n 's/^journal: \(log\/boot-[0-9]*\.txt\)$/\1/p')"
    j="$(say 20 "cat $n1")"
    printf '%s' "$j" | grep -q 'WRN rec 0 kind 1 arg 0x4245474f4e494131'
    mark m2 $? "$(printf '%s' "$j" | grep 'arg 0x4245474f4e494131')"

    # THE LOOP LOG FIRST FIRES 60 s AFTER THE SHELL STARTS. Wait past it.
    sleep 70
    j="$(say 20 "cat $n1")"
    ! printf '%s' "$j" | grep -qE 'rec 0 (recovered after reset: )?kind (8|9) '
    mark s $? "$(printf '%s' "$j" | grep -cE 'kind (8|9) ') kind-8/9 lines in $n1; journal 20:
$(say 12 'journal 20')"

    o="$(say 30 'ufs mount rw')"
    n2="$(say 8 journal | sed -n 's/^journal: \(log\/boot-[0-9]*\.txt\)$/\1/p')"
    [ -n "$n2" ] && [ "$n2" != "$n1" ]
    mark d_rw $? "before: $n1  after ufs mount rw: ${n2:-none}
$(printf '%s' "$o" | grep -E 'MOUNTED|journal')"
    o="$(say 8 'ufs perm')"
    allowed "$o"; mark p_rw $? "$o"

    say 30 'ufs mount' > /dev/null
    o="$(say 8 journal)"
    printf '%s' "$o" | grep -q '^journal: no file -- RAM only'
    mark d_ro $? "$(printf '%s' "$o" | grep -E '^journal:|^  pending')"
    o="$(say 8 'ufs perm')"
    refused "$o"; mark p_ro $? "$o"

    say 30 'ufs mount rw' > /dev/null
    say 14 'ufs umount' > /dev/null
    o="$(say 8 journal)"
    printf '%s' "$o" | grep -q '^journal: no file -- RAM only'
    mark u $? "$(printf '%s' "$o" | grep -E '^journal:|^  pending')"
    o="$(say 8 'ufs perm')"
    refused "$o"; mark p_u $? "$o"
}
ALL="p0 i0 i12abc i10 a b c1 r3 m2 s d_rw p_rw d_ro p_ro u p_u"

swap_in() {  # [--no-build]
    # THE VOLUME MUST BE MOUNTED RW FOR THE SWAP'S KSTAGE. Every fresh boot comes
    # up with the block layer on the ramdisk and the write latch open for the
    # journal only, so begonia-swap.sh's kstage write to /staged.img refuses until
    # userdata is mounted rw. The state is per-boot, so it is reopened before each
    # swap. This opens a latch; it does NOT format -- userdata must already carry
    # an ArFS volume (see the header: this campaign never formats).
    say 8 'ufs mount rw' > /dev/null
    if "$SWAP" "$@" > "$CAP.swap" 2>&1; then
        tail -1 "$CAP.swap"; sleep 3; phone_up; return
    fi
    # A TRANSIENT USB-TX WEDGE takes the phone quiet mid-swap and it recovers on
    # its own -- the restore swap issued right after a BLOCKED has been observed
    # to succeed. Retry once, reusing the image already built, before giving up.
    echo "  swap failed -- the phone may have gone quiet; retrying once"
    tail -2 "$CAP.swap"
    sleep 10
    say 8 'ufs mount rw' > /dev/null
    if "$SWAP" --no-build --force > "$CAP.swap" 2>&1; then
        tail -1 "$CAP.swap"; sleep 3; phone_up; return
    fi
    tail -4 "$CAP.swap"
    return 1
}

echo "=== baseline ==="
restore
python3 tools/check_begonia_journal.py "$B" > "$CAP.rules" \
    || { echo "  baseline: the source breaks a handset rule -- refusing to swap it in"; cat "$CAP.rules"; exit 1; }
swap_in || { echo "  BLOCKED: the swap failed or the phone went quiet"; exit 3; }
cp build-phone/Image "$CLEANIMG" && HAVE_CLEAN=1
BUILDID="$(say 6 version | sed -n 's/^build //p')"
echo "  baseline build: $BUILDID"
# IDLE GROWTH FIRST, on this boot's own log, with nothing typed that mounts.
# The loop log fires at +60, +120 and +180 s of shell uptime, and the swap
# plus this wait covers at least two of those ticks inside the window.
nm="$(say 8 journal | sed -n 's/^journal: \(log\/boot-[0-9]*\.txt\)$/\1/p')"
sz0="$(say 10 'ls log' | awk -v f="${nm#log/}" '$3 == f { print $2 }')"
sleep 180
sz1="$(say 10 'ls log' | awk -v f="${nm#log/}" '$3 == f { print $2 }')"
echo "  idle growth on build $BUILDID: $nm $sz0 -> $sz1 bytes over 180 s"
say 12 'journal 20' | sed 's/^/      | /'; echo
checks
bad=""
for c in $ALL; do [ "${RES[$c]:-}" = green ] || bad="$bad $c"; done
[ -z "$bad" ] || { echo "  baseline: FAIL --$bad"; exit 1; }
echo "  baseline: PASS"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

batch() {  # batch "<title>" "<check> <check> ..." then python edits on stdin
    local title="$1" want="$2" miss=""
    restore
    python3 - "$B" || { echo "  $title: did not apply"; survived=$((survived+1)); return; }
    echo "=== $title (must turn red: $want) ==="
    unset RES; declare -gA RES
    if ! swap_in; then echo "  BLOCKED: the swap failed or the phone went quiet"; exit 3; fi
    checks
    for c in $want; do [ "${RES[$c]:-}" = RED ] || miss="$miss $c"; done
    if [ -z "$miss" ]; then echo "  killed"; killed=$((killed+1))
    else echo "  SURVIVED -- still green:$miss"; survived=$((survived+1)); fi
}

batch "HB1: kexec refusal not journalled; journal 0 accepted; no boot boundary; gate always allows" "a i0 m2 r3 p0" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
for old, new in (
    ('        jr_event(JR_WARN, "kexec", 0, "refused: nothing uploaded")\n', ''),
    ('        if jv == 0 { jbad = 1 }\n', ''),
    ('        jr_set_boot_seq(rec_seq_now())\n', ''),
    ('    if beg_ufs_hand_rw != 0 { return 1 }\n', '    if 1 == 1 { return 1 }\n'),
):
    assert s.count(old) == 1, old
    s = s.replace(old, new)
open(p, 'w').write(s)
PY

batch "HB2: fw join failure not journalled; 12abc accepted; kinds 8/9 not skipped; the flag survives a remount and the ramdisk" "b i12abc s p_ro p_u" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
for old, new in (
    ('    beg_sh_line(why)\n    jr_event(JR_ERR, "wifi", 0, why)\n', '    beg_sh_line(why)\n'),
    ('        if load8(je2) != 0 { jbad = 1 }\n', ''),
    ('        jr_rec_skip_kind(8)\n        jr_rec_skip_kind(9)\n', ''),
    ('            // `rw` branch below starts a new one.\n            beg_ufs_hand_rw = 0\n',
     '            // `rw` branch below starts a new one.\n'),
    ('    beg_ufs_hand_rw = 0\n    if bd_use_ram() == 0 {', '    if bd_use_ram() == 0 {'),
):
    assert s.count(old) == 1, old
    s = s.replace(old, new)
open(p, 'w').write(s)
PY

batch "HB3: ufs mount does not detach; ten digits accepted; the flag is never set" "d_rw i10 p_rw" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
for old, new in (
    ('            // successful branch below starts a fresh log on the new volume.\n            jr_detach()\n',
     '            // successful branch below starts a fresh log on the new volume.\n'),
    ('        if je2 - args > 9 { jbad = 1 }\n', ''),
    ('                beg_ufs_hand_rw = 1\n', '                beg_ufs_hand_rw = 0\n'),
):
    assert s.count(old) == 1, old
    s = s.replace(old, new)
open(p, 'w').write(s)
PY

echo "=== $killed killed / $survived survived ==="
[ "$survived" -eq 0 ]
