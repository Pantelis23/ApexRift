#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for core/cmos.kr.
#
# This file already had one real bug, and the way it was found is the argument for the
# whole exercise: the 12-hour PM correction ran in 24-hour mode too, so an hour register
# reading 12 became 0. A clock twelve hours wrong between 12:00 and 12:59 every day -- and
# the live test against the host clock was GREEN, because it ran at 17:43. The bug was
# found while writing the mutant list, not while writing the code.
#
# So the rows here are of two kinds, and both are needed. The calendar and hour rows are
# pure functions checked against an independent Python implementation, and can ask about
# noon, a leap day and the year 2100 -- times it is not. The live row is the only one that
# can catch a wrong register offset or a BCD conversion, because those are facts about the
# device rather than about arithmetic.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/core/cmos.kr"
# THE CALENDAR MOVED OUT OF cmos.kr. civil_days/civil_unix are pure arithmetic
# with no device in them, and crypto/der.kr calls civil_unix to date a
# certificate -- which pinned the entire crypto stack to x86_64 through this
# file's `outb`. They live in core/civil.kr now and are mutated there.
#
# The judge has not changed: rtctest still drives them through kernel.kr, so a
# survivor here means what it always did. What changed is the CALL SHAPE --
# every invocation now names its file, the way tools/mutate_x25519.sh does for
# the same reason, so tools/check_mutants.py can resolve each anchor to the
# file it is supposed to match. A `TGT` variable reassigned between sections
# would have been shorter and invisible to that checker, which is the one
# thing this tree has repeatedly proven it cannot afford.
FC="$DIR/core/civil.kr"
REF="$DIR/build-net/rtc_ref.txt"
IMG="$DIR/build-mutrtc.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
BAKC="$(mktemp)"; cp "$FC" "$BAKC"
trap 'cp "$BAK" "$F"; cp "$BAKC" "$FC"; rm -f "$BAK" "$BAKC" "$IMG"' EXIT
mkdir -p "$DIR/build-net"
python3 "$DIR/tools/rtc_ref.py" --ref > "$REF" 2>/dev/null || { echo "no reference"; exit 1; }

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1
    local out hostnow gt d
    hostnow="$(python3 "$DIR/tools/rtc_ref.py" --now)"
    out="$(printf '\nrtctest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$out" | grep -qF "RTCTEST DONE" || return 1
    while read -r _ n v; do
        printf '%s' "$out" | grep -qxF "rtc ${n%:}: $v" || return 1
    done < "$REF"
    # The live comparison is part of the verdict: without it, every mutation of the
    # register offsets and the BCD path would survive, since no pure row touches them.
    gt="$(printf '%s' "$out" | grep '^rtc unix: ' | cut -d' ' -f3)"
    [ -n "$gt" ] || return 1
    [ "$gt" -gt 0 ] 2>/dev/null || return 1
    d=$((gt - hostnow)); [ "$d" -lt 0 ] && d=$((-d))
    [ "$d" -le 180 ] || return 1

    # And the deterministic bases, which are what make the live half strict. A tolerance
    # against the host clock is not enough: a swapped minutes/seconds register is off by
    # (sec - min) minutes, which is inside any tolerance whenever those two happen to be
    # close -- so that mutant survived by luck until these rows existed. With `-rtc base`
    # the answer is one exact second, at noon (the hour the 12/24-hour bug zeroed), at the
    # last second of a day, and before the build stamp, which must be refused.
    # THE WINDOW IS FORWARD ONLY, and this baseline demanded an exact second until it
    # failed inside the hard gate. `-rtc base` fixes where the RTC STARTS; it then runs,
    # so the guest reads base plus however long boot took, and a boot that crosses a
    # second boundary reads base+1 while being exactly right. test.sh's own rows hit this
    # and were fixed; the campaign kept the racy comparison, so it passed 16 times out of
    # 16 standalone and reddened once under the load of a full hard gate -- the worst
    # possible failure rate, high enough to interrupt and low enough to look like noise.
    #
    # A few seconds costs nothing in detection: the bases are chosen so every mutant lands
    # far outside the window. At 12:34:56 a swapped minutes/seconds register reads
    # 12:56:34, twenty-two minutes out, and the 12/24-hour bug zeroes the hour entirely.
    # The pre-build base keeps slack 0 -- its answer is a REFUSAL, not a clock reading, and
    # a refusal has nothing to drift.
    #
    # Fields split on '|': a timestamp is full of colons, and splitting on ':' cut the base
    # at "12".
    local base want got slack
    for spec in "1789475696|2026-09-15T12:34:56|5" "1789516799|2026-09-15T23:59:59|5" \
                "0|2020-01-01T00:00:00|0"; do
        want="${spec%%|*}"; base="${spec#*|}"; slack="${base##*|}"; base="${base%%|*}"
        got="$(printf '\nrtctest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
            -rtc base="$base" -display none -serial stdio -kernel "$IMG" 2>/dev/null \
            | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' \
            | grep '^rtc unix: ' | cut -d' ' -f3)"
        [ -n "$got" ] || return 1
        [ "$got" -ge "$want" ] 2>/dev/null || return 1
        [ "$got" -le $((want + slack)) ] 2>/dev/null || return 1
    done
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

# THREE MUTANTS SURVIVE, all in the read loop, and each is recorded with its reasoning so
# that any OTHER survivor still fails this script. (The month and day refusals used to be
# excused here; they are now real kills, driven through rtc_decode.)
#
#   "a zero clock passes the floor"  (t == 0)
#       PROVED redundant: zero is less than AR_BUILD_UNIX, so the floor below rejects it
#       anyway. The explicit test states the difference between "no clock" and "a clock
#       reading the distant past", which the caller is entitled to see as the same refusal.
#
#   "the snapshot is a single read"       (requiring two reads to agree)
#   "the snapshot failure is ignored"     (rtc_snapshot's verdict)
#       Neither can be driven from inside the guest: they only differ when the RTC is
#       MID-UPDATE or absent, and QEMU will not hold a register set half-written to order.
#       The straddle they defend against happens when a read crosses the once-a-second
#       update -- rare, real, and impossible to schedule. rtc_same, which the loop depends
#       on, IS tested directly, so what remains unproven is only the loop's use of it.
#
# All three stay. Same category as the fault-injection-only rows errtest's header lists.
EQUIV="a zero clock passes the floor|the snapshot is a single read|the snapshot failure is ignored"

killed=0; survived=0; noop=0; equiv=0
mutate () {  # mutate <file> <name> <old> <new>
    cp "$BAK" "$F"; cp "$BAKC" "$FC"
    local file="$1" name="$2" old="$3" new="$4" before after
    before=$(md5sum "$file" | cut -d' ' -f1)
    python3 - "$file" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    after=$(md5sum "$file" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then echo "  NO-OP:    $name"; noop=$((noop+1)); return; fi
    if run; then
        if printf '%s' "$name" | grep -qE "^($EQUIV)$"; then
            echo "  redundant (reasoned): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== BCD ==="
mutate "$F" "the BCD tens digit is worth 16" 'return ((v >> 4) * 10) + (v & 0x0F)' 'return ((v >> 4) * 16) + (v & 0x0F)'
mutate "$F" "the BCD units nibble is three bits" 'return ((v >> 4) * 10) + (v & 0x0F)' 'return ((v >> 4) * 10) + (v & 0x07)'
mutate "$F" "BCD is applied when the mode says binary" 'if (b & 0x04) == 0 {
        sec = cmos_bcd_to_bin(sec)' 'if (b & 0x04) != 0 {
        sec = cmos_bcd_to_bin(sec)'
mutate "$F" "the year is not BCD-decoded" '        year = cmos_bcd_to_bin(year)' '        year = year'

echo "=== the calendar (core/civil.kr) ==="
mutate "$FC" "January and February are not shifted back a year" 'if m <= 2 { yy = yy - 1 }' 'if m < 2 { yy = yy - 1 }'
mutate "$FC" "the era is a century, not four" 'uint64 era = yy / 400' 'uint64 era = yy / 100'
mutate "$FC" "March is month 1, not 0" 'if m > 2 { mp = m - 3 }' 'if m > 2 { mp = m - 2 }'
mutate "$FC" "the shifted month wraps at 10, not 9" 'uint64 mp = m + 9' 'uint64 mp = m + 10'
mutate "$FC" "the day-of-year rounding term is dropped" 'uint64 doy = (153 * mp + 2) / 5 + d - 1' 'uint64 doy = (153 * mp) / 5 + d - 1'
mutate "$FC" "the day of the month is one-based in the count" 'uint64 doy = (153 * mp + 2) / 5 + d - 1' 'uint64 doy = (153 * mp + 2) / 5 + d'
mutate "$FC" "the century rule is dropped (every 4th year is a leap year)" 'uint64 doe = yoe * 365 + yoe / 4 - yoe / 100 + doy' 'uint64 doe = yoe * 365 + yoe / 4 + doy'
mutate "$FC" "the four-year rule is dropped" 'uint64 doe = yoe * 365 + yoe / 4 - yoe / 100 + doy' 'uint64 doe = yoe * 365 - yoe / 100 + doy'
mutate "$FC" "the era is 146096 days" 'return era * 146097 + doe - 719468' 'return era * 146096 + doe - 719468'
mutate "$FC" "the epoch shift is off by one day" 'return era * 146097 + doe - 719468' 'return era * 146097 + doe - 719469'
mutate "$FC" "a day is 86399 seconds" 'return civil_days(y, m, d) * 86400 + hh * 3600 + mm * 60 + ss' 'return civil_days(y, m, d) * 86399 + hh * 3600 + mm * 60 + ss'
mutate "$FC" "an hour is 60 seconds" 'return civil_days(y, m, d) * 86400 + hh * 3600 + mm * 60 + ss' 'return civil_days(y, m, d) * 86400 + hh * 60 + mm * 60 + ss'
mutate "$FC" "the seconds are dropped" 'return civil_days(y, m, d) * 86400 + hh * 3600 + mm * 60 + ss' 'return civil_days(y, m, d) * 86400 + hh * 3600 + mm * 60'

echo "=== the hour, in every mode ==="
mutate "$F" "the mode bit is inverted" 'if (b & 0x02) == 0 { twelve = 1 }' 'if (b & 0x02) != 0 { twelve = 1 }'
mutate "$F" "the PM correction runs in 24-hour mode too (the original bug)" '    if twelve == 1 {
        // 0 and 13-23 do not exist on a 12-hour clock. A register holding one is a
        // register that is not what status B says it is.
        if h < 1 { return 24 }' '    if twelve == 0 || twelve == 1 {
        // 0 and 13-23 do not exist on a 12-hour clock. A register holding one is a
        // register that is not what status B says it is.
        if h < 1 { return 24 }'
mutate "$F" "the PM bit is not masked before decoding" '        h = h & 0x7F' '        h = h'
mutate "$F" "the PM bit is bit 6" 'if (h & 0x80) != 0 { pm = 1 }' 'if (h & 0x40) != 0 { pm = 1 }'
mutate "$F" "12 PM becomes 24" '            if h != 12 { h = h + 12 }' '            h = h + 12'
mutate "$F" "12 AM stays 12" '            if h == 12 { h = 0 }' '            if h == 24 { h = 0 }'
mutate "$F" "an hour of 13 on a 12-hour clock is accepted" '        if h > 12 { return 24 }' '        if h > 24 { return 24 }'
mutate "$F" "an hour of 0 on a 12-hour clock is accepted" '        if h < 1 { return 24 }' '        if h < 0 { return 24 }'
mutate "$F" "an hour past 23 is accepted" '    if h > 23 { return 24 }' '    if h > 99 { return 24 }'
mutate "$F" "the hour refusal is not honoured" 'if hour == 24 { return 0 }' 'if hour == 99 { return 0 }'

echo "=== reading the device ==="
mutate "$F" "the minutes register is where the seconds are" 'store64(out + RTC_MIN,   cmos_rd(CMOS_MIN))' 'store64(out + RTC_MIN,   cmos_rd(CMOS_SEC))'
mutate "$F" "the month register is the day register" 'store64(out + RTC_MONTH, cmos_rd(CMOS_MONTH))' 'store64(out + RTC_MONTH, cmos_rd(CMOS_DAY))'
mutate "$F" "the hour register is 0x05" 'static uint64 CMOS_HOUR    = 0x04' 'static uint64 CMOS_HOUR    = 0x05'
mutate "$F" "the data port is 0x72" 'static uint64 CMOS_DATA = 0x71' 'static uint64 CMOS_DATA = 0x72'
mutate "$F" "the snapshot is a single read" 'rtc_read_once(pp)
        rtc_read_once(out)
        if rtc_same(pp, out) == 1 { return 1 }' 'rtc_read_once(pp)
        rtc_read_once(out)
        if 1 == 1 { return 1 }'
mutate "$F" "the snapshot comparison stops after the seconds" 'while i < RTC_FIELDS {' 'while i < 8 {'
mutate "$F" "the century defaults to 19" 'if cent < 19 { cent = 20 }' 'if cent < 19 { cent = 19 }'
mutate "$F" "a century of 21 is rewritten to 20" 'if cent > 21 { cent = 20 }' 'if cent > 20 { cent = 20 }'
mutate "$F" "the year is not offset by the century" 'uint64 fullyear = cent * 100 + year' 'uint64 fullyear = 2000 + year'

echo "=== the refusals ==="
mutate "$F" "an out-of-range month is accepted" 'if mon > 12 { return 0 }' 'if mon > 99 { return 0 }'
mutate "$F" "an out-of-range day is accepted" 'if day > 31 { return 0 }' 'if day > 99 { return 0 }'
mutate "$F" "the floor is not applied" 'if t < AR_BUILD_UNIX { return 0 }' 'if t < 0 { return 0 }'
mutate "$F" "a zero clock passes the floor" 'if t == 0 { return 0 }' 'if t == 0xFFFFFFFF { return 0 }'
mutate "$F" "the snapshot failure is ignored" 'if rtc_snapshot(pf) == 0 { return 0 }' 'rtc_snapshot(pf)'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
