#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/hkdf.kr. It matched RFC 4231, RFC 5869 and RFC 8448 on the
# first run, which this tree treats as unproven -- and a key schedule is the worst
# case for false confidence, because a wrong one is perfectly self-consistent and
# simply cannot talk to any other implementation.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/hkdf.kr"
REF="$DIR/build-net/hkdf_ref.txt"
IMG="$DIR/build-muthk.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"' EXIT
mkdir -p "$DIR/build-net"
python3 "$DIR/tools/hkdf_ref.py" > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\nhkdftest\npoweroff\n' | timeout 90 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "HKDFTEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "hkdf ${n%:}: $v" || return 1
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
# PROVABLY EQUIVALENT, not uncovered: both guards skip a call that is already a
# no-op. sha256_update with len 0 adds 0 to the length counter and runs no loop
# iterations, so `if tlen != 0` and `if ilen != 0` only avoid a function call. The
# guards stay because they state the intent -- T(0) is empty, info may be absent --
# but nothing observable depends on them.
EQUIV="expand omits info|expand never chains T"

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
    if [ "$before" = "$after" ]; then echo "  NO-OP:    $name"; noop=$((noop+1)); return; fi
    if run; then
        if printf '%s' "$name" | grep -qE "^($EQUIV)$"; then
            echo "  equivalent (proved): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== HMAC ==="
mutate "ipad constant 0x36 -> 0x35" 'store8(pi + i, kb ^ 0x36)' 'store8(pi + i, kb ^ 0x35)'
mutate "opad constant 0x5C -> 0x5D" 'kb ^ 0x5C' 'kb ^ 0x5D'
mutate "ipad and opad are swapped" 'store8(pi + i, kb ^ 0x36)
        store8(ctx + HMAC_OFF_OPAD + i, kb ^ 0x5C)' 'store8(pi + i, kb ^ 0x5C)
        store8(ctx + HMAC_OFF_OPAD + i, kb ^ 0x36)'
mutate "block size 64 -> 32" 'static uint64 HMAC_BLOCK  = 64' 'static uint64 HMAC_BLOCK  = 32'
mutate "a long key is truncated, not hashed" 'sha256_hash(key, klen, pk)' 'sha256_hash(key, 64, pk)'
mutate "the long-key branch never triggers" 'if klen > HMAC_BLOCK {' 'if klen > 100000 {'
mutate "outer hash omits the inner digest" 'sha256_update(po, pin, HASH_LEN)' 'sha256_update(po, pin, 0)'
mutate "outer hash omits the opad" 'sha256_update(po, ctx + HMAC_OFF_OPAD, HMAC_BLOCK)' 'sha256_update(po, ctx + HMAC_OFF_OPAD, 0)'

echo "=== HKDF ==="
mutate "extract swaps salt and IKM" 'hmac_sha256(salt, slen, ikm, ilen, prk32)' 'hmac_sha256(ikm, ilen, salt, slen, prk32)'
mutate "expand starts the counter at 0" 'uint64 counter = 1' 'uint64 counter = 0'
mutate "expand feeds T(0) as 32 zero bytes" 'uint64 tlen = 0                     // T(0) is empty' 'uint64 tlen = 32'
mutate "expand omits the counter byte" 'hmac_sha256_update(pc, pcb, 1)' 'hmac_sha256_update(pc, pcb, 0)'
mutate "expand omits info" 'if ilen != 0 { hmac_sha256_update(pc, info, ilen) }' 'if ilen != 99 { hmac_sha256_update(pc, info, ilen) }'
mutate "expand never chains T" 'if tlen != 0 { hmac_sha256_update(pc, pt, tlen) }' 'if tlen != 99 { hmac_sha256_update(pc, pt, tlen) }'
mutate "expand order is info then T" 'if tlen != 0 { hmac_sha256_update(pc, pt, tlen) }
        if ilen != 0 { hmac_sha256_update(pc, info, ilen) }' 'if ilen != 0 { hmac_sha256_update(pc, info, ilen) }
        if tlen != 0 { hmac_sha256_update(pc, pt, tlen) }'
mutate "expand block bound is 8161" 'if olen > 8160 { return 0 }' 'if olen > 8161 { return 0 }'

echo "=== the TLS 1.3 label ==="
mutate "the prefix loses its space" 'uint64 PFX = "tls13 "' 'uint64 PFX = "tls13"'
mutate "the prefix length says 5" 'store8(out + 2, 6 + llen)' 'store8(out + 2, 5 + llen)'
mutate "the length field is little-endian" 'store8(out, (olen >> 8) & 0xFF)
    store8(out + 1, olen & 0xFF)' 'store8(out, olen & 0xFF)
    store8(out + 1, (olen >> 8) & 0xFF)'
mutate "the prefix is copied over the label" 'while i < llen { store8(out + 9 + i, load8(label + i)); i = i + 1 }' 'while i < llen { store8(out + 8 + i, load8(label + i)); i = i + 1 }'
mutate "the context length byte is omitted" 'store8(out + pos, clen)' 'store8(out + pos, 0)'
mutate "derive_secret passes an empty context" 'return tls13_expand_label(secret32, label, llen, thash32, HASH_LEN, out32, HASH_LEN)' 'return tls13_expand_label(secret32, label, llen, thash32, 0, out32, HASH_LEN)'
mutate "the capacity check is dropped" 'if total > cap { return 0 }' 'if total > 100000 { return 0 }'
mutate "the label-length check is dropped" 'if (6 + llen) > 255 { return 0 }' 'if (6 + llen) > 100000 { return 0 }'
mutate "the context-length check is dropped" 'if clen > 255 { return 0 }' 'if clen > 100000 { return 0 }'

echo "=== the schedule ==="
mutate "early_secret uses a 31-byte PSK" 'hkdf_extract(pz, 32, pz, 32, out32)' 'hkdf_extract(pz, 32, pz, 31, out32)'
mutate "handshake_secret skips the derive step" 'hkdf_extract(pd, 32, shared32, 32, out32)' 'hkdf_extract(early32, 32, shared32, 32, out32)'
mutate "handshake_secret swaps its arguments" 'hkdf_extract(pd, 32, shared32, 32, out32)' 'hkdf_extract(shared32, 32, pd, 32, out32)'
mutate "the derived label is 6 chars" 'tls13_derive_secret(early32, DERIVED, 7, peh, pd)' 'tls13_derive_secret(early32, DERIVED, 6, peh, pd)'
mutate "the empty hash is a zero block" 'sha256_hash(pd, 0, out32)' 'sha256_hash(pd, 1, out32)'

echo "=== killed=$killed equivalent=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
