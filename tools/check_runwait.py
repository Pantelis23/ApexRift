#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# tools/check_runwait.py -- every ui-x86 step script waits for the RIGHT thing after a run.
#
# WHY THIS EXISTS. The compositor forgets the PS/2 keyboard and mouse when an app takes its surface
# (comp_layer_take, before `[ui] window` prints) and again when it lets it go (comp_layer_release,
# before `[ui] closed`): comp_pc_input_forget() -> ps2_discard(). A key sent while that is still
# ahead is thrown away. The hostile group typed `run0 /h.arx --fastinfo` and then `termdump` with
# nothing between, and under host load (1 gate run in 5) the termdump's keys went in the release's
# discard: the 5th dump was never taken, uix_dump read every later dump one off, and seven rows went
# red. A `sleep` only makes that rarer, so a sleep is not a wait.
#
# THE RULE, per step script (one per desktop group):
#   * After `type run ...` (or run0) that opens a surface, the next INPUT (type, key, chord, serial,
#     wheel, kdown/kup, kflood, and every mouse step: click, drag, move, home, down/up and the right
#     and middle buttons, batch, flood) waits for one of:
#       - `wait <k> [ui] window`, k being exactly this run's window (counted from the start), or a
#         `waitbox ... on` (the window's close box drawn; a group with no serial port), or an app line
#         from AFTER_SURFACE (printed only after the app's first UI call took its surface): the app
#         has its keyboard, input goes to it;
#       - `wait <k> [ui] closed`, k being exactly the next close: input goes to the shell again.
#   * While an app runs, shell input (any typed line, `type ...\n`) must wait for `wait <k> [ui] closed`
#     (or `waitbox ... off` after an `on`), whatever wait came before: the release's discard is the one
#     that ate the hostile termdump, and a window or an app line does not mean the app has ended.
#   * k is counted, for every wait: a count no larger than one an earlier wait for the same text already
#     reached returns at once and proves nothing (a window, a close, `rx ring up`, `termdump end`).
#   * A run whose mode never takes a surface is EXEMPT (EXEMPT, with the reason). The exemption is
#     anchored at run time (`runtime`, ui-x86's XRUN rows): each group's serial log has as many
#     `[ui] window` and `[ui] closed` lines as this model expects, and no exempt mode's own line, so an
#     exempt mode that starts opening a window turns that row red. How many exempt runs each group has
#     is pinned (EXEMPT_RUNS).
#   * The last typed command before `quit` is waited for (its own output, a termdump, a window): a quit
#     after a sleep may kill it before its file is written (nouart's `ui > /u.txt`).
#   * A mode whose gate stands BEFORE its surface (GATE_FIRST) may take input between `waitgate`
#     and `opengate`: that input is MEANT to meet the take's discard.
#
# usage: check_runwait.py check <test.sh>       every `cat > "$UX/<g>.steps" <<UXEOF` heredoc
#        check_runwait.py runtime <steps> <g> <log>
#                                                the boot's serial log against the steps the driver ran: as many
#                                                `[ui] window` / `[ui] closed` lines as the model expects, and no
#                                                exempt mode's marker line (so no exempt run had a surface)
#        check_runwait.py selftest              the synthetic scripts that must be refused
import re, sys

# Modes that never take a surface: the reason, and a line only that mode prints. The desktop console goes to
# serial ONLY while a surface exists (comp_pc.kr, D5: take sets serial_echo, release puts it back), so the marker
# on serial is proof the exempt run had a surface. Totals alone could cancel (an exempt run that opens a window and
# a run that fails to open one), so every exempt mode has a marker.
EXEMPT = {
    "--ring0": ("run0 runs it in the kernel's own ring, where every UI call is refused (no surface)", "ui_hostile: clock "),
    "--fastexit": ("prints and exits through the SYSCALL door before any UI call", "ui_hostile: fastexit"),
    "--gate": ("stands at the gate, prints its line, then exits 0; it never makes a UI call", "ui_hostile: gate"),
}
# How many exempt runs each group has; a group not named has none.
EXEMPT_RUNS = {"hostile": 2, "edges": 2, "lost": 2}
# Modes whose gate comes before the first UI call: input at that gate is meant to be discarded.
GATE_FIRST = {"--late": "THE GATE first, with no surface yet: the input there must be lost to the take"}
# App lines printed only after the app's first UI call returned, so after the take's discard.
AFTER_SURFACE = (
    ("ui_hostile: info 1", "surface_info answered 1: the surface exists"),
    ("ui_hostile: waiting", "printed after surface_info (--ignore-quit)"),
    ("ui_hostile: quit seen", "printed after event_wait returned a quit"),
    ("ui_hostile: events", "printed after surface_info (--events, --late)"),
    ("ui_hostile: ev ", "an event delivered through event_wait"),
    ("hello: clock", "hello sets its clock label after its window is up"),
)
# `[ui] window` lines no step waits for: a window moved by a drag the script does not wait on.
UNWAITED_MOVES = {"edges": (1, "the drag at the fourth --events run's gate moves the window; the next wait is its close")}
# Groups whose serial log cannot be counted.
NO_SERIAL = {"nouart": "-serial none: XB11 reads `ui: last window` from the disk instead"}

INPUT = {"type", "key", "chord", "serial", "wheel", "kdown", "kup", "kflood", "click", "drag", "move",
         "home", "down", "up", "rdown", "rup", "mdown", "mup", "batch", "flood"}
NEUTRAL = {"sleep", "settle", "screendump", "mark", "packets", "waitlit"}
WAITS = {"wait", "waitl", "waitp", "waitbox"}


# The shell's commands the scripts type: a typed word followed by Enter while an app runs is a shell command sent in
# two steps (`type termdump`, `key ret`), the same race as `type termdump\n`. Every word a script types as a shell
# line (`type <word> ...\n` in shell state) joins this set for that script.
SHELL_WORDS = {"termdump", "ui", "clear", "run", "run0", "import", "rec", "echo", "uihang", "tz"}


def keystrokes(op, arg):
    """What a step sends as the guest's line editor sees it: characters, "backspace" and "ret". Every step that can
    send the ret qcode is an Enter (key, chord, kdown, kup, kflood); single-character qcodes and spc are text."""
    if op == "type":
        return list(arg.replace("\\n", "\n").replace("\n", "")) + (["ret"] if "\\n" in arg else [])
    if op == "key":
        out = []
        for q in arg.split():
            if q in ("ret", "kp_enter"):
                out.append("ret")
            elif q == "backspace":
                out.append("backspace")
            elif q == "spc":
                out.append(" ")
            elif len(q) == 1:
                out.append(q)
        return out
    if op == "chord":
        return ["ret"] if set(arg.split("+")) & {"ret", "kp_enter"} else []
    if op in ("kdown", "kup", "kflood"):
        return ["ret"] if arg.split()[:1] and arg.split()[0] in ("ret", "kp_enter") else []
    return []


def check(steps, group):
    """(violations, model) for one step script."""
    bad = []
    words = set(SHELL_WORDS) | {m.group(1) for m in re.finditer(r"^type (\S+)[^\n]*\\n[ \t]*$", steps, re.M)}
    pending = ""                   # what was typed at the app since its last Enter
    state, mode, at_gate, boxed = "shell", None, False, False
    runs = exempt = 0
    used = set()
    typed = None                   # the last `type` step after the last wait
    seen = {}                      # the highest count any wait has named, per text
    windows = closes = 0           # the next window / close a wait may name is +1
    open_ = 0                      # 1 while a run with a surface has not closed
    for n, raw in enumerate(steps.split("\n"), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        op, _, arg = line.partition(" ")
        where = "%s step %d `%s`" % (group, n, line[:60])
        if op == "quit":
            if typed:
                bad.append("%s: `%s` is typed after the last wait, so the quit may kill the command before it is done"
                           % (where, typed))
            break                  # qmp-drive stops here too
        if op == "waitgate":
            if state == "launched" and mode in GATE_FIRST:
                at_gate = True
            continue
        if op == "opengate":
            at_gate = False
            continue
        if op in WAITS:
            typed = None
        if op == "type":
            typed = line[:40]
        if op in INPUT:
            if state == "launched" and not at_gate:
                bad.append("%s: input before the run's window or close was waited for "
                           "(a sleep is not a wait)" % where)
            elif state in ("launched", "app") and op == "type" and "\\n" in arg:
                bad.append("%s: shell input (a typed line) while an app runs: wait for its [ui] closed first, "
                           "a window or an app line does not end the app" % where)
            if state in ("launched", "app"):
                for ev in keystrokes(op, arg):
                    if ev == "ret":
                        w = pending.split()[0] if pending.split() else ""
                        if w in words:
                            bad.append("%s: Enter after `%s`, a shell command, while an app runs: the command is sent "
                                       "in two steps, and the close must be waited for first" % (where, w))
                        pending = ""
                    elif ev == "backspace":
                        pending = pending[:-1]
                    else:
                        pending += ev
            if op == "type" and state == "shell":
                m = re.match(r"(run0?) (\S+)(.*)$", arg)
                if m:
                    runs += 1
                    md = re.search(r"(?:^| )(--[\w-]+)", m.group(3))
                    md = md.group(1) if md else ""
                    used.add(md)
                    if md in EXEMPT:
                        exempt += 1
                    else:
                        state, mode, open_, at_gate, boxed = "launched", md, 1, False, False
                        windows += 1
            continue
        if op in WAITS:
            if op == "waitbox":
                f = arg.split()
                if len(f) != 6 or f[5] not in ("on", "off"):
                    bad.append("%s: waitbox takes x y r g b on|off" % where)
                    continue
                if f[5] == "on":
                    if state != "launched":
                        bad.append("%s: a window seen with no run waiting for one" % where)
                    state, boxed = "app", True
                else:
                    if state != "app" or not boxed:
                        bad.append("%s: `off` with no `on` before it proves nothing" % where)
                    state, open_, mode, boxed, pending = "shell", 0, None, False, ""
                    closes += 1
                continue
            k, _, text = arg.partition(" ")
            if not k.isdigit():
                bad.append("%s: no count" % where)
                continue
            k = int(k)
            if k <= seen.get(text, 0):
                bad.append("%s: an earlier wait already reached %d x this text, so this one returns at once"
                           % (where, seen[text]))
            seen[text] = max(k, seen.get(text, 0))
            if op == "wait" and text == "[ui] window":
                if state == "launched":
                    if k != windows:
                        bad.append("%s: this run's window is number %d, the wait names %d" % (where, windows, k))
                    state = "app"
                elif state == "app":
                    if k != windows + 1:
                        bad.append("%s: a moved window is number %d, the wait names %d" % (where, windows + 1, k))
                    windows += 1
                else:
                    bad.append("%s: a window wait with no app running" % where)
                continue
            if op == "wait" and text == "[ui] closed":
                if state == "shell":
                    bad.append("%s: a close wait with no app running" % where)
                if k != closes + 1:
                    bad.append("%s: the next close is number %d, the wait names %d" % (where, closes + 1, k))
                closes, state, open_, mode, pending = closes + 1, "shell", 0, None, ""
                continue
            if state == "launched" and any(text.startswith(p) for p, _ in AFTER_SURFACE):
                state = "app"
            continue
        if op in NEUTRAL:
            continue
        bad.append("%s: a step this checker does not know (teach it the step's kind)" % where)
    want = EXEMPT_RUNS.get(group, 0)
    if exempt != want:
        bad.append("%s: %d exempt runs, %d declared in EXEMPT_RUNS" % (group, exempt, want))
    moves = UNWAITED_MOVES.get(group, (0, ""))[0]
    model = {"modes": used, "runs": runs, "exempt": exempt, "windows": windows + moves, "closes": closes, "open": open_}
    return bad, model


def heredocs(text):
    return re.findall(r'^[ \t]*cat > "\$UX/(\w+)\.steps" <<\'?UXEOF\'?\n(.*?)^UXEOF$', text, re.M | re.S)


SELFTEST = [
    # (what, script, a fragment of the refusal)
    ("type after a run, no wait", "type run /h.arx --tickcheck\\n\ntype termdump\\n", "input before"),
    ("a sleep is not a wait", "type run /h.arx\\n\nsleep 9\ntype ui\\n", "input before"),
    ("key after a run", "type run /h.arx\\n\nkey ret", "input before"),
    ("chord after a run", "type run /h.arx\\n\nchord ctrl+alt+q", "input before"),
    ("serial after a run", "type run /h.arx\\n\nserial \\x03", "input before"),
    ("click after a run", "type run /h.arx\\n\nclick 100 400", "input before"),
    ("move after a run", "type run /h.arx\\n\nmove 5 5", "input before"),
    ("batch after a run", "type run /h.arx\\n\nbatch down up", "input before"),
    ("wheel after a run", "type run /h.arx\\n\nwheel wheel-down 1", "input before"),
    ("a stale window count", "type run /h.arx\\n\nwait 1 [ui] closed\ntype run /h.arx\\n\nwait 1 [ui] window", "window is number 2"),
    ("a stale close count", "type run /h.arx\\n\nwait 1 [ui] closed\ntype run /h.arx\\n\nwait 1 [ui] closed", "next close is number 2"),
    ("an app line that may come before the surface", "type run /h.arx --tickcheck\\n\nwaitl 1 ui_hostile: wait 0\ntype ui\\n", "input before"),
    ("a run0 of a mode that takes a surface", "type run0 /h.arx --fastinfo\\n\ntype ui\\n", "input before"),
    ("input at the gate of a mode that is not gate-first", "type run /h.arx --events\\n\nwaitgate\ntype k", "input before"),
    ("waitbox off with no on", "type run /h.arx\\n\nwaitbox 1 1 0 0 0 off\ntype ui\\n", "proves nothing"),
    ("an undeclared exempt run", "type run /h.arx --gate\\n\ntype ui\\n", "0 declared"),
    ("a window wait in place of the close", "type run0 /h.arx --fastinfo\\n\nwait 1 [ui] window\ntype termdump\\n", "while an app runs"),
    ("an app line in place of the close", "type run /h.arx --tickcheck\\n\nwaitl 1 ui_hostile: info 1\ntype ui\\n", "while an app runs"),
    ("a wait the boot already satisfied, before quit", "wait 1 rx ring up\ntype ui\\n\nwait 1 rx ring up\nquit", "returns at once"),
    ("a stale termdump wait", "type termdump\\n\nwait 1 termdump end\ntype termdump\\n\nwait 1 termdump end", "returns at once"),
    ("a shell command typed, then Enter, while an app runs", "type run /h.arx\\n\nwait 1 [ui] window\ntype termdump\nkey ret", "a shell command, while an app runs"),
    ("a shell word sent by key, then Enter", "type run /h.arx\\n\nwait 1 [ui] window\nkey t e r m d u m p ret", "a shell command, while an app runs"),
    ("a shell word, then Enter by kdown", "type run /h.arx\\n\nwait 1 [ui] window\ntype termdump\nkdown ret", "a shell command, while an app runs"),
    ("a shell word, then Enter by kflood", "type run /h.arx\\n\nwait 1 [ui] window\ntype termdump\nkflood ret 1", "a shell command, while an app runs"),
    ("a shell word, then Enter by a chord", "type run /h.arx\\n\nwait 1 [ui] window\ntype termdump\nchord shift+ret", "a shell command, while an app runs"),
    ("a shell word left after a backspace, then Enter", "type run /h.arx\\n\nwait 1 [ui] window\ntype uix\nkey backspace ret", "a shell command, while an app runs"),
    ("a quit straight after a typed command", "type ui > /u.txt\\n\nsleep 3\nquit", "may kill the command"),
    ("an unknown step", "type run /h.arx\\n\nwait 1 [ui] window\nfrobnicate", "does not know"),
]
SELFPASS = [
    ("a window wait", "type run /h.arx\\n\nwait 1 [ui] window\ntype q\nwait 1 [ui] closed\ntype ui\\n"),
    ("an app line after the surface", "type run /h.arx --events\\n\nwaitl 1 ui_hostile: events\ntype q\nserial \\x03\nwait 1 [ui] closed"),
    ("a close wait", "type run /h.arx --tickcheck\\n\nwait 1 [ui] closed\ntype ui\\n"),
    ("the box on and off", "type run /h.arx\\n\nwaitbox 1 1 0 0 0 on\nwaitbox 1 1 0 0 0 off\ntype ui\\n"),
    ("Enter after text the app edits", "type run /h.arx\\n\nwait 1 [ui] window\ntype abc\nkey left backspace ret\nserial \\x03\nwait 1 [ui] closed"),
    ("nothing after quit is driven", "type run /h.arx\\n\nwait 1 [ui] closed\nquit\ntype run /h.arx\\n\ntype q"),
    ("input at a gate-first gate", "type run /h.arx --late\\n\nwaitgate\ntype q\nopengate\nwaitl 1 ui_hostile: events\ntype z"),
]


def selftest():
    out = []
    for what, s, frag in SELFTEST:
        bad, _ = check(s, "selftest")
        if not any(frag in b for b in bad):
            out.append("not refused: %s (%s)" % (what, "; ".join(bad) or "no violation"))
    for what, s in SELFPASS:
        bad, _ = check(s, "selftest")
        if bad:
            out.append("refused: %s (%s)" % (what, bad[0]))
    return out, len(SELFTEST), len(SELFPASS)


def main():
    if sys.argv[1:2] == ["selftest"]:
        out, nr, np_ = selftest()
        for o in out:
            print("selftest " + o)
        print("selftest %d refused, %d passed, %d wrong" % (nr, np_, len(out)))
        sys.exit(1 if out else 0)
    if sys.argv[1:2] == ["runtime"]:
        bad, m = check(open(sys.argv[2]).read(), sys.argv[3])
        log = open(sys.argv[4], encoding="latin-1").read().split("\n")
        gw = sum(1 for l in log if l.startswith("[ui] window "))
        gc = sum(1 for l in log if l == "[ui] closed")
        if (gw, gc) != (m["windows"], m["closes"]):
            bad.append("%d [ui] window / %d [ui] closed lines, the steps predict %d / %d"
                       % (gw, gc, m["windows"], m["closes"]))
        for md in sorted(m["modes"]):
            mk = EXEMPT.get(md, (None, None))[1]
            hit = [l for l in log if mk and l.startswith(mk)]
            if hit:
                bad.append("the exempt %s run had a surface: its line [%s] is on serial" % (md, hit[0]))
        for b in bad:
            print("violation " + b)
        print("windows %d closes %d" % (gw, gc))
        sys.exit(1 if bad else 0)
    if sys.argv[1:2] == ["check"]:
        groups = heredocs(open(sys.argv[2]).read())
        allbad, used = [], set()
        for g, body in groups:
            bad, m = check(body, g)
            allbad += bad
            used |= m["modes"]
            print("group %s runs %d exempt %d windows %d closes %d open-at-quit %d"
                  % (g, m["runs"], m["exempt"], m["windows"], m["closes"], m["open"]))
        names = [g for g, _ in groups]
        for d, what in ((EXEMPT_RUNS, "EXEMPT_RUNS"), (UNWAITED_MOVES, "UNWAITED_MOVES"), (NO_SERIAL, "NO_SERIAL")):
            for g in d:
                if g not in names:
                    allbad.append("%s names group %s, which has no step script" % (what, g))
        for md, (_, mk) in EXEMPT.items():
            if not mk:
                allbad.append("%s is exempt with no marker line: its exemption is anchored by totals only" % md)
        for md in list(EXEMPT) + list(GATE_FIRST):
            if md not in used:
                allbad.append("%s is declared, and no step script runs it" % md)
        for b in allbad:
            print("violation " + b)
        print("groups %d violations %d" % (len(groups), len(allbad)))
        sys.exit(1 if allbad or not groups else 0)
    sys.exit("usage: check_runwait.py check <test.sh> | runtime <steps> <group> <log> | selftest")


if __name__ == "__main__":
    main()
