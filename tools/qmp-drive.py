#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# tools/qmp-drive.py -- type into a QEMU guest the way a person would, and keep
# what its serial port says.
#
# WHY THIS EXISTS. The desktop terminal takes its keys from the PS/2 keyboard
# and its pointer from the PS/2 mouse, and turns serial echo off. A gate that
# pipes text into -serial stdio reaches the text console's editor and never the
# window's -- which is how the window's editor went on dropping every arrow key
# while the serial rows stayed green. QMP's send-key and input-send-event go
# through QEMU's emulated keyboard and mouse, the same path a real one takes.
#
# usage: qmp-drive.py <qmp-socket> <serial-socket> <script> <serial-log>
#   <serial-socket> `-` drives a guest with no serial port (`-serial none`): `serial` and `wait`
#   are then errors, and pacing is by `sleep` alone
#
# Script, one step per line, '#' comments:
#   sleep <seconds>
#   type <text>          printable ASCII; \n is Enter
#   key <qcode> ...      e.g. left home pgup delete ret
#   wheel <button> <n>   wheel-up or wheel-down, n notches
#   serial <text>        raw bytes to the serial port; \e is ESC, \n newline, \xHH the byte HH
#                        (two hex digits: `serial \x03` is the Ctrl-C that closes a UI app)
#   wait <n> <text>      until text has appeared n times in the serial log
#                        (60 s cap; a timeout is reported, not fatal)
#   waitl <n> <text>     until a serial LINE that is exactly <text> (escape sequences and the \r removed) has
#                        appeared n times (60 s cap, as `wait`). `wait` counts the text ANYWHERE, so it also counts
#                        the `|text|` rows of every earlier termdump: a step that waits for an app's own line,
#                        after dumps that already quote it, returns at once and the next step races the app
#   waitp <n> <text>     the same, for a line that STARTS with <text> (a line with a varying tail: `hello: clock 12:34 ...`)
#   batch <ev> ...       one to FOUR mouse packets, sent PIPELINED (every command written in one go, the replies read
#                        after). <ev> is down, up, rdown, rup, mdown, mup, wup, wdn or mv<dx>,<dy>; several joined by
#                        `+` are ONE packet (`up+mv10,0`: the motion and the release together). QEMU's PS/2 queue holds
#                        16 bytes, four 4-byte packets, and drops what does not fit without a word, so a longer
#                        batch is refused; the next step starts 0.2 s later. A batch alone does NOT make the guest
#                        read the packets together: do it while the guest is at the gate
#   waitgate             until a guest program stands at tools/ui_hostile.kr's gate (60 s cap): it goes nowhere, and
#                        the kernel polls no mouse or key, before `opengate`. Needs QMP_RAM=<the file the guest's RAM is
#                        in>. This, and not a paused VM, is what makes "read in one poll" certain: QEMU drops
#                        input events while the VM is stopped
#   opengate             let it go on
#   flood <n> <dx> <dy>  n packets of motion (dx, dy), 0.02 s apart: more than 63 of them overflow the guest's mouse ring
#                        when it stands at the gate
#   kflood <q> <n>       the key <q> goes down n times with no release between, 0.01 s apart, as a held key repeats: more
#                        than 255 of them overflow the guest's keyboard ring when it stands at the gate
#   waitlit <x> <y>      until the pixel (x, y) of the guest's screen is not black (60 s cap): the desktop's first
#                        frame is drawn after its keyboard and mouse are ready, and nothing on serial says so
#   waitbox <x> <y> <r> <g> <b> on|off
#                        until the 5x5 block of the guest's screen centred on (x, y) is ALL that colour (on), or holds
#                        NONE of it (off) (60 s cap; a timeout is reported, not fatal). For a guest with no serial port:
#                        the app window's close box (817, 158 on the 1024 x 768 desktop) is (191, 97, 106) exactly while
#                        the window is up, so `on` is the `[ui] window` and `off` the `[ui] closed` it cannot print.
#                        Screens are read back to back, so a window up for half a second is still seen
#   packets <label>      append `packets <label> <n>` to <serial-log>.settle: how many mouse packets this drive has caused
#                        so far (QEMU makes one per input event command). The guest's `ui` prints how many it got, so
#                        a row can tell a packet QEMU dropped from one the kernel mishandled
#   kdown <q> | kup <q>  one key goes down or up and stays so: `kdown ctrl`
#   chord <q>+<q>+...    keys held TOGETHER (one send-key): `chord ctrl+alt+q`
#   move <dx> <dy>       the pointer, relative (in steps of at most 100 px per axis, 0.03 s apart: QEMU's
#                        PS/2 mouse holds 16 bytes, so a longer move leaves a remainder that rides on the
#                        NEXT event). `move @<point>` is `home` then a move to that point
#   home                 24 steps of (-100, -100): the pointer is at (0, 0) through the kernel's clamp
#   down | up            the left button, at the current position
#   rdown | rup | mdown | mup   the right / middle button, at the current position (B6's event-log rows)
#   click <x> <y>        home, move to (x, y), down, up
#   drag <x> <y> <dx> <dy>   home, move to (x, y), down, move by (dx, dy), up
#   screendump <file>    QMP screendump (a P6 PPM)
#   settle <file> <ref.ppm> [<mask>]
#                        HOME FIRST (the 8x8 pointer is drawn into the frame at the last click point,
#                        inside the client, and a move with no button held changes nothing in the
#                        toolkit), then a screendump every 0.5 s into <file> until the client region equals
#                        the reference outside the `hello: rect <mask>` rect (60 s cap). The result is
#                        appended to <serial-log>.settle: `settle <ref> ok <n>` or `settle <ref> FAIL <n>`
#                        (n = the pixels that differ at the end)
#   mark <label> <text>  append `mark <label> <n>` to <serial-log>.settle, n = how many times <text> is in the
#                        serial log RIGHT NOW (a row asserts that something has NOT happened yet)
#   quit
#
# A POINT IS `<x> <y>` OR `@<name>` (plan D14), resolved when the step runs, from the serial log:
#   @title  = the app window's x + 40, y + 12;  @close = x + w - 15, y + 12;  @closeout = x + w - 22, y + 12
#                                                                               (the latest `[ui] window x y w h`)
#   @<name> = the centre of the latest `hello: rect <name> x y w h`, offset by the client origin
#             (the window's x, its y + 24)
#
# PACING IS PART OF THE PROTOCOL. send-key holds each key for 100 ms by default,
# so keys sent faster than that overlap and the guest sees chords. Measured: at
# 40 ms per key the tail of a line went missing; at 150 ms nothing did.
import json, os, re, socket, struct, sys, threading, time

qmp_path, ser_path, script, log_path = sys.argv[1:5]
# the `wait` / `waitl` cap in seconds (60 unless the gate's own self-test shortens it)
WAIT_CAP = float(os.environ.get("QMP_WAIT_CAP", "60"))
RAM_PATH = os.environ.get("QMP_RAM", "")
# tools/ui_hostile.kr's gate: UH_GATE_M1, UH_GATE_M0 (that order: see there), then the state (1 waiting, 2 go on)
GATE_MAGIC = struct.pack("<QQ", 0xC5183EF67A9B024D, 0x3A7C51E90B64D28F)


def connect(path):
    s = socket.socket(socket.AF_UNIX)
    for _ in range(200):
        try:
            s.connect(path)
            return s
        except OSError:
            time.sleep(0.05)
    raise SystemExit("qmp-drive: cannot connect to " + path)


q = connect(qmp_path)
qf = q.makefile("rw")
ser = None if ser_path == "-" else connect(ser_path)
log = open(log_path, "wb")
received = bytearray()
lock = threading.Lock()


def pump():
    while True:
        try:
            b = ser.recv(4096)
        except OSError:
            return
        if not b:
            return
        with lock:
            received.extend(b)
        log.write(b)
        log.flush()


if ser is not None:
    threading.Thread(target=pump, daemon=True).start()


def reply():
    while True:
        line = qf.readline()
        if not line:
            raise SystemExit("qmp-drive: QMP closed")
        m = json.loads(line)
        if "return" in m or "error" in m or "QMP" in m:
            return m


def cmd(obj):
    qf.write(json.dumps(obj) + "\n")
    qf.flush()
    return reply()


reply()
cmd({"execute": "qmp_capabilities"})

NAMES = {" ": "spc", "\n": "ret", "-": "minus", ".": "dot", "/": "slash",
         "=": "equal", ",": "comma", ";": "semicolon", "'": "apostrophe"}
# the punctuation a US keyboard types with Shift (plan D14), and the unshifted ones the table lacked
SHIFTED = {">": "dot", "+": "equal", ":": "semicolon", "_": "minus", "(": "9", ")": "0", '"': "apostrophe",
           "?": "slash", "<": "comma", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7",
           "*": "8", "{": "bracket_left", "}": "bracket_right", "|": "backslash", "~": "grave_accent"}
NAMES.update({"[": "bracket_left", "]": "bracket_right", "\\": "backslash", "`": "grave_accent"})


def keys(*qcodes):
    cmd({"execute": "send-key",
         "arguments": {"keys": [{"type": "qcode", "data": k} for k in qcodes]}})
    time.sleep(0.15)


def serial_bytes(t):
    # \e, \n and \xHH, left to right, so `\x5ce` is a backslash then `e` and never an ESC
    out = bytearray()
    i = 0
    while i < len(t):
        if t.startswith("\\e", i):
            out.append(0x1B); i += 2
        elif t.startswith("\\n", i):
            out.append(0x0A); i += 2
        elif t.startswith("\\x", i) and len(t) >= i + 4 and all(c in "0123456789abcdefABCDEF" for c in t[i + 2:i + 4]):
            out.append(int(t[i + 2:i + 4], 16)); i += 4
        else:
            out.extend(t[i].encode()); i += 1
    return bytes(out)


def type_text(t):
    for ch in t:
        if ch.isalpha() and ch.isupper():
            keys("shift", ch.lower())
        elif ch in SHIFTED:
            keys("shift", SHIFTED[ch])
        else:
            keys(NAMES.get(ch, ch))


# ---- the pointer (plan D14) ---------------------------------------------------------------------


packets = 0


def pointer(events):
    """one input-send-event = one sync = one PS/2 packet"""
    global packets
    packets += 1
    return {"execute": "input-send-event", "arguments": {"events": events}}


def rel_events(dx, dy):
    ev = []
    if dx:
        ev.append({"type": "rel", "data": {"axis": "x", "value": dx}})
    if dy:
        ev.append({"type": "rel", "data": {"axis": "y", "value": dy}})
    return ev


def rel_step(dx, dy):
    ev = rel_events(dx, dy)
    if ev:
        cmd(pointer(ev))


def move_rel(dx, dy):
    # at most 100 px per axis per event, 0.03 s apart; the last event is followed by 0.2 s
    while dx or dy:
        sx = max(-100, min(100, dx))
        sy = max(-100, min(100, dy))
        rel_step(sx, sy)
        dx -= sx
        dy -= sy
        time.sleep(0.03)
    time.sleep(0.2)


def home():
    for _ in range(24):
        rel_step(-100, -100)
        time.sleep(0.03)
    time.sleep(0.2)


def btn_ev(down, button="left"):
    cmd(pointer([{"type": "btn", "data": {"down": down, "button": button}}]))
    time.sleep(0.2)


BATCH_BTN = {"down": ("left", True), "up": ("left", False), "rdown": ("right", True), "rup": ("right", False),
             "mdown": ("middle", True), "mup": ("middle", False), "wup": ("wheel-up", True), "wdn": ("wheel-down", True)}


def batch(toks):
    if len(toks) > 4:
        raise SystemExit("qmp-drive: batch: %d packets do not fit QEMU's 16-byte PS/2 queue (4 at most)" % len(toks))
    out = b""
    for tok in toks:
        ev = []
        for t in tok.split("+"):
            if t in BATCH_BTN:
                ev.append({"type": "btn", "data": {"down": BATCH_BTN[t][1], "button": BATCH_BTN[t][0]}})
            elif re.fullmatch(r"mv-?\d+,-?\d+", t):
                ev += rel_events(*map(int, t[2:].split(",")))
            else:
                raise SystemExit("qmp-drive: batch: unknown event " + repr(t))
        out += (json.dumps(pointer(ev)) + "\n").encode()
    qf.flush()
    q.sendall(out)
    for _ in toks:
        reply()
    time.sleep(0.2)


# ---- the gate (tools/ui_hostile.kr) -------------------------------------------------------------


def gate_find():
    """the file offset of the state word of the one block that is waiting, or None. Holes are skipped with
    SEEK_DATA and the rest is read, not mapped: a mapping would allocate every page it looks at"""
    want = GATE_MAGIC + struct.pack("<Q", 1)
    hits = []
    fd = os.open(RAM_PATH, os.O_RDONLY)
    try:
        end = os.fstat(fd).st_size
        at = 0
        while at < end:
            try:
                at = os.lseek(fd, at, os.SEEK_DATA)
            except OSError:
                break
            stop = os.lseek(fd, at, os.SEEK_HOLE)
            while at < stop:
                b = os.pread(fd, min(1 << 22, stop - at) + len(want), at)
                i = b.find(want)
                while i >= 0:
                    if at + i not in hits:
                        hits.append(at + i)
                    i = b.find(want, i + 1)
                at += 1 << 22
    finally:
        os.close(fd)
    if len(hits) > 1:
        raise SystemExit("qmp-drive: %d gates are waiting, not one" % len(hits))
    return hits[0] + len(GATE_MAGIC) if hits else None


def waitgate():
    if not RAM_PATH:
        raise SystemExit("qmp-drive: waitgate needs QMP_RAM, the file the guest's RAM is in")
    deadline = time.time() + WAIT_CAP
    while time.time() < deadline:
        at = gate_find()
        if at is not None:
            return at
        time.sleep(0.1)
    raise SystemExit("qmp-drive: timed out: no guest program came to the gate")


def opengate(at):
    if at is None:
        raise SystemExit("qmp-drive: opengate without waitgate")
    fd = os.open(RAM_PATH, os.O_RDWR)
    if os.pread(fd, 8, at) != struct.pack("<Q", 1):
        raise SystemExit("qmp-drive: the program at the gate is gone")
    os.pwrite(fd, struct.pack("<Q", 2), at)
    os.close(fd)


def serial_text():
    with lock:
        return bytes(received).decode("latin-1")


def last_window():
    m = re.findall(r"^\[ui\] window (\d+) (\d+) (\d+) (\d+)\s*$", serial_text(), re.M)
    if not m:
        raise SystemExit("qmp-drive: no `[ui] window` line in the serial log yet")
    return tuple(int(v) for v in m[-1])


def rect_of(name):
    m = re.findall(r"^hello: rect " + re.escape(name) + r" (\d+) (\d+) (\d+) (\d+)\s*$", serial_text(), re.M)
    if not m:
        raise SystemExit("qmp-drive: no `hello: rect %s` line in the serial log" % name)
    return tuple(int(v) for v in m[-1])


def point(args):
    """(x, y, rest) from `<x> <y> ...` or `@<name> ...`"""
    if args[0].startswith("@"):
        wx, wy, ww, wh = last_window()
        n = args[0][1:]
        if n == "title":
            return wx + 40, wy + 12, args[1:]
        if n == "close":
            return wx + ww - 15, wy + 12, args[1:]
        if n == "closeout":
            # in the title, just LEFT of the 20 px close box (a 24 px box would include it)
            return wx + ww - 22, wy + 12, args[1:]
        x, y, w, h = rect_of(n)
        return wx + x + w // 2, wy + 24 + y + h // 2, args[1:]
    return int(args[0]), int(args[1]), args[2:]


def goto(x, y):
    home()
    move_rel(x, y)


def screendump(path):
    cmd({"execute": "screendump", "arguments": {"filename": path}})


def waitlit(x, y):
    path = log_path + ".lit.ppm"
    deadline = time.time() + WAIT_CAP
    while time.time() < deadline:
        screendump(path)
        w, h, px = read_ppm(path)
        if x < w and y < h and px[(y * w + x) * 3:(y * w + x) * 3 + 3] != b"\0\0\0":
            break
        time.sleep(0.1)
    else:
        print("qmp-drive: timed out waiting for the pixel", x, y, file=sys.stderr)
    os.unlink(path)


def waitbox(x, y, r, g, b, on):
    path = log_path + ".box.ppm"
    want = bytes((r, g, b))
    deadline = time.time() + WAIT_CAP
    while time.time() < deadline:
        screendump(path)
        w, h, px = read_ppm(path)
        hits = [px[(yy * w + xx) * 3:(yy * w + xx) * 3 + 3] == want
                for yy in range(y - 2, y + 3) for xx in range(x - 2, x + 3) if 0 <= xx < w and 0 <= yy < h]
        if len(hits) == 25 and (all(hits) if on else not any(hits)):
            break
        time.sleep(0.02)
    else:
        print("qmp-drive: timed out waiting for the box", x, y, "on" if on else "off", file=sys.stderr)
    if os.path.exists(path):
        os.unlink(path)


def key_ev(q, down):
    cmd({"execute": "input-send-event", "arguments": {"events": [
        {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": q}}}]}})


def read_ppm(path):
    d = open(path, "rb").read()
    toks = []
    i = 0
    while len(toks) < 4:
        while d[i:i + 1].isspace():
            i += 1
        if d[i:i + 1] == b"#":
            while d[i:i + 1] != b"\n":
                i += 1
            continue
        j = i
        while not d[j:j + 1].isspace():
            j += 1
        toks.append(d[i:j])
        i = j
    i += 1
    if toks[0] != b"P6" or toks[3] != b"255":
        raise ValueError("not a P6 255 PPM")
    return int(toks[1]), int(toks[2]), d[i:]


def region_diff(dump, ref, origin, mask):
    """pixels of the reference's w x h that differ from the dump at origin, outside the mask rect
    (x, y, w, h in client coordinates) -- or -1 when the dump cannot hold the region"""
    dw, dh, dp = dump
    rw, rh, rp = ref
    ox, oy = origin
    if ox + rw > dw or oy + rh > dh:
        return -1
    bad = 0
    for y in range(rh):
        a = rp[y * rw * 3:(y + 1) * rw * 3]
        o = ((oy + y) * dw + ox) * 3
        b = dp[o:o + rw * 3]
        if a == b:
            continue
        for x in range(rw):
            if mask and mask[0] <= x < mask[0] + mask[2] and mask[1] <= y < mask[1] + mask[3]:
                continue
            if a[x * 3:x * 3 + 3] != b[x * 3:x * 3 + 3]:
                bad += 1
    return bad


def settle(args):
    dump_path, ref_path = args[0], args[1]
    mask = rect_of(args[2]) if len(args) > 2 else None
    home()
    wx, wy, ww, wh = last_window()
    ref = read_ppm(ref_path)
    name = os.path.basename(ref_path)
    if name.endswith(".ppm"):
        name = name[:-4]
    t0 = time.time()
    bad = -1
    while time.time() - t0 < 60:
        screendump(dump_path)
        bad = region_diff(read_ppm(dump_path), ref, (wx, wy + 24), mask)
        if bad == 0:
            break
        time.sleep(0.5)
    with open(log_path + ".settle", "a") as f:
        f.write("settle %s %s %d\n" % (name, "ok" if bad == 0 else "FAIL", bad))


gate = None
for raw in open(script):
    line = raw.rstrip("\n")
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    op, _, arg = line.partition(" ")
    if op == "sleep":
        time.sleep(float(arg))
    elif op == "type":
        type_text(arg.replace("\\n", "\n"))
    elif op == "key":
        for k in arg.split():
            keys(k)
    elif op == "wheel":
        button, n = arg.split()
        for _ in range(int(n)):
            for down in (True, False):
                cmd(pointer([{"type": "btn", "data": {"down": down, "button": button}}]))
                time.sleep(0.05)
        time.sleep(0.2)
    elif op in ("serial", "wait") and ser is None:
        raise SystemExit("qmp-drive: '%s' on a guest driven with no serial port" % op)
    elif op == "serial":
        ser.sendall(serial_bytes(arg))
        time.sleep(0.3)
    elif op == "wait":
        n, _, text = arg.partition(" ")
        deadline = time.time() + WAIT_CAP
        while time.time() < deadline:
            with lock:
                if received.count(text.encode()) >= int(n):
                    break
            time.sleep(0.2)
        else:
            print("qmp-drive: timed out waiting for", n, "x", repr(text), file=sys.stderr)
    elif op in ("waitl", "waitp"):
        n, _, text = arg.partition(" ")
        deadline = time.time() + WAIT_CAP
        while time.time() < deadline:
            with lock:
                raw = bytes(received).decode("latin-1")
            lines = [re.sub(r"\x1b\[[0-9;]*[a-zA-Z]|\x1b", "", l).strip("\r ") for l in raw.split("\n")]
            if sum(1 for l in lines if (l == text if op == "waitl" else l.startswith(text))) >= int(n):
                break
            time.sleep(0.2)
        else:
            print("qmp-drive: timed out waiting for", n, "x line" if op == "waitl" else "x line starting", repr(text), file=sys.stderr)
    elif op == "batch":
        batch(arg.split())
    elif op == "waitgate":
        gate = waitgate()
    elif op == "opengate":
        opengate(gate)
        gate = None
    elif op == "flood":
        n, dx, dy = map(int, arg.split())
        for _ in range(n):
            rel_step(dx, dy)
            time.sleep(0.02)
        time.sleep(0.2)
    elif op == "packets":
        with open(log_path + ".settle", "a") as f:
            f.write("packets %s %d\n" % (arg.strip(), packets))
    elif op in ("kdown", "kup"):
        key_ev(arg.strip(), op == "kdown")
        time.sleep(0.15)
    elif op == "kflood":
        k, n = arg.split()
        for _ in range(int(n)):
            key_ev(k, True)
            time.sleep(0.01)
        time.sleep(0.2)
    elif op == "waitlit":
        waitlit(*map(int, arg.split()))
    elif op == "waitbox":
        a = arg.split()
        if len(a) != 6 or a[5] not in ("on", "off"):
            raise SystemExit("qmp-drive: waitbox takes <x> <y> <r> <g> <b> on|off")
        waitbox(*map(int, a[:5]), a[5] == "on")
    elif op == "chord":
        keys(*arg.split("+"))
    elif op == "home":
        home()
    elif op == "down":
        btn_ev(True)
    elif op == "up":
        btn_ev(False)
    elif op in ("rdown", "rup", "mdown", "mup"):
        btn_ev(op.endswith("down"), "right" if op[0] == "r" else "middle")
    elif op == "move":
        a = arg.split()
        if a[0].startswith("@"):
            x, y, _ = point(a)
            goto(x, y)
        else:
            move_rel(int(a[0]), int(a[1]))
    elif op == "click":
        x, y, _ = point(arg.split())
        goto(x, y)
        btn_ev(True)
        btn_ev(False)
    elif op == "drag":
        x, y, rest = point(arg.split())
        goto(x, y)
        btn_ev(True)
        move_rel(int(rest[0]), int(rest[1]))
        btn_ev(False)
    elif op == "screendump":
        screendump(arg.strip())
    elif op == "settle":
        settle(arg.split())
    elif op == "mark":
        label, _, text = arg.partition(" ")
        with open(log_path + ".settle", "a") as f:
            f.write("mark %s %d\n" % (label, serial_text().count(text)))
    elif op == "quit":
        try:
            cmd({"execute": "quit"})
        except SystemExit:
            pass
        break
log.close()
