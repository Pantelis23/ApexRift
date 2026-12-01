#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# krc RUNS INSIDE ApexRift ON arm64, and its output is byte-identical to the
# host compiler's.
#
# The full chain in one script: build krc as an arm64 ARX container, get the
# host's answer for a small input, put both into the guest, run the compiler
# there, and let the GUEST compare its own output against the host's checksum.
#
# WHY THIS IS A STANDALONE GATE and not a test-arm64.sh row: it needs a 1 MB
# container and a host reference built first, and the guest run is minutes under
# TCG. tools/selfhost-ring3.sh is the x86_64 equivalent and stands apart for the
# same reasons.
#
# THE ABI IS THE SERVICES TABLE, NOT int 0x80. See tools/krc_shim_a64.kr: there
# is no EL0 on arm64 here to be on the wrong side of a kernel pointer, and no
# SVC dispatcher to trap into. The x86_64 path uses the trap gate because ring 3
# forces it; this one does not have ring 3 to accommodate.
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KR="${KERNRIFT:-$DIR/ci/.krc/kernrift}"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# --self compiles krc's OWN SOURCE instead of a 37-byte program. That is the
# workload the arena rewrite exists for: the bump allocator this harness used to
# carry made the peak the SUM of every allocation, so a self-compile could not
# fit at any region size. It is minutes under TCG rather than seconds.
SELF=0
[ "${1:-}" = "--self" ] && SELF=1

command -v qemu-system-aarch64 >/dev/null 2>&1 || { echo "no qemu-system-aarch64"; exit 1; }

# 1. krc's own source plus the arm64 shim, as one unit. The shim has to be IN
#    it: it assigns cli_argc/cli_argv, statics krc declares and --emit=arx
#    leaves at zero.
make -s -C "$KR" build/krc.kr >/dev/null 2>&1 || true
[ -f "$KR/build/krc.kr" ] || { echo "no $KR/build/krc.kr"; exit 1; }
cat "$KR/build/krc.kr" "$DIR/tools/krc_shim_a64.kr" > "$WORK/self.kr"
"$KRC" --asm-strict --arch=arm64 --target=none --emit=arx "$WORK/self.kr" -o "$WORK/krc.arx" >/dev/null
echo "krc.arx: $(stat -c%s "$WORK/krc.arx") bytes"

# 2. The input, and the host's answer for it.
if [ $SELF -eq 1 ]; then
    cp "$WORK/self.kr" "$WORK/in.kr"
    echo "input: krc's own source, $(stat -c%s "$WORK/in.kr") bytes"
else
    printf 'fn main() -> uint64 { return 24301 }\n' > "$WORK/in.kr"
fi
"$KRC" --asm-strict --arch=arm64 --target=none --emit=arx "$WORK/in.kr" -o "$WORK/host_out.arx" >/dev/null

# 3. Length-prefixed blobs, plus the host's length and checksum for the guest to
#    check itself against.
python3 - "$WORK" <<'PY'
import struct, sys
w = sys.argv[1]
def blob(src, dst):
    d = open(src,'rb').read()
    open(dst,'wb').write(struct.pack('<Q', len(d)) + d)
blob(f"{w}/krc.arx", f"{w}/blob_krc.bin")
blob(f"{w}/in.kr",   f"{w}/blob_src.bin")
d = open(f"{w}/host_out.arx",'rb').read()
h = 0xcbf29ce484222325
for b in d:
    h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
open(f"{w}/blob_want.bin",'wb').write(struct.pack('<QQ', len(d), h))
print(f"host out.arx: {len(d)} bytes, fnv1a {h}")
PY

# 4. The harness kernel.
"$KRC" --asm-strict --freestanding --arch=arm64 --image-header --target=none --emit=image \
    --stack-top=0x41000000 --load-addr=0x40080000 \
    "$DIR/tests/arm64_krc.kr" -o "$WORK/krcarm.img" >/dev/null

# 5. Run. Polled rather than slept out: a duration equal to a timeout you set IS
#    the timeout, which this tree has been caught by before.
LOG="$WORK/krcarm.log"; : > "$LOG"
timeout 7200 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 1024 -monitor none -display none \
    -serial "file:$LOG" -kernel "$WORK/krcarm.img" \
    -device "loader,file=$WORK/blob_krc.bin,addr=0x70000000,force-raw=on" \
    -device "loader,file=$WORK/blob_src.bin,addr=0x71000000,force-raw=on" \
    -device "loader,file=$WORK/blob_want.bin,addr=0x72000000,force-raw=on" >/dev/null 2>&1 &
QPID=$!
for _ in $(seq 1 3600); do
    grep -qa "KRCARM DONE" "$LOG" 2>/dev/null && break
    sleep 2
done
kill $QPID 2>/dev/null || true
wait $QPID 2>/dev/null || true

sed 's/^/  /' "$LOG"

# FOR --self THE OUTPUT IS THE CONTAINER IT RAN FROM. krc.arx and host_out.arx
# are the same compiler compiling the same source with the same flags, so they
# are the same file -- which makes a passing --self run say something stronger
# than "the guest agrees with the host": the compiler inside ApexRift
# reproduced ITSELF, exactly, from its own source.
if [ $SELF -eq 1 ]; then
    if cmp -s "$WORK/krc.arx" "$WORK/host_out.arx"; then
        echo "  fixed point: out.arx is byte-identical to the krc.arx that produced it"
    else
        echo "  FAIL: krc.arx and the host reference differ -- --self is not a fixed point"
        exit 1
    fi
fi

fail=0
for r in vectors-installed blockdev mkfs krc-written src-written svc-table krc-load \
         wants-services-flag output-exists output-length-matches-host \
         output-is-byte-identical-to-host no-pointer-refusals; do
    grep -qa "PASS $r" "$LOG" || { echo "  FAIL: row '$r'"; fail=1; }
done
grep -qa "KRCARM OK" "$LOG" || { echo "  FAIL: the run did not finish clean"; fail=1; }

if [ $fail -eq 0 ]; then
    echo "=== krc-on-arm64: PASS ==="
else
    echo "=== krc-on-arm64: FAIL ==="
fi
exit $fail
