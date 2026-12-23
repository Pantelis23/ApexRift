#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Structural rules for the handset journal in boards/begonia/begonia.kr.

WHY FROM SOURCE. begonia.kr is an arm64 image this gate cannot boot, and several
of these properties are about paths the handset should never take for real (a
format, a failed jr_start, a dead timer). A handset check for those would mean
wiping the owner's storage or breaking the phone on purpose. The rules below
read the source instead, the way test.sh already checks the handset's help text.

Each rule prints one line, `PASS <rule>` or `FAIL <rule>: <why>`, and test.sh
turns each line into a gate row. tools/mutate_journal.sh breaks each rule once
and requires this script to report that rule as FAIL.

One rule reads the TOOLING rather than begonia.kr: no script under tools/ and
none of the gate scripts may contain the handset's partition-format or
partition-write-test command at all, even in a comment. The rule cannot see
a command assembled at run time from pieces, and says so here rather than
claiming more.

Usage: check_begonia_journal.py [path-to-begonia.kr] [--root DIR]
  --root DIR  where tools/ and the gate scripts are (default: this repository)
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def strip(src):
    """Blank out // comments and string contents, keeping offsets and newlines.

    Brace matching and call searches must not see a `{` inside a string or a
    call named in a comment. The string delimiters stay, so a search for a
    call with a string argument still has to look at the unstripped text.
    """
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            j = src.find('\n', i)
            if j < 0:
                j = n
            out.append(' ' * (j - i))
            i = j
        elif c == '"':
            j = i + 1
            while j < n and src[j] != '"':
                if src[j] == '\\':
                    j += 1
                j += 1
            out.append('"' + ' ' * (j - i - 1) + '"')
            i = j + 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)


class Src:
    def __init__(self, text):
        self.text = text
        self.bare = strip(text)

    def block_at(self, open_brace):
        """[start, end) of the block whose `{` is at open_brace."""
        depth = 0
        for k in range(open_brace, len(self.bare)):
            ch = self.bare[k]
            if ch == '{':
                depth += 1
            elif ch == '}':
                depth -= 1
                if depth == 0:
                    return open_brace, k + 1
        return None

    def enclosing(self, pos):
        """Offset of the `{` of the innermost block that contains pos, or -1."""
        depth = 0
        for k in range(pos - 1, -1, -1):
            ch = self.bare[k]
            if ch == '}':
                depth += 1
            elif ch == '{':
                if depth == 0:
                    return k
                depth -= 1
        return -1

    def fn(self, name):
        m = re.search(r'^fn ' + re.escape(name) + r'\(', self.bare, re.M)
        if not m:
            return None
        return self.block_at(self.bare.index('{', m.end()))

    def sub(self, lo, hi, header):
        """The block of `header` (matched in the RAW text) inside [lo, hi)."""
        k = self.text.find(header, lo, hi)
        if k < 0:
            return None
        return self.block_at(self.bare.index('{', k))

    def code(self, rng):
        return self.bare[rng[0]:rng[1]]

    def raw(self, rng):
        return self.text[rng[0]:rng[1]]


RESULTS = []


def rule(name, ok, why=''):
    RESULTS.append((name, ok, why))


def first(s, *needles):
    """Offset of the earliest of the needles in s, or -1."""
    hits = [s.find(x) for x in needles if s.find(x) >= 0]
    return min(hits) if hits else -1


def main():
    args = sys.argv[1:]
    root = ROOT
    if '--root' in args:
        k = args.index('--root')
        root = args[k + 1]
        del args[k:k + 2]
    path = args[0] if args else os.path.join(ROOT, 'boards/begonia/begonia.kr')
    S = Src(open(path).read())

    ufs = S.sub(0, len(S.text), 'if cstr_eq(p, "ufs") != 0 {')
    jv = S.fn('beg_journal_volume')
    ks = S.fn('kstage_autoboot')
    kb = S.fn('kstage_back')
    rr = S.fn('beg_run_remote')
    gate = S.fn('beg_ufs_hand_rw_ok')
    b2r = S.fn('beg_back_to_ramdisk')
    missing = [n for n, v in (('ufs command', ufs), ('beg_journal_volume', jv),
                              ('kstage_autoboot', ks), ('kstage_back', kb),
                              ('beg_run_remote', rr), ('beg_ufs_hand_rw_ok', gate),
                              ('beg_back_to_ramdisk', b2r)) if v is None]
    if missing:
        print('FAIL parse: could not find ' + ', '.join(missing))
        return 1
    mount = S.sub(ufs[0], ufs[1], 'if cstr_eq(rest, "mount") != 0 {')
    umount = S.sub(ufs[0], ufs[1], 'if cstr_eq(rest, "umount") != 0 {')
    mkfs = S.sub(ufs[0], ufs[1], 'if cstr_eq(rest, "mkfs") != 0 {')
    wtest = S.sub(ufs[0], ufs[1], 'if cstr_eq(rest, "wtest") != 0 {')
    perm = S.sub(ufs[0], ufs[1], 'if cstr_eq(rest, "perm") != 0 {')
    if None in (mount, umount, mkfs, wtest, perm):
        print('FAIL parse: a `ufs` subcommand block is missing')
        return 1

    # --- I1: the hand permission -------------------------------------------
    g = S.code(gate)
    rule('hand-gate-refuses-with-338',
         'if beg_ufs_hand_rw != 0 { return 1 }' in g and 'ar_set_err(E_SH_UFS_HAND_RW)' in g
         and re.search(r'^static uint64 E_SH_UFS_HAND_RW = 338$', S.text, re.M) is not None,
         'beg_ufs_hand_rw_ok does not return early on the flag and raise 338')
    # THE JOURNAL'S SOURCE IS THE COMMAND THAT WAS TYPED. The gate journals under
    # its `cmd` argument, and every caller passes its own dispatch word: "ufs"
    # inside the `ufs` block, "fsck" inside the `fsck` block. A refused repair
    # journalled as `ufs 338` would be filed under a command nobody typed.
    calls = [m.start() for m in re.finditer(r'(?<![\w.])beg_ufs_hand_rw_ok\(', S.bare)
             if S.bare[max(0, m.start() - 3):m.start()] != 'fn ']
    fk_blk = S.sub(0, len(S.text), 'if cstr_eq(p, "fsck") != 0 {')
    srcbad = []
    for at in calls:
        m = re.match(r'beg_ufs_hand_rw_ok\("([a-z]+)", "[^"\n]*"\)', S.text[at:])
        want = ('ufs' if ufs[0] <= at < ufs[1] else
                'fsck' if fk_blk is not None and fk_blk[0] <= at < fk_blk[1] else None)
        if m is None or want is None or m.group(1) != want:
            srcbad.append('line %d' % (S.text.count('\n', 0, at) + 1))
    rule('hand-gate-journals-the-typed-command',
         re.search(r'^fn beg_ufs_hand_rw_ok\(uint64 cmd, uint64 what\) -> uint64 \{', S.text, re.M) is not None
         and 'beg_sh_err(cmd, what, ar_errno())' in g and len(calls) == 4 and not srcbad,
         'beg_ufs_hand_rw_ok does not journal under its cmd argument, or a caller (%d found, want 4) '
         'does not pass its own command word: %s' % (len(calls), ' '.join(srcbad)))
    for name, blk, writes in (('mkfs', mkfs, ('fs_mkfs(',)), ('wtest', wtest, ('bd_write_block(',))):
        c = S.code(blk)
        gpos = c.find('if beg_ufs_hand_rw_ok(')
        gret = c.find('== 0 { return 0 }', gpos) if gpos >= 0 else -1
        wpos = first(c, *writes)
        rule('%s-needs-hand-rw' % name,
             gpos >= 0 and gret >= 0 and wpos >= 0 and gret < wpos,
             'the hand-permission refusal does not return before the first write')
    sets = [m.start() for m in re.finditer(r'beg_ufs_hand_rw = 1\b', S.bare)]
    mc = S.code(mount)
    rw_blk = None
    k = mc.find('if want_rw != 0 {')
    if k >= 0:
        rw_blk = S.block_at(mount[0] + k)
    only_in_rw = (len(sets) == 1 and rw_blk is not None
                  and rw_blk[0] <= sets[0] < rw_blk[1])
    rule('hand-rw-set-only-by-mount-rw', only_in_rw,
         '`beg_ufs_hand_rw = 1` appears %d time(s), not once inside `if want_rw != 0`' % len(sets))
    clears = (re.search(r'beg_ufs_hand_rw = 0\b', S.code(b2r)) is not None
              and S.code(mount).find('beg_ufs_hand_rw = 0') >= 0
              and S.code(mount).find('beg_ufs_hand_rw = 0') < S.code(mount).find('bd_use_ufs('))
    rule('hand-rw-cleared-on-remount-and-ramdisk', clears,
         'the flag is not cleared before the re-init in `ufs mount`, or not in beg_back_to_ramdisk')

    # --- the probe verb asks the same gate and writes nothing --------------
    pc = S.code(perm)
    writes = [w for w in ('bd_write_block(', 'fs_mkfs(', 'fs_write(', 'bdufs_unlock(',
                          'bd_zero_block(', 'fs_create(', 'beg_ufs_hand_rw =', 'fsck_run(') if w in pc]
    rule('perm-asks-the-same-gate-and-writes-nothing',
         'if beg_ufs_hand_rw_ok(' in pc and not writes,
         'the probe does not call beg_ufs_hand_rw_ok, or it writes: ' + ' '.join(writes))

    # --- the phone's fsck: fix behind the hand gate, the watchdog petted ---
    # `fsck fix` writes the volume, and on the phone the write latch is OPEN on
    # every normal boot (the journal holds it), so the latch cannot be what stops
    # a repair nobody asked for. beg_ufs_hand_rw_ok (338) is, the same gate the
    # format and the write test take. The sweep reads every inode and block, so
    # it runs with fsck_tick_fn pointing at begonia_wdt_pet, and puts the old
    # value back on every way out.
    fk = S.sub(0, len(S.text), 'if cstr_eq(p, "fsck") != 0 {')
    if fk is None:
        why = 'block not found: no `if cstr_eq(p, "fsck") != 0 {` dispatch'
        rule('fsck-fix-needs-hand-rw', False, why)
        rule('fsck-pets-watchdog', False, why)
        rule('fsck-check-names-next-step', False, why)
    else:
        c = S.code(fk)
        fixes = [m.start() for m in re.finditer(r'fsck_run\(FSCK_MODE_FIX\)', S.bare)]
        fpos = c.find('fsck_run(FSCK_MODE_FIX)')
        # The gate sits alone inside the UFS test, and that test is the line the
        # fix's flag is first read on: no other condition can skip it.
        g = re.search(r'\n\s*if fix != 0 && bd_backend\(\) == BD_BACKEND_UFS \{\s*\n'
                      r'\s*if beg_ufs_hand_rw_ok\("[^"\n]*", "[^"\n]*"\) == 0 \{ return 0 \}\s*\n\s*\}', c)
        fdef = [m.start() for m in re.finditer(r'(?<![\w.])fix = ', c)]
        fdef_ok = (len(fdef) == 1 and
                   S.raw(fk)[fdef[0] - len('uint64 '):].startswith('uint64 fix = cstr_eq(rest, "fix")\n'))
        k = c.find('if fix != 0 {', g.end()) if g else -1
        fblk = S.block_at(fk[0] + k) if k >= 0 else None
        inside = fblk is not None and fpos >= 0 and fblk[0] <= fk[0] + fpos < fblk[1]
        rule('fsck-fix-needs-hand-rw',
             g is not None and fdef_ok and fpos >= 0 and g.end() <= fpos and inside
             and fixes == [fk[0] + fpos] and fdef[0] < g.start(),
             'in the fsck block the `ufs mount rw` gate (`if beg_ufs_hand_rw_ok(...) == 0 { return 0 }`, '
             'alone inside `if fix != 0 && bd_backend() == BD_BACKEND_UFS {`) does not precede the one '
             'fsck_run(FSCK_MODE_FIX) on the board, inside `if fix != 0 {`')
        # Walk the block in order: the save, then the set, then every fsck_run,
        # and every `return` after the set must have a restore since the last run
        # (and since the set) IN THE SAME BLOCK AS THE RETURN: a restore nested in
        # `if fr != 0 { ... }` does not run on the clean path, so it licenses no
        # return outside that branch. Textually, a `return` ends its branch, so
        # the code after it is back in the "set, not restored" state.
        raw = S.raw(fk)
        sets = [m.start() for m in re.finditer(r'fsck_tick_fn = fn_addr\(', c)
                if raw[m.start():].startswith('fsck_tick_fn = fn_addr("begonia_wdt_pet")')]
        allsets = [m.start() for m in re.finditer(r'(?<![\w.])fsck_tick_fn = ', c)]
        save = c.find('uint64 ftick = fsck_tick_fn\n')
        RESTORE = re.compile(r'(?<![\w.])fsck_tick_fn = ftick(?!\w)')
        why = ''
        if len(sets) != 1 or save < 0 or not save < sets[0]:
            why = 'no `uint64 ftick = fsck_tick_fn` then one `fsck_tick_fn = fn_addr("begonia_wdt_pet")`'
        else:
            ev = sorted([(m.start(), 'run') for m in re.finditer(r'(?<![\w.])fsck_run\(', c)]
                        + [(m.start(), 'restore') for m in RESTORE.finditer(c)]
                        + [(m.start(), 'return') for m in re.finditer(r'(?<![\w.])return\b', c)])
            runs = [p for p, t in ev if t == 'run']
            if not runs or min(runs) < sets[0]:
                why = 'an fsck_run( in the block comes before the watchdog pet is set'
            elif [p for p in allsets if p != sets[0] and not RESTORE.match(c, p)]:
                why = 'fsck_tick_fn is assigned something other than the pet and the saved value'
            else:
                last = None                 # the restore since the last run (or the set), if any
                for p, t in ev:
                    if p < sets[0]:
                        continue
                    if t == 'run':
                        last = None
                    elif t == 'restore':
                        last = p
                    elif t == 'return':
                        if last is None:
                            why = 'a return at offset %d leaves fsck_tick_fn pointing at the pet' % p
                            break
                        if S.enclosing(fk[0] + last) != S.enclosing(fk[0] + p):
                            why = ('the restore before the return at offset %d is inside another block, '
                                   'so it does not run on every path to that return' % p)
                            break
                        last = None
                if not why and not c.rstrip().rstrip('}').rstrip().endswith('return 0'):
                    why = 'the fsck block does not end in a return'
        rule('fsck-pets-watchdog', not why, why)
        # A check that found problems names the next step with its own code,
        # E_FSCK_FOUND (552), on the line right after the run, in the same block
        # as the run (no condition can skip it), for every nonzero result but
        # FSCK_ERR. A check that ends silent leaves the owner nothing to type.
        cdef = re.search(r'(?<![\w.])uint64 cr = fsck_run\(FSCK_MODE_CHECK\)\n', c)
        found = list(re.finditer(r'\n\s*if cr != FSCK_ERR && cr != 0 \{\s*'
                                 r'beg_sh_err\("[^"\n]*", "[^"\n]*", E_FSCK_FOUND\)\s*\}', c))
        why = ''
        if cdef is None:
            why = 'no `uint64 cr = fsck_run(FSCK_MODE_CHECK)` in the fsck block'
        elif len(found) != 1 or found[0].start() < cdef.end():
            why = ('after the check, no single `if cr != FSCK_ERR && cr != 0 { beg_sh_err(..., '
                   'E_FSCK_FOUND) }`: a check that found problems does not name the next step')
        elif S.enclosing(fk[0] + cdef.start()) != S.enclosing(fk[0] + found[0].start() + 1):
            why = 'the E_FSCK_FOUND line is not in the same block as the check, so a condition can skip it'
        elif len(re.findall(r'(?<![\w.])E_FSCK_FOUND(?!\w)', c)) != 1:
            why = 'E_FSCK_FOUND appears more than once in the fsck block'
        rule('fsck-check-names-next-step', not why, why)

    # --- nothing automated may type the partition-wide writes ---------------
    # Built from pieces so this file does not match its own pattern.
    bad_cmd = re.compile(r'ufs\s+(?:mk' + r'fs|wt' + r'est)\b')
    offenders = []
    tdir = os.path.join(root, 'tools')
    names = [os.path.join(tdir, f) for f in sorted(os.listdir(tdir))] if os.path.isdir(tdir) else []
    names += [os.path.join(root, f) for f in ('hardtest.sh', 'test.sh', 'test-arm64.sh', 'run.sh')]
    for fn in names:
        if not os.path.isfile(fn):
            continue
        try:
            body = open(fn, errors='replace').read()
        except OSError:
            continue
        for i, ln in enumerate(body.split('\n')):
            if bad_cmd.search(ln):
                offenders.append('%s:%d' % (os.path.relpath(fn, root), i + 1))
    rule('no-tool-types-a-partition-write', os.path.isdir(tdir) and not offenders,
         'found in: ' + ' '.join(offenders[:8]) if offenders else 'no tools/ directory under ' + root)

    # --- c: mkfs detach before, restart after -----------------------------
    c = S.code(mkfs)
    d, f, st = c.find('jr_detach()'), c.find('fs_mkfs('), c.find('jr_start(')
    rule('mkfs-detaches-then-restarts', 0 <= d < f < st,
         'mkfs handler: jr_detach %d, fs_mkfs %d, jr_start %d' % (d, f, st))

    # --- the detach precedes every shell volume switch ---------------------
    bad = []
    for name, blk in (('mount', mount), ('umount', umount), ('mkfs', mkfs)):
        c = S.code(blk)
        sw = first(c, 'bd_use_ufs(', 'beg_back_to_ramdisk(', 'fs_mkfs(', 'fs_mount(')
        d = c.find('jr_detach()')
        if not (0 <= d < sw):
            bad.append(name)
    rule('detach-before-every-volume-switch', not bad,
         'no jr_detach before the switch in: ' + ' '.join(bad))

    # --- e: a failed jr_start relocks and returns to the ramdisk ------------
    jc = S.code(jv)
    k = jc.find('if jr_start(')
    blk = S.code(S.block_at(jv[0] + jc.index('{', k))) if k >= 0 else ''
    lk, bk = blk.find('bdufs_lock()'), blk.find('beg_back_to_ramdisk()')
    rule('jr-start-failure-relocks-and-leaves', 0 <= lk < bk and 'return' in blk[bk:],
         'the jr_start failure branch does not bdufs_lock then beg_back_to_ramdisk then return')

    # --- I3: the journal does not journal its own failure ------------------
    own = ('jr_event(' not in blk and 'beg_sh_err(' not in blk
           and 'E_JR_WRITE' in S.raw(S.block_at(jv[0] + jc.index('{', k))) if k >= 0 else False)
    # The rule reads the CODE ARGUMENT, not the wording. It used to match
    # `beg_sh_err("journal", "...RAM-only...` as source text, so rewording a
    # call -- or writing a new one with any other label -- would journal a
    # journal failure and leave this rule green. Any beg_sh_err whose code is
    # E_JR_WRITE breaks the rule now, whatever it prints; beg_sh_err_print,
    # which prints without journalling, is a different name and does not match.
    others = re.findall(r'beg_sh_err\([^\n]*E_JR_WRITE', S.text)
    rule('journal-failure-printed-not-journalled', own and not others,
         'a jr_start failure is journalled, or does not print E_JR_WRITE')

    # --- final wave A3: one flush before anything can jump -----------------
    # jr_start queues the previous boot's record into the ring and the very
    # next thing main() does is kstage_autoboot(), which can enter another
    # kernel and never return. The flush has to wait out jr_flush's own storm
    # bound (jr_start stamps it), so the wait is part of the rule.
    fpos = jc.rfind('jr_flush(sys_ticks())')
    stk = jc.find('if jr_start(')
    sblk = S.block_at(jv[0] + jc.index('{', stk)) if stk >= 0 else None
    rule('journal-flushes-before-the-jump',
         stk >= 0 and fpos > stk and sblk is not None and jv[0] + fpos >= sblk[1]
         and 'while sys_ticks() - fstart <' in jc
         and re.search(r'beg_journal_volume\(\)\s*\n\s*kstage_autoboot\(\)', S.bare) is not None,
         'beg_journal_volume does not wait out the storm bound and flush after a successful '
         'jr_start, or main() does not call it immediately before kstage_autoboot')

    # --- final wave D: the format announces itself only once it may run ----
    # A console log has to be able to tell a refused format from a started
    # one, and the flag that lets fs_mkfs touch a persistent volume must not
    # be set by anything but this hand-gated command.
    mkc = S.code(mkfs)
    ppos = S.text[mkfs[0]:mkfs[1]].find('formatting blocks 0..')
    gp = mkc.find('if beg_ufs_hand_rw_ok(')
    lp = mkc.find('if bdufs_writable() == 0 {')
    rule('format-print-comes-after-the-gates',
         ppos >= 0 and 0 <= gp < ppos and 0 <= lp < ppos,
         'the `formatting blocks` line is printed before the hand gate or the write latch check')
    confirms = [m.start() for m in re.finditer(r'fs_mkfs_confirm = 1\b', S.bare)]
    rule('mkfs-confirm-only-in-the-hand-gated-format',
         len(confirms) == 1 and mkfs[0] <= confirms[0] < mkfs[1],
         '`fs_mkfs_confirm = 1` appears %d time(s), not once inside the hand-gated format handler'
         % len(confirms))

    # --- f: a failed mount goes back to the ramdisk ------------------------
    k = jc.find('if fs_mount() == 0 {')
    fb = S.code(S.block_at(jv[0] + jc.index('{', k))) if k >= 0 else ''
    mc = S.code(mount)
    k2 = mc.find('if n == 0 {')
    mb = S.code(S.block_at(mount[0] + mc.index('{', k2))) if k2 >= 0 else ''
    rule('mount-failure-falls-back-to-ramdisk',
         'beg_back_to_ramdisk()' in fb and 'beg_back_to_ramdisk()' in mb
         and 'if bd_backend() == BD_BACKEND_UFS' in mb,
         'beg_journal_volume or `ufs mount` leaves a failed backend selected')

    # --- M3: no timer, no journal ------------------------------------------
    # THE TICK TEST ITSELF MOVED into beg_clock_ok, because health.kr's
    # hl_start needs the same answer (no tick, no deadline, so no verdict and
    # none of the clears that hang off one). The rule follows it: the spin has
    # to be in that one helper, and beg_journal_volume has to consult it and
    # return before it mounts anything.
    clk = S.fn('beg_clock_ok')
    t = jc.find('if beg_clock_ok() == 0 {')
    tb = S.code(S.block_at(jv[0] + jc.index('{', t))) if t >= 0 else ''
    tick_journalled = t >= 0 and re.search(
        r'jr_event\(JR_ERR, "timer", E_SH_JR_NO_TICK, ar_strerror\(E_SH_JR_NO_TICK\)\)',
        S.raw(S.block_at(jv[0] + jc.index('{', t)))) is not None
    rule('tick-refusal-is-coded-and-journalled',
         tick_journalled
         and re.search(r'^static uint64 E_SH_JR_NO_TICK = 339$', S.text, re.M) is not None,
         'the no-timer refusal is not journalled with code 339')
    rule('journal-needs-a-ticking-timer',
         t >= 0 and 'return' in tb and t < jc.find('bd_use_ufs(') and t < jc.find('jr_start(')
         and clk is not None and 'while sys_ticks() == t0' in S.code(clk),
         'beg_clock_ok does not watch the tick, or beg_journal_volume does not ask it '
         'and return before mounting')

    # --- g: kstage reuses the journal's mount ------------------------------
    kc = S.code(ks)
    reuse_set = 'if bd_backend() == BD_BACKEND_UFS { ks_reuse = 1 }' in kc
    k = kc.find('if ks_reuse == 0 {')
    inner = S.block_at(ks[0] + kc.index('{', k)) if k >= 0 else None
    mounts = [m.start() + ks[0] for m in re.finditer(r'bd_use_ufs\(|fs_mount\(', kc)]
    inside = inner is not None and mounts and all(inner[0] <= p < inner[1] for p in mounts)
    bare_back = re.search(r'(?<![_a-z])kstage_boot_back\(\)', kc) is not None
    holds = 'if journal_holds != 0 { return }' in S.code(kb)
    rule('kstage-reuses-the-journal-mount',
         reuse_set and inside and not bare_back and holds,
         'kstage_autoboot mounts outside `if ks_reuse == 0`, calls kstage_boot_back directly, '
         'or kstage_back does not return when the journal holds the volume')

    # --- no format, no unlock on the automatic paths -----------------------
    rule('no-format-on-boot-paths',
         'fs_mkfs(' not in jc and 'fs_mkfs(' not in kc and 'bdufs_unlock(' not in kc,
         'beg_journal_volume or kstage_autoboot formats, or kstage unlocks writes')

    # --- j + the general rule: no named error without its journal note -----
    lines = S.bare.split('\n')
    pr = S.fn('beg_sh_err_print')
    pr_lines = (S.bare.count('\n', 0, pr[0]), S.bare.count('\n', 0, pr[1])) if pr else (-1, -1)
    naked = []
    for i, ln in enumerate(lines):
        if 'beg_sh_line(ar_strerror(' in ln and not (pr_lines[0] <= i <= pr_lines[1]):
            window = '\n'.join(lines[i:i + 10])
            if 'beg_sh_err_note(' not in window:
                naked.append(str(i + 1))
    rule('no-named-error-without-a-note', pr is not None and not naked,
         'bare beg_sh_line(ar_strerror( with no beg_sh_err_note after it at line(s) ' + ' '.join(naked))
    arsh = re.search(r'beg_sh_line\(ar_strerror\(acode\)\)\n\s*beg_sh_dec\("  error", acode\)\n'
                     r'(?:\s*//[^\n]*\n)*\s*beg_sh_err_note\("net", acode\)', S.text)
    rule('net-arsh-keeps-its-note', arsh is not None,
         '`net arsh` prints its error without beg_sh_err_note("net", acode)')

    # --- h: the remote-run spin flushes ------------------------------------
    rc = S.code(rr)
    k = first(rc, 'loop {', 'while ')
    wb = S.code(S.block_at(rr[0] + rc.index('{', k))) if k >= 0 else ''
    rule('run-remote-spin-flushes', 'jr_flush(sys_ticks())' in wb,
         'beg_run_remote waits without calling jr_flush')

    fails = 0
    for name, ok, why in RESULTS:
        if ok:
            print('PASS ' + name)
        else:
            print('FAIL %s: %s' % (name, why))
            fails += 1
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
