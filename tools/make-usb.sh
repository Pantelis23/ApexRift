#!/bin/bash
# Make a USB stick that boots ApexRift on a real UEFI PC.
#
#     tools/make-usb.sh /dev/sdX [--yes] [--no-diag]
#
# ERASES THE WHOLE STICK. It becomes one GPT partition, a FAT32 EFI System
# Partition, holding EFI/BOOT/BOOTX64.EFI (the kernel), kernel.img (the hot
# swap target) and the /bin programs (krc.arx, kr.arx) -- exactly the tree
# `./run.sh` hands to OVMF, built by `./run.sh esp`. Removable media boots from
# EFI/BOOT/BOOTX64.EFI with no boot entry, so nothing on the PC's own disk is
# touched: pick the stick once from the firmware's boot menu.
#
# IT BUILDS FROM HEAD, NOT THE WORKING TREE. The source is a `git archive` of
# the last commit, so half-finished edits never end up on a stick, and the
# kernel's build id (`ver`) names a commit that exists.
#
# BOOT DIAGNOSTICS ARE ON BY DEFAULT. The kernel is stamped "+diag", which
# makes it print what it found through the firmware's own text output, pause
# 10 s, and then draw a strip of progress blocks along the bottom of the screen
# (core/bootdiag.kr) -- because a PC with no serial port otherwise shows
# nothing until the console is up, and a boot that stops earlier looks like a
# black screen whatever stopped it. --no-diag builds the plain kernel.
#
# RUN IT AS YOURSELF. The build runs as you; only the disk steps (wipefs,
# sfdisk, mkfs, mount, copy, umount) go through sudo, which asks for your
# password once.
#
# IT REFUSES ANYTHING THAT IS NOT A REMOVABLE USB DISK, and anything bigger
# than 256 GB, so a typo cannot reach the internal drive. It then shows the
# model and size and wants you to type the device name back (--yes skips that).
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEV=""
YES=0
DIAG="+diag"
for a in "$@"; do
    case "$a" in
        --yes) YES=1 ;;
        --no-diag) DIAG="" ;;
        -h|--help) sed -n '2,30p' "$0" | sed 's/^# \?//'; exit 0 ;;
        /dev/*) DEV="$a" ;;
        *) echo "make-usb: unknown argument '$a'" >&2; exit 2 ;;
    esac
done
[ -n "$DEV" ] || { echo "usage: $0 /dev/sdX [--yes] [--no-diag]   (lsblk -o NAME,TRAN,RM,SIZE,MODEL)" >&2; exit 2; }
[ -b "$DEV" ] || { echo "make-usb: $DEV is not a block device" >&2; exit 1; }

# --- is it really a USB stick? ------------------------------------------------
TYPE="$(lsblk -dno TYPE "$DEV")"
TRAN="$(lsblk -dno TRAN "$DEV" | tr -d ' ')"
RM="$(lsblk -dno RM "$DEV" | tr -d ' ')"
BYTES="$(lsblk -dbno SIZE "$DEV" | tr -d ' ')"
MODEL="$(lsblk -dno VENDOR,MODEL "$DEV" | sed 's/  */ /g;s/^ //;s/ $//')"
[ "$TYPE" = disk ] || { echo "make-usb: $DEV is a $TYPE, not a whole disk (use /dev/sdX, not /dev/sdX1)" >&2; exit 1; }
[ "$TRAN" = usb ]  || { echo "make-usb: $DEV is on '$TRAN', not usb -- refusing" >&2; exit 1; }
[ "$RM" = 1 ]      || echo "make-usb: note: $DEV does not report itself removable (some USB SSDs don't)"
[ "$BYTES" -le $((256*1000*1000*1000)) ] || { echo "make-usb: $DEV is over 256 GB -- refusing" >&2; exit 1; }
# The disk holding / is never a candidate, whatever it is attached by.
ROOTDISK="$(lsblk -no PKNAME "$(findmnt -no SOURCE /)" 2>/dev/null || true)"
[ "/dev/$ROOTDISK" != "$DEV" ] || { echo "make-usb: $DEV holds / -- refusing" >&2; exit 1; }

echo "target: $DEV  $MODEL  $((BYTES/1000/1000)) MB"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$DEV" | sed 's/^/    /'
if [ "$YES" -eq 0 ]; then
    printf 'EVERYTHING on it will be erased. Type %s to continue: ' "$DEV"
    read -r ans
    [ "$ans" = "$DEV" ] || { echo "make-usb: not confirmed, nothing done"; exit 1; }
fi

# --- build from HEAD ------------------------------------------------------------
# The same toolchain resolution run.sh uses, resolved HERE because the archive
# has neither ci/.krc nor a ../KernRift beside it.
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || { echo "make-usb: no krc found (set KRC=...)" >&2; exit 1; }
KRTREE="${KERNRIFT:-$DIR/ci/.krc/kernrift}"
[ -f "$KRTREE/build/krc.kr" ] || KRTREE="$(cd "$DIR/../KernRift" 2>/dev/null && pwd || true)"

W="$(mktemp -d)"
MNT=""
cleanup() {
    if [ -n "$MNT" ] && mountpoint -q "$MNT"; then sudo umount "$MNT" || true; fi
    [ -n "$MNT" ] && rmdir "$MNT" 2>/dev/null || true
    rm -rf "$W"
}
trap cleanup EXIT

HEADID="$(git -C "$DIR" rev-parse --short HEAD)"
git -C "$DIR" diff --quiet HEAD || echo "make-usb: note: uncommitted changes are NOT included (building $HEADID)"
mkdir "$W/src"
git -C "$DIR" archive HEAD | tar -x -C "$W/src"
echo "building $HEADID with $KRC"
# The stamp has 31 bytes and run.sh appends "+swap" for the hot-swap image, so
# the date is the short form: yymmdd-HHMM-<7 hex>+diag+swap is 29.
STAMP="$(date +%y%m%d-%H%M)-$HEADID$DIAG"
[ $(( ${#STAMP} + 5 )) -le 31 ] || { echo "make-usb: stamp '$STAMP' too long for +swap" >&2; exit 1; }
if ! APEX_STAMP="$STAMP" KRC="$KRC" KERNRIFT="$KRTREE" \
        bash "$W/src/run.sh" esp >"$W/build.log" 2>&1; then
    cat "$W/build.log" >&2
    echo "make-usb: the build failed; the stick has not been touched" >&2
    exit 1
fi
grep '^\[run\] ESP built' "$W/build.log" || true
ESP="$W/src/build-esp"
[ -s "$ESP/EFI/BOOT/BOOTX64.EFI" ] || { echo "make-usb: the build produced no BOOTX64.EFI" >&2; exit 1; }
ls -l "$ESP/EFI/BOOT" | sed 's/^/    /'

# --- the disk -------------------------------------------------------------------
echo "erasing and partitioning $DEV (sudo)"
for p in $(lsblk -lnpo NAME "$DEV" | tail -n +2); do
    if findmnt -rno TARGET -S "$p" >/dev/null; then sudo umount "$p"; fi
done
sudo wipefs -a -q "$DEV"
# One partition, the whole stick, type EF00 (EFI System), from 1 MiB.
echo 'label: gpt
start=1MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="APEXRIFT"' | sudo sfdisk -q "$DEV"
sudo partprobe "$DEV" 2>/dev/null || true
sudo udevadm settle 2>/dev/null || true
PART="$(lsblk -lnpo NAME "$DEV" | sed -n 2p)"
[ -b "$PART" ] || { echo "make-usb: no partition appeared on $DEV" >&2; exit 1; }
sudo mkfs.vfat -F 32 -n APEXRIFT "$PART" >/dev/null

MNT="$(mktemp -d)"
sudo mount "$PART" "$MNT"
sudo cp -r "$ESP/EFI" "$MNT/"
sync
echo "on the stick:"
find "$MNT" -type f -printf '    %P  %s bytes\n'
sudo umount "$MNT"
echo
echo "done: $DEV boots ApexRift $HEADID. Unplug it, plug it into the PC, and"
echo "pick the USB entry from the firmware boot menu (Secure Boot must be off)."
