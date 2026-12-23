#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Keep a volume's metadata on the desktop, and judge it there a second time.

    tools/rescue_meta.py CAPTURE IMAGE [--blocks 32768] [--ls TRANSCRIPT]

CAPTURE is a console transcript of `ufs rescue save`. IMAGE is written: a sparse file the size
of the volume with every metadata block in its place and the rest empty. No file contents.

THE SECOND OPINION IS THE POINT. The phone's check is core/fsrescue.kr, and after it the next
boot writes to the volume. This is the same question asked by other code on another machine:
do the bitmap, the inodes and the directories agree with each other and with the superblock
we are about to write? It prints that superblock.

AGREES DOES NOT MEAN EVERY FILE IS WHOLE. The verdict is about what the next boot could destroy:
blocks owned twice, marked free or out of range. WARNING lines are about what is already wrong
and no repair of block 0 changes: a size that does not match the blocks, two names for one
inode, a name twice in one directory, a `..` that points elsewhere. They never change the exit.

The FILES list has type, size and path as the phone's `ls` prints them, then the number of
data blocks.
--ls compares it with the `ls` replies in an earlier console transcript. Differences are
information: logs rotate, and a swap rewrites the image files.

Exit 0 = they agree. 1 = they do not, every disagreement is printed. 2 = the capture is not
whole: a block missing, cut short or with the wrong checksum. Nothing is written then.
"""
import argparse
import os
import re
import struct
import sys

BS = 4096
JBLKS = 64
ANSI = re.compile(r'\x1b\[[0-9;?]*[a-zA-Z]')


def cut(why):
    print("CAPTURE NOT WHOLE: " + why)
    sys.exit(2)


def parse(text):
    """The blocks of one `ufs rescue save`, or exit 2. Returns {block: bytes} and the unreadable ones."""
    lines = [l.strip() for l in ANSI.sub('', text).replace('\r', '\n').split('\n')]
    lines = [l for l in lines if l]
    starts = [i for i, l in enumerate(lines) if re.fullmatch(r'METADATA BLOCKS \d+', l)]
    if not starts:
        cut("no `METADATA BLOCKS` line")
    lines = lines[starts[-1]:]
    want = int(lines[0].split()[-1])
    blocks, bad, seen, i = {}, set(), 0, 1
    while i < len(lines) and not lines[i].startswith('METADATA END'):
        m = re.fullmatch(r'META (\d+)', lines[i])
        if not m:
            cut("unexpected line %r" % lines[i][:60])
        n = int(m.group(1))
        seen += 1
        if i + 1 < len(lines) and lines[i + 1] == 'UNREADABLE %d' % n:
            bad.add(n)
            i += 2
            continue
        body = lines[i + 1:i + 129]
        data = b''
        for l in body:
            if l == 'z':
                data += bytes(32)
            elif re.fullmatch(r'[0-9a-f]{64}', l):
                data += bytes.fromhex(l)
            else:
                cut("block %d has the line %r" % (n, l[:60]))
        h = 0xcbf29ce484222325
        for b in data:
            h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
        if len(data) != BS or i + 129 >= len(lines) or lines[i + 129] != 'SUM %d %d' % (n, h):
            cut("block %d does not match its checksum" % n)
        if blocks.get(n, data) != data:
            cut("block %d was read twice with different contents" % n)
        blocks[n] = data
        i += 130
    if i >= len(lines):
        cut("no `METADATA END` line")
    if seen != want or lines[i] != 'METADATA END %d' % want:
        cut("%d blocks announced, %d arrived" % (want, seen))
    return blocks, bad


def u32s(b):
    return struct.unpack('<1024I', b)


def judge(blocks, bad, total):
    """Every disagreement as a line, the superblock's fields, and the files."""
    out = []
    say = out.append
    bm_blks = -(-total // 32768)
    icount = 256 * bm_blks
    itbl = 1 + bm_blks
    dstart = itbl + icount // 32
    sb = dict(total=total, bitmap=bm_blks, itbl=itbl, icount=icount, dstart=dstart, version=1, jstart=0, jblks=0)
    for n in sorted(bad):
        say("block %d could not be read on the phone" % n)

    def get(n, what):
        if n not in blocks:
            if n not in bad:
                say("%s: block %d is not in the capture" % (what, n))
            return bytes(BS)
        return blocks[n]

    if any(get(0, "superblock")):
        say("block 0 is not blank")
    bitmap = b''.join(get(1 + k, "bitmap") for k in range(bm_blks))
    table = b''.join(get(itbl + k, "inode table") for k in range(icount // 32))
    used = [bitmap[b >> 3] >> (b & 7) & 1 for b in range(total)]
    owner = {}

    def own(b, who):
        if not dstart <= b < total:
            say("%s points at block %d, outside the data region" % (who, b))
            return False
        if b in owner:
            say("block %d belongs to %s and to %s" % (b, owner[b], who))
            return False
        owner[b] = who
        if not used[b]:
            say("block %d of %s is marked free" % (b, who))
        return True

    inode = {}
    for i in range(icount):
        rec = table[i * 128:i * 128 + 128]
        kind = struct.unpack_from('<I', rec)[0]
        if i == 0:
            if kind != 0xFF:
                say("inode 0 is not the reserved marker")
            continue
        if kind == 0:
            continue
        if kind not in (1, 2):
            say("inode %d has type %d" % (i, kind))
            continue
        size = struct.unpack_from('<Q', rec, 8)[0]
        direct = list(struct.unpack_from('<12I', rec, 32))
        ind, dind = struct.unpack_from('<2I', rec, 80)
        who = "inode %d" % i
        ptrs = direct[:]
        at = {k: b for k, b in enumerate(direct) if b}       # which block of the file -> which block of the volume
        tree = [12 * bool(ind), 1036 * bool(dind)]           # the first block each tier is for
        for b in direct:
            if b:
                own(b, who)
        if ind and own(ind, who + "'s indirect block"):
            leaf = u32s(get(ind, who))
            ptrs += leaf
            at.update((12 + k, b) for k, b in enumerate(leaf) if b)
            for b in leaf:
                if b:
                    own(b, who)
        if dind:
            sb['version'] = 2
            if own(dind, who + "'s double-indirect block"):
                for q, l in enumerate(u32s(get(dind, who))):
                    if l and own(l, who + "'s second-level block"):
                        for k, b in enumerate(u32s(get(l, who))):
                            if b:
                                own(b, who)
                                at[1036 + q * 1024 + k] = b
        inode[i] = (kind, size, ptrs, at, max(tree))

    tail = range(total - JBLKS, total)
    marked = sum(used[b] for b in tail)
    head = struct.unpack_from('<2I', get(total - JBLKS, "the journal's header"))
    if head[0] == 0x4A465331:
        sb['jstart'], sb['jblks'] = total - JBLKS, JBLKS
        if marked != JBLKS:
            say("a journal header at the tail, but only %d of its blocks are marked used" % marked)
        if head[1] != 0:
            say("the journal holds a transaction, and its nonce was in block 0")
        if any(b in owner for b in tail):
            say("a file owns a journal block")
    elif marked == JBLKS and not any(b in owner for b in tail):
        say("the tail is marked used like a journal, with no journal header")

    names = {}
    up = {}                                                  # directory -> what its `..` names
    for i, (kind, size, ptrs, _, _) in sorted(inode.items()):
        if kind != 2:
            continue
        if size == 0 or size % BS or size // BS > 12:              # directories have direct blocks only
            say("directory %d has size %d" % (i, size))
        for k in range(size // BS if size // BS <= len(ptrs) else 0):
            if not ptrs[k]:
                say("directory %d has a hole" % i)
                continue
            data = get(ptrs[k], "directory %d" % i)
            for e in range(0, BS, 64):
                n = struct.unpack_from('<I', data, e)[0]
                name = data[e + 4:e + 64].split(b'\0')[0].decode('utf-8', 'replace')
                if k == 0 and e == 0 and (n, name) != (i, '.'):
                    say("directory %d does not start with itself" % i)
                if k == 0 and e == 64 and name != '..':
                    say("directory %d has no `..`" % i)
                if k == 0 and e == 64:
                    up[i] = n
                if n == 0:
                    continue
                if not name:
                    say("directory %d has an entry with no name" % i)
                if n not in inode:
                    say("%r in directory %d names inode %d, which is free" % (name, i, n))
                elif name not in ('.', '..'):
                    names.setdefault(n, []).append((i, name))
    if 1 not in inode or inode[1][0] != 2 or inode[1][2][0] != dstart:
        say("inode 1 is not a root directory at block %d" % dstart)
    for b in range(dstart):
        if not used[b]:
            say("metadata block %d is marked free" % b)
    leaked = sum(1 for b in range(dstart, total) if used[b] and b not in owner and not (sb['jblks'] and b in tail))
    facts = dict(free_blocks=total - sum(used), free_inodes=sum(1 for i in range(1, icount) if not any(table[i * 128:i * 128 + 4])),
                 leaked=leaked, unnamed=sum(1 for i in inode if i != 1 and i not in names))
    return out, sb, facts, inode, names, up


def paths(inode, names):
    """{(directory, name): path}, from the root down. A loop, or a directory the root does not reach, gets `?`."""
    kids = {}
    for n, where in names.items():
        for d, name in where:
            kids.setdefault(d, []).append((name, n))
    out, seen, todo = {}, {1}, [(1, '/')]
    while todo:
        d, base = todo.pop()
        for name, n in kids.get(d, []):
            out.setdefault((d, name), base + name)
            if inode[n][0] == 2 and n not in seen:
                seen.add(n)
                todo.append((n, base + name + '/'))
    for d in kids:
        for name, _ in kids[d]:
            out.setdefault((d, name), '?%d/%s' % (d, name))
    return out


def warnings(inode, names, up, path):
    out = []
    for i, (kind, size, _, at, tier) in sorted(inode.items()):
        label = ' = '.join(path[w] for w in names.get(i, [])) or ('/' if i == 1 else 'inode %d, no name' % i)
        need = -(-size // BS)
        have = [k for k in at if k < need]
        past = [k for k in at if k >= need]
        if len(have) != need:
            hole = next(k for k in range(len(have) + 1) if k not in at)
            out.append("%s: size %d needs %d blocks, %d are missing, the first at byte %d"
                       % (label, size, need, need - len(have), hole * BS))
        if past:
            out.append("%s: size %d needs %d blocks, and %d more lie past the size" % (label, size, need, len(past)))
        elif tier and need <= tier:
            out.append("%s: size %d is too small for the indirect block it has" % (label, size))
        if len(names.get(i, [])) > 1:
            out.append("inode %d has %d names: %s" % (i, len(names[i]), ', '.join(path[w] for w in names[i])))
    for n, where in sorted(names.items()):
        for w in where:
            if inode[n][0] == 2 and up.get(n) != w[0]:
                out.append("%s: its `..` names inode %s, its parent is inode %d" % (path[w], up.get(n), w[0]))
    if 1 in inode and up.get(1) != 1:
        out.append("/: its `..` names inode %s, not itself" % up.get(1))
    twice = {}
    for n, where in names.items():
        for w in where:
            twice.setdefault(w, []).append(n)
    for w, ns in sorted(twice.items()):
        if len(ns) > 1:
            out.append("%s: the name is there %d times, inodes %s" % (path[w], len(ns), ', '.join(map(str, sorted(ns)))))
    return out


def ls_replies(text):
    """{directory: {name: (type, size)}} from every `ls [path]` typed in a transcript; the last reply wins."""
    got, cur = {}, None
    for l in ANSI.sub('', text).replace('\r', '\n').split('\n'):
        m = re.match(r'\s*apex >\s*(.*)', l)
        if m:
            cmd = m.group(1).split()
            cur = None
            if cmd[:1] == ['ls'] and len(cmd) < 3:
                cur = '/' + (cmd[1].strip('/') if len(cmd) == 2 else '')
                got[cur] = {}
            continue
        m = re.fullmatch(r'([d-]) (\d+) (.+?)\s*', l)
        if m and cur is not None:
            if m.group(3) not in ('.', '..'):
                got[cur][m.group(3)] = (m.group(1), int(m.group(2)))
    return {d: f for d, f in got.items() if f}


def compare(then, now):
    out = []
    for d, old in sorted(then.items()):
        new = {p.rsplit('/', 1)[1]: v for p, v in now.items() if p != '/' and (p.rsplit('/', 1)[0] or '/') == d}
        same = [n for n in old if new.get(n) == old[n]]
        out.append("%s: %d entries then, %d now, %d with the same type and size" % (d, len(old), len(new), len(same)))
        if len(old) >= 62:
            out.append("%s: the phone's `ls` stops after 64 entries, so more may have been there" % d)
        for n in old:
            if n not in new:
                out.append("%s: gone since: %s" % (d, n))
            elif new[n] != old[n]:
                out.append("%s: changed: %s was %s %d, is %s %d" % ((d, n) + old[n] + new[n]))
        out += ["%s: new since: %s" % (d, n) for n in new if n not in old]
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('capture')
    ap.add_argument('image')
    ap.add_argument('--blocks', type=int, default=32768)
    ap.add_argument('--ls', metavar='TRANSCRIPT')
    a = ap.parse_args()
    then = None
    if a.ls:
        then = ls_replies(open(a.ls, 'rb').read().decode('utf-8', 'replace'))
        if not then:
            print("REFUSED: no `ls` reply in %s" % a.ls)
            sys.exit(2)
    blocks, bad = parse(open(a.capture, 'rb').read().decode('utf-8', 'replace'))
    if os.path.exists(a.image):
        print("REFUSED: %s exists. A saved copy is never overwritten" % a.image)
        sys.exit(2)
    with open(a.image, 'xb') as f:
        f.truncate(a.blocks * BS)
        for n, d in sorted(blocks.items()):
            f.seek(n * BS)
            f.write(d)
    out, sb, facts, inode, names, up = judge(blocks, bad, a.blocks)
    print("saved %d metadata blocks to %s" % (len(blocks), a.image))
    print("superblock: version %(version)d total %(total)d bitmap blocks %(bitmap)d inode table %(itbl)d "
          "inodes %(icount)d data from %(dstart)d journal %(jstart)d/%(jblks)d" % sb)
    print("free blocks %(free_blocks)d free inodes %(free_inodes)d leaked %(leaked)d unnamed %(unnamed)d" % facts)
    path = paths(inode, names)
    rows = [(path[w], i) for i in inode for w in names.get(i, [])]
    rows += [('/', 1)] * (1 in inode) + [('? inode %d, no name' % i, i) for i in inode if i != 1 and i not in names]
    print("FILES %d" % len(rows))
    now = {}
    for p, i in sorted(rows):
        kind, size, _, at, _ = inode[i]
        now[p] = ('d' if kind == 2 else '-', size)
        print("%s %d %s  blocks %d" % (now[p] + (p, len(at))))
    if then is not None:
        print("AGAINST THE EARLIER ls")
        for l in compare(then, now):
            print("  " + l)
    warn = warnings(inode, names, up, path)
    for l in warn:
        print("WARNING: " + l)
    print("WARNINGS %d" % len(warn))
    for l in out:
        print("DISAGREES: " + l)
    print("AGREES" if not out else "%d DISAGREEMENTS" % len(out))
    sys.exit(1 if out else 0)


if __name__ == '__main__':
    main()
