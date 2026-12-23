#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for core/health.kr, its two idle-wait hooks and the handset's
# health rules -- the whole of plan 3 that needs no handset.
#
# A MUTANT IS KILLED ONLY BY THE CHECK IT WAS WRITTEN FOR. Each name starts
# with the row or rule it targets in brackets. An hltest mutant counts as
# killed only if every named row prints `HLTEST FAIL: <row>`; a structural
# mutant only if its reader prints `FAIL <rule>`; the desktop mutant only if
# the dump says `health: verdict none yet` INSTEAD OF `health: verdict UNKNOWN`.
# A mutant that turns something else red while the named check stays green is a
# SURVIVOR.
#
# EVERY ARM WANTS POSITIVE EVIDENCE, and the desktop arm used to be the odd one
# out: it killed on the ABSENCE of the verdict line, so a boot slower than its
# fixed `sleep 14`, a QMP hiccup or a session that died on the way would have
# been scored as a killed mutant with nothing measured at all. hl_verdict_word
# prints "none yet" for HV_NONE, which is exactly what `health` says when the
# table was never armed or never polled, so the mutated kernel has to SAY it.
#
# THE STRUCTURAL READERS ARE TEST.SH'S OWN, lifted out of its heredocs at run
# time rather than copied. A copy would drift, and a campaign measuring a copy
# of the gate proves nothing about the gate. If the markers below stop matching,
# this script dies instead of quietly measuring nothing.
#
# WHAT IS NOT HERE: everything that needs the phone. The runtime behaviour of
# the four begonia checks, the verdict on hardware and hlrectest's rows live in
# tools/mutate_begonia_journal.sh's neighbourhood and in docs/PHONE.md, because
# each one costs a hot swap. This script needs QEMU and nothing else.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc
H="$DIR/core/health.kr"
K="$DIR/kernel.kr"
B="$DIR/boards/begonia/begonia.kr"
# THE CUSTODY GATE IS IN THE BOARD FILE, and the board file imports nothing --
# that is why it can be compiled standalone by test-arm64.sh and why the gate
# reports through a hook instead of naming the record. So the handset rules read
# TWO sources, and this campaign has to be able to mutate either of them.
BB="$DIR/boards/begonia/board_begonia.kr"
# The USB driver, for the two boot-handoff rules that live in it.
MT="$DIR/boards/begonia/mtu3.kr"
# The swap script, for the row that pins the staged sequence and its order.
SW="$DIR/tools/begonia-swap.sh"
# The fallback chain, plan 5.
FB="$DIR/boards/begonia/fallback.kr"
# The radio's receive path, for the five stage-timer rules. It is the only
# instrument that can say where the 5 GHz ceiling's CPU time goes, and every
# way of breaking one reads as "that stage is free" rather than as an error.
LW="$DIR/boards/begonia/link_wifi.kr"
# The MMU, for the three rules on mmu_block_retag. It rewrites a live
# translation-table entry, and the block next door to the one it is allowed to
# touch is the one the USB console rides on.
MM="$DIR/arch/arm64/mmu_arm64.kr"
# The inbound shell. Its rules are all about the window BEFORE a peer is
# trusted -- an auth demanded first, a signature that is not enough on its own,
# an empty allow-list that refuses to listen at all. None of that is visible to
# a runtime test on a friendly network, so every one is read from source and
# every one needs a mutant to be worth anything.
AS="$DIR/net/arsh_srv.kr"
IMG="$DIR/build-muthl.img"
W="$(mktemp -d)"
BAKH="$W/health.orig"; cp "$H" "$BAKH"
BAKK="$W/kernel.orig"; cp "$K" "$BAKK"
BAKB="$W/begonia.orig"; cp "$B" "$BAKB"
BAKBB="$W/board_begonia.orig"; cp "$BB" "$BAKBB"
BAKMT="$W/mtu3.orig"; cp "$MT" "$BAKMT"
BAKSW="$W/swap.orig"; cp "$SW" "$BAKSW"
BAKFB="$W/fallback.orig"; cp "$FB" "$BAKFB"
BAKLW="$W/link_wifi.orig"; cp "$LW" "$BAKLW"
BAKMM="$W/mmu_arm64.orig"; cp "$MM" "$BAKMM"
BAKAS="$W/arshsrv.orig"; cp "$AS" "$BAKAS"
restore() { cp "$BAKH" "$H"; cp "$BAKK" "$K"; cp "$BAKB" "$B"; cp "$BAKBB" "$BB"; cp "$BAKMT" "$MT"; cp "$BAKSW" "$SW"; cp "$BAKFB" "$FB"; cp "$BAKLW" "$LW"; cp "$BAKMM" "$MM"; cp "$BAKAS" "$AS"; }
trap 'restore; rm -rf "$W"; rm -f "$IMG" "$IMG.build"' EXIT
killed=0; survived=0; noop=0

# --- test.sh's own structural readers, lifted out of its heredocs ------------
cut_heredoc() {  # cut_heredoc <opening line, verbatim> <out file>
    python3 - "$DIR/test.sh" "$1" "$2" <<'PYEOF'
import sys, pathlib
s = pathlib.Path(sys.argv[1]).read_text()
open_line = sys.argv[2] + "\n"
if s.count(open_line) != 1:
    sys.exit("mutate_health: test.sh no longer opens `%s` exactly once" % sys.argv[2])
a = s.index(open_line) + len(open_line)
b = s.index("\nPYEOF\n", a)
pathlib.Path(sys.argv[3]).write_text(s[a:b])
PYEOF
}
cut_heredoc 'ORDOUT="$(python3 - "$SRC" <<'"'"'PYEOF'"'"'' "$W/idle_order.py" || exit 1
cut_heredoc 'HLOUT="$(python3 - "$BEGSRC" "$DIR/boards/begonia/board_begonia.kr" "$DIR/boards/begonia/mtu3.kr" "$DIR/tools/begonia-swap.sh" "$DIR/boards/begonia/fallback.kr" "$DIR/boards/begonia/link_wifi.kr" "$DIR/arch/arm64/mmu_arm64.kr" "$DIR/net/arsh_srv.kr" <<'"'"'PYEOF'"'"'' "$W/handset_health.py" || exit 1

build_x86() {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$K" -o "$IMG" >"$IMG.build" 2>&1
}
run_hltest() {
    build_x86 || return 2
    printf '\nhltest\npoweroff\n' | timeout 150 qemu-system-x86_64 -m 1024 -no-reboot \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' > "$W/out"
}
# THE DESKTOP SESSION, cut to the one thing being measured. test.sh's copy types
# four editing sequences first and dumps the grid five times; none of that bears
# on whether the idle pass armed and polled, and each round here is a build plus
# a boot. Same boot flags, same driver, same termdump, same string.
run_desktop() {
    build_x86 || return 2
    local q; q="$(mktemp -d "$W/dt.XXXX")"
    printf 'sleep 14\ntype health\\n\ntype termdump\\n\nwait 1 termdump end\nquit\n' > "$q/steps"
    timeout 300 qemu-system-x86_64 -m 1024 -display none -vga none -device ramfb \
        -serial "unix:$q/s.sock,server,nowait" -qmp "unix:$q/q.sock,server,nowait" \
        -kernel "$IMG" >/dev/null 2>&1 &
    local pid=$!
    python3 "$DIR/tools/qmp-drive.py" "$q/q.sock" "$q/s.sock" "$q/steps" "$q/serial.log" \
        2>"$q/drive.err"
    wait $pid 2>/dev/null
    tr -d '\r' < "$q/serial.log" \
        | awk '/^termdump view=/{k++} k==1{print} /^termdump end/{if(k==1)exit}' > "$W/out"
}

echo "=== baseline ==="
restore
run_hltest || { echo "  baseline: BUILD FAILED"; sed 's/^/    /' "$IMG.build" | tail -5; exit 1; }
grep -a 'HLTEST' "$W/out" | sed 's/^/  /'
grep -aqx 'HLTEST OK' "$W/out" || { echo "  baseline: FAIL -- a clean tree does not pass hltest"; exit 1; }
python3 "$W/idle_order.py" "$K" > "$W/s" 2>&1
grep -q '^FAIL' "$W/s" && { echo "  baseline: FAIL -- a clean kernel.kr breaks an idle-order rule"; sed 's/^/    /' "$W/s"; exit 1; }
echo "  baseline: idle order $(grep -c '^PASS' "$W/s") PASS"
python3 "$W/handset_health.py" "$B" "$BB" "$MT" "$SW" "$FB" "$LW" "$MM" "$AS" > "$W/s" 2>&1
grep -q '^FAIL' "$W/s" && { echo "  baseline: FAIL -- a clean handset source breaks a health rule"; sed 's/^/    /' "$W/s"; exit 1; }
echo "  baseline: handset health $(grep -c '^PASS' "$W/s") PASS"
# EVERY BRACKETED NAME MUST BE A RULE THIS READER ACTUALLY PRINTS. Without this,
# a name that is not a rule -- a typo, a rule since reworded, or a name with a
# COMMA in it, which the splitter below turns into two names -- scores as a
# SURVIVOR: the campaign looks for `FAIL <that name>`, never finds it, and
# reports the mutant as unkilled while the rule it targets is sitting red two
# lines above. Six mutants were read that way on 2026-09-23 before anyone
# noticed the rules had gone red exactly as intended.
cp "$W/s" "$W/rulenames"
# SUBSTRING, DELIBERATELY, and it must stay that way: a bracketed label is a
# PREFIX of its rule by convention -- `[the verdict clears the kstage latch]`
# for a rule that goes on `... and the boot-attempt counter` -- and eleven
# existing mutants are written that way. More to the point, this guard has to
# match exactly as the SCORER below matches, or it starts approving names the
# scorer will miss. Tightening it to a whole-line compare was tried and it
# rejected every one of those eleven.
check_row_names () {
    local bad=0 n
    while IFS= read -r n; do
        if grep -qF "PASS $n" "$W/rulenames"; then continue; fi
        # WHY IT DOES NOT MATCH, NOT JUST THAT IT DOES NOT. A label is split on
        # commas so one mutant can name several rows, so a row whose own name
        # contains a comma arrives here as two fragments, each spelled perfectly
        # and neither a rule. Reported as "name does not exist" that sends the
        # next person hunting a typo in a name with no typo in it -- which has
        # now happened twice. If some printed row BEGINS with this fragment and
        # a comma, say so.
        if grep -qF "PASS $n," "$W/rulenames"; then
            echo "  COMMA IN A ROW NAME: [$n,...] -- labels split on commas, so the reader's name must not contain one"
        elif tr -d ',' < "$W/rulenames" | grep -qF "PASS $n"; then
            # THE OTHER SHAPE OF THE SAME MISTAKE. Above, the label is a PREFIX
            # of a comma'd name. Here the author wrote the WHOLE name with the
            # commas left out, so it is a prefix of nothing and matched no rule
            # -- and the report was "this name does not exist" about a name that
            # differs from a real one by one character of punctuation.
            echo "  COMMA IN A ROW NAME: [$n] matches a rule only with its commas removed -- the reader's name must not contain one"
        else
            echo "  BAD ROW NAME: [$n]"
        fi
        bad=1
    done < <(sed -n 's/^mutate handset [^ ]* "\[\([^]]*\)\].*/\1/p' "$DIR/tools/mutate_health.sh" \
             | tr ',' '\n' | sed 's/^ *//; s/ *$//' | sort -u)
    [ "$bad" = 0 ] || { echo "  baseline: FAIL -- the names above are not rules this reader prints"; exit 1; }
}
check_row_names
echo "  baseline: every handset mutant names a rule that exists"
run_desktop || { echo "  baseline: desktop BUILD FAILED"; exit 1; }
grep -qF 'health: verdict UNKNOWN' "$W/out" \
    || { echo "  baseline: FAIL -- the clean desktop never reaches a verdict"; sed 's/^/    /' "$W/out" | tail -5; exit 1; }
echo "  baseline: the desktop's idle pass reaches a verdict"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

mutate () {  # mutate <how: hltest|order|handset|desktop> <file> "[row,row] name" <old> <new>
    restore
    local how="$1" file="$2" name="$3" old="$4" new="$5" before after r miss=""
    # SPLIT ON COMMAS ONLY. The structural rules' names are sentences, so the
    # `tr ',' ' '` the other campaigns use turned one rule into seven words and
    # then reported a killed mutant as a survivor for six of them.
    local rows=()
    local IFS=','
    read -r -a rows <<< "$(printf '%s' "$name" | sed -n 's/^\[\([^]]*\)\].*/\1/p')"
    unset IFS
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
    case "$how" in
    hltest)
        if ! run_hltest; then
            echo "  SURVIVED -- the mutant did not build, so no row was measured"
            grep -m2 'error' "$IMG.build" | sed 's/^/    /'
            survived=$((survived+1)); return
        fi
        grep -a 'HLTEST' "$W/out" | sed 's/^/    /'
        grep -aq 'HLTEST' "$W/out" || echo "    (the kernel never reported: no row ran, so none can count as red)"
        for r in "${rows[@]}"; do grep -aqxF "HLTEST FAIL: $r" "$W/out" || miss="$miss [$r]"; done
        ;;
    order|handset)
        # THE READER'S ARGUMENTS ARE FIXED, THE MUTATED FILE IS NOT: a handset
        # rule reads begonia.kr AND board_begonia.kr on every run, and `$file`
        # above says which of the two this mutant edited.
        local reader
        # TWO CALL SITES, ONE ARGUMENT LIST, AND THEY HAVE DRIFTED. When a new
        # source was added to the reader, the baseline run above was updated and
        # THIS one was not: every handset mutant then scored the reader crashing
        # on a missing argv, which prints no `FAIL <row>` at all -- so 41 of them
        # came back as SURVIVORS while the rules they target were never
        # evaluated. A crash that reads as a survivor is the worst failure this
        # campaign can have, because it points at the code instead of itself.
        if [ "$how" = order ]; then reader="$W/idle_order.py"; else reader="$W/handset_health.py"; fi
        if [ "$how" = order ]; then python3 "$reader" "$K" > "$W/s" 2>&1
        else python3 "$reader" "$B" "$BB" "$MT" "$SW" "$FB" "$LW" "$MM" "$AS" > "$W/s" 2>&1; fi
        # A READER THAT CRASHED IS NOT A MUTANT THAT SURVIVED. Traceback means
        # no rule was evaluated, so `FAIL <row>` is absent for every row and the
        # scoring below would call all of them survivors.
        if grep -q 'Traceback (most recent call last)' "$W/s"; then
            echo "  READER CRASHED -- the campaign cannot score this mutant"
            sed 's/^/    /' "$W/s" | tail -6
            restore
            exit 1
        fi
        grep -v '^PASS' "$W/s" | sed 's/^/    /'
        for r in "${rows[@]}"; do grep -qF "FAIL $r" "$W/s" || miss="$miss [$r]"; done
        ;;
    desktop)
        if ! run_desktop; then
            echo "  SURVIVED -- the mutant did not build, so no row was measured"
            grep -m2 'error' "$IMG.build" | sed 's/^/    /'
            survived=$((survived+1)); return
        fi
        grep -a 'health: verdict' "$W/out" | sed 's/^/    saw: /' | head -2
        grep -qF 'health: verdict UNKNOWN' "$W/out" && miss=" desktop-health-verdict"
        grep -qF 'health: verdict none yet' "$W/out" \
            || miss="$miss desktop-no-positive-evidence"
        ;;
    esac
    if [ -z "$miss" ]; then echo "  killed"; killed=$((killed+1))
    else echo "  SURVIVED -- still green:$miss"; survived=$((survived+1)); fi
}

echo "=== hltest rows (core/health.kr) ==="
# THE VERDICT GUARD'S FIRST HALF. Without `pending == 0` a verdict is computed
# on the first armed poll from whatever has resolved so far -- which on this
# board would clear the kstage latch and the boot-attempt counter before a
# single check had answered, the exact failure plan 3 exists to stop.
mutate hltest "$H" "[one-pending-no-verdict,no-hook-while-pending,pending-before-deadline,deadline-is-fail] the verdict does not wait for the pending checks" \
'    if pending == 0 && hl_v == HV_NONE {' \
'    if hl_v == HV_NONE {'
# THE DEADLINE SETS AN ERRNO, not just a journal line. A FAIL with no code is a
# FAIL nothing downstream can name.
mutate hltest "$H" "[deadline-code] a check that missed its deadline sets no error code" \
'                    ar_set_err(E_HL_DEADLINE)
' \
''
# UNKNOWN IS NOT GOOD. Drop this term and a boot where a check could not judge
# itself reports a healthy machine -- and GOOD is what a settle step promotes.
mutate hltest "$H" "[unknown-verdict,no-clock-unknown] an unknown check no longer holds the verdict back" \
'        if unknown != 0 || hl_n == 0 { v = HV_UNKNOWN }' \
'        if hl_n == 0 { v = HV_UNKNOWN }'

echo "=== the idle waits' order (kernel.kr, read from source) ==="
mutate order "$K" "[read_line] the text shell flushes before it polls" \
'            if rl_at_prompt != 0 { hl_poll(sys_ticks()) }
            if rl_at_prompt != 0 { jr_flush(sys_ticks()) }' \
'            if rl_at_prompt != 0 { jr_flush(sys_ticks()) }
            if rl_at_prompt != 0 { hl_poll(sys_ticks()) }'
mutate order "$K" "[wm_run] the desktop flushes before it polls" \
'        if act == 0 { hl_poll(sys_ticks()) }
        if act == 0 { jr_flush(sys_ticks()) }' \
'        if act == 0 { jr_flush(sys_ticks()) }
        if act == 0 { hl_poll(sys_ticks()) }'

echo "=== the desktop's idle pass (kernel.kr, in a ramfb session) ==="
# THE PAIR THE WHOLE SESSION EXISTS FOR. Before test.sh grew its fifth
# termdump, deleting either of these left the entire suite green: hltest drives
# the module directly and every serial session reaches the text shell, not this
# one. A desktop-only machine would have had no anchor and no poll at all.
mutate desktop "$K" "[desktop-health-verdict] the desktop's idle pass never arms the table" \
'        if act == 0 { hl_arm_once() }
' \
''
mutate desktop "$K" "[desktop-health-verdict] the desktop's idle pass never polls it" \
'        if act == 0 { hl_poll(sys_ticks()) }
' \
''

echo "=== the handset's health rules (boards/begonia/begonia.kr, read from source) ==="
mutate handset "$B" "[a BAD verdict leaves before either clear] both clears are hoisted above the BAD branch" \
'fn hl_board_verdict(uint64 v) {
    beg_vrd_write(v, beg_hl_fail_codes())
    if v == HV_BAD {' \
'fn hl_board_verdict(uint64 v) {
    beg_vrd_write(v, beg_hl_fail_codes())
    kstage_arrived()
    begonia_boot_attempts_set(0)
    if v == HV_BAD {'
mutate handset "$B" "[a BAD verdict leaves before either clear] the BAD branch no longer returns" \
'        beg_hl_bad(v)
        return
    }' \
'        beg_hl_bad(v)
    }'
# AND THE CONDITIONAL RETURN, which `'return' in inside` could not tell from an
# unconditional one: the branch still contains a `return`, and a HELD bad boot
# -- the one boot deliberately told not to act -- falls straight out of it and
# runs both clears.
mutate handset "$B" "[a BAD verdict leaves before either clear] the BAD branch returns only sometimes" \
'        beg_hl_bad(v)
        return
    }' \
'        beg_hl_bad(v)
        if beg_hold_this_boot == 0 { return }
    }'

mutate handset "$B" "[beg_kexec is the only writer] kstage writes its own target record again" \
'    beg_hlog_put(0x4B5354414745203E)                  // "KSTAGE >"
    beg_kexec(1, 1, 0)' \
'    beg_tgt_write(1, want_fnv, want_len, 0)
    beg_hlog_put(0x4B5354414745203E)                  // "KSTAGE >"
    beg_kexec(1, 1, 0)'
mutate handset "$B" "[beg_kexec is the only writer] the jump writes no target record at all" \
'    beg_tgt_write(tgt_src, beg_fnv1a(src, len), len, tgt_stamp)
' \
''
# THE SAME WRITE IN THE SPELLING THE ROW COULD NOT SEE. beg_tgt_write is one
# line of sugar over this, and beg_drec_run already writes the target record
# exactly like it -- so a merge that inlined the call, or a second writer copied
# from the self-test, was invisible to a rule that grepped for the sugar.
mutate handset "$B" "[beg_kexec is the only writer] kstage writes one spelled as beg_rec_write" \
'    beg_hlog_put(0x4B5354414745203E)                  // "KSTAGE >"
    beg_kexec(1, 1, 0)' \
'    beg_rec_write(beg_tgt_at(), beg_tgt_magic(), 1, want_fnv, want_len, 0, beg_stamp_id())
    beg_hlog_put(0x4B5354414745203E)                  // "KSTAGE >"
    beg_kexec(1, 1, 0)'

# AND THE MOVE, which is the reviewer's own mutant and not the same as the one
# above: the clears are lifted out of the tail and put before the branch, so a
# rule that only looked after the closing brace saw nothing and a rule that only
# counted the calls saw two, as before.
mutate handset "$B" "[a BAD verdict leaves before either clear] both clears are MOVED above the BAD branch" \
'    if v == HV_BAD {
        beg_sh_line("health: verdict BAD -- see `health`")
        beg_hl_bad(v)
        return
    }
    // A JUMPED KERNEL THAT RESOLVES UNKNOWN STAYS UP (NC1). Nobody opened the port,
    // or a host held it open without reading: either way nothing asks the usb check
    // again, so if its console is dead it stays mute until somebody resets it by
    // hand, and the BAD path that writes the witness never runs. Write it here too,
    // under its own tag. Jumped kernels only: an ordinary boot with no cable is not
    // evidence of anything.
    if v == HV_UNKNOWN && beg_jumped() != 0 {
        beg_hl_usb_witness()
        beg_hlog_store(0x4B5820554E4B5520)            // "KX UNKU "
    }
    // THE BOOT WORKED, AND ONLY NOW IS THAT KNOWN. These two used to run at
    // shell start, where not one check had been evaluated yet: clearing there
    // erased the very evidence a failed jumped kernel has to leave behind for
    // the flashed one. A boot that never reaches a verdict now leaves both
    // standing, which is the honest state and the one the watchdog counts.
    kstage_arrived()
    begonia_boot_attempts_set(0)' \
'    kstage_arrived()
    begonia_boot_attempts_set(0)
    if v == HV_BAD {
        beg_sh_line("health: verdict BAD -- see `health`")
        beg_hl_bad(v)
        return
    }'
mutate handset "$B" "[the verdict clears the kstage latch] the verdict clears nothing" \
'    kstage_arrived()
    begonia_boot_attempts_set(0)
' \
''

# --- the re-entry guard, which until 2026-09-21 nothing could see -------------
# The reviewer deleted the whole block out of main and every gate stayed green:
# test.sh, check_begonia_journal.py and the health rules alike. Nothing reaches
# the taken branch at runtime either, on this or any other machine, so the shape
# of the source is the only instrument there is.
mutate handset "$B" "[the re-entry guard reads the entry SCTLR] the guard is deleted outright" \
'    if (sc0 & 5) != 0 {
        beg_reentered = 1
        beg_reentry_sctlr = sc0
        beg_hlog_put(0x4B58205245454E54)              // "KX REENT"
        beg_vrd_write(HV_BAD, 0xFF)
    }
' \
''
mutate handset "$B" "[the re-entry guard reads the entry SCTLR] the guard leaves no verdict record" \
'        beg_vrd_write(HV_BAD, 0xFF)
' \
''
# AND THE ORDERING HALF, which is the difference between an event and a dropped
# store: rec_write returns at once while rec_region is 0, so the same line moved
# three statements earlier -- above rec_init -- raises nothing at all.
mutate handset "$B" "[the re-entry guard reads the entry SCTLR] the event is raised before the record exists" \
'        rec_init()
        beg_hlog_put(0x4B5820524F4B)                // "KX ROK"
        // THE RE-ENTRY, NOW THAT THERE IS SOMEWHERE TO PUT IT. The guard at the
        // top of main could only write DRAM by hand; rec_write is live as of
        // rec_init above. Kind 7 is the boot-mark kind, which the journal
        // recovers on the next boot (its skip set is 8 and 9), so a kernel that
        // was entered from a running kernel and then died still tells the next
        // one why.
        if beg_reentered != 0 { rec_event(7, E_HL_REENTRY, beg_reentry_sctlr) }' \
'        if beg_reentered != 0 { rec_event(7, E_HL_REENTRY, beg_reentry_sctlr) }
        rec_init()
        beg_hlog_put(0x4B5820524F4B)                // "KX ROK"'

# AND THE GUARD'S INPUT, which the row pinned by name only. Neither of these
# touches the block the row was reading: the first leaves a guard that is there,
# compiles, and can never fire; the second leaves it firing on the right bit and
# recording a zero for which bit it was.
mutate handset "$B" "[the re-entry guard reads the entry SCTLR] sc0 never reads the register" \
'    uint64 sc0 = a64_sctlr()' \
'    uint64 sc0 = 0'
mutate handset "$B" "[the re-entry guard reads the entry SCTLR] the guard stashes nothing to report" \
'        beg_reentry_sctlr = sc0
' \
''

# --- the two rate hooks, also deletable in silence ---------------------------
# All four lines could go with every gate green; the plan's own mutant 8 is the
# only thing that would have noticed and it needs a handset.
mutate handset "$B" "[both rate hooks bracket each entry into command execution] the panel call site loses both hooks" \
'                    beg_rate_cmd_begin()
                    uint64 wd = beg_sh_exec(beg_sh_buf(BEG_SH_PANEL), ev)
                    beg_rate_cmd_end()' \
'                    uint64 wd = beg_sh_exec(beg_sh_buf(BEG_SH_PANEL), ev)'
mutate handset "$B" "[both rate hooks bracket each entry into command execution] the cable call site loses its closing hook" \
'                    uint64 want_diag = beg_sh_exec(beg_sh_buf(BEG_SH_USB), ev)
                    beg_rate_cmd_end()' \
'                    uint64 want_diag = beg_sh_exec(beg_sh_buf(BEG_SH_USB), ev)'

# AND THE RATE MACHINERY TOUCHED FROM INSIDE THE BRACKET. beg_rate_close() here
# closes the window before the command instead of after it, so every measurement
# ends at the keystroke rather than at the command -- and the hooks are still
# both present, still round the call, still one per line.
#
# THIS MUTANT OUTLIVED THE RULE THAT CAUGHT IT, which is why it is worth a note.
# The row used to demand the call sit IMMEDIATELY after the hook, so no wedged
# statement of any kind could pass. When the report's entry grew an `if` between
# the two -- a correct edit, so that the two ways report.cfg can fail journal
# different codes -- adjacency had to go, and this mutant duly survived the
# looser rule. The fix was not to restore adjacency but to say what actually
# goes wrong: a bracket may contain statements, and none of them may be another
# call into the rate machinery.
mutate handset "$B" "[both rate hooks bracket each entry into command execution] a statement is wedged between the hook and the call" \
'                    beg_rate_cmd_begin()
                    uint64 wd = beg_sh_exec(' \
'                    beg_rate_cmd_begin()
                    beg_rate_close()
                    uint64 wd = beg_sh_exec('

# --- and beg_rate_cmd_begin's OWN body, which nothing read -----------------------
# The call sites stay, the rule above stays green, and the early close is gone:
# a command typed after a full second no longer closes the window, so `rate`
# runs to its 12 s deadline and FAILs on a phone answering perfectly.
mutate handset "$B" "[a command closes the rate window early] the early close is emptied out" \
'fn beg_rate_cmd_begin() {
    if beg_rate_open == 0 { return }
    if beg_hz == 0 { return }
    if rdtsc() - beg_rate_t0 < beg_hz { return }
    beg_rate_close()
}' \
'fn beg_rate_cmd_begin() {
}'

# --- the two rows the reviewer measured as too weak --------------------------
# THIS IS MUTANT 7's REAL BEHAVIOUR and the row that stood in for it stayed
# GREEN against it: `usb_cdc_attached()` was still there and still before the
# first PASS, and the check passed with nobody listening.
mutate handset "$B" "[the USB check asks whether a host is attached before it can pass] the no-host branch passes" \
'    if usb_cdc_attached() == 0 {
        if sys_ticks() - beg_hl_t0 >= 19 * BEG_HL_HZ { return HL_UNKNOWN }
        return HL_PENDING
    }' \
'    if usb_cdc_attached() == 0 { return HL_PASS }'
# AND MUTANT 7 IN A THIRD SPELLING, which is the reviewer's own and which the
# "no HL_PASS inside the branch" row passed: there is no HL_PASS in the branch
# because the branch does not return at all. It falls through onto
# `if beg_usb_c0 == 0 { return HL_PASS }` two lines down, and the eval reports a
# carrying cable on a phone with nothing plugged into it.
mutate handset "$B" "[the USB check asks whether a host is attached before it can pass] the no-host branch falls through into the pass" \
'    if usb_cdc_attached() == 0 {
        if sys_ticks() - beg_hl_t0 >= 19 * BEG_HL_HZ { return HL_UNKNOWN }
        return HL_PENDING
    }' \
'    if usb_cdc_attached() == 0 { beg_usb_c0 = 0  beg_usb_c0_set = 1 }'
# AND THE SAME SHAPE ON THE RATE ROW: flip the guard and both assignments are
# still in the function, still spelled exactly as the old row demanded, and
# unreachable.
mutate handset "$B" "[an early command restarts the rate window] the restart guard is inverted" \
'fn beg_rate_cmd_end() {
    if beg_rate_open == 0 { return }' \
'fn beg_rate_cmd_end() {
    if beg_rate_open != 0 { return }'
# AND THE SECOND GUARD, which the row did not pin at all. beg_hz is non-zero on
# every real boot, so `!= 0` here is the same dead-assignment trick one line
# further down: both stores are still spelled exactly as the row demanded and
# neither can ever run.
mutate handset "$B" "[an early command restarts the rate window] the clock guard is inverted" \
'fn beg_rate_cmd_end() {
    if beg_rate_open == 0 { return }
    if beg_hz == 0 { return }' \
'fn beg_rate_cmd_end() {
    if beg_rate_open == 0 { return }
    if beg_hz != 0 { return }'

# --- watchdog custody, whose only runtime test resets a phone ----------------
# THE GATE'S ONE REAL WITNESS COSTS A SWAP AND A REBOOT: stall bring-up on the
# handset, wait ~61 s, watch it come back as the flashed kernel. It was run once
# (docs/PHONE.md), and it cannot be run on this machine at all -- there is no
# emulator for this board. Everything below is the shape that survives between
# those runs.

# THE WHOLE POINT OF THE GATE, in one keyword. Count the withheld pet, report
# it, and then fall through onto store32(TOPRGU_RESTART, ...) -- and the dog has
# been fed anyway. The phone that should have reset runs on, with a withheld
# count nobody will read and a `health` line that says it nearly reset.
mutate handset "$BB" "[a pet is withheld] the starve branch falls through onto the pet store" \
'                if wdt_withheld == 0 { wdt_custody_starved(span) }
                wdt_withheld = wdt_withheld + 1
                return' \
'                if wdt_withheld == 0 { wdt_custody_starved(span) }
                wdt_withheld = wdt_withheld + 1'
# AND THE GATE TURNED OFF WHERE IT STANDS, which is exactly the control the
# handset test ran: the same 90 s stall with the custody test dead keeps the
# phone alive and reaches the prompt. A `if 0 != 0` that survived a merge would
# be a feature present in every review and absent from every boot.
mutate handset "$BB" "[a pet is withheld] the custody test can never be true" \
'    if wdt_custody != 0 {' \
'    if 0 != 0 {'
# THE NO-TIMER ESCAPE, INVERTED. With CNTFRQ readable the gate now does nothing,
# and on the one machine where CNTFRQ is 0 it measures a span against a zero
# frequency -- so every pet is withheld from the first one and the phone resets
# every 31 s for ever. The polarity is the rule, not the presence of a guard.
mutate handset "$BB" "[a pet is withheld] the no-timer escape is inverted" \
'        if frq != 0 {' \
'        if frq == 0 {'

# CUSTODY THAT NEVER OPENS. wdt_custody stays 0 for the whole boot, every pet is
# honoured, and the feature is present, compiled, reviewed and dead.
mutate handset "$B" "[custody opens with the armed watchdog] custody never opens" \
'        wdt_custody_on()
' \
''
# AND CUSTODY THAT OUTLIVES THE PROMPT BY ONE COMMAND. The gate reads bring-up
# milestones and a shell emits none, so the first command that takes more than
# 30 s -- or the operator who reads the banner before typing -- starves a phone
# that is working perfectly.
mutate handset "$B" "[custody opens with the armed watchdog] custody ends after the first prompt, not before" \
'                wdt_custody_off()
                beg_sh_prompt()' \
'                beg_sh_prompt()
                wdt_custody_off()'

# THE MILESTONES, WHICH ARE THE ONLY THING THAT KEEPS A HEALTHY BOOT ALIVE.
mutate handset "$B" "[every bring-up milestone stamps the custody mark] the KX ladder stops stamping" \
'fn beg_hlog_put(uint64 tag) {
    beg_hlog_store(tag)
    wdt_milestone()
}' \
'fn beg_hlog_put(uint64 tag) {
    beg_hlog_store(tag)
}'
mutate handset "$B" "[every bring-up milestone stamps the custody mark] the boot marks stop stamping" \
'fn beg_boot_mark(uint64 tag) { rec_event(7, 0, tag)  wdt_milestone() }' \
'fn beg_boot_mark(uint64 tag) { rec_event(7, 0, tag) }'
# THE ARMED IMAGE READ, which is the longest single stretch of bring-up on this
# board -- 13.5 MB off UFS, timed at 8 s through `kstage load` -- and which pets
# from inside its own block loop. Without a milestone in front of it the 30 s is
# counted from a tag written before the read began.
mutate handset "$B" "[every bring-up milestone stamps the custody mark] the armed image read loses its milestone" \
'    // Timed on the handset through `kstage load`, which calls the same
    // function -- see docs/PHONE.md.
    wdt_milestone()
    uint64 n = kstage_read_into(dst)' \
'    uint64 n = kstage_read_into(dst)'

# A STARVATION THAT FEEDS ITSELF. beg_hlog_put stamps a milestone, so reporting
# through it refreshes the mark the gate is starving on: the pets resume, the
# phone does not reset, and the log carries a `KX CUST ` claiming it did.
mutate handset "$B" "[the starvation report tags the log] the report goes through the stamping put" \
'    beg_hlog_store(0x4B58204355535420)                // "KX CUST "' \
'    beg_hlog_put(0x4B58204355535420)                  // "KX CUST "'
# AND THE RECORD WRITTEN INTO NOTHING. Custody opens five statements into main
# and rec_reserve runs much later; rec_write returns at once while rec_region is
# 0, so an unguarded event during early bring-up is dropped in silence -- and
# the guard is what says the tag, not the record, is the witness that always
# exists.
mutate handset "$B" "[the starvation report tags the log] the record write loses its guard" \
'    if rec_base() != 0 { rec_event(7, E_HL_CUSTODY, span) }' \
'    rec_event(7, E_HL_CUSTODY, span)'

# THE SHADOWS LEFT BEHIND BY THE SPLIT, which is the mistake the split invites:
# keep the bookkeeping with the public entry point and let the new inner
# function do "just the store". Then the one tag the custody hook writes is a
# DRAM store the stale-cache witness never counted, the next boot's compare
# disagrees with the page, and a healthy phone reports a DRAM fault -- FAIL,
# BAD, and under plan 5 a reset of a working kernel.
mutate handset "$B" "[the log shadows and the cap flag live in beg_hlog_store] the shadows move to the stamping put" \
'    beg_hl_all_n = n + 1
    if beg_hl_mmu_on == 0 {
        if beg_hl_pre_seen == 0 { beg_hl_pre_first = n  beg_hl_pre_seen = 1 }
        beg_hl_pre_n = n + 1
        beg_hl_pre_fnv = beg_hl_fnv_tag(beg_hl_pre_fnv, tag)
    }
}' \
'}'

# --- Task 5: a jumped kernel that judges itself BAD resets -------------------
# beg_hl_bad used to log "no action on this build yet" and do nothing.
mutate handset "$B" "[beg_hl_bad reads beg_jumped() and beg_hold_this_boot into the one call that decides whether to act] the decision's jumped input is hardcoded" \
'hl_should_act(v, j, beg_hold_this_boot)' \
'hl_should_act(v, 0, beg_hold_this_boot)'

# THE ORDER. `.index` finds the FIRST occurrence of each name, so hoisting a
# SECOND psci_system_reset() above the decision is caught even with the real,
# later reset still sitting there, now unreachable. This single mutant also
# hoists the reset above the USB witness, so it kills row 6 as well.
mutate handset "$B" "[the reset in beg_hl_bad comes after the decision that allows it,beg_hl_bad_usb_witness runs before the reset it explains] the reset is hoisted above the decision" \
'fn beg_hl_bad(uint64 v) {
    uint64 j = beg_jumped()' \
'fn beg_hl_bad(uint64 v) {
    psci_system_reset()
    uint64 j = beg_jumped()'

# THE PLACEHOLDER, BACK AS A REAL STRING. The row reads `src`, not the
# comment-and-string-stripped `bare` the other rows use -- the stub's text
# lives inside a string literal, which `strip()` blanks the body of, so a row
# reading `bare` would pass vacuously whether or not the stub was gone. Proven
# here by putting the same words back in a DIFFERENT string this function
# already prints.
mutate handset "$B" "[beg_hl_bad no longer claims no action on this build] the placeholder text returns in a live string" \
'jr_event(JR_ERR, "health", 0, "BAD verdict -- resetting to the flashed kernel")' \
'jr_event(JR_ERR, "health", 0, "BAD verdict -- no action on this build yet")'

# --- Step 2b: the custody bound pinned to the watchdog period ----------------
# TWO DIRECTIONS, BECAUSE A ROW THAT ONLY CATCHES ONE IS HALF A ROW. Raising
# the bound is isolated to board_begonia.kr and this row alone.
mutate handset "$BB" "[the custody bound (WDT_CUSTODY_S) stays under the watchdog period armed on the branch that opens custody] the custody bound is raised to the watchdog period" \
'static uint64 WDT_CUSTODY_S = 30' \
'static uint64 WDT_CUSTODY_S = 31'
# LOWERING THE PERIOD touches the same literal the pre-existing "custody
# opens" row already pins by exact text (`begonia_wdt_arm(31)`), so this
# mutant kills that row too -- a real collateral true positive, not a
# mismatch: lowering the armed period on the one branch that opens custody is
# exactly the change both rows exist to catch, for two different reasons.
mutate handset "$B" "[the custody bound (WDT_CUSTODY_S) stays under the watchdog period armed on the branch that opens custody,custody opens with the armed watchdog and closes before the first prompt] the armed watchdog period is lowered beneath the custody bound" \
'        begonia_boot_attempts_set(wdt_tries + 1)
        begonia_wdt_arm(31)' \
'        begonia_boot_attempts_set(wdt_tries + 1)
        begonia_wdt_arm(20)'

# --- Step 2c: the BAD-path USB witness ----------------------------------------
# THE MISSING ACCESSOR, in the field it was added for. Dropping it from the
# witness is indistinguishable, to every row above, from it never having been
# added at all -- the row that catches this is the only thing that would have
# noticed mtu3_d_txbusy_v() was missing from boards/begonia/mtu3.kr:1121-1134
# in the first place.
mutate handset "$B" "[the BAD-path USB witness records all eight counters and the reset-surviving tag -- including the new mtu3_d_txbusy_v accessor] the txbusy field is dropped from the witness" \
'    rec_event(12, 0, (2 << 56) | (mtu3_d_txbusy_v()   & 0xFFFFFFFFFFFFFF))
' \
''
# AND THE CHEAP BELT-AND-BRACES, which the structured record alone cannot
# stand in for: the observed failures destroyed the journal while the kernel
# kept running, and the record and the tag are two INDEPENDENT writes to two
# different reset-surviving pages.
mutate handset "$B" "[the BAD-path USB witness records all eight counters and the reset-surviving tag -- including the new mtu3_d_txbusy_v accessor] the reset-surviving tag is dropped" \
'    beg_hlog_store(0x4B58204241445520)                // "KX BADU "
' \
''
# AND THE WITNESS FUNCTION EXISTS BUT IS NEVER CALLED. Recorded nowhere is the
# same as not recorded.
mutate handset "$B" "[beg_hl_bad_usb_witness runs before the reset it explains] the call site is dropped from beg_hl_bad" \
'    beg_hl_bad_usb_witness()
' \
''

# THE JUMP EVIDENCE, TWO WAYS IT CAN GO HOLLOW.
# 1. The block is deleted outright: `health` goes back to asserting "entered by
#    a jump" with nothing behind it, which is the state that made the
#    2026-09-21 sighting undiagnosable.
mutate handset "$B" "[health prints the target record behind its own jump answer] the evidence block is deleted" \
'    if beg_tgt_found != 0 {
        beg_sh_hex("  target record jumper stamp", beg_tgt_jumper_v)
        // BOTH HALVES OF THE TEST, because the jumper alone no longer decides
        // it. A reader looking at "entered by a jump" needs to see which
        // comparison produced it: a target stamp of 0 means the record could
        // not say and the answer came from the jumper, which is the old test.
        beg_sh_hex("  target record target stamp", beg_tgt_stamp_v)
        beg_sh_hex("  this kernel stamp", beg_stamp_id())
        beg_sh_dec("  target record src", beg_tgt_src_v)
        beg_sh_hex("  target record image fnv", beg_tgt_fnv_v)
        beg_sh_dec("  target record image len", beg_tgt_len_v)
    }
    else { beg_sh_line("  no target record was present at entry") }
' \
''
# 2. The labels survive but the VALUE stops coming from the record. This is the
#    mutant that matters: every string the row could have grepped for is still
#    there, the output still looks like evidence, and it reports a constant. A
#    row that only pinned the strings would stay green through it.
mutate handset "$B" "[health prints the target record behind its own jump answer] the jumper stamp is printed from a constant" \
'        beg_sh_hex("  target record jumper stamp", beg_tgt_jumper_v)' \
'        beg_sh_hex("  target record jumper stamp", 0)'

# --- Plan 4 Task 2: the arm record carries the stamp --------------------------
# THE HAZARD THIS TASK EXISTS TO NOT CAUSE: staged.arm grew a fourth word, and
# a phone armed by an OLDER kernel (24 bytes, no stamp) must still boot its
# armed image under a kernel carrying this code. Reverting to a single valid
# length is exactly the regression that bricks it -- the boot reader's own
# refusal path returns to the ramdisk printing nothing of its own, so the
# symptom on a real handset would be an armed phone quietly reaching a shell.
mutate handset "$B" "[the boot reader accepts either arm-record length before it ever asks about the magic] the old 24-byte record is refused again" \
'    if got != kstage_arm_len_old() && got != kstage_arm_len() {
        ar_set_err(E_KSTAGE_ARM_LEN)' \
'    if got != kstage_arm_len() {
        ar_set_err(E_KSTAGE_ARM_LEN)'
# AND THE CODE ITSELF CAN GO QUIET WHILE THE REFUSAL STAYS: the two-length
# accept/refuse shape survives, but the refusal is no longer a DOCUMENTED
# one -- docs/ERRORS.md 349 stops being reachable from the one place that was
# supposed to raise it.
mutate handset "$B" "[the boot reader accepts either arm-record length before it ever asks about the magic] the refusal drops its error code" \
'    if got != kstage_arm_len_old() && got != kstage_arm_len() {
        ar_set_err(E_KSTAGE_ARM_LEN)
        beg_sh_dec("kstage: staged.arm is neither length ApexRift writes, error", ar_errno())' \
'    if got != kstage_arm_len_old() && got != kstage_arm_len() {
        beg_sh_dec("kstage: staged.arm is neither length ApexRift writes, error", ar_errno())'

# `kstage status` MUST SAY WHICH FORM IT READ, not read the stamp word
# unconditionally: an old 24-byte record only ever filled the first 24 bytes
# of `armrec` (32 declared, `fs_read` clamped to the file's real size), so an
# unconditional read at +24 prints whatever was left on the stack from the
# caller before it -- a stamp that looks real and is not.
mutate handset "$B" "[kstage status reads the stamp word only for the new 32-byte record] the compat branch is dropped, the stamp word is read unconditionally" \
'            if got == kstage_arm_len_old() {
                beg_sh_line("  old 24-byte record -- armed before this kernel could stamp it; stamp unknown.")
            } else {
                beg_sh_hex("  expects stamp", load64(arp + 24))
            }' \
'            beg_sh_hex("  expects stamp", load64(arp + 24))'
# AND THE SAME MUTANT IN THE OTHER DIRECTION: the two branches survive, the
# stamp word gets read, but the compat guard's answer is INVERTED -- the old
# form now claims a stamp and the new form claims it has none. Pinning only
# "does load64(arp + 24) appear in the function" cannot see this; the row has
# to know which branch it is in.
mutate handset "$B" "[kstage status reads the stamp word only for the new 32-byte record] the compat guard's two branches are swapped" \
'            if got == kstage_arm_len_old() {
                beg_sh_line("  old 24-byte record -- armed before this kernel could stamp it; stamp unknown.")
            } else {
                beg_sh_hex("  expects stamp", load64(arp + 24))
            }' \
'            if got == kstage_arm_len_old() {
                beg_sh_hex("  expects stamp", load64(arp + 24))
            } else {
                beg_sh_line("  old 24-byte record -- armed before this kernel could stamp it; stamp unknown.")
            }'

# THE SCAN RUNS ONCE, AT ARM TIME -- Task 2 Step 3 and Step 5. kstage_arm
# already reads the image back and FNVs it; scanning it again anywhere else
# (the boot path most of all, since it runs on every armed boot) is the extra
# pass the plan explicitly refuses to add.
mutate handset "$B" "[the stamp scan (st_find) runs inside kstage_arm and nowhere in kstage_autoboot] the scan is deleted from kstage_arm entirely" \
'    uint64 sfound = st_find(dst, n, sfo)' \
'    uint64 sfound = 0'
mutate handset "$B" "[the stamp scan (st_find) runs inside kstage_arm and nowhere in kstage_autoboot] a second scan is added to the boot path" \
'    beg_sh_line("kstage: an image is armed here -- reading it back.")' \
'    st_find(arp, 4, arp)
    beg_sh_line("kstage: an image is armed here -- reading it back.")'

# TASK 3: "JUMPED" MEANS THE RECORD WAS WRITTEN FOR ME.
#
# (a) THE FALLBACK IS DELETED -- a zero stamp reads as not-jumped. This is the
#     one that matters: hl_should_act returns 0 when jumped == 0, so a jumped
#     kernel that judged itself BAD would STAY UP, alive and broken. And until
#     a plan-4 kernel is flashed, every staged autoboot writes 0, so this is
#     not a corner case. Every other row in the file stays green through it.
mutate handset "$B" "[the take asks the target stamp first and falls back to the jumper test only when that stamp is absent] the fallback is deleted, so a zero stamp reads as not-jumped" \
'    if tstamp != 0 {
        if tstamp == beg_stamp_id() { store64(out + 40, 1) }
    }
    else {
        if jumper != beg_stamp_id() { store64(out + 40, 1) }
    }' \
'    if tstamp == beg_stamp_id() { store64(out + 40, 1) }'
# (b) THE ORDER IS INVERTED -- the jumper decides and the stamp is the
#     fallback, which is the old bug wearing the new code's shape.
mutate handset "$B" "[the take asks the target stamp first and falls back to the jumper test only when that stamp is absent] the jumper decides and the stamp becomes the fallback" \
'    if tstamp != 0 {
        if tstamp == beg_stamp_id() { store64(out + 40, 1) }
    }
    else {
        if jumper != beg_stamp_id() { store64(out + 40, 1) }
    }' \
'    if jumper != beg_stamp_id() {
        if tstamp == beg_stamp_id() { store64(out + 40, 1) }
    }
    else {
        if tstamp != 0 { store64(out + 40, 1) }
    }'
# (c) THE WRITER GOES BACK TO A LITERAL 0. Inert AND SILENT: 0 is exactly what
#     the fallback treats as "cannot say", so the rule keeps working by the old
#     test and nothing else in the gate notices the stamp never arrives.
mutate handset "$B" "[beg_kexec scans the image it is about to enter and writes that stamp into the target record rather than a literal 0] the writer passes 0 again" \
'    beg_tgt_write(tgt_src, beg_fnv1a(src, len), len, tgt_stamp)' \
'    beg_tgt_write(tgt_src, beg_fnv1a(src, len), len, 0)'
# (d) THE SCAN IS DROPPED and the stamp is whatever the local was initialised
#     to -- the same silence as (c), reached from the other end.
mutate handset "$B" "[beg_kexec scans the image it is about to enter and writes that stamp into the target record rather than a literal 0] the scan is removed and the stamp stays 0" \
'    if st_find(src, len, kxs) != 0 {' \
'    if 0 != 0 {'

# --- PLAN 4 TASK 4: SWAPS GO THROUGH STORAGE ----------------------------------

# (a) The refusal is deleted, which is every kernel before this task: an upload
#     goes straight into a jump and nothing on the volume ever saw it.
mutate handset "$B" "[kexec go refuses a buffer the volume never vouched for and refuses one that has changed since it did] the vouched check is dropped" \
'        if beg_stl_valid == 0 {' \
'        if 0 != 0 {'

# (b) The flag is trusted and the CONTENTS are not compared. This is the mutant
#     worth having: "something was loaded once" and "the buffer is still that
#     image" are different claims, and only the second is worth refusing on.
mutate handset "$B" "[kexec go refuses a buffer the volume never vouched for and refuses one that has changed since it did] the comparison against the buffer is removed" \
'        uint64 have = beg_fnv1a(src, len)
        if len != beg_stl_len || have != beg_stl_fnv {' \
'        uint64 have = 0
        if 0 != 0 {'

# (c) The hatch stops being gated -- `kexec go unstaged` becomes a way to skip
#     storage on any boot at all, which is the rule read backwards.
mutate handset "$B" "[the unstaged escape hatch is gated on beg_vol_mount_failed and not on which backend happens to be mounted] the gate is removed and any boot may go unstaged" \
'        if beg_vol_mount_failed == 0 {' \
'        if 0 != 0 {'

# (d) One of the four raisers is dropped. A boot that ends without a volume and
#     without the flag is the case the hatch exists for, stranded.
mutate handset "$B" "[every branch that ends a boot without a persistent volume raises beg_vol_mount_failed -- all four of them] one branch forgets to raise it" \
'        jr_event(JR_ERR, "ufs", c1, ar_strerror(c1))
        beg_vol_mount_failed = 1' \
'        jr_event(JR_ERR, "ufs", c1, ar_strerror(c1))'

# (e) The same-stamp refusal moves BEHIND the write, so the volume holds the
#     running kernel and only the report is refused.
mutate handset "$B" "[kstage refuses an image carrying this kernel stamp before it writes it -- and a scan that cannot say does not refuse] the refusal is dropped" \
'    if kstage_same_stamp(src, len) != 0 {' \
'    if 0 != 0 {'

# (f) A scan that CANNOT say starts reading as "same", so an image with no
#     sentinel -- or with two -- is refused for a reason nobody can act on.
mutate handset "$B" "[kstage refuses an image carrying this kernel stamp before it writes it -- and a scan that cannot say does not refuse] a failed scan reads as a match" \
'    if st_find(src, len, kso) == 0 { return 0 }' \
'    if st_find(src, len, kso) == 0 { return 1 }'

# (g) The script goes back to upload-then-jump. The kernel refuses it now, so
#     this would fail every swap -- which is exactly what the row should say
#     before anybody discovers it with a cable in their hand.
mutate handset "$SW" "[begonia-swap.sh uploads then stages then loads then jumps in that order] the staging steps are dropped" \
'KSOUT="$(run 40 "kstage")"' \
'KSOUT="skipped"'

# (h) The order is inverted -- load before stage -- which reads back whatever
#     the volume held BEFORE this image was written, and then jumps into it.
mutate handset "$SW" "[begonia-swap.sh uploads then stages then loads then jumps in that order] the load is hoisted above the stage" \
'say "kstage: writing it to the volume"' \
'KLOUT="$(run 30 "kstage load")"
say "kstage: writing it to the volume"'

# --- THE PLANTED RECORD GOES THROUGH THE PERSISTING WRITER --------------------
#
# The mutant is the mistake that was actually made: writing the words straight
# into the page. It looks identical at the prompt -- `md` reads them all back --
# and then the warm reset drops the dirty lines and the next boot finds nothing.
# Measured that way on 2026-09-23 before hlrecplant existed.
mutate handset "$B" "[the planted record goes through beg_tgt_write] the plant stores the words itself instead of persisting them" \
'    beg_tgt_write(4, 0, 0, want)
}' \
'    store64(beg_tgt_at() + 32, want)
}'

# --- PLAN 5 TASK 1: bad.lst ---------------------------------------------------

# (a) The guard is gone, so a jumped kernel condemns the image it is running.
mutate handset "$FB" "[only a kernel that was not jumped may append to bad.lst] the guard is removed" \
'    if beg_jumped() != 0 { return 0 }' \
'    if 0 != 0 { return 0 }'

# (b) The guard survives but moves BELOW the create, so a jumped boot that tries
#     leaves an empty bad.lst behind -- a file the next boot then reads.
mutate handset "$FB" "[only a kernel that was not jumped may append to bad.lst] the guard moves below the create" \
'    if beg_jumped() != 0 { return 0 }
    if fnv == 0 { return 0 }
    if fb_bad_has(fnv) != 0 { return 1 }

    uint64 ino = fs_lookup(FS_ROOT_INODE, fb_bad_name())
    if ino == 0 {
        ino = fs_create(FS_ROOT_INODE, fb_bad_name())
        if ino == 0 { ar_set_err(E_FB_BAD_WRITE)  return 0 }
    }' \
'    if fnv == 0 { return 0 }
    if fb_bad_has(fnv) != 0 { return 1 }

    uint64 ino = fs_lookup(FS_ROOT_INODE, fb_bad_name())
    if ino == 0 {
        ino = fs_create(FS_ROOT_INODE, fb_bad_name())
        if ino == 0 { ar_set_err(E_FB_BAD_WRITE)  return 0 }
    }
    if beg_jumped() != 0 { return 0 }'

# (c) The count returns the byte size, so a torn tail is counted as entries and
#     every lookup reads past the end of the real list.
mutate handset "$FB" "[the bad.lst entry count divides by the fixed line width] the count returns the raw size" \
'    return load64(st + 8) / FB_BAD_LINE' \
'    return load64(st + 8)'

# (d) At the cap the NEWEST is refused instead of the oldest dropped -- the
#     image that just failed goes unrecorded and is chosen again at once.
mutate handset "$FB" "[at the bad.lst cap the OLDEST entry is dropped] the newest is refused instead" \
'    if fs_read(ino, FB_BAD_LINE, all, keep) != keep {' \
'    if 1 != 0 {'

# --- PLAN 5 TASK 2: THE SETTLE ------------------------------------------------

# (a) The settle is never called, which is every kernel before this task: a
#     failed jump is reported and then forgotten, and the chooser picks the same
#     image again next boot.
mutate handset "$B" "[the settle runs inside the journal volume bring-up and before its flush] the call is dropped" \
'    fb_settle()
' \
''

# (b) The settle moves AFTER the flush, so the line explaining why an image was
#     condemned is queued into a ring that kstage_autoboot jumps away from.
mutate handset "$B" "[the settle runs inside the journal volume bring-up and before its flush] the call moves after the flush" \
'    fb_settle()

    uint64 fneed = BEG_TICK_HZ / 20' \
'    uint64 fneed = BEG_TICK_HZ / 20'

# (c) THE MUTE SWAP STOPS BEING RECORDED. Only an explicit BAD verdict settles;
#     a jumped kernel that never reached a verdict -- hung, or up and mute --
#     leaves the latch set and is now forgiven. That is the failure with no
#     evidence of its own, so this mutant is the one that matters.
mutate handset "$FB" "[a jump is settled as failed when the verdict says BAD or when no verdict exists and the latch is still set] the latch case is dropped" \
'        if kstage_latch_seen() != 0 { bad = 1 }' \
'        if 0 != 0 { bad = 1 }'

# (d) An unstaged upload is condemned like any other image, filling bad.lst with
#     FNVs of bytes that exist nowhere and can never be chosen again.
mutate handset "$FB" "[an unstaged upload is never bad-listed and the check precedes the append] the unstaged case is condemned too" \
'    if beg_tgt_src_v == 4 {' \
'    if 0 != 0 {'

# --- PLAN 5 TASK 3: THE KNOWN-GOOD SLOTS --------------------------------------

# (a) The slot index is not range-checked, so a corrupt record claiming slot 7
#     resolves to "b" through fb_slot_name's else-branch and is then verified
#     against b's contents -- a corrupt record passing as a good one.
mutate handset "$FB" "[the known-good slot index is range-checked before the record is published] the range check is removed" \
'    if sl > 1 {
        ar_set_err(E_FB_GOOD_RECORD)
        return 0
    }' \
''

# (b) The check survives but runs after the fields are published, so the bad
#     slot has already been written into fb_good_slot by the time it fails.
mutate handset "$FB" "[the known-good slot index is range-checked before the record is published] the check moves below the publish" \
'    if sl > 1 {
        ar_set_err(E_FB_GOOD_RECORD)
        return 0
    }
    fb_good_slot  = sl' \
'    fb_good_slot  = sl
    if sl > 1 {
        ar_set_err(E_FB_GOOD_RECORD)
        return 0
    }'

# (c) A handset that has never promoted anything starts reporting an error
#     every boot, so the one state that IS a fault -- a record written over --
#     stops standing out from the state every phone ships in.
mutate handset "$FB" "[a missing known-good record is not an error but a corrupt one is] absent is reported as corrupt too" \
'    if ino == 0 { return 0 }
    u8[40] gr_arr' \
'    if ino == 0 { ar_set_err(E_FB_GOOD_RECORD)  return 0 }
    u8[40] gr_arr'

# (d) Both slots resolve to the same file, which is the whole two-slot argument
#     undone: promotion would write the live slot and leave a window with no
#     fallback at all.
mutate handset "$FB" "[the known-good slot is named from the record rather than fixed] both slots name the same file" \
'    if slot == 0 { return fb_slot_a_name() }' \
'    if 0 != 0 { return fb_slot_a_name() }'

# --- PLAN 5 TASK 4: THE CHOOSER -----------------------------------------------

# (a) THE RESET LOOP, IN ONE LINE. The staged image is no longer checked against
#     bad.lst, so the settle condemns it every boot and the loader enters it
#     every boot. Everything keeps working and keeps logging; the handset never
#     gets anywhere.
mutate handset "$B" "[the armed image is checked against bad.lst before it is read back] the check is dropped" \
'    if fb_bad_has(want_fnv) != 0 {' \
'    if 0 != 0 {'

# (b) The check survives but moves below the read-back, so ten seconds of a boot
#     that has already decided are spent reading an image it will refuse.
mutate handset "$B" "[the armed image is checked against bad.lst before it is read back] the check moves below the read-back" \
'    if fb_bad_has(want_fnv) != 0 {
        beg_sh_hex("kstage: the armed image is bad-listed -- not entering it, fnv1a", want_fnv)
        jr_event(JR_WARN, "fallback", 0, "the armed image is bad-listed -- not entering it")
        kstage_back(ks_reuse)
        return
    }' \
''

# (c) The second branch is never called, so a handset with a condemned staged
#     image has a verified known-good slot sitting on its volume and no way to
#     reach it.
mutate handset "$B" "[the known-good attempt runs after the staged one declines and after the volume is mounted] the call is dropped" \
'    fb_try_good()' \
''

# (d) THE LATCH IS IGNORED ON THE FALLBACK PATH. A staged kernel that hung
#     leaves the latch set; F comes back and now spends the same power cycle
#     jumping again, which is the unbounded retry the latch exists to forbid.
mutate handset "$FB" "[the known-good jump obeys the one-jump-per-reset latch and refuses a condemned image] the latch is ignored" \
'    if kstage_latch_seen() != 0 { return }' \
'    if 0 != 0 { return }'

# (e) A condemned known-good image is entered anyway -- the fallback itself
#     becomes the reset loop.
mutate handset "$FB" "[the known-good jump obeys the one-jump-per-reset latch and refuses a condemned image] the bad-list check is dropped" \
'    if fb_bad_has(fb_good_fnv_v()) != 0 {' \
'    if 0 != 0 {'

# --- PLAN 5 TASK 5: PROMOTION -------------------------------------------------

# (a) The poll leaves the main loop, so "the main loop running throughout" stops
#     being true by construction and becomes a claim nothing checks.
mutate handset "$B" "[promotion is polled from inside the main loop after the health poll] the poll leaves the loop" \
'        fb_promote_poll(sys_ticks())' \
''

# (b) The verdict is latched: a check that regresses during the ten minutes is
#     outrun by the deadline and the image is promoted anyway.
mutate handset "$FB" "[a regressed check resets the promotion clock and only a staged boot is promoted] a regressed check no longer resets the clock" \
'    if hl_verdict() != HV_GOOD {
        fb_prom_t0 = 0
        return
    }' \
'    if hl_verdict() != HV_GOOD { return }'

# (c) THE FORTY-SECOND LOOP. The attempt is marked after the work instead of
#     before, so a promotion that fails half-way is retried on the very next
#     pass -- and fails the same way, for ever.
mutate handset "$FB" "[the promotion attempt is marked before the work so a failure is not retried every pass] the flag moves after the work" \
'    fb_prom_done = 1
    fb_promote()' \
'    fb_promote()
    fb_prom_done = 1'

# (d) The commit runs before the read-back, so good.arm can name a slot nobody
#     checked -- which is a fallback the handset trusts and cannot boot.
mutate handset "$FB" "[the promotion reads the slot back and commits good.arm only afterwards] the commit runs before the verify" \
'    uint64 back = fb_file_fnv(dino, beg_tgt_len_v)' \
'    fb_good_write(want, beg_tgt_fnv_v, beg_tgt_len_v, beg_tgt_stamp_v)
    uint64 back = fb_file_fnv(dino, beg_tgt_len_v)'

# (e) Promotion writes the LIVE slot. This is the one mistake that can leave the
#     handset with no good image at all: the window between unlink and a
#     verified copy is tens of seconds long on 13.5 MB.
mutate handset "$FB" "[promotion writes the slot the record does not name] it writes the live slot instead" \
'        if fb_good_slot_v() == 0 { want = 1 }' \
'        if fb_good_slot_v() != 0 { want = 1 }'

# The errno capture goes back to being read at print time, which is what the
# handset caught: fs_lookup succeeds on its way to distinguishing "absent" from
# "corrupt", and a successful call clears the code the message is about.
mutate handset "$B" "[the known-good error code is captured before the lookup that would clear it] the capture moves back to print time" \
'            uint64 gerr = ar_errno()
            if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) == 0 {' \
'            if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) == 0 {'

# --- THE USB CONTROLLER IS HANDED OVER IN RESET -------------------------------
#
# Four mutants, two per rule, and each pair is "the write is gone" and "the
# write is in the wrong place". The second of each pair is the one worth having:
# a reset asserted at the wrong moment is still a reset, so a rule that only
# looked for the register would stay green while the gesture on the wire
# changed.

# (a) The outgoing kernel stops taking the IP down at all -- which is exactly
#     the state every kernel before 2026-09-22 handed over.
mutate handset "$MT" "[mtu3_quiesce leaves the IP in reset for the next kernel -- after the pull-up is down and the host has had its settle] the reset is never asserted" \
'    uint64 r = mtu3_ippc_rd(IPPC_PW_CTRL0)
    mtu3_ippc_wr(IPPC_PW_CTRL0, r | 1)
}' \
'}'

# (b) The reset is asserted FIRST, so the IP goes down while D+ is still pulled
#     up and before the host has had its 20 ms to see the disconnect.
mutate handset "$MT" "[mtu3_quiesce leaves the IP in reset for the next kernel -- after the pull-up is down and the host has had its settle] the reset is hoisted above the pull-up drop" \
'fn mtu3_quiesce() {
    uint64 v = mtu3_mac_rd(MAC_POWER_MGMT)' \
'fn mtu3_quiesce() {
    uint64 rq = mtu3_ippc_rd(IPPC_PW_CTRL0)
    mtu3_ippc_wr(IPPC_PW_CTRL0, rq | 1)
    uint64 v = mtu3_mac_rd(MAC_POWER_MGMT)'

# (c) The incoming kernel goes back to clearing a bit nobody set -- the no-op
#     that made a kexec inherit a running controller.
mutate handset "$MT" "[mtu3_power_up asserts the IP reset and holds it before clearing it -- so a jump out of an older kernel still starts from a cold controller] the assert is dropped and only the clear remains" \
'    uint64 r = mtu3_ippc_rd(IPPC_PW_CTRL0)
    mtu3_ippc_wr(IPPC_PW_CTRL0, r | 1)
    mtu3_delay_ticks(MTU3_RST_TICKS)' \
'    mtu3_delay_ticks(MTU3_RST_TICKS)'

# (d) The hold is dropped, so the pulse has no width: the assert and the
#     release land back to back with nothing between them.
mutate handset "$MT" "[mtu3_power_up asserts the IP reset and holds it before clearing it -- so a jump out of an older kernel still starts from a cold controller] the hold is dropped so assert and release land back to back" \
'    mtu3_ippc_wr(IPPC_PW_CTRL0, r | 1)
    mtu3_delay_ticks(MTU3_RST_TICKS)' \
'    mtu3_ippc_wr(IPPC_PW_CTRL0, r | 1)'

# --- THE RECEIVE PATH'S STAGE TIMERS (rows 37-41) ------------------------------
#
# These five rules guard the only instrument that can say WHICH CPU work the
# 5 GHz ceiling is made of, and every way of breaking one of them produces a
# number rather than an error: a dropped bracket reads as "that stage is free",
# a surviving counter reads as a slower stage, a divide taken first reads as
# zero everywhere. So each row gets a mutant shaped like the mistake it exists
# to catch, and two of these are mistakes that were actually made.

# (a) HALF A BRACKET. The start stays, the accumulate goes: decode + copy --
#     the largest of the five at 30.6 us/frame -- would report exactly nothing.
mutate handset "$LW" "[each receive stage is bracketed by its own CNTVCT pair -- start before accumulate] the parse stage loses its accumulate" \
'    wifi_p_parse = wifi_p_parse + (rdtsc() - pt2)
    uint64 pt3 = rdtsc()' \
'    uint64 pt3 = rdtsc()'

# (b) THE BRACKET INVERTED. Reading the start after the accumulate subtracts a
#     later count from an earlier one; unsigned, that is not a small error but
#     a stage that reports several thousand years per frame.
mutate handset "$LW" "[each receive stage is bracketed by its own CNTVCT pair -- start before accumulate] the recycle stage accumulates before it starts" \
'    uint64 pt4 = rdtsc()
    wpdma_rx_recycle(0, idx)
    wifi_p_recycle = wifi_p_recycle + (rdtsc() - pt4)' \
'    wifi_p_recycle = wifi_p_recycle + (rdtsc() - pt4)
    wpdma_rx_recycle(0, idx)
    uint64 pt4 = rdtsc()'

# (c) A RESET THAT MISSES ONE COUNTER. This is the bug that already happened,
#     in its most survivable form: five stages clear, one carries the previous
#     run's ticks into the next measurement and reports as the slow one.
mutate handset "$LW" "[wifi_p_reset clears every counter including the frame and byte counts] one stage survives the reset" \
'    wifi_p_reorder = 0
    wifi_p_recycle = 0' \
'    wifi_p_reorder = 0'

# (d) THE DIVISOR SURVIVES INSTEAD. Worse than (c) and quieter: every stage
#     clears, the frame count does not, and all five per-frame figures come out
#     proportionally small with nothing to say so.
# The anchor does NOT reach for the closing brace. It did once, and adding two
# counters below the frame count turned this mutant into a silent NO-OP -- the
# fifth time an anchor has been broken by a line appended after it. Anchor the
# order-critical lines and nothing else.
mutate handset "$LW" "[wifi_p_reset clears every counter including the frame and byte counts] the frame count survives the reset" \
'    wifi_p_recycle = 0
    wifi_p_frames  = 0' \
'    wifi_p_recycle = 0'

# (e) FRAMES COUNTED TOO LATE. Move the increment past the MSDU-report return
#     and the divisor stops covering the descriptors the event ring and the
#     invalidate were charged for -- inflating the two largest stages by
#     whatever fraction of traffic is reports.
mutate handset "$LW" "[the frame count covers every serviced descriptor including reports] the count moves below the report return" \
'    wifi_p_frames = wifi_p_frames + 1
    // An MSDU report is not a frame; recycling it is what reads it.
    if data_is_report(b) != 0 {
        wpdma_rx_recycle(0, idx)
        return 0
    }' \
'    // An MSDU report is not a frame; recycling it is what reads it.
    if data_is_report(b) != 0 {
        wpdma_rx_recycle(0, idx)
        return 0
    }
    wifi_p_frames = wifi_p_frames + 1'

# (f) THE DIVIDE TAKEN FIRST. Integer division by a 13 MHz frequency before the
#     billion is applied: a per-frame tick count in the hundreds becomes 0, and
#     the report says every stage costs nothing at all.
mutate handset "$B" "[ns/frame multiplies before it divides -- at 13 MHz the other order is all zeroes] the event ring divides before it multiplies" \
'(wifi_p_service_v() * 1000000000 / phz) / pn' \
'(wifi_p_service_v() / phz * 1000000000) / pn'

# (g) THE SPLIT DISCARDED. Exactly the edit that shipped: cstr_split_word
#     terminates the word in place, so splitting `rest` again yields a pointer
#     at the NUL, `reset` never matches, and the command prints the counters it
#     was asked to clear. Found by typing it on the handset, not by a gate --
#     which is why there is now a gate.
mutate handset "$B" "[the prof sub-word comes from the split's return rather than a second split] the split's return is thrown away" \
'uint64 pr2 = cstr_skip_spaces(cstr_split_word(rest))' \
'cstr_split_word(rest)
        uint64 pr2 = cstr_skip_spaces(rest)'

# (h) THE COPY BRACKET HOISTED OUT OF THE PARSE BRACKET. The decode figure is
#     parse minus copy, so the two regions must nest; side by side, the
#     subtraction describes nothing and underflows when the copy is larger.
mutate handset "$LW" "[the copy region sits inside the parse region so decode can be the difference] the copy bracket is hoisted above the parse bracket" \
'    uint64 pt2 = rdtsc()
    uint64 result = 0' \
'    uint64 pc0 = rdtsc()
    wifi_p_copy = wifi_p_copy + (rdtsc() - pc0)
    uint64 pt2 = rdtsc()
    uint64 result = 0'

# (i) THE ZERO-BYTE GUARD DROPPED. A boot in which every frame is a runt, a
#     non-data frame or oversize copies nothing, and `wifi prof` then divides
#     by zero -- a fault where a missing line was wanted.
mutate handset "$B" "[copy ns/byte is guarded against a zero byte count and multiplies first] the zero-byte guard is dropped" \
'            if pcb != 0 {' \
'            if pcb != 1000000000000 {'

# (j) NS/BYTE DIVIDES BEFORE IT MULTIPLIES, the same 13 MHz rounding as row 40
#     but on the figure that is supposed to be comparable with fnvtime.
mutate handset "$B" "[copy ns/byte is guarded against a zero byte count and multiplies first] ns/byte divides before it multiplies" \
'pcp * 1000000000 / phz / pcb' \
'pcp / phz / pcb * 1000000000'

# (k) BYTES COUNTED OUTSIDE THE BRACKET. Moving the increment above the copy's
#     own start leaves it charging the same payload to a region it is no longer
#     part of -- harmless here, but it is the edit that later becomes "count at
#     the descriptor", which charges the copy for frames it never touched.
mutate handset "$LW" "[copied bytes are counted inside the copy bracket rather than at the descriptor] the byte count moves above the copy bracket" \
'                    uint64 pc0 = rdtsc()
                    wifi_rx_copy(out + 14, b + eoff + 2, payload)
                    wifi_p_copy = wifi_p_copy + (rdtsc() - pc0)
                    wifi_p_copyb = wifi_p_copyb + payload' \
'                    wifi_p_copyb = wifi_p_copyb + payload
                    uint64 pc0 = rdtsc()
                    wifi_rx_copy(out + 14, b + eoff + 2, payload)
                    wifi_p_copy = wifi_p_copy + (rdtsc() - pc0)'

# (l) THE BYTE COUNT SURVIVES THE RESET, so the next run's ns/byte is divided
#     by two runs' worth of payload and reports the copy as twice as fast.
mutate handset "$LW" "[wifi_p_reset clears every counter including the frame and byte counts] the byte count survives the reset" \
'    wifi_p_copy    = 0
    wifi_p_copyb   = 0' \
'    wifi_p_copy    = 0'

# --- THE BLOCK RETAG (rows 45-47) ---------------------------------------------
#
# Five mutants for the ways this goes wrong, and only one of them faults. The
# rest produce a NUMBER: a plausible benchmark result for the wrong memory type,
# which is the exact failure this whole exercise was trying not to have.

# (m) THE DMA BLOCK IS NO LONGER REFUSED. The one that takes the USB console:
#     MTU3's QMU descriptors live in that block, and the console is the channel
#     any diagnosis would have to arrive on.
mutate handset "$MM" "[the retag refuses the DMA and framebuffer blocks before it writes anything] the DMA block is no longer refused" \
'    if index == MMU_DMA_L2_INDEX { return 0 }
' \
''

# (n) A STORE BEFORE THE REFUSALS -- a guard that reports after the damage,
#     which reads as present in review and is absent in fact. This targets the
#     row's ORDER clause specifically: the refusals are all still there, and
#     only their position relative to the write has changed.
#
#     The first attempt anchored the framebuffer refusal and the line after it,
#     and a COMMENT sits between them -- so it matched nothing and scored as a
#     NO-OP. That is the second anchor broken that way tonight. Anchor one line.
mutate handset "$MM" "[the retag refuses the DMA and framebuffer blocks before it writes anything] the descriptor is written before the refusals run" \
'    if index >= 512 { return 0 }' \
'    uint64 a = mmu_l2_base() + index * 8
    uint64 va = 0x40000000 + index * 0x200000
    store64(a, va | attr | mmu_ap_fix())
    if index >= 512 { return 0 }'

# (o) CLEAN INSTEAD OF CLEAN-AND-INVALIDATE. A clean line survives the retag and
#     shadows memory the CPU then reads directly, so non-cacheable memory
#     benchmarks at cache speed.
mutate handset "$MM" "[the block is cleaned and invalidated by line before its descriptor changes] the clean does not invalidate" \
'        mmu_dc_civac(va + off)' \
'        mmu_dc_cvac(va + off)'

# (p) THE MAINTENANCE MOVES AFTER THE DESCRIPTOR STORE, so it runs against a
#     block that is already non-cacheable and cleans nothing that mattered.
mutate handset "$MM" "[the block is cleaned and invalidated by line before its descriptor changes] the maintenance runs after the store" \
'    uint64 off = 0
    while off < 0x200000 {
        mmu_dc_civac(va + off)
        off = off + 64
    }
    store64(a, va | attr | mmu_ap_fix())' \
'    store64(a, va | attr | mmu_ap_fix())
    uint64 off = 0
    while off < 0x200000 {
        mmu_dc_civac(va + off)
        off = off + 64
    }'

# (q) NO TLB INVALIDATE. The walker keeps serving the old attribute, so the pass
#     that follows measures the attribute it was trying to replace.
#     `mmu_tlbi_all()` followed by `return 1` occurs THREE times in this file,
#     so that anchor was ambiguous and mutate refused it. The store above it is
#     unique.
mutate handset "$MM" "[the retag invalidates the TLB after the descriptor store and not before] the TLB is never invalidated" \
'    store64(a, va | attr | mmu_ap_fix())
    mmu_tlbi_all()' \
'    store64(a, va | attr | mmu_ap_fix())'

# --- THE COPY OUT OF THE DMA WINDOW (rows 48-49) ------------------------------
#
# Both of these mutants leave the COPY CORRECT. The bytes still arrive, the
# 13.5 MB body still hashes to the same value, and every functional test stays
# green -- only the time changes, by eleven microseconds a frame. There is no
# behavioural test that can catch either, which is the entire reason they are
# structural rules.

# (r) THE 8-BYTE LOOP RUNS FIRST, so it consumes the whole payload and the ldp
#     path never executes. The change reverted in place, with its code still
#     sitting there being read as if it did something.
mutate handset "$LW" "[the copy runs 16 bytes at a time before it falls back to 8] the 8-byte loop is hoisted above the 16-byte one" \
'    uint64 cp = wifi_cp16_scratch()
    while (c + 16) <= n {' \
'    while (c + 8) <= n {
        store64(dst + c, load64(src + c))
        c = c + 8
    }
    uint64 cp = wifi_cp16_scratch()
    while (c + 16) <= n {'

# (s) ALIGNMENT BY BYTES AGAIN -- the obvious tidy-up. Widening the first loop
#     from 8 to 16 and deleting the 8-byte step looks like simplification and
#     costs eight Device transactions where one would do.
mutate handset "$LW" "[the copy reaches 16-byte alignment with an 8-byte move rather than bytes] the 8-byte alignment step is replaced by byte copies" \
'    if ((src + c) & 15) != 0 {
        if (c + 8) <= n {
            store64(dst + c, load64(src + c))
            c = c + 8
        }
    }' \
'    while c < n && ((src + c) & 15) != 0 {
        store8(dst + c, load8(src + c))
        c = c + 1
    }'

# --- A CORRUPT good.arm MUST NOT LOOK LIKE AN ABSENT ONE (row 50) -------------
#
# This is the mistake plan 5's Task 5 Step 6 names as the one that can leave no
# good image at all, arriving by the one route the existing row did not cover:
# not "promotion writes the live slot" through a readable record, but through a
# record that cannot be read and is assumed to mean nothing is live.

# (t) THE DISTINCTION IS DROPPED and both cases default to slot a again -- the
#     behaviour witnessed overwriting slot a on 2026-09-24.
mutate handset "$FB" "[a promotion refuses a good.arm that is present but unusable] absent and corrupt are collapsed again" \
'        uint64 gerr = ar_errno()
        if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) != 0 {' \
'        uint64 gerr = ar_errno()
        if 0 != 0 {'

# (u) THE ERRNO IS READ AFTER THE LOOKUP THAT CLEARS IT. fs_lookup SUCCEEDS in
#     exactly the case being reported, so the refusal would be journalled with
#     code 0 -- the same trap that made `good` print "error 0" a day earlier.
mutate handset "$FB" "[a promotion refuses a good.arm that is present but unusable] the errno is captured after the lookup" \
'        uint64 gerr = ar_errno()
        if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) != 0 {' \
'        if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) != 0 {
            uint64 gerr = ar_errno()'

# (v) THE CHOOSER GOES SILENT AGAIN on a record that exists and will not parse.
#     The ACTION is unchanged either way -- stay in F -- so no behavioural test
#     can see this; what is lost is the handset's ability to say why it has no
#     fallback, which is the state it was actually left in on 2026-09-24.
mutate handset "$FB" "[the chooser journals a good.arm that is present but unusable] the corrupt case stops being reported" \
'        uint64 terr = ar_errno()
        if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) != 0 {' \
'        uint64 terr = ar_errno()
        if 0 != 0 {'

# (w) AND ITS ERRNO IS READ AFTER THE LOOKUP THAT CLEARS IT, so the fault is
#     journalled as code 0 -- the third appearance of this exact trap.
mutate handset "$FB" "[the chooser journals a good.arm that is present but unusable] the errno is captured after the lookup" \
'        uint64 terr = ar_errno()
        if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) != 0 {' \
'        if fs_lookup(FS_ROOT_INODE, fb_goodarm_name()) != 0 {
            uint64 terr = ar_errno()'

# (x) THE POLL COUNT SLIDES BELOW THE EARLY RETURN and quietly becomes a second
#     frame counter. ns/poll then equals ns/frame exactly, the two quantities
#     stop being distinguishable, and every number printed is still plausible --
#     which is how the tables in docs/RADIO.md read for a day.
#     ANCHORED ON ONE LINE, because the previous anchor took in the statement
#     after it and the event-ring backoff rewrote that statement -- the third
#     anchor broken by an edit landing next to it. The deletion kills the row on
#     its presence clause; the ordering clauses beside it are not separately
#     mutated, because every single-edit way to reorder this line needs a span
#     that swallows a thirty-line comment and would go stale the same way.
mutate handset "$LW" "[polls are counted before the event ring is serviced and before any early return] the poll count is dropped" \
'    wifi_p_polls = wifi_p_polls + 1
' \
''

# (y) THE BACKOFF BECOMES UNCONDITIONAL, so a ring with traffic in it is asked
#     less often than its traffic needs. A full event ring stops the firmware
#     delivering on the DATA ring too, so this is a throughput cliff -- and
#     throughput is precisely what no assertion in this suite can see.
mutate handset "$LW" "[the event-ring backoff skips only after a pass that drained nothing] the skip stops depending on the ring being empty" \
'        if wifi_events_drained == drained0 { wifi_ev_skip = WIFI_EVQ_EVERY - 1 }' \
'        wifi_ev_skip = WIFI_EVQ_EVERY - 1'

# --- THE KEYBOARD'S LAYER KEYS (row 54) ---------------------------------------
#
# SHIFT and the mode key are codes, not characters, because a layer switch
# produces no input. Reaching the character path they would be fed to the line
# editor as 0x105 and 0x106 -- and the panel shell would print whatever the
# glyph renderer makes of a code it has no glyph for, on a keyboard that
# otherwise looks like it is working.

# (z) THE MODE KEY STOPS BEING CONSUMED and falls through to be typed.
mutate handset "$B" "[the keyboard layer keys are handled before the character path] the mode key falls through to the editor" \
'            if kc == KBD_MODE {' \
'            if 0 != 0 {'

# (aa) AND SHIFT DOES. Two mutants rather than one because the row pins both,
#      and a single deletion would leave the other half unproven.
mutate handset "$B" "[the keyboard layer keys are handled before the character path] shift falls through to the editor" \
'            if kc == KBD_SHIFT {' \
'            if 0 != 0 {'

# --- THE USB TX RECOVERY (rows 55-57) -----------------------------------------

# (ab) THE HOST GATE IS DROPPED, so the second stage restarts a queue that is
#      correctly parked on a descriptor nobody has come to collect. Measured on
#      a healthy phone with no reader: a 2,205,216-poll run, 44x the threshold,
#      and the recovery rightly did nothing. Without the gate it would restart
#      the queue every idle minute, and the console keeps working either way --
#      so nothing but this row can see it.
mutate handset "$MT" "[the TX recovery acts only while a host has the port open] the host gate is dropped" \
'txw_stuck_pass(MTU3_RUN_ST, usb_cdc_attached(), MTU3_TXSTUCK_KICK)' \
'txw_stuck_pass(MTU3_RUN_ST, 1, MTU3_TXSTUCK_KICK)'

# (ac) THE RESTART LEAVES txcur WHERE IT WAS. START replays from TXQSAR, which
#      is GPD[0], so the next arm then writes the descriptor the engine is not
#      sitting on -- the exact desynchronisation the restart exists to undo,
#      reintroduced by the fix for it.
mutate handset "$MT" "[the TX restart re-owns the descriptors behind a barrier and resets txcur] txcur is left where it was" \
'    mtu3_d_txcur = 0
    mtu3_d_txbusy = 0
    mtu3_d_txstuckrun = 0' \
'    mtu3_d_txbusy = 0
    mtu3_d_txstuckrun = 0'

# (ad) THE BARRIER GOES, so the descriptor stores to DRAM and the SAR write to
#      the controller are unordered -- the engine can be pointed at descriptors
#      it has not seen zeroed yet. This file's own mtu3_dsb comment is about
#      exactly this pair of slaves.
mutate handset "$MT" "[the TX restart re-owns the descriptors behind a barrier and resets txcur] the barrier before the SAR write is dropped" \
'    mtu3_dsb()
    mtu3_mac_wr(MAC_TXQSAR2, QMU_TX_GPD)' \
'    mtu3_mac_wr(MAC_TXQSAR2, QMU_TX_GPD)'

# (ae) THE INJECTOR RINGS THE DOORBELL, so the engine takes the descriptor, the
#      queue never stalls, and `usbwedge` reports success having tested nothing.
mutate handset "$MT" "[the TX wedge injector arms a descriptor and deliberately does not kick] the injector kicks the queue after arming" \
'    mtu3_dsb()
    mtu3_d_txbusy = 1' \
'    mtu3_dsb()
    mtu3_qmu_kick(MAC_TXQCSR2)
    mtu3_d_txbusy = 1'

# (af) THE AUTOMATIC JOIN LOSES ITS HOOKS -- which is how it was written, and
#      the structural rule is what caught it. `wifi auto` spends about twenty
#      seconds downloading firmware and associating inside one pass of the main
#      loop; without the bracket the checks watching that loop can read a
#      working boot as a stalled one. It fires on EVERY boot, unlike the two
#      prompt-driven entries, so it is the call site that matters most.
mutate handset "$B" "[both rate hooks bracket each entry into command execution] the automatic join runs unbracketed" \
'    beg_rate_cmd_begin()
    uint64 was_sink = beg_sink
    beg_sink = BEG_SINK_USB
    beg_sh_exec(BEG_NETBOOT_CMD(), ev)
    beg_sink = was_sink
    beg_rate_cmd_end()' \
'    uint64 was_sink = beg_sink
    beg_sink = BEG_SINK_USB
    beg_sh_exec(BEG_NETBOOT_CMD(), ev)
    beg_sink = was_sink'

# (ag) THE PASSPHRASE GOES INTO THE JOURNAL, which is the obvious way to write
#      360: the code means "this key was refused", so the key is what a careless
#      author puts in the line. The ring is flushed to files on the volume and
#      printed by `jr`, so that line is the key leaving the handset. This is the
#      one mutant here that is about somebody else's property rather than about
#      the kernel working, and it is a one-identifier edit.
mutate handset "$B" "[no journal line carries the saved passphrase] the refused key is written into the journal" \
'jr_event(JR_ERR, beg_netboot_src(), E_NETBOOT_PSK, WIFI_CFG_SSID)' \
'jr_event(JR_ERR, beg_netboot_src(), E_NETBOOT_PSK, WIFI_CFG_PSK)'

# (ah) THE ADDRESS IS CHECKED BEFORE DHCP RUNS rather than after, which reads
#      the previous boot's address or zero and never the one this join earned.
#      The check is still there, every identifier the rule names is still there,
#      and the command now reports success on a join that leased nothing --
#      which is exactly the failure 361 exists to name.
mutate handset "$B" "[the automatic join is judged on a leased address after the join] the address is checked before the join" \
'        beg_sh_exec(wa_setbss, ev)' \
'        if net_ip() == 0 { jr_event(JR_ERR, beg_netboot_src(), E_NETBOOT_NO_ADDR, WIFI_CFG_SSID) }
        beg_sh_exec(wa_setbss, ev)'

# (ai) AN ABSENT net.cfg IS TREATED AS A FAULT -- a one-word edit that looks
#      like tidying up. Every handset that has never touched the radio then
#      journals an error on every boot, and the lines worth reading are buried
#      under them. The distinction is the whole point of having 358 at all.
#      ANCHORED ON THE LOOKUP ABOVE IT: `if ino == 0 { return 0 }` alone appears
#      three times in this file, and an ambiguous anchor mutates whichever copy
#      comes first -- somewhere the rule was never about.
mutate handset "$B" "[an absent net.cfg is silent while an unparseable one raises 358] a missing file is reported as a parse failure" \
'    uint64 ino = fs_lookup(FS_ROOT_INODE, wifi_cfg_name())
    if ino == 0 { return 0 }' \
'    uint64 ino = fs_lookup(FS_ROOT_INODE, wifi_cfg_name())
    if ino == 0 { wifi_cfg_err = E_NETCFG_PARSE  return 0 }'

# (aj) CAPTURE MOVES BELOW THE MUTE CHECK -- which reads as a tidy-up, since the
#      mute check is the cheap early return and belongs first by every ordinary
#      style rule. It also makes the reporter capture NOTHING on exactly the
#      boot it was written for, while every bench run with a healthy console
#      goes on passing.
mutate handset "$B" "[the capture sink runs before the mute check not after it] the mute check is hoisted above the capture" \
'    if beg_cap_on != 0 {
        if beg_cap_len < BEG_CAP_CAP {
            store8(BEG_CAP_BUF + beg_cap_len, c)
            beg_cap_len = beg_cap_len + 1
        } else {
            beg_cap_drop = beg_cap_drop + 1
        }
    }
    if beg_mute != 0 { return }' \
'    if beg_mute != 0 { return }
    if beg_cap_on != 0 {
        if beg_cap_len < BEG_CAP_CAP {
            store8(BEG_CAP_BUF + beg_cap_len, c)
            beg_cap_len = beg_cap_len + 1
        } else {
            beg_cap_drop = beg_cap_drop + 1
        }
    }'

# (ak) THE BUILDER GAINS AN EARLY RETURN, the most ordinary edit in the world --
#      a command that is not present, skip the rest. It leaves beg_mute set, and
#      the handset is silent for the remainder of the boot: a diagnostic turned
#      into the worst fault on the device.
mutate handset "$B" "[building the report restores the console on its single exit] an early return leaves the console muted" \
'        beg_sh_exec(beg_rep_cmd(i), ev)' \
'        if beg_rep_cmd(i) == 0 { return 0 }
        beg_sh_exec(beg_rep_cmd(i), ev)'

# (al) A CLOSE IS TAKEN AS DELIVERY. The session ended tidily, so it worked --
#      except the collector sends EXIT only after the fsync and the rename, so
#      without it all that is known is that a connection finished.
mutate handset "$B" "[the report is delivered only on a zero exit record from the collector] a clean close counts as delivery" \
'    if saw == 0 { return ar_set_err(E_REPORT_NO_ACK) }
    if status != 0 { return ar_set_err(E_REPORT_NO_ACK) }
    return 1' \
'    return 1'

# (am) THE STATUS BYTE IS READ AND NEVER LOOKED AT -- which is what happens when
#      somebody adds the EXIT check and stops at "an EXIT arrived". A collector
#      whose rename failed says so in that byte.
mutate handset "$B" "[the report is delivered only on a zero exit record from the collector] a non-zero exit still counts as delivery" \
'    if status != 0 { return ar_set_err(E_REPORT_NO_ACK) }
    return 1' \
'    return 1'

# (an) THE PIN IS DROPPED. Nothing else on the handset notices: the report is
#      built, sent and acknowledged exactly as before -- by whoever answered on
#      that address. This is the mutant that matters most and the one a runtime
#      test on a friendly network cannot see.
mutate handset "$B" "[the diagnostic report only talks to the pinned collector] the host key pin is dropped" \
'    if arsh_tcp_connect(beg_rep_ip, beg_rep_port, BEG_REP_PIN) == 0 {' \
'    if arsh_tcp_connect(beg_rep_ip, beg_rep_port, 0) == 0 {'

# (ao) THE CHUNK BECOMES A LITERAL that happens to be right today. It is a
#      number kept in step by hand with AT_CAP in another file, and when that
#      moves every report dies with E_ARSH_RECORD_LONG -- on the boot where the
#      report was the only way to find anything out.
mutate handset "$B" "[the report chunk size is derived from the transport capacity] the chunk size becomes a literal" \
'    uint64 chunk = arsh_tcp_cap() - 32' \
'    uint64 chunk = 8160'

# (ap) AN ENTRY FALLS OUTSIDE ITS BRACKET -- the half the positional rule exists
#      for, and the half adjacency could never have caught on its own, because
#      the hooks are still a matched pair in the right order with nothing wedged
#      between them. They simply no longer contain the twenty seconds of work.
mutate handset "$B" "[both rate hooks bracket each entry into command execution] the automatic join runs after its window closes" \
'    beg_rate_cmd_begin()
    uint64 was_sink = beg_sink
    beg_sink = BEG_SINK_USB
    beg_sh_exec(BEG_NETBOOT_CMD(), ev)
    beg_sink = was_sink
    beg_rate_cmd_end()' \
'    beg_rate_cmd_begin()
    beg_rate_cmd_end()
    uint64 was_sink = beg_sink
    beg_sink = BEG_SINK_USB
    beg_sh_exec(BEG_NETBOOT_CMD(), ev)
    beg_sink = was_sink'

# (aq) THE ARM IS NOT SPENT -- which is what this code did until 2026-09-25, and
#      it reads like the obvious thing: the latch is the per-boot state, so
#      clearing the latch is "done". The PMIC bit is what survives a cold boot,
#      and leaving it set means every power cycle re-enters the same staged
#      image. When that image is the one whose console is broken, the handset is
#      unreachable and nothing on it can be told to stop.
#      ANCHORED ON THE LINE ABOVE IT, because `kstage_disarm` writes the same
#      register with the same guard -- the bare line appears twice and an
#      ambiguous anchor mutates the typed command instead of the automatic path
#      this row is about.
mutate handset "$B" "[a staged image that arrives spends its arm and checks that it did] the arm bit is left set" \
'    rec_persist(kstage_jumper_at())
    if rtc_kstage_arm_write(0) == 0 {' \
'    rec_persist(kstage_jumper_at())
    if 0 != 0 {'

# (ar) THE USB CHECK ANSWERS EARLY AGAIN. One line: pass the moment bytes flow,
#      exactly as it did before. Every bench boot still passes, because on a
#      healthy handset the queue does not wedge -- and a mute console sails
#      through to a good verdict, which is the failure this row exists for.
mutate handset "$B" "[the usb check latches that bytes flowed and only judges the queue after the settle] the check passes as soon as bytes flow" \
'    if beg_usb_flowed == 0 { return HL_PENDING }' \
'    if beg_usb_flowed != 0 { return HL_PASS }'

# (as) A WEDGE BECOMES UNDECIDED INSTEAD OF FAILED. The check still notices, and
#      the handset still does nothing -- only HL_FAIL reaches a BAD verdict, and
#      only a BAD verdict resets a jumped kernel into the flashed one. This is
#      the difference between a phone that rescues itself and one that reports
#      its own death to a console nobody can read.
mutate handset "$B" "[the usb check latches that bytes flowed and only judges the queue after the settle] a wedged queue is UNKNOWN rather than FAIL" \
'    if w == 1 { return HL_FAIL }' \
'    if w == 1 { return HL_UNKNOWN }'

# (at) THE SETTLE OUTLASTS THE DEADLINE. 15 -> 25 with the deadline at 20: the
#      check can no longer resolve at all, so a wedge times out as UNDECIDED
#      (343) rather than failing, and a HEALTHY boot stops reaching a verdict
#      too. Two numbers in two files, and nothing but the row compares them.
mutate handset "$B" "[the usb settle resolves before the usb deadline expires] the settle outlasts the deadline" \
'static uint64 BEG_HL_USB_SETTLE = 15' \
'static uint64 BEG_HL_USB_SETTLE = 25'

# (au) THE SLOT BECOMES A PREFERENCE AGAIN -- which is what it was, and it looks
#      like a simplification: the chooser already refuses a bad-listed slot and
#      a slot holding the running kernel, so what is this extra gate for? It is
#      what stops a freshly flashed kernel being handed straight back to an
#      image promoted days earlier. Without it `fastboot flash` reports success
#      and changes nothing that runs, which is how a night gets lost.
mutate handset "$FB" "[the known-good slot is entered only against evidence and before the slot is read] the slot is preferred rather than fallen back to" \
'    if condemned == 0 && begonia_boot_attempts() < FB_GOOD_AFTER {
        return
    }' \
'    if condemned == 0 && begonia_boot_attempts() < 0 {
        return
    }'

# (av) THE GATE MOVES BELOW THE READ. Still correct, and it now pays a 13.5 MB
#      read and its ten seconds on every boot that was never going to fall back
#      -- on a path whose whole justification is that it costs an unarmed
#      handset nothing.
mutate handset "$FB" "[the known-good slot is entered only against evidence and before the slot is read] the evidence is checked after the slot is read" \
'    uint64 mine = beg_stamp_id()
    uint64 condemned = 0
    if mine != 0 { condemned = fb_bad_has(mine) }
    if condemned == 0 && begonia_boot_attempts() < FB_GOOD_AFTER {
        return
    }' \
'    uint64 mine = beg_stamp_id()
    uint64 condemned = 0'

# (aw) THE THRESHOLD REACHES THE GIVE-UP POINT. begonia_boot_attempts sends the
#      handset to fastboot at 3, so a fallback at 3 fires on the boot that has
#      already stopped trying -- the recovery exists and can never run.
mutate handset "$FB" "[the known-good fallback fires before the handset gives up and goes to fastboot] the fallback threshold reaches the give-up point" \
'static uint64 FB_GOOD_AFTER = 2' \
'static uint64 FB_GOOD_AFTER = 3'

# (ax) THE ORDER GOES, AND ONLY THE ORDER. Both checks are still there and both
#      still run -- the peer is simply served first and asked afterwards. A
#      friendly client notices nothing, because it sends its auth first anyway.
#      An unfriendly one gets its EXEC executed and then gets refused.
mutate handset "$AS" "[the inbound shell demands an auth record first and acts on nothing else in that state] an EXEC is acted on before the auth" \
'        if as_opcode != arsh_ch_auth() {
            as_refused = as_refused + 1' \
'        if as_opcode == arsh_ch_exec() { as_execs = as_execs + 1  return 1 }
        if as_opcode != arsh_ch_auth() {
            as_refused = as_refused + 1'

# (ay) THE ALLOW-LIST STOPS BEING CONSULTED. The signature still verifies, so
#      every authorised client still works and every test that uses one still
#      passes -- and anybody at all may now open a shell with a key they made a
#      second ago. This is the single most dangerous line to lose in this file
#      and the cheapest to lose it in: one `if` among four.
mutate handset "$AS" "[a verified signature is still checked against the allow-list] the allow-list is not consulted" \
'        if arsh_srv_trust_has(arsh_auth_key(as_pt + 1)) == 0 {
            as_refused = as_refused + 1
            jr_event(JR_WARN, "arshsrv", E_ASRV_AUTH, "a client key is not in the allow-list")
            arsh_srv_relisten()
            return 0
        }' \
'        '

# (az) AN EMPTY ALLOW-LIST LISTENS ANYWAY. Harmless in isolation -- it refuses
#      every caller -- and it is the state a wrong path, an unmounted volume or
#      a skipped deployment step produces. Combined with (ay) it is an open
#      shell, and the two are one careless afternoon apart.
mutate handset "$AS" "[the inbound shell refuses to listen with no host key or an empty allow-list] an empty allow-list listens anyway" \
'    if as_trust_n == 0 { return ar_set_err(E_ASRV_AUTH) }' \
'    '

# (ba) THE UNAUTHENTICATED PEER KEEPS THE SOCKET. net/tcp.kr has one control
#      block, so a peer that connects and says nothing owns the handset's only
#      connection for the rest of the boot -- including the reporter's way out.
#      No error, no log, no recovery: the service is simply never available
#      again, which is the cheapest denial there is against this board.
mutate handset "$AS" "[an unauthenticated peer is timed out and the socket goes back to listening] the handshake deadline is dropped" \
'    if as_state != ASRV_READY && as_state != ASRV_PUT && as_state != ASRV_PUT_DRAIN {
        if sys_ticks() - as_t0 > ASRV_DEADLINE * as_hz {' \
'    if as_state == ASRV_OFF {
        if sys_ticks() - as_t0 > ASRV_DEADLINE * as_hz {'

# (bb) THE LENGTH IS TRUSTED BEFORE IT IS AUTHENTICATED. The prefix is the AAD,
#      so it IS authenticated -- but only after the bytes are in the buffer, and
#      the copy is what the bound protects. It is the one field an
#      unauthenticated peer controls, and the check reads like belt-and-braces
#      next to a MAC that covers it.
mutate handset "$AS" "[an oversized record is refused before it is copied and the direction rule is enforced] the size bound moves after the copy" \
'    if ptlen + 20 > AS_CAP { ar_set_err(E_ASRV_PROTO)  return 2 }' \
'    '

# (bc) THE DIRECTION RULE GOES. This end is a SERVER, so an EXIT or a STDERR did
#      not come from a client -- a peer that sends one is either broken or
#      probing, and acting on it is how a server ends up interpreting its own
#      replies. The client binding enforces the mirror of this and has since it
#      was written.
mutate handset "$AS" "[an oversized record is refused before it is copied and the direction rule is enforced] a server accepts opcodes only a server may send" \
'    if arsh_ch_allowed(as_opcode, 1) == 0 { ar_set_err(E_ASRV_PROTO)  return 2 }' \
'    '

# (bd) THE ATTACHMENT GATE GOES, and nothing at runtime notices: the only caller
#      reaches this predicate solely when a host IS attached. What it costs is a
#      predicate that calls an unplugged phone's perfectly healthy queue a
#      wedge -- and that answer feeds a BAD verdict, which resets the handset.
mutate handset "$MT" "[a stalled queue with no host attached is not reported as a wedge] the attachment gate is dropped" \
'    if usb_cdc_attached() == 0 { return 0 }
    if mtu3_d_txbusy == 0 { return 0 }' \
'    if mtu3_d_txbusy == 0 { return 0 }'

restore
echo "=== $killed killed / $survived survived / $noop no-op ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
