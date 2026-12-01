#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# THE FIXED POINT, FROM RING 3. Stage 1b acceptance #1.
#
# krc runs inside ApexRift at CPL 3 and compiles ITS OWN 75 000-line source. The
# claim is that the container it produces is byte-identical to the one the host
# compiler produces from the same input -- so an unprivileged compiler, reaching
# the kernel only through int 0x80, reproduces itself exactly.
#
# WHY THE SELF-COMPILE AND NOT A SMALL FILE. tools/run-krc-in-apexrift.sh
# compiles a 34-byte source, which is enough to show the compiler runs but not
# that it runs CORRECTLY under a privilege drop: a handful of syscalls, one
# small allocation, no pressure on anything. Compiling krc itself is 45 000
# traps, hundreds of megabytes of allocation churn, and every file operation the
# shim implements -- and a single syscall returning a subtly wrong value moves
# the output. Equal bytes over that is a much stronger statement than any
# assertion this script could write.
#
# THE CONTROL IS THE SAME COMPILE IN RING 0, in the same boot. Without it, a
# green run says "this works" but not "this works BECAUSE of the privilege drop
# rather than despite the launcher quietly staying in ring 0". `ring-3 syscalls`
# counts traps the CPU itself stamped CPL 3 in the frame's CS: the ring-0 run
# must read exactly 0 and the ring-3 run tens of thousands.
#
# ~6 s of guest compile each under TCG, so this is a standalone gate rather than
# a test.sh row -- that session runs under `timeout 10`.
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
# PICK THE TREE BY A TRACKED SOURCE FILE, NOT BY build/krc.kr. That file is
# GENERATED -- by the very `make` eight lines below -- and KernRift does not
# track it, so a freshly bootstrapped clone never has it. Testing for it meant
# this always fell through to the sibling working tree, which exists on a
# developer's machine and on no CI runner: `make: *** ../KernRift: No such file
# or directory`. Makefile is tracked and is what `make -C` needs anyway.
KR="${KERNRIFT:-$DIR/ci/.krc/kernrift}"
[ -f "$KR/Makefile" ] || KR="$DIR/../KernRift"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

command -v qemu-system-x86_64 >/dev/null 2>&1 || { echo "no qemu-system-x86_64"; exit 1; }

# 1. krc's own source plus the shim: one compilation unit, and also the INPUT.
#    The shim has to be in it -- it assigns cli_argc/cli_argv, which --emit=arx
#    leaves at zero.
make -s -C "$KR" build/krc.kr >/dev/null
cat "$KR/build/krc.kr" "$DIR/tools/krc_shim.kr" > "$WORK/self.kr"

# 2. The host's answer. This is what the guest has to reproduce.
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$WORK/self.kr" -o "$WORK/krc.arx" >/dev/null 2>&1
WANT="$(python3 - "$WORK/krc.arx" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read()
h = 0xcbf29ce484222325
for b in d:
    h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
print("%016x %d" % (h, len(d)))
PY
)"
WANT_SUM="${WANT%% *}"; WANT_LEN="${WANT##* }"
echo "host:  $WANT_SUM  $WANT_LEN bytes"

# 3. The kernel.
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
    --stack-top=0x3F0000 --load-addr=0x400000 "$DIR/kernel.kr" -o "$WORK/apexrift.img" >/dev/null 2>&1

# 4. Both compiles, one boot. -m 1024: krc peaks near 42 MB and the heap is
#    sized from detected RAM.
OUT="$(printf '\nmkdir /bin\nimport opt/krc /bin/krc\nimport opt/self /self.kr\nmem\necho R0\nrun0 /bin/krc --arch=x86_64 --target=none --emit=arx /self.kr -o /r0.arx\nmem\necho R3\nrun /bin/krc --arch=x86_64 --target=none --emit=arx /self.kr -o /r3.arx\nmem\necho SUMS\nsum /r0.arx\nsum /r3.arx\npoweroff\n' \
 | timeout 5400 qemu-system-x86_64 -m 1024 -no-reboot -display none -serial stdio \
     -kernel "$WORK/apexrift.img" \
     -fw_cfg "name=opt/krc,file=$WORK/krc.arx" \
     -fw_cfg "name=opt/self,file=$WORK/self.kr" 2>/dev/null \
 | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g')"

printf '%s\n' "$OUT" | grep -E 'exit=|ring-3 syscalls|sum:|fault:|arena in use' || true

FAIL=0
chk() { # <description> <text that must appear>
    if printf '%s' "$OUT" | grep -qF "$2"; then
        echo "  PASS: $1"
    else
        echo "  FAIL: $1  (missing '$2')"; FAIL=1
    fi
}
# Both containers must equal the HOST's, not merely each other: two guest runs
# agreeing on the same wrong bytes is exactly the failure a self-comparison
# cannot see.
chk "ring 0 reproduces the host's container"  "sum: $WANT_SUM  $WANT_LEN bytes  /r0.arx"
chk "ring 3 reproduces the host's container"  "sum: $WANT_SUM  $WANT_LEN bytes  /r3.arx"
chk "the ring-3 compile really was ring 3"    "(cpl 3 confirmed)"
chk "both compiles succeeded"                 "run: exit=0"
# The control. If this line is absent the ring-0 run trapped from CPL 3, which
# would mean the counter is measuring something other than what it claims.
R0SEG="$(printf '%s' "$OUT" | sed -n '/^R0$/,/^R3$/p')"
if printf '%s' "$R0SEG" | grep -qF "ring-3 syscalls: 0"; then
    echo "  PASS: the ring-0 control never trapped from cpl 3"
else
    echo "  FAIL: the ring-0 control never trapped from cpl 3"; FAIL=1
fi
# THE ARENA MUST COME BACK, and this is the only place the assertion is worth
# making. A program's allocations are reclaimed on exit by a sweep; for a small
# program that leaks nothing there is nothing to reclaim, so a leak row in
# test.sh would be green whether the sweep existed or not. krc takes ~42 MB and
# is the case that actually failed: before the sweep the second compile in a
# boot died with the compiler's own out-of-memory exit. Three readings of
# `arena in use`, at their known baselines, is the leak measured rather than
# argued. It read
# 1024 KiB until the program stack was moved out of the free list and into the
# arena's first 2 MiB page, so it could be marked no-execute; the allocator now
# owns nothing between programs.
# THE SEQUENCE, NOT THREE COUNTS. The readings bracket the two compiles:
#
#   mem -> 0 KiB   nothing has run
#   run0 ...       ring 0: no privilege drop, so no exit thunk
#   mem -> 0 KiB   the compile's ~42 MB is fully reclaimed
#   run ...        ring 3: allocates the exit thunk, once per boot
#   mem -> 8 KiB   the thunk's block, deliberately retained
#
# The 8 KiB is not a leak and must not be rounded away: it is the ring-3 exit
# thunk, which the launcher keeps for the life of the boot and which
# svc_arena_reclaim's keep-set is what protects. That row read 0 KiB until the
# keep-set was fixed to compare the thunk's BLOCK rather than the page-aligned
# pointer inside it -- the sweep was freeing a block the kernel still used, and
# an assertion of "0 KiB" was passing BECAUSE of the bug.
#
# Compared as an ordered sequence rather than as counts, so that the zero
# belonging to ring 0 and the 8 belonging to ring 3 cannot swap places and
# still pass -- which is exactly the confusion that a count of each value hides.
ARENA_SEQ="$(printf '%s' "$OUT" | grep -o 'arena in use    : [0-9]* KiB' \
             | sed 's/.*: //; s/ KiB//' | tr '\n' ' ')"
if [ "$ARENA_SEQ" = "0 0 8 " ]; then
    echo "  PASS: the arena returns to its baseline after each program"
else
    echo "  FAIL: the arena returns to its baseline after each program (got '$ARENA_SEQ', want '0 0 8 ')"
    printf '%s' "$OUT" | grep 'arena in use' | sed 's/^/        /'
    FAIL=1
fi

# A fault during either compile is a failure even if the bytes came out right.
if printf '%s' "$OUT" | grep -qF "fault:"; then
    echo "  FAIL: a program faulted during the run"; FAIL=1
fi

[ "$FAIL" = "0" ] && echo "=== SELF-HOST FROM RING 3: OK ===" || echo "=== SELF-HOST FROM RING 3: FAILED ==="
exit $FAIL
