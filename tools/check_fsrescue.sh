#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# check_fsrescue.sh -- can a lost ArFS superblock be rebuilt, and is every doubtful case refused?
#
# Compiles tests/fsrescue_host.kr, which links the real core/arfs.kr, core/fsjournal.kr and
# core/fsrescue.kr over a device held in memory, and runs it. No phone, no qemu.
# A run that stops early prints fewer rows, so the count is part of the result.
#
# The program also prints each volume as `ufs rescue save` would. tools/rescue_meta.py, which
# shares no code with the kernel, must agree with every verdict and with the free counts.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
EXPECT_ROWS=319
EXPECT_CAPTURES=37
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tests/fsrescue_host.kr" -o "$W/t" >"$W/cc" 2>&1 \
    || { echo "  FAIL: tests/fsrescue_host.kr does not compile"; tail -4 "$W/cc"; exit 1; }
timeout 300 "$W/t" >"$W/out" 2>&1; rc=$?
grep -a "^  FAIL: " "$W/out" | head -20
n="$(grep -ac '^  PASS: ' "$W/out")"
[ "$rc" = 0 ] && [ "$n" = "$EXPECT_ROWS" ] || { echo "  FAIL: exit $rc, $n rows passed, expected $EXPECT_ROWS"; exit 1; }
echo "  PASS: $n rows: rebuilt volumes mount with every file intact, doubtful ones are refused unwritten"
python3 -I - "$W/out" "$DIR/tools/rescue_meta.py" "$W" "$EXPECT_CAPTURES" <<'PY'
import os, re, subprocess, sys
out, tool, w, expect = sys.argv[1:5]
parts = open(out, encoding='utf-8', errors='replace').read().split('\nCAPTURE ')[1:]
bad = 0

def run(text, blocks):
    cap, img = w + '/cap', w + '/img'
    open(cap, 'w').write(text)
    if os.path.exists(img):
        os.unlink(img)
    p = subprocess.run([sys.executable, '-I', tool, cap, img, '--blocks', blocks], capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr, os.path.exists(img)

for p in parts:
    head, body = p.split('\n', 1)
    blocks, want, name = head.split(' ', 2)
    rc, text, _ = run(body, blocks)
    if rc != int(want):
        bad += 1
        print("  FAIL: %s: rescue_meta.py exits %d, want %s: %s" % (name, rc, want, text.strip().split('\n')[-1][:160]))
        continue
    if want == '0':                                  # the phone's own figures, printed by its check
        m = re.search(r'RESCUE: version (\d+) total (\d+) journal (\d+) free-blocks (\d+) free-inodes (\d+) leaked (\d+) unnamed (\d+)', body)
        s = re.search(r'version (\d+) total (\d+) .* journal \d+/(\d+)\nfree blocks (\d+) free inodes (\d+) leaked (\d+) unnamed (\d+)', text)
        if 'WARNINGS 0\n' not in text:
            bad += 1
            print("  FAIL: %s: warnings on a sound volume: %s" % (name, [l for l in text.split('\n') if l.startswith('WARNING')][:3]))
        if not m or not s or m.groups() != s.groups():
            bad += 1
            print("  FAIL: %s: the two checks count differently: %s / %s" % (name, m and m.groups(), s and s.groups()))
good = parts[0].split('\n', 1)[1]
first = good.index('\nSUM ')
for what, text in (("a lost line", good.replace('\nz\n', '\n', 1)), ("a changed byte", good[:first - 1] + '1' + good[first:]),
                   ("a cut capture", good[:good.index('METADATA END')]), ("a missing block", re.sub(r'\nMETA 5\n.*?\nSUM 5 \d+', '', good, flags=re.S))):
    rc, text, kept = run(text, '32768')
    if rc != 2 or kept:
        bad += 1
        print("  FAIL: %s: rescue_meta.py exits %d" % (what, rc))

if bad:                                              # what follows edits these same captures
    sys.exit(1)

# FAULTS THE VERDICT DOES NOT COVER: the same exit, and one warning that names the file.
import importlib.util, struct
spec = importlib.util.spec_from_file_location('rescue_meta', tool)
rm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rm)
sound, _ = rm.parse(good)
verdict, _, _, inode, names, up = rm.judge(sound, set(), 32768)
path = {p: w for w, p in rm.paths(inode, names).items()}
ino = {p: n for n, ws in names.items() for p, w in path.items() if w in ws}
NET, LOG, OLD, BIG, AFT = (ino[p] for p in ('/net.cfg', '/log', '/log/old', '/staged.img', '/after'))

def slot(n, name):                                   # (block, offset) of a directory entry
    for b in (v for _, v in sorted(inode[n][3].items())):
        for e in range(0, 4096, 64):
            if sound[b][e + 4:e + 64].split(b'\0')[0].decode() == name and sound[b][e:e + 4] != bytes(4):
                return b, e

def with_(*edits):                                   # the capture again, with words changed and its sums right
    new = {b: bytearray(d) for b, d in sound.items()}
    for b, off, data in edits:
        new[b][off:off + len(data)] = data
    out = ['METADATA BLOCKS %d' % len(new)]
    for b, d in new.items():
        h = 0xcbf29ce484222325
        for x in d:
            h = ((h ^ x) * 0x100000001b3) & (1 << 64) - 1
        out += ['META %d' % b] + [d[k:k + 32].hex() for k in range(0, 4096, 32)] + ['SUM %d %d' % (b, h)]
    return '\n'.join(out + ['METADATA END %d' % len(new), ''])

def field(n, off, fmt, v):
    return 2 + n // 32, n % 32 * 128 + off, struct.pack(fmt, v)

def entry(n, name, child, new):                      # a directory entry over the one called `name`
    b, e = slot(n, name)
    return b, e, struct.pack('<I', child) + new.encode().ljust(60, b'\0')

mid = [b for k, b in inode[BIG][3].items() if k == 1036 + 1024 + 7][0]
leaf = [b for b, d in sound.items() if b not in (0, 1) and struct.pack('<I', mid) in d and struct.unpack_from('<I', d, 28)[0] == mid][0]
cases = [
    ("a size one block too big", with_(field(NET, 8, '<Q', 5000)), ["/net.cfg: size 5000 needs 2 blocks, 1 are missing, the first at byte 4096"]),
    ("a size of 2^63", with_(field(NET, 8, '<Q', 1 << 63)), ["/net.cfg: size 9223372036854775808 needs"]),
    ("a size one block too small", with_(field(AFT, 8, '<Q', 48 * 4096)), ["/after: size 196608 needs 48 blocks, and 1 more lie past the size"]),
    ("a size that needs no indirect block", with_(field(AFT, 8, '<Q', 100), *[field(AFT, 32 + 4 * k, '<I', 0) for k in range(1, 12)],
                                                  (struct.unpack_from('<I', sound[2 + AFT // 32], AFT % 32 * 128 + 80)[0], 0, bytes(4096))),
     ["/after: size 100 is too small for the indirect block"]),
    ("a hole in the first tier", with_(field(AFT, 32 + 4 * 5, '<I', 0)), ["/after: size 200001 needs 49 blocks, 1 are missing, the first at byte 20480"]),
    ("a hole in the double-indirect tier", with_((leaf, 28, bytes(4))), ["/staged.img: size 13510212 needs 3299 blocks, 1 are missing, the first at byte %d" % ((1036 + 1024 + 7) * 4096)]),
    ("two names for one inode", with_(entry(LOG, 'boot-000001.txt', NET, 'again')), ["inode %d has 2 names: /net.cfg, /log/again" % NET]),
    ("one name twice", with_(entry(1, 'after', AFT, 'net.cfg')), ["/net.cfg: the name is there 2 times, inodes %d, %d" % tuple(sorted((NET, AFT)))]),
    ("a wrong `..`", with_(entry(OLD, '..', 1, '..')), ["/log/old: its `..` names inode 1, its parent is inode %d" % LOG]),
    ("a wrong `..` in the root", with_(entry(1, '..', LOG, '..')), ["/: its `..` names inode %d, not itself" % LOG]),
]
for what, text, says in cases:
    rc, got, _ = run(text, '32768')
    warned = [l[9:] for l in got.split('\n') if l.startswith('WARNING: ')]
    if rc != 0 or len(warned) != len(says) or any(s not in w for s, w in zip(says, warned)):
        bad += 1
        print("  FAIL: %s: exit %d, warnings %s, wanted %s" % (what, rc, warned, says))
rc, got, _ = run(with_(field(OLD, 8, '<Q', 13 * 4096)), '32768')
if rc != 1 or 'directory %d has size 53248' % OLD not in got:
    bad += 1
    print("  FAIL: a directory bigger than its blocks: exit %d" % rc)

# THE LIST, AGAINST AN EARLIER `ls`.
ls = w + '/ls'
# /lost+found: every mkfs makes it since Task 6 (ArFS integrity stage 1), so the earlier ls lists it too
open(ls, 'w').write("apex > ls\r\nd 4096 .\r\nd 4096 ..\r\nd 4096 log\r\nd 4096 lost+found\r\n- 37 net.cfg\r\n- 14341672 staged.img\r\n- 9 old one\r\n- 0 empty\r\n"
                    "apex > ls log\r\nd 4096 .\r\nd 4096 ..\r\nd 4096 old\r\n- 5000 boot-000001.txt\r\napex > echo - 1 no\r\n- 1 no\r\n")
os.unlink(w + '/img')
open(w + '/cap', 'w').write(good)
got = subprocess.run([sys.executable, '-I', tool, w + '/cap', w + '/img', '--ls', ls], capture_output=True, text=True)
want = """AGAINST THE EARLIER ls
  /: 6 entries then, 6 now, 4 with the same type and size
  /: changed: staged.img was - 14341672, is - 13510212
  /: gone since: old one
  /: new since: after
  /log: 2 entries then, 2 now, 2 with the same type and size
WARNINGS 0
"""
files = """FILES 10
d 4096 /  blocks 1
- 200001 /after  blocks 49
- 0 /empty  blocks 0
d 4096 /log  blocks 1
- 5000 /log/boot-000001.txt  blocks 2
d 4096 /log/old  blocks 1
- 49152 /log/old/a  blocks 12
d 4096 /lost+found  blocks 1
- 37 /net.cfg  blocks 1
- 13510212 /staged.img  blocks 3299
"""
if got.returncode != 0 or want not in got.stdout or files not in got.stdout:
    bad += 1
    print("  FAIL: the list and its comparison with an earlier ls: exit %d\n" % got.returncode + got.stdout + got.stderr)
if len(parts) != int(expect):
    bad += 1
    print("  FAIL: %d captures, expected %s" % (len(parts), expect))
if not bad:
    print("  PASS: rescue_meta.py gives the same verdict on all %d volumes, and refuses 4 damaged captures" % len(parts))
    print("  PASS: rescue_meta.py warns about %d faults its verdict does not cover, and compares its list with an earlier ls" % len(cases))
sys.exit(1 if bad else 0)
PY
