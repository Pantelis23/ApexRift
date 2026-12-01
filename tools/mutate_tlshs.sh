#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/tls_handshake.kr. All 59 rows matched on the first run, which
# this tree treats as unproven rather than encouraging.
#
# Hello parsing is an unusually good place for false confidence, because most of the file
# is CHECKS, and a check that never fires looks exactly like a check that works. The
# vectors make that worse rather than better: RFC 8448's ServerHello is well formed, so
# every guard in the file is silent while parsing it. Only the engineered rows can tell
# a live check from a dead one -- and only if each of them trips the check it was written
# for, which is what this script measures.
#
# The alert codes are what make it possible at all. Nearly every mutant below still
# REFUSES the input; it refuses it for a different reason. A test that asserted only
# "rejected" would let most of these live.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/tls_handshake.kr"
REF="$DIR/build-net/tlshs_ref.txt"
IMG="$DIR/build-muths.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"' EXIT
mkdir -p "$DIR/build-net"
python3 "$DIR/tools/gen_tlshstest.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    # 60s rather than 90: one mutant (the SNI bound) turns a refusal into a 2^64-iteration
    # copy loop, and its kill IS the timeout.
    out="$(printf '\ntlshstest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "TLSHSTEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "tlshs ${n%:}: $v" || return 1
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

# SEVEN GUARDS ARE REDUNDANT WITH A LATER CHECK THAT PRODUCES THE SAME ALERT, and cannot
# be isolated through the public interface. Named individually with the reasoning, so that
# any OTHER survivor still fails this script:
#
#   "the message-length floor is dropped"  (mlen < 4)
#       tls_hs_ok's own mlen < 4 test catches the same inputs with the same alert. The
#       floor here exists so tls_hs_type and tls_hs_body_len are never called on a buffer
#       too short to hold a header -- a memory-safety guard, and unobservable in an
#       identity-mapped address space where reading three bytes past a literal succeeds.
#
#   "a body too short for a random is accepted"  (blen < 35)
#       PROVED, not sampled: with the floor gone, i is 35 after the session id length
#       byte, and blen is at most 34, so `(i + sidlen) > blen` is 35 + sidlen > 34 --
#       true for every sidlen, including whatever byte is read from past the end. Every
#       short body therefore takes the same decode_error by a different route. The floor
#       is what stops `load8(b + 34)` reading outside the message to get there.
#
#   "the builder's self-check is disabled"  ((p - out) != total)
#       It compares two independently derived lengths -- a sum of field sizes and a walked
#       pointer. Any disagreement between them ALSO changes the emitted bytes, which the
#       byte comparison catches, so the check can never be the only thing that fires. It
#       stays because it localises the failure: a length bug becomes a refusal here rather
#       than a hello that is quietly the wrong shape.
#
#   "the extension header bound is dropped"  ((i + 4) > elen)
#       The body bound below rejects the same blocks with the same alert. This one stops
#       four bytes being read past the block first. Same category as the floor above.
#
#   "the extension body bound is dropped"        ((i + 4 + n) > elen)
#   "the extension walk need not land exactly"   (i != elen)
#       A MUTUALLY REDUNDANT PAIR, and the proof runs both ways. The loop only exits when
#       i >= elen, and i can exceed elen only by stepping over an extension that does not
#       fit -- so "no extension overruns" and "the walk lands exactly on elen" are the
#       same statement about the same block. Either check alone rejects exactly the blocks
#       the other does, which is why removing either one leaves every row green.
#
#       The first version of this file claimed only the forward direction ("given the body
#       bound, the walk cannot end past elen"). That was true and incomplete: it is what
#       let the body-bound mutant survive a run in which the landing check was already
#       excused. Both stay -- the bound is the RFC's sentence about extensions, the landing
#       check is the invariant -- and either becomes load-bearing the moment the other is
#       loosened.
#
#   "the key_share minimum is dropped"  (kslen < 4)
#       For a share too short to hold its own header, the (4 + klen) != kslen check refuses
#       it with the same decode_error. The minimum stops klen being read from beyond the
#       extension in the first place.
#
# All seven stay. Every one of them is a bound that keeps a read inside its buffer, and the
# redundancy is an accident of where the other checks happen to sit.
EQUIV="the extension body bound is dropped|a body too short for a random is accepted|the message-length floor is dropped|the builder's self-check is disabled|the extension header bound is dropped|the extension walk need not land exactly|the key_share minimum is dropped"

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

echo "=== primitives ==="
mutate "16-bit reads are little-endian" 'return (load8(p) << 8) | load8(p + 1)' 'return load8(p) | (load8(p + 1) << 8)'
mutate "the handshake length ignores its top byte" 'return (load8(msg + 1) << 16) | (load8(msg + 2) << 8) | load8(msg + 3)' 'return (load8(msg + 2) << 8) | load8(msg + 3)'
mutate "the written length is shifted by a byte" 'store8(out + 3, blen & 0xFF)' 'store8(out + 3, (blen >> 8) & 0xFF)'
mutate "byte comparison stops after one byte" 'fn tls_bytes_eq(uint64 a, uint64 b, uint64 n) -> uint64 {
    uint64 i = 0
    while i < n {' 'fn tls_bytes_eq(uint64 a, uint64 b, uint64 n) -> uint64 {
    uint64 i = 0
    while i < 1 {'
mutate "a message may be longer than it declares" 'if (tls_hs_body_len(msg) + 4) != mlen { return 0 }' 'if (tls_hs_body_len(msg) + 4) > mlen { return 0 }'

echo "=== the ClientHello: fields ==="
mutate "legacy_version is 0x0304" 'tls_put16(p, 0x0303)                   // legacy_version, frozen at TLS 1.2' 'tls_put16(p, 0x0304)                   // legacy_version, frozen at TLS 1.2'
mutate "the random is 31 bytes" 'while i < 32 { store8(p + i, load8(random32 + i)); i = i + 1 }' 'while i < 31 { store8(p + i, load8(random32 + i)); i = i + 1 }'
mutate "the session id length byte is zero" 'store8(p, sidlen)' 'store8(p, 0)'
mutate "the cipher suite list claims four bytes" 'tls_put16(p, 2)                        // cipher_suites, two bytes of it' 'tls_put16(p, 4)                        // cipher_suites, two bytes of it'
mutate "the offered suite is AES-128-GCM" 'tls_put16(p + 2, TLS_SUITE_CHACHA20_SHA256)' 'tls_put16(p + 2, TLS_SUITE_AES128_GCM_SHA256)'
mutate "the compression list is empty" 'store8(p, 1)                           // legacy_compression_methods: null only' 'store8(p, 0)                           // legacy_compression_methods: null only'
mutate "the extension block length is two short" 'tls_put16(elen_at, p - ext_start)' 'tls_put16(elen_at, (p - ext_start) - 2)'
mutate "the handshake header length includes itself" 'tls_hs_write_header(out, TLS_HS_CLIENT_HELLO, (p - out) - 4)' 'tls_hs_write_header(out, TLS_HS_CLIENT_HELLO, p - out)'

echo "=== the ClientHello: extensions ==="
mutate "the SNI extension length is one short" 'tls_put16(p + 2, 5 + snilen)' 'tls_put16(p + 2, 4 + snilen)'
mutate "the ServerNameList length is one short" 'tls_put16(p + 4, 3 + snilen)       // ServerNameList length' 'tls_put16(p + 4, 2 + snilen)       // ServerNameList length'
mutate "the SNI name type is not host_name" 'store8(p + 6, 0)                   // name_type: host_name' 'store8(p + 6, 1)                   // name_type: host_name'
mutate "the supported_groups list length is 4" 'tls_put16(p + 4, 2)                    // NamedGroupList length' 'tls_put16(p + 4, 4)                    // NamedGroupList length'
# Anchored on the supported_groups list: the same line appears again in key_share, and
# this mutant is about what we OFFER, not what we send a share for.
mutate "the offered group is not x25519" '    tls_put16(p + 4, 2)                    // NamedGroupList length
    tls_put16(p + 6, TLS_GROUP_X25519)' '    tls_put16(p + 4, 2)                    // NamedGroupList length
    tls_put16(p + 6, 0x0017)'
mutate "ed25519 is not offered first" 'tls_put16(p + 6, TLS_SIG_ED25519)' 'tls_put16(p + 6, TLS_SIG_RSA_PSS_RSAE_SHA256)'
mutate "the signature scheme list length is 8" 'tls_put16(p + 4, 6)                    // SignatureSchemeList length' 'tls_put16(p + 4, 8)                    // SignatureSchemeList length'
mutate "supported_versions uses a 16-bit list length" 'store8(p + 4, 2)' 'store8(p + 4, 3)'
mutate "the offered version is TLS 1.2" 'tls_put16(p + 5, 0x0304)               // TLS 1.3, the real version' 'tls_put16(p + 5, 0x0303)               // TLS 1.3, the real version'
mutate "the key share group is secp256r1" 'tls_put16(p + 4, 36)                   // client_shares list length
    tls_put16(p + 6, TLS_GROUP_X25519)' 'tls_put16(p + 4, 36)                   // client_shares list length
    tls_put16(p + 6, 0x0017)'
mutate "the key_exchange length is 31" 'tls_put16(p + 8, 32)                   // key_exchange length' 'tls_put16(p + 8, 31)                   // key_exchange length'
mutate "the client_shares list length is 34" 'tls_put16(p + 4, 36)                   // client_shares list length' 'tls_put16(p + 4, 34)                   // client_shares list length'

echo "=== the ClientHello: lengths and bounds ==="
mutate "tls_ch_len is two short on the extensions" 'uint64 exts = 8 + 12 + 7 + 42' 'uint64 exts = 8 + 12 + 7 + 40'
mutate "tls_ch_len forgets a byte of the SNI header" 'if snilen > 0 { exts = exts + 9 + snilen }' 'if snilen > 0 { exts = exts + 8 + snilen }'
mutate "tls_ch_len omits the compression field" 'return 4 + 2 + 32 + 1 + sidlen + 4 + 2 + 2 + exts' 'return 4 + 2 + 32 + 1 + sidlen + 4 + 2 + exts'
mutate "the session id bound allows 64 bytes" 'if sidlen > 32 { return 0 }' 'if sidlen > 64 { return 0 }'
mutate "the SNI length bound is effectively removed" 'if snilen > 65535 { return 0 }' 'if snilen > 0xFFFFFFFFFFFFFFF0 { return 0 }'
mutate "the output capacity is not checked" 'if total > outcap { return 0 }' 'if total > 0xFFFFFFFFFFFFFFFF { return 0 }'
mutate "the builder's self-check is disabled" 'if (p - out) != total { return 0 }' 'if (p - out) != 0xFFFFFFFF { return 0 }'

echo "=== the ServerHello: framing ==="
mutate "the message-length floor is dropped" 'if mlen < 4 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if mlen < 1 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "any message type is accepted" 'if tls_hs_type(msg) != TLS_HS_SERVER_HELLO {' 'if tls_hs_type(msg) == 0xFF {'
mutate "the declared length is not checked" 'if tls_hs_ok(msg, mlen) == 0 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if tls_hs_ok(msg, mlen) == 2 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "a body too short for a random is accepted" 'if blen < 35 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if blen < 1 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "legacy_version must be 0x0304" 'if tls_get16(b) != 0x0303 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }' 'if tls_get16(b) != 0x0304 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }'

echo "=== the ServerHello: the session id echo ==="
mutate "the session id may be 64 bytes" 'if sidlen > 32 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if sidlen > 64 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the session id may run past the message" 'if (i + sidlen) > blen { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if (i + sidlen) > 0xFFFFFFFF { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the echoed length need not match" 'if sidlen != want_sidlen { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }' 'if sidlen != 0xFF { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }'
mutate "the echoed bytes are not compared" 'if tls_bytes_eq(b + i, want_sid, sidlen) == 0 {' 'if tls_bytes_eq(b + i, want_sid, sidlen) == 2 {'

echo "=== the ServerHello: what the server chose ==="
mutate "the offered suite list is indexed by byte" 'if tls_get16(offered + j + j) == suite { found = 1 }' 'if tls_get16(offered + j) == suite { found = 1 }'
mutate "an unoffered suite is accepted" 'if found == 0 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }' 'if found == 2 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }'
mutate "compression must be 1" 'if load8(b + i) != 0 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }' 'if load8(b + i) != 1 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }'

echo "=== the ServerHello: extensions ==="
mutate "the extension block may stop short of the body" 'if (i + elen) != blen { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if (i + elen) > blen { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the extension block is not validated" 'if tls_ext_valid(exts, elen) == 0 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if tls_ext_valid(exts, elen) == 2 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the extension header bound is dropped" 'if (i + 4) > elen { return 0 }' 'if (i + 4) > 0xFFFFFFFF { return 0 }'
mutate "the extension body bound is dropped" 'if (i + 4 + n) > elen { return 0 }' 'if (i + 4 + n) > 0xFFFFFFFF { return 0 }'
mutate "the extension walk need not land exactly" 'if i != elen { return 0 }' 'if i > elen { return 0 }'
mutate "extension search does not skip the body" '        i = i + 4 + n
    }
    return 0
}' '        i = i + 4
    }
    return 0
}'

echo "=== the ServerHello: the downgrade sentinel ==="
mutate "the downgrade sentinel is not checked" 'if tls_is_downgrade(random) == 1 {' 'if tls_is_downgrade(random) == 2 {'
mutate "the sentinel is looked for one byte early" 'if tls_bytes_eq(random32 + 24, D, 7) == 0 { return 0 }' 'if tls_bytes_eq(random32 + 23, D, 7) == 0 { return 0 }'
mutate "any random ending in DOWNGRD is refused" 'uint64 last = load8(random32 + 31)
    if last == 0x01 { return 1 }
    if last == 0x00 { return 1 }
    return 0' 'return 1'
mutate "only the 1.2 sentinel is recognised" 'if last == 0x00 { return 1 }' 'if last == 0x02 { return 1 }'

echo "=== the ServerHello: the negotiated version ==="
mutate "a missing supported_versions is a handshake failure" 'if tls_ext_find(exts, elen, TLS_EXT_SUPPORTED_VERSIONS, pp, pl) == 0 {
        return tls_sh_fail(res, TLS_ALERT_PROTOCOL_VERSION)
    }' 'if tls_ext_find(exts, elen, TLS_EXT_SUPPORTED_VERSIONS, pp, pl) == 0 {
        return tls_sh_fail(res, TLS_ALERT_HANDSHAKE_FAILURE)
    }'
mutate "supported_versions may be three bytes" 'if load64(pl) != 2 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if load64(pl) != 3 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the negotiated version must be 1.2" 'if tls_get16(load64(pp)) != 0x0304 {' 'if tls_get16(load64(pp)) != 0x0303 {'

echo "=== the ServerHello: HelloRetryRequest ==="
mutate "the HRR sentinel is compared over 31 bytes" 'uint64 hrr = tls_bytes_eq(random, tls_hrr_random(), 32)' 'uint64 hrr = tls_bytes_eq(random, tls_hrr_random(), 31)'
mutate "the HRR sentinel's last byte is wrong" '\xc8\xa8\x33\x9c"' '\xc8\xa8\x33\x9d"'
mutate "the HRR flag is never set" 'store64(res + TLS_SH_HRR, hrr)' 'store64(res + TLS_SH_HRR, 0)'
mutate "a HRR without a key_share is refused" 'if hrr == 1 { return 1 }' 'if hrr == 2 { return 1 }'
mutate "a HRR key_share may be any length" 'if kslen != 2 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if kslen != 0xFF { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the HRR group is read two bytes late" 'store64(res + TLS_SH_GROUP, tls_get16(ks))' 'store64(res + TLS_SH_GROUP, tls_get16(ks + 2))'

echo "=== the ServerHello: the key share ==="
mutate "a missing key_share is an illegal parameter" 'return tls_sh_fail(res, TLS_ALERT_HANDSHAKE_FAILURE)' 'return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER)'
mutate "the key_share minimum is dropped" 'if kslen < 4 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if kslen < 1 { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the inner key length is not checked against the extension" 'if (4 + klen) != kslen { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }' 'if (4 + klen) != 0xFFFFFFFF { return tls_sh_fail(res, TLS_ALERT_DECODE_ERROR) }'
mutate "the share group is not checked" 'if group != TLS_GROUP_X25519 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }' 'if group != 0x0017 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }'
mutate "a 31-byte share is accepted" 'if klen != 32 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }' 'if klen != 31 { return tls_sh_fail(res, TLS_ALERT_ILLEGAL_PARAMETER) }'
mutate "the share pointer includes its own header" 'store64(res + TLS_SH_SHARE, ks + 4)' 'store64(res + TLS_SH_SHARE, ks)'
mutate "the share length includes its own header" 'store64(res + TLS_SH_SHARELEN, klen)' 'store64(res + TLS_SH_SHARELEN, kslen)'
mutate "the chosen suite is not reported" 'store64(res + TLS_SH_HRR, hrr)
    store64(res + TLS_SH_SUITE, suite)' 'store64(res + TLS_SH_HRR, hrr)
    store64(res + TLS_SH_SUITE, 0)'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
