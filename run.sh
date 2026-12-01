#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Interactive ApexRift, on either firmware path.
#
#   ./run.sh                 UEFI  + window   (the default, and the direction)
#   ./run.sh serial          UEFI  + serial console in this terminal
#   ./run.sh legacy          multiboot + window
#   ./run.sh legacy serial   multiboot + serial
#
#   ./run.sh pcap            also write every frame to apexrift.pcap
#   ./run.sh nonet           no NIC at all
#   ./run.sh fwcfg           ALSO ship /bin over fw_cfg (see below)
#   ./run.sh nodisk          no virtio disk: the RAM ramdisk, nothing persists
#   ./run.sh esp             build build-esp/ (UEFI) and stop; no QEMU. This is
#                            what tools/make-usb.sh copies onto a USB stick
#
# Arguments may come in any order. Quit: close the window, or Ctrl-A then X.
#
# HOT SWAPPING A KERNEL IS SET UP ON BOTH PATHS. A second image is built from
# this same source, stamped differently, and staged as /bin/kernel.img, so:
#
#     apex > kexec /bin/kernel.img go
#
# and the `[build]` line the new kernel prints on its way up is a DIFFERENT id
# from the one this session started with. `ver` prints the same string for
# anybody who has a prompt in front of them.
#
# The stamp is what makes that a measurement. `boot=N state=warm` on the [mem]
# line says a swap happened but not which image is running, and it does not
# even say that much across firmwares: a UEFI host derives its crash-record
# base from the firmware memory map, a multiboot target uses 0x02000000, so a
# UEFI -> multiboot swap always reports `boot=1 state=cold`.
#
# SWAPS CHAIN ON BOTH PATHS, because /bin lives on the virtio disk below and
# the target re-probes it. Files written in one session are still there after a
# reboot AND after a swap across firmwares.
#
# `kexec self go` (legacy only) re-enters THIS image and swaps nothing; it
# tests the transition, not the swap. Under UEFI it refuses and says why -- a
# PE image has no multiboot header to re-enter through.
#
# THE WINDOW SURVIVES A SWAP, on both paths. It did not always: a UEFI-booted
# kernel draws on the GOP framebuffer the firmware published, and the multiboot
# kernel it swaps to probed for QEMU's ramfb, did not find one, and fell back to
# the text console -- so the window froze on the last frame anybody painted
# while the new kernel talked on serial, which looks exactly like a hang and is
# not one. core/handoff.kr fixes it: the outgoing kernel leaves the
# framebuffer's address, size and pitch in a checksummed block and the incoming
# one picks it up, prints `[gfx] framebuffer handed over ...` and paints there.
#
# Measured by screendump, not by the absence of complaints: after the swap the
# desktop is the NEW kernel's -- an empty prompt where the typed `kexec` was,
# and a System Monitor reporting the target's own RAM figure rather than the
# host's.
#
# UEFI IS THE DEFAULT because legacy/CSM is what produced the display and GPU
# trouble on real hardware. Under UEFI the console is the GOP framebuffer, the
# memory map is the firmware's own, and there is no CSM VGA emulation involved.
# The legacy path stays because `qemu -kernel` is a faster dev loop and it is
# what test.sh drives.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"

# The PINNED toolchain, not a working tree: what is built here should be what
# the gate and CI build. Override with KRC=... deliberately.
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc

FW=uefi
CONSOLE=window
NETMODE=on
FWCFGMODE=off
DISKMODE=on
ESPONLY=0
for a in "$@"; do
    case "$a" in
        uefi)   FW=uefi ;;
        legacy|bios|csm) FW=legacy ;;
        serial) CONSOLE=serial ;;
        window) CONSOLE=window ;;
        pcap)   NETMODE=pcap ;;
        nonet)  NETMODE=off ;;
        fwcfg)  FWCFGMODE=on ;;
        disk)   DISKMODE=on ;;
        nodisk) DISKMODE=off ;;
        esp)    FW=uefi; ESPONLY=1 ;;
        *) echo "usage: $0 [uefi|legacy] [window|serial] [pcap|nonet] [fwcfg] [nodisk] [esp]" >&2; exit 2 ;;
    esac
done

SRC="$DIR/kernel.kr"

# THE BUILD ID, so the two kernels can be told apart. Patched into the compiled
# image by tools/stamp-image.py rather than written into the source, which is
# what tools/build-begonia-boot.sh does -- that leaves the tree dirty on every
# build and this script is run dozens of times an hour.
# APEX_STAMP overrides it for a copy with no .git (tools/make-usb.sh builds
# from a `git archive`, and would otherwise stamp "nogit").
STAMP="${APEX_STAMP:-$(date +%Y%m%d-%H%M%S)-$(git -C "$DIR" rev-parse --short HEAD 2>/dev/null || echo nogit)}"
SWAPIMG="$DIR/build-swap.img"
OVMF_CODE="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
OVMF_VARS="${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"

# --- the programs that live in /bin ------------------------------------------
#
# Both are upstream source concatenated with tools/krc_shim.kr, which is what
# turns a hosted KernRift program into an ARX container: it redirects
# write/file_*/alloc/exit onto int 0x80. Skipped without complaint when the
# KernRift tree is not beside us -- run.sh must still boot a bare machine.
BUNDLE=()
FWCFG=()
KRTREE="${KERNRIFT:-$DIR/ci/.krc/kernrift}"
[ -f "$KRTREE/build/krc.kr" ] || KRTREE="$(cd "$DIR/../KernRift" 2>/dev/null && pwd || true)"
if [ -n "$KRTREE" ] && [ -d "$KRTREE" ]; then
    OUT="$DIR/build-bin"; mkdir -p "$OUT"
    for prog in krc:build/krc.kr kr:build/kr-runner.kr; do
        name="${prog%%:*}"; rel="${prog#*:}"
        make -s -C "$KRTREE" "$rel" >/dev/null 2>&1 || true
        [ -f "$KRTREE/$rel" ] || continue
        cat "$KRTREE/$rel" "$DIR/tools/krc_shim.kr" > "$OUT/${name}_arx.kr"
        if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$OUT/${name}_arx.kr" \
                 -o "$OUT/$name.arx" >/dev/null 2>&1; then
            BUNDLE+=("$name=$OUT/$name.arx")
            FWCFG+=(-fw_cfg "name=opt/bin/$name,file=$OUT/$name.arx")
        else
            echo "[run] warning: $name.arx build failed; /bin/$name will be absent"
        fi
    done
fi

# fw_cfg IS OFF BY DEFAULT, AND WAS NEVER PASSED AT ALL. This array has been
# built on every run since the script was written and handed to QEMU on no path,
# which is the kind of dead code that reads as coverage.
#
# It is opt-in rather than simply switched on, because on THIS script's legacy
# path it is pure duplication: mkbundle has just appended the very same .arx
# files to the image, boot_autoload installs the bundle and then lets fw_cfg
# override it, and run.sh built both from the same source a second ago. The
# override exists so a developer can drop in a freshly built krc WITHOUT
# rebuilding the image -- a case this script does not create. Paying 1.2 MB of
# fw_cfg transfer per boot for a byte-identical result is not a default.
#
# `./run.sh fwcfg` is how the override path gets exercised interactively.
# NOT wired into the UEFI path on purpose -- see the ESP note further down.
[ "$FWCFGMODE" = on ] || FWCFG=()

# --- persistent storage -------------------------------------------------------
#
# A DISK, SO THE MACHINE HAS SOMEWHERE TO KEEP THINGS. Until this existed every
# run.sh session ran on the RAM ramdisk and lost the filesystem at power-off,
# which is a strange default for an OS that has had a virtio-blk backend for a
# while: bd_init already PREFERS a real disk over the ramdisk, and refuses to
# reformat a volume it does not recognise. So the first run creates the volume
# and every run after it keeps what was written -- including /bin.
#
# THAT IS ALSO WHAT MAKES A UEFI HOT SWAP SURVIVABLE. /bin reaches this kernel
# from the ESP, which the multiboot target it swaps to cannot read; but the
# target re-probes the same virtio disk and mounts the same volume, so
# /bin/kernel.img is still there afterwards and swaps chain on both paths.
#
# q35 IS WHY THIS IS `if=virtio` AND NOT A PCIe SLOT. core/virtio_blk.kr matches
# the TRANSITIONAL device (1af4:1001, registers in one I/O BAR) and deliberately
# ignores modern-only (1af4:1042), whose registers live behind PCI capabilities.
# A virtio-blk placed behind a PCIe root port defaults to disable-legacy=on and
# would not be found at all -- the kernel would fall back to the ramdisk and
# quietly lose persistence. Attached to pcie.0 like this, QEMU reports
# 1af4:1001 with `BAR0: I/O` -- checked with `info pci`, not assumed.
DISK="$DIR/build-disk.img"
DISKARGS=()
if [ "$DISKMODE" = on ]; then
    if [ ! -f "$DISK" ]; then
        qemu-img create -f raw "$DISK" 256M >/dev/null || exit 1
        echo "[run] created $DISK -- blank, so the kernel formats it on first boot"
    fi
    DISKARGS=(-drive "if=virtio,format=raw,file=$DISK")
else
    echo "[run] no disk: the RAM ramdisk, and nothing survives power-off"
fi

# --- the NIC ------------------------------------------------------------------
#
# BOTH FIRMWARE PATHS, EXPLICITLY. The legacy path passed no -net at all and so
# got QEMU's DEFAULT NIC -- which worked, but only because QEMU still adds one
# when nothing says otherwise; nothing in this script asked for it and a QEMU
# that stopped doing it would have taken the network away silently. The UEFI
# path passed `-net none`, so the default was the DIRECTION of this project and
# the one firmware with no network at all.
#
# That matters more than it sounds: everything the network and TLS stacks are
# reached through -- ping, arp, resolve, get, nettest, tcptest, dnstest,
# tlsclienttest, chaintest -- is compiled into the kernel on both paths. Only
# the wire was missing, and only under the firmware that ships.
#
# THE SAME SHAPE test.sh USES, so a bug reproduced here reproduces there: a user
# netdev and an e1000, QEMU's default MAC (52:54:00:12:34:56), which is the one
# the gate's `[nic] ... link=up` row matches.
NET=()
case "$NETMODE" in
on)   NET=(-netdev user,id=n0 -device e1000,netdev=n0) ;;
pcap) NET=(-netdev user,id=n0 -device e1000,netdev=n0
           -object "filter-dump,id=f0,netdev=n0,file=$DIR/apexrift.pcap")
      echo "[run] frames -> $DIR/apexrift.pcap" ;;
off)  NET=(-net none) ;;
esac

ACCEL=""
# KVM=off forces TCG even where /dev/kvm is usable (see the UEFI branch below
# for the one stall that needs it).
if [ "${KVM:-}" = off ]; then
    echo "[run] KVM=off: using TCG"
elif [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    ACCEL="-enable-kvm -cpu host"; echo "[run] KVM acceleration ON"
else
    echo "[run] KVM not accessible; using TCG (slower)"
fi

# PLAIN `stdio` WHEN STDIN IS NOT A TERMINAL. `mon:stdio` multiplexes the QEMU
# monitor onto the console, which is what makes Ctrl-A X work, so keep it for
# interactive use. But the mux STRANDS PIPED INPUT and does so silently: it
# holds a 32-byte ring per front end and only drains it when more input arrives
# or the guest reads the UART, so a short script lands entirely in the ring,
# stdin hits EOF, and the guest polls an empty port forever. That cost a whole
# false bug hunt into `kr`, which was never broken.
SERIAL="mon:stdio"
[ -t 0 ] || SERIAL="stdio"

case "$FW" in
legacy)
    # ITS OWN IMAGE, NOT apexrift.img. test.sh builds the gate's kernel under
    # that name and runs for ten minutes; this script bundles /bin into its
    # image, taking it from 1.4 MB to about 5 MB. Running the two together
    # therefore replaced the gate's kernel mid-run, and the failure was not a
    # build error but six rows deep: mkbundle refuses an image already past its
    # 2,359,296-byte pad, so `argv`, the bundle-window probe and the hostile
    # program could not be built, and the three SMEP rows that need them failed
    # as collateral. Nothing said "another process wrote your kernel".
    #
    # Measured, from a gate run that went 769/6 while ./run.sh legacy was open
    # in another terminal. Documented as "do not run these together" first,
    # which was the wrong fix: a shared path that only works if you remember is
    # not a working path.
    IMG="$DIR/build-legacy.img"
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
        --stack-top=0x3F0000 --load-addr=0x400000 "$SRC" -o "$IMG" || exit 1
    # THE SWAP TARGET IS A COPY OF THIS IMAGE, STAMPED DIFFERENTLY. Same source,
    # same bytes but for the stamp -- so a swap that comes up with the +swap id
    # proves the new image is running, and nothing else about the kernel changed
    # to muddy that. Copied BEFORE the bundle is appended: a bundle inside a
    # bundle would put a second ARSTAMP: in the file and stamp-image.py refuses
    # on two, which is the check doing its job rather than an inconvenience.
    #
    # /bin SURVIVES THE SWAP TWICE OVER on this path. It is on the disk, which
    # the target re-probes; and the bundle is loaded to 0x640000 while the copy
    # ends around 0x549000, so it is still in RAM and gets installed again.
    # Either alone is enough, which is why swaps chained here even before there
    # was a disk.
    cp "$IMG" "$SWAPIMG"
    python3 "$DIR/tools/stamp-image.py" "$SWAPIMG" "$STAMP+swap" || exit 1
    python3 "$DIR/tools/stamp-image.py" "$IMG" "$STAMP" || exit 1
    BUNDLE+=("kernel.img=$SWAPIMG")
    # Appended past the kernel and loaded with it, because the multiboot header
    # sets load_end_addr = 0. See tools/mkbundle.py.
    [ ${#BUNDLE[@]} -gt 0 ] && { python3 "$DIR/tools/mkbundle.py" "$IMG" "${BUNDLE[@]}" || exit 1; }
    echo "[run] legacy multiboot"
    echo "[run] hot swap: kexec /bin/kernel.img go   (target build $STAMP+swap)"
    if [ "$CONSOLE" = serial ]; then
        # shellcheck disable=SC2086
        exec qemu-system-x86_64 $ACCEL -m 1024 -display none \
            "${NET[@]}" "${DISKARGS[@]}" "${FWCFG[@]}" -serial "$SERIAL" -kernel "$IMG"
    fi
    # shellcheck disable=SC2086
    exec qemu-system-x86_64 $ACCEL -m 1024 -device ramfb -vga none \
        "${NET[@]}" "${DISKARGS[@]}" "${FWCFG[@]}" -serial "$SERIAL" -kernel "$IMG"
    ;;
uefi)
    [ "$ESPONLY" -eq 1 ] || for f in "$OVMF_CODE" "$OVMF_VARS"; do
        [ -r "$f" ] || { echo "[run] missing OVMF firmware: $f (apt install ovmf)" >&2; exit 1; }
    done
    ESP="$DIR/build-esp"
    rm -rf "$ESP"; mkdir -p "$ESP/EFI/BOOT"
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$SRC" \
        -o "$ESP/EFI/BOOT/BOOTX64.EFI" || exit 1
    python3 "$DIR/tools/stamp-image.py" "$ESP/EFI/BOOT/BOOTX64.EFI" "$STAMP" || exit 1
    # THE SWAP TARGET IS A MULTIBOOT IMAGE, EVEN HERE, and that is not a
    # shortcut. A UEFI-booted kernel can enter a multiboot target -- the
    # trampoline brings its own GDT and leaves long mode itself -- but it
    # cannot enter a PE: this kernel has already called ExitBootServices, and
    # an incoming --emit=uefi image would try to exit boot services a second
    # time with none to exit. That needs the handoff structure
    # docs/BOOT_PROTOCOL.md describes, not a bigger jump.
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
        --stack-top=0x3F0000 --load-addr=0x400000 "$SRC" -o "$SWAPIMG" || exit 1
    python3 "$DIR/tools/stamp-image.py" "$SWAPIMG" "$STAMP+swap" || exit 1
    #
    # THE TARGET KEEPS /bin, because /bin is on the DISK. It cannot read the
    # ESP -- that is the firmware's file protocol, which it has no access to --
    # and it carries no multiboot bundle either, so before there was a virtio
    # disk a UEFI -> multiboot swap was strictly one-way: the target came up
    # with an empty /bin and nothing to swap on with. It now re-probes the same
    # virtio-blk device and mounts the same volume, so /bin/kernel.img is still
    # there and swaps chain here exactly as they do on the legacy path.
    # Measured: two swaps in one session, the second reporting boot=2 warm, with
    # a file written in an EARLIER session under the other firmware still
    # readable afterwards.
    cp "$SWAPIMG" "$ESP/EFI/BOOT/kernel.img" || exit 1
    # Real hardware has no OVMF, so `esp` builds the boot files and stops
    # before the firmware check below would matter.
    [ "$ESPONLY" -eq 0 ] && cp "$OVMF_VARS" "$DIR/build-esp-vars.fd"

    # /bin IS STAGED ON THE ESP, and fw_cfg is deliberately NOT used here.
    #
    # The kernel reads these through the firmware's file protocol before
    # ExitBootServices, which is the only mechanism that works on real hardware:
    # mkbundle.py's appended payload needs multiboot's whole-file load, and
    # fw_cfg is a QEMU device. Passing fw_cfg would work under OVMF and would
    # mean the dev loop never exercises the path the hardware actually takes.
    for b in "${BUNDLE[@]}"; do
        cp "${b#*=}" "$ESP/EFI/BOOT/${b%%=*}.arx" || exit 1
    done
    if [ "$ESPONLY" -eq 1 ]; then
        [ ${#BUNDLE[@]} -eq 0 ] && echo "[run] note: /bin will be empty"
        echo "[run] ESP built: $ESP (build $STAMP)"
        exit 0
    fi
    # QEMU 10.2.x + KVM: a boot that sits at the firmware ~220 s and then prints
    # "failed to load Boot0002 ... Not Found" is QEMU losing a main-loop wakeup
    # for the ESP's AHCI reads (test.sh's nc_kvm_wake_args says how it was
    # measured); `KVM=off ./run.sh ...`, or simply re-running, gets past it.
    echo "[run] UEFI (OVMF), /bin staged on the ESP"
    echo "[run] hot swap: kexec /bin/kernel.img go   (target build $STAMP+swap)"
    [ ${#BUNDLE[@]} -eq 0 ] && echo "[run] note: /bin will be empty"
    QARGS=(-M q35 -m 4096 "${NET[@]}" "${DISKARGS[@]}"
           -drive "if=pflash,format=raw,unit=0,readonly=on,file=$OVMF_CODE"
           -drive "if=pflash,format=raw,unit=1,file=$DIR/build-esp-vars.fd"
           -drive "format=raw,file=fat:rw:$ESP")
    if [ "$CONSOLE" = serial ]; then
        # -vga none, deliberately: with a display device present OVMF publishes
        # GOP, the window manager claims it, and the serial console the user
        # asked for goes quiet at the desktop's first frame. With no GOP,
        # wm_init declines and the shell stays on this terminal.
        # shellcheck disable=SC2086
        exec qemu-system-x86_64 $ACCEL "${QARGS[@]}" -display none -vga none -serial "$SERIAL"
    fi
    # No `-vga none` here: OVMF needs a display device to publish GOP through,
    # and GOP is the console on this path.
    # shellcheck disable=SC2086
    exec qemu-system-x86_64 $ACCEL "${QARGS[@]}" -serial "$SERIAL"
    ;;
esac
