#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/tls_record.kr. It matched RFC 8448's published key/iv and
# cross-sealed with python-cryptography on the first run -- which this tree treats as
# unproven. A record layer is a good place for false confidence: seal and open are
# each other's inverse, so a wrong nonce or a wrong AAD round-trips perfectly and
# fails only against another implementation.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/tls_record.kr"
REF="$DIR/build-net/tlsrec_ref.txt"
IMG="$DIR/build-muttr.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"' EXIT
mkdir -p "$DIR/build-net"
python3 "$DIR/tools/gen_tlsrectest.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\ntlsrectest\npoweroff\n' | timeout 90 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "TLSRECTEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "tlsrec ${n%:}: $v" || return 1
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
# TWO GUARDS ARE REDUNDANT WITH LATER CHECKS and cannot be isolated through the public
# interface. Named with the reasoning so any OTHER survivor still fails this script:
#
#   "a too-short record is accepted"  (reclen < 5+16+1)
#       For a record whose header agrees with its size, reclen < 22 implies
#       ct_len < 17, which the tag-only bound rejects; for an inconsistent header the
#       declared-length check rejects. Its unique value is refusing reclen < 5 BEFORE
#       load8(rec+3) reads past the end -- a memory-safety guard, not an outcome
#       difference, and unobservable while the test buffer is large.
#
#   "the tag-only bound is dropped"  (ct_len < 17)
#       ct_len == 16 gives inner_len == 0, and an empty inner plaintext has no content
#       type, so the n == 0 rejection catches it. The bound stops a zero-length
#       decryption from being attempted at all.
#
# Both stay. They turn a malformed record into an immediate rejection instead of a
# computation over nothing, and the redundancy disappears the moment either side moves.
EQUIV="a too-short record is accepted|the tag-only bound is dropped"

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
            echo "  redundant (reasoned): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== the nonce ==="
mutate "the sequence number goes at the front" 'uint64 at_i = (TLS_IV_LEN - 8) + i' 'uint64 at_i = i'
mutate "the sequence number replaces instead of XORs" 'store8(out12 + at_i, load8(out12 + at_i) ^ b)' 'store8(out12 + at_i, b)'
mutate "the sequence number is little-endian" 'uint64 shift = (7 - i) * 8' 'uint64 shift = i * 8'
mutate "only four bytes of sequence are used" 'while i < 8 {' 'while i < 4 {'

echo "=== the key schedule labels ==="
mutate "the key label is 'iv'" 'uint64 KEY = "key"' 'uint64 KEY = "iv"'
mutate "the key label length is 2" 'tls13_expand_label(secret32, KEY, 3, pe, 0, out, keylen)' 'tls13_expand_label(secret32, KEY, 2, pe, 0, out, keylen)'
mutate "the key derivation passes a context" 'tls13_expand_label(secret32, KEY, 3, pe, 0, out, keylen)' 'tls13_expand_label(secret32, KEY, 3, pe, 1, out, keylen)'
mutate "the iv label length is 3" 'tls13_expand_label(secret32, IV, 2, pe, 0, out, ivlen)' 'tls13_expand_label(secret32, IV, 3, pe, 0, out, ivlen)'

echo "=== the header and additional data ==="
mutate "the outer type is handshake, not app data" 'store8(out,     TLS_CT_APPDATA)' 'store8(out,     TLS_CT_HANDSHAKE)'
mutate "the legacy version is 0x0304" 'store8(out + 2, 0x03)
    store8(out + 3, (ctlen >> 8) & 0xFF)' 'store8(out + 2, 0x04)
    store8(out + 3, (ctlen >> 8) & 0xFF)'
mutate "the length field is little-endian" 'store8(out + 3, (ctlen >> 8) & 0xFF)
    store8(out + 4, ctlen & 0xFF)' 'store8(out + 3, ctlen & 0xFF)
    store8(out + 4, (ctlen >> 8) & 0xFF)'
mutate "the header length omits the tag" 'uint64 ct_len = inner_len + TLS_TAG_LEN' 'uint64 ct_len = inner_len'
mutate "the AAD is four bytes, not five" 'aead_seal(key32, pn, out, TLS_HDR_LEN, ip, inner_len' 'aead_seal(key32, pn, out, 4, ip, inner_len'
mutate "seal uses no AAD at all" 'aead_seal(key32, pn, out, TLS_HDR_LEN, ip, inner_len' 'aead_seal(key32, pn, out, 0, ip, inner_len'
mutate "open uses a four-byte AAD" 'aead_open(key32, pn, rec, TLS_HDR_LEN, rec + TLS_HDR_LEN, inner_len' 'aead_open(key32, pn, rec, 4, rec + TLS_HDR_LEN, inner_len'

echo "=== the inner plaintext ==="
mutate "the content type is not appended" 'store8(ip + clen, ctype)' 'store8(ip + clen, 0)'
mutate "the content type goes first" 'store8(ip + clen, ctype)' 'store8(ip, ctype)'
mutate "padding is not zeroed" 'while i < npad { store8(ip + clen + 1 + i, 0); i = i + 1 }' 'while i < npad { store8(ip + clen + 1 + i, 1); i = i + 1 }'
mutate "the inner length omits the type byte" 'uint64 inner_len = clen + 1 + npad' 'uint64 inner_len = clen + npad'
mutate "open reads the outer content type" 'store8(ctype_out, load8(ip + n - 1))' 'store8(ctype_out, load8(rec))'
mutate "open keeps the content-type byte in the plaintext" 'uint64 plen = n - 1' 'uint64 plen = n'
mutate "padding is stripped from the front" 'if load8(ip + n - 1) != 0 { break }' 'if load8(ip + inner_len - n) != 0 { break }'

echo "=== the refusals ==="
mutate "an all-zero inner plaintext is accepted" 'if n == 0 { return 0 }' 'if n == 0 { return 1 }'
mutate "the declared length is not checked" 'if (TLS_HDR_LEN + ct_len) != reclen { return 0 }' 'if (TLS_HDR_LEN + ct_len) != 0xFFFFFFFF { return 0 }'
mutate "a too-short record is accepted" 'if reclen < (TLS_HDR_LEN + TLS_TAG_LEN + 1) { return 0 }' 'if reclen < 1 { return 0 }'
mutate "the tag-only bound is dropped" 'if ct_len < (TLS_TAG_LEN + 1) { return 0 }' 'if ct_len < 1 { return 0 }'
mutate "the output capacity is not checked" 'if inner_len > outcap { return 0 }' 'if inner_len > 0xFFFFFFFF { return 0 }'
mutate "the plaintext size limit is dropped" 'if inner_len > TLS_MAX_PLAINTEXT { return 0 }' 'if inner_len > 0xFFFFFFFF { return 0 }'
mutate "aead_open's verdict is ignored" 'if aead_open(key32, pn, rec, TLS_HDR_LEN, rec + TLS_HDR_LEN, inner_len,
                 rec + TLS_HDR_LEN + inner_len, ip) == 0 { return 0 }' 'aead_open(key32, pn, rec, TLS_HDR_LEN, rec + TLS_HDR_LEN, inner_len,
                 rec + TLS_HDR_LEN + inner_len, ip)'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
