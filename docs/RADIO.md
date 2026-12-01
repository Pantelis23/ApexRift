# The radio on begonia

What is known about this handset's WiFi and Bluetooth, what has been measured
rather than assumed, and what is still missing. Written while bringing it up, so
that the next person to look does not repeat the search.

## Where this stands today (2026-09-25)

**This page is a chronology, and most of it is history.** It was written as the
bring-up happened and it deliberately keeps the wrong turns, so a statement like
"no ACL data path" or "no pairing" is a record of where things stood *at that
point in the story*, not a description of the tree now. Read this section for
the state; read the rest for how it was arrived at and what it cost.

| | state |
|---|---|
| **WiFi** | **Works.** 5 GHz VHT80, 9.2–11.6 MB/s measured — about twice the 2.4 GHz ceiling. WPA2 with the full four-way handshake, association, DHCP. `wifi save` keeps credentials in `net.cfg` on the handset and a boot-time join brings the link up with no cable attached. |
| **Bluetooth** | **Works to a serial port.** Controller firmware and patch, HCI, inquiry and SDP — and above that SSP pairing, bonding, link encryption, L2CAP and **RFCOMM**, with both ends confirming the channel. The link key is persisted to `btlinkkey` on the handset's volume and survives a reboot (`btif key load`, 652c9e9). |
| **What is still missing** | A GAP/profile layer above RFCOMM, and BLE beyond scanning. |

**Two things worth carrying forward.** `net win 1048576` before quoting any WiFi
throughput — the default 32 KiB receive window caps a transfer near 6.5 MB/s and
that is a measurement of the window, not the radio. And the WiFi link is a
genuine second channel: the handset joins by itself from `net.cfg`, and an
authenticated shell (`arsh-srv`) answers over it, proven on the handset
(22cf05b). The first account of 2026-09-25 -- that the USB console went quiet
and the radio kept the handset reachable -- is retracted below: the console was
never mute.

## The part

An **MT6631**, the connectivity combo integrated into the MT6785 (Helio G90T).
WiFi, Bluetooth, GPS and FM are one subsystem — MediaTek calls it CONNAC — not
four chips.

The name is not inferred from the SoC number. `/firmware` on the phone's own
`vendor` partition contains `mt6631_fm_v1_patch.bin` alongside the WiFi and
Bluetooth images, which names the part directly.

## The hardware map

From the stock device tree, extracted out of
`build-phone/boot_stock_begonia_V12.5.1.0_backup.img` (the DTB is an
uncompressed FDT inside the boot image, at offset 0xe82840).

| node | base | size | notes |
|---|---|---|---|
| `wifi@18000000` | 0x18000000 | 0x100000 | `mediatek,wifi`, IRQ SPI 322 |
| `consys@18002000` | see below | — | `mediatek,mt6785-consys`, IRQs 321 / 78 / 323 |
| `btif@1100c000` | 0x1100c000 | 0x1000 | `mediatek,btif`, IRQs 138 / 155 / 154, clocks `btifc` + `apdmac` |

`consys@18002000` declares **twelve** register windows, and their ORDER is the
index a driver's `ioremap` calls use — which is what makes a disassembly of the
vendor module readable, since the code carries offsets and the device tree
carries the bases:

```
 0  0x18002000  0x1000     7  0x180a5000  0x800
 1  0x10007000  0x100      8  0x180c1000  0x1000
 2  0x10001000  0x1000     9  0x18004000  0x1000
 3  0x10006000  0x1000    10  0x1024c000  0x40
 4  0x18007000  0x1000    11  0x10003000  0x1000
 5  0x180b1000  0x1000
 6  0x180a3000  0x1000
```

Reserved memory: `consys-reserve-memory` 4 MiB and `wifi-reserve-memory` 3 MiB,
both allocated somewhere in 0x40000000–0xC0000000 and both `no-map`.

## Power

Two MT6359 LDOs, `vcn33_1_wifi` and `vcn33_2_wifi`. The register map came from
mainline Linux and was then **checked against this silicon** before anything was
written — see `boards/begonia/pwrap.kr`.

| register | address | reads (rails off) |
|---|---|---|
| `SWCID` | 0x000a | 0x5920 — confirms MT6359 |
| `VCN33_1_CON0` | 0x1bd8 | 0x1c24, bit 0 clear |
| `VCN33_1_MON` | 0x1bda | 0x0000 |
| `VCN33_2_CON0` | 0x1c08 | 0x1c24 |
| `VCN33_2_MON` | 0x1c0a | 0x0000 |
| `VCN33_1_ANA_CON0` | 0x1f98 | 0x0f00 — VOSEL 0xF = 3.5 V |
| `VCN33_2_ANA_CON0` | 0x1f9c | 0x0f00 |

`wifi on` sets bit 0 of each CON0 by read-modify-write — never a bare store, since
the bootloader leaves bits 2, 5, 10, 11 and 12 set and clearing them would bring a
rail up *wrong*, which is harder to notice than one that does not come up at all.

**The monitor is the evidence, not the enable bit.** MON moves 0x0000 → 0x0003 on
both rails; `pwrap_ldo_enable` refuses with error 261 if it does not.

This is not the whole of what the vendor driver does to the rails — it also sets
a voltage on each and brings up a third, VCN18, first. See *The power-on
sequence* below.

## What the rails do not buy

With both rails on, `md 0x18002000` and `md 0x18000000` read **all zeros**, and
the phone stays alive. The bus answers, so this is a clock-gated or reset-held
block rather than an absent one. Powering the supplies is necessary and nowhere
near sufficient.

The SPM at 0x10006000 *is* alive — 22 of its first 32 words are non-zero,
starting 0x00000001 / 0x1600f100. But the generic MediaTek offsets do not apply
to this SoC: `SPM_PWR_STATUS` at both 0x60c and 0x180 read zero, which would
claim no power domain is on at all. That is consistent with MT6785 being absent
from mainline's `mtk-scpsys.c`.

## Where the missing pieces are

Neither the firmware nor the power sequence is published:

* **not** in Xiaomi's open kernel release — `MiCode/Xiaomi_Kernel_OpenSource`
  branch `begonia-r-oss` has only `connectivity/common/{wmt,connectivity}_build_in_adapter.c`,
  which is logging and callback glue with no register access at all;
* **not** in the boot kernel — no `consys_hw`, `wmt_plat` or `conn_hw_ver`
  symbols anywhere in the 35 MB decompressed image;
* **not** in mainline.

Both live on the `vendor` partition (GPT entry 38, LBA 235520, 1536 MiB), which
is plain ext4 — hence `boards/begonia/ext4.kr`.

```
/firmware/soc1_0_ram_wifi_2a_1_hdr.bin    196756 B   WiFi
/firmware/soc1_0_ram_bt_2a_1_hdr.bin                 Bluetooth
/firmware/soc1_0_ram_mcu_2a_1_hdr.bin                connectivity MCU
/firmware/soc1_0_patch_mcu_2a_1_hdr.bin              MCU patch
/firmware/wifi.cfg  /firmware/txpowerctrl.cfg

/lib/modules/wmt_drv.ko          2165024 B   the CONSYS power sequence
/lib/modules/wlan_drv_gen4m.ko   4667200 B   the WiFi driver (CONNAC gen4)
/lib/modules/bt_drv.ko             86888 B   Bluetooth
```

The firmware images carry a MediaTek header: an ASCII build stamp
(`2009241821020000`) followed by `ALPS`.

**The modules are not stripped.** `bt_drv.ko` carries a full symbol table, so
locating the power sequence in `wmt_drv.ko` is a matter of reading named
functions rather than guessing at addresses.

## The software layering

From `bt_drv.ko`'s undefined symbols — the interface it imports from `wmt_drv`:

* **WMT** is the control protocol: `mtk_wcn_wmt_func_on` / `func_off` power an
  individual function (BT, WiFi, GPS, FM) up; `mtk_wcn_wmt_ic_info_get`
  identifies the chip; `mtk_wcn_wmt_psm_ctrl` handles sleep.
* **STP** is the transport: `mtk_wcn_stp_send_data` / `stp_receive_data` /
  `stp_is_ready` / `stp_register_event_cb`, framing over BTIF.

So Bluetooth is CONSYS power-on → STP framing → HCI, and HCI is a documented
protocol. Bluetooth is the cheaper of the two radios once CONSYS is up; WiFi
additionally needs the 802.11 MAC and WPA2.

## Reading the vendor module

`wmt_drv.ko` came off the phone byte-exactly (2,165,024 bytes, FNV-1a
`d2d88f60bf64b607` agreeing with `vendor sum`), and it is **not stripped**, so it
disassembles into named functions. `objdump` on this host has no aarch64 support;
`llvm-objdump` and python-capstone both do.

**It is a relocatable object, so a raw disassembly is misleading.** Every address
and call target reads as zero until `.rela.text` is applied — `bl #0xbcb8` at
0xbcb8 is a *self-referential placeholder*, not a loop. Resolving the relocations
is what turns it into something readable.

`mtk_wcn_consys_hw_pwr_on` (0xbc48, 260 bytes) is a thin wrapper. Its
relocations name what it actually does:

```
mtk_wcn_consys_hw_reg_ctrl        the supply rails
mtk_wcn_consys_hw_gpio_ctrl       pin configuration
mtk_wcn_consys_jtag_set_for_mcu   JTAG routing for the connectivity MCU
gConEmiPhyBase                    the reserved-memory base
```

So the sequence is not one monolith, and the first of those three is the part
this tree has already done through the PMIC. The register writes live in the
callees, and `mtk_wcn_consys_hw_init` (0xc034, 356 bytes) is the other half.

Other functions worth knowing about, all present and named:
`mtk_wcn_consys_hw_pwr_off`, `mtk_wcn_consys_detect_adie_chipid`,
`mtk_wcn_consys_hw_osc_en_ctrl`, `mtk_wcn_consys_hw_bt_paldo_ctrl`,
`mtk_consys_check_reg_readable`, `mtk_wcn_consys_dump_gating_state`.

**The module is not in this repository and should not be.** It is MediaTek's
proprietary binary; it lives on the phone, and `vendor dump` plus
`tools/vendor-pull.py` fetch it reproducibly when needed.

### The ops table

The per-SoC work is not reached by name. `mtk_wcn_consys_hw_reg_ctrl` calls
through **`wmt_consys_ic_ops`**, an 8-byte pointer in `.bss` assigned at runtime
by chip detection, which points at **`consys_ic_ops`** — 496 bytes in `.data`,
62 slots, **41 of them populated**.

Those 41 implementations are **static functions with no symbols**, living in
`.text` 0x3874–0x6434. The only symbol anywhere in that range is
`mtk_wcn_consys_jtag_set_for_mcu` at 0x6440, just past the end of them. They are
reachable only by address, through the table — which is why `tools/ko-disasm.py`
takes `--addr` as well as a name.

The first slot is already informative:

```
consys_ic_ops+0x000 -> .text+0x3874
    003874  stp   x29, x30, [sp, #-0x10]!
    00387c  cmp   w0, #0
    003880  cset  w1, ne
    003884  mov   w0, #1
    003888  bl    connectivity_export_clk_buf_ctrl
```

a thin wrapper over the 26 MHz TCXO clock-buffer control — and
`connectivity_export_clk_buf_ctrl` **is** present in the boot kernel, unlike
everything else in this subsystem. So the first step of the sequence is
reachable from code that is not proprietary.

### conn_reg — how an offset becomes an address

The ops slot at `consys_ic_ops+0x0c0` (`.text+0x4eb0`) is the one that maps the
hardware. It calls `of_iomap(node, index)` twelve times, once per window the
device tree declares, and stores each result at a fixed offset in a global
called **`conn_reg`**:

| DT index | `conn_reg` offset | physical base |
|---|---|---|
| 0 | +0x00 | 0x18002000 |
| 1 | +0x08 | 0x10007000 |
| 2 | +0x10 | 0x10001000 |
| 3 | +0x18 | 0x10006000 (SPM) |
| 4 | +0x20 | 0x18007000 |
| 5 | +0x28 | 0x180b1000 |
| 6 | +0x30 | 0x180a3000 |
| 7 | +0x38 | 0x180a5000 |
| 8 | +0x48 | 0x180c1000 |
| 9 | +0x50 | 0x18004000 |
| 10 | +0x58 | 0x1024c000 |
| 11 | +0x60 | 0x10003000 |

Note the gap: index 7 lands at +0x38 and index 8 at +0x48, so `conn_reg` has a
field at +0x40 that does not come from `of_iomap`.

**This is what makes the rest of the module readable.** Any sequence of the shape

```
ldr  x8, [conn_reg, #N]      ; pick a window
...
str  w9, [x8, #off]          ; write a register
```

is a write to a base this table names and an offset the instruction carries — so
the power sequence can be read off as physical addresses without ever running
the vendor driver.

### The power-on sequence

`mtk_wcn_consys_hw_reg_ctrl(on, co_clock_type)` at `.text+0xb2a4` is the whole
of it. It reaches every register through the ops table, so it reads as a list of
slot calls; resolving each one gives the sequence below. **This is a full read of
the ON path** — every slot it calls has been disassembled, and the five slots it
calls that are null on this SoC are named as such rather than skipped.

Delays are recovered from `__const_udelay`'s argument, which is `usecs * 4295`;
all five in the module divide exactly, which is itself a check that the decode is
right.

```
ON (on != 0)
  slot 39   memset_io(EMI, 0, 0x400); memset_io(EMI + 0x8400, 0, 0x8000)
  slot 10   rails:  vcn18_lp(0xF,1,1,0)
                    VCN18    <- 1 800 000 uV, enable
                    pmic_set_register_value(0x1225, 0)
                    vcn18_lp(0,1,1,1)
                    VCN33_1  <- 3 300 000 uV, enable
  slot 33   GPIO:   *0x10005430 = (*0x10005430 & 0x0000FFFF) | 0x11110000
                    *0x10005440 = (*0x10005440 & ~0xFFFFF)   | 0x00011111
                    *0x11ea0000 &= 0xFF000007
  udelay(150)
  if co_clock_type != 0:
      slot 0    connectivity_export_clk_buf_ctrl(1, 1)   26 MHz TCXO buffer
      slot 11   vcn33_2_lp(0,1,0,0)
  else:
      slot 11   vcn33_2_lp(0xF,1,1,0)
  slot 12   VCN33_2 <- 2 800 000 uV, enable
            pmic_set_register_value(0x11ba, 0)
            vcn33_2_lp(0,1,1,0)
  slot 1    ASSERT reset:  *0x10007018 |= 0x88000000 | (1 << 12)
  slot 2    (empty stub — `ret`)
  slot 3    clk_prepare_enable(infracfg_ao_ccif4_ap_cg)
            clk_prepare_enable(scp_conn_main)
            *0x10003438 = (*0x10003438 & ~3) | 1
  udelay(10)
  slot 4    (empty stub — returns 0)
  slot 5    A-die detect: poll *0x180b1010 == 0x600, 10 tries, msleep(20) apart
            then mtk_wcn_soc_rom_patch_dwn(0x600, *0x18002004)
            THE ONLY RETURN VALUE CHECKED: negative here aborts with -1
  slots 15, 56, 6                        null on this SoC
  slots 8, 9                             present but log-only
  slots 51, 52, 53, 54, 55               null on this SoC
  slot 1    RELEASE reset: *0x10007018 = (*0x10007018 & ~(1<<12)) | 0x88000000
            then poll *0x18002600 == 0x1D1E, 10 tries, msleep(20) apart
            on failure logs *0x1800216c and *0x18007104
  msleep(20)
```

`OFF` runs slots 4, 3, 0 (when `co_clock_type != 0`), 11, 12, 33, 10 — the same
list in reverse with the argument inverted, plus `udelay(100)` inside slot 3 and
`udelay(300)` between the two rails in slot 10.

**0x10007018 is TOPRGU's `WDT_SWSYSRST`**, whose write key is 0x88000000 in the
top byte; bit 12 is the connectivity subsystem. So the reset is asserted before
the clocks come up and released after the firmware patch is downloaded, and the
release is the step with a readback.

**The two readbacks are what a bring-up should aim at**, because they are the
only places the vendor sequence checks the hardware rather than assuming it:

| register | expected | meaning |
|---|---|---|
| 0x180b1010 | 0x600 | the A-die answers |
| 0x18002600 | 0x1D1E | CONSYS is out of reset |

### The register map, re-derived

Tracking `conn_reg` windows properly -- following a window into a register,
through an `add` that offsets it, and dropping it when the instruction that
capstone says writes it actually writes it -- gives a different and much smaller
list than the first pass did:

| slot | registers |
|---|---|
| 1 | 0x10007018 · 0x18002600 · 0x1800216c · 0x18007104 |
| 3 | 0x10003438 · 0x1024c014 |
| 5 | 0x18002000 · 0x18002004 · 0x18004160 · 0x180b1010 · 0x180b101c |
| 19 | 0x10001380 · 0x10001388 · 0x1000139c |
| 25 | 0x18007104 |
| 26 | 0x10001f00 · 0x10003438 |
| 33 | 0x10005430 · 0x10005440 · 0x11ea0000 |
| 37 | 0x18007000 |
| 39 | the EMI window, by pointer |
| 40 | 0x18002100 04 10 2c 30 38 44 50 68 · 0x18002400 · 0x1800240c |
| 43 | 0x180a3104 · 0x180c1310 20 28 2c 30 34 40 |
| 44 | 0x18004154 |

**The first pass got three bases wrong, and it said in advance that it would.**
0x600, 0x16c and 0x104 belong to 0x18002000, 0x18002000 and 0x18007000, not the
other way round; what it called SPM 0x10006340 is 0x180c1340; and what it put at
0x18002380/388/39c is **infracfg_ao** 0x10001380/388/39c. There is in fact **no
access to 0x10006000 anywhere in the ops functions** — the SPM appears in the
`conn_reg` table and is never used by them. A list of addresses with no dataflow
behind it was wrong in five places out of twenty-eight, which is about what the
caveat on it predicted, and is why it shipped with one.

Slot 19 is worth naming: it writes `gConEmiPhyBase >> 16` into 0x10001380 and a
shared-memory address into 0x1000139c, so those infracfg_ao registers are **how
the connectivity MCU is told where its DRAM is**. It is called from
`mtk_wcn_consys_hw_restore` and from the module's init, not from the power
sequence.

**This pass undercounts, and knowing where is the point.** It does not follow a
window through a plain `mov` between registers, which is how slot 1 reaches
0x10007018 — that one is in the table above because it was read by hand, not
because the pass found it. So the list is a floor: every entry is real, and there
are more.

### The missing step was a power domain, and it was found by measurement

The vendor module reaches the connectivity power domain through Linux's clock
framework — `clk_prepare_enable` on a handle the device tree calls `conn`,
provided by `scpsys@10001000`, whose registers include the SPM at 0x10006000. So
the step is an SPM power-domain switch, and **no amount of reading wmt_drv.ko
will produce it**: the module does not touch the SPM at all.

Reading it out of the stock kernel did not work either. `CONN_PWR_CON` is in that
image's strings, and so are `pg_conn` and every sibling power gate — but none of
them is referenced from a data table or from an `adrp`/`add` pair, so there is
nothing to follow from the name to the offset.

**What worked was asking the hardware.** Every register in 0x10006300..0x100063c0
reads either `...12` — PWR_ISO and PWR_CLK_DIS set, PWR_ON clear — or `...0d`,
which is PWR_RST_B, PWR_ON and PWR_ON_2ND with ISO and CLK_DIS clear. Off and on.
Four read `0x0d` on this handset with ApexRift running, which is what a phone with
a display and nothing else should look like, and is why the bit assignment is
believed rather than merely read somewhere. Switching candidates on with the
standard MTCMOS sequence and watching 0x18002000 gives three offsets:

```
0x10006304   0x10006320   0x1000633c
```

**All three are necessary, and that was tested rather than assumed.** Each was
found by being the last one switched on when 0x18002000 came alive — which on its
own proves nothing about the other two. So the set was tested by taking one back
out: with 0x304 and 0x33c up, switching 0x320 **off** returns 0x18002000 to zero,
and switching it back on restores it. Their names are not known. 0x304 is very
likely `CONN_PWR_CON`; the other two are plausibly bus or infrastructure domains
the path runs through. Nothing here depends on which is which.

### Running it: the subsystem answers

`consys up` from a cold boot, with all three domains off at reset:

```
rails up
spm 0x1000633c      0000000d       the last domain, on
consys after power  00008a00       0x18002000, which read zero a moment before
gpio 0x10005430     11111101       four pins to mode 1
gpio 0x10005440     00011111       five pins to mode 1
swsysrst assert     00001000       bit 12 set, and it reads back
infra 0x10003438    00000001
a-die answered      10020600       the vendor's constant, exactly
swsysrst release    00000000
consys 0x18002600   00004fd0       wanted 1d1e
```

**The A-die match is the strong result.** wmt_drv.ko builds its expected value
with a `mov` and a `movk`, so a disassembly filtered to hide movk noise shows only
`0x600` — which is how it was briefly written as 0x600 here. The full constant is
**0x10020600**, and 0x180b1010 on this handset reads 0x10020600. That is the
connectivity chip identifying itself to code that has never run MediaTek's driver.

Two other registers confirm it is running rather than merely readable: 0x18002004
also reads 0x8a00, and 0x18007104 changes between reads.

**0x18002600 reads 0x4fd0 and not 0x1D1E, and that is the expected result.** In the
vendor order the firmware patch is downloaded *before* reset is released and that
register is polled, so 0x1D1E is the post-firmware state. Nothing here has
downloaded firmware yet.

### What the powered subsystem exposes

With the three domains up, two more windows answer that did not before.

**The WiFi MAC at 0x18000000** reads `0x42424242` at offset 0 and `0x03070307` at
both 0x04 and 0x08. Alive, not merely mapped.

**BTIF at 0x1100c000 looks like a 16550 at its first few offsets — and is not
one.** Its status registers read as one:

```
+0x08  0x00000001    IIR: no interrupt pending
+0x14  0x00000060    LSR: THRE | TEMT -- transmitter empty, ready
```

That is the exact idle state of a 16550 whose transmitter has nothing to do, at
the exact offsets a 16550 puts them — which is why this was written up as a
measurement rather than a guess. **It was still an overclaim.** 0x1100c010 does
not behave as an MCR: writing bit 4, the 16550 loopback bit, reads back as zero.
Two matching registers are not a register map.

**And that invalidates a conclusion, not just a label.** A loopback test was
added to settle whether the silence from the chip was the chip or this tree's own
receive path — the one candidate that can be tested without the radio. It
reported "nothing came back", which looked like an answer. It was not: the
loopback bit never took, so the test had measured a register that does not exist
as assumed. The corrected test reads MCR back after writing it and says so.

Until loopback passes by whatever mechanism this block actually provides, **no
conclusion about the far end drawn from "no reply" is worth anything** — and
several were drawn. Further up the block:
`+0x54 = 0x40`, `+0x60 = 0x5a`, `+0x64 = 0x01`, `+0x68 = 0x12`, `+0x6c = 0x03` —
MediaTek's extensions (trigger level, sample point, and so on), not yet mapped.

Its device tree node declares **three** windows and two clocks:

```
0x1100c000  0x1000   the UART
0x11000b80  0x80     an APDMA channel
0x11000c00  0x80     the other APDMA channel
clocks: infracfg_ao 0x1b (btifc), infracfg_ao 0x2b (apdmac)
```

So the transport to the connectivity chip is a serial port this tree already
knows how to drive, with DMA available and not required.

### The firmware download is a protocol, not a memcpy

`mtk_wcn_soc_rom_patch_dwn` does not write registers. It builds command
structures and passes them to `wmt_ctrl` — opcode 0x22 in a retry loop of five,
with opcodes 6 and 7 around it. So the firmware goes to the connectivity MCU
**over BTIF, framed by STP, as WMT commands**, and there is no shortcut that
drops the image into memory instead.

That is the same transport Bluetooth needs, so the next layer serves both radios
rather than only one.

### The framing, exactly

Both layers are small enough to state completely, and both were read out of the
vendor module rather than inferred.

**STP** is a four-byte header, the payload, and a two-byte trailer. `mtk_wcn_stp_send_data`
and `stp_send_data_no_ps` build it two different ways, which is a runtime mode:

```
          checksummed                      not
hdr[0]    0x80 | (seq << 3) | ack          0x80
hdr[1]    (len >> 8) & 0xF | (type << 4)   same
hdr[2]    len & 0xFF                       same
hdr[3]    (hdr0 + hdr1 + len) & 0xFF       0
trailer   CRC-16 over the payload, LE      0x0000
```

The length is twelve bits split across two bytes with the type in the top nibble
of the first, so an over-long payload does not truncate — it carries into the type
nibble and arrives as a different kind of packet. WMT is type 4.

**The CRC is CRC-16/ARC** — polynomial 0x8005 reflected to 0xA001, init zero, no
final xor. That is not a guess from the shape: the vendor's `osal_crc16` is
table-driven, the 256-entry table was extracted from its `.rodata`, and it
reproduces bit for bit from that polynomial. The standard check value over
`123456789` is 0xBB3D and this produces 0xBB3D.

**A WMT command** is `0x01`, the opcode, a 16-bit little-endian parameter length,
then the parameters. `FUNC_CTRL` is opcode 6 with two parameters, so turning
Bluetooth on is six bytes: `01 06 02 00 00 01`.

### Where it stops: the transmitter never finishes a character

With all of the above implemented, sending one WMT command produces no reply —
and the interesting part is *how* it fails:

```
fresh boot            LSR = 0x60      THRE and TEMT: idle
after `consys up`     LSR = 0x60      unchanged
after twelve bytes    LSR = 0x20      THRE set, TEMT CLEAR
```

The holding register drains, so the block accepts the bytes. The shift register
never empties. **That is not the far end ignoring us — it is this end never
finishing a character**, which is what an unclocked or absurdly divided
transmitter does.

That reading was wrong too, and the correction matters more than the original
claim. Programming a divisor appeared to fix it — but the "before" was a single
LSR **sample** taken after a twelve-byte send, and the "after" was a **polled**
single-byte test. TEMT clear at one instant is what a working transmitter looks
like mid-character. A sample was compared against a poll, and the difference was
called a fix.

**What actually decides it is the connectivity power domain**, and that is a
controlled test rather than another coincidence:

```
CONSYS powered      one byte shifts out in 11 us
spm off 33c         TEMT never returns
```

Removing one of the three required domains stops the transmitter completing a
character — the far end of BTIF lives inside the connectivity subsystem, so with
that unpowered there is nothing to clock the link.

**And the divisor is not writable at all.** The latch reads 1 before and after
writing 14, on every build measured. Nor is much else: MCR does not take bit 4,
EFR does not take the enhanced bit, and HIGHSPEED/SAMPLE_COUNT/SAMPLE_POINT all
read zero after being written. The one register that does take a write is LCR,
which goes from 0 to 3 and stays. So the register map above the first few offsets
is unknown, and this tree has not set a baud rate.

**And a working transmitter still gets no reply.** A WMT FUNC_CTRL in either
framing, at either rate, produces no received byte and leaves 0x18002600 at
0x4fd0.

### An unresolved contradiction, stated rather than smoothed over

Two readings of the vendor module disagree, and this has not been settled:

* **The WMT command path demonstrably goes over STP.** `wmt_core_tx` calls
  `wmt_ctrl_tx_ex`, which calls `mtk_wcn_stp_send_data`. That chain is followed
  end to end and is not in doubt.
* **But the firmware patch is downloaded while the subsystem is held in reset.**
  In `mtk_wcn_consys_hw_reg_ctrl`'s ON path, slot 1 is called with 1 — setting
  WDT_SWSYSRST bit 12 — then the clocks, then slot 5 with the A-die probe and
  `mtk_wcn_soc_rom_patch_dwn`, and only afterwards is slot 1 called with 0 to
  clear the bit and poll for readiness. A serial protocol to a processor that is
  in reset cannot be what is happening.

Both cannot be true as stated. The possibilities are that WDT_SWSYSRST bit 12
resets the CONSYS bus wrapper rather than the connectivity MCU, so the MCU is
running throughout; or that `wmt_ctrl` opcode 0x22 stages the patch into the
reserved EMI region — which slot 39 clears at the start of the sequence and slot
19 programs the base of — and the STP path carries only commands. **Which of
those is right decides the next several days of work**, so it is written down as
an open question rather than resolved by whichever reading was reached first.

**And the experiment that separates them has already been run, unnoticed.**
`consys up` asserts the reset bit and then clears it, and every WMT send in this
tree happens afterwards — `swsysrst after release` reads 0x00000000 in each
capture. So the connectivity MCU has been out of reset for all of them, and it
still answers nothing.

That is evidence against the first possibility and for the second. A processor
out of reset with no firmware has nothing to answer WMT *with*, which is exactly
what is observed; whereas if the boot ROM spoke STP, a released MCU should have
replied. It also fits the rest of the sequence: the patch is staged before the
release precisely because the MCU reads it on coming up, slot 39 clears the EMI
region first, and slot 19 programs that region's base into infracfg so the MCU
knows where to look.

Not conclusive — a link still misconfigured in some other way would look the same
— but it points one way, and it makes the reserved memory the next thing to
chase rather than the baud rate.

### There is no address to find — the placement is ours

`resmem` reads the live tree LK leaves in memory rather than the one in the boot
image, and the answer is that both regions carry a request and no placement:

```
consys-reserve-memory   size 0x00400000   alloc-ranges 0x40000000 + 0x80000000   no-map
wifi-reserve-memory     size 0x00300000   alloc-ranges 0x40000000 + 0x80000000   no-map
```

No `reg`. **The bootloader does not allocate these; Linux's reserved-memory
framework does, at early boot.** So there was never an address hidden on this
handset to be recovered — whoever brings the subsystem up chooses where the
regions go, and then tells the hardware, which is exactly what slot 19 does when
it writes `gConEmiPhyBase >> 16` into 0x10001380.

That reframes the remaining work. The task is not to discover a base but to pick
one, program it, stage the firmware there, and release reset.

Two constraints on the choice, both real: it must sit inside the declared
`alloc-ranges`, and this tree maps only 0x40000000–0x7FFFFFFF, so it must be in
that window too. `no-map` is the third: the connectivity MCU reads the region
directly through EMI, so anything written there has to be cleaned out of this
CPU's caches before the MCU is let go.

**Two small things had to be fixed to get this answer, and both were wrong in the
same direction — reporting nothing where there was something.** The first scan
looked only at 0x40000000–0x50000000, which is mostly ApexRift's own image. The
second looked for a tree whose model names the handset, and the tree that matters
identifies itself by SoC — `MT6785V/CC` — so a needle of `begonia` found it and
rejected it. `resmem` now prints every tree it finds and the model it chose,
rather than reporting a clean "none".

Reading LSR to the end is what makes this a diagnosis rather than a shrug. A
driver that only asked "did a reply arrive?" would have reported the same silence
for a dead chip, a wrong framing and an unclocked UART.

**The stock kernel could not be symbolized to shortcut this.** The BTIF register
driver is built into it — `mtk_btif_probe` and the exported `mtk_btif_exp_*` that
wmt_drv imports are all in its strings — but the `__ksymtab` entries that would
give their addresses are in neither of the two forms that could be searched for:
no 64-bit pointer to the name, and no self-relative PREL32 offset either, for a
symbol that is definitely exported. Driving a 16550 directly is cheaper than
finding out why.

### Staging works; the handoff is still unknown

`fw stage` puts a firmware image in the window and proves it arrived:

```
file size            22350
staged at            0x70000000
fnv1a of what landed 28ec03a3345bfd7c      `vendor sum` says the same
first word           0x39303032            ASCII "2009" -- the build stamp
```

The checksum is computed over what landed, by a different path from the one that
read it, so it says the bytes in EMI are the bytes on the partition rather than
that one routine agrees with itself.

`fw emi` programs the base and it reads back — and **the value it replaced is
worth recording**:

```
infra 0x10001380 before   0x00008000     a base of 0x80000000
after                     0x00007000     ours, 0x70000000
```

The bootloader had already programmed an EMI base, at 0x80000000. That is
evidence the window is real and used, and it is a candidate for being the address
the connectivity MCU actually expects. This tree cannot currently write there —
`mmu_arm64.kr` maps one 1 GiB RAM block covering 0x40000000–0x7FFFFFFF and
nothing above — so using the bootloader's choice instead of overriding it would
mean extending the mapping first. That is a real option and not obviously the
wrong one.

**The chip still does not come up.** With the patch staged, the base programmed
and the full power sequence re-run, 0x18002600 stays at 0x4fd0.

### The EMI reading is confirmed, and the first staging was off by 48 bytes

Reading further into `mtk_wcn_soc_rom_patch_dwn` settles the question the earlier
entry left open. It ends in:

```
w8 = *(emi_desc + 0x04)        the EMI physical base
w1 = filesize - 0x30           the payload length
w0 = w8 + offset               a 24-bit destination offset
__ioremap(w0, w1, ...)         map it, and copy there
```

with the length bounds-checked against the region size at `emi_desc + 0x20`
before the copy, and a refusal for any file of 0x2f bytes or fewer. **So the
patch does go into EMI**, and `wmt_ctrl` opcode 0x22 is how the driver fetches
the file, not how it transmits it. The third candidate above is dead.

It also shows the first staging attempt here was wrong in a specific way: **the
first 48 bytes are a header the MCU never sees.** Staging the file whole put
every byte of the image 48 places past where it belongs — and it verified
perfectly, because the checksum proved the file arrived intact, which was never
the same claim as the image being in the right place.

Corrected:

```
file size            22350
header skipped       48
payload staged       22302
first word           0xc9e80000     no longer the ASCII build stamp
```

The destination offset is a 24-bit little-endian field the vendor takes from its
own patch metadata. Zero is the only value this tree can justify for a single
patch, and it is written as a parameter rather than a constant so that being
wrong about it costs one command to find out.

### There are two download mechanisms, not one — which dissolves the contradiction

The module's own log strings settle what the disassembly kept making ambiguous.
It has **both**:

```
mtk_wcn_soc_rom_patch_dwn      "[Rom Patch]Name=%s,EmiOffset=0x%x,Size=0x%x"
                               "The rom patch is too big to overflow on EMI"
mtk_wcn_soc_normal_patch_dwn   "normal patch download patch size(%d) fragNum(%d)"
                               "wmt_core: write WMT_PATCH_ADDRESS_CMD"
                               "wmt_core: patch dwn:%d frag(%d, %d)"
```

**ROM patches go into EMI at an offset. Normal patches are fragmented and sent
over STP as WMT commands.** Both paths are real, they are for different things,
and reading one function's callees while looking at the other's is exactly how
this came to look like a contradiction.

That retires the tension recorded above. Nothing was inconsistent: the firmware
staged before reset release goes to memory, and the STP path carries the patches
that are downloaded afterwards, to a chip that is by then running.

### The EmiOffset is in the file, at 0x18

`/vendor/bin/wmt_launcher` is 33,864 bytes and came off the phone the same way
`wmt_drv.ko` did — `vendor dump` in five chunks, reassembled and checked against
`vendor sum`'s FNV-1a of `899b04864f5b9090`. It answers the question the driver
could not.

The launcher opens a patch file, reads sixteen bytes of build date, seeks to
0x16, reads a **byte-swapped** sixteen-bit version — which comes out `0x008a` and
matches the header — and then reads **four bytes**, which is exactly where the
file position has arrived: **0x18**. Those four go to the driver, which composes

```
offset = byte[0] | byte[1] << 8 | byte[2] << 16
type   = byte[3]
```

Every call in that chain was resolved through `.rela.plt` rather than inferred
from its address — `__open_2`, `read`, `lseek` — because "the function at 0x6570
is probably lseek" is how a plausible wrong answer gets built and then relied on.

For `soc1_0_patch_mcu_2a_1_hdr.bin` those bytes are `11 c0 01 00`, so the offset
is **0x0001C011** and the type is 0, and `fw stage` now reads them from the file
instead of assuming zero.

**It did not bring the MCU up.** 0x18002600 is still 0x4fd0. The offset was wrong
before and is right now, which is worth having on its own — everything staged at
the wrong address would have stayed wrong however the rest was fixed — but it is
not the missing piece.

It does retire one candidate. The `_ram_` images are not ROM patches: the vendor
has two download paths, and the header field that says `type` reads 0xf0 for
`soc1_0_ram_mcu_2a_1_hdr.bin` against 0 for the patch. Staging those into EMI
would have been the obvious next guess and would have been wrong.

It also names the field this tree is guessing at. Each ROM patch has a **Name, an
EmiOffset and a Size**, and the offset comes from the driver's patch table —
which the module fills from userspace (`get patch num from launcher = %d`), not
from the file header. So the offset is configuration, not something recoverable
from the image, and zero remains the only defensible default for a single patch.

What is still unknown is whether the MCU needs more than this one ROM patch
before it will come up, and if so at which offsets.

### Slot 5's tail, which this tree had been skipping

The A-die probe is only the first third of slot 5. Past it and the ROM patch
download, it configures four more registers — and reading a function until it
answers the question you arrived with is how they were missed:

```
0x180c1200   (v & 0xFFFF0000) | 0x0708      gated on the co-clock flag
0x180c1204   (v & 0xFFFF00FE) | 0x0600      likewise
0x18004160   v | 0x10
0x180c1600   v | 0x800000
```

Performing all four, three take and **one does not**:

```
0x180c1200   0f000708     the low half written, the top half left alone
0x180c1204   00000000     the write did not stick
0x18004160   00000010
0x180c1600   01804706     bit 23 set
```

0x180c1204 reading back zero after a write is worth keeping in view: it is either
read-only in this state, or gated on something not yet done, or in a block whose
clock is off. It is recorded as a fact rather than explained away.

0x18002600 is still 0x4fd0.

### Two more candidates eliminated by measurement

**The clock buffer was the best remaining hypothesis and it is wrong.** Slot 0
wraps `connectivity_export_clk_buf_ctrl(1, on)` — buffer 1, the connectivity
one — and this tree has never called it, which looked like it could explain
everything: powered, registers readable, A-die answering on its own supply, and a
digital MCU with no clock to run on. The MT6359 puts that under a vote register,
and the handset says the vote is already there:

```
0x054c XO_SOC_VOTE   0x0006
0x054e XO_WCN_VOTE   0x0078      <- connectivity, non-zero
0x0550 XO_NFC_VOTE   0x0100
0x0552 XO_CEL_VOTE   0x0001
0x0554 XO_EXT_VOTE   0x0200
0x0788 DCXO_CW00     0x4e1d      <- EXTBUF1_EN_M set, mode 1
```

So the bootloader leaves the connectivity XO buffer voted on and EXTBUF1 enabled.
Not the missing piece.

**And the EMI registers were already programmed.** 0x10001388 read 0x00001000
before this tree wrote to it — the same value slot 19 writes — just as 0x10001380
already read 0x00008000. The bootloader sets up the whole EMI window.

That is three independent pieces of setup LK has already done: the EMI base, the
EMI second register, and the clock buffer. The pattern is worth stating plainly:
**most of what the vendor sequence does has already been done by the time
ApexRift runs**, and the steps this tree adds are re-doing them rather than
supplying anything missing. Whatever stops the MCU booting is not in the register
sequence at all.

The first two are cheap to test and the third is the one the evidence currently
argues against. None of them is settled by anything measured so far.

### The vendor's debug probe, and what it is worth

`mtk_wcn_consys_clock_fail_dump` exists to answer the question this bring-up is
stuck on, and it does so through a probe rather than ordinary registers: a
selector is written to **0x18002400** and the result read from **0x1800240c**.
The selectors are constants in that function and the format strings beside them
are what name the results:

```
0x003e3d00   CONN_MCU_DEBUG_STATUS
0x00444300   the 0x180bc010 probe
```

Powered, on this handset:

```
consys 0x18002000    0x00008a00
probe 0x003e3d00     0x000000f1
probe 0x00444300     0x00000fc3
```

**The instrument is checked in two directions before any of that is believed.**
Two selectors give two different results, so the probe responds to what is asked
of it; and with the connectivity domains unpowered every one of them reads zero,
so it responds to the state of the thing being probed. A probe that returned a
constant would look identical to a working one on any single reading.

That check was not a formality. An earlier run appeared to show the values
unchanged with a domain switched off — which would have meant the numbers were
not readings at all — and it took repeating on a cold boot to establish that the
domain in that run had simply still been up.

What `0xf1` *means* is not known, and it is written here as a number rather than
as a state. Naming it would be inventing a fact.

### BTIF is not a 16550 -- the real map, and the receiver proven

The register map was never going to come out of the hardware one guess at a
time, and it did not have to: **the BTIF driver is GPL and its source is in
Xiaomi's own kernel release for this handset** -- `MiCode/Xiaomi_Kernel_OpenSource`,
branch `begonia-r-oss`, `drivers/misc/mediatek/btif/`. The earlier note that the
power sequence is "not in Xiaomi's open kernel" was true and stays true; BTIF is
a different driver, and the claim was over-generalised to it without anyone
checking. One directory listing settled it.

From `plat_inc/btif_priv.h`:

```
0x00  RBR/THR      0x14  LSR                     0x54  RTOCNT
0x04  IER           0x48  SLEEP_EN               0x60  TRI_LVL
0x08  IIR (rd) / FIFOCTRL (wr)                   0x64  WAK
0x0C  FAKELCR       0x4C  DMA_EN                 0x68  WAT_TIME
                                                 0x6C  HANDSHAKE
```

There is **no divisor, no MCR, no EFR, and no baud rate** -- BTIF is a
synchronous on-die link, and MediaTek's own name for the register at 0x0C is
FAKELCR, 0 meaning normal mode. Nothing exists at 0x10 or 0x24..0x2C, which is
why every write there evaporated. Every old symptom follows from the map, and
the mystery values at the top of the block were the driver defaults of
TRI_LVL/WAK/WAT_TIME/HANDSHAKE all along.

Two of this tree's own defects fell out of the same read:

* `btif_config` wrote "DLL" through offset 0 -- **which is THR, so every "baud
  change" sent a stray byte to the chip** -- wrote "DLM" into IER, and left
  FAKELCR at 3, which is not normal mode;
* `btif_read_divisor`'s low byte was a read of RBR, **which dequeues a received
  byte** -- every `btif` status print was eating whatever the chip might have
  said.

The loopback this file spent a session chasing at MCR bit 4 is **TRI_LVL bit 7**
(`hal_btif_loopback_ctrl`), and with the driver rewritten around the real map:

```
tri_lvl after init      00000018    TX threshold 8, RX 1
tri_lvl with loop bit   00000098    the bit sticks
sent 5a, got back       0000005a    loopback OK: TX and RX both work
```

**The receive path works.** The bit was read back before the result was
believed, and the test is non-vacuous in both directions: looped, the byte comes
back; not looped, with the chip silent, nothing does. The "known-unproven
receiver" in the section below this one is retired -- and with it, for the first
time, a silence from the chip is evidence about the chip.

With the proven receiver, one WMT FUNC_CTRL in mode 0: **zero bytes back**, and
the un-drained TX FIFO stalls a following send (error 270 mid-frame). The far
end is not consuming and not answering, which now means what it appears to mean.

The three clocks BTIF depends on were measured, not assumed, using the gate
addresses from `clk-mt6785.c` in the same release: btif = infra0 bit 31
(STA 0x10001090), apdma = infra1 bit 18 (STA 0x10001094), and the vendor
sequence's ccif4_ap = infra3 bit 28 (STA 0x100010c8). All three STA registers
read 0 -- **every gate already open**, three more entries for the
"the bootloader already did it" pile.

### The MCU is running -- 0x18007104 is its program counter

*(This section stands. A later section, below, argued the register was a
free-running counter and was itself retracted on 2026-09-02; the revisited
addresses in the burst here are exactly what that argument could not explain.)*

`mtk_wcn_consys_read_cpupcr` resolves through ops slot 25, which is two
instructions: load `conn_reg[4]` -- the 0x18007000 window -- and return the word
at +0x104. **The register this document recorded as "changes between reads" is
the connectivity MCU's program counter.** It is also why the vendor logs exactly
0x18007104 when its ready poll fails.

Sampled in a burst with CONSYS powered:

```
269a 269a 2692 0572 054a 0532 050e 269a 2692 0506 0556 054a 053a 0472
269a 2692 0566 054a 0536 0526 0472 269a 2692 0572 054e 0546 0522 ...
and occasionally 001c
```

An outer loop at 0x2692..0x269a calling a subroutine spanning roughly
0x460..0x580, forever, with an occasional excursion to 0x1c that looks like an
interrupt or WFI wake. **"The connectivity MCU does not start" was wrong.** The
MCU comes out of reset, executes its ROM, and parks in a wait loop. What it is
waiting for is now the whole question -- and 0x1D1E is best read as the value
the *patch* writes after the ROM hands over, not as a ROM liveness flag.

Three more measurements sharpen it:

* `consys watch` -- 0x18002600 as a sequence, sampled every 50 us for half a
  second across a reset assert/release: it reads 0x4fd0 *during* assert, at the
  first sample after release, and at every sample after. No transient.
* The EMI mailbox, zeroed by this tree and read back through `dc civac` so the
  cache cannot lie: **the MCU never writes a word of it**.
* From a cold domain, powering **CONN alone** brings the whole thing up --
  0x18002000 answers, the ROM runs the same loop -- with no WDT_SWSYSRST
  toggle, no GPIO write, no bus bit. **MTCMOS PWR_RST_B is what boots the MCU**;
  the WDT reset is re-assertable on top but not the thing that starts it.

### The SPM domains, named at last -- and two of three retracted

`clk-mt6785-pg.c` in the Xiaomi release is the scpsys this SoC actually uses,
and it names everything the sweep could not:

| offset | name |
|---|---|
| 0x304 | `VEN_PWR_CON` -- the video encoder |
| 0x320 | `CONN_PWR_CON` |
| 0x33c | `VPU_VCORE_PWR_CON` |

**0x304 and 0x33c have nothing to do with connectivity, and the handset
confirms it**: from cold, `spm 320` alone makes CONSYS answer and the MCU run.
The sweep's "three necessary domains" was an artifact -- only 0x320 was ever
tested by removal, and the write-up said so at the time without drawing the
conclusion.

The same file gives `PWR_STATUS = SPM + 0x160` / `PWR_STATUS_2ND = +0x164`,
CONN = bit 1 -- both read with bit 1 set when the domain is up, correcting the
earlier note that no PWR_STATUS offset works on this SoC (0x60c and 0x180 were
the wrong guesses; 0x160 is right).

It also spells out MT6785's full CONN power-on, which ends in three
bus-protection releases this tree had never heard of:
`INFRA_TOPAXI_PROTECTEN_CLR` (0x100012a4) bits 14 then 13|18, and
`INFRA_TOPAXI_PROTECTEN_1_CLR` (0x100012ac) bit 10. That was briefly the
best hypothesis in weeks -- a walled-off bus master explains a running ROM that
never touches DRAM -- **and it is measured false**: 0x10001220 reads 0, and the
CONN ack bits in both STA registers (0x10001228 bits 13/14/18, 0x10001258
bit 10) are clear. Nothing is protected.

### The EMI region, cleared as the vendor clears it

Before this session no one had ever zeroed the shared region, and the handset
showed what that means: EMI+0..0x400 and +0x8400 read as **never-written DRAM**
-- 0xffffffff with dropped bits (0xbffbffff, 0xeffbffff). Every emulator
zero-fills; only the phone shows this.

The vendor guarantees three regions, and `conn_emi_clear` now matches all
three: slot 39's `memset_io(EMI, 0, 0x400)` and `memset_io(EMI+0x8400, 0,
0x8000)` at the top of the power sequence, and slot 38's coredump-area clear --
`ioremap(EMI+0x68000, 0x18000)` and memset at module init, a slot this
document had never read. `conn_emi_flush` also aligned its start down: stepping
64 from the patch's odd base could miss the final cache line depending on the
length's low bits, and only luck had covered it.

With the mailbox zeroed, the patch staged, and the full sequence run cold:
**still 0x4fd0**. Hygiene owed, blocker not found.

Two smaller closures from the same pass:

* `mtk_wcn_soc_rom_patch_dwn` was disassembled end to end: the offset really is
  `b0 | b1<<8 | b2<<16` from the four bytes the launcher reads at 0x18, applied
  unmasked -- the odd destination 0x8001c011 is genuinely what the vendor
  produces -- with the length bounds-checked against the region size at
  descriptor+0x20. The staging is byte-for-byte what the vendor does.
* Slot 18 (not 19) is where `emi_mpu_set_protection` is called: region 27 over
  the whole EMI range, APC 0xdb6d. That is a *restriction* on other bus
  masters, not a grant to the MCU, so its absence here should permit rather
  than forbid -- but LK's own EMI MPU state cannot be read from EL2 without an
  SMC, so "the MPU forbids the CONN master by default" is **open, unmeasured**,
  and the one candidate this session could not close.

### The debug probes, extended

`mw` exists now -- one 32-bit write with a readback -- so register experiments
cost a command instead of a flash cycle. The vendor's remaining selectors, run
powered with the MCU in its wait loop:

```
HIF_DBG_IDX 0x1800212c <- 3333 / 2222 / 4444 : probe 0x18002130 reads 0 each time
DEBUG_SELECT 0x18002400 <- 00403f00 : probe 0x1800240c reads 0
DEBUG_SELECT 0x18002400 <- 00424100 : probe 0x1800240c reads 0000a777
```

(0x1800212c holds 0xfffe0010 at power-on; the write takes.) The HIF being idle
is consistent with a WiFi interface nothing has initialised. What 0xa777 means
is unknown and recorded as a number.

## Where this stops now

The subsystem is powered, the A-die identifies itself, the transport to the MCU
is proven in both directions, the firmware is staged byte-exactly as the vendor
stages it, the shared memory is cleared as the vendor clears it -- **and the
MCU boots its ROM and waits, forever, at 0x4fd0.** The question is no longer
"why does the MCU not start" but "what does the ROM's wait loop poll".

Ruled out in earlier sessions and still standing: the three supply rails at the
vendor's voltages with monitors confirming; the GPIO mux, the bus bit at
0x10003438, the CONNSYS reset write path -- all read back; the 26 MHz clock
buffer (`XO_WCN_VOTE` 0x0078, `DCXO_CW00` 0x4e1d, voted by the bootloader); the
EMI base and second register (bootloader-programmed, 0x00008000 / 0x00001000,
and 0x1000139c reads 0x00008000 too); the EmiOffset (0x0001C011, read from the
file at 0x18 as the launcher does); the `_ram_` images (type 0xf0, not ROM
patches); slot 5's tail and slots 35/36.

Ruled out this session, each by measurement:

* the receive path (loopback passes; the silence is the chip's);
* the btif / apdma / ccif4_ap clock gates (all ungated at boot);
* the bus-protection wall (PROTECTEN 0, CONN ack bits clear);
* domains 0x304 / 0x33c (VEN and VPU_VCORE; CONN alone suffices);
* the EMI mailbox / paged / coredump garbage (cleared; no change);
* the staging address and length (verified against the full disassembly);
* the WDT_SWSYSRST toggle as the boot trigger (MTCMOS alone boots the ROM).

Still open, in rough order of promise:

1. **The PMIC's hardware-op programming of the rails.** The vendor brackets
   each enable with `vcn18_lp` / `vcn33_2_lp` calls and two
   `pmic_set_register_value` writes (indices 0x1225, 0x11ba) that this tree
   does not replicate -- they put the rails under CONNSYS's own hardware
   control lines. A ROM handshaking with the sleep controller for a clock or
   power ack could wait forever on a rail that is on but SW-controlled. The
   MT6359 OP_EN/OP_CFG registers are reachable over PWRAP; the decode of those
   two indices into addresses is the missing piece.
2. **The SPM's srcclkena / src-mask configuration** -- whether CONNSYS's 26 MHz
   request line is honoured. Normal-world registers in the 0x10006xxx block;
   needs the mt6785 SPM register map (the kernel source for it is in the same
   Xiaomi release).
3. **The A-die write that does not stick** -- 0x180c1204 reads 0 after
   `(v & 0xFFFF00FE) | 0x600`. If the ROM polls the A-die for a state that
   config enables, the loop is explained. Whether the register reads back on a
   working system is checkable only against the vendor stack.
4. **The EMI MPU as LK leaves it** -- needs an SMC from EL2 to read; ApexRift
   has never issued one.
5. **The co-clock flag** -- the vendor branches on
   `wmt_plat_soc_co_clock_flag_get()` in three places; this tree has always
   assumed co-clock. If the flag is false on this handset, slot 11's argument
   and the two gated A-die writes are wrong.

The other route stands unchanged: boot the stock image and watch the working
driver's logs -- blocked on an adb authorization tap this desk cannot make.

## Measured on the working stack, 2026-09-02

The handset was booted into MIUI with root and the radio observed while running.
This section is what a working radio actually does, and several things this tree
believed are wrong.

### The EMI base is 0xAB000000, and it was never ours to choose

```
kalSetEmiMpuProtection: emiPhyBase: 0xab000000, enable: 0
wlanDownloadEMISection: EmiPhyBase:0xab000000 offset:0x177000, ioremap region 0x400000
kalSetEmiMpuProtection: emiPhyBase: 0xab000000, enable: 1
wlanDownloadEMISection: EmiPhyBase:0xab000000 offset:0x1fe000, ioremap region 0x400000
```

Linux allocates it at runtime, 16 MiB-aligned as the DTS `alignment` property
requires. This tree staged at 0x70000000, then "corrected" to the bootloader's
leftover 0x80000000 with an argument that honouring the hardware's own register
beat picking a convenient address. **Both were wrong**, and a patch staged
byte-perfectly at the wrong address explains a great deal.

Note also the **MPU bracket**: protection is disabled, the section is written,
protection is re-enabled. This tree does not do that at all, and a write into a
protected EMI window is exactly the failure that leaves no trace.

### Bluetooth, not WiFi, is what uses BTIF

`clk_summary` with WiFi running:

```
infra_ccif4_ap    enable 1  prepare 1   156000000
infra_apdma       enable 1  prepare 11  156000000
infra_btif        enable 0  prepare 1   156000000     <- prepared, NOT enabled
pg_conn           enable 1  prepare 1
```

BTIF is not clocked for WiFi; the WiFi path is HIF/PDMA at 0x18004000. All of
this tree's transport work went into BTIF, which only comes alive for Bluetooth.

### The chip must be woken, and STP waits for it

The Bluetooth bring-up, in order:

```
mtk_wcn_wmt_func_ctrl: OPID(3) type(0) start
_stp_psm_do_wait: STP is waiting state for ACT, i=1, state = 2
_stp_psm_do_wait: +Total waits for ACT takes 26980 usec
opfunc_utc_time_sync: Send WMT_UTC_SYNC_CMD command OK!
wmt_core_dump_func_state: [AF FUNC ON]status(b:2 f:0 g:0 w:2 wmt:2)
BT_open: WMT turn on BT OK!
BT_open: STP is ready!
conn2ap_btif0_wakeup_out_b EIRQ handler
stp_psm_disable_by_tx_rx_density: STP speed rx:0 tx:4814
```

**There is a power-save handshake before STP is usable** — a 27 ms wait for ACT —
and a wakeup interrupt line from the chip back to the AP,
`conn2ap_btif0_wakeup_out_b`. `mtk_wcn_btif_wakeup_consys` was in the vendor
module's imports all along. This tree sends WMT commands with no wake and no ACT
wait, which is a candidate for the silence entirely independent of the receiver.

### Reference values from a working radio

```
A DieID = 0x6631                                    the part, named
Chip ID[0001] Version[E1] HW[0x00008a00] SW[0x00008a00]
ChipID = [0x02126031]
consys_check_reg_readable: 0x18007000 reads 0x50001
```

`HW[0x00008a00]` is the same 0x8a00 this tree reads from 0x18002000, and the
0x008a at patch-file offset 0x16 is the matching version — two independent
derivations agreeing with the vendor's own log.

### What could not be read

`/dev/mem` is absent from this kernel, so no direct physical register snapshot
was possible; `devmem` exists but has nothing to open. `wmt_dump_info` returns
all zeros in this state. The register values above come from driver logs, not
from reading the registers.

### 0x18007104 is very likely a counter, not the MCU program counter — RETRACTED

**This section's conclusion is wrong; the handset refuted it on 2026-09-02.**
With firmware actually staged in EMI the register settles at **0xB04** and stays
there, revisiting idle-loop addresses rather than sweeping. It is a program
counter. See *The firmware boots* below, where MIUI's own driver logs the same
0xB04 on the working stack.

The reasoning below is kept because the *sampling* was sound and the trap it fell
into is worth carrying: the sixty-four samples were taken when the MCU had **no
valid firmware to run**. A PC walking uninitialised EMI advances by a
near-constant stride and never revisits an address — indistinguishable, from the
samples alone, from a free-running counter. The linear sweep was not the absence
of a program counter, it was a program counter executing garbage. A monotonic
sequence rules out a *loop*; it does not rule out a *PC*.

What follows is the original, superseded, argument.

`mtk_wcn_consys_read_cpupcr` reads conn_reg[4] + 0x104, and the name says program
counter. Burst-sampling it was read as showing the ROM executing a loop, and
"the connectivity MCU does not start" was retracted on that basis.

**Sixty-four samples say otherwise.** Within a burst the value advances by a
near-constant stride — deltas of 1176, 1180 and 1184, ±4 on ~1180 — and never
revisits an address. Across two bursts separated by a console command it had
advanced by 3,210,580, in proportion to elapsed time.

A program counter in a loop revisits addresses; that is what a loop is. A value
that increases almost exactly linearly with sample index, and by a large amount
in proportion to wall-clock time between bursts, is a free-running counter being
sampled at intervals.

**What survives:** something inside CONSYS is clocked and running — a counter
that advances proves that much, and it is not nothing. **What does not:** the
inference that the ROM is executing a specific loop at specific addresses, and
any conclusion about *where* the MCU is. Whether it is executing at all is once
again open.

*(Superseded: it is executing, and 0xB04 is where.)*

The name in the vendor symbol is not evidence against this. `cpupcr` may well be
what MediaTek call it while it reports a cycle count, and the register the vendor
dumps for diagnostics need not be an instruction pointer.

*(Superseded: the vendor symbol was right, and this paragraph was explaining away
the one piece of naming evidence that pointed the correct way. `cpupcr` is a
program counter.)*

## The firmware boots: 0x1D1E reached, 2026-09-02

The MCU now comes up. `vendor mount`, `fw ram`, `fw emi`, `consys up` from a cold
boot reaches **0x18002600 = 0x1D1E**, stable, with **0x18007104 = 0xB04** — and
that PC is not a number this tree invented, it is the exact value MIUI's own
driver logs on the working stack (`consys_hw_reset_bit_set: 0x18007104(0xb04)`).
Two independent stacks agree on the post-boot program counter. This is step 7 of
the order below.

Five things had to be right at once, and each was wrong before:

* **The EMI base is 0xAB000000** (already recorded from the working-stack
  capture) and the three `_ram_` images are what goes there, not the
  `soc1_0_patch` file this tree had spent its staging on. MIUI's boot log names
  all three and their offsets:

  ```
  soc1_0_ram_mcu_2a_1_hdr.bin   EmiOffset=0x0       payload 0x1dff0
  soc1_0_ram_bt_2a_1_hdr.bin    EmiOffset=0x80000   payload 0x8b63d
  soc1_0_ram_wifi_2a_1_hdr.bin  EmiOffset=0x140000  payload 0x30064
  ```

  **The earlier ruling-out had it backwards.** "The `_ram_` images are type 0xf0,
  not ROM patches, staging them would have been the obvious wrong guess" — they
  are exactly what the vendor stages into EMI before reset release. The `type`
  byte distinguishes EMI images (bt/wifi/mcu `_ram_`) from the STP-fragmented
  normal patch (`soc1_0_patch_mcu`), which is downloaded *after* 0x1D1E to a
  running chip. `fw ram` stages the three; each verifies against its own u32 at
  file offset 0x18 (`0xf0000011`, `0xf0080011`, `0xf0140011` — the CONN-side
  address 0xF0000000 + EmiOffset), the same field the launcher reads.

* **The reset goes up before the power domain, not after.** MTCMOS PWR_RST_B
  boots the MCU (measured earlier); the vendor keeps WDT_SWSYSRST bit 12
  asserted from before its `clk_prepare_enable("conn")` until after the firmware
  is staged, so the MCU's first instruction ever runs with the images already in
  EMI. The old `consys up` powered the domain first — letting the MCU boot into
  garbage EMI and park at 0x4fd0 — then asserted/released WDT, which **does not
  reboot the MCU from firmware** (measured: `consys watch`'s WDT bracket drops a
  running MCU straight back to 0x4fd0 with the firmware still intact in EMI). So
  everything must be in place before the MTCMOS boot, and a warm `consys up` now
  cycles the domain off first to force a real boot.

* **Slot 39's clears are relative to the coredump block, not to EMI base.** The
  working stack says so in words: `consys_reset_emi_coredump: Reset EMI(0xF0068000
  ~ 0xF0068400) and (0xF0070400 ~ 0xF0078400)`. The disassembly's `memset_io(EMI,
  0, 0x400)` was read against the wrong pointer. **The old clear was destructive:**
  EMI offset 0 is where the MCU boot image lives, so clearing the first kilobyte
  *after* `fw ram` was zeroing the firmware. `conn_emi_clear` now clears only the
  coredump/mailbox area at EMI+0x68000.

* **CONN alone (SPM 0x320) is the domain**, confirmed again — 0x304 and 0x33c
  (VEN, VPU_VCORE per clk-mt6785-pg.c) are not touched.

**The MPU bracket the working stack does is still not done here**, and it does
not stop the boot: MIUI disables EMI MPU protection, writes the section, and
re-enables it (`kalSetEmiMpuProtection ... enable: 0 / enable: 1`). This tree
writes into the window with no such bracket and the MCU boots anyway, so on a
cold ApexRift the window is writable — but this is the one piece of the working
sequence still unmatched.

### It is intermittent, and that is unexplained

From a freshly flashed cold boot the sequence reaches 0x1D1E reliably. In a
session where CONSYS has already been powered once, the same steps often land at
**0x18002600 = 0x2** instead — a value the *firmware* writes (the bare ROM with
empty EMI sits at 0x4fd0, so 0x2 is past ROM), and it sticks there rather than
climbing. So the firmware boots partway and stalls. The deciding variable is not
yet pinned down; the warm-boot domain-off cycle was added to make the boot a real
one and did not fully settle it. **A genuinely cold flash is the reliable path
for now.**

### The chip talks: a well-formed STP frame comes back

**This is the result the whole bring-up was aiming at.** With 0x1D1E up and the
PC at 0xB04, sending a WMT command over BTIF and reading the port produces, on a
fresh boot, **twelve bytes back**:

```
80 40 06 00   02 03 02 00 00 03   00 00
```

and that is a complete, correctly-formed STP frame, not noise:

* `80` — STP sync, exactly the mode-0 header this tree builds;
* `40` — type nibble 4 (WMT) in the top, length-high 0 in the bottom;
* `06` — length 6;
* `00` — the mode-0 header checksum byte;
* `02 03 02 00 00 03` — a six-byte WMT **event**: packet type 0x02, opcode 0x03,
  a 16-bit length 0x0002, parameters `00 03`. It matches the vendor module's own
  event template in `.data` (`ff 02 03 02 00 00 03`) byte for byte;
* `00 00` — the mode-0 zero trailer.

So the receive path this tree spent a session proving with loopback now carries a
real frame **from the chip**, the chip is running STP, and it frames its replies
exactly as `stp_send_data_no_ps` documents. A silence from the chip is, for the
first time, a fact about the chip rather than about this end.

**It is a reply to the command, not a wakeup artifact.** `btif wake` alone —
pulsing the WAK line and reading, with no command sent — returns **zero** bytes
on the same booted firmware. The frame only appears when command bytes are sent,
so it is a response to them.

### What is not yet working: it answers once, then goes quiet

The frame comes back on the **first** command after a boot. A second identical
command, and every one after, gets nothing — the chip has entered a state
(power-save, or awaiting a handshake this tree does not complete) where it stops
replying. And the framed `FUNC_CTRL(BT,on)` this tree builds does not by itself
elicit the frame the way the longer raw REG_RW-shaped send did; which byte
sequences the chip answers, and how to keep it answering, is the open work.

Two facts bound it:

* **The vendor's first traffic is un-framed.** `wmt_ctrl_tx_ex` calls
  `mtk_wcn_stp_send_data_raw` — no STP header, no CRC — whenever STP is not yet
  "ready", which is a freshly booted firmware's state. So the command going out
  un-framed while the reply comes back framed is consistent with the vendor, not
  a contradiction.

* **The working stack wakes the chip and waits ~27 ms for an ACT** before STP is
  usable (`_stp_psm_do_wait: +Total waits for ACT takes 26980 usec`), with a
  `conn2ap_btif0_wakeup_out_b` EIRQ from the chip back to the AP. This tree
  drives `ap_wakeup_consys` (BTIF WAK) and waits, but never reads the chip's
  wakeup-out line. Keeping the chip awake across commands — that EIRQ and the PSM
  handshake around it — is step 8's remainder.

The framing is settled by measurement, not choice. A mode-1 frame (header
checksum + CRC-16 trailer, `btif cmdc`) does not even move the PC off 0xB04 —
the firmware's initial RX does not run the checksummed path — whereas the raw
20-byte REG_RW payload (`btif raw`, no STP header at all) is what draws the
reply. So the chip's power-on RX wants **un-framed** WMT, and the STP header it
puts on its *own* replies is a TX convention, not a symmetry it requires of the
host yet. That is consistent with `wmt_core_hw_check` sending its first
`wmt_core_reg_rw_raw` through `mtk_wcn_stp_send_data_raw`.

And the command matters: the exact REG_RW read (`01 08 10 00 00 01 00 01 08 ...
ff ff 00 00`) is answered; a bare `FUNC_CTRL(BT,on)` (`01 06 02 00 00 01`) as a
first command is not, and once knocked the firmware back to 0x4fd0. The vendor
sends REG_RW, chip-id and version reads, and a normal-patch download over STP
*before* any FUNC_CTRL — so FUNC_CTRL failing first is expected, and the ordered
init script is what step 8 still needs.

The EMI layout descriptor was also read out of `.data` (`mtk_wcn_emi_addr_info`),
and it confirms the coredump/mailbox geometry the clears now use: base
`0xf0068000`, and the two reset regions at `+0x00..0x400` and `+0x8400..0x10400`
relative to it.

New shell surface for this work: `fw ram` (stage the three EMI images), `consys
reboot` (WDT bracket with staged firmware — proves the WDT reset does *not*
reboot from firmware), `consys mail` (read the coredump/mailbox through
invalidated cache lines), `btif wmt raw` (un-framed WMT), `btif raw <hex>...`
(arbitrary un-framed bytes with full post-state).

## WMT command/response works, 2026-09-02

**The chip now answers real WMT commands, not just the wake — with values that
three independent sources agree on.** The missing combination was *0xFF first,
then the framed command*: the un-framed `0xFF` (`WMT_SET_WAKEUP_WAKE_CMD_RAW`)
wakes the chip, and the command that follows must be an STP mode-0 (BTIF MAND)
frame. The previous sessions had each half but never the pair — `btif cmd`
pulsed the BTIF WAK *line* (which does not wake the STP layer: `wake reply
bytes 0`) and `btif raw` sent the command *un-framed* (whose `0xFF` mask bytes
the chip re-parses as another wake, drawing back only the WAKEUP_EVT — measured:
a 21-byte `ff 01 08 …` un-framed reg read returns exactly the 12-byte wake
event, nothing more).

Why the framing is the hinge: in `wmt_core_stp_init` the STP layer is *enabled*
in **BTIF MAND mode** before `wmt_core_hw_check` sends its first `reg_rw`, and
MAND mode's `stp_send_data_no_ps` header (`0x80`, `(type<<4)|lenhi`, `lenlo`,
`0x00`, zero trailer) is byte-for-byte this tree's mode 0. So the vendor's very
first command *is* a mode-0 frame — and inside a frame the payload's `0xFF`
bytes are consumed as data by their declared length, not scanned as a wake.

Measured, from a cold flash, `vendor mount` → `fw ram` → `fw emi` → `consys up`
(reaching 0x1D1E/0xB04), then `btif hwck`:

```
GEN_HCR 0x80000008  ->  80 40 10 00 02 08 0c 00 00 00 00 01  08 00 00 80  32 66 00 00  00 00
GEN_HVR 0x80000000  ->  80 40 10 00 02 08 0c 00 00 00 00 01  00 00 00 80  00 8a 00 00  00 00
GEN_FVR 0x80000004  ->  80 40 10 00 02 08 0c 00 00 00 00 01  04 00 00 80  00 8a 00 00  00 00
```

Each is a complete `WMT_SET_REG_RD_EVT`: opcode 8, one register, the **address
echoed** in bytes [8..11] (a check the vendor makes) and the **value** in
[12..15]. So:

| register | value | agrees with |
|---|---|---|
| GEN_HCR (chip id / HW code) | **0x6632** | the `case 0x6632` in `wmt_core_hw_check` |
| GEN_HVR (hw version) | **0x00008a00** | MIUI's `HW[0x00008a00]`; patch-file version 0x008a; 0x18002000 |
| GEN_FVR (fw/rom version) | **0x00008a00** | — |

Three sources agreeing on 0x8a00 is what makes this a measurement and not a
lucky echo. The address-echo is the second check: a stuck or noise reply would
not carry `0x80000000` back in the right field.

**More of the vendor's `sw_init` runs, in mode-0, in one awake window** (`btif
wmtinit`: one `0xFF` wake, then commands back to back so the chip never sleeps
mid-sequence):

```
set chipid 0x6785   01 02 05 00 11 85 67 00 00   ->  02 02 01 00 00           (WMT_SET_CHIP_ID_EVT)
a-die query         01 02 01 00 12               ->  02 02 05 00 00 01 8b 31 66
WMT_RESET           01 07 01 00 04               ->  02 07 01 00 00           (WMT_RESET_EVT)
```

The a-die reply carries **0x6631** in the low half — the part MediaTek names on
the vendor partition (`mt6631_fm_v1_patch.bin`) and the value MIUI logs
(`A DieID = 0x6631`). So the transport now carries a correctly-parsed reply from
the chip for opcodes 2, 7 and 8, with contents that match the working stack.

### Where step 8 stops: RF calibration wants the normal patch

`btif wmtinit` gets through the register reads, `set_chipid` and the a-die query
and then **stalls at RF calibration** (`01 14 01 00 01`, opcode 0x14): zero bytes
back, in an 800 ms and separately a 4 s window, from a chip that answered the
three commands before it in the same breath. `FUNC_CTRL(BT,on)` after it is also
unanswered, and — sent to a chip whose calibration never completed — it
**corrupts the EMI firmware image**: the next `consys up` re-boots to 0x4fd0
(bare ROM), so a `fw ram` re-stage is needed to recover. This is the same
"FUNC_CTRL knocks the firmware back to 0x4fd0" the earlier section saw, now
located: it is FUNC_CTRL run *before* a completed calibration.

The vendor downloads the **normal patch** (`soc1_0_patch_mcu_2a_1_hdr.bin`, the
STP-fragmented one — not the three `_ram_` EMI images, which are already staged)
*before* `set_chipid`/calibration, and the RF-calibration opcode is very likely
code that patch adds. So the ordered init is:  ✓ reg reads · ✓ set_chipid · ✓
a-die · **✗ normal-patch PDA download** · calibration · FUNC_CTRL. The
PDA-download of that patch (`mtk_wcn_soc_pda_patch_dwn`: a `WMT_PATCH_PDA_CFG_CMD`
with target address and size, then a 12-byte PDA header and 1000-byte fragments
streamed **raw/un-framed**) is the next step.

### The 0x2 warm-boot stall, characterised

The intermittency has a cause, not just a frequency. **0x18002600 = 0x2 is what
you get after the MCU has once been booted with no valid firmware in EMI.** The
deciding variable is the state of EMI at the MCU's *first* MTCMOS power-on:

* stage the three `_ram_` images (`fw ram`) **before** the first-ever `consys up`
  of a boot, and it reaches 0x1D1E reliably — and a later warm `consys up`
  (domain-off cycle + re-boot) also reaches 0x1D1E;
* let `consys up` run once with empty or half-staged EMI (e.g. the console
  dropping the leading `f` of `fw ram`, so it never staged), and the MCU boots
  garbage; from then on **every** warm `consys up` in that session stalls at 0x2
  and only a cold flash clears it.

So the fix is procedural: `fw ram` must succeed before the first `consys up`,
and a genuinely cold flash is the reset that recovers a contaminated subsystem.
The console's busy-truncation of a command's first byte is a real hazard here —
send `fw ram` after a settling gap and verify `images staged 3`.

New shell surface: `btif hwck` (the three GEN reg reads), `btif reg <addr>`
(one WMT register read), `btif wcmd <hex…>` (0xFF wake + one mode-0 WMT command),
`btif stp2 <hex…>` (same, STP type 2 for HCI), `btif wmtinit` (the sw_init burst
in one awake window).

## Order of work

1. ~~Power the supply rails, confirmed from the PMIC monitor.~~ Done.
2. ~~Read the `vendor` partition, so the firmware and the driver are reachable.~~ Done.
3. ~~Get `wmt_drv.ko` off the phone and confirm it is readable.~~ Done — see
   above; the call graph of `mtk_wcn_consys_hw_pwr_on` resolves cleanly.
4. ~~Map offsets onto physical bases.~~ Done — `conn_reg` above, and a first
   pass over the ops implementations naming 28 registers.
5. ~~Read the individual power-on ops functions properly, with order, values and
   conditions, rather than the set of addresses they touch.~~ Done — the
   sequence above. Two gaps in this tree's own rail handling fell out of it.
6. ~~Power the connectivity subsystem so it answers at all.~~ Done — CONN alone
   (SPM 0x320) suffices; 0x18002000 reads 0x8a00 and the A-die identifies itself
   as 0x10020600, from a cold boot, driven entirely by this tree.
6b. ~~Prove the transport.~~ Done — BTIF's real register map from the GPL
   driver, loopback passing in both directions, and the MCU's program counter
   at 0x18007104 showing a ROM that executes.
7. ~~Load the MCU firmware.~~ Done — the three `_ram_` images into EMI at
   0xAB000000 (offsets 0x0 / 0x80000 / 0x140000), reset asserted before the
   MTCMOS boot so the MCU's first instruction runs with them in place. From a
   cold flash, **0x18002600 reaches 0x1D1E and 0x18007104 parks at 0xB04,
   matching the working stack**. Intermittency on a warm boot is open.
8. Bring WMT up. **Mostly done:** the chip answers real WMT commands, not just
   the wake — the three GEN register reads (chip id 0x6632, hw/fw version
   0x8a00, addresses echoed), `set_chipid`, the a-die query (0x6631) and
   `WMT_RESET`, all in mode-0 framing after a `0xFF` wake, with contents that
   match the working stack. The pair that unlocked it was *0xFF wake first, then
   the framed command* (not the WAK line, not un-framed). See *WMT command/
   response works* above. **Now done** — the normal-patch PDA download
   (`soc1_0_patch_mcu`) lands at `0x0001C000` and runs, RF calibration returns a
   real power table and `FUNC_CTRL(BT)` answers. See *The patch downloads, runs,
   and calibrates* at the end of this document; the whole difference was one byte
   of the download address.
9. Bluetooth. **Controller done** — HCI Reset and Read Local Version both
   answered, manufacturer 0x0046 (MediaTek), over **STP type 0** (this list
   used to say type 2, which is GPS). See *Step 9: the controller answers HCI*.
   **Remaining:** an event loop, the ACL data path, and anything above it —
   nothing connects to anything yet.
10. WiFi: **a second bring-up, not an extension of this one.** WiFi does not
    use BTIF at all; it goes over the HIF with DMA rings in EMI
    (`CONN_HIF_ON_BASE`, `CONN_HIF_PDMA_BASE`), and
    `WIFI_RAM_CODE_soc1_0_2a_1.bin` is a separate firmware download from the
    STP patch. `FUNC_CTRL(WIFI, on)` is the cheap first probe. Then the 802.11
    station MAC, then WPA2. **There is no cheap first step** -- see *FUNC_CTRL
    for WiFi is not how WiFi is turned on* below; this list used to claim there
    was. **WPA2's crypto is now done** — it was absent when
    this list was written (TLS 1.3 here is ChaCha20-Poly1305 and deliberately
    never needed any of it), and is now seven gated primitives in `crypto/`:
    SHA-1, HMAC-SHA1, PBKDF2, AES-128, CCM, the 802.11i PRF/PTK, and AES Key
    Wrap. Each is judged against the standards' own published vectors. **That
    is arithmetic, not association** — it means the handshake's maths is ready
    for a radio that cannot yet carry a frame.

Steps 7 and 8 are done. Step 9's controller half is done. **Step 10 is the
largest thing left in this document**: a second radio bring-up, then the 802.11
station MAC. The crypto that this section once listed as the other half of the
work is finished. Nothing here should be read as suggesting the radio is.

## Getting files off the phone

`vendor dump` emits hex over the console and `vendor sum` computes FNV-1a over
the whole file on the device; `tools/vendor-pull.py` reassembles the captures and
verifies against that checksum. The console is used because the CDC-EEM link,
which works, cannot carry it: the desktop firewall drops inbound TCP and this end
had no listener when that was written, so bulk transfer over IP was unreachable
in both directions. `tcp_listen`/`tcp_accept` now exist (`net/tcp.kr:586`), so
the second half of that reason is gone; the desktop firewall is still the first
half, and the console path has not been retired because nothing has retested it.

Rate is roughly 65 KiB per 100 s, so `wmt_drv.ko` is about an hour in nine
chunks.

## The patch downloads, runs, and calibrates: 2026-09-02

Step 8 is done. `vendor mount`, `fw ram`, `fw emi`, `consys up`, `btif btup`
now takes the chip all the way from ROM to a calibrated, patched firmware:

| step | answer |
|---|---|
| PDA config (opcode 1) | `02 01 01 00 00` — the exact `WMT_PATCH_PDA_CFG_EVT` |
| 12-byte PDA header + 22320 body bytes | streamed, PC steady at `0xB04` |
| `WMT_RESET` (opcode 7) | `02 07 01 00 00` |
| `set_chipid` 0x6785 (opcode 2) | `02 02 01 00 00` |
| a-die query | 9 bytes, carrying `8b 31 66` |
| **RF calibration (opcode 0x14)** | **454 bytes — `02 14 c2 01 …`, a 0xC2-byte payload** |
| `FUNC_CTRL(BT, on)` (opcode 6) | 5 bytes — `02 06 01 00 00`, **status 0** |
| MCU program counter afterwards | **`0x0001E654`** |

Byte counts above are STP **payload** lengths, with the 4-byte header and
2-byte trailer stripped. An earlier version of this table quoted whole-frame
counts for the short replies and, for `FUNC_CTRL`, a number that was not its
reply at all — see *Reading frames, not bytes* below.

The calibration payload is not a status word. It is a descending curve —
`86 84 84 82 82 82 80 80 80 7c 7a 7a 78 78 78 76 …` — which is what an RF power
table looks like and what nothing in this tree could have fabricated.

And `0x0001E654` is the proof that the patch is *running*: the download target is
`0x0001C000` and the body is 22320 bytes, so the patch occupies
`[0x1C000, 0x21730)` and the PC is sitting inside it. Before this, the PC was
`0x00000000`.

### What was wrong: one byte of the download address

The patch was being sent to **`0x0001C011`** instead of `0x0001C000`.

The four bytes at patch-file offset `0x18` are `u4PatchVer` in `WMT_PATCH`
(`ucDateTime[16]`, `ucPLat[4]`, `u2HwVer`, `u2SwVer`, `u4PatchVer` — 28 bytes),
and this tree read all four as a little-endian address. The kernel does not
parse them at all: `mtk_wcn_soc_pda_patch_dwn` takes `addressByte` from
`wmt_ctrl_get_patch_info`, which copies `pPatchinfo->addRess`, which reaches the
kernel by `copy_from_user` from `WMT_IOCTL_SET_PATCH_INFO`. The address is
computed in **userspace**, by the launcher:

```c
gPatchNum = (patchInfo[0] & 0xF0) >> 4;
gDwonSeq  = (patchInfo[0] & 0x0F);
memcpy(gStpPatchInfo.addRess, patchInfo, 4);
gStpPatchInfo.addRess[0] = 0x00;      /* <-- the line that was missing here */
```

The low byte is not address bits. Its high nibble is the number of patches and
its low nibble is this patch's download sequence, and the launcher overwrites it
with zero before the address is used. On this handset those bytes are
`11 C0 01 00`: one patch, sequence one, address `0x0001C000`. `0x0001C000` is
16-byte aligned; `0x0001C011` is not, which is the tell that was there to be
read.

**Why the symptom was so misleading.** Everything about the transfer was
correct, so every observable said success: the chip answered the config command
with the vendor's own event template, accepted the header, and took all 22320
bytes with the PC steady at `0xB04` throughout. Only afterwards did it jump to
`0x00000000` and stop answering. A clean stream followed by a dead MCU reads as
"the stream corrupted the chip" — the earlier note here called it a stream
crash and started looking for flow control and fragment pacing. It was neither.
The bytes arrived intact at an address that was not code.

**The null, on the same image.** Changing that one byte back to `0x0001C011`
returns the whole chain to zero-byte answers and `pc 0x00000000`; `0x0001C000`
returns 11, 11, 15, 256 and 204 bytes and a PC inside the patch. Same firmware,
same staging, same fragment pacing — one byte of address.

### An instrument trap, recorded because it nearly became a finding

The first attempt at this measurement sent all five console commands in one
write. The shell dropped a character: `fw ram` arrived as `w ram` and was
refused as an unknown command, so no firmware was staged. `emi first word` read
`ffffffff`, `consys up` reported `0x18002600 = 0x4fd0`, the MCU stayed in its
ROM loop at `0x2692`, and **every** BTIF transmit then failed with
`E_BTIF_TX_TIMEOUT` (270) — because the chip side of the BTIF link is only
clocked once its firmware is up.

Read without checking the top of the capture, that run says the BTIF
transmitter is dead. It is not; it works in the very next run.

It happened a second time while listing `/firmware`, with a second `krconsole`
still holding the port: `vendor ls /firmware` arrived as `ve /firmware`. So the
rule is **one console process at a time, one command per session** — a second
reader on the same ACM device loses a burst out of the middle of the write, not
merely a leading character.

The general form: a capture is not evidence until the commands in it are
confirmed to be the commands that were sent. Both of these runs would have been
read as hardware findings, and both were the instrument.

### Still open

`post-patch bytes 0` — there is no patch-completion event. The vendor does not
wait for one either (`wmt_core_tx` with the raw flag, no per-fragment event), so
this may be correct rather than missing, but it has not been confirmed.

The version check the launcher performs is not implemented here: it reads
`u2SwVer` big-endian from offset 22 and skips any patch where
`(patchVer ^ fwVersion) & 0x00ff` is non-zero, with `fwVersion` queried from the
chip (`WMT_IOCTL_GET_CHIP_INFO, 2`). This tree selects its patch by filename.
**Measured, not assumed: that is the same choice here.** `vendor ls /firmware`
shows exactly one `soc1_0_patch_*` file, so there is nothing for a version check
to choose between:

```
soc1_0_patch_mcu_2a_1_hdr.bin      <- the normal patch, STP-downloaded
soc1_0_ram_mcu_2a_1_hdr.bin        <- the three EMI images
soc1_0_ram_bt_2a_1_hdr.bin
soc1_0_ram_wifi_2a_1_hdr.bin
WIFI_RAM_CODE_soc1_0_2a_1.bin      <- step 10 will need this
BT_FW.cfg  WMT_SOC.cfg             <- unread; worth reading before step 9
mt6631_fm_v1_patch.bin             <- FM, a different subsystem
soc3_0_*                           <- a different SoC family, not this handset
```

`soc1_0` is this chip; the `soc3_0_*` images belong to the MT6885/6893 family
and are present only because the vendor partition ships one firmware set for
several boards. The check still belongs in the code before a second `soc1_0`
patch ever appears, but it is not what was standing between here and Bluetooth.

`FUNC_CTRL`'s 204-byte reply has not been parsed — the leading bytes look like
the tail of the calibration event still draining into the collect window rather
than framed data, so the receive path needs a proper STP frame reader before
that answer means anything. That is step 9's first job.

## Reading frames, not bytes: 2026-09-02

`FUNC_CTRL(BT, on)` now answers `02 06 01 00 00` — opcode 6, one payload byte,
**status 0**. Bluetooth is enabled on the chip, which is what step 9 needs.

It took two fixes, and the first was a retraction.

### The 204-byte FUNC_CTRL reply was not a reply

**This document, and the commit that added the section above, both claimed
`FUNC_CTRL` answered with 204 bytes. It answered with nothing.** Those 204 bytes
belonged to the calibration event.

`btif_collect` drained whatever was readable into a **256-byte** buffer for a
fixed time and returned a count. The calibration reply is one frame of 460
bytes, and its length is a **twelve-bit field split across two header bytes**:

    hdr 80 41 c6 00
    len = ((hdr[1] & 0x0F) << 8) | hdr[2] = (1 << 8) | 0xC6 = 0x1C6 = 454
    frame = 4 header + 454 payload + 2 trailer = 460

So the collect returned 256 — the buffer, not the frame — and the next command's
collect returned the remaining **204**. `256 + 204 = 460`. The WMT header inside
agrees independently: `02 14 c2 01` declares 450 payload bytes, and `4 + 450 =
454`.

A byte count of 204 looks like a healthy answer. That is the whole reason it was
believed, and it is the reason a receive path that cannot say where a frame ends
is not an instrument. `stp_recv` now reads the header, takes exactly `len`
bytes, takes the trailer and checks it; the buffer is **4096** because twelve
bits of length allows 4095 and anything smaller is the same bug waiting for a
bigger reply.

Four codes rather than one — 273 silent, 274 partial, 275 out of sync, 276 bad
CRC — because they send an operator to four different places. Resync is counted
and printed even when a frame is eventually found, since skipping quietly is how
a desynced stream reads as a healthy one.

### And then FUNC_CTRL was being sent 800 bytes long

With real frames being read, `FUNC_CTRL` reported `no frame, error 273` — silent.
That exposed a second defect the byte counter had masked completely.

`beg_wmt_step(label, len, ms)` takes the command length and a timeout, and four
call sites passed **the timeout in the length slot**:

    beg_wmt_step("calibration bytes", 1500, 1500)    /* len is 5  */
    beg_wmt_step("func_ctrl bt bytes", 800, 800)     /* len is 6  */

`WMT_CMD` is 256 bytes. So `stp_send` declared 800 bytes in the STP header and
transmitted 544 bytes of whatever static follows the buffer. Calibration
survived it — the chip reads the WMT payload-length field and ignores the tail —
but `FUNC_CTRL` behind 800 bytes of garbage got no answer at all.

Both are now the real lengths, and `beg_wmt_step` **refuses** a length past the
buffer with its own code (**277**) rather than clamping: a clamp would send a
well-formed command of the wrong length, which is precisely the failure that hid
here for a session.

### What this cost, stated plainly

Two wrong things were reported as working. The byte-counting receive path could
not distinguish a frame from a fragment, so it reported a fragment of one
command's answer as another command's success — and the command that was
genuinely broken was the one whose failure it concealed. Neither error was in
the chip, the framing, or the patch. Both were in the instrument.

The rule this earns: **a receive path that reports a count instead of a frame
cannot be used as evidence.** Where a protocol carries a length, read it.

## Step 9: the controller answers HCI, 2026-09-02

Bluetooth works at the controller level. `btif btup` then `btif hci 0`:

```
04 0E 04 01 03 0C 00                            HCI Reset -> Command Complete, status 0
04 0E 0C 01 01 10 00 09 7F 25 09 46 00 DB FF    Read Local Version
```

| field | value |
|---|---|
| HCI version | **9** — Bluetooth 5.0 |
| HCI revision | `0x257F` |
| LMP version | **9** |
| **Manufacturer** | **`0x0046` — MediaTek** |
| LMP subversion | `0xFFDB` |

`0x0046` is the answer that cannot be manufactured by accident: it is the
Bluetooth SIG's company identifier for MediaTek, arriving from the chip on a
link this tree built from the register map upwards.

### There is no layer between HCI and STP

The vendor's BT character device is one line: `mtk_wcn_stp_send_data(buffer,
count, BT_TASK_INDX)` in `stp_chrdev_bt.c`. Whatever the Bluetooth stack writes
to `/dev/stpbt` goes into the STP payload unchanged. So an H4 packet **is** the
payload, and the only thing this end has to get right is the type nibble.

**Bluetooth is STP type 0.** The roadmap in this document previously said "STP
framing, then HCI" over *type 2*, which is GPS. The numbering comes from
`stp_exp.h`: BT 0, FM 1, GPS 2, WIFI 3, WMT 4, STP 5, ANT 7, COEX 8 — and
`WMT = 4` matching the value already proven on this handset is what identifies
that enum as the right one rather than a plausible one.

### Both framing modes work, which is a fact and not a conclusion

Mode 0 (zero header checksum, zero trailer) and mode 1 (sequence/ack in
`hdr[0]`, a header checksum, a CRC-16 trailer) produce **byte-identical**
replies. The vendor's BT path calls the mode-dependent `mtk_wcn_stp_send_data`,
and nothing here has run the STP configuration that would select mode 1, so
mode 0 is what this tree uses.

What that does **not** establish is that the chip validates mode 1's extra
fields. A controller that ignores them would look exactly like this. Worth a
deliberate test — a mode-1 frame with a knowingly wrong CRC — before any code
depends on the chip checking.

### A wrong field under a right-looking label

The first version of this readout printed `manufacturer (0046 = MediaTek)` and
the value `0x4609`. The bytes were right and the extraction was not: Read Local
Version's return parameters after the 7-byte Command Complete preamble are
`HCI_Version(1)`, `HCI_Revision(2)`, `LMP_Version(1)`, `Manufacturer(2)`,
`LMP_Subversion(2)`, so the manufacturer is at payload offset **11..12**, not
10..11. Reading 10..11 spliced `LMP_Version` onto the low half of the
manufacturer and printed the result under a label asserting what it should have
been.

Recorded because it is the same defect class as the 204-byte reply two sections
up, in a much smaller space: **the label was not derived from the data.** A
reader who trusted the label would have carried `0x4609` forward as a
manufacturer id. The fix prints revision and subversion too, so the whole
structure is visible rather than one summarised field:

```
hci version (9 = Bluetooth 5.0) 00000009
hci revision                    0000257f
lmp version                     00000009
manufacturer (0046 = MediaTek)  00000046
lmp subversion                  0000ffdb
```

Printing every field is the cheap defence here. A single summarised value has
nothing to disagree with; five fields that must all be plausible at once do —
and had `LMP_Version` been printed alongside the manufacturer the first time,
the shared `09` would have made the splice obvious.

### What step 9 has not done

A controller answering Command Complete is not a Bluetooth stack. There is no
HCI event loop, no ACL data path, no pairing, no GAP or L2CAP — so nothing
connects to anything yet. Scanning is the next command worth sending, and the
desktop's own adapter is the obvious thing to look for.

## The radio receives: an LE scan and an inquiry that finds the desktop

Everything before this section was **this end talking to a chip over a wire, and
the chip answering**. A received packet is different in kind: it was transmitted
by another device, arrived at this antenna, and came up through the stack. No
amount of correct register poking produces one.

### LE scan — a real advertisement, decoded

    04 3E 1B 02 01 00 00  BB 0B 00 00 00 C0  0F  02 01 06  03 03 B0 FF
    07 FF C0 00 00 00 0B BB  A4

| field | value |
|---|---|
| subevent | `0x02` Advertising Report |
| event type | `0x00` ADV_IND, connectable undirected |
| address | `C0:00:00:00:0B:BB`, public |
| RSSI | `0xA4` = **−92 dBm** |
| flags | `0x06` — LE General Discoverable, BR/EDR not supported |
| service UUID | `0xFFB0` |
| manufacturer data | company `0x00C0`, then the device's own address |

The advertising data parses as clean TLV — three well-formed structures that end
exactly where `data_length` says. That is the part that cannot be an accident.

### Classic inquiry — the desktop, by address

`btif inq 4` sends `HCI_Inquiry` with the General Inquiry Access Code
(`0x9E8B33`) and gets a Command **Status** rather than a Command Complete —
inquiry runs for seconds, so the controller acknowledges and reports later:

    04 02 0F 01  FF EE DD CC BB AA  01  02 00  04 01 7C  73 18

| field | value |
|---|---|
| BD_ADDR | **`AA:BB:CC:DD:EE:FF`** — the desktop's `hci0` (redacted) |
| class of device | `0x7C0104` |
| major class | `0x01` **Computer** |
| minor class | `0x01` Desktop workstation |
| service classes | Rendering, Capturing, Object Transfer, Audio, Telephony |

Two independent things agree: the address matches the host adapter, and the
class of device says "desktop computer" without anything here being told what to
expect.

**Why both an LE scan and an inquiry.** They are not redundant and the
difference is a trap. An LE scan only sees devices that *advertise*. A host that
BlueZ reports as "discoverable" is discoverable over **BR/EDR** — it answers an
inquiry; it does not advertise. So the LE scan could never have seen the
desktop however well it worked, and reading that absence as a radio fault would
have been wrong. The desktop's LE advertisement registration failed outright
(`org.bluez.Error.Failed`), which is what made the distinction concrete.

### Three field extractions, three off-by-ones, and the rule that fixes it

In one session the manufacturer id in Read Local Version, the address in Read
BD_ADDR and the address in an advertising report were **all** extracted from the
wrong offset. The advertising one read 6..11 instead of 7..12 — including
`address_type` and dropping the last address byte — and printed `num_reports`
under a label saying "type".

Two of the three printed **only the derived value**, which made them
unfalsifiable from the log: `bd_addr 00:00:46:76:63:01` and
`adv from 00:00:00:0b:bb:00` are both plausible-looking and both wrong, and
nothing in the output could contradict them.

So `beg_stp_dump()` now prints the whole payload beside every derived field, and
the rule is: **a derived field is printed with the bytes it came from, or not at
all.** Five fields that must all be plausible at once catch what one summarised
field cannot — the shared `09` between `LMP_Version` and the spliced
manufacturer would have been visible immediately.

### Two counting traps in the same measurement

**Duplicate filtering is not a packet rate.** The first LE scan set
`Filter_Duplicates = 1` and reported one advertising report in eight seconds,
which reads like a barely-working receiver. It is not: with filtering on, each
unique advertiser is reported **once**, so one report means one device in range.
It is off now.

**The console is slower than the radio.** Printing a 30-byte raw dump over the
USB console takes longer than the gap between advertising packets, and BTIF's
receive FIFO is 16 bytes — so packets are dropped while printing. Two reports in
eight seconds is a print rate, not a reception rate. Anything that wants a real
count must not print each packet.

### The controller's BD_ADDR is not this phone's address

`Read BD_ADDR` returns `00:00:46:76:63:01`, which has no plausible OUI for this
handset. The likely reason is that the real address lives in NVRAM and is loaded
into the controller by the vendor stack, which this tree has never done — so
what comes back is the firmware default. **That is a hypothesis, not a
finding**: the check is to boot rooted MIUI and read the address it reports.
Recorded rather than assumed because a wrong local address will matter the
moment anything tries to pair.

### What is still not done

A controller that scans and inquires is still not a Bluetooth stack. No event
loop (the shell drives every command synchronously), no ACL data path, no
pairing, no L2CAP, no GAP. Nothing can connect to anything yet.

## FUNC_CTRL for WiFi is not how WiFi is turned on: 2026-09-02

Step 10 said `FUNC_CTRL(WIFI, on)` was "the cheap first probe" -- one opcode on
the WMT channel that already works, no HIF, no PDMA, no firmware download. It is
not a probe of anything.

Sent to the running, patched, calibrated firmware, `01 06 02 00 03 01` comes back
`02 06 01 00 00`: a FUNC_CTRL event with status 0. That is byte-identical to the
Bluetooth reply, and reading it as success is exactly the mistake this document
has already recorded twice.

**The control.** `btif func <n>` sends FUNC_CTRL for an arbitrary function number
so the WiFi result can be falsified:

| function | in `ENUM_WMTDRV_TYPE_T`? | reply |
|---|---|---|
| `0x03` WIFI | yes | `02 06 01 00 00` |
| `0x02` GPS | yes | `02 06 01 00 00` |
| `0x0C` | no, past `WMTDRV_TYPE_MAX` | `02 06 01 00 00` |
| `0x7F` | no | `02 06 01 00 00` |

**A function number that does not exist is acknowledged identically.** So status 0
does not distinguish an accepted function from an ignored one, and nothing about
the WiFi reply says WiFi. A register witness agrees: 64 words at `0x18002000`
are byte-identical before FUNC_CTRL, after the invalid `0x7F`, and after WiFi.

**The vendor source says why.** `wmt_core_func_ctrl_cmd` is called with
`WMTDRV_TYPE_BT` and `WMTDRV_TYPE_ANT`, and **with nothing else** -- WiFi never
goes through this command on this chip. `wmt_func_wifi_on` takes the SOC branch,
which calls `mtk_wcn_wlan_probe()`: the WLAN driver's own probe, on the host
side, with no WMT command in it at all. The COMBO branch that does send one is
for a different chip type.

`wmt_ic_soc.c` adds the other half: **WiFi carries its own ROM patch into EMI**,
at its own `patchEmiOffset` and behind an MPU protection window
(`mtk_wcn_wlan_emi_mpu_set_protection`), separate from the MCU patch `btif btup`
already downloads.

**So the WiFi path is the firmware download plus HIF/PDMA, entire**, and the
estimate that step 10 is "the largest thing left in this document" stands
without the discount this section removes.

Also settled while getting here: `WMTDRV_TYPE_WIFI = 3`, from
`connectivity/common/common_main/include/wmt_exp.h` in this handset's own kernel
tree. That matters because `wmt_core.c:462` puts the enum value on the wire
unmapped, and `stp_exp.h`'s `WIFI_TASK_INDX` is a **different** enum that agrees
on the first five values and then diverges -- it has `STP = 5` and `ANT = 7`
where the WMT one has `ANT = 5` and `STP = 6`. Reading one for the other works
until it silently does not.

## The CONN_HIF_ON window, named from the handset's own headers

`0x18007000` is `CONN_HIF_ON_BASE_ADDR`
(`connectivity/common/common_main/platform/include/mt6785.h:100`). It is the
window the WiFi data path lives behind, and until now this tree read one
register in it without a name.

| address | WMT platform name | WLAN driver name | read on the handset |
|---|---|---|---|
| `0x18007000` | — | `CONN_HIF_ON_LPCTL` | `0x00030001` |
| `0x18007004` | — | `CONN_HIF_ON_IRQ_STAT` | `0x00000000` |
| `0x18007008` | — | `CONN_HIF_ON_IRQ_ENA` | `0x00000000` |
| `0x18007104` | `CONSYS_CPUPCR` | `CONN_HIF_ON_DBGCR01` | `0x0001E654` |

Read with the firmware patched, calibrated and running. **`IRQ_ENA` is zero** --
nothing in this window is enabled, which is the correct state for a machine that
has no HIF data path yet, and it is the first thing a bring-up will have to
change.

**`0x18007104` is the CONNSYS MCU program counter**, and that is now a name
rather than an inference: `mt6785.h:83` defines `CONSYS_CPUPCR_OFFSET` as
`0x104`, and `mt6785.c` reads `mcu_conn_hif_on_base + CONSYS_CPUPCR_OFFSET` in
exactly the place this tree reads it -- the failure path of the reset-release
poll. The WLAN driver calls the same address `CONN_HIF_ON_DBGCR01`; one
register, two vendor names.

Worth recording because this address has been wrong here before. It was once
written up as a free-running counter on the strength of a linear-looking sweep,
which was a PC walking uninitialised EMI, and that claim was retracted on
evidence rather than identified. It is identified now: `0xB04` with the MCU
spinning in ROM, `0x1E654` with the patch running.

## WPDMA: where the WiFi data path actually lives

The WLAN driver's registers are relative to the DT node `wifi@18000000` --
`axi.c` takes its CSR base from that node's `res.start` -- so every offset in the
vendor's `connac_reg.h` and `mt66xx_reg.h` lands at `0x18000000 + offset`.

**The derivation checks itself.** `CONN_HIF_BASE` is `0x7000` in the WLAN header,
and the WMT platform header names `0x18007000` independently, from a different
driver in a different directory. Two sources, one address.

`PCIE_HIF_BASE` is `0x4000` (`mt66xx_reg.h:471`) despite the name: on an on-die
CONNAC the same block is reached over AXI and the vendor kept the PCIe name.

| address | register | read on the handset |
|---|---|---|
| `0x18004208` | `WPDMA_GLO_CFG` | **`0x10001870`** |
| `0x18004300` | `WPDMA_TX_RING0_CTRL0..3` | `0` `0` `0` `0` |
| `0x18004400` | `WPDMA_RX_RING0_CTRL0..3` | — |

**`0x18004208` is the confirmation.** It reads `0x10001870` while `0x18004200`,
`0x18004204` and `0x1800420C` all read zero: one meaningful register at exactly
the predicted offset, surrounded by zeroes, is not what a wrong base looks like.
Decoded against the vendor's own bitfield union it is burst size 3,
write-back-DDONE on, `multi_dma_en` 2, little-endian FIFO -- a plausible reset
configuration -- **with both `EnableTxDMA` and `EnableRxDMA` clear**. A wrong
address does not decode into a sensible machine state.

**Ring 0's four control words are all zero.** No ring base, no count: nothing has
ever programmed them, which is the correct state for a chip with no host driver
and precisely the state the bring-up has to leave behind. Together with
`CONN_HIF_ON_IRQ_ENA` reading zero, the whole data path is confirmed present,
addressable, and switched off.

That is the shape of what remains for step 10: descriptor rings in memory the
chip can reach, their bases and counts written into `0x18004300`/`0x18004400`,
DMA enabled in `WPDMA_GLO_CFG`, interrupts enabled in `CONN_HIF_ON_IRQ_ENA`, and
then the command/event protocol over the rings. None of it is a probe; all of it
is a driver.

## The ring registers are real, and here is how that was established

`btif ring [n]` programs one TX ring and reads the registers back. The layout is
`hif_pdma.h`'s: `MT_RINGREG_DIFF = 0x10`, so ring *n* is four consecutive words
at `0x18004300 + n*0x10` -- base, count, CIDX, DIDX -- and `connac.c` names ring
3 as firmware download and ring 15 as commands.

Programming ring 3 with an 8-descriptor ring:

```
glo_cfg before 10001870
  wrote base 40125470   read base  40125470
  wrote count 8         read count 00000008
                        read cidx  00000000
                        read didx  00000000
glo_cfg after  10001870
```

**A matching readback proves nothing on its own.** That is the lesson `btif wifi`
had just taught in this same document -- an answer shaped like success, from a
window that would have produced it either way. A RAM-backed address range reads
back everything written to it. So three controls:

| control | result | what it rules out |
|---|---|---|
| write `0xFFFFFFFF` to count | reads back **`0x00000FFF`** | RAM. A 12-bit field is hardware |
| write `0x4012547F` to base | reads back `0x4012547F` | nothing — base is a full 32-bit field, no masking |
| write `0xDEADBE00` to ring 7's base | ring 3 still reads `0x40125470` | aliasing; the stride is right |

**The count register is the one that settles it.** Twelve bits of a
thirty-two-bit write surviving is field-width masking, which memory does not do.
That also caps a ring at 4095 descriptors, consistent with the vendor's 256/512/
1024.

The third control had to be run twice. The first attempt programmed ring 7 with
the same base as ring 3, so "ring 3 is unaffected" could not have failed --
both values were identical. A control that cannot come out the other way is not
a control, which is the same defect as reading a status 0 that any input
produces.

**What this does NOT establish.** No descriptor has been fetched: `EnableTxDMA`
is still clear, DIDX has not moved, and the chip has not been shown to reach the
DRAM the ring lives in -- the base is an ApexRift static at `0x40125470`, which
is the right address only if the identity mapping holds all the way to the
chip's view of memory. Those are the next questions, and they are separate ones.

## The DMA engine engages, and then hangs: the ring is in the wrong memory

`btif dma [on|off]` puts one descriptor in ring 3 pointing at a 32-byte buffer,
moves CIDX to 1, and watches DIDX. `off` is the control -- same descriptor, same
CIDX write, DMA never enabled.

| | DMA off (control) | DMA on |
|---|---|---|
| CIDX after | 1 | 1 |
| **DIDX after** | **0** | **0** |
| DMADONE in the descriptor | not set | not set |
| `GLO_CFG` after | `0x10001870` | **`0x10001877`** |
| MCU PC after | patch running | `0x00000B04` — **NOT caused by the DMA; see the correction below** |

**The `GLO_CFG` bit is the finding.** Enabling sets `0x...75` --
`tx_dma_en` and `rx_dma_en`. After CIDX moves it reads `0x...77`, and the added
bit is **`TxDMABusy`**. Clearing the enables leaves `0x...72`: **`TxDMABusy` is
stuck set**. The engine started a transfer and never finished it.

So the ring registers do not merely latch -- **moving CIDX makes a DMA engine
do something**, which is a stronger statement than the three readback controls
could support, and it arrives with the MCU resetting to ROM.

What did not happen is the part that matters: DIDX never advanced and DMADONE
was never written back. Both are things the *chip* writes. The engine engaged,
attempted the access, and hung.

**The most likely reason is where the ring lives.** Its base is an ApexRift
static at `0x40125A20` -- ordinary kernel DRAM. The connectivity subsystem
reaches host memory through the EMI window (`0xAB000000` host-side,
`0xF0000000` as the chip addresses it) and behind an MPU the vendor drives
explicitly with `mtk_wcn_wlan_emi_mpu_set_protection` around every WiFi patch
copy. An address the chip cannot translate produces exactly this: a bus access
that starts, never completes, and leaves the engine busy. **The clause that used
to follow this one -- "and takes the MCU down" -- was wrong, and the correction
is below.**

That is a hypothesis with a cheap test behind it, and the evidence for the
window is already in this document: **the chip demonstrably reads EMI**, because
the patch it is executing was staged there by `fw ram` and it ran. So the next
experiment is a ring in the EMI region rather than in ApexRift's own DRAM, with
chip-side addresses in the descriptors -- not another guess at a register.

**A note on how this was measured, because the first two attempts were not
valid.** The MCU had already reset to ROM before one run, so that run tested a
chip with no firmware, and its result meant nothing. The PC at `0x18007104` is
what caught it, and the run above therefore re-flashed, re-ran the whole
bring-up, and checked the PC after every step. A measurement whose subject
changed underneath it is not a negative result, it is a discarded one.

### The ownership handshake works, and it is asynchronous

`CONN_HIF_ON_LPCTL` at `0x18007000` is the own register -- `asicLowPowerOwnClear`
writes `PCIE_LPCR_HOST_CLR_OWN` to it. Bit 0 is `HOST_SET_OWN` and the driver
owns the block when it reads back clear.

At rest it reads `0x00030001`: **firmware owns it**. Writing bit 1 (`CLR_OWN`)
appears to do nothing -- the immediate readback still says `0x00030001` -- but a
read a moment later says `0x00030000`. The clear is a handshake with latency,
which is why the vendor polls it with a retry count rather than checking once.
Writing bit 0 (`SET_OWN`) puts it back immediately.

Two writes with opposite, specific, repeatable effects on one bit: that is its
own control, and it rules out the register being inert. Taking ownership did not
make the DMA complete, so it was not the blocker -- but it is a step the
bring-up needs regardless, and it is now known to work.

## Correction: the MCU was parked by the ownership handshake, not felled by DMA

The section above reported the DRAM DMA attempt leaving the MCU at `0x00000B04`,
"back in ROM", and read that as the access taking the chip down. **That
attribution was wrong.** It is corrected here rather than quietly edited away,
because the reasoning that produced it is worth keeping.

The control that settles it changes one thing and touches no DMA at all:

```
pc after btup            0x0001E654      patch running
pc before touching       0x0001E654
mw 18007000 2            CLR_OWN
pc after CLR_OWN #1      0x00000B04
pc after CLR_OWN #2      0x00000B04
pc after CLR_OWN #3      0x00000B04
```

**Clearing ownership alone is sufficient.** No descriptor, no CIDX write, no
`GLO_CFG` change. And it reverses:

```
mw 18007000 1            SET_OWN
pc #1                    0x0001C418
pc #2                    0x0001E654      patch running again
```

So `0x00000B04` is **firmware parked, not firmware crashed** -- which is what
ownership *means*. The host takes the block and the firmware stands down; the
host gives it back and the firmware resumes. The handshake works in both
directions and is fully reversible, which is a better result than the one it
replaces.

**Why the wrong reading was tempting.** `0x00000B04` is the same value this
document already records for the MCU spinning in ROM before any patch is
downloaded, so it had a meaning attached to it -- "not running firmware" -- and
that meaning was true. What did not follow is *why*, and the DMA attempt was
simply the most recent thing to have happened. Two events in sequence are not
cause and effect, and the control that would have separated them cost one write
and three reads.

### What the ring's memory actually changes

With that confound removed, the DRAM/EMI comparison is real and narrower. Both
runs held driver ownership, so they differ in one variable:

| ring in | `GLO_CFG` after CIDX moves | `TxDMABusy` | DIDX | DMADONE |
|---|---|---|---|---|
| ApexRift DRAM `0x40125A20` | `0x10001877` | **set, and stuck** | 0 | no |
| EMI `0xF0300000` | `0x10001875` | clear | 0 | no |

**Same ownership, different memory, different engine behaviour** -- so the ring's
location does matter. With the ring in DRAM the engine starts a transfer and
never finishes it. With the ring in EMI it does not start one at all.

Neither fetched a descriptor, so **EMI addressing is necessary-looking but not
sufficient**, and the next question is what else the engine is waiting on -- the
prefetch configuration (`wfdmaManualPrefetch`), the MCU interrupt
(`HOST2MCU_SW_INT_SET`), or WiFi-side power that the BT patch alone does not
bring up. That is a narrower question than the one this section started with,
which is what the correction bought.

## The DMA scheduler gates ring 3, and one bit proves it

`GLO_CFG` bit 9 is `bypass_dmashdl_txring3` in the vendor's own bitfield union,
and the name is the entire hypothesis: **TX ring 3 is arbitrated by a DMA
scheduler**, which the vendor initialises separately in `asicPcieDmaShdlInit`
(packet sizes, per-group page quotas, refill control). This tree has never
initialised it, and a scheduler with no quota grants nothing.

Both arms run in **one boot**, on the same EMI ring, with the firmware running
throughout and only that bit changed:

| | `GLO_CFG` armed | after CIDX moves | `TxDMABusy` | DIDX |
|---|---|---|---|---|
| no bypass | `0x10001875` | `0x10001875` | **never asserts** | 0 |
| bypass, bit 9 | `0x10001a75` | **`0x10001a77`** | **asserts** | 0 |

One bit, reproducible, same boot, MCU at `0x0001E654` before and after both. So
the engine's refusal to start was **the scheduler withholding a grant**, not a
bad address and not a dead block -- and it confirms a second time that writes to
`GLO_CFG` reach real logic rather than a latch.

This also explains the earlier DRAM/EMI difference more precisely than the
"different memory" reading did. The DRAM run had ownership cleared and the EMI
run did not, and ownership is not the variable either: what matters is that a
transfer which *starts* then stalls, and one which never starts, look nothing
alike in `TxDMABusy`.

**What still does not happen is completion.** In both arms DIDX stays 0 and
DMADONE is never written. With the bypass the engine starts a transfer and stays
busy, which is what a transfer with nowhere to go looks like: ring 3 is the
firmware-download path into a WiFi MAC that no firmware has brought up, so
nothing drains it. That is consistent with everything else here -- `fw ram`
staged `soc1_0_ram_wifi_2a_1_hdr.bin` into EMI, but nothing has started the WiFi
side, and `FUNC_CTRL(WIFI)` is not how that is done.

So the remaining question is no longer about the ring. It is about bringing up
the WiFi subsystem itself, which is where `mtk_wcn_wlan_probe` goes and what
this document's step 10 has meant all along.

## Bluetooth connects: an ACL link to the desktop, agreed by both ends

`btif conn <12 hex digits>` sends `HCI_Create_Connection`. It is the first
Bluetooth operation here that is a **conversation** rather than one command and
one reply: the controller answers Command Status immediately, and the result
arrives later in a separate event, after the radio has actually paged a device
that has to be listening.

From the handset, paging the desktop at `AA:BB:CC:DD:EE:FF`:

```
command status (0 = accepted) 0
other event 0x12                    Role Change, status 0, new role 1
CONNECTION COMPLETE, status 0
handle 0x0032
peer aa:bb:cc:dd:ee:ff
raw 04 03 0b 00 32 00 ff ee dd cc bb aa 01 00
```

Link type `01` is ACL, encryption `00`.

**The desktop's own view, which is the part that matters:**

```
$ hcitool con
    > ACL 00:00:46:76:63:01 handle 50 state 1 lm CENTRAL
$ bluetoothctl devices Connected
    Device 00:00:46:76:63:01 MTK CONNAC #1
```

**Handle 50 decimal is 0x32** -- the same handle the handset reported, read from
the other end of the link by software that shares no code with this tree. A
self-reported "connected" is a claim; two ends naming the same connection handle
is a measurement.

It also settles an open question. `Read BD_ADDR` on the handset returns
`00:00:46:76:63:01`, which has no plausible OUI and was recorded here as
"probably a firmware default because the NVRAM address was never loaded". The
desktop sees exactly that address, so the handset really is transmitting it: it
is not a read-side artefact. Loading a real address from NVRAM remains open.

The little-endian detail is the one that would have cost a session. The address
goes on the wire least significant byte first -- `ff ee dd cc bb aa` for
`AA:BB:CC:DD:EE:FF` -- which is the reverse of how it is written down, and a page
sent to the byte-reversed address simply goes to nobody and times out.

**What exists now is a link, not a stack.** There is no L2CAP, no SDP, no
pairing, and nothing has been sent over the connection. The next layer up is
L2CAP over ACL, and this is the connection it would run on.

## L2CAP: bytes over the link, and an answer that matches what we sent

`btif l2ping <handle>` sends an L2CAP Echo Request over the ACL connection. It
is the first data this tree has ever put on a Bluetooth link, and Echo Request
was chosen because **any compliant stack answers it with no prior state**, so a
reply is a round trip through code that shares nothing with ours.

ACL data is a different H4 packet type from commands -- `0x02`, not `0x01` --
and the header hides a trap: the top four bits of the handle word are flags, not
handle. Bits 12..13 are the packet-boundary flag, so a first, non-fragmented
packet is `handle | 0x2000`. Sending the bare handle means PB = `0b00`,
"continuation of an earlier packet", and the far end tries to append it to a
fragment that does not exist.

What came back, in order:

```
04 13 05 01 32 00 01 00      Number Of Completed Packets: handle 0x32, 1 packet
02 32 20 0a 00 06 00 01 00 0a 01 02 00 02 00    L2CAP Information Request
02 32 20 08 00 04 00 01 00 09 01 00 00          L2CAP ECHO RESPONSE
04 05 04 00 32 00 13         Disconnection Complete, reason 0x13
```

**The Echo Response is the result.** Code `0x09` is the response to `0x08`, on
signalling CID `0x0001`, and its identifier is `0x01` -- *the identifier this end
chose and put in the request*. A reply that carries back a value we picked
cannot be a coincidence of framing or a stale buffer.

Number Of Completed Packets arriving first is the controller's own confirmation
that the packet was transmitted, which separates "the desktop answered" from
"the packet never left" -- two failures that look identical from a silent link.

The Information Request in the middle was **not** solicited: that is BlueZ
opening its own L2CAP conversation on a fresh connection, asking for the
extended features mask. It is unanswered, because nothing here yet responds to
inbound signalling.

The Disconnection Complete with reason `0x13` (remote user terminated) is the
desktop tearing down a link that is idle and unauthenticated. Expected, and it
marks exactly where this stops: **there is still no L2CAP state machine, no
channel, no SDP and no pairing.** What has been demonstrated is a data path --
bytes out, bytes back, with a value of ours returned in them.

## An L2CAP channel, which is the first thing the peer had to think about

`btif l2conn <handle> <psm>` performs the full four-step L2CAP handshake, and
`btif l2srv` answers inbound signalling on its own. Against the desktop's SDP
service (PSM 1):

```
info request -> response
CONNECTION RESPONSE, result (0 = success) 0
  their cid 0x0040
  -> configuration request
their configuration request, cid 0x0040
  -> configuration response
CONFIGURATION RESPONSE, result 0
  raw ... 05 03 0a 00 40 00 00 00 00 00 01 02 a0 02
*** L2CAP CHANNEL OPEN, both directions configured ***
```

**Why this is a stronger result than the echo.** An echo proves bytes move; a
peer that merely reflected traffic would produce one. A channel cannot be faked
that way -- **BlueZ allocates a destination CID only if the Connection Request
parsed**, and completes configuration only if the Configuration Response did
too. The `0x0040` coming back, and the `result 0` after it, are the far end
changing its own state because of what this tree sent.

Their Configuration Response carries `01 02 a0 02`: option type 1 (MTU),
length 2, value `0x02A0` = 672 -- the L2CAP default. Our Configuration Request
deliberately carried **no options at all**, which is not laziness: an MTU option
is a promise about buffers this end has not built, and a peer that is told 672
will send 672.

**A channel is open only when both directions are configured**, which is why the
code tracks two flags rather than declaring victory on the first success. A
half-configured channel accepts nothing and looks open from one side.

### What answering signalling did and did not do

`btif l2srv` answers Information Requests, Echo Requests, and rejects anything
else with a proper Command Reject rather than silence -- a peer that receives
signalling and says nothing is indistinguishable from one that is not there.
The identifier is always echoed from the request, never chosen: a response with
an invented identifier is well-formed and unmatchable, and is dropped without a
word.

**It did not keep the link alive.** After answering the Information Request the
desktop still tore the connection down, and `hcitool con` on the desktop
confirmed it was gone. That was worth checking rather than assuming: answering
correctly and staying connected are different claims, and only the first was
demonstrated. BlueZ drops an idle, unauthenticated ACL regardless -- what keeps
it up is an open channel with traffic on it, which is what the section above
finally produced.

**Still missing:** SDP itself (the channel is open, nothing has been asked over
it), pairing and authentication, and any channel state that survives one shell
command.

## SDP: the desktop's service database, read over the channel

With the L2CAP channel open, `btif l2conn` sends an SDP `ServiceSearchRequest`
for `PublicBrowseGroup` (UUID `0x1002`) -- asked for because every service a
device advertises publicly hangs off it, so a non-empty answer is the device's
actual service list rather than a guess at one UUID it might have.

```
*** L2CAP CHANNEL OPEN, both directions configured ***
  -> sdp service search request
SDP pdu 0x03
SERVICE RECORDS on the peer 16
returned in this response 16
  record handle 00010000
  record handle 00010001
  ...
  record handle 0001000f
```

**Sixteen service records**, handles `0x00010000` through `0x0001000F`, and the
transaction id in the response is `0x0001` -- the one this end chose.

**SDP is big-endian.** Everything under it here is little-endian: HCI handles,
L2CAP lengths, L2CAP CIDs. SDP transaction ids, parameter lengths, record counts
and handles are not. A field byte-swapped out of habit produces a request the
far end reads as a different and usually enormous length.

### The bug this found, which is the third of its kind

The first run reported the response as a **second Connection Response with
result `0x0010`**. It was not: L2CAP signalling code `0x03` is Connection
Response and SDP PDU `0x03` is ServiceSearchResponse, and the parser dispatched
on the byte at offset 9 without first checking which channel it arrived on.
**The CID is what decides what that byte means** -- `0x0001` is signalling,
anything else is data.

Only the raw hex dump showed what had really arrived, which is the third time in
this document that printing bytes rather than a verdict has caught a wrong
reading, and the second time in two days that a value was dispatched on without
the context that disambiguates it -- the first being `btif dmaemi` swallowed by a
bare `dma` prefix. The parser now checks the CID first.

### How strongly this is confirmed

The handles are sequential from `0x00010000`, which is exactly how BlueZ
allocates them, and the response's transaction id matches the request's. Against
that, `sdptool browse local` on the desktop **cannot** be used as an independent
count -- it needs the deprecated SDP compatibility server and fails outright --
and `bluetoothctl show` reports **17 UUIDs**, which is a related but different
quantity: a record may advertise several UUIDs, and the browse-group root is not
a service.

So this is a real answer from the desktop's SDP server, corroborated in shape
and transaction id, but **not** cross-checked record-for-record against an
independent count. Saying "16 records, confirmed by the desktop" would be
claiming a check that was attempted and did not work.

## An SDP record, decoded, and the version number that confirms it

A list of handles is a list of numbers. Asking a handle what it *is* --
`ServiceAttributeRequest` for record `0x00010000`, attribute range
`0x0000..0xFFFF` -- returns the record itself:

```
attr 0x0000 ServiceRecordHandle    0x00010000
attr 0x0001 ServiceClassIDList     sequence, 3 bytes     (UUID 0x1200 PnPInformation)
attr 0x0005 BrowseGroupList        sequence, 3 bytes     (UUID 0x1002)
attr 0x0009 ProfileDescriptorList  sequence, 8 bytes
attr 0x0200 SpecificationID        0x0103
attr 0x0201 VendorID               0x1d6b
attr 0x0202 ProductID              0x0246
attr 0x0203 Version                0x0548
attr 0x0204 PrimaryRecord          bool 1
attr 0x0205 VendorIDSource         0x0002
```

**`VendorID 0x1D6B` is the Linux Foundation**, `VendorIDSource 0x0002` is the USB
Implementer's Forum, and **`Version 0x0548` is 5.72**.

`btmon --version` on the desktop reports **5.72**. That is the independent
cross-check the record *count* could not provide: a version number produced by
the desktop's SDP server, carried over a link this tree built, and matching what
a completely separate tool on the desktop says about itself. The record handle in
attribute `0x0000` is also the handle that was asked for, echoed back.

### Two wrong turns, both instructive

**The request was malformed first.** The parameters are handle(4) +
maxbytes(2) + DES(2) + type(1) + range(4) + continuation(1) = **14**, and the
SDP PDU is 5 + 14 = **19**. The first attempt declared 13 and 18. The desktop
replied with **SDP Error Response, code `0x0004`, "invalid request syntax"** --
a peer naming the fault precisely, which is worth far more than a timeout, and
is the reason the fix took one recount rather than a session.

**The first decoder scanned for printable text**, on the theory that a
ServiceName is a string and would stand out. Against this record it printed
`2 V | R@MJ5H | 5555kFH(` -- noise, because the record contains no strings at
all. A heuristic that emits garbage instead of nothing is worse than no output:
it looks like a parse. It was replaced with a real data-element walk. SDP
elements are self-describing -- the first byte is `(type << 3) | size index` --
so walking them properly is barely more code than guessing at them, and it is
the difference between a number and a coincidence.

## Every service on the desktop, enumerated and cross-checked

With the channel open, the search response's sixteen handles are walked one at a
time -- a `ServiceAttributeRequest` per handle, each answered before the next is
sent -- and the service class UUID pulled out of each record:

```
00010000  0x1200   PnP Information       00010008  0x112f  Phonebook Access
00010001  0x1800   Generic Access        00010009  0x1104  IrMC Sync
00010002  0x1801   Generic Attribute     0001000a  0x1106  OBEX File Transfer
00010003  0x180a   Device Information    0001000b  0x1105  OBEX Object Push
00010004  0x110e   A/V Remote Control    0001000c  0x0100  L2CAP
00010005  0x110c   A/V Remote Target     0001000d  0x111f  Handsfree Audio GW
00010006  0x1133   Message Notification  0001000e  0x111e  Handsfree
00010007  0x1132   Message Access        0001000f  0x110a  Audio Source
ALL RECORDS READ 16
```

**Cross-checked against `bluetoothctl show` on the desktop**, which lists the
UUIDs the adapter advertises:

| | |
|---|---|
| matched in both | `1104 1105 1106 110a 110c 110e 111e 111f 112f 1132 1133 1200 1800 1801 180a` -- **15** |
| phone only | `0100` |
| desktop only | `110b`, `5005` |

**Fifteen of sixteen match exactly**, and both discrepancies have explanations
rather than being waved at:

* `0x0100` is L2CAP. BlueZ keeps a service record for it but does not advertise
  it as an adapter UUID, so it appears in the SDP database and not in
  `bluetoothctl`. The phone is right and the two lists are answering slightly
  different questions.
* `110b` (Audio Sink) and `5005` (vendor specific) are missing because **this
  walker prints only the first service class UUID in each record**. A record
  whose `ServiceClassIDList` holds several -- an A2DP record naming both source
  and sink -- contributes one line here. That is a limitation of the reader, not
  a disagreement with the desktop.

The comparison had to be redone: the first attempt's extraction matched every
hex value in the log, including bus addresses and record handles, and produced
180 "UUIDs" against 17. A comparison is only worth as much as the two lists
going into it.

**This is the whole stack working end to end** -- HCI, ACL, L2CAP signalling and
configuration, an open channel, SDP search and attribute retrieval, and the
result checked against what the far end says about itself. What is still absent
is pairing and authentication, and any state that outlives one shell command.

## The scheduler gates every TX ring, and it is at 0x18006000

`btif dmar <n> [byp]` runs the EMI ring experiment on any ring, because
`bypass_dmashdl_txring3` names ring 3 specifically -- and the vendor's firmware
download does **not** begin on ring 3. It begins with a command on ring 15
(`tx_ring_cmd_idx`); ring 3 (`tx_ring_fwdl_idx`) carries the image only after the
MCU has been told to expect it. So "does the command ring drain" is a different
question from the one already answered.

| ring | bypass bit 9 | base latched | `TxDMABusy` | DIDX |
|---|---|---|---|---|
| 3 (FWDL) | no | yes | clear | 0 |
| 3 (FWDL) | **yes** | yes | **asserts** | 0 |
| 15 (CMD) | no | yes | clear | 0 |
| 15 (CMD) | yes | yes | **clear** | 0 |
| 0 (data) | yes | yes | **clear** | 0 |

**Only ring 3 responds to the bypass**, which is exactly what the bit's name
says. Rings 0 and 15 stay idle with bit 9 set, so the scheduler gates every TX
ring and only ring 3 has an escape hatch. There is no way around it for the
command ring: **the scheduler has to be initialised.**

### Where it is

`connac.c` carries the bus-to-chip CR mapping, which settles the address without
guessing:

```
{0x50000000, 0x00004000, 0x00004000}   CONN_HIF (PDMA)      -> 0x18004000
{0x50002000, 0x00005000, 0x00001000}   CONN_HIF (Reserved)  -> 0x18005000
{0x5000A000, 0x00006000, 0x00001000}   CONN_HIF (DMASHDL)   -> 0x18006000
```

The same table independently confirms PDMA at `0x18004000`, which was derived
separately from `PCIE_HIF_BASE = 0x4000` -- two routes to one address.

Read on the handset, `0x18006000` responds with structured, non-zero contents:

```
0x18006008 = 0x700c8fff      0x18006010 = 0xf0000000
0x1800600c = 0x003f1000      0x1800601c = 0x00180004
0x18006100 = 0x00600000
```

Not empty space, and not uniform -- a real register block, present and
unconfigured. `asicPcieDmaShdlInit` sets packet max sizes (`PLE` 0x1, `PSE` 0x18
= 3K), per-group page quotas and refill control; none of that has been written
here.

**That is the next concrete step for WiFi**, and it is now a specific block at a
specific address rather than "the firmware protocol".

### A dispatcher bug, for the third time

`btif dmar` would have been swallowed by the bare `cstr_starts_with(rest, "dma")`
test exactly as `btif dmaemi` was. It is guarded now, but the guard is a list of
longer commands that has grown twice -- **the real defect is a prefix test with
no delimiter check**, and the honest fix is in the dispatcher rather than in a
longer list of exceptions. Recorded rather than papered over.

And `btif dmar 15` parsed `15` as hex: ring `0x15` = 21, whose base register at
`0x18004450` is inside the RX ring region and read back zero. The command prints
the ring number it parsed, which is the only reason that was caught rather than
recorded as "the command ring does not latch".

## The scheduler is configured, and it was not the blocker

`btif shdl [ring] [all]` writes the scheduler and then tries a ring. The writes
land, exactly and repeatably:

```
                 before        after
pkt_max 0x1800601c  00180004  ->  00180001    PLE 0x1, PSE 0x18 (3K)
refill  0x18006010  f0000000  ->  fffe0000    groups 1..15 refill disabled
group0  0x18006020  01ff0010  ->  0fff0003    min 3 pages, max 0xFFF
free pages                96            96
```

Three registers changed to intended values and stayed changed across commands,
so the block is real, writable, and at the right offsets.

**It made no difference.** Ring 15, ring 3 and ring 0 all behave exactly as
before: base latches, `TxDMABusy` never asserts, DIDX never moves. Nor does the
`all` variant, which gives **every** group a quota and enables refill everywhere
-- written specifically to rule out the possibility that zeroing groups 1..15
had starved whichever group a ring is actually mapped to, since this tree does
not know the reset contents of `Q_MAP0..3`. Same result on all three rings.

So the DMA scheduler is now configured and is **ruled out** as the thing that was
withholding the grant. What remains is the reading the evidence has been pointing
at from the beginning: **the WiFi MAC is not running.** The page pool, the packet
buffers and the TX path all belong to the WiFi subsystem, which firmware starts;
ring 3 under the bypass is the only case that ever asserted busy, and that fits
-- the bypass lets the engine attempt a fetch with nothing downstream to consume
it.

### The fabricated number, and how it was caught

The first run of this reported **"free pages 0"**, which would have been a
strong result: an empty page pool explains everything and points at a missing
allocation step. It was wrong. `DMASHDL_FREE_PG_CNT` is `0xfff << 16`
(`connac_dmashdl.h:338`) and the accessor had been written `& 0xFFF` from a
general sense of how these registers usually look. It read a different field.
The real count is `0x00600000 >> 16` = **96 pages**, and there was never an
empty pool.

That is a fact invented rather than measured, in the same session as a wrong
ring number from a hex/decimal slip and a command swallowed by a prefix test.
The pattern is consistent: **every one of them came from using a remembered
shape instead of reading the definition**, and every one was caught by printing
the input alongside the answer.

### Where WiFi stands

| | |
|---|---|
| ring registers | real, verified by field-width masking |
| rings independent | verified with a distinctive value |
| ring 3 + bypass | starts a transfer (`TxDMABusy` asserts) |
| rings 0, 15 | never start, with or without bypass or quota |
| DMA scheduler | located, writable, configured, 96 free pages |
| descriptor fetch | **never happens on any ring** |

Everything the host can configure without firmware is now configured. The next
step is not another register: it is starting the WiFi subsystem, which is what
`wlanProbe`/`wlanAdapterStart` do and what this document's step 10 has always
meant.

## The WiFi MAC is unpowered, and that is measured rather than inferred

`connac.c` carries the complete bus-to-chip CR mapping, so every block the host
can reach has a known host address. The map is self-validating: it puts
`CONN_TOP_MISC_OFF` at `0x180B0000`, and this tree has been reading the a-die at
`0x180B1010` successfully since the patch bring-up.

Read on the handset with the firmware patched and running:

| block | address | reads |
|---|---|---|
| `WF_UMAC_TOP` (PLE) | `0x18008000` | **all zero** |
| `WF_UMAC_TOP` (PSE) | `0x1800C000` | **all zero** |
| `WF_LMAC_TOP` | `0x18020000` | **all zero** |
| `WFSYS_ON` | `0x180AE000` | `0x0467c001 … 0x040e2b60` |
| `CONN_TOP_MISC_ON` | `0x180C0000` | `0x70041002 0x001f0033` |
| `CONN_HIF` (PDMA) | `0x18004000` | `GLO_CFG 0x10001870` |
| `CONN_HIF` (DMASHDL) | `0x18006000` | structured, 96 free pages |

**Every WiFi MAC block reads zero. Every always-on block around them reads real
values.** That is what makes this a measurement rather than a guess: if the
window were wrong or unmapped, the neighbours would read zero too, and
`0x180C0000` sits immediately beyond `0x180AE000` and answers with content.

This explains every earlier result at once, without needing any of them
reinterpreted:

* the DMA engine starts under the ring-3 bypass and **never completes** --
  because the destination packet engine, PSE, is unpowered;
* the scheduler reports 96 free pages and grants nothing usable -- the pages are
  in a dark block;
* no ring ever advances DIDX.

So "the WiFi MAC is not running", which the previous sections reached by
elimination, is now a direct reading with an address list behind it.

**What it does not tell us is how to power it.** `WFSYS_SW_RST` exists in the
vendor tree only for `soc3_0`, a later chip, not for connac; `consys_hw_wifi_vcn33_ctrl`
on mt6785 is a stub that returns 0; and a repo-wide search confirms
`wmt_core_func_ctrl_cmd` is called with `WMTDRV_TYPE_BT` and `WMTDRV_TYPE_ANT`
and nothing else, so there is no WiFi enable command on the WMT channel. The
sequence that lights these blocks is inside the wlan driver's own start-up, and
finding it is the next piece of work rather than the next register read.

## The bypass bit was not a curiosity: it *is* the vendor's firmware-download enable

`asicEnableFWDownload`, the hook the vendor calls to put the chip into firmware
download mode, does exactly one thing on AXI and PCIe:

```c
kalDevRegRead(prGlueInfo, WPDMA_GLO_CFG, &GloCfg.word);
GloCfg.field_conn.bypass_dmashdl_txring3 = fgEnable;
kalDevRegWrite(prGlueInfo, WPDMA_GLO_CFG, GloCfg.word);
```

That is `GLO_CFG` bit 9 -- the bit found here experimentally, by trying it
because its name mentioned ring 3. **Enabling firmware download and bypassing
the scheduler for ring 3 are the same operation.**

This reframes the earlier measurement rather than changing it. `TxDMABusy`
asserting on ring 3 under the bypass was not an oddity: it was the engine
correctly attempting a firmware-download fetch, in the mode the vendor puts the
chip in to do exactly that. The FWDL path is *designed* to work with the MAC
dark, because downloading the firmware is what eventually lights it.

### Software ring indices are not hardware ring indices

Worth stating because the vendor's names invite the confusion.
`TX_RING_CMD_IDX_2` and `TX_RING_FWDL_IDX_3` are **software** indices, 2 and 3,
translated in `halWpdmaInitTxRing`:

```c
if (i == TX_RING_CMD_IDX_2)        offset = prBusInfo->tx_ring_cmd_idx  * 0x10;  /* 15 */
else if (i == TX_RING_FWDL_IDX_3)  offset = prBusInfo->tx_ring_fwdl_idx * 0x10;  /* 3  */
else                               offset = i * 0x10;
```

So software ring 2 is **hardware ring 15** and software ring 3 is **hardware
ring 3** -- which is what this document's tables mean throughout, and is
consistent with `connac_bus_info`.

### Why the command ring is not the way in

*The conclusion below held; the reason given for it did not, and the correction
is kept in place rather than rewritten away.*

`halWpdmaWriteCmd` sends **runtime** commands on the CMD ring and accounts them
against **PSE** page resources, and PSE is one of the blocks measured dark at
`0x1800C000`. That much is true. What this originally concluded -- that *all*
commands need a MAC the download brings up -- is wrong for the commands that
matter: **`cmm_asic_connac.c:189` sets `u2TxInitCmdPort = TX_RING_FWDL_IDX_3`
for `MT_DEV_INF_AXI`, so INIT commands go on ring 3 and never touch the CMD
ring.** The download configuration command and the firmware bytes travel the
same ring, and it is the one ring that can be taken out of the scheduler's
hands. That is the design, not a coincidence.

The ordering is unchanged: firmware download first, runtime commands after.

This section also predicted that the `0x5A` payload was the problem and that a
properly formed packet would get further. **It did not** -- see *A properly
formed download-config command* below.

## The WiFi firmware image, decoded from the handset's own copy

`WIFI_RAM_CODE_soc1_0_2a_1.bin` in `/firmware`, 631016 bytes, read with
`vendor dump` at an offset. For CONNAC (`CFG_UMAC_GENERATION >= 0x20`) the
metadata is a **tailer at the end**, not a header: a 36-byte
`TAILER_COMMON_FORMAT_T` preceded by one 40-byte `TAILER_REGION_FORMAT_T` per
region.

```
chip_info 0x07   eco_code 0x00   region_num 5   format_ver 2   flag 0x01
ram_version "tk__000200"   built "20200924182519"   crc 0xf758446b
```

**A real build date and version string is what says the structure was read at
the right offset** -- a wrong offset yields plausible-looking integers and never
yields `20200924182519`.

| region | addr | len | feature_set | goes |
|---|---|---|---|---|
| 0 | `0x00057000` | 4 000 | `0x07` | over the ring, **encrypted** |
| 1 | `0x02010000` | 272 | `0x07` | over the ring, **encrypted** |
| 2 | `0x40100200` | 7 600 | `0x07` | over the ring, **encrypted** |
| 3 | `0xF0177000` | 476 560 | `0x80` | **EMI** |
| 4 | `0xF01FE000` | 142 224 | `0x80` | **EMI** |

`fw_dl.c:146` settles the dispatch: `*pfgIsEMIDownload = ucFeatureSet &
DOWNLOAD_CONFIG_EMI`, and `DOWNLOAD_CONFIG_EMI` is `BIT(7)`. Regions 3 and 4
carry `0x80`, so **98% of the firmware is not a ring transfer at all -- it is a
write into EMI**, at `0xF0177000` and `0xF01FE000`, which are chip-side EMI
addresses this tree already knows how to reach (`0xAB000000 + offset`, the same
window `fw ram` stages the three `_ram_` images into).

Only about 12 KB across three small regions goes over the FWDL ring.

**The ring regions are encrypted.** `feature_set 0x07` has `BIT(0)` =
`FW_FEATURE_SET_ENCRY` set, with a key index in bits 1..2, and the file's first
128 bytes are high-entropy binary consistent with that. This is not a problem to
solve: the chip decrypts, and the host passes the bytes through with a data mode
that says so (`wlanGetDataMode`). The two EMI regions do not carry the
encryption bit.

### The whole file accounts for itself

`fw_dl.c:666` gives the layout rule -- `for (u4SecIdx = 0; ...; u4SecIdx++,
u4Offset += u4Len)` starting from zero -- so region data is laid out
sequentially from file offset 0. That left 124 bytes unexplained between the end
of region 4 and the tailer. They are a **release-info block delimited by sixteen
`#` characters at each end**:

```
################  X...=...t-neptune-mp-soc1_0e1-2015-KRUG_SOC1_0_E1_ASIC-20200924182102 ... ################
```

Its timestamp `20200924182102` and the tailer's `20200924182519` are the same
build, minutes apart -- which is one more check that all of this is being read
correctly rather than parsed into plausible shapes.

| file offset | contents | bytes |
|---|---|---|
| 0 | region 0 data | 4 000 |
| 4 000 | region 1 data | 272 |
| 4 272 | region 2 data | 7 600 |
| 11 872 | region 3 data | 476 560 |
| 488 432 | region 4 data | 142 224 |
| 630 656 | release-info block | 124 |
| 630 780 | 5 × region tailer | 200 |
| 630 980 | common tailer | 36 |
| **631 016** | **EOF** | |

Every byte of the image is now accounted for, and each region's file offset is
known. Nothing about the download's shape remains to be discovered from the
file itself.

## `fw wifi`: 98% of the WiFi firmware, staged into EMI and verified

The command reads the image's own tailer on the handset, walks the five regions,
and writes the two marked `DOWNLOAD_CONFIG_EMI` into the EMI window at the
address each region names. **The tailer is parsed at runtime rather than baked
in** -- the offsets were decoded by hand and written into the table above, and
hardcoding them would work on this one file and silently mis-stage any other.

```
image bytes 631016   regions 5   format ver 2
region 3  addr f0177000  len 476560  feature 0x80  file offset 11872
  -> staged at EMI offset 00177000
     fnv of EMI  4f3b5b8b4a756593
     fnv of file 4f3b5b8b4a756593      MATCH
region 4  addr f01fe000  len 142224  feature 0x80  file offset 488432
  -> staged at EMI offset 001fe000
     fnv of EMI  dce5f035a7bc0b76
     fnv of file dce5f035a7bc0b76      MATCH
regions staged into EMI 2
payload bytes accounted 630656
```

Every value the device printed -- region count, addresses, lengths, file offsets,
and the 630 656 payload total -- matches the hand decode of the tailer, which is
the check that the runtime parse is doing what the analysis said.

**618 784 bytes are now in EMI and verified against the file**, FNV-1a over each
region on both sides.

### The comment that was not true yet

The first version printed the EMI hash beside a comment promising the region was
"hashed in EMI and against the file, and the two must agree". Only the EMI side
was hashed. **A hash with nothing to compare against is a number**, and a comment
claiming otherwise is worse than no comment -- it converts an unchecked write
into an apparently checked one for any later reader.

`beg_fnv_file` now reads the range back through ext4 in 4 KB chunks and hashes
it, and the command prints both and says MATCH or MISMATCH. The comment
describes what the code does.

What remains of the download is the three small encrypted regions -- 11 872
bytes across regions 0, 1 and 2 -- which do go over the FWDL ring, and the
`INIT_CMD_ID_DOWNLOAD_CONFIG` that precedes them.

## A properly formed download-config command, and it still does not complete

Everything the packet needs is now known from the vendor source: ring 3 is the
init command port on AXI; `GLO_CFG` bit 9 is the vendor's own download enable;
a packet is **32 bytes of TXD, 32 of init header, then payload**
(`INIT_HIF_TX_HEADER_PENDING_FOR_HW_32BYTES` then `INIT_HIF_TX_HEADER`, filled
by `asicFillInitCmdTxdInfo`); `PQ_ID` is `0x8000` for a command and `0xF800` for
raw firmware data, `ucHeaderFormat` `0xA0`, `ucPktFt` 2 for CMD and 3 for PDA
FWDL; and `INIT_CMD_ID_DOWNLOAD_CONFIG` is 1 with an address/length/data-mode
payload.

`fw dlcfg` builds exactly that for region 0 (`0x00057000`, 4000 bytes):

```
glo_cfg before 10001870      TxDMABusy CLEAR on entry
glo_cfg armed  10001a75      bit 9 set, DMA enabled
packet bytes 76   txd count 0x4c   hdr count 0x2c   cid 1
DIDX AFTER 00000000
desc word1 404c0000          length 76, LastSec set, DMADONE NOT set
glo_cfg after  10001a77      TxDMABusy ASSERTED
```

The two byte counts differ by exactly the 32-byte TXD, which is what the chip
requires. `TxDMABusy` was **clear on entry and set on exit**, so the engine
started *this* transfer rather than the bit being residue from an earlier run --
worth distinguishing, because a sticky bit would read as success.

**And DIDX did not move and DMADONE was not written.** A correctly formed packet
produces exactly what 32 bytes of `0x5A` produced, so **the payload was never
the blocker** and that hypothesis -- the most attractive one after the previous
round -- is dead.

What remains is the receiving end. The download path terminates in the **PDA**,
the download agent (`CONN_MCU_PDA`, chip `0x81090000`, host `0x180A9000`), and
`fw_dl.h` carries `DOWNLOAD_CONFIG_WORKING_PDA_OPTION` as a configuration bit --
so the PDA has state that something must set up. The BT patch reached its own
PDA over WMT and had to configure it first with `WMT_PATCH_PDA_CFG_CMD`; nothing
here has configured the WiFi one.

## Nothing on the WMT channel turns WiFi on, conclusively

`opfunc_func_on` in `wmt_core.c` handles a function-on request for every driver
type by calling that type's `func_on` op -- except one:

```c
/* special handling for Wi-Fi */
if (drvType == WMTDRV_TYPE_WIFI) {
        pOp->op.opId = WMT_OPID_WLAN_PROBE;
        wmt_lib_put_worker_op(pOp);
        return 0;
}
```

It queues a **probe** and returns. **No chip command is sent for WiFi at any
point** -- not `FUNC_CTRL`, not anything else. Together with the repo-wide check
that `wmt_core_func_ctrl_cmd` is only ever called with `BT` and `ANT`, the WMT
channel is now ruled out completely rather than by absence of evidence.

So the entire WiFi bring-up is the wlan driver over the HIF. And a search for
writes to `0x820D0000` (`WFSYS_ON`) finds it **only in CR mapping tables** --
no code in the driver writes it. The host does not power the WiFi subsystem with
a register write, and the MCU is not asked to over WMT.

### Where this stops, stated exactly

Everything reachable has been done and verified:

| | |
|---|---|
| firmware image | decoded, every byte accounted for |
| EMI regions (98%) | staged and hash-verified against the file |
| ring registers | proven real by field-width masking |
| scheduler | located, configured, ruled out |
| download enable | the vendor's own bit, confirmed from source |
| init packet | correct shape, byte counts differing by exactly the TXD |
| ring 3 | fetches -- `TxDMABusy` clear on entry, set on exit |
| **DIDX** | **never moves, for any payload** |
| PLE / PSE / LMAC | **read all zero while their neighbours read real values** |

The transfer starts and does not complete, and the destination blocks are dark.
What powers them is not in the vendor sources read so far: not a WMT command,
not a host write to `WFSYS_ON`, not the DMA scheduler, not `vcn33` (a stub on
this SoC), and not the packet's contents.

Remaining candidates, in the order they are worth trying: the **PDA**
(`CONN_MCU_PDA`, host `0x180A9000`) which `DOWNLOAD_CONFIG_WORKING_PDA_OPTION`
implies has configurable state; the `conn_infra` power sequence in the platform
code; and `wlanAdapterStart`'s ordering, which may write something before the
first packet that has not been noticed.

## The PDA is not a register, and every ring being programmed does not help

Two candidates from the previous section are now closed.

### The PDA needs no configuration, because it is not what the name suggested

`fw_dl.h:63` spells it out: **"PDA - Patch Decryption Accelerator"**. It is the
hardware decryptor between the FWDL queue and MCU memory, not a download agent
with a control interface. It is configured **in band**, by the
`INIT_CMD_ID_DOWNLOAD_CONFIG` command's `u4DataMode` -- `fw_dl.c:401` comments
the call site as literally *"2. config PDA"*. **No register is written**: the
`CONN_MCU_PDA` rows in `connac.c` are address-translation table entries and
nothing in the driver ever constructs an address inside those windows.

`DOWNLOAD_CONFIG_WORKING_PDA_OPTION` selects N9 versus CR4, and on begonia it is
dead: `connac.c:354` sets `.is_support_cr4 = FALSE`, so only
`IMG_DL_IDX_N9_FW` is ever downloaded and the bit is always zero. The `0x0F`
this tree now sends is already the correct mode.

So the strongest remaining hypothesis was wrong, and the command already being
sent *is* the PDA setup.

One thing found along the way that matters for the sequence: **`downloadPatch`
is NULL on this build**. `connac.c:286` puts it behind `#if !CFG_MTK_ANDROID_WMT`,
so on an Android WMT system the ROM patch arrives through the WMT driver's own
PDA path over STP -- which is the path `btif btup` already drives successfully --
and the WiFi download goes straight to `downloadFirmware(IMG_DL_IDX_N9_FW)`.

### Programming every ring changes nothing either

Every experiment until now programmed one TX ring and left the rest at zero,
including both RX rings -- and RX ring 1 is the **event** ring, where the answer
to a command would go. A command with nowhere to put its reply was a plausible
reason for a TX that begins and never retires.

`wpdma_rings_init_all` now programs TX rings 0, 3 and 15 and both RX rings, with
real 2 KB buffers behind the RX descriptors and **RX CIDX at count-1** -- RX
rings are filled by the host and drained by the chip, so a fresh one has every
descriptor available, not one.

```
ring 3 base reads f0300000
rx0 base reads    f0300600
rx1 base reads    f0300800
rx1 cidx          00000007      eight buffers offered
data mode         0000000f      correct for feature_set 0x07
DIDX AFTER        00000000
glo_cfg after     10001a77      TxDMABusy asserted
rx1 didx after    00000000
rx0 didx after    00000000
```

Rings programmed, buffers offered, correct data mode, correct packet, download
enable set -- and the TX still starts without retiring, and the chip writes
nothing to either RX ring.

**The list of things that are not the blocker is now long and specific**: not
the payload, not the data mode, not the scheduler, not the ring count, not the
RX rings, not the PDA, not a WMT command, not `vcn33`. What is left is the
observation that has not changed since it was first measured -- PLE, PSE and
LMAC read zero.

## The vendor's own readiness test says WiFi is not up, and the host cannot make it so

The full `wlanProbe` path was traced end to end against the vendor source, and
every host-side step it performs before the first firmware packet is now
performed here:

| step | where it came from |
|---|---|
| `CONN_HIF_ON_IRQ_ENA 0x18007008 = BIT(0)` | `asicCapInit` |
| driver-own on `LPCTL 0x18007000` | `asicWakeUpWiFi` |
| DMA scheduler quotas at `0x18006000` | `asicPcieDmaShdlInit` |
| **`WPDMA_RST_PTR 0x1800420C = 0xFFFFFFFF`** | `asicPdmaConfig(FALSE)` -- resets every ring's indices, written while DMA is off |
| `PAUSE_TX_Q 0x18004224 = 0` | `asicPdmaConfig`, twice |
| **`APSRC_ACK 0x18004160 \|= BIT(4)`** | sleep-protection acknowledge |
| all TX and both RX rings | `halWpdmaInitTxRing` / `halWpdmaInitRxRing` |
| **`CONN_DUMMY_CR 0x180040A8 = 0x13`** | `asicSetDummyReg`, after ring init |
| `GLO_CFG` enable **including `clk_gate_dis` bit 30** | `asicPdmaConfig(TRUE)` |
| `GLO_CFG` bit 9 | `asicEnableFWDownload` |

`GLO_CFG` is read-modify-written throughout rather than composed as a constant,
because bits 13..21 are arbiter depths the driver never assigns and inherits
from reset. On this chip they read zero at reset anyway -- worth checking rather
than assuming, and checked.

**And the result is unchanged.** TX ring 3 asserts `TxDMABusy`, DIDX never
advances, DMADONE is never written, and neither RX ring is touched.

### `SW_SYNC0` is the measurement that ends the argument

`CONNAC_SW_SYNC0` is chip `0x81021140`, host **`0x180C1140`**, and
`HAL_WIFI_FUNC_READY_CHECK` tests its ready bits. It is what the vendor driver
itself polls to decide whether WiFi came up.

```
SW_SYNC0  0x180c1140 = 0x00000000
chip id   0x180b1010 = 0x10020600     (alive)
```

**Zero.** By the driver's own test, the WiFi subsystem is not ready -- which is
not a conclusion drawn from my inability to make it work, but the same word the
vendor's code reads to answer the same question.

### Why the host cannot fix this

The platform driver's `consys_read_reg_from_dts` ioremaps twelve windows and
**`WFSYS_ON` (`0x180AE000`) is not among them**. There is no host write to it
anywhere in the tree. And the *reverse* operation is revealing: WiFi power-off
is `CMD_ID_NIC_POWER_CTRL`, **a firmware command**, after which the host polls
`SW_SYNC0` for the ready bits to clear. The host asks and watches; it does not
switch.

So the CONNSYS MCU powers WFSYS, and it does so while servicing the firmware
download -- which is the thing that cannot complete because WFSYS is dark. That
is the shape of the impasse, stated exactly rather than as "it does not work".

Supporting reads, all live on the handset:

```
0x18007100 = 0x87654321     a signature -- the HOST_CSR block is real
0x18007104 = 0x0001e654     MCU PC, in patch code
0x1800710c = 0x142f9f04     HIF_BUSY / CIRQ / WFSYS_ON info
0x18007000 = 0x0003xxxx     HCLK-enabled bits 16,17 already set
0x18000000 = 0x42424242     "BBBB" -- a region absent from the CR map, and real
```

**The next step is differential, not deductive.** Every host-side avenue in the
vendor source has been read and reproduced. What has not been tried is measuring
a *working* system: booting the stock MIUI image on this handset, bringing WiFi
up there, and reading `SW_SYNC0`, `0x1800710C` and the PLE/PSE/LMAC windows at
each stage. That turns "what am I not doing" from a search through source into a
comparison against a machine that works -- which is how the PMIC, the patch
address and the STP framing were each settled earlier in this document.

## Measuring a working system: MIUI's own WiFi bring-up

The stock rooted MIUI image was booted on this handset, WiFi enabled (it
associated with a 5 GHz AP at 433 Mbps), and the kernel log captured. This is
the differential measurement the previous section said was needed, and it
settles more than it was asked to. `fastboot erase metadata` is required before
booting MIUI or it will not come up.

### Four things ApexRift already does byte-identically

| | MIUI | ApexRift |
|---|---|---|
| EMI staging | `0xab000000` 122864, `0xab080000` 570941, `0xab140000` 196708 | `fw ram`: same three offsets, 196708 for the WiFi image |
| patch download | `pda_patch_dwn: patch dwn:0 frag(23, 320) ok` | `btif btup`: 22320 bytes in 1000-byte fragments = 23, last 320 |
| firmware tailer | `region_num[5] date[20200924182519] version[tk__000200]` | identical, decoded independently |
| release manifest | `t-neptune-mp-soc1_0e1-2015-KRUG_SOC1_0_E1_ASIC-20200924182102` | identical |
| WiFi EMI sections | `offset:0x177000` then `offset:0x1fe000` | `fw wifi`: the same two, hash-verified |

Every one of those was derived here from vendor source and the file itself, and
every one matches what the working system actually does. That is a stronger
result than it sounds: it means the bring-up is not subtly wrong somewhere
earlier and failing late.

### The download is much smaller than assumed

```
wlanDownloadFW:: Check ready_bits(=0x3)
FW download Start
wlanDownloadEMISection: EmiPhyBase:0xab000000 offset:0x177000
wlanDownloadEMISection: EmiPhyBase:0xab000000 offset:0x1fe000
wlanConfigWifiFunc: FW_START CMD send, waiting for RSP
wlanConfigWifiFunc: FW_START EVT success!!
wlanCheckWifiFunc: Ready bit asserted
```

**There are no ring section downloads at all.** Two EMI writes and a
`FW_START` command -- nothing else. The three small regions with
`feature_set 0x07` are never sent over the FWDL ring on this chip, so the
`INIT_CMD_ID_DOWNLOAD_CONFIG` plus per-section transfers this tree built are
not part of the working path. `MCU patch is not downloaded by wlan driver`
confirms the patch comes from WMT, as the source said.

### The difference I thought I had found, and did not

**This section first claimed that `Check ready_bits(=0x3)` showed MIUI's WiFi
subsystem was already ready before the download, where ApexRift reads `SW_SYNC0`
as zero. That was wrong, and it was wrong because I read a log line without
reading the code that prints it.**

`fw_dl.c:2265` prints `prChipInfo->sw_ready_bits` -- the **constant mask** the
check is about to apply -- not the register's contents:

```c
DBGLOG(INIT, INFO, "wlanDownloadFW:: Check ready_bits(=0x%x)\n",
       prChipInfo->sw_ready_bits);
HAL_WIFI_FUNC_READY_CHECK(prAdapter, prChipInfo->sw_ready_bits, &fgReady);
if (fgReady) { DBGLOG(INIT, INFO, "Wi-Fi is already ON!, turn off before FW DL!\n"); ... }
```

The "Wi-Fi is already ON!" line does **not** appear in the capture, on the first
enable after a cold boot or on a later one. So `fgReady` was false and **MIUI's
`SW_SYNC0` ready bits were clear at that moment too** -- the same state
ApexRift is in. Zero is the normal, expected value before a download, and there
was never a difference here.

**This makes the situation better, not worse.** The dark PLE/PSE/LMAC and the
clear ready bits are what a working system also looks like before its firmware
download. Nothing needs to power WFSYS first; the download is supposed to
proceed from exactly this state. Combined with the EMI staging being
hash-identical, that leaves **one** step between here and a running WiFi
firmware: the `FW_START` command reaching the chip over ring 3.

Which is a far more tractable problem than "find what powers the WiFi
subsystem", and it is where the next work goes.

Three things MIUI does after calibration that ApexRift does not:

* `calibration_backup: gWiFiCalSize=8192 gWiFiCalAddrOffset=0x1724d8`. This
  looked like the strongest lead -- firmware expecting calibration data at a
  fixed EMI offset and finding nothing -- and **it is closed, by asking the
  chip**. `btif calget` sends WMT opcode `0x14` parameter **3** (get, as opposed
  to the parameter **1** "perform" that `btif btup` already sends) and this
  handset answers:

  | | MIUI | ApexRift |
  |---|---|---|
  | BT cal size | 448 | **448** |
  | WiFi info size | 8 | **8** |
  | WiFi cal EMI offset | `0x1724d8` | **`0x1724d8`** |
  | WiFi cal length | 8192 | **8192** |

  and 82 of the first 256 bytes at that EMI offset are non-zero, so the chip has
  actually written calibration data there. The backup is a *save for restore
  after a reset*, not a provisioning step the host must perform -- the chip
  places it itself, and on this machine it already has.
* `kalSetEmiMpuProtection(enable 0)` before each EMI write and `(enable 1)`
  after -- the EMI MPU is opened and reclosed around every section.
* `WMT_UTC_SYNC_CMD`, and a set of coexistence parameters in `sw_init`.

None of these is a register poke at WFSYS, which is consistent with the earlier
finding that no such write exists anywhere in the vendor tree.

The traces are kept at `build-phone/miui-traces/` (gitignored, and scrubbed of
the network name and MAC addresses before storage).

## `fw start`: the download as MIUI does it, and where it still stops

With the two EMI regions staged and hash-verified, MIUI's remaining step is one
command. `fw start` reproduces the whole sequence faithfully: disable DMA, **wait
for the engine to go idle** (`asicPdmaConfig(FALSE)` polls TxDMABusy and
RxDMABusy before touching anything, and this tree had left TxDMABusy latched
across several experiments), reset every ring pointer with
`WPDMA_RST_PTR = 0xFFFFFFFF`, program the `BASE_PTR_EXT` registers, program all
TX and both RX rings, write `CONN_DUMMY_CR`, enable with `clk_gate_dis`, and
send `INIT_CMD_ID_WIFI_START` -- CID 2, an 8-byte payload of `u4Override` and
`u4Address`, both zero.

```
engine went idle 1
ring3 base f0300000    rx1 base f0300800
glo_cfg armed 50001a75
FW_START packet bytes 72
DIDX AFTER 00000000
desc word1 40480000        DMADONE not set
glo_cfg after 50001a77     TxDMABusy asserted
SW_SYNC0 00000000
PLE 0x18008000 00000000    LMAC 0x18020000 00000000
```

The engine fetches and does not retire, as before.

**One new measurement, and it is a real one.** `pdma_addr_ext_en` (bit 26) is
what the vendor sets because `u4DmaMask` is 36. Setting it here made things
*worse*: `GLO_CFG` read back `0x54001a75` and **TxDMABusy never asserted at
all** -- the engine did not fetch the descriptor. With the bit clear it asserts.
So the bit is left clear, with that recorded rather than silently dropped: every
address this tree hands the chip is under 4 GB and every `BASE_PTR_EXT` is zero,
so the extension buys nothing and demonstrably costs the fetch.

That also says something useful in the other direction: **the descriptor address
is being read correctly**, because changing how the engine assembles it changes
whether it fetches.

### Where WiFi stands

Every stage that can be compared against a working system has been, and matches:

| stage | evidence |
|---|---|
| EMI staging | same three offsets and sizes as MIUI; FNV-verified against the file |
| ROM patch | `frag(23, 320)`, identical fragmentation |
| calibration | BT 448, WiFi 8192 at `0x1724d8`, data present in EMI -- all four numbers match |
| firmware image | tailer, regions, manifest identical |
| WiFi EMI sections | `0x177000` and `0x1fe000`, hash-verified |
| host register sequence | reproduced from a full trace of `wlanProbe` |

And ruled out by measurement, not argument: the payload, the data mode, the DMA
scheduler, the ring count, the RX rings, the PDA, any WMT command, `vcn33`,
`WFSYS_ON` writes, address extension, and -- corrected above -- the ready bits.

What remains is one fact with no explanation yet: **ring 3 fetches a descriptor
and the transfer never retires.** DIDX does not advance and DMADONE is never
written, from a chip state that a working system also downloads firmware from.

## The two things that were wrong, and the command that finally landed

`FW_START` now reaches the chip. Both causes were found the same way -- by
noticing that a register read said something a live block cannot say.

### 1. Nothing had ever powered the WiFi subsystem

A survey of the CR window split perfectly in two: everything in the CONN domain
answered (`CONSYS_RDY = 0x1d1e`, `HIF_LPCTL = 0x00030001`, `MISC_OFF =
0x42424242`) and everything in the WF domain read zero -- PLE, PSE, WF_PHY,
LMAC, and `WFSYS_ON` itself.

The MIUI boot log names the step in as many words:

```
wmt_func_wifi_on:WMT-FUNC: wmt wlan func on before wlan probe
```

`wlanProbe` never powers WiFi. **WMT does, over the STP link, before the WiFi
driver is even called** -- and this tree had `wmt_func_ctrl` already, used for
exactly one thing: `wmt_func_ctrl(0, 1, ...)`, function 0, Bluetooth. Function 3
had never been sent. That is why BT worked and WiFi did not.

```
btif func 3   ->  02 06 01 00 00        status 0

                        before      after
  WFSYS_ON  0x180ae000  0467c001  0467c033
  PLE       0x18008000  00000000  fffc0004
  PSE       0x1800c000  00000000  fffe0004
  WF_PHY    0x18010000  00000000  0000000c
  LMAC      0x18020000  00000000  82000000
```

**A correction belongs here.** The first survey was taken from a chip whose
firmware had already crashed, and on that chip `WFSYS_ON` read zero too. It was
briefly written up as "the WF power domain is dark". It is not: on a healthy
chip it reads `0x0467c001` before the function is turned on. The register was
zero because the MCU was dead, not because the domain was off. The conclusion
happened to point the right way; the evidence did not support it, and a reading
taken from a corpse is not a measurement of a live system.

### 2. The rings were in the wrong memory for the wrong master

With WFSYS powered, `FW_START` still would not retire: descriptor fetched,
TxDMABusy latched, DIDX frozen at zero.

The rings were in EMI, addressed as `0xF0300000`, and the file said why: EMI is
the one memory this tree had proof the chip reads, since `fw ram` stages the
patch there and the MCU executes it. **That confused two different masters.**
The CONNSYS *MCU* reads through a remap window where host `0xAB000000` appears
as `0xF0000000`. The *WFDMA engine* is a separate bus master that issues
ordinary physical addresses; `0xF0300000` means nothing to it, and a request to
an address that never answers is one the engine starts and can never finish.

The vendor's own `u4DmaMask = 36` says it plainly -- a mask is a statement about
physical address width, and it is meaningless for a fixed window.

`btif dma`, the ring-in-DRAM experiment, had been run before and failed. It had
failed because the WiFi subsystem was not powered. Re-run after `btif func 3`:

```
ring base 4012d580
didx after       00000001      the chip advanced it
desc word1 after c0200000      DMADONE, in a word we wrote as 0x40200000
glo_cfg after    10001875      TxDMABusy CLEAR
```

**Every DMA experiment in this effort had been run against an unpowered
subsystem**, so every negative result from them was worth nothing. Moving the
five rings, their RX buffers and the FWDL packet buffer into DRAM:

```
apex > fw start
ring3 base 4012e800
DIDX AFTER 00000001
desc word1 (bit31 = DMADONE) c0480000
glo_cfg after 50001a75          TxDMABusy clear
```

### 3. A real bug found on the way, which was not the cause

`fwdl_post` wrote the descriptor and the packet and rang the doorbell with no
cache maintenance at all, on a handset whose MMU and caches are on. `md` read
them back through the same cache and showed correct bytes while DRAM held
whatever was there before. That is a genuine defect and it is fixed --
`wpdma_desc_fill`, `wpdma_tx_ring_init` and `fwdl_post` now clean what they
write, and the DMADONE readback invalidates first, because a cached copy of a
descriptor we wrote ourselves reports DMADONE clear forever no matter what the
chip does.

It was **not** the reason `FW_START` stalled: with the flush in and the ring
still in EMI, it stalled identically. Recorded as a separate fault rather than
folded into the fix that happened to follow it.

### What is not done

`SW_SYNC0` is still `0x00000000`. That is expected and is the next step, not a
failure: `FW_START` is the last command of a download that has not happened yet.
The vendor sends `DOWNLOAD_CONFIG` and the region data over ring 3 first, and
only then does the firmware run and raise the ready bits.

## Waiting for the answer, and what the chip does not say

MIUI does not fire `FW_START` and walk away. Its log shows two separate waits:

```
wlanConfigWifiFunc: FW_START CMD send, waiting for RSP
wlanConfigWifiFunc: FW_START EVT success!!
wlanAdapterStart:   Waiting for Ready bit..
```

an **event** on an RX ring first, and the ready bits only after. `fw start` used
to disable the DMA the instant the descriptor retired, which leaves the chip
nowhere to write that event and makes "no response" a foregone conclusion rather
than a measurement. It now holds the rings up and polls both RX rings and the
sync register for two real milliseconds-counted seconds.

**The claim that MIUI's whole download is two EMI writes and one command has now
been checked rather than repeated.** It holds, and the trace is worth quoting
because it is what rules out an entire branch of work:

```
79: wlanDownloadEMISection: EmiPhyBase:0xab000000 offset:0x177000
82: wlanDownloadEMISection: EmiPhyBase:0xab000000 offset:0x1fe000
84: wlanConfigWifiFunc: FW_START CMD send, waiting for RSP
```

No `DOWNLOAD_CONFIG`, no per-section ring transfers. Line 96 says why the other
three regions never move: *"MCU patch is not downloaded by wlan driver, read
patch info"* -- they are the WMT layer's business, and `fw ram` already stages
them. So the sequence this tree runs is the complete one.

### Where it stands

```
DIDX AFTER 00000001                 the chip took the descriptor
desc word1 c0480000                 DMADONE, written by the chip
glo_cfg after 50001a75              TxDMABusy clear
int status 0x18004200 00000080      TX-done for ring 3
what answered ... 0                 nothing, in 2000 ms
SW_SYNC0 00000000
```

The command is **delivered and acknowledged by the hardware** and the firmware
does not act on it. That is a different and much narrower problem than the one
this file opened with.

### One address that is probably wrong

`SW_SYNC0` is recorded here as `0x180C1140`, and it reads zero throughout. A
scan of the block around it found `0x180C111C = 0x00000003` -- and `0x3` is
exactly the ready-bit mask. That looked like the answer, so it was checked
instead of believed: a snapshot of `0x180C1100..0x180C1180` taken before
`btif func 3` and again after shows

```
0x180c1100  80000001 -> 80000153
0x180c1104  03080003 -> 030f0303
0x180c1108  0b010500 -> 0b011071
```

and **`0x180C111C` was already `3` before the WiFi function was turned on**, so
it is not a WiFi ready bit. Turning WiFi on moves three words in this block and
none of them is a ready signal. The right address is still unknown; what is now
known is that these four are not it.

## LP-OWN: one write, and the firmware starts running

MIUI opens the whole download with a step that is easy to skim past, because
nothing happens between the two lines it prints:

```
wlanAdapterStart: Acquiring LP-OWN
wlanAdapterStart: Acquiring LP-OWN-end
```

It reads like a formality on a SoC part -- there is no PCIe link to wake -- and
the register makes it look like one twice over. Writing `PCIE_LPCR_HOST_CLR_OWN`
(bit 1) to `CONN_HIF_LPCTL` at `0x18007000` leaves it reading `0x00030001`,
exactly what it read before. **It is a write-1-to-trigger bit, so the readback
is not the witness and cannot be** -- which is why the first attempt at this was
written off as an ignored write.

The witness is the chip. Two cold runs, identical in every step but this one
write:

| | LP-OWN | `SW_SYNC0` | MCU pc |
|---|---|---|---|
| A | no | `0x00000000` | `0x0001e654` (SRAM) |
| B | yes | `0x00000004` | `0xf000a7cc` (**EMI**) |

Reproduced on both sides. Without it the firmware never acts on `FW_START`,
however correctly the command is delivered -- and it *was* being delivered:
DIDX advancing, DMADONE set, TxDMABusy clear, TX-done raised in `INT_STA`.

**A command can be perfect on the wire and still be dropped by a chip that has
not been told the host is driving it.** Every measurement in the previous
section was accurate and none of them could have found this, because they were
all measurements of the delivery path and the delivery path was fine.

The PSE queue state moves too, which is the packet actually landing:

```
0x1800c060  00000000 -> 0001df00
0x1800c064  00000000 -> 0fff0000
0x1800c080  00000000 -> 00404000
0x1800c08c  0fff0fff -> 0fff8fff
```

### CORRECTION: the firmware is not running, it is faulting

The paragraph that stood here read `SW_SYNC0 = 0x4` and the MCU pc in EMI as
"the firmware is running", and that is wrong. **`FW_START` crashes the
connectivity MCU.**

The tell was the pc. `0xf000b5a4` is where this chip sat the one previous time
its firmware died -- an earlier bad `FUNC_CTRL` -- and `0xf000a834` /
`0xf000b5a2` are within a couple of bytes of it. A pc "in EMI" was read as
progress when it is a two-byte spin in an exception handler. Checking took one
command, because a dead connectivity MCU has an obvious symptom: **Bluetooth
stops answering.**

Isolated by running the steps one at a time and asking after each whether HCI
still replies:

| after | Bluetooth | MCU pc |
|---|---|---|
| `btif func 3` + `fw wifi` | alive, HCI Reset + Read Local Version both answer | `0x0001e654` |
| LP-OWN | alive | `0x00000b04` (parked -- expected, and already documented) |
| **`fw start`** | **dead**, `<EXCEPT` on the wire | `0xf000b5a4` |

So the LP-OWN finding stands exactly as measured -- it is required, and without
it `FW_START` is ignored rather than acted on -- but what it unlocks is the
firmware *processing* the command, not the firmware *starting*. `SW_SYNC0 = 4`
is written on the way into a fault, not on the way up.

This does not undo the progress: before LP-OWN the command was delivered and
ignored, and now it is delivered and acted on. It moves the question from "why
is nothing listening" to "why does what it does with the command fault", which
is a better question to have. The coredump block at EMI `+0x68000` holds no
assert text, so the next thing to capture is the `<EXCEPTION>` string itself,
which this tree currently truncates at seven bytes because the STP frame parser
rejects it before the shell can see it.

## The chip says which address it faulted on

`FW_START` faults the MCU, and the firmware explains itself in ASCII over BTIF.
This tree was throwing that away: the STP frame parser rejects an un-framed
debug string after seven bytes (`<EXCEPT`) and by the time any later command
asks, the rest is gone. `fw start` now drains the link raw, in the same breath
as the command that caused the fault. 120 bytes:

```
<EXCEPTION> , Dump=25 , id=0x2 WIFI, isr=0x0, irq=0x12
{LP=0xA0F6}{ITYPE=0x1}{EVA=0x57000}{isr_t=0}{exp_t=4257653}
```

`id=0x2 WIFI` -- the WiFi subsystem, not Bluetooth. And **`EVA=0x57000` is the
faulting address**, which is exactly region 0 of the WiFi firmware image:

```
region 0   addr 00057000   len 4000    feature 00000007
region 1   addr 02010000   len 272     feature 00000007
region 2   addr 40100200   len 7600    feature 00000007
region 3   addr f0177000   len 476560  feature 00000080   -> staged in EMI
region 4   addr f01fe000   len 142224  feature 00000080   -> staged in EMI
```

**This overturns the conclusion two sections above.** That section reported, as
verified against the trace, that MIUI's entire WiFi download is two EMI writes
and `FW_START` -- no `DOWNLOAD_CONFIG`, no per-section ring transfers -- and
used it to rule out a whole branch of work.

The evidence for it was the *absence* of log lines, and absence of logging is
weak evidence about what code ran: `wlanImageSectionDownload` simply does not
print at the verbosity that trace was captured at. `wlanDownloadEMISection` does,
which is why the two EMI sections were visible and the other three were not.

The chip's own exception is much stronger evidence, and it points the other way.
`FW_START` was understood and executed -- the WiFi MCU started, jumped to
`0x57000`, and found nothing there, because **regions 0, 1 and 2 have to be
downloaded over ring 3 and never were.**

There is a silver lining in the fault. A firmware that jumps to region 0's
address is a firmware that parsed and acted on the command, which means the
64-byte init packet format this tree builds is correct -- something no amount of
staring at the byte layout had established.

### What this makes the next step

For each of the three non-EMI regions: `INIT_CMD_ID_DOWNLOAD_CONFIG` (CID 1,
payload address/length/dataMode) followed by the region's bytes over ring 3 as
PDA FWDL packets, and only then `FW_START`.

## `fw dl`: the firmware downloads, and the chip stops crashing

Three regions over ring 3, each preceded by its `DOWNLOAD_CONFIG`, then
`FW_START`:

```
region 0  addr 00057000  len 4000   data mode 0000000f  bytes sent 4000
region 1  addr 02010000  len 272    data mode 0000000f  bytes sent 272
region 2  addr 40100200  len 7600   data mode 0000000f  bytes sent 7600
regions downloaded 3    regions failed 0
FW_START didx 00000003
SW_SYNC0 00000002
btif bytes 0
pc 00000b04
```

**`btif bytes 0` is the headline.** Every previous `FW_START` answered with
`<EXCEPTION> ... {EVA=0x57000}`. This one says nothing, the MCU sits at
`0x00000b04` (the parked state LP-OWN puts it in, not the `0xf000b5a4`
exception spin), and **Bluetooth still answers HCI Reset and Read Local
Version**. The firmware took the download and did not fault.

`SW_SYNC0` moved `4 -> 2`. The ready mask is `0x3`, so bit 1 is up and bit 0
is not.

Making the ring actually be a ring was necessary to get here. `fwdl_post` wrote
descriptor 0 and set CIDX to 1 every time, which is correct exactly once: the
second packet writes a descriptor the chip has already consumed and sets CIDX to
a value it already holds, so the doorbell never rings. It now advances and
wraps, and completion is `DIDX == CIDX` rather than `DIDX != 0` -- on the wrap
from the last descriptor to the first, DIDX returns to 0 and a non-zero test
would call that a permanent failure.

### The trace has the whole init sequence, and it matches

`asicFillInitCmdTxdInfo` logs every init command MIUI sends:

```
ID[0x03] SEQ[1]  LEN[44]      CID 3 = ACCESS_REG, twice, BEFORE the download
ID[0x03] SEQ[2]  LEN[44]
ID[0x01] SEQ[3]  LEN[44]      DOWNLOAD_CONFIG  region 0
ID[0x00] SEQ[4]  LEN[2080]    2048 bytes
ID[0x00] SEQ[5]  LEN[1984]    1952 bytes     2048 + 1952 = 4000
ID[0x01] SEQ[6]  LEN[44]      region 1
ID[0x00] SEQ[7]  LEN[304]     272 bytes
ID[0x01] SEQ[8]  LEN[44]      region 2
ID[0x00] SEQ[9..12]           7600 in four fragments
                              EMI sections, then FW_START
```

Region for region and fragment for fragment, this is what `fw dl` now sends.
Two things fall out of it that were previously guesses:

* **The EMI sections get no `DOWNLOAD_CONFIG`.** The sequence numbers account
  for every command with none left over for them.
* **`SEQ[1]` and `SEQ[2]` are `CID 3`, `INIT_CMD_ID_ACCESS_REG`, and this tree
  never sends them.** They are what `wlanSetChipEcoInfo` reads its chip version
  through, and the driver prints the answer -- so at that point in MIUI the
  **event ring is already delivering replies**, before any firmware is
  downloaded. That makes them the cleanest available test of the RX path, which
  here has never delivered anything.

## The event ring answers, and two vacuous tests that hid it

`INIT_CMD_ID_ACCESS_REG` (CID 3) is the command MIUI sends first, twice, before
any firmware exists -- and it prints the replies. So on a working system the
event ring delivers before anything has been downloaded, which makes it the one
test that separates "the RX path is broken" from "the firmware is not up yet".

It works, and the answer can be predicted:

```
query 0x18002000   ->  addr echoed 0x18002000   value 0x00000000
query 0x80000000   ->  addr echoed 0x80000000   value 0x00008a00
query 0x18002004   ->  addr echoed 0x18002004   value 0x00000000
```

`0x80000000` is the WMT hardware-version register and `0x00008a00` is exactly
what MIUI's `wlanSetChipEcoInfo` prints as `HW[0x00008a00]`. Three distinct
queries, three distinct answers, one of them a value predicted in advance from
an independent source. The command format, the event ring, the RX buffers and
the round trip are all proven together.

**Getting there took removing two tests that could only report success.**

**1. `DIDX != 0` is true forever.** The RX wait asked whether DIDX was non-zero.
Once any event has ever arrived that is permanently true, and ring init does not
clear it. So the second query returned instantly, printed a buffer left over
from the first, and looked like a working round trip. It was caught only because
three different addresses came back with byte-identical answers naming the first
address. The wait is now edge-triggered on the value DIDX held before the
command, and reads the descriptor DIDX was pointing *at*.

**2. Ring init wrote `CIDX = 0` under a live `DIDX`.** Every command re-ran the
whole bring-up -- LP-OWN, reset pointers, reprogram five rings, re-arm. Correct
for the first command; for the second it writes `CIDX = 0` while the hardware's
`DIDX` is still `1`, so the ring reads as seven outstanding descriptors that were
never queued and the chip stops consuming. `WPDMA_RST_PTR = 0xFFFFFFFF` does
**not** clear DIDX on this chip, which is worth recording because the code
assumed it did.

It presented as "the chip answers the first init command and then goes deaf",
which invited a search for firmware state that does not exist. The HIF now comes
up once, as it does in `wlanAdapterStart`, and commands go down it afterwards;
`fwdl_reset` syncs to the hardware's DIDX rather than assuming zero; and no
command tears the DMA down behind itself.

## FW_START is answered, and rejected

With the HIF up once and the download run, `FW_START` produces a real reply:

```
1c 00 00 e0 ... 0c 00 00 e0 | 01 04 00 00 | 05 00 00 00
                              EID 1        status 5
```

EID 1 is `INIT_EVENT_ID_CMD_RESULT` (EID 2 is the `ACCESS_REG` reply above, which
is how the numbering is known), seq 4 is the sequence this tree sent, and the
payload byte is the status. **MIUI's "FW_START EVT success!!" is a status of 0.
This is a 5: the command is rejected.**

That is a much better failure than silence, and it comes with an instrument: the
chip returns a `CMD_RESULT` for *every* init command, so each `DOWNLOAD_CONFIG`
and each data fragment can now be checked individually instead of assumed.

## Two corrections from the same run

### Requiring an event per fragment was wrong

Checking each command's `CMD_RESULT` looked like an obvious win, and applied to
`DOWNLOAD_CONFIG` and every data fragment it reported silence everywhere and
failed the download. **Silence is correct there.** MIUI sends those with
`fgIsNeedResp` false and waits on exactly one command -- its log says
`FW_START CMD send, waiting for RSP` and says it about nothing else. A round
trip per fragment would also be thousands of them. The check is kept for
`FW_START` alone.

### The 32-byte PDA data header was right, and the argument against it was good

`ACCESS_REG` works with the 64-byte prologue and returns the correct hardware
version, and its payload is 12 bytes, so the packet that works is 76 bytes total
with an **inner** count of 44 -- and `LEN[44]` is exactly what MIUI prints for
`DOWNLOAD_CONFIG`. That makes `LEN` look like the inner count, and then
`LEN[2080]` for a 2048-byte fragment would mean data packets carry the 64-byte
prologue too. The 32-byte builder was withdrawn on that reasoning.

Measured, same boot sequence, one variable:

| data header | result |
|---|---|
| 32 bytes | no fault, `SW_SYNC0 = 0x2`, `FW_START` answered **status 5** |
| 64 bytes | `<EXCEPTION>`, `pc 0xf000b5a4`, `SW_SYNC0 = 0x4` |

So `LEN` is the inner count for commands and the total for data -- inconsistent
logging, but exactly what two header layouts produce when the vendor prints
`u2TxByteCount` through a pointer whose type depends on the packet. The
deduction was clean and wrong, and the difference between a good argument and a
measurement is that only one of them is evidence. The builder is restored with
that written above it, because the argument will suggest itself again.

### Where it stands

```
regions downloaded 3    regions failed 0
FW_START status (0 = success) 5
FW_START: EVENT DELIVERED    desc w1 c01c0000
SW_SYNC0 00000002    btif bytes 0    pc 00000b04
```

The download completes, the chip does not fault, Bluetooth survives, and
`FW_START` is answered with a rejection. The whole remaining problem is one
status byte.

## The RX ring runs out after eight events

Nothing ever gave an RX descriptor back. The ring is eight deep and CIDX starts
at 7, which is the chip's permission to fill all of them; after that the next
event has nowhere to go and the ring silently stops delivering.

It is a nasty failure to read because it is intermittent by construction -- a
command answered early in a session and ignored later, which reads as firmware
state changing underneath you. It was found by reading one register four times
and getting two answers and then zeros. `wpdma_rx_recycle` now clears DMADONE,
cleans the line and advances CIDX; four reads in a row now all answer.

Clearing DMADONE matters as much as advancing CIDX: handing a descriptor back
with bit 31 still set offers the chip a slot that already claims to be full.

## What the download actually puts in the chip

`ACCESS_REG` reads the WiFi MCU's memory, so region 0's landing site can be read
directly rather than argued about.

```
                     before download   after download
  0x57000            0x55555555        0x969f61c7
  0x57004            0xaaaaaaaa        ...
  file offset 0      0x36f688c0
```

`0x55555555 / 0xaaaaaaaa` is an uninitialised-SRAM pattern, so the region is
readable and empty beforehand. Afterwards it holds something that is **neither
the pattern nor the file's bytes** -- the download lands and the PDA transforms
it on the way.

### A control that killed a good hypothesis

Two earlier runs gave different values at `0x57000` (`0x3aaa6a81`, `0xe2f1365c`),
and decryption of a fixed image with a fixed key cannot vary per boot. That
pointed hard at the key: a decryption reaching for a key register nothing had
loaded would vary exactly like that, and `DOWNLOAD_CONFIG` has a
`WORKING_PDA` bit this tree never sets.

`0x1F` (that bit set) breaks the download outright -- `regions downloaded 0`. And
then the control: **two identical cold runs at the default `0x0F` both gave
`0x969f61c7`.** The output is deterministic; the earlier difference came from the
commands that preceded the download, not from the download. Reads within a boot
are stable too (the same address three times, and `0x80000000` still returning
`0x8a00`).

So the wrong-key hypothesis is dead, and it was worth four minutes to kill it
rather than build on it.

## Asking the chip why

`INIT_CMD_ID_QUERY_PENDING_ERROR` (CID 4) is answered with
`INIT_EVENT_ID_PENDING_ERROR` (EID 3):

```
before any download          no event at all
after the rejected FW_START  eid=3 seq=9  payload 00 61 0d 58 00 00 00 00
another run, same point      eid=3 seq=9  payload 00 61 45 08 00 00 00 00
```

Only `00 61` is stable across runs; the two bytes after it and the event's tag
word vary. Two bytes is not enough to decode a vendor error field, and guessing
at it is how the last three wrong conclusions in this file were made. What it
does establish is that the firmware is alive enough to answer a fourth distinct
command ID and that it has *something* pending, which the pre-download silence
says it did not have before.

## Where WiFi stands

Working, each verified by something the chip did rather than something the host
wrote:

* the WiFi subsystem powers on (`btif func 3`), and PLE/PSE/PHY/LMAC come alive
* LP-OWN transfers the HIF to the host, without which commands are ignored
* the DMA rings work in DRAM -- descriptors fetched, DMADONE written back
* commands are delivered and **answered**: `ACCESS_REG` returns `0x8a00`, the
  value MIUI's own log prints
* the event ring delivers and is now replenished
* all three non-EMI regions download and **land in the chip's memory**, read back
  through `ACCESS_REG`
* the chip does not fault, and Bluetooth survives the whole sequence

Open: `FW_START` returns status 5 instead of 0, and the ready bit does not
assert (`SW_SYNC0 = 0x2`, mask `0x3`). Decoding status 5 and that pending-error
field is the next step, and it probably wants the vendor header rather than more
inference from this end.

## FW_START succeeds: one bit, read out of the vendor's own code

Status 5 was a missing bit in the download data mode, and no amount of reasoning
from this end was going to find it -- because the trace does not contain it and
the packets were correct.

The handset's own driver does contain it. Booting the rooted MIUI image (after
`fastboot erase metadata`, without which it will not boot) and pulling
`/vendor/lib/modules/wlan_drv_gen4m.ko` -- 4.6 MB, **not stripped** -- gives
`wlanGetDataMode` directly:

```
if (feature & 1) { w8 = (feature & 0x10) ? 0x49 : 0x09
                   w8 |= feature & 6 }
if (arg1 == 1)   { w8 |= 0x10 }
return w8 | 0x80000000            <- unconditional, outside every branch
```

Everything this tree computed was already right -- `0x09` for the encryption and
reset bits, the key bits copied across unchanged, `0x40` when the mode-select bit
is set. **Bit 31 was simply not there.**

```
data mode 0x0000000F   FW_START status 5
data mode 0x8000000F   FW_START status 0     <- "FW_START EVT success!!"
```

One variable, everything else identical, and reproduced from a cold flash with
the fix compiled in rather than forced from the shell.

**What made it invisible from this side:** without the bit the PDA still accepts
the download and still writes transformed bytes into the chip. `0x57000` goes
from an uninitialised `0x55555555` to a stable `0x969f61c7` either way, and the
regions all report as sent. Nothing about the transfer looks wrong at any point.

Four separate attempts were made to reason this out -- from the packet shapes,
from `LEN` in the trace, from a supposed per-boot key, from the `WORKING_PDA`
bit. All four were wrong. Reading the vendor's code took ten minutes.

The module also confirms two things previously inferred: `wlanConfigWifiFunc`
builds a 72-byte command (`0x48`, = 64 + 8), and packs `0x00A00002` -- CID 2,
`ucPktTypeID` `0xA0` -- exactly the layout this tree emits.

### `SW_SYNC0` is the right register after all

Earlier this file doubted `0x180C1140` because it read zero throughout. A
differential across the now-succeeding download settles it:

```
0x180c1108   0b011071 -> 0b010d71
0x180c1140   00000000 -> 00000002     <- SW_SYNC0, moved by the firmware
0x180c114c   00000001 -> 00000000
```

It is written by the firmware as a result of a successful `FW_START`. It just
holds `2` where the vendor's `sw_ready_bits` mask is `0x3`, and it stays at `2`
-- checked repeatedly over ten seconds, not once.

So: **the WiFi firmware download completes and the firmware accepts the start.**
What is missing is bit 0 of the ready word.

## The ready mask is 6, not 3 -- and where the last bit stands

`mt66xx_chip_info_connac` in the vendor module carries the whole ready check as
data, so it can be read rather than guessed:

```
  +0x38  ready CR        0x81021140     -> host 0x180C1140
  +0x3c  sw_ready_bits   0x00000003
  +0x40  shift           0x00000001
```

and `wlanCheckWifiFunc` does

```
  lsl w27, w22, w8        ; mask = sw_ready_bits << shift  = 6
  and w26, w27, w9
  cmp w26, w27            ; (val & 6) == 6
```

So **the target is `6`, not `3`** -- the `Check ready_bits(=0x3)` in the log is
the unshifted field, exactly as suspected. It also confirms `0x180C1140` is the
right register, independently of the differential that showed it moving.

This tree reads `2`: one of the two bits is up.

### `halEnableFWDownload` is called twice, and the second call was missing

`asicEnableFWDownload` reads `0x4208`, does `bfi w2, w8, #9, #1` and writes it
back -- one bit, as already documented here. What was missing is that
`wlanDownloadFW` **ends** with

```
  mov  w1, wzr
  bl   halEnableFWDownload      ; FALSE
```

so bit 9 is clear by the time `wlanConfigWifiFunc` sends `FW_START`. Ring 3
bypasses the DMA scheduler only while firmware is being downloaded. `fw dl` now
clears it after the regions and before the start, and `GLO_CFG` reads
`0x50001875` there. `FW_START` still returns 0; the ready word still reads 2.
Correct either way, and now it matches the vendor.

### What `FW_START`'s payload is actually built from

`wlanConfigWifiFunc` composes `u4Override` from three flags -- `BIT(0)` from its
first argument, `BIT(1)` from a capability byte at `prAdapter+0xe0b3`, `BIT(2)`
from its third -- and `u4Address` from its second.

`wlanConnacFormatDownload`, the caller on this chip, walks the 40-byte region
tailers looking for one whose **feature byte has bit 5 set**, takes the address
8 bytes before it (tailer offset 16 -- the region address), and passes
`w1 = (address != 0)`. **None of this image's five regions has feature bit 5**
(`0x07 0x07 0x07 0x80 0x80`), so the vendor sends address 0 and clears `BIT(0)`
-- which is what this tree already sends.

Swept anyway, since the command is two words and guessing is expensive:

| override | FW_START status | ready word |
|---|---|---|
| 0 | 0 | 2 |
| 2 | 0 | 2 |
| 4 | 0 | 2 |

The override is not what is missing.

## The download was intermittent, and a spin count was why

One run in several failed a fragment of region 2 with the ring apparently
stalled. `fwdl_post` waited by counting loop iterations -- 600000 of them -- and
**a spin count is not a duration.** It changes with the compiler, with cache
state, and with whatever else the core is doing, so the budget was simply
sometimes too short. That is indistinguishable from a chip that occasionally
drops a descriptor until you measure with a clock.

It is now a millisecond budget spent through `a64_delay_us`, and a stall reports
the offset, DIDX, CIDX and `GLO_CFG` instead of a bare failure code. The
download has been reliable since.

This mattered more than a flaky test would: a region that silently half-lands is
exactly what would let firmware start and never finish initialising, so it had
to be excluded before anything else about the ready bit could be trusted.

### The download is verified byte-correct

`ACCESS_REG` reads back what actually landed, and the value is stable across
identical cold runs, so it works as an integrity check:

```
0x00057000 = 0x969f61c7     region 0, same as the two A/A control runs
0x00057004 = 0x15ddae95
0x02010000 = 0xe8e319b1     region 1 landed too (was the uninitialised pattern)
```

## Where the last bit stands

With everything above in place:

```
regions downloaded 3   regions failed 0
glo_cfg with fwdl off 50001875
FW_START status (0 = success) 0
FW_START: EVENT DELIVERED
SW_SYNC0 00000002        (target 6)
fw evt 30000 -> events seen 0
```

So the firmware **accepts the start, answers it, and then says nothing for
thirty seconds**, with the ready word holding one of its two bits.

Ruled out, each by measurement rather than argument:

* the download -- byte-verified in the chip's own memory, reproducibly
* `u4Override` -- swept 0, 2, 4; status 0 and ready 2 in all three, and the
  vendor's own caller sends 0 for this image (no region has feature bit 5)
* the FWDL bypass bit -- now cleared before the start, as `wlanDownloadFW` does
* `DOWNLOAD_CONFIG` for the EMI sections -- `wlanDownloadEMISection` calls only
  ioremap, memcpy, iounmap and the MPU pair, so there is none to send
* EMI visibility -- `0xF0177000` reads back exactly what the host wrote there
* time -- thirty seconds, and the ring is replenished throughout so it cannot
  have filled

What is left is what the second ready bit means, and that is a firmware-internal
state this end cannot see. The next thing worth doing is reading the working
system's own value: MediaTek exposes CR access through `/proc/driver/wmt_dbg`,
so booting MIUI with WiFi up and reading `0x180C1140` there would say whether it
reaches 6 and when.

## `fw dl` now places all five regions itself, in the vendor's order

`wlanImageSectionDownloadStage` is **one** loop over the sections that dispatches
each to `wlanDownloadEMISection` or `wlanDownloadSection`, so the vendor's order
is regions 0, 1, 2 over the ring and then 3, 4 into EMI, with nothing in
between. This tree staged EMI in a separate earlier command, which put the
memcpys *before* the ring transfers rather than after.

There was no particular reason to think that mattered, and it turns out it does
not -- but removing a known difference costs one run and is worth more than
another hypothesis about what is left. `fw dl` is now self-contained:

```
bytes sent 4000 / 272 / 7600        regions 0,1,2 over ring 3
-> EMI offset 00177000  bytes 476560
-> EMI offset 001fe000  bytes 142224
regions placed (3 over the ring + 2 into EMI) 5   failed 0
FW_START status (0 = success) 0
SW_SYNC0 00000002
```

`fw wifi` is kept: it hash-verifies each EMI region against the file, which is
how those bytes were checked in the first place.

Also tried, on the live post-start chip: a second WMT `FUNC_CTRL(3)`. It is
accepted (`02 06 01 00 00`) and changes nothing. `WFSYS_ON` still reads
`0x0467c033` and PLE `0xfffc0004`, so the subsystem is up and stays up.

### The host side is now a faithful copy of the vendor's

Every step `wlanAdapterStart` takes before the ready wait is reproduced, and each
was checked against the driver binary rather than inferred: LP-OWN, the HIF
brought up once, `halEnableFWDownload(TRUE)`, the five sections in order with
`DOWNLOAD_CONFIG` only for the three that travel over the ring, the data mode
including bit 31, `halEnableFWDownload(FALSE)`, and `FW_START` with override 0
and address 0 -- which is what the vendor's own caller computes for this image.

`FW_START` is accepted with status 0. The firmware then emits nothing for thirty
seconds and `SW_SYNC0` holds `2` of `6`.

## What the working system's own rails and modules say

Two more vendor modules pulled off the handset (`build-phone/`, gitignored):
`wmt_drv.ko` (2.1 MB) and `wmt_chrdev_wifi.ko`. `wmt_drv` is the WMT/connsys
layer that turns the WiFi function on before the WiFi driver is ever called.

Its `wmt_plat_soc_paldo_ctrl` dispatches to three rails -- `vcn28`,
`bt_paldo` and **`wifi_paldo`** -- so WiFi has a power rail of its own,
separate from Bluetooth's. That made the rails worth measuring on a system where
WiFi actually works, which is something `/sys/class/regulator` will simply say:

```
vcn18         enabled    1800000 uV
vcn33_1_wifi  enabled    3300000 uV
vcn33_2_wifi  DISABLED   2800000 uV
```

(`vcn33_1_bt` and `vcn33_2_bt` are separate consumers of the same two LDOs, both
disabled with Bluetooth off.)

**This tree brings up all three**, so VCN33_2 was on where the vendor leaves it
off. Added `rail <name> [on|off]` -- named rather than a raw PMIC write, since a
bare poke at a regulator is one typo from a rail this handset needs -- and
matched the vendor exactly:

```
rail vcn33_2 off   CON0 00001c24  MON 00000000
rail vcn33_1       CON0 00001c25  MON 00000003
```

`FW_START` still returns 0 and `SW_SYNC0` still reads 2. The rails are not it,
but the difference was real and is now gone.

## `DOWNLOAD_CONFIG` verified against the vendor, field by field

`wlanImageSectionConfig` builds a **76-byte** command (`mov w27, #0x4c`), which
is 64 + 12 -- independently confirming both the 64-byte command prologue and
that `LEN[44]` in the log is the inner count. Its payload:

```
w24 = arg1  ->  payload[0]    address
w23 = arg2  ->  payload[4]    length
w22 = arg3  ->  payload[8]    data mode
```

Exactly what this tree emits. (It also picks CID 5 instead of 1 when its fourth
argument is 2 -- a path this image does not take, since the log shows `ID[0x01]`
throughout.)

## The one number that does not match

MIUI's own timestamps:

```
97.370560  FW_START CMD send, waiting for RSP
97.388507  FW_START EVT success!!          <- 18 ms later
97.388921  Waiting for Ready bit..
97.388935  Ready bit asserted              <- 14 us later
```

So on the working system the ready bits are **already set** by the time
`FW_START`'s event arrives, and that event takes 18 ms to come back. Here it
comes back in **0 ms** and the ready word never moves.

**This is suggestive, not conclusive, and the reason matters:**
`wlanConfigWifiFunc` polls for the reply in a sleep loop, so some of those 18 ms
could be scheduling latency rather than firmware work. It is recorded because it
is the only measurable quantity left that differs, not because it proves the
firmware is short-circuiting.

## Status

Everything the vendor's host side does before the ready check is now reproduced
and checked against its binaries: LP-OWN, the HIF up once, the ring set,
`halEnableFWDownload` on and off, five sections in vendor order, the data mode
including bit 31, `DOWNLOAD_CONFIG` field-for-field, `FW_START` with the payload
its own caller computes, and the power rails. The firmware accepts the download,
configures the MAC (`LMAC 0x18020024` `0 -> 0x0404`, PLE and PSE both move),
answers `FW_START` with status 0, and then holds one of the two ready bits and
goes quiet.

## Four more assumptions checked, all of them fine

Each of these was load-bearing and none had been verified against the vendor:

* **Which feature bit selects EMI.** `wlanGetConnacFwInfo` masks the feature byte
  with `0x80` for the EMI flag and `0x40` for a second one this image never sets
  (`07 07 07 80 80`). Bit 7 is right.
* **The firmware file.** This tree loads
  `/firmware/WIFI_RAM_CODE_soc1_0_2a_1.bin`; MIUI logs
  `Request FW image: WIFI_RAM_CODE_soc1_0_2a_1.bin` and the same release
  manifest, `t-neptune-mp-soc1_0e1-2015-KRUG_SOC1_0_E1_ASIC-20200924182102`.
* **What WMT does for WiFi beyond the command.** `wmt_func_wifi_ops` is four
  entries and they resolve to `wmt_core_func_ctrl_cmd` plus chip-type lookups.
  The WiFi function-on really is just the `FUNC_CTRL` this tree sends -- there is
  no extra WMT hardware step being missed.
* **The shared mailbox.** All 64 words at EMI `+0x68000` read zero after a
  successful start, so the firmware leaves no diagnostic there. (It had content
  after the earlier crashes, so the read path works.)

`wmt_drv.ko` does touch the `0x180C` block in six places, which the wlan driver
never does -- but they land on `0x180C1200`, `0x180C1144` and `0x180C1340`, the
A-die configuration area, and they sit in an unsymbolized static region that
llvm-objdump misattributes to the nearest preceding symbol. Not pursued further
on that evidence; noted so the next attempt does not mistake it for a lead
already followed.

## Summary of the WiFi position

**Working, every item witnessed by something the chip did:**

| | |
|---|---|
| WiFi subsystem powers on | `WFSYS_ON` `0467c001 -> 0467c033`, PLE/PSE/PHY/LMAC come alive |
| LP-OWN transfers the HIF | `LPCTL` bit 0 clears; without it commands are dropped |
| DMA rings in DRAM | descriptors fetched, DMADONE written back by the chip |
| Commands answered | `ACCESS_REG` returns `0x8a00`, the value MIUI's log prints |
| Event ring delivers | and is replenished, so it no longer dies after 8 events |
| Firmware downloads | all five regions, byte-verified in the chip's memory |
| `FW_START` accepted | status 0 -- MIUI's "FW_START EVT success!!" |
| Firmware runs | it configures the MAC: LMAC, PLE and PSE all move |
| Bluetooth survives | HCI still answers after the whole sequence |

**Open:** `SW_SYNC0` holds `2` where the vendor waits for `6`
(`sw_ready_bits 3 << shift 1`), the firmware sends no events afterwards, and
WF_PHY is never touched. The host side is a faithful, binary-checked copy of the
vendor's at this point, so the next move is not another host-side hypothesis --
it is either the firmware's own view (a WM-side PC or log, which this end cannot
currently see) or an instrumented comparison run on the working system.

## Following the vendor's own diagnostic for this exact failure

When `wlanCheckWifiFunc` fails, `wlanAdapterStart` calls `halPrintHifDbgInfo`,
which calls **`haldumpPhyInfo`**. That is the vendor's own answer to "the ready
bit did not assert", so it names the registers worth looking at. It builds
chip address **`0x82072644`**.

`ACCESS_REG` takes chip-side addresses, so that can be read without guessing a
mapping -- and the mapping can be checked at the same time:

```
0x82070000 = 0x0000000c      via ACCESS_REG
0x18010000 = 0x0000000c      via md, host side
```

So chip `0x82070000` is host `0x18010000` one-for-one, and `0x82060000` reads
`0xfffc0004`, matching host `0x18008000` (PLE). Two blocks agreeing is what makes
the CR map verified rather than assumed.

The register the vendor dumps reads **zero**:

```
0x82072644 = 0x00000000
```

### The PHY is not dark, though

Surveying the block rather than one register:

```
0x18010000 = 0000000c    0x18010008 = 00003210
0x18010018 = 00ffffff    0x18010024 = 00000700   0x18010030 = 00000808
0x18012630 = 00002000
0x18013000 = 7284487f    0x18013004 = 00003535
0x18013008 = 35000033    0x1801300c = 33330000   0x18013010 = 37353500
```

The `0x35 0x33 0x37 0x3b` runs at `0x18013000` look like gain or power table
entries, which is calibration content -- put there before `FW_START` by the WMT
calibration step. So the PHY block has real data in it and is not simply
unpowered; what is missing is the firmware writing the part of it the vendor
checks.

### Bluetooth being on is load-bearing

The working MIUI run had Bluetooth off (`vcn33_1_bt disabled`) while WiFi came
up, and this tree leaves the BT function on. Worth a try -- and it breaks the
DMA:

```
btif func 0 off   -> accepted
fw dl             -> STALLED at offset 2048   didx 7  cidx 0  glo_cfg 50001a77
```

The ring wedged at the wrap with TxDMABusy latched. So the BT function staying
on is not an accident of this sequence, it is required: the connectivity MCU
that services it is part of the path. Recorded because "the working system had
BT off" is a reasonable thing to try again otherwise.

### And the ready CR has no siblings

There are **no** `0x8102xxxx` constants anywhere in the wlan driver's code -- the
ready register reaches it only as data, through `mt66xx_chip_info_connac+0x38`.
So there is no companion register in that block that the driver reads or writes,
and nothing to find by looking around it.

## The firmware thinks it succeeded

`INIT_CMD_ID_QUERY_PENDING_ERROR` answers with `EID 3` and a status byte of
**`0x00`** -- no pending error. The bytes after it vary run to run
(`0a 8e 68`, `61 0d 58`, `61 45 08`), so they are a counter or timestamp, not a
code; an earlier note here treated the second byte as stable and it is not.

A second `FW_START`, sent to a firmware that has already accepted one -- which
the vendor never does -- is also accepted: DIDX advances, an event comes back,
no exception, `SW_SYNC0` unchanged.

And it is not slow. Sixty seconds of listening after a successful start:

```
events seen 0        SW_SYNC0 00000002
```

Bluetooth still answers HCI Reset and Read Local Version afterwards, so nothing
in the sequence has damaged the chip.

So the position is precise: **the firmware downloads, starts, reports success,
reports no error, configures the MAC, and sets one of the two ready bits.** It is
not stuck, not faulted, and not waiting on the host as far as it will say.

### What is left to try, and what it would take

Everything the vendor's host side does is now reproduced and checked against its
own binaries, so the remaining levers are different in kind:

* **The firmware's own view.** The one time this chip volunteered its internal
  state was an assert: `<EXCEPTION> ... {LP=0xA0F6}{ITYPE=0x1}{EVA=0x57000}`,
  which named the faulting address exactly. A deliberate assert now would report
  where the N9 is executing. WMT has `wmt_dbg_assert_test` for this; wiring it
  up is real work but it is the one channel that has already proved it tells the
  truth.
* **An instrumented comparison on the working system.** `wlan_drv_gen4m.ko` is
  unstripped and MIUI is rooted, so the ready register could be sampled on a
  system where it reaches 6 -- which would at least say whether bit 2 appears
  before or after `FW_START`, and that halves the search.
* **The second ready bit's meaning.** It is not in the driver: there are no
  `0x8102xxxx` constants in its code and the CR arrives only as data from
  `mt66xx_chip_info_connac`. It is set by firmware, so it is named only in a
  header this handset does not carry.

### Forcing an assert does not work, and the instrumented route is a dead end

Two attempts to get the firmware to describe itself, both negative and both
worth recording so they are not repeated:

**A deliberate bad `ACCESS_REG` wedges the N9 silently.** Reading
`0xffffff00` produced no event, no exception text, and afterwards even the
known-good `0x80000000` query goes unanswered -- while Bluetooth still replies,
so the connectivity MCU is untouched. The N9's init handler can be wedged by a
bad address and it does **not** dump when it happens. The earlier
`<EXCEPTION> {EVA=0x57000}` came from a fault in the firmware's own start path,
not from a bad host command, and that distinction is why this looked promising
and is not.

**Raising the driver's debug level would not help either.** There is a
`/proc` `dbgLevel` entry and an `(INIT TRACE)` variant of the ready message, but
both `Check ready_bits(=0x%x)` prints take `sw_ready_bits` -- the constant -- and
`Waiting for Ready bit..` and `Ready bit asserted` carry no value at all. The
driver never prints what it actually read, so an instrumented run on the working
system would show nothing this end does not already have.

That closes the host side. The second ready bit is set by firmware, is not named
in any binary on this handset, and the firmware will not say what it is waiting
for -- it reports success and no error.

## The ready bits, named at last -- and it is a precise diagnosis

The gen4m driver source is public in several vendor trees. GitHub code search
for `WIFI_FUNC_NO_CR4_READY_BITS` lands on `chips/connac/connac.c`, and
`chips/connac.h` identifies it as **this** chip beyond doubt -- every constant
matches the struct read out of the handset's own binary:

```
CONNAC_CHIP_ID             0x0001      <- chip_info +0xac = 1
CONNAC_CHIP_ADIE_INFO      0x6631      <- chip_info +0xb0 = 0x6631
CONNAC_PATCH_START_ADDR    0x0001C000  <- chip_info +0x44 = 0x0001c000
CONNAC_TX_DESC_APPEND_LENGTH  32       <- chip_info +0x50 = 0x20
CONNAC_RX_DESC_LENGTH         16       <- chip_info +0x58 = 0x10
CONNAC_RX_INIT_EVENT_LENGTH    8       <- chip_info +0x60 = 8
CONNAC_RX_EVENT_HDR_LENGTH    12       <- chip_info +0x64 = 0xc
```

(`RX_INIT_EVENT_LENGTH 8` also confirms this tree's event parsing: 16 bytes of
RXD, 8 of init-event header, payload at +24.)

And the enum:

```c
enum ENUM_WIFI_FUNC {
    WIFI_FUNC_INIT_DONE = BIT(0),
    WIFI_FUNC_N9_DONE   = BIT(1),
    WIFI_FUNC_NO_CR4_READY_BITS = BITS(0, 1),   /* 0x3 */
    WIFI_FUNC_CR4_READY = BIT(2),
    ...
};
```

`sw_ready_bits` is `NO_CR4_READY_BITS`, shifted by 1. So in the register:

| register bit | meaning | here |
|---|---|---|
| 1 | `WIFI_FUNC_INIT_DONE` | **set** |
| 2 | `WIFI_FUNC_N9_DONE` | **not set** |

`.is_support_cr4 = FALSE` for connac, so both bits come from the N9 itself.

**The download and init phase completes. The N9 -- the WiFi CPU that runs the
618 KB of firmware in EMI -- never signals that it is up.** That is a much
sharper statement than "one of two bits", and it points at the EMI firmware
rather than at anything on the command path.

### The source also settles the FW_START payload for the third time

```c
ram_entry = wlanDetectRamEntry(&prAdapter->rVerInfo);
rCfgStatus = wlanConfigWifiFunc(prAdapter,
                (ram_entry == 0) ? FALSE : TRUE, ram_entry, ucPDA);
```

`wlanDetectRamEntry` returns the address of the region carrying
`DOWNLOAD_CONFIG_VALID_RAM_ENTRY`; no region in this image has it, so
`ram_entry = 0`, the enable flag is FALSE, and `ucPDA = PDA_N9 = 0` -- which
means override `BIT(2)` is clear too. Payload `{0, 0}`, exactly what this tree
sends.

### One host step this tree does not do at all

`os/linux/plat/mt6785/plat_priv.c` -- the platform file for **this SoC** --
defines an EMI MPU region for WiFi:

```c
#define WIFI_EMI_MEM_OFFSET    0x140000
#define WIFI_EMI_MEM_SIZE      0x130000

region_info.start  = emiPhyBase + WIFI_EMI_MEM_OFFSET;
region_info.end    = emiPhyBase + WIFI_EMI_MEM_OFFSET + WIFI_EMI_MEM_SIZE - 1;
region_info.region = 26;
SET_ACCESS_PERMISSION(region_info.apc, enable ? LOCK : UNLOCK,
    FORBIDDEN x13, NO_PROTECTION, FORBIDDEN,
    enable ? FORBIDDEN : NO_PROTECTION);
emi_mpu_set_protection(&region_info);
```

`0xAB140000 .. 0xAB26FFFF` is exactly where the WiFi MCU RAM image (`0x140000`)
and both EMI firmware regions (`0x177000`, `0x1FE000`) live. The driver unlocks
it, copies, and re-locks it with a single domain permitted and the host
forbidden.

**This tree never programs the EMI MPU.** Whether that matters is not obvious --
an MPU restricts rather than grants, and the host can still read `0xAB177000`
here, which on a locked region it could not -- so the region is simply
unconfigured. But it is the one step in the vendor's host path that has no
counterpart here, and it governs access to precisely the memory the N9 fails to
come up from.

## `mdi`, and a measurement that could only ever say "no"

`md` reads through the CPU's cache. That is right for MMIO and wrong for any
memory the chip writes: snapshotting a DRAM range with `md`, letting the chip
run, and reading it again returns the **first** read's cached copy, so the diff
is empty whatever the chip did.

This was caught while asking whether the WiFi MCU writes to EMI while it is
supposedly running. `md` answered "no", and it would have answered "no"
regardless -- the same shape of error as the `DIDX != 0` test earlier in this
file. `mdi` does the same job with `conn_emi_invalidate` first.

Redone properly, snapshotting before `fw dl` and again after, at two windows
that firmware staging does not touch (regions 3 and 4 end at `0x220BD0`):

```
0xab230000   no change
0xab260000   no change
```

**Stated with its limits:** that is two 96-byte windows out of a 1.2 MB region,
so it is weak evidence, not proof. What it is not any more is circular.

# THE READY BIT ASSERTS. The WiFi firmware is up.

```
region 0  config ack status 0   bytes sent 4000
region 1  config ack status 0   bytes sent 272
region 2  config ack status 0   bytes sent 7600
regions placed 5   failed 0
FW_START seq 11
FW_START status (0 ok, 5 timeout, 256 silence) 0
FW_START reply took ms 25            <- MIUI takes 18
SW_SYNC0 00000006                    <- INIT_DONE | N9_DONE
pc 0001e654                          <- the MCU's normal loop, not parked
```

`SW_SYNC0` reads `6` on three successive reads and Bluetooth still answers HCI.
That is `sw_ready_bits << sw_ready_bit_offset` exactly -- the value
`wlanCheckWifiFunc` waits for, and the one MIUI logs as "Ready bit asserted".

Two things had to be corrected to get here, and both were **wrong conclusions of
mine, not missing information**.

## 1. "FW_START succeeds" was a false reading

Bit 31 of the data mode is `DOWNLOAD_CONFIG_ACK_OPTION`
(`include/chips/fw_dl.h:80`) -- not a validity flag. Setting it makes the
firmware acknowledge **every** `DownloadConfig` with its own `CMD_RESULT`, and
`wlanImageSectionConfig` blocks on that ack before streaming the region's data:

```c
#if CFG_ENABLE_FW_DOWNLOAD_ACK
	/* 7. Wait for INIT_EVENT_ID_CMD_RESULT */
	u4Status = wlanConfigWifiFuncStatus(prAdapter, ucCmdSeqNum);
#endif                                    /* chips/common/fw_dl.c:1323 */
```

`beg_evt_wait` took the **oldest** unconsumed event and never checked its
sequence number. So three config acks were queued and "FW_START status 0 in
0 ms" was really region 0's ack, seq 1. The single reply this file did once
decode by sequence -- `01 04 00 00 | 05` -- was FW_START's own, and status 5 is
`WIFI_FW_DOWNLOAD_TIMEOUT` (`include/nic_init_cmd_event.h:214`).

That also explains the two things that never added up and were written here as
open questions: the reply arriving in 0 ms where MIUI takes 18, and bit 31
"fixing" the status while the bytes landed at `0x57000` stayed identical. **It
changed which event was read, not what the chip did.**

Matching by sequence made the real state visible at once:

```
region 0  config ack status 0   took 0 ms
region 1  config ack status 5   took 62 ms     <- TIMEOUT
region 2  config ack status 5   took 62 ms     <- TIMEOUT
```

## 2. The PDA data prologue is 64 bytes, not 32

`wlanImageSectionDownload` (`chips/common/fw_dl.c:1344`) allocates

```c
sizeof(struct INIT_HIF_TX_HEADER) +
sizeof(struct INIT_HIF_TX_HEADER_PENDING_FOR_HW_32BYTES) + u4ImgSecSize
```

and fills it with the same `NIC_FILL_CMD_TX_HDR` macro commands use, with
`ucCID = 0` and `INIT_CMD_PDA_PACKET_TYPE_ID`, which is `0xA0` -- the same value
commands use. Sixty-four bytes.

This file previously recorded 32, on an experiment where the 64-byte form
faulted the chip. **That experiment ran with the wrong data mode** -- before bit
31 was known -- when both forms failed and only their failure modes differed. A
difference between two failures is not evidence for either, and the conclusion
drawn from it did not survive.

The arithmetic fits the symptom exactly: with a 32-byte prologue every packet is
32 bytes short of what the firmware parses out, so region 0's 4000 bytes arrive
as 3936, the PDA waits for the rest, and the **next** `DownloadConfig` returns
`TIMEOUT` -- which is precisely what was measured.

## What this cost, and the lesson

Both errors were self-inflicted and both survived because a wrong answer looked
like the right one: an ack read without checking whose it was, and a conclusion
drawn from comparing two broken configurations. The instruments this file has
been adding all along -- edge-triggered waits, invalidated reads, sequence
matching -- exist because each of them replaced something that could only ever
report success.

## The normal command channel works, and the firmware talks

With the ready bit asserted the init channel is finished with. Real commands are
a different path in three ways, all from `struct WIFI_CMD`
(`include/nic_cmd_event.h`) and `asicFillCmdTxdInfo`
(`chips/common/cmm_asic_connac.c`):

* they go on **TX ring 15**, not ring 3 -- `connac_bus_info.tx_ring_cmd_idx = 15`
* the 64-byte header has a different layout: `ucSetQuery` at +38, `ucSeqNum` at
  +39, `ucExtenCID` at +41, `ucS2DIndex` at +42
* `u2Length` at +32 is `TxByteCount - 32`, not `- 64`

`sizeof(struct WIFI_CMD)` is exactly 64, which is why the vendor's first normal
command logs as `LEN[32]` -- a header with no payload at all. That command is
`wlanSendDummyCmd`: `CMD_ID_DUMMY_RSV` (0x00), set, no payload, no response
expected, and MIUI sends it immediately after "Ready bit asserted".

`fw cmd` sends exactly that:

```
SW_SYNC0 (want 6) 00000006
ring15 base 40132c20      packet bytes 64
ring15 didx before 00000000
ring15 didx after  00000001
the command ring took it
EVENT
24 00 00 e0 ... 10 00 00 e0 | 07 01 ...
```

Two firsts. **Ring 15 accepted a descriptor** -- every packet this tree had ever
sent went down ring 3, the firmware-download ring, which stops being the right
channel the moment the firmware is up. And **the firmware sent an event nobody
asked for**.

Decoding it against `struct WIFI_EVENT` (12-byte header: `u2PacketLength`,
`u2PacketType` = `0xE000`, `ucEID`, `ucSeqNum`, ...): EID `0x07`, seq 1. The
sequence is not the 14 this tree sent, so it is not a reply --
**`EVENT_ID_SLEEPY_INFO`, marked "Unsolicited" in `ENUM_EVENT_ID`**
(`include/wsys_cmd_handler_fw.h:411`). A running firmware volunteering its sleep
state.

Worth noting for the parser: the event header sits at **+20** in an RX buffer
for normal events and at **+16** for init events, so `ucEID` is at +24 / +20
respectively. Both were read off real captures rather than assumed.

## The firmware answers a real query

`CMD_ID_GET_NIC_CAPABILITY` (0x80, query) returns `EVENT_ID_NIC_CAPABILITY`
(EID 0x01) carrying `struct EVENT_NIC_CAPABILITY`. Sent on ring 15 with sequence
14, and the reply comes back with **`ucSeqNum` 14** -- a matched round trip, not
another queued event:

```
EVENT eid 00000001   seq 14
  EVENT_ID_NIC_CAPABILITY
    product id 00006632
    fw version 00000002
    5G band disabled 00000000
    eeprom used 00000000
    rf cal fail 00000000
    bb cal fail 00000000
```

`product id 0x6632` is a real MediaTek part number reported by the firmware
itself, and **`rf cal fail` and `bb cal fail` are both zero** -- the RF and
baseband calibration passed. The event is 148 bytes with a 128-byte inner
length, so the whole capability record is there.

**The zero MAC address is correct, not a failure.** `ucEepromUsed` is 0, and
MIUI's own log for this handset says `wlanUpdateNetworkAddress: Using
host-supplied MAC address`. The firmware does not know a MAC; the driver gives
it one.

So the sequence is now: firmware downloaded, started, ready bit asserted, normal
command channel open, and the firmware answering queries with its own state.

## The vendor's post-ready sequence, reproduced

The full MIUI log gives the exact command order after "Ready bit asserted", and
`ENUM_CMD_ID` names every one of them:

```
ID[0x00] SEQ[14] SET[1] LEN[32]     CMD_ID_DUMMY_RSV
ID[0x8A] SEQ[15] SET[0] LEN[32]     CMD_ID_GET_NIC_CAPABILITY_V2
ID[0x02] SEQ[16] SET[1] LEN[44]     CMD_ID_BASIC_CONFIG
ID[0x0F] SEQ[17] SET[1] LEN[88]     CMD_ID_SET_DOMAIN_INFO   (twice)
ID[0x49] SEQ[19] SET[1] LEN[1384]
ID[0x48] SEQ[20] SET[1] LEN[2080]
ID[0x28] SEQ[22] SET[1] LEN[68]     CMD_ID_SET_DBDC_PARMS
ID[0x02] SEQ[23] SET[1] LEN[44]     CMD_ID_BASIC_CONFIG again
ID[0x11] ...                        CMD_ID_BSS_ACTIVATE_CTRL
ID[0x14] ...                        CMD_ID_REMOVE_STA_RECORD
ID[0x12] ...                        CMD_ID_SET_BSS_INFO
```

The first three now run here, with lengths that match byte for byte:

```
fw cmd 0 set        the command ring took it     EVENT eid 07 (SLEEPY_INFO)
fw cmd 8a query     the command ring took it     EVENT eid EC  seq 14
fw cmd 2 set 12     u2Length 44                  the command ring took it
```

`EID 0xEC` is the `CMD_ID_GET_NIC_CAPABILITY_V2` reply, which the header
documents as `/* 0xEC (Query - CMD_ID_GET_NIC_CAPABILITY_V2) */`
(`include/wsys_cmd_handler_fw.h:562`), and its sequence number is the 14 this
tree sent -- a matched round trip on a second, different query.

`fw cmd <hex-cid> [set|query] [paylen]` sends any of them; the payload is
zero-filled, which is what the vendor sends for most of these structs
(`CMD_BASIC_CONFIG` is 12 bytes of which `wlanUpdateBasicConfig` sets only a
debug-level byte).

**What this is and is not.** The command channel is open and the firmware
answers on it. Association itself -- scan, join, the four-way handshake -- is
still ahead, and the commands above are the configuration that precedes it.
`CMD_ID_SCAN_REQ_V2` is `0x03`; it does not appear in this capture because that
boot connected to a known network without scanning.

# THE RADIO SCANS

`CMD_ID_SCAN_REQ_V2` (0x03), an active wildcard scan of the 2.4 GHz band:

```
payload bytes 1188      u2Length 1220
the command ring took the scan request
  event eid 0000000d              EVENT_ID_SCAN_DONE
  channels scanned 14
  scan state 00000007
  beacons counted during the scan 0
  total frames heard across channels 0
```

**`channels scanned 14`** -- the firmware swept every channel of the 2.4 GHz
band and reported completion. That is the radio actually operating, not just a
command being accepted.

`struct CMD_SCAN_REQ_V2` is 1186 bytes rounded to 1188 (`PARAM_SSID` carries a
`uint32_t`, so the struct aligns to 4), laid out field by field from
`include/wsys_cmd_handler_fw.h:1148` -- there is no capture of this command to
check against, because the MIUI trace on hand connected to a known network
without ever scanning. The size being right is confirmed by the firmware
accepting it and running: a wrong length would have been rejected.

`EVENT_SCAN_DONE` is decoded from `+32`: `ucCompleteChanCount` at +4,
`u4ScanDurBcnCnt` at +8, `aucChannelNum[64]` at +20 and
`aucChannelBAndPCnt[64]` -- beacons plus probe responses per channel -- at +212.

## And the receiver is deaf

Zero frames on all fourteen channels, with a live 2.4 GHz access point in the
same room. The RX data ring never moves either (`rx0 didx 0`). So the scan
executes and the receiver hears nothing.

Candidates, in the order the vendor does them and none yet tried:

* **`CMD_ID_SET_DOMAIN_INFO` (0x0F)**, which MIUI sends *twice* before anything
  else and which governs which channels are legal and at what power.
* **`CMD_ID_SET_RX_FILTER` (0x0a)**, which decides what the firmware passes up.
* **The antenna path.** The WMT layer runs `wmt_stp_init_wifi_ant_swap`
  (`ant swap mode = 1, main_polarity = 0, ant_sel = 0`) before `wlanProbe`, and
  this tree does not. Bluetooth works, so the A-die is alive, but WiFi's RF path
  may need its own switch set.

# WIFI RECEIVES. The stack read a network's name off the air.

```
  event eid 00000000
    pkt type (0xe000 = event) 00000000
    rxd len 0000019c                     412 bytes -- not an event, a frame
    frame control 00000050               subtype 5 = PROBE RESPONSE
    BSSID <redacted>
    first IE tag (0 = SSID) 00000000
    SSID length 19
    SSID: <redacted -- the household network>
  ...
  channels scanned 14
  beacons counted during the scan 7
    channel 3   frames heard 7
```

**This is a two-way radio transaction.** The frame is a *probe response*, not a
beacon, and its `addr1` is `02:00:00:00:00:01` -- the exact locally-administered
MAC this tree handed the firmware. So the radio **transmitted** a probe request
carrying that address, an access point **received** it, and **replied to it**,
and the reply came back up the ring and parsed.

(The SSID and BSSID are redacted here. They are the household's own network and
the standing rule keeps network identifiers out of the repo; they were read and
matched on the console.)

## What made the difference: the BSS needed a MAC

The first scan swept all 14 channels and heard **nothing**. `CMD_ID_BSS_ACTIVATE_CTRL`
(0x11) was the missing step, and the reason is simple once stated: an *active*
scan sends probe requests, and a probe request needs a source address. The
firmware reports `ucEepromUsed = 0` and a MAC of all zeros -- it does not have
one. MIUI's own log says the same: `wlanUpdateNetworkAddress: Using
host-supplied MAC address`.

`struct CMD_BSS_ACTIVATE_CTRL` is 12 bytes, matching MIUI's `LEN[44]`:

```
+0 ucBssIndex  +1 ucActive  +2 ucNetworkType (NETWORK_TYPE_AIS = 0)
+3 ucOwnMacAddrIndex  +4 aucBssMacAddr[6]  +10 ucBMCWlanIndex
```

With BSS 0 active and an address, the same scan hears frames.

## Frame layout, read off a real capture

The received frame sits at **+68** in the RX buffer: frame control, duration,
`addr1`/`addr2`/`addr3`, sequence control = 24 bytes, so the management body
begins at +92. A probe response or beacon body opens with 8 bytes of timestamp,
2 of beacon interval and 2 of capability, putting the first information element
at **+104** -- and the first IE is the SSID, tag 0.

## It is intermittent

Of three scans on the same boot, one heard 7 frames, one heard none, one heard
frames on two of the events it delivered. That is not surprising for a single
active scan with a 100 ms dwell -- a probe response has to arrive inside the
dwell window on the right channel -- but it is recorded as measured rather than
smoothed over. Nothing here retries or aggregates yet.

## A scan that produces a network list

Frames are now collected into a table keyed on BSSID, with the information
elements walked properly rather than read at a fixed offset:

```
beacons counted during the scan 11
  channel 3   frames heard 11
events seen 12      SCAN_DONE seen 1
networks found 1
  <BSSID redacted>  ch 03  <SSID redacted -- the household network>
```

Eleven received frames collapse to one network. The table is keyed on BSSID and
updated rather than appended, because a single busy access point answers on
several probe requests and would otherwise fill the table with itself.

`wifi_parse_ies` walks tag/length pairs from the first IE, bounded by the frame
length so a malformed element cannot run away, and picks out **tag 0** (SSID)
and **tag 3** (DS Parameter Set -- the channel).

**A cross-check worth having:** the channel parsed out of the DS Parameter Set
is 3, and the firmware's own `aucChannelBAndPCnt` array independently counts all
eleven frames on channel 3. Two different sources -- one the firmware's counter,
one the frame's own contents -- agreeing on the same number.

Only one network appears because the frames heard are *probe responses* to this
tree's own probe requests. Beacons from other networks need either a passive
scan or a longer dwell, neither of which this does yet.

## A passive scan finds the neighbourhood

An active scan only hears what answers *our* probe requests, which is why it
found exactly one network. `fw scan passive` uses `SCAN_TYPE_PASSIVE_SCAN` and
listens for beacons instead, with the dwell raised to 110 ms -- a beacon
interval is 100 TU, so the dwell has to be long enough to catch one.

```
networks found 4
  <BSSID>  ch 03  <the household network>
  <BSSID>  ch 06  <neighbour>
  <BSSID>  ch 08  <the household network, second radio>
  <BSSID>  ch 08  <neighbour>
```

Four distinct BSSIDs, each with the channel taken from its DS Parameter Set and
the SSID from its own information element.

**Checked against an independent source.** The desktop's own view of 2.4 GHz
(`nmcli dev wifi list`) lists the household network on channel 3 and a
neighbour's on channel 8. Both appear here on exactly those channels. Two of the
four this scan found are not in the desktop's list at all -- one of them the
household's own second radio -- which is what a scan taken at a different moment
from a different antenna looks like.

That is a working WiFi scanner: transmit or listen, receive real frames, walk
their information elements, and produce a deduplicated list of networks with
channels. (Identifiers are redacted here per the standing rule; they were read
and compared on the console.)

### Where association stands

The next step is joining, and it is a substantially larger piece than anything
above, because the firmware does not do it: gen4m's SAA state machine builds
Authentication and Association Request frames in software and transmits them.
That needs

* the 32-byte `struct HW_MAC_TX_DESC` (`include/nic/nic_tx.h:940`) filled
  correctly -- port and queue index, WLAN index, header format, own-MAC index,
  type/subtype, sequence -- which `nic_txd_v1_compose` (`nic/nic_txd_v1.c:311`)
  does across some fifty lines of packed fields,
* `CMD_ID_SET_BSS_INFO` (0x12, a 116-byte payload) and
  `CMD_ID_UPDATE_STA_RECORD` (0x13) to give the firmware the target BSS and a
  station record for it,
* the 802.11 authentication and association frames themselves, and the handling
  of the responses.

Only after all of that does the WPA2 four-way handshake become reachable -- and
that part is already done and gated, key wrap included.

## `SET_BSS_INFO`: putting the radio on the target's channel

`CMD_ID_SET_BSS_INFO` (0x12) is what tells the firmware which BSS it is dealing
with, and -- the part that matters for transmitting -- **which channel to sit
on**. A frame sent while the radio is parked elsewhere goes nowhere, so this is
the prerequisite for anything addressed to an access point.

The struct is 116 bytes; the header says so in a comment and MIUI's `LEN[148]`
agrees (148 + 32 = 180 total, less the 64-byte command header). The channel is
not a top-level field -- it lives inside `rBssRlmParam` at +68, whose own
`ucPrimaryChannel` is at +2, so it lands at **+70** overall.

Driven straight off the scan table:

```
networks found 5
  <BSSID>  ch 03  <household>
  <BSSID>  ch 06  <blank -- a hidden network>
  <BSSID>  ch 06  <household, third radio>
  <BSSID>  ch 08  <household, second radio>
  <BSSID>  ch 0b  <neighbour>

target <BSSID>  ch 03  <household>
ssid length 19
u2Length (MIUI logs 148) 148
the command ring took SET_BSS_INFO
SW_SYNC0 00000006      pc f0196a38
```

`u2Length 148` is byte-identical to what MIUI sends, and the SSID length matches
the name read off the air.

**A hidden network showed up and was handled correctly.** One of the five
broadcasts a zero-length SSID; the IE walker records it with an empty name
rather than mis-parsing the next element, which is what a fixed-offset read of
the SSID would have done.

### What is still needed to join

* `CMD_ID_UPDATE_STA_RECORD` (0x13) -- a station record for the AP.
* The TX data path. Management frames go out on **WPDMA ring 0** with
  `TC0 -> PORT_INDEX_LMAC, MAC_TXQ_AC0`, behind a 32-byte `HW_MAC_TX_DESC`. The
  field positions are now known: byte +2 carries the ether-type offset in words
  (`BITS(0,6)`), +3 the queue index (`BITS(2,6)`) and port index (`BIT(7)`), +5
  the header format (`BITS(5,6)`, `HEADER_FORMAT_802_11_NORMAL_MODE = 2`) with
  `TX_DESC_FORMAT = BIT(7)` selecting the long form, +7 the own-MAC index
  (`BITS(2,7)`), and +8 the type (`BITS(4,5)`) and subtype (`BITS(0,3)`).
  `NIC_TX_PSE_HEADER_LENGTH` is 4.
* The Authentication and Association Request frames themselves, and their
  responses.

## The TX descriptor: four fields whose zero is not a default

The first Authentication frame this tree ever transmitted was accepted by WPDMA
ring 0 -- `didx` advanced 0 -> 1 -- and nothing came back. The chip stayed
healthy throughout (`SW_SYNC0 = 6`), so the firmware had not crashed; the frame
simply produced no effect.

The descriptor was built from the field map above, which is correct as far as it
goes, and every field it does not mention was left zero. That was the mistake.
Reading `nic_txd_v1.c` -- the CONNAC-1 composer, the one this chip uses --
against `nic_tx.h` turned up four fields where zero is a *meaningful* value that
happens to mean "do nothing":

**Packet format (`TXD.DW1[25:24]`, the low two bits of byte +7).** The same byte
as the own-MAC index, which occupies `BITS(2,7)`. `nic_txd_v1.c` sets it from
`prMsduInfo->ucPacketFormat`, and `nicTxFillDesc` decides that value like this:

```c
if (prMsduInfo->eSrc == TX_PACKET_MGMT)
        prMsduInfo->ucPacketFormat = TXD_PKT_FORMAT_COMMAND;
else
        prMsduInfo->ucPacketFormat = prChipInfo->ucPacketFormat;
```

Every management frame goes out as `TXD_PKT_FORMAT_COMMAND` (2). Zero is
`TXD_PKT_FORMAT_TXD` -- "TXD only", a descriptor with no payload attached. The
hardware was told the packet had no body.

**802.11 header length (byte +5, `BITS(0,4)`).** Byte +5 is not just the header
format and the long-format bit; its low five bits carry the MAC header length in
words, set by `HAL_MAC_TX_DESC_SET_802_11_HEADER_LENGTH` whenever `fgIs802_11`.
Writing `0xC0` for "802.11 normal mode, long format" sets that length to zero.
A management header is 24 bytes, so the byte wants `0x80 | (2 << 5) | 12`.

**Remaining TX count (`u2TxCountLimit`, `BITS(11,15)` at byte +12).** The retry
budget. `nicTxGetTxCountLimitByTc` returns `NIC_TX_MGMT_DEFAULT_RETRY_COUNT_LIMIT`
= 30 for the management traffic class. The neighbouring `TX_DESC_TX_COUNT` field
names its own zero explicitly:

```c
#define TX_DESC_TX_COUNT_NO_ATTEMPT             0
```

**Remaining life time (byte +10).** `NIC_TX_MGMT_REMAINING_TX_TIME` is 2000 ms,
encoded in TU shifted right by `TX_DESC_LIFE_TIME_UNIT_IN_POWER_OF_2` = 5:
2000 ms -> 2000000 us / 1024 us-per-TU = 1953 TU, >> 5 = **61**.

The ether-type offset at byte +2, by contrast, turns out to be wrong to set at
all for an 802.11 frame -- the composer only writes it on the `HEADER_FORMAT_NON_802_11`
branch, alongside `SET_ETHERNET_II`.

### The witness for "did it actually go on air"

A descriptor that transmits zero times and a descriptor the AP ignores look
identical from the host: the ring consumes both. `nic_txd_v1.c` shows how the
vendor tells them apart -- a management frame with a TX-done handler gets a PID
and asks for a status report:

```c
if (prMsduInfo->pfTxDoneHandler) {
        prMsduInfo->ucPID = nicTxAssignPID(prAdapter, prMsduInfo->ucWlanIndex);
        HAL_MAC_TX_DESC_SET_PID(prTxDesc, prMsduInfo->ucPID);
        HAL_MAC_TX_DESC_SET_TXS_TO_MCU(prTxDesc);
}
```

`authSendAuthFrame` always installs one for an AP peer (`saaFsmRunEventTxDone`),
so a real Authentication frame always carries a PID. The firmware answers with
`EVENT_ID_TX_DONE` (0x0f), whose `struct EVENT_TX_DONE` gives `ucPacketSeq` (the
PID back), `ucStatus`, the assigned 802.11 sequence number, the wlan index, and
`ucTxCount` -- **the number of transmit attempts**. That last field distinguishes
"the radio never keyed up" from "it transmitted and the AP said nothing", which
is the distinction the silent first attempt could not make. PID is byte +0 of the
payload, so +32 in the normal-event layout; `ucTxCount` lands at +37.

`fw auth` now prints the PID it is about to use and decodes any TX_DONE it sees.

## The packet is not [TXD][frame]: the TXD-append

The corrected descriptor still transmitted nothing, and with `TXS_TO_MCU` set
there was no `EVENT_ID_TX_DONE` either -- not a failed transmission, no
transmission. The cause is a second descriptor nobody mentions until you read
the HIF layer.

`halWpdmaFillTxRing` sets the ring entry's length to a **constant**:

```c
pTxD->SDLen0 = NIC_TX_DESC_AND_PADDING_LENGTH + prChipInfo->txd_append_size;
if (prChipInfo->is_support_cr4)
        pTxD->SDLen0 += HIF_TX_PAYLOAD_LENGTH;
```

For this chip that is 32 + 32 = **64, whatever the frame length**, because
`chips/connac/connac.c` sets `txd_append_size = CONNAC_TX_DESC_APPEND_LENGTH`
(32) and `is_support_cr4 = FALSE`. The ring entry does not describe the frame at
all. A CONNAC data-ring packet is

```
[ HW_MAC_TX_DESC 32 ][ HW_MAC_TX_DESC_APPEND 32 ][ 802.11 frame ]
```

and the hardware fetches the body through a pointer *inside* the append.
`halTxUpdateCutThroughDesc` computes that pointer as the buffer base plus the
same headroom, so the frame is contiguous with the pair but still has to be
addressed explicitly:

```c
u4TxHeadRoomSize = NIC_TX_DESC_AND_PADDING_LENGTH + prChipInfo->txd_append_size;
rPhyAddr = prDataToken->rDmaAddr + u4TxHeadRoomSize;
```

**Which is why writing the frame at +32 fails silently.** It lands where the
append belongs. The hardware reads the first two bytes of the 802.11 header as
`au2MsduId[0]` -- for an Authentication frame that is `0xB0 0x00` -- finds
`TXD_MSDU_ID_VLD` (`BIT(15)`) clear, and has no payload pointer. It drops the
packet without transmitting and without raising a TX status. The ring still
consumes the descriptor and `didx` still advances, which is exactly why this was
indistinguishable from "the access point ignored us".

That `didx` advanced was never evidence the frame was sent. It only ever meant
the DMA engine read the descriptor.

### The append, as this chip wants it

Both `connac.c` and `mt7902.c` set `.fillHifAppend = fillTxDescAppendByHostV2`,
so it is the V2 encoding:

```
+0  au2MsduId[4]        token | TXD_MSDU_ID_VLD (BIT(15))
+8  arPtrLen[0].u4Ptr0  frame address
+12 arPtrLen[0].u2Len0  length BITS(0,11)
                        | address bits 32..34 in BITS(12,14)
                        | TXD_LEN_ML_V2 (BIT(15))
+14 u2Len1   +16 u4Ptr1   +20 arPtrLen[1]
```

`TXD_ADDR2_OFFSET` is 20 and `TXD_ADDR2_MASK` is `BITS(12,14)`, which moves
address bits 32..34 into the length word. EMI addresses here are 32-bit, so
those bits are zero.

The TXD's own `u2TxByteCount` is unaffected: `fillTxDescTxByteCount` adds the
append only when `ucPacketType == TX_PACKET_TYPE_DATA`, and a management frame
is not. It stays 32 + frame length.

One consequence for a cached CPU: the ring entry's length no longer covers the
frame, but the chip still reads the frame, so the flush has to span the whole
buffer -- descriptor pair *and* body -- not just the DMA length.

## Parking the radio: CH_PRIVILEGE

Independently of the above, a scan leaves the radio wherever the sweep ended,
and naming a channel inside `SET_BSS_INFO`'s `rBssRlmParam` describes the BSS
without moving the radio. gen4m has a whole AIS state for this,
`AIS_STATE_REQ_CHANNEL_JOIN`, which calls `cnmChMngrRequestPrivilege` to send
`CMD_ID_CH_PRIVILEGE` (0x1c) and does not advance to `AIS_STATE_JOIN` -- where
the Authentication frame is finally sent -- until the firmware answers with
`EVENT_ID_CH_PRIVILEGE` (0x10).

`struct CMD_CH_PRIVILEGE` is 24 bytes: `ucBssIndex`, `ucTokenID`, `ucAction`
(`CMD_CH_ACTION_REQ` = 0), `ucPrimaryChannel`, `ucRfSco` (`CHNL_EXT_SCN` = 0),
`ucRfBand` (`BAND_2G4` = 1), `ucRfChannelWidth`, two centre-frequency segments,
`ucReqType` (`CH_REQ_TYPE_JOIN` = 0), `ucDBDCBand`, a reserved byte, then
`u4MaxInterval` at +12 -- `AIS_JOIN_CH_REQUEST_INTERVAL` is 4000 ms -- and the
width/segments the AP advertised at +16.

`fw chan` sends it and waits for the grant, reporting when none arrives rather
than assuming one did.

### CH_PRIVILEGE crashed the firmware, and the pc said so

The first `fw chan` produced no grant -- and left `pc` at **0xf000b5a4**, the
exception handler. Earlier commands had left it at varying addresses
(`0x0001e654`, `0x0001de6c`), which is what a running MCU looks like. So this
was not "the firmware declined to answer", it was "the firmware died", and the
following `fw auth` was talking to a corpse. `SW_SYNC0` still read 6 throughout,
so the ready bits are no liveness test once the firmware is up; the program
counter is.

Reading the pc *before and after* each command is what localised it. A single
reading after a failure would have said nothing.

The size was not the problem. `cnmChMngrRequestPrivilege` in the handset's own
`wlan_drv_gen4m.ko` settles that:

```
f4778: mov  w1, #0x1c        CID 28 = CMD_ID_CH_PRIVILEGE
f477c: mov  w2, #0x1         fgSetQuery
f4780: mov  w7, #0x18        24 -- the length argument
```

and `cnmMemAlloc` is called with 0x18 too. 24 bytes, as the header says.

The problem was `ucDBDCBand`. The field is passed straight through --
`prCmdBody->ucDBDCBand = (uint8_t)prMsgChReq->eDBDCBand;`, no translation -- and
the AIS join path sets `prMsgChReq->eDBDCBand = ENUM_BAND_AUTO`. In
`enum ENUM_DBDC_BN` under `CFG_SUPPORT_CONNAC3X == 0` that is BAND_0=0,
BAND_1=1, BAND_NUM=2, BAND_ALL=3, **BAND_AUTO=4**, which lines up with the
firmware's own `ENUM_CMD_REQ_BAND_AUTO = 4`. Sending 1 asks for DBDC band 1 --
the second radio -- and the firmware faults.

`SET_BSS_INFO` takes the same value (`nic.c`: `rCmdSetBssInfo.ucDBDCBand =
ENUM_BAND_AUTO`) and had the same 1 in it. It did not crash there, which is
worth noting: the same wrong value was survivable in one command and fatal in
another, so "it did not crash" is not evidence a field is right.

## The event ring went deaf after every scan, and the test was the reason

With the firmware no longer crashing, `fw chan`, `fw sta` and `fw auth` all
reported **zero events** -- while the scan immediately before them, reading the
same ring, saw dozens. Not one command after a scan ever heard anything again.

The bug was in how "is there a packet?" was asked:

```
if load32(wpdma_rx_didx(1)) != prev {
```

DIDX is the hardware's write pointer and `prev` is our read pointer. Comparing
them is ambiguous: **a full ring and an empty ring both have them equal.** The
RX ring is eight descriptors. A scan delivers a burst of beacons and probe
responses far faster than a 1 ms polling loop retires them, so the write pointer
laps the read pointer exactly once -- and from that moment the ring reads as
permanently empty while being permanently full. The chip cannot write, we never
look, and nothing recovers it.

The descriptor's own DMADONE bit (DW1 bit 31, the one `wpdma_rx_recycle`
clears) has no such ambiguity: it says whether the chip wrote *this* descriptor.
A full ring is eight set bits, an empty one is none. `wpdma_rx_ready(rn, idx)`
asks that instead, and every consumer now uses it.

A second leak compounded it. `beg_evt_sync` resynchronised by assignment:

```
fn beg_evt_sync() { beg_evt_idx = load32(wpdma_rx_didx(1)) }
```

Stepping the read index over an unread descriptor without recycling it never
hands that slot back to the chip. Each stale event permanently cost a slot, and
eight of them killed the ring for good. It now drains -- recycling everything
already filled and stopping at the first descriptor the chip has not written.

Both are the same mistake in different clothes, and it is one this bring-up has
made before: **a scalar compared against a remembered scalar is not a state
test.** `DIDX != 0` was vacuous as an arrival test for the same reason, and
`didx` advancing was taken as proof a frame was transmitted when it only ever
meant the DMA engine read a descriptor. Per-descriptor ownership bits answer the
question the pointers cannot.

All the ring-1 consumers now share one read pointer (`beg_evt_idx`) rather than
each seeding its own from DIDX, since they are reading one ring.

## The first frame this tree put on the air

With the descriptor, the append, the DBDC band and the ring test all corrected,
the radio transmitted:

```
requesting the radio park on channel 1
the command ring took CH_PRIVILEGE
  event eid 00000010
    CH_PRIVILEGE granted
      bss index 0   token 1   status 0   channel 1
...
the data ring took the frame
  event eid 0000000f
    TX_DONE
      pid 1
      status (0 = acked) 3
      wlan index 1
      transmit attempts 30
```

Two things are settled by that. `CMD_ID_CH_PRIVILEGE` is answered -- the grant
echoes the token and the channel, so the radio is parked deliberately rather
than left wherever a scan ended. And `EVENT_ID_TX_DONE` names our own PID and
reports **30 transmit attempts**, which is the retry budget the descriptor asked
for. The frame was keyed up and sent thirty times.

Status 3 is `TX_RESULT_MPDU_ERROR` (`enum ENUM_TX_RESULT_CODE`): transmitted,
never acknowledged. That is a different failure from every previous one in this
chapter, all of which were "nothing left the chip".

`ucTxCount` is what makes the difference legible. Without it, "no reply" covers
both a radio that never keyed up and a radio that shouted thirty times into a
room with nobody in it, and those need opposite fixes.

### Choose the target by name, not by position

This run authenticated to the wrong access point. The scan table is ordered by
whichever network answered first, so index 0 is whatever happened to reply
soonest -- that run, a neighbour's. Thirty transmit attempts went to a household
that had not asked for them.

The scan listing now prints each entry's index, and the driving script selects
by SSID and refuses to transmit when the named network is not in the scan. The
SSID stays in the script, outside the repository, alongside the rest of the
household's details. Position is not identity.

## Ring memory cannot be cached, and the pointers cannot be invented

Two bugs of my own making sat under everything above, and both produced the
same symptom -- a ring that goes silent -- by different routes.

**The read index is CIDX + 1, not a variable.** `kal_pdma.c` reads
`Cell[RxCpuIdx + 1]`, clears its DMADONE and only then sets `RxCpuIdx` to that
index. CIDX *is* the read pointer: it means "the last descriptor the host gave
back", and the chip owns everything from CIDX+1 up to DIDX. Keeping a separate
software index alongside it lets the two drift, and a drifted index recycles
descriptors the chip has not filled. Each unearned recycle walks CIDX one step
closer to DIDX, and when they meet the chip has nowhere to write. The index is
now derived from CIDX everywhere, which makes the bug unrepresentable rather
than merely fixed. Free space is `(CIDX - DIDX) mod 8`, and zero means the chip
has been silenced.

**The rings cannot live in cached DRAM.** A WPDMA descriptor is 16 bytes, so
four share a 64-byte cache line, and `dc civac` *cleans* before it invalidates.
Cleaning any one descriptor writes our whole line back over the other three,
undoing DMADONE bits the chip has just set in DRAM or restoring ones it has
cleared. No ordering of maintenance fixes that: ownership flags cannot share a
cache line with software-written data. Linux does not do maintenance here
either -- it calls `dma_alloc_coherent`.

The board already had the equivalent. `mmu_arm64.kr` maps 0x42E00000-0x43000000
Device-nGnRE for the USB QMU descriptors and UFS took a second share; the WPDMA
rings, RX buffers, command buffer and TX frame buffer are the third, at
+0x10000 with the first 12 KiB left to their existing owners. Both ring
initialisers write every descriptor word explicitly, so nothing depended on the
zero-initialisation a static would have given.

The measured difference, same code otherwise:

```
cached:     events seen 4    SCAN_DONE 0    free descriptors 0
uncached:   events seen 11   SCAN_DONE 1    free descriptors 7
            events after the station record 50 (was 0)
            CH_PRIVILEGE granted, status 0, channel 3
```

This also accounts for the "RF variance" earlier in this chapter -- scans
finding six networks, then three, then one, and a station record drawing 17
events one boot and none the next. One cause, varying with how the descriptors
happened to fall across cache lines.

## Both rings carry answers

`fw auth` reported "0 packets" while `rx0 didx` had already advanced to 3. An
Authentication response is a received 802.11 frame, so it arrives on the DATA
ring; `EVENT_ID_TX_DONE` is an event, so it arrives on the event ring. Watching
one of the two rings an answer can arrive on is not watching for the answer.

With both watched, the picture is complete: seventy frames from the target BSSID
(data frames, FromDS, Protected -- the access point's ordinary downlink traffic)
alongside the TX_DONE for our own frame.

## Proving the radio transmits, before blaming the frame

Every scan up to this point was `fw scan passive` -- listen-only. Six networks
found and seventy frames received say a great deal about the receiver and
nothing whatever about the transmitter. The only transmission ever attempted was
the hand-built Authentication frame, which is the thing under suspicion.

An active scan settles it independently: the firmware builds and sends probe
requests through its own TX path, so a probe response can only arrive if a frame
actually went out.

```
PASSIVE (listen only)            beacons 6   probe responses 0
ACTIVE  (firmware transmits)     beacons 1   probe responses 9
```

**The radio transmits.** Calibration, power and the RF chain are all fine, and
the missing-NVRAM theory -- plausible, since the firmware reports
`ucEepromUsed = 0` and MIUI logs `glLoadNvram` -- is wrong. Whatever stops the
access point acknowledging our Authentication frame is in the frame or its
descriptor, not in the radio.

## A management frame is a command, not a data-ring packet

The Authentication frame was transmitted thirty times and never acknowledged,
through descriptor fields verified one by one against the vendor, both WTBL
indices, both rate settings and both port values. None of it mattered, because
the frame was on the wrong ring.

`nic_tx.c` says so in a comment:

```c
case COMMAND_TYPE_SECURITY_FRAME:
case COMMAND_TYPE_MANAGEMENT_FRAME:
        /* No TxD append field for management packet */
```

An MMPDU is queued as a `CMD_INFO`, not an `MSDU_INFO` on the data path:

```c
prCmdInfo->pucTxd   = prMsduInfo->aucTxDescBuffer;
prCmdInfo->u4TxdLen = NIC_TX_DESC_LONG_FORMAT_LENGTH;   /* 32 */
```

`kalDevWriteCmd` concatenates the descriptor and the frame and posts them on
`TX_RING_CMD_IDX_2` -- ring 15, the ring this tree already used for
`SET_BSS_INFO` -- with `SDLen0` covering the whole thing. So the layout is

```
[ HW_MAC_TX_DESC 32 ][ 802.11 frame ]
```

with no append, no MSDU token and no data ring at all.

**The port index was the clue, read correctly and concluded wrongly.** An MMPDU
is pinned to TC4, and TC4 is `{PORT_INDEX_MCU, MCU_Q0_INDEX, HIF_TX_CPU_INDEX}`
-- the MCU port *and* the CPU/command HIF queue. Setting the port to MCU while
posting on the data ring was half the lesson.

Everything that looked contradictory follows from it. The descriptor could
verify perfectly and still transmit nothing recognisable. `TX_DONE` could report
a transmitted frame with thirty attempts while the air stayed silent -- the MAC
accepted a data-ring packet whose append pointed at a frame the command path was
supposed to carry. A broadcast probe request could report `TX_RESULT_SUCCESS`
and draw no probe response. And changing the WTBL index, the rate and the port
could each change nothing at all.

### What it bought

```
TX_DONE   status (0 = acked) 0     transmit attempts 1
an AUTHENTICATION frame
  algorithm 0   sequence 2   status (0 = success) 0
```

Acknowledged on the first attempt rather than failing thirty times, and the
access point answered with an Open System Authentication response, sequence 2,
status success. The first two-way 802.11 exchange this tree has completed.

## Associated

```
authentication sent
  auth TX status (0 = acked) 0      auth transmit attempts 1
  auth response status (0 = success) 0
AUTHENTICATED -- associating immediately
association request sent
  assoc TX status (0 = acked) 0     assoc transmit attempts 1
  an ASSOCIATION RESPONSE
    capability 00001831   status (0 = success) 0   association id 0000c005
```

Association ID 5 (the top two bits of the AID field are always set). Scan,
authenticate, associate -- the whole 802.11 join, on the handset's own radio.

Three things had to be right, and two of them were faults in the host rather
than in the radio.

### The frame control comparison threw the answer away

```
uint64 fc = load8(b + 68) | (load8(b + 69) << 8)
if fc == 0x10 { ... an ASSOCIATION RESPONSE ... }
```

Only the LOW byte of the frame control holds protocol version, type and
subtype. The high byte is per-transmission flags -- Retry, Power Management,
More Data, Protected. A retransmitted Association Response is **0x0810**, not
0x10, so an exact sixteen-bit compare silently discarded every retry.

The access point had been answering all along. The evidence was sitting in a
diagnostic line added for something else: `frame control 00000810`. Seven
comparison sites had the same bug -- authentication, deauthentication,
disassociation, beacons and probe responses included.

### Authentication and association cannot be separate commands

They were two `kc.sh` invocations, and each opens its own console connection.
Tens of seconds passed between the two frames; no access point holds an
authenticated-but-unassociated station that long. It said so precisely --
deauthentication reason 6, "Class 2 frame received from nonauthenticated STA"
-- and the message was about the test harness, not the code. `saaFsmSteps` runs
SEND_AUTH1 -> WAIT_AUTH2 -> SEND_ASSOC1 back to back on a 524 ms timer, and
`fw join` now does the same inside one command.

### The vendor's state-2 update breaks this firmware

`saa_fsm.c` moves the station record to STA_STATE_2 between the two frames:

```c
/* Update Station Record - Class 2 Flag */
if (prStaRec->ucStaState == STA_STATE_1)
        cnmStaRecChangeState(prAdapter, prStaRec, STA_STATE_2);
rStatus = assocSendReAssocReqFrame(prAdapter, prStaRec);
```

Doing the same here fails, measured both ways on the same harness one flash
apart:

```
without the state-2 update:  ASSOCIATION RESPONSE, status 0, association id 5
with it:                     disassociation reason 7, then deauth reason 6
```

Every `UPDATE_STA_RECORD` makes this firmware transmit frames of its own --
bisected by adding one setup command at a time and listening after each with
nothing sent from the host -- and reason 7 is "Class 3 frame received from
nonassociated STA". Sending one mid-exchange puts data frames on the air
exactly while the access point is deciding whether to admit us. Why the vendor
gets away with it is not known; this is a deviation recorded, not a fix
understood.

### A build failure that was not a build failure

The A/B above was nearly reported backwards. The harness ran

```
timeout 900 ./tools/begonia-cycle.sh 2>&1 | tail -2 && joinseq.sh
```

and a pipeline's exit status is `tail`'s, not the script's. A compile error
scrolled past, the flash never happened, and a whole test ran against the
previous image -- crediting a change that was not in the binary. Every stage
now fails loudly instead.

## The four-way handshake: the access point verified our MIC

```
associated -- watching for EAPOL-Key M1
  EAPOL-Key, key info 0000008a
    this is MESSAGE 1
deriving the pairwise master key
PTK derived
message 2 posted as an 802.11 DATA frame on the COMMAND ring
  message 2 TX status (0 = acked) 0     transmit attempts 1
  EAPOL-Key, key info 000013ca
    this is MESSAGE 3 -- the access point accepted our MIC
```

Message 3's key info is 0x13CA: descriptor version 2, Pairwise, Install, Key
ACK, Key MIC, Secure, Encrypted Key Data. An access point sends it only after
the MIC on message 2 verifies, so one frame validates the whole chain --
`pbkdf2_hmac_sha1` deriving the PMK from passphrase and SSID, `wpa2_ptk`'s
PRF-384 deriving the PTK, and `wpa2_eapol_mic`'s HMAC-SHA1 over the EAPOL frame
with the MIC field zeroed. All of it this tree's own code, checked by something
with no reason to be generous.

### EAPOL goes on the command ring, as an 802.11 data frame

Four combinations were tried against the same access point, one variable at a
time, because reading the vendor had already produced a confident wrong answer
for management frames:

```
Ethernet II          command ring   no TX_DONE at all -- dropped before TX
Ethernet II          data ring      no TX_DONE at all -- dropped before TX
802.11 + LLC/SNAP    data ring      transmitted x30, never acknowledged
802.11 + LLC/SNAP    command ring   acknowledged first attempt, MESSAGE 3
```

`nic_txd_v1_compose_security_frame` builds an Ethernet II frame with
`HEADER_FORMAT_NON_802_11`, and that form is dropped before transmission here on
either ring. What works is what already worked for authentication and
association: the command ring's `[TXD][frame]` layout carrying a real 802.11
header -- `fc 0x0801` (data, ToDS), addr1 BSSID, addr2 source, addr3
destination -- followed by LLC/SNAP `AA-AA-03-00-00-00` and EtherType 0x888E.
The ether-type offset is `(PSE 4 + header 24 + LLC 8) >> 1 = 18`.

**The data ring has still never delivered a frame anything received.** The
authentication frame failed on it for hours, a broadcast probe posted there drew
no reply while reporting success, and message 2 transmitted thirty times
unacknowledged. Every frame this tree has successfully put on the air went out
on the command ring.

### Two faults found on the way

`WIFI_SSIDBUF + 64` on a 40-byte buffer. The supplicant address for the PTK was
written 24 bytes past the end of an unrelated static, so the key was derived
over whatever followed it and that neighbour was corrupted besides. A wrong SPA
yields a perfectly well-formed message 2 whose MIC can never verify, and the
access point's only response is to retry message 1 -- saying nothing about why.
Zero-filled memory would likely have hidden it; the handset did not.

A non-exclusive dispatch sent message 2 twice, in two different forms, in the
same run. The resulting TX_DONE could not be attributed to either, which is the
one thing a comparison exists to do.

## The four-way handshake completes

```
  EAPOL-Key, key info 0000008a
    this is MESSAGE 1
deriving the pairwise master key
PTK derived
MESSAGE 2 sent -- waiting for message 3
  EAPOL-Key, key info 000013ca
    this is MESSAGE 3 -- the access point accepted our MIC
  message 2 TX status (0 = acked) 0     transmit attempts 1
MESSAGE 4 sent -- the handshake is complete
PAIRWISE KEY INSTALLED
frames received after the handshake 0
```

Scan, authenticate, associate, four-way handshake, pairwise key installed, and
no deauthentication afterwards.

Two details that produce a link which looks correct and carries nothing:

**Message 4 echoes message 3's replay counter, not message 1's.** The access
point increments it for message 3; a message 4 carrying the older value is
discarded as a replay, and the handshake stalls with no error anywhere.

**The temporal key is the PTK's bytes 32..47.** KCK is 0..15 and KEK is 16..31.
Installing the wrong sixteen gives a station that associates, completes the
handshake and then decrypts nothing -- a key fault wearing a driver fault's
clothes. `struct CMD_802_11_KEY` is 64 bytes with `CIPHER_SUITE_CCMP` = 4, key
id 0, length 16, matching MIUI's own "cipher=4, keyid=0, keylen=16".

### What is NOT yet proven

`frames received after the handshake 0`. Nothing has been carried over this
link. The group key arrives encrypted in message 3's key data and has not been
unwrapped or installed, so broadcast traffic cannot be decrypted; and with no
address configured, nothing is sending unicast. The handshake completing is not
the same as the link working, and only traffic will show that.

## Both keys installed

```
    this is MESSAGE 3 -- the access point accepted our MIC
      wrapped key data bytes 56
MESSAGE 4 sent -- the handshake is complete
PAIRWISE KEY INSTALLED
key data unwrapped
  group key id 1
GROUP KEY INSTALLED
```

The group key rides in message 3's key data, wrapped with the KEK -- the PTK's
bytes 16..31 -- under RFC 3394. `aes_key_unwrap` returns 1 only when the
integrity check passes, so **the unwrap succeeding is an independent
confirmation of the PTK**, by a different mechanism than the MIC: the MIC
proves the KCK, the unwrap proves the KEK, and both come out of the same
derivation. The key id is 1, which is what MIUI logs on a real join
("keyid=1" for the group key, "keyid=0" for the pairwise one).

Inside the unwrapped data is a GTK key data element -- `0xDD`, length, OUI
00-0F-AC, data type 1, a byte whose low two bits are the key id, a reserved
byte, then the key. The parser walks the element list rather than assuming a
fixed offset, since an access point may include others.

### Reception stops when the keys go in

`frames received after the handshake 0`. Before the handshake this link
delivered sixty to eighty group-addressed data frames in the same window; with
both keys installed it delivers none. Frames that fail decryption are dropped
in hardware, so silence here is consistent with the group key being installed
against the wrong WTBL entry -- `ucWlanIndex` 0, the BMC index this tree gave
BSS_ACTIVATE_CTRL, where MIUI's own join used 4.

That is a hypothesis, not a finding. What is established is that the handshake
completes, both keys are accepted by the firmware, and no traffic has yet been
carried.

## The stray frames were our own TX ring

For most of this bring-up, `CMD_ID_UPDATE_STA_RECORD` appeared to make the
firmware transmit frames of its own: the access point answered with
deauthentication reason 6 and disassociation reason 7, and it did so even in a
listen-only window with nothing sent from the host and with a never-used MAC
address. It failed roughly half of all joins, and three in a row at worst.

The firmware was not transmitting anything. **We were.**

```
store32(wpdma_tx_cidx(rn), 0)
```

A TX ring is empty when **CIDX equals DIDX**, not when CIDX is zero -- the chip
consumes from DIDX up to CIDX. Writing 0 while DIDX sat anywhere else declared
the whole wrap-around span queued, and the eight descriptors zeroed a few lines
above were transmitted as frames.

They only went out once the chip *could* transmit to the peer, which is the
moment `UPDATE_STA_RECORD` gives it a valid WTBL entry -- which is exactly why
bisecting blamed that command.

It also accounts for the two reason codes, which had looked like two different
firmware behaviours. A zeroed descriptor has type and subtype **zero**: on the
air that is an Association Request, Class 2, reason 6. What follows reads as
data, Class 3, reason 7. Nothing was being sent deliberately; garbage was being
flushed.

`WPDMA_RST_PTR` does not clear DIDX -- this file already said so, in a comment
written when a *receive* ring hit the same trap. The transmit initialiser
assumed zero anyway.

```
bisect, before the fix:   after the station record: deauths 8
bisect, after  the fix:   after the station record: deauths 0
```

and the join now completes on the first attempt, through the four-way
handshake, with both keys installed and a frame received afterwards where
there had been none.

## The link carries traffic

```
apex > fw dhcp 3
hif (1 = brought up, 2 = already) 2
DHCP DISCOVER bytes 309
DISCOVER sent -- waiting for an OFFER
  DISCOVER TX status (0 = acked) 0
  DISCOVER transmit attempts 1
  ring0 ethertype 00000800
    UDP source port 67
    A DHCP REPLY -- the link carries traffic
    offered address c0.a8.02.0a
```

192.168.2.10, offered by the access point's own DHCP server to a handset
running nothing but this tree. That is the whole chain end to end: a frame
composed here, encrypted by the hardware with a key derived here from the
passphrase, decrypted by the access point, routed to a server, and the answer
carried back and decrypted for us.

### Why waiting proved nothing, and asking did

Every earlier attempt to show the link worked watched for traffic to arrive.
None ever did, and the reason is not a bug: a station with no address is a
station nothing has any reason to address. The receive counters were reading a
network with nothing to say to us. A DHCP DISCOVER is the standard way for an
addressless station to make a network answer, and it converts a silence that
means nothing into a reply that means everything.

The DISCOVER also reports its own `TX_DONE`, which separates "the access point
never got it" from "it got it and did not answer" -- the distinction that took
hours to establish for the authentication frame.

### The bug was in the test, not the radio

The first DISCOVER was acknowledged by the access point on its **first
attempt** and drew no reply at all. The frame reached the air, the access point
received it and acknowledged it, and nothing came back.

The fault was one bit in the DHCP header, and it was mine:

```
store8(vd + 10, 0x80)      // broadcast flag
```

The broadcast flag asks the server to send its reply as a **broadcast**. A
broadcast from an access point to an associated station is encrypted with the
**group** key -- the one link in this chain that had never been demonstrated.
The reply was almost certainly being sent every time, on the single path that
could not be decoded, so a test written to prove the link worked had routed its
own answer into the one place it could not be seen.

Clearing the flag asks for a unicast reply, which comes back under the pairwise
key, whose correctness three independent measurements had already established.
It arrived immediately, and again on a second run:

```
offered address c0.a8.02.0a
offered address c0.a8.02.0c
```

The general shape of this is the same one that has caught this work repeatedly:
almost every wrong turn came from an instrument that was not measuring what it
was assumed to measure. This one had the test transmitting fine and *asking to
be answered on a broken channel*.

### What the hardware does to a received frame

The reply's EtherType sat at offset **+98** in the receive buffer -- 68 bytes of
receive descriptor, 24 of 802.11 header, 6 of LLC/SNAP -- which is exactly where
it sits in an unencrypted frame. So the hardware **strips the CCMP header**
before delivering: no eight-byte shift to account for, and the offsets worked
out for EAPOL before any key existed hold unchanged afterwards.

### What this does not show

The group key path remains undemonstrated. Nothing here decrypted a broadcast,
and `ucBMCWlanIndex` is still a number chosen because MIUI's log put the group
key nowhere near WTBL entry 0, not because anything measured it.

The vendor driver also re-sends `CMD_SET_BSS_INFO` on the join-success path,
with `ucConnectionState = MEDIA_STATE_CONNECTED`:

```
aisChangeMediaState(prAisBssInfo, MEDIA_STATE_CONNECTED);
... aisUpdateBssInfoForJOIN(...) -> nicUpdateBss(prAdapter, ucBssIndex);
```

This tree never sends that second command, and the link carries traffic anyway.
It was, while the broadcast-flag bug was still hidden, the leading explanation
for the silence -- a good example of a plausible cause found by reading rather
than by measuring, which the measurement then did not need.

## The stack runs on the radio

```
apex > net if wifi
carrier: wifi
apex > net ping 192.168.2.2
REPLY
  sequence 1
  payload bytes 40
  ticks 7
```

Seventy milliseconds, and every layer in it is this tree's: ARP resolved the
peer over the air, IP built the datagram, ICMP matched the echo reply against
the request it sent. Not one line of net/arp.kr, net/ip.kr or net/icmp.kr knows
that a radio is underneath -- they were written against a PCI card and moved to
a USB cable without changing, and they have now moved again.

The last frame transmitted in that run was an ARP REPLY:

```
08 41 ... xx xx xx xx xx xx  02 00 00 00 00 17  xx xx xx xx xx xx
aa aa 03 00 00 00  08 06  00 01 08 00 06 04 00 02   <- op 2, a reply
```

so the handset is not only reachable, it answers -- which is the difference
between a machine that can start a conversation and one that exists on a
network.

## The radio as a network carrier

`fw dhcp` proved the link carries traffic, and it proved it with an IP datagram
composed by hand inside a `fw` command -- the 802.11 header, the LLC/SNAP
header, the IPv4 header and the UDP header all written byte by byte next to the
DHCP options. That is the right way to prove a radio and the wrong way to own
one. This tree already has ARP, IP, ICMP, UDP, TCP, DNS and HTTP, all written
against the four names in `net/link.kr` and none of them containing a single
line that knows what is underneath. What was missing was not a protocol. It was
a carrier.

`boards/begonia/link_wifi.kr` is that carrier, and it is almost entirely one
translation. The stack hands down and expects back ETHERNET frames; an
infrastructure station puts a three-address 802.11 header on the air with an
LLC/SNAP header carrying the EtherType.

```
transmit (ToDS)          receive (FromDS)
  addr1 = BSSID            addr1 = DA      us, or a group address
  addr2 = us               addr2 = BSSID
  addr3 = DA               addr3 = SA      the original sender
```

The ethernet source on receive is **addr3 and not addr2**. Reading addr2 gives
every frame the access point's own address as its sender, which makes ARP learn
one entry for the entire network and quietly breaks everything above it.

### Two carriers, and a rule that does not reach them

`net/link.kr` says the backend is chosen at import time and that NOTHING IS
DISPATCHED AT RUNTIME, and gives its reason: a function pointer would let a
kernel that forgot to select a backend link and then fail on its first frame,
where a missing definition is a link error -- the failure that happens before
the machine is in front of anyone.

That reason does not reach a handset. Both carriers are compiled in and both are
fully defined, so there is no forgotten backend for a link error to catch. There
is a choice between two present things, which is a different question, and it
belongs to whoever is holding the phone: the cable is how this thing is
debugged, the radio is how it is used. `link_begonia.kr` makes the choice with
an integer and a visible branch, and no function pointers.

One carrier at a time, and that is a limitation rather than a design: the stack
has one address, one gateway and one ARP cache, so switching carriers switches
the machine's identity with it. Multi-homing is a larger change to `net/`.

### Where a received frame is, asked rather than computed

Every reader in this tree used a hardcoded 68, and one of them printed this:

```
  ring0 fc 00000000
    ethertype 0000888e
```

Both of those cannot be true of one buffer: a data frame's first frame-control
byte is 0x08, so if the header began at +68 that print would say so.

The first version of this file replaced the constant with arithmetic, walking
the status groups the way `nic_rxd_v1_fill_rfb` does -- descriptor 16, plus
groups 4, 1, 2 and 3, plus the two-byte `HEADER_OFFSET`. That is what the vendor
driver does and it gave 82 where the frame turned out to be at 86. Trading a
wrong constant for wrong arithmetic is not progress.

THE HARDWARE ALREADY KNOWS. DW0's `u2PktTYpe` carries `ETH_TYPE_OFFSET` in
BITS(0,6): the offset of the EtherType field, in words, from the start of the
buffer. For the frame above it read 49 -- which is 98, which is exactly where
the EtherType was. Everything else follows from that one field and the two bits
beside it:

```
translated frame   byte count 128, EtherType at 98
                   -> payload 128 - 100 = 28, an ARP packet exactly
                   -> the 802.3 header is the twelve bytes before it
802.11 frame       EtherType at 98, header length 26
                   -> the 802.11 header starts at 98 - 6 - 26 = 66
```

66 is also what the contradictory print above resolves to: at H=66 the byte at
+68 is the DURATION field's low half, which is normally zero. The old constant
was wrong about every field in the header and right about the EtherType, because
`68 + 24` and `66 + 26` are the same number. It had been reading the hardware's
own answer by coincidence for months.

### The hardware writes the ethernet header itself

`HEADER_TRAN`, BIT(7) of `ucHeaderLen`, is set on ordinary data frames: there is
no 802.11 header in the buffer at all -- the frame control lives in status group
4 -- and what is there is already an ethernet frame. A reader that tests the
first byte for an 802.11 data type rejects every one of them, which is what the
first version of this file did:

```
  descriptors seen on ring 0 6
  received, not data frames  6
  frames delivered upward    0
```

When the bit is clear the 802.11 header is present and its length is in the same
byte, BITS(0,5). It is 26 for a QoS data frame and 24 for a plain one, so it has
to be read; this access point sends QoS frames.

The hardware STRIPS the CCMP header before delivery, so a decrypted frame has
the same shape as an unencrypted one and there is no eight-byte shift here.

### A full event ring stops the data ring

Ring 1 carries events from the firmware and has eight descriptors. A ring nobody
returns descriptors to stops the firmware delivering -- and it stops it
delivering on RING 0 TOO, which is how a receive path with nothing wrong in it
reads as a dead link:

```
  frames transmitted          6
  descriptors seen on ring 0  0
```

What filled it was this file's own doing. `mgmt_build` sets `TXS_TO_MCU`, because
for a management frame the TX_DONE event IS the diagnostic -- it is how this tree
learned that the access point had acknowledged an authentication. `nic_txd_v1`
sets that bit only `if (prMsduInfo->pfTxDoneHandler)`, and bulk traffic has no
handler. Asking the MCU to report every packet puts an event on an eight-entry
ring per frame.

Finding it took three facts and no guessing. `net rx` saw nothing across twenty
seconds while the desktop was pinging the handset. `net txdump` showed a
byte-perfect ARP request. And the desktop's own neighbour table had

```
192.168.2.99 dev wlp15s0 lladdr 02:00:00:00:00:17 STALE
```

so the request had arrived and been answered, and only the answer was missing.
The one difference between the loop that worked -- the hand-built `fw dhcp` --
and the one that did not was that the working one polled ring 1 as well.

## An address, a name, and a document -- over the air

```
apex > net if wifi
apex > net dhcp
DISCOVER ...
LEASED
  address  192.168.2.17
  mask     255.255.255.0
  router   192.168.2.1
  server   192.168.2.1
  resolver 192.168.2.5
  lease seconds 86400
apex > net ping 192.168.2.1
REPLY
  sequence 1
  ticks 1
apex > net resolve kernrift.org
asking 192.168.2.5
answer  104.21.49.197
apex > net get 192.168.2.1 80 /
status 200
header bytes 460
body bytes 184419
body fnv1a 85ffd46a2fbed282
```

A lease taken by this tree's own DHCP client, a name resolved by this tree's
own resolver through the server that lease named, and 184 kilobytes carried
over a TCP connection this tree opened -- all of it on a radio this tree
brought up from a powered-off chip, with a key it derived from a passphrase.

The receive counters for that run are the part worth keeping:

```
  frames transmitted            146
  frames refused by the radio     0
  descriptors seen on ring 0    150
  frames delivered upward       150
  received, not data frames       0
  received, no LLC/SNAP header    0
  received, longer than buffer    0
  received, shorter than header   0
  frames of an unrecognised ethertype 0
  IP datagrams accepted         141
  IP datagrams refused            0
```

Every frame the hardware delivered was understood, and every datagram the
stack was handed was accepted. Nothing was dropped anywhere in the path.

### What is still wrong

THE JOIN IS UNRELIABLE, and it is unrelated to everything above. The
authentication succeeds every time; the association is torn down perhaps half
the time with `DISASSOCIATED, reason 7` -- a Class 3 frame from a station the
access point does not consider associated -- followed by deauthentications.
The run that produced the output above needed one attempt; the run before it
failed three in a row.

This is the stray-frame problem `fw join` already documents, and the TX-ring
CIDX fix reduced it without removing it. The harness retries, which is a harness
working around a defect rather than a defect fixed, and it should be read that
way.

Counted rather than estimated: `joinreps.sh` cold-boots once, runs the preamble
once, and then attempts eight fresh joins with the radio re-parked between them.

```
                              attempts
before  associated            1 . 3 4 5 6 . .     5/8
after   associated            1 2 3 4 5 . 7 .     6/8
```

TWO FAILURE MODES, not one, and only the first is the defect:

  * `DISASSOCIATED, reason 7` right after an ACKNOWLEDGED Association Request.
    The station record is at STA_STATE_1 throughout, so the firmware has no
    business sending a Class 3 frame, and yet the access point says it received
    one. One or two attempts in eight.
  * `no authentication response`, always at the END of a run -- the access point
    stops answering even the authentication. This is cumulative and appears only
    after six or seven joins in a row, so it is an artifact of the repeated-join
    test rather than of a session: nothing releases the channel privilege each
    attempt takes, and nothing tears down the station record.

### A null result, kept

The "after" row above is with a DEAUTHENTICATION sent to the access point before
the authentication. The reasoning was that this station keeps one address across
every attempt and every reboot, so a join abandoned partway leaves the far end
holding a state machine for that address that nothing has told to let go; a
supplicant does not leave that to chance, and `saa_fsm.c` sends exactly this
when it abandons a join.

5/8 to 6/8 is not a result. It is one attempt at n=8 and the difference is
noise. The frame is kept because it is what the protocol specifies a station
leaving an access point should send, NOT because it fixed anything -- and this
paragraph exists so that nobody later reads it as a fix and stops looking.

## A second access point, and a default that only worked when overridden

```
apex > fw join 0
joining <redacted>  Test
...
    this is MESSAGE 3 -- the access point accepted our MIC
MESSAGE 4 sent -- the handshake is complete
PAIRWISE KEY INSTALLED
key data unwrapped
  first element type 00000030
  first element length 20
  group key id 1
  group key element length 22
GROUP KEY INSTALLED
apex > net dhcp
messages sent (2 = nothing lost) 2
LEASED
  address  10.188.98.25
apex > net resolve kernrift.org
answer  104.21.49.197
```

An Android hotspot, WPA2-Personal without protected management frames, joined
by the same preamble as the home router: a lease, a resolved name, and an HTTP
response from the internet through the phone's uplink. Nothing in the join was
changed for it. That is the result worth having -- the handshake is not tuned
to one access point.

### `wpa_eapol_ring` defaulted to the mode that never joins

Four ways to carry message 2 exist, and only mode 3 -- an 802.11 data frame on
the command ring -- has ever produced a message 3. The default was **0**, which
has never got past message 2, and every successful join overrode it with
`fw eapolring 3`. A session on 2026-09-13 ran the preamble without the override
against this hotspot. Message 2 was acknowledged and the access point
retransmitted message 1: exactly the symptom of a bad MIC. The PMK, the PRF,
the nonce ordering and the MIC truncation were audited and were all correct.
The TX descriptor was patched as well, including a data subtype of 8 (QoS)
over a 24-byte header, which leaves no room for the QoS Control field those
two bytes of LLC would then be read as. None of that was the fault. The same
build, with mode 3 selected, completed the handshake on the first attempt.

Mode 0 re-selected by hand, on the new default's build, reproduces it exactly:

```
message 2 posted on the DATA ring
MESSAGE 2 sent -- waiting for message 3
  DISASSOCIATED, reason 15
no message 3
```

Reason 15 is "4-way handshake timeout". The default is now 3, and a default
that only works when overridden is recorded as the trap it was.

### The group key was on the console

The join printed the first forty bytes of the unwrapped key data -- which
contain the group key -- and then the group key again on its own line. Every
join wrote a live network key onto the USB console, and from there into the
host's session log, which keeps everything. The element walk those dumps were
added to check now finds the key on two access points. The type and length of
the first element say whether the walk is reading the right bytes, and the key
itself is no longer printed anywhere.

### One DISCOVER was one chance

The first `net dhcp` after one clean join failed with E278, and the next two
on the same link leased at once. `dhcp_acquire` sent one DISCOVER and one
REQUEST and gave up if either was lost, and on a radio frames get lost. Both
are now retransmitted twice, the wait doubling each time (RFC 2131 4.1, without
the randomisation). `net dhcp` prints how many messages the lease took, so a
retransmission on the handset is counted, not inferred from how long it took.
Seven leases in a row after the change took 2 each. The gate proves the
retransmission against QEMU's own DHCP server by swallowing chosen messages;
see `tests/dhcptest.kr`.

## Where a fetch's time went

A 1 MiB download over the hotspot, measured with counters on the phone rather than
from the host. The console reader captures for a fixed window whatever the phone is
doing, so an early figure of "25 KB/s" measured the capture window, not the link.
`net get` now reports its own ticks, and `link_wifi.kr` accumulates counter time
per frame in each direction:

```
radio us per frame received 254
radio us per frame sent     1024      <- before
radio ms sending, total     817       of a 5.06 s fetch
```

**Every data frame waited for the chip.** `cmd_post` waits until the chip takes the
descriptor, because there is one command buffer and the next post overwrites it. That
wait checks once and then sleeps a millisecond, and every TCP acknowledgement paid it.
Data frames now go through `cmd_post_async`. Each ring-15 descriptor owns a 2 KiB slot
in a pool at `WPDMA_DMA_BASE + 0xC000`, the frame is composed in the slot the post will
use, and the only wait left is for room when all eight are in flight. It never happened
across the measured fetches (`sends that found the TX ring full, this boot 0`). The
synchronous `cmd_post` gained the matching room check: behind queued data frames,
advancing CIDX onto DIDX would declare a full ring empty.

```
radio us per frame sent     23        <- after
```

The rest of the gap was TCP dropping reordered segments; see NETWORK.md, "Reassembly".
Measured and ruled out along the way: the receive ring (peak occupancy 1, never full),
the window size (a 16 KB window lost nothing and ran slower), and ring 1 (the 1353
"events" drained during two fetches were the hotspot's beacons, SSID `Test`, every
100 ms).

## The join is no longer unreliable -- measured, not assumed

"What is still wrong" above said the join was unreliable: 5/8 and 6/8
associations from `joinreps.sh`, with every handshake in those runs failing at
message 3. Re-measured on 2026-09-14, on build `9fe30dc`, same router, same
shape: one preamble, then fresh joins with `fw chan` between them.

```
joins 1-8    GROUP KEY INSTALLED x8
DHCP         LEASED, 2 messages; 1 MiB fetched at 758 KB/s, checksum equal
joins 9-16   GROUP KEY INSTALLED x8
DHCP         LEASED
```

**Sixteen of sixteen full four-way handshakes.** The old runs counted
associations only, because their handshakes ran the EAPOL path that never
reaches message 3. The default is now the path that does. The sixteen joins
also came straight after nine failed attempts at a network with a different
passphrase (a scan index that moved between boots, the operator's mistake), and
the cumulative "no authentication response" failure the old runs showed after
six or seven joins did not appear.

What changed, and what cannot be separated by one measurement: the EAPOL path
default, the TX descriptors composed per slot instead of in a shared buffer
that was overwritten before the chip read it, and the room check that stops a
synchronous command declaring a full ring empty. A frame composed into a
buffer the next post overwrites is exactly the kind of fault that produces a
garbage frame on the air some of the time, which is how "unreliable" read. It
is a hypothesis for why the failure went away, not a finding; the measurement is
the finding.

**A scan index is not an identity.** It moved from 3 to 4 between two boots, and
nine joins went to a neighbour's network before the SSID in `joining ...` was
read. The preamble script now matches on SSID. A command that takes an index
should still print what it resolved, and `fw join` does.

## From 1 MB/s to 4 MB/s on the LAN

The LAN baseline was 1.07 MB/s: a 1 MiB file served by the desktop at
192.168.2.2, fetched over the Vodafone router. On 2026-09-14/15 it went to
3.4-4.2 MB/s, with the transfer and the close timed separately. Each step was
measured on the handset, one variable at a time.

### Rates the station record allowed

With the descriptor's fixed rate off (`fw rate 0`), the firmware's rate
controller picks from the station record's `u2DesiredNonHTRateSet`. That was
`0x0FFF`: bits 4 and 5 are PBCC 22/33 Mbps, which nobody implements, and the
48 and 54 Mbps bits 12-13 were missing. The record now carries
`RATE_SET_ERP` (`0x3FCF`) intersected with the access point's Supported and
Extended Supported Rates, the basic set is the access point's own, and
`ucDesiredPhyTypeSet` is `0x03` (HR/DSSS | ERP). Auto rate then ran at
2.7-3.1 MB/s, or at about 1 MB/s whenever a fetch ended with a retransmission.

### The heap was a bump allocator

A dozen fetches in, `mem` read "heap used 14680064" of 14680064. The next fetch
got 45 KB/s with a wrong checksum, and `net dhcp` failed with E281 because it
could not allocate 548 bytes. `tcp_emit` allocates per segment and frees, and
`dealloc` did nothing. `begonia_heap.kr` is now `core/heap_core.kr`'s free list
(first fit, deferred coalescing), and `mem` reports bytes in use and refusals.
Usage stays at 9442960 bytes across fetches.

### The slow fetches were the close, not the transfer

Every slow fetch had exactly one retransmission: our FIN (flags `0x11`), after
the 600 ms timer. `fw txs 1` asks the chip for a TX_DONE on each frame without
TCP payload and keeps the last eight reports (flags, 802.11 sequence number,
status, attempts) plus the first 60 bytes of the last four frames:

```
report (flags|SN|status|tries)   1101c20002   the FIN, acknowledged on the air
report (flags|SN|status|tries)   1101c40001   its retransmission, also acknowledged
frame xxxxxxxxxxxx...5011...     byte-identical TCP, valid IP and TCP checksums
```

Every FIN was acknowledged by the access point, with a distinct sequence number,
so 802.11 duplicate detection is not the cause. The desktop's socket (`ss`) went
FIN-WAIT-1 -> FIN-WAIT-2 and sat there until the retransmission arrived, and no
TCP drop or checksum counter moved (`nstat`). Fetches from the router's own web
server never needed one (0 of 10), while the desktop's needed one in 8 of 10.
Turning off the desktop's WiFi power save changed nothing (6 of 10). So the FIN
is lost between the access point and the desktop, over its 5 GHz leg. That hop
is not ours, and the loss costs only the close. `net get` now also prints
`ticks before the close` and `kilobytes per second before the close`, and every
figure below uses them.

### 802.11n

The access point is HT, and the station never said it was, so it was sent
802.11g rates: 3.0-3.2 MB/s steady, about the 54 Mbps ceiling. `fw ht [0|1]`
(on by default) makes a join ask for HT when the scan saw the access point's HT
Capabilities, following gen4m:

* **Association request:** HT Capabilities (45) as `rlmFillHtCapIE` builds it
  for one stream at 20 MHz on 2.4 GHz (`Sta2gBw`): Capability Info `0x013D`,
  A-MPDU parameters `0x03`, MCS 0-7. Then WMM Information, QoS Info 0.
* **Station record:** phy type `0x13` (BGN), `ucIsQoS`, the access point's MCS
  set, HT Capability Info and A-MPDU parameters, `ucTxAmpdu`/`ucRxAmpdu` 1,
  Block Ack windows 64.
* **BSS info:** `ucIsQBSS`, `ucNonHTBasicPhyType` ERP, phy type `0x13`, the
  HT Operation fields with the secondary-channel and width bits cleared,
  protection, Greenfield and RIFS modes from them, one stream each way.

The first join asked for it and got it: association status 0, `GROUP KEY
INSTALLED`. Throughput got **worse**, 553-3200 KB/s. The counters said why:
516 segments arrived past a hole, and the holes filled within two ticks. That
is reordering, not loss. The radio now receives aggregates, and a subframe
retried after the frames behind it reaches TCP out of order.

### Receive reordering, and the descriptor is 20 bytes

`core/rxreorder.kr` puts frames back in 802.11 sequence order per TID before
the stack sees them. It follows the vendor's reorder buffer and mac80211's:

* the frame at the head goes straight through;
* frames inside a 64-slot window wait for the hole;
* frames behind the head are dropped as duplicates;
* frames beyond the window move it;
* a hole is given up on after 200 ms (`QM_RX_BA_ENTRY_MISS_TIMEOUT_MS`).

`rrtest` checks it under QEMU with 207 cases whose frame bytes name their
sequence number. `fw reorder [0|1] [ticks]` switches it and sets the timeout.

**A-MSDU pieces share a sequence number.** The descriptor's payload format
(byte 7, bits 0-1: 0 whole, 3 first, 2 middle, 1 last) says which piece a frame
is. A slot holds a chain of heap-allocated pieces, and the head moves past a
sequence number only once its last piece is in. A first piece that turns out to
be a duplicate takes the rest of its copy with it, as
`qmProcessPktWithReordering` does. A review caught the first version dropping
pieces 2..n of every A-MSDU as duplicates. The state is an instance (`rr_new`),
so `rrtest` on the handset runs on its own and leaves the radio's windows alone.

Mutation-tested in three rounds. The first version survived 3 of 16 mutations:
two were missing cases (a frame exactly one window ahead, and a reset that must
forget held frames), and one was equivalent. After the A-MSDU rewrite, 8 of 25
survived, all in duplicate handling, where one check masked another. Six got
cases that separate the checks. The other two were redundant code and were
removed: a duplicate mark behind the head, where every piece is dropped anyway,
and a retry loop in `rr_take_head` that `rr_pop`'s loop already provides. The
remaining equivalent mutant drops the 12-bit mask when the head passes a
directly delivered frame. Every reader of the head masks it again, and the one
unmasked comparison (against a window move's target) cannot match on its first
step, because a move needs a distance of at least 64.

The first flash reordered nothing: every frame was "unicast with no sequence to
use". gen4m's `rxd_size` for its CONNAC chips is 16, so status group 4 (frame
control, TA, sequence control, QoS control) was read at +16. `net rx` now dumps
the first 112 bytes of each descriptor, and on this handset group 4 is at
**+20**:

```
+10 00000000 8842 xxxxxxxxxxxx f000 0700
    DW4      FC   TA           SN 15 QoS
```

That is `HW_MAC_RX_DESC`'s fifth word. It is also the 4 bytes between the old
group walk (82) and the frame (86), a gap `net rx` has shown since receive
first worked. Block Ack Requests never reach ring 0 (`ring-0 frames not
delivered 0` across fetches), so the firmware consumes them and the timeout is
the only way past a hole.

With reordering, loss-free fetches reached 3.4-3.9 MB/s. Fetches with a real
loss collapsed to 0.4-0.9 MB/s.

### The losses need a large window

```
1 MiB fetch, HT + reordering        KB/s before the close | TCP holes filled late
net win 16384                       2625-3011 | 0
net win 32768                       2844-3792 | 0
net win 65536                       3531-3938 | 0
net win 262144                       640-2438 | 1-3
```

64 K already fills a whole Block Ack window, so the losses are not the 8-slot
RX ring (its peak occupancy stayed at 3-4 of 7). They come from the access
point's queue for the slower 2.4 GHz leg overflowing as the server's window
opens. TCP now negotiates SACK (NETWORK.md) so the server resends only the
holes. On a 2 MiB file:

```
2 MiB fetch                 64 K window        1 MiB window (the radio's default)
802.11g                     2944-3078 | 0      1382-2822 | 0
HT + reordering + SACK      3386-4233 | 0      1167-2783 | 1
... after the review fixes  3331-4146 | 0      1461-2335 | 1-2
```

HT wins at both windows. The megabyte loses on the LAN even without HT and
without loss. In the slow runs the time went to acknowledgements:
`radio us per frame sent` rose from 23 to 504 and `ms sending` from 17 to 406
of a 1.16 s transfer. Each ACK is a frame on the firmware's 8-descriptor command
ring (ring 15), and while one waits for a descriptor the receive path is not
served. The megabyte stays the default because the 100 ms hotspot needed it (a
65535 window capped that path at about 650 KB/s). The next step is moving data
frames to the data ring (ring 0, LMAC port), which the vendor uses. Every
earlier attempt on that ring was made before a station record reached state 3
with keys installed.

## The data ring, and the ceiling is now the air

After reordering and SACK, a megabyte window still spent up to 406 ms of a
1.16 s transfer handing TCP acknowledgements to ring 15, the firmware's
8-descriptor command ring. The vendor sends station data down TX ring 0 to the
LMAC instead. Every earlier attempt on that ring in this tree failed: frames
went out thirty times and were never acknowledged. Those attempts all predated
a station record in state 3 with keys installed, and that was not what they
lacked either.

**The BSS was never marked connected.** gen4m's `aisUpdateBssInfoForJOIN` sends
`SET_BSS_INFO` with `ucConnectionState` = `MEDIA_STATE_CONNECTED` (0) once a
join completes. This tree sent it only before the join, as disconnected. With
`fw txs 1` asking for a TX_DONE on each data-ring frame:

```
before `fw bssconn`   TX_DONE status 3, 30 attempts   (ARP request, never acknowledged)
after                 TX_DONE status 0, 1 attempt     ping answered
```

The join now sends the connected `SET_BSS_INFO` just before attaching the link
(`wifi_bss_info_build`, shared with `fw setbss`). It names the broadcast WTBL
entry the group key went into (`wifi_bmc_index()`), where the pre-join version
had always sent 0. That alone lifted the command
ring's megabyte-window fetches from 1.2-2.8 to 3.9-4.5 MB/s.

**The data ring** (`data_post`, wpdma.kr) follows `halWpdmaFillTxRing` and
`fillTxDescAppendByHostV2`:

* The ring descriptor covers only the 32-byte TXD and the 32-byte append
  (`SDLen0` 64).
* The frame is reached cut-through, through the append's pointer, length and
  token.
* The TXD describes an Ethernet II frame: header format NON_802_11 with the
  ETHERNET_II bit, ether-type offset 8, LMAC port, best-effort queue AC1,
  WTBL 1, protected, auto rate.
* The chip reads the frame after DIDX has passed. Each of 64 pool slots is held
  by its token until an **MSDU report** (RX packet type 6, format version 1)
  returns it. These arrive on the event ring and are read in
  `wpdma_rx_recycle`. Every consumer of rings 0 and 1 goes through it, including
  shell commands that wait for an event, so none can discard one.
* A token is free only when a report names it, or after 10 s without one (the
  vendor's `HIF_MSDU_REPORT_RETURN_TIMEOUT`). A new association does not free
  tokens, because the chip may still report frames from the old one.
  Management frames on the same ring carry token 1023, outside the pool.
* Remaining life is 0 (no limit), as for the vendor's best-effort queue.
* Both ring-0 paths (`tx_post` and `data_post`) take the write index from
  the hardware's CIDX, as `halWpdmaFillTxRing` does. Two software copies moved
  CIDX backwards whenever the other path had posted.

`fw dataring [0|1]` switches it (on by default after attach). The handshake
still uses the command ring, because it happens before attach.

Eight descriptors were not enough for a data ring: 1338 acknowledgements over
eight fetches found all eight in flight. TX ring 0 now has 128 descriptors of
its own at `0x42E80000`, more than the 64 tokens plus the slot a ring holds
back, so it cannot fill while a token is free. The receive rings stay at eight
on measurement: at 5.8 MB/s, RX ring 0's peak occupancy was 1-3 of 7, and no
poll found it full.

**Receive became the cost, and then stopped being one.** With sends at 7 us per
frame, receive was ~250 us per frame, almost all of it copying the payload out
of the DMA window one `load8`/`store8` at a time. `wifi_rx_copy` copies bytes
until the source is 8-aligned, then aligned 64-bit words, then the tail. The
Device-nGnRE window forbids unaligned and vector access, not aligned loads.

```
2 MiB fetch, megabyte window          KB/s (before the close) | us/frame received | us/frame sent
command ring, BSS connected           3907-4515               | ~250              | 23-31
data ring, 8 descriptors              4956-5976               | ~250              | 8      (1338 refused)
data ring, 64 descriptors, word copy  3833-5805               | 38-41             | 7      (0 refused)
after review fixes (128, CIDX, tokens) 4515-5976               |                   |        (0 refused)
```

Reviewed: 3 Important and 8 Minor findings, all fixed as above, plus a
receive byte count now bounded by the 2048-byte buffer. Tokens balance exactly
(4503 posted, 4503 returned; 4510 of 4510 after the fixes), no allocation was refused,
the heap is unchanged across fetches, and every body's FNV-1a matches the file.
About 5.8 MB/s is ~46 Mbit/s of TCP goodput. That is close to what one spatial
stream at MCS 7 over 20 MHz on 2.4 GHz carries, so the handset is no longer
what limits the transfer: the air is.

## 5 GHz, and a body of any size

One stream at MCS 7 over 20 MHz is the 2.4 GHz ceiling, so the next step was the
other band. The home access point also serves VHT80 on 5 GHz.

**Scanning both bands.** `fw scan passive [2g|5g|all]` sets `ucChannelType` in
SCAN_REQ_V2 (+158: 0 all, 1 2.4 GHz, 2 5 GHz). The result table grew to 32
entries of 40 bytes, because a two-band scan hears the neighbours' 5 GHz
networks too. A 5 GHz beacon has no DS Parameter Set, so the channel comes from
the HT Operation primary channel, as `scan.c` does. If neither element is
present, it comes from the descriptor's `ucChanFreq` (DW1 byte 1, decoded as
`HAL_RX_STATUS_GET_CHNL_NUM`). `frames whose descriptor channel differs from
their elements` counts the disagreements and resolves none. The VHT
Capabilities (191) and VHT Operation (192) elements are kept per entry. The
listing prints the index and channel in **decimal**, because every command that
takes an index parses decimal. It printed hex, so index 10 read as `0a`.

**What changes with the band:**

| field | 2.4 GHz | 5 GHz VHT80 |
|---|---|---|
| station record phy type | BGN `0x13` | A+N+AC `0x38` |
| rate set | ERP, basic 1/2/5.5/11 | OFDM `0x3FC0`, basic the AP's (6/12/24 if it named none), always a subset of the supported set |
| BSS info band / SCO / VHT width | 1 / 0 / 20 | 2 / the AP's secondary offset / 80 |
| VHT center segments | -- | S1 from the primary channel (`nicGetVhtS1`: 36-48 → 42, ..., 149-161 → 155), S2 0 |
| CH_PRIVILEGE | band 1, width 0 | band 2, SCO, `CW_80MHZ` with the same S1 |
| association request | HT cap 20 MHz | HT cap `0x117F` (40 MHz, SGI 40), ext cap PCO, VHT cap `0x03907130` (beamformee STS 2 if the AP sounds with two dimensions), MCS 0-9 one stream, Operating Mode 80 MHz |
| management/EAPOL fixed rate | `RATE_CCK_1M_LONG` (0) | `RATE_OFDM_6M` (`0x4B`), also `u2HwDefaultFixedRateCode` |

**The center segment is computed, not copied.** The AP's VHT Operation segment 0
names a 160 MHz center for a 160 or 80+80 network. This station operates at 80,
and that center is fixed by the primary channel alone. 80 MHz also requires the
AP to be at 40 MHz in HT terms (`rlmGetOpModeBwByVhtAndHtOpInfo` gives 20
otherwise), and the HT capability and Operating Mode elements follow the same
decision, so the three never disagree.

**CCK does not exist on 5 GHz.** Management and EAPOL frames went out with fixed
rate code 0, which is CCK 1 Mbps. The band's lowest rate is now set with the BSS
the firmware is told about: `tx_set_rate_code`, used by `mgmt_build_txd` and
`wpa_build_txd`.

**A body larger than the buffer.** Over 5 GHz a 2 MiB `net get` finished inside
TCP slow start, so it measured the ramp rather than the link. `http_sink`
(`net/http.kr`) hashes the body as it streams and drops it
(`tcp_rx_discard`, a word-at-a-time move of the held range). Its limits:

* A chunked body is refused (E336), because its length and hash would describe
  the framing.
* The stall clock runs from progress, meaning bytes that were not there before.
  A partial header left in the buffer would otherwise hold a clock restarted on
  every look.
* A close before the header ends is E200, immediately.
* A reset is a failure before or after the header, never a completed transfer.
* `net sink A.B.C.D port /path` (and `sink` on x86_64) takes all three arguments.
  With a default port, a path typed in the port's place fetched `/` from port 80.

The x86_64 gate streams a 3 MiB pseudo-random body through it and checks the
FNV-1a, plus the chunked, cut-off, stalled and usage cases. Every one of the
sink's decisions was mutated out and each was caught by its own row.

```
                               2.4 GHz HT20      5 GHz VHT80
2 MiB net get                  4.5-6.0 MB/s      7-12.7 MB/s
64 MiB net sink, Mbit/s        47-48             63-94   (17/17 hashes correct)
```

**Warm radio after a hot swap.** A kernel swapped in by `kexec` found the
connsys MCU still running the previous kernel's firmware. `consys up` cycled
only the CONN power domain, and the MCU answered `0x4fd0` where a cold start
reads `0x1d1e`. `consys_power_off` (reset asserted, domain off, VCN18/VCN33
rails off, 50 ms) now runs before `kexec` jumps and in a warm `consys up`. Both
first stop the DMA engine and wait for it to go idle, but only if this kernel
brought the HIF up, because a WPDMA register on a domain nobody owns may never
complete. Measured: swaps out of a joined 5 GHz session come back and join
again, on either band.

## L2CAP as a layer, and the first thing above it that answers

The Bluetooth work reached SDP inside a single `btif l2conn`, with the channel
identifiers in locals and the whole exchange unwound when the command returned.
That is enough to prove a protocol and not enough to use one: nothing above
L2CAP can exist if a channel cannot outlive the function that opened it.

`boards/begonia/l2cap.kr` is the layer. State outside any command, one receive
pump, and the shell commands become callers:

```
apex > btif l2echo 32 1 hello
handle 00000032
psm 00000001
CHANNEL OPEN, both directions configured
  their cid 00000040
sending bytes 5
RECEIVED bytes 7
  01 65 6c 00 02 00 04
signalling packets seen 4
requests answered 2
```

Seven bytes back for five sent, and they decode exactly:

| | |
|---|---|
| `01` | SDP PDU 1, ErrorResponse |
| `65 6c` | transaction id -- **`"el"`, two bytes of our own "hello"** |
| `00 02` | parameter length |
| `00 04` | error 4, *invalid request syntax* |

The desktop's SDP server received the bytes, parsed them as an SDP PDU, took
`"el"` as the transaction id and answered that the request was malformed --
which it was. A round trip between two programs, with the far end's reply
proving it read what we sent rather than reflecting it.

### What was never being answered

The moment an ACL link comes up, BlueZ sends an INFORMATION REQUEST asking for
the Extended Features Mask. `btif l2ping` had printed it as

```
  l2cap code (9 = echo response) 0000000a
```

and moved on. Code 0x0a is not an echo response, it is a request, and nothing
answered it. A peer waiting on an information response before it will finish
configuring a channel is a peer that looks like it has stopped talking. The
pump answers it now -- with result 1, "not supported", which is honest for a
stack with no extended features and is what the peer is waiting for. Claiming
features that are not implemented would be worse than saying no. `requests
answered 2` above is that response and the configuration response beside it.

The same rule net/net.kr states for the ethernet ring applies here and is why
the pump exists at all: one place takes frames off, and it hands each one to
whoever owns it. A caller waiting for its own reply will otherwise drop the
peer's requests on the floor, and the peer is entitled to be waiting on those.

### Where it stops: authorisation

A private PSM does not open. `btif l2echo 32 1001` against an ordinary
unprivileged socket on the desktop gets

```
  connection result (0 = success) 00000001
```

result 1 is **pending** -- BlueZ deferring while it decides about authorising an
unpaired device -- and no final response follows. Lowering the desktop socket's
security to `BT_SECURITY_SDP` changes nothing, so it is not the socket's
security level. PSM 1 works because SDP is served without authorisation.

This is the boundary the whole Bluetooth effort has been walking towards: what
is missing is PAIRING. Not an L2CAP problem, and the two are now separated by
measurement rather than by assumption.

## Paired, bonded, encrypted -- and a channel on a standard PSM

```
apex > btif l2app AABBCCDDEEFF 3 hello-rfcomm
connected, handle 00000032
paired
  the six digits both sides would have shown 804213
  encrypted, mode 1
psm 00000003
CHANNEL OPEN, both directions configured
sending bytes 12
no data came back
```

Page, Secure Simple Pairing, a link key, encryption, and an L2CAP channel on
PSM 3 -- in one command. `no data came back` is the correct answer: PSM 3 is
RFCOMM and twelve bytes of plain text are not an RFCOMM frame, so BlueZ dropped
them. Everything below that is working.

### One command, because the link does not survive two

`btif conn` left the ACL link up and a later command reused the handle, and that
held until pairing entered the picture. The run that first paired successfully
then failed to open a channel, and the counters said why -- seven HCI events
arriving during the attempt, against two signalling packets -- while the desktop
logged

```
Device 00:00:46:76:63:01 Paired: yes
Device 00:00:46:76:63:01 Paired: no
```

The link is gone and the handle stale before the next console session exists. So
`btif l2app` pages, pairs, encrypts, opens and sends without returning to the
prompt.

### "No Bonding" was a real bug with a precise symptom

The two `Paired:` lines above are the whole diagnosis. The IO Capability Reply
carried AuthReq **0x00**, which is *No Bonding*: neither side retains the link
key past the connection. Pairing succeeded every time and left nothing behind,
so BlueZ had no record of the device at all and went on answering a private PSM
with result 1, PENDING, while declining to authorise a stranger.

AuthReq **0x04**, General Bonding, and the desktop keeps it:

```
	Name: MTK CONNAC #1
	Paired: yes
	Bonded: yes
```

AUTHENTICATION AND AUTHORISATION ARE DIFFERENT QUESTIONS and only the first was
being answered. It is worth naming because every symptom pointed at the second.

### What the private PSM was really waiting for

A private PSM bound by an ordinary process still does not open -- result 1, and
no final response -- while PSM 3 opens on the same link, in the same command,
after the same pairing. That separates it cleanly: the remaining obstacle is
BlueZ authorising a service that is not registered with it, and nothing in this
tree's L2CAP.

### What is still missing

RFCOMM framing. The channel is open on PSM 3 and the far end will not answer
until it is spoken to properly: a SABM to establish the multiplexer, parameter
negotiation, and a DLC per channel, with credit-based flow control.

And on this side, THE LINK KEY IS NOT PERSISTED. It lives in RAM, so a reboot
loses it and every run pairs afresh -- which works only while the desktop has no
bond. Once BlueZ holds one, our `Link_Key_Request_Negative_Reply` is a
disagreement rather than a first meeting, and authentication fails with the key
notification missing from the trace (bitmask 95: everything except the key).
Bonding without storage is not bonding.

## A serial port over the air

```
apex > btif spp AABBCCDDEEFF 5 ApexRift-over-RFCOMM
connected, handle 00000032
paired
  encrypted, mode 1
PSM 3 open
rfcomm server channel 5
RFCOMM LINK UP
  credit-based flow control 1
  the peer's frame size 667
  credits the peer gave us 7
sending bytes 20
RECEIVED bytes 20
  ApexRift-over-RFCOMM
  IDENTICAL to what was sent
```

and the same exchange from the other side, an ordinary unprivileged Python
socket on the desktop:

```
RFCOMM server listening on channel 5
CONNECTED from ('00:00:46:76:63:01', 5)
RECEIVED 20 bytes: b'ApexRift-over-RFCOMM'
echoed back
```

Page, Secure Simple Pairing, a link key, encryption, an L2CAP channel on PSM 3,
an RFCOMM multiplexer, parameter negotiation, credit-based flow control, modem
status, a data link, and twenty bytes there and back unchanged -- on a radio
this tree brought up from a powered-off chip. **Both ends say the same thing**,
which is the only form of this claim worth making.

### The two/three split in the frame check sequence

RFCOMM's FCS covers the first THREE octets of a SABM, UA, DM or DISC and the
first TWO of a UIH. BlueZ's own macros are `__fcs(p) = 0xff - crc8(p, 2)` and
`__fcs2(p) = 0xff - crc8(p, 3)`, and there are two of them for exactly this
reason. A UIH whose check covers the length octet is discarded with no
diagnostic at all -- the peer simply does not answer, which reads precisely like
a peer that is not there.

### Credits are not optional

The peer's PN response asked for credit-based flow control, and once it is on,
every UIH frame with the poll bit set carries a credit octet saying how many
more frames the sender will accept. `credits the peer gave us 7` is that number.
Sending data without credits to a peer expecting them does not fail -- it
delivers the first frame and then stalls, which is worse.

### DLCI, and which bit means what

`DLCI = (server channel << 1) | direction`, and the direction bit is the
initiator's: BlueZ computes an outgoing link as `__dlci(!s->initiator, channel)`,
so the side that sent SABM on DLCI 0 uses direction 0. Server channel 5 is
therefore DLCI 10. C/R is a different bit with a different rule -- the initiator
sends commands with C/R 1 and responses with C/R 0 -- and conflating them
produces frames that are addressed correctly and answered by nobody.

### What is still missing

THE LINK KEY IS NOT PERSISTED. It lives in RAM, so a reboot loses it and every
run pairs afresh. That works only while the desktop holds no bond: once BlueZ
has one, our `Link_Key_Request_Negative_Reply` is a disagreement rather than a
first meeting, and authentication fails with the key notification missing from
the trace -- bitmask 95, everything except the key. The test harness removes the
bond before each run, which is a harness working around a gap. Bonding without
storage is not bonding, and the handset has a filesystem.

Also absent: any service record of our own, so nothing can discover this phone's
channels; and inbound connections, since the phone never enters page scan.

## The bond is used, not just made

```
apex > btif rebond AABBCCDDEEFF
first connection, handle 00000032
first pairing done
  events (bitmask) 127
  link key held 1
  keys reused so far 0
link dropped
second connection, handle 00000032
  events (bitmask) 65
  keys reused 1
  THE STORED KEY WAS USED -- no simple pairing ran
  encrypted, mode 1
```

127 is the whole of Simple Pairing: link-key request, IO capability request and
response, user confirmation, pairing complete, key notification, authentication
complete. 65 is a link-key request and a completion **and nothing in between**.
The second connection presented the key it already had.

A BOND THAT RE-RUNS SIMPLE PAIRING IS A BOND IN NAME ONLY, and until this test
existed nothing here could tell the difference: every run rebooted the handset,
so every pairing was a first meeting and the stored key was never asked for. The
code answered `Link_Key_Request` negatively in all cases, which works right up
until the far side remembers -- and then it is a disagreement, and authentication
fails with the key notification missing from the trace.

Two smaller things the same change fixed. The address in the reply now comes
from the EVENT rather than from what we last stored, because the controller asks
about a specific device and echoing our own idea of who that is answers the
wrong question the moment there is more than one link. And `bt_pair_reset` no
longer clears the key: it runs at the start of every authentication, so zeroing
the key there guaranteed the second connection would say "no key" -- the exact
bug this removes.

## The other direction: the handset is the serial port

```
apex > btif sppd 90
discoverable and connectable as "ApexRift"
waiting for a connection, seconds 90
INBOUND CONNECTION, handle 00000032
  from aa:bb:cc:dd:ee:ff
L2CAP CHANNEL OPEN, psm 00000003
RFCOMM DATA LINK UP -- the handset is a serial port
  credits the peer gave us 7
RECEIVED bytes 16
  echoed it back
```

and the desktop, connecting an ordinary socket to it:

```
CONNECTED to 00:00:46:76:63:01 channel 1
sent b'desktop-to-phone'
GOT BACK 16 bytes: b'desktop-to-phone'
IDENTICAL
```

A handset that can only page is half a radio: it can start a conversation and
can never be in one it did not start. This is the other half -- a name, a class
of device, inquiry and page scan, an accepted connection, an L2CAP channel
opened BY the peer, an RFCOMM multiplexer brought up BY the peer, and a service
that answers.

Being a server is not the client path with the arrows reversed. Three handlers
had to be written that a client never needs: L2CAP's Connection Request, RFCOMM's
SABM, and RFCOMM's PN *command* as opposed to its response.

### A 64-byte buffer and a 248-byte name

`HCI_Write_Local_Name` carries exactly 248 bytes. The field is FIXED, not
counted -- a short name is padded with zeros -- so the command is 252 bytes, and
`HCI_CMD` was a 64-byte buffer. `bt_set_name` wrote 188 bytes past the end of it,
straight into `HCI_ACL` declared below.

The length guard in front of every command refused the send and raised error
277, which is the whole reason that check exists. What it looked like from
outside was nothing to do with the name at all:

```
  signalling codes 0a 02 02
  connection responses we sent 0
  why the send failed, error 277
```

An Information Request and then the peer's Connection Request TWICE, because our
Connection Response was never transmitted -- and the send that failed was an ACL
send of sixteen bytes into a 256-byte buffer, which is obviously fine. Only
recording the error AT THE POINT OF FAILURE, rather than reading `ar_errno`
afterwards from the caller, pointed at a command length. Without the guard this
would have been silent corruption of the buffer next door.

## Discovered, not told

```
$ sdptool browse 00:00:46:76:63:01
Service Name: ApexRift SPP
Service RecHandle: 0x10001
  "Serial Port" (0x1101)
Protocol Descriptor List:
  "RFCOMM" (0x0003)
    Channel: 1
```

and then a socket opened to the channel that record advertised, with no number
passed in by hand:

```
GOT BACK b'found-by-sdp'
IDENTICAL
```

The handset was serving RFCOMM before this and the only way to reach it was to
be TOLD the channel. A peer that has to be told is not discovering a service, it
is being handed a constant.

```
INBOUND CONNECTION, handle 00000032
SDP channel open -- answering the service query
  requests answered 1
L2CAP CHANNEL OPEN, psm 00000003
RFCOMM DATA LINK UP -- the handset is a serial port
RECEIVED bytes 12
  echoed it back
```

### A peer opens more than one channel, in order

BlueZ looks the service up on PSM 1, closes that channel, and only then opens
PSM 3. Serving one channel and giving up answers the question and then refuses
the connection it was asked for, so `btif sppd` serves rounds rather than one.

### Two ways a record is present and invisible

The `BrowseGroupList` attribute is what puts a record in a browse rather than
only in a search for its exact UUID; without it `sdptool browse` finds nothing
while a targeted search still works.

And a sequence's length is the length of its CONTENTS, not of itself. A record
whose outer length counts its own two header bytes parses as a truncated element,
which a peer reports as no services at all rather than as a malformed one --
a wrong answer that looks like an empty one.

## The bond outlives the handset being switched off

```
apex > ufs mkfs
*** FORMATTED. THIS WROTE TO THE PHONE'S STORAGE. ***
  free blocks 32757
  free inodes 254
  writes refused by the driver window 0
apex > ufs mount rw
*** ArFS MOUNTED FROM THE HANDSET'S OWN STORAGE ***

apex > btif spp AABBCCDDEEFF 5 persist-me
paired
  encrypted, mode 1
apex > btif key
link key held 1
written to storage since boot 1
  peer aa:bb:cc:dd:ee:ff
  key  <the 16-byte link key, not published>
```

then the handset is rebooted, and asked:

```
apex > btif key load
LOADED from storage
link key held 1
written to storage since boot 0
  peer aa:bb:cc:dd:ee:ff
  key  <the 16-byte link key, not published>
```

`written to storage since boot 0` is the part that matters: the key was not
saved this boot, it was READ. Bonding without storage is not bonding, and this
is the first thing ApexRift has ever written to the phone's own flash.

### What was destroyed, and what was kept first

`ufs mkfs` formats the first 32768 blocks -- 128 MiB -- of `userdata`, and
`userdata` held a live MIUI filesystem whose superblock and metadata live
exactly there. MIUI will find its data gone.

That is not a thing to discover afterwards, so the first 192 MiB were copied off
before a byte was written, by flashing the Magisk MIUI image, letting it boot,
and reading the partition with `dd` over adb -- the phone can read its own
storage, but 128 MiB through a text console is not a backup, it is an ordeal.
The copy is `build-phone/userdata_first192M_backup.img`, with a SHA-256 beside
it, and it is 90% non-zero, which is how one tells a backup from a region of
zeros.

`ufs wincheck` was run first and answered 10 of 10: the write-window guard
refuses everything it should and nothing it should not. It exists so that a
mistake in this path lands as a refusal rather than as somebody else's
partition.

### The key is a secret in the clear

`btlinkkey` is twenty-two bytes on an unencrypted filesystem with no
permissions. Anything that can read the volume can read it and impersonate this
handset to a device it is bonded with -- the same exposure BlueZ has with
`/var/lib/bluetooth`, minus the file permissions. Volume encryption now exists
(`core/blockdev_crypt.kr`, 8d4d8ee) but is not wired into the begonia image, and
until it is nothing on this volume should be described as protected.

### A DM is an answer, not a failure

The run above shows `a DM refusal on dlci 0000000a` from the RFCOMM step,
because that script starts no listener on channel 5. DM means "that server
channel is not there", which is exactly right and is why the code keeps the
DLCI it was refused on: a refusal and a silence are different problems.

## 5 GHz is reachable: the band scans and the AP is there (2026-09-23 19:30)

Before writing a line of VHT code, the question that could have ended the task:
does this radio do 5 GHz at all? `EVENT_NIC_CAPABILITY` carries a **5G band
disabled** byte, and a chip with it set would make VHT80 a dead end.

It is not set, and the scan proves it by finding something:

    apex > fw scan 5g
    band (1 = 2.4 GHz, 2 = 5 GHz, 0 = both) 2
    the command ring took the scan request
        BSSID <redacted>
        SSID length 19
        SSID: <redacted -- the household network>
      channels scanned 27
      beacons counted during the scan 5
        channel 40
      total frames heard across channels 5
      SCAN_DONE (eid 0x0d) seen 1
      networks found 1

**Twenty-seven channels swept on band 2, five beacons heard, the AP located on
channel 40.** The same SSID as the 2.4 GHz link with a different BSSID, which is
what a dual-band AP looks like from here. `frames whose descriptor channel
differs from their elements 0` -- the descriptor's channel and the beacon's own
DS-parameter agree, so channel 40 is where the frames really came from and not a
stale field.

**Why the first attempt failed, recorded because it will happen again.** A stray
`fw start` before the preamble left the HIF half-initialised -- it reported
`hif (1 = brought up, 2 = already) 2` -- and the next `fw dl` came back
`regions failed 3`. Every connsys register read `00000000` throughout, which is
what an un-clocked MCU looks like and is easy to read as a dead chip. A reboot
and the preamble **in order** gave `regions placed (3 over the ring + 2 into
EMI) 5, regions failed 0`. The preamble is not optional and not reorderable:
`wifi on`, `vendor mount`, `fw ram`, `fw emi`, `consys up`, `btif btup`,
`btif func 3`, `fw dl`, `fw cmd 0 set`, `fw cmd 2 set 12`, `fw bss`.

**What this does NOT show, and the blocker for the next step.** Nothing here
associated. A 5 GHz join needs `fw setbss`/`fw chan 40`/`fw sta` carrying VHT
capability and then `fw psk <passphrase>` -- and the passphrase is the owner's,
is not in this repository by policy, and cannot be guessed. **The scan is the
part that can be done without it; the join is not.** The vendor values already
researched for when it can be: scan V2 band 2 (done, above), VHT cap
0x03907130, BSS phy type 0x38, CH_PRIVILEGE with CW_80MHZ, and possibly a
domain command (CMD 0x0f) first.

## 5 GHz VHT80 carries the stack, and the window was the real ceiling (2026-09-23 20:10)

**The VHT80 code was already written and had never been run.** `wifi_vht_with`,
`wifi_vht_width`, `wifi_vht_s1`, the phy type 0x38 and the CH_PRIVILEGE 80 MHz
branch were all in the tree. What was missing was a measurement. This is it.

    fw scan 5g       -> the household network on channel 40, 27 channels swept
    fw setbss 0      -> the command ring took SET_BSS_INFO
    fw chan 0        -> requesting the radio park on channel 40
                          5 GHz; width (0 20/40, 1 80) 1
                          CH_PRIVILEGE granted   status 0   channel 40
    fw join 0        -> AUTHENTICATED -- associating immediately
                        an ASSOCIATION RESPONSE, association id 0000c005
                        station record moved to STA_STATE_3
    net if wifi ; net dhcp -> LEASED 192.168.2.14

**Eighty megahertz was requested and GRANTED.** The AP offers it -- the desktop
sees the same BSSID at `40  540 Mbit/s  80 MHz` -- and the handset took it.

### The first number was the TCP window, not the radio

The first `net sink` of 13,510,212 bytes came back at **6079 KB/s**, which is
what 2.4 GHz HT20 already did, and the obvious reading is "5 GHz bought
nothing". The sink's own trailer said otherwise: `window field last advertised
32768`. A 32 KiB window over this RTT caps at about 6.5 MB/s whatever the air
is doing, and 6079 KB/s is that cap, not a radio limit. The 2026-09-15 2.4 GHz
figures were taken with a 1 MiB window; this run had the default.

    net win 1048576
    net sink 192.168.2.2 8099 /big.bin   ->  11573 KB/s
                                              10994 KB/s
                                               9226 KB/s

**9.2-11.6 MB/s against 4.5-6.0 on 2.4 GHz -- roughly double.** The body hashed
to `075c35c1bf0e095a` every time, which is `good-b.img`'s own FNV on the
handset's storage, so 13.5 MB crossed the 5 GHz link byte-perfect.

**AND IT IS STILL NOT THE AIR.** 11.6 MB/s is ~93 Mbit/s against an AP offering
540. VHT80 1SS MCS9 is 433 Mbit/s, so the link is running at roughly a fifth of
what the channel allows. The ceiling has MOVED -- from the air (HT20) to
something in the host path -- and the next measurement should find out which:
the RX ring, the reorder queue, the single-threaded copy out of the DMA window,
or the sink's own hashing. Saying "air-limited" again here would be repeating a
conclusion that was true for HT20 and is not true now.

### The preamble trap, again and worth repeating

A stray `fw start` before the preamble leaves the HIF at `2 = already` and the
next `fw dl` answers `regions failed 3`, with every connsys register reading
`00000000` -- which looks exactly like a dead chip and is not. Reboot, then run
the preamble in order: `wifi on`, `vendor mount`, `fw ram`, `fw emi`,
`consys up`, `btif btup`, `btif func 3`, `fw dl`, `fw cmd 0 set`,
`fw cmd 2 set 12`, `fw bss`. A good download says `regions failed 0`.

### Where the 5 GHz ceiling actually is: the CPU, not the air (2026-09-23 20:40)

The VHT80 link runs at ~11-13 MB/s against an AP offering 540 Mbit/s, so the
obvious next question is what holds it there. Three measurements, no rebuild.

**1. It is not the TCP window.** `window field last sent 32768` looks damning
until you remember the field is 16 bits and net/tcp.kr implements RFC 7323
scaling -- 32768 with a shift IS the megabyte. Tested rather than argued, by
moving the cap and watching:

    net win 4194304  ->  11886 KB/s
    net win 1048576  ->  11276 KB/s
    net win  262144  ->  10994 KB/s

Flat across a sixteen-fold range, so the window stopped binding somewhere below
256 KiB. (It DID bind at the 32 KiB default -- that is the 6079 KB/s in the
entry above, and the reason `net win` comes before any throughput number.)

**2. It is the CPU, and the clock says so.** `cpufreq` on the little cluster,
same file, same link, same window:

| little-core clock | throughput |
|---|---|
| 600 MHz | 8297 KB/s |
| 1200 MHz | 10994 KB/s |
| 1701 MHz | 13601 KB/s |

Throughput tracks the clock -- which no air, firmware or DMA limit would do.

**3. How much of it is CPU, quantified.** Fitting `t = A + B/f` to those three
points for the 13,510,212-byte body gives **A = 0.65 s** of fixed cost and
**B = 589 MHz·s** of CPU work. Two things follow. At 1701 MHz the CPU is
0.35 s of a 0.99 s transfer -- **about a third**. And at infinite clock the
floor is A, which is **~21 MB/s**: the non-CPU ceiling, and where the air,
firmware and DMA between them actually sit.

So the ~130 us per frame this looked like is not one stall; it is roughly
40 us of CPU and 70 us of everything else, per 1460-byte frame.

**What this does NOT identify** is WHICH CPU work. The candidates named
earlier -- the RX ring, the reorder queue, the copy out of the DMA window, the
sink's own FNV -- are still four candidates, and the clock scaling cannot tell
them apart. The FNV is bounded and small: `fnvtime` measured 117 MB/s over this
same image, so hashing 13.5 MB is ~115 ms, under a third of the 0.35 s CPU
budget at full clock. The other three are unmeasured.

**The big cluster is not available for this.** `cpufreq 2171 big` answers
`CON1 readback 0114dd89 / the PLL did not take this word` -- the known-risky
Vproc/PLL item. A76 cores would raise both the clock and the work per clock, so
that item now has a concrete payoff attached to it rather than only a risk.

### Which CPU work: the receive path, measured per stage (2026-09-23 21:40)

Clock scaling said the ceiling was CPU-bound and could not say which work. Five
CNTVCT accumulators in `wifi_link_recv_timed` and a `wifi prof` command say it.
Per 1460-byte frame, during a 12216 KB/s transfer of the 13.5 MB body:

| stage | us/frame | share of the five |
|---|---|---|
| **event ring service** | **28.91** | **43.3%** |
| **decode + copy** | **30.60** | **45.8%** |
| reorder | 3.55 | 5.3% |
| dma invalidate | 2.22 | 3.3% |
| recycle | 1.55 | 2.3% |
| these five | 66.83 | |

Wall time is 114.91 us/frame, so **these five are 58% of it** and the remaining
42% is the TCP stack, the sink's own hashing and the caller's loop -- outside
this function and not separated here.

**Two stages are the whole story and the rest is noise.** Reorder, the DMA
invalidate and the recycle together are 7.32 us -- 11% of the five, 6% of the
wall -- and are not worth touching.

**THE EVENT RING IS SERVICED ON EVERY DATA FRAME, mostly to discover it is
empty.** `wifi_link_service` calls `wpdma_rx_next(1)` -- an MMIO read of CIDX
across the connsys bus -- and then `wpdma_rx_ready(1, e)`, which invalidates
sixteen bytes and reads a descriptor out of EMI. On an empty ring that is the
entire cost, and it is 28.9 us. Nothing is wrong with the code; it is being
asked the question once per frame instead of once in a while.

**It cannot simply be called less often, and the file says why**: a full event
ring stops the firmware delivering on ring 0 too, so skipping it is a
throughput cliff rather than a throughput cost. Any change here has to keep the
ring drained. The candidates, in order of how much they assume: cache CIDX in a
static (the host writes it, so the MMIO read is avoidable by construction);
test DIDX against it instead of invalidating and reading a descriptor; service
every N frames with N small enough that eight slots cannot fill. The first is
free and the last is the one that needs evidence before it is trusted.

**`decode + copy` at 30.6 us for 1460 bytes is 21 ns/byte**, or about 48 MB/s,
which is far below what `fnvtime` measures for ordinary memory on this handset
(117 MB/s over this same image, 8.5 ns/byte). The copy itself is word-aligned
and about 180 iterations. That gap is unexplained and the region is not only
the copy -- it spans the descriptor decode, the ethertype and offset checks and
the odd-frame capture -- so it is SPLIT rather than optimised on a guess.

**The split is in the code and awaits a handset round.** A sixth bracket sits
around `wifi_rx_copy` alone, NESTED inside the parse bracket so that the decode
is the difference rather than a fourth counter read, and the copied bytes are
counted where the copy happens. `wifi prof` now reports:

    decode + copy   ns/frame
      of which copy ns/frame
      decode only   ns/frame
      copy bytes
      copy ns/byte

`copy ns/byte` is the figure that compares with fnvtime's directly. Two
outcomes, and they lead to completely different work: near the memory figure
says the copy is ordinary memory and the 30.6 us is mostly DECODE -- branchy
per-frame work on the 802.11 header, LLC/SNAP and the address selection, which
is ours to restructure. Well above it says the copy really is several times
slower than memory, which points at the DMA window's memory type rather than at
the loop, and `MMU_DMA_L2_INDEX` is then the thing to look at.

### The answer: it is the copy, and it is the memory type (2026-09-24 00:40)

Measured on `20260924-002002-aaf8e4f`, boot seq 499, little cluster at
**1701 MHz** (the fresh boot came up at 1175 and was raised first -- the
throughput difference is entirely that, 10471 KB/s at 1175 against 11779 at
1701, and reading the two as one number would have been a mistake).

    wifi prof: frames 9343
      event ring      ns/frame 30024
      dma invalidate  ns/frame 2215
      decode + copy   ns/frame 30929
        of which copy ns/frame 28098      <- 91% of it
        decode only   ns/frame 2830       <-  9%
        copy bytes 13898642
        copy ns/byte 18
      reorder         ns/frame 3402
      recycle         ns/frame 1553

**THE DECODE IS NOT THE PROBLEM.** All the branchy per-frame work -- the
descriptor fields, the translated/802.11 split, the LLC/SNAP check, the FromDS
address selection -- is **2830 ns**, 9% of the region and 2.5% of the frame.
Restructuring it would buy almost nothing. The copy is 91%.

**AND THE COPY IS 3.1x SLOWER THAN MEMORY, measured on the same boot at the
same clock rather than against a remembered figure.** `fnvtime` over an
uploaded 13,510,212-byte image: 1,034,416 CNTVCT ticks at 13 MHz = **79.6 ms,
169.8 MB/s, 5.89 ns/byte** -- and hashing does MORE work per byte than copying
does, a multiply and an xor against a load and a store.

Per 8-byte word at 1701 MHz: the copy spends **18 x 8 = 144 ns, about 245
cycles**. Nothing reading cached DRAM is within two orders of magnitude of
that. It is an uncached access to a distant device, and the mapping says so
independently of the measurement.

**THE CAUSE IS WRITTEN DOWN IN arch/arm64/mmu_arm64.kr AND WAS DELIBERATE.**
`MMU_DMA_L2_INDEX = 23` maps 0x42E00000-0x43000000 **Device-nGnRE**, and
`WPDMA_DMA_BASE = 0x42E10000` puts every WiFi RX buffer inside it. The block
was created for MTU3's QMU engine, with an argument that is still correct:
the engine DMAs descriptors and payload out of DRAM, Normal write-back would
require `dc cvac`/`dc ivac` around every hand-off, and a speculative fetch
between the invalidate and the read reintroduces the stale line silently. One
Device block removes that entire class of bug.

**The WiFi buffers inherited that mapping without the decision being made for
them.** They are read by the CPU 1460 bytes at a time, which is the one access
pattern Device-nGnRE is worst at: non-Gathering means every 8-byte load is its
own bus transaction, so a 2048-byte buffer costs 256 separate round trips
where a cacheable read would cost 32 line fills.

**A corollary worth noticing.** `conn_emi_invalidate(b, 2048)` runs on every
frame -- 2215 ns of it -- against memory that is never cached. On this mapping
it cannot be buying coherency, because there is no line to invalidate.

**WHAT TO DO ABOUT IT IS A DESIGN DECISION AND IS NOT TAKEN HERE**, because the
block is shared with the USB controller whose GPDs the console itself depends
on, and getting it wrong strands the handset with no way to ask it why. The
option that preserves the whole of the existing argument is **Normal
Non-cacheable** rather than Normal write-back: still uncached, so not one line
of the coherency reasoning above changes, but Normal memory permits GATHERING
and reordering, which is precisely what Device-nGnRE forbids and precisely what
makes a bulk copy slow. Device-nGnRE buys "uncached AND ungathered AND
unreordered"; only the first was ever argued for.

Bounding the prize: at 5.89 ns/byte the copy would fall from 28098 to about
9200 ns/frame, roughly 19 us off a 114 us frame. That is a sixth of the wall
time, and it would move the event ring -- currently 30024 ns and the other half
of the story -- to being the largest cost by a wide margin.

### Normal NC was measured and it is NOT the answer (2026-09-24 01:20)

The idea above was tested before it was believed, with a `dmabench` command
that reads the same 256 KiB through the same loop and changes only the memory
attribute. A 2 MiB block at 0x41C00000 -- free DRAM inside BEG_OURS, above the
SMP stacks and below the heap, costing the heap nothing -- is retagged for the
middle pass and put back.

    normal WB      3393 ps/byte   =  3.39 ns/byte
    normal NC     23443 ps/byte   = 23.44 ns/byte
    device nGnRE  21843 ps/byte   = 21.84 ns/byte

**Normal NC is marginally SLOWER than Device-nGnRE, not faster.** The whole
argument -- that non-Gathering was what cost the WiFi copy its time -- is
wrong. What costs the time is being uncached: **6.4x** against cacheable
memory, and the ordering and gathering restrictions are not what anyone is
paying for.

**Both passes carry a witness**, because a loop the compiler removed and a
block that is not the memory it was thought to be both report as a very fast
read. The WB pass read back the pattern it wrote; the NC pass returned the same
total as the WB pass, so it read the same bytes through the new attribute.

**THE TWO INDEPENDENT PATHS AGREE, which is the reason to trust any of it.**
`wifi prof` measured the real RX copy at 18 ns/byte inside the driver;
`dmabench` measures a synthetic read of the same block at 21.84. Different
code, different loop, different command, same order of magnitude -- and the WB
figure of 3.39 ns/byte for a bare load loop sits correctly below `fnvtime`'s
5.89 ns/byte, which hashes as well as loads.

**What this rules out and what it leaves.** Retagging the DMA block is off the
table: it would have carried real risk to the USB console for no gain. The only
attribute that is meaningfully faster is **cacheable**, which brings back the
entire maintenance problem `arch/arm64/mmu_arm64.kr` rejects in the DMA block's
own note -- `dc ivac` before every read and a speculative fetch able to undo it
silently. That is a much larger piece of work than an attribute change and it
is not begun here.

### It is per TRANSACTION, not per byte, and the stride proves it (2026-09-24 01:45)

On `20260924-014241-d786da1`, boot seq 502, 1701 MHz:

    normal WB                     3390 ps/byte
    normal NC                    23390 ps/byte
    device nGnRE                 21794 ps/byte
    device stride 64             24176 ps/byte-read
    device ldp16                 15493 ps/byte

**THE THREE FIGURES FROM THE PREVIOUS BOOT REPRODUCED to within 0.2%** -- 3393,
23443, 21843 then against 3390, 23390, 21794 now, across a reflash and a fresh
boot. And the device checksum came back `a9a91ed46d349927` both times.

**THE STRIDE PASS IS THE ONE THAT SETTLES IT.** Reading one 8-byte word per 64
bytes covers the same span with an eighth of the loads. Per load:

    contiguous, every 8 bytes    174.4 ns
    strided, every 64 bytes      193.4 ns

**The same, slightly worse.** Time tracks the number of loads and not the
number of bytes, so the cost is one serialized round trip per access -- about
296 cycles at 1701 MHz -- and nothing to do with bandwidth. No access pattern
that keeps the transaction count helps, and skipping bytes saves nothing.

**WIDER INSTRUCTIONS DO HELP, BUT NOT BY TWO.** One `ldp` moving sixteen bytes
costs 247.9 ns against 348.7 ns for the two 8-byte loads it replaces -- **1.41x**,
not the 2x a single transaction would give. So Device-nGnRE really does refuse
to gather the pair into one access, but the two accesses overlap rather than
serialising completely. The `ldp` pass returned the same checksum as the 8-byte
pass, so it read the same bytes.

### What each option is actually worth

The copy is 28098 ns of a 114.9 us frame.

| change | copy becomes | saves | risk |
|---|---|---|---|
| `ldp` in `wifi_rx_copy` | ~19974 ns | **8.1 us/frame** | none -- one loop, no MMU |
| make the buffers cacheable | ~4371 ns | **23.7 us/frame** | the whole maintenance problem |
| Normal NC | 30000 ns | **nothing** | disproven above |

**The `ldp` change is free and worth 7% of wall time.** It touches one loop in
`link_wifi.kr`, involves no memory attribute and no coherency argument, and the
measurement above is what says 1.41x rather than a guess. Whether 32-byte
accesses continue the trend is the obvious follow-up and costs another
`dmabench` pass.

**The cacheable change is worth three times as much and is a different kind of
work.** `arch/arm64/mmu_arm64.kr`'s DMA-block note rejects it for MTU3 with an
argument that has not weakened: `dc ivac` before every read, and a speculative
fetch between the invalidate and the read able to undo it silently. What has
changed is that the prize is now measured rather than assumed -- 6.43x on the
largest stage in the receive path -- so the trade is at least visible. It is
not begun here.

**A bug in the instrument, found by using it.** `wifi prof reset` printed the
counters instead of clearing them: the sub-word was taken by splitting the
already-terminated word a second time, which yields a pointer to the NUL, rather
than by keeping the first split's return. Fixed.

### The `ldp` copy: 1.66x, and the first run after a join is a lie (2026-09-24 02:50)

Built, flashed as `20260924-023900-53e2e06`, radio brought up on channel 40,
1 MiB window, little cluster at 1701 MHz. Four consecutive 13,510,212-byte
sinks after the link had settled:

| run | KB/s | event ring ns/frame | copy ns/frame | body fnv1a |
|---|---|---|---|---|
| 1 | 12934 | 28737 | 16951 | 75c35c1bf0e095a |
| 2 | 12809 | 29553 | 16949 | 75c35c1bf0e095a |
| 3 | 13062 | 29100 | 16994 | 75c35c1bf0e095a |
| 4 | 12809 | 29341 | 16941 | 75c35c1bf0e095a |

**THE COPY IS 1.66x FASTER: 28098 -> ~16959 ns/frame, 18 -> 11 ns/byte.** That
is better than the 1.41x `dmabench` predicted for `ldp` alone, and the extra
comes from the other half of the change -- the old alignment prologue reached
8-byte alignment with up to seven BYTE loads, and on Device memory a byte load
costs a whole transaction, so seven of them is 1.2 us thrown away per frame.
Reaching 16 now costs one 8-byte copy instead of eight byte copies.

**AND IT COPIES THE SAME BYTES.** `75c35c1bf0e095a` on every run, which is
`good-b.img`'s own FNV on the handset's storage -- 13.5 MB across the link and
through the rewritten loop, byte-perfect, six times.

**Throughput: 11779 KB/s before, ~12903 after, +9.5%.** Saving 11.1 us of a
114.9 us frame predicts +10.7%, so prediction and measurement agree to about a
point. The honest caveat is that the 11779 is a SINGLE sample while the 12903
is four; the direction and the magnitude are both supported, the third decimal
is not.

### A measurement trap, and it nearly became a wrong conclusion

**The first two sinks after the join read 6343 and 13887 KB/s** -- a factor of
two apart, on the same build, same clock, same window. The first of them
reported the event ring at 60331 ns/frame against the 29183 the settled runs
agree on, and taken alone it said the `ldp` change had HALVED throughput.

It had not. The link needs a few transfers to settle before any number off it
means anything. **Discard the first run after a join, and never quote a single
sink.** Every earlier figure in this document taken as one sample -- including
the 28.91 us event ring in the first stage table -- carries that risk; the
event ring at least has now been confirmed across four runs at 29183, so those
readings happened to be sound.

### Where the receive path stands now

Per frame, settled, 1701 MHz:

| stage | ns | was |
|---|---|---|
| event ring service | 29183 | 30024 |
| decode + copy | ~19766 | 30929 |
| -- of which copy | **16959** | **28098** |
| -- decode only | ~2807 | 2830 |
| reorder | ~3670 | 3402 |
| dma invalidate | ~2216 | 2215 |
| recycle | ~1549 | 1553 |

**The event ring is now the largest single figure** -- but see the correction at
the end of this document before reading that as "the largest cost of the same
kind". It is per-POLL work aggregated per frame, unlike the four stages beside
it, and that changes which fix applies to it. This was what the previous
entry predicted would happen. It is serviced on every data frame, mostly to
find it empty, and the cheapest thing to try is caching CIDX in a static -- the
host writes it, so the MMIO read is avoidable by construction. That is the next
piece of work on this path, and the copy's remaining 16959 ns is still 6.4x off
what cacheable memory would give.

### A correction: the event ring's figure is not the same KIND of number (2026-09-24 10:30)

Every table above puts "event ring service" beside "decode + copy", "reorder",
"dma invalidate" and "recycle" as though the five were comparable per-frame
costs. **They are not, and the difference is structural rather than a rounding
detail.**

`wifi_link_recv_timed` services the event ring and THEN returns early when the
data ring has nothing:

    wifi_p_polls  = wifi_p_polls + 1        <- every call
    wifi_link_service()                      <- timed into wifi_p_service
    if wpdma_rx_ready(0, idx) == 0 { return 0 }   <- most calls stop here
    ...
    wifi_p_frames = wifi_p_frames + 1        <- only calls that found a frame

So `wifi_p_service` accumulates on **every poll** while the other four stages
accumulate only when a frame is actually present. Dividing both by
`wifi_p_frames` produces two different quantities printed in one column:

* decode + copy, reorder, invalidate, recycle -- work done ONCE PER FRAME.
* event ring -- work done once per POLL, charged to whichever frame arrives
  next. At roughly 115 us between frames and a poll costing on the order of a
  microsecond, that is a great many probes aggregated into one figure.

**This does not make the 29,183 ns wrong.** That time is really spent and it
really is CPU the receive path burns per frame delivered. What it makes wrong
is the reading that the ring is "expensive to service" -- one probe is cheap;
it is done very many times. The two fixes that follow are completely different:
a per-frame cost is attacked by making the work cheaper, a per-poll cost by
doing it less often.

**`wifi prof` now prints `polls` and an `event ring ns/poll` beside the
ns/frame**, so the next reading cannot make this mistake. The stages that only
run on a real frame get ns/frame alone, because for them the two are the same
number.

**Found by re-reading the source rather than by a measurement**, which is worth
saying: the numbers were right, the column heading was not, and no amount of
re-running would have shown it.

### The event ring's time was mostly IDLE POLLING, and removing it changes nothing (2026-09-24 18:30)

The poll/frame correction said the event ring cost 26,113 ns per frame across
33.8 probes of 773 ns each -- arithmetic that closes exactly -- and named the
fix: probe less often rather than make the probe cheaper. So
`wifi_link_recv_timed` now backs off adaptively. A pass that DRAINS something
services again on the very next poll; only a pass that finds the ring EMPTY
earns a skip, and then for `WIFI_EVQ_EVERY - 1` polls. A busy ring is therefore
serviced exactly as often as before, which is what the overflow-cliff argument
requires.

**It works, and it buys nothing.**

| | before | after |
|---|---|---|
| event ring ns/frame | 26,113 | **4,508** |
| copy ns/frame | 17,215 | 17,080 |
| polls per frame | 33.8 | **44.2** |
| throughput | ~15,406 KB/s | ~14,957 KB/s |

21.6 us of CPU per frame removed and throughput did not move. The polls went
UP, because each one is now cheaper and the loop simply spins more.

**WHAT THAT MEANS, AND THE WRONG CONCLUSION DRAWN FROM IT FIRST.** The initial
reading was "the link is no longer CPU-bound". Clock scaling says otherwise,
repeatably:

    1701 MHz -> 14824 KB/s
    1200 MHz -> 13062 KB/s
     600 MHz ->  8975 KB/s
    1701 MHz -> 14659 KB/s      (the repeat, to prove it is not drift)

Throughput still tracks the clock. It is still CPU-bound.

**The reconciliation is a distinction this document did not draw: time spent in
the poll loop is not the same as time that DELAYS a frame.** `wifi_p_service`
accumulated while the receive path was WAITING for the next frame to arrive.
That CPU was idle-loop CPU, and making an idle loop cheaper cannot make a
transfer faster -- it only lets the loop go round more times. The stages that
run only when a frame is present -- the copy above all -- are the ones on the
critical path, and they are what the clock is scaling.

So the backoff is kept, but on its own terms: it removes real wasted work and
returns headroom to anything else that wants the CPU. **It is not a throughput
optimisation and is not claimed as one.**

**The corollary for every figure in this document:** a per-frame number is only
a cost if its stage runs per frame. The event ring never did, and the tables
above that rank it against the copy are comparing a queue's idle polling with
work that actually blocks delivery.

## A second way in: the handset joins the network by itself

The USB console is the only way into begonia, and when its TX queue wedges the
handset is a running kernel that cannot speak. The recovery in `mtu3.kr` makes
that less likely and cannot make it impossible. A second channel that does not
share a wire with the first is worth more than any further hardening of the
first one, and the radio is already here.

### The three pieces

    wifi save <ssid> <passphrase>    write net.cfg on the handset
    wifi auto                        the whole preamble, then join and DHCP
    (automatic)                      beg_netboot_poll runs `wifi auto` once,
                                     a few seconds after the prompt

`wifi auto` is the eleven-step bring-up preamble in the order that works,
followed by a scan, the passphrase, the join and DHCP. It drives `beg_sh_exec`
with the same strings an operator types rather than calling into the steps:
each step is a block inside the dispatcher, not a function, and there is then
one code path instead of two that can drift apart.

**The order is not negotiable.** A stray `fw start` before the preamble leaves
the HIF half-initialised and the next `fw dl` returns `regions failed 3` --
recorded earlier in this document because it cost a session. Typing eleven
commands by hand is eleven chances to reproduce that.

**The network is chosen by SSID, never by scan index.** `*` in `fw setbss`,
`fw chan` and `fw join` resolves through `wifi_bss_by_ssid`. The index moves
between boots, and this tree has already joined the wrong network because a
stale index was reused. An index works on the bench every time and picks a
neighbour's access point in the field.

**5 GHz first, 2.4 GHz if the SSID was not heard.** Not being heard on 5 GHz is
a band, not a failure; the handset may be anywhere in the house.

**The passphrase is installed before the join.** The access point sends
EAPOL-Key M1 the instant the association completes, and a station with no key
answers nothing -- measured here as three M1s and a DEAUTH.

### net.cfg

Two lines, SSID then passphrase, NUL-free, written only by `wifi save` and
living only on the handset's volume. The SSID is the first word and the
passphrase is everything after it, so a passphrase with spaces works and an
SSID with spaces does not; passphrases with spaces are common and one of the
two has to be the delimiter.

`wifi save` reads the file back before reporting success. A credential that
cannot be parsed is otherwise discovered at the worst possible moment -- the
next boot, with no console, which is the exact situation this feature exists
for.

**THIS FILE IS THE OWNER'S REAL NETWORK KEY IN PLAIN TEXT AND MUST NEVER BE
COMMITTED.** The volume is no more exposed than the console already is -- a
cable gets an unauthenticated root shell today -- but a passphrase in a git
history is exposed for ever, which is a different thing entirely. `net.cfg` is
the one file in this project that exists only on the device.

**The file is also the opt-in.** A handset with no `net.cfg` never joins
anything and never pays for the attempt. That is one mechanism rather than a
flag beside a file that could disagree with it.

### Why the automatic join runs after the prompt and not during boot

The radio takes several seconds to download firmware and associate, and the
boot path has four health checks with deadlines running through it -- the USB
one at 20 s. A multi-second bring-up inside that window would either push a
healthy boot past a deadline or make the deadline meaningless.

So `beg_netboot_poll` is a one-shot in the main loop, the same shape as
`fb_promote_poll`: boot is untouched, the console is already up, and by the
time anyone could want the network it is there. It sets its done flag *before*
the work, because `wifi auto` pumps the main loop as it goes and would
otherwise start a second join on top of the first.

It brackets the call with `beg_rate_cmd_begin()` / `beg_rate_cmd_end()`, like
every other entry into command execution. That was missing in the first version
and the structural gate caught it: about twenty seconds of work inside one pass
of the main loop is exactly the shape those hooks exist to stop being read as a
stalled kernel. It is also the only one of the three entry points that is not a
person at a prompt, so it is the one that fires on every boot.

### What it reports, and why that needed error codes

`wifi auto` is the only command in this shell that runs with nobody watching.
Every other refusal here is read one line later by the person who typed it;
this one prints into a console that may be the wedged one the whole feature
exists to route around. A message on a wire nobody is holding is not a
diagnosis.

So each distinct ending takes a number and goes into the journal as well as
onto the wire (docs/ERRORS.md 358-361):

| code | when |
|------|------|
| 358 `E_NETCFG_PARSE` | `net.cfg` is there and does not parse |
| 359 `E_NETBOOT_NOT_HEARD` | the SSID was heard on neither band |
| 360 `E_NETBOOT_PSK` | the saved passphrase was refused, before any join |
| 361 `E_NETBOOT_NO_ADDR` | associated, and `net_ip()` is still zero |

That is worth four rows because **the journal is reachable afterwards**:
`mtu3_tx_restart` gets the console back on its own, so `jr` can answer "why is
there no network" for a boot whose output nobody saw.

**A missing `net.cfg` raises nothing.** It is not a fault -- it is the state
every handset starts in. Journaling it would put an error line in every boot of
every handset that has never touched the radio, burying the lines that matter.

**The outcome is an address, not a sequence that ran.** Every step above 361 can
report success while the link is unusable: an association that holds with a DHCP
that never answers looks, at each step, exactly like a join that worked.
`net_ip()` is the only result here that is true only if the other end agreed.

**No journal line carries the passphrase**, including 360, which is
specifically about the key. The ring is flushed to files on the volume and
printed by `jr`; a key that reaches either has left the handset. The journal
text is the SSID in every case, and `test.sh` reads every `jr_event` argument
list in `begonia.kr` to keep it that way.

### What was NOT built yet (since built)

This gets the handset onto the network. When this was written it did not get a
shell onto the handset: the ARSH **server** half did not exist, so the second
channel carried `net ping` and nothing interactive. It exists now (b193847,
proven over the radio in 22cf05b) -- see "A shell over the radio" below -- and
it is the piece that makes a wedged cable a non-event rather than merely a
survivable one.

### The first real outing, 2026-09-25 -- and what it actually showed

**The claim this section originally made -- that the auto-join proved itself
when the USB console went mute -- rested on a false premise and is withdrawn.**
The console was not mute. `krconsole --cmd` sends its string literally, and
every probe that evening was sent without a carriage return, so the shell echoed
the characters and waited for an Enter that never came. The replies were exactly
the commands' own lengths. See the retraction in docs/PHONE.md.

What the host log really recorded was the handset booting the flashed kernel and
then handing the boot to the promoted known-good slot -- two boots, two USB
enumerations nine seconds apart, because a `kexec` re-enumerates. That is a
fallback-chain fault (docs/KSTAGE.md), not a radio one and not a USB one.

**What is true, and stands on its own measurements:**

* The handset **did** join by itself, from `net.cfg`, on a boot nobody drove,
  and answered ping at 192.168.2.14 (MAC `02:00:00:00:00:17`, our own
  locally-administered address, so this is the phone and not a neighbour on the
  lease). The auto-join works. It simply was not rescuing anything, because
  nothing needed rescuing.
* **Nothing listens.** A sweep of 22, 23, 80, 443, 2222, 4444, 5555, 7777, 8080
  and 9000 is refused on every one. The link is up and there is no way to say
  anything over it.

**And the argument for the ARSH server survives the retraction intact**, because
it never depended on that night's cause: every instrument built for a failure --
`mtu3 d`, `hlog`, `jr`, the TX-wedge counters, the codes above -- lives behind
the console. Whether the console is broken or merely being asked wrongly, a
second channel that can carry a shell is how you find out which. On the evening
in question it would have answered in one round trip what took hours to get
wrong.

## The report: what the kernel sends when nobody can read it

The auto-join above proved itself by keeping the handset reachable through a
mute console. It also proved the limit: reachable is not the same as
answerable. Every instrument on this device -- `version`, `hlog`, `jr`,
`mtu3 d`, `rec tail` -- answers by **printing**, and on the night it mattered
all five were on the far side of the fault.

So the kernel reads its own instruments and sends the transcript somewhere else.

    report save <ip> <port> <host-key-hex>   write report.cfg on the handset
    report now                               build it and send it
    (automatic)                              once, six seconds after the join

### The capture sink

`beg_cap_begin()` / `beg_cap_end()` make `beg_putc` keep a copy of everything
printed. It is **orthogonal to the sink, not a fourth value of it**: the sink
says which device, this says whether a copy is kept, and a caller that wants
both can have both.

**It sits above the `beg_mute` check, and that order is the whole feature.**
The reporter captures *with* `beg_mute` set, because `beg_putc`'s USB path calls
`beg_tx_drain()` and on a wedged QMU queue that is a spin against hardware which
is not going to move. Put the capture below the check and it returns nothing in
exactly the case it was written for -- while every bench test with a healthy
console goes on passing. `test.sh` pins the order.

The buffer is a fixed 48 KiB static. **A heap allocation here runs while the
kernel is reporting that something is wrong with it**, which is the worst moment
to need the allocator to be healthy. It truncates rather than grows and carries
the dropped-byte count with it: the first 48 KiB of a diagnosis is most of it,
and throwing the whole thing away to avoid an incomplete one is the wrong trade.

### What it sends

Six commands, fixed, in a fixed order: `version`, `hlog`, `jr tail 64`,
`mtu3 d`, `rec tail 8`, `net ip`. What is running, how it got here, what it
complained about, what the USB queue was doing, what happened across the last
reset, and whether the network carrying the report came up cleanly.

**Fixed rather than configurable, and that is a property.** A report whose
contents depend on a file that may itself be the thing that is broken is a
report that can fail to contain the answer.

**This is not a shell.** Nothing the far end sends is interpreted at all -- it
has no way to ask for anything. That is what lets it exist before the trust
decision an inbound server needs.

### report.cfg

    <ip> <port> <64-hex-host-key>

**A separate file from `net.cfg`, deliberately.** One is a credential and the
other is a destination, and a handset that joins a network should not thereby
report to somebody. Unlike `net.cfg` this file holds nothing secret: an address,
a port and a *public* key. It is still not committed, because it names the
owner's machine.

**The collector is pinned.** This connection carries the kernel's own internals
off the device, so `arsh_tcp_connect` checks the host key *before* the session
goes live -- a wrong key costs a handshake and not a byte of the diagnosis. The
mutation that matters here is passing `0` for the pin: everything else still
works, and the report simply arrives at whoever answered. `test.sh` pins it.

### Delivery means an acknowledgement

The Linux end is `arshcli collect <port> <sk> <file>` (docs/ARSH.md). It writes
to `<file>.part`, and only a session ending in a proper `CLOSE` gets the `fsync`
and the rename. `EXIT 0` is sent **after** that commit, so it is the single
piece of evidence that the report is on a disk under its final name.

The handset treats a session that ends without it as a failure -- **365**,
`E_REPORT_NO_ACK` -- rather than reporting a delivery it cannot vouch for. This
is the one code path on this device whose entire job is to be believed about
what happened, so it does not get to be optimistic.

### Not yet witnessed on the handset

The collector round-trip is proven on Linux, both ends compiled from the same
source, including a cut transfer that commits nothing and an `EXEC` that is
refused. The handset half compiles into the begonia image and **has not yet run
over the radio**: the phone was mute when this landed and needs a power cycle.
Stated here rather than left for the absence of a note to read as evidence.

## A shell over the radio

The reporter above sends what the kernel decides to send, once. The inbound
server answers what you ask, whenever you ask it. Between them the cable stops
being the only way in.

    arsh-keygen              make this handset a host key (arsh.key)
    arsh allow <64-hex>      authorise a client public key (arsh.auth)
    arsh-srv [stop]          host key, allow-list, state, counters, discovery; stop it

and from a machine that has been authorised:

    arshcli --key=my.key exec <phone-ip> 2222 <handset-host-key-hex> 'mtu3 d'

The full design is in docs/ARSH.md. What belongs here is what it means for this
handset.

**It starts after the reporter and never beside it.** `net/tcp.kr` has one
control block, so a listener and an outbound connection cannot coexist —
whichever gets there first owns the socket. The order is also the right one: the
report is the thing that gets out when nothing else does, and the shell is for
when somebody is there to ask.

**Two files turn it on and nothing else does.** `arsh.key` is this handset's
Ed25519 host secret and is what a client pins; `arsh.auth` lists the public keys
allowed to connect. Both must be present. **Neither is committed**, for the
reason `net.cfg` is not: one is a secret and the other names the owner's
machines.

**`arsh-keygen` refuses to overwrite an existing key.** A host key that changes
is a handset every client refuses on its next connection with a pin mismatch —
ssh telling you the machine is not the one you trusted — and that alarm must not
be reachable by mistyping a command. Deleting the file by hand is the deliberate
act.

**What it can do is exactly what the console can do**, because it is the same
dispatcher. That is the argument for it existing at all: it adds no capability,
it adds a second wire. `mtu3 d`, `hlog`, `jr tail`, `health`, `good`,
`kstage status` — the instruments that were unreachable on the night the console
looked dead are now reachable without it.

**What it cannot do**: hold an interactive session (`EXEC_PTY` is refused by
name — there is no pty here), or serve two clients. It could not run an uploaded
program either when this was written; since 16d8167 a client can `PUT` an image
into the upload buffer and then `EXEC` `runup` on it.
