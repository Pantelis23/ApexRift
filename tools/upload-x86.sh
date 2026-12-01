#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/upload-x86.sh — push a file into a running x86_64 ApexRift over its
# serial console, and optionally run it.
#
# WHY THIS EXISTS. `import` needs the host to have handed the file to QEMU
# through fw_cfg BEFORE the machine booted, and `get` needs a network. This
# needs neither: a console is enough, which is what you have left when the
# filesystem or the network is the thing being debugged. begonia has had the
# same pair since its kexec work; this is the other half of that parity.
#
# THE HANDSHAKE IS THE GUEST'S READ, NOT A PROTOCOL. `upload <hex-length>` puts
# the shell into a loop that reads exactly that many bytes, and read_line has
# already stopped at the newline before it — so everything after the newline is
# the payload, and the three pieces can simply be concatenated. Nothing here
# waits for a prompt because nothing needs to.
#
# THE CHECKSUM IS CHECKED HERE, not merely printed by the guest. A transfer that
# arrives wrong and is reported as arrived is worse than one that fails.
set -eu

DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
usage() { echo "usage: $0 <file> [--run [args...]]" >&2; exit 2; }
[ $# -ge 1 ] || usage
FILE=$1; shift
[ -r "$FILE" ] || { echo "$0: cannot read $FILE" >&2; exit 2; }

RUN=0
RUNARGS=""
if [ "${1:-}" = "--run" ]; then
    RUN=1; shift
    RUNARGS="$*"
fi

IMG="${IMG:-$DIR/apexrift.img}"
[ -r "$IMG" ] || { echo "$0: no kernel image at $IMG (set IMG=)" >&2; exit 2; }

LEN=$(stat -c%s "$FILE")
WANT=$(python3 "$DIR/tools/fnv.py" < "$FILE")

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT INT TERM

{
    printf '\nupload %x\n' "$LEN"
    cat "$FILE"
    if [ "$RUN" -eq 1 ]; then printf '\nrunup %s\n' "$RUNARGS"; fi
    printf '\npoweroff\n'
} | timeout 300 qemu-system-x86_64 -m 1024 -display none -serial stdio \
      -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' > "$W/out.txt"

GOT=$(sed -n 's/^upload: received 0x[0-9a-f]* fnv1a 0x\([0-9a-f]*\)$/\1/p' "$W/out.txt" | head -1)
if [ -z "$GOT" ]; then
    echo "$0: the guest never reported a checksum" >&2
    sed 's/^/    /' "$W/out.txt" | tail -20 >&2
    exit 1
fi
if [ "$GOT" != "$WANT" ]; then
    echo "$0: TRANSFER CORRUPTED -- host $WANT, guest $GOT" >&2
    exit 1
fi

sed -n '/^upload: receiving/,$p' "$W/out.txt"
echo "$0: $LEN bytes delivered intact ($WANT)"
