#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Print one line saying WHICH compiler a gate run used, and where it came from.
#
# WHY A GATE HAS TO SAY THIS. Under the pin alone the answer was implicit --
# `ci/KERNRIFT_PIN` names one commit, so "730 passed" meant the same thing on
# every machine and in CI. The moment KRC_LOCAL=1 exists that stops being true:
# the same green number can come from the pinned compiler or from whatever
# happens to be built in a sibling working tree, and nothing in the output
# distinguishes them. A result nobody can attribute is a result nobody can
# reproduce, so every run now states its own provenance.
#
# THE DIRTY FLAG IS THE IMPORTANT PART. A local build is only as identifiable as
# the tree it came from, and a tree with uncommitted edits has no name at all --
# the ref below says where that tree's HEAD is, NOT necessarily what the binary
# was compiled from, because nothing forces the two to agree. `dirty` is the
# warning that the two may have diverged; `make build` is what reconciles them.
#
# Usage: ci/krc-provenance.sh /path/to/krc2
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
KRC="${1:?usage: krc-provenance.sh <path-to-krc>}"

# ABSOLUTE FIRST. The patterns below anchor on `*/ci/.krc/...`, which a relative
# `ci/.krc/...` never matches -- the callers pass absolute paths, so the bug only
# showed when this script was run by hand, which is exactly when someone is
# checking what it says.
case "$KRC" in
    /*) ;;
    *) KRC="$(cd "$(dirname "$KRC")" 2>/dev/null && pwd)/$(basename "$KRC")" ;;
esac

ver="$("$KRC" --version 2>&1 | head -1)"
src="unrecognised location"

case "$KRC" in
    */ci/.krc/kernrift/build/krc2)
        ref="$(grep -E '^KERNRIFT_REF=' "$DIR/KERNRIFT_PIN" | cut -d= -f2)"
        src="PINNED ${ref:0:7} (ci/KERNRIFT_PIN)"
        ;;
    */KernRift/build/krc2)
        krdir="$(cd "$(dirname "$KRC")/.." && pwd)"
        head="$(git -C "$krdir" rev-parse --short HEAD 2>/dev/null || echo '?')"
        dirty=""
        [ -n "$(git -C "$krdir" status --porcelain 2>/dev/null)" ] && dirty=" +dirty"
        pin="$(grep -E '^KERNRIFT_REF=' "$DIR/KERNRIFT_PIN" | cut -d= -f2)"
        ahead="$(git -C "$krdir" rev-list --count "${pin}..HEAD" 2>/dev/null || echo '?')"
        src="LOCAL $head$dirty, $ahead ahead of the pin ($krdir)"
        ;;
    krc)
        src="whatever \`krc\` is on PATH -- unpinned and unidentified"
        ;;
esac

echo "[krc] $ver"
echo "[krc] $src"
echo "[krc] $KRC"
