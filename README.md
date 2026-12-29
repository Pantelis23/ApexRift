# ApexRift

A from-scratch operating system written entirely in
[KernRift](https://github.com/Heniokhos-Systems/KernRift), a systems language
with its own self-hosted compiler, and booted on bare metal — x86_64 and arm64,
under QEMU, on a real PC and on a real phone. No Rust, no C, no libc, no host
kernel: the artifact is a self-booting image the firmware (or `qemu -kernel`, or
a phone's bootloader) enters directly.

Licence: **GPL-3.0-only**, with a note that programs using ApexRift only
through its system-call or ARX service interface are not derivative works of
it, and **Apache-2.0** for
the app toolkit, the Apex Sans font and the files copied from KernRift — see
[Licence](#licence).

Related: [KernRift](https://github.com/Heniokhos-Systems/KernRift), the language
and compiler; [Morgana_VM](https://github.com/Pantelis23/Morgana_VM), the
emulators ApexRift is checked under before it goes onto real hardware.

## Where it runs

| target | how it boots | proven by |
|---|---|---|
| **x86_64 / QEMU** | `qemu-system-x86_64 -kernel apexrift.img` (multiboot), or `--emit=uefi` → `BOOTX64.EFI` under OVMF | `./test.sh` |
| **x86_64 / UEFI PCs** | a USB stick written by `tools/make-usb.sh`, picked from the firmware's boot menu (Secure Boot off) | an ASUS laptop — not gated, the laptop is the proof |
| **arm64 / QEMU virt** | `-kernel`, entered at EL1 | `./test-arm64.sh` (run by `./test.sh` too) |
| **arm64 / Redmi Note 8 Pro ("begonia")** | a repacked Android boot image, flashed with `fastboot` | the handset itself — display, touch, storage, USB, WiFi, Bluetooth |

The phone is not a demo. It has no serial port, so every bring-up failure there
looks identical — a dark panel — and most of what this tree knows about
evidence was learned paying for that.

**Phone boot images are never distributed**, here or anywhere else. A begonia
boot image carries the vendor's touch-screen firmware and is built around parts
of the phone's stock boot image, neither of which is ours to give away. To run
ApexRift on a begonia you build the image yourself, from files taken from your
own phone — see [Building for the phone](#building-for-the-phone).

## It self-hosts

ApexRift compiles the KernRift compiler, inside ApexRift, and the result is
**byte-identical** to the host build:

```
apex:/$ krc --arch=x86_64 --target=none --emit=arx /in.kr -o /out.arx
328971 tokens, 206242 nodes, 1157184 bytes -> /out.arx  (5490.00 ms)
apex:/$ sum /bin/krc
sum: 80c027220de82184  1161280 bytes  /bin/krc
apex:/$ sum /out.arx
sum: 80c027220de82184  1161280 bytes  /out.arx
```

Two matching checksums are the whole claim: the compiler that ran and the
compiler it produced are the same program. `sum` is verified against the host's
own FNV-1a of the same file, so the command is not taking anyone's word for it
either. `./tools/run-krc-in-apexrift.sh` re-derives both halves on demand.

Guest compile is ~5.5 s against ~0.5 s native — ordinary QEMU overhead, not an
ApexRift cost. It is the same figure under KVM. Sizing and heap measurements
live in `docs/SELF_HOSTING.md`.

## What works today

### Boot and memory

- **Multiboot** (`-kernel`) for the fast dev loop, and a **UEFI** path reaching
  a GOP framebuffer and the firmware memory map, through `ExitBootServices` onto
  our own page tables. On a 34 GB machine the map reports a single contiguous
  32 GiB region above 4 GiB, where CMOS can only ever see what fits below the
  PCI hole.
- **A real PC, not only OVMF**: `tools/make-usb.sh` writes a UEFI-bootable USB
  stick from HEAD, and a laptop booted it on 2026-10-20 (1f85729) — the GOP
  framebuffer mapped wherever firmware puts it (912 GiB there), the heap clipped
  to the identity map on a 64 GiB machine, and a `+diag` build that draws boot
  checkpoints and faults on screen for machines with no serial port. Not gated:
  it is proven by the laptop, as the handset is by the handset.
- **Staged kernels with a fallback**, on both architectures: `kstage` stages and
  arms a kernel on the machine's own disk, the next boot enters it, and one that
  hangs is reset by a watchdog (the SoC's on begonia, a 6300ESB on x86_64) back
  into the kernel that booted it, which recognises its own stamp and stays. See
  [docs/KSTAGE.md](docs/KSTAGE.md).
- **Interrupts + timer**: 8259 PICs remapped, the 8254 PIT at 100 Hz, a `@naked`
  IRQ0 handler driving a tick counter. `idt_init` reports CPU faults over serial
  instead of triple-faulting.
- On arm64, `arch/arm64/` carries its own vectors, GIC, page tables and FDT
  parser. `mmu_arm64.kr` picks the translation regime from `a64_current_el()` —
  writing the EL1 registers from EL2 without VHE configures nothing at all, and
  that cost a week of a phone that looked like it was running.

### Storage

- **ArFS** — a real block-structured filesystem, not a flat table: a superblock,
  a block-bitmap allocator and an inode table (256 entries, scaling with the
  volume past 128 MiB) over `core/blockdev.kr`, a block-device **dispatcher**.
  4096 B blocks; 12 direct + 1024 single-indirect + a double-indirect tier per
  inode → **4,299,210,752 B (4 GiB) maximum file size**; nested directories of
  packed 64 B dirents; absolute and relative path resolution. On-disk layout:
  [docs/FORMAT.md](docs/FORMAT.md).
- Three backends behind that one seam: a RAM disk, a **virtio-blk** device, and
  **UFS** on the handset's own storage (`boards/begonia/ufs.kr`). The filesystem
  layer only ever calls `bd_read_block`/`bd_write_block`, so it did not change
  when real storage arrived.
- Fault injection (`bd_fail_*`) makes the I/O error paths provable rather than
  assumed.
- **`fsck`** checks the bitmap against what the inodes actually reference —
  leaks, unmarked blocks in use, cross-links, out-of-range pointers, unreadable
  indirect blocks — and **`fsck fix`** rebuilds the bitmap from the inodes when
  that is the only problem (it refuses on inode-tree corruption), then
  re-verifies from disk.
- **A write-ahead redo journal** for ArFS metadata (`core/fsjournal.kr`):
  opt-in, OFF by default. Stage A (format + mount + replay plumbing, 4ff1751,
  4241895) and Stage B (`fs_create` as one transaction, d3456aa) are in; the
  remaining ops and journal-on-by-default are not started.
  [docs/JOURNALING.md](docs/JOURNALING.md).
- **`crypt`** — whole-volume AES-128-XTS under the filesystem
  (`core/blockdev_crypt.kr`; `crypt format|unlock|lock|status`), x86_64 only.
  Confidentiality, **not** authentication: flipped ciphertext changes the
  plaintext undetected rather than being refused. [docs/CRYPTFS.md](docs/CRYPTFS.md).

### Programs

- **ARX containers** — ApexRift's own ELF analogue, and what `krc --emit=arx`
  produces. Magic `7F 41 52 58`, a table directory with a MANDATORY flag so
  later table kinds cannot be silently ignored, FNV-1a integrity (explicitly
  *not* authenticity), and a loader with a normative validation order.
  `docs/ARX_FORMAT.md`.
- **`/bin`** — `krc` and `kr` ship inside the kernel image and are on PATH, so
  `qemu-system-x86_64 -kernel apexrift.img` alone boots to a shell that can
  compile.
- **The shell** — the same quoting rules on both machines, from one file:
  quoted strings open only at a word's start, `>` redirects only outside them,
  and an unclosed string refuses the line. `docs/SHELL.md`.
- **Syscalls** — programs enter through `int 0x80` (DPL 3, IST 1), not a table
  of kernel function pointers, and on x86_64 also through **`SYSCALL`/`SYSRET`**.
  On arm64 the door is `SVC`, with its own vectors in `arch/arm64/a64_svc.kr`.
- **Loadable modules** — ARX containers entered at kernel privilege through a
  versioned service vtable rather than a symbol table, and **signature-checked**:
  a module must be signed, a program need not be. `docs/MODULE_FORMAT.md`.
- **Isolation** — on x86_64, ring 3 with a 2 MiB-aligned user arena mapped
  user-accessible at *every* page level while kernel memory stays
  supervisor-only. On begonia, programs have run **unprivileged at EL0 since
  2026-09-01**, which is why the kernel drops EL2→EL1 at entry: at EL2 without
  VHE, EL0 translation and EL0 exceptions are mutually exclusive, so
  unprivileged execution is not expressible at all. `docs/ISOLATION.md`.

### Networking

An Intel 8254x driver, ARP with a cache and a responder, IPv4, ICMP in both
directions, UDP, DNS with a cache, TCP (client *and* listener, with reassembly,
window scaling, SACK and TIME_WAIT), HTTP/1.1, and **TLS 1.3**.

The TLS trust path is complete: Ed25519, RSA-2048/PSS and ECDSA **P-256 and
P-384** on this tree's own bignum, a DER/X.509 parser, real chain validation
with expiry, host matching, EKU and `nameConstraints`, and a **curated root set
compiled into the image** — because a key on the filesystem is chosen by whoever
can write the filesystem. P-384 and SHA-384 exist because `kernrift.org`'s own
chain needs them, which was measured rather than anticipated. **Roughtime**
(`net/roughtime.kr`) supplies Ed25519-signed time over UDP, so the clock that
certificate expiry depends on does not itself depend on TLS. Revocation
(OCSP/CRL) is out of scope by decision and recorded as such.

`get kernrift.org /` fetches the real page and the body checksum matches host
`curl` byte for byte. The sender fills the peer's window under **RFC 5681
congestion control** — slow start, congestion avoidance, go-back-N on timeout
(d646e08); there is no fast retransmit or fast recovery.

`net/link.kr` is the seam: the whole stack above the link contains no x86-only
call, so the same protocol code runs over the PCI card on x86 and over
**CDC-EEM on USB** on the phone, which has no PCI bus at all.

`docs/NETWORK.md`, `docs/CRYPTO.md`.

### Graphical shell

A double-buffered compositor at 1024x768x32 (QEMU **ramfb**) with draggable
windows, focus/raise, a taskbar with a live clock, and a software pointer. Two
apps: an **ApexShell** terminal whose text lives in a grid model, so it
re-renders at any position, and a live System Monitor. Input is interrupt-driven
(keyboard IRQ1, mouse IRQ12) and the CPU `hlt`-idles between events. A **VGA
text console** (0xB8000, 80x25) is the fallback when ramfb is absent, running
the same shell with the same ANSI colours.

I/O is **dual**: output goes to screen *and* serial, input comes from keyboard
*or* serial, so one image is both a graphical OS and a scriptable console.

### On the handset

`boards/begonia/` — MediaTek MT6785, 1080x2340 panel, no serial pads.

- The **panel**, driven from the address LK leaves behind. Pixels need alpha
  `0xFF` or the overlay composites them away: correct address, correct stride,
  landed store, invisible.
- **Touch**, **UFS storage** read out of the phone's own `userdata` partition,
  and a **USB console** — a CDC-ACM port, so a machine with no serial and no
  network still has a wire out. The same controller carries the CDC-EEM
  ethernet link.
- **Battery voltage** off the MT6359 PMIC over PWRAP.
- **WiFi works.** 5 GHz VHT80 at **9.2–11.6 MB/s** — about twice the 2.4 GHz
  ceiling — with WPA2's full four-way handshake, association and DHCP. None of
  WPA2's crypto could be borrowed from TLS: 802.11i is specified on SHA-1 and
  AES, and this tree's TLS is ChaCha20-Poly1305 with SHA-256/512 and Ed25519, so
  seven primitives had to be built. `wifi save` keeps credentials on the handset
  and a **boot-time join** brings the link up with no cable attached — which
  makes the radio a genuine second channel, proved the day the USB console went
  quiet and the phone stayed reachable over the air.
- **Bluetooth carries a serial port.** The connectivity MCU boots its own
  firmware (`0x18002600` reaches `0x1D1E`), takes the vendor patch, returns a
  real RF calibration table and answers HCI — manufacturer `0x0046`, Bluetooth
  5.0 — and above that: SSP pairing, bonding, link encryption, L2CAP and
  **RFCOMM**, with both ends confirming the channel. The link key is persisted
  to the handset's volume and survives a reboot (`btif key load`, 652c9e9);
  there is no GAP/profile layer above RFCOMM yet.
  `docs/RADIO.md`.
- **A shell over the air.** `arsh` is an authenticated remote shell onto the
  handset: a pinned host key, a required client key, and one session carrying
  many commands. `docs/ARSH.md`.
- **The PMIC, read and decoded.** `bat` reports voltage and current, `vproc` the
  CPU rails against MediaTek's own operating-point table, and `temp` four
  on-PMIC sensors in Celsius off this handset's own eFuse trim.

`docs/PHONE.md` records the whole bring-up, including the parts that were wrong.

### Tooling

- **Our own emulators** (`tools/a64emu.kr`, `tools/x86emu.kr`), written in
  KernRift and gated against the QEMU they replace on transcripts that must
  agree byte for byte. The x86_64 half runs the real kernel
  from its first instruction and, since 2026-09-25, at a real privilege level —
  both `int 0x80` and `SYSCALL`/`SYSRET` execute at ring 3. See
  [docs/EMULATOR.md](docs/EMULATOR.md). These in-tree copies are the
  ancestors of **[Morgana_VM](https://github.com/Pantelis23/Morgana_VM)**
  (morgana-x86 and morgana-a64, GPL-3.0-only), where the emulators are developed
  now: it adds machine profiles for the two physical targets and a phone-kernel
  preflight. ApexRift's gate still runs the in-tree copies. The x86_64 half now carries an
  interrupt controller of its own — remapped PICs, the PIT, a real IDT — an
  **e1000** answering ARP and ICMP through a modelled gateway, a file-backed
  **virtio-blk** (`--disk`, 77ace59) and QEMU's **ramfb** (`--fb`, b041621). It exists because
  QEMU's device models are unobservable from inside the guest — when a witness prints nothing,
  a serial log cannot tell a kernel that faulted on its first instruction from
  one that ran to completion writing to a UART that was never wired up, and this
  tree lost hours to that ambiguity twice. It performs **real stage-1 address
  translation**, and one fixture exists specifically to make that falsifiable:
  the other four are identity-mapped, so they agreed byte-for-byte even when the
  emulator translated nothing at all. `a64_mmu_l3_witness` builds a level 3 table
  and swaps two page entries whose indices differ in bit 8, which three separate
  mutations of the walk are confirmed to break. It is still not a whole machine —
  the arm64 half models a GICv3 only as far as one timer PPI (b106506; TTBR1 is
  modelled since 2f42354), and the x86_64 half translates no addresses and
  models each device only as far as its driver reaches — so it does not replace
  QEMU yet; that is the remaining work.
- **gzip, ours** (`std/gzip.kr`, `tools/krgzip.kr`) — a real DEFLATE encoder:
  LZ77 over a 32 KiB window with lazy matching, choosing per block between
  stored, the RFC's fixed Huffman code and a dynamic code built from that
  block's own contents. MediaTek's LK gunzips its kernel or it bootloops, so a
  gzip encoder sits on the critical path between this tree and a phone that
  starts; `tools/build-begonia-boot.sh` packs every boot image with this one
  instead of Python's `gzip` module. It parses each block as a **shortest path**
  priced by the Huffman code lengths it will actually use, re-derives that cost
  model from its own output, and cuts blocks where cutting prices lower — which
  puts it **4.5% below zlib at its highest setting** (1,616,196 bytes against
  1,691,927 on a 13,510,212-byte payload; the payload carries a build id, so
  both counts move slightly per build and the ratio is the stable claim), in
  the same format any `gunzip` reads. It
  costs about forty times zlib's time; this runs once per build, and every byte
  it saves is saved on every boot. The output is judged by a decoder that is not
  ours — the system `gunzip` and `gzip -t`, which verify the CRC-32 and the
  ISIZE trailer rather than merely decoding — and the build round-trips every
  image before writing it.
- **The phone build, with no Python on it** (`tools/build-begonia-boot.sh`,
  `tools/begoniapack.kr`, `tools/mkbootimg.kr`) — packaging a boot image used
  to end in a Python script imported out of a tree that cannot be vendored here,
  so a fresh clone could compile a kernel it had no way to package. The payload
  layout, the gzip and the Android boot-image repack are KernRift now, and each
  was proven by producing a **byte-identical** artifact to the Python it
  replaced before that Python was deleted. `APEX_BUILD_STAMP` pins the build id,
  so the same source produces the same bytes. The blob slot addresses carry the
  name of the kernel constant each must equal, and both the build and the gate
  check the pair from both files — a disagreement used to be silent, and meant
  a phone that boots with no touch and nothing anywhere saying why.
- **Error registry** — every distinct failure has its own permanent numeric
  code, documented in `docs/ERRORS.md`. Codes are never renumbered, and the
  gate checks that the registry and the code agree.

## Build, run, test

You need Linux on x86_64, `git`, `curl`, `make`, `xxd` and `qemu-system-x86_64`.
Nothing else has to be installed by hand to build: the compiler bootstraps
itself.

```sh
git clone https://github.com/Pantelis23/ApexRift.git && cd ApexRift
ci/bootstrap-krc.sh   # build the pinned KernRift compiler into ci/.krc/
./build.sh            # compile the kernel, boot it for six seconds, print the serial log
./run.sh              # interactive: a shell, with krc and kr already in /bin
```

**The toolchain is pinned to a KernRift commit, not a release**
(`ci/KERNRIFT_PIN`). `ci/bootstrap-krc.sh` downloads a released `krc` binary as
a seed, clones the public KernRift repository at the pinned commit, compiles it
with the seed, and then compiles it with itself until the result reproduces
itself byte for byte (`krc3 == krc4`). The seed is only a rung: what builds
ApexRift is the pinned source, self-compiled. Every script defaults to that
compiler, so a KernRift checkout next door cannot change what the gate measures
(`KRC=...` overrides, deliberately).

The gates:

```sh
./test.sh             # the x86_64 gate against booted images; runs ./test-arm64.sh too
./test-arm64.sh       # the arm64 gate on its own, including a64emu against QEMU
./hardtest.sh                     # flake, vacuity, stress and mutation campaigns
./tools/run-krc-in-apexrift.sh    # self-host, and checksum both halves
./tools/run-uefi-probe.sh --shot  # UEFI + GOP, with a screendump check
```

For the full gate also install `qemu-system-arm` (for `qemu-system-aarch64`),
`qemu-user`, `qemu-utils`, `ovmf`, `llvm` (for `llvm-mc`), `python3` with
`python3-cryptography`, `openssl`, `strace` and `gzip`; `wine` adds the rows
that run the Windows client. A row whose tool is missing says so and skips
loudly rather than passing. `test.sh` takes about half an hour on a desktop with
KVM; `hardtest.sh` repeats it and takes hours.

**Nothing touches the phone unless you say `APEX_HANDSET=1`.** Every script in
`tools/` that can reach the phone refuses (exit 5) unless `APEX_HANDSET` is exactly
`1`; those that flash it also need **`APEX_FLASH=1`**, and the campaign that swaps
mutated kernels in needs **`APEX_MUTANT=1`**, for example
`APEX_HANDSET=1 tools/begonia-swap.sh`. Five mutation campaigns drive a real
Redmi Note 8 Pro over USB: without `APEX_HANDSET=1`, `hardtest.sh` skips
those five by name and counts them on its tally line. With it
(`APEX_HANDSET=1 APEX_FLASH=1 APEX_MUTANT=1 ./hardtest.sh`, the phone
attached), they run, and a missing phone fails; only those five are handed
the yes. A sixth campaign needs the built phone image (`build-phone/Image`,
which needs phone-os-project): it is a counted skip where phone-os-project is
absent or `APEX_NO_HANDSET` is set, and a failure otherwise. The console tool
(`build-tools/krconsole`) refuses without the yes as well.
**`APEX_NO_HANDSET=1`** refuses everything even when `APEX_HANDSET=1` is set; CI
sets it.

CI (`.github/workflows/ci.yml`) runs `./test.sh` and the hard gate on GitHub's
runners from a fresh clone, bootstrapping the compiler the same way.

### Building for the phone

`tools/build-begonia-boot.sh` builds a boot image for the Redmi Note 8 Pro. It
compiles `boards/begonia/begonia.kr`, lays out the payload, gzips it with this
tree's own DEFLATE and repacks it into an Android boot image — and for that it
needs two files that are **not** in this repository and never will be:

- the phone's **stock `boot.img`** (from the official MIUI ROM for the phone),
  whose header, ramdisk and device tree the image is built around, and
- the **NT36672A touch firmware** (`novatek_nt36672a_g7_fw01.bin`), which the
  kernel loads into the touch controller.

Both are the vendors' property. Point `APEX_PHONE_OS` at a directory holding
them in the layout the script names (it says exactly which path it tried when
one is missing), and take them from your own phone or its official ROM. The
WiFi and Bluetooth firmware is not built in at all: the kernel reads it from
the phone's own vendor partition at run time.

Flashing a kernel you built yourself onto a phone you own is at your own risk:
an unlocked bootloader is required, and this is a bare-metal kernel, not
Android.

## Design notes

- **The tree is not one file any more.** It began as a single self-contained
  `kernel.kr`; it is now `kernel.kr` (x86_64 to the bone — GDT, IDT, PS/2, VGA,
  port I/O, UEFI thunks) plus `core/`, `std/`, `net/`, `crypto/`, `arch/x86_64/`,
  `arch/arm64/` and `boards/begonia/`. The board file links only the
  architecture-neutral half and calls the *same* `fstest()` and `errtest()` the
  x86_64 gate calls.
- **Backends are chosen at import time, never dispatched at runtime.** A
  function pointer would let a kernel that forgot to select a backend link
  cleanly and fail on the first frame; a missing definition is a link error,
  which happens before the machine is in front of anyone.
- **No heap for shell/OS state.** We own the memory map, so shell-level state
  lives in fixed RAM regions. The filesystem is the exception: it lives on a
  block device addressed in 4096 B blocks.
- **NUL-terminated strings**, so the `str_eq` / `str_len` builtins apply
  directly.

## Where it is going

**A scheduler, and the SMP-safety it needs first.** This is the largest open
item and most of the others wait behind it. All eight cores start and take
posted jobs today, and a program can run on a secondary core — but its kernel
services are *forwarded to the boot core* through a mailbox, because the
console, the filesystem, the handle table and the arena are each one global with
no lock. `arch/arm64/a64_smp.kr` says it plainly: "making all of that SMP-safe
is the scheduler's work, not this step's." So exactly one core touches kernel
state, and threads, preemptive multitasking and real parallelism all sit behind
making that untrue. The first pieces exist: a kernel spinlock (`core/spin.kr`,
73c16fc) and a FIFO run queue the cores pull jobs from (`core/sched.kr`,
186d3b9) — but kernel services are still forwarded, not locked. Preemption today
is a watchdog that kills runaway spin loops, not a scheduler.

**A process model** — separate address spaces, which is what lets `kr` stop
refusing `exec` and what would let the remote shell run arbitrary programs
rather than only the built-in dispatcher. `docs/ISOLATION.md`.

**TCP congestion control** — done (d646e08): the sender fills the peer's
window bounded by an RFC 5681 congestion window. Still absent: fast
retransmit/fast recovery.

**The emulators' x86_64 devices.** Our own emulators already run the real kernel from
its first instruction, at a real privilege level, with an interrupt controller,
an e1000, a virtio-blk disk and a ramfb framebuffer — but they do not replace
QEMU as the test target yet. The roadmap
puts this **last** deliberately: it is a tool, and tools come after the thing
they measure.

**Setting Vproc, not only reading it — done (a31a66d).** `vproc` decodes both
CPU rails against MediaTek's operating-point table, and now `vproc set
<big|little> <uv>` writes one and `cpufreq` moves clock and rail together.
Writing them was the risky half — this PMIC's sibling has bootlocked this phone
in a way `fastboot` could not recover — so it went through review before it
went near the handset, and was then proven there. An opt-in DVFS governor
(`govern on`, 16d8167) builds on it. The measurement that motivated it was
already surprising: the big cluster ran 2100 MHz at 800.00 mV where the vendor
pairs 2050 with 1118.75, and correctly, on a die that rose 1.6 °C across a
twenty-second soak. That is not a licence, it is unspent temperature margin.

**An absolute state of charge**, blocked on the MT6359's coulomb counter needing
a latch *write* before it will update.

Done since this section last described the future: WiFi, Bluetooth through
RFCOMM, the UEFI PE loader, loadable modules, x86 `SYSCALL`/`SYSRET`, W^X and
EL0 on the handset, TLS trust chains with curated roots, Roughtime, staged
kernels with a watchdog fallback, storage writes, and the remote shell.

## A note on commit hashes

This repository starts from a single import commit. The short hashes quoted in
this README and throughout `docs/` (for example `1f85729`) name commits in the
development history before that import; they are kept because they date and
identify the change being described, but they cannot be looked up here.

## A note on evidence

Assertions in this tree are expected to be shown **non-vacuous** — you break the
thing being asserted and confirm that specific check fails. It is not ceremony:
it has caught an IST entry that was never wired, a user-accessible bit set only
on the leaf page level, and a framebuffer check that would have passed on the
firmware's own leftover pixels.

Numbers here come from measurements, and where a measurement contradicted a
plausible story the story was thrown away. The commit log and `docs/RADIO.md`
record the wrong turns as well as the fixes — including several confident
conclusions that were retracted in place, with the reasoning that produced them
kept underneath, because the shape of the mistake is usually worth more than the
correction.

## Licence

Copyright (c) 2025–2026 Panteleimon-Panagiotis ("Pantelis") Christou.

ApexRift is free software under the **GNU General Public License, version 3
only** ([LICENSE](LICENSE)).

- **Your programs are your own.** A program that uses ApexRift only through its
  system-call or ARX service interface is not a derivative work of ApexRift and
  may carry any licence its author chooses
  ([LICENSE-EXCEPTION](LICENSE-EXCEPTION)).
- **The app toolkit is Apache-2.0** — `std/ui.kr` and the trap layers
  `tools/build-app.sh` links into every app with it — so that linking the
  toolkit into an app does not bring the GPL with it.
- **The program-side system-call shims are Apache-2.0** — `tools/krc_shim.kr`,
  `tools/krc_shim_a64.kr` and `tools/rt_shim.kr`, which every ARX program is
  compiled with — for the same reason; the on-device compilers `krc.arx` and
  `kr.arx` are therefore Apache-2.0 throughout.
- **The Apex Sans font is Apache-2.0** — its stroke source, the generator and
  the generated tables, and the renderer `std/font_aa.kr`.
- **Files copied from KernRift stay Apache-2.0**, under KernRift's notice: the
  `std/` files it shares with KernRift's standard library.

Every source file names its licence in an `SPDX-License-Identifier` line, or,
where its bytes are pinned (vendored copies, generated files, fixtures), in
[.reuse/dep5](.reuse/dep5); `./test.sh` fails if one does neither.
[NOTICE](NOTICE) lists the Apache-2.0 parts and the third-party pieces (the two
Let's Encrypt root certificates, RFC 8448's test vectors); the licence texts
are in [LICENSES/](LICENSES/).
