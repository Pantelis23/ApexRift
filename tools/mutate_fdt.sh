#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# Mutation testing for the arch/arm64/fdt.kr witness.
#
# WHY. test-fdt.sh went green on its second run and stayed green. That is exactly
# the situation this project treats as suspect: fifteen rows that all pass tell
# you nothing until you know that each one CAN fail. A row that cannot fail is not
# a test, it is a comment -- and on the phone the difference is a dark screen.
#
# Each mutation below breaks one specific thing arch/arm64/fdt.kr claims to do. Every one must
# be KILLED (test-fdt.sh must fail). A SURVIVOR names an unwitnessed claim; a NO-OP
# means the sed pattern went stale and the "kill" was fictional -- which is why the
# file's md5 is compared before and after every patch. That check exists because a
# stale pattern once produced a clean sweep of false survivors in this tree, and
# the same mistake in the other direction produces false KILLS, which look like
# success.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$DIR/arch/arm64/fdt.kr"
BAK="$(mktemp)"
cp "$SRC" "$BAK"
trap 'cp "$BAK" "$SRC"; rm -f "$BAK"' EXIT

run() { FDT_POLL=150 "$DIR/test-fdt.sh" >/dev/null 2>&1; }

echo "=== baseline (must PASS, or every kill below is meaningless) ==="
if run; then echo "  baseline: PASS"; else echo "  baseline: FAIL -- fix before mutating"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline fails prints nothing and
# stops -- which is how this one stayed broken for two commits after RSA verification landed
# and its "an RSA certificate is refused" row stopped being true. The hard gate runs every
# campaign this far and no further, so a stale expectation is caught in minutes instead of
# whenever someone next sits through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

killed=0; survived=0; noop=0
mutate () {  # mutate <name> <python-expression-file-edit>
    local name="$1"; shift
    cp "$BAK" "$SRC"
    local before; before=$(md5sum "$SRC" | cut -d' ' -f1)
    python3 - "$SRC" "$@" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
old, new = sys.argv[2], sys.argv[3]
p.write_text(s.replace(old, new, 1))
PYEOF
    local after; after=$(md5sum "$SRC" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then
        echo "  NO-OP:    $name  (pattern stale -- NOT a kill)"
        noop=$((noop+1)); return
    fi
    if run; then
        echo "  SURVIVED: $name"
        survived=$((survived+1))
    else
        echo "  killed:   $name"
        killed=$((killed+1))
    fi
}

echo "=== mutations ==="

# The bug this witness actually found. If removing the fix does not fail the
# suite, the suite never covered the bug.
mutate "empty needle no longer matches the root" \
    'if load8(needle) == 0 { return 1 }' \
    'if load8(needle) == 99999 { return 1 }'

# Byte order. A reversed be32 still returns a number.
mutate "fdt_be32 reads little-endian" \
    'return (load8(p) << 24) | (load8(p + 1) << 16) | (load8(p + 2) << 8) | load8(p + 3)' \
    'return (load8(p + 3) << 24) | (load8(p + 2) << 16) | (load8(p + 1) << 8) | load8(p)'

# be64's halves swapped: the phone's framebuffer address is read exactly this way.
mutate "fdt_be64 swaps its halves" \
    'return (fdt_be32(p) << 32) | fdt_be32(p + 4)' \
    'return (fdt_be32(p + 4) << 32) | fdt_be32(p)'

# A match leaking into child nodes -- the row added specifically for this.
mutate "match leaks into descendant nodes" \
    'if depth == match_depth {
                    if fdt_streq(strings + noff, prop) != 0 {' \
    'if depth >= match_depth {
                    if fdt_streq(strings + noff, prop) != 0 {'

# The scan stops verifying the model and takes the first tree it finds.
mutate "scan_model ignores its needle" \
    'if fdt_contains(m, needle) != 0 { return p }' \
    'if fdt_contains(m, needle) == 0 { return p }'

# Substring matching always succeeds.
mutate "fdt_contains always matches" \
    '    if load8(needle) == 0 { return 1 }
    uint64 i = 0' \
    '    if load8(needle) == 0 { return 1 }
    return 1
    uint64 i = 0'

# The bound that keeps a corrupt length from being walked as data.
mutate "property length no longer bounded by the blob" \
    'if (val + plen) > limit { return 0 }' \
    'if (val + plen) > 0xFFFFFFFFFFFFFFF0 { return 0 }'

# The magic check: without it any address is a device tree.
mutate "fdt_valid accepts any magic" \
    'if fdt_be32(blob) != FDT_MAGIC { return 0 }' \
    'if fdt_be32(blob) == 0x12345678 { return 0 }'

# Property-name comparison always succeeds: the first property of the node wins.
mutate "fdt_streq always equal" \
    '    uint64 i = 0
    while 1 == 1 {
        uint64 ca = load8(a + i)' \
    '    return 1
    uint64 i = 0
    while 1 == 1 {
        uint64 ca = load8(a + i)'

# The caller's default is dropped on a miss.
mutate "fdt_u32 returns 0 instead of the default" \
    'uint64 v = fdt_find_prop(blob, node_needle, prop)
    if v == 0 { return dflt }' \
    'uint64 v = fdt_find_prop(blob, node_needle, prop)
    if v == 0 { return 0 }'

# Node-name padding: without realignment the walk desyncs on the next token.
mutate "node name padding not realigned" \
    'p = p + n + 1
            // Records are 4-byte aligned; the name is padded to the boundary.
            while (p - blob) % 4 != 0 { p = p + 1 }' \
    'p = p + n + 1'

# Property-value padding, the same hazard one token later.
mutate "property value padding not realigned" \
    'p = p + plen
            while (p - blob) % 4 != 0 { p = p + 1 }' \
    'p = p + plen'

# The strings block and the struct block confused: property names become garbage.
mutate "strings block read from the struct offset" \
    'uint64 strings = blob + fdt_off_strings(blob)' \
    'uint64 strings = blob + fdt_off_struct(blob)'

# The token budget collapsed: nothing is ever found.
mutate "token budget of one" \
    'static uint64 FDT_MAX_TOKENS  = 200000' \
    'static uint64 FDT_MAX_TOKENS  = 1'

# A match that ends at the first END_NODE, not its own: the root's properties are
# abandoned as soon as any node closes.
mutate "match ends at the wrong END_NODE" \
    'if depth == match_depth { in_match = 0 }' \
    'if depth >= 0 { in_match = 0 }'

# The reported property length, which the pl011 row checks explicitly.
mutate "fdt_prop_len always zero" \
    'fn fdt_prop_len() -> uint64 { return fdt_last_len }' \
    'fn fdt_prop_len() -> uint64 { return 0 }'

# The stride parameter ignored in favour of a fixed step.
mutate "scan stride ignored" \
    '        if fdt_valid(p) != 0 { return p }
        p = p + stride' \
    '        if fdt_valid(p) != 0 { return p }
        p = p + 1048576'

echo "=== killed=$killed survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
