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
#
# Script, one step per line, '#' comments:
#   sleep <seconds>
#   type <text>          printable ASCII; \n is Enter
#   key <qcode> ...      e.g. left home pgup delete ret
#   wheel <button> <n>   wheel-up or wheel-down, n notches
#   serial <text>        raw bytes to the serial port; \e is ESC, \n newline
#   wait <n> <text>      until text has appeared n times in the serial log
#                        (60 s cap; a timeout is reported, not fatal)
#   quit
#
# PACING IS PART OF THE PROTOCOL. send-key holds each key for 100 ms by default,
# so keys sent faster than that overlap and the guest sees chords. Measured: at
# 40 ms per key the tail of a line went missing; at 150 ms nothing did.
import json, socket, sys, threading, time

qmp_path, ser_path, script, log_path = sys.argv[1:5]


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
ser = connect(ser_path)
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


def keys(*qcodes):
    cmd({"execute": "send-key",
         "arguments": {"keys": [{"type": "qcode", "data": k} for k in qcodes]}})
    time.sleep(0.15)


def type_text(t):
    for ch in t:
        if ch.isalpha() and ch.isupper():
            keys("shift", ch.lower())
        else:
            keys(NAMES.get(ch, ch))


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
                cmd({"execute": "input-send-event", "arguments": {"events": [
                    {"type": "btn", "data": {"down": down, "button": button}}]}})
                time.sleep(0.05)
        time.sleep(0.2)
    elif op == "serial":
        ser.sendall(arg.replace("\\e", "\x1b").replace("\\n", "\n").encode())
        time.sleep(0.3)
    elif op == "wait":
        n, _, text = arg.partition(" ")
        deadline = time.time() + 60
        while time.time() < deadline:
            with lock:
                if received.count(text.encode()) >= int(n):
                    break
            time.sleep(0.2)
        else:
            print("qmp-drive: timed out waiting for", n, "x", repr(text), file=sys.stderr)
    elif op == "quit":
        try:
            cmd({"execute": "quit"})
        except SystemExit:
            pass
        break
log.close()
