# USB on ApexRift

A CDC-ACM serial port, so a machine with no serial pads and no network — a
handset — has a wire out. The host opens `/dev/ttyACM0` and gets whatever the
console writes, with no protocol above it.

**Not adb.** adb's framing would ride on exactly the same two bulk endpoints and
buys nothing until there are several streams to multiplex. If that day comes it
sits on top of what is described here, not instead of it.

## The split, and why it is where it is

| layer | file | where it is proven |
|---|---|---|
| descriptors | `core/usb_desc.kr` | x86 gate, byte-exact vs `tools/gen_usbtest.py` |
| control requests | `core/usb_ch9.kr` | x86 gate, a real enumeration replayed |
| byte pipes | `core/usb_cdc.kr` | x86 gate |
| transport seam | supplied by the entry | — |
| the controller | `boards/begonia/mtu3.kr` | the handset, and only the handset |

Everything above the seam is byte layout and state machines, so it runs and is
tested on x86 where a failure is a line of output. That matters more here than
usual: an enumeration failure presents as *a silent device*, and on a machine
with no console the cause is equally likely to be a descriptor byte, a
mishandled request, or a controller register. Two of those three are settled
before the phone is involved, which is what makes a remaining failure
attributable to the silicon.

## What the device presents

Two interfaces, the classic `g_serial` shape:

- **Interface 0** — Communications, Abstract Control Model. One interrupt IN
  endpoint (`0x81`), which this device never sends on. The four CDC functional
  descriptors live here; the **Union** one is what binds interface 0 to
  interface 1. Without it the device enumerates cleanly and produces no tty.
- **Interface 1** — CDC Data. Bulk IN `0x82` and bulk OUT `0x02`.

`bDeviceClass` is `0x02` rather than `0xEF`/IAD: this device is only a serial
port, and the plain communications-class form has the most host implementations
behind it.

`bInterfaceProtocol` is `0x00`, **not** `0x01`. `0x01` announces a modem that
understands AT commands, and on Linux that invites ModemManager to open the port
and start typing `ATZ` at whatever is on the other end.

### Identity

`0x1209:0x0001` — pid.codes' prototyping identifier. **It must not ship.** The
alternative, picking a real vendor's VID and a plausible PID, is squatting: it
makes the host load *their* driver and makes our bugs look like their product's.

The serial number is a constant, which is a lie that costs later — Linux keys
`/dev/serial/by-id` on it, so two ApexRift machines on one host would fight over
the same path. It stays a constant until there is something unique to derive it
from; recorded here rather than hidden behind a plausible-looking value.

## MT6785 (begonia): the controller

From the handset's own device tree, `/soc/usb@11201000`:

| | |
|---|---|
| compatible | `mediatek,mt6785-mtu3`, `mediatek,mtu3` |
| `mac` | `0x11201000`, length `0x2e00` |
| `ippc` | `0x11203e00`, length `0x100` |
| interrupt | SPI `0x60` |
| PHY | `/soc/t-phy@11e40000/usb-phy@0` → `0x11e40000` |
| `maximum-speed` | **`high-speed`** |

`maximum-speed = "high-speed"` is the most useful line there: USB 2.0 only, so
the entire SuperSpeed/PIPE bring-up — most of the complexity in this IP — is out
of scope. The `usb@0` child node is the xHCI *host* role and is not used.

### Register map

**These offsets are facts about the hardware, transcribed with attribution.**
They come from Linux's `drivers/usb/mtu3/mtu3_hw_regs.h` (GPL-2.0), read at
`torvalds/linux` master. That file is *not* vendored into this tree and no code
is copied from it; what is recorded below is the addresses a register lives at,
which is what any datasheet would state and what MediaTek does not publish.

Two independent windows, each with its own base — the device tree gives them as
separate `reg` entries and they are **not** contiguous:

`ippc` at `0x11203e00`:

| offset | register | bits used here |
|---|---|---|
| `0x00` | `IP_PW_CTRL0` | `SW_RST` = bit 0 |
| `0x04` | `IP_PW_CTRL1` | `HOST_PDN` = bit 0 |
| `0x08` | `IP_PW_CTRL2` | `DEV_PDN` = bit 0 |
| `0x0C` | `IP_PW_CTRL3` | `PCIE_PDN` = bit 0 |
| `0x10` | `IP_PW_STS1` | `SYSPLL_STABLE` 0, `REF_RST_B` 8, `SYS125_RST_B` 10, `XHCI_RST_B` 11, `U3_MAC_RST_B` 16, `SLEEP_STS` 30 |
| `0x14` | `IP_PW_STS2` | `U2_MAC_SYS_RST_B` = bit 0 |
| `0x18` | `OTG_STS` | `VBUS_VALID` = bit 9 |
| `0x24` | `IP_XHCI_CAP` | U2 port count `(x >> 8) & 0xff`, U3 `x & 0xff` |
| `0x28` | `IP_DEV_CAP` | U3 device ports `x & 0xff` |
| `0x50` | `U2_CTRL_0P` | `PORT_DIS` 0, `PORT_PDN` 1, `PORT_HOST` 2, `OTG_SEL` 7, `VBUSVALID` 9, `FORCE_IDDIG` 11, `RG_IDDIG` 12 |
| `0x98` | `DEV_RST_CTRL` | `DEV_SW_RST` = bit 0 |
| `0xA0` | `HW_ID` | |
| `0xA4` | `HW_SUB_ID` | also `IP_TRUNK_VERS`: `(x >> 16) & 0xffff` |

`mac` at `0x11201000`, three sub-blocks at fixed offsets — device `0x0000`,
endpoint-control CSR `0x0800`, USB2 CSR `0x2400`:

| offset | register |
|---|---|
| `0x0000` | `LV1ISR` |
| `0x0008` / `0x000C` | `LV1IESR` / `LV1IECR` |
| `0x0080` / `0x0084` | `EPISR` / `EPIER` |
| `0x0100` | `EP0CSR` |
| `0x0110` / `0x0210` | `TX1CSR0` / `RX1CSR0` |
| `0x0300` | `FIFO0` |
| `0x0400` | `QCR0` |
| `0x0800` | `DEVICE_CONF` — `DEV_ADDR` bits 30:24, `SSUSB_DEV_SPEED` bits 2:0 |
| `0x0804` | `EP_RST` — `EP1_OUT_RST` bit 1, `EP1_IN_RST` bit 17 |
| `0x2404` | `POWER_MANAGEMENT` |
| `0x240C` | `DEVICE_CONTROL` |

### R7 — is the IP powered at handover? **Answered 2026-08-24: no.**

Measured on the handset, identical across two boots:

| register | value | decode |
|---|---|---|
| `pw ctrl0` | `10411021` | `IP_SW_RST` = **1** — the IP is held in software reset |
| `pw ctrl1` | `00000001` | `IP_HOST_PDN` = **1** |
| `pw ctrl2` | `00000001` | `IP_DEV_PDN` = **1** — the device domain is powered down |
| `pw sts1` | `00000000` | `SYSPLL_STABLE` 0, every reset-release bit 0 |
| `pw sts2` | `00000000` | `U2_MAC_SYS_RST_B` 0 — the USB2 MAC is in reset |
| `u2 ctrl0p` | `0000004f` | `PORT_DIS` 1, `PORT_PDN` 1, `PORT_HOST` 1, plus bits 3 and 6 |
| `otg sts` | `00000000` | `VBUS_VALID` 0 — the block is in reset, so this is not evidence |
| `dev conf` | `00000000` | the `mac` window reads 0, consistent with the IP in reset |
| `hw sub id` | `00000000` | see below |

So LK leaves MTU3 in software reset with both power domains down and the U2
port disabled — what a bootloader that brings USB up *only* to enter fastboot
would do. `mtu3.kr` starts from nothing.

Bits 3 and 6 of `U2_CTRL_0P` are set and are **not named** in
`mtu3_hw_regs.h`. Recorded as unknown rather than guessed at.

**The control I designed for this probe was the wrong control, and the
measurement is what said so.** The plan was: `hw sub id` is a fixed IP
identifier, so a zero there means reads are not landing and every other row is
meaningless. It read zero — and the rows around it are `10411021`, `1`, `1` and
`4f`, four *different* structured values. A dead window returns all-zeros or
all-`f`s uniformly; it cannot invent four distinct plausible bit patterns. The
window was alive and the control was simply a poor one.

The real control was already present and unplanned: the **diversity** of the
reads. That generalises better than a magic value — it needs no prior knowledge
of what any register should contain.

`hw sub id` reading zero then needs no second theory: an IP held in reset reads
its ID registers as zero. That makes it a free validation of this whole table —
after `IP_SW_RST` is cleared it should become non-zero, and if it does, the
register map is confirmed by the hardware rather than by a header.

### Bring-up, therefore

1. clear `IP_SW_RST` (`ippc + 0x00` bit 0)
2. clear `IP_DEV_PDN` (`ippc + 0x08` bit 0); leave `IP_HOST_PDN` set — the xHCI
   host role is not used
3. `U2_CTRL_0P` (`ippc + 0x50`): clear `PORT_DIS` and `PORT_PDN`, clear
   `PORT_HOST` for device mode
4. poll `IP_PW_STS1` bit 0 `SYSPLL_STABLE` and `IP_PW_STS2` bit 0
   `U2_MAC_SYS_RST_B`
5. re-read `hw sub id` — non-zero confirms the map
6. then the device registers in the `mac` window

`begonia.kr` reads those registers and prints them on every boot, before the
crash record's warm-reset ladder.

**It used to run after the ladder**, because a read of a clock-gated MMIO block
on this SoC can hang the bus rather than return garbage, and after the ladder a
hang could not stop the resets. That protection was worth having exactly once
and it has been spent: the record's survival is measured, so the ladder has no
result left to protect. The cost of the old order was real — the ladder stops
only at boot 4, so the USB rows did not appear until three self-resets had gone
by, which is exactly what happened on the first flash carrying them.

### Stage A — power-up. Measured 2026-08-24, and it works.

`mtu3_power_up()` clears `IP_SW_RST`, clears `IP_DEV_PDN`, clears `PORT_DIS`,
`PORT_PDN` and `PORT_HOST` in `U2_CTRL_0P`, then waits for the two status bits.
On the handset:

| row | before → after | meaning |
|---|---|---|
| `ctrl0` | `10411021` → `10411020` | `IP_SW_RST` cleared; the write landed |
| `ctrl2` | `00000001` → `00000000` | `IP_DEV_PDN` cleared |
| `u2ctrl` | `0000004f` → `00000048` | bits 0/1/2 cleared, 3 and 6 preserved |
| `sts1` | `00000000` → `00003d0f` | `SYSPLL_STABLE` 0 ✓, `REF_RST_B` 8 ✓, `SYS125_RST_B` 10 ✓, `XHCI_RST_B` 11 ✓; `U3_MAC_RST_B` 16 still 0, correct for an HS-only part |
| `sts2` | `00000000` → `00000001` | `U2_MAC_SYS_RST_B` — USB2 MAC out of reset |
| spins | — | **0 and 0** — both bits were set by the first read after the writes |

**THE PLL LOCKS WITH NO PHY INITIALISATION.** `t-phy@11e40000` is deliberately
untouched and `SYSPLL_STABLE` came up in zero spins anyway. This was the largest
unknown in the controller work — porting `phy-mtk-tphy` is days of undocumented
effort — and it is now measured as unnecessary for the PLL. It may still be
needed for signal quality or for VBUS detection; what is settled is that the
clock tree comes up without it.

**IT WAS NEEDED FOR VBUS DETECTION, AND THE ANSWER IS ONE BIT (2026-09-06).**
The sentence above stood for months because every boot anyone tested had a cable
in it. The preloader uses USB for its own download mode, so a power-on WITH a
cable leaves a configured PHY behind and ApexRift inherits it. A power-on with
no cable leaves nothing to inherit, and that boot could never afterwards see a
cable being plugged in: the host logged nothing at all — not a failed
enumeration, not a descriptor timeout — however long it was left.

Measured by reading the same register on two boots of the same image:

| `USBPHYACR6` at `0x11e40318` | boot | USB |
|---|---|---|
| `0x00100442` | cable present at power-on | works |
| `0x00900442` | no cable at power-on | dead, permanently |

One bit: **23**, `PA6_RG_U2_BC11_SW_EN`, the Battery Charging 1.1 detection path.
While it is set the charger-detection circuit owns D+/D−, so the transceiver is
not driving the bus and there is no device for a host to find. `phy-mtk-tphy`
clears it in the same statement that enables the VBUS comparator, commented
"DP/DM BC1.1 path Disable". `mtu3_phy_u2_power_on` now does both.

**THE COM BLOCK IS AT `+0x300`, NOT AT THE NODE BASE.** The first attempt applied
the driver's offsets straight to `0x11e40000`; every readback was `0x00000000`,
which is indistinguishable from a disproved theory and was actually a write into
nothing. Dumping the window on a boot where USB works settled it — `0x11e40000`
holds `0x1e1e1900`, `+0x18` holds zero, and the real U2 COM registers are
`SSUSB_SIFSLV_V2_U2PHY_COM` further on. **Read back every PHY write**: on a part
with no public datasheet, a silent no-op looks exactly like a refuted hypothesis.

Seven fixes were attempted at the controller and MAC layers first — bouncing
`SOFT_CONN`, restoring the forced PHY bits, polling a re-attach, forcing
`VBUSVALID`, replaying the whole bring-up, clearing the forcing so phase 1 ran
in hardware mode — and all seven failed, one of them 233 consecutive times. They
were all correct operations on a correctly configured controller attached to a
bus it was not permitted to drive. **When a host sees NOTHING — no enumeration
attempt at all, rather than a failure — suspect the layer below the one that
looks broken.**

**THE MAP IS CONFIRMED, AND NOT BY THE WITNESS THAT WAS CHOSEN FOR IT.**
`hw sub id` read `00000000` again, so the planned test — "clear the reset and
the ID goes non-zero" — failed a second time. The confirmation is causal and
much stronger: three registers were WRITTEN at documented offsets and read back
exactly the documented bit changes, and two status registers went from all-zero
to documented patterns *as a consequence*. Proof by action, not by constant.

That is twice in one session that a single magic value was picked as the witness
while the surrounding evidence carried the weight instead (see R7's `hw sub id`
above). **The general lesson for probes in this tree: prefer a witness that
depends on an ACTION you took over one that depends on a value you expect.** An
expected value tests your assumption about the value as much as the thing you
meant to test.

Why `hw sub id` is zero is unknown — MT6785's IPPC revision may not implement
`0xA0`/`0xA4`. It no longer matters and is not worth a flash cycle to chase.

### Open

- **`OTG_STS` = `04000400`.** Bits 10 and 26 set, and bit 9 `SSUSB_VBUS_VALID`
  **clear**, with the cable plugged into a host. Device-mode VBUS detection may
  need `OTG_SEL` (bit 7) or `FORCE_IDDIG` (bit 11) in `U2_CTRL_0P`, or this IP
  revision may report it elsewhere. Recorded rather than guessed at; nothing
  should depend on VBUS until it is understood. **Worked around, still not
  explained:** when a plain connect sees no host, `mtu3_connect`'s phase 2
  (f224014) forces `OTG_SEL | VBUSVALID | FORCE_IDDIG | RG_IDDIG` in
  `U2_CTRL_0P`; the hostless dead-port half was BC1.1 (c28379e, above).
- **Bits 1, 2, 3, 12, 13 of `IP_PW_STS1`** are set and unnamed in
  `mtu3_hw_regs.h`.
- **Bits 3 and 6 of `U2_CTRL_0P`** are set and unnamed. Preserved on write.
- **The `mac` window is still unconfirmed.** `DEVICE_CONF` reads `00000000`,
  which is the CORRECT value for an un-enumerated device — `DEV_ADDR` 0 and
  speed 0 — so it is not evidence either way. Stage B settles it. **Settled:**
  Stage C enumerated through it (6e9de19).

### Stage B — what it needs

`POWER_MANAGEMENT` (`mac + 0x2404`): `SUSPENDM_ENABLE` bit 0, `HS_ENABLE` bit 5,
`SOFT_CONN` bit 6 — the D+ pull-up, which is what makes a host notice a device
at all. `DEVICE_CONTROL` (`mac + 0x240C`): `DC_SESSION` bit 0.

### Stage B — connect. Measured 2026-08-24, and the host sees us.

`mtu3_connect()` sets `DC_SESSION`, then `SUSPENDM_ENABLE | HS_ENABLE`, then
`SOFT_CONN`. It answers no descriptors on purpose: the question is not whether
the device works but whether the **wire** works — pull-up, chirp, high-speed
handshake, bus reset — none of which can be tested on x86.

From the host's own kernel log:

```
usb 1-5.4: USB disconnect, device number 26           <- fastboot going away
usb 1-5.4: new high-speed USB device number 27 using xhci_hcd
usb 1-5.4: device descriptor read/64, error -110
usb 1-5.4: new high-speed USB device number 28 using xhci_hcd
usb 1-5-port4: attempt power cycle
```

**`new high-speed USB device`** is the result. The host detected the pull-up,
drove a bus reset, and completed the high-speed chirp. That confirms the PHY,
the pull-up, 480 Mbit signalling and the MAC — with `t-phy@11e40000` still
untouched. It also confirms the ordering: `HS_ENABLE` must be set **before**
`SOFT_CONN`, because high speed is negotiated by chirping during the bus reset
that follows attach. A device that pulls up first comes up full speed, which is
a working device with the wrong descriptors — this configuration advertises
512-byte bulk endpoints, which are illegal at full speed.

**`error -110` is `ETIMEDOUT`, not `-71` `EPROTO`**, and the difference is the
whole point. The host sent `GET_DESCRIPTOR` and nothing came back. A protocol
error would mean we answered badly; a timeout means we did not answer, which is
exactly what a device with no EP0 handler should look like.

The repeated attaches are the crash record's reset ladder — each boot
re-asserts the pull-up, so the host sees a fresh device — and `attempt power
cycle` is the host giving up after three tries.

**The host is a better observer than the panel here.** It is an independent
implementation, written by somebody else, reporting on the parts of the stack
this tree cannot see. One line of its log carries more than a screen of
register dumps. Note it needs `dmesg`, which is root-only on the development
machine (`kernel.dmesg_restrict = 1`).

### Stage C — what is left

Everything below the descriptor layer is measured working. What remains is
software that already exists and is already proven: `core/usb_ch9.kr` answers
every request in a replayed Linux enumeration byte-for-byte in the x86 gate.
Stage C is the wiring:

- poll `EPISR` bit 0 (`EP0ISR`) and `EP0CSR` bit 17 (`EP0_SETUPPKTRDY`)
- read the 8 SETUP bytes from `FIFO0` (`mac + 0x300`)
- hand them to `usb_ctrl_setup()`
- write the reply back to `FIFO0`, then `EP0_TXPKTRDY | EP0_DATAEND`
- on a stall, `EP0_SENDSTALL` (bit 25)
- after the status stage of SET_ADDRESS, write `DEV_ADDR` into `DEVICE_CONF`
  bits 30:24 — `usb_ctrl_status_done()` already holds the address pending for
  exactly this reason

### Stage C — EP0. Four flash cycles, three wrong fixes, one diagnosis.

**Status: the fix is written and UNVERIFIED.** It has never been on the handset.
Everything below the fix is measured; the fix itself is a hypothesis with good
evidence behind it and nothing more until it boots. **(Since VERIFIED on the
handset — see the next section: `hist` shows `8006`.)**

What is measured and solid: SETUP packets reach the endpoint and are parsed
correctly. The sticky `EP0CSR` accumulator came back `008a0440` — bit 17
`SETUPPKTRDY` set — and the request history showed `SET_ADDRESS` decoded, which
is exactly what an xHCI host sends first.

**The diagnosis, and the instrument that produced it.** Three fixes failed
before there was any way to see what the host asked *next*. A four-entry request
history was added, and it read:

```
hist  0005  0005  0005  0005
```

`SET_ADDRESS`, four times, nothing else, ever. That is not a device failing to
answer. It is a device that answers, is addressed, and then cannot hear the host
at the address it was just given — so the host gives up, resets, and addresses
it again, forever.

**Root cause: `DEV_ADDR` was written after the status stage instead of before.**
The hardware latches the new address when the status handshake *completes*. The
vendor driver writes `DEVICE_CONF` inside the SETUP handler and only then calls
`ep0_do_status_stage()`. Writing it afterwards puts the value in a register the
controller has already stopped consulting: the handshake goes out at the old
address, the host moves to the new one, and the device stays deaf on 0.

**The three fixes that failed, and why they were reasonable and still wrong:**

| attempt | difference from the reference | outcome |
|---|---|---|
| `EPIESR` enable missing | real — `mtu3_ep0_setup()` does two things and only one was implemented | no change |
| EP0 configured at init, not after bus reset | real — the vendor calls it from the *link* ISR, and CSRs reset when the port is disabled | no change |
| `EPISR` never write-1-cleared | real — the vendor clears it at the top of every EP0 ISR, and the panel showed it stuck at 1 | no change |

Every one of those was a genuine difference from the reference implementation.
None was the bug. **That is the lesson worth keeping: a real difference from a
reference is not evidence that you have found the defect.** Three of them in a
row failing was the signal to stop diffing registers and go get an observable
that discriminated between hypotheses — which took one flash and answered it
outright.

The three changes are kept. They are correct, they match the reference, and two
of them are latent defects that would surface later.

**What the instrument should have been from the start.** Every reading before
the request history was a scalar: a count, a register, a flag. None of them
could distinguish "never asked" from "asked once and then ignored", which was
the actual question the whole time. A sequence beats a scalar when the failure
is about what happened *next*.

**Also fixed alongside:** `mtu3_c_addr` was not reset on bus reset. The hardware
clears its half — the panel showed `DEV_ADDR` back at 0 — so a host reassigning
the *same* address would find the `DEVICE_CONF` write skipped as redundant.

### Stage C, second defect — the IN data phase never reaches the host

**Where the last flash left it, measured:** the `DEV_ADDR`-before-status fix is
now VERIFIED on the handset — `hist` shows `8006` (`GET_DESCRIPTOR`), which
only happens after a completed SET_ADDRESS, so the device is addressed and its
status-stage ZLP transmits. The host then times out on the first read with a
data stage: `device descriptor read/8, error -110`. `stall 0`, `t/o 0`.

**One "established" fact was vacuous, and it was the load-bearing one.**
"`TXPKTRDY` clears after every packet, so the controller accepts and clocks out
each packet we queue" — false as an inference. `mtu3_ep0_wait_clear` returned
success both when a packet was clocked out and when the `TXPKTRDY` write never
latched: a bit that was never set reads clear on the first poll, and the spin
count was discarded. It also cannot be true alongside the `-110`: a packet the
controller accepted, transmitted, **and had ACKed by the host** is a packet the
host received. One of the two readings had to be a misreading, and it was ours.
Everything observed — clean timeout rather than protocol error, no stalls,
instant "success" from the wait — fits a `TXPKTRDY` write the controller
silently ignored, leaving the device NAKing the entire IN data phase.

**The prior hypothesis (ack must complete before the data phase, vendor defers
to a later interrupt) is REFUTED on its stated mechanism.** Read end to end,
the vendor does *not* defer the first data packet: `ep0_read_setup()` acks
`SETUPPKTRDY|DPHTX` and returns into `ep0_handle_setup()`, which delegates to
the gadget driver *synchronously*; the composite framework calls
`usb_ep_queue` → `ep0_queue`, and `ep0_queue` — "sequence #1, IN ... start
writing the data" — calls `ep0_tx_state()` in the same interrupt pass. Only the
*subsequent* packets and the final `DATAEND` are interrupt-driven, and our
polled equivalents mirror those exactly.

**The full audit found no structural difference left.** Compared write-for-
write against both mainline `mtu3_gadget_ep0.c` and the begonia device's own
vendor kernel (`xiaomi-begonia-dev/android_kernel_xiaomi_mt6785`, whose EP0
register bits and sequence are identical to mainline's): ack write, FIFO write
widths, arm write, wait, `DATAEND` — isomorphic. Also eliminated: ch9 layer
(wLength truncation correct), MMIO attributes (peripheral GiB is
Device-nGnRnE, so no write gathering/reordering), transport init (pure
software), poll cadence (each request is serviced synchronously inside one
call; enumeration falls inside the 4M-round pump burst).

**What survives is the one dimension the references never exercised: time.**
In every working implementation, microseconds of gadget-framework code separate
the `SETUPPKTRDY` ack from the first FIFO/`TXPKTRDY` access. Our polled path
issued them ~200ns apart. If the controller needs that window to retire the
SETUP phase and arm the data phase — ignoring a `TXPKTRDY` (or dropping FIFO
writes, or not yet exposing `DPHTX` in the read-back that our read-modify-write
then clears) issued inside it — every observation follows. This is a
hypothesis, not a measurement; the current change is built so the flash is a
measurement whichever way it goes.

**The change (in `boards/begonia/mtu3.kr`):**

- `mtu3_ep0_ack_settle()` — after the IN ack, poll `EP0CSR` until
  `SETUPPKTRDY` reads clear, with a floor of 32 reads (a few microseconds; the
  vendor-equivalent gap) so the timing hypothesis is exercised even if the bit
  clears instantly. Records the clear index.
- Every data-phase write ORs `EP0_DPHTX` explicitly instead of trusting the
  read-back to preserve it.
- Instruments, painted on the free columns of the `hist` row:
  - `a` — max poll index at which `SETUPPKTRDY` first read clear after an ack
    (0 = instant; the wait cap = the controller never retired it).
  - `m` — sticky OR of `EP0CSR` read immediately after each `TXPKTRDY` write.
    `0x00040000` present = the arm latched at least once; absent = the
    controller refused the write, the settle window is real but bigger than
    the floor.
  - `w` — max poll index at which `TXPKTRDY` read clear after arming.
    Hundreds+ = a real transmission that waited for the host's IN token;
    0 = the bit was never observed set.

**What to read on the next flash:** if enumeration completes, done — and `a`
says how long the window actually is. If it still fails: `m` without bit 18
means the arm is refused beyond the floor (raise the floor / find the gating
state); `m` with bit 18 and `w` in the hundreds means the packet genuinely
transmitted and the defect moves to the FIFO write path (bytes not landing),
which is the remaining suspect the panel cannot see — at that point the next
instrument is reading the FIFO back or the host-side capture, not another
sequence guess.

### Stage C, the flash that answered — and the table above read wrong

**The reading (handset, 2026-08-27):** `hist` briefly showed the descriptor
request then fell back to `0005`; `a 0`; `m 00900440`; `w 0`.

Two hypotheses died and the defect surfaced, but not down the branch the table
predicted:

**The timing/settle hypothesis is dead, measured.** `a 0` — SETUPPKTRDY
retires on poll 0, the 32-read floor ran anyway, nothing changed. The settle
machinery is removed; this paragraph is its tombstone.

**The table's "`m` without bit 18 = arm refused" branch was an overclaim.**
`m = 00900440` has FIFOFULL (23) and DPHTX (20) set and TXPKTRDY (18) absent
~200ns after writing it — but grepping both reference kernels shows **neither
ever reads `EP0_TXPKTRDY` back, anywhere**. They write it and then gate all
progress on `EP0_FIFOFULL` reading clear (`mtu3_ep0_isr`, TX state). On this
IP bit 18 is a write-strobe with no readback, so its absence carries no
information — and `w 0` is the same non-reading, one level deeper than the
`t/o 0` vacuity already caught. FIFOFULL, meanwhile, does **not** mean "64
bytes used": the vendor's only use is "a packet is resident, do not load
another / not done yet". An 8-byte reply setting it is the expected signature
of a loaded, untransmitted packet — not accumulation (there is no SETUP-time
flush to skip; `EP0_RST` exists in the header and is used by neither kernel).

**What the reading actually says, and the real defect:** the FIFO write lands
(FIFOFULL set), the direction holds (DPHTX set) — and because the TXPKTRDY
"wait" passed instantly on a bit that never reads back, **`EP0_DATAEND` was
being written microseconds after the SETUP, with the reply still sitting in
the FIFO.** The vendor writes DATAEND only in the ISR's TX_END arm, on the
interrupt that fires *after* the packet drains. Ending the data phase with the
packet still queued is a sequence no reference implementation ever executes,
and it explains the whole shape: no-data requests work (their DATAEND rides
the SETUP ack — the one legal early form, which *is* the status stage), while
every transfer with a data phase dies without a stall or protocol error.

**The change:** `mtu3_ep0_wait_clear(TXPKTRDY)` is replaced by
`mtu3_ep0_wait_drain()`, which polls `EP0_FIFOFULL` — the vendor's own
completion observable. DATAEND is written only after the final packet has
drained, and *not at all* on a drain timeout. This also fixes the latent
multi-packet corruption: the old vacuous wait would have overwritten the FIFO
on the 67-byte configuration descriptor. Panel cells: `a` is replaced by `d`
(sticky OR of EP0CSR just after each DATAEND write — post-drain state); `m`
keeps its meaning with bit 18 reclassified as noise; `w` is now the FIFOFULL
drain spin count.

**What to read on the next flash:**

- Enumerates: done. `w` in the hundreds+ documents the real drain time; keep
  the number.
- Still fails, `w` at the cap with `t/o` climbing: the packet is loaded and
  armed and the controller never transmits it. That is the end of what EP0CSR
  can say — the panel cannot distinguish "MAC never saw an IN token" from
  "MAC refused the queue". The next instrument is not another EP0 sequence:
  either a host-side capture (usbmon timestamps of the IN/NAK pattern against
  the panel's arm time) or watching `EPISR`/`SETUPENDISR` latch during the
  window to see whether the controller thinks the transfer was aborted.
- Still fails with `w` in the hundreds (packet drained, host still times out):
  contradiction between the two observers again — at that point suspect the
  drain reading, and only a host-side capture can arbitrate.

One loose end worth one glance at the photo: the history read `0006`, not
`8006`. If that is a transcription slip, ignore this. If the panel genuinely
painted `0006`, then `bmRequestType` parsed as `0x00` — a SETUP byte
misread — and that is a different, *earlier* defect the drain fix does not
touch.

### Stage C — ENUMERATION WORKS (handset, 2026-08-27)

The drain fix was flashed and the host enumerated the device completely:

```
usb 1-5.4: new high-speed USB device number 30 using xhci_hcd
usb 1-5.4: New USB device found, idVendor=1209, idProduct=0001, bcdDevice= 1.00
usb 1-5.4: Product: ApexRift CDC-ACM console
usb 1-5.4: Manufacturer: ApexRift
usb 1-5.4: SerialNumber: 000000000001
cdc_acm 1-5.4:1.0: ttyACM0: USB ACM device
```

That is the whole of chapter 9, not a partial read: device descriptor,
configuration descriptor (the 67-byte multi-packet one, which the old vacuous
wait would also have corrupted), and all three string descriptors. Linux then
bound its own `cdc_acm` driver and created `/dev/ttyACM0`. The diagnosis is
confirmed by the strongest available evidence — the host's own USB stack, which
has no knowledge of our theory of the bug.

**The defect, stated once more for the record:** `EP0_DATAEND` was ending the
data phase while the reply was still resident in the FIFO, because the wait
that should have separated them polled `EP0_TXPKTRDY` — a bit this IP never
exposes to a reader, so the wait returned instantly on every packet.

**Verified in the vendor source rather than inferred.** In
`mtu3_gadget_ep0.c`, `EP0_TXPKTRDY` occurs exactly once outside the header
(`:597`, a write; its own comment calls it a trigger for the "txpktrdy cleared"
irq, not a status). `EP0_FIFOFULL` occurs exactly once (`:733`), and it is
precisely the TX completion gate. `EP0_DATAEND` has four sites and none of them
contradicts this: `:162` is the no-data status stage (`SETUPPKTRDY|DATAEND`
together — confirming the "rides the ack" reading), `:315` is a read-poll in
test mode, `:545` is `ep0_rx_state` and fires only after the last packet has
*arrived*, and `:747` is the TX path's sole write, inside
`case MU3D_EP0_STATE_TX_END`, reachable only from the FIFOFULL-gated interrupt.
`:588–593` completes the picture: the vendor enters `TX_END` *before* arming the
last packet, so DATAEND necessarily lands on the following interrupt.

**Correction to the audit section above.** It claims the comparison was made
against "both mainline `mtu3_gadget_ep0.c` and the begonia device's own vendor
kernel", and cites two line numbers as if from two trees. Only one source tree
was ever on disk; the two citations are two lines of the same file. The
technical conclusions are unaffected — they were re-derived directly from that
file, site by site, above — but the corroboration was single-source and the
paragraph should not have implied otherwise.

**The `0006` loose end is closed as a misreading.** It could only have been a
`bmRequestType` of `0x00`, which would have prevented exactly the enumeration
that now succeeds against unchanged SETUP-parsing code. Nothing to chase.

**What this does NOT do: carry a single byte.** There is no bulk endpoint code
in `mtu3.kr` — no `EP1`, no `TXCSR`/`RXCSR`, no call to `usb_cdc_tx_take` or
`usb_cdc_rx_put`. The host has bound `cdc_acm` and is polling bulk IN; nothing
answers, so `/dev/ttyACM0` opens and stays silent. `core/usb_cdc.kr` has held
both byte pipes since Stage A and is gate-proven; what is missing is only the
controller half that moves them. That is the next stage, and the console is
unusable until it exists. **(Stage D, below, built it: 246f9cb.)**

### Stage D — THE CONSOLE CARRIES BYTES (handset, 2026-08-28)

Bidirectional bulk transfer works. Captured on the host with usbmon, which is
the wire itself rather than anything this tree reports about itself:

```
C Bi:1:034:2 0 47 = 2d2d2065 7030202d 2d0d0a...   "-- ep0 --\r\n..."
C Bi:1:034:2 0  1 = 41                             "A"
C Bi:1:034:2 0  1 = 70                             "p"
C Bi:1:034:2 0 41 = 65785269 66742066 ...          "exRift on begon..."
S Bo:1:034:2 -115 3 = 41420d                       "AB\r" outbound
```

and the round trip, three times including one crossing a packet boundary:

```
$ printf 'HELLO\r' > /dev/ttyACM0   ->   HELLO\r came back
```

**BULK IS DMA-ONLY ON THIS IP, WHICH IS WHY THIS STAGE IS A DMA DRIVER.**
`U3D_FIFO0` is the only CPU-visible FIFO port; `mtu3.h` defines
`MU3D_EP_TXCR0(epnum)` and friends but no `USB_FIFO(epnum)`. Per-endpoint
FIFOs are internal RAM that software can only *place*, via the FIFOADDR field.
The vendor sets TX_DMAREQEN/RX_DMAREQEN unconditionally and has no PIO path for
a non-zero endpoint. So bulk data moves through QMU, a descriptor engine
walking 16-byte GPDs in DRAM, polled here on the GPD's Hardware-Own bit because
this board installs no exception vectors.

**The DMA window is Device-nGnRE and is the top of our own heap.** DRAM here is
Normal write-back, so descriptors could sit in dirty lines the engine never
sees and received bytes could be shadowed by stale clean lines. Cache
maintenance is the alternative and it is unforgiving: a speculative fetch
between an invalidate and the read silently reintroduces the stale line. One
Device block removes the class. It came out of begonia_heap.kr's window (16 MiB
-> 14 MiB) rather than from a fresh address, because an unused-*looking*
address on this handset is how you find TEE-reserved DRAM and reset the SoC.

**Three defects, and only the third survived to hardware.**

*Caught in review, would have wasted the flash:* the two-GPD ring never
advanced. `qmu_done_tx` completes descriptors from `dequeue` up to but
EXCLUDING the one TQCPR names, so the engine parks on the *next* descriptor;
the vendor's `mtu3_prepare_tx_gpd` writes into `ring->enqueue` and then
advances it. The first version always re-armed GPD0 and cleared GPD1, handing
the engine a permanently software-owned descriptor to sit on. Exactly one
packet per direction would ever have moved, with `rdy 1`, ACTIVE latched and
`tp 1` on the panel -- alive-looking and dead.

*Also caught in review:* no barrier between the descriptor stores and the QMU
kick. Device-nGnRE forbids reordering to the SAME peripheral; the GPDs are in
DRAM and the kick goes to the controller, two different slaves with nothing
ordering them. This is invisible in the reference because Linux `writel()` is
`dsb(st); str` -- the vendor carries the barrier on every register write. Stage
C never needed it: EP0 is PIO to one peripheral, so there is no second party.

*Found on hardware, by the panel:* the FIFO regions overlapped.
`ep_fifo_alloc` multiplies by `(slot + 1)`:

```
num_bits      = DIV_ROUND_UP(maxp, 512) = 1
fifo_seg_size = num_bits * 512          = 512
num_bits      = num_bits * (slot + 1)   = 2     <-- this
fifo_size     = num_bits * 512          = 1024
```

FIFOSEGSIZE describes one packet slot; the endpoint RESERVES (slot + 1) of
them. With slot 1 a 512-byte bulk endpoint owns 1024 bytes. TX at 512 spanned
512-1535 and RX at 1024 spanned 1024-2047 -- overlapping by half a kilobyte.
The handset reported it precisely: `tp 2 tb 820` (the whole boot log completed
through the TX descriptors and never reached the host) alongside `rp 40 rb 40`
-- forty one-byte receptions the host had never sent, TX payload bleeding
through FIFO RAM that RX also owned. Layout now TX 512-1535, RX 1536-2559,
notify 2560-3071, which does not overlap under either allocation scheme.
Measured `cap 00000808 00002000 00002000`: 8 TX and 8 RX endpoints, 8192 bytes
of FIFO each way, so 3072 fits with room over.

**THE PANEL IS CONTENDED AND THE COUNTERS HAVE LEFT IT.** The touch loop paints
a 10x10 rect at whatever coordinate a contact reports, anywhere on screen, so a
finger -- or one of this handset's ghost touches -- lands on a glyph and turns
a digit into a tombstone. That happened while reading these very counters and
cost a round of guessing at numbers nobody could read. Typing `d` on the
console now dumps them as text (`diag` since the shell landed, 934d5c4). This was flagged in review as "visual-check
only" and waved off; it was not cosmetic.

**What is not done.** The echo is a proof, not a shell -- it moves one byte per
main-loop iteration, and that loop also does an SPI touch read, so throughput is
poor and a long paste outruns it. read_line and the command loop were the next
stage, and are done: a shell on the cable, `beg_sh_feed` (934d5c4). EP1, the CDC notify endpoint, is configured so it NAKs and is never
armed: nothing is ever sent on it.

### How to read this console without fooling yourself

The transport worked for three test rounds that reported nothing, and every one
of those failures was on the HOST side. Both traps are ordinary Unix behaviour
and neither announces itself:

**1. `stty -F /dev/ttyACM0` OPENS THE PORT, AND CLOSING IT DISCARDS WHAT
ARRIVED.** Opening the tty is what makes cdc_acm submit its IN URBs, so the
device's buffered output is delivered to *that* opener -- and `stty` exits
immediately, taking the data with it. A `cat` started afterwards finds the ring
already drained and sits there looking like a dead link. Apply termios settings
through an fd you are going to keep:

    exec 3<>/dev/ttyACM0
    stty raw -echo clocal 115200 <&3

**2. `head -c N` AND `dd` BUFFER, AND `timeout` KILLS THEM BEFORE THEY FLUSH.**
stdio is block-buffered onto a pipe, so a 49-byte reply sits in a 4 KiB buffer
that SIGTERM discards. `cat` uses read/write directly and does not do this:

    timeout 6 cat <&3 > /tmp/out &

**3. WHEN THE TWO DISAGREE, BELIEVE usbmon.** It is the wire, and it is not
subject to either trap:

    modprobe usbmon
    cat /sys/kernel/debug/usb/usbmon/1u | grep ":036:"     # bus 1, device 036

`C Bi:1:036:2 0 47 = ...` is a completed bulk IN of 47 bytes -- the device
transmitted. If that line is present and your terminal is empty, the defect is
in the reading, not in the device. That is what happened here, twice, and the
second time cost a flash cycle spent hunting a regression that did not exist.

**4. `d` ON THE CONSOLE DUMPS THE COUNTERS** (the shell command `diag` since
934d5c4). Verified on the handset:

    tp 11        tb 1371      rp 43     rb 47     drop 0
    tc 21000200  rc 20020200
    tk 42e00010  rk 42e00110  tq 00008000  rq 00008000

`drop 0` is the CDC ring reporting it never overwrote unread output. `tk`/`rk`
alternating between ...00 and ...10 is the engine walking both descriptors,
which is the reading that would have exposed the one-packet ring bug.

### The console is the diagnostic channel now

`diag` (originally `d`) dumps the whole panel as text: EP0 counters, bulk/QMU state, PHY registers,
crash record, touch. Captured to a file on the host and committed under `diag/`.

The framebuffer is the fallback, not the primary, and the reason is structural
rather than aesthetic: the touch loop paints a 10x10 rect at whatever
coordinate a contact reports, ANYWHERE on screen, so a finger -- or one of this
handset's ghost touches -- lands on a glyph and the digits run together. Two
rounds of this investigation were spent reading numbers off a photograph that
could not be read, and one of those rounds produced a wrong conclusion.

**The boot log had every label and no values, and that took a second flash to
notice.** `beg_kv` mirrored its LABEL through beg_line and painted its VALUE
with a bare `fb_text`; six more sites did the same by hand. Over the wire that
reads:

    boot seq
    hw sub id
    touch: chip id

which looks like a complete log and says nothing. `beg_kv` and the new
`beg_line_v` now emit "label value" to the console and keep the panel's two
columns, so each side is formatted for what it is. Anything added later that
paints a value straight to the framebuffer will silently reintroduce this.

First full capture, in `diag/`:

    setups 17   addr 40      devconf 28000003   drainspin 813
    rdy 1       tp 9         tb 1970            txqueued 465   dtr 1
    rp 44       rb 44
    epinfo 00000808   txfifosz 00002000   rxfifosz 00002000

`drainspin 813` is the FIFOFULL wait reaching 813 polls -- a genuine
transmission waiting on the host's IN token, which is what that instrument was
built to show and what the vacuous `t/o 0` never could.

### Resolved: the "phantom RX receptions" were the host echoing us

**They were never a device defect, and the entry that used to sit here calling
them one was wrong.** It said the RX queue was completing descriptors the host
never filled, that this blocked the shell, and that the cause was somewhere in
QMU_RX_COZ or a re-arm race. None of that was true. What was true is that a
scalar counter -- `rp 44 rb 44` -- cannot distinguish a byte the engine received
from a byte we should never have been sent, and three separate readings were
interpreted as a hardware fault without once asking what the bytes CONTAINED.

The rxlog instrument asked. Twelve consecutive completions:

    dw0 02000080  dw3 00000001  cpr 42e00110  b0 41   'A'
    dw0 02000080  dw3 00000001  cpr 42e00100  b0 70   'p'
    dw0 02000080  dw3 00000001  cpr 42e00110  b0 65   'e'
    dw0 02000080  dw3 00000001  cpr 42e00100  b0 78   'x'
    ...                                              'R' 'i' 'f' 't' ' ' 'o' 'n' ' '

"ApexRift on " -- the first twelve bytes of our own boot banner, arriving back
on our own bulk OUT endpoint one byte at a time. Every completion was genuine:
`dw0` carries the capacity field we wrote, `cpr` alternates between both
descriptors, `inits 1` rules out re-initialisation. The engine really did
receive those bytes, because the host really did send them.

**The host's tty line discipline was echoing them.** `exec 3<>/dev/apexrift;
stty raw -echo <&3` leaves a window of one process spawn in which the default
discipline is live with ECHO ON, and everything the device says in that window
goes straight back to it.

Measured both directions, which is what makes this a diagnosis rather than
another story:

  * echo ON across one diagnostic dump: `rp` 44 -> 215, **+170 receptions**
  * echo OFF across the same dump: `rp` +1, and the 1 is the `d` that asked
    for the dump
  * a reader that sets termios with `ioctl(TCSETS)` microseconds after `open`
    instead of milliseconds after a fork: `rp` +1 per run while `tb` climbs
    ~1400 bytes per run. Zero echo, repeatably.

Both the shell reader and the Python one that replaced it are deleted. The
reader is now **`tools/krconsole.kr`** -- KernRift, compiled to a Linux
executable by `tools/build-krconsole.sh`, using raw `syscall` for `open`,
`ioctl`, `read`, `write` and the clock because KernRift's builtins reach none of
them. It carries the same four host traps in its header, and it adds a **session
log**: every capture is appended to `build-phone/console-sessions.log` with a
timestamp, the device, what was sent and how many bytes came back, so what was
asked of the phone is a record rather than terminal scrollback.

**It refuses unless asked (2026-12-28).** Like every script that reaches the
phone (`tools/handset_guard.sh`), the tool itself exits 5 before it parses an
argument or opens anything unless `APEX_HANDSET` is exactly `1`, and
`APEX_NO_HANDSET` refuses even then:
`APEX_HANDSET=1 build-tools/krconsole 5 /tmp/out --cmd '\025\rversion\r'`.
The scripts that run it source the guard first, so the yes is already in the
environment they hand it.

**Where it is built.** `tools/build-krconsole.sh` rebuilds into
`build-tools/krconsole` on every call, and the path is empty while it builds: a
run that fails or is killed leaves nothing there. `KRCONSOLE_OUT=<dir>` builds
into `<dir>` instead. The gates set it to a temporary directory, so a gate never
pulls the console out from under a phone script that is using it; phone scripts
leave it unset.

The syscall layer is `tools/hostsys.kr`, built on the `syscall_raw` builtin --
no assembly. `tools/hostsys_witness.kr` runs before the tool is handed over and
proves the layer reaches the kernel: bytes read back matching bytes written,
ENOTTY from an ioctl on a regular file, and `h_tty_raw` exercised against a real
`/dev/ptmx` with all seventeen termios flags read back -- including **ECHO**, the
one that caused the 170 phantom receptions above. `tools/mutate_hostsys.sh`
mutates every syscall number, flag and mask: 28 killed, 0 survived (7ce2cfe
added three).

The rxlog instrument stays -- it earned its place, and "what did the bytes say"
is the question that resolved this.

**The lesson is the one already in docs/USB.md twice.** `t/o 0` was vacuous;
reading TXPKTRDY back was vacuous; and a count of receptions is vacuous about
where the bytes came from. Every time, the fix was an instrument that recorded
CONTENT or a SEQUENCE rather than a total.

### Open: the crash record stopped surviving reset

`state CLOBBERED`, `bootseq 1`, `recseq 2` on every boot. An earlier session
read `boot seq 4, rec seq 5` on this handset, so retention worked and now does
not. begonia.kr's own comment sets the threshold: CLOBBERED on a first boot
after the r1probe is expected, "CLOBBERED on a THIRD boot would be the bug".

Unexplained. The DMA window (0x42E00000) and the record (0x4D040000) do not
overlap, and the heap shrank away from the record rather than toward it, so the
obvious suspects from this stage's work do not fit. Worth bisecting against the
commit that last showed a climbing boot sequence before assuming it is USB's
fault at all.

## Watching the TX recovery from somewhere that is not USB (2026-09-25)

The two-stage recovery — a `QMU_Q_RESUME` at `MTU3_TXSTUCK_KICK`, a full queue
restart at four times that — had only ever been *inferred*, from `tp` having
advanced after a wedge was injected. It could not be watched, because the only
way to ask was the console the wedge had stopped.

The inbound ARSH shell (docs/ARSH.md) removes that. Holding the cable open from
one channel and driving the phone from the other:

    before   busy 0  stuckrun 0      rekick 0  restart 0
    t+9s     busy 1  stuckrun 35773  rekick 0  restart 0
    t+18s    busy 0  stuckrun 0      rekick 1  restart 0     tp 44 -> 45

**Stage one is what cures an injected wedge, and stage two never runs.** The run
climbs toward the 50,000-poll threshold, the RESUME collects the descriptor, and
a packet goes out. `restart` stays zero.

**Two of those numbers did not exist before this run**, and their absence is why
the mechanism had never been seen. `stuckmax` is a boot-long maximum: it reads
over a million on a handset with no cable attached, which is not a fault at all
— nothing is draining the ring — so it answers a different question from the one
anybody asking it has. `stuckrun` is the queue's state *now*, and `rekick` is
the only evidence stage one ever fired. Without them the entire recovery was
visible as a single increment of `tp`.

### What is still not known

**Whether the injected wedge and the real one are the same thing.** The injector
arms a descriptor and deliberately does not ring the doorbell; the wedge seen
during hot swaps is a queue that stops with `txbusy` pinned and the queue
ACTIVE, and nothing has yet shown those are the same state. The instrument for
answering it now exists — `ub` over the radio, with the cable held by whatever
is reproducing the fault — but the real wedge is intermittent (it returns within
an epoch and a fastboot cycle resets it), so catching one in the act is a matter
of waiting for it rather than of building anything.

**Do not read `stuckmax` as a wedge indicator.** `mtu3_tx_wedged()` requires a
host to be attached for exactly this reason, and `test.sh` pins that.
