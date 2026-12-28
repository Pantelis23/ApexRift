#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# tools/perf_report.py -- read a `perf dump` stream and say where the time went.
#
# usage: perf_report.py <dump.bin> [--arx <prog.arx> --asm <prog.s>] [--top N] [--check]
#   dump.bin  what `perf dump` wrote to port 0xE9 (QEMU: -debugcon file:dump.bin)
#   prog.arx  the program that ran (to map sampled RIPs to its functions) ...
#   prog.s    ... and `krc --emit=asm` of the SAME source: every function's label and bytes
#   --top N   how many functions to list (default 30)
#   --check   print only the consistency line the gate reads (the histogram sums), then exit
#
# THE STREAM (arch/x86_64/perf_x86.kr, perf_dump): u64 words, little-endian. The magic word, then
# sections of [tag][count][count words]: PHDR, PYSC (17 x [n, cycles]), PALOC, PTRCE, PSMPL, END.
#
# MAPPING A RIP TO A FUNCTION. An ARX carries no symbols, and `--emit=asm` keeps functions the
# container drops (nothing calls them), so the listing's addresses do not carry over. Each listing
# function's instructions, with every ADDRESS blanked (rip displacements, call and jump targets) and
# every other number kept, are matched whole at the container code's next unmatched instruction --
# the first step of tools/uefi_listing.py, which does the same for the kernel's PE. A function that
# does not match is dead. Two functions differing only in a call target are told apart by the call.
#
# A SAMPLE RIGHT AFTER `int 0x80` IS KERNEL TIME. The gate clears IF for the whole service, so a
# timer interrupt that fell inside a syscall is taken at the first user instruction after the trap.
# Those samples are counted apart (`after int 0x80`), and their share is a second, independent
# estimate of the kernel's share to set beside the rdtsc accounting.
import bisect
import os
import re
import struct
import subprocess
import sys
import tempfile

SLOT = ["bad_number", "con_write", "f_open", "f_read", "f_write", "f_close", "f_size", "mem_alloc",
        "mem_free", "proc_exit", "cmdline", "time_ns", "progname", "ui_13", "ui_14", "ui_15", "ui_16"]
HDR = ["version", "tsc_hz", "run_cyc", "img_base", "img_len", "prof_hz", "heap_lo", "heap_span",
       "trace_n", "trace_lost", "smp_n", "smp_lost", "smp_kernel", "digest", "run_ticks", "clk_ovh",
       "trap_int80", "trap_syscall", "trap_loop", "arena_peak"]
ALOC = ["alloc_n", "alloc_cyc", "fit_cyc", "poison_cyc", "poison_bytes", "coal_n", "coal_cyc",
        "peak_cyc", "req_bytes"]


def die(msg):
    print("perf_report: " + msg)
    sys.exit(1)


def tag(s):
    return int.from_bytes(s.encode().ljust(8, b"\0"), "little")


def read_dump(path):
    d = open(path, "rb").read()
    if len(d) < 8 or d[:8] != b"APKPREF1":
        die("%s is not a perf dump (no APKPREF1 magic)" % path)
    w = struct.unpack_from("<%dQ" % (len(d) // 8), d)
    i, sec = 1, {}
    while i + 2 <= len(w):
        t, n = w[i], w[i + 1]
        if i + 2 + n > len(w):
            die("section %x runs past the end of the dump" % t)
        sec[t] = w[i + 2:i + 2 + n]
        i += 2 + n
        if t == tag("END"):
            break
    for need in ("PHDR", "PYSC", "PALOC", "END"):
        if tag(need) not in sec:
            die("the dump has no %s section (truncated?)" % need)
    return sec


# ---- the symbol map ----------------------------------------------------------------------------
LABEL = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*):$')
BYTES = re.compile(r'^\s+([0-9a-f]{8}):\s+((?:[0-9a-f]{2} ?)+)')
CALL = re.compile(r'^call\s+0x([0-9a-f]+)$')


def norm(t):
    t = re.sub(r'\s+', " ", t.split("#")[0].strip())
    t = re.sub(r'rip\+0x[0-9a-f]+', "rip+N", t)
    return re.sub(r'^(call|jmp|j[a-z]+) 0x[0-9a-f]+$', r'\1 N', t)


def objdump(blob):
    with tempfile.NamedTemporaryFile(delete=False) as tf:
        tf.write(blob)
        tmp = tf.name
    try:
        out = subprocess.run(["objdump", "-D", "-b", "binary", "-mi386:x86-64", "-M", "intel", tmp],
                             capture_output=True, check=True).stdout.decode(errors="replace")
    finally:
        os.unlink(tmp)
    res = []
    for ln in out.split("\n"):
        p = ln.split("\t")
        if len(p) >= 3 and re.match(r'^\s*[0-9a-f]+:$', p[0]):
            res.append((int(p[0].strip()[:-1], 16), p[2].strip()))
    return res


def arx_code(path):
    """(code bytes, memory offset of the code) of the container's executable segment."""
    d = open(path, "rb").read()
    if d[:4] != b"\x7fARX":
        die("%s is not an ARX container" % path)
    tabcount = struct.unpack_from("<H", d, 12)[0]
    taboff = struct.unpack_from("<Q", d, 16)[0]
    for i in range(tabcount):
        kind, _, off, size = struct.unpack_from("<IIQQ", d, taboff + i * 24)
        if kind != 1:
            continue
        for j in range(size // 40):
            fo, mo, fs, ms, fl, _ = struct.unpack_from("<QQQQII", d, off + j * 40)
            if fl & 4:                       # X
                return d[fo:fo + fs], mo
    die("%s has no executable segment" % path)


def symbol_map(arx_path, asm_path):
    """[(image offset, name)] sorted, one per live function, and the count of dead ones."""
    labels, mem = [], {}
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
    if len(labels) < 3:
        die("only %d labels read from %s" % (len(labels), asm_path))
    starts = [l[1] for l in labels]
    ends = starts[1:] + [max(mem) + 1]
    PAD = 16
    padded, pstart = bytearray(), []
    for s, e in zip(starts, ends):
        pstart.append(len(padded))
        padded += bytes(mem.get(a, 0) for a in range(s, e))
        padded += b"\x90" * PAD
    L = [[] for _ in starts]
    fi = 0
    for a, t in objdump(bytes(padded)):
        while fi + 1 < len(starts) and a >= pstart[fi + 1]:
            fi += 1
        if a < pstart[fi] + (ends[fi] - starts[fi]):
            m = CALL.match(t.split("#")[0].strip())
            tgt = None
            if m:
                t64 = int(m.group(1), 16)
                tgt = t64 - pstart[fi] + starts[fi]
            L[fi].append((norm(t), tgt))
    code, memoff = arx_code(arx_path)
    A = objdump(code)
    NA = [norm(t) for _, t in A]
    addr_to_idx = {a: n for n, (a, _) in enumerate(A)}
    p, a_of = 0, {}
    for k in range(len(starts)):
        n = len(L[k])
        if n and NA[p:p + n] == [x for x, _ in L[k]]:
            a_of[k] = p
            p += n
    if not a_of:
        die("no listing function was found in %s" % arx_path)
    # the call-target disambiguation of tools/uefi_listing.py
    idx_l = {st: k for k, st in enumerate(starts)}
    for _ in range(len(starts)):
        inv = {v: k for k, v in a_of.items()}
        changed = False
        for k in sorted(a_of):
            if k not in a_of:
                continue
            base = a_of[k]
            for q, (_, ltgt) in enumerate(L[k]):
                ca = CALL.match(A[base + q][1].split("#")[0].strip())
                if not ca or ltgt not in idx_l:
                    continue
                want = idx_l[ltgt]
                ai = addr_to_idx.get(int(ca.group(1), 16))
                have = inv.get(ai)
                if have is None or have == want or want in a_of:
                    continue
                if [x for x, _ in L[have]] != [x for x, _ in L[want]]:
                    continue
                del a_of[have]
                a_of[want] = ai
                inv = {v: kk for kk, v in a_of.items()}
                changed = True
        if not changed:
            break
    # [start, end) per function: end is the byte after its last matched instruction, so a RIP in a
    # gap between functions (padding, data) maps to nothing rather than to the function before it
    def end_of(k):
        j = a_of[k] + len(L[k])
        return A[j][0] if j < len(A) else len(code)
    syms = sorted((A[i][0] + memoff, end_of(k) + memoff, labels[k][0]) for k, i in a_of.items())
    return syms, len(starts) - len(a_of), code, memoff


def main():
    args = sys.argv[1:]
    if not args or args[0].startswith("-"):
        print("usage: perf_report.py <dump.bin> [--arx <prog.arx> --asm <prog.s>] [--top N] [--check]")
        sys.exit(2)
    path = args.pop(0)
    arx = asm = None
    top, check = 30, False
    while args:
        a = args.pop(0)
        if a == "--arx":
            arx = args.pop(0)
        elif a == "--asm":
            asm = args.pop(0)
        elif a == "--top":
            top = int(args.pop(0))
        elif a == "--check":
            check = True
        else:
            die("unknown argument " + a)
    sec = read_dump(path)
    h = dict(zip(HDR, sec[tag("PHDR")]))
    # Before --check as well: a v1 dump's samples are [rip, caller] pairs, and reading them as one
    # rip each would count every caller as a second sample, silently.
    if h["version"] != 2:
        die("dump format version %d; this reader takes 2 (one rip per sample)" % h["version"])
    sc = sec[tag("PYSC")]
    al = dict(zip(ALOC, sec[tag("PALOC")]))
    n = [sc[2 * i] for i in range(17)]
    cy = [sc[2 * i + 1] for i in range(17)]
    if check:
        # THE HISTOGRAM IS THE SYSCALLS, not a sample of them: its slots must sum to the count the
        # kernel's own ring-3 counter printed, which the gate compares.
        kv = [("hist_sum", sum(n)), ("alloc_slot", n[7]), ("free_slot", n[8]),
              ("hist_cyc", sum(cy)), ("conw_cyc", cy[1]), ("alloc_slot_cyc", cy[7]), ("free_slot_cyc", cy[8]), ("bad_slot_cyc", cy[0])]
        kv += [(k, al[k]) for k in ALOC]
        kv += [(k, h[k]) for k in ("trace_n", "trace_lost", "smp_n", "smp_lost", "smp_kernel", "run_cyc",
                                   "run_ticks", "tsc_hz", "prof_hz", "trap_int80", "trap_syscall", "trap_loop")]
        print("PERF_CHECK " + " ".join("%s=%d" % x for x in kv))
        return
    hz = h["tsc_hz"] or 1
    run = h["run_cyc"]

    def ms(c):
        return 1000.0 * c / hz

    def pct(c):
        return 100.0 * c / run if run else 0.0

    print("run: %d cycles = %.1f ms at %.3f GHz (TSC, calibrated against the PIT)" % (run, ms(run), hz / 1e9))
    rt = h["trap_int80"]
    print("trap round trip (perf trapbench, null call from ring 3): int 0x80 %d cyc, SYSCALL %d cyc, loop %d cyc"
          % (rt, h["trap_syscall"], h["trap_loop"]))
    print()
    print("| # | syscall | count | handler cycles | per call | handler %% of run | + trap %% of run |")
    print("|---|---|---|---|---|---|---|")
    tn = tcy = 0
    for i in range(17):
        if n[i] == 0:
            continue
        tn += n[i]
        tcy += cy[i]
        print("| %d | %s | %d | %d | %d | %.2f | %.2f |" % (i, SLOT[i], n[i], cy[i], cy[i] // n[i], pct(cy[i]),
                                                      pct(cy[i] + n[i] * rt)))
    print("| | total | %d | %d | | %.2f | %.2f |" % (tn, tcy, pct(tcy), pct(tcy + tn * rt)))
    print()
    print("allocator (arena_alloc, %d calls): %d cyc = %.2f%% of run" % (al["alloc_n"], al["alloc_cyc"], pct(al["alloc_cyc"])))
    for k in ("fit_cyc", "poison_cyc", "coal_cyc", "peak_cyc"):
        print("  %-11s %14d cyc  %6.2f%% of run  %6.2f%% of alloc" % (k, al[k], pct(al[k]),
              100.0 * al[k] / al["alloc_cyc"] if al["alloc_cyc"] else 0))
    print("  poisoned %d bytes, %d coalesce sweeps, arena peak %d bytes" % (al["poison_bytes"], al["coal_n"], h["arena_peak"]))
    kern = tcy + tn * rt
    print()
    print("kernel (handlers + %d traps x %d cyc): %d cyc = %.2f%%; user (the rest): %d cyc = %.2f%%"
          % (tn, rt, kern, pct(kern), run - kern, 100 - pct(kern)))
    smp = sec.get(tag("PSMPL"), ())
    print("samples: %d at %d Hz (lost %d, kernel-mode %d)" % (len(smp), h["prof_hz"], h["smp_lost"], h["smp_kernel"]))
    if not smp or not arx or not asm:
        return
    syms, dead, code, memoff = symbol_map(arx, asm)
    base = h["img_base"]
    starts = [s for s, _, _ in syms]
    def name_of(rip):
        off = rip - base
        k = bisect.bisect_right(starts, off) - 1
        if k < 0 or off >= syms[k][1]:
            return None
        return syms[k][2]

    counts, after_trap, outside = {}, 0, 0
    for rip in smp:
        nm = name_of(rip)
        if nm is None:
            outside += 1
            continue
        co = rip - base - memoff
        if co >= 2 and code[co - 2] == 0xCD and code[co - 1] == 0x80:
            after_trap += 1
        counts[nm] = counts.get(nm, 0) + 1
    tot = len(smp)
    print("symbols: %d live functions mapped (%d dead in the listing); %d samples outside the image"
          % (len(syms), dead, outside))
    print("samples right after int 0x80 (time spent in the kernel): %d = %.1f%%" % (after_trap, 100.0 * after_trap / tot))
    print()
    print("| rank | function | samples | % of samples |")
    print("|---|---|---|---|")
    for r, (name, c) in enumerate(sorted(counts.items(), key=lambda x: (-x[1], x[0]))[:top], 1):
        print("| %d | %s | %d | %.1f |" % (r, name, c, 100.0 * c / tot))


if __name__ == "__main__":
    main()
