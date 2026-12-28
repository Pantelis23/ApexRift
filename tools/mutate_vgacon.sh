#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the text console's cheap path (arch/x86_64/vgacon_x86.kr, its wiring in kernel.kr
# and core/syscall.kr; perf-mem Task 2, Part C), judged by the rows test.sh's session section runs:
#   VC1  `contest`: vgacon leaves std's window bytes, row, column and CRTC cursor in all 9 cases, and
#        its batched serial line put 72 bytes on the wire in exactly ceil(72/depth) FIFO refills ("contest: OK")
#   VC2  that line reached the serial transcript whole
#   VC3a-VC3d  the source rules over kernel.kr's import closure (no std vga_ writer, no mention of the window's address bar cmd_vgacheck's read-back, every
#        direct cursor move followed by vc_cursor_set_elsewhere(), con_write and write() batched, both
#        launchers reset the batch)
# One TCG boot per mutant runs `contest`; the source rules are test.sh's own reader, cut out of it.
#
# THE MUTATION PHASE RUNS ONLY IN A SCRATCH COPY (git archive HEAD | tar -x): restore() is `cp orig $F`
# and would eat uncommitted edits in a live worktree, so it refuses while $DIR/.git exists.
# MUTATE_BASELINE_ONLY=1 stops after the baseline. A mutant that does not compile is NOT a kill; a
# kill counts only when the NAMED row is red.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
W="$(mktemp -d -p /var/tmp ax-vgacon-mut.XXXXXX)"
awk '/^VCOUT="\$\(python3 - "\$SRC"/{f=1;next} f&&/^PYEOF$/{exit} f' "$DIR/test.sh" > "$W/vc3.py"
[ -s "$W/vc3.py" ] || { echo "mutate_vgacon: cannot cut the VC3 reader out of test.sh"; exit 1; }
judge() {  # prints one line per row: "<row> ok|FAIL"
    if ! "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000 \
            "$DIR/kernel.kr" -o "$W/k.img" >"$W/k.log" 2>&1; then echo "COMPILE FAIL"; return; fi
    local out
    out="$(printf '\ncontest\npoweroff\n' | timeout 120 qemu-system-x86_64 -no-reboot -display none -serial stdio \
        -kernel "$W/k.img" 2>/dev/null | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g')"
    if printf '%s\n' "$out" | grep -qF "contest: OK"; then echo "VC1 ok"; else echo "VC1 FAIL"; fi
    if printf '%s\n' "$out" | grep -qF "contest-serial 0123456789012345678901234567890123456789012345678901234"; then
        echo "VC2 ok"; else echo "VC2 FAIL"; fi
    python3 "$W/vc3.py" "$DIR/kernel.kr" "$DIR/core/syscall.kr" "$DIR" | sed -n 's/^\(PASS\|FAIL\) \(VC3[abcd]\) .*/\2 \1/p' \
        | sed 's/ PASS$/ ok/'
}
echo "=== baseline ==="
B="$(judge)"
if printf '%s\n' "$B" | grep -q 'FAIL'; then echo "  baseline: FAIL"; printf '%s\n' "$B"; rm -rf "$W"; exit 1; fi
[ "$(printf '%s\n' "$B" | grep -c ' ok$')" = 6 ] || { echo "  baseline: not 6 rows"; printf '%s\n' "$B"; rm -rf "$W"; exit 1; }
echo "  baseline: PASS (6 rows ok)"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && { rm -rf "$W"; exit 0; }
if [ -e "$DIR/.git" ]; then
    echo "mutate_vgacon: $DIR/.git exists -- the mutation phase runs only in a git-archive scratch copy"
    rm -rf "$W"; exit 2
fi
FILES="arch/x86_64/vgacon_x86.kr arch/x86_64/arxsvc_x86.kr arch/x86_64/perf_x86.kr kernel.kr core/syscall.kr"
ORIG="$W/orig"
for f in $FILES; do mkdir -p "$ORIG/$(dirname "$f")"; cp "$DIR/$f" "$ORIG/$f"; done
restore() { local rf; for rf in $FILES; do cp "$ORIG/$rf" "$DIR/$rf"; done; }
trap 'restore; rm -rf "$W"' EXIT
KILLED=0; SURV=0; N=0
# mutate "<row> <name>" <file> 'old' 'new' ['old2' 'new2' ...]   (every pair applied to <file>)
mutate() {
    local name="$1" f="$2" out row="${1%% *}"
    shift 2
    N=$((N+1))
    restore
    while [ $# -ge 2 ]; do
        OLD="$1" NEW="$2" python3 - "$DIR/$f" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import os,sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read(); o=os.environ["OLD"]
assert s.count(o)==1, "matches %d times" % s.count(o)
open(p,'w',encoding='utf-8').write(s.replace(o,os.environ["NEW"]))
PY
        shift 2
    done
    out="$(judge)"
    if [ "$out" = "COMPILE FAIL" ]; then echo "  $name: DID NOT COMPILE (not a kill)"; SURV=$((SURV+1)); return; fi
    if printf '%s\n' "$out" | grep -q "^$row FAIL"; then
        echo "  $name: killed by $row ($(printf '%s\n' "$out" | grep -c ' FAIL$') row(s) red)"; KILLED=$((KILLED+1))
    else
        echo "  $name: SURVIVED ($row stayed green; red: $(printf '%s\n' "$out" | grep ' FAIL$' | cut -d' ' -f1 | tr '\n' ' '))"
        SURV=$((SURV+1))
    fi
}
mutate "VC1 the scroll never blanks the bottom row on the screen" arch/x86_64/vgacon_x86.kr \
'            store64(VGA_MEM + i, quad)
' ''
mutate "VC1 the scroll compares each word with the new row, not the old one" arch/x86_64/vgacon_x86.kr \
'        if nw != load64(VC_SHADOW + i) {' '        if nw != load64(VC_SHADOW + i + VGA_COLS * 2) {'
mutate "VC1 the blank row is grey on black, not the current attribute" arch/x86_64/vgacon_x86.kr \
'    uint64 cell = 32 | ((vga_cur_attr & 0xFF) << 8)' '    uint64 cell = 32 | (7 << 8)'
mutate "VC1 a stale shadow is scrolled without reloading it" arch/x86_64/vgacon_x86.kr \
'    if vc_valid == 0 { vc_reload() }
' ''
mutate "VC1 a cell is not mirrored into the shadow" arch/x86_64/vgacon_x86.kr \
'    if vc_valid != 0 { store16(VC_SHADOW + off, v) }
' ''
mutate "VC1 vc_end never moves the cursor" arch/x86_64/vgacon_x86.kr \
'    if vc_batch != 0 { return }
    vc_ser_room = 0
    if vc_cur_dirty != 0 {
        vc_cur_dirty = 0
        vc_n_cursor = vc_n_cursor + 1
        vga_sync_cursor()' '    if vc_batch != 0 { return }
    vc_ser_room = 0
    if vc_cur_dirty != 0 {
        vc_cur_dirty = 0
        vc_n_cursor = vc_n_cursor + 1'
mutate "VC1 a batch still moves the cursor per character" arch/x86_64/vgacon_x86.kr \
'    if vc_batch != 0 { vc_cur_dirty = 1  return }
' ''
mutate "VC1 unbatched characters leave the cursor behind" arch/x86_64/vgacon_x86.kr \
'    if vc_batch != 0 { vc_cur_dirty = 1  return }
    vc_n_cursor = vc_n_cursor + 1
    vga_sync_cursor()' '    vc_cur_dirty = 1'
mutate "VC1 a cursor set inside a batch is overridden at vc_end" arch/x86_64/vgacon_x86.kr \
'fn vc_cursor_set_elsewhere() { vc_cur_dirty = 0 }' 'fn vc_cursor_set_elsewhere() { }'
mutate "VC1 a tab goes through std's vga_putc" arch/x86_64/vgacon_x86.kr \
'        while i < n {
            vc_putc(32)' '        while i < n {
            vga_putc(32)'
mutate "VC1 the UART is treated as FIFO-less (a status read per byte)" arch/x86_64/vgacon_x86.kr \
'        if (inb(serial_port + 2) & 0xC0) == 0xC0 { vc_ser_depth = 16 }' '        if 0 != 0 { vc_ser_depth = 16 }'
mutate "VC1 the FIFO's room is never used up (writes past 16 after one read)" arch/x86_64/vgacon_x86.kr \
'    vc_ser_room = vc_ser_room - 1' '    vc_ser_room = vc_ser_room'
mutate "VC1 the FIFO is taken for 32 bytes" arch/x86_64/vgacon_x86.kr \
'{ vc_ser_depth = 16 }' '{ vc_ser_depth = 32 }'
mutate "VC1 a batched LF goes out without its CR" arch/x86_64/vgacon_x86.kr \
'    if c == 10 { vc_ser_byte(13) }
' ''
mutate "VC2 a batched byte is dropped once the FIFO is full" arch/x86_64/vgacon_x86.kr \
'    if vc_ser_room == 0 {
        uint64 spins = 0' '    if vc_ser_room == 0 {
        if vc_n_lsr > 0 { if vc_batch != 0 { vc_n_lsr = vc_n_lsr + 1  return } }
        uint64 spins = 0'
mutate "VC3a backend_clear clears through std's vga_clear" kernel.kr \
'    if gopcon_active() != 0 { gopcon_clear(); return }
    vc_clear()' '    if gopcon_active() != 0 { gopcon_clear(); return }
    vga_clear()'
mutate "VC3b backend_home leaves a batch's pending cursor move in place" kernel.kr \
'    vga_move_cursor(0, 0)
    vc_cursor_set_elsewhere()' '    vga_move_cursor(0, 0)'
mutate "VC3c the con_write syscall bypasses the batch" core/syscall.kr \
'    if n == 1  { return kcon_write(a1, a2) }' '    if n == 1  { return svc_con_write(a1, a2) }'
mutate "VC3c write() puts its bytes outside a batch" kernel.kr \
'    vc_begin()
    uint64 i = 0
    while i < len { putc(load8(buf + i)); i = i + 1 }' '    uint64 i = 0
    while i < len { putc(load8(buf + i)); i = i + 1 }'
mutate "VC1 vc_reset leaves a stranded batch open" arch/x86_64/vgacon_x86.kr \
'fn vc_reset() {
    vc_batch = 0' 'fn vc_reset() {
    vc_batch = vc_batch'
mutate "VC1 vc_reset leaves the cursor where the batch began" arch/x86_64/vgacon_x86.kr \
'    vc_batch = 0
    vc_ser_room = 0
    if vc_cur_dirty != 0 {
        vc_cur_dirty = 0
        vc_n_cursor = vc_n_cursor + 1
        vga_sync_cursor()' '    vc_batch = 0
    vc_ser_room = 0
    if vc_cur_dirty != 0 {
        vc_cur_dirty = 0
        vc_n_cursor = vc_n_cursor + 1'
mutate "VC3d ring3_run no longer resets the console batch" arch/x86_64/arxsvc_x86.kr \
'    vc_reset()          // no console batch survives a launch (arch/x86_64/vgacon_x86.kr)
' ''
mutate "VC3d the ring-0 launch no longer resets the console batch" kernel.kr \
'        vc_reset()      // no console batch survives a launch (arch/x86_64/vgacon_x86.kr)
' ''
mutate "VC3a another linked file stores to the text window" arch/x86_64/perf_x86.kr \
'fn perf_usage() { sh_usage(' 'fn perf_usage() { store16(VGA_MEM, 0x0741)  sh_usage('
mutate "VC3a another linked file clears through std's vga_clear" arch/x86_64/perf_x86.kr \
'fn perf_usage() { sh_usage(' 'fn perf_usage() { vga_clear()  sh_usage('
mutate "VC3a another linked file writes the window through a computed address" arch/x86_64/perf_x86.kr \
'fn perf_usage() { sh_usage(' 'fn perf_usage() { uint64 cell = 0xB8000 + 160  store16(cell, 0x0741)  sh_usage('
mutate "VC3a another linked file names the window in decimal" arch/x86_64/perf_x86.kr \
'fn perf_usage() { sh_usage(' 'fn perf_usage() { uint64 cell = 753664  store16(cell + 160, 0x0741)  sh_usage('
mutate "VC3a the allowed read-back in cmd_vgacheck starts writing the window" kernel.kr \
'    uint64 c0 = load8(cell) & 0xFF
' '    store8(cell + 160, 86)
    uint64 c0 = load8(cell) & 0xFF
'
mutate "VC3a a top-level static past cmd_vgacheck's brace carries the address to a writer" kernel.kr \
'    uint64 cell = 0xB8000 + (row * 80 + col) * 2
' '    uint64 cell = VGA_BASE_X + (row * 80 + col) * 2
' \
'fn cmd_systest() {' 'static uint64 VGA_BASE_X = 0xB8000
fn cmd_systest() {' \
'fn cmd_help() {' 'fn cmd_help() {
    store16(VGA_BASE_X, 0x0741)'
restore
echo "=== $KILLED killed, $SURV survived (of $N) ==="
[ "$SURV" = 0 ] && [ "$KILLED" = "$N" ]
