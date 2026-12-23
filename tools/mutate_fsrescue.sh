#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for core/fsrescue.kr, judged by tools/check_fsrescue.sh on the host.
#
# A kill is a row that went red. A mutant that only crashes the program, or does not compile,
# proves nothing about the rows and is counted against the campaign.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F="$DIR/core/fsrescue.kr"
F_META="$DIR/tools/rescue_meta.py"
F_ARFS="$DIR/core/arfs.kr"
ORIG="$(mktemp -d)"; cp "$F" "$ORIG/kr"; cp "$F_META" "$ORIG/py"; cp "$F_ARFS" "$ORIG/arfs"
restore() { cp "$ORIG/kr" "$F"; cp "$ORIG/py" "$F_META"; cp "$ORIG/arfs" "$F_ARFS"; }
trap 'restore; rm -rf "$ORIG"' EXIT
KILLED=0; SURV=0
echo "=== baseline ==="
OUT="$(bash tools/check_fsrescue.sh)" || { echo "  baseline: FAIL"; echo "$OUT"; exit 1; }
echo "  baseline: PASS"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0
# mutate "name" 'old' 'new' patches $F; mutate "$F_META" "name" 'old' 'new' patches that file.
mutate() {
    local file="$F"
    if [ $# = 4 ]; then file="$1"; shift; fi
    local name="$1" old="$2" new="$3" out
    restore
    OLD="$old" NEW="$new" python3 - "$file" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
    out="$(bash tools/check_fsrescue.sh)"
    if printf '%s\n' "$out" | grep -q '^  FAIL: .*: '; then
        echo "  $name: killed ($(printf '%s\n' "$out" | grep -m1 '^  FAIL: ' | cut -c9-100))"; KILLED=$((KILLED+1))
    else echo "  $name: SURVIVED ($(printf '%s\n' "$out" | tail -1))"; SURV=$((SURV+1)); fi
}
mutate "R1 a block 0 with something in it is accepted" 'if load64(SB_BUF + i) != 0 { return rsc_refuse' 'if load64(SB_BUF + i) == 1 { return rsc_refuse'
mutate "R2 only the first half of block 0 is looked at" '    while i < BLOCK_SIZE {
        if load64(SB_BUF' '    while i < 2048 {
        if load64(SB_BUF'
mutate "R3 inode 0's marker is not checked" 'if load32(INO_BUF) != 0xFF {' 'if load32(INO_BUF) == 0x12345 {'
mutate "R4 the root's type is not checked" 'if in_type(pr) != 2 {' 'if in_type(pr) == 99 {'
mutate "R5 the root's first block is not checked" 'if in_direct(pr, 0) != dstart {' 'if in_direct(pr, 0) == 1 {'
mutate "R6 a journal header is enough without its blocks" 'if used != JFS_JOURNAL_BLKS {' 'if used == 1000 {'
mutate "R7 a pending transaction is ignored" 'if state != JFS_STATE_EMPTY {' 'if state == 77 {'
mutate "R8 the journal is never recorded" '        sb_journal_blks  = JFS_JOURNAL_BLKS
    }' '    }'
mutate "R9 an unreadable bitmap passes" 'if clean == 0 && fsck_leaked == 0' 'if clean == 5 && fsck_leaked == 0'
mutate "R10 unreadable metadata passes" 'if fsck_unreadable != 0 {' 'if fsck_unreadable == 1000 {'
mutate "R11 a pointer out of range passes" 'if fsck_oor != 0      {' 'if fsck_oor == 1000   {'
mutate "R12 a shared block passes" 'if fsck_cross != 0    {' 'if fsck_cross == 1000 {'
mutate "R13 a used block marked free passes" 'if fsck_unmarked != 0 {' 'if fsck_unmarked == 70000 {'
mutate "R14 journal blocks without a header pass" 'if magic == 0 && used == JFS_JOURNAL_BLKS &&' 'if magic == 7 && used == JFS_JOURNAL_BLKS &&'
mutate "R15 the directory tree is not judged" 'if rsc_dirs_agree() == 0 {' 'if rsc_dirs_agree() == 7 {'
mutate "R16 a double-indirect file does not ask for version 2" 'if in_dindirect(pd) != 0 { rsc_version = 2 }' ''
mutate "R17 the version is always 2" '    rsc_version = 1
' '    rsc_version = 2
'
mutate "R18 an unknown inode type passes" 'if t != 1 && t != 2 { good = 0 }' ''
mutate "R19 a name past the table passes" 'if n >= sb_inode_count { good = 0 } else {' 'if n >= sb_inode_count { } else {'
mutate "R20 a name for a free inode passes" 'if inode_read(n, pc) == 0 { good = 0 }' ''
mutate "R21 an entry with no name passes" 'if load8(DIR_BUF + e + 4) == 0 { good = 0 }' ''
mutate "R22 a directory that is not itself passes" 'if load32(DIR_BUF) != i { good = 0 }' ''
mutate "R23 unnamed files are not counted" 'rsc_orphans = rsc_orphans + 1' 'rsc_orphans = rsc_orphans'
mutate "R24 the write runs without a check" '    if rsc_checked == 0 { return ar_set_err(E_RESCUE_EVIDENCE) }
    rsc_checked = 0' '    rsc_checked = 0'
mutate "R25 one check serves two writes" '    rsc_checked = 0
    fs_ready = 0
    if sb_journal_blks' '    fs_ready = 0
    if sb_journal_blks'
mutate "R26 the check writes" '    rsc_checked = 1
' '    rsc_checked = 1
    bd_write_block(0, SB_BUF)
'
mutate "R27 no read-back" 'if load64(DATA_BUF + k) != load64(SB_BUF + k) {' 'if k == 9999 {'
mutate "R28 no nonce for a journalled volume" 'sb_format_nonce = h | 1' 'sb_format_nonce = 0'
mutate "R29 the journal's place is not written" 'store32(SB_BUF + SB_JOURNAL_START, sb_journal_start)' 'store32(SB_BUF + SB_JOURNAL_START, 0)'
mutate "R30 the bitmap count is always 1" 'store32(SB_BUF + SB_BITMAP_BLKS,   sb_bitmap_blks)' 'store32(SB_BUF + SB_BITMAP_BLKS,   1)'
mutate "R31 a second block is written" 'if bd_write_block(0, SB_BUF) == 0 { return 0 }' 'if bd_write_block(0, SB_BUF) == 0 { return 0 }
    bd_write_block(32000, SB_BUF)'
mutate "R32 it mounts from memory without a check" '    if rsc_checked == 0 { return ar_set_err(E_RESCUE_EVIDENCE) }
    bmp_resident' '    bmp_resident'
mutate "R45 a rescue leaves an old working directory valid" '    fs_mount_gen = fs_mount_gen + 1
' ''
mutate "R33 the save leaves out indirect blocks" '            rsc_note(in_indirect(pm))
' ''
mutate "R34 the save leaves out the second level" 'rsc_note(load32(DATA_BUF + k))' 'rsc_note(0)'
mutate "R35 the save leaves out directories" 'if in_type(pm) == 2 {' 'if in_type(pm) == 22 {'
mutate "R36 the save leaves out the journal header" '    rsc_note(sb_total - JFS_JOURNAL_BLKS)
' ''
mutate "R37 a saved line is shifted" 'store8(RSC_LINE + k * 2 + 1, rsc_hex(v & 15))' 'store8(RSC_LINE + k * 2 + 1, rsc_hex(v >> 4))'
mutate "R38 an unreadable block is saved as zeros" 'if bd_read_block(blk, DATA_BUF) == 0 { puts("UNREADABLE ")' 'if bd_read_block(blk, DATA_BUF) == 9 { puts("UNREADABLE ")'
mutate "R39 the directory walk is not bounded when listing" 'if nblk > RSC_DIR_BLKS { nblk = 0 }' 'if nblk > sb_total { nblk = 0 }'
mutate "R40 the directory walk is not bounded when checking" 'if nblk == 0 || nblk > RSC_DIR_BLKS {' 'if nblk == 99999 {'
mutate "R44 a full directory is refused" 'RSC_DIR_BLKS = 12' 'RSC_DIR_BLKS = 11'
mutate "R41 listing never ticks" '        fsck_tick()
        i = i + 1
    }
    return rsc_n' '        i = i + 1
    }
    return rsc_n'
mutate "R42 the directory check never ticks" '        fsck_tick()
        i = i + 1
    }
    rsc_orphans = 0' '        i = i + 1
    }
    rsc_orphans = 0'
mutate "$F_ARFS" "R43 fsck never ticks" '        fsck_tick()
        i = i + 1' '        i = i + 1'
mutate "$F_META" "P1 a size too big is not noticed" 'if len(have) != need:' 'if len(have) > need:'
mutate "$F_META" "P2 blocks past the size are not noticed" 'if past:' 'if len(past) > 1:'
mutate "$F_META" "P3 an indirect block past the size is not noticed" 'elif tier and need <= tier:' 'elif tier and need > tier:'
mutate "$F_META" "P4 two names are not noticed" 'if len(names.get(i, [])) > 1:' 'if len(names.get(i, [])) > 2:'
mutate "$F_META" "P5 a name twice is not noticed" 'if len(ns) > 1:' 'if len(ns) > 2:'
mutate "$F_META" "P6 a wrong parent is not noticed" 'and up.get(n) != w[0]:' 'and up.get(n) is None:'
mutate "$F_META" "P7 the parent of the root is not noticed" 'if 1 in inode and up.get(1) != 1:' 'if 1 in inode and up.get(1) is None:'
mutate "$F_META" "P8 a warning changes the verdict" 'sys.exit(1 if out else 0)' 'sys.exit(1 if out or warn else 0)'
mutate "$F_META" "P9 the second level is laid out wrong" 'at[1036 + q * 1024 + k] = b' 'at[1036 + q + k] = b'
mutate "$F_META" "P10 a directory bigger than its blocks agrees" ' or size // BS > 12:' ':'
mutate "$F_META" "P14 a full directory disagrees" ' or size // BS > 12:' ' or size // BS > 11:'
mutate "$F_META" "P11 a changed size is not listed" 'elif new[n] != old[n]:' 'elif new[n][0] != old[n][0]:'
mutate "$F_META" "P12 a missing file is not listed" '                out.append("%s: gone since: %s" % (d, n))' '                pass'
mutate "$F_META" "P13 other output is read as ls" '            cur = None
            if cmd' '            if cmd'
restore
echo "=== $KILLED killed, $SURV survived ==="
[ "$SURV" -eq 0 ]
