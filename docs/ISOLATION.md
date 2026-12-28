# Isolation — Stage 1a (descriptors) and 1b (ring 3 + arena)

> **Status: IMPLEMENTED, on both architectures.** This document is the design
> record from before the work, kept because the reasoning is still the reasoning
> — everything below the next section describes what was then a plan and is now
> the code. It is not a to-do list, and its "not implemented" framing stood long
> after it stopped being true.
>
> **What shipped.** x86_64: ring 3 through an `iretq` frame, SMEP, NX, a
> user-accessible arena the kernel heap is not part of, W^X per ARX segment, and
> a faulting program killed rather than the machine. arm64: the same properties
> by a different mechanism — EL1 entry, `eret` to EL0, `mmu_el0_window` granting
> the arena and nothing else, 4 KiB splitting for W^X, `svc #0` in place of
> `int 0x80`. See `arch/x86_64/arxsvc_x86.kr`, `arch/arm64/arxsvc_a64.kr`,
> `arch/arm64/mmu_arm64.kr`, and `tests/arm64_el0_isolation.kr`.
>
> **What did NOT ship, and is still the queued goal:** separate address spaces
> and a process model. One address space, one arena — a privilege and permission
> boundary, not a process boundary. Preemption itself HAS since landed on both
> architectures -- a program that loops forever is killed rather than hanging the
> machine -- so what is left here is the process model alone.

Status of the original spec below: **written as spec, since implemented.** Revised 2026-08-13 after an adversarial
review of the previous revision found four first-boot-fatal defects, one
silent-failure defect, and one that falsified the document's own headline. That
verdict was *not safe to implement*; the split below is the review's
recommendation.

*(Historical, as of 2026-08-13.)* Everything ApexRift ran then executed in ring
0, in the kernel's address space, on the kernel's stack, out of the kernel's
heap. `core/arxsvc.kr` said so in as many words ("NO ISOLATION EXISTS" — that
header now says the opposite, correctly), and several shipped decisions deferred
here. All four are closed:

- a program that frees a kernel pointer corrupts `ar_heap`, and `BMP_BUF` sits
  in that same heap, so a one-byte overflow corrupts the volume bitmap
- ARX records R/W/X per segment and the loader **validates but does not
  enforce** them
- the program runs on the kernel stack (`--stack-top=0x3F0000`)
- `exec_process` is refused, so `kr` — a program *runner* — cannot run a program

## Why this is two stages, not one

The previous revision scoped GDT/TSS/gate/ring-3/arena as a single step. The
first boot after that change could fail for six unrelated reasons **with no
output at all**, because descriptor failures are triple faults. Split so each
half has a working-machine acceptance bar:

- **Stage 1a — descriptors and the trap, still ring 0.** GDT, TSS, `ltr`, a
  DPL-3 gate, `int 0x80` entry. The twelve services keep working, now through
  the trap. Nothing is protected yet; the machine must simply still boot.
- **Stage 1b — ring 3 and the arena.** Privilege drop, user-accessible pages,
  and the guest-side rewrite.

1a is where the undiagnosable failures live. 1b is where the security value is.

## Why ring 3, and not merely a trap gate in ring 0

Replacing twelve function pointers with a trap number while leaving the program
in ring 0 sounds like a boundary and is not one: a ring-0 program can `cli`,
write `cr3`, or read kernel memory directly and never issue the trap. The
services table is not insecure *because* it is a table; it is insecure because
nothing stops the program doing anything whatsoever. Stage 1a is therefore
explicitly **not** a security improvement — it is scaffolding for 1b.

## Why `int 0x80` and not `SYSCALL`

`SYSCALL` does not switch stacks. The kernel must do it, which on Linux is
`swapgs` plus a `gs:`-relative load; KernRift's assembler has neither segment
prefixes nor an absolute memory load. An interrupt gate switches via
`TSS.RSP0`/IST **in hardware**, so there is nothing to express.

The reasoning stands, with one honest asymmetry: it rests on "the assembler
cannot do X", and the assembler also cannot do `int imm8`. Both designs need the
raw-hex escape hatch — but `int 0x80` needs it for two bytes in the *program*,
where `SYSCALL` would need a stack switch in the *kernel* on every entry.

*(Since superseded as a constraint: KernRift `bab664c` added `sysret`/`sysretq`
and `bb19189` GS-relative absolute moves, and the x86_64 `SYSCALL` fast path
shipped beside `int 0x80` in `73f4c2b` — see "The SYSCALL fast path" below.)*

## Assembler reality

Verified in `KernRift/src/codegen.kr`: `iretq` (10042), `syscall` (10047 —
permitted under `--target=none`; only the *builtin* path is refused, 619-623),
`lgdt [rax]` (10073), `invlpg [rax]` (10075), `sidt [rax]` (10077), `ltr ax`
(10080), `swapgs` (10081), `mov <reg>, [rsp+imm]` (9950, a **load** only),
`mov cr*`, `rdmsr`/`wrmsr`, push/pop reg, `call`/`jmp` reg.

**Absent, and load-bearing:**

- **`int imm8`.** Only `int3` exists (9856, `0xCC`). The single most important
  instruction in this design — the one the *program* executes — has no
  mnemonic. Reachable via the raw-hex path (9818-9846) as `asm { "0xCD 0x80" }`,
  or add the mnemonic: two lines, the same shape as the `call <reg>` form added
  in `b9309fe`. Prefer adding it. *(Added since: KernRift `4d3e5c0`, `int 0xNN`;
  the program side now assembles `int 0x80` directly.)*
- **A store-to-memory form.** There is no `mov [rsp+imm], reg`, so the return
  value cannot be written over the saved `rax` slot. **Fix needing no new
  form:** order the epilogue so `rax` is never popped — the handler's return
  value is already in the right register.
- **`sgdt` and `str`.** No way to read back GDTR or TR from inside the guest, so
  "the GDT/TSS loaded" has **no non-vacuous direct assertion**. Under the
  project's mutation-testing standard the only honest checks are behavioural: a
  successful ring-3 entry, and a #GP on a ring-3 `out`.

## Stage 1a — descriptors and the trap

### GDT

Selectors, with the **RPL that must actually be loaded**:

| selector | entry | loaded as |
|---|---|---|
| `0x00` | null | — |
| `0x08` | kernel code, DPL 0 | `0x08` |
| `0x10` | kernel data, DPL 0 | `0x10` |
| `0x18` | user data, DPL 3 | **`0x1B`** |
| `0x20` | user code, DPL 3 | **`0x23`** |
| `0x28` | TSS (16 bytes, two slots) | `0x28` |

`iretq` to ring 3 with `CS = 0x20` (RPL 0) against a DPL-3 descriptor is #GP,
not a ring transition. The RPL is not decoration.

Encodings, written out because the only failure mode is a silent triple fault:

- kernel code `0x00AF9A000000FFFF`, kernel data `0x00CF92000000FFFF` — these are
  byte-identical to what the boot stub already loaded (`main.kr:2716-2717`).
  Keeping indices 1 and 2 unchanged is what lets us skip a CS reload, and there
  is no far-jump or `retfq` form in the assembler to do one with. The layout is
  therefore **not** free to change.
- user data `0x00CFF2000000FFFF`, user code `0x00AFFA000000FFFF`.
- **TSS descriptor.** Low qword: `limit[15:0]=0x67` | `base[23:0]<<16` |
  `0x89<<40` | `base[31:24]<<56`. `0x89` is P=1, DPL=0, **S=0**, type **9**
  (available 64-bit TSS). High qword: `base[63:32]`, **upper dword zero** —
  those bits are reserved and non-zero is #GP. S=1, or type `0xB` (busy), is a
  triple fault with no output.
- `ltr` requires the descriptor be **available (9)**, not busy; `ltr` itself
  sets it busy. So install is **once-only and enforced**, or the type byte is
  rewritten to 9 before each `ltr` — otherwise a second install takes #GP.

**KernRift precedence hazard.** `std/x86.kr:184` records that `&` binds *tighter*
than `<<` and `+`. Every field above is mask-then-shift, so
`base & 0xFFFFFF << 16` parses as `base & (0xFFFFFF << 16)` and yields a garbage
base — a triple fault from correct-looking code. Parenthesise every field.
Scalar `static` initializers *do* const-fold (docs/KERNRIFT_GAPS.md G7); these
constants are literals by choice, not by force. Static **array** initializers are
the ones that get silently dropped.

`lgdt [rax]` loads the GDTR from a 10-byte pseudo-descriptor (limit u16, base
u64) that must be built in memory first.

### TSS body — 104 bytes, and the field everyone forgets

| offset | field |
|---|---|
| `0x00` | reserved u32 |
| `0x04` | **RSP0** |
| `0x0C` / `0x14` | RSP1 / RSP2 |
| `0x1C` | reserved u64 |
| `0x24` … `0x54` | **IST1** … IST7 |
| `0x5C` | reserved u64 |
| `0x64` | reserved u16 |
| `0x66` | **I/O map base = `0x68`** |

The I/O map base is the whole ball game. If it is **≤ the segment limit**, the
CPU reads permission bits *out of the TSS body*, and a zero bit means
**allowed**. A zeroed `u8[104]` with limit `0x67` gives base 0, so the CPU treats
bytes 0..0x66 as a bitmap covering ports 0x000–0x337 — nearly all zero. Ring 3
would get the PIC (0x20/0x21), PIT (0x40-0x43), PS/2 (0x60/0x64), CMOS, ATA and
the UART (0x3F8). Nothing faults, every acceptance test passes, and the
isolation claim is simply false. Base `0x68` > limit `0x67` means *no bitmap*.

**Acceptance (non-vacuous):** a ring-3 `out dx, al` to port 0x80 takes #GP,
proven real by setting the base to 0 and watching it succeed.

### RSP0 and IST1 — not the kernel stack

`RSP0 = 0x3F0000` (the kernel stack top) is **wrong and destructive**. While the
program runs, the kernel's own ring-0 continuation is live on that stack:
`cmd_run` (kernel.kr:1085) → `svc_run_program` → `svc_trampoline`, whose saved
callee-saved registers and return address sit at the `r13` parked at
`core/arxsvc.kr:308`, and which `svc_exit_asm` (core/arxsvc.kr:331-341) depends on
byte-for-byte. IRQ0 is unmasked (`timer_init` calls `sti()`, kernel.kr:1868), so
the first tick after entering ring 3 would push at `0x3EFFF8` and run
`irq0_handle` straight down through those frames — the exact corruption the TSS
exists to prevent.

- **RSP0** — **BUILT, and not the way this section proposed.** The plan was to
  capture the trampoline's own RSP immediately before the drop, which is sound
  (an interrupt would push *below* the suspended frames, not over them) but has
  to be redone on every launch. What shipped is a **dedicated 16 KiB
  `rsp0_stack`** in `core/gdt.kr`, with a guard word and `gdt_rsp0_intact()`,
  set once in `gdt_init`. Same shape as IST1's stack and for the same reason;
  one store at init instead of one per launch, and a bounded, checkable depth.

  **This field was left at 0 through the whole of the first ring-3 milestone.**
  The `int 0x80` gate names IST1, so the trap path was fine and got all the
  testing; RSP0 is what *every other* ring 3 → ring 0 transition uses, which
  means every fault **and every timer tick**. A ring-3 program that ran longer
  than 10 ms died on the first IRQ0 — `#PF` → `#DF` → shutdown, with no output
  at all, because reporting a fault also needs a stack. `ring3test` survived it
  by finishing in three instructions. `ring3spin` (536 M iterations, 139 ticks)
  is the row that now covers it.
- **IST1** needs **its own stack**: a `static u8[N]` with a 16-byte-aligned top,
  sized for the deepest syscall (the ArFS write paths). IST does not back RSP0
  up; it *replaces* it for that vector. There was exactly one kernel stack in
  this system when this was written, and the previous revision allocated no
  second one. **BUILT:** `ist1_stack` (16 KiB, guard word, `gdt_ist1_intact()`)
  in `core/gdt.kr`, beside `rsp0_stack`.
- **#DF and NMI** get IST slots *distinct* from IST1, or a fault taken while on
  the IST1 stack overwrites the frame that would have diagnosed it.

### The gate and the entry stub

Vector `0x80`, interrupt gate (clears `IF` on entry), **type byte `0xEE`** —
`std/idt.kr:68-69` defines only `0x8E`/`0x8F`, so a DPL-3 constant must be
added. IST 1.

The stub is modelled on `irq0_stub` (kernel.kr:1829-1862): `@naked`, push the
GPR set, call an ordinary KernRift handler, pop, `iretq`. Arguments are read
from the pushed frame with `mov <reg>, [rsp+imm]`, as `isr_common` reads its
vector (std/idt.kr:243-254). **`rax` is not popped**, so the handler's return
value survives without a store form.

Confirmed: `std/idt.kr:230-232` is correct that 64-bit mode pushes SS:RSP
**unconditionally**, so the `0x100/0x108/0x110` offsets hold unchanged for a
ring-3 entry.

Caution: that stub pattern is validated at **zero** call arguments, and
`isr_common` at three. A syscall handler needs five or six marshalled inside a
`@naked` body with no frame, and kernel.kr:1826-1828 already warns the design
assumes KernRift emits nothing but the call. Any spill to `[rbp-N]` with `rbp`
unset is silent corruption. **Disassemble the built stub as an acceptance item.**

### ABI

| register | meaning |
|---|---|
| `rax` | syscall number in, return value out |
| `rdi`, `rsi`, `rdx`, `r10` | arguments 1–4 |

`r10` rather than `rcx` so the ABI is already `SYSCALL`-shaped if we migrate.
The twelve operations are the twelve service slots, numbered 1–12 in slot order.
Number 0 is reserved and rejected, so a zeroed `rax` fails loudly.

### Stage 1a acceptance

1. The machine boots and the shell works.
2. All twelve services work through the trap; `krc` still self-hosts to
   `f2f3a5582372a74b`.
3. Disassembly of the entry stub shows no frame-relative spills.
4. Console throughput measured before and after — see "Cost".

## Stage 1b — ring 3 and the arena

### Page attributes are an AND across all four levels

Setting `U` only on the leaf PDE does nothing. Verified: the boot stub writes
`PML4[0] = 0x2003` and `PDPT[0] = 0x3003` (main.kr:2614-2621), and
`ar_mm_map4g` writes `pdpt + gib*8 = pd | 0x03` (kernel.kr:61) — **no U bit at
any upper level**. Implemented as the previous revision wrote it, the first
instruction fetched in ring 3 takes a #PF.

`PML4[0]` and the covering PDPTE must also get bit 2. That is safe because the
leaf PDE still gates every individual kernel page. Flush with
`write_cr3(read_cr3())` (the existing idiom, kernel.kr:64) or `invlpg [rax]`.

### The arena is in a page directory this kernel never builds

`AR_HEAP_BASE = 0x2000000` (32 MiB, kernel.kr:43) is inside **GiB 0**, whose PD
is `PD@0x3000`, built by the boot stub (main.kr:2621-2639) and touched by no
ApexRift code. `ar_mm_map4g` fills only PDPT[1..3] (kernel.kr:50-65), so setting
`0x87` in the PDs it builds does nothing for an arena carved near the heap.

Either edit `PD@0x3000` directly (index = `phys / 0x200000`), or place the arena
above 1 GiB — which forces `-m` ≥ 1 GiB and breaks the 128 MiB default.

### Arena sizing

Image + stack + **program heap**. `docs/SELF_HOSTING.md:15` measures krc
compiling krc at **~42 MB peak**; the image is 1.17 MB and the stack 1 MiB. The
previous revision's "image plus stack plus a margin" understated the requirement
by roughly 20×, against the acceptance criterion that krc still self-hosts.

The arena is carved from RAM before `ar_heap_init` (kernel.kr:301), and
`bdram_init` sizes the ramdisk as `ar_heap_len / 4` (core/blockdev_ram.kr:44), so a 48 MiB
arena silently shrinks the ArFS volume by 12 MiB.

Correction to the previous revision: `ar_mm_init` (kernel.kr:290-302)
establishes exactly **one** region today. The ramdisk is not a carved region —
`bdram_init` does `bd_base = alloc(want)` out of `ar_heap` (core/blockdev_ram.kr:71). The
arena is the *second* region, and the first thing here that is not heap.

### Five allocation sites, not three

| site | what |
|---|---|
| `core/arx.kr:298` | the loaded ARX image |
| `core/arxsvc.kr:345` | the 1 MiB program stack |
| `core/arxsvc.kr` `svc_mem_alloc` | the program heap |
| `kernel.kr:1090`, `1092` | **cmdline and progname buffers** |
| `core/arxsvc.kr:186` | **the services table itself** |

The fourth is the sharpest. `svc_set_cmdline`/`svc_set_progname` receive
pointers into `pbuf_arr`, a `u8[320]` **local of `sh_try_path`**
(kernel.kr:1056-1057) — the kernel stack. And the shim does not merely read it:
`shim_build_argv` writes `store8(p, 0)` to split the line in place
(tools/krc_shim.kr:143). So `krc x.kr` from ring 3 is a ring-3 **write to the
kernel stack**, on the very command Stage 1b's acceptance requires. These must
be copied into the arena.

### The guest-side rewrite is half the work

The services table is handed to the program (kernel.kr:1097) and the shim
`call_ptr`s **kernel code addresses** out of it. Under ring 3 that cannot work,
so every guest program moves from `call_ptr`-through-table to `int 0x80`:
`tools/krc_shim.kr`, `tools/svc_prog.kr`, `tools/svc_exit_prog.kr`, both
generators, and both committed fixtures. It must also decide what
`ARX_FLAG_SERVICES` and the entry argument now mean. This is comparable in size
to the kernel-side work and must be budgeted as such.

### Ring 3 makes `proc_exit` mandatory — **answered with a thunk instead**

It genuinely is mandatory as written: entry is by `iretq`, so a program that
returns pops whatever the user stack holds. Measured, with an empty stack:
`#PF err=0x5 rip=0x0`. The kill was correct and the shell survived, but "your
program returned" is not a page fault.

`ring3_run` pushes a 12-byte arena thunk (`mov rdi, rax` / `mov rax, 9` /
`int 0x80`) as the return address, so a returning program exits with its return
value exactly as in ring 0. It also fixes the entry alignment, which was wrong:
SysV wants `rsp = 8 (mod 16)` at entry because a call pushed a return address,
and entering with a 16-aligned stack and nothing on it gave 0 (mod 16).

The original text follows.


`svc_trampoline` returns via `call rbx` / `mov rsp, r13` / `ret`
(core/arxsvc.kr:313-322). Ring 3 cannot `call` into ring 0, and a ring-3 `ret` off
the end of a program pops a user-stack word and jumps to it.
`tests/fixtures/arx_e2e_fixture.kr:84` ends with `return 4168`, and `tests/fixtures/arx_svc_fixture.kr` has no
`proc_exit` at all — both would die on a garbage address.

Push a sentinel return address on the user stack: an unmapped arena guard page,
or a 2-byte `int 0x80` exit thunk resident in the arena. Then fix both fixtures
and their generators.

### Entering ring 3

Push `SS=0x1B`, `RSP`, **`RFLAGS=0x202`**, `CS=0x23`, `RIP`, then `iretq`. Each
value goes into a register first (no `push imm`).

`RFLAGS` must be `0x202`: bit 1 is reserved-set and **IF=1**. With `RFLAGS=0`
the program runs unpreemptable, `tick_count` freezes so `svc_time_ns`
(core/arxsvc.kr:243) reports a stopped clock, and PS/2 input dies for the duration of
a `krc` run.

### `dealloc` and the confused deputy

`dealloc` (kernel.kr:283-288) is `store64(p - 16 + 8, 0)` with **no range
check**. `cmd_run` does `dealloc(arx_last_base())` (kernel.kr:1101) and the same
call appears at `core/arx.kr:441, 540, 594, 630, 671` — six sites that would each
write below an arena pointer and leak the allocation.

More importantly: "a program that frees a kernel pointer no longer corrupts
`ar_heap`" is **not delivered by the MMU**. The program does not write kernel
memory; it *asks the kernel to*, through `svc_mem_free` → `dealloc`
(core/arxsvc.kr:161-165). The range check therefore applies to **every pointer-typed
argument, `free` included** — not only to buffers, as the previous revision
said. `dealloc` gains a base/end guard.

The arena allocator is also a **second instance**: `ar_heap_try` /
`ar_heap_fit` / `ar_heap_coalesce` (kernel.kr:130-247) are hard-wired to the
`ar_heap_base`/`ar_heap_end` globals, and `alloc`/`dealloc` are
`@builtin_override` — the global allocator for the whole kernel. `svc_mem_free`
cannot point at a different `dealloc` without dispatching on address range.

### Faults must not halt — **BUILT**

`isr_common` calls `idt_report`, which is `@noreturn` and ends in
`halt_forever()`, so the machine stopped. What was missing was not the handler
but somewhere to put it: the 32 stubs are assembled at run time inside
`std/idt.kr` and jumped straight to its own reporter.

Rather than fork the vendored stdlib or re-implement the 16-byte stub encoding
in a second repo, `std/idt.kr` upstream grew **`idt_set_common_handler(addr)`**
— it retargets the stubs and passing 0 restores the default. ApexRift's
`apex_fault_common` / `apex_fault_dispatch` (`core/arxsvc.kr`) meet
`isr_common`'s contract exactly: `@naked`, frame at `[rsp+0x100]`, and they read
**`[rsp+0x118]` — CS**, which the stock handler never looks at.

`cs & 3 == 3` decides, **not the vector**: every vector can arrive from either
level, and a `#PF` in the kernel is still a kernel bug that must stop the
machine. A user fault reports and calls `svc_proc_exit(0xF000 + vector)`, which
is the same `svc_exit_asm` unwind the voluntary exit uses — an involuntary exit
shares every byte of the voluntary one, so the two cannot drift.

Measured: `#PF err=0x7` (present + write + **user** — the target is the kernel
heap, so the U/S bit is the only thing refusing it) → exit 61454; `#GP err=0x0`
from a ring-3 `out` → exit 61453; heap word unchanged; shell alive after both.

### SMEP, and why not SMAP — **BUILT, and it did not cost nothing**

`CR4.SMEP` (bit 20) is set, so ring 0 can never execute arena pages.

**"Costs nothing; the kernel never does" was wrong about this tree**, and it is
worth leaving the claim visible next to what measuring it produced. The kernel
executed arena pages routinely: every `call_ptr(entry)` in `arxtest` and every
ring-0 `run` entered a loaded image, and loaded images are in the arena because
that is where the loader puts them. Setting the bit and booting gave

    EXCEPTION 14 (#PF) err=0x11 rip=0x2101000

at the first of those call sites — bit 0 present, bit 4 instruction fetch, no
user bit, which is the CPU naming SMEP exactly. So SMEP was not a free line; it
required every arena payload to move to ring 3 first, and it is the reason `run`
is now ring 3 by default rather than that being a separate decision.

The feature check is not optional: bit 20 is **reserved** on a CPU without SMEP
and writing a reserved CR4 bit is `#GP`, at boot, with no way to say why. CPUID
leaf 7 subleaf 0 EBX bit 7 gates it, and CR4 is read back afterwards — a model
that advertises the feature and ignores the bit would otherwise leave the kernel
believing in a protection it does not have.

QEMU's default CPU does **not** advertise SMEP, so the gate measures both arms:
the default model must report `unsupported by cpu` and `-cpu qemu64,+smep` must
report `on`. A single-arm test would have reported "unsupported" forever and
exercised nothing.

`run0` is the canary and stays for that reason: under `+smep` a CPL-0 entry into
an arena image is refused by hardware, and the machine halts, as a fault at CPL
0 must.

**SMAP must stay off.** `svc_f_read` writes user buffers and there is no
`stac`/`clac` form in the assembler.

### Stage 1b acceptance

Each shown non-vacuous by breaking its raise site:

1. **DONE.** `krc` self-hosts from ring 3, byte-identically — and the
   self-compile, not the 34-byte file the ring-0 script uses. krc at CPL 3
   compiled its own 75 362-line / 3.26 MB source and produced
   `e0acc2582e38fea8`, 1 205 200 bytes: the same container the host compiler
   builds from the same input, and the same one the ring-0 run produces in the
   same boot. 45 310 traps arrived stamped CPL 3 by the CPU; the ring-0 control
   read exactly 0. `tools/selfhost-ring3.sh`, and hard gate section 5.

   The hash in the original text (`f2f3a558…`) predates the reorganised tree.

   Shown non-vacuous by forcing `run3` down the ring-0 branch: it still returns
   the right exit code — which is why the exit code is not the assertion — and
   the counter reads `(NEVER TRAPPED FROM RING 3)`.
2. **DONE.** A program dereferencing a kernel address faults, is reported, and
   the shell survives — `ring3fault pf`, six gate rows. Shown non-vacuous by
   inverting the CPL test to `cs & 3 == 0`: the fault then reaches the stock
   reporter, prints `EXCEPTION 14 (#PF)`, and the machine dies.
3. **DONE.** A ring-3 `out` takes #GP — `ring3fault gp`, err 0x0.
4. **DONE.** `tools/hostile_prog.kr` makes **six** attacks against the **five**
   pointer-taking service entry points — `con_write`, `f_open`, `f_read`,
   `f_write`, `mem_free`, with `con_write` attacked twice — from CPL 3 with
   `0x400000`, the kernel's own image, present and writable, so the refusal is a
   decision rather than an accident of being unmapped. Every attack has a
   control differing only in the pointer. All-refused is exit `40960`; run in
   ring 3 and ring 0 alike, because "refused by code" means the guards are range
   checks and not a side effect of privilege.

   This said "all seven pointer-taking entry points" for as long as the program
   has existed. There are five, and six attacks against them: the failure bits
   are 16, 128, 256, 512, 1024 and 2048, which is countable from the source and
   was never seven. The number was load-bearing by the time it was found —
   a later task took "seven refused calls" from here as the expected count of
   ring entries the program should produce.

   Non-vacuity is unusually precise. Making `svc_ptr_ok` return 1 gives exit
   `43664` = 40960 + 2048 + 512 + 128 + 16, with the leaked kernel bytes printed
   on the console: exactly the four attacks routed through it. The path-open and
   `free` bits stay clear, because those are `svc_path_ok` and `svc_mem_free`'s
   own guard — three mechanisms, and the mutation flips only its own.

   **And each of the six now leaves an entry in the crash record**, kind 4, with
   the offending pointer as the argument: four `182`, one `183`, one `241`. The
   sixth had no code at all until then — `arena_free` refused the pointer by
   returning 0, which is also what freeing a null pointer returns.
5. **DONE, and it uncovered an older bug.** Nothing reclaimed a
   program's arena allocations when it exited, so a program that did not free
   leaked everything it took for the rest of the boot. krc peaks near 42 MB: the
   FIRST self-compile in a boot succeeded and the second died with the
   compiler's own out-of-memory exit — in ring 0 exactly as in ring 3, so this
   long predates the privilege drop and was never about it. `arena_reclaim`
   sweeps the arena on exit, keeping the four kernel-owned objects that live
   there (program stack, cmdline, progname, ring-3 exit thunk). It is called
   from the **launchers** — `ring3_run` and `svc_run_program` — and not from
   their callers. It started in `cmd_run`, which worked and was fragile in a way
   worth naming: teardown belonged to whoever remembered to ask for it, and the
   `arx_run_payload` path never did. A launcher that forgot would leak a whole
   program's allocations with no symptom until some later run died of
   exhaustion, which is precisely how the original bug presented. `arena in use`
   now returns to its 1 MiB baseline after every program, asserted three times
   in `selfhost-ring3.sh`.

   The hostile-program half is the literal item: `fstest` and `errtest` run
   *after* two attack runs, in the same boot, and both count blocks and inodes
   and require them restored. That is what turns "the attacks returned 0" into
   "the attacks changed nothing" — a refusal that still consumed a handle, or a
   `free` that marked a block and then bailed, returns 0 and fails there. The
   arena is checked at its baseline in the same session.
6. **DONE.** `mem` reports the arena separately, with `arena user-acc` and
   `kernel user-acc` read back from the page tables.

Not on the original list, and found while building #2 — **interrupts must
survive a program exit.** `proc_exit` unwinds with `ret`, never `iretq`, so the
IF the interrupt gate cleared was never restored and the kernel ran with
interrupts off from the first program exit onward. The suite could not see it:
the shell is driven over a polled serial line. `svc_exit_asm` now takes the
launcher's RFLAGS and ends `push rcx / popfq / ret`.

## Cost

`int 0x80` is ~150–300 cycles with the CPL change and IST load, against ~5 for
the then-current indirect call — not the "~50 cycles" the previous revision claimed
by comparing against `SYSCALL` instead of against what we did then.
`tools/krc_shim.kr:50,56` writes console output **one byte at a time**, and
acceptance #1 is wall-clock sensitive. Either buffer console output guest-side
in the same change, or state the expected regression and measure it.

*(Correction: those two lines were `shim_put_hex`, the shim's diagnostic hex
printer, not its console path. The shim's `write` has always passed the whole
buffer in one call — `call_ptr` then, one `SYS_CON_WRITE` trap through `int
0x80` since 9f66fb9 — so ordinary output costs one trap per `write`, and only
the hex printer goes a digit at a time. The `SYSCALL` fast path (73f4c2b) now
exists beside `int 0x80`.)*

## Error codes

The next free code is in `docs/ERRORS.md` (*Next free code*, 397 as of
`d9dd900`). This section said 175, then 238, for a long time after each stopped
being true — take the number from `ERRORS.md`, which is the source of truth, not
from here.

- **237 `E_FAULT_USER`** — **used.** A ring-3 program killed by a CPU exception.
- Since allocated: a pointer argument outside the caller's arena is **182
  `E_SVC_PTR_RANGE`** (paths **183**, frees **241**, `ea3a9b4`), and an
  exhausted program arena is **242 `E_ARENA_EXHAUSTED`**. Syscall number 0 / above the highest implemented is already answered
  with `0xFFFFFFFFFFFFFFFF` rather than an error code, which is what the guest
  programs' `_start` uses to prove the trap works at all.

## Later stages

- **Stage 2 — separate address spaces.** Per-process PML4, kernel high and
  supervisor-only. Needs a real page-table allocator; `ar_mm_map4g` is a
  one-shot identity map.
- **Stage 3 — process model.** PCB, per-process arena ownership, `exec`, `exit`,
  `wait`. This is what lets `kr` stop refusing `exec_process`.
- **Stage 4 — W^X.** **DONE.** The stack half came first; the per-segment half
  was blocked on the producer, not on us, until KernRift `4313e27`, and is
  enforced since `8d0cd0c`. `CR0.WP` followed in `095655a`.

  `EFER.NXE` is on (CPUID 0x80000001 EDX bit 20, with EFER read back after —
  bit 63 is *reserved* until NXE is set, and a reserved bit in a live entry is a
  `#PF` on every access, so enabling has to come first and marking must not
  happen at all if it cannot). The **program stack is no-execute**: a ring-3
  program that writes a `ret` onto its own stack and calls it gets

      fault: #PF err=0x15 rip=0x21fffa8  -- program killed

  bit 0 present, bit 2 user, bit 4 instruction fetch. The store succeeded and
  the fetch did not, which is the whole of W^X in four instructions. Shown
  non-vacuous by removing the marking: `stack: EXECUTABLE`, and the program
  exits 7 because the `ret` ran.

  This needed the stack to stop being an ordinary `arena_alloc`. Page attributes
  are per-page and this map is all 2 MiB pages, so a stack sharing a page with
  the code that runs from it cannot be marked no-execute without marking that
  code no-execute too. It is now the arena's **first 2 MiB page**, reserved by
  `arena_heap_init` and never handed out — still user-accessible and still
  inside `ar_arena_contains`, because programs pass stack addresses to syscalls
  constantly. Only the allocator's ownership changed, which is why
  `arena in use` now reads 0 between programs instead of 1024 KiB.

  **Per-segment W^X is enforced.** It took a change on both sides.

  The producer was the blocker, not the MMU. `--emit=arx` emitted ONE segment
  marked R-X over the whole payload, writable statics included, so honouring the
  flags faulted krc on its first instruction — the shim assigns `cli_argc`
  before anything else. KernRift `4313e27` takes the same page boundary before
  the statics that `--emit=uefi` already took for `.text`/`.data`, and emits two
  segments:

      krc.arx  seg0 R-X 0x124000 @0   seg1 RW- 0x1538 @0x124000

  The loader side needed **4 KiB granularity**, since segments are page-aligned
  but not 2 MiB-aligned. `ar_mm_split_2m` refines a PDE into 512 PTEs carrying
  the same mapping and the same attributes — U and NX included, because a split
  that dropped either would silently re-permit the page while looking like a
  no-op. Tables come from a pool sized at one per 2 MiB of arena (123 for
  246 MiB) and allocated from the kernel heap on first use: a static array would
  add half a megabyte to a 959 KiB image, and a split is never undone, so the
  worst case is known at boot.

  `arx_release` restores RWX before freeing. Not optional despite `CR0.WP` being
  clear (measured): WP exempts the **kernel** from read-only, not ring 3, and it
  is ring 3 that writes there next.

  Both directions are tested, and each has a control:

      ring3fault nx     writes a `ret` to its stack and calls it
                        -> #PF err=0x15  (present, user, instruction fetch)
      run /bin/selfwrite  stores a nop into its own code segment
                        -> #PF err=0x7   (present, write, user)

  The controls carry these rows. `SELFWRITE` must print, or a launch that failed
  before the first instruction would look like a refused write; and `4242` — the
  exit *after* the store — must be absent, or the write landed. Non-vacuity
  measured by replacing the loader's flag application with `(1, 1)`: the fault
  disappears and `run: exit=4242`.

  **The strongest evidence is the self-compile.** krc reproduces the host
  compiler byte-for-byte from ring 3 with its code read-only and its statics
  writable — `1126eb67f9303165`, 1209656 bytes, 45324 traps from CPL 3. It
  writes statics constantly and reads string literals out of the R-X region, so
  a mistake in either direction stops the fixed point holding.

  Regenerating the committed fixtures was mandatory, not cosmetic: they were
  produced by the old compiler, declare R-X over memory they write, and that is
  exactly the lie enforcement catches — `arxtest` failed with `#PF err=0x7` at
  `e2e-rip-relative-result` until they were rebuilt.

  **`CR0.WP` is now set (2026-09-05).** `wp_init()` runs beside `smep_init()`,
  after paging, and reads CR0 back the way SMEP does -- turning "we asked for
  WP" into "WP is on", so a hypervisor that swallowed the write cannot leave the
  kernel believing in a protection it does not have. No CPUID gate: WP is
  architectural since the 486 and its bit is not reserved on anything this
  kernel runs on.

  Nothing else changed, and that was the point of how the two write-after-mark
  sites were written. `core/arx.kr` already applied segment permissions *after*
  memset and memcpy, and `arx_release` already restored RWX before the allocator
  could reach the block; both comments said in as many words that they would
  break the day WP was set. Neither did.

  **A green gate was no evidence at all, and this is the part worth keeping.**
  All 768 rows passed before the bit was set and after. That is not because the
  bit is idle -- it is because WP governs the KERNEL writing a read-only page,
  and every W^X row in the suite (`ring3fault nx`, `selfwrite`) is a *ring-3*
  write, which WP explicitly does not govern. So the change came with a command
  that makes exactly the missing store:

      wptest       the control, and it does not kill the machine. Maps a scratch
                   arena page read-only, confirms the mapping says so, then
                   clears WP, stores, and restores WP -- and the store LANDS.
                   Without that, a fault in the other direction could be a wrong
                   address or an unmapped page rather than WP doing its job.
      wptest yes   the same store with WP set:

                       EXCEPTION 14 (#PF) err=0x3

                   bit 0 present, bit 1 write, bit 2 user CLEAR. That cleared
                   bit is the whole claim -- a row matching only "#PF" would
                   pass on the ring-3 faults this suite produces in quantity.

  `wptest: STILL RUNNING` is asserted ABSENT, and it is the row that catches a
  WP that does not bind. Non-vacuity measured by commenting out the `wp_init()`
  call: `mem` reports it clear, the supervisor fault does not happen, and the
  STILL RUNNING line appears. That mutation is registered in `hardtest.sh`'s
  vacuity guard so it stays proven.

## Notes carried from review

- `std/idt.kr:88` documents `CS=0x18` under `--reset-vector`, which the new GDT
  assigns to *user data, DPL 3*. ApexRift only uses `-kernel`, so it does not
  bite here, but `std/idt.kr` is shared stdlib.
- `svc_proc_exit` unwinds past the IST frame without `iretq`
  (`svc_exit_asm`, now in `arch/x86_64/arxsvc_x86.kr`). Mechanically fine and self-recovering — IST reloads on
  next entry — but deliberate, and recorded so it does not read as a bug later.

## Queued: the syscall surface

The twelve calls in `sys_dispatch` (and, since SP1, the four trap-only UI services below) are the whole kernel interface, and they are
now reachable two ways: `tools/krc_shim.kr` concatenated after a program (which
also supplies argv), or `import "std/apexrift.kr"` for a program that does not
need argv. The numbers live in both files because the shim is concatenated and
therefore cannot import; `test.sh` asserts they agree.

What the ring-3 work forced, and where each landed. Two of these were still
listed as queued long after they shipped, which is the same defect this
document's header carries a warning about:

- **A fourth argument.** STILL QUEUED, and still not needed. `sys0`-`sys3`
  exist; argument 4 goes in `r10` rather than `rcx`, matching the SYSCALL ABI,
  so adding it is an entry-stub change rather than a rewrite of every call site.
- **Pointer validation.** DONE. `svc_ptr_ok` refuses any address not inside the
  caller's arena, sets `E_SVC_PTR_RANGE` and records the attempt; `svc_path_ok`
  does the same for paths and `svc_mem_free` for frees (`E_SVC_FREE_RANGE`).
  `test.sh` gates it from ring 3 — *"every out-of-arena pointer is refused, from
  ring 3"*, and separately *"and it really was ring 3"*.
- **The cmdline copy.** DONE. `svc_set_cmdline` and `svc_set_progname` copy into
  the ARENA, so the string a program is handed is memory the program is allowed
  to name — which is also what stops `shim_build_argv` writing NULs into a
  kernel buffer to split it in place.
- **`syscall_raw`.** Refused today. If it is ever granted, it becomes a second,
  unvalidated entry into the kernel beside the twelve.
- **Migration to `syscall`/`sysret`.** DONE on x86_64 (`73f4c2b`), as a second
  door beside `int 0x80` rather than a replacement — see the next section.
  `int 0x80` was chosen because the assembler had `int imm8` and no `sysret`.
  The register mapping above was picked so this stays an entry-stub change, and
  it did.
- **The UI services 13–16.** DONE on x86_64 (SP1 Plan B, Task B3). Trap-only:
  four rungs in `sys_dispatch_body`, `n == 13..16 → sys_ui(frame, n, a1, a2, a3)`,
  and nothing in the services table (`SVC_COUNT` stays 12). They run inside the
  same `svc_service_enter`/`leave` bracket as the twelve, so the timer never kills
  a program inside one; unlike the twelve they turn interrupts ON for their
  compositor ticks (`comp_irq_on` = `sti`) and OFF again before returning
  (`comp_irq_off` = `cli`), so `sys_ticks()` keeps time while an app waits and the
  return path runs masked as before (`docs/UI.md`). **Ring 0 is refused with
  407** (`E_UI_PRIVILEGED`): `sys_ui` reads the frame's CS before `comp_svc`, so
  a `run0` caller creates no surface, sets no IF and touches no compositor state.
  **407 is the `int 0x80` door's refusal.** The SYSCALL door synthesises its frame
  with `SEL_UCODE` and its `sysretq` always lands in ring 3, so a ring-0 caller
  through `syscall` comes back unprivileged instead (served as the ring-3 program
  it then is); the UI trap files use `int 0x80` only.

## The SYSCALL fast path (x86_64, 2026-09-25)

The same twelve services reached without an IDT lookup and without the CPU
writing an exception frame to memory. **`int 0x80` stays exactly as it is** —
this is a second door, and the ABI is unchanged because the trap path already
clobbers `rcx` for the same reason `SYSCALL` does.

### Why it is awkward, stated before the code

`SYSCALL` **leaves no free register and does not switch stacks.** `rcx` holds
the return RIP, `r11` the flags, `rax` the number, `rdi/rsi/rdx/r10/r8/r9` the
arguments — nothing is spare. The kernel arrives still on the **caller's**
stack, which it must not trust and must not push to. The trap gate has none of
this trouble: the CPU loads `rsp` from the TSS's IST1 entry before the first
byte of the handler runs.

So the entry needs somewhere to put `rsp` reachable with no register to spare,
which is what segment-relative addressing is for. GS-relative absolute moves had
to be added to KernRift for it — `swapgs` was assemblable and useless alone,
since it swaps the base and nothing could then address through it.

### The GDT already suited both instructions

Checked rather than assumed. `SYSCALL` takes CS from `STAR[47:32]` and SS from
that +8; `SYSRET` (64-bit) takes CS from `STAR[63:48]` **+16** and SS from that
**+8**. Intel forces RPL 3 on both; **AMD forces it on CS only**, and loads SS as
`STAR[63:48]+8` with the RPL bits as written. So the base must carry RPL 3
itself. With this tree's layout — null, KCODE `0x08`, KDATA `0x10`, UDATA `0x18`,
UCODE `0x20` — a `STAR` of `0x0013_0008_0000_0000` yields kernel `0x08`/`0x10`
and user `0x23`/`0x1B` on both vendors, which are `SEL_KCODE`, `SEL_KDATA`,
`SEL_UCODE` and `SEL_UDATA` exactly. **Nothing had to move.**

The first version used a base of `0x10`, which is right on Intel and in TCG and
x86emu (all three force RPL 3 on SS too). On an AMD Ryzen under KVM, SYSRET then
returned to ring 3 with SS `0x18` (RPL 0), and the next interrupt's `iretq`
faulted with `#GP(0x18)`. Found by `perf trapbench` on 2026-12-28 (branch
perf-mem); Linux uses its RPL-3 `__USER32_CS` as the base for the same reason.

### It synthesises the trap gate's frame

Rather than giving `sys_dispatch` a second layout to understand, the stub pushes
SS, RSP, RFLAGS, CS and RIP exactly where the CPU would have written them. The
fifteen register pushes then land at the same offsets, and `SF_RAX`, `SF_RDI`,
`SF_CS` and the IST check all keep meaning what they meant. One dispatcher, one
frame shape, no branch anywhere asking which door a call came through.

### Two things measurement corrected

**`SYSRET` returns to ring 3 unconditionally.** Unlike `IRET`, which returns to
the saved CS. So the trick that let `int 0x80` be tested before ring 3 existed —
`sys_call1` from kernel code — **cannot work here**: the kernel lands back in
user mode executing kernel text. The first attempt died with
`EXCEPTION 14 (#PF) err=0x15` at a kernel `rip`, and `0x15` is `P | U/S | I/D`
— an instruction fetch, from user mode, against a page that is present and
supervisor-only. The error code names the whole story. There is deliberately no
`sysfast_call1`.

**`SYSRET` does not consult the GDT.** It loads CS and SS from the MSR and
synthesises ring-3 attributes, which is most of why it is fast. Setting
`STAR[63:48]` to `0x18` points CS at the TSS descriptor's selector and the test
program **still exits 42**, because nothing reads that descriptor on the way
out — the wrong selectors only bite at the next interrupt, somewhere else
entirely. The `STAR user` gate row is therefore not decoration; it is the only
thing between a wrong base and a fault nobody can trace back.

### GS is put back by writing the MSRs, not by balancing the `swapgs`

`svc_proc_exit` **never returns** — it unwinds to the launcher. So when a
program exits *through* this door, the stub's closing `swapgs` is never
executed and GS is left swapped: the kernel holding the per-CPU base,
`KERNEL_GS_BASE` holding the user's `0`. The next entry's `swapgs` then hands
the stub a GS base of `0`, `mov gs:[0], rsp` writes to address zero, and the
machine resets. Measured: `ring3fast` twice in one session rebooted on the
second, which is how the gate's junk-argument pass found it.

Counting the swaps would be the wrong fix, and `svc_save_ksp` already says why
about a different resource — a balance you have to trust leaves the damage in
place for the *next* program, which is the worst kind of bug to chase.
`sysfast_gs_reset()` writes both MSRs at the **start** of every launch, so a
program begins from a known state whatever happened before it, including a
fault kill (which unwinds the same way).

| row | what it pins |
|---|---|
| a second `ring3fast` still exits 42 | GS survived the first program's exit |
| `ring3fast calls: 2` seen twice | and the second launch reached the dispatcher |

### What proves it

`ring3fast` runs a 25-byte ring-3 program that makes **two** calls, and the
count is the design: `svc_proc_exit` never returns, so a program that only
exited would prove the entry and say nothing about `SYSRET`. The first call is
`svc_time_ns`, which comes back.

| row | what it pins |
|---|---|
| `ring3fast exit: 42` | the return landed on the right stack at the right RIP |
| `ring3fast calls: 2` | both reached the **shared** dispatcher, by the counter the trap gate increments |
| `ring3fast user : 2` | the synthesised CS says ring 3 — the only row that reads it |
| `STAR kernel/user`, `LSTAR set` | read back from the MSRs, not echoed |

The `user` row exists because mutation found the hole: putting `SEL_KCODE` in
the synthesised frame changed **no other row**, while quietly recording a ring-3
program's calls as the kernel's own.
