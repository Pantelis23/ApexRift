#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""rtc_ref.py — reference values for core/cmos.kr's calendar arithmetic.

Computed with Python's `datetime`, which is an entirely different algorithm from the one
in the guest: core/cmos.kr uses Howard Hinnant's era arithmetic (year shifted to start in
March so the leap day lands at the end and no month table is needed), while datetime uses
its own ordinal conversion. Two unrelated methods agreeing on 1970, 2000, a leap day and
2099 is worth more than either agreeing with itself.

  --ref   write `rtc <name>: <value>` reference lines to stdout
  --now   print the host's current Unix time, for the live-clock comparison
"""
import datetime
import sys

# Dates chosen for what each one can break:
#   epoch      the origin
#   1999-12-31 the last day before a century that IS a leap year
#   2000-03-01 the day after 2000-02-29, which only the 400-year rule gets right
#   2024-02-29 a leap day, at the last second of it
#   2100-03-01 the day after 2100-02-28, which is NOT a leap year: the rule that a
#              century is a leap year only every 400 is the one a hand-rolled month
#              table gets wrong, four years at a time
#   2099/2199  the far end of the range the guest accepts
CASES = [
    ("civil_epoch", (1970, 1, 1, 0, 0, 0)),
    ("civil_1999", (1999, 12, 31, 23, 59, 59)),
    ("civil_2000", (2000, 3, 1, 0, 0, 0)),
    ("civil_leap", (2024, 2, 29, 23, 59, 59)),
    ("civil_mar", (2024, 3, 1, 0, 0, 0)),
    ("civil_now", (2026, 8, 17, 12, 34, 56)),
    ("civil_2100", (2100, 3, 1, 0, 0, 0)),
    ("civil_2099", (2099, 12, 31, 23, 59, 59)),
    ("civil_2199", (2199, 12, 31, 23, 59, 59)),
]

# Status B values: bit 1 set = 24-hour, bit 2 set = binary (clear = BCD).
SB_24_BCD = 0x02
SB_24_BIN = 0x06
SB_12_BCD = 0x00
SB_12_BIN = 0x04


def hour24(b, raw):
    """The hour register as 0-23, or 24 for a register that cannot be an hour.

    Written from the MC146818 datasheet rather than from the KernRift version, and
    deliberately structured differently -- masking first and branching on mode last -- so
    that agreeing with it means something.
    """
    twelve = (b & 0x02) == 0
    h = raw
    pm = twelve and (h & 0x80) != 0
    if twelve:
        h &= 0x7F
    if (b & 0x04) == 0:
        h = (h >> 4) * 10 + (h & 0x0F)
    if twelve:
        if h < 1 or h > 12:
            return 24
        if pm:
            h = 12 if h == 12 else h + 12
        else:
            h = 0 if h == 12 else h
    return h if h <= 23 else 24


# Every hour that can be got wrong, in every mode. The 24-hour rows include 12, which is
# the value the first version of core/cmos.kr turned into 0 -- a clock wrong by twelve hours
# for one hour a day, invisible to any test that runs at some other time.
HOURS = [
    ("h24_bcd_00", SB_24_BCD, 0x00),
    ("h24_bcd_09", SB_24_BCD, 0x09),
    ("h24_bcd_12", SB_24_BCD, 0x12),
    ("h24_bcd_13", SB_24_BCD, 0x13),
    ("h24_bcd_23", SB_24_BCD, 0x23),
    ("h24_bin_00", SB_24_BIN, 0),
    ("h24_bin_12", SB_24_BIN, 12),
    ("h24_bin_23", SB_24_BIN, 23),
    ("h24_bin_25", SB_24_BIN, 25),
    ("h12_bcd_12a", SB_12_BCD, 0x12),
    ("h12_bcd_12p", SB_12_BCD, 0x92),
    ("h12_bcd_01a", SB_12_BCD, 0x01),
    ("h12_bcd_01p", SB_12_BCD, 0x81),
    ("h12_bcd_11p", SB_12_BCD, 0x91),
    ("h12_bin_11p", SB_12_BIN, 0x8B),
    ("h12_bcd_00", SB_12_BCD, 0x00),
    ("h12_bcd_13", SB_12_BCD, 0x13),
]

def bcd(v):
    return (v >> 4) * 10 + (v & 0x0F)


def decode(b, cent_r, sec, minute, hour_r, day, mon, year):
    """One register set as Unix seconds, or 0 if it cannot be a time.

    Independent of the KernRift version: this one validates before converting and uses
    datetime for the calendar, where the guest converts first and uses era arithmetic.
    """
    hour = hour24(b, hour_r)
    if hour == 24:
        return 0
    cent = cent_r
    if (b & 0x04) == 0:
        sec, minute, day, mon, year, cent = (bcd(sec), bcd(minute), bcd(day),
                                            bcd(mon), bcd(year), bcd(cent))
    if cent < 19 or cent > 21:
        cent = 20
    full = cent * 100 + year
    if not (1 <= mon <= 12) or not (1 <= day <= 31):
        return 0
    if minute > 59 or sec > 60 or year > 99:
        return 0
    if full < 1970 or full > 2199:
        return 0
    # A leap second is accepted as :60 and lands on the next minute, which is what adding
    # it to the day's seconds does. datetime cannot represent it, so it is added by hand.
    extra = 0
    if sec == 60:
        sec, extra = 0, 60
    try:
        t = datetime.datetime(full, mon, day, hour, minute, sec,
                              tzinfo=datetime.timezone.utc)
    except ValueError:
        # A day that does not exist in that month -- e.g. 31 April. The guest accepts it
        # by construction (its bound is day <= 31), and so must this, or the two would
        # disagree about something neither is asked to police.
        base = datetime.datetime(full, mon, 1, hour, minute, sec,
                                 tzinfo=datetime.timezone.utc)
        return int(base.timestamp()) + (day - 1) * 86400 + extra
    return int(t.timestamp()) + extra


# 2026-06-15T12:34:56Z in every mode, then every way a register set can be impossible.
# The hour is 12 on purpose: it is the value the original bug turned into 0.
DEC = [
    ("dec_bcd24",  (0x02, 0x20, 0x56, 0x34, 0x12, 0x15, 0x06, 0x26)),
    ("dec_bin24",  (0x06, 20,   56,   34,   12,   15,   6,    26)),
    ("dec_bcd12",  (0x00, 0x20, 0x56, 0x34, 0x92, 0x15, 0x06, 0x26)),
    ("dec_ff",     (0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF)),
    ("dec_zero",   (0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)),
    ("dec_mon13",  (0x02, 0x20, 0x56, 0x34, 0x12, 0x15, 0x13, 0x26)),
    ("dec_mon00",  (0x02, 0x20, 0x56, 0x34, 0x12, 0x15, 0x00, 0x26)),
    ("dec_day32",  (0x02, 0x20, 0x56, 0x34, 0x12, 0x32, 0x06, 0x26)),
    ("dec_day00",  (0x02, 0x20, 0x56, 0x34, 0x12, 0x00, 0x06, 0x26)),
    ("dec_hour24", (0x02, 0x20, 0x56, 0x34, 0x24, 0x15, 0x06, 0x26)),
    ("dec_min60",  (0x02, 0x20, 0x56, 0x60, 0x12, 0x15, 0x06, 0x26)),
    ("dec_sec60",  (0x02, 0x20, 0x60, 0x34, 0x12, 0x15, 0x06, 0x26)),
    ("dec_sec61",  (0x02, 0x20, 0x61, 0x34, 0x12, 0x15, 0x06, 0x26)),
    ("dec_cent21", (0x02, 0x21, 0x56, 0x34, 0x12, 0x15, 0x06, 0x01)),
    ("dec_cent19", (0x02, 0x19, 0x56, 0x34, 0x12, 0x15, 0x06, 0x71)),
    ("dec_cent18", (0x02, 0x18, 0x56, 0x34, 0x12, 0x15, 0x06, 0x26)),
    ("dec_centff", (0x02, 0xFF, 0x56, 0x34, 0x12, 0x15, 0x06, 0x26)),
    ("dec_1969",   (0x02, 0x19, 0x56, 0x34, 0x12, 0x15, 0x06, 0x69)),
]

BCD = [("bcd_00", 0x00, 0), ("bcd_09", 0x09, 9), ("bcd_10", 0x10, 10),
       ("bcd_59", 0x59, 59), ("bcd_99", 0x99, 99)]


def main():
    if "--now" in sys.argv:
        print(int(datetime.datetime.now(datetime.timezone.utc).timestamp()))
        return
    if "--ref" not in sys.argv:
        sys.exit("use --ref or --now")
    for name, (y, m, d, hh, mm, ss) in CASES:
        t = datetime.datetime(y, m, d, hh, mm, ss, tzinfo=datetime.timezone.utc)
        print("rtc %s: %d" % (name, int(t.timestamp())))
    for name, args in DEC:
        print("rtc %s: %d" % (name, decode(*args)))
    for name, b, raw in HOURS:
        print("rtc %s: %d" % (name, hour24(b, raw)))
    for name, _, want in BCD:
        print("rtc %s: %d" % (name, want))
    # The floor rows are expressed so that their expected values do not depend on the
    # build stamp: the guest computes the inputs from its own constant.
    # The reverse direction, formatted. Python's strftime is an entirely separate
    # implementation from Hinnant's civil_from_days.
    for i, e in enumerate([0, 951868800, 1709251199, 1786970096, 4107542400, 1789475696]):
        d = datetime.datetime.fromtimestamp(e, datetime.timezone.utc)
        print("rtc civ_%d: %s" % (i, d.strftime("%Y-%m-%dT%H:%M:%SZ")))
    print("rtc roundtrip: 1")
    # The snapshot agreement test. same_year is the row that pins its WIDTH.
    print("rtc same_eq: 1")
    print("rtc same_sec: 0")
    print("rtc same_year: 0")
    print("rtc floor_zero: 0")
    print("rtc floor_below: 0")
    print("rtc floor_at: 1")
    print("rtc floor_above: 1")


main()
