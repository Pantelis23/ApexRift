#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# tools/uefi_listing.py -- a stack_depth.py listing of the kernel as `--emit=uefi` builds it (B7).
#
# usage: uefi_listing.py <kernel.s> <kernel.img> <kernel.efi> <out.s>
#   kernel.s    krc --emit=asm of kernel.kr: every function's label and address (dead ones too)
#   kernel.img  krc --emit=image of the same source (the multiboot build)
#   kernel.efi  krc --emit=uefi of the same source
#   out.s       the UEFI build in the listing format stack_depth.py reads: a `name:` label per LIVE
#               function and `  addr: bytes` lines holding the PE's real code bytes (no holes)
#
# WHY. `--emit=asm` is its own emit mode and never takes the UEFI lowering, and the PE carries no
# symbols, so the UEFI build's frames can only be read by finding its functions. The UEFI build
# differs from the image build in what the compiler does by mode: every call_ptr is lowered to the
# Microsoft x64 ABI (args in rcx rdx r8 r9, `sub rsp, 0x20` ... `add rsp, 0x20` around the call).
# Both image and PE also drop functions nothing references, which the asm listing keeps, so the
# listing's addresses do not carry over.
#
# HOW, in three steps, each by objdump with every address blanked (norm()):
#   1. LISTING -> IMAGE. Each listing function's instructions are matched, whole, at the image's
#      next unmatched instruction. A function that does not match is dead (the image never emitted
#      it) and is skipped. The image's code is thereby named, in order.
#   2. IMAGE -> PE. The two instruction streams are walked in lockstep; where they diverge (a
#      call_ptr site) the walk resyncs on the next 8 matching instructions, skipping at most 80 on
#      either side. Each named function start is followed to its PE instruction.
#   3. CHECKS. Every direct `call` of every matched function must reach the same function in the
#      listing, the image and the PE; the function order must be preserved; a function that falls
#      inside a resynced region, or a divergence that cannot be resynced, fails the run.
# A direct call from a located function must reach a located function (so a live function misread as
# dead, which would drop edges from the graph, fails here). It exits 1 naming the first failure, and
# prints `functions N dead D calls C resyncs R`. (stack_depth.py's `reachable` count is NOT comparable
# between the two listings: its byte scan for `e8` adds a stray edge here and there, and not the same
# ones in two builds.)
import os
import re
import subprocess
import sys
import tempfile

K = 8
W = 80


def die(msg):
    print("uefi_listing: " + msg)
    sys.exit(1)


if len(sys.argv) != 5:
    print("usage: uefi_listing.py <kernel.s> <kernel.img> <kernel.efi> <out.s>")
    sys.exit(2)
asm_path, img_path, pe_path, out_path = sys.argv[1:]

LABEL = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*):$')
BYTES = re.compile(r'^\s+([0-9a-f]{8}):\s+((?:[0-9a-f]{2} ?)+)')
labels = []
mem = {}
for line in open(asm_path, errors="replace"):
    m = LABEL.match(line.rstrip("\n"))
    if m:
        labels.append([m.group(1), None])
        continue
    m = BYTES.match(line)
    if m and labels:
        a = int(m.group(1), 16)
        if labels[-1][1] is None:
            labels[-1][1] = a
        for k, b in enumerate(m.group(2).split()):
            mem[a + k] = int(b, 16)
labels = [l for l in labels if l[1] is not None]
if len(labels) < 100:
    die("only %d labels read from %s" % (len(labels), asm_path))
starts = [l[1] for l in labels]
if starts != sorted(starts) or len(set(starts)) != len(starts):
    die("the listing's labels are not in strictly increasing address order")
hi = max(mem) + 1
ends = starts[1:] + [hi]

img = open(img_path, "rb").read()
pe = open(pe_path, "rb").read()
sig = bytes(mem.get(starts[0] + k, 0) for k in range(24))
if any(starts[0] + k not in mem for k in range(24)):
    die("the first function's first 24 bytes are not all in the listing")
img_off = img.find(sig)
if img_off < 0:
    die("the first function's prologue is not in the image")
if pe[:2] != b"MZ":
    die("%s is not a PE" % pe_path)
pe_hdr = int.from_bytes(pe[int.from_bytes(pe[0x3C:0x40], "little") + 24 + 60:][:4], "little")
if pe[pe_hdr:pe_hdr + len(sig)] != sig:
    die("the PE's code does not begin with the first function's prologue")

CALL = re.compile(r'^call\s+0x([0-9a-f]+)$')


def norm(t):
    """An instruction with its ADDRESSES blanked (rip displacements, call and jump targets) and every
    other number kept: two functions that differ only in a constant (fw_cfg_dma_read and _write) must
    not look alike, or a dead one would be matched to its live neighbour."""
    t = re.sub(r'\s+', " ", t.split("#")[0].strip())
    t = re.sub(r'rip\+0x[0-9a-f]+', "rip+N", t)
    return re.sub(r'^(call|jmp|j[a-z]+) 0x[0-9a-f]+$', r'\1 N', t)


def objdump(blob, off=0):
    """[(address, text)] of a linear decode of blob[off:]; addresses are blob offsets."""
    with tempfile.NamedTemporaryFile(delete=False) as tf:
        tf.write(blob)
        tmp = tf.name
    try:
        cmd = ["objdump", "-D", "-b", "binary", "-mi386:x86-64", "-M", "intel", "--start-address=%d" % off, tmp]
        out = subprocess.run(cmd, capture_output=True, check=True).stdout.decode(errors="replace")
    finally:
        os.unlink(tmp)
    res = []
    for ln in out.split("\n"):
        p = ln.split("\t")
        if len(p) >= 3 and re.match(r'^\s*[0-9a-f]+:$', p[0]):
            res.append((int(p[0].strip()[:-1], 16), p[2].strip()))
    return res


# ---- step 1: the listing's functions, each decoded on its own (nop-padded so none runs into the next)
PAD = 16
padded = bytearray()
pstart = []
for s, e in zip(starts, ends):
    pstart.append(len(padded))
    padded += bytes(mem.get(a, 0) for a in range(s, e))
    padded += b"\x90" * PAD
L_ins = [[] for _ in starts]     # per function: [(norm text, listing address of a direct call's target)]
fi = 0
for a, t in objdump(bytes(padded)):
    while fi + 1 < len(starts) and a >= pstart[fi + 1]:
        fi += 1
    if a < pstart[fi] + (ends[fi] - starts[fi]):
        m = CALL.match(t.split("#")[0].strip())
        tgt = None
        if m:
            t64 = int(m.group(1), 16) & 0xFFFFFFFFFFFFFFFF
            tgt = (t64 - (1 << 64) if t64 >= 1 << 63 else t64) - pstart[fi] + starts[fi]
        L_ins[fi].append((norm(t), tgt))

A = objdump(img, img_off)
NA = [norm(t) for _, t in A]
addr_to_idx = {a: n for n, (a, _) in enumerate(A)}
p = 0
a_of = {}           # listing function index -> A instruction index
for k in range(len(starts)):
    n = len(L_ins[k])
    if n and NA[p:p + n] == [x for x, _ in L_ins[k]]:
        a_of[k] = p
        p += n
if len(a_of) < 100:
    die("only %d listing functions were found in the image" % len(a_of))
a_end = p

# Two functions that differ only in the address a call goes to (fw_cfg_dma_read and fw_cfg_dma_write)
# look alike; when one of them is dead the greedy match gives the live one's place to the first. A direct
# call tells them apart: the image's target must be the function the LISTING's call names. So while a
# call disagrees, hand the place at the image's target to the listing's target, provided the two have
# the same instructions; anything else is a real mismatch and is left for the checks below.
idx_l = {st: k for k, st in enumerate(starts)}
for _ in range(len(starts)):
    inv = {v: k for k, v in a_of.items()}
    changed = False
    for k in sorted(a_of):
        if k not in a_of:
            continue
        base = a_of[k]
        for q, (_, ltgt) in enumerate(L_ins[k]):
            ca = CALL.match(A[base + q][1].split("#")[0].strip())
            if not ca or ltgt not in idx_l:
                continue
            want = idx_l[ltgt]
            tgt_a = int(ca.group(1), 16)
            ai = addr_to_idx.get(tgt_a)
            have = inv.get(ai)
            if have is None or have == want or want in a_of:
                continue
            if [x for x, _ in L_ins[have]] != [x for x, _ in L_ins[want]]:
                continue
            del a_of[have]
            a_of[want] = ai
            inv = {v: kk for kk, v in a_of.items()}
            changed = True
    if not changed:
        break
if [a_of[k] for k in sorted(a_of)] != sorted(a_of.values()):
    die("the located functions are not in the listing's order")
dead = len(starts) - len(a_of)

# ---- step 2: image -> PE in lockstep
B = objdump(pe, pe_hdr)
NB = [norm(t) for _, t in B]


def match_at(i, j):
    return i + K <= a_end and j + K <= len(NB) and NA[i:i + K] == NB[j:j + K]


# KernRift #160 boundary functions (every fn_addr target and the UEFI entry) carry instructions the image
# build has no reason to emit: push rsi/rdi after the callee-saved pushes, movaps saves/restores of
# xmm6-15 at the top of the frame, a larger `sub rsp`/`add rsp`, and loads of incoming stack arguments
# displaced by that growth. They are a per-mode difference like the call_ptr lowering: skip the PE-only
# ones and pair the frame-shifted ones, so the walk stays in lockstep. A compiler without #160 emits none
# of them and the walk is unchanged.
BND_ONLY = re.compile(r'^(push (rsi|rdi)|pop (rdi|rsi)'
                      r'|movaps XMMWORD PTR \[rsp(\+0x[0-9a-f]+)?\],xmm([6-9]|1[0-5])'
                      r'|movaps xmm([6-9]|1[0-5]),XMMWORD PTR \[rsp(\+0x[0-9a-f]+)?\])$')
RSP_IMM = re.compile(r'^(sub|add) rsp,0x[0-9a-f]+$')
RSP_LOAD = re.compile(r'^mov ([a-z0-9]+),QWORD PTR \[rsp\+0x[0-9a-f]+\]$')


def same_but_frame(x, y):
    for rx in (RSP_IMM, RSP_LOAD):
        mx, my = rx.match(x), rx.match(y)
        if mx and my and mx.group(1) == my.group(1):
            return True
    return False


fn_first = set(a_of.values())
pair = {}
pending = None      # first PE-only instruction skipped since the last pair: a function's real start
i = j = resyncs = 0
while i < a_end:
    if j >= len(B):
        die("the PE ran out of code at image 0x%x" % (A[i][0] - img_off))
    if NA[i] == NB[j] or same_but_frame(NA[i], NB[j]):
        pair[i] = pending if (pending is not None and i in fn_first) else j
        pending = None
        i += 1
        j += 1
        continue
    if BND_ONLY.match(NB[j]):
        if pending is None:
            pending = j
        j += 1
        continue
    pending = None
    found = None
    for d in range(1, 2 * W + 1):
        for a in range(0, min(d, W) + 1):
            b = d - a
            if b <= W and match_at(i + a, j + b):
                found = (a, b)
                break
        if found:
            break
    if not found:
        die("no resync at image 0x%x / PE 0x%x: [%s] vs [%s]" % (A[i][0] - img_off, B[j][0] - pe_hdr, A[i][1], B[j][1]))
    i += found[0]
    j += found[1]
    resyncs += 1

# ---- step 3: names and checks
live = sorted(a_of)
start_b = {}
prev = -1
for k in live:
    n = a_of[k]
    if n not in pair:
        die("function %s falls inside a resynced region: it cannot be located in the PE" % labels[k][0])
    off = B[pair[n]][0] - pe_hdr
    if off <= prev:
        die("function %s maps backwards in the PE" % labels[k][0])
    prev = off
    start_b[k] = off
name_of_a = {A[a_of[k]][0] - img_off: labels[k][0] for k in live}
name_of_b = {start_b[k]: labels[k][0] for k in live}
name_of_l = {starts[k]: labels[k][0] for k in live}

calls = 0
for k in live:
    base = a_of[k]
    for q, (_, ltgt) in enumerate(L_ins[k]):
        n = base + q
        ca = CALL.match(A[n][1].split("#")[0].strip())
        if bool(ca) != (ltgt is not None):
            die("%s: a call in one of the listing and the image only (instruction %d)" % (labels[k][0], q))
        if not ca:
            continue
        calls += 1
        want = name_of_l.get(ltgt)
        got_a = name_of_a.get(int(ca.group(1), 16) - img_off)
        if want is None or want != got_a:
            die("%s: a call reaches %s (listing 0x%x) in the listing and %s (image 0x%x) in the image" % (labels[k][0], want, ltgt, got_a, int(ca.group(1), 16) - img_off))
        if n in pair:
            cb = CALL.match(B[pair[n]][1].split("#")[0].strip())
            if not cb:
                die("%s: a call in the image has no call in the PE" % labels[k][0])
            got_b = name_of_b.get(int(cb.group(1), 16) - pe_hdr)
            if got_b != want:
                die("%s: a call reaches %s in the image and %s in the PE" % (labels[k][0], want, got_b))
if calls < 1000:
    die("only %d direct calls were checked: the walk did not read the code" % calls)

with open(out_path, "w") as f:
    f.write("; the UEFI build, located by tools/uefi_listing.py\n")
    offs = [start_b[k] for k in live]
    ends_b = offs[1:] + [len(pe) - pe_hdr]
    for k, s, e in zip(live, offs, ends_b):
        f.write("%s:\n" % labels[k][0])
        a = s
        while a < e:
            chunk = pe[pe_hdr + a:pe_hdr + min(e, a + 16)]
            f.write("  %08x: %s \n" % (a, " ".join("%02x" % c for c in chunk)))
            a += 16
print("functions %d dead %d calls %d resyncs %d" % (len(live), dead, calls, resyncs))
