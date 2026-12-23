#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# check_adopt.sh -- does begonia's kernel drop the stale cache lines of a kernel swap?
#
# WHAT IT JUDGES. beg_adopt_caches (boards/begonia/begonia.kr), under tools/a64emu.kr's
# model of the moment the D-cache comes on (see "what the cache held across a kernel swap"
# there). Entered by each party that can hand the phone over, the kernel must drop exactly
# the lines it should: one missed can bring the wedge back, one too many can destroy the
# bootloader's only good copy of a byte, or the crash record. And with an old kernel's L2
# table still cached on the page where this kernel has its L1 table -- the jump that wedged
# the phone -- the DMA window must come out Device (MAIR 0x04), not write-back (0xFF).
#
# THE CONTROLS RUN THE SAME IMAGE WITH `dc ivac` DOING NOTHING. They must go wrong, or the
# model proves nothing about the runs that go right.
#
# WHAT IT CANNOT SHOW: refills, other cores, dirty lines LK leaves, barriers, timing. The
# phone has to.
#
# It needs no phone image: the kernel alone, compiled here. Every run stops just after the
# MMU is on, about 50 M instructions, and the runs go side by side.
# Prints one "  PASS: adopt-... " or "  FAIL: adopt-... " line per row and exits 1 on a FAIL.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
EXPECT_ROWS=10
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
rows=0; bad=0
row() {  # $1 = id and text, $2 = 0 when good, $3 = what was seen
    rows=$((rows+1))
    if [ "$2" = 0 ]; then echo "  PASS: $1"; else echo "  FAIL: $1"; printf '%s\n' "$3" | head -14 | sed 's/^/      /'; bad=1; fi
}
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/a64emu.kr" -o "$W/emu" >"$W/cc" 2>&1 \
    || { echo "  FAIL: adopt-build tools/a64emu.kr does not compile"; exit 1; }
"$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
    --stack-top=0x41000000 --load-addr=0x40080000 "$DIR/boards/begonia/begonia.kr" -o "$W/k" >"$W/cc" 2>&1 \
    || { echo "  FAIL: adopt-build boards/begonia/begonia.kr does not compile"; exit 1; }
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/tablepages.kr" -o "$W/tp" >"$W/cc" 2>&1 \
    || { echo "  FAIL: adopt-build tools/tablepages.kr does not compile"; exit 1; }
PAGES="$("$W/tp" "$W/k")"
L1="$(printf '%s\n' "$PAGES" | sed -n 's/^l1 \(0x[0-9a-f]*\)$/\1/p')"
VEC="$(printf '%s\n' "$PAGES" | sed -n 's/^vectors \(0x[0-9a-f]*\)$/\1/p')"
VEC="$(printf '0x%08x' $(( ${VEC:-0} & ~4095 )))"       # the page they are on
[ -n "$L1" ] && [ "$VEC" != 0x00000000 ] || { echo "  FAIL: adopt-pages no table page or vector page read from the image: $PAGES"; exit 1; }

# KX MMOK (4B58204D4D4F4B) is the first tag with the caches on. The two runs over the
# vector page have no tag to stop at -- the control dies on the way -- so they get a budget
# that reaches the first readers of that page.
run() { local n="$1"; shift; timeout 300 "$W/emu" --machine=begonia "$@" "$W/k" 40080000 "$STEPS" >/dev/null 2>"$W/$n" & }
STEPS=70000000; MMOK=--until-hlog=0x4B58204D4D4F4B
run jump $MMOK --entry=jump --cachecheck
run lk   $MMOK --entry=lk --cachecheck
run live $MMOK --entry=live --cachecheck
run none $MMOK --cachecheck
run sj   $MMOK --entry=jump --stale=l1
run sl   $MMOK --entry=lk --stale=l1
run sc   $MMOK --entry=jump --stale=l1 --drop-ivac
run vj   --entry=jump --stale="$VEC"
run vc   --entry=jump --stale="$VEC" --drop-ivac
wait

ivac() { sed -n 's/^  cache  ivac //p' "$W/$1" | tr '\n' ' ' | sed 's/ $//'; }
ok() { grep -q 'handoff tag reached' "$W/$1"; }
TABLES="$(printf '0x%08x-0x%08x' $((L1)) $((L1 + 8192)))"
# The review's table, written out: a range changed in the kernel has to be changed here too.
JUMP="0x40080000-0x41000000 0x42000000-0x42010000 0x4d090000-0x4d090840 0x4d0a0000-0x4d0a0040 0x4d0d0000-0x4d0d00c0 0x4d0e0000-0x4d0e0040"

ok jump && grep -q '^  cache  mmu-on 1  uncovered 0  ' "$W/jump"
row "adopt-covered after a jump, every line written with the caches off was dropped" $? "$(grep '^  cache' "$W/jump")"
ok jump && [ "$(ivac jump)" = "$JUMP" ]
row "adopt-exact after a jump, nothing else was dropped" $? "wanted $JUMP
got    $(ivac jump)"
ok lk && [ "$(ivac lk)" = "$TABLES" ]
row "adopt-lk after the bootloader, only the two table pages are dropped" $? "wanted $TABLES
got    $(ivac lk)"
ok none && [ "$(ivac none)" = "$TABLES" ]
row "adopt-unknown entered by a stranger, only the two table pages are dropped" $? "wanted $TABLES
got    $(ivac none)"
ok live && [ -z "$(ivac live)" ]
row "adopt-live entered from a running kernel, nothing is dropped" $? "$(ivac live)"
ok sj && grep -q '^  stale  page '"$L1"'  walks 0  .*window-attr 0x00000004$' "$W/sj"
row "adopt-stale-l1 the old L2 under the new L1: the walker never sees it, the DMA window is Device" $? "$(grep '^  stale' "$W/sj")"
ok sl && grep -q '^  stale  page '"$L1"'  walks 0  .*window-attr 0x00000004$' "$W/sl"
row "adopt-stale-lk the same on a bootloader's boot" $? "$(grep '^  stale' "$W/sl")"
grep -q '^  stale  page '"$VEC"'  walks 0  reads 0  ' "$W/vj"
row "adopt-stale-vectors the old L2 under the vector statics: no read sees it" $? "$(grep '^  stale' "$W/vj")"
grep -q '^  stale  .*  walks [1-9].*window-attr 0x000000ff$' "$W/sc" && grep -q '^  stale  .*  reads [1-9]' "$W/vc"
row "adopt-control with dc ivac doing nothing, the window is write-back and the statics read stale" $? "$(grep -h '^  stale' "$W/sc" "$W/vc")"

# THE PAGE RULE, on this kernel and on the same bytes with the fix's words blanked, which is
# what an image without the fix looks like to the tool.
WORDS="stale lines dropped in us"
LC_ALL=C sed "s/$WORDS/$(printf '%s' "$WORDS" | tr 'a-z ' 'x')/" "$W/k" > "$W/old"
head -c 900 "$W/k" > "$W/cut"
rule() { "$W/tp" "$@" > "$W/rule"; echo "$? $(grep -c '^WARNING' "$W/rule") $(grep -o 'L1 table is\|vector statics are' "$W/rule" | tr '\n' ' ')"; }
hx() { printf '0x%x' $(( $1 )); }
GOT="$(rule "$W/old" "$(hx "L1 - 4096")")|$(rule "$W/old" "$(hx "VEC - 4096")")|$(rule "$W/old" "$L1")|$(rule "$W/k" "$(hx "L1 - 4096")")|$(rule "$W/cut" "$L1")|$(rule "$W/old" none)"
[ "$GOT" = "3 1 L1 table is |3 1 vector statics are |0 0 |0 0 |2 0 |2 0 " ]
row "adopt-page-rule an image without the fix is warned about on both failing jumps and no other; one with it never; an unreadable one is an error" $? "$GOT"
[ "$rows" = "$EXPECT_ROWS" ] || { echo "  FAIL: adopt-rows $rows rows ran, EXPECT_ROWS is $EXPECT_ROWS"; bad=1; }
exit $bad
