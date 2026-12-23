#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# check_fsck.sh -- does core/fsck.kr find every structural fault, name it by path, and plan a
# repair without writing a byte? And does `fix` apply steps 1-5 of that plan, in order, re-check, and refuse
# when it must?
#
# Compiles tests/fsck_host.kr, which links the real core/arfs.kr, core/fsjournal.kr and
# core/fsck.kr over a device held in memory, and runs it. No phone, no qemu.
# A run that stops early prints fewer rows, so the count is part of the result.
# Mutants: tools/mutate_fsck.sh.
#
# `check_fsck.sh --emit-image PATH [stuck|root]` builds the harness, has it write a raw volume and prints
# `export FSCK_UNATT_CODE=<n> FSCK_LEAK_CODE=<n> FSCK_ROOT_CODE=<n> FSCK_FOUND_CODE=<n>`: the numbers of
# E_FSCK_RES_UNATTACHED, E_FSCK_RES_LEAK, E_FSCK_ROOT_DAMAGED and E_FSCK_FOUND, for test.sh's QEMU rows to `eval`. The volumes: one unattached
# inode (default); `stuck`: an orphan a fix cannot reconnect, plus a leaked block it repairs; `root`: a
# damaged root, which a fix refuses. It exits 1, printing nothing to eval, unless the harness's own rows
# all passed (each image is judged before it is written) and the file is exactly the volume's size.
#
# `check_fsck.sh --arm64` (test-arm64.sh) builds the same harness --arch=arm64 and runs it, rows and
# the three emitted images alike, under the static qemu-aarch64 (tools/qemu-user.sh): the planner and
# the writer checked AS ARM64 CODE, which is what the phone runs (two arm64 miscompiles so far). It
# FAILS without a static qemu-aarch64 rather than passing: the caller checks first and declares a
# counted SKIP. It cannot be combined with --emit-image.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || { echo "  FAIL: the pinned compiler $KRC is missing"; exit 1; }
EXPECT_ROWS=874
ARCH=x86_64; RUN=""; TMO="${FSCK_TIMEOUT:-600}"; ETMO=120; ON=""
if [ "${1:-}" = "--arm64" ]; then
    . "$DIR/tools/qemu-user.sh"
    qemu_aarch64_user || { echo "  FAIL: check_fsck.sh --arm64 needs a static qemu-aarch64 ($QEMU_AARCH64_WHY)"; exit 1; }
    ARCH=arm64; RUN="$QEMU_AARCH64"; TMO="${FSCK_TIMEOUT:-1800}"; ETMO=600; ON=" (arm64, under qemu-aarch64)"
    shift
fi
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
"$KRC" --asm-strict --arch=$ARCH --target=linux --emit=elfexe "$DIR/tests/fsck_host.kr" -o "$W/t" >"$W/cc" 2>&1 \
    || { echo "  FAIL: tests/fsck_host.kr does not compile$ON"; tail -6 "$W/cc"; exit 1; }
# emit_one PATH [stuck|root]: the image, and the rows that judged it. Prints the harness's code lines
# (`E_FSCK_RES_UNATTACHED=540` ...) on success.
emit_one() {
    local img="$1" kind="${2:-}" o n want
    o="$W/emit.$$.out"
    case "$kind" in "") want=3 ;; stuck) want=6 ;; root) want=4 ;; *) echo "  FAIL: unknown image kind $kind"; return 1 ;; esac
    timeout $ETMO $RUN "$W/t" --emit-image "$img" $kind >"$o" 2>&1 || { echo "  FAIL: --emit-image $kind exited non-zero$ON"; sed 's/^/        /' "$o" | head -12; return 1; }
    grep -a "^  FAIL: " "$o" | head -5
    n="$(grep -ac '^  PASS: ' "$o")"
    [ "$n" = "$want" ] && ! grep -aq '^  FAIL: ' "$o" \
        || { echo "  FAIL: the emitted image's rows: $n passed, expected $want"; sed 's/^/        /' "$o" | head -12; return 1; }
    [ "$(stat -c %s "$img")" = "$((8192 * 4096))" ] || { echo "  FAIL: the image is not 8192 blocks"; return 1; }
    grep -a '^E_FSCK_[A-Z_]*=[0-9][0-9]*$' "$o"
}
if [ "${1:-}" = "--emit-image" ]; then
    [ "$ARCH" = x86_64 ] || { echo "  FAIL: --arm64 and --emit-image do not combine"; exit 2; }
    [ -n "${2:-}" ] || { echo "usage: check_fsck.sh --emit-image PATH [stuck|root]"; exit 2; }
    codes="$(emit_one "$2" "${3:-}")" || { printf '%s\n' "$codes"; exit 1; }
    u="$(printf '%s\n' "$codes" | sed -n 's/^E_FSCK_RES_UNATTACHED=//p')"
    l="$(printf '%s\n' "$codes" | sed -n 's/^E_FSCK_RES_LEAK=//p')"
    r="$(printf '%s\n' "$codes" | sed -n 's/^E_FSCK_ROOT_DAMAGED=//p')"
    f="$(printf '%s\n' "$codes" | sed -n 's/^E_FSCK_FOUND=//p')"
    [ -n "$u" ] && [ -n "$l" ] && [ -n "$r" ] && [ -n "$f" ] || { echo "  FAIL: the harness printed no code lines"; exit 1; }
    echo "export FSCK_UNATT_CODE=$u FSCK_LEAK_CODE=$l FSCK_ROOT_CODE=$r FSCK_FOUND_CODE=$f"
    exit 0
fi
timeout "$TMO" $RUN "$W/t" >"$W/out" 2>&1; rc=$?
grep -a "^  FAIL: " "$W/out" | head -20
n="$(grep -ac '^  PASS: ' "$W/out")"
[ "$rc" = 0 ] && [ "$n" = "$EXPECT_ROWS" ] || { echo "  FAIL: exit $rc, $n rows passed, expected $EXPECT_ROWS$ON"; [ -n "${FSCK_KEEP_OUT:-}" ] && cp "$W/out" "$FSCK_KEEP_OUT"; exit 1; }
for k in "" stuck root; do
    code="$(emit_one "$W/img" $k)" || { printf '%s\n' "$code"; exit 1; }
    rm -f "$W/img"
done
echo "  PASS: $n rows: every structural fault is found and named by path, a check never writes, and fix applies steps 1-5 in order and re-checks$ON"
