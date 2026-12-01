# Running the compiler inside ApexRift

Goal: `krc` runs as an ARX program under ApexRift and compiles KernRift source
there — ultimately its own, which is self-hosting inside our own OS, in our own
container format, on our own filesystem.

Everything below is measured, not estimated.

## The numbers

| Quantity | Value |
|---|---|
| `krc.kr` (compiler source, concatenated) | **3,101,278 B** (~3.0 MB) |
| `krc2` (compiler binary) | **1,171,144 B** (~1.17 MB) |
| Peak RSS, krc compiling krc | **~42 MB** |
| **Peak *reserved* memory, krc compiling krc** | **196,360,960 B (187 MiB)** — see the warning below |
| **Peak *reserved* memory, krc compiling 2 KB** | **176,528,832 B (168 MiB)** — barely less |
| **Stack**, krc compiling krc.kr | **512 KB fails, 1 MB works** (measured by `ulimit -s`) |
| **Stack**, krc compiling a tiny file | **64 KB fails, 128 KB works** |
| ApexRift stack | `--stack-top=0x3F0000` → **3.92 MB** *(was 0x90000, ~560 KiB)* |
| **ArFS max file size** | **4,299,210,752 B** — 12 direct + 1024 single-indirect + 1024×1024 double-indirect; the volume fills first *(was 4,243,456 B until the double-indirect tier, 2026-09-15; 49,152 B before indirect blocks landed 2026-08-12)* |
| ArFS volume | **23 MB** on the 128 MiB QEMU default — a quarter of the heap *(was a fixed 8 MB)* |
| ApexRift heap base | 32 MiB, sized to half of detected RAM |
| ARX `image_size` cap | 16 MiB |

### RSS is the wrong number for bare metal, and it is off by 4.5x

The "~42 MB peak RSS" above is the figure this document sized everything from,
and it is **not** the figure a machine with no MMU and no demand paging has to
satisfy. krc's `alloc` lowers to a bare `mmap` on Linux, so a 32 MiB reservation
it never fully touches costs 32 MiB of address space and almost no resident
pages. A bare-metal heap must satisfy the **reservation**.

Measured by the compiler image (`tools/build-krc-image.sh`), which reports its
own high-water mark. Three inputs, all in bytes so the units cannot drift:

| input | source bytes | heap high-water | allocations |
|---|---|---|---|
| the 2 KB demo | 2,076 | 176,528,944 | 138 |
| ApexRift's kernel + 29 imports | 563,360 | 179,367,840 | 4,204 |
| krc's own source | 3,130,509 | 196,361,024 | 21,016 |

A 275× range of input sizes moves the peak by 11%, so it is the self-compile and
not the kernel build that sizes this heap. Nearly all of it is fixed-size
reservation rather than anything
derived from the input — `strace -e mmap` on the host shows single blocks of
32+32+16+8+4+4+2+1 MiB on a compile of any size. The first boot of the image
was given a 128 MiB heap on the strength of the 42 MB figure and died with a
refused 32 MiB request, compiling two kilobytes.

A second measurement from the same source, also against expectation:
**reclamation buys 3.8%.** Making `dealloc` a no-op — a bump allocator — still
completes the self-compile, because krc frees almost everything at the very end
and never frees its large reservations at all. Cumulative allocation is
204,106,096 B against a 196,360,960 B live peak.

## The compiler with no operating system under it at all

`tools/build-krc-image.sh` builds a *different* thing from everything below:
not krc as an ARX program under ApexRift, but krc **as the image** — no kernel,
no loader, no container, no syscall, no ring 3. The nine I/O builtins are
supplied directly by `krcimg/krcimg.kr` over `std/uart_16550.kr`, `core/blockdev.kr`,
`core/blockdev_ram.kr` and `core/arfs.kr`, and the whole machine is one `--emit=image` compilation unit.

It reaches the finish line this document sets for step 7, by a shorter route:
**krc compiles its own 3,115,332-byte source inside the booted image and
produces a 1,161,280-byte ARX container byte-for-byte identical to the host's**
(sha256 `78d25c02b4a26a43105e47021004e7951f9f5ed4bc20b9c6c9dcecb12ca9c3f6`), in
11 seconds of guest time. That does not retire the ARX route — the point of
running krc *under ApexRift* is the kernel, the loader and the process model,
none of which this exercises — but it does settle that nothing in krc needs an
operating system.

### It also compiles ApexRift

`./tools/build-krc-image.sh --kernel` boots the same image and hands it
`kernel.kr` — **30 files, 563,360 bytes, 28 `import` statements resolving across
a `std/` subdirectory** — and gets back a 305,488-byte bootable ApexRift image
byte-for-byte identical to the host's (sha256
`b323753da546f37dad1a05219c4d930b657e70eb7d17c7a09bf0f673471f4e1e`), in 3
seconds of guest time under TCG.

**The interesting part is not the size — it is a fifth of the self-compile — it
is that krc's IMPORT MACHINERY runs here.** Every input before this one had zero
imports (`krc.kr` is a single generated blob, which is exactly why concatenating
it worked), so the code that resolves `import "std/cstr.kr"` against the
directory of the importing file had never executed inside the image. It resolves
through `file_open`, which `krcimg/krcimg.kr` backs with ArFS, so it works as soon as
the tree exists at the right relative paths — and the compiler's own diagnostics
prove it did: the one warning it emitted named `/arx.kr:9759`, a guest path
reachable only through import resolution.

The tree rides the same appended blob the self-compile uses, in a
length-prefixed name/size/bytes form (`tools/krcimg-blob.py`), and the image
`mkdir -p`s and materialises it into ArFS before the compiler starts. No disk,
no firmware interface, no hypervisor channel: the source is part of the image
file.

This is **not** the same as booting into the result. Jumping from the compiler
into what it just compiled is a separate problem with its own blockers, recorded
at the end of this section.

Two things it corrected in the record: the provider count is **fourteen**, not
the nine of the services table (the extra five — `syscall_raw`, `time_ns`,
`set_executable`, `exec_process`, `exec_process_argv` — have correct constant
answers with no machine behind them, which is why a count taken from the
services table missed them), and the memory figures above.

**arm64 runs it too, since d9d9a9f** (`--arch=arm64`). It did not at first: A64 resets
with `CPACR_EL1.FPEN = 0` so all FP/SIMD traps, krc contains floating point, and
KernRift's arm64 `--emit=image` stub never enables it. This said ApexRift could
not either, for want of an `msr`/`mrs` form — wrong: KernRift's arm64 inline
assembler does assemble them, `arch/arm64/a64_fp.kr` enables FP in three
instructions, and
`krcimg/krcimg_board_arm64.kr` calls `a64_fp_enable()` before anything else.
`tests/fixtures/arm64_fp_witness.kr` is the 1,160-byte reproduction. Everything up to the compiler works on arm64: PL011, a
64 MiB ramdisk, ArFS, and the source materialised with a matching sha256 —
including, on `--arch=arm64 --kernel`, the whole 30-file tree with its `std/`
subdirectory, all 30 digests matching the host's.

### Booting into what it compiled — what stands in the way

Not attempted, and this is the reconnaissance rather than a plan. Three things
were checked against the emitted bytes, not inferred:

1. **The two images collide.** `krcimg` and `apexrift.img` are both built with
   `--load-addr=0x400000` and `--stack-top=0x3F0000`, and the code is
   position-dependent (absolute addressing throughout). The kernel cannot be
   placed where it was linked without overwriting the compiler that is running.
   Either the kernel gets a different `--load-addr`, or a trampoline lives
   outside both ranges.

2. **The entry point is 32-bit code and is not re-enterable from long mode.**
   `entry=32` is the multiboot stub, and disassembling the image at that offset
   gives `cli; cld; mov $0x1000,%edi; mov %edi,%cr3; …` — 32-bit protected-mode
   code that zeroes 12 KiB at 0x1000, builds page tables there, sets `CR4.PAE`
   and `EFER.LME`, and far-jumps into long mode. `krcimg` is *already* in long
   mode on page tables at that same 0x1000. Executing those encodings as 64-bit
   is not a mode mismatch that degrades — it is a different instruction stream.
   So the handoff must either drop back to protected mode first (which needs a
   32-bit code segment in a GDT `krcimg` does not own) or skip the stub and
   enter the kernel's own entry — whose offset nothing in the file records.

3. **`main()` is *not* a blocker, contrary to the obvious worry.** It does not
   branch on a build flag: it captures `rcx`/`rdx` and calls `uefi_boot`, which
   calls `uefi_detect`, whose first test was `if idt_read_cs() == 0x08 { return 0 }`
   — the multiboot stub's own selector. (Since d057f77 the test is
   `uefi_self_is_pe()`: the kernel looks for its own PE headers, which only an
   `--emit=uefi` build has, and `main()` first tries `uefi_adopt()`, which only
   a kexec handoff record satisfies.) A machine already in long mode with no
   firmware, running an `--emit=image` kernel and no handoff record, lands on
   the legacy path (`ar_mm_init`, CMOS RAM sizing) by construction, so the
   third path the handoff needs already exists.

The blockers are therefore in the *emitted stub*, not in `kernel.kr`.

## Blocker 1 — ArFS cannot hold the files at all — **RESOLVED**

The 48 KiB cap is **63× too small for the source** and 24× too small for the
binary. Nothing else on this list matters until it moves: the compiler cannot
read input it cannot store, and cannot write output it cannot store.

Single indirect blocks give `12 + 1024` blocks = **4.05 MB**, which covers the
3.0 MB source and the 1.17 MB output with room to spare. Double indirect is not
needed yet and should not be built yet.

This was already item 4 on the ArFS roadmap ("prerequisite for the container
format"), and it turns out to be the prerequisite for this too.

**Done.** Single indirect blocks landed: the cap is now 4,243,456 B, which holds
both the 3.0 MB source and the 1.17 MB binary. Blocker 2 (volume size) is next,
and is now measurable rather than guessable. *(2026-09-15: the double-indirect
tier has since raised the cap to 4,299,210,752 B; see docs/FORMAT.md.)*

## Blocker 2 — volume size — **RESOLVED**

Source (3.0 MB) + output (1.17 MB) + metadata ≈ 4.2 MB against what was an 8 MB
volume — it fit, with no room for anything else.

**Done.** The ramdisk is now a quarter of the heap rather than a fixed 8 MB,
which is 23 MB on the 128 MiB QEMU default and leaves 69 MB of working memory —
the side the compiler needs. Both files are written and verified resident *at
once* by `errtest`, since holding them one at a time proves nothing about a
compiler that reads its source while writing its output.

The ceiling is now explicit too: one bitmap block tracks 32768 blocks, so a
volume may not exceed 128 MB. `bmp_test` is an unbounded read of the resident
buffer, so a larger volume would over-read the heap on every allocation once the
disk filled — unreachable at a fixed 8 MB, reachable the moment the size is
derived, and therefore enforced in `bd_init`.

## Blocker 3 — heap — **RESOLVED**

42 MB peak on Linux, and ApexRift's heap is half of detected RAM above a 32 MiB
base. That needs QEMU started with enough RAM and the heap sized to match. The
figure is a *floor*: the host run had an OS underneath doing its own buffering.

**Done.** The self-compile runs inside ApexRift (step 7 below); the heap it
needs is the *reserved* figure measured above, not the 42 MB RSS.

## Blocker 4 — the program needs services — **RESOLVED (v1)**

A hosted ARX program has no syscalls (`--target=none` emits none, deliberately),
so the compiler cannot open, read, write or allocate on its own. It needs
ApexRift to provide them.

The mechanism already exists: **`@builtin_override`** shadows a recognized
builtin "on every backend". The compiler's whole I/O surface is small and
already funnelled through builtins — `file_open`, `file_read`, `file_write`,
`file_close`, `file_size` (see `std/io.kr`), plus `write`, `alloc`, `dealloc`,
`exit`. A shim compiled alongside krc overrides those and routes them to
ApexRift.

What is missing is how the shim *reaches* the kernel. Options:

1. **Services table passed to entry.** The loader passes a pointer to a table of
   function pointers in the first argument register; the shim stashes it on
   entry and calls through it. Smallest change, no new compiler machinery — but
   it extends ARX's entry ABI, which Stage 1 pins as zero-argument. That makes
   it a deliberate **Stage 1.5**, documented as such, not a quiet drift.
2. **Syscall instruction + kernel handler.** The "proper" long-term shape, and
   the one a multi-process ApexRift will need anyway. Costs a new KernRift
   target, because `--target=none` means *no syscalls* by definition.
3. **Fixed address for the table.** Simplest, and rejected: it hard-codes a
   kernel layout into every program and breaks the moment the map changes.

Option 1 first, option 2 when there is a process model to justify it.

**Done, as ARX Stage 1.5.** A hosted program now does console output, file I/O
and allocation by calling back into the kernel through a versioned services
table, using nothing but `@builtin_override` — the same mechanism krc will use.
`SVCHELLO` on the serial line is the first output ApexRift has produced that was
not written by kernel code.

**One slot is deliberately missing, and `count` says so.** `proc_exit` cannot be
a plain kernel function: reached through a slot it returns to the program by
construction, so a real exit needs the launcher's context saved and restored via
`@naked`/`asm`. A `hlt` loop would hang the gate; a plain return would resume a
program whose compiler treats `exit` as terminal. **krc calls `exit` on every
error path, so wiring it requires a v2 table with that machinery** — the next
prerequisite, named rather than discovered later. *(Since filled: services v2,
step 5b below.)*

## Order of work

1. ~~**ArFS single indirect blocks.**~~ DONE — cap 48 KiB → 4,243,456 B.
2. ~~**Grow the volume** to the measured working set.~~ DONE — 8 MB → 23 MB,
   derived from the heap, with both self-hosting files verified resident at once.
3. ~~**ARX Stage 1.5**~~ DONE — flag-gated entry argument, unknown flag bits
   refused, ABI documented.
4. ~~**Kernel services**~~ DONE (v1, 8 slots) — console, file I/O, allocation.
5. ~~**The shim**~~ DONE — `@builtin_override` proven end to end.
5b. ~~**Services v2: `proc_exit`**~~ DONE. The launcher trampoline runs a
   program on its own 1 MB stack and `proc_exit` unwinds to it from arbitrary
   depth. Both paths leave through one sequence so they cannot drift. Proved by
   a program that calls `exit` three frames deep; mutating `proc_exit` into a
   plain return reddens the row and reports `exit returned 1` — the sentinel the
   program yields only if exit came back.
5c. ~~**Measure krc's stack high-water**~~ DONE, and it splits the goal in two:

   - Compiling a **small** program inside ApexRift needs ~128 KB and fits in the
     boot stack today.
   - Compiling **krc.kr itself** needs ~1 MB and does **not** fit — roughly
     twice what the kernel has.

   So the first milestone is reachable now and the finish line is not, which is
   worth knowing before rather than after wiring the compiler.

**Resolved by enlarging the kernel stack, after the intended fix turned out to
be unbuildable.** The plan was a `@naked` trampoline switching `rsp` to a
program-owned block. It cannot be written here: **the x86_64 inline assembler
has no `call` form at all** — checked in `codegen.kr`'s dispatcher, which
accepts reg-to-reg `mov`, push/pop, ret/iretq, the cr moves, port I/O and a
fixed set of no-operand instructions, plus no memory operands and no immediate
`and`. Calls go through the `call_ptr` language feature, which the compiler
frames normally, and a compiler-managed frame is exactly what cannot survive
`rsp` moving underneath it.

So `--stack-top` moved from `0x90000` to `0x3F0000`, just below the image at
`0x400000`: **3.92 MB**, against krc's measured 1 MB. Program and kernel shared
it, which was consistent with there being no isolation anywhere else at the time.
A program now runs on its own arena stack, marked no-execute, and this figure is
the KERNEL's alone.

A program-owned stack needed a `call reg` form in KernRift's assembler — **added
in KernRift b9309fe**, so the trampoline is now writable. Not urgent while the
3.92 MB shared stack covers the measurement, but it is no longer blocked, and
`proc_exit`'s longjmp needs the same instruction.
6. ~~**Build `krc` with `--emit=arx`** plus the shim; load it; compile a trivial
   program *inside ApexRift*.~~ DONE (aca4608, `tools/run-krc-in-apexrift.sh`).
   Two things that were put in place for this:

   - **Getting it in.** Small fixtures are committed as byte arrays built in
     RAM, which does not scale to a 1.2 MB compiler — that would be a
     million-line source file. `import <fw-cfg-name> <path>` copies a host file
     QEMU passes via `-fw_cfg name=opt/x,file=…` straight into ArFS. Verified
     with 300,000 bytes.
   - **Arguments.** krc reads `cli_argc`/`cli_argv`, statics in `main.kr`
     populated by the entry stub on hosted targets and therefore left at 0
     under `--emit=arx`. The shim is compiled into the same unit, so it can set
     them directly — but it needs the command line, which means one more
     services slot (`cmdline`) and `count` 10.
7. ~~**Compile `krc.kr` itself, inside ApexRift**, and compare the output against
   the host-built `krc2`.~~ DONE on x86_64 (9443ac8; byte-identity proven by
   `sum`, cbb8230) and on arm64 (569171c, `tools/krc-on-arm64.sh --self`).
   Byte-identity is the finish line — that is self-hosting
   in our own container, on our own filesystem, under our own OS.

Step 7 is also the strongest possible test of every layer beneath it: a
filesystem bug, a loader bug, or a service bug all show up as a byte difference
in a 1.17 MB artifact.

## Isolation — done, except for the process model

Three of the four deferrals this section used to list are closed, on **both**
architectures. A program runs unprivileged (ring 3 under SMEP on x86_64, EL0 on
arm64); it allocates from its own arena, not the kernel heap, and an out-of-arena
free is refused and recorded; the volume bitmap is a static store and no longer
reachable by an overflow in the shared heap; ARX's segment R/W/X flags are
**enforced** — text read-only, data and stack no-execute; the program has its own
stack; and a program that faults is killed while the machine keeps running.

What remains queued is the part that was always the largest: **separate address
spaces and a process model.** There is one address space and one arena, so this
is a privilege and permission boundary rather than a process boundary, and two
programs would share everything a second process should not. Preemption has
since landed on both architectures — a program that loops forever is killed
(4cc440a x86_64, 1ae5009 arm64). Isolation implies a process model, which implies `proc_exit` (done, step 5b) and
probably a syscall instruction in place of the services table — option 2 in
Blocker 4 above; `int 0x80` and a SYSCALL fast path (73f4c2b) now exist in
`core/syscall.kr`.

## What is already true

- The container format exists, is specified, and has a loader with 22 error
  codes and a full rejection suite.
- `krc --emit=arx` exists and is pinned into ApexRift's CI.
- A real krc-built program already loads and runs inside ApexRift, proving
  rip-relative fidelity — so the "load a compiled program and enter it" half of
  this is done and gated.

Size, memory, and a way to call back into the kernel — what this line once said
remained — are all done (Blockers 1–4 above); krc self-compiles inside ApexRift.
