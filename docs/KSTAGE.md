# Staged kernels, and the fallback when one does not work

A machine boots the kernel on its own disk, and if that kernel does not reach its
shell, the one that booted it comes back and stays. This exists on both
architectures. The handset half is documented with the rest of the handset, in
[PHONE.md](PHONE.md) under "One jump per FAILURE". This page covers x86_64
(`arch/x86_64/x86_kstage.kr`, `arch/x86_64/x86_wdt_esb.kr`) and what differs
from begonia.

## The commands

| command | does |
|---|---|
| `kstage <file>` | copy a multiboot kernel to `/staged.img`, removing any arm record |
| `kstage arm` | write `/staged.arm`: a magic, and the FNV-1a and length of the bytes **read back off the disk** |
| `kstage disarm` | remove the arm record; this kernel boots and stays |
| `kstage status` | the latch, both stamps, the watchdog, and what is armed |
| `kstage retry` | clear the latch (`/staged.jump`) by hand |

All but `status` and `retry` refuse on the RAM disk (E328). An image staged there
is gone at the next reset, and `kstage arm` would report a machine armed to boot
a file that will not exist.

## The safety argument, and where x86_64 gets each piece

**The arm record names bytes, not a filename.** At boot the loader reads
`/staged.img` and enters it only if its length and FNV-1a match the record
(E333 otherwise). Arming proved the bytes were good then; the boot proves they
are good now. Re-staging removes the record, and overwriting the image under the
same name is refused. The gate does exactly that with `cat`.

**One jump, and a latch on the disk.** Immediately before the jump the loader
writes `/staged.jump` (a magic and its own build stamp) and reads it back. If
the latch does not land, it refuses to jump (E334), because a jump with no
latch behind a watchdog is a boot loop.

**The latch was a word in RAM first, as begonia's is, and that was wrong here.**
Under SeaBIOS, RAM survives a guest reset: a word stored with `mw` before
`reboot` read back after it. Under OVMF at `-m 2048`, the same word read back
`0xFFFFFFFF` and the crash record called the boot `CLOBBERED`. With a RAM latch
on UEFI, a staged kernel that hangs is reset by the watchdog, the latch is gone,
and the loader enters it again every thirty seconds. The disk is the one thing
both firmware paths leave alone, and the volume is mounted read-write at boot
anyway. The cost is that a power cycle no longer clears the latch;
`kstage retry` does.

**Which kernel is asking.** The loader records its own build-stamp FNV beside the
latch. Both kernels that find the latch set refuse to jump, and they say
different things:

* recorded stamp ≠ mine: `[kstage] this is the staged kernel`. On x86_64,
  `kst_arrived` clears the latch just before the shell or window manager starts
  and leaves `/staged.arm` in place, so the next boot enters it again (the gate's
  "every warm boot enters the staged kernel again" row). On begonia it is a
  **healthy verdict** that clears the latch **and spends the arm** — see below.
* recorded stamp = mine: `the staged image was entered and this kernel came
  back -- not trying again`. The latch stays until `kstage retry`.

## The arm is one-shot (changed 2026-09-25, begonia)

This section is begonia only (14391c7). The x86_64 arm is still sticky:
`kst_arrived` never removes `/staged.arm`; only `kstage disarm` or re-staging
does.

An arm used to be **sticky**: the PMIC bit survives a cold boot, only the DRAM
latch was cleared on success, and so an armed handset entered the staged image
on *every* cold boot until somebody typed `kstage disarm`.

**What that cost.** A staged image whose USB TX queue wedged still reached its
shell and still passed its health checks — the buffered boot log drains the
instant the host attaches, so bytes genuinely flowed, and the queue stopped
afterwards. Good verdict, latch cleared, arm still set. Every power cycle
re-entered the same mute kernel, down the one console that could have been used
to stop it. Three power cycles and a 150-second gapless capture said the same
thing: the whole boot log in a burst, then nothing.

**Now**: `kstage_arrived` clears the PMIC bit as well as the latch, and checks
that the write took (**366**, `E_KSTAGE_DISARM`). A staged image that proves
itself is consumed; the next boot runs the flashed image, which is the one an
operator chose and can replace with fastboot.

**Making a kernel persistent is therefore flashing it, or promoting it into a
known-good slot.** Those paths exist and say what they do. Automatic entry stays
for what it is actually good for — a fallback when the running image is unfit —
and `fb_try_good` decides that on its own evidence rather than on an arm nobody
cleared.

**A failed staged image is unchanged.** Its latch is *not* cleared (the verdict
was BAD, so `kstage_arrived` never runs), the reset lands in the flashed kernel,
and the set latch stops it from being entered again until a cold boot. **It is not
put in `bad.lst`**: `fb_settle` needs the target record, and the jumped kernel took
that record as its first act. Only an image that died before reaching `main` is
listed, because then the record is still there for the flashed kernel.

## The console can fail after it has passed

`beg_hl_eval_usb` used to answer PASS the moment the TX ring drained. That is
"bytes flowed once", which is not the property — the property is that the
console is still carrying traffic when the boot is judged.

It now **latches** the drain as evidence and **holds** its answer until
`BEG_HL_USB_SETTLE` (15 s, inside the check's own 20 s deadline), then asks
`mtu3_tx_wedged()`. A queue that has outlived both stages of the driver's
recovery is **HL_FAIL**, not UNKNOWN: only FAIL reaches a BAD verdict, and only
a BAD verdict resets a jumped kernel into the flashed one. UNKNOWN would be a
handset that notices it has gone mute and does nothing about it.

A healthy boot pays the extra seconds and nothing else; the deadline has not
moved. `hl_should_act` still requires `beg_jumped()`, so a BAD verdict on the
*flashed* kernel stays put rather than starting a reset loop — there is nothing
better to go to.

Two unstamped images compare equal, so a swap between them reads as failed. That
is degenerate, and it fails in the safe direction. `run.sh` and the gate stamp
every image with `tools/stamp-image.py`.

**The watchdog is new on x86_64, and arming it found a map bug.** On the UEFI
path the identity map was sized from RAM plus the framebuffer, so at 2 GiB the
6300ESB's BAR (0x800C6000) was unmapped: `md` on it page-faulted, and the loader,
which arms the watchdog before the IDT exists, hung silently with no jump and no
reset. Every driver here assumes "the identity map stops at 4 GiB", which only
the multiboot stub made true. `uefi_build_page_tables` now maps at least 4 GiB,
which covers every 32-bit BAR at a cost of 12 KiB of tables.

Without a watchdog at all, a staged kernel that hangs stays hung until someone
presses reset. The latch still holds across that reset, but
the loader would be claiming a recovery it cannot make on its own. The Intel
6300ESB (PCI 8086:25AB) is a real southbridge part, and QEMU emulates it with
`-device i6300esb -action watchdog=reset`. The loader arms it for 30 s just
before the jump. The staged kernel stops it in `kst_arrived`, called right
before the shell or window manager starts. The lock bit is never set, because
lock makes enable sticky until reset and the staged kernel has to be able to
stop what it inherited. With no 6300ESB present, `kstage arm` and the loader
both say so and carry on.

The register sequence (the 0x80/0x86 unlock before every BAR write, preloads in
milliseconds at the 1 kHz scale, reboot enabled by bit 5 of config 0x60 being
**clear**) comes from QEMU's `hw/watchdog/wdt_i6300esb.c` and Linux's
`drivers/watchdog/i6300esb.c`. The two agree.

## What the gate proves

`test.sh`, "kstage: a staged kernel, its watchdog, and the fallback". Kernel A
boots from `-kernel` with B (healthy, stamped differently) and H (prints its
build line, then spins) in `/bin`, on a virtio disk, with the 6300ESB:

* **success chain**: stage B, arm, reboot, and B runs, stops the watchdog and
  clears the latch. Reboot again and B runs again (the handset once alternated
  between kernels at exactly this point). Each staged boot is left alone for 40 s,
  longer than the watchdog. Exactly three boots of A is the only thing that
  catches a staged kernel that forgot to stop it.
* **fallback**: stage H, arm, reboot. H is entered once, the watchdog resets the
  machine, and A comes back, identifies itself as the kernel that jumped, and does
  not enter H again. `kstage retry` clears the latch.
* **power cycle**: a new QEMU process on the same disk after the fallback still
  refuses, and still does not enter H. This is the row a RAM latch fails.
* **refusals**: an image overwritten after arming (E333, nothing entered), a
  non-kernel (E329), disarm, and both commands on the RAM disk (E328).
* **UEFI**: the same fallback under OVMF at `-m 2048`. The watchdog arms, H is
  entered once, and after the watchdog reset and one more reboot, the UEFI kernel
  still refuses.

Not covered: E334. A latch that fails to write needs a disk that fails a write,
and nothing in this gate can make one without a fault injector in the block
layer.

Every one of these was mutated in a copy of the tree, and each mutation turned the
section red:

| mutation | what caught it |
|---|---|
| the staged kernel does not clear the latch | B entered once, not twice; H never entered |
| the latch is cleared whatever the stamp says | H entered twice across the warm reboot |
| no watchdog armed before the jump | the hang never came back (6 rows) |
| the staged kernel does not stop the watchdog | 5 boots of A instead of 3: a healthy B reset |
| the checksum is not checked at boot | the overwritten image was entered |
| the RAM disk accepted | no E328 |
| the latch is never set | B entered itself 1489 times in one session |
| a non-kernel is staged | no E329 |
| the loader forgets its own latch at boot (a RAM latch across a power cycle) | H entered on the warm reboot and on the cold boot |
| the UEFI identity map sized from RAM alone | no watchdog, no jump, no fallback: 4 UEFI rows |

The first run of the latch-without-stamp mutation was caught only by a status
line. Its real consequence is a boot loop, so the row that now catches it is the
behavioural one: a warm reboot after the fallback, and H counted.
