# A boot protocol of our own — design note, not a spec

Status: **idea, deliberately not scheduled.** Written 2026-08-14 so it is not
lost. Nothing here is implemented and nothing depends on it.

## The question this answers

Could we replace UEFI with something of our own? On commodity x86 the answer is
no in any practical sense: what runs from SPI flash at reset must do DRAM
training and PSP/AGESA init on a modern AMD part, and that is blob-gated and
undocumented — even coreboot links AMD binaries for it.

**On Aeternum the answer is yes, and the blob argument disappears entirely.**
There is no AGESA, no PSP, no PE/COFF and no ACPI. UEFI is an x86/ARM firmware
specification that assumes structures that ISA will not have, so "port UEFI"
is not the cheap option there — it is the expensive one.

## What UEFI is actually for

Its value is not the API. It is that **firmware knows things the OS cannot
discover**: the memory map with its holes and reservations, the framebuffer the
display is actually attached to, and which volume we were loaded from.
Everything else in the specification is accident, and we paid for the accidents:

- `LocateProtocol`, `GetMemoryMap`, a `MapKey` that any allocation invalidates,
  `ExitBootServices`, and a retry loop because the map can change underneath
  the call. All of that is lifetime management for services we use once.
- A SECOND CALLING CONVENTION. `uefi_call4`/`uefi_call5` exist only to bridge
  MS x64 to SysV, including a five-push shadow area where the fifth push is
  pure alignment padding, because the assembler has no immediate arithmetic.
- PE/COFF, which is why `--emit=uefi` exists at all.

## What to build instead

**Declarative, not procedural.** One immutable, self-describing structure handed
over at entry: memory map, framebuffer descriptor, boot-volume contents, and
whatever else only firmware knows. No callable services, so no boot-services
phase, no `ExitBootServices`, no key to go stale. `core/uefi.kr` would collapse to a
struct read.

**One ABI.** Firmware and kernel both compile from KernRift. No thunks.

**ARX as the container, not PE.** ARX already carries a table directory with a
MANDATORY flag, so a loader cannot silently ignore a table kind it does not
know — a property PE does not give us, and one we wrote precisely because
silent-ignore is how formats rot.

**A verified handoff.** Aeternum has a bit-exact ISS/RTL co-simulation gate.
The boot contract can live inside that gate — the handoff structure checked the
same way instructions are. No shipping firmware has that.

## The move that makes it useful before the silicon exists

Define the protocol FIRST and make UEFI an adapter.

ApexRift today obtains memory, framebuffer and `/bin` from three different
places depending on boot path — CMOS or `GetMemoryMap`; ramfb, VGA text or GOP;
an appended bundle, fw_cfg or the ESP. Collapse those into ONE internal handoff
structure that the kernel reads, and each boot path becomes a producer of it:

| producer | status |
|---|---|
| multiboot + CMOS | exists, would be rewritten as a producer |
| UEFI | exists, would be rewritten as a producer |
| reset-vector, no firmware | KernRift's L9 rows already boot `-bios` with no loader |
| Aeternum firmware | the point |

That is the argument for doing it: the protocol can be specified, implemented
and tested in QEMU today, and the Aeternum work is then not blocked on silicon.
It also removes a real cost that already exists — three ways to answer every
question the kernel asks about its own machine.

## 2026-09-25: a first producer/consumer pair exists, and it is not the protocol

**UEFI kexec of a PE target forced the smallest version of this to be built**,
and it is worth being precise about what was and was not done.

`--emit=uefi` enters at ApexRift's UEFI entry, which calls `GetMemoryMap`,
reads the ESP and then `ExitBootServices`. After a kexec **there is no firmware
left to ask** — boot services were exited by the kernel handing over. So the
outgoing kernel now publishes a *boot record* (`core/handoff.kr`, magic
`ARHFBOOT`, 144 bytes plus an 8-byte FNV-1a checksum at `0x1600500`, one-shot) carrying
exactly the answers firmware gave it:

| field | why it is there |
|---|---|
| system table | SMBIOS is published through its configuration table, which outlives boot services |
| framebuffer base/w/h/pitch | the GOP BAR; zero is legal and means a serial-only boot |
| biggest conventional region | where the heap and arena go |
| total usable RAM | **not derivable from the region** — the first version left it out and the swapped-in kernel reported `ram=0MiB` |
| the ESP preload buffers | firmware-allocated `EfiLoaderData`, excluded from the region carried beside them |

`uefi_adopt()` reads it **before** `uefi_boot()` is tried, because a zeroed
system table makes `uefi_detect()` decline and the kernel would take the
*multiboot* path — sizing RAM from CMOS and hunting a ramfb that is not there.
Measured, by deleting the adoption: `ram=2048MiB` against the firmware's 4045,
then `EXCEPTION 13 (#GP)`.

**This is a handoff record, not the protocol this document argues for.** It has
one producer and one consumer, both this source, and it answers only the
questions a UEFI kernel asks. It does not unify the three ways ApexRift learns
about its machine, which is the actual proposal above ("What to build instead"). What it does prove is
that the *shape* works: a fixed, versioned, checksummed, one-shot block is
enough to boot a kernel that never speaks to firmware.

## When it is worth doing

Not while UEFI was still being fitted — and it is fitted now: UEFI kexec runs on
both targets (2026-09-25) and a real laptop boots through UEFI (1f85729,
2026-10-20). That removes the first reason, not the second: there is still no
point defining a protocol against one producer. The moment it earns its place is when a second producer
needs writing — most likely the reset-vector path, since that is testable now.
The boot record above is the third producer of *framebuffer-and-memory* facts
rather than a fourth way of asking, which is the direction, but it is a long
way short of the producer table above.

Should be specced properly and adversarially reviewed before implementation,
like `ISOLATION.md`. That review found six defects including one that would
have left ring 3 holding port I/O while every test passed.

## Related

- `ISOLATION.md` — the process model this would hand off into
- `ARX_FORMAT.md` — the container the firmware would load
- Aeternum, W-bit and Morphium are the hardware side of this stack; the
  protocol is the seam between them and ApexRift.
