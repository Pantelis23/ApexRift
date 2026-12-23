# ArFS on-disk format, version 2

The contract between a volume and any build that mounts it. **Tracked
deliberately**: until this file existed the on-disk layout was described only in
`docs/superpowers/specs/2026-08-11-arfs-filesystem-design.md`, which is
gitignored — so the one document a persistent volume outlives its creator by was
not in the repository at all. A format is a promise to future readers; a promise
kept in an ignored directory is not one.

Everything here is what `fs_mkfs` writes and what `fs_mount` refuses to mount
without. Where the two disagree, `core/arfs.kr` is the authority and this file is
the bug.

## Units

Block size is **4096 bytes**, fixed. A volume declaring anything else is refused
with `E_FS_GEOMETRY` (247) rather than adapted to: every buffer in the
implementation is one block, allocated once at `fs_bufs_init`.

All superblock fields are **u32, little-endian**, written with `store32` —
except `format_nonce`, a u64.

## Block 0 — the superblock

| Offset | Field | value | Refusal if wrong |
|---|---|---|---|
| 0 | `magic` | `0x41724653` (`"ArFS"` big-endian-read) | 245 `E_FS_NOT_ARFS` |
| 4 | `version` | 1 or 2 — both mount; 2 is stamped in place the first time a file needs the double-indirect tier (see **Version 1 → 2** below) | 246 `E_FS_VERSION` |
| 8 | `block_size` | 4096 | 247 |
| 12 | `total` | blocks in the volume | 247 if 0 or > device |
| 16 | `bitmap_blk` | 1 | 247 if ≠ 1 |
| 20 | `inode_tbl` | `1 + bitmap_blocks` | 247 if ≠ `1 + bitmap_blocks` |
| 24 | `inode_count` | 256, or `256 × bitmap_blocks` on a multi-block volume | 247 if 0, or if the table would overrun `data_start` |
| 28 | `data_start` | `inode_tbl + inode_count/32` | 247 if the inode table overruns it, or ≥ `total` |
| 32 | `root_inode` | 1 | 247 |
| 36 | `bitmap_blocks` | `ceil(total / 32768)` | 247 if ≠ `ceil(total / 32768)` |
| 40 | `journal_start` | first journal block; 0 = unjournalled | 247 if ≠ `total - journal_blks`, or < `data_start` (checked only when `journal_blks` ≠ 0) |
| 44 | `journal_blks` | journal length in blocks; 0 = unjournalled (the `fs_mkfs` default) | 247 if nonzero and < 17 |
| 48 | `format_nonce` | u64; per-mkfs value folded into every journal commit checksum, 0 on an unjournalled volume | not checked |
| 56.. | reserved | zero | not checked |

The three journal fields (4241895) were reserved-and-zero on every volume
written before them, so an older volume reads 0/0 and mounts unjournalled; the
front layout does not move, so they are a capability marker, not a version
bump. On a journalled volume `fs_mount` replays a committed transaction from
the tail region before it loads the bitmap (`core/fsjournal.kr`).

`magic` is checked before anything else, because on a non-ArFS block 0 every
field below it is whatever bytes happened to be there rather than a value.
`version` is checked next, for the same reason one level down: a version this
build does not know makes the offsets meaningless.

### Layout is computed from the volume size

One 4096-byte bitmap block holds 32768 bits (128 MiB). A volume larger than that
gets **more bitmap blocks**, and the inode table scales with it. `fs_mkfs`
computes the layout, `fs_mount` recomputes it and refuses any superblock that
disagrees, so a host tool or a later build must reproduce this exactly:

```
bitmap_blocks = ceil(total / 32768)
inode_count   = 256                    if bitmap_blocks == 1
              = 256 × bitmap_blocks    otherwise
inode_tbl     = 1 + bitmap_blocks
data_start    = inode_tbl + inode_count / 32
```

A **≤ 128 MiB volume reproduces the historical fixed layout byte-for-byte**:
`bitmap_blocks 1 → inode_tbl 2, data_start 10, inode_count 256`. So no version
bump was needed — `bitmap_blocks` itself is the capability marker.

It is **validated, not trusted**. `bitmap_blocks` must equal `ceil(total/32768)`
exactly. That refuses a future/foreign layout this build did not write, and — the
reason it is a strict equality — it also refuses an *older* build's bug: a device
over 128 MiB honestly recorded with `bitmap_blocks = 1`, which an old kernel would
mount and then decide blocks past 32768 from bytes in the inode table. Mounting
is refused (E_FS_GEOMETRY, 247), never repaired, because the volume may hold real
data a mismatched build wrote.

## Blocks 1..`bitmap_blocks` — the allocation bitmap

One bit per block, LSB-first within each byte. Bit *n* is block *n*, and it lives
in bitmap block *n* / 32768 at local bit *n* % 32768. Set means allocated.
`fs_mkfs` zeroes every bitmap block, then marks blocks 0 through `data_start - 1`
allocated — and, on a journalled volume, the journal's tail region
`[journal_start, total)` as well.

`BMP_BUF` holds **one** bitmap block at a time; `bmp_load_for` fetches the block
covering a given bit and each mutator writes that same block back. On a
single-bitmap-block volume (≤ 128 MiB) block 1 stays resident and nothing ever
reloads, exactly as before. A torn write of a bitmap block loses whatever the
resident copy had not yet flushed.

## The inode table (blocks `inode_tbl`..`data_start - 1`)

128 bytes per inode, 32 per block, `inode_count` inodes total. On a ≤ 128 MiB
volume that is 256 inodes in 8 blocks (2 through 9); a larger volume scales the
count (`256 × bitmap_blocks`) and the table moves to sit right after the bitmap.
Inode 0 is not a file — its first four bytes are stamped
`0xFF` as an allocation sentinel. Inode 1 is the root directory.

| Offset | Field |
|---|---|
| 0 | `type` u32 — 1 file, 2 directory |
| 4 | `flags` u32 |
| 8 | `size` u64 |
| 16 | `mtime` u64 |
| 24 | `nlink` u32 |
| 28 | pad |
| 32 + 4*i | `direct[i]` u32, i = 0..11 |
| 80 | `indirect` u32 — block of 1024 u32 entries |
| 84 | `dindirect` u32 — block of 1024 u32 leaf pointers, each leaf itself a block of 1024 u32 data pointers |

Twelve direct blocks (48 KiB), one single-indirect block of up to 1024 entries,
and one double-indirect block of up to 1024 leaf pointers — each leaf good for
1024 more — together give a maximum file of **1,049,612 blocks, 4,299,210,752
bytes** (12 + 1024 + 1024×1024). Exceeding it is a short write carrying
`E_FILE_MAX` (121), never a silent truncation. The volume itself is the
practical limit well before that on any real device, but the volume is no longer
capped at 128 MiB — the bitmap spans as many blocks as `total` needs (see the
layout formula above).

### Version 1 → 2

Version 2 added `dindirect` at offset 84. Every version-1 inode has that field
as zero — nothing below offset 80 changed — so every version-1 file already
reads as a valid version-2 file, and `fs_mount` accepts both 1 and 2 without
distinction.

The superblock's `version` field is left alone at 1 until it has to change: it
is rewritten to 2 (`fs_stamp_v2`, called from `file_bmap_alloc`) only the first
time some file's write actually needs a double-indirect block, so a volume
that never grows a file past the single-indirect tier's 1036 blocks can stay
marked 1 forever. The stamp is written BEFORE the block it is guarding is
allocated, deliberately: if that allocation then fails, the volume may end up
marked 2 with no double-indirect block on it anywhere, which is harmless — the
alternative ordering risks the opposite, a double-indirect pointer published
under a version that says none exist. Once stamped, an older, version-1-only
build refuses the volume outright with `E_FS_VERSION` (246) rather than
mounting it and mishandling a file it has no tier to index.

## Rebuilding block 0

Block 0 holds layout only, so a volume that lost nothing else can have it rebuilt
(`core/fsrescue.kr`; `ufs rescue` on the phone). Where each field comes from:

| Field | source |
|---|---|
| `magic`, `block_size`, `bitmap_blk`, `root_inode`, reserved | constants |
| `total`, `bitmap_blocks`, `inode_tbl`, `inode_count`, `data_start` | `fs_layout` on the device's size. A volume made smaller than its device cannot be rebuilt: the check fails on it |
| `version` | 2 if any inode has `dindirect` ≠ 0, else 1. A volume stamped 2 with no such file comes back as 1, which reads the same and is raised again when needed |
| `journal_start`, `journal_blks` | `total − 64` and 64 if the last 64 blocks are all marked used **and** the first of them carries `JFS1`; 0 if neither. One without the other is refused, unless only some of those blocks are used, which is ordinary data |
| `format_nonce` | 0 if unjournalled. Otherwise lost, and needed only by a transaction waiting for replay: with the journal empty any new non-zero value serves, with one waiting the rebuild is refused (515) |

The check reads the whole volume through the proposed fields and writes nothing. It refuses
unless block 0 is blank, inode 0 is the reserved marker, inode 1 is a directory starting at
`data_start`, every block pointer is in range and owned once, every block in use is marked
used, and every directory entry names an allocated inode. Blocks marked used that nobody owns
are normal after a power cut: they are counted and allowed. Only then is block 0 written, once,
and read back. `tests/fsrescue_host.kr` proves it on whole volumes, and `tools/rescue_meta.py`
answers the same question from a copy of the metadata, in code of its own.

## Blocks 10.. — data

Directories are the same as files, with 64-byte entries: `inode` u32 at 0, then
a NUL-terminated name of up to 60 bytes. A zero `inode` marks a free slot.

### `/lost+found`

Every mkfs creates `/lost+found` (inode 2 on a fresh volume, one directory block). It is an ordinary directory; nothing depends on its inode number.

It is `fs_mkfs`'s last step, through the ordinary mkdir path: type 2, size 4096
(64 entries), nlink 2, its one block the data block after the root's, and the
root's nlink 3. No version or format field changes, so a volume with it is an
ordinary version-1/2 volume to every kernel, old ones included, and a volume
made before it existed simply has none: `fsck fix` makes it when it first needs
it. If making it fails, `fs_mkfs` returns 0 with `E_MKFS_LOSTFOUND` (548) and
mounts nothing.

### The format's write order: block 0 is the commit point

`fs_mkfs` zeroes block 0 before its first destructive write and writes the
superblock LAST, after the root and `/lost+found` (with a flush before and
after). A format that fails, or loses power, at any write therefore leaves block
0 blank, and `fs_mount` refuses the device with `E_FS_NOT_ARFS` (245): no
half-made volume ever mounts — not a root without its directory, not a
`/lost+found` linked with the root's nlink one short. A format refused before
its first write (342, 21, or a failure of that first zeroing) leaves the device
untouched. The rows `mkfs-fail-every-write`, `mkfs-fail-every-read` and
`mkfs-crash-every-write` (tests/fsck_host.kr) prove it at every write and read.

**Both flushes are checked.** The flush before the superblock is what makes
"everything it describes is on the device first" true on a device that reorders
writes, so a failed flush there stops the format with block 0 still blank. A
failed flush after it fails the format too, since the superblock's own
durability is unknown. Either way `fs_mkfs` returns 0 with the flush's code
(`E_BD_FLUSH`, 14). The two leave different devices: after a failed flush
BEFORE the superblock, block 0 is blank and nothing mounts; after a failed flush
AFTER it, the new superblock is on the device and the new volume mounts, but it
is not known durable (a power loss may still lose it). Rows `mkfs-flush-fails-before-commit` and
`mkfs-flush-fails-after-commit` pin both.

**A failed or interrupted format destroys the previous volume.** Once its first
write (the zeroing of block 0) has landed, a format that fails or loses power
leaves the device unmountable, and the volume that was there before does not
mount again. The only exception is a failure of that very first write, which
leaves the old volume whole, and of a failure after the superblock write (only
the final flush failed), which leaves the NEW volume mountable. `fs format` and
`ufs mkfs` (and `crypt format`) say which on failure, from `fs_mkfs_fail_code()`:
they print the failing code (after **548**, the device's code under it, from
`fs_mkfs_cause()`), then

- **549** (`E_MKFS_UNFINISHED`) when the format wrote but did not commit
  (`fs_mkfs_wrote` 1, `fs_mkfs_committed` 0): not mountable now, and the text
  names the way back;
- **550** (`E_MKFS_UNFLUSHED`) when the superblock landed (`fs_mkfs_committed`
  1): the new volume mounts but is not known durable, and it is not mounted;
  the prompt names the step that mounts it (a reboot on x86_64, `crypt unlock`
  after `crypt format`, `ufs mount rw` on the phone); format again or check the
  device;
- nothing when nothing was written.

For the 549 case the next x86_64 boot names the state by `boot_dev_kind`
(kernel.kr). The phone's boot has no such classifier: it stays RAM-only
(`journal: no ArFS on userdata -- RAM only`, the 245 refusal), and `ufs rescue`
is what checks the volume.

| How far the format got | Boot reports | What helps |
|---|---|---|
| block 0 zeroed, inode table not yet zeroed | **519** (the old table still carries its `0xFF` marker) | `fs rescue` / `ufs rescue` rebuilds the OLD volume |
| inode table zeroed, new `0xFF` stamp not yet written | **517** (the old bitmap or root block, or the new bitmap, is not zero); **518** only on a disk that was blank there before | format again |
| new stamp written, superblock not | **519** (the new, half-made volume) | rescue refuses it or yields the new empty volume; format again |

`fs rescue` (x86) and `ufs rescue` (the phone) are the way back for the 519
states; formatting again is the remedy for the rest.

## Mounting

`fs_mount` reads block 0, validates every row of the table above, and takes
`total`, `data_start` and `inode_count` **from the device** rather than from this
build's constants. That distinction is the reason it exists: `fs_mkfs` sets those
globals from its own locals, so before `fs_mount` a volume was always read with
the constants of whichever build was running, whatever block 0 said.

Boot formats on **245 only**. On 246 or 247 the machine comes up without a
filesystem and prints why. Losing a mount is recoverable; formatting over a
volume you could not read is not.
