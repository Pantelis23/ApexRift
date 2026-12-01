#!/bin/bash
# Build `arsh` and put it on this machine's PATH.
#
#     tools/arsh-install.sh [--prefix DIR] [--dry-run]
#
# WHY A SCRIPT AND NOT "COPY THE BINARY". Three things have to happen together
# and the middle one is easy to forget: the client is compiled, its build id is
# PATCHED INTO the compiled bytes (tools/stamp-image.py, the same placeholder
# the kernel uses), and the result is installed under the name `arsh`. Skip the
# stamp and `arsh version` reports "unstamped" -- which is worse than no version
# at all, because the whole point of asking is to find out which build is
# talking to the handset.
#
# THE DEFAULT PREFIX NEEDS NO ROOT. ~/.local/bin is on the PATH of every
# desktop distribution's default profile and is writable without sudo, so the
# ordinary install touches nothing outside the user's home. --prefix takes
# anywhere else.
#
# IT DOES NOT TOUCH ~/.config/arsh. The identity key and the saved machines are
# the operator's, not the installer's, and reinstalling must never disturb them
# -- `arsh setup` is the only thing that writes a key, and it refuses to replace
# one without --force.
set -euo pipefail

# SPDX-License-Identifier: GPL-3.0-only
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="$HOME/.local/bin"
DRY=0

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix) PREFIX="${2:?--prefix needs a directory}"; shift 2 ;;
        --prefix=*) PREFIX="${1#--prefix=}"; shift ;;
        --dry-run) DRY=1; shift ;;
        -h|--help) sed -n '2,24p' "$0" | sed 's/^# \?//'; exit 0 ;;
        *) echo "arsh-install: unknown argument '$1'" >&2; exit 2 ;;
    esac
done

# The same resolution test.sh uses, so a developer with a local KernRift build
# gets it and CI gets the pinned one.
KRC="${KRC:-$DIR/../KernRift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/ci/.krc/krc"
[ -x "$KRC" ] || { echo "arsh-install: no krc found (set KRC=...)" >&2; exit 1; }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

echo "building with $KRC"
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
       "$DIR/tools/arshcli.kr" -o "$W/arsh"

# THE BUILD ID IS THE TREE'S, AND IT SAYS WHEN IT IS DIRTY. An `arsh` built from
# uncommitted work that reported a clean commit id would be the one lie this
# command exists to prevent. The version is semver from the newest `v*` tag
# (tools/arsh-version.sh: `0.1.0`, `0.1.0+3.g8715c18`, `...dirty`); other tags
# such as the `rust-final` history marker are never used. 31 bytes is the
# placeholder's capacity; anything longer is truncated HERE, deliberately and
# visibly, rather than being refused by the stamper after the build.
STAMP="$(bash "$DIR/tools/arsh-version.sh" "$DIR")"
STAMP="${STAMP:0:31}"
python3 "$DIR/tools/stamp-image.py" "$W/arsh" "$STAMP"

# Prove the stamp took before installing. A binary that cannot report its own
# version is not one to put on a PATH.
GOT="$("$W/arsh" version | head -1)"
case "$GOT" in
    *"$STAMP"*) ;;
    *) echo "arsh-install: the stamp did not take (version says: $GOT)" >&2; exit 1 ;;
esac

if [ "$DRY" -eq 1 ]; then
    echo "would install $GOT -> $PREFIX/arsh"
    exit 0
fi

mkdir -p "$PREFIX"
install -m 0755 "$W/arsh" "$PREFIX/arsh"
echo "installed $GOT -> $PREFIX/arsh"

# A binary in a directory nothing searches is a binary that is not installed, so
# say so rather than leave the next `arsh` to fail as "command not found".
case ":$PATH:" in
    *":$PREFIX:"*) ;;
    *)
        echo
        echo "note: $PREFIX is not on your PATH. Add it:"
        echo "      echo 'export PATH=\"$PREFIX:\$PATH\"' >> ~/.bashrc"
        ;;
esac

if [ ! -f "${XDG_CONFIG_HOME:-$HOME/.config}/arsh/id" ]; then
    echo
    echo "next:  arsh setup                      make this client's key"
    echo "       arsh allow <that key>           ON THE HANDSET, to authorise it"
    echo "       arsh-srv                        ON THE HANDSET, prints its host key"
    echo "       arsh save phone <ip> 2222 <that host key>"
    echo "then:  arsh                            a terminal on the phone"
fi
