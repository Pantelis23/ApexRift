#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run the KernRift compiler INSIDE ApexRift, and run what it produces.
#
# Four steps:
#   1. build krc's source + the shim into one compilation unit
#   2. compile that to an ARX container
#   3. build the ApexRift kernel image
#   4. boot QEMU with both files on fw_cfg, then import and run them
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
# Default to ApexRift's PINNED KernRift cache, not a developer's working tree.
#
# Using the working tree makes this test depend on whatever is uncommitted next
# door: step 1 built /bin/krc from there while the source under test came from
# the pin, so the two halves of the fixed point were different programs and the
# checksums did not match. That reads as "self-hosting broke".
#
# The pin is also what CI builds, so this now measures the same thing CI does.
# Override with KERNRIFT=... to test a working tree deliberately.
KR="${KERNRIFT:-$DIR/ci/.krc/kernrift}"
[ -f "$KR/build/krc.kr" ] || KR="$DIR/../KernRift"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
SRC="${1:-/tmp/hello.kr}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

[ -f "$SRC" ] || printf 'fn main() -> uint64 { return 42 }\n' > "$SRC"

# 1. krc's own concatenated source, plus the shim that lets it run hosted.
#    The shim MUST be in the same unit: it assigns cli_argc/cli_argv, which are
#    statics in main.kr that the entry stub fills on a hosted OS and that
#    --emit=arx leaves at zero.
make -s -C "$KR" build/krc.kr >/dev/null
cat "$KR/build/krc.kr" "$DIR/tools/krc_shim.kr" > "$WORK/krc_arx.kr"

# 2. Compile it as an ARX container. No --stack-top and no --load-addr: this is
#    a HOSTED artifact, so it carries no boot stub and the loader picks the
#    address at run time.
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$WORK/krc_arx.kr" -o "$WORK/krc.arx"

# 3. (gone) WANTS_SERVICES used to be patched in here, with the FNV-1a
#    recomputed, because the compiler hardcoded the flags field. It now derives
#    the bit from the entry's arity (KernRift ac1374d), so the container is
#    runnable exactly as emitted -- which is the whole reason self-hosting can
#    work: nothing inside the guest could ever have run this patch step.

# 3. The kernel. 0x3F0000 is the stack top: ~3.92 MB, because krc wants ~1 MB
#    to compile a large source and the old 0x90000 gave only ~560 KiB.
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
    --stack-top=0x3F0000 --load-addr=0x400000 "$DIR/kernel.kr" -o "$WORK/apexrift.img"

# 4. fw_cfg carries both files into the guest; `import` copies them into ArFS.
#    -m 1024 because the heap is sized from detected RAM and krc peaks near
#    42 MB. The volume is a quarter of the heap, the rest is working memory.
printf '\nmkdir /bin\nimport opt/krc /bin/krc\nimport opt/src /in.kr\nkrc --arch=x86_64 --target=none --emit=arx /in.kr -o /out.arx\nls /\nsum /bin/krc\nsum /out.arx\nrun /out.arx\nmem\npoweroff\n' \
 | timeout 5400 qemu-system-x86_64 -m 1024 -no-reboot -display none -serial stdio \
     -kernel "$WORK/apexrift.img" \
     -fw_cfg "name=opt/krc,file=$WORK/krc.arx" \
     -fw_cfg "name=opt/src,file=$SRC" 2>/dev/null \
 | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g'
