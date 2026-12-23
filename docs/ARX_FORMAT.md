# ARX — the ApexRift container format

Version 1. ApexRift's ELF analog: what the kernel parses to load and run a
program stored in ArFS. Implemented by `core/arx.kr`; error codes 147–168, 170,
175–176 and 311–313 in `ERRORS.md`.

Not to be confused with KernRift's `.krbo`, which is a *distribution* wrapper
holding one slice per target for a **host OS** loader to consume. ARX is the
thing our own kernel parses.

## Stage 1 scope

Load a static, position-independent program and enter it. No relocations, no
symbols, no dynamic linking — those were Stages 2 and 3, and the table directory
exists so they can be added without a redesign. Neither is pending: Stage 2 was
decided the other way and Stage 3 waits on a need (see "Stages 2 and 3" at the
end).

**No relocations is a deliberate consequence of the toolchain, not a shortcut.**
KernRift x86_64 `--emit=image` output is fully RIP-relative and runs at any
address, and `--load-addr` is reported rather than embedded. A load address is
chosen at run time by the allocator, so it is unknowable when the program is
built — position independence is what makes that safe. If a non-PIC backend ever
appears, the PIC flag turns it into a clean refusal rather than a mystery crash.

## arm64 and ADRP

arm64 is position-independent too, but **at page granularity, not byte
granularity**, and that difference is the loader's problem rather than the
compiler's. ADRP computes

```
Xd = (PC & ~0xFFF) + (imm << 12)
```

and the ADD that follows supplies the low 12 bits. The pair is therefore
correct only if the image sits at an address **congruent mod 4096** to the
layout it was built against. Offsets in this format are from the image base, so
that reduces to a single requirement: **the base must be 4096-aligned.**

The loader gets its base by rounding up to `align`, so the rule is expressed as
`align >= 4096` for `arch = 2`, refused with code 176. Sub-page `align` on an
arm64 container is not a near miss — every ADRP+ADD pair resolves to the wrong
page, with no fault and no diagnostic, just wrong data at a wrong address.

x86_64 has no equivalent rule; RIP-relative displacement is byte-granular and
any base works. This is the only place the two architectures differ in what the
loader must guarantee, which is why it is stated here rather than left to the
implementation.

Verified with `krc2`: arm64 `--emit=image` of the same source at load addresses
0x40080000 and 0x50080000 is byte-identical, and the output uses ADRP/ADR for
symbol references. (A begonia-style bare-metal kernel shows zero ADRP and many
MOVZ/MOVK instead — that is hardcoded MMIO constants, not absolute symbol
addressing, and says nothing about position independence either way.)

## Layout

All little-endian. All offsets from the start of the file unless stated.
**`entry` and `mem_off` are offsets from the image base, never absolute
addresses** — an absolute address would contradict position independence.

### Header — 64 bytes

| Off | Size | Field | Notes |
|---|---|---|---|
| 0 | 4 | `magic` | `7F 41 52 58` (`\x7FARX`) |
| 4 | 2 | `version` | 1 |
| 6 | 2 | `header_size` | 64. Validated `>= 64 && <= file_len`, a range not an equality, so a later version can grow it detectably |
| 8 | 2 | `arch` | 1 = x86_64, 2 = arm64 |
| 10 | 2 | `flags` | bit 0 = PIC, required. bit 1 = WANTS_SERVICES (Stage 1.5). bit 2 = MODULE (see [MODULE_FORMAT.md](MODULE_FORMAT.md)). **Bits ≥ 3 must be zero** — the loader refuses unknown bits rather than ignoring them |
| 12 | 4 | `table_count` | ≤ 32 |
| 16 | 8 | `table_off` | |
| 24 | 8 | `entry` | Offset from image base |
| 32 | 8 | `image_size` | ≤ 16 MiB |
| 40 | 8 | `align` | Power of two, ≥ 16. **≥ 4096 when `arch` = 2** — see "arm64 and ADRP" |
| 48 | 8 | `checksum` | FNV-1a over the file with these 8 bytes zeroed |
| 56 | 8 | `reserved` | Must be 0 |

### Table directory — `table_count` × 24 bytes

| Off | Size | Field |
|---|---|---|
| 0 | 4 | `kind` — 1 = SEGMENT, 6 = MODINFO, 7 = SIGTAB. 2 SYMBOL, 3 STRTAB, 4 RELOC, 5 DYNAMIC reserved |
| 4 | 4 | `flags` — bit 0 = MANDATORY |
| 8 | 8 | `off` |
| 16 | 8 | `size` |

### Segment entry — 40 bytes

| Off | Size | Field |
|---|---|---|
| 0 | 8 | `file_off` |
| 8 | 8 | `mem_off` — offset from image base |
| 16 | 8 | `filesz` |
| 24 | 8 | `memsz` — ≥ `filesz`; the tail is zeroed (bss) |
| 32 | 4 | `flags` — bit 0 R, 1 W, 2 X. **Enforced** as of the W^X work: the loader applies them per page after copying, and restores RWX on release. A producer that marks a segment R-X and then writes to it now faults. See docs/ISOLATION.md, Stage 4 |
| 36 | 4 | `align` — **reserved, must be 0** |

## MANDATORY is a producer obligation

A producer **MUST** set MANDATORY on any table whose omission would change
execution semantics. This is load-bearing, not advisory: Stages 2–3 add table
kinds *without* bumping `version`, so `version` cannot fence them and MANDATORY
is the only thing standing between a Stage 1 loader and a Stage 3 file. A
producer that leaves RELOC non-MANDATORY gets silently mis-loaded.

The fence covers new *kinds*, not a new directory-entry *shape*. Widening the
24-byte entry would make `table_count * 24` silently wrong, so that does require
a `version` bump.

## Loader order — normative

Several steps exist only to make the next one safe, so the order is part of the
format.

0. `file_len >= 64`, before reading any field.
1. magic, version, `header_size`, arch **is a value the format defines** (else
   175), PIC, `reserved`, `align` (including the arm64 page rule, else 176),
   `image_size`.
2. Cap `table_count`, then bounds-check the directory.
3. Walk tables: exactly one SEGMENT; unknown kind fatal only if MANDATORY.
4. Validate every segment: `filesz <= memsz`, file range inside the file, memory
   range inside `image_size`, per-segment `align == 0`, no memory overlap.
5. Validate `entry` lies inside an executable segment's **file-backed** bytes.
6. Verify the checksum.
7. **Refuse a foreign arch** — the container is valid but this machine cannot
   enter it (151).
8. Bound `image_size` against the largest free block.
9. Allocate `image_size + align`, round the base up.
10. Zero the whole image, then copy each segment.
11. Call `base + entry`.

Step 7 is deliberately **after** validation rather than folded into step 1.
Refusing early would be cheaper, but it would also mean the arm64 rules were
never exercised: an x86_64 kernel is the only machine there is, so validating a
foreign container to completion before refusing it is what lets `arxtest` cover
code 176 today instead of discovering on an arm64 port whether it was ever
right. It still precedes every allocation, so nothing is committed for an image
that cannot run.

### Bounds checks

Every bounds test goes through one function:

```
fn range_ok(uint64 off, uint64 size, uint64 limit) -> uint64 {
    if size > limit { return 0 }
    if off > limit - size { return 0 }
    return 1
}
```

**Both lines are required.** `limit - size` is u64 arithmetic: when
`size > limit` it wraps, and `off > <huge>` is false for every `off` including 0
— so the second test alone accepts a 100-byte file declaring a 2^63-byte
segment, which is then `memcpy`d. Measured: deleting the first line makes the
kernel die mid-copy.

### Allocation

`alloc` never returns 0 — on exhaustion it `hlt`-loops — so **"allocate, then
refuse on failure" is unreachable code**. The size must be bounded *before* the
call, which is why `ar_heap_largest_free()` exists. `ar_heap` also rounds with
`(n + 15) & ~15`, which wraps for `n > 2^64-16` and would return a 16-byte block
for an enormous request, so an unclamped attacker value must never reach it.

There is no aligned-alloc primitive; the loader over-allocates by `align` and
rounds up, and that slack is included in the budget check.

## Entry ABI

Zero arguments. The program is a zero-argument function returning `u64` — in
`rax` under SysV on x86_64, in `x0` under AAPCS64 on arm64. Callee-saved
registers are preserved by the callee. The loader guarantees a valid,
16-byte-aligned stack at the call (both ABIs require the same alignment), and
keeps no live state in caller-saved registers across it.

The single-`u64` return and the argument shape are identical on both arches, so
Stage 1.5's services pointer travels in `rdi` or `x0` respectively and nothing
else in this document changes with the target.

**The loader supplies the stack.** An ARX payload is built without
`--stack-top=`, so it carries no self-booting stub and has no stack of its own —
with one, the entry offset would point at the stub rather than the real function.

## Security posture

The file is untrusted input from a user-writable filesystem, parsed by a kernel
in the kernel, at kernel privilege — the loader sets up the isolation and so
cannot be protected by it, and a validation miss is memory corruption.

The checksum is **integrity, not authenticity**. A malicious file forges it
trivially. Authenticity is SIGTAB's job (kind 7, below; 5be116a). Do not
describe this field as a security boundary.

W^X **is** enforced. The loader splits 2 MiB pages as needed and applies each
segment's R/W/X per page; `arx_release` restores RWX before the memory goes back
to the allocator. This paragraph previously read "there is nothing to enforce it
with", which stopped being true once the kernel could split a page — and the
remaining blocker turned out to be the producer, which emitted a single R-X
segment over writable statics until KernRift 4313e27 split them.

## Testing

`arxtest` builds containers in RAM, writes them through ArFS and loads them
back — so Stage 1 needs no KernRift changes and the format can still move
cheaply. The happy-path payload is `mov eax, 0x5EED; ret`.

**What that proves, precisely:** the image is validated, allocated, copied,
entered, and its return value arrives. The payload contains no RIP-relative
reference, so a green `arxtest` is **not** evidence of position independence.
That is proved by real `krc --emit=arx` programs the gate builds and runs, and
by `krc` itself, an ARX that self-hosts byte-identically (docs/SELF_HOSTING.md).

## Stage 1.5 — the services table

A program built `--target=none` emits no syscalls, so it cannot do I/O at all.
With **flags bit 1 (WANTS_SERVICES)** set, the loader calls
`entry(services_ptr)` instead of `entry()`; the program's `@builtin_override`
shims route `file_open`/`file_read`/`file_write`/`file_close`/`file_size`,
`write`, `alloc` and `dealloc` through it.

**Programs no longer call through the table.** Since 9f66fb9 the shims reach
the same services by number through `int 0x80` (x86_64) or `SVC` (arm64) —
a ring-3/EL0 program can neither read nor call a table of kernel function
pointers. The loader still builds the table and passes it to a WANTS_SERVICES
entry, so the layout below remains the contract for its slots.

The flag is why the two entry shapes are safe together. Calling a
zero-argument entry with an extra argument is harmless on SysV; the reverse is
not, so a loader that cannot supply the pointer must **refuse** rather than
call and hope. That is also why unknown flag bits are rejected (code 170).

| Off | Slot |
|---|---|
| 0 | `version` u32 = 1 |
| 4 | `count` u32 = **12** |
| 8 | `con_write(buf, len) -> written` |
| 16 | `f_open(path, mode) -> handle` — 0 = failure; mode 0 read, 1 create/truncate; paths resolve from **root**, not the shell's cwd |
| 24 | `f_read(h, buf, len) -> n` |
| 32 | `f_write(h, buf, len) -> n` |
| 40 | `f_close(h) -> ok` |
| 48 | `f_size(h) -> bytes` |
| 56 | `mem_alloc(n) -> ptr` — 0 on refusal; pre-checks the heap because `alloc` never returns 0, it `hlt`-loops |
| 64 | `mem_free(p) -> ok` |
| 72 | `proc_exit(code)` — does not return; unwinds to the launcher |
| 80 | `cmdline() -> ptr` — the program's arguments, NUL-terminated, copied into the arena |
| 88 | `time_ns() -> ns` — monotonic time |
| 96 | `progname() -> ptr` — the basename it was invoked as, for argv[0], copied into the arena |

Every slot returns a value the caller can test: a program cannot read
`ar_errno`, which lives in the kernel's globals.

**Services 13–16 are trap-only, and the table does not grow.** The UI services
(`surface_info` 13, `present` 14, `event_wait` 15, `clock` 16; SP1, `docs/UI.md`)
are reached by number through `int 0x80` (x86_64) or `SVC` (arm64), never
through this table: `count` stays **12** and `SVC_COUNT` stays 12
(`core/arxsvc.kr`). They return **1 on success and a registry code otherwise**
(`event_wait` returns a count, or `(1 << 63) | code`), because the code is the
only thing that tells a program which refusal it hit. A **ring-0** caller
(`run0`) is refused with **407** (`E_UI_PRIVILEGED`) before any other check, by
`sys_ui` in `core/syscall.kr`: a UI app must be unprivileged. On arm64 only EL0
reaches the SVC dispatcher, so 407 cannot arise there.

**`proc_exit` (slot 72) does not return.** A slot reached from the program
would return to it by construction — it runs on the launcher's stack, entered
through a call — so a real exit needs the launcher's context saved and restored.
The launcher parks the kernel `rsp` in a callee-saved register for the normal
return *and* in a static for this path, because SysV says a callee **restores**
those registers before returning, not that it leaves them alone while running:
the register is readable once the program returns, and only the static is
readable from inside it.

A program that needs `exit` must check **`count >= 9`**, not merely the version.
v1 shipped 8 slots because this was unwritable until KernRift gained a
`call <reg>` inline-asm form; the assembler still has no memory operand and no
immediate arithmetic, so saved state lives in registers and the caller aligns
the stack.

The shim's own failures (version or count mismatch) are **returned from
`_start`**, not raised as error codes: the shim cannot reach `ar_errno`. 48879
means the version is wrong, 48880 too few slots.

**Isolation exists, on both architectures.** This section said the opposite for
a long time after it stopped being true, so the claims are listed rather than
summarised: the program runs unprivileged (ring 3 under SMEP on x86_64, EL0 on
arm64); it allocates from the **arena**, not the kernel heap, and `svc_mem_free`
refuses and records any pointer outside it; the volume bitmap is a static store
and moved out of the shared heap when a volume began outliving the machine; the
kernel's memory is unreachable from the program **by the page tables** (not
user-mapped on x86_64, `AP=00` on arm64); the R/W/X flags this format has always
carried are **enforced per segment** — text read-only, data no-execute; and a
program that faults is killed while the machine keeps running.

**What it is still not.** One address space and one arena: a privilege and
permission boundary, not a process model — two programs would share everything a
second process should not. (Preemption landed on both architectures in
September 2026 -- a program that loops forever no longer hangs either machine;
see the budget rule in ISOLATION.md.) And handle validation is still
not the security boundary — the page tables and `svc_ptr_ok` are. It remains the
difference between a clear refusal and a silent wrong-file operation.

## SIGTAB — kind 7, authenticity

| Off | Size | Field |
|---|---|---|
| 0 | 32 | `keyid` — SHA-256 of the 32-byte Ed25519 public key |
| 32 | 64 | `sig` — Ed25519 signature |

**The checksum is not this.** `checksum` is FNV-1a: it catches a truncated
download and nothing else, because FNV is invertible and anybody who can edit the
file recomputes it in the same pass. That is fine for a program, which runs
unprivileged behind the page tables. It is not fine for a **module**, which is
entered at kernel privilege with the kernel's own service table in its first
argument, out of a filesystem the operator can write.

**What is signed:** bytes `[0, sig_off)` **with the eight checksum bytes
zeroed** — the same normalisation the checksum itself uses. Both fields live
inside the region the other covers, so without one shared rule they would be
mutually circular. Zeroing costs a reader nothing they do not already know from
the checksum.

**The signature data must be the LAST bytes of the file.** That is a rule, not
tidiness: the covered region ends where the signature begins, so anything after
it would be inside the container and outside the signature. `sig_off + 96 ==
file_len` is checked, and a second SIGTAB is refused rather than last-wins.

**The key id is a hash of the key, not an index.** An index would make the
meaning of a signed file depend on the order of a table that changes between
builds. It also lets the verifier distinguish *"signed by a key I do not hold"*
(**E312**) from *"this signature is wrong"* (**E313**) — an operator reading a
log needs to tell a container signed with last year's key from a tampered one.

**Signing relocates the table directory; nothing else moves.** A krc container
puts its directory at offset 64 with the first table's data immediately behind
it, so the array cannot grow in place — but `table_off` is a header field and the
payload is page-aligned, so `tools/arxsign.py` moves the whole directory into the
padding with one more entry and every `off` and `file_off` keeps its value.
Growing the array in place would mean rewriting every offset in the file, which
is the kind of clever that produces a container that loads and is subtly wrong.

**Policy lives in `core/module.kr`, not in the loader.** `core/arx.kr` validates
the table and reports whether a signature was present and good; whether that is
enough to hand something kernel privilege is a trust question and is decided at
`mod_adopt`, the call that runs a module's init. Enforcement defaults ON and is
a flag (`modsig on|off`) for the same reason Linux has `module.sig_enforce`: the
alternative to a documented switch is people patching the check out.

**The trust set is empty at boot and no key is compiled in.** The only signing
key this repository holds is published in `tools/arxsign.py`, and shipping it as
trusted would make the check a formality any reader of the repo could satisfy.
`modkey add <64 hex>` installs one. A runtime trust set is not a weakening in a
system with one operator and no accounts — whoever can type `modkey add` can
already type `insmod`. What the signature buys is that a module *file* in a
writable filesystem cannot be swapped for another and still load. Compiling a key
into the image would additionally survive an attacker who can write the
filesystem but not reflash; that is the next step, not this one.

## Stages 2 and 3

- **Stage 2** — this said "SYMBOL + STRTAB tables: named entry points, loadable
  drivers. Needs an ABI/naming decision." **That decision was made the other
  way.** Loadable modules exist and use neither: kind 6 (MODINFO) plus a
  versioned service vtable, so a module gets a stable, enumerable surface
  instead of the whole kernel's symbol table and no linker has to exist. Kinds
  2, 3 and 4 stay reserved. See [MODULE_FORMAT.md](MODULE_FORMAT.md).
- **Stage 3** — RELOC + DYNAMIC: only needed if a non-PIC backend appears or
  programs link against each other.

Neither needs a header change; both are new `kind` values.
