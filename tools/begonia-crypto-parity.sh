#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run the crypto suites on BOTH targets and prove the output is identical.
#
# THIS CANNOT LIVE IN test.sh AND THAT IS DELIBERATE. The arm64 half needs a
# Redmi Note 8 Pro attached over USB with ApexRift already running, and a gate
# that silently skips its only hardware coverage is worse than one that does not
# claim it. So the claim lives in a script an operator runs with the handset in
# front of them, and its output is what a commit message may quote.
#
# The phone is left running ApexRift; nothing here reflashes it. Build and flash
# first with tools/begonia-cycle.sh if the image is stale.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" talk || exit 5
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
OUT="${OUT:-/tmp}"
KRCON="$("$(dirname "$0")/build-krconsole.sh")" || { echo "[parity] krconsole build failed"; exit 1; }
X="$OUT/crypto_x86.txt"
A="$OUT/crypto_arm64.txt"

CMDS='sha512test\nf25test\nx25519test\ned25519test\nhkdftest\ndertest\nrsatest\np256test\nchaintest\ntlsrectest\ntlshstest\ntlsclienttest\n'

echo "[parity] x86_64: building kernel.kr"
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
    --load-addr=0x400000 "$DIR/kernel.kr" -o "$OUT/parity_k86.img" >/dev/null 2>&1 \
    || { echo "[parity] x86_64 build FAILED"; exit 1; }

echo "[parity] x86_64: running the suites under qemu"
# poweroff so qemu exits on its own rather than on a timeout -- a timeout kill
# truncates the capture, which is the same failure this compares for.
printf "\n${CMDS}poweroff\n" | timeout 900 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -kernel "$OUT/parity_k86.img" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' > "$X"

# WAIT FOR THE DEVICE TO BE IDLE FIRST. A previous run of this script that
# timed out mid-send leaves the phone working through the commands that DID
# arrive, and a fresh run then sends `crypto` to a device that will not read it
# for another two minutes. That presented as "the handset produced 58 lines and
# never finished" -- a real-looking parity failure caused entirely by the state
# the last run left behind. Quiet on the wire is the only evidence of idle
# available from this side.
echo "[parity] arm64: waiting for the console to go quiet"
for attempt in 1 2 3 4 5 6; do
    "$KRCON" 4 "$OUT/parity_quiet.txt" --no-log >/dev/null 2>&1
    n=$(wc -c < "$OUT/parity_quiet.txt")
    if [ "$n" -lt 8 ]; then echo "[parity] quiet after ${attempt} check(s)"; break; fi
    echo "[parity] still talking ($n bytes) -- waiting"
    if [ "$attempt" = 6 ]; then
        echo "[parity] the handset never went quiet; it is busy or looping."
        echo "[parity] last 3 lines it sent:"; tail -3 "$OUT/parity_quiet.txt"
        exit 1
    fi
    sleep 20
done

echo "[parity] arm64: running the suites on the handset"
# ONE COMMAND, NOT TWELVE, and this is not a convenience. A shell command on
# the phone runs to completion inside one pass of the main loop, and nothing
# services bulk OUT while it does -- so sending twelve suite names queues
# eleven of them behind the first one's runtime, the endpoint fills, and the
# host cannot write. Measured: six of the twelve never arrived and the capture
# ended mid-word. `crypto` is the device-side verb that runs the whole battery
# from a single line, which is what it is for.
#
# 300 s: the battery measured 102 s on this core. The window is generous
# because a short one truncates, and crypto_parity.py treats a truncated
# capture as a failure rather than comparing what it happened to receive.
"$KRCON" 300 "$A" --cmd '\ncrypto\n' --delay 8 >/dev/null 2>&1 \
    || { echo "[parity] the handset console failed -- is the phone booted into ApexRift?"; exit 1; }

echo "[parity] comparing"
python3 "$DIR/tools/crypto_parity.py" "$X" "$A"
