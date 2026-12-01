# ARX modules — ApexRift's loadable kernel modules

Version 1. A module is an **ARX container with header flag bit 2 set and a
MODINFO table**. Everything else about the file — the payload, the two-segment
R-X / R-W split, the 4096 alignment, the checksum, the loader's validation order
— is `docs/ARX_FORMAT.md` unchanged, and this document only states the
differences.

Produced by `krc --emit=arxmod --mod-name=NAME --mod-abi=N [--mod-version=N]`.
Loaded by `core/module.kr` on top of `core/arx.kr`. Error codes 282–298 and 314
in `ERRORS.md`.

## A module is not a program, and the difference is the whole design

Everything below follows from one fact: **a module runs at kernel privilege,
inside the kernel's address space, and stays resident after the call that loaded
it returns.**

|  | Program (`--emit=arx`, `run`) | Module (`--emit=arxmod`, `insmod`) |
|---|---|---|
| Privilege | ring 3 / EL0 | kernel |
| Memory | the **arena** — user-mapped by construction | the **kernel heap** — not user-mapped |
| Pointers it passes in | bounds-checked against the arena on every call | not checked; it could reach the same memory without asking |
| Lifetime | the length of one call | until `rmmod`, or forever |
| If it faults | killed; the machine keeps running | it *is* the kernel |
| Services | 12 slots, a security boundary | 8 slots, a stable ABI |

So **every check that matters happens before the module is entered**, and that
is the shape of the whole implementation. The container's flags, its MODINFO
table, its ABI and its name are validated by `arx_load_image` while refusing is
still free. The descriptor the module returns is validated before a single
pointer out of it is ever called.

**The checksum is integrity, not authenticity** — the same sentence
`ARX_FORMAT.md` uses for programs, and it matters more here. A hostile module
forges it trivially. `insmod` is as privileged an action as writing to the
kernel's own memory, because it *is* that action — which is why a module must
now carry a valid Ed25519 signature from a trusted key while `modsig` is on,
the default (5be116a; see "Signatures" below). The filesystem has no permissions, so the signature is the
boundary.

## What the container adds

### Header flag bit 2 — `MODULE`

`ARX_FLAGS_KNOWN` becomes `7`. The loader compares the container's claim against
the caller's request (`arx_set_want_module`) and refuses a mismatch **in either
direction**, before any allocation:

- a program offered to `insmod` → **282** `E_MOD_NOT_MODULE`
- a module offered to `run` → **283** `E_MOD_IS_MODULE`

The first is the one that matters: it is the difference between untrusted code
from a user-writable filesystem running isolated and running as the kernel. The
second is harmless to the kernel and refused anyway, because a module entered as
a program reads the 12-slot program table as the 8-slot module table it expects
and calls whatever lies past the end.

This is also why `arxtest`'s "unknown flag bits are refused" row moved from bit 2
to bit 3. A row asserting that unknown bits are refused, written against a bit
that has since acquired a meaning, stops testing what its label says on the day
the meaning arrives. Both rows are kept now — an unknown bit and a known bit
meaning the wrong thing are different mistakes.

### Table kind 6 — `MODINFO`, and it is MANDATORY

| Off | Size | Field |
|---|---|---|
| 0 | 8 | `abi` — the kernel module ABI this was built against |
| 8 | 8 | `version` — the module's own version. Informational; the loader records and reports it and decides nothing on it |
| 16 | 8 | `reserved` — must be 0 |
| 24 | … | `name` — NUL-terminated, 1–63 characters, and it must terminate **inside the table** |

`MANDATORY` is the load-bearing half of the flag. New table kinds are added
without bumping `version`, so a loader that does not know kind 6 must **refuse**
this file rather than load a privileged image without checking what ABI it was
built against.

**Why the ABI lives in the container and not in the module's code.** The cheaper
design is for the module's own init to read the services table's version and
refuse. That check runs too late: the module is already loaded, already entered
and already privileged when it discovers it does not understand the kernel it is
talking to. A version the *loader* can read without executing anything is the
only kind that can refuse before that point.

**Why the name lives there too.** `lsmod` and `rmmod` have to be able to name a
module whose init refused, and a name that lives only in code the kernel
declined to run is a name nobody can print. The loader copies it out of the load
buffer *before* calling the entry, for that reason.

The name's terminator is checked, and that check is the load-bearing one in a
field that is the only variable-length thing in the format. Without it the
kernel copies from a producer-controlled offset until it happens to find a zero
— for a truncated file, an over-read of the load buffer.

### The segment table moves to 112

A module's directory has two entries, and the directory is contiguous from
`table_off`, so entry 1 occupies exactly the 24 bytes the segment table used to
start at. Emitting two entries and leaving the segments at 88 would put the
second directory entry on top of segment 0. A plain container is unchanged: one
table, segments at 88.

## The entry ABI

The container's `entry` **is** the module's init:

```
fn main(uint64 services) -> uint64      // returns a descriptor pointer, or 0
```

It is named `main` (or `_start`) because that is what the compiler requires of
any entry; for a module it is the init, and the name is the only cosmetic thing
in this document.

Returning **0 refuses the load** — the module's own decision, reported as
**291** `E_MOD_INIT_REFUSED`, with its image freed and any command it registered
first withdrawn. An init that registers three commands and *then* refuses has
left three live function pointers into memory about to go back to the allocator.

Anything else is a pointer to a **descriptor**, in the module's own image:

| Off | Field |
|---|---|
| 0 | `size` — ≥ 32. First, so the structure can grow without a second version number |
| 8 | `exit_fn` — `fn() -> u64`, or **0 for a module that cannot be unloaded** |
| 16 | `flags` — must be 0 in ABI 1 |
| 24 | `reserved` — must be 0 |

The descriptor is checked: wholly inside the module's image (**292**), and
`exit_fn` either 0 or inside it (**293**). Not because the module could not
corrupt the kernel directly — it can, it *is* the kernel — but because the
overwhelmingly likely cause of a bad descriptor is a mistake, and a mistake that
produces a named refusal is worth far more than one that produces a jump to a
wild address.

`exit_fn` returning non-zero **declines the unload** (**296**) and nothing is
torn down. A driver holding a device open has a better claim on that answer than
the shell does, and unloading it anyway would free the code that owns the device.

## The services table

Handed to the init in its one argument. **A different table from the program
one, deliberately.** The program table is a boundary: every pointer crossing it
is bounds-checked because the caller is untrusted. Nothing here is checked,
because a module could reach all of it without asking — same address space, same
privilege — and a check the caller can skip is decoration.

What this table *is* for is a **stable ABI**. A module that called kernel
functions by address would break on every rebuild.

| Off | Slot |
|---|---|
| 0 | `version` u32 = `MOD_ABI` = 1 |
| 4 | `count` u32 = **8** |
| 8 | `write(buf, len) -> written` |
| 16 | `puts(str) -> written` |
| 24 | `put_u64(v) -> written` |
| 32 | `put_hex(v) -> written` |
| 40 | `alloc(n) -> ptr` — 0 on refusal |
| 48 | `free(p) -> ok` |
| 56 | `register_command(name, fn) -> ok` — `fn` is `fn(args) -> u64` |
| 64 | `time_ns() -> u64` |

**Bump `MOD_ABI` when a slot moves or changes meaning.** Appending one does not
need a bump — that is what `count` is for, and a module checks `count` before
using a slot it needs. A module should check both, and the gate's module does.

Only two of these reach the embedder: `mod_host_write` and `mod_host_time_ns`.
Everything else is built on them here, once, so an embedder adds a console by
writing one function. That is not tidiness — there are two embedders, and the
handset's console is a framebuffer and a USB endpoint with two independent
sessions rather than a text grid. `core/module.kr` reaching for `kernel.kr`'s
`puts` would make it unbuildable for the phone, which is the mistake
`core/record.kr` was split apart to undo.

The same argument applies to memory: `arx_mod_alloc` / `arx_mod_free` are
supplied by the embedder, like `arena_alloc` already was. Reaching for `alloc`
inside `core/arx.kr` broke the build of six bare-metal witnesses that have no
kernel heap at all, the moment the module branch became reachable from them.

## Commands, and why the registry records an owner

`register_command` is what makes a module more than a resident blob. The owner
is recorded from `mod_initializing` rather than from anything the module says —
so a module cannot register a command in another module's name, and a
registration from outside an init is refused (**294**) rather than credited to
whichever module holds slot 0.

**Unloading withdraws the module's commands, and the order matters.** A command
left in the dispatch table points at memory the allocator has already handed
back; the next `insmod` reuses it and the shell then calls whatever landed
there. Withdrawal happens before the image is freed, and also on every failed
load.

The shell consults its built-ins first, then module commands, then the path.
That order is the policy: a module cannot shadow `rm` or `halt`, because
`register_command` does not consult the built-in list and being asked second is
the only thing stopping it. A module command *does* beat an executable of the
same name, because it was loaded deliberately and a file in the path may not
have been.

## Signatures: a module must be signed, a program need not be

A module is entered **at kernel privilege**, with the kernel's own service table
in its first argument, out of a filesystem the operator can write. The container
carries a `checksum`, but that is FNV-1a: invertible, so anybody who can edit the
file recomputes it in the same pass. Integrity was never the property that
mattered here.

So `mod_adopt` refuses a container with no valid signature (**E314**). A
*program* is a different question — the page tables and `svc_ptr_ok` stand behind
it — and may be unsigned. That asymmetry is the whole rule: the check is about
privilege, not about file format.

**The check is at adoption, not in the loader, and that placement is load-bearing
twice over.** `core/arx.kr` validates a container and reports whether a signature
was present and good; deciding whether that earns kernel privilege is a trust
question belonging at the boundary where a file becomes code. It is also the
first point at which the *slot* owns the image — `mod_refuse` frees what
`mod_prot_base`/`mod_prot_len` describe, and refusing before those are set leaks
the module's memory and leaves its pages read-only in the allocator's free list.
That is not hypothetical: refusing in `mod_load_image` made three later rows of
`modtest` fail on a registry that was no longer clean.

**Enforcement is a flag, for the reason Linux has `module.sig_enforce`.** An
operator may be building and loading their own modules before they have a key
story, and the alternative to a documented switch is people patching the check
out. `modsig on|off` reports and sets it; it defaults ON.

**The trust set is empty at boot and no key is compiled in.** The only signing
key this repository holds is published in `tools/arxsign.py`; shipping it as
trusted would make the check a formality any reader of the repo could satisfy.
`modkey add <64 hex>` installs one, and `modkey` lists them.

A runtime trust set is not a weakening in a system with one operator and no
accounts — whoever can type `modkey add` can already type `insmod`. What the
signature buys is that a module **file** sitting in a writable filesystem cannot
be swapped for another one and still load. A key compiled into the image would
additionally survive an attacker who can write the filesystem but not reflash;
that is the next step, not this one.

### The vectors

`modtest` runs the signature rows **first, at the shipped default**, because
every row after them loads a hand-built container that no runtime can sign —
there is no private key in the kernel and there must not be — so enforcement is
turned off for those and turned back on at the end. Four containers, all derived
from the same bytes by `tools/gen-modsig-fixture.py`, so the signature is the
only thing that differs:

| vector | expected |
|---|---|
| unsigned | E314, through `mod_adopt` — and again through `insmod` in the gate |
| signed by an untrusted key | E312, *not* E313: an unrecognised signer is not a forgery |
| one payload byte flipped, **checksum repaired** | E313 |
| a byte appended after the signature | E311 — the signature still verifies, only the "must end the file" rule can refuse it |

The repaired checksum is the point of the tampered vector: without it the row
failed with 155 (`E_ARX_CHECKSUM`) and proved nothing about the signature at all.

`tools/mutate_arxsig.sh` covers the three files the feature is split across.

## Limits

| | |
|---|---|
| Modules loaded at once | 8 |
| Registered commands | 16 |
| Module name | 63 characters |

## On the handset

`rmmod` on the phone runs the module's exit and withdraws its commands, and the
memory stays spent until the next boot: `arx_mod_free` gives nothing back, so
loading and unloading repeatedly will exhaust the heap.

That is a choice, no longer a side effect. `begonia_heap.kr` was a bump
allocator whose `dealloc` did nothing, and it is now `core/heap_core.kr`'s free
list, because the network stack allocates and frees per packet and a dozen
fetches used the whole heap. Module memory is kept out of that on purpose: an
address that is never reused cannot be handed to somebody else while a stale
function pointer still points at it.

## Testing

`modtest` loads a **real krc-produced module** out of RAM, uses it through the
kernel's own dispatch, and unloads it —
`tests/fixtures/mod_e2e_fixture.kr`, regenerated by
`tools/gen-modtest-fixture.sh`.

A hand-built payload could show that the loader validates, copies and enters. It
could not show that a module still *works* at an address the compiler never saw,
and a module leans on that harder than a program does: this one reads its
services table through a static, takes `fn_addr` of two of its own functions,
hands both to the kernel, and is called back through them long after its init
returned. Every one of those is a position-independent reference the loader has
to have got right.

The command it registers returns **its own call counter**, so the assertion is
that the module's code ran and its statics are where it thinks they are — not
merely that a pointer was callable.

Every refusal has a row, and the suite ends by sweeping the registry: after
thirteen deliberate failures, no slot may be in use and no command registered. A
refusal that leaked an image would otherwise leave a module the machine reports
and can never unload.

## What is deliberately absent

- **No compiled-in trust key.** Signing exists and is enforced by default
  (see "Signatures" above), but the trust set is empty at boot and filled with
  `modkey add`; a key compiled into the image is the next step.
- **No symbol resolution.** ARX kinds 2 (SYMBOL), 3 (STRTAB) and 4 (RELOC) stay
  reserved. `ARX_FORMAT.md` listed "Stage 2 — SYMBOL + STRTAB: named entry
  points, loadable drivers. Needs an ABI/naming decision." **This is that
  decision, made the other way**: a versioned service vtable rather than
  resolution by name. A module gets a stable, auditable, enumerable surface
  instead of the whole kernel's symbol table, and no linker has to exist. It is
  the `file_operations` pattern, and it is what a self-hosted system without a
  linker can actually verify.
- **No inter-module dependencies.** Modules do not call each other; each talks
  only to the kernel. Adding it means a symbol story, which is the point above.
- **No `modprobe`, no autoload, no dependency graph.**
