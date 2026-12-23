#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Pin how begonia wires the phone-observability pieces (phone-observe plan).

WHY A SOURCE CHECKER. The pieces themselves are proven under QEMU: the bounded
push loop by tests/fixtures/a64_obs_witness.kr, the service hooks by the arm64
preempt and remote-program harnesses. What no desktop harness can run is the
handset kernel that connects them -- boards/begonia/begonia.kr only runs on the
phone. So the connection is pinned here, as text, and each rule has a mutant in
tools/mutate_phobs.sh that must turn it red. Only the handset proves the
behaviour (the plan's USER STOPs); this proves the wiring did not drift.

Rows, Task 4 (F1, the flush during a run):
  W1  beg_prog_init registers the flush hook
  W2  beg_launch flushes after running... and before either launch
  W3  beg_tx_push and beg_tx_flush_all are gated on DTR
  W4  beg_run_remote flushes its "on core" line
  W19 the hook reaches mtu3                                    (Task 4 fix round 1, review I1)
  W20 the push honours its own latch, counts what is pending,
      and the full flush ignores the latch                     (review C1, I1, I2)
  W21 the push bound is mtu3's restart threshold               (review I4)
  W22 the watchdog is petted right before each pre-launch flush (re-review R-M3)

Rows, Task 5 (F2, the liveness line):
  W5  beg_prog_init registers the liveness hook, after a disarm
  W6  beg_launch arms the liveness clock before each launch
  W7  beg_run_remote's loop prints liveness
  W8  beg_run_live calls the column check before printing (call order only)
  W9  beg_run_live's own body is interrupt-safe (and pinned exactly; review I1)
  W14 beg_launch disarms after either launch
  W15 interrupts are unmasked in exactly one place on begonia
  W18 begonia launches programs only at EL0                    (Task 3 review M3)

Rows, Task 8 (the image_size check on every path that stages, vouches for or
enters an image; plan D3). Each row pins the site EXACTLY -- the call, its
arguments, and the refusal branch with its `return` -- and its PLACEMENT,
before the one statement that would make a refusal too late:
  W10 beg_kexec checks image_size before the dry run returns
  W11 kstage_load checks before it vouches
  W12 kstage_arm checks before it vouches
  W13 kstage_autoboot checks before it spends the latch
  W16 fb_try_good checks before it spends the latch
  W17 kstage_write checks before it touches the volume (length floor, magic, size)
  W23 beg_kimg_refuse does all five steps, exactly
  W24 every missing-magic refusal on an image path sets 504     (Task 8 fix round 2)
  W25 beg_kexec's 4096-byte floor sets and journals 505          (re-review N-1)
  W26 a TX queue restart re-offers its packet (core/txreplay.kr)  (USER STOP 5 step 2)
  W27 the health check's wedge test survives restarts            (tx-replay review)
  W28 begonia-swap warns when the Image has an empty blob slot    (controller, 2026-12-07)
  W35 the UFS descriptors reach memory before the doorbell       (tx-wedge review M-1)
  W36 beg_kexec refuses while another core runs, before the dry run  (tx-wedge review G-4)
  W37 stale cache lines are dropped directly before the MMU comes on, by an entry level
      read before the drop to EL1                                (tx-wedge; behaviour: tools/check_adopt.sh)
  W38 beg_entry_kind knows a jump by the trampoline's SCTLR, and LK by its own (tx-wedge review G-3)
  W39 an entry by neither party is recorded and journalled, and the witness says who entered
  W40 begonia-swap warns before the upload when the jump meets the page rule
Task 5 also widens three Task 4 rows to the interrupt-side push (Task 4
re-review 1, "what Task 5 must respect"): W3 reads beg_live_push too, W19 pins
the strict mover beg_live_svc, and W20 pins beg_live_push's call and counts
FIVE mentions of BEG_PUSH_ST.

Rules read the STRIPPED source (comments and string bodies blanked, offsets
kept -- test.sh's strip()) unless marked raw, so a rule can never be satisfied
by a comment that names the call it wants.

THE ROW COUNT IS DECLARED. A rule that stops running is drift, not a pass: the
checker exits non-zero unless exactly EXPECT_ROWS rows reported.

Paths resolve relative to THIS FILE, not the caller.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXPECT_ROWS = 45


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
    """Blank // comments only, keeping string bodies and every offset.

    For rules about asm text, which lives inside string literals that strip()
    would blank: `asm { "msr daifclr, #2" }` must still be seen, a comment that
    names the instruction must not."""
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


# Every board source, raw and stripped. A function is looked up across all of
# them, so a rule does not care which file of the board defines it.
SOURCES = []
for path in sorted(glob.glob(os.path.join(ROOT, "boards/begonia/*.kr"))):
    raw = open(path, encoding="utf-8").read()
    SOURCES.append((path, raw, strip(raw)))


def fn(name, raw=False):
    """The body of `fn name(...)`, from its opening brace to the matching one.

    Braces are matched on the stripped text, so a brace inside a string or a
    comment cannot end the body early. Returns None if the function is not
    defined exactly once across the board sources."""
    hits = []
    pat = re.compile(r"^fn %s\(" % re.escape(name), re.M)
    for path, src, bare in SOURCES:
        for m in pat.finditer(bare):
            hits.append((src, bare, m.start()))
    if len(hits) != 1:
        return None
    src, bare, at = hits[0]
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
                return (src if raw else bare)[open_at:i + 1]
        i += 1
    return None


ROWS = []

# THE THREE LIVENESS BODIES, EXACTLY (Task 5 review I1), squashed. beg_run_live
# runs in the timer interrupt; beg_run_arm sets the period in CNTVCT ticks
# (BEG_LIVE_PERIOD_S * beg_hz -- without beg_hz it is 10 counter ticks, a line
# on every tick); beg_run_disarm must leave period 0.
BEG_RUN_LIVE = (
    "{ uint64 cv = a64_cntvct() uint64 svcs = prog_svcs_v() "
    "if live_step(BEG_LIVE_ST, cv, svcs) == 0 { return 0 } "
    "uint64 elapsed_ms = ((cv - beg_run_t0) * 1000) / beg_hz "
    "uint64 since_ms = (live_since(BEG_LIVE_ST, cv) * 1000) / beg_hz "
    "live_fmt(BEG_LIVE_BUF, 128, beg_run_name, elapsed_ms, svcs, since_ms, arena_peak_bytes()) "
    "if beg_sh_col[beg_sh_cur] != 0 { beg_sh_nl() } beg_usb_str(BEG_LIVE_BUF) beg_sh_nl() "
    "beg_live_push() return 1 }")
BEG_RUN_ARM = (
    "{ beg_run_name = name beg_run_t0 = a64_cntvct() arena_peak_reset() arena_note_peak() "
    "live_begin(BEG_LIVE_ST, beg_run_t0, BEG_LIVE_PERIOD_S * beg_hz) }")
BEG_RUN_DISARM = "{ live_begin(BEG_LIVE_ST, 0, 0) }"

# TASK 8: THE SIX image_size SITES, EXACTLY (raw text, squashed). Each is the
# call and its refusal branch; the branch always ends in the function's return.
# (row, function, the site, the statement the site must come before). The mark
# is the FIRST statement that changes state on the way to the jump (Task 8
# review M-1): the length publish for load/arm/fallback -- which comes before
# the vouch and the latch -- and the EL check for autoboot, as plan Task 8's
# placement column says. A later mark let a check sit between the publish and
# the vouch and still pass.
KIMG_SITES = (
    ("W10", "beg_kexec checks image_size before the dry run returns", "beg_kexec",
     'uint64 kc = kimg_size_check(src, len) '
     'if kc != 0 { beg_kimg_refuse(kc, "kexec: ", src, len, JR_WARN, "kexec", "") return }',
     "if go == 0"),
    ("W11", "kstage_load checks before it vouches", "kstage_load",
     'uint64 kc = kimg_size_check(dst, off) '
     'if kc != 0 { beg_kimg_refuse(kc, "kstage: ", dst, off, JR_WARN, "kstage", "") '
     'beg_sh_line("  NOT offering it to kexec.") return }',
     "store64(beg_upload_base(),"),
    ("W12", "kstage_arm checks before it vouches", "kstage_arm",
     'uint64 kc = kimg_size_check(dst, n) '
     'if kc != 0 { beg_kimg_refuse(kc, "kstage: ", dst, n, JR_WARN, "kstage", "") '
     'beg_sh_line("NOT arming it.") return 0 }',
     "store64(beg_upload_base(),"),
    ("W13", "kstage_autoboot checks before it spends the latch", "kstage_autoboot",
     'uint64 kc = kimg_size_check(dst, n) '
     'if kc != 0 { beg_kimg_refuse(kc, "kstage: ", dst, n, JR_ERR, "kstage", "") '
     'kstage_back(ks_reuse) return }',
     "a64_current_el()"),
    ("W16", "fb_try_good checks before it spends the latch", "fb_try_good",
     'uint64 kc = kimg_size_check(dst, fb_good_len_v()) '
     'if kc != 0 { beg_kimg_refuse(kc, "good: ", dst, fb_good_len_v(), JR_ERR, "fallback", '
     '" -- staying in the flashed kernel") return }',
     "store64(beg_upload_base(),"),
    ("W17", "kstage_write checks before it touches the volume", "kstage_write",
     # Review M-2: the length floor, then the magic, then the size -- the one
     # path with no magic check of its own ahead of it, so the site holds both.
     'if len < 4096 { ar_set_err(E_IMAGE_TINY) '
     'beg_sh_dec("kstage: implausibly small for a kernel, error", ar_errno()) '
     'beg_sh_line("  NOT staged; staged.img is unchanged.") '
     'jr_event(JR_WARN, "kstage", E_IMAGE_TINY, "refused: image under 4096 bytes") return 0 } '
     'if load32(src + 0x38) != 0x644d5241 { ar_set_err(E_IMAGE_NOT_ARM64) '
     'beg_sh_dec("kstage: NOT an arm64 kernel image, error", ar_errno()) '
     'beg_sh_line("  NOT staged; staged.img is unchanged.") '
     'jr_event(JR_WARN, "kstage", E_IMAGE_NOT_ARM64, "refused: bad image magic") return 0 } '
     'uint64 kc = kimg_size_check(src, len) '
     'if kc != 0 { beg_kimg_refuse(kc, "kstage: ", src, len, JR_WARN, "kstage", "") '
     'beg_sh_line("  NOT staged; staged.img is unchanged.") return 0 }',
     "fs_unlink("),
)
# The five steps every refusal takes (plan Task 8 "Interfaces"): the code set
# explicitly, the line "<prefix><text>, error <code>", the declared size, the
# length, and the journal event with the same text (plus the site's suffix).
BEG_KIMG_REFUSE = (
    '{ ar_set_err(kc) u8[128] lb uint64 lp = lb cstr_copy(lp, prefix, 128) '
    'cstr_append(lp, kimg_refusal_text(kc), 128) cstr_append(lp, ", error", 128) '
    'beg_sh_dec(lp, ar_errno()) beg_sh_dec("  header image_size", kimg_declared_size(src)) '
    'beg_sh_dec("  bytes here", len) u8[128] jb uint64 jp = jb '
    'cstr_copy(jp, kimg_refusal_text(kc), 128) cstr_append(jp, jsuffix, 128) '
    'jr_event(sev, source, kc, jp) }')


def squash(t):
    """Collapse every run of whitespace to one space, for exact-shape rules."""
    return re.sub(r"\s+", " ", t).strip() if t is not None else None


def board(name):
    """The stripped text of one board source, or ''."""
    for path, src, bare in SOURCES:
        if os.path.basename(path) == name:
            return bare
    return ""


def row(tag, label, ok, why=""):
    ROWS.append(tag)
    if ok:
        print("  PASS: %s %s" % (tag, label))
    else:
        print("  FAIL: %s %s%s" % (tag, label, (" -- " + why) if why else ""))
    return ok


def before(body, a, b):
    """True iff `a` occurs in body and its first occurrence precedes the first `b`."""
    if body is None:
        return False
    ia, ib = body.find(a), body.find(b)
    return ia >= 0 and ib >= 0 and ia < ib


def main():
    ok = True

    # W1. D1: the flush hook is what makes svc_service_leave push at all. Raw,
    # because the argument is a string literal and strip() blanks its body --
    # and the stripped body must hold the call too, so a commented-out
    # registration does not pass.
    b = fn("beg_prog_init", raw=True)
    bb = fn("beg_prog_init")
    ok &= row("W1", "beg_prog_init registers the flush hook",
              b is not None and 'svc_flush_set(fn_addr("beg_svc_flush"))' in b
              and bb is not None and "svc_flush_set(fn_addr(" in bb,
              "no svc_flush_set(fn_addr(\"beg_svc_flush\")) in beg_prog_init")

    # W2. D1: after `running...` the whole ring goes out, before the program
    # takes the core -- on either launch path. The old beg_tx_drain() was a
    # three-quarters-full throttle, not a flush (spec "Why", item 1).
    # beg_launch since phone-run Task 3: beg_run_blob's launch half, moved
    # verbatim, which `run` and the /bin lookup share with krc, kr and runup.
    b = fn("beg_launch")
    w2 = False
    why = "beg_launch not found"
    if b is not None:
        f = b.find("beg_tx_flush_all()")
        s = b.find("beg_sh_line(")
        r = b.find("beg_run_remote(")
        p = b.find("arx_run_payload(")
        if f < 0:
            why = "no beg_tx_flush_all()"
        elif s < 0 or f < s:
            why = "the flush is not after the first beg_sh_line("
        elif r < 0 or p < 0:
            why = "a launch (beg_run_remote( / arx_run_payload() is missing"
        elif not (f < r and f < p):
            why = "the flush is not before both launches"
        elif "beg_tx_drain()" in b:
            why = "beg_tx_drain() is still in beg_launch"
        else:
            w2 = True
    ok &= row("W2", "beg_launch flushes after running... and before either launch", w2, why)

    # W3. D1 "no host, no cost": with DTR clear nobody will ever read, so a
    # push must cost nothing. The guard must be the body's FIRST statement and
    # read exactly `== 0 { return }` (review M1: an inverted guard passed a
    # rule that only checked the order of the two calls). Task 5: the
    # interrupt-side push, beg_live_push, is the third body.
    w3 = True
    why = ""
    for name in ("beg_tx_push", "beg_tx_flush_all", "beg_live_push"):
        b = squash(fn(name))
        if b is None or not b.startswith("{ if usb_cdc_attached() == 0 { return } ") \
                or "tx_push_run(" not in b:
            w3 = False
            why += "%s does not open with `if usb_cdc_attached() == 0 { return }` before tx_push_run( " % name
    ok &= row("W3", "beg_tx_push, beg_tx_flush_all and beg_live_push are gated on DTR", w3, why.strip())

    # W4. D1: the "on core" line is flushed AFTER it is printed (review M2)
    # and before the program is posted to the other core, and the old
    # throttle is gone from this path too.
    b = fn("beg_run_remote")
    w4 = before(b, "beg_sh_hex(", "beg_tx_flush_all()") \
        and before(b, "beg_tx_flush_all()", "a64_smp_post(") and "beg_tx_drain()" not in b
    ok &= row("W4", "beg_run_remote flushes its \"on core\" line", w4,
              "not beg_sh_hex( < beg_tx_flush_all() < a64_smp_post(, or beg_tx_drain() remains")

    # W19. The hook chain down to the hardware: the flush hook calls the push,
    # and the mover calls mtu3 and reports a DELIVERY from mtu3's completion
    # counter. THE MOVER'S HONESTY IS PART OF THE LATCH (re-review R-I1): one
    # that reports a delivery when there was none resets the budget on every
    # stuck call, so against a host that is not reading the push spins until
    # mtu3's restarts have emptied the ring and reports "not blocked" -- C1
    # again. One that never reports one brings the M5 false give-up back. So
    # the body is pinned exactly, as beg_tx_pending's is in W20.
    #
    # THE INTERRUPT-SIDE MOVER IS THE OPPOSITE, AND IS PINNED TOO (Task 4
    # re-review 1, for Task 5). beg_live_push runs from the timer interrupt
    # with IRQs masked, so it must be ONE bound and no more: beg_live_svc calls
    # mtu3 and always reports "no delivery", so no delivery ever restarts the
    # budget and the total is at most BEG_TX_PUSH_CALLS calls. With
    # beg_tx_svc's delivery reset it could hold the handler for
    # (pending + 1) x the bound -- seconds.
    sf = fn("beg_svc_flush")
    w19 = sf is not None and "beg_tx_push()" in sf \
        and squash(fn("beg_tx_svc")) == ("{ uint64 before = mtu3_d_txpkts_v() mtu3_bulk_service() "
                                         "if mtu3_d_txpkts_v() != before { return 1 } return 0 }") \
        and squash(fn("beg_live_svc")) == "{ mtu3_bulk_service() return 0 }"
    ok &= row("W19", "the hook reaches mtu3", w19,
              "beg_svc_flush does not call beg_tx_push(), or beg_tx_svc is not exactly the txpkts-delta mover, "
              "or beg_live_svc is not exactly `mtu3_bulk_service() return 0`")

    # W20. Review C1, both halves, and I2. Raw text, because the function
    # names are string literals. (1) the push counts PENDING bytes:
    # beg_tx_pending is exactly the ring plus mtu3's in-flight flag, and every
    # call passes it. (2) the latch is the push's OWN: BEG_PUSH_ST is mentioned
    # exactly FIVE times across the board -- its declaration, the give-up
    # read, the push, the flush, and (Task 5) the interrupt-side push -- so a
    # drain or a main loop that touched it would be a sixth; and no push body
    # names the drain's beg_tx_blocked. (3) the push honours the latch
    # (full = 0), the once-per-run flush ignores it (full = 1). (4) Task 5:
    # the interrupt-side push uses the SAME block, honours the latch (so while
    # latched it is one call), and moves with beg_live_svc, never the
    # delivery-reset beg_tx_svc (W19 pins both movers' bodies).
    why = []
    want = 'tx_push_run(BEG_PUSH_ST, fn_addr("beg_tx_pending"), fn_addr("%s"), BEG_TX_PUSH_CALLS, %s)'
    for name, mover, full in (("beg_tx_push", "beg_tx_svc", "0"), ("beg_tx_flush_all", "beg_tx_svc", "1"),
                              ("beg_live_push", "beg_live_svc", "0")):
        rb = fn(name, raw=True)
        if rb is None or (want % (mover, full)) not in rb:
            why.append("%s does not call %s" % (name, want % (mover, full)))
        if rb is not None and "beg_tx_blocked" in (fn(name) or ""):
            why.append("%s names beg_tx_blocked" % name)
    if squash(fn("beg_tx_pending")) != "{ return usb_cdc_tx_count() + mtu3_d_txbusy_v() }":
        why.append("beg_tx_pending is not `return usb_cdc_tx_count() + mtu3_d_txbusy_v()`")
    mentions = sum(bare.count("BEG_PUSH_ST") for _, _, bare in SOURCES)
    if mentions != 5:
        why.append("BEG_PUSH_ST is mentioned %d times, not 5" % mentions)
    if not re.search(r"^static u8\[16\] BEG_PUSH_ST\b", board("begonia.kr"), re.M):
        why.append("no `static u8[16] BEG_PUSH_ST`")
    if "tx_push_gaveups(BEG_PUSH_ST)" not in (fn("beg_tx_gaveup_v") or ""):
        why.append("beg_tx_gaveup_v does not add tx_push_gaveups(BEG_PUSH_ST)")
    ok &= row("W20", "the push honours its own latch and counts what is pending; the full flush ignores the latch",
              not why, "; ".join(why))

    # W21. Review I4: BEG_TX_PUSH_CALLS == MTU3_TXSTUCK_KICK * 4, and the
    # drain's two spin literals are the same N. A give-up spans at most one
    # queue restart only because the two numbers are equal -- never move one
    # without the other.
    why = []
    m1 = re.search(r"^static uint64 BEG_TX_PUSH_CALLS = (\d+)\b", board("begonia.kr"), re.M)
    m2 = re.search(r"^static uint64 MTU3_TXSTUCK_KICK = (\d+)\b", board("mtu3.kr"), re.M)
    if not m1 or not m2:
        why.append("BEG_TX_PUSH_CALLS or MTU3_TXSTUCK_KICK not found")
    else:
        n, k = int(m1.group(1)), int(m2.group(1))
        if n != 4 * k:
            why.append("BEG_TX_PUSH_CALLS %d != 4 * MTU3_TXSTUCK_KICK %d" % (n, k))
        d = fn("beg_tx_drain") or ""
        lits = [int(x) for x in re.findall(r"\bspins\s*<\s*(\d+)", d)] + \
               [int(x) for x in re.findall(r"\bspins\s*=\s*(\d+)", d) if int(x) != 0]
        if len(lits) < 2 or any(x != n for x in lits):
            why.append("beg_tx_drain's spin literals %s are not all %d" % (lits, n))
    ok &= row("W21", "the push bound is mtu3's restart threshold", not why, "; ".join(why))

    # W22. Re-review R-M3: with the delivery reset a pre-launch flush can take
    # a second or two against a slow host, on top of however long staging took
    # since the last pet, while the watchdog is armed. So the statement right
    # before each beg_tx_flush_all() is begonia_wdt_pet(): the flush always
    # starts with the whole window.
    why = []
    for name in ("beg_launch", "beg_run_remote"):
        b = squash(fn(name))
        if b is None or "beg_tx_flush_all()" not in b:
            why.append("%s has no beg_tx_flush_all()" % name)
            continue
        head = b[:b.find("beg_tx_flush_all()")].rstrip()
        if not head.endswith("begonia_wdt_pet()"):
            why.append("%s: the statement before beg_tx_flush_all() is not begonia_wdt_pet()" % name)
    ok &= row("W22", "the watchdog is petted right before each pre-launch flush", not why, "; ".join(why))

    # ---- Task 5: F2, the liveness line (plan D2) ----------------------------

    # W5. D2 item 5: the hook is registered, and the clock is disarmed first,
    # so no launcher but beg_launch's ever finds it armed. Raw for the
    # string literal; the stripped body must hold both calls in that order, so
    # a commented-out registration does not pass (W1's shape).
    b = fn("beg_prog_init", raw=True)
    bb = fn("beg_prog_init")
    ok &= row("W5", "beg_prog_init registers the liveness hook, after a disarm",
              b is not None and 'prog_live_set(fn_addr("beg_run_live"))' in b
              and before(bb, "beg_run_disarm()", "prog_live_set(fn_addr("),
              "no beg_run_disarm() then prog_live_set(fn_addr(\"beg_run_live\")) in beg_prog_init")

    # W6. D2 item 5: beg_launch arms the clock just before EACH launch --
    # exactly two arms, one after the `rslot == 0` refusal and before
    # beg_run_remote(, one after that and before arx_run_payload(. An arm
    # ahead of the refusal would leave the clock running for a launch that
    # never happened.
    b = fn("beg_launch")
    w6 = False
    why = "beg_launch not found"
    if b is not None:
        z = b.find("if rslot == 0")
        r = b.find("beg_run_remote(")
        p = b.find("arx_run_payload(")
        a1 = b.find("beg_run_arm(")
        a2 = b.find("beg_run_arm(", a1 + 1) if a1 >= 0 else -1
        if b.count("beg_run_arm(") != 2:
            why = "beg_run_arm( occurs %d times, not 2" % b.count("beg_run_arm(")
        elif z < 0 or r < 0 or p < 0:
            why = "the rslot refusal or a launch is missing"
        elif not (z < a1 < r):
            why = "the first beg_run_arm( is not between the rslot refusal and beg_run_remote("
        elif not (r < a2 < p):
            why = "the second beg_run_arm( is not between beg_run_remote( and arx_run_payload("
        elif squash(fn("beg_run_arm")) != BEG_RUN_ARM:
            why = "beg_run_arm is not exactly %s" % BEG_RUN_ARM
        else:
            w6 = True
    ok &= row("W6", "beg_launch arms the liveness clock before each launch", w6, why)

    # W7. D2 item 4: on a remote run the tick never prints (prog_tick returns
    # first); the boot core prints the line from its own loop, outside
    # interrupt context, in the block that already pumps USB. Raw for the
    # exact `beg_run_live(0)`; positions on the stripped body: after `loop {`,
    # after that loop's `(spins & 0x3FF) == 0` test, and before the
    # a64_smp_prog_end() that follows the loop (the one in the post-refusal
    # branch comes earlier and does not count).
    b = fn("beg_run_remote")
    rb = fn("beg_run_remote", raw=True)
    w7 = False
    if b is not None and "beg_run_live(0)" in rb:
        lp = b.find("loop {")
        if lp >= 0:
            sp = b.find("(spins & 0x3FF) == 0", lp)
            lv = b.find("beg_run_live(", lp)
            en = b.find("a64_smp_prog_end()", lp)
            w7 = 0 <= sp < lv < en
    ok &= row("W7", "beg_run_remote's loop prints liveness", w7,
              "no beg_run_live(0) inside the loop's (spins & 0x3FF) block, before a64_smp_prog_end()")

    # W8. D2 "the line starts on a fresh line": the column test comes before
    # the first byte of the line. CALL ORDER ONLY -- the behaviour (a line
    # interrupted between two con_writes) is USER STOP 4 step 5's.
    ok &= row("W8", "beg_run_live calls the column check before printing (call order only)",
              before(fn("beg_run_live"), "beg_sh_col[", "beg_usb_str("),
              "beg_sh_col[ is not before the first beg_usb_str( in beg_run_live")

    # W9. D2: beg_run_live runs IN THE TIMER INTERRUPT. Its own body walks no
    # heap (arena_in_use, arena_note_peak), touches no journal or filesystem,
    # allocates nothing, and pushes only through beg_live_push -- the strict
    # one-bound push (W19, W20) -- never beg_tx_push or beg_tx_flush_all,
    # whose delivery-reset mover could hold the handler for seconds (Task 4
    # re-review 1).
    #
    # THE BODY IS PINNED EXACTLY (Task 5 review I1). A ban list can never be
    # complete -- arena_largest_free() walks and COALESCES the heap and was not
    # on it; mtu3_pump() would service EP0 from the interrupt, which D1 rules
    # out; a missing not-due return prints on every tick -- so the squashed
    # body must equal BEG_RUN_LIVE, an allowlist that fails on a call nobody
    # thought to ban. The list stays as the readable reason.
    b = fn("beg_run_live")
    why = []
    if b is None:
        why.append("beg_run_live not found")
    else:
        if "beg_live_push()" not in b:
            why.append("no beg_live_push()")
        for bad in ("arena_in_use(", "arena_note_peak(", "arena_largest_free(", "jr_", "fs_", "alloc(",
                    "arena_alloc(", "mtu3_", "beg_tx_push(", "beg_tx_flush_all(", "tx_push_run("):
            if bad in b:
                why.append("calls %s" % bad)
        if squash(b) != BEG_RUN_LIVE:
            why.append("beg_run_live is not exactly the reviewed body")
    ok &= row("W9", "beg_run_live's own body is interrupt-safe", not why, "; ".join(why))

    # W14. D2 item 5: the clock is disarmed when either launch returns, before
    # its report, so no later launcher (spin, bat load, a future one) prints a
    # stale [run ...] line.
    b = fn("beg_launch")
    why = []
    if b is None:
        why.append("beg_launch not found")
    else:
        for launch in ("beg_run_remote(", "arx_run_payload("):
            at = b.find(launch)
            d = b.find("beg_run_disarm()", at) if at >= 0 else -1
            rp = b.find("beg_run_report(", at) if at >= 0 else -1
            if at < 0 or d < 0 or rp < 0 or not d < rp:
                why.append("no beg_run_disarm() between %s and the next beg_run_report(" % launch)
    # Review I1: a disarm that leaves any period (live_begin(st, 0, 1)) is no
    # disarm -- spin and bat load would print stale lines.
    if squash(fn("beg_run_disarm")) != BEG_RUN_DISARM:
        why.append("beg_run_disarm is not exactly %s" % BEG_RUN_DISARM)
    ok &= row("W14", "beg_launch disarms after either launch", not why, "; ".join(why))

    # W15. D2 premise 2, which fails on DRIFT: the liveness hook may write the
    # console from the interrupt only because every service runs with IRQs
    # masked -- nothing on the service path unmasks. So begonia unmasks in
    # exactly one place (its boot path), and no source outside
    # arch/arm64/a64_gic.kr carries a `daifclr`. The daifclr half reads asm
    # text, which is a string literal, so it reads comment-stripped source
    # with the strings kept. The compiler tree (ci/), the phone build inputs
    # and any scratch directory are not this tree's source.
    why = []
    n = sum(bare.count("a64_irq_unmask(") for _, _, bare in SOURCES)
    if n != 1:
        why.append("a64_irq_unmask( occurs %d times in boards/begonia/*.kr, not 1" % n)
    gic = os.path.join(ROOT, "arch", "arm64", "a64_gic.kr")
    for dp, dns, fns in os.walk(ROOT):
        dns[:] = [d for d in dns if not (d.startswith(".") or d.startswith("mutphobs.")
                                         or (dp == ROOT and d in ("ci", "build-phone")))]
        for f in fns:
            path = os.path.join(dp, f)
            if not f.endswith(".kr") or path == gic:
                continue
            if "daifclr" in strip_comments(open(path, encoding="utf-8", errors="replace").read()):
                why.append("daifclr in %s" % os.path.relpath(path, ROOT))
    ok &= row("W15", "interrupts are unmasked in exactly one place on begonia", not why, "; ".join(why))

    # W18. Task 3 review M3, which fails on drift: prog_live_eligible's
    # argument holds only for programs entered at EL0 through a64_el0_run,
    # whose services are bracketed by svc_service_enter/leave. A ring-0 launch
    # (svc_run_program, or svc_trampoline directly) would let the liveness hook
    # run while the kernel is inside a service on the program's behalf.
    why = []
    for path, src, bare in SOURCES:
        for bad in ("svc_run_program(", "svc_trampoline("):
            if bad in bare:
                why.append("%s in %s" % (bad, os.path.basename(path)))
    ok &= row("W18", "begonia launches programs only at EL0", not why, "; ".join(why))

    # ---- Task 8: the image_size check on the six image paths (plan D3) -------

    # W10-W13, W16, W17. Each site appears EXACTLY as KIMG_SITES has it (so a
    # refusal branch that lost its return, or a check handed the wrong length,
    # fails), kimg_size_check( occurs once in the function, and the site comes
    # before the statement that would make a refusal too late: the dry run's
    # return, the length publish (load, arm, fallback), the EL check (autoboot),
    # the first write to the volume.
    for tag, label, name, site, mark in KIMG_SITES:
        rb = squash(fn(name, raw=True))
        bb = squash(fn(name))
        site = squash(site)
        why = ""
        if rb is None:
            why = "%s not found" % name
        elif bb.count("kimg_size_check(") != 1:
            why = "kimg_size_check( occurs %d times in %s, not once" % (bb.count("kimg_size_check("), name)
        elif rb.count(site) != 1:
            why = "%s does not hold the site exactly: %s" % (name, site)
        elif bb.find(mark) < 0 or not bb.find("kimg_size_check(") < bb.find(mark):
            # Placement on the STRIPPED body: a comment naming the mark must not count.
            why = "kimg_size_check( is not before `%s` in %s" % (mark, name)
        ok &= row(tag, label, not why, why)

    # W23. The helper every site calls, pinned exactly (raw: its strings are
    # the operator's words and the journal's).
    ok &= row("W23", "beg_kimg_refuse does all five steps, exactly",
              squash(fn("beg_kimg_refuse", raw=True)) == squash(BEG_KIMG_REFUSE),
              "beg_kimg_refuse is not exactly %s" % squash(BEG_KIMG_REFUSE))

    # W24. Registry rule "every distinct error gets its own code": the arm64
    # magic missing is ONE condition, E_IMAGE_NOT_ARM64 (504), on every image
    # path. kstage_write's is pinned by W17; these five predate the code and
    # refused with none. Each refusal block opens with ar_set_err(E_IMAGE_NOT_ARM64),
    # and the two that journal carry the code, not 0. Stripped text: the
    # identifiers survive strip().
    why = []
    for name, journal in (("beg_kexec", 'jr_event(JR_WARN, " ", E_IMAGE_NOT_ARM64,'),
                          ("kstage_load", None), ("kstage_arm", None), ("kstage_autoboot", None),
                          ("fb_try_good", 'jr_event(JR_ERR, " ", E_IMAGE_NOT_ARM64,')):
        b = squash(fn(name))
        if b is None:
            why.append("%s not found" % name)
            continue
        m = re.search(r"!= 0x644d5241 \{ (.*?)return", b)
        if m is None:
            why.append("%s has no magic refusal" % name)
            continue
        blk = m.group(1)
        if not blk.startswith("ar_set_err(E_IMAGE_NOT_ARM64) "):
            why.append("%s's magic refusal does not open with ar_set_err(E_IMAGE_NOT_ARM64)" % name)
        if journal is not None and squash(journal) not in blk:
            why.append("%s's magic refusal does not journal E_IMAGE_NOT_ARM64" % name)
    ok &= row("W24", "every missing-magic refusal on an image path sets 504", not why, "; ".join(why))

    # W25. Re-review N-1: beg_kexec's 4096-byte floor is the condition kstage_write
    # refuses as E_IMAGE_TINY (505), so it sets and journals 505, not 0.
    b = squash(fn("beg_kexec"))
    m = re.search(r"if len < 4096 \{ (.*?)return", b) if b is not None else None
    w25 = m is not None and m.group(1).startswith("ar_set_err(E_IMAGE_TINY) ") \
        and 'jr_event(JR_WARN, " ", E_IMAGE_TINY,' in m.group(1)
    ok &= row("W25", "beg_kexec's 4096-byte floor sets and journals 505", w25,
              "beg_kexec's len < 4096 refusal does not open with ar_set_err(E_IMAGE_TINY) and journal E_IMAGE_TINY")

    # W26. USER STOP 5 step 2: a restart against a host that holds the port and
    # has stopped reading fires every 200,000 passes, and abandoning the packet
    # each time drained the ring. The witness proves core/txreplay.kr against
    # the restart-modelling fake; this pins mtu3.kr calling it the same way:
    # the restart notes the packet BEFORE clearing txbusy, the arm re-offers it
    # before taking from the ring and records every armed length, a synthetic
    # wedge has no length to re-offer, and a new configuration starts clean.
    why = []
    rs = squash(fn("mtu3_tx_restart"))
    if rs is None or not rs.startswith("{ txr_note_restart(MTU3_TXR_ST, mtu3_d_txbusy, mtu3_d_txlen) "):
        why.append("mtu3_tx_restart does not open with txr_note_restart(MTU3_TXR_ST, mtu3_d_txbusy, mtu3_d_txlen)")
    sv = squash(fn("mtu3_bulk_service"))
    arm = ("if mtu3_d_txbusy == 0 { uint64 n = txr_replay_take(MTU3_TXR_ST) "
           "if n == 0 { n = usb_cdc_tx_take(QMU_TX_BUF, MTU3_BULK_MPS) } "
           "if n != 0 { mtu3_d_txlen = n qmu_tx_arm(n) ")
    if sv is None or sv.count(arm) != 1 or sv.count("usb_cdc_tx_take(") != 1:
        why.append("mtu3_bulk_service's arm is not exactly: %s..." % arm)
    wg = squash(fn("mtu3_tx_wedge"))
    if wg is None or not before(wg, "mtu3_d_txlen = 0", "mtu3_d_txbusy = 1"):
        why.append("mtu3_tx_wedge does not zero mtu3_d_txlen before setting txbusy")
    bi = squash(fn("mtu3_bulk_init"))
    if bi is None or "mtu3_d_txbusy = 0 mtu3_d_txcur = 0 txr_new_session(MTU3_TXR_ST)" not in bi:
        why.append("mtu3_bulk_init does not start a new re-offer session (txr_new_session) with txbusy/txcur")
    # Review M-1: a completion ends the run of re-offers.
    if sv is None or "mtu3_d_txstuckrun = 0 txw_progress(MTU3_RUN_ST) txr_completed(MTU3_TXR_ST) txw_att_add(" not in sv:
        why.append("the completion branch does not end with txr_completed(MTU3_TXR_ST)")
    # Review M-3: a packet a new configuration drops in flight is counted.
    # Re-review M-b: a packet the engine already completed is a delivery, not a drop.
    if bi is None or ("if mtu3_d_txbusy != 0 { if qmu_gpd_hwo(qmu_tx_gpd_cur()) == 0 { "
                      "mtu3_d_txpkts = mtu3_d_txpkts + 1 "
                      "mtu3_d_txbytes = mtu3_d_txbytes + qmu_len_of(qmu_tx_gpd_cur()) } else { "
                      "mtu3_d_txcfgdrop = mtu3_d_txcfgdrop + mtu3_d_txlen } } "
                      "mtu3_d_txbusy = 0") not in bi:
        why.append("mtu3_bulk_init does not count an in-flight packet as completed (HWO clear) or dropped (cfgdrop) before clearing txbusy")
    ok &= row("W26", "a TX queue restart re-offers its packet (core/txreplay.kr)", not why, "; ".join(why))

    # W27. The boot health check's "console wedged" (mtu3_tx_wedged) asked
    # stuckrun > MTU3_TXSTUCK_KICK * 8, but every restart resets stuckrun at
    # KICK * 4, so with a host attached it could never fire. It reads nocomp
    # (core/txwedge.kr, MTU3_RUN_ST +8): stuck passes since the last progress,
    # counted only while a host is attached and zeroed otherwise (re-review 2
    # I-1), NOT reset by a restart; a completion, an idle queue and a new
    # configuration end it. The unit's own behaviour, including the polling
    # model of the swap BAD boot, is proven by the OBS witness's txw-* rows.
    why = []
    wd = squash(fn("mtu3_tx_wedged"))
    # Re-review 3 M-1: the verdict is the pure unit's (past 9 x KICK, a grace for
    # the second restart), proven by the witness's txw-second-restart-gets-grace.
    if wd is None or "if txw_verdict_due(MTU3_RUN_ST, MTU3_TXSTUCK_KICK) == 0 { return 0 }" not in wd or "txstuckrun" in wd:
        why.append("mtu3_tx_wedged does not ask txw_verdict_due(MTU3_RUN_ST, MTU3_TXSTUCK_KICK) (or still reads stuckrun)")
    # The swap BAD boot (2026-12-07): the recovery and nocomp are timed by
    # core/txwedge.kr's attached-only runs, never by stuckrun (which counts
    # while no host is attached, and was compared by equality, so a packet
    # armed before any host never got RESUME or the restart).
    if sv is None or "uint64 act = txw_stuck_pass(MTU3_RUN_ST, usb_cdc_attached(), MTU3_TXSTUCK_KICK)" not in sv \
            or ("if act == 1 { mtu3_d_txrekick = mtu3_d_txrekick + 1 mtu3_qmu_kick(MAC_TXQCSR2) } "
                "if act == 2 { mtu3_tx_restart() }") not in sv \
            or not before(sv, "uint64 act = txw_stuck_pass(", "if act == 1 {"):
        why.append("the stuck branch does not time RESUME/restart by txw_stuck_pass(MTU3_RUN_ST, usb_cdc_attached(), ...)")
    if sv is None or "mtu3_d_txstuckrun ==" in sv:
        why.append("mtu3_bulk_service still compares stuckrun for the recovery")
    if sv is None or "if mtu3_d_txbusy == 0 { txw_progress(MTU3_RUN_ST) }" not in sv:
        why.append("an idle queue does not end the runs")
    if rs is None or "txw_restarted(MTU3_RUN_ST)" not in rs or "txw_progress" in rs:
        why.append("mtu3_tx_restart does not restart only the recovery's run (txw_restarted, not txw_progress)")
    if bi is None or "txw_progress(MTU3_RUN_ST)" not in bi:
        why.append("mtu3_bulk_init does not end the runs")
    # Re-review C-1: a stall is a wedge only below the floor; above it, 2.
    if wd is None or not wd.rstrip().endswith(
            "return txw_judge(txw_att_bytes(MTU3_ATT_ST, usb_ctrl_dtr_rises()), MTU3_WEDGE_FLOOR) }"):
        why.append("mtu3_tx_wedged does not end by judging bytes-since-attach against MTU3_WEDGE_FLOOR")
    if not re.search(r"^static uint64 MTU3_WEDGE_FLOOR = 2048\b", board("mtu3.kr"), re.M):
        why.append("MTU3_WEDGE_FLOOR is not 2048 (under n_tty's ~3,968 B throttle point)")
    if sv is None or "txr_completed(MTU3_TXR_ST) txw_att_add(MTU3_ATT_ST, usb_ctrl_dtr_rises(), qmu_len_of(g)) } else {" not in sv:
        why.append("a completion does not add its bytes to the attach count")
    if bi is None or "txw_att_reset(MTU3_ATT_ST)" not in bi:
        why.append("mtu3_bulk_init does not reset the attach count")
    ev = squash(fn("beg_hl_eval_usb"))
    if ev is None or ("uint64 w = mtu3_tx_wedged() if w == 1 { return HL_FAIL } "
                      "if w == 2 { beg_hl_usb_cannot_tell() return HL_UNKNOWN } return HL_PASS }") not in ev:
        why.append("beg_hl_eval_usb does not map 1 to FAIL and 2 to UNKNOWN")
    ch9 = open(os.path.join(ROOT, "core", "usb_ch9.kr"), encoding="utf-8").read()
    if "if (wValue & 1) != 0 { if usb_dtr == 0 { usb_dtr_rises = usb_dtr_rises + 1 } }" not in strip(ch9):
        why.append("core/usb_ch9.kr does not count DTR's rising edges (usb_dtr_rises)")
    ok &= row("W27", "the health check's wedge test survives restarts", not why, "; ".join(why))

    # W28. The phone ran an image built in a git-archive scratch (2026-12-07,
    # boot 708): 10,035,256 B, its krc / kr / self-source slots empty because
    # those three inputs are gitignored in build-phone/. tools/image-slots.sh
    # reads each slot's 8-byte length word (offset = the begonia.kr address minus
    # 0x40000000 + the header's text_offset) and WARNS, naming each missing blob
    # and what the phone will lack; begonia-swap.sh runs it before the pre-flight
    # and the upload and does not refuse. Fed synthetic Images: complete (no
    # warning, rc 0), the kr slot zeroed (kr_begonia.arx only, rc 3), and cut
    # before the self-source slot (self_begonia.kr only, rc 3).
    import subprocess, tempfile, struct
    why = []
    slots = {}
    for name in ("BEG_KRC_BLOB", "BEG_KR_BLOB", "BEG_SRC_BLOB"):
        m = re.search(r"^static uint64 %s\s*=\s*(0x[0-9A-Fa-f_]+)" % name, board("begonia.kr"), re.M)
        if m:
            slots[name] = int(m.group(1).replace("_", ""), 16)
    if len(slots) != 3 or not os.path.exists(os.path.join(ROOT, "tools", "image-slots.sh")):
        why.append("tools/image-slots.sh or a slot constant is missing")
    else:
        base = 0x40000000 + 0x80000
        def img(kr_len, cut_before_src):
            b = bytearray(slots["BEG_SRC_BLOB"] - base + 16)
            struct.pack_into("<Q", b, 8, 0x80000)
            struct.pack_into("<Q", b, slots["BEG_KRC_BLOB"] - base, 1000)
            struct.pack_into("<Q", b, slots["BEG_KR_BLOB"] - base, kr_len)
            struct.pack_into("<Q", b, slots["BEG_SRC_BLOB"] - base, 2000)
            if cut_before_src:
                b = b[:slots["BEG_SRC_BLOB"] - base]
            f = tempfile.NamedTemporaryFile(delete=False, dir=os.environ.get("TMPDIR", "/tmp"))
            f.write(bytes(b)); f.close()
            return f.name
        for kr_len, cut, want_rc, want in ((500, False, 0, ()), (0, False, 3, ("kr_begonia.arx",)),
                                           (500, True, 3, ("self_begonia.kr",))):
            path = img(kr_len, cut)
            try:
                r = subprocess.run(["bash", os.path.join(ROOT, "tools", "image-slots.sh"), path], capture_output=True, text=True, timeout=30)
            finally:
                os.unlink(path)
            named = [x for x in ("krc_begonia.arx", "kr_begonia.arx", "self_begonia.kr")
                     if ("WARNING" in r.stdout and x in r.stdout)]
            if r.returncode != want_rc or tuple(named) != want:
                why.append("kr_len %d cut %s: rc %d, warned about %s (want rc %d, %s)"
                           % (kr_len, cut, r.returncode, named, want_rc, list(want)))
    sw = strip_comments(open(os.path.join(ROOT, "tools", "begonia-swap.sh"), encoding="utf-8").read())
    i_slots = sw.find('tools/image-slots.sh "$IMG"')
    i_up = sw.find('tools/upload-arx.sh "$IMG"')
    i_pf = sw.find("if [ \"$PREFLIGHT\" = 1 ]; then")
    if i_slots < 0 or i_up < 0 or i_pf < 0 or not (i_slots < i_pf < i_up):
        why.append("begonia-swap.sh does not run tools/image-slots.sh \"$IMG\" before the pre-flight and the upload")
    ok &= row("W28", "begonia-swap warns when the Image has an empty blob slot", not why, "; ".join(why))

    # W29. tx-wedge: the BAD-path USB witness carries the six fields that say how a
    # started TX queue came to be stopped -- bus resets, endpoint bring-ups, the
    # configuration-generation pair, speed changes, SETUPs and TXQCSR2 read live --
    # each as its own indexed kind-12 event, inside the function that runs on the
    # way to the reset.
    b = fn("beg_hl_usb_witness")
    want = (("16", "mtu3_c_busrst_v()"), ("17", "mtu3_d_inits_v()"),
            ("18", "usb_ctrl_config_gen()"), ("18", "mtu3_d_gen_v()"),
            ("19", "mtu3_c_speedchg_v()"), ("20", "mtu3_c_setups_v()"),
            ("21", "mtu3_txq_live_v()"))
    why = []
    if b is None:
        why.append("beg_hl_usb_witness not found")
    else:
        lines = [squash(l) for l in b.split("\n")]
        for idx, acc in want:
            if not any(("rec_event(12, 0, (%s << 56)" % idx) in l and acc in l for l in lines):
                why.append("no kind-12 event %s carrying %s" % (idx, acc))
    m = fn("mtu3_txq_live_v")
    if m is None or "mtu3_mac_rd(MAC_TXQCSR2)" not in m:
        why.append("mtu3_txq_live_v does not read TXQCSR2 live")
    ok &= row("W29", "the BAD-path witness records resets, inits, the generation pair and TXQCSR2 live",
              not why, "; ".join(why))

    # W30. tx-wedge: mtu3_bulk_service samples the queue on a stuck descriptor
    # every MTU3_IDLE_SAMPLE passes WITHOUT any host-attached gate, counts it
    # inactive only if TXQCSR2 has no ACTIVE bit AND the descriptor is still owned
    # when re-read, feeds core/txwedge.kr's ladder, and acts on it: 1 -> RESUME,
    # 2 -> the TX re-init. A completion and a new configuration clear the ladder.
    b = fn("mtu3_bulk_service")
    why = []
    if b is None:
        why.append("mtu3_bulk_service not found")
    else:
        q = squash(b)
        i_s = q.find("(mtu3_d_txstuckrun & MTU3_IDLE_SAMPLE) == 0")
        if i_s < 0:
            why.append("no sample gated on MTU3_IDLE_SAMPLE")
        else:
            blk = q[max(0, q.rfind("if ", 0, i_s)):]
            head = blk[:blk.find("{")]
            if "usb_cdc_attached()" in head:
                why.append("the idle sample is gated on a host being attached")
            if "(mtu3_mac_rd(MAC_TXQCSR2) & QMU_Q_ACTIVE) == 0 { if qmu_gpd_hwo(g) != 0 { ia = 1 } }" not in blk:
                why.append("inactive is not 'no ACTIVE bit and the descriptor still owned on re-read'")
            for need in ("txw_idle_sample(MTU3_IDLE_ST, ia)",
                         "if ip == 1 { mtu3_d_idlekick = mtu3_d_idlekick + 1 mtu3_qmu_kick(MAC_TXQCSR2) }",
                         "if ip == 2 { mtu3_tx_reinit() }"):
                if need not in blk:
                    why.append("missing: " + need)
        c = q.find("if qmu_gpd_hwo(g) == 0 {")
        e = q.find("} else {", c)
        if c < 0 or e < 0 or "txw_idle_clear(MTU3_IDLE_ST)" not in q[c:e]:
            why.append("a completion does not clear the idle ladder")
    bi = fn("mtu3_bulk_init")
    if bi is None or "txw_idle_clear(MTU3_IDLE_ST)" not in bi:
        why.append("mtu3_bulk_init does not clear the idle ladder")
    ok &= row("W30", "an INACTIVE queue on an owned descriptor is acted on, host or no host",
              not why, "; ".join(why))

    # W31. The TX re-init, in the vendor's order: re-offer noted first; STOP and
    # flush before the endpoint reset; EP_RST pulsed for EP2-IN; its CSRs and the
    # QMU state rewritten; the ring re-owned before TXQSAR, TXQSAR before START;
    # software back on GPD[0]. It restarts the recovery's run but NOT nocomp
    # (txw_restarted, never txw_progress), so a wedge it cannot cure is still
    # judged one.
    r = fn("mtu3_tx_reinit")
    why = []
    if r is None:
        why.append("mtu3_tx_reinit not found")
    else:
        q = squash(r)
        order = ["mtu3_mac_wr(MAC_TXQCSR2, QMU_Q_STOP)",
                 "TX_FLUSHFIFO",
                 "if stopped == 0 { mtu3_d_txstopfail = mtu3_d_txstopfail + 1 return }",
                 "mtu3_mac_wr(MAC_TX2CSR0, mtu3_mac_rd(MAC_TX2CSR0) | TX_FLUSHFIFO) txr_note_restart(",
                 "txr_note_restart(MTU3_TXR_ST, mtu3_d_txbusy, mtu3_d_txlen)",
                 "mtu3_mac_wr(MAC_EP_RST, v | EP2_IN_RST)",
                 "mtu3_mac_wr(MAC_EP_RST, v & ~EP2_IN_RST)",
                 "mtu3_mac_wr(MAC_TX2CSR0, MTU3_BULK_MPS | EPN_DMAREQEN)",
                 "mtu3_qmu_ep2_clean()",
                 "store32(QMU_TX_GPD + 0, 0)",
                 "mtu3_mac_wr(MAC_TXQSAR2, QMU_TX_GPD)",
                 "mtu3_mac_wr(MAC_TXQCSR2, QMU_Q_START)",
                 "mtu3_d_txbusy = 0",
                 "mtu3_d_txcur = 0"]
        pos = [q.find(x) for x in order]
        for x, p_ in zip(order, pos):
            if p_ < 0:
                why.append("missing: " + x)
        if all(p_ >= 0 for p_ in pos) and pos != sorted(pos):
            why.append("steps out of order")
        if q.count("| TX_FLUSHFIFO)") != 2:
            why.append("the FIFO is not flushed both at the STOP and again once it has stopped (review M-1)")
        if "(mtu3_mac_rd(MAC_TXQCSR2) & QMU_Q_ACTIVE) == 0 { stopped = 1" not in q:
            why.append("the wait does not record that the queue stopped (review M-2)")
        if "txw_restarted(MTU3_RUN_ST)" not in q:
            why.append("the recovery's run is not restarted")
        if "txw_progress(" in q:
            why.append("txw_progress would zero nocomp and hide an uncured wedge from the verdict")
    ok &= row("W31", "the TX re-init runs below START in the vendor's order and never hides a wedge",
              not why, "; ".join(why))

    # W32. The QMU state nobody used to write: mtu3_qmu_ep2_clean clears EP2's
    # checksum enables in QCR0 and its latched TX errors in TQERRIR0; bring-up
    # records QCR0 before calling it; and the BAD-path witness carries the idle
    # ladder's counts and the first idle snapshot (22-29).
    c = fn("mtu3_qmu_ep2_clean")
    why = []
    if c is None:
        why.append("mtu3_qmu_ep2_clean not found")
    else:
        q = squash(c)
        if "mtu3_mac_wr(MAC_QCR0, q & ~QMU_CS_EN_EP2)" not in q:
            why.append("QCR0's EP2 checksum enables are not cleared")
        if "mtu3_mac_wr(MAC_TQERRIR0, mtu3_mac_rd(MAC_TQERRIR0) & QMU_TXERR_EP2)" not in q:
            why.append("EP2's latched TX errors are not cleared")
    for rec in ("mtu3_d_qcr0_init = mtu3_mac_rd(MAC_QCR0)", "mtu3_d_tqerr_init = mtu3_mac_rd(MAC_TQERRIR0)",
                "mtu3_d_qisar1_init = mtu3_mac_rd(MAC_QISAR1)"):
        if bi is None or not before(squash(bi), rec, "mtu3_qmu_ep2_clean()"):
            why.append("mtu3_bulk_init does not record %s before it cleans" % rec.split(" = ")[0])
    sn = squash(fn("mtu3_idle_snap"))
    if sn is None or "mtu3_idle_tp = mtu3_d_txpkts" not in sn or "mtu3_idle_att = usb_cdc_attached()" not in sn:
        why.append("the first idle snapshot does not freeze txpkts and the attach state (review I-1)")
    w = fn("beg_hl_usb_witness")
    for idx, acc in (("22", "mtu3_d_idlekick_v()"), ("23", "mtu3_d_txreinit_v()"),
                     ("24", "mtu3_d_qcr0_init_v()"), ("25", "mtu3_idle_qcr0_v()"),
                     ("26", "mtu3_idle_tqerr_v()"), ("27", "mtu3_idle_qisar1_v()"),
                     ("28", "mtu3_idle_qisar0_v()"), ("29", "mtu3_idle_dw0_v()"),
                     ("30", "mtu3_idle_tp_v()"), ("30", "mtu3_idle_att_v()"),
                     ("31", "mtu3_d_tqerr_init_v()"), ("32", "mtu3_d_qisar1_init_v()"),
                     ("33", "mtu3_d_txstopfail_v()")):
        if w is None or not any(("rec_event(12, 0, (%s << 56)" % idx) in squash(l) and acc in l
                                for l in w.split("\n")):
            why.append("no kind-12 event %s carrying %s" % (idx, acc))
    ok &= row("W32", "bring-up and the re-init state the QMU checksum/error registers; the witness records the idle ladder",
              not why, "; ".join(why))

    # W33. NC1 (2026-12-08): the wedge is wider than the USB queue -- on a wedged boot
    # the UFS controller did not come up either -- and the witness could not say so,
    # nor which boot it belonged to. It carries the volume's state (34), the UFS
    # engine's last command (35), how the core translates the DMA window (36), and the
    # boot sequence and build it was written by (37, 38), and what USB received (39,
    # 40). The volume error is kept by beg_journal_volume on all four of its RAM-only
    # ends, before the ramdisk can overwrite errno, and cleared with the flag.
    why = []
    for idx, acc in (("34", "beg_vol_state_v()"), ("35", "beg_ufs_state_v()"),
                     ("36", "beg_dma_window_v()"), ("37", "rec_boot_seq()"),
                     ("38", "beg_stamp_id()"), ("39", "mtu3_d_rxpkts_v()"),
                     ("40", "mtu3_d_rxbytes_v()")):
        if w is None or not any(("rec_event(12, 0, (%s << 56)" % idx) in squash(l) and acc in l
                                for l in w.split("\n")):
            why.append("no kind-12 event %s carrying %s" % (idx, acc))
    # All four RAM-only ends keep a code of their own (review M-3): with none, "the
    # timer is stuck" and "no log file" both read 1_00000000.
    jv = squash(fn("beg_journal_volume"))
    for c in ("uint64 c1 = ar_errno() beg_vol_err = c1", "uint64 c2 = ar_errno() beg_vol_err = c2",
              "ar_strerror(E_SH_JR_NO_TICK)) beg_vol_err = E_SH_JR_NO_TICK beg_vol_mount_failed = 1",
              ", E_JR_WRITE) beg_vol_err = E_JR_WRITE bdufs_lock()"):
        if jv is None or c not in jv:
            why.append("beg_journal_volume does not keep the code: %s" % c)
    # Only a mount that SUCCEEDED clears the flag and its code (re-review R-M2, and
    # ERRORS.md 352): cleared before fs_mount, a hand mount that found no ArFS would
    # shut the unstaged-kexec hatch and leave 34 reading healthy. Two matches each:
    # the static's initialiser and this one.
    if not re.search(r"if fs_mount\(\) != 0 \{ if want_rw != 0 \{ beg_vol_mount_failed = 0 beg_vol_err = 0 \}",
                     squash(board("begonia.kr"))) or \
            any(len(re.findall(r"\b%s = 0\b" % v, board("begonia.kr"))) != 2
                for v in ("beg_vol_mount_failed", "beg_vol_err")):
        why.append("the flag and its code are not cleared by a successful `ufs mount rw` and only there")
    for name, shape in (
            ("beg_vol_state_v", "{ return (beg_vol_mount_failed << 32) | (beg_vol_err & 0xFFFFFFFF) }"),
            ("beg_ufs_state_v", "{ return ((ufs_last_ocs_v() & 0xFF) << 40) | ((ufs_last_resp_v() & 0xFF) << 32) "
                                "| (ufs_last_dbr_v() & 0xFFFFFFFF) }"),
            ("beg_dma_window_v", "{ u8[8] pb uint64 pp = pb beg_at_el1r(0x42E00000, pp) uint64 par = load64(pp) return ((par & 1) << 40) | "
                                 "(((par >> 56) & 0xFF) << 32) | (load64(mmu_l2_base() + MMU_DMA_L2_INDEX * 8) & 0xFFFFFFFF) }")):
        if squash(fn(name)) != shape:
            why.append("%s does not pack the fields docs/PHONE.md reads" % name)
    # Raw, because strip() blanks the words; only whole asm lines count, so a
    # commented-out one does not. That the body is @naked is check_asm_contract.py's.
    at = re.findall(r'^\s*asm \{ "([^"]+)" \}', fn("beg_at_el1r", raw=True) or "", re.M)
    if at != ["0xD5087800", "isb", "0xD5387400", "str x0, [x1]", "ret"]:
        why.append("beg_at_el1r is not at s1e1r / isb / mrs par_el1 / str / ret")
    bw = squash(fn("beg_hl_bad_usb_witness"))
    if bw is None or not bw.startswith("{ beg_hl_usb_witness() "):
        why.append("beg_hl_bad_usb_witness does not write the shared witness first")
    ok &= row("W33", "the witness says whether the volume, the UFS engine and the DMA window were up, and whose boot it is",
              not why, "; ".join(why))

    # W34. A JUMPED kernel that nobody opened resolves UNKNOWN and stays up, so the
    # BAD path never writes the witness for it. The verdict writes it on UNKNOWN too,
    # with its own tag; only a jumped kernel, so an ordinary cable-less boot adds
    # nothing to the record or the journal.
    b = squash(fn("hl_board_verdict"))
    why = []
    want = ("if v == HV_UNKNOWN && beg_jumped() != 0 { beg_hl_usb_witness() "
            "beg_hlog_store(0x4B5820554E4B5520) }")
    if b is None or want not in b:
        why.append("the UNKNOWN verdict of a jumped kernel does not write the witness and KX UNKU")
    elif not before(b, want, "kstage_arrived()"):
        why.append("the witness is written after the latch is cleared")
    ok &= row("W34", "a jumped kernel that resolves UNKNOWN leaves the witness too", not why, "; ".join(why))

    # W35. The controller reads its descriptor from memory the moment the doorbell is
    # written, so every descriptor store has to be out first. The window is Device, which
    # orders the stores among themselves and not against a write to another device.
    b = squash(strip_comments(fn("ufs_doorbell_wait", raw=True) or ""))
    ok &= row("W35", "the UFS descriptors reach memory before the doorbell is rung",
              'asm { "dsb sy" } store32(UFS_BASE + UFS_UTRLDBR, 1)' in b
              and b.count("UFS_UTRLDBR, ") == 1,
              "no `dsb sy` directly before the doorbell store")

    # W36. A running secondary keeps its caches on over the memory the trampoline
    # replaces, so it can refill lines after the new kernel dropped them. Refused before
    # the dry run returns, so begonia-swap.sh stops at its validate stage.
    b = squash(strip_comments(fn("beg_kexec", raw=True) or ""))
    want = ('if a64_smp_on_mask() != 0 { ar_set_err(E_KEXEC_CORES_ON) '
            'beg_sh_dec("kexec: another core is running, error", ar_errno()) '
            'beg_sh_line("  `reboot`, then swap before using smp, sched, runon, smpsha or locktest.") '
            'jr_event(JR_WARN, "kexec", E_KEXEC_CORES_ON, "refused: another core is running") return }')
    ok &= row("W36", "beg_kexec refuses while another core runs, before the dry run returns",
              b is not None and b.count("a64_smp_on_mask(") == 1 and before(b, squash(want), "if go == 0"),
              "the refusal is missing, altered or after the dry run")

    # W37. What is dropped, and for whom, is tools/check_adopt.sh's to judge by running the
    # kernel. Here: main calls it right before mmu_activate, the level it judges by is read
    # before a64_drop_to_el1 (after it every boot reads EL1), and the words that tell
    # tools/tablepages.kr this kernel has the fix are still in the image.
    # fn() cannot give main: every board program has one. begonia's is its last function.
    raw, bare = [(r, b) for pa, r, b in SOURCES if pa.endswith("/begonia.kr")][0]
    at = bare.rfind("\nfn main(")
    m = squash(bare[at:]) if at >= 0 else None
    why = []
    if m is None or m.count("beg_adopt_caches()") != 1 or \
       "beg_adopt_caches() beg_hlog_put(0x4B58204D4D5532) mmu_activate()" not in m:
        why.append("main does not drop the stale lines directly before mmu_activate()")
    if not before(m, "beg_entry_sctlr = sc0 beg_entry_el = a64_current_el()", "a64_drop_to_el1()"):
        why.append("the entry level is not read before the drop")
    if strip_comments(raw).count('"  stale lines dropped in us"') != 1:
        why.append("the mmu command's text, which tablepages looks for, changed")
    ok &= row("W37", "stale cache lines are dropped directly before the MMU comes on", not why, "; ".join(why))

    # W38. beg_entry_kind knows a jump by the SCTLR the trampoline writes. The trampoline
    # builds it with a movz and a movk into x4, so the value is decoded from those words.
    b = squash(fn("beg_kexec_tramp_build"))
    mz = re.search(r"store32\(tbase \+ 92, (0x[0-9A-F]+)\) store32\(tbase \+ 96, (0x[0-9A-F]+)\) "
                   r"store32\(tbase \+ 100, 0xD5181004\)", b or "")
    val = None
    if mz:
        lo, hi = int(mz.group(1), 16), int(mz.group(2), 16)
        if lo & 0xFFE0001F == 0xD2800004 and hi & 0xFFE0001F == 0xF2A00004:
            val = ((hi >> 5) & 0xFFFF) << 16 | ((lo >> 5) & 0xFFFF)
    c = re.search(r"^static uint64 BEG_TRAMP_SCTLR\s*=\s*(0x[0-9A-Fa-f]+)", board("begonia.kr"), re.M)
    # Kinds 2 and 3 drop the same two pages, so no run can tell whether LK is recognised; on the
    # phone the difference is error 512 on every normal boot. 0x30C50830 was read there.
    lk = re.search(r"^static uint64 BEG_LK_SCTLR\s*=\s*(0x[0-9A-Fa-f]+)", board("begonia.kr"), re.M)
    kinds = squash(fn("beg_entry_kind") or "")
    want = ("if (sctlr & 5) != 0 { return 4 } if el == 1 && sctlr == BEG_TRAMP_SCTLR { return 1 } "
            "if el == 2 && sctlr == BEG_LK_SCTLR { return 2 } return 3")
    ok &= row("W38", "beg_entry_kind knows a jump by the trampoline's SCTLR, and LK by its own",
              val is not None and c is not None and int(c.group(1), 16) == val
              and lk is not None and int(lk.group(1), 16) == 0x30C50830 and want in kinds,
              "trampoline %s, constant %s, LK %s, body %s" % (hex(val) if val is not None else "not decoded",
              c.group(1) if c else None, lk.group(1) if lk else None, kinds[:160]))

    # W39. The safe choice for a stranger is also the one that can wedge, so it may not be
    # silent: in the record for a boot that dies, in the journal for one that does not.
    rm = squash(strip_comments(raw[at:]))
    why = []
    if "if beg_adopt_kind == 3 { rec_event(7, E_HL_ENTRY, (beg_entry_el << 32) | beg_entry_sctlr) }" not in rm:
        why.append("no record event")
    if 'if beg_adopt_kind == 3 { jr_event(JR_WARN, "health", E_HL_ENTRY, ' not in rm:
        why.append("no journal line")
    w = squash(fn("beg_hl_usb_witness"))
    if w is None or "rec_event(12, 0, (41 << 56) | (beg_adopt_v() & 0xFFFFFFFFFFFFFF))" not in w:
        why.append("no kind-12 event 41")
    ok &= row("W39", "an entry by neither party is reported, and the witness says who entered", not why, "; ".join(why))

    # W40. The two jumps that fail are known from two addresses, before anything is sent.
    # tools/tablepages.kr decides (tools/check_adopt.sh's adopt-page-rule row runs it);
    # begonia-swap.sh has to ask the RUNNING kernel for its table and print the answer.
    sw = squash(strip_comments(open(os.path.join(ROOT, "tools", "begonia-swap.sh"), encoding="utf-8").read()))
    ask = 'OLDL1="$(run 5 "mmu" | sed -n \'s/^l1 table  *\\([0-9a-fx]*\\)$/\\1/p\' | tail -1)"'
    tell = '"$TPW/tp" "$IMG" "${OLDL1:-none}" > "$TPW/rule"'
    show = "sed 's/^/[swap] /' \"$TPW/rule\""
    why = [n for n, t in (("does not ask the running kernel for its table", ask),
                          ("does not run tablepages on the Image", tell),
                          ("does not print the answer", show)) if sw.count(squash(t)) != 1]
    if not why and not (sw.find('say "running build $HAVE') < sw.find(squash(ask)) < sw.find(tell) < sw.find(show)
                        < sw.find('tools/upload-arx.sh "$IMG"')):
        why = ["the check does not come between the identity stage and the upload"]
    ok &= row("W40", "begonia-swap warns before the upload when the jump meets the page rule", not why, "; ".join(why))

    # W41. `ufs mount` shows that a locked volume refuses a write by trying one. With the
    # latch open that probe IS the write: it zeroed the phone's superblock on 2026-12-14.
    sh = squash(strip_comments(next((s for p, s, _ in SOURCES if os.path.basename(p) == "begonia.kr"), "")))
    m2 = sh.find('if cstr_eq(rest, "perm") != 0 {')
    m1 = sh.rfind('if cstr_eq(rest, "mount") != 0 {', 0, max(m2, 0))   # an earlier command has a `mount` too
    arm = sh[m1:m2] if 0 <= m1 < m2 else ""
    safe = ('if want_rw == 0 { if bdufs_writable() != 0 { beg_sh_line("the write latch is OPEN on a read-only mount '
            '-- no write tried") } else { if bd_read_block(0, probe) != 0 { beg_sh_dec("write of block 0", '
            'bd_write_block(0, probe)) beg_sh_dec(" refused with error", ar_errno()) } } }')
    ok &= row("W41", "`ufs mount` tries its refused write only with the latch shut, and with block 0's own bytes",
              arm.count(safe) == 1 and arm.count("bd_write_block(") == 1 and arm.count("bdufs_write(") == 0,
              "the probe is not the guarded one, or the command writes somewhere else too")

    # W42. `ufs rescue`: the check runs with the latch shut, the latch opens for one call, and
    # only after the check passed and the word `write` was typed.
    r1, r2 = sh.find('if cstr_eq(rest, "rescue") != 0 {'), sh.find('if cstr_eq(rest, "wincheck") != 0 {')
    arm = sh[r1:r2] if 0 <= r1 < r2 else ""
    steps = ["jr_detach()", "if bd_use_ufs() == 0 {", "if bdufs_writable() != 0 {", "uint64 fits = fs_rescue_check()",
             'if fits == 0 { beg_sh_err("ufs", "rescue refused, error", ar_errno()) beg_back_to_ramdisk() return 0 }',
             'if cstr_eq(rest2, "write") == 0 {', "if fs_rescue_open() == 0 {",
             "then `ufs rescue write`.\") return 0 }", "bdufs_unlock()",
             "uint64 wrote = fs_rescue_write()", "bdufs_lock()", "if fs_mount() == 0 {"]
    pos = [arm.find(t) for t in steps]
    why = ["%s is missing, repeated or out of order" % t for i, t in enumerate(steps)
           if pos[i] < 0 or arm.count(t) != 1 or (i and pos[i] < pos[i - 1])]
    if "bdufs_unlock() uint64 wrote = fs_rescue_write() bdufs_lock()" not in arm:
        why.append("the latch is open for more than the one write")
    ok &= row("W42", "`ufs rescue` checks with the latch shut and opens it for one write", not why, "; ".join(why[:3]))

    # W43. fs_read answers FS_ERR (all ones) on a device error. Seven callers took that as a
    # byte count and walked off their buffer; `sum` on one bad block reset the phone.
    bad, reads = [], 0
    # Every source folder, so a new one is read the day it is made. Not the tests and tools.
    files = [f for f in sorted(glob.glob(os.path.join(ROOT, "*.kr")) + glob.glob(os.path.join(ROOT, "*", "**", "*.kr"), recursive=True))
             if os.path.relpath(f, ROOT).split(os.sep)[0] not in ("tests", "tools", "ci") and os.path.basename(f) != "arfs.kr"]
    for d in ("arch", "boards", "core", "crypto", "krcimg", "net"):
        if not any(os.path.relpath(f, ROOT).startswith(d + os.sep) for f in files): bad.append("no file read in %s/" % d)
    for f in files:
        t = squash(strip(open(f, encoding="utf-8").read()))
        for m in re.finditer(r"(?<![\w])fs_read\(", t):
            reads += 1
            kept = re.search(r"uint64 (\w+) = $", t[:m.start()])
            end, depth = m.end(), 1
            while depth and end < len(t):
                depth += {"(": 1, ")": -1}.get(t[end], 0)
                end += 1
            after = t[end:end + 160]
            if kept:
                v = kept.group(1)
                # Before the name is used as anything else: `== 0` may come first, it lets FS_ERR by.
                good = re.match(r"( if %s == 0 \{[^{}]*\}(?: else \{)?)? if %s (== FS_ERR\b|!= )" % (v, v), after)
            else:
                good = re.match(r" (!=|==) ", after)
            if not good:
                bad.append("%s: %s" % (os.path.basename(f), t[m.start():end][:60]))
    # The latch buffer's 16 bytes are read for one word that is cleared first; no count is used.
    bad = [b for b in bad if b != "x86_kstage.kr: fs_read(ino, 0, kst_latch_buf, 16)"]
    ok &= row("W43", "every fs_read is tested for a device error before its count is used",
              not bad and reads > 20, "; ".join(bad[:4]) or "only %d calls found" % reads)

    # W44. The whole check takes longer than the watchdog allows: both walks must be given its
    # pet. The host tests install their own tick, so only this row sees the phone's.
    pet = 'fsck_tick_fn = fn_addr("begonia_wdt_pet") '
    why = [t for t in (pet + "uint64 ml = alloc(8192) uint64 mn = fs_rescue_meta(", pet + "uint64 fits = fs_rescue_check()")
           if arm.count(t) != 1]
    ok &= row("W44", "`ufs rescue` hands the watchdog's pet to the save and to the check", not why, "not found: " + "; ".join(why))

    # W45. A key file that cannot be read is logged where it is read, once. The server's start
    # must not add "will not parse" or "no usable key" to it.
    why = [t for t in ("uint64 hk = beg_asrv_load_key() if hk == FS_ERR { return } if hk == 0 { jr_event(",
                       "uint64 nk = beg_asrv_load_auth() if nk == FS_ERR { return } if nk == 0 { jr_event(",
                       'beg_sh_err_note("arsh", ar_errno()) return FS_ERR } if kgot < 64',
                       'beg_sh_err_note("arsh", ar_errno()) return FS_ERR } if agot == 0') if sh.count(t) != 1]
    ok &= row("W45", "an ARSH file that cannot be read is logged once, with the right reason", not why, "not found: " + "; ".join(why))

    if len(ROWS) != EXPECT_ROWS:
        print("  FAIL: %d rows reported, EXPECT_ROWS is %d -- a rule was added or removed "
              "without the declared count" % (len(ROWS), EXPECT_ROWS))
        ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
