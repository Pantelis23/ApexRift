#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""stamp_build.py — bump AR_BUILD_UNIX in core/cmos.kr to now.

The stamp is a FLOOR, not a fact: nothing depends on it being current, and a stale value
only makes the clock check more permissive by a few weeks. That is why this is a tool the
build does not run automatically -- a source file that changes on every build would put a
timestamp into every diff, and the tree would stop noticing when it changed for a reason.

Run it when cutting something that will be around a while:

    tools/stamp_build.py            # show what it would do
    tools/stamp_build.py --write    # do it

The test.sh rows that exercise the floor compute their inputs from the constant itself, so
bumping it cannot make them stale -- but the two `-rtc base` rows name absolute times, and
a stamp later than 2026-09-15 would make them fail. Move those bases forward with it.
"""
import datetime
import pathlib
import re
import sys

F = pathlib.Path(__file__).resolve().parent.parent / "core" / "cmos.kr"
PAT = re.compile(r"^(static uint64 AR_BUILD_UNIX = )(\d+)(\s*//.*)?$", re.M)

RTC_BASE_ROWS = re.compile(r"-rtc base=(\d{4}-\d{2}-\d{2})")


def main():
    s = F.read_text()
    m = PAT.search(s)
    if not m:
        sys.exit("AR_BUILD_UNIX not found in %s" % F)
    now = datetime.datetime.now(datetime.timezone.utc)
    midnight = now.replace(hour=0, minute=0, second=0, microsecond=0)
    new = int(midnight.timestamp())
    old = int(m.group(2))
    print("current: %d (%s)" % (old, datetime.datetime.fromtimestamp(
        old, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
    print("new:     %d (%s)" % (new, midnight.strftime("%Y-%m-%dT%H:%M:%SZ")))
    if new < old:
        sys.exit("refusing to move the floor BACKWARDS: that widens what the clock accepts")
    if "--write" not in sys.argv:
        print("(dry run; pass --write)")
        return
    F.write_text(PAT.sub(lambda mm: "%s%d        // %s" % (
        mm.group(1), new, midnight.strftime("%Y-%m-%dT%H:%M:%SZ")), s, count=1))
    print("written. Check the `-rtc base=` rows in test.sh: any base earlier than the new")
    print("floor will now be refused, which is correct behaviour and a failing row.")


main()
