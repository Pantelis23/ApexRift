#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for ARX container signatures.
#
# THE SAME SHAPE OF DANGER AS THE CHAIN CAMPAIGN. Every relaxation here makes MORE
# containers load, and a container that loads looks exactly like one that should
# have. Delete the signature check and every honest module still works; the only
# thing that notices is a container built to be refused. So the vectors are
# refusals and these mutants remove the refusing.
#
# Three files, because the feature is deliberately split across them: core/arx.kr
# knows the FORMAT, core/arxsig.kr does the ARITHMETIC, and core/module.kr owns
# the POLICY -- whether an unsigned container may be handed kernel privilege.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
IMG="$DIR/build-mutarxsig.img"
mkdir -p "$DIR/build-net"
FILES="core/arx.kr core/arxsig.kr core/module.kr"
for f in $FILES; do cp "$DIR/$f" "$DIR/build-net/$(basename "$f").sigorig"; done
restore() { for f in $FILES; do cp "$DIR/build-net/$(basename "$f").sigorig" "$DIR/$f"; done; }
trap 'restore; rm -f "$IMG" "$DIR"/build-net/*.sigorig' EXIT

killed=0; survived=0; noop=0; ambig=0

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out
    out="$(printf '\nmodtest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "MODTEST OK"
}

echo "=== baseline (must PASS) ==="
if run; then echo "  baseline: PASS"; else echo "  baseline: FAIL"; exit 1; fi
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

mut () {
    restore
    local name="$1" file="$2" old="$3" new="$4" before after
    before=$(md5sum "$DIR/$file" | cut -d' ' -f1)
    python3 - "$DIR/$file" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
if s.count(sys.argv[2]) > 1:
    sys.exit(9)
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    if [ "$?" = 9 ]; then echo "  AMBIGUOUS: $name"; ambig=$((ambig+1)); return; fi
    after=$(md5sum "$DIR/$file" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then echo "  NO-OP:    $name"; noop=$((noop+1)); return; fi
    if run; then echo "  SURVIVED: $name"; survived=$((survived+1))
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== policy: who may be handed kernel privilege ==="
mut "modules do not require a signature by default" core/module.kr \
    'static uint64 mod_sig_required = 1' \
    'static uint64 mod_sig_required = 0'
mut "the signature requirement is not checked at adoption" core/module.kr \
    '        if arx_sig_present_v() == 0 { return mod_refuse(slot, E_MOD_UNSIGNED) }' \
    '        if arx_sig_present_v() == 0xFFFF { return mod_refuse(slot, E_MOD_UNSIGNED) }'

echo "=== the arithmetic ==="
mut "every signature is accepted" core/arxsig.kr \
    '    if ed_verify(arxsig_key_ptr[k], buf, covered, sig64) == 1 { return 1 }' \
    '    if ed_verify(arxsig_key_ptr[k], buf, covered, sig64) == 0xFFFF { return 1 }
    return 1'
# AN UNKNOWN SIGNER MUST NOT BE ANSWERED WITH THE FIRST KEY ON THE RING. This is
# the mutant that turns "signed by somebody we trust" into "signed by somebody".
mut "an unknown key id falls back to the first trusted key" core/arxsig.kr \
    '    if k == 0xFFFFFFFF { return 2 }' \
    '    if k == 0xFFFFFFFF { k = 0 }'
mut "the key id is not compared" core/arxsig.kr \
    '            if load8(base + j) != load8(id32 + j) { same = 0  j = 32 }' \
    '            if load8(base + j) != load8(id32 + j) { same = 1  j = 32 }'

echo "=== the format ==="
mut "the signature need not end the file" core/arx.kr \
    '        if sigoff + sigsize != len { return ar_set_err(E_ARX_SIG_RANGE) }' \
    '        if sigoff + sigsize != 0xFFFFFFFF { return ar_set_err(E_ARX_SIG_RANGE) }'
mut "a signature table of any size is accepted" core/arx.kr \
    '        if sigsize != ARX_SIG_SIZE { return ar_set_err(E_ARX_SIG_RANGE) }' \
    '        if sigsize != 0xFFFFFFFF { return ar_set_err(E_ARX_SIG_RANGE) }'
# THE CHECKSUM FIELD MUST BE ZEROED THE SAME WAY ON BOTH SIDES. Without it the
# verifier hashes bytes the signer never saw, and no honest container verifies --
# the mutant that catches a normalisation nobody documented.
mut "the checksum field is not normalised before verifying" core/arx.kr \
    '        uint64 saved_ck = load64(buf + H_CKSUM)
        store64(buf + H_CKSUM, 0)' \
    '        uint64 saved_ck = load64(buf + H_CKSUM)'
mut "a second signature table is accepted" core/arx.kr \
    '                    if sigfound != 0 { return ar_set_err(E_ARX_SIG_RANGE) }' \
    '                    if sigfound != 0xFFFF { return ar_set_err(E_ARX_SIG_RANGE) }'
mut "a build with no verifier reports signed files as verified" core/arx.kr \
    '        if arx_sig_fn == 0 { return ar_set_err(E_ARX_SIG_BAD) }' \
    '        if arx_sig_fn == 0 { arx_sig_present = 1 }'

echo "=== killed=$killed survived=$survived no-op=$noop ambiguous=$ambig ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ] && [ "$ambig" -eq 0 ]
