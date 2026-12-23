#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run one x86_64 image under BOTH qemu-system-x86_64 and tools/x86emu, and
# require the transcripts to be identical.
#
# THE COMPARISON IS THE TEST. tools/x86emu exists because QEMU cannot be seen
# inside, but that only helps if the emulator is right -- and an interpreter
# checked against assertions it ships with agrees with itself. QEMU is an
# implementation nobody here wrote, so a byte-identical transcript is evidence
# of a kind no self-check can produce.
#
# A DIFFERENCE IS A FAILURE OF x86emu UNTIL PROVEN OTHERWISE. QEMU is the
# reference here, not a peer -- and every difference found so far has been the
# emulator's: a scratch register that did not answer, a divisor latch emitted as
# a character, an NX bit written into the wrong register.
#
# THE MACHINES MUST MATCH OR THE COMPARISON MEANS NOTHING. `-m 512` because the
# emulator gives its guest 512 MiB and ApexRift's `[mem]` line reports it, and
# `-nic none` because the emulator models an empty PCI bus. Getting either wrong
# produces a diff that says nothing about the interpreter.
#
#   tools/x86-vs-qemu.sh [image] [< script]
#
# With no image it uses apexrift.img. Anything on stdin is typed at the guest --
# under QEMU with a leading newline to absorb its first-byte boot race, and
# without one for the emulator, which has no such race and drops nothing.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
KRC="$DIR/ci/.krc/kernrift/build/krc2"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc

IMG="${1:-$DIR/apexrift.img}"
[ -r "$IMG" ] || { echo "$0: no image at $IMG" >&2; exit 2; }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT INT TERM

"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/tools/x86emu.kr" -o "$W/x86emu" || { echo "$0: x86emu does not build" >&2; exit 1; }

# The script is read ONCE and replayed to both, so the two runs are given
# exactly the same input rather than whatever the terminal felt like doing
# twice.
cat > "$W/script.txt"

# A virtio-blk disk, when asked for. QEMU's `-drive if=virtio` is the transitional
# device tools/x86emu.kr models at 00:04.0, and each engine gets its OWN fresh copy
# of the same blank image so a write in one run cannot leak into the other's.
# The boot never formats a persistent disk: a blank one is refused (518), so a
# script that wants a volume starts with `fs format\nYES\n`.
QEMU_DISK=""
EMU_DISK=""
if [ -n "${APEX_XVQ_DISK_MB:-}" ]; then
    qemu-img create -f raw "$W/dq.raw" "${APEX_XVQ_DISK_MB}M" >/dev/null 2>&1
    qemu-img create -f raw "$W/de.raw" "${APEX_XVQ_DISK_MB}M" >/dev/null 2>&1
    QEMU_DISK="-drive if=virtio,format=raw,file=$W/dq.raw"
    EMU_DISK="--disk $W/de.raw"
fi

{ printf '\n'; cat "$W/script.txt"; } | timeout 300 qemu-system-x86_64 -no-reboot \
    -m 512 -nic none $QEMU_DISK -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' > "$W/qemu.out"

timeout 600 "$W/x86emu" $EMU_DISK "$IMG" 0x400000 300000000 < "$W/script.txt" \
    2>"$W/emu.err" | tr -d '\r' > "$W/emu.out"

echo "--- x86emu said, on stderr:"
tail -1 "$W/emu.err"
if cmp -s "$W/qemu.out" "$W/emu.out"; then
    echo "IDENTICAL: $(wc -c < "$W/qemu.out") bytes"
    exit 0
fi
echo "DIFFER -- qemu on the left, x86emu on the right:"
diff "$W/qemu.out" "$W/emu.out" | head -40
echo
echo "Run again with --trace for the path that led there, or --devlog for what"
echo "the model decided about each device."
exit 1
