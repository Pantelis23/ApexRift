#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation campaign for the phone-run units (phone-run plan).
#
# WHY THIS FILE EXISTS. Every row in tests/arm64_phrun.kr passed the first time it
# ran, and this tree's rule is that a green first try is a claim about the test,
# not about the code. Each mutant below changes one decision in the unit under
# test and must make a NAMED row fail.
#
# CHEAP BY CONSTRUCTION. The units are pure over ArFS, so every mutant is judged
# under QEMU by the harness; nothing here touches the handset.
#
# Task 2 owns A1-A3 (arx_load), Task 2b D1-D15 (cwd_rmdir), L1-L3 (the block/inode frees the rows count) and V1-V7 (fsave).
# Task 3 owns P1, P2, P2b, P2c, P10, P10b and P11 (the beg_run_blob split, judged by wiring()),
# and, from its review, P1b-P1e (R1b, beg_launch exactly) and P2d (spin's a64_el0_run counted).
# Task 4 owns P8a-P8p (R8, R8b), P9-P9e (R9), U5-U7 (R15), W8, W8b (R20), and H1, H2
# (test.sh's handset help row, judged by helprow()).
# Task 4 review: FC1, FC2 (bd_flush counts failures, row flush-failure-counted); P8o
# (now the literal-1 fall-back), P8q-P8v (I1, M3, M6) and F1-F8 (R8f, M5); P9f, P9g (I2),
# P8w, P8x (M1), P8z (M4), P8y (M7), W8c (M2). Re-review: K1 (R-I2, judged by the
# harness and x86full()), X12 (R-I1), F9 (R-M1), P8n2 (R-M2).
# Task 5 owns SL1-SL3 (shp_label, QEMU), P3-P3f (R3), P4, P4b (R4), P12-P12c (R12),
# P13, P13b (R13); P12d (Task 5 review M1).
# Task 6 owns P5, P5b (R5), P6, P6b (R6), P7-P7d (R7); its review, Q1-Q5 (R6b).
# perf-mem Task 2 owns PM1-PM3 (arena-live-matches-walk) and, from its review, PM4-PM11 (arena-forged-free).
# Task 6b owns Z1, Z1b, Z2, Z3 (the claim's core helpers, QEMU), W1 (R16), W2, W3
# (R17), W4 (R18), W5-W7, W15, W16 (R19), W11-W14 (R23), F10 (R8f), P13c (R13);
# its review, MD1 (core/arx.kr: a module load must not walk the arena, QEMU),
# Task 6c owns U1-U4 (R14) and W10, W10b (R22); its review, U8, U9 (R14's exact forms).
# Task 6d owns W9a-W9t, W9v, W9w (R21) and W9u, W9x, W9y (R21b).
# Its review: HX1-HX6 (shp_hex_byte, QEMU), HB1-HB14 (R21c, R14).
# Y2, Y2b (R16b).
# Task 1 owns the shpath mutants (S1-S6, S6b, R3, R8), the cwd mutants (C1-C8,
# C10, C10b, C11-C14, C16, C17, and R1, R2, R4-R7, which came from the Opus review
# of Tasks 0-1) and the mount generation mutants (G1-G3). Ids are not contiguous
# (there is no C9, C15 or C18: C9/C9b died with cwd_path's capacity argument).
# Later tasks append their own below.
#
# EVERY MUTANT NAMES THE ROW IT MUST KILL: "<id> [<row>,<row>] <what it does>", the
# mutate_phobs.sh shape. A mutant counts as killed only if every named row printed
# FAIL; a kill on other rows alone is WRONG ROW and fails the campaign, and a name
# with no [rows] stops it. A compile failure or a silent harness is INVALID, never
# a kill. Every anchor must match its file exactly once (tools/check_mutants.py).
#
# THE MUTATION PHASE RUNS ONLY IN A GIT-ARCHIVE SCRATCH. It edits core/ files in
# place and restores them with `cp`, a shape that has eaten a committed fix before
# (2026-09-21). It therefore refuses to run where $DIR/.git exists:
#     git -C <worktree> archive <commit> | tar -x -C /tmp/claude-1000/<scratch>
#     mkdir -p <scratch>/ci && cp -rL <worktree>/ci/.krc <scratch>/ci/.krc   (a copy, no symlink)
#     (cd <scratch> && TMPDIR=<scratch> tools/mutate_phrun.sh)
# MUTATE_BASELINE_ONLY=1 takes no snapshot and writes nothing in the tree.
# QEMU is killed by its saved PID, never by pattern.
#
# THE SECOND RUNNER, wiring(), judges a mutant of a boards/begonia file: the handset
# kernel runs nowhere else, so its wiring is pinned by tools/check_phrun_wiring.py,
# whose rows R<n> are the ids (lower-cased, r1). The mutated begonia.kr must still
# COMPILE with the gate's flags, or the mutant is INVALID: a rule that goes red on a
# tree that does not build proves nothing. (mutate_phobs.sh's wiring(), the model.)
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
H=tests/arm64_phrun.kr
TARGETS="core/shpath.kr core/cwd.kr core/arfs.kr core/arx.kr core/fsave.kr core/blockdev.kr core/arena.kr core/arxsvc.kr arch/arm64/a64_svc.kr boards/begonia/begonia.kr"
KRC="$DIR/ci/.krc/kernrift/build/krc2"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
TMP="${TMPDIR:-/tmp}/mutphrun.$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT
KILLED=0; SURV=0

# The QEMU harness. Prints the labels that FAILED, "clean", COMPILE-FAILED, or
# NO-OUTPUT (the harness never finished, or printed a different number of row lines
# than the baseline: a log that lost lines would read as rows passing).
harness() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$H" -o "$TMP/h.img" > "$TMP/h.cc" 2>&1 || {
        echo "    [harness: $(grep -m1 -i 'error' "$TMP/h.cc")]" >&2
        echo "COMPILE-FAILED"; return; }
    : > "$TMP/h.log"
    timeout 90 qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 \
        -display none -serial "file:$TMP/h.log" -monitor none -kernel "$TMP/h.img" >/dev/null 2>&1 &
    local qpid=$!
    for _ in $(seq 1 400); do
        grep -qa "PHRUN DONE" "$TMP/h.log" 2>/dev/null && break
        sleep 0.2
    done
    kill "$qpid" >/dev/null 2>&1; wait "$qpid" 2>/dev/null
    grep -qa "PHRUN DONE" "$TMP/h.log" || { echo "NO-OUTPUT"; return; }
    local nrows want
    nrows="$(grep -ac '^\(PASS\|FAIL\) ' "$TMP/h.log")"
    want="$(cat "$TMP/h.rows" 2>/dev/null)"
    if [ -z "$want" ]; then echo "$nrows" > "$TMP/h.rows"
    elif [ "$nrows" != "$want" ]; then
        echo "    [harness: $nrows row lines, the baseline had $want]" >&2
        echo "NO-OUTPUT"; return
    fi
    local f
    f="$(grep -a '^FAIL ' "$TMP/h.log" | sed 's/^FAIL //' | tr '\n' ' ')"
    f="$(echo $f)"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

# The begonia wiring checker. Prints the failed row ids (r1 ...), "clean", or
# COMPILE-FAILED when the board kernel no longer builds (the gate's own flags).
wiring() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x41000000 --load-addr=0x40080000 \
        boards/begonia/begonia.kr -o "$TMP/beg.img" > "$TMP/beg.cc" 2>&1 || {
        echo "    [begonia: $(grep -m1 -i 'error' "$TMP/beg.cc")]" >&2
        echo "COMPILE-FAILED"; return; }
    local out f rc
    out="$(python3 tools/check_phrun_wiring.py 2>&1)"; rc=$?
    # Every declared row must have reported, or nothing below can be read.
    if ! printf '%s\n' "$out" | grep -q '^  \(PASS\|FAIL\): R[0-9]'; then echo "NO-OUTPUT"; return; fi
    if printf '%s\n' "$out" | grep -q 'rows reported, EXPECT_ROWS'; then echo "NO-OUTPUT"; return; fi
    f="$(printf '%s\n' "$out" | sed -n 's/^  FAIL: \(R[0-9]*[a-z]*\) .*/\1/p' | tr 'A-Z' 'a-z' | tr '\n' ' ')"
    f="$(echo $f)"
    # The exit code is evidence too: a traceback after some rows leaves no FAIL row
    # and no count line, which read as text alone is "clean".
    if [ "$rc" -ne 0 ] && [ -z "$f" ]; then echo "    [wiring: rc $rc with no FAIL row]" >&2; echo "NO-OUTPUT"; return; fi
    if [ "$rc" -eq 0 ] && [ -n "$f" ]; then echo "    [wiring: rc 0 with FAIL rows]" >&2; echo "NO-OUTPUT"; return; fi
    [ -n "$f" ] && echo "$f" || echo "clean"
}

# THE THIRD RUNNER, helprow(), for test.sh's handset help row ("every dispatchable
# command appears in its help"). It runs THE GATE'S OWN CODE: the block is cut out of
# test.sh at run time, from `BEGSRC="$DIR/boards/begonia/begonia.kr"` through its
# closing `fi`, and run with its PASS/FAIL counters. Prints begonia-help when the
# row is red, "clean" when green, NO-OUTPUT when the block could not be found.
helprow() {
    awk '/^BEGSRC="\$DIR\/boards\/begonia\/begonia.kr"$/ {on=1} on {print} on && /^fi$/ {exit}' \
        test.sh > "$TMP/helprow.sh"
    grep -q '^BEGSRC=' "$TMP/helprow.sh" && grep -q '^fi$' "$TMP/helprow.sh" || { echo "NO-OUTPUT"; return; }
    local out
    out="$(DIR="$DIR" bash -c 'PASS=0; FAIL=0; . "$1"; echo "TALLY $PASS $FAIL"' _ "$TMP/helprow.sh" 2>&1)"
    case "$out" in *"TALLY 1 0"*) echo "clean" ;; *"TALLY 0 1"*) echo "begonia-help" ;; *) echo "NO-OUTPUT" ;; esac
}

# THE FOURTH RUNNER, x86full(), for test.sh's "a full virtio volume" row (Task 4
# re-review R-I2): it builds the x86_64 kernel from the (mutated) tree with the
# gate's flags, cuts the row out of test.sh at run time (FULLDISK= through its
# fi) and runs it. Prints x86-full-volume when the row is red, "clean" when green.
x86full() {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
        --stack-top=0x3F0000 --load-addr=0x400000 kernel.kr -o "$TMP/k86.img" > "$TMP/k86.cc" 2>&1 || {
        echo "    [kernel.kr: $(grep -m1 -i 'error' "$TMP/k86.cc")]" >&2
        echo "COMPILE-FAILED"; return; }
    awk '/^FULLDISK=/ {on=1} on {print} on && /^fi$/ {exit}' test.sh > "$TMP/x86full.sh"
    grep -q '^FULLDISK=' "$TMP/x86full.sh" && grep -q '^fi$' "$TMP/x86full.sh" || { echo "NO-OUTPUT"; return; }
    local out
    out="$(IMG="$TMP/k86.img" bash -c 'PASS=0; FAIL=0; . "$1"; echo "TALLY $PASS $FAIL"' _ "$TMP/x86full.sh" 2>&1)"
    case "$out" in *"TALLY 1 0"*) echo "clean" ;; *"TALLY 0 1"*) echo "x86-full-volume" ;; *) echo "NO-OUTPUT" ;; esac
}

# Routed by the mutant's id: an H mutant is judged by the help row, a K mutant by
# the arm64 harness AND the x86_64 full-volume row (both machines run fs_write),
# any other begonia mutant by the wiring checker, everything else by the harness.
judge() {
    case "$2" in H[0-9]*) helprow; return ;; esac
    case "$2" in K[0-9]*)
        local a b
        a="$(harness)"; case "$a" in COMPILE-FAILED|NO-OUTPUT) echo "$a"; return ;; esac
        b="$(x86full)"; case "$b" in COMPILE-FAILED|NO-OUTPUT) echo "$b"; return ;; esac
        a="$(echo "$a $b" | sed 's/clean//g')"; a="$(echo $a)"
        [ -n "$a" ] && echo "$a" || echo "clean"
        return ;;
    esac
    case "$1" in
        boards/begonia/*) wiring ;;
        *) harness ;;
    esac
}

# mutate "<id> [<row>,<row>] text" <file> 'old' 'new' ['old2' 'new2']  -- every
# anchor must match exactly once; the named rows must ALL print FAIL. ${4-...}, not
# ${4:-...}: an explicit '' replacement is a deletion. The optional second pair is
# mutate_phobs.sh's two-edit form, for a MOVE (delete here, insert there) whose span
# cannot be one anchor; tools/check_mutants.py reads both pairs.
mutate() {
    local name="$1" file="$2" old="$3" new="${4-    // MUTANT}" old2="${5-}" new2="${6-}"
    local rows
    rows="$(printf '%s' "$name" | sed -n 's/^[^ ]* \[\([^]]*\)\].*/\1/p' | tr ',' ' ')"
    if [ -z "$rows" ]; then echo "mutate_phrun: '$name' names no [rows]" >&2; exit 2; fi
    restore
    OLD="$old" NEW="$new" OLD2="$old2" NEW2="$new2" python3 - "$file" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import io,os,sys
p=sys.argv[1]; old=os.environ["OLD"]; new=os.environ["NEW"]
old2=os.environ["OLD2"]; new2=os.environ["NEW2"]
s=io.open(p,encoding='utf-8').read()
assert s.count(old)==1, "pattern not unique (%d): %s" % (s.count(old), old)
if old2:
    assert s.count(old2)==1, "second pattern not unique (%d): %s" % (s.count(old2), old2)
s=s.replace(old,new,1)
if old2:
    assert s.count(old2)==1, "second pattern not unique after the first edit (%d): %s" % (s.count(old2), old2)
    s=s.replace(old2,new2,1)
io.open(p,'w',encoding='utf-8').write(s)
PY
    local out; out="$(judge "$file" "${name%% *}")"
    case "$out" in
        clean) echo "  $name: SURVIVED -- the harness still passes every row"; SURV=$((SURV+1)); return ;;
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

# EVERY MUTANT ID ONCE. The tally reads ids, and two mutants under one id (it
# happened twice in Task 6b: P13b, V2) read as one in every report and review.
PHR_DUPS="$(grep -o '^mutate "[^ ]*' "$DIR/tools/mutate_phrun.sh" | sort | uniq -d | tr '\n' ' ')"
if [ -n "$PHR_DUPS" ]; then echo "mutate_phrun: duplicate mutant ids: $PHR_DUPS" >&2; exit 2; fi

echo "=== baseline (must be clean, or every kill below is meaningless) ==="
BASE="$(harness)"
if [ "$BASE" = "clean" ]; then echo "  baseline (tests/arm64_phrun.kr): PASS"
else echo "  baseline (tests/arm64_phrun.kr): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi
BASE="$(wiring)"
if [ "$BASE" = "clean" ]; then echo "  baseline (boards/begonia/begonia.kr + tools/check_phrun_wiring.py): PASS"
else echo "  baseline (begonia wiring): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi
BASE="$(helprow)"
if [ "$BASE" = "clean" ]; then echo "  baseline (test.sh's handset help row): PASS"
else echo "  baseline (handset help row): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi
BASE="$(x86full)"
if [ "$BASE" = "clean" ]; then echo "  baseline (test.sh's full virtio volume row, x86_64): PASS"
else echo "  baseline (full virtio volume row): FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh: catches a stale expectation in minutes.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

if [ -e "$DIR/.git" ]; then
    echo "mutate_phrun: $DIR/.git exists -- the mutation phase runs only in a git-archive scratch copy"
    exit 1
fi
# From here on the tree is edited: snapshot every target and restore on any exit.
for t in $TARGETS; do mkdir -p "$TMP/orig/$(dirname "$t")"; cp "$t" "$TMP/orig/$t"; done
restore() { for t in $TARGETS; do cp "$TMP/orig/$t" "$t"; done; }
trap 'restore; rm -rf "$TMP"' EXIT

echo "=== core/shpath.kr: the /bin rule ==="

# S1: x86_64 appends nothing, so the same word must name the same file on both machines.
mutate "S1 [shp-bare] a .arx is appended" core/shpath.kr '    cstr_append(out, word, cap)
    return 1' '    cstr_append(out, word, cap)
    cstr_append(out, ".arx", cap)
    return 1'

# S2: the prefix is the whole point of the lookup.
mutate "S2 [shp-bare] the /bin/ prefix is dropped" core/shpath.kr '    cstr_copy(out, "/bin/", cap)' '    cstr_copy(out, "", cap)'

# S3: a word with a slash is a PATH, and paths go through `run`.
mutate "S3 [shp-slash] the '/' refusal is gone" core/shpath.kr \
  '    if cstr_find(word, 47) != CSTR_NOTFOUND { return 0 }' \
  '    if 0 != 0 { return 0 }'

# S4: an empty word would look up "/bin/".
mutate "S4 [shp-empty] the empty-word refusal is gone" core/shpath.kr '    if load8(word) == 0 { return 0 }' '    // MUTANT'

# S5: the boundary, not only a way past it.
mutate "S5 [shp-cap] the capacity check is off by one" core/shpath.kr '    if need > cap { return 0 }' '    if need > cap + 1 { return 0 }'

# S6: `..` would be "/bin/..", the root; `.` would be /bin itself.
mutate "S6 [shp-dots] a bare '..' is looked up" core/shpath.kr '    if cstr_eq(word, "..") != 0 { return 0 }' '    // MUTANT'
mutate "S6b [shp-dots] a bare '.' is looked up" core/shpath.kr '    if cstr_eq(word, ".") != 0 { return 0 }' '    // MUTANT'

# R3: a refusal leaves an empty string, never a half-built path.
mutate "R3 [shp-slash] out is not emptied on a refusal" core/shpath.kr '    store8(out, 0)
    if load8(word) == 0 { return 0 }' '    if load8(word) == 0 { return 0 }'

# R8: with cap 0 the caller owns no byte of out, not even the NUL.
mutate "R8 [shp-cap] a zero capacity is written to" core/shpath.kr '    if cap == 0 { return 0 }' '    // MUTANT'

echo "=== core/cwd.kr ==="

# C1: a never-set slot stores 0, which is not an inode.
mutate "C1 [cwd-default-root] a fresh slot's stored 0 is returned as an inode" core/cwd.kr '    if ino == 0 { ino = FS_ROOT_INODE }' '    // MUTANT'

# C2: cd resolves from the slot, not from the root.
mutate "C2 [cwd-cd-dir] cd resolves from the root instead of the slot" core/cwd.kr \
  '    uint64 target = fs_resolve(base, path)' \
  '    uint64 target = fs_resolve(FS_ROOT_INODE, path)'

# C3: cd needs a directory.
mutate "C3 [cwd-cd-file-145] the directory check is gone" core/cwd.kr \
  '    if load64(st) != 2 { return ar_set_err(E_TARGET_NOT_DIR) }' '    // MUTANT'

# C4: the slot must not move before the checks have passed.
mutate "C4 [cwd-cd-file-145] the slot is set before the type check" core/cwd.kr \
  '    if load64(st) != 2 { return ar_set_err(E_TARGET_NOT_DIR) }' \
  '    cwd_ino[slot] = target
    if load64(st) != 2 { return ar_set_err(E_TARGET_NOT_DIR) }'

# C4b: a missing path leaves the slot where it was (here: it is sent to the root).
mutate "C4b [cwd-cd-missing] a failed resolve resets the slot" core/cwd.kr \
  '    if target == 0 { return 0 }' \
  '    if target == 0 { cwd_ino[slot] = 0  return 0 }'

# C5: one cell shared by every slot.
mutate "C5 [cwd-slots-independent] the slot index is ignored on read" core/cwd.kr \
  '    uint64 ino = cwd_ino[slot]' \
  '    uint64 ino = cwd_ino[0]'

# C6: root-to-leaf, not leaf-to-root.
mutate "C6 [cwd-path] the levels are emitted deepest first" core/cwd.kr \
  '    uint64 i = levels
    while i > 0 {
        i = i - 1
        cstr_append(out, "/", CWD_PATH_MAX)
        cstr_append(out, CWD_STAGE + i * 64, CWD_PATH_MAX)
    }' \
  '    uint64 i = 0
    while i < levels {
        cstr_append(out, "/", CWD_PATH_MAX)
        cstr_append(out, CWD_STAGE + i * 64, CWD_PATH_MAX)
        i = i + 1
    }'

# C7: the generation is what makes a stale directory stale.
mutate "C7 [cwd-stale-507,cwd-stale-mount] the generation is ignored" core/cwd.kr \
  '    if cwd_gen[slot] == g { return ino }' \
  '    if 0 == 0 { return ino }'

# C8: a slot at the root is root on every volume.
mutate "C8 [cwd-root-no-stale] a slot at the root is refused whenever the generation differs" core/cwd.kr \
  '    if ino == FS_ROOT_INODE { return ino }' '    // MUTANT'

# C10: a slot number past the table cannot be moved (it would write past the array).
mutate "C10 [cwd-slots-independent] cd accepts a slot past the table" core/cwd.kr \
  '    if slot >= CWD_SLOTS { return ar_set_err(E_SH_CWD_SLOT) }' '    // MUTANT'

# C10b: ... with its own code, not 140 (a usage line the user could fix).
mutate "C10b [cwd-slots-independent] a slot past the table raises 140" core/cwd.kr \
  '    if slot >= CWD_SLOTS { return ar_set_err(E_SH_CWD_SLOT) }' \
  '    if slot >= CWD_SLOTS { return ar_set_err(E_SH_USAGE) }'

# C11: a slot number past the table reads as the root.
mutate "C11 [cwd-slots-independent] cwd_of reads a slot past the table" core/cwd.kr \
  '    if slot >= CWD_SLOTS { return FS_ROOT_INODE }' '    // MUTANT'

# C12: the first hop failing is DRIFT: "/" would be printed over a non-root inode.
mutate "C12 [cwd-path] a failed first hop is reported as truncation" core/cwd.kr \
  '        if levels == 0 { return ar_set_err(E_SH_CWD_DRIFT) }' \
  '        if levels == 0 { return ar_set_err(E_SH_CWD_TRUNCATED) }'

# C13: some levels named, then the walk stops: TRUNCATED, a real but incomplete prefix.
mutate "C13 [cwd-path] an incomplete prefix is reported as drift" core/cwd.kr \
  '        return ar_set_err(E_SH_CWD_TRUNCATED)
    }' \
  '        return ar_set_err(E_SH_CWD_DRIFT)
    }'

# R1: the 32-level cap is what keeps the walk inside CWD_STAGE.
mutate "R1 [cwd-path-depth-142] the 32-level cap is gone" core/cwd.kr '        if levels >= 32 { break }' '    // MUTANT'

# R1b: ... and it is exactly 32: a cap that stops at 31 refuses a legal 32-level path.
mutate "R1b [cwd-path-depth-142] the cap stops at 31 levels" core/cwd.kr '        if levels >= 32 { break }' '        if levels >= 31 { break }'

# R2: every refusal leaves an EMPTY string, so a caller that prints it prints nothing.
mutate "R2 [cwd-path] out is not emptied up front" core/cwd.kr '    store8(out, 0)
    uint64 cur = cwd_of(slot)' '    uint64 cur = cwd_of(slot)'

# R4/R5: a stale directory is refused by cd and pwd, not only by the bare query.
mutate "R4 [cwd-stale-mount] cd ignores a stale directory" core/cwd.kr '    if base == 0 { return 0 }' '    // MUTANT'
mutate "R5 [cwd-stale-mount] pwd ignores a stale directory" core/cwd.kr '    if cur == 0 { return 0 }' '    // MUTANT'

# R6: the root has no levels and prints "/".
mutate "R6 [cwd-path] the root prints nothing" core/cwd.kr '    if levels == 0 {
        cstr_copy(out, "/", CWD_PATH_MAX)
        return 1
    }' '    if levels == 0 {
        return 1
    }'

# R7: a parent that does not hold the child stops the walk.
mutate "R7 [cwd-path] a missing dirent does not stop the walk" core/cwd.kr '        if found == 0 { break }' '    // MUTANT'

# C14: the slot own directory is what a relative load resolves against.
mutate "C14 [load-relative] cwd_of returns the root for a current slot" core/cwd.kr \
  '    if cwd_gen[slot] == g { return ino }' \
  '    if cwd_gen[slot] == g { return FS_ROOT_INODE }'

# C16: a stale slot is reset, so the refusal happens once.
mutate "C16 [cwd-stale-507] the stale slot is not reset" core/cwd.kr \
  '    cwd_ino[slot] = 0
    return ar_set_err(E_SH_CWD_STALE)' \
  '    return ar_set_err(E_SH_CWD_STALE)'

# C17: the generation is adopted, so the next command works from the root.
mutate "C17 [cwd-stale-507] the generation is not adopted" core/cwd.kr '    cwd_gen[slot] = g' '    // MUTANT'

echo "=== core/arfs.kr: the mount generation ==="

# G1: fs_mkfs moves the generation on the line that clears fs_ready.
mutate "G1 [cwd-stale-507] fs_mkfs stops bumping the generation" core/arfs.kr \
  '    fs_ready = 0
    fs_mount_gen = fs_mount_gen + 1
    fs_bufs_init()
    // Block counts' \
  '    fs_ready = 0
    fs_bufs_init()
    // Block counts'

# G2: so does fs_mount.
mutate "G2 [cwd-stale-mount,cwd-root-no-stale] fs_mount stops bumping the generation" core/arfs.kr \
  'fn fs_mount() -> uint64 {
    fs_ready = 0
    fs_mount_gen = fs_mount_gen + 1
' \
  'fn fs_mount() -> uint64 {
    fs_ready = 0
'

# G3: an fs_mkfs refused as unconfirmed never touched the volume (review M9).
mutate "G3 [cwd-stale-507] an unconfirmed fs_mkfs refusal still bumps the generation" core/arfs.kr \
  '    if bd_is_scratch() == 0 {
        if confirmed == 0 { return ar_set_err(E_FS_MKFS_UNCONFIRMED) }
    }
    fs_ready = 0
    fs_mount_gen = fs_mount_gen + 1
' \
  '    fs_mount_gen = fs_mount_gen + 1
    if bd_is_scratch() == 0 {
        if confirmed == 0 { return ar_set_err(E_FS_MKFS_UNCONFIRMED) }
    }
    fs_ready = 0
'

echo "=== core/arx.kr: arx_load's buffer (506) ==="

# A1: begonia's alloc returns 0 when no block fits; the loader must refuse, not read
# the file into address 0.
mutate "A1 [load-no-buffer-506] the buf == 0 check is gone" core/arx.kr \
  '    if buf == 0 { return ar_set_err(E_ARX_NO_BUFFER) }' '    // MUTANT'

# A2: the read buffer is given back on a good load (the short-read dealloc, one line
# above, keeps no row: nothing reaches a short read, and this branch did not change it).
mutate "A2 [load-buffer-freed] the success-path dealloc is gone" core/arx.kr \
  '    uint64 e = arx_load_image(buf, len)
    dealloc(buf)' \
  '    uint64 e = arx_load_image(buf, len)'

# A3: a module offered as a program is refused with 283.
mutate "A3 [load-module-283] the module/program agreement check is gone" core/arx.kr \
  '    if is_mod != arx_want_module {' '    if 0 != 0 {'

echo "=== core/cwd.kr: cwd_rmdir (508) ==="

# D1: the rmdir must actually happen.
mutate "D1 [rmdir-empty-ok,rmdir-nonempty-92] fs_rmdir is not called" core/cwd.kr \
  '    return fs_rmdir(home, path, home)' '    return 1'

# D2: fs_rmdir's refusals must reach the caller.
mutate "D2 [rmdir-nonempty-92,rmdir-own-cwd-91,rmdir-file-145] fs_rmdir's result is dropped" core/cwd.kr \
  '    return fs_rmdir(home, path, home)' '    fs_rmdir(home, path, home)
    return 1'

# D3: the root is 91, not 508 (the root is an ancestor of every slot's directory).
mutate "D3 [rmdir-root-91] the root test is gone" core/cwd.kr \
  '    if victim == FS_ROOT_INODE { return ar_set_err(E_IS_ANCESTOR) }' '    // MUTANT'

# D4: the caller's own directory is fs_rmdir's to refuse, with the CALLER's cwd.
mutate "D4 [rmdir-own-cwd-91] fs_rmdir is given the root as the caller's directory" core/cwd.kr \
  '    return fs_rmdir(home, path, home)' '    return fs_rmdir(home, path, FS_ROOT_INODE)'

# D5: no other-session check at all.
mutate "D5 [rmdir-other-cwd-508,rmdir-other-ancestor-508] the other-slot check is skipped" core/cwd.kr \
  '        if s != slot {' '        if 0 != 0 {'

# D6: every other slot, not just the first.
mutate "D6 [rmdir-other-cwd-508] the loop stops before slot 2" core/cwd.kr \
  '    while s < CWD_SLOTS {
        if s != slot {' '    while s < 2 {
        if s != slot {'

# D7: an ANCESTOR of another session's directory, not only that directory itself.
mutate "D7 [rmdir-other-ancestor-508] equality instead of fs_is_ancestor" core/cwd.kr \
  '            if fs_is_ancestor(cwd_peek(s), victim) != 0 {' \
  '            if cwd_peek(s) == victim {'

# D8: a stale session is asked, not reset or blamed.
mutate "D8 [rmdir-other-stale-ok] a stale session is read with cwd_of (resets it, raises 507)" core/cwd.kr \
  '            if fs_is_ancestor(cwd_peek(s), victim) != 0 {' \
  '            if fs_is_ancestor(cwd_of(s), victim) != 0 {'

# D9: the path is the CALLER's, relative to its own directory.
mutate "D9 [rmdir-file-145,rmdir-other-cwd-508] the path is resolved from the root" core/cwd.kr \
  '    uint64 victim = fs_resolve(home, path)' '    uint64 victim = fs_resolve(FS_ROOT_INODE, path)'

# D10: the caller's own slot is not "another session".
mutate "D10 [rmdir-own-cwd-91] the caller's own slot is checked as another session" core/cwd.kr \
  '        if s != slot {' '        if 1 != 0 {'

# D11: the board names the holding session.
mutate "D11 [rmdir-other-cwd-508] the holding slot is not recorded" core/cwd.kr \
  '                cwd_rmdir_holder = s' '    // MUTANT'

# D12: a walk that could not prove anything keeps ITS code.
mutate "D12 [rmdir-other-ancestor-508] the walk's own code is turned into 508" core/cwd.kr \
  '                if ar_errno() != 0 { return 0 }' '    // MUTANT'

# D13: a stale caller is refused (507), not run from the root.
mutate "D13 [rmdir-other-stale-ok] a stale caller is not refused" core/cwd.kr \
  '    if home == 0 { return 0 }' '    // MUTANT'

# D14: a path that does not resolve keeps ArFS's code (60): fs_rmdir alone would answer
# 87 for "nope/." (it refuses a "." leaf before resolving).
mutate "D14 [rmdir-file-145] an unresolved path is not refused here" core/cwd.kr \
  '    if victim == 0 { return 0 }' '    // MUTANT'

# D15: a slot past the table is never read (it would read the neighbouring statics).
mutate "D15 [rmdir-other-stale-ok] cwd_peek reads a slot past the table" core/cwd.kr \
  '    if slot < CWD_SLOTS { ino = cwd_ino[slot] }' '    ino = cwd_ino[slot]'

# L1-L3: the frees the rows count (a leaked block or inode must be seen).
mutate "L1 [rmdir-empty-ok] fs_rmdir does not free the directory's blocks" core/arfs.kr \
  '    if dir_free_blocks(target) == 0 { return 0 }
    if inode_free(target) == 0 { return 0 }
    u8[128] pino_arr' '    if inode_free(target) == 0 { return 0 }
    u8[128] pino_arr'
mutate "L2 [rmdir-empty-ok] fs_rmdir does not free the directory's inode" core/arfs.kr \
  '    if dir_free_blocks(target) == 0 { return 0 }
    if inode_free(target) == 0 { return 0 }
    u8[128] pino_arr' '    if dir_free_blocks(target) == 0 { return 0 }
    u8[128] pino_arr'
mutate "L3 [save-full-unlinks] fs_unlink does not free the file's inode" core/arfs.kr \
  '    if fs_truncate_i(target) == 0 { return 0 }
    if inode_free(target) == 0 { return 0 }' '    if fs_truncate_i(target) == 0 { return 0 }'

echo "=== core/fsave.kr ==="

# V1: every chunk comes from the right place in the buffer.
mutate "V1 [save-new-ok] the source is not advanced past the first chunk" core/fsave.kr \
  '        uint64 n = fs_write(ino, off, buf + off, chunk)' '        uint64 n = fs_write(ino, off, buf, chunk)'

# V2: the watchdog is petted every MiB, not every chunk.
mutate "V2 [save-new-ok] the tick is called on every chunk" core/fsave.kr \
  '            if (off & FSV_TICK_MASK) == 0 { call_ptr(tick) }' '            if 0 == 0 { call_ptr(tick) }'

# V3: never replace: the old file may be the only copy.
mutate "V3 [save-exists-64] an existing file is unlinked first (the replace design)" core/fsave.kr \
  '    uint64 ino = fs_create(base, path)' '    fs_unlink(base, path)
    uint64 ino = fs_create(base, path)'

# V4: nothing is created but the file (no parents).
mutate "V4 [save-noparent] a missing parent is created" core/fsave.kr \
  '    uint64 ino = fs_create(base, path)' '    fs_mkdir(base, "/nodir")
    uint64 ino = fs_create(base, path)'

# V5: a failed write leaves nothing behind.
mutate "V5 [save-full-unlinks] the partial file is kept" core/fsave.kr \
  '            if fs_unlink(base, path) == 0 { fsv_partial = 1 }
            return ar_set_err(code)' '            return ar_set_err(code)'

# V6: the write's code, latched before the unlink clears it.
mutate "V6 [save-full-unlinks] the code is read after the unlink" core/fsave.kr \
  '            uint64 code = ar_errno()
            if fs_unlink(base, path) == 0 { fsv_partial = 1 }
            return ar_set_err(code)' '            if fs_unlink(base, path) == 0 { fsv_partial = 1 }
            uint64 code = ar_errno()
            return ar_set_err(code)'

# V8: the flag that tells the board a partial file remains is raised only when the
# cleanup unlink failed (its positive case has no QEMU row: the injector is one-shot).
mutate "V8 [save-full-unlinks] a clean cleanup is reported as a leftover file" core/fsave.kr \
  '            if fs_unlink(base, path) == 0 { fsv_partial = 1 }' '            fs_unlink(base, path)
            fsv_partial = 1'

# V7: open-or-create would write into an existing file or a directory.
mutate "V7 [save-exists-64,save-dir-64] an existing name is reused instead of refused" core/fsave.kr \
  '    uint64 ino = fs_create(base, path)
    if ino == 0 { return 0 }' '    uint64 ino = fs_resolve(base, path)
    if ino == 0 { ino = fs_create(base, path) }
    if ino == 0 { return 0 }'

echo "=== boards/begonia/begonia.kr: one launch path (Task 3, judged by wiring()) ==="

# P1: a second launch inside beg_run_blob is a launch phone-observe's rows (now in
# beg_launch) never see.
mutate "P1 [r1] beg_run_blob inlines a second arx_run_payload" boards/begonia/begonia.kr \
'    if entry == 0 { return 0 }
    return beg_launch(entry, name)' '    if entry == 0 { return 0 }
    arx_run_payload(entry, svc_table_ptr())
    return beg_launch(entry, name)'

# P1b-P1e (Task 3 review M1): beg_launch's own body, R1b. The watchdog policy is
# the part nothing else pinned: off for a local run, re-armed after it.
mutate "P1b [r1b] beg_launch no longer disables the watchdog for a local run" boards/begonia/begonia.kr \
'    begonia_wdt_disable()
    // TIMED HERE RATHER THAN OVER THE CABLE.' '    // TIMED HERE RATHER THAN OVER THE CABLE.'
mutate "P1c [r1b] beg_launch no longer re-arms the watchdog after a local run" boards/begonia/begonia.kr \
'    beg_run_disarm()
    begonia_wdt_arm(31)
    return beg_run_report(rc, t0, t1)' '    beg_run_disarm()
    return beg_run_report(rc, t0, t1)'
mutate "P1d [r1b] the re-arm moved ahead of the local run" boards/begonia/begonia.kr \
'    beg_run_disarm()
    begonia_wdt_arm(31)
    return beg_run_report(rc, t0, t1)' '    beg_run_disarm()
    return beg_run_report(rc, t0, t1)' \
'    uint64 rc = arx_run_payload(entry, svc_table_ptr())
' '    begonia_wdt_arm(31)
    uint64 rc = arx_run_payload(entry, svc_table_ptr())
'
mutate "P1e [r1b] the running line changes its text" boards/begonia/begonia.kr \
'fn beg_launch(uint64 entry, uint64 name) -> uint64 {
    beg_sh_line("running...")' 'fn beg_launch(uint64 entry, uint64 name) -> uint64 {
    beg_sh_line("running")'

# P2: a command that launches past beg_launch gets no flush, no liveness clock, no
# arena peak and no watchdog policy (spec P2 names beg_cmd_run, which Task 5 adds;
# runup is the blob caller that exists now).
mutate "P2 [r2] runup calls arx_run_payload directly" boards/begonia/begonia.kr \
'        beg_run_blob(beg_upload_base(), "upload", rest)' '        uint64 ue = beg_stage_blob(beg_upload_base(), "upload", rest, 0)
        if ue != 0 { arx_run_payload(ue, svc_table_ptr()) }'

# P2b: R2's remote half -- a second runon launch outside beg_launch.
mutate "P2b [r2] runup calls beg_run_remote directly" boards/begonia/begonia.kr \
'        beg_run_blob(beg_upload_base(), "upload", rest)' '        uint64 ue = beg_stage_blob(beg_upload_base(), "upload", rest, 0)
        if ue != 0 { beg_run_remote(1, ue, svc_table_ptr()) }'

# P2c: R2's beg_launch-holds-one half, with the board total kept at 3: a second
# local launch in beg_launch, one of bat load's taken away (a move, so two edits).
mutate "P2c [r2] beg_launch launches twice, bat load once" boards/begonia/begonia.kr \
'    uint64 rc = arx_run_payload(entry, svc_table_ptr())
' '    uint64 rc = arx_run_payload(entry, svc_table_ptr())
    rc = arx_run_payload(entry, svc_table_ptr())
' \
'                    lrc = arx_run_payload(lentry, svc_table_ptr())
                    beg_tx_drain()' '                    lrc = 0
                    beg_tx_drain()'

# P2d (Task 3 review M2): R2's a64_el0_run count -- a second direct EL0 entry.
mutate "P2d [r2] spin enters a64_el0_run a second time" boards/begonia/begonia.kr \
'        uint64 sprc = a64_el0_run(spp, svc_stack_top(), 0)
' '        uint64 sprc = a64_el0_run(spp, svc_stack_top(), 0)
        sprc = a64_el0_run(spp, svc_stack_top(), 0)
'

# P10: the command line set before prog_init (spec R10's mutant).
mutate "P10 [r10] svc_set_cmdline moved above beg_arena_claim in beg_load_file" boards/begonia/begonia.kr \
'fn beg_load_file(uint64 base, uint64 path, uint64 progname, uint64 args, uint64 cmd) -> uint64 {
    if beg_arena_claim() == 0 {
        beg_sh_err("prog", "cannot launch programs, error", ar_errno())
        return 0
    }
    svc_set_progname(progname)
    svc_set_cmdline(args)' 'fn beg_load_file(uint64 base, uint64 path, uint64 progname, uint64 args, uint64 cmd) -> uint64 {
    svc_set_cmdline(args)
    if beg_arena_claim() == 0 {
        beg_sh_err("prog", "cannot launch programs, error", ar_errno())
        return 0
    }
    svc_set_progname(progname)'

# P10b: R10's exact half, with the order intact -- the load-failure line no longer
# names the caller's command.
mutate "P10b [r10] the load-failure line ignores cmd" boards/begonia/begonia.kr \
'        beg_sh_err(cmd, "load failed, error", ar_errno())' '        beg_sh_err("prog", "load failed, error", ar_errno())'

# P11: the blob paths print "prog", as before the split.
mutate "P11 [r11] beg_stage_blob passes run as the command" boards/begonia/begonia.kr \
'    return beg_load_file(FS_ROOT_INODE, BEG_PROG_NAME, name, args, "prog")' '    return beg_load_file(FS_ROOT_INODE, BEG_PROG_NAME, name, args, "run")'

echo "=== core/blockdev.kr: every flush failure is counted (Task 4 review M5) ==="
mutate "FC1 [flush-failure-counted] a failed flush is not counted" core/blockdev.kr \
'    if ok == 0 { bd_flush_fails = bd_flush_fails + 1 }' '    if ok == 0 { }'
mutate "FC2 [flush-failure-counted] successes are counted instead" core/blockdev.kr \
'    if ok == 0 { bd_flush_fails = bd_flush_fails + 1 }' '    if ok != 0 { bd_flush_fails = bd_flush_fails + 1 }'

echo "=== core/arfs.kr: a short write keeps its code through fs_write's flushes (Task 4 re-review R-I2) ==="
mutate "K1 [write-full-keeps-code,x86-full-volume] fs_write does not restore the short count's code" core/arfs.kr \
'    if keep != 0 { ar_set_err(keep) }
' ''

echo "=== boards/begonia/begonia.kr: the working directory (Task 4) ==="

# R8, one per command: the base goes back to the root, so the command acts on a
# file the operator did not name once a cd has happened.
mutate "P8a [r8] ls lists the root by default" boards/begonia/begonia.kr \
'    uint64 dir = base
' '    uint64 dir = FS_ROOT_INODE
'
mutate "P8a2 [r8] ls resolves its path from the root" boards/begonia/begonia.kr \
'        dir = fs_resolve(base, path)' '        dir = fs_resolve(FS_ROOT_INODE, path)'
mutate "P8b [r8] cat resolves from the root" boards/begonia/begonia.kr \
'    uint64 ino = fs_resolve(base, path)' '    uint64 ino = fs_resolve(FS_ROOT_INODE, path)'
mutate "P8c [r8] sum resolves from the root" boards/begonia/begonia.kr \
'        uint64 sino = fs_resolve(base, rest)' '        uint64 sino = fs_resolve(FS_ROOT_INODE, rest)'
mutate "P8d [r8] rm deletes from the root" boards/begonia/begonia.kr \
'    if fs_unlink(base, path) == 0 {' '    if fs_unlink(FS_ROOT_INODE, path) == 0 {'
mutate "P8e [r8] put creates in the root" boards/begonia/begonia.kr \
'        uint64 ino = fs_create(base, rest)' '        uint64 ino = fs_create(FS_ROOT_INODE, rest)'
mutate "P8f [r8] insmod loads from the root" boards/begonia/begonia.kr \
'        uint64 mi = mod_load(base, rest)' '        uint64 mi = mod_load(FS_ROOT_INODE, rest)'
mutate "P8g [r8] mkdir makes it under the root" boards/begonia/begonia.kr \
'    if fs_mkdir(base, path) == 0 {' '    if fs_mkdir(FS_ROOT_INODE, path) == 0 {'
mutate "P8h [r8] cd moves the other slot, not this session's" boards/begonia/begonia.kr \
'    if cwd_cd(beg_cwd_slot, path) == 0 {' '    if cwd_cd(BEG_CWD_OTHER, path) == 0 {'
# P8i (review I2): the 96-byte name copy back -- a path cut at 95 bytes, its tail
# written into the file as content.
mutate "P8i [r8] put copies its name into u8[96] again" boards/begonia/begonia.kr \
'        uint64 body = cstr_split_word(rest)
        shq_unquote(body)' '        u8[96] nm
        cstr_copy(nm, rest, 96)
        uint64 body = cstr_split_word(rest)
        shq_unquote(body)'
# P8j (N-2): cwd_path has no capacity; a smaller buffer is overrun silently.
mutate "P8j [r8] pwd's buffer shrinks to u8[256]" boards/begonia/begonia.kr \
'    u8[CWD_PATH_MAX] pb' '    u8[256] pb'
# R8's gate, refusal and order conjuncts.
mutate "P8n [r8] cat lost its mount gate" boards/begonia/begonia.kr \
'    if beg_fs_gate("cat") == 0 { return }
' ''
# I1 (Task 4 review): the 507 STOP, in every fall-back shape, without spelling
# FS_ROOT_INODE -- `rm notes.txt` typed in /work after a remount must not delete
# /notes.txt.
mutate "P8o [r8] rm falls back to inode 1 on a stale directory" boards/begonia/begonia.kr \
'    uint64 base = beg_cwd_or_say("rm")
    if base == 0 { return }' '    uint64 base = beg_cwd_or_say("rm")
    if base == 0 { base = 1 }'
mutate "P8q [r8] put falls back to inode 1 on a stale directory" boards/begonia/begonia.kr \
'        uint64 base = beg_cwd_or_say("put")
        if base == 0 { return 0 }' '        uint64 base = beg_cwd_or_say("put")
        if base == 0 { base = 1 }'
mutate "P8r [r8] rm runs on with base 0 (an empty stop)" boards/begonia/begonia.kr \
'    uint64 base = beg_cwd_or_say("rm")
    if base == 0 { return }' '    uint64 base = beg_cwd_or_say("rm")
    if base == 0 { }'
mutate "P8s [r8] put prints and continues past a 0 base" boards/begonia/begonia.kr \
'        uint64 base = beg_cwd_or_say("put")
        if base == 0 { return 0 }' '        uint64 base = beg_cwd_or_say("put")
        if base == 0 { beg_sh_nl() }'
mutate "P8u [r8] rm stops, then reassigns base anyway" boards/begonia/begonia.kr \
'    uint64 base = beg_cwd_or_say("rm")
    if base == 0 { return }' '    uint64 base = beg_cwd_or_say("rm")
    if base == 0 { return }
    base = 1'
# M3: the usage line before the base, so a typo never spends the one-time 507.
mutate "P8t [r8] sum reads the directory before its usage line" boards/begonia/begonia.kr \
'        if load8(rest) == 0 { beg_sh_usage("sum <path>")  return 0 }
        uint64 base = beg_cwd_or_say("sum")
        if base == 0 { return 0 }' '        uint64 base = beg_cwd_or_say("sum")
        if base == 0 { return 0 }
        if load8(rest) == 0 { beg_sh_usage("sum <path>")  return 0 }'
# M6: a failed open keeps ArFS's code.
mutate "P8v [r8] rm says no such file and drops the code" boards/begonia/begonia.kr \
'        beg_sh_fail("rm", "cannot open it", ar_errno())' '        beg_sh_line("rm: no such file")'
mutate "P8p [r8] mkdir reads the directory before its gate" boards/begonia/begonia.kr \
'    if beg_fs_gate("mkdir") == 0 { return }
    if load8(path) == 0 { beg_sh_usage("mkdir <path>")  return }
    uint64 base = beg_cwd_or_say("mkdir")
    if base == 0 { return }' '    uint64 base = beg_cwd_or_say("mkdir")
    if base == 0 { return }
    if beg_fs_gate("mkdir") == 0 { return }
    if load8(path) == 0 { beg_sh_usage("mkdir <path>")  return }'
# R8b (review M1): a slot read past beg_cwd skips the 507 stop.
mutate "P8w [r8b] a new reader takes cwd_of directly" boards/begonia/begonia.kr \
'fn beg_sh_mkdir(uint64 path) {' 'fn beg_cwd_direct() -> uint64 { return fs_resolve(cwd_of(beg_cwd_slot), "x") }
fn beg_sh_mkdir(uint64 path) {'
mutate "P8x [r8b] a reader peeks at a slot" boards/begonia/begonia.kr \
'fn beg_sh_mkdir(uint64 path) {' 'fn beg_cwd_peeked() -> uint64 { return cwd_peek(1) }
fn beg_sh_mkdir(uint64 path) {'
# R8b (review M4): a root site MOVED between functions, the total kept at 53.
mutate "P8z [r8b] a root site moves from the journal into beg_cwd_or_say" boards/begonia/begonia.kr \
'    uint64 jino = fs_resolve(FS_ROOT_INODE, jname)' '    uint64 jino = fs_resolve(1, jname)' \
'    if base != 0 { return base }
    beg_sh_fail(cmd, "", ar_errno())' '    if base == FS_ROOT_INODE { return base }
    if base != 0 { return base }
    beg_sh_fail(cmd, "", ar_errno())'
# R8 pwd-buffer (review M7): a buffer declared elsewhere with the same name.
mutate "P8y [r8] a second cwd_path caller with no buffer of its own" boards/begonia/begonia.kr \
'fn beg_sh_mkdir(uint64 path) {' 'fn beg_pwd_into(uint64 pb) { cwd_path(beg_cwd_slot, pb) }
fn beg_sh_mkdir(uint64 path) {'

# Re-review R-I1: the fall-back inside the helper -- every command would print
# "it is / now" and run from /.
mutate "X12 [r8] beg_cwd_or_say returns 1 after the 507 sentence" boards/begonia/begonia.kr \
'    beg_sh_fail(cmd, "", ar_errno())
    return 0' '    beg_sh_fail(cmd, "", ar_errno())
    return 1'
# Re-review R-M2: rm's unlink failure keeps its text and is journalled.
mutate "P8n2 [r8] rm's unlink failure is printed bare again" boards/begonia/begonia.kr \
'        beg_sh_fail("rm", "could not delete it", ar_errno())' '        beg_sh_dec("rm: could not delete it, error", ar_errno())'

# R8f (M5): the four board-level flushes, checked, and ArFS's discarded ones seen.
mutate "F1 [r8f] rm does not flush" boards/begonia/begonia.kr \
'    if beg_sh_flush("rm", f0) == 0 { return }
' ''
mutate "F2 [r8f] mkdir does not flush" boards/begonia/begonia.kr \
'    beg_sh_flush("mkdir", f0)
' ''
mutate "F3 [r8f] rmdir does not flush" boards/begonia/begonia.kr \
'    beg_sh_flush("rmdir", f0)
' ''
mutate "F4 [r8f] put does not flush" boards/begonia/begonia.kr \
'        if beg_sh_flush("put", f0) == 0 { return 0 }
' ''
mutate "F5 [r8f] rm says deleted over a failed flush" boards/begonia/begonia.kr \
'    if beg_sh_flush("rm", f0) == 0 { return }' '    beg_sh_flush("rm", f0)'
mutate "F6 [r8f] rm takes its flush count after the unlink" boards/begonia/begonia.kr \
'    uint64 f0 = bd_flush_fails_v()
    if fs_unlink(base, path) == 0 {' '    if fs_unlink(base, path) == 0 {' \
'    if beg_sh_flush("rm", f0) == 0 { return }' '    uint64 f0 = bd_flush_fails_v()
    if beg_sh_flush("rm", f0) == 0 { return }'
mutate "F7 [r8f] beg_sh_flush ignores the flushes ArFS discarded" boards/begonia/begonia.kr \
'    if bd_flush_fails_v() != f0 {
        ar_set_err(E_BD_FLUSH)' '    if 0 != 0 {
        ar_set_err(E_BD_FLUSH)'
mutate "F8 [r8f] beg_sh_flush ignores its own flush result" boards/begonia/begonia.kr \
'    if bd_flush() == 0 { beg_sh_fail(cmd, "flush failed", ar_errno())  return 0 }' '    bd_flush()'
# Re-review R-M1: f0 re-read after the write (the reviewer's R8f-b).
mutate "F9 [r8f] rm re-reads its flush count just before the flush" boards/begonia/begonia.kr \
'    if beg_sh_flush("rm", f0) == 0 { return }' '    f0 = bd_flush_fails_v()
    if beg_sh_flush("rm", f0) == 0 { return }'

# R8b: the machine's own files stay at the root.
mutate "P8k [r8b] a fixed root site stops naming FS_ROOT_INODE (the count drifts)" boards/begonia/begonia.kr \
'    uint64 jino = fs_resolve(FS_ROOT_INODE, jname)' '    uint64 jino = fs_resolve(1, jname)'
mutate "P8l [r8b] wifi save writes net.cfg in the session's directory" boards/begonia/begonia.kr \
'        uint64 cino = fs_create(FS_ROOT_INODE, wifi_cfg_name())' '        uint64 cino = fs_create(beg_cwd_or_say("wifi"), wifi_cfg_name())'
mutate "P8m [r8b] cd reads the directory past beg_cwd_or_say" boards/begonia/begonia.kr \
'    if beg_fs_gate("cd") == 0 { return }
' '    if beg_fs_gate("cd") == 0 { return }
    if beg_cwd() == 0 { return }
'

# R9 (review I2): nothing but enter/leave writes the slot.
mutate "P9f [r9] pwd switches to the panel's slot" boards/begonia/begonia.kr \
'    if beg_fs_gate("pwd") == 0 { return }
' '    if beg_fs_gate("pwd") == 0 { return }
    beg_cwd_slot = 0
'
mutate "P9g [r9] an ARSH command runs in the cable session's slot" boards/begonia/begonia.kr \
'    beg_mute = 1
    beg_sh_exec(cp, ev)' '    beg_mute = 1
    beg_cwd_slot = 1
    beg_sh_exec(cp, ev)'

# R9: the slot follows the session.
mutate "P9 [r9] beg_sess_leave leaves the session's slot selected" boards/begonia/begonia.kr \
'    beg_cwd_slot = BEG_CWD_OTHER
}' '}'
mutate "P9b [r9] the report list gains a cd" boards/begonia/begonia.kr \
'    if i == 5 { return "net ip" }' '    if i == 5 { return "cd /" }'
mutate "P9c [r9] beg_sess_enter does not select the session's slot" boards/begonia/begonia.kr \
'    beg_sh_cur = sess
    beg_cwd_slot = sess
' '    beg_sh_cur = sess
'
mutate "P9d [r9] beg_cwd reads slot 0 for everyone" boards/begonia/begonia.kr \
'fn beg_cwd() -> uint64 { return cwd_of(beg_cwd_slot) }' 'fn beg_cwd() -> uint64 { return cwd_of(0) }'
mutate "P9e [r9] wifi auto gains a cd step" boards/begonia/begonia.kr \
'        beg_sh_exec("net dhcp", ev)' '        beg_sh_exec("cd /", ev)
        beg_sh_exec("net dhcp", ev)'

# R15: the usage helper.
mutate "U5 [r15] the usage line prints the constant 140" boards/begonia/begonia.kr \
'    beg_usb_str(" (E")
    beg_usb_dec(ar_errno())' '    beg_usb_str(" (E")
    beg_usb_dec(140)'
mutate "U6 [r15] the usage line is not journalled" boards/begonia/begonia.kr \
'    jr_event(JR_ERR, ucmd, ar_errno(), form)
' ''
mutate "U7 [r15] 140 is raised after the line is printed" boards/begonia/begonia.kr \
'fn beg_sh_usage(uint64 form) {
    ar_set_err(E_SH_USAGE)
    beg_usb_str("usage: ")' 'fn beg_sh_usage(uint64 form) {
    beg_usb_str("usage: ")' \
'    beg_usb_str(")")
    beg_sh_nl()
    u8[16] ucmd_arr' '    beg_usb_str(")")
    beg_sh_nl()
    ar_set_err(E_SH_USAGE)
    u8[16] ucmd_arr'

# R20: rmdir sees all three sessions only through cwd_rmdir.
mutate "W8 [r20] rmdir calls fs_rmdir with one directory" boards/begonia/begonia.kr \
'    if cwd_rmdir(beg_cwd_slot, path) == 0 {' '    if fs_rmdir(cwd_of(beg_cwd_slot), path, cwd_of(beg_cwd_slot)) == 0 {'
mutate "W8c [r20] the 508 refusal names the cable session for the panel" boards/begonia/begonia.kr \
'            if cwd_rmdir_holder_v() == BEG_SH_PANEL { who = "the panel session" }' '            if cwd_rmdir_holder_v() == BEG_SH_USB { who = "the panel session" }'
mutate "W8b [r20] rmdir checks as the other slot" boards/begonia/begonia.kr \
'    if cwd_rmdir(beg_cwd_slot, path) == 0 {' '    if cwd_rmdir(BEG_CWD_OTHER, path) == 0 {'

# H1, H2: test.sh's handset help row turns red when a new command loses its line.
mutate "H1 [begonia-help] pwd's help line deleted" boards/begonia/begonia.kr \
'    beg_sh_line("  pwd           print the directory this session is in")
' ''
mutate "H2 [begonia-help] rmdir's help line deleted" boards/begonia/begonia.kr \
'    beg_sh_line("  rmdir <path>  remove an empty directory no session is in")
' ''

echo "=== core/shpath.kr: run's liveness label (Task 5) ==="
mutate "SL1 [shp-label-basename] the label keeps the whole path" core/shpath.kr \
'        if load8(path + i) == 47 { start = i + 1 }' '        if load8(path + i) == 47 { start = 0 }'
mutate "SL2 [shp-label-cap] one byte past max" core/shpath.kr \
'    while n < max {' '    while n <= max {'
mutate "SL3 [shp-label-basename] cut at the FIRST slash" core/shpath.kr \
'        if load8(path + i) == 47 { start = i + 1 }' '        if load8(path + i) == 47 { if start == 0 { start = i + 1 } }'

echo "=== boards/begonia/begonia.kr: run <path> [args] (Task 5) ==="
# R3: the file is loaded in place, the stop stops, the launch is the shared one.
mutate "P3 [r3] run stages its file like a blob" boards/begonia/begonia.kr \
'    uint64 entry = beg_load_file(base, args, args, progargs, "run")' '    uint64 entry = beg_stage_blob(beg_upload_base(), args, progargs, 0)'
mutate "P3b [r3] run falls back to / on a stale directory" boards/begonia/begonia.kr \
'    uint64 base = beg_cwd_or_say("run")
    if base == 0 { return }' '    uint64 base = beg_cwd_or_say("run")
    if base == 0 { base = 1 }'
mutate "P3c [r3] run reads the directory before its usage line" boards/begonia/begonia.kr \
'    if load8(args) == 0 { beg_sh_usage("run <path> [args]")  return }
    uint64 base = beg_cwd_or_say("run")
    if base == 0 { return }' '    uint64 base = beg_cwd_or_say("run")
    if base == 0 { return }
    if load8(args) == 0 { beg_sh_usage("run <path> [args]")  return }'
mutate "P3d [r3] run launches after a failed load" boards/begonia/begonia.kr \
'    if entry == 0 { return }
    beg_run_label(args)' '    beg_run_label(args)'
mutate "P3e [r3] run strips the program's quotes" boards/begonia/begonia.kr \
'    uint64 progargs = cstr_split_word(args)
    uint64 entry = beg_load_file(' '    uint64 progargs = cstr_split_word(args)
    shq_unquote(progargs)
    uint64 entry = beg_load_file('
mutate "P3f [r3] the dispatcher sends run somewhere else" boards/begonia/begonia.kr \
'    if cstr_eq(p, "run") != 0 { beg_cmd_run(rest)  return 0 }' '    if cstr_eq(p, "run") != 0 { beg_run_blob(beg_upload_base(), "upload", rest)  return 0 }'
# R4: the mount gate first, raising 141.
mutate "P4 [r4] run lost its mount gate" boards/begonia/begonia.kr \
'    if beg_fs_gate("run") == 0 { return }
' ''
mutate "P4b [r4] beg_fs_gate raises the usage code" boards/begonia/begonia.kr \
'    ar_set_err(E_SH_NOT_MOUNTED)
    u8[64] lb' '    ar_set_err(E_SH_USAGE)
    u8[64] lb'
# R12: the label the interrupt reads.
mutate "P12 [r12] run labels the launch with svc_progname()" boards/begonia/begonia.kr \
'    beg_run_label(args)
    beg_launch(entry, BEG_RUN_LABEL)' '    beg_run_label(args)
    beg_launch(entry, svc_progname())'
mutate "P12b [r12] the label copies 64 bytes into u8[64] (no room for the NUL)" boards/begonia/begonia.kr \
'fn beg_run_label(uint64 path) { shp_label(path, BEG_RUN_LABEL, 56) }' 'fn beg_run_label(uint64 path) { shp_label(path, BEG_RUN_LABEL, 64) }'
mutate "P12c [r12] the label buffer shrinks to u8[32]" boards/begonia/begonia.kr \
'static u8[64] BEG_RUN_LABEL' 'static u8[32] BEG_RUN_LABEL'
# Task 5 review M1 (the reviewer's X6): a second writer with a 200-byte cap.
mutate "P12d [r12] another function copies 200 bytes into the label" boards/begonia/begonia.kr \
'fn beg_cmd_run(uint64 args) {' 'fn beg_label_other(uint64 p) { cstr_copy(BEG_RUN_LABEL, p, 200) }
fn beg_cmd_run(uint64 args) {'
# R13: test.sh's help row cannot see run's line.
mutate "P13 [r13] run's help line deleted" boards/begonia/begonia.kr \
'    beg_sh_line("  run <path> [args]  run an ARX program from the volume")
' ''
mutate "P13b [r13] runon's help line no longer names run" boards/begonia/begonia.kr \
'run krc/kr/runup/run on that core' 'run krc/runup on that core'

echo "=== boards/begonia/begonia.kr: the /bin lookup (Task 6) ==="
# R5: run is relative, the lookup is rooted.
mutate "P5 [r5] the /bin lookup resolves from the session's directory" boards/begonia/begonia.kr \
'    if fs_resolve(FS_ROOT_INODE, pb) == 0 { return 0 }' '    if fs_resolve(beg_cwd(), pb) == 0 { return 0 }'
mutate "P5b [r5] run loads from the root" boards/begonia/begonia.kr \
'    uint64 entry = beg_load_file(base, args, args, progargs, "run")' '    uint64 entry = beg_load_file(FS_ROOT_INODE, args, args, progargs, "run")'
# R6: built-ins win (P6 compiles; only the placement is wrong).
mutate "P6 [r6] the fallback moves above krc" boards/begonia/begonia.kr \
'    if beg_sh_try_bin(p, rest) != 0 { return 0 }
' '' \
'    if cstr_eq(p, "krc") != 0 { beg_run_blob(' '    if beg_sh_try_bin(p, rest) != 0 { return 0 }
    if cstr_eq(p, "krc") != 0 { beg_run_blob('
mutate "P6b [r6] a handled word still prints unknown:" boards/begonia/begonia.kr \
'    if beg_sh_try_bin(p, rest) != 0 { return 0 }' '    beg_sh_try_bin(p, rest)'
# R7: the lookup's own body, and its help line.
# R6b (Task 6 review I1): no form of a built-in reaches the /bin lookup.
mutate "Q1 [r6b] report's catch-all deleted" boards/begonia/begonia.kr \
'    if cstr_eq(p, "report") != 0 { beg_sh_usage("report save <ip> <port> <host-key-hex>|now")  return 0 }
' ''
mutate "Q2 [r6b] arsh's catch-all deleted" boards/begonia/begonia.kr \
'    if cstr_eq(p, "arsh") != 0 { beg_sh_usage("arsh allow <64-hex client public key>")  return 0 }
' ''
mutate "Q3 [r6b] a new word with only a subcommand guard" boards/begonia/begonia.kr \
'    if beg_sh_try_bin(p, rest) != 0 { return 0 }' '    if cstr_eq(p, "zzsub") != 0 && cstr_eq(rest, "go") != 0 { return 0 }
    if beg_sh_try_bin(p, rest) != 0 { return 0 }'
mutate "Q4 [r6b] net's flag guard depends on the argument" boards/begonia/begonia.kr \
'    if cstr_eq(p, "net") != 0 { isnet = 1 }' '    if cstr_eq(p, "net") != 0 && load8(rest) != 0 { isnet = 1 }'
mutate "Q5 [r6b] diag's guard no longer returns" boards/begonia/begonia.kr \
'    if cstr_eq(p, "diag") != 0 { return 1 }' '    if cstr_eq(p, "diag") != 0 { beg_sh_nl() }'
mutate "P7 [r7] the lookup does not check fs_ready" boards/begonia/begonia.kr \
'    if fs_ready == 0 { return 0 }
    u8[320] pb' '    u8[320] pb'
mutate "P7b [r7] the lookup appends .arx" boards/begonia/begonia.kr \
'    if shp_bin_path(cmd, pb, 320) == 0 { return 0 }' '    if shp_bin_path(cmd, pb, 320) == 0 { return 0 }
    cstr_append(pb, ".arx", 320)'
mutate "P7c [r7] the lookup launches after a failed load" boards/begonia/begonia.kr \
'    if entry != 0 {
        beg_run_label(cmd)' '    if 1 != 0 {
        beg_run_label(cmd)'
mutate "P7d [r7] the /bin help line deleted" boards/begonia/begonia.kr \
'    beg_sh_line("  <word> [args]  runs /bin/<word> if no command has that name")
' ''

echo "=== the arena claim's core half (Task 6b, QEMU) ==="
mutate "Z1 [claim-resets-heap,arena-reinit-after-overwrite] arena_heap_reset leaves the overwritten header" core/arena.kr \
'    store64(arena_heap_lo(), ar_arena_len - AR_STACK_BYTES - 16)
    store64(arena_heap_lo() + 8, 0)
    arena_ready = 1
    arena_peak = 0' '    arena_ready = 1
    arena_peak = 0'
mutate "Z1b [claim-resets-heap] arena_heap_reset keeps the peak" core/arena.kr \
'    arena_ready = 1
    arena_peak = 0
}' '    arena_ready = 1
}'
mutate "PM1 [arena-live-matches-walk] arena_heap_reset keeps the running in-use count" core/arena.kr \
'    arena_trace_put(5, 0, 0)
    arena_used = 0
' '    arena_trace_put(5, 0, 0)
'
mutate "PM2 [arena-live-matches-walk] a free never uncounts its block" core/arena.kr \
'            if sz <= arena_used { arena_used = arena_used - sz } else { arena_used = 0  arena_peak_inexact = 1 }' \
'            if sz <= arena_used { } else { arena_used = 0  arena_peak_inexact = 1 }'
mutate "PM3 [arena-live-matches-walk] arena_reclaim never counts its check" core/arena.kr \
'    arena_live_checks = arena_live_checks + 1
' ''
mutate "PM4 [arena-forged-free] arena_hdr_plausible accepts every header" core/arena.kr \
'fn arena_hdr_plausible(uint64 h, uint64 sz) -> uint64 {
    if sz == 0 { return 0 }' 'fn arena_hdr_plausible(uint64 h, uint64 sz) -> uint64 {
    return 1
    if sz == 0 { return 0 }'
mutate "PM5 [arena-forged-free] the uncount wraps instead of saturating" core/arena.kr \
'            if sz <= arena_used { arena_used = arena_used - sz } else { arena_used = 0  arena_peak_inexact = 1 }' \
'            arena_used = arena_used - sz'
mutate "PM6 [arena-forged-free] the multiple-of-16 check is dropped" core/arena.kr \
'    if (sz & 15) != 0 { return 0 }
' ''
mutate "PM7 [arena-forged-free] the range check is dropped" core/arena.kr \
'    if sz > arena_heap_hi() - h - 16 { return 0 }
' ''
mutate "PM8 [arena-forged-free] a refused uncount does not mark the peak inexact" core/arena.kr \
'        } else {
            arena_peak_inexact = 1
        }' '        }'
mutate "PM9 [arena-forged-free] the saturating subtract does not mark the peak inexact" core/arena.kr \
'else { arena_used = 0  arena_peak_inexact = 1 }' 'else { arena_used = 0 }'
mutate "PM10 [arena-forged-free] arena_heap_reset keeps the inexact flag" core/arena.kr \
'    arena_used = 0
    arena_peak_inexact = 0
' '    arena_used = 0
'
mutate "PM11 [arena-forged-free] an exit-time disagreement does not mark the peak inexact" core/arena.kr \
'    if before != arena_used { arena_live_mismatch = arena_live_mismatch + 1  arena_peak_inexact = 1 }' \
'    if before != arena_used { arena_live_mismatch = arena_live_mismatch + 1 }'
mutate "Z2 [claim-forgets-kernel-blocks] svc_arena_forget keeps the program name" core/arxsvc.kr \
'    svc_progname_buf = 0
    ring3_thunk_blk = 0
}' '    ring3_thunk_blk = 0
}'
mutate "Z3 [claim-forgets-kernel-blocks,arena-reinit-after-overwrite] a64_el0_thunk_forget forgets nothing" arch/arm64/a64_svc.kr \
'fn a64_el0_thunk_forget() { a64_el0_thunk_addr = 0 }' 'fn a64_el0_thunk_forget() { }'

echo "=== core/arx.kr: a module load never walks the arena (Task 6b review I1) ==="
mutate "MD1 [insmod-before-launch,insmod-leaves-upload] the arena pre-check runs for modules again" core/arx.kr \
'    if arx_want_module == 0 {
        if need > arena_largest_free() { return ar_set_err(E_ARX_NO_HEAP) }
    }' '    if need > arena_largest_free() { return ar_set_err(E_ARX_NO_HEAP) }'

echo "=== boards/begonia/begonia.kr: every launch claims the arena; save (Task 6b) ==="
# R16b (review M1): the reviewer's V2 -- a launcher that loads and launches with no
# claim -- and a direct arx_load_image.
mutate "Y2 [r16b] a new launcher loads and launches without a claim" boards/begonia/begonia.kr \
'fn beg_sh_save(uint64 path) {' 'fn beg_launch_noclaim(uint64 p) -> uint64 {
    uint64 e = arx_load(FS_ROOT_INODE, p)
    if e == 0 { return 0 }
    return beg_launch(e, "x")
}
fn beg_sh_save(uint64 path) {'
mutate "Y2b [r16b] a direct arx_load_image on the board" boards/begonia/begonia.kr \
'fn beg_sh_save(uint64 path) {' 'fn beg_load_image_direct(uint64 b, uint64 n) -> uint64 { return arx_load_image(b, n) }
fn beg_sh_save(uint64 path) {' 
# R16: one way into the arena.
mutate "W1 [r16] spin calls beg_prog_init directly" boards/begonia/begonia.kr \
'        if beg_arena_claim() == 0 {
            beg_sh_dec("cannot launch programs, error", ar_errno())' '        if beg_prog_init() == 0 {
            beg_sh_dec("cannot launch programs, error", ar_errno())'
# R17: direction 1 first, and all of it.
mutate "W2 [r17] the arena is touched before the upload is invalidated" boards/begonia/begonia.kr \
'    beg_upload_invalidate()
    if beg_prog_init() == 0 { return 0 }' '    if beg_prog_init() == 0 { return 0 }
    beg_upload_invalidate()'
mutate "W3 [r17] the upload length survives the claim" boards/begonia/begonia.kr \
'    beg_stl_clear()
    fg_st[7] = 0
    store64(beg_upload_base(), 0)' '    beg_stl_clear()
    store64(beg_upload_base(), 0)'
# R18: the copy precedes the arena.
mutate "W4 [r18] beg_stage_blob claims the arena before its copy again" boards/begonia/begonia.kr \
'    cstr_copy(BEG_PROG_NAME, name, 56)
    cstr_append(BEG_PROG_NAME, ".arx", 64)' '    if beg_arena_claim() == 0 { return 0 }
    cstr_copy(BEG_PROG_NAME, name, 56)
    cstr_append(BEG_PROG_NAME, ".arx", 64)'
# R19: save.
mutate "W5 [r19] save does not check for an empty upload" boards/begonia/begonia.kr \
'    uint64 len = beg_upload_len()
    if len == 0 {' '    uint64 len = beg_upload_len()
    if 0 != 0 {'
mutate "W6 [r19] save does not check the UFS write latch" boards/begonia/begonia.kr \
'        if bdufs_writable() == 0 {
            ar_set_err(E_BD_UFS_LOCKED)' '        if 0 != 0 {
            ar_set_err(E_BD_UFS_LOCKED)'
mutate "W7 [r19] save unlinks an existing file first (the replace design)" boards/begonia/begonia.kr \
'    uint64 n = fsv_save(base, path, beg_upload_base() + 8, len, fn_addr("beg_save_tick"))' '    fs_unlink(base, path)
    uint64 n = fsv_save(base, path, beg_upload_base() + 8, len, fn_addr("beg_save_tick"))'
mutate "W15 [r19] save passes no watchdog tick" boards/begonia/begonia.kr \
'beg_upload_base() + 8, len, fn_addr("beg_save_tick"))' 'beg_upload_base() + 8, len, 0)'
mutate "W16 [r19] nothing uploaded raises the usage code" boards/begonia/begonia.kr \
'        ar_set_err(E_UPLOAD_EMPTY)' '        ar_set_err(E_SH_USAGE)'
mutate "F10 [r8f] save does not flush" boards/begonia/begonia.kr \
'    if beg_sh_flush("save", f0) == 0 { return }
' ''
mutate "P13c [r13] save's help line deleted" boards/begonia/begonia.kr \
'    beg_sh_line("  save <path>   write the uploaded file to the volume (never overwrites)")
' ''
# R23: the claim, exactly.
mutate "W11 [r23] the claim does not reset the heap" boards/begonia/begonia.kr \
'    arena_heap_reset()
    svc_arena_forget()' '    svc_arena_forget()'
mutate "W12 [r23] the claim keeps the EL0 thunk" boards/begonia/begonia.kr \
'    a64_el0_thunk_forget()
    arx_forget_prot()
    return 1' '    arx_forget_prot()
    return 1'
mutate "W13 [r23] the resets run before beg_prog_init" boards/begonia/begonia.kr \
'    if beg_prog_init() == 0 { return 0 }
    arena_heap_reset()
    svc_arena_forget()
    a64_el0_thunk_forget()
    arx_forget_prot()' '    arena_heap_reset()
    svc_arena_forget()
    a64_el0_thunk_forget()
    arx_forget_prot()
    if beg_prog_init() == 0 { return 0 }'
mutate "W14 [r23] the claim keeps a stale image base (rev 4 N1)" boards/begonia/begonia.kr \
'    a64_el0_thunk_forget()
    arx_forget_prot()
    return 1' '    a64_el0_thunk_forget()
    return 1'

echo "=== boards/begonia/begonia.kr: every usage line through beg_sh_usage (Task 6c) ==="
mutate "U1 [r14] a site goes back to a bare usage: line" boards/begonia/begonia.kr \
'beg_sh_usage("health [hold]")' 'beg_sh_line("usage: health [hold]")'
mutate "U2 [r14] a bare syntax line is printed again" boards/begonia/begonia.kr \
'beg_sh_usage("md <hex-addr> [count]")  return 0' 'beg_sh_usage("md <hex-addr> [count]")  beg_sh_line("md <hex-addr>")  return 0'
mutate "U3 [r14] a form names a command that does not exist" boards/begonia/begonia.kr \
'beg_sh_usage("md <hex-addr> [count]")' 'beg_sh_usage("mdd <hex-addr> [count]")'
mutate "U4 [r14] one usage call more than declared (drift)" boards/begonia/begonia.kr \
'beg_sh_usage("md <hex-addr> [count]")  return 0' 'beg_sh_usage("md <hex-addr> [count]")  beg_sh_usage("md <hex-addr> [count]")  return 0'
# Review M1: a real command's form in the wrong place, and a correction reverted.
mutate "U8 [r14] mdi prints md's usage form" boards/begonia/begonia.kr \
'beg_sh_usage("mdi <hex-addr> [count]")' 'beg_sh_usage("md <hex-addr> [count]")'
mutate "U9 [r14] netload's form reverts to the old, wrong syntax" boards/begonia/begonia.kr \
'beg_sh_usage("netload <ip> [port] [path]")' 'beg_sh_usage("netload <ip> <port> <path>")'
mutate "W10 [r22] bl's hint after a successful query raises 140" boards/begonia/begonia.kr \
'            beg_sh_line("  set it: bl <0-100>")' '            beg_sh_usage("bl <0-100>")'
mutate "W10b [r22] bare cpufreq's hint raises 140" boards/begonia/begonia.kr \
'            beg_sh_line("  set it: cpufreq <mhz> [big] [volt]")' '            beg_sh_usage("cpufreq <mhz> [big] [volt]")'


echo "=== boards/begonia/begonia.kr: the ten subcommand guards (Task 6d) ==="
# W9a-W9j: a guard goes back to "<sub> " (the bare word reaches the catch-all again).
# Each anchor carries the body's test line too: fw has its own beg_cmd_is(rest, "cmd").
mutate "W9a [r21] btif raw is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "raw") != 0 {
            uint64 rp = cstr_split_word(rest)
            if load8(rp) == 0 { beg_sh_usage("btif raw <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' '        if cstr_starts_with(rest, "raw ") != 0 {
            uint64 rp = cstr_split_word(rest)
            if load8(rp) == 0 { beg_sh_usage("btif raw <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
'
mutate "W9b [r21] btif cmdc is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "cmdc") != 0 {
            uint64 qp = cstr_split_word(rest)
            if load8(qp) == 0 { beg_sh_usage("btif cmdc <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' '        if cstr_starts_with(rest, "cmdc ") != 0 {
            uint64 qp = cstr_split_word(rest)
            if load8(qp) == 0 { beg_sh_usage("btif cmdc <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
'
mutate "W9c [r21] btif cmd is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "cmd") != 0 {
            uint64 cp = cstr_split_word(rest)
            if load8(cp) == 0 { beg_sh_usage("btif cmd <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' '        if cstr_starts_with(rest, "cmd ") != 0 {
            uint64 cp = cstr_split_word(rest)
            if load8(cp) == 0 { beg_sh_usage("btif cmd <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
'
mutate "W9d [r21] btif wcmd is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "wcmd") != 0 {
            uint64 wp = cstr_split_word(rest)
            if load8(wp) == 0 { beg_sh_usage("btif wcmd <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' '        if cstr_starts_with(rest, "wcmd ") != 0 {
            uint64 wp = cstr_split_word(rest)
            if load8(wp) == 0 { beg_sh_usage("btif wcmd <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
'
mutate "W9e [r21] btif stp2 is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "stp2") != 0 {
            uint64 sp = cstr_split_word(rest)
            if load8(sp) == 0 { beg_sh_usage("btif stp2 <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' '        if cstr_starts_with(rest, "stp2 ") != 0 {
            uint64 sp = cstr_split_word(rest)
            if load8(sp) == 0 { beg_sh_usage("btif stp2 <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
'
mutate "W9f [r21] net txserve is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "txserve") != 0 {
            uint64 sa = cstr_skip_spaces(cstr_split_word(rest))
            if load8(sa) == 0 { beg_sh_usage("net txserve <port> <bytes>")  return 0 }
' '        if cstr_starts_with(rest, "txserve ") != 0 {
            uint64 sa = cstr_skip_spaces(cstr_split_word(rest))
            if load8(sa) == 0 { beg_sh_usage("net txserve <port> <bytes>")  return 0 }
'
mutate "W9g [r21] net txsend is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "txsend") != 0 {
            uint64 ta = cstr_skip_spaces(cstr_split_word(rest))
            if load8(ta) == 0 { beg_sh_usage("net txsend <a.b.c.d> <port> <bytes>")  return 0 }
' '        if cstr_starts_with(rest, "txsend ") != 0 {
            uint64 ta = cstr_skip_spaces(cstr_split_word(rest))
            if load8(ta) == 0 { beg_sh_usage("net txsend <a.b.c.d> <port> <bytes>")  return 0 }
'
mutate "W9h [r21] net sink is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "sink") != 0 {
            uint64 ka = cstr_skip_spaces(cstr_split_word(rest))
            if load8(ka) == 0 { beg_sh_usage("net sink <a.b.c.d> <port> </path>")  return 0 }
' '        if cstr_starts_with(rest, "sink ") != 0 {
            uint64 ka = cstr_skip_spaces(cstr_split_word(rest))
            if load8(ka) == 0 { beg_sh_usage("net sink <a.b.c.d> <port> </path>")  return 0 }
'
mutate "W9i [r21] net arsh is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "arsh") != 0 {
            uint64 aargs = cstr_skip_spaces(cstr_split_word(rest))
            if load8(aargs) == 0 { beg_sh_usage("net arsh <ip> <port> <host-key-hex> <command>")  return 0 }
' '        if cstr_starts_with(rest, "arsh ") != 0 {
            uint64 aargs = cstr_skip_spaces(cstr_split_word(rest))
            if load8(aargs) == 0 { beg_sh_usage("net arsh <ip> <port> <host-key-hex> <command>")  return 0 }
'
mutate "W9j [r21] net resolve is guarded by its old word-plus-space prefix again" boards/begonia/begonia.kr \
'        if beg_cmd_is(rest, "resolve") != 0 {
            uint64 rn = cstr_skip_spaces(cstr_split_word(rest))
            if load8(rn) == 0 { beg_sh_usage("net resolve <name>")  return 0 }
' '        if cstr_starts_with(rest, "resolve ") != 0 {
            uint64 rn = cstr_skip_spaces(cstr_split_word(rest))
            if load8(rn) == 0 { beg_sh_usage("net resolve <name>")  return 0 }
'
# W9k-W9t: the first-statement empty-argument test is deleted.
mutate "W9k [r21] btif raw loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(rp) == 0 { beg_sh_usage("btif raw <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "W9l [r21] btif cmdc loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(qp) == 0 { beg_sh_usage("btif cmdc <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "W9m [r21] btif cmd loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(cp) == 0 { beg_sh_usage("btif cmd <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "W9n [r21] btif wcmd loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(wp) == 0 { beg_sh_usage("btif wcmd <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' ''
mutate "W9o [r21] btif stp2 loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(sp) == 0 { beg_sh_usage("btif stp2 <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' ''
mutate "W9p [r21] net txserve loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(sa) == 0 { beg_sh_usage("net txserve <port> <bytes>")  return 0 }
' ''
mutate "W9q [r21] net txsend loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(ta) == 0 { beg_sh_usage("net txsend <a.b.c.d> <port> <bytes>")  return 0 }
' ''
mutate "W9r [r21] net sink loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(ka) == 0 { beg_sh_usage("net sink <a.b.c.d> <port> </path>")  return 0 }
' ''
mutate "W9s [r21] net arsh loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(aargs) == 0 { beg_sh_usage("net arsh <ip> <port> <host-key-hex> <command>")  return 0 }
' ''
mutate "W9t [r21] net resolve loses its empty-argument test" boards/begonia/begonia.kr \
'            if load8(rn) == 0 { beg_sh_usage("net resolve <name>")  return 0 }
' ''
mutate "W9u [r21b] the boot WiFi join runs a guarded subcommand" boards/begonia/begonia.kr \
'        beg_sh_exec("btif func 3", ev)' '        beg_sh_exec("btif cmd 3", ev)'
# Beyond W9u: the order (arsh) and the argument pointer (txsend), and the
# other two fixed-command sources R21b reads.
mutate "W9v [r21] net arsh checks the carrier before its empty-argument test" boards/begonia/begonia.kr \
'            if load8(aargs) == 0 { beg_sh_usage("net arsh <ip> <port> <host-key-hex> <command>")  return 0 }
            if link_rx_ready() == 0 {
                beg_sh_line("the carrier is not up -- `net if` says which one it is")
                return 0
            }
' '            if link_rx_ready() == 0 {
                beg_sh_line("the carrier is not up -- `net if` says which one it is")
                return 0
            }
            if load8(aargs) == 0 { beg_sh_usage("net arsh <ip> <port> <host-key-hex> <command>")  return 0 }
'
mutate "W9w [r21] net txsend takes its arguments at rest + 7 again" boards/begonia/begonia.kr \
'            uint64 ta = cstr_skip_spaces(cstr_split_word(rest))' '            uint64 ta = rest + 7'
mutate "W9x [r21b] the report runs a guarded subcommand" boards/begonia/begonia.kr \
'    if i == 5 { return "net ip" }' '    if i == 5 { return "net resolve x" }'
mutate "W9y [r21b] the netboot poll runs a guarded subcommand" boards/begonia/begonia.kr \
'fn BEG_NETBOOT_CMD() -> uint64 { return "wifi auto" }' 'fn BEG_NETBOOT_CMD() -> uint64 { return "btif raw 01" }'

echo "=== core/shpath.kr: shp_hex_byte (Task 6d review M2) ==="
mutate "HX1 [shp-hex-byte-bad] the old parse: stop at the first non-hex, mask to a byte" core/shpath.kr \
'fn shp_hex_byte(uint64 tok) -> uint64 {
' 'fn shp_hex_byte(uint64 tok) -> uint64 {
    if tok != 0 { return cstr_parse_hex(tok, 0) & 0xFF }
'
mutate "HX2 [shp-hex-byte-bad] a non-hex character ends the token instead of refusing it" core/shpath.kr \
'        if d == 16 { return 256 }' '        if d == 16 { break }'
mutate "HX3 [shp-hex-byte-bad] a value above 0xFF is accepted" core/shpath.kr \
'        if v > 255 { return 256 }' '    // MUTANT'
mutate "HX4 [shp-hex-byte-bad] a token with no digit (empty, bare 0x) is accepted" core/shpath.kr \
'    if nd == 0 { return 256 }' '    // MUTANT'
mutate "HX5 [shp-hex-byte-ok] the 0x prefix is not honoured" core/shpath.kr \
'        if c1 == 120 { i = 2 }' '    // MUTANT'
mutate "HX6 [shp-hex-byte-ok] upper-case digits are refused" core/shpath.kr \
'            if c <= 70 { d = c - 55 }' '            if c <= 70 { d = 16 }'

echo "=== boards/begonia/begonia.kr: btif refuses what is not a byte (Task 6d review M1, M2) ==="
mutate "HB1 [r21c,r14] btif raw sends a non-byte token again" boards/begonia/begonia.kr \
'                if rnb > 255 { beg_sh_usage("btif raw <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "HB2 [r21c,r14] btif cmdc sends a non-byte token again" boards/begonia/begonia.kr \
'                if qnb > 255 { beg_sh_usage("btif cmdc <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "HB3 [r21c,r14] btif cmd sends a non-byte token again" boards/begonia/begonia.kr \
'                if cnb > 255 { beg_sh_usage("btif cmd <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "HB4 [r21c,r14] btif wcmd sends a non-byte token again" boards/begonia/begonia.kr \
'                if wnb > 255 { beg_sh_usage("btif wcmd <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' ''
mutate "HB5 [r21c,r14] btif stp2 sends a non-byte token again" boards/begonia/begonia.kr \
'                if snb > 255 { beg_sh_usage("btif stp2 <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' ''
mutate "HB6 [r21c,r14] btif raw drops tokens past the cap again" boards/begonia/begonia.kr \
'            if load8(rp) != 0 { beg_sh_usage("btif raw <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "HB7 [r21c,r14] btif cmdc drops tokens past the cap again" boards/begonia/begonia.kr \
'            if load8(qp) != 0 { beg_sh_usage("btif cmdc <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "HB8 [r21c,r14] btif cmd drops tokens past the cap again" boards/begonia/begonia.kr \
'            if load8(cp) != 0 { beg_sh_usage("btif cmd <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
' ''
mutate "HB9 [r21c,r14] btif wcmd drops tokens past the cap again" boards/begonia/begonia.kr \
'            if load8(wp) != 0 { beg_sh_usage("btif wcmd <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' ''
mutate "HB10 [r21c,r14] btif stp2 drops tokens past the cap again" boards/begonia/begonia.kr \
'            if load8(sp) != 0 { beg_sh_usage("btif stp2 <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' ''
mutate "HB11 [r21c] btif cmd parses with cstr_parse_hex again" boards/begonia/begonia.kr \
'                uint64 cnb = shp_hex_byte(cp)' '                uint64 cnb = cstr_parse_hex(cp, 0) & 0xFF'
mutate "HB12 [r21c,r14] the dead count block is back in btif wcmd" boards/begonia/begonia.kr \
'            if load8(wp) != 0 { beg_sh_usage("btif wcmd <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
' '            if load8(wp) != 0 { beg_sh_usage("btif wcmd <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
            if wn == 0 { beg_sh_usage("btif wcmd <hex byte>...")  return 0 }
'
mutate "HB13 [r21c] btif stp2 stores the byte before refusing it" boards/begonia/begonia.kr \
'                if snb > 255 { beg_sh_usage("btif stp2 <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
                store8(WMT_CMD + sn, snb)
' '                store8(WMT_CMD + sn, snb)
                if snb > 255 { beg_sh_usage("btif stp2 <hex byte>...")  beg_sh_line("  1 to 64 bytes")  return 0 }
'
mutate "HB14 [r21c] btif raw starts the hardware before the past-the-cap refusal" boards/begonia/begonia.kr \
'            if load8(rp) != 0 { beg_sh_usage("btif raw <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
            btif_hw_init()
' '            btif_hw_init()
            if load8(rp) != 0 { beg_sh_usage("btif raw <hex byte>...")  beg_sh_line("  1 to 24 bytes")  return 0 }
'
echo "=== killed $KILLED, survived $SURV ==="
[ "$SURV" -eq 0 ]
