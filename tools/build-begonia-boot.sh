#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Build a begonia boot image, with no Python on the path from source to phone.
#
# WHAT REPLACED WHAT. tools/build_begonia_boot.py did five things: stamp a build
# id, compile, lay the payload out around its fixed-address blobs, gzip it, and
# repack a stock Android boot image around the result. The middle three were the
# ones that mattered and the ones that were not ours -- the layout was Python
# here, and the repack was a Python script imported out of phone-os-project, a
# tree that cannot be vendored because it holds a proprietary boot.img. So a
# fresh clone could compile a kernel it had no way to package.
#
# They are now tools/begoniapack.kr, tools/krgzip.kr and tools/mkbootimg.kr,
# all KernRift, and each was proven by producing a byte-identical artifact to
# the Python it replaced before the Python was retired.
#
# WHAT IS STILL PYTHON, AND WHY IT IS LISTED HERE RATHER THAN QUIETLY KEPT:
# tools/check_mmu_abi.py. It disassembles the built image to prove that the MMU
# register writes still receive their value in x0 -- krc's prologue is allowed
# to clobber registers and the failure mode is a phone that configures its MMU
# from garbage. Porting it needs an arm64 decoder, which this tree has in
# tools/a64emu.kr, so it is a real follow-up and not a permanent exception. It
# is a CHECK on the artifact, not a step that builds it: nothing it does ends up
# in the image.
set -euo pipefail

APEX="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$APEX"

# phone-os-project IS NOT VENDORABLE and is not a sibling checkout like
# KernRift. It holds the proprietary stock boot.img for this handset plus the
# NT36672A touch firmware. APEX_PHONE_OS overrides; the default is the usual
# layout, and a missing tree is reported with the path that was tried.
PHONE="${APEX_PHONE_OS:-$(cd "$APEX/../.." && pwd)/phone-os-project}"
if [ ! -d "$PHONE" ]; then
    echo "build-begonia-boot: phone-os-project not found at $PHONE" >&2
    echo "  It supplies the stock boot.img and the NT36672A touch firmware," >&2
    echo "  which cannot be vendored here. Set APEX_PHONE_OS=/path/to/it." >&2
    exit 1
fi

KRC="$APEX/ci/.krc/kernrift/build/krc2"
OUT="$APEX/build-phone"
STOCK="$PHONE/build_phone/redmi_note_8_pro_stock/official_rom/images/boot.img"
NVT_FW="$PHONE/build_phone/touch_fw/fw/novatek_nt36672a_g7_fw01.bin"
# A BARE-METAL IMAGE THAT DEMONSTRABLY BOOTED ON THIS HANDSET. Not stock Linux:
# stock Linux is relocatable and its header says so, which is the trap this
# build already fell into once.
REFERENCE="$PHONE/build_phone/redmi_note_8_pro_stock/tiny/boot_fb_mark.img"

SRC="${1:-boards/begonia/begonia.kr}"
[ -f "$APEX/$SRC" ] || { echo "no such source: $APEX/$SRC" >&2; exit 1; }
for f in "$KRC" "$STOCK"; do
    [ -e "$f" ] || { echo "missing: $f" >&2; exit 1; }
done
mkdir -p "$OUT"

# THE BLOB SLOTS: ADDRESS : KERNEL CONSTANT : FILE : KIND : PATH.
#
# Each address is written twice -- here, where the blob is PLACED, and in the
# kernel, where it is LOOKED FOR. A disagreement is silent in the worst way: the
# image builds, the handset boots, and the feature that reads the blob finds
# zeros. For the touch firmware that is a phone with no touch and nothing
# anywhere saying why.
#
# It stopped being hypothetical on 2026-09-25, when the kernel grew past the
# touch firmware's slot and moving the address meant editing two files that only
# a comment held together. So the constant's NAME travels with the address and
# the build checks the pair below, before it builds anything. The gate checks it
# too, independently, from both files.
#
# `raw` is the blob alone; `len` prefixes it with its own 64-bit length, which
# is how the kernel finds the end of a container it did not compile in.
SLOTS=(
    "0x40300000:NVT_FW_BASE:boards/begonia/nvt.kr:raw:$NVT_FW"
    "0x40800000:BEG_KRC_BLOB:boards/begonia/begonia.kr:len:$OUT/krc_begonia.arx"
    "0x40A00000:BEG_KR_BLOB:boards/begonia/begonia.kr:len:$OUT/kr_begonia.arx"
    "0x40A10000:BEG_LOAD_BLOB:boards/begonia/begonia.kr:len:$OUT/batload_begonia.arx"
    "0x40A20000:BEG_SRC_BLOB:boards/begonia/begonia.kr:len:$OUT/self_begonia.kr"
)

# Checked here rather than only in the gate, because a gate runs when somebody
# remembers and this runs every time an image is made.
PACKARGS=()
for slot in "${SLOTS[@]}"; do
    IFS=: read -r s_addr s_const s_file s_kind s_path <<<"$slot"
    # `_` separators are legal in the KernRift literal and are stripped from
    # both sides before the comparison, so 0x4030_0000 and 0x40300000 agree.
    kr="$(sed -n "s/^static uint64 $s_const *= *\(0x[0-9A-Fa-f_]*\).*/\1/p" \
          "$APEX/$s_file" | head -1 | tr -d '_')"
    if [ -z "$kr" ]; then
        echo "build-begonia-boot: $s_const not found in $s_file" >&2
        exit 1
    fi
    if [ "$(printf '%d' "$kr")" != "$(printf '%d' "$(tr -d '_' <<<"$s_addr")")" ]; then
        printf 'build-begonia-boot: slot %s is %s here and %s (%s) in %s\n' \
            "$s_const" "$s_addr" "$kr" "$s_const" "$s_file" >&2
        printf '  The blob would be placed where the kernel does not look.\n' >&2
        exit 1
    fi
    PACKARGS+=("$s_addr:$s_kind:$s_path")
done

STACK_TOP=0x41000000     # above the image, below begonia_heap at 0x42000000

# --- the tools, built from source every time ---------------------------------
# Not cached: they are a few thousand tokens each and a stale packer is a wrong
# boot image, which costs a flash cycle and a screen nobody can read.
TOOLBIN="$OUT/.tools"
mkdir -p "$TOOLBIN"
for t in begoniapack krgzip mkbootimg; do
    "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
           "$APEX/tools/$t.kr" -o "$TOOLBIN/$t" >/dev/null
done

# --- 1. stamp the build id ---------------------------------------------------
# STAMPED BEFORE THE COMPILE, so the image carries the id of the build it IS.
# Stamping afterwards would make `version` report the image before the one
# actually running -- the subtlest possible version lie, and the reason this
# exists at all: telling two images apart used to mean pasting a marker into
# `uname` for one test and deleting it after, and a forgotten rebuild wasted a
# cycle proving `fastboot boot` had done nothing.
#
# The SENTINEL in front is fixed-length so core/stamp.kr can find the stamp in
# an image without knowing the layout; the id itself is NOT padded, because
# tools/begonia-swap.sh compares `version`'s output to a grep of the image by
# string equality and padding would have to be stripped kernel-side to match.
# APEX_BUILD_STAMP forces the id, which makes a build reproducible: the same
# source and the same stamp produce the same bytes, so "did the flash take?" and
# "is this the image I built an hour ago?" are both answerable by hashing. It is
# also what lets this pipeline be diffed against the Python one it replaced.
HEAD="$(git -C "$APEX" rev-parse --short HEAD 2>/dev/null || echo nogit)"
STAMP="${APEX_BUILD_STAMP:-$(date +%Y%m%d-%H%M%S)-$HEAD}"
BEG="$APEX/boards/begonia/begonia.kr"
if grep -q 'fn beg_build_stamp() -> uint64 { return "' "$BEG"; then
    # A literal replacement, anchored on the whole line, so nothing else in a
    # 20000-line file can match it.
    sed -i 's|fn beg_build_stamp() -> uint64 { return "[^"]*" }|fn beg_build_stamp() -> uint64 { return "APXSTMP:'"$STAMP"'" }|' "$BEG"
else
    echo "build-begonia-boot: beg_build_stamp not found in begonia.kr" >&2
    exit 1
fi
printf '%-30s %s\n' "build id:" "$STAMP"

# --- 2. compile --------------------------------------------------------------
# The bootloader's own idea of where the kernel goes, read out of the image it
# already boots rather than written down here.
LOAD_ADDR_DEC="$("$TOOLBIN/mkbootimg" --info "$STOCK" 2>&1 | awk '$1=="kernel_addr"{print $2}')"
[ -n "$LOAD_ADDR_DEC" ] || { echo "could not read kernel_addr from $STOCK" >&2; exit 1; }
LOAD_ADDR="$(printf '0x%x' "$LOAD_ADDR_DEC")"

"$KRC" --asm-strict --freestanding --emit=image --image-header \
       --arch=arm64 --target=none \
       "--stack-top=$STACK_TOP" "--load-addr=$LOAD_ADDR" \
       -o "$OUT/begonia_image.bin" "$APEX/$SRC"

# BUILT HERE, NOT BAKED BY HAND. krc.arx and kr.arx are megabyte artifacts with
# a bootstrap behind them and are treated as inputs; batload is four kilobytes
# of source in this repository, so leaving it as a file somebody once produced
# would mean a fresh clone silently losing `bat load` with nothing to say why.
if [ -f "$APEX/progs/batload.kr" ]; then
    "$KRC" --asm-strict --arch=arm64 --target=none --emit=arx \
           -o "$OUT/batload_begonia.arx" "$APEX/progs/batload.kr" >/dev/null
fi

# --- 3. lay out the payload --------------------------------------------------
"$TOOLBIN/begoniapack" "$OUT/begonia_image.bin" "$LOAD_ADDR" "$OUT/Image" "${PACKARGS[@]}"

# --- 3b. the boot stack's headroom -------------------------------------------
# THE LAST BLOB IS CHECKED AGAINST NOTHING ELSE. begoniapack refuses a blob that
# runs into the next slot, but self_begonia.kr is the last slot and the next
# thing above it is the boot stack, growing DOWN from STACK_TOP toward it. A
# payload that grows into the stack does not fail to build or to boot: the
# first deep call chain writes its frames over the end of the compiler source,
# and the symptom is an on-phone self-compile that fails on a corrupt input.
# It is not hypothetical arithmetic: the KernRift re-pin (krc-repin) grew that
# source from 3.55 to 4.07 MB, which took the gap from 2.48 to 1.99 MiB, and
# beg_sh_exec alone has a ~203 KiB frame.
#
# 1 MiB is the stated budget: five beg_sh_exec-sized frames. IT IS AN
# UNMEASURED FLOOR, not a measured depth -- nothing on this board records how
# deep the boot stack actually goes (a high-water mark would need a kernel
# change: fill the gap with a pattern at boot and report the lowest touched
# address). Raise it if a deeper path appears, never lower it to pass.
STACK_BUDGET=$((1024 * 1024))
PAY_END=$(( LOAD_ADDR + $(stat -c%s "$OUT/Image") ))
HEADROOM=$(( STACK_TOP - PAY_END ))
printf '%-30s 0x%x .. 0x%x = %d B (budget %d B)\n' "stack headroom:" "$PAY_END" "$STACK_TOP" "$HEADROOM" "$STACK_BUDGET"
if [ "$HEADROOM" -lt "$STACK_BUDGET" ]; then
    echo "build-begonia-boot: the payload ends $HEADROOM B below the stack top 0x$(printf '%x' "$STACK_TOP")," >&2
    echo "  under the $STACK_BUDGET B budget -- the boot stack would grow into self_begonia.kr." >&2
    echo "  Move STACK_TOP (and begonia_heap above it), or shrink a blob. Refusing." >&2
    exit 1
fi

# --- 4. the MMU ABI check ----------------------------------------------------
# See the note at the top of this file for why this one is still Python.
if [ -f "$APEX/tools/check_mmu_abi.py" ]; then
    if ! python3 "$APEX/tools/check_mmu_abi.py" "$OUT/begonia_image.bin" | sed 's/^/  /'; then
        echo "MMU ABI check failed -- refusing to build a phone image" >&2
        exit 1
    fi
fi

# --- 5. placement, checked against an image that booted ----------------------
# THE SYMPTOM IS UNREADABLE, which is why this is checked rather than trusted.
# A wrong placement flag lets the bootloader put a non-relocatable image
# anywhere, and the result on a phone with no console is a splash screen that
# never changes -- identical to a crash, a hang and a wrong framebuffer address.
# Two flash cycles went to that before it was found by diffing against an image
# that had worked.
#
# The reference kernel is gzip'd, so this reads it with the SYSTEM gunzip. That
# is deliberate: this is a check, not a build step, and an outside decoder is a
# better witness here than our own encoder's inverse would be.
if [ -f "$REFERENCE" ]; then
    RINFO="$("$TOOLBIN/mkbootimg" --info "$REFERENCE" 2>&1)"
    ROFF="$(awk '$1=="kernel_offset"{print $2}' <<<"$RINFO")"
    RSZ="$(awk '$1=="kernel_size"{print $2}' <<<"$RINFO")"
    dd if="$REFERENCE" of="$OUT/.refkernel" bs=1 skip="$ROFF" count="$RSZ" \
       status=none
    if head -c2 "$OUT/.refkernel" | od -An -tx1 | grep -q '1f 8b'; then
        gunzip -c "$OUT/.refkernel" > "$OUT/.refkernel.raw" 2>/dev/null || true
    else
        cp "$OUT/.refkernel" "$OUT/.refkernel.raw"
    fi
    read_u64 () { od -An -tu8 -j"$2" -N8 "$1" | tr -d ' '; }
    REF_TO="$(read_u64 "$OUT/.refkernel.raw" 8)"
    REF_FL="$(read_u64 "$OUT/.refkernel.raw" 24)"
    OUR_TO="$(read_u64 "$OUT/Image" 8)"
    OUR_FL="$(read_u64 "$OUT/Image" 24)"
    rm -f "$OUT/.refkernel" "$OUT/.refkernel.raw"
    if [ "$REF_TO" != "$OUR_TO" ] || [ "$REF_FL" != "$OUR_FL" ]; then
        printf 'placement mismatch against %s\n' "$(basename "$REFERENCE")" >&2
        printf '  text_offset: ours 0x%x vs working 0x%x\n' "$OUR_TO" "$REF_TO" >&2
        printf '  flags:       ours 0x%x vs working 0x%x\n' "$OUR_FL" "$REF_FL" >&2
        printf '  That image booted on this handset. Ours would not be placed\n' >&2
        printf '  the same way, and the failure is invisible: the splash stays.\n' >&2
        exit 1
    fi
    printf 'placement verified against %s: text_offset 0x%x, flags 0x%x\n' \
        "$(basename "$REFERENCE")" "$OUR_TO" "$OUR_FL"
else
    echo "WARNING: no reference image at $REFERENCE; placement is UNCHECKED" >&2
fi

# --- 6. gzip, ours -----------------------------------------------------------
# LK gunzips its kernel or it bootloops, so this is on the critical path.
"$TOOLBIN/krgzip" < "$OUT/Image" > "$OUT/kernel.gz"

# THE ROUND TRIP IS CHECKED ON EVERY BUILD, by a decoder that is not ours. A bad
# boot image shows a splash forever with nothing to read, so it is worth a
# second of certainty here rather than a flash cycle to find out.
if ! gzip -t "$OUT/kernel.gz" 2>/dev/null; then
    echo "our gzip output does not pass gzip -t -- refusing to build" >&2
    exit 1
fi
if ! gunzip -c "$OUT/kernel.gz" | cmp -s - "$OUT/Image"; then
    echo "our gzip output does not decompress to the payload -- refusing" >&2
    exit 1
fi

# --- 7. repack ---------------------------------------------------------------
STEM="$(basename "$SRC" .kr)"
if [ "$STEM" = "begonia" ]; then
    IMG="$OUT/boot_apexrift_begonia.img"
else
    IMG="$OUT/boot_apexrift_$STEM.img"
fi
"$TOOLBIN/mkbootimg" "$STOCK" "$OUT/kernel.gz" "$IMG"

printf '%-30s %s\n' "source:"    "$(basename "$SRC")"
printf '%-30s %s\n' "load addr:" "$LOAD_ADDR (stock kernel_addr)"
printf '%-30s %s\n' "stack top:" "$STACK_TOP"
printf '%-30s %s B\n' "payload:"  "$(stat -c%s "$OUT/Image")"
printf '%-30s %s B\n' "gzip:"     "$(stat -c%s "$OUT/kernel.gz")"
printf '%-30s %s (%s B)\n' "boot image:" "$IMG" "$(stat -c%s "$IMG")"
