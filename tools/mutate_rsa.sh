#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/bignum.kr and crypto/rsa.kr.
#
# Two different reasons to distrust this code, and the mutants split along them.
#
# A NOTE ON MUTANT POLARITY, because the first version of this file got it wrong seven times.
# To make `if x != 0 { return 0 }` stop refusing, the replacement must be `== <impossible>`,
# not `!= <impossible>`: for a byte, `!= 0xFFFF` is ALWAYS true, so that mutant makes the
# check refuse everything rather than nothing. Four such mutants "survived" while actually
# testing the opposite of what their names said.
#
# THE ARITHMETIC produces numbers with no visible structure. There is nothing to eyeball, no
# invariant a reader can check by looking, and a missing Montgomery transform is wrong by a
# factor of R on every input -- so it reads as a stable bug rather than an intermittent one
# and cannot be caught by "it worked on the example". Only comparison against a different
# algorithm can catch it, which is what Python's pow() is here for.
#
# THE PSS ENCODING is a list of checks that each look arbitrary. Every one of them is a way
# to forge a signature, and every one is silent when removed: the real signatures still
# verify, because a correct signature satisfies checks that are not being made. Only a
# forgery that breaks exactly that rule can tell -- which is why the vectors are re-signed
# rather than corrupted.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
IMG="$DIR/build-mutrsa.img"
# THE BACKUPS LIVE IN A KNOWN PLACE, and a leftover pair is restored before anything else.
#
# A run of this script that is KILLED rather than interrupted does not fire its EXIT trap, so
# the last mutation stays applied -- and the next run then copies the mutated file as its own
# "original" and restores that at the end. It happened: one mutant removes the decrement from
# the exponent scan, turning a bounded loop into an unbounded one, and the tree was left with
# an rsatest that hung. The baseline check caught it, which is what a baseline check is for,
# but recovering by hand should not be necessary twice.
mkdir -p "$DIR/build-net"
B1="$DIR/build-net/mutrsa-bignum.orig"; B2="$DIR/build-net/mutrsa-rsa.orig"
if [ -f "$B1" ] && [ -f "$B2" ]; then
    echo "  (recovering sources left behind by a killed run)" >&2
    cp "$B1" "$DIR/crypto/bignum.kr"; cp "$B2" "$DIR/crypto/rsa.kr"
fi
cp "$DIR/crypto/bignum.kr" "$B1"; cp "$DIR/crypto/rsa.kr" "$B2"
trap 'cp "$B1" "$DIR/crypto/bignum.kr"; cp "$B2" "$DIR/crypto/rsa.kr"; rm -f "$B1" "$B2" "$IMG"' EXIT
mkdir -p "$DIR/build-net"
REF="$DIR/build-net/rsa_ref.txt"
python3 "$DIR/tools/gen_rsatest.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    # 20 seconds, against a healthy run of 0.22. Several mutants turn a bounded loop into
    # an unbounded one -- the MGF1 counter, the exponent scan -- and their kill IS the
    # timeout, so the budget has to be tight enough that fifty of them fit in one sitting.
    out="$(printf '\nrsatest\npoweroff\n' | timeout 20 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "RSATEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "rsa ${n%:}: $v" || return 1
    done < "$REF"
    return 0
}

echo "=== baseline (must PASS) ==="
echo "  bignum md5 $(md5sum "$DIR/crypto/bignum.kr" | cut -d' ' -f1)" >&2
echo "  rsa    md5 $(md5sum "$DIR/crypto/rsa.kr" | cut -d' ' -f1)" >&2
if run; then echo "  baseline: PASS"; else
    echo "  baseline: FAIL"
    echo "  --- what the guest printed ---" >&2
    printf '\nrsatest\npoweroff\n' | timeout 20 qemu-system-x86_64 -m 1024 \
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

# FOUR REASONED SURVIVORS, each with its proof. Twelve of the sixteen from the first run were
# not equivalent at all: two were DEAD CODE (an unused bn_add, and an accumulator whose
# initial value is always overwritten -- both now gone), and ten were checks no vector
# reached. The vectors that reach them are in tools/gen_rsatest.py now: a Montgomery
# multiplication driven directly with n - 1 for a modulus of 2^64 + 1, an even modulus, a
# truncating bn_to_bytes, a signature one modulus too large, and four key structures that
# parse as DER and cannot be keys.
#
#   "n0inv runs four Newton steps, not five"
#       PROVED: each step doubles the correct bits and the seed gives three, so k steps give
#       3*2^k. Four already reach 48, past the 32 needed. The fifth is margin and the mutant
#       is the arithmetic saying so.
#
#   "the MGF1 counter is one byte"
#       PROVED for every RSA size: the mask is at most emLen - hLen - 1 bytes, so 15 blocks
#       for a 4096-bit modulus, and the counter's upper three bytes are zero throughout. What
#       would matter is the byte ORDER, and the little-endian mutant beside this one dies.
#
#   "the hash comparison stops after 16 bytes"
#       Unobservable, not equivalent. Killing it needs a forgery whose H' agrees with H in the
#       first sixteen bytes and differs later -- a 2^128 search. The check is real and the
#       harness cannot reach it, which is the same position as the constant-time comparisons
#       elsewhere in this tree.
#
#   "a zero signature is accepted"
#       PROVED redundant: 0^e mod n is 0, an all-zero EM has no 0xBC trailer, and the trailer
#       check refuses it. The explicit test says what is being refused instead of leaving it
#       to arithmetic that happens to agree.
EQUIV="n0inv runs four Newton steps, not five|the MGF1 counter is one byte|the hash comparison stops after 16 bytes|a zero signature is accepted"

killed=0; survived=0; noop=0; equiv=0; ambig=0
mutate () {
    cp "$B1" "$DIR/crypto/bignum.kr"; cp "$B2" "$DIR/crypto/rsa.kr"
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

echo "=== limbs and carries ==="
mutate "the subtraction drops its borrow" bignum.kr 'uint64 y = load64(b + i * 8) + borrow' 'uint64 y = load64(b + i * 8)'
mutate "the borrow constant is 2^31, not 2^32" bignum.kr 'store64(a + i * 8, (x + 0x100000000) - y)' 'store64(a + i * 8, (x + 0x80000000) - y)'
# The doubling line is part of the anchor so this cannot drift onto bn_add, which carries
# the same two lines and now sits earlier in the file.
mutate "the limb mask is 31 bits" bignum.kr 'uint64 s = (load64(a + i * 8) << 1) | carry
        store64(a + i * 8, s & 0xFFFFFFFF)' 'uint64 s = (load64(a + i * 8) << 1) | carry
        store64(a + i * 8, s & 0x7FFFFFFF)'
mutate "the doubling ignores its carry out" bignum.kr 'if carry != 0 {
        bn_sub(a, n, limbs)
        return
    }' 'if carry == 2 {
        bn_sub(a, n, limbs)
        return
    }'
# Anchored on the carry branch above it, for the same reason: bn_add_mod ends with the
# identical comparison and comes first in the file.
mutate "the doubling never reduces" bignum.kr '    if carry != 0 {
        bn_sub(a, n, limbs)
        return
    }
    if bn_cmp(a, n, limbs) != 2 { bn_sub(a, n, limbs) }' '    if carry != 0 {
        bn_sub(a, n, limbs)
        return
    }
    if bn_cmp(a, n, limbs) == 3 { bn_sub(a, n, limbs) }'
mutate "comparison is little-endian" bignum.kr 'uint64 i = limbs
    while i > 0 {
        i = i - 1' 'uint64 i = 0
    while i < limbs {'
mutate "bytes are read little-endian" bignum.kr 'uint64 b = load8(bytes + blen - 1 - i)' 'uint64 b = load8(bytes + i)'
mutate "bytes are written little-endian" bignum.kr 'store8(bytes + blen - 1 - i, (load64(a + li * 8) >> sh) & 0xFF)' 'store8(bytes + i, (load64(a + li * 8) >> sh) & 0xFF)'
mutate "the truncation check is skipped" bignum.kr 'if ((load64(a + li * 8) >> sh) & 0xFF) != 0 { return 0 }' 'if ((load64(a + li * 8) >> sh) & 0xFF) == 0xFFFF { return 0 }'

echo "=== Montgomery ==="
mutate "n0inv runs four Newton steps, not five" bignum.kr 'while i < 5 {' 'while i < 4 {'
mutate "n0inv is not negated" bignum.kr 'return (0 - inv) & 0xFFFFFFFF' 'return inv & 0xFFFFFFFF'
mutate "the Newton step uses 1, not 2" bignum.kr 't = (2 - t) & 0xFFFFFFFF' 't = (1 - t) & 0xFFFFFFFF'
mutate "the CIOS inner product drops the carry in" bignum.kr 'uint64 p = load64(t + j * 8) + load64(a + j * 8) * bi + c' 'uint64 p = load64(t + j * 8) + load64(a + j * 8) * bi'
mutate "the CIOS reduction drops the carry in" bignum.kr 'uint64 p = load64(t + j * 8) + m * load64(n + j * 8) + c' 'uint64 p = load64(t + j * 8) + m * load64(n + j * 8)'
mutate "the reduction multiplier ignores n0inv" bignum.kr 'uint64 m = (load64(t) * n0inv) & 0xFFFFFFFF' 'uint64 m = load64(t) & 0xFFFFFFFF'
mutate "the reduction shift is dropped" bignum.kr 'uint64 p0 = load64(t) + m * load64(n)
        c = p0 >> 32' 'uint64 p0 = load64(t) + m * load64(n)
        c = p0 & 0xFFFFFFFF'
mutate "the final conditional subtraction is skipped" bignum.kr 'if bn_cmp(out, n, limbs) != 2 { bn_sub(out, n, limbs) }
}' 'if bn_cmp(out, n, limbs) == 3 { bn_sub(out, n, limbs) }
}'
mutate "the overflow word is ignored at the end" bignum.kr 'if load64(t + limbs * 8) != 0 {
        bn_sub(out, n, limbs)
        return
    }' 'if load64(t + limbs * 8) == 0xFFFF {
        bn_sub(out, n, limbs)
        return
    }'
mutate "R^2 doubles half as many times" bignum.kr 'uint64 total = 64 * limbs' 'uint64 total = 32 * limbs'
mutate "the exponent is scanned least significant bit first" bignum.kr 'uint64 b = 8
        while b > 0 {
            b = b - 1' 'uint64 b = 0
        while b < 8 {'
mutate "the base is not put into the Montgomery domain" bignum.kr 'bn_mont_mul(t2, base, t1, n, n0inv, limbs, ts)    // t2  = base * R mod n' 'bn_copy(t2, base, limbs)'
mutate "the result is not taken out of the domain" bignum.kr 'bn_set_u32(t2, limbs, 1)
    bn_mont_mul(t1, out, t2, n, n0inv, limbs, ts)
    bn_copy(out, t1, limbs)
    return 1' 'return 1'
mutate "an even modulus is accepted" bignum.kr 'if (load64(n) & 1) == 0 { return 0 }' 'if (load64(n) & 1) == 2 { return 0 }'
mutate "the squaring step is skipped" bignum.kr 'if started == 1 {
                bn_mont_mul(t1, out, out, n, n0inv, limbs, ts)
                bn_copy(out, t1, limbs)
            }' 'if started == 2 {
                bn_mont_mul(t1, out, out, n, n0inv, limbs, ts)
                bn_copy(out, t1, limbs)
            }'

echo "=== MGF1 ==="
mutate "the MGF1 counter is one byte" rsa.kr 'store8(pc, (counter >> 24) & 0xFF)
        store8(pc + 1, (counter >> 16) & 0xFF)
        store8(pc + 2, (counter >> 8) & 0xFF)
        store8(pc + 3, counter & 0xFF)' 'store8(pc, 0)
        store8(pc + 1, 0)
        store8(pc + 2, 0)
        store8(pc + 3, counter & 0xFF)'
mutate "the MGF1 counter is little-endian" rsa.kr 'store8(pc, (counter >> 24) & 0xFF)' 'store8(pc, counter & 0xFF)'
mutate "the MGF1 counter starts at one" rsa.kr 'uint64 counter = 0
    while done < outlen {' 'uint64 counter = 1
    while done < outlen {'
mutate "the MGF1 counter never advances" rsa.kr 'counter = counter + 1
    }
}' 'counter = counter + 0
    }
}'
mutate "MGF1 hashes the counter before the seed" rsa.kr 'sha256_update(psc, seed, seedlen)
        sha256_update(psc, pc, 4)' 'sha256_update(psc, pc, 4)
        sha256_update(psc, seed, seedlen)'

echo "=== the PSS encoding ==="
mutate "the 0xBC trailer is not checked" rsa.kr 'if load8(rsa_em + emlen - 1) != 0xBC { return 0 }' 'if load8(rsa_em + emlen - 1) == 0xFFFF { return 0 }'
mutate "the leftmost bit is not checked" rsa.kr 'if (load8(rsa_em) & 0x80) != 0 { return 0 }' 'if (load8(rsa_em) & 0x80) == 0xFF { return 0 }'
mutate "the leftmost bit is not cleared after unmasking" rsa.kr 'store8(rsa_db, load8(rsa_db) & 0x7F)' 'store8(rsa_db, load8(rsa_db))'
mutate "the PS padding is not checked" rsa.kr 'if load8(rsa_db + i) != 0 { return 0 }' 'if load8(rsa_db + i) == 0xFFFF { return 0 }'
mutate "the 0x01 separator is not checked" rsa.kr 'if load8(rsa_db + psend) != 0x01 { return 0 }' 'if load8(rsa_db + psend) == 0xFFFF { return 0 }'
mutate "the salt starts one byte early" rsa.kr 'uint64 salt = rsa_db + psend + 1' 'uint64 salt = rsa_db + psend'
# Writing ONES rather than writing nothing: the buffer is a zero-initialised static, so
# "skip the write" leaves the same eight zeros behind and cannot be observed. The mutant has
# to change the value, not omit it.
mutate "M' begins with ones instead of zeros" rsa.kr 'while i < 8 { store8(rsa_mp + i, 0); i = i + 1 }' 'while i < 8 { store8(rsa_mp + i, 1); i = i + 1 }'
mutate "M' has seven leading zeros" rsa.kr 'sha256_hash(rsa_mp, 8 + RSA_HLEN + RSA_HLEN, phh)' 'sha256_hash(rsa_mp, 7 + RSA_HLEN + RSA_HLEN, phh)'
mutate "M' omits the salt" rsa.kr 'sha256_hash(rsa_mp, 8 + RSA_HLEN + RSA_HLEN, phh)' 'sha256_hash(rsa_mp, 8 + RSA_HLEN, phh)'
mutate "the hash comparison stops after 16 bytes" rsa.kr 'while i < RSA_HLEN {
        diff = diff | (load8(phh + i) ^ load8(hp + i))' 'while i < 16 {
        diff = diff | (load8(phh + i) ^ load8(hp + i))'
mutate "the recovered H is read from the front" rsa.kr 'uint64 hp = rsa_em + dblen' 'uint64 hp = rsa_em'
mutate "the signature length need not match the modulus" rsa.kr \
    '// signature whose length differs from the modulus is invalid, full stop.
    if siglen != nlen { return 0 }' \
    '// signature whose length differs from the modulus is invalid, full stop.
    if siglen == 0xFFFF { return 0 }'
mutate "a signature at or above the modulus is accepted" rsa.kr \
    '// so accepting it would accept several signatures for one message.
    if bn_cmp(rsa_s, rsa_n, limbs) != 2 { return 0 }' \
    '// so accepting it would accept several signatures for one message.
    if bn_cmp(rsa_s, rsa_n, limbs) == 3 { return 0 }'
mutate "a zero signature is accepted" rsa.kr \
    '    if bn_is_zero(rsa_s, limbs) == 1 { return 0 }

    if bn_modexp(rsa_m, rsa_s, rsa_n, limbs, e, elen, rsa_t1, rsa_t2, rsa_ts) == 0 { return 0 }

    // emLen' \
    '    if bn_is_zero(rsa_s, limbs) == 2 { return 0 }

    if bn_modexp(rsa_m, rsa_s, rsa_n, limbs, e, elen, rsa_t1, rsa_t2, rsa_ts) == 0 { return 0 }

    // emLen'

echo "=== reading the key ==="
mutate "the leading zero of the modulus is kept" rsa.kr 'np = np + 1
        nl = nl - 1' 'nl = nl - 0'
mutate "a leading zero is allowed in front of a clear top bit" rsa.kr 'if (load8(np + 1) & 0x80) == 0 { return 0 }' 'if (load8(np + 1) & 0x80) == 0xFF { return 0 }'
# THE MODULUS BRANCH CHANGED SHAPE. It used to accept a modulus with no leading zero as
# long as the top bit was clear; it now refuses that outright, because a k-bit RSA modulus
# has bit k-1 set by construction and the PSS verifier assumes exactly that length. The old
# anchor here silently matched nothing for the length of one edit -- which is why
# tools/check_mutants.py exists.
mutate "a modulus whose top bit is clear is accepted" rsa.kr \
    '        // code assumes is now required. It fails closed: such a key is refused, not misread.
        return 0' \
    '        // code assumes is now required. It fails closed: such a key is refused, not misread.
        nl = nl - 0'
mutate "the exponent's leading zero need not be needed" rsa.kr \
    'if (load8(ep + 1) & 0x80) == 0 { return 0 }' \
    'if (load8(ep + 1) & 0x80) == 0xFF { return 0 }'
mutate "a negative exponent is accepted" rsa.kr \
    'if (load8(ep) & 0x80) != 0 { return 0 }' \
    'if (load8(ep) & 0x80) == 0xFF { return 0 }'
mutate "an even modulus is accepted by the parser" rsa.kr 'if (load8(np + nl - 1) & 1) == 0 { return 0 }' 'if (load8(np + nl - 1) & 1) == 2 { return 0 }'
mutate "an even exponent is accepted" rsa.kr 'if (load8(ep + el - 1) & 1) == 0 { return 0 }' 'if (load8(ep + el - 1) & 1) == 2 { return 0 }'
mutate "an exponent of one is accepted" rsa.kr 'if el == 1 { if load8(ep) < 3 { return 0 } }' 'if el == 1 { if load8(ep) < 0 { return 0 } }'
mutate "a third field in the key structure is allowed" rsa.kr 'if load64(pe + TLV_NEXT) != iend { return 0 }' 'if load64(pe + TLV_NEXT) > iend { return 0 }'

echo "=== PKCS#1 v1.5 ==="
# The v1.5 verifier has almost no CHECKS to delete -- it builds the one legal encoding and
# compares all of it. So the mutants attack the CONSTRUCTION instead: a block built wrong
# fails every real signature, and a comparison narrowed anywhere accepts a forgery. Those
# are the two ways this function can be broken, and there is no third.
mutate "the v1.5 block omits its leading zero" rsa.kr \
    '    store8(rsa_db, 0)
    store8(rsa_db + 1, 1)' \
    '    store8(rsa_db, 1)
    store8(rsa_db + 1, 1)'
mutate "the v1.5 block type is 2, not 1" rsa.kr \
    '    store8(rsa_db + 1, 1)
    uint64 pslen' \
    '    store8(rsa_db + 1, 2)
    uint64 pslen'
mutate "the padding is 0xFE, not 0xFF" rsa.kr \
    'while i < pslen { store8(rsa_db + 2 + i, 0xFF); i = i + 1 }' \
    'while i < pslen { store8(rsa_db + 2 + i, 0xFE); i = i + 1 }'
mutate "the separator before the DigestInfo is not zero" rsa.kr \
    '    store8(rsa_db + 2 + pslen, 0)' \
    '    store8(rsa_db + 2 + pslen, 1)'
mutate "the DigestInfo is one byte short" rsa.kr \
    '    while i < 19 { store8(rsa_db + 3 + pslen + i, load8(di + i)); i = i + 1 }' \
    '    while i < 18 { store8(rsa_db + 3 + pslen + i, load8(di + i)); i = i + 1 }'
mutate "the DigestInfo names SHA-1" rsa.kr \
    '\x30\x31\x30\x0d\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x01\x05\x00\x04\x20"' \
    '\x30\x31\x30\x0d\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x02\x05\x00\x04\x20"'
mutate "the hash goes in before the DigestInfo, not after" rsa.kr \
    '    sha256_hash(msg, mlen, rsa_db + 3 + pslen + 19)' \
    '    sha256_hash(msg, mlen, rsa_db + 3 + pslen)'
mutate "the comparison stops after the DigestInfo" rsa.kr \
    '    while i < nlen {
        diff = diff | (load8(rsa_em + i) ^ load8(rsa_db + i))' \
    '    while i < 51 {
        diff = diff | (load8(rsa_em + i) ^ load8(rsa_db + i))'
mutate "the comparison skips the padding and checks only the tail" rsa.kr \
    '    uint64 diff = 0
    i = 0
    while i < nlen {
        diff = diff | (load8(rsa_em + i) ^ load8(rsa_db + i))' \
    '    uint64 diff = 0
    i = nlen - 51
    while i < nlen {
        diff = diff | (load8(rsa_em + i) ^ load8(rsa_db + i))'
mutate "a v1.5 signature of the wrong length is accepted" rsa.kr \
    '    if siglen != nlen { return 0 }
    if elen == 0 { return 0 }
    if elen > 8 { return 0 }

    uint64 limbs = (nlen + 3) / 4
    if limbs > 128 { return 0 }
    if bn_from_bytes(rsa_n, limbs, n, nlen) == 0 { return 0 }
    if bn_from_bytes(rsa_s, limbs, sig, siglen) == 0 { return 0 }
    if bn_cmp(rsa_s, rsa_n, limbs) != 2 { return 0 }
    if bn_is_zero(rsa_s, limbs) == 1 { return 0 }

    // The shortest legal EM' \
    '    if siglen == 0xFFFF { return 0 }
    if elen == 0 { return 0 }
    if elen > 8 { return 0 }

    uint64 limbs = (nlen + 3) / 4
    if limbs > 128 { return 0 }
    if bn_from_bytes(rsa_n, limbs, n, nlen) == 0 { return 0 }
    if bn_from_bytes(rsa_s, limbs, sig, siglen) == 0 { return 0 }
    if bn_cmp(rsa_s, rsa_n, limbs) != 2 { return 0 }
    if bn_is_zero(rsa_s, limbs) == 1 { return 0 }

    // The shortest legal EM'
mutate "the v1.5 verifier always agrees" rsa.kr \
    '        diff = diff | (load8(rsa_em + i) ^ load8(rsa_db + i))
        i = i + 1
    }
    if diff == 0 { return 1 }
    return 0
}' \
    '        diff = diff | (load8(rsa_em + i) ^ load8(rsa_db + i))
        i = i + 1
    }
    return 1
}'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ambiguous=$ambig ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ] && [ "$ambig" -eq 0 ]
