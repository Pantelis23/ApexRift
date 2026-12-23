# Volume encryption

AES-128-XTS over whole 4096-byte blocks, between ArFS and the block device.
`crypto/xts.kr` is the cipher, `core/blockdev_crypt.kr` is the layer,
`crypt` is the command. Error codes 300–306.

## What it protects, and what it does not

**It protects confidentiality at rest.** Anything written to the volume is
unreadable without the passphrase.

It does **not** do these, and each is stated because the gap is the kind a
reader will otherwise assume is covered:

- **Not authenticated.** XTS hides content; it does not detect tampering. An
  attacker who can write the device can flip ciphertext bits and the plaintext
  changes unpredictably within a 16-byte unit — and **undetected**. Integrity
  needs a MAC per block and somewhere to keep it, which is a second design.
- **Not protection against a running system.** The volume key is in kernel
  memory from `crypt unlock` until `crypt lock` or the next boot.
- **The block map is not hidden.** Which blocks changed, and how large the
  volume is, are visible. XTS also leaks that a block was rewritten to the same
  value: the same plaintext at the same address gives the same ciphertext.
- **The passphrase is the weak point,** not the cipher. PBKDF2 at 4096
  iterations is what WPA2 uses and what this tree already runs on the handset,
  so the cost is measured rather than guessed — and it is **not** enough against
  a serious offline attack on a short passphrase. Saying so is more useful than
  a number that pretends otherwise.

## Why XTS

| Mode | Why not |
|---|---|
| CTR | Reuses a keystream the moment a block is rewritten at the same address, and a filesystem rewrites blocks constantly. Two versions of one block XOR to the plaintext difference. Disqualifying. |
| CBC | Needs a fresh unpredictable IV per write, so one must be stored per block — and a plain sector-number IV is what made CBC-ESSIV necessary. Also leaks equality of first blocks between sectors. |
| **XTS** | Designed for this. The ciphertext depends on *where* the block is, rewriting in place is safe, and there is no per-block state to store. |

**No ciphertext stealing.** XTS needs CTS only for a data unit whose length is
not a multiple of 16, and every data unit here is one 4096-byte block. A length
that is not a multiple of 16 is **refused** (code 300) rather than handled — a
silently mishandled tail is the classic way a hand-written XTS ends up
incompatible with every other implementation while round-tripping perfectly
against itself.

## The key, and why the passphrase is not it

```
passphrase --PBKDF2-HMAC-SHA1(salt, 4096)--> KEK (16 bytes)
                                              |
volume key (32 bytes, from the RNG) --RFC 3394 wrap--> 40 bytes in the header
```

Two reasons, and the second is the one that matters:

1. Changing the passphrase rewraps 40 bytes instead of re-encrypting the volume.
2. **RFC 3394 carries its own integrity check.** A wrong passphrase is
   *detected* at unlock (code 305) rather than silently installing a wrong key.
   Without it, every block would decrypt to noise, and `fs_mount` would report
   *"not an ArFS volume"* — a true statement and a completely misleading
   diagnosis. `aes_key_unwrap` was already gated in this tree by `chaintest`.

The volume key comes from `rng_bytes`, not from the passphrase, so it has the
RNG's entropy rather than the passphrase's.

## Layout

Device block 0 holds the header, in the clear. Filesystem block *N* is device
block *N+1*.

| Off | Size | Field |
|---|---|---|
| 0 | 8 | magic: two little-endian u32s `0x41724372`, `0x79707431` ("ArCr", "ypt1" read as numbers); the bytes on the disk are `rCrA1tpy` |
| 8 | 4 | version = 1 |
| 12 | 4 | PBKDF2 iterations |
| 16 | 16 | salt |
| 32 | 40 | the volume key, wrapped per RFC 3394 |

**A plaintext header is not a weakness.** It holds a salt, an iteration count
and a wrapped key, none of which are secret — and the alternative, deriving the
location from the passphrase, would make a wrong passphrase indistinguishable
from an unencrypted volume.

**The data unit number is the DEVICE block, not the filesystem block.** They
differ by the header, and using the filesystem's number would be a silent
off-by-one that still round-trips: every block would decrypt correctly and the
volume would simply be incompatible with any other implementation of this
format.

**Zeroing is an encrypted write of zeroes**, not a raw zero. A raw zero would
leave a block that decrypts to noise, and a filesystem that reads a "zeroed"
bitmap block back as 4096 random bytes is quietly, comprehensively wrong.

## The hook is installed, not imported

`core/blockdev.kr` is imported by **eleven** entries, most of them bare-metal
witnesses with no crypto and no room for any. Calling `bdc_read()` by name there
would drag AES, PBKDF2 and key wrap into every one of them.

So the layer registers four function pointers and the dispatcher never learns
what encryption is — the same arrangement as `arena_alloc` and `arx_mod_alloc`.
`bd_raw_*` is the device and `bd_*` is what the filesystem sees; splitting them
is also what lets the crypto layer read the device **without recursing back
through itself**, which would be an infinite loop rather than a wrong answer.

## The passphrase is never an argument

`crypt unlock hunter2` would sit in the shell's history ring for the rest of the
boot and come back on the next Up-arrow — the same class of mistake as a
passphrase in a process argument list, which this project has already made once
with a WiFi PSK. Every subcommand that needs one prompts through `read_secret`,
which does not echo and does not record.

`read_secret` is a **separate function**, not a flag on `read_line`. `read_line`
echoes in eleven places, and a flag would have to be honoured by every one of
them; one missed site prints the passphrase. A reader that cannot echo because
it contains no `putc` of its input cannot be got wrong that way. What it gives
up is editing beyond backspace, which is a fair trade for something typed once.

## Testing

**`xtstest` — the cipher, against published vectors.** A round-trip test proves
almost nothing here: encrypt-then-decrypt succeeds for an XTS with the tweak
multiplication done big-endian, or with K1 and K2 swapped, or with the tweak
never advanced past the first unit. Every one of those is a cipher that works
perfectly against itself and matches no other implementation on earth — which,
for something that will hold a volume, is the worst possible outcome. So the
assertions are ciphertexts from OpenSSL's own test data (the IEEE P1619
vectors), including the 512-byte one that exercises 32 data units and the carry
that folds 0x87 back into byte 0.

**`crypttest` — the layer.** Almost every row in it would pass on a layer that
encrypted *nothing*: reads would return what writes put there, the offset would
be right, lock and unlock would behave. The row the whole thing exists for is
**"the device does NOT contain the plaintext"** — reading the raw device and
failing to find what was written through the layer is the only thing that
distinguishes an encrypting layer from a very well-tested identity function.
And "the device holds ciphertext, not zeroes", because a layer that wrote
nothing at all would also fail to match.

`tools/mutate_xts.sh` — 5 killed, 0 survived. One of those mutants breaks the
*harness*: `xt_eq` always agrees. It is killed by the two rows that assert
things are **different**, which is the argument for having negative rows at all.

`tools/mutate_cryptfs.sh` — 7 killed, 0 survived.

## Not on the handset yet

The obvious place for this is begonia, where the Bluetooth link key is written
to `userdata` in the clear. It is not wired there: `begonia.kr` does not import
`core/blockdev_crypt.kr` and has no `crypt` command. The backend is no longer
the obstacle — `blockdev_ufs.kr` has written with WRITE(10) behind its write
latch since cb9c106 (`ufs mount rw`, and `beg_journal_volume` opens it after a
successful boot mount). This layer should move over unchanged — it is above the
backend, not part of one — but that has not been done or tested on the handset.

## Queued

- **Integrity.** A MAC per block, and a place to keep it. This is the gap that
  matters most.
- **Per-file keys**, which is what Android does (FBE) and is the better answer:
  a per-file key can be discarded per secret and metadata can stay readable.
  Needs a key policy in every inode and a change to the on-disk format.
- **Somewhere better than a passphrase.** Hardware-backed key storage on the
  MT6785 is unexplored.
