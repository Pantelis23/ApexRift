#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/der.kr.
#
# A certificate parser is where a lenient bug becomes a security bug. DER has exactly one
# encoding per value, and that is the only reason something this small can parse it safely:
# a parser that also accepts BER's alternatives is accepting two byte strings that mean the
# same thing, which is how one implementation's "this certificate is for example.com"
# becomes another's "this one is for evil.com".
#
# So most of these mutants make the parser MORE ACCEPTING, and the rows that must catch them
# are the hand-built certificates with exactly one rule broken. The rest attack the walk
# itself -- landing on the wrong field of a TBSCertificate is silent, because every field is
# a TLV and the wrong one still parses.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/der.kr"
REF="$DIR/build-net/der_ref.txt"
IMG="$DIR/build-mutder.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"' EXIT
mkdir -p "$DIR/build-net"
python3 "$DIR/tools/gen_dertest.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\ndertest\npoweroff\n' | timeout 90 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "DERTEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "der ${n%:}: $v" || return 1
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

# FOUR REASONED SURVIVORS. The other eleven from the first run were not equivalent at all --
# they were checks no vector reached, and tools/gen_dertest.py grew ten certificates to reach
# them. (Building those exposed a fault in the generator itself: its outer SEQUENCE was
# written with a two-byte length unconditionally, which for a 200-byte body is non-minimal,
# so every new vector was refused by the minimality rule before reaching the rule it was
# written for.)
#
#   "indefinite length is accepted"  (lb == 0x80)
#       PROVED redundant: 0x80 means n = 0 length bytes, so len stays 0, and the minimality
#       rule refuses any long-form length below 128. The explicit test names the BER feature
#       being refused, where the minimality rule refuses it by accident.
#
#   "the length bytes themselves may run past the end"  ((p + 2 + n) > end)
#       A memory-safety bound. Without it the length is assembled from bytes past the buffer,
#       and the value it produces is then refused by the bound on the whole TLV -- the same
#       outcome by a route that has already read out of bounds.
#
#   "a two-byte tag is accepted"  ((tag & 0x1F) == 0x1F)
#       High-tag-number form. Nothing in a certificate uses one, and without the check the
#       following byte is read as a length instead of as part of the tag -- which produces
#       nonsense that the length rules then refuse. The check makes "a tag this code cannot
#       name" an explicit refusal rather than a misreading that happens to fail.
#
#   "the field walk is off by one"  (while i <= want)
#       PROVED equivalent: the loop returns as soon as i == want, so the extra iteration the
#       mutant allows is unreachable. Nothing observable depends on the bound.
EQUIV="indefinite length is accepted|the length bytes themselves may run past the end|a two-byte tag is accepted|the field walk is off by one"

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

echo "=== reading one TLV ==="
mutate "indefinite length is accepted" 'if lb == 0x80 { return 0 }' 'if lb == 0xFF { return 0 }'
mutate "a non-minimal short length is accepted" 'if len < 0x80 { return 0 }' 'if len < 0 { return 0 }'
mutate "a non-minimal two-byte length is accepted" 'if n == 2 { if len < 0x100 { return 0 } }' 'if n == 2 { if len < 0 { return 0 } }'
mutate "a value may extend past its parent" 'if (p + hdr + len) > end { return 0 }' 'if (p + hdr + len) > 0xFFFFFFFFFFFFFFFF { return 0 }'
mutate "the length bytes themselves may run past the end" 'if (p + 2 + n) > end { return 0 }' 'if (p + 2 + n) > 0xFFFFFFFFFFFFFFFF { return 0 }'
mutate "a two-byte tag is accepted" 'if (tag & 0x1F) == 0x1F { return 0 }' 'if (tag & 0x1F) == 0xFF { return 0 }'
# Anchored on der_read's length byte: `uint64 hdr = 2` also appears in the SPKI helper,
# and this mutant is about the TLV reader.
mutate "the header is one byte" 'uint64 lb = load8(p + 1)
    uint64 len = 0
    uint64 hdr = 2' 'uint64 lb = load8(p + 1)
    uint64 len = 0
    uint64 hdr = 1'
mutate "the long-form length is little-endian" 'len = (len << 8) | load8(p + 2 + i)' 'len = len | (load8(p + 2 + i) << (8 * i))'
mutate "a four-byte length is accepted" 'if n > 3 { return 0 }' 'if n > 8 { return 0 }'
mutate "the value pointer includes the header" 'store64(out + TLV_VAL, p + hdr)' 'store64(out + TLV_VAL, p)'
mutate "the next pointer omits the header" 'store64(out + TLV_NEXT, p + hdr + len)' 'store64(out + TLV_NEXT, p + len)'
mutate "der_expect does not check the tag" 'if load64(out + TLV_TAG) != tag { return 0 }' 'if load64(out + TLV_TAG) != 0xFFFF { return 0 }'

echo "=== walking a certificate ==="
mutate "trailing bytes after the certificate are ignored" 'if load64(po + TLV_NEXT) != end { return 0 }' 'if load64(po + TLV_NEXT) > end { return 0 }'
mutate "the outer structure need not be a SEQUENCE" 'if der_expect(cert, end, DER_SEQUENCE, po) == 0 { return 0 }' 'if der_expect(cert, end, DER_SEQUENCE, po) == 2 { return 0 }'
mutate "the version field is assumed present" 'if load64(pf + TLV_TAG) == DER_CTX0 { p = load64(pf + TLV_NEXT) }' 'p = load64(pf + TLV_NEXT)'
mutate "the version field is never skipped" 'if load64(pf + TLV_TAG) == DER_CTX0 { p = load64(pf + TLV_NEXT) }' 'if load64(pf + TLV_TAG) == 0xFF { p = load64(pf + TLV_NEXT) }'
mutate "the field walk is off by one" 'while i <= want {' 'while i <= (want + 1) {'
mutate "the SPKI is field 4, not 5" 'if x509_tbs_field(cert, clen, 5, pf) == 0 { return 0 }
    if load64(pf + TLV_TAG) != DER_SEQUENCE { return 0 }' 'if x509_tbs_field(cert, clen, 4, pf) == 0 { return 0 }
    if load64(pf + TLV_TAG) != DER_SEQUENCE { return 0 }'
mutate "validity is field 2, not 3" 'if x509_tbs_field(cert, clen, 3, pf) == 0 { return 0 }' 'if x509_tbs_field(cert, clen, 2, pf) == 0 { return 0 }'

echo "=== the SubjectPublicKeyInfo ==="
mutate "the SPKI hash covers only the contents, not the header" 'uint64 hdr = 2
    if total >= 0x80 { hdr = 3 }' 'uint64 hdr = 0
    if total >= 0x80 { hdr = 0 }'
mutate "a two-byte header is assumed for every SPKI" 'if total >= 0x100 { hdr = 4 }' 'if total >= 0x100 { hdr = 3 }'
mutate "the SPKI length omits its header" 'store64(out_len, total + hdr)' 'store64(out_len, total)'
mutate "the algorithm OID is read as any tag" 'return der_expect(ap, aend, DER_OID, out)' 'return der_read(ap, aend, out)'
mutate "the key bits include the unused-bit count" 'store64(out_ptr, load64(pb + TLV_VAL) + 1)' 'store64(out_ptr, load64(pb + TLV_VAL))'
mutate "the key length includes the unused-bit count" 'store64(out_len, blen - 1)' 'store64(out_len, blen)'
mutate "a BIT STRING with unused bits is accepted as a key" 'if load8(load64(pb + TLV_VAL)) != 0 { return 0 }' 'if load8(load64(pb + TLV_VAL)) != 0xFF { return 0 }'
mutate "the key may be any tag, not a BIT STRING" 'if der_expect(after, end, DER_BITSTRING, pb) == 0 { return 0 }' 'if der_expect(after, end, DER_BITSTRING, pb) == 2 { return 0 }'
mutate "the AlgorithmIdentifier is not skipped before the key" 'uint64 after = der_skip(p, end)' 'uint64 after = p'

echo "=== time ==="
mutate "a two-digit year is always 20xx" 'if yy >= 50 { year = 1900 + yy } else { year = 2000 + yy }' 'year = 2000 + yy'
mutate "the sliding window turns at 40, not 50" 'if yy >= 50 { year = 1900 + yy }' 'if yy >= 40 { year = 1900 + yy }'
mutate "a UTCTime may be any length" 'if n != 13 { return 0 }' 'if n != 0xFF { return 0 }'
mutate "a GeneralizedTime may be any length" 'if n != 15 { return 0 }' 'if n != 0xFF { return 0 }'
mutate "a time need not end in Z" 'if load8(p + n - 1) != 90 { return 0 }' 'if load8(p + n - 1) != 0xFF { return 0 }'
mutate "the GeneralizedTime century is ignored" 'year = c * 100 + y' 'year = 2000 + y'
mutate "month 13 is accepted" 'if mon > 12 { return 0 }' 'if mon > 99 { return 0 }'
mutate "day 0 is accepted" 'if day < 1 { return 0 }' 'if day < 0 { return 0 }'
mutate "hour 24 is accepted" 'if hh > 23 { return 0 }' 'if hh > 99 { return 0 }'
mutate "the fields are read two bytes early" 'uint64 mon = der_two(p + dpos)' 'uint64 mon = der_two(p + dpos - 2)'
mutate "a non-digit parses as zero" 'fn der_digit(uint64 c) -> uint64 {
    if c < 48 { return 0xFF }
    if c > 57 { return 0xFF }' 'fn der_digit(uint64 c) -> uint64 {
    if c < 48 { return 0 }
    if c > 57 { return 0 }'
mutate "the two-digit reader ignores its tens place" 'return a * 10 + b' 'return b'
mutate "a window that ends before it starts is accepted" 'if na < nb { return 0 }' 'if na < 0 { return 0 }'
mutate "notBefore and notAfter are swapped" 'store64(out_nb, nb)
    store64(out_na, na)' 'store64(out_nb, na)
    store64(out_na, nb)'
mutate "the second time is read from the first" 'if der_read(load64(p1 + TLV_NEXT), end, p2) == 0 { return 0 }' 'if der_read(p, end, p2) == 0 { return 0 }'

echo "=== stage 3: extensions, names and the SAN ==="
# THE NAME MATCHER IS WHERE A MISTAKE IS A MISISSUANCE. Every relaxation below turns one
# certificate into a certificate for somebody else's host, and none of them is visible in a
# handshake that succeeds.
mutate "the wildcard matches a whole subtree" \
    'if load8(host + i) == 46 { return 0 }' \
    'if load8(host + i) == 0xFFFF { return 0 }'
mutate "the wildcard matches the bare domain too" \
    'if hlen <= slen { return 0 }' \
    'if hlen <= 0xFFFFFFFF { return 0 }'
mutate "a partial wildcard label is accepted" \
    'if load8(name + 1) != 46 { return 0 }       // the wildcard must be the whole label' \
    'if load8(name + 1) != 0xFF { return 0 }       // the wildcard must be the whole label'
mutate "*.test is accepted" \
    'if dots < 2 { return 0 }' \
    'if dots < 0 { return 0 }'
mutate "a NUL inside the name ends it instead of refusing" \
    'if load8(name + i) == 0 { return 0 }' \
    'if load8(name + i) == 0xFFFF { return 0 }'
mutate "names are compared case-sensitively" \
    'if dns_lower(load8(name + i)) != dns_lower(load8(host + i)) { return 0 }' \
    'if load8(name + i) != load8(host + i) { return 0 }'
mutate "a shorter name matches a longer host" \
    'if nlen != hlen { return 0 }' \
    'if nlen > hlen { return 0 }'
mutate "the wildcard suffix is not compared at all" \
    'if dns_lower(load8(suffix + i)) != dns_lower(load8(host + off + i)) { return 0 }' \
    'if dns_lower(load8(suffix + i)) != dns_lower(load8(suffix + i)) { return 0 }'
mutate "only the first SAN entry is considered" \
    '            if dns_name_match(load64(pg + TLV_VAL), load64(pg + TLV_LEN), host, hlen) == 1 {
                return 1
            }' \
    '            return dns_name_match(load64(pg + TLV_VAL), load64(pg + TLV_LEN), host, hlen)'
mutate "any GeneralName is treated as a dNSName" \
    'if load64(pg + TLV_TAG) == 0x82 {' \
    'if load64(pg + TLV_TAG) != 0xFFFF {'

echo "=== stage 3: criticality and constraints ==="
mutate "an unknown critical extension is accepted" \
    'if known == 0 { return 0 }' \
    'if known == 0xFFFF { return 0 }'
mutate "criticality is read from the wrong boolean value" \
    'if load8(load64(pf + TLV_VAL)) == 0xFF {' \
    'if load8(load64(pf + TLV_VAL)) == 0x00 {'
# x509_extensions became TRI-STATE (1 read / 0 malformed / 2 absent) because these two
# outcomes had been sharing a return value: a certificate whose extensions block would not
# parse was indistinguishable from one that had none, and the second is allowed.
mutate "a certificate with no extensions is refused instead of allowed" \
    '    if got == 2 { return 1 }                                // none at all: nothing to check' \
    '    if got == 2 { return 0 }                                // none at all: nothing to check'
mutate "an unparsable extensions block is treated as an absent one" \
    '    if got == 0 { return 0 }                                // present and unreadable: refuse' \
    '    if got == 0 { return 1 }                                // present and unreadable: refuse'
mutate "the cA boolean is not read" \
    '        store64(out_ca, 1)' \
    '        store64(out_ca, 0)'
mutate "an absent pathLenConstraint becomes zero" \
    '    store64(out_pathlen, 0xFFFFFFFF)' \
    '    store64(out_pathlen, 0)'
mutate "keyCertSign is read as digitalSignature" \
    'if (load64(pb) & 0x0400) != 0 { return 1 }      // bit 5, counting from the top of 16' \
    'if (load64(pb) & 0x8000) != 0 { return 1 }      // bit 5, counting from the top of 16'
mutate "an absent keyUsage forbids everything" \
    '    if r == 2 { return 1 }
    // PRESENT AND UNUSABLE is the opposite of absent, and must not fall through to it.' \
    '    if r == 2 { return 0 }
    // PRESENT AND UNUSABLE is the opposite of absent, and must not fall through to it.'
# THE BUG THE CHAIN VECTORS FOUND, kept as a mutant. keyUsage present with no bits set is
# not keyUsage absent: one grants nothing, the other restricts nothing, and collapsing them
# accepted a CA that had explicitly been granted no usages at all.
mutate "an empty keyUsage is read as unrestricted" \
    '    if r == 0 { return 0 }
    if (load64(pb) & 0x0400) != 0 { return 1 }      // bit 5, counting from the top of 16' \
    '    if r == 0 { return 1 }
    if (load64(pb) & 0x0400) != 0 { return 1 }      // bit 5, counting from the top of 16'
mutate "the extension OID is not compared" \
    '                if load8(this_oid + i) != load8(oid + i) { same = 0 }' \
    '                if load8(this_oid + i) != load8(oid + i) { same = 1 }'
mutate "an extension value may be followed by more fields" \
    'if load64(pf + TLV_NEXT) != qend { return 0 }   // nothing after extnValue' \
    'if load64(pf + TLV_NEXT) != 0xFFFFFFFF { return 0 }   // nothing after extnValue'
mutate "the issuer is compared against the child's own subject" \
    'if x509_field_bytes(parent, plen, 4, psp, psl) == 0 { return 0 }     // subject' \
    'if x509_field_bytes(parent, plen, 2, psp, psl) == 0 { return 0 }     // subject'

echo "=== what the certificate is FOR (extendedKeyUsage) ==="
# EKU is tri-state for the same reason keyUsage is: absent means unconstrained, an empty or
# unreadable list means nothing is permitted, and collapsing those two is how a certificate
# issued for client authentication ends up serving TLS.
mutate "an absent EKU permits nothing" \
    '    if x509_ext_find(cert, clen, x509_oid_ext_key_usage(), 3, pvp, pvl, pvc) == 0 { return 2 }' \
    '    if x509_ext_find(cert, clen, x509_oid_ext_key_usage(), 3, pvp, pvl, pvc) == 0 { return 0 }'
mutate "an empty EKU list permits everything" \
    '    if q == qend { return 0 }' \
    '    if q == qend { return 1 }'
mutate "any EKU OID counts as serverAuth" \
    '            if der_oid_eq(load64(po + TLV_VAL), 8, x509_oid_server_auth()) == 1 { return 1 }' \
    '            if der_oid_eq(load64(po + TLV_VAL), 8, x509_oid_server_auth()) == 0 { return 1 }'
mutate "anyExtendedKeyUsage is not honoured" \
    '            if der_oid_eq(load64(po + TLV_VAL), 4, x509_oid_any_eku()) == 1 { return 1 }' \
    '            if der_oid_eq(load64(po + TLV_VAL), 4, x509_oid_any_eku()) == 0xFF { return 1 }'
mutate "the handshake bit is keyCertSign, not digitalSignature" \
    '    if (load64(pb) & 0x8000) != 0 { return 1 }      // bit 0, the top of the 16' \
    '    if (load64(pb) & 0x0400) != 0 { return 1 }      // bit 0, the top of the 16'
mutate "an absent keyUsage forbids the handshake signature" \
    '    if r == 2 { return 1 }
    if r == 0 { return 0 }
    if (load64(pb) & 0x8000) != 0 { return 1 }' \
    '    if r == 2 { return 0 }
    if r == 0 { return 0 }
    if (load64(pb) & 0x8000) != 0 { return 1 }'
mutate "an empty keyUsage lets the leaf sign the handshake" \
    '    if r == 2 { return 1 }
    if r == 0 { return 0 }
    if (load64(pb) & 0x8000) != 0 { return 1 }' \
    '    if r == 2 { return 1 }
    if r == 0 { return 1 }
    if (load64(pb) & 0x8000) != 0 { return 1 }'

echo "=== one extension of each kind ==="
# RFC 5280 s4.1.2.9: a certificate MUST NOT include more than one instance of a given
# extension. x509_ext_find takes the FIRST match, so a second copy is a second answer that
# nothing would ever read -- and a verifier that reads the benign one while a peer reads the
# other is the whole point of the rule.
mutate "the same extension may appear twice" \
    '                if der_oid_eq(load64(ppf + TLV_VAL), this_len, this_oid) == 1 { return 0 }' \
    '                if der_oid_eq(load64(ppf + TLV_VAL), this_len, this_oid) == 0xFF { return 0 }'
mutate "the duplicate scan compares lengths it should not" \
    '            if load64(ppf + TLV_LEN) == this_len {' \
    '            if load64(ppf + TLV_LEN) != this_len {'

echo "=== the calendar ==="
# A day number is not valid because it is under 32. April 31 and February 30 are not dates,
# and a validity window that accepts them is one whose endpoints do not order correctly.
mutate "February may have thirty days" \
    '    if mon == 2 {
        if (year & 3) != 0 { return 28 }' \
    '    if mon == 2 {
        return 31
        if (year & 3) != 0 { return 28 }'
mutate "thirty-day months have thirty-one" \
    '    if mon == 4 { return 30 }' \
    '    if mon == 4 { return 31 }'
mutate "the century rule is dropped from the leap year test" \
    '        if (year % 100) != 0 { return 29 }' \
    '        if (year % 100) != 0xFFFF { return 29 }'
mutate "the four-hundred rule is dropped from the leap year test" \
    '        if (year % 400) != 0 { return 28 }' \
    '        if (year % 400) != 0xFFFF { return 28 }'
mutate "the day is not checked against the month" \
    '    if day > x509_days_in_month(year, mon) { return 0 }' \
    '    if day > 31 { return 0 }'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
