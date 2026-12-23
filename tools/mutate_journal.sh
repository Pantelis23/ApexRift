#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the journal's Task 4 round 1 checks, the ones that need no
# handset: the new tests/jrtest.kr rows (core/journal.kr, run in QEMU) and the
# handset rules tools/check_begonia_journal.py reads from begonia.kr's source.
#
# A MUTANT IS KILLED ONLY BY THE CHECK IT WAS WRITTEN FOR. Each name starts
# with the row or rule it targets in brackets. A jrtest mutant counts as killed
# only if every named row prints `JRTEST FAIL: <row>`, and a structural mutant
# only if the checker prints `FAIL <rule>`. A mutant that turns something else
# red while the named check stays green is reported as SURVIVED. That is what
# this campaign exists to show: the named check can fail.
#
# The handset half (the runtime checks on the phone) is
# tools/mutate_begonia_journal.sh. It needs the cable and a hot swap per
# mutant, so it is kept separate from this one, which needs neither.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/core/journal.kr"
B="$DIR/boards/begonia/begonia.kr"
IMG="$DIR/build-mutjr.img"
OUT="$(mktemp)"
BAKF="$(mktemp)"; cp "$F" "$BAKF"
BAKB="$(mktemp)"; cp "$B" "$BAKB"
restore() { cp "$BAKF" "$F"; cp "$BAKB" "$B"; }
trap 'restore; rm -f "$BAKF" "$BAKB" "$OUT" "$IMG"' EXIT
killed=0; survived=0; noop=0

run_jrtest() {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >"$OUT.build" 2>&1 || return 2
    printf '\njrtest\npoweroff\n' | timeout 150 qemu-system-x86_64 -m 1024 -no-reboot \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' > "$OUT"
}

echo "=== baseline ==="
restore
run_jrtest || { echo "  baseline: BUILD FAILED"; exit 1; }
grep -a 'JRTEST' "$OUT" | sed 's/^/  /'
grep -aqx 'JRTEST OK' "$OUT" || { echo "  baseline: FAIL -- a clean tree does not pass jrtest"; exit 1; }
python3 "$DIR/tools/check_begonia_journal.py" "$B" > "$OUT.s" 2>&1 \
    || { echo "  baseline: FAIL -- the clean begonia.kr breaks a rule"; sed 's/^/    /' "$OUT.s"; exit 1; }
echo "  baseline: jrtest OK, $(grep -c '^PASS' "$OUT.s") handset rules PASS"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

mutate () {  # mutate <file> "[row,row] description" <old> <new>
    restore
    local file="$1" name="$2" old="$3" new="$4" before after rows r miss=""
    rows="$(printf '%s' "$name" | sed -n 's/^\[\([^]]*\)\].*/\1/p' | tr ',' ' ')"
    before=$(md5sum "$file" | cut -d' ' -f1)
    python3 - "$file" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
if s.count(sys.argv[2]) != 1:
    sys.exit(3)
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    after=$(md5sum "$file" | cut -d' ' -f1)
    echo "--- $name"
    if [ "$before" = "$after" ]; then
        echo "  NO-OP (anchor missing or ambiguous)"; noop=$((noop+1)); return
    fi
    if [ "$file" = "$F" ]; then
        if ! run_jrtest; then
            echo "  SURVIVED -- the mutant did not build, so no row was measured"
            grep -m2 'error' "$OUT.build" | sed 's/^/    /'
            survived=$((survived+1)); return
        fi
        grep -a 'JRTEST' "$OUT" | sed 's/^/    /'
        grep -aq 'JRTEST' "$OUT" || echo "    (the kernel never reported: no row ran, so none can count as red)"
        for r in $rows; do grep -aqxF "JRTEST FAIL: $r" "$OUT" || miss="$miss $r"; done
    else
        python3 "$DIR/tools/check_begonia_journal.py" "$B" > "$OUT.s" 2>&1
        grep -v '^PASS' "$OUT.s" | sed 's/^/    /'
        for r in $rows; do grep -q "^FAIL $r:" "$OUT.s" || miss="$miss $r"; done
    fi
    if [ -z "$miss" ]; then echo "  killed"; killed=$((killed+1))
    else echo "  SURVIVED -- still green:$miss"; survived=$((survived+1)); fi
}

echo "=== jrtest rows (core/journal.kr) ==="
mutate "$F" "[skip-nothing-queued,skip-nothing-flushed] a skipped kind is queued anyway" \
'                if jr_rec_skipped(kind) == 0 {' \
'                if 1 == 1 {'
mutate "$F" "[skip-kind-64-up-not-wrapped] the kind range guard is dropped" \
'fn jr_rec_skip_kind(uint64 kind) {
    if kind >= 64 { return }' \
'fn jr_rec_skip_kind(uint64 kind) {'
mutate "$F" "[skip-still-seen,over-seen-caught-up,over-nothing-left-to-copy] the live pull does not advance jr_rec_seen" \
'            jr_rec_seen = jr_pull_range(JR_REC_LIVE, jr_rec_seen + 1, pull_to)' \
'            jr_pull_range(JR_REC_LIVE, jr_rec_seen + 1, pull_to)'
mutate "$F" "[cap-recseq-covers-older,cap-nothing-left-behind] a first start walks from the record's floor again" \
'            if cap_floor > floor { floor = cap_floor }' \
'            if cap_floor > floor { floor = floor }'
mutate "$F" "[cap-recovered-one-ring,win-still-one-ring] the first-start window is one entry short" \
'                if n >= JR_RING_CAP { return s }' \
'                if n >= JR_RING_CAP - 1 { return s }'
mutate "$F" "[win-old-entry-inside-window] the window counts raw sequence numbers again" \
'            if jr_rec_skipped(load32(e + RE_KIND)) == 0 {
                n = n + 1
                if n >= JR_RING_CAP { return s }' \
'            if 1 == 1 {
                n = n + 1
                if n >= JR_RING_CAP { return s }'
mutate "$F" "[bnd-one-recovered,live-only-recovered-zero] recovered counts live lines too" \
'                    if f == JR_REC_RECOVERED {
                        jr_pull_recovered = jr_pull_recovered + 1
                    }' \
'                    jr_pull_recovered = jr_pull_recovered + 1'
mutate "$F" "[bnd-this-boot-live,bnd-this-boot-not-recovered] the boundary is one entry late" \
'                        if s <= jr_boot_seq { f = JR_REC_RECOVERED }' \
'                        if s <= jr_boot_seq + 1 { f = JR_REC_RECOVERED }'
mutate "$F" "[bnd-earlier-boot-recovered] the boundary entry itself is called live" \
'                        if s <= jr_boot_seq { f = JR_REC_RECOVERED }' \
'                        if s < jr_boot_seq { f = JR_REC_RECOVERED }'
mutate "$F" "[rp-nothing-pulled-twice,rp-flushed-once,rp-line-exactly-once] a restart walks from log/recseq again" \
'            if jr_rec_seen + 1 > pull_lo { pull_lo = jr_rec_seen + 1 }' \
'            if jr_rec_seen + 1 > pull_lo { pull_lo = pull_lo }'
mutate "$F" "[skip-other-kind-still-flushed] every kind is skipped" \
'    return (jr_rec_skip_mask >> kind) & 1' \
'    return 1'
# NOT `now_seq - 1`: with now_seq 0 at x86_64's boot-time jr_start that
# underflows, the pull loop never ends, and the kernel never reaches the shell,
# so no row runs and the mutant proves nothing about these rows.
mutate "$F" "[bnd-one-recovered,bnd-both-flushed] the boot walk starts one entry late" \
'        uint64 pulled_to = jr_pull_range(JR_REC_RECOVERED, pull_lo, now_seq)' \
'        uint64 pulled_to = jr_pull_range(JR_REC_RECOVERED, pull_lo + 1, now_seq)'
mutate "$F" "[rp-pulled-not-written,rp-two-pending] the storm bound is dropped" \
'    if now - jr_last_try < bound { jr_busy = 0; return 0 }' \
'    if 0 == 1 { jr_busy = 0; return 0 }'
mutate "$F" "[rp-restart-new-file] a detach leaves the journal open" \
'fn jr_detach() {
    jr_open = 0' \
'fn jr_detach() {
    jr_open = jr_open'
mutate "$F" "[cap-start,bnd-start] jr_start refuses a mounted volume" \
'    if fs_ready == 0 {
        jr_wfail = jr_wfail + 1' \
'    if fs_ready != 0 {
        jr_wfail = jr_wfail + 1'

# --- the final fix wave -----------------------------------------------------
mutate "$F" "[rst-restarted-sequence-still-recovers,rst-recseq-claims-only-what-it-covered] a restarted record sequence is not noticed" \
'        if last > now_seq {
            had_file = 0
            last = 0
        }' \
'        if last > now_seq + 1000000 {
            had_file = 0
            last = 0
        }'
mutate "$F" "[over-rest-not-suppressed,over-rest-still-to-copy,over-seen-stops-where-the-ring-did,over-rest-flushed-next-time] the pull walks past what the ring refused" \
'                    // THE RING IS FULL: STOP, DO NOT DROP. See the header.
                    if jr_count >= JR_RING_CAP { return s - 1 }
                    uint64 took = jr_event_rec(f, kind, code, arg)
                    if took == 0 { return s - 1 }' \
'                    uint64 took = jr_event_rec(f, kind, code, arg)'
mutate "$F" "[over-rest-not-suppressed] a deferred entry is counted as suppressed" \
'                    if jr_count >= JR_RING_CAP { return s - 1 }' \
'                    if 0 == 1 { return s - 1 }'
mutate "$F" "[over-seen-stops-where-the-ring-did,over-seen-not-ahead-of-the-queue] the recovery walk claims the whole range" \
'        jr_rec_seen = pulled_to' \
'        jr_rec_seen = now_seq'
mutate "$F" "[over-rest-flushed-next-time] the live pull claims the whole range" \
'            jr_rec_seen = jr_pull_range(JR_REC_LIVE, jr_rec_seen + 1, pull_to)' \
'            jr_pull_range(JR_REC_LIVE, jr_rec_seen + 1, pull_to)
            jr_rec_seen = pull_to'
mutate "$F" "[over-rest-still-to-copy] the to-copy walk counts nothing" \
'        if rec_slot_holds(s) != 0 {
            uint64 e = rec_entry(s % slots)
            if load64(e + RE_SEQ) == s {
                if jr_rec_skipped(load32(e + RE_KIND)) == 0 { n = n + 1 }' \
'        if 0 == 1 {
            uint64 e = rec_entry(s % slots)
            if load64(e + RE_SEQ) == s {
                if jr_rec_skipped(load32(e + RE_KIND)) == 0 { n = n + 1 }'
mutate "$F" "[over-rest-still-to-copy,over-nothing-left-to-copy] the to-copy walk starts one entry low" \
'    uint64 s = jr_rec_seen + 1
    uint64 floor = 0' \
'    uint64 s = jr_rec_seen
    uint64 floor = 0'
mutate "$F" "[ue-code-zero-line-ends-at-the-arg,ue-no-invented-explanation] a milestone line invents an explanation again" \
'    if code != 0 {
        cstr_append(out, " ", cap)
        cstr_append(out, ar_strerror(code), cap)
    }' \
'    cstr_append(out, " ", cap)
    cstr_append(out, ar_strerror(code), cap)'
mutate "$F" "[ue-real-code-keeps-its-message] a real code loses its message" \
'    if code != 0 {
        cstr_append(out, " ", cap)
        cstr_append(out, ar_strerror(code), cap)
    }' \
'    if code == 0 {
        cstr_append(out, " ", cap)
        cstr_append(out, ar_strerror(code), cap)
    }'
mutate "$F" "[log-lookup-fault-is-ram-only,log-lookup-fault-recorded-once] a root-directory fault reads as `log/ is absent`" \
'    if fs_resolve(1, "log") == 0 {
        if ar_errno() != E_NOENT {' \
'    if fs_resolve(1, "log") == 0 {
        if 0 == 1 {'
mutate "$F" "[mdc-established-start-writes-ten] the blind mkdir on every boot is back" \
'    if fs_resolve(1, "log") == 0 {
        if ar_errno() != E_NOENT {
            jr_wfail = jr_wfail + 1
            rec_event(REC_KIND_JOURNAL, E_JR_WRITE, 0)
            return 0
        }' \
'    if 1 == 1 {
        if 0 == 1 {
            jr_wfail = jr_wfail + 1
            rec_event(REC_KIND_JOURNAL, E_JR_WRITE, 0)
            return 0
        }'
mutate "$F" "[rot-refused-unlink-counted] a rotation that could not remove its file says nothing" \
'        if fs_unlink(1, old) == 0 {
            if ar_errno() != E_NOENT { jr_rot_fail = jr_rot_fail + 1 }
        }' \
'        fs_unlink(1, old)'
mutate "$F" "[rot-not-counted-as-a-write-failure] a rotation failure is reported as a write failure" \
'            if ar_errno() != E_NOENT { jr_rot_fail = jr_rot_fail + 1 }' \
'            if ar_errno() != E_NOENT { jr_wfail = jr_wfail + 1 }'
mutate "$F" "[cfg-skip-mask-survives-a-reset] a test reset wipes the board skip mask again" \
'fn jr_reset_for_test() {
    jr_boot_seq = 0' \
'fn jr_reset_for_test() {
    jr_rec_skip_mask = 0
    jr_boot_seq = 0'

echo "=== handset rules (boards/begonia/begonia.kr, read from source) ==="
mutate "$B" "[hand-gate-refuses-with-338] the gate passes when the flag is clear" \
'    if beg_ufs_hand_rw != 0 { return 1 }' \
'    if beg_ufs_hand_rw == 0 { return 1 }'
mutate "$B" "[mkfs-needs-hand-rw] the mkfs handler skips the hand gate" \
'            if beg_ufs_hand_rw_ok("ufs", "refused, error") == 0 { return 0 }
' \
''
mutate "$B" "[wtest-needs-hand-rw] the wtest handler skips the hand gate" \
'            if beg_ufs_hand_rw_ok("ufs", "wtest refused, error") == 0 { return 0 }
' \
''
mutate "$B" "[hand-rw-set-only-by-mount-rw] the boot journal grants hand writes" \
'    bdufs_unlock()
    // BEG_TICK_HZ, THE SAME NUMBER a64_timer_start WAS GIVEN' \
'    bdufs_unlock()
    beg_ufs_hand_rw = 1
    // BEG_TICK_HZ, THE SAME NUMBER a64_timer_start WAS GIVEN'
mutate "$B" "[hand-rw-cleared-on-remount-and-ramdisk] going back to the ramdisk keeps the flag" \
'    beg_ufs_hand_rw = 0
    if bd_use_ram() == 0 { fs_ready = 0  return 1 }' \
'    if bd_use_ram() == 0 { fs_ready = 0  return 1 }'
mutate "$B" "[mkfs-detaches-then-restarts] the mkfs handler never restarts the journal" \
'            if jr_start(sys_ticks(), BEG_TICK_HZ) == 0 {
                beg_sh_err_print(' \
'            if 0 == 1 {
                beg_sh_err_print('
mutate "$B" "[detach-before-every-volume-switch] ufs umount does not detach" \
'            // until a `ufs mount rw` gives it real storage again.
            jr_detach()
' \
'            // until a `ufs mount rw` gives it real storage again.
'
mutate "$B" "[jr-start-failure-relocks-and-leaves] a failed jr_start leaves the latch open" \
'        bdufs_lock()
        uint64 r3 = beg_back_to_ramdisk()' \
'        uint64 r3 = beg_back_to_ramdisk()'
mutate "$B" "[journal-failure-printed-not-journalled] a failed jr_start journals itself" \
'        beg_sh_err_print("  error", E_JR_WRITE)' \
'        jr_event(JR_ERR, "journal", E_JR_WRITE, "could not start")'
mutate "$B" "[mount-failure-falls-back-to-ramdisk] a failed ufs mount keeps the dead backend" \
'                if bd_backend() == BD_BACKEND_UFS {
                    uint64 mfr' \
'                if 0 == 1 {
                    uint64 mfr'
mutate "$B" "[journal-needs-a-ticking-timer] a stuck tick is not refused" \
'    if beg_clock_ok() == 0 {
        beg_sh_line("journal: the timer' \
'    if 0 == 1 {
        beg_sh_line("journal: the timer'
# THE SPIN LIVES IN beg_clock_ok NOW (health.kr's hl_start asks the same
# question), so the rule spans two functions and needs a mutant at each end.
# Without the wait the answer is taken from a tick that has had no time to
# move, and every boot reads as tickless.
mutate "$B" "[journal-needs-a-ticking-timer] the clock test does not wait for a tick" \
'            while sys_ticks() == t0 && a64_cntvct() < tend { }' \
'            uint64 _unused_tend = tend'
mutate "$B" "[kstage-reuses-the-journal-mount] kstage never notices the journal's mount" \
'    if bd_backend() == BD_BACKEND_UFS { ks_reuse = 1 }' \
'    if 0 == 1 { ks_reuse = 1 }'
mutate "$B" "[no-format-on-boot-paths] the boot journal formats a volume that will not mount" \
'    if fs_mount() == 0 {
        uint64 c2 = ar_errno()' \
'    if fs_mount() == 0 {
        fs_mkfs()
        uint64 c2 = ar_errno()'
mutate "$B" "[journal-flushes-before-the-jump] nothing flushes before kstage can jump" \
'    while sys_ticks() - fstart < fneed && a64_cntvct() < fend { }
    jr_flush(sys_ticks())
}' \
'}'
mutate "$B" "[journal-flushes-before-the-jump] the pre-jump flush does not wait out the storm bound" \
'    while sys_ticks() - fstart < fneed && a64_cntvct() < fend { }
    jr_flush(sys_ticks())' \
'    jr_flush(sys_ticks())'
mutate "$B" "[journal-failure-printed-not-journalled] a failed jr_start journals itself under another label" \
'        beg_sh_err_print("  error", E_JR_WRITE)' \
'        beg_sh_err("journal", "  could not start, error", E_JR_WRITE)'
mutate "$B" "[format-print-comes-after-the-gates] the format announces itself before the gate" \
'            beg_sh_nl()
            if bd_backend() != BD_BACKEND_UFS {
                beg_sh_line("refused: the block layer is not on UFS")' \
'            beg_sh_nl()
            beg_sh_dec("formatting blocks 0..", bdufs_blocks() - 1)
            if bd_backend() != BD_BACKEND_UFS {
                beg_sh_line("refused: the block layer is not on UFS")'
mutate "$B" "[mkfs-confirm-only-in-the-hand-gated-format] an automatic path may format a persistent volume" \
'    bdufs_unlock()
    // BEG_TICK_HZ, THE SAME NUMBER a64_timer_start WAS GIVEN' \
'    bdufs_unlock()
    fs_mkfs_confirm = 1
    // BEG_TICK_HZ, THE SAME NUMBER a64_timer_start WAS GIVEN'
mutate "$B" "[no-named-error-without-a-note] beg_sh_err prints without journalling" \
'    beg_sh_err_print(label, code)
    beg_sh_err_note(cmd, code)' \
'    beg_sh_dec(label, code)
    beg_sh_line(ar_strerror(code))'
mutate "$B" "[net-arsh-keeps-its-note,no-named-error-without-a-note] net arsh drops its note" \
'                beg_sh_err_note("net", acode)
' \
''
# The checker must SAY when it cannot read the file. test.sh's count row turns
# that single `FAIL parse` line into a red "only 1 handset journal rules were
# evaluated", which is what keeps a checker that stopped parsing from passing
# quietly.
mutate "$B" "[parse] the function the rules read has been renamed" \
'fn beg_journal_volume() {' \
'fn beg_journal_volume_renamed() {'
mutate "$B" "[run-remote-spin-flushes] the remote-run spin never flushes" \
'        jr_flush(sys_ticks())
        if (spins & 0x3FF) == 0 {' \
'        if (spins & 0x3FF) == 0 {'
mutate "$B" "[perm-asks-the-same-gate-and-writes-nothing] the probe reads the flag itself" \
'            if beg_ufs_hand_rw_ok("ufs", "perm refused, error") == 0 { return 0 }' \
'            if beg_ufs_hand_rw == 0 { return 0 }'
mutate "$B" "[perm-asks-the-same-gate-and-writes-nothing] the probe opens the latch" \
'            beg_sh_line("writes to the whole partition: allowed")' \
'            bdufs_unlock()
            beg_sh_line("writes to the whole partition: allowed")'
mutate "$B" "[tick-refusal-is-coded-and-journalled] the no-timer refusal only prints" \
'        jr_event(JR_ERR, "timer", E_SH_JR_NO_TICK, ar_strerror(E_SH_JR_NO_TICK))
' \
''
mutate "$B" "[tick-refusal-is-coded-and-journalled] the no-timer code is renumbered" \
'static uint64 E_SH_JR_NO_TICK = 339' \
'static uint64 E_SH_JR_NO_TICK = 337'

# THE PHONE'S fsck (ArFS integrity stage 1, Task 8). On a normal boot the latch is
# open for the journal, so the hand gate is the only thing between `fsck fix` and
# the owner's volume; and the sweep must pet the watchdog and put the old tick
# back. The probe mutant runs a fix inside `ufs perm`: only the probe list's
# 'fsck_run(' entry can see it.
mutate "$B" "[fsck-fix-needs-hand-rw] the gate runs after the fix" \
'        if fix != 0 && bd_backend() == BD_BACKEND_UFS {
            if beg_ufs_hand_rw_ok("fsck", "fsck fix refused, error") == 0 { return 0 }
        }
        uint64 ftick = fsck_tick_fn
        fsck_tick_fn = fn_addr("begonia_wdt_pet")
        if fix != 0 {
            // fsck_run(FIX) prints `fsck: repair confirmed clean` itself on a clean re-check.
            uint64 fr = fsck_run(FSCK_MODE_FIX)' \
'        uint64 ftick = fsck_tick_fn
        fsck_tick_fn = fn_addr("begonia_wdt_pet")
        if fix != 0 {
            // fsck_run(FIX) prints `fsck: repair confirmed clean` itself on a clean re-check.
            uint64 fr = fsck_run(FSCK_MODE_FIX)
            if fix != 0 && bd_backend() == BD_BACKEND_UFS {
                if beg_ufs_hand_rw_ok("fsck", "fsck fix refused, error") == 0 { return 0 }
            }'
mutate "$B" "[fsck-fix-needs-hand-rw] the fix skips the gate" \
'        if fix != 0 && bd_backend() == BD_BACKEND_UFS {
            if beg_ufs_hand_rw_ok("fsck", "fsck fix refused, error") == 0 { return 0 }
        }
' \
''
mutate "$B" "[fsck-fix-needs-hand-rw] the gate refuses and falls through to the fix" \
'            if beg_ufs_hand_rw_ok("fsck", "fsck fix refused, error") == 0 { return 0 }' \
'            if beg_ufs_hand_rw_ok("fsck", "fsck fix refused, error") == 0 { }'
mutate "$B" "[fsck-pets-watchdog] the sweep never points the tick at the watchdog" \
'        uint64 ftick = fsck_tick_fn
        fsck_tick_fn = fn_addr("begonia_wdt_pet")
' \
'        uint64 ftick = fsck_tick_fn
'
mutate "$B" "[fsck-pets-watchdog] the fix leaves the tick pointing at the pet" \
'            uint64 fr = fsck_run(FSCK_MODE_FIX)
            fsck_tick_fn = ftick
' \
'            uint64 fr = fsck_run(FSCK_MODE_FIX)
'
mutate "$B" "[fsck-pets-watchdog] the check leaves the tick pointing at the pet" \
'        uint64 cr = fsck_run(FSCK_MODE_CHECK)
        fsck_tick_fn = ftick
' \
'        uint64 cr = fsck_run(FSCK_MODE_CHECK)
'
# Task 8 review I-1: a restore moved INTO the error branch runs only when the
# run failed, so the clean path returns with the tick still on the pet.
mutate "$B" "[fsck-pets-watchdog] the fix restores the tick only when it did not end clean" \
'            fsck_tick_fn = ftick
            if fr != 0 { beg_sh_err("fsck", "fsck fix, error", fsck_fix_report(fr)) }' \
'            if fr != 0 { fsck_tick_fn = ftick  beg_sh_err("fsck", "fsck fix, error", fsck_fix_report(fr)) }'
mutate "$B" "[fsck-pets-watchdog] the check restores the tick only when it could not run" \
'        fsck_tick_fn = ftick
        if cr == FSCK_ERR { beg_sh_err("fsck", "fsck, error", ar_errno()) }' \
'        if cr == FSCK_ERR { fsck_tick_fn = ftick  beg_sh_err("fsck", "fsck, error", ar_errno()) }'
# Final review round 2: a check that found problems names the next step (552).
mutate "$B" "[fsck-check-names-next-step] a check that found problems says nothing" \
'        if cr != FSCK_ERR && cr != 0 { beg_sh_err("fsck", "fsck found problems, error", E_FSCK_FOUND) }
' \
''
mutate "$B" "[fsck-check-names-next-step] the found line reports errno, not E_FSCK_FOUND" \
'        if cr != FSCK_ERR && cr != 0 { beg_sh_err("fsck", "fsck found problems, error", E_FSCK_FOUND) }' \
'        if cr != FSCK_ERR && cr != 0 { beg_sh_err("fsck", "fsck found problems, error", ar_errno()) }'
mutate "$B" "[fsck-check-names-next-step] the found line runs only for one result" \
'        if cr != FSCK_ERR && cr != 0 { beg_sh_err("fsck", "fsck found problems, error", E_FSCK_FOUND) }' \
'        if cr == 1 { beg_sh_err("fsck", "fsck found problems, error", E_FSCK_FOUND) }'
mutate "$B" "[fsck-check-names-next-step] the found line sits under a condition that can skip it" \
'        if cr != FSCK_ERR && cr != 0 { beg_sh_err("fsck", "fsck found problems, error", E_FSCK_FOUND) }' \
'        if fix == 0 {
    if cr != FSCK_ERR && cr != 0 { beg_sh_err("fsck", "fsck found problems, error", E_FSCK_FOUND) }
        }'
# Task 8 review M-1: the refusal is journalled under the command that was typed.
mutate "$B" "[hand-gate-journals-the-typed-command] a refused repair is journalled under ufs" \
'beg_ufs_hand_rw_ok("fsck", "fsck fix refused, error")' \
'beg_ufs_hand_rw_ok("ufs", "fsck fix refused, error")'
mutate "$B" "[hand-gate-journals-the-typed-command] the gate journals under a fixed source" \
'    beg_sh_err(cmd, what, ar_errno())' \
'    beg_sh_err("ufs", what, ar_errno())'
mutate "$B" "[perm-asks-the-same-gate-and-writes-nothing] the probe runs a repair" \
'            beg_sh_line("writes to the whole partition: allowed")' \
'            fsck_run(FSCK_MODE_FIX)
            beg_sh_line("writes to the whole partition: allowed")'

# THE TOOLING RULE READS FILES OTHER THAN begonia.kr, so its mutants run the
# checker against a copy of tools/ and the gate scripts with one line added.
# The added line is assembled from two pieces here, so this file never
# contains the command it is testing for.
tool_mutant() {  # tool_mutant <file under the copy> <second half of the subcommand> <description>
    local troot; troot="$(mktemp -d)"
    cp -r "$DIR/tools" "$troot/tools"
    cp "$DIR/hardtest.sh" "$DIR/test.sh" "$DIR/test-arm64.sh" "$troot/"
    printf 'say 10 %s\n' "ufs $2" >> "$troot/$1"
    echo "--- [no-tool-types-a-partition-write] $3"
    python3 "$DIR/tools/check_begonia_journal.py" "$B" --root "$troot" > "$OUT.s" 2>&1
    grep -v '^PASS' "$OUT.s" | sed 's/^/    /'
    if grep -q '^FAIL no-tool-types-a-partition-write:' "$OUT.s"; then
        echo "  killed"; killed=$((killed+1))
    else
        echo "  SURVIVED -- still green: no-tool-types-a-partition-write"; survived=$((survived+1))
    fi
    rm -rf "$troot"
}
restore
tool_mutant tools/mutate_begonia_journal.sh "mk""fs" "the handset campaign types the format command"
tool_mutant hardtest.sh "wt""est 0" "the hard gate types the write test"

restore
echo "=== $killed killed / $survived survived / $noop no-op ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
