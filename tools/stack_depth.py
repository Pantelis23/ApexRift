#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# tools/stack_depth.py -- the deepest stack a call can reach, read from the BYTES of a KernRift
# `--emit=asm` listing.
#
# usage: stack_depth.py <listing.s> <root> [<root> ...] [--prefix <fn> ...] [--irq <fn> ...]
#                       [--indirect <fn>=<target>[,<target>...] ...] [--expect <fn>=<callee> ...]
#                       [--cap N] [--fn-cap N] [--transient] [--dropped]
#   --prefix    the fixed chain of callers above the roots (the gate stub and the dispatcher): their
#               frames are added once, with the CPU's 40-byte interrupt frame
#   --irq       the IRQ entry stubs: the deepest one is added on top, with its own 40-byte CPU frame
#   --indirect  what a function's indirect call (`call *reg`, KernRift's call_ptr) can reach; the
#               targets are followed like direct callees. An indirect call in a reachable function
#               that is not declared is reported (`undeclared <fn>`) and fails the run. A declared
#               caller with no targets (`<fn>=`) is the indirect call accepted and not followed.
#   --expect    a direct call the graph must contain (`missing-edge <fn>=<callee>` and exit 1 if not):
#               the row pins calls a line-based reader lost (fb_fill's backward call to fb_rect), so a
#               scanner that drops edges cannot pass quietly
#   --transient add, to every frame, the largest `sub imm, rsp` anywhere in the function other than the
#               prologue's own (B7). The UEFI build lowers every call_ptr to the Microsoft x64 ABI:
#               `sub rsp, 0x20 ; call ; add rsp, 0x20` around it (32 bytes of shadow space, more for
#               overflow arguments), wherever the call sits, so it can be a second call whose
#               callee's frame lands 32 bytes lower. One transient is live at a time, so the maximum
#               is a sound upper bound. The multiboot listing is read without it (its numbers are
#               the B3-B6 ones); the UEFI listing (tools/uefi_listing.py) is read with it.
#   --dropped   list every raw-scan hit the IN SYNC rule dropped (`dropped-call <fn> <addr> <callee>
#               in <insn-addr> <insn>`, `dropped-ind <fn> <addr> in <insn-addr> <insn>`); the totals
#               line `dropped <calls> <indirect>` is printed always
#
# WHY BYTES (B3 fix round 3, Fable re-review 2, I4). The listing is not a disassembly: most
# instructions are printed as raw bytes, one or two per line, with no mnemonic, so a line-by-line
# reader never sees `call rax` (`ff` and `d0` on two lines) and loses `call rel32`s that the printer
# split. The bytes are NOT quite complete: the printer drops some (393 on the B3 kernel, most the byte
# after an `f0` lock-prefix line), and they are zero-filled here. So this rebuilds the code bytes from
# every `addr: bytes` line, COUNTS THE HOLES (`holes <n>`), and fails when a hole could hide what the
# depth rests on: one within the 4 bytes after an `e8` (a call's rel32), or one in the prologue of a
# reachable function (where the frame's pushes and `sub rsp` are read). Then:
#   - DIRECT EDGES by a byte scan: every `e8` in a function's range whose rel32 lands exactly on a
#     function start is an edge. A sound over-approximation: every real direct call is found (every
#     real call targets a function start; checked), and a stray `e8` inside an immediate can only add
#     an edge, which deepens the answer -- or closes a false CYCLE, which the row cannot accept (a
#     ModRM `e8` of `mov rax, r13` before an `e9` jmp made bd_raw_read -> fsck_walk_inode on the
#     phone-run merge). So a hit the decode PROVES is not an instruction start is dropped: IN SYNC.
#   - INDIRECT CALLS twice: by objdump (any `call*` or `lcall*` mnemonic with a `*` operand, read past prefix
#     words, so `rex.W call *(%rax)` and `lcall *(%rsp)` count), and by a raw byte scan for `ff d0..d7` / `41 ff d0..d7`
#     (`call reg`), which a decode that lost sync cannot swallow. Either one marks the function; a
#     false positive (data that happens to hold those bytes) is declared like any other: `<fn>=`.
#     A raw hit the decode PROVES is inside another instruction is dropped (IN SYNC): `ff d2` in a
#     lea's rip displacement, `ff d0` in a direct call's rel32 (the old disp_bytes rule, now a case).
#   - FRAMES by objdump over the same bytes, after checking that every function
#     start is an instruction boundary of the decode (else the decode is not trusted: exit 1).
#     frame = 8 (return address) + 8 per `push` before the function's first `call` + the `sub rsp`
#     before it. Pushes an inline asm block pops again before the first call are counted too: safe.
#
# IN SYNC: WHEN A RAW HIT IS DROPPED (phone-run merge fix; review round 1). A hit at byte b of function f (an
# `e8` whose rel32 lands on a function start, or an `ff d0..d7`) is dropped only when ALL of these hold;
# otherwise it stands, as before:
#   (1) f's start is an instruction start of the decode -- already a precondition of the whole run (the
#       untrusted-decode check above exits 1 otherwise). objdump's decode is ONE linear sweep, so with
#       every function start a boundary it tiles each [start, end) exactly: tiling needs no check of its
#       own. An instruction ends where the next one starts (not at the bytes on its line: objdump wraps).
#   (2) b is STRICTLY inside a decoded instruction I (I.start < b < I.end), so b is not where I starts.
#   (3) no hole in [f's start, I.end): every byte the sweep read to reach and size I is a real byte, not
#       a zero the tool put in for a dropped one (a zero can change an instruction's length and shift
#       every boundary after it).
#   (4) f's decode is trusted. f is UNTRUSTED when any of these holds:
#       - an instruction in f is `(bad)` or `.byte 0xNN` (bytes objdump could not size);
#       - a prefix is printed as an instruction of its own (`48` before `66 90` shows as `rex.W` then
#         `xchg`; the CPU reads one 3-byte instruction);
#       - objdump's default (AMD64) decode and its `-M intel64` decode put an instruction start inside f
#         at different places. AMD64 sizes `66 e8` / `66 e9` / `66 0f 8x` as rel16 branches, while an
#         Intel CPU ignores the 66 and reads rel32. ApexRift runs on both, so only a byte that BOTH
#         decodes place strictly inside an instruction can be dropped;
#       - a direct branch (jmp, jcc, call, loop, xbegin) lands inside f OFF an instruction start. The
#         branch may be in f or in any other function with no (bad); a function with (bad) may be data,
#         and its "branches" are noise;
#       - an indirect jmp exists in ANY function with no (bad). This untrusts EVERY function, because its
#         targets are boundaries nobody witnesses (there are none in the kernel; jump tables would turn
#         every hit back on).
#       KernRift puts no data in a function's range. The data follows the last function, which is where
#       (bad) appears: `main` in the multiboot listing, `cmd_bootfstest` in the UEFI one. Linear decoding of
#       real code from a real boundary yields exactly the real boundaries, so a desync can only begin at a
#       hole (3) or at a non-code byte. (4) CHECKS that assumption instead of trusting it. A data island
#       that desyncs the sweep leaves a (bad) or .byte, a lone prefix, a decoder disagreement, or a branch
#       target off the boundaries. The exception is code after the island that NO direct branch reaches.
#       STILL UNCOVERED (residual assumptions, none of which KernRift emits):
#       - such code entered by a computed push/ret;
#       - an inline-data-after-call idiom, where a callee returns past bytes placed after its call;
#       - a call_ptr aimed at an address that is not a function label;
#       - an instruction both objdump modes size alike but some CPU sizes otherwise.
#   (5) for an `e8`, I is not itself a call. Any mnemonic starting with `call` or `lcall` keeps the hit, so a
#       prefixed `cs call` or a `callw` keeps its e8. For an `ff dX` there is no such exception: an ff
#       inside a decoded indirect call (`cs call *%rdx`) is dropped from the raw scan, because the objdump
#       pass has already marked the function from that same decoded call. It reads the mnemonic past the
#       prefix words, and it is the same decode under the same trust.
# Under (1)-(4) the instruction starts the decode gives inside [start, I.end) are the CPU's, so b, strictly
# inside I, is never one: no real call starts there, and dropping the hit loses no real edge and no real
# `call reg`. Every condition is proved live on a synthetic listing in test.sh (S-UISTACK) and is a mutant in
# tools/mutate_ui.sh. Two are not mutants, because each is equivalent: `ia < b` (a hit AT a start is an
# e8 = call or ff d0..d7 = call *reg, which the decode marks anyway), and the right-hand `b < insn_end[ia]`
# (bisect makes it true).
#
# The deepest path from each root through the call graph, plus the prefix and the deepest IRQ, is the
# worst stack the roots can reach (interrupt gates clear IF, so IRQs do not nest). A recursive cycle
# is reported (`cycle <fn>`) and counted once.
#
# Output: `depth <root> <bytes> via <fn>:<frame> ...`, `prefix ...`, `irq ...`, `frame <fn> <bytes>`
# for each reachable function over --fn-cap, `indirect <fn> -> <targets>`, `undeclared <fn>`,
# `cycle <fn>`, `dropped <calls> <indirect>`, `reachable <n>`, `worst <bytes>`. Exit 1 if worst > --cap, a reachable frame >
# --fn-cap, an undeclared indirect call, a missing function, an untrusted decode, or a hole after an
# `e8` or in a reachable prologue -- the start through the frame's `sub rsp`, or through the first call
# when there is none (`hole-call <fn> <addr>`, `hole-prologue <fn> <addr>`).
import bisect, re, subprocess, sys, tempfile, os

args = sys.argv[1:]
if not args:
    print("usage: stack_depth.py <listing.s> <root>... [--prefix fn...] [--irq fn...] "
          "[--indirect fn=t,t...] [--cap N] [--fn-cap N]")
    sys.exit(2)
path = args.pop(0)
roots, irqs, prefix, cap, fncap, mode = [], [], [], None, None, "root"
declared = {}
expects = []
transient = False
show_dropped = False
while args:
    a = args.pop(0)
    if a == "--irq": mode = "irq"; continue
    if a == "--prefix": mode = "prefix"; continue
    if a == "--indirect": mode = "indirect"; continue
    if a == "--expect": mode = "expect"; continue
    if a == "--cap": cap = int(args.pop(0)); continue
    if a == "--fn-cap": fncap = int(args.pop(0)); continue
    if a == "--transient": transient = True; continue
    if a == "--dropped": show_dropped = True; continue
    if mode == "indirect":
        f, _, ts = a.partition("=")
        declared[f] = [t for t in ts.split(",") if t]
        continue
    if mode == "expect":
        expects.append(tuple(a.split("=", 1)))
        continue
    {"irq": irqs, "prefix": prefix}.get(mode, roots).append(a)

LABEL = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*):$')
BYTES = re.compile(r'^\s+([0-9a-f]{8}):\s+((?:[0-9a-f]{2} ?)+)')
mem = {}
labels = []
cur = None
for line in open(path, errors="replace"):
    m = LABEL.match(line.rstrip("\n"))
    if m:
        cur = [m.group(1), None]
        labels.append(cur)
        continue
    m = BYTES.match(line)
    if not m:
        continue
    a = int(m.group(1), 16)
    if cur is not None and cur[1] is None:
        cur[1] = a
    for k, b in enumerate(m.group(2).split()):
        mem[a + k] = int(b, 16)
labels = [l for l in labels if l[1] is not None]
bad = False
if not mem or not labels:
    print("no code read from %s" % path)
    sys.exit(1)
hi = max(mem) + 1
blob = bytearray(hi)
for a, b in mem.items():
    blob[a] = b
starts = sorted(l[1] for l in labels)
holes = sorted(a for a in range(starts[0] if labels else 0, hi) if a not in mem)
hole_set = set(holes)
name_at = {l[1]: l[0] for l in labels}
end_of = {s: (starts[i + 1] if i + 1 < len(starts) else hi) for i, s in enumerate(starts)}

# the decode: objdump over the whole image, then a boundary check at every function start
with tempfile.NamedTemporaryFile(delete=False) as tf:
    tf.write(blob)
    binp = tf.name
try:
    dis = subprocess.run(["objdump", "-D", "-b", "binary", "-mi386:x86-64", binp],
                         capture_output=True, text=True, check=True).stdout
    # the same bytes as an Intel CPU sizes them (IN SYNC condition 4): objdump's default follows AMD64, where
    # 66 shortens a near call/jmp/jcc to rel16; Intel ignores the 66 and reads rel32
    dis_intel = subprocess.run(["objdump", "-D", "-b", "binary", "-mi386:x86-64", "-M", "intel64", binp],
                               capture_output=True, text=True, check=True).stdout
finally:
    os.unlink(binp)
INSN = re.compile(r'^\s*([0-9a-f]+):\t((?:[0-9a-f]{2} )+)\s*\t(.*)$')
insns = []
for line in dis.split("\n"):
    m = INSN.match(line)
    if m:
        insns.append((int(m.group(1), 16), m.group(3).strip()))
insn_at = {a for a, _ in insns}
intel_at = set()
for line in dis_intel.split("\n"):
    m = INSN.match(line)
    if m:
        intel_at.add(int(m.group(1), 16))
# one linear sweep, so instruction k ends where k+1 starts (objdump wraps a long instruction's bytes onto a
# continuation line with no mnemonic, which INSN skips: the byte count on the line is not the length)
insn_starts = [a for a, _ in insns]
insn_end = {a: (insn_starts[k + 1] if k + 1 < len(insn_starts) else hi) for k, a in enumerate(insn_starts)}
PREFIXES = {"cs", "ds", "es", "ss", "fs", "gs", "data16", "addr32", "lock", "rep", "repz", "repnz",
            "repe", "repne", "notrack", "bnd", "xacquire", "xrelease"}
def mnemonic(text):
    """(mnemonic, operand) of an objdump instruction text, prefix words skipped (`cs call *%rdx`)"""
    w = text.split()
    k = 0
    while k < len(w) and (w[k] in PREFIXES or w[k].startswith("rex")):
        k += 1
    if k >= len(w):
        return "", ""
    return w[k].split(",")[0], (w[k + 1] if k + 1 < len(w) else "")
BRANCH = re.compile(r'^(j[a-z]+|call|loop[a-z]*|xbegin)$')
def is_call(mn, text):
    # call, callw (66 e8: rel16 on AMD64), callq, and the far indirect call objdump spells lcall (ff /3:
    # `lcall *(%rsp)`), which the raw ff d0..d7 scan cannot see either
    return mn.startswith(("call", "lcall"))
untrusted = [name_at[s] for s in starts if s not in insn_at]
if untrusted:
    print("untrusted decode: function starts not on an instruction boundary: %s" % " ".join(untrusted[:8]))
    bad = True

# IS EACH FUNCTION'S DECODE IN SYNC? (IN SYNC in the header, condition 4) A function is trusted unless an
# instruction in it is `(bad)` / `.byte` or a prefix printed alone, the AMD64 and Intel decodes put an
# instruction start in it at different places, or a direct branch (jmp, jcc, call, loop, xbegin) lands inside
# it OFF an instruction start. The branches are read from EVERY function with no (bad) in it, so a jump from
# another function counts too (a function with (bad) may be data, and its "branches" noise). An indirect jmp
# in any function with no (bad) untrusts EVERY function: its targets are boundaries no one witnesses.
sync_of = {s: True for s in starts}
has_bad = {s: False for s in starts}
branches = []
ijmp_in = []
for ia, text in insns:
    k = bisect.bisect_right(starts, ia) - 1
    if k < 0:
        continue
    fs = starts[k]
    mn, opnd = mnemonic(text)
    if "(bad)" in text or mn.startswith(".byte"):
        has_bad[fs] = True
        sync_of[fs] = False
    elif mn in ("jmp", "ljmp") and "*" in text:
        ijmp_in.append(fs)
    elif mn == "":
        sync_of[fs] = False         # a prefix printed alone (`rex.W`): objdump and the CPU split it differently
    elif BRANCH.match(mn) and re.match(r'^0x[0-9a-f]+$', opnd):
        branches.append((fs, int(opnd, 16)))
for fs, t in branches:
    if has_bad[fs] or t in insn_at:
        continue
    k = bisect.bisect_right(starts, t) - 1
    if k >= 0 and t < end_of[starts[k]]:
        sync_of[starts[k]] = False
for a in insn_at ^ intel_at:
    k = bisect.bisect_right(starts, a) - 1
    if k >= 0:
        sync_of[starts[k]] = False
if any(not has_bad[fs] for fs in ijmp_in):
    for fs in starts:
        sync_of[fs] = False

funcs = {}
idx = 0
for s in starts:
    e = end_of[s]
    f = {"name": name_at[s], "pushes": 0, "sub": 0, "indirect": False, "callees": set(),
         "first_call": e, "prologue_end": None, "hole_calls": [],
         "dropped_calls": [], "dropped_ind": []}
    while idx < len(insns) and insns[idx][0] < s:
        idx += 1
    j = idx
    before_call = True
    seen_sub = False
    pro_sub_at = None
    other_sub = 0
    while j < len(insns) and insns[j][0] < e:
        text = insns[j][1]
        op = mnemonic(text)[0]          # prefix words skipped: `rex.W call *(%rax)` is a call
        if is_call(op, text):
            if before_call:
                f["first_call"] = insns[j][0]
            before_call = False
            if "*" in text:
                f["indirect"] = True
        elif before_call and op == "push":
            f["pushes"] += 1
        elif before_call and not seen_sub and op == "sub":
            m = re.match(r'sub\s+\$0x([0-9a-f]+),%rsp$', text)
            if m:
                f["sub"] = int(m.group(1), 16)
                seen_sub = True
                pro_sub_at = insns[j][0]
                # the prologue ends with the frame's sub rsp: its end is the next instruction
                f["prologue_end"] = insns[j + 1][0] if j + 1 < len(insns) else e
        if op == "sub" and insns[j][0] != pro_sub_at:
            m = re.match(r'sub\s+\$0x([0-9a-f]+),%rsp$', text)
            if m:
                other_sub = max(other_sub, int(m.group(1), 16))
        j += 1
    sync = sync_of[s]
    k = bisect.bisect_left(holes, s)
    first_hole = holes[k] if k < len(holes) and holes[k] < e else e
    fi = insn_starts[idx:j]
    def inside(b, keep):
        """the instruction b sits strictly inside, when the decode is proved in sync there and the
        instruction is not one `keep` names (else None: the raw hit stands)"""
        if not sync:
            return None
        k = bisect.bisect_right(fi, b) - 1
        if k < 0:
            return None
        ia = fi[k]
        if not (ia < b < insn_end[ia]) or insn_end[ia] > first_hole:
            return None
        text = insns[idx + k][1]
        mn, _ = mnemonic(text)
        if keep is not None and keep(mn, text):
            return None
        return ia
    for i in range(s, e - 1):
        if blob[i] == 0xFF and 0xD0 <= blob[i + 1] <= 0xD7:
            # call reg (with or without a 41 REX prefix before it) -- unless the ff is inside an instruction: an
            # immediate, a displacement, a direct call's rel32, or an indirect call, which the objdump pass above
            # has already marked from the same decode (`cs call *%rdx` is a call there too)
            if inside(i, None) is None:
                f["indirect"] = True
            else:
                f["dropped_ind"].append(i)
    for i in range(s, e):
        if blob[i] == 0xE8 and any(i + k in hole_set for k in range(1, 5)):
            f["hole_calls"].append(i)
    for i in range(s, max(s, e - 4)):
        if blob[i] == 0xE8:
            t = i + 5 + int.from_bytes(blob[i + 1:i + 5], "little", signed=True)
            if t in name_at:
                # a direct call -- unless the e8 is inside an instruction that is not itself a call (a ModRM,
                # an immediate, a displacement): a prefixed call (`cs call`) keeps its edge
                if inside(i, is_call) is None:
                    f["callees"].add(name_at[t])
                else:
                    f["dropped_calls"].append((i, name_at[t]))
    f["sync"] = sync
    f["frame"] = 8 + 8 * f["pushes"] + f["sub"] + (other_sub if transient else 0)
    funcs[f["name"]] = f
for fn, callee in expects:
    if fn not in funcs or callee not in funcs[fn]["callees"]:
        print("missing-edge %s=%s" % (fn, callee)); bad = True
for fn, ts in declared.items():
    if fn not in funcs:
        print("missing %s (declared indirect caller)" % fn); bad = True; continue
    for t in ts:
        if t not in funcs:
            print("missing %s (declared indirect target of %s)" % (t, fn)); bad = True
        else:
            funcs[fn]["callees"].add(t)

memo, cycles, reach = {}, set(), set()
def deepest(name, stack):
    if name in memo:
        return memo[name]
    if name in stack:
        cycles.add(name)
        return (0, [])
    f = funcs[name]
    reach.add(name)
    best = (0, [])
    for c in sorted(f["callees"]):
        d = deepest(c, stack | {name})
        if d[0] > best[0]:
            best = d
    r = (f["frame"] + best[0], [name] + best[1])
    memo[name] = r
    return r

def via(p):
    return " ".join("%s:%d" % (n, funcs[n]["frame"]) for n in p)

sys.setrecursionlimit(100000)
worst = 0
for r in roots:
    if r not in funcs:
        print("missing %s" % r); bad = True; continue
    d, p = deepest(r, frozenset())
    print("depth %s %d via %s" % (r, d, via(p)))
    worst = max(worst, d)
if prefix:
    pre = 40
    for n in prefix:
        if n not in funcs:
            print("missing %s" % n); bad = True; continue
        pre += funcs[n]["frame"]
    print("prefix %d via cpu:40 %s" % (pre, via([n for n in prefix if n in funcs])))
    worst += pre
irq_best = (0, [])
for r in irqs:
    if r not in funcs:
        print("missing %s" % r); bad = True; continue
    d = deepest(r, frozenset())
    if d[0] > irq_best[0]:
        irq_best = d
if irqs:
    irq_best = (irq_best[0] + 40, irq_best[1])
    print("irq %d via cpu:40 %s" % (irq_best[0], via(irq_best[1])))
worst += irq_best[0]
for n in sorted(reach):
    if fncap is not None and funcs[n]["frame"] > fncap:
        print("frame %s %d" % (n, funcs[n]["frame"])); bad = True
    if funcs[n]["indirect"]:
        if n in declared:
            print("indirect %s -> %s" % (n, ",".join(declared[n])))
        else:
            print("undeclared %s" % n); bad = True
for n in sorted(reach):
    st = [a for a, nm in name_at.items() if nm == n][0]
    for a in funcs[n]["hole_calls"]:
        print("hole-call %s 0x%x" % (n, a)); bad = True
    pe = funcs[n]["prologue_end"] or funcs[n]["first_call"]
    ph = [a for a in holes if st <= a < pe] if holes else []
    if ph:
        print("hole-prologue %s 0x%x" % (n, ph[0])); bad = True
for n in sorted(cycles):
    print("cycle %s" % n)
insn_text = dict(insns)
nd_c = nd_i = 0
for n in sorted(funcs):
    for a, c in funcs[n]["dropped_calls"]:
        nd_c += 1
        if show_dropped:
            ia = insn_starts[bisect.bisect_right(insn_starts, a) - 1]
            print("dropped-call %s 0x%x %s in 0x%x %s" % (n, a, c, ia, insn_text[ia]))
    for a in funcs[n]["dropped_ind"]:
        nd_i += 1
        if show_dropped:
            ia = insn_starts[bisect.bisect_right(insn_starts, a) - 1]
            print("dropped-ind %s 0x%x in 0x%x %s" % (n, a, ia, insn_text[ia]))
print("dropped %d %d" % (nd_c, nd_i))
print("holes %d" % len(holes))
print("reachable %d" % len(reach))
print("worst %d" % worst)
if cap is not None and worst > cap:
    bad = True
sys.exit(1 if bad else 0)
