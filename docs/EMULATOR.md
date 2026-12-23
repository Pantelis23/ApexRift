# ARVM — the alternative to QEMU

**ARVM** is the name of the thing, chosen 2026-09-25. Two emulators, written in
KernRift, each gated against the QEMU it replaces on transcripts that must agree
**byte for byte**.

| | file | gated in | against |
|---|---|---|---|
| AArch64 | `tools/a64emu.kr` | `test-arm64.sh` | `qemu-system-aarch64`, twelve programs |
| x86_64 | `tools/x86emu.kr` | `test.sh` | `qemu-system-x86_64`, three witnesses **and the real kernel** |

**ARVM NAMES THE PROJECT, NOT THE FILES.** The sources keep the names that say
which architecture they decode, and the emulators keep announcing themselves as
`a64emu:` and `x86emu:` on stderr. That is deliberate and not laziness: those
prefixes are pinned by gate rows and by two mutation campaigns' anchors, and
renaming them would be churn bought with a risk of quietly breaking a row —
paid for nothing, because a message saying which decoder stopped is *more*
useful than one saying which project it belongs to.

**Two files rather than one with two halves.** They share no decoder and almost
no machine model; merging them would produce a name that lies about both. What
they share is the discipline: an unknown instruction **halts and says so**,
device decisions are nameable from outside, and the guest's transcript on stdout
is never contaminated by the emulator's own reporting.

Most of this document is about a64emu, which came first. The x86_64 half is at
the end.

## a64emu

## Why it exists

Bringing up e1000 receive, ARP replies never arrived. The cause was in QEMU, not
ApexRift: `hw/net/e1000.c`'s `set_rx_control()` arms a 1000 ms flush timer on
*every* RCTL write, and `e1000_can_receive()` refuses inbound frames while it is
pending. **Nothing in the guest can observe this** — RDH stays 0, no status bit
moves, no interrupt fires, every register reads back exactly as written, and
even `-trace 'e1000*'` is silent. It was found by fetching QEMU's source and
reading the model.

So: **observability is the point, not performance.** An emulator whose device
decisions can be inspected from outside is worth more here than a fast one.

## What it models

| | |
|---|---|
| CPU | AArch64: EL0/EL1, banked SP and `SP_EL0`, `CurrentEL`, SVC, `eret` with level and DAIF restore, exception vectors by group |
| Atomics | The acquire/release and exclusive family: `LDAR`/`STLR` and their byte and halfword forms, `LDXR`/`LDAXR`/`STXR`/`STLXR` with a one-address exclusive monitor. Ordering is not modelled and does not need to be — one core, one instruction at a time — so **a missing barrier in guest code is invisible here** |
| MMU | Real stage-1 translation, 4 KiB granule, blocks and pages, start level from `TCR.T0SZ`, and TTBR1 for the upper half |
| RAM | 512 MiB at 0x40000000 — **the same as `-m 512`, which is what the gate gives QEMU everywhere**; 1 GiB under `--machine=begonia` |
| UART | PL011 at 0x09000000 |
| GIC | GICv3 distributor at 0x08000000, redistributor at 0x080a0000, including `PIDR2` |
| Timer | The generic timer, with `CNTVCT` advanced by **instructions, not wall clock** |
| Device tree | Built by the emulator from its own constants, at 0x48000000, with `x0` pointing at it — **not** under `--machine=begonia`, whose bootloader passes none |

**Deterministic time is deliberate.** QEMU counts wall-clock time; a64emu
advances `CNTVCT` with instructions. Gate outcomes stop depending on races. It
is also why `a64_timer_witness`'s output carries no counts — a printed tick
count would differ on every run and fail a byte-for-byte comparison while both
sides worked.

**Devices arrive when a test needs one.** An emulator that models what nothing
exercises is a second thing to debug.

## The device tree

The emulator **describes itself**: every value in the tree is built from the
same constants the MMIO decoders use — `EMU_GICD_BASE`, `EMU_GICR_BASE`,
`EMU_RAM_BASE` — so the tree cannot drift from the machine it describes. A tree
written as a blob of literal bytes could, and would do it silently.

It is big-endian in every field, which is the one place a byte order exists at
all here: a flattened device tree is big-endian regardless of the machine, and
this one is assembled on a little-endian host for a little-endian guest.

Two details that are easy to get wrong and are commented in the source: the
**reservation map** is pointed at a real terminator rather than left at offset 0
(which points at the magic, so a reader walking from there sees `0xD00DFEED` as
a live reservation), and the **strings block is reserved ahead of time** rather
than appended, because the struct block's property records carry offsets into it
while the struct block is still being written.

**Why a tree at all, rather than telling the guest where the GIC is.** The point
of `tests/arm64_preempt.kr` is the *discovery* path — the same code the handset
runs, because begonia's GIC is not at QEMU's address and nobody here can check a
hardcoded MT6785 number against silicon. A guest told where the GIC is proves
nothing about a guest that has to find out.

## A second machine: `--machine=begonia`

Everything above describes QEMU's `virt` board, which is what the twelve
byte-for-byte comparisons run against and what every fixture here is built for.
`--machine=begonia` selects a second profile in the same emulator: the Redmi
Note 8 Pro this project actually boots on, so an unknown image can be run on the
desktop before it is swapped onto a handset that has no console to explain
itself with.

**The profile is selected, never inferred.** An emulator that guessed the board
from the image would run the wrong model on exactly the day the guess was wrong,
and the point of this profile is to find out where an image nobody has run
before stops. An unknown `--machine` value is refused with exit 2 rather than
defaulted, so a typo cannot come back as a result.

| | `virt` (the default) | `begonia` |
|---|---|---|
| window | 512 MiB at 0x40000000 — the `-m 512` every comparison gives QEMU | **1 GiB** at 0x40000000 |
| `CNTFRQ` | 62,500,000, QEMU's rate | **13,000,000**, this handset's |
| `x0` at entry | the tree a64emu built at 0x48000000 | **zero** — this bootloader passes none |
| an unmodelled block | a data abort: a halt while `VBAR_EL1` is 0, a guest fault once vectors are installed | **answers zero and is named in `--devlog`** |

Every run now reports which machine it was, in the trailer on stderr, because
nothing reported it before and a stopping point read out of a transcript that
does not say which board produced it means nothing:

    machine begonia  ram 0x40000000+0x40000000  cntfrq 13000000  dtb none

**Why 1 GiB, and where the number comes from.** It is the smallest
power-of-two window holding every address this board's boot path touches, and
the topmost of them is the framebuffer. `boards/begonia/board_begonia.kr` puts
`BEGONIA_FB_BASE` at 0x7E605000 and paints from `BEGONIA_FB_BASE -
BEGONIA_FB_SCANOUT_OFFSET` (0x269C50) = **0x7E39B3B0** for `BEGONIA_VRAM`
(0x17E8000) bytes, so the fill ends at the exclusive address **0x7FB833B0** —
the actual last byte written is **0x7FB833AF** — inside 1 GiB by under 4.5 MiB,
and outside the 512 MiB the comparisons use by a long way.
`begonia.kr` says the same thing from the other side about its 256 MiB arena at
0x50000000: "the whole span is inside the 0x40000000-0x80000000".

**This paragraph is prose, not a gate row, and that gap is not covered yet.**
Nothing here checks that `BEGONIA_FB_BASE`, `BEGONIA_FB_SCANOUT_OFFSET` and
`BEGONIA_VRAM` still equal 0x7E605000, 0x269C50 and 0x17E8000 in
`boards/begonia/board_begonia.kr` — if any of the three drifts, this paragraph
and `EMU_BEG_RAM_SIZE` both go stale silently. The fix round after Task 1/2
proved the WINDOW is really 1 GiB with a row (`a64_beg_window_witness.kr`,
below), which is a different claim: it shows the address this arithmetic
produces today does not fault, not that the arithmetic still matches the board
source. **That literal-grep was deferred to Task 3 Step 3 and is still not
written:** Task 3 shipped (2755b2d) with an `unmodelled ... w 0` verdict
instead of the per-region write allow-list the step planned, so neither the
allow-list nor this window's three source constants is grounded by a row yet.

**Why the clock is the sharpest edge.** `CNTVCT` advances with *instructions*
here, so `CNTFRQ` is the exchange rate between a timed wait in the guest and
host seconds — and this boot path is full of timed waits. The board reads
`CNTFRQ_EL0` rather than assuming, so whatever the model answers is what every
one of those waits is scaled by; leaving QEMU's 62.5 MHz in place would make
each of them nearly five times longer than the hardware's, inside a check whose
whole budget is seconds.

**Why no device tree.** This handset's bootloader hands the kernel nothing —
`boards/begonia` harvests a tree out of the stock boot image instead — so the
profile builds none and leaves `x0` zero. With guest RAM zero-filled the board's
scan finds nothing and takes `BEG_SRC_FALLBACK`, which is the correct emulated
outcome. Building a tree here would be the emulator quietly giving the guest
something the machine does not, which is the one lie that would make the profile
worthless for what it is for. It is reported in the trailer because it is
otherwise unobservable from outside: the guest overwrites `x0` within a few
instructions of entry.

**Why an unmodelled block answers instead of halting.** Halting is the right
answer for a fixture built for this emulator's own machine — every address such
an image touches is one somebody meant to model, so an access to anything else
is a bug and stopping on it is the diagnosis. It is the wrong answer for a
phone. begonia touches MediaTek blocks this file will never model, and halting
at the first of them makes every run of every image stop in the same place,
which is a check that can only ever report one thing. Under the profile the
model answers zero, names the block in the device log, and carries on, and
**where the run stops becomes information**.

### The blocks the profile models, and why each one

**Zero by default; a model only where zero does not terminate cheaply.** That
rule is the whole design. An unmodelled block answering zero is honest and
costs nothing — unless the guest is *waiting* for something in it, in which
case zero costs a poll cap. So a block earns a model here exactly when the
measurement says the run is stuck in it, and the model is the smallest thing
that lets the driver reach its own conclusion. Every register meaning is read
out of `boards/begonia/*.kr`, which is the only description of this SoC the
project owns: the MT6785 has no public datasheet, and a value invented here
would be the pre-flight lying about the machine.

**PWRAP, the power wrapper at 0x1000d000** — the WACS2 handshake, and nothing
else. `boards/begonia/pwrap.kr` reads the wrapper's state machine out of the
*top* of the data register (`pwrap_fsm()` is `(pwrap_rd(PWRAP_WACS2_RDATA) >>
16) & 7`), so a register that answers zero says `PWRAP_FSM_IDLE` for ever:
`pwrap_read16` waits for `PWRAP_FSM_WFVLDCLR` that never arrives, burns
`PWRAP_POLL_CAP` — 200,000 polls — and gives up with 0xFFFFFFFF, and the next
read does it again. The model:

| register | behaviour | source |
|---|---|---|
| `WACS2_CMD` 0xC20, bit 31 clear | a PMIC read: FSM → `WFVLDCLR` (6) | `pwrap.kr` `pwrap_read16` |
| `WACS2_CMD` 0xC20, bit 31 set | a PMIC write: accepted, dropped, FSM stays `IDLE` | `pwrap.kr` `pwrap_write16` |
| `WACS2_RDATA` 0xC24 | FSM in bits 18:16, **data zero** | `pwrap.kr` `pwrap_fsm` |
| `WACS2_VLDCLR` 0xC28 | FSM → `IDLE` (0) | `pwrap.kr` `pwrap_read16` |
| anything else in the 4 KiB | zero, named in the log | — |

The one behaviour not spelled out as a constant is that **a write command
returns to idle by itself and a read command does not**, and that is derived
from the board's own two call paths rather than guessed: `pwrap_read16` waits
for `WFVLDCLR` before collecting `RDATA` and clearing the valid, while
`pwrap_write16` issues its command and *returns* — and the first thing the next
transaction does is wait for `IDLE`. If a write parked the machine in
`WFVLDCLR`, `rtc_unlock`'s two writes in a row could never complete on the
hardware either.

**No PMIC answers.** The data half reads zero, so `pwrap_read_test_raw()` gets
0 instead of `MT6359_READ_TEST_VAL` (0x5AA5) and `pwrap_selftest()` fails. That
is the honest emulated outcome — there is no MT6359 here — and it is also the
cheap one: every PMIC path in `boards/begonia` checks that value first and
gives up, at about thirty instructions per read instead of 200,000.

**The ten I2C controllers** — the transfer handshake, and what it answers is
*nobody is there*. `boards/begonia/mtk_i2c.kr` polls `I2C_INTR_STAT` `while
spins < 2000000`, and a status register reading zero sets neither
`I2C_TRANSAC_COMP` nor `I2C_ACKERR`, so the guest cannot tell "nobody answered"
from "not finished yet" and pays two million polls for every transfer. Measured
before this block existed: 2,000,012 accesses to i2c5 at 0x11016000.

| register | behaviour | source |
|---|---|---|
| `I2C_START` 0x24 | the transaction runs at once and raises `I2C_ACKERR` | `mtk_i2c.kr` `i2c_write`, `i2c_read_reg` |
| `I2C_INTR_STAT` 0x0C | read gives the status; a write clears the bits it names | `mtk_i2c.kr` (it writes 0xFFFF to clear) |
| `I2C_SOFTRESET` 0x50 | status cleared | `mtk_i2c.kr` |
| `I2C_DATA_PORT` 0x00 | zero — nothing answered, so there is nothing in the FIFO | — |
| anything else | accepted or zero, named in the log | — |

**ACKERR, not a completed transfer**, and the difference matters: `i2c_read_reg`
then returns 0xFFFFFFFF and every MT6360 path takes its "the chip did not
answer" branch, which `mtk_i2c.kr` deliberately keeps distinct from
"unplugged". Reporting `TRANSAC_COMP` with an empty FIFO would also terminate
cheaply and would be a lie: `mt6360_pmu_i2c.c`'s own test is that `DEV_INFO`'s
top nibble is 5, so the guest would report a chip that answered with a bad
signature rather than no chip at all.

**All ten bases, not just the one the boot reaches** — `mtk_i2c.kr`'s own table,
read by that file out of begonia's stock device tree: i2c0 0x11007000, i2c1
0x11008000, i2c2 0x11009000, i2c3 0x1100f000, i2c4 0x11011000, i2c5 0x11016000,
i2c6 0x11005000, i2c7 0x1101a000, i2c8 0x1101b000, i2c9 0x11015000. Modelling
only i2c5 would make the next bus the board probes look like an unmodelled block
and stall the run there instead. One status register serves all ten, because a
transfer here completes inside the `START` write and `boards/begonia` drives one
bus at a time through `i2c_base_set`.

**TOPRGU, the watchdog at 0x10007000** — and this one costs nothing. The boot
touches it eight times in a whole run and never waits on it, so zero already
terminated cheaply; the model is not about speed. It is about the log being
able to say which of those eight accesses armed a watchdog, which pet it, and
which read a reset source, instead of calling all eight "block not modelled".
Both keys are named because `board_begonia.kr` warns about exactly that: *"a
write without 0x22 in the top byte is ignored, so a disable that forgets it
silently leaves the watchdog armed."*

`NONRST` (+0x20) **answers zero and is deliberately not stored.** Its whole
purpose is to survive a reset, and this emulator has no cross-boot state — the
same reason its guest RAM is zero-filled. `begonia_boot_attempts()` reads it,
finds it untagged, and returns 0, so the boot takes its ordinary path.

> **The watchdog does not fire here.** `begonia_wdt_arm(31)` asks for a
> 31-second reset and gets it on the handset: it is what turns a hang into a
> reboot and a boot-attempt count. This model has no reset of any kind, so an
> image that hangs under the profile hangs until the step budget ends, where the
> phone would have rebooted and tried again. **A pre-flight cannot see a boot
> loop**, and the fastboot fallback is never exercised.

**The touch probe's four blocks** — the pin controller at 0x10005000, the
`iocfg_lt` pad block at 0x11F20000, `INFRACFG_AO`'s clock gates at 0x10001000
and SPI5 at 0x11019000. They are modelled together because that is how
`boards/begonia/nvt.kr`'s `nvt_probe()` uses them: ungate SPI5's clock, bias
GPIO 1's pull-up, mux four pins, then talk to the bus. Naming two of the four
would leave the log calling the others "block not modelled" in the middle of a
sequence whose whole interest is its order.

This block costs nothing either — about 98,000 accesses across four attempts,
and every wait in it is bounded **in time**, which `mt65xx_spi.kr` is emphatic
about because the bound used to be an iteration count and turning the
instruction cache on made the core thirty times faster and turned working
transfers into abandoned ones. CNTFRQ pays for those waits here, and Task 1
already set it to the handset's 13 MHz.

| block | behaviour | source |
|---|---|---|
| pin controller | DIR/DO/MODE named and dropped; **DI reads low** — no wire is modelled | `mt6785_gpio.kr`'s four banks and their two strides |
| `iocfg_lt` | pull-up/pull-down named and dropped — no wire to bias | `nvt.kr` (`IOCFG_LT_PD`/`PU`, pin 1 bit 4) |
| `INFRA2_CG` | a real set/clear/status word; **every clock starts ungated** | `nvt.kr`: "a 1 into SET gates the clock OFF, a 1 into CLR ungates it" |
| SPI5 | CFG/CMD/TX named and dropped, RX zero, and **`STATUS0` never reports done** | `mt65xx_spi.kr` |

**The transfer must not complete, and that is a decision.** There is no
NT36672A here. A model that set `SPI_STATUS0`'s done bit would hand
`nvt_read_chip_id` six zero bytes, and `nvt_id_plausible` reads all-zero as
"MISO is not muxed" — so the guest would be told a specific wrong thing about
its wiring instead of the true thing, which is that nothing answered.
`spi_wait_done` gives up after its 200 ms and the probe fails, which is what a
phone with no panel attached would do.

**Every clock starts ungated**, and zero is not laziness there: a 1 bit in
`INFRA2_CG` means gated *off*, so an all-zero status says every clock in the
group is running — which is the state a machine with no clock tree can honestly
claim. Reporting SPI5 gated would be inventing a shutdown this emulator never
performed.

**The GIC — a re-base, not a new device.** a64emu has modelled a GICv3 since
the preemption work; the MT6785 carries one too, and the only difference the
guest can see is where its frames live. Under the profile the distributor moves
to **0x0C000000** and the redistributor array to **0x0C040000**, both out of
`boards/begonia/begonia.kr`, which names them as the fallback for when LK's
device tree turns out not to be there — and on this handset it never is.

`GICR_TYPER` is modelled here for the first time: the low word carries the
**Last** bit and the word at +4 carries the frame's **affinity**.
`arch/arm64/a64_gic.kr` exists in its present shape because of that register.
PIDR2 identifies a GIC frame; it does not identify a *core's* frame, and on the
handset 0x0c080000 passed the identity probe, took every register write, and
never delivered a PPI — because that frame belongs to core 2 and core 2 was
powered down. One core here, affinity zero, Last set. Nothing on this boot path
reads the Last bit, because the first frame matches; it is modelled anyway,
because a zero there is the architecture saying "another frame follows" and
this model has none.

The effect is visible in the trailer as `irqs`, and that number is the end of a
long chain: PIDR2 said GICv3, the affinity matched, the redistributor woke, the
vectors installed, the timer started and the controller forwarded. It was **0**
before this block and is **459 by 130 million instructions** after it.

**The USB controller, its MAC window and its PHY** — the last block this boot
path touches, and the most expensive one that was left. `mtu3.kr`'s
`mtu3_wait_bit0` polls a status bit `while i < MTU3_SETTLE_CAP` (2,000,000),
twice per bring-up, and the boot re-runs the bring-up while it waits for a host:
**30,275,450 reads** of the `ippc` window in a 1,000,000,000-instruction run
before this model existed.

What is modelled is the power-up handshake, and it is a *function*, not a
fiction: `mtu3.kr` calls the two status bits `SSUSB_SYSPLL_STABLE` and
`SSUSB_U2_MAC_SYS_RST_B_STS` and calls `PW_CTRL0` bit 0 `SSUSB_IP_SW_RST`, so
here both statuses report ready exactly while software reset is not asserted.
The model does not decide what the hardware's settle time is; it says a block
held in reset is not ready and a block released from reset is. **What that
costs:** `mtu3_pll_spins` and `mtu3_mac_spins` come back 0, meaning "already
set", where the handset reports small non-zero numbers. A pre-flight cannot
check a settle time it does not model.

The registers **start where the handset's own are at handover**, and those four
numbers are measured rather than chosen — `docs/USB.md`'s R7 records them read
off the phone, identical across two boots: `IP_SW_RST` set, both power domains
down, the U2 port disabled, powered down and pointed at the host role. Starting
from zero would make the driver's reset release a no-op and the one interesting
transition in this block would never happen.

**VBUS is not valid, and that is the point rather than a shortcut.** There is no
host and no cable, so `OTG_STS` bit 9 reads zero and `MAC_COMMON_INTR` — "the
bits a host causes" — reads zero for as long as the guest looks. The boot takes
the hostless path, which is the path a swap onto an unplugged phone takes
anyway.

**`HW_SUB_ID` answers zero and will not invent a number.** `mtu3.kr` calls it
"the map's own witness": it reads 0 while the IP is in reset and non-zero once
alive, so a non-zero value is what tells a wrong base from a block still in
reset. This emulator does not know what the MT6785 puts there, and a plausible
number would be the model claiming to be silicon. The PHY at 0x11e40000 is named
and answers zero for the same reason — `mtu3.kr` reads its writes back
*precisely* because "a bit that does not stick says the map is wrong", and
storing them here would tell the guest its map is right about hardware that is
not present.

The `mac` window is **0x2e00 long, not a page**, and getting that wrong cost a
measurement: modelled as 4 KiB, the handshake worked and 2,699,927 reads then
landed on 0x1120341c, which looked like a new unmodelled device and was
`MAC_COMMON_INTR` at `USB2_CSR + 0x1C` — inside a window the device tree gives
as `mac 0x11201000, length 0x2e00`, which ends exactly where `ippc` begins.

**UFS at 0x11270000 is deliberately not stubbed**, and the measurement is the
argument. Over a **1,000,000,000-instruction run the whole boot makes exactly
two accesses the model does not answer by name**: `0x0c08ffe8`, the
redistributor frame `begonia.kr` probes by hand and prints, and `0x11270000`,
read **once**. A zero capability register is a controller that is not there, the
journal takes its RAM-only path, and the cost is one access — which is as cheap
as terminating gets. Stubbing it would add code that changes nothing. A modelled
UFS belongs to whatever plan wants storage, not to this one.

Each modelled block also **counts what the guest did to it**, and the trailer
prints the counts, because the device log cannot be left on: a run that reaches
the shell is hundreds of millions of instructions, and `--devlog` over the run
below produced a 170 MB file.

    unmodelled  r 1  w 0
    pwrap  pmic-r 404  pmic-w 1  other 0
    gic  gicd 0x0c000000  gicr 0x0c040000
    toprgu  arm 1  disable 0  pet 1  other 0
    touch  spi-act 8  spi-poll 98121  pio 93  iocfg 16  cg 10
    mtu3  ippc 25  sts-poll 6  mac 2699937  host-poll 2699921  phy 0
    i2c  starts 1  polls 1  other 9

### Where the real image stops today

`build-phone/Image` (13,510,212 B, the same bytes `tools/begonia-swap.sh`
uploads) loaded at 0x40080000, which is `0x40000000 + text_offset` out of the
image's own arm64 header:

    a64emu --machine=begonia build-phone/Image 0x40080000 200000000

**19,597 instructions** run cleanly with no undefined instruction and no access
outside the window. The first thing the model does not answer is a read of
**0x1000dc24** at PC **0x40093bc8** — the power wrapper's `WACS2_RDATA`.

After that the stopping point moves every time a block is modelled, and **the
sequence of stopping points is the deliverable**, so it is kept rather than
overwritten:

| after | stops at | instructions | what it is |
|---|---|---|---|
| Task 1, nothing modelled | step limit, PC 0x40093c38 | 200,000,000 (limit) | the PWRAP poll loop — 24 PMIC transactions against 4,544,950 `WACS2_RDATA` reads, and no other device address in the whole log, at ~190,000 instructions per PMIC register |
| PWRAP | undefined instruction, PC 0x400d4340 | 121,577,789 | `0xc89ffe98`, which is `STLR X24, [X20]` — the store-release KernRift emits for `atomic_store` (`src/ir_aarch64.kr`, IR_ATOMIC_STORE 90). Not a device at all: a hole in this emulator's decoder, found by getting far enough to reach it |
| the exclusive family decoded | step limit, PC 0x40090220 | 200,000,000 (limit) | 2,557,762 unmodelled reads. The MMU is on (101,708,420 translation walks), the touch probe has run four times, the GIC has been looked for, and the run is inside the USB bring-up at 0x11203000 |
| I2C | step limit, PC 0x400902bc | 200,000,000 (limit) | i2c5's 2,000,012 accesses become **one transfer and one status poll**. The run is further into the USB bring-up at 0x11203000, which now takes 3,030,972 of the 3,129,187 unmodelled reads on its own |
| TOPRGU | step limit, PC 0x400902bc | 200,000,000 (limit) | **unchanged, and that was the expectation**: the watchdog never cost anything, so naming it moved nothing. What it added is a readable log — `NONRST` untagged, boot attempt 1 written, 31 s armed, one pet — and the fact that the boot takes its ordinary path rather than the failed-boot one |
| the touch probe | step limit, PC 0x400902bc | 200,000,000 (limit) | unchanged again, for the same reason, and the probe itself is now visible: 8 transfers, 98,121 status polls, 93 pin-controller accesses, 16 pad accesses, 10 clock-gate accesses. Everything left unmodelled at this point — **3,030,981 of 3,030,984 reads** — belongs to the USB controller at 0x11203e00 |
| the GIC | step limit, 200,000,000 (limit) | 200,000,000 (limit) | the first block that changes what the guest *does*: **2,607 timer interrupts taken**, where every run before this took none. The boot now exercises its own IRQ path — vectors, redistributor wake, EOI — instead of printing "no GICv3 found: no preemption" and carrying on |
| USB | **`KX SHELL`**, reached between 540 M and 560 M instructions | ~550,000,000 | the run stops being a stopping point and becomes a boot. Over a 200 M budget the unmodelled count falls from 3,006,409 to **1** — the redistributor frame at 0x0c08ffe8 that `begonia.kr` probes by hand and prints |

**The guest reaches `KX SHELL`.** The handoff log at 0x4D090000 holds all
sixteen tags, in order (a fix round's review found this list stale against
the current `build-phone/Image` -- fifteen and missing `KX CUST` -- and it was
re-read directly out of the emulated handoff log rather than trusted from the
previous count):

    KX NEW   KXSCT    KX IRQ   KX CDC   KX MMUP  MMUP OK  KX PAINT  KX PAOK
    KX VEC   KX VOK   KX MMU2  KX MMOK  KX REC   KX ROK   KX CUST   KX SHELL

Since the stale-line fix there are eighteen: `KX INV` and `KX INOK` come between `KX VOK`
and `KX MMU2`, around the dropping of stale cache lines.

The last of them appears between 540,000,000 and 560,000,000 instructions.

**THE HEADLINE HERE USED TO BE ~26 SECONDS, AND IT WAS A DIVISION PRESENTED AS
A MEASUREMENT, NOT A MEASUREMENT.** 21.4 M instructions/second is real, but it
is Task 1's MMU-OFF number — 200,000,000 steps in 9.43 s, trailer `xlat off
walks 0`, from before this task's blocks were modelled. The run that actually
reaches `KX SHELL` has the MMU ON and does over half a billion translation
walks, which costs real time no MMU-off figure can stand in for. Dividing
550,000,000 by 21.4 M/s produces a number; it does not produce a measurement
of a run that was never timed.

**MEASURED INSTEAD, on an AMD Ryzen 9 7900X (24 threads, Ubuntu 24.04),
running `a64emu --machine=begonia build-phone/Image 0x40080000 600000000` —
600,000,000 steps, safely past the 540–560 M range `KX SHELL` appears in —
three times:**

    run 1: 58.90 s
    run 2: 59.01 s
    run 3: 59.00 s

**About 59 seconds, not 26 — roughly 2.3× the wrong number**, and each run's
trailer confirms it is the same, MMU-on run every time: `xlat on walks
678664599`, `unmodelled r 2 w 0` (the same two accesses the UFS section below
rests on), `irqs 14882`. That works out to about 10.2 M instructions/second
with the MMU on and translating — not 21.4 M — and it is the number a
pre-flight has to be worth; it has since been wired into
`tools/begonia-swap.sh` as a default-on pre-flight (2755b2d), skipped only by
`--no-preflight`. A second review, on a different host, measured
62.1/65.3/65.5 s (~8.6 M instr/s) the same way; the two hosts disagree on the
exact number, as different hosts do, and agree completely on the conclusion:
it is roughly 60 seconds, not 26.

**Modelling the USB controller made the run longer, not shorter**, and that is
not a regression. Before it the power-up failed and the boot gave up early; now
it succeeds and the guest spends its `BEG_NOHOST_SECS` waiting for a host that
never comes — which is exactly what a swap onto an unplugged phone does.

### What the profile still will not tell you

Beyond the limits the plan already names (no cache model, no EL2 path, no warm
DRAM, nothing after `KX SHELL`), this task added five of its own, each stated
where the model makes the choice:

- **No PMIC ever answers, and that takes every MT6359/MT6360 path down its
  failure branch, not just the one the boot happens to reach.**
  `pwrap_read_test_raw` never returns `MT6359_READ_TEST_VAL` (0x5AA5) because
  the power wrapper's data half reads zero, and every I2C transfer NACKs
  because nothing is on any of the ten buses. That is not one gap, it is the
  gate every PMIC-backed decision checks first: charger presence, the ADC
  (VBAT/IBAT/IBUS), `rtc_off_was_chg_gone`, `rtc_dramwit_write`,
  `rtc_mark_fastboot` all take their "the chip did not answer" branch under
  this profile, on every run, regardless of what the real PMIC would have
  said. The per-block prose earlier in this section says so at each site; this
  is the same fact stated where a reader deciding whether to trust a green
  pre-flight will actually look for it.
- **Nothing resets.** The watchdog arms and is pet and never fires, so an image
  that hangs here hangs until the step budget ends where the phone would have
  rebooted. A pre-flight cannot see a boot loop, and the fastboot fallback is
  never exercised.
- **No settle times.** The USB status bits are a function of the reset bit, so
  `mtu3_pll_spins` and `mtu3_mac_spins` read 0 where the handset reports small
  non-zero numbers.
- **No memory ordering.** One core, one instruction at a time, so acquire,
  release and plain are the same thing here and a missing barrier in guest code
  is invisible.
- **0x0c08ffe8 (core 2's redistributor `PIDR2`) answers unmodelled, where the
  handset answers a valid one.** This is not a gap nobody found: a fix round's
  review measured `board_begonia.kr`'s own diagnostic probe reading it once
  (PC 0x40085720, step 115,026,675) and confirmed nothing downstream branches
  on what comes back, which is the actual ground the rejection to model it
  rests on -- not "no driver path reads it", which this document and
  `tools/a64emu.kr` both said before and which the same measurement disproved.
  A future guest that DOES branch on this value would get a different answer
  here than on the phone, and this is the profile's own written admission of
  that.

**Two different throughput numbers appear in this document, and they measure
different things.** Task 1's original 21.4 M instructions/second (200 M steps
in 9.4 s, without `--devlog`) is the MMU-OFF pwrap spin, before any of this
task's blocks existed; it is real, but it does not describe the run that
reaches `KX SHELL`, which has the MMU on. That run's own measured throughput —
~10.2 M instructions/second on this host, three runs, MMU on and translating —
is above, where the ~26 s headline used to be.

## `arm64_preempt`: the symptom named the wrong thing, twice

That test could not run on a64emu for a month. The recorded reason was
*"a64emu has no DTB support at all — a64emu parses garbage and takes a data
abort at 0x50200000"*. That was true about the DTB and it was **not the
blocker**, and neither was the second answer.

1. **The machine was 256 MiB.** The test's EL0 arena is at `0x50000000` —
   exactly one byte past where 256 MiB ends. `arena_heap_init` took an external
   abort on its first write, the guest's fault handler parked in `b .`, and the
   run died at a step limit having printed four rows. The address said so all
   along: `0x50200000` is not a plausible device-tree pointer, it is
   `RAM_BASE + 256 MiB + 2`. Every gate row runs QEMU with `-m 512`, so the
   emulator had been modelling a **different machine** from the one every
   comparison was against, and it was invisible for as long as no fixture
   touched the top half.

2. **Then the tree worked and the row still failed.** `a64_gic_init_fdt` does
   not trust the tree: it reads the address out of it and then **confirms it
   against the hardware**, because on the handset there is no usable tree and
   the alternative is a hardcoded address written into an interrupt controller.
   `a64_gic_is_v3` reads `PIDR2` at offset 0xFFE8 — and a64emu answered 0 to
   every distributor register but `CTLR`. So a perfectly good device tree
   produced *"gic found in the device tree: FAIL"*, and the row's name pointed
   at the tree while the cause was a controller that would not identify itself.

Both are one-line fixes. Neither was findable by reasoning about the emulator's
internals; both came from reading the guest's own transcript and the address in
`FAR_EL1`.

## Testing

Twelve programs must produce identical transcripts under QEMU and a64emu.
Eleven are witnesses; `arm64_preempt` is a whole test.

| Fixture | What only it can catch |
|---|---|
| `a64emu_smoke` | the machine runs at all |
| `a64_vec_witness` | exception vectors |
| `a64_mmu_el1_witness` | the MMU turning on |
| `a64_mmu_l3_witness` | **a real L3 walk.** The others are identity-mapped 2 MiB blocks, so they agreed byte for byte even when a64emu did no translation at all, and still agree when its table index is masked to eight bits. This one swaps page entries 255 and 511 — indices differing in bit 8 — so a wrong index, a dropped page offset, or a page descriptor mistaken for a table each break it |
| `a64_ttbr1_witness` | the upper half, which nothing in ApexRift uses. Deliberately not identity-mapped, with `T1SZ` differing from `T0SZ`, because with either the same the mutations pass |
| `a64_pwrap_witness` | the handset's PMIC arithmetic |
| `a64_timer_witness` | interrupts. Building it found three bugs nothing else could reach: `msr daifclr` decoded as a hint and discarded, `eret` falling into the register-branch group with Rn=31 and branching to zero, and every exception parking in a reporter instead of returning |
| `a64_el0_witness` | privilege. `arm64_preempt` produced byte-identical output before and after EL0 support, because it hung in an EL0 spin long before reaching a syscall |
| **`arm64_preempt`** | the whole path: GIC discovery through the device tree, timer interrupts, dropping to EL0, and killing a spinning program |
| `a64_atomic_witness` | the acquire/release and exclusive family (2e9c15a): STLXR's 0/1 status, read-modify-writes returning the OLD value, narrow forms touching only their width |
| `a64_spin_witness` | `core/spin.kr`'s lock on its arm64 LDAXR/STLXR lowering (73c16fc) |
| `a64_sched_witness` | `core/sched.kr`'s run queue and the atomics under it (186d3b9) |

`tools/mutate_a64emu_dtb.sh` — 6 killed, 0 survived. The campaign exists because
the comparison **has a fallback that hides things**: `arm64_preempt` falls back
to a hardcoded GIC address when the tree does not answer, so `gic-init` passes
either way and only one row out of eighteen can tell. Its mutants remove the
tree, silence each `PIDR2`, shrink the machine back to 256 MiB, halve the `reg`
cells, and write the tree little-endian.

`tools/mutate_a64emu_machine.sh` — 7 killed, 0 survived when it was written
(cbcc53f); it has grown with every modelled block since, last recorded 49
killed / 0 survived (0b47484) plus the three `--until-hlog` mutants (c5ae1ec). It covers the second
machine profile above, whose rows are all the kind of thing that passes by
accident: a window that was never widened still contains the fixture, a clock
that was never changed still reports something, a tree that is still built is
invisible once the guest overwrites `x0`, and an unknown flag that quietly falls
back to `virt` produces a run and an exit code just like a good one does. It
runs the gate's own text rather than a copy — the rows are extracted out of
`test-arm64.sh` — so a row edited there is the row mutated here.

## Per-device decision logging

`a64emu --devlog` names every device access and **what the model decided**:

    [dev] uart +0x00000030 W 0x00000301 -> IGNORED: only DR is modelled
    [dev] uart +0x00000018 R 0x00000000 -> FR: transmitter never full
    [dev] uart +0x00000000 W 0x0000003d -> DR: character emitted to stdout
    [dev] gicd +0x0000ffe8 R 0x00000030 -> PIDR2: arch rev 3, this frame IS a GICv3
    [dev] gicr +0x00000014 W 0x00000000 -> WAKER: ProcessorSleep cleared, children awake

This is the thing QEMU could not give, and it is the reason the project wanted
its own emulator. QEMU can tell you a guest wrote `0x301` to `0x09000030`; it
cannot tell you that its model **dropped** the write. From inside the guest those
are indistinguishable — the write returns, the machine carries on, and the bug
surfaces somewhere else entirely.

The first run proved the point on the emulator's own fixture:
`a64_timer_witness` configures the PL011's control register, both baud divisors,
the line control and the interrupt mask, and **this model implements only the
data register**, so six writes disappear. Nothing in the guest transcript says
so, and nothing ever would have.

**It goes to stderr, and that is not a detail.** The guest's own output is stdout
and the entire worth of this emulator rests on that transcript matching QEMU byte
for byte. A log on the same stream would have to be off during the only test that
matters, which is the same as not having it. Three rows in `test-arm64.sh`
require: stdout **identical** with and without the flag; the log naming both an
accepted decision and a dropped one; and no log at all without the flag.

### Why an interrupt did not arrive

The device lines are *accepted, ignored, faulted*. The other half — **queued,
dropped, and why** — is the interrupt path, and it is the more valuable one:

    [irq] intid 30 -> dropped: CNTP_CTL.ENABLE is clear
    [irq] intid 30 -> queued: CVAL is in the future
    [irq] intid 30 -> DELIVERABLE: every gate is open
    [irq] intid 30 -> masked: PSTATE.I
    [irq] intid 30 -> held: an IRQ is already active

"My timer interrupt never fires" has **eight** possible answers in
`emu_irq_why`, and they send a reader to eight different places: the timer's
enable or mask, the comparator, the redistributor's enable bit, the
distributor's group enable, `ICC_IGRPEN1_EL1`, `ICC_SRE_EL1`, the priority mask,
or `PSTATE.I`. Returning a bare "not pending" makes the emulator exactly as
unhelpful as the silicon it replaces.

**Transitions only.** `emu_irq_pending` runs once per instruction, so logging
every call would bury the transcript in millions of identical lines — which is
the same as not having the feature. The log prints when the reason *changes*, so
the timer witness produces sixteen lines describing the whole lifecycle.

The gate requires both a not-yet reason and the delivering state to appear, so a
stuck reason code — which is what a broken gate check looks like — fails.

That second row is what stops the first from being vacuous — "identical stdout"
is satisfied perfectly by a flag that does nothing.

`--devlog` may appear anywhere on the command line: the positional arguments are
compacted rather than index-shifted, because a flag that only works in one
position is a flag people put in the wrong place.

## `--until-hlog`: did the guest actually boot?

The begonia profile existed to answer one question -- does a phone image get all
the way up -- and for a while nothing in the gate asserted the answer. The
deepest row ran 130,000,000 steps; `KX SHELL` lands past **550,000,000**, so a
regression in any of the seven blocks between them would have lost the headline
result with every row still green.

`--until-hlog=<hex>` stops the run when that tag appears in the guest's handoff
log, and the trailer prints the whole ladder whether or not the flag was given:

    $ a64emu --machine=begonia --until-hlog=0x4B58205348454C4C build-phone/Image 0x40080000 700000000
    --- a64emu: handoff tag reached ---
      steps 550959202
      hlog  16 tags
            0x4b58204e45572020  KX NEW
            ...
            0x4b58204355535420  KX CUST
            0x4b58205348454c4c  KX SHELL
      want  0x4b58205348454c4c  FOUND

**The tag is a u64 value, not text, and that is the whole trap.** The guest
writes each tag with `store64`, so the characters sit in memory reversed --
`grep -c 'KX SHELL' build-phone/Image` returns **0**. A reader that searched for
the string would find nothing and report an image that boots perfectly as one
that never started. The trailer prints each tag in hex beside its text so the
value `--until-hlog` wants can be read straight off a previous run.

**The layout is begonia's, read rather than transcribed**: magic `HLOGHOFF` at
0x4D090000, the count at +8, then 8-byte tags, cap 256 -- `beg_hlog_base`,
`beg_hlog_magic`, `beg_hlog_cap`. The count is clamped to the cap before
indexing, because it is guest-written memory.

**Polled on the count word, once per step, not on a step interval.** A
"check every N steps" poll would report a stopping step rounded up to N, and the
step at which a milestone appears is the number this is for. The tag scan only
runs when the count moved. A count that goes *down* is `beg_hlog_reset()`, which
the jump path calls immediately before `KX OLD`, so the log genuinely restarts
mid-run and the scan restarts with it.

**The poll reads RAM directly and never `emu_read`.** That function falls
through to the device models when an address is outside RAM, and an instrument
running once per step must not be able to log a device line, move device state
or halt the run. Outside RAM it answers "no log", which is the right answer
under `--machine=virt`, where 0x4D090000 is not memory.

**Reaching the requested tag exits 0.** It joins WFI and the step limit as a
normal ending: `--until-hlog` names a milestone and stops there, and answering
"yes, it got that far" with a failure exit would make every caller special-case
success. Not reaching it ends however the run ended, and the trailer says
`NOT FOUND`.

**Cost**: about 56 seconds for the full boot. The gate rows that use it are
local-only, like every row against `build-phone/Image` -- CI has no
phone-os-project checkout and so no image to run.

## `--entry`, `--cachecheck`, `--stale`: what a kernel swap leaves in the cache

There is no cache model here, and that hid the begonia wedge for three months: the new
kernel's L1 table lay on the old kernel's L2 page, whose lines were still cached, and the
new MMU walked the old table (docs/PHONE.md, "the page rule"). These options model one
moment only, the one where SCTLR.M and C come on.

| option | what it does |
|---|---|
| `--entry=jump` | entered by the kexec trampoline: EL1, SCTLR `0x30D00800`. The image and the trampoline's breadcrumb line count as written uncached |
| `--entry=lk` | entered by LK: EL2, SCTLR_EL2 `0x30C50830`. The only EL2 support here is begonia's drop to EL1 |
| `--entry=live` | entered from a kernel still running: SCTLR.C already set |
| `--cachecheck` | prints every line range dropped with `dc ivac`, and every line written with the caches off and never dropped (`uncovered`), leaving out memory that is not mapped write-back |
| `--stale=l1` or `--stale=<hex page>` | that page still holds an old L2 table, line by line, until `dc ivac` or `dc civac` drops the line. Prints the walks and reads that hit it and the MAIR attribute of the DMA window: `04` is right, `ff` is the wedge |
| `--drop-ivac` | `dc ivac` does nothing: the control, which must go wrong |

`tools/check_adopt.sh` runs the kernel through all of them in about ten seconds, from
`test-arm64.sh`. The old table is a copy of the guest's own, which the same code built for
the same board. **Not modelled:** refills after entry, eviction, other cores, lines the
bootloader left dirty, another line size, a missing barrier, time. Passing here does not
show that the phone swaps cleanly.

On the unfixed kernel of the wedge (P1) it gives `ff` at `--stale=l1`, where the boot still
reaches `KX SHELL`; and with the page where its vector statics are, it stops after `KX ROK`,
which is where the phone's two hangs stopped.

## Left to do before it can replace QEMU

- ~~x86_64, which is the architecture the main kernel runs on.~~ **Answered, but
  not the way this list expected:** `a64emu` is still arm64 only, and x86_64 is
  covered by a *separate* tool, `tools/x86emu.kr`, documented in the second half
  of this file. Two emulators rather than one, because the IR they model has
  nothing in common below the device layer — and the x86 side reached
  byte-identical agreement with QEMU on the real kernel, which was the point.
- PCI config space, e1000, a block device, a framebuffer — the devices the
  x86_64 gate needs. **All four are DONE.** The block device is a transitional
  virtio-blk-pci (`--disk`), byte-identical to QEMU and persistent across a
  reboot; the framebuffer is QEMU's ramfb over fw_cfg DMA (`--fb`), whose bring-up
  transcript AND whose 128 KiB scanout both match QEMU byte for byte.
- The device log covers the GIC, the redistributor and the UART, and under
  `--machine=begonia` every block that profile models — PWRAP, the I2C
  controllers, TOPRGU, the touch probe's four blocks, the USB `ippc`/`mac`
  windows and PHY — plus the unmodelled accesses. It grows as the devices do.


---

# x86emu — the same argument, the other architecture

`tools/x86emu.kr`. It runs flat images built with `--emit=image --arch=x86_64`
**from their first instruction**: the 32-bit protected-mode stub krc emits, the
page tables it builds, the long-mode far jump, then the 64-bit code.

## What it proves

`apexrift.img` itself — not a fixture — boots under it and is driven through a
shell session, and the whole 4069-byte transcript is identical to QEMU's:

```
[build] unstamped.......................
[fs] no ArFS volume on this device; formatting it
[mem] ram=512MiB heap=358MiB volume=64MiB ... boot=1 state=cold
[nic] no supported NIC
Welcome to ApexRift  -  pure KernRift, zero Rust.
apex > uname
ApexRift x86_64 KernRift bare-metal
apex > poweroff
[poweroff] ACPI soft-off.
```

The machines have to match or the comparison means nothing: `-m 512` because
this emulator gives its guest 512 MiB and the `[mem]` line reports it, and
`-nic none` because by default it models an empty PCI bus (`--nic` adds the
e1000 and `--disk` the virtio-blk device, each with a matching QEMU flag).

**stdin is the guest's serial input**, read non-blocking one byte at a time and
only when the guest polls its line status — so the same piped scripts that drive
`qemu -serial stdio` drive this. A blocking read would freeze the machine the
instant a shell polled an empty port, which is what every shell does forever
while it waits.

## What it models

| | |
|---|---|
| CPU | 32-bit protected mode and 64-bit long mode, the far jump between them, four flags, CR0/CR3/CR4, EFER, the GDT |
| RAM | 512 MiB from address 0, allocated at startup |
| UART | 16550 at 0x3F8: THR, LSR, LCR (**including DLAB**), and the scratch register |
| CMOS | A **fixed** clock and the extended-memory registers |
| fw_cfg | Signature, id, RAM size, and an **empty file directory** |
| PCI | An empty bus by default (all-ones for every slot); `--nic` puts an e1000 at 00:03.0 and `--disk` a virtio-blk at 00:04.0, each answering config-space reads for exactly its own slot |
| virtio-blk (`--disk`) | A transitional legacy virtio-blk-pci at 00:04.0 (0x1AF4:0x1001), an I/O BAR, the legacy register block, and the split virtqueue walked with core/virtio_blk.kr's own layout. Reads, writes and flush against a **host file loaded whole and written back on flush and at exit** — so a filesystem the guest builds persists across a reboot and matches QEMU's `-drive if=virtio` byte for byte |
| fw_cfg DMA (`--fb`) | The DMA interface (ID bit 1, ports 0x514/0x518) and an `etc/ramfb` file in the directory, on **only** when `--fb` is given -- so a session without a framebuffer is the exact machine as before |
| ramfb (`--fb`) | QEMU's ramfb: the guest's big-endian RAMFBCfg (address, format, geometry) DMA-written to `etc/ramfb` is parsed, and the scanout -- ordinary guest RAM at the address the guest chose -- is dumped at stop, the bytes QEMU's `pmemsave <addr>` saves. Verified against `-device ramfb` on both the bring-up transcript and the framebuffer memory |
| PS/2 | A one-byte response queue, enough for initialisation. No keystrokes, ever |
| PIC | The master 8259: ICW1–4 (the vector base kept), the mask, IRR/ISR with non-specific EOI, OCW3 register reads. The slave is accepted and raises nothing |
| PIT | Channel 0's reload value; one IRQ0 per period on a **virtual clock of 50 million instructions per second** |
| Interrupts | Delivery through the guest's IDT: 64-bit interrupt and trap gates, the IST stack from the `ltr` TSS, RSP aligned to 16, the five-word frame, IF cleared for an interrupt gate, the STI shadow (only for the `sti` that set IF), and a `hlt` that waits for the next tick instead of ending the run |
| ACPI | Soft-off at 0x604, reported as a **clean stop distinct from a fault** |
| NIC (`--nic`) | An 82540EM at 00:03.0, BAR 0xFEB80000, MAC 52:54:00:12:34:56, as QEMU's default `-nic`: config space, STATUS, RAL0/RAH0, the legacy TX and RX rings. The far end is a **gateway at 10.0.2.2 that answers ARP and ICMP echo and nothing else** |
| TSC | `rdtsc` from the virtual clock, 20 counts per instruction |
| VGA text | Plain RAM at 0xB8000, which is all a text-mode buffer is. `--screen` renders the 80x25 grid on stderr at stop, and `--vga F` writes the 4000 raw bytes, the same bytes QEMU's `pmemsave 0xb8000 4000` saves. A session's screen is byte-identical to QEMU's, attributes included: `putc` feeds the VGA terminal renderer on every character, and no serial transcript ever checked it |

## What it deliberately does not model, and why

* **Paging is not translated.** The stub identity-maps the first gigabyte and
  every image runs inside it, so translation would be an expensive way to
  compute the identity function. `--devlog` says so at the moment CR0.PG is set.
* **The privilege level is tracked, not enforced.** `iretq` now loads CS and SS
  and the CPL comes from CS's low two bits, so a guest dropping to ring 3 really
  runs at CPL 3, its `int 0x80` is checked against the gate's DPL, and the frame
  a handler reads says where the call came from. What is **not** modelled is the
  memory side: this machine does not translate pages, so ring 3 here is not
  *prevented* from reaching kernel memory. **A claim that a program is isolated
  still may not be made from a run here** — only a claim about what the CPU
  reported. Same shape of statement as NX being reported and not enforced.
* **Time is virtual and fixed.** Fifty million instructions are one second, so
  two runs of the same image print the same thing. A guest that times itself
  against a busy loop sees a constant machine speed, whatever the host is doing.
* **The IST switch and the 16-byte RSP alignment are untested**, for the same
  reason as the rule below: IRQ0's gate has no IST, krc emits nothing whose
  correctness depends on the alignment, and a mutation deleting either changed
  no witness result.
* **Port I/O is refused at CPL 3, and that is a DIVERGENCE from QEMU rather
  than a match.** `ring3fault gp` runs `out dx, al` from ring 3: QEMU raises
  `#GP` and ApexRift kills the program, while this machine has no exception
  delivery and so **halts and names the reason**. It is asserted on the stop,
  which is the only thing there is to assert. Before the check existed the run
  stopped on *"unmodelled port"* — which was luck, because that port happens
  not to be modelled; an `out` to the UART would have **succeeded from ring 3**.
  IOPL is not modelled and nothing needs it: ApexRift's `RFLAGS.IOPL` is 0.
* **The `int n` DPL refusal is unexercised.** The check is there and is the only
  thing stopping ring 3 entering an arbitrary vector — but every `int` any image
  here executes is `int 0x80`, whose gate is DPL 3 deliberately, so the *refusal*
  branch never runs. Inverting the comparison would change no row. Said here
  rather than left implied, and it is the same admission as the two above: a
  witness that made ring 3 attempt a DPL-0 vector would close it, and would have
  to assert on the emulator stopping rather than on parity, because QEMU would
  deliver a `#GP` the kernel then handles.
* **A 128-bit dividend stops the machine.** Every `div` krc emits is preceded by
  a zeroed RDX or a `cqo`, so the modelled case is the one that occurs.
* **The 32-bit-write-zeroes-the-upper-half rule is unreached** by any image krc
  produces, because its 64-bit output uses REX.W everywhere. The rule stays —
  it is the architecture's — and the source says it is untested.

## Interrupts, and what the witness proves

`tests/fixtures/x86_timer_witness.kr` runs under QEMU and here, and the
transcripts must match byte for byte. Every line is a count the machine had to
produce:

| line | value | what a wrong model prints |
|---|---|---|
| `ticks` | 5 | nothing: an EOI that does not clear ISR delivers one tick and hangs |
| `hlts` | 5 | 69428: a `hlt` that does not skip to the next tick spins through the idle instructions |
| `if_in_handler` | 0 | 1: delivery that leaves IF set |
| `if_after_iret` | 1 | 0: a frame whose saved RFLAGS is wrong |
| `masked_delta` | 0 | 1: a pending IRQ taken through a set mask bit |
| `pending_hlts` | 5 | 3: no STI shadow, so a pending tick is taken before the `hlt`, which sleeps for the next |
| `second_sti_ticks` | 2 | 1: a shadow on an `sti` that found IF already set. QEMU agrees with the SDM here, and so must this |
| `nested` | 0 | 1: an IRQ0 re-entering its own handler before EOI |

A tick that is known to be pending is arranged by polling the PIC's IRR through
OCW3, so the rows mean the same thing on QEMU's clock and on this one. A counter
store cannot observe the second-`sti` case, because it compiles to two
instructions and the tick lands between them; a `hlt` is one instruction.

The real kernel is still byte-identical to QEMU across its whole session with
interrupts on, and its `uptime` now moves: `0.19 s` after six `help`s, the
same on every run.

## The network, and what it does not claim

`--nic` exists so `arp` and `ping` run end to end through ApexRift's driver, ARP
cache, IP and ICMP under this emulator, and the session is compared with QEMU's
(round-trip times aside: QEMU's first ping says 10 ms or 0 depending on its own
scheduling, and this clock says 0). The gateway is **not** QEMU's slirp and does
not pretend to be. It answers an ARP request for 10.0.2.2 with a 64-byte reply
(the length slirp's arrives with through QEMU's card) and turns an ICMP echo
request to 10.0.2.2 into a checksummed reply. Everything else is dropped and
named under `--devlog`. No UDP, DNS or TCP result may be drawn from a run here.

Mutations of the card and the gateway were caught by the session: a transmit
descriptor never marked done (E186), a received one without DD (E188), an ICMP
reply with no checksum (E192), an unpadded ARP reply (42 bytes), a reply to the
wrong asker, and RAH without Address Valid. Two survived and are marked untested
in the source: RCTL.EN and the stop at RDT. ApexRift enables receive before any
frame can arrive and never fills 64 descriptors.

**`rdtsc` is modelled now, so it stopped being the unknown-opcode canary.** The
witness uses `int3`, which needs exception delivery, a different thing from the
hardware interrupts above and with no user here. The kernel needed `rdtsc` for
`ping`, and its jitter entropy measures a constant under this clock, which
`rng_jitter_spread()` reports.

## The flags

`--devlog` names every device access and every mode change the model *decided*,
on stderr, so stdout stays the guest's own output. `--trace` keeps the last 256
instructions and prints them on any stop, oldest first, so a fault arrives with
the path that led to it rather than only its coordinates.

## Three fidelity bugs a whole-session diff found

None were visible by reading the code. All three were found by comparing
transcripts, which is the argument for comparing whole sessions rather than
grepping for markers.

1. **The UART scratch register at offset 7 *is* the presence probe.** Returning
   zero told ApexRift there was no serial port; the kernel wrote its entire boot
   to the VGA text buffer while the emulator's transcript stayed empty and
   something polled the line status two million times.
2. **Offset 0 is two registers.** With DLAB set it is the divisor latch, not the
   transmitter — so the emulator emitted the baud divisor as a stray `^A` at the
   head of every transcript.
3. **CPUID register numbers are not register names.** `rax=0, rcx=1, rdx=2,
   rbx=3`, so EDX is 2. The NX bit went into 1, and the guest reported `NX:
   unsupported by cpu   stack: EXECUTABLE` — a security-relevant property of the
   machine decided by an instruction the emulator answered into the wrong place.

**A capability answered wrongly is worse than a stop**: the guest adapts to it
and carries on, and the difference surfaces somewhere unrelated much later.

## The privilege level, and the two doors into the kernel (2026-09-25)

Until this the machine had **one** ring, and the honest consequence was that
`ring3test` stopped on an unmodelled `0xCD` the moment the program made its
first call. Both of ApexRift's syscall doors now work here, byte-identically to
QEMU:

| door | what it needed |
|---|---|
| `int 0x80` | the `0xCD` opcode, a CPL, `iretq` loading CS/SS, and the TSS stack switch on a ring change |
| `SYSCALL`/`SYSRET` | `0F 05` and `0F 07`, `swapgs`, the STAR/LSTAR/SFMASK/GS_BASE/KERNEL_GS_BASE MSRs, **GS-relative addressing**, and CPUID `0x80000001` EDX bit 11 |

**The row that proves the CPL is real is `ring3fast user : 2`**, not `exit: 42`.
`sys_dispatch` counts a call as user by `cs & 3`, so an emulator that pushed a
kernel CS would report every ring-3 program's syscalls as the kernel's own —
every existing row green, and the machine wrong about the one thing the test is
asking. The exit code passes either way.

**`gs:` is the one segment that is not flat.** The other overrides stay ignored
because long mode forces their bases to zero; GS does not, and a SYSCALL entry
has no register to spare, so reaching its per-CPU block through `gs:` is the
only way the entry can be written at all. Ignoring the prefix turned
`mov gs:[0], rsp` into a write to address zero.

**The gate DPL is checked against the CPL on `int n`**, and it is the only thing
stopping ring 3 from entering any vector it likes. ApexRift's syscall gate is
DPL 3 deliberately and every other gate is DPL 0, so a program trying `int 14`
to fake a page fault must be refused — and a model that skipped the check would
let it through with every existing row still green.

## Left to do

Exception delivery (`#PF`, `#GP`) as something other than a stop, if an image
ever needs to *handle* one rather than merely not take it; and paging, if a guest
ever runs outside the identity map.

The devices the x86_64 gate needs are now all modelled: the block device as a
transitional virtio-blk-pci (`--disk`) and the framebuffer as QEMU's ramfb over
fw_cfg (`--fb`), each verified byte-for-byte against QEMU. What is left is the
exception/paging work above, not a device.

**Not this, any more:** this paragraph used to end "per-device decision logging
exists on the x86 side as `--devlog`, but the arm64 side still does not have it."
It does. `a64emu --devlog` emits 218 `[dev]` decisions on stderr for the smoke
fixture alone, and has its own section above. The claim was true when written and
nothing updated it when the arm64 side landed — which is the same way the
x86_64 item in a64emu's list above went stale.
