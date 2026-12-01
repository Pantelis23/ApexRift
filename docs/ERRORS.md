# ApexRift error codes

Every distinct failure in ApexRift has its own number. Given a code you can look up
exactly what went wrong and where it is raised.

## Rules

1. **`0` means success.** Error codes run from **1** upward.
2. **One code per distinct condition.** "Name longer than 59 bytes" gets its own number;
   it is never lumped into a generic "bad argument".
3. **Codes are permanent.** Once a number appears here it is never reused for a
   different meaning and never renumbered, even if the condition is removed. Retired
   codes are marked `RETIRED` and left in place.
   It is the **number** that is permanent, not the mnemonic. A code may be **renamed**,
   and its stated scope **widened**, while the underlying condition is unchanged — for
   instance when a second command turns out to meet the very same condition, and the
   old name only named the first one. What is forbidden is repointing a number at a
   *different* condition. `E_SH_FSTEST_REFUSED` → `E_SH_SELFTEST_REFUSED` is exactly
   this: one condition ("a volume-reformatting self-test was run outside `/`") whose
   name had only ever named the first command to meet it. **145** widened the same way
   without needing a rename, picking up `cd` alongside `rmdir`.
4. **New codes take the next free number** (see *Next free code* at the bottom),
   regardless of which layer they belong to. The layer grouping below is for reading;
   the numbering is a flat allocation.
5. **Propagation does not allocate a new code.** If `fs_mkdir` fails because
   `inode_alloc` had no free inode, the reported code is the inode-exhaustion code —
   not a second "mkdir failed" code. The original cause survives to the user.

   **Contextual-supersede exception — the criterion comes first.** A caller may stamp
   its own code over a callee's **only when its code names an operation-level
   CONSEQUENCE that holds regardless of which cause the callee reported**. A code whose
   meaning asserts a **CAUSE** ("ran out of blocks", "no such file") must never be
   stamped over a possibly different cause: that is mislabelling, which is worse than
   vagueness. Anything failing the criterion propagates unchanged. Test it by asking
   whether the caller's sentence would still be true if the callee's reason were
   swapped for any other reason it can give.

   The sites qualifying today are, **illustratively — this list is not exhaustive**, and
   a new site that meets the criterion needs no amendment here:

   - **20** `E_FMT_ROOT_BLOCK` (`fs_mkfs`, root `blk_alloc`) — "the format failed" is
     true whether the allocator was full or the device faulted.
   - **66** `E_DIRENT_UNHOOK` (`dir_unhook_failed`) — the *narrowest* of them: it
     supersedes only `dir_remove`'s `E_NOENT`, because every removal path has just
     resolved the name it is unhooking, so "no such file" is a statement the caller
     knows to be misleading. Every other cause `dir_remove` can report is more specific
     than "the unhook failed" and is propagated unchanged.
   - **67** `E_DIR_BLOCKS_LEAK` (`dir_free_blocks`) — the block is out of the inode and
     possibly still marked in the bitmap; that is a leak whatever `blk_free` objected to.
   - **142** `E_SH_CWD_TRUNCATED` and **143** `E_SH_CWD_DRIFT` (`rebuild_cwd_path`) —
     the walk can bail for three reasons (depth cap, broken `..`, child absent from its
     parent) and all three leave the identical consequence: `cwd_path` is about to be
     wrong. Which of the two codes applies is decided by *how much* was collected, not
     by the callee's reason.

   All of these describe state the callee structurally cannot express.
6. **The shell surfaces codes, it does not invent them.** A command prints the code it
   received from the filesystem. Only genuinely shell-only conditions (a missing
   argument, no mounted filesystem) get their own numbers.
7. **No code a UI service (syscalls 13-16) can return is ever 1.** Those services return
   1 for success (SPEC section 4.1, `2026-10-20-app-foundation-design.md`; `docs/UI.md` from
   Plan A T3), so a refusal of 1 would read as success.

## How a code reaches the caller

KernRift functions return a single `u64`, so a function that returns a value (an inode
number, a byte count) cannot also return a code. Therefore:

- Functions **keep** their existing success/failure signalling — inode-returning
  functions return `0` on failure, `fs_read`/`fs_write` return `FS_ERR`, boolean
  functions return `1`/`0`.
- On **any** failure a function sets the global last-error to its specific code from
  this table.
- `ar_errno()` reads it; `ar_strerror(code)` renders the short name for printing.
- The last-error is cleared at the entry point of each public API call, so a stale code
  from an earlier operation can never be misread as the current one.

Status column: **live** = already reported today · **silent** = the condition exists in
code but is currently unsignalled (wiring it up is outstanding work) · **future** =
reserved for a condition that does not exist yet.

---

## 1–19 · Block device (`core/blockdev.kr`, `core/blockdev_ram.kr`)

`core/blockdev.kr` is the dispatcher — it owns this numbering and is the only
place that raises `E_BD_NODEV` (no backend selected). `core/blockdev_ram.kr`
is the RAM-ramdisk backend selected as `BD_BACKEND_RAM`; it raises the rest of
these against its own device state, using the constants declared in
`blockdev.kr`.

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 1 | `E_BD_RANGE` | Block index ≥ device block count (read, write, or zero) | `bdram_read`/`bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`) | live |
| 2 | `E_BD_NODEV` | No backend selected (`bd_backend_sel == BD_BACKEND_NONE`); every access is a no-op and the FS scratch buffers are still null | `bd_read_block`/`bd_write_block`/`bd_zero_block`/`bd_flush` dispatch (`core/blockdev.kr`) when no backend is selected — the path a real boot with a failed `bdram_init` actually takes, exercised by errtest's `bd-dispatch-nodev`/`bd-dispatch-nodev-write`/`bd-dispatch-nodev-zero`/`bd-dispatch-nodev-flush` rows (one per dispatch function); also duplicated inside `bdram_read`/`bdram_write`/`bdram_zero`/`bdram_flush` for `bd_blocks == 0`, a state a real boot cannot reach with `bd_backend_sel == BD_BACKEND_RAM` but which errtest's `bd-nodev`/`bd-ram-nodev-flush` rows exercise directly via a test-only poke of `bd_blocks` | live |
| 3 | `E_BD_TOO_SMALL` | Heap cannot supply a ≥16-block ramdisk, so the filesystem is disabled | `bdram_init` (`core/blockdev_ram.kr`) | live |
| 4 | `E_BD_CLAMPED` | Advisory: requested ramdisk size reduced to fit the heap (degraded, not fatal) | `bdram_init` (`core/blockdev_ram.kr`) | live (warning) |
| 5 | `E_BD_IO_READ` | Device read failed (bad sector, bus fault) | `bdram_read` (`core/blockdev_ram.kr`; fault injection today, real backend later) | live |
| 6 | `E_BD_IO_WRITE` | Device write failed | `bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`; fault injection today, real backend later) | live |
| 7 | `E_BD_NOT_READY` | Device absent or not ready at init | future backend | future |
| 8 | `E_BD_TIMEOUT` | I/O request timed out | future backend | future |
| 9 | `E_BD_MEDIA_CHANGED` | Device removed or media swapped mid-operation | future backend | future |
| 10 | `E_BD_READONLY` | Write attempted on a write-protected device | future backend | future |
| 11 | `E_BD_BLOCKSIZE` | Device block size is not 4096 and needs translation | future backend | future |
| 12 | `E_BD_CAPACITY` | Device is smaller than the superblock's recorded total | future backend | future |
| 13 | `E_BD_QUEUE_FULL` | Request submission rejected (virtio-blk queue full) | future backend | future |
| 14 | `E_BD_FLUSH` | Write barrier / flush failed — data is not durable | future backend | future |
| 15 | `E_BD_DMA` | Buffer not physically contiguous or not addressable by the controller | future backend | future |

## 20–39 · Format and mount (`core/arfs.kr`)

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 20 | `E_FMT_ROOT_BLOCK` | mkfs could not allocate the root directory's data block, so the format is abandoned with no root directory. The `E_FMT_DEV_TOO_SMALL` check above forecloses the out-of-space case on a fresh volume, so in practice only a device fault reaches here. Covered by `errtest`'s `inj-mkfs-root-20`, which injects a bitmap-write fault at the root `blk_alloc` | `fs_mkfs` | live |
| 21 | `E_FMT_DEV_TOO_SMALL` | Device has too few blocks to hold the metadata layout (blocks 0–9 plus a root block) | `fs_mkfs` | live |
| 22 | `E_MNT_MAGIC` | Superblock magic is not `0x41724653` — not an ArFS volume | future `fs_mount` | future |
| 23 | `E_MNT_VERSION` | Superblock version is not supported by this build | future `fs_mount` | future |
| 24 | `E_MNT_BLOCKSIZE` | Superblock block size does not match the build's `BLOCK_SIZE` | future `fs_mount` | future |
| 25 | `E_MNT_TOTAL` | Superblock total-blocks exceeds the device's actual capacity | future `fs_mount` | future |
| 26 | `E_MNT_LAYOUT` | Layout fields inconsistent (regions overlap, data starts before the inode table) | future `fs_mount` | future |
| 27 | `E_MNT_INODE_COUNT` | Recorded inode count exceeds what the inode-table blocks can hold | future `fs_mount` | future |
| 28 | `E_MNT_ROOT_INVALID` | Root inode is free, or is not a directory | future `fs_mount` | future |
| 29 | `E_MNT_BITMAP_SPAN` | Bitmap cannot cover the recorded total (needs more than one bitmap block) | future `fs_mount` | future |
| 30 | `E_MNT_UNCLEAN` | Volume was not cleanly unmounted; a check is required | future | future |
| 31 | `E_MNT_NOT_MOUNTED` | A filesystem operation was attempted with no mounted volume | future `fs_mount` gate | future |

## 40–59 · Allocation — block bitmap and inode table

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 40 | `E_NO_SPACE` | No free data block — the volume is full | `blk_alloc` | live |
| 41 | `E_NO_INODES` | Inode table is full | `inode_alloc` | live |
| 42 | `E_BLK_FREE_META` | Attempt to free a metadata block (below `data_start`) | `blk_free` | live |
| 43 | `E_BLK_FREE_RANGE` | Attempt to free a block number beyond the volume | `blk_free` | live |
| 44 | `E_BLK_DOUBLE_FREE` | Block freed while already marked free — a bookkeeping bug in the caller, and the dangerous one of `blk_free`'s three, because a second free hands a live block back to the allocator. Refused: `blk_free` consults the resident bitmap (`bmp_test`) before clearing anything | `blk_free` | live |
| 45 | `E_BITMAP_SPAN` | Bitmap index beyond the whole bitmap (`bitmap_blocks × 32768` bits); would address a bit past the last bitmap block. The bitmap is multi-block now, so this fires only on a genuinely out-of-range block number, not merely one over 128 MiB | `bmp_set`/`bmp_clear` (NOT `bmp_test` — a pure read of the resident block; the covering block is made resident by `bmp_load_for` first) | live |
| 46 | `E_INODE_RANGE` | Inode number outside `[0, inode_count)`. Refused before any block arithmetic, so a corrupt dirent naming `n ≥ 256` can no longer make the table code read — or **write** — file data blocks as inode slots | `inode_in_range` (called from `inode_read`/`inode_write`/`inode_free`) | live |
| 47 | `E_INODE_DOUBLE_FREE` | Inode freed while already free (its type field is 0). Refused rather than silently re-zeroed: the caller believes it owns a slot the allocator has already handed to somebody else, and the rollback paths that call `inode_free` are exactly where that would double-release a live file | `inode_free` | live |
| 48 | `E_INODE_UNALLOCATED` | Read of an inode whose type is 0 — a dirent points at a slot that was never allocated | `inode_read` | live |

## 60–79 · Directories

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 60 | `E_NOENT` | Name not present in the directory | `fs_lookup_i` · `dir_remove` | live |
| 61 | `E_LOOKUP_NOT_DIR` | Directory lookup performed on a non-directory inode; the file's data is read as dirents and can yield a **false positive** inode number | `fs_lookup_i` | live |
| 62 | `E_NULL_CHILD` | A dirent link to inode 0 was requested (0 is the reserved empty-slot sentinel) | `dir_add` | live |
| 63 | `E_NAME_TOO_LONG` | Entry name longer than 59 bytes | `dir_add` | live |
| 64 | `E_EXISTS` | An entry with that name already exists | `dir_add` | live |
| 65 | `E_DIR_FULL` | Directory holds its maximum 768 entries (12 blocks × 64) | `dir_add` | live |
| 66 | `E_DIRENT_UNHOOK` | The unhook step of a removal failed: `dir_remove` could not clear the dirent, so the removal is abandoned. Since the restructure to **drain → unhook → free**, nothing has been freed when this is raised — the target is still linked, still allocated, still removable. It was previously raised (silently) *after* the free, which left a dirent pointing at a freed inode that `inode_alloc` re-issues. Stamped only over `dir_remove`'s `E_NOENT`, which is the wrong diagnosis here because every call site just resolved the name; any other cause propagates. **Not device-injectable**, precisely because of that propagation rule: a fault injected into the unhook write surfaces as the device code, never as 66 (`errtest`'s `inj-unhook-propagates-6-not-66` asserts exactly that). Its real trigger — `dir_remove` reporting `E_NOENT` for a name the caller just resolved — is unreachable single-threaded, so the mapping is covered at the function level by `unhook-maps-to-66` | `dir_unhook_failed` (called from `fs_unlink_i`, `fs_rmdir`, `rm_r_drain` ×2, `fs_rm_r`) | live |
| 67 | `E_DIR_BLOCKS_LEAK` | `dir_free_blocks` could not release one of a directory's blocks. The pointer is already out of the inode (written back before returning, so no on-disk pointer outlives the block it names) while the bitmap bit may still be set — the block is therefore leaked: unreachable and unallocatable until the next mkfs. Returns 0, so the caller can tell. Covered by `errtest`'s `inj-dir-blocks-leak-67` | `dir_free_blocks` | live |

## 80–119 (+145, +146) · Paths and high-level operations

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 80 | `E_PATH_TOO_MANY` | Path has more than 32 components | `fs_resolve_i` | live |
| 81 | `E_NOT_DIR` | A non-final path component is not a directory — also raised when a path's *prefix* does not resolve to a directory | `fs_resolve_i` · `fs_parent_and_leaf` | live |
| 82 | `E_DOTDOT_BROKEN` | A `..` component could not be followed — the parent link is missing or damaged | `fs_resolve_i` · `fs_depth` | live |
| 83 | `E_COMPONENT_TOO_LONG` | A **non-final** path component exceeds 59 bytes. Hard error, not a silent truncation (which could resolve against a *different* existing entry). The final component of the same path is **85**, not this code: `fs_resolve_i` decides `is_last` before applying the length check, so identical input can no longer report 83 through `cat` and 85 through `touch` (rule 2) | `fs_resolve_i` | live |
| 84 | `E_PREFIX_TOO_LONG` | Path prefix exceeds 127 bytes. Hard error — the most dangerous of the three length checks to have got wrong, because a truncated prefix resolves to a completely different directory | `fs_parent_and_leaf` | live |
| 85 | `E_LEAF_TOO_LONG` | The **final** component of a path exceeds 59 bytes. Hard error: `touch <70 chars>` is refused rather than creating a different, shorter-named file and reporting success. Raised from both path entry points, so the code no longer depends on which one the command happens to use | `fs_parent_and_leaf` · `fs_resolve_i` | live |
| 86 | `E_LEAF_EMPTY` | The path has no final component (`""`, `"/"`, `"///"`) | `fs_parent_and_leaf` | live |
| 87 | `E_LEAF_DOT` | Final component is `.` — refused, because it would destroy a live directory through its own dirent | `fs_parent_and_leaf` | live |
| 88 | `E_LEAF_DOTDOT` | Final component is `..` — refused for the same reason | `fs_parent_and_leaf` | live |
| 89 | `E_TOO_DEEP` | Creating this directory would exceed the maximum tree depth (30) | `fs_mkdir_raw` | live |
| 90 | `E_DEPTH_UNPROVABLE` | The ancestor walk hit its 32-hop cap without reaching the root, so the relationship could not be proven and the operation **fails closed** | `fs_is_ancestor_i` | live |
| 91 | `E_IS_ANCESTOR` | Target is the current directory or one of its ancestors | `fs_rmdir` · `fs_rm_r` · the shell's `rm -r` ancestor pre-check (kernel.kr, when `fs_is_ancestor` refuses with no more specific code already standing) | live |
| 92 | `E_NOT_EMPTY` | Directory still has entries beyond `.` and `..` | `fs_rmdir` | live |
| 93 | `E_NOT_FILE` | Operation requires a regular file but the target is not one | `fs_unlink_i` | live |
| 94 | `E_IS_DIR` | Operation requires a **file** but the target is a directory. Narrowed to `cat` and `touch` — the only two commands with no FS-layer equivalent (`fs_read` has no type guard at all, and `fs_create`'s only answer for a directory is the far less informative `E_EXISTS`). `write`, `append` and `rm` used to stamp it too, shadowing codes the FS already owns for the same input: they now surface **125**/**123** (`fs_truncate`/`fs_write`) and **93** (`fs_unlink_i`) — see rule 6. The inverse condition, an operation requiring a directory that got a file, is **145** | `cat` / `touch` shell type guards | live |
| 95 | `E_RMR_TOO_DEEP` | Recursive removal exceeded its 32-level recursion cap; nothing was freed and the tree is left intact | `rm_r_drain` (depth cap) | live |
| 145 | `E_TARGET_NOT_DIR` | Operation requires a **directory** but the target is not one (`rmdir` on a file, `cd` to a file). The inverse of 94; rule 2 forbids lumping the two. Shared across commands exactly as 94 is — the command name comes from the message prefix, not the code. | `fs_rmdir` · `cmd_cd` | live |
| 146 | `E_DOTDOT_SELF_LOOP` | A directory's `..` names that same directory while it is not the root — the parent chain is a cycle, so the ancestor walk can never terminate and the depth is unmeasurable. `fs_depth` returned its 128 "too deep" sentinel for this with **errno clean**, which is exactly the shape of "this tree really is 128 levels deep", so `fs_mkdir_raw`'s discriminator stamped 89 `E_TOO_DEEP` over a walk that had measured nothing | `fs_depth` | live |
| 96 | `E_STAT_INVALID` | `fs_stat` was given a free or out-of-range inode. Returns **0** with this code (a free slot used to come back as success with `type = 0`, indistinguishable from a real record). `out` is still always written — zeroed — so the many callers that read the buffer never see stack garbage; but the return now says the buffer is not a real inode, and the shell's `cd`/`ls`/`touch` check it rather than reading `type = 0` and reporting a wrong-type error | `fs_stat_i` | live |

## 120–139 · File data

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 120 | `E_OFF_PAST_EOF` | Read or write offset is beyond the file's size (no sparse files) | `fs_write` · `fs_read` | live (`FS_ERR`; the shell's `cat`/`write`/`append` check for it) |
| 121 | `E_FILE_MAX` | Write would exceed the maximum file size of **4,299,210,752 B** (1,049,612 blocks: 12 direct + 1024 single-indirect + 1024×1024 double-indirect; was 4,243,456 B before the double-indirect tier, 2026-09-15). **In practice the volume fills first** on any real device: a 4 GiB file needs a volume larger than typical, so a large write stops on 40 `E_NO_SPACE` long before this cap (the 128 MiB bitmap limit is gone — the bitmap is multi-block now). Reported as a **short count** carrying this code, never as `FS_ERR` — the caller's discrimination is: 121 = the size cap, anything else = the real reason the allocator stopped | `fs_write` | live |
| 122 | `E_WRITE_SHORT` | **RESERVED — not stamped.** A short write's *cause* is carried by the propagated code (40 `E_NO_SPACE`, or a `bd_*` code on a device fault); stamping 122 would assert "ran out of blocks" over a fault that may be something else — see rule 5. The cap case is 121, so the discrimination is "121 = size cap, anything else = the propagated cause". | — | reserved |
| 123 | `E_WRITE_NOT_FILE` | Write into a directory — splices raw bytes over dirents. (A *free* inode is caught earlier by 48.) | `fs_write` | live |
| 124 | `E_HOLE_READ` | A block inside the file's live size is unallocated; zeros are returned as if they were data | `fs_read` | live |
| 125 | `E_TRUNC_NOT_FILE` | Truncate applied to a directory inode, silently freeing its dirent blocks | `fs_truncate_i` | live |

## 140–159 · Shell (only genuinely shell-level conditions)

Everything else the shell prints is a *surfaced* code from the tables above.

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 140 | `E_SH_USAGE` | Required argument missing. Every usage line goes through `sh_usage`, which prints `usage: <form> (E140)` and raises the code — the nine sites (`mkdir`, `rmdir`, `touch`, `cat`, `rm`, `write`, `append`, `alias`, `unalias`) previously printed bare text, so this row was live in name only | `sh_usage` (from `dispatch` / `cmd_*`) | live |
| 141 | `E_SH_NOT_MOUNTED` | A filesystem command was run while no volume is mounted. Every such command opens with the `fs_gate` check and is refused by name; `fs_mkfs` owns the `fs_ready` flag it reads, so a reformat that fails mid-session re-closes the gate | `fs_gate` (from every FS command) | live |
| 142 | `E_SH_CWD_TRUNCATED` | The `..` walk could not rebuild the full path (depth cap, broken `..`, or a child not found in its parent) after collecting at least one level, so `cwd_path` is a real but incomplete prefix of the true path. Reported by both `pwd` and `cd` — `cd` used to discard it | `rebuild_cwd_path` | live |
| 143 | `E_SH_CWD_DRIFT` | `cwd_path` and `cwd_inode` disagree — the rebuild bailed on its very first hop, so zero names were collected and the fallback writes `/`, root's own path, over an inode that is demonstrably not root. Reported by both `pwd` and `cd` | `rebuild_cwd_path` | live |
| 144 | `E_SH_SELFTEST_REFUSED` | A volume-reformatting self-test was run outside `/` and refused, because mkfs would free the very inode the shell is standing on. One condition, so one code for both self-tests: the command name comes from the message prefix, exactly as with 94 and 145. Renamed from `E_SH_FSTEST_REFUSED` under rule 3 when `errtest`'s identical refusal — which carried no code at all — was wired to it | `cmd_fstest` · `cmd_errtest` | live |

## 160+ · Reserved for future subsystems

Not yet allocated. Candidates: read-only mount (`EROFS`), inode busy once processes
exist, metadata checksum failure, and "file exceeds maximum size" becoming a hard error
once indirect blocks make the 48 KiB cap obsolete.

---


## 147–168 · ARX container loader (`core/arx.kr`)

Parses untrusted input from a user-writable filesystem, in the kernel, at kernel
privilege — the loader is what SETS UP the isolation and therefore cannot be
protected by it. Each of these is a refusal that prevents memory corruption
rather than a cosmetic complaint, and that was as true before programs ran
unprivileged as it is now.

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 147 | `E_ARX_TOO_SMALL` | File is shorter than the 64-byte header. Checked **before any field is read** — otherwise every header load is a heap over-read | `arx_load_image` | live |
| 148 | `E_ARX_MAGIC` | First four bytes are not `7F 41 52 58` | `arx_load_image` | live |
| 149 | `E_ARX_VERSION` | `version` is not 1. A loader refuses what it does not know rather than guessing | `arx_load_image` | live |
| 150 | `E_ARX_HDRSIZE` | `header_size` < 64 or past end of file. Validated as a range, not an equality, so a later version can grow the header detectably | `arx_load_image` | live |
| 151 | `E_ARX_ARCH` | Built for an architecture the format **defines** but this kernel is not running on. The container is well-formed: it passes magic, tables, segments, entry and checksum, and is refused at step 7.5 purely because it cannot be entered here. Distinct from 175, which is "no idea what this is" | `arx_load_image` | live |
| 152 | `E_ARX_NOT_PIC` | PIC flag clear. Stage 1 has no relocations, so a non-PIC image would be silently mis-executed | `arx_load_image` | live |
| 153 | `E_ARX_RESERVED` | Reserved header field is nonzero — refused so it stays usable later | `arx_load_image` | live |
| 154 | `E_ARX_ALIGN` | Load alignment is not a power of two, or is below the allocator granularity of 16 | `arx_load_image` | live |
| 155 | `E_ARX_CHECKSUM` | FNV-1a mismatch. **Integrity, not authenticity** — trivially forged, never a security boundary | `arx_load_image` | live |
| 156 | `E_ARX_TABLE_COUNT` | `table_count` is 0 or above the cap of 32. Capped *before* multiplying by the entry size so the product cannot overflow | `arx_load_image` | live |
| 157 | `E_ARX_TABLE_RANGE` | Table directory lies outside the file | `arx_load_image` | live |
| 158 | `E_ARX_TABLE_UNKNOWN` | An unknown table kind is marked MANDATORY. This is the fence that stops a Stage 1 loader silently mis-loading a later-stage file | `arx_load_image` | live |
| 159 | `E_ARX_SEG_TABLE` | Segment table missing, duplicated, not a multiple of 40 bytes, or outside the file | `arx_load_image` | live |
| 160 | `E_ARX_SEG_COUNT` | Zero segments, or more than the cap of 32 | `arx_load_image` | live |
| 161 | `E_ARX_SEG_FILE_RANGE` | A segment's file range lies outside the file. Checked before the memory range, so an over-large `filesz` reports this rather than 162 | `arx_load_image` | live |
| 162 | `E_ARX_SEG_MEM_RANGE` | A segment's memory range lies outside `image_size` | `arx_load_image` | live |
| 163 | `E_ARX_SEG_FILESZ` | `filesz` exceeds `memsz` | `arx_load_image` | live |
| 164 | `E_ARX_SEG_OVERLAP` | Two segments overlap in memory, which would make load order observable | `arx_load_image` | live |
| 165 | `E_ARX_SEG_ALIGN` | Per-segment `align` is nonzero. Reserved in Stage 1: only the image-level alignment is honoured, and accepting a value would imply an effect the loader does not provide | `arx_load_image` | live |
| 166 | `E_ARX_IMAGE_SIZE` | `image_size` is 0 or above the 16 MiB cap. One of two guards on an attacker-controlled allocation | `arx_load_image` | live |
| 167 | `E_ARX_NO_HEAP` | No single free block can hold the image. Checked **before** allocating, because `alloc` never returns 0 — it `hlt`-loops, so "allocate then refuse" is unreachable | `arx_load_image` | live |
| 168 | `E_ARX_ENTRY` | Entry point is outside the image, or not inside an executable segment's file-backed bytes (zeroed bss is inside the image and is garbage to execute) | `arx_load_image` | live |

| 169 | `E_FILE_BLOCKS_LEAK` | `fs_truncate_i` could not release one of a file's blocks, so it is leaked. The file-side twin of 67, and a rule-5 supersede on the same argument: "a block leaked" is true whatever `blk_free` objected to. Applies to **both** tiers — stamping it for indirect blocks only would be one condition with two codes | `fs_truncate_i` | live |


## 170–173 · ARX services (`core/arx.kr`, `core/arxsvc.kr`)

Stage 1.5: a hosted program calling back into the kernel. See `ARX_FORMAT.md`.

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 170 | `E_ARX_FLAGS_UNKNOWN` | Header `flags` has bits this loader does not know. **Refused, not ignored**: a loader that ignores unknown bits silently mis-runs an artifact built for a later stage — a Stage 1 loader would call a services program's one-argument entry with no argument, and the program would read whatever the register held as a table of function pointers | `arx_load_image` | live |
| 171 | `E_SVC_HANDLE_RANGE` | A service was given handle 0 or one past the table | `svc_slot` | live |
| 172 | `E_SVC_HANDLE_CLOSED` | The handle names a free slot. Closed and never-opened are the **same observable state** without generation counters, so they share one code rather than inventing a distinction the state cannot express | `svc_slot` | live |
| 173 | `E_SVC_HANDLES_FULL` | All 16 handles are in use. Handles are reclaimed by the launcher after a program returns, never by the program | `svc_f_open` | live |
| 174 | `E_HEAP_EXHAUSTED` | A kernel-side allocation found no free block large enough, after coalescing. Terminal: the machine prints this and halts | `ar_heap_oom` | live |
| 175 | `E_ARX_ARCH_UNKNOWN` | Header `arch` is a value the format does not define — not 1 (x86_64) and not 2 (arm64). Split from 151 because the two need different fixes: this one means the file is malformed or from a later format, 151 means it is fine and belongs on another machine | `arx_load_image` | live |
| 176 | `E_ARX_ALIGN_PAGE` | A container declares `align` below 4096, on **any** architecture. Two independent reasons want the same number. **arm64 addressing:** ADRP resolves a 4 KiB page relative to PC, so an image is only correct at a base congruent mod 4096 to its build layout, which the loader gets by rounding up to `align` — a sub-page `align` asks to be mis-loaded, and it is silent, every ADRP+ADD pair resolving to the wrong page with no fault. **W^X, on every arch:** `ar_mm_protect` works in whole pages, so a segment that does not start on a page boundary cannot be given its own permissions without changing a neighbour's. The loader used to accept such an image on x86_64 and skip per-segment protection entirely, running it as one RWX blob with no diagnostic — a security control failing open, where the weakest input selected the weakest enforcement. Refused instead. Separate from 154 because "not a power of two" and "too small to be protected" are different mistakes | `arx_load_image` | live |
| 177 | `E_MACH_OVERRIDE_INVALID` | `/machine.cfg` names a UI mode this build does not know. **Refused, not ignored**: the override file is the user's escape hatch from a wrong detection, and silently falling back would leave them editing a file that does nothing with no way to find out why. Observable via `machine reload`, which exists so a malformed file is not only reported once at boot before there is a console | `mach_load_override` | live |
| 178 | `E_MACH_PROFILE_CONFLICT` | A form factor from the BSP or firmware rung implies touch-first, but no touch device was probed. Bad SMBIOS tables claiming "tablet" are common, and honouring one strands the user with touch-sized targets and no touch. Capabilities win and the ladder falls through to inference; this records the disagreement, and `machine` prints it. Reachable since core/smbios.kr: a Type 3 chassis of 0x1E (tablet) or 0x0B (hand held) on a machine with no touch device raises it | `mach_resolve` | live |

## 179-181 — the compiler-as-a-machine image (`krcimg/krcimg.kr`)

`tools/build-krc-image.sh` builds a bootable image that IS the KernRift compiler
— no kernel under it. Almost every way it can fail is a **propagation** and
therefore allocates nothing under rule 5: a refused ramdisk reports `3`, a
failed `fs_mkfs`/`fs_create`/`fs_write` reports whatever the filesystem raised,
and the image prints `ar_errno()` verbatim next to its verdict. Only the three
below are conditions no existing code names.

| Code | Name | Meaning | Raised in | Status |
|-----|------|---------|-----------|--------|
| 179 | `E_KRI_HEAP_EXHAUSTED` | An allocation in the **image's own heap** found no free block large enough, after coalescing. Terminal: the image prints the request size, the live and peak byte counts, and parks. Distinct from **174** rather than a reuse of it: 174 is `ar_heap`, a kernel heap sized from detected RAM inside a running ApexRift, and the two answer different questions — a reader who sees 179 must go and look at `KRI_HEAP_LEN` in `krcimg_board_<arch>.kr`, not at `ar_heap_init`. The first boot of this image raised it | `kri_oom` | live |
| 180 | `E_KRI_NO_OUTPUT` | The compiler inside the image exited **0** and yet `/out.arx` is absent, zero-length, or short-reads. Success with no artifact is its own condition: it is not a compile error (the compiler said it succeeded) and it is not a filesystem error at the point it is noticed (the read that failed reports its own code), it is the disagreement between the two | `kri_finish` | live |
| 181 | `E_KRI_COMPILE_FAILED` | The compiler inside the image exited **non-zero**. The exit code is printed alongside; it is krc's, not ApexRift's, and is deliberately not translated into this table — krc's exit codes are krc's to define | `kri_finish` | live |

| 182 | `E_SVC_PTR_RANGE` | A syscall was given a buffer address outside the caller's arena. Every address a program hands the kernel is untrusted, and until this existed they were all dereferenced on faith — `con_write` READ from any address named, `f_read` WROTE to one. The arena is the check because it is exactly what the program owns: image, heap and stack all come from it, so a legitimate pointer is an arena pointer by construction. Zero length is allowed through; it touches nothing | `svc_ptr_ok` | live |
| 183 | `E_SVC_PATH_RANGE` | A path argument is not NUL-terminated inside the caller's arena, or runs past `SVC_PATH_MAX`. Separate from 182 because a path has no length argument: its bound IS the terminator, so each byte must be proven in-arena BEFORE it is loaded — the load is the fault. Different mistake, different fix | `svc_path_ok` | live |

## 184–188 · Network (`net/e1000.kr`, `net/arp.kr`)

The first codes in the tree that describe **something outside the machine**, and that
changes what a code means here. Everywhere else in this table a code is a fault: a
malformed structure, an impossible index, a broken invariant. On a network, most of
these are ordinary. **188 in particular is not a bug** — an address nobody answers for
is a normal thing to ask about, and the row exists so the shell can say so in the same
shape as every other refusal rather than inventing a sentence of its own.

The split between 184/185 and 186 is the one worth reading: the first two mean the
driver was asked to do something it was never set up for, and the fix is in
`kernel.kr`'s boot sequence. 186 means the ring is up and the **card** did not finish,
and the fix is in the descriptor programming. Collapsing them would send every reader
to the wrong file half the time.

| Code | Name | Meaning | Raised by | Status |
|------|------|---------|-----------|--------|
| 184 | `E_NET_NO_TX` | A frame was handed to a transmit ring that was never initialised — no `e1k_tx_init`, or it failed. Every send path raises it (`e1k_send`, `e1k_send_probe`, `arp_request`) so the answer does not depend on which one the caller happened to use | `e1k_send`, `e1k_send_probe`, `arp_request` | live |
| 185 | `E_NET_NO_RX` | Receive was attempted with no receive ring. Note what does **not** raise it: an empty ring returns 0 with no code, because "nothing has arrived yet" is the normal state of a receiver and a code there would fire millions of times per poll | `e1k_recv`, `arp_resolve` | live |
| 186 | `E_NET_TX_TIMEOUT` | The descriptor was handed over and the card never set DD within the bounded wait. Distinct from 184: the ring exists and the hardware did not answer, which is a programming fault in TDBAL/TDLEN/TCTL or a card that is wedged — not a missing setup step | `e1k_send` | live |
| 187 | `E_NET_ADDR_MALFORMED` | A dotted-quad argument is not one: wrong number of octets, an empty octet, an octet above 255, more than three digits, or any character that is not a digit or a dot. **One code for all five** — they are one rule ("this is not an address") and splitting them would be five rows with the same fix. The check is what stops `300.1.1.1` from wrapping to `44.1.1.1` and being asked about in earnest | `net_parse_ip` | live |
| 188 | `E_ARP_NO_REPLY` | No matching reply inside the timeout, after retransmits. **An outcome, not a fault** — see the note above. A reply that arrives but is *not* matching (wrong opcode, wrong sender, addressed to someone else) leaves this code standing rather than raising one of its own: from the caller's side the question is still unanswered, and the frame that was ignored is not the caller's business | `arp_resolve` | live |


## 189–192 · IPv4 and ICMP (`net/ip.kr`, `net/icmp.kr`, `net/arp.kr`)

These continue the network block's departure from the rest of this table: most are
ordinary outcomes rather than faults. What they buy is the ability to tell **which
layer gave up**, which is the one thing a bare "no reply" cannot say.

`ping 10.0.2.99` is the worked example. Nothing answers ARP for that address, so
`ip_send` can never fill in a destination hardware address and no ICMP message is ever
built. The honest report is **191**, not 192: the echo was not lost, it was never sent.
Collapsing the two would send a reader to read ICMP code looking for a bug in ARP.

| Code | Name | Meaning | Raised by | Status |
|------|------|---------|-----------|--------|
| 189 | `E_ARP_UNRESOLVED` | A sender asked for a next hop's hardware address and neither the cache nor a fresh resolution produced one. Distinct from **188**, which is the *diagnostic* `arp` command reporting silence: 189 is a send path being unable to proceed, and its caller has a packet in hand that it must now drop | `arp_lookup` | live |
| 190 | `E_IP_TOO_LONG` | Header plus payload exceeds the 1500-byte link MTU. **Refused rather than fragmented**: this stack does not fragment on send and cannot reassemble on receive, so emitting a fragment would produce something no peer here could put back together. When fragmentation lands, this code narrows to "too long even for fragments" | `ip_send` | live |
| 191 | `E_IP_NO_ROUTE` | The next hop for a destination could not be resolved, so nothing was transmitted. Wraps 189 at the layer where the decision is visible — the caller of `ip_send` never learns which address failed to resolve, only that the datagram did not leave | `ip_send` | live |
| 192 | `E_ICMP_NO_REPLY` | An echo request WAS transmitted and no matching reply arrived inside the timeout. Matching means identifier and sequence both: a reply for an earlier request in the same session does not satisfy a later one, and treating it as though it did would report a round trip that never happened | `icmp_echo` | live |


## 193–201 · TCP and HTTP (`net/tcp.kr`, `net/http.kr`)

**A note on 200.** `E_HTTP_NO_HEADEND` is ApexRift error 200 and has nothing to do with
HTTP status 200. The two namespaces collide only in the reader's eye, and the shell
always prints ours as `(E200)`; an HTTP status is printed bare. Renumbering to avoid
the coincidence would break rule 4 for no real gain.

The TCP rows divide by **who gave up and when**, because that is the only useful thing
a code can tell you about a connection that did not work. 194 is a peer actively
refusing (an RST answering our SYN — there is nothing listening). 195 is silence (no
answer at all — a firewall, a black hole, a wrong address). 196 is a connection that
was working and was torn down. Those three want completely different next steps, and a
single "connection failed" would send a reader to check the wrong thing two times out
of three.

| Code | Name | Meaning | Raised by | Status |
|------|------|---------|-----------|--------|
| 193 | `E_TCP_BUSY` | A second connection was attempted while one is open. There is exactly ONE control block — see the scope note at the top of `net/tcp.kr` — so this is a real limit rather than a policy | `tcp_connect` | live |
| 194 | `E_TCP_REFUSED` | The peer answered our SYN with RST: it is reachable and nothing is listening on that port. **Actively refused**, which is information — the host is up | `tcp_connect` | live |
| 195 | `E_TCP_NO_SYNACK` | No SYN+ACK inside the timeout, after retransmits. Silence, not refusal: a filtered port, a black-holed address, or a host that is not there | `tcp_connect` | live |
| 196 | `E_TCP_RESET` | An RST arrived on an established connection. Distinct from 194 because the connection existed — data may already have been sent and acted upon by the peer | `tcp_send`, `http_sink` (a reset before the body ends is a cut transfer, never a completed one) | live |
| 197 | `E_TCP_NOT_OPEN` | Send attempted with no established connection | `tcp_send` | live |
| 198 | `E_TCP_SEND_TIMEOUT` | Data was transmitted and retransmitted and never acknowledged. Distinct from 196: nothing refused it, the acknowledgement simply never came | `tcp_send` | live |
| 199 | `E_HTTP_NO_STATUS` | The response did not begin with a parseable `HTTP/1.x NNN` line. Also raised when nothing at all was received, because a connection that closes without a byte is not distinguishable from one that answered with rubbish, from here | `http_get` | live |
| 200 | `E_HTTP_NO_HEADEND` | No CRLFCRLF anywhere in the response, so the headers never ended. Usually a truncated read rather than a broken server | `http_get` | live |
| 201 | `E_HTTP_BAD_CHUNK` | A chunked body with a size line that is not hexadecimal, or a chunk that runs past the data received. **Refused rather than salvaged**: returning the bytes decoded so far would hand back a body that is silently short | `http_dechunk` | live |


## 202–208 · UDP and DNS (`net/udp.kr`, `net/dns.kr`)

**These are the first codes in this table that are a security boundary.** Everywhere
else a refusal protects correctness; here it protects against a forged answer. A DNS
reply arrives over UDP from whoever answers first, so every field in it is
attacker-controlled to anyone who can guess a source port and a transaction id — and
this stack has no entropy source, so both are more guessable than they should be (see
`dns_resolve` and the RNG step in NETWORK.md). The parser's job is to refuse, and the
codes exist so a refusal is legible rather than a bare zero.

**205 deliberately covers several distinct malformations** — a wrong transaction id, a
reply that is not a reply, an echoed question that is not ours, a pointer that leaves
the message, a record length past the end, a pointer cycle. That looks like a violation
of rule 3, and it is a deliberate one: they are all "this message cannot be trusted",
they all have the same response (discard it and ask again), and splitting them would
invite a caller to treat some as recoverable. The one distinction worth making is
between a message that cannot be trusted and an answer that is *legitimately* negative,
which is why **206** and **207** are separate.

| Code | Name | Meaning | Raised by | Status |
|------|------|---------|-----------|--------|
| 202 | `E_UDP_NOT_BOUND` | A datagram was sent with no local port bound. There is one binding at a time; a caller must `udp_bind` first | `udp_send` | live |
| 203 | `E_UDP_NO_REPLY` | No datagram came back inside the timeout, after retransmits. UDP will not retransmit for you, so `udp_exchange` does | `udp_exchange` | live |
| 204 | `E_DNS_NO_REPLY` | The resolver did not answer. Wraps 203 at the layer where "which resolver" is known | `dns_resolve` | live |
| 205 | `E_DNS_MALFORMED` | The reply cannot be trusted — see the note above for the full list of what that covers. **Includes a mismatched transaction id**, which is the check that stands between this resolver and an off-path forgery | `dns_parse` | live |
| 206 | `E_DNS_NAME_ERROR` | NXDOMAIN: the resolver says authoritatively that the name does not exist. **Not a fault** — a correct, useful answer | `dns_parse` | live |
| 207 | `E_DNS_NO_ADDRESS` | The name exists and the reply carries no usable A record. Distinct from 206 because the name is real: a CNAME-only answer, or an A record whose length is not four bytes and is therefore not an address whatever its type field claims | `dns_parse` | live |
| 208 | `E_DNS_TRUNCATED` | The TC bit is set. **Refused rather than parsed**: the record that mattered may be the one that was cut off, and there is no TCP fallback here to go and fetch it properly. When that fallback exists, this becomes a retry rather than a failure | `dns_parse` | live |


## 209–210 · Randomness and authenticated encryption (`core/rng.kr`, `crypto/aead.kr`)

| Code | Name | Meaning | Raised by | Status |
|------|------|---------|-----------|--------|
| 209 | `E_RNG_NO_ENTROPY` | The pool was seeded from timing jitter alone, with no hardware source. **Only raised on request**, by `rng_require_hardware()` — the generator itself never refuses to produce bytes, because a machine with weak randomness is still a machine and the decision to proceed belongs to whatever is about to use it. Nothing calls it yet; it exists ahead of need because a key agreement built on emulator jitter is broken in a way no test will show | `rng_require_hardware` | live |
| 210 | `E_AEAD_AUTH_FAILED` | The Poly1305 tag did not match. **The plaintext is not produced**: verification happens before a single byte is decrypted, so a forged message never becomes data some parser upstream might act on. This is the one code in this table that an attacker can cause at will, and that is the point — it means the construction is working | `aead_open` | live |
| 211 | `E_NO_CLOCK` | There is no wall clock this machine will act on: either the RTC is not answering sanely (an absent device reads `0xFF` in every register, which decodes to a well-formed "month 165"; a dead battery reads zeros, which is "month 0"), or it reports a time from before this image was built. **A refusal, not a time** — the caller that will want this is a certificate validity check, and a machine that guesses the date guesses whether a certificate expired. Raised by `date`; `ar_unix_now()` itself returns 0 and leaves the decision to the caller | `cmd_date` | live |
| 212 | `E_TLS_CONNECT` | The TCP connection to the server could not be established. Distinct from every code below it because nothing cryptographic has happened yet | `tls_connect` | live |
| 213 | `E_TLS_NO_RECORD` | A record was expected and none arrived within the timeout, or its header claimed a length past 2^14+256. **Not the same as an alert**: the peer said nothing at all, which is what a middlebox dropping TLS 1.3 looks like from here | `tls_hs_pull`/`tls_rec_ready` | live |
| 214 | `E_TLS_ALERT` | The peer sent an alert. Its description byte is reported separately by `gets`, because the alert *number* is the whole diagnosis and folding it into this code would discard it. A `close_notify` (0) in the application epoch is **not** this — it is the ordinary end of a response | `tls_hs_pull`/`tls_read_all` | live |
| 215 | `E_TLS_SH_REJECTED` | The ServerHello was refused by `tls_sh_parse`, or it was a HelloRetryRequest this client cannot act on. The alert *we* would send is reported separately — see the discussion of alert codes in [CRYPTO.md](CRYPTO.md), which is why the parse returns one at all | `tls_connect` | live |
| 216 | `E_TLS_BAD_RECORD` | An encrypted record did not authenticate, or a key derivation failed. **The plaintext is never produced** — as with 210, verification precedes decryption. The most likely cause is not an attacker but a sequence number or epoch that has drifted, which is exactly why the failure is loud | `tls_hs_pull`/`tls_read_all` | live |
| 217 | `E_TLS_UNEXPECTED_MSG` | A handshake message arrived out of the order RFC 8446 s4.4 fixes, or a record carried an inner content type the flight does not allow there | `tls_connect`/`tls_hs_pull` | live |
| 218 | `E_TLS_NO_PIN` | No pinned public key for this host in `/pins`. **Raised before the socket is opened** — there is nothing to fall back to, and connecting anyway to see what the server offers would be doing the encryption without the authentication, which is the failure mode this design exists to avoid. A key pinned under a *different* name is not a pin for this one | `tls_connect` | live |
| 219 | `E_TLS_CERT_UNTRUSTED` | The certificate's Ed25519 key is not the pinned one, or no single unambiguous Ed25519 key could be found in it. Two candidate keys is also this code: choosing either would be a decision no pin can check | `tls_connect` | live |
| 220 | `E_TLS_BAD_SIGNATURE` | The CertificateVerify signature does not verify under the pinned key over this handshake's transcript. Distinct from 219: the key was the right one, and the signature was not | `tls_connect` | live |
| 221 | `E_TLS_BAD_FINISHED` | The server's Finished MAC did not match. This is the check that makes the whole handshake tamper-evident: anything altered anywhere in the transcript surfaces here and nowhere earlier | `tls_connect` | live |
| 222 | `E_TLS_SEND` | A record could not be handed to TCP, or the ClientHello would not fit its buffer | `tls_connect`/`tls_write` | live |
| 223 | `E_TLS_LOW_ORDER` | The x25519 shared secret came out all zeros: the peer sent a low-order point, and both sides would "agree" on a secret the peer chose (RFC 7748 s6.1). **An attack, not an accident** — no honest implementation produces one | `tls_connect` | live |
| 224 | *(retired)* | Was `E_X509_MALFORMED`. `crypto/der.kr` signals a refusal by RETURNING ZERO and lets the caller name it, because "this is not a certificate" means something different to a TLS handshake (225) than it would to a trust store or a file — and two codes for one condition is what rule 6 exists to prevent. **The number is not reused**, so nothing that recorded a 224 becomes ambiguous | — | retired |
| 225 | `E_TLS_MALFORMED_CERT` | The certificate parsed as DER but the fields TLS needs are not where a certificate keeps them — no `SubjectPublicKeyInfo`, no algorithm identifier, or a `BIT STRING` that is not a key. Distinct from 224: the encoding was fine and the structure was not | `tls_connect` | live |
| 226 | `E_TLS_UNSUPPORTED_KEY` | The certificate's key is of an algorithm this client cannot verify. Ed25519, RSA and ECDSA P-256 are all supported now, so this is what remains: another curve, another key type, or an EC key whose curve parameter is not `prime256v1`. **The curve is part of the condition, not a detail** — `id-ecPublicKey` says only "some prime-field curve", so a P-384 key has the same algorithm OID as a P-256 one and 65 of its 97 bytes form a perfectly good point on nothing. **Raised rather than assumed**: a pin that matched must still fail here rather than hand the wrong bytes to a verifier | `tls_connect` | live |

| 227 | `E_CHAIN_NO_PATH` | No path from the leaf to a root this machine trusts. Covers three situations that look different and are the same answer: the peer omitted an intermediate, the chain leads to a root we do not hold, or a link's signature did not verify so that link is not an issuer. **Distinct from 228**: this means the chain does not reach us, not that a certificate was tampered with | `chain_verify` | live |
| 228 | `E_CHAIN_BAD_SIG` | A link's signature is present, of an algorithm we verify, over a certificate whose issuer we identified — and it does not check out. Reserved for a tampered certificate rather than an incomplete chain; path building itself reports 227, because a failed verification there only means "not this issuer" | `chain_verify` | reserved |
| 229 | `E_CHAIN_EXPIRED` | `now` falls outside a certificate's validity window, at any position in the chain. **Only meaningful in stage 3**: under a pinned key an expired certificate carries the key the operator pinned, so the date decided nothing. Under a chain, expiry is the only thing that ends a compromised certificate's life | `chain_verify` | live |
| 230 | `E_CHAIN_NAME` | The leaf's `subjectAltName` does not cover the host. A root will sign for anybody, so this is what ties a certificate to the site being visited. **The Common Name is not consulted** — see docs/CRYPTO.md | `chain_verify` | live |
| 231 | `E_CHAIN_NOT_CA` | A certificate in the chain issued another without being allowed to: no `basicConstraints`, `cA` false, or a `keyUsage` that withholds `keyCertSign`. **Absence is not permission** — a certificate that does not say it is a CA is not one, which is the whole of the "any certificate is a CA" class of bug | `chain_verify` | live |
| 232 | `E_CHAIN_CRITICAL` | A certificate carries a CRITICAL extension this verifier does not implement, which RFC 5280 s4.2 says must be a refusal. In practice that means `nameConstraints`: real intermediates carry it, and validating through one while ignoring it would disregard the limits on what that CA may issue for | `chain_verify` | live |
| 233 | `E_CHAIN_TOO_LONG` | Either the path exceeded the depth limit, or a CA's `pathLenConstraint` has no room left for the intermediates beneath it. **No constraint is not a constraint of zero**: absent means unbounded, and confusing the two either breaks real chains or removes the limit entirely | `chain_verify` | live |
| 234 | `E_CHAIN_NO_CLOCK` | Chain validation was asked to check dates with no usable clock — `ar_unix_now()` returned 0 because the RTC reads before this image was built. **Refused rather than defaulted**: validating against zero would make every expired certificate current, which is worse than not connecting | `chain_verify` | live |
| 235 | `E_CHAIN_EKU` | A certificate's `extendedKeyUsage` does not permit server authentication. **Identity is not purpose**: a leaf issued for client auth, code signing or e-mail carries a perfectly good name and a perfectly good signature, and is not a server. Applied to the leaf and to intermediates, but **not to trust anchors** — a root is trusted as configured, which is what every browser does with EKU on a root | `chain_verify` | live |
| 236 | `E_CHAIN_LEAF_USE` | The leaf's `keyUsage` withholds `digitalSignature`, and TLS 1.3 has the leaf sign the transcript in CertificateVerify. A key marked for encipherment only is being asked to do the one thing its issuer said it may not | `chain_verify` | live |
| 237 | `E_FAULT_USER` | A program running in **ring 3** took a CPU exception and was killed. The vector is in the message and in the exit code (`0xF000 + vector`), so a `#PF` from a bad pointer reads 61454 and a `#GP` from a privileged instruction reads 61453. **This is a routine event, not a kernel failure**: before it had a code, any fault at CPL 3 halted the machine, which handed every unprivileged program a reset button. A fault at CPL 0 still halts, because there is nothing to return to | `apex_fault_dispatch` | live |
| 238 | `E_RING3_NO_THUNK` | The arena had no room for the 12-byte ring-3 exit thunk, so no program can be launched unprivileged. Refused rather than launched without a return address: a program that then returned would jump to whatever the user stack held, which is a `#PF` at a meaningless address instead of an exit | `ring3_run` | live |
| 239 | `E_REC_CLOBBERED` | The record region held data that is not a record — something else owns that memory. Reinitialised, **and logged as its own event**: "another subsystem grew into the region" must never look like a cold boot, because the two demand opposite responses. Raised on the re-initialise branch *after* the header is rebuilt, since the `memset` that precedes it would erase the entry. The state word `mem` prints only exists while a shell is alive to be typed at; the event is what survives to the next boot | `rec_init` | live |
| 240 | `E_FAULT_KERNEL` | A CPU exception was taken at **CPL 0** — the kernel itself faulted, and there is nothing to return to, so the machine halts. Distinct from 237 by privilege level and by nothing else: the same handler records both, and the code is chosen from `CS & 3`. It exists because 237 is documented as ring-3-only and as a *routine* event; stamping it on a kernel death would make the one entry a crash log exists to carry say the opposite of what happened. Written to the record's fault slot before the halt, so the next boot can name it | `rec_fault` (from `apex_fault_dispatch`) | live |
| 241 | `E_SVC_FREE_RANGE` | A program asked the kernel to free a pointer that is not inside its arena heap, and it was refused. The third guard on the service boundary, beside **182** and **183**, and the last one to get a number: `arena_free` has always rejected the pointer, but it did so by returning 0 — which is also what a program freeing a null pointer gets, so the refusal was unnameable and unrecordable. Separate from 182 because the operation is a **store below the pointer** (`dealloc` writes the block header at `p - 16`), so the in-range test is the heap sub-range and not arena membership: a stack address passes 182 and must fail this. **Freeing a null pointer is not this condition** and does not raise it — `free(NULL)` is a no-op in every allocator shim on these targets | `svc_mem_free` | live |
| 242 | `E_ARENA_EXHAUSTED` | An allocation in the **program arena** found no free block large enough, after coalescing — or the request was so large that its 16-byte rounding overflows, which is the same sentence from the caller's side and shares the code for the reason **174** shares one. Not terminal, unlike 174 and 179: the arena's allocator reports 0 and the program decides, because halting the machine over a program's appetite is the behaviour ring 3 exists to remove. Distinct from **174** by which heap ran out — 174 sends a reader to `ar_heap_init` and the detected RAM, this one to `ar_arena_len` and to whichever program is holding the arena. **Not raised for a zero-byte request, nor before the arena exists**; neither is an exhaustion | `arena_oom`, from `arena_alloc` | live |
| 243 | `E_BUNDLE_RANGE` | A **well-formed** program bundle claimed a payload that ends past the bundle window's far edge at `0x1400000` — the three page directories `ar_mm_map4g` builds there. `bundle_install` refuses the whole bundle and installs nothing rather than copying, because the copy reads `BUNDLE_BASE + off` for `size` bytes and would hand `fs_write` the page tables. Distinct from a bad magic or an over-large count, which are *this is not a bundle* and already install nothing silently; this one is a real bundle that does not fit, and the difference is worth a name. It also exists to stop the condition surfacing as **155** (`E_ARX_CHECKSUM`), which is what the overrun looked like before the window was moved: 155 sends a reader to the container and to whoever built it, and this sends them to the image layout. `tools/mkbundle.py` refuses the same condition at build time against the same constant, so this fires only for a bundle that script did not produce | `bundle_install` | live |
| 244 | `E_SHELL_BUF_CAP` | **RETIRED — nothing raises it, and nothing can.** A shell capacity constant outgrowing the `static` array it indexes. It existed because KernRift could not const-fold an array size, so `u8[ALIAS_MAX * ALIAS_NAME_CAP]` did not compile and each size had to be written out as a literal that a reader was trusted to keep in step; `sh_bufs_selfcheck` re-derived the four products at boot and named the offender. The compiler folds constant expressions in an array size as of KernRift f2f45a9, so the sizes ARE the products and the relationship is checked by the compiler at every build rather than by the kernel at every boot. The check and its raiser are deleted. **Kept in this table and in `ar_strerror` rather than renumbered**, per this file's own rule — a code that ever shipped keeps its number, and a crash log from an older image may still carry it | *(none — was `sh_buf_over`)* | retired |
| 245 | `E_FS_NOT_ARFS` | Block 0 carries no ArFS magic. **The only mount refusal that is safe to answer by formatting**, and that is its whole purpose: a blank device and a foreign one both read this way, so `boot_fs_bring_up` calls `fs_mkfs` on exactly this code and on no other. Distinct from **246** and **247**, which say a real volume is present and unreadable — answering those with a format destroys it. Raised before any other field is examined, since a non-ArFS block 0's version and geometry are not fields at all, they are whatever bytes were there | `fs_mount` | live |
| 246 | `E_FS_VERSION` | Block 0 is an ArFS superblock of a version this build does not understand -- versions 1 and 2 mount; 2 is stamped when a file first needs the double-indirect tier. **Never format on this code.** The volume is real and its data is intact; what is missing is a reader. Separate from **247** because the remedy differs and a reader has to be able to tell them apart: this one says *use a newer build*, 247 says *this volume's layout is wrong for any build of this version*. The check sits between the magic test and every geometry test, because a version this build does not know makes the field offsets below it meaningless | `fs_mount` | live |
| 247 | `E_FS_GEOMETRY` | Block 0 is ArFS of the right version whose layout this build cannot honour: a block size other than 4096, a bitmap-block count other than 1, a bitmap/inode-table/root-inode at an unexpected block, a total larger than the device, a data start inside the inode table or past the end, or a zero inode count. **Never format on this code.** One code rather than nine because the answer is the same for every one of them — this build must not mount it — while 245 and 246 each call for a different action. The specific field is named on the console line, not in the code | `fs_mount` | live |
| 248 | `E_REDIR_CAP` | **RETIRED — nothing raises it, and nothing can.** Output past the redirect buffer used to be refused outright, because a truncated file that looks complete is worse than an error. The buffer now SPILLS to the file when it fills and capture continues, so there is no ceiling to reach: the only limit left is the filesystem's own — the 4,299,210,752-byte file cap (121), and in practice the volume filling (40) well before it — which `fs_write` reports through its own codes. The 64 KiB constant became an 8 KiB chunk size — a tradeoff between image bytes and write calls, not a policy about how much output is allowed. **Kept in this table and in `ar_strerror` rather than renumbered**, per this file's own rule: a code that ever shipped keeps its number, and a crash log from an older image may still carry it | *(none — was `redir_flush`)* | retired |
| 249 | `E_SAVE_NO_BODY` | `save <file>` was run with no response body to write — no fetch has succeeded since boot, or the last one failed. **Refused rather than satisfied from whatever is still in the buffer.** `get` leaves its body in the TCP receive buffer and `gets` in `sh_tls_body`, and neither is cleared by a failure, so without this a `save` after a failed fetch would write the PREVIOUS document under the new name — a stale page presented as a fresh one, with nothing on screen to suggest it. Both commands clear the valid flag when they start and set it only on success, which is what makes this code reachable at all | `save` | live |
| 250 | `E_URL_SCHEME` | A URL was given to the command that does not speak its scheme — `https://` to `get`, or `http://` to `gets`. **A refusal, not a parse failure**: the URL is well-formed and this is simply the wrong verb for it, which is why the message names the other one and prints the exact command to type. Not silently upgraded or downgraded, and that is the point: routing an `https://` URL through `get` would send the request in the clear after the user asked for TLS, and routing it through `gets` behind their back would fail on a missing pin (`docs/CRYPTO.md`) and look like a network fault. Before this existed the whole URL was read as a hostname and the failure surfaced as **206** `no such name`, sending the reader to the resolver instead of to their command line | `get`, `gets` | live |

## 315–327 · ARSH, the remote-shell transport (`net/arsh.kr`, `net/arsh_tcp.kr`)

The protocol itself is in `net/arsh.kr` and reports nothing: it returns 1 or 0 so
the same source can compile for a hosted target (`tools/arshcli.kr`) where this
registry does not exist. Every code below is raised by the TCP binding, which is
where a failure has somewhere to be reported.

| Code | Name | Meaning | Raised by | Status |
|------|------|---------|-----------|--------|
| 315 | `E_ARSH_CONNECT` | `tcp_connect` did not complete inside its budget: nothing is listening on that address and port, or the path does not reach it. **Distinct from 318, where a peer demonstrably answered**, and the two send an operator to different places -- this one to whether the server is running, that one to what it did once it accepted | `arsh_tcp_connect` | live |
| 316 | `E_ARSH_ENTROPY` | `rng_bytes` refused, so there is no ephemeral secret and the handshake was never started. A code rather than a fallback, and the fallback is the thing being refused: an ephemeral key from a degraded source is a key an attacker may be able to reconstruct, and the whole forward secrecy of the session rests on it. Distinct from 209 `E_RNG_NO_ENTROPY`, which is the pool reporting its own state -- this is a caller that asked for key material and did not get it | `arsh_tcp_connect` | live |
| 317 | `E_ARSH_SEND` | A send did not complete: the ephemeral key during the handshake, or a record afterwards. One code for both because the remedy is identical -- the connection is gone and there is nothing to retry over it -- and because the ARSH state machine is linear, so the console line names which step was in progress | `arsh_tcp_connect`, `arsh_tcp_send` | live |
| 318 | `E_ARSH_NO_REPLY` | The peer accepted the connection and fewer than 128 bytes of handshake reply arrived before the timeout. **The reply is a fixed 128 bytes** -- ephemeral, host key, signature -- so a short read is not a partial message to be resumed later, it is a peer that is not speaking ARSH or one that died mid-handshake. Refused rather than padded, because deriving over a zero-filled tail would produce a session id that disagrees with the peer's and fail later as "corruption" | `arsh_tcp_connect` | live |
| 319 | `E_ARSH_HOST_KEY` | The host key in the reply is not the pinned one. **This is the code a person has to act on**, and it is deliberately not the same as 320: the peer is not who it claims, which is ssh's changed-host-key warning, and the remedy is a human decision about which key is right. `cmd_arsh` prints the key that answered so the two can be compared rather than guessed at. Checked BEFORE the signature, because a signature that verifies under an unexpected key proves only that somebody holds a key -- not the question being asked | `arsh_tcp_connect`, `cmd_arsh` | live |
| 320 | `E_ARSH_HANDSHAKE` | The signature over the exchange hash does not verify, or the X25519 shared secret came out all zeroes. The peer holds the right host key and is nevertheless broken or hostile -- a different problem from 319 with a different fix, which is why they are two codes. **The split was made after a mutation**: `arshcli` reported both as "host-key-refused", and a mutation that put a different ephemeral on the wire than the client hashed was duly blamed on the key store. A diagnosis that names the wrong cause is worse than none | `arsh_tcp_connect` | live |
| 321 | `E_ARSH_NOT_LIVE` | A send or a receive with no session established. A caller error, and a code rather than a silent no-op because the alternative is a `send` that appears to succeed while nothing goes out -- and for a transport whose entire job is confidentiality, "it looked like it sent" is the worst available outcome | `arsh_tcp_send`, `arsh_tcp_recv` | live |
| 322 | `E_ARSH_RECORD_LONG` | A record whose declared plaintext length does not fit the 8192-byte buffer, or an outgoing payload that does not. **The protocol permits 64 KiB and this binding does not**, deliberately: three 64 KiB buffers of kernel BSS for what is almost always a line of text. Refused by name rather than truncated -- the length is the AAD, so a truncated record decrypts over the wrong bytes and fails authentication in a way that reads as corruption. Checked on SIZE ALONE and before any bytes are read, because authentication happens after they are in the buffer | `arsh_tcp_send`, `arsh_tcp_recv` | live |
| 323 | `E_ARSH_TRUNCATED` | The stream ended, or stalled past the timeout, part-way through a record. **The code exists because a bare TCP FIN cannot say whether a session finished or was cut**, which is what the CLOSE opcode is for: a peer that stops without one has been interrupted, and a receiver that read EOF as a clean finish would accept a truncated session as a complete one. The same hole TLS closes with close_notify | `arsh_tcp_recv` | live |
| 324 | `E_ARSH_REFUSED` | A record arrived whole and its Poly1305 tag does not authenticate it under the expected key and sequence number -- or it declared a zero-length plaintext, which no sender produces because every record carries a channel opcode. **The sequence number does not advance**, so a rejected record does not consume a nonce and desynchronise a connection that was merely attacked. Distinct from 210 `E_AEAD_AUTH_FAILED`, which is the primitive reporting its own result: this is the transport's decision about a framed record | `arsh_tcp_recv` | live |
| 325 | `E_ARSH_SEAL` | `arsh_seal` refused: a payload past the protocol maximum, or a direction whose sequence number has reached 2^64-1. **The counter is refused rather than wrapped** -- a wrapped counter repeats a nonce, and a repeated nonce under the same key is the one failure mode ChaCha20-Poly1305 does not survive at all | `arsh_tcp_send` | live |
| 326 | `E_ARSH_OPCODE` | An authenticated record whose channel opcode is neither DATA nor CLOSE. **Authenticated, which is what makes this a refusal and not an attack**: the peer holds the session keys, so the overwhelmingly likely cause is a version mismatch. Refused rather than ignored, because an opcode this build does not implement is a message somebody expected to be acted on, and skipping it silently makes a half-understood stream look like a healthy one | `arsh_tcp_recv` | live |

| 327 | `E_ARSH_NO_EXIT` | The channel closed cleanly and no EXIT record ever arrived. **The alternative is reporting success for a peer that never said what happened** -- a caller with nothing but "the session ended" would print `exit 0`, and a command that was never actually run would be indistinguishable from one that worked. Distinct from **323**, where the stream was cut: this one had an orderly CLOSE and simply omitted the status, which is a peer that does not implement the channel rather than a broken link | `cmd_arsh` | live |

## 328–334 · Staged kernels on x86_64 (`arch/x86_64/x86_kstage.kr`)

The x86_64 half of begonia's `kstage`, whose refusals were printed lines and not codes. These are codes because the x86_64 shell reports through `sh_err` and the boot loader through the handoff log, and "the loader did not swap" has six different remedies.

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 328 | `E_KSTAGE_VOLATILE` | A `kstage` command on a machine whose volume is the RAM disk. **Refused rather than done**, because an image staged there is gone at the next reset and `kstage arm` would report a machine armed to boot a file that will not exist -- the one outcome an operator must not be told they have | `kst_stage`, `kst_arm`, `kst_disarm` | live |
| 329 | `E_KSTAGE_NOT_IMAGE` | The file has no multiboot header in its first 8 KiB, no address fields (flags bit 16), a load address other than 0x400000, a zero entry, or is under 4 KiB. **Asked at stage and at arm time, not first at the jump**: by the time the loader finds it, the latch would be spent on an image that could never have run | `kst_image_entry` | live |
| 330 | `E_KSTAGE_TOO_BIG` | The image is larger than kstage takes on this machine. **x86_64:** over 8 MiB — a bound on what a file on the volume can make the boot path allocate, not a property of kernels. **begonia (widened 2026-09-15, rule 3):** over the upload buffer's payload, 32 MiB less its 8-byte length header — the one buffer `kstage` stages from and `kstage load`, `kstage arm` and the boot loader read back into. One condition with one remedy on both (a smaller image), so one code; the bound differs per board, not the meaning. On begonia a staged.img over the bound is **refused, never truncated**: the read loop used to stop at the cap and hand the prefix on as the whole image | `kst_slurp` · begonia `kstage_write`, `kstage_read_into` | live |
| 331 | `E_KSTAGE_NOT_STAGED` | `kstage arm`, or an armed boot, with no `/staged.img`. Distinct from 333: nothing is there, as opposed to the wrong thing | `kst_read_staged` | live |
| 332 | `E_KSTAGE_ARM_RECORD` | `/staged.arm` is short or has the wrong magic. **One code for both**, under rule 2: "not a readable arm record" is one condition with one remedy, which is to arm again | `kst_autoboot` | live |
| 333 | `E_KSTAGE_MISMATCH` | The image on the disk does not have the length or FNV-1a the arm record names. **Checked at boot**, because arming proved the bytes were good then, and the thing about to be jumped into is what the disk returns now. Re-staging without re-arming lands here on purpose: an arm record names an image, not a filename | `kst_autoboot` | live |

| 334 | `E_KSTAGE_LATCH` | `/staged.jump` could not be written, or did not read back with this kernel's stamp. **The loader refuses to jump without it**: everything after the latch can hang, and a jump with no latch behind a watchdog is a boot loop -- the staged kernel is reset, the loader finds nothing recorded, and enters it again | `kst_latch_set` | live |

## 335 · The shell (`core/shquote.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 335 | `E_SH_UNTERMINATED_QUOTE` | A `"` or `'` opened a quoted string at the start of a word and nothing of the same kind closes it. **The line is refused, not run**: where the string ends decides what the line means (whether a `>` redirects, what `write` stores), and running a guess at it is how `echo don't > m.txt` once silently stopped redirecting. A quote inside a word is an ordinary character and never raises this | `shq_check` (both shells) | live |

## 336 · HTTP, streamed (`net/http.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 336 | `E_HTTP_SINK_CHUNKED` | The server sent `Transfer-Encoding: chunked` to `http_sink`. **Refused, not measured**: the sink hashes and counts the body as it streams past without decoding it, so a chunked body's length and FNV-1a would describe the chunk framing and read as plausible numbers for content they are not. `http_get` decodes chunks and remains the way to fetch one | `http_sink` | live |

## 337 · Journal (`core/journal.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 337 | `E_JR_WRITE` | The journal could not open or keep its files on the mounted volume. **Raised into the crash record only, never returned to a caller**, as `rec_event(REC_KIND_JOURNAL, 337, <arg>)`: the journal must never journal its own failures, which is what calling `sh_err`/`ar_set_err` here would risk turning into. `jr_start` raises it once, counts it in `jr_write_failures()`, and leaves this boot RAM-only (it returns 0, events stay in the ring) when: the filesystem is not ready; `log/` cannot be looked up (a device fault reading the root directory, as opposed to it simply being absent) or created for a reason other than already existing; `log/counter` cannot be looked up (other than absent), is unreadable or short (arg = the bytes read; a 0-byte counter counts as absent), or cannot be created or written back; this boot's `log/boot-NNNNNN.txt` cannot be created; `log/current` cannot be looked up (other than absent), created, truncated or written; or `log/recseq` cannot be looked up (other than absent), is unreadable or short (arg = the bytes read; a 0-byte recseq counts as absent), or cannot be created or written. `jr_flush` raises it when an append to the running boot's log file fails or comes back short (arg = the bytes actually appended), leaving the events pending for the next flush, and when the `log/recseq` rewrite after a successful append fails (arg 0; the appended lines are durable, so the cost is duplicate recovered lines on a later boot, never loss). Each of those two `jr_flush` sources has its own episode gate: one record entry per success-to-failure transition, not one per retry, while `jr_write_failures()` counts every failed attempt | `jr_start`, `jr_flush` | live |

## 338 · Handset shell, UFS hand writes (`boards/begonia/begonia.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 338 | `E_SH_UFS_HAND_RW` | `ufs mkfs` or `ufs wtest` was typed on the handset without a hand `ufs mount rw` first, or `ufs perm` asked whether they may run and they may not. `ufs perm` calls the same gate, writes nothing, and exists so that tests can prove the refusal without typing a command that formats the volume when the gate is wrong. **Not 254** (`E_BD_UFS_LOCKED`): since the journal (Task 4) the handset boots with the write latch OPEN so the journal can append, so the latch no longer says whether a person asked for write access. This code is the separate hand permission, set only by the `ufs mount` handler when `rw` was typed and cleared by any other `ufs mount`, by `ufs umount` and by every return to the ramdisk. Without it, a freshly booted phone was one command from formatting the owner's volume. The refusal is checked before the command's first write, and `test.sh` checks that ordering from source | `beg_ufs_hand_rw_ok` (`ufs mkfs`, `ufs wtest`, `ufs perm`) | live |

## 339 · Handset journal, no timer (`boards/begonia/begonia.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 339 | `E_SH_JR_NO_TICK` | `beg_journal_volume` watched `sys_ticks()` for 50 ms of the architected counter and it did not move, so the journal was not started and nothing was mounted: `jr_flush` refuses to write until `hz/20` ticks have passed since its last attempt, and with the tick stuck that never happens, so a journal started on such a boot would never write a line. **Not 337**, which means the journal's own files failed; here it never tried to open them. Journalled into the RAM ring (source `timer`) like the two mount refusals in the same function, and printed on the console | `beg_journal_volume` | live |

## 340–341 · Cross-boot memory on the handset (`boards/begonia/begonia.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 340 | `E_MEMCLAIM_OVERLAP` | One of the six regions this kernel keeps across a reset — the crash record, the handoff log, the kstage latch, the DRAM witness, and the two canaries — lies inside `0x4D010000–0x4D0EFFFF`, the extent MediaTek's boot chain documents as its pstore. The region is **not proven ours**: something outside this kernel may write it between boots, and the failure that produces is a cross-boot instrument that reads as corrupt or, worse, plausible. `arg` is the address of the region that overlaps. **It is a private number no longer**: the site raised `rec_event(10, 1, a)`, and core/record.kr's own rule is that an entry's code is an ERRORS.md code or 0 — the journal renders a record line with `ar_strerror(code)`, so a 1 here printed "block index out of range" against a memclaim row | `beg_memclaim_row` | live |
| 341 | `E_MEMCLAIM_CANARY` | A canary armed by the previous boot came back with its pattern, its complement or its own recorded address changed, so something wrote over cross-boot memory between the two boots. `arg` is the canary's address, which is what distinguishes the two: the one **inside** the pstore extent disturbed says the boot chain used the memory it documents, the one **above** it says something reached past the line. **Aliasing is why the address is in the canary at all** — a DRAM controller reprogrammed by the boot chain can leave the same physical page answering elsewhere, and a pattern alone reads back perfectly in that case. Was `rec_event(10, 2, a)`, for the reason **340** was 1 | `beg_canary_verdict` | live |

## 342 · Formatting a volume (`core/arfs.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 342 | `E_FS_MKFS_UNCONFIRMED` | `fs_mkfs` was asked to format a volume that is not scratch (`bd_is_scratch() == 0`) and no caller had set `fs_mkfs_confirm` on the line above the call. **The last line under a mistake whose cost is unrecoverable**: this function used to write a fresh superblock over whatever the block layer pointed at, which on the handset is the owner's `userdata` — their staged kernel, their link key, every boot's log. An experiment on a probe build proved no path reaches it there today except `ufs mkfs` after a typed `ufs mount rw`, so this guards the future rather than a live bug. **Three callers legitimately format something persistent** and each sets the flag immediately above its call: `crypt format` (the volume was just rewritten from block 0), x86_64's boot when a device carries no ArFS at all (any volume that mounts is refused instead), and the handset's `ufs mkfs` (behind **338**'s typed gate). The flag is consumed by `fs_mkfs` as its first act, so it authorises exactly one call and cannot be left standing. The failure mode is a refusal, not a loss. **Covered by `errtest`'s `mkfs-unconfirmed-refused-342`, `mkfs-confirmed-past-the-guard` and `mkfs-confirm-is-consumed` rows**, which drive the guard with the block layer switched to `BD_BACKEND_NONE`: non-scratch by the same predicate a real volume is, and the one backend where a broken guard can still destroy nothing, so each row reads the CODE rather than the survival of data. Who may set the flag is a source rule instead — `test.sh`'s `the format flag: who may set it` rows for this kernel, and `check_begonia_journal.py`'s `mkfs-confirm-only-in-the-hand-gated-format` for the handset | `fs_mkfs` | live |

## 343–344 · Boot health checks (`core/health.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 343 | `E_HL_DEADLINE` | A boot health check was still `PENDING` when `now - anchor` reached its deadline, so `hl_poll` stored it as `FAIL`. **A deadline is the only way a check that never answers becomes a verdict**: an eval hook that keeps returning PENDING would otherwise hold the whole boot at `HV_NONE` forever, and a verdict that never arrives is exactly the state the incident produced -- a kernel alive, broken, and judging nothing. The code is journaled with the check's name as the line's text, which is what tells the two FAIL kinds apart: a check whose hook returned `HL_FAIL` journals code 0, because the board already knows why it failed and said so through its own instrument; this code means nobody ever decided | `hl_poll` | live |
| 344 | `E_HL_TABLE_FULL` | A ninth check was offered to a table of eight (`HL_CAP`). **Refused rather than grown**, because the table is a fixed `static` walked from an idle poll and from bring-up: a board that wants a ninth check should say which of its eight it no longer needs. The refusal is journaled at `JR_ERR` with the rejected check's name, so a check that silently never runs is not a possible outcome -- the failure mode this exists to prevent is a board registering more checks than the table holds and the verdict then being computed over the subset that fit, which would read GOOD on a boot nobody fully judged | `hl_add` | live |

## 345 · A kernel entered from a running kernel (`boards/begonia/begonia.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 345 | `E_HL_REENTRY` | `main` read the SCTLR of the regime in effect as its first act and found `M` (bit 0) or `C` (bit 2) already set: **this image was entered from a kernel that was still running**, not from a bootloader. The arm64 boot protocol requires a handover with the MMU and the D-cache off, and both of this board's entry paths were measured against that before the code was allowed to judge anything -- LK hands over `SCTLR_EL2 = 0x30c50830` and a `kexec` trampoline hands over `SCTLR_EL1 = 0x30d00800`, M and C clear in both (docs/PHONE.md). **Why it is fatal rather than untidy:** the previous kernel's dirty D-cache lines outlive the jump, so every uncached store this kernel makes during bring-up -- its handoff log, its crash record, the record's scratch page -- is read back as the OLD kernel's line the moment caches come on, which is the 2026-09-15 incident where a swapped-in kernel re-ran bring-up with a smeared panel and a dead console. The guard runs before a single store could hide the evidence: it tags the handoff log `KX REENT`, writes a `BAD` verdict record with `0xFF` in the codes byte, fails the `vectors` check, and is recorded as `rec_event(7, 345, sctlr)` once the record exists plus a `JR_ERR` journal line. `arg` is the offending SCTLR | `main` (the re-entry guard) and `hl_board_eval(BEG_HL_VEC)` | live |

## 346 · The watchdog's custody of bring-up (`boards/begonia/board_begonia.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 346 | `E_HL_CUSTODY` | `begonia_wdt_pet` was called while the watchdog held custody of bring-up and no milestone had advanced for **30 s**, so the pet was withheld and the watchdog was allowed to reset the phone. **The pet sites are not the bug and were not removed**: roughly ninety of them exist because legitimate work -- a 13.5 MB image read off UFS, a firmware download, a panel init -- holds the CPU for longer than the 31 s the hardware allows between pets, and each one is correct. What none of them can tell is whether the loop around them is still *getting anywhere*: a spin that pets forever is indistinguishable, at the register, from a long read that pets forever, and the first is the 2026-09-20/21 failure where a swapped-in kernel came up with no console and fed the dog until somebody pressed the power button. So custody is held from the moment the watchdog is armed in `main` until the instant before the shell's first prompt, and inside it a pet is honoured only if `beg_boot_mark` or a handoff-log tag advanced `wdt_last_mark` within the last 30 s. **With no timer it does not apply**: `CNTFRQ_EL0 == 0` means the 30 s cannot be measured, and a gate that cannot measure its condition honours the pet exactly as before custody existed. `arg` is the span in CNTVCT ticks since the last milestone. Reported once per boot -- the handoff tag `KX CUST ` always, and this code through `rec_event(7, ...)` only once `rec_base() != 0`, because the record is not up for the whole of bring-up | `begonia_wdt_pet` via `wdt_custody_starved` | live |

## 347–348 · The stamp sentinel search (`core/stamp.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 347 | `E_ST_ABSENT` | `st_find` scanned the whole buffer given to it and found no occurrence of `st_sentinel()`. **Not the same failure as 348**: an absent sentinel means the buffer was never stamped (or the wrong buffer was scanned), while a duplicate means it was stamped more than once — the two have different remedies, and collapsing them into one code would hide which repair applies | `st_find` | live |
| 348 | `E_ST_DUPLICATE` | `st_find` found the sentinel more than once in the buffer it was given. **Refused rather than resolved by taking the first hit**: a scan that silently preferred the lowest-addressed copy would make "which stamp is the real one" a fact about linker layout instead of a decision anybody made, and `tools/stamp-image.py` already documents refusing exactly this shape of ambiguity for the existing `ARSTAMP:` sentinel. `st_find` walks the ENTIRE buffer before deciding — a scan that stopped at the first match could never detect this condition at all, which is what `tests/sttest.kr`'s duplicate row is a mutation target for | `st_find` | live |

## 349 · The arm record's length (`boards/begonia/begonia.kr`)

| code | name | meaning | raised by | status |
|---|---|---|---|---|
| 349 | `E_KSTAGE_ARM_LEN` | `staged.arm` was read back and the byte count `fs_read` actually returned is **neither** `kstage_arm_len_old()` (24, every record written before plan 4 Task 2) **nor** `kstage_arm_len()` (32, this kernel's own writer, which adds the armed image's stamp FNV as a fourth word). **The two valid lengths are not an error at all**: `fs_read` (core/arfs.kr) clamps a request to the file's real size and returns the count it moved, so a pre-Task-2 record asked for 32 bytes correctly reads back 24 — that short read IS the compatibility signal, read by both `kstage status` (begonia.kr) and the boot reader (`kstage_autoboot`), and it reports the stamp as absent (0) rather than refusing. This code is for what is left over: a length that is neither, which no writer in this tree produces and which the two readers before this task refused unconditionally as "short". **Not the same condition as `E_KSTAGE_ARM_RECORD` (332)**, x86_64's own code for its unrelated, single-length arm record on `kst_autoboot` — that arch's record never grew a stamp and has exactly one valid length, so it has no equivalent of this ambiguity to resolve | `kstage_status`, `kstage_autoboot` | live |

## 350–353 · Swaps go through storage (`boards/begonia/begonia.kr`)

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 350 | `E_KEXEC_UNVOUCHED` | `kexec go` was asked to enter a buffer that nothing on the volume has vouched for. The staged-load record (`beg_stl_*`) is written by every path that read an image back OFF storage and checked it -- `kstage load`, `kstage arm`'s read-back, and `kstage_autoboot` -- and cleared by every path that filled the buffer without the volume's involvement: `upload`, an HTTP fetch, a read that failed part-way. **This is spec item 4 and it is developer-facing, not a safety interlock**: an upload straight into a jump proves the bytes reached the phone and nothing more, and the image it enters exists nowhere afterwards, so a kernel that comes up broken cannot be compared against what was meant to be there. The refusal names the two ways forward -- `kstage` then `kstage load`, or `tools/begonia-swap.sh` from the desktop -- and `kexec go unstaged` is the escape hatch, itself gated (see 352) | `beg_kexec` | live |
| 351 | `E_KEXEC_STL_MISMATCH` | The staged-load record exists but the buffer no longer matches it, by length or by FNV-1a. **Not the same condition as 350**: something DID read an image back off the volume, and then the buffer changed underneath that verification. The FNV costs nothing extra -- the same pass already runs for the target record's stamp -- and the remedy is one word, `kstage load` again. The refusal prints both lengths and both checksums rather than announcing a mismatch and leaving the reader to find out which | `beg_kexec` | live |
| 352 | `E_KEXEC_UNSTAGED_SHUT` | `kexec go unstaged` was typed on a boot whose persistent volume came up. The hatch exists for the one state where the staged path is impossible, and the gate is `beg_vol_mount_failed` -- set only in the four `beg_journal_volume` branches that end a boot without a volume, cleared by a successful hand `ufs mount rw`. **The obvious gate would have been wrong**: `kstage_persistent()` answers "is the block layer on UFS right now", which is also false on every ordinary ramdisk boot and on any session where `fstest` has returned to the ramdisk, so gating on it would have reopened unstaged swaps as the normal case -- exactly what spec item 4 refuses | `beg_kexec` | live |
| 353 | `E_KSTAGE_SAME_STAMP` | `kstage` was asked to write an image whose build stamp hashes to the running kernel's. **A usability rule, not a safety one**, and the distinction is worth stating because plan 4 Task 3 settled the safety question the other way: an identical image now reads as JUMPED, which is both true and what lets a BAD verdict reset the phone. What is left is that staging the kernel you are already running is almost always a stale build directory -- the swap appears to work, `version` is unchanged, and the operator concludes their change did not take when it was never built. Refused at WRITE time, so the volume never holds it. A scan that cannot say -- no sentinel, or two -- does **not** refuse: `st_find` has its own codes (347, 348) for that, and refusing a good image for an unactionable reason is worse than staging it | `kstage_write` via `kstage_same_stamp` | live |

## 354 · The bad-image list (`boards/begonia/fallback.kr`)

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 354 | `E_FB_BAD_WRITE` | `bad.lst` could not be created or appended to. The list records the FNV-1a of every image that failed to boot, and the chooser reads it before jumping anywhere — so a handset that cannot write it will retry a broken image. **Reported, never fatal**: refusing to boot because a log could not be written turns a degraded phone into a dead one, so the caller journals this and carries on. **Not raised for a refusal**: `fb_bad_add` also returns 0 when the running kernel was entered by a jump, which is the guard that keeps `bad.lst` F's alone, and that is a rule being obeyed rather than an error — it sets no code. An entry already present is a SUCCESS for the same reason: the same image can fail twice and should not spend two of the sixty-four slots on one fact | `fb_bad_add` | live |

## 355–356 · The known-good slots (`boards/begonia/fallback.kr`)

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 355 | `E_FB_GOOD_RECORD` | `good.arm` is present but unusable — the wrong length, the wrong magic, a slot index outside 0..1, or it could not be written. **Absent is deliberately NOT this code**: a handset that has never promoted anything has no `good.arm`, which is the state every phone ships in, and reporting it would bury the one case that is a genuine fault. A record that is present and wrong means something wrote over it, and silently treating that as "absent" would hide a volume going bad behind a handset that merely stopped falling back. **The slot index is range-checked before the record is published**, because `fb_slot_name` resolves anything non-zero to slot b — so an unchecked record claiming slot 7 would be read as b and then verified against b's contents, letting a corrupt record pass as a good one | `fb_good_read`, `fb_good_write` | live |
| 356 | `E_FB_GOOD_FNV` | The known-good slot does not contain what `good.arm` vouches for: the file is missing, short, or its FNV-1a disagrees. **This is the check that makes the fallback worth having** — an image promoted months ago and since damaged is worse than no fallback at all, because the handset would jump into it believing it good. Verification costs a full read of the image, about ten seconds for 13.5 MB, and is therefore paid only on a boot that is actually considering the fallback (one where the staged image is missing or condemned) and never on an ordinary boot | `fb_good_verify` | live |

## 357 · Promotion (`boards/begonia/fallback.kr`)

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 357 | `E_FB_PROM_VERIFY` | A promotion copied the image into the free slot and the read-back hashed to something else. **The read-back is a genuine re-read, not the FNV accumulated during the copy**: hashing what was meant to be written proves the arithmetic, and the arithmetic is not what is being trusted here — the storage is. **`good.arm` is NOT rewritten when this fires**, which is the whole shape of the commit: the previous known-good image stays live and the half-written slot is simply the one the record does not name, so the handset never loses its fallback to a failed attempt to improve it. Promotion is attempted at most once per boot, and the flag is set *before* the work rather than after — a promotion that fails half-way must not be retried on the next main-loop pass, spending forty seconds to fail the same way for ever | `fb_promote` | live |

## 358-361 · The automatic join (`boards/begonia/begonia.kr`)

Four codes for one command, and the reason is that `wifi auto` is the only thing in this
shell that runs **unattended**. Every other refusal here is read one line later by the
person who typed it; this one fires from the main loop a few seconds after boot, printing
into a console that may be the wedged one the whole feature exists to route around. A
message on a wire nobody is holding is not a diagnosis, so each way the join can end badly
takes a number and goes into the journal as well. That is worth the four rows because the
journal *is* reachable afterwards — `mtu3_tx_restart` gets the console back on its own —
so `jr` can answer "why is there no network" for a boot whose output nobody saw.

**None of them carries the passphrase.** The journal text is the SSID in every case,
including 360, which is specifically about the key: the ring is flushed to files on the
volume and printed by `jr`, and a key that reaches either of those is a key that has left
the handset.

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 358 | `E_NETCFG_PARSE` | `net.cfg` exists and does not yield an SSID and a passphrase — empty, no newline inside the first 63 bytes, a second line that is missing or 79 bytes or longer. **Distinct from the file being absent, which is not an error and raises nothing.** The two are genuinely different answers: no file is the state every handset starts in and means nobody opted in, while a file that will not parse is a credential somebody saved and cannot use, and it is the one that strands a boot. `wifi_cfg_load` returns 0 for both and sets this only for the second — not a third return value, because every caller tests `== 0` and a 2 would read as success at all of them | `wifi_cfg_load`, reported by `wifi auto` | live |
| 359 | `E_NETBOOT_NOT_HEARD` | The saved SSID appeared in neither the 5 GHz nor the 2.4 GHz scan. **Both bands are tried before this fires** — not being heard on 5 GHz is a band, not a failure, and a handset may be anywhere in the house. Selection is by SSID and never by scan index: the index moves between boots and this tree has already joined the wrong network because of it | `wifi auto` | live |
| 360 | `E_NETBOOT_PSK` | The saved passphrase was refused by `wifi_psk_set` before the join was attempted. **The key is set before the association on purpose**: the access point sends EAPOL-Key M1 the moment the association completes, and a station with no key answers nothing — three M1s and a DEAUTH, measured. Failing here therefore means the join was never tried, which is a different report from one that was tried and did not hold | `wifi auto` | live |
| 361 | `E_NETBOOT_NO_ADDR` | The preamble, the association and the key exchange all reported success and `net_ip()` is still zero. **The outcome is an address, not a sequence that ran**: an association that holds with a DHCP that never gets an answer looks, at every step above, exactly like a join that worked. This is the only step whose success requires the other end to have agreed, so it is the one the command is judged on | `wifi auto` | live |


## 362-365 · The diagnostic report (`boards/begonia/begonia.kr`)

The reporter exists because **every instrument on this handset answers by printing**, and on
2026-09-25 the thing that broke was the console. `hlog`, `jr`, `mtu3 d`, `rec tail` and
`version` were all on the far side of the fault while the kernel ran happily for an hour.
So the kernel reads its own instruments through the capture sink and sends the transcript
over the network the auto-join brought up.

It is **not a shell**. It runs a fixed list of six commands in a fixed order and accepts
nothing from the far end, which is why it can exist before the trust decision an inbound
server needs. The list is fixed rather than configurable on purpose: a report whose contents
come from a file that may itself be what is broken is a report that can fail to contain the
answer.

`report.cfg` is a **separate file from `net.cfg`**, because a credential and a destination
are not the same opt-in — a handset that joins a network should not thereby report to
somebody. Unlike `net.cfg` it holds nothing secret: an address, a port and a *public* key.

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 362 | `E_REPCFG_PARSE` | `report.cfg` exists and is not `<ip> <port> <64-hex-host-key>` — a bad dotted quad, a missing or out-of-range port, or a key that is not 64 hex digits. **Distinct from the file being absent, which raises nothing**, exactly as **358** is distinct for `net.cfg`: no file means nobody asked for reporting, and journaling that on every boot of every handset would bury the lines worth reading | `beg_rep_load` | live |
| 363 | `E_REPORT_CONNECT` | The collector could not be reached: no carrier, no route, nothing listening, or **the peer's host key is not the pinned one**. The pin is checked by `arsh_tcp_connect` *before* the session goes live, so a wrong key costs a handshake and not a byte of the diagnosis — which matters, because this connection carries the kernel's own internals off the device | `beg_rep_run`, `beg_rep_ship` | live |
| 364 | `E_REPORT_SEND` | A record was refused or lost part-way through the transfer. Separate from 365 because the remedies differ: this is a link that died with bytes still to send, that one is a link that carried everything and produced no acknowledgement | `beg_rep_ship` | live |
| 365 | `E_REPORT_NO_ACK` | The session ended without an `EXIT 0` record. **The ack is the whole point of having one**: `arshcli collect` sends `EXIT` only after the file is fsynced and renamed under its final name, so that record is the single piece of evidence that the report is somewhere a person can read. Treating the `CLOSE` alone as success would report delivery for a transfer whose last write failed — and this is the one path on the handset whose entire job is to be believed about what happened. A non-zero status lands here too: the collector is saying it did not commit | `beg_rep_ship` | live |


## 366 · The staged-image arm (`boards/begonia/begonia.kr`)

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 366 | `E_KSTAGE_DISARM` | A staged image reached a healthy verdict and the PMIC would not take the write that spends its arm. **The arm is one-shot now, and this is the one way that can fail silently.** A handset that believes it is disarmed while `SPAR1` bit 2 is still set enters the same staged image on every cold boot for ever — which is precisely the trap this changed to avoid, and the worst version of it is the one nobody is expecting. `rtc_kstage_arm_write` reads the register back, so this is a real refusal by the PMIC rather than an unchecked store | `kstage_arrived` | live |


## 367-370 · The inbound shell (`net/arsh_srv.kr`)

A shell onto the handset over ARSH. **It runs no arbitrary programs** — it feeds the built-in
command dispatcher, which is the same surface the USB cable already offers, unauthenticated,
to anyone who plugs in. What changes is *reach*: a cable needs hands on the device and a
network does not, which is what the authentication is for.

Two files on the volume turn it on and nothing else does: `arsh.key` (this handset's Ed25519
host secret, 64 hex digits) and `arsh.auth` (one 64-hex client public key per line). **Both
must be present.** A key with an empty allow-list does not listen either — it would refuse
every caller, so it would be a service running for no reason, and an operator who believes
they have a shell and does not is worse off than one who was told.

| code | name | what it means | raised by | state |
|------|------|---------------|-----------|-------|
| 367 | `E_ASRV_LISTEN` | The server could not start: no host key loaded, `arsh.key` present and unparseable, a tick rate of zero, or `tcp_listen` refused the port. **`tcp_listen` refusing is the interesting one**: `net/tcp.kr` has a single control block, so a listener and an outbound connection cannot coexist. That is why the reporter runs first and this starts only once it has finished — whichever gets there first owns the socket | `arsh_srv_start`, `beg_asrv_poll` | live |
| 368 | `E_ASRV_HANDSHAKE` | A peer connected and its key exchange was refused — a short or malformed ephemeral key, or a degenerate shared secret. Distinct from **369**: this peer never got as far as claiming an identity, so there is nothing to say about whether it would have been allowed one | `arsh_srv_poll` | live |
| 369 | `E_ASRV_AUTH` | A peer failed the auth step, **or the server refused to start because nothing was authorised**. The peer cases are: the first record was not an `AUTH`, the signature did not verify, or the key is not in the allow-list. **The last two get the same refusal on the wire, deliberately** — telling them apart tells whoever is trying which half they got right, and the remedy for both is identical. **The ordering case is a refusal in its own right**: exactly one record is read and it must be the auth, so a peer that sends an `EXEC` first and an `AUTH` second is refused rather than served and then asked | `arsh_srv_poll`, `arsh_srv_start`, `beg_asrv_poll` | live |
| 370 | `E_ASRV_PROTO` | An established session broke the record layer or was cut: a zero-length or oversized record, one that failed authentication, an opcode not legal from a client (an `EXIT` or a `STDERR` claiming to come from one), or a peer that vanished mid-record. **The size refusal happens before a byte is copied** — the length prefix is authenticated, but authentication happens after the bytes are in the buffer, so a declared length larger than the buffer must be caught by size alone. It is the one field an unauthenticated peer controls | `arsh_srv_try_recv`, `arsh_srv_send` | live |


| 371 | `E_PE_NOT_PE` | `kexec` was handed a file that is not a PE at all — no `MZ`, no `PE\0\0` at `e_lfanew`, or an `e_lfanew` pointing outside the file. **Separate from 373 because the remedies have nothing in common**: this says "you picked the wrong file", that one says "this loader will not run this image". The multiboot path is tried only after this one declines, so a `--emit=image` kernel reaches it untouched | `x86_pe_parse` | live |
| 372 | `E_PE_MACHINE` | The COFF `Machine` field is not `0x8664`. **A PE carries exactly one architecture** — that is the permanent reason UEFI is single-architecture and the fat-image work stops at this boundary — so an arm64 `BOOTAA64.EFI` is a perfectly well-formed PE that must not be entered here. It gets its own code because the fix is "build for this machine", which no other refusal in this group implies | `x86_pe_parse` | live |
| 373 | `E_PE_FORM` | A PE this loader will not run: not PE32+, a `SectionAlignment` other than 4 KiB, an optional header too short to hold the fields read from it, an entry point outside the image, a section whose virtual span leaves `SizeOfImage` or whose raw data leaves the file, or **a non-empty base-relocation directory**. That last one is the substantive check: no fixups are applied, so an image linked for its own `ImageBase` would be loaded at an address none of its absolute references point to | `x86_pe_parse` | live |
| 374 | `E_PE_FIT` | `SizeOfImage` exceeds the 4 MiB window `kexec` loads into. The window is `0x400000..0x800000`, the rest of the `EfiConventionalMemory` range OVMF reports at `0x00100000..0x00800000` on every memory size measured here — and the same range the multiboot path already copies into, which is why reusing it keeps one assumption about low memory rather than two | `x86_pe_parse` | live |

| 375 | `E_RT_SHORT` | A Roughtime response too short to be a message at all. Separate from **376** because it is the shape of a truncated datagram rather than a malformed one, and points at the transport | `rt_verify` | live |
| 376 | `E_RT_TAGS` | A Roughtime message whose structure does not hold up: a missing `SIG`/`CERT`/`SREP`/`INDX`/`PATH`, a tag count past the header, a value whose bounds leave the buffer, or a field of the wrong width. **These are bytes off the network read before a single signature has been examined**, so every bound is a refusal rather than a read — and a `SREP` or `DELE` too large for the join buffer lands here too, because a truncated message is one a signature would verify over the wrong bytes | `rt_verify` | live |
| 377 | `E_RT_SIG` | Either Ed25519 check failed — the delegation under the server's long-term key, or the response under the delegated key. **One code deliberately**: both mean "this did not come from the key we pinned", the remedy is identical, and telling them apart tells whoever is trying which half they got right. The miscount that made the delegation context 35 bytes instead of 36 produced exactly this, on every valid response | `rt_verify` | live |
| 378 | `E_RT_MERKLE` | The Merkle root recomputed from **our** nonce does not match the one the server signed, or `PATH` is not a whole number of 64-byte hashes. **This is the replay check**: without it the signature is over somebody else's request and a recorded response is indistinguishable from a fresh one, which is the entire reason a nonce is sent | `rt_verify` | live |
| 379 | `E_RT_WINDOW` | `MIDP` falls outside the delegation's own `[MINT, MAXT]`. The online key is only authorised to speak for a window; a midpoint outside it is a claim the long-term key never covered, whatever the signatures say | `rt_verify` | live |

| 380 | `E_ARSH_CFG_PARSE` | A line in `~/.config/arsh/config` that does not hold up: an unknown directive, a missing field, a token too long for its buffer, a name outside `[A-Za-z0-9._-]`, an address that is not a dotted quad, a port of 0 or above 65535, or a host key that is not exactly 64 hex digits. **One code because the remedy is one thing** — open the file and fix that line — and the command that WRITES a profile checks each field separately so an operator mistyping an argument is told which one. **An unknown directive is an error and not a skip**: a config written for a newer `arsh` would otherwise come up with fewer machines than it plainly declares, and nothing would say why | `acfg_parse`, `acfg_set` | live |
| 381 | `E_ARSH_CFG_FULL` | A seventeenth profile, or a config too large to render into its buffer -- or, on load, a config file larger than the 8191 bytes its 8 KiB buffer holds, refused before a byte is parsed (a read cut at the buffer parses as a shorter list of machines, and the next save would write that back). The table holds sixteen machines maintained by hand; the seventeenth is far likelier to be a script appending in a loop than a real one. **Refused rather than wrapped**, because dropping the oldest would lose a profile the caller has just been told was saved | `acfg_set`, `acfg_save` | live |
| 382 | `E_ARSH_KEY_PERMS` | The identity key at `~/.config/arsh/id` can be read by the group or by everybody. This is the client's *signing* key: whoever reads it can log in to the handset as this client for as long as the key stays in the allow-list, which is why ssh refuses the same thing. **Refused, never repaired.** A silent `chmod` would hide that the key HAS been exposed — possibly for months — and whether that warrants generating a new one is the operator's call, which they can only make if they are told. **Linux only**: Windows has no mode to read, and the key relies on the profile directory's default ACL (`%USERPROFILE%` is private to its owner). | `acfg_identity_load` | live |
| 383 | `E_ARSH_NO_PROFILE` | A profile named by `-p`, by `arsh default` or by `arsh forget` that is not in the config — or a `default` line naming a profile the file does not contain. Distinct from **380** because the file is well-formed and the remedy is `arsh list`, not an editor | `acfg_find` callers | live |
| 384 | `E_ARSH_NO_IDENTITY` | No identity key saved yet, or one whose contents are not 64 hex digits. Separate from **382**: that one is a key that exists and must not be used, this one is a key that is not there. The remedy differs accordingly — `arsh setup` here, a decision about exposure there | `acfg_identity_load`, `acfg_identity_save` | live |
| 385 | `E_ARSH_CFG_PATH` | The config directory cannot be built or written: neither `$XDG_CONFIG_HOME` nor `$HOME` is set (on Windows, `%USERPROFILE%`), a variable or a path would not fit its buffer, the config or key exists but cannot be opened for any reason other than "missing" (held by another process, access denied), or the write, close or rename failed -- a write that took fewer bytes than offered included, refused before the rename so the old config stays whole. **A truncated path is refused rather than used**, because a path cut short is a path to a different file — and `cstr_copy` truncates silently, so the length it returns is the only way to notice | `acfg_dir`, `acfg_path`, `acfg_write_file`, `acfg_load`, `acfg_identity_load` | live |
| 393 | `E_ARSH_WIN_UNSUPPORTED` | A mode or flag of `tools/arshcli.kr` that the **Windows** build does not run yet: an interactive session (bare `arsh`, or `-p <name>` / `--` with no command -- Stage 2), `put` and `putto` (file push), the servers (`serve`, `shell-serve`, `stdio`, `shell`, `collect`, `put-serve`) and `--auth=`, and the `hostile-*`, `disc-respond` and `attack` harnesses. Each is dispatched from a literal `if get_target_os() != 2` arm the compiler drops from a Windows build (the interactive prompt inside `ac_connect_saved`, since a guard in `main` cannot prune a callee), and the `else` prints this code and exits **13**. **A code rather than a usage screen**, because the command line was right -- the build is what is missing it -- and the message names what DOES run. Never raised on Linux | `ac_unsupported` (tools/arshcli.kr, Windows build) | live |
| 394 | `E_ARSH_WSA_INIT` | The Windows network stack would not start: `WSAStartup(2.2)` failed before the client's first socket (the mapped errno is printed with it), and the client exits **14**. **Distinct from `socket failed`/`connect failed`** (exit 2), which are this connection: this one is the machine -- a missing or broken `ws2_32`, a stack in a bad state -- and no retry of the connection will help. `sys_socket` would start Winsock itself, but it reports both failures as one `-errno`, so the client starts it first, explicitly, to tell them apart. Never raised on Linux | `ac_net_ready` (tools/arshcli.kr, Windows build) | live |
| 395 | `E_ARSH_CFG_SHORT` | The arsh `config` (or `id`) was opened, but the bytes read did not reach the size the file reports, or its size could not be read: a read error the Windows `file_read` builtin cannot report (a failed `ReadFile` reads as 0 = end of file), or a file changing under the read. **The load is refused, so the save that would follow is refused too** -- a partial parse is never rendered back over the whole file. Distinct from **381** (the file is too large for its buffer: the size is known and too big) and **385** (it cannot be opened at all) | `acfg_read_file` via `acfg_load`, `acfg_identity_load` | live |
| 396 | `E_ARSH_DISC_NONE` | No phone answered arsh discovery for that host key: no reply that parsed, echoed this run's nonce, named the pinned key and came from port 2222 (or the `--to` port) arrived within the 1.5 s window. The client exits **2**, the code a connect failure already uses, because both mean "could not reach it" -- the code on the line tells the two apart. **The window is short on purpose** (Windows Defender Firewall admits a unicast reply to a broadcast only within ~3 s); a phone busy in a long command answers nothing, so the remedy is to retry, to check that the phone's arsh server is up (`arsh-srv`), to name the network (`-p <name>` or `--to <a.b.c.255>:2222`, since a bare `find` cannot reach a phone on a subnet the host has no address in, nor one on a /23 or /16 LAN away from the default route), or to look for a firewall dropping the reply (a stateful default-deny rule discards the phone's unicast answer to a broadcast probe; allow inbound UDP from source port 2222) | `ac_disc_none` (tools/arshcli.kr) | live |

| 386 | `E_VPROC_SETTLE` | A CPU-rail VOSEL was written to `ELR0` and read back correctly, but the buck's `DBG0` (what it is ACTUALLY doing) never reached that code within the poll window. **Distinct from 266**: 266 means the PMIC ignored the *request* (the setting register did not take the write); 386 means it accepted the request and the analog block did not act on it, so the rail is not at the voltage the caller was about to trust. It is the difference between "the voltage was not asked for" and "the voltage was asked for and did not happen", and on a rail feeding a running CPU only the second is a live-instability hazard. On a machine with no PMIC (an emulator) a rail write does NOT reach this: `ELR0` also reads back zero, so **266** fires first and 386 is unreachable there | `pwrap_vproc_set_code` | live |
| 387 | `E_VPROC_NOTRACK` | A CPU-rail write was asked for while the matching VSRAM (cache) rail's hardware auto-track was disabled (`RG_LDO_VSRAM_PROCn_TRACK_EN` clear). VPROC feeds the CPU logic and VSRAM feeds its caches; the vendor never writes VSRAM by hand, it lets the PMIC track VPROC. **Raising VPROC with tracking off leaves the caches under-volted** relative to the logic, outside the PMIC's `MIN_VSRAM`/`NORMAL_DIFF` limits — so the write is refused before it happens rather than corrected after. The bootloader normally enables tracking; this fires if it did not, or if the register read did not answer | `pwrap_vproc_set_code` | live |

| 388 | `E_VPROC_VSRAM_CAP` | A CPU-rail raise was asked for whose voltage exceeds the VSRAM (cache) rail's tracking ceiling `VOSEL_HB` (TRACK2 bits 14:8). VSRAM follows VPROC up only as far as HB; a VPROC above it would leave the caches clamped below the logic rail, the same under-volt hazard 387 guards from the other side. **Distinct from 387**: 387 is "tracking is off", 388 is "tracking is on but its ceiling is below this target". Refused before the write, because the remedy (a lower target, or raising HB first — which this code deliberately does not do) is the operator's. HB is read live, and a timed-out read refuses rather than assumes headroom | `pwrap_vproc_set_code` | live |

## 397–409 · App UI services (Plan B/C; registered ahead)

Registered `future` by SP1 Plan A Task 0 so the codes cannot be taken by another tree; Plan B flips each to `live` when it raises it. Bad pointers reuse **182** (rule 5).

| code | name | condition | raised by | status |
|---|---|---|---|---|
| 397 | `E_UI_NO_DISPLAY` | `surface_info` with no compositor display: text console, no framebuffer | surface_info | future |
| 398 | `E_UI_RECT` | A present rect exceeds the surface (`x+w > width` or `y+h > height`) | present | future |
| 399 | `E_UI_PRESENT_FLAGS` | The present flags carry an undefined bit | present | future |
| 400 | `E_UI_BUF_ALIGN` | The present buffer is not 4-byte aligned | present | future |
| 401 | `E_UI_NO_SURFACE` | `present` or `event_wait` before any `surface_info` | present, event_wait | future |
| 402 | `E_UI_REMOTE` | A UI service called from a secondary core (arm64 `runon`) | a64_svc dispatch | future |
| 403 | `E_UI_INFO_SHORT` | `out_len` smaller than the struct (surface_info 48, clock 24) | surface_info, clock | future |
| 404 | `E_UI_EVBUF` | `event_wait` `max_events` is 0 or greater than 64 | event_wait | future |
| 405 | `E_UI_APP_KILLED` | The user closed the app and it did not exit within the 3 s grace | `comp_end`, for exit `0xE001` | future |
| 406 | `E_UI_APP_HUNG` | The app stayed in its own code, returning from none of 13-16, for the hang budget | `comp_end`, for exit `0xE002` | future |
| 407 | `E_UI_PRIVILEGED` | A UI service called from ring 0 (x86 `run0`); unreachable on arm64 | x86 syscall rungs 13-16 | future |
| 408 | `E_UI_HANG_RANGE` | `uihang` given a value outside 1..2500, or not a number | `uihang` (both shells) | future |
| 409 | `E_UI_TZ_BAD` | `tz` given a malformed offset or one outside -12:00..+14:00 | `tz` (both shells) | future |

## Host tools (never decoded by a kernel)

Codes a desktop tool prints itself and no kernel decodes (F-17): `live (host)`, declared under `tools/`, and exempt from both `ar_strerror` ladder rows by the one status filter (`errdoc_codes` in `test.sh`). 443-461 are `tools/fontgen.kr` (SP1 Plan A Task F1a); the output-stage codes 444 and 460 are raised by Task F1b. 462-467 are `tools/fontspec.kr` and `tools/font-sheets.sh` (Task F2); 468-470 are `tools/build-app.sh` (Task T3), which raises 467 too.

| code | name | condition | raised by | status |
|---|---|---|---|---|
| 443 | `E_FONT_SRC_READ` | The font source cannot be opened, is not a regular readable file (a directory), or fewer bytes were read than `file_size` reported | `tools/fontgen.kr` | live (host) |
| 444 | `E_FONT_OUT_WRITE` | A generated output file cannot be created, or a write was short | `tools/fontgen.kr` | live (host) |
| 445 | `E_FONT_DIRECTIVE` | An unknown keyword at the start of a line, or an unknown path command in a `stroke` | `tools/fontgen.kr` | live (host) |
| 446 | `E_FONT_OPERANDS` | A directive or path command with the wrong number of operands, or a malformed name or quoted string | `tools/fontgen.kr` | live (host) |
| 447 | `E_FONT_NUMBER` | A token that must be a number is not a decimal integer, is outside -4000..4000, names an undefined `@const`, or is a malformed `U+` codepoint | `tools/fontgen.kr` | live (host) |
| 448 | `E_FONT_HEADER` | A header line (`font`, `em`, `metrics`, `pen`) missing, repeated, or placed after the first record | `tools/fontgen.kr` | live (host) |
| 449 | `E_FONT_METRIC_ORDER` | `em` outside 256..2000, the metrics not strictly increasing or not in the fixed order, or `top - bottom` above 2 em | `tools/fontgen.kr` | live (host) |
| 450 | `E_FONT_PEN` | Pen diameter outside em/50..em/5, or a cap or join style other than `round` | `tools/fontgen.kr` | live (host) |
| 451 | `E_FONT_DUP` | A codepoint, part name or const defined twice | `tools/fontgen.kr` | live (host) |
| 452 | `E_FONT_UNDEF` | `use` or `=` names nothing defined (also under `--partial`), `=` names a part (an alias needs an advance), or `=` names an alias ("alias of an alias") | `tools/fontgen.kr` | live (host) |
| 453 | `E_FONT_CYCLE` | A component reference cycle, or `use` nesting deeper than 4 | `tools/fontgen.kr` | live (host) |
| 454 | `E_FONT_PATH` | A `stroke` that does not start with `M`, an `M` with no segment after it, a second `M`, or a `Z` that is not last | `tools/fontgen.kr` | live (host) |
| 455 | `E_FONT_BLOCK` | `stroke`, `dot` or `use` outside a record, a record not closed by `end` before the next record or the end of the file, or an `end` with no open record | `tools/fontgen.kr` | live (host) |
| 456 | `E_FONT_ADVANCE` | A glyph with no `adv`, `adv` of 0 or above 2 em, or `adv` on a part | `tools/fontgen.kr` | live (host) |
| 457 | `E_FONT_INK` | After components are resolved, some centreline or control point plus or minus the pen radius lies outside x 0..adv, y bottom..top | `tools/fontgen.kr` | live (host) |
| 458 | `E_FONT_MISSING` | A codepoint of the fixed coverage list has no glyph; the only check `--partial` waives | `tools/fontgen.kr` | live (host) |
| 459 | `E_FONT_EXTRA` | A glyph outside the coverage list; a component that is not itself a character must be a `part` | `tools/fontgen.kr` | live (host) |
| 460 | `E_FONT_RECORD` | A rasterised glyph does not fit its 12-byte record (the bitmap offset arm: bitmaps past 256 KiB) | `tools/fontgen.kr` | live (host) |
| 461 | `E_FONT_USAGE` | `fontgen`'s command line is malformed: wrong argument count, an unknown `--flag`, `--check` or `--refs` given an outdir, or `--refs` with `--partial` or `--poison` (exit 2) | `tools/fontgen.kr` | live (host) |
| 462 | `E_FONTSPEC_USAGE` | `fontspec` was not given exactly one argument, or was given a `--flag` (exit 2) | `tools/fontspec.kr` | live (host) |
| 463 | `E_FONTSPEC_PNG_WRITE` | A specimen PNG cannot be created (the output directory missing included), or a write is short (exit 1, the path is named); `tools/font-sheets.sh` raises it when it cannot create `build/font` | `tools/fontspec.kr`, `tools/font-sheets.sh` | live (host) |
| 464 | `E_SHEETS_USAGE` | `font-sheets.sh` was given an argument; it takes none (exit 2) | `tools/font-sheets.sh` | live (host) |
| 465 | `E_SHEETS_COVERAGE` | `docs/FONT.md` has no line that is exactly `coverage: partial` or `coverage: complete`, or has more than one | `tools/font-sheets.sh` | live (host) |
| 466 | `E_SHEETS_COMPILE` | krc refused `tools/fontgen.kr` or `tools/fontspec.kr`; krc's own diagnostics precede the line, which names the file | `tools/font-sheets.sh` | live (host) |
| 467 | `E_TOOL_NO_KRC` | `$KRC` (default `ci/.krc/kernrift/build/krc2`) is not an executable file (exit 1) | `tools/font-sheets.sh`, `tools/build-app.sh` | live (host) |
| 468 | `E_APP_USAGE` | `build-app.sh` was not given exactly two arguments, or its architecture is not `x86_64` or `arm64`, or its app name is not a bare name (an empty name, or one with a `/` or a leading `.`) (exit 2; the usage text follows the line) | `tools/build-app.sh` | live (host) |
| 469 | `E_APP_NO_SOURCE` | A file the build concatenates does not exist or is not a readable regular file: `apps/<name>.kr`, or one of the ten toolkit files (`std/ui.kr` ... `std/ui_trap_<x86|a64>.kr`); the detail names it (exit 1) | `tools/build-app.sh` | live (host) |
| 470 | `E_APP_COMPILE` | krc refused the concatenated app; krc's own diagnostics precede the line, which names `apps/<name>.kr` (exit 1) | `tools/build-app.sh` | live (host) |
| 473 | `E_TOOL_NO_MEMORY` | An SP1 desktop tool asked for memory and got none (`alloc` returned 0): the machine, or an address-space limit such as `ulimit -v`, is out of memory. One code for every desktop tool, whatever table failed (exit 1) | every SP1 desktop tool (`tools/*.kr`; declared in each) | live (host) |
| 475 | `E_TOOL_WRITE` | A desktop tool cannot create its output directory or write its work file (`tools/build-app.sh`: `build-app/` cannot be made, or the concatenated source cannot be written; exit 1, the path is named) | `tools/build-app.sh` | live (host) |

## Next free code: **476**

New conditions take 315, 316, … Add the row to the layer table where it reads best and
bump this number. Never renumber an existing code.

410–442 are held by D0 (branch `d0-netcon`); 443–470 by SP1's host tools (443–460 `fontgen` §6.2, 461 `fontgen` usage, 462–467 `fontspec` and `font-sheets.sh`, Plan A F2; 468–470 `build-app.sh`, Plan A T3); 471–472 are D0's (`E_PAT_READBACK`, `E_NIC_REGS`, on `d0-netcon`); 473 is `E_TOOL_NO_MEMORY`, shared by every SP1 desktop tool; 474 is held by D0 (`E_NIC_BUSMASTER_STUCK`, on `d0-netcon`); 475 is `E_TOOL_WRITE` (SP1, `tools/build-app.sh`). The pointer is past 475 because `tools/check_errors.py` requires it one past the highest row; D0's 471–472 and 474 are not free.

This pointer said **211** while 211 through 226 were all in use — it had gone stale across
the TLS work, and a registry whose one job is to stop two conditions sharing a number was
pointing at a number already taken. `test.sh` now checks the pointer against the table, so
the next reader gets a failing row instead of a collision. The gaps below 211 are not free
space: codes are allocated per layer, in blocks.

## Outstanding work implied by this table

This section tracks the **silent** rows. It had emptied out, opened again for 239, and
is empty once more: every row in the table above is `live`, `reserved` (122), or
`future`. The gate row that reads this section therefore passes over an EMPTY SET,
which is that check's documented limitation and not a reason to park a row here to
keep it busy.

Below, kept for history, in the original rough order of consequence — and note that no
`live` row is live in name only: each one has a site that actually sets it.

0. ~~**239** (`E_REC_CLOBBERED`) — the crash record's init detects a region holding
   something that is not a record and reinitialises it, but the code is never raised,
   because the event ring that would carry it does not exist yet.~~
   **DONE.** The event ring landed, and `rec_init` calls
   `rec_event(0, E_REC_CLOBBERED, 0)` on the clobbered branch — *after* the header is
   rebuilt, because the `memset` above it would otherwise erase the entry it just
   wrote. The constant is declared in `core/record.kr`, so `check_errors.py` now pins
   the number as well as the prose. What is still true, and is why this row was
   `silent` rather than `live` for one task: the status column is kept honest by hand,
   because nothing searches the tree for a raise site per row.
   **AND IT IS NOW OBSERVED.** For one further task `live` still rested on a deleted
   probe: nothing in the gate ever entered the clobbered branch, so the raise was
   argued from the source rather than seen. `test.sh`'s four-boot warm-reset capture
   types `rec clobber` — which invalidates the header and, alone among this
   subsystem's injection hooks, deliberately does not put it back, because the damage
   is what the next boot has to read — resets, and greps this event out of `rec tail`
   on the boot after.

1. ~~**20** (`E_FMT_ROOT_BLOCK`) — mkfs writes dirents over the superblock.~~
   **DONE.** `fs_mkfs` checks `blk_alloc`'s return before publishing the root's
   dirents. Its Meaning cell described the pre-fix corruption verbatim for a while
   after the fix landed; it now describes the guard, like every other row.
2. ~~**1 / 2** (`E_BD_RANGE`, `E_BD_NODEV`) — dropped writes and stale reads reported as
   success, which makes every layer above the block device unverifiable.~~
   **DONE.** `core/blockdev.kr` has reported both since the device-error-channel work;
   this table simply had not been flipped to say so.
3. ~~**46** (`E_INODE_RANGE`) — a corrupt dirent turns file data blocks into inode slots.~~
   **DONE.** `inode_in_range` guards `inode_read`/`inode_write`/`inode_free`.
4. ~~**66** (`E_DIRENT_UNHOOK`) — a freed inode left reachable through a live dirent.~~
   **DONE.** The four removal paths now drain → unhook → free, so a failed unhook
   aborts with 66 having freed nothing instead of stranding a freed inode.
5. ~~**121 / 122** (`E_FILE_MAX`, `E_WRITE_SHORT`) — `write`/`append` discard the byte
   count, so hitting the size cap or a full volume loses data with no message.~~
   **DONE (121).** The shell now compares `fs_write`'s return against the requested
   length and reports `ar_errno()` on a short count. **122 stays `reserved`, by
   design** — see its own row and rule 5's discussion of stamping vs. propagation.
6. ~~**84 / 85 / 83** (path truncations) — an operation silently retargets a different
   directory or file.~~ **DONE.** All three are hard errors; `touch` of an over-long
   name is refused rather than silently creating a different, shorter-named file.
7. ~~**61 / 123 / 125** — type confusion: directory data read or written as the wrong kind
   of structure.~~ **DONE.** `fs_lookup_i`, `fs_write`, and `fs_truncate_i` all guard
   their type before touching data.
8. ~~**140 / 144** — both rows read `live` while nothing in the tree ever set them: the
   nine usage lines and the `fstest` refusal printed bare text.~~ **DONE.** `sh_usage`
   raises 140 at all nine sites, and 144 — renamed and widened per rule 3 — is raised by
   `cmd_fstest` *and* `cmd_errtest`, whose identical refusal had no code at all.
   `test.sh` gates all three.

`errtest` (core/arfs.kr) is the permanent regression gate for the RAM-provokable subset of
this table; see its header comment for the exact skip list (fault-injection-only
conditions, plus a few skipped for cost rather than difficulty). The shell-only codes
are out of its reach by construction — it cannot see `cwd_inode`/`fs_ready` — so
`test.sh` gates those, and `errtest`'s header names which ones it covers and which
(**141**, **142**, **143**) still need a fault-injection hook in `kernel.kr`.
| 251 | `E_SH_SELFTEST_NOT_SCRATCH` | `fstest` or `errtest` was run while the live block backend is **not** the ramdisk. Between them they call `fs_mkfs` eighteen times, which on a virtio-blk device destroys the volume. **A different refusal from 144 and deliberately not folded into it**: 144 means "you are not in `/`" and is fixed by `cd /`, while this means "the volume under you is real" and is fixed by detaching the disk or not running a destructive self-test. The first version of this guard reused 144 and printed *self-test refused outside root* at an operator who was sitting in root — sending them to fix something that was not wrong. Refuses rather than prompting: nothing here can establish that the operator meant this particular disk | `fstest`, `errtest` | live |
| 252 | `E_BD_UFS_GPT` | The UFS backend could not establish where `userdata` is: LBA 1 is not a GPT header, the entry array would not read, or an entry passed the used test with `last < first` or `first == 0`. **One code for four conditions because the answer to all of them is identical — refuse to select the backend** — and the alternative is worse than a merged code: a GPT this build cannot parse must not be partially believed, and giving each condition its own number invites a caller to handle three of them and fall through on the fourth. `last < first` is called out in the source because it is the one that is not obviously fatal: the subtraction that derives the block count would wrap to an enormous value and unconfine the backend entirely, which is the single failure this layer exists to prevent, arriving through arithmetic rather than through a bad argument. Distinct from **253**, which means the table parsed fine and simply has no such partition | `bdufs_init` | live |
| 253 | `E_BD_UFS_NOPART` | The GPT parsed, and it contains no partition named `userdata`. **Not folded into 252**: 252 says this build cannot read the table, 253 says it read it and the table disagrees with what this build expects to find — a different fault with a different cause (a repartitioned handset, or a different device entirely) and a different remedy. The partition is located BY NAME rather than by the offset the scatter file gives, so this code is the one that fires on a handset that is not this one, in place of a compiled-in `0x1d2800000` silently addressing whatever occupies that offset there | `bdufs_init` | live |
| 254 | `E_BD_UFS_LOCKED` | A write, or a block-zero, reached the UFS backend while the read-only latch is engaged. **Checked BEFORE the range test, deliberately.** A locked backend that reported `E_BD_RANGE` for an out-of-range write would send an operator to fix an index that is not what stopped them, and they would fix it and be refused again. The latch is not a placeholder for a missing feature — `ufs.kr` could be taught WRITE(10) quickly — it is there because the read path's correctness is what establishes that the write path is aimed at the right blocks, and until reads are checked against something this tree did not produce, "the writes went where I meant" is an assumption. Distinct from **10** `E_BD_READONLY`, which is a property of a device; this is a policy this build imposes on a device that would accept the write | `bdufs_write`, `bdufs_zero` | live |
| 255 | `E_BD_UFS_BLKSZ` | The UFS logical block size READ FROM THE DEVICE is not `BLOCK_SIZE`. On this handset both are 4096, so the mapping from ArFS block to LBA is 1:1 with no translation — **which is a coincidence and is checked rather than assumed.** On a device reporting 512 the same 1:1 map would address one eighth of the partition and read back perfectly consistent data the whole time, since every block it touched would be a real block; nothing would look wrong until the volume was compared against another reader. That is the failure this code exists to make loud | `bdufs_init` | live |
| 256 | `E_UFS_WRITE_WINDOW` | A WRITE(10) named an LBA range outside the window the driver was given. **A SECOND, INDEPENDENT CONFINEMENT, and it exists precisely because the first one is good.** `boards/begonia/blockdev_ufs.kr` already cannot express an absolute LBA — its API takes a partition-relative index — so this code cannot be reached by a caller passing a bad index. It is reachable by *that layer computing a bad LBA from a good index*, and by any future caller reaching `ufs_write10` directly, which are the two failures a confinement built into one layer's API cannot see. The window starts **empty**, which refuses everything: a build that forgets to set it cannot write at all rather than writing anywhere. The bound is checked as `offset >= count` and `blocks > count - offset` rather than by computing an end LBA, because `lba + blocks` can wrap and a wrapped end compares as small — admitting exactly the enormous out-of-range write the check exists to stop | `ufs_write10` | live |
| 257 | `E_ARX_NO_RING3` | The arm64 EL0 gate could not be brought up: `a64_svc_install` failed to place the vector-8 stub, or `a64_el0_thunk` could not allocate its exit trampoline. **THE MEANING OF THIS CODE CHANGED WITHOUT THE CODE CHANGING, and the old entry stood for weeks.** It used to read "called on arm64, where there is no lower privilege level to drop into" and called the remedy "the isolation work, still queued" — accurate when written. arm64 has EL0 now, `arx_run_payload` reaches it through `ring3_run` on every launch, and this is no longer a statement about the architecture: it is a bring-up failure on a machine that does have the level. **Still a refusal with a code rather than a stub returning 0**, on the principle `core/blockdev_novirtio.kr` states: 0 from a launcher reads as *the program ran and exited successfully*, which is the most misleading answer available. Distinct from **260**, which is the MMU window failing — that one means EL0 exists and would not be isolated, and the board refuses to launch at all; this one means EL0 cannot be entered | `ring3_run`, `ring3_thunk` (arm64 only) | live |
| 258 | `E_BAT_NO_CONVERSION` | Every conversion in a battery burst failed: the PMIC would not accept an `AUXADC_RQST0` write, or never raised the result register's ready bit inside 80 ms. **The point of the code is that NO VOLTAGE IS PRINTED when it fires.** The old `bat` had the opposite reflex — it read the result register unconditionally and reported whatever was in it, which is how a sample the preloader took before the kernel existed was shown as the battery voltage for weeks, 221 mV low and frozen across a nineteen-fold change in load. A battery reading of 0 mV, or of a stale number, is not a smaller error than a refusal; it is a wrong answer that looks like a measurement. Distinct from **259**, which is the same symptom with the opposite remedy: this one says the hardware did not answer and the fix is on the handset, 259 says the hardware was never asked the right question and the fix is in the source | `bat` | live |
| 259 | `E_BAT_ENCODING` | `pwrap_adc_selftest` found the compiled-in AUXADC arithmetic wrong: a request bit, a result-register address, the millivolt scaling or the percentage curve does not match what this handset was measured against. **Checked in the shipped image and not only in the gate, deliberately.** `tests/fixtures/a64_pwrap_witness.kr` proves the arithmetic on a build machine, which is a claim about the source tree; this proves the same arithmetic is in the image that is running, which is a different claim and the one an operator reading a voltage actually depends on. It fires before any register is read, so a mis-scaled build refuses rather than reporting a confidently wrong voltage — the failure mode this whole path was rewritten to remove. Not folded into **258** for the reason given there | `bat` | live |
| 260 | `E_MMU_EL0_WINDOW` | `mmu_el0_window` refused to grant the program arena to EL0, so the board will not launch a program at all. **A REFUSAL, NEVER A DOWNGRADE, and that is the whole code.** `arx_run_payload` on arm64 erets to EL0 unconditionally — an earlier draft of this entry said it fell back to EL1 when no window was open, which was both a bug and briefly true: `a64_svc_install` owns the *lower-EL* vector, so an `svc #0` at EL1 takes the fault reporter instead, and the fallback ran programs into a halt rather than running them privileged. What the window decides is not the level but whether that level is ISOLATED, and on a handset with real storage mounted an unisolated launch would have no symptom whatsoever: the program works, the tests pass, and the only difference is that a stray write now reaches the kernel and the volume bitmap. So the board raises this and launches nothing. Six causes inside `mmu_el0_window` — misaligned at either end, outside the L2's range, a length that runs off it, a Device mapping, or a range containing the kernel's own text — share one code because the answer to all of them is identical and the remedy is a build change, not an operator action. Distinct from **257**, which is EL0 failing to come up at all | `beg_prog_init` | live |
| 261 | `E_PMIC_LDO_NO_ACK` | An MT6359 LDO was enabled and its monitor register still read zero afterwards. The enable bit records what was ASKED FOR; the monitor records what the analog block did, and only the second is evidence a rail came up. Raised for the connectivity supplies vcn33_1/vcn33_2, whose addresses are verified against this handset in pwrap.kr | `pwrap_ldo_enable` | live |
| 262 | `E_EXT4_NOT_EXT4` | The block at a partition's start does not carry 0xEF53 at superblock offset 56. Raised by `ext4_mount` before anything else is believed about the partition | `ext4_mount` | live |
| 263 | `E_EXT4_UNSUPPORTED` | An ext4 this reader will not read: a block size other than 4096, or an `incompat` bit outside FILETYPE\|EXTENTS. **Refused rather than attempted** — an unimplemented incompat feature is precisely the case where a reader returns plausible nonsense instead of failing | `ext4_mount`, `ext4_bmap` | live |
| 264 | `E_EXT4_READ` | A UFS read backing the ext4 reader failed. Distinct from 264's filesystem-level faults: the device did not deliver the block, so nothing is known about its contents | `ext4_read_block`, `ext4_mount` | live |
| 265 | `E_EXT4_CORRUPT` | The filesystem contradicts itself: a zero blocks-per-group or inodes-per-group, an inode number past `s_inodes_count`, an extent node without 0xF30A, or an extent index tree deeper than 8. The last is a **cycle guard** — a filesystem is untrusted input and a self-referencing index would otherwise hang the shell | `ext4_mount`, `ext4_read_inode`, `ext4_bmap` | live |
| 266 | `E_PMIC_VOSEL_REJECTED` | An MT6359 rail's VOSEL field did not read back as written. **A separate code from 261 because it fires before the rail is ever enabled, and the remedy is different**: 261 means the rail was asked for and the analog block did not answer, 266 means the *voltage* was not accepted and the enable has deliberately not happened yet. Without it, a VOSEL write the PMIC ignores is silent — the rail then comes up at whatever the bootloader left, which on this handset is 3.5 V where the vendor driver sets 2.8 V, and every other check in the path still passes. The readback is one extra transaction and is what makes `pwrap_ldo_set_vosel` a setting rather than a request | `pwrap_ldo_set_vosel` | live |
| 267 | `E_CONSYS_NO_ADIE` | The connectivity A-die did not identify itself: 0x180b1010 never read 0x600 across ten polls twenty milliseconds apart — the vendor sequence's own patience, not a number chosen here. **The register and the expected value both come from wmt_drv.ko**, which polls exactly this before downloading the firmware patch, so this is the vendor's check and not an invented one. Distinct from **268**: this fires *before* reset is released and means the analog die is not answering, where 268 means the digital subsystem did not come out of reset | `consys_adie_probe` | live |
| 268 | `E_CONSYS_NOT_READY` | CONSYS did not come out of reset: 0x18002600 never read 0x1D1E after the connectivity reset bit was cleared. **Not necessarily a fault in this tree's sequence, and the code is worded to keep that open.** Three steps of the vendor sequence are not register writes — the TCXO clock buffer, two Linux clock gates, and the firmware download — and this build performs none of them, so this code firing is the expected result until they are done. It is a code rather than a silent zero because the alternative is a driver that writes every register, reports success, and leaves the caller to discover from a dead radio that the subsystem was never up | `consys_ready_probe` | live |
| 269 | `E_SPM_BAD_DOMAIN` | An SPM power-domain switch named an offset outside the `PWR_CON` array at 0x300..0x3fc, or a misaligned one. **A refusal rather than a clamp**, because the registers on either side of that array are the SPM's own control and a write that lands there does not fail — it reconfigures the power manager of a running phone. The array bound is the only thing separating "power a block on" from "write somewhere in the SPM", and it is checked in both `spm_mtcmos_on` and `spm_mtcmos_off` rather than at the one call site, since the whole point of the sweep this exists for is that the offset comes from outside | `spm_mtcmos_on`, `spm_mtcmos_off` | live |
| 270 | `E_BTIF_TX_TIMEOUT` | BTIF's transmitter did not report itself empty inside ten milliseconds. **The number is deliberately not tuned**: an on-die link drains a byte in microseconds, so ten milliseconds does not mean "busy", it means the transmitter is not running — an unclocked block, or a power domain that went away underneath. A tighter bound would turn a real answer into a flaky one for no gain | `btif_putc` | live |
| 271 | `E_BTIF_FRAME_LONG` | An STP payload longer than 4095 bytes. The length field is **twelve bits split across two header bytes**, with the packet type in the top nibble of the first — so an over-long length does not truncate, it carries into the type nibble and the frame is delivered as a completely different kind of packet. That is a corruption the far end cannot detect, which is why this is a refusal and not a clamp | `stp_send` | live |
| 272 | `E_TCP_NO_CLIENT` | `tcp_accept` waited out its timeout with nobody connecting. **Distinct from 198 `E_TCP_NO_SYNACK`, which is its active-open mirror**: that one means this end sent a SYN and got no answer, and the remedy is on the far side or in the path; this means this end was listening and nothing arrived, and the remedy is usually that the client was never started or cannot reach us. Collapsing them would put "they did not answer" and "they never called" under one number, and those send an operator to different machines | `tcp_accept` | live |
| 273 | `E_STP_RX_SILENT` | `stp_recv` waited out its budget without a single byte arriving. **The first of four codes for reading one STP frame, and they are four rather than one because they send an operator to four different places.** This one means the chip is not answering at all: the command, the wake, or the power is wrong, and nothing about the framing has been tested yet | `stp_recv` | live |
| 274 | `E_STP_RX_PARTIAL` | A frame header arrived and the frame did not complete — a gap of 50 ms mid-frame, which on an on-die link is a lost byte and not a slow one. **Distinct from 273 because the chip demonstrably answered**: the remedy is the link or the mid-frame budget, not the command. `stp_rx_len_v()` reports how far it got, since "stopped after 3 bytes" and "stopped 2 bytes from the end" are different faults | `stp_recv` | live |
| 275 | `E_STP_RX_SYNC` | Sixty-four consecutive bytes with the top bit clear, so no frame header. **This is the code for the bug that made it worth writing a frame reader**: a previous read that stopped mid-frame leaves the remainder on the wire, and the next read then starts inside someone else's payload. Resyncing silently is how a desynced stream reads as a healthy one, so the skipped count is exposed even when a frame is eventually found | `stp_recv` | live |
| 276 | `E_STP_RX_CRC` | A frame arrived whole with a non-zero trailer that does not match CRC-16/ARC over its payload. **Only mode 1 can raise this**: mode 0, which is what the chip speaks before STP is configured, sends a zero trailer and carries no CRC, and a zero trailer is accepted rather than treated as a failed check. Separate from 274 because the bytes all arrived — this is corruption in transit, where 274 is bytes that never came | `stp_recv` | live |
| 277 | `E_WMT_CMD_LEN` | A command was submitted with a length past the end of the buffer holding it — the 256-byte WMT command buffer, or the 64-byte HCI one. **A caller error, and it is a code rather than a clamp because clamping would send a well-formed command of the wrong length**, which is precisely the failure this was added after. Four call sites passed a millisecond timeout in the length argument, so `stp_send` declared 800 or 1500 bytes in the STP header and transmitted the difference from whatever static follows the buffer. The byte-counting receive path reported a plausible answer regardless; only reading real frames exposed it, and only this check makes it loud. **One code across both buffers under rule 2**: the remedy is identical either way — correct the caller's length — and the offending command is named on the console line | `beg_wmt_step`, `hci_send_cmd` | live |
| 278 | `E_DHCP_NO_OFFER` | A DISCOVER went out, was retransmitted twice with the wait doubling each time, and no OFFER carrying its transaction id came back to any of the three. **The first of three DHCP codes, and they are three rather than one because they name three different machines.** This one says nothing on the segment is offering: either no server heard the broadcast — which on a WiFi link means the frame did not survive the carrier — or there is no server. Distinct from **279**, where a server demonstrably answered | `dhcp_acquire` | live |
| 279 | `E_DHCP_NO_ACK` | An OFFER arrived and was accepted with a REQUEST, and no ACK followed that REQUEST or either of its two retransmissions. **The address is NOT taken**: `dhcp_acquire` returns the stack to 0.0.0.0 rather than keeping the offered address, because an address a server floated and did not acknowledge is one it is still free to give to somebody else, and two machines holding one address is a worse outcome than none. The offered value is left readable through `dhcp_offered_ip()` for diagnosis and is deliberately not installed | `dhcp_acquire` | live |
| 280 | `E_DHCP_NAK` | The server answered the REQUEST with a DHCPNAK: it refused the address that it, or another server, had offered. Separate from **279** because the remedy is on the server — a lease table that disagrees with itself, or an address requested outside the pool — where 279 sends an operator to the link | `dhcp_acquire` | live |
| 281 | `E_DHCP_NO_MEMORY` | The 548-byte message buffer could not be allocated, so no DISCOVER was ever composed. A code rather than a silent zero for the reason every allocation failure here gets one: "no lease" and "never asked" look identical from outside and have nothing in common | `dhcp_acquire` | live |
| 282 | `E_MOD_NOT_MODULE` | A container without header flag bit 2 was offered to `insmod`. **The direction that matters.** A module is loaded into kernel memory at kernel privilege with the kernel's own service table in its first argument; a program is untrusted code from a user-writable filesystem, isolated by the page tables precisely because it is. Loading one as the other is not a degraded outcome, it is the removal of the whole boundary, so the check is a comparison of the container's claim against the caller's request and it happens before any allocation. Distinct from **283**, the harmless direction, which is refused anyway | `arx_load_image` via `mod_load` | live |
| 283 | `E_MOD_IS_MODULE` | A module container was offered to the program launcher. Harmless to the kernel -- the code would run unprivileged in the arena like any program -- and refused all the same, because a module entered that way reads the nine-slot PROGRAM services table as the module table it expects and calls whatever lies past the end. **This code is also what `arxtest` now expects where it used to expect 170**: bit 2 was an unknown flag bit before modules existed, and a row asserting "unknown bits are refused" through bit 2 stopped testing that the day the bit acquired a meaning. Both rows are kept, on bits 2 and 3 | `arx_load_image` via `run` | live |
| 284 | `E_MOD_NO_MODINFO` | The MODULE flag is set and there is no MODINFO table, so nothing says which kernel ABI the module was built against. A refusal rather than a default, for the reason the compiler refuses `--emit=arxmod` without `--mod-abi`: a module with no stated ABI loads against any kernel and is correct only by luck | `arx_load_image` | live |
| 285 | `E_MOD_MODINFO_RANGE` | A MODINFO table that does not describe itself consistently: an offset or size outside the file, a size too small to hold the 24-byte fixed part and a one-character name, a non-zero reserved field, or a second MODINFO table. **The second table is a refusal rather than last-wins** -- two tables declaring two ABIs is a file that does not know what it is, and choosing one would make the answer depend on table order. One code for all of them under rule 2: the remedy is identical, the producer is wrong | `arx_load_image` | live |
| 286 | `E_MOD_NAME` | The module's name is empty, or it does not terminate inside its own table. **The termination check is the load-bearing half.** Without it the kernel copies from a producer-controlled offset until it happens to find a zero, which for a truncated file is an over-read of the load buffer -- the same class of defect `range_ok`'s two lines exist to prevent, in the one field of MODINFO that is variable-length. An empty name is refused rather than replaced with a placeholder because `lsmod` and `rmmod` have no other handle on a module | `arx_load_image` | live |
| 287 | `E_MOD_NO_HEAP` | The embedder refused kernel memory for the module image. Distinct from **167** `E_ARX_NO_HEAP`, which is the ARENA refusing a program: these are different pools with different owners, and an operator told "no memory" needs to know which one. On x86_64 the budget is checked against `ar_heap_largest_free` before the call because `alloc` hlt-loops rather than returning; on begonia `alloc` (heap_core's free list since 2026-09-14) already refuses with 0 | `arx_load_image` via `arx_mod_alloc` | live |
| 288 | `E_MOD_ABI` | The module's MODINFO declares an ABI this kernel does not implement. **A refusal and never a negotiation.** A module built against a kernel whose service table has moved cannot be run carefully: it will call slot 7 believing it is something else, at kernel privilege, in the kernel's own address space. Raised before the module is entered, which is the only point at which refusing is still free | `mod_adopt` | live |
| 289 | `E_MOD_DUPLICATE` | A module of that name is already loaded. **The refusal leaves the live module completely alone** -- it is torn down neither before nor after -- because a collision is the caller's mistake and unloading a working module to make room for a rejected one would be far worse than the duplicate | `mod_adopt` | live |
| 290 | `E_MOD_TABLE_FULL` | All eight registry slots are in use. A fixed table rather than a list, because the registry's whole job is to be readable when something has gone wrong | `mod_reserve` | live |
| 291 | `E_MOD_INIT_REFUSED` | The module's own init returned 0. **The module's decision, reported as its own code**: the usual cause is the module checking the services table it was handed and declining the kernel, which is exactly what it should do. Its image is freed and any command it managed to register first is withdrawn -- an init that registers three commands and then refuses has left three live function pointers into memory about to go back to the allocator | `mod_adopt` | live |
| 292 | `E_MOD_DESC_RANGE` | The descriptor the module returned is not wholly inside its own image, declares a size below the 32-byte minimum, or has a non-zero `flags` or `reserved`. **Checked even though the module could corrupt the kernel directly** -- it is the kernel, and no check here changes that. The point is that the overwhelmingly likely cause is a MISTAKE, and a mistake that produces a named refusal is worth far more than one that produces a jump to a wild address | `mod_adopt` | live |
| 293 | `E_MOD_EXIT_RANGE` | The descriptor's exit function is outside the module's image. **0 is legitimate and means the module cannot be unloaded**; any other value is an address `rmmod` would later call, so it is checked once here rather than trusted at the point of no return | `mod_adopt` | live |
| 294 | `E_MOD_NOT_LOADED` | `rmmod` named a module that is not loaded -- or `mod_svc_register_command` was called from outside a module's init, where there is no owner to record. One code for both because both mean the same thing: the operation names a module that is not there. The registration case is why `mod_initializing` is `MOD_MAX` outside an init rather than 0, which would have made a stray registration belong to whichever module happened to hold slot 0 | `mod_unload`, `mod_svc_register_command` | live |
| 295 | `E_MOD_PERMANENT` | The module declared no exit function, so it is resident until the machine reboots. Reported at `insmod` time as well as at `rmmod`, because whether a module can ever be removed is a decision the operator should get to make before it is made rather than discover afterwards | `mod_unload` | live |
| 296 | `E_MOD_EXIT_REFUSED` | The module's exit returned non-zero: it declined to be unloaded. **Nothing is torn down.** A driver holding a device open, or an allocation it cannot give back, has a better claim on the answer than the shell does -- and unloading it anyway would free the code that owns them | `mod_unload` | live |
| 297 | `E_MOD_CMDS_FULL` | All sixteen module-command slots are in use | `mod_svc_register_command` | live |
| 298 | `E_MOD_CMD_DUPLICATE` | A command of that name is already registered, or the name is empty. **This does not protect the built-ins**, and the distinction matters: the shell consults its own table first and reaches the module table only after every built-in has been ruled out, so a module registering `rm` gets this code only if another module already took it -- and if none has, its `rm` is registered and simply never dispatched. Ordering is the policy; this code is only about collisions between modules | `mod_svc_register_command` | live |
| 299 | `E_PMIC_POWEROFF` | `poweroff` was asked for on the handset and the machine is still running. **The whole point of the code is that the old command could not fail** -- it printed "this handset cannot be powered off from software", dimmed the backlight, and returned, so "the PMIC refused" and "we never tried" were the same outcome. Now the PMIC is asked, through `RG_PWRHOLD` (bit 0 of `PPCCTL0`), and this fires only when the rails are still up afterwards. **It said RTC_BBPU until 2026-09-05 and that was the wrong register for this part** — Linux's `mt6323-poweroff.c` uses it for the older MT6323, MT6359 took the write, read back with `PWREN` clear, and the handset stayed on. `beg_power_off` distinguishes the two causes on the console rather than in the code, because one code with two sentences is more useful here than two codes: the PWRAP link not answering means nothing was written, and the link answering means the write was taken and not acted on | `beg_power_off` | live |
| 300 | `E_XTS_LEN` | A length that is not a non-zero multiple of 16 was handed to AES-XTS. **Refused rather than handled**, because a data unit whose length is not a multiple of the block needs ciphertext stealing and this does not implement it. A silently mishandled tail is the classic way a hand-written XTS ends up incompatible with every other implementation while round-tripping perfectly against itself -- which, for a volume format, is the worst available outcome: it looks right until something else has to read it. Every data unit in `blockdev_crypt.kr` is one 4096-byte block, so this is unreachable from that caller and exists for any future one | `xts_encrypt`, `xts_decrypt` | live |
| 301 | `E_XTS_INIT` | XTS was used with no key installed, or a key schedule could not be built. Distinct from 305: this is the cipher having no key at all, where 305 is a key that was offered and rejected | `xts_set_key`, `xts_encrypt`, `xts_decrypt` | live |
| 302 | `E_CRYPT_NOT_ENCRYPTED` | `crypt unlock` on a volume with no crypto header. A separate code from "wrong passphrase" on purpose: one means there is nothing here to unlock, the other means there is and you got it wrong, and telling an operator the second when the first is true sends them to hunt for a passphrase that never existed | `bdc_unlock` | live |
| 303 | `E_CRYPT_VERSION` | A crypto header this build does not understand. **Refused rather than attempted** -- a header format that has moved means the key derivation or the block mapping may have moved with it, and guessing produces a volume of noise that `fs_mount` then reports as "not an ArFS volume", which is true and points nowhere near the cause | `bdc_probe` | live |
| 304 | `E_CRYPT_LOCKED` | A read, write or zero reached the encryption layer with no key installed. **The read also zeroes the caller's buffer**, for the reason `bd_read_block` does: a refused read that leaves the previous block in place is how stale plaintext gets parsed as this one. Normally unreachable from the filesystem, because `crypt lock` removes the layer from the dispatcher as well as dropping the key -- this fires for a caller that reaches `bdc_read` directly, and the test does exactly that | `bdc_read`, `bdc_write`, `bdc_zero` | live |
| 305 | `E_CRYPT_PASSPHRASE` | The passphrase did not unwrap the volume key. **This is RFC 3394 doing its job, not a comparison this code performs**: the volume key is stored wrapped under a KEK derived from the passphrase, and the unwrap checks a known 64-bit integrity value. Without it a wrong passphrase would install a wrong key silently, every block would decrypt to noise, and `fs_mount` would report "not an ArFS volume" -- a true statement and a completely misleading diagnosis. The key material is wiped and the volume left locked before this returns | `bdc_unlock` | live |
| 306 | `E_CRYPT_TOO_SMALL` | `crypt format` on a device with no room for the header and at least one filesystem block | `bdc_format` | live |
| 307 | `E_CHAIN_NC_BAD` | A `nameConstraints` extension that does not parse, constrains nothing (an empty `SEQUENCE`, which RFC 5280 forbids), carries `minimum` or `maximum` (forbidden by the profile, and forbidden by DER anyway since `minimum` is a `DEFAULT`), or appears on a certificate that is **not a CA**. One code for all of them under rule 2: the remedy is identical and the producer is wrong. **The leaf case is not pedantry** — the extension only ever binds certificates *below* its holder, so a leaf carrying one constrains nothing at all, and accepting it would let a non-conforming certificate pass the critical-extension gate while its constraints were silently ignored | `chain_verify`, `x509_nc_verify` | live |
| 308 | `E_CHAIN_NC_UNSUP` | The constraints name a `GeneralName` type this build cannot evaluate — anything but `dNSName` and `iPAddress` — or a wildcard subordinate name meets an `excludedSubtrees`. **Refused rather than skipped, and the direction is the whole safety argument**: a constraint that cannot be evaluated is a limit somebody relied on, and treating it as absent converts "this sub-CA may only issue for example.com" into "this sub-CA may issue for anything". Distinct from **310**, which is a name that was evaluated and found outside: this one says the verifier declined to judge, and it is a limitation of this build rather than a fault in the certificate. The wildcard half is the same reasoning — `*.foo.com` can produce `bar.foo.com`, so a chain excluding `bar.foo.com` cannot be cleared by testing the wildcard's stripped form | `x509_nc_verify` | live |
| 309 | `E_CHAIN_NC_EXCL` | A subordinate certificate carries a name inside an `excludedSubtrees` of some CA above it. Distinct from **310** because the two send a reader to different places: this is an explicit ban the CA wrote down, that one is a name nobody allowed. Both are checked against **every** certificate below the constraining CA, not merely the one it signed — otherwise an unconstrained sub-CA one level down would launder the limit away | `x509_nc_verify` | live |
| 311 | `E_ARX_SIG_RANGE` | A SIGTAB (kind 7) that is not 96 bytes, does not lie inside the file, is not the LAST thing in it, or appears twice. **"Last" is a rule and not tidiness**: the signature covers `[0, sig_off)`, so bytes after it would be inside the container and outside the signature -- which is precisely the trick the rule refuses. A second table is refused rather than last-wins, for the reason a second MODINFO is: two signatures over two regions is a file whose authenticity depends on which one a verifier reads first | `arx_load_image` | live |
| 312 | `E_ARX_SIG_UNKNOWN` | The key id names no key this build trusts. **Deliberately not the same code as 313.** Collapsing them would report an unrecognised signer as a forgery and send whoever reads the log hunting an attacker instead of a missing key; the usual cause is a container signed with a key that was never installed, or with last year's. The key id is SHA-256 of the public key rather than an index, so it names the key itself and does not shift when a table is reordered | `arxsig_verify` via `arx_load_image` | live |
| 313 | `E_ARX_SIG_BAD` | A signature that is present and does not verify against a key this build does trust -- or a signed container offered to a build with no verifier installed. **Both are refusals rather than degradations.** A container with a signature that does not check out is tampering and there is no reading of that which ends in "load it anyway"; and a build that cannot check a signature must not report a signed file as verified, which is why the missing verifier lands here instead of being ignored | `arx_load_image` | live |
| 314 | `E_MOD_UNSIGNED` | A module with no signature, while enforcement is on. **Modules and programs differ here and the difference is privilege**: a module is entered at kernel privilege with the kernel's own service table in its first argument, out of a filesystem the operator can write, and the FNV-1a container checksum is invertible so anyone who can edit the file fixes it in the same pass. A program has the page tables and `svc_ptr_ok` behind it and may be unsigned. Raised in `mod_adopt` rather than in the caller because that is the first point at which the slot owns the image -- refusing earlier leaks the module's memory and leaves its pages read-only in the allocator's free list | `mod_adopt` | live |
| 310 | `E_CHAIN_NC_PERM` | A subordinate name is outside every `permittedSubtrees` entry **of its own type**. The per-type rule is RFC 5280's, not a shortcut: a constraint set with only `dNSName` entries does not restrict `iPAddress` names, and a name type with no entries at all is unconstrained. That is what makes it safe to skip an `rfc822Name` in a subordinate — every constraint set that survives **308** contains only types this build evaluates, so an unlisted type is provably unrestricted rather than merely unchecked | `x509_nc_verify` | live |
| 389 | `E_FS_JOURNAL_REPLAY` | A device READ failed while replaying the journal at mount. Distinct from **247** (a malformed superblock the build refuses on layout grounds): here the superblock is fine and the extent validated, but a block the recovery had to read came back an error. Mounting over a transaction that could not be inspected risks applying it half-way, so mount refuses. The volume may be intact; the DEVICE is what failed | `fs_mount` via `jfs_replay` | live |
| 390 | `E_BLK_FREE_JOURNAL` | A free of a block inside the journal tail region `[journal_start, total)`. Its own code, not **42** (`E_BLK_FREE_META`, "below data_start") because the journal sits ABOVE the data region and is reachable from no inode: a free of one is a bookkeeping bug of a different shape, and clearing its bit would hand the journal out as a file block. No-op class on an unjournalled volume, where `journal_blks` is 0 | `blk_free` | live |
| 391 | `E_FS_TXN_FULL` | A metadata journal transaction tried to stage more than `JFS_MAX_BLK` (16) block images. `fs_create` never approaches this (≤4 blocks), so it is a Stage-C concern: a single large op (a multi-block truncate or a huge write) must split into several committed transactions. It exists so `md_write`'s "staging full" answer carries a code rather than leaving a stale errno for the caller to misread as a device fault | `md_write` | live |
| 392 | `E_FS_JOURNAL_BUSY` | `jfs_commit` found the journal slot already holding an unreplayed committed record. This is unreachable in correct operation -- mount replays any pending record and every commit either fully applies or unmounts -- so it is a defensive refusal: the filesystem unmounts rather than write a second transaction over the first, and a remount replays the pending one | `jfs_commit` via `fs_txn_commit` | live |
