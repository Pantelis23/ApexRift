#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Push a file to the handset over the console and optionally run it.
#
# THIS REPLACES A FLASH CYCLE FOR ANYTHING THAT IS NOT THE KERNEL. A build,
# a fastboot dance and a sixteen-second boot become a sub-second transfer --
# and the phone keeps its RAM state, which a reflash destroys and which is
# usually the thing being measured.
#
# THE LENGTH IS TAKEN FROM THE FILE, NOT PASSED IN. Telling the phone a stale
# size from an earlier build produced a "corrupted transfer" that was nothing
# of the sort: the padding filled the difference and the checksum diverged for
# that reason alone. The tool was right and the number given to it was wrong.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" talk || exit 5
FILE="${1:?usage: APEX_HANDSET=1 upload-arx.sh <file> [--run [args]]}"
shift
RUN=0; ARGS=""
if [ "${1:-}" = "--run" ]; then RUN=1; shift; ARGS="${*:-}"; fi
[ -e /dev/apexrift ] || { echo "no console"; exit 1; }
DEV="$(readlink -f /dev/apexrift)"
SZ=$(stat -c%s "$FILE"); HEX=$(printf '%x' "$SZ")
HOST=$(python3 -c "
d=open('$FILE','rb').read(); h=0xcbf29ce484222325
for b in d: h^=b; h=(h*0x100000001b3)&0xFFFFFFFFFFFFFFFF
print('%016x'%h)")
OUT=$(mktemp)
# THE CAPTURE OUTLIVES THE TRANSFER. A fixed 60 s was fine for a program and not
# for a kernel: a 13 MiB Image takes ~15 s at the console's rate, and one twice
# that on a slow pass would close the capture before the checksum line arrived.
# 60 s of margin plus a second for every 64 KiB, a quarter of the measured rate.
CAP=$(( 60 + SZ / 65536 ))
stty -F "$DEV" raw -echo
( timeout "$CAP" cat "$DEV" > "$OUT" ) & P=$!
sleep 2
printf '\025\rupload %s\r' "$HEX" > "$DEV"
sleep 2
cat "$FILE" > "$DEV"
# TRAILING PADDING, because the phone stops at the byte count it was given and
# a short final packet can otherwise sit unsent. The extra bytes are never read.
head -c 2048 /dev/zero > "$DEV"
for _ in $(seq 1 30); do grep -aq 'received' "$OUT" && break; sleep 1; done
# ZERO-PADDED BEFORE COMPARING. The phone prints hex without leading zeros, so a
# value like 00e90b... comes back as e90b... and a plain string compare reports a
# corrupt transfer that never happened. Compare the numbers, not their spelling.
PH=$(grep -a 'fnv1a' "$OUT" | awk '{print $2}' | tr -d '\r\n')
PH=$(printf '%016s' "$PH" | tr ' ' '0')
if [ "$PH" != "$HOST" ]; then
    echo "CHECKSUM MISMATCH: phone=$PH host=$HOST"; kill $P 2>/dev/null; exit 1
fi
echo "uploaded $SZ bytes, fnv1a $PH (verified)"
if [ "$RUN" = "1" ]; then
    printf '\rrunup %s\r' "$ARGS" > "$DEV"
    sleep 6
    sed -n '/running uploaded/,$p' "$OUT" | tr -d '\r'
fi
kill $P 2>/dev/null
