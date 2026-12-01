# ArFS journaling — wiring the redo log into the live write path

Status: DESIGN, revised after an adversarial (Fable) review that found six
catastrophic holes in the first draft. The engine (`core/fsjournal.kr`, `fsjrn`
self-test) is built and crash-tested; this is the plan to wire it in. Stages A
(4ff1751, 4241895) and B (d3456aa, 2026-10-12) are DONE; C and D are not started.
Journalling is still opt-in (`jfs_want_journal`, default OFF). The review's items
are cited as [Rn] where the fix lives.

## Goal (user directive, 2026-09-28)

**Every writable volume, on every backend, is journalled** — USB, NVMe, HDD, SSD,
virtio, ramdisk, the handset UFS. Achieved for free by wiring at the ArFS metadata
layer: the engine is `bd_read_block`/`bd_write_block`-based, every backend goes
through those, so one wiring covers all present and future devices. Caveat: the
handset UFS is read-only today (writes latched off) — journaling protects writes,
so it is inert there until writes are enabled, then applies automatically.

## What it buys

Crash-SAFE (ordered writes → at worst a recoverable leak, which `fsck fix` mends)
becomes crash-CONSISTENT: each op's metadata lands atomically or not at all, and
recovery is automatic on mount.

## On-disk format — TAIL placement

Two new u32 superblock fields plus a format nonce:
- `SB_JOURNAL_START` = 40 — first journal block. 0 = no journal.
- `SB_JOURNAL_BLKS`  = 44 — journal length. 0 = no journal.
- `SB_FORMAT_NONCE`  = 48 (u64, so the field after is 56) — a per-mkfs random/monotonic
  value, folded into every commit checksum [R7,R10].

Journal region = the **last `jblks` blocks**, `[total-jblks, total)`. The front
layout (superblock, bitmap, inode table, `data_start`) is byte-for-byte unchanged,
so layout-pinned tests and `fsspan` are undisturbed, and an old build degrades
gracefully (reads `data_start`, sees the tail marked used, does not journal). No
`FS_VERSION` bump; `SB_JOURNAL_BLKS` is the capability marker.
- Size: fixed **64 blocks (256 KiB)** — one in-flight transaction of up to
  `JFS_MAX_BLK` metadata blocks with generous headroom (raised from 32 after [R6]).
- `fs_layout` returns `jblks`; `data_start` is UNCHANGED.

**mkfs, corrected order [R7]:** (1) compute layout incl. `jblks`; (2) **zero the
ENTIRE journal region** `[total-jblks, total)`, not just the header — a prior
filesystem's committed record at the same offset would otherwise be replayed over
the fresh volume; (3) pick a fresh `SB_FORMAT_NONCE`; (4) write the superblock
(with all new fields); (5) mark `[0,data_start)` AND `[jstart,total)` used in the
bitmap; (6) `jfs_clear_header`. `free_block_count` drops by `jblks` (delta-based
tests unaffected; absolute ones re-pointed in the rollout).

**mount validation [R9] (all before replay):** refuse with `E_FS_GEOMETRY` unless
`jblks==0` OR (`jstart == total-jblks` AND `jstart >= dstart` AND
`jblks >= JFS_MAX_BLK+1` AND every journal-region bit reads used). A journal too
small to hold a committed txn otherwise makes replay silently DISCARD it.

## Recovery — replay BEFORE the bitmap load [R1,R8]

`fs_mount` order: read+validate superblock → set `sb_*` scalars →
**`jfs_replay(jstart, jblks)`** → THEN load bitmap block 0 into `BMP_BUF`. Replay
needs only the `sb_*` scalars and the raw block layer; running it before the
bitmap load means the resident `BMP_BUF` reflects the post-replay disk, not a
stale pre-transaction image (the first draft loaded the bitmap first, so a later
`blk_alloc` handed out a block replay had just marked used — two corruptions from
one line order). Assert `jfs_txn_active == 0` at mount so nothing stages during
replay.

`jfs_replay` must **distinguish a read failure from "nothing pending"** [R8]: a
`bd_read_block` error during replay makes mount REFUSE (a code), never proceed to
`fs_ready` over a half-applied transaction.

## Engine additions (core/fsjournal.kr) required before wiring

All four are DONE (Stage A.1, 4ff1751).

1. **`jfs_abort()`** [R5] — exists (`core/fsjournal.kr`). Drops the staged set AND
   `bmp_resident = BMP_NONE` (the in-memory bitmap flipped bits that were never
   applied) and preserves errno (like `ar_rollback_bi`). `jfs_stage` returning 0
   (full) must also invalidate `BMP_BUF`.
2. **`jfs_commit` refuses a non-empty slot** [R8] — read the header first; if it
   is COMMITTED (a prior op crashed after commit, apply pending), never overwrite
   it. (As built it does not replay in place — replay would reuse the staging
   buffers the new transaction occupies — it returns `JFS_SLOT_BUSY`, and
   `fs_txn_commit` unmounts with `E_FS_JOURNAL_BUSY` (392) so a remount replays.)
   A phase-3 (apply) write failure returns a
   distinct **committed-apply-pending** status, NOT 0/failure — the caller must
   NOT then `jfs_abort` or compensate (the record is durable; the next mount's
   replay finishes it).
3. **Checksum covers `magic`, `state`, and `SB_FORMAT_NONCE`** [R7,R10], not just
   seq+nblk+targets+data — so no prior life's record on the same geometry can
   validate.
4. **Seq seeded from the header at mount** [R10] — `jfs_seq` used to restart at
   1 every boot; now the cleared header records it and `jfs_replay` seeds from the
   last header's seq so sequence numbers are monotonic
   across reboots.

## Metadata interception — the overlay must cover EVERY reader and writer [R3,R4]

A transaction's staged set is the source of truth while it is open. TWO helpers
(both exist in `core/fsjournal.kr` since Stage B, d3456aa):

    fn md_write(blk, buf) { if jfs_txn_active { jfs_stage(blk,buf) } else { bd_write_block(blk,buf) } }
    fn md_read(blk, buf)  { if jfs_txn_active && staged(blk) { copy staged image } else { bd_read_block(blk,buf) } }

**Rule: every `bd_read_block`/`bd_write_block` of a METADATA-class block routes
through `md_read`/`md_write` — no exception.** The first draft named only a
handful; the review showed the omissions corrupt WITHOUT a crash. Full site list
(mutation campaign neuters each individually):
- **Writes:** `bmp_set`, `bmp_clear` (bitmap blocks); `inode_write` (inode table);
  `dir_add`, `dir_remove` (dir blocks); `file_bmap_alloc`'s three writes —
  `(ind,IND_BUF)`, `(dind,DIND_BUF)`, `(leaf,IND_BUF)` [R4].
- **Reads:** `bmp_load_for` (bitmap); `inode_read`, `inode_alloc`, `inode_free`
  (inode table — the mkdir cross-link [R3] is `inode_write(parent)` re-reading the
  table block from disk and losing the just-staged sibling inode); `dir_add`,
  `dir_remove`, `fs_lookup_i`, `fs_readdir_i` (dir blocks); `file_bmap`,
  `file_bmap_alloc`, `fs_truncate_i` (ind/dind/leaf blocks).
- DATA blocks (`bd_zero_block` of a freshly-allocated block, file payload writes)
  are NOT routed — they go straight to home; a torn data write is a bad file, not
  a corrupt FS. Invariant [R12]: **data writes are issued before `jfs_commit`** so
  its phase-1 flush orders them.

Consistency of `BMP_BUF` vs the overlay holds because every `BMP_BUF` mutation is
staged immediately (true today) AND abort/stage-full invalidates `BMP_BUF` (the
`jfs_abort` addition above).

## fsck must know the journal exists [R2]

`fs_verify_ex` used to pre-mark only `[0, data_start)`; the journal tail is
referenced by no inode, so on a clean journalled volume it reported `leaked==jblks`
and `fsck fix` would REBUILD the bitmap without those bits — handing the journal
header out as a file block. Fixes (the first three DONE in 4241895):
- `fs_verify_ex` pre-marks `[jstart, total)` as referenced (alongside
  `[0, data_start)`).
- `blk_free` refuses `n >= jstart` with its own code (mirror of `E_BLK_FREE_META`;
  it is `E_BLK_FREE_JOURNAL`, 390).
- `blk_alloc` scans `[data_start, jstart)`, not `[data_start, total)`.
- fstest's two `sb_total-1` "genuinely free tail block" rows (repair corruption)
  re-point into `[data_start, jstart)` — not yet; they still use `sb_total - 1`,
  which is safe only while journalling defaults OFF; `fsspan`'s probe is already clear of the
  tail.

## Transaction bounding + a real split protocol [R6]

Per crossing, a single `fs_write` stages inode + (new ind) + (new dind) + (new
leaf) + bitmap ≤ 5. The accumulation is the problem: +1 slot per 1024 data blocks
(a new leaf) and +1 per bitmap block crossed. `import`/`[bin]` issue ONE `fs_write`
for a whole payload (~52 MiB ≈ 13 leaves overflows 16); truncate/unlink of a
≥~2 GiB file spans >15 bitmap blocks and cannot fit at all.
- Dedicated code **`E_FS_TXN_FULL`** (391, d3456aa) returned by `md_write` when
  `jfs_stage` fills — NOT a bare 0 (which reads as a device fault with a stale errno; the
  first draft's "detect and split" claim was false).
- **Split protocol:** when a growing `fs_write` would overflow, `jfs_commit` the
  current segment AFTER staging `inode_write(fbuf)` for it, so the intermediate
  on-disk state has the inode pointing at the blocks committed so far — a
  consistent shorter file, not a leak fsck would flag. Then `jfs_begin` the next
  segment. `fs_truncate`/`fs_unlink` of a huge file free their blocks over
  multiple committed transactions the same way (each segment self-atomic).

## Staged rollout (each stage: Fable/Opus review + emulators + brutal crash tests, held local)

- **A. Plumbing + engine hardening, no op wrapped.** DONE: 4ff1751 (engine),
  4241895 (format + mount plumbing). Superblock fields + nonce,
  `fs_layout` tail region, `mkfs` (zero-region → nonce → carve → mark-used →
  clear-header), `fs_mount` (validate → replay-before-bitmap), the `jfs_abort` /
  non-empty-slot / checksum-nonce / seq-seed engine additions, fsck
  journal-awareness, `blk_alloc`/`blk_free` journal-region handling. The journal
  exists and replays clean (a no-op) but nothing writes to it. Develop with the
  default OFF (`jblks`=0) so the suite is undisturbed; a `jfsprep` self-test on a
  virtio volume exercises the journalled path (mkfs → mount → fsck clean → replay
  no-op → an injected pre-made committed record replays exactly once).
- **B. Wrap `fs_create` only,** with the FULL `md_read`/`md_write` overlay and
  `jfs_txn_active`. Crash-inject on virtio (stop after commit-before-apply,
  remount, assert all-or-nothing AND leak-free). DONE: d3456aa (2026-10-12). The
  bitmap, inode-table and directory sites route through `md_*`; the ind/dind/leaf
  sites (`file_bmap`, `file_bmap_alloc`, `fs_truncate_i`) still call `bd_*`
  directly, as `fs_create` never touches them — they fall to Stage C.
- **C. Extend to `fs_write` / `fs_unlink` / `fs_truncate` / `fs_mkdir`,** each with
  crash rows; add the split protocol; retire `ar_rollback_bi` into `jfs_abort`.
  NOT STARTED (queued).
- **D. Universal-by-default** (NOT STARTED, queued)**:** `mkfs` always carves; fix `free_block_count` test
  churn in one pass; a gate row that a fresh volume on each backend journals and
  survives an injected crash.

## Test churn to expect
- `jfstest` must refuse on `bd_is_scratch()==0` or move its scratch off the tail
  [R11] — today it scribbles free data blocks of whatever volume is mounted and
  sits 5 blocks from a real journal.
- `free_block_count` absolute assertions (few; most rows are deltas) re-pointed.
- fstest repair rows off `sb_total-1`; any assertion of exact free floors checked
  against the new `jblks` reservation.
