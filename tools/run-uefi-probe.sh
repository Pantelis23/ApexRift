#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Boot the UEFI probe under OVMF and report what it found.
#
# Stage U1 of docs/ISOLATION.md's successor: proving ApexRift can boot as a UEFI
# application and reach a GOP framebuffer. Not part of ./test.sh, because it
# needs OVMF firmware that CI is not guaranteed to have -- run it by hand.
#
#   ./tools/run-uefi-probe.sh          serial log only
#   ./tools/run-uefi-probe.sh --shot   also screendump to /tmp/apex-uefi.ppm
#                                      and verify the diagonal really rendered
set -uo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
CODE="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
VARS="${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"
SHOT=""
[ "${1:-}" = "--shot" ] && SHOT=1

for f in "$CODE" "$VARS"; do
    [ -r "$f" ] || { echo "missing OVMF firmware: $f" >&2; exit 1; }
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ESP="$WORK/esp"; mkdir -p "$ESP/EFI/BOOT"

"$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tools/uefi_probe.kr" \
       -o "$ESP/EFI/BOOT/BOOTX64.EFI" >/dev/null || exit 1
cp "$VARS" "$WORK/vars.fd"

# The probe HALTS after drawing instead of returning, so the firmware never
# gets to boot UiApp and wipe the screen. That also means QEMU has to be killed
# rather than waited on.
MEM="${OVMF_MEM:-256}"
QEMU_ARGS=(-M q35 -m "$MEM" -net none -no-reboot -display none
           -serial "file:$WORK/serial.log"
           -drive "if=pflash,format=raw,unit=0,readonly=on,file=$CODE"
           -drive "if=pflash,format=raw,unit=1,file=$WORK/vars.fd"
           -drive "format=raw,file=fat:rw:$ESP")
[ -n "$SHOT" ] && QEMU_ARGS+=(-qmp "unix:$WORK/qmp.sock,server,nowait")

timeout 60 qemu-system-x86_64 "${QEMU_ARGS[@]}" >/dev/null 2>&1 &
QPID=$!

# POLL for the probe's own last line rather than sleeping a fixed time. A fixed
# sleep has to be sized for the slowest plausible firmware, so it makes every
# run cost the worst case -- and it still fails on a machine slower than the
# guess. OVMF reaches our app in about a second here; the ceiling is only a
# backstop for a hung boot.
for _ in $(seq 1 300); do
    grep -q 'KRUEFI-APEX done' "$WORK/serial.log" 2>/dev/null && break
    sleep 0.1
done

if [ -n "$SHOT" ]; then
    python3 - "$WORK/qmp.sock" /tmp/apex-uefi.ppm <<'PY'
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
def rd(): time.sleep(0.4); return s.recv(65536)
rd(); s.send(b'{"execute":"qmp_capabilities"}\n'); rd()
s.send(('{"execute":"screendump","arguments":{"filename":"%s"}}\n' % sys.argv[2]).encode()); rd()
s.close()
PY
    sleep 2
fi
kill "$QPID" 2>/dev/null; wait "$QPID" 2>/dev/null

sed 's/\r//g' "$WORK/serial.log" | # Match the probe's OUTPUT SHAPE, not a list of its current lines: every line
# it prints is either a KRUEFI- marker or a two-space-indented "key = value".
# The enumerated version silently dropped each new field as it was added, which
# twice looked exactly like the feature not working.
grep -E '^KRUEFI|^  [a-z]'

if [ -n "$SHOT" ] && [ -f /tmp/apex-uefi.ppm ]; then
    # A solid fill would look correct with a WRONG pitch; a diagonal would skew.
    # So the check is not "are there lit pixels" but "are they on x == y".
    python3 - /tmp/apex-uefi.ppm <<'SHOTEOF'
import sys
d = open(sys.argv[1], 'rb').read()
p = d.split(b'\n', 3)
w, h = (int(v) for v in p[1].split())
px = p[3]
def lit(x, y):
    o = (y * w + x) * 3
    return px[o] or px[o+1] or px[o+2]
# TWO diagonals, and which one is missing names which half broke:
#   x == y      drawn BEFORE ExitBootServices
#   x == w-1-y  drawn AFTER it, with the firmware gone
# Diagonals rather than a fill because a fill looks correct with a WRONG
# pitch, so this checks the stride as well as the mapping.
ys = list(range(0, h, 4))
pre = sum(1 for y in ys if lit(y, y))
post = sum(1 for y in ys if lit(w - 1 - y, y))
n = len(ys)
print(f"  screendump {w}x{h}: pre-exit {pre}/{n}, post-exit {post}/{n}")
if pre == n and post == n:
    print("  VERDICT: GOP framebuffer verified")
elif pre == n:
    print("  VERDICT: FRAMEBUFFER DIED AT ExitBootServices")
else:
    print("  VERDICT: DIAGONAL BROKEN")
SHOTEOF
fi
