#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build, and replace the RUNNING kernel with the result -- no fastboot, no flash.
#
# WHY THIS AND NOT begonia-cycle.sh. A flash cycle proves the bootloader path,
# which has not changed in weeks; it proves nothing about kexec, which is how a
# kernel is meant to be replaced on this handset without a cable to a fastboot
# host, and it wipes the RAM state kexec is supposed to survive. Swapping on
# every iteration exercises the swap path as often as the kernel is rebuilt, so
# its failures are found in the loop instead of the day it is needed.
#
# WHAT COUNTS AS A SWAP: the console comes back and `version` reports the build
# id this script just built. The console coming back alone proves nothing --
# a failed kexec is watchdog-reset into the FLASHED kernel, which also brings the
# console back, with the old id.
#
# NO FALLBACK. A failure is reported with the stage it happened at and the
# handoff log (`hlog`: the trampoline's breadcrumbs and the log tags, both in
# DRAM that survives the watchdog reset), and the script exits non-zero. Falling
# back to a flash would hide exactly the failures this exists to find;
# tools/begonia-cycle.sh is still there to recover by hand.
#
# Usage: APEX_HANDSET=1 tools/begonia-swap.sh [--no-build] [--force]
#
# --force SWAPS EVEN WHEN THE PHONE ALREADY RUNS THIS BUILD ID, which is how a
# caller gets a fresh boot of the build it already has (tools/
# mutate_begonia_journal.sh ends every run that way, so no state a test set
# survives the test). The build id alone cannot tell the new boot from the old
# one, so a forced swap also requires `boot seq` to CHANGE, and it REFUSES
# (exit 7) when the running kernel does not report a boot seq at all: with no
# starting value, any number the new kernel printed would count as "changed".
#
# A LOWER SEQ COUNTS AS FRESH, and is reported as `record reset (seq N -> M)`.
# core/record.kr's rec_init increments the counter on a warm boot and writes 1
# on the cold/CLOBBERED path -- a kexec into a build with a different
# REC_VERSION takes that path. So the only thing that can produce a seq below
# the one `version` reported a minute ago is a rec_init, and rec_init runs once
# per boot: a lower number is not merely consistent with a fresh boot, it is
# evidence of one. Round 3 called it "no fresh boot" and failed the swap, which
# was the safe direction and a false statement. Equal is still not fresh, and
# no reply at all is still not fresh.
#
# SWAP_KRCON=<path> replaces the console tool. The replacement is called
# exactly as krconsole is -- <seconds> <capture-file> --cmd <bytes> -- and
# writes what the phone would say into the capture file.
#
# IT DOES NOT MAKE THIS SCRIPT PHONE-FREE. An earlier version of this comment
# said it was "for testing this script's own branches without a phone", and
# that is wrong in both directions:
#
#   Phone-free with SWAP_KRCON alone: only the stages BEFORE the console check
#   -- unknown options, a failed build, a missing build-phone/Image, and an
#   Image carrying no build id or more than one. console_up tests /dev/apexrift
#   directly, so with the phone unplugged the script stops there at exit 2
#   whatever SWAP_KRCON is set to.
#
#   Everything after it needs the device node twice over: console_up requires
#   /dev/apexrift, and tools/upload-arx.sh opens /dev/apexrift itself
#   (upload-arx.sh:19-20). Driving the identity, validate, swap and --force
#   branches with no handset therefore takes an ISOLATED COPY of the tree whose
#   console_up and upload-arx.sh are stubs, with SWAP_KRCON scripting the
#   `version`, `kexec` and `hlog` replies. A copy, not this tree: a stub
#   uploader in tools/ is exactly the thing that must never be mistaken for the
#   real one.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$DIR/tools/handset_guard.sh" talk || exit 5
# The pinned compiler, resolved as test.sh resolves it, for the pre-flight run
# below. A sibling KernRift working tree is the fallback and not the default: the
# pin is what every other measurement in this tree is taken with.
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
cd "$DIR" || exit 1

if [ -n "${SWAP_KRCON:-}" ]; then KRCON="$SWAP_KRCON"
else KRCON="$(tools/build-krconsole.sh)" || { echo "[swap] krconsole build failed"; exit 1; }; fi
say() { echo "[swap] $*"; }
console_up() { [ -e /dev/apexrift ]; }
# One command on the console, its output on stdout. ^U clears whatever was typed.
RUNOUT="$(mktemp)"
BUILDOUT="$(mktemp)"
GOOUT="$(mktemp)"
trap 'rm -f "$RUNOUT" "$BUILDOUT" "$GOOUT"' EXIT
run() {
    "$KRCON" "$1" "$RUNOUT" --cmd $'\025\r'"$2"$'\r' >/dev/null 2>&1
    tr -d '\r' < "$RUNOUT"
}

NOBUILD=0; FORCE=0; PREFLIGHT=1
for a in "$@"; do
    case "$a" in
        --no-build) NOBUILD=1 ;;
        --force) FORCE=1 ;;
        # DEFAULT ON, and skipping says so in the log. A safety check that can be
        # turned off silently is one nobody can tell was turned off.
        --no-preflight) PREFLIGHT=0 ;;
        *) echo "[swap] unknown option $a"; exit 1 ;;
    esac
done
if [ "$NOBUILD" = 0 ]; then
    say "building"
    ./tools/build-begonia-boot.sh > "$BUILDOUT" 2>&1 || {
        say "BUILD FAILED"; tail -20 "$BUILDOUT"; exit 1; }
fi
IMG="build-phone/Image"
[ -f "$IMG" ] || { say "no $IMG -- build first"; exit 1; }
# THE ID COMES FROM THE IMAGE BEING SENT, not from begonia.kr. With --no-build
# the source can hold a newer stamp than the Image (a build that failed after
# stamping, a checkout), and waiting for that id after swapping in this Image
# would report a good swap as a failed one. Exactly one stamp must be in it.
WANT="$(grep -aoE '20[0-9]{6}-[0-9]{6}-[0-9a-z]+' "$IMG" | sort -u)"
[ -n "$WANT" ] || { say "no build id in $IMG"; exit 1; }
[ "$(printf '%s\n' "$WANT" | wc -l)" = "1" ] || { say "more than one build id in $IMG:"; echo "$WANT"; exit 1; }
say "new build $WANT, $(stat -c%s "$IMG") bytes"
# THE BAKED-IN BLOBS (controller, 2026-12-07). An Image built where build-phone/
# lacks its gitignored inputs boots fine and has no krc, kr or self-source on the
# phone; one went to the handset unnoticed. Warned about loudly, never refused.
tools/image-slots.sh "$IMG" | sed 's/^/[swap] /'

# --- STAGE 0: THE IMAGE IS RUN BEFORE THE PHONE IS ----------------------------
#
# The user asked for this on 2026-09-16: "make the unknown images go through the
# ar64 emu before it actually swaps, so it can check for conserns". It was
# scheduled and never wired up, and this is the desktop half.
#
# `tools/a64emu.kr --machine=begonia` executes the very bytes about to be
# uploaded, from the image's first instruction, and stops when the guest writes
# the `KX SHELL` handoff tag. Three things are required, and all three come out
# of the same run:
#
#   1. the stop reason is "handoff tag reached" -- not a fault, not an undefined
#      instruction, and not the step limit;
#   2. `want <tag> FOUND`, so the boot got all the way to its shell rather than
#      merely not crashing early;
#   3. `unmodelled ... w 0` -- the guest wrote to no address this machine profile
#      does not model. A read of an unmodelled block is normal and logged; a
#      WRITE to one is a kernel putting bytes somewhere nobody has accounted for.
#
# WHAT IT COSTS AND WHY THAT IS ACCEPTABLE: ~57 s and ~551,000,000 instructions
# on this machine, against a swap that already takes longer than that and a phone
# that takes a hand on a button to recover. `--no-preflight` skips it.
#
# WHAT IT CANNOT CATCH, SAID PLAINLY BECAUSE THE TEMPTATION IS TO TRUST IT:
# nothing about caches, real device timing, or the analogue world. The hang on
# 2026-09-26 is the exact class it misses -- that kernel reached its shell and
# brought up USB on real hardware, then went silent in both directions. An
# emulator that stubs the USB controller cannot see that. This complements the
# health checks and the flashed fallback; it never replaces them.
#
# NOT AN ERRORS.md CODE. That registry numbers failures the KERNEL raises, and
# this refusal happens on the desktop before anything is sent. It is an exit
# code, documented with the others in docs/PHONE.md -- the same treatment the
# console, upload and identity stages get. The handset half of this plan, where
# the kernel itself refuses to `kexec go`, is the part that would earn a number.
if [ "$PREFLIGHT" = 1 ]; then
    say "pre-flight: running the image under a64emu (--machine=begonia)"
    PF_T0=$(date +%s)
    PFW="$(mktemp -d)"
    if ! "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
            "$DIR/tools/a64emu.kr" -o "$PFW/a64emu" > "$PFW/build.txt" 2>&1; then
        say "STAGE pre-flight: a64emu did not compile -- refusing to swap an unchecked image"
        say "  (--no-preflight skips this, deliberately and visibly)"
        tail -5 "$PFW/build.txt"; rm -rf "$PFW"; exit 8
    fi
    # The budget is generous on purpose: KX SHELL lands between 540 M and 560 M
    # instructions (docs/EMULATOR.md), and a budget that merely fits is a budget
    # that turns one slow boot into a refused swap.
    timeout 300 "$PFW/a64emu" --machine=begonia "$IMG" 40080000 700000000 \
        --until-hlog=0x4B58205348454C4C > "$PFW/out.txt" 2> "$PFW/err.txt" || true
    PF_DT=$(( $(date +%s) - PF_T0 ))
    PF_BAD=""
    grep -q '^--- a64emu: handoff tag reached ---$' "$PFW/err.txt" \
        || PF_BAD="$PF_BAD stop-reason-is-not-the-handoff-tag"
    grep -qE '^  want .* FOUND$' "$PFW/err.txt" \
        || PF_BAD="$PF_BAD KX-SHELL-not-reached"
    # `w 0` exactly. Any other count is a write outside the modelled window.
    grep -qE '^  unmodelled .* w 0$' "$PFW/err.txt" \
        || PF_BAD="$PF_BAD wrote-to-an-unmodelled-address"
    if [ -n "$PF_BAD" ]; then
        say "STAGE pre-flight: the image did not reach its shell under a64emu --$PF_BAD"
        sed 's/^/      /' "$PFW/err.txt" | head -12
        say "  this image is NOT being sent. --no-preflight overrides, and says so in the log."
        rm -rf "$PFW"; exit 8
    fi
    PF_STEPS="$(sed -n 's/^  steps \([0-9]*\)$/\1/p' "$PFW/err.txt" | tail -1)"
    say "pre-flight OK: KX SHELL reached in ${PF_STEPS:-?} instructions, no unmodelled write (${PF_DT} s)"
    rm -rf "$PFW"
else
    say "pre-flight SKIPPED (--no-preflight) -- this image has not been run anywhere"
fi

console_up || { say "STAGE console: the phone's console is not up"; exit 2; }
# ONE `version`, READ FOR BOTH FIELDS. A second call cost every swap another
# five seconds of console window for a line the first reply already carried.
#
# THE LAST MATCHING LINE, NOT THE FIRST. A capture taken while a kernel is
# coming up also holds its boot banner, which prints `boot seq` as four hex
# digits (`boot seq 0188`) where `version` prints decimal (`boot seq 392`).
# Round 2 took the first match and so compared a hex banner value against a
# decimal reply as strings: they always differed, whatever had happened. The
# reply to the command comes after the banner, so it is the last match. And
# the banner's `0188` is all digits, so the pattern alone cannot tell them
# apart: seq_of reads only the lines after the reply's `build` line, and takes
# no leading zero, which `version` never prints.
seq_of() { printf '%s\n' "$1" | sed -n '/^build /,$p' | sed -n 's/^boot seq \([1-9][0-9]*\)$/\1/p' | tail -1; }
VOUT0="$(run 5 "version")"
HAVE="$(printf '%s\n' "$VOUT0" | sed -n 's/^build //p' | tail -1)"
SEQ0="$(seq_of "$VOUT0")"
# A DEVICE NODE IS NOT A LIVE KERNEL, and `console_up` above only tests the node.
# `/dev/apexrift` survives the kernel dying -- the comment in docs/PHONE.md about
# it never disappearing across a kexec is the same fact from the other side -- so a
# handset that is hung past USB enumeration passes the console stage and then
# answers nothing.
#
# MEASURED ON 2026-09-26, which is why this exists: with the phone hung and the
# symlink still present, this script sailed through console_up, read an EMPTY
# `version` reply, concluded "$HAVE" != "$WANT" and went on to spend minutes in
# upload-arx.sh against a corpse. The swap could never have been verified either,
# because the final step polls `version` for the new build id -- the same command
# that had just produced nothing.
#
# REFUSING NEEDS NO --force AND NO SPECIAL CASE. An empty reply cannot be told from
# a kernel that does not implement `version`, and the answer is the same for both:
# a swap whose result cannot be read is not a swap worth starting.
# ONE RETRY, AND ONLY ON THE EMPTY PATH. The comment above explains why there is
# normally a single `version` call: a second one costs every swap another five
# seconds of console window for a line the first reply already carried. That
# reasoning holds for a phone that ANSWERED. A phone that answered nothing has
# already cost the window, and refusing a swap that would have worked -- because a
# busy handset missed a five-second window once -- is its own kind of wrong. So the
# retry is free on the happy path and only the silent case pays for it.
if [ -z "$HAVE" ]; then
    say "no build line in the first \`version\` reply -- one retry before refusing"
    VOUT0="$(run 8 "version")"
    HAVE="$(printf '%s\n' "$VOUT0" | sed -n 's/^build //p' | tail -1)"
    SEQ0="$(seq_of "$VOUT0")"
fi
if [ -z "$HAVE" ]; then
    say "STAGE identity: the console did not answer \`version\` -- no build line in the reply"
    say "  /dev/apexrift exists, but the node outlives the kernel: it is still there"
    say "  after a hang, so the console stage cannot tell a live phone from a dead one."
    say "  Refusing rather than uploading 13.5 MB to something that cannot confirm it,"
    say "  and whose new build id could never be read back. Power-cycle the handset."
    exit 2
fi
say "running build $HAVE, boot seq ${SEQ0:-unknown}"
if [ "$HAVE" = "$WANT" ] && [ "$FORCE" = 0 ]; then say "already running $WANT"; exit 0; fi

# --- THE PAGE RULE (docs/PHONE.md) --------------------------------------------------
#
# The trampoline leaves the running kernel's L2 table in the cache. A new kernel that does
# not drop stale lines goes mute if its L1 table is on that page, and hangs if its vector
# statics are. Both addresses are known before anything is sent: the running kernel prints
# its table in `mmu`, and tools/tablepages.kr reads the Image. 14 of the 43 logged jumps
# met a rule and all 14 failed; no other jump did.
#
# WARNED, NEVER REFUSED, like the blob check above: a kernel with beg_adopt_caches is safe
# on any page and is not warned about. "Could not tell" is said out loud, because silence
# would read as "safe".
TPW="$(mktemp -d)"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
        "$DIR/tools/tablepages.kr" -o "$TPW/tp" > "$TPW/build.txt" 2>&1; then
    OLDL1="$(run 5 "mmu" | sed -n 's/^l1 table  *\([0-9a-fx]*\)$/\1/p' | tail -1)"
    "$TPW/tp" "$IMG" "${OLDL1:-none}" > "$TPW/rule"; TPRC=$?
    sed 's/^/[swap] /' "$TPW/rule"
    case "$TPRC" in
        0) say "page rule: no clash with the running kernel's tables (l1 $OLDL1)" ;;
        3) say "page rule: THIS JUMP IS EXPECTED TO FAIL. Jump from a kernel with its tables on"
           say "  another page (a reboot gives the flashed one) or move the image's. Swapping anyway." ;;
        *) say "page rule: NOT CHECKED (the running kernel's table: ${OLDL1:-not printed})" ;;
    esac
else
    say "page rule: NOT CHECKED (tools/tablepages.kr did not compile)"
fi
rm -rf "$TPW"
if [ "$FORCE" = 1 ] && ! [[ "$SEQ0" =~ ^[0-9]+$ ]]; then
    say "STAGE identity: --force needs the running kernel's boot seq, and \`version\` did not report one"
    say "  without it a fresh boot cannot be told from the old one -- refusing"
    exit 7
fi

# EVERY STAGE IS TIMED, because the staged path costs more than the direct one
# and how much decides how often anyone runs a swap (plan 4 Task 5). The numbers
# also set the capture windows below: `run 60` for the write and the read-back
# is an estimate until a handset has been measured, and a window shorter than
# the work it waits for is a swap that fails for no reason at all.
SWAP_T_START=$(date +%s)
say "uploading"
T0=$(date +%s)
tools/upload-arx.sh "$IMG" || { say "STAGE upload: the transfer did not verify"; exit 3; }
T_UPLOAD=$(( $(date +%s) - T0 ))
say "uploaded in ${T_UPLOAD} s"

# THE SWAP GOES THROUGH STORAGE, AND THAT IS THE DEFAULT (plan 4 Task 4).
#
# `upload` then `kexec go` proves only that the bytes reached the phone. The
# image it enters exists nowhere afterwards, so a kernel that comes up broken
# cannot be compared against what was supposed to be there, and nothing on the
# handset can be asked "what did you boot". Writing it to the volume first and
# reading it back makes the swap reproducible from the phone alone -- and it is
# the same file `kstage arm` would make bootable without a cable.
#
# THE KERNEL ENFORCES THIS, NOT THIS SCRIPT. `kexec go` refuses a buffer the
# volume has not vouched for (E_KEXEC_UNVOUCHED), so an older or hand-typed
# path fails loudly here rather than silently taking the unstaged route.
say "kstage: writing it to the volume"
T0=$(date +%s)
# THE WINDOWS ARE MEASURED, NOT GUESSED (plan 4 Task 5). `run N` holds the
# console open for a fixed N seconds, so N is a floor on what every swap costs
# and a ceiling on what the phone is allowed to take -- both directions matter.
# Bracketed on a 13.5 MB image by shrinking N until the completion line stopped
# appearing, twice at each width: the write is VARIABLE at 15-25 s and reliable
# by 25, the read-back is 12-20 s and reliable by 20. 40 and 30 carry that
# margin; the old `run 10` was tuned to the direct path and could not have
# covered either. See docs/PHONE.md.
KSOUT="$(run 40 "kstage")"
# NOT $(date) AROUND THE CAPTURE. `run N` holds the console open for a fixed N
# seconds, so wrapping it in a wall clock measures N -- the first version of
# this reported a 13.5 MB write as "61 s" and a read-back as "60 s", which were
# the two windows. The phone times itself in CNTVCT and prints the answer; this
# reads it back, and falls back to "?" rather than to a number that is wrong.
T_STAGE="$(printf '%s\n' "$KSOUT" | sed -n 's/^  write ms \([0-9][0-9]*\)$/\1/p' | tail -1)"
echo "$KSOUT" | grep -q "written to .staged.img" || {
    say "STAGE kstage: the image was not written to the volume"; echo "$KSOUT"; exit 8; }

say "staged in ${T_STAGE:-?} ms, by the phone's own clock"
say "kstage load: reading it back"
T0=$(date +%s)
KLOUT="$(run 30 "kstage load")"
T_LOAD="$(printf '%s\n' "$KLOUT" | sed -n 's/^  read ms \([0-9][0-9]*\)$/\1/p' | tail -1)"
echo "$KLOUT" | grep -qF "will take it" || {
    say "STAGE kstage load: the volume did not read the image back"; echo "$KLOUT"; exit 9; }

say "read back in ${T_LOAD:-?} ms, by the phone's own clock"
CHECK="$(run 8 "kexec")"
echo "$CHECK" | grep -q "looks loadable" || {
    say "STAGE validate: kexec refused the image"; echo "$CHECK"; exit 4; }

say "kexec go"
T0=$(date +%s)
# HELD OPEN, NOT FIRED AND FORGOTTEN. With a three-second capture the port closed
# before the phone had acted on the line and nothing was swapped; ten seconds
# covers the copy and the jump.
run 10 "kexec go" > "$GOOUT"
# THE CONSOLE DEVICE NEVER DISAPPEARS: the new kernel re-enumerates USB faster
# than the host drops /dev/apexrift, so "went away and came back" is not a
# signal. What is: `version` answering with the new build id. A kernel that
# failed is watchdog-reset into the flashed one (~44 s) and answers with the old.
GOT=""
SEQ1=""
RESET=0
# SAMEBOOT DESCRIBES THE LAST POLL AND NOTHING EARLIER. It is set only while
# the most recent reply was $WANT on the SAME boot seq, and cleared on every
# other outcome -- another build, no build line, or no console at all. Left
# standing from an earlier poll it made the timeout message say "runs $WANT"
# about a phone that had since answered with something else or stopped
# answering. It is also initialised, so an exported SAMEBOOT from the caller's
# environment cannot pick the message.
#
# GOT IS CLEARED ON A POLL WITH NO CONSOLE for the same reason: it used to keep
# whatever the last answering poll said, so a phone that stopped answering was
# reported as still "running" that build. Nothing is what it runs, as far as
# this script can tell, and that is what the timeout message now says.
SAMEBOOT=""
while [ $(( $(date +%s) - T0 )) -lt 120 ]; do
    if console_up; then
        VOUT="$(run 4 "version")"
        GOT="$(printf '%s\n' "$VOUT" | sed -n 's/^build //p' | tail -1)"
        SEQ1="$(seq_of "$VOUT")"
        if [ "$GOT" = "$WANT" ]; then
            [ "$FORCE" = 0 ] && break
            # A NEW BOOT CHANGES THE COUNTER. Decimal on both sides (seq_of
            # only takes the reply's digits), compared as numbers. Up is the
            # warm-boot increment; DOWN is rec_init's reset, which also only
            # happens at boot -- see the --force note in the header.
            if [[ "$SEQ1" =~ ^[0-9]+$ ]] && [ "$SEQ1" -ne "$SEQ0" ]; then
                [ "$SEQ1" -lt "$SEQ0" ] && RESET=1
                SAMEBOOT=""
                break
            fi
            SAMEBOOT="$SEQ1"
            GOT=""
        else
            SAMEBOOT=""
        fi
    else
        GOT=""
        SAMEBOOT=""
    fi
    sleep 2
done
SECS=$(( $(date +%s) - T0 ))
if [ "$GOT" != "$WANT" ]; then
    if [ -n "$SAMEBOOT" ]; then
        say "STAGE identity: $SECS s after kexec go the phone runs $WANT but still reports boot seq $SAMEBOOT (was $SEQ0): no fresh boot"
    else
        say "STAGE identity: $SECS s after kexec go the phone runs '${GOT:-nothing}', not $WANT"
    fi
    say "  kexec go said:"; sed 's/^/    /' "$GOOUT"
    say "  handoff log from the kernel that answered:"
    run 5 "hlog" | sed 's/^/    /'
    # AND THE USB WITNESS, WHICH IS THE ONE THAT SAYS *WHY*. A wedged swap ends
    # with the jumped kernel writing its kind-12 events -- the USB counters, and
    # the volume, UFS and DMA-window state, as they stood when it gave up -- and resetting. The handoff log above proves
    # the kernel reached its shell; only these say what stopped afterwards.
    #
    # It went unread for the whole of the mute-swap hunt because nothing printed
    # it: finding it on 2026-09-24 meant knowing the kind number and asking for
    # `rec tail 200` by hand, and the ring had already buried it at 40. A
    # diagnosis that depends on someone remembering to look is one that does not
    # happen. Decoded in docs/PHONE.md; the index is the top byte.
    say "  USB counters the jumped kernel left behind (kind 12, hex index in the top byte):"
    run 8 "rec tail 200" | grep -a "kind 12" | sed 's/^/    /'
    exit 6
fi
if [ "$RESET" = 1 ]; then
    say "SWAPPED: running $WANT, record reset (seq $SEQ0 -> $SEQ1), $SECS s after kexec go"
else
    say "SWAPPED: running $WANT, boot seq ${SEQ0:-unknown} -> ${SEQ1:-unknown}, $SECS s after kexec go"
fi
# THE BREAKDOWN, ON EVERY SWAP. Plan 4 Task 5 asks what the staged path costs
# against the direct one, and the honest way to answer it is to print the parts
# every time rather than to measure once and quote the number afterwards --
# storage timings on this handset move with what else the kernel is doing.
# stage+load is the whole of what routing through storage added.
say "timing: upload ${T_UPLOAD}s (host)  stage ${T_STAGE:-?}ms + read-back ${T_LOAD:-?}ms (phone)  jump ${SECS}s"
if [ -n "${T_STAGE:-}" ] && [ -n "${T_LOAD:-}" ]; then
    say "  storage added $(( (T_STAGE + T_LOAD) / 1000 ))s of phone time over an unstaged upload-and-jump"
fi
