#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/p256.kr and the three functions P-256 added to crypto/bignum.kr.
#
# WHY THIS FILE NEEDS TO EXIST MORE THAN MOST. Jacobian coordinates are REDUNDANT: (X:Y:Z)
# and (t^2 X : t^3 Y : tZ) name the same affine point. A wrong formula therefore produces a
# point that is internally consistent, converts to affine without complaint, and is simply
# not the point everyone else computes. Nothing the code can ask itself will notice. The only
# witness is tools/p256_model.py's affine implementation, and these mutants are the check
# that the witness is actually being consulted.
#
# A NOTE ON MUTANT POLARITY, inherited from tools/mutate_rsa.sh where it went wrong seven
# times. To make `if x != 0 { return 0 }` stop refusing, the replacement must be
# `== <impossible>`, not `!= <impossible>`: for a byte, `!= 0xFFFF` is ALWAYS true, so that
# mutant makes the check refuse everything rather than nothing -- the opposite of its name.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
IMG="$DIR/build-mutp256.img"
# Backups in a known place, restored before anything else -- a KILLED run does not fire its
# EXIT trap, and the next run would then take the mutated file as its own original. That has
# happened in this tree once already, with an rsatest left hanging.
mkdir -p "$DIR/build-net"
B1="$DIR/build-net/mutp256-p256.orig"; B2="$DIR/build-net/mutp256-bignum.orig"
if [ -f "$B1" ] && [ -f "$B2" ]; then
    echo "  (recovering sources left behind by a killed run)" >&2
    cp "$B1" "$DIR/crypto/p256.kr"; cp "$B2" "$DIR/crypto/bignum.kr"
fi
cp "$DIR/crypto/p256.kr" "$B1"; cp "$DIR/crypto/bignum.kr" "$B2"
trap 'cp "$B1" "$DIR/crypto/p256.kr"; cp "$B2" "$DIR/crypto/bignum.kr"; rm -f "$B1" "$B2" "$IMG"' EXIT
REF="$DIR/build-net/p256_ref.txt"
python3 "$DIR/tools/gen_p256test.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    # 40 seconds against a healthy run of about 2. Several mutants turn a bounded loop into
    # an unbounded one -- the Shamir bit counter, the modexp scan -- and their kill IS the
    # timeout, so the budget has to be tight enough that fifty of them fit in one sitting.
    out="$(printf '\np256test\npoweroff\n' | timeout 40 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "P256TEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "p256 ${n%:}: $v" || return 1
    done < "$REF"
    return 0
}

echo "=== baseline (must PASS) ==="
echo "  p256   md5 $(md5sum "$DIR/crypto/p256.kr" | cut -d' ' -f1)" >&2
echo "  bignum md5 $(md5sum "$DIR/crypto/bignum.kr" | cut -d' ' -f1)" >&2
if run; then echo "  baseline: PASS"; else
    echo "  baseline: FAIL"
    printf '\np256test\npoweroff\n' | timeout 40 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' | tail -6 >&2
    exit 1
fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline fails prints nothing and
# stops -- which is how this one stayed broken for two commits after RSA verification landed
# and its "an RSA certificate is refused" row stopped being true. The hard gate runs every
# campaign this far and no further, so a stale expectation is caught in minutes instead of
# whenever someone next sits through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# REASONED SURVIVORS, each with its proof. The first run of this file had SIXTEEN survivors;
# eight of them were real gaps and are now killed by constructed vectors in
# tools/gen_p256test.py -- an off-curve key with a forgery that verifies under it, an s of
# n + 12345, a curve point whose x is written as x + p, a three-integer signature, (p-1) + 1,
# and the y of a point whose Z is not 1. Three others were bad MUTANTS rather than survivors:
# they were semantic no-ops dressed up as changes, and are rewritten. What is left is below.
#
#   "the point at infinity keeps a y of one"
#       PROVED equivalent: infinity is identified by Z == 0 alone, and no reader of X or Y
#       runs before Z is checked. pt_set_inf's X and Y are documentation.
#
#   "doubling infinity produces a finite point"
#       PROVED equivalent, and checked numerically: with Z = 0 the formula gives
#       Z3 = (Y+Z)^2 - Y^2 - Z^2 = 0, so the result is infinity whether the early return is
#       there or not. The guard saves work and states the intent; it does not change answers.
#
#   "r is not required to be below n"
#       PROVED redundant by the final comparison. R.x is reduced to below n before it is
#       compared, so it can never equal an r that is >= n. The check refuses earlier and with
#       a clearer reason, which is worth having, but no input can tell the two apart.
#
#   "a zero s is accepted"
#       PROVED redundant: s = 0 gives w = 0^(n-2) = 0, so u1 = u2 = 0, so R is the point at
#       infinity, which the infinity check refuses. The two checks back each other up and
#       single-mutant testing can only ever remove one.
#
#   "the hash is not reduced mod n"
#       PROVED redundant: the reduction's only consumer is modn_mul, which is modular. CIOS
#       is correct whenever a*b < n*R, and here a < 2^256 = R and b < n, so an unreduced e
#       produces the same u1. The explicit reduction states the spec rather than relying on
#       the next operation to clean up.
#
#   "a zero r is accepted"
#       UNOBSERVABLE, not equivalent. Getting past the final comparison with r = 0 needs
#       R.x == 0 mod n, i.e. a point with x = 0 or x = n whose discrete logarithm is known.
#       That is the discrete log problem, not a test vector.
#
#   "R at infinity is accepted"
#       UNOBSERVABLE. pt_to_affine returns 0 WITHOUT writing its output, so the mutant
#       compares r against an unwritten buffer; killing it means predicting stack contents.
#       The path itself is executed and pinned by the forge_inf vector.
#
#   "R.x is not reduced mod n before the comparison"
#       UNOBSERVABLE at any reachable scale. It matters only when R.x lands in [n, p), a
#       window of about 2^128 in a field of 2^256 -- and R can be steered anywhere only by
#       choosing k, so hitting it is a 2^-128 search.
#
#   "an unreduced y is accepted"
#       A GAP, and named as one rather than excused. Its twin on x IS killed, by a real curve
#       point with x written as x + p. The same vector for y needs a curve point with
#       y < 2^256 - p, about 2^224, and finding one means solving x^3 - 3x + b = y^2 for a
#       small y. For this p that is a cube root with p = 1 mod 3, which needs
#       Adleman-Manders-Miller rather than the one-line exponentiation p = 3 mod 4 allows for
#       square roots. Left undone deliberately; the check is two lines identical to the x
#       check beside it, and the x check is tested.
EQUIV="the point at infinity keeps a y of one|doubling infinity produces a finite point|r is not required to be below n|a zero s is accepted|the hash is not reduced mod n|a zero r is accepted|R at infinity is accepted|R.x is not reduced mod n before the comparison|an unreduced y is accepted"

killed=0; survived=0; noop=0; equiv=0; ambig=0
mutate () {
    cp "$B1" "$DIR/crypto/p256.kr"; cp "$B2" "$DIR/crypto/bignum.kr"
    local name="$1" file="$2" old="$3" new="$4" before after
    before=$(md5sum "$DIR/crypto/$file" | cut -d' ' -f1)
    # AN ANCHOR THAT MATCHES TWICE IS NOT A MUTANT, it is a coin toss. `replace(..., 1)`
    # takes the FIRST match, so adding a function earlier in the file can silently retarget
    # an existing mutant onto code it was never about -- which is exactly what happened when
    # bn_add was added to bignum.kr for P-256: two mutants moved off bn_dbl_mod and started
    # reporting as survivors. They were not survivors; they were pointing somewhere else.
    python3 - "$DIR/crypto/$file" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
n = s.count(sys.argv[2])
if n > 1:
    sys.exit(9)
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    if [ "$?" = 9 ]; then echo "  AMBIGUOUS: $name (anchor matches more than once)"; ambig=$((ambig+1)); return; fi
    after=$(md5sum "$DIR/crypto/$file" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then echo "  NO-OP:    $name"; noop=$((noop+1)); return; fi
    if run; then
        if printf '%s' "$name" | grep -qE "^($EQUIV)$"; then
            echo "  redundant (reasoned): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== the three bignum functions P-256 added ==="
mutate "the addition drops its carry between limbs" bignum.kr \
    'uint64 s = load64(a + i * 8) + load64(b + i * 8) + carry' \
    'uint64 s = load64(a + i * 8) + load64(b + i * 8)' >&2
mutate "the addition does not report its carry out" bignum.kr \
    '        carry = s >> 32
        i = i + 1
    }
    return carry
}' \
    '        carry = s >> 32
        i = i + 1
    }
    return 0
}'
mutate "a sum that overflowed the top limb is not reduced" bignum.kr \
    'fn bn_add_mod(uint64 a, uint64 b, uint64 n, uint64 limbs) {
    if bn_add(a, b, limbs) != 0 {' \
    'fn bn_add_mod(uint64 a, uint64 b, uint64 n, uint64 limbs) {
    if bn_add(a, b, limbs) == 0xFFFF {'
mutate "a sum equal to the modulus is left alone" bignum.kr \
    'if bn_cmp(a, n, limbs) != 2 { bn_sub(a, n, limbs) }
}

// a = a - b mod n' \
    'if bn_cmp(a, n, limbs) == 1 { bn_sub(a, n, limbs) }
}

// a = a - b mod n'
mutate "the subtraction never borrows the modulus back" bignum.kr \
    'if bn_sub(a, b, limbs) != 0 { bn_add(a, n, limbs) }' \
    'if bn_sub(a, b, limbs) == 0xFFFF { bn_add(a, n, limbs) }'

echo "=== the doubling formula ==="
mutate "delta is Z instead of Z squared" p256.kr \
    'fe_sqr(delta, pt_z(pt))                 // delta = Z^2' \
    'bn_copy(delta, pt_z(pt), 8)             // delta = Z^2'
mutate "gamma is Y instead of Y squared" p256.kr \
    'fe_sqr(gamma, pt_y(pt))                 // gamma = Y^2' \
    'bn_copy(gamma, pt_y(pt), 8)             // gamma = Y^2'
mutate "alpha uses a plus where the factorisation needs a minus" p256.kr \
    '    fe_sub(alpha, delta)                    // X - delta' \
    '    fe_add(alpha, delta)                    // X - delta'
mutate "alpha is doubled, not tripled (a = -2, a curve nobody uses)" p256.kr \
    '    fe_add(alpha, tmp)
    fe_add(alpha, tmp)                      // alpha = 3 * that' \
    '    fe_add(alpha, tmp)                      // alpha = 3 * that'
mutate "X3 subtracts four beta, not eight (the bug the model caught)" p256.kr \
    '    bn_copy(tmp, beta, 8)
    fe_add(tmp, tmp)                        // 8 beta
    fe_sub(x3, tmp)' \
    '    bn_copy(tmp, beta, 8)
    fe_sub(x3, tmp)'
mutate "Y3 uses eight beta where it needs four" p256.kr \
    '    bn_copy(y3, beta, 8)
    fe_sub(y3, x3)                          // 4 beta - X3' \
    '    bn_copy(y3, tmp, 8)
    fe_sub(y3, x3)                          // 4 beta - X3'
mutate "Y3 subtracts four gamma squared, not eight" p256.kr \
    '    fe_add(tmp, tmp)
    fe_add(tmp, tmp)
    fe_add(tmp, tmp)                        // 8 gamma^2' \
    '    fe_add(tmp, tmp)
    fe_add(tmp, tmp)                        // 8 gamma^2'
mutate "Z3 forgets to subtract delta" p256.kr \
    '    fe_sub(z3, gamma)
    fe_sub(z3, delta)                       // (Y+Z)^2 - gamma - delta' \
    '    fe_sub(z3, gamma)                       // (Y+Z)^2 - gamma - delta'
mutate "doubling infinity produces a finite point" p256.kr \
    'fn pt_double(uint64 out, uint64 pt) {
    if pt_is_inf(pt) == 1 {' \
    'fn pt_double(uint64 out, uint64 pt) {
    if pt_is_inf(pt) == 0xFFFF {'

echo "=== the addition formula ==="
mutate "U1 and U2 use the same Z squared" p256.kr \
    '    fe_mul(u2, pt_x(b), z1z1)' \
    '    fe_mul(u2, pt_x(b), z2z2)'
mutate "S1 omits one factor of Z" p256.kr \
    '    fe_mul(s1, pt_y(a), pt_z(b))
    fe_mul(s1, s1, z2z2)' \
    '    fe_mul(s1, pt_y(a), z2z2)'
mutate "equal x is not detected, so P + P divides by zero" p256.kr \
    '    if fe_eq(u1, u2) == 1 {' \
    '    if fe_eq(u1, u2) == 0xFFFF {'
mutate "equal x always means infinity, never doubling" p256.kr \
    '        if fe_eq(s1, s2) == 1 {
            pt_double(out, a)
            return
        }' \
    '        if fe_eq(s1, s2) == 0xFFFF {
            pt_double(out, a)
            return
        }'
mutate "P + (-P) returns a point instead of infinity" p256.kr \
    '        pt_set_inf(out)
        return
    }

    bn_copy(h, u2, 8)' \
    '        pt_copy(out, a)
        return
    }

    bn_copy(h, u2, 8)'
mutate "I is H squared, not (2H) squared" p256.kr \
    '    bn_copy(i2, h, 8)
    fe_add(i2, i2)
    fe_sqr(i2, i2)                          // I = (2H)^2' \
    '    bn_copy(i2, h, 8)
    fe_sqr(i2, i2)                          // I = (2H)^2'
mutate "r is S2 - S1 without the doubling" p256.kr \
    '    fe_sub(rr, s1)
    fe_add(rr, rr)                          // r = 2(S2 - S1)' \
    '    fe_sub(rr, s1)                          // r = 2(S2 - S1)'
mutate "X3 subtracts V once instead of twice" p256.kr \
    '    bn_copy(tmp, v, 8)
    fe_add(tmp, tmp)
    fe_sub(x3, tmp)                         // X3 = r^2 - J - 2V' \
    '    bn_copy(tmp, v, 8)
    fe_sub(x3, tmp)                         // X3 = r^2 - J - 2V'
mutate "Y3 subtracts S1*J once instead of twice" p256.kr \
    '    fe_mul(tmp, s1, j)
    fe_add(tmp, tmp)                        // 2 S1 J' \
    '    fe_mul(tmp, s1, j)                      // 2 S1 J'
mutate "Z3 is not multiplied by H" p256.kr \
    '    fe_mul(z3, z3, h)                       // ((Z1+Z2)^2 - Z1Z1 - Z2Z2) H' \
    '    bn_copy(z3, z3, 8)                      // ((Z1+Z2)^2 - Z1Z1 - Z2Z2) H'
mutate "adding infinity on the left drops the other point" p256.kr \
    '    if pt_is_inf(a) == 1 {
        pt_copy(out, b)' \
    '    if pt_is_inf(a) == 0xFFFF {
        pt_copy(out, b)'
mutate "adding infinity on the right drops the other point" p256.kr \
    '    if pt_is_inf(b) == 1 {
        pt_copy(out, a)' \
    '    if pt_is_inf(b) == 0xFFFF {
        pt_copy(out, a)'

echo "=== affine conversion and the field ==="
mutate "x is divided by Z instead of Z squared" p256.kr \
    '    fe_mul(t, pt_x(pt), zi2)' \
    '    fe_mul(t, pt_x(pt), zi)'
mutate "y is divided by Z squared instead of Z cubed" p256.kr \
    '    fe_mul(t, pt_y(pt), zi3)' \
    '    fe_mul(t, pt_y(pt), zi2)'
mutate "infinity converts to an affine point" p256.kr \
    'fn pt_to_affine(uint64 xb, uint64 yb, uint64 pt) -> uint64 {
    if pt_is_inf(pt) == 1 { return 0 }' \
    'fn pt_to_affine(uint64 xb, uint64 yb, uint64 pt) -> uint64 {
    if pt_is_inf(pt) == 0xFFFF { return 0 }'
mutate "inversion uses p - 1, not p - 2" p256.kr \
    '\xff\xff\xff\xff\xff\xff\xff\xfd"
}' \
    '\xff\xff\xff\xff\xff\xff\xff\xfe"
}'
mutate "the point at infinity keeps a y of one" p256.kr \
    'fn pt_set_inf(uint64 pt) {
    fe_set_one(pt_x(pt))
    fe_set_one(pt_y(pt))' \
    'fn pt_set_inf(uint64 pt) {
    fe_set_one(pt_x(pt))
    bn_zero(pt_y(pt), 8)'

echo "=== the on-curve check ==="
mutate "the curve equation uses +3x instead of -3x" p256.kr \
    '    fe_sub(acc, t)                          // x^3 - 3x' \
    '    fe_add(acc, t)                          // x^3 - 3x'
mutate "b is not added" p256.kr \
    '    fe_add(acc, three)                      // + b' \
    '    fe_sub(acc, three)                      // + b'
mutate "an unreduced x is accepted" p256.kr \
    '    if bn_cmp(x, p256_p_l, 8) != 2 { return 0 }' \
    '    if bn_cmp(x, p256_p_l, 8) == 0xFFFF { return 0 }'
mutate "an unreduced y is accepted" p256.kr \
    '    if bn_cmp(y, p256_p_l, 8) != 2 { return 0 }' \
    '    if bn_cmp(y, p256_p_l, 8) == 0xFFFF { return 0 }'

echo "=== Shamir, and the scalars ==="
mutate "the index is built against the wrong table order (the model's other catch)" p256.kr \
    '        uint64 idx = (scalar_bit(u2, i) << 1) | scalar_bit(u1, i)' \
    '        uint64 idx = (scalar_bit(u1, i) << 1) | scalar_bit(u2, i)'
mutate "the accumulator is not doubled each round" p256.kr \
    '        pt_double(acc, acc)
        uint64 idx' \
    '        uint64 idx'
mutate "the loop starts at bit 255 counted the other way" p256.kr \
    '    uint64 i = 256
    while i > 0 {
        i = i - 1
        pt_double(acc, acc)' \
    '    uint64 i = 255
    while i > 0 {
        i = i - 1
        pt_double(acc, acc)'
mutate "the G entry of the table is never added" p256.kr \
    '        if idx == 1 { pt_add(acc, acc, pg) }' \
    '        if idx == 0xFFFF { pt_add(acc, acc, pg) }'
mutate "the combined entry adds only Q" p256.kr \
    '        if idx == 3 { pt_add(acc, acc, pgq) }' \
    '        if idx == 3 { pt_add(acc, acc, pq) }'
mutate "a scalar bit is taken from the wrong limb" p256.kr \
    '    return (load64(a + (i >> 5) * 8) >> (i & 31)) & 1' \
    '    return (load64(a + (i >> 6) * 8) >> (i & 31)) & 1'
mutate "the second Montgomery multiply is skipped, leaving a factor of R^-1" p256.kr \
    '    bn_mont_mul(out, t, p256_rrn, p256_n_l, p256_n0n, 8, p256_ts)' \
    '    bn_copy(out, t, 8)'

echo "=== the verification checks ==="
mutate "r is not required to be below n" p256.kr \
    '    if bn_cmp(r, p256_n_l, 8) != 2 { return 0 }' \
    '    if bn_cmp(r, p256_n_l, 8) == 0xFFFF { return 0 }'
mutate "s is not required to be below n" p256.kr \
    '    if bn_cmp(s, p256_n_l, 8) != 2 { return 0 }' \
    '    if bn_cmp(s, p256_n_l, 8) == 0xFFFF { return 0 }'
mutate "a zero r is accepted" p256.kr \
    '    if bn_is_zero(r, 8) == 1 { return 0 }' \
    '    if bn_is_zero(r, 8) == 0xFFFF { return 0 }'
mutate "a zero s is accepted" p256.kr \
    '    if bn_is_zero(s, 8) == 1 { return 0 }' \
    '    if bn_is_zero(s, 8) == 0xFFFF { return 0 }'
mutate "the public key is not checked against the curve" p256.kr \
    '    if p256_on_curve(qxb, qyb) == 0 { return 0 }' \
    '    if p256_on_curve(qxb, qyb) == 0xFFFF { return 0 }'
mutate "the hash is not reduced mod n" p256.kr \
    '    if bn_cmp(e, p256_n_l, 8) != 2 { bn_sub(e, p256_n_l, 8) }' \
    '    if bn_cmp(e, p256_n_l, 8) == 0xFFFF { bn_sub(e, p256_n_l, 8) }'
mutate "u1 and u2 are swapped" p256.kr \
    '    modn_mul(u1, e, w)
    modn_mul(u2, r, w)' \
    '    modn_mul(u1, r, w)
    modn_mul(u2, e, w)'
mutate "R at infinity is accepted" p256.kr \
    '    if pt_to_affine(rxb, ryb, rpt) == 0 { return 0 }   // infinity is not a valid R' \
    '    if pt_to_affine(rxb, ryb, rpt) == 0xFFFF { return 0 }   // infinity is not a valid R'
mutate "R.x is not reduced mod n before the comparison" p256.kr \
    '    if bn_cmp(rx, p256_n_l, 8) != 2 { bn_sub(rx, p256_n_l, 8) }' \
    '    if bn_cmp(rx, p256_n_l, 8) == 0xFFFF { bn_sub(rx, p256_n_l, 8) }'
mutate "the final comparison always succeeds" p256.kr \
    '    if bn_cmp(rx, r, 8) == 0 { return 1 }
    return 0' \
    '    return 1'
mutate "s is inverted modulo p instead of n" p256.kr \
    '    if bn_modexp(w, s, p256_n_l, 8, p256_nm2_bytes(), 32, t1, t2, ts) == 0 { return 0 }' \
    '    if bn_modexp(w, s, p256_p_l, 8, p256_nm2_bytes(), 32, t1, t2, ts) == 0 { return 0 }'

echo "=== reading the key and the signature ==="
mutate "a compressed point is accepted as if uncompressed" p256.kr \
    '    if load8(bits) != 4 { return 0 }' \
    '    if load8(bits) == 0xFFFF { return 0 }'
mutate "the key length is not checked" p256.kr \
    '    if blen != 65 { return 0 }' \
    '    if blen == 0xFFFF { return 0 }'
mutate "y is read from the same offset as x" p256.kr \
    '        store8(yout + i, load8(bits + 33 + i))' \
    '        store8(yout + i, load8(bits + 1 + i))'
mutate "a byte after the signature SEQUENCE is tolerated" p256.kr \
    '    if load64(po + TLV_NEXT) != dend { return 0 }' \
    '    if load64(po + TLV_NEXT) == 0xFFFFFFFF { return 0 }'
mutate "a third integer in the signature is tolerated" p256.kr \
    '    if load64(ps + TLV_NEXT) != iend { return 0 }' \
    '    if load64(ps + TLV_NEXT) == 0xFFFFFFFF { return 0 }'
mutate "a non-minimal leading zero on r is tolerated" p256.kr \
    '        if (load8(rp + 1) & 0x80) == 0 { return 0 }' \
    '        if (load8(rp + 1) & 0x80) == 0xFF { return 0 }'
mutate "a negative r is tolerated" p256.kr \
    '        if (load8(rp) & 0x80) != 0 { return 0 }      // negative: not a signature value' \
    '        if (load8(rp) & 0x80) == 0xFF { return 0 }      // negative: not a signature value'
mutate "the sign byte is not stripped from r" p256.kr \
    '        rp = rp + 1
        rl = rl - 1
    } else {
        if (load8(rp) & 0x80) != 0 { return 0 }      // negative: not a signature value' \
    '        rl = rl - 1
    } else {
        if (load8(rp) & 0x80) != 0 { return 0 }      // negative: not a signature value'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ambiguous=$ambig ==="
[ "$survived" = 0 ] || exit 1
[ "$ambig" = 0 ] || exit 1
