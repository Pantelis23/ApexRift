#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the battery path's arithmetic (boards/begonia/pwrap.kr).
#
# WHY THIS FILE EXISTS. Every row in tests/fixtures/a64_pwrap_witness.kr passed
# the first time it was run, and this tree's standing rule is that a green first
# try is a claim about the test, not about the code. The battery path in
# particular has already shipped one number that looked right for weeks and was
# not -- a stale AUXADC register reported as a live voltage -- so "the checks
# pass" is exactly the sentence that was true the whole time it was wrong.
#
# CHEAP BY CONSTRUCTION. These mutants are checked under QEMU against the
# witness, not against the handset: nothing here touches a PMIC, so no mutant
# costs a flash cycle. The hardware half of the claim -- that the request is
# what makes the reading live -- is mutated on the phone instead, by removing
# the RQST0 write and confirming `bat` reports LIVE: NO.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F=boards/begonia/pwrap.kr
W=tests/fixtures/a64_pwrap_witness.kr
KRC="$DIR/ci/.krc/kernrift/build/krc2"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
TMP="${TMPDIR:-/tmp}/mutpwrap.$$"
mkdir -p "$TMP"
cp "$F" "$TMP/orig.kr"
trap 'cp "$TMP/orig.kr" "$F"; rm -rf "$TMP"' EXIT
KILLED=0; SURV=0

# Run the witness and print the rows that FAILED, or "clean" if none did.
witness() {
    "$KRC" --asm-strict --freestanding --emit=image --image-header --arch=arm64 --target=none \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$W" -o "$TMP/w.img" >/dev/null 2>&1 || { echo "COMPILE-FAILED"; return; }
    : > "$TMP/w.log"
    timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 \
        -display none -serial "file:$TMP/w.log" -monitor none -kernel "$TMP/w.img" >/dev/null 2>&1 &
    for _ in $(seq 1 200); do
        grep -qa "PWRAP DONE" "$TMP/w.log" 2>/dev/null && break
        sleep 0.1
    done
    pkill -f "kernel $TMP/w.img" >/dev/null 2>&1
    local f
    f="$(grep -oa '^FAIL [a-z0-9-]*' "$TMP/w.log" | sed 's/^FAIL //' | tr '\n' ' ')"
    [ -n "$f" ] && echo "$f" || echo "clean"
}

run() {
    local name="$1" old="$2" new="${3:-    // MUTANT}"
    cp "$TMP/orig.kr" "$F"
    OLD="$old" NEW="$new" python3 - "$F" <<'PY' || { echo "  $name: PATCH FAILED"; SURV=$((SURV+1)); return; }
import io,os,sys
p=sys.argv[1]; old=os.environ["OLD"]; new=os.environ["NEW"]
s=io.open(p,encoding='utf-8').read()
assert s.count(old)==1, "pattern not unique (%d): %s" % (s.count(old), old)
io.open(p,'w',encoding='utf-8').write(s.replace(old,new,1))
PY
    local out; out="$(witness)"
    if [ "$out" = "clean" ]; then
        echo "  $name: SURVIVED -- the witness still passes every row"
        SURV=$((SURV+1))
    else
        echo "  $name: killed ($out)"
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline (must be clean, or every kill below is meaningless) ==="
cp "$TMP/orig.kr" "$F"
BASE="$(witness)"
if [ "$BASE" = "clean" ]; then echo "  baseline: PASS"
else echo "  baseline: FAIL ($BASE) -- fix that before reading anything below"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline has gone stale
# prints a wall of kills that mean nothing, which is how a broken expectation
# survives for commits at a time. The hard gate runs every campaign this far and
# no further, so that is caught in minutes instead of whenever someone next sits
# through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

echo "=== pwrap battery-encoding mutants ==="

# The request bit: which channel gets asked, and that a channel RQST0 cannot
# express is refused instead of wrapping into channel 0's bit.
run M1_rqst_range_guard  '    if ch > 15 { return 0 }
    return 1 << ch'  '    return 1 << ch'
run M2_rqst_shift        '    return 1 << ch'  '    return ch'

# The result address. Channel 0 landing on 0x1088 is the one address here
# confirmed against the handset; the stride is what breaks silently.
run M3_reg_range_guard   '    if ch > 15 { return 0 }
    return MT6359_AUXADC_ADC0 + (ch << 1)'  '    return MT6359_AUXADC_ADC0 + (ch << 1)'
run M4_reg_stride        '    return MT6359_AUXADC_ADC0 + (ch << 1)'  '    return MT6359_AUXADC_ADC0 + ch'

# The scaling: vref, the divider, and the full-scale denominator.
run M5_mv_divider        '    return (raw * 1800 * 7) / (32768 * 2)'  '    return (raw * 1800 * 7) / 32768'
run M6_mv_ratio          '    return (raw * 1800 * 7) / (32768 * 2)'  '    return (raw * 1800) / (32768 * 2)'

# The curve's clamps and slope.
run M7_pct_clamp_full    '    if mv >= BAT_MV_FULL { return 100 }'
run M8_pct_clamp_empty   '    if mv <= BAT_MV_EMPTY { return 0 }'

# The empty-burst guards. Without them a burst that converted nothing reports a
# four-billion-count spread and calls itself live.
run M9_live_empty_guard  '    if n == 0 { return 0 }
    if busy != 0 { return 1 }'  '    if busy != 0 { return 1 }'
run M10_live_moved       '    if hi != lo { return 1 }'  '    return 1'
run M10b_live_busy       '    if busy != 0 { return 1 }'
run M10c_live_stale      '    if hi != lo { return 1 }'
run M11_spread_guard     '    if bat_burst_n == 0 { return 0 }
    return bat_burst_max - bat_burst_min'  '    return bat_burst_max - bat_burst_min'
run M12_min_guard        '    if bat_burst_n == 0 { return 0 }
    return bat_burst_min'  '    return bat_burst_min'
run M13_burst_zero_ok    '    if bat_burst_n == 0 { return 0 }
    return 1
}'  '    return 1
}'

echo "=== killed $KILLED, survived $SURV ==="
# ONE MUTANT IS KNOWN TO SURVIVE AND IS NOT COUNTED AS A FAILURE, because the
# reason is the architecture rather than the test. Removing the n == 0 guard in
# pwrap_bat_burst_mean leaves 0 / 0, and on arm64 UDIV by zero is DEFINED to
# yield 0 -- which is the value the row asserts. The guard is kept because it
# states the intent and because that definition is not universal, but no
# assertion on this machine can distinguish it, and pretending otherwise by
# deleting the guard would be worse than saying so here.
[ "$SURV" -eq 0 ]
