# KernRift gaps ApexRift works around

ApexRift is written entirely in KernRift, so every place the language or the
compiler cannot express something becomes a workaround in this tree. Those
workarounds were scattered across file headers, each one rediscovered by
whoever hit it next. This is the register.

**The rule this file serves:** report a missing feature rather than work around
it silently. A workaround with no entry here is a bug in the process, not a
clever trick.

Each row says what was measured, where the workaround lives, and what verifies
it is still needed. Gaps are also filed upstream in the KernRift repo
(`docs/roadmap-next.md`); this file is the ApexRift-side view, because the
consequence — which files exist, and why they are shaped oddly — is ours.

**A gap is not a licence.** Read the builtin list first. The first version of
`tools/hostsys.kr` reached for inline asm, hit G1 and G2 below, and grew ~150
lines of raw-hex workaround plus a disassembling checker to guard the register
bet it created — when `syscall_raw(nr, a1..a6)` is a documented first-class
builtin that KernRift's own B-tree tutorial uses for exactly that purpose. Both
gaps were real and both stayed in this file; neither was ever the obstacle. They
used to carry a **NOT WORKED AROUND** marker for that reason, and the marker
mattered: a register of gaps that overstates its own necessity is an argument for
writing more asm. Both are now **fixed on the pin** (see the status table below),
which retires the marker without retiring the lesson — the ~150 lines were written
against a builtin that already existed, and no compiler fix could have prevented
that.

---

## Status, re-measured 2026-09-26

**Every entry below was re-tested against the pinned compiler rather than
re-read.** Nine changed status, and two were simply wrong. A register of gaps
that nobody re-measures becomes a register of folklore, and this one was
starting to: it was telling people to hand-expand constants the compiler folds,
and to hunt for a silent failure that now announces itself.

| | |
|---|---|
| **Fixed, on the pin** | G1 (`syscall` assembles, and `swapgs`), G2 (a wrong-width raw hex token is refused, not truncated), G4 (arm64 `in()`/`out()` constraints), G9 (no static cap — 20,000 compile), G11 (a late import is a clear error), G19 (`hvc`, and the arm64 gate now tests PSCI CPU_ON under QEMU) |
| **Was wrong** | G7 (static initialisers *do* fold — this cost real work), G24 (I asserted the static cap from memory; recorded rather than deleted) |
| **Narrower than recorded** | G3 (the per-arch raw-hex *width* rule refuses cross-arch hex in both directions), G12 (the freestanding case now refuses at compile time) |
| **Worse than recorded, fixed upstream** | G15 (the declared type was ignored entirely; now check C11) |
| **Fixed upstream, not pinned** | G6's message, G13, G20–G23 |
| **Closed at 50d7eedb** | G25 (LANGUAGE.md §4 documents the `/`, `%` and `>>` rules; `>>` now follows the LEFT operand only, #406) |
| **Still open and still true** | G5 (`clobbers` is advisory — re-verified from the emitted bytes, and the only entry a re-measure did not close), G8 (no address-of, though a one-element array is a clean workaround), G10 (a model citizen), G14 (retracted, not a gap), G26 (raw UTF-8 in a string literal is undocumented) |

The lesson is in G24 and G7 together: a claim about the compiler carried forward
instead of compiled is worth less than no claim at all, because it is acted on.
One `for` loop generating statics settled G9 in ten seconds.

---

## Inline assembly

### G1 — `syscall` is not a recognised x86_64 mnemonic — **FIXED, ON THE PIN**

    error: unrecognized asm instruction 'syscall'
      hint: use raw hex word instead

Measured 2026-08-31. **Re-measured 2026-09-26: `asm { "syscall" }` assembles**,
under the pinned compiler and KernRift HEAD, and so does `swapgs`. `sysret`
assembles too and is refused for a *different* and correct reason — "an assembly
return in a function that is not `@naked`" — which is the rule that stops a hand-
written return leaving without unwinding the compiler's prologue. The syscall
fast-path work in this tree is what drove those additions.

The reasoning below still stands on its own merits and is kept for it.

*Not worked around, because it does not need to be.* `syscall_raw(nr, a1..a6)`
is a builtin: `nr` in `rax` with arguments in `rdi rsi rdx r10 r8 r9` on x86_64,
`nr` in `x8` with arguments in `x0..x5` on arm64, with krc owning the lowering
and the per-target syscall-number tables documented beside it in `LANGUAGE.md`.
`tools/hostsys.kr` uses it and contains no assembly at all — which also makes it
portable in a way the asm version could never have been.

The gap still matters to anyone writing a bare-metal trap handler, where
`syscall_raw` is unavailable (`LANGUAGE.md` lists it as hosted-only). It is not a
reason to hand-assemble a syscall in a hosted program.

### G2 — a raw hex token of the wrong width is silently truncated — **FIXED, ON THE PIN**

**Re-measured 2026-09-26 and the silence is gone.** Every wrong-width token is
refused, in both directions and on both arches:

| token | x86_64 (1 byte/token) | arm64 (4 bytes/token) |
|---|---|---|
| `"0x0F"` | accepted | refused (too narrow) |
| `"0x0F05"` | **refused** — `malformed raw hex in x86_64 asm '0x0F05'` | refused |
| `"0xD65F03"` | refused | **refused** (3 bytes) |
| `"0xD65F03C0"` | refused (too wide) | accepted |
| `"0x1122334455667788"` | refused | refused |

So the failure this entry describes — `asm { "0x0F05" }` leaving `0f 48 89 c3`,
a `cmovs` that swallowed the following `ret`, and segfaulting with no diagnostic
from anything — cannot happen now. The same strict width check is what G3 above
records as an accidental cross-architecture gatekeeper.

The history is kept because it is the clearest example in this file of a silent
miscompile, and because the per-arch token model it documents is still the rule.


One byte per token on x86_64 and one 32-bit word per token on arm64 is the
documented model (`arch/x86_64/x86_cache.kr` records the difference, having been
bitten by it: `0x0F 0xAE 0x38` came out of the arm64 backend as `38 00 ae 00`).

What is not documented is that **a wider token is accepted and quietly cut down**
rather than refused. Measured on x86_64, three spellings of the same intent:

| written | emitted |
|---|---|
| `"0x0F05"` | `0f` |
| `"0x050F"` | `05` |
| `"0x00000F05"` | `00` |

It keeps the first byte pair after the `0x`. `asm { "0x0F05" }` therefore left
`0f 48 89 c3` in the instruction stream — a `cmovs` that swallowed the following
`ret` — and segfaulted with no diagnostic from anything.

*Not worked around any more:* the file that needed it now uses `syscall_raw`
(G1) and has no asm. The rule still holds wherever this tree does write raw hex
— `arch/arm64/mmu_arm64.kr`, `arch/arm64/a64_sysreg.kr`, `arch/x86_64/x86_cache.kr`
— which is: **one token per unit, always, and read `--emit=asm` rather than
trusting the source.** Every raw word in those files was produced by
`llvm-mc -show-encoding`, not by hand.

### G3 — raw hex is not architecture-checked — **true, but the WIDTH rule catches most of it**

krc validates *textual* instructions against the target and passes hex straight
through, so a 4-byte value that is not a valid arm64 instruction still compiles
for arm64 and emits nonsense. That part stands.

**What has changed is that the two arches disagree about the SHAPE of a raw hex
token, and that disagreement is a real gatekeeper.** Measured 2026-09-26, all four
directions:

| token | for x86_64 | for arm64 |
|---|---|---|
| `"0x0F" "0x05"` (x86 bytes) | compiles | **refused** — `malformed raw hex in arm64 asm '0x0F'` |
| `"0xD65F03C0"` (arm64 `ret`) | **refused** — `malformed raw hex in x86_64 asm` | compiles |

So x86 raw hex moved to an arm64 file is refused for being too narrow, and arm64
raw hex moved to an x86_64 file is refused for being too wide. It is not an
architecture check and should not be relied on as one — a 4-byte group that
happens to be well-formed gets through — but the claim that "a file of x86 raw hex
compiles clean for arm64" is no longer true.

`in(addr -> rax)` no longer fails to catch it either: G4 above records that arm64
register names now work and the rejection names the arch.

*Workaround:* structural. Architecture-specific raw hex lives under
`arch/<arch>/`, and `test.sh` asserts no arm64 entry imports `arch/x86_64/`.
*Recorded in:* `arch/x86_64/x86_cache.kr`.

**Since 2026-09-06 every compile in this tree also passes `--asm-strict`**
(`test.sh` row "--asm-strict on every compile"). That does not check hex
either — it arch-checks every *textual* block, reachable or not — but a token
of the other backend's SHAPE is refused as malformed, measured both ways:
`asm { "0xD503201F" }` in an x86_64 build gives `error: malformed raw hex in
x86_64 asm '0xD503201F'`, and `"0x0F 0xAE 0x38"` in an arm64 build fails the
eight-digit rule. So a whole file of the other machine's hex now fails on its
first word; what still passes is a word that happens to be well-formed for
both, which is exactly the case G2's table shows. The structural guard stays.
Adopting the flag had ZERO fallout — all 154 (entry, emit-mode) pairs the
tree can build, kernel.kr and begonia.kr among them, came out byte-identical
with and without it — because this workaround already keeps foreign asm out
of every entry.

### G4 — arm64 `in()`/`out()` constraints reject arm64 register names — **FIXED, ON THE PIN**

    error: unknown inline-asm constraint register 'x0' (want rax rcx ...)

**Re-measured 2026-09-26 and this is closed.** It works:

    fn readctr() -> uint64 {
        u64 r = 0
        asm { "mrs x0, cntvct_el0" } out(x0 -> r)
        return r
    }

returns the counter under `qemu-aarch64`, and the rejection message is now
arm64-aware — `unknown arm64 inline-asm constraint register 'zz9' (want x0-x30)`
— rather than offering an x86 register list. The documentation/implementation
mismatch is gone because the implementation caught up.

**The workaround is still in this tree and is now the worse option.**
`arch/arm64/a64_sysreg.kr` stores the value to memory from raw asm and reads it
back, which is why every primitive there takes a scratch address, and it rests on
an unchecked assumption about x0 still being live — policed from outside by
`tools/check_mmu_abi.py`, which disassembles the built image to prove x0 is not
clobbered between a function's prologue and its raw words. An `out(x0 -> r)`
needs none of that. Worth converting when that file is next touched; not worth a
flag-day rewrite of something a gate already watches.

See also G6: `@naked` on a value-returning function is the one part of this
cluster still open, and its diagnostic was misleading until 2026-09-26.

### G5 — `clobbers(...)` is advisory — **still true, re-verified from the emitted bytes**

Documented as such: the compiler saves and restores nothing. Any asm block that
destroys a register is therefore correct only while the register allocator is
not using it — a property of today's allocator, not a promise.

**Confirmed 2026-09-26 by reading `--emit=asm`, not by re-reading the docs.** A
function with `asm { "mov rax, rdi" } in(a -> rdi) out(rax -> r)
clobbers(rcx, r11)` emits the operand marshalling (`push rbx` / `pop rdi`), the
instruction, and the result move — and **nothing** for the clobbers clause. The
prologue saves only the usual callee-saved set. The clause is accepted, parsed,
and has no effect on codegen.

This is the one entry in this cluster that a re-measure did *not* close, and it is
the one where the cost of being wrong is highest: the other gaps fail loudly at
compile time, while this one fails when an allocator change quietly starts using
`rcx` across an asm block.

*Workaround:* check the emitted code — or avoid making the bet. `tools/hostsys.kr`
took the second route: `syscall_raw` destroys `rcx` and `r11` too, but krc knows
it does, so there is nothing to guard. Where the bet is unavoidable —
`arch/arm64/a64_sysreg.kr` needs x0 and x1 live across three raw words —
`tools/check_mmu_abi.py` disassembles the built image and proves it.

### G6 — `@naked` is rejected on a value-returning function — **still open; the MESSAGE is fixed**

    may not return a value on all paths -- add a final else/return after the
    conditional

Rejected before naked-ness is considered, so the message assumed the ordinary
cause: there is no conditional in a body that is two asm blocks, and the only edit
it named was impossible. **KernRift HEAD now gives it its own message**, naming the
rule and pointing at the form that works; the pinned compiler still prints the
misleading one.

**The refusal itself is correct and is not a gap worth closing.** Nothing can
verify that hand-written asm leaves a value in the return register, and `@naked`
means there is no epilogue to check. The answer is not to allow it — it is
`out(x0 -> r)` on an ordinary function, which G4 above records as now working:

    fn readctr() -> uint64 {
        u64 r = 0
        asm { "mrs x0, cntvct_el0" } out(x0 -> r)
        return r
    }

*Recorded in:* `arch/arm64/a64_sysreg.kr`, which predates the constraint support
and still uses the scratch-address workaround.

---

## Statics and initialisers

### G7 — static initialisers are not const-folded — **WRONG, AND IT COST US**

**Measured 2026-09-26 and this entry was false.** `static uint64 LEN = 14 * 1024
* 1024` compiles to **14680064**, on the pinned compiler (`1b6b326`) as well as
on KernRift HEAD. So do `A + 1` naming an earlier `static`, `1 << 12`,
`sizeof(uint64)` and `A > 2 ? 10 : 20`.

The claim came from KernRift's own `docs/LANGUAGE.md`, which said an initializer
kept "only a leading literal, if any" and dropped the rest. That sentence was
stale; it has been corrected upstream, along with `docs/GRAMMAR.md`, which said
the same thing in different words.

**The cost was real and is still in the tree.** Every size in
`boards/begonia/begonia_heap.kr`, `arch/arm64/arm64_heap.kr` and
`krcimg/krcimg_board_arm64.kr` is a hand-expanded literal with the arithmetic in
a comment beside it, written that way to work around something that was never
happening. Those files are *correct* — a literal and a folded expression compile
to the same bytes — so nothing is urgent, but the next size added there should
just be written as arithmetic, and the comments explaining why it could not be
are now misleading.

**What WAS broken, and is fixed upstream**, is narrower and was worth finding:
the folder's precedence ladder nested C's way while the language binds `& | ^`
tightest, so `static uint64 S = 2 + 3 & 4` folded to **4** where the same text in
a function body evaluates **2** — silently. The ladder also stopped at `|`, so
`static uint64 X = A > 2` folded to `A` and dropped the `> 2`, and `sizeof` was
not on the initializer allow-list at all so it silently kept `0`. All three are
fixed at KernRift HEAD but **not on the pinned compiler**, so until the pin moves:
do not write a comparison, a `sizeof`, or a mixed `&`/`+` expression in a
`static` initializer in this tree.

### G8 — there is no address-of for a static — still true, and there is a clean workaround

`&slot` is a parse error (`unexpected '&' in expression`, re-checked 2026-09-26 on
the pin and on KernRift HEAD), which is why `arch/arm64/a64_sysreg.kr` takes a
scratch *address* from its caller rather than using a scratch *variable*.

**Declare it as a one-element ARRAY and the name IS the address.** An array
static's name evaluates to its base, so this needs no address-of operator and no
caller-supplied scratch:

    static uint64[1] slot
    fn writes_to(uint64 p) { store64(p, 77) }
    ...  writes_to(slot)      // 77 lands in slot; load64(slot) reads it back

Verified by compiling and running. `core/sched.kr` uses the same trick for its
lock word — a `u8` area whose base is masked to a 64-byte boundary, because an
arm64 `LDAXR` faults on an unaligned address and a `u8[]` carries no alignment of
its own.

### G9 — the static table has a hard cap of 2048 entries — **GONE, ON THE PIN TOO**

**Measured 2026-09-26: there is no cap.** 2,600 / 5,000 / **20,000** statics all
compile, on the pinned compiler (`1b6b326`) as well as on KernRift HEAD — the
table grows on demand through `grow_buf`. The history below is kept because the
*reason* it bit is still worth knowing (string literals consume slots, so the
ceiling was reached by printed sentences rather than by constants), and because
the workarounds it caused are still in this tree.


A `const` costs a slot as well, so packing values into an arena to save slots is
a false economy — the arena's own name costs one.

**STRING LITERALS COST SLOTS TOO, AND THAT IS WHERE THE CEILING ACTUALLY BITES.**
`boards/begonia/begonia.kr` reached the cap on 2026-09-06 while gaining a boot
loader — not from constants but from the sentences it prints. Measured by adding
`static uint64` probes until the build failed: the program was at **exactly**
2048, with room for zero more of anything.

The error names the limit and nothing else:

    error: too many statics and consts (max 2048 for the whole program)

No file, no line, no count. On a 15,000-line program with a hundred imports,
"you are over by an unknown amount, somewhere" is the entire diagnostic, and the
only way to find headroom is to delete things and rebuild.

*Workaround, and it is a good one:* **a function returning a literal costs no
slot.** `static uint64 RTC_STAY_OFF_BIT = 0x1` becomes
`fn rtc_stay_off_bit() -> uint64 { return 0x1 }`, reads identically at the call
site, and the arm64 backend inlines it to the same immediate. `pwrap.kr` moved
five constants this way to buy the room for a sixth. Prose is harder: two
`beg_sh_line` calls become one longer line, which costs the reader.

**What would fix it**, in order of value: report the count and the top few files
in the message; then raise or remove the cap. A limit that a program can sit
exactly on, with a diagnostic that cannot say by how much it was exceeded, turns
every subsequent edit into a bisect.

### G13 — `at` is a reserved word, and the error does not say so — **FIXED UPSTREAM, NOT PINNED**

    fn ufs_be32(uint64 at, uint64 v) { ... }
    error: expected identifier, got token

**Measured 2026-09-26: KernRift HEAD now says `error: expected identifier, got
'at'`.** `tok_kind_name` covered 52 of the token kinds and fell through to the
bare word `"token"` for the rest — including `at` and `device`, the two keywords
least likely to be recognised as keywords by whoever just used one as a variable
name. The table is complete now. **The pinned compiler (`1b6b326`) still prints
`got token`**, so the entry below is what this tree sees until the pin moves.
The cascading-errors half is unchanged on both.

Four cascading errors follow, none of which names `at`. The diagnostic points at
the column and calls it "token", so the only way to find it is to try renaming
things. Contrast G10, whose message names exactly what it refused and why.

*Workaround:* pick another name. `boards/begonia/ufs.kr` uses `dst` and `src`.

**Second instance, 2026-09-02: `in`.** Same behaviour, different word, and the
same cost — so this is one gap confirmed twice rather than two gaps.

    fn aes128_encrypt_block(u64 ek, u64 in, u64 out) { ... }

    crypto/aes.kr:125:37: error: expected identifier, got 'in'
    crypto/aes.kr:127:15: error: expected identifier, got integer '16'
    crypto/aes.kr:129:5:  error: expected identifier, got 'uint64'
    crypto/aes.kr:132:13: error: expected identifier, got integer '0'

Better than `at` in one respect and no better in the one that matters: the first
line **does** name `in`, where `at` reported only "token". But the recovery is
identical — four errors, three of them at lines with nothing wrong, and the
later three describe the parser's confusion rather than its cause. The reflex
those three train is to look at line 127, 129 and 132.

`in` is reserved because it names an asm block's input operands
(`asm { "msr ttbr1_el1, x0" } in(v -> x0)`), which is not a use most callers of
an ordinary function have in mind when naming a parameter.

*Workaround:* `crypto/aes.kr` uses `src`, and says why at the definition so the
next person does not rediscover it.

**What would fix the class**, and it is the same for both words: name the
reserved word in the message and stop after the first error of this kind.
Cascading errors from a token the parser has already rejected are noise, and G10
is the proof the compiler can do better — it names what it refused *and why*.

### G10 — a string literal cannot initialise a static

    error: a string literal cannot initialise a static or const: its address is
    not known until the string table is laid out and nothing patches it in, so
    the static would read back as 0

**This one is listed as a model citizen, not a complaint.** The diagnostic names
the failure it prevented instead of producing it. The workaround is a function
returning the literal (`tools/krconsole.kr` does this for its four default
paths), and nobody has to discover it twice.

---

## Modules and layout

### G11 — an import after the first declaration is silently ignored — **FIXED, ON THE PIN**

**Re-measured 2026-09-26 and the silence is gone**, under the pinned compiler and
KernRift HEAD alike:

    error: `import` must precede every declaration in its file; this one was
    ignored, so nothing it names is in scope

The rule is unchanged — a mid-file `import` still does nothing — but it now says
so at the import instead of surfacing as `use of undeclared identifier` somewhere
else entirely, which read like a broken path and sent you looking in the wrong
file.

A path that genuinely cannot be resolved is also a proper error listing every
location tried. **An absolute path is not one of them:** it is concatenated onto
the importing file's directory and onto the std dir, so `import "/abs/x.kr"` is
attempted as `<dir>//abs/x.kr`. Imports are relative or nothing — which cost me
a confused half hour today trying to compile a fixture from outside the tree.

*Still good practice:* every entry keeps its imports in one block at the top.
`krcimg/krcimg.kr` records the same finding from the concatenation side.

### G12 — a local array over 4096 bytes becomes a heap allocation — **no longer silent where it mattered**

4096 bytes compiles as a local; 4097 becomes an `alloc`. Still true, and still
undiagnosed on a **hosted** target, where it is also harmless: both sizes compile
and run correctly under `--target=linux`.

**The freestanding case — the one that actually bit — now refuses at compile
time** (re-measured 2026-09-26):

    error: --target=none: SYSCALL reached the emitter from 'alloc': there is no
    operating system to trap into on bare metal. This builtin must refuse, or be
    lowered for --target=none, before it can be used in a freestanding image.

So the failure this entry described — "a halt at a point unrelated to the array"
in an image with no heap yet initialised — cannot happen any more. The size
threshold is unchanged, and the error names `alloc` rather than the array, so the
4096/4097 boundary is still the thing to know.

*Recorded in:* `tests/usbtest.kr`. Buffers above that size in this tree are
`static` on purpose — see `core/arfs.kr`, whose scratch buffers were moved out
of the shared heap for exactly this reason.

---

## G14 — RETRACTED. It was not a compiler gap.

**Filed and withdrawn the same day, and kept here rather than deleted** because
the way it was reached is worth more than the entry was.

The claim was that an `@builtin_override` from an imported file stops being
honoured once the compilation unit gets large: `tools/build-krc-image.sh`
imported `std/uart_16550.kr` for its `write` provider, and the compile ended in
`'write' is not available on bare metal`. The same import worked when
`krcimg/krcimg_x86.kr` was compiled alone. "Works small, fails large" is a
plausible compiler bug and it was written up as one.

**It was ApexRift's build script.** The concatenated unit was written to the
repository ROOT while `$HEAD`'s import lines are spelled from `krcimg/`
(`../std/uart_16550.kr`), so every one of the nine `..` paths escaped the
repository. All nine imports failed, `krc` said so, and the script printed
`tail -20` of a log whose first eighteen lines were those failures. What
survived into view was the LAST thing to go wrong — the missing `write`
provider, which is precisely what the import that failed was there to supply.
The diagnostic was accurate and complete; the tail is what made it unreadable.

**The evidence that should have settled it was already in hand.** Compiling the
same file alone resolved `write` and failed on `alloc` instead. That is the same
file with the same imports in a different DIRECTORY — and it was read as "small
unit vs large unit" when the only variable that mattered was where the file sat.

*Fixed in ApexRift:* the unit is written to `krcimg/`, and the failure path now
greps for `cannot open import` and prints those first.

*The lesson, which is the reusable part:* a truncated log is not a diagnosis.
`tail -20` of a compiler's output shows the last symptom, and a lost import
fails last at whatever the missing file provided. Read the head.

---

## G15 — assigning an `f64` to an integer variable copies the bits instead of converting

```
f64 c = 1.5 * 2.25 + 1.5      // 4.875
uint64 i = c
print(i)                      // arm64: 4617174780473245696   (0x4013800000000000)
                              // x86_64 hosted: "4.875000"
```

The assignment does not convert. **Re-measured 2026-09-26, and it is worse than
"copies the bits" — the declared type is ignored entirely and the variable
inherits the initialiser's float kind.** All three of these come from one program:

    f64 x = 3.5
    uint64 n = x
    println(n)              // 3.500000      -- formatted as a FLOAT
    println(n + 1)          // 3.500000      -- a FLOAT add, with an integer 1
    uint64 m = 7
    println(m + n)          // 4615063718147915783

3.5 as an f64 is `0x400C000000000000` = 4615063718147915776, and the last line is
exactly that **plus 7** — an integer add of the bit pattern. So the same variable
behaves as a float in one expression and as an integer in the next, depending on
what it is combined with. `n + 1` is the worst of the three: a float add whose
right operand is the integer `1` reinterpreted as an f64 bit pattern, which is a
denormal near zero, so the answer looks unchanged rather than wrong.

Either way `if i == 4` is false on a machine whose FPU is working perfectly.

**There IS a supported form and it is `f64_to_int(c)`** — a builtin, alongside
`f64_to_f32`, and it answers `3` for the program above.

**FIXED UPSTREAM 2026-09-26 (check C11), NOT PINNED.** KernRift already refused
mixing float and integer *within* an expression — `docs/LANGUAGE.md`: "Mixing
float and integer in one expression is a compile error — use the explicit
conversion builtins." The declaration was the same mistake in a position nothing
checked. Both directions are now refused, with messages that name the conversion
builtin to use.

**Only one direction is refused in general, and that asymmetry is deliberate.**
The type checker's `fn_ret_float_lookup` is a table of *user* functions, so it
reports `int_to_f64(6)` as an integer. A general "declared float + integer
initializer" rule would therefore reject `f64 a = int_to_f64(6)` — correct code,
and an example in LANGUAGE.md. So a float initializer in an integer variable is
always refused (a builtin misreported as integer just means no error fires, which
is a safe false negative), while an integer initializer in a float variable is
refused only when it is literally an `IntLit`, which no call can be.

**This tree is clean.** `boards/begonia/begonia.kr` and `kernel.kr` both compile
with the check active, so nothing here relies on the old behaviour and the check
will not block the pin moving.

**Worth an entry because of what it cost.** `tests/fixtures/arm64_fp_witness.kr`
checked `uint64 i = c` against 4 and could therefore never have passed, on any
architecture, with or without a working FPU. That file's silence was read as
proof that FP/SIMD could not be enabled from KernRift source at all — a
conclusion recorded in its own header and in `tools/build-krc-image.sh`, and
acted on by shortening the arm64 boot budget to 60 seconds. A test that cannot
pass is worse than no test, because it gets cited.

*Recorded in:* `tests/fixtures/arm64_fp_witness.kr`, which now uses
`f64_to_int`.

---

## G16 — the arm64 inline assembler: FIXED, and IN USE since the pin moved on 2026-08-31

Three separate defects, all found by writing `arch/arm64/a64_fp.kr` and then
checking the claims this tree had recorded about the assembler.

1. **"The arm64 inline assembler has no `msr`/`mrs` form at all."** False, and
   recorded here because two files asserted it and one cited a source file to
   prove it. `asm_emit_a64` is in KernRift's `src/codegen.kr`, not
   `src/codegen_aarch64.kr` where the check was made. It has assembled
   `msr`/`mrs` against a system-register table for a long time.
2. **An unknown system-register name encoded register 0.** `sreg` was
   initialised to 0 and left there when nothing matched, so
   `msr cpacr_el1, x0` — a name the table lacked — assembled as `0xD5100000`,
   a real instruction writing a different register, with no diagnostic. This is
   the one that matters: the textual form would have looked like it worked.
3. **Raw hex had no width check on either architecture.** `"0xD5"` emitted
   `0x000000D5`; two words in one string were multiplied into one; on x86
   `"0xABC"` emitted `0xAB` and dropped the rest, and a group with no `0x`
   prefix emitted *nothing at all*.

**Fixed in KernRift 4403bb6** — committed, **not pushed**, per instruction. That
commit also widens the assembler (`mov`, `movz`, `movk`, `add`, `sub`, `br`,
`blr`, `ldr`, `str`, `stp`, `ldp`), adds the EL2 register set this handset
needs, and adds an opt-in `--asm-strict` that arch-checks every asm block
including unreachable ones.

**Landed, and this heading was stale for six days.** `ci/KERNRIFT_PIN` moved
to 4403bb6 in ApexRift 0f87247 (2026-08-31) — the same commit dropped
`a64_fp.kr`'s raw hex for the textual form — and has moved on since: 874422d
(60539fa, 2026-09-01), d44b74f (4ecfd5c, 2026-09-05) and e10f4f9 (b785264,
2026-09-05), which is the ref the pin file records today. Every build here has
run the widened assembler since the first of those, so "waiting on the pin"
was wrong from 2026-08-31 until this was corrected on 2026-09-06. The
prediction held: `kernel.kr` and `boards/begonia/begonia.kr` compiled
byte-identically across the move.

What that made possible, done on 2026-09-06: 80 of the tree's 108 raw-hex asm
sites became mnemonics — every `mrs`/`msr` against a register the table has,
`str x1, [x0]`, `movz`/`movk`, `dsb sy`/`dsb ish`/`isb` — checked
byte-identical across all 154 (entry, emit-mode) artifacts the tree builds, and separately by a
witness file that spells each of the 43 distinct words both ways and builds to
the same image. The 28 that remain are instructions the assembler has no
mnemonic for at all; they are G18. And `--asm-strict` is now passed by every
call site (G3).

*Also corrected:* this tree claimed krc "compiles x86_64 inline-asm blocks into
an arm64 image WITHOUT COMPLAINT". It does not — reachable foreign asm is a hard
error, and now names the architecture mismatch outright. Unreachable foreign asm
is accepted, which is a deliberate upstream contract (`std/vga_text.kr` depends
on it) and is what `--asm-strict` exists to override.

---

## G17 — inline-asm I/O constraints accept x86 register names only — FIXED at the pin

**Fixed at e10f4f9 and in use; the rest of this entry is history.**
`a64_reg_code_strict` in KernRift's `src/codegen.kr` resolves `x0`–`x30` for
`--arch=arm64` (an unknown name now fails with `error: unknown arm64
inline-asm constraint register '...' (want x0-x30)`), and this tree has 32
arm64 constraint sites in 8 files — 16 of them in `arch/arm64/a64_gic.kr`
alone, e.g. `asm { "mrs x0, icc_iar1_el1" } out(x0 -> r)`. The
store-through-pointer helpers in `a64_sysreg.kr`, `a64_el.kr` and
`a64_vectors.kr` therefore describe how those files were written, not what
the language requires today; they stay as they are because
`tools/check_mmu_abi.py` and the witnesses verify that exact shape, and their
headers now say so. Corrected 2026-09-06, having been stale since the pin
moved past 4403bb6 on 2026-08-31 (see G16).

```
asm { "mov x0, sp" } out(x0 -> v)
error: unknown inline-asm constraint register 'x0'
       (want rax rcx rdx rbx rsp rbp rsi rdi r8-r15)
```

The `in(...)`, `out(...)` and `clobbers(...)` clauses are parsed and validated
against a hardcoded x86_64 register list, so they cannot be used from arm64 asm
at all — including on a build where the assembler itself is perfectly happy with
the instruction.

**Worked around, and the workaround is already the house style**: pass a scratch
address in `x0` and have the asm store through it. `arch/arm64/a64_el.kr` and
`arch/arm64/mmu_arm64.kr` have done this since they were written, and
`tests/fixtures/arm64_svc_witness.kr` does it for `read_sp`. So this costs a
helper function per value rather than blocking anything — which is why it is
filed as a gap and not a blocker.

*Impact.* Every arm64 `asm` block that wants to produce a value needs a
`@naked` store-through-pointer helper. It is mechanical, and it makes the arm64
side read worse than the x86 side for no reason a reader can see from the
source.

*Recorded in:* `tests/fixtures/arm64_svc_witness.kr`.

---

## G19 — `hvc` is not in the arm64 assembler — **FIXED, ON THE PIN, AND THE GATE USES IT**

`smc #0` assembles; `hvc #0` was refused ("unknown instruction"), measured
2026-09-07. **Re-measured 2026-09-26: both assemble** under the pinned compiler.

And the consequence this entry warned about is gone with it: `a64_smp.kr` carries
`a64_psci_use_hvc()` to choose the conduit, and `test-arm64.sh` now gates PSCI
CPU_ON **under QEMU** — `PASS: cpu_on is accepted`, three cores reporting in, jobs
posted and returned. The reasoning below is why that mattered.

That is not symmetric with hardware. PSCI is reached through whichever conduit
the platform publishes, and both are normal:

* **begonia uses SMC** — its secure monitor is at EL3, and `psci_system_reset`
  and the new `a64_smp.kr` CPU_ON both work through `smc`.
* **QEMU's `-M virt` uses HVC** when the guest runs at EL1 with no EL3, which
  is exactly how `test-arm64.sh` boots. So the SMP bring-up **cannot be gated
  under QEMU**: `tests/arm64_smp.kr` compiles and is correct, and dies at the
  `smc` because nothing is listening at EL3.

The cost is not a missing feature on the handset — it is that the one piece of
this tree that starts a second CPU has no emulated home, so every iteration of
it costs a flash cycle on real hardware. Development did happen that way and it
found four separate bugs; each cost about two minutes of flashing.

Encoding is the same family as `smc`: `HVC #imm16` is `0xD4000002 | imm << 5`,
against `SMC`'s `0xD4000003 | imm << 5`. Adding it is one row in the same table
`smc` already occupies. NOT done as raw hex on purpose — G18 closed exactly
that door, and raw words are not architecture-checked.

## G18 — FIXED. No raw hex `asm` remains in this tree

**Fixed in KernRift `f86515b`, pinned here 2026-09-07.** DC, IC, TLBI, the
PSTATE writes, `smc`/`brk` and the four identification registers now assemble
from mnemonics, and **23 of this tree's 28 raw words are gone** —
`arch/arm64/{a64_sysreg,a64_gic,a64_vectors,mmu_arm64}.kr`,
`boards/begonia/{begonia,board_begonia,consys,begonia_mmu,begonia_fbwrite,begonia_probe,begonia_where}.kr`.
The images are **byte-identical across the conversion** (`begonia_image.bin`,
1204664 bytes), so nothing that runs changed; what changed is that the assembler
now checks these instructions instead of accepting whatever was typed.

The upstream row asserts against `llvm-mc`, not against the encoder's own
arithmetic — 25 instructions compiled twice, as mnemonics and as measured words,
required to give identical images. It earned that on the first run: `tlbi alle1`
and `tlbi alle2` were emitted as the SAME word (ALLE1 is op2=4, ALLE2 op2=0),
which assembles cleanly and invalidates the wrong TLBs.

**AND THE LAST FIVE LANDED IN KernRift `25b105b`**, pinned here the same day:
AND/ORR/EOR/BIC in both forms, the bitmask-immediate encoder, and x86
CLFLUSH/SFENCE. `grep -rn 'asm { "0x' --include=*.kr` now matches nothing in
this tree outside comments — **every inline asm instruction in ApexRift is
architecture-checked.** Both artifacts are byte-identical across that conversion
too (`begonia_image.bin` 1204664, `apexrift.img` 1344840).

The bitmask immediate was the one that needed its own pass: AArch64 encodes
logical immediates as (N, immr, imms) and most 64-bit values have **no encoding
at all**, so the encoder refuses rather than computing a plausible triple — and
the upstream row checks that refusal beside a value that must still be accepted.

<details><summary>The four rows as they stood before that second commit</summary>

**What still had no spelling**, each then still raw hex:

| instruction | word | where | why not done |
|---|---|---|---|
| `orr x0, x0, x1` | `AA010000` | `mmu_arm64.kr` mmu_enable1/2 | three-register logical ops have no emitter yet; mechanical, just not written |
| `and x16, x16, #~4` | `927DFA10` | `begonia_display.kr` dcache_off | needs the **bitmask-immediate** encoder (N:immr:imms), the one genuinely non-trivial piece |
| `clflush [rax]` | `0F AE 38` | `arch/x86_64/x86_cache.kr` rec_persist | x86 side, same gap, same reasoning |
| `sfence` | `0F AE F8` | `arch/x86_64/x86_cache.kr` rec_persist | as above |

The x86 pair matters for the same reason the arm64 ones did: `x86_cache.kr`'s
`rec_persist` is the x86 half of the function whose arm64 half this entry was
written about.

</details>

<details><summary>The original entry, kept because the reasoning is why the fix was worth making</summary>

### G18 (original) — the arm64 cache-maintenance, TLB and system-instruction space has no mnemonics

```
asm { "ic iallu" }
error: unrecognized asm instruction 'ic iallu'
  hint: use raw hex word instead, e.g. asm("0xD503201F")
```

Measured 2026-09-06 against the pin at e10f4f9, one compile per mnemonic with
`--asm-strict` so reachability could not hide any of them. Every instruction
below draws those same two lines, except the two kinds that fail one layer in:
a PSTATE field or a system register the table lacks gets
`error: unknown arm64 system register in 'msr daifset, #2'` / `add it to
asm_a64_sysreg in src/codegen.kr, or use a raw hex word.`

**This is the complete list of what the tree needs and cannot spell.** It is
what is left after every site the assembler *does* have a form for was
converted (G16): 28 sites, down from 108.

| instruction | word | where |
|---|---|---|
| `dc cvac, x0` | `D50B7A20` | `arch/arm64/a64_sysreg.kr` rec_persist; `arch/arm64/mmu_arm64.kr` mmu_dc_cvac |
| `dc civac, x0` | `D50B7E20` | `boards/begonia/consys.kr` conn_dc_civac |
| `dc cvau, x0` | `D50B7B20` | `arch/arm64/a64_vectors.kr` a64_dc_cvau |
| `ic ivau, x0` | `D50B7520` | `arch/arm64/a64_vectors.kr` a64_ic_ivau |
| `ic iallu` | `D508751F` | `boards/begonia/begonia.kr` beg_kexec_publish (the kexec trampoline stores the same word as data) |
| `tlbi vmalle1` | `D508871F` | `arch/arm64/mmu_arm64.kr` mmu_tlbi_all1 |
| `tlbi alle2` | `D50C871F` | `arch/arm64/mmu_arm64.kr` mmu_tlbi_all2 |
| `msr daifset, #2` | `D50342DF` | `arch/arm64/a64_sysreg.kr` a64_st_daif_masked; `arch/arm64/a64_gic.kr` a64_irq_mask |
| `msr daifclr, #2` | `D50342FF` | `arch/arm64/a64_gic.kr` a64_irq_unmask |
| `msr daifset, #15` | `D5034FDF` | `arch/arm64/mmu_arm64.kr` irq_mask_all |
| `smc #0` | `D4000003` | `boards/begonia/board_begonia.kr` psci_system_reset, psci_system_off; the standalone probes begonia_mmu/fbwrite/where/probe.kr |
| `brk #0` | `D4200000` | `boards/begonia/begonia.kr` beg_take_brk |
| `orr x0, x0, x1` | `AA010000` | `arch/arm64/mmu_arm64.kr` mmu_enable1, mmu_enable2 |
| `and x16, x16, #~4` (`bic x16, x16, #4`) | `927DFA10` | `boards/begonia/begonia_display.kr` dcache_off |
| `mrs x1, midr_el1` | `D5380001` | `arch/arm64/a64_sysreg.kr` a64_st_midr |
| `mrs x1, id_aa64isar1_el1` | `D5380621` | `arch/arm64/a64_sysreg.kr` a64_st_isar1 |
| `mrs x1, id_aa64pfr0_el1` | `D5380401` | `arch/arm64/a64_sysreg.kr` a64_st_pfr0 |
| `mrs x0, isr_el1` | `D538C100` | `arch/arm64/a64_gic.kr` a64_isr_get |

And on the other architecture, the same shape with two x86 instructions:
`clflush [rax]` (`0F AE 38`) and `sfence` (`0F AE F8`) in
`arch/x86_64/x86_cache.kr` rec_persist — `error: unrecognized asm instruction
'clflush [rax]'`, measured the same day.

**The cache-maintenance rows are the ones that matter**, because their failure
is the invisible kind. `dc cvac` in rec_persist is what makes a crash record
survive a reset on the handset; `a64_sysreg.kr` records that it is "NOT GATED
BY ANY AUTOMATED ROW" because QEMU does not model a cache that drops dirty
lines, and a wrong raw word there does not fault — it leaves the record in a
line the reset discards, and the record reads COLD forever. Raw hex is the one
form nothing checks (G3), and it is being used exactly where a check would be
worth most.

*Workaround:* raw hex, one word per `asm` string (G2), every word produced by
`llvm-mc -show-encoding` rather than by hand, the mnemonic beside it in a
trailing comment that also names this entry, and — for the words that read
x0 — `tools/check_mmu_abi.py` disassembling the built image to prove the
prologue left it alone. `--asm-strict` contributes nothing here: it checks
textual blocks only.

**What would fix the class**, and most of it is one emitter. DC, IC, TLBI and
AT are all aliases of `SYS #op1, Cn, Cm, #op2{, Xt}`, encoded
`0xD5080000 | op1<<16 | CRn<<12 | CRm<<8 | op2<<5 | Rt` with Rt = 31 when
there is no Xt. Checked against every word above: `dc cvac` is (3, C7, C10, 1),
`dc cvau` (3, C7, C11, 1), `dc civac` (3, C7, C14, 1), `ic ivau` (3, C7, C5, 1),
`ic iallu` (0, C7, C5, 0), `tlbi vmalle1` (0, C8, C7, 0), `tlbi alle2`
(4, C8, C7, 0) — seven table rows and one encoder. The PSTATE writes are one
more: `msr <field>, #imm` is `0xD500401F | op1<<16 | CRm<<8 | op2<<5` with
CRm the immediate and (op1, op2) = (3, 6) for DAIFSet, (3, 7) for DAIFClr.
`smc`/`hvc`/`brk #imm` are `0xD4000003`/`0xD4000002`/`0xD4200000` with
imm << 5. The register-form logicals follow `add`/`sub`, which the assembler
already parses: `orr` 0xAA000000, `and` 0x8A000000, `eor` 0xCA000000,
`bic` 0x8A200000, each `| Rm<<16 | Rn<<5 | Rd`. The four system registers are
table rows in the packing the table already documents: midr_el1 0x80000,
id_aa64isar1_el1 0x80620, id_aa64pfr0_el1 0x80400, isr_el1 0x8C100. The one
genuinely hard case is the bitmask immediate behind `and`/`bic #imm`, which
needs the N:immr:imms encoder; the tree has exactly one of those. `clflush`
and `sfence` are two more rows in the x86 table. Each addition can be checked
the way the 43 conversions in G16 were: a witness file that spells the word
both ways and must build to the same bytes.

---

</details>

## G20 — `atomic_cas` is a condition, not a value, and the docs said both — FIXED upstream

Measured 2026-09-25, while building `core/spin.kr`.

KernRift's own documentation contradicted itself. `docs/LANGUAGE.md` §12 showed

    u64 old = atomic_cas(addr, expected, desired)   // compare-and-swap

two paragraphs above prose correctly stating that it "returns `1` on success,
`0` on failure", and `docs/IR_REFERENCE.md` agreed with the prose. Settled by
compiling a program and running it on both architectures rather than by
believing either: **1 on success, 0 on failure**, and `atomic_add` returns the
OLD value.

**Why it matters more than a wrong comment.** A lock written from the sample —
`while atomic_cas(p, 0, 1) != 0 { }` — spins for ever on a lock it already
holds, and one written the other way round grants a held lock to everybody.
Neither failure is visible to a single-threaded test, which is all a build host
can run. `tools/spin_check.kr` now pins both conventions so a compiler that
changed its mind is caught here rather than on a handset.

Fixed upstream in the same session: the sample is corrected, and the ARM64
lowering is named precisely — `LDAXR`/`STLXR`, the *acquire/release* exclusive
forms, not plain `LDXR`/`STXR`, with `LDAR`/`STLR` for load and store. That
they carry ordering is what lets `core/spin.kr` publish its critical section
with no explicit `dmb`.

## G21 — every `f32` built-in returned 0 for a float literal — FIXED upstream

Measured 2026-09-25, while checking `docs/LANGUAGE.md`'s built-in list against
the compiler.

`sqrt_f32(16.0)` answered `0.0`; `sqrt_f32(x)` for an `f32` `x` answered `4.0`.
On both backends. `f32_to_f64` and `f32_to_int` had it too; every `f64` form
was correct.

A float literal is materialised as an `f64`, and handed straight to an `f32`
operation it was read as the **low 32 bits** of that pattern — which for `16.0`
(`0x4030000000000000`) are all zero. So the wrong answer was a clean, plausible
number rather than a crash, which is why nothing in either tree had noticed.

**Nothing in ApexRift was affected**, because nothing here passes a float
literal to an `f32` built-in; `std/math_float.kr` and the graphics code work
from variables. Recorded anyway, because the shape of the bug — a silent zero
from a type the compiler narrowed everywhere else — is the kind this tree hits
on the handset where it cannot be printed.

Fixed upstream: the argument is narrowed by its own fkind, so an `f64`
*variable* is converted rather than reinterpreted as well.

## G22 — parse errors did not name the token — FIXED upstream

`expected identifier, got token` was the whole message for every token kind
missing from `tok_kind_name`, and the kinds it omitted included `at` and
`device` — the two keywords least likely to be recognised as keywords by
whoever has just used one as a variable name. Every operator, every compound
assignment, `extern`, `sizeof` and the sized integer aliases were anonymous too.

Cost this tree an hour on `defer` (which *was* named, and still read as a
baffling error at the declaration) and more on `at`. `docs/LANGUAGE.md` now
carries the full 51-word reserved list, checked mechanically against
`src/lexer.kr`, and the compiler names every token.

## G23 — `fn_addr` blamed a function nobody had written — FIXED upstream

`fn_addr` takes the name as a **string literal**, and the spelling every other
language would use is refused. That is fine. What was not fine is *how*:

    fn target(uint64 a) -> uint64 { return a }
    uint64 p = fn_addr(target)

    error: fn_addr: undefined function 'arge'

`arge` is `target` with its first and last characters removed, because the
lowering handed the argument's token straight to the resolver and the resolver
strips the quotes it assumes are there — offset + 1, length − 2. So the message
named a function that had never existed, in a file that did not contain that
string, with **no line or column**. Hit while writing `tools/sched_check.kr`,
where `fn_addr(kc_job)` reported `undefined function 'c_jo'`.

KernRift HEAD refuses a non-string-literal argument with a located error, a caret
under the argument, and the spelling to use instead. The pinned compiler
(`1b6b326`) still produces the mangled name, so in this tree: if `fn_addr`
reports an undefined function you do not recognise, count the characters before
looking for the function.

## G24 — the static table cap — see G9; **and I got this wrong once**

Kept as a pointer rather than a duplicate: G9 above describes the old 2048-entry
cap and the fact that string literals consume slots too.

**This entry first said "it grows on demand at KernRift HEAD; the pin has not
moved, so the cap is still what this tree builds against."** That was asserted
from memory and it is false — the growth is in the pinned compiler as well, and a
20,000-static program compiles under it. Recorded rather than quietly deleted
because it is the same failure the rest of this document catalogues: a claim about
the compiler carried forward instead of compiled. One `for` loop generating
statics settled it in ten seconds.

## G25 — `/`, `%` and `>>` are type-directed, re-derived from the AST, and undocumented — **CLOSED at 50d7eedb**

**Closed at 50d7eedb (#406 + LANGUAGE.md §4):** the rule is now documented, and `>>` is arithmetic iff its LEFT operand is signed (the mechanism sentence below, "either operand", describes the compiler as measured at d8f2a56). An unsigned-by-signed shift now warns. Kept as history.

Found writing SP1's font generator (`tools/fontgen.kr`, Task F1a), 2026-11-09, pinned compiler d8f2a56.

`<`, `<=`, `>`, `>=` are documented as type-directed (LANGUAGE.md section 4: signed when an operand has a signed type, unsigned otherwise, with `signed_lt`..`signed_ge` to force it). **`/`, `%` and `>>` follow the same rule and the doc says nothing.** The code generator re-derives signedness from the AST for both operands (`ci/.krc/kernrift/src/codegen.kr:6309-6316`; arm64 `codegen_aarch64.kr`, IR `ir.kr`), and picks `idiv` or `sar` when either operand's *source expression* is a signed integer type.

Measured, not read (`n` is `uint64` holding -8, `m` is `int64` holding -8):

| expression | result |
|---|---|
| `n / 2`, `n >> 1` | 9223372036854775804 (unsigned: the bit pattern is divided) |
| `m / 2`, `m >> 1` | -4 (signed) |
| `n % 3`, `m % 3` | 2 and -2 |

So a negative that arrives through a `u64` slot or a `load64` is divided **unsigned**, silently. It is not a bug, only a rule nobody wrote down, and it decides how the generator is written: it biases every coordinate before any arithmetic and divides or shifts only values that are non-negative by construction (SPEC 6.3). `tools/fontgen_parse.kr` never divides at all: it holds signed values in `u64` and uses `signed_*` compares, products and sums. For the KernRift queue: document the rule next to the comparison one.

## G26 — raw UTF-8 in a string literal is undocumented

LANGUAGE.md lists the escapes a string literal takes (`\n \t \r \0 \\ \" \' \b \f \v \a \e` and `\xHH`) and says nothing about a literal holding bytes above 0x7F. Measured at d8f2a56: `"é"` in a source file arrives as the two bytes 0xC3 0xA9, the same as `"\xC3\xA9"`. **It works; nothing promises it keeps working.** SP1's decision D16 is therefore that non-ASCII text in KernRift sources is written as `\xHH`, with the readable text in a comment beside it, so no file depends on an undocumented lexer behaviour.

## What is NOT a gap

**`syscall_raw` exists.** Listed here because its absence was assumed once and
cost real work. It takes up to six arguments, lowers correctly on every hosted
target, and `std/io.kr`'s `is_errno`/`get_errno` already implement the `-errno`
convention its results follow. `time_ns()` is `CLOCK_MONOTONIC` on every target.
Only `CLOCK_REALTIME` has no builtin, and `syscall_raw` covers it.

**`get_arch_id()` returns 10 on a bare-metal arm64 build, not 2.** Listed here
because it cost a debugging round and because the failure is silent. The ids
encode OS *and* architecture: 1 = x86_64 Linux, 2 = arm64 Linux, 7 = Android
arm64, and `--target=none` uses a separate range — 9..12 — so that a bare-metal
image is not indistinguishable from a hosted slice. So `if get_arch_id() == 2`
meaning "arm64" takes the **x86_64 branch** on every freestanding arm64 build.

KernRift's own source documents this precisely (`src/ir.kr`, "CONSUMER NOTE"),
and it is in `docs/LANGUAGE.md`. It bit `arx_run_payload` here anyway: the arm64
build took the ring-3 branch, which that architecture refuses, and every program
reported exit 0. **The fix was not to add 10 to the comparison** — it was to
stop dispatching on architecture at runtime and put the two implementations in
the two arch files, where the build already chooses between them.

**Unreached FUNCTIONS need not resolve; STATICS must.** The two behave
differently and the difference decides how a file can be split.
`tests/fixtures/arm64_witness.kr` imports `core/arx.kr` without either `arxsvc`
half and compiles, because `arx_run_payload` and `ring3_run` are only called
from `arxtest()`, which nothing there reaches. The same file failed to compile on
`fs_ready` — a static read from an equally unreached function. So moving a
function into an arch-specific file is safe for entries that never call it;
moving a static is not.

**`&`, `|` and `^` bind TIGHTER than `+` and `<<`, unlike C — and the compiler
warns.** Listed here because it is a real divergence that could have been a
silent wrong answer and is not:

    boards/begonia/begonia.kr:3311:41: warning: expression groups differently in
    C: KernRift binds & | ^ tighter than + and << -- add parentheses to say
    which you mean

(Wording before 50d7eedb; the warning now names the two operators and both
groupings, #400, and the site is begonia.kr:17633.)

Measured rather than assumed: `a & 0x80 == 0x80` with `a = 0x80` returns 1 here,
so it groups as `(a & 0x80) == 0x80` — the reading the code intended, and the
opposite of C's. The line the warning fired on was correct; the warning exists
for the reader who assumes C, which is the right place to spend a diagnostic.

**`krc` does reachability-based codegen**, which means **importing a file proves
nothing**. The crypto stack was added to the begonia entry and the image did not
grow by a byte until something called into it. Any claim of the form "X is now
available on arm64" needs a caller and a measurement, not an import line.

## G27 — in `--emit=elfexe` only the TRAILING run of zero bytes of the statics is left out of the file; a non-zero static declared after a large zero one makes it file-backed

Found writing SP1's fake trap (`tools/ui_trap_fake.kr`), 2026-11-10, pinned compiler d8f2a56; the ordering rule is from the Opus re-review's measurements. **This duplicates d0-netcon's G25 ("no BSS in the PE") for the ELF case; the two must be reconciled (and one renumbered, because this branch's G25 is a different gap) when the branches merge.**

The statics are laid out in declaration order in one segment, and only the trailing run of zero bytes becomes memory-only (memsz > filesz). Measured with `--target=linux --emit=elfexe`, with a `static u8[48 MiB] pool`:

| also declared | file size | LOAD filesz / memsz |
|---|---|---|
| nothing | 192 | 0xc0 / 0x30000c0 |
| `static uint64 x = 5` **after** the pool | 50,331,856 | 0x30000d0 / 0x30000d0 |
| `static uint64 x = 5` **before** the pool | 201 | 0xc9 / 0x30000d0 |
| `static uint64 x = 0` after the pool | 197 | 0xc5 / 0x30000d0 |
| `static uint64 x` after the pool | 197 | 0xc5 / 0x30000d0 |

So a non-zero static declared AFTER a large zero static drags that static into the file; the same static declared BEFORE it costs nothing. The old fake declared `fk_pool` before `fk_w = 640` and the rest, hence a 50 MB executable. The fake now takes its arena from one `mmap` (`syscall_raw(9, ...)`) because declaration order is a fragile thing to depend on. For the KernRift queue: document the rule next to the static-size one, or emit a real bss segment. LANGUAGE.md Appendix C mentions the missing `.bss` only for `--emit=obj`.

## G28 — the arm64 assembler knows neither `AT S1E1R` nor `PAR_EL1`

Found 2026-12-13 (tx-wedge). Asking the core how it translates an address needs `at s1e1r, x0` and `mrs x0, par_el1`; the pinned compiler rejects both ("unknown arm64 system register in 'mrs x0, par_el1'"). `beg_at_el1r` in boards/begonia/begonia.kr therefore carries two raw words, `0xD5087800` and `0xD5387400`, checked against `llvm-mc`, in a `@naked` body because `tools/check_asm_contract.py` refuses raw words anywhere a register can be allocated. **They are the only raw words in the kernel's own sources (tests/arm64_smp.kr has others, on purpose), so G18's "no raw hex remains" holds for everything except them.** For the KernRift queue: add the AT instructions and PAR_EL1 to `asm_a64_sysreg`.
