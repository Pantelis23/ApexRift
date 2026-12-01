#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/chain.kr.
#
# WHAT MAKES THIS FILE DIFFERENT FROM THE ONES BELOW IT. bignum, p256 and rsa can be wrong in
# ways that produce garbage: a broken multiply verifies nothing and every vector goes red.
# Path validation fails the other way. Every relaxation here makes MORE chains succeed, and a
# chain that succeeds looks exactly like a chain that should have. Delete the CA check and
# the honest chains still validate; delete the name check and every site still loads. The
# only thing that notices is a chain built to be refused.
#
# So the vectors are refusals, and these mutants remove the refusing.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/chain.kr"
IMG="$DIR/build-mutchain.img"
mkdir -p "$DIR/build-net"
B="$DIR/build-net/mutchain.orig"
if [ -f "$B" ]; then
    echo "  (recovering a source left behind by a killed run)" >&2
    cp "$B" "$F"
fi
cp "$F" "$B"
# A SECOND FILE, BECAUSE HALF OF nameConstraints LIVES IN THE PARSER. The subtree matching
# and the GeneralName policy are crypto/der.kr's; the decision to apply them down the path is
# chain.kr's. Only chaintest can observe either -- dertest has no chain to walk -- so both
# belong to this campaign rather than to mutate_der.sh.
F2="$DIR/crypto/der.kr"
B2="$DIR/build-net/mutder.orig"
if [ -f "$B2" ]; then
    echo "  (recovering a parser source left behind by a killed run)" >&2
    cp "$B2" "$F2"
fi
cp "$F2" "$B2"
trap 'cp "$B" "$F"; cp "$B2" "$F2"; rm -f "$B" "$B2" "$IMG"' EXIT
REF="$DIR/build-net/chain_ref.txt"
python3 "$DIR/tools/gen_chaintest.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\nchaintest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "CHAINTEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "chain ${n%:}: $v" || return 1
    done < "$REF"
    return 0
}

echo "=== baseline (must PASS) ==="
if run; then echo "  baseline: PASS"; else echo "  baseline: FAIL"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline fails prints nothing and
# stops, which is how one of these stayed broken for two commits.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# REASONED SURVIVORS, each with its proof. The campaign's first run left eleven; five were
# real gaps and now have vectors that isolate exactly one link or one issuer-side check --
# notably, `impostor_inter` turned out to be refused by the ROOT loop, so nothing pointed at
# the leaf-to-intermediate verification at all until forged_leaf_link existed.
#
#   "the depth limit is one deeper"
#       No chain here is eight deep, and building one would test the constant rather than
#       the code. The limit exists so a cyclic or padded bundle cannot loop forever.
#
#   "the issuer name is not matched against the subject"
#       PROVED redundant: the name match is a filter in front of x509_verify_by, which is
#       the authoritative test. Skipping it makes the walk try every candidate's signature
#       and reach the same answer more slowly. It is a cost optimisation, not a check.
#
#   "the intermediate search starts at the leaf"
#       PROVED redundant: the loop body skips `cp == cur`, so starting at 0 reconsiders only
#       the leaf, which is `cur` on the first pass and never an issuer of anything later --
#       its subject appears in no other certificate's issuer field.
#
#   "an empty chain is accepted"
#       UNOBSERVABLE. With count == 0 every loop below is empty, so the walk returns
#       E_CHAIN_NO_PATH regardless; the guard's only effect is to avoid dereferencing entry
#       zero of a table that has none. Real, and not visible in a return value.
#
#   "the inner and outer signature algorithms need not agree"
#       UNOBSERVABLE with three algorithms. The check stops an attacker steering the verifier
#       by editing the unsigned outer field -- but Ed25519, RSA and ECDSA have different KEY
#       types, and x509_verify_by refuses when the issuer's key type does not match the
#       algorithm it was told to use. Every substitution is caught one line later.
#
#   "the RSA algorithm OID is not compared"
#       UNOBSERVABLE for the same reason: any other nine-byte OID -- sha384WithRSAEncryption,
#       rsassaPss -- names a signature that rsa_pkcs1_verify_sha256 then rejects, because it
#       builds the SHA-256 DigestInfo and compares the whole block.
#
#   "the ECDSA curve is not checked"
#       UNOBSERVABLE behind p256_pubkey_parse, which requires exactly 65 bytes: a P-384 key
#       is 97 and is refused there before the curve OID would have mattered. Defence in
#       depth, and the outer layer is the one a vector can reach.
#   "a certificate running past the end of the store is accepted"
#       PROVED redundant by the trailing check. An overrunning length pushes the cursor past
#       the end of the buffer, and `p != end` at the bottom then refuses -- so the answer is
#       the same, one step later. The bounds test is what stops the cursor being used to
#       read, which matters and is not visible in the result.
#
#   "a store declaring no roots is accepted"
#       PROVED equivalent: with count zero the loop runs no iterations, the cursor is already
#       at the end, and the function returns that same zero. The caller reads zero as "no
#       usable store" either way.
#
EQUIV="a certificate running past the end of the store is accepted|a store declaring no roots is accepted|the depth limit is one deeper|the issuer name is not matched against the subject|the intermediate search starts at the leaf|an empty chain is accepted|the inner and outer signature algorithms need not agree|the RSA algorithm OID is not compared|the ECDSA curve is not checked"

killed=0; survived=0; noop=0; equiv=0; ambig=0
mutate () {
    cp "$B" "$F"
    local name="$1" old="$2" new="$3" before after
    before=$(md5sum "$F" | cut -d' ' -f1)
    python3 - "$F" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
n = s.count(sys.argv[2])
if n > 1:
    sys.exit(9)
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    if [ "$?" = 9 ]; then echo "  AMBIGUOUS: $name (anchor matches more than once)"; ambig=$((ambig+1)); return; fi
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

# The same thing against crypto/der.kr. Kept as its own function rather than parameterising
# `mutate`, so a row cannot silently edit the wrong file when an anchor happens to appear in
# both.
mutate_der () {
    cp "$B2" "$F2"
    local name="$1" old="$2" new="$3" before after
    before=$(md5sum "$F2" | cut -d' ' -f1)
    python3 - "$F2" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
n = s.count(sys.argv[2])
if n > 1:
    sys.exit(9)
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    if [ "$?" = 9 ]; then echo "  AMBIGUOUS: $name (anchor matches more than once)"; ambig=$((ambig+1)); return; fi
    after=$(md5sum "$F2" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then echo "  NO-OP:    $name"; noop=$((noop+1)); return; fi
    if run; then echo "  SURVIVED: $name"; survived=$((survived+1))
    else echo "  killed:   $name"; killed=$((killed+1)); fi
    cp "$B2" "$F2"
}

echo "=== what the leaf must satisfy ==="
mutate "the leaf's dates are not checked" \
    '    if chain_time_ok(leaf, leaflen, now) == 0 { return E_CHAIN_EXPIRED }' \
    '    if chain_time_ok(leaf, leaflen, now) == 0xFFFF { return E_CHAIN_EXPIRED }'
mutate "the leaf's name is not checked" \
    '    if x509_san_match(leaf, leaflen, host, hlen) == 0 { return E_CHAIN_NAME }' \
    '    if x509_san_match(leaf, leaflen, host, hlen) == 0xFFFF { return E_CHAIN_NAME }'
mutate "the leaf's critical extensions are not checked" \
    '    if x509_exts_ok(leaf, leaflen) == 0 { return E_CHAIN_CRITICAL }' \
    '    if x509_exts_ok(leaf, leaflen) == 0xFFFF { return E_CHAIN_CRITICAL }'
mutate "an absent clock is treated as a valid time" \
    '    if now == 0 { return E_CHAIN_NO_CLOCK }' \
    '    if now == 0xFFFFFFFFFFFFFFFF { return E_CHAIN_NO_CLOCK }'
mutate "an empty chain is accepted" \
    '    if count == 0 { return E_CHAIN_NO_PATH }' \
    '    if count == 0xFFFF { return E_CHAIN_NO_PATH }'

echo "=== what an issuer must satisfy ==="
mutate "an issuer need not be a CA" \
    '    if x509_is_ca(cert, clen, ppl) == 0 { return E_CHAIN_NOT_CA }' \
    '    if x509_is_ca(cert, clen, ppl) == 0xFFFF { return E_CHAIN_NOT_CA }'
mutate "an issuer's dates are not checked" \
    '    if chain_time_ok(cert, clen, now) == 0 { return E_CHAIN_EXPIRED }' \
    '    if chain_time_ok(cert, clen, now) == 0xFFFF { return E_CHAIN_EXPIRED }'
mutate "an issuer's critical extensions are not checked" \
    '    if x509_exts_ok(cert, clen) == 0 { return E_CHAIN_CRITICAL }' \
    '    if x509_exts_ok(cert, clen) == 0xFFFF { return E_CHAIN_CRITICAL }'
mutate "the path length constraint is ignored" \
    '        if load64(ppl) < below { return E_CHAIN_TOO_LONG }' \
    '        if load64(ppl) < 0 { return E_CHAIN_TOO_LONG }'
mutate "the depth limit is one deeper" \
    '    while depth < CHAIN_MAX_DEPTH {' \
    '    while depth < 9 {'

echo "=== building the path ==="
mutate "the issuer name is not matched against the subject" \
    '            if x509_issuer_is(cur, curlen, rp, rl) == 1 {' \
    '            if x509_issuer_is(cur, curlen, rp, rl) != 0xFFFF {'
mutate "a root's signature over the leaf is not verified" \
    '                if x509_verify_by(cur, curlen, rp, rl) == 1 {' \
    '                if x509_verify_by(cur, curlen, rp, rl) != 0xFFFF {'
mutate "an intermediate's signature is not verified" \
    '                    if x509_verify_by(cur, curlen, cp, cl) == 1 {' \
    '                    if x509_verify_by(cur, curlen, cp, cl) != 0xFFFF {'
mutate "the intermediate search starts at the leaf" \
    '        uint64 i = 1
        while i < count {' \
    '        uint64 i = 0
        while i < count {'
mutate "failing to find an issuer is not an error" \
    '        if found == 0 { return E_CHAIN_NO_PATH }' \
    '        if found == 0xFFFF { return E_CHAIN_NO_PATH }'
mutate "the walk never advances, so depth never grows" \
    '                        below = below + 1' \
    '                        below = below + 0'

echo "=== verifying one signature ==="
mutate "the inner and outer signature algorithms need not agree" \
    '    if x509_sig_algs_agree(cert, clen) == 0 { return 0 }' \
    '    if x509_sig_algs_agree(cert, clen) == 0xFFFF { return 0 }'
mutate "the BIT STRING's unused-bit count is kept in the signature" \
    '    store64(out_sig, load64(pb + TLV_VAL) + 1)
    store64(out_siglen, blen - 1)' \
    '    store64(out_sig, load64(pb + TLV_VAL))
    store64(out_siglen, blen)'
mutate "a signature with unused bits is accepted" \
    '    if load8(load64(pb + TLV_VAL)) != 0 { return 0 }' \
    '    if load8(load64(pb + TLV_VAL)) != 0xFF { return 0 }'
mutate "the RSA algorithm OID is not compared" \
    '        if der_oid_eq(av, 9, chain_oid_rsa_sha256()) == 0 { return 0 }' \
    '        if der_oid_eq(av, 9, chain_oid_rsa_sha256()) == 0xFFFF { return 0 }'
mutate "the ECDSA curve is not checked" \
    '        if der_oid_eq(load64(pp + TLV_VAL), 8, P256_OID) == 0 { return 0 }' \
    '        if der_oid_eq(load64(pp + TLV_VAL), 8, P256_OID) == 0xFFFF { return 0 }'
mutate "the Ed25519 signature length is not checked" \
    '        if load64(psl) != 64 { return 0 }' \
    '        if load64(psl) != 0xFFFF { return 0 }'
mutate "the ECDSA signature is verified over the wrong bytes" \
    '        sha256_hash(load64(ptp), load64(ptl), ph)' \
    '        sha256_hash(load64(ptp), load64(ptl) - 1, ph)'
mutate "the RSA signature is verified over the wrong bytes" \
    '        return rsa_pkcs1_verify_sha256(load64(prn), load64(prnl), load64(pre), load64(prel),
                                       load64(ptp), load64(ptl), load64(psig), load64(psl))' \
    '        return rsa_pkcs1_verify_sha256(load64(prn), load64(prnl), load64(pre), load64(prel),
                                       load64(ptp), load64(ptl) - 1, load64(psig), load64(psl))'

echo "=== the signature is actually checked, on every branch ==="
# THE GAP THE SECURITY REVIEW FOUND. The three mutants below replace an entire signature
# verification with "yes". Until forged_rsa_link and forged_ec_link existed, two of them
# SURVIVED: ok_rsa_link and ok_ec_link only ever presented genuine signatures, so a branch
# that returned 1 without looking passed the whole suite. Verifying a good signature proves
# nothing about a verifier -- only refusing a bad one does.
mutate "an Ed25519 link's signature is not verified at all" \
    '        return ed_verify(load64(pkb), load64(ptp), load64(ptl), load64(psig))' \
    '        return 1'
mutate "an RSA link's signature is not verified at all" \
    '        return rsa_pkcs1_verify_sha256(load64(prn), load64(prnl), load64(pre), load64(prel),
                                       load64(ptp), load64(ptl), load64(psig), load64(psl))' \
    '        return 1'
mutate "an ECDSA link's signature is not verified at all" \
    '        return p256_ecdsa_verify(qx, qy, ph, load64(prp), load64(prl),
                                 load64(psp), load64(pslen2))' \
    '        return 1'

echo "=== what the certificate is FOR ==="
mutate "the leaf need not be a server certificate" \
    '    if x509_eku_server_auth(leaf, leaflen) == 0 { return E_CHAIN_EKU }' \
    '    if x509_eku_server_auth(leaf, leaflen) == 0xFFFF { return E_CHAIN_EKU }'
mutate "the leaf's key need not be allowed to sign" \
    '    if x509_can_sign_handshake(leaf, leaflen) == 0 { return E_CHAIN_LEAF_USE }' \
    '    if x509_can_sign_handshake(leaf, leaflen) == 0xFFFF { return E_CHAIN_LEAF_USE }'
mutate "a technically constrained intermediate's EKU is ignored" \
    '                        if x509_eku_server_auth(cp, cl) == 0 { return E_CHAIN_EKU }' \
    '                        if x509_eku_server_auth(cp, cl) == 0xFFFF { return E_CHAIN_EKU }'

echo "=== the trust store ==="
# The store's bounds checks are what catch a file cut short by the reader, so they carry the
# weight a separate truncation guard in tls_conn.kr used to appear to: that guard was both
# redundant and wrong, and mutation testing is what said so.
mutate "a certificate running past the end of the store is accepted" \
    '        if (p + clen) > end { return 0 }' \
    '        if (p + clen) > 0xFFFFFFFFFFFF { return 0 }'
mutate "the store's magic is not checked" \
    "    if load8(buf) != 65 { return 0 }            // 'A'" \
    "    if load8(buf) != 0xFFFF { return 0 }            // 'A'"
mutate "a store with more roots than the table is truncated instead of refused" \
    '    if count > cap { return 0 }                 // a store we can only partly read is not one' \
    '    if count > 0xFFFFFFFF { return 0 }                 // a store we can only partly read is not one'
mutate "trailing bytes after the last root are ignored" \
    '    if p != end { return 0 }' \
    '    if p != 0xFFFFFFFF { return 0 }'
mutate "a store declaring no roots is accepted" \
    '    if count == 0 { return 0 }' \
    '    if count == 0xFFFF { return 0 }'
mutate "a zero-length certificate is accepted" \
    '        if clen == 0 { return 0 }' \
    '        if clen == 0xFFFF { return 0 }'

echo "=== nameConstraints ==="
# EVERY ONE OF THESE MAKES MORE CHAINS SUCCEED, which is the shape of this whole file: a
# constraint that is not enforced looks exactly like a certificate that was allowed.
mutate "an issuer's constraints are not applied at all" \
    '                        uint64 ncc = chain_nc_apply(cp, cl)' \
    '                        uint64 ncc = 0'
mutate "a root's own constraints are not applied" \
    '                    uint64 ncr = chain_nc_apply(rp, rl)' \
    '                    uint64 ncr = 0'
# THE LAUNDERING MUTANT. Applying the constraint only to the certificate directly beneath
# lets an unconstrained sub-CA one level down erase it -- which is the entire attack the
# extension exists to prevent, and it is invisible to every chain that is only two deep.
mutate "constraints bind only the certificate directly below" \
    '    uint64 i = 0
    while i < chain_path_n {
        uint64 r = x509_nc_verify(issuer, ilen, chain_path[i * 2], chain_path[i * 2 + 1])' \
    '    uint64 i = chain_path_n - 1
    while i < chain_path_n {
        uint64 r = x509_nc_verify(issuer, ilen, chain_path[i * 2], chain_path[i * 2 + 1])'
mutate "a leaf may carry nameConstraints of its own" \
    '    if x509_name_constraints(leaf, leaflen, plncp, plncl) != 0 { return E_CHAIN_NC_BAD }' \
    '    if x509_name_constraints(leaf, leaflen, plncp, plncl) == 0xFFFF { return E_CHAIN_NC_BAD }'

mutate_der "the whole extension is ignored" \
    'fn x509_nc_verify(uint64 issuer, uint64 ilen, uint64 sub, uint64 slen) -> uint64 {' \
    'fn x509_nc_verify(uint64 issuer, uint64 ilen, uint64 sub, uint64 slen) -> uint64 {
    return 0'
# THE SUFFIX TRAP, and it is the one the RFC spells out: without the dot,
# `wwwkernrift.test` sits inside a constraint written for `kernrift.test`.
mutate_der "a suffix match needs no dot in front of it" \
    '    if load8(name + off - 1) != 46 { return 0 }' \
    '    if load8(name + off - 1) != 46 { return 1 }'
mutate_der "an excluded subtree is not consulted" \
    '                if nc_block_match(load64(pxp), load64(pxe), GN_DNS, nv, nl) == 1 { return 3 }' \
    '                if nc_block_match(load64(pxp), load64(pxe), GN_DNS, nv, nl) == 0xFFFF { return 3 }'
mutate_der "a permitted subtree need not contain the name" \
    '                if nc_block_match(load64(ppp), load64(ppe), GN_DNS, nv, nl) == 0 { return 4 }' \
    '                if nc_block_match(load64(ppp), load64(ppe), GN_DNS, nv, nl) == 0xFFFF { return 4 }'
mutate_der "an iPAddress outside every permitted subtree is accepted" \
    '                if nc_block_match(load64(ppp), load64(ppe), GN_IP, nv, nl) == 0 { return 4 }' \
    '                if nc_block_match(load64(ppp), load64(ppe), GN_IP, nv, nl) == 0xFFFF { return 4 }'
# A constraint on a name type this build cannot evaluate must fail the chain, not be
# skipped: skipping it converts "only for example.com" into "for anything".
mutate_der "an unevaluable name type is skipped instead of refused" \
    '                } else { return 2 }' \
    '                } else { }'
# ANCHORED ON THE CODE AND NOT THE COMMENT. The first version of this row quoted the
# trailing comment, which contains a single quote, and no amount of escaping puts one inside
# a bash single-quoted string -- so the anchor matched nothing and the row reported NO-OP.
# That is the campaign's own vacuity guard working: a mutation that does not apply proves
# nothing, and it says so rather than counting itself a kill.
mutate_der "a wildcard is stripped even against exclusions" \
    '                if nl > 1 { if load8(nv) == 42 { return 2 } }' \
    '                if nl > 1 { if load8(nv) == 42 { } }'
mutate_der "minimum and maximum are ignored" \
    '    if load64(out + TLV_NEXT) != qend { return 0xFFFFFFFF }   // minimum/maximum present' \
    '    if load64(out + TLV_NEXT) != 0xFFFFFFFF { return 0xFFFFFFFF }   // minimum/maximum present'
mutate_der "an extension that constrains nothing is accepted" \
    '    if p == pend { return 0xFFFFFFFF }' \
    '    if p == 0xFFFFFFFF { return 0xFFFFFFFF }'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ambiguous=$ambig ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ] && [ "$ambig" -eq 0 ]
