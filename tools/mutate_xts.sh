#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for crypto/xts.kr.
#
# xtstest went green on the first run, which this project treats as suspect
# until proven. Here the assertions are ciphertexts published by OpenSSL, and a
# wrong cipher cannot match those by luck -- so what is actually in doubt is not
# the cipher but the HARNESS: whether xt_eq compares, whether the vectors are
# parsed, whether the rows run at all. M5 exists for exactly that.
#
# The other four break XTS in the four ways it is classically got wrong, each of
# which produces a cipher that ROUND-TRIPS PERFECTLY against itself and matches
# nothing else. That is the failure mode this campaign is really about: a
# volume format that looks correct until something else has to read it.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F=crypto/xts.kr
T=tests/xtstest.kr
cp "$F" /tmp/xts.orig
cp "$T" /tmp/xtstest.orig
restore() { cp /tmp/xts.orig "$F"; cp /tmp/xtstest.orig "$T"; }
trap restore EXIT
KILLED=0; SURVIVED=0
OUT=/tmp/mut-xts.txt

run_case() {
    local name="$1"
    if ! ./build.sh >/tmp/mut-xts-build.txt 2>&1; then
        echo "  $name: killed (build failed: $(grep -m1 'error:' /tmp/mut-xts-build.txt | head -c 100))"
        KILLED=$((KILLED+1)); return
    fi
    printf '\nxtstest\npoweroff\n' | timeout 60 qemu-system-x86_64 -no-reboot \
        -display none -serial stdio -kernel "$DIR/apexrift.img" 2>/dev/null \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$OUT"
    if grep -a -q 'XTSTEST OK' "$OUT"; then
        echo "  $name: SURVIVED -- xtstest still reports OK"
        SURVIVED=$((SURVIVED+1))
    elif grep -a -q 'XTSTEST FAILED' "$OUT"; then
        echo "  $name: killed ($(grep -a -c 'XTSTEST FAIL:' "$OUT") rows failed)"
        grep -a 'XTSTEST FAIL:' "$OUT" | head -3 | sed 's/^/      /'
        KILLED=$((KILLED+1))
    else
        echo "  $name: killed (the kernel never reported)"
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline ==="
restore
./build.sh >/tmp/mut-xts-build.txt 2>&1 || { echo "  baseline: BUILD FAILED"; exit 1; }
printf '\nxtstest\npoweroff\n' | timeout 60 qemu-system-x86_64 -no-reboot \
    -display none -serial stdio -kernel "$DIR/apexrift.img" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$OUT"
grep -a -q 'XTSTEST OK' "$OUT" || { echo "  baseline: FAIL -- a clean tree does not pass"; exit 1; }
BASEN="$(grep -a -m1 'xtstest passed' "$OUT" | grep -o '[0-9]*$')"
echo "  baseline: PASS ($BASEN assertions)"
[ -n "$BASEN" ] && [ "$BASEN" -ge 25 ] || { echo "  baseline: FAIL -- too few rows ran"; exit 1; }
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# M1 -- the tweak multiplication done big-endian. THE classic XTS mistake: the
# cipher round-trips perfectly and matches no published vector.
echo "=== M1: xts_mul_alpha shifts the wrong way ==="
restore
python3 - <<'M1PY'
p='crypto/xts.kr'; s=open(p).read()
old = """        uint64 b = load8(t + i)
        uint64 nb = ((b << 1) & 0xFF) | carry
        carry = (b >> 7) & 1"""
new = """        uint64 b = load8(t + 15 - i)
        uint64 nb = ((b << 1) & 0xFF) | carry
        carry = (b >> 7) & 1"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
M1PY
grep -q 'load8(t + 15 - i)' "$F" || { echo "  M1 did not apply"; exit 2; }
run_case M1

# M2 -- the tweak is computed and then never advanced. Every 16-byte unit in a
# block gets the same tweak, which is ECB with extra steps: two identical units
# in one block encrypt identically.
echo "=== M2: the tweak never advances ==="
restore
sed -i 's|^        xts_mul_alpha(XTS_T)$|        // xts_mul_alpha(XTS_T)|' "$F"   # lines: 2
grep -q '// xts_mul_alpha(XTS_T)' "$F" || { echo "  M2 did not apply"; exit 2; }
run_case M2

# M3 -- K2 expanded from the same half as K1. XTS with K1 == K2 has a known
# distinguisher, and IEEE 1619 requires them distinct.
echo "=== M3: both schedules come from the same half of the key ==="
restore
sed -i 's|    if aes128_expand(key32 + 16, XTS_EK2) == 0 { return ar_set_err(E_XTS_INIT) }|    if aes128_expand(key32, XTS_EK2) == 0 { return ar_set_err(E_XTS_INIT) }|' "$F"
grep -q 'aes128_expand(key32, XTS_EK2)' "$F" || { echo "  M3 did not apply"; exit 2; }
run_case M3

# M4 -- the second XOR dropped, so the mode is CBC-ish rather than XEX. Still
# invertible, still round-trips, still wrong.
echo "=== M4: the output is not XORed with the tweak ==="
restore
python3 - <<'M4PY'
p='crypto/xts.kr'; s=open(p).read()
old = """        while i < 16 { store8(dst + off + i, load8(XTS_U + i) ^ load8(XTS_T + i))  i = i + 1 }
        xts_mul_alpha(XTS_T)
        off = off + 16
    }
    return 1
}

fn xts_decrypt"""
new = """        while i < 16 { store8(dst + off + i, load8(XTS_U + i))  i = i + 1 }
        xts_mul_alpha(XTS_T)
        off = off + 16
    }
    return 1
}

fn xts_decrypt"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
M4PY
run_case M4

# M5 -- THE HARNESS ITSELF. xt_eq always agrees, so every vector row passes
# whatever the cipher did. If this survives, the campaign above proved nothing:
# it would mean the rows are not comparing anything.
echo "=== M5: the comparison always succeeds (the harness under test) ==="
restore
python3 - <<'M5PY'
p='tests/xtstest.kr'; s=open(p).read()
old = """fn xt_eq(uint64 a, uint64 b, uint64 n) -> uint64 {
    uint64 i = 0"""
new = """fn xt_eq(uint64 a, uint64 b, uint64 n) -> uint64 {
    return 1
    uint64 i = 0"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
M5PY
# THIS MUTANT MUST BE KILLED BY THE NEGATIVE ROWS, not by the vector rows: with
# xt_eq stuck at 1 the vectors all "match", and what fails is the pair that
# asserts two things are DIFFERENT. A suite with only positive rows would not
# notice its own comparator had stopped working.
run_case M5

restore
./build.sh >/tmp/mut-xts-build.txt 2>&1
echo "=== $KILLED killed / $SURVIVED survived ==="
[ "$SURVIVED" -eq 0 ]
