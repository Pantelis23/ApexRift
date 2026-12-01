# Randomness and ciphers

What exists: ChaCha20 (`crypto/chacha20.kr`) and a CSPRNG built on it (`core/rng.kr`) — and,
since this opening was written, everything the later sections cover: Poly1305, SHA-512/384,
X25519, Ed25519, RSA-PSS, P-256/P-384, X.509 chains, TLS 1.3, Roughtime and the WPA2 set
(`crypto/`, `net/roughtime.kr`). This file began with the two pieces that were here first, and
it is deliberately blunt about the one that cannot be tested.

## The file whose failure has no symptom

Every other bug in this tree announces itself. A wrong checksum is dropped, a wrong
sequence number stalls a connection, a wrong parse refuses. **A weak random generator
produces bytes that look perfectly random, pass every statistical test that fits in a
boot, and break TLS and SSH silently for anyone who can reproduce the state.** Nothing
observable goes wrong.

That is the whole reason `core/rng.kr` reports its source instead of just producing bytes,
and the reason the gate checks *what it says* rather than the quality of its output.

    apex:/$ rngtest
      rdrand: 0  rdseed: 0
      seeded from: jitter only  jitter spread: 94 cycles
      NOTE: no hardware source; the key is only as good as the jitter above

    apex:/$ rngtest          # under -cpu max
      rdrand: 1  rdseed: 1
      seeded from: rdseed  jitter spread: 47 cycles

**The gate runs both CPU models**, and that is the point of the section rather than
thoroughness for its own sake: the default `qemu64` advertises neither instruction, so
it exercises the fallback and must *say* it is weak; `-cpu max` advertises both and must
use them. A generator that claimed `rdseed` on a machine without the instruction, or
stayed quiet on a machine with no hardware source, passes any single-configuration test.

### The sources, and what each is worth

1. **RDSEED** — the CPU's conditioned entropy source, intended for seeding.
2. **RDRAND** — the CPU's DRBG, seeded from the same place.
3. **TSC jitter** — cycle-count differences across a fixed workload.

Both instructions are **allowed to fail**, and this is the trap that matters: they
report success in the **carry flag**, and on failure the destination register is set to
**zero**. A driver that ignores CF mixes zeroes into its pool believing they are
entropy. Under load, failure is normal rather than exceptional. `rng_rdseed` and
`rng_rdrand` retry a bounded number of times and return a validity flag.

Jitter is a **real but weak** source. On out-of-order hardware the variation between
identical loops genuinely comes from cache state, interrupts, frequency and contention.
Under an emulator it can be nearly deterministic — measured, **47–94 cycles of spread**,
which is where ApexRift usually runs. `rng_jitter_spread()` reports what was actually
observed so no caller has to take it on faith.

**Every source is mixed in, not just the best one.** If RDSEED works, jitter and the
tick counter still contribute. Adding a weak source to a strong one cannot make the
result worse, and it means a backdoored or broken instruction is not the only thing
between us and a predictable key.

### What is not here

No entropy estimation, no health tests on the raw source, no FIPS anything.
`rng_require_hardware()` exists so that code which must not proceed on jitter alone can
refuse — nothing calls it yet, and it is there ahead of need because a key agreement or
a signature nonce generated from emulator jitter is broken in a way no test will show.

## ChaCha20, and why it is checked against strangers

A cipher **cannot be tested against itself**. Wrong output is still random-looking,
still round-trips against its own decrypt, and still passes every statistical check. It
simply cannot talk to anything else in the world — or worse, is weak in a way nothing
local reveals.

So the gate compares the keystream byte-for-byte against **OpenSSL** and against
**python-cryptography**, and `tools/cc_ref.py` fails if those two disagree with each
other: if the references differ then the vector is wrong and no verdict about ApexRift
is safe.

Four vectors, each chosen against a specific way of being wrong:

| vector | what it catches |
|---|---|
| RFC 8439 §2.4.2, counter 1 | the baseline: wrong rotations, wrong round order, wrong constants |
| same key, counter 0 | a block function debugged at one counter and wrong at another |
| two blocks in one call | a stream that repeats its first block — not a stream cipher at all |
| different key and nonce | a test passing because one answer was hardcoded |

Two implementation notes that are the usual places this goes wrong:

- **The 32-bit mask on every rotation and addition is not decoration.** Without it the
  shifted-out bits stay in the upper half of a 64-bit register and every later addition
  is wrong — in a way that still looks random.
- **The output is the permuted state ADDED to the original.** A cipher that forgets that
  addition is a permutation an attacker can simply invert.

## What the toolchain had to grow

`core/rng.kr` could not be written at all until KernRift's assembler learned three
instructions (KernRift `ceea55a`, and ApexRift's pin moved for it):

    rdrand <r64>   REX.W + 0F C7 /6
    rdseed <r64>   REX.W + 0F C7 /7
    setc   <r64>   0F 92, into the register's LOW BYTE

`setc` is there because without a way to read the carry flag the other two have no
usable contract. It names a 64-bit register but writes only the low byte, so a caller
that wants a clean 0 or 1 must zero the register first — `in(_zero -> rdx)` — since a
flag read that returns `0x00000000DEADBE01` tests as true and looks like it worked.

**Every encoding was verified with `objdump`, not merely executed**, because a wrong
ModRM here is a *different instruction* that still runs and still sets a register: `/6`
versus `/7` is the only thing separating `rdrand` from `rdseed`, so "it produced a
number" proves nothing.

## What this fixed elsewhere

Three places previously admitted, in their own comments, to being predictable. All now
draw from `core/rng.kr`:

| | was | now |
|---|---|---|
| `tcp_isn` | tick counter × constant | `rng_u64()` |
| TCP ephemeral port | `sys_ticks() % 16000` | `rng_below(16000)` |
| DNS transaction id | a counter | `rng_u64() & 0xFFFF` |
| DNS source port | `sys_ticks() % 20000` | `rng_below(20000)` |
| IP identification | a counter | `rng_u64() & 0xFFFF` |

The DNS pair matter most: a transaction id and a source port are the **only two things**
an off-path attacker must guess to answer before the real resolver does, and a counter
hands over one of them for free.

**And the gate proves it reaches the wire.** A sound generator is worth nothing if the
protocols still use counters, so one row reads a capture of two exchanges and requires
the ids, ports and initial sequence numbers to differ between them — and rejects values
that differ by exactly one, which is the counter this replaced. Every `rngtest` row
above passes with sequential ids; only the capture notices.

How good any of it actually is still depends on the machine, and `rng_quality()` is the
only honest answer.


## curve25519 / X25519

`crypto/field25519.kr` (arithmetic mod 2^255-19) and `crypto/x25519.kr` (the Montgomery
ladder). Matches every RFC 7748 vector -- s5.2 v1 and v2, and the whole s6.1
Diffie-Hellman including both public keys and the shared secret.

### Why the representation is unsigned

Ten limbs, alternating 26 and 25 bits, all **unsigned**. Subtraction adds a multiple
of 2p first, using a constant whose every limb dominates the largest a carried limb
can hold.

**A correction, recorded because it was wrong in the commit that introduced this
file.** The original justification claimed KernRift has no signed integer types and
that ref10 / curve25519-donna-32 were therefore untranscribable. That is false: the
language has `int8`..`int64` with `i8`..`i64` aliases (`src/lexer.kr:428-442`) and
real signed codegen -- `SAR`, `SDIV`, `SMOD`, signed `setcc`, a `signed_lt` builtin.
Compiling `i64 a = -7` gives `a/2 == -3`, `a>>1 == -4`, `a<2` true. The error came
from grepping `analysis.kr` and `parser.kr` for the type names when they live in the
lexer -- an inference from an incomplete search, presented as a fact about the
language.

The reasons that actually hold:

- **No 128-bit arithmetic.** A 26x26 product is 52 bits, times the 19 folding factor
  ~56.3, ten summed ~59.6 -- inside uint64 with five bits spare. The 5x51 radix is
  faster but needs a 64x64 -> 128 multiply synthesised from 32-bit halves.
- **The bounds are easier to prove.** Every limb stays non-negative, so overflow is
  one inequality rather than a two-sided range, which is what made the model's
  worst-case check tractable.

A signed ref10-style port is a legitimate alternative and probably faster. Not worth
rewriting crypto that matches every RFC 7748 vector and survived 25 of 27 mutations
-- but worth knowing for **ed25519**, where ref10's signed representation is the
standard reference implementation.

### Verified before it was written, then verified again after

`tools/f25519_model.py` implements the identical scheme in Python and checks it
against arbitrary-precision integers: the 2p constant is confirmed to *be* 2p and to
dominate every carried limb; add/sub/mul match on 500 random pairs and 169 edge pairs
(0, 1, p-1, p, p+1, 2^255-1); inversion satisfies `a * a^-1 == 1`; all-limbs-at-
maximum operands reduce correctly; the second carry pass is shown to be **required**;
and the canonicalisation is the real algorithm (add 19, one carry pass, inspect the
carry out of bit 255) rather than Python's `%`.

That mattered. This code runs where a wrong carry is not an error, only a number
wrong by 2^26.

### The bug that agreed with itself

The first ladder implemented `z2 = E * (AA + a24*E)` as `E * (BB + a24*E)`. Since
`AA = BB + E`, it was short by exactly `E`. It produced a Diffie-Hellman where **both
directions derived the same wrong shared secret** -- so every internal consistency
check passed, `k1 == k2` held, and only the RFC's published vectors caught it.

Root cause was naming: the local `A`/`B`/`C`/`D` were the reverse of the RFC's, while
the comments were written against the RFC. The step now uses RFC-exact names.

### The gate

`tools/x25519_ref.py` computes everything twice -- once from RFC 7748 s5's
pseudocode in plain Python integers (sharing *no* design decision with the kernel:
no limbs, no radix, no carries), once from python-cryptography/OpenSSL -- and refuses
to emit anything if those disagree or if either misses the RFC's published vectors.
`test.sh` then compares the guest against it.

`tools/mutate_x25519.sh`: 27 mutations, **25 killed, 2 provably equivalent, 0
survivors**, in 12 seconds. It found three real gaps that the RFC vectors alone let
through, all now closed:

- **`mul_word` skipping its carry.** Its only caller adds and carries immediately, so
  the omission was invisible -- but a limb left at 2^43 feeding a full multiply gives
  a 2^69 product that overflows uint64 silently. The first attempt to cover this used
  a *sparse* value whose limbs never exceeded 2^22, so the mutant survived anyway;
  p-1, with every limb at maximum, discriminates.
- **The clamp itself.** Clearing bit 255 is unobservable through the ladder, which
  starts at bit 254 and never reads it. The gate now checks the clamped bytes against
  RFC 7748 s5 directly instead of inferring them.
- **The zero check reading only 31 bytes.** Nothing else had a value that is zero
  everywhere except the last byte.

The two equivalent mutants are recorded with proofs rather than papered over:
starting the ladder at bit 255 doubles the identity and changes nothing observable,
and the final `cswap` is always a no-op because clamping clears bit 0. Neither line
is deleted -- each is correct-and-redundant, and the redundancy is what keeps the
routine right if the loop bound or the clamp changes.


## SHA-512

`crypto/sha512.kr`. Same init/update/final shape as `std/sha256.kr`, but genuinely
64-bit words (the SHA-256 file carefully avoids ever needing one), 128-byte blocks,
80 rounds, different rotations.

**The 88 constants are derived, not transcribed.** FIPS 180-4 defines them as the
first 64 bits of the fractional parts of the cube roots of the first 80 primes (and
square roots for the initial state). `tools/gen_sha512_consts.py` computes them with
exact integer arithmetic, anchors four against the published values, and `--check`
re-verifies the file on every gate run. Eighty-eight hand-copied hex literals is
eighty-eight chances at a typo that yields a digest which is wrong but stable.

**Deviation, stated:** the bit-length trailer is 128 bits in the standard; this
carries 64 and writes the upper half as zero, capping a message at 2^61 bytes.

`tools/mutate_sha512.sh`: **33 mutations, 33 killed, 0 survivors.** Every rotation
and shift amount individually, ROTR degraded to a shift, `ch` losing its complement,
`maj` losing a term, all four schedule indices, the round count, both byte orders,
both padding boundaries, the marker, bits-vs-bytes, an initial word, a round
constant, add-vs-replace, and all three incremental-path off-by-ones.

## Ed25519

`crypto/ed25519.kr`. All three RFC 8032 s7.1 vectors — public key, signature and
verification — cross-checked against python-cryptography.

Signed arithmetic is used in the scalar reduction, which is TweetNaCl's `modL` in
base-256 limbs. `x[j] += carry - 16*x[i]*L[..]` goes negative constantly and
`(x[j]+128) >> 8` must be an **arithmetic** shift; with a logical one the carry is
enormous and the result is wrong for some inputs and right for others. Verified that
`i64` shifts are arithmetic in the freestanding kernel *and* that signedness survives
a `load64` into an `i64`, which is how the limbs are read.

**Not constant time.** Scalar multiplication is double-and-add and branches on scalar
bits. Harmless for verification (all inputs public); a real side channel for signing.
The fix is a fixed-window ladder with `cswap` — deferred, not overlooked.

`tools/mutate_ed25519.sh`: **40 killed, 3 provably equivalent, 0 survivors.** It
found seven real gaps, of which three are worth recording because they share a cause:

- **`S = L` does not test malleability.** The original row used `S = L`, which is
  congruent to 0, so `S*B` becomes the identity, the curve equation fails, and verify
  rejects for an unrelated reason — deleting the `S < L` check entirely still passed.
  **`S + L`** is congruent to `S`, so the equation still holds and only canonicality
  can reject it. That is the actual forgery the check exists to stop.
- **Off-curve and non-canonical key rejection, and the `S < L` bound, are redundant
  with later checks.** An off-curve key fails the curve equation anyway. So no
  end-to-end row can isolate them, and they are now tested by calling `ed_decode` and
  `ed_sc_lt_l` directly. The guards stay: they turn a failure into a clean rejection
  instead of a computation over a meaningless point, and the redundancy vanishes the
  moment either side is refactored.
- **Projective equality needs `(x, -y)`.** A version comparing only X passed every
  row, because a wrong signature differs in both coordinates. `(x, -y)` is on the
  curve and shares X, so it is the case that separates a full comparison from a
  partial one.

The three equivalent mutants are recorded with proofs rather than hidden. The best of
them: `modl`'s inner bound `i-12` versus `i-13` differs only by a term multiplied by
`L[19]`, and ℓ's limbs 16..30 are all zero — a proof, not a sample.


## HMAC-SHA256, HKDF, and the TLS 1.3 key schedule

`crypto/hkdf.kr`. The foundation everything in TLS 1.3 derives from: handshake keys,
application keys, the Finished MACs, key updates — all HKDF-Expand-Label over a
transcript hash.

Three layers, three published anchors: **RFC 4231** for HMAC (including the
longer-than-block key path, which TLS itself never exercises and which would
therefore sit broken until something else needed it), **RFC 5869** for HKDF, and
**RFC 8448** for the schedule. RFC 8448 is the useful one: it publishes a complete
byte-level handshake trace, and three of its secrets — `early_secret`, the `derived`
secret over an empty transcript, and `handshake_secret` from the trace's ECDHE output
— need no handshake bytes at all. So the label construction is verifiable before a
single packet exists.

Details that are load-bearing:

- **The `"tls13 "` prefix is six bytes including the space.** Dropping the space
  gives a schedule that is entirely self-consistent and cannot talk to anything.
- **HKDF-Extract's salt is the HMAC key**, and the keying material is the message.
- **T(0) is empty.** Feeding a 32-byte zero block instead is a plausible mistake
  that yields a stable wrong answer for every derivation in the protocol.

`tools/mutate_hkdf.sh`: **28 killed, 2 provably equivalent, 0 survivors.** Two rows
were wrong in ways only reading the output caught:

- **`reject_label` needs a big enough buffer.** With a 128-byte cap the *capacity*
  check fired first, so deleting the label-length check entirely still passed. The
  encoded label is 292 bytes, so the buffer must be 320 for only the label check to
  be able to reject.
- **`olen = 300` is not a rejection.** The length field is `uint16`; 300 is legal.
  The original row expected a refusal and was simply wrong about the code.

The two equivalent mutants: `if tlen != 0` and `if ilen != 0` guard calls that are
already no-ops, since `sha256_update` with length 0 adds nothing and runs no
iterations. The guards stay because they state the intent — T(0) is empty, info may
be absent — but nothing observable depends on them.


## The TLS 1.3 record layer

`crypto/tls_record.kr`. Everything after the ServerHello travels through this:
EncryptedExtensions, the certificate, both Finished messages, and all application
data. It is about 130 lines, and three of its details are the kind that produce a
record the other side silently refuses to authenticate — no framing error, no
diagnostic, just a tag that does not verify.

- **The additional data is the record header itself** — all five bytes, *including*
  the length field, which is the length of the ciphertext **plus the tag** rather
  than of the plaintext.
- **The content type moves inside the encryption.** The outer type is always
  `application_data(23)`; the real one is the last non-zero byte of the decrypted
  inner plaintext. A receiver that reads the outer type sees every record as
  application data.
- **The nonce is the sequence number XORed into the static IV** — not concatenated
  with it, and into the *last eight* of the twelve bytes. The sequence number is
  never transmitted, so a mismatch shows up only as a tag failure on the first
  record after the divergence.

### Cross-sealed, not compared

The gate does not compare bytes in one direction. python-cryptography seals records
per RFC 8446 §5.2/5.3 and the guest opens them; the guest seals one and Python opens
it. That is stronger than a byte comparison, because **a wrong nonce or wrong AAD
does not produce different output — it produces a tag that will not verify at all.**
There is no way for two implementations to agree by accident.

The derivation is additionally anchored on RFC 8448's *published* values for its
`client_handshake_traffic_secret`: key `dbfaa693d1762c5b666af5d950258d01`, iv
`5bd3c71b836e0b76bb73265f`. That trace uses AES-128-GCM, which this tree does not
implement — but the derivation is cipher-independent, so the published 16-byte key
still pins the `"key"` and `"iv"` labels, whose context is **empty** (unlike the
traffic secrets themselves, which take a transcript hash).

This one matched first try, which by this tree's standard is a reason for suspicion
rather than confidence: both published values, both Python-sealed records (`open0`
recovering the 36-byte handshake message, `open3` recovering `"hello apexrift"` with
17 bytes of padding stripped at sequence number 3), and ApexRift's own seal
byte-identical to Python's
`17030300190ca107c0d2199780a65dc37d7b98b423b7839ae4bac2523491`. The mutation campaign
is what settled it.

### The gate

16 rows in `test.sh`, driving `tests/tlsrectest.kr` — 13 of them naming a specific property
rather than a value, because a value that matches tells you less than a refusal that
fires. Seven are refusals: a tampered ciphertext, a tampered *header* (which the AAD
covers), the wrong sequence number, a lying length field, an all-zero inner plaintext
(RFC 8446 §5.4 requires rejecting it rather than guessing a content type), a
too-small output buffer, and a fragment past 2^14. Plus `still_ok` immediately after
them, because a function that refused everything would pass all seven.

`tools/mutate_tlsrec.sh`: **27 killed, 2 reasoned-redundant, 0 survivors.** Both
survivors are bounds checks that a later check already covers, and both stay:

- **`reclen < 22`** is redundant with the tag-only bound for a consistent header, and
  with the declared-length check otherwise. Its unique value is refusing `reclen < 5`
  *before* `load8(rec + 3)` reads past the end of the buffer — which no test can
  observe in an identity-mapped address space, and which is exactly why it is there.
- **`ct_len < 17`** is redundant with the all-zero-inner-plaintext rejection: a
  record with no room for a content type decrypts to nothing, and the padding scan
  then finds no non-zero byte.

Recorded in the script's `EQUIV` list with those proofs, not deleted — a redundant
bound that documents an aliasing assumption is worth more than the line it costs.


## The TLS 1.3 hello messages

`crypto/tls_handshake.kr`. The ClientHello is the only message a TLS 1.3 client sends in
the clear and the ServerHello the only one it receives in the clear, so these two are
where a wire-format mistake is still visible — and where a *missing check* is a
security hole rather than a bug.

Four of the checks are the protocol's defences, not tidiness:

- **The session id must be echoed exactly.** It carries no secret. Its entire purpose
  is that a client which sent 32 bytes and got 32 different bytes back knows something
  in the path is rewriting the handshake.
- **The downgrade sentinel** (RFC 8446 §4.1.3). A 1.3 server that ends up negotiating
  1.2 must put `DOWNGRD\x01` in the last eight bytes of `ServerHello.random`; a client
  that offered 1.3 and sees it is looking at a stripped offer. Checked *before*
  `supported_versions`, because the whole scenario is one where there is none to read.
- **A HelloRetryRequest is not a ServerHello.** They share message type 2 and are told
  apart only by `random` being SHA-256("HelloRetryRequest") exactly. A HRR's key_share
  is a **bare group id**, so a parser that misses this reads two bytes of group as the
  head of a peer public key and derives a shared secret out of nothing.
- **The suite and group must be ones we offered.** A server naming something else is
  broken or steering.

### Every refusal names its alert

Each rejection returns the alert RFC 8446 §6.2 requires, in the result's alert field,
rather than a bare zero. That is not politeness to the peer — it is what lets a test
prove a rejection happened **for the right reason**. Three times now this tree has
written a rejection row that passed while testing nothing, because the code refused the
input for some unrelated reason. Nearly every mutant in the campaign below still
*refuses* its input; it refuses it differently. A gate asserting only "rejected" would
have let most of them live.

(No `ERRORS.md` codes here, deliberately: an alert code is a protocol value the peer
will see, and inventing a parallel ApexRift numbering for the same conditions would
mean two registries to keep honest. The crypto files follow the same convention.)

### Two witnesses, because neither can do the other's job

**The parser is judged by RFC 8448**, whose published ServerHello, HelloRetryRequest
and post-retry ServerHello are pulled out of the RFC text *by machine*
(`tools/rfc8448_extract.py`) rather than transcribed — a hand-typed vector has already
cost this tree an afternoon. Addressing those blocks turned out to need all three of
line number, label and octet count: RFC 8448 contains five handshakes that reuse every
label, and lengths collide too (two distinct 90-octet ServerHellos, at lines 241 and
2440). The extractor pins the file's md5 and then checks that each vector satisfies its
own 4-byte handshake header.

The best row in the set is one nobody wrote: **RFC 8448's post-retry ServerHello names
secp256r1**, a group this tree never offers. A published, perfectly well-formed hello
that must still be refused — worth more than any synthetic mutation.

**The encoder is judged by OpenSSL**, because RFC 8448 publishes nobody's ClientHello
but its own, and a Python model written by the same hand as the KernRift encoder agrees
with it for reasons unrelated to TLS. `tools/tls_hs_interop.py` hands the bytes the
*guest* printed to `openssl s_server` and requires a ServerHello back rather than an
alert. It also checks what OpenSSL *chose*: acceptance proves the bytes parsed, but the
echoed session id and the negotiated suite prove it read the fields we meant. A one-byte
corruption of the `supported_versions` length turns the reply into alert 50, so the row
can fail.

### The gate, and what it took to make the rows real

60 reference values plus 21 named rows. `tools/mutate_tlshs.sh`: **65 killed, 6
reasoned-redundant, 0 survivors.** Getting there needed more than the RFC vectors,
because a well-formed hello leaves every guard in the file silent:

- **`grep -F` matches a substring.** A mutant that reported the key share's length as 36
  instead of 32 survived, because the expected 32 bytes are still a prefix of what it
  printed. The code was innocent; the comparison was. All six bulk-comparison loops in
  `test.sh` (and four mutation scripts) now match **whole lines**.
- **A malformed extension has to come after the ones we read.** Dropping the extension
  validator entirely survived every row, because an unbounded search finds `key_share`
  and `supported_versions` before it reaches the damage and returns success. The
  `exttail` row — a trailing extension claiming 65535 bytes of body — is the only shape
  that separates a validating parser from a searching one.
- **Nothing exercised the 24-bit length field**, since every test message has a body
  under 65536 bytes and its top byte is zero. `hs24` checks it directly.
- **The SNI bound was wrong in the other direction.** `snilen > 255` refused host names
  RFC 6066 allows; the real reason for a bound is that the length is a 16-bit field and
  that `tls_ch_len` must not wrap. Its row passes a length near 2^64, and **removing the
  bound makes that row hang** rather than print the wrong number — the strongest kind of
  row there is.

The six excused mutants are all bounds that keep a read inside its buffer while a later
check produces the same alert, each recorded with a proof rather than a shrug. One is a
**mutually redundant pair**: inside the extension walker, "no extension overruns" and
"the walk lands exactly on the block end" are the same statement — the loop exits only
at `i >= elen`, and `i` can exceed `elen` only by stepping over an extension that does
not fit. The first version of that note claimed only the forward direction, which is
exactly what let the body-bound mutant survive a run where the landing check was already
excused.


## The clock, and why a certificate check needs one

`core/cmos.kr`. Stage 1 of the certificate work (see the trust staging below) barely needs
dates, but stages 2 and 3 cannot be written without a wall clock: **a machine that guesses
the time guesses whether a certificate expired.** So the clock lands first, and it refuses
rather than guesses.

The CMOS accessor already existed in `kernel.kr` for RAM sizing; the clock is the same two
ports on the same device, so both now live in one file. Three ways to read it wrong, all
of which produce a plausible number:

- **The update race.** The RTC increments its registers about once a second and sets status
  A bit 7 while it does. A read that straddles an update sees 12:59:59's seconds beside
  13:00's minutes — once an hour, and never in a test that runs for a second. Checking the
  flag once is not enough; the fix is to read the whole set twice and require agreement.
- **BCD.** Status B bit 2 clear means every field is binary-coded decimal, which is QEMU's
  default. Read as binary, `0x59` seconds becomes 89 — still a plausible time.
- **The century.** The year register holds two digits and register `0x32` is not
  architectural, so a value outside a sane range means it is not there.

And the one that was actually wrong: **the 12-hour PM correction ran in 24-hour mode too**,
so an hour register reading 12 became 0. A clock twelve hours wrong between 12:00 and 12:59
every day. The live test against the host's clock was green, because it ran at 17:43. It
was found while writing the mutant list, not while writing the code — and the fix was
structural: `rtc_hour24` and `rtc_decode` are now **pure functions**, so a test can ask
about noon instead of waiting for it.

### The floor

`ar_unix_now()` returns 0 rather than a time when the clock reads before this image was
built (`AR_BUILD_UNIX`, bumped by `tools/stamp_build.py`). An absent device reads `0xFF` in
every register, which decodes to a well-formed "month 165"; a dead battery reads zeros,
which is "month 0". Both would otherwise produce a number a validity check would believe.
`date` surfaces the refusal as **E211** — see [ERRORS.md](ERRORS.md).

Roughtime is the upgrade path, not an alternative: it is Ed25519-signed time over UDP, so
it does not need TLS to bootstrap the time TLS needs, and it becomes worth building when
stage 3 makes expiry a security boundary rather than a sanity check.

### Two witnesses again, and a third that is a string

63 reference values plus 19 named rows. The calendar and hour rows are compared against
**Python's `datetime`** — a different algorithm from the era arithmetic in the guest, which
shifts the year to start in March so the leap day lands at the end and no month table is
needed. Both directions are implemented and **round-tripped**, which fails differently from
the comparison: a wrong month breaks the comparison, while a self-consistent pair of
inverse mistakes breaks only the round trip.

The live rows are compared against the **host's** clock, since QEMU's RTC is the host's —
the only witness that can catch a wrong register offset or a missed BCD conversion, because
those are facts about the device rather than about arithmetic. And three rows fix the clock
with **`-rtc base`**: at 12:34:56 (the hour the bug zeroed), at 23:59:59, and at a time
before the build, which must be refused.

Those three rows first demanded **one exact second**, and that was wrong — a test defect
worth recording, because it hid behind a green gate. `-rtc base` sets where the RTC
*starts*; it then runs, so a boot that crosses a second boundary reads base+1. The rows
passed five consecutive hard-gate runs on an idle machine and went red the moment the
machine was busy. The window is now **forward-only and five seconds wide**: forward-only
because a clock reading before its own base is broken in a way boot latency cannot explain.

Widening a tolerance is how tolerances lose their teeth, so this one was re-measured rather
than argued: the bases are chosen so every mutant lands far outside the window — at 12:34:56
a **swapped minutes/seconds register** reads 12:56:34, twenty-two minutes out — and the
campaign below is unchanged after the change. The pre-build row stays an exact 0, because a
refusal is not a clock reading and has nothing to drift.

The `date` row carried the same race frozen into a string comparison. What it actually
asserts is that the epoch and the ISO rendering **agree**, so it now reads both out of the
line and has the host convert the epoch itself — stronger than the frozen string, which
agreed with one precomputed instant where this agrees with an independent implementation at
whatever second the guest actually read.

`tools/mutate_cmos.sh`: **38 killed, 3 reasoned-redundant, 0 survivors.** The three are all
in the read loop: a zero clock is already caught by the floor (proved: zero is below it),
and requiring two reads to agree cannot be driven from inside the guest, because QEMU will
not hold a register set half-written to order. `rtc_same`, which the loop depends on, *is*
tested directly — including a pair differing only in the **last** field, which is the only
shape that pins the comparison's width.


## The TLS 1.3 handshake: schedule, transcript, Finished

`crypto/tls_client.kr`. This is the file where a mistake is **silent**. The record layer either
authenticates or it does not; the hello messages either parse or they do not. But a key
schedule fed the wrong transcript hash produces keys that are perfectly self-consistent —
32 bytes long, stable from run to run, and useless against any real peer. There is no error
to see, only a connection that dies later somewhere else.

Four ways to get wrong-but-consistent keys:

- **The transcript is the handshake messages, not the records.** Each message once, with
  its 4-byte header, and nothing else: no record headers, no `change_cipher_spec`, no
  padding.
- **Each secret is derived at its own point in the transcript.** `c_hs_traffic` at the
  ServerHello; the application secrets at the **server's** Finished; the resumption secret
  at the **client's**. Deriving them all at the end is the natural mistake and every result
  is still 32 bytes long.
- **The Finished MAC is not a hash of the transcript.** It is
  `HMAC(Expand-Label(traffic_secret, "finished", "", 32), transcript_hash)` — two steps, and
  skipping the first gives a MAC that is stable and wrong.
- **The server's Finished is verified with the server's secret.** Using one secret for both
  directions produces two MACs that agree with each other and with nothing else.

### RFC 8448 publishes every step, so none of that can hide

The trace prints the ECDHE shared secret, both `"derived"` secrets, the handshake and master
secrets, all four traffic secrets, the exporter and resumption secrets, all three transcript
hashes, and **both Finished MACs**. Every one is checked against a number this tree did not
compute — 43 values in all, matched exactly. The shared secret is **computed** from the
trace's own client private key and server public key rather than copied, which ties X25519
into the schedule instead of assuming it.

The three transcript points were confirmed in Python before any KernRift was written: the
server's Finished covers the transcript *through CertificateVerify*, the application secrets
*through the server's Finished*, and the resumption secret *through the client's*.

### CertificateVerify, and stage 1 of the trust staging

RFC 8448's certificate is RSA, which this tree did not implement at the time (`crypto/rsa.kr`
arrived later, `b4a0fcb`), so that half is anchored differently: python-cryptography signs the exact 130-byte structure of RFC 8446 §4.4.3 with
a real Ed25519 key, inside a real self-signed X.509 certificate, and the guest verifies it.
Four ways of being wrong must all fail — a tampered signature, an unpinned key, valid
Ed25519 bytes declared as ECDSA, and a signature over a **different transcript**, which is
the check that binds a CertificateVerify to *this* handshake rather than to any.

The key is located without an ASN.1 parser: an Ed25519 SubjectPublicKeyInfo has a constant
12-byte DER prefix, so it can be found by search. **This is not X.509 parsing and must not
be mistaken for it** — it finds a key, it does not validate a certificate. What makes it
safe here is that the key found is then required to equal a **pinned** value, so the only
thing the search can do wrong is fail to match a pin. It requires exactly one occurrence:
two is ambiguous, and choosing either would be a decision no pin can check.

### The gate, and the check the campaign found missing

43 reference values plus 28 named rows. `tools/mutate_tlsclient.sh`: **50 killed, 5
reasoned-redundant, 0 survivors.** Six cases had to be added before the last mutants could
be reached, and one of them exposed a **missing RFC requirement**:

- **RFC 8446 §4.4.2: a server's Certificate SHALL have a zero-length request context.**
  Nothing in the file could tell a context-aware parser from one that ignored the field, so
  the check simply wasn't there. It is now, and a Certificate carrying a context — legal
  from a *client* — is refused.
- **A valid Finished with trailing bytes** is the only shape that reaches the framing check;
  the MAC itself still verifies, so every other rejection row was catching something else.
- **A 24-bit certificate length** whose top byte is set cannot be reached with a real
  certificate (it would need a 64 KB literal), so the row uses a length that is impossible
  as 24 bits and plausible as 16: `0x010005`.
- **An SPKI claiming one unused bit** is what separates a 12-byte prefix match from an
  11-byte one, since the last prefix byte is the BIT STRING's unused-bit count.

The five excused mutants each carry a proof rather than a shrug. Two are worth naming: the
constant-time MAC comparison is **functionally identical** to an early-returning one — the
property is timing, which no test here can observe, so it survives by construction and must
not be "simplified" back; and copying 111 of the 112 context bytes is provably harmless
because `std/sha256.kr`'s live fields end at offset 107, with 108–111 padding. That one
becomes a kill the day the layout grows.


## HTTPS: the handshake on a real socket

`crypto/tls_conn.kr`, and `gets` in the shell. Everything above this was verified against
published vectors with no peer involved. What only a live connection tests is the part that
is not arithmetic: **where one thing ends and the next begins.**

    apex:/$ write pins kernrift.test 538fdc80…a5f4
    apex:/$ gets 10.0.2.2 kernrift.test /index.html 14433
    GET https://kernrift.test/index.html  [10.0.2.2:14433]
      handshake ok in 1060 ms
      200 -- 44 bytes of headers, 32 bytes of body
      fnv1a 0xc92bb5a7dba641d0
      | hello from openssl over tls 1.3

`openssl s_server` computed the same fingerprint over the document it served. Byte-identical
— ApexRift's own TLS 1.3, its own record layer and its own HTTP parser produced exactly the
bytes OpenSSL sent.

Four things a vector cannot check:

- **A TCP segment is not a record.** One record can arrive in four segments, and four records
  in one segment. "One read, one record" works against a fast local peer and fails against a
  slow one — the worst way for it to fail, since it holds until it meets a real network.
- **A record is not a message.** Handshake messages are coalesced into one record, and a
  certificate chain routinely spans several.
- **The epochs change under the stream**, and each has its own sequence number **starting at
  zero**. Carrying the counter across an epoch produces a nonce nobody else computes, and the
  failure surfaces on the first record of the *new* epoch rather than near the mistake.
- **`change_cipher_spec` must be ignored** (RFC 8446 appendix D.4). Treating it as unexpected
  aborts ordinary handshakes; feeding it to the transcript breaks every MAC after it.

### The pin, and what it does not promise

Stage 1 of the trust staging. `/pins` in ArFS maps a host to a public key, one per line, in
text — a trust store nobody can inspect is one nobody will notice is wrong. No chain is
walked, no name is matched, no date is checked: **a pinned key either signed this
handshake's transcript or it did not.** A smaller promise than a CA bundle makes, and one
this tree can keep. `E218` is raised **before the socket is opened**: with no pin there is
nothing to fall back to, and connecting anyway to see what the server offers would be doing
the encryption without the authentication. *(Since Stage 3, below, an unpinned host falls
back to the chain path instead; `E218` now means no pin **and** no usable trust store —
`tls_connect`, `crypto/tls_conn.kr`.)*

Twelve error codes, 212–223, one per distinct refusal — see [ERRORS.md](ERRORS.md).

### The harness had to be made hostile

18 live rows, and `tools/mutate_tlsconn.sh` — the only mutation campaign here that runs
against a **real peer**, because framing and sequencing have no published vectors. **36
killed, 7 reasoned-redundant, 0 survivors**, but the first run killed only 28 of 43: twelve
mutants survived because the harness was too kind. Each of these was added to kill one:

- **A relay that forwards 48 bytes at a time with pauses.** Against loopback every record
  arrives whole, so "the record body is not waited for" and "a partial message is treated as
  complete" both looked like working code.
- **A 35 KB document across many records**, which is what makes accumulation observable.
- **A ~20 KB certificate**, so the Certificate *message* is larger than a record and must be
  reassembled. (This also raised `TLS_HSBUF_CAP` to 64 KB: sizing it to one record works
  against a server with one small certificate and fails against the public internet.)
- **A pin differing in its last byte**, since the obvious wrong pin differs in the first and
  a four-byte comparison still catches that.
- **A wrong host name of the same length**, since `otherhost.test` is 14 characters against
  13 and a store comparing lengths alone refused it for the wrong reason.

And three refusals **no honest peer can produce**: OpenSSL will not sign badly, will not send
a bad MAC, and will not echo the wrong session id — and a corrupting proxy cannot help,
because the records are authenticated and tampering fails decryption first. So `tlsfault`
flips one bit between arrival and verification, and each row demands a *specific* code: E220
for the signature, E221 for the MAC, E215 for the echo. Without them, "the check is skipped"
and "the check works" are indistinguishable, and mutation testing said exactly that.

Of the seven excused mutants, two are worth naming. **The write counter's advance** cannot be
observed here because this flow sends exactly one record per write epoch — it is covered
offline by `tlsrectest`'s nonce rows, and becomes live-testable the day a request exceeds a
record. And **the HelloRetryRequest refusal**: this client offers exactly one group, so an
honest server either uses x25519 or gives up — OpenSSL with `-groups P-384` answers with
alert 40 rather than a retry. That a genuine retry is *recognised* is proved offline, against
RFC 8448's published HelloRetryRequest.


## Reading a certificate: DER, and the pin that is a hash

`crypto/der.kr`. Stage 1's pin found an Ed25519 key by searching for a constant 12-byte prefix,
and its own header said that was not parsing. It could not be extended: **RSA and ECDSA
SubjectPublicKeyInfos have no fixed-length shape to search for**, and reaching a public site
means reading the structure.

DER has exactly one encoding per value, and that is the only reason something this small can
parse it safely. A parser that also accepts BER's alternatives is accepting two byte strings
that mean the same thing — which is how one implementation's *"this certificate is for
example.com"* becomes another's *"this one is for evil.com"*. So the refusals are the
feature: indefinite lengths, non-minimal lengths, values that do not fit inside their parent,
high-tag-number forms, and trailing bytes after the outer `SEQUENCE`.

Two traps in X.509 itself:

- **The version field is optional.** A v1 certificate has no `[0]`, so every field after it
  sits one position earlier. Counting positions instead of checking the tag reads the serial
  number as the version — on a minority of certificates, the worst possible distribution
  for a bug.
- **The two-digit year is a sliding window.** RFC 5280 §4.1.2.5.1: 50–99 means 19xx. Reading
  it as 20xx makes a certificate that expired in 1998 look valid until 2098 — the one
  direction the mistake must not go.

Validity dates are parsed and exposed but **not enforced**: under a pinned key a date decides
nothing, and wiring a check that cannot be what keeps anyone safe would suggest that it was.

### The pin is now a hash of the whole SPKI

Not the raw key. That gives **one pin format for every algorithm**, so the store does not
change shape when the next key type arrives, and the hash covers the **algorithm identifier**
— so the same key bytes under a different algorithm are a different pin, which a search for
raw key bytes cannot tell apart.

With the SPKI authenticated by the pin, the key is read out of it and the algorithm OID is
**checked rather than assumed**: a pin that matches an RSA certificate now fails with `E226`
rather than handing 270 bytes of modulus to an Ed25519 verifier. The live gate proves exactly
that — an RSA server whose pin *matches* is refused on its algorithm.

### The gate, and the generator that was wrong

40 reference values plus 22 named rows, over real Ed25519, RSA-2048 and ECDSA P-256
certificates whose expected SPKI hash comes from python-cryptography's own
`public_bytes(DER, SubjectPublicKeyInfo)`.

`tools/mutate_der.sh`: **39 killed, 4 reasoned-redundant, 0 survivors** — but the first run
killed only 28 of 43, and **eleven of the fifteen survivors were checks no vector reached**.
Building the ten certificates that reach them exposed a fault in the *generator*: its outer
`SEQUENCE` was written with a two-byte length unconditionally, which for a 200-byte body is
itself non-minimal — so every new vector was refused by the minimality rule before reaching
the rule it was written for, and the one vector that had to *parse* did not. Three more had
the same shape and had to be rebuilt: a two-byte length below 0x100 (the short-form rule
caught the first attempt first), a four-byte length whose body had been truncated, and a
nested overrun placed on a *middle* field, where extra length still fits inside the parent
and merely shifts the walk.

The four excused mutants each carry a proof. The nicest: `while i <= want` may be widened to
`want + 1` with no observable effect, because the loop returns as soon as `i == want` — the
extra iteration is unreachable.


## RSA: a bignum, and PSS verification

`crypto/bignum.kr` and `crypto/rsa.kr`. **Verification only** — there is no private key, no CRT, and
no secret to leak by timing. Worth stating, because the same routines with a secret exponent
would be a timing oracle and the difference is not in the arithmetic, it is in what the caller
passes.

**Thirty-two-bit limbs in sixty-four-bit words**, which looks wasteful and is why this file
needs no 128-bit arithmetic at all. The identity is exact:

    (2^32 - 1)^2 + 2*(2^32 - 1)  =  2^64 - 1

A limb product plus two carries is the largest value a 64-bit word can hold, with nothing to
spare and nothing lost. Sixty-four-bit limbs would need the high half of a 64×64 product,
which x86_64 has and KernRift does not expose — and reaching for inline assembly would make
the file architecture-specific for a factor of two.

Montgomery rather than division: a multiply and a shift instead of a quotient estimate. The
transform is the part that gets forgotten, and a missing one is wrong by a factor of R *every
time* — a stable bug, not an occasional one, which is why the arithmetic is checked against
Python's `pow(b, e, n)` rather than against itself.

TLS 1.3 removed the choice of encoding: RFC 8446 §4.2.3 forbids PKCS#1 v1.5 in
CertificateVerify, so an RSA server signs with `rsa_pss_rsae_sha256`. The two encodings are
indistinguishable by length — both fill the modulus — so a verifier checking the wrong one
rejects everything and looks like it has a maths bug.

### It talks to an RSA server

    apex:/$ gets 10.0.2.2 kernrift.test /index.html 14511
      handshake ok in 1020 ms
      200 -- 44 bytes of headers, 32 bytes of body
      fnv1a 0xc92bb5a7dba641d0

A real `openssl s_server` with an RSA-2048 certificate, its RSASSA-PSS CertificateVerify
verified by this tree's own bignum. An ECDSA server, whose pin also *matches*, is refused on
its algorithm with **E226** — which is the only way to prove the key type is checked rather
than assumed.

### The campaign found dead code, and then found my mutants were wrong

`tools/mutate_rsa.sh`: **46 killed, 4 reasoned-redundant, 0 survivors.** The first run killed
36 of 52, and the sixteen survivors split three ways:

- **Two were dead code.** `bn_add` was written and never called; and the accumulator's
  Montgomery-domain 1 is always overwritten, because square-and-multiply from the top bit
  assigns before it reads. Both are gone. A mutant that cannot be killed inside a function
  nothing calls is the cheapest possible way to find that out.
- **Seven were my own mutants being wrong.** I wrote `if x != 0` → `if x != 0xFFFF` intending
  "this check never fires" — but for a byte that is **always** true, so the mutant made the
  check refuse *everything*. Four of them "survived" while testing the opposite of what their
  names said. The never-fires form is `== <impossible>`.
- **Seven were vectors that never reached the rule they named.** Each needed an input found by
  *search* rather than chosen:
  - a Montgomery pair whose raw result overflows the extra word, **and a second** that lands
    above the modulus with that word zero — two different branches, and `n − 1` squared
    reaches neither;
  - a top-bit forgery that stays **below the modulus**, since `s^e mod n` recovers `EM mod n`
    and an `EM` above `n` comes back as something else entirely (my first one was
    mathematically impossible to recover);
  - a message whose dbMask has its **top bit set**, without which clearing DB's leftmost bit
    is invisible — half of messages;
  - a signature with a **leading zero byte**, so dropping it leaves the same integer in 255
    bytes and only the length rule can object;
  - a signature where **s + n still fits** the modulus length, which is about a third of them.

The four excused mutants carry proofs. Two are nice: `n0inv` needs only four Newton steps
(each doubles the correct bits from a seed of three, so four reach 48 past the 32 needed —
the fifth is margin, and the mutant is the arithmetic saying so), and the MGF1 counter's width
cannot matter because the mask is at most 15 blocks for a 4096-bit modulus. The 16-byte hash
comparison is *unobservable* rather than equivalent: killing it needs a forgery agreeing in
the first sixteen bytes, a 2^128 search.

### A compiler ceiling that moved, and a workaround that never paid for itself

Adding these files hit **KernRift's static table limit of 1024**, with the tree at 1033. The
first response was to make the scratch buffers one arena with named offsets and to delete
twelve genuinely dead constants, which brought the tree to 1021 — three slots clear.

The limit was the thing that should move, and it did: KernRift `e12a004` raised it to **2048**,
sized from a single `STATIC_TABLE_CAP` rather than the six `alloc(1024 * n)` calls and two
bounds it had been. ApexRift pins that commit.

Measuring the workaround on the way out is the part worth keeping, because it was **a false
economy**:

> A file-scope `const` costs a static-table entry exactly as a `static` does — 1100 bare
> consts overflow a 1024-entry table. So one array plus ten named offsets was **eleven**
> entries where ten named buffers are **ten**.

The arena spent a slot to save slots, and nothing else recommended it: every call site read
`rsa_arena + RSA_O_DB + psend` where it now reads `rsa_db + psend`. It is unwound.

Two things about raising such a cap generalise. The six tables are **parallel**, indexed by
the same static number, so they must move together — and a short one is nearly undetectable,
because `alloc()` is a page-rounded `mmap` whose slack silently absorbs a few hundred extra
entries. At ~1400 statics every deliberately-shortened table survived testing; only a case
sitting just under the real ceiling caught one. That is why the cap now comes from one name:
it removes the mutant class that testing could not see.


## P-256: ECDSA, and a design verified before it was written

`crypto/p256.kr`. This closes stage 2 of the trust staging, and it started as a **defect in the
ClientHello rather than a missing feature**: `ecdsa_secp256r1_sha256` was already being
offered before any curve arithmetic existed. The rule the file states one screen above the
offer list —

> OFFERING WHAT WE CANNOT DO IS NOT A HARMLESS COURTESY — the server picks it and the
> handshake dies several messages later, somewhere much harder to read.

— was being broken by that same file. A server holding both an RSA and an ECDSA certificate
could take the offer and fail a handshake that had a working path. Most certificates on the
public internet are P-256, so this is also the difference between HTTPS against a server we
configured and HTTPS against the web.

### Jacobian coordinates cannot check themselves

`(X:Y:Z)` and `(t²X : t³Y : tZ)` are the same affine point. The representation is
**redundant**, and that is exactly what makes a wrong formula invisible: it produces a point
that is internally consistent, converts to affine without complaint, and disagrees only with
the rest of the world. Nothing the code can ask itself will notice.

So the design was written in Python first — `tools/p256_model.py` — and checked against an
**affine implementation in plain integers**, where there is no representation to be
self-consistent in. It found two real bugs before a line of KernRift existed:

  * the doubling subtracted **4·beta where the formula wants 8·beta**;
  * Shamir's index was built against the wrong table order, which **silently swaps the two
    scalars** and still lands on a point of the curve.

Both were one line. Neither would have survived contact with a real signature — and neither
would have been findable by staring at output that looks like random hex either way.

### Built on the bignum that already existed

The usual reason to special-case this prime is speed: `p = 2²⁵⁶ − 2²²⁴ + 2¹⁹² + 2⁹⁶ − 1`
admits a reduction of shifts and adds with no multiplication at all. That reduction is also a
well-known source of carry bugs, and this verifies **one signature per handshake**, so the
already-mutation-tested Montgomery code in `crypto/bignum.kr` wins on every axis that matters.

Three functions were added there — `bn_add`, `bn_add_mod`, `bn_sub_mod`. The file had
carried a note explaining that a `bn_add` was once written, never called, and removed,
because a mutant that dropped its carry could not be killed. Curve arithmetic is full of
`X + Y mod p`, so they are back — with callers, and with mutants that reach them.

### The campaign: sixteen survivors, and what each one turned out to be

The first run killed 44 and left **16 survivors**, which is the part worth recording.

**Three were bad mutants, not survivors.** They were semantic no-ops dressed as changes —
`if limbs == 0 { return 0 }` in a function never called with zero, and a "wrong multiple"
mutant that recomputed the same value by a longer route. A mutation script is code, and this
is the second time in this tree that its bugs have masqueraded as results.

**Eight were real gaps**, each closed by a vector that had to be *constructed* rather than
sampled, because a correct signature satisfies checks that are not being made:

  * a public key **off the curve, with a signature that verifies under it** — the actual
    attack, built by choosing `u1` and `u2` first and working backwards to `r`, `s` and `e`;
  * `s = n + 12345`, congruent to a valid `s`, so every reduction downstream agrees and only
    the range check can object;
  * a real curve point whose `x` is written as **x + p** — a second encoding of one key,
    which would mean two pins for one server. Only a point with a tiny `x` can be written
    that way at all, so it had to be searched for;
  * a signature with **three** integers, which the one-integer case cannot reach;
  * `(p−1) + 1`, the only input that separates a reduction on "greater than or equal" from
    one on "strictly greater";
  * and the **y** of a point whose `Z` is not 1 — every other row printed `x` alone, and all
    of those points arrived with `Z = 1`, where dividing by `Z²` and by `Z³` agree.

**Five are equivalent, with proofs**, and are listed in `tools/mutate_p256.sh` rather than
here. The shortest: removing the early return from doubling infinity changes nothing, because
with `Z = 0` the formula gives `Z3 = (Y+Z)² − Y² − Z² = 0` and the result is infinity anyway.

**Three are unobservable rather than equivalent**, which is a different claim and is made
separately: accepting `r = 0` needs a point with `x ≡ 0 mod n` whose discrete logarithm is
known; ignoring the infinity result compares against a buffer that was never written; and
skipping the reduction of `R.x` matters only in a window of about 2¹²⁸ in a field of 2²⁵⁶.

**One is a gap that is named rather than excused.** The unreduced-`y` check has no vector.
Its twin on `x` is killed, and the two checks are two identical lines — but building the `y`
vector needs a curve point with `y < 2²⁵⁶ − p`, which means solving `x³ − 3x + b = y²` for a
small `y`, and for this prime that is a cube root with `p ≡ 1 mod 3`: Adleman–Manders–Miller,
not the one-line exponentiation that `p ≡ 3 mod 4` allows for square roots.

Final: **52 killed, 9 reasoned, 0 unexplained.**

### The curve is checked, and no honest server can prove it

`id-ecPublicKey` says only "some prime-field curve". Which curve is a **parameter**, and the
whole difference between P-256 and P-384 lives there — 65 of a P-384 key's 97 bytes are a
perfectly well-formed point on nothing.

Testing that check turned out to be impossible from a real server, and the measurement is
worth keeping: a P-384 key signs only `ecdsa_secp384r1_sha384`, which this client does not
offer, so OpenSSL finds no shared signature scheme and sends an alert **before any
certificate** — E214, not E226. Serving P-384 tests the offer list, not the curve check.

So it is fault 6, applied **after the pin has matched**. Rewriting the curve earlier would
fail the pin instead and the row would pass for the wrong reason — which is the whole reason
this file's fault injection exists.


## Stage 3: a chain to a root, instead of a pin

Stages 1 and 2 pinned a key. That made the trust decision a hash the operator put in a file,
and it made everything else about the certificate **decoration**: an expired certificate
carried the key that had been pinned, a name mismatch could not arise because a pin is
per-host by construction, and no certificate ever issued another. `crypto/chain.kr` is the other
model, and the shift is not "more checks" — it is that fields which were parsed for their own
sake now decide whether a connection happens.

**A pin still wins where one exists.** That ordering is the point of staging rather than
replacing: a pinned host is trusted because the operator said so, which is a stronger
statement than "some CA vouched for it". Everything gated in stages 1 and 2 behaves exactly
as before; the CA path is what unpinned hosts get instead of a refusal.

### What a pin made irrelevant

| | under a pin | under a chain |
|---|---|---|
| dates | the key is the key, expired or not | the only thing that ends a compromised certificate's life |
| the name | per-host by construction | a root signs for anybody, so the SAN is what ties the certificate to the site |
| who may sign | no such notion | any certificate that issues another must say so, and be allowed to |

The clock matters here for the first time, which is why `ar_unix_now()` returns **0** rather
than a guess when the RTC reads before the image was built: validating dates against zero
would make every expired certificate current. That refusal is E234, and it is a refusal
rather than a default.

### The certificate signature, which is a different signature

TLS 1.3 forbids PKCS#1 v1.5 in CertificateVerify, so the handshake never needed it. Most of
the web PKI's **certificates** are signed with `sha256WithRSAEncryption`, which is v1.5, so a
chain cannot be validated without it.

**The encoding is built and compared, never parsed.** Bleichenbacher's 2006 forgeries were
not against the arithmetic; they were against verifiers that walk the encoded block looking
for the digest. With a small exponent, a parser that tolerates a short PS, or bytes after the
DigestInfo, or a sloppy length, can be handed a perfect cube whose front looks right.
Building the one block this key and this hash must produce, and comparing all of it, has no
lenient path to find. Every forgery in the vectors is **re-signed** so the arithmetic checks
out and only the encoding is wrong — including the Bleichenbacher shape itself, and the
RFC 4055 DigestInfo with absent NULL parameters, which is a real encoding and is deliberately
refused because accepting both would mean two encodings verify.

### The name, and why the Common Name is never consulted

One row exists only to prove it: a certificate whose CN is exactly the host being asked
about, carrying no SAN, must **not** match. RFC 6125 s6.4.4 deprecated CN for identity and
browsers stopped honouring it, because a CA that vets SANs while treating CN as free text
issues certificates that mean one thing to it and another to a client.

The wildcard rules are **narrower than the RFC**: only a whole leftmost label, exactly one
label deep, never the bare domain, and never `*.test`. A strict reading of RFC 6125 permits
`f*.a.com`; every browser refuses it, because that certificate covers `fbank.a.com` as well
as `foo.a.com`. An embedded NUL is a refusal rather than a terminator — `evil.test\0good.test`
is the shape where a verifier that stops at the NUL and a length-counted consumer disagree
about what they are looking at.

### The path is built, not followed

RFC 8446 s4.4.2 asks a server for a leaf-first ordered chain and permits it to be wrong, so
the walk matches issuer to subject and verifies signatures rather than trusting the list it
was handed. There are rows for a **shuffled** chain and one padded with an **irrelevant**
certificate; both must still validate. Roots are tried before the peer's own certificates, so
a peer that also sends a certificate with a root's subject cannot choose which key validates
the link.

An unrecognised **critical** extension is a refusal, per RFC 5280 s4.2. In practice that means
`nameConstraints`, which real intermediates carry: chains through one are refused rather than
validated while ignoring the limits on what that CA may issue for. This restricts which roots
are usable and is the thing to lift by implementing nameConstraints.

### The bug the vectors found, and the one the mutants found

**An intermediate that said `cA TRUE` and withheld `keyCertSign` was accepted as a CA.**
`x509_key_usage` returned 0 for two different situations — extension absent, and extension
present but unreadable — and the caller reads absent as *unrestricted*, correctly, because
many roots omit it. python-cryptography emits `03 01 00` for a keyUsage with no bits set:
present, granting nothing. So a CA explicitly granted **no** usages was read as one granting
**every** usage. Three return values now, and an empty keyUsage is refused per the RFC's
requirement that at least one bit be set.

**Neither link's signature was tested.** The campaign's first run left eleven survivors, and
the informative one was `impostor_inter` — a "forged intermediate" that turns out to be
refused by the **root** loop, because the impostor's own signature fails against the root. So
nothing in the suite pointed at the leaf-to-intermediate verification: both link
verifications could be deleted with every vector still green. `forged_leaf_link` and
`forged_direct` forge exactly one link each, leaving the rest of the chain genuine. Expired
and critical-extension **intermediates** were missing for the same reason — every such vector
had been a leaf, and the issuer-side checks are separate code.

A third finding was a check that should not have existed: `tls_ca_load` guarded against a
store that filled its read buffer, on the theory that such a read had probably been
truncated. It was redundant *and* wrong. Redundant because the store format has no slack and
its count sits at the front, so a truncated read still declares every certificate and the
parser walks off the end; wrong because a store of exactly 65536 bytes is complete and the
guard rejected it.

### The trust store

    "ARB1" | u32 count | (u32 len | DER)*        -- big-endian, as everything else on the wire

Read by four loads and a bounds check. PEM would need base64 and a line-oriented scanner
running **before any trust decision has been made**, on a file that is exactly what an
attacker would like the parser to choke on. `tools/mkcabundle.py` builds it from PEM and
prints what it packed, since the file cannot be read by eye.

It is read once per connection rather than cached. That is the slower choice and the honest
one: a cache would need invalidating when the operator edits the store, and a stale trust
store is the kind of bug discovered years later.

The store arrives in ArFS through `writehex` and `appendhex`, in pieces, because the shell
reads 512-byte lines and one root is already 370 bytes. Raising the line cap would move that
wall rather than remove it — a real Mozilla bundle is around 250 KB.

### What a review found, after all of that was green

Three independent security reviews of `chain.kr`, `der.kr` and `rsa.kr` produced no
critical finding, and seven real ones. They are recorded here because the pattern in them
is more useful than any individual fix: **every one was a place where two different
situations shared a return value, or where a check existed and nothing could reach it.**

*Absent and unreadable were the same answer.* `x509_extensions` returned 0 both for a
certificate with no extensions — which is legal, and every v1 certificate — and for one
whose extensions block would not parse. The criticality walk read 0 as "nothing to check"
and passed the second. It is tri-state now: 1 read, 2 absent, 0 malformed. This is the same
shape as the `keyUsage` bug that the chain vectors found earlier, and finding it twice is
why the third instance was looked for rather than waited for.

*Nothing said the certificate was a server's.* A leaf's `extendedKeyUsage` was parsed
nowhere. A certificate issued for client authentication, code signing or S/MIME carries a
perfectly good name and a perfectly good signature, and is not a server — and the sub-CAs
that large organisations are given are *technically constrained* precisely by this
extension, so ignoring it turns a delegation for one purpose into a CA for the whole web.
Now `E_CHAIN_EKU` (235) on the leaf and on intermediates, and deliberately **not** on trust
anchors: a root is trusted as configured, which is what every browser does.

*The leaf's key was not checked against what it was about to do.* TLS 1.3 has the leaf sign
the transcript in CertificateVerify, so `digitalSignature` is the bit that authorises the
handshake — `E_CHAIN_LEAF_USE` (236).

*An extension could appear twice.* `x509_ext_find` takes the first match while the
criticality walk saw every one, so a certificate with two `subjectAltName`s had two answers
and which one applied depended on who was asking. RFC 5280 §4.1.2.9 forbids it and
python-cryptography refuses the very vector with `DuplicateExtension`, which is a second
opinion worth having.

*A day was valid because it was under 32.* February 30 and April 31 parsed, and the era
arithmetic rolls them forward — so a `notAfter` of `300230000000Z` became the 2nd of March
and the certificate outlived its own encoding.

*The modulus and the exponent were held to different standards.* `rsa_pubkey_parse`
enforced minimal DER on the modulus and stripped a leading zero from the exponent without
asking whether one was needed, so `00 01 00 01` and `01 00 01` were two spellings of one
key. It also now refuses a modulus whose top bit is clear, because the PSS verifier takes
`emLen = nlen` and clears exactly one leftmost bit where RFC 8017 would derive `emBits`
from the real length — the choice was a second, untested arithmetic path for keys that do
not occur, or requiring the shape the code already assumes. It requires it, and fails
closed.

**And the test gap, which was the worst of them.** Every forged-link vector in the chain
suite used Ed25519. `ok_rsa_link` and `ok_ec_link` exercised the other two branches of
`x509_verify_by` with genuine signatures only — so a branch that returned 1 without looking
would have passed the entire suite. Replacing each verification with `return 1` is now a
mutant, and before `forged_rsa_link` and `forged_ec_link` existed two of the three
survived. Verifying a good signature proves nothing about a verifier. Only refusing a bad
one does.

### nameConstraints, which used to be a refusal

A CA certificate may limit what its subordinates are allowed to be called. It is the
mechanism that makes a delegated intermediate safe to hand out — "this sub-CA may issue for
`*.example.com` and nothing else" — and it is **critical by rule**, so until 2026-09-05 every
chain carrying one was refused with `E232`. That was the correct behaviour for a verifier
that could not evaluate it, and it is why real intermediates failed here.

**Two GeneralName types are evaluated: `dNSName` and `iPAddress`.** Everything else —
`rfc822Name`, `directoryName`, URI, `otherName` — fails the whole chain with `E308` rather
than being skipped, and the direction of that decision is the entire safety argument. A
constraint this code cannot evaluate is a limit somebody relied on; treating it as absent
converts "only for example.com" into "for anything", which is exactly the authority the
extension exists to withhold.

**The consequence for the other side is the opposite, and it is a proof rather than a
shortcut.** Because every constraint set that survives `E308` contains only `dNSName` and
`iPAddress` entries, a subordinate's `rfc822Name` is *provably* unconstrained: RFC 5280
applies constraints per name type, and a type with no entries in `permittedSubtrees` is not
restricted. So other name types in a subordinate are skipped safely.

**The suffix rule is the one the RFC spells out.** A constraint `kernrift.test` is satisfied
by `kernrift.test` and `www.kernrift.test` and **not** by `wwwkernrift.test` — the character
before the suffix must be a dot. `nc_suffix_trap` is that vector, and removing the dot check
is a mutant it catches by itself.

**Wildcards split the two directions, and only one of them is decidable.** Against
`permittedSubtrees`, `*.kernrift.test` is exactly equivalent to `kernrift.test`: everything
the wildcard can produce lies under it. Against `excludedSubtrees` it is not — `*.foo.com`
can produce `bar.foo.com`, so a chain excluding `bar.foo.com` must not be cleared by testing
the wildcard's stripped form. A wildcard meeting any excluded `dNSName` is refused as
unevaluable (`E308`) rather than guessed at.

**Constraints bind everything below, not just the certificate directly beneath.** Otherwise
an unconstrained sub-CA one level down would launder them away, which is the whole attack the
extension prevents. The path is remembered as it is walked and each newly adopted issuer is
applied to all of it — roots included, because a `nameConstraints` on a trust anchor is the
operator's own statement about what that anchor may vouch for. `nc_laundered` is a
three-deep chain that validates in every respect except this, and it is the vector that
catches a per-level implementation.

`nameConstraints` on a **leaf** is refused (`E307`). It only ever binds certificates below
its holder, so on a leaf it constrains nothing — and now that the OID is recognised,
accepting it would let a non-conforming certificate through the critical-extension gate with
its constraints silently ignored.

**A trap this created in the suite, worth recording.** The generator built its
"unrecognised critical extension" fixtures using OID **2.5.29.30** — which *is*
nameConstraints. The day chain.kr learned to enforce it, those two rows stopped testing the
unknown-critical path and started testing the nameConstraints parser instead, and they went
on passing with a different code until the reference values were regenerated. They now use a
private-enterprise arc that cannot acquire a meaning here, so the row cannot rot the same way
twice.

Sixteen vectors, and the campaign carries thirteen mutants across `chain.kr` and `der.kr` —
including the laundering one, which no two-deep chain can see.

## The curated root set, and the curve it forced (2026-09-25)

**Stage 3 shipped its mechanism in August and no roots.** It now ships two, in
`roots/`, compiled into the image by `tools/mkroots.py`:

| root | why it is there |
|---|---|
| ISRG Root X1 | Let's Encrypt's RSA root, and the anchor the `kernrift.org` path terminates at — X2 is cross-signed by X1 |
| ISRG Root X2 | Let's Encrypt's ECDSA root, P-384, so a server sending the *shorter* chain still validates |

**Not the Mozilla bundle**, deliberately: ~140 roots means ~140 organisations
can issue a certificate this machine believes, which is the wrong default for a
system whose premise is not trusting things by default. Two roots can be read
and argued about; a hundred and forty cannot. The cost is accepted and real — a
site anchored elsewhere will not validate until its root is added.

**Compiled in, and the filesystem file is ADDITIVE.** `ca` lives in ArFS, so
whoever can write the filesystem chooses who the machine trusts — and can delete
the file and leave it trusting nobody. Built-in roots need a reflash to change.
An operator can still add their own; an attacker who can write files cannot take
one away. `caroots` reports what the image ships, by SHA-256 over the DER,
which is the value ISRG publishes to be compared against.

### P-384 and SHA-384, because the project's own site needs them

`kernrift.org`'s chain is **P-384 above the leaf and `ecdsa-with-SHA384`
throughout** — measured on the live server, which serves that chain *whatever*
the client offers, so there is no RSA alternative. Without the curve, shipping
ISRG Root X2 would mean shipping a root that cannot be used.

* `crypto/sha512.kr` gains SHA-384: the same block size, constants, rotations
  and padding, differing only in the initial state and in emitting six words of
  eight. `sha512_final` split into `sha512_pad` + `sha512_emit` so there is one
  copy of the 111/112 boundary, not two.
* `crypto/p384.kr` is P-256's arithmetic at 12 limbs. That is a fact about the
  curves, not a shortcut: **both have a = −3**, which is the single property the
  doubling factorisation `3(X−Z²)(X+Z²)` depends on.
* `crypto/chain.kr` dispatches on the signature OID's **last byte** —
  `1.2.840.10045.4.3.2` and `.3` are both eight bytes, so length cannot select
  between them — and requires the curve to match the hash. The two pairings that
  occur are supported; everything else is refused rather than approximated,
  because handling a P-256 key with SHA-384 honestly means SEC 1 truncation,
  which is a third path with its own off-by-one and appears in no chain met here.

**`tools/ec_model.py` is the design, parameterised by curve and checked on
both** — so a change that breaks P-256, where the answers have been known-good
since 2026-08-18, is caught before anything is believed about P-384. It earned
that immediately: its first version dropped the **top word** of the CIOS
accumulator and was wrong on 466 of 2000 multiplications while looking
reasonable. `bn_mont_mul` had always handled that word; the model had not.

**And the port's own bug is worth recording.** `p384.kr` was transformed from
`p256.kr` mechanically, and the transform rewrote `, 32)` but not `> 32` — so
`rlen > 32` survived as a bound on `r` and `s`, which on this curve run to 48
bytes. It **rejected every real signature** and still refused every forged one:
40 of 48 vectors "passed". Only the refusal vectors made it visible.

## Roughtime, and what verifying one response actually proves (2026-09-25)

`net/roughtime.kr`. Ed25519-signed time over UDP, so it needs **no handshake,
no certificate chain and no clock** — which is what lets it bootstrap the time
TLS needs. `rtime` runs it from the shell; **measured against a live server**,
ApexRift in QEMU verified `roughtime.int08h.com` end to end.

Four checks, in order, each load-bearing:

1. **CERT under the server's long-term key** — the only key an operator pins.
2. **SREP under the *delegated* key** from DELE. Checking it under the
   long-term key instead refuses every honest response.
3. **The Merkle root, recomputed from *our* nonce.** Without this the signature
   is over somebody else's request and a recorded reply is indistinguishable
   from a fresh one — the entire reason a nonce is sent.
4. **MIDP inside [MINT, MAXT].** A delegation that does not cover the moment it
   asserts is a claim the long-term key never authorised.

**Written against a model that was checked against a real server first**
(`tools/roughtime_model.py`), and that earned its place immediately: its first
version **truncated the Merkle hashes to 32 bytes**. Both signatures still
verified, the delegation still checked out, and only the root disagreed. The
hashes are **full SHA-512, 64 bytes**.

**The KernRift side then made its own version of the same mistake**, and it is
worth recording because it is pure arithmetic on a string: the delegation
context `"RoughTime v1 delegation signature--"` is **35 characters — it ends in
two dashes** — so the context is 36 bytes with its NUL. Counted as 35, the
terminator lands on the second dash and signs a different string. Every valid
response was refused and every invalid one still was, which looks exactly like
a bad server. The response context is a *different* length (31 + NUL = 32),
which is why each is spelled out rather than shared.

**One server is not a clock.** Roughtime's real guarantee is that a server
which lies can be *proved* to have lied, by showing its signed response beside
another's — and that needs two. `net/rt_servers.kr` ships one today
(`roughtime.cloudflare.com` did not answer the classic request format when this
was measured, and a key for a server that does not respond is a row that can
only be red). Nothing writes the RTC from a single source; `rtime` reports the
difference and leaves the decision alone.

### What is still missing

**Revocation.** No OCSP, no CRLs. A certificate stays valid here until it expires, which is
the gap this section exists to name rather than leave implied.

**Roughtime.** ~~Still open.~~ **DONE 2026-09-25**, `net/roughtime.kr`, verified live from
QEMU against a real server. The paragraph that used to argue for building it is kept below
because the argument is why it exists: the clock was the CMOS RTC with the build date as a
floor, which is enough to refuse an obviously wrong time and not enough to stop a machine
whose RTC has been set backwards inside a certificate's validity window. Roughtime is
Ed25519-signed time over UDP, so it does not need TLS to bootstrap the time TLS needs.

**One server is not two, and the code says so.** Roughtime's actual guarantee is not that a
server tells the truth — it is that a server which *lies* can be **proved** to have lied, by
showing its signed response beside another's. That proof needs at least two, and
`net/rt_servers.kr` carries one. What is there is a signed clock from someone we picked,
which is far better than an unauthenticated one and is not the whole of what Roughtime
offers.

## WPA2, which needed seven primitives none of TLS could lend

**None of this existed before 2026-09-02, and none of it could be borrowed.** TLS 1.3 here
is ChaCha20-Poly1305 with SHA-256/SHA-512 and Ed25519 — chosen deliberately, and every one
of those choices is the wrong shape for 802.11i. WPA2 is specified on **SHA-1** and **AES**,
neither of which this tree had, and specifying a cipher is not a matter of taste when the
other end is a router that will not negotiate.

Seven files, each judged against the standard's own published vectors by a Python oracle
that anchors itself before it judges anything (`tools/wpa2_ref.py`, `tools/sha1_ref.py`):

| file | what | oracle |
|---|---|---|
| `crypto/sha1.kr` | FIPS 180-4 | `hashlib`, anchored on FIPS 180 |
| `crypto/hmac_sha1.kr` | RFC 2104 | `hmac`, anchored on RFC 2202 |
| `crypto/pbkdf2.kr` | RFC 2898, 4096 iterations | `hashlib.pbkdf2_hmac`, anchored on RFC 6070 |
| `crypto/aes.kr` | AES-128, forward | `cryptography`, anchored on FIPS-197 |
| `crypto/ccm.kr` | RFC 3610 (CCMP) | `AESCCM`, anchored on RFC 3610 |
| `crypto/wpa2_ptk.kr` | 802.11i PRF, PTK, EAPOL MIC | from-spec reimplementation — **weaker, see below** |
| `crypto/keywrap.kr` | RFC 3394 + the AES inverse | `cryptography.keywrap`, anchored on RFC 3394 §4.1 |

`wpa2test` is 21 gate rows and `sha1test` 11.

### SHA-1 is here on purpose, and only for this

SHA-1 is broken for collision resistance and this tree says so in the file's own header.
WPA2-PSK is specified on HMAC-SHA1, where the break does not apply, and no amount of
disapproval changes what the AP will accept. What matters is that it cannot leak into
anything that has a choice: `crypto/sha1.kr` states where it may and may not be used, and
nothing in the kernel outside the WPA2 files (and `sha1test`) imports it. The one other
importer is the host tool `tools/mkbootimg.kr` (`7ee49b2`), because Android's boot-image
header defines its `id` field as SHA-1 — a format field nothing reads back to trust an image.

### The seventh was found by re-reading my own claim

`crypto/aes.kr` shipped with a header stating it was encryption-only, and that this was not
a shortcut: CCM is CTR plus CBC-MAC, and **neither ever calls the inverse cipher**. That
reasoning is correct, and it is why the file has no dead code. It is also why the crypto was
reported done when it was six of seven.

What it missed is that WPA2 is not only CCMP. Message 3 of the four-way handshake carries the
**GTK wrapped under the KEK** with AES Key Wrap, and unwrapping *is* the inverse cipher. The
failure that omission buys is the worst kind: a supplicant derives a perfect PTK, decrypts
unicast traffic, and receives no broadcast or multicast at all — **ARP replies included**, so
it cannot resolve a gateway it can otherwise talk to. A connection that half works is harder
to diagnose than one that does not.

The inverse lives in `crypto/keywrap.kr` rather than `aes.kr` so that `aes.kr`'s claim stays
true of `aes.kr`, and the inverse arrives with the caller that needs it.

### The default IV is an integrity check, and one mutant proves it

RFC 3394 fixes A to `0xA6A6A6A6A6A6A6A6` and unwrapping verifies it. That single comparison
is the whole difference between a refusal and 32 bytes of plausible garbage installed as a
group key, so it is compared in constant time — a byte-at-a-time early return leaks how much
of A matched.

Five mutants, each killed by the row that should catch it:

| mutant | killed by |
|---|---|
| the check always **rejects** | `kw_verify`, `kw_plain` |
| the check always **accepts** | **`kw_corrupt` alone** |
| InvShiftRows rotated the forward way | `aes_roundtrip`, `kw_verify`, `kw_plain` |
| the wrap counter `t` off by one | `kw_wrapped`, `kw_verify`, `kw_plain` |
| one InvMixColumns coefficient wrong | `aes_roundtrip`, `kw_verify`, `kw_plain` |

The second row is the one worth reading. An unwrap that never checks the IV passes **every
other assertion in the suite** — it round-trips against itself perfectly. Only deliberately
corrupting a wrap and demanding a refusal catches it, which is the same lesson the forged-link
vectors taught in the chain suite: verifying a good input proves nothing about a verifier.

The off-by-one counter is the mirror image. It is entirely self-consistent — wrap and unwrap
agree, the round trip succeeds — and is caught only because RFC 3394 §4.1 publishes what the
ciphertext must actually be. Self-consistency is not correctness when the other end of the
conversation is a router.

### Where the evidence is weaker, stated rather than implied

`crypto/wpa2_ptk.kr` is the one file whose oracle is a **from-spec reimplementation** in
`tools/wpa2_ref.py`, not an independent library like `hashlib` or `cryptography`. A separate
code path written from the same standard catches transcription errors; it does not catch a
shared misreading of the standard.

Two things carry weight anyway. The PMK fed into it is one of the two IEEE 802.11i vectors
that **are** gated against published values. And the PTK's inputs are **sorted** — each end
knows the addresses and nonces in a different order, so concatenating them in local order
yields two different PTKs, both internally consistent, whose only symptom is a MIC that never
matches. The gate derives the PTK a second time with both pairs swapped and requires the same
48 bytes. That is a property no amount of agreeing with myself can fake.

### What this did not mean, and what happened next

This was arithmetic, and at the time nothing here had spoken to a radio: the handshake's
maths was ready for a WiFi data path that did not exist, and a working four-way handshake
still needed the 802.11 station MAC, EAPOL frames, and a chip that could carry them.

**All three arrived.** The radio associates, the four-way handshake completes against a real
access point, and the link carries 9.2–11.6 MB/s on 5 GHz VHT80 — see `docs/RADIO.md`. The
primitives below are no longer waiting on anything.
