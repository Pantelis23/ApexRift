#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Every script that can reach the phone asks tools/handset_guard.sh first.

READS ONLY. It never runs one of those scripts: a broken guard would then be found by
flashing the phone. The guard itself touches nothing, so that one file is run.

A script reaches the phone when a line of its code names fastboot, adb, the console device or
the console tool, or names another script that does, in any spelling: a path, a bare name, a word in a
list. It flashes when it names fastboot or a script that flashes. All of it is worked
out from the text, so a new script is covered the day it is written. The scan covers every .sh
and .py under the root, tools/, tests/ and ci/.

IT IS A TEXT CHECK, AND THESE ARE ITS LIMITS. It follows names, not values: data flow through anything built at run
time -- a name put together from pieces, a path read from a file or a command's output, an argument handed on further
than the pinned blocks below, what a person types -- is out of its reach. The excuse tables, the variable pins, the
pinned blocks and the read-only rules for Python close the routes found so far, by exact text; a route nobody has
named is not seen. THE BACKSTOP IS AT RUN TIME: every phone script sources tools/handset_guard.sh before it does
anything, and since 2026-12-28 that guard REFUSES UNLESS ASKED (user decision 2026-12-21, "Require a yes"): every mode
needs APEX_HANDSET=1, exactly; `mutant` and `flash` need APEX_MUTANT=1 or APEX_FLASH=1 on top; APEX_NO_HANDSET (any
non-empty value) refuses all of them and wins over APEX_HANDSET=1 (exit 5). So a route this scan misses still meets a
no, unless the person running it typed the yes. This check makes sure every phone script still asks, and that the
guard and hardtest.sh still default to no; it cannot prove that nothing else reaches the phone.

NOT SEEN either: scripts outside these folders (the ledger, scratch trees). A script found by a glob is not followed; each asks for
itself. And only the name says that a script swaps mutants in: one that edits a kernel and is
not called mutate_* passes with `talk`. Name such a script mutate_*. A command over the network is not seen either; no script
here opens a session to the phone.
"""
import functools, glob, hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GUARD = "tools/handset_guard.sh"
SELF = "tools/check_handset_guard.py"
DIRECT = re.compile(r"fastboot|ttyACM|/dev/serial|/dev/apexrift|krconsole|\badb\b")
# Text that names the phone's scripts and runs nothing. NOT AN EXCUSE FOR THE FILE: only these LINES are cut, every
# other line still counts, so a file that is here today and flashes tomorrow is found. Each entry is one line of today's
# text, EXACT and WHOLE, indentation included, compared with == (no pattern, no wildcard): a wildcard would bless a
# `$(...)` or a `; cmd` written inside it. A line that changes stops being excused and must be pinned again; a pin
# that no longer matches a code line fails as dead. Only lines that name a phone script or tool are here.
NAMED_ONLY = {
    # Builds the console tool and compiles it again to show the errors. Never runs it.
    'tools/build-krconsole.sh': [
        'BIN="$OUTDIR/krconsole"',
        # Compiles the source to a fresh file, $NEW, every call; and the build-failure report.
        '    "$DIR/tools/krconsole.kr" -o "$NEW" >/dev/null 2>&1 || {',
        '    echo "krconsole: BUILD FAILED"',
        '        "$DIR/tools/krconsole.kr" -o "$NEW" 2>&1 | grep -E \'error\' | head -10',
        # Any failure: say why and exit 1. Runs nothing ($BIN was deleted first; the EXIT trap removes $NEW).
        'kc_fail() { echo "krconsole: $1"; exit 1; }',
        # Compare the fresh build's two answers with the tool's two refusal texts.
        'if [ "$kc_rc" != 5 ] || [ "$kc_out" != "REFUSED: krconsole reaches the phone, and APEX_NO_HANDSET is set" ]; then',
        'if [ "$kc_rc" != 5 ] || [ "$kc_out" != "REFUSED: krconsole reaches the phone. Set APEX_HANDSET=1 to allow it" ]; then',
    ],
    # Source files handed to a rule checker, strings inside such a checker, and the row that builds the console tool.
    'test.sh': [
        # The handset-guard section asks whether the build script left a file at its scratch output path; runs nothing.
        '        if [ "$rc" = 1 ] && printf \'%s\\n\' "$out" | grep -qF "$2" && [ ! -e "$1/FAKE-RAN" ] && [ ! -e "$1/build-tools/krconsole" ] \\',
        # ... and no krconsole.new.* left there; and, for the run killed during the witness, that one IS left (the run
        # got past both probes) while nothing is at the path. find only lists; nothing is run.
        '           && [ -z "$(find "$1/build-tools" -name \'krconsole.new.*\')" ]; then',
        '    if [ "$KB_RC" = 137 ] && [ ! -e "$KB.killed/FAKE-RAN" ] && [ ! -e "$KB.killed/build-tools/krconsole" ] \\',
        '       && [ -n "$(find "$KB.killed/build-tools" -name \'krconsole.new.*\')" ]; then',
        'HLOUT="$(python3 - "$BEGSRC" "$DIR/boards/begonia/board_begonia.kr" "$DIR/boards/begonia/mtu3.kr" "$DIR/tools/begonia-swap.sh" "$DIR/boards/begonia/fallback.kr" "$DIR/boards/begonia/link_wifi.kr" "$DIR/arch/arm64/mmu_arm64.kr" "$DIR/net/arsh_srv.kr" <<\'PYEOF\'',
        'SEQ = [\'tools/upload-arx.sh\', \'KSOUT="$(run\', \'KLOUT="$(run\', \'"kexec go"\']',
        "    'begonia-swap.sh uploads then stages then loads then jumps in that order')",
        "    'the known-good fallback fires before the handset gives up and goes to fastboot')",
        '    PASS=$((PASS+1)); echo "  PASS: tools/krconsole.kr builds and the hostsys witness passes"',
        # The session row's own check that build-tools/ is untouched (stat only), its result and its message; and the
        # handset-guard row that cuts that block out (sed -n only) and makes two fake files in a scratch build-tools/.
        'KCO="$(mktemp -d)"; KC_LIVE="$(stat -c \'%i %Y %s\' "$DIR/build-tools/krconsole" "$DIR/build-tools/hostsys_witness" 2>&1)"',
        'KC_NOW="$(stat -c \'%i %Y %s\' "$DIR/build-tools/krconsole" "$DIR/build-tools/hostsys_witness" 2>&1)"',
        'if [ "$KC_RC" = 0 ] && [ "$KC_OUT" = "$KCO/krconsole" ] && [ -x "$KCO/krconsole" ] && [ "$KC_NOW" = "$KC_LIVE" ]; then',
        '    FAIL=$((FAIL+1)); echo "  FAIL: tools/krconsole.kr: exit $KC_RC, build-tools/ $([ "$KC_NOW" = "$KC_LIVE" ] && echo untouched || echo CHANGED): $(printf \'%s\' "$KC_OUT" | head -2 | tr \'\\n\' \' \')"',
        'for KS_F in krconsole hostsys_witness; do',
        'sed -n \'/^# @@krconsole-row begin$/,/^# @@krconsole-row end$/p\' "$DIR/test.sh" > "$KS/row.sh"',
    ],
    # The list of campaigns it skips. It starts each through a glob, and each asks for itself.
    'hardtest.sh': [
        'HANDSET_CAMPAIGNS="mutate_begonia_journal mutate_blockdev_ufs mutate_poweroff mutate_shsplit mutate_ufs_window"',
    ],
    # Its PATCHERS table names mutate_ufs_window.sh, whose anchors it reads as text; it never runs a campaign.
    'tools/check_mutants.py': [
        '    "mutate_ufs_window.sh": ({"run": ("F", 1)}, \'local name="$1" old="$2" expect="$3"\', False),',
    ],
    # Reads begonia-swap.sh as text.
    'tools/check_phobs_wiring.py': [
        '  W28 begonia-swap warns when the Image has an empty blob slot    (controller, 2026-12-07)',
        '  W40 begonia-swap warns before the upload when the jump meets the page rule',
        '    sw = strip_comments(open(os.path.join(ROOT, "tools", "begonia-swap.sh"), encoding="utf-8").read())',
        '    i_up = sw.find(\'tools/upload-arx.sh "$IMG"\')',
        '        why.append("begonia-swap.sh does not run tools/image-slots.sh \\"$IMG\\" before the pre-flight and the upload")',
        '    ok &= row("W28", "begonia-swap warns when the Image has an empty blob slot", not why, "; ".join(why))',
        '    sw = squash(strip_comments(open(os.path.join(ROOT, "tools", "begonia-swap.sh"), encoding="utf-8").read()))',
        '                        < sw.find(\'tools/upload-arx.sh "$IMG"\')):',
        '    ok &= row("W40", "begonia-swap warns before the upload when the jump meets the page rule", not why, "; ".join(why))',
    ],
    # Mutate a copy of begonia-swap.sh or of a campaign, and ask a rule checker about it.
    'tools/mutate_health.sh': [
        'SW="$DIR/tools/begonia-swap.sh"',
        'cut_heredoc \'HLOUT="$(python3 - "$BEGSRC" "$DIR/boards/begonia/board_begonia.kr" "$DIR/boards/begonia/mtu3.kr" "$DIR/tools/begonia-swap.sh" "$DIR/boards/begonia/fallback.kr" "$DIR/boards/begonia/link_wifi.kr" "$DIR/arch/arm64/mmu_arm64.kr" "$DIR/net/arsh_srv.kr" <<\'"\'"\'PYEOF\'"\'"\'\' "$W/handset_health.py" || exit 1',
        'mutate handset "$SW" "[begonia-swap.sh uploads then stages then loads then jumps in that order] the staging steps are dropped" \\',
        'mutate handset "$SW" "[begonia-swap.sh uploads then stages then loads then jumps in that order] the load is hoisted above the stage" \\',
        'mutate handset "$FB" "[the known-good fallback fires before the handset gives up and goes to fastboot] the fallback threshold reaches the give-up point" \\',
    ],
    'tools/mutate_journal.sh': [
        'tool_mutant tools/mutate_begonia_journal.sh "mk""fs" "the handset campaign types the format command"',
    ],
    'tools/mutate_phobs.sh': [
        'TARGETS="core/machine.kr crypto/tls_conn.kr core/txpush.kr core/proglive.kr tests/fixtures/a64_obs_witness.kr core/arxsvc.kr arch/arm64/a64_svc.kr boards/begonia/begonia.kr boards/begonia/mtu3.kr boards/begonia/ufs.kr boards/begonia/kimg.kr boards/begonia/fallback.kr arch/arm64/a64_smp.kr arch/arm64/mmu_arm64.kr tools/a64emu.kr tools/tablepages.kr core/txreplay.kr core/txwedge.kr core/usb_ch9.kr tools/image-slots.sh tools/begonia-swap.sh progs/obs.kr tests/fixtures/obs_prog_fixture.kr"',
        '        core/usb_ch9.kr|tools/image-slots.sh|tools/begonia-swap.sh) wiring ;;',
        'mutate "S3 [w28] begonia-swap does not check the slots" tools/begonia-swap.sh \'tools/image-slots.sh "$IMG" | sed\' \'true | sed\'',
        'mutate "TW70 [w40] the swap never asks the running kernel" tools/begonia-swap.sh \'run 5 "mmu"\' \'run 5 "version"\'',
        'mutate "TW71 [w40] the page rule\'s answer is not printed" tools/begonia-swap.sh \'"$TPW/rule"',
    ],
}
# A variable an excused line binds to a phone tool or script holds it, so it is allowed only on today's exact lines
# (beside the excused ones, which are cut). Any other line that names it, $VAR or ${VAR}, counts as naming what it
# holds: running the tool, or calling the script. Same hole as a variable target in a process line.
VARS = {
    'tools/build-krconsole.sh': {
        'BIN': ('krconsole', [
            'NEW="$BIN.new.$$"',
            'rm -f "$BIN"',
            'mv -f "$NEW" "$BIN"',
            'echo "$BIN"',
        ]),
        # The build just compiled from this tree's source. It is run twice, each under `timeout 10`: with NO
        # ARGUMENTS, APEX_HANDSET removed and APEX_NO_HANDSET=1; then with neither variable and every device it could
        # open pointed at /nonexistent/kb-probe by --dev (the default port and its fallback are read only without
        # --dev), the capture at /dev/null and no session log. The file found at $BIN is never run.
        'NEW': ('krconsole', [
            'NEW="$BIN.new.$$"',
            "trap 'rm -f \"$NEW\"' EXIT",
            'chmod +x "$NEW"',
            'kc_out="$(env -u APEX_HANDSET APEX_NO_HANDSET=1 timeout 10 "$NEW" 2>&1)" || kc_rc=$?',
            'kc_out="$(env -u APEX_HANDSET -u APEX_NO_HANDSET timeout 10 "$NEW" 1 /dev/null --no-log --dev /nonexistent/kb-probe 2>&1)" || kc_rc=$?',
            'mv -f "$NEW" "$BIN"',
        ]),
        'WITNESS': ('krconsole', [
            '    "$DIR/tools/hostsys_witness.kr" -o "$WITNESS" >/dev/null 2>&1 \\',
            'chmod +x "$WITNESS"',
            '"$WITNESS" >/dev/null 2>&1 || {',
            '    "$WITNESS" 2>&1 | grep -E \'FAIL\'',
        ]),
    },
    'tools/mutate_health.sh': {
        'SW': ('tools/begonia-swap.sh', [
            'BAKSW="$W/swap.orig"; cp "$SW" "$BAKSW"',
            'restore() { cp "$BAKH" "$H"; cp "$BAKK" "$K"; cp "$BAKB" "$B"; cp "$BAKBB" "$BB"; cp "$BAKMT" "$MT"; cp "$BAKSW" "$SW"; cp "$BAKFB" "$FB"; cp "$BAKLW" "$LW"; cp "$BAKMM" "$MM"; cp "$BAKAS" "$AS"; }',
            'python3 "$W/handset_health.py" "$B" "$BB" "$MT" "$SW" "$FB" "$LW" "$MM" "$AS" > "$W/s" 2>&1',
            '        else python3 "$reader" "$B" "$BB" "$MT" "$SW" "$FB" "$LW" "$MM" "$AS" > "$W/s" 2>&1; fi',
        ]),
    },
    'tools/mutate_phobs.sh': {
        'TARGETS': ('tools/begonia-swap.sh', [
            'for t in $TARGETS; do mkdir -p "$TMP/orig/$(dirname "$t")"; cp "$t" "$TMP/orig/$t"; done',
            'restore() { for t in $TARGETS; do cp "$TMP/orig/$t" "$t"; done; }',
        ]),
    },
    'hardtest.sh': {
        'HANDSET_CAMPAIGNS': ('mutate_begonia_journal mutate_blockdev_ufs mutate_poweroff mutate_shsplit mutate_ufs_window', [
            'for hname in $HANDSET_CAMPAIGNS $PHONE_IMAGE_CAMPAIGNS; do',
            '    if [ -n "$HANDSET_OFF" ] && printf \'%s\' " $HANDSET_CAMPAIGNS " | grep -q " $mname "; then',
            # Picks the line that hands a LISTED campaign the yes; what it runs is "$mut", from the glob.
            '    if printf \'%s\' " $HANDSET_CAMPAIGNS " | grep -q " $mname "; then',
        ]),
    },
}
# Python a shell file hands phone scripts to as arguments (sys.argv, so no name the scan sees): from the exact opening
# line to its terminator, the body is held to the same read-only lines as an excused .py.
HEREDOC_PY = {
    "test.sh": ('HLOUT="$(python3 - "$BEGSRC" "$DIR/boards/begonia/board_begonia.kr" "$DIR/boards/begonia/mtu3.kr" "$DIR/tools/begonia-swap.sh" "$DIR/boards/begonia/fallback.kr" "$DIR/boards/begonia/link_wifi.kr" "$DIR/arch/arm64/mmu_arm64.kr" "$DIR/net/arsh_srv.kr" <<\'PYEOF\'', "PYEOF"),
}
# Code a phone script is handed to as a value -- a function argument, a loop variable -- where no name the scan sees
# follows it. Each block, from its exact opening line to the first line after it that is exactly its closing line, is
# pinned WHOLE by the sha256 of today's text: any edit inside it fails until a person reads it and pins it again
# (the failure prints the new hash). (file, opening line, closing line, sha256, what it is handed.)
BLOCKS = [
    ("tools/mutate_health.sh", 'mutate () {  # mutate <how: hltest|order|handset|desktop> <file> "[row,row] name" <old> <new>', "}",
     "0d37e718209da62b8e4330c35af290be155b9be2cd245b895caf2db54c093a8d", 'begonia-swap.sh as $file (mutate handset "$SW" ...)'),
    ("tools/mutate_phobs.sh", "judge() {", "}",
     "449473b2822d5a41cc1ff65f88e27947eef0f4ff71829fc2388225524f776cb8", "begonia-swap.sh as $1, from mutate()"),
    ("tools/mutate_phobs.sh", "mutate() {", "}",
     "e9c9a690f22a2a2505df9a9ecaaceadce68d0f23a6d82d5db11e7dc4b1080d0d", "begonia-swap.sh as $file, handed on to judge()"),
    ("hardtest.sh", "for hname in $HANDSET_CAMPAIGNS $PHONE_IMAGE_CAMPAIGNS; do", "done",
     "90cfa44181537c47d844d366dd7a394873c29513ebb04ec9e8b18426ec7caadc", "each handset campaign's name as $hname"),
    ("tools/mutate_journal.sh", "tool_mutant() {  # tool_mutant <file under the copy> <second half of the subcommand> <description>", "}",
     "2678a43904eb1c1a80322113c873772ab90195d576b73217e35fc5f48f1b4c86", "mutate_begonia_journal.sh as $1"),
]
def defines(name, l):
    """True when the line defines a shell function by that name: `function name`, `name ()`, `name()`."""
    return bool(re.search(r"(?:^|[\s;&|({])(?:function\s+%s\b|%s\s*\(\s*\))" % (re.escape(name), re.escape(name)), l))
def fname(start):
    """The function a pinned block opens, or None (a loop)."""
    m = re.match(r"\s*(?:function\s+(\w+)|(\w+)\s*\(\s*\))", start)
    return m and (m.group(1) or m.group(2))
def block(text, start, end):
    """The block's text, or None when its opening line is not there exactly once or it is never closed."""
    lines = text.split("\n")
    if lines.count(start) != 1 or end not in lines[lines.index(start) + 1:]: return None
    i = lines.index(start)
    return "\n".join(lines[i:lines.index(end, i + 1) + 1])
# Lines that only BUILD the console tool, each pinned EXACT and whole like NAMED_ONLY. Unlike NAMED_ONLY they are not
# cut: they skip the device test but keep their words, so the file still counts as calling build-krconsole.sh, and a
# phone line added to that script reaches it. Any other spelling (backticks, the output into a file and read back)
# names krconsole and reaches the phone by itself.
BUILD_ONLY = {
    # The session row: builds the tool into a temporary directory (KRCONSOLE_OUT), never build-tools/; runs nothing.
    "test.sh": ['KC_RC=0; KC_OUT="$(KRCONSOLE_OUT="$KCO" bash "$DIR/tools/build-krconsole.sh" 2>&1)" || KC_RC=$?',
                # The scratch tree for the session row's own check: copies of the script and sources, and the same
                # device-literal-free copy of the tool. Each writes into the scratch only.
                'cp "$DIR/tools/hostsys.kr" "$DIR/tools/hostsys_witness.kr" "$DIR/tools/build-krconsole.sh" "$KS/tools/"; cp "$DIR/std/cstr.kr" "$DIR/std/io.kr" "$KS/std/"',
                'sed -e \'s|"/dev/apexrift"|"/nonexistent/kx-default"|\' -e \'s|"/dev/ttyACM0"|"/nonexistent/kx-fallback"|\' "$DIR/tools/krconsole.kr" > "$KS/tools/krconsole.kr"',
                # The handset-guard section's scratch copy of the console tool. This line REPLACES both device literals
                # with paths under /nonexistent, and the row refuses to run the copy while a "/dev/ string is left in
                # it. The copy is what runs; this line only writes it.
                'sed -e \'s|"/dev/apexrift"|"/nonexistent/kx-default"|\' -e \'s|"/dev/ttyACM0"|"/nonexistent/kx-fallback"|\' "$DIR/tools/krconsole.kr" > "$KX/tools/kc.kr"',
                # The same section's scratch tree for build-krconsole.sh's own check: a copy of the script, the same
                # device-literal-free copy of the tool (the row refuses to go on while a "/dev/ string other than the
                # witness's /dev/ptmx is left), a fake binary at the output path (a three-line shell script that
                # leaves a marker if run), and the check deleted from a second copy. Each writes into the scratch only;
                # the copy of the script is what runs.
                'cp "$DIR/tools/build-krconsole.sh" "$KB/tools/kb.sh"',
                'sed -e \'s|"/dev/apexrift"|"/nonexistent/kx-default"|\' -e \'s|"/dev/ttyACM0"|"/nonexistent/kx-fallback"|\' "$DIR/tools/krconsole.kr" > "$KB/tools/krconsole.kr"',
                'printf \'%s\\n\' \'#!/bin/sh\' \'touch "$(dirname "$0")/../FAKE-RAN"\' \'exit 2\' > "$KB/build-tools/krconsole" && chmod +x "$KB/build-tools/krconsole" && touch -d \'2099-01-01\' "$KB/build-tools/krconsole"',
                'sed -i \'/^    if kc_handset_yes() == 0 { h_exit(5) }$/d\' "$KB.nocheck/tools/krconsole.kr"',
                # Two more scratch copies of the source: one whose APEX_HANDSET test always grants, one that does not
                # compile. Each writes into the scratch only.
                'sed -i \'s/^    uint64 granted = 0$/    uint64 granted = 1/\' "$KB.weak/tools/krconsole.kr"',
                'printf \'%s\\n\' \'fn main() { this is not KernRift\' > "$KB.broken/tools/krconsole.kr"'],
}
# AN EXCUSED .py IS HELD TO READ-ONLY CODE, AS FAR AS A TEXT CHECK CAN: no code line may name these means to start a
# process or connect:
# subprocess, the os calls that start or signal a process or open a pty, pty, socket, multiprocessing, asyncio,
# concurrent, ctypes, the network modules, and the dynamic ways round a name (__import__, importlib, exec, eval,
# compile, getattr, globals, vars, builtins, sys.modules). An excuse is for a file that only READS phone scripts as
# text; one that could run them would make NAMED_ONLY a hole.
EXEC = re.compile(r"\bsubprocess\b|\b_posixsubprocess\b|\b_winapi\b"
                  r"|\bos\s*\.\s*(?:system|exec\w*|spawn\w*|popen\w*|posix_spawnp?|startfile|fork\w*|openpty|kill\w*|pidfd_\w+)\b"
                  r"|\bpty\b|\bsocket\w*\b|\bmultiprocessing\b|\basyncio\b|\bconcurrent\b|\bctypes\b|\bcffi\b"
                  r"|\b(?:http|urllib\w*|ssl|ftplib|telnetlib|smtplib|xmlrpc|webbrowser|selectors|signal)\b"
                  r"|\b__import__\b|\bimportlib\b|\bsys\s*\.\s*modules\b"
                  r"|(?<![\w.])(?:exec|eval|compile|getattr|globals|vars|__builtins__|builtins)\b")
# And what it may import and use of os is listed, so a spelling EXEC does not know (from os import system, o = os)
# is refused too.
SAFE_IMPORTS = {"ast", "glob", "os", "re", "sys"}
OS_USE = re.compile(r"(?<![\w.])os\b(?!\s*\.\s*(?:path|environ|sep|walk|unlink)\b)")
# Nor os reached through another module (glob.os, os.path.os), nor any double-underscore name but __file__ and
# __name__ (and the string "__main__", in either quotes, they are compared with): __dict__, __class__ and the like lead anywhere.
VIA_OS = re.compile(r"\.\s*os\b")
DUNDER = re.compile(r"__(?!(?:file|name)__)\w+?__")
STRINGS = re.compile(r"'[^']*'|\"[^\"]*\"")
# The process lines an excused file may still hold, each pinned EXACT and whole like NAMED_ONLY, with the script it
# runs; that script must not reach the phone itself (the scan checks it).
EXEC_OK = {
    # W28 feeds synthetic Images to tools/image-slots.sh, which reads a file and prints. The target is literal in the
    # pinned line, never a variable: a variable's value is set on another line, which nothing here pins.
    "tools/check_phobs_wiring.py": ("tools/image-slots.sh",
                                    ["    import subprocess, tempfile, struct",
                                     '                r = subprocess.run(["bash", os.path.join(ROOT, "tools", "image-slots.sh"), path], capture_output=True, text=True, timeout=30)']),
}
# DENY BY DEFAULT, BY TEXT. The rows below RUN the guard, which proves what it does today; these pins make a change to
# the default a change to this file as well, so it cannot slip in as an edit to one line of the guard or of hardtest.sh.
# Each is a code line, EXACT and WHOLE. The guard must test APEX_HANDSET itself; hardtest.sh must decide HANDSET_OFF from
# both variables, so a gate run that did not say APEX_HANDSET=1 skips the handset campaigns instead of starting them.
# hardtest.sh also records the yes and takes it out of the environment before it starts anything, and hands it back
# on one line only, a listed handset campaign's. The console tool (a .kr, read for this and nothing else) asks itself.
KRCONSOLE = "tools/krconsole.kr"
CI, CI_NO = ".github/workflows/ci.yml", '      APEX_NO_HANDSET: "1"'
DEFAULT_NO = {
    GUARD: ['if [ "${APEX_HANDSET:-}" != 1 ]; then',
            '    echo "REFUSED: $(basename "$0") reaches the phone. Set APEX_HANDSET=1 to allow it" >&2; exit 5'],
    "hardtest.sh": ['HS_YES="${APEX_HANDSET:-}"; HS_FLASH="${APEX_FLASH:-}"; HS_MUTANT="${APEX_MUTANT:-}"',
                    'unset APEX_HANDSET APEX_FLASH APEX_MUTANT',
                    'HANDSET_OFF=""',
                    'if [ -n "${APEX_NO_HANDSET:-}" ]; then HANDSET_OFF="APEX_NO_HANDSET is set"',
                    'elif [ "$HS_YES" != 1 ]; then HANDSET_OFF="APEX_HANDSET is not 1"; fi'],
    KRCONSOLE: ['    if kc_handset_yes() == 0 { h_exit(5) }',
                '    uint64 yes = h_getenv("APEX_HANDSET")',
                '            if load8(yes + 1) == 0 { granted = 1 }'],
}
def default_no(files):
    """The pins above that are not a code line of their file, exactly; and the two orderings they rely on."""
    bad = []
    for f, pins in DEFAULT_NO.items():
        body = [l for l in files.get(f, "").split("\n") if not re.match(r"\s*(#|//|$)", l)]
        bad += ["%s lost its deny-by-default line %r" % (f, p) for p in pins if p not in body]
    # The unset comes before anything starts: above the line that sets DIR, which every later command follows.
    h = files.get("hardtest.sh", "").split("\n")
    u, d = 'unset APEX_HANDSET APEX_FLASH APEX_MUTANT', 'DIR="$(cd "$(dirname "$0")" && pwd)"'
    if u in h and d in h and h.index(u) > h.index(d):
        bad.append("hardtest.sh unsets the yes after it has started work")
    # Both CI jobs say no, whatever leaks into their environment: the test.sh job and the hard-gate job.
    if CI in files:
        n = files[CI].split("\n").count(CI_NO)
        if n != 2:
            bad.append("%s has %d lines %r, wanted 2 (the test.sh job and the hard-gate job)" % (CI, n, CI_NO.strip()))
    # The console tool asks before anything else in main().
    k = [l for l in files.get(KRCONSOLE, "").split("\n") if not re.match(r"\s*(#|//|$)", l)]
    if 'fn main() {' in k and (len(k) <= k.index('fn main() {') + 1 or k[k.index('fn main() {') + 1] != DEFAULT_NO[KRCONSOLE][0]):
        bad.append("%s: the yes is not the first thing main() asks" % KRCONSOLE)
    return bad

# ONLY A PERSON TYPES THE YES. The default no holds only while no script sets APEX_HANDSET itself, so any code line in
# a scanned file that does fails, unless it is one of today's exact lines below. Shell lines have their quoted strings
# blanked first (a usage text or a message that SHOWS the yes sets nothing); then `APEX_HANDSET=` not after `-u `, or
# an `export`/`declare`/`typeset`/`readonly`/`local` naming it, counts. On the raw line, a Python `environ[...]`,
# `putenv(...)` or `setdefault(...)` naming it, a subscript assignment `[...'APEX_HANDSET'] =` on ANY dict (a copied env
# is as good as os.environ), or a `"APEX_HANDSET":` key, counts; so does a quote that OPENS on the assignment word,
# `env "APEX_HANDSET=1" ...` or `export 'APEX_HANDSET=1'` -- the blanking above would hide those, while a usage text
# has the name mid-string and stays clean. In a workflow file (.github/workflows/*.yml), any `APEX_HANDSET:` key or
# assignment counts. HANDSET_OFF, HS_YES, HS_FLASH and HS_MUTANT, which carry the yes inside hardtest.sh, may be
# assigned (or read into) on their pinned lines only.
SETS_YES = re.compile(r"(?<!-u )\bAPEX_HANDSET\s*\+?=|\b(?:export|declare|typeset|readonly|local)\b[^#;]*\bAPEX_HANDSET\b")
SETS_YES_RAW = re.compile(r"""environ\s*\[\s*["']APEX_HANDSET|(?:putenv|setdefault)\s*\(\s*["']APEX_HANDSET|["']APEX_HANDSET["']\s*:"""
                          r"""|\[\s*["']APEX_HANDSET["']\s*\]\s*(?:\|\||\+)?=(?!=)|(?:^|[\s;|&(])["']APEX_HANDSET\s*=""")
SETS_YES_YML = re.compile(r"(?<![\w-])APEX_HANDSET\s*[:=]")
CARRIERS = re.compile(r"(?<![\w$])(?:HANDSET_OFF|HS_YES|HS_FLASH|HS_MUTANT)\s*\+?="
                      r"|\b(?:export|declare|typeset|readonly|local|read)\b[^#;]*\b(?:HANDSET_OFF|HS_YES|HS_FLASH|HS_MUTANT)\b")
YES_OK = {
    "hardtest.sh": ['        env APEX_HANDSET="$HS_YES" APEX_FLASH="$HS_FLASH" APEX_MUTANT="$HS_MUTANT" MUTATE_BASELINE_ONLY=1 "$mut" >"$WORK/$mname.log" 2>&1'],
    # The handset-guard section: the yes on the env line of a stub, of the console tool's scratch copy (no device path
    # in it), or of hardtest's cut code against stub campaigns.
    "test.sh": [
        "hg_case talk   pass   '' \"talk with APEX_HANDSET=1 is let through\" APEX_HANDSET=1",
        "hg_case mutant refuse 'Set APEX_MUTANT=1' \"mutant with APEX_HANDSET=1 alone is refused, naming APEX_MUTANT=1\" APEX_HANDSET=1",
        "hg_case flash  refuse 'Set APEX_FLASH=1' \"flash with APEX_HANDSET=1 alone is refused, naming APEX_FLASH=1\" APEX_HANDSET=1",
        "hg_case mutant pass   '' \"mutant with APEX_HANDSET=1 and APEX_MUTANT=1 is let through\" APEX_HANDSET=1 APEX_MUTANT=1",
        "hg_case flash  pass   '' \"flash with APEX_HANDSET=1 and APEX_FLASH=1 is let through\" APEX_HANDSET=1 APEX_FLASH=1",
        "hg_case talk   refuse 'APEX_NO_HANDSET is set' \"APEX_NO_HANDSET=1 wins over APEX_HANDSET=1 for talk\" APEX_HANDSET=1 APEX_NO_HANDSET=1",
        "hg_case flash  refuse 'APEX_NO_HANDSET is set' \"APEX_NO_HANDSET=1 wins over APEX_HANDSET=1 APEX_FLASH=1 for flash\" APEX_HANDSET=1 APEX_FLASH=1 APEX_NO_HANDSET=1",
        "hg_case talk   refuse 'Set APEX_HANDSET=1' \"APEX_HANDSET=yes is refused: the yes is exactly 1\" APEX_HANDSET=yes",
        "hg_case talk   refuse 'Set APEX_HANDSET=1' \"APEX_HANDSET=0 is refused\" APEX_HANDSET=0",
        "hg_case talk   refuse 'Set APEX_HANDSET=1' \"APEX_HANDSET set but empty is refused\" APEX_HANDSET=",
        "    kx_case 5 'Set APEX_HANDSET=1' 'cannot open' \"the console tool refuses APEX_HANDSET=yes\" APEX_HANDSET=yes",
        "    kx_case 5 'Set APEX_HANDSET=1' 'cannot open' \"the console tool refuses APEX_HANDSET=11: one byte, and it is 1\" APEX_HANDSET=11",
        "    kx_case 5 'APEX_NO_HANDSET is set' 'cannot open' \"the console tool refuses APEX_HANDSET=1 when APEX_NO_HANDSET=1\" APEX_HANDSET=1 APEX_NO_HANDSET=1",
        "    kx_case 1 \"$KX/no-such-port\" 'REFUSED' \"the console tool with APEX_HANDSET=1 gets past its guard and fails on the open of a path that is not there\" APEX_HANDSET=1",
        "    ht_run both APEX_HANDSET=1 APEX_NO_HANDSET=1",
        "    ht_run yes APEX_HANDSET=1 APEX_FLASH=scoped APEX_MUTANT=scoped"],
}
# NOT THIS FILE. Like the scan, this row skips itself: its tables and its probes name every spelling above, as data.
# Its one use of the yes is the guard cases in main(), which go to guard() and nowhere else, and guard() runs
# tools/handset_guard.sh, which touches nothing.
def sets_yes(files):
    """Code lines that set the yes, or a variable that carries it, off their excused or pinned lines."""
    bad = []
    pinned = DEFAULT_NO["hardtest.sh"]
    for f, text in files.items():
        if f == SELF: continue
        for l in text.split("\n"):
            if re.match(r"\s*(#|$)", l) or l in YES_OK.get(f, ()): continue
            blank = STRINGS.sub("''", l)
            if f.endswith(".yml"):
                if SETS_YES_YML.search(l):
                    bad.append("%s sets APEX_HANDSET, and only a person may: %s" % (f, l.strip()))
                continue
            if SETS_YES.search(blank) or SETS_YES_RAW.search(l):
                bad.append("%s sets APEX_HANDSET, and only a person may: %s" % (f, l.strip()))
            elif CARRIERS.search(blank) and not (f == "hardtest.sh" and l in pinned):
                bad.append("%s assigns a variable that carries the yes, off its pinned line: %s" % (f, l.strip()))
    for f, pins in YES_OK.items():
        for pin in pins:
            if pin not in files.get(f, "").split("\n"):
                bad.append("%s has a dead APEX_HANDSET excuse (no line is exactly %r)" % (f, pin))
    # A pinned line is allowed once: a second copy of `HANDSET_OFF=""` further down is an assignment off its place.
    h = files.get("hardtest.sh", "").split("\n")
    for pin in pinned:
        if h.count(pin) > 1:
            bad.append("hardtest.sh assigns a variable that carries the yes %d times on a pinned line: %s" % (h.count(pin), pin.strip()))
    return bad
BEFORE = ("set -u", 'DIR="$(cd "$(dirname "$0")/.." && pwd)"', 'cd "$DIR" || exit 1')

def stem(f): return re.sub(r"\.(sh|py)$", "", f.rsplit("/", 1)[-1])
def called(f):
    """The word that names it: begonia-cycle, but run.sh, because `run` alone is any word."""
    return stem(f) if re.search(r"[-_]", stem(f)) else f.rsplit("/", 1)[-1]

@functools.lru_cache(None)
def code(f, text):
    """Of the lines that are code, with the excused text cut out: every word and file name, and
    whether one names the phone's tools or fastboot."""
    out, dev = [], []
    for l in text.split("\n"):
        if re.match(r"\s*(#|$)", l): continue
        if l in NAMED_ONLY.get(f, ()): continue
        for v, (held, ok) in VARS.get(f, {}).items():
            if re.search(r"\$\{?%s\b" % v, l) and l not in ok: l += " " + held
        out.append(l)
        if l not in BUILD_ONLY.get(f, ()): dev.append(l)
    t, d = "\n".join(out), "\n".join(dev)
    return frozenset(re.findall(r"[\w-]+", t)) | frozenset(re.findall(r"[\w-]+\.(?:sh|py)", t)), bool(DIRECT.search(d)), "fastboot" in d

def read_only(l):
    """A line of an excused .py, or of Python a shell file hands phone scripts to: True when it names none of the
    process, network or dynamic-lookup means, imports only from the list, and uses os only as listed."""
    imp = re.match(r"\s*import\s+(.+)$", l)
    mods = [m.split()[0].split(".")[0] for m in imp.group(1).split(",")] if imp else []
    return not (EXEC.search(l) or re.match(r"\s*from\s+\S+\s+import\b", l) or any(m not in SAFE_IMPORTS for m in mods)
                or (not imp and OS_USE.search(l)) or VIA_OS.search(l) or DUNDER.search(re.sub(r"""(["'])__main__\1""", "", l))
                or (imp and re.search(r"\bas\b", imp.group(1))))

def scan(files):
    """files: path -> text. Returns the problems, the scripts that reach the phone, those that flash."""
    seen = {f: code(f, t) for f, t in files.items() if f not in (GUARD, SELF)}
    def spread(have):
        while True:
            new = {f for f in seen if f not in have and seen[f][0] & {called(g) for g in have}}
            if not new: return have
            have |= new
    reach = spread({f for f in seen if seen[f][1]})
    flash = spread({f for f in seen if seen[f][2]})
    bad = []
    for f, pins in BUILD_ONLY.items():
        body = [l for l in files.get(f, "").split("\n") if not re.match(r"\s*(#|$)", l)]
        for pin in pins:
            if pin not in body:
                bad.append("%s has a dead build excuse (no code line is exactly %r)" % (f, pin))
    for f, pins in NAMED_ONLY.items():
        if f not in files: continue
        body = [l for l in files[f].split("\n") if not re.match(r"\s*(#|$)", l)]
        # A DEAD EXCUSE FAILS: every pin must still be a code line of its file, exactly.
        for pin in pins:
            if pin not in body:
                bad.append("%s has a dead excuse (no code line is exactly %r)" % (f, pin))
        if f.endswith(".py"):
            target, ok = EXEC_OK.get(f, (None, []))
            for l in body:
                if l not in ok and not read_only(l):
                    bad.append("%s is excused as read-only, and starts a process or opens a pty or socket: %s" % (f, l.strip()))
            for pin in ok:
                if pin not in body:
                    bad.append("%s has a dead process excuse (no code line is exactly %r)" % (f, pin))
            if target and target in reach:
                bad.append("%s runs %s, which reaches the phone" % (f, target))
    for f, vs in VARS.items():
        body = [l for l in files.get(f, "").split("\n") if not re.match(r"\s*(#|$)", l)]
        for v, (held, ok) in vs.items():
            for pin in ok:
                if pin not in body:
                    bad.append("%s has a dead variable excuse for $%s (no code line is exactly %r)" % (f, v, pin))
    for f, (start, end) in HEREDOC_PY.items():
        lines = files.get(f, "").split("\n")
        if lines.count(start) != 1 or end not in lines[lines.index(start):]:
            bad.append("%s has a dead heredoc excuse (no single line is exactly %r, closed by %s)" % (f, start, end)); continue
        i = lines.index(start)
        for l in lines[i + 1:lines.index(end, i)]:
            # Its string literals are blanked first: they quote the rule texts ("socket", "signal"), and a name in a string
            # is no call while every dynamic lookup that could turn it into one is refused.
            if not re.match(r"\s*(#|$)", l) and not read_only(STRINGS.sub("''", l)):
                bad.append("%s hands phone scripts to Python that starts a process or opens a pty or socket: %s" % (f, l.strip()))
    for f, start, end, digest, handed in BLOCKS:
        b = block(files.get(f, ""), start, end)
        if b is None:
            bad.append("%s has a dead block pin (no single line is exactly %r, closed by %r)" % (f, start, end))
        elif hashlib.sha256(b.encode()).hexdigest() != digest:
            bad.append("%s changed the block it hands %s to (%r): read it, then pin sha256 %s"
                       % (f, handed, start[:40], hashlib.sha256(b.encode()).hexdigest()))
        # A second definition of a pinned function replaces it at run time, so the pin would guard dead text.
        name = fname(start)
        if name:
            for l in files.get(f, "").split("\n"):
                # A trailing ` # ...` comment is cut first: `true  # see mutate()` defines nothing.
                if l != start and not re.match(r"\s*#", l) and defines(name, re.sub(r"\s+#.*$", "", l)):
                    bad.append("%s defines %s() again, outside the pinned block: %s" % (f, name, l.strip()))
    if not {"tools/begonia-cycle.sh"} <= flash or not {"tools/upload-arx.sh"} <= reach:
        bad.append("the scan is blind: it sees %s" % sorted(reach))
    for f in sorted(reach):
        # A campaign that swaps its mutants in asks for that by its own word.
        word = "flash" if f in flash else "mutant" if stem(f).startswith("mutate_") else "talk"
        want = '. "$DIR/tools/handset_guard.sh" %s || exit 5' % word
        body = [l for l in files[f].split("\n") if not re.match(r"\s*(#|$)", l)]
        if want not in body:
            bad.append("%s reaches the phone and has no line: %s" % (f, want)); continue
        # Only these may come before it: nothing that builds, opens, copies or calls.
        for l in body[:body.index(want)]:
            if l not in BEFORE:
                bad.append("%s does something before the guard: %s" % (f, l.strip())); break
    return bad, reach, flash

def guard(arg, missing=False, **env):
    e = {k: v for k, v in os.environ.items() if not k.startswith("APEX_")}; e.update(env)
    path = os.path.join(ROOT, GUARD) + (".not-there" if missing else "")
    p = subprocess.run(["bash", "-c", 'set -u\n. "$1" $2 || exit 5\necho THROUGH', "guard-test", path, arg],
                       env=e, capture_output=True, text=True)
    return (p.returncode, "THROUGH" in p.stdout)

# Each is a whole script. The scan must refuse it, or the first row proves nothing.
HEAD = 'set -u\nDIR="$(cd "$(dirname "$0")/.." && pwd)"\n'
TALK = '. "$DIR/tools/handset_guard.sh" talk || exit 5\n'
REFUSE = [
    ("a plain call", "tools/begonia-cycle.sh\n"),
    ("a call through dirname", '"$(dirname "$0")/begonia-cycle.sh"\n'),
    ("cd, then ./", "cd tools && ./mutate_shsplit.sh\n"),
    ("a script name in a loop variable", 'for s in begonia-swap mutate_poweroff; do "tools/$s.sh"; done\n'),
    ("a console tool that is already built", 'build-tools/krconsole 5 /tmp/o --cmd "x"\n'),
    ("the tool built by its script", 'K="$(tools/build-krconsole.sh)"\n'),
    ("the tool built by its script, in backticks", 'K=`tools/build-krconsole.sh`\n'),
    ("the tool built into a file and read back", 'tools/build-krconsole.sh > /tmp/k\n"$(cat /tmp/k)" 5 /tmp/o --cmd "x"\n'),
    ("the device by its other name", "echo > /dev/ttyACM0\n"),
    ("fastboot with a serial number", "fastboot -s X flash boot b.img\n"),
    ("fastboot oem", "fastboot oem unlock\n"),
    ("fastboot in a variable", 'F=fastboot\n"$F" flash boot b.img\n'),
    ("adb", "adb reboot bootloader\n"),
    ("a flasher that only asks to talk", HEAD + TALK + "fastboot -s X flash boot b.img\n"),
    ("a caller of a flasher that only asks to talk", HEAD + TALK + "cd tools && ./begonia-cycle.sh\n"),
    ("a guard that a missing file passes", HEAD + TALK.replace(" || exit 5", "") + "tools/upload-arx.sh x\n"),
    ("work before the guard", HEAD + "ls\n" + TALK + "tools/upload-arx.sh x\n"),
]

def main():
    paths = [p for pat in ("*", "tools/*", "tests/**/*", "ci/*") for e in (".sh", ".py") for p in glob.glob(os.path.join(ROOT, pat + e), recursive=True)]
    files = {os.path.relpath(p, ROOT): open(p, encoding="utf-8").read() for p in sorted(paths)}
    bad, reach, flash = scan(files)
    rows = [("every script that reaches the phone asks the guard first", bad)]
    REF, OK = (5, False), (0, True)
    no, fl, mu = {"APEX_NO_HANDSET": "1"}, {"APEX_FLASH": "1"}, {"APEX_MUTANT": "1"}
    # The yes. Every OK case carries it, and each mode is refused without it, whatever else is set.
    y = {"APEX_HANDSET": "1"}
    cases = [("talk", {}, REF), ("talk", y, OK), ("talk", {"APEX_HANDSET": "yes"}, REF), ("talk", {"APEX_HANDSET": "0"}, REF),
             ("talk", {"APEX_HANDSET": ""}, REF), ("talk", {"APEX_HANDSET": " 1"}, REF),
             ("talk", {**y, **no}, REF), ("talk", {**y, "APEX_NO_HANDSET": "0"}, REF), ("talk", no, REF),
             ("flash", {**y, **fl}, OK), ("flash", fl, REF), ("flash", y, REF), ("flash", {**y, "APEX_FLASH": "yes"}, REF),
             ("flash", {**y, **mu}, REF), ("flash", {**y, **fl, **no}, REF),
             ("mutant", {**y, **mu}, OK), ("mutant", mu, REF), ("mutant", y, REF), ("mutant", {**y, "APEX_MUTANT": "yes"}, REF),
             ("mutant", {**y, **fl}, REF), ("mutant", {**y, **mu, **no}, REF),
             ("", {**y, **fl, **mu}, REF), ("talk", {**y, "missing": True}, REF)]
    rows.append(("the guard refuses with exit 5, and only when it should",
                 ["%s %s gave %s" % (a, e, guard(a, **e)) for a, e, w in cases if guard(a, **e) != w]))
    yml = {os.path.relpath(p, ROOT): open(p, encoding="utf-8").read() for p in sorted(glob.glob(os.path.join(ROOT, ".github/workflows/*.yml")))}
    kfiles = {**files, **yml, KRCONSOLE: open(os.path.join(ROOT, KRCONSOLE), encoding="utf-8").read()}
    nod = default_no(kfiles)
    # And the pins can fail: each one deleted from its file is called lost, and each ordering broken is seen.
    for f, pins in DEFAULT_NO.items():
        for pin in pins:
            cut = "\n".join(l for l in kfiles.get(f, "").split("\n") if l != pin)
            if not any(b.startswith(f + " lost its deny-by-default line") for b in default_no({**kfiles, f: cut})):
                nod.append("%s: its line %r deleted, and the check does not see it" % (f, pin))
    H, U = "hardtest.sh", "unset APEX_HANDSET APEX_FLASH APEX_MUTANT\n"
    late = kfiles[H].replace(U, "", 1).replace('RUNS="${HARD_RUNS:-5}"\n', 'RUNS="${HARD_RUNS:-5}"\n' + U, 1)
    if late == kfiles[H] or not any("unsets the yes after" in b for b in default_no({**kfiles, H: late})):
        nod.append("hardtest.sh: the unset moved below DIR=, and the check does not see it")
    A, B = "    if kc_handset_yes() == 0 { h_exit(5) }\n", "    if cli_argc < 2 { kc_usage()  h_exit(2) }\n"
    second = kfiles[KRCONSOLE].replace(A + B, B + A, 1)
    if second == kfiles[KRCONSOLE] or not any("not the first thing" in b for b in default_no({**kfiles, KRCONSOLE: second})):
        nod.append("%s: the yes moved below the first line of main(), and the check does not see it" % KRCONSOLE)
    if CI not in kfiles:
        nod.append("%s is not there to be read" % CI)
    else:
        one = kfiles[CI].replace(CI_NO + "\n", "", 1)
        if one == kfiles[CI] or not any(b.startswith(CI + " has 1 lines") for b in default_no({**kfiles, CI: one})):
            nod.append("%s: one of its APEX_NO_HANDSET lines deleted, and the check does not see it" % CI)
    rows.append(("the guard, hardtest.sh and the console tool still default to no without APEX_HANDSET=1", nod))
    sy = sets_yes({**files, **yml})
    # It can fail: each way of setting the yes, put in hardtest.sh, in test.sh and in a new script, is caught; a
    # message that only SHOWS the yes, and an `env -u` of it, are not.
    SH_ADDS = ("export APEX_HANDSET=1", "APEX_HANDSET=1", "APEX_HANDSET=1 tools/x.sh", "env APEX_HANDSET=1 bash x",
               "declare -x APEX_HANDSET=1", "export APEX_HANDSET", 'HANDSET_OFF=""', "HS_YES=1", "read -r HS_YES < f",
               'env "APEX_HANDSET=1" tools/begonia-swap.sh', "export 'APEX_HANDSET=1'", 'x; "APEX_HANDSET=1" y')
    PY_ADDS = ("os.environ['APEX_HANDSET'] = '1'", "os.environ.setdefault('APEX_HANDSET', '1')",
               "e = {'APEX_HANDSET': '1'}", 'os.putenv("APEX_HANDSET", "1")', 'e["APEX_HANDSET"] = "1"',
               "env [ 'APEX_HANDSET' ]='1'")
    for f in ("hardtest.sh", "test.sh", "tools/new.sh", "tools/new.py"):
        for add in (PY_ADDS if f.endswith(".py") else SH_ADDS):
            if not any(b.startswith(f + " ") for b in sets_yes({**files, f: files.get(f, "") + "\n" + add + "\n"})):
                sy.append("%s gains %r, and the check does not see it" % (f, add))
    # Not setting it: a usage text or a re-run hint that shows the yes mid-string (today's upload-arx.sh and
    # mutate_poweroff.sh forms), an env -u of it, and a Python comparison of an env value.
    CLEAN = {"tools/new.sh": 'echo "usage: APEX_HANDSET=1 tools/new.sh"\nenv -u APEX_HANDSET true\n'
                             'FILE="${1:?usage: APEX_HANDSET=1 upload-arx.sh <file> [--run [args]]}"\n'
                             'echo "  lights, then re-run:  APEX_HANDSET=1 APEX_FLASH=1 tools/x.sh $name"\n',
             "tools/new.py": 'if e["APEX_HANDSET"] == "1":\n    pass\n'}
    for f, text in CLEAN.items():
        if any(b.startswith(f + " ") for b in sets_yes({**files, f: text})):
            sy.append("%s: a text that only SHOWS or compares the yes is called setting it" % f)
    # The workflow file: a job-level yes is caught.
    if CI in yml and not any(b.startswith(CI + " ") for b in sets_yes({**files, **yml, CI: yml[CI] + '\n      APEX_HANDSET: "1"\n'})):
        sy.append("%s gains APEX_HANDSET: \"1\", and the check does not see it" % CI)
    for f, pins in YES_OK.items():
        cut = "\n".join(l for l in files.get(f, "").split("\n") if l != pins[0])
        if not any(b.startswith(f + " has a dead APEX_HANDSET excuse") for b in sets_yes({**files, f: cut})):
            sy.append("%s: its excused line %r deleted, and the excuse is not called dead" % (f, pins[0]))
    rows.append(("only a person sets APEX_HANDSET: no script does, outside the excused test lines", sy))
    miss = []
    for where in ("new.sh", "tools/new.sh", "tests/new.sh"):
        for what, text in REFUSE:
            if not any(b.startswith(where + " ") for b in scan({**files, where: text})[0]): miss.append("%s: %s" % (where, what))
    J = "tools/mutate_begonia_journal.sh"
    if J in files and not any(b.startswith(J) for b in scan({**files, J: files[J].replace('guard.sh" mutant', 'guard.sh" talk')})[0]):
        miss.append("a campaign that swaps mutants in and only asks to talk")
    for f in NAMED_ONLY:
        if f in files and not any(b.startswith(f + " ") for b in scan({**files, f: files[f] + "\nfastboot -s X flash boot b.img\n"})[0]):
            miss.append("%s, excused for naming a script, starts to flash" % f)
    CYCLE = "$(tools/begonia-cycle.sh)"
    for f in NAMED_ONLY:
        if f not in files: continue
        # A call written into the file, or into one of its excused lines, is refused: no excuse is a wildcard.
        if not any(b.startswith(f + " ") for b in scan({**files, f: files[f] + "\n" + CYCLE + "\n"})[0]):
            miss.append("%s, excused for naming a script, gains a line %s, and is not refused" % (f, CYCLE))
        for pin in NAMED_ONLY[f] + EXEC_OK.get(f, (None, []))[1]:
            for what, edit in (("a $(...) call", pin + " " + CYCLE), ("a ; call", pin + "; tools/begonia-cycle.sh")):
                changed = "\n".join(edit if l == pin else l for l in files[f].split("\n"))
                if not any(b.startswith(f + " ") and "dead" not in b for b in scan({**files, f: changed})[0]):
                    miss.append("%s: its excused line %r gains %s, and is not refused" % (f, pin, what))
            cut = "\n".join(l for l in files[f].split("\n") if l != pin)
            if not any(b.startswith(f + " has a dead") for b in scan({**files, f: cut})[0]):
                miss.append("%s: the line its excuse %r is for deleted, and the excuse is not called dead" % (f, pin))
        if not f.endswith(".py"): continue
        for what, add in (("imports subprocess", "import subprocess"), ("calls os.system", "os.system('true')"),
                          ("opens a socket", "import socket"), ("opens a pty", "import pty"),
                          ("calls os.posix_spawn", "os.posix_spawn('/bin/sh', ['sh'], {})"),
                          ("calls os.posix_spawnp", "os.posix_spawnp('sh', ['sh'], {})"),
                          ("imports multiprocessing", "import multiprocessing"),
                          ("calls asyncio.create_subprocess_exec", "asyncio.create_subprocess_exec('sh')"),
                          ("calls os.startfile", "os.startfile('x')"), ("forks", "os.fork()"),
                          ("imports system from os", "from os import system"), ("aliases os", "o = os"),
                          ("imports a module off the list", "import shutil"), ("imports from a module off the list", "from pydoc import pipepager"), ("imports os under a name", "import os as o"),
                          ("imports by a built name", "__import__('subpro' + 'cess')"),
                          ("fetches an os call by a built name", "getattr(os, 'sys' + 'tem')('true')"),
                          ("reaches a module through sys.modules", "sys.modules['o' + 's']"),
                          ("reaches os through glob", "glob.os.__dict__['sys' + 'tem']('true')"),
                          ("reaches os through os.path", "os.path.os.system('true')"), ("takes os from glob", "g = glob.os"),
                          ("reads a double-underscore attribute", "re.__dict__"),
                          ("reads __class__", "().__class__.__base__")):
            if not any(b.startswith(f + " is excused as read-only") for b in scan({**files, f: files[f] + "\n" + add + "\n"})[0]):
                miss.append("%s, excused as read-only, %s" % (f, what))
        for q in ("'", '"'):
            ok_main = files[f] + "\nif __name__ == %s__main__%s:\n    pass\n" % (q, q)
            if any(b.startswith(f + " is excused as read-only") for b in scan({**files, f: ok_main})[0]):
                miss.append("%s, excused as read-only, is refused for a %s__main__%s test" % (f, q, q))
    # A phone line added to build-krconsole.sh reaches every script that calls it, test.sh included.
    B = "tools/build-krconsole.sh"
    if B in files:
        hit = scan({**files, B: files[B] + "\nfastboot devices\n"})[0]
        for f in ("test.sh", B):
            if not any(b.startswith(f + " ") for b in hit):
                miss.append("%s gains `fastboot devices`, and %s is not refused" % (B, f))
    for f, pins in BUILD_ONLY.items():
        for pin in pins:
            changed = "\n".join(pin + "; fastboot devices" if l == pin else l for l in files[f].split("\n"))
            if not any(b.startswith(f + " ") and "dead" not in b for b in scan({**files, f: changed})[0]):
                miss.append("%s: its build-only line %r gains `; fastboot devices`, and is not refused" % (f, pin))
            cut = "\n".join(l for l in files[f].split("\n") if l != pin)
            if not any(b.startswith(f + " has a dead build excuse") for b in scan({**files, f: cut})[0]):
                miss.append("%s: its build-only line %r deleted, and the excuse is not called dead" % (f, pin))
    for f, vs in VARS.items():
        if f not in files: continue
        for v, (held, ok) in vs.items():
            for run in ('"$%s" 5 /tmp/o --cmd "x"' % v, 'bash "${%s}"' % v):
                if not any(b.startswith(f + " ") for b in scan({**files, f: files[f] + "\n" + run + "\n"})[0]):
                    miss.append("%s: a line %s, running what $%s holds, is not refused" % (f, run, v))
            for pin in ok:
                cut = "\n".join(l for l in files[f].split("\n") if l != pin)
                if not any(b.startswith(f + " has a dead variable excuse") for b in scan({**files, f: cut})[0]):
                    miss.append("%s: its $%s line %r deleted, and the excuse is not called dead" % (f, v, pin))
    for f, (start, end) in HEREDOC_PY.items():
        if f not in files: continue
        for what, add in (("imports subprocess", "import subprocess"), ("runs its argument", 'subprocess.run(["bash", sys.argv[4]])'),
                          ("forks", "os.fork()"), ("reads a double-underscore attribute", "x = sys.__dict__")):
            changed = files[f].replace(start + "\n", start + "\n" + add + "\n", 1)
            if not any(b.startswith(f + " hands phone scripts to Python") for b in scan({**files, f: changed})[0]):
                miss.append("%s: the Python it hands phone scripts to %s, and is not refused" % (f, what))
        if not any(b.startswith(f + " has a dead heredoc excuse") for b in scan({**files, f: files[f].replace(start + "\n", start + " \n", 1)})[0]):
            miss.append("%s: its heredoc opening line changed, and the excuse is not called dead" % f)
    # A run of the value inserted into each pinned block is refused, and so is a block whose opening line is gone.
    RUNS = {("tools/mutate_health.sh", "mutate () {"): '    bash "$file"', ("tools/mutate_phobs.sh", "judge() {"): '    bash "$1"',
            ("tools/mutate_phobs.sh", "mutate() {"): '    bash "$file"', ("hardtest.sh", "for hname in"): '    bash "$DIR/tools/$hname.sh"',
            ("tools/mutate_journal.sh", "tool_mutant() {"): '    bash "$troot/$1"'}
    for f, start, end, digest, handed in BLOCKS:
        if f not in files: continue
        run = [r for (g, o), r in RUNS.items() if g == f and start.startswith(o)]
        if not run:
            miss.append("%s: the block %r has no probe" % (f, start[:40])); continue
        changed = files[f].replace(start + "\n", start + "\n" + run[0] + "\n", 1)
        if not any(b.startswith(f + " changed the block") for b in scan({**files, f: changed})[0]):
            miss.append("%s: %s inserted in the block it hands %s to, and is not refused" % (f, run[0].strip(), handed))
        if not any(b.startswith(f + " has a dead block pin") for b in scan({**files, f: files[f].replace(start + "\n", start + " \n", 1)})[0]):
            miss.append("%s: the opening line of %r changed, and the pin is not called dead" % (f, start[:40]))
    for f, where, add in (("tools/mutate_health.sh", None, 'function mutate { bash "$2"; }'),
                          ("tools/mutate_phobs.sh", "judge() {", 'judge () { bash "$1"; }'),
                          ("tools/mutate_phobs.sh", None, 'mutate(){ bash "$2"; }'),
                          ("tools/mutate_journal.sh", None, 'true; function tool_mutant() { bash "$troot/$1"; }')):
        if f not in files: continue
        changed = files[f] + "\n" + add + "\n" if where is None else files[f].replace(where + "\n", add + "\n" + where + "\n", 1)
        if not any(" again, outside the pinned block" in b and b.startswith(f + " ") for b in scan({**files, f: changed})[0]):
            miss.append("%s: %s, a second definition of a pinned function, is not refused" % (f, add))
    MH = "tools/mutate_health.sh"
    if MH in files:
        if any(" again, outside the pinned block" in b for b in scan({**files, MH: files[MH] + "\ntrue  # see mutate()\n"})[0]):
            miss.append("%s: `true  # see mutate()`, a comment that names the function, is refused as a definition" % MH)
        real = files[MH] + '\n# a note on mutate()\nfunction mutate { bash "$2"; }  # replaces it\n'
        if not any(" again, outside the pinned block" in b and b.startswith(MH) for b in scan({**files, MH: real})[0]):
            miss.append("%s: a redefinition after a comment line, with its own trailing comment, is not refused" % MH)
    W = "tools/check_phobs_wiring.py"
    if W in files:
        run = 'subprocess.run(["bash", os.path.join(ROOT, "tools", "image-slots.sh"), path]'
        for what, new in (("runs begonia-swap.sh", run.replace("image-slots.sh", "begonia-swap.sh")),
                          ("runs a name built from pieces", run.replace('"image-slots.sh"', '"begonia-" + "swap.sh"')),
                          ("runs a variable", 'subprocess.run(["bash", tool, path]')):
            if run not in files[W] or not any(b.startswith(W + " ") for b in scan({**files, W: files[W].replace(run, new)})[0]):
                miss.append("%s %s, and is not refused" % (W, what))
        # A second process line beside the pinned one is not excused by looking like it.
        twin = files[W] + '\n                r = subprocess.run(["bash", "-c", "true"], capture_output=True, text=True, timeout=30)\n'
        if not any(b.startswith(W + " is excused as read-only") for b in scan({**files, W: twin})[0]):
            miss.append("%s gains a second process line beside the pinned one, and is not refused" % W)
        reuse = files[W] + '\ntool = os.path.join(ROOT, "tools", "begonia-swap.sh")\n'
        if not any(b.startswith(W + " ") for b in scan({**files, W: reuse})[0]):
            miss.append("%s reuses its excused text in an assignment, and is not refused" % W)
    # A pattern is not an excuse: written as a pin, it matches no line and is called dead.
    NAMED_ONLY.setdefault("test.sh", []).append(r"^SEQ = \[.*\]$")
    if not any(b.startswith("test.sh has a dead") for b in scan(files)[0]):
        miss.append("a wildcard excuse is read as a pattern")
    NAMED_ONLY["test.sh"].pop()
    if any(b.startswith("tools/new.sh ") for b in scan({**files, "tools/new.sh": HEAD + TALK + "tools/upload-arx.sh x\n"})[0]):
        miss.append("a script that asks correctly is refused")
    rows.append(("the scan refuses each way to reach the phone without asking", miss))
    fail = 0
    for name, b in rows:
        print("  %s: %s" % ("FAIL" if b else "PASS", name))
        for l in b: print("        " + l)
        fail += bool(b)
    print("  %d scripts reach the phone, %d of them flash it" % (len(reach), len(flash)))
    return 1 if fail else 0

sys.exit(main())
