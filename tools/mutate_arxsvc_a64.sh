#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for arch/arm64/arxsvc_a64.kr.
#
# The witness it grades is six PASS lines from a program that ran, returned and
# unwound. That is the kind of result that looks conclusive and can still be
# measuring very little: a trampoline that never switched stacks still runs the
# program, still returns the right value, and still comes back. Each mutant
# below breaks one instruction of the hand-written AAPCS64 and the run must
# stop saying DONE, or say it with a row flipped.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F=arch/arm64/arxsvc_a64.kr
W=tests/fixtures/arm64_svc_witness.kr
KRC=ci/.krc/kernrift/build/krc2
cp "$F" /tmp/asvc.orig
trap 'cp /tmp/asvc.orig "$F"' EXIT
KILLED=0; SURV=0

run() {
    local name="$1" old="$2" new="$3" want="$4"
    cp /tmp/asvc.orig "$F"
    python3 - "$F" "$old" "$new" <<'PY'
import io,sys
p,old,new=sys.argv[1],sys.argv[2],sys.argv[3]
old=old.replace("\\n","\n"); new=new.replace("\\n","\n")
s=io.open(p,encoding='utf-8').read()
assert s.count(old)==1, "pattern not unique: "+old
io.open(p,'w',encoding='utf-8').write(s.replace(old,new,1))
PY
    [ $? -eq 0 ] || { echo "  $name: patch failed"; SURV=$((SURV+1)); return; }
    # THE SOURCE-LEVEL LAYOUT CHECK COUNTS AS A KILL, because it is a real row
    # in test-arm64.sh and it is the ONLY thing that catches a drifted frame
    # offset -- no runtime assertion can, since which registers hold which
    # values is the compiler's choice. A mutant caught here is caught by the
    # gate.
    la=$(sed -n '/fn svc_trampoline/,/^}/p' "$F" | grep -oE 'stp x[0-9]+, x[0-9]+, \[sp[^"]*' \
         | tr -d ' ' | sed 's/\[sp,#-64\]!/[sp,#0]/' | sort)
    lb=$(sed -n '/fn svc_exit_asm/,/^}/p' "$F" | grep -oE 'ldp x[0-9]+, x[0-9]+, \[sp[^"]*' \
         | tr -d ' ' | sed 's/^ldp/stp/; s/\[sp\],#64/[sp,#0]/' | sort)
    if [ "$la" != "$lb" ]; then
        echo "  $name: killed (frame layout check: push and pop disagree)"
        KILLED=$((KILLED+1)); return
    fi
    if ! $KRC --asm-strict --freestanding --arch=arm64 --image-header --target=none --emit=image \
              --stack-top=0x40800000 --load-addr=0x40080000 "$W" -o /tmp/mv.img >/dev/null 2>&1; then
        echo "  $name: killed (did not compile)"; KILLED=$((KILLED+1)); return
    fi
    rm -f /tmp/mv.log; : > /tmp/mv.log
    timeout 20 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 -monitor none \
        -display none -serial file:/tmp/mv.log -kernel /tmp/mv.img >/dev/null 2>&1
    if grep -q "FAIL $want" /tmp/mv.log; then
        echo "  $name: killed (row '$want' went FAIL)"; KILLED=$((KILLED+1))
    elif ! grep -q "SVCWITNESS DONE" /tmp/mv.log; then
        echo "  $name: killed (never finished -- $(tr -d '\r\n' < /tmp/mv.log | tail -c 60))"
        KILLED=$((KILLED+1))
    else
        echo "  $name: SURVIVED -- every row still passed"; SURV=$((SURV+1))
    fi
}

echo "=== baseline (the witness must pass unmutated) ==="
cp /tmp/asvc.orig "$F"
if ! $KRC --asm-strict --freestanding --arch=arm64 --image-header --target=none --emit=image \
          --stack-top=0x40800000 --load-addr=0x40080000 "$W" -o /tmp/mv.img >/dev/null 2>&1; then
    echo "  baseline: FAIL (did not compile) -- fix that before reading anything below"; exit 1
fi
rm -f /tmp/mv.log; : > /tmp/mv.log
timeout 20 qemu-system-aarch64 -M virt -cpu cortex-a72 -m 512 -monitor none \
    -display none -serial file:/tmp/mv.log -kernel /tmp/mv.img >/dev/null 2>&1
if ! grep -qa "SVCWITNESS DONE" /tmp/mv.log; then
    echo "  baseline: FAIL (witness never finished)"; exit 1
elif grep -qa "FAIL " /tmp/mv.log; then
    echo "  baseline: FAIL ($(grep -oa 'FAIL [a-z0-9-]*' /tmp/mv.log | tr '\n' ' '))"; exit 1
else
    echo "  baseline: PASS"
fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline has gone stale
# prints a wall of kills that mean nothing, which is how a broken expectation
# survives for commits at a time. The hard gate runs every campaign this far and
# no further, so that is caught in minutes instead of whenever someone next sits
# through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# The stack switch. Without it the program runs on the launcher's stack and
# everything else still works.
run M1_no_stack_switch \
  'asm { "mov sp, x21" }' 'asm { "nop" }' 'stackswitch'

# The return to the kernel stack after the program is done.
run M2_no_return_to_ksp \
  'asm { "mov sp, x23" }' 'asm { "nop" }' 'kernel-sp-restored'

# The exit path's frame layout must match the entry's. Shifting ONE offset by 8
# is exactly the drift building the pair together is meant to prevent.
run M3_exit_frame_offset \
  '    asm { "ldp x21, x22, [sp, #32]" }\n    asm { "ldp x23, x24, [sp, #48]" }\n    asm { "ldp x25, x26, [sp, #64]" }\n    asm { "ldp x29, x30, [sp], #80" }\n    // THE MASK LAST' \
  '    asm { "ldp x21, x22, [sp, #40]" }\n    asm { "ldp x23, x24, [sp, #48]" }\n    asm { "ldp x25, x26, [sp, #64]" }\n    asm { "ldp x29, x30, [sp], #80" }\n    // THE MASK LAST' \
  'callee-saved'

# The program's argument has to survive the call to svc_save_ksp.
run M4_arg_not_passed \
  'asm { "mov x2, x20" }' 'asm { "mov x2, xzr" }' 'arg-arrived'

cp /tmp/asvc.orig "$F"
echo "=== $KILLED killed / $SURV survived ==="
[ "$SURV" -eq 0 ]
