# ApexRift on a Redmi Note 8 Pro

The first physical machine this tree targets. Codename `begonia`, MediaTek MT6785,
1080x2340 panel, no accessible serial port.

## Where this stands today (2026-09-25)

**This page is a chronology and keeps its wrong turns**, so a sentence in the
middle of it describes where things stood at that point in the story. For the
current state, this table; for how it was arrived at, everything below it.

Display, touch, UFS storage, a USB console, **WiFi** (5 GHz, boot-time join),
**Bluetooth** to a serial port, programs at **EL0**, all eight cores startable,
staged kernels with a watchdog fallback, `vproc` and `temp` reading the PMIC,
and **ARSH** — an authenticated shell onto the handset over WiFi with the cable
idle. What is missing is a scheduler for *programs*: the kernel is not SMP-safe,
so exactly one core touches kernel state and the others forward to it. *Jobs*
have one since 2026-09-26 — a run queue the cores pull from (`core/sched.kr`,
`sched`, 186d3b9; see "The run queue" below).

## What runs there

`boards/begonia/begonia.kr` links only the architecture-neutral half of ApexRift — `core/arfs.kr`,
`core/blockdev.kr`, `core/blockdev_ram.kr`, `core/record.kr`, `std/fb.kr`, `std/font.kr` — and calls the
*same* `fstest()` and `errtest()` the x86_64 gate calls. `kernel.kr` is not there and will not be: it is
x86_64 to the bone (GDT, IDT, PS/2, VGA, port I/O, the UEFI thunks) and does not
compile for arm64 at all.

Build: `tools/build-begonia-boot.sh`. It reads `kernel_addr` and the header flags
out of the *stock* boot image rather than hardcoding them, lays the payload out
around its fixed-address blobs, gzips it (MediaTek's LK bootloops on a raw
`Image`), and repacks a stock Android boot image around the result.

**There is no Python on the path from source to phone.** There used to be, in
two places, and the second one was the problem: `tools/build_begonia_boot.py`
imported its boot-image packer out of `phone-os-project`, a tree that cannot be
vendored here because it holds a proprietary stock `boot.img`. A fresh clone
could compile a kernel it had no way to package. The three steps that matter
are now KernRift —

| step | tool |
|---|---|
| lay out the payload, stamp the arm64 header | `tools/begoniapack.kr` |
| gzip it | `tools/krgzip.kr` → `std/gzip.kr` |
| repack the Android boot image | `tools/mkbootimg.kr` |

— and each was proven by producing a **byte-identical** artifact to the Python
it replaced, end to end, before the Python was deleted. `APEX_BUILD_STAMP` fixes
the build id so that comparison is repeatable; with it, the same source produces
the same bytes.

The gzip parses each block as a shortest path over the input, priced by the
Huffman code lengths it will actually emit, and cuts blocks where cutting prices
lower — **1,616,196 bytes against zlib -9's 1,691,927**, 4.5% smaller, in the
same format any `gunzip` reads. It costs about forty times zlib's time (24 s for
the 13.5 MB payload), which is the right trade for something that runs once per
build and saves those bytes on every boot. The build round-trips its own output
through the system `gunzip` before writing the image, because a bad boot image
shows a splash forever with nothing to read.

One Python file is left anywhere near this path: `tools/check_mmu_abi.py`, which
disassembles the built image to prove the MMU register writes still receive
their value in `x0`. It is a *check* on the artifact, not a step that builds it
— nothing it does ends up in the image — and porting it needs an arm64 decoder,
which this tree already has in `tools/a64emu.kr`.

## It works. What actually stopped it: the alpha channel

**ApexRift renders on the panel and its self-tests pass on the handset**: `blockdev`
ok, `fstest` ok, `errtest` ok, `SELFTEST OK`, and the wide green band that is only
painted when `fail == 0`. The same `fstest()` and `errtest()` the x86_64 gate runs.

The bug that cost five flash cycles was one byte:

```
BEG_BG = 0x00202060      // invisible
BEG_BG = 0xFF202060      // visible
```

MediaTek's LK leaves its overlay layer configured with **per-pixel alpha blending
enabled**, and nothing reprograms it after handover. A pixel with `A = 0x00`
composites away regardless of its RGB. So every store landed, at the right
address, through a correct mapping, at the right stride — and the panel showed
nothing. The pixel format is `0xAARRGGBB` in the word.

Every colour in this tree had a zero top byte, and so did all four diagnostic
probes, which is why no experiment ever contradicted it. The reference project
(`phone-os-project`) writes `0xFF……` in every fill, band and glyph without
exception, so the zero-alpha case had never once been exercised on the hardware.

**If nothing appears on this panel, check alpha first.**

## What was NOT the problem

Recording these because each one consumed a flash cycle, and three of them are
things this document previously asserted as fact:

- **The framebuffer address was always correct.** `0x7E605000` with the calibrated
  scanout offset `0x269C50`. Confirmed from rooted Android:
  `/proc/device-tree/chosen/atag,videolfb-fb_base_l` = `0x7E605000`,
  `-vramSize` = `0x17E8000`. The device-tree discovery in `arch/arm64/fdt.kr` was written on
  the inference that the hardcode was wrong on this unit. It wasn't. That
  measurement was available over adb the whole time and should have come first.
- **The stride is `1080*4 = 4320`, not 4352.** `/sys/kernel/debug/mtkfb` reports
  `linebytes=4352`, but that describes *Android's* framebuffer, configured by the
  Linux driver — not the buffer LK leaves us. The calibration that produced
  readable text used 4320, and a 32-byte-per-line error would have sheared it by
  3.4 rows over 466 lines.
- **The panel is DSI *video* mode**, not command mode. The DISP driver logs
  `dsi stop: brust mode(vdo mode lcm)` and `cmd/video mode=1`. The `dsi_cmd` in
  `atag,videolfb-lcmname` is a stale default naming a different panel; the real
  one is `csot_fhd_nt36672a_dsi_vdo_lcm_drv`. So scanout is continuous and no
  frame-trigger command is needed.
- **`fastboot boot` does not work on this device.** It prints
  `Booting FAILED (Status read failed)` and the image never runs. Only
  `fastboot flash boot` executes anything, so RAM-boot experiments prove nothing.
- **Earlier claim, now retracted:** this document previously said no standalone
  image had ever produced visible output on this handset, citing
  `redmi_note_8_pro-boot-debugging.md`. That predates the success recorded later in
  the same project — standalone KernRift rendered full diagnostics here, and the
  user read hex values off the panel.

## The boot contract that does matter

- **`flags` bit 3 must be CLEAR** in the arm64 Image header — `0x2`, not stock
  Linux's `0xa`. Bit 3 means "this kernel may be loaded anywhere", which is true
  for Linux (it relocates itself) and false for us: `0x40080000`, the stack at
  `0x41000000` and the heap at `0x42000000` are baked in as literals.
  `tools/build-begonia-boot.sh` checks this against a reference image and refuses
  to build on a mismatch, because the failure is invisible.
- **`text_offset = 0x80000`**, matching the reference images.
- **LK requires a gzip'd kernel.** A raw `Image` bootloops. The encoder is
  `std/gzip.kr`, ours; see the build note at the top of this file.
- **LK hands over at EL2 with VHE** (`HCR_EL2.E2H = 1`), so `*_EL1` system
  register writes are redirected to their `*_EL2` counterparts and configure the
  regime we are actually executing in — which is why `arch/arm64/mmu_arm64.kr` never needs to
  `eret` down to EL1.
- **Page tables must live inside the loaded image.** A hardcoded address outside
  it (`0x40100000` was tried) is not reliably mapped by the bootloader; if the
  table writes do not land, `mmu_enable()` switches on translation pointing at
  garbage and aborts on the next instruction. `arch/arm64/mmu_arm64.kr` uses a 12 KiB static
  rounded up to a 4 KiB boundary at run time.
- **The Device-nGnRE window starts at L2 index 492**, not 496. The carveout is
  `mblock-15-framebuffer = 0x7D9B0000 + 0x2250000`, which begins 6.6 MB below
  upstream's `0x7E000000` boundary.

## Proving the code runs at all, on a machine with no console

The decisive instrument was **PSCI `SYSTEM_RESET`** (`0x84000009` in `x0`, conduit
`smc` per begonia's own `/psci` node). It needs no MMIO, no cache behaviour and no
page tables — one register and one instruction into firmware. A 304-byte image
that spun for a few seconds and then called it made the handset reboot-cycle,
which proved LK hands over and our code executes. Everything before that was
unfalsifiable: a wrong address, a fault with no exception vectors, and an
infinite loop are the same observation.

`boards/begonia/begonia_probe.kr` keeps that instrument around.

## How `arch/arm64/fdt.kr` is verified without the phone

`test-fdt.sh`, wired into `test-arm64.sh`. Three implementations, one device tree:

- **QEMU generates the blob.** A device tree this repo wrote would only prove the
  parser agrees with whatever wrote it.
- **The guest is real arm64** (`tests/fixtures/fdt_witness.kr`) running the same `arch/arm64/fdt.kr`
  functions `boards/begonia/begonia.kr` calls — not a host reimplementation.
- **`tools/fdt_ref.py` walks the same blob** from the DTB spec, deliberately
  without libfdt, which is what QEMU used to *write* it.
- **The answers are anchored outside all three**: `linux,dummy-virt`, `2`, `2`, and
  the PL011 at `0x9000000` are fixed by the machine type and the documented memory
  map, so two implementations sharing a misreading still fails.

It earned its keep on the first run. `fdt_contains` returned 0 for an *empty
haystack*, so the root node — whose name **is** the empty string — matched nothing,
not even the empty needle the file documented as matching it. Asking for the root's
`compatible` returned `/psci`'s: a real string, from a real node, no error
anywhere.

The parser is sound and stays, but be clear about what it is for: it is NOT how the
framebuffer is found. Painting uses the confirmed constant, with nothing between
`mmu_setup()` and the first pixel, because a run-time walk of a tree the bootloader
edited is a hang risk on the one output this machine has. Discovery runs afterwards,
for the report.

`tools/mutate_fdt.sh` runs 17 mutations; all 17 are killed. Two of the rows in the
witness exist *only* because mutation testing showed the corresponding guard in
`arch/arm64/fdt.kr` was covered by nothing:

- the bound refusing an overlong property length — the truncated-tree case stops on
  the walk's own `p < limit`, so the length bound was never what saved it;
- the match scope ending at its own `END_NODE` — which needs `-smp 2` to
  discriminate, because with one CPU there is no second `/cpus/cpu@N` sibling for a
  broken scope to latch onto.

## Touch: NT36672A over SPI5

Working. `boards/begonia/nvt.kr` + `boards/begonia/mt65xx_spi.kr` + `boards/begonia/mt6785_gpio.kr`, ported from
phone-os-project's `kernel/{nvt,spi,gpio}.kr`.

The chip ID reads `0A 00 00 72 66 03`, matching the vendor `trim_id_table` entry at
`nt36xxx_mem_map.h:228` for `NT36672A_memory_map` (so `hw_crc = 1`), and matching
that project's recorded reading byte for byte along with `mode_reg = 0x65555000`
and `miso_idle = 1`.

Things that are load-bearing and non-obvious:

- **`CMD` bit 5 `DEASSERT` must be CLEAR.** Setting it is the obvious choice for
  one-shot transfers; MIUI's `chip_config` for this controller has
  `deassert_mode = false`, and matching MIUI is what makes the chip answer.
- **A read clocks two dummy bytes** after the command before the chip drives data.
  Dropping them yields a plausible buffer shifted by two — a wrong chip ID rather
  than an error.
- **`eng_reset` goes BEFORE the hardware reset is released.** The vendor requests
  the reset GPIO as output-low at probe, so the chip is already held in reset when
  the key is written and the release latches it.
- **The two PIO strides differ.** DIR/DO/DI pack 32 pins per register stepping
  0x10 per group of 32; MODE packs 8 per register stepping 0x10 per group of 8.
  One stride for both lands on a real register belonging to other pins.
- **No MT6360 is needed.** Upstream's notes say the ID appeared only after setting
  LDO2 (`vtp`) to 3.0 V. Empirically it appears without touching the PMIC at all —
  the NT36672A drives this panel too, so it is already powered. That matters
  because reaching MT6360 is what previously bootlocked this handset into needing
  BROM plus mtkclient, so the rail stays untouched.
- **The chip is FLASHLESS.** With no firmware it answers its chip ID perfectly and
  then reports a permanently invalid touch frame (upstream saw id=27 with an "up"
  event that never changed). ~80 KB of partitions must go into its SRAM every boot.

### Multi-touch: ten contacts, ten colours

Working. Each finger is plotted in a colour keyed to its 1-based id, so ten
simultaneous contacts are individually identifiable on the panel.

A frame is ten 6-byte records = 60 bytes, but the SPI controller is polled FIFO
with a 32-byte ceiling, so a read carries at most 30 data bytes and a frame takes
two. **The split at 30 is deliberate: 30 is exactly five records**, so the boundary
falls between finger 4 and finger 5 and never cuts a record in half. A mid-record
split would pair one frame's high coordinate bits with the next frame's low bits —
which does not look like corruption, it looks like a finger that teleported.

Known and accepted: the two reads can straddle a frame update, so fingers 5..9 may
be one frame newer than 0..4. Invisible at a few hundred reports per second, and
removing it needs a DMA path this driver does not have.

The colour palette is written out longhand with `0xFF` alpha on every entry rather
than computed from the id — a shift that dropped the top byte would make fingers
silently invisible, which is the failure documented at the top of this file.

### The firmware rides inside the boot image

`tools/build-begonia-boot.sh` zero-pads the payload to `0x40200000` and appends
`novatek_nt36672a_g7_fw01.bin` there, so the blob is simply part of what LK already
loads — no extra partition, no filesystem, no scratch-word handshake. (Upstream
needed a handshake only because its blob lived in a Rust shim's BSS at a
linker-decided address the kernel could not know.) The padding is free: gzip takes
1.69 MB down to ~94 KB.

**The partition table is read from the blob, not hardcoded.** Upstream carried 24
literal constants described as "parsed at build time". The blob's header *is* that
table: ILM and DLM in fixed fields, then 16-byte `{sram, size, bin, crc}` records
from offset `0x30`. Parsing the file reproduces all 8 of upstream's entries exactly
— six info sections, zero discrepancies, both CRCs (`0x0B9E586C`, `0x526C9292`)
confirmed. So `boards/begonia/nvt.kr` reads them at run time, `fw02`/`mp01` work unchanged, and no
constant can drift out of step with the blob beside it.

## Deliberately absent

**Status: no longer absent.** This was written at the touch bring-up and all
three have been crossed since, read-only where it matters: the MT6359 over PWRAP
(e6af44b, 2026-08-28), the MTK I2C controller and the LM36274 backlight
(a5290b6, 2026-08-30), and the MT6360 charger PMIC on i2c5 — cable presence and
its ADC (26f422d, 100a5b7, 2026-09-06). See "Backlight" and "Battery" below.

As written then: no PMIC, no I2C, no charger. The MT6360 sits behind pwrap and i2c5, and the earlier
bring-up recorded that calling into it **bootlocked the phone at the splash** —
recovery needed BROM plus mtkclient, not fastboot.

It turned out none of it is needed for the display *or* for touch: the `vtp` rail
was expected to be a prerequisite and is not. So that line has still never been
crossed by this tree, and there is currently no reason to cross it.

## The handset runs at EL2, with the MMU and both caches OFF

**Status: no longer how every boot runs.** Since c713860 entry drops to EL1, but
only CONDITIONALLY: the drop runs when `CurrentEL` is 2 and SCTLR's M (bit 0) and
C (bit 2) are both clear, i.e. the cache is cold as the boot protocol promises.
On a warm cache it stays at EL2 — giving up EL0 rather than stranding dirty
lines — so the regime is per-boot, and `kexec` and `kstage` both
check `CurrentEL` and refuse at EL2 rather than assume. The measurement below is the boot as LK
hands it over, before that drop:

Measured 2026-08-31, and it corrects a belief this tree had documented since the
display was brought up. `cpu` prints it:

    CurrentEL              2
    HCR_EL2.E2H            0          no VHE
    SCTLR_EL2 (in effect)  0x30c50830  M=0  I=0  C=0
    SCTLR_EL1 (configured) 0x30d01805  M=1        <- ours, and inert
    TTBR0_EL2 (in effect)  garbage
    TCR_EL2   (in effect)  0x00000000

`arch/arm64/mmu_arm64.kr` writes SCTLR_EL1/TCR_EL1/TTBR0_EL1/MAIR_EL1 from EL2.
Its header argues that this configures the regime we execute in because LK hands
over with **VHE enabled (HCR_EL2.E2H = 1)**, and VHE redirects the EL1 encodings
to their EL2 counterparts. **E2H is 0.** There is no redirection, so every one of
those writes lands in a register that is not in use.

Two independent measurements agree:

* if E2H were 1, `mrs sctlr_el1` would be redirected and the two SCTLR reads
  would return the same value. They differ, and the EL1 one is exactly what
  `mmu_enable()` writes.
* a deliberate load from 2^39 — outside the 39-bit VA space `TCR_EL1.T0SZ`
  configures, and therefore untranslatable by any table — returned without
  faulting. So did `0xDEAD0000`, whose L1 descriptor `mmu_build_l1` explicitly
  zeroes; it came back as `0xFFFFFFFFFFFFFFFF`, an unbacked bus read this SoC
  answers rather than aborting.

**What is actually true:** translation is off, the instruction cache is off, the
data cache is off, every access is a flat physical one. That is why the
framebuffer works, why the USB QMU descriptors are coherent without the
`MMU_DMA_L2_INDEX` Device-nGnRE window, and why writes reach the hardware — not
because the tables mapped them, but because there is nothing between the store
and the bus.

**What it costs.** Both caches disabled means every instruction fetch and every
load goes to DRAM. That is a large part of "the OS boots slowly for its size"
which no amount of removing work from the boot path recovers — and the earlier
boot optimisation (132.6 s → 4.3 s) was all work removal.

**Why it was not caught.** Nothing printed the regime. The display working was
read as evidence the tables were live, and it is evidence of nothing either way:
with translation off, a physical access reaches the same framebuffer. Adding one
line of output to `cpu` settled a question that had been argued from a symptom
for two weeks.

### Turning it on — measured

`mmu on` from the shell first, on a booted handset where a failure is a reflash
rather than a rescue; then at boot, immediately after the vectors, so a bad
descriptor reports itself instead of parking the core. `SCTLR_EL2` went
`0x30c50830` → `0x30c51835` (M, C and I set) and the console survived.

|  | caches off | caches on |
|---|---|---|
| boot, total | 4309 ms | **1051 ms** |
| — touch + firmware | 549 ms | 144 ms |
| — USB enumeration | 3431 ms | 885 ms |
| the twelve crypto suites | 102472 ms | **3201 ms** |
| main loop | 408 Hz | **22136 Hz** |
| touch read retries | 226 | **0** |

The crypto output stayed byte-identical to x86_64 across all 458 result lines,
and `fstest`/`errtest` both still pass — so the caches did not buy speed with
correctness.

### It broke every delay in the tree first

The first boot with translation on took **72 seconds**, and the `boot`
breakdown said phase 5 — touch and its firmware download — had gone from 0.55 s
to **62 s** while every other phase got faster.

`short_spin(count)` was a `nop` loop, and its counts were tuned against real
silicon during bring-up — **with the instruction cache off**. Enabling the cache
made the core roughly thirty times faster and every delay in the touch driver
collapsed with it: the reset pulse was too short for the chip to register, and
the firmware download retried its way through a minute. `mt65xx_spi.kr`'s
completion timeout had the same shape and shortened by the same factor, so
transfers that had always finished in time started being abandoned.

The old comment defended the units — "the drivers ask for nop counts rather than
microseconds so nobody is misled". Nobody was misled; the units were the problem.
A delay calibrated in instructions is not a delay.

They are `mtk_udelay(us)` now, against `CNTVCT_EL0` — a fixed-frequency counter
(13 MHz here, read from `CNTFRQ_EL0` rather than assumed) that is unaffected by
caches, by clock gating and by how fast the core happens to be running. The
conversion used the calibration the old comments recorded: ~20 nops per
microsecond. `touch read retries` went 226 → 0.

`arch/arm64/a64_el.kr` owns the delay and keeps its own scratch slots, because
`a64_sysreg.kr`'s `rdtsc()` halts if `a64_sysreg_init` has not run — and these
delays run before it has. A delay that halts the machine is worse than one that
is slightly wrong.

## Exception vectors, and faults that report themselves

Before `arch/arm64/a64_vectors.kr` there were no vectors on arm64 at all. VBAR
pointed wherever the bootloader left it, and a fault produced **nothing**: no
message, no record, no reset — the core stopped and the panel kept showing
whatever it showed. Six files carried a comment about paying for that, from the
polled main loop to the crash record's missing fault reader.

The table is **generated at run time** rather than assembled, because KernRift
has no alignment directive and a `@naked` body cannot name a KernRift function.
A static array oversized by 2 KB always contains a 2 KB-aligned address, and
`fn_addr()` gives the handler's address, so each entry is two instructions:
`movz x0, #<index>` then `b <handler>` — a tail call, with the index in AAPCS64
argument 0. Writing code as data needs the cache maintenance any code-writing
needs; `a64_vec_sync_icache` does it, which under QEMU with the MMU off would
have appeared unnecessary and failed only on the handset.

It installs **VBAR_EL2 or VBAR_EL1 according to `CurrentEL`**. The first version
installed VBAR_EL1, read it back correctly, and never received an exception —
which is how the EL2 finding above surfaced.

Proved on the handset with `crashtest`:

    *** EXCEPTION ***  current EL, SPx, synchronous  (at EL2)
      ESR_EL2  = 0xf2000000  EC=0x0000003c  BRK instruction
      ELR_EL2  = 0x400bfd2c   <- the faulting instruction
      SPSR_EL2 = 0x200003c9

`SPSR.M = 0x9` is EL2h, confirming the exception level a third time and
independently of `CurrentEL`.

**`crashtest` uses a `BRK`, not a bad address, and that took two tries.**
Probing an address is a probe of the memory map, not a test of the vectors:
`0xDEAD0000` returned all-ones, and 2^39 returned zero. `BRK` is unconditional —
it takes a synchronous exception whatever the MMU, the caches or the bus are
doing, and `EC 0x3C` is a class nothing else produces, so a report naming it
cannot have come from somewhere else. The address form is kept as
`crashtest <hex>` because finding out what this SoC does with an unbacked
address turned out to matter.

**A deliberate fault resets; an unexpected one halts.** `crashtest` sets a flag
so the handler resets the phone after reporting — a test that leaves the handset
needing a button-hold is a test nobody runs twice. An unexpected fault stops with
the report still on the panel, where whoever is holding the phone can read it.
The report is pushed out of the USB ring by hand first, because the main loop
that normally drains it is never running again.

`fault` prints the last exception decoded; `cpu` prints the CPU and the
translation regime.

## Storage: this handset is UFS, not eMMC

Settled 2026-08-31 by flashing rooted MIUI onto the same phone and reading what
its kernel does — after four commits of eMMC driver work that were, in the end,
talking to an empty socket.

The stock kernel's own log:

    [msdc]msdc_dt_init: msdc_of_parse error!!: -19      (-ENODEV)
    [msdc]DT probe msdc1!

There is no `DT probe msdc0!`. Linux never probes MSDC0. It probes
`ufshcd 11270000.ufshci`; the storage is `/dev/block/sdc`, a SCSI disk;
`/dev/block/mmcblk0` does not exist; the part is an SK Hynix **H9HQ16AECMMDAR**
running HS-G3 rate B on one lane. The kernel command line lists both
controllers as candidates —
`androidboot.boot_devices=…,11230000.mmc,…,11270000.ufshci` — so the firmware
supports either and this unit shipped UFS.

### What that costs, and what it does not

The MSDC work in `boards/begonia/msdc.kr` is **correct**. The controller is at
0x11230000, the clock tree decode is right (confirmed against the live kernel's
`clk_summary`: `msdc50_0_sel` 384 MHz, `msdc50_hclk_sel` 273 MHz), and MSDC0's
pins genuinely were left unmuxed by LK — muxing them put a real command on the
wire, 340 CMD lows against a 0-low idle baseline. The card never answered
because there is no card.

### The signs I read past

* the stock ROM ships a file called **`PGPT_UFS`** beside the scatter
* `phone-os-project/platform/phone_bsp/redmi_note_8_pro/target.kr` says
  `STORAGE_CLASS_UFS_OR_EMMC` — literally ambiguous, and I quoted that constant
* the scatter's `storage type: EMMC` is a per-ROM default for a SoC that
  supports both, not a statement about this unit

One `ls /dev/block` on a rooted boot would have settled it in ten seconds. The
lesson is the one already in this tree's notes: measure the live system before
building on a document.

### Reading it works

    LUN 2
    INQUIRY          SKhynix H9HQ16AECMMDAR  A107
    READ CAPACITY    last LBA 31240191, block size 4096   (122032 MiB)
    READ(10) LBA 1   "EFI PART"

Three confirmations this code could not have fabricated: the part and firmware
revision match what rooted MIUI reported exactly; 31240192 blocks x 4096 is
byte-for-byte the 124960768 KB Linux reports for `/dev/block/sdc`; and sector 1
holds a GUID partition table written by somebody else.

**LK leaves the UFS controller fully up**, unlike MSDC0 — `HCE=1`, `HCS=0x10f`
with the device present and every ready bit set, and its own request list
running. Reusing that link works: no `HCE` cycle, no `DME_LINKSTARTUP`, no
MediaTek pre-link vendor writes are needed for a link that is already up.

Two host-specific things are required and neither is guessable:

* **Command Type 1, not 2, for every command including NOP.** The spec's
  "device management function" encoding (2) is UFSHCI 1.x. On UFSHCI 2.0 this
  host takes `UTP_CMD_TYPE_UFS` (1) for everything; the vendor driver forces it
  guarded on `ufs_version == UFSHCI_VERSION_20`, and `VER` here reads 0x0200.
  Sending 2 gives `OCS 0x7`, a host-side fatal error on a descriptor the
  controller had already fetched and written its verdict into.
* **Auto-hibernate must be disarmed before any doorbell.** The kernel logs
  `hci quirks: 0x400`, which is
  `UFSHCD_QUIRK_UFS_HCI_DISABLE_AH8_BEFORE_RDB`. The whole action is writing 0
  to `AHIT` (0x18); the controller then brings the link out of hibernate itself.

Confirmed correct and left alone: `dw6`/`dw7` carry length in the low half and
offset in the high half, **in dwords** — this host's quirks deliberately exclude
`PRDT_BYTE_GRAN`. Inline crypto is per-request through `dw0` bit 23, which is
clear, so the AES clock and its failed mux probe are irrelevant to plain reads.

**LUN 0 is not the one with the filesystem on it.** It answers everything
correctly and reports 4 MiB — a boot LUN, the `sda` MIUI shows beside `sdc`.
Its sector 1 begins `0x014d4d4d`. The bulk storage is LUN 2.

### The UFS register map, from the stock device tree

    ufshci@11270000     reg 0x11270000 len 0x2300, IRQ 104
                        lanes-per-direction 1, auto-hibern8 10 ms
                        clocks: infracfg_ao 0x4f ufs0-clock, 0x3e unipro,
                                0x40 mp-clk, 0x50 aes-clk
                        vcc-supply = MT6359 ldo_vemc @ 3.0 V
    ufs_mphy@11fa0000   reg 0x11fa0000 len 0xc000
    ldo_vufs            MT6359, 1.7-1.9 V

Note `vcc-supply` is the **same VEMC LDO** the msdc0 node names — which is why
it read on, stable and at 3.0 V throughout the eMMC investigation. It was
powering the UFS chip.

The kernel also reports `Unable to find vdd-hba-supply / vccq-supply /
vccq2-supply regulator, assuming enabled`, so those rails are always-on and a
driver does not have to manage them.

### The partition table, and what it agrees with

`ufs gpt` reads the header at LBA 1, follows it to the entry array at LBA 2, and
walks 128 entries of 128 bytes. Forty-seven are in use. The names come out of a
UTF-16LE field; every one on this disk is ASCII.

The result was checked against the stock `MT6785_Android_scatter.txt`, which was
extracted long before any of this driver existed and which nothing here has ever
read at runtime. **Forty-six of the forty-seven byte offsets agree exactly.**
The two that do not, do not disagree:

* `userdata`'s **offset** matches (`0x1d2800000`); only its size differs, the
  scatter's `0x300000000` being the factory minimum and the real partition
  having been expanded at provisioning to `0x1bf77f8000` — the rest of the disk.
* `flashinfo`'s scatter address is `0xffff0020`, MediaTek's "place at the end of
  storage" sentinel rather than a real offset. The GPT puts it at the actual
  end, ending at LBA 31240183 against a last LBA of 31240191.

The layout, for reference — offsets in 4096-byte LBAs:

    recovery 8        misc 16392     para 17416      expdb 17544
    frp 22664         vbmeta 22920   nvcfg 24968     nvdata 33160
    metadata 49544    persist 57736  protect1 75776  protect2 77824
    seccfg 79872      otp 81920      sec1 94208      proinfo 94720
    efuse 95488       nvram 95616    md1img 112000   boot_para 150400
    spmfw 157056      audio_dsp 157312  scp1 158336  scp2 159872
    sspm_1 161408     sspm_2 161664  cam_vpu1 161920 cam_vpu2 165760
    cam_vpu3 169600   gz1 173440     gz2 181632     lk 189824
    lk2 190336        boot 190848    logo 207232    dtbo 223616
    tee1 231808       tee2 233088    vendor 235520  system 628736
    cache 1546240     gsort 1656832  oem_misc1 1660928  exaid 1665024
    cust 1697792      userdata 1910784 (29325304 blocks, 114551 MiB)
    flashinfo 31236088

### ArFS on the handset's own storage — read-only

`core/blockdev.kr` gained a third backend. `boards/begonia/blockdev_ufs.kr` sits
between the dispatcher's three primitives and `ufs.kr`'s SCSI, and almost all of
it is refusals.

**It cannot address the whole disk.** The API carries a partition-relative index
and there is no argument anywhere in it that can carry an absolute LBA. Block
*n* means `bdufs_first + n`, bounded by the partition's own length, checked on
every call — an init-time check would protect the first access and nothing
after it. The partition is `userdata`, found **by name in the GPT**: a
compiled-in `0x1d2800000` would be right here and silently catastrophic on any
other handset.

**Writes are latched off** (`E_BD_UFS_LOCKED`, 254). Not because WRITE(10) is
hard, but because the read path's correctness is what would establish that a
write path is aimed at the right blocks.

`bd_init` does **not** select it. `userdata` is not ArFS, so an auto-selected
UFS backend takes `boot_fs_bring_up` to `E_FS_NOT_ARFS` — the one mount refusal
whose documented remedy is to format. Selection is `ufs mount` from the shell.

Measured on the handset:

    block layer is now on UFS `userdata`
      blocks 29325304
      absolute LBA of block 0 1910784
      writable 0
    read of block 0 succeeded 1
    read of block n (one past the end) 0   refused with error 1
    write of block 0 0                     refused with error 254

### What proved the addressing — and what did not

The mount command was first written to check block 0 of `userdata` for F2FS's
superblock magic at byte 1024, on the reasoning that a value this tree could not
have guessed is a check on the addressing. **The handset reads zeros there.**
This `userdata` has been wiped and never reformatted, so there was no magic to
find, and its absence says nothing either way. The check proved nothing and had
to be replaced rather than reinterpreted.

`ufs peek <lba>` does the job instead, from outside the block layer:

    LBA 190848   bytes 0..15 as text: ANDROID!.......@     (boot)
    LBA 207232   bytes 0..15 as text: ...X].+.logo....     (logo)

`boot` reads `ANDROID!` because **this tree wrote it there, through fastboot,
minutes earlier**. That is an end-to-end check on the LBA arithmetic against a
value the driver could not have produced, and `logo` carrying its own name at
the offset the GPT gives is a second one. Neither goes through
`blockdev_ufs.kr`, which is what makes them worth anything.

There is a `peek` and there is no `poke`.

### Persistent storage — DONE, and proved across a power cycle

`ufs mount rw` opens the write latch, `ufs mkfs` formats ArFS onto `userdata`,
and files survive a full fastboot flash-and-reboot:

    apex# ufs mount              (writable 0 -- the latch is SHUT)
    *** ArFS MOUNTED FROM THE HANDSET'S OWN STORAGE ***
      free blocks 32756
      free inodes 253
    apex# ls
    d 4096 .
    d 4096 ..
    - 30 persist.txt
    apex# cat persist.txt
    hello-from-apexrift-2026-08-31

**The read-back is with the latch shut**, so nothing that boot could have
written it. And the free counts are their own evidence: a fresh format leaves
32757 blocks and 254 inodes, so 32756/253 is exactly one block and one inode
spent — the file, still accounted for after the power cycle.

#### Clamped to 128 MiB, and why that is not a limitation of the driver

**Status: the ArFS limit below is gone** — ArFS has a multi-block bitmap since
47259af (2026-09-28) and can address all of `userdata`. The 128 MiB clamp in
`blockdev_ufs.kr` stays, now as a deliberate confinement of the write window,
not a filesystem cap. The reasoning as it stood:

`userdata` is 29,325,304 blocks. ArFS has **one** bitmap block: 4096 bytes,
32768 bits, so 32768 blocks is every block whose state it can record —
`core/arfs.kr`'s `bmp_set` refuses bit 32768 and up outright.

Formatting without clamping writes a superblock claiming 29 million blocks over
a filesystem that can allocate 32 thousand. Nothing fails at format time, the
volume mounts, and it then reports a capacity 900 times what it has and returns
"disk full" at 0.1% used. So the backend reports the clamped count, ArFS gets a
coherent 128 MiB volume at the start of the partition, and the remaining 114 GiB
is never addressed. The clamp also narrows the driver's write window, which
makes it a safety property as well as a correctness one.

#### Two independent confinements

`blockdev_ufs.kr` cannot express an absolute LBA — its API takes a
partition-relative index. `ufs.kr` holds its own window and refuses any WRITE(10)
outside it (**256**, `E_UFS_WRITE_WINDOW`). The second exists because the first
protects against a bad *index* and not against that layer computing a bad *LBA*
from a good index, nor against a future caller reaching `ufs_write10` directly.
The window starts empty, so a build that forgets to set it writes nothing rather
than writing anywhere.

`ufs wincheck` interrogates the guard with pure logic and no I/O — 10 cases,
including the wrap case that motivates writing the bound as a subtraction rather
than as a computed end LBA. Testing it by *attempting* an out-of-range write
would be the obvious approach and is the wrong one: if the guard is broken, that
test writes to an arbitrary LBA on a real phone.

#### Two bugs in `ls` that had been there since this shell was written

Both surfaced only once there was a file worth listing.

* The name was printed from the dirent's offset 0 — the inode number's bytes —
  not `+4` where the name lives (`core/arfs.kr:842`). Every entry had always
  listed with a blank name.
* `fs_readdir` returns 1 or 0, **present or exhausted, not an inode**. The
  return value was passed to `inode_read`, so every row reported inode 1 — the
  root directory — and every entry, whatever it was, showed as `d 4096`.

Together they made the listing look plausible: the row *count* was right, so
nothing suggested the name, type and size were all coming from somewhere else.

### The KernRift toolchain, running on the handset

`krc` and `kr` run on the Redmi Note 8 Pro, and krc's output is byte-identical
to the host compiler's:

    apex# put in.kr fn main() -> uint64 { return 24301 }
    wrote bytes 36
    apex# krc --arch=arm64 --target=none --emit=arx /in.kr -o /out.arx
    staged, bytes 1025472
    running...
    arx: arch=arm64 entry=0 filesz=4096 memsz=4096 hdr=4096
    11 tokens, 5 nodes, 4096 bytes -> /out.arx
    exit 0
    arena peak 109860528
    apex# sum /out.arx
    bytes 8192
    fnv1a 3163712299324493915          <- the host says exactly this

Those two middle lines are krc's own stdout, arriving through `svc_con_write`
over the USB console. `kr` runs too, printing its usage and exiting 0 with an
arena peak of 20,784 bytes.

`sum` exists because a checksum is the only way to compare a binary across this
console: `cat` prints text and stops at 4096 bytes, and a megabyte of container
cannot come back over a line-at-a-time link.

#### The containers travel in the boot image

Both are appended at fixed addresses, length-prefixed, the same way the NT36672A
touch firmware has always travelled — krc at 0x40800000 (1,025,472 B) and kr at
0x40A00000 (16,528 B). They have to: the console carries a line at a time, and
reading them off this handset's own storage would need them put there first.
The image goes from 1.19 MB to 1.60 MB; the padding between slots is zeros and
gzip erases it.

#### The arena is 256 MiB at 0x50000000

Driven by krc, which peaks near 110 MiB compiling anything at all — it allocates
its tables once and holds them, so even a 36-byte input costs most of that. The
address has to be inside the region `mmu_arm64.kr` maps (0x40000000–0x80000000);
an arena above that would fault on its first access with the MMU on. 0x50000000
is clear of the image, the heap, the DMA window, the crash record and the
framebuffer.

#### They run at EL2, NOT at EL0, and that is a real limit

**Status: superseded the same day.** Entry now drops to EL1 (c713860,
`arch/arm64/a64_el1.kr`; conditionally — it stays at EL2 on a warm cache) and krc runs on the handset unprivileged at EL0
(13ff684, 2026-09-01). The paragraph below is the limit as it stood before that.

`arch/arm64/a64_svc.kr` drops a program to EL0 and takes its syscalls on the EL1
vector, which is correct under QEMU virt — that enters at EL1, and the arm64
gate proves the whole path there. **This board runs at EL2 with
`HCR_EL2.E2H = 0`**, where `ELR_EL1`/`SPSR_EL1` are writable and inert and an
SVC from EL0 would need `HCR_EL2.TGE` set to arrive at all. So on the handset
the compiler runs at the kernel's own level, through the services table, exactly
as it did before EL0 existed. An EL2 variant of the gate is separate work;
calling this "EL0 on the phone" would be a claim the hardware does not support.

### The storage driver's DMA structures were the USB console's buffers

Found 2026-09-14 by listing every address in the uncached window
(0x42E00000–0x43000000), not by a symptom anyone had reported. `ufs.kr` had put
its transfer request list at 0x42E01000 and its command descriptor at 0x42E02000.
`mtu3.kr` had already given those same pages to the USB console's QMU TX and RX
buffers, and the EEM TX buffer was the UFS data buffer too.

The console is live the entire time storage is, so:

* every line the shell printed was written over the transfer request descriptor, and
* the console's RX buffer, armed for the next keystroke, **was** the command UPIU. A
  byte arriving from the host between building a WRITE(10) and the controller
  fetching it rewrote the CDB, LBA included, after `blockdev_ufs.kr` had checked that
  LBA against `userdata`. The range check was sound, but the bytes it checked were not
  the bytes the controller read.

Nothing had gone visibly wrong because commands are short and polled, and typing
during one is unusual. That is luck, not a property. The boot banner arriving
garbled (`apex > exRift on begoseqt 20 DexR`) fits a console buffer overwritten
mid-send, but nothing here isolates it to this cause.

UFS now lives at 0x42E40000–0x42E52FFF: UTRL, scratch, command descriptor, a 32 KiB
data buffer (the largest transfer is the GPT entry array, bounded at 32768 bytes),
then the GPT header and entry copies. The old entry array also sat inside a 32 KiB
read of the old data buffer, so any GPT past 20 KiB would have been copied over
itself. begonia's is 16 KiB.

The window is now divided, and `test.sh` enforces the division. Every hex literal in
it, in every begonia source, must fall inside its file's range: USB
0x42E00000–0x42E0FFFF, WiFi 0x42E10000–0x42E1FFFF (offsets from `WPDMA_DMA_BASE`
checked as offsets), UFS 0x42E40000–0x42E5FFFF. Moving one UFS address back, or one
WPDMA offset past its range, turns the row red. Verified on the handset after the
move: GPT walk agrees with the scatter, `ufs mount rw`, a file written, unmounted,
remounted and read back, and the WiFi firmware read off `vendor` through ext4.

## Capability parity with x86_64

The x86_64 entry (`kernel.kr`) and the arm64 one (`boards/begonia/begonia.kr`)
import different sets of files, and for a long time the difference was taken as
"arm64 does not have X". For most of the list that was never true — the file was
architecture-neutral and simply was not imported.

### Ported, and proved on the handset

The whole crypto stack: ChaCha20, Poly1305, AEAD, SHA-512, SHA-256, field25519,
X25519, Ed25519, HKDF, DER, bignum, RSA, P-256, chain validation, and the TLS
record/handshake/client logic. Every one of these is arithmetic over byte arrays
with no asm, no port I/O and no CPUID in it.

`crypto` runs all twelve suites on the phone; each is also reachable under the
same name the x86_64 shell uses (`sha512test`, `rsatest`, …). Measured on the
handset: **all twelve to DONE in 102 s** on a Cortex-A55.

`tools/begonia-crypto-parity.sh` runs the battery on both targets and diffs it.
Measured 2026-08-31: **458 result lines byte-identical on x86_64/QEMU and
arm64/begonia.** That is the claim worth making — the published vectors are
already checked against RFC text and OpenSSL by the x86_64 gate, so what the
handset adds is that krc's arm64 codegen computes the same arithmetic. A
mismatch on any line is a compiler or portability bug and nothing else.

The check refuses to compare a truncated capture rather than diffing whatever
arrived, because the first version of this passed on 179 of 458 lines.

### One file had to be split

`crypto/der.kr` dates a certificate with `civil_unix`, which lived in
`core/cmos.kr` — a file that opens with `outb`. A calendar function with no
hardware in it was pinning the entire crypto stack to x86_64. It now lives in
`core/civil.kr`, imported by both entries. `tools/mutate_cmos.sh` mutates it in
its new home (38 killed, 0 survived).

### Ported since, and the one thing deliberately left out

**Most of this table used to be a list of absences and is now a list of dates.**
It is kept because the *reasons* were the useful part, and because one entry is
still a refusal rather than a gap.

| Capability | State |
|---|---|
| `core/rng.kr` | **Ported.** `arch/arm64/rng_hw_a64.kr` is the board half. The entropy is the honest part: `cpu` reports **RNDR=0** — an MT6785 is a Cortex-A55, ARMv8.2, and FEAT_RNG is ARMv8.5 — so this is jitter sampled against CNTVCT_EL0 at 13 MHz, not an architected source, and `rng_require_hardware()` refuses here. |
| `crypto/tls_conn.kr` | **Deliberately not linked, and that refusal is the point.** Everything it needs is now here: the net stack, and an RNG. What is not here is *hardware* entropy, and a weak RNG breaks TLS with no observable symptom — nothing in a passing handshake distinguishes good entropy from bad. `tls_record`, `tls_handshake` and `tls_client` are pure computation and came over long ago; it is the socket that waits, on purpose. The MT6359 AUXADC's low bits are real analog noise and `pwrap.kr` can already read them, which is the board design that would settle it. |
| `net/*` | **Ported, over two carriers.** CDC-EEM on the USB cable, and **WiFi** — 5 GHz VHT80, WPA2, DHCP, with a boot-time join from `net.cfg` that needs no cable. `net/e1000.kr` stays x86-only; `net/link.kr` is the seam that made the rest carry across unchanged. |
| `core/syscall.kr`, `core/arx.kr` | **Ported.** `arch/arm64/a64_svc.kr` carries the SVC path and its vectors, programs run **unprivileged at EL0**, and `ring3_run` reaches them. |
| persistent storage | **Ported.** `boards/begonia/ufs.kr` reads and writes the handset's own storage, confined to `userdata` by GPT name. The self-diagnosis work writes there on every promotion. |
| `std/ps2.kr`, `std/vga_text.kr`, `core/uefi.kr`, `core/gopcon.kr`, `core/smbios.kr`, `std/fw_cfg.kr`, `core/cmos.kr` | **Still not ported, and should not be.** x86/PC firmware devices. The phone's equivalents are the panel, the touchscreen and the USB console, which it already has. |

### `cpu` — what this core reports

    midr_el1           411fd050   ARM, part 0xd05 = Cortex-A55
    id_aa64isar0_el1   100010211120
    RNDR                0     no ARMv8.5-RNG
    AES                 1
    SHA2                1
    CRC32               1

AES, SHA-1/SHA-256 and CRC32 all have instruction support, so those can stop
being software loops when someone wants the speed.

## The crash record, and the one thing only this handset can prove

`core/record.kr` used to be x86_64 by construction: it opened with
`import "../std/x86.kr"`, which does not compile for arm64. It now imports **no**
architecture file at all and calls four names — `save_flags_cli`, `restore_flags`,
`rdtsc`, `rec_persist` — that whichever *entry* built it has to supply.
`kernel.kr` supplies them from `std/x86.kr` plus `arch/x86_64/x86_cache.kr`;
`begonia.kr` and the arm64 witness supply them from `arch/arm64/a64_sysreg.kr`.
Importing both halves is a `redefinition of function` error, which is the failure
you want: loud and named. `std/pci_core.kr` already used the same split for its
transport.

**`rec_persist` is the reason the record works on hardware at all.** The carveout
is mapped Normal write-back, so a record written with only a barrier sits in a
dirty cache line — and a dirty line is *dropped*, not flushed, when the SoC
resets. `begonia_r1probe.kr` measured exactly that: the version with `dsb sy`
alone left no pattern behind a PSCI warm reset, and the version that added
`dc cvac` survived it, boot after boot. Without the clean the region is
write-only. The x86 side is not a no-op either — Intel SDM Vol. 3A §11.5.3 says
`RESET#` invalidates the caches *without* writeback — so it issues a real
`clflush`.

**Nothing in the test suite gates `rec_persist`, and that was checked rather than
assumed.** Replacing its body with an empty one leaves `test-arm64.sh` fully
green, all eleven witness rows included, because QEMU models no cache that drops
lines on reset. The evidence is the handset and only the handset.

### The address

`0x4D040000`, 256 KiB — `rec_footprint()`, not `rec_size()`. `REC_SIZE`'s 2 MiB
is padding that keeps the *x86* arena 2 MiB-aligned; the record's own footprint
is the header, the fault slot and the ring, and on this board there is no arena
to align. Range-checking the padded figure would ask permission for 1.75 MiB
nothing touches, and that span runs past the extent the retention evidence
covers. Chosen by measurement, not from a map: the probe wrote a
pattern and a counter there and both came back across repeated warm resets, so
that DRAM survives a reset *and* is not written by MediaTek's boot chain.
`0x4D000000` is the `ram_console` header, which the chain **does** write (a
`hw_status` word), which is why the record starts a quarter-megabyte above it
rather than at the round number. `begonia_addr_sane()` still has the final say —
a store into TEE-reserved DRAM resets this SoC with no message at all.

What the probe did *not* measure: it validated sixteen bytes, and the footprint
is 256 KiB. `rec_init` only samples the first 4 KiB when deciding COLD from
CLOBBERED, so a writer higher up would stay invisible until something claims that
space.

`a64_sysreg_init`'s sixteen bytes of scratch sit at `0x4D0E0000` — above the
record, below the unaccounted `0x4D0F0000`, and inside Android's former `pstore`
extent (`0x4D010000`–`0x4D0EFFFF`) that the retention measurements came from. It
needs no retention of its own, but it does need to be memory nothing else claims;
"somewhere in the 2 MiB `REC_SIZE` nominally reserves" was not that.

### Getting a second boot at all — the warm-reset ladder

**Without this the record cannot be measured on this device.** The only way to
restart the handset by hand is holding Power, and that is a PMIC power-*off*:
rails drop, DRAM loses self-refresh, record gone. Every boot would read COLD no
matter how correct the code was, and the measurement would report a failure that
never happened. `begonia_r1probe.kr` only ever produced a climbing counter
because it reset **itself** through PSCI (`smc #0`, x0 = `0x84000009`).

`begonia.kr` now does the same, and the loop is bounded by the thing being
measured: while `rec_boot_seq()` is between 1 and 3 it waits ~20 s — long enough
to read and photograph the panel — and warm-resets. Boot 4 falls through to the
touch loop, so the phone ends up in its normal interactive state with the final
numbers on screen. If the record does *not* survive, the counter sticks at 1 and
the phone keeps resetting; that is the failure being loud rather than silent, and
you break out of it the same way as the probe: hold Power ~10 s.

`psci_system_reset()` and `spin_units()` moved to `board_begonia.kr` — one
definition, shared with `begonia_r1probe.kr`. The other spikes in that directory
are standalone single-file programs and keep their own copies.

### What to look for on the panel

Two numbers, and they are the measurement:

```
record     WARM
boot seq   0002
rec seq    0002
```

**The first boot after the probe reads `CLOBBERED`, and that is correct.**
`begonia_r1probe.kr` left its own pattern at `0x4D040000`, which is where
`RH_MAGIC` now lives, so `rec_init` finds a region that is neither this layout's
nor blank — which is exactly what CLOBBERED means. It re-initialises, and the
boot after that reads WARM. Reading CLOBBERED on the *third* boot would be the
bug.

`boot seq` 1 means the region was blank or unrecognisable and has just been
initialised. 2 or more means the previous boot's **header** came back intact
through a real reset. `rec seq` climbing with it means an entry two pages into the
region came back too — the header surviving only proves the first cache line did.

### Measured, 2026-08-24

Flashed and run on the handset. `CLOBBERED` on boot 1 — the R1 probe's pattern
sitting where `RH_MAGIC` now lives, which is what CLOBBERED means — then **`WARM`
on boot 2 and `WARM` on boot 3**, across PSCI warm resets the image issued
itself. The record survives a real reset on real hardware, which is the one claim
no emulator in this tree can test.

Incidental, and unrelated to the record: the touch firmware reported "did not
report ready" on boot 2 and "MCU running" on boot 3. The download is not reliable
across a warm reset yet. Filed rather than fixed here.

### The half that does not port yet

`rec_dump_fault` and `rec_boot_banner` call `idt_mnemonic()`, which renders Intel
vector mnemonics. AArch64 reports faults as `ESR_EL1` exception classes, so that
needs a redesigned reader rather than a translation. `krc2` does
reachability-based codegen, which is the only reason `begonia.kr` links without
`std/idt.kr` — an arm64 entry that called either of those two would fail to link.
Until the ESR reader exists, arm64 uses the write-and-survive half:
`rec_reserve`, `rec_init`, `rec_event`, `rec_state`, `rec_boot_seq`.

## Watchdog — ARMED, and it is what makes a hang recoverable

TOPRGU at `0x10007000`, armed by the preloader. This kernel used to **disable**
it, and the reasoning was sound for bring-up and wrong afterwards.

The disable bought one thing: a stopped kernel stays stopped, so "our code died"
cannot be confused with "the watchdog fired" — those are not distinguishable
from the outside. The price is that **every hang needs the power button**. On a
handset whose only console is the USB link the dead kernel was serving, a
stopped core takes the console with it, and `fastboot` from the shell — the
command that makes every other flash hands-free — cannot run.

That price was paid twice in one session, and the second time cost a manual
recovery mid-debug.

**It is armed now**, at 31 s (`WDT_LENGTH` bits [31:5] in units of 1/64 s, low
five bits a mandatory key of `0x08`), and the shell's main loop pets it.

### The boot-attempt counter, or why this is not a boot loop

A watchdog that reboots a kernel which hangs in the same place every time
replaces "needs the power button" with "needs the power button, repeatedly". So
the count of consecutive boots that never reached a shell lives in
`WDT_NONRST_REG` (`0x10007020`), the one register that survives a reset, tagged
`0xA5` in the top byte because that register belongs to nobody and the preloader
is documented as touching it — an untagged value reads as zero rather than as a
large count.

    boot -> increment -> arm -> ... -> shell -> every check resolves
                                                          |
                                     GOOD or UNKNOWN <-----+-----> BAD
                                             |                      |
                                          cleared            left standing

**The prompt is not what clears it**, and that is this branch's correction. At
the prompt not one check has been evaluated, so a jumped kernel that came up
alive and broken used to clear the counter on its way to being broken. The
clear lives in `hl_board_verdict` now — once, when every check has resolved,
and never on BAD (see "The two clears moved to the verdict"). A boot that never
reaches a verdict at all — one that hangs, one whose checks never resolve —
also leaves the count raised, which is the honest state and the one the
three-strikes rule below counts.

Three failures in a row and the boot stops trying: it disables the watchdog,
clears the counter, marks the PMIC's fast-boot bit and resets **into the
bootloader**, where a host can flash something that works. If the mark does not
take it boots once more with no watchdog — a stopped phone, which is where this
started, rather than an endless one.

### Measured

    apex# hang
    vanished at t+20s      <- the watchdog fired
    BACK at t+44s          <- rebooted into ApexRift, shell alive

`hang` exists for exactly this: `armed` reads 1 whether or not the thing fires,
and a recovery path that has never recovered anything is a claim rather than a
feature.

### Custody of bring-up: a pet is not a promise (2026-09-21)

**Roughly ninety `begonia_wdt_pet` sites exist and every one of them is
correct.** Legitimate bring-up work holds this CPU for far longer than the 31 s
the hardware allows between pets -- a 13.5 MB image read off UFS, a WiFi
firmware download, a panel init -- so each of those loops pets as it goes.
**What no pet site can answer is whether the loop around it is getting
anywhere.** At the register, a spin that pets forever and a long read that pets
forever are the same phone.

So from the moment `main` arms the watchdog until the instant before the shell's
first prompt, the watchdog holds **custody**: inside `begonia_wdt_pet`, a pet is
honoured only if a bring-up milestone advanced within the last **30 s**. After
that the pets stop, the watchdog fires 31 s later, and the phone resets into the
flashed kernel instead of sitting there feeding a dog for ever.

    armed ---- custody ON ---- milestones advance ---- prompt ---- custody OFF
                    |                                     |
                    +-- 30 s with no milestone: pets stop +
                        31 s later: the watchdog resets the phone

**The milestones are the ladder that already existed.** `wdt_milestone()` stamps
`CNTVCT`, and it is called by `beg_boot_mark` (the crash record's own "bring-up
got here") and by `beg_hlog_put` (every `KX` tag), plus two explicit calls in
front of the two long UFS stretches: after `bd_use_ufs()` in
`beg_journal_volume`, and just before `kstage_read_into` in `kstage_autoboot`.
Both of those pet from inside their own block loops for seconds at a time and
would otherwise read as no progress at all.

**Three deliberate limits, each with its reason:**

* **No timer, no custody.** With `CNTFRQ_EL0 == 0` there is no way to measure
  30 s, so every pet is honoured exactly as before custody existed. A gate that
  cannot measure its condition must not act on it: the alternative is a phone
  with a dead clock resetting itself every 31 s for ever.
* **Custody ends before the prompt, not after it.** A person at a prompt is
  progress this gate cannot see. A shell that sits idle for a minute, or runs
  one long command, emits no milestone -- so ending custody at
  `beg_sh_prompt()` is what keeps it from resetting a phone that is working.
  Checks resolved after shell start are bounded by their deadlines instead.
* **It reports without feeding.** `beg_hlog_put` stamps a milestone, so a report
  written through it would refresh the very mark the gate is starving on: the
  pets would resume and the log would carry a `KX CUST ` on a phone that never
  reset. `beg_hlog_put` is therefore split into `beg_hlog_store(tag)` (the
  store, the RAM shadows and the cap flag) and `beg_hlog_put(tag)`
  (`beg_hlog_store` then `wdt_milestone()`), and the report calls the store.

**What it writes.** `wdt_custody_starved(span)` always puts the tag
`KX CUST ` (`0x4B58204355535420`) into the handoff log, which needs no setup and
survives the reset that is about to happen, and raises
`rec_event(7, E_HL_CUSTODY, span)` **only once `rec_base() != 0`**: custody opens
five statements into `main` and `rec_reserve` runs much later, and `rec_write`
returns at once while `rec_region` is 0, so an unguarded event early in bring-up
would be dropped in silence. `span` is the CNTVCT ticks since the last
milestone. `health` grows one line, and only when the count is non-zero:

    custody: withheld N pets during bring-up

A boot that withheld a pet and is still here got its milestone back inside the
31 s the hardware allows -- it came within a second of a reset, and nothing else
would ever say so.

**The gate lives in `board_begonia.kr`, which names nothing outside itself.**
`test-arm64.sh` compiles every `boards/begonia/*.kr` with an `fn main`
standalone, and `begonia_r1probe.kr` imports the board file with no record, no
journal and no `core/health.kr` in its world -- so a `rec_event` or an
`E_HL_CUSTODY` in the gate would redden the arm64 gate. The gate calls the
entry's `wdt_custody_starved(span)` hook instead: `begonia.kr` supplies the real
one and every other standalone importer a one-line empty one. **Measured, and
the plan had this wrong:** `krc` drops an unreachable function, and `r1probe`
calls `begonia_wdt_disable()` and never `begonia_wdt_pet()`, so today it
compiles *without* the stub. Add one pet anywhere in it and it does not
(`board_begonia.kr:340: error: undefined function 'wdt_custody_starved'`). The
stub stays as insurance, not as a build requirement.

### UNPROVEN: custody has never run on the handset

*(Later: custody has since run on flashed handset builds — bring-up finished
with no `KX CUST` and no false fire on a cold boot, 2026-09-21 23:05, see "Task 5
HANDSET STEPS" below. A starvation actually firing has still never been
observed.)*

**Nothing in the section above has been observed on hardware.** The swap that
carried it, `20260921-152030-70b87aa`, came up **alive and broken** -- the
fourth time in three days:

    [swap] new build 20260921-152030-70b87aa, 13510212 bytes
    [swap] running build 20260921-134457-70b87aa, boot seq 389
    uploaded 13510212 bytes, fnv1a 6d05395970bc227e (verified)
    [swap] kexec go
    [swap] STAGE identity: 121 s after kexec go the phone runs 'nothing', not 20260921-152030-70b87aa

USB stayed enumerated throughout (`0e8d:0616`, Bus 001 Device **005**,
`/dev/apexrift -> ttyACM1`), a 70-second passive `krconsole` capture returned
**zero bytes**, and a later `version` returned zero bytes as well.

**Two things that capture does say, and they are worth writing down:**

* **The phone never reset.** The USB device number (Bus 001 Device 005) and the
  `/dev/apexrift` symlink are unchanged from the kexec at 15:21:06 through
  15:56 -- thirty-five minutes. A kernel that had stopped would have been reset by the watchdog
  inside 31 s and re-enumerated. So the kernel is **running and petting**, which
  is this failure's signature and not a new one.
* **Custody therefore did not fire.** A starvation ends in a reset, by
  construction, and there was no reset. Either bring-up kept producing
  milestones all the way to the prompt -- which is what the handoff log showed
  on the previous three failures, a full ladder through `KX SHELL` -- or the
  failure is past the prompt, where custody has already ended by design. Custody
  covers bring-up; a kernel that completes bring-up and then loses its console
  is the `usb` health check's case, and acting on it is plan 5's.

This is **not** a diagnosis, and this boot is a sample of one for this code. The
same symptom set appeared three times on 2026-09-20/21 on builds that carried no
custody code at all, which is evidence about the failure and not proof about
this build.

**And the risk that the unrun Step 4 was there to close, stated plainly:** if
any legitimate stretch of this board's bring-up runs longer than 30 s without a
milestone, this code resets a working phone -- and it will do it on every boot.
The boot-attempt counter then takes the **third** such boot into the bootloader
(see the counter diagram above), which is recoverable with a host and a flash
and is not a brick, but it is a phone that stops booting ApexRift. The four
milestone sources were chosen to make that gap impossible on paper -- the `KX`
ladder, every boot mark, and one in front of each of the two long UFS stretches
-- and nothing has measured it. Whoever runs Step 4 should read `hlog` and
`health` on the first boot: no `KX CUST `, and no `custody:` line, is what a
healthy bring-up looks like.

So the whole runtime half is open: a healthy boot not being reset, the
`kstage load` timing that the 20 s milestone rule depends on, the stalled boot
being reset at ~61 s, the `KX CUST ` tag, the kind-7 record entry, the `health`
line, and the control run with the gate disabled. What **is** proven is the
source side: five `test.sh` rows, each killed by its own mutant in
`tools/mutate_health.sh` (39 killed / 0 survived / 0 no-op).

| row | the mutant that turns it red |
|---|---|
| a pet is withheld, and the gate leaves before the pet store | the starve branch's `return` deleted, so it falls through onto `store32(TOPRGU_RESTART, ...)`; `if wdt_custody != 0` turned into `if 0 != 0`; the no-timer escape inverted to `if frq == 0` |
| custody opens with the armed watchdog and closes before the first prompt | `wdt_custody_on()` deleted; `wdt_custody_off()` moved below `beg_sh_prompt()` |
| every bring-up milestone stamps the custody mark | `beg_hlog_put` stops stamping; `beg_boot_mark` stops stamping; the armed image read loses its milestone |
| the starvation report tags the log without stamping a milestone | the report written through `beg_hlog_put`; the `rec_base() != 0` guard removed |
| the log shadows and the cap flag live in `beg_hlog_store` | the shadows moved back into `beg_hlog_put`, which leaves the custody report's own store unaccounted for and turns a healthy boot's DRAM check into a FAIL |

**The next person with a hand on the power button** should read `hlog` first:
the log survives the reset and shows how far `20260921-152030-70b87aa` got, and
whether `KX CUST ` is in it. Then run the plan's Step 4 and Step 5 in order.

### What it does not cover

**A hung kernel during a program run.** `beg_launch` disables the watchdog
while a launched program runs, because the main loop is not there to pet it and
31 s is the hardware ceiling — there is no longer timeout to ask for, and a
self-compile exceeds it.

**A hung PROGRAM used to be listed here and no longer is.** The timer interrupt
(GICv3 PPI 30, `arch/arm64/a64_gic.kr`) kills a program that runs 30 seconds of
user code without a syscall, so the case the watchdog could not cover is covered
by something that can tell a compile from a spin — which the watchdog never
could, and is exactly why it is off for the duration. `spin` on the console
demonstrates it: a program whose entire text is `b .`, killed with `0xE000`.

**`TOPRGU_STATUS` reads 0** on this handset — the preloader clears it before
handover, so it does not carry the reset reason. The NONRST counter is the
signal, not the status register.

## Recovery

**Usually nothing to do.** A hang resets itself within 31 s (see Watchdog above),
and three failed boots land in fastboot on their own.

By hand, when the watchdog is off or the mark did not take: hold **Power** ~10 s
until it powers off, then **Volume-Down + Power** for fastboot. Keep holding
until the screen goes dark: a three-second hold does nothing while ApexRift runs
(see `keytest` below), and the exact time needed was never measured. A long hold
on a running kernel is witnessed under "Plan 5 Task 6 Step 4". ROM backups are
in `phone-os-project`, so a bad `boot` partition is recoverable with
`fastboot flash boot <stock>`.

**Checking for fastboot from a script:** `fastboot devices` exits 0 whether or
not a device is attached, so `fastboot devices && flash` reports success against
nothing at all and the flash then blocks until it is killed. Test the OUTPUT:
`[ -n "$(fastboot devices)" ]`, as `tools/begonia-cycle.sh` does.

## Reboot into fastboot from the console — DONE

`fastboot` on the ApexRift console resets the handset into the bootloader with
no buttons. Verified on 2026-08-28: the command reported the bit set, reset, and
the host saw `fastboot devices` answer.

**It is one bit in the PMIC, not the watchdog scratch register this note used to
guess at.** `adb reboot bootloader` reaches MediaTek's kernel as
`rtc_mark_fast()`, which is `hal_rtc_set_spare_register(RTC_FAST_BOOT, 1)`.
`RTC_FAST_BOOT` is index 5 of `rtc_spare_enum`, and the mt6358 hal's
`rtc_spare_reg[]` maps index 5 to `{RTC_PDN1, mask 0x1, shift 13}`. The RTC is
inside the PMIC, its contents survive a warm reset, and LK reads that bit on the
way up. The MT6359 is already reachable over PWRAP, so this needed no I2C
driver — the whole mechanism is one bit plus the PSCI reset we already had.

**Registers (mainline `include/linux/mfd/mt6359/registers.h`, since MT6785 is
not in mainline and the vendor kernel ships no mt6359 RTC directory):**

    RTC_BBPU   0x0588      RTC_PDN1  0x05B4
    RTC_PROT   0x05BC      RTC_WRTGR 0x05C2
    unlock keys 0x586A then 0x9136, each followed by a trigger

**CONFIRMED AGAINST THE HANDSET BEFORE ANYTHING WAS WRITTEN.** Reading RTC_PROT
returned `0x9136` — exactly `RTC_PROT_UNLOCK2`, a value that exists nowhere else
and cannot appear at a wrong address by chance. That one read validates the
PWRAP base, the WACS2 offsets, the address halving and the RTC block location
together, the same way `DEW_READ_TEST`'s `0x5AA5` validates the link. The
warning that used to sit here — *do not attempt this by guessing a magic value*
— was right, and the answer was to go and find the value rather than soften it.

**The bit is ONE-SHOT, measured rather than assumed.** After the reset into
fastboot, a plain `fastboot reboot` came straight back up in ApexRift: LK
consumes the bit. Had it been sticky the result would have been a handset that
boots to the bootloader forever, which is the failure this feature exists to
avoid, so it was checked immediately rather than after the next flash.

`rtc_mark_fastboot()` READS THE BIT BACK and the command refuses to reset if it
did not take. A write that silently did nothing looks identical to one that
worked from the writing side, and believing the wrong one costs a reset into an
OS the operator then escapes by hand — the exact chore being removed.

This is the ONLY PMIC write in the tree. Everything else in `pwrap.kr` is a
read, and that remains a deliberate property: a PMIC governs the charger and
every rail on the board.

## Backlight: DONE, and the panel no longer boots at maximum

`bl <0-1879>` sets brightness, `blget` reads the chip back, and the console dims
the panel to 300/1879 on its own once the shell comes up. LK hands over at 1879
-- full brightness -- and on an IPS panel the backlight is where the battery
goes, so blanking pixels would have saved almost nothing.

**Verified from both ends, which is why it is claimed rather than hoped:**

    bl 1500 -> lsb 4, msb 187     (1500 & 7 = 4, 1500 >> 3 = 187)
    bl 200  -> lsb 0, msb 25      (200 & 7 = 0,  200 >> 3 = 25)
    boot    -> lsb 4, msb 37      ((37 << 3) | 4 = 300)

plus the operator seeing the panel change. `rev` reads 5 and `blen` reads 0x17,
so the LED strings are enabled.

**The bus needed a controller driver; the device tree said which one.** The
cheap alternative was MediaTek's display PWM at 0x1100e000 -- one MMIO register
rather than a bus. begonia rejects it twice: the DSI panel names the LM36274's
backlight phandle, and disp_pwm is `status = "disabled"`. That second fact made
probing it actively dangerous rather than merely useless, since a disabled
block's clock is gated and reading a gated block on MediaTek can hang the bus --
which would have cost the console and self-service flashing together.

**PIO, not DMA.** i2c-mt65xx.c drives everything through APDMA and has no PIO
path to copy, but the hardware keeps a TX FIFO and a DATA_PORT and
I2C_CONTROL_DMA_EN can be left clear. Reads use a WRRD transaction (repeated
start) so the bus is never released between addressing a register and reading
it.

**LK's timing is left alone.** The read-only probe found it live -- timing
0x418, and INTR_STAT still holding a TRANSAC_COMP from LK's own completed
transfer on this bus. It configured this controller for this backlight before
handing over, so recomputing a divider would be guessing at an unmeasured PLL.

`i2cping <hex>` is the control that makes any of this believable: 0x11 ACKs,
0x55 returns ACKERR. Without it, "brightness set" could be the controller
reporting completion into an empty bus.

## Battery: what is done, and what still needs an I2C driver

**Status: the I2C driver exists** (a5290b6), and so does everything this section
lists as remaining except a true state of charge: the LM36274 backlight
(962509b, see "Backlight" above), the MT6360's ADC giving measured VBAT/IBAT/IBUS
(100a5b7), and charge moved since boot integrated from IBAT (286b726). The
watchdog is armed now too (40ff275). Written before all of that:

A flat battery on begonia is not just an empty battery. It comes back up in a
boot loop that retries whenever it has collected enough charge to try again, and
recovering from that by hand is unpleasant -- it has already happened once on
this device. Nothing else in this tree would prevent it: the board disables the
watchdog, has no idle path (the main loop is a busy spin), and runs the display
at whatever brightness LK left.

**Shipped.**

* `poweroff` -- PSCI SYSTEM_OFF (0x84000008), verified against llvm-mc rather
  than derived by hand from the SYSTEM_RESET word next to it.
* A dead-man timer, reset by any console keystroke. **Since `poweroff` became real it only
  switches the backlight off**, after twenty minutes; nothing powers the phone off by itself.
  As first shipped, ten minutes and a power-off:
  This is the part that matters: `poweroff` only helps somebody who is present
  and remembers, while the timer covers the case that actually drains the
  cell -- walking away from a booted phone. `idle <minutes>` changes it,
  `idle 0` disables it, and the session banner says which is in force, because a
  phone that switches itself off unannounced is a bug report.
* `timer_hz()` reads CNTFRQ_EL0 instead of assuming MT6785's usual 13 MHz. A
  firmware that leaves it 0 is legal; the code treats 0 as "no time base",
  disables the timer, and says so LOUDLY -- in that state nothing is protecting
  the battery.
* The panel repaints one pass in 64. Every fb_text goes to Device-nGnRE memory,
  uncached and unbuffered, and ~180 of them per iteration burned CPU
  continuously. It was also throttling the USB console.

**Remaining mAh is reported, and it is an ESTIMATE, said plainly at the point
of use rather than in a footnote.** `bat` prints percent x 4500 mAh design
capacity -- e.g. 4116 mV -> 75% -> 3375 mAh of 4500. It inherits every weakness
of the voltage curve it comes from, and a used cell holds less than its design
figure with no way here to tell how much less.

**The fuel gauge's current register was tried and rejected, which is the more
useful result.** MT6359's FGADC_R_CON0 (0x0D88) holds a battery current and
reads a perfectly plausible signed value: 0xF9FB, -1541, negative for discharge.
It is also FROZEN. Measured across a nineteen-fold change in load -- `bl 100`
against `bl 1879`, the largest load this board can switch -- it did not move by
a single count. It is a latched sample from whenever the gauge last converted,
like the AUXADC one, and refreshing it means writing the PMIC's
impedance-conversion control. A constant that looks like a measurement is worse
than no number at all, so it is not reported.

A true gauged mAh needs a coulomb counter tracking charge since the last full
charge. That state belongs to whichever OS owns the gauge, and it is Android's
-- gone the moment ApexRift boots. Reconstructing it would mean running the
gauge continuously from a known full charge, which is a battery subsystem, not
a register read. The remaining hardware if that is ever wanted:

* **Backlight: TI LM36274 at I2C address 0x11** on `i2c@11007000`
  (`mediatek,mt6785-i2c`, 400 kHz, clock-div 5, DMA window at 0x11000080),
  enable-gpio 22. Its DT node gives `default-brightness` 0x320 (800) and
  `max-brightness` 0x757 (1879), so brightness is 11 bits across LSB/MSB
  registers. Dimming to a quarter is the single biggest power saving available
  on an IPS panel, where the backlight dominates and blanking pixels saves
  almost nothing.
* **Battery: MT6360 at I2C address 0x34** on `i2c@11016000`, with `charger` and
  ADC sub-blocks. Voltage from its ADC plus a curve gives a percentage.
  `pwrap@1000d000` also carries an MT6359, which is the main PMIC.

Sequence when picked up: the I2C controller first (one driver serves both), then
the LM36274 because it is a backlight chip and writing it wrong dims a screen,
then the MT6360 -- carefully, because that one is a charger and it is the part
of this list where a wrong register is worth being slow about.


## Getting MIUI back, and the boot images (2026-09-02)

### The rooted MIUI image

`build-phone/boot_miui_magisk_rooted_begonia.img` — dumped from the handset's own
`boot` partition (`/dev/block/by-name/boot` -> `sdc34`) while running rooted, so
it is known-good rather than known-built.

```
64 MiB      sha256 e01f07e3b223e183a7f4a26341f7f0f8...
Magisk 30.7, com.topjohnwu.magisk installed, `su -c id` -> uid=0 context u:r:magisk:s0
```

`build-phone/` is gitignored, so the file is not tracked; the checksum is here so
a future copy can be identified. **It is byte-identical to
`boot_stock_begonia_V12.5.1.0_backup.img` and to phone-os-project's
`magisk_patched_boot.img`** — all three are the same patched image, and the
"stock backup" was taken from an already-rooted phone in August. There is no
unpatched stock image in this tree.

### Do not test for Magisk with `grep` on the raw image

The ramdisk inside a boot image is **gzip-compressed**, so searching the 64 MiB
partition dump for `magiskinit` or `Magisk` finds nothing whether or not it is
patched. That test was run here and produced a confident wrong answer — "this
file is not patched" — about a file that carries **59** Magisk references once the
ramdisk is expanded. Unpack first:

```python
ks, ka, rs, ra, ss, sa, tags, pgsz = struct.unpack('<8I', img[8:40])
ro = pgsz + ((ks + pgsz - 1)//pgsz)*pgsz
ramdisk = zlib.decompressobj(16+zlib.MAX_WBITS).decompress(img[ro:ro+rs])
```

### MIUI hanging on the boot logo: it is `metadata`, not `userdata`

After ApexRift has been running, flashing MIUI back can hang forever on the white
MIUI logo — no adb, no USB, watchdog never fires. **Wiping `userdata` alone does
not fix it.** The file-based-encryption key material lives in a separate
`metadata` partition, and stale keys there against a fresh `userdata` hang `init`
before USB comes up, which is why there is no diagnostic.

```
fastboot erase metadata
fastboot erase cache
fastboot reboot
```

That was the whole fix. Both partitions are regenerated on the next boot, and
neither holds anything this project needs. Diagnosis cost a `userdata` wipe that
was not necessary — try `metadata` first.

## Two shells: the panel and the cable (2026-09-05)

The handset had ONE shell reached two ways, and calling it two shells was
generous. `beg_putc` wrote every byte to both `usb_cdc_putc` and `scr_putc`, and
both input sources -- `kbd_poll` for the on-screen keyboard, `usb_cdc_getc` for
the cable -- fed the same `beg_sh_buf`. One line buffer, one cursor, one escape
state machine, one CRLF-suppression flag, one history ring. Two keyboards wired
in parallel into one console.

That is not a theoretical complaint. It has these consequences, all of which
were reachable by ordinary use:

- **Characters interleave.** A person typing on glass and a script driving the
  cable produce one string in arrival order. `abc` and `xyz` typed together are
  `axbycz`, and neither side can tell which characters were its own.
- **An escape sequence can be stolen.** An arrow key is three bytes. A byte
  arriving from the cable between the panel's `[` and its `A` was consumed as
  the arrow, and the panel's `A` was then typed into the line as a letter --
  two sessions wrong from one keypress each.
- **A CRLF flag suppresses the wrong LF.** `beg_sh_lastcr` exists so that the
  LF behind a terminal's CR does not submit a second, empty line. Shared, the
  panel's CR swallowed the CABLE's next LF, and a whole command typed down the
  cable silently never ran.
- **History offers back somebody else's commands.** Pressing Up on the panel
  recalled whatever a script had last run over USB. Useless at best, and for
  anything with an argument, actively dangerous to re-run.
- **All output goes to both.** Seventy lines of `diag` counters requested over
  USB were rendered onto the phone's own terminal at the same time.

The code already knew the last one was wrong. `diag` set `scr_on = 0` around
itself with the note *"whoever asked for the dump is the one who should receive
it"*. The split is that observation applied to every command instead of one.

### What is now per session

`BEG_SH_PANEL` (0) and `BEG_SH_USB` (1) index everything the editor keeps:
`beg_sh_len`, `beg_sh_pos`, `beg_sh_esc`, `beg_sh_escnum`, `beg_sh_hidx`,
`beg_sh_lastcr`, `beg_sh_col`, `beg_hist_total`, and the line buffer itself via
`beg_sh_buf(sess)` into `beg_sh_bufs`. `beg_sh_feed` takes the session as its
first argument. Each history ring is its own storage inside `BEG_HIST`.

Output routes through `beg_sink`, which the main loop sets with
`beg_sess_enter(sess)` before feeding a byte and restores with
`beg_sess_leave` afterwards. Three values: panel only, USB only, or both.
**Anything printed outside those two blocks is the machine talking rather than
a session, and goes to both** -- the boot banner, the idle warning, a crash.

`beg_sh_col` is per session because the prompt needs it. `beg_sh_prompt` starts
a fresh line only when the cursor is not already at column 0, and it used to ask
`scr_col` -- the PANEL's column. With the sinks split, a command whose output
went down the cable left `scr_col` at 0 and the USB prompt ran on after it. The
panel's column is no longer evidence about the cable's.

### What is deliberately still shared

- **The machine.** Both sessions run the same command set against the same
  filesystem, the same radio, the same registers. This is two logins, not two
  virtual machines.
- **The panel's scrollback.** There is one framebuffer and one `scr_hist`, and
  it belongs to the on-screen session. Page Up and Page Down from the cable no
  longer move it -- the host terminal has its own scrollback, and it is the
  right one. The `scroll` command still reaches it from either session, because
  a command is an explicit request, but from the cable it now says so:
  `(this moved the PANEL's view -- your terminal has its own scrollback)`.

### `who` and `shtest`

`who` names the session answering and how long the other one's line is. It is
the first thing worth asking when the same command behaves differently on the
two.

`shtest` runs 34 assertions on the handset. **Every defect the split fixed is
invisible from one session** -- panel-only use behaves identically whether the
state is shared or not, and so does cable-only use. The defects live entirely in
the interleaving, which nobody exercises by hand: you would have to type on
glass and drive the cable in the same second, repeatedly, and notice a wrong
character. So `shtest` does the interleaving itself, feeding `beg_sh_feed` the
bytes a keyboard and a host would have sent in the order that breaks shared
state, and asserting what each session holds afterwards.

It runs muted (`beg_mute`) so the synthetic keystrokes do not scribble on the
console, and it saves and restores both sessions, because the operator is in
the middle of the line that typed `shtest`. The first draft muted the failure
messages along with the keystrokes -- a suite that could only ever print
"0 failures" -- so `sh_check` unmutes to report.

### Two more bypasses the split exposed

`clear` and `beg_line_v` both wrote to one device with a bare `usb_cdc_putc`
and to the other through `beg_putc`, which used to be the same thing and is not
any more.

`clear` sent the ANSI erase as a bare `usb_cdc_putc(27)` followed by `"[2J"`
through `beg_usb_str`. After the split, `clear` typed on the panel sent a lone
ESC to the host and **painted the literal text `[2J[3J[H` onto the screen it
was supposed to be clearing**. It now clears whichever console asked and only
that one -- a branch rather than one path with a different sink, because the
two are cleared by different means: one is a grid we own, the other is a
terminal we ask. It is lifted into `beg_do_clear` so `shtest` can call it;
only the cable direction is asserted, because the panel direction would blank
the screen of whoever is holding the phone and now contains no output call at
all, so it structurally cannot reach the cable.

`beg_line_v` is a boot-log helper. Its label and value went through `beg_putc`
but the space between them and the CRLF after them were bare `usb_cdc_putc`
calls -- so the cable got `label value` on its own line and the panel got
`labelvalue` run into whatever came next, with no separator and no line break.
That one predates the split; the comment under it claimed the opposite.

### Mutation results

`tools/mutate_shsplit.sh` puts back one piece of the old shared state at a time
and requires `shtest FAILED` to become non-zero. **9 killed, 0 survived**, each
naming the assertions it breaks: one line buffer (7), one escape state machine
(3), one CRLF flag (1), one history ring (2), one cursor (9), one line length
(12), the sink no longer withholding from the cable (2) or from the panel (1),
and `clear` from the cable wiping the panel too (1). Each round is a full build,
fastboot flash and console read, about ninety seconds; `begonia.kr` builds for
no host target and the sessions are defined by a framebuffer and a USB endpoint
QEMU does not have, so there is no shorter way.

**M7 survived the first campaign, and that is the result worth reading.** The
routing case probed with a carriage return -- and CR sets a column to zero
rather than advancing it, so "the cable's column did not move" was comparing
zero against zero and held whether or not the byte had been routed. The
assertion named exactly the right thing and measured nothing. It probes with a
printable byte now, which is the only kind whose arrival differs from its
absence, and M8 was added for the mirror-image case (the panel no longer being
spared) so the same hole cannot exist in the other direction.

One further lesson came out of the first run. Two mutants (shared cursor, shared length)
left the line buffer in a state where the next command was APPENDED to whatever
was already there -- which is the very defect they reintroduce -- so `shtest`
reached the parser as one long unknown word, the campaign recorded "the shell
stopped answering", and the next flash could not even ask the phone for
fastboot. The recovery was `^U`: `beg_sh_replace` resets the length whatever
else is broken. Both `tools/begonia-cycle.sh` and the campaign now send `^U`
before their command, so neither has to assume the prompt is empty. A kill that
says "the shell died" is a much weaker result than one that names the failing
assertions, and this is what the difference cost.

## The lock the scheduler needs: `core/spin.kr` (2026-09-25)

All eight cores take work, but each is handed **one job through its own block**
and runs it alone. Nothing is shared while it runs, and that is not restraint —
it is the only safe arrangement, because until now this kernel had no mutual
exclusion anywhere. `arch/arm64/a64_smp.kr` says so plainly: *"every service a
program uses that touches kernel state — the console, the filesystem, the
handle table, the arena — is one global with no lock"*, which is why a program
on a secondary core has its kernel calls **forwarded to the boot core** rather
than served where it runs.

A run queue two cores can pull from, an SMP-safe heap, a filesystem two cores
can write: each needs a lock first. `core/spin.kr` is that lock.

**It is written in KernRift, with no assembly.** KernRift has `atomic_cas`,
`atomic_load`, `atomic_store` and `atomic_add` as built-ins, and on arm64 krc
lowers them to `LDAXR`/`STLXR` retry loops — the same exclusive monitor
`tools/a64emu.kr` models and the arm64 gate already compares against QEMU
instruction for instruction. Hand-written asm would have been a second,
unverified implementation of something the compiler already gets right.

Two details that are not arbitrary:

- **The holder is recorded, not just a flag.** A bare 0/1 makes a core
  deadlocking against itself and a core waiting for a different core look
  identical — both are "spinning on a 1". The word holds the owner's id **plus
  one**, so that core 0 holding it is distinguishable from free; core 0 is the
  one core always running, so a lock storing the raw id would be invisible
  exactly when it mattered.
- **No `wfe`/`sev`.** The obvious power optimisation is to sleep on WFE and
  signal on release. On this board `sev` **loses wakeups** — it is why
  `a64_smp` wakes secondaries with an SGI — so a waiter could sleep through the
  release and never wake. A plain retry always makes progress. When preemption
  exists this becomes a place to yield, not to sleep.

**How it is tested, and what each layer cannot see.** `tools/spin_check.kr`
(49 assertions, x86_64 host) shows a free lock is takeable, a held one is not
and a released one is takeable again — *and pins the compiler's atomic
conventions*, because `atomic_cas` returning 1-on-success rather than the
previous value is a thing KernRift's own docs contradicted themselves about
(see `docs/KERNRIFT_GAPS.md` G20). `tests/fixtures/a64_spin_witness.kr` runs the
same 21 properties on real arm64 and is compared against QEMU byte for byte,
because on arm64 `atomic_cas` is a retry loop rather than one instruction — a
different construction on a different memory model.

**Neither layer tests mutual exclusion**, and neither can: one core taking a
lock in sequence passes against a lock that does nothing at all. That is
`locktest <cores> <iters>` on the handset, which posts the same increment loop
to several cores at once and counts — the increment is a deliberate
load-modify-store, not an atomic, so `n` cores each adding 1 `iters` times must
leave exactly `n*iters`. **`locktest nolock` is the control**: if the unlocked
run *also* comes out exact then the cores never overlapped and the locked run
proved nothing either, which is the failure this command would otherwise hide.

(Not `spin` — that name is already a preemption probe, a program that cannot
exit, and its dispatch runs first. A second `spin` would have been dead code
that looked live.)

**Measured on the handset, 2026-09-25, build `20260925-232051-a9d733b`:**

| cores | each | expected | no lock | locked |
|---|---|---|---|---|
| 4 | 20,000 | 80,000 | 20,054 (**59,946 lost**) | **80,000, none lost** |
| 7 | 30,000 | 210,000 | 30,292 (**179,708 lost**) | **210,000, none lost** |

The control losing 75% and then 86% is what makes the exact runs mean
something: the cores genuinely overlap, and a read-modify-write between them is
comprehensively unsafe without this. The locked run is ~200x slower in wall
time (79.6 ms against 0.39 ms for seven cores) — that is seven cores serialised
through one word, which is what a lock is, and it is why a lock this coarse can
only ever guard something short.

## The run queue: `core/sched.kr` and `sched` (2026-09-26)

The section above ends with a list of what the lock was for, and the first item
was *"a run queue two cores can pull from"*. This is it.

**What was there before was dispatch, not scheduling.** `runon 600` means "run
this on slot 6": the *caller* picks the core, and the slot's block holds exactly
one `(FN, ARG)` pair. More jobs than cores had nowhere to wait, and a core that
finished was idle until something noticed. `core/sched.kr` is the missing half —
work waits in a queue and cores take from it, and the caller stops naming cores.

**The secondaries are the claimers, not the boot core.** The easy version has the
boot core claim a job and post it to an idle slot, and it would work — but then
`sched_claim` has exactly one caller for ever, the queue lock is never contended,
and `core/spin.kr` carries no weight at all. Instead each started core is posted
`beg_sched_worker`, which loops on `sched_claim` *for itself*. Up to seven cores
reach that lock at once, which is the arrangement it was written for. The boot
core supervises and does no work: it has to pump MTU3 to keep the console alive
and pet the watchdog, and a boot core inside a job body does neither — a run long
enough to be worth measuring would drop the cable and then reset the phone.

**The big cores end up with more work, and nothing tells them to.** Two of the
eight are A76s and six are A55s. There is no policy here that ranks them: a
faster core finishes sooner, comes back sooner, and takes the next job, so the
split falls out of *pulling*. That is worth more than a table of core speeds —
a scheduler that had to be told which cores are fast would need that table to be
right, and would be wrong on the next SoC.

Three design points that are not arbitrary:

- **FIFO by a submission sequence, not by slot index.** Slots are reused when a
  result is collected, so after a few releases the lowest index is not the oldest
  job. "Scan for the first `QUEUED` slot" would run a late job before an early
  one and starve it for as long as the queue stayed full.
- **The bound is on jobs *in flight*, not jobs ever.** 64 slots; a slot returns
  to the pool on `sched_release`, so a caller that harvests as it goes can push
  any number of jobs through. A 65th unreleased job is **refused with 0** rather
  than overwriting one, because a ring that laps itself loses a result somebody
  still holds an id for.
- **The state machine refuses, it does not trust.** Only a `RUNNING` job may
  complete and only a `DONE` job may be released. The first is not defensive
  noise: a secondary's block reports `FIN == SEQ` and *goes on reporting it*, so
  a harvest loop that reads twice would count one job done twice and make a
  waiter believe work it never saw had finished.

**How it is tested, and what each layer cannot see.** `tools/sched_check.kr`
(69 assertions, x86_64 host) proves the rules: FIFO across a reused slot, a job
claimed once, the bound refusing rather than overwriting, out-of-range ids
refused rather than wrapped onto slot 0, and 64 jobs drained through 3 cores in
submission order. **Thirteen mutations of `core/sched.kr` were run and all
thirteen were caught** — including one I had written into the file myself: the
uniqueness invariant originally compared claims against `running + done`, which
is wrong the moment anything is harvested, because `sched_release` makes the
right-hand side *shrink* while claims only climb. A counter that goes down cannot
be compared against one that only goes up.

A fourteenth mutation — `SJ_REC` from 64 to 56 — **escaped, and it was not a
weak assertion.** The seven fields occupy bytes 0..55, so a stride of 56 packs
them contiguously and overlaps nothing: it is an *equivalent program*. 48 is the
stride that really breaks it, putting record *i*'s `CORE` on record *i+1*'s
`STATE`, and that one is caught. The escape was the mutant's fault, not the
check's, and it is the reason 64 now carries a comment saying why it is 64 (the
stride is a power of two, so the address multiply is a shift).

**What the host check cannot prove is exclusion** — nothing there contends —
and what the *handset* cannot isolate is a double claim. On hardware a job
claimed by two cores runs twice and the second result overwrites the first, so
the final state looks correct. In the queue the claim **count** is visible, so
`sched_claims_are_unique()` makes "two cores got the same job" a number rather
than an inference: claims must equal `running + done + released`.

`sched [jobs] [iters] [cores]` on the handset — default 24 jobs, 200,000
iterations each, 7 cores — reports jobs submitted, completed and claimed, the
wall time, and then per core its MIDR partnum (`0xd0b` is an A76, `0xd05` an
A55), how many jobs it took and its microseconds per job. It ends with the two
answers that matter, and neither is a timing: **unfinished** must be 0 and
**wrong results** must be 0, where a wrong result means a value that does not
match its own job's argument — which is what a double claim looks like after the
fact.

**It is also judged on arm64, by QEMU.** `tests/fixtures/a64_sched_witness.kr`
runs 52 of the same properties in a freestanding arm64 image and
`tools/emu-vs-qemu.sh` compares that transcript against `tools/a64emu`
byte for byte — so the arm64 lowering of every atomic the queue rests on is
checked by an implementation nobody here wrote, on every gate, with no hardware.
A second row runs it under QEMU *alone* and pins the count and the verdict,
because the comparison proves the two agree and never reads what they agree on:
delete every assertion and both sides still agree, on nothing.

**One mutation is the whole argument for that witness.** `sched_lock_addr()`
masks its area to a 64-byte boundary, and `SCHED_LOCK_AREA` is a `u8` array, so
that mask is what makes the lock word 8-byte aligned at all — and `LDAXR` /
`STLXR` **fault** on an unaligned address whatever `SCTLR.A` says. Replace the
mask with `SCHED_LOCK_AREA + 1` and the x86_64 host check still reports
**69/69 ok and exits 0**, because x86 does not care; the arm64 witness prints its
banner and then nothing at all. A queue proved only on x86_64 is a queue that has
not been proved where it will run.

**Not measured on hardware yet.** Everything above is the host check, the
mutation campaign and QEMU. The handset needs a power-button press after a swap
that hung past USB enumeration, so the per-core job split — the number that shows
pulling really does load the A76s more — is owed and is not claimed here. When it
runs, the report carries **two independent counts per core**: how many job records
name that core, and how many jobs the core's own worker says it ran. A double
claim, a lost completion or a result written into the wrong record moves one and
not the other, and the queue's own totals stay self-consistent through all three.

## Programs on the big cores: `runon` (2026-09-14)

`runon <mpidr>` chooses the core `krc`, `kr`, `runup` and `run` (with a bare
`/bin` word) run on: `600` or `700` for
the Cortex-A76 pair, `0` for the boot A55 as before. The core is started if it
is not up. The boot core serves the program's console, file and memory calls
while it runs, and keeps USB and the watchdog alive. The self-compile takes
2.82 s on an A76 at 2000 MHz. See docs/BENCHMARKS.md for how it works and what
it measured.

The launcher prints `on core 00000600` before the run and `forwarded service
calls N` after it. A refusal before the handover prints a reason number from
`a64_smp_prog_begin`: 1 core not started, 2 its GIC interface is down, 3 busy,
4 the SVC gate, 5 the exit thunk, 6 the vector table.

## Arrows and scrolling on the glass (2026-09-14)

**The keyboard's bottom row has arrows.** It is now `-` `.` SPACE `<` `^` `v`
`>` ENTER, with SPACE and ENTER at 216 px each. Each arrow is fed to the panel
session's editor as the three bytes a terminal sends (`ESC [ A..D`). The glass
and the cable therefore share one editor: Left and Right edit mid-line, and Up
and Down walk that session's history.

**A drag in the text area scrolls it.** `core/touchscroll.kr` turns touch
samples into whole rows. Dragging down brings older lines into view, and pixels
accumulate across samples. Opposite movements net out first, so a resting finger
that jitters does not creep. What decides a drag is where the finger came down:
one that started on the text scrolls even if it slides over the keyboard, and
one that started on a key never scrolls, so a moving tap cannot scroll the page
under the finger typing. Typing a key returns the view to live, as before.
`tstest` checks the arithmetic, on the handset and in the x86_64 gate, since no
finger touches a QEMU guest.

**Moving left no longer erases.** The editor moves with `ESC [ n D`, and the
panel has a small escape parser (`scr_escape`): D and C move the cursor, and
every other sequence is swallowed. Before, Left and Home printed backspaces,
which the panel erases on, and a printed sequence would have left `[` and digits
on the glass. The per-session column tracker reads the same sequences.

**There is a caret**, a bar under the cell the next character goes into. It is
drawn after the diff paint and removed by forgetting that cell's shadow, which
makes the next flush repaint the cell clean. It is hidden while scrolled back.

Checked on the handset (build 20260914, after `shtest` gained case 11):

* `shtest` 47 passed, 0 failed. The new cases cover the arrow hit test at each
  face's centre (and SPACE and ENTER still answering), `ESC [ 5 D` and `ESC [ C`
  on the panel, an SGR swallowed without moving or printing, and the column
  tracker reading `ESC [ 3 D` as three left.
* `tstest` 19 of 19.
* Over the cable, `echo ac`, Left, `b` echoes `^[[1D`, redraws the tail, and runs
  `echo abc`.
* Pixels read back with `md`: key-face gaps at x=433, 541 and 865 on the bottom
  row, where the old SPACE and ENTER faces were solid, so the drawn layout is
  the one `kbd_hit` answers to.

**Confirmed by a finger** on the same build: the arrow keys edit and recall
lines, and a drag on the text scrolls the history, on the real touch controller.

## Poweroff: it really is a power-off, and the cable really does turn it back on (2026-09-05)

`poweroff` clears `RG_PWRHOLD` (bit 0 of `PPCCTL0`, `0x0a08`) and the handset
switches off. With a cable attached it is back about thirteen seconds later.
Both halves of that sentence are now measured, and for two sessions this
document said the opposite of each in turn -- first that the power-off worked
when the evidence did not show it, then that nobody could tell.

### How it was settled: sweep, do not guess

The failed attempts all picked a register that *ought* to record the answer and
read it: the crash record's cold/warm state, a marker in DRAM, `STRUP_CON4`.
Each discriminated nothing. What worked was to stop choosing -- dump the entire
PMIC register space after every restart and let the difference name itself.

`pmicdump 0 2000` prints all 4096 registers. Ten dumps were taken: seven after a
`reboot` and three after a `poweroff`. Exactly four registers separate the two
groups, with no exception in either direction:

| register | after a reboot | after a poweroff | what it is |
|---|---|---|---|
| `0x00c4` bit 1 | set | clear | unnamed; bit 2 of the same word free-runs |
| `0x098c` bit 14 | set | clear | in the PSC (power sequence controller) block |
| `0x1bba` | `0003` | `0000` | `MT6359_LDO_VRF12_MON` |
| `0x1d1c` | `0003` | `0000` | `MT6359_LDO_VRFCK_MON` |

The last two name themselves in mainline's
`include/linux/mfd/mt6359/registers.h`, and they are the whole argument: they
are the monitors for two **RF rails**, the ones this tree turns on for the
radio. A SoC reset leaves those rails exactly as they were, which is why they
still read `0003` after a `reboot` taken minutes later. They read `0000` after a
`poweroff` because the PMIC re-ran its start-up sequence, and it only does that
if its rails went away.

**LK's own `fastboot oem poweroff` lands on the same four values.** That is
MediaTek's shutdown, not this tree's, so what `poweroff` does is the vendor's
power-off and not an imitation of it.

Beware `0x00c4` as a whole word: bit 2 toggles continuously on an idle handset,
and the `0047`-vs-`0045` comparison that first found this register happened to
sample it the same way both times. Bit 1 is the witness; the rest is noise.

### Why it comes back, and why that is not a bug

MediaTek's *MT6359KP Design Notice (for MT6785)* -- this SoC, this PMIC variant
-- lists charger insertion beside `PWRKEY` as a power-on condition, and gives no
software control to suppress it. That was tested rather than taken on trust: the
wake was refused with a fresh hard power-off three times in a row and the board
came back all three (`offflag` reports the count, and it read 3). A refusal
cannot win.

This is not special to this project. Every phone lights up when a dead one is
plugged into a charger; a stock handset answers it with a charging screen, which
is a booted system with no adb and no USB gadget. This board's `boot` partition
is ApexRift, so without help the same power-on brings up a full kernel with a
console on it -- and a phone the operator turned off is back in the host's
`/dev`.

### The charge state

`main()` reads a request-to-be-off before the framebuffer or USB exist, and if
it is set the boot never becomes a system: the panel backlight goes to zero, the
framebuffer is never initialised, the USB device is never enumerated. From the
host the handset is simply not in `/dev`; from the front it is dark. Verified
end to end on 2026-09-05 -- `poweroff`, then no `/dev/ttyACM*` and nothing on
the USB bus for two and a half minutes with the cable still in, the operator
confirming a dark screen, and the power button bringing it back.

The request lives in **`RTC_SPAR1` bit 0** (`0x05ba`). The RTC is the only block
that outlives the rails -- everything in DRAM is gone and every other PMIC
register is back at its reset default, which is exactly what the power-off
proves. `RTC_PDN1` was not an option: bit 13 there is the fastboot request and
LK clears `PDN1` every boot, which makes it a message to the bootloader rather
than storage. `SPAR1` read `0x0800` on all ten dumps with bit 0 clear, and a
written bit 0 was verified to survive both a `reboot` and a `poweroff` before
anything was built on it.

**Refusing the wake was tried first and does not work.** The first version
powered the board straight back off instead, on the theory that the charger's
power-on was a one-shot. It is not: with a capped counter recording it, three
power-offs were answered by three wakes. A refusal cannot win.

### Turning it back on, and why that is the entry counter

Bits 6:4 beside the flag count boots that entered the charge state without
reaching a shell, and **the cap is one**. So the charger's wake is the boot that
enters the charge state, and the next boot -- the one a person causes by holding
the power button until the PMIC resets the board -- finds the count already at
the cap and comes up as a normal system. Hold power until the screen lights,
which is how every phone works. `poweroff` zeroes the count, so it only ever
counts boots that failed.

That counter is also the anti-brick argument. A charge state has no console and
no USB; if it could be entered on every boot, the handset could only be flashed
by holding volume-down and power.

### The two signals this board does not have

The charge state would rather leave on a button or on the cable. Neither exists
in the MT6359, and both were looked for properly before being given up on.

- **The charger.** `pmicscan` swept all 4096 registers of `0x0000-0x2000`
  repeatedly while the cable was out for twenty-six seconds and back. Nothing
  outside the free-running housekeeping set moved.
- **The power key.** Mainline's `drivers/input/keyboard/mtk-pmic-keys.c` puts
  the MT6359 power key at `MT6359_TOPSTATUS` (`0x2a`) bit 1, active low, and
  this handset reads `0x0006` -- bit 1 set, "released" -- which agrees, and bit
  2 was the obvious remaining candidate for the charger. But `keytest` sampled
  TOPSTATUS **600000 times across three deliberate three-second holds of the
  button** and every single sample was `0x0006`. The register does not move.

**Both absences point at the same place.** begonia's charger is an MT6360 on a
bus this tree has not brought up; charger detection lives there rather than in
the main PMIC, and the key most likely does too. That is the next step for
anyone who wants "tap to wake" or "unplug switches it off" here. (The charger
half is done: MT6360 CHRDET_STAT bit 4, and the charge state switches off when
the cable leaves — 26f422d, 90489dd, 2026-09-06. The power key is still not
found.)

### What the charge state can still see: the battery

Unplugged, the charge state has nothing to tell it the cable is gone, so it
would idle dark until the cell was flat. AUXADC works and is already trusted for
`bat`, so a reading below 3500 mV -- three consecutive readings, because one
failed conversion is not a low battery -- switches the machine off for real,
with the request re-armed so plugging it back in returns to the charge state
rather than booting. That is a floor, not a charger detector: an unplugged
handset still idles dark until it reaches it.

### The tools this left behind

| command | what it is for |
|---|---|
| `pmicdump <lo> <hi>` | every 16-bit PMIC register in a range; the diff is the point |
| `pmicscan <sweeps>` | sweeps the whole space repeatedly and logs any register that moves; ~1.3 s per sweep, so the stimulus must be *held*, not tapped |
| `pmicwatch <n>` | the same idea for a handful of registers at ~0.3 ms per read |
| `keytest <n>` | every distinct TOPSTATUS value over a window -- counts values instead of logging transitions, so the answer cannot be crowded out and the timing of the press does not matter |
| `offflag [set\|clear]` | the RTC stay-off request, its entry count, and TOPSTATUS |
| `bootreason [wide]` | scans DRAM for MediaTek's `pl_boottags`. **It finds nothing on this handset** -- LK reclaims the region before ApexRift runs, and the six raw magic hits a wide scan reports are all self-matches on the constant in our own image. Kept because that negative is worth being able to re-check. |

`pmicscan`, `pmicwatch` and `keytest` buffer into memory and print afterwards,
because the measurement that matters most -- pulling the cable -- takes the
console with it.

### The tests

`tools/begonia-poweroff-check.sh` asserts the observable that matters: after
`poweroff`, the handset does not return to `/dev`. **It leaves the phone off
when it passes, and neither it nor its campaign belongs in any gate or in a
routine run.** Nothing on the host can recover a handset in the charge state --
no console, no USB, and LK stops in fastboot only if the RTC bit was set from a
console that by then does not exist -- so the way back is a person holding the
power button. Between them they cost about twenty minutes and five real
power-offs. Run them when the power path changed, and say so first.

`tools/mutate_poweroff.sh` proves those assertions are not vacuous, which this
file has needed twice. Every mutant in it breaks the chain *before* the charge
state -- the flag refused, never read, the rails never dropped, the cap
forbidding entry, the state falling straight through -- because a mutant that
reached the charge state would leave the handset needing a finger and stop the
campaign dead. `APEX_HANDSET=1 APEX_FLASH=1 tools/mutate_poweroff.sh M5` runs one round.

**Two things that campaign got wrong on its first run, both now fixed in it.**
M2 removes the read of the stay-off request -- which is also the branch that
CLEARS it -- so it left the flag set in an RTC that outlives reflashing, and the
next build read it and correctly entered the charge state before any console
could exist. A mutant's leftovers must not be the next mutant's input, so every
round now clears the request over the console first. And when the board did not
come back, the script printed a note and skipped onward, producing rows that
looked like results; it now stops and names the power button.

M5 also has to be watched. Written as a `return` at the top of the charge state
it is rejected by krc as unreachable code -- a kill at the compiler, which never
runs a single assertion in the check script and is therefore no evidence at all.
It empties the loop instead, so it compiles, boots, and is killed by the
handset's return to `/dev`.

### `screenoff` is the old behaviour, under its own name

Dimming the backlight without ending the session is genuinely wanted, and it is
what the idle timer calls -- an idle timer that switched the machine off would
end a session somebody is still in the middle of. That part is unaffected.

## The kernel this handset boots lives on the handset (2026-09-06)

Flashing a new kernel to this phone costs about twenty minutes and a cable.
`kexec` removed the reboot; `kstage` removed the cable; arming removes the
operator. What is left is a phone that boots the image on its own storage.

### The chain

    ufs mount rw                      # the block layer onto `userdata`, writes unlocked
    upload <hex>                      # or `netload <ip> <port> <path>` over wifi
    kstage                            # write it to `staged.img`
    kstage arm                        # bind an arm record to exactly those bytes
    reboot                            # the next boot enters it, on its own

Manual swaps still work and need no arming: `kstage load` then `kexec go`
replaces the running kernel with no reboot at all. Measured across three
generations in one session — flashed `20260906-212158`, first swap
`20260906-212247`, second `20260906-213316` — with the volume mounted and read
back on both sides of every swap.

### The 4 MiB cap came from the filesystem, and it is gone (2026-09-15)

`kstage` refused anything over 4 MiB (4,194,304 B). That number sat just under
ArFS's file cap of 4,243,456 B (12 direct + 1024 single-indirect blocks), so
`kstage` could not stage any kernel built since the compiler moved into the
image: a current Image is 13.5 MB. The
double-indirect tier removed the file cap, and `kstage_max_bytes` is now the
upload buffer's payload (`beg_upload_payload_cap`: 32 MiB less the 8-byte length
header), since a larger image could not have been uploaded to stage in the first
place. A `staged.img` bigger than that is refused with 330 `E_KSTAGE_TOO_BIG` on
read-back, never truncated to fit.

**Measured on the handset**, 2026-09-15, `ufs mount rw`, two builds:

    first stage (build 20260915-195902-41d60fc)
    kstage         staged bytes 13510212   fnv1a e46c272ebdb47b33   (host: e46c272ebdb47b33)

    re-stage and a DISCRIMINATING read-back (build 20260915-204247-5cbbd3e)
    upload Image   13510212 bytes, fnv1a 1074f9f5cb4d8da8 (verified)
    kstage         staged bytes 13510212   fnv1a 1074f9f5cb4d8da8
    upload scrub   14,000,000 random bytes, fnv1a 0eb07a17f9d31767 (verified)
    kexec          image magic 5f123c19 -- NOT an arm64 kernel image, refusing
    md 50CE2640    f65f7d3f (the scrub's bytes; the image has 46464646 there)
    kstage load    read back bytes 13510212   fnv1a 1074f9f5cb4d8da8   magic 644d5241
    host           python3 tools/fnv.py < build-phone/Image  ->  1074f9f5cb4d8da8
    md 50CE2640    46464646 46464646 0a7d0a46 | 916de086 (image's last bytes, then scrub)
    kexec go       version: 20260915-204247-5cbbd3e, boot seq 360 -> 361, hlog 16 entries

**What the second read-back proves, and why the first did not.** `kstage load`
reads into the same buffer the upload fills, so right after staging, the buffer
already held the identical image. A read-back that wrote nothing at all would
still have printed the right FNV. The scrub closes that. It is a verified
random upload *longer* than the image, so every one of the image's 3299 blocks
held different bytes before the load (checked on the host against the scrub
file). `kexec` refusing its magic and `md` at the image's tail witness that on
the phone. After the load the FNV matches the host over all 13,510,212 bytes,
and the bytes one past the image's end are still the scrub's. So every byte
the FNV covers came off UFS, through ArFS's double-indirect tier, and the read
stopped at the file's size.

The volume's superblock version word (`ufs peek` on its first LBA, word 1) read
`1` before the write and `2` after it: the first double-indirect allocation
stamped it. The files already on the volume (`btlinkkey`, `dmatest.txt`, whose
contents still read back) were listed after the write and again after the swap
and a read-only re-mount, and free blocks fell by exactly 3010: the first stage's
3299 data blocks, one single-indirect, one double-indirect and three leaves,
less the 294 of the 1.2 MB `staged.img` it replaced. The volume was upgraded,
not replaced. The same-size re-stage left free blocks at 29451 and the version at 2,
with all three files still listed.

**THE FLASHED LOADER CANNOT READ THIS VOLUME ANY MORE (2026-09-15).** The
kernel in the `boot` partition — the one that runs `kstage_autoboot` (its build
is the one the 2026-09-06 arm/reboot table below names as "the flashed") —
predates format version 2: it has `FS_VERSION = 1` and refuses a version-2
volume with 246 `E_FS_VERSION`. That is dormant today only because the PMIC arm
bit is 0, so the loader returns before touching storage. After `kstage arm` and
a reboot its `fs_mount` would fail with 246 in `ar_errno`, it would go back to
the ramdisk (`kstage_boot_back`), and it would **not boot the armed image**. The
246 is the cause to look for; note that this loader path prints no message of
its own for a failed mount, so the symptom on the console is only the flashed
kernel reaching its shell. So the flashed loader must be re-flashed
from a build containing format version 2 **before** `kstage arm`, and before any
later plan (the journal, the fallback) that has the flashed kernel read or
write this volume. Until then, do not arm.

**RE-FLASHED THE SAME DAY.** `tools/begonia-cycle.sh` flashed
`20260915-222203-ce4ec9c` (format version 2) into `boot`. Witness: that kernel,
booted by LK with no swap, ran `ufs mount` and listed the version-2 volume --
`staged.img` at 13,510,212 bytes, `btlinkkey`, `dmatest.txt` -- then `ufs umount`
returned it to an empty ramdisk. The loader can read the volume again.

### What is armed is an image, not a filename

`staged.arm` was 24 bytes -- a magic, the image's FNV-1a and its length --
in every build before plan 4 Task 2 (2026-09-22). It is now written as 32
bytes: the same three words plus the armed image's stamp FNV, found by
scanning the image for core/stamp.kr's sentinel at the moment it is armed
(`kstage arm`, not at boot). **Both readers still accept the old 24-byte
form**, and read it as "stamp absent" rather than refusing it -- see
"Re-arming after this landed" below, which is the whole reason that
compatibility exists. The loader reads `staged.img` back through the
filesystem and the block layer and enters it only if the length is one of
the two it understands and the fnv1a/bytes it reads back match the record.
So **re-staging disarms**: a new image has a different checksum and is
refused until it is armed in turn. The checksum is verified at boot rather
than trusted from arm time, because arming proved the bytes were good
*then*, and the thing about to be jumped into is what the storage returns
*now*.

`kstage` refuses to do anything at all unless the block layer is on UFS. On the
ramdisk it would stage an image that is blank at the next reset, and `kstage
arm` would report a handset armed to boot a file that will not be there.

**Re-arming after this landed.** A phone armed by a kernel built before plan 4
Task 2 carries a 24-byte `staged.arm` with no stamp. That is fine and boots:
the compatibility path exists precisely so a phone armed yesterday is not
bricked by a kernel swapped in today. What that phone does NOT have is a
recorded stamp for `hl_should_act`'s fallback (plan 4 Task 3) to compare
against -- `kstage status` says so plainly ("old 24-byte record ... stamp
unknown"). There is no command that upgrades a record in place; the only way
to get a stamped one is to run `kstage arm` again once a kernel carrying this
code is what is running, which re-reads `staged.img` off the volume, scans it,
and writes the full 32-byte record. Re-arming is exactly the operation this
section already documents as safe and normal (`kstage arm` always names the
image on the volume NOW), so there is no new procedure here beyond: after a
swap to a Task-2-or-later kernel, run `kstage arm` once more if a stamped
record is wanted.

### One jump per FAILURE, and that is the entire safety argument

A boot path that can enter an image off the filesystem can enter a *broken*
image off the filesystem, on the one handset there is, whose only console is the
link the dead kernel was serving. This is not hypothetical: the session that
produced the working swap produced nine bad kernels first.

So the loader sets a latch — one word in DRAM at `0x4D0B0000`, outside the
`BEG_OURS` range the kexec clean covers, written back with `dc cvac` because the
trampoline turns the caches off a few instructions later — immediately **before**
the branch. The staged kernel sees it set (DRAM survives a kexec) and does not
swap again, so a kernel cannot enter itself in a loop.

**THE LATCH ALONE IS NOT ENOUGH, AND THE FIRST VERSION SHIPPED WITHOUT NOTICING.**
Measured on the handset: arm, reboot, and the staged image runs — then reboot
again and the **flashed** one runs. A warm reset preserves DRAM, so the latch was
still set and the loader refused. The phone alternated, and "the kernel on the
storage is the kernel this handset runs" was true once per cold boot.

The two outcomes leave the same latch: a staged kernel that reached its shell,
and a staged kernel that died and was watchdog-reset back into the flashed one.
The only thing that differs is **which kernel is asking**, so the loader records
its own build-stamp FNV beside the latch before jumping, and a kernel that
reaches its shell compares:

* **recorded stamp ≠ mine** — I am not the kernel that jumped, so the jump worked
  and I am the staged image. Clear the latch; the next boot swaps again.
* **recorded stamp = mine** — I am the kernel that jumped, back here because the
  swap failed. Leave it set. One attempt is all a broken image gets.

A staged image *identical* to the flashed one reads as a failure, because the
stamps match. That is degenerate — staging the image you just flashed — and it
fails toward not swapping, which is the safe direction.

So: a staged kernel that hangs is reset by the watchdog, the flashed kernel comes
back, sees its own stamp in the record, refuses, and reaches its shell. **One bad
automatic boot costs one reboot and then there is a prompt.** Garbage DRAM
reading as the magic skips the swap, which is the direction a wrong guess should
fail in. `kstage retry` clears the latch by hand; `kstage status` prints both
stamps, the arm record and the current exception level.

**MEASURED ON THE HANDSET, 2026-09-06**, all four paths:

| test | result |
|---|---|
| arm, reboot | boots `20260906-230859` — the staged image, not the flashed `230804` |
| reboot again | **still** `230859`; before the stamp fix this fell back to the flashed one |
| arm a kernel that spins forever (valid header, 8 KB, never pets the watchdog) | console gone 87 s, then the **flashed** kernel, latch set, `the kernel that jumped e1dae9026bedbc12` = `this kernel e1dae9026bedbc12`, no retry |
| `kstage retry`, reboot | back to the staged `230859` |

The handoff log after a *failed* swap reads `KX OLD`, `KX JUMP`, all four
trampoline crumbs, and then the entries of the boot that followed the watchdog
reset — so it cannot by itself say whether `KX NEW` came from the swapped-in
kernel or from the recovery boot. `kstage status` is the instrument that answers
that; the log is corroboration.

The flashed image in `boot` is never touched by any of this. It is what runs the
loader, and `kstage disarm` returns to it — a bad staged kernel cannot take away
the thing that would replace it.

### Where the loader sits, and why it costs thirty seconds

Last in bring-up, after the panel and USB. Loading right after the filesystem
comes up would be much faster and would take the swap decision where nothing can
report it: no console on the wire, no shell, and a splash the shell has not
cleared. On a handset with one console, a boot path that can enter another
kernel has to be able to say that it did.

It runs *before* the boot-attempt counter is cleared, so a jump is recorded as
"this kernel did not reach a shell" — which is literally true. A staged kernel
that dies repeatedly therefore still reaches the watchdog's fastboot fallback
after three tries instead of being laundered into a clean boot on the way out.

The loader mounts read-only. `bdufs_unlock` is not called, so an automatic path
that runs before anybody has typed anything cannot change the volume it reads.

## Developing by hot swap (2026-09-15)

`APEX_HANDSET=1 tools/begonia-swap.sh [--no-build] [--no-preflight]` is how a kernel reaches this
handset during development. It builds, **runs the image under a64emu before the
phone sees it** (Stage 0 below), uploads `build-phone/Image` (13.5 MB, ~15 s,
FNV-verified), checks that `kexec` accepts it, runs `kexec go` and polls
`version` until the new build id answers (~14 s). A flash cycle proves the
bootloader path, which has not changed in weeks. A swap on every iteration proves
the swap path, so its failures are found in the loop rather than on the day it is
needed. There is no fallback to flashing: a failed swap is reported with its
stage and the handoff log, and the script exits non-zero.

**A device node is not a live kernel, and the swap now refuses rather than
discovering it the hard way.** `console_up` tests only that `/dev/apexrift`
exists, and that symlink outlives the kernel — the note below about it never
disappearing across a kexec is the same fact from the other side. So a handset
hung past USB enumeration passes the console stage and then answers nothing.

Measured on 2026-09-26, which is why the check exists: with the phone hung and the
symlink still present, the script sailed through `console_up`, read an **empty**
`version` reply, concluded the running build differed from the new one, and went on
to spend minutes in `upload-arx.sh` against a corpse. The swap could never have
been verified either — the final step polls `version` for the new build id, the
same command that had just produced nothing.

It now refuses with **exit 2** and says to power-cycle the handset. **One retry
first, and only on the empty path:** there is normally a single `version` call
because a second costs every swap five more seconds of console window, and that
reasoning holds for a phone that *answered*. A phone that answered nothing has
already paid the window, and refusing a swap that would have worked — because a
busy handset missed one five-second window — is its own kind of wrong. The retry is
free on the happy path.

**What counts as a swap is the build id.** The console alone proves nothing:
`/dev/apexrift` never disappears across a kexec, because the new kernel
re-enumerates USB before the host drops the device. A failed swap is
watchdog-reset into the flashed kernel, which also brings the console back.
The id is read from the Image being sent, not from `begonia.kr`, which can hold
a newer stamp than a `--no-build` Image. `kexec go` needs about ten seconds of
held capture, because a three-second one closed the port before the phone acted
on the line.

**Before the upload the script checks the page rule** ("The page rule" near the end of this
file): it asks the running kernel for its table with `mmu`, reads the new Image with
`tools/tablepages.kr` and warns when the pair is one that fails. It never refuses, and it
says `NOT CHECKED` when it could not tell.

**Do not type `smp`, `sched`, `runon`, `smpsha` or `locktest` before a swap.** They start other cores,
and no kernel here can switch one off again before a jump. A kernel with the page-rule fix refuses
`kexec` in that state (error 511; `reboot` clears it). An older one, including any flashed
before the fix, jumps anyway with the other cores still running, and the kernel it
jumps to does not know: 511 sees only cores this boot started or tried to start.

### An image shorter than its own header is never staged, vouched for or entered (phone-observe, 2026-12-06)

Offset 16 of an arm64 Image header is `image_size`. krc writes it for the raw image, and
`tools/begoniapack.kr` (`bp_stamp_header`) re-stamps `build-phone/Image` with the final
packed length, so every image the build produces carries its own length. A truncated upload
can still reach `KX SHELL` under Stage 0 when everything it runs is in its first ~2 MB, so
the length is checked against the header rather than trusted. `boards/begonia/kimg.kr`
does the check. Six paths call it, and each refuses before the step that would make a
refusal too late:

- `kexec`, before the dry run, so a plain `kexec` says so too;
- `kstage`, before anything touches the volume, so a good `staged.img` is never replaced;
- `kstage load` and `kstage arm`, before they vouch;
- the armed boot (`kstage_autoboot`) and the known-good fallback (`fb_try_good`), before
  the latch, so a refusal never spends the one automatic jump of a power cycle.

A refusal prints its prefix -- `kexec:` for the command, `kstage:` for `kstage`, `kstage load`,
`kstage arm` and the armed boot, `good:` for the fallback -- then `the image is shorter than
its header's image_size, error 484` (or `the image header declares no image_size, error 485`),
then the header's `image_size` and the bytes actually there, and journals the code. **There is
no escape hatch**: `kexec go unstaged` is refused the same way, and an `image_size` of 0 is
refused rather than waved through.

What the check trusts is ApexRift's own build: there, `image_size` is the file length (krc
and `bp_stamp_header` write it), so for an ApexRift image a refusal means a truncated
transfer or a builder that did not write the field, and the fix is to rebuild or re-upload.
**It is not a general arm64 rule.** In the Linux boot protocol `image_size` is the
*effective* size, BSS included, so a stock Linux `Image` always declares more than its file
holds -- and a non-ApexRift image is refused here by design, as "shorter than its header's
image_size". This kexec passes no device tree and enters only ApexRift kernels, so that is
the intended behaviour, not a false refusal.

`kstage` also refuses, before the size check, an upload under 4096 bytes (`kstage:
implausibly small for a kernel, error 505`) and one without the arm64 magic at 0x38
(`kstage: NOT an arm64 kernel image, error 504`): it is the one path with no magic check of
its own ahead of it, and anything uploaded can be staged. Codes are in `docs/ERRORS.md` (484
`E_IMAGE_SHORT`, 485 `E_IMAGE_NO_SIZE`, 504 `E_IMAGE_NOT_ARM64`, 505 `E_IMAGE_TINY`). The
placement of every call is pinned by `tools/check_phobs_wiring.py` (W10-W13, W16, W17, W23).

**An Image without its baked-in blobs is warned about (2026-12-07).** The build
places three blobs after the kernel -- the on-phone compiler (`krc_begonia.arx`),
the KernRift runner (`kr_begonia.arx`) and the kernel's own source
(`self_begonia.kr`) -- and all three are gitignored inputs in `build-phone/`. A
build from a git-archive scratch has none of them: the Image is 10,035,256 B
instead of 13,510,212, boots fine, and the phone has no `krc`, `kr` or
self-compilation. One went to the handset unnoticed. `begonia-swap.sh` now runs
`tools/image-slots.sh` on the Image before the pre-flight and the upload; each
empty slot prints a `WARNING` naming the missing blob and what the phone will
lack. It warns and never refuses.

### Stage 0: the image runs under a64emu before the phone does (2026-09-26)

Asked for on 2026-09-16 — *"make the unknown images go through the ar64 emu before
it actually swaps, so it can check for conserns"* — scheduled as its own plan, and
**never wired up**. Every swap between then and now went to the handset unchecked.

`begonia-swap.sh` now runs `tools/a64emu.kr --machine=begonia` on the exact bytes
it is about to upload, from the image's first instruction, and stops when the guest
writes the `KX SHELL` handoff tag. Three things must all hold, and all three come
out of one run:

| | |
|---|---|
| the stop reason is `handoff tag reached` | not a fault, not an undefined instruction, and not the step limit |
| `want 0x4b58205348454c4c FOUND` | the boot got to its shell, rather than merely not crashing early |
| `unmodelled … w 0` | the guest wrote to no address this profile does not model. A *read* of an unmodelled block is normal and logged; a **write** is a kernel putting bytes somewhere nobody has accounted for |

Measured on the current image: **`KX SHELL` reached in 551,091,870 instructions,
no unmodelled write, 56 s.** The step budget is 700 M because the tag lands
between 540 M and 560 M (`docs/EMULATOR.md`) — a budget that merely fits turns one
slow boot into a refused swap, and a first attempt at 200 M reported NOT FOUND on
a perfectly good image for exactly that reason.

On a deliberately corrupted image (40 bytes zeroed past the arm64 header) it stops
at `--- a64emu: undefined instruction ---`, step 1221, one handoff tag, and exits
**8** having printed the whole diagnostic and *"this image is NOT being sent"* —
before `console_up`, so nothing reached the phone.

**`--no-preflight` skips it and says so:** `pre-flight SKIPPED -- this image has
not been run anywhere`. A safety check that can be turned off silently is one
nobody can tell was turned off.

**WHAT IT CANNOT CATCH, AND THE EXAMPLE IS TONIGHT'S.** Nothing about caches, real
device timing, or the analogue world. The 2026-09-26 hang is the exact class it
misses: that kernel reached its shell *and brought up USB* on real hardware, then
went silent in both directions and needed a hand on the power button. An emulator
that stubs the USB controller cannot see that. This complements the health checks
and the flashed fallback; it never replaces them.

**It is an exit code, not an `ERRORS.md` number.** That registry numbers failures
the *kernel* raises, and this refusal happens on the desktop before anything is
sent — the same treatment the console (2), upload (3) and identity (7) stages get.
The handset half of the plan, where the kernel itself refuses to `kexec go`, is the
part that would earn a number, and it needs a64emu running as an arm64 ARX program.

### The first failure it found: stale cache outside the cleaned range

A disabled D-cache is bypassed, not emptied. Its lines stay valid and are served
again when SCTLR.C comes back on. The trampoline cleaned and invalidated the
source and `BEG_OURS` (the image plus 48 MiB). The new kernel writes its
handoff log, crash record and record scratch page, at 0x4D040000-0x4D0F0000,
with the caches off, straight to DRAM. It then turned them on and read back the
*old* kernel's lines for the same addresses.

On the build where this showed, the swapped-in kernel stayed alive: touch
worked, the backlight timer ran and the shell ran on the glass. But USB bulk
carried nothing, the panel was smeared, and bring-up re-ran about 36 times, all
without a reset. It failed twice. The same code with nine hlog tags added
swapped cleanly, because which lines are still cached depends on timing and
layout.

**The witness** is the handoff log after a swap. It keeps the new kernel's
pre-MMU tags (`KX NEW` through `KX MMU2`) only if the kernel *doing* the swap
cleans everything:

```
swapped by the old trampoline    entries 6    KX OLD, KX JUMP, KX MMOK, KX REC, KX ROK, KX SHELL
swapped by the fixed trampoline  entries 16   KX OLD, KX JUMP, KX NEW, KX IRQ, ... KX MMU2, KX MMOK, ...
```

The code that had failed twice, rebuilt at the same size, came up healthy when
the fixed kernel swapped it in. The clean now runs from the destination up to the
framebuffer at 0x7D800000, which is mapped Device and never cached: 16.4 million
lines, a fraction of a second. The fix lives in the outgoing kernel, so the
first swap out of an unfixed kernel still reads stale lines. Every later swap
does not.

The hlog now also carries `KX VEC`/`KX VOK` (vectors), `KX MMU2`/`KX MMOK`
(translation on), `KX REC`/`KX ROK` (record), `KX SHELL`, and `KX FAULT` and
`KX RST` from the fault path. A swap that dies after the panel paints now names
where.

### The second failure it found, and it is still open: a boot that comes up alive, broken, and with nothing to say (2026-09-21)

**Two of seven swaps in one session came up like this.** The handoff log showed
the full ladder through `KX SHELL`, USB enumerated and answered control
transfers, and the watchdog was being fed. What did not work: the panel was
smeared, and USB bulk carried nothing, so the cable console was silent. After
the first of the two, the operator reported that the shell on the glass still
took touch input -- an observation of that boot, not something captured from
the second. Both were recovered by a hand power-press, and both times the
flashed kernel came up normally, confirmed at the console with `version`.

**What makes this one worth a section is what the first of them did not
write**, which is where the volume and the record were read. It created no log
file at all -- `log/current` still named the previous boot and no newer file
existed on the volume -- and it wrote no crash-record entry: reading 400
entries back found only the milestones of the boot before it. Its `hlog` tags,
which are written to a different page before the MMU is on, did land. The
second failure was recovered without that read being repeated, so what is
measured here is one boot, not two; what the two share is the symptom set
above. So the failure corrupts kernel data while the code around it keeps
running, and it takes out **both** instruments this whole design exists to
provide, in the one case they were built for.

**What it is not. Each line is either a measurement of this incident or a
property of the tool, and says which:**

- *The wave's own code* (measured). The same source booted in four different
  builds that night, and the exact image that had failed booted on the third
  attempt.
- *The compiler's static-table cap* (a property of the pinned krc, not a
  measurement of this incident): its tables grow on demand, so there is no cap
  to hit. See the KernRift notes on the fix.
- *New compiler warnings* (measured). 18 before the wave, 18 after, the same 18.
- *The pre-jump wait loop*, the flush above (read out of the image). It was
  disassembled: bounded by the architected counter, and it exits at once when
  the frequency reads 0.
- *`fn_addr`'s arm64 range, and its register* (measured). All 33 sites compared
  between the old ADR+NOP and the new ADRP+ADD encodings: identical targets and
  identical destination registers.
- *The outgoing kernel's journal and UFS state* (measured). The probe build
  swapped **out of** a journal-carrying kernel and booted.
- *The image bytes* (measured). The same image failed twice and then booted.

**It is open.** Two failures is a small sample, the trigger is unknown, and
nothing above is a diagnosis -- it is a list of things that are not it. What
would have caught it is the next plan -- the boot health checks, in
`docs/superpowers/plans/2026-09-16-health.md`. Its `BEG_HL_USB` check turns
bulk that never carries data into a FAIL rather than a silence; its DRAM
read-back witness compares an uncached read against a cached one, which is the
only way to see a stale line; and its task 5 takes a jumped kernel that judges
itself BAD back to the flashed one without a human. The constraint this
incident puts on all of them: **none of them may depend on the journal**,
because this failure is exactly the one that destroys it. The verdict has to
reach DRAM and the panel on its own.

## The journal: the reason a boot failed, on the phone's own storage (2026-09-16)

Every error this shell names in words now reaches a file on `userdata`, and that
file survives the reset that produced it. Before this, a handset that hung,
watchdogged and came back had nothing to say about why: the console that printed
the reason went with it, and the crash record's ring is binary kinds and args.

```
apex > journal
journal: log/boot-000064.txt
  pending 0  to copy 0  suppressed 0  write failures 0  rotation failures 0  recovered 0
+1.050s WRN rec 0 kind 1 arg 0x4245474f4e494131
+1.050s WRN rec 0 kind 7 arg 0x5553425f53544152
+1.050s WRN rec 340 kind 10 arg 0x000000004d040000 a cross-boot region lies inside the claimed pstore extent
```

(Build `20260920-230602-95bfe82`, boot seq 375, the final fix wave's own image.
The `+1.050s` lines are this boot's own milestones, written into the crash
record before the journal opened and copied into the file by `jr_start`'s pull,
so they are live lines and `recovered` is 0. The args are ASCII:
`BEGONIA1` and `USB_STAR`. The third is not a milestone: `kind 10` is the
memclaim audit, and `0x4D040000` is the crash record's own base, which lies
inside the extent MediaTek's boot chain documents as its pstore.)

**This is the block the final fix wave is measured against**, and the three
things that changed in it are the wave's B1, B2 and A2/C5. The `rec 0` lines no
longer end in `unknown error`: `jr_format_rec` used to explain a code of 0,
which is not an error, so every milestone line carried a wrong sentence. The
memclaim line now carries **340** and the registry's own text, where it used to
raise a private `1` and render as "block index out of range" -- a wrong
explanation of a correct entry, which is the failure this whole subsystem
exists to prevent. And the counter line gained `to copy` (entries the walk
deferred because the ring was full, which is not the same thing as
`suppressed`, and is deliberately printed beside it) and `rotation failures`.

Same command, same output shape and the same file layout as x86_64's `journal`
(`core/journal.kr` is shared; `kernel.kr` and `boards/begonia/begonia.kr` each
supply the volume, the clock and the flush point).

### The volume is `userdata`, mounted at boot, and the write latch is open

`beg_journal_volume()` runs late in bring-up, after USB and the timer and
**before `kstage_autoboot()`** — kstage can enter another kernel and never
return, so anything recording why a boot went wrong has to be recording first.
It mounts ArFS on `userdata` and calls `bdufs_unlock()`.

This is the first automatic path on this board to open the write latch. The
handset's own documented default is read-only (see *ArFS on the handset's own
storage*), and kstage still reads without unlocking. What bounds it is not the
latch but the window `bd_use_ufs()` installs: writes are confined by GPT name to
the 32768 clamped blocks of `userdata`, twice over.

**It mounts. It never formats.** A boot path that reached for `fs_mkfs` after a
failed mount would eat the operator's `staged.img`, their `btlinkkey` and every
previous boot's log to make room for a log about the failure.

**Every failure goes back to the ramdisk and leaves the journal in RAM.** That
covers no UFS backend, no ArFS volume, and (since round 1) a log file that would
not open. A failed `jr_start` locks writes again *and* returns to the ramdisk:
round 0 only relocked, which left the shell on a volume it could read and not
write. In every case `journal` prints `no file -- RAM only` and counts what is
pending. It never opens a log on the ramdisk instead, because that volume is
blank every boot: a file there would claim a durability it does not have.

**A dead timer means no journal at all.** `jr_flush` refuses to write until
`hz/20` ticks have passed since its last try. With `sys_ticks()` stuck, that
never happens, so a journal started on such a boot would never write a line.
`beg_journal_volume` therefore watches the tick for up to 50 ms of the
architected counter, which runs whether or not the GIC delivers. If the tick
does not move, it mounts nothing and prints `journal: the timer is not ticking,
so nothing could ever flush -- RAM only`. Round 0's comment claimed the events
would still reach the file on overflow; that was wrong. Since round 2 the
refusal also has its own code, **339** (`E_SH_JR_NO_TICK`), and goes into the RAM
ring as `ERR timer 339`, like the two mount refusals next to it. `journal`
then counts it as pending, which is the only place this state stays visible
once the splash is gone. The handset's timer always runs, so this path is
proven from source (rules `journal-needs-a-ticking-timer` and
`tick-refusal-is-coded-and-journalled`), not on the phone.

**The journal's own failure is printed, not journalled.** A failed `jr_start`
prints code 337 (`E_JR_WRITE`) with its text. It never prints `ar_errno()`,
which `jr_start` does not set, so that value would be stale. The failure is
already counted in `jr_write_failures()` and raised into the crash record by
`jr_start` itself.

**One flush before anything can jump (final wave).** `beg_journal_volume` ends
by waiting out `jr_flush`'s storm bound -- `hz/20` ticks, stamped by `jr_start`
itself, bounded by the architected counter so a timer that stops costs 100 ms
and not the boot -- and then flushing once. Everything the recovery walk just
queued is on the volume before `kstage_autoboot()` runs, and that call can
enter another kernel and never return. This is a flush on the way **in**, not
on the way out, so it does not reopen the plan's ruling that nothing flushes on
the path to `reboot`, `poweroff`, `halt` or `kexec`: the device has just been
written to, nothing has been torn down, and a failure has the rest of the boot
to be reported in.

**Measured, 2026-09-21.** A probe build of the same source wrote its own
numbers into the handoff log -- which needs no filesystem and survives a reset,
so it can witness a boot that never gets as far as a log file -- and the tag at
the end of `beg_journal_volume` read **`jr_flush` returned 128 lines written**,
with `kstage_autoboot` not yet entered. That is the recovery walk's whole
ring on the volume before anything can jump. Reference values from the same
boot, for the next person holding a probe build: `rec_base` `0x4D040000`,
`rec_seq` advancing on an event, `CNTFRQ` 13 MHz, `bd_use_ufs` 32768 blocks,
`jr_start` 1, `sys_ticks()` 94 at the flush, `usb_ctrl_config` 1, USB tx count
776, framebuffer base `0x7E390000`.

**What that ruling overstates.** It adds that "the DRAM crash record, which
needs no filesystem, is what covers that window". For a **shell** error it does
not: `beg_sh_err` routes to `jr_event` and never `rec_event`, so an error
raised where no flush point follows is gone with the RAM ring rather than
waiting in DRAM for the next boot. Measured in the final wave: an error typed
immediately before `reboot` *does* survive, because the main loop flushes
between commands. What is not covered is an error raised inside a command that
never returns, and the window this flush now closes.

`kstage_autoboot()` had to learn about this. It used to perform its own
`bd_use_ufs` + `fs_mount`. It now checks whether UFS is already live
(`ks_reuse`). When it is, kstage neither mounts nor returns to the ramdisk on a
refusal (`kstage_back(journal_holds)`), because switching volumes under an open
journal would leave `jr_ino` naming an inode on a volume the block layer had
left.

### Writing the whole partition needs a hand `ufs mount rw` (code 338)

Round 0 left a hole. The boot latch leaves the block layer on UFS with writes
open, and `ufs mkfs` and `ufs wtest` were guarded only by that latch. On a
freshly booted phone, one command would have formatted the owner's volume.

The latch now means only that the block layer may write. A separate flag,
`beg_ufs_hand_rw`, means that a person asked for write access to the whole
partition. Only the `ufs mount` handler sets it, and only when `rw` was typed.
Any other `ufs mount`, `ufs umount` and every return to the ramdisk clear it.
`ufs mkfs` and `ufs wtest` call `beg_ufs_hand_rw_ok()` before their first write
and otherwise refuse with **338** (`E_SH_UFS_HAND_RW`, docs/ERRORS.md). So does
`fsck fix` on UFS (ArFS integrity stage 1, 2026-12-23; see "fsck and crcbench on
the phone" below); a plain `fsck` writes nothing and needs no gate.

**No automated path types either command (round 2).** Round 1's handset campaign
proved the refusal by typing `ufs mkfs` on the phone. The only thing between
that and a format was a set of rules that read source text. The re-review
showed three changes that still pass those rules and would have formatted the
volume: an extra early return ahead of the gate, the flag set to 2, and a
miscompile. So the refusal is now proven through **`ufs perm`**, which calls
the same `beg_ufs_hand_rw_ok()` and writes nothing. It prints either the 338
refusal or `writes to the whole partition: allowed`. Measured on the handset
(build `20260916-151524-1cb24fa`):

```
apex > ufs perm            (fresh boot)
  ...                      (the controller status `ufs` always prints)
perm refused, error 338
writes to the whole partition need a hand `ufs mount rw` first
  writes are open for the journal only -- type `ufs mount rw` first
apex > ufs perm            (after `ufs mount rw`)
writes to the whole partition: allowed
apex > ufs perm            (after a plain `ufs mount`, and again after `ufs umount`)
perm refused, error 338
```

Rules in `test.sh` check, from source, that:
- `ufs mkfs` and `ufs wtest` call that same gate before any write, and so does
  `fsck fix` on UFS (`tools/check_begonia_journal.py`, rule `fsck-fix-needs-hand-rw`);
- `ufs perm` calls it and writes nothing;
- only `ufs mount rw` sets the flag, and a remount or a return to the ramdisk
  clears it;
- no file under `tools/` and none of the gate scripts contains either
  partition-wide command at all, even in a comment. The rule cannot see a
  command assembled from pieces at run time; its docstring says so.

**The allowed case of the real commands has never run on the handset**: a
`ufs mkfs` that is allowed through formats the volume, and an allowed `fsck fix`
on `userdata` repairs the owner's volume, which no gate may do on its own.

The handset campaign ends every run, including a failed one (EXIT trap), by
swapping its baseline image back in with `begonia-swap.sh --no-build --force`.
`--force` requires the `boot seq` in `version`'s reply to go up, and refuses
if there is none to compare. So the phone ends on a fresh boot of the baseline
build with the flag clear, even in `hardtest.sh`'s baseline-only mode, where it
already runs that build. If that final swap fails, the campaign exits 4,
whatever it reported before, so it can never pass while leaving the phone on a
mutant. **With the phone unplugged** (on a run with `APEX_HANDSET=1`; without it the
gate skips these campaigns and counts them), the
campaign's swap fails and it exits 3, so `hardtest.sh` section 4 goes red. The
other handset campaigns behave the same way: `begonia-cycle.sh` exits 2, then
`mutate_shsplit.sh` reports `CYCLE FAILED` and `mutate_blockdev_ufs.sh` fails its
baseline.

Everything else that writes files (`put`, `rm`, `kstage stage`) now writes to
`userdata` from boot without the hand step. That is the point of mounting it.
The flag only covers the two commands that write the whole partition rather
than files on it.

**And `run` now writes to flash every time.** `beg_stage_blob`
(`boards/begonia/begonia.kr`) unlinks and rewrites `<name>.arx` on the mounted
volume before loading it, which was free while the mounted volume was the
ramdisk. Since the journal mounts `userdata` at boot, every `run` of a built-in
program rewrites its container -- up to 8 MiB -- to the phone's own flash,
including the six loads `bat load` performs in a row. This is a consequence of
this branch, it is documented rather than fixed, and the fix when it is worth
making is to load the container from memory instead of staging it through a
file at all.

**Nothing outside this kernel may set the format flag.** `fs_mkfs` refuses a
volume that is not the ramdisk unless the caller set `fs_mkfs_confirm` on the
line above the call (**342**, `E_FS_MKFS_UNCONFIRMED`), and on this board the
only place that does is the hand-gated `ufs mkfs`. A rule in `test.sh` checks
that it appears exactly once and inside that handler, and the same file holds
the x86_64 kernel's half of the rule: three sites tree-wide -- `crypt format`,
the boot's no-ArFS branch, and errtest's own row -- each on the line above the
`fs_mkfs()` call it authorises. The refusal itself is `errtest`'s, on a block
layer switched to `BD_BACKEND_NONE`, so no test ever arms a real volume to
prove it.

### fsck and crcbench on the phone (ArFS integrity stage 1, 2026-12-23)

`fsck` is `core/fsck.kr` on whatever is mounted, the same planner and writer as
x86_64's command, reported by the same helper (`fsck_fix_report`):

- `fsck` checks and plans, and writes nothing anywhere (CHECK mode has no write
  in it; `tests/fsck_host.kr`'s dry-run rows prove the device byte-identical).
  It prints one `FSVERIFY: <code> ...` line per finding, a `would ...` line per
  planned repair, and ends `FSVERIFY OK` or `FSVERIFY: PROBLEMS FOUND`. After
  findings it names the next step with **552** (`E_FSCK_FOUND`): `fsck fix`
  repairs what is marked `would`. Codes 537-540 alone are the residue a power
  cut normally leaves.
- `fsck fix` applies that plan in the spec's write order, re-checks, and says
  `fsck: repair confirmed clean` or names what is left with one code. **On UFS
  it needs a hand `ufs mount rw` first** and otherwise refuses with **338**,
  because on a normal boot the journal holds the write latch open; on the RAM
  disk it needs nothing.
- Anything else after `fsck` is a usage error (**140**), so `fsck fxi` never
  runs a check in place of the repair that was meant.
- The sweep reads every inode and block of `userdata`, which takes longer than
  the watchdog's window: the watchdog is petted for the whole run (rule
  `fsck-pets-watchdog`) and the pet is put back on every way out.

Proven on the handset 2026-12-23: a plain `fsck` on a clean `userdata` volume
(`FSVERIFY OK`, nothing written), and `fsck fix` refused with 338 without a
`ufs mount rw`. **The allowed `fsck fix` on `userdata` has never run on the
handset**, as for `ufs mkfs`. Its writer is proven on the host instead
(`tools/check_fsck.sh`, x86_64 and, under qemu-aarch64, the arm64 build).

`crcbench` times CRC32C on one 4 KiB block against an uncached block read of
the mounted volume and judges the ratio against the 25% budget. It refuses the
RAM disk (**520**) and a timed CRC that is not the table's (**521**). On
`userdata` it measured `crc_ns=35076`, `read_ns` about 829 µs, `ratio_pct=4`,
WITHIN, on the table; that is why the phone stays on the table
(docs/BENCHMARKS.md, "CRC32C against one block read").

### Three other places the volume moves, and all three detach

`ufs umount`, `ufs mount` and `ufs mkfs` each replace the volume under the
journal. All three call `jr_detach()` first; `ufs mount rw` and `ufs mkfs` start
a fresh log afterwards. `ufs mount` without `rw` deliberately does not — a
read-only mount would fail at the first append and count a write failure per
flush for the rest of the session. A `ufs mount` whose backend re-init fails
now goes back to the ramdisk if UFS was still selected. Previously it left a
half-initialised backend in place.

`fstest` and `errtest` need no such wrapper, unlike x86_64 where both are
wrapped. Their scratch guard already refuses on a persistent volume, and with
the journal open the volume is always persistent — the two states are exclusive,
and the only route to `fstest` is `ufs umount` first, which detaches.

### Measured, on the handset, 2026-09-16

**Round 0.** An error was raised, the phone was reset with `reboot` (PSCI, a real
reset — boot seq 366 → 367, the flashed no-journal kernel came up on the
ramdisk), and the journal kernel was swapped back in with
`tools/begonia-swap.sh`:

```
apex > cat log/boot-000001.txt
+1.100s WRN journal 0 suppressed 7808 events
+59.590s ERR insmod 60 no such file      <- written before the reset
```

The recovered crash-record lines appear **once**: comparing every
`recovered after reset` line in `boot-000001.txt` against `boot-000002.txt`
gives 62 and 12 distinct lines with **zero** overlap. `log/recseq` is what makes
that true. A detach carries the ring: with the journal RAM-only after
`ufs umount`, an `rmmod` failure at +187.9s showed as `pending 1`, and
`ufs mount rw` at +209s created `boot-000003.txt` with that line already in it.

**Round 1, the committed build.** Build `20260916-140017-10f78a2`, boot seq 383.
`log/counter` reads `1f 00 00 00 00 00 00 00`, which is 31 and matches
`log/current` (`log/boot-000031.txt`). `ls log`:

```
- 8 counter
- 12928 boot-000001.txt
- 19 current
- 8 recseq
- 4042 boot-000002.txt
- 7122 boot-000003.txt
- 539842 boot-000004.txt
- 1093 boot-000005.txt
- 11850 boot-000006.txt
- 1057 boot-000007.txt
- 2250 boot-000008.txt
- 0 boot-000009.txt
- 0 boot-000010.txt
- 7086 boot-000011.txt
- 1093 boot-000012.txt
- 3383 boot-000013.txt
- 21277 boot-000014.txt
- 1042 boot-000015.txt
- 0 boot-000016.txt
- 0 boot-000017.txt
- 0 boot-000018.txt
- 1164 boot-000019.txt
- 0 boot-000020.txt
- 0 boot-000021.txt
- 10127 boot-000022.txt
- 960 boot-000023.txt
- 960 boot-000024.txt
- 958 boot-000025.txt
- 804 boot-000026.txt
- 840 boot-000027.txt
- 0 boot-000028.txt
- 804 boot-000029.txt
- 0 boot-000030.txt
- 888 boot-000031.txt
```

Boots 5 onward are the round-0 and round-1 mutation runs. The empty files are
logs a hand `ufs mount rw` opened just before the next swap. `boot-000004.txt` is
the round-0 build left idle for about nine hours, and it is the second cost below
measured directly.

### The two costs round 0 exposed, and what round 1 did about them

**The first boot drained the crash record.** On a volume with no `log/recseq`,
`jr_start`'s recovery walk started at the record's floor (7936 slots) and fed a
128-entry ring. The result was `recovered 128`, `suppressed 7808` and a
12,928-byte `boot-000001.txt` of months-old samples. **Fixed:** a volume that has
never recovered now starts `JR_RING_CAP` (128) entries back. Older history stays
in the crash record, where `rec tail` reads it, and is neither queued nor
counted. `log/recseq` records it as covered, so it is not walked again. The
`cap-*` rows in jrtest pin this down (200 entries: 128 recovered, nothing left
to copy, and `log/recseq` sitting at the entry below the window).

Round 1 counted those 128 in raw sequence numbers. With kinds 8 and 9 skipped
(below), 128 sequence numbers are about eight minutes of an idle boot, so an
ERR from twenty minutes before the reset fell outside the window. **Since round
2, `jr_window_floor` counts back 128 entries the journal would actually copy**,
walking at most the record's 7936 slots once at start. Row
`win-old-entry-inside-window` puts one unskipped entry behind 200 skipped ones
and requires it inside the window.

**Telemetry drowned the errors.** `beg_looplog_tick` writes 15 record entries a
minute (kinds 8 and 9: the loop-rate breakdown and the USB port snapshot). Every
record entry is a WRN, and a WRN forces a flush. The round-0 build left idle
wrote **539,842 bytes in about nine hours**, roughly 1 KB a minute, and
`journal 20` showed nothing but samples. **Fixed:** the board passes kinds 8 and 9
to `jr_rec_skip_kind()`, so the journal does not copy them. They still count as
seen, so no later pull walks them again. Measured twice, each time by the
handset campaign's baseline:

```
round 1, build 20260916-132442-10f78a2:  log/boot-000018.txt 0 -> 0 bytes over 180 s
round 2, build 20260916-151524-1cb24fa:  log/boot-000032.txt 804 -> 804 bytes over 180 s
round 2, build 20260916-154735-1cb24fa:  log/boot-000043.txt 804 -> 804 bytes over 180 s
```

The round-1 build's source was the round-1 commit's `begonia.kr` apart from the
build-stamp line; the round-1 commit itself carries `20260916-140017-10f78a2`,
which was not measured for idle growth. Both round-2 builds share one source
apart from the stamp line. The second of them, `154735`, is the stamp the
round-2 commit carries, and a direct compile of that commit's `begonia.kr` is
byte-identical to the image it ran. Each round-2 figure is that boot's own file,
with nothing mounted by hand, across at least two loop-log ticks.

With the skip removed (campaign batch HB2), `boot-000022.txt` had 120 kind 8/9
lines after three minutes. Recovered entries stay WRN, and the reason is in
`jr_event_rec`'s comment: a recovered entry is the one line about the moment
before the last reset, and a machine that reset once can reset again inside
INF's two-second wait.

**"recovered after reset" is right now.** Round 0 labelled every line the boot
walk pulled as recovered, including this boot's own milestones. A hand
`ufs mount rw` did the same with no reset at all. The board now records
`rec_seq_now()` right after `rec_init` (`jr_set_boot_seq`). Only entries at or
below that sequence number are labelled recovered; this boot's own entries
appear as live lines, as in the `journal` output above. A restart on a volume
that has a `log/recseq` also no longer re-pulls entries this boot already
pulled. x86_64 records the same boundary in `main()`.

**The `recovered` count agrees with the labels (round 2).** Round 1 still counted
live lines in `recovered N`, so a boot that recovered nothing printed
`recovered 11` above eleven live lines. It now counts only entries at or below
the boundary. Row `live-only-recovered-zero` checks it in QEMU; check `r3` checks
it on the handset, where the round-2 baseline prints `recovered 0` and the batch
without a boundary prints `recovered 11`.

### Mutation results

**Round 0, re-run on the round-1 source** (`r0_rerun.txt` in the session's
scratch). Each build was hot-swapped in and put through three checks: (C2)
`journal` names a file at boot, (C1) `insmod nosuch.arxm` leaves `ERR insmod 60`
in `journal 60`, and (C3) `journal` says `RAM only` after `ufs umount`.

| Build | C2 | C1 | C3 |
|---|---|---|---|
| unmutated | green | green | green |
| M1 `beg_sh_err_note` journals nothing | green | **RED** | green |

Round 0's other three mutants were killed on the round-0 source: main-loop
`jr_flush` removed (C1 RED), `jr_start` never called (C2 and C1 RED), `ufs umount`
does not detach (C3 RED).

**Round 1, on the handset** (`tools/mutate_begonia_journal.sh`, hot swap only).
Unmutated, all twelve checks were green. One of them typed `ufs mkfs` and
required the refusal; round 2 removed that check (see the 338 section). Mutants are batched three per build, and each
batch combines only mutations with independent checks:

| Batch | Mutations | Checks that went red |
|---|---|---|
| HB1 | kexec refusal not journalled; `journal 0` accepted; no boot boundary | a, i0, m2 |
| HB2 | `fw join` failure not journalled; `12abc` accepted; kinds 8/9 not skipped | b, i12abc, s |
| HB3 | `ufs mount` does not detach; ten digits accepted | d_rw, i10 (and d_ro) |

**Round 1, from source and in QEMU** (`tools/mutate_journal.sh`): 30 mutants,
all killed. Thirteen cover the 21 new jrtest assertions, each named by at least
one mutant; the four `*-mkfs` setup lines are the same pattern every other row
uses. Sixteen cover the sixteen handset rules, and one covers the checker's own
`FAIL parse` line. A mutant counts as killed only if the row or rule it names
goes red. The runs caught three weak spots:
- `skip-nothing-queued` read the queue after a flush had already written it
  out, so it read 0 either way. It now reads the queue while `jr_flush` is still
  held back by its storm bound.
- `rp-restart` asserted `jr_start`'s return, which is 1 when the journal is
  already open. It now checks the new file's name.
- A `now_seq - 1` mutant hung the x86_64 boot, so no row ran. The harness now
  says so rather than letting that look like a kill.

**Round 2, on the handset** (`mutate_begonia_journal.1.txt`). Sixteen checks
now, and no check types a partition-wide write. The unmutated baseline is
green on all sixteen. Every named check went red in its batch:

| Batch | Mutations | Named checks, all red |
|---|---|---|
| HB1 | kexec refusal not journalled; `journal 0` accepted; no boot boundary; the gate always allows | a, i0, m2, r3, p0 |
| HB2 | `fw join` failure not journalled; `12abc` accepted; kinds 8/9 not skipped; the flag survives a remount and a return to the ramdisk | b, i12abc, s, p_ro, p_u |
| HB3 | `ufs mount` does not detach; ten digits accepted; the flag is never set | d_rw, i10, p_rw |

Afterwards the EXIT trap swapped the baseline image back in: build
`20260916-151524-1cb24fa`, boot seq 388.

A separate `MUTATE_BASELINE_ONLY=1` run, the mode `hardtest.sh` uses, built
`20260916-154735-1cb24fa`, passed all sixteen checks, and then force-swapped that
same build back in. That run's log records the forced swap succeeding and the
phone then reporting boot seq 390. It does not record the starting boot seq,
and the forced swap's own boot-seq check was flawed at the time (see round 3),
so it does not by itself show that a fresh boot happened.

**Round 2, from source and in QEMU** (`tools/mutate_journal.sh`): 38 mutants, all
killed. They cover the new rows `win-*`, `live-only-*` and `bnd-one-recovered`,
the three new rules, and the tooling rule. The tooling rule is checked against a
copy of `tools/` and the gate scripts with a command-typing line added: once in
the handset campaign, once in `hardtest.sh`.

**Round 3.** `begonia-swap.sh` now logs both values. Round 2's `--force` compared
the first `boot seq` line in the capture as a string, and after a kexec that
line is the new kernel's boot banner in hex (`boot seq 0188`), not the decimal
`version` reply (`boot seq 392`), so the check could not fail. It now reads
the value from the `version` reply only, compares numerically, and refuses to
force a swap when the running kernel reports no boot seq. Measured by a round-3
baseline-only run (`mutate_begonia_journal.baseline_only.txt`, build
`20260916-170840-8ec175b`, all sixteen checks green):

```
[swap] SWAPPED: running 20260916-170840-8ec175b, boot seq 393 -> 394, 14 s after kexec go
  ...
=== swapping the unmutated build back in ===
[swap] SWAPPED: running 20260916-170840-8ec175b, boot seq 394 -> 395, 15 s after kexec go
```

The phone was left on that build, on the boot numbered 395.

**Round 4, no handset.** The phone was unplugged for this round, so nothing
below was measured on it. All four fixes are in the tooling, and each is proven
by a stub mutant in an isolated temporary tree.

*The two test hooks in `mutate_begonia_journal.sh` could fake a pass.* A stray
`MUTATE_SELFTEST_FINISH` skipped all sixteen checks and exited 0, and
`hardtest.sh`'s section 4 keeps only the exit code -- so the campaign went green
with nothing measured, and, with no `MUTATE_SWAP`, still force-swapped whatever
`build-phone/Image` held onto the real phone through the real
`begonia-swap.sh`. A stray `MUTATE_SWAP` pointing at a stub that exits 0 let the
sixteen checks pass against whatever the phone already ran. Now:
`MUTATE_SELFTEST_FINISH` is refused without `MUTATE_SWAP` (exit 8); self-test
mode ends in exit 9, a code no real run produces; an overridden swap prints a
banner on every run it affects; and either variable combined with
`MUTATE_BASELINE_ONLY` -- the mode `hardtest.sh` uses, and the one reader that
cannot see a banner -- is refused outright. Eleven stub cases, `guardstub.txt`
in the session's scratch, each guard with its own mutant, and the first row is
the non-regression: `hardtest.sh` sets `MUTATE_BASELINE_ONLY` and nothing else,
and must still walk past both guards into the campaign.

| Case | Unmutated | Mutant, guard removed |
|---|---|---|
| `MUTATE_BASELINE_ONLY` alone | exit 3, the campaign started | -- |
| `MUTATE_SELFTEST_FINISH` alone | exit 8, swap path never reached | exit 9, **the swap script ran** |
| `MUTATE_BASELINE_ONLY` + either hook | exit 8 | exit 3, the campaign started |
| self-test with a working stub swap | exit 9 | **exit 0 -- reads as a pass** |
| self-test with a failing stub swap | exit 4 | -- |
| `MUTATE_SWAP` set | banner printed | banner absent |

*`begonia-swap.sh`: a record reset was reported as "no fresh boot".*
`rec_init` adds 1 to the boot seq on a warm boot and writes 1 on the
cold/CLOBBERED path, which a kexec into a build with a different `REC_VERSION`
takes. Round 3's `--force` required the seq to go **up**, so a legitimate forced
swap across such a reset failed with exit 6 and the false line "still reports
boot seq 1 (was 400): no fresh boot". A lower seq is now accepted as fresh and
reported as `record reset (seq N -> M)`: only `rec_init` can lower the counter,
and `rec_init` runs once per boot, so a lower number is evidence of a fresh
boot rather than merely consistent with one. Equal is still not fresh, and no
reply is still not fresh. `SAMEBOOT` is also initialised and cleared whenever a
later poll sees another build or no answer -- left standing it made the timeout
message say "runs `$WANT`" about a phone that had since answered with something
else. Seven stub cases, `swapstub.txt` in the same scratch:

| Case | Result |
|---|---|
| the phone already runs `WANT`, no `--force` | `already running`, exit 0 |
| `--force` across a reset, seq 400 -> 1 | `record reset (seq 400 -> 1)`, exit 0 |
| mutant: `-ne` back to `-gt` | exit 6, "no fresh boot" -- round 3's false line |
| mutant: the `RESET` flag never set | "boot seq 400 -> 1", which reads as a count-up |
| `--force`, seq never moves | exit 6, "still reports boot seq 400 (was 400)" |
| same build then another build | exit 6, "runs `<other>`, not `WANT`" |
| mutant: `SAMEBOOT` never cleared | exit 6, "runs `WANT` but still reports boot seq 400" |

*`SWAP_KRCON` was documented as making the script phone-free.* It does not.
`console_up` tests `/dev/apexrift` directly and `tools/upload-arx.sh` opens it
itself, so with no phone the script always stops at exit 2. The comment now
names the only phone-free stages -- unknown options, a failed build, a missing
Image, an Image with no build id or more than one -- and says that every branch
past the console check needs an isolated copy whose `console_up` and
`upload-arx.sh` are stubs. That is exactly how both stub harnesses above run.

*The byte-identical claim, restated for what could be checked.* Commit
`6da163e` said "a direct compile is byte-identical to that image", meaning the
image the phone ran. The phone is unreachable, so that half cannot be
re-measured. What was measured: a compile of `boards/begonia/begonia.kr` exactly
as committed -- the build script's re-stamping pinned to the stamp already in
the file, so nothing in the tree was rewritten -- and `build-phone/Image` as it
stands. Both are build `20260916-170840-8ec175b`, and both are

```
7634d5cb7323c9a1b3707ba9881a2d56a5e8bf73dddc7697c3e688c5ab1bab28
```

so the claim holds against the image on disk, which is the image round 3's swap
uploaded. Whether the handset still runs it is not known from here.

**Round 5.** One finding, in the order of two blocks in
`tools/mutate_begonia_journal.sh`.

*The `MUTATE_SWAP OVERRIDE` banner printed before the refusals.* `hardtest.sh`
shows `sed -n '1,6p'` of a failed campaign's log (`hardtest.sh:378`), and the
banner is exactly six lines, so a developer who had `MUTATE_SWAP` exported for
an unrelated reason saw the whole banner and never reached the `REFUSED:` line
or the `unset` that fixes it. The banner also claimed "every swap goes through
`$SWAP`" on a run where nothing is swapped at all. The two refusals now run
first and the banner prints only on a run that proceeds -- both of which do swap
through `$SWAP`, the campaign for every mutant and self-test mode through the
EXIT trap's restore, so the claim is now true wherever it appears.

Six stub cases, `r5_guardstub.txt` in the session's scratch, in an isolated
temporary tree with a stubbed swap script, krconsole and rule checker and no
phone. Each row records the exit code and the six lines `hardtest.sh` would
print:

| Case | Exit | The six lines hardtest would show |
|---|---|---|
| `MUTATE_BASELINE_ONLY` + `MUTATE_SWAP` | 8 | the `REFUSED:` block, all four lines, ending in the `unset` instruction |
| `MUTATE_BASELINE_ONLY` + `MUTATE_SELFTEST_FINISH` | 8 | the same `REFUSED:` block |
| `MUTATE_SELFTEST_FINISH` alone | 8 | `REFUSED: ... Set MUTATE_SWAP to the stub you meant to exercise.` |
| self-test with a stub swap | 9 | the banner -- and the stub swap did run, from the EXIT trap |
| `MUTATE_BASELINE_ONLY` alone | 3 | `=== baseline ===`, no banner: the campaign still starts |
| mutant: banner moved back in front of the guards | 8 | **six lines of banner, no `REFUSED:`, no `unset`** -- the reported defect |

The mutant is only lethal on the first case. With `MUTATE_SELFTEST_FINISH`
alone there is no `MUTATE_SWAP`, so there is no banner to come first and that
run's six lines name their reason either way; the row above records that too.

*What the handset runs.* Build `20260920-204500-5802438`, hot-swapped onto the
phone after round 4 and confirmed here from its own console:

```
build 20260920-204500-5802438
boot seq 368
exception level EL1
```

`build-phone/Image` on disk is that same build
(`6e0f89b6b104ee75dc9d33ef53a1804c1758e53453afd1b9fb8b2e73fbfe5ceb`). That
build was produced and swapped in by the session owner, not by this round, so
there is no byte-identity claim here beyond the build id both report; round 4's
hash comparison above is the measured one, and it was of the earlier build.
`boards/begonia/begonia.kr`'s stamp line is committed in this round to match, so
the tree, the image on disk and the phone all name one build.

## Health: the boot's verdict on itself (2026-09-21)

The kernel now judges its own boot and says so in DRAM, where the *next* kernel
can read it. Until this, a handset that came up alive and broken -- full boot
ladder, USB enumerating, watchdog fed, and no console output and no log file --
left nothing behind at all: two of seven swaps did exactly that on 2026-09-20/21,
and neither wrote a journal line or a crash-record entry to say so.

`core/health.kr` holds the checks and the verdict. This section is the handset's
half: three records in DRAM, the hooks, and what `health` prints.

### Three records in one page at 0x4D0D0000

| record | address | what it says |
|---|---|---|
| target | `0x4D0D0000` | which image the last jump entered, and **which kernel wrote the record** |
| verdict | `0x4D0D0040` | what the last boot decided about itself, and which image it was judging |
| hold | `0x4D0D0080` | one boot that must report a BAD verdict and not act on it |

The page is where it is for the same reason every other cross-boot word on this
board is: inside Android's former pstore extent (`0x4D010000-0x4D0EFFFF`),
beside the crash record (`0x4D040000`), the handoff log, the kstage latch
(`0x4D0B0000`) and the DRAM witness (`0x4D0C0000`), and clear of all of them.
`memclaim` now reports it with the rest, and it carries the same warning they
do -- the evidence that any of that span is ours is sixteen bytes, and this
page is not one of them:

```
  health records  at 4D0D0000  *** INSIDE THE PSTORE EXTENT -- NOT PROVEN OURS ***
```

**It survives a jump because the trampoline cleans it.** `beg_kexec` cleans and
invalidates `0x40080000..0x7D800000` before it branches, and this page is inside
that span -- which is the same property the handoff log depends on, and the
reason a kernel that writes here with its caches off does not read back its
predecessor's lines afterwards.

**Each block is self-validating,** because a magic alone cannot tell a record
from a ruin. Five payload words at +8..+47, and at +48 the complement of their
FNV-1a. Valid means the magic *and* the check word agree, so a half-written
record -- payload stored, magic not yet -- reads as absent rather than as data.
Every write stores the payload, then the check word, then the magic, then
`rec_persist`s the one 64-byte line.

**One writer owns it: `beg_kexec`.** The source byte is a parameter --
`beg_kexec(go, tgt_src)` -- and the caller says which kind of jump this is:
**1** for the staged image `kstage_autoboot` entered, **4** for `kexec go`, an
upload nobody staged, which is what every development swap is. That used to be
two writers: `kstage_autoboot` wrote `1` and `beg_kexec`'s go path then wrote
`4` over it three lines before the jump, so `src` could never read `1`. The
payload was identical -- the staged image's length and checksum are verified
against the arm record before the jump, and `beg_kexec` recomputes the same two
-- so nothing on this phone behaved differently, and no runtime check could have
noticed. A `test.sh` rule now fails if a second writer appears.

**A ruin is consumed too.** A block whose magic is present but whose check word
disagrees is cleared by `beg_tgt_take_into` exactly as a valid one is. Left
standing it would sit at the address for every later boot, and any write that
happened to restore agreement would resurrect a target record belonging to no
jump at all.

### The target record is consumed on entry

This is the rule the whole thing turns on: **a record makes at most one kernel
"jumped", and that is the first kernel that boots after it is written.**

`beg_kexec` writes the record from whichever kernel is live, and development
here is swap after swap. Without the consume, a `reboot` would put the flashed
kernel in front of a record naming some earlier jumped kernel's stamp; it would
conclude it had been jumped itself, and on a BAD verdict it would reset into
itself, forever. So `main` takes the record -- and the hold -- as its first act,
copies what it says into statics, and clears it.

A jumped kernel that dies before `main` leaves the record for the next boot,
which is the flashed one, and *it* consumes it. On the kstage path F wrote that
record and reads its own stamp, so it is not jumped. On the kexec path the
record carries the swapping kernel's stamp, so **F counts as jumped for that one
boot** -- the single bounded exception to "F never acts", and the boot after it
is not jumped because the record is already gone. An image identical to the
running one reads as *not* jumped, because the stamps match; that fails toward
not acting.

### The two clears moved to the verdict

`kstage_arrived()` and `begonia_boot_attempts_set(0)` used to run just before
the main loop, on the grounds that a shell about to print its prompt means the
boot worked. It does not. At that point not one check has been evaluated, so a
jumped kernel that came up alive and broken cleared the latch and the counter on
its way to being broken, and left the flashed kernel nothing to read. They live
in `hl_board_verdict` now: once, when every check has resolved, and never on
BAD. `test.sh` holds both ends of that -- both calls inside the hook, neither
between `kstage_autoboot()` and the main loop.

### `health`, and `health hold`

`health` **reads and never polls**. The main loop polls; a command that polled
as well would hide a missing loop poll from every check that asks it.

`health hold` arms the hold record, and the next boot -- one boot -- reports a
BAD verdict and does nothing about it. It is consumed on read whatever that boot
then does. The subcommand is split off the line first, like every other handset
command's, so `health hold ` with a trailing space is `health hold` and not the
usage message.

### `hlrectest` interrupted mid-run leaves synthetic records

`beg_drec_selftest` saves all three 64-byte blocks and every static it touches,
works on the live addresses, and puts every byte back -- so a run that finishes
consumes nothing. A run that does **not** finish does not put them back. If the
phone hangs, resets or is power-cycled while `hlrectest` is between its first
and last row, whatever the test last wrote is what the next boot reads: a target
record claiming source 2, fnv 7, len 8, or a verdict record saying BAD with
codes `0x0102`, or an armed hold. None of it is dangerous -- the next boot
consumes all three as it would real ones -- but the boot after an interrupted
`hlrectest` is a boot whose records are the test's, and `health` will say
`entered by a jump` on the strength of them.

So: if a boot reports something implausible about itself and the previous boot
ran `hlrectest`, read that first. `hlrectest` is also the way out -- a complete
run ends with all three blocks holding whatever they held when it started, and
a cold boot clears them anyway.

### What the handset says

Measured 2026-09-21, hot swaps only, boot seq 376-390. Build **A** is
`20260921-062355-3aa693f`, **B** is `20260921-062532-3aa693f`, and **F** -- the
kernel on the storage, which predates all of this -- is
`20260915-222203-ce4ec9c`.

**A, the first boot of this code.** The kernel it replaced wrote no target
record, so this boot is correctly not a jumped one. `journal 10` was typed
first, and the verdict was already there: nothing a person did produced it.

```
apex > journal 10
journal: log/boot-000065.txt
  pending 0  to copy 0  suppressed 0  write failures 0  rotation failures 0  recovered 0
+0.840s WRN rec 340 kind 10 arg 0x000000004d0d0000 a cross-boot region lies inside the claimed pstore extent
+1.020s WRN health 0 usb
+1.020s WRN health 0 dram
+1.020s WRN health 0 rate
+1.020s WRN health 0 vectors
+1.020s WRN health 0 verdict UNKNOWN
+1.020s WRN rec 0 kind 7 arg 0x5348454c4c5f5550
apex > health
health: verdict UNKNOWN
  usb  unknown  deadline 20s  at +0 ticks
  dram  unknown  deadline 0s  at +0 ticks
  rate  unknown  deadline 12s  at +0 ticks
  vectors  unknown  deadline 0s  at +0 ticks
  this kernel was not entered by a jump
apex > hlrectest
HLREC OK
```

(Every check is `unknown` because plan 3 Task 3 has not written them yet. The
verdict is therefore UNKNOWN, which is the honest answer for a boot nothing
judged, and UNKNOWN never promotes.)

**B, swapped in over A.** A wrote the target record on its way out, so B is
jumped -- and it reports A's verdict before it does anything else. That line is
raised *before* `beg_journal_volume`, so the flush that runs before
`kstage_autoboot` can jump carries it to the volume:

```
apex > health
  ...
  this kernel was entered by a jump
apex > journal 20
journal: log/boot-000066.txt
+0.960s INF health 0 previous boot verdict UNKNOWN codes 0x00000000
...
+1.200s WRN health 0 verdict UNKNOWN
```

**B swapped over itself.** Same stamp, so not a jump as far as this rule is
concerned -- which fails toward not acting:

```
apex > health
  ...
  this kernel was not entered by a jump
```

**The hold.** `health hold`, then `reboot` into F -- which predates this code
and neither reads nor clears the record -- and then B swapped in from F:

```
apex > health hold
health: the NEXT boot will journal a BAD verdict and not act on it (one boot).
apex > reboot
resetting...
```
```
apex > version
build 20260915-222203-ce4ec9c
boot seq 379
```
```
apex > health
  ...
  this kernel was not entered by a jump
  hold: this boot will not act on BAD
```

`not entered by a jump` is right: F wrote no record. Swapping B in again, with
no reboot in between, shows the hold is spent -- one boot, consumed on read:

```
apex > health
  ...
  this kernel was not entered by a jump
```

**What the mutants proved.** Seven, each swapped onto the phone or run against
the source, each killed by the check it was written for:

THE ROW NUMBERS BELOW ARE THE ONES THAT WERE PRINTED, on 2026-09-21, before
`beg_drec_run` was renumbered. Rows 5 and 7 each stood for several distinct
properties -- `HLREC FAIL: 7` named a paragraph, not a fact -- so every
assertion now has its own number and the table carries both: what the phone
said, and what the same mutant would print today.

| mutant | the check that went red |
|---|---|
| `beg_rec_valid` ignores the check word | `HLREC FAIL: 2` (unchanged) |
| the hold is not cleared on take | `HLREC FAIL: 6`, today `HLREC FAIL: 12` |
| the take skips the stamp compare | `HLREC FAIL: 7`, today `HLREC FAIL: 16`, and the same image swapped over itself then claims `entered by a jump` |
| the take does not clear the record | `HLREC FAIL: 7`, today `HLREC FAIL: 17`, and after `reboot` into F the stale record still says `entered by a jump` where the real build says `not entered` |
| `hl_poll` gone from the main loop | `health: verdict none yet`, every check `pending`, and not one `health` line in the journal |
| the verdict does not clear the latch and the counter | `test.sh`: the verdict-clears rule |
| the clears run at shell start again | `test.sh`: the not-at-shell-start rule |
| `hl_start(BEG_HL_HZ)` with no clock test | `test.sh`: the no-tick rule |

*(Since run: `hlrectest` printed `HLREC OK` on the handset with all 26 rows,
2026-09-23 — see "Task 6: the handset, all five steps".)*
NOT YET RUN ON THE HANDSET: `hlrectest` rows 22 and 23, the pair that says a
ruin is consumed too, and the renumbering itself. Both were written on
2026-09-21 with the phone in the alive-but-broken state, and the only thing
behind them is an arm64 compile. The first swap after the phone is back should
type `hlrectest` and expect `HLREC OK`.

*What the handset runs.* Build `20260921-063947-3aa693f`, boot seq 390, swapped
in from the last mutant and reporting the committed source's own stamp. It
predates the four checks, which is why every row below reads `unknown`:

```
apex > version
build 20260921-063947-3aa693f
boot seq 390
exception level EL1
apex > health
health: verdict UNKNOWN
  usb  unknown  deadline 20s  at +0 ticks
  dram  unknown  deadline 0s  at +0 ticks
  rate  unknown  deadline 12s  at +0 ticks
  vectors  unknown  deadline 0s  at +0 ticks
  this kernel was entered by a jump
apex > hlrectest
HLREC OK
apex > health bogus
usage: health [hold]
```

## The four boot checks and the re-entry guard (2026-09-21)

`core/health.kr` supplies the table, the deadlines and the verdict; this is what
this handset actually offers it to judge. Four checks, registered where the
shell starts, because that tick is what every deadline counts from.

| id | name | deadline | what it decides |
|---|---|---|---|
| 1 | `usb` | 20 s | the bulk endpoint is **carrying** data, not merely enumerated |
| 2 | `dram` | 0 s | this boot's own writes to DRAM came back, and the page is still ours |
| 3 | `rate` | 12 s | the main loop turns over at **≥ 500 Hz** |
| 4 | `vectors` | 0 s | the vectors are installed, VBAR is ours, and M/C/I are on |

**Two of them refuse to fail on time alone, and that is deliberate.** A BAD
verdict is what resets a jumped kernel (plan 5), so a check that can only say
"not yet" must reach UNKNOWN before its deadline turns it into a FAIL. `usb`
calls itself UNKNOWN at 19 s if DTR was never seen -- a phone booted with no
host attached is a perfectly good boot -- and `rate` calls itself UNKNOWN at
11 s if its window never closed. One second inside the module's deadline in
both cases.

### `usb`: the ring count going down

The failure this exists to catch is a kernel that enumerates, feeds its watchdog
and answers nothing. Its TX ring fills and never drains, because nothing on the
host end is taking the IN transfers -- so the evidence is `usb_cdc_tx_count()`
**falling below** the first value seen with DTR asserted, not the cable being
in. An empty ring at DTR passes at once: `USB_TX_CAP` is 16384, the boot log
fills a good part of it, and `mtu3_bulk_service` hands the next 512 B to the
hardware only once the host's IN completed the previous one, so a ring at zero
means a host already read it.

**DTR is re-read on every poll and deliberately not latched.** `beg_usb_c0_set`
already latches the first count seen with a host attached, so latching "a host
was here once" would cost one line -- and the argument against it is the same
one that gives both timed checks their early UNKNOWN. A host that opens the tty
and closes it again before the 20 s deadline (a probe, a `stty`, an operator
who changed their mind) would then leave the check judging a phone nobody is
listening to, and its verdict would be FAIL -> BAD -> under plan 5, a reset of a
kernel that is working. Not latching costs the reverse, and it is cheap: a
genuinely dead bulk endpoint, on a host that has already walked away, is
reported UNKNOWN instead of FAIL. Nothing acts on UNKNOWN. And the failure this
check exists to catch is watched **with the cable in** --
`tools/begonia-swap.sh` and `build-tools/krconsole` hold the tty open across the
whole window -- so the case the latch would buy is the case nobody is watching.

### `dram`: an uncached write against a cached read

This is the 2026-09-15 mechanism, and it is the reason the check is not a
read-back of something this kernel just wrote. A kernel entered by a jump writes
its handoff log, its record and the record's scratch page with the caches OFF,
straight to DRAM. The **previous** kernel's dirty lines for those same addresses
are still in the cache -- a disabled cache is bypassed, not emptied -- and the
moment `mmu_activate()` turns caching back on they are served again. Measured on
a swap that otherwise worked, the log came back reading `KX OLD, KX JUMP, KX
MMOK`: every tag the new kernel had written before its MMU was on had been
replaced by what the old kernel left.

Two cached reads compared against each other agree perfectly in that case. So
`beg_hlog_store` keeps a **RAM shadow** -- the count, this boot's first index,
and an FNV-1a over the tags in order -- while `beg_hl_mmu_on` is 0, and `main`
runs the compare in the three lines that matter. (`beg_hlog_store` is the inner
half of `beg_hlog_put`, split out for watchdog custody below; the shadows went
with the store, deliberately, so the one tag written by the custody report is
accounted for like every other.)

```kr
mmu_activate()          // the SCTLR write: the D-cache is on as of here
beg_hl_mmu_on = 1
beg_hl_stale_check()    // cached read vs. the uncached shadow
beg_hlog_put(0x4B58204D4D4F4B)   // "KX MMOK" -- and this CLEANS those lines
```

The order is a `test.sh` row, because there is no runtime test for it: the flag
set above `mmu_activate()` leaves the last pre-MMU tag out of the shadow and
every healthy boot then reports a DRAM fault it does not have, and the compare
placed after the next put reads lines that put has just cleaned. This board's
first tag is **not index 0** on a swap -- the outgoing kernel resets the log and
then writes `KX OLD` and `KX JUMP`, so the incoming kernel's own tags start at
2, which is why the shadow records a first index at all.

The second half of the check is separate and does not stand in for it: at check
time the log's count word must still say what this kernel last wrote, and
`load64(rec_base() + RH_RINGHEAD)` must still agree with `rec_seq_now()`. That
catches a foreign writer on the page. **Four** states are UNKNOWN rather
than FAIL -- the log hit its 256-tag cap this boot, the witness never ran, the
entry itself was a re-entry (check 4 judges that one), or the log page was
re-initialised between two pre-MMU puts. That last one was found by review on
2026-09-21 and used to be a FAIL **by accident**: `beg_hlog_put` re-initialises
the page whenever the magic word is not ours, and after such a reset
`beg_hl_pre_first` still holds an index from the numbering before it, at or
above `beg_hl_pre_n`. The compare loop then runs zero times, the hash stays at
its seed, it cannot match a shadow that folded in real tags, and the check
reports a DRAM fault with nothing behind it -- a BAD verdict, which under plan 5
is what resets a kernel. `beg_hl_stale` has a fourth value, 3, for "there was
nothing to compare". The same test closes a vacuous pass at the other end: with
no pre-MMU tag at all, the empty loop compared the seed against itself and
called the memory good.

### `rate`: ten seconds, or the first real command

The window opens on the same tick the deadlines do and closes at the first of
10 s or a command typed **at least a second** into it. A command earlier than
that **restarts** the window instead, when it returns:
`tools/begonia-swap.sh` types `version` the moment the console node appears, so
without the restart every swapped boot would measure a couple of hundred
milliseconds of a loop that was still enumerating. The hooks
(`beg_rate_cmd_begin` / `beg_rate_cmd_end`) wrap the two `beg_sh_exec` call
sites and are deliberately not inside `beg_sh_exec`, which returns from many
places.

### The re-entry guard, and the measurement it rests on

`main`'s first act, before it has changed anything, is to read the SCTLR of the
regime in effect. **M (bit 0) or C (bit 2) already set means this image was
entered from a kernel that was still running** -- the arm64 boot protocol hands
a kernel the machine with translation and the D-cache off. That kernel is
running on another kernel's cache lines, and none of the other three checks is
measuring what it thinks it is, so the guard tags the log `KX REENT`, writes a
BAD verdict record, fails `vectors`, raises `rec_event(7, 345, sctlr)` once the
record exists and journals `E_HL_REENTRY`. It does **not** call `rec_event` at
entry: `rec_write` returns at once while `rec_region` is 0 and `rec_reserve`
runs much later, so the event would be silently dropped.

**Measured before it was allowed to judge anything**, because a false positive
calls a healthy boot BAD:

| entry path | SCTLR at `main` | M | C | I |
|---|---|---|---|---|
| LK (cold boot / flashed), `SCTLR_EL2`, measured 2026-08-31 | `0x30c50830` | 0 | 0 | 0 |
| `kexec` swap #1 (build `20260921-071622-8042ec0`, boot seq 391), `SCTLR_EL1` | `0x30d00800` | 0 | 0 | 0 |
| `kexec` swap #2 (same build, boot seq 392), `SCTLR_EL1` | `0x30d00800` | 0 | 0 | 0 |

Both kexec entries are clear, so the guard's premise holds on the path this
plan can produce. A cold LK entry was **not** re-measured on a build carrying
this code -- that needs a flash, which this task does not do -- and the row
above is the earlier `cpu` measurement of the same handover.

**What a false positive costs on that one unmeasured path, and it is not one
boot.** `beg_reentered` fails `vectors`, and `vectors` is enough on its own:
the verdict is BAD, `hl_board_verdict` returns inside its BAD branch -- before
`kstage_arrived()` and `begonia_boot_attempts_set(0)` -- and both of those are
left standing. Count it out with begonia.kr's watchdog (~19198), which raises
the counter before bring-up and is cleared by nothing else:

| boot | counter read at entry | counter left | what the boot does |
|---|---|---|---|
| 1st | 0 | 1 | comes up, judges itself BAD, clears nothing |
| 2nd | 1 | 2 | same |
| 3rd | 2 | 3 | same |
| 4th | 3 | 0 | **watchdog off, PMIC fast-boot bit set, reset -- into the bootloader** |

So three boots that are healthy but called BAD put the fourth in **fastboot**,
which needs a host and a flash to leave. The uncleared kstage latch costs the
other half: `kstage_autoboot` reads it as "a staged image was entered since the
last cold boot" and refuses to try that image again.

None of that is a defect in the guard -- it is precisely what the guard is for
on a boot that really was entered with the caches on. It is the price of being
**wrong**, on the one entry this code has never been measured on. The stop rule
the task ran weighed only "one healthy boot called BAD", which understated it.

**So, for whoever flashes this code first:** on the first cold boot read
`health` and `hlog` before anything else. `vectors` must say `pass`, `hlog` must
not contain `KX REENT`, and the `entry sctlr` line must have bits 0 and 2 clear.
If it does say `fail`, power the phone down rather than rebooting it -- three
such boots and the fourth lands in the bootloader.

For comparison, the same handset **after** bring-up reports
`sctlr (in effect) 30d01805`, so `& 0x1005 == 0x1005` (M, C and I) is what
check 4 requires, and bit 1 (`A`, alignment) is clear -- which is how a mutant
that demands one more bit is told apart from a real failure.

`health` prints the entry value on every boot. **The two blocks below were
captured on the MEASUREMENT build `20260921-071622-8042ec0`**, which is Task 2's
code plus this task's SCTLR read, its tag and this line -- not the committed
source. That is why all four checks read `unknown`: that build's
`hl_board_eval` returned UNKNOWN for every id. **The committed code cannot
print this block.** `dram` and `vectors` are registered with deadline 0, and
`beg_hl_eval_vec` returns PASS or FAIL and never UNKNOWN, so on the very first
poll those two rows resolve. Four `unknown` rows are the signature of a build
that predates the four checks.

```
apex > health
health: verdict UNKNOWN
  usb  unknown  deadline 20s  at +0 ticks
  dram  unknown  deadline 0s  at +0 ticks
  rate  unknown  deadline 12s  at +0 ticks
  vectors  unknown  deadline 0s  at +0 ticks
  entry sctlr 30d00800
  this kernel was entered by a jump
```

It is printed rather than only tagged because `hlog` cannot show it: the log
renders a tag as ASCII and drops every byte below 32, so the `KXSCT` tag is
durable evidence in DRAM and not a readable number.

```
apex > hlog
entries 17
  0  KX OLD
  1  KX JUMP
  2  KX NEW
  3  KXSCT
  ...
  12  KX MMU2
  13  KX MMOK
```

`KX MMU2` at index 12 is the last tag written with the caches off, so the
shadow this boot compares covers indices 2..12 and expects a count of 13.

**Reading the tag back after a reset, which is the only way to read it at all.**
`beg_entry_sctlr` is RAM and dies with the reset; the tag is in DRAM and does
not. The log is a plain array at `0x4D090000` -- `HLOGHOFF` at +0, the entry
count at +8, then one 8-byte tag per slot from +16 -- so the KXSCT word sits at
`0x4D090010 + 8 * <its index in hlog>`: index 1 on a cold boot (`KX NEW` is 0),
index 3 after a swap (`KX OLD`, `KX JUMP`, `KX NEW`). `md` reads 32-bit words,
so ask for two:

```
apex > hlog                    # find KXSCT's index -- 3 here
apex > md 0x4D090028 2
```

The tag word is `0x4B58534354000000 | (sctlr & 0xFFFF)`, so the low word is
`54000800` for an entry SCTLR of `0x30d00800` and the high word is `4B585343`,
which is how you know you are looking at KXSCT and not the slot after it. **Only
the low 16 bits are in the tag**, and that is enough for the guard's three bits:
M is bit 0, C is bit 2, I is bit 12, so `0800` means all three were clear.

That arithmetic is read off `beg_hlog_base()` and `beg_hlog_put`; the `md`
itself has not been typed on the handset since the tag was added.

### UNPROVEN: the swap that carried this code did not come back

**The four checks have never run on the handset.** The swap of
`20260921-072420-8042ec0` -- the build of the committed source -- reported

```
[swap] STAGE identity: 164 s after kexec go the phone runs 'nothing', not 20260921-072420-8042ec0
```

and the phone has not answered since. USB still enumerates (`0e8d:0616`,
`/dev/ttyACM0`), `mmcli -L` finds no modem, and two further `krconsole` reads
captured nothing at all. That is the alive-and-broken state this whole plan
exists to catch, and it needs a hand on the power button.

So, as of this entry: the entry-SCTLR measurement above is real and was taken on
two live boots; everything below it -- the four checks resolving, the rate in
Hz, the no-DTR UNKNOWN, and the nine runtime mutants -- is **not measured**.

What *is* proven is the source side. The handset's health rules are read out of
`begonia.kr` by `test.sh` and every one of them is mutation-tested by
`tools/mutate_health.sh`, which runs on a desk:

| row | the mutant that turns it red |
|---|---|
| the stale-cache witness runs between `mmu_activate()` and the next log tag | `beg_hl_mmu_on = 1` moved above `mmu_activate()` |
| an unfinished rate window is UNKNOWN at 11 s | the 11 s rule deleted, and separately widened to 30 s |
| the USB check asks whether a host is attached before it can pass, and the no-host branch cannot pass | `if usb_cdc_attached() == 0 { return HL_PASS }` |
| an early command restarts the rate window | the guard inverted to `if beg_rate_open != 0 { return }` |
| both rate hooks bracket each of the two `beg_sh_exec` call sites | the panel site loses both hooks; the cable site loses its closing hook |
| the re-entry guard tags, records a BAD verdict and raises its event once the record exists | the whole `if (sc0 & 5) != 0 {` block deleted; the `beg_vrd_write` deleted; the `rec_event` moved above `rec_init` |

**The USB and rate rows are corrections, and they are the reason this table is
not the one written earlier on 2026-09-21.** The rows that stood in for
runtime mutants 7 and 9 were measured by a reviewer and found too weak to earn
the name: the USB row required `usb_cdc_attached()` to appear before the first
`return HL_PASS`, and the real mutant-7 behaviour -- `if usb_cdc_attached() == 0
{ return HL_PASS }` -- keeps the call, keeps it first, and **passed the row**.
The rate row required the two assignments in `beg_rate_cmd_end`, and inverting
the guard leaves both assignments exactly where they were and unreachable, and
**passed the row** too. Both rows now read the branch rather than the mention.
Record them as weaker substitutes for mutants 7 and 9, not as those mutants.

Also unproven on hardware, and desk work cannot close any of them:

* `beg_hl_stale` reading 1 on a healthy swap -- the highest-consequence
  unverified claim here, because a false DRAM FAIL is a BAD verdict;
* the guard's **taken** branch, which no entry path on this board produces;
* both rate hooks, and the `rate N Hz` line they feed;
* the LK/cold entry SCTLR on a build carrying this code;
* the `md 0x4D090010 + 8n` read-back of the KXSCT tag;
* `beg_hl_stale == 3`, the "the log page was re-initialised between two pre-MMU
  puts, so there is nothing to compare" answer added on 2026-09-21. It used to
  be an accidental FAIL: `beg_hl_pre_first` kept an index from the numbering
  before the reset, the compare loop ran zero times, the seed could not match a
  shadow that had folded in real tags, and check 2 reported a DRAM fault it had
  no evidence for. It is UNKNOWN now. The same test also removed a vacuous pass
  at the other end -- with no pre-MMU tag at all, the empty loop compared the
  seed against itself and called the memory good.

The handset must be power-cycled into F and the runtime half re-run from there.
Its handoff log survives the reset, so `hlog` on the recovered phone still
carries how far the broken kernel got.

**CLOSED on 2026-09-21, 13:45-14:05**, after that power-press. Build
`20260921-134457-70b87aa` (boot seqs 387 -> 389) reported `health: verdict
GOOD` -- `usb pass at +436 ticks`, `dram pass at +1`, `rate pass at +744`,
`vectors pass at +1`, `entry sctlr 30d00800` -- with journal lines `+1.170s INF
health 0 dram` / `vectors`, `+5.540s INF health 0 usb`, `+8.550s INF health 0
rate 1410 Hz` and `+8.550s INF health 0 verdict GOOD`. **The stale-cache witness
read healthy on a good swap**, which was the highest-consequence unverified
claim above. `beg_jumped()` behaved under control: the same build swapped over
itself reported `not entered by a jump`. Still open from the list above: the
guard's taken branch, `beg_hl_stale == 3`, the `md` read-back of `KXSCT`, and
the LK/cold entry SCTLR. **And a number worth watching:** the measured loop rate
is **1410 Hz**, where the 2026-09-15 spec was written when healthy boots read
3,185-3,620 Hz -- the margin over the 500 Hz threshold has narrowed from ~6x to
~2.8x as the main loop gained `jr_flush` and `hl_poll`.

## Task 5: a jumped kernel that judges itself BAD resets (2026-09-21) -- desk half, UNWITNESSED

**Split by the plan.** Steps 3, 4 and 5 (the three handset sequences) all begin
"from a jumped state", which needs a kernel that carries health -- and the
FLASHED kernel does not. That, not muteness, is what blocks them.

CORRECTION to this entry as first written, which said the handset was "mute for
the fourth boot in a row". That was true of the swap of
`20260921-152030-70b87aa` (Task 4's custody build), which went silent after
`kexec go` -- see the "Task 4 STEP 4 AND 5 ARE BLOCKED" entry above -- but it
had already been overtaken. The handset was power-pressed at **16:15** and came
up on F, answering: `version` gives `20260915-222203-ce4ec9c`, boot seq 387,
EL1, and `hlog` was read back over the cable at 22:29. The phone is UP.

What it cannot do is run these steps, because F predates health entirely and
answers `unknown: health`. So the order is: flash the plan-3 kernel, capture the
healthy baseline from that same build (see the flash-time checklist below), then
run Steps 3-5.

This task did **not** touch the handset: no `begonia-swap.sh`, no `kstage`, no
`krconsole`, no `fastboot`. Steps 3, 4 and 5 of the plan's Task 5 are
**unticked**.

**What is built (desk-only, Steps 1, 2, 2b, 2c).** `beg_hl_bad` no longer logs
"no action on this build yet". It now runs the plan's own decision:

```
fn beg_hl_bad(uint64 v) {
    uint64 j = beg_jumped()
    if hl_should_act(v, j, beg_hold_this_boot) == 0 {
        if j == 0 { ... "BAD verdict on a kernel that was not jumped -- staying" }
        else      { ... "BAD verdict under a hold -- staying" }
        return
    }
    ... "BAD verdict -- resetting to the flashed kernel"
    beg_hl_bad_usb_witness()          // Step 2c, below
    // up to 3 tries, mtk_udelay(60000) between them, to flush the journal
    psci_system_reset()
}
```

`hl_should_act(v, jumped, hold)` is Task 1's function, reused rather than
reimplemented; the two "staying" branches log different text so a journal
reader can tell "never jumped" from "held" without guessing.

**Step 2b (added by the user's observation, not in the written plan): the
custody bound is now pinned to the watchdog period.** `WDT_CUSTODY_S` (30, in
`board_begonia.kr`) and the literal handed to `begonia_wdt_arm(...)` on the
branch that opens custody (31, in `begonia.kr`'s `main`) were two independent
numbers with nothing forcing a relationship -- a board that moved the watchdog
period without moving the custody bound would get a custody gate that either
never fires (bound still under the OLD period, now past the new one) or fires
after the watchdog already has (bound at or above the new period), and every
existing row would stay green either way. A new `test.sh` row reads both
literals out of source and requires `WDT_CUSTODY_S < the armed period`, killed
in both directions: raising the bound to 31 kills it alone; lowering the armed
period to 20 kills it **and** the pre-existing "custody opens with the armed
watchdog" row, which happens to pin the same literal (`begonia_wdt_arm(31)`)
by exact text for its own, different reason. That collision is real and
correct, not a mismatch -- both rows exist to catch exactly that change,
argued two different ways, and the mutant is recorded against both.

**Step 2c (added by the user's observation, from the mute-swap hunt): the
BAD-path USB witness.** On 2026-09-21 the "alive but broken" swap was narrowed
with two host-side witnesses: the incoming kernel enumerated its own USB 2 s
after the jump, and `hlog` showed its ladder complete through `KX SHELL` with
no `KX CUST` -- so bring-up finished, custody closed normally, and the failure
is at or after the prompt: EP0 works, bulk IN carries nothing. Two candidate
mechanisms were named and neither confirmed: `mtu3_d_ready_v() == 0` (the pump
never runs at all) versus `mtu3_d_txbusy_v()` stuck at 1 (a TX descriptor
armed, the engine never cleared it, the ring never drained). The second
accessor did not exist -- `boards/begonia/mtu3.kr:1121-1134` exported every TX
counter except `mtu3_d_txbusy`. It is added now, alongside the others:

```
fn mtu3_d_txbusy_v() -> uint64  { return mtu3_d_txbusy }
```

`beg_hl_bad_usb_witness()` runs before `psci_system_reset()` and writes the
eight fields the brief named (`mtu3_d_ready_v`, `mtu3_d_txbusy_v`,
`mtu3_d_txpkts_v`, `mtu3_d_txbytes_v`, `mtu3_d_txq_v`, `mtu3_d_txcpr_v`,
`usb_cdc_tx_count()`, `usb_cdc_tx_dropped()`) to **two** independent
reset-surviving places:

* the crash record, kind **12** (`core/record.kr`'s own table -- **kind 11 was
  already taken**, by `core/journal.kr`'s journal-write-failure kind, and
  reusing it would have silently corrupted that kind's decoder; this was
  caught by reading the table before picking a number, not by a failing gate),
  one `rec_event(12, 0, (idx << 56) | value)` per field, in the same packed
  shape as the existing kind-8 (`beg_looplog`) and kind-9 (`mtu3` port
  snapshot) dumps a few hundred lines above it in `begonia.kr`;
* the handoff tag ladder, an unstamped `beg_hlog_store(0x4B58204241445520)` --
  `"KX BADU "` -- so the tag is a bare positional marker (something happened
  here) rather than the values themselves.

**Why these two, and not the literal 4-slot "crumb" region.** The brief's own
wording pointed at "a numeric crumb facility" (`beg_crumbs_show`, `crumb
<hex>` in `hlog` output) as precedent that cheap numeric breadcrumbs are a
known, reset-surviving pattern here. That literal region (`0x4D0A0000`, 4
fixed slots) is not reusable for this: it belongs to the kexec **trampoline's**
own four stages (entered / cleaned / mmu off / copied), written by
hand-assembled stores during the COPY that happens on the way IN to a new
kernel. `beg_hl_bad` runs in the CURRENT kernel, deciding to reset itself --
at that point the 4 slots hold whatever THIS kernel's own entry trampoline
left behind, which is itself diagnostic evidence (did this kernel's own jump
copy finish cleanly?). Overwriting it would destroy that, not add to it. The
handoff tag ladder is the equivalent facility that is actually free to extend
from ordinary code, and it is the one every broken boot in this hunt has
already been read back through (see "the handset must be power-cycled into F
... its handoff log survives the reset" above, and the four broken-swap
narrations that follow it) -- so it is the mechanism with actual precedent for
THIS failure family, not merely a mechanism that exists.

**How survival is known, honestly.** The crash record's `rec_persist` pair and
the handoff tag ladder are not new claims -- both were independently measured
to survive a reset by earlier tasks (Task 3's stale-cache finding measured the
`rec_persist`/`dc cvac` behaviour at the byte level; every one of the four
broken-swap forensics entries above read the handoff log back after a
power-press). What is **not** witnessed is this specific write, on this
specific path, on hardware -- no handset step in this task ran. Record it as:
the mechanism is proven, this particular call to it is not.

**Mutation testing.** `tools/mutate_health.sh` gained 8 mutants for the 6 new
`test.sh` rows (row 2's mutant kills row 6 too; row 4's period-lowering
mutant kills the pre-existing custody-open row too, as argued above):

| row | the mutant that turns it red |
|---|---|
| `beg_hl_bad` reads `beg_jumped()` and `beg_hold_this_boot` into the one call that decides whether to act | the call's `jumped` argument hardcoded to `0` |
| the reset in `beg_hl_bad` comes after the decision that allows it (+ the USB witness row) | a second `psci_system_reset()` hoisted above the decision and the witness call |
| `beg_hl_bad` no longer claims no action on this build | the exact string put back into a DIFFERENT `jr_event` call already in the function -- proves the row reads `src`, not the comment/string-stripped `bare` every other row reads, because the placeholder lived inside a string literal `strip()` blanks |
| the custody bound stays under the armed watchdog period (2 mutants, 2 directions) | `WDT_CUSTODY_S` raised to 31; the armed-branch `begonia_wdt_arm(31)` lowered to 20 |
| the BAD-path USB witness records all eight counters and the tag (2 mutants) | the `mtu3_d_txbusy_v()` line dropped; the `KX BADU ` tag store dropped |
| `beg_hl_bad_usb_witness` runs before the reset it explains | the call site deleted from `beg_hl_bad` |

**A process trap worth recording**, not a code one: the first mutation run for
this task was started, then killed with `SIGKILL` mid-run (by PID, not
`pkill`) after the kind-11 collision above was found and fixed on the live
tree while the campaign was reading it. `SIGKILL` does not run the script's
own `trap ... EXIT` cleanup, so its `restore()` never fired -- `kernel.kr` was
left holding one live mutant (the "desktop's idle pass never polls" row) until
`git status` caught it and `git checkout -- kernel.kr` put it back. Editing
files that a running mutation campaign owns is the mistake; the fix is to wait
for a campaign (or kill it and check `git status`) before touching its inputs
again.

## FLASH-TIME CHECKLIST for whoever flashes F next (carried here because the workspace note that first wrote it is not tracked in git)

Measured 2026-09-21 19:35: the flashed F (`20260915-222203-ce4ec9c`, boot seq
387, EL1) is too old to help diagnose anything from here on -- it has no
`health` command and no `usb` command, only `diag`. The `usb` diag command
(`beg_usb_kv`, 84 sites) exists on both `main` and `health`, so flashing the
plan-3 kernel brings it back.

1. **Capture a healthy baseline immediately after the flash**, from the same
   build that will later be swap-tested, and write it down: `usb` (rdy, tp,
   txdrop, txqueued, ...), `health` (the verdict and every check), `version`
   (build stamp, boot seq, exception level), `hlog` (the tag ladder of a GOOD
   boot). A baseline from a DIFFERENT build is not a baseline -- this is the
   whole reason the mute boots have taught so little: there has never been a
   healthy reading of the SAME code to compare a broken one against.
2. **Then re-read `hlog` after a deliberate reboot** to confirm on this build,
   before relying on it as the reset-surviving witness Step 2c above uses.
3. Only then run this task's Steps 3, 4 and 5, and the plan's own Task 5
   handset steps that follow them.

**SINCE PLAN 5, A FLASH NO LONGER DECIDES WHICH KERNEL RUNS.** Add this to the
list before anything else, because it makes every step above read the wrong
build. `begonia-cycle.sh` writes F and disarms the staged image, but it does not
touch the volume -- so `good.arm` survives, the freshly flashed F finds a
verified known-good slot, and JUMPS INTO IT. Watched on 2026-09-23 (seq 480 ->
481): `version` after a flash reported `20260923-161527-355410b`, an image from
twenty minutes earlier, not the one just written. Nothing failed; the chooser
did exactly what it is for.

The trap is that it is indistinguishable from a flash that did not take. Two
ways to tell, and one way to stop it:

- `version` reports a build stamp that is not the one you flashed.
- `health` prints `this kernel was entered by a jump` and a target record with
  `src 2` or `src 3` -- the good slots. A flash that really is running F says
  nothing about a jump at all.
- To hold F: `put good.arm x` from the prompt before rebooting, which leaves a
  one-byte record that fails its length check, so the chooser declines and stays
  put. That is how the 5 GHz profiling runs were kept on the build being
  measured. `badlst add <fnv>` of the slot's image works too and is permanent
  until removed.

Decide before flashing which of the two you want. Neither is wrong; only the
unnoticed one is.

## Task 5 HANDSET STEPS: all four sequences WITNESSED (2026-09-21 23:05-23:25)

The desk half shipped UNWITNESSED. These are the runs that witnessed it, on
`20260921-230508-4faabfa` flashed to `boot` via `tools/begonia-cycle.sh`.

**The flash itself.** Clean, up in **16 s**, no custody false-fire on the cold
boot -- the risk flagged before flashing (a bring-up stretch over 30 s without a
milestone would reset a working phone) did not materialise. First flashed kernel
that answers `health` at all; the old F answered `unknown: health`.

**The healthy baseline**, captured immediately after the flash, from the same
build later swap-tested. This is what three mute boots never had:

    health: verdict GOOD  (usb/dram/rate/vectors all pass, entry sctlr 30c50830)
    diag --- bulk ---  rdy 1  inits 1  tp 70  tb 3062  txdrop 0  txqueued 478

A wedged pump reads `rdy 0` (never ran) or `rdy 1` with `tp` stuck and
`txqueued` climbing. `hlog` survived the flash: 45 entries over three boots,
including the new `KXSCT0` tag and NO `KX CUST`.

**Step 3 -- a broken jumped kernel goes back.** Mutant: `beg_hl_eval_usb`
returns `HL_PENDING` unconditionally, so the check cannot pass and runs to its
20 s deadline. Swapped in as boot seq 390.

    seq 390  jumped, verdict BAD, usb FAIL at its deadline -> RESET
    seq 391  the FLASHED kernel, "previous boot verdict BAD codes 0x00000001"

Code 0x01 is check id 1, the USB check. The crash record carried **kind 12**,
Step 2c's USB witness, written before the reset: rdy 1, txbusy 0, txpkts 41,
txbytes 2646, txqueued 105, txdrop 0 -- correctly showing a HEALTHY bulk path,
because the mutant broke the CHECK, not USB. The instrument works end to end.

**Step 4.1 -- a hold stops it.** `health hold` on seq 391, then mutant M
(`20260921-231736`) swapped in as seq 392:

    verdict BAD, "this kernel was entered by a jump",
    "hold: this boot will not act on BAD"  -> STAYED UP
    journal: "BAD verdict under a hold -- staying"

**Step 4.2 -- a kernel that was not jumped never acts.** The SAME image forced
in again (`begonia-swap.sh --no-build --force`; the script short-circuits on a
matching stamp without `--force`), seq 393. Same stamp means the target record's
writer is itself:

    verdict BAD, "this kernel was not entered by a jump", NO hold line -> STAYED UP
    journal: "BAD verdict on a kernel that was not jumped -- staying"

**Step 5 -- the hold covers one boot only.** Proven by 4.1 vs 4.2: the hold taken
before 392 did not carry into 393, which shows no hold line and stayed up for a
different reason.

**Step 4.3 -- the discriminating case.** Rebuilt so the stamp differs (M2,
`20260921-232229`), swapped as seq 394: jumped, no hold.

    seq 394  -> RESET
    seq 395  the FLASHED kernel, verdict GOOD, not jumped
    M2's own log (boot-000088.txt), preserved by the bounded pre-reset flush:
      +21.170s ERR health 343 usb          <- E_HL_DEADLINE
      +21.170s ERR health 0 verdict BAD
      +21.170s ERR health 0 BAD verdict -- resetting to the flashed kernel

Four swaps in this session, **none went mute** -- against the ~3-in-8 rate of
[[broken-swap-recurs]]. That is luck, not a fix.

**ONE REAL DEFECT FOUND, and it is not in Task 5's code.** The first boot of the
flashed kernel reported `this kernel was entered by a jump` -- on a cold-booted
FLASHED kernel. `beg_tgt_take_into` sets jumped from one test:

    uint64 jumper = load64(b + 40)                        // who WROTE the record
    if jumper != beg_stamp_id() { store64(out + 40, 1) }  // != me, so I was jumped

It never asks whether **I am the image the record was written FOR**. The mute
swap of 15:21 left a record unconsumed; the flashed kernel inherited it. A plain
`reboot` then read "not entered by a jump", so it is a one-shot, not a standing
wrong answer.

Why it matters now that Task 5 is live: such a boot judging itself BAD would
reset "to the flashed kernel", which IS itself -- a loop bounded only by the
bootloader's three-strike drop to fastboot. Task 5's safety argument assumes the
record is always consumed by its intended target, and a kernel that goes mute
breaks exactly that assumption. Plan 4 fills the target record's stamp; when it
does, `beg_jumped` must require target_stamp == my stamp, not merely
jumper != me. Until then, after any mute swap + power-press, do not run a
BAD-verdict experiment on the next boot.

## What a 13.5 MB FNV pass costs (2026-09-22 09:52)

Plan 4 wants a stamp scan, and `beg_kexec` already hashes the whole image one line before the
trampoline, inside watchdog custody, with `beg_fnv1a` — a per-byte loop carrying no
`begonia_wdt_pet()` and no `wdt_milestone()`. Two reviews looked for a wall-clock figure for that
pass and found none anywhere in `docs/`. Measured with a `fnvtime` command on
`20260922-094614-da712f9`, over the uploaded 13,510,212-byte image, three runs:

    cntvct ticks 1496752 / 1496776 / 1496761      cntfrq 13000000

= **115.14 ms**, i.e. **~117 MB/s**. The spread across three runs is 24 ticks — 1.8 us out of 1.5 M,
0.002% — so this is not a noisy number.

**The constraint the plan was carrying is lifted.** Custody withholds pets after 30 s without a
milestone; 115 ms is **0.4%** of that budget. A second full pass on the boot path costs another
115 ms and cannot approach the starvation bound. Plan 4's Task 0 asked for this before placing any
scan near `beg_kexec`, and the answer is that placement is safe.

**A wrong clock was caught on the way, and is worth recording.** The first attempt timed the pass
with `sys_ticks()` and printed it beside `a64_cntfrq()`. `sys_ticks()` is `a64_ticks_v()`, a counter
of GIC timer INTERRUPTS at `BEG_HL_HZ = 100` — not CNTVCT. It read "11 ticks" against "13000000",
implying 0.85 us for 13.5 MB, or 16 TB/s. The FNV value was correct, so the work had happened; only
the unit was wrong. `rdtsc()` reads CNTVCT_EL0, which is the clock `a64_cntfrq()` actually describes.

## Task 2: the arm record carries a stamp, both directions witnessed (2026-09-22 16:40)

The arm record is a FILE whose length two readers check, and the boot reader refuses while printing
nothing of its own -- so getting this wrong means an armed phone silently stops booting its armed
image. Both directions were constructed deliberately on the handset rather than argued.

**A 24-byte record, written by a pre-Task-2 kernel, is still read.** Armed from
`20260922-124615-d005d59` (which predates the stamp), then the Task 2 kernel swapped in over it:

    ARMED.
      expects fnv1a 1074f9f5cb4d8da8
      expects bytes 13510212
      old 24-byte record -- armed before this kernel could stamp it; stamp unknown.

Accepted, both fields correct, and the stamp reported ABSENT rather than refused (the brick) or read
out of whatever the stack held past the 24 bytes `fs_read` actually delivered.

**A 32-byte record carries the real stamp, and it was predicted before it was read.** The current
image was staged and armed by the Task 2 kernel. Offline, scanning `build-phone/Image` for the
sentinel and hashing to the NUL gives `3db997def37bbfb8`. On the phone:

    expects stamp 3db997def37bbfb8

**A trap worth recording: `kstage arm` boots whatever `staged.img` already is.** Arming to produce a
24-byte record made the next boot enter a THREE-WEEK-OLD image (`20260915-204247-5cbbd3e`, boot seq
414 -> 416) because `staged.img` on the volume was stale. Nothing broke -- that kernel answers, and
`kstage disarm` clears the PMIC bit the boot path reads -- but check what is staged before arming,
or stage first.

Phone left disarmed, `staged.arm` removed, booting the flashed kernel.

## The mute swap is decided by the image's code size (2026-09-22 19:10)

> **Superseded 2026-12-14 by "The page rule" near the end of this file.** The size only
> mattered because it moves the page tables. Do not pad a parent, hold `filesz` constant or
> flash to "reset" anything: read the two table addresses. The measurements below stand.
> That these September swaps followed the page rule was **not** checked: their images were
> not rebuilt.

**The "alive but broken" kexec boot is not intermittent.** It is a deterministic function of what
`boards/begonia/begonia.kr` compiles to. The same source, the same pinned compiler and the same
handset: one `filesz` wedges on every attempt, another one hundred bytes away is clean on every
attempt. Thirteen swaps, every one through `tools/begonia-swap.sh`:

| krc `filesz=` | what it is | swaps | result |
|---|---|---|---|
| 1471928 | ApexRift `528a9b3` | 4 | clean 4/4 |
| 1471984 | `528a9b3` + one extra static | 2 | clean 2/2 |
| **1472040** | `528a9b3` + 112 B of inert code | 1 | **clean** |
| **1472120** | `528a9b3` + 192 B of inert code | 1 | **wedged** |
| 1472192 | + 264 B | 1 | wedged |
| 1472264 | + 336 B | 1 | wedged |
| 1472552 | ApexRift `2221f4a` (plan 4 Task 3) | 6 | wedged 6/6 |
| 1472576 | `528a9b3` + size-matched inert padding | 2 | wedged 2/2 |

Seven clean and six wedged, separating perfectly by size. **The threshold lies between filesz
1472040 and 1472120**, an eighty-byte window. This is why 2026-09-20/21 read as "three of eight":
the image size was never held still between attempts.

**THE PADDING IS THE PROOF, and it is why a commit-by-commit bisect frames an innocent commit.**
`2221f4a` was convicted six times for nothing: its boot path does exactly what its parent's did on
the records these swaps produce, and the parent padded to the same size is equally guilty. The
padding is a `beg_pad_shift` of N dead statements called from `beg_cmd_health` under an argument
that cannot occur -- semantically inert, and it wedges. So a mute swap does not convict the
change that was swapped. (This used to say: pad the parent to the same filesz and swap that.
Compare the table pages instead.)

**plan 3's machinery caught it exactly as designed, with no power press.** The wedged kernel failed
its USB check at the 20 s deadline, wrote the kind-12 witness, journalled `verdict BAD` and reset
itself; the next boot printed the witness as `recovered after reset: kind 12 arg 0x<idx><value>`:

| idx | counter | wedged | healthy baseline |
|---|---|---|---|
| 1 | `mtu3_d_ready` | 1 | 1 |
| 2 | `mtu3_d_txbusy` | **1**, latched | 0 |
| 3 | `txpkts` | **0** | 70 |
| 4 | `txbytes` | **0** | 3062 |
| 5 | `txq`, sticky OR of TXQCSR2 | 0x18100 -- ACTIVE (bit 15) was seen | |
| 6 | `txcpr`, MAC_TXQCPR2 | **0x42E00000**, parked at the ring's start | |
| 7 | `usb_cdc_tx_count` | 2057 queued | |
| 8 | `usb_cdc_tx_dropped` | 0 | |

The device enumerates and EP0 serves the entire control path -- the host log shows ApexRift's own
descriptors appearing about two seconds after the jump -- and then one TX GPD is armed and the
engine **never completes it**. `qmu_gpd_hwo()` never reads 0, so `mtu3_bulk_service` never re-arms,
and the console is mute while everything else runs.

**Ruled out, each by measurement rather than argument.** GPD cache coherency: 0x42E00000 is
Device-nGnRE through `MMU_DMA_L2_INDEX = 23` (arch/arm64/mmu_arm64.kr), so `mtu3_dsb()` alone is
the correct barrier and no clean is missing. Frame alignment: `u8[48]` and `u8[56]` both compile to
`sub sp, sp, #192` -- checked by decoding the emitted SP adjustments, not by reading the source.
The static count: one extra static and nothing else is clean twice. The static-table cap: `8822fb6`
is an ancestor of the pin `7d23940`.

**What is left is timing, not correctness.** A *clean* swapped boot passes its USB check at
**+5.8 s** where the flashed kernel passes at **+1.1 s**. Swapped kernels already sit near the edge
of something, and code layout -- instruction fetch, I-cache -- decides which side of it a given
build lands on. The place to look is a missing or too-short delay in the MTU3 bulk/QMU bring-up.

### Correction, two hours later: a flash cycle resets it, and that changes the claim (2026-09-22 21:20)

**The table above is a real measurement and the conclusion drawn from it was too strong.** After
the handset was flashed -- fastboot, LK, a cold boot of a `filesz 1472840` image, which is itself
inside the "wedged" band and came up in **16 s** -- the wedge stopped reproducing at every size
that had produced it:

| image | filesz | before the flash | after |
|---|---|---|---|
| ApexRift `2221f4a`, unchanged | 1472552 | wedged 6/6 | **clean 3/3** |
| `528a9b3` + inert padding | ~14724xx | wedged | **clean** |

The last of those three is the one that settles it. `2221f4a` was swapped **out of a kernel that
was also `2221f4a`** -- neither side carrying any fix, which is byte-for-byte the configuration
that failed six times out of six -- and it swapped in 14 s.

**So size is not the whole variable.** Within one epoch the separation was perfect and the inert
padding control was decisive: something about compiled size really does decide the outcome *while
the phone stays in whatever state it is in*. But that state is not a property of the image, it
survives kexecs and watchdog resets, and a fastboot cycle clears it. A threshold measured before a
flash says nothing about where the threshold is after one.

**What survives from the earlier entry:**

- A mute swap does not convict a commit. The padded parent proved plan 4's Task 3 innocent
  after it had been convicted 6/6.
- (Withdrawn 2026-12-14: "pad the parent" and "hold filesz constant". What has to be recorded
  beside a swap result is the L1 page of **both** kernels, the old one and the new one.)
- The kind-12 witness and what it said about the wedged boot: the transmit queue dead, the
  armed GPD still HWO-owned, EP0 -- the one endpoint that does not use the QMU -- answering
  normally throughout. (This said "dead in both directions" until 2026-12-14. That witness
  had no receive field, so it could not show it.)

**What does NOT survive:** "the mute swap is decided by the image's code size" as a general claim,
and any threshold quoted as an absolute number.

### The IP is never reset across a jump, and that gap is real (2026-09-22 21:20)

Confirmed on the silicon, and worth keeping regardless of whether it is the mute swap's cause.

`mtu3_power_up()` **clears** `SSUSB_IP_SW_RST` and never asserts it. From a cold boot that is the
whole job -- the bootloader leaves the bit set. After a kexec it is a no-op: `mtu3_quiesce()` drops
SOFT_CONN and waits 20 ms, but leaves the endpoints configured, both QMU queues started, TXQSAR2
pointing into the outgoing kernel's ring and the engine parked wherever it got to. The incoming
kernel then runs a bring-up written for a controller in reset against a controller that was never
stopped.

**Bit 0 of `IPPC_PW_CTRL0` is that reset, measured rather than transcribed.** mtu3.kr's Stage A note
says `HW_SUB_ID` reads 0 whether the bit is set or clear, so it could never be confirmed that way.
It was confirmed directly: `mw 0x11203e00 0x10411021` on a healthy phone killed USB between the
command and its own read-back, and the host logged the disconnect. (`PW_CTRL0` read `0x10411020`
beforehand -- bit 0 clear, IP running, as predicted.)

`mtu3_quiesce()` now asserts it on the way out, so the next kernel is handed the state the
bootloader hands it and the one bring-up path that has always worked is the one that runs.
`mtu3_power_up()` asserts-then-clears as well, which matters when the outgoing kernel is an older
build that does not quiesce this way.

**THIS IS NOT PROVEN TO FIX THE MUTE SWAP, and the flash is why.** The fix had to be flashed to be
testable at all -- every `kexec go` is performed *by* the flashed kernel -- and the same flash
removed the phone from the state in which the wedge reproduced. Asserting the reset on the incoming
side alone, tested before the flash, did **not** rescue a wedged swap (filesz 1472784, wedged).
The honest status: a confirmed gap, closed on both sides of the jump, with its effect on the mute
swap untested. If the wedge returns on a phone running this kernel, the fix is wrong.

### The IP-reset fix is DISPROVEN as the cure (2026-09-23 00:55)

The commit that added it said: *"If the wedge returns on a phone running this kernel, this is wrong."*
It returned, and this is that entry.

A swap out of `20260923-005041-3a2fcd6` -- a kernel carrying the reset on **both** sides of the
jump -- into an image carrying it too came up wedged, and a second attempt at the same image
wedged again. The witness is **byte-for-byte what it was before the fix**:

    ready 1  txbusy 1  txpkts 0  txbytes 0  txq 0x18100  txcpr 0x42E00000  queued 2057  dropped 0

`mtu3_quiesce()` is unconditional and runs three lines before the trampoline, so the assert did
happen. **Its `KX QUIE` tag is not in the handoff log and that proves nothing**: `beg_hlog_reset()`
runs at begonia.kr's jump path immediately before `KX OLD`, so every tag the outgoing kernel wrote
is erased by design. Checking for the tag and finding it absent was very nearly recorded here as
evidence that the quiesce had been skipped.

**What the change is still worth.** It closes a real and confirmed gap -- the IP was genuinely
never reset across a jump, and bit 0 of `IPPC_PW_CTRL0` is genuinely that reset -- and it makes the
state handed to the next kernel well defined instead of "whatever the last one left". It is simply
not the cause of the mute swap. The rows and mutants stay; the claim does not.

**And the epoch model held.** The flash cleared the failing state; roughly twenty swaps later it is
back, with `3a2fcd6` at filesz 1475720 clean and the same tree plus a timing change at 1476320
wedged twice. That is the same shape as before the flash: deterministic per build, threshold
somewhere between two nearby sizes, and no relation to what the change actually does.

**So the reproducer is live again, which means: do not flash this handset.** A flash is what
destroyed the last one. (2026-12-14: a flash changes which kernel is jumped *from*, and so the
old table's page. That would explain both the "epoch" and its end. No flash is needed or
forbidden on this account now.)

## Task 5: what routing a swap through storage costs (2026-09-23 01:20)

Measured on the handset for the 13.5 MB begonia image, against `userdata` over UFS:

| stage | host-side bracket | **the phone's own clock (2026-09-23 03:00)** |
|---|---|---|
| write (`kstage`) | 15-25 s, variable | **18977 / 19002 ms** |
| read back (`kstage load`) | 12-20 s | **10442 / 10437 ms** |
| **storage adds** | ~45 s (estimated) | **29 s (measured)** |

**The bracketed figures below are superseded by the third column** and are kept because the way
they were wrong is instructive. They are biased HIGH -- the read-back's bracketed floor of 12 s
sits above the true 10.4 s -- because each `run N` window includes console setup before the command
starts, so the work always looks longer than it is. The estimate of ~45 s was half again too big.

against a direct path of roughly 14 s of upload plus 14 s of jump. So a staged swap costs about
three times a direct one in phone time, and that is the price of the image existing somewhere
afterwards.

**THE FIRST TWO ATTEMPTS AT THIS NUMBER WERE BOTH THE INSTRUMENT, and the way they failed is worth
more than the number.**

*Attempt one: the host's wall clock.* `begonia-swap.sh` timed `kstage` by wrapping its console
capture in `date`. But `run N` holds the console open for a fixed N seconds whatever the phone is
doing, so a 13.5 MB write "took 61 s" and the read-back "took 60 s" -- which were the two `run 60`
windows, to the second. The pair of near-identical numbers is what gave it away.

*Attempt two: shrinking the window until the completion line disappears.* Sound in principle, and
it produced a non-monotonic table -- completing at 20 s and not at 21, completing at 8 and not at
12. The cause is that a command still running when the next capture opens spills its output into
it. Draining with a short `version` between probes and repeating each width twice fixed the
read-back (0 0 / 0 0 / 1 1, cleanly monotonic) but NOT the write, which stayed noisy at 15 and 20
and was solid only at 25. That noise is the measurement working: the write really is variable,
because it shares the CPU with whatever else the kernel is doing.

**The permanent instrument is on the phone**, not the host: `kstage_write` and `kstage_load` now
time themselves in CNTVCT and print `write ms` / `read ms`, which `begonia-swap.sh` parses and
falls back to `?` rather than to a number that is wrong. `kstage_ms_since` uses `rdtsc()` and
`a64_cntfrq()` and says in its own comment why it is not `sys_ticks()` -- that mistake produced a
16 TB/s FNV figure once already. **Those numbers have not been read off a handset yet**: the kernel
carrying them is in the wedged size band and has not booted.

**The capture windows are now set from this**: `run 40` for the write and `run 30` for the
read-back, replacing a guessed 60 and an original 10 that was tuned to the direct path. The window
is a floor on what every swap costs as well as a ceiling on what the phone may take, so leaving 60
in place would have added half a minute to every swap for nothing.

### The tree outgrew this epoch's clean band (2026-09-23 01:45)

After plan 4 Task 5, HEAD builds to `filesz 1476320` -- the exact size that wedged twice on
2026-09-23 -- and every size above the threshold wedges: nine were measured that way before the
last flash, with no clean one among them. So **no build of this tree could be swapped in at all**,
and Task 6's handset steps had no way to run.

That is a recurring cost worth naming: a swap-only workflow has a ceiling, and the ceiling moves
only when the epoch resets. The reproducer and the ability to swap are the same resource spent two
different ways.

**The reproducer was therefore spent deliberately, not lost.** What it was needed for -- disproving
the IP_SW_RST fix -- was measured and recorded first; Task 6 Step 4 wants a flash regardless,
because the boot reader it tests is the FLASHED kernel and every flashed kernel to date predates
plan 4. (2026-12-14: there is no size band to outgrow. "The page rule" near the end of this
file says which pairs fail, before anything is sent.)

## Task 6: the handset, all five steps (2026-09-23 02:50-03:20)

Flashed `20260923-025044-774a427` -- the first flashed kernel to carry plans 3 and 4 -- with
`tools/begonia-cycle.sh`, no human at the handset, up in **16 s**. That matters for Step 4: the
boot reader the plan deferred is the FLASHED kernel, so until now there was nothing to test it
against.

**Step 1 -- a staged swap, and the target stamp is right.** Seq 470 -> 471, 15 s after `kexec go`:

    this kernel was entered by a jump
    target record jumper stamp 2414efa08af18bfc
    target record target stamp b61661c61c720c4b
    this kernel stamp        b61661c61c720c4b
    target record src 1

The first non-zero target stamp ever read on hardware, and it names the running image. `src 1`
also confirms the staged path is what ran rather than "an upload nobody staged".

**Step 2 -- the identical-image case reads JUMPED**, which is the inversion Task 3 Step 2 decided.
Reachable because `staged.img` already held the running image: `kstage load` then `kexec go`.
Seq 475 -> 476, all three stamps equal:

    this kernel was entered by a jump
    target record jumper stamp 3023cf66825774cc
    target record target stamp 3023cf66825774cc
    this kernel stamp        3023cf66825774cc

Under the old rule this reads NOT jumped, and `hl_should_act` returns 0 when `jumped == 0` -- so a
BAD verdict would have left it alive and broken. The comment that called that "the safe direction"
was wrong and this is the measurement that says so.

**Step 3 -- THE STALE RECORD, BUILT ON PURPOSE.** The case the plan exists for. Planted from the
SWAPPED kernel so that neither the jumper nor the target is the kernel that boots, then rebooted
into the flashed one. Seq 473 -> 474:

    this kernel was not entered by a jump
    target record jumper stamp 3023cf66825774cc   (the swapped kernel)
    target record target stamp 1111111111111111   (an image that does not exist)
    this kernel stamp        2414efa08af18bfc

**Old rule: jumper != mine, so JUMPED. New rule: target != mine, so NOT jumped.** This is the exact
2026-09-15 shape -- a record outliving its jump makes a cold-booted flashed kernel claim it was
jumped, and on a BAD verdict reset into itself forever.

*It could not be built with `mw`, and that is worth recording.* Fourteen hand-written words read
back correctly through `md` and were **gone after the reboot**: the record page is normal cached
memory and a warm reset drops dirty lines. The real writer calls `rec_persist`, which is why
`hlrecplant` is a command and not a recipe. The same planting through `beg_tgt_write` survived.

**Step 4 -- both halves, because the flashed kernel is finally plan-4.** The console half,
`kstage status` on a 32-byte record:

    ARMED.
      expects fnv1a 9000a46c4411df52
      expects bytes 13510212
      expects stamp 3023cf66825774cc

The boot half, armed and rebooted -- seq 476 -> 478, the flashed kernel reading the 32-byte record,
verifying it and entering the staged image:

    target record jumper stamp 2414efa08af18bfc   (the flashed kernel jumped)
    target record target stamp 3023cf66825774cc   (the image it entered)
    target record src 1

**That run also proves a line from Task 4 that nothing else could.** `kstage_autoboot` sets the
staged-load record before calling `beg_kexec`; without it the jump would have been refused with
`E_KEXEC_UNVOUCHED` and the handset would have stayed on the flashed kernel saying nothing, since
the automatic path has no console to be told on. It entered the staged image, so the vouch is right.

**Also on hardware, Task 4 Step 5's refusal**, with the real `st_find` scan over 13.5 MB:

    kstage: that image carries THIS kernel's build stamp, error 353
      stamp id 3023cf66825774cc

**And `hlrectest` prints `HLREC OK`** on the handset -- all 26 rows including 24-26, the stamp path,
at the real addresses with the real writer.

**Task 5's numbers, finally read off the phone's own clock** (the earlier host-side figures were the
capture window, see above): write **18977 ms**, read-back **10442 ms**, and on a second run 19002
and 10437 -- so storage adds **29 s** to a swap, not the ~45 s the bracketing estimated. The
bracketing was biased high by console setup inside each window; its read-back floor of 12 s is
above the true 10.4 s. Windows of 40 and 30 stand.

Handset left on `20260923-030305-774a427`, **disarmed**, `staged.img` present, boot seq 478.

## Plan 5 Task 6: the fallback chain on the handset (2026-09-23 16:15-16:40)

**Step 1 -- a GOOD kernel promotes itself after ten minutes, and it was watched
rather than inferred.** `20260923-161527-355410b` swapped in through the staged
path (seq 478 -> 479, src 1), and a passive console capture spanning the window
caught it happening with nobody typing anything:

    promote: this image has run for minutes, writing it to slot 0
      about forty seconds of storage -- the prompt is quiet until it finishes.
    promote: committed -- slot 0

`good` then reported the record, and `good verify` read all 13.5 MB back off the
volume:

    good: live slot 0
      fnv1a 9ff8a0f74e8564b0
      bytes 13510212
      stamp b5d397def97567db
      VERIFIED: the slot holds what the record says.

**Cross-checked against the desktop, not just against itself**: an independent
FNV-1a of `build-phone/Image` on the host gives `9ff8a0f74e8564b0` and 13510212
bytes -- the same numbers. The handset promoted the image it booted, and the
bytes on its volume are what was built here.

**Step 3, first half -- THE CHOOSER TOOK THE KNOWN-GOOD IMAGE, and nobody asked
it to.** Flashing plan 5 so that F would carry the chooser (`begonia-cycle.sh`,
no hands, up in 16 s) left the volume intact -- `good.arm` still named slot 0.
The flash cycle disarms any staged image, so the newly flashed F booted with
nothing armed, fell through to `fb_try_good`, verified the slot and jumped:

    this kernel was entered by a jump
    target record src 2                      <- good-a, not staged and not an upload
    target record target stamp b5d397def97567db
    target record image fnv 9ff8a0f74e8564b0
    health: verdict GOOD

seq 480 -> 481, and `version` reports `20260923-161527-355410b` -- the PROMOTED
image, not the one just flashed. The handset is running its own fallback. `src 2`
is what proves which branch chose it: 1 would be staged, 4 an unstaged upload.

That also exercises, unforced, three things written blind the same day: the
known-good record surviving a flash, `fb_good_verify` reading 13.5 MB back
before any jump, and the chooser's second branch running only after the first
declines.

**Still owed, and why.** The remaining Step 2/3 cases -- an armed image that is
bad-listed being skipped in favour of G, and both being bad so F stays -- need a
prompt on F to call `badlst add`, and F now jumps to G on every boot before a
prompt exists. `fb_bad_add`'s guard refuses the write from a jumped kernel,
which is the rule working: the construction needs the latch held or `good.arm`
moved aside first. Step 4 (power held at the promotion commit) needs a hand on
the button and is not something this session can claim.

### Task 6 continued: the slots alternate, and a bad image is refused (17:50-18:55)

**Step 1, second half -- the promotion alternates.** With a valid record naming
slot 0, the next staged kernel to survive ten minutes wrote the OTHER slot and
the record followed it:

    promote: this image has run for minutes, writing it to slot 1
    promote: committed -- slot 1
    good: live slot 1   fnv1a 075c35c1bf0e095a   stamp 1617fcd84d19fcd8

Both `good-a.img` and `good-b.img` now exist. At no instant was the live slot
the one being written, which is the entire reason there are two.

**Steps 2 and 3 -- constructed, not waited for.** The obstacle was that F jumps
to G before a prompt exists, and `fb_bad_add` refuses a write from a jumped
kernel -- the guard doing its job. So the construction works WITH it:
`put good.arm scribble` makes the record eight bytes, `fb_good_read` refuses it,
F has no G and keeps its prompt. From there:

    badlst add 9ff8a0f74e8564b0     -> badlst: listed 9ff8a0f74e8564b0
    kstage arm                      -> *** ARMED ***  fnv1a 9ff8a0f74e8564b0
    reboot                          -> build 20260923-163311-355410b, seq 483

The handset came up as **F and refused to enter its own armed image**, and the
journal names why:

    WRN fallback 0 the armed image is bad-listed -- not entering it

`kstage status` still reports **ARMED** afterwards, so this is a live decision
taken on every boot rather than a one-off disarm -- which is exactly the reset
loop being prevented. The same boot is also the "both unavailable, stay F" case:
S condemned and G deliberately corrupt.

**A REAL BUG, AND ONLY THE HANDSET COULD HAVE FOUND IT.** `good` printed
`error 0` for the record corrupted to eight bytes. The command read `ar_errno()`
AFTER the `fs_lookup` that distinguishes "absent" from "corrupt" -- and that
lookup SUCCEEDS, clearing the code on its way. The desktop has no volume to
corrupt, so no gate row could have reached it. Fixed by capturing the code at
the moment of failure; row 55 and a mutant pin it. **Read a failing call's errno
before anything else runs, including the call that classifies the failure.**

**The torn-tail rule, demonstrated live.** `put bad.lst -` leaves a two-byte
file, and `badlst` reports **0 entries** -- the count divides by the 17-byte
line width, so a partial line is invisible to every lookup and the next append
lands on top of it. That is the self-repair the fixed-width format exists for,
seen on hardware rather than argued.

Left on the volume: `good-a.img`, `good-b.img`, `good.arm` naming slot 1,
`bad.lst` empty, disarmed. Handset on `20260923-183825-cc4d6c9`, seq 485.
Step 4 -- power held at the promotion commit -- needs a hand on the button and
is not claimed.


## The mute swap continues into this epoch (2026-09-24 00:15)

`tools/begonia-swap.sh` wedged at **filesz 1495312** -- the tree at `aaf8e4f`.
The hlog ladder is the documented signature and not a new failure:

    16  KX SHELL      <- the swapped-in kernel reached its prompt
    17  KX BADU       <- its USB check failed at the 20 s deadline
    18  KX NEW        <- and it reset itself into the flashed kernel

(2026-12-14: read "size band" below as "page of the new L1 table"; see "The page rule".)

**No commit is accused, and that is the point.** The previous two attempts in
this same epoch wedged at 1494568 and at 1494664 -- and 1494664 was a PADDED
PARENT, semantically inert. The band covers the tree wherever it currently
sits, so "aaf8e4f wedged" is a fact about the epoch's size band, not about
aaf8e4f. The padded-parent control was already spent proving exactly that;
spending another would buy one more point on a line already drawn.

**A flash was spent deliberately, and here is the why the rule asks for.** The
reproducer this wedge constitutes would have added one band boundary to a
characterisation that already has thirteen swaps behind it. What it was traded
for is the copy-vs-decode split, which was an open question with two answers
leading to completely different work. `begonia-cycle.sh` put `aaf8e4f` up in
16 s, and the measurement is in docs/RADIO.md.

**The flash stayed put, because `good.arm` was still neutralised** from the
profiling runs -- `health` reported `this kernel was not entered by a jump`.
Had it not been, the chooser would have jumped straight back out of the build
being measured. See the flash-time checklist above.

## The mute swap is NOT decided by the image, and here is what it actually is (2026-09-24 03:00-04:00)

**The 2026-09-22 entry above says the wedge is "a deterministic function of what
`boards/begonia/begonia.kr` compiles to" -- one `filesz` wedging on every
attempt, another hundred bytes away clean on every attempt. THAT IS WRONG, and
this entry is the control that breaks it.**

### The control: identical code, identical size, different outcome

A plain rebuild rewrites only `beg_build_stamp`, a fixed-length string, so the
image is byte-identical except for fifteen characters and `filesz` does not
move. Ten swaps were run that way, all at **filesz 1500072**:

| attempt | outcome |
|---|---|
| after WiFi profiling | **WEDGED** |
| control, same code, new stamp | **WEDGED** |
| control, again | clean |
| six back-to-back | clean 6/6 |
| after 23,776 bytes of console traffic | clean |

**Two wedges and eight cleans at one size.** No image property can produce
that. (2026-12-14: a property of the PAIR can. Six back-to-back swaps of one image always
jump between equal table pages, which is a safe pair. The clean control swap does not
obviously fit, and these images were not rebuilt to check.) The thirteen swaps of 2026-09-22 separated perfectly by size because
thirteen samples of a racy failure can, not because size decides it -- and the
padded-parent rule that came out of it was the right instinct applied to the
wrong variable. **Do not bisect commits for this. There is nothing in the
commits.**

### What actually fails: the kernel is fine, the USB TX engine is not

The handoff ladder of a wedged boot reaches the end:

    KX OLD / KX JUMP / KX NEW / KXSCT / ... / KX REC / KX ROK / KX SHELL / KX BADU

`KX SHELL` means the jumped kernel got all the way to its prompt. `KX BADU` is
its own USB check failing twenty seconds later, after which it resets itself.

(`KXSCT` against the healthy boot's `KXSCT0` is a red herring worth naming: the
tag carries the low sixteen bits of the entry SCTLR and the renderer drops
bytes under 32. LK hands over 0x30c50830 -> `0830` -> "0"; the kexec trampoline
hands over 0x30d00800 -> `0800` -> nothing. Both have M and C clear, the
re-entry guard passes in both, and the difference is expected.)

### The witness, decoded

`beg_hl_bad_usb_witness` writes its kind-12 events (eight then, 41 since 2026-12-14) before the reset. It was
built on 2026-09-21 to separate two hypotheses and had never been read. From
the wedged control boot:

| idx | counter | value | |
|---|---|---|---|
| 1 | `mtu3_d_ready` | **1** | the pump runs |
| 2 | `mtu3_d_txbusy` | **1** | armed and never completed |
| 3 | `mtu3_d_txpkts` | 23 | |
| 4 | `mtu3_d_txbytes` | 2500 | |
| 5 | `mtu3_d_txq` | 0x78700 | same as healthy |
| 6 | `mtu3_d_txcpr` | **0x42e00010** | |
| 7 | `usb_cdc_tx_count` | 142 | |
| 8 | `usb_cdc_tx_dropped` | 0 | |

**It is the second hypothesis: not "the pump never runs" but "a TX descriptor
was armed and the engine never cleared it".** Twenty-three packets and 2500
bytes -- the boot log -- go out, and then the queue stops forever. Everything
after that, including the prompt, is written into a ring nobody drains. The
phone is not dead and not hung; it is a running kernel that cannot speak.

### The same-build causal diff, which had never existed

The FLASH-TIME CHECKLIST above says a baseline from a different build is not a
baseline. This is the first pair from ONE build:

| | healthy (flashed) | wedged (kexec'd) |
|---|---|---|
| `rdy` | 1 | 1 |
| `tk` (TX GPD pointer) | **42e00000** | **42e00010** |
| `tq` | 00078700 | 00078700 |
| txpkts | 932 | 23 |
| txbusy | clear | **stuck at 1** |

`docs/USB.md` reads `tk` alternating between `...00` and `...10` as the engine
walking both descriptors. The wedged engine is parked on the second one with
software waiting for a completion that will not come -- which is the failure
family `mtu3_d_txcur`'s own comment in `boards/begonia/mtu3.kr` describes:
"re-fetches GPD[1], sees HWO clear, deactivates, and never looks at GPD[0]
again ... alive-looking and dead."

### What is suggested but NOT proven

Both wedges happened with the connsys radio up; all eight cleans had it down.
WPDMA's rings live at 0x42E10000 and MTU3's GPD ring at 0x42E00000 -- the same
2 MiB Device-nGnRE block. That is a motive, not a conviction: a third attempt
with the radio up failed earlier, at the upload, with the console already
unresponsive, so it tested nothing about the jump. **Recorded as a lead.**

### Every future wedge now carries its own evidence

`tools/begonia-swap.sh` prints the kind-12 events on a failed identity check.
Reading them on 2026-09-24 meant knowing the kind number and asking for `rec
tail 200` by hand -- at `rec tail 40` the ring had already buried them. A
diagnosis that depends on remembering to look is one that does not happen.

### Twenty-eight swaps that would not wedge, and what that rules out (2026-09-24 05:00-08:00)

`tools/begonia-swapstress.sh` makes the rate mechanical: each round rebuilds
(only the fixed-length stamp moves, so `filesz` is held at 1501288), swaps, and
reads the USB counters back. Three arms, three hypotheses:

| arm | rounds | wedged |
|---|---|---|
| radio down, back to back | 12 | **0** |
| radio up (full firmware preamble before each swap) | 10 | **0** |
| console output abandoned mid-stream, nobody draining | 6 | **0** |

**Twenty-eight clean in a row, and two of the three hypotheses are dead.** The
connsys correlation that looked promising -- both real wedges had the radio up,
all the cleans had it down -- does not survive being tested: ten swaps with the
firmware loaded behaved exactly like the twelve without it. An undrained TX
backlog does not do it either.

**Every clean round reports `txrekick 0` and `txcsrlive 00008000`.** The queue
is ACTIVE on every pass that finds a descriptor uncollected, which is ordinary:
the engine is waiting for the host to poll the bulk IN endpoint, once per USB
frame. That is also why the first version of this counter was useless -- see
below.

### Two instruments that had to be corrected by the hardware

**A total was the wrong shape.** Counting every service pass that found the TX
descriptor still hardware-owned read **1,650,067 on a perfectly healthy phone**,
because the service loop spins and an in-flight packet is uncollected for most
of its life -- about 6,575 polls per packet, which is one USB frame interval.
A number that large on a working device cannot indicate a fault. Replaced by the
consecutive RUN and its maximum.

**And a recovery was written against the wrong condition.** `mtu3_bulk_service`
kicks the TX queue in exactly one place -- when it ARMS a descriptor, which it
only does while `txbusy` is 0, which only clears when the engine completes. A
missed pickup therefore deadlocks with no retry anywhere in the file, and the
obvious fix was the vendor's RESUME on an inactive queue. **The handset said no:
`txrekick` stayed 0 and `txcsrlive` read 0x8000 every time.** The queue is
ACTIVE while the descriptor sits uncollected, so the engine has not deactivated
and telling it to resume cannot help. The trigger is now a run length and is
left **disarmed** (`MTU3_TXSTUCK_KICK = 0`) until a healthy maximum is measured,
because arming it on a guess risks kicking a healthy transfer.

### What is left, and why it is the next thing to test

Every clean swap above is of a kernel that has been alive about **ninety
seconds**. Both wedges were of kernels alive **twenty minutes or more**. That is
the one condition the stress harness structurally cannot reproduce, and it is
not just "uptime": **`FB_PROM_SECS` is 600**, so a kernel past ten minutes has
had the opportunity to run a promotion -- forty seconds of storage I/O against
the same `staged.img` that a swap writes and reads back. None of the
twenty-eight rounds could ever reach that.

## The handset's console died in both directions, and here is what it is NOT (2026-09-24 08:00-08:40)

**State when this was written:** the phone enumerates correctly as
`1209:0001`, device 060, two interfaces, `/dev/apexrift` present and 0666. It
sends nothing and it receives nothing. It needs volume-down + power to reach
fastboot, or a long power hold; nothing reachable from this host recovers it.

**It is NOT a regression in the USB driver changes.** A kernel built from
`d786da1` -- the commit BEFORE any of the txstuck/txrekick/txcsrlive work -- was
built in a worktree and flashed, and is equally mute. Whatever this is, it
predates the instrument.

  (Building that worktree needs three things copied in or the comparison is
  worthless, which is the confounded-bisect trap this document already records:
  `build-phone/*.arx`, `build-phone/self_begonia.kr`, and
  `ci/.krc/kernrift/build/krc2`, plus `APEX_PHONE_OS` pointing at
  phone-os-project. Without the first two the boot image comes out 1,818,624
  bytes against the real 2,619,392 and it is not the same kernel at all.)

**It is NOT the fallback chooser sending every boot into a bad image.** A build
with `fb_try_good()` commented out -- flashed, then reverted -- is equally mute.

**It is NOT the USB hardware and it is NOT the cable.** `fastboot flash boot`
moves 2,560 KB with `OKAY` every time. The controller, the PHY, the cable and
the host's xHCI are all demonstrably fine; the bootloader's own USB works
perfectly on the same hardware in the same session.

**It is NOT ModemManager.** `/etc/udev/rules.d/99-apexrift-console.rules`
matches 1209:0001 and sets `ID_MM_DEVICE_IGNORE`; `mmcli -L` reports no modems;
no process holds a `ttyACM` fd.

**It is NOT enumeration or the descriptors.** Two interfaces, the symlink is
created by the rule, the node is world-writable.

**WHAT CHANGED BETWEEN WORKING AND NOT.** Thirty-one swaps and four flashes ran
with a perfect console. It then failed in stages over about forty minutes: first
output only -- `begonia-cycle.sh`'s "asking the phone to reboot into fastboot"
was still being honoured while nothing came back, so input outlived output --
and then input as well. A blind `reboot` and a blind `poweroff` both left the
device number unchanged at 060, which is how "input is gone too" was
established rather than assumed.

**The one thing never tried, because it needs a hand:** a true power cycle. Every
reset available from here -- warm PSCI reboot, fastboot flash, the bootloader's
own re-init -- leaves whatever this is intact.

## Six flashes that never ran, and the tool that called them all a success (2026-09-24 14:00-15:30)

**The handset was never broken.** Its kernel booted, painted, and ran a shell on
the panel throughout -- confirmed by looking at the screen, which is the one
channel this investigation ignored for six hours.

**What was actually happening: an armed staged image.** `kstage_autoboot()`
gates on `rtc_kstage_armed()`, a bit in the PMIC's RTC domain that **survives a
power cycle**. Once it was set, every boot -- including every freshly flashed
one -- jumped straight into the same stale `staged.img` from around 08:00.

**And `begonia-cycle.sh` disarms it BY SENDING A COMMAND DOWN THE CONSOLE**,
which was dead. So the disarm never landed, and the flash that followed booted
a kernel that immediately handed the machine to the old image.

**Six consecutive flashes of six different kernels all reported success and
none of them ran.** Every conclusion drawn from them was drawn about a kernel
that never executed, including:

- "a pre-mtu3 kernel is equally mute, so the USB work is exonerated" -- that
  kernel never ran
- "a build with `fb_try_good()` commented out is equally mute, so it is not the
  chooser" -- that build never ran either, and the branch it disabled was not
  even the one doing the jumping
- "a true power cycle does not fix it" -- correct, and now for a known reason:
  the arm is in the RTC domain

**HOW IT WAS FOUND, and it was not from the host side.** `ub` -- a new
four-number command added for the panel, because `diag` is refused there for
length -- came back "unknown command". A kernel that does not have a command
flashed ten minutes earlier is not the kernel that was flashed. `version` on
the glass then gave an 08xxxx stamp and the whole thing collapsed into place.

### The tool now checks what booted

`begonia-cycle.sh` ended with `console_up`, which asks only whether
`/dev/apexrift` EXISTS. That is satisfied by any ApexRift image at all, so
"[cycle] up after 16s" never meant "the kernel you flashed is running". It now
reads `version` back and compares it against the build id the build script
printed, and says which of the two jump paths is the likely cause:

    [cycle] FLASHED BUT NOT RUNNING: sent <a>, the handset reports <b>.
    [cycle] FLASHED BUT UNVERIFIED: the console did not answer `version`.

**Both jump paths survive a power cycle and both must be cleared from the
panel when the cable is dead:** `kstage disarm` for the staged arm, and
`put good.arm x` for the known-good slot -- `put` rather than `rm` because the
old image that is actually running predates `rm`.

### The control that exonerates every kernel (2026-09-24 15:40)

With both jump paths finally cleared and `begonia-cycle.sh` verifying what
boots, a kernel built from **f7d647b** -- last night's commit, whose build
`20260923-212835-f7d647b` had a working console at 21:28 -- was flashed and
confirmed running on the panel. **Its console is dead too.**

So nothing written on 2026-09-24 causes this. Not the txstuck instrument, not
the `ldp` copy, not the MMU attribute, not the fallback changes.

**WHAT THE SPLIT ACTUALLY IS: EP0 works, bulk does not, in EITHER direction.**

| evidence | reading |
|---|---|
| enumerates, descriptors correct, `dtrn` climbs 15 -> 52 | control transfers fine -- EP0 is PIO |
| `rp` does not move across five sent commands | bulk OUT delivers nothing |
| `tp` does not move, `busy 0` | nothing queued to send, engine idle not wedged |
| `rdy 1` | mtu3_bulk_init reported success |

`busy 0` is the number that matters: the TX engine is IDLE, not stuck. The
earlier kind-12 witness showed `busy 1`, and that is a different state.

**The host is not cleared either, and one test was wasted proving nothing.**
Moving the cable from `1-5.4` (behind two hubs) to `1-8` looked like a hub
test and was not: both are on **usb1**, the same xHCI controller
(0000:10:00.0). This machine has four. A port on a different controller is the
test that separates "this host's xHCI" from "the handset's QMU/DMA side", and
it has not been run.

**Also untried, and the documented tie-breaker:** `usbmon`, which reads the
wire and is subject to neither host trap. It needs root, which this session
does not have.

## The console was never dead. The invocation was wrong. (2026-09-24 16:00)

`krconsole`'s first positional argument is **SECONDS**; the device goes in
`--dev`. Every hand-run probe on 2026-09-24 was

    krconsole /dev/apexrift /tmp/out --cmd 'version'

which puts a path in the duration slot. `cstr_parse_u64` returns 0 for it, the
capture window is zero, and the tool prints **0 bytes on a perfectly healthy
handset** -- reproducibly, for any device, in any state, with nothing to
distinguish it from a dead port.

**The contradiction was visible for hours and explained away twice.**
`begonia-swap.sh` and `begonia-cycle.sh` call the tool CORRECTLY (`run 5
"hlog"`), so their console commands kept landing -- the reboot-into-fastboot
requests worked every time -- while probes run beside them returned nothing.
That should have indicted the caller. Instead it was read as "input outlived
output", and then as a device-side TX wedge.

**What this retracts:**

- "the console is dead in both directions" -- it was not
- "input is dead too", proven by a blind `reboot` and `poweroff` -- both used
  the same broken form
- every host-versus-device step downstream of those: the cdc_acm reload, the
  hub theory, the port move, the controller comparison

**What survives, because it was measured some other way:**

- **the stale staged-image arm was real.** `rtc_kstage_armed()` is a PMIC RTC
  bit that survives a power cycle, and `begonia-cycle.sh` disarms it by sending
  a command down the console. The disarm was landing, but the arm outlived the
  flashes anyway; clearing it from the panel changed the build stamp, which is
  the proof.
- **begonia-cycle.sh reporting success without checking what booted was real**,
  and is fixed: it now reads `version` back and compares it to the build id.
- **the usbmon capture was real and agrees with all of this**: sixteen bulk IN
  URBs cancelled 64 ms after DTR, and NOT ONE bulk OUT transfer. That is a
  reader that opens and closes without writing, which is exactly what a
  zero-second window does.

**The fix is in the tool, not in the operator's memory.** `krconsole` now
refuses a first argument that does not begin with a digit, and refuses zero,
naming what the slot is for. A tool whose commonest misuse is indistinguishable
from the failure it reports has to reject it.

**The handset, throughout all of it:** `health: verdict GOOD`, usb pass, dram
pass, rate pass, vectors pass, not entered by a jump.

## Plan 5 Task 6 Step 4: power held at the promotion commit -- WITNESSED (2026-09-24 20:20)

The last thing plan 5 owed, and it needed a finger on the button. **Both
sub-cases are now on record.**

### Cut AFTER the commit

A first attempt cut power ~30 s in and the slot came back **VERIFIED**: a full
40-byte `good.arm` naming slot 0, and all 13,510,212 bytes read back and hashed
to the record's own `1d926ae915b09241`. Correct -- but it did not test the
dangerous window, because the copy had already finished. **Recorded as such
rather than claimed as the result**, which is why it was repeated.

The reason the window was missed is worth keeping: the watcher polled the
console in discrete captures, so the opening announcement could be up to twenty
seconds old before it was seen. A second attempt at two-second polling was no
better -- it caught only `promote: committed`, the END line, because the
opening line fell in a gap BETWEEN captures. **Discrete polling cannot reliably
catch a transient line.**

### Cut DURING the copy -- the case the spec asks about

What worked was a gapless reader (`exec 3<>/dev/apexrift` with `cat` writing
incrementally) plus a PREDICTION: `fb_prom_t0` is set on the first poll that
sees GOOD and `src 1`, so the promotion fires `FB_PROM_SECS` = 600 s after the
jump, to within a few seconds. Announcement caught live at 20:20:32; power held
at 20:20:51.

    23 s into the ~40 s copy window, and `promote: committed` never printed

After the reboot:

| | |
|---|---|
| `good.arm` | **absent** -- `good: nothing has been promoted on this handset yet.` |
| `good-a.img` | **11,014,144 bytes** -- torn mid-write, against 13,510,212 whole |
| `good-b.img` | 13,510,212 -- **intact** |
| the boot | `this kernel was not entered by a jump` -- the flashed kernel, stayed |

**A genuinely half-written slot exists on the volume and NOTHING VOUCHES FOR
IT.** The record is written last, so it was never written at all; the chooser
found no record, declined, and stayed in the flashed kernel. The other slot is
complete. That is the invariant the whole file exists to hold -- one complete
known-good image always survives -- demonstrated against a real power cut
rather than argued.

**Plan 5 is complete.**

## The USB TX wedge has a recovery, and it was tested rather than waited for (2026-09-24 22:00)

The first properly instrumented wedge gave the numbers this needed:

| | healthy, host reading | wedged swap |
|---|---|---|
| consecutive uncollected polls | ~6,575 -- one USB frame | **201,917 and climbing** |
| `txcsrlive` | 0x8000 | **0x8000 -- ACTIVE either way** |

A thirty-fold separation, so `MTU3_TXSTUCK_KICK = 50000` is unambiguous. And
the queue reads ACTIVE in a wedge, which is why the RESUME-on-inactive recovery
drafted earlier would never have fired -- it was left disarmed on exactly that
suspicion, and the suspicion was right.

**A LONG RUN IS NOT BY ITSELF A FAULT**, which is the part that keeps this
safe. With no host reading, the engine is correctly parked on a descriptor
nobody has collected: **2,205,216 polls** was measured on a healthy phone that
simply had no reader, 44x the threshold, and the recovery rightly did nothing.
So it is gated on `usb_cdc_attached()` as well as on length. Acting on length
alone would restart a perfectly good queue every idle minute, and the console
would keep working either way -- a regression nothing could see.

### Two stages

1. **RESUME** at 50,000 polls. One register write, cannot hurt a working
   engine, and not expected to help given the queue reads ACTIVE. Issued so
   that `txrekick` beside `txrestart` says afterwards which stage did the job.
2. **Restart** at 200,000. Both descriptors re-owned behind a barrier, TXQSAR
   rewritten, `QMU_Q_START` -- which replays the ring from the top -- and
   `txcur` reset to 0 so software and hardware are on the same GPD again. It
   costs at most one packet: the bytes already taken from the CDC ring for the
   abandoned descriptor are lost and the next pass re-arms from the ring.

### Proven, not assumed

Twelve consecutive swaps came out clean with `txrekick 0`. That proves the
recovery does not MISFIRE and says nothing about whether it works, and a
failure that happens twice in ten swaps is not something to sit and wait for.

So `usbwedge` injects one: it sets HWO on the current descriptor and
**deliberately does not ring the doorbell**, reproducing the shape the witness
describes -- hardware-owned, uncollected, `txbusy` stuck, the run climbing.

    apex > usbwedge
    usbwedge: TX queue wedged on purpose -- the console should stall and return
    apex > ub
    rdy 1   restart 1

**The console stalled and came back by itself.** Fired four times in a row:
`restart` 1, 2, 3, 4, with `tp` climbing 56 -> 81 across them, so the queue is
moving real packets after each restart rather than merely reporting healthy.

**What this does NOT claim.** The injector reproduces the SHAPE of the wedge,
not whatever silicon-level cause the real one has. What is proven is the
machinery: it fires at the threshold, the restart leaves a queue that works,
and the console returns. Whether a real wedge is cured by it is still open, and
`txrestart` in the kind-12 witness is what will say -- a zero there on a boot
that still ended BAD means the wedge never reached the threshold, and a
non-zero means the restart ran and did not save it.

## RETRACTED: "the mute console recovers by itself" (2026-09-25)

**This section claimed the USB TX wedge is temporary, on the strength of a
console that went mute for sixteen minutes and then delivered 17,572 bytes in
one burst. The premise was false: the console was never mute. It was answering
perfectly the whole time.**

`krconsole --cmd` sends its string **literally**. `--cmd "version"` puts seven
characters on the wire and no Enter, so the shell echoes them and waits for a
line ending that never arrives. Every reading that evening was exactly the
command's own length coming back:

| sent | bytes returned | len |
|---|---|---|
| `version` | 7 | 7 |
| `good` | 4 | 4 |
| `jr tail 14` | 10 | 10 |
| `kstage status` | 13 | 13 |

Read as host local echo, that is indistinguishable from a device that has gone
silent — and it produced an entire evening of TX-wedge diagnosis, a 150-second
gapless boot capture, three power cycles and a published finding, on a handset
that would have answered any one of those commands had it been sent an Enter.

The working form, which `tools/begonia-cycle.sh` has always used, is
`--cmd $'\025\rversion\r'`. **krconsole now refuses a `--cmd` carrying no CR
or LF** and prints that form, because this is the second invocation trap in the
same tool — the first was a device path in the SECONDS slot, and it cost a day.

### What was actually happening

The handset was booting the flashed kernel, which then handed the boot to the
promoted known-good slot, every time. That is the two loading screens the owner
saw and the two USB enumerations nine seconds apart in the host log: a `kexec`
re-enumerates. Nothing was wedged. See the fallback chapter and
docs/KSTAGE.md.

### What survives from this

Three things, and they are worth separating from the retraction:

1. **The 17,572-byte burst was real**, and it says the TX ring holds output
   while no host is attached and delivers it on DTR. That is a fact about the
   driver and it is useful.
2. **The TX wedge diagnosed earlier** — `txbusy` stuck with the queue ACTIVE, a
   30x diagnostic separation, reproduced with the `usbwedge` injector — is a
   separate and real phenomenon. Nothing here bears on it.
3. **When a probe returns exactly `len(command)` bytes, suspect the tool.** A
   handset that is dead and a handset that was never asked look identical from
   the host, and only one of them is worth an evening.


## A running program is visible (2026-11-16)

Branch `phone-observe`. Until this change, a program started with `runup` was
silent until it ended: its output sat in the USB ring, and nothing showed
whether it was still working, spinning, or whether the kernel had hung. Two
things change.

**F1: output reaches the host while the program prints.** The end of every
service call pushes the console ring towards the host. The push is bounded at
200,000 consecutive mtu3 calls with nothing delivered (`BEG_TX_PUSH_CALLS`,
which equals `MTU3_TXSTUCK_KICK * 4`; never move one without the other). After
a give-up the push has its own latch, and while it is latched a push makes one
call. With no host attached (DTR clear) a push costs nothing.

**F2: a liveness line every 10 s while a program runs:**

    [run upload] 120 s  svcs 1154  last svc 0.1 s ago  arena peak 61 MiB

| field | meaning |
|---|---|
| `[run upload]` | the program's name: `upload` for `runup`, `krc` and `kr` for theirs, and for `run <path>` or a bare `/bin` word the basename of what was typed (`run /bin/answer` shows `[run answer]`; at most 56 bytes) |
| `120 s` | whole seconds since launch, from CNTVCT (not ticks, which undercount across masked spans) |
| `svcs 1154` | service calls the program has made since launch. Rising means it is talking to the kernel. |
| `last svc 0.1 s ago` | time since `svcs` last changed, in tenths of a second. Growing towards 30 s means the overrun kill is coming (exit 57344). |
| `arena peak 61 MiB` | the arena's high-water mark for this run, floor(bytes / 2^20) |

- **Why the label is "arena peak".** The figure is a high-water mark that is
  refreshed after every successful allocation, not current use. A bare
  "arena" would claim it is current use, and after frees it is not.
- **It became per run on 2026-11-16.** Before, `arena_peak_reset()` was never
  called and the figure was a boot-wide high-water mark. Now each launch resets
  it and counts the program image. The `arena peak` line of the run report
  (after `exit`) is per run as well. A figure quoted from before this date,
  such as the preflight spec's 47,001,968 B, was boot-wide.
- **Silence means a hung kernel.** On a local run the line comes from the
  timer interrupt, on ticks that interrupted program code, so a program that
  spins with no service calls still gets its lines (with `last svc` growing).
  No line at all for more than ~10 s means the kernel itself is stuck. The
  watchdog is off during a local run, so that costs holding power.
- **Remote runs (`runon 600`).** The program's core never prints. The boot core
  prints the same line from `beg_run_remote`'s loop, outside interrupt context,
  beside the USB pump. The watchdog stays armed there.
- **The line starts on a fresh line.** If a program was interrupted between two
  writes of one line, a CR LF goes out first, so the liveness line never splices
  into program output.
- **Its push is one bound.** From the interrupt, the push uses a mover that never
  reports a delivery, so it is at most 200,000 mtu3 calls (about 1 ms with a
  healthy host, which needs one packet for one line). It shares the latch with
  the per-service push.
- **So is the whole handler.** The line itself goes through the console's
  ordinary drain, which can also spin to 200,000 calls. Both cannot happen in
  one interrupt: the last push either emptied the ring (then a ~130-byte line
  cannot reach the drain's three-quarter mark) or gave up (then the interrupt's
  push is latched, one call). The worst case is one bound, about 200,130 mtu3
  calls, once per give-up. USER STOP 4 exercises it with a host that is
  attached and not reading.
- **A run started from the panel is not measured.** When `runup` is typed on the
  on-screen keyboard, the line renders on the glass from the interrupt. That
  work is bounded (fixed loops over the text grid, no waits), but its cost in
  the handler has not been measured on hardware.

**Loss accounting.** Against a host that holds the port open and does not read,
the ring overwrites its oldest bytes. What was lost is the `txdrop` delta plus
the `cfgdrop` delta (`ub`: a packet in flight when the host re-enumerates, at
most one per re-configuration), plus up to **512 B per TX re-init** (`reinit` in
`ub`, tx-wedge): the re-init resets EP2-IN's data toggle, and after traffic has
flowed a host expecting DATA1 ACKs the DATA0 packet and discards it as a retry
while the phone counts it delivered. So loss <= txdrop + cfgdrop + 512 x reinit.
In the post-swap wedge no packet has gone out yet, the
host expects DATA0, and nothing is lost. mtu3's queue restart loses nothing: it re-offers
the packet it found in flight (`core/txreplay.kr`, counted as `replay` in `ub`).
**At most one packet (512 B) may be duplicated per restart.** Exactly-once is not
established for this hardware: the restart does not flush the EP2-IN FIFO, so a
packet the engine had already loaded can go out twice, as can one the host
completes in the restart's own window. Before 76b2e73 the restart abandoned the
packet, and against a host holding the port unread the main loop restarts every
200,000 passes, so the whole 16 KiB ring -- the newest output, a run's `exit` and
`elapsed ms` included -- drained into uncounted loss (USER STOP 5 step 2 below;
re-measured on 2c25d65: the tail survives, and 250 re-offers produced no duplicate).
`replayrun` and `replaymax` count re-offers since the last completion: a run
that keeps climbing while `tp` stands still on a host that IS reading would be a
packet-specific wedge. `tx drains abandoned` (the `usb` command) counts the
drain's give-ups plus the push's.

**What the boot health check can and cannot judge about a stalled console**
(tx-replay re-review C-1, 2026-12-07). Its `usb` check fails a boot -- a BAD
verdict, which resets a jumped kernel -- only for a
console that **answers nothing**: the TX queue has collected nothing for two
full restart cycles and a grace for the second (`nocomp` past 450,000 passes, counted only while
a host has the port open, so the stall is measured from its attach) while the host
has taken **under 2,048 bytes since it last opened the port** (`attbytes` in
`ub`). A host that is reading cannot stall before it has taken ~3,968 bytes
(Linux n_tty throttles only when its per-open buffer is nearly full), so below
the floor the engine is at fault. Above it, a stall looks exactly like a desktop
process holding /dev/apexrift open and not reading -- a reader stopped by job
control, a paused `cat | less`, a stopped krconsole -- and the check says
**UNKNOWN**, journalled once as `usb: cannot judge a stall; B=... nocomp=...`.
Nothing acts on UNKNOWN. A wedge that strikes after the host has taken 2 KB is
therefore reported, not acted on; that is the price of never resetting a good
kernel because of a host's comings and goings. **One known exception:** a
process that drops and raises DTR without closing the port (TIOCMBIC/TIOCMBIS,
`stty -F ... 0` and back, a terminal program's hang-up, a board-reset tool aimed
at the wrong port) while another process holds it open and unread restarts the
byte count against a host that is still throttled, and that stall reads as a
wedge (FAIL). It is improbable and the device cannot tell it apart.

**Everything above is counted in stuck service calls, so it depends on the
call rate.** The counts are `mtu3_bulk_service` calls that find the TX
descriptor still hardware-owned -- not main-loop passes. The main loop calls it
through `mtu3_bulk_drain(64)`: once per pass, plus up to 63 more while the CDC
ring still holds bytes. Measured after the 972a838 swaps (`diag`): **main loop
10,436 Hz** (782,746 loops). So:

| state of the stall | stuck calls/s | RESUME (50,000) | restart (200,000) | verdict (450,000) |
|---|---|---|---|---|
| bytes still queued behind the stuck packet (a boot log, a reply) | ~668,000 (64 x 10,436) | 0.075 s | **0.30 s** | 0.67 s |
| only the stuck packet, ring empty | ~10,400 (1 x 10,436) | 4.8 s | **19 s** | 43 s |

These are idle-loop figures; a busy command lowers the loop rate. **A host must
keep the port open at least that long for the recovery to act.** With bytes
queued -- the post-swap case, where the boot log and every `version` reply are
waiting -- begonia-swap.sh's ~4 s windows clear the restart and the verdict by
an order of magnitude. A wedge on the very last packet with nothing behind it
needs a 19 s window before the restart fires and 43 s before the verdict; the
boot health check (judged 15-20 s) reads such a boot PASS, as it did before
this branch. The swap BAD boot's stuckmax (35.5 M) fits the queued rate: about
53 s at 668,000/s. `ub` prints `passes` (service calls) beside `ticks`
(100 Hz), and the kind-12 witness records both (indices 14, 15), so the rate is
readable after any boot. The witness also records EP2-IN's live control/status
(index 13, `ep2csr` in `ub`), so a BAD boot after a restart can tell a halted or
stalling endpoint -- which neither RESUME nor the restart clears -- from a stuck
queue.

**Queued: the health deadlines are shorter than the boot's own blocking work** (found 2026-12-14). They count
from the start of the shell: `rate` 12 s, `usb` 20 s, and `usb` gives up at 19 s when no host has the port open.
But the boot then joins the WiFi, and the first `hl_poll` comes only 37 to 39 s after that start (+3700 to +3950 ticks
in the logs). All those times have passed by then, so `usb` is decided by that one look: port open = it
can pass; port not open = **UNKNOWN for the whole boot**. Opening the port later changes nothing.

- A healthy boot with nobody on the port is therefore always UNKNOWN. For a kernel swapped in from
  `staged.img` that means no promotion, however long it runs. (A flashed kernel never promotes itself anyway.)
- UNKNOWN is not a failure: nothing resets, and it clears the count of failed boots.
- Until it is fixed, whoever wants a verdict must hold the port open over that moment: one session from before
  the join until 75 s after the jump, or, on a normal boot, 75 s after the port appears. Short polls make it a race: one swap of a good kernel read UNKNOWN that way.

To decide when it is taken up: count the deadlines from the first poll after the blocking work, or let `usb` stay
undecided until a host has opened the port. Neither may turn a wedge into anything but BAD.

**The 972a838 swaps (2026-12-07): 3 of 3 clean, no wedge struck.** Swap 1
(`begonia-swap.sh --no-build`, 2c25d65 -> 972a838, boot 705 -> 706) and swaps 2
and 3 (fresh-stamped builds; boots 707, 708) all SWAPPED; last verdict GOOD, usb
PASS at +40.03 s. `ub` after swap 3: rekick 0, restart 0, replay 0, nocomp 0,
atrun 0, attbytes 10, stuckmax 3,425,207. The new recovery path has therefore
not yet been exercised by a real wedge on hardware (about 1 swap in 5 wedged
historically).

**The swap that judged itself BAD (2026-12-07, image 2c25d65).** A swap with
`tools/begonia-swap.sh` booted the new kernel to `KX SHELL`, which then failed
its usb check and reset into the flashed kernel (`previous boot verdict BAD codes
0x00000001`). Its kind-12 witness says what happened: **`txpkts 0`, `txbytes
0`** -- the TX engine completed not one packet in that whole boot, while the swap
opened the port and asked for `version` every ~2 s and got nothing -- and
**`rekick 0`, `restart 0`** with `stuckmax` ~35 M. So it was a genuine
"answers nothing" (the known intermittent post-swap TX wedge), and the check
called it by its own rule. What was wrong is that **the recovery never ran**:
it was timed by `stuckrun`, which counts from the moment a packet is armed
whether or not a host is attached, and it fired on equality at 50,000 and
200,000. The boot log's first packet was armed before any host opened the port,
so by the time one did, the run was far past both and RESUME and the restart
could never fire. The same image staged by hand with nobody touching the port
for 45 s booted normally (its first packet went out when a host finally
opened). Since that day the recovery is timed by a run that counts only while
a host has the port open, zeroed while it has not, and restarted by each
restart (`atrun` in `ub`; `core/txwedge.kr`): a packet stuck since boot gets
RESUME 50,000 and a restart 200,000 attached passes after each open. A wedge the
restart cures is now cured before the check can judge it; one it does not cure
is still judged a wedge.

**Known limit: a host that opens the port during a local run never attaches.**
EP0 is serviced only by the main loop, so DTR stays clear for the rest of that
run and every push is skipped. Open the port before `runup`. Servicing EP0 from
the push is deliberately not done (plan "Later", F4).

### Measured on the handset (2026-12-07, kernel 20261207-061956-6f0fb90)

The old kernel (20261207-054638-1284c01) was the negative control. The little
cluster ran at **1085 MHz** (`vproc`, "cluster PLL now"), and every figure below
is at that clock.

| | old kernel | this branch |
|---|---|---|
| `running...` after the command | at the end, with every line (burst within 0.05 s) | **0.13 s** |
| `tick` cadence | all lines at once after 10 s | **1.00 s** gaps, 7 of 7 |
| liveness line | none | at 10 s and 20 s; local busy `svcs` 745 -> 1485, quiet `svcs` 82 = 82 with `last svc` 10.0 s apart; remote (core 600) `svcs` 1523 -> 3041 |
| overrun kill (`spin`) | -- | lines at 10/20 s, `exit 57344` at 30.0 s, phone answers |
| flood 1024 to a reading host | elapsed **13 ms** | elapsed **78 ms** (+65 ms); txdrop +0, abandoned +0 |
| truncated image (2,000,000 of 13,510,212 B) | `looks loadable` | refused, error 484, on `kexec`, `kexec go` and `kstage`; `staged.img` unchanged |
| flood 1024 to a host holding the port unread 60 s (STOP 5 step 2) | the tail lost: ~18 KB dropped by 35 restarts, uncounted | **2c25d65:** capture 21,660 B = the flood's head + its last 16 KiB ending `exit 0`, `elapsed ms 240`; txdrop +44,247 (predicted ~44,700); restart +250 == replay +250; **no repeat** (332 whole lines strictly increasing, so no duplicate across 250 re-offers) |
| `quiet 25` against a host already throttled (STOP 4 step 6, corrected) | not produced | **2c25d65:** `exit 0`, `elapsed ms 26,359` (one bound, then latched); txdrop +0; abandoned +1; restart +44 == replay +44 |

**A host holding the port and not reading (STOP 5 step 2) found a defect.**
`runup flood 1024` against an fd held open and unread for 60 s and for 120 s gave
identical counters both times:
- txdrop +43,543;
- restart +35;
- txstuck +7,000,007 (35 x 200,000);
- tx drains abandoned +2.

Of the flood's ~66,751 bytes, about 5.2 KB reached the host (its tty buffer,
then cdc_acm throttled). The other ~18 KB, 35 restarts of ~512 B each, were lost
uncounted. That emptied the ring, so the run's tail could never arrive. The phone
answered within seconds; nothing hung. Commit 76b2e73 makes the restart re-offer
its packet, and the re-run on 2c25d65 (boot 705) passed on every criterion: the
capture held the flood's head and its last 16 KiB ending `exit 0` and `elapsed
ms 240`, txdrop +44,247 against a predicted ~44,700, restart +250 == replay
+250, and its 332 whole numbered lines never repeated -- no FIFO duplicate
across 250 re-offers.

**That run's own capture came back empty, and not because of the phone.** The
capture's reader was stopped by job control. The shell that ran it was a session
leader with no controlling terminal, so `exec 3<` on the port made ttyACM0 its
controlling terminal, and `timeout` runs `cat` in a background process group,
which gets SIGTTIN on its first read and stops. Use `timeout --foreground` (or
open the port with O_NOCTTY) in any such capture.

**STOP 4 step 6 (a non-reading host during `quiet 25`) was not produced in the
first session**: `quiet 25` prints far less than the host buffers, and `kc`
exiting closes the port. The corrected step (ledger `user-stops-analysis.md`
section 2) fills the host buffer with five `diag` outputs first; on 2c25d65 it
produced the condition and passed: elapsed 26,359 ms (within 1,000 of 26,000),
txdrop +0, abandoned +1, restart +44 == replay +44.

**A host that closes the port mid-run (kc exiting at 3 s, `tick 20`)** cost
nothing: the phone answered, restart +0. **The cable pulled at ~20 s and
re-plugged by ~45 s** (`tick 60`): `/dev/apexrift` came back, `version` answered,
same boot.

## Running programs from the volume: `run`, `/bin`, `save`, `cd`, `pwd`, `mkdir`, `rmdir` (2026-12-06)

Branch `phone-run`. Until this change a program reached the phone only as a
blob: `krc` and `kr` (baked into the image) or `runup` (the upload buffer), each
copied to a fixed name in the root first. Now a program that is a file on the
volume runs where it is, the shell has a working directory, and an upload can
be kept as a file.

**On a normal boot these commands write the phone's PERSISTENT storage.** The
volume is the UFS `userdata` window, mounted read-write by `beg_journal_volume`
on every boot ("journal: ... on `userdata`, write latch open"). `save`, `put`,
`rm`, `mkdir`, `rmdir` and `krc -o` change files that survive a power cycle.
The RAM disk (7 MiB, blank every boot) is only the fallback when there is no
UFS backend, no ArFS on `userdata`, or the journal cannot start. `ufs mount`
without `rw` makes the volume read-only, and every write then refuses with
**254**.

### The commands

| command | what it does | resolves against |
|---|---|---|
| `run <path> [args]` | loads the ARX file **in place** and runs it through the same launch as `krc`/`kr`/`runup` (so `runon`, the liveness line and the run report apply) | the session's directory |
| `<word> [args]` | when no built-in has that name, runs `/bin/<word>` if it exists; otherwise `unknown:` as before | the root, never the directory |
| `cd [path]` | changes this session's directory; `..` and absolute paths work; `cd` alone is a no-op, as on x86_64; a file is **145**, a missing path ArFS's own code, and the directory is unchanged on any failure | the session's directory |
| `pwd` | prints the directory, computed fresh by walking `..` (at most 32 levels; a partial walk is **142** or **143**, and no path is printed) | |
| `mkdir <path>` | makes a directory; an existing name is **64** | the session's directory |
| `rmdir <path>` | removes an empty directory that no session stands in (below) | the session's directory |
| `save <path>` | writes the uploaded file to a NEW file (below) | the session's directory |
| `ls`, `cat`, `sum`, `rm`, `put`, `insmod` | as before, but relative to the session's directory; `rm` takes any path (it still cannot remove a directory: **93**) | the session's directory |

The machine's own files stay in the root whatever the directory is: the
journal, `wifi save`, the ARSH keys and allow-list, the report's config,
`kstage*`, `good`, `badlst`, `src`, and the `fstest`/`errtest` volumes. A record
that moved with the operator's `cd` would be lost. `vendor ls/stat` (the ext4
vendor partition) and `netload`'s HTTP path are not volume paths and are
unchanged.

**Nothing mounted.** Every command in the table except the bare-word lookup
refuses with **141** ("<cmd>: nothing is mounted"). The lookup skips the search
instead, so a typo still reads as `unknown:`, not as a storage problem.

### `/bin` and bare words

- **Built-ins always win.** Bare `krc` and `kr` are still the compilers baked
  into this image. A `/bin/krc` on the volume runs as `run /bin/krc`. The
  operator who types `krc` must not silently get a different compiler because a
  file appeared.
- **Nothing is appended.** `/bin/hello` is invoked as `hello`; there is no
  `.arx` rule, exactly as on x86_64, so one word names one file on both
  machines. A file `/bin/hello.arx` runs as the bare word `hello.arx` (or
  `run /bin/hello.arx`); typing `hello` does not find it.
- **A word containing `/` is never looked up**, and neither are `.` and `..`.
  `./x` typed bare is `unknown:`; paths go through `run`.
- **Nothing creates `/bin`.** `mkdir /bin` once (it persists on `userdata`).
  Then either `upload` + `save /bin/<name>`, or `krc ... -o /bin/<name>`.
- **Errors are the loader's:** a directory is **93**, a file that is not an
  ARX is its own code (`E_ARX_MAGIC`, or `E_ARX_TOO_SMALL` under 64 bytes),
  and a **module** (`.arxm`) is refused with **283**, for `run` and the lookup
  alike. Modules go through `insmod`. A file larger than the kernel heap can
  hold is refused with **506** (it used to be read into address 0).

### What a program sees

- `argv[0]` is the basename of what was typed (`run /bin/answer` and bare
  `answer` both give `answer`), as on x86_64.
- The command line is the rest of the line, **quotes included**; the program
  splits on spaces (docs/SHELL.md). There is no redirection on the phone, so
  `run x > f` passes `>` and `f` to the program.
- **A program's own file calls resolve from the root**, not from the shell's
  directory, on both machines. `cd /src` then `krc x.kr -o x.arx` opens `/x.kr`.
- **Over ARSH the whole command line is capped at 255 bytes.** A longer
  `run <path> <args>` loses its tail silently and the program sees fewer
  arguments. This is ARSH's buffer, it applies to every command sent that way,
  and widening it is protocol work.

### `run` makes no copy; the four staged names do

`run` never creates or deletes a file. It reads the ARX into a kernel buffer
and loads it, so it can be repeated for as long as the file exists, and
`run /upload.arx` does not delete what it runs. The blob launchers still stage
a copy in the root first, and on a normal boot that root is **persistent**:

| launcher | staged as |
|---|---|
| `krc` | `/krc.arx` |
| `kr` | `/kr.arx` |
| `runup` | `/upload.arx` |
| `bat load` | `/batload.arx` |

So `runup` followed later by `run /upload.arx` re-runs it without a new upload.
The reverse is the hazard: **a file of yours with one of those four names in the
root is overwritten by the next launch of that blob.** Keep programs in `/bin`
or another directory.

### The arena and the upload buffer are the same memory (limit A)

| | `runup` | `run` |
|---|---|---|
| source of the program | the upload buffer | the volume, read into the kernel heap |
| needs a fresh `upload` before each run | yes | no |
| overwrites the upload buffer | yes | **yes**: the program's stack, image and heap live in the arena (0x50000000, 256 MiB), and the upload buffer is its first 32 MiB |

**The kernel enforces the ordering.** Every launch (`krc`, `kr`, `runup`, `run`,
a bare `/bin` word, `bat load`, `spin`) first claims the arena: it zeroes the
upload length and clears the `kstage load` record, and it rebuilds the arena's
free list and forgets the kernel's arena-held objects (the command line, the
program name, the EL0 exit thunk, the last image), because an upload may have
overwritten all of them. After any program has run:

- `save`, `runup` and `kstage` say "nothing uploaded" (`save`'s is **418**);
  `kexec go` refuses at "nothing uploaded" too;
- so the order is: **`upload` → `save` / `kstage load` → only then run**, and
  `kstage load` must come after the last program run and before `kexec go`.

`runup` always needed a fresh upload; it used to re-run a small image by luck,
and now it says so.

### `save <path>`

Writes the upload payload (whatever `upload`, an ARSH PUT, `netload` or
`kstage load` left in the buffer) to a new file. In order, it refuses:

| check | refusal |
|---|---|
| nothing mounted | 141 |
| no argument | `usage: save <path> (E140)` |
| nothing uploaded, or a program has run since | **418** "save: nothing uploaded (a program run since clears it)" |
| the UFS volume is read-only | **254** "the volume is read-only (ufs mount rw)", before anything is created |
| the session's directory went stale | 507 |
| the name exists (file **or** directory) | **64** "exists -- rm it first" |
| a missing or non-directory parent, an over-long name, a device error | ArFS's own code |

- **It never overwrites.** ArFS has no rename, so a replace would be
  unlink-then-write, and a failure in between would leave neither the old
  program nor the new one; on `userdata` the old one may be the only copy. To
  replace: `rm /bin/hello`, then `save /bin/hello`.
- **A failed write leaves nothing behind.** It writes in 64 KiB chunks with a
  watchdog pet every 1 MiB, removes the partial file on a short write, and
  reports the write's code. If even that removal fails it says "a partial file
  remains: rm <path>".
- **Then it flushes** (a failed flush is **14**) and only then prints `saved
  bytes N`, `fnv1a <hex>` (as `upload` prints it) and `fnv1a (as sum)
  <decimal>` (as `sum` prints it), so either command can be compared directly.

The flow this exists for: `upload` the program, `save /bin/hello`, then `hello`.

### The working directory is per session

There are three directories, one per session: **the panel** (the glass), **the
cable**, and **one "other" slot** for everything with no session entered: ARSH,
the diagnostic report and the boot WiFi join. Someone at the glass typing
`cd /tmp` does not change which file the cable's `rm x` deletes.

- ARSH takes one command per connection, so its directory persists across
  connections: `arsh <phone> cd /bin` then `arsh <phone> ls` lists `/bin`.
- The report and the boot join run fixed command lists that take no paths and
  contain no `cd`. A `wifi auto` typed on the cable or the glass runs its steps
  in that session's directory, which is harmless for the same reason.
- The prompt stays `apex > ` (x86_64's does not show the directory either).

**A directory on a volume that has since changed is refused once: 507.** A
directory is an inode number, which means something only on the volume it was
taken on. `ufs mount`/`umount`/`mkfs`/`rescue`, `kstage` falling back to the RAM disk,
and `fstest`/`errtest` all change the volume underneath. ArFS keeps a mount
generation, bumped the moment a mount, a format or a rescue begins. A session whose
directory was taken under an older generation gets "your directory was on a
volume that has since changed; it is / now" (**507**), its directory is reset to
`/`, and **the command is not run**: `rm notes.txt` typed in `/work` after a
remount would otherwise delete `/notes.txt`. The next command works from `/`. A
session already at `/` never sees it. A remount of the *same* volume also
bumps the generation, which costs one refusal; a normal boot's `kstage` reuses
the boot's mount and does not.

### `rmdir <path>`

Refuses, in this order (each refusal but the usage line reads `rmdir: <message>, error N`):

| what | code | message |
|---|---|---|
| nothing mounted | **141** | "nothing is mounted" |
| no argument | **140** | `usage: rmdir <path> (E140)` |
| this session's directory went stale | **507** | "your directory was on a volume that has since changed; it is / now" |
| the path does not exist | **60** (or ArFS's own code for another resolve failure) | "cannot remove it" |
| `/`, however it is spelled | **91** | "cannot remove it" |
| the walk up from another session's directory did not reach `/` | **90** (or ArFS's own code for a read that failed) | "cannot remove it" |
| another session's directory, or an ancestor of one | **508** | "in use by the panel session" / "the cable session" / "the ARSH session" (`cd` out **there**) |
| the last component is `.` or `..` | **87** / **88** | "cannot remove it" (name the directory itself) |
| not a directory | **145** | "cannot remove it" |
| not empty | **92** | "cannot remove it" |
| the walk up from this session's own directory did not reach `/` | **90** (or ArFS's own code, as above) | "cannot remove it" |
| this session's own directory or an ancestor | **91** | "cannot remove it" (`cd` out here) |

So `rmdir .` is 87 and not 91, unless `.` is `/` (91) or another session stands
in it (508). 90 means ArFS could not prove the directory is safe to remove, so
it refuses; it should not happen on a sound volume.

A non-empty directory that is also another session's reports 508: either is
true, and the one naming the other session is the more useful. `rmdir /` is 91
here and `E_LEAF_EMPTY` on x86_64, which is a recorded difference: the phone's
answer names the reason. A successful `rmdir` flushes, and a failed flush is
**14**.

### Usage errors raise 140

Every usage line on the phone goes through one helper, as on x86_64: it prints
`usage: <syntax> (E140)`, raises 140, and journals it under the command's
name. Each line states the command's real current syntax; the audit corrected
14 that stated the wrong one. Ten subcommands used to swallow their usage line
when typed bare (`btif raw`, `cmdc`, `cmd`, `wcmd`, `stp2`; `net txserve`,
`txsend`, `sink`, `arsh`, `resolve`); bare, each now prints its own, before any
other check (so `net txsend` no longer says "not an address", and `net arsh` no
longer says "the carrier is not up"). With arguments they run exactly as
before. btif's byte commands also refuse, with the same usage line and before
anything is sent, a token that is not one hex byte (`0g`, `1ff`, `-1`; it used
to send `0g` as 00) and a token past the 24-byte (`wcmd`, `stp2`: 64) cap,
which used to be dropped silently. Two status queries, `bl` and bare
`cpufreq`, still print their syntax as an indented hint after succeeding and do
not raise 140, because nothing failed.

### Other user-visible changes in this branch

- **`put <path> <text>` skips every space after the path**, like x86_64's
  `write`: `put f   x` writes `x` where it used to write `  x`. Quote to keep
  leading spaces: `put f "  x"`. The path is no longer cut at 95 bytes (the tail
  used to become the file's content); an over-long path is ArFS's 84/85.
- **With nothing mounted**, `ls`, `cat`, `sum`, `rm`, `put` and `insmod` (and
  the new commands) refuse with **141**, not their old lines. A failed resolve
  prints ArFS's own code ("<cmd>: cannot open it, error N", journalled), not
  "no such file".
- **`put`, `rm`, `mkdir` and `rmdir` report a failed flush as 14** before any
  success line, theirs or one ArFS made during the command. `rm` did not check
  its flush before.

### Deliberate absences

x86_64 commands the phone still does not have, so nobody reads them as an
oversight:

- **`rm -r`.** A recursive delete on the persistent volume, with three
  sessions' directories in play, would need `rmdir`'s any-session check at
  every node. `rmdir` is what was asked for.
- **`write` / `append`.** `put` is the phone's one-line `write`; there is no
  `append`.
- **`touch` (the file command).** On the phone `touch` is the touchscreen
  diagnostic, and the name is taken.

### Handset results

Recorded here when the USER STOPs are run.

## The post-swap wedge is wider than the USB queue (2026-12-13)

**What is shown.** A kernel that wedges after a swap (`KX SHELL` then `KX BADU`,
`txpkts 0`) also came up without its storage:

- **No log file.** Boot sequence and log number move together on clean boots
  (728/107, 729/108, 731/109, ... 734/112). The wedged boots 703 and 730 are
  missing from the numbering: 702/89 then 704/90, and 729/108 then 731/109. `jr_start`
  writes the counter before anything else and `fs_write` ends in SYNCHRONIZE CACHE, so
  a started journal would have moved it.
- **No journal error either** (no kind 11 in the record), so `jr_start` was never called.
- **The byte count says which refusal.** The witness gives 2,057 bytes queued plus 512
  in flight, 2,569. A clean boot log of that age is 2,483. Replacing its journal line
  with `journal: no UFS block backend -- RAM only` and adding the two BAD lines gives
  2,569. "no ArFS" gives 2,570, an opened log file 2,588. All nine `txpkts 0` witnesses
  in the console logs from September to 2026-12-08 have the same count.
- **On one boot receive looked dead too.** Closing the port waits up to 30 s for bytes the
  phone has not taken. An 8 s open of the unopened boot (NC1, 2026-12-08), 70 s after the
  jump, came back about 29 s late; healthy boots answer at once by then. That is one boot.
  A held port early in a boot means nothing: healthy swaps hold it 10-15 s as well. Fields
  39 and 40 below are the real test.

EP0, which the CPU moves by hand, kept answering. The USB queue and the UFS controller
both fetch descriptors by DMA from the window at `0x42E00000`, and UFS is tried before the
bulk endpoints are first set up, so a stuck USB queue is not what takes UFS down.

**The cause is upstream of both engines**: the CPU's writes to the window stay in its cache.
"The page rule" below has the mechanism and says how much of it is shown.

**The idle ladder (RESUME, then the TX re-init) is diagnostics only.** It has never been
seen to revive a wedged phone, NC1 stayed mute with it in the image, and against this cause
it cannot work: it re-writes the same descriptors through the same cache. It stays for now
because fields 22-33 say whether it ran. Whether to remove it is decided after the fix is
proven on the phone.

**What a padded layout reproduces.** A pad of 431 statements in `std/font.kr` on this
branch puts only about the first 16 KB of `mtu3.kr` where pad 474 had it on 063b157, the
image that wedged once in three swaps. After that the code drifts: the bulk service, the
main loop, the UFS driver and the data are all at other addresses. So the 1-in-3 rate need
not carry over, and ten clean swaps at pad 431 mean "not reproduced", nothing more.

**That is what happened (2026-12-13).** 930330f at pad 431 swapped cleanly ten times out
of ten, boot seq 732 to 741. The wedge did not occur, so the ladder never ran: every
`idleseen`, `idlekick`, `reinit`, `rekick`, `restart` and `stopfail` was 0. The run says
nothing about whether the ladder helps. It does give the healthy values below, which were
the same on all ten boots, each with the port open and its storage up.

**What the witness now records** (kind 12, index in the top byte), on a BAD verdict (tag
`KX BADU`) and, for a jumped kernel only, on UNKNOWN (tag `KX UNKU`). `KX UNKU` means the
usb check could not decide: nobody opened the port, or a host held it open without
reading. `ub` prints 34-36 as `volstate`, `ufsstate` and `dmawindow`, and 39-40 as `rp`
and `rb`. **`rec tail` and the swap log print the index in hex**, so 34 is the line whose
arg starts with `22`:

| index | in the log | value | healthy (measured, 10 boots) |
|---|---|---|---|
| 34 | `22` | volume mount failed << 32, then the error code: 339 = the timer is stuck, 337 = the log file would not open, anything else is the UFS or ArFS refusal | `00000000` |
| 35 | `23` | UFS OCS << 40, response type << 32, doorbell (decoded below). Response `21` is the device's normal answer to a command | `21_00000000`, printed `2100000000` |
| 36 | `24` | PAR_EL1.F << 40, MAIR attribute << 32, L2 descriptor. `ff` as the attribute = the CPU caches the window. A healthy value settles nothing: it is only the CPU's view, read about 20 s later | `4_42e00409`, printed `442e00409` |
| 37 | `25` | boot sequence | this boot's |
| 38 | `26` | build id hash, low 56 bits | this build's |
| 39 | `27` | packets received on the bulk OUT queue | 69-91, after about 45 s of console use |
| 40 | `28` | bytes received on it | 70-91, likewise |
| 41 | `29` | who entered this kernel << 48 (1 our trampoline, 2 LK, 3 neither, 4 a kernel still running), then the CNTVCT ticks spent dropping stale lines (13 = 1 us) | not measured yet |

Above 0 in 39 or 40 disproves a USB engine that never reached memory. Zero proves nothing
on a boot nobody opened.

Index 35, decoded:

| OCS | doorbell | meaning |
|---|---|---|
| `0` | 0 | the last command completed |
| `1`-`8` | 0 | the controller did write its status to memory, and it is an error: against "DMA is blocked" |
| `f` | 0 | the command completed but its status never reached memory (`f` is what the driver writes first): the strongest sign of blocked or lost DMA |
| `f` | 1 | a command was issued and never completed: fits a DMA fault |
| `ff` | 0 | no command was ever issued: the link or controller was down before any DMA, **or** UFS was never tried (index 34 says 339, the stuck timer) |

Read `ub` before typing any `ufs` command: a mount by hand overwrites index 35, and one that
succeeds with `rw` clears 34.

Read 37 and 38 before believing the rest. After the battery ran flat in December 2026 the record
came back holding boot 730's entries and counting from there; nothing in this tree writes
an old copy back, and it is unexplained.

**A jumped kernel nobody reads can strand the phone.** With no host, or one that never
reads, the usb check resolves UNKNOWN about 20 s after the shell and is never asked
again. UNKNOWN does not reset, and it clears the boot-attempt counter. If the console is
dead, only the power button or a command typed on the panel's own keyboard gets the phone
back.

**A formatted volume is not a mounted one.** `ufs mkfs` by itself does not clear the failed-mount
code of this boot, so `kexec go unstaged` stays allowed until `ufs mount rw` succeeds.

## The page rule: which jumps fail, and why (2026-12-14)

A kernel jumped from the running one fails when the running kernel's L2 page table lies on
the wrong page. Both addresses can be read before anything is sent.

| | condition | what is seen |
|---|---|---|
| **mute** | new L1 table page = old L2 page (old L1 + `0x1000`) | `KX SHELL`, then `KX BADU`: no USB data, no storage |
| **hang** | the new kernel's vector statics (`a64_vec_installed`) lie on the old L2 page | the log stops after `KX ROK` |

All 43 jumps logged from 2026-12-07 to 2026-12-14 were checked against rebuilt images. 12 met the first
condition and 2 the second. Those 14 failed and the other 29 did not.

**Reading the addresses.** `mmu` prints `l1 table` for the running kernel. For an image:

    "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe tools/tablepages.kr -o /tmp/tp
    /tmp/tp build-phone/Image [<the running kernel's l1 table>]

It prints `l1`, `vectors` and `drops-stale-lines` (1 = the image has the fix), and exits 3
when the pair is a bad one. `tools/begonia-swap.sh` does this by itself.

**The mechanism.** The trampoline cleans and invalidates memory with the MMU on. Its own
table walks use the old L2 table, so that page is back in the cache when it finishes. It
then switches the caches off and copies the new image; the new kernel fills its tables, also
uncached. All of that reaches DRAM, and the stale lines stay. When the new kernel turns its
MMU on, the stale lines are read instead of DRAM. If they sit on the new L1 table, the new
MMU walks the old table, where the DMA window at `0x42E00000` is ordinary cached memory: the
CPU's descriptors for USB and UFS never reach DRAM.

**The fix.** `beg_adopt_caches()` runs directly before `mmu_activate()` and drops (`dc ivac`)
what was written while the caches were off:

| entered by | how it is told | dropped |
|---|---|---|
| our trampoline | EL1 and SCTLR `0x30D00800` | both tables; `0x40080000`-`0x41000000`; the first 64 KiB of the heap; the handoff log, crumbs, target, verdict, hold and scratch words |
| LK | EL2 and SCTLR `0x30C50830` | the two table pages only: LK may have left good bytes in dirty lines |
| neither | anything else, caches off | as LK, plus error 512 in the record and the journal |
| a kernel still running | MMU or D-cache already on | nothing: those lines are live |

The crash record is never dropped. Nothing writes it before the MMU is on. Two tags mark the
work, `KX INV` and `KX INOK`; `mmu` prints the entry and the time, and the witness has both
in field 41.

**What is shown and what is not.**

- *Shown on the phone:* the rule, on those 43 jumps. One image that differed from a wedging
  one only by dropping the two tables swapped cleanly 3 times out of 3 from the flashed
  kernel, on a jump that had wedged 7 times out of 7. Its sham control, the same
  image dropping two other pages, wedged (boot 764).
- *Shown in the emulator only:* with the old table preloaded into a modelled cache, an image
  without the fix gets a cached DMA window, and stops after `KX ROK` in the hang case. With the
  fix neither happens (`tools/check_adopt.sh`).
- *Not shown:* no jump has used the fix on the phone. It has only run in boots from flash
  (766 to 775), which drop the two tables and nothing else. Nor is it settled which word on the
  page causes the hang. With only the vector statics stale the model also leaves a `KX FAULT`
  tag, which the phone's two logs do not have. The fix drops the whole page either way.

**A kernel with the fix should be safe to jump into from any page.** Until that is measured, and
for every image without it, keep to pairs the rule allows. If a pair is bad, `reboot` first
(that gives the flashed kernel and its page), or move the new image's tables.

## The volume lost its superblock to a test (2026-12-14)

`tools/mutate_ufs_window.sh` and `tools/mutate_blockdev_ufs.sh` were added to a gate that was
meant to stay on the desktop. Both flash the phone, and neither read `APEX_NO_HANDSET`: only
`hardtest.sh` did. Ten flashes ran between 02:28 and 03:07.

Boot 773 carried the mutant that opens the write latch. `ufs mount` then showed that a locked
volume refuses a write by trying one, with a buffer that the failed read just above had zeroed.
The latch was open, so block 0 of the ArFS volume (LBA 1910784) became zeros. The console log has
`writable 1`, `write of block 0 1`, then error 245. Boot 775, with no mutant in it, found no ArFS on `userdata`.

Block 0 holds layout and no file data, so the files were intact, but nothing could reach them
until it was rebuilt, on the same morning (below). Until then the phone had no `/net.cfg`, no staged
image and no journal.

**Do not run `ufs mkfs` on it.** That clears the inode table, and the files are gone.

**What changed.**

- `ufs mount` asks the latch before it tries its write, and the probe holds block 0's own bytes.
- Every script that reaches the phone sources `tools/handset_guard.sh` first. It refuses while
  `APEX_NO_HANDSET` is set. The five that flash also need `APEX_FLASH=1`, and
  `mutate_begonia_journal.sh`, which opens the volume for writing and swaps mutated kernels in,
  needs `APEX_MUTANT=1`. A reboot brings the flashed kernel back, not what the mutant wrote.
  `tools/check_handset_guard.py` fails when a script does not ask.
- **Since 2026-12-28 the guard refuses unless asked** (the user's decision of 2026-12-21,
  "Require a yes"): every one of those scripts needs `APEX_HANDSET=1`, exactly, as well,
  so `APEX_HANDSET=1 tools/begonia-swap.sh`, `APEX_HANDSET=1 APEX_FLASH=1 tools/begonia-cycle.sh`,
  `APEX_HANDSET=1 APEX_MUTANT=1 tools/mutate_begonia_journal.sh`. `APEX_NO_HANDSET` still
  refuses, and wins over the yes. The text scan kept missing routes that carry a script's name
  in a variable or an argument; a refusal at run time does not depend on seeing them.
  `hardtest.sh` without `APEX_HANDSET=1` skips the handset campaigns and counts them; with
  it, it takes the three variables out of its own environment and hands them back only to the
  five campaigns it lists, so nothing else it starts sees the yes. The console tool
  (`tools/krconsole.kr`) asks for itself too: `APEX_HANDSET=1 build-tools/krconsole ...`.
- `ufs rescue` rebuilds the block.

**Everything must be checked before block 0 is written.** `fs_mount` looks at block 0 alone, this
shell had no `fsck` then (2026-12-14; it has one since ArFS integrity stage 1, 2026-12-23), and the next boot mounts, opens the latch and writes at once: the boot
counter, a new log file, sometimes the deletion of the oldest one. It takes blocks the bitmap calls
free. If the bitmap is wrong, that overwrites somebody's file.

**The repair** needs a kernel that has `ufs rescue`. Only step 4 writes.

1. `ufs rescue save` prints every metadata block, then runs the full check. On the desktop
   `tools/rescue_meta.py <capture> <image>` keeps the blocks, judges them again in code of its own, and
   lists the files. File contents are not in it.
2. `ufs rescue` runs the check and mounts the volume **from memory, read only**. Expect version 2, total
   32768 and journal 0. The last counts seen were 18946 free blocks and 170 free inodes (boots 771
   and 772); boot logs written since take a few more.
3. `ls`, then `sum <path>` against copies on the desktop.
4. `ufs rescue write` checks once more, writes block 0, reads it back and mounts, still read only.
5. `reboot`. The next boot mounts the volume and starts its log.

A refusal (513 to 515) writes nothing and prints the reason. `docs/FORMAT.md`, "Rebuilding block
0", says what is checked. `tools/check_fsrescue.sh` proves it on modelled volumes.

**It ran on the phone on 2026-12-14, and the volume is back.** The flashed kernel (20261214-030545) had no
`ufs rescue`, so a kernel that has it (20261214-053903) was swapped in with `kexec go`, boot 776. Every step was as above:

| Step | Result |
|---|---|
| `ufs rescue save`, then `rescue_meta.py` | about 9.5 minutes; 37 metadata blocks, 85 files, 0 warnings. 16 of the 17 entries in `/` as listed before the loss; only `staged.img` differed, from a later swap |
| `ufs rescue` | version 2, total 32768, journal 0, 18946 free blocks, 170 free inodes, 0 leaked. Mounted from memory, read only |
| `sum` of eight files | seven equal their copies on the desktop; `good-b.img` equals its sum from before the loss |
| `ufs rescue write` | the same check again, block 0 written and read back. The eight sums unchanged |
| `reboot` | the flashed kernel, boot 777: volume mounted, log file started, verdict GOOD, WiFi up, the eight sums unchanged |

The save took so long that the swapped kernel passed 600 s of uptime. It could not promote itself:
its verdict was UNKNOWN (see "Queued: the health deadlines"), and its volume was read only.
