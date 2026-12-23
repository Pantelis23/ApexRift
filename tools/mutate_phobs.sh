#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation campaign for the phone-observability pure units (phone-observe plan).
#
# WHY THIS FILE EXISTS. Every row in tests/fixtures/a64_obs_witness.kr passed the
# first time it ran, and this tree's rule is that a green first try is a claim
# about the test, not about the code. Each mutant below changes one decision in
# the unit under test and must make a NAMED row fail.
#
# CHEAP BY CONSTRUCTION. The units are pure, so every mutant is checked under
# QEMU against the witness; nothing here touches the handset.
#
# Task 1 owns the txpush mutants (X1-X6, Y1-Y5, W1); Task 2 the proglive
# mutants (L1-L14); Task 3 the arxsvc hook mutants (A1-A15); Task 4 the begonia
# F1 wiring mutants (B1-B5, B1b-B5b for the conjuncts; fix round 1 adds the
# tx_push_run mutants T1-T7 and B4c, B5c, B20-B28b; fix round 2 B21c, B21d,
# B29, B29b); Task 5 the begonia F2 wiring mutants (fix round 1: B30-B34 for
# the pinned liveness bodies, B35 for the no-FP row) (B6-B10, B15, B16, B19,
# their conjunct mutants B6b-B19b, and B4d, B21e, B22b for the interrupt-side
# push the Task 4 rows were widened to). Task 7 the kimg mutants (K1-K9); Task 8
# the image_size wiring mutants (B11-B14, B17, B18 delete each site; the b and c
# forms alter it in place and move it past its mark; B36 the shared helper).
#
# THE THIRD RUNNER, wiring(), judges a mutant of a boards/begonia file: the
# handset kernel runs nowhere else, so its wiring is pinned by
# tools/check_phobs_wiring.py, whose rows W<n> are the ids (lower-cased, w1).
# The mutated begonia.kr must still COMPILE, or the mutant is INVALID: a rule
# that goes red on a tree that does not build proves nothing.
#
# TWO RUNNERS. A mutant of a pure unit is judged by the witness above. A mutant
# of core/arxsvc.kr or arch/arm64/a64_svc.kr is judged by preempt_remote(): the
# two existing arm64 harnesses, tests/arm64_preempt.kr (one core) and
# tests/arm64_remote_prog.kr (three), whose FAIL labels are turned into ids by
# lower-casing and folding every run of other characters into one '-' --
# "flush: never on the program's core" is flush-never-on-the-program-s-core.
#
# THE MUTATION PHASE RUNS ONLY IN A GIT-ARCHIVE SCRATCH. It edits core/ and tests/
# files in place and restores them with `cp`, a shape that has eaten a committed fix
# before (2026-09-21). It therefore refuses to run where $DIR/.git exists:
#     git -C <worktree> archive <commit> | tar -x -C /tmp/claude-1000/<scratch>
#     mkdir -p <scratch>/ci && cp -a <worktree>/ci/.krc <scratch>/ci/.krc   (a copy, no symlink)
#     (cd <scratch> && TMPDIR=<scratch> tools/mutate_phobs.sh)
# MUTATE_BASELINE_ONLY=1 (hardtest) takes no snapshot and writes nothing in the tree.
#
# EVERY MUTANT NAMES THE ROW IT MUST KILL: "<id> [<row>,<row>] <what it does>", the
# mutate_ui.sh shape. A mutant counts as killed only if every named row printed
# FAIL; a kill on other rows alone is WRONG ROW and fails the campaign, and a name
# with no [rows] stops it. QEMU is killed by its saved PID, never by pattern.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
W=tests/fixtures/a64_obs_witness.kr
TARGETS="core/machine.kr crypto/tls_conn.kr core/txpush.kr core/proglive.kr tests/fixtures/a64_obs_witness.kr core/arxsvc.kr arch/arm64/a64_svc.kr boards/begonia/begonia.kr boards/begonia/mtu3.kr boards/begonia/ufs.kr boards/begonia/kimg.kr boards/begonia/fallback.kr arch/arm64/a64_smp.kr arch/arm64/mmu_arm64.kr tools/a64emu.kr tools/tablepages.kr core/txreplay.kr core/txwedge.kr core/usb_ch9.kr tools/image-slots.sh tools/begonia-swap.sh progs/obs.kr tests/fixtures/obs_prog_fixture.kr"
KRC="$DIR/ci/.krc/kernrift/build/krc2"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
TMP="${TMPDIR:-/tmp}/mutphobs.$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT
KILLED=0; SURV=0

# Run the witness and print the labels that FAILED, or "clean" if none did.
witness() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$W" -o "$TMP/w.img" >/dev/null 2>&1 || { echo "COMPILE-FAILED"; return; }
    : > "$TMP/w.log"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$TMP/w.log" -monitor none -kernel "$TMP/w.img" >/dev/null 2>&1 &
    local qpid=$!
    for _ in $(seq 1 200); do
        grep -qa "OBS DONE" "$TMP/w.log" 2>/dev/null && break
        sleep 0.1
    done
    kill "$qpid" >/dev/null 2>&1; wait "$qpid" 2>/dev/null
    grep -qa "OBS DONE" "$TMP/w.log" || { echo "NO-OUTPUT"; return; }
    local f
    f="$(grep -oa '^FAIL [a-z0-9-]*' "$TMP/w.log" | sed 's/^FAIL //' | tr '\n' ' ')"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

# One arm64 harness under QEMU (GICv3, as test-arm64.sh runs it). Prints the
# slugged labels that FAILED, nothing if none did, or COMPILE-FAILED/NO-OUTPUT.
# $1 source, $2 tag, $3 the DONE marker, $4 -smp.
harness() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$1" -o "$TMP/$2.img" > "$TMP/$2.cc" 2>&1 || {
        # Say WHY on stderr (the campaign log): an INVALID with no reason cannot
        # be told apart from a full /tmp.
        echo "    [$2: $(grep -m1 -i 'error' "$TMP/$2.cc")]" >&2
        echo "COMPILE-FAILED"; return; }
    : > "$TMP/$2.log"
    timeout 90 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -smp "$4" -m 512 \
        -display none -serial "file:$TMP/$2.log" -monitor none -kernel "$TMP/$2.img" >/dev/null 2>&1 &
    local qpid=$!
    for _ in $(seq 1 400); do
        grep -qa "$3" "$TMP/$2.log" 2>/dev/null && break
        sleep 0.2
    done
    kill "$qpid" >/dev/null 2>&1; wait "$qpid" 2>/dev/null
    grep -qa "$3" "$TMP/$2.log" || { echo "NO-OUTPUT"; return; }
    # EVERY ROW MUST HAVE REPORTED. Only FAIL lines are read below, so a log that
    # lost lines would read as rows passing. The baseline's count of PASS/FAIL
    # lines is the reference; a mutant whose log has a different count is
    # not judged (no mutant here adds or removes a row).
    local nrows; nrows="$(grep -ac '^\(PASS\|FAIL\) ' "$TMP/$2.log")"
    local want; want="$(cat "$TMP/$2.rows" 2>/dev/null)"
    if [ -z "$want" ]; then echo "$nrows" > "$TMP/$2.rows"
    elif [ "$nrows" != "$want" ]; then
        echo "    [$2: $nrows row lines, the baseline had $want]" >&2
        echo "NO-OUTPUT"; return
    fi
    grep -a '^FAIL ' "$TMP/$2.log" | sed 's/^FAIL //' \
        | tr 'A-Z' 'a-z' | sed 's/[^a-z0-9][^a-z0-9]*/-/g; s/^-//; s/-$//' | tr '\n' ' '
}

# Both harnesses; the union of their failed rows, or "clean".
preempt_remote() {
    local a b
    a="$(harness tests/arm64_preempt.kr pre "PREEMPT DONE" 1)"
    case "$a" in COMPILE-FAILED|NO-OUTPUT) echo "$a"; return ;; esac
    b="$(harness tests/arm64_remote_prog.kr rp "REMOTE DONE" 3)"
    case "$b" in COMPILE-FAILED|NO-OUTPUT) echo "$b"; return ;; esac
    local f="$a $b"
    f="$(echo $f)"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

# The begonia wiring checker. Prints the failed row ids (w1 ...), "clean", or
# COMPILE-FAILED when the board kernel no longer builds (the gate's own flags).
wiring() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x41000000 --load-addr=0x40080000 \
        boards/begonia/begonia.kr -o "$TMP/beg.img" > "$TMP/beg.cc" 2>&1 || {
        echo "    [begonia: $(grep -m1 -i 'error' "$TMP/beg.cc")]" >&2
        echo "COMPILE-FAILED"; return; }
    local out f rc
    out="$(python3 tools/check_phobs_wiring.py 2>&1)"; rc=$?
    # Every declared row must have reported, or nothing below can be read.
    if ! printf '%s\n' "$out" | grep -q '^  \(PASS\|FAIL\): W[0-9]'; then echo "NO-OUTPUT"; return; fi
    if printf '%s\n' "$out" | grep -q 'rows reported, EXPECT_ROWS'; then echo "NO-OUTPUT"; return; fi
    f="$(printf '%s\n' "$out" | sed -n 's/^  FAIL: \(W[0-9]*\) .*/\1/p' | tr 'A-Z' 'a-z' | tr '\n' ' ')"
    f="$(echo $f)"
    # THE EXIT CODE IS EVIDENCE TOO (review M3). A checker that printed some
    # rows and then died on a traceback leaves no FAIL row and no count line;
    # read only the text, that is "clean". Non-zero with no FAIL row is not.
    if [ "$rc" -ne 0 ] && [ -z "$f" ]; then echo "    [wiring: rc $rc with no FAIL row]" >&2; echo "NO-OUTPUT"; return; fi
    if [ "$rc" -eq 0 ] && [ -n "$f" ]; then echo "    [wiring: rc 0 with FAIL rows]" >&2; echo "NO-OUTPUT"; return; fi
    # ROW fp (Task 5 review M1): the mutated image's own words, decoded --
    # test-arm64.sh's "no FP/SIMD in the kernel" row, on the image just built.
    python3 tools/check_no_fp.py "$TMP/beg.img" > "$TMP/fp.out" 2>&1 || f="$(echo $f fp)"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

# The handset fixture, judged two ways (phone-observe Task 6). First test-arm64.sh's
# "progs/obs.kr compiles" row, with the same command: a build failure prints the row
# id obs-compile (here that IS the kill, so it is not COMPILE-FAILED). Then the
# behaviour rows of tests/arm64_obsprog.kr, which RUNS the container at EL0: the
# fixture is regenerated from the (mutated) source first when $1 is 1, and the FAILed
# labels are printed, or "clean". $1 is 0 for the baseline, which must write nothing
# in the tree (MUTATE_BASELINE_ONLY).
obsrun() {
    "$KRC" --asm-strict --arch=arm64 --target=none --emit=arx progs/obs.kr -o "$TMP/obs.arx" >/dev/null 2>&1 \
        || { echo "obs-compile"; return; }
    if [ "$1" = 1 ]; then
        ARCH=arm64 SRC=progs/obs.kr OUT=tests/fixtures/obs_prog_fixture.kr PREFIX=OBS_PROG FN=obs_prog_build EXPECT=0 \
            tools/gen-svc-fixture.sh >/dev/null 2>&1 || { echo "COMPILE-FAILED"; return; }
    fi
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        tests/arm64_obsprog.kr -o "$TMP/op.img" >/dev/null 2>&1 || { echo "COMPILE-FAILED"; return; }
    : > "$TMP/op.log"
    timeout 90 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 \
        -display none -serial "file:$TMP/op.log" -monitor none -kernel "$TMP/op.img" >/dev/null 2>&1 &
    local qpid=$!
    for _ in $(seq 1 400); do
        grep -qa "OBSPROG DONE" "$TMP/op.log" 2>/dev/null && break
        sleep 0.2
    done
    kill "$qpid" >/dev/null 2>&1; wait "$qpid" 2>/dev/null
    grep -qa "OBSPROG DONE" "$TMP/op.log" || { echo "NO-OUTPUT"; return; }
    local f
    f="$(grep -oa '^FAIL [a-z0-9-]*' "$TMP/op.log" | sed 's/^FAIL //' | tr '\n' ' ')"
    f="$(echo $f)"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

# arch/arm64/a64_smp.kr: the PSCI bring-up test under QEMU, whose last "SMP FAIL" is the row
# id. Only the rows Task tx-wedge added are named here; the rest of that file is arm64's.
smprun() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 tests/arm64_smp.kr -o "$TMP/smp.img" >/dev/null 2>&1 \
        || { echo "COMPILE-FAILED"; return; }
    : > "$TMP/smp.log"
    timeout 60 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -smp 4 -m 512 \
        -display none -serial "file:$TMP/smp.log" -monitor none -kernel "$TMP/smp.img" >/dev/null 2>&1 &
    local qpid=$!
    for _ in $(seq 1 300); do
        grep -qa "SMP OK\|SMP FAIL" "$TMP/smp.log" 2>/dev/null && break
        sleep 0.1
    done
    kill "$qpid" >/dev/null 2>&1; wait "$qpid" 2>/dev/null
    if grep -qa "SMP OK" "$TMP/smp.log"; then echo clean; return; fi
    case "$(grep -a "SMP FAIL" "$TMP/smp.log" | tail -1)" in
        "") echo "NO-OUTPUT" ;;
        *mask*|*"counts as a running core"*) echo "smp-on-mask" ;;
        *) echo "smp-other" ;;
    esac
}

# tools/check_adopt.sh, which runs the kernel under this tree's emulator as each party
# that can hand the phone over. The id is the first word of a FAIL row.
adoptrun() {
    local out f
    out="$(KRC="$KRC" bash tools/check_adopt.sh 2>&1)"
    if printf '%s\n' "$out" | grep -q 'FAIL: adopt-build'; then echo "COMPILE-FAILED"; return; fi
    printf '%s\n' "$out" | grep -q '^  \(PASS\|FAIL\): adopt-control' || { echo "NO-OUTPUT"; return; }
    f="$(printf '%s\n' "$out" | sed -n 's/^  FAIL: \(adopt-[a-z0-9-]*\) .*/\1/p' | tr '\n' ' ')"
    f="$(echo $f)"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

# The runner a mutant is judged by follows the file it mutates -- or, for a mutant that
# names an adopt- row, is that gate: it takes 10 s, so the other mutants do not pay for it.
# W43 reads every file with an fs_read in it, whoever judges that file's other mutants.
judge() {
    case "${rows:-}" in *adopt-*) adoptrun; return ;; w43) wiring; return ;; esac
    case "$1" in
        progs/obs.kr) obsrun 1 ;;
        core/arxsvc.kr|arch/arm64/a64_svc.kr) preempt_remote ;;
        boards/begonia/kimg.kr) witness ;;
        arch/arm64/a64_smp.kr) smprun ;;
        core/usb_ch9.kr|tools/image-slots.sh|tools/begonia-swap.sh) wiring ;;
        boards/begonia/*) wiring ;;
        *) witness ;;
    esac
}

# mutate "<id> [<row>,<row>] text" <file> 'old' 'new' ['old2' 'new2']  -- every
# anchor must match exactly once; the named rows must ALL print FAIL. The optional
# second pair is a second edit in the same file, applied after the first, for a
# mutant that moves a line. A compile failure or a silent
# witness is NOT a kill, and neither is a kill on rows the name does not list.
mutate() {
    # ${4-...}, not ${4:-...}: an explicit '' replacement is a deletion, and the
    # ":-" form silently turned it into "    // MUTANT" glued to the next line.
    local name="$1" file="$2" old="$3" new="${4-    // MUTANT}" old2="${5-}" new2="${6-}"
    local rows
    rows="$(printf '%s' "$name" | sed -n 's/^[^ ]* \[\([^]]*\)\].*/\1/p' | tr ',' ' ')"
    if [ -z "$rows" ]; then echo "mutate_phobs: '$name' names no [rows]" >&2; exit 2; fi
    restore
    OLD="$old" NEW="$new" OLD2="$old2" NEW2="$new2" python3 - "$file" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import io,os,sys
p=sys.argv[1]; old=os.environ["OLD"]; new=os.environ["NEW"]
s=io.open(p,encoding='utf-8').read()
assert s.count(old)==1, "pattern not unique (%d): %s" % (s.count(old), old)
s=s.replace(old,new,1)
old2=os.environ["OLD2"]; new2=os.environ["NEW2"]
if old2:
    assert s.count(old2)==1, "second pattern not unique (%d): %s" % (s.count(old2), old2)
    s=s.replace(old2,new2,1)
io.open(p,'w',encoding='utf-8').write(s)
PY
    local out; out="$(judge "$file")"
    case "$out" in
        clean) echo "  $name: SURVIVED -- the witness still passes every row"; SURV=$((SURV+1)); return ;;
        COMPILE-FAILED|NO-OUTPUT) echo "  $name: INVALID ($out) -- not a kill"; SURV=$((SURV+1)); return ;;
    esac
    local r missing=""
    for r in $rows; do
        case " $out " in *" $r "*) ;; *) missing="$missing $r" ;; esac
    done
    if [ -n "$missing" ]; then
        echo "  $name: WRONG ROW (died on: $out; named but not red:$missing) -- not a kill"
        SURV=$((SURV+1))
    else
        echo "  $name: killed ($out)"; KILLED=$((KILLED+1))
    fi
}

# EVERY MUTANT ID ONCE (tx-wedge review M-5; phone-run's guard). The tally and every
# review cite mutants by id, and this file once carried two T1-T7 sets.
PHOBS_DUPS="$(grep -o '^mutate "[^ ]*' "$DIR/tools/mutate_phobs.sh" | sort | uniq -d | tr '\n' ' ')"
if [ -n "$PHOBS_DUPS" ]; then echo "mutate_phobs: duplicate mutant ids: $PHOBS_DUPS" >&2; exit 2; fi

echo "=== baseline (must be clean, or every kill below is meaningless) ==="
BASE="$(witness)"
if [ "$BASE" = "clean" ]; then echo "  baseline: PASS"
else echo "  baseline: FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi
BASE="$(preempt_remote)"
if [ "$BASE" = "clean" ]; then echo "  baseline (arm64 preempt + remote harnesses): PASS"
else echo "  baseline (arm64 preempt + remote harnesses): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi
BASE="$(wiring)"
if [ "$BASE" = "clean" ]; then echo "  baseline (begonia wiring rules): PASS"
else echo "  baseline (begonia wiring rules): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi
BASE="$(smprun)"
if [ "$BASE" = "clean" ]; then echo "  baseline (other cores): PASS"
else echo "  baseline (other cores): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi
BASE="$(adoptrun)"
if [ "$BASE" = "clean" ]; then echo "  baseline (stale cache lines): PASS"
else echo "  baseline (stale cache lines): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi

BASE="$(obsrun 0)"
if [ "$BASE" = "clean" ]; then echo "  baseline (progs/obs.kr: compile row + the EL0 run, tests/arm64_obsprog.kr): PASS"
else echo "  baseline (progs/obs.kr: compile row + the EL0 run, tests/arm64_obsprog.kr): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh: catches a stale expectation in minutes.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

if [ -e "$DIR/.git" ]; then
    echo "mutate_phobs: $DIR/.git exists -- the mutation phase runs only in a git-archive scratch copy"
    exit 1
fi
# From here on the tree is edited: snapshot every target and restore on any exit.
for t in $TARGETS; do mkdir -p "$TMP/orig/$(dirname "$t")"; cp "$t" "$TMP/orig/$t"; done
restore() { for t in $TARGETS; do cp "$TMP/orig/$t" "$t"; done; }
trap 'restore; rm -rf "$TMP"' EXIT

echo "=== txpush mutants (core/txpush.kr) ==="

# X1: without the latched branch a blocked caller runs the full bounded loop.
mutate "X1 [txp-blocked-one-call] the latched branch removed" core/txpush.kr '    if blocked != 0 {
        call_ptr(svc_fn)
        if call_ptr(count_fn) == 0 { return 0 }
        return 1
    }' '    // MUTANT'

# X2: a give-up that reports "not blocked" never sets the latch.
mutate "X2 [txp-no-reader-bounded] a give-up returns 0" core/txpush.kr '        if moved != 0 { i = 0 } else { i = i + 1 }
    }
    return 1
}' '        if moved != 0 { i = 0 } else { i = i + 1 }
    }
    return 0
}'

# X3: an off-by-one bound makes one call too many.
mutate "X3 [txp-no-reader-bounded] the bound is <= instead of <" core/txpush.kr '    while i < max_calls {' '    while i <= max_calls {'

# X4: without the entry check an empty ring still costs a service call.
mutate "X4 [txp-empty-no-call] the empty check at entry removed" core/txpush.kr '    if call_ptr(count_fn) == 0 { return 0 }
    if blocked != 0 {' '    if blocked != 0 {'

# X5: a blocked push that drained the ring must clear the latch.
mutate "X5 [txp-blocked-resumed] a blocked push always returns 1" core/txpush.kr '        if call_ptr(count_fn) == 0 { return 0 }
        return 1
    }' '        return 1
    }'

# X6: the loop must stop the moment the ring reads empty.
mutate "X6 [txp-reader-drains] no early return when the ring empties mid-loop" core/txpush.kr '        uint64 moved = call_ptr(svc_fn)
        if call_ptr(count_fn) == 0 { return 0 }
' '        uint64 moved = call_ptr(svc_fn)
'

# Y1-Y5 and W1 prove the CONJUNCTS the rows fold together (review I1).
# Y1: an empty ring must clear a set latch (the row's namesake: latch==0).
mutate "Y1 [txp-empty-unlatches] the entry check returns the latch it was given" core/txpush.kr '    if call_ptr(count_fn) == 0 { return 0 }
    if blocked != 0 {' '    if call_ptr(count_fn) == 0 { return blocked }
    if blocked != 0 {'

# Y2: THE KEY ONE (Review Focus 1). A blocked push that drops the latch while the
# ring is still full makes every other service call pay a full give-up.
mutate "Y2 [txp-blocked-one-call,txp-blocked-partial] a blocked push with the ring still full drops the latch" core/txpush.kr '        if call_ptr(count_fn) == 0 { return 0 }
        return 1
    }' '        if call_ptr(count_fn) == 0 { return 0 }
        return 0
    }'

# Y3: the entry check reporting "blocked" for an empty ring.
mutate "Y3 [txp-empty-no-call,txp-empty-unlatches] an empty ring reports blocked" core/txpush.kr '    if call_ptr(count_fn) == 0 { return 0 }
    if blocked != 0 {' '    if call_ptr(count_fn) == 0 { return 1 }
    if blocked != 0 {'

# Y4: a latched push must make exactly ONE service call.
mutate "Y4 [txp-blocked-one-call,txp-blocked-resumed,txp-blocked-partial] the latched branch calls the mover twice" core/txpush.kr '    if blocked != 0 {
        call_ptr(svc_fn)
' '    if blocked != 0 {
        call_ptr(svc_fn)
        call_ptr(svc_fn)
'

# Y5: the lower side of the bound (X3 covers only the upper side).
mutate "Y5 [txp-no-reader-bounded] the loop starts at 1, one call short" core/txpush.kr '    uint64 i = 0' '    uint64 i = 1'

# W1: a fake-side mutant proving the ring-depth conjunct is live.
mutate "W1 [txp-blocked-partial] the fake moves 511 bytes a packet, so the depth after one packet is 989" tests/fixtures/a64_obs_witness.kr '        uint64 n = 512' '        uint64 n = 511'

echo "=== tx_push_run mutants: the push's own latch, its give-ups, the delivery reset (Task 4 fix round 1) ==="

# T1 (I2): a latched push that stays latched is the same give-up, not a new one.
mutate "T1 [txr-latched-stays-uncounted] every latched give-up counted" core/txpush.kr '    if r != 0 { if was == 0 { store64(st + 8, load64(st + 8) + 1) } }' '    if r != 0 { store64(st + 8, load64(st + 8) + 1) }'
# T2: the once-per-run flush must ignore the latch it is handed.
mutate "T2 [txr-full-counts-while-latched,txr-full-flush-healthy-host] the full flag ignored" core/txpush.kr '    if full == 0 { was = load64(st) }' '    was = load64(st)'
# T3: a give-up is counted at all.
mutate "T3 [txr-restart-stays-latched,txr-full-counts-while-latched] no give-up count" core/txpush.kr '    if r != 0 { if was == 0 { store64(st + 8, load64(st + 8) + 1) } }' '    // MUTANT: no count'
# T4: the latch is kept between pushes.
mutate "T4 [txr-latched-next-push-one-call,txr-flood-bounded] the latch not stored" core/txpush.kr '    store64(st, r)
    return r' '    return r'
# T5 (M5): a delivered packet restarts the budget; without it a healthy host
# with a full ring reads as a give-up.
mutate "T5 [txr-full-flush-healthy-host] no delivery reset" core/txpush.kr '        if moved != 0 { i = 0 } else { i = i + 1 }' '        i = i + 1'
# T6 (C1 half 1): counting the ring alone. The restart re-arms the last bytes,
# the ring reads empty, and the give-up reports "not blocked".
# Since 76b2e73 a restart re-offers the same packet, so the ring no longer reads
# empty after one and the three rows this was first named on no longer see it;
# txr-inflight-only-is-pending is the case it guards (nothing queued, one in flight).
mutate "T6 [txr-inflight-only-is-pending] the push counts the ring, not what is pending" tests/fixtures/a64_obs_witness.kr 'fn rs_pending() -> uint64 { return rs_ring + rs_busy }' 'fn rs_pending() -> uint64 { return rs_ring }'
# T7 (C1 half 2): a latch someone else clears between pushes (the drain's
# quarter-full rule) makes every printing service pay the full bound.
mutate "T7 [txr-flood-bounded] the latch cleared between pushes, as a shared latch was" tests/fixtures/a64_obs_witness.kr '        rs_push(0)
        k = k + 1' '        store64(TXST, 0)
        rs_push(0)
        k = k + 1'

echo "=== proglive mutants (core/proglive.kr) ==="

# L1: a line is due AT the period, not after it.
mutate "L1 [live-due-at-period] >= becomes >" core/proglive.kr '        if now >= load64(st + 8) {' '        if now > load64(st + 8) {'

# L2: without advancing next_due every later step is due again.
mutate "L2 [live-not-twice] next_due is not advanced" core/proglive.kr '            store64(st + 8, now + period)
            return 1' '            return 1'

# L3: advancing from the old deadline would burst after a long masked span.
mutate "L3 [live-next-from-now] next_due = next_due + period" core/proglive.kr '            store64(st + 8, now + period)
            return 1' '            store64(st + 8, load64(st + 8) + period)
            return 1'

# L4: a service-count change must restart the "last svc" age.
mutate "L4 [live-svc-change-resets-since] no last_svc_at update on a change" core/proglive.kr '        store64(st + 24, now)
    }
    uint64 period' '    }
    uint64 period'

# L5: an unchanged count must NOT restart it.
mutate "L5 [live-svc-same-keeps-since] last_svc_at updated on every step" core/proglive.kr '    if svcs != load64(st + 16) {' '    store64(st + 24, now)
    if svcs != load64(st + 16) {'

# L6: period 0 is the disarm.
mutate "L6 [live-period-zero-off] the period-0 guard removed" core/proglive.kr '    if period != 0 {
        if now' '    if 1 != 0 {
        if now'

# L7: tenths are (ms / 100) % 10.
mutate "L7 [live-fmt-tenths] tenths from /10" core/proglive.kr '(since_ms / 100) % 10' '(since_ms / 10) % 10'

# L8: MiB is bytes >> 20.
mutate "L8 [live-fmt-exact] MiB from >> 10" core/proglive.kr 'arena_bytes >> 20' 'arena_bytes >> 10'

# L9: the program name is part of the line.
mutate "L9 [live-fmt-exact] the name omitted" core/proglive.kr '    cstr_append(buf, name, lim)' '    // MUTANT: no name'

# L10: the cap bounds the whole line; a wider limit overruns the window.
mutate "L10 [live-fmt-cap] the cap guard widened" core/proglive.kr '    uint64 lim = cap' '    uint64 lim = cap + 100'

# L11: the first line is due one period after the arm, not at once.
mutate "L11 [live-not-due-before] live_begin sets next_due = now" core/proglive.kr '    store64(st + 8, now + period)
    store64(st + 16, 0)' '    store64(st + 8, now)
    store64(st + 16, 0)'

# L12: a truncated line must keep its text, not come out empty.
mutate "L12 [live-fmt-cap] a truncating cap yields an empty line" core/proglive.kr '    uint64 lim = cap
    store8(buf, 0)' '    uint64 lim = cap
    store8(buf, 0)
    if cap < 128 { return 0 }'

# L13: cap 0 must write nothing.
mutate "L13 [live-fmt-cap] the cap-0 guard removed" core/proglive.kr '    if cap == 0 { return 0 }
    uint64 lim = cap' '    uint64 lim = cap'

# L14: elapsed must survive past 32 bits (Review Focus 5).
mutate "L14 [live-fmt-large] elapsed truncated to 32 bits" core/proglive.kr 'elapsed_ms / 1000' '(elapsed_ms & 4294967295) / 1000'

echo "=== arxsvc hook mutants (core/arxsvc.kr, arch/arm64/a64_svc.kr; Task 3) ==="

# EVERY ANCHOR BELOW HAS AN EXPLICIT REPLACEMENT. mutate() used to read an empty
# '' as unset and substitute "    // MUTANT" with no newline, commenting out the
# line after the anchor too. A3, A5-A8 and A12 were written that way first and
# three came back INVALID or WRONG ROW; L9 had the same defect and still died,
# having also lost the "] " after the name. mutate() now honours '' as a
# deletion, and the explicit forms stay.
# A1: every service entered is counted, here and on another core.
mutate "A1 [live-service-calls-are-counted-exactly,live-a-remote-program-s-service-calls-are-counted] no prog_svcs increment" core/arxsvc.kr '    prog_svcs = prog_svcs + 1
    svc_in_service = svc_in_service + 1' '    svc_in_service = svc_in_service + 1'

# A2: the count is per launch; a spinner after a looper must read 0.
mutate "A2 [live-the-count-restarts-at-each-launch,live-a-spinner-makes-no-service-calls] no reset in svc_save_ksp" core/arxsvc.kr '    prog_deadline = 0
    prog_svcs = 0
    return arg' '    prog_deadline = 0
    return arg'

# A3: the flush runs at the end of every service that returns (D1).
mutate "A3 [flush-once-per-returned-service] the flush call deleted" core/arxsvc.kr '    if svc_flush_fn != 0 { if prog_remote == 0 { call_ptr(svc_flush_fn) } }' '    // MUTANT: no flush'

# A4: never on the program's core during a remote run (D1).
mutate "A4 [flush-never-on-the-program-s-core] the flush not gated on prog_remote" core/arxsvc.kr 'if prog_remote == 0 { call_ptr(svc_flush_fn) }' 'call_ptr(svc_flush_fn)'

# A5: the liveness hook is called from the tick at all.
mutate "A5 [live-the-hook-runs-while-a-program-spins] the liveness call deleted" core/arxsvc.kr '    call_ptr(prog_live_fn, now)' '    // MUTANT: no liveness call'

# A6: the eligibility gate is what keeps the hook off kernel code.
mutate "A6 [live-never-with-no-program-loaded,live-it-runs-only-over-el0-code] the eligibility check deleted" core/arxsvc.kr '    if prog_live_eligible(svc_kernel_rsp, svc_in_service, prog_remote, v) == 0 { return }' '    // MUTANT: no eligibility check'

# A7, A8, A11, A12: each conjunct of prog_live_eligible, one at a time.
mutate "A7 [live-selftest] eligible ignores in_svc" core/arxsvc.kr '    if in_svc != 0 { return 0 }    // inside a service: never over kernel work' '    // MUTANT: in_svc ignored'
mutate "A8 [live-selftest] eligible ignores the verdict" core/arxsvc.kr '    if verdict == 1 { return 0 }   // the kill path: the program is going away' '    // MUTANT: verdict ignored'
mutate "A11 [live-selftest] eligible ignores remote" core/arxsvc.kr '    if remote != 0 { return 0 }    // on another core' '    // on another core'
mutate "A12 [live-selftest,live-never-with-no-program-loaded] eligible ignores ksp" core/arxsvc.kr '    if ksp == 0 { return 0 }       // no program is loaded at all' '    // MUTANT: ksp ignored'

# A9: the hook called ahead of the prog_remote early return. The eligibility
# check also refuses remote (A11), so this mutant bypasses both guards: it is
# what proves the remote row can see a hook call from the boot core's tick.
mutate "A9 [live-the-hook-never-runs-for-a-program-on-another-core] the hook called ahead of the prog_remote early return" core/arxsvc.kr '    if prog_remote != 0 { return 0 }
    uint64 v = prog_kill_verdict(' '    if prog_remote != 0 {
        if prog_live_fn != 0 { call_ptr(prog_live_fn, now) }
        return 0
    }
    uint64 v = prog_kill_verdict('

# A10: D2 premise 2. A service that unmasks IRQs must turn the DAIF row red.
mutate "A10 [flush-services-run-with-irqs-masked] msr daifclr at the top of the dispatch body" arch/arm64/a64_svc.kr 'fn a64_svc_dispatch_body(uint64 nr, uint64 a1, uint64 a2, uint64 a3) -> uint64 {
' 'fn a64_svc_dispatch_body(uint64 nr, uint64 a1, uint64 a2, uint64 a3) -> uint64 {
    asm { "msr daifclr, #2" }
'

# A13, A14 (review M1): the spinner row counts EXACTLY the budget, so each call
# site of the hook, and its absence from the kill path, is proven.
mutate "A13 [live-the-hook-runs-while-a-program-spins] no hook on the arming tick" core/arxsvc.kr '        prog_deadline = now + prog_tick_budget
        prog_live_tick(now, v)' '        prog_deadline = now + prog_tick_budget'
mutate "A14 [live-the-hook-runs-while-a-program-spins] the hook also runs on the kill path" core/arxsvc.kr '    // The kill path never calls the liveness hook.' '    if prog_live_fn != 0 { call_ptr(prog_live_fn, now) }'

# A15 (review M2): the flush runs before the in-service count drops (D1).
mutate "A15 [flush-it-runs-inside-the-service] the flush and the decrement swapped" core/arxsvc.kr '    if svc_flush_fn != 0 { if prog_remote == 0 { call_ptr(svc_flush_fn) } }
    if svc_in_service != 0 { svc_in_service = svc_in_service - 1 }' '    if svc_in_service != 0 { svc_in_service = svc_in_service - 1 }
    if svc_flush_fn != 0 { if prog_remote == 0 { call_ptr(svc_flush_fn) } }'

echo "=== begonia F1 wiring mutants (boards/begonia/begonia.kr; Task 4) ==="

# B1: without the registration svc_service_leave never pushes at all (D1).
mutate "B1 [w1] the svc_flush_set registration deleted" boards/begonia/begonia.kr '    svc_flush_set(fn_addr("beg_svc_flush"))
' ''

# B2: the old call was a three-quarters-full throttle, not a flush.
mutate "B2 [w2] beg_launch goes back to beg_tx_drain() after running..." boards/begonia/begonia.kr '    beg_sh_line("running...")
    // R-M3: the flush below can take a second or two against a slow host; it
    // starts with the whole watchdog window, not what staging left of it.
    begonia_wdt_pet()
    beg_tx_flush_all()' '    beg_sh_line("running...")
    beg_tx_drain()'

# B3: a flush after the local launch comes after the run, not before it. A MOVE,
# so two edits: the span between the two places holds an apostrophe and cannot be
# one single-quoted anchor (the two-edit form; check_mutants.py reads both).
mutate "B3 [w2] the flush moved after arx_run_payload" boards/begonia/begonia.kr '    beg_sh_line("running...")
    // R-M3: the flush below can take a second or two against a slow host; it
    // starts with the whole watchdog window, not what staging left of it.
    begonia_wdt_pet()
    beg_tx_flush_all()' '    beg_sh_line("running...")' \
    '    uint64 rc = arx_run_payload(entry, svc_table_ptr())
' '    uint64 rc = arx_run_payload(entry, svc_table_ptr())
    beg_tx_flush_all()
'

# B4: with DTR clear nobody reads; a push must cost nothing.
mutate "B4 [w3] the usb_cdc_attached guard removed from beg_tx_push" boards/begonia/begonia.kr 'fn beg_tx_push() {
    if usb_cdc_attached() == 0 { return }' 'fn beg_tx_push() {'

# B5: the "on core" line must be flushed before the program is posted.
mutate "B5 [w4] beg_run_remote goes back to beg_tx_drain() after on core" boards/begonia/begonia.kr '    beg_sh_hex("  on core", slot * 256)
    begonia_wdt_pet()      // R-M3: the flush starts with the whole window
    beg_tx_flush_all()' '    beg_sh_hex("  on core", slot * 256)
    beg_tx_drain()'

# THE CONJUNCTS. B1-B5 are the plan's; each of W1-W4 also folds in a second
# condition that those five never isolate, so each gets a mutant of its own
# (the Task 1 Y-mutant rule: a conjunct no mutant reaches is an assertion
# nobody has seen fail).
# B1b: a commented-out registration must not read as one (W1's stripped half).
mutate "B1b [w1] the registration commented out" boards/begonia/begonia.kr '    svc_flush_set(fn_addr("beg_svc_flush"))
' '    // svc_flush_set(fn_addr("beg_svc_flush"))
'
# B2b: the old throttle back BESIDE the flush (W2's no-beg_tx_drain half).
mutate "B2b [w2] beg_tx_drain() back beside the flush in beg_launch" boards/begonia/begonia.kr '    beg_sh_line("running...")
    // R-M3: the flush below can take a second or two against a slow host; it
    // starts with the whole watchdog window, not what staging left of it.
    begonia_wdt_pet()
    beg_tx_flush_all()' '    beg_sh_line("running...")
    // R-M3: the flush below can take a second or two against a slow host; it
    // starts with the whole watchdog window, not what staging left of it.
    begonia_wdt_pet()
    beg_tx_flush_all()
    beg_tx_drain()'
# B3b: a flush ahead of `running...` leaves that line in the ring (W2's "after").
mutate "B3b [w2] the flush moved ahead of running..." boards/begonia/begonia.kr '    beg_sh_line("running...")
    // R-M3: the flush below can take a second or two against a slow host; it
    // starts with the whole watchdog window, not what staging left of it.
    begonia_wdt_pet()
    beg_tx_flush_all()' '    beg_tx_flush_all()
    beg_sh_line("running...")'
# B4b: W3 reads BOTH bodies; B4 reaches only beg_tx_push.
mutate "B4b [w3] the usb_cdc_attached guard removed from beg_tx_flush_all" boards/begonia/begonia.kr 'fn beg_tx_flush_all() {
    if usb_cdc_attached() == 0 { return }' 'fn beg_tx_flush_all() {'
# B5b: the old throttle back beside the remote flush (W4's no-beg_tx_drain half).
mutate "B5b [w4] beg_tx_drain() back beside the flush in beg_run_remote" boards/begonia/begonia.kr '    beg_sh_hex("  on core", slot * 256)
    begonia_wdt_pet()      // R-M3: the flush starts with the whole window
    beg_tx_flush_all()' '    beg_sh_hex("  on core", slot * 256)
    begonia_wdt_pet()      // R-M3: the flush starts with the whole window
    beg_tx_flush_all()
    beg_tx_drain()'

echo "=== begonia F1 fix round 1 wiring mutants (review C1, I1, I2, I4, M1, M2) ==="

# M1: an inverted guard pushes only when nobody is listening.
mutate "B4c [w3] the DTR guard inverted in beg_tx_push" boards/begonia/begonia.kr 'fn beg_tx_push() {
    if usb_cdc_attached() == 0 { return }' 'fn beg_tx_push() {
    if usb_cdc_attached() != 0 { return }'
# M2: a flush ahead of the on-core line leaves that line in the ring.
mutate "B5c [w4] the remote flush moved ahead of the on core line" boards/begonia/begonia.kr '    beg_sh_hex("  on core", slot * 256)
    begonia_wdt_pet()      // R-M3: the flush starts with the whole window
    beg_tx_flush_all()' '    beg_tx_flush_all()
    beg_sh_hex("  on core", slot * 256)'
# I1, W19: the hook chain.
mutate "B20 [w19] beg_svc_flush no longer pushes" boards/begonia/begonia.kr 'fn beg_svc_flush() -> uint64 {
    beg_tx_push()
' 'fn beg_svc_flush() -> uint64 {
'
mutate "B21 [w19] beg_tx_svc no longer calls mtu3" boards/begonia/begonia.kr '    uint64 before = mtu3_d_txpkts_v()
    mtu3_bulk_service()
' '    uint64 before = mtu3_d_txpkts_v()
'
mutate "B21b [w19] beg_tx_svc never reports a delivery" boards/begonia/begonia.kr '    if mtu3_d_txpkts_v() != before { return 1 }' '    if mtu3_d_txpkts_v() != before { return 0 }'
# C1 half 1: counting the ring alone.
mutate "B22 [w20] beg_tx_push counts the ring, not what is pending" boards/begonia/begonia.kr 'fn_addr("beg_tx_pending"), fn_addr("beg_tx_svc"), BEG_TX_PUSH_CALLS, 0)' 'fn_addr("usb_cdc_tx_count"), fn_addr("beg_tx_svc"), BEG_TX_PUSH_CALLS, 0)'
mutate "B26 [w20] beg_tx_pending drops the in-flight packet" boards/begonia/begonia.kr '    return usb_cdc_tx_count() + mtu3_d_txbusy_v()' '    return usb_cdc_tx_count()'
# C1 half 2: the drain touching the push's latch.
mutate "B23 [w20] the drain clears the push's latch" boards/begonia/begonia.kr '        beg_tx_blocked = 0
    }
    if usb_cdc_tx_count() < (cap * 3) / 4 { return }' '        beg_tx_blocked = 0
        store64(BEG_PUSH_ST, 0)
    }
    if usb_cdc_tx_count() < (cap * 3) / 4 { return }'
# The latch argument: the push honours it, the flush ignores it.
mutate "B24 [w20] beg_tx_push ignores its latch (full = 1)" boards/begonia/begonia.kr 'fn_addr("beg_tx_svc"), BEG_TX_PUSH_CALLS, 0)' 'fn_addr("beg_tx_svc"), BEG_TX_PUSH_CALLS, 1)'
mutate "B25 [w20] beg_tx_flush_all honours the latch (full = 0)" boards/begonia/begonia.kr 'BEG_TX_PUSH_CALLS, 1)' 'BEG_TX_PUSH_CALLS, 0)'
# I2: STOP 5 reads one figure for both give-up counts.
mutate "B26b [w20] tx drains abandoned omits the push's give-ups" boards/begonia/begonia.kr 'return beg_tx_gaveup + tx_push_gaveups(BEG_PUSH_ST) }' 'return beg_tx_gaveup }'
# I4, W21: the bound and mtu3's restart threshold move together.
mutate "B27 [w21] BEG_TX_PUSH_CALLS changed" boards/begonia/begonia.kr 'static uint64 BEG_TX_PUSH_CALLS = 200000' 'static uint64 BEG_TX_PUSH_CALLS = 400000'
mutate "B28 [w21] MTU3_TXSTUCK_KICK changed" boards/begonia/mtu3.kr 'static uint64 MTU3_TXSTUCK_KICK = 50000' 'static uint64 MTU3_TXSTUCK_KICK = 60000'
mutate "B28b [w21] the drain's spin bound changed" boards/begonia/begonia.kr '        if usb_cdc_tx_count() <= low { ok = 1  spins = 200000 }' '        if usb_cdc_tx_count() <= low { ok = 1  spins = 400000 }'

echo "=== begonia F1 fix round 2 wiring mutants (re-review R-I1, R-M3) ==="

# R-I1: a mover that reports a delivery when there was none resets the budget
# on every stuck call, and C1 is back.
mutate "B21c [w19] beg_tx_svc reports a delivery when txpkts did NOT move" boards/begonia/begonia.kr '    if mtu3_d_txpkts_v() != before { return 1 }' '    if mtu3_d_txpkts_v() == before { return 1 }'
mutate "B21d [w19] beg_tx_svc always reports a delivery" boards/begonia/begonia.kr '    if mtu3_d_txpkts_v() != before { return 1 }
    return 0' '    if mtu3_d_txpkts_v() != before { return 1 }
    return 1'
# R-M3: the pet before each pre-launch flush.
mutate "B29 [w22] no pet before the flush in beg_launch" boards/begonia/begonia.kr '    begonia_wdt_pet()
    beg_tx_flush_all()' '    beg_tx_flush_all()'
mutate "B29b [w22] no pet before the flush in beg_run_remote" boards/begonia/begonia.kr '    begonia_wdt_pet()      // R-M3: the flush starts with the whole window
    beg_tx_flush_all()' '    beg_tx_flush_all()'

echo "=== begonia F2 wiring mutants (boards/begonia/begonia.kr, mtu3.kr; Task 5) ==="

# B6: without the registration prog_tick never prints (D2).
mutate "B6 [w5] the prog_live_set registration deleted" boards/begonia/begonia.kr '    prog_live_set(fn_addr("beg_run_live"))
' ''
# B6b: the disarm before the registration (D2 item 5).
mutate "B6b [w5] no disarm before the registration" boards/begonia/begonia.kr '    beg_run_disarm()
    prog_live_set(fn_addr("beg_run_live"))' '    prog_live_set(fn_addr("beg_run_live"))'
# B6c: a commented-out registration must not read as one (W5's stripped half).
mutate "B6c [w5] the registration commented out" boards/begonia/begonia.kr '    prog_live_set(fn_addr("beg_run_live"))
' '    // prog_live_set(fn_addr("beg_run_live"))
'
# B7: the local launch must arm the clock.
mutate "B7 [w6] no arm before arx_run_payload" boards/begonia/begonia.kr '    beg_run_arm(name)
    uint64 t0 = a64_cntvct()' '    uint64 t0 = a64_cntvct()'
# B7b: the remote launch must arm it too.
mutate "B7b [w6] no arm before beg_run_remote" boards/begonia/begonia.kr '        beg_run_arm(name)
        uint64 rt0 = a64_cntvct()' '        uint64 rt0 = a64_cntvct()'
# B7c: an arm ahead of the rslot refusal leaves a clock running for a launch
# that never happened (a move, so two edits).
mutate "B7c [w6] the remote arm moved ahead of the rslot refusal" boards/begonia/begonia.kr '        beg_run_arm(name)
        uint64 rt0 = a64_cntvct()' '        uint64 rt0 = a64_cntvct()' \
    '        uint64 rslot = beg_core_up(beg_run_mpidr)
' '        uint64 rslot = beg_core_up(beg_run_mpidr)
        beg_run_arm(name)
'
# B8: a remote run gets its lines from the boot core's loop or not at all.
mutate "B8 [w7] beg_run_live(0) deleted from the remote loop" boards/begonia/begonia.kr '            beg_run_live(0)
' ''
# B8b: after the loop it would print once, at the end, not while it runs.
mutate "B8b [w7] beg_run_live(0) moved after the remote loop" boards/begonia/begonia.kr '            beg_run_live(0)
' '' \
    '    a64_smp_prog_end()
    if a64_smp_fault_vector(slot) != 0 {' '    a64_smp_prog_end()
    beg_run_live(0)
    if a64_smp_fault_vector(slot) != 0 {'
# B9: the fresh-line check (Review Focus 2; the behaviour is USER STOP 4's).
mutate "B9 [w8] the column check deleted" boards/begonia/begonia.kr '    if beg_sh_col[beg_sh_cur] != 0 { beg_sh_nl() }
    beg_usb_str(BEG_LIVE_BUF)' '    beg_usb_str(BEG_LIVE_BUF)'
# B10: a heap walk in the timer interrupt.
mutate "B10 [w9] beg_run_live reads arena_in_use() instead of arena_peak_bytes()" boards/begonia/begonia.kr 'svcs, since_ms, arena_peak_bytes())' 'svcs, since_ms, arena_in_use())'
# B10b: W9's presence half -- the line must be pushed, by the strict push.
mutate "B10b [w9] beg_live_push() deleted from beg_run_live" boards/begonia/begonia.kr '    beg_sh_nl()
    beg_live_push()
    return 1' '    beg_sh_nl()
    return 1'
# B10c: THE CARRY-FORWARD (Task 4 re-review 1). The delivery-reset push from
# the interrupt could hold the handler for seconds.
mutate "B10c [w9] the delivery-reset beg_tx_push() called from the interrupt" boards/begonia/begonia.kr '    beg_sh_nl()
    beg_live_push()
    return 1' '    beg_sh_nl()
    beg_live_push()
    beg_tx_push()
    return 1'
# B15: a disarm after the local launch.
mutate "B15 [w14] no disarm after arx_run_payload" boards/begonia/begonia.kr '    uint64 t1 = a64_cntvct()
    beg_run_disarm()
' '    uint64 t1 = a64_cntvct()
'
# B15b: and after the remote one.
mutate "B15b [w14] no disarm after beg_run_remote" boards/begonia/begonia.kr '        uint64 rt1 = a64_cntvct()
        beg_run_disarm()
' '        uint64 rt1 = a64_cntvct()
'
# B16: D2 premise 2 -- a second unmask, on the service path.
mutate "B16 [w15] a second a64_irq_unmask() in beg_tx_push" boards/begonia/begonia.kr 'fn beg_tx_push() {
    if usb_cdc_attached() == 0 { return }
' 'fn beg_tx_push() {
    if usb_cdc_attached() == 0 { return }
    a64_irq_unmask()
'
# B16b: W15's other half -- a raw daifclr outside a64_gic.kr.
mutate "B16b [w15] a daifclr in mtu3.kr" boards/begonia/mtu3.kr 'static uint64 MTU3_TXSTUCK_KICK = 50000
' 'static uint64 MTU3_TXSTUCK_KICK = 50000
fn mtu3_mutant_unmask() { asm { "msr daifclr, #2" } }
'
# B19 (Task 3 review M3): a ring-0 launcher in the board.
mutate "B19 [w18] a svc_run_program( call in begonia.kr" boards/begonia/begonia.kr '// Error code 260. See docs/ERRORS.md.
' 'fn beg_mutant_ring0(uint64 e) -> uint64 { return svc_run_program(e, 0) }
// Error code 260. See docs/ERRORS.md.
'
mutate "B19b [w18] a svc_trampoline( call in begonia.kr" boards/begonia/begonia.kr '// Error code 260. See docs/ERRORS.md.
' 'fn beg_mutant_ring0(uint64 e) -> uint64 { return svc_trampoline(e, 0, 0, 0) }
// Error code 260. See docs/ERRORS.md.
'
# The three Task 4 rows widened to the interrupt-side push.
mutate "B4d [w3] the usb_cdc_attached guard removed from beg_live_push" boards/begonia/begonia.kr 'fn beg_live_push() {
    if usb_cdc_attached() == 0 { return }' 'fn beg_live_push() {'
mutate "B21e [w19] beg_live_svc reports a delivery, so the interrupt push gets the delivery reset" boards/begonia/begonia.kr '    mtu3_bulk_service()
    return 0
}
fn beg_live_push() {' '    mtu3_bulk_service()
    return 1
}
fn beg_live_push() {'
mutate "B22b [w20] beg_live_push moves with the delivery-reset beg_tx_svc" boards/begonia/begonia.kr 'fn_addr("beg_live_svc"), BEG_TX_PUSH_CALLS, 0)' 'fn_addr("beg_tx_svc"), BEG_TX_PUSH_CALLS, 0)'

echo "=== begonia F2 fix round 1 mutants (Task 5 review I1, M1) ==="

# I1: five changes the ban lists could not see; the exact bodies must.
mutate "B30 [w9] the not-due return removed, a line on every tick" boards/begonia/begonia.kr '    if live_step(BEG_LIVE_ST, cv, svcs) == 0 { return 0 }' '    live_step(BEG_LIVE_ST, cv, svcs)'
mutate "B31 [w6] the period is 10 counter ticks, not 10 s" boards/begonia/begonia.kr 'live_begin(BEG_LIVE_ST, beg_run_t0, BEG_LIVE_PERIOD_S * beg_hz)' 'live_begin(BEG_LIVE_ST, beg_run_t0, BEG_LIVE_PERIOD_S)'
mutate "B32 [w14] a disarm that leaves period 1" boards/begonia/begonia.kr '    live_begin(BEG_LIVE_ST, 0, 0)' '    live_begin(BEG_LIVE_ST, 0, 1)'
mutate "B33 [w9] arena_largest_free() (a coalescing heap walk) from the interrupt" boards/begonia/begonia.kr 'svcs, since_ms, arena_peak_bytes())' 'svcs, since_ms, arena_largest_free())'
mutate "B34 [w9] mtu3_pump(1) (EP0 service) from the interrupt" boards/begonia/begonia.kr '    beg_sh_nl()
    beg_live_push()
    return 1' '    beg_sh_nl()
    mtu3_pump(1)
    beg_live_push()
    return 1'
# M1: one f64 add in a kernel function (an unused helper is dropped by krc, so
# it goes into a reachable one).
mutate "B35 [fp] an f64 add in beg_run_report" boards/begonia/begonia.kr '    beg_sh_dec("arena peak", arena_peak_bytes())
' '    f64 pk = int_to_f64(arena_peak_bytes())
    beg_sh_dec("arena peak", f64_to_int(pk + pk))
'

echo "=== handset fixture mutants (Task 6) ==="
# O1: a deliberate syntax break (an unclosed fn body) must turn the compile row red.
mutate "O1 [obs-compile] a syntax break in progs/obs.kr" progs/obs.kr 'fn say_done() { say("obs: done\n") }' 'fn say_done() { say("obs: done\n")'
# O2-O8 (review I2): one mutant per row of tests/arm64_obsprog.kr, each of which
# breaks exactly the property the row names.
# O2: a clock read inside quiet's burn is a service call, and STOP 4 step 3 reads "equal svcs".
mutate "O2 [obs-quiet-silent-burn] a time_ns() inside quiet's burn" progs/obs.kr '    while left > 0 {
        burn_chunk()
        left = left - 1
    }
    say_done()' '    while left > 0 {
        burn_chunk()
        time_ns()
        left = left - 1
    }
    say_done()'
# O3: a pad one byte short leaves a NUL in the line.
mutate "O3 [obs-flood-64] flood pads 62 bytes, not 63" progs/obs.kr '        while j < 63 { store8(LINE + j, 120)  j = j + 1 }' '        while j < 62 { store8(LINE + j, 120)  j = j + 1 }'
# O4: partial closing its own line is the property STOP 4 step 5 needs absent.
mutate "O4 [obs-partial-open] partial prints a newline after its prefix" progs/obs.kr '    say("obs: partial ")                // NO newline, on purpose' '    say("obs: partial \n")'
# O5: service calls after the start line make `last svc` fresh, so the kill is not the F2
# case. A call on EVERY chunk would also reset the overrun deadline forever (no kill, no
# output), so it is 100 calls and then the silent spin: they land well after the fifth
# tick, and the run still ends 0.5 s after the last one.
mutate "O5 [obs-spin-killed] spin makes 100 time_ns() calls before its silent loop" progs/obs.kr '    loop { burn_chunk() }' '    uint64 n = 0
    while n < 100 { burn_chunk()  time_ns()  n = n + 1 }
    loop { burn_chunk() }'
# O6: an unknown word that does not print usage.
mutate "O6 [obs-usage] the final fall-through returns 0, not usage()" progs/obs.kr '        mode_flood(k)
        return 0
    }
    return usage()' '        mode_flood(k)
        return 0
    }
    return 0'
# O7: one second short, one line short.
mutate "O7 [obs-tick-lines] tick stops one line early" progs/obs.kr '    while k <= secs {' '    while k < secs {'
# O8: a tick that burns 64 chunks between clock reads is a service-quiet program.
mutate "O8 [obs-tick-svcs] tick polls the clock once per 64 chunks" progs/obs.kr '        while time_ns() - t0 < k * 1000000000 { burn_chunk() }' '        while time_ns() - t0 < k * 1000000000 {
            uint64 q = 0
            while q < 64 { burn_chunk()  q = q + 1 }
        }'

echo "=== kimg mutants (boards/begonia/kimg.kr) ==="
# K1: an image exactly as long as it declares is whole (Review Focus 4).
mutate "K1 [kimg-equal-ok] len <= isz refuses an exact-length image" boards/begonia/kimg.kr '    if len < isz { return 484 }' '    if len <= isz { return 484 }'
# K2: a header that declares nothing cannot be checked.
mutate "K2 [kimg-zero-refused] the zero check removed" boards/begonia/kimg.kr '    if isz == 0 { return 485 }
' ''
# K3: the size lives at offset 16, not 8.
mutate "K3 [kimg-offset-16] the header read at src + 8" boards/begonia/kimg.kr '    return load64(src + 16)' '    return load64(src + 8)'
# K4: a buffer shorter than the header must not be read as one. The row uses len 63, one byte
# short of the 64-byte header, so a weakened guard (len < 63 or lower) fails it too; K9 pins the
# other side (len 64 is a whole header).
mutate "K4 [kimg-header-cut] the len < 64 guard removed" boards/begonia/kimg.kr '    if len < 64 { return 484 }
' ''
# K5: longer than declared is allowed; the comparison must not be reversed.
mutate "K5 [kimg-longer-ok] the comparison reversed" boards/begonia/kimg.kr '    if len < isz { return 484 }' '    if len > isz { return 484 }'
# K6: 485 has its own words.
mutate "K6 [kimg-text-485] the refusal text is always the 484 string" boards/begonia/kimg.kr '    if kc == 485 { return "the image header declares no image_size" }
' ''
# K7: the 484 words are pinned, not just the 485 ones.
# The anchor stops before the apostrophe: check_mutants.py reads only single-quoted
# anchors in the target form, and a '"'"' splice made the whole invocation unparseable.
mutate "K7 [kimg-text-484] the 484 refusal text altered" boards/begonia/kimg.kr '    return "the image is shorter than its header' '    return "the image is short and its header'
# K8: the length comparison itself; without it a short image passes.
mutate "K8 [kimg-short-refused] the len < isz line deleted" boards/begonia/kimg.kr '    if len < isz { return 484 }
' ''
# K9: a complete 64-byte header is a header (the boundary of K4's guard).
mutate "K9 [kimg-header-whole-ok] the header guard is len <= 64" boards/begonia/kimg.kr '    if len < 64 { return 484 }' '    if len <= 64 { return 484 }'

echo "=== image_size wiring mutants (boards/begonia/begonia.kr, fallback.kr; Task 8) ==="
# Per site: <id> deletes it (the plan's mutant), <id>b alters it where it stands (the
# exact-site clause), <id>c moves it past the statement it must precede (the placement
# clause, a two-edit move). B36 is the shared refusal helper (W23).
mutate "B11 [w10] the check in beg_kexec deleted" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kexec: ", src, len, JR_WARN, "kexec", "")
        return
    }
' ''
mutate "B11b [w10] beg_kexec: the refusal falls through (its return deleted)" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kexec: ", src, len, JR_WARN, "kexec", "")
        return
    }
' '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kexec: ", src, len, JR_WARN, "kexec", "")
    }
'
mutate "B11c [w10] beg_kexec: the check moved past the dry run (after if go == 0)" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kexec: ", src, len, JR_WARN, "kexec", "")
        return
    }
' '' '    if unstaged == 0 {
        if beg_stl_valid == 0 {
' '    if unstaged == 0 {
        if beg_stl_valid == 0 {
    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kexec: ", src, len, JR_WARN, "kexec", "")
        return
    }
'
mutate "B12 [w11] the check in kstage_load deleted" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, off)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "")
        beg_sh_line("  NOT offering it to kexec.")
        return
    }
' ''
mutate "B12b [w11] kstage_load: the arguments swapped" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, off)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "")
        beg_sh_line("  NOT offering it to kexec.")
        return
    }
' '    uint64 kc = kimg_size_check(off, dst)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "")
        beg_sh_line("  NOT offering it to kexec.")
        return
    }
'
mutate "B12c [w11] kstage_load: the check moved past the vouch" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, off)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "")
        beg_sh_line("  NOT offering it to kexec.")
        return
    }
' '' '    beg_stl_valid = 1
    beg_stl_fnv = beg_fnv1a(dst, off)
' '    beg_stl_valid = 1
    beg_stl_fnv = beg_fnv1a(dst, off)
    uint64 kc = kimg_size_check(dst, off)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "")
        beg_sh_line("  NOT offering it to kexec.")
        return
    }
'
mutate "B13 [w12] the check in kstage_arm deleted" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "")
        beg_sh_line("NOT arming it.")
        return 0
    }
' ''
mutate "B13b [w12] kstage_arm: the refusal falls through (its return 0 deleted)" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "")
        beg_sh_line("NOT arming it.")
        return 0
    }
' '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "")
        beg_sh_line("NOT arming it.")
    }
'
mutate "B13c [w12] kstage_arm: the check moved past the vouch" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "")
        beg_sh_line("NOT arming it.")
        return 0
    }
' '' '    beg_stl_valid = 1
    beg_stl_fnv = fnv
    beg_stl_len = n
    u8[32] armrec
' '    beg_stl_valid = 1
    beg_stl_fnv = fnv
    beg_stl_len = n
    u8[32] armrec
    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "")
        beg_sh_line("NOT arming it.")
        return 0
    }
'
mutate "B14 [w13] the check in kstage_autoboot deleted" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "")
        kstage_back(ks_reuse)
        return
    }
' ''
mutate "B14b [w13] kstage_autoboot: the refusal leaves the volume as it is (kstage_back deleted)" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "")
        kstage_back(ks_reuse)
        return
    }
' '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "")
        return
    }
'
mutate "B14c [w13] kstage_autoboot: the check moved past the latch" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "")
        kstage_back(ks_reuse)
        return
    }
' '' '    rec_persist(kstage_jumper_at())
    kstage_latch_set()
' '    rec_persist(kstage_jumper_at())
    kstage_latch_set()
    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "")
        kstage_back(ks_reuse)
        return
    }
'
mutate "B17 [w16] the check in fb_try_good deleted" boards/begonia/fallback.kr '    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
' ''
mutate "B17b [w16] fb_try_good: the refusal journals a warning, not an error" boards/begonia/fallback.kr '    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
' '    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_WARN, "fallback", " -- staying in the flashed kernel")
        return
    }
'
mutate "B17c [w16] fb_try_good: the check moved past the latch" boards/begonia/fallback.kr '    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
' '' '    rec_persist(kstage_jumper_at())
    kstage_latch_set()
' '    rec_persist(kstage_jumper_at())
    kstage_latch_set()
    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
'
mutate "B18 [w17] the check in kstage_write deleted" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", src, len, JR_WARN, "kstage", "")
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        return 0
    }
' ''
mutate "B18b [w17] kstage_write: the refusal falls through to the volume (its return 0 deleted)" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", src, len, JR_WARN, "kstage", "")
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        return 0
    }
' '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", src, len, JR_WARN, "kstage", "")
        beg_sh_line("  NOT staged; staged.img is unchanged.")
    }
'
mutate "B18c [w17] kstage_write: the check moved past fs_unlink" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", src, len, JR_WARN, "kstage", "")
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        return 0
    }
' '' '    fs_unlink(FS_ROOT_INODE, kstage_name())
    uint64 ino = fs_create(FS_ROOT_INODE, kstage_name())
' '    fs_unlink(FS_ROOT_INODE, kstage_name())
    uint64 ino = fs_create(FS_ROOT_INODE, kstage_name())
    uint64 kc = kimg_size_check(src, len)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", src, len, JR_WARN, "kstage", "")
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        return 0
    }
'
# Task 8 review M-1: each d/e form lands BETWEEN the new mark and the old one
# (the publish or EL check, and the vouch or latch), so it proves the tightening.
mutate "B12d [w11] kstage_load: the check moved between the length publish and the vouch" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, off)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "")
        beg_sh_line("  NOT offering it to kexec.")
        return
    }
' '' '    store64(beg_upload_base(), off)
    fg_st[7] = off
' '    store64(beg_upload_base(), off)
    fg_st[7] = off
    uint64 kc = kimg_size_check(dst, off)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "")
        beg_sh_line("  NOT offering it to kexec.")
        return
    }
'
mutate "B13d [w12] kstage_arm: the check moved between the length publish and the vouch" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "")
        beg_sh_line("NOT arming it.")
        return 0
    }
' '' '    store64(beg_upload_base(), n)
    fg_st[7] = n
    uint64 fnv = beg_fnv1a(dst, n)
' '    store64(beg_upload_base(), n)
    fg_st[7] = n
    uint64 fnv = beg_fnv1a(dst, n)
    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "")
        beg_sh_line("NOT arming it.")
        return 0
    }
'
mutate "B14d [w13] kstage_autoboot: the check moved between the EL check and the length publish" boards/begonia/begonia.kr '    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "")
        kstage_back(ks_reuse)
        return
    }
' '' '        beg_sh_line("kstage: booted at EL2, where the trampoline cannot work -- left alone.")
        kstage_back(ks_reuse)
        return
    }
' '        beg_sh_line("kstage: booted at EL2, where the trampoline cannot work -- left alone.")
        kstage_back(ks_reuse)
        return
    }
    uint64 kc = kimg_size_check(dst, n)
    if kc != 0 {
        beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "")
        kstage_back(ks_reuse)
        return
    }
'
mutate "B17d [w16] fb_try_good: the check moved between the length publish and the vouch" boards/begonia/fallback.kr '    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
' '' '    store64(beg_upload_base(), n)
    fg_st[7] = n
' '    store64(beg_upload_base(), n)
    fg_st[7] = n
    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
'
mutate "B17e [w16] fb_try_good: the check moved after the vouch, before the latch (review probe P2)" boards/begonia/fallback.kr '    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
' '' '    beg_stl_len = n
' '    beg_stl_len = n
    uint64 kc = kimg_size_check(dst, fb_good_len_v())
    if kc != 0 {
        beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", " -- staying in the flashed kernel")
        return
    }
'
# Task 8 review M-2: kstage_write's own floor and magic test, ahead of the size check.
mutate "B18d [w17] kstage_write: the 4096-byte floor deleted" boards/begonia/begonia.kr '    if len < 4096 {
        ar_set_err(E_IMAGE_TINY)
        beg_sh_dec("kstage: implausibly small for a kernel, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_TINY, "refused: image under 4096 bytes")
        return 0
    }
' ''
mutate "B18e [w17] kstage_write: the magic test deleted" boards/begonia/begonia.kr '    if load32(src + 0x38) != 0x644d5241 {
        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_dec("kstage: NOT an arm64 kernel image, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_NOT_ARM64, "refused: bad image magic")
        return 0
    }
' ''
mutate "B18f [w17] kstage_write: the magic read before the length floor" boards/begonia/begonia.kr '    if len < 4096 {
        ar_set_err(E_IMAGE_TINY)
        beg_sh_dec("kstage: implausibly small for a kernel, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_TINY, "refused: image under 4096 bytes")
        return 0
    }
    if load32(src + 0x38) != 0x644d5241 {
        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_dec("kstage: NOT an arm64 kernel image, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_NOT_ARM64, "refused: bad image magic")
        return 0
    }
' '    if load32(src + 0x38) != 0x644d5241 {
        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_dec("kstage: NOT an arm64 kernel image, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_NOT_ARM64, "refused: bad image magic")
        return 0
    }
    if len < 4096 {
        ar_set_err(E_IMAGE_TINY)
        beg_sh_dec("kstage: implausibly small for a kernel, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_TINY, "refused: image under 4096 bytes")
        return 0
    }
'
mutate "B18g [w17] kstage_write: a magic refusal that falls through to the volume" boards/begonia/begonia.kr '    if load32(src + 0x38) != 0x644d5241 {
        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_dec("kstage: NOT an arm64 kernel image, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_NOT_ARM64, "refused: bad image magic")
        return 0
    }
' '    if load32(src + 0x38) != 0x644d5241 {
        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_dec("kstage: NOT an arm64 kernel image, error", ar_errno())
        beg_sh_line("  NOT staged; staged.img is unchanged.")
        jr_event(JR_WARN, "kstage", E_IMAGE_NOT_ARM64, "refused: bad image magic")
    }
'
mutate "B36 [w23] beg_kimg_refuse does not set the code" boards/begonia/begonia.kr '    ar_set_err(kc)
    u8[128] lb
' '    u8[128] lb
'

# Task 8 fix round 2: the missing-magic refusals that predate 504 now set it (W24).
mutate "B37 [w24] beg_kexec: the magic refusal sets no code" boards/begonia/begonia.kr '        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_line("NOT an arm64 kernel image -- refusing.")
' '        beg_sh_line("NOT an arm64 kernel image -- refusing.")
'
mutate "B37b [w24] beg_kexec: the magic refusal journals code 0" boards/begonia/begonia.kr 'jr_event(JR_WARN, "kexec", E_IMAGE_NOT_ARM64, "refused: bad image magic")' 'jr_event(JR_WARN, "kexec", 0, "refused: bad image magic")'
mutate "B38 [w24] kstage_load: the magic refusal sets no code" boards/begonia/begonia.kr '        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_line("  NOT an arm64 kernel -- not offering it to kexec.")
' '        beg_sh_line("  NOT an arm64 kernel -- not offering it to kexec.")
'
mutate "B39 [w24] kstage_arm: the magic refusal sets no code" boards/begonia/begonia.kr '        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_hex("image magic (expect 644d5241)", magic)
        beg_sh_line("not an arm64 kernel -- NOT arming it.")
' '        beg_sh_hex("image magic (expect 644d5241)", magic)
        beg_sh_line("not an arm64 kernel -- NOT arming it.")
'
mutate "B40 [w24] kstage_autoboot: the magic refusal sets no code" boards/begonia/begonia.kr '        ar_set_err(E_IMAGE_NOT_ARM64)
        beg_sh_line("kstage: armed image has no arm64 magic -- refusing.")
' '        beg_sh_line("kstage: armed image has no arm64 magic -- refusing.")
'
mutate "B41 [w24] fb_try_good: the magic refusal sets no code" boards/begonia/fallback.kr '        ar_set_err(E_IMAGE_NOT_ARM64)
        jr_event(JR_ERR, "fallback", E_IMAGE_NOT_ARM64, "the known-good slot has no arm64 magic' '        jr_event(JR_ERR, "fallback", E_IMAGE_NOT_ARM64, "the known-good slot has no arm64 magic'
mutate "B41b [w24] fb_try_good: the magic refusal journals code 0" boards/begonia/fallback.kr 'jr_event(JR_ERR, "fallback", E_IMAGE_NOT_ARM64, "the known-good slot has no arm64 magic' 'jr_event(JR_ERR, "fallback", 0, "the known-good slot has no arm64 magic'

# Re-review N-1: beg_kexec's 4096-byte floor sets and journals 505 (W25).
mutate "B42 [w25] beg_kexec: the 4096-byte floor sets no code" boards/begonia/begonia.kr '        ar_set_err(E_IMAGE_TINY)
        beg_sh_line("implausibly small -- refusing.")
' '        beg_sh_line("implausibly small -- refusing.")
'
mutate "B42b [w25] beg_kexec: the 4096-byte floor journals code 0" boards/begonia/begonia.kr 'jr_event(JR_WARN, "kexec", E_IMAGE_TINY, "refused: image under 4096 bytes")' 'jr_event(JR_WARN, "kexec", 0, "refused: image under 4096 bytes")'

# USER STOP 5 step 2 (2026-12-07): a TX queue restart re-offers its packet
# (core/txreplay.kr, judged by the OBS witness) and mtu3.kr calls it (W26).
mutate "R1 [txr-restart-loses-nothing,txr-replay-then-delivers-all] a restart abandons its packet (nothing noted)" core/txreplay.kr '    if busy != 0 {
        store64(st, len)
    } else {' '    if busy != 0 {
        store64(st, 0)
    } else {'
mutate "R2 [txr-replay-only-a-real-packet] a restart notes a length with nothing in flight" core/txreplay.kr '    } else {
        store64(st, 0)
    }' '    } else {
        store64(st, len)
    }'
mutate "R3 [txr-replay-counted] a re-offer is not counted" core/txreplay.kr '        store64(st + 8, load64(st + 8) + 1)
' ''
mutate "R4 [txr-replay-only-a-real-packet] a noted packet is re-offered more than once" core/txreplay.kr '    if n != 0 {
        store64(st, 0)
' '    if n != 0 {
'
mutate "B44 [w26] mtu3_tx_restart notes nothing" boards/begonia/mtu3.kr '    txr_note_restart(MTU3_TXR_ST, mtu3_d_txbusy, mtu3_d_txlen)
' ''
mutate "B44b [w26] the arm never re-offers" boards/begonia/mtu3.kr '        uint64 n = txr_replay_take(MTU3_TXR_ST)
        if n == 0 { n = usb_cdc_tx_take(QMU_TX_BUF, MTU3_BULK_MPS) }
' '        uint64 n = usb_cdc_tx_take(QMU_TX_BUF, MTU3_BULK_MPS)
'
mutate "B44c [w26] the arm does not record its length" boards/begonia/mtu3.kr '            mtu3_d_txlen = n
            qmu_tx_arm(n)' '            qmu_tx_arm(n)'
mutate "B44d [w26] a synthetic wedge keeps the last real length" boards/begonia/mtu3.kr '    mtu3_d_txlen = 0
    store32(cur + 0, GPD_IOC | GPD_HWO)
' '    store32(cur + 0, GPD_IOC | GPD_HWO)
'
mutate "B44e [w26] a new configuration keeps a pending re-offer" boards/begonia/mtu3.kr '    txr_new_session(MTU3_TXR_ST)
' ''
mutate "B44f [w26] the restart notes the packet after clearing txbusy" boards/begonia/mtu3.kr '    txr_note_restart(MTU3_TXR_ST, mtu3_d_txbusy, mtu3_d_txlen)
    // The recovery' '    // The recovery' '    mtu3_d_txbusy = 0
    mtu3_d_txstuckrun = 0
    mtu3_d_txrestart = mtu3_d_txrestart + 1
' '    mtu3_d_txbusy = 0
    txr_note_restart(MTU3_TXR_ST, mtu3_d_txbusy, mtu3_d_txlen)
    mtu3_d_txstuckrun = 0
    mtu3_d_txrestart = mtu3_d_txrestart + 1
'

# tx-replay review: the run of re-offers (M-1, witness), the re-configuration drop
# (M-3, w26) and the health check's wedge test through restarts (w27).
mutate "R5 [txr-replay-run-counts-and-resets] a re-offer does not extend the run" core/txreplay.kr '        uint64 run = load64(st + 16) + 1
' '        uint64 run = load64(st + 16)
'
mutate "R6 [txr-replay-run-counts-and-resets] a completion does not end the run" core/txreplay.kr 'fn txr_completed(uint64 st) { store64(st + 16, 0) }' 'fn txr_completed(uint64 st) { }'
mutate "R7 [txr-replay-run-counts-and-resets] the longest run is not kept" core/txreplay.kr '        if run > load64(st + 24) { store64(st + 24, run) }
' ''
mutate "B44h [w26] a re-configuration drops its packet uncounted" boards/begonia/mtu3.kr '            mtu3_d_txcfgdrop = mtu3_d_txcfgdrop + mtu3_d_txlen
' ''
mutate "B44i [w26] a packet the engine completed is counted as dropped at re-configuration" boards/begonia/mtu3.kr '        if qmu_gpd_hwo(qmu_tx_gpd_cur()) == 0 {
            mtu3_d_txpkts = mtu3_d_txpkts + 1
            mtu3_d_txbytes = mtu3_d_txbytes + qmu_len_of(qmu_tx_gpd_cur())
        } else {
            mtu3_d_txcfgdrop = mtu3_d_txcfgdrop + mtu3_d_txlen
        }' '        mtu3_d_txcfgdrop = mtu3_d_txcfgdrop + mtu3_d_txlen'

# tx-replay re-review: C-1 (a stall is a wedge only below the bytes-since-attach floor;
# above it UNKNOWN, never FAIL), M-a (a new configuration ends the run), M-b.
mutate "R8 [txr-new-session-ends-run] a new configuration does not end the run" core/txreplay.kr 'fn txr_new_session(uint64 st) {
    store64(st, 0)
    store64(st + 16, 0)
}' 'fn txr_new_session(uint64 st) {
    store64(st, 0)
}'
mutate "W1c [txw-at-floor-cannot-tell] the floor removed: every stall is a wedge" core/txwedge.kr '    if att_bytes < floor { return 1 }
    return 2' '    return 1'
mutate "W1d [txw-at-floor-cannot-tell] the floor is inclusive" core/txwedge.kr '    if att_bytes < floor { return 1 }' '    if att_bytes <= floor { return 1 }'
mutate "W1e [txw-below-floor-is-wedge] nothing is ever a wedge" core/txwedge.kr '    if att_bytes < floor { return 1 }
' '    if att_bytes < floor { return 2 }
'
mutate "W1f [txw-attach-bytes-reset] a new attach does not restart the count" core/txwedge.kr '    if load64(st) != gen {
        store64(st, gen)
        store64(st + 8, 0)
    }' '    if load64(st) != gen {
        store64(st, gen)
    }'
mutate "W1g [txw-attach-bytes-reset] a new configuration does not restart the count" core/txwedge.kr 'fn txw_att_reset(uint64 st) { store64(st + 8, 0) }' 'fn txw_att_reset(uint64 st) { }'
mutate "B46 [w27] mtu3_tx_wedged: the floor removed (every stall a wedge)" boards/begonia/mtu3.kr '    return txw_judge(txw_att_bytes(MTU3_ATT_ST, usb_ctrl_dtr_rises()), MTU3_WEDGE_FLOOR)' '    return 1'
mutate "B46b [w27] the eval maps cannot-tell back to FAIL" boards/begonia/begonia.kr '        beg_hl_usb_cannot_tell()
        return HL_UNKNOWN' '        beg_hl_usb_cannot_tell()
        return HL_FAIL'
mutate "B46c [w27] a new configuration does not reset the attach count" boards/begonia/mtu3.kr '    txw_att_reset(MTU3_ATT_ST)
' ''
mutate "B46d [w27] a completion does not add to the attach count" boards/begonia/mtu3.kr '            txw_att_add(MTU3_ATT_ST, usb_ctrl_dtr_rises(), qmu_len_of(g))
' ''
mutate "B46e [w27] the floor raised past the throttle point" boards/begonia/mtu3.kr 'static uint64 MTU3_WEDGE_FLOOR = 2048' 'static uint64 MTU3_WEDGE_FLOOR = 8192'
mutate "B46f [w27] DTR rises counted on every DTR=1 request" core/usb_ch9.kr '        if (wValue & 1) != 0 { if usb_dtr == 0 { usb_dtr_rises = usb_dtr_rises + 1 } }' '        if (wValue & 1) != 0 { usb_dtr_rises = usb_dtr_rises + 1 }'

# Re-review 2 I-1: nocomp counts only while a host is attached, zeroed otherwise (w27).

# The swap BAD boot (2026-12-07): the recovery and nocomp are timed by core/txwedge.kr's
# attached-only runs (w26/w27 in mtu3, the polling model in the witness).
mutate "B44g [w26] a completion does not end the run of re-offers" boards/begonia/mtu3.kr '            txw_progress(MTU3_RUN_ST)
            txr_completed(MTU3_TXR_ST)
' '            txw_progress(MTU3_RUN_ST)
'
mutate "B45 [w27] the wedge test reads stuckrun again" boards/begonia/mtu3.kr '    if txw_verdict_due(MTU3_RUN_ST, MTU3_TXSTUCK_KICK) == 0 { return 0 }' '    if mtu3_d_txstuckrun <= MTU3_TXSTUCK_KICK * 9 { return 0 }'
mutate "B45c [w27] a restart ends nocomp too" boards/begonia/mtu3.kr '    txw_restarted(MTU3_RUN_ST)
' '    txw_progress(MTU3_RUN_ST)
'
mutate "B45d [w27] an idle queue keeps its runs" boards/begonia/mtu3.kr '    if mtu3_d_txbusy == 0 { txw_progress(MTU3_RUN_ST) }
' ''
mutate "B45e [w27] a new configuration keeps its runs" boards/begonia/mtu3.kr '    txr_new_session(MTU3_TXR_ST)
    txw_progress(MTU3_RUN_ST)
' '    txr_new_session(MTU3_TXR_ST)
'
mutate "B47 [w27] the runs count while no host is attached" boards/begonia/mtu3.kr 'txw_stuck_pass(MTU3_RUN_ST, usb_cdc_attached(), MTU3_TXSTUCK_KICK)' 'txw_stuck_pass(MTU3_RUN_ST, 1, MTU3_TXSTUCK_KICK)'
mutate "B47b [w27] a restart does not restart the recovery run" boards/begonia/mtu3.kr '    txw_restarted(MTU3_RUN_ST)
    store32(QMU_TX_GPD + 0, 0)' '    store32(QMU_TX_GPD + 0, 0)'
mutate "W2a [txw-poll-restart-reaches-old-packet] the recovery run counts while detached (the swap BAD boot)" core/txwedge.kr '    if attached == 0 {
        store64(st, 0)
        store64(st + 8, 0)
        return 0
    }' '    if attached == 0 {
        store64(st, load64(st) + 1)
        store64(st + 8, 0)
        return 0
    }'
mutate "W2b [txw-poll-true-wedge-judged] a restart does not restart the run" core/txwedge.kr 'fn txw_restarted(uint64 st) { store64(st, 0) }' 'fn txw_restarted(uint64 st) { }'
mutate "W2c [txw-slow-reader-never-wedged] progress does not end nocomp" core/txwedge.kr 'fn txw_progress(uint64 st) {
    store64(st, 0)
    store64(st + 8, 0)
}' 'fn txw_progress(uint64 st) {
    store64(st, 0)
}'
mutate "W2d [txw-poll-restart-reaches-old-packet] RESUME never due" core/txwedge.kr '    if run == kick { return 1 }
' ''
mutate "B45b [w27] the recovery timed by stuckrun again" boards/begonia/mtu3.kr '            if act == 1 {' '            if mtu3_d_txstuckrun == MTU3_TXSTUCK_KICK {' '            if act == 2 {' '            if mtu3_d_txstuckrun == MTU3_TXSTUCK_KICK * 4 {'

# Re-review 3: M-1 the second restart's grace (witness + w27), M-4 the quiet row over
# post-calibration ticks only (O9: one service call halfway through the burn).
mutate "W2e [txw-second-restart-gets-grace] the verdict due at 8 x KICK (no grace)" core/txwedge.kr '    if load64(st + 8) > kick * 9 { return 1 }' '    if load64(st + 8) > kick * 8 { return 1 }'
mutate "B48 [w27] mtu3_tx_wedged judges by its own threshold, not txw_verdict_due" boards/begonia/mtu3.kr '    if txw_verdict_due(MTU3_RUN_ST, MTU3_TXSTUCK_KICK) == 0 { return 0 }' '    if txw_nocomp(MTU3_RUN_ST) <= MTU3_TXSTUCK_KICK * 8 { return 0 }'
mutate "O9 [obs-quiet-silent-burn] one service call halfway through quiet's burn" progs/obs.kr '    uint64 left = secs * c
    while left > 0 {
        burn_chunk()
        left = left - 1
    }
    say_done()' '    uint64 left = secs * c
    while left > 0 {
        burn_chunk()
        if left == (secs * c) / 2 { time_ns() }
        left = left - 1
    }
    say_done()'

# Controller 2026-12-07: begonia-swap warns when the Image lacks a baked-in blob (w28).
mutate "S1 [w28] image-slots never sees an empty slot" tools/image-slots.sh '    if [ "${len:-0}" = 0 ]; then' '    if [ "${len:-0}" = x ]; then'
mutate "S2 [w28] image-slots ignores the header text_offset" tools/image-slots.sh 'BASE=$(( 0x40000000 + ${TOFF:-0} ))' 'BASE=$(( 0x40000000 ))'
mutate "S3 [w28] begonia-swap does not check the slots" tools/begonia-swap.sh 'tools/image-slots.sh "$IMG" | sed' 'true | sed'

# tx-wedge 2026-12-08: the BAD-path witness says how a started TX queue came to be stopped (w29).
mutate "TW1 [w29] the witness drops the bus-reset count" boards/begonia/begonia.kr '    rec_event(12, 0, (16 << 56) | (mtu3_c_busrst_v() & 0xFFFFFFFFFFFFFF))
' ''
mutate "TW2 [w29] the witness records only the host's generation" boards/begonia/begonia.kr '(((usb_ctrl_config_gen() & 0xFFFFFFFF) << 24) | (mtu3_d_gen_v() & 0xFFFFFF))' '((usb_ctrl_config_gen() & 0xFFFFFFFF) << 24)'
mutate "TW3 [w29] TXQCSR2 is the sampled value, not a live read" boards/begonia/mtu3.kr 'fn mtu3_txq_live_v() -> uint64 { return mtu3_mac_rd(MAC_TXQCSR2) }' 'fn mtu3_txq_live_v() -> uint64 { return mtu3_d_txcsrlive }'

# tx-wedge (2026-12-08): the idle ladder (core/txwedge.kr), its wiring (w30), the TX
# re-init (w31) and the QMU state it writes plus the witness (w32).
mutate "I1 [txw-idle-resume-then-reinit] the re-init is retried every second sample" core/txwedge.kr '    if ((c - 2) % 4) == 0 { return 2 }' '    if ((c - 2) % 2) == 0 { return 2 }'
mutate "I2 [txw-idle-active-restarts-ladder] an active sample does not restart the ladder" core/txwedge.kr '    if inactive == 0 {
        store64(st, 0)
        return 0
    }' '    if inactive == 0 {
        return 0
    }'
mutate "I3 [txw-idle-resume-then-reinit,txw-idle-model-revived-without-a-host] no RESUME first: the ladder starts at the re-init" core/txwedge.kr '    if c == 1 { return 1 }
' ''
mutate "I4 [txw-idle-model-revived-without-a-host,txw-idle-uncured-still-judged] the ladder never asks for the re-init" core/txwedge.kr '    if ((c - 2) % 4) == 0 { return 2 }' '    if ((c - 2) % 4) == 99 { return 2 }'
mutate "TW4 [w30] the idle sample waits for a host" boards/begonia/mtu3.kr '            if mtu3_d_txbusy != 0 && (mtu3_d_txstuckrun & MTU3_IDLE_SAMPLE) == 0 {' '            if usb_cdc_attached() != 0 && mtu3_d_txbusy != 0 && (mtu3_d_txstuckrun & MTU3_IDLE_SAMPLE) == 0 {'
mutate "TW5 [w30] inactive without re-reading the descriptor" boards/begonia/mtu3.kr '                    if qmu_gpd_hwo(g) != 0 { ia = 1 }' '                    ia = 1'
mutate "TW6 [w30] the ladder's re-init is not acted on" boards/begonia/mtu3.kr '                if ip == 2 { mtu3_tx_reinit() }
' ''
mutate "TW7 [w30] a completion leaves the ladder climbing" boards/begonia/mtu3.kr '            mtu3_d_txcur = 1 - mtu3_d_txcur
            txw_idle_clear(MTU3_IDLE_ST)' '            mtu3_d_txcur = 1 - mtu3_d_txcur'
mutate "TW8 [w31] the re-init skips the endpoint reset" boards/begonia/mtu3.kr '    mtu3_mac_wr(MAC_EP_RST, v | EP2_IN_RST)
' ''
mutate "TW9 [w31] the re-init abandons its packet" boards/begonia/mtu3.kr '    txr_note_restart(MTU3_TXR_ST, mtu3_d_txbusy, mtu3_d_txlen)   // re-offered, as by the restart
' ''
mutate "TW10 [w31] START before the ring address" boards/begonia/mtu3.kr '    // The ring is software-owned in DRAM before the controller is pointed at it.
    mtu3_mac_wr(MAC_TXQSAR2, QMU_TX_GPD)
    mtu3_mac_wr(MAC_TXQCSR2, QMU_Q_START)' '    // The ring is software-owned in DRAM before the controller is pointed at it.
    mtu3_mac_wr(MAC_TXQCSR2, QMU_Q_START)
    mtu3_mac_wr(MAC_TXQSAR2, QMU_TX_GPD)'
mutate "TW11 [w31] the re-init zeroes nocomp and hides an uncured wedge" boards/begonia/mtu3.kr '    txw_restarted(MTU3_RUN_ST)   // the recovery run starts again; nocomp does not' '    txw_progress(MTU3_RUN_ST)   // the recovery run starts again; nocomp does not'
mutate "TW12 [w32] QCR0's checksum enables are left as found" boards/begonia/mtu3.kr '    mtu3_mac_wr(MAC_QCR0, q & ~QMU_CS_EN_EP2)' '    mtu3_mac_wr(MAC_QCR0, q)'
mutate "TW13 [w32] bring-up does not clean the QMU state" boards/begonia/mtu3.kr '    mtu3_d_qisar1_init = mtu3_mac_rd(MAC_QISAR1)
    mtu3_qmu_ep2_clean()' '    mtu3_d_qisar1_init = mtu3_mac_rd(MAC_QISAR1)'
mutate "TW14 [w32] the witness drops the first idle TX error status" boards/begonia/begonia.kr '    rec_event(12, 0, (26 << 56) | (mtu3_idle_tqerr_v() & 0xFFFFFFFFFFFFFF))
' ''

# tx-wedge review round (I-1 a, M-1, M-2, M-4).
mutate "TW15 [w31] no second FIFO flush once the queue has stopped" boards/begonia/mtu3.kr '    mtu3_mac_wr(MAC_TX2CSR0, mtu3_mac_rd(MAC_TX2CSR0) | TX_FLUSHFIFO)
    txr_note_restart(' '    txr_note_restart('
mutate "TW16 [w31] a queue that would not stop is re-armed anyway" boards/begonia/mtu3.kr '    if stopped == 0 {
        mtu3_d_txstopfail = mtu3_d_txstopfail + 1
        return
    }' '    if stopped == 0 {
        mtu3_d_txstopfail = mtu3_d_txstopfail + 1
    }'
mutate "TW17 [w32] bring-up cleans the TX error status unrecorded" boards/begonia/mtu3.kr '    mtu3_d_tqerr_init = mtu3_mac_rd(MAC_TQERRIR0)
' ''
mutate "TW18 [w32] the idle snapshot does not freeze txpkts" boards/begonia/mtu3.kr '    mtu3_idle_tp     = mtu3_d_txpkts
' ''
mutate "TW19 [w32] the witness drops the stop failures" boards/begonia/begonia.kr '    rec_event(12, 0, (33 << 56) | (mtu3_d_txstopfail_v() & 0xFFFFFFFFFFFFFF))
' ''

# NC1 (2026-12-08): the witness names the other DMA user, the window and its own boot (w33),
# and a jumped kernel that resolves UNKNOWN leaves it too (w34).
mutate "TW20 [w33] the witness drops the volume state" boards/begonia/begonia.kr '    rec_event(12, 0, (34 << 56) | (beg_vol_state_v() & 0xFFFFFFFFFFFFFF))
' ''
mutate "TW21 [w33] the witness drops the boot sequence" boards/begonia/begonia.kr '    rec_event(12, 0, (37 << 56) | (rec_boot_seq() & 0xFFFFFFFFFFFFFF))
' ''
mutate "TW22 [w33] the UFS refusal code is not kept" boards/begonia/begonia.kr '        beg_vol_err = c1
' ''
mutate "TW23 [w33] the DMA-window word drops the attribute in effect" boards/begonia/begonia.kr '(((par >> 56) & 0xFF) << 32) | (load64(mmu_l2' '(load64(mmu_l2'
mutate "TW27 [w33] the address translation is read without the isb that makes PAR_EL1 current" boards/begonia/begonia.kr '    asm { "isb" }
    asm { "0xD5387400" }' '    asm { "0xD5387400" }'
mutate "TW24 [w34] the UNKNOWN witness is written on every cable-less boot" boards/begonia/begonia.kr '    if v == HV_UNKNOWN && beg_jumped() != 0 {' '    if v == HV_UNKNOWN {'
mutate "TW25 [w34] the UNKNOWN verdict writes no witness" boards/begonia/begonia.kr '        beg_hl_usb_witness()
        beg_hlog_store(0x4B5820554E4B5520)' '        beg_hlog_store(0x4B5820554E4B5520)'
mutate "TW28 [w33] a stuck timer leaves no code in the volume state" boards/begonia/begonia.kr '        beg_vol_err = E_SH_JR_NO_TICK
' ''
mutate "TW29 [w33] a log file that would not open leaves no code in the volume state" boards/begonia/begonia.kr '        beg_vol_err = E_JR_WRITE
' ''
mutate "TW30 [w33] the witness drops the received packets" boards/begonia/begonia.kr '    rec_event(12, 0, (39 << 56) | (mtu3_d_rxpkts_v() & 0xFFFFFFFFFFFFFF))
' ''
mutate "TW31 [w33] the received bytes carry the packet count" boards/begonia/begonia.kr '(40 << 56) | (mtu3_d_rxbytes_v()' '(40 << 56) | (mtu3_d_rxpkts_v()'
mutate "TW32 [w33] a volume mounted by hand keeps the boot's old refusal code" boards/begonia/begonia.kr '                    beg_vol_err = 0
' ''
mutate "TW33 [w33] the code is cleared before the mount is known to work" boards/begonia/begonia.kr '                beg_ufs_hand_rw = 1
            }
            beg_sh_line("block layer' '                beg_ufs_hand_rw = 1
                beg_vol_err = 0
            }
            beg_sh_line("block layer'
mutate "TW34 [w33] a read-only hand mount shuts the hatch and clears the code" boards/begonia/begonia.kr '                if want_rw != 0 {
                    beg_vol_mount_failed = 0' '                if 1 != 0 {
                    beg_vol_mount_failed = 0'
mutate "TW35 [w33] the hatch shuts before the mount is known to work" boards/begonia/begonia.kr '                beg_ufs_hand_rw = 1
            }
            beg_sh_line("block layer' '                beg_ufs_hand_rw = 1
                beg_vol_mount_failed = 0
            }
            beg_sh_line("block layer'
mutate "TW36 [w33] a successful hand mount leaves the hatch open" boards/begonia/begonia.kr '                    beg_vol_mount_failed = 0
' ''
mutate "TW37 [w35] the doorbell is rung with no barrier" boards/begonia/ufs.kr '    asm { "dsb sy" }
    store32(UFS_BASE + UFS_UTRLDBR, 1)' '    store32(UFS_BASE + UFS_UTRLDBR, 1)'
mutate "TW38 [w35] the barrier comes after the doorbell" boards/begonia/ufs.kr '    asm { "dsb sy" }
    store32(UFS_BASE + UFS_UTRLDBR, 1)' '    store32(UFS_BASE + UFS_UTRLDBR, 1)
    asm { "dsb sy" }'
mutate "TW39 [w36] kexec jumps while another core runs" boards/begonia/begonia.kr '    if a64_smp_on_mask() != 0 {' '    if a64_smp_on_mask() == 99 {'
mutate "TW40 [w36] the refusal says so and jumps anyway" boards/begonia/begonia.kr '"refused: another core is running")
        return' '"refused: another core is running")'
mutate "TW41 [smp-on-mask] a started core is not in the mask" arch/arm64/a64_smp.kr 'return a64_smp_started | a64_smp_already_on' 'return a64_smp_already_on'
mutate "TW42 [smp-on-mask] an already-on core is not in the mask" arch/arm64/a64_smp.kr 'return a64_smp_started | a64_smp_already_on' 'return a64_smp_started'
mutate "TW43 [smp-on-mask] every PSCI refusal counts as a running core" arch/arm64/a64_smp.kr '(load64(b + SMP_PSCI) & 0xFFFFFFFF) == 0xFFFFFFFC' 'load64(b + SMP_PSCI) != 99'
mutate "TW44 [adopt-lk,adopt-unknown,adopt-stale-lk] the table pages are not dropped on their own" boards/begonia/begonia.kr '    mmu_ivac_range(mmu_l1_base(), mmu_l1_base() + 8192)
' ''
mutate "TW45 [adopt-covered,adopt-exact] the image, statics and stack is not dropped after a jump" boards/begonia/begonia.kr '        mmu_ivac_range(beg_kexec_dst(), 0x41000000)   // image, blobs, statics, the stack
' ''
mutate "TW46 [adopt-covered,adopt-exact] the head of the heap is not dropped after a jump" boards/begonia/begonia.kr '        mmu_ivac_range(0x42000000, 0x42010000)        // the head of the heap
' ''
mutate "TW47 [adopt-covered,adopt-exact] the handoff log is not dropped after a jump" boards/begonia/begonia.kr '        mmu_ivac_range(beg_hlog_base(), beg_hlog_base() + 16 + beg_hlog_cap() * 8)
' ''
mutate "TW48 [adopt-covered,adopt-exact] the breadcrumbs is not dropped after a jump" boards/begonia/begonia.kr '        mmu_ivac_range(0x4D0A0000, 0x4D0A0040)        // the trampoline'\''s breadcrumbs
' ''
mutate "TW49 [adopt-covered,adopt-exact] the target record page is not dropped after a jump" boards/begonia/begonia.kr '        mmu_ivac_range(beg_tgt_at(), beg_hold_at() + 64)   // target, verdict, hold
' ''
mutate "TW50 [adopt-covered,adopt-exact] the sysreg scratch is not dropped after a jump" boards/begonia/begonia.kr '        mmu_ivac_range(BEG_REC_SCRATCH, BEG_REC_SCRATCH + 64)
' ''
mutate "TW51 [adopt-exact] the crash record is dropped too" boards/begonia/begonia.kr '        mmu_ivac_range(0x42000000, 0x42010000)        // the head of the heap
' '        mmu_ivac_range(0x42000000, 0x42010000)        // the head of the heap
        mmu_ivac_range(0x4D040000, 0x4D080000)
'
mutate "TW52 [adopt-exact] all of the heap is dropped" boards/begonia/begonia.kr '0x42000000, 0x42010000)' '0x42000000, 0x42E00000)'
mutate "TW53 [adopt-lk,adopt-unknown] the bootloader's image is dropped too" boards/begonia/begonia.kr '    if beg_adopt_kind == 1 {' '    if beg_adopt_kind != 0 {'
mutate "TW54 [adopt-covered,adopt-exact,adopt-lk] the two entries are swapped" boards/begonia/begonia.kr '    if el == 1 && sctlr == BEG_TRAMP_SCTLR { return 1 }
    if el == 2 && sctlr == BEG_LK_SCTLR { return 2 }' '    if el == 1 && sctlr == BEG_TRAMP_SCTLR { return 2 }
    if el == 2 && sctlr == BEG_LK_SCTLR { return 1 }'
mutate "TW55 [adopt-unknown] any entry at EL1 counts as a jump" boards/begonia/begonia.kr 'el == 1 && sctlr == BEG_TRAMP_SCTLR' 'el == 1'
mutate "TW56 [adopt-live] a running kernel's lines are dropped" boards/begonia/begonia.kr '    if beg_adopt_kind == 4 { return }
' ''
mutate "TW57 [adopt-covered,adopt-exact,adopt-lk] lines are cleaned as well as dropped" arch/arm64/mmu_arm64.kr '"dc ivac, x0"' '"dc civac, x0"'
mutate "TW58 [adopt-covered,adopt-exact] every second line is skipped" arch/arm64/mmu_arm64.kr '"dc ivac, x0" } in(a -> x0)
        a = a + 64' '"dc ivac, x0" } in(a -> x0)
        a = a + 128'
mutate "TW59 [adopt-covered,adopt-exact,adopt-lk,adopt-stale-l1] the lines are dropped after the MMU is on" boards/begonia/begonia.kr '        beg_adopt_caches()
        beg_hlog_put(0x4B58204D4D5532)              // "KX MMU2" -- SCTLR on
        mmu_activate()
' '        beg_hlog_put(0x4B58204D4D5532)              // "KX MMU2" -- SCTLR on
        mmu_activate()
        beg_adopt_caches()
'
mutate "TW60 [w37] the entry level is read after the drop to EL1" boards/begonia/begonia.kr '    beg_entry_el = a64_current_el()                   // before the drop, or it says nothing
' '' '    if a64_current_el() == 1 { a64_fp_enable() }
' '    if a64_current_el() == 1 { a64_fp_enable() }
    beg_entry_el = a64_current_el()
'
mutate "TW61 [w37] the call is not directly before the MMU" boards/begonia/begonia.kr '        beg_adopt_caches()
        beg_hlog_put(0x4B58204D4D5532)' '        beg_adopt_caches()
        beg_mark(BEG_FG)
        beg_hlog_put(0x4B58204D4D5532)'
mutate "TW62 [w37] the words tablepages looks for are gone" boards/begonia/begonia.kr '"  stale lines dropped in us"' '"  lines dropped in us"'
mutate "TW63 [w38] the trampoline writes another SCTLR" boards/begonia/begonia.kr '0xD2810004)      // movz x4, #0x0800' '0xD2820004)      // movz x4, #0x0800'
mutate "TW64 [w39] a stranger is not recorded" boards/begonia/begonia.kr '        if beg_adopt_kind == 3 { rec_event(7, E_HL_ENTRY, (beg_entry_el << 32) | beg_entry_sctlr) }
' ''
mutate "TW65 [w39] a stranger is not journalled" boards/begonia/begonia.kr '    if beg_adopt_kind == 3 {
        jr_event' '    if beg_adopt_kind == 9 {
        jr_event'
mutate "TW66 [w39] the witness does not say who entered" boards/begonia/begonia.kr '    rec_event(12, 0, (41 << 56) | (beg_adopt_v() & 0xFFFFFFFFFFFFFF))
' ''
mutate "TW67 [adopt-control] the emulator never serves a stale line" tools/a64emu.kr '    if (pa & 0xFFFFFFFFFFFFF000) != emu_stale_pa { return 0 }' '    if pa != 1 { return 0 }'
mutate "TW68 [adopt-control] --drop-ivac is ignored" tools/a64emu.kr 'clean == 0 && emu_cc_drop != 0' 'clean == 9'
mutate "TW69 [adopt-stale-l1,adopt-stale-vectors] dc ivac leaves the stale line valid" tools/a64emu.kr 'EMU_STALE_OK[n] = 1 - emu_cc_get(emu_cc_inv, ((emu_stale_pa - EMU_RAM_BASE) >> 6) + n)' 'EMU_STALE_OK[n] = 1'
mutate "TW70 [w40] the swap never asks the running kernel" tools/begonia-swap.sh 'run 5 "mmu"' 'run 5 "version"'
mutate "TW71 [w40] the page rule's answer is not printed" tools/begonia-swap.sh '"$TPW/rule"
    case "$TPRC" in' '/dev/null
    case "$TPRC" in'
mutate "TW72 [adopt-page-rule] the table page is not compared" tools/tablepages.kr 'if tp_l1 == old2 {' 'if tp_l1 == 1 {'
mutate "TW73 [adopt-page-rule] the vector statics are not compared" tools/tablepages.kr 'if (tp_vec & 0xFFFFFFFFFFFFF000) == old2 {' 'if tp_vec == 1 {'
mutate "TW74 [adopt-page-rule] a kernel with the fix is warned about" tools/tablepages.kr '    if drops != 0 { return 0 }
' ''
mutate "TW75 [adopt-page-rule] an unreadable image reads as safe" tools/tablepages.kr 'in this image\n")
        return 2' 'in this image\n")
        return 0'
# `ufs mount`'s probe and `ufs rescue` (2026-12-14).
mutate "TW76 [w41] the probe writes with the latch open" boards/begonia/begonia.kr '                if bdufs_writable() != 0 {
                    beg_sh_line("the write latch is OPEN' '                if 0 != 0 {
                    beg_sh_line("the write latch is OPEN'
mutate "TW77 [w41] the probe writes the buffer a failed read zeroed" boards/begonia/begonia.kr 'if bd_read_block(0, probe) != 0 {
                        beg_sh_dec("write of block 0"' 'if 1 != 0 {
                        beg_sh_dec("write of block 0"'
mutate "TW78 [w42] the rescue check runs with the latch open" boards/begonia/begonia.kr '            uint64 fits = fs_rescue_check()' '            bdufs_unlock()
            uint64 fits = fs_rescue_check()'
mutate "TW79 [w42] the latch stays open after the rescue" boards/begonia/begonia.kr '            uint64 wrote = fs_rescue_write()
            bdufs_lock()' '            uint64 wrote = fs_rescue_write()'
mutate "TW80 [w42] a refused check still writes" boards/begonia/begonia.kr '                beg_sh_err("ufs", "rescue refused, error", ar_errno())
                beg_back_to_ramdisk()
                return 0' '                beg_sh_err("ufs", "rescue refused, error", ar_errno())'
mutate "TW81 [w42] a plain \`ufs rescue\` writes" boards/begonia/begonia.kr 'if cstr_eq(rest2, "write") == 0 {
                if fs_rescue_open' 'if 0 != 0 {
                if fs_rescue_open'
# fs_read's device error taken as a byte count (2026-12-14).
mutate "TW82 [w43] sum hashes past its buffer" boards/begonia/begonia.kr 'if got == FS_ERR {
                beg_sh_err("sum"' 'if got == 1 {
                beg_sh_err("sum"'
mutate "TW83 [w43] the allow-list is parsed past its buffer" boards/begonia/begonia.kr '    if agot == FS_ERR { beg_sh_err_note("arsh", ar_errno())  return FS_ERR }
' ''
mutate "TW84 [w43] machine.cfg is trimmed before its buffer" core/machine.kr '    if got == FS_ERR { return 0 } ' '    if got == 99 { return 0 } '
mutate "TW85 [w38] LK is not recognised" boards/begonia/begonia.kr '    if el == 2 && sctlr == BEG_LK_SCTLR { return 2 }
' ''
mutate "TW86 [w38] LK is looked for by another SCTLR" boards/begonia/begonia.kr 'BEG_LK_SCTLR    = 0x30C50830' 'BEG_LK_SCTLR    = 0x30C50832'
mutate "TW87 [w43] the CA file is parsed past its buffer" crypto/tls_conn.kr '    if n == FS_ERR { return nb }        // unreadable: the built-ins stand
' ''
mutate "TW88 [w44] the save runs without the watchdog's pet" boards/begonia/begonia.kr '                fsck_tick_fn = fn_addr("begonia_wdt_pet")
                uint64 ml' '                uint64 ml'
mutate "TW89 [w44] the rescue check runs without the watchdog's pet" boards/begonia/begonia.kr '            fsck_tick_fn = fn_addr("begonia_wdt_pet")
            uint64 fits' '            uint64 fits'
mutate "TW90 [w45] an unreadable key is also called unparseable" boards/begonia/begonia.kr '        if hk == FS_ERR { return }
' ''
mutate "TW91 [w45] an unreadable allow-list is also called empty" boards/begonia/begonia.kr '        if nk == FS_ERR { return }
' ''
mutate "TW26 [w33] the BAD path no longer writes the shared witness" boards/begonia/begonia.kr 'fn beg_hl_bad_usb_witness() {
    beg_hl_usb_witness()
' 'fn beg_hl_bad_usb_witness() {
'

echo "=== killed $KILLED, survived $SURV ==="
[ "$SURV" -eq 0 ]
