#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/tls_client.kr.
#
# This is the file where a mistake is silent. The record layer either authenticates or it
# does not; the hello messages either parse or they do not. But a key schedule fed the wrong
# transcript hash produces keys that are perfectly SELF-CONSISTENT -- 32 bytes long, stable
# from run to run, and useless against any real peer. There is no error to observe, only a
# connection that dies later somewhere else.
#
# Which is why every row is checked against RFC 8448's published trace rather than against
# this tree's own arithmetic. Almost every mutant below still produces a full set of
# plausible secrets; what it cannot do is produce the ones the RFC prints.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/tls_client.kr"
REF="$DIR/build-net/tlscl_ref.txt"
IMG="$DIR/build-mutcl.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"' EXIT
mkdir -p "$DIR/build-net"
python3 "$DIR/tools/gen_tlsclienttest.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\ntlsclienttest\npoweroff\n' | timeout 180 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "TLSCLIENTTEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "tlscl ${n%:}: $v" || return 1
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

# FIVE MUTANTS SURVIVE, each with its proof. Everything else in this file is observable in
# a published value, which is the advantage of testing against a trace that prints every
# step -- so a survivor here has to earn its place.
#
#   "the context copy is one byte short"
#       PROVED harmless by the layout: std/sha256.kr's 112-byte context ends its live
#       fields at offset 107 (H 0-31, BLOCK 32-95, BUFLEN 96-99, LENLO 100-103, LENHI
#       104-107). Bytes 108-111 are padding, so omitting the last one copies everything
#       that matters. The copy is sized by SHA256_CTX_SIZE rather than by 108 because the
#       padding is not this file's business, and the day the layout grows this mutant
#       becomes a kill.
#
#   "the MAC comparison returns on the first difference"
#       Functionally IDENTICAL: both shapes return 0 for a mismatch and 1 for a match. The
#       property the accumulate-then-test shape has is that it takes the same time either
#       way, and an early return tells an attacker how many leading bytes were right --
#       enough to forge a MAC a byte at a time. No test in this harness can observe timing,
#       so this survives by construction, and the shape must not be "simplified" back.
#
#   "the parse failure is ignored"  (slen != 64 forced true)
#       A CertificateVerify that failed to parse left its scheme and signature pointers
#       unwritten, so what follows verifies whatever was in them and refuses anyway. The
#       check is there so a failed parse is not CONSUMED at all -- the difference is which
#       code decides, not what it decides.
#
#   "an empty leaf is accepted"  (certlen == 0)
#       PROVED redundant by the return value: with the check gone the function returns
#       certlen, which is 0, and 0 is exactly what the caller reads as failure. The check
#       states the refusal where a reader will see it.
#
#   "the certificate_request_context length is ignored"  (i = 1 + ctxlen)
#       PROVED redundant by the check above it: RFC 8446 s4.4.2 says a server's
#       Certificate SHALL have a zero-length context, and tls_cert_leaf now refuses a
#       non-empty one, so ctxlen is 0 wherever this arithmetic runs. (That check did not
#       exist until this campaign: nothing in the file could tell a context-aware parser
#       from one that ignored the field, which is how the missing SHALL was found.)
#
# All five stay.
EQUIV="the context copy is one byte short|the MAC comparison returns on the first difference|the parse failure is ignored|an empty leaf is accepted|the certificate_request_context length is ignored"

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

echo "=== the transcript ==="
mutate "the transcript hash ends the transcript instead of copying it" 'fn tls_tr_hash(uint64 ctx, uint64 out32) {
    u8[112] tmp
    uint64 pt = tmp
    uint64 i = 0
    while i < TLS_TR_SIZE { store8(pt + i, load8(ctx + i)); i = i + 1 }
    sha256_final(pt, out32)
}' 'fn tls_tr_hash(uint64 ctx, uint64 out32) {
    sha256_final(ctx, out32)
}'
mutate "the context copy is one byte short" 'while i < TLS_TR_SIZE { store8(pt + i, load8(ctx + i)); i = i + 1 }' 'while i < (TLS_TR_SIZE - 1) { store8(pt + i, load8(ctx + i)); i = i + 1 }'

echo "=== the key schedule ==="
mutate "the handshake secret is extracted straight from the early secret" 'return tls13_handshake_secret(pe, shared32, out32)' 'hkdf_extract(pe, 32, shared32, 32, out32)
    return 1'
mutate "the master secret extracts the shared secret again, not zeros" 'hkdf_extract(pd, 32, pz, 32, out32)' 'hkdf_extract(pd, 32, pd, 32, out32)'
mutate "the master secret uses a zero-LENGTH ikm, not 32 zeros" 'hkdf_extract(pd, 32, pz, 32, out32)' 'hkdf_extract(pd, 32, pz, 0, out32)'
mutate "the master secret skips the empty-transcript derive" 'if tls13_derive_secret(hs_secret32, DERIVED, 7, peh, pd) == 0 { return 0 }' 'uint64 ii = 0
    while ii < 32 { store8(pd + ii, load8(hs_secret32 + ii)); ii = ii + 1 }'
mutate "the master secret derives over a non-empty hash" 'tls13_empty_hash(peh)
    uint64 DERIVED = "derived"' 'tls13_empty_hash(peh)
    store8(peh, load8(peh) ^ 1)
    uint64 DERIVED = "derived"'

echo "=== the label strings ==="
mutate "the client handshake label says server" 'uint64 CL = "c hs traffic"' 'uint64 CL = "s hs traffic"'
mutate "the two handshake secrets are swapped" 'if tls13_derive_secret(hs_secret32, CL, 12, th32, c_out32) == 0 { return 0 }
    return tls13_derive_secret(hs_secret32, SL, 12, th32, s_out32)' 'if tls13_derive_secret(hs_secret32, SL, 12, th32, c_out32) == 0 { return 0 }
    return tls13_derive_secret(hs_secret32, CL, 12, th32, s_out32)'
mutate "the handshake label length is 11" 'if tls13_derive_secret(hs_secret32, CL, 12, th32, c_out32) == 0 { return 0 }' 'if tls13_derive_secret(hs_secret32, CL, 11, th32, c_out32) == 0 { return 0 }'
mutate "the application labels are the handshake ones" 'uint64 CL = "c ap traffic"' 'uint64 CL = "c hs traffic"'
mutate "the two application secrets are swapped" 'if tls13_derive_secret(master32, CL, 12, th32, c_out32) == 0 { return 0 }
    return tls13_derive_secret(master32, SL, 12, th32, s_out32)' 'if tls13_derive_secret(master32, SL, 12, th32, c_out32) == 0 { return 0 }
    return tls13_derive_secret(master32, CL, 12, th32, s_out32)'
mutate "the exporter label is the resumption one" 'fn tls_exporter_master(uint64 master32, uint64 th32, uint64 out32) -> uint64 {
    uint64 L = "exp master"' 'fn tls_exporter_master(uint64 master32, uint64 th32, uint64 out32) -> uint64 {
    uint64 L = "res master"'
mutate "the exporter label length is 11" 'fn tls_exporter_master(uint64 master32, uint64 th32, uint64 out32) -> uint64 {
    uint64 L = "exp master"
    return tls13_derive_secret(master32, L, 10, th32, out32)' 'fn tls_exporter_master(uint64 master32, uint64 th32, uint64 out32) -> uint64 {
    uint64 L = "exp master"
    return tls13_derive_secret(master32, L, 11, th32, out32)'
mutate "the resumption label is the exporter one" 'fn tls_resumption_master(uint64 master32, uint64 th32, uint64 out32) -> uint64 {
    uint64 L = "res master"' 'fn tls_resumption_master(uint64 master32, uint64 th32, uint64 out32) -> uint64 {
    uint64 L = "exp master"'

echo "=== Finished ==="
mutate "the finished key is the traffic secret itself" 'fn tls_finished_key(uint64 traffic32, uint64 out32) -> uint64 {
    uint64 L = "finished"' 'fn tls_finished_key(uint64 traffic32, uint64 out32) -> uint64 {
    uint64 i = 0
    while i < 32 { store8(out32 + i, load8(traffic32 + i)); i = i + 1 }
    return 1
}
fn tls_finished_key_unused(uint64 traffic32, uint64 out32) -> uint64 {
    uint64 L = "finished"'
mutate "the finished label takes a context" 'return tls13_expand_label(traffic32, L, 8, pe, 0, out32, TLS_HASH_LEN)' 'return tls13_expand_label(traffic32, L, 8, out32, 32, out32, TLS_HASH_LEN)'
mutate "the finished label length is 9" 'return tls13_expand_label(traffic32, L, 8, pe, 0, out32, TLS_HASH_LEN)' 'return tls13_expand_label(traffic32, L, 9, pe, 0, out32, TLS_HASH_LEN)'
mutate "the MAC is over the traffic secret, not the transcript" 'hmac_sha256(pfk, TLS_HASH_LEN, th32, TLS_HASH_LEN, out32)' 'hmac_sha256(pfk, TLS_HASH_LEN, traffic32, TLS_HASH_LEN, out32)'
mutate "the MAC keys with the transcript and messages the key" 'hmac_sha256(pfk, TLS_HASH_LEN, th32, TLS_HASH_LEN, out32)' 'hmac_sha256(th32, TLS_HASH_LEN, pfk, TLS_HASH_LEN, out32)'
mutate "the MAC is a plain hash of the transcript" 'hmac_sha256(pfk, TLS_HASH_LEN, th32, TLS_HASH_LEN, out32)' 'sha256_hash(th32, TLS_HASH_LEN, out32)'

echo "=== verifying Finished ==="
mutate "the MAC comparison returns on the first difference" 'uint64 diff = 0
    uint64 i = 0
    while i < TLS_HASH_LEN {
        diff = diff | (load8(a + i) ^ load8(b + i))
        i = i + 1
    }' 'uint64 diff = 0
    uint64 i = 0
    while i < TLS_HASH_LEN {
        if load8(a + i) != load8(b + i) { return 0 }
        i = i + 1
    }'
mutate "the MAC comparison stops after 16 bytes" 'while i < TLS_HASH_LEN {
        diff = diff | (load8(a + i) ^ load8(b + i))' 'while i < 16 {
        diff = diff | (load8(a + i) ^ load8(b + i))'
mutate "a non-Finished message is accepted" 'if tls_hs_type(msg) != TLS_HS_FINISHED { return 0 }' 'if tls_hs_type(msg) != 0xFF { return 0 }'
mutate "a Finished body of any length is accepted" 'if tls_hs_body_len(msg) != TLS_HASH_LEN { return 0 }' 'if tls_hs_body_len(msg) != 0xFF { return 0 }'
mutate "the framing check is skipped" 'fn tls_verify_finished(uint64 s_hs_traffic32, uint64 th32, uint64 msg, uint64 mlen) -> uint64 {
    if tls_hs_ok(msg, mlen) == 0 { return 0 }' 'fn tls_verify_finished(uint64 s_hs_traffic32, uint64 th32, uint64 msg, uint64 mlen) -> uint64 {
    if tls_hs_ok(msg, mlen) == 2 { return 0 }'
mutate "the MAC is read from the header, not the body" 'return tls_mac_equal(pw, msg + 4)' 'return tls_mac_equal(pw, msg)'
mutate "the built Finished has no header" 'tls_hs_write_header(out, TLS_HS_FINISHED, TLS_HASH_LEN)' 'tls_hs_write_header(out, TLS_HS_FINISHED, 0)'
mutate "the built Finished writes its MAC over the header" 'if tls_finished_mac(c_hs_traffic32, th32, out + 4) == 0 { return 0 }' 'if tls_finished_mac(c_hs_traffic32, th32, out) == 0 { return 0 }'
mutate "the built length omits the header" 'return 4 + TLS_HASH_LEN
}' 'return TLS_HASH_LEN
}'

echo "=== CertificateVerify: the signed structure ==="
mutate "the padding is 63 spaces" 'while i < 64 { store8(out + i, 0x20); i = i + 1 }' 'while i < 63 { store8(out + i, 0x20); i = i + 1 }'
mutate "the padding is zeros, not spaces" 'while i < 64 { store8(out + i, 0x20); i = i + 1 }' 'while i < 64 { store8(out + i, 0x00); i = i + 1 }'
mutate "the context string says client" 'uint64 CTX = "TLS 1.3, server CertificateVerify"' 'uint64 CTX = "TLS 1.3, client CertificateVerify"'
mutate "the context string is copied one byte short" 'while i < 33 { store8(out + 64 + i, load8(CTX + i)); i = i + 1 }' 'while i < 32 { store8(out + 64 + i, load8(CTX + i)); i = i + 1 }'
mutate "the separator is a space" 'store8(out + 97, 0)' 'store8(out + 97, 0x20)'
mutate "the separator is skipped and the hash moves up" 'while i < TLS_HASH_LEN { store8(out + 98 + i, load8(th32 + i)); i = i + 1 }' 'while i < TLS_HASH_LEN { store8(out + 97 + i, load8(th32 + i)); i = i + 1 }'
mutate "the content length is 129" 'static uint64 TLS_CV_CONTENT_LEN = 130' 'static uint64 TLS_CV_CONTENT_LEN = 129'

echo "=== CertificateVerify: parsing and the pin ==="
mutate "the signature length is not checked against the body" 'if (4 + slen) != blen { return 0 }' 'if (4 + slen) != 0xFFFFFFFF { return 0 }'
mutate "a signature of any length is accepted" 'if slen != 64 { return 0 }' 'if slen != 0xFF { return 0 }'
mutate "the signature scheme is not checked" 'if load64(ps) != TLS_SIG_ED25519 { return 0 }' 'if load64(ps) != 0xFFFF { return 0 }'
mutate "the scheme checked is ecdsa" 'if load64(ps) != TLS_SIG_ED25519 { return 0 }' 'if load64(ps) != TLS_SIG_ECDSA_P256_SHA256 { return 0 }'
mutate "the signature is verified over the transcript hash alone" 'return ed_verify(pinned_key32, pc, TLS_CV_CONTENT_LEN, load64(pp))' 'return ed_verify(pinned_key32, th32, 32, load64(pp))'
mutate "the verdict of ed_verify is ignored" 'return ed_verify(pinned_key32, pc, TLS_CV_CONTENT_LEN, load64(pp))' 'ed_verify(pinned_key32, pc, TLS_CV_CONTENT_LEN, load64(pp))
    return 1'
mutate "the parse failure is ignored" 'uint64 slen = tls_cv_parse(msg, mlen, ps, pp)
    if slen != 64 { return 0 }' 'uint64 slen = tls_cv_parse(msg, mlen, ps, pp)
    if slen != 64 { slen = 64 }'

echo "=== finding the key, and the Certificate message ==="
# The five mutants that targeted the Ed25519 prefix search are gone with the search itself.
# Finding a key in a certificate is crypto/der.kr's job now, and tools/mutate_der.sh covers it
# against real RSA and ECDSA certificates -- 39 killed, 4 reasoned, 0 survivors.
mutate "the certificate_request_context length is ignored" 'uint64 i = 1 + ctxlen' 'uint64 i = 1'
# Anchored on the leaf reader's copy: tls_cert_chain repeats the same three lines, and this
# mutant is about the leaf parser.
mutate "the certificate list length is not checked against the body" \
    'if (i + listlen) != blen { return 0 }
    if listlen < 3 { return 0 }' \
    'if (i + listlen) != 0xFFFFFFFF { return 0 }
    if listlen < 3 { return 0 }'
mutate "the leaf length is read as 16 bits" 'uint64 certlen = (load8(b + i) << 16) | (load8(b + i + 1) << 8) | load8(b + i + 2)' 'uint64 certlen = (load8(b + i + 1) << 8) | load8(b + i + 2)'
mutate "the leaf pointer skips its own length" 'store64(out_ptr, b + i)' 'store64(out_ptr, b + i + 3)'
mutate "an empty leaf is accepted" 'if certlen == 0 { return 0 }' 'if certlen == 0xFFFFFFFF { return 0 }'
mutate "the leaf may extend past the message" 'if (i + certlen) > blen { return 0 }' 'if (i + certlen) > 0xFFFFFFFF { return 0 }'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
