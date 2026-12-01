#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# Mutation testing for crypto/sha512.kr.
#
# The suite went green on its first run, matching hashlib on all eleven vectors.
# That is precisely the situation this project treats as unproven: eleven passing
# rows say nothing about whether any of them CAN fail. A hash is also the worst
# case for false confidence -- a wrong rotation amount produces a digest that is
# perfectly stable and self-consistent, and only disagrees with the rest of the world.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/sha512.kr"
REF="$DIR/build-net/sha512_ref.txt"
IMG="$DIR/build-mut512.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"' EXIT

mkdir -p "$DIR/build-net"
python3 "$DIR/tools/sha512_ref.py" > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\nsha512test\npoweroff\n' | timeout 90 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "SHA512TEST DONE" || return 1
    while read -r _ n h; do
        printf '%s' "$out" | grep -qF "sha512 ${n%:}: $h" || return 1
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

killed=0; survived=0; noop=0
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
    if run; then echo "  SURVIVED: $name"; survived=$((survived+1))
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== mutations ==="
# Every rotation amount, individually. These are what distinguish SHA-512 from its
# siblings, and a wrong one is invisible without external vectors.
mutate "Sigma0 rotation 28 -> 27" 'sha512_rotr(x, 28)' 'sha512_rotr(x, 27)'
mutate "Sigma0 rotation 34 -> 35" 'sha512_rotr(x, 34)' 'sha512_rotr(x, 35)'
mutate "Sigma0 rotation 39 -> 38" 'sha512_rotr(x, 39)' 'sha512_rotr(x, 38)'
mutate "Sigma1 rotation 14 -> 13" 'sha512_rotr(x, 14)' 'sha512_rotr(x, 13)'
mutate "Sigma1 rotation 18 -> 19" 'sha512_rotr(x, 18)' 'sha512_rotr(x, 19)'
mutate "Sigma1 rotation 41 -> 40" 'sha512_rotr(x, 41)' 'sha512_rotr(x, 40)'
mutate "sigma0 rotation 1 -> 2"   'sha512_rotr(x, 1)' 'sha512_rotr(x, 2)'
mutate "sigma0 rotation 8 -> 7"   'sha512_rotr(x, 8) ^ (x >> 7)' 'sha512_rotr(x, 7) ^ (x >> 7)'
mutate "sigma0 shift 7 -> 6"      '^ (x >> 7)' '^ (x >> 6)'
mutate "sigma1 rotation 19 -> 20" 'sha512_rotr(x, 19)' 'sha512_rotr(x, 20)'
mutate "sigma1 rotation 61 -> 60" 'sha512_rotr(x, 61)' 'sha512_rotr(x, 60)'
mutate "sigma1 shift 6 -> 5"      'sha512_rotr(x, 61) ^ (x >> 6)' 'sha512_rotr(x, 61) ^ (x >> 5)'
# ROTR degraded to a plain shift: the top bits are dropped instead of wrapping.
mutate "rotr becomes a plain shift" \
  'return (x >> n) | (x << (64 - n))' 'return (x >> n)'
# The logical functions.
mutate "ch loses its complement" \
  '(e & f) ^ ((e ^ 0xFFFFFFFFFFFFFFFF) & g)' '(e & f) ^ (e & g)'
mutate "maj drops a term" '(a & b) ^ (a & c) ^ (b & c)' '(a & b) ^ (a & c)'
# The message schedule indices.
mutate "schedule uses w[i-14] not w[i-15]" 'load64(wp + (i - 15) * 8)' 'load64(wp + (i - 14) * 8)'
mutate "schedule uses w[i-3] not w[i-2]"   'load64(wp + (i - 2) * 8)' 'load64(wp + (i - 3) * 8)'
mutate "schedule uses w[i-17] not w[i-16]" 'load64(wp + (i - 16) * 8)' 'load64(wp + (i - 17) * 8)'
mutate "schedule uses w[i-6] not w[i-7]"   'load64(wp + (i - 7) * 8)' 'load64(wp + (i - 6) * 8)'
# Round count and block size.
mutate "79 rounds instead of 80" '    while i < 80 {
        u64 t1' '    while i < 79 {
        u64 t1'
mutate "the schedule stops at 79" 'while i < 80 {
        u64 s0' 'while i < 79 {
        u64 s0'
# Byte order, which a round trip through load/store would hide.
mutate "big-endian load reads little-endian" \
  'u64 v = load8(p) << 56' 'u64 v = load8(p) << 0'
mutate "big-endian store writes little-endian" \
  'store8(p + 0, (v >> 56) & 0xFF)' 'store8(p + 0, (v >> 0) & 0xFF)'
# Padding: the boundary and the marker.
mutate "padding boundary 112 -> 111" 'if buflen > 112 {' 'if buflen > 111 {'
mutate "padding pads to 111 not 112" 'while buflen < 112 {' 'while buflen < 111 {'
mutate "the 0x80 marker becomes 0x81" 'store8(ctx + SHA512_OFF_BLOCK + buflen, 0x80)' \
  'store8(ctx + SHA512_OFF_BLOCK + buflen, 0x81)'
mutate "length trailer in bytes, not bits" 'len << 3' 'len << 2'
# State and constants.
mutate "one initial state word is wrong" \
  'store64(ctx + SHA512_OFF_H + 0, 0x6a09e667f3bcc908)' \
  'store64(ctx + SHA512_OFF_H + 0, 0x6a09e667f3bcc909)'
mutate "one round constant is wrong" \
  'store64(k + 0, 0x428a2f98d728ae22)' 'store64(k + 0, 0x428a2f98d728ae23)'
mutate "the final add is a replace" \
  'store64(ctx + SHA512_OFF_H + 0,  load64(ctx + SHA512_OFF_H + 0) + a)' \
  'store64(ctx + SHA512_OFF_H + 0,  a)'
# The incremental path.
mutate "update never flushes a full buffer" 'if buflen == 128 {' 'if buflen == 129 {'
mutate "update tops up one byte too few" 'u64 need = 128 - buflen' 'u64 need = 127 - buflen'
mutate "whole-block loop is off by one" 'while (pos + 128) <= len {' 'while (pos + 128) < len {'

echo "=== killed=$killed survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
