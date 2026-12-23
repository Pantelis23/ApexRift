#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for core/fsck.kr (the planner, the writer, the report lines, the left-over codes) and
# for fs_mkfs in core/arfs.kr (its /lost+found step L1-L4 and its commit point FW/FC/SB/ZB/FP), judged
# by tools/check_fsck.sh on the host; A1-A2 by its --arm64 build under qemu-aarch64; T7 (MUTATE_QEMU=1)
# by test.sh's arfs-integrity rows; T8 (MUTATE_QEMU=1 too) by the FMT_UNF source row of that section,
# over the three format prompts in kernel.kr and boards/begonia/begonia.kr.
#
# THE MUTATION PHASE RUNS ONLY FROM A SCRATCH COPY of the tree (git archive HEAD | tar -x, then the
# task's files over it). restore() is `cp orig $F`: run in the worktree it would eat an uncommitted
# edit, so it refuses while $DIR/.git exists. MUTATE_BASELINE_ONLY=1 (hardtest.sh section 4, run from
# the checkout itself) stops after the baseline, before that refusal and before anything is
# snapshotted: it reads the tree and writes nothing in it.
#
# TASK 6 ROWS WITH NO MUTANT OF THEIR OWN, and why (every other Task 6 row has one, pinned to it):
#   - fix-crash-every-write-*: "at every k ... mounts again". fsck fix writes inode-table, directory,
#     index and bitmap blocks and never block 0, and fs_mount reads only block 0's geometry and the
#     bitmap, so no fsck mutant short of one that writes block 0 can redden it. Kept as the guard for
#     the day a repair does.
#   - fix-crash-every-write-*: "the damaged image is built", "version 2, with /lost+found as the mode
#     says" and the four "it carries ..." rows pin the harness's own damage (exact counts per code), so
#     any classification mutant moves them (mutant 7, a slash allowed, makes NAME_BAD 0); "the uncrashed
#     fix returns 0 ..." is reddened by W1 and W2 (their first red row); "step 4 placed /o ..." by R
#     (nothing is reconnected).
#   - The -old and -lfalt crash variants, the -v1 and -journalled mkfs-has-lostfound variants and the
#     -journalled mkfs sweeps are the same rows over another layout or placement: the mutants pinned
#     to the first variant change code every variant runs.
#   - Injector and layout preconditions: "the injected failure fired", "the root block names
#     lost+found only when the failure came after dir_add", "the layout of the boundary devices ...",
#     "the counting format succeeds ...", "each of the M injected write failures fired", "each of the
#     R injected read failures fired ...", "the counting format succeeds and writes its superblock
#     between its last two flushes", and the flush-before-commit row "block 0 is still blank ..."
#     (FP1 reddens it too, after its pinned row), and the after-commit "the new volume mounts, with
#     /lost+found at inode 2" (an outcome of the flush order, not of a branch: no fs_mkfs mutant short
#     of not writing the superblock, which SB1/SB2/ZB already cover, can make it fail while the row
#     before it passes; it pins the 550 meaning, "mounts"). They prove the TEST hit the point it claims (D,
#     the inert crash injector, reddens the crash-sweep ones).
#   - mkfs-fail-every-write "the first write ... leaves the old volume whole": reddened by Z0 too (the
#     ignored failure goes on to destroy the old volume); Z0 is pinned to the row before it.
#   - lf_rows "fsck_run(CHECK) is 0" is reddened by LF and L3 after their pinned rows; "dry run" by
#     mutant 11 (a CHECK that writes), which reddens every dry row.
#   - The arm64 row `mkfs-lostfound` (tests/arm64_svcprog.kr, test-arm64.sh) is outside this host
#     campaign: L1 applied to a scratch copy turns it FAIL (Task 6 round 1 report).
#
# A kill is a harness ROW that went red. A mutant that does not compile, or only crashes or stops the
# program early (no row named), proves nothing about the rows and is counted as a survivor.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
echo "=== baseline ==="
OUT="$(bash tools/check_fsck.sh)" || { echo "  baseline: FAIL"; echo "$OUT"; exit 1; }
echo "  baseline: PASS"
# BASELINE-ONLY MODE, for hardtest.sh: before the scratch refusal, and before any snapshot.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0
if [ -e "$DIR/.git" ]; then
    echo "mutate_fsck: $DIR/.git exists -- the mutation phase runs only in a git-archive scratch copy"
    exit 2
fi
F="$DIR/core/fsck.kr"
A="$DIR/core/arfs.kr"
H="$DIR/tests/fsck_host.kr"
ORIG="$(mktemp -d)"; cp "$F" "$ORIG/kr"; cp "$A" "$ORIG/arfs"; cp "$H" "$ORIG/host"
restore() { cp "$ORIG/kr" "$F"; cp "$ORIG/arfs" "$A"; cp "$ORIG/host" "$H"; }
TGT="$F"        # the file mutate() patches: core/fsck.kr unless a block below says otherwise
FJUDGE=""       # "--arm64" for the A mutants: check_fsck.sh builds the harness for arm64, runs it under qemu-aarch64
trap 'restore; rm -rf "$ORIG"' EXIT
KILLED=0; SURV=0
# mutate "name" 'regex' 'replacement' [count] [pin] ['regex2' 'replacement2' ...]: a regex patch of
# $TGT that must match exactly `count` times, then each further pair, which must match exactly once
# (a mutant that MOVES code: delete it here, insert it there). With `pin`, the kill counts only when
# a row that pin names went red (the full output is kept, not just the first 20 FAIL lines):
#   a scenario name        any row of that scenario;
#   "scenario: row text"   that row, by the start of its text.
# So a mutant is pinned to the row meant to see it, not to whichever row of the scenario fails first.
mutate() {
    local name="$1" old="$2" new="$3" count="${4:-1}" want="${5:-}" out keep
    if [ -n "$FJUDGE" ] && [ "${A64_OK:-0}" != 1 ]; then echo "  $name: SKIPPED (no static qemu-aarch64; not counted)"; return; fi
    restore
    OLD="$old" NEW="$new" COUNT="$count" python3 - "$TGT" "${@:6}" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import os, re, sys
p = sys.argv[1]; s = open(p, encoding='utf-8').read()
new, n = re.subn(os.environ["OLD"], lambda m: os.environ["NEW"], s)
assert n == int(os.environ["COUNT"]), "matches %d times" % n
more = sys.argv[2:]
assert len(more) % 2 == 0, "an odd number of further patterns"
for i in range(0, len(more), 2):
    o2, n2 = more[i], more[i + 1]
    new, k = re.subn(o2, lambda m: n2, new)
    assert k == 1, "further pattern %d matches %d times" % (i // 2 + 2, k)
open(p, 'w', encoding='utf-8').write(new)
PY
    keep="$ORIG/out"; rm -f "$keep"
    out="$(FSCK_KEEP_OUT="$keep" bash tools/check_fsck.sh $FJUDGE 2>&1)"
    if printf '%s\n' "$out" | grep -q 'does not compile'; then
        echo "  $name: BROKEN, it does not compile ($(printf '%s\n' "$out" | tail -1 | cut -c1-80))"; SURV=$((SURV+1))
    elif [ -n "$want" ]; then
        local pat="$want: " hit
        case "$want" in *": "*) pat="$want" ;; esac
        hit="$([ -f "$keep" ] && PAT="$pat" awk 'BEGIN { p = ENVIRON["PAT"] } substr($0, 1, 8) == "  FAIL: " && index(substr($0, 9), p) == 1 { print substr($0, 9, 110); exit }' "$keep")"
        if [ -n "$hit" ]; then
            echo "  $name: killed by $want ($hit)"; KILLED=$((KILLED+1))
        else echo "  $name: NOT KILLED BY $want ($(printf '%s\n' "$out" | tail -1 | cut -c1-100))"; SURV=$((SURV+1)); fi
    elif printf '%s\n' "$out" | grep -qE '^  FAIL: [a-z0-9-]+: '; then
        echo "  $name: killed ($(printf '%s\n' "$out" | grep -m1 -E '^  FAIL: ' | cut -c9-110))"; KILLED=$((KILLED+1))
    else echo "  $name: SURVIVED OR UNJUDGED ($(printf '%s\n' "$out" | tail -1 | cut -c1-100))"; SURV=$((SURV+1)); fi
}
mutate "1 the type check is > 3, not > 2" 'if t > 2 \{ fk_why' 'if t > 3 { fk_why'
mutate "2 the largest size is 4096 bigger" 'in_size\(slot\) > FILE_MAX_BYTES \{' 'in_size(slot) > FILE_MAX_BYTES + 4096 {'
mutate "3 inode 0 is not skipped" 'if n != 0 \{ ' 'if n != 99999 { '
mutate "4 .. is compared with the child, not the parent" 'uint64 want = load32\(fk_parent \+ d \* 4\)' 'uint64 want = d'
mutate "5 duplicate names are compared one character short" 'while i < 59 \{ ' 'while i < 58 { '
mutate "6 breadth-first is replaced by inode order" '    uint64 d = load32\(fk_queue \+ fk_qh \* 4\)
    fk_qh = fk_qh \+ 1
    return d' '    uint64 bq = fk_qh
    uint64 jq = fk_qh + 1
    while jq < fk_qt {
        if load32(fk_queue + jq * 4) < load32(fk_queue + bq * 4) { bq = jq }
        jq = jq + 1
    }
    uint64 d = load32(fk_queue + bq * 4)
    store32(fk_queue + bq * 4, load32(fk_queue + fk_qh * 4))
    fk_qh = fk_qh + 1
    return d'
mutate "7 a slash is allowed in a name" 'if c == 47 \{ return 2 \}' ''
mutate "8 the bad-block cap is 257" 'static uint64 FK_PATH_CAP = 256' 'static uint64 FK_PATH_CAP = 257'
mutate "9 fk_path writes the NUL at cap, past the buffer" 'store8\(out \+ tend, 0\)( +)// M9b' 'store8(out + cap, 0)'
mutate "10 a repair is planned for a cross-link" '// M10: no repair is planned for a cross-link' 'fk_wbump(E_FSCK_CROSS)'
mutate "11 a CHECK run writes an inode, unchanged" '        fk_pass2\(\)
        fk_pass3\(\)' '        u8[128] m11
        uint64 m11p = m11
        inode_read(1, m11p)
        inode_write(1, m11p)
        fk_pass2()
        fk_pass3()'
mutate "12 the root-garbage refusal is skipped" 'if root_bad != 0 \{' 'if root_bad == 77 {'
mutate "13 pass 2 does not tick" '[ ]+fsck_tick\(\)[ ]+// tick pass 2\n' '' 2
mutate "14 the residue codes of leak and past-size are swapped" 'fk_bump\(E_FSCK_RES_PAST_SIZE\)( +)// M14a' 'fk_bump(E_FSCK_RES_LEAK)'
mutate "14b (same swap, the other site)" 'fk_bump\(E_FSCK_RES_LEAK\)( +)// M14b' 'fk_bump(E_FSCK_RES_PAST_SIZE)'
mutate "15 the root's parent store is unscaled again" 'store32\(fk_parent \+ 1 \* 4, 1\)' 'store32(fk_parent + 1, 1)'
mutate "16 a pointer into the journal tail is in range" 'if p >= fs_alloc_top\(\) \{ return 0 \}' 'if p >= sb_total { return 0 }'
mutate "17 a chain too deep to walk leaves its buffer unwritten" 'if deep != 0 \{ tpos = 0 \}' ''
mutate "18 a planned directory size is not used by the walk" 'if dsz != 255 && dsz < nblk \{ nblk = dsz \}( +)// M18' ''
mutate "19 an out-of-range directory pointer is not a hole" 'fk_find\(E_FSCK_DIR_HOLE, d\)
            puts\("block "\)  print\(b\)  puts\(" points outside' 'fk_bump(E_FSCK_NAME_DUP)
            puts("block ")  print(b)  puts(" points outside'
mutate "20 a directory's block count is not capped at 12" 'if nblk > 12 \{ nblk = 12 \}( +)// M20' ''
mutate "21 a name's control bytes are copied into the path" 'if c < 32 \|\| c > 126 \{ c = 63 \}( +)// M21' ''
# ---- FIX, steps 1-3 (Task 4) ----
mutate "F1 steps 2 and 3 swapped" '        if fk_apply_set\(\) == 0 \{ return fk_dev_fail\(2\) \}
        if bd_flush\(\) == 0 \{ return fk_dev_fail\(2\) \}
        if fk_apply_clear\(\) == 0 \{ return fk_dev_fail\(3\) \}' '        if fk_apply_clear() == 0 { return fk_dev_fail(2) }
        if bd_flush() == 0 { return fk_dev_fail(2) }
        if fk_apply_set() == 0 { return fk_dev_fail(3) }' 1 fix-order-1-2-3
mutate "F2 no flush after step 1" 'if bd_flush\(\) == 0 \{ return fk_dev_fail\(1\) \}' '' 1 fix-order-1-2-3
mutate "F3 salvage zeroes the whole block" 'memset\(e, 0, 64\)( +)// M3: this slot only' 'memset(buf, 0, 4096)' 1 fix-salvage-keeps-good
mutate "F4 . is rewritten to the parent" 'if load32\(e\) != d \{ store32\(e, d\)' 'if load32(e) != d { store32(e, load32(fk_parent + d * 4))' 1 fix-dot-dotdot-rewritten
mutate "F5 the garbage test skips the size" 'if in_size\(slot\) > FILE_MAX_BYTES \{ fk_why = "its size is past the largest file"  return 1 \}' '' 1 fix-garbage-cleared-size
mutate "F6 bmp_clear allowed below sb_data_start" 'uint64 b = sb_data_start( +)// M6[^\n]*' 'uint64 b = 0' 1 fix-metadata-bits-kept
mutate "F7 the P3 refusal is removed" 'if fsck_count\(E_FSCK_UNREADABLE\) != 0 \{ why = E_FSCK_UNREADABLE \}' '' 1 fix-refuses-unreadable
mutate "F8 the P4 refusal is removed" 'if fsck_count\(E_FSCK_ROOT_DAMAGED\) != 0 \{ why = E_FSCK_ROOT_DAMAGED \}' '' 1 fix-refuses-root
mutate "F9 a cross is repaired by zeroing one pointer" 'if fk_own_test\(p\) != 0 \{ return 0 \}' 'if fk_own_test(p) != 0 { return 2 }' 1 fix-cross-unrepaired
mutate "F10 the hole is written to direct[i+1]" 'in_set_direct\(pino, i, 0\)' 'in_set_direct(pino, i + 1, 0)' 1 fix-ptr-holed
mutate "F11 step 3 reclaims into the journal tail" 'uint64 top = fs_alloc_top\(\)' 'uint64 top = sb_total' 1 fix-journal-tail
mutate "F12 the FSCKFIX line leaves out its code" 'puts\("FSCKFIX: "\)  puts\(dp\)  puts\(" "\)' 'puts("FSCKFIX: ")' 1 fix-garbage-cleared
mutate "F13 the P8 truncate is not written" '                    in_set_size\(wi, lim \* 4096\)\n' '' 1 fix-dir-hole
mutate "F14 the truncate and the zeroed pointer are merged into one DID_HOLE" '                    trunc = lim
                    fk_bump\(E_FSCK_DID_HOLE\)' '                    trunc = lim' 1 fix-dir-pointer-out-of-range
mutate "F15 .. is rewritten to the directory itself" 'store32\(e, pwant\)' 'store32(e, d)' 1 fix-dot-dotdot-rewritten
mutate "F16 an entry is kept by (directory, inode), not by its slot" 'if load16\(fk_slotk \+ ino \* 2\) != kidx \{ return 0 \}' '' 1 fix-file-two-names-one-dir
mutate "F17 a failed device step is ignored" 'if am == 0 \{ return fk_dev_fail\(1\) \}' '' 1 fix-device-fails
# F18 (fk_nblk's 12-block cap deleted) is EQUIVALENT since the final review's M-1 and is not run: fk_apply_meta
# now truncates every planned directory's size to at most 12 blocks BEFORE fk_fix_walk reads it, and in FIX
# mode every live directory is planned (fk_visit_dir stores fk_dsize for each one it parses; the only
# directories it does not parse, those whose first block will not read, are E_FSCK_UNREADABLE, which
# refuses the fix). Run on 2026-12-23 it passed all 848 rows, as that argument says it must. The cap stays
# as defence for a directory a later change leaves unplanned.
# ---- fix round 1: cross-links under the writer, batched bitmap writes ----
mutate "F19 the writer salvages a cross-linked directory block" 's = 64( +)// MC1f' 's = 0' 1 fix-cross-dir-file-dir-lower
mutate "MBIG the planner ignores a directory size past 12 blocks" '    if lim == 12 && in_size\(di\) > 12 \* 4096 \{( +)// MBIG' '    if lim == 99 {' 1 "dir-size-over-12-blocks: a directory whose size"
mutate "MBIGF the writer truncates only at a hole, never at block 12" 'if planned != 0 && lim < nbig \{( +)// MBIGF' 'if lim < nb {' 1 "fix-dir-over-12-blocks: its size is cut"
mutate "F20 the planner parses a cross-linked directory block" 'if fk_x_test\(p\) != 0 \{( +)// MC1p' 'if fk_x_test(p) == 99 {' 1 fix-cross-dir-file-file-lower
mutate "F21 no cross pre-pass" '        fk_xprepass\(\)( +)// MC1x\n' '' 1 fix-cross-dir-dir
mutate "F22 the plan does not keep what a crossed indirect points at" 'if ci == 0 && fk_ptr_in_range\(ind\) != 0 \{ fk_keep_tree\(ino, ind, 1\) \}( +)// MC2w' '' 1 fix-cross-indirect
mutate "F23 the writer does not keep what a crossed indirect points at" 'if r == 0 \{ if fk_keep_tree\(ino, ind, 1\) == 0 \{ return 0 \} \}( +)// MC2f' '' 1 fix-cross-indirect
mutate "F24 a crossed dind keeps its leaves but not their blocks" 'if fk_keep_tree\(ino, leaf, 1\) == 0 \{( +)// MC2d' 'if 0 == 1 {' 1 fix-cross-dindirect
mutate "F25 the last changed bitmap block of a step is not written" 'if fk_bmp_wb\(\) == 0 \{ return 0 \}( +)// MB3' '' 1 fix-unmarked-set
mutate "F26 a changed bitmap block is not written when the walk moves on" 'if fk_bmp_wb\(\) == 0 \{ return 0 \}( +)// MB2' '' 1 fix-big-volume
# ---- fix round 2: blocks under a crossed index block are judged in the plan ----
mutate "F27 a clear block under a crossed index is not planned unmarked" 'if fk_wmode == 0 && fk_bmp_bad == 0 \{' 'if fk_wmode == 77 && fk_bmp_bad == 0 {' 1 fix-cross-indirect-unmarked
mutate "F28 a block under a crossed index another inode claimed first is no CROSS" 'fk_bump\(E_FSCK_CROSS\)( +)// MN2\n( +)fk_bad_add\(0, p, ino\)' '' 1 cross-under-crossed-index-owner-lower
mutate "F29 an indirect already walked is walked again" 'if lv == 1 && fk_ix_test\(b, 1\) != 0 \{ return 1 \}( +)// MN5' '' 1 cross-shared-indirect
mutate "F30 the walked-once guard is one bitmap for both tiers" '\(lv - 1\) \* fk_seen_n' '0' 2 cross-index-two-tiers
mutate "F31 a dind already walked is walked again" 'if fk_ix_test\(b, 2\) != 0 \{ return 1 \}( +)// MN3' '' 1 cross-shared-dindirect
# ---- fix round 4: an unreadable index block under a cross is reported, and stops the writer ----
mutate "F32 the plan keeps a crossed indirect that will not read silently" 'if fk_wmode == 0 \{ fk_unread\(ino, "indirect block", b\) \}( +)// MU1' '' 1 fix-refuses-unreadable-crossed-indirect
mutate "F33 the writer steps over a crossed indirect that will not read" 'return 0( +)// MU2' 'return 1' 1 fix-stops-unreadable-crossed-indirect
mutate "F34 the plan keeps a crossed dind that will not read silently" 'if fk_wmode == 0 \{ fk_unread\(ino, "double-indirect block", b\) \}' '' 1 fix-refuses-unreadable-crossed-dindirect
# ---- fix round 5: the writer's dind tier stops on an unreadable block under a cross too ----
mutate "F35 the writer steps over a crossed dind whose keep walk failed" 'if rd == 0 \{ if fk_keep_tree\(ino, dind, 2\) == 0 \{ return 0 \} \}' 'if rd == 0 { fk_keep_tree(ino, dind, 2) }' 1 fix-stops-unreadable-crossed-dindirect
mutate "F36 a crossed dind that will not read reports success" '(fk_unread\(ino, "double-indirect block", b\) \}\n +)return 0' 'fk_unread(ino, "double-indirect block", b) }
        return 1' 1 fix-stops-unreadable-crossed-dindirect
# MU3's early return alone is equivalent to ok = 0 then return ok, so the leaf failure is ignored by
# removing both: the mutant is "a failed leaf under a crossed dind is not passed up"
mutate "F37 a failed leaf under a crossed dind is not passed up" 'if fk_wmode == 2 \{ return 0 \}( +)// MU3\n([\s\S]*?)return ok' 'ok = ok
                ok = 0
            }
        }
        k = k + 1
    }
    return 1' 1 fix-stops-unreadable-leaf-under-crossed-dindirect
mutate "F38 the writer steps over a crossed leaf whose keep walk failed" 'if rl == 0 \{ if fk_keep_tree\(ino, leaf, 1\) == 0 \{ return 0 \} \}' 'if rl == 0 { fk_keep_tree(ino, leaf, 1) }' 1 fix-stops-unreadable-crossed-leaf
# ---- Task 5: steps 4-5 (reconnect into /lost+found, nlink last) and the closing re-check ----
mutate "R1a nlink before reconnection (the order row)" '        if fk_apply_reconnect\(\) == 0 \{ return fk_dev_fail\(4\) \}( +)// MS4\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(4\) \}( +)// M1: reconnection is durable before nlink\n        if fk_apply_nlink\(\) == 0 \{ return fk_dev_fail\(5\) \}( +)// MS5' '        if fk_apply_nlink() == 0 { return fk_dev_fail(5) }
        if bd_flush() == 0 { return fk_dev_fail(4) }
        if fk_apply_reconnect() == 0 { return fk_dev_fail(4) }' 1 fix-order-4-5
mutate "R1b nlink before reconnection (the nlink row)" '        if fk_apply_reconnect\(\) == 0 \{ return fk_dev_fail\(4\) \}( +)// MS4\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(4\) \}( +)// M1: reconnection is durable before nlink\n        if fk_apply_nlink\(\) == 0 \{ return fk_dev_fail\(5\) \}( +)// MS5' '        if fk_apply_nlink() == 0 { return fk_dev_fail(5) }
        if bd_flush() == 0 { return fk_dev_fail(4) }
        if fk_apply_reconnect() == 0 { return fk_dev_fail(4) }' 1 fix-nlink-right-after
mutate "R2 the orphan is deleted instead of reconnected" 'r = fk_reconnect\(i, ri, st, lf\)' 'r = inode_write(i, zp)' 1 fix-orphan-file-to-lf
mutate "R3 the .. of a reconnected directory is left unchanged" 'store32\(fk_dbuf \+ 64, lf\)( +)// M3' '' 1 fix-orphan-dir-subtree
mutate "R4 a file named /lost+found is taken for the target" 'if load8\(fk_state \+ c\) != 2 \{ return 0 \}( +)// ML1' '' 1 fix-lf-is-a-file
mutate "R5 a new /lost+found.k is made on every run" 'if fk_lf_usable\(c\) != 0 \{\n' 'if fk_lf_usable(c) != 0 && k == 0 {
' 1 fix-lf-reused
mutate "R6a the /lost+found.k bound is 100" 'while k <= 99 \{( +)// M6a' 'while k <= 100 {' 1 fix-lf-all-taken
mutate "R6b the #N.k bound is 100" 'while k <= 99 && got == 0 \{( +)// M6b' 'while k <= 100 && got == 0 {' 1 fix-name-all-taken
mutate "R7 the collision suffix is skipped" 'if k != 0 \{( +)// M7' 'if k == 77 {' 1 fix-name-collision
mutate "R8 reachability is not recomputed under a reconnected directory" 'if st == 2 \{ c = fk_carry\(i\) \}( +)// M8' '' 1 fix-orphan-dir-subtree
# R9: fk_carry needs no visited set (fk_parent is a forest: see its comment), so the visited set that
# breaks an A <-> B cycle is pass 2's: a directory already discovered is a DIR_PARENTS drop, never
# re-queued. Without it pass 2 never ends on fix-cycle's volume; the harness timeout stops it, and
# dir-two-parents (which runs first) names the row.
FSCK_TIMEOUT=30 mutate "R9 pass 2 re-queues a directory already discovered (the cycle's visited set)" '    if load8\(fk_state \+ ino\) == 2 \{\n        if load8\(fk_reach \+ ino\) != 0 \{' '    if load8(fk_state + ino) == 2 {
        if load8(fk_reach + ino) == 77 {' 1 dir-two-parents
mutate "R10 the empty-inode clear is removed" 'if kind == 1 \{( +)// M10' 'if kind == 77 {' 1 fix-empty-unattached-cleared
mutate "R11 the closing re-check is skipped" 'return fk_recheck\(\)( +)// M11' 'return fk_total()' 1 fix-cannot-reconnect
mutate "R12 an empty orphan is reconnected, not cleared" 'if rd != 0 && st == 1 && in_size\(slot\) == 0 && fk_empty\(slot\) != 0 \{ return 1 \}( +)// MX6' '' 1 fix-empty-unattached-cleared
mutate "R13 a reconnected directory is not counted in /lost+found's link count" '        store16\(fk_subdirs \+ lf \* 2, load16\(fk_subdirs \+ lf \* 2\) \+ 1\)\n' '' 1 fix-nlink-right-after
mutate "R14 a /lost+found made is not counted in the root's link count" 'store16\(fk_subdirs \+ 1 \* 2, load16\(fk_subdirs \+ 1 \* 2\) \+ 1\)' '' 1 fix-nlink-right-after
mutate "R15 LF_ALT is not printed when /lost+found.k is reused" 'if k != 0 \{ fk_lf_alt\(nm\) \}( +)// ML3' '' 1 fix-lf-reused
mutate "R16 LF_ALT is printed when /lost+found itself is reused" 'if k != 0 \{ fk_lf_alt\(nm\) \}( +)// ML3' 'if k != 99 { fk_lf_alt(nm) }' 1 fix-name-collision
mutate "R17 LF_ALT is not printed when /lost+found.k is made" 'if free != 0 \{ fk_lf_alt\(nm\) \}' '' 1 fix-lf-is-a-file
mutate "R18 LF_ALT is printed when /lost+found itself is made" 'if free != 0 \{ fk_lf_alt\(nm\) \}' 'if free != 99 { fk_lf_alt(nm) }' 1 fix-orphan-file-to-lf
# ---- the crossed-block exemptions (Task 4 review carry-in) ----
mutate "X0 the crossed-block name sweep is not run" 'fk_xsweep\(\)( +)// MX0' '' 1 fix-cross-dir-dir
mutate "X1 step 4 reconnects what a crossed block names" 'if load8\(fk_xnamed \+ i\) != 0 \{ return 3 \}( +)// MX4' '' 1 fix-cross-dir-dir
mutate "X2 step 5 sets the link count of what a crossed block names" 'if load8\(fk_xnamed \+ i\) != 0 \{ return 1 \}( +)// MX7' '' 1 fix-cross-dir-dir
mutate "X3 step 5 sets the link count of a directory owning a crossed block" 'if load8\(fk_state \+ i\) == 2 && \(load8\(fk_flag \+ i\) & 2\) != 0 \{ return 1 \}( +)// MX8' '' 1 fix-cross-dir-dir
mutate "X4 the sweep does not mark a directory owning a crossed block" '\| 2( +)// MX2' '| 0' 1 fix-cross-dir-dir
mutate "X5 the sweep does not mark a crossed first block" 'fl = fl \| 4 \}( +)// MX3' 'fl = fl | 0 }' 1 fix-dir-first-block-crossed
mutate "X6 an orphan directory whose first block is crossed is reconnected" 'if st == 2 && \(load8\(fk_flag \+ i\) & 4\) != 0 \{ return 4 \}( +)// MX5' '' 1 fix-dir-first-block-crossed
mutate "X7 a crossed directory block that will not read is read silently" 'fk_unread\(d, "cross-linked directory block", p\)( +)// MX1' '' 1 fix-refuses-unreadable-crossed-dir-block
mutate "X8 no left line for an inode a crossed block names" 'if kind == 3 \{ fk_fx' 'if kind == 77 { fk_fx' 1 fix-cross-dir-dir
mutate "X9 no left line for a directory whose first block is crossed" 'if kind == 4 \{ fk_fx' 'if kind == 77 { fk_fx' 1 fix-dir-first-block-crossed
mutate "X10 no left line for a link count left alone" 'fk_fx\(E_FSCK_RES_NLINK, i\)  puts\("left: link count "\)' 'puts("left: link count ")' 1 fix-cross-dir-dir
mutate "X11 the plan counts leaving an unattached inode as a repair" 'fk_wl_p\(E_FSCK_RES_UNATTACHED, "leave it: an entry' 'fk_wl(E_FSCK_RES_UNATTACHED, "leave it: an entry' 1 fix-cross-dir-dir
mutate "X12 the plan counts leaving a link count as a repair" 'fk_wl_p\(E_FSCK_RES_NLINK, "leave it' 'fk_wl(E_FSCK_RES_NLINK, "leave it' 1 fix-cross-dir-dir
mutate "X13 a /lost+found owning a crossed block is used" 'if \(load8\(fk_flag \+ c\) & 2\) != 0 \{ return 0 \}( +)// ML2' '' 1 fix-lf-crossed
mutate "X14 /lost+found is made in a root owning a crossed block" 'if \(load8\(fk_flag \+ 1\) & 2\) != 0 \{ fk_lf_why = 2  return 0 \}( +)// ML4' '' 1 fix-root-crossed
mutate "X15 a /lost+found that a crossed block names (or the plan did not keep) is used" 'if load8\(fk_xnamed \+ c\) != 0 \{ return 0 \}( +)// ML5' '' 1 fix-lf-xnamed
# ---- device failures in steps 4 and 5 ----
mutate "S1 a device failure in step 4 is ignored" 'if fk_apply_reconnect\(\) == 0 \{ return fk_dev_fail\(4\) \}' 'fk_apply_reconnect()' 1 fix-stops-in-step-4
mutate "S2 a device failure making /lost+found is read as no room" '        if fk_no_room\(ar_errno\(\)\) != 0 \{\n            fk_lf_why = 3' '        if 1 == 1 {
            fk_lf_why = 3' 1 fix-stops-in-step-4
mutate "S3 no free inode is read as a device failure" 'e == E_NO_INODES \|\| ' '' 1 fix-cannot-reconnect
mutate "S4 a device failure in step 5 is ignored" 'if fk_apply_nlink\(\) == 0 \{ return fk_dev_fail\(5\) \}' 'fk_apply_nlink()' 1 fix-stops-in-step-5
mutate "S5 a failed link-count write is ignored" 'if inode_write\(i, li\) == 0 \{ return 0 \}( +)// MN6' 'inode_write(i, li)' 1 fix-stops-in-step-5
# ---- Task 5 fix round 1 ----
mutate "C1 pass 2 takes a named directory with a lower inode as a top" 'fk_mark_named\(\)( +)// MC3' '' 1 fix-orphan-lower-child
mutate "C2 what is left after the tops (a cycle) is never visited" '    i = 1\n    while i < fk_n \{\n        if load8\(fk_state \+ i\) == 2 && load8\(fk_reach \+ i\) == 0 \{' '    i = 1
    while i < fk_n {
        if load8(fk_state + i) == 2 && load8(fk_reach + i) == 77 {' 1 fix-cycle
mutate "I1 a dir_add with no room stops the run" 'if fk_no_room\(ar_errno\(\)\) != 0 \{( +)// MR1' 'if 0 == 1 {' 1 fix-lf-block-full
mutate "I2 no free block is read as a device failure" 'e == E_NO_SPACE \|\| ' '' 1 fix-lf-no-block
mutate "I3 a full directory is read as a device failure" ' \|\| e == E_DIR_FULL' '' 1 fix-lf-dir-full
mutate "M1 a reconnected inode is not marked reachable" 'store8\(fk_reach \+ i, 1\)( +)// MR2: its path prints' '' 1 fix-orphan-dir-subtree
mutate "M2 the subtree under it is not marked reachable" 'store8\(fk_reach \+ j, 1\)( +)// MR3' '' 1 fix-orphan-dir-subtree
mutate "K1 the child index fk_carry walks is never built" '    fk_kids_build\(\)\n' '' 1 fix-orphan-dir-subtree
mutate "STEP1 fk_carry scans every inode per directory again (the O(n^2) form)" '(?s)        uint64 j = load32\(fk_fchild \+ x \* 4\)\n        while j != 0 \{\n.*?            j = load32\(fk_nsib \+ j \* 4\)\n        \}' '        uint64 j = 2
        while j < fk_n {
            fk_carry_steps = fk_carry_steps + 1
            if load32(fk_parent + j * 4) == x {
                store8(fk_reach + j, 1)
                c = c + 1
                if load8(fk_state + j) == 2 { fk_push(j) }
            }
            j = j + 1
        }' 1 "steps-linear: fk_carry took exactly"
mutate "STEP2 fk_cycle_top walks fk_n steps again (the O(n) per call form)" '(?s)fn fk_cycle_top\(uint64 i\) -> uint64 \{\n.*?\n\}\n' 'fn fk_cycle_top(uint64 i) -> uint64 {
    uint64 x = i
    uint64 k = 0
    while k < fk_n {
        fk_cycle_steps = fk_cycle_steps + 1
        uint64 nx = load32(fk_namer + x * 4)
        if nx == 0 || load8(fk_reach + nx) != 0 || load8(fk_state + nx) != 2 { return x }
        x = nx
        k = k + 1
    }
    uint64 low = x
    uint64 y = load32(fk_namer + x * 4)
    while y != x {
        fk_cycle_steps = fk_cycle_steps + 1
        if y < low { low = y }
        y = load32(fk_namer + y * 4)
    }
    return low
}
' 1 "steps-linear: fk_cycle_top costs"
mutate "K2 the child index keeps one child per parent (no sibling links)" 'store32\(fk_nsib \+ j \* 4, load32\(fk_fchild \+ p \* 4\)\)' 'store32(fk_nsib + j * 4, 0)' 1 fix-orphan-dir-subtree
mutate "M3 the subtree walk does not descend" 'if load8\(fk_state \+ j\) == 2 \{ fk_push\(j\) \}' '' 1 fix-orphan-dir-subtree
mutate "M4 an unreadable crossed block is counted once per owner" 'if fk_ix_test\(p, 1\) != 0 \{' 'if 0 == 1 {' 1 fix-unreadable-crossed-dir-block-two-owners
# ---- Task 5 fix round 2 ----
mutate "C3 the second loop starts at each unvisited directory in inode order, not at a cycle" 'uint64 top = fk_cycle_top\(i\)( +)// MC5' 'uint64 top = i' 1 fix-cycle-low-tail
mutate "C4 the marking reads cross-linked blocks" 'if fk_x_test\(p\) == 0 && bd_read_block\(p, fk_pbuf\) != 0 \{( +)// MC6' 'if bd_read_block(p, fk_pbuf) != 0 {' 1 mark-skips-crossed-block
mutate "C5 the marking reads a directory whose first block would not read" 'load8\(fk_reach \+ d\) == 0 && \(load8\(fk_flag \+ d\) & 1\) == 0 \{( +)// MC7' 'load8(fk_reach + d) == 0 {' 1 mark-skips-unreadable-first-block
mutate "C6 a directory naming itself marks itself" 't != 0 && t < fk_n && t != d && fk_name_class\(e \+ 4\) == 0 \{( +)// MC8' 't != 0 && t < fk_n && fk_name_class(e + 4) == 0 {' 1 mark-skips-self
# ---- Task 5 fix round 3 ----
mutate "C7 a cycle's top is where the walk met, not its lowest member" 'if y < low \{ low = y \}( +)// MC9' '' 1 fix-cycle-tail-three
mutate "C9 the hare returns one link short at the end of a chain" 'if f2 == 0 \{ return f1 \}' 'if f2 == 0 { return fast }' 1 fix-chain-end
mutate "C8 the cycle walks do not tick" '[ ]+fsck_tick\(\)[ ]+// tick the cycle walks\n' '' 1 clean-volume-zero
# ---- Task 6: every mkfs makes /lost+found (core/arfs.kr) ----
TGT="$A"
mutate "L1 mkfs makes no /lost+found" 'if fs_mkdir_raw\(FS_ROOT_INODE, "lost\+found"\) == 0 \{' 'if 0 == 1 {' 1 mkfs-has-lostfound-v2
mutate "L2 /lost+found is made as a file" 'fs_mkdir_raw\(FS_ROOT_INODE, "lost\+found"\)' 'fs_create(FS_ROOT_INODE, "lost+found")' 1 mkfs-has-lostfound-v2
mutate "L3 the root's nlink is left at 2" '    in_set_nlink\(rino, 2\)' '    in_set_nlink(rino, 1)' 1 mkfs-has-lostfound-v2
mutate "L4 a failed /lost+found returns 1" 'return ar_set_err\(E_MKFS_LOSTFOUND\)' 'ar_set_err(E_MKFS_LOSTFOUND)  return 1' 1 mkfs-lostfound-fail
mutate "L5 the /lost+found failure's cause is not kept" '        fs_mkfs_lf_cause = ar_errno\(\)( +)// MLC[^\n]*' '' 1 "mkfs-lostfound-fail: and keeps the device's code"
mutate "L6 the kept cause is not cleared by the next format" '    fs_mkfs_lf_cause = 0\n' '' 1 "mkfs-too-small: and fs_mkfs_cause is 0"
TGT="$F"
# ---- Task 6: fix crashed at every write on v2 ----
mutate "W1 step 3 runs before step 1" '        uint64 am = fk_apply_meta\(\)\n        fk_wmode = 0\n        if am == 0 \{ return fk_dev_fail\(1\) \}\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(1\) \}[^\n]*\n        if fk_apply_set\(\) == 0 \{ return fk_dev_fail\(2\) \}\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(2\) \}\n        if fk_apply_clear\(\) == 0 \{ return fk_dev_fail\(3\) \}\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(3\) \}\n' '        if fk_apply_clear() == 0 { return fk_dev_fail(3) }
        if bd_flush() == 0 { return fk_dev_fail(3) }
        uint64 am = fk_apply_meta()
        fk_wmode = 0
        if am == 0 { return fk_dev_fail(1) }
        if bd_flush() == 0 { return fk_dev_fail(1) }
        if fk_apply_set() == 0 { return fk_dev_fail(2) }
        if bd_flush() == 0 { return fk_dev_fail(2) }
' 1 fix-crash-every-write-v2
mutate "W2 step 2 is dropped" '        if fk_apply_set\(\) == 0 \{ return fk_dev_fail\(2\) \}\n' '' 1 fix-crash-every-write-v2
# ---- Task 6 round 1: crash-only mutants. Each leaves the end state of fix right and is pinned to the
# ONE crash row that must see it (the reviewer's S23 and G, and the index-block deferrals IX1/IX2) ----
mutate "S23 steps 2 and 3 swapped" '        if fk_apply_set\(\) == 0 \{ return fk_dev_fail\(2\) \}\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(2\) \}\n        if fk_apply_clear\(\) == 0 \{ return fk_dev_fail\(3\) \}\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(3\) \}\n' '        if fk_apply_clear() == 0 { return fk_dev_fail(3) }
        if bd_flush() == 0 { return fk_dev_fail(3) }
        if fk_apply_set() == 0 { return fk_dev_fail(2) }
        if bd_flush() == 0 { return fk_dev_fail(2) }
' 1 "fix-crash-every-write-v2: fsck's unmarked count never rises"
mutate "G garbage inodes cleared after step 3, not in step 1" '        if load8\(fk_state \+ n\) == 3 \{\n            if inode_write\(n, z\) == 0 \{ return 0 \}' '        if load8(fk_state + n) == 77 {
            if inode_write(n, z) == 0 { return 0 }' 1 "fix-crash-every-write-v2: no block an on-disk pointer still names" \
    '        if bd_flush\(\) == 0 \{ return fk_dev_fail\(3\) \}\n' '        if bd_flush() == 0 { return fk_dev_fail(3) }
        u8[128] gzb
        uint64 gzp = gzb
        memset(gzp, 0, 128)
        uint64 gq = 2
        while gq < fk_n {
            if load8(fk_state + gq) == 3 { if inode_write(gq, gzp) == 0 { return fk_dev_fail(3) }  fk_bump(E_FSCK_DID_CLEAR) }
            gq = gq + 1
        }
'
mutate "IX1 an indirect block's repair is written after step 3" '            if ch != 0 \{ if bd_write_block\(ind, IND_BUF\) == 0 \{ return 0 \} \}' '            if ch != 0 { if fk_dq == 0 { fk_dq = fk_zalloc(16 * 4104) }  store64(fk_dq + fk_dqn * 4104, ind)  memcpy(fk_dq + fk_dqn * 4104 + 8, IND_BUF, 4096)  fk_dqn = fk_dqn + 1 }' 1 "fix-crash-every-write-v2: no block an on-disk pointer still names" \
    'static uint64 fk_step    = 0 ' 'static uint64 fk_dq = 0
static uint64 fk_dqn = 0
static uint64 fk_step    = 0 ' \
    '        if bd_flush\(\) == 0 \{ return fk_dev_fail\(3\) \}\n' '        if bd_flush() == 0 { return fk_dev_fail(3) }
        uint64 dqi = 0
        while dqi < fk_dqn { if bd_write_block(load64(fk_dq + dqi * 4104), fk_dq + dqi * 4104 + 8) == 0 { return fk_dev_fail(3) }  dqi = dqi + 1 }
        fk_dqn = 0
'
mutate "IX2 a double-indirect leaf's repair is written after step 3" '                        if lch != 0 \{ if bd_write_block\(leaf, IND_BUF\) == 0 \{ return 0 \} \}' '                        if lch != 0 { if fk_dq == 0 { fk_dq = fk_zalloc(16 * 4104) }  store64(fk_dq + fk_dqn * 4104, leaf)  memcpy(fk_dq + fk_dqn * 4104 + 8, IND_BUF, 4096)  fk_dqn = fk_dqn + 1 }' 1 "fix-crash-every-write-v2: no block an on-disk pointer still names" \
    'static uint64 fk_step    = 0 ' 'static uint64 fk_dq = 0
static uint64 fk_dqn = 0
static uint64 fk_step    = 0 ' \
    '        if bd_flush\(\) == 0 \{ return fk_dev_fail\(3\) \}\n' '        if bd_flush() == 0 { return fk_dev_fail(3) }
        uint64 dqi = 0
        while dqi < fk_dqn { if bd_write_block(load64(fk_dq + dqi * 4104), fk_dq + dqi * 4104 + 8) == 0 { return fk_dev_fail(3) }  dqi = dqi + 1 }
        fk_dqn = 0
'
# ---- Task 6 round 1: one mutant per remaining new row ----
mutate "R step 4 skipped" '        if fk_apply_reconnect\(\) == 0 \{ return fk_dev_fail\(4\) \}' '' 1 "fix-crash-every-write-v2: and a second fix returns 0"
TGT="$H"
mutate "D the injector lands writes after the crash" '    if dv_landed >= dv_crash_after \{ return 2 \}' '    if dv_landed >= dv_crash_after { return 1 }' 1 "fix-crash-every-write-v2: the injector is real"
mutate "O the oracle does not descend a double-indirect leaf" 'if depth == 2 \{ ref_mark_ind\(q, 1\) \} else \{ ref_mark\(q\) \}' 'ref_mark(q)' 1 "fix-crash-every-write-v2: the oracle reaches"
TGT="$A"
mutate "F0 a failed /lost+found leaves fs_ready set" '    if fs_mkdir_raw\(FS_ROOT_INODE, "lost\+found"\) == 0 \{\n        fs_ready = 0\n' '    if fs_mkdir_raw(FS_ROOT_INODE, "lost+found") == 0 {
' 1 "mkfs-lostfound-fail: and leaves no volume mounted"
mutate "LB a block allocated before /lost+found" '    if fs_mkdir_raw\(FS_ROOT_INODE, "lost\+found"\) == 0 \{' '    blk_alloc()
    if fs_mkdir_raw(FS_ROOT_INODE, "lost+found") == 0 {' 1 "mkfs-has-lostfound-v2: its one block is the data block after the root"
mutate "LF a block leaked after /lost+found" '    // Superblock \(block 0\), LAST' '    blk_alloc()
    // Superblock (block 0), LAST' 1 "mkfs-has-lostfound-v2: two data blocks are in use"
mutate "LD a new directory's .. names itself" '    store32\(DIR_BUF \+ 64, parent\)' '    store32(DIR_BUF + 64, n)' 1 "mkfs-has-lostfound-v2: its \`.\` names itself"
mutate "TS the too-small guard counts one data block" 'if total < dstart \+ 2 \+ jblks \{' 'if total < dstart + 1 + jblks {' 1 "mkfs-too-small: data_start + 1"
mutate "SB1 the superblock written before the root" '(?s)    // Superblock \(block 0\), LAST.*?if bd_write_block\(0, SB_BUF\) == 0 \{ fs_ready = 0  return 0 \}\n' '' 1 "mkfs-fail-every-write: every later one leaves a device fs_mount refuses" \
    '    // Stamp inode 0 as reserved' '    // Superblock (block 0), LAST: the commit point (see the zeroing of block 0
    // above). Everything it describes is on the device before it is.
    bd_flush()
    memset(SB_BUF, 0, 4096)
    store32(SB_BUF + SB_MAGIC,       FS_MAGIC)
    store32(SB_BUF + SB_VERSION,     FS_VERSION)
    store32(SB_BUF + SB_BLOCK_SIZE,  BLOCK_SIZE)
    store32(SB_BUF + SB_TOTAL,       total)
    store32(SB_BUF + SB_BITMAP_BLK,  sb_bitmap_blk)
    store32(SB_BUF + SB_INODE_TBL,   itbl)
    store32(SB_BUF + SB_INODE_COUNT, icount)
    store32(SB_BUF + SB_DATA_START,  dstart)
    store32(SB_BUF + SB_ROOT_INODE,  FS_ROOT_INODE)
    store32(SB_BUF + SB_BITMAP_BLKS, bblks)
    // Zero on an unjournalled volume (byte-identical to before); the tail extent
    // and nonce on a journalled one.
    store32(SB_BUF + SB_JOURNAL_START, sb_journal_start)
    store32(SB_BUF + SB_JOURNAL_BLKS,  sb_journal_blks)
    store64(SB_BUF + SB_FORMAT_NONCE,  sb_format_nonce)
    if bd_write_block(0, SB_BUF) == 0 { fs_ready = 0  return 0 }
    // Stamp inode 0 as reserved'
mutate "SB2 the superblock written before /lost+found" '(?s)    // Superblock \(block 0\), LAST.*?if bd_write_block\(0, SB_BUF\) == 0 \{ fs_ready = 0  return 0 \}\n' '' 1 "mkfs-fail-every-read: each left either" \
    '    // /lost\+found, the last step of every format before the superblock' '    // Superblock (block 0), LAST: the commit point (see the zeroing of block 0
    // above). Everything it describes is on the device before it is.
    bd_flush()
    memset(SB_BUF, 0, 4096)
    store32(SB_BUF + SB_MAGIC,       FS_MAGIC)
    store32(SB_BUF + SB_VERSION,     FS_VERSION)
    store32(SB_BUF + SB_BLOCK_SIZE,  BLOCK_SIZE)
    store32(SB_BUF + SB_TOTAL,       total)
    store32(SB_BUF + SB_BITMAP_BLK,  sb_bitmap_blk)
    store32(SB_BUF + SB_INODE_TBL,   itbl)
    store32(SB_BUF + SB_INODE_COUNT, icount)
    store32(SB_BUF + SB_DATA_START,  dstart)
    store32(SB_BUF + SB_ROOT_INODE,  FS_ROOT_INODE)
    store32(SB_BUF + SB_BITMAP_BLKS, bblks)
    // Zero on an unjournalled volume (byte-identical to before); the tail extent
    // and nonce on a journalled one.
    store32(SB_BUF + SB_JOURNAL_START, sb_journal_start)
    store32(SB_BUF + SB_JOURNAL_BLKS,  sb_journal_blks)
    store64(SB_BUF + SB_FORMAT_NONCE,  sb_format_nonce)
    if bd_write_block(0, SB_BUF) == 0 { fs_ready = 0  return 0 }
    // /lost+found, the last step of every format before the superblock'
mutate "ZB block 0 is not zeroed first" '    if bd_zero_block\(0\) == 0 \{ return 0 \}\n' '' 1 "mkfs-crash-every-write: power lost"
mutate "TS2 the too-small guard counts three data blocks" 'if total < dstart \+ 2 \+ jblks \{' 'if total < dstart + 3 + jblks {' 1 "mkfs-too-small: one block more formats"
mutate "Z0 a failed zeroing of block 0 is ignored" '    if bd_zero_block\(0\) == 0 \{ return 0 \}\n' '    bd_zero_block(0)
' 1 "mkfs-fail-every-write: fs_mkfs returned 0 at every one"
mutate "LN a new directory's nlink is 3" '    in_set_nlink\(nino, 2\)' '    in_set_nlink(nino, 3)' 1 "mkfs-has-lostfound-v2: its nlink is 2"
# ---- Task 6 round 2 ----
# I-A: the commit point's two flushes are checked; fs_mkfs_wrote is what makes `fs format` and the phone's format command print 549.
mutate "FP1 the flush before the superblock is not checked" '    if bd_flush\(\) == 0 \{ fs_ready = 0  return 0 \}\n    memset\(SB_BUF, 0, 4096\)' '    bd_flush()
    memset(SB_BUF, 0, 4096)' 1 "mkfs-flush-fails-before-commit: the flush before the superblock fails"
mutate "FP2 the flush after the superblock is not checked" '    if bd_flush\(\) == 0 \{ fs_ready = 0  return 0 \}\n    ar_clear_ok\(\)\n    return 1\n\}' '    bd_flush()
    ar_clear_ok()
    return 1
}' 1 "mkfs-flush-fails-after-commit: the flush after the superblock fails"
mutate "FW0 fs_mkfs_wrote is not cleared on entry" '    fs_mkfs_wrote = 0\n' '' 1 "mkfs-too-small: and fs_mkfs_wrote is 0"
mutate "FW1 fs_mkfs_wrote is set before block 0's zeroing" '    if bd_zero_block\(0\) == 0 \{ return 0 \}\n    fs_mkfs_wrote = 1\n' '    fs_mkfs_wrote = 1
    if bd_zero_block(0) == 0 { return 0 }
' 1 "mkfs-fail-every-write: fs_mkfs_wrote is 0 when"
# Round 3 (M-B): a failure after the superblock landed leaves a volume that mounts, and gets 550, not 549.
mutate "FC0 fs_mkfs_committed is never set" '    fs_mkfs_committed = 1\n' '' 1 "mkfs-flush-fails-after-commit: fs_mkfs_wrote and fs_mkfs_committed are both 1"
mutate "FC1 fs_mkfs_committed is set before the superblock write" '    if bd_write_block\(0, SB_BUF\) == 0 \{ fs_ready = 0  return 0 \}\n    fs_mkfs_committed = 1\n' '    fs_mkfs_committed = 1
    if bd_write_block(0, SB_BUF) == 0 { fs_ready = 0  return 0 }
' 1 "mkfs-fail-every-write: fs_mkfs_wrote is 0 when"
mutate "FC2 the prompts are told 549 when the superblock landed" '    if fs_mkfs_committed != 0 \{ return E_MKFS_UNFLUSHED \}' '    if fs_mkfs_committed != 0 { return E_MKFS_UNFINISHED }' 1 "mkfs-flush-fails-after-commit: fs_mkfs_wrote and fs_mkfs_committed are both 1"
mutate "FC3 fs_mkfs_committed is not cleared on entry" '    fs_mkfs_committed = 0\n' '' 1 "mkfs-too-small: and fs_mkfs_committed is 0"
TGT="$F"
# I-B: step 4 before step 2. Step 4's blk_alloc (the new /lost+found, or /lost+found.1) can then hand out a
# block that is owned but still unmarked (step 2 has not set its bit), and a crashed prefix carries a
# cross-link. -v2 allocates nothing in step 4, so the row is pinned in -old and in -lfalt.
mutate "XC step 4 moved before step 2 (-old)" '        if fk_apply_reconnect\(\) == 0 \{ return fk_dev_fail\(4\) \}[^\n]*\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(4\) \}[^\n]*\n' '' 1 "fix-crash-every-write-v2-old: the cross-link count never rises" '        if fk_apply_set\(\) == 0 \{ return fk_dev_fail\(2\) \}\n' '        if fk_apply_reconnect() == 0 { return fk_dev_fail(4) }
        if bd_flush() == 0 { return fk_dev_fail(4) }
        if fk_apply_set() == 0 { return fk_dev_fail(2) }
'
mutate "XCL step 4 moved before step 2 (-lfalt)" '        if fk_apply_reconnect\(\) == 0 \{ return fk_dev_fail\(4\) \}[^\n]*\n        if bd_flush\(\) == 0 \{ return fk_dev_fail\(4\) \}[^\n]*\n' '' 1 "fix-crash-every-write-v2-lfalt: the cross-link count never rises" '        if fk_apply_set\(\) == 0 \{ return fk_dev_fail\(2\) \}\n' '        if fk_apply_reconnect() == 0 { return fk_dev_fail(4) }
        if bd_flush() == 0 { return fk_dev_fail(4) }
        if fk_apply_set() == 0 { return fk_dev_fail(2) }
'
# Task 7 round 1: fsck_left_code (core/fsck.kr), judged by the host rows left-code-* and nomem-*.
mutate "LC1 the closing re-check's findings are not consulted (the plan's are)" 'if fk_is_finding\(c\) != 0 && fsck_recheck\(c\) != 0 \{ return c \}( +)// MLC1' 'if fk_is_finding(c) != 0 && fsck_count(c) != 0 { return c }' 1 "left-code-recheck: fsck_left_code names"
mutate "LC5 fsck_left_code stops at 540 and never names 553" '    while c <= E_FSCK_DIR_SIZE \{\n        if fk_is_finding\(c\) != 0 && fsck_recheck' '    while c <= E_FSCK_RES_UNATTACHED {
        if fk_is_finding(c) != 0 && fsck_recheck' 1 "dir-size-over-12-blocks: fsck_left_code names E_FSCK_DIR_SIZE"
mutate "FD1 553 is not a finding (fk_total and the tally skip it)" '    if c == E_FSCK_DIR_SIZE \{ return 1 \}( +)// MFIND' '' 1 "dir-size-over-12-blocks: and it is a finding"
mutate "MSPLIT an oversized directory size is filed as a hole (530)" 'fk_find\(E_FSCK_DIR_SIZE, d\)' 'fk_find(E_FSCK_DIR_HOLE, d)' 1 "dir-size-over-12-blocks: a directory whose size"
mutate "LC2 a refusal with both codes names the root, not the unreadable block" '    if fsck_count\(E_FSCK_UNREADABLE\) != 0 \{ return E_FSCK_UNREADABLE \}\n' '' 1 "left-code-refusal-both: fsck_left_code names E_FSCK_UNREADABLE" '    if fsck_count\(E_FSCK_ROOT_DAMAGED\) != 0 \{ return E_FSCK_ROOT_DAMAGED \}\n' '    if fsck_count(E_FSCK_ROOT_DAMAGED) != 0 { return E_FSCK_ROOT_DAMAGED }
    if fsck_count(E_FSCK_UNREADABLE) != 0 { return E_FSCK_UNREADABLE }
'
mutate "LC3 an allocation that fails leaves the stale code" '        ar_set_err\(E_FSCK_NOMEM\)\n' '' 3 "nomem-check: each of the 23 failing allocations"
mutate "LC4 a refusal is named by the plan's lowest finding" '    if fsck_count\(E_FSCK_ROOT_DAMAGED\) != 0 \{ return E_FSCK_ROOT_DAMAGED \}\n' '' 1 "left-code-refusal-root: fsck_left_code names E_FSCK_ROOT_DAMAGED"
mutate "RP1 the run never records that it wrote" '        fk_wrote = 1\n' '' 1 "report-recheck-nomem: a fix whose closing re-check"
mutate "RP2 the run records a write before its plan" 'if mode == FSCK_MODE_FIX \{ fk_wrote = 0 \}' 'if mode == FSCK_MODE_FIX { fk_wrote = 1 }' 1 "report-plan-nomem: a fix whose plan"
mutate "RP3 a re-check that found something says the fix stopped" 'putsn\("fsck: WARNING repair did NOT produce a clean volume"\)' 'putsn("fsck: WARNING the fix stopped before it could confirm a clean volume")' 1 "report-left: a re-check that ran"
mutate "RP4 a refusal claims a failed repair" 'if code != E_FSCK_UNREADABLE && code != E_FSCK_ROOT_DAMAGED \{' 'if code != 0 {' 1 "report-refusal: a refusal"
TGT="$F"
# A1-A2: THE ARM64 BUILD of the same harness (`check_fsck.sh --arm64`, test-arm64.sh), under the static
# qemu-aarch64, about 100 s each. They prove that row judges the planner (A1, mutant 4's defect) and the
# writer (A2, F3's defect) as arm64 code; the x86 mutants above say nothing about what the arm64 codegen
# made of the same source. Without a static qemu-aarch64 the judge FAILS every mutant, which is not a
# kill: mutate() reports them SKIPPED and uncounted, and says so here.
. "$DIR/tools/qemu-user.sh"
A64_OK=0
if qemu_aarch64_user; then A64_OK=1; else echo "  A1-A2 will be SKIPPED: no static qemu-aarch64 ($QEMU_AARCH64_WHY)"; fi
FJUDGE="--arm64"
mutate "A1 arm64: .. is compared with the child, not the parent" 'uint64 want = load32\(fk_parent \+ d \* 4\)' 'uint64 want = d' 1 dotdot-wrong
mutate "A2 arm64: salvage zeroes the whole block" 'memset\(e, 0, 64\)( +)// M3: this slot only' 'memset(buf, 0, 4096)' 1 fix-salvage-keeps-good
FJUDGE=""
# TASK 7: the x86 `fsck` command in kernel.kr. MUTATE_QEMU=1 only (a boot and a test.sh section each).
# Judged by test.sh itself, in this scratch copy: APEX_ONLY=compile,arfs-integrity (the two QEMU rows over
# tools/check_fsck.sh --emit-image volumes) and, for the help line, the `session` section's help-drift row.
# A kill is the NAMED row going red. Its baseline must pass first, or every kill below is vacuous.
#   T7-1 `fsck` runs FIX:           killed by row 1 (after a plain `fsck`, `ls /lost+found` shows a `#` entry)
#   T7-2 `fsck fix` runs fs_repair: killed by row 1 (no reconnect, no `repair confirmed clean` from fsck_run)
#   T7-3 the help line is gone:     killed by the help-drift row
#   T7-4 the not-clean path prints no code: killed by row 2 (the `(E540)` line)
#   T7-5 fsck_left_code ignores the closing re-check (core/fsck.kr): killed by row 2 too (the stuck image
#        also leaks a block, a lower code the fix repairs, so the line would say E522, not E540)
#   T7-6 a refusal prints "repair did NOT produce a clean volume" (fsck_fix_report): killed by row 3
#   T7-7 `fsck bogus` runs a check (Task 8 round 1, the phone's usage rule): killed by row 4
#   T7-8 a check with findings prints no E_FSCK_FOUND (the next step): killed by row 1
#   (the lines for FSCK_ERR cannot be reached from QEMU; the host rows report-* and mutants RP1-RP4 pin them)
FK="$DIR/kernel.kr"
FKF="$DIR/core/fsck.kr"
FB="$DIR/boards/begonia/begonia.kr"
if [ -n "${MUTATE_QEMU:-}" ]; then
    restore       # the last fsck.kr mutant is still applied: the T7 baseline needs the pristine tree
    cp "$FK" "$ORIG/kernel"
    restore_k() { restore; cp "$ORIG/kernel" "$FK"; }
    trap 'restore; restore_k; rm -rf "$ORIG"' EXIT
    t7_judge() {   # t7_judge name sections 'FAIL text prefix'
        local name="$1" secs="$2" want="$3" out
        out="$(env APEX_NO_HANDSET=1 APEX_ONLY="$secs" ./test.sh 2>&1)"
        if printf '%s\n' "$out" | grep -aq "^  FAIL: $want"; then
            echo "  $name: killed by $want"; KILLED=$((KILLED+1))
        else echo "  $name: SURVIVED ($(printf '%s\n' "$out" | tail -1 | cut -c1-100))"; SURV=$((SURV+1)); fi
    }
    restore_k
    T7B="$(env APEX_NO_HANDSET=1 APEX_ONLY=compile,arfs-integrity ./test.sh 2>&1)"
    if printf '%s\n' "$T7B" | tail -1 | grep -q ' 0 failed '; then echo "  T7 baseline: PASS"
    else echo "  T7 baseline: FAIL"; printf '%s\n' "$T7B" | grep -a '^  FAIL' | head -4; SURV=$((SURV+1)); fi
    OLD='            uint64 cr = fsck_run(FSCK_MODE_CHECK)' NEW='            uint64 cr = fsck_run(FSCK_MODE_FIX)' \
        python3 - "$FK" <<'PY' || { echo "  T7-1: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-1 fsck runs FIX" compile,arfs-integrity "fsck on a damaged virtio volume names the code"
    restore_k
    OLD='            uint64 fr = fsck_run(FSCK_MODE_FIX)' NEW='            uint64 fr = 0
            fs_repair()' \
        python3 - "$FK" <<'PY' || { echo "  T7-2: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-2 fsck fix runs fs_repair" compile,arfs-integrity "fsck on a damaged virtio volume names the code"
    restore_k
    OLD='    putsn("  fsck [fix]          check the volume; fix repairs it e2fsck-style (salvage, /lost+found)")
' NEW='' \
        python3 - "$FK" <<'PY' || { echo "  T7-3: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-3 the fsck help line is gone" compile,session "dispatchable but absent from help"
    restore_k
    OLD='            if fr != 0 { sh_err("fsck", fsck_fix_report(fr)) }' NEW='            if fr != 0 { putsn("fsck: not clean") }' \
        python3 - "$FK" <<'PY' || { echo "  T7-4: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-4 the not-clean path names no code" compile,arfs-integrity "fsck fix that cannot reconnect says not clean with a code"
    restore_k
    OLD='        if fk_is_finding(c) != 0 && fsck_recheck(c) != 0 { return c }      // MLC1' NEW='        if fk_is_finding(c) != 0 && fsck_count(c) != 0 { return c }' \
        python3 - "$FKF" <<'PY' || { echo "  T7-5: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-5 fsck_left_code ignores the closing re-check" compile,arfs-integrity "fsck fix that cannot reconnect says not clean with a code"
    restore_k
    OLD='    if code != E_FSCK_UNREADABLE && code != E_FSCK_ROOT_DAMAGED {' NEW='    if code != 0 {' \
        python3 - "$FKF" <<'PY' || { echo "  T7-6: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-6 a refusal claims a failed repair" compile,arfs-integrity "fsck fix that refuses names the refusal code"
    restore_k
    OLD='        if load8(args) != 0 && cstr_eq(args, "fix") == 0 { sh_usage("fsck [fix]")  return }
' NEW='' \
        python3 - "$FK" <<'PY' || { echo "  T7-7: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-7 fsck bogus runs a check" compile,arfs-integrity "fsck with an argument other than fix prints its usage line"
    restore_k
    OLD='            if cr != FSCK_ERR && cr != 0 { sh_err("fsck", E_FSCK_FOUND) }
' NEW='' \
        python3 - "$FK" <<'PY' || { echo "  T7-8: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T7-8 a check with findings does not name the next step" compile,arfs-integrity "fsck on a damaged virtio volume names the code and fix reconnects"
    restore_k
    # TASK 8 (final review round 2): test.sh's FMT_UNF source row pins, by identifier, 548's cause
    # (fs_mkfs_cause), the fail code and the E_MKFS_UNFLUSHED next step at all three format prompts:
    # fs format, crypt format (kernel.kr) and the phone's format command (begonia.kr). Each T8 mutant
    # breaks one of them and must turn that row red; the section is arfs-integrity alone (no boot).
    cp "$FB" "$ORIG/begonia"
    restore_b() { restore_k; cp "$ORIG/begonia" "$FB"; }
    trap 'restore; restore_b; rm -rf "$ORIG"' EXIT
    restore_b
    OLD='            if fs_mkfs_cause() != 0 { sh_err("crypt", fs_mkfs_cause()) }' NEW='' \
        python3 - "$FK" <<'PY' || { echo "  T8-1: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-1 crypt format prints no 548 cause" arfs-integrity "fs format, crypt format and the phone"
    restore_b
    OLD='sh_err("crypt", fs_mkfs_cause()) }' NEW='sh_err("crypt", ar_errno()) }' \
        python3 - "$FK" <<'PY' || { echo "  T8-2: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-2 crypt format prints errno as the cause" arfs-integrity "fs format, crypt format and the phone"
    restore_b
    OLD='            if fcode != 0 { sh_err("crypt", fcode) }
' NEW='' \
        python3 - "$FK" <<'PY' || { echo "  T8-3: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-3 crypt format names no fail code" arfs-integrity "fs format, crypt format and the phone"
    restore_b
    OLD='            if fcode == E_MKFS_UNFLUSHED {
' NEW='            if fcode == E_MKFS_UNFINISHED {
' \
        python3 - "$FK" <<'PY' || { echo "  T8-4: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-4 crypt format tells a 550 volume it has no filesystem" arfs-integrity "fs format, crypt format and the phone"
    restore_b
    OLD='        if fs_mkfs_cause() != 0 { sh_err("fs", fs_mkfs_cause()) }
' NEW='' \
        python3 - "$FK" <<'PY' || { echo "  T8-5: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-5 fs format prints no 548 cause" arfs-integrity "fs format, crypt format and the phone"
    restore_b
    OLD='        if fcode == E_MKFS_UNFLUSHED { putsn("fs: reboot to mount the new volume, or format again.") }
' NEW='' \
        python3 - "$FK" <<'PY' || { echo "  T8-6: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-6 fs format gives a 550 volume no next step" arfs-integrity "fs format, crypt format and the phone"
    restore_b
    OLD='                if fs_mkfs_cause() != 0 { beg_sh_err("ufs", "  its cause, error", fs_mkfs_cause()) }
' NEW='' \
        python3 - "$FB" <<'PY' || { echo "  T8-7: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-7 the phone format prints no 548 cause" arfs-integrity "fs format, crypt format and the phone"
    restore_b
    OLD='                if fcode == E_MKFS_UNFLUSHED { beg_sh_line("  the new volume mounts: `ufs mount rw` mounts it") }
' NEW='' \
        python3 - "$FB" <<'PY' || { echo "  T8-8: PATCH FAILED"; SURV=$((SURV+1)); }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    t7_judge "T8-8 the phone format gives a 550 volume no next step" arfs-integrity "fs format, crypt format and the phone"
    restore_b
fi
echo "=== $KILLED killed, $SURV survived or unjudged ==="
[ "$SURV" = 0 ]
