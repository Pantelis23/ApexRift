# AERO-ARX — provenance and policy for containers we load. Design note.

Status: **idea, deliberately not scheduled.** Written 2026-08-14 so it is not
lost. Nothing here is implemented and nothing depends on it.

Derived from `ideas/aero/aero_win_lnx_spec_2026-01-13.txt`, which specifies an
EDR for Windows and Linux hosts. This is not a port of that. Almost none of it
survives contact with ApexRift, and the part that does is stronger here than
there.

## What does not transfer

The entire control plane. Docker, Postgres + pgvector, MinIO, NATS, mTLS, the
agent↔collector protocol, the LLM. All of it presupposes a network stack and a
POSIX host. When this was written ApexRift had neither; it has since grown its
own network stack (`net/`: an e1000 driver up through TCP and TLS 1.3), but it
still has no POSIX host and no processes.

Nor do the sensors. Sysmon, Event Logs, auditd and journald have no analogue.

What is left is small and local: a policy gate in front of `arx_load_image`, a
quarantine directory in ArFS, and a scoring function. That is the honest scope.

## Why it fits better here than on Windows or Linux

**The service set is already a complete behavioural capture point.** (Written as
"the Stage 1.5 services table"; since 9f66fb9 the capture point is the syscall
dispatcher, below.)

An ARX program is built `--target=none`, so it emits no host syscalls. Its only
way to affect anything is the kernel's service set: when this was written, the
nine-slot table the loader hands it — `con_write`, `f_open`, `f_read`,
`f_write`, `f_close`, `f_size`, `mem_alloc`, `mem_free`, `proc_exit`. Today it
is twelve services (plus `cmdline`, `time_ns`, `progname`), which programs reach
by number through `int 0x80`/`SVC` rather than through the table (9f66fb9).
That is the whole surface.

So detonation with full observability was, as first written, a POINTER SWAP —
give the program a recording table instead of the real one. Since programs stopped
calling through the table, the equivalent is a recording branch in the one
dispatcher every call goes through — `sys_dispatch` (`core/syscall.kr`, `int 0x80`
/ SYSCALL) and `a64_svc_dispatch` (`arch/arm64/a64_svc.kr`, `SVC`) — and every
file it touches, every byte
it writes and every allocation it makes is recorded, in order, with no extra
machinery. AERO-WIN needs a Hyper-V snapshot pool and a Sysmon install to get
less coverage than that.

**But observation is not containment, and the difference must not be blurred.**

When this was written the services table was the whole surface *by construction
of the toolchain*, not *by enforcement*: programs ran in ring 0, with no MMU
boundary at execution and one heap shared with the kernel. **That has changed**:
Stage 1b's privilege drop landed (3e4ebb6, e82c984) — programs run in ring 3
under SMEP on x86_64 and at EL0 on arm64, allocate from a user arena, and cannot
reach kernel memory through the page tables (see `ARX_FORMAT.md`, "Isolation
exists"). It is still one address space, not a process model.

Therefore: a recording dispatcher gives honest **observation of a cooperative
program**. Calling it a sandbox before ring 3 is entered would be a false
support claim of exactly the kind this project refuses elsewhere. AERO-ARX's
detonation tier was BLOCKED ON `ISOLATION.md` Stage 1b; that block is gone.

## The authenticity gap this fills

`ARX_FORMAT.md` is explicit that the FNV-1a checksum is integrity and not
authenticity — "a malicious file forges it trivially. [...] Do not describe this
field as a security boundary." **Signing has since landed** (5be116a): table
kind 7, SIGTAB, an Ed25519 signature with a key id, required of modules and
optional for programs. The proposal below is kept as written; the shipped
format differs (kind 7, not 6 — kind 6 became MODINFO).

The container already has the right place to put one. Table kinds 1 = SEGMENT
with 2–5 reserved, and the format adds kinds **without a version bump**, fenced
by the MANDATORY flag instead. So:

- `kind = 6 SIGNATURE`, flagged MANDATORY by the producer.
- A loader that does not understand it **refuses** rather than ignoring it,
  which is the correct failure direction and the whole reason MANDATORY exists.
- No header change, no version bump, no redesign.

The key story: the trust set is empty at boot and filled with `modkey add`;
no key is compiled in (see `ARX_FORMAT.md`, SIGTAB).

## The shape, if it is ever built

Scoring inputs available without a network, roughly in order of value:

| signal | source |
|---|---|
| origin | ESP, ArFS path, appended bundle, fw_cfg — the loader knows which |
| signature | the SIGTAB (kind 7) table and its verification result |
| first-seen | a hash index in ArFS |
| requested power | `WANTS_SERVICES`, and later which slots it actually calls |
| behaviour | the recording services layer (Stage 1b has landed) |

Gates, deterministic, in front of `arx_load_image` returning to the launcher:

- run
- run recorded
- refuse
- quarantine (move to a quarantine directory, deny load)

**Scoring proposes, the gate decides, and gate thresholds are never derived from
the artifact being judged.** That is AERO's "LLM can suggest, never decide"
boundary with the LLM removed — the useful half, which was never really about
the LLM but about keeping the decision deterministic and out of reach of the
thing being evaluated.

## When it is worth doing

Not before `ISOLATION.md` Stage 1b — which has now landed (programs run in
ring 3 / EL0), so that precondition is met. Before it, the interesting tier of
this was unenforceable, and the rest a scoring function with nothing to
protect.

Should be specced properly and adversarially reviewed before implementation,
like `ISOLATION.md` was. That review found six defects, including one that would
have left ring 3 holding port I/O while every test passed — which is precisely
the class of mistake a security feature invites.

## Related

- `ISOLATION.md` — the ring-3 work this was blocked on (landed)
- `ARX_FORMAT.md` — the container, its MANDATORY fence, and SIGTAB (kind 7),
  which closed the authenticity gap
- `BOOT_PROTOCOL.md` — the other idea note; the origin signal above is one of
  the things a single boot handoff structure would answer once instead of three
  times
