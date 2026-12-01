#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# Mutation gate for core/stamp.kr's st_find, through tests/sttest.kr.
#
# A MUTANT IS KILLED ONLY BY THE ROW IT WAS WRITTEN FOR. sttest() runs five
# rows in one boot and prints "STTEST FAIL: <label>" for each failing
# assertion, never stopping early, so one boot's output says exactly which
# rows a mutation broke. Each mutation below names the labels it is ALLOWED to
# break; if any OTHER label also fails, or the named ones do not, the mutant
# is scored SURVIVED rather than killed -- collateral damage is not a kill,
# it is a sign the row and the mutation do not correspond.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc
F="$DIR/core/stamp.kr"
IMG="$DIR/build-mutstamp.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG" "$IMG.out"' EXIT

# Every label sttest() can print, so a mutant that breaks one it was not
# written for is caught instead of quietly counted as a kill.
ALL_LABELS="mid-found mid-offset mid-length dup-refused dup-code absent-refused absent-code start-found start-offset end-found end-offset"

run() {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" > "$IMG.out" 2>&1 || return 1
    printf '\nsttest\npoweroff\n' | timeout 90 qemu-system-x86_64 -m 1024 -no-reboot \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g'
}

echo "=== baseline (must PASS, no FAIL labels) ==="
BASE="$(run)"
if [ -z "$BASE" ]; then
    echo "  baseline: BUILD OR BOOT FAILED"; sed 's/^/    /' "$IMG.out" | tail -10; exit 1
fi
if printf '%s' "$BASE" | grep -qx 'STTEST OK' && ! printf '%s' "$BASE" | grep -q 'STTEST FAIL:'; then
    echo "  baseline: PASS"
else
    echo "  baseline: FAIL -- a clean tree does not pass sttest"
    printf '%s' "$BASE" | grep 'STTEST' | sed 's/^/    /'
    exit 1
fi

[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

killed=0; survived=0; noop=0
mutate () {  # mutate <name> <old> <new> <space-separated labels this SHOULD kill>
    cp "$BAK" "$F"
    local name="$1" old="$2" new="$3" want="$4" before after
    before=$(md5sum "$F" | cut -d' ' -f1)
    python3 - "$F" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
if sys.argv[2] not in s:
    sys.exit("mutate_stamp: pattern not found: %r" % sys.argv[2])
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    after=$(md5sum "$F" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then
        echo "  NO-OP:    $name"; noop=$((noop+1)); return
    fi
    local out got_bad="" missing_want=""
    out="$(run)"
    for lbl in $ALL_LABELS; do
        if printf '%s' "$out" | grep -qF "STTEST FAIL: $lbl"; then
            case " $want " in
                *" $lbl "*) : ;;  # expected
                *) got_bad="$got_bad $lbl" ;;
            esac
        fi
    done
    for lbl in $want; do
        printf '%s' "$out" | grep -qF "STTEST FAIL: $lbl" || missing_want="$missing_want $lbl"
    done
    if [ -z "$got_bad" ] && [ -z "$missing_want" ]; then
        echo "  killed:   $name  (exactly:$want)"; killed=$((killed+1))
    elif [ -n "$missing_want" ] && [ -z "$got_bad" ]; then
        echo "  SURVIVED: $name  (never failed:$missing_want)"; survived=$((survived+1))
    else
        echo "  SURVIVED: $name  (collateral:$got_bad missing:$missing_want)"; survived=$((survived+1))
    fi
}

echo "=== mutations ==="
# [mid-found,mid-offset,mid-length] a comparison one byte short would accept a
# 7-of-8 near miss as a match. sttest's mid-buffer row places a real sentinel
# beside exactly such a decoy for this reason.
mutate "st_bytes_eq compares one byte short" \
    'uint64 k = 0
    while k < n {' \
    'uint64 k = 0
    while k < n - 1 {' \
    "mid-found mid-offset mid-length"

# [dup-refused,dup-code] the scan stops at the first hit instead of walking the
# WHOLE buffer -- the exact bug this module exists to refuse: a silent
# preference for whichever copy sits lowest.
mutate "scan breaks on the first hit" \
    'if st_bytes_eq(buf + i, sent, slen) != 0 {
                pos = i
                hits = hits + 1
            }' \
    'if st_bytes_eq(buf + i, sent, slen) != 0 {
                pos = i
                hits = hits + 1
                break
            }' \
    "dup-refused dup-code"

# [start-found,start-offset] an off-by-one at the low edge: the scan never
# looks at offset 0.
mutate "scan starts at offset 1, not 0" \
    'uint64 i = 0
        while i <= last {' \
    'uint64 i = 1
        while i <= last {' \
    "start-found start-offset"

# [end-found,end-offset] an off-by-one at the high edge: the scan never checks
# the last valid offset, len - slen.
mutate "scan excludes the last valid offset" \
    'while i <= last {' \
    'while i < last {' \
    "end-found end-offset"

# [absent-code] the wrong code on an empty scan -- absent and duplicate must
# stay distinguishable, or a caller cannot tell "never stamped" from "stamped
# twice".
mutate "absent reports the duplicate code" \
    'ar_set_err(E_ST_ABSENT)' \
    'ar_set_err(E_ST_DUPLICATE)' \
    "absent-code"

echo "=== killed=$killed survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
