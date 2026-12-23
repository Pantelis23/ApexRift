#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Pin how begonia wires `run`, `/bin`, the working directory and `save` (phone-run plan).

WHY A SOURCE CHECKER. The pure pieces are proven under QEMU by tests/arm64_phrun.kr
(the /bin rule, the working-directory slots, cwd_rmdir, fsave, arx_load's 506). What
no desktop harness can run is the handset kernel that connects them --
boards/begonia/begonia.kr runs only on the phone. So the connection is pinned here,
as text, and each rule has a mutant in tools/mutate_phrun.sh (runner wiring()) that
must turn it red. Only the handset proves the behaviour (the plan's USER STOPs);
this proves the wiring did not drift. tools/check_phobs_wiring.py does the same
for phone-observe, and this file copies its scaffolding.

Rows, Task 3 (beg_run_blob split into stage + launch, no behaviour change; spec 5):
  R1  beg_run_blob is exactly stage, test, return beg_launch(entry, name)
  R1b beg_launch's body is exactly the reviewed launch (raw) (Task 3 review M1: the
      watchdog disable before the local run and the re-arm after it)
  R2  arx_run_payload( is called exactly 3 times on the board (beg_launch once,
      bat load twice), beg_run_remote( only from beg_launch, and a64_el0_run(
      exactly once (spin's deliberate direct entry; review M2)
  R10 beg_load_file calls beg_arena_claim (Task 6b: was beg_prog_init),
      svc_set_progname, svc_set_cmdline and arx_load in that order, exactly
  R11 beg_stage_blob ends in beg_load_file(FS_ROOT_INODE, BEG_PROG_NAME, name, args, "prog")  (raw)

Rows, Task 4 (the working directory on the phone; spec 7, 8, 9b, 9c):
Rows, Task 6d (the ten subcommand guards that hid their usage lines; spec 9c):
  R21 in the btif block and net's isnet block, each of btif raw/cmdc/cmd/wcmd/
      stp2 and net txserve/txsend/sink/arsh/resolve is guarded by exactly one
      beg_cmd_is(rest, "<sub>") (no cstr_starts_with(rest, "<sub> ")), and its body
      OPENS with the argument split and then the empty-argument usage test, ahead
      of any parse or state check; no `rest +` and no other read of rest  (raw)
  R21b no fixed command line on the board -- any beg_sh_exec("...") literal,
      wifi auto's steps and buffers, beg_rep_cmd, BEG_NETBOOT_CMD -- names btif
      or net with one of those ten words, so the guard rewrite cannot change
      what the boot WiFi join executes (spec 9c, review M7)
  R21c (6d review M1, M2) each btif byte command's parse loop takes every token
      through shp_hex_byte and refuses a non-byte with the command's usage line
      before the store (no cstr_parse_hex left in the body), refuses a token past
      the cap the same way after the loop and before btif_hw_init(), and the dead
      `if <count> == 0` usage block is gone  (raw, squashed)

Rows, Task 6c (every usage line through beg_sh_usage; spec 9c):
  R14 usage structure, in the board sources with comments blanked and strings
      kept: (a) no string literal starts with `usage:` outside beg_sh_usage (the
      helper adds the prefix); (b) no beg_sh_line / beg_usb_str literal outside
      beg_sh_help matches the bare-syntax shape ^[a-z0-9][a-z0-9-]*( [a-z0-9-]+)?
      ?[<[|] (how the unprefixed usage lines were found); (c) every
      beg_sh_usage form starts with a word the dispatcher matches as
      cstr_eq(p, "W"); (d) every beg_sh_usage call, by location, has exactly the
      form USAGE_FORMS declares there, in order (review M1: a wrong command's
      form or a reverted correction is red, as is any call added or removed)
  R22 bl's and bare cpufreq's lines after a SUCCESSFUL query are hints, not
      usage errors: two-space-indented beg_sh_line, never beg_sh_usage  (raw)

Rows, Task 6b (save, and every launch claims the arena; spec 9a, review C2):
  R16 beg_prog_init( is called only from beg_arena_claim (call sites, not the
      definition), and beg_arena_claim( only from beg_load_file and spin
  R17 beg_arena_claim calls beg_upload_invalidate() before beg_prog_init(), and
      beg_upload_invalidate is exactly beg_stl_clear(), fg_st[7] = 0,
      store64(beg_upload_base(), 0)
  R18 beg_stage_blob claims nothing: no beg_prog_init / beg_arena_claim, so its
      copy precedes the arena (the first-of-boot >2 MiB runup corruption)
  R19 save is exactly the reviewed handler: gate, usage, 418, the UFS latch (254),
      the 507 stop, fsv_save(base, path, beg_upload_base() + 8, len,
      fn_addr("beg_save_tick")), the partial-file report, the checked flush, then
      the bytes and the FNV-1a in hex and decimal; no fs_unlink; beg_save_tick
      pets the watchdog  (raw)
  R16b NO LAUNCH WITHOUT A CLAIM (Task 6b review M1): on the board arx_load( is
      called only by beg_load_file (which claims first) and arx_load_image( not at
      all, and beg_launch( only by beg_run_blob, beg_cmd_run and beg_sh_try_bin
  R23 beg_arena_claim's body is exactly: beg_upload_invalidate(); prog_init or
      return 0; arena_heap_reset(); svc_arena_forget(); a64_el0_thunk_forget();
      arx_forget_prot(); return 1

Rows, Task 5 (`run <path> [args]`; spec 5, 8, 11):
  R3  beg_cmd_run is exactly the reviewed body: gate, usage, the 507 stop, the
      split, beg_load_file on the file IN PLACE, the label, beg_launch -- so it
      never stages (no fs_unlink/fs_create/fs_write/BEG_PROG_NAME/beg_stage_blob/
      beg_upload_base)  (raw)
  R4  beg_cmd_run opens with beg_fs_gate("run"), and beg_fs_gate raises
      E_SH_NOT_MOUNTED and prints the code read back, exactly
  R12 run's liveness label is kernel memory: beg_launch gets BEG_RUN_LABEL
      (static u8[64]), filled by beg_run_label = shp_label(path, BEG_RUN_LABEL, 56),
      never svc_progname() or the line; and only LABEL_USERS name the buffer
      (Task 5 review M1)
  R13 beg_sh_help holds `  run <path> [args]  run an ARX program from the volume`
      and runon's line names run (raw; test.sh's help row is vacuous for `run`)

Rows, Task 6 (the /bin lookup; spec 6):
  R5  run resolves against the session's directory (beg_cwd_or_say); the /bin
      lookup against FS_ROOT_INODE only, never the directory
  R6  beg_sh_try_bin( is after the LAST `cstr_eq(p, "` in beg_sh_exec and right
      before `unknown: ` -- the PLACEMENT half of "built-ins win" (raw)
  R6b the other half: every word dispatched as cstr_eq(p, "W") in beg_sh_exec has
      an ARGUMENT-INDEPENDENT guard whose block ends in a return, so no form of a
      built-in (bare, or with a mistyped subcommand) can reach the /bin lookup
      (Task 6 review I1). One allowance: a guard that only sets a flag
      (FLAG_GUARDS) counts when the flag's own block ends in a return (raw)
  R7  beg_sh_try_bin is exactly the reviewed body: fs_ready first, shp_bin_path
      (no '/', no . or .., no .arx), the root, beg_load_file, the label, beg_launch

  R8  ls, cat, sum, rm, put, insmod and mkdir each open with beg_fs_gate("<cmd>"),
      take `uint64 base = beg_cwd_or_say("<cmd>")`, hand `base` to their ArFS call
      and name no FS_ROOT_INODE; cd moves its own session's slot; sub-checks
      put-no-copy (no u8[96] name copy, the path split in place) and pwd-buffer
      (every cwd_path( buffer is declared u8[CWD_PATH_MAX])  (raw, one sub-check per name)
  R8f put, rm, mkdir and rmdir each take bd_flush_fails_v() before their first
      write and end in a checked beg_sh_flush("<cmd>", f0) before any success line;
      beg_sh_flush is exact (Task 4 review M5)  (raw)
  R8b THE FIXED INTERNAL NAMES STAY AT THE ROOT: every FS_ROOT_INODE is in a
      function (or beg_sh_exec block) on the ROOT_SITES allow-list, with its count;
      beg_cwd_or_say( is called only by the CWD_CALLERS path commands, beg_cwd() only by
      beg_cwd_or_say, cwd_of( only by beg_cwd, and no cwd_peek/cwd_ino/cwd_gen on
      the board  (controller, Task 4 brief; review M1, M4)
  R9  beg_sess_enter sets beg_cwd_slot = sess, beg_sess_leave sets BEG_CWD_OTHER,
      and nothing else writes it (review I2),
      beg_cwd is cwd_of(beg_cwd_slot), and the machine's fixed command lists
      (beg_rep_cmd, BEG_NETBOOT_CMD, wifi auto's steps) hold no cd  (raw)
  R15 beg_sh_usage is sh_usage's four steps, exactly, the code printed from ar_errno()
  R20 rmdir goes through cwd_rmdir(beg_cwd_slot, path), never fs_rmdir, and names
      the session holding a directory exactly (review M2)  (raw)

Rules read the STRIPPED source (comments and string bodies blanked, offsets kept --
test.sh's strip()) unless marked raw, so a rule can never be satisfied by a comment
that names the call it wants.

THE ROW COUNT IS DECLARED. A rule that stops running is drift, not a pass: the
checker exits non-zero unless exactly EXPECT_ROWS rows reported. Later tasks of the
plan add rows and raise it.

Paths resolve relative to THIS FILE, not the caller.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXPECT_ROWS = 30


def strip(s):
    """Blank // comments and string bodies, keeping every offset."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == '/' and i + 1 < n and s[i + 1] == '/':
            j = s.find('\n', i)
            if j < 0:
                j = n
            out.append(' ' * (j - i))
            i = j
        elif c == '"':
            j = i + 1
            while j < n and s[j] != '"':
                if s[j] == '\\':
                    j += 1
                j += 1
            out.append('"' + ' ' * (j - i - 1) + '"')
            i = j + 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def strip_comments(s):
    """Blank // comments only, keeping string bodies and every offset (for raw rows
    that must read a string literal, without a comment ever counting)."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == '/' and i + 1 < n and s[i + 1] == '/':
            j = s.find('\n', i)
            if j < 0:
                j = n
            out.append(' ' * (j - i))
            i = j
        elif c == '"':
            j = i + 1
            while j < n and s[j] != '"':
                if s[j] == '\\':
                    j += 1
                j += 1
            out.append(s[i:j + 1])
            i = j + 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)


# Every board source: raw, stripped, comments-only stripped. A function is looked
# up across all of them, so a rule does not care which file of the board defines it.
SOURCES = []
for path in sorted(glob.glob(os.path.join(ROOT, "boards/begonia/*.kr"))):
    raw = open(path, encoding="utf-8").read()
    SOURCES.append((path, raw, strip(raw), strip_comments(raw)))


def fn(name, raw=False):
    """The body of `fn name(...)`, from its opening brace to the matching one.

    Braces are matched on the stripped text, so a brace inside a string or a
    comment cannot end the body early. raw=True returns the body with comments
    blanked but string literals kept. Returns None if the function is not defined
    exactly once across the board sources."""
    hits = []
    pat = re.compile(r"^fn %s\(" % re.escape(name), re.M)
    for path, src, bare, nocom in SOURCES:
        for m in pat.finditer(bare):
            hits.append((nocom, bare, m.start()))
    if len(hits) != 1:
        return None
    nocom, bare, at = hits[0]
    open_at = bare.find('{', at)
    if open_at < 0:
        return None
    depth, i = 0, open_at
    while i < len(bare):
        if bare[i] == '{':
            depth += 1
        elif bare[i] == '}':
            depth -= 1
            if depth == 0:
                return (nocom if raw else bare)[open_at:i + 1]
        i += 1
    return None


def squash(t):
    """Collapse every run of whitespace to one space, for exact-shape rules."""
    return re.sub(r"\s+", " ", t).strip() if t is not None else None


def block(word):
    """The body of the dispatcher block `if cstr_eq(p, "word") != 0 {`, with comments
    blanked and strings kept (raw), or None unless it occurs exactly once."""
    hits = []
    # Up to the first brace on the same line: `wifi auto`'s guard has an || clause.
    pat = re.compile(r'if cstr_eq\(p, "%s"\) != 0[^{\n]*\{' % re.escape(word))
    for path, src, bare, nocom in SOURCES:
        for m in pat.finditer(nocom):
            hits.append((nocom, bare, m.end() - 1))
    if len(hits) != 1:
        return None
    nocom, bare, open_at = hits[0]
    depth, i = 0, open_at
    while i < len(bare):
        if bare[i] == '{':
            depth += 1
        elif bare[i] == '}':
            depth -= 1
            if depth == 0:
                return nocom[open_at:i + 1]
        i += 1
    return None


def site_key(path, bare, nocom, at):
    """The key of the code at offset `at`: "<file>:<enclosing fn>", and inside
    beg_sh_exec also ":<dispatcher word>" of the nearest `    if cstr_eq(p, "w")`."""
    fns = [(m.start(), m.group(1)) for m in re.finditer(r"^fn (\w+)\(", bare, re.M)]
    name = "?"
    for st, n in fns:
        if st <= at:
            name = n
    key = "%s:%s" % (os.path.basename(path), name)
    if name == "beg_sh_exec":
        word = "?"
        for m in re.finditer(r'^    if cstr_eq\(p, "([^"]+)"\)', nocom, re.M):
            if m.start() <= at:
                word = m.group(1)
        key += ":" + word
    return key


def enclosing_fn(bare, at):
    """(start, end) of the body of the top-level fn holding offset `at`, or None."""
    best = None
    for m in re.finditer(r"^fn (\w+)\(", bare, re.M):
        if m.start() <= at:
            best = m.start()
    if best is None:
        return None
    open_at = bare.find('{', best)
    depth, i = 0, open_at
    while i < len(bare):
        if bare[i] == '{':
            depth += 1
        elif bare[i] == '}':
            depth -= 1
            if depth == 0:
                return (open_at, i + 1) if open_at <= at <= i else None
        i += 1
    return None


def count_all(pat):
    """Occurrences of regex `pat` across every stripped board source."""
    return sum(len(re.findall(pat, bare)) for _p, _s, bare, _n in SOURCES)


ROWS = []


def row(tag, label, ok, why=""):
    ROWS.append(tag)
    if ok:
        print("  PASS: %s %s" % (tag, label))
    else:
        print("  FAIL: %s %s%s" % (tag, label, (" -- " + why) if why else ""))
    return ok


# Spec 5, exactly (squashed, stripped: the string bodies are blank).
BEG_RUN_BLOB = ("{ uint64 entry = beg_stage_blob(blob, name, args, 0) "
                "if entry == 0 { return 0 } return beg_launch(entry, name) }")
# Spec 5's beg_load_file, exactly (squashed, raw: the error lines' text is part of
# "no behaviour change" -- the blob paths print `prog: ... load failed, error N`).
BEG_LOAD_FILE = (
    '{ if beg_arena_claim() == 0 { beg_sh_err("prog", "cannot launch programs, error", ar_errno()) return 0 } '
    'svc_set_progname(progname) svc_set_cmdline(args) uint64 entry = arx_load(base, path) '
    'if entry == 0 { beg_sh_err(cmd, "load failed, error", ar_errno()) return 0 } return entry }')
# beg_launch, exactly (squashed, raw: `running...` is output too). phone-observe's W2/W6/W14/W22 pin its
# flush, arms and disarms; nothing else pinned the watchdog policy: off for a local
# run (31 s is the hardware ceiling) and re-armed after it -- a lost re-arm leaves
# the phone with no watchdog after the first program (Task 3 review M1).
BEG_LAUNCH = (
    '{ beg_sh_line("running...") begonia_wdt_pet() beg_tx_flush_all() '
    'if beg_run_mpidr != 0 { uint64 rslot = beg_core_up(beg_run_mpidr) '
    'if rslot == 0 { arx_release() svc_handles_reset() return 0 } '
    'beg_run_arm(name) uint64 rt0 = a64_cntvct() '
    'uint64 rrc = beg_run_remote(rslot, entry, svc_table_ptr()) uint64 rt1 = a64_cntvct() '
    'beg_run_disarm() return beg_run_report(rrc, rt0, rt1) } '
    'begonia_wdt_disable() beg_run_arm(name) uint64 t0 = a64_cntvct() '
    'uint64 rc = arx_run_payload(entry, svc_table_ptr()) uint64 t1 = a64_cntvct() '
    'beg_run_disarm() begonia_wdt_arm(31) return beg_run_report(rc, t0, t1) }')
# Task 4. The usage helper: kernel.kr's sh_usage, step for step (spec 9c), on the
# board's own printers so the session sink and the capture apply.
BEG_SH_USAGE = (
    '{ ar_set_err(E_SH_USAGE) beg_usb_str("usage: ") beg_usb_str(form) beg_usb_str(" (E") '
    'beg_usb_dec(ar_errno()) beg_usb_str(")") beg_sh_nl() u8[16] ucmd_arr uint64 ucmd = ucmd_arr '
    'uint64 ui = 0 while ui < 15 { uint64 uc = load8(form + ui) if uc == 0 { break } '
    'if uc == 32 { break } store8(ucmd + ui, uc) ui = ui + 1 } store8(ucmd + ui, 0) '
    'jr_event(JR_ERR, ucmd, ar_errno(), form) }')
BEG_CWD = "{ return cwd_of(beg_cwd_slot) }"
# The stop's other half (re-review R-I1): beg_cwd_or_say returns 0 after the 507
# sentence. A `return 1` there would print "it is / now" and let every path
# command run from / -- R8's per-command stop cannot see it, because base is
# never 0 (stripped: the "" is blank either way).
BEG_CWD_OR_SAY = ('{ uint64 base = beg_cwd() if base != 0 { return base } '
                  'beg_sh_fail(cmd, "", ar_errno()) return 0 }')
# R8: (command, where its handler lives, its empty-argument test or None, the calls
# that must appear IN THIS ORDER after the gate, that test and the base's stop).
# Review I1: the stop is pinned EXACTLY -- `if base == 0 { return }` -- and `base`
# is assigned once, so no fall-back to "/" (a literal 1, an empty body, continuing)
# can pass. Review M3: the usage test comes BEFORE the base, so a bare command
# after a remount prints its usage and does not spend the one-time 507.
# Review M6: a failed resolve keeps ArFS's own code (beg_sh_fail).
OPEN_FAIL = 'beg_sh_fail("%s", "cannot open it", ar_errno())'
PATH_CMDS = (
    ("ls",     ("fn", "beg_sh_ls"),  None,
     ("uint64 dir = base", "fs_resolve(base, path)", OPEN_FAIL % "ls")),
    ("cat",    ("fn", "beg_sh_cat"), "if load8(path) == 0",
     ("fs_resolve(base, path)", OPEN_FAIL % "cat")),
    ("sum",    ("block", "sum"),     "if load8(rest) == 0",
     ("fs_resolve(base, rest)", OPEN_FAIL % "sum")),
    ("rm",     ("fn", "beg_sh_rm"),  "if load8(path) == 0",
     ("fs_resolve(base, path)", OPEN_FAIL % "rm", "fs_unlink(base, path)",
      'beg_sh_fail("rm", "could not delete it", ar_errno())')),
    ("put",    ("block", "put"),     "if load8(rest) == 0",
     ("fs_unlink(base, rest)", "fs_create(base, rest)")),
    ("insmod", ("block", "insmod"),  "if load8(rest) == 0",
     ("mod_load(base, rest)",)),
    ("mkdir",  ("fn", "beg_sh_mkdir"), "if load8(path) == 0",
     ("fs_mkdir(base, path)",)),
)
# R8f (review M5): the four commands that change the volume end in a CHECKED
# board-level flush: (command, handler, its first write, what must come after the
# flush or None when the flush is the last statement).
FLUSH_CMDS = (
    ("put",   ("block", "put"),        "fs_unlink(base, rest)",            'beg_sh_dec("wrote bytes", wrote)'),
    ("rm",    ("fn", "beg_sh_rm"),     "fs_unlink(base, path)",            'beg_sh_line("rm: deleted")'),
    ("mkdir", ("fn", "beg_sh_mkdir"),  "fs_mkdir(base, path)",             None),
    ("rmdir", ("fn", "beg_sh_rmdir"),  "cwd_rmdir(beg_cwd_slot, path)",    None),
    ("save",  ("fn", "beg_sh_save"),   "fsv_save(base, path,",             'beg_sh_dec("saved bytes", n)'),
)
BEG_SH_FLUSH = (
    '{ if bd_flush() == 0 { beg_sh_fail(cmd, "flush failed", ar_errno()) return 0 } '
    'if bd_flush_fails_v() != f0 { ar_set_err(E_BD_FLUSH) '
    'beg_sh_fail(cmd, "a flush inside the filesystem failed", ar_errno()) return 0 } return 1 }')
# R8b, AN ALLOW-LIST (review M4): every FS_ROOT_INODE left on the board, by the
# function that holds it (and, inside beg_sh_exec, by the dispatcher block), with
# how many. Each names one of the machine's own files -- the journal, net.cfg,
# arsh.key/auth, report.cfg, kstage's staged.img/arm, the good and bad slots, the
# bonding store, the blob staging -- or the smoke test's scratch directory. A site
# in a function not listed here, or a count that moved, is red: a path command
# that went back to the root, or a fixed name that started following a cd. A new
# fixed-name site is added HERE, by name, in the same commit.
ROOT_SITES = {
    "begonia.kr:beg_asrv_load_auth": 1, "begonia.kr:beg_asrv_load_key": 1,
    "begonia.kr:beg_asrv_poll": 1, "begonia.kr:beg_cmd_journal": 1,
    "begonia.kr:beg_fs_smoke": 4, "begonia.kr:beg_netboot_poll": 1,
    "begonia.kr:beg_rep_load": 1, "begonia.kr:beg_report_poll": 1,
    "begonia.kr:beg_sh_exec:arsh": 2, "begonia.kr:beg_sh_exec:arsh-keygen": 2,
    "begonia.kr:beg_sh_exec:good": 1, "begonia.kr:beg_sh_exec:report": 2,
    "begonia.kr:beg_sh_exec:wifi": 2, "begonia.kr:beg_stage_blob": 3,
    "begonia.kr:beg_stage_file": 2, "begonia.kr:beg_sh_try_bin": 2,
    "begonia.kr:kstage_arm": 2,
    "begonia.kr:kstage_autoboot": 1, "begonia.kr:kstage_disarm": 2,
    "begonia.kr:kstage_load": 1, "begonia.kr:kstage_read_into": 1,
    "begonia.kr:kstage_status": 2, "begonia.kr:kstage_write": 2,
    "begonia.kr:wifi_cfg_load": 1,
    "btpair.kr:bt_key_load": 1, "btpair.kr:bt_key_save": 2,
    "fallback.kr:fb_bad_add": 2, "fallback.kr:fb_bad_at": 1, "fallback.kr:fb_bad_count": 1,
    "fallback.kr:fb_good_read": 1, "fallback.kr:fb_good_verify": 1,
    "fallback.kr:fb_good_write": 2, "fallback.kr:fb_promote": 4, "fallback.kr:fb_try_good": 1,
}
CWD_CALLERS = 9
# The exact 508 naming (review M2): the slot cwd_rmdir names maps to the session
# that stands there -- slot numbers are BEG_SH_PANEL / BEG_SH_USB, and slot 2 is
# the ARSH slot (raw).
RMDIR_WHO = ('uint64 who = "the ARSH session" '
             'if cwd_rmdir_holder_v() == BEG_SH_PANEL { who = "the panel session" } '
             'if cwd_rmdir_holder_v() == BEG_SH_USB { who = "the cable session" }')
# Task 5: `run`, exactly (raw, squashed).
BEG_CMD_RUN = (
    '{ if beg_fs_gate("run") == 0 { return } '
    'if load8(args) == 0 { beg_sh_usage("run <path> [args]") return } '
    'uint64 base = beg_cwd_or_say("run") if base == 0 { return } '
    'uint64 progargs = cstr_split_word(args) '
    'uint64 entry = beg_load_file(base, args, args, progargs, "run") '
    'if entry == 0 { return } beg_run_label(args) beg_launch(entry, BEG_RUN_LABEL) }')
BEG_FS_GATE = (
    '{ if fs_ready != 0 { return 1 } ar_set_err(E_SH_NOT_MOUNTED) u8[64] lb uint64 lp = lb '
    'cstr_copy(lp, cmd, 64) cstr_append(lp, ": nothing is mounted, error", 64) '
    'beg_sh_err(cmd, lp, ar_errno()) return 0 }')
BEG_RUN_LABEL_FN = "{ shp_label(path, BEG_RUN_LABEL, 56) }"
# Who may name BEG_RUN_LABEL at all (Task 5 review M1): besides its declaration,
# only these functions, this many times. The timer interrupt reads the buffer up
# to a NUL, so a second writer with a bigger cap overruns u8[64], and a writer
# that runs while the clock is armed races the interrupt. A new launcher (Task 6's
# /bin lookup) is added HERE, by name.
LABEL_USERS = {"beg_run_label": 1, "beg_cmd_run": 1, "beg_sh_try_bin": 1}
# Task 6: the /bin lookup, exactly (raw, squashed).
BEG_SH_TRY_BIN = (
    '{ if fs_ready == 0 { return 0 } u8[320] pb if shp_bin_path(cmd, pb, 320) == 0 { return 0 } '
    'if fs_resolve(FS_ROOT_INODE, pb) == 0 { return 0 } '
    'uint64 entry = beg_load_file(FS_ROOT_INODE, pb, cmd, args, cmd) '
    'if entry != 0 { beg_run_label(cmd) beg_launch(entry, BEG_RUN_LABEL) } return 1 }')
# R6b's one allowance: words whose unconditional guard only sets a flag, and the
# flag's block is the command (`net` and `usbnet` share `if isnet != 0 { ... }`).
FLAG_GUARDS = {"net": "isnet", "usbnet": "isnet"}
BIN_HELP = 'beg_sh_line("  <word> [args]  runs /bin/<word> if no command has that name")'
# Task 6b (spec 9a), exactly.
BEG_ARENA_CLAIM = ("{ beg_upload_invalidate() if beg_prog_init() == 0 { return 0 } arena_heap_reset() "
                   "svc_arena_forget() a64_el0_thunk_forget() arx_forget_prot() return 1 }")
BEG_UPLOAD_INVALIDATE = "{ beg_stl_clear() fg_st[7] = 0 store64(beg_upload_base(), 0) }"
BEG_SAVE_TICK = "{ begonia_wdt_pet() return 0 }"
BEG_SH_SAVE = (
    '{ if beg_fs_gate("save") == 0 { return } if load8(path) == 0 { beg_sh_usage("save <path>") return } '
    'uint64 len = beg_upload_len() if len == 0 { ar_set_err(E_UPLOAD_EMPTY) '
    'beg_sh_err("save", "save: nothing uploaded (a program run since clears it), error", ar_errno()) return } '
    'if bd_backend() == BD_BACKEND_UFS { if bdufs_writable() == 0 { ar_set_err(E_BD_UFS_LOCKED) '
    'beg_sh_err("save", "save: the volume is read-only (ufs mount rw), error", ar_errno()) return } } '
    'uint64 base = beg_cwd_or_say("save") if base == 0 { return } uint64 f0 = bd_flush_fails_v() '
    'uint64 n = fsv_save(base, path, beg_upload_base() + 8, len, fn_addr("beg_save_tick")) '
    'if n == 0 { uint64 code = ar_errno() if code == E_EXISTS { beg_sh_fail("save", "exists -- rm it first", code) } '
    'else { beg_sh_fail("save", "failed", code) } if fsv_left_partial_v() != 0 { '
    'beg_usb_str(" a partial file remains: rm ") beg_usb_str(path) beg_sh_nl() } return } '   # squashed: one space
    'if beg_sh_flush("save", f0) == 0 { return } uint64 h = beg_fnv1a(beg_upload_base() + 8, len) '
    'beg_sh_dec("saved bytes", n) beg_sh_hex("fnv1a", h) beg_sh_dec("fnv1a (as sum)", h) }')
SAVE_HELP = 'beg_sh_line("  save <path>   write the uploaded file to the volume (never overwrites)")'
# Task 6c: 57 audited sites (55 helper calls, 2 hints) + run, save, mkdir, rmdir
# and Task 6's arsh/report catch-alls = 61 helper calls (spec 9c); Task 6d's
# ten first-statement empty-argument tests (btif raw/cmdc/cmd/wcmd/stp2, net
# txserve/txsend/sink/arsh; resolve's test already stood) = 70; its review: the
# five dead `if <count> == 0` btif blocks gone (-5), each btif byte command's
# non-byte refusal in the loop (+5) and past-the-cap refusal after it (+5) = 75.
# EVERY CALL'S EXACT FORM, BY WHERE IT IS (Task 6c review M1): "<file>:<function>"
# or "<file>:beg_sh_exec:<dispatcher word>", the forms in source order. A form
# that starts with a real command but is the WRONG one (mdi printing md's), or a
# corrected form reverted, is red; so is a call added, removed or moved. A new
# usage line is added HERE in the same commit.
USAGE_FORMS = {
    'begonia.kr:beg_cmd_run': ['run <path> [args]'],
    'begonia.kr:beg_sh_save': ['save <path>'],
    'begonia.kr:beg_sh_mkdir': ['mkdir <path>'],
    'begonia.kr:beg_sh_rmdir': ['rmdir <path>'],
    'begonia.kr:beg_sh_rm': ['rm <path>'],
    'begonia.kr:beg_sh_cat': ['cat <path>'],
    'begonia.kr:beg_cmd_journal': ['journal [n]'],
    'begonia.kr:beg_cmd_health': ['health [hold]'],
    'begonia.kr:beg_sh_exec:mt6360': ['mt6360 <bus 0-9>|status|reg <hex>|watch [n]|show|dump <hex start> [count]|adc', 'mt6360 reg <hex>'],
    'begonia.kr:beg_sh_exec:insmod': ['insmod <file.arxm>'],
    'begonia.kr:beg_sh_exec:rmmod': ['rmmod <name>'],
    'begonia.kr:beg_sh_exec:arsh': ['arsh allow <64-hex client public key>', 'arsh allow <64-hex client public key>'],
    'begonia.kr:beg_sh_exec:report': ['report save <ip> <port> <host-key-hex>', 'report save <ip> <port> <host-key-hex>|now'],
    'begonia.kr:beg_sh_exec:wifi': ['wifi save <ssid> <passphrase>'],
    'begonia.kr:beg_sh_exec:put': ['put <path> [text]'],
    'begonia.kr:beg_sh_exec:sum': ['sum <path>'],
    'begonia.kr:beg_sh_exec:vendor': ['vendor mount|ls <path>|stat <path>|head <path>|sum <path>|dump <path> [off] [len]'],
    'begonia.kr:beg_sh_exec:btif': ['btif raw <hex byte>...', 'btif raw <hex byte>...', 'btif raw <hex byte>...', 'btif cmdc <hex byte>...', 'btif cmdc <hex byte>...', 'btif cmdc <hex byte>...', 'btif cmd <hex byte>...', 'btif cmd <hex byte>...', 'btif cmd <hex byte>...', 'btif wcmd <hex byte>...', 'btif wcmd <hex byte>...', 'btif wcmd <hex byte>...', 'btif stp2 <hex byte>...', 'btif stp2 <hex byte>...', 'btif stp2 <hex byte>...', 'btif conn <12 hex digits>', 'btif spp <12 hex digits: the peer address> [channel] [text]', 'btif rebond <12 hex digits: the peer address>', 'btif l2app <12 hex digits: the peer address> [hex psm] [text]', 'btif pair <hex handle> <12 hex digits: the peer address>'],
    'begonia.kr:beg_sh_exec:net': ['net txserve <port> <bytes>', 'net txserve <port> <bytes>', 'net txsend <a.b.c.d> <port> <bytes>', 'net txsend <a.b.c.d> <port> <bytes>', 'net sink <a.b.c.d> <port> </path>', 'net sink <a.b.c.d> <port> </path>', 'net arsh <ip> <port> <host-key-hex> <command>', 'net arsh <ip> <port> <host-key-hex> <command>', 'net arsh <ip> <port> <host-key-hex> <command>', 'net arsh <ip> <port> <host-key-hex> <command>', 'net arsh <ip> <port> <host-key-hex> <command>', 'net arsh <ip> <port> <host-key-hex> <command>', 'net resolve <name>'],
    'begonia.kr:beg_sh_exec:dtreg': ['dtreg <node substring>'],
    'begonia.kr:beg_sh_exec:upload': ['upload <hex length>'],
    'begonia.kr:beg_sh_exec:netload': ['netload <ip> [port] [path]'],
    'begonia.kr:beg_sh_exec:badlst': ['badlst add <hex fnv>', 'badlst [add <hex fnv>]'],
    'begonia.kr:beg_sh_exec:hlrecplant': ['hlrecplant <hex stamp>'],
    'begonia.kr:beg_sh_exec:i2cping': ['i2cping <hex-addr>'],
    'begonia.kr:beg_sh_exec:mdi': ['mdi <hex-addr> [count]'],
    'begonia.kr:beg_sh_exec:md': ['md <hex-addr> [count]'],
    'begonia.kr:beg_sh_exec:mw': ['mw <hex-addr> <hex-val>', 'mw <hex-addr> <hex-val>'],
    'begonia.kr:beg_sh_exec:rail': ['rail <vcn18|vcn33_1|vcn33_2> [on|off]'],
    'begonia.kr:beg_sh_exec:pmic': ['pmic <hex-addr>'],
    'begonia.kr:beg_sh_exec:pmicdump': ['pmicdump <hex-lo> [hex-hi]'],
    'begonia.kr:beg_sh_exec:fsck': ['fsck [fix]'],
    'begonia.kr:beg_sh_exec:ufs': ['ufs peek <lba>'],
    'begonia.kr:beg_sh_exec:mscan': ['mscan <hex-base> [words]'],
    'begonia.kr:beg_sh_exec:cpufreq': ['cpufreq <mhz> [big] [volt]'],
    'begonia.kr:beg_sh_exec:govern': ['govern [on|off]'],
    'begonia.kr:beg_sh_exec:vproc': ['vproc set <big|little> <uv>', 'vproc set <big|little> <uv>', 'vproc [opp]|set <big|little> <uv>'],
    'begonia.kr:beg_sh_exec:smpsha': ['smpsha <rounds> [mpidr...]'],
}
USAGE_CALLS = sum(len(v) for v in USAGE_FORMS.values())
BARE_SYNTAX = re.compile(r"^[a-z0-9][a-z0-9-]*( [a-z0-9-]+)? ?[<\[|]")
STRLIT = re.compile(r'"((?:[^"\\]|\\.)*)"')
HINTS = ('beg_sh_line("  set it: bl <0-100>")', 'beg_sh_line("  set it: cpufreq <mhz> [big] [volt]")')
# Task 6d: (container, subcommand, argument variable, split expression, form, hint)
SUB_GUARDS = (
    ("btif", "raw",  "rp", "cstr_split_word(rest)", "btif raw <hex byte>...",  "  1 to 24 bytes"),
    ("btif", "cmdc", "qp", "cstr_split_word(rest)", "btif cmdc <hex byte>...", "  1 to 24 bytes"),
    ("btif", "cmd",  "cp", "cstr_split_word(rest)", "btif cmd <hex byte>...",  "  1 to 24 bytes"),
    ("btif", "wcmd", "wp", "cstr_split_word(rest)", "btif wcmd <hex byte>...", "  1 to 64 bytes"),
    ("btif", "stp2", "sp", "cstr_split_word(rest)", "btif stp2 <hex byte>...", "  1 to 64 bytes"),
    ("net", "txserve", "sa", "cstr_skip_spaces(cstr_split_word(rest))", "net txserve <port> <bytes>", None),
    ("net", "txsend",  "ta", "cstr_skip_spaces(cstr_split_word(rest))", "net txsend <a.b.c.d> <port> <bytes>", None),
    ("net", "sink",    "ka", "cstr_skip_spaces(cstr_split_word(rest))", "net sink <a.b.c.d> <port> </path>", None),
    ("net", "arsh",    "aargs", "cstr_skip_spaces(cstr_split_word(rest))", "net arsh <ip> <port> <host-key-hex> <command>", None),
    ("net", "resolve", "rn", "cstr_skip_spaces(cstr_split_word(rest))", "net resolve <name>", None),
)
GUARD_WORDS = set(g[1] for g in SUB_GUARDS)
# Task 6d review M2: btif's byte commands -- (sub, token pointer, count, cap).
BTIF_BYTES = (("raw", "rp", "rn", 24), ("cmdc", "qp", "qn", 24), ("cmd", "cp", "cn", 24),
              ("wcmd", "wp", "wn", 64), ("stp2", "sp", "sn", 64))
RUN_HELP = 'beg_sh_line("  run <path> [args]  run an ARX program from the volume")'
RUNON_HELP = 'beg_sh_line("  runon [mpidr] run krc/kr/runup/run on that core (600 = an A76); 0 = this one")'
BEG_STAGE_TAIL = 'return beg_load_file(FS_ROOT_INODE, BEG_PROG_NAME, name, args, "prog") }'


def main():
    ok = True

    # ---- Task 3: the split (spec 5) ------------------------------------------

    # R1. beg_run_blob is the stage, the test and the launch, and nothing else: a
    # launch that grows a second path here is a launch phone-observe's rows (which
    # now read beg_launch) no longer see.
    b = squash(fn("beg_run_blob"))
    ok &= row("R1", "beg_run_blob is exactly stage, test, return beg_launch(entry, name)",
              b == BEG_RUN_BLOB,
              "beg_run_blob not found" if b is None else "beg_run_blob is not exactly %s" % BEG_RUN_BLOB)

    # R1b (review M1). The launch itself, exactly: in particular the watchdog is
    # disabled before the local run and re-armed (31 s) after it, in that order.
    b = squash(fn("beg_launch", raw=True))
    ok &= row("R1b", "beg_launch is exactly the reviewed launch (watchdog off for the local run, re-armed after)",
              b == BEG_LAUNCH,
              "beg_launch not found" if b is None else "beg_launch is not exactly %s" % BEG_LAUNCH)

    # R2. ONE launch path. arx_run_payload( is the local entry, beg_run_remote( the
    # runon one; every launch that is not `bat load`'s measurement loop must go
    # through beg_launch, so F1, F2, the arena peak and the watchdog policy apply.
    # Two launchers stay outside it by design: bat load (a measurement loop with
    # its own arx_run_payload pair) and spin, which enters a64_el0_run directly
    # with no container (a preemption probe that cannot exit). Both are COUNTED,
    # so a third launcher by either route is red (review M2).
    why = []
    total = count_all(r"\barx_run_payload\(")
    bl = fn("beg_launch")
    if bl is None:
        why.append("beg_launch not found")
    else:
        if len(re.findall(r"\barx_run_payload\(", bl)) != 1:
            why.append("beg_launch calls arx_run_payload( %d times, not 1"
                       % len(re.findall(r"\barx_run_payload\(", bl)))
        rem_in = len(re.findall(r"\bbeg_run_remote\(", bl))
        rem_all = count_all(r"(?<!fn )\bbeg_run_remote\(")
        if rem_in != 1 or rem_all != 1:
            why.append("beg_run_remote( is called %d times on the board, %d of them in beg_launch "
                       "(want 1 and 1)" % (rem_all, rem_in))
    if total != 3:
        why.append("arx_run_payload( occurs %d times on the board, not 3" % total)
    el0 = count_all(r"(?<!fn )\ba64_el0_run\(")
    if el0 != 1:
        why.append("a64_el0_run( is called %d times on the board, not 1 (spin)" % el0)
    ok &= row("R2", "arx_run_payload( 3 times (beg_launch once, bat load twice), beg_run_remote( only from beg_launch, a64_el0_run( once (spin)",
              not why, "; ".join(why))

    # R10. The shared load keeps the blob paths' order: prog_init, the program
    # name, the command line, then the loader (spec 5: prog_init -> copy -> argv ->
    # arx_load, the copy being beg_stage_blob's). Exact as well, so the error
    # lines and their text cannot drift either.
    b = squash(fn("beg_load_file", raw=True))
    why = ""
    if b is None:
        why = "beg_load_file not found"
    else:
        at = [b.find(s) for s in ("beg_arena_claim(", "svc_set_progname(", "svc_set_cmdline(", "arx_load(")]
        if min(at) < 0 or at != sorted(at):
            why = "not in the order beg_arena_claim, svc_set_progname, svc_set_cmdline, arx_load"
        elif b != BEG_LOAD_FILE:
            why = "beg_load_file is not exactly %s" % BEG_LOAD_FILE
    ok &= row("R10", "beg_load_file: beg_arena_claim, svc_set_progname, svc_set_cmdline, arx_load, exactly",
              not why, why)

    # R11 (raw). The blob paths load their staged copy from the root under the
    # name "prog", as before the split.
    b = squash(fn("beg_stage_blob", raw=True))
    ok &= row("R11", "beg_stage_blob ends in beg_load_file(FS_ROOT_INODE, BEG_PROG_NAME, name, args, \"prog\")",
              b is not None and b.endswith(BEG_STAGE_TAIL),
              "beg_stage_blob not found" if b is None else "beg_stage_blob does not end in %s" % BEG_STAGE_TAIL)

    # ---- Task 5: run <path> [args] (spec 5, 8, 11) -------------------------------

    # R3. run loads the file WHERE IT IS: exact, so nothing stages, the stop is the
    # stop, and the launch is the shared one.
    b = squash(fn("beg_cmd_run", raw=True))
    why = []
    if b != BEG_CMD_RUN:
        why.append("beg_cmd_run not found" if b is None else "beg_cmd_run is not exactly %s" % BEG_CMD_RUN)
    else:
        for bad in ("fs_unlink(", "fs_create(", "fs_write(", "BEG_PROG_NAME", "beg_stage_blob(", "beg_upload_base("):
            if bad in b:
                why.append("names %s" % bad)
    if 'if cstr_eq(p, "run") != 0 { beg_cmd_run(rest) return 0 }' not in squash(strip_comments(
            "".join(src for _p, src, _b, _n in SOURCES))):
        why.append("the dispatcher does not route run to beg_cmd_run(rest)")
    ok &= row("R3", "beg_cmd_run loads the file in place and launches through beg_launch, exactly", not why, "; ".join(why))

    # R4. The mount gate first, and the gate raises 141.
    b = squash(fn("beg_cmd_run"))
    why = []
    if b is None or not b.startswith("{ if beg_fs_gate("):
        why.append("beg_cmd_run does not open with beg_fs_gate")
    elif not (b.find("beg_fs_gate(") < b.find("beg_cwd_or_say(") < b.find("beg_load_file(")):
        why.append("beg_fs_gate is not before beg_cwd_or_say and beg_load_file")
    g = squash(fn("beg_fs_gate", raw=True))
    if g != BEG_FS_GATE:
        why.append("beg_fs_gate is not exactly %s" % BEG_FS_GATE)
    ok &= row("R4", "run opens with beg_fs_gate, and beg_fs_gate raises E_SH_NOT_MOUNTED", not why, "; ".join(why))

    # R12. The label the timer interrupt reads is kernel memory, NUL-terminated.
    why = []
    b = squash(fn("beg_cmd_run"))
    if b is None or "beg_launch(entry, BEG_RUN_LABEL)" not in b or "svc_progname(" in b:
        why.append("beg_cmd_run does not pass BEG_RUN_LABEL to beg_launch")
    if squash(fn("beg_run_label")) != BEG_RUN_LABEL_FN:
        why.append("beg_run_label is not exactly %s" % BEG_RUN_LABEL_FN)
    decl = [m for p_, s_, b_, n_ in SOURCES for m in re.findall(r"^static u8\[(\w+)\] BEG_RUN_LABEL\b", b_, re.M)]
    if decl != ["64"]:
        why.append("BEG_RUN_LABEL is not declared once as static u8[64] (found %s)" % decl)
    users = {}
    for path, src, bare, nocom in SOURCES:
        for m in re.finditer(r"\bBEG_RUN_LABEL\b", bare):
            if re.match(r"static u8\[", bare[bare.rfind("\n", 0, m.start()) + 1:m.start()]):
                continue
            k = site_key(path, bare, nocom, m.start()).split(":")[1]
            users[k] = users.get(k, 0) + 1
    if users != LABEL_USERS:
        why.append("BEG_RUN_LABEL is named by %s; only %s may" % (users, LABEL_USERS))
    ok &= row("R12", "run's liveness label is a kernel copy of the basename (BEG_RUN_LABEL)", not why, "; ".join(why))

    # R13 (raw). test.sh's help row is vacuous for `run`: the word already appears
    # in other lines (runon, runup, spin), so a deleted line stays green there.
    h = fn("beg_sh_help", raw=True) or ""     # NOT squashed: the spacing is the text
    why = []
    for line in (RUN_HELP, RUNON_HELP, SAVE_HELP):
        if line not in h:
            why.append("beg_sh_help has no %s" % line)
    ok &= row("R13", "beg_sh_help holds run's and save's lines, and runon names run", not why, "; ".join(why))

    # ---- Task 6d: the ten subcommand guards (spec 9c) --------------------------

    def body_from(raw_text, bare_text, at):
        o = bare_text.find("{", at)
        d, j = 0, o
        while j < len(bare_text):
            if bare_text[j] == "{":
                d += 1
            elif bare_text[j] == "}":
                d -= 1
                if d == 0:
                    return raw_text[o:j + 1], bare_text[o:j + 1]
            j += 1
        return None, None

    # R21. Each guard matches the bare subcommand, and its body tests for an empty
    # argument before anything else can answer instead.
    why = []
    e_raw, e_bare = fn("beg_sh_exec", raw=True), fn("beg_sh_exec")
    containers = {}
    if e_raw is not None:
        m = re.search(r'if cstr_eq\(p, "btif"\) != 0 \{', e_raw)
        if m:
            containers["btif"] = body_from(e_raw, e_bare, m.start())
        m = re.search(r"if isnet != 0 \{", e_raw)
        if m:
            containers["net"] = body_from(e_raw, e_bare, m.start())
    for cont, sub, var, split, form, hint in SUB_GUARDS:
        craw, cbare = containers.get(cont, (None, None))
        if craw is None:
            why.append("%s: its block not found" % cont)
            continue
        if ('cstr_starts_with(rest, "%s ")' % sub) in craw:
            why.append("%s %s: still guarded by cstr_starts_with(rest, \"%s \")" % (cont, sub, sub))
        gs = [m for m in re.finditer(r'if beg_cmd_is\(rest, "%s"\) != 0 \{' % re.escape(sub), craw)]
        if len(gs) != 1:
            why.append("%s %s: %d beg_cmd_is(rest, \"%s\") guards, not 1" % (cont, sub, len(gs), sub))
            continue
        braw, bbare = body_from(craw, cbare, gs[0].start())
        sq = squash(braw)
        head = '{ uint64 %s = %s if load8(%s) == 0 { beg_sh_usage("%s") ' % (var, split, var, form)
        if hint:
            head += 'beg_sh_line("%s") ' % re.sub(r"\s+", " ", hint)   # squash() would strip the leading blanks
        head += "return 0 }"
        if not sq.startswith(head):
            why.append("%s %s: the body does not open with `%s`" % (cont, sub, head))
        if re.search(r"\brest\s*\+", bbare):
            why.append("%s %s: computes an argument as rest + n" % (cont, sub))
        if len(re.findall(r"\brest\b", bbare)) != 1:
            why.append("%s %s: reads rest %d times; only the split may" % (cont, sub, len(re.findall(r"\brest\b", bbare))))
    ok &= row("R21", "the ten subcommand guards match the bare word, and each body opens with its empty-argument usage test",
              not why, "; ".join(why))

    # R21b. The machine's own command lines never use one of the ten words, so
    # rewriting their guards cannot change what wifi auto (the boot join), the
    # report or the netboot poll execute.
    why = []
    lits = []
    for path, src, bare, nocom in SOURCES:
        for m in re.finditer(r'\bbeg_sh_exec\(\s*"((?:[^"\\]|\\.)*)"', nocom):
            lits.append(("beg_sh_exec", m.group(1)))
    for name, body in (("wifi auto", block("wifi auto")), ("beg_rep_cmd", fn("beg_rep_cmd", raw=True)),
                       ("BEG_NETBOOT_CMD", fn("BEG_NETBOOT_CMD", raw=True))):
        if body is None:
            why.append("%s not found" % name)
            continue
        for m in STRLIT.finditer(body):
            lits.append((name, m.group(1)))
    for where_, lit in lits:
        w = lit.split()
        if len(w) >= 2 and w[0] in ("btif", "net") and w[1] in GUARD_WORDS:
            why.append("%s runs %r" % (where_, lit))
    ok &= row("R21b", "no fixed command line on the board uses one of the ten guard words", not why, "; ".join(why))

    # R21c. btif's byte parsers refuse what is not exactly a byte, and too many.
    why = []
    craw, cbare = containers.get("btif", (None, None))
    for sub, v, n, cap in BTIF_BYTES:
        if craw is None:
            why.append("btif: its block not found")
            break
        gs = list(re.finditer(r'if beg_cmd_is\(rest, "%s"\) != 0 \{' % re.escape(sub), craw))
        if len(gs) != 1:
            why.append("btif %s: guard not found once" % sub)
            continue
        braw, bbare = body_from(craw, cbare, gs[0].start())
        sq = squash(braw)
        use = 'beg_sh_usage("btif %s <hex byte>...") beg_sh_line(" 1 to %d bytes") return 0' % (sub, cap)
        loop = ('while %s < %d { %s = cstr_skip_spaces(%s) if load8(%s) == 0 { break } uint64 %s = cstr_split_word(%s) '
                'uint64 %sb = shp_hex_byte(%s) if %sb > 255 { %s } store8(WMT_CMD + %s, %sb) %s = %s + 1 %s = %s } '
                'if load8(%s) != 0 { %s } btif_hw_init()') % (
                n, cap, v, v, v, "%s", v, n, v, n, use, n, n, n, n, v, "%s", v, use)
        nxt = re.search(r"uint64 (\w+) = cstr_split_word\(%s\)" % v, sq[sq.find("while"):] if "while" in sq else "")
        if nxt is None:
            why.append("btif %s: no split inside the loop" % sub)
            continue
        want = loop % (nxt.group(1), nxt.group(1))
        if sq.count(want) != 1:
            why.append("btif %s: the loop is not `%s`" % (sub, want))
        if "cstr_parse_hex" in bbare:
            why.append("btif %s: still parses with cstr_parse_hex" % sub)
        if sq.count("store8(WMT_CMD") != 1:
            why.append("btif %s: %d stores into WMT_CMD, not 1" % (sub, sq.count("store8(WMT_CMD")))
        if re.search(r"if %s == 0 \{" % n, sq):
            why.append("btif %s: the dead `if %s == 0` block is back" % (sub, n))
    ok &= row("R21c", "btif's byte commands refuse a non-byte token and a token past the cap, before anything is sent",
              not why, "; ".join(why))

    # ---- Task 6c: usage lines (spec 9c) ----------------------------------------

    # R14. Every usage error goes through the helper, in the right shape.
    why = []
    help_span = usage_span = None
    for path, src, bare, nocom in SOURCES:
        for fname in ("beg_sh_help", "beg_sh_usage"):
            mm = re.search(r"^fn %s\(" % fname, bare, re.M)
            if mm:
                o = bare.find("{", mm.start())
                d, j = 0, o
                while j < len(bare):
                    if bare[j] == "{":
                        d += 1
                    elif bare[j] == "}":
                        d -= 1
                        if d == 0:
                            break
                    j += 1
                if fname == "beg_sh_help":
                    help_span = (path, mm.start(), j)
                else:
                    usage_span = (path, mm.start(), j)
    def inside(span, path, at):
        return span is not None and span[0] == path and span[1] <= at <= span[2]
    words = set()
    for path, src, bare, nocom in SOURCES:
        words |= set(re.findall(r'cstr_eq\(p, "([^" ]+)[" ]', nocom))
    ncalls = 0
    found = {}
    for path, src, bare, nocom in SOURCES:
        for m in STRLIT.finditer(nocom):
            if m.group(1).startswith("usage:") and not inside(usage_span, path, m.start()):
                why.append("(a) a usage: literal at %s:%d" % (os.path.basename(path), nocom.count("\n", 0, m.start()) + 1))
        for m in re.finditer(r'\b(beg_sh_line|beg_usb_str)\(\s*"((?:[^"\\]|\\.)*)"', nocom):
            if inside(help_span, path, m.start()) or inside(usage_span, path, m.start()):
                continue
            if BARE_SYNTAX.match(m.group(2)):
                why.append("(b) a bare syntax line %r at %s:%d" % (m.group(2), os.path.basename(path), nocom.count("\n", 0, m.start()) + 1))
        for m in re.finditer(r'(?<!fn )\bbeg_sh_usage\(\s*"((?:[^"\\]|\\.)*)"', nocom):
            ncalls += 1
            w = m.group(1).split(" ")[0]
            if w not in words:
                why.append("(c) the form %r does not start with a dispatched word" % m.group(1))
            found.setdefault(site_key(path, bare, nocom, m.start()), []).append(m.group(1))
    total = count_all(r"(?<!fn )\bbeg_sh_usage\(")
    if total != ncalls:
        why.append("(c) %d beg_sh_usage( calls, %d of them with a literal form" % (total, ncalls))
    if total != USAGE_CALLS:
        why.append("(d) beg_sh_usage( is called %d times, the declared count is %d" % (total, USAGE_CALLS))
    for k in sorted(set(found) | set(USAGE_FORMS)):
        if found.get(k, []) != USAGE_FORMS.get(k, []):
            why.append("(d) at %s the forms are %s, USAGE_FORMS says %s" % (k, found.get(k, []), USAGE_FORMS.get(k, [])))
    ok &= row("R14", "every usage line goes through beg_sh_usage, in shape, with the declared count", not why, "; ".join(why))

    # R22 (raw). A hint after a successful query raises nothing.
    why = []
    raw = "".join(nocom for _p, _s, _b, nocom in SOURCES)
    for h in HINTS:
        if raw.count(h) != 1:
            why.append("%s occurs %d times, not once" % (h, raw.count(h)))
    if re.search(r'beg_sh_usage\("(bl|cpufreq)\b[^"]*"\)', raw) and raw.count('beg_sh_usage("cpufreq <mhz> [big] [volt]")') != 1:
        why.append("bl or bare cpufreq raises a usage error")
    if re.search(r'beg_sh_usage\("bl\b', raw):
        why.append("bl's hint is a usage error")
    ok &= row("R22", "bl's and bare cpufreq's hints are indented lines, not usage errors", not why, "; ".join(why))

    # ---- Task 6b: every launch claims the arena; save (spec 9a) -----------------

    # R16. One way into the arena: beg_arena_claim, from the two launch prologues.
    why = []
    callers = {}
    for path, src, bare, nocom in SOURCES:
        for m in re.finditer(r"(?<!fn )\bbeg_prog_init\(", bare):
            k = site_key(path, bare, nocom, m.start())
            callers[k] = callers.get(k, 0) + 1
    if callers != {"begonia.kr:beg_arena_claim": 1}:
        why.append("beg_prog_init( is called from %s; only beg_arena_claim may" % callers)
    callers = {}
    for path, src, bare, nocom in SOURCES:
        for m in re.finditer(r"(?<!fn )\bbeg_arena_claim\(", bare):
            k = site_key(path, bare, nocom, m.start())
            callers[k] = callers.get(k, 0) + 1
    if callers != {"begonia.kr:beg_load_file": 1, "begonia.kr:beg_sh_exec:spin": 1}:
        why.append("beg_arena_claim( is called from %s; want beg_load_file and spin, once each" % callers)
    ok &= row("R16", "beg_prog_init only through beg_arena_claim, which beg_load_file and spin call", not why, "; ".join(why))

    # R16b. Every way to load a program goes through beg_load_file (which claims),
    # and every launch is one of the three reviewed launchers. A new launcher doing
    # arx_load + beg_launch itself would run over an unclaimed arena.
    why = []
    for callee, want in (("arx_load", {"begonia.kr:beg_load_file": 1}),
                         ("arx_load_image", {}),
                         ("beg_launch", {"begonia.kr:beg_run_blob": 1, "begonia.kr:beg_cmd_run": 1,
                                         "begonia.kr:beg_sh_try_bin": 1})):
        got = {}
        for path, src, bare, nocom in SOURCES:
            for m in re.finditer(r"(?<!fn )\b%s\(" % callee, bare):
                k = site_key(path, bare, nocom, m.start())
                got[k] = got.get(k, 0) + 1
        if got != want:
            why.append("%s( is called from %s; want %s" % (callee, got, want))
    ok &= row("R16b", "only beg_load_file loads and only the three launchers launch", not why, "; ".join(why))

    # R17. Direction 1 first: the upload is invalidated before the arena is touched.
    why = []
    c = squash(fn("beg_arena_claim")) or ""
    if not (0 <= c.find("beg_upload_invalidate()") < c.find("beg_prog_init()")):
        why.append("beg_arena_claim does not call beg_upload_invalidate() before beg_prog_init()")
    if squash(fn("beg_upload_invalidate")) != BEG_UPLOAD_INVALIDATE:
        why.append("beg_upload_invalidate is not exactly %s" % BEG_UPLOAD_INVALIDATE)
    ok &= row("R17", "the claim invalidates the upload (record, length, length word) before the arena", not why, "; ".join(why))

    # R18. The blob's copy precedes the arena.
    b = fn("beg_stage_blob")
    ok &= row("R18", "beg_stage_blob claims nothing (its copy precedes the arena)",
              b is not None and "beg_prog_init(" not in b and "beg_arena_claim(" not in b,
              "beg_stage_blob not found" if b is None else "beg_stage_blob calls beg_prog_init or beg_arena_claim")

    # R19 (raw). save, exactly.
    why = []
    b = squash(fn("beg_sh_save", raw=True))
    if b != BEG_SH_SAVE:
        why.append("beg_sh_save not found" if b is None else "beg_sh_save is not exactly %s" % BEG_SH_SAVE)
    elif "fs_unlink(" in b:
        why.append("save calls fs_unlink")
    if squash(fn("beg_save_tick")) != BEG_SAVE_TICK:
        why.append("beg_save_tick is not exactly %s" % BEG_SAVE_TICK)
    if 'if cstr_eq(p, "save") != 0 { beg_sh_save(rest) return 0 }' not in squash(strip_comments(
            "".join(src for _p, src, _b, _n in SOURCES))):
        why.append("the dispatcher does not route save to beg_sh_save(rest)")
    ok &= row("R19", "save: gate, usage, 418, latch, 507, fsv_save, checked flush, both checksums; never unlinks", not why, "; ".join(why))

    # R23. The claim, exactly: both directions, unconditional.
    c = squash(fn("beg_arena_claim"))
    ok &= row("R23", "beg_arena_claim is exactly invalidate, prog_init, the four resets, return 1",
              c == BEG_ARENA_CLAIM,
              "beg_arena_claim not found" if c is None else "beg_arena_claim is not exactly %s" % BEG_ARENA_CLAIM)

    # ---- Task 6: the /bin lookup (spec 6) ---------------------------------------

    # R5. Two bases, on purpose: `run x` is relative to where the session stands,
    # a bare word is always /bin/<word> from the root (x86_64's kernel.kr:3504).
    why = []
    r = squash(fn("beg_cmd_run")) or ""
    if "beg_load_file(base, args, args, progargs," not in r or "uint64 base = beg_cwd_or_say(" not in r:
        why.append("run does not load against the session's directory")
    t = squash(fn("beg_sh_try_bin")) or ""
    if "fs_resolve(FS_ROOT_INODE, pb)" not in t or "beg_load_file(FS_ROOT_INODE, pb," not in t:
        why.append("the /bin lookup does not resolve and load from FS_ROOT_INODE")
    if re.search(r"beg_cwd|cwd_of\(|beg_cwd_slot", t):
        why.append("the /bin lookup reads the working directory")
    ok &= row("R5", "run resolves against the session's directory; the /bin lookup against the root", not why, "; ".join(why))

    # R6 (raw). Built-ins always win: the fallback is the last thing before unknown.
    why = []
    e = fn("beg_sh_exec", raw=True)
    if e is None:
        why.append("beg_sh_exec not found")
    else:
        last_eq = e.rfind('cstr_eq(p, "')
        tb = e.find("beg_sh_try_bin(")
        un = e.find('beg_usb_str("unknown: ")')
        if e.count("beg_sh_try_bin(") != 1:
            why.append("beg_sh_try_bin( is called %d times in beg_sh_exec" % e.count("beg_sh_try_bin("))
        elif not (0 <= last_eq < tb < un):
            why.append("beg_sh_try_bin( is not after the last cstr_eq(p, \"...\") and before unknown:")
        elif squash(e[tb:un]) != "beg_sh_try_bin(p, rest) != 0 { return 0 }":
            why.append("the call between the fallback and unknown: is not exactly `beg_sh_try_bin(p, rest) != 0 { return 0 }`")
    if count_all(r"(?<!fn )\bbeg_sh_try_bin\(") != 1:
        why.append("beg_sh_try_bin( is called outside beg_sh_exec's fallback")
    ok &= row("R6", "the /bin lookup comes after every built-in, right before unknown:", not why, "; ".join(why))

    # R6b (raw). Every built-in word wins in EVERY form: one guard per word whose
    # condition does not depend on the arguments (the word alone, or the word OR'd
    # with other alternatives at the top level) and whose block ends in a return.
    # Without it a word with only subcommand guards (`report save`, `arsh allow`)
    # falls through to the /bin lookup when bare or mistyped.
    why = []
    e = fn("beg_sh_exec", raw=True)
    eb = fn("beg_sh_exec")
    def top_or_terms(cond):
        terms, depth, cur = [], 0, ""
        i = 0
        while i < len(cond):
            c = cond[i]
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            if depth == 0 and cond.startswith("||", i):
                terms.append(cur.strip())
                cur = ""
                i += 2
                continue
            cur += c
            i += 1
        terms.append(cur.strip())
        return terms

    def block_body(at):
        o = eb.find("{", at)
        depth, j = 0, o
        while j < len(eb):
            if eb[j] == "{":
                depth += 1
            elif eb[j] == "}":
                depth -= 1
                if depth == 0:
                    return squash(eb[o:j + 1])
            j += 1
        return ""

    if e is None:
        why.append("beg_sh_exec not found")
    else:
        words = sorted(set(re.findall(r'cstr_eq\(p, "([^" ]+)"\)', e)))
        for w in words:
            good = False
            for m in re.finditer(r'if (cstr_eq\(p, "%s"\) != 0[^{\n]*)\{' % re.escape(w), e):
                terms = top_or_terms(m.group(1).strip())
                if ('cstr_eq(p, "%s") != 0' % w) not in terms:
                    continue
                body = block_body(m.start())
                if re.search(r"\breturn\b[^{};]*\}$", body):
                    good = True
                    break
                flag = FLAG_GUARDS.get(w)
                if flag and body == "{ %s = 1 }" % flag:
                    fm = re.search(r"if %s != 0 \{" % re.escape(flag), e)
                    if fm and re.search(r"\breturn\b[^{};]*\}$", block_body(fm.start())):
                        good = True
                        break
            if not good:
                why.append(w)
        if why:
            why = ["no argument-independent returning guard for: %s" % " ".join(why)]
    ok &= row("R6b", "every built-in word has an argument-independent guard that returns", not why, "; ".join(why))

    # R7. The lookup itself, exactly; and its help line (raw, unsquashed).
    why = []
    t = squash(fn("beg_sh_try_bin", raw=True))
    if t != BEG_SH_TRY_BIN:
        why.append("beg_sh_try_bin not found" if t is None else "beg_sh_try_bin is not exactly %s" % BEG_SH_TRY_BIN)
    if BIN_HELP not in (fn("beg_sh_help", raw=True) or ""):
        why.append("beg_sh_help has no %s" % BIN_HELP)
    ok &= row("R7", "beg_sh_try_bin checks fs_ready, builds the path with shp_bin_path, and runs it like run", not why, "; ".join(why))

    # ---- Task 4: the working directory (spec 7, 8) ------------------------------

    # R8. Every path command resolves against ITS session's directory, after the
    # mount gate, and a 0 base (507: the directory's volume changed) stops it. One
    # sub-check per command, reported by name.
    why = []
    for cmd, (kind, where), usage, calls in PATH_CMDS:
        b = fn(where, raw=True) if kind == "fn" else block(where)
        if b is None:
            why.append("%s: handler %s not found" % (cmd, where))
            continue
        sq = squash(b)
        gate = 'if beg_fs_gate("%s") == 0 {' % cmd
        stop = 'uint64 base = beg_cwd_or_say("%s") if base == 0 { return%s }' % (cmd, "" if kind == "fn" else " 0")
        want = [gate] + ([usage] if usage else []) + [stop] + list(calls)
        at = [sq.find(x) for x in want]
        if min(at) < 0:
            why.append("%s: missing %s" % (cmd, [x for x, a in zip(want, at) if a < 0]))
        elif at != sorted(at):
            why.append("%s: not in the order %s" % (cmd, " / ".join(want)))
        nbase = len(re.findall(r"\bbase\s*=(?!=)", strip(b)))
        if nbase != 1:
            why.append("%s: base is assigned %d times (a fall-back after the stop?)" % (cmd, nbase))
        if re.search(r"\bFS_ROOT_INODE\b", b):
            why.append("%s: names FS_ROOT_INODE" % cmd)
    if squash(fn("beg_cwd_or_say")) != BEG_CWD_OR_SAY:
        why.append("beg_cwd_or_say is not exactly %s" % BEG_CWD_OR_SAY)
    b = fn("beg_sh_cd", raw=True)
    sq = squash(b)
    if b is None or not (0 <= sq.find('if beg_fs_gate("cd") == 0 {') < sq.find("cwd_cd(beg_cwd_slot, path)")):
        why.append("cd: not beg_fs_gate(\"cd\") then cwd_cd(beg_cwd_slot, path)")
    elif re.search(r"\bFS_ROOT_INODE\b", b):
        why.append("cd: names FS_ROOT_INODE")
    # put-no-copy (spec 8, review I2): the path is split off in place and handed to
    # ArFS whole, so its own 84/85 refuse an over-long one; a u8[96] copy cut it at
    # 95 bytes and made the tail into the file's content.
    b = block("put")
    if b is None or re.search(r"u8\[96\]", b) or "uint64 body = cstr_split_word(rest)" not in squash(b):
        why.append("put-no-copy: put copies its name into a buffer, or does not split with cstr_split_word(rest)")
    # pwd-buffer (N-2): cwd_path takes no capacity, so each call site's buffer must
    # be the declared size, never a literal.
    sites = 0
    for path, src, bare, nocom in SOURCES:
        for m in re.finditer(r"(?<!fn )\bcwd_path\(\s*[^,]+,\s*(\w+)\s*\)", bare):
            sites += 1
            arg = m.group(1)
            # SCOPED TO THE CALL'S OWN FUNCTION (review M7): a declaration with the
            # same name in some other function says nothing about this buffer.
            span = enclosing_fn(bare, m.start())
            head = bare[span[0]:m.start()] if span else ""
            dm = list(re.finditer(r"u8\[(\w+)\]\s+(\w+)", head))
            # the array the argument names, directly or through `uint64 x = arr`
            names = {arg}
            for am in re.finditer(r"uint64\s+%s\s*=\s*(\w+)" % re.escape(arg), head):
                names.add(am.group(1))
            decl = [d for d in dm if d.group(2) in names]
            if not decl or decl[-1].group(1) != "CWD_PATH_MAX":
                why.append("pwd-buffer: cwd_path(..., %s) is not handed a u8[CWD_PATH_MAX]" % arg)
    if sites == 0:
        why.append("pwd-buffer: no cwd_path( call on the board")
    ok &= row("R8", "ls/cat/sum/rm/put/insmod/mkdir/cd resolve against the session's directory; put-no-copy; pwd-buffer",
              not why, "; ".join(why))

    # R8f (review M5). Every command that changes the volume reports a failed flush
    # -- its own or one ArFS made and discarded during the command -- before it
    # reports success.
    why = []
    for cmd, (kind, where), first, after in FLUSH_CMDS:
        b = fn(where, raw=True) if kind == "fn" else block(where)
        if b is None:
            why.append("%s: handler %s not found" % (cmd, where))
            continue
        sq = squash(b)
        call = 'beg_sh_flush("%s", f0)' % cmd
        want = ["uint64 f0 = bd_flush_fails_v()", first, call] + ([after] if after else [])
        at = [sq.find(x) for x in want]
        if min(at) < 0:
            why.append("%s: missing %s" % (cmd, [x for x, a in zip(want, at) if a < 0]))
        elif at != sorted(at):
            why.append("%s: not in the order %s" % (cmd, " / ".join(want)))
        elif after and ("if %s == 0 { return" % call) not in sq:
            why.append("%s: the flush's result is not checked before the success line" % cmd)
        if re.search(r"(?<![\w])bd_flush\(", strip(b)):
            why.append("%s: calls bd_flush( directly (unchecked)" % cmd)
        # Re-review R-M1: f0 is taken ONCE, before the write; a re-read after it
        # would hide a flush ArFS failed and discarded during the write.
        nf0 = len(re.findall(r"\bf0\s*=(?!=)", strip(b)))
        if nf0 != 1:
            why.append("%s: f0 is assigned %d times, not once" % (cmd, nf0))
    b = squash(fn("beg_sh_flush", raw=True))
    if b != BEG_SH_FLUSH:
        why.append("beg_sh_flush is not exactly %s" % BEG_SH_FLUSH)
    ok &= row("R8f", "put, rm, mkdir and rmdir end in a checked flush that also reports ArFS's discarded ones",
              not why, "; ".join(why))

    # R8b. The other side of R8: the machine's own files do NOT follow a cd.
    why = []
    seen = {}
    for path, src, bare, nocom in SOURCES:
        for m in re.finditer(r"\bFS_ROOT_INODE\b", bare):
            k = site_key(path, bare, nocom, m.start())
            seen[k] = seen.get(k, 0) + 1
    for k in sorted(set(seen) | set(ROOT_SITES)):
        if seen.get(k, 0) != ROOT_SITES.get(k, 0):
            why.append("FS_ROOT_INODE in %s: %d, the allow-list says %d" % (k, seen.get(k, 0), ROOT_SITES.get(k, 0)))
    n = count_all(r"(?<!fn )\bbeg_cwd_or_say\(")
    if n != CWD_CALLERS:
        why.append("beg_cwd_or_say( is called %d times, not %d (one per path command)" % (n, CWD_CALLERS))
    b = fn("beg_cwd_or_say")
    n = count_all(r"(?<!fn )\bbeg_cwd\(")
    if b is None or n != 1 or len(re.findall(r"\bbeg_cwd\(", b)) != 1:
        why.append("beg_cwd( is called %d times; only beg_cwd_or_say may call it" % n)
    # Review M1: and nothing reads a slot past beg_cwd -- cwd_of( only inside it,
    # no cwd_peek( and no cwd_ino/cwd_gen on the board at all. (cwd_cd, cwd_path
    # and cwd_rmdir read the slot themselves and do their own 507.)
    b = fn("beg_cwd")
    n = count_all(r"(?<!fn )\bcwd_of\(")
    if b is None or n != 1 or "cwd_of(" not in b:
        why.append("cwd_of( is called %d times on the board; only beg_cwd may call it" % n)
    for name in ("cwd_peek(", "cwd_ino", "cwd_gen"):
        if count_all(r"\b%s" % re.escape(name)):
            why.append("%s is used on the board" % name)
    ok &= row("R8b", "the fixed internal names stay at the root; only the path commands read the directory",
              not why, "; ".join(why))

    # R9. The slot follows the session, and the machine's own lists never cd.
    why = []
    se, sl = squash(fn("beg_sess_enter")) or "", squash(fn("beg_sess_leave")) or ""
    if "beg_cwd_slot = sess" not in se:
        why.append("beg_sess_enter does not set beg_cwd_slot = sess")
    if "beg_cwd_slot = BEG_CWD_OTHER" not in sl:
        why.append("beg_sess_leave does not set beg_cwd_slot = BEG_CWD_OTHER")
    # Review I2: and NOTHING ELSE writes the slot. A stray `beg_cwd_slot = 1` in
    # beg_asrv_run would make an ARSH `rm x` act in the cable session's directory.
    writers = []
    for path, src, bare, nocom in SOURCES:
        for m in re.finditer(r"(?<!static uint64 )\bbeg_cwd_slot\s*=(?!=)", bare):
            writers.append(site_key(path, bare, nocom, m.start()))
    if sorted(writers) != ["begonia.kr:beg_sess_enter", "begonia.kr:beg_sess_leave"]:
        why.append("beg_cwd_slot is written in %s; only beg_sess_enter and beg_sess_leave may, once each" % writers)
    if squash(fn("beg_cwd")) != BEG_CWD:
        why.append("beg_cwd is not exactly %s" % BEG_CWD)
    lists = [("beg_rep_cmd", fn("beg_rep_cmd", raw=True)), ("BEG_NETBOOT_CMD", fn("BEG_NETBOOT_CMD", raw=True)),
             ("wifi auto", block("wifi auto"))]
    for name, b in lists:
        if b is None:
            why.append("%s not found" % name)
        elif re.search(r'"cd(?: [^"]*)?"', b):
            why.append("%s holds a cd" % name)
    ok &= row("R9", "the slot follows the session; the fixed command lists hold no cd", not why, "; ".join(why))

    # R15. The usage helper, exactly.
    b = squash(fn("beg_sh_usage", raw=True))
    ok &= row("R15", "beg_sh_usage is sh_usage's four steps, the code read back from ar_errno()",
              b == BEG_SH_USAGE,
              "beg_sh_usage not found" if b is None else "beg_sh_usage is not exactly %s" % BEG_SH_USAGE)

    # R20. rmdir sees all three sessions' directories only through cwd_rmdir.
    b = fn("beg_sh_rmdir")
    why = []
    if b is None:
        why.append("beg_sh_rmdir not found")
    else:
        if "cwd_rmdir(beg_cwd_slot, path)" not in squash(b):
            why.append("no cwd_rmdir(beg_cwd_slot, path)")
        if RMDIR_WHO not in squash(fn("beg_sh_rmdir", raw=True)):
            why.append("the 508 refusal does not name the holding session exactly: %s" % RMDIR_WHO)
    if count_all(r"(?<!fn )\bfs_rmdir\(") != 0:
        why.append("fs_rmdir( is called on the board")
    ok &= row("R20", "rmdir goes through cwd_rmdir(beg_cwd_slot, path), never fs_rmdir", not why, "; ".join(why))

    if len(ROWS) != EXPECT_ROWS:
        print("  FAIL: %d rows reported, EXPECT_ROWS is %d -- a rule was added or removed "
              "without the declared count" % (len(ROWS), EXPECT_ROWS))
        ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
