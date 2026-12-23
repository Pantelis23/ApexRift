# Measured performance

Everything here is measured, with the command that produced it. Where a number
is derived rather than observed, it says so.

## krc compiling its own source

The workload is the compiler compiling itself: `krc.kr`, 3.4 MB of KernRift,
into a single-target arm64 ELF. It is the largest real input this project has
and the one worth timing, because it is the same work on every machine.

| machine | OS | core | single-target | fat `.krbo` (8 targets) |
|---|---|---|---|---|
| desktop (x86_64) | Linux | — | **0.55 s** | **3.90 s** |
| begonia (Redmi Note 8 Pro) | **ApexRift** | Cortex-A55 @ 1175 MHz | **8.98 s** | see below |
| begonia | **ApexRift, `cpufreq 1701`** | Cortex-A55 @ 1701 MHz (rated) | **6.32 s** | — |
| begonia | ApexRift, `cpufreq 2000` — OVERCLOCK | Cortex-A55 @ 2000 MHz | 5.43 s | — |
| begonia | **ApexRift, `runon 600`** | Cortex-A76 @ 1085 MHz (bootloader's) | **4.57 s** | — |
| begonia | **ApexRift, `runon 600` + `cpufreq 2000 big`** | Cortex-A76 @ 2000 MHz (vendor top 2050) | **2.82 s** | — |
| begonia | Android | scheduler's choice | 2.76 s | 19.68 s |

Reproduced twice on the handset within 6 ms: 8989.30 ms and 8983.51 ms. krc
reports its own elapsed time, and on begonia that comes off the **13 MHz
architectural counter** (`cntfrq_el0` = 13000000), not a calibrated loop.

    apex > src                                  # writes /self.kr, 3384077 B
    apex > krc --arch=arm64 /self.kr -o /self.out
    347269 tokens, 218008 nodes, 1024944 bytes -> /self.out  (8989.30 ms)
    arena peak 139462480

### The rest of the gap was the core: the compiler now runs on an A76

`runon 600` puts `krc` (and `runup`) on a Cortex-A76. **2.82 s at 2000 MHz,
against Android's 2.76 s**, from 8.98 s on the boot A55. The output is
byte-identical to the boot core's build of the same source: 1,025,064 bytes,
FNV-1a 13085912796877006363, on both A76s and the A55.

    apex > runon 600
    apex > cpufreq 2000 big
    apex > krc --arch=arm64 /self.kr -o /b.out
      on core 00000600
    347269 tokens, 218008 nodes, 1024944 bytes -> /b.out  (2821.29 ms)
    forwarded service calls 47256

**How.** The program runs at EL0 on the A76, and the boot core serves it
(`arch/arm64/a64_smp.kr`, "a program on a secondary core"). Every service that
touches kernel state -- console, files, handles, the arena -- is a global with no
lock, so those calls (1-8) are posted to a mailbox. The boot core runs each one
and wakes the A76 with an SGI. Exit, the clock and argument queries are served
on the A76. All kernel state is still touched by one core, which is why nothing
needed a lock. The 47,256 round trips cost little next to the compiler's own
instructions, which are now on the fast core.

**What the boot core does meanwhile** is the gain in robustness. It serves the
mailbox, pumps USB and pets the watchdog. The local path disables the watchdog
for the whole run. Here it stays armed, and the pets stop after 30 s with no
forwarded call: the boot core's tick cannot kill a program on another core (it
would unwind to a launcher frame on that core's stack), so this is the same
budget applied from the other side, and a spinning program costs a reboot.

**What a program on the A76 needed that the boot core already had:**
- The SVC and IRQ vectors: a table of its own whose other entries record and
  park, so a kernel fault there never reaches the printing reporter.
- A TLB flush before each program. The boot core rewrites page permissions and
  flushes only its own TLB.
- Faults killed silently there and reported here, because printing is the boot
  core's.

The gate (`tests/arm64_remote_prog.kr`) runs EL0 programs on cores 1 and 2 under
QEMU with the MMU, GICv3 and timer on. It checks forwarded results, fault kills
reported by the boot core, a page made non-executable being refused on the
other core, and the boot core's tick leaving a remote spinner alone. Nine
mutations, all red. The TLB row had to be written the permissive way round:
QEMU re-walks the tables on a permission mismatch, so a stale entry that is too
strict corrects itself under emulation and the first version of the row passed
without the flush.

**One program at a time.** Still true for *programs*, and it needs the kernel
state above made per-core. What did arrive is a queue for *jobs*: core/sched.kr
holds work that several cores pull from (`sched` on the handset), so the caller
no longer names a core. Nothing preempts and nothing migrates -- a claimed job
runs to completion on the core that claimed it.

**A bug the A76 exposed on the way: a full disk made a silently short output.**
The ramdisk filled during the third compile, and krc printed its usual "bytes
->" line and exited 0 with 794,624 of 1,025,064 bytes on disk. It had checked
the open and ignored the write. KernRift ebab819 checks the write. The same test
now ends in `error: could not write the whole output file (is the disk full?):
/c.out -- stopped at byte 720896 of 1038968`, exit 1.

### Most of the gap was a clock the OS never set

The bootloader leaves the little cluster at **1175 MHz against a rated 1701**.
`cpufreq 1701` reprograms ARMPLL_LL and the same compile takes **6.32 s**: 1.42x,
against a 1.45x clock ratio, so the workload is very nearly all core-bound and
the small shortfall is the part that is not.

**THE RATED TOP IS 1701 MHz, AND IT COMES FROM THE DEVICE TREE.** begonia's own
DTB gives `cpu@000 clock-frequency = 0x65633340` = 1,701,675,840 Hz for the six
A55s, and `0x8166d4c0` = 2,171,704,000 for the big pair. This was first written
as 2000 from memory of the part's marketing clock, so the 5.43 s figure below is
a **17.5% overclock at whatever voltage the bootloader left** -- it ran three
compiles without complaint, which is exactly how an out-of-spec setting earns
trust it has not earned. 6.32 s is the number to quote.

### Where the device tree came from, since begonia passes us none

`dtreg cpu` reports "no dtb": the bootloader hands ApexRift no device tree. But
one is sitting in the stock boot image, and Android never had to boot for us to
read it -- an attempt to boot MIUI for this purpose got stuck at the logo and
was abandoned as unnecessary:

    FDT magic d00dfeed at offset 0xe82840, 165214 bytes,
    byte-identical in boot_stock_...img and boot_miui_magisk_...img

tools/fdt_ref.py parses it as-is. That gave the CPU topology (confirming the
MPIDR layout found by probing), the rated clocks, and the register blocks:

| node | address | what it settles |
|---|---|---|
| `apmixed@1000c000` | 0x1000c000, 4 KiB | the PLLs `cpufreq` writes -- the right block |
| `mcucfg@0c530000` | 0x0c530000, **64 KiB** | where the cluster mux/divider must be |
| `topckgen@10000000` | 0x10000000 | already known to the tree |
| `dvfsrc@10012000`, `eem_fsm@1100b000` | | DVFS resource control, EEM |
| `buck_vproc1` / `buck_vproc2` | MT6359 via `pwrap@1000d000` | the CPU voltage rails -- REACHABLE, the tree already drives this PMIC |

The DTB also labels the big cores `arm,cortex-a75` where MIDR says part 0xd0b,
which is a Cortex-A76. Recorded as a discrepancy rather than resolved: the
measurement is the MIDR.

    apex > clk
    ticks  663849   cycles 60002661   MHz 1175
    ARMPLL_LL CON1 0x8116989d
    apex > cpufreq 2000
    apex > clk
    MHz 2000

freq = 26MHz * pcw / 2^14 / 2^posdiv, pcw in CON1[21:0], posdiv in CON1[26:24].
Bit 31 is PCW_CHG: it requests the change and self-clears when it latches, so a
readback of 0x0126... after writing 0x8126... is success, not a failed write.

TWO INDEPENDENT PATHS AGREE, which is what makes this trustworthy rather than a
lucky poke: CON1 as the bootloader left it decodes to 1175.3 MHz, and
PMCCNTR_EL0 over the 13 MHz counter measures 1175. `clk` prints both.

**The voltage is not ours, and that is the risk.** Vproc is whatever LK left
(unless `cpufreq … volt` is asked to set it too -- a31a66d), and
a frequency the rail cannot support is instability rather than a clean refusal.
So this is a command to type before a measurement, not something done to every
boot, and the setting is a register that a reboot undoes. 2000 MHz was stable
across repeated compiles here; that is not a promise about a hotter phone.

### What is left is the core class, and EL3 owns it

After the clock, ApexRift is 1.97x off Android rather than 3.26x, and the
remainder is not something a clock can fix.

`midr_el1` on the core ApexRift runs on reads **411fd050** — part number
**0xd05, a Cortex-A55**. begonia is a Helio G90T: **2x Cortex-A76 + 6x A55**, and
the core the bootloader hands us is a little one. An A76 is roughly 2.5-3x the
IPC of an A55 at a similar clock, which is very nearly the whole difference.

Android's scheduler puts a single-threaded compile on an A76. So the honest
statement is not "ApexRift is slower than Linux" — it is **"ApexRift is on the
wrong core"**. Nothing in this tree had ever called PSCI CPU_ON, so the big
cores had never been switched on at all.

The big cores have since been found and started — `smp 600` in begonia's shell,
`arch/arm64/a64_smp.kr`. MPIDR uses Aff1 as the core index:

| mpidr | midr | core |
|---|---|---|
| 0x000-0x500 | 411fd050 (0xd05) | Cortex-A55 x6 |
| 0x600, 0x700 | 413fd0b0 (0xd0b) | Cortex-A76 x2 |

**Starting one is not yet enough to use one.** The same 100M-iteration register
loop, timed on the counter both cores share, with translation and caches on for
both (the secondary adopts the primary's TTBR0/TCR/MAIR/SCTLR):

| core | ticks | time |
|---|---|---|
| boot A55 | 3,319,248 | 0.26 s |
| boot A55, another run | 5,532,076 | 0.43 s |
| secondary A55 (0x200) | 21,020,180 | 1.62 s |
| secondary A76 (0x600) | did not finish in 90 s | — |

**The boot core runs at 1175 MHz.** MEASURED, not derived: `smp` reports it from
PMCCNTR_EL0 over cntvct_el0, cycles divided by ticks, with `cntfrq_el0` read
rather than assumed. Against the A55's rated 1701 MHz (first written as 2.0 GHz; see "THE RATED TOP IS 1701 MHz" above) that is a real operating
point and not a stuck-at-reset one -- so the 3.3x against Android is the core
CLASS, not a clock this kernel forgot to raise. (An earlier estimate derived
from loop rate alone put it at 0.8-1.5 GHz, which the measurement confirms.)

**Secondary cores come up at a bootstrap clock, and the big cluster is the
extreme case.** Identical code, identical spin, the same 13 MHz counter:

| core | ticks for the same spin | vs the boot core |
|---|---|---|
| boot A55 (mpidr 0x000) | 663,852 | — (1175 MHz measured) |
| secondary A55 (0x200) | 3,761,716 | **5x slower** |
| secondary A76 (0x600) | 199,129,824 | **299x slower** |

Reproducible to better than 0.1% across runs. 299x is 15.3 seconds for a spin
the boot core finishes in 0.051, and an A76 has MORE instructions-per-cycle than
an A55, not fewer -- so its clock has to be in the single-digit MHz. The big
cluster's PLL is simply never started: firmware clocks the boot core and leaves
everything else at whatever the bootstrap source provides.

That is the whole DVFS problem stated as a number. Starting a big core is done;
it is worth nothing until its clock is programmed, because at 299x slower an
A76 loses to the little core it was meant to beat by two orders of magnitude.

**BOTH SIDES MUST RUN ONE FUNCTION, and getting that wrong invented a result.**
The spin was originally written out separately on each core. Those copies live
in functions with different register pressure, so the compiler kept the counter
in a register on one side and spilled it to memory on the other -- and adding
two locals to the primary's caller slowed ITS loop by 8x while the secondary's
was untouched. Read naively that says a secondary core is 31% FASTER than the
boot core. It is not; on identical instructions it is 5.7x slower. Both cores
now call `a64_smp_spin`, and a cross-core comparison that does not do something
equivalent is measuring its own compiler.

**The secondary's own clock cannot be read, and the reason is specific.** Its
PMCR_EL0 reads back **0x41453001** -- bit 0 set, so the counters are enabled;
bit 3 clear, so the cycle counter is not divided by 64 -- and PMCCNTR_EL0 still
never advances. The same code on the boot core gives 1175 MHz. A counter that is
enabled, undivided and frozen points at the core's PMU/debug clock domain never
being powered, which firmware does for the boot core only. So the ~200 MHz above
stays an inference from equal-code timing rather than a reading.

**IT MAY NOT BE THE CLOCK AT ALL -- IT LOOKS LIKE SMPEN.** A secondary A55 is
5x slower than the boot A55 *on the same cluster PLL*, and one PLL cannot supply
two frequencies. So the difference is not frequency; it is caches.

CPUECTLR_EL1 bit 6 (SMPEN) is what makes a core's data cache participate in the
cluster's coherency. With it clear the core runs and its caches do not, and
every load goes to DRAM. Two pieces of evidence:

* Adopting the primary's page tables -- which turns the secondary's caches ON --
  bought only **12%** (4.2M ticks to 3.76M for the same spin). A working data
  cache is worth far more than that on a loop whose counter is spilled. Enabled
  and not participating is exactly what SMPEN clear looks like.
* And a high-IPC core suffers more from uncached memory than a low-IPC one,
  which is the shape of 5x on an A55 against 299x on an A76.

**AND IT IS NOT A CLOCK REGISTER WE FAILED TO FIND.** mcucfg (0x0c530000, 64 KiB
per the DTB) holds an 8-instance per-core array on a 0x800 stride, and starting
a core changes exactly two words in its instance:

    core 2   +0x08   0x00000000 -> 0x00008000     (= the boot core's value)
             +0x10   0x00000020 -> 0x0004605d     (= the boot core's, exactly)
    core 3   unchanged, as the control

So firmware's CPU_ON does apply the per-core configuration, and a started
secondary's configuration is BYTE-IDENTICAL to the boot core's -- while still
running 5x slower on the same cluster PLL. There is no divider left to blame.
That is what promotes SMPEN from "best explanation" to "the only one standing".

**We cannot set it.** CPUECTLR_EL1 is IMPLEMENTATION DEFINED (S3_1_C15_C2_1) and
those are trapped at EL1 unless EL3 firmware permits them. Writing it killed the
core before its first trace store -- `stub trace 00000000` where the next
instruction would have written 0xa1 -- so even the `mrs` faults. Setting SMPEN
belongs to whatever runs at EL3 on this handset. The attempt is left in
`arch/arm64/a64_smp.kr` as a comment, because it is the first thing anyone will
reach for.

Enabling the big cluster's PLL was also tried and changed nothing on its own:
`0x1000c220` bit 0, `0xb00001f0` -> `0xb00001f1`, verified by readback, and the
A76 stayed at 299x. A PLL that nothing selects does no work.

**DVFS was blocked on documentation, not effort** -- since unblocked: the stock
boot image's DTB, MediaTek's OPP table, `vproc`, and an opt-in `govern on`
(16d8167), above and below. `dtreg cpu` reports "no dtb" --
the bootloader passes no device tree on this path -- so there is no OPP table to
read frequencies or register addresses from. Programming the MediaTek clock mux
and the Vproc rail on the PMIC would mean hardcoding MT6785 addresses this
project does not have, and a wrong VOLTAGE write is hardware damage rather than
a hang.

### CORRECTION, 2026-09-14: the secondaries were running at EL2, uncached

**The section above is wrong about its cause, and so is every number in it that
came from a secondary core.** `a64_smp.kr` assumed PSCI starts a new core "at the
caller's exception level". The primary calls CPU_ON from EL1. On this handset,
MediaTek's PSCI starts the core at **EL2** (the secondary now stores CurrentEL,
and it read `0x8`). At EL2 the SCTLR_EL1, TTBR0_EL1, TCR_EL1 and MAIR_EL1 the
stub adopts do nothing, so every secondary ran with translation, the data cache
and the instruction cache all off. Its SCTLR_EL1 still read back the primary's
value, which is why nothing looked wrong.

That one fact accounts for everything attributed above to SMPEN, an unstarted
PLL, and a frozen PMU:

* **5x on an A55, 299x on an A76**: uncached fetches, which a deep out-of-order
  pipeline pays far more for. The boot core showed the same scale at EL2 before
  2fddd3c, when its main loop went from 408 Hz to 22,136 Hz once its caches
  were really on.
* **The CPUECTLR_EL1 write that killed the core** was an access from EL2, which
  EL3's ACTLR governs. It was never the EL1 trap it was taken for.
* **The frozen cycle counter** and **ARMPLL_BL enabled "changing nothing"** were
  measured on the same uncached core.

The fix is the drop the boot core already makes at entry. The stub calls
`a64_smp_el_fix()`, which runs `a64_drop_to_el1` when CurrentEL is 2, and then
adopts the tables in the regime they belong to. The same 20M-iteration spin:

| core | ticks | its own cycles | MHz |
|---|---|---|---|
| boot A55 (0x000) | 663,856 | | 1175 |
| secondary A55 (0x100) | 663,829 | 60,000,367 | 1175 |
| secondary A76 (0x600) | 718,892 | 60,000,193 | **1085** |

The A55 secondary is now identical to the boot core, and every PMU works. The
big cluster is running, at about 1085 MHz against a vendor top of 2050. The spin is
register-only and both core types spend the same cycles per iteration on it, so
the ratio shows clock speed, not the A76's IPC. A real workload on a big core
needs a scheduler first.

**The big pair's clock is ours to set.** Its PLL is at 0x1000c214, not
0x1000c224: CON1 as the bootloader leaves it, 0x0114dd89, decodes to exactly the
1085 MHz above. 0x1000c220 is a third PLL, programmed and disabled, which is why
enabling it changed nothing. `cpufreq <mhz> big` writes the multiplier, and a big
core started afterwards reports its clock from its own cycle counter:

| `cpufreq … big` | A76 ticks for the spin | its PMU | vs the boot A55 |
|---|---|---|---|
| (bootloader) | 718,892 | 1085 MHz | 0.92x |
| 1500 | 520,000 | 1500 MHz | 1.27x |
| 1800 | 433,329 | 1800 MHz | 1.53x |
| 2000 | 389,996 | 2000 MHz | **1.70x** |

**Something caps it at 2100, below the DTB's 2171.** A CON1 word asking for more
is dropped whole and the readback is the previous word. On a settled register,
2100 is taken, and 2110, 2125, 2140 and 2171 are refused. 2170, reached as the
bootloader's multiplier with posdiv 0, is refused too, so it is the frequency
that is filtered, not the encoding. What does the filtering is not known.
`cpufreq` compares the readback and says when a word did not take.

**2171 MHz WAS NEVER A REAL TARGET, which is a correction to everything above.**
That figure is `clock-frequency` on the DTB's `cpu@102`, and it is nominal. The
number that describes what this part actually does is MediaTek's own DVFS table
for the MT6785T (`mtk_cpufreq_opp_tbl.h`), whose big-cluster operating points
are 2050, 1986, 1923, 1860, 1796, 1733, 1670, 1530, 1419, 1308, 1169, 1085,
1002, 919, 835 and 774 MHz. **The top is 2050.** 2171 is not on it, and neither
is anything between 2050 and 2171 -- so the ~2100 filter sits above the fastest
speed the vendor validates, and the question "why can we not reach 2171" was
always the wrong question. Treat the DTB's figure with the suspicion it has
earned elsewhere: the same node calls these A76 cores `arm,cortex-a75`.

**And the voltage each of those points wants is now known too**, from the same
table: 2050 MHz runs at 1118.75 mV, and 1085 MHz -- where the bootloader leaves
the cluster -- at 775.00 mV. 1118.75 mV is one 6.25 mV step under MediaTek's own
`MAX_VPROC_VOLT` of 1120 mV, which is to say the top operating point sits
exactly at the ceiling and there is no in-spec headroom above it.

**`vproc` reads those rails, and until it existed this note ended in the dark.**
It used to say "the voltage is still the bootloader's; nothing here writes
Vproc" -- true, and no help, because nothing could say what the bootloader's
voltage WAS. `vproc` decodes both rails' VOSEL through the PMIC wrapper and
prints each against the operating point its cluster's current clock calls for,
so "2000 MHz big" can be seen for what it is: a clock whose table entry is
1118.75 mV. Nothing in that read path writes a rail; the write half is separate
-- `vproc set <big|little> <uv>` and `cpufreq <mhz> [big] volt` (a31a66d) --
and the opt-in DVFS governor, `govern on` (16d8167), moves clock and rail
together by run-queue load. The arithmetic and the tables
are in `boards/begonia/vproc.kr` and gated on the build host by
`tools/vproc_check.kr`.

### Work on the other cores

`arch/arm64/a64_smp.kr` now gives every started core its own slot, meaning a
1 MiB stack and a handshake block. A core that has reported in stays in a work
loop: the boot core posts `fn(arg)`, the core runs it and records the result,
the ticks it took, and a finished-sequence number written last. `smpsha <rounds>
[mpidr ...]` runs SHA-256 over the compiler's own 3.4 MB source on this core,
then on every listed core at once, and compares every digest with this core's.

Big pair at 2000 MHz, two rounds, all eight cores:

| core | ms | vs the boot A55 | digest |
|---|---|---|---|
| boot A55 (0x000) | 2534 | 1.00x | reference |
| A55 0x100 to 0x500 | 2528 each | 1.00x | match |
| A76 0x600, 0x700 | 534, 533 | **4.75x** | match |

The seven secondaries did 13.7 s of back-to-back work in 2.53 s of wall time.
At the bootloader's 1085 MHz an A76 is 2.57x the boot core on this workload, so
the rest of the 4.75x is clock. That is IPC as well as clock, unlike the
register-only spin above.

**Three bugs, each invisible until real work ran on a real core.**

* **FP was off on every secondary.** CPACR_EL1 is per core and resets to
  trapping. The first SHA-256 job posted to an A55 took EC 0x07 and, with no
  vector table on that core, spun silently for the full 120 s wait. The boot
  core had hit the same thing once (`arch/arm64/a64_fp.kr`). The stub now
  enables FP.
* **A fault on a secondary had nowhere to go.** Each secondary now loads a
  vector table of its own. Its handler finds the core's block through TPIDR_EL1
  and records the vector, ESR, ELR and FAR there; it neither prints nor writes
  globals. The table's first home was the slot region, which is 134 MiB from
  the image under QEMU, past the +/-128 MiB a direct branch reaches. On the
  handset the gap is 25 MiB, so only the emulator could have shown it.
* **`sev` lost a wake-up.** The work loop checks for a job before waiting, and
  the poster writes the job before signalling, which is the textbook argument
  that no wake-up can be missed. Posted to both A76s together, 0x700 still slept
  through its event and took the job only when a second event arrived a second
  later, which a taken-counter and a re-send count showed. An event is a pulse
  that a core in low-power WFE can miss. The wake-up is now GIC SGI 1 at the
  core's affinity: pending state that holds until the core acknowledges it, and
  ends `wfi` even with IRQs masked. Six runs of both A76s and one of all seven
  secondaries needed no re-send, and the A76 pair runs 2.0x in parallel (492 ms
  wall against 983 ms back to back). KernRift gained `icc_sgi1r_el1` for it.

**What a job may do** is narrower than what the boot core may do. The heap is a
bump pointer with no lock and the console and filesystem are the boot core's,
so a job computes over memory its poster owns and nothing else -- and that limit
is unchanged by core/sched.kr, which schedules which core takes a job and not
what the job may touch. What this paragraph called "a work channel, not a
scheduler" is now a queue cores pull from; what still does not happen is
preemption and migration. Running a *program* on another core does work
(`runon`), one at a time.

What still stands: the topology, the four bugs in the handshake block, and the
mcucfg observation that CPU_ON applies identical per-core config. What must be
re-measured before being believed: anything about the big cluster's clock mux
or PLL, since those experiments ran on a core that could not show a speedup.

### The fat binary case cannot be run on the handset

Not a limitation of the phone — a property of the input. What the boot image
plants at `BEG_SRC_BLOB` is `krc.kr` **concatenated with
`tools/krc_shim_a64.kr`**, the arm64 services-table shim, and that shim contains
arm64 inline asm (`x8` register constraints). A fat build compiles every target,
so its x86_64 slice fails:

    error: unknown inline-asm constraint register 'x8'

`--arch=arm64` is therefore the only valid target for that file, and the 8.98 s
above is the single-target case — the one comparable to the 2.76 s. Timing the
fat case on begonia needs plain `krc.kr` in the image instead.

The fat/single ratio is **7.14x** on the desktop (3900/546 ms). The pair
measured earlier under Android is 19.68/2.76 = **7.13x**, which is what
identifies those two numbers as these two cases.

## CRC32C against one block read (`crcbench`)

ArFS integrity stage 1 puts a CRC32C on every block, and its budget is the CRC
of one 4 KiB block costing at most **25%** of reading that block from the
device. `crcbench` measures exactly that ratio on the mounted volume: the median
of 64 timed CRCs (`crc_ns`) against the median of 64 uncached block reads
(`read_ns`), `ratio_pct = crc_ns * 100 / read_ns`, judged WITHIN or OVER. It
refuses the RAM disk (E520), whose "read" is a memcpy, and refuses to print a
figure for a CRC that does not equal the table's (E521).

**The phone (begonia, UFS `userdata`), 2026-12-23**, on the table
(`crypto/crc32c_nohw.kr`), twice:

```
CRCBENCH crc_ns=35076 read_ns=~829000 ratio_pct=4 budget=25 WITHIN
```

`read_ns` varied around 829 µs between the two runs; the verdict did not. **This
is the decision record for arm64**: the table is 4% of a read against a budget
of 25%, so the phone stays on the table and the `crc32cb`/`crc32cx` encoders
KernRift has (e360a6bf) stay unused.

**x86_64 under KVM** (`-accel kvm -cpu max`, a 16 MiB virtio disk), the SSE4.2
`crc32` path (`crypto/crc32c_x86.kr`), three runs:

```
CRCBENCH crc_ns=477 read_ns=20120 ratio_pct=2 budget=25 WITHIN
CRCBENCH crc_ns=487 read_ns=18545 ratio_pct=2 budget=25 WITHIN
CRCBENCH crc_ns=487 read_ns=19643 ratio_pct=2 budget=25 WITHIN
```

The table fallback, on a CPU model without SSE4.2 (`-accel kvm -cpu qemu64`), is
`crc_ns=6860 ratio_pct=37 OVER` against a virtio read that is itself a memory
copy through the hypervisor; a real disk's read is slower, so this is the worst
case, and only pre-SSE4.2 CPUs take it. Under TCG every figure is emulation
(`crc_ns=28826 ratio_pct=150 OVER` for the emulated `crc32`), which is why the
gate row checks the line and E521, never the speed.

## Traps this measurement walks into

* **The core, before the clock.** Read `midr_el1` before comparing anything. Two
  cores on one phone are not one machine.
* **A secondary with the MMU off measures the memory bus.** Its stack is Device
  memory, so a loop whose counter the compiler keeps in memory runs at DRAM
  latency. `arch/arm64/a64_smp.kr` hands it the primary's page tables for this
  reason.
* **The begonia watchdog fires at ~44 s** and is petted only from kernel loops,
  never while a program runs at EL0 -- so a local program run DISABLES it for
  the duration and re-arms it after (`beg_launch`), and under `runon` the boot
  core pets it until 30 s pass with no forwarded call. A kernel loop that does
  not pet it for longer than that resets the phone mid-measurement.
* **Nothing services USB while a core spins.** A command that prints and then
  spins produces no output at all until it finishes, which reads as a dead
  phone. Pump inside long loops.
* **Same source is not the same program.** krc under Android is a hosted binary
  using Linux's allocator and file I/O; inside ApexRift it goes through ARX and
  the services table. Say which.
