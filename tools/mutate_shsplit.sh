#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the two-shell split in boards/begonia/begonia.kr.
#
# THIS CAMPAIGN EXISTS BECAUSE THE SPLIT IS INVISIBLE FROM ONE SESSION. Panel-
# only use behaves identically whether the state is shared or per-session, and
# so does cable-only use; every defect the split fixed lives in the interleaving
# of the two. `shtest` asserts on that interleaving -- and an assertion about an
# interleaving is exactly the kind that can pass because the thing it names
# never happened, rather than because it was prevented.
#
# So each mutant below puts back ONE piece of the old shared state -- one line
# buffer, one escape state machine, one CRLF flag, one history ring, one cursor,
# one length, one output sink -- and the run must show `shtest FAILED` become
# non-zero. A mutant that still reports zero failures means the cases naming
# that piece were measuring nothing.
#
# Each round is a full build + fastboot flash + console read on the handset,
# about ninety seconds. There is no shorter way: begonia.kr does not build for
# any host target, and the sessions are defined by a framebuffer and a USB
# endpoint that QEMU does not have.
#
# SAFE TO RUN. Every mutant is confined to the shell's own line-editing state;
# none of them touches storage, the radio, or the PMIC.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" flash || exit 5
cd "$DIR" || exit 1
F=boards/begonia/begonia.kr
BK=/tmp/begonia_shsplit.orig
cp "$F" "$BK"
restore() { cp "$BK" "$F"; }
trap restore EXIT

KRCON="$(tools/build-krconsole.sh)" || exit 1
KILLED=0; SURVIVED=0
OUT=/tmp/mut-sh-out.txt

# Run shtest on the handset and return its failure count, or the empty string if
# the console never answered.
#
# `grep -a` IS NOT OPTIONAL HERE. The capture is a raw console log and several
# mutants make the shell emit bytes grep reads as binary -- at which point it
# prints "binary file matches" and NO LINES, the failure count comes back empty,
# and a mutant that reported eighteen specific failures is recorded as "the
# shell stopped answering at all". M5 and M6 were logged that way for two whole
# campaigns. The mutants were being killed the entire time; the harness was
# throwing the evidence away.
shtest_fails() {
    # ^U FIRST. Several of the mutants below leave the line buffer in a state
    # where the next command is APPENDED to whatever is already there -- that is
    # the defect they reintroduce -- so a bare `shtest` reaches the parser as
    # one long unknown word and the mutant reads as "the shell died" rather than
    # as the specific failures it causes. Discarding the line first is what makes
    # the difference between a kill that says something and a kill that does not.
    "$KRCON" 45 "$OUT" --cmd $'\025\rshtest\r' --delay 5 >/dev/null 2>&1
    grep -a -m1 'shtest FAILED' "$OUT" | grep -o '[0-9]*$'
}

run_case() {
    local name="$1"
    tools/begonia-cycle.sh >/tmp/mut-sh-cycle.txt 2>&1 || {
        echo "  $name: CYCLE FAILED"; SURVIVED=$((SURVIVED+1)); return; }
    local f; f="$(shtest_fails)"
    if [ -z "$f" ]; then
        echo "  $name: killed (the shell stopped answering at all)"
        KILLED=$((KILLED+1))
    elif [ "$f" -eq 0 ]; then
        echo "  $name: SURVIVED -- shtest still reports 0 failures"
        SURVIVED=$((SURVIVED+1))
    else
        echo "  $name: killed ($f cases failed)"
        grep -a 'FAIL:' "$OUT" | head -4 | sed 's/^/      /'
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline ==="
restore
tools/begonia-cycle.sh >/tmp/mut-sh-cycle.txt 2>&1 || { echo "  baseline: CYCLE FAILED"; exit 1; }
BASE_F="$(shtest_fails)"
BASE_P="$(grep -a -m1 'shtest passed' "$OUT" | grep -o '[0-9]*$')"
echo "  baseline: $BASE_P passed, ${BASE_F:-?} failed"
# A BASELINE THAT DOES NOT RUN MAKES EVERY KILL BELOW MEANINGLESS -- a mutant
# "killed" because the console was silent proves nothing about the assertions.
[ -n "$BASE_F" ] || { echo "  baseline: FAIL -- shtest did not report"; exit 1; }
[ "$BASE_F" -eq 0 ] || { echo "  baseline: FAIL -- clean tree already fails"; exit 1; }
[ -n "$BASE_P" ] && [ "$BASE_P" -ge 30 ] || { echo "  baseline: FAIL -- too few cases ran"; exit 1; }
echo "  baseline: PASS"

[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# M1 -- one line buffer for both sessions, which is what it was.
echo "=== M1: both sessions share slot 0 of the line buffer ==="
restore
sed -i 's|^fn beg_sh_buf(uint64 sess) -> uint64 { return beg_sh_bufs + sess \* BEG_SH_CAP }$|fn beg_sh_buf(uint64 sess) -> uint64 { return beg_sh_bufs + 0 * BEG_SH_CAP }|' "$F"
grep -q 'beg_sh_bufs + 0 \* BEG_SH_CAP' "$F" || { echo "  M1 did not apply"; exit 2; }
run_case M1

# M2 -- one escape state machine. A byte from the cable arriving between the
# panel's '[' and its 'A' consumed the arrow.
echo "=== M2: one escape state machine ==="
restore
sed -i 's|beg_sh_esc\[sess\]|beg_sh_esc[0]|g' "$F"   # lines: 11
grep -q 'beg_sh_esc\[0\]' "$F" || { echo "  M2 did not apply"; exit 2; }
run_case M2

# M3 -- one CRLF-suppression flag. The panel's CR swallowed the cable's LF, so
# a command typed down the cable never ran.
echo "=== M3: one CRLF flag ==="
restore
sed -i 's|beg_sh_lastcr\[sess\]|beg_sh_lastcr[0]|g' "$F"   # lines: 4
grep -q 'beg_sh_lastcr\[0\]' "$F" || { echo "  M3 did not apply"; exit 2; }
run_case M3

# M4 -- one history ring. Up on the panel offered back what a script had run.
echo "=== M4: one history ring ==="
restore
sed -i 's|^    return BEG_HIST + sess \* BEG_HIST_MAX \* BEG_HIST_CAP$|    return BEG_HIST + 0 * BEG_HIST_MAX * BEG_HIST_CAP|' "$F"
grep -q 'BEG_HIST + 0 \* BEG_HIST_MAX' "$F" || { echo "  M4 did not apply"; exit 2; }
run_case M4

# M5 -- one cursor position.
echo "=== M5: one cursor ==="
restore
sed -i 's|beg_sh_pos\[sess\]|beg_sh_pos[0]|g' "$F"   # lines: 36
grep -q 'beg_sh_pos\[0\]' "$F" || { echo "  M5 did not apply"; exit 2; }
run_case M5

# M6 -- one line length.
echo "=== M6: one line length ==="
restore
sed -i 's|beg_sh_len\[sess\]|beg_sh_len[0]|g' "$F"   # lines: 27
grep -q 'beg_sh_len\[0\]' "$F" || { echo "  M6 did not apply"; exit 2; }
run_case M6

# M7 -- the sink stops routing: every byte goes down the cable whoever it was
# for. This is the half of the split that is about output rather than input.
#
# M7 SURVIVED THE FIRST CAMPAIGN, and that is why it is worth reading. The
# routing case probed with a carriage return, and CR sets a column to zero
# rather than advancing it -- so "the cable's column did not move" compared zero
# against zero and held whether or not the byte had been routed. The assertion
# named the right thing and measured nothing. It probes with a printable byte
# now, which is the only kind whose arrival differs from its absence.
echo "=== M7: the sink no longer withholds from the cable ==="
restore
sed -i 's|^    if beg_sink != BEG_SINK_PANEL {$|    if beg_sink != 99 {|' "$F"
grep -q 'if beg_sink != 99 {' "$F" || { echo "  M7 did not apply"; exit 2; }
run_case M7

# M8 -- the other half of the same branch: the panel stops being spared. Without
# this, a beg_putc that painted every byte onto the screen whoever it was for
# would go unnoticed, and that is the direction the `diag` complaint came from.
echo "=== M8: the sink no longer withholds from the panel ==="
restore
sed -i 's|^    if beg_sink != BEG_SINK_USB {$|    if beg_sink != 99 {|' "$F"
grep -q 'if beg_sink != 99 {' "$F" || { echo "  M8 did not apply"; exit 2; }
run_case M8

# M9 -- `clear` from the cable goes back to blanking the panel's grid too.
echo "=== M9: clear from the cable wipes the panel as well ==="
restore
sed -i 's|^fn beg_do_clear() {$|fn beg_do_clear() {\n    uint64 mz = 0\n    while mz < 3283 { store8(SCR_BUF + mz, 32)  mz = mz + 1 }|' "$F"
grep -q 'while mz < 3283' "$F" || { echo "  M9 did not apply"; exit 2; }
run_case M9

# PUT THE REAL BUILD BACK ON THE HANDSET. Restoring the source is not enough:
# the last mutant is still flashed, and a phone left running a shell whose two
# sessions silently share a line buffer is the exact state this campaign exists
# to rule out.
restore
echo "=== reflashing the unmutated build ==="
tools/begonia-cycle.sh >/tmp/mut-sh-cycle.txt 2>&1 || echo "  REFLASH FAILED -- the phone still has a mutant"
echo "=== $KILLED killed / $SURVIVED survived ==="
[ "$SURVIVED" -eq 0 ]
