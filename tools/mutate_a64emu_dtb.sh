#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for a64emu's device tree and GIC identity registers.
#
# THE ROW THESE SUPPORT IS A BYTE-FOR-BYTE COMPARISON, which sounds unfalsifiable
# and is not. `arm64_preempt` under a64emu must produce the same transcript as
# under QEMU -- and a transcript is a list of PASS/FAIL rows, so a difference in
# either direction is a difference. What that does NOT tell you is whether the
# comparison is sensitive to the things just added: the tree and PIDR2 could
# both be wrong in ways that leave the transcript identical, because the test
# FALLS BACK to a hardcoded GIC address when the tree does not answer.
#
# That fallback is the whole reason this campaign exists. `gic-init` passes
# either way; only the row named "gic found in the device tree" can tell, and it
# is one line out of eighteen. Each mutant below breaks one thing and the
# comparison must stop agreeing.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F=tools/a64emu.kr

# THE SAME HAZARD mutate_a64emu_machine.sh GUARDS AGAINST: restore() below
# overwrites $F unconditionally, on every mutant and again on exit. It cannot
# tell a hand edit from its own mutation, so it refuses to start against a
# dirty $F unless told otherwise -- see that script's header for the incident
# this is guarding against.
if git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 \
   && ! git -C "$DIR" diff --quiet -- "$F" 2>/dev/null; then
    if [ -z "${MUTATE_ALLOW_DIRTY:-}" ]; then
        echo "refusing to run: $F has uncommitted changes." >&2
        echo "The snapshot below is taken FROM THE WORKING TREE, so changes present right now DO" >&2
        echo "survive a run that completes. Two things do not, and they are why this refuses:" >&2
        echo "  * any edit to $F made WHILE the campaign runs -- the snapshot predates it and" >&2
        echo "    restore() reverts it silently. A fix round lost a real fix exactly this way." >&2
        echo "  * a run killed before its EXIT trap, which leaves $F holding a mutation." >&2
        echo "Commit or stash first, or set MUTATE_ALLOW_DIRTY=1 and do not touch $F until it ends." >&2
        exit 1
    fi
    echo "MUTATE_ALLOW_DIRTY=1: running against a dirty $F. Its current contents are snapshotted and" >&2
    echo "restored, so they survive a completed run -- but do NOT edit $F until this finishes, and if" >&2
    echo "this is killed, run 'git diff -- $F' before trusting the tree." >&2
fi

W="$(mktemp -d)"
cp "$F" "$W/a64emu.orig"
restore() { cp "$W/a64emu.orig" "$F"; }
cleanup() {
    restore
    if ! cmp -s "$F" "$W/a64emu.orig"; then
        echo "WARNING: $F does NOT match its pre-campaign snapshot after the final restore()." >&2
        echo "Run 'git diff -- $F' before trusting anything in this tree." >&2
    fi
    rm -rf "$W"
}
trap cleanup EXIT
KILLED=0; SURVIVED=0

# A NO-OP MUST ABORT THE CAMPAIGN, NOT REPORT A SURVIVOR. Every mutant below
# used to check "did apply" by grepping for the text its own sed was supposed
# to leave behind -- which is exactly backwards when the anchor moves and the
# TARGET text was already present in the unmutated file for an unrelated
# reason. That is precisely what happened to M1: Task 1 changed
# `uint64 dtb = emu_dtb_build()` (unconditional) into a two-line
# machine-conditional form whose begonia branch is the literal text
# `uint64 dtb = 0` -- so after M1's sed found nothing to replace (a true
# no-op), its OWN guard (`grep -q 'uint64 dtb = 0'`) still matched, because
# that text was sitting right there in the baseline. The mutation never
# applied and the campaign could not tell: `run_case` then compared QEMU
# against an unmutated a64emu, which of course agreed, and a no-op reported
# as a SURVIVOR instead of aborting loudly. The fix is not a better anchor
# for M1 alone (anchors will keep moving as the file changes) -- it is to
# stop trusting "does the target text exist" and start checking "did the
# file's content actually change from the pristine snapshot". A hash
# comparison answers that regardless of what the mutation's own target text
# happens to look like.
ORIG_SHA="$(sha256sum "$F" | awk '{print $1}')"
check_applied() {
    local name="$1" cur
    cur="$(sha256sum "$F" | awk '{print $1}')"
    if [ "$cur" = "$ORIG_SHA" ]; then
        echo "  $name did NOT apply -- $F is byte-identical to the pristine original, so this mutant's anchor is stale" >&2
        exit 2
    fi
}

command -v qemu-system-aarch64 >/dev/null 2>&1 || { echo "no qemu-system-aarch64; skipping"; exit 0; }

run_case() {
    local name="$1"
    local out
    out="$(QEMU_SECS=25 EMU_STEPS=800000000 "$DIR/tools/emu-vs-qemu.sh" \
           "$DIR/tests/arm64_preempt.kr" 2>&1)"
    if printf '%s' "$out" | grep -q '^PASS:'; then
        echo "  $name: SURVIVED -- the two machines still agree"
        SURVIVED=$((SURVIVED+1))
    else
        # THE DIFFERING ROWS ARE THE DIAGNOSIS, and this reported "0 differing
        # lines" for every mutant on its first run: emu-vs-qemu.sh INDENTS its
        # diff by four spaces, and the pattern was anchored at the start of the
        # line. Six kills that all said the same uninformative thing, which is
        # indistinguishable from six kills for the wrong reason -- the third
        # time this session that a campaign's reporting hid what it had found.
        echo "  $name: killed ($(printf '%s' "$out" | grep -cE '^ *[<>]') differing lines)"
        printf '%s\n' "$out" | grep -E '^ *[<>]' | head -4 | sed 's/^/    /'
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline ==="
restore
run_case_base() {
    local out
    out="$(QEMU_SECS=25 EMU_STEPS=800000000 "$DIR/tools/emu-vs-qemu.sh" \
           "$DIR/tests/arm64_preempt.kr" 2>&1)"
    printf '%s' "$out" | grep -q '^PASS:'
}
if run_case_base; then echo "  baseline: PASS"; else echo "  baseline: FAIL -- a clean tree does not agree"; exit 1; fi
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# M1 -- no device tree at all, EVEN UNDER virt. The guest's scan finds
# nothing, `dtb at 0`, and the row that names the tree fails while every
# other row still passes on the hardcoded fallback. The anchor is the
# machine-conditional form Task 1 left behind
# (`if emu_machine_id != EMU_MACHINE_BEGONIA { dtb = emu_dtb_build() }`),
# mutated so virt never builds one either -- NOT the old unconditional
# `uint64 dtb = emu_dtb_build()`, which no longer exists as a line on its own
# (begonia's branch already declares `uint64 dtb = 0` unconditionally, which
# is why the old anchor's own "did it apply" check could be fooled by text
# that was there anyway -- see the comment on check_applied above).
echo "=== M1: the emulator builds no device tree ==="
restore
sed -i 's|^    if emu_machine_id != EMU_MACHINE_BEGONIA { dtb = emu_dtb_build() }$|    if emu_machine_id != EMU_MACHINE_BEGONIA { dtb = 0 }|' "$F"
check_applied M1
run_case M1

# M2 -- the tree is there and the CONTROLLER does not identify itself. This is
# the exact bug that made a correct tree look like a missing one for a month.
# The dispatch grew a devlog call since this mutant was written, so the
# anchor is the whole three-line block (matched on the "gicd" log tag to stay
# clear of the GICR block below it, which returns the identical value).
echo "=== M2: GICD_PIDR2 reads zero ==="
restore
python3 - "$F" <<'M2PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''        if a - EMU_GICD_BASE == EMU_GIC_PIDR2 {
            emu_dlog("gicd", a - EMU_GICD_BASE, 0, EMU_GIC_PIDR2_V3, "PIDR2: arch rev 3, this frame IS a GICv3")
            return EMU_GIC_PIDR2_V3
        }'''
new = '''        if a - EMU_GICD_BASE == EMU_GIC_PIDR2 {
            emu_dlog("gicd", a - EMU_GICD_BASE, 0, 0, "PIDR2: mutated to zero (M2)")
            return 0
        }'''
assert s.count(old) == 1, "M2 anchor moved"
open(p, 'w').write(s.replace(old, new, 1))
M2PY
check_applied M2
run_case M2

# M3 -- the redistributor does not identify itself, so the per-core search walks
# an array of frames that all look like empty space. Same story as M2: the
# anchor is the whole block, matched on the "gicr" log tag.
echo "=== M3: GICR_PIDR2 reads zero ==="
restore
python3 - "$F" <<'M3PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''    if off == EMU_GIC_PIDR2 {
        emu_dlog("gicr", off, 0, EMU_GIC_PIDR2_V3, "PIDR2: arch rev 3, this frame IS a GICv3")
        return EMU_GIC_PIDR2_V3
    }'''
new = '''    if off == EMU_GIC_PIDR2 {
        emu_dlog("gicr", off, 0, 0, "PIDR2: mutated to zero (M3)")
        return 0
    }'''
assert s.count(old) == 1, "M3 anchor moved"
open(p, 'w').write(s.replace(old, new, 1))
M3PY
check_applied M3
run_case M3

# M4 -- RAM back to 256 MiB. The guest's EL0 arena starts one byte past the end,
# arena_heap_init takes an external abort, and the run dies four rows in. This is
# what the tree was blamed for.
echo "=== M4: the machine is 256 MiB again ==="
restore
sed -i 's|^static uint64 EMU_RAM_SIZE = 536870912$|static uint64 EMU_RAM_SIZE = 268435456|' "$F"
check_applied M4
run_case M4

# M5 -- the tree's reg carries one address/size pair instead of two. It parses,
# it is the right node, and a64_gic_init_fdt refuses it rather than taking the
# distributor's SIZE for the redistributor's BASE.
echo "=== M5: the intc reg has half the cells ==="
restore
sed -i 's|    emu_dtb_prop_reg2("reg", EMU_GICD_BASE, EMU_GICD_SIZE, EMU_GICR_BASE, EMU_GICR_SIZE)|    emu_dtb_prop_reg1("reg", EMU_GICD_BASE, EMU_GICD_SIZE)|' "$F"
check_applied M5
run_case M5

# M6 -- the tree is written little-endian. A flattened device tree is
# big-endian on every machine, and this one is assembled on a little-endian host
# for a little-endian guest, so byte order exists in exactly one place and
# nothing else in the emulator would catch it.
echo "=== M6: the tree is little-endian ==="
restore
python3 - "$F" <<'M6PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = """fn emu_dtb_be32(uint64 v) {
    emu_dtb_u8(v >> 24)
    emu_dtb_u8(v >> 16)
    emu_dtb_u8(v >> 8)
    emu_dtb_u8(v)
}"""
new = """fn emu_dtb_be32(uint64 v) {
    emu_dtb_u8(v)
    emu_dtb_u8(v >> 8)
    emu_dtb_u8(v >> 16)
    emu_dtb_u8(v >> 24)
}"""
assert s.count(old) == 1, "M6 anchor moved"
open(p, 'w').write(s.replace(old, new, 1))
M6PY
check_applied M6
run_case M6

restore
echo "=== $KILLED killed / $SURVIVED survived ==="
[ "$SURVIVED" -eq 0 ]
