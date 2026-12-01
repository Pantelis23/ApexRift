#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# Mutation testing for field25519.kr and x25519.kr.
#
# WHY. The X25519 gate went green and matches RFC 7748 and OpenSSL on eight values.
# That is necessary and not sufficient: it says nothing about whether each row can
# FAIL. And this code has already demonstrated the danger -- the first ladder was
# wrong in a way that agreed with itself, so every internal check passed.
#
# Each mutation below breaks one specific claim. Every one must be KILLED. A
# SURVIVOR names a claim nothing checks; a NO-OP means the pattern went stale and
# the "kill" was fictional, which is why the file's md5 is compared before and after
# every patch.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/field25519.kr"
X="$DIR/crypto/x25519.kr"
REF="$DIR/build-net/x25519_ref.txt"
IMG="$DIR/build-mut.img"
FBAK="$(mktemp)"; XBAK="$(mktemp)"
cp "$F" "$FBAK"; cp "$X" "$XBAK"
trap 'cp "$FBAK" "$F"; cp "$XBAK" "$X"; rm -f "$FBAK" "$XBAK" "$IMG"' EXIT

mkdir -p "$DIR/build-net"
python3 "$DIR/tools/x25519_ref.py" > "$REF" 2>/dev/null || { echo "reference unavailable"; exit 1; }

# Does the current source reproduce every reference value AND the field rows?
run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\nf25test\nx25519test\npoweroff\n' | timeout 90 qemu-system-x86_64 \
        -m 1024 -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "X25519TEST DONE" || return 1
    printf '%s' "$out" | grep -qF "F25TEST DONE" || return 1
    while read -r _ n h; do
        printf '%s' "$out" | grep -qF "x25519 ${n%:}: $h" || return 1
    done < "$REF"
    # The field rows the gate asserts.
    printf '%s' "$out" | grep -qF "f25 p: 0000000000000000000000000000000000000000000000000000000000000000" || return 1
    printf '%s' "$out" | grep -qF "f25 pp1: 0100000000000000000000000000000000000000000000000000000000000000" || return 1
    printf '%s' "$out" | grep -qF "f25 invmul: 0100000000000000000000000000000000000000000000000000000000000000" || return 1
    printf '%s' "$out" | grep -qF "f25 zero_sub_one: ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f" || return 1
    printf '%s' "$out" | grep -qF "x25519 lowu_zero: 1" || return 1
    printf '%s' "$out" | grep -qF "x25519 k1_zero: 0" || return 1
    # The three rows added BECAUSE of this campaign. They must be checked here too,
    # or the mutants they exist to kill go on surviving -- which is exactly what
    # happened on the first re-run: the rows were in test.sh but not in this
    # function, so the score did not move.
    printf '%s' "$out" | grep -qF "f25 mulword_sq: 81464a7203000000000000000000000000000000000000000000000000000000" || return 1
    printf '%s' "$out" | grep -qF "f25 clamped: a046e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449a44" || return 1
    printf '%s' "$out" | grep -qF "f25 zcheck_last: 0" || return 1
    return 0
}

echo "=== baseline (must PASS, or every kill below is meaningless) ==="
if run; then echo "  baseline: PASS"; else echo "  baseline: FAIL -- fix before mutating"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline fails prints nothing and
# stops -- which is how this one stayed broken for two commits after RSA verification landed
# and its "an RSA certificate is refused" row stopped being true. The hard gate runs every
# campaign this far and no further, so a stale expectation is caught in minutes instead of
# whenever someone next sits through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# TWO MUTANTS ARE PROVABLY EQUIVALENT, not uncovered. Listed by name so a survivor
# here is a recorded fact rather than a silent pass, and so any OTHER survivor still
# fails this script.
#
#   "the ladder starts at bit 255"
#       Bit 255 is always 0 after clamping, so the extra iteration doubles the
#       identity (x2,z2) = (1,0). Worked through: AA = BB = 1, E = 0, so x2 stays 1
#       and z2 stays 0, while (x3,z3) becomes (4u^2, 4u) -- projectively equal to
#       (u,1). Nothing observable changes.
#
#   "the final cswap is dropped"
#       `swap` ends the loop holding bit 0 of the CLAMPED scalar, and clamping
#       clears bits 0..2. So swap is always 0 there and the cswap is a no-op. RFC
#       7748 includes it for generality; this code cannot reach a case where it acts.
#
# Both were checked in Python rather than argued from the code, and neither is a
# licence to delete the line: each is correct-and-redundant, and the redundancy is
# what keeps the routine right if the loop bound or the clamp ever changes.
EQUIV="the ladder starts at bit 255|the final cswap is dropped"

killed=0; survived=0; noop=0; equiv=0
mutate () {  # mutate <file> <name> <old> <new>
    local file="$1" name="$2" old="$3" new="$4"
    cp "$FBAK" "$F"; cp "$XBAK" "$X"
    local before after
    before=$(md5sum "$file" | cut -d' ' -f1)
    python3 - "$file" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    after=$(md5sum "$file" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then
        echo "  NO-OP:    $name  (pattern stale -- NOT a kill)"; noop=$((noop+1)); return
    fi
    if run; then
        if printf '%s' "$name" | grep -qE "^($EQUIV)$"; then
            echo "  equivalent (proved): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== field mutations ==="
mutate "$F" "carry runs one pass, not two" \
  'while pass < 2 {' 'while pass < 1 {'
mutate "$F" "the 2^255 fold uses 18 instead of 19" \
  'f25_set(h, 0, f25_get(h, 0) + (19 * c))' 'f25_set(h, 0, f25_get(h, 0) + (18 * c))'
mutate "$F" "odd x odd products are not doubled" \
  'if (j & 1) != 0 { prod = prod * 2 }' 'if (j & 1) != 0 { prod = prod * 1 }'
mutate "$F" "the high-limb fold uses 18 instead of 19" \
  'store64(tp + lo, load64(tp + lo) + (19 * load64(tp + (i * 8))))' \
  'store64(tp + lo, load64(tp + lo) + (18 * load64(tp + (i * 8))))'
mutate "$F" "the 2p constant's limb 0 is off by two" \
  'if i == 0 { return 134217690 }' 'if i == 0 { return 134217688 }'
mutate "$F" "2p's odd limbs are off by one" \
  'return 67108862' 'return 67108861'
mutate "$F" "canonicalisation adds 18 instead of 19" \
  'store64(tp, load64(tp) + 19)' 'store64(tp, load64(tp) + 18)'
mutate "$F" "canonicalisation never commits its result" \
  'if c != 0 {
        i = 0' 'if c == 99 {
        i = 0'
mutate "$F" "frombytes reads three bytes instead of four" \
  'v = v | (load8(p + b + 3) << 24)' 'v = v | (0 << 24)'
mutate "$F" "tobytes skips canonicalisation" \
  'f25_canonical(hp)' 'f25_carry(hp)'
mutate "$F" "cswap mask is the bit, not its negation" \
  'uint64 mask = 0 - bit' 'uint64 mask = bit'
mutate "$F" "limb widths are swapped" \
  'fn f25_width(uint64 i) -> uint64 {
    if (i & 1) == 0 { return 26 }
    return 25
}' 'fn f25_width(uint64 i) -> uint64 {
    if (i & 1) == 0 { return 25 }
    return 26
}'
mutate "$F" "one limb offset in the table is wrong" \
  'if i == 5 { return 128 }' 'if i == 5 { return 127 }'
mutate "$F" "mul_word skips its carry" \
  'while i < 10 { f25_set(d, i, f25_get(a, i) * w); i = i + 1 }
    f25_carry(d)' 'while i < 10 { f25_set(d, i, f25_get(a, i) * w); i = i + 1 }'
mutate "$F" "inversion drops one squaring" \
  'i = 1
    while i < 50 { f25_sq(pt, pt); i = i + 1 }' 'i = 2
    while i < 50 { f25_sq(pt, pt); i = i + 1 }'

echo "=== ladder mutations ==="
mutate "$X" "z2 uses BB instead of AA (the original bug)" \
  'f25_add(pA, pA, pAA)' 'f25_add(pA, pA, pBB)'
mutate "$X" "a24 is 121666" \
  'static uint64 X25519_A24 = 121665' 'static uint64 X25519_A24 = 121666'
mutate "$X" "the ladder starts at bit 255" \
  'uint64 pos = 254' 'uint64 pos = 255'
mutate "$X" "the ladder stops one bit early" \
  'if pos == 0 { break }' 'if pos == 1 { break }'
mutate "$X" "clamp does not clear the low three bits" \
  'load8(out32) & 248' 'load8(out32) & 255'
mutate "$X" "clamp does not set bit 254" \
  'load8(out32 + 31) | 64' 'load8(out32 + 31) | 0'
mutate "$X" "clamp does not clear bit 255" \
  'load8(out32 + 31) & 127' 'load8(out32 + 31) & 255'
mutate "$X" "the final cswap is dropped" \
  'f25_cswap(px2, px3, swap)
    f25_cswap(pz2, pz3, swap)

    f25_inv' 'f25_cswap(px2, px3, 0)
    f25_cswap(pz2, pz3, 0)

    f25_inv'
mutate "$X" "z3 is not multiplied by x1" \
  'f25_mul(pz3, pz3, px1)' 'f25_mul(pz3, pz3, pz3)'
mutate "$X" "the swap state is not xored" \
  'swap = swap ^ bit' 'swap = bit'
mutate "$X" "x2 = AA * BB becomes AA * AA" \
  'f25_mul(px2, pAA, pBB)' 'f25_mul(px2, pAA, pAA)'
mutate "$X" "the zero check ignores a byte" \
  'while i < 32 { acc = acc | load8(p32 + i); i = i + 1 }' \
  'while i < 31 { acc = acc | load8(p32 + i); i = i + 1 }'

echo "=== killed=$killed equivalent=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
