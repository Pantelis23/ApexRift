#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# arsh-version.sh [repo-dir] -- print the version string `arsh version` reports.
#
# SEMVER FROM A `v*` TAG, AND ONLY FROM ONE. The newest tag of the form
# vMAJOR.MINOR.PATCH behind HEAD names the release; any other tag (the old
# `rust-final` history marker, for one) is never used for a version.
#
#   on the tag            0.1.0
#   3 commits after it    0.1.0+3.g8715c18
#   uncommitted changes   ...dirty appended to the build metadata: 0.1.0+dirty,
#                         0.1.0+3.g8715c18.dirty
#   no v* tag at all      0.0.0+g8715c18   (says plainly that nothing was released)
#
# A build from uncommitted work must say so: an `arsh` that reported a clean id
# while carrying edits would be the one lie this command exists to prevent.
# The placeholder holds 31 bytes; every form above fits (a 7-hex hash, a 5-digit
# commit count and three 3-digit fields come to 30).
set -u
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
desc="$(git -C "$D" describe --tags --match 'v[0-9]*' --long --dirty --abbrev=7 2>/dev/null)"
if [ -z "$desc" ]; then
    h="$(git -C "$D" rev-parse --short=7 HEAD 2>/dev/null)" || { echo "unknown"; exit 0; }
    meta="g$h"
    git -C "$D" diff --quiet HEAD 2>/dev/null || meta="$meta.dirty"
    echo "0.0.0+$meta"
    exit 0
fi
dirty=""
case "$desc" in *-dirty) dirty=1; desc="${desc%-dirty}" ;; esac
hash="${desc##*-}"                 # gXXXXXXX
rest="${desc%-*}"
count="${rest##*-}"                # commits since the tag
ver="${rest%-*}"; ver="${ver#v}"   # MAJOR.MINOR.PATCH
meta=""
[ "$count" != "0" ] && meta="$count.$hash"
[ -n "$dirty" ] && meta="${meta:+$meta.}dirty"
echo "$ver${meta:++$meta}"
