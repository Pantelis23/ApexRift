#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# Mutation testing for crypto/ed25519.kr.
#
# It matched all three RFC 8032 vectors on the first run. That is the situation
# this tree treats as unproven -- and signatures are the worst case for false
# confidence, because a scheme can be internally consistent (its own verify accepts
# its own sign) while being wrong in a way that matches no other implementation.
# The X25519 ladder in this same tree did exactly that.
#
# The rejection rows matter as much as the acceptance rows: a verifier that returns
# 1 unconditionally passes every vector test.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/ed25519.kr"
REF="$DIR/build-net/ed25519_ref.txt"
IMG="$DIR/build-muted.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"' EXIT

mkdir -p "$DIR/build-net"
python3 "$DIR/tools/ed25519_ref.py" > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\ned25519test\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "ED25519TEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "ed25519 ${n%:}: $v" || return 1
    done < "$REF"
    return 0
}

echo "=== baseline (must PASS) ==="
if run; then echo "  baseline: PASS"; else echo "  baseline: FAIL"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline fails prints nothing and
# stops -- which is how this one stayed broken for two commits after RSA verification landed
# and its "an RSA certificate is refused" row stopped being true. The hard gate runs every
# campaign this far and no further, so a stale expectation is caught in minutes instead of
# whenever someone next sits through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# PROVABLY EQUIVALENT, not uncovered:
#
#   "ladder runs 255 bits"
#       Every scalar this file multiplies by is either clamped (bit 255 cleared) or
#       reduced mod L (< 2^253), so bit 255 is never set. The 256th iteration is a
#       doubling of the identity plus no addition -- a no-op.
#
#   "modl drops the +128 bias"
#       The bias changes the intermediate limb range from [0,256) to [-128,128) and
#       nothing else. Checked on 405 inputs including 2^512-1, L-1, L, 0 and 1.
#
#   "modl inner bound is i-13"
#       The extra iteration subtracts 16*x[i]*L[19], and L's limbs 16..30 are ZERO.
#       So the two bounds differ by a term that is identically zero -- a proof, not a
#       sample.
EQUIV="ladder runs 255 bits|modl drops the \+128 bias|modl inner bound is i-13"

killed=0; survived=0; noop=0; equiv=0
mutate () {
    cp "$BAK" "$F"
    local name="$1" old="$2" new="$3" before after
    before=$(md5sum "$F" | cut -d' ' -f1)
    python3 - "$F" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    after=$(md5sum "$F" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then
        echo "  NO-OP:    $name"; noop=$((noop+1)); return
    fi
    if run; then
        if printf '%s' "$name" | grep -qE "^($EQUIV)$"; then
            echo "  equivalent (proved): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== point addition ==="
mutate "A uses Y+X instead of Y-X" 'f25_sub(pA, ed_Y(p), ed_X(p))' 'f25_add(pA, ed_Y(p), ed_X(p))'
mutate "B uses Y-X instead of Y+X" 'f25_add(pB, ed_Y(p), ed_X(p))' 'f25_sub(pB, ed_Y(p), ed_X(p))'
mutate "C uses d instead of 2d" 'f25_frombytes(pd2, ed_d2_bytes())' 'f25_frombytes(pd2, ed_d_bytes())'
mutate "D drops its factor of two" 'f25_mul(pD, ed_Z(p), ed_Z(q))
    f25_add(pD, pD, pD)' 'f25_mul(pD, ed_Z(p), ed_Z(q))'
mutate "E is A-B instead of B-A" 'f25_sub(pE, pB, pA)' 'f25_sub(pE, pA, pB)'
mutate "F and G are swapped" 'f25_sub(pF, pD, pC)                 // F = D - C
    f25_add(pG, pD, pC)                 // G = D + C' 'f25_add(pF, pD, pC)
    f25_sub(pG, pD, pC)'
mutate "H is B-A instead of B+A" 'f25_add(pH, pB, pA)' 'f25_sub(pH, pB, pA)'
mutate "X3 uses E*G instead of E*F" 'f25_mul(ed_X(r), pE, pF)' 'f25_mul(ed_X(r), pE, pG)'
mutate "Z3 uses E*G instead of F*G" 'f25_mul(ed_Z(r), pF, pG)' 'f25_mul(ed_Z(r), pE, pG)'
mutate "T3 uses F*H instead of E*H" 'f25_mul(ed_T(r), pE, pH)' 'f25_mul(ed_T(r), pF, pH)'

echo "=== scalar multiplication ==="
mutate "ladder runs 255 bits" 'uint64 i = 256' 'uint64 i = 255'
mutate "double comes after add" 'ed_add(pa, pa, pa)                              // double
        if ((load8(e32 + (i >> 3)) >> (i & 7)) & 1) != 0 {
            ed_add(pa, pa, pb)                          // and add
        }' 'if ((load8(e32 + (i >> 3)) >> (i & 7)) & 1) != 0 {
            ed_add(pa, pa, pb)
        }
        ed_add(pa, pa, pa)'
mutate "bit index reads the wrong byte" 'load8(e32 + (i >> 3))' 'load8(e32 + (i >> 4))'
mutate "identity starts at (0:0:1:0)" 'f25_one(ed_Y(p))
    f25_one(ed_Z(p))' 'f25_zero(ed_Y(p))
    f25_one(ed_Z(p))'
mutate "base point takes the odd root" 'ed_recover_x(px, py, 0)' 'ed_recover_x(px, py, 1)'
mutate "base point T is not x*y" 'f25_mul(ed_T(p), px, py)
}' 'f25_one(ed_T(p))
}'

echo "=== decompression ==="
mutate "sqrt(-1) retry is skipped" 'f25_mul(px, px, pi)' 'f25_mul(px, px, pone)'
mutate "the off-curve check is skipped" 'if f25_eq(pchk, pxx) == 0 { return 0 }      // y is not on the curve' 'if f25_eq(pchk, pxx) == 2 { return 0 }'
mutate "the sign convention is inverted" 'if f25_is_odd(px) != sign { f25_neg(px, px) }' 'if f25_is_odd(px) == sign { f25_neg(px, px) }'
mutate "numerator is y^2+1" 'f25_sub(pnum, py2, pone)' 'f25_add(pnum, py2, pone)'
mutate "denominator is d*y^2-1" 'f25_add(pden, pden, pone)           // d*y^2 + 1' 'f25_sub(pden, pden, pone)'

echo "=== encoding and equality ==="
mutate "encode omits the sign bit" 'store8(out32 + 31, load8(out32 + 31) | (f25_is_odd(px) << 7))' 'store8(out32 + 31, load8(out32 + 31))'
mutate "encode puts the sign in bit 0" '(f25_is_odd(px) << 7))' '(f25_is_odd(px) << 0))'
mutate "decode skips the canonicality check" 'if diff != 0 { return 0 }' 'if diff != 0 { return 1 }'
mutate "decode ignores the curve rejection" 'if ed_recover_x(px, py, sign) == 0 { return 0 }' 'ed_recover_x(px, py, sign)'
mutate "equality compares X only" 'f25_mul(pa, ed_Y(p), ed_Z(q))
    f25_mul(pb, ed_Y(q), ed_Z(p))
    return f25_eq(pa, pb)' 'return 1'
mutate "equality forgets to cross-multiply by Z" 'f25_mul(pa, ed_X(p), ed_Z(q))
    f25_mul(pb, ed_X(q), ed_Z(p))' 'f25_copy(pa, ed_X(p))
    f25_copy(pb, ed_X(q))'

echo "=== scalar arithmetic mod L ==="
mutate "modl carry uses a logical shift" 'carry = (xj + 128) >> 8' 'carry = ((xj + 128) >> 8) & 0xFFFFFFFFFFFFFF'
mutate "modl drops the +128 bias" 'carry = (xj + 128) >> 8' 'carry = (xj) >> 8'
mutate "modl multiplier is 8 not 16" '(16 * xi * lv)' '(8 * xi * lv)'
mutate "modl inner bound is i-13" 'uint64 lim = i - 12' 'uint64 lim = i - 13'
mutate "modl second pass shifts by 5" '((x31 >> 4) * lv)' '((x31 >> 5) * lv)'
mutate "one L limb is wrong" 'if i == 0  { return 0xED }' 'if i == 0  { return 0xEC }'
mutate "L high limb is wrong" 'if i == 31 { return 0x10 }' 'if i == 31 { return 0x11 }'
mutate "S<L accepts S == L" 'return 0                                     // exactly L is not < L' 'return 1'
mutate "S<L compares from the bottom" 'uint64 i = 32
    while i > 0 {
        i = i - 1' 'uint64 i = 0
    while i < 32 {'

echo "=== the scheme ==="
mutate "clamp does not clear the low bits" 'store8(a32, load8(a32) & 248)' 'store8(a32, load8(a32) & 255)'
mutate "clamp does not set bit 254" 'store8(a32 + 31, load8(a32 + 31) | 64)' 'store8(a32 + 31, load8(a32 + 31) | 0)'
mutate "the nonce prefix is the scalar half" 'while i < 32 { store8(prefix32 + i, load8(ph + 32 + i)); i = i + 1 }' 'while i < 32 { store8(prefix32 + i, load8(ph + i)); i = i + 1 }'
mutate "k is hashed over A||R||M" 'sha512_update(pc, sig64, 32)
    sha512_update(pc, ppk, 32)' 'sha512_update(pc, ppk, 32)
    sha512_update(pc, sig64, 32)'
mutate "S = k*a without adding r" 'ed_sc_muladd(sig64 + 32, pk2, pa, pr)' 'ed_sc_muladd(sig64 + 32, pk2, pa, pk2)'
mutate "verify omits the S<L check" 'if ed_sc_lt_l(sig64 + 32) == 0 { return 0 }' 'if ed_sc_lt_l(sig64 + 32) == 2 { return 0 }'
mutate "verify checks S*B == k*A, dropping R" 'ed_add(prhs, prhs, pR)' 'ed_add(prhs, prhs, prhs)
    f25_zero(ed_X(prhs))'

echo "=== killed=$killed equivalent=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
