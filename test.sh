#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# ApexRift boot + ApexShell gate. Every assertion is backed by an OBSERVED
# QEMU run of the pure-KernRift image — no Rust anywhere in the artifact.
# =============================================================================
set -u
# DIR FIRST: the KRC default below interpolates it, and under `set -u` a forward
# reference is not a stale path but an immediate exit -- the whole gate dies on
# line 1 with "DIR: unbound variable" and reports nothing. run.sh has the same
# two lines in the correct order.
DIR="$(cd "$(dirname "$0")" && pwd)"
# Default to ApexRift's PINNED KernRift cache, not a developer's working tree.
# The gate must measure what CI measures; with a tree next door under active
# edit, the alternative is a gate whose result depends on someone else's
# uncommitted work. Override with KRC=... deliberately.
# KRC_LOCAL=1 opts IN to the sibling KernRift working tree. Deliberate, and a
# NAMED act rather than a consequence of a directory existing next door: the
# pinned cache is what CI measures and what makes one gate result comparable to
# another, so preferring a working tree has to be something someone chose.
# An explicit KRC=... still wins over both.
if [ -n "${KRC_LOCAL:-}" ] && [ -z "${KRC:-}" ]; then
    KRC="$DIR/../KernRift/build/krc2"
    [ -x "$KRC" ] || { echo "KRC_LOCAL=1 but $KRC is not built -- run 'make build' in KernRift" >&2; exit 1; }
fi
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc
# Every run says what compiled it. See ci/krc-provenance.sh for why a gate that
# can use more than one compiler has to.
"$DIR/ci/krc-provenance.sh" "$KRC" || true
IMG="$DIR/apexrift.img"
SRC="$DIR/kernel.kr"
PASS=0; FAIL=0

# A GATE THAT DIES MUST NOT LOOK LIKE A GATE THAT PASSED.
#
# Twice on 2026-09-25 this suite ended at `=== arm64 (delegated ... ) ===` with
# no tally line at all -- the delegated suite had failed, and everything after
# it was simply absent. From outside that is indistinguishable from a run still
# in progress, and a watcher grepping for failures finds none in a log that
# never reached them. Both times the real failure (begonia.kr not compiling)
# sat in arm64_gate_run.txt where nothing was looking.
#
# So the tally is printed on the way out WHATEVER happens. The normal path sets
# GATE_DONE first and prints it itself; any other exit -- a signal, a `set -u`
# on an unset variable, something killing the shell -- leaves GATE_DONE at 0 and
# the trap says so, with the counts it had reached. The one thing this must
# never do is print a clean-looking total for a run that did not finish.
GATE_DONE=0
# A run that did not finish also EXITS NONZERO, whatever status the shell was
# leaving with: an `exit 0` left in a section must not read as a pass to
# anything that checks only the status. A killed APEX_ONLY parent ends its
# child and removes its cut-down script here (APX_PID and APX_CUT are unset
# everywhere else, and `rm -f ""` is a no-op). The child's own children end on
# their own bounds (every qemu has its `timeout`), as a killed full gate's do.
trap '[ -z "${APX_PID:-}" ] || kill "$APX_PID" 2>/dev/null; rm -f "${APX_CUT:-}"
      if [ "$GATE_DONE" -eq 0 ]; then
          echo "=== GATE DID NOT FINISH${APEX_ONLY_CHILD:+ (APEX_ONLY child, NOT A GATE)}: $PASS passed, $FAIL failed before it stopped ==="
          echo "    No tally was reached. The last section printed above is where it ended."
          exit 1
      fi' EXIT
APX_SEEN=""
# THE ONE STATUS FILTER OVER docs/ERRORS.md, shared by both ladder rows (the
# behavioural one in `session`, the structural one further down) and by the
# host-code rows of `ui-host`. A row whose LAST CELL, trimmed, is exactly
# `live (host)` is a host-tools code: a desktop tool prints it and no kernel
# decodes it (F-17), so neither ladder may ask ar_strerror about it. Every other
# row -- live, future, reserved, retired -- is a kernel row. Written ONCE so the
# two ladders cannot drift apart: two copies of this filter is how one ladder
# would start exempting a code the other still demands (SP1 spec section 9).
# EXACTLY `live (host)`, not "starts with live": `live (warning)` and
# `live (\`FS_ERR\`; ...)` are kernel codes. A row with NO TRAILING PIPE has no
# status cell anyone can read (check_errors.py fails it), so it is a kernel row:
# a malformed row falls on the side that demands a rung, never on the exempt
# one. Prints sorted numbers, one a line.
# IN THE PREAMBLE so an APEX_ONLY run has it. A missing file is a non-zero
# status and no output, never an empty set that reads as "nothing documented";
# callers still treat an empty answer as a failure.
errdoc_codes () {
    case "${1:-}" in
        kernel|host) ;;
        *) echo "errdoc_codes: want kernel or host, got '${1:-}'" >&2; return 2 ;;
    esac
    [ -r "$DIR/docs/ERRORS.md" ] || { echo "errdoc_codes: cannot read $DIR/docs/ERRORS.md" >&2; return 1; }
    awk -v want="$1" '
        /^\| [0-9]+ \|/ {
            s = $0; sub(/[ \t\r]+$/, "", s)
            n = $0; sub(/^\| /, "", n); sub(/ .*/, "", n)
            if (s !~ /\|$/) { if (want == "kernel") print n; next }
            sub(/\|$/, "", s)
            st = s; sub(/.*\|/, "", st); gsub(/^[ \t]+|[ \t]+$/, "", st)
            if ((st == "live (host)") == (want == "host")) print n
        }' "$DIR/docs/ERRORS.md" | sort -n -u
}
# @@preamble-end
# --- APEX_ONLY: a mutant's own rows, never a gate ---------------------------------
#
# APEX_ONLY=<name>[,<name>...] runs everything above this line and ONLY the
# named `# @@section <name>` blocks of THIS FILE, then the tail. The code is cut
# out of $0 at run time, so it is the gate's own code and cannot drift. It
# exists so a mutation run costs its own section, not the whole gate. IT IS
# NEVER A GATE: the tally says "NOT A GATE" and does not match the gate's
# `=== N passed, M failed ===`; an unknown name exits 2; and the full gate's
# filter-check section proves that a run WITHOUT APEX_ONLY entered every
# section. Run it only in a scratch copy, never while test.sh is being edited.
# A section that needs $IMG is run with `compile` added.
if [ -n "${APEX_ONLY:-}" ] && [ -z "${APEX_ONLY_CHILD:-}" ]; then
    # PER PROCESS: bash reads a script by offset while it runs it, and a nested
    # filtered run must never rewrite the file its parent is executing.
    APX_CUT="$DIR/.apex_only_run.$$.sh"
    if ! awk -v want=",$APEX_ONLY," '
        BEGIN { pre = 1; on = 0; n = split(substr(want, 2, length(want) - 2), w, ",") }
        pre { print; if ($0 == "# @@preamble-end") { pre = 0; print "echo \"=== APEX_ONLY=${APEX_ONLY:-?} (NOT A GATE) ===\"" }; next }
        /^# @@section / { seen[$3] = 1; on = (index(want, "," $3 ",") > 0) }
        /^# @@tail$/ { on = 1; tail = 1 }
        on { print }
        END { bad = ""
              for (i = 1; i <= n; i++) if (!(w[i] in seen)) bad = bad " " (w[i] == "" ? "(empty name)" : w[i])
              if (!tail) bad = bad " (no # @@tail)"
              if (bad != "") { print "APEX_ONLY: no such section:" bad > "/dev/stderr"; exit 2 } }
    ' "$0" > "$APX_CUT"; then
        rm -f "$APX_CUT"; GATE_DONE=1; exit 2
    fi
    # IN THE BACKGROUND AND WAITED FOR, so a parent killed by a signal still
    # runs its EXIT trap at once and that trap ends the child (a foreground
    # child would outlive it, running from an unlinked script). `<&0` because a
    # background job of a non-interactive shell otherwise reads /dev/null.
    # APX_PID is cleared after the wait so the trap never signals a reused PID.
    APEX_ONLY_CHILD=1 bash "$APX_CUT" <&0 & APX_PID=$!; wait "$APX_PID"; APX_RC=$?; APX_PID=""
    rm -f "$APX_CUT"; GATE_DONE=1; exit "$APX_RC"
fi

# @@section compile
APX_SEEN="$APX_SEEN compile"
echo "=== compile (krc --target=none --emit=image) ==="
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
    --stack-top=0x3F0000 --load-addr=0x400000 "$SRC" -o "$IMG" || exit 1

# @@section session
APX_SEEN="$APX_SEEN session"
# Drive a full session. Leading newline absorbs the first-byte boot race.
SCRIPT='\n'\
'help\n'\
'echo hello world\n'\
'uname\n'\
'alias ll=echo LL-EXPANDED\n'\
'll\n'\
'll extra-arg\n'\
'alias\n'\
'unalias ll\n'\
'll\n'\
'touch notes\n'\
'write notes filedata123\n'\
'append notes -more\n'\
'cat notes\n'\
'echo LSNOTEA\n'\
'ls\n'\
'echo LSNOTEB\n'\
'rm notes\n'\
'cat notes\n'\
'history\n'\
'mem\n'\
'handofftest\n'\
'irqtest\n'\
'arshtest\n'\
'version\n'\
'hlog\n'\
'memclaimtest\n'\
'memclaim\n'\
'caroots\n'\
'ansitest\n'\
'sttest\n'\
'diag\n'\
'hlog reset\n'\
'hlog\n'\
'md 400000 2\n'\
'mw 600000 deadbeef\n'\
'md 600000 1\n'\
'touch idem\n'\
'echo TIA\n'\
'touch idem\n'\
'echo TIB\n'\
'write idem abc\n'\
'echo LSFA\n'\
'ls idem\n'\
'echo LSFB\n'\
'rm idem\n'\
'mkdir /tmpd\n'\
'mkdir /tmpd/kid\n'\
'echo RDA\n'\
'ls /\n'\
'echo RDB\n'\
'echo RDC\n'\
'rmdir /tmpd\n'\
'echo RDD\n'\
'rmdir /tmpd/kid\n'\
'rmdir /tmpd\n'\
'echo RDE\n'\
'ls /\n'\
'echo RDF\n'\
'mkdir /docs\n'\
'mkdir /docs\n'\
'mkdir /docs/sub\n'\
'cd /docs/sub\n'\
'echo PWDA\n'\
'pwd\n'\
'echo PWDB\n'\
'write ../note.txt relhello42\n'\
'echo CATA\n'\
'cat /docs/note.txt\n'\
'echo CATB\n'\
'echo LSA\n'\
'ls /\n'\
'echo LSB\n'\
'echo RMRA\n'\
'rm -r /docs\n'\
'echo RMRB\n'\
'cd /\n'\
'echo DOTA\n'\
'rm -r /docs/.\n'\
'echo DOTB\n'\
'echo DOTC\n'\
'ls /\n'\
'echo DOTD\n'\
'rm -r /docs\n'\
'echo GONEA\n'\
'ls /\n'\
'echo GONEB\n'\
'fstest\n'\
'fstest\n'\
'fstest\n'\
'fstest\n'\
'fsjrn\n'\
'echo EEXA\n'\
'mkdir /docs\n'\
'mkdir /docs\n'\
'echo EEXB\n'\
'echo LONGA\n'\
'touch aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n'\
'echo LONGB\n'\
'echo CDFA\n'\
'touch /docs/afile\n'\
'cd /docs/afile\n'\
'pwd\n'\
'echo CDFB\n'\
'echo USAGEA\n'\
'mkdir\n'\
'rm\n'\
'echo USAGEB\n'\
'echo LEAFA\n'\
'cat aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n'\
'touch aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n'\
'echo LEAFB\n'\
'echo COMPA\n'\
'cat /aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/x\n'\
'echo COMPB\n'\
'echo FSCODEA\n'\
'mkdir /fsd\n'\
'rm /fsd\n'\
'write /fsd zz\n'\
'append /fsd zz\n'\
'echo FSCODEB\n'\
'echo CATDIRA\n'\
'mkdir /catd\n'\
'cat /catd\n'\
'echo CATDIRB\n'\
'echo REFA\n'\
'mkdir /refd\n'\
'cd /refd\n'\
'fstest\n'\
'errtest\n'\
'cd /\n'\
'echo REFB\n'\
'errtest\n'\
'arxtest\n'\
'xtstest\n'\
'crypttest\n'\
'modtest\n'\
'insmod nosuch.arxm\n'\
'lsmod\n'\
'ring3test\n'\
'ring3fast\n'\
'ring3fast\n'

# THE FOUR rec LINES BELOW MUST STAY ABOVE ring3spin, and the assignment is
# split here so this can be said AT the place a reorder would be made rather
# than only beside the rows that consume it.
#
# rec_event brackets its sequence allocation with save-flags/cli/restore. A
# rec_event that forgets the restore leaves IF clear for the rest of the boot,
# and the ONLY row that notices is "and is really interrupted, not just fast"
# further down -- which needs the interrupt-disabling bug to have happened
# BEFORE it to have anything to detect. Move these below ring3spin and every
# row still passes while that coverage silently evaporates.
#
# The self-check row below -- it sits after PASS=0; FAIL=0, because a row that
# increments the counters before they are initialised has its verdict reset and
# a failure discarded -- turns such a reorder into a red row instead of silence.
# Full reasoning sits with the checkseg rows that consume the ordering.
SCRIPT="$SCRIPT"\
'rec\n'\
'rec mark\n'\
'rec tail\n'\
'rec\n'\
'echo R3SPIN\n'\
'ring3spin\n'\
'echo R3BUSY\n'\
'ring3busy\n'\
'echo R3HANG\n'\
'ring3hang\n'\
'echo R3FNX\n'\
'ring3fault nx\n'\
'echo R3FPF\n'\
'ring3fault pf\n'\
'rec last\n'\
'rec tail\n'\
'echo R3FGP\n'\
'ring3fault gp\n'\
'echo R3FEND\n'\
'link\n'\
'echo DEVA\n'\
'devices\n'\
'echo DEVB\n'\
'echo MACHA\n'\
'machine\n'\
'echo MACHB\n'\
'machine touch\n'\
'echo MACHC\n'\
'machine\n'\
'cat /machine.cfg\n'\
'echo MACHD\n'\
'machine bogus\n'\
'echo MACHE\n'\
'machine auto\n'\
'echo MACHF\n'\
'write /machine.cfg nonsense\n'\
'echo MACHG\n'\
'machine reload\n'\
'echo MACHH\n'\
'echo SYSRECA\n'\
'rec mark\n'\
'systest\n'\
'rec tail\n'\
'echo SYSRECB\n'\
'vgacheck\n'\
'boguscmd\n'

# LAST IN THE SESSION, and it has to be: rectest writes a full lap of events and
# leaves rec_seq past 7937, while every earlier rec row reads a small ring with
# known contents. Appended as its own assignment so this can be said here.
SCRIPT="$SCRIPT"\
'echo RECGA\n'\
'rectest\n'\
'rec tail banana\n'\
'echo RECGB\n'\
'poweroff\n'

# THE SESSION ENDS WHEN THE WORK ENDS, NOT WHEN THE CLOCK RUNS OUT. This script
# had no `poweroff`, so QEMU never exited and `timeout 10` was what actually
# terminated it -- ten seconds for dozens of commands including ring-3 rows that
# deliberately run until they are preempted. It fits on a fast desktop and it
# does not fit on a CI runner: on 2026-09-22 the transcript was cut mid-session
# and 62 rows failed reading the tail that never arrived, while every row before
# the cut passed. Same total row count as a local 1021/0 run, so nothing was
# skipped -- the output simply stopped.
#
# With `poweroff` the guest leaves as soon as it is done, and the timeout goes
# back to being what it should always have been: a safety net for a hang, not
# the exit condition. Whether that is faster or slower than the old fixed ten
# seconds depends on the host and has not been measured; what it is, is
# CORRECT on both a fast one and a slow one.
# powered_off() below asserts the shutdown actually happened, because this
# file's own comment is right that a hung machine and a green row are
# indistinguishable from out here.
OUT="$DIR/test_out.txt"
printf "$SCRIPT" | timeout 180 qemu-system-x86_64 -no-reboot -display none \
    -serial stdio -kernel "$IMG" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$OUT"

# --- the session's own ordering, checked against the string -------------------
#
# A GREEN SUITE MUST NOT DEPEND ON AN ORDERING NOBODY CAN SEE AT THE POINT OF
# EDIT. This tree already paid for that once: a use-after-free in the ring-3
# exit thunk hid for weeks because arxtest happened to run before ring3test,
# and a leak-baseline row read 0 KiB -- and passed -- BECAUSE of the bug.
#
# That dependency was accidental and undocumented. This one is deliberate and
# written down twice, which is better but still not enforced by anything: the
# ordering it relies on lives in a shell string, and reordering a shell string
# is a two-second edit that no test notices. So the ordering itself is asserted
# here, against the $SCRIPT string.
#
# PLACED AFTER `PASS=0; FAIL=0` RATHER THAN BESIDE THE SESSION IT DESCRIBES, and
# that is not arbitrary: the first draft sat next to the assignment, above the
# counter initialisation, so its PASS/FAIL increment was zeroed before the
# summary ever saw it. A red row would have vanished without trace -- the same
# family of defect as the rows this suite keeps catching, committed by the check
# meant to catch one.
#
# Checked on `rec mark` rather than on the whole block: it is the line that
# calls rec_event, and therefore the only one whose position matters.
# BY OFFSET, NOT BY LINE. $SCRIPT holds literal backslash-n sequences that
# printf expands only when the session is fed to the guest, so the whole
# session is ONE line and `grep -n` answers 1 for everything in it. The first
# draft of this check did exactly that and reported "'rec mark' (line 1) no
# longer precedes 'ring3spin' (line 1)" on a correctly ordered session.
case "$SCRIPT" in *"rec mark"*) ord_has_mark=1 ;; *) ord_has_mark=0 ;; esac
case "$SCRIPT" in *"ring3spin"*) ord_has_spin=1 ;; *) ord_has_spin=0 ;; esac
ord_pre_mark="${SCRIPT%%rec mark*}"; ord_mark=${#ord_pre_mark}
ord_pre_spin="${SCRIPT%%ring3spin*}"; ord_spin=${#ord_pre_spin}
# BOTH must be present, or a rename silently makes the comparison vacuous: with
# either side missing the variable is empty and the arithmetic test errors out,
# which bash reads as false -- exactly the shape that made KernRift's own README
# row pass while comparing "1495 1498" against a number.
if [ "$ord_has_mark" -eq 0 ] || [ "$ord_has_spin" -eq 0 ]; then
    FAIL=$((FAIL+1))
    echo "  FAIL: the session no longer contains both 'rec mark' and 'ring3spin'"
    echo "        (mark present=$ord_has_mark spin present=$ord_has_spin) -- if either"
    echo "        was renamed,"
    echo "        update this check and the comments at both sites"
elif [ "$ord_mark" -lt "$ord_spin" ]; then
    PASS=$((PASS+1)); echo "  PASS: 'rec mark' still precedes 'ring3spin' in the session"
else
    FAIL=$((FAIL+1))
    echo "  FAIL: 'rec mark' (offset $ord_mark) no longer precedes 'ring3spin' (offset $ord_spin)"
    echo "        This un-gates restore_flags: rec_event's cli/restore pair would"
    echo "        have no coverage and every other row would stay green."
fi

# AND rectest MUST BE LAST, for a different reason than the ordering above: it
# writes a full lap of events and leaves rec_seq past 7937, while every earlier
# rec row reads a small ring with known contents. Stated at the append site too,
# but stated is not enforced -- this is.
case "$SCRIPT" in *"rectest"*) ord_has_rt=1 ;; *) ord_has_rt=0 ;; esac
ord_pre_rt="${SCRIPT%%rectest*}"; ord_rt=${#ord_pre_rt}
ord_pre_mk="${SCRIPT%%rec mark*}"; ord_mk=${#ord_pre_mk}
if [ "$ord_has_rt" -eq 0 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: the session no longer runs rectest"
elif [ "$ord_rt" -gt "$ord_mk" ]; then
    PASS=$((PASS+1)); echo "  PASS: rectest runs after the small-ring rec rows"
else
    FAIL=$((FAIL+1))
    echo "  FAIL: rectest (offset $ord_rt) runs before 'rec mark' (offset $ord_mk)"
    echo "        It writes a full lap and leaves rec_seq past 7937, so every"
    echo "        earlier rec row would read a ring it does not expect."
fi


# EVERY ROW THE GUEST PRINTS MUST BE ONE THE REFERENCE NAMES, and vice versa.
#
# The bulk loops below check that each row the REFERENCE names matches. They cannot notice a
# row the guest prints that the reference never mentions -- and three of those existed: a
# case table drove the emitted test while a second, hand-kept list drove the reference, so
# m_nul_both, w_wrongsuffix and san_uri were computed in the guest, printed, and compared
# against nothing. Their mutants survived, which is how it surfaced at all.
#
# One direction is a wrong value; the other is a test that does not exist. This checks both.
rowset_check () {   # $1 label, $2 prefix, $3 ref file, $4 guest output
    local rf="$3" gf extra missing
    gf="$(mktemp)"
    printf '%s' "$4" | grep "^$2 " | sed "s/^$2 \([a-z0-9_]*\):.*/\1/" | sort -u > "$gf"
    local rn
    rn="$(mktemp)"
    sed "s/^$2 \([a-z0-9_]*\):.*/\1/" "$rf" | sort -u > "$rn"
    extra="$(comm -13 "$rn" "$gf" | tr '\n' ' ')"
    missing="$(comm -23 "$rn" "$gf" | tr '\n' ' ')"
    rm -f "$gf" "$rn"
    if [ -z "$extra" ] && [ -z "$missing" ]; then
        PASS=$((PASS+1)); echo "  PASS: every $1 row printed is a row the reference checks"
    else
        FAIL=$((FAIL+1))
        echo "  FAIL: $1 row sets differ -- unchecked:$extra absent:$missing"
    fi
}
check() {  # <description> <grep-pattern>
    if grep -qF "$2" "$OUT"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; fi
}
absent() { # <description> <pattern that must NOT appear>
    if grep -qF "$2" "$OUT"; then FAIL=$((FAIL+1)); echo "  FAIL: $1  (unexpected: '$2')"
    else PASS=$((PASS+1)); echo "  PASS: $1"; fi
}
countcheck() { # <description> <pattern> <expected count>
    local n
    n="$(grep -cF "$2" "$OUT")"
    if [ "$n" -eq "$3" ]; then PASS=$((PASS+1)); echo "  PASS: $1  ($n x '$2')"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (expected $3 x '$2', saw $n)"; fi
}
# The shell ECHOES every typed character back to the serial line (it's a real
# terminal), so a marker string like "PWDA" appears TWICE per command: once
# inside the echoed input line ("echo PWDA") and once in the command's actual
# output line ("PWDA"). A plain grep for the marker would match the echoed
# input, not the output that follows it. seg() extracts just the text between
# the LAST line containing the start marker and the FIRST following line
# containing the end marker, which lands on the real output in between.
seg() { # <start-marker> <end-marker>
    awk -v s="$1" -v e="$2" '
        index($0, s) { flag = 1; buf = ""; next }
        index($0, e) { exit }
        flag { buf = buf $0 "\n" }
        END { printf "%s", buf }
    ' "$OUT"
}
checkseg() { # <description> <start-marker> <end-marker> <expected substring>
    if seg "$2" "$3" | grep -qF "$4"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing '$4' between '$2' and '$3')"
    fi
}
checksegline() { # <description> <start-marker> <end-marker> <expected WHOLE line>
    # Stricter than checkseg: the expected text must be an entire output line.
    # Use this when the substring also appears in the echoed command line
    # (e.g. "apex > pwd") — a substring match there would pass without the
    # command under test ever printing anything. The prompt carried the cwd
    # when this was written, which made it worse; the reason survives the
    # prompt losing it.
    if seg "$2" "$3" | grep -qxF "$4"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (no line '$4' between '$2' and '$3')"
    fi
}
absentseg() { # <description> <start-marker> <end-marker> <unexpected substring>
    # Guard against vacuous passes: if the segment is EMPTY (e.g. the kernel
    # hung or crashed before the end marker ever printed, so seg() never saw
    # both markers), there is no evidence the substring is genuinely absent —
    # that must FAIL, not silently PASS.
    local body
    body="$(seg "$2" "$3")"
    if [ -z "$body" ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (segment '$2'..'$3' is EMPTY — cannot confirm absence)"
    elif printf '%s' "$body" | grep -qF "$4"; then
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (unexpected '$4' between '$2' and '$3')"
    else
        PASS=$((PASS+1)); echo "  PASS: $1"
    fi
}
# --- did the machine actually shut down? -----------------------------------------
#
# MEASURED, the hard way: a session whose `poweroff` never arrived ran until
# `timeout` killed it 120 seconds later, and every assertion in the section still
# passed -- the guest had already done the work and printed it. A green row and a
# hung machine are indistinguishable from out here, and the only symptom was wall
# clock nobody was watching. The kernel prints this line on its way down, so
# requiring it turns a silent hang into a failed row.
#
# A duration threshold would be the obvious guard and the wrong one: it goes
# flaky on a loaded machine. This is exact.
#
# Defined here (moved up from the netdev section, which used to be its only
# caller) so any session -- including one long before the first netdev test --
# can use it too.
powered_off() {  # <section-name> <captured-output>
    if printf '%s' "$2" | grep -qF "[poweroff] ACPI soft-off."; then
        PASS=$((PASS+1)); echo "  PASS: $1 shut down cleanly"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1 never reached poweroff -- the session hung"
    fi
}

# THE MAIN SESSION'S OWN SHUTDOWN, asserted here rather than where it is
# captured because this helper is defined below that point -- which is what its
# comment above means by "any session, including one long before the first
# netdev test". Without this row, a `poweroff` that stops working silently
# returns the session to being terminated by `timeout`, and every assertion
# keeps passing on a transcript the guest happened to finish in time. That is
# the state this file was in until 2026-09-22.
echo "=== assertions ==="
powered_off "the main shell session" "$(cat "$OUT" 2>/dev/null)"
check  "boots + banner"          "pure KernRift, zero Rust"
check  "help lists builtins"     "ApexShell builtins:"
check  "echo"                    "hello world"
check  "uname"                   "ApexRift x86_64 KernRift bare-metal"
check  "alias expands"           "LL-EXPANDED"
check  "alias forwards args"     "LL-EXPANDED extra-arg"
check  "alias list"             "ll='echo LL-EXPANDED'"
check  "unalias then unknown"    "unknown command: ll"
check  "write+append+cat"        "filedata123-more"
checkseg  "ls shows file"       "LSNOTEA" "LSNOTEB" "notes"
check  "cat missing after rm"    "cat: no such file"
# NOTE: bracketing this with echo-markers (like the other segmented checks)
# does not work here: `history` is the one command whose job is to REPLAY
# every earlier typed line, so any "echo <MARK>" used as a start marker gets
# echoed back a second time *inside the very listing being captured* — and
# since seg() resets its buffer on every recurrence of the marker text, the
# replayed marker line wipes out everything captured before it, including the
# real target. (The replayed line is "NN  echo HISTA", not a prompt line, so
# no amount of marker choosing avoids it.) Confirmed by
# instrumenting seg(): the buffer got reset at the replayed "19  echo HISTA"
# line, discarding "2  echo hello world" before "HISTB" was ever reached.
# Instead, exploit history's own output shape: each replayed entry is
# printed as "<N>  <command>" (index + two spaces), a prefix the terminal's
# raw input echo ("apex > echo hello world") never produces. So this exact
# substring can ONLY come from a genuine history replay, never from typed
# input being echoed back — non-tautological without needing a segment.
check     "history recorded"    "2  echo hello world"
check  "unknown command"         "unknown command: boguscmd"
checksegline "pwd nested"       "PWDA"  "PWDB"  "/docs/sub"
check     "mkdir EEXIST"        "mkdir: exists"
checkseg  "relative via .."     "CATA"  "CATB"  "relhello42"
# "<DIR> " is emitted ONLY by cmd_ls, so this cannot be satisfied by the
# echoed input line (nor by an `ls` that printed nothing at all).
checkseg  "ls shows dir"        "LSA"   "LSB"   "<DIR> docs"
checkseg  "rmr refuses cwd"     "RMRA"  "RMRB"  "cannot remove"
# A "." leaf resolves to the directory ITSELF; removing it would free a live
# directory and leave / holding a dirent to a freed inode. Must be refused,
# and /docs must survive intact.
checkseg  "rm -r '/docs/.' refused" "DOTA" "DOTB" "cannot remove"
checkseg  "docs survives dot leaf"  "DOTC" "DOTD" "<DIR> docs"
absentseg "docs gone after rmr" "GONEA" "GONEB" "docs"
# touch on an existing FILE is idempotent (POSIX), so nothing is printed.
absentseg "touch is idempotent" "TIA"   "TIB"   "touch:"
# `ls <file>` lists the file (size TAB name) instead of scanning its data
# block as if it were a directory.
checkseg  "ls on a file"        "LSFA"  "LSFB"  "$(printf '3\tidem')"
checkseg  "rmdir target listed" "RDA"   "RDB"   "<DIR> tmpd"
checkseg  "rmdir refuses non-empty" "RDC" "RDD" "rmdir: not empty"
absentseg "rmdir removes empty dir" "RDE" "RDF" "tmpd"
# The IRQ-stub misalignment this gate caught was an intermittent (~15-20% of
# runs), so ONE fstest per session would miss a regression 4 times out of 5.
countcheck "fstest self-check x4" "FSTEST OK" 4
# The FS redo-journal engine's crash-injection self-test: for each power-loss
# point (before commit, after commit, mid-apply, after apply) it asserts the
# recovered state, plus torn-commit rejection and idempotent replay. Engine is
# not yet wired into the live write path, so this is its only coverage.
countcheck "fsjrn crash-injection self-test" "JFSTEST PASS" 1
# --- a file past the single-indirect cap, written for real ---------------------
#
# Task 1's rows reach the double-indirect tier by surgery. This writes 14 MiB --
# today's kernel image is 13.5 MB, and staging it is the reason the tier exists
# -- in 64 KiB pieces, reads it back in different-sized pieces so a seam
# mismatch cannot hide.
#
# THE PATTERN IS PER-BLOCK, DELIBERATELY. A pattern with a period that
# divides 4096 (the block size) proves the file's bytes are right without
# proving they are in the RIGHT BLOCK: swap which physical block backs two
# logical blocks and every byte still reads back correct, because every
# block-aligned block holds the same bytes. dind_pat gives every one of the
# file's 3,584 blocks distinct contents (proved in the comment above dind_pat
# in kernel.kr, and checked exhaustively on the host), so a read that returns
# ANOTHER block of this file in place of the right one reads back wrong --
# this is what makes "byte-exact" also mean "byte-exact in the block it
# belongs in". An earlier pattern repeated every 256 blocks, and a read alias
# of leaf entry e to e+256 passed it.
DINDOUT="$(printf '\ndindtest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
dindcheck() { # <description> <pattern>
    if printf '%s' "$DINDOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"
        printf '%s' "$DINDOUT" | grep -a DINDTEST | sed 's/^/        /'
    fi
}
dindcheck "a 14 MiB file writes, reads back byte-exact per block, and frees" "DINDTEST OK"
dindcheck "fsck walks the dindirect+leaf tiers clean with the 14 MiB file present" "FSVERIFY OK"
dindcheck "the volume was large enough for the row to mean something" "dindtest: volume blocks "
powered_off "dindtest session" "$DINDOUT"

# THE MULTI-BLOCK BITMAP, on a volume larger than one bitmap block can cover.
# The ramdisk maxes at 64 MiB so fstest/dindtest never leave the first bitmap
# block; this attaches a blank 160 MiB virtio disk (40960 blocks, needing two
# bitmap blocks) and proves the whole chain the change added: mkfs lays out a
# multi-block bitmap and does NOT clamp the volume to 128 MiB, mount honours the
# layout, and a bit in the SECOND bitmap block (device blocks 32768..) reads and
# writes to the right on-disk block. Two boots on the SAME disk: the first
# formats it (mkfs path), the second mounts it (mount path).
# 0xFF-FILLED, not zero-filled: mkfs must ZERO every bitmap block (1..bblks), and
# on a zeroed disk a regression that stopped zeroing the 2nd bitmap block would
# leave it zero (correct-looking) and pass. On a 0xFF disk the 2nd bitmap block
# would read all-ones (every block allocated) unless mkfs actually zeroed it, so
# fsspan's probe would not be free and the row goes red. The superblock's magic
# reads 0xFFFFFFFF so boot 1 still takes the format path.
FSDISK="$(mktemp)"; head -c 167772160 /dev/zero | tr '\0' '\377' > "$FSDISK"
fsspanrun() { printf '\nfsspan\nwrite /v.txt hello\nfsck\nfsck fix\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -kernel "$IMG" \
    -drive if=virtio,format=raw,file="$FSDISK" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g'; }
FSSPAN1="$(fsspanrun)"
FSSPAN2="$(fsspanrun)"
rm -f "$FSDISK"
if printf '%s' "$FSSPAN1" | grep -qF "FSSPAN OK"; then
    PASS=$((PASS+1)); echo "  PASS: mkfs builds a multi-block bitmap and the 2nd block (blocks 32768..) round-trips"
else
    FAIL=$((FAIL+1)); echo "  FAIL: fsspan after mkfs on a 160 MiB volume"
    printf '%s' "$FSSPAN1" | grep -aiE "FSSPAN|formatting|volume=" | sed 's/^/        /'
fi
# Not clamped to 128 MiB: the boot's own memory line reports the whole device,
# which the old single-bitmap build could not address.
if printf '%s' "$FSSPAN1" | grep -qF "volume=160MiB"; then
    PASS=$((PASS+1)); echo "  PASS: the 160 MiB volume is not clamped to 128 MiB"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the 160 MiB volume was clamped"
    printf '%s' "$FSSPAN1" | grep -a "volume=" | sed 's/^/        /'
fi
# The second boot MOUNTS the multi-block volume (no reformat) and the 2nd bitmap
# block still round-trips -- proving fs_mount honours a multi-block layout.
if printf '%s' "$FSSPAN2" | grep -qF "FSSPAN OK" && ! printf '%s' "$FSSPAN2" | grep -qF "formatting it"; then
    PASS=$((PASS+1)); echo "  PASS: the multi-block volume MOUNTS (not reformats) on a second boot and round-trips"
else
    FAIL=$((FAIL+1)); echo "  FAIL: fsspan after mount on the second boot"
    printf '%s' "$FSSPAN2" | grep -aiE "FSSPAN|formatting|volume=" | sed 's/^/        /'
fi
# fsck (fs verify) runs clean on the multi-block volume after a file is written
# -- the bitmap and the inodes agree across more than one bitmap block.
if printf '%s' "$FSSPAN2" | grep -qF "FSVERIFY OK"; then
    PASS=$((PASS+1)); echo "  PASS: fsck verifies the multi-block volume clean (bitmap agrees with inodes)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: fsck on the multi-block volume"
    printf '%s' "$FSSPAN2" | grep -aiE "FSVERIFY" | sed 's/^/        /'
fi
# `fsck fix` on a HEALTHY multi-block volume must be a safe no-op: it re-verifies
# clean end to end (command dispatch -> fs_repair -> re-read from disk). This is
# the property that a repair must never damage a sound filesystem; if fix wrote a
# wrong bitmap the re-verify would fail and this row (not just fstest) reddens.
if printf '%s' "$FSSPAN2" | grep -qF "fsck: repair confirmed clean"; then
    PASS=$((PASS+1)); echo "  PASS: fsck fix on a healthy multi-block volume re-verifies clean (safe no-op)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: fsck fix on a healthy volume did not confirm clean"
    printf '%s' "$FSSPAN2" | grep -aiE "FSVERIFY|repair|fsck:" | sed 's/^/        /'
fi
# fsck's block scan must reach the SECOND bitmap block: fsspan leaves a used
# block at 32868 referenced by nobody and requires fsck to count exactly it
# leaked -- a checker that stopped at block 32768 would call the volume clean.
if printf '%s' "$FSSPAN1" | grep -qF "fsck sees the probe leaked in the 2nd bitmap block"; then
    PASS=$((PASS+1)); echo "  PASS: fsck scans past block 32768 (sees a leak in the 2nd bitmap block)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: fsck did not flag the 2nd-bitmap-block probe as leaked"
    printf '%s' "$FSSPAN1" | grep -aiE "FSSPAN|FSVERIFY" | sed 's/^/        /'
fi
powered_off "fsspan mkfs session" "$FSSPAN1"
powered_off "fsspan mount session" "$FSSPAN2"

# jfsprep: the JOURNALLED-volume plumbing (journal Stage A). `jfsprep yes`
# reformats the SCRATCH RAMDISK with a tail journal (its own boot, so no other
# test's volume is touched), then proves mount validates + replays it, fsck does
# NOT flag the journal as leaked, the allocator avoids it, and a hand-planted
# committed record is replayed on the next mount. The plumbing is backend-neutral
# (bd_*), so the ramdisk exercises the same fs_layout/mkfs/mount/replay code a
# real device would; jfsprep runs only on a scratch device so it never bypasses
# the mkfs confirmation. Only coverage of the journalled path until Stage B.
JPOUT="$(printf '\njfsprep yes\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$JPOUT" | grep -qF "JFSPREP PASS"; then
    PASS=$((PASS+1)); echo "  PASS: jfsprep -- journalled mkfs/mount/replay/fsck all clean"
else
    FAIL=$((FAIL+1)); echo "  FAIL: jfsprep on a journalled volume"
    printf '%s' "$JPOUT" | grep -aiE "JFSPREP|FSVERIFY|GEOMETRY|SKIP|refus" | sed 's/^/        /'
fi
powered_off "jfsprep session" "$JPOUT"
# THE JOURNAL. Its own session, same reason dindtest gets one: jrtest
# reformats the ramdisk (fs_mkfs), which fstest/errtest already guard against
# running from a non-root cwd or a real volume, and this row exercises that
# guard's sibling in cmd_jrtest.
#
# THE LIVE JOURNAL RIDES ALONG, and these sessions are PACED, not piped whole.
# A shell error only reaches the file from the shell's IDLE wait (jr_flush runs
# there and nowhere inside a command), and jr_flush is storm-bounded to one
# attempt per 50 ms. A session fed as one burst can run `journal` before the
# shell has ever sat idle for that long, and the row would then be measuring
# the host's pipe timing, not the kernel. So each session sends the error,
# WAITS for the guest to print the shell's own error line (or the self-test's
# verdict), gives it two idle seconds, and only then asks `journal`.
# jr_feed_wait <log> <fixed-string> <count> <max-seconds>: block until the
# guest's captured output holds at least <count> lines with the string, then two
# more seconds of idle. A count, because the second error a session waits for
# prints the same line as the first.
jr_feed_wait() {
    local i=0
    while [ "$i" -lt "$4" ]; do
        [ "$(grep -caF "$2" "$1" 2>/dev/null)" -ge "$3" ] && break
        sleep 1; i=$((i+1))
    done
    sleep 2
}
JRLOG="$(mktemp)"
# jrtest ENDS by restarting the live journal on the volume it just reformatted
# (cmd_jrtest). Without that, every row it ran leaves the journal reset --
# RAM-only, no file -- for the rest of the boot, and this is the row that says so.
{ printf '\njrtest\ntouch /jh\ncd /jh\n'
  jr_feed_wait "$JRLOG" "cd: target is not a directory" 1 110
  printf 'echo JRTA\njournal\necho JRTB\npoweroff\n'; sleep 3; } \
    | timeout 180 qemu-system-x86_64 -m 1024 -display none -serial stdio -kernel "$IMG" 2>/dev/null > "$JRLOG"
JROUT="$(tr -d '\r' < "$JRLOG" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rm -f "$JRLOG"
jrcheck() { # <description> <pattern>
    if printf '%s' "$JROUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"
        printf '%s' "$JROUT" | grep -a JRTEST | sed 's/^/        /'
    fi
}
# Between two markers of a captured string, the seg() rule: after the LAST line
# naming the start marker (the echoed command also names it), up to the end one.
jrseg() { # <captured> <start> <end>
    printf '%s' "$1" | awk -v s="$2" -v e="$3" '
        index($0, s) { flag = 1; buf = ""; next }
        index($0, e) { exit }
        flag { buf = buf $0 "\n" }
        END { printf "%s", buf }'
}
jrsegcheck() { # <description> <captured> <start> <end> <expected substring>
    if jrseg "$2" "$3" "$4" | grep -qF "$5"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing '$5' between '$3' and '$4')"
        jrseg "$2" "$3" "$4" | head -8 | sed 's/^/        /'
    fi
}
jrcheck "the ring, the line format, storm/age flushing, rotation and the fault injector" "JRTEST OK"
jrsegcheck "after jrtest the live journal has a file again" "$JROUT" JRTA JRTB "journal: log/boot-"
jrsegcheck "and a shell error made after jrtest reaches it" "$JROUT" JRTA JRTB "ERR cd 145"
powered_off "jrtest session" "$JROUT"

# THE HEALTH CHECKS. A synthetic table through the entry's test-mode eval, then
# the live verdict: x86_64 registers no checks, so `health` must say UNKNOWN --
# a table with nothing in it judged nothing.
HLLOG="$(mktemp)"
# `health` FIRST: hltest drives the module's own state and cmd_hltest restores a
# live table afterwards, but the row is about the boot's verdict, so it is read
# before anything could disturb it.
#
# AND THE IDLE PASS IS WAITED FOR, NOT SLEPT THROUGH. `health` only READS; the
# shell's idle wait is what polls, so this session has to reach a prompt and sit
# at it before it asks. A fixed `sleep 3` measured that from QEMU's start rather
# than from the prompt, so on a slow or loaded machine the whole script was
# already in the serial FIFO when the shell appeared, read_line never idled,
# and the verdict was never reached -- a green row here turning red for a reason
# nothing on screen explains. jr_feed_wait blocks on output the guest actually
# produced and then gives it two idle seconds. The string is `apex`, not
# `apex > `: the prompt is coloured, the log still carries the escapes at this
# point, and `apex > ` never appears in it as raw bytes.
{ printf '\n'; jr_feed_wait "$HLLOG" "apex" 1 60
  printf 'echo HLA\nhealth\necho HLB\nhltest\n'; sleep 4
  printf 'echo HLC\nhealth\necho HLD\npoweroff\n'; sleep 3; } \
    | timeout 120 qemu-system-x86_64 -m 1024 -display none -serial stdio -kernel "$IMG" 2>/dev/null > "$HLLOG"
HLOUT="$(tr -d '\r' < "$HLLOG" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rm -f "$HLLOG"
hlcheck() { # <description> <pattern>
    if printf '%s' "$HLOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; printf '%s' "$HLOUT" | grep -a HLTEST | sed 's/^/        /'; fi
}
hlcheck "the check table, deadlines, verdicts and who acts" "HLTEST OK"
jrsegcheck "health with no checks is UNKNOWN" "$HLOUT" HLA HLB "health: verdict UNKNOWN"
jrsegcheck "and says why" "$HLOUT" HLA HLB "no checks on this machine"
jrsegcheck "after hltest the live table is back" "$HLOUT" HLC HLD "health: verdict UNKNOWN"
powered_off "hltest session" "$HLOUT"

# THE HEALTH POLL COMES BEFORE THE JOURNAL FLUSH, in both idle waits, and this
# is a source rule because the only runtime evidence for it is a row about
# something else. A verdict reached on an idle pass is journaled by hl_poll; if
# jr_flush has already run on that pass, the line waits for the NEXT one, and
# the chronology the log records is wrong by one idle period. What that looked
# like in practice was `journal 1 shows the last line` -- a row about the
# shell's errors -- going red with "WRN health 0 verdict UNKNOWN" in it, which
# names neither health nor ordering. So: a health row reddens instead.
#
# read_line is the text shell's wait and wm_run is the desktop's. They are
# separate copies on purpose (a desktop boot never enters text_repl), which is
# exactly why one of them can drift without the other noticing.
ORDOUT="$(python3 - "$SRC" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
def strip(s):
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == '/' and i + 1 < n and s[i + 1] == '/':
            j = s.find('\n', i)
            if j < 0: j = n
            out.append(' ' * (j - i)); i = j
        elif c == '"':
            j = i + 1
            while j < n and s[j] != '"':
                if s[j] == '\\': j += 1
                j += 1
            out.append('"' + ' ' * (j - i - 1) + '"'); i = j + 1
        else:
            out.append(c); i += 1
    return ''.join(out)
bare = strip(src)
def body(name):
    m = re.search(r'^fn ' + re.escape(name) + r'\(', bare, re.M)
    if not m: return None
    ob, d = bare.index('{', m.end()), 0
    for k in range(ob, len(bare)):
        if bare[k] == '{': d += 1
        elif bare[k] == '}':
            d -= 1
            if d == 0: return bare[ob:k + 1]
    return None
for name in ('read_line', 'wm_run'):
    b = body(name)
    ok = (b is not None and 'hl_poll(' in b and 'jr_flush(' in b
          and b.index('hl_poll(') < b.index('jr_flush('))
    print(('PASS ' if ok else 'FAIL ') + name + " polls health before it flushes the journal")
PYEOF
)"
ORDN=0
while IFS= read -r ordl; do
    case "$ordl" in
        "PASS "*) PASS=$((PASS+1)); ORDN=$((ORDN+1)); echo "  PASS: ${ordl#PASS }" ;;
        "FAIL "*) FAIL=$((FAIL+1)); ORDN=$((ORDN+1)); echo "  FAIL: ${ordl#FAIL }" ;;
        *) FAIL=$((FAIL+1)); echo "  FAIL: the idle-order reader said: $ordl" ;;
    esac
done <<< "$ORDOUT"
if [ "$ORDN" = "2" ]; then PASS=$((PASS+1)); echo "  PASS: both idle waits were read"
else FAIL=$((FAIL+1)); echo "  FAIL: only $ORDN idle waits were read (want 2)"; fi

# THE SHELL'S ERRORS REACH THE LOG. sh_err hands every error it prints to
# jr_event, and the shell's idle wait flushes. `journal 5` is the last five
# lines of the FILE, not the ring -- so this row is red if the hook, the boot-time
# jr_start or the idle flush is missing. "ERR cd 145" is the journal's grammar
# for exactly the line the shell printed: "cd: target is not a directory (E145)".
#
# FIVE, FOR THREE ERRORS: the window carries margin ON PURPOSE. The session
# journals cd/mkdir/cat, and a window of exactly three would be saturated -- one
# more line in the file before the marker (jr_flush's live pull turns any
# crash-record entry raised this boot into a journal line, and the boot path is
# free to raise one) would push "ERR cd 145" out and redden this row with no
# code change at all. The row is about the error REACHING the file; the exact
# tail is what `journal 1` below is for, and that one keeps its exact bound.
#
# THEN fstest, AND THEN errtest -- both reformat the ramdisk the journal is
# writing to, and each has its own detach/restart pair in kernel.kr, so each
# gets its own rows. Without the pair the journal names a file the reformat
# destroyed: `journal` cannot open it and every flush into the stale inode
# number is counted as a write failure.
JNLOG="$(mktemp)"
# AN IDLE PASS BEFORE THE FIRST COMMAND, and it is what keeps `journal 1` below
# about the SHELL'S last error. core/health.kr journals this boot's verdict from
# the same idle wait that flushes, and a session whose whole script is already
# in the serial FIFO when the prompt appears never idles until every command has
# run -- so the verdict line landed AFTER the three errors and `journal 1`
# printed "WRN health 0 verdict UNKNOWN" instead of the cat error.
#
# WAITED FOR, NOT SLEPT THROUGH, for the reason the health session above gives
# at length: a fixed sleep measures from QEMU's start, and the case it has to
# survive is precisely the machine slow enough to still be booting when it
# expires. Then `journal 1 shows the last line` -- a row about the shell, not
# about health -- would redden with a health line and nothing would say why.
{ printf '\n'; jr_feed_wait "$JNLOG" "apex" 1 60
  printf 'touch /jf\ncd /jf\nmkdir\ncat /nosuch\n'
  jr_feed_wait "$JNLOG" "cat: no such file" 1 30
  printf 'echo JNA\njournal 5\necho JNB\necho JNE\njournal 1\necho JNF\nfstest\ntouch /jg\ncd /jg\n'
  jr_feed_wait "$JNLOG" "cd: target is not a directory" 2 60
  printf 'echo JNC\njournal\necho JND\nerrtest\ntouch /jk\ncd /jk\n'
  jr_feed_wait "$JNLOG" "cd: target is not a directory" 3 60
  printf 'echo JNG\njournal\necho JNH\npoweroff\n'; sleep 3; } \
    | timeout 180 qemu-system-x86_64 -m 1024 -display none -serial stdio -kernel "$IMG" 2>/dev/null > "$JNLOG"
JNOUT="$(tr -d '\r' < "$JNLOG" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rm -f "$JNLOG"
jrsegcheck "a shell error reaches the journal file" "$JNOUT" JNA JNB "ERR cd 145 target is not a directory"
# AND A USAGE ERROR, through the OTHER printer. sh_usage does not go through
# sh_err, so it carries its own hook -- and the source it journals is the
# command (the form's first word), not the word "usage", or the whole E140
# family would be one undifferentiated source in the log.
jrsegcheck "a usage error reaches it, sourced by command" "$JNOUT" JNA JNB "ERR mkdir 140 mkdir <dir>"
# `journal <n>` IS THE LAST n LINES OF THE FILE. Two errors went in, cd's first:
# `journal 1` must show cat's and not cd's -- a version that ignored n, or took
# the FIRST n lines, prints both or the wrong one.
jrsegcheck "journal 1 shows the last line" "$JNOUT" JNE JNF "ERR cat 60 no such file"
if jrseg "$JNOUT" JNE JNF | grep -qF "ERR cd 145"; then
    FAIL=$((FAIL+1)); echo "  FAIL: journal 1 printed more than the last line"
else
    PASS=$((PASS+1)); echo "  PASS: and only the last line"
fi
# NO "fstest still passes" ROW HERE. There was one, and it was withdrawn: no
# mutant of the integration can turn it red (a stale or absent journal changes
# nothing fstest measures), and the main session above already counts four
# FSTEST OK with the same live journal running.
#
# THE WRITE-FAILURE ROW IS THE ONE THAT SEES A STALE INODE. Deleting cmd_fstest's
# jr_detach leaves jr_ino naming an inode number on the destroyed volume:
# `journal` still prints the old name (jr_open is never cleared), so the row
# above stays green -- and the flushes into that number fail, which this row
# reads as "write failures 59".
jrsegcheck "after fstest the journal names a file on the new volume" "$JNOUT" JNC JND "journal: log/boot-"
jrsegcheck "and has had no write failures" "$JNOUT" JNC JND "write failures 0"
jrsegcheck "and a shell error made after fstest reaches it" "$JNOUT" JNC JND "ERR cd 145"
# ERRTEST HAS THE SAME PAIR AND THEREFORE THE SAME THREE QUESTIONS.
jrsegcheck "after errtest the journal names a file on the new volume" "$JNOUT" JNG JNH "journal: log/boot-"
jrsegcheck "and has had no write failures after errtest" "$JNOUT" JNG JNH "write failures 0"
jrsegcheck "and a shell error made after errtest reaches it" "$JNOUT" JNG JNH "ERR cd 145"
powered_off "journal session" "$JNOUT"
# THE KEXEC FRAMEBUFFER HANDOFF. Every row inside it is a way to paint into
# memory that is not a screen, which is a fault with no error message. The
# end-to-end path -- swap under OVMF, desktop reappears -- is proven by
# screendump; this is the decision-making that path depends on.
check "handoff self-check"           "HANDOFFTEST OK"
# ALL SIXTEEN PIC VECTORS. Three of them had gates until 2026-09-07; an
# interrupt on any other line was a #GP, which on this kernel is the end of the
# machine. Found only with a virtio disk and the desktop running together.
check "every PIC vector has a gate"  "IRQTEST OK"
# ARSH's transport. Every primitive under it is gated elsewhere against an
# outside witness; what this covers is the transcript, the key schedule and the
# record framing -- and it is the REFUSALS that matter, since a handshake which
# succeeds proves only that two ends agree. Mutation-verified against five
# separate breakages, one of which survived the first version of the suite.
check "arsh transport self-check"    "ARSHTEST OK"
# --- the handoff log, in a live boot -----------------------------------------
#
# The unit rows live in `handofftest`. These check the thing the shell actually
# shows, and the ORDER is the assertion: the tags are written at the milestones
# they name, so a log whose entries were recorded anywhere else would still have
# five of them and would not read like a boot.
# THE ORDER OF THE SCRIPT IS PART OF THESE ROWS. `handofftest` runs BEFORE
# `hlog` above, which is what makes these five lines a check on the self-test as
# well as on the log: the self-test fills the log to its cap to prove the cap
# stops it, and its first version put the old COUNT back without the old
# CONTENT -- leaving five entries that read as a boot trail and said X X X X X.
# These rows caught it. Do not move `handofftest` after them.
check "hlog: the boot's milestones are recorded" "hlog: 5 entries"
check "hlog: it starts where the kernel does"    "0  ENTER"
check "hlog: the console comes up second"        "1  SERIAL"
check "hlog: then the map and the heap"          "2  MEM"
check "hlog: then interrupts"                    "3  IDT"
check "hlog: and it reached a shell"             "4  SHELL"
# CLEARING IT IS THE ONLY THING THAT DOES. The log is deliberately not cleared
# by reading it and not cleared at boot -- that is what makes the previous
# kernel's trail readable at all -- so `reset` is the one operation that must.
check "hlog: reset clears it"                    "hlog: cleared"
check "hlog: and it reads empty afterwards"      "hlog: 0 entries"
# --- the memory-claim audit ---------------------------------------------------
#
# WHAT IT REPLACES IS A COMMENT. core/handoff.kr says its block sits above the
# page tables, below the heap and past the image being overwritten -- true when
# written, checked by nothing. This computes it. It found a real collision on
# its first run: two canaries placed inside the handoff log's own 2064-byte
# extent, which no comment in the file made obvious.
check "memclaim: the claim audit self-checks"    "MEMCLAIMTEST OK"
check "memclaim: nothing claimed collides"       "no overlaps"
check "memclaim: the trampoline is where kexec puts it" "kexec trampoline  0x01600000"
check "memclaim: and the log is where handoff.kr puts it" "handoff log     0x01600800"
# THE SECOND FIXED ADDRESS HAS TO BE DECLARED LIKE THE FIRST. The boot record a
# PE kexec hands over lives at 0x1600480; an undeclared extent is a region the
# kernel uses and the audit reports as free, which is the exact failure this
# registry exists to catch.
check "memclaim: and the boot record is declared too"    "handoff boot    0x01600500"
# The image row is honest about what it cannot know: a flat multiboot image
# declares no extent, and the audit says which of the two reasons applies rather
# than reporting a guess.
check "memclaim: an undeclared extent says so"   "extent not declared"
# --- diag ---------------------------------------------------------------------
#
# ONE SNAPSHOT, NOT EIGHT. The diagnosis on a machine you cannot attach a
# debugger to is usually a RELATIONSHIP between counters -- frames received but
# none accepted, ticks advancing but the record cold -- and typing eight
# commands takes eight snapshots at eight different moments, which is exactly
# what destroys the relationship.
check "diag: the machine section"    "machine:"
check "diag: the record section"     "record:"
check "diag: the network section"    "network:"
check "diag: the code section"       "code:"
check "diag: it reads the record live" "boot sequence     1"
check "diag: and the handoff log"    "log entries       5"
# OCCUPANCY AGAINST CAPACITY. arp_cache_size() returns the TABLE SIZE, and the
# first version of this command printed it under a bare "arp cache" label --
# eight slots existing, reported as eight entries held. A diagnostic that prints
# a constant as a measurement is worse than one that prints nothing, because it
# looks like data. The "of 8" is what makes the number mean something.
check "diag: cache occupancy has a scale" "arp entries       0 of 8"
# --- the escape-sequence recogniser -------------------------------------------
#
# `arsh` opens a session on a real pty against a shell that believes it is
# talking to a terminal, so every escape sequence that shell emits arrives here.
# Before this they were sanitised to '.', and a prompt redraw came out as a line
# of full stops. The unit rows are in `ansitest`; two of them exist because the
# first implementation got the shapes wrong -- `ESC ( 0` is THREE bytes, not
# two, so the charset selector left a stray `0` on the console; and an OSC title
# routed through the CSI collector ended at the first letter of the title,
# because every byte from 0x40 to 0x7E is a CSI final.
check "ansi: the recogniser self-checks"  "ANSITEST OK"
# --- core/stamp.kr's sentinel search -------------------------------------------
#
# st_find(buf, len, out): locate a fixed sentinel inside a buffer, require
# EXACTLY ONE occurrence, and hand back its offset and length -- never a hash.
# Every fixture sttest builds is assembled byte-by-byte at run time (see
# tests/sttest.kr), so none of these sentinels land in the image's own string
# pool and confuse the very uniqueness rule being tested.
check "stamp: the sentinel search self-checks" "STTEST OK"
# --- commands ported from begonia for parity -------------------------------
#
# `version` answers the question asked after a kexec or a flash, which
# `about|ver` does not: which build, how many boots, what brought it up.
check "version names the boot sequence" "boot seq 1, state cold"
check "version names the firmware path" "firmware multiboot"
# md READS SOMETHING KNOWN. 0x400000 is load_addr and the first word there is
# the multiboot magic, so this row fails if md reads the wrong address, the
# wrong width, or a constant -- unlike a dump of an arbitrary address, which
# any plausible output would satisfy.
check "md reads the multiboot magic"    "0x00400000 = 0x1badb002"
# And mw's readback is the point: a write that is ignored or partially decoded
# still "succeeds" without one.
check "mw writes and reads back"        "0x00600000 = 0xdeadbeef"
# Self-contained: the FIRST mkdir creates it, the SECOND is the EEXIST under
# test. By this point the volume was reformatted by the fstest x4 block and
# /docs was already removed earlier, so a single mkdir would SUCCEED and
# print nothing — hence two mkdirs, and the SECOND is the one under test.
checkseg "mkdir reports code" "EEXA" "EEXB" "mkdir: exists (E64)"
# The Task 6 truncation code, now that the shell prints codes.
checkseg "long name rejected" "LONGA" "LONGB" "(E85)"
# cd needs a DIRECTORY, so cd onto a plain file must report 145, never 94 --
# 94 would print "is a directory" about a file. The pwd proves the refusal
# left cwd alone; if cd had moved, errtest below would refuse to run at all.
checkseg "cd to a file is E145" "CDFA" "CDFB" "cd: target is not a directory (E145)"
checksegline "cd refusal leaves cwd" "CDFA" "CDFB" "/"
# --- 140 E_SH_USAGE. The usage lines used to be BARE TEXT, so the registry
# row for 140 was live-in-name-only: nothing ever set the code. The "usage:"
# word and the argument form are still there — only the code is new.
checkseg "mkdir usage reports E140" "USAGEA" "USAGEB" "usage: mkdir <dir> (E140)"
checkseg "rm usage reports E140"    "USAGEA" "USAGEB" "usage: rm [-r] <file> (E140)"

# --- The 83/85 split. Both segments feed the SAME over-long (70-byte) name to
# the resolver; only its POSITION in the path differs. Before the split,
# fs_resolve_i raised 83 for any component over 59 bytes including the last, so
# `cat <long>` said 83 while `touch <long>` said 85 for identical input — row
# 83's meaning strictly subsuming row 85's, which registry rule 2 forbids.
# Two commands, one input, one code: 85 when it is the final component.
checkseg "cat long leaf is E85"   "LEAFA" "LEAFB" "cat: final component too long (E85)"
checkseg "touch long leaf is E85" "LEAFA" "LEAFB" "touch: final component too long (E85)"
# The other direction, and what makes the pair non-tautological: a FINAL
# component must never come back as 83, and a non-final one never as 85.
absentseg "long leaf never reports E83" "LEAFA" "LEAFB" "(E83)"
checkseg  "long non-final is E83" "COMPA" "COMPB" "cat: path component too long (E83)"
absentseg "long non-final never reports E85" "COMPA" "COMPB" "(E85)"

# --- The shell no longer invents 94 where the FS already owns a code for the
# same input (rule 6). rm gets fs_unlink_i's 93, append gets fs_write's 123,
# and write gets fs_truncate's 125 — truncate is the first FS call `write`
# makes against the target, so 125 (not 123) is the honest first refusal.
checkseg "rm on a dir surfaces FS E93"      "FSCODEA" "FSCODEB" "rm: not a regular file (E93)"
checkseg "write on a dir surfaces FS E125"  "FSCODEA" "FSCODEB" "write: truncate target is not a file (E125)"
checkseg "append on a dir surfaces FS E123" "FSCODEA" "FSCODEB" "append: write target is not a file (E123)"
absentseg "rm/write/append no longer stamp E94" "FSCODEA" "FSCODEB" "(E94)"
# ...but 94 is KEPT where no FS code exists: fs_read has no type guard at all,
# so only the shell can stop `cat` reading a directory's dirents as text.
checkseg "cat on a dir still raises E94" "CATDIRA" "CATDIRB" "cat: is a directory (E94)"

# --- 144 E_SH_SELFTEST_REFUSED, now raised by BOTH self-tests (errtest's
# identical refusal previously carried no code at all). The two absentsegs are
# the load-bearing half: they prove the refusal actually PREVENTED the run
# rather than just printing alongside it.
checkseg  "fstest refuses outside / with E144"  "REFA" "REFB" "fstest: self-test refused outside root (E144)"
checkseg  "errtest refuses outside / with E144" "REFA" "REFB" "errtest: self-test refused outside root (E144)"
absentseg "refused fstest did not run"  "REFA" "REFB" "FSTEST OK"
absentseg "refused errtest did not run" "REFA" "REFB" "ERRTEST OK"
check "errtest self-check" "ERRTEST OK"
# The ARX loader: happy path plus every rejection, incl. the two overflow rows.
check "arxtest self-check" "ARXTEST OK"
# LOADABLE KERNEL MODULES: a real krc-produced module out of RAM, used through
# the kernel's own dispatch, then unloaded -- plus every refusal, one code each,
# and a final sweep proving nothing was left loaded by any of them.
check "modtest self-check" "MODTEST OK"
# AES-128-XTS against OpenSSL's own vectors, which are the IEEE P1619 ones. A
# round-trip proves almost nothing here -- it succeeds for an XTS with the tweak
# multiplied big-endian, or with K1 and K2 swapped, or with the tweak never
# advanced -- so the assertions are published ciphertexts.
check "xtstest self-check" "XTSTEST OK"
# And the LAYER: header round-trip, wrong passphrase refused by RFC 3394's own
# integrity check, and -- the row the whole thing exists for -- the raw device
# not containing the plaintext that was written through it.
check "crypttest self-check" "CRYPTTEST OK"
# THE VOLUME MUST BE HANDED BACK PLAIN. crypttest formats the ramdisk, and every
# suite after it formats and mounts an unencrypted one; a leftover crypto header
# would fail all of them somewhere that points nowhere near here.
# GREPPING FOR A ct_check LABEL WOULD ASSERT THE OPPOSITE. Those labels are
# printed only when the check FAILS, so a row matching one passes exactly when
# the thing it names is broken. crypttest prints this line when the handback
# actually happened.
check "crypttest leaves the volume plain" "crypttest: the volume was handed back plain"
# THE SHELL PATH, WHICH modtest DOES NOT COVER: modtest loads from a buffer, so
# nothing in it exercises insmod reading a file. A missing module must reach the
# operator as the filesystem's own code and not as a silent nothing.
check "insmod names a missing file" "insmod:"
# lsmod with nothing loaded still reports the ABI, so an operator can tell what
# a module would have to be built against without loading one first.
check "lsmod reports the module ABI" "module ABI 1 with 8 services"

# --- insmod FROM A FILE, which modtest cannot reach --------------------------
#
# modtest loads out of a buffer, so nothing in it exercises arx_load reading a
# container off ArFS -- the path every real `insmod` takes. This ships the same
# container the fixture holds over fw_cfg, imports it, loads it, CALLS THE
# COMMAND IT REGISTERED, and unloads it.
#
# THE BYTES COME FROM THE COMMITTED FIXTURE rather than from krc. A gate that
# built its own module would not run until ci/KERNRIFT_PIN moved, which is the
# same argument gen-arx-fixture.sh makes for committing the bytes; and using the
# fixture means this row and modtest cannot drift onto different containers.
MODARXM="$DIR/gatemod_from_fixture.arxm"
python3 - "$DIR/tests/fixtures/mod_e2e_fixture.kr" "$MODARXM" <<'PYMOD'
import re, sys
src = open(sys.argv[1]).read()
# Only the first builder: the file holds two modules and badmod is not this one.
body = src[:src.index('static uint64 MOD_BAD_LEN')]
n = int(re.search(r'MOD_E2E_LEN = (\d+)', body).group(1))
d = bytearray(n)
for m in re.finditer(r'store8\(b \+ (\d+), (\d+)\)', body):
    d[int(m.group(1))] = int(m.group(2))
open(sys.argv[2], 'wb').write(bytes(d))
PYMOD
# THE SAME CONTAINER, SIGNED. Not a second build: arxsign appends a SIGTAB to the
# bytes above, so the only difference between the file that is refused and the
# file that loads is the signature. That is what makes the refusal row mean
# something -- a separately built module would leave open whether it was rejected
# for some other reason.
MODSIGNED="$DIR/gatemod_signed.arxm"
python3 "$DIR/tools/arxsign.py" "$MODARXM" "$MODSIGNED" 2>/dev/null \
    || { echo "  FAIL: could not sign the module fixture"; FAIL=$((FAIL+1)); }
MODPUB="$(python3 "$DIR/tools/arxsign.py" --pubkey)"
MODOUT="$(printf '\nimport opt/mod /unsigned.arxm\ninsmod /unsigned.arxm\nmodkey add %s\nimport opt/modsig /gatemod.arxm\ninsmod /gatemod.arxm\nlsmod\ngatemod\nrmmod gatemod\nlsmod\npoweroff\n' "$MODPUB" \
    | timeout 60 qemu-system-x86_64 -no-reboot -display none -serial stdio \
        -kernel "$IMG" -fw_cfg "name=opt/mod,file=$MODARXM" \
        -fw_cfg "name=opt/modsig,file=$MODSIGNED" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g')"
modcheck() {
    TOTAL_MOD=1
    if printf '%s' "$MODOUT" | grep -aq "$2"; then
        PASS=$((PASS + 1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL: $1  (missing: '$2')"
    fi
}
# THE REFUSAL FIRST, AND THROUGH THE SHELL. modtest proves the check in the
# loader; this proves an operator typing `insmod` on an unsigned file in a
# writable filesystem is refused -- which is the situation the signature exists
# for. E314 is asserted by number so a refusal for some unrelated reason cannot
# pass as this one.
modcheck "an unsigned module is refused by insmod" "E314"
modcheck "a module is imported and loaded from a file" "loaded gatemod (abi 1, version 42"
modcheck "lsmod names the loaded module" "gatemod  abi 1  version 42"
modcheck "lsmod attributes the command to its module" "gatemod  from gatemod"
# THE RETURN VALUE IS THE ASSERTION. 1 is the module's own call counter, so it
# cannot be produced by a dispatch that found nothing (which prints the unknown-
# command line instead) or by a module whose statics did not survive the load.
modcheck "the module's command runs through the shell" "module command returned 1"
modcheck "rmmod unloads it" "unloaded gatemod"
modcheck "and takes its command with it" "modules loaded 0, commands registered 0"
rm -f "$MODARXM" "$MODSIGNED"
# RING 3. The privilege drop, end to end: a 16-byte program in the arena issues
# int 0x80 with the proc_exit number and the kernel comes back with its code.
#
# THE EXIT CODE IS THE ASSERTION, not "it did not crash". 42 cannot be produced
# by a launch that silently did nothing (0) or by most failures (1), and the
# value travels the whole path -- ring-3 rax -> the trap frame -> sys_dispatch
# -> svc_proc_exit -> svc_exit_asm's unwind -> the shell. Any link broken and
# the number does not arrive.
check "a program runs in ring 3 and exits through the trap" "ring3 exit: 42"
# The page tables are READ BACK rather than trusted: U/S is an AND across all
# four levels, so "the arena is user" is a claim about PML4, PDPT and PD
# together. The kernel heap must NOT carry the bit -- that half is what makes
# the first half mean something.
check "the arena is user-accessible" "ring3 code user: yes"
check "the kernel heap is not"       "kheap user: no"
check "ring3test finishes"           "RING3TEST DONE"

# --- the SYSCALL door ---------------------------------------------------------
#
# The same twelve services reached without an IDT lookup and without the CPU
# writing an exception frame. The trap gate stays; this is a second door.
#
# THE CONFIGURATION ROWS ARE READ BACK FROM THE MSRs, not echoed from what was
# written. STAR's two halves are what make the selectors right -- 0x08 gives the
# kernel CS 0x08 and SS 0x10, 0x10 gives SYSRET CS 0x23 and SS 0x1B, which are
# SEL_UCODE and SEL_UDATA -- and a wrong STAR does not fault at `wrmsr`. It
# faults on the way OUT of the first real syscall, somewhere else entirely.
check "the SYSCALL door is enabled"   "SYSCALL      : enabled"
check "STAR names the kernel selectors" "STAR kernel : 8"
check "STAR names the user selectors"   "STAR user   : 16"
check "LSTAR holds an entry point"      "LSTAR set   : yes"

# AND THE ONLY TEST THAT CAN PROVE IT WORKS RUNS IN RING 3. SYSRET returns to
# ring 3 UNCONDITIONALLY -- unlike IRET, which returns to the saved CS -- so the
# kernel cannot make a call through this door and come back. Measured rather
# than reasoned: the first attempt died with err=0x15 (P | U/S | I/D), an
# instruction fetch from user mode against a supervisor page, at a kernel rip.
#
# THE PROGRAM MAKES TWO CALLS AND THAT IS THE WHOLE DESIGN. svc_proc_exit never
# returns, so a program that only exited would prove the ENTRY and say nothing
# about SYSRET. The first call is svc_time_ns, which comes back, so reaching
# exit 42 means the return landed on the right stack at the right RIP.
#
# WHAT IT DOES *NOT* PROVE, and this was measured rather than assumed: that
# STAR's user half is right. SYSRET DOES NOT CONSULT THE GDT -- it loads CS and
# SS from the MSR and synthesises ring-3 attributes, which is most of why it is
# fast. Setting STAR[63:48] to 0x18 points CS at the TSS descriptor's selector
# and the program STILL exits 42, because nothing reads that descriptor on the
# way out. The wrong selectors only bite at the next interrupt, somewhere else
# entirely. So the `STAR user` row above is not decoration -- it is the only
# thing standing between a wrong base and a fault nobody can trace back.
check "a ring-3 program enters through SYSCALL and returns" "ring3fast exit: 42"
# BOTH CALLS COUNTED, BY THE COUNTER THE TRAP GATE INCREMENTS. This is what
# separates "the fast path reached sys_dispatch" from "something answered": a
# stub answering from the wrong place could still exit 42 while leaving the
# count at zero.
check "both fast calls reach the shared dispatcher" "ring3fast calls: 2"
# AND BOTH ARE RECORDED AS USER CALLS. sys_dispatch decides that by `cs & 3` on
# the frame, and the frame's CS is SYNTHESISED by the fast stub -- so this is
# the only row that reads it. A stub pushing SEL_KCODE has a ring-3 program's
# calls recorded as the kernel's own, and mutation confirmed nothing else
# noticed: every other row stayed green.
check "and both are recorded as user calls"        "ring3fast user : 2"
check "the fast path does not overflow IST1"        "ring3fast IST1 : intact"
check "ring3fast finishes"                          "RING3FAST DONE"
# RUN TWICE, AND THE SECOND RUN IS THE WHOLE POINT OF THE SECOND RUN.
#
# svc_proc_exit NEVER RETURNS -- it unwinds to the launcher -- so a program that
# exits THROUGH this door leaves the stub's closing `swapgs` unexecuted and GS
# swapped: the kernel holding the per-CPU base, KERNEL_GS_BASE holding the
# user's 0. The next entry then swaps to 0, `mov gs:[0], rsp` writes to address
# zero, and the machine RESETS. The first run is perfect every time.
#
# It was found by the junk-argument pass, which reported it as "the shell died"
# -- true, and three commands away from the cause. This row names it: two
# launches, two complete results.
countcheck "a second fast-path launch survives the first one exiting" "ring3fast exit: 42" 2
countcheck "and both launches reach the dispatcher"                   "ring3fast calls: 2" 2

# A ring-3 program has to survive being INTERRUPTED, which ring3test cannot
# show: three instructions retire long before IRQ0's 10 ms. A hardware
# interrupt taken at CPL 3 switches to TSS.RSP0 exactly as a fault does, and
# RSP0 was 0 -- so this was a live triple fault behind a passing suite. The red
# state is silence: no line, no shell, QEMU exits.
#
# The tick count is asserted to be non-trivial, not merely present. `ticks: 0`
# is what the first two attempts at this row printed while passing, because a
# 33.5 M-iteration loop fits between ticks; the row would have been green and
# meaningless. 536 M measures 139.
#
# THE ORDER OF THIS SESSION IS LOAD-BEARING, so do not move ring3spin above
# arxtest and ring3test. Both of those launch a program that calls proc_exit,
# and that path used to return without ever restoring RFLAGS -- so IF stayed 0
# and the kernel ran with interrupts off from then on. `interrupted: yes` after
# them is the regression test for it; the same row run first passes either way
# (measured: 140 ticks standalone, 0 after ring3test).
#
# `rec mark` IS NOW IN THAT SET TOO, and it is there deliberately rather than
# because the event-ring rows had to go somewhere. rec_event brackets its
# sequence allocation with save-flags/cli/restore, so a rec_event that forgets
# to restore leaves IF clear for the rest of the boot -- the identical failure,
# from a second source. Measured: with restore_flags dropped from rec_event,
# every row the event ring itself adds stays GREEN and this one turns red.
# Nothing between here and ring3spin may be allowed to re-enable interrupts.
checkseg "a ring-3 program survives timer interrupts" R3SPIN R3BUSY "ring3 spin exit: 42"
checkseg "and is really interrupted, not just fast" R3SPIN R3BUSY "interrupted: yes"
checkseg "ring3spin finishes"                       R3SPIN R3BUSY "RING3SPIN DONE"

# PREEMPTION. ring3hang is `jmp $` in ring 3 -- no syscall, no exit path, nothing
# to return through. Before the timer could kill a program this command hung the
# machine outright, so every row after it is also evidence: they exist by being
# reached. ring3spin above cannot cover this and says so -- a bounded spin cannot
# distinguish "was preempted" from "finished on its own".
# THE BRANCHES, WITH NO TIMER AND NO PROGRAM. One of them -- "in a service is
# never killed" -- cannot be reached by any runtime row here: it would need a
# service call to outlast the budget, and its absence would not show up as a
# hang or a red row but as a half-written volume.
# THE OTHER DIRECTION, and the one a spin-loop test cannot cover. ring3busy makes
# 1.5 million syscalls and outlives the budget more than threefold; it must NOT be
# killed. This row is why the deadline is reset by the SYSCALL rather than by the
# timer: the first design had the timer clear it whenever a tick landed during a
# service, which is unreachable, because `int 0x80` is an interrupt gate and IF is
# clear for the whole service. Every spin-loop row passed over that bug.
checkseg "a syscall-making program is NOT killed"   R3BUSY R3HANG "busy survived: yes"
checkseg "and it really did outrun the budget"      R3BUSY R3HANG "ring3 busy exit: 42"
checkseg "ring3busy finishes"                       R3BUSY R3HANG "RING3BUSY DONE"
checkseg "the preemption branches are all correct"  R3HANG R3FNX "preempt selftest failures: 0"
checkseg "the budget knob takes"                    R3HANG R3FNX "budget ticks: 20"
checkseg "a ring-3 program that never exits is killed" R3HANG R3FNX "preempted: yes"
# 57344 is 0xE000, PROG_EXIT_OVERRUN. Asserted as the NUMBER because "preempted:
# yes" is printed from the same branch that reads it -- a row checking only the
# word would pass on a kill that reported the wrong reason to its caller.
checkseg "and the caller is told it was an overrun" R3HANG R3FNX "hang exit: 57344"
checkseg "ring3hang finishes"                       R3HANG R3FNX "RING3HANG DONE"

# --- a fault in ring 3 kills the program, not the machine -------------------
#
# Both error codes are asserted, and both are load-bearing:
#
#   #PF err=0x7   present + write + USER. The target is the kernel heap, which
#                 is present and writable -- the only thing refusing the store
#                 is the U/S bit. An unmapped address would fault with 0x6 and
#                 prove nothing about isolation.
#   #GP err=0x0   a ring-3 `out`. IOPL is 0 and the TSS declares no I/O bitmap,
#                 so ring 3 has no port access.
#
# The exit codes 61454 / 61453 are 0xF000 + vector (14, 13), so the row also
# pins WHICH fault happened -- a handler that killed the program on the wrong
# vector would still print "program killed".
#
# `kheap intact: yes` is separate from the fault on purpose: "the CPU faulted"
# and "the write did not land" are two claims, and only the second one is the
# isolation property.
# W^X, EXECUTED. The program writes one `ret` byte onto its own stack and calls
# it: the store must succeed and the fetch must not. err=0x15 is the CPU
# spelling that out -- bit 0 present, bit 2 USER, bit 4 instruction fetch -- and
# it is a different code from the 0x7 below, so the two #PF rows cannot pass on
# each other's fault.
#
# This needs the program stack to be a 2 MiB page of its own, which is why it
# is: page attributes are per-page, and a stack sharing a page with the code
# that runs from it cannot be no-execute without that code being no-execute too.
#
# It also caught a divergence worth keeping in mind. These commands used to
# allocate their own 64 KiB stack from the arena HEAP -- executable, and not the
# page `run` hands a program -- so the first version of this row returned 7,
# meaning the `ret` ran, while the real program stack was already correct. They
# now all use svc_stack_top, the stack a program actually gets.
checkseg "a ring-3 program cannot execute its own stack" R3FNX R3FPF "fault: #PF err=0x15"
checkseg "and is killed for it like any other fault" R3FNX R3FPF "ring3 fault exit: 61454"
checkseg "a ring-3 page fault is refused with U/S" R3FPF R3FGP "fault: #PF err=0x7"
checkseg "and the program is killed, not the kernel" R3FPF R3FGP "ring3 fault exit: 61454"
checkseg "the kernel heap survives the attempt" R3FPF R3FGP "kheap intact: yes"
checkseg "a ring-3 out is refused with #GP" R3FGP R3FEND "fault: #GP err=0x0"
checkseg "and that program is killed too" R3FGP R3FEND "ring3 fault exit: 61453"
# The shell is still there after two kills. Without this the rows above would
# pass on a kernel that printed the report and then wedged.
checkseg "the shell outlives both kills" R3FGP R3FEND "RING3FAULT DONE"

echo "=== the abandoned-entry guard ==="
# THE ROW THAT MAKES rec_write's FIRST STORE FALSIFIABLE. `store64(e + RE_SEQ, 0)`
# survived every mutation for two tasks and was twice written off as unreachable
# -- once by the implementer, once by me. It was neither dead nor unreachable:
# killing it needs a slot written a FULL LAP ago, a writer that dies between the
# field stores and the seq store, and a reader that asks for the old sequence.
# Nothing in the kernel did the last two, so "no row reddens" was evidence of a
# missing harness, not of dead code.
#
# rectest supplies both, the same way errtest injects deliberate block failures
# to test rollback.
#
# IT DRIVES THE PRODUCTION WRITER, not a copy of it, and that distinction is the
# whole value of the row. The first version of rec_abandon was a hand-written
# duplicate of rec_event's body carrying its own zeroing store, so this row went
# red when the COPY's store was deleted and stayed green when the real one was
# -- the mutation that the row exists to catch passed at 625/0. Both now go
# through rec_write with an abort flag, so there is one store to delete.
#
# Measured on the single remaining store: deleting it turns this into
# `RECTEST FAIL: abandoned-slot-still-validates-as-old`.
# MARKERS THAT ARE NOT PREFIXES OF THE OUTPUT THEY DELIMIT. The first draft used
# RECT/RECTEND, and seg() matches its start marker with index(), so the line
# `RECTEST OK: ...` matched RECT as a START marker, reset the buffer and dropped
# the very line being asserted -- the row went red while the output was right
# there in the capture. Any marker that is a prefix of a string inside its own
# section does this, and the failure looks like a missing feature rather than a
# broken delimiter.
checkseg "the abandoned-entry guard holds" RECGA RECGB "RECTEST OK:"
# AND THE CEILING IS PINNED, because it is hand-kept. rec_undecoded_dump walks
# 1..REC_CODE_MAX, a literal in core/record.kr; documenting a code at or above
# it leaves that code unwalked and the row silently narrower. Measured: dropping
# REC_CODE_MAX to 239 changes no result. So the constant is compared against the
# highest number ERRORS.md documents.
REC_MAXC="$(sed -n 's/^static uint64 REC_CODE_MAX = \([0-9]*\).*/\1/p' "$DIR/core/record.kr" | head -1)"
REC_HIDOC="$(grep -oE '^\| [0-9]+ \|' "$DIR/docs/ERRORS.md" | grep -oE '[0-9]+' | sort -n | tail -1)"
if [ -z "$REC_MAXC" ] || [ -z "$REC_HIDOC" ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: could not read REC_CODE_MAX or the highest documented code"
elif [ "$REC_MAXC" -gt "$REC_HIDOC" ]; then
    PASS=$((PASS+1)); echo "  PASS: the decode walk reaches past every documented code ($REC_MAXC > $REC_HIDOC)"
else
    FAIL=$((FAIL+1))
    echo "  FAIL: REC_CODE_MAX is $REC_MAXC but ERRORS.md documents up to $REC_HIDOC"
    echo "        codes at or above the ceiling are never asked of ar_strerror"
fi
# `rec tail N` TAKES ITS ARGUMENT. The design specified it; the first
# implementation hardcoded 16 and recorded the drop nowhere, which is the class
# of silent narrowing the final review exists to catch. Both halves asserted:
# a bad argument is a usage error rather than a silent 0, and a good one is
# honoured.
if seg RECGA RECGB | grep -qF "usage: rec tail [N]"; then
    PASS=$((PASS+1)); echo "  PASS: 'rec tail' rejects a non-numeric count"
else
    FAIL=$((FAIL+1)); echo "  FAIL: 'rec tail banana' did not report a usage error"
fi
# THE LADDER, ASKED BEHAVIOURALLY. The structural row earlier in this file
# compares ERRORS.md against `if code ==` lines in core/arfs.kr, which proves a
# decode LINE EXISTS -- not that control reaches it. A rung shadowed by an
# earlier one, or stranded behind an early return, satisfies that grep and still
# prints "unknown error" into a crash log.
#
# So this asks the guest. rec_undecoded_dump calls ar_strerror on every code in
# 1..240 and lists the ones that come back undecoded; the set it prints must be
# exactly the set of numbers ERRORS.md does not document. Both sides derived,
# and the guest's side comes from calling the function.
# SET ARITHMETIC IN PYTHON, NOT comm. comm needs LEXICALLY sorted input and
# these are numbers -- feeding it `sort -un` output gives "input is not in
# sorted order" and a wrong answer, which is exactly what the first draft of
# this row did.
REC_LADDER_MSG="$(seg RECGA RECGB | sed -n 's/^RECCODES:.*/&/p' | head -1)"
if [ -z "$REC_LADDER_MSG" ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: the guest did not report its undecoded codes"
else
    # THE WALK'S OWN CEILING, PASSED IN, not a second copy of it. This said
    # `range(1, 241)` while the guest walked 1..REC_CODE_MAX-1, so the two
    # agreed only for as long as nobody moved the constant -- and the row that
    # pins REC_CODE_MAX against ERRORS.md, twenty lines above, would have stayed
    # green while this one compared the guest's list against a different range
    # and reported phantom disagreements at the top end.
    # THE DOCUMENTED SET COMES FROM errdoc_codes, the preamble's one status
    # filter, and from nowhere else: a host-tools row (`live (host)`) is
    # undocumented to the kernel on this side exactly as it is on the
    # structural row's, so the guest's walk and this set still agree. The
    # python opens no file; S-FILTER (section ui-host) pins that, because a
    # second reader here is how the two ladders would drift. An EMPTY set is a
    # failure (exit 3 -> "did not run"), never "nothing documented".
    REC_LADDER_DIFF="$(printf '%s' "$REC_LADDER_MSG" | REC_MAXC="$REC_MAXC" REC_DOC_CODES="$(errdoc_codes kernel)" python3 -c '
import sys, re, os
line = sys.stdin.read()
undec = set(int(x) for x in re.findall(r"\d+", line.split(":",1)[1]))
doc = set(int(x) for x in os.environ["REC_DOC_CODES"].split())
if not doc: sys.exit(3)
allc = set(range(1, int(os.environ["REC_MAXC"])))
undoc = allc - doc
bad_doc = sorted(undec & doc)      # documented, yet ar_strerror says unknown
bad_und = sorted(undoc - undec)    # undocumented, yet it decodes anyway
out = []
if bad_doc: out.append("documented but undecoded: " + " ".join(map(str, bad_doc)))
if bad_und: out.append("undocumented but decoded: " + " ".join(map(str, bad_und)))
print(" | ".join(out))
')"
    rec_ladder_rc=$?
    # THE EXIT STATUS, because an empty result is this row's PASS condition and a
    # crashed python also produces one. The first version opened "docs/ERRORS.md"
    # relative to the CWD, so running the gate from anywhere else made python
    # traceback and the row print PASS over it -- a vacuous pass of exactly the
    # kind this file keeps finding elsewhere. The python reads no path at all
    # now (the set arrives in REC_DOC_CODES), and a non-zero status is a
    # failure rather than a silence.
    if [ "$rec_ladder_rc" -ne 0 ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: the decode comparison did not run (python exit $rec_ladder_rc)"
    elif [ -z "$REC_LADDER_DIFF" ]; then
        PASS=$((PASS+1)); echo "  PASS: every documented code decodes when ar_strerror is actually called"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: ar_strerror's behaviour and ERRORS.md disagree"
        echo "        $REC_LADDER_DIFF"
    fi
fi
# NOT A BARE 'RECTEST OK' MATCH. rec_selftest prints its own FAIL lines and then
# returns, so a run that failed one check still reaches the end of the session;
# asserting the absence of any FAIL line is what makes a partial failure visible
# rather than merely un-asserted.
if seg RECGA RECGB | grep -q 'RECTEST FAIL'; then
    FAIL=$((FAIL+1)); echo "  FAIL: rectest reported a failure"
    seg RECGA RECGB | grep -a 'RECTEST FAIL' | sed 's/^/        /' | head -4
else
    PASS=$((PASS+1)); echo "  PASS: rectest reported no failures"
fi
# THE FAULT LATCH, whose two halves are one conditional and only one of which
# the session could see. `if (cs & 3) == 3 { rec_in_fault = 0 }` releases the
# slot for routine ring-3 faults and HOLDS it for ring-0 ones, so that a fault
# raised by the code reporting a kernel death cannot overwrite the death it is
# reporting. Reverting it to an unconditional clear reddened NOTHING in this
# file, because the hold is only observable if something faults again after a
# CPL-0 fault -- and in production nothing does: the machine halts.
#
# rec_latchtest calls the production rec_fault directly to stage that second
# fault, the same way rec_abandon stages a writer that dies mid-write. The
# trap entry is not reproduced; the latch and the slot are the real ones.
checkseg "the ring-0 fault latch holds and the ring-3 one releases" RECGA RECGB \
    "RECTEST OK: the ring-0 latch held, the ring-3 latch released, the banner stayed quiet"
# THE BANNER'S OWN-BOOT GUARD, which no reboot can cover: rec_boot_banner runs
# once, at boot, before this boot has faulted, so deleting
# `if rec_fault_boot() >= rec_boot_seq() { return }` changes nothing on any real
# boot. rec_latchtest leaves the slot holding a valid CPL-0 fault stamped with
# the RUNNING boot -- it asserts all three of those preconditions itself, and
# they fail as RECTEST FAIL lines if they stop holding -- and then calls the
# banner. Nothing may come out.
#
# Scoped to the segment rather than to the whole session capture: the banner is
# a boot-time line, so an unscoped absence grep would also be asserting that
# THIS boot printed no banner -- true, but a different claim, and one that would
# quietly take over as the reason the row is green.
if seg RECGA RECGB | grep -q 'last boot died'; then
    FAIL=$((FAIL+1)); echo "  FAIL: the banner fired for a fault from the running boot"
    seg RECGA RECGB | grep -a 'last boot died' | sed 's/^/        /' | head -2
else
    PASS=$((PASS+1)); echo "  PASS: the banner stays quiet for a fault from the running boot"
fi

echo "=== the fault slot ==="
# READ BACK IN THE SAME SEGMENT AS THE FAULT THAT WROTE IT. `rec last` runs
# between `ring3fault pf` and the R3FGP marker, so these rows cannot be
# satisfied by the nx fault before them or the gp fault after them -- which
# matters, because all three write the same slot and only the middle one has a
# CR2 worth checking.
checkseg "a ring-3 fault lands in the slot" R3FPF R3FGP "rec: fault #PF err=0x00000007"
# THE READER'S THREE DERIVED FIELDS IN ONE STRING: the CPL out of the recorded
# CS, the boot sequence out of the slot, and the code `rec last` renders from
# that CPL. Measured: reading CPL from RF_VEC instead of RF_CS prints `cpl=2`,
# storing 0 for RF_BOOT prints `boot 0`, and inverting the reader's CPL test
# prints the kernel string -- each reddens this row and nothing else.
#
# IT DOES NOT COVER THE WRITER'S CHOICE OF CODE, and saying so matters because
# the string looks like it would. `rec last` derives the code from CS rather
# than reading one back, so inverting rec_fault's own `(cs & 3) == 3` leaves
# this row green. The row below is what catches that.
# PINNED TO *THIS* FAULT'S RIP, for the same reason the ring row below is.
# `cpl=3 boot 1 (...)` on its own is produced by all three ring-3 faults in this
# session -- nx before, gp after -- so the bare string is satisfied by a slot
# holding the WRONG fault entirely. Measured: with rec_fault's slot writes
# suppressed, the nx fault's leftover slot kept this row green while the rows
# either side of it went red.
REC_PF_RIP="$(seg R3FPF R3FGP | sed -n 's/^fault: #PF err=0x7 rip=\(0x[0-9a-f]*\).*/\1/p' | head -1)"
if [ -n "$REC_PF_RIP" ]; then
    checkseg "and is stamped with the ring-3 code, not the kernel one" R3FPF R3FGP \
        "rip=$(printf '0x%08x' "$REC_PF_RIP") cpl=3 boot 1 (a ring-3 program was killed by a CPU exception)"
else
    FAIL=$((FAIL+1))
    echo "  FAIL: no '#PF err=0x7' report in the segment, so the slot's derived"
    echo "        fields have no faulting rip to be pinned against"
fi
# THE RING ENTRY, not just the slot, and the only row that reads a code the
# WRITER stored. Deleting rec_fault's rec_event call, or inverting the CPL test
# it picks the code with, reddens this and leaves every other row green.
#
# PINNED TO *THIS* FAULT'S RIP, because `ring3fault nx` faults earlier in the
# session and writes a kind=2 entry too -- and `rec tail` prints the whole ring,
# so a bare "kind=2 code=237" match inside this segment is satisfied by the nx
# fault's entry and would survive the pf path losing its event entirely. The
# RIP comes from the stock fault report, which knows nothing about the record,
# and is re-rendered in put_hex's zero-padded form.
if [ -n "$REC_PF_RIP" ]; then
    checkseg "and is also an event in the ring, for this fault" R3FPF R3FGP \
        "kind=2 code=237 (a ring-3 program was killed by a CPU exception) arg=$(printf '0x%08x' "$REC_PF_RIP")"
else
    FAIL=$((FAIL+1))
    echo "  FAIL: no '#PF err=0x7' report in the segment, so the ring entry has no"
    echo "        faulting rip to be compared against"
fi

# CR2 COMPARED AGAINST A KNOWN ADDRESS, never merely present. `ring3fault pf`
# writes to ar_heap_base, and `mem` printed that address earlier in this same
# session -- so the two are read from the guest and compared, rather than
# pinned to a constant that would have to be edited whenever the heap moves.
#
# A BARE "cr2=" GREP WOULD PASS ON ZERO, which is the whole failure mode: a
# handler that never reads CR2 leaves the field 0, and 0 is a perfectly
# well-formed hex address. So the base is required to be present AND non-zero
# before it is used, because "cr2=0x00000000" would otherwise be compared
# against an empty or zero expectation and pass on nothing at all.
REC_HEAP_HEX="$(sed -n 's/^  heap base       : \(0x[0-9a-f]*\).*/\1/p' "$OUT" | head -1)"
case "$REC_HEAP_HEX" in
    0x*[1-9a-f]*) checkseg "the recorded cr2 is the address that actually faulted" \
                      R3FPF R3FGP "cr2=$REC_HEAP_HEX" ;;
    *) FAIL=$((FAIL+1))
       echo "  FAIL: mem reported no non-zero heap base ('$REC_HEAP_HEX'), so the cr2"
       echo "        comparison has nothing to compare against" ;;
esac

# --- machine profile (core/machine.kr) -------------------------------------------
# Every row is scoped to a segment: `machine` prints the same four labels each
# time, so an unscoped grep would pass on the wrong invocation's output.
# --- pci inventory (core/devices.kr) ---------------------------------------------
# std/pci.kr was a complete driver nothing imported; these rows are the first
# evidence it enumerates a real bus rather than compiling.
checkseg "devices: enumerates the pci bus" DEVA DEVB "pci devices, platform virtual"
checkseg "devices: finds the host bridge at 00:00.0" DEVA DEVB "00:00.0  8086:1237  bridge"
checkseg "devices: classifies the e1000 as network" DEVA DEVB "8086:100e  network"
# Function 1 of a multifunction device. Added because a mutation that skipped
# the pci_is_multifunction branch entirely -- dropping 6 devices to 4 -- passed
# every other row here: they all happen to name function-0 devices, so nothing
# was actually testing the inner probe loop.
checkseg "devices: probes functions beyond 0" DEVA DEVB "00:01.1  8086:7010  storage"
# The class walk is what a NIC driver will use to find its device, so it is
# asserted separately from the listing that happens to contain the same bytes.
checkseg "devices: locates an ethernet controller by class" DEVA DEVB "ethernet     : 8086:100e"
# Marking is per-device, not global: the emulated display is flagged and the
# emulated-real Intel parts beside it are not. A blanket "everything is virtual"
# would pass a bare "platform virtual" check and fail this one.
checkseg "devices: flags only the hypervisor-vendor device" DEVA DEVB "1234:1111  display  [virtual]"
absentseg "devices: does not flag emulated-real hardware as virtual" DEVA DEVB "8086:1237  bridge  [virtual]"
checkseg "machine: surfaces the platform kind" MACHA MACHB "platform     : virtual"
checkseg "machine: reports the rung that decided" MACHA MACHB "ui mode      : pointer-first  (default)"
checkseg "machine: form factor is honestly unknown" MACHA MACHB "form factor  : unknown  (none)"
checkseg "machine: probes keyboard and pointer" MACHA MACHB "inputs live  : keyboard pointer"
checkseg "machine: override is applied and attributed" MACHB MACHC "ui mode      : touch-first  (override)"
# THE INVARIANT THIS SUBSYSTEM EXISTS FOR. Under a touch-first mode the keyboard
# and pointer are STILL LIVE. If a future edit makes the UI mode gate input
# liveness, this is the row that goes red -- and it is the whole reason
# capabilities and mode are separate fields rather than one enum.
checkseg "machine: touch-first does NOT disable keyboard or pointer" MACHC MACHD "inputs live  : keyboard pointer"
checkseg "machine: override persists to /machine.cfg" MACHC MACHD "touch"
checkseg "machine: an unknown mode name is refused" MACHD MACHE "machine: expected pointer, touch or auto"
checkseg "machine: auto clears the override" MACHE MACHF "override     : none"
checkseg "machine: cleared override falls back to the ladder" MACHE MACHF "ui mode      : pointer-first  (default)"
# A hand-edited /machine.cfg naming an unknown mode is REFUSED with its own code
# rather than ignored. `machine reload` is what makes 177 observable: raised only
# at boot, it would fire before there is a console to report it on.
checkseg "machine: malformed /machine.cfg raises E177" MACHG MACHH "machine: machine override names an unknown mode (E177)"
checkseg "machine: refused override leaves the mode intact" MACHG MACHH "ui mode      : pointer-first  (default)"

# Stage 1a: the int 0x80 gate. "on IST1: yes" is the ONLY evidence available
# that the TSS descriptor and its IST1 entry are correct -- the assembler has
# no `str` and no `sgdt`, so nothing can read TR or the GDTR back. Shown
# non-vacuous by building with IST=0 in the gate, which flips it to NO while
# the syscalls themselves keep working.
check "syscall gate reaches con_write" "[sys] con_write through int 0x80"
# THE POINTER CHECK. A kernel address handed to con_write is refused even though
# it is perfectly readable -- readability was never the question. Without this
# the kernel dereferences any address a program names, which is the thing ring 3
# would otherwise be bought to prevent and would not.
checkseg "syscall refuses a kernel pointer" "unknown 99" "time_ns" "kernel ptr   : refused"
check "syscall runs on the IST1 stack"  "on IST1      : yes"
check "syscall IST1 stack not overflowed" "IST1 guard   : intact"
# RSP0's stack, checked the same way. It matters more than IST1's: IST1 backs
# only the syscall gate, while RSP0 backs every fault and every hardware
# interrupt taken at CPL 3 -- and it was left at 0 through the whole first
# ring-3 milestone, which is a triple fault on the first timer tick with no
# output at all to say so.
check "RSP0 stack not overflowed"         "RSP0 guard   : intact"
check "syscall number 0 refused"        "reserved 0   : refused"
# Real-hardware readiness: neither of ApexRift's QEMU outputs exists on silicon
# (ramfb comes from fw_cfg; the serial mirror switches off with no UART), so
# vga_putc writing 0xB8000 is all that is left. Reads the cells back rather than
# trusting that putc was called.
check "text output reaches VGA memory"  "vga readback : VGA present at 0xB8000"
check "unknown syscall refused"         "unknown 99   : refused"

# --- the refusal and exhaustion paths reach the crash record ------------------
#
# WHY THESE ARE BOUNDED BY A MARK RATHER THAN GREPPED OUT OF THE CAPTURE. The
# ring is shared and this session runs a great deal before and after systest --
# three ring-3 faults write kind-2 entries, and `rec tail` is typed four times.
# A bare grep for "kind=4" anywhere in $OUT is satisfied by an entry some other
# command produced, which is a trap this plan has been caught by more than once.
# So `rec mark` is typed immediately before systest and `rec tail` immediately
# after, and both assertions read only that segment.
#
# The mark itself is the CONTROL. `rec tail` prints the newest sixteen entries
# oldest-first, so if the mark is missing from the segment the window did not
# open where this thinks it did and the counts below would be measuring the
# wrong stretch of ring.
checkseg "the systest window opens on a mark" SYSRECA SYSRECB \
    "kind=1 code=0 arg=0x4d41524b"
# 182 FROM RING 0, through int 0x80. systest hands con_write a kernel string
# literal; svc_ptr_ok refuses it, and until this task the refusal existed only
# as a return value and an ar_errno that the next operation overwrites.
checkseg "a refused syscall pointer is recorded" SYSRECA SYSRECB \
    "kind=4 code=182 (syscall buffer pointer outside the caller's arena)"
# 242, AND IT IS THE ONLY ARENA EXHAUSTION IN THE SUITE. systest asks for 64 GiB
# through syscall 7; the allocator coalesces, finds nothing, and refuses. The
# arg is the requested size in bytes, which is the one number a reader of a
# crash log needs and the one the return value cannot carry.
checkseg "the allocator's refusal is recorded, with the size" SYSRECA SYSRECB \
    "kind=5 code=242 (the program arena has no block large enough) arg=0x1000000000"
checkseg "and systest saw the refusal too" SYSRECA SYSRECB "huge alloc   : refused"
# NEITHER EVENT MAY APPEAR ON A SUCCESS PATH. svc_ptr_ok runs on every buffer
# argument of every syscall and arena_alloc is a program's malloc, so a call
# site accidentally placed on the taken branch would not be a wrong entry, it
# would be thousands of them -- and the ring would lap and destroy the fault
# evidence it exists to keep. This session runs fstest, errtest, arxtest,
# ring3test and a program launch before the mark, all of which allocate from the
# arena and pass pointers to services, and the count is asserted at ZERO by the
# "the ring starts empty" and "events 1" rows above. THIS row pins the other
# end: the whole capture holds a small, countable number of these entries.
#
# COUNTED BY SEQUENCE NUMBER, deduplicated, so the answer is "how many such
# events did this boot write" and not "how many times were they printed". Every
# entry is stamped with its own monotone seq, and `rec tail` is typed three
# times in this session -- a raw line count would change if a fourth were added,
# which has nothing to do with the property under test.
REC_K45="$(grep -aoE '^[0-9]+ kind=(4|5) code=[0-9]+' "$OUT" | sort -u | wc -l)"
if [ "$REC_K45" -eq 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: refusal and allocation events stay off the success paths (exactly 2 in the boot)"
else
    FAIL=$((FAIL+1))
    echo "  FAIL: the boot wrote $REC_K45 refusal/allocation events, expected exactly 2"
    echo "        Fewer means systest's two are missing; more means a call site fires"
    echo "        on a path that succeeds -- svc_ptr_ok runs on every buffer argument"
    echo "        of every syscall and arena_alloc is a program's malloc, so one"
    echo "        misplaced site is thousands of entries and a lapped ring."
    grep -aoE '^[0-9]+ kind=(4|5) code=[0-9]+.*' "$OUT" | sort -u | sed 's/^/        /' | head -8
fi

# A hosted program reached back into the kernel and printed this itself. It is
# the first output on the serial line that was not produced by kernel code.
check "hosted program console output" "SVCHELLO"
# A program that leaves via exit() from several frames deep, not by returning.
check "hosted program exit path" "SVCEXIT"
# The volume is derived from the heap now, so its size is a real output rather
# than a constant. Pinning it catches a regression in bd_init's sizing that no
# functional test would notice -- everything still works on a smaller disk until
# the compiler's working set stops fitting.
# heap 92 -> 70 MiB and volume 23 -> 17 MiB because the user arena is carved
# from RAM ahead of the heap: a quarter of available, 22 MiB at this size, less
# the 2 MiB the crash record now takes off the front -- so 20 MiB of arena and a
# heap that is unchanged, because the record comes out of the arena's share and
# not the heap's. Pinned exactly, not loosely, so a change to the split has to be
# an intentional edit here rather than something that drifts unnoticed.
#
# 20 MiB is NOT enough to self-host -- krc needs ~48 MiB of arena and this
# machine size cannot give it. That is a documented limit of -m 128, not a
# regression; the self-hosting test runs at -m 1024.
check "memory report present" "[mem] ram=128MiB heap=70MiB volume=17MiB hi=0MiB arena=20MiB u=yes k=no fsbuf=static rec=0x02000000"
# Asserted as part of the pinned boot line above: u=yes k=no. Kept as separate
# rows too so a failure names WHICH half broke -- "the arena is unreachable" and
# "kernel memory is exposed" are opposite bugs and should not share a message.
check "arena is user-accessible"    "arena=20MiB u=yes"
check "kernel memory is not"        "u=yes k=no"
# THE FILESYSTEM'S SCRATCH BUFFERS ARE NOT IN THE BUMP HEAP. Six 4 KiB buffers,
# BMP_BUF among them -- the volume bitmap, resident between operations and
# written straight back to block 1. They used to be alloc()'d from the same heap
# an ARX program allocates from, where that program overrunning its own
# allocation lands on them and corrupts which blocks the filesystem believes are
# free. On the ramdisk that cost a test run; since virtio-blk it costs the disk.
#
# Asserted separately from the pinned boot line above for the same reason k= is:
# the pinned line changes whenever any field does, and this property must fail
# loudly on its own terms. fs_bufs_in_heap() answers by asking the heap for its
# bounds rather than trusting the declaration, so an edit that moves them back
# flips this to fsbuf=heap even if it updates every comment around it.
check "fs buffers are out of the heap" "fsbuf=static"
# THE RECORD BASE IS ON THE BOOT LINE, and that placement is the point of this
# row rather than an afterthought. `mem` is typed at the shell, and under OVMF
# serial input never reaches the shell -- so a field only `mem` prints leaves
# the UEFI carve with no assertion on it at all. This line prints on both boot
# paths, so deleting the carve reddens both. Kept as its own row as well as
# inside the pinned line above so a failure names the record rather than "the
# memory report changed".
check "the boot line carries the record base" "rec=0x02000000"

echo "=== the record header initialises ==="
# COLD, NOT WARM, and sequence 1 not 0. -kernel starts from zeroed RAM every
# time, so the region has no magic and no content: the one state a fresh QEMU
# boot can legitimately be in. `warm` here would mean the magic survived a
# machine that never rebooted, and `CLOBBERED` would mean something else is
# already writing into the region -- which is the failure the three-state
# machine exists to name.
check "a cold boot starts at boot sequence 1" "boot 1  state: cold"
# The state word alone would pass on a region that is not there: rec_base() of
# 0 with a state of "cold" reads as a working record and is a lie. Pinned
# together with the base so the pair has to agree.
check "the cold record is the region mem reports" "record region   : 0x02000000  len 2048 KiB  boot 1  state: cold"

echo "=== the event ring ==="
# TWO `rec` SUMMARIES, ONE EITHER SIDE OF THE MARK, and the pair is the point.
# Either line alone passes against a counter that is stuck: "events 0" is
# satisfied by a ring nothing ever writes to, and "events 1" by one that counts
# something other than events. Read together they say the count began at zero
# and exactly one event moved it, which is the property `rec tail`'s seq filter
# depends on -- an entry is printed only when its slot holds the sequence number
# the walk expects, so a counter that skips or repeats prints nothing at all.
#
# The slot count rides along on the same lines rather than in a row of its own:
# 7936 is what makes the ring end exactly at REC_ZERO_LEN, and a change to it
# that nobody meant should redden something.
check "the ring starts empty, and reports its geometry" "rec: boot 1  events 0  slots 7936"
check "a mark is recorded"     "rec: marked"
check "and reads back"         "arg=0x4d41524b"
# THE WHOLE LINE, not just the arg. kind and code are the two 32-bit fields, so
# they are the ones a misplaced store corrupts while the 64-bit arg beside them
# stays perfect. Measured: writing kind one byte high (`store32(e + 9, kind)`,
# the reader left on +8) leaves the row above GREEN and reddens this one, which
# is the whole reason it is not folded into the arg check.
#
# A SYMMETRIC change to RE_KIND is NOT caught and nothing here claims it is:
# writer and reader share the constant, so moving it moves both. What that
# would break is reading a ring written by an older kernel, which is what
# REC_VERSION exists for.
check "the entry's kind, code and arg all round-trip" "1 kind=1 code=0 arg=0x4d41524b"
check "one mark advances the count by exactly one" "rec: boot 1  events 1  slots 7936"

# --- SMBIOS chassis -> form factor (core/smbios.kr, core/machine.kr rung 3) ------------
#
# SEPARATE BOOTS, one per chassis type, because the table is a property of the
# machine QEMU builds and cannot be varied from inside a single session. Each
# blob is a minimal Type 3 structure supplied with -smbios file=, which is the
# only way to set a chassis type QEMU does not expose as a flag.
#
# Stock QEMU reports chassis 0x01 ("Other"), which is genuinely no answer, so
# without these rows the whole mapping would be untested on the default machine
# and rung 3 would look identical to not being implemented.
# --- fat image: the x86_64 half of the same file -----------------------------
# test-arm64.sh boots this exact artefact on arm64. Checked here by hash so the
# two gates cannot drift onto different files and both report success.
UEFI_CODE="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
# OVMF's own line for starting the ESP disk's boot option, whatever number the
# firmware gave it (Boot0001 on OVMF 2024.02, Boot0002 on 2025.11; the kexec
# rows say why). An ERE for grep -E; the description is the quoted name QEMU
# gives the q35 SATA disk a `-drive format=raw,file=fat:...` makes.
UEFI_BDS_DISK='BdsDxe: starting Boot[0-9A-F]{4} "UEFI QEMU HARDDISK '
# --- the syscall ABI exists in two files; they must agree ---------------------
#
# tools/krc_shim.kr is concatenated AFTER a program, so it cannot import
# KernRift's std/apexrift.kr -- an import must precede every declaration. The
# twelve numbers therefore live in both. Drift would be silent and would
# misroute every call (mutating SYS_CON_WRITE alone makes a program produce no
# output at all and still exit 0), so compare them rather than trust them.
# --- argv survives pointer validation ----------------------------------------
#
# A SEPARATE BOOT with a bundled program, because this is the one property the
# main session cannot show: svc_ptr_ok refuses any address outside the arena, so
# the strings a program receives must be arena memory. svc_set_cmdline and
# svc_set_progname copy them there for exactly that reason.
#
# Mutation-measured: hand the cmdline back as the kernel's own buffer and
# argv[0] still prints (progname is copied separately) while argv[1..3] come out
# EMPTY -- con_write refusing them one at a time. That silent-empty failure is
# what this row exists to catch.
# --- kexec on x86_64: leaving long mode and coming back ----------------------
#
# The handset has had kexec since 2026-09-06; this is the x86_64 half, and the
# hard part is not the copy. Long mode makes paging MANDATORY -- there is no
# equivalent of arm64's "clear SCTLR.M and carry on" -- and the incoming image's
# entry is 32-BIT protected-mode code that builds its own page tables. So the
# handoff must LEAVE long mode: far return to a 32-bit segment, CR0.PG off,
# EFER.LME off, CR4.PAE off, then jump.
#
# `kexec self go` re-enters THIS image and copies nothing, which isolates that
# transition from everything else. What proves it worked is not the banner --
# a machine reset prints the same one -- it is `boot=2 state=warm`: the crash
# record in DRAM survived, so the kernel was replaced in place rather than the
# machine being reset. QEMU runs with -no-reboot, so a triple fault exits
# instead of looping, and a wrong trampoline shows up as no second banner at all.
KXOUT="$(printf '\nkexec self go\npoweroff\n' | timeout 60 qemu-system-x86_64 -no-reboot \
    -display none -m 1024 -serial stdio -kernel "$DIR/apexrift.img" 2>&1)"
kxcheck() { # <description> <pattern>
    TOTAL_UNUSED=0
    if printf '%s' "$KXOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; fi
}
kxcheck "kexec: re-enters this image"    "kexec: re-entering self at 0x00400020"
kxcheck "kexec: the swap keeps the record" "boot=2 state=warm"
# AND THE HANDOFF LOG CROSSES IT. Six entries: the first kernel's ENTER, SERIAL,
# MEM, IDT and SHELL, then the KEXSELF it wrote immediately before jumping. This
# is the instrument that reports from between "control transferred" and "the
# console works" -- an interval in which nothing can print, so the only evidence
# a kernel that died there leaves is what it wrote to memory for the next one.
#
# THE COUNT IS ASSERTED, not merely its presence: a log that carried one entry
# would also print this line, and one entry means the milestones stopped being
# recorded. It is reported at BOOT rather than typed afterwards because serial
# input across the swap is a race -- driving `hlog` at the new shell loses
# characters, which is a property of the console and not of the log.
kxcheck "kexec: the handoff log crosses the swap" "[hlog] 6 entries carried over"
# AND THE FIXED ADDRESSES CAME THROUGH UNTOUCHED. Two canaries, one inside the
# span the trampoline, the framebuffer block and the log occupy and one above
# it, written at the first instruction of every boot and read at the first
# instruction of the next. Intact after a swap is the claim core/handoff.kr has
# been making in a comment since it was written -- that this region is above the
# page tables, below the heap, and past the image being overwritten -- and this
# is the first time anything checked it.
kxcheck "kexec: the fixed region survives untouched" "[memclaim] canaries intact"

# AND THE FILE PATH, WITH A KERNEL THAT IS VISIBLY NOT THIS ONE. The self
# re-entry proves the mode transition; it cannot prove the copy, because copying
# an image over itself is indistinguishable from copying nothing. So a second
# image is built with a different banner, bundled into /bin, and swapped to --
# and the banner afterwards is the ONLY thing that separates "the new kernel
# ran" from "the old one rebooted".
KX_D=$(mktemp -d /tmp/apex_kx_XXXX)
sed 's/Welcome to ApexRift  -  pure KernRift, zero Rust./Welcome to ApexRift  -  KEXEC TARGET IMAGE, second build/' \
    "$DIR/kernel.kr" > "$KX_D/k2.kr"
KX_FLAGS="--asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000"
# Compiled IN the repo root: imports are resolved relative to the source file,
# so a copy in /tmp cannot see core/ or arch/.
cp "$KX_D/k2.kr" "$DIR/kexec_target_tmp.kr"
$KRC $KX_FLAGS "$DIR/kexec_target_tmp.kr" -o "$KX_D/kern2.img" >/dev/null 2>&1
rm -f "$DIR/kexec_target_tmp.kr"
# THE BUILD STAMP, which is the ONLY thing separating the two kernels run.sh
# swaps between. The banner row below changes the SOURCE, so it proves a swap
# with two genuinely different kernels; run.sh cannot do that -- it builds both
# images from the same source and stamps them differently -- so the mechanism
# it actually relies on is tools/stamp-image.py patching the compiled binary.
# Unexercised, that fails in the direction that matters: an image reporting a
# build id which is not its own.
KX_STAMP="gate-stamp-d15ea5e"
if python3 "$DIR/tools/stamp-image.py" "$KX_D/kern2.img" "$KX_STAMP" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: stamp-image writes a build id into a compiled image"
else
    FAIL=$((FAIL+1)); echo "  FAIL: stamp-image writes a build id into a compiled image"
fi
cp "$DIR/apexrift.img" "$KX_D/kern1.img"
python3 "$DIR/tools/mkbundle.py" "$KX_D/kern1.img" kern2="$KX_D/kern2.img" >/dev/null 2>&1
# AND IT REFUSES THE AMBIGUOUS CASE. kern1 now carries kern2 in its bundle, so
# the placeholder appears twice and patching either one leaves the other lying.
# This is the row that would fail if the tool patched the first match and
# returned success -- the failure mode that produces a kernel whose reported
# build id belongs to a different image.
if python3 "$DIR/tools/stamp-image.py" "$KX_D/kern1.img" "second" >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "  FAIL: stamp-image refuses an image with two placeholders"
else
    PASS=$((PASS+1)); echo "  PASS: stamp-image refuses an image with two placeholders"
fi
KXOUT2="$(printf '\nkexec /bin/kern2 go\npoweroff\n' | timeout 60 qemu-system-x86_64 -no-reboot \
    -display none -m 1024 -serial stdio -kernel "$KX_D/kern1.img" 2>&1)"
TOTAL_KX=0
if printf '%s' "$KXOUT2" | grep -qF "KEXEC TARGET IMAGE, second build"; then
    PASS=$((PASS+1)); echo "  PASS: kexec: swaps to a DIFFERENT kernel off the filesystem"
else
    FAIL=$((FAIL+1)); echo "  FAIL: kexec: swaps to a DIFFERENT kernel off the filesystem"
fi
if printf '%s' "$KXOUT2" | grep -qF "kexec: multiboot header at +0, load 0x00400000"; then
    PASS=$((PASS+1)); echo "  PASS: kexec: reads the target's multiboot header"
else
    FAIL=$((FAIL+1)); echo "  FAIL: kexec: reads the target's multiboot header"
fi
# THE STAMP SURVIVES THE SWAP, read from the BOOT LINE of each kernel rather
# than by typing `ver` at them. That is not a convenience: input queued ahead of
# a kexec does not reliably reach the target -- the outgoing kernel's line
# editor has already taken it -- so a `ver` typed after the jump tested nothing
# and failed while the swap itself worked. The boot line needs no prompt.
#
# One session covers both halves: kern1 was never stamped and kern2 was.
if printf '%s' "$KXOUT2" | grep -qF "[build] unstamped"; then
    PASS=$((PASS+1)); echo "  PASS: an unstamped image says so rather than inventing a build id"
else
    FAIL=$((FAIL+1)); echo "  FAIL: an unstamped image says so rather than inventing a build id"
fi
if printf '%s' "$KXOUT2" | grep -qF "[build] $KX_STAMP"; then
    PASS=$((PASS+1)); echo "  PASS: the swapped-in kernel reports the build id it was stamped with"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the swapped-in kernel reports the build id it was stamped with"
fi
rm -rf "$KX_D"

# --- kstage on x86_64: boot the kernel on the disk, fall back when it hangs ---
#
# THREE KERNELS AND ONE DISK. A is the kernel QEMU boots and the loader; B is a
# healthy build stamped differently; H prints its build line and spins. Both are
# bundled into A's /bin. The disk is virtio because kstage refuses the ramdisk,
# and the machine has an i6300esb with the reset action, because the fallback
# for a hung staged kernel is the watchdog and nothing else.
#
# The jump latch is /staged.jump on that disk, not a word in RAM: OVMF does not
# reliably keep RAM across a reset, and a latch that vanishes turns a hung staged
# kernel into a boot loop. `-kernel` reloads A at every reset, which is the
# flashed image coming back.
#
# EACH STAGED BOOT IS LEFT ALONE LONGER THAN THE WATCHDOG. A staged kernel that
# forgot to stop the watchdog it inherited still reaches its shell and passes
# every other row; only the clock catches it, as an extra boot of A.
echo "=== kstage: a staged kernel, its watchdog, and the fallback ==="
KS_D=$(mktemp -d /tmp/apex_ks_XXXX)
cp "$DIR/kernel.kr" "$KS_D/h.kr"
python3 - "$KS_D/h.kr" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
o = '    puts("[build] ")\n    putsn(ar_build_stamp() + 8)\n'
assert s.count(o) == 1
s = s.replace(o, o + '    putsn("[hang] this staged kernel spins forever")\n    while 1 == 1 { }\n')
open(p, 'w').write(s)
PYEOF
cp "$KS_D/h.kr" "$DIR/kstage_hang_tmp.kr"
$KRC $KX_FLAGS "$DIR/kstage_hang_tmp.kr" -o "$KS_D/h.img" >/dev/null 2>&1
rm -f "$DIR/kstage_hang_tmp.kr"
cp "$DIR/apexrift.img" "$KS_D/a.img"
cp "$DIR/apexrift.img" "$KS_D/b.img"
python3 "$DIR/tools/stamp-image.py" "$KS_D/b.img" "kst-B" >/dev/null 2>&1
python3 "$DIR/tools/stamp-image.py" "$KS_D/h.img" "kst-HANG" >/dev/null 2>&1
python3 "$DIR/tools/stamp-image.py" "$KS_D/a.img" "kst-A" >/dev/null 2>&1
python3 "$DIR/tools/mkbundle.py" "$KS_D/a.img" kernb="$KS_D/b.img" kernh="$KS_D/h.img" >/dev/null 2>&1
qemu-img create -f raw "$KS_D/disk.raw" 64M >/dev/null 2>&1
ks_boot() {
    timeout "$1" qemu-system-x86_64 -m 1024 -display none -serial stdio \
        -device i6300esb -action watchdog=reset \
        -drive "if=virtio,format=raw,file=$KS_D/disk.raw" -kernel "$KS_D/a.img" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g'
}
ks_check() {
    if printf '%s' "$2" | grep -qF -- "$3"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1 (missing: $3)"
    fi
}
ks_count() {
    local n
    n=$(printf '%s' "$2" | grep -cF -- "$3")
    if [ "$n" = "$4" ]; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1 ($3 seen $n times, want $4)"
    fi
}

# THE SUCCESS CHAIN: stage B, arm, reboot into it, reboot into it again.
KSOUT1="$( (sleep 4; printf '\nkstage /bin/kernb\nkstage arm\n'; sleep 3; printf 'reboot\n'
            sleep 40; printf '\nkstage status\nreboot\n'; sleep 40
            printf '\nkstage status\npoweroff\n'; sleep 3) | ks_boot 110)"
ks_check "kstage: stages a kernel off the filesystem" "$KSOUT1" "  any earlier arm record was removed"
ks_check "kstage: arms the staged image" "$KSOUT1" "kstage: ARMED -- the next boot enters /staged.img"
ks_check "kstage: the armed boot enters it" "$KSOUT1" "[kstage] entering the staged kernel"
ks_check "kstage: arms the watchdog before the jump" "$KSOUT1" "[kstage] watchdog armed"
ks_check "kstage: the staged kernel knows what it is" "$KSOUT1" "[kstage] this is the staged kernel"
ks_check "kstage: and stops the watchdog it inherited" "$KSOUT1" "[kstage] watchdog inherited from the loader, stopped"
ks_check "kstage: a staged kernel that reaches its shell clears the latch" "$KSOUT1" "[kstage] the staged kernel reached its shell"
# Two reboots, two swaps: the latch must not stay set after a success, which is
# exactly the defect the handset shipped with (it alternated). And three boots of
# A in all -- a fourth is a watchdog nobody stopped, resetting a healthy kernel.
ks_count "kstage: every warm boot enters the staged kernel again" "$KSOUT1" "[build] kst-B" 2
ks_count "kstage: no healthy staged kernel is reset by the watchdog" "$KSOUT1" "[build] kst-A" 3

# THE FALLBACK: stage H, which hangs. The watchdog resets the machine, A comes
# back, recognises its own stamp beside the latch, and refuses a second attempt.
# A WARM REBOOT AFTER THE FALLBACK must not enter H again either: the latch, not
# the status line, is what stops a boot loop, and a kernel that cleared it on
# seeing its own stamp would print the right words once and loop forever.
KSOUT2="$( (sleep 4; printf '\nkstage /bin/kernh\nkstage arm\n'; sleep 3; printf 'reboot\n'
            sleep 60; printf '\nkstage status\n'; sleep 2; printf 'reboot\n'; sleep 15
            printf '\npoweroff\n'; sleep 3) | ks_boot 100)"
# AND A COLD BOOT. A new QEMU process is a power cycle: nothing in RAM survives
# it, and the latch must, because on UEFI a warm reset does not keep RAM either
# -- measured, which is why the latch is a file. This is the row a RAM latch fails.
KSOUT2B="$( (sleep 4; printf '\nkstage status\nkstage retry\nkstage status\npoweroff\n'; sleep 3) | ks_boot 30)"
ks_check "kstage: the hanging kernel was entered" "$KSOUT2" "[hang] this staged kernel spins forever"
ks_check "kstage: the watchdog brings back the kernel that jumped" "$KSOUT2" "[kstage] the staged image was entered and this kernel came back -- not trying again"
ks_check "kstage: which says it is the one that jumped" "$KSOUT2" "this is the kernel that jumped, so the staged one did not come back."
ks_count "kstage: and does not enter the hanging kernel again, across a warm reboot" "$KSOUT2" "[hang] this staged kernel spins forever" 1
ks_check "kstage: the latch outlives a power cycle" "$KSOUT2B" "[kstage] the staged image was entered and this kernel came back -- not trying again"
ks_count "kstage: so a cold boot does not enter the hanging kernel either" "$KSOUT2B" "[hang] this staged kernel spins forever" 0
ks_check "kstage: retry clears the latch by hand" "$KSOUT2B" "kstage: latch cleared"
ks_check "kstage: status agrees after a retry" "$KSOUT2B" "jump latch clear: an armed image would be entered at boot"

# A DIFFERENT IMAGE UNDER THE SAME NAME. Arm B, overwrite /staged.img with H:
# the arm record names bytes, not a filename, so the boot refuses.
#
# A FRESH DISK. The one above is still armed with H, and a new QEMU process is a
# cold boot: A would enter H before a single keystroke arrived -- which is the
# loader behaving correctly and this session testing nothing.
rm -f "$KS_D/disk.raw"
qemu-img create -f raw "$KS_D/disk.raw" 64M >/dev/null 2>&1
KSOUT3="$( (sleep 4; printf '\nkstage /bin/kernb\nkstage arm\ncat /bin/kernh > /staged.img\n'; sleep 3; printf 'reboot\n'
            sleep 12; printf '\nkstage /bin/nosuch\nwrite small.txt hello\nkstage small.txt\nkstage disarm\nkstage status\npoweroff\n'; sleep 3) | ks_boot 40)"
ks_check "kstage: an image that is not the one armed is refused at boot" "$KSOUT3" "[kstage] /staged.img is not the image that was armed -- refusing (E333)"
ks_count "kstage: and nothing is entered" "$KSOUT3" "[kstage] entering the staged kernel" 0
ks_check "kstage: a file that is not a kernel is not staged" "$KSOUT3" "not a multiboot kernel this loader can enter"
ks_check "kstage: disarm removes the record" "$KSOUT3" "kstage: disarmed -- this kernel boots and stays"
ks_check "kstage: and status says so" "$KSOUT3" "NOT armed"

# THE RAMDISK. Every command refuses, because nothing staged there survives.
KSOUT4="$(printf '\nkstage /bin/kernb\nkstage arm\npoweroff\n' | timeout 30 qemu-system-x86_64 -m 1024 -display none \
    -serial stdio -kernel "$KS_D/a.img" 2>/dev/null | tr -d '\r')"
ks_count "kstage: refuses a volume that does not survive a reset" "$KSOUT4" "the volume is the ramdisk; nothing staged survives a reset" 2

# THE SAME FALLBACK UNDER OVMF, where it failed twice before it worked. A RAM
# latch does not survive OVMF's reset (0xFFFFFFFF at -m 2048), so a hung staged
# kernel was re-entered after every watchdog reset. And the watchdog's BAR at
# 0x800C6000 was outside the UEFI identity map, sized from RAM, so arming it
# page-faulted before the IDT existed and the machine hung silently -- no jump,
# no reset. -m 2048 on purpose: it is the size at which RAM ends below the BARs.
# UEFI can only take /bin from three fixed ESP names, so H rides as kernel.img.
if [ -n "${APEX_SKIP_UEFI:-}" ] || [ ! -r "$UEFI_CODE" ]; then
    echo "  SKIP: kstage under OVMF (APEX_SKIP_UEFI set, or no OVMF)"
else
    mkdir -p "$KS_D/esp/EFI/BOOT"
    if $KRC --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/kernel.kr" \
            -o "$KS_D/esp/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 \
       && python3 "$DIR/tools/stamp-image.py" "$KS_D/esp/EFI/BOOT/BOOTX64.EFI" "kst-UA" >/dev/null 2>&1; then
        cp "$KS_D/h.img" "$KS_D/esp/EFI/BOOT/kernel.img"
        cp "${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}" "$KS_D/uvars.fd"
        rm -f "$KS_D/disk.raw"
        qemu-img create -f raw "$KS_D/disk.raw" 64M >/dev/null 2>&1
        KSOUT5="$( (sleep 25; printf '\nkstage /bin/kernel.img\nkstage arm\n'; sleep 4; printf 'reboot\n'
                    sleep 80; printf '\nkstage status\nreboot\n'; sleep 40; printf '\npoweroff\n'; sleep 3) \
            | timeout 170 qemu-system-x86_64 -M q35 -m 2048 -display none -vga none -serial stdio \
                -device i6300esb -action watchdog=reset \
                -drive "if=virtio,format=raw,file=$KS_D/disk.raw" \
                -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE" \
                -drive "if=pflash,format=raw,unit=1,file=$KS_D/uvars.fd" \
                -drive "format=raw,file=fat:rw:$KS_D/esp" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
        ks_check "kstage/uefi: arms the watchdog on a 2 GiB machine" "$KSOUT5" "[kstage] watchdog armed"
        ks_check "kstage/uefi: enters the staged kernel" "$KSOUT5" "[hang] this staged kernel spins forever"
        ks_check "kstage/uefi: the watchdog brings back the UEFI kernel, which stays" "$KSOUT5" "[kstage] the staged image was entered and this kernel came back -- not trying again"
        ks_count "kstage/uefi: and the hanging kernel is entered once across two resets" "$KSOUT5" "[hang] this staged kernel spins forever" 1
    else
        FAIL=$((FAIL+1)); echo "  FAIL: kstage/uefi: could not build and stamp BOOTX64.EFI"
    fi
fi
rm -rf "$KS_D"

# --- quoting in the shell (core/shquote.kr) ----------------------------------------
#
# ONE RULE SET FOR BOTH SHELLS, and begonia's can only be run on the handset -- so
# the rules are unit-tested here through `shqtest`, the same command the phone
# has, and the x86_64 shell's wiring end to end. The rows that matter most are
# the regression the first quote support shipped with: an apostrophe inside a
# word (`don't`) opened a "quote" that never closed and every `>` after it was
# silently ignored -- the line printed its own redirect and created nothing.
echo "=== shell quoting ==="
SQOUT="$(printf '\nshqtest\ntstest\nrrtest\nwrite qa.txt "hello world"\ncat qa.txt\necho "x > y"\necho "x > y" > qg.txt\ncat qg.txt\necho don'"'"'t > qm.txt\ncat qm.txt\necho "abc > qn.txt\nls\nwrite qk.txt x "y"\ncat qk.txt\npoweroff\n' \
    | timeout 60 qemu-system-x86_64 -no-reboot -m 512 -nic none -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
sqcheck() {
    if printf '%s' "$SQOUT" | grep -qxF -- "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1 (no line: $2)"
    fi
}
sqcheck "the quoting rules' self-test passes" "SHQTEST OK"
# Drag-to-scroll (core/touchscroll.kr) is the handset's, and no finger touches a
# QEMU guest, so its arithmetic is checked here through the command both have.
sqcheck "the drag-to-scroll arithmetic self-test passes" "TSTEST OK"
# 802.11 receive reordering (core/rxreorder.kr) runs on the handset's radio, and
# the rules it implements are sequence-number arithmetic QEMU can check. The
# count is pinned so a scenario that silently stops running reads as a failure.
sqcheck "the 802.11 receive-reordering self-test passes" "RRTEST OK"
sqcheck "... all 207 of its cases" "rrtest: 207 passed, 0 failed"
sqcheck "write stores a quoted string without its quotes" "hello world"
sqcheck "echo prints one the same way" "x > y"
sqcheck "a quoted > does not redirect, an unquoted one does" "[6 bytes -> qg.txt]"
sqcheck "an apostrophe inside a word leaves the redirect working" "[6 bytes -> qm.txt]"
sqcheck "... and what it redirected is the word" "don't"
sqcheck "a quoted string that never closes refuses the line" "shell: a quoted string that never closes (E335)"
sqcheck "only the quoted part of the text loses its quotes" "x y"
# An `ls` line, not the echoed command, which contains the name too.
if printf '%s' "$SQOUT" | grep -qE $'^[0-9]+\tqn\\.txt$'; then
    FAIL=$((FAIL+1)); echo "  FAIL: the refused line still created its redirect target"
else
    PASS=$((PASS+1)); echo "  PASS: and the refused line created nothing"
fi

# --- NIC bring-up (net/e1000.kr) --------------------------------------------------
#
# Stock QEMU already has an 8086:100e at 00:03.0, so the default session covers
# the ordinary case. The SECOND boot below is the one that matters: it sets an
# explicit MAC, so a driver returning a plausible constant instead of reading
# the card fails it while passing everything else.
# The boot line, emitted BEFORE the console moves to the framebuffer. That
# ordering is what makes the UEFI row below possible at all.
check "nic: reports at boot"         "[nic] e1000 at 0xfeb80000 mac=52:54:00:12:34:56 link=up"
check "link: finds the e1000"        "device       : 8086:100e e1000 at 00:03.0"
check "link: reports the register block" "registers    : 0xfeb80000"
check "link: reads the MAC from the card" "mac          : 52:54:00:12:34:56  (RAL/RAH)"
check "link: reports link state"     "link         : up"
# Says what it is NOT. A MAC and a link with no such line reads as connectivity.
check "link: does not claim a stack" "ethernet + ARP + IPv4 + ICMP echo -- no UDP, no TCP, no DHCP"
# --- a frame actually leaves the card ------------------------------------------
#
# THE CAPTURE IS THE PROOF, not the shell output. "DD set" means only that the
# card consumed the descriptor; a misprogrammed ring can report completion with
# nothing on the wire. QEMU's filter-dump writes every frame that crosses the
# netdev, so this reads the pcap and checks the bytes -- source MAC, ethertype
# and payload -- rather than believing the driver's own account of itself.
#
# EtherType 0x88B5 is IEEE 802's local experimental range: nothing else on the
# link generates it, so a match cannot be someone else's traffic.
# (powered_off() moved up next to the other generic helpers, before "=== assertions ===")

echo "=== transmit ==="
TXPCAP="$DIR/build-net/tx.pcap"
mkdir -p "$DIR/build-net"; rm -f "$TXPCAP"
TXOUT="$(printf '\nnetsend\nlink\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 -device e1000,netdev=n0 \
    -object "filter-dump,id=f0,netdev=n0,file=$TXPCAP" -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$TXOUT" | grep -qF "[nic] tx ring up"; then
    PASS=$((PASS+1)); echo "  PASS: tx ring initialises"
else
    FAIL=$((FAIL+1)); echo "  FAIL: tx ring did not initialise"
fi
if printf '%s' "$TXOUT" | grep -qF "frame accepted by the card (DD set)"; then
    PASS=$((PASS+1)); echo "  PASS: the card completes the descriptor"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the card never set DD"
fi
TXV="$(python3 - "$TXPCAP" <<'PYEOF'
import struct, sys
try:
    d = open(sys.argv[1], 'rb').read()
except Exception:
    print("NOPCAP"); raise SystemExit
if len(d) < 24: print("EMPTY"); raise SystemExit
off, found = 24, 0
while off + 16 <= len(d):
    _, _, incl, _ = struct.unpack_from('<IIII', d, off)
    off += 16
    pkt = d[off:off+incl]; off += incl
    if len(pkt) < 31: continue
    et, = struct.unpack_from('>H', pkt, 12)
    src = ':'.join(f'{b:02x}' for b in pkt[6:12])
    if et == 0x88B5 and pkt[14:31] == b'APEXRIFT-TX-PROBE' and src == '52:54:00:12:34:56' \
       and pkt[0:6] == b'\xff'*6:
        found += 1
print("OK" if found == 1 else f"BAD:{found}")
PYEOF
)"
if [ "$TXV" = "OK" ]; then
    PASS=$((PASS+1)); echo "  PASS: exactly one probe frame reached the wire, bytes intact"
else
    FAIL=$((FAIL+1)); echo "  FAIL: probe frame not found in the capture ($TXV)"
fi

# --- a frame actually ARRIVES ---------------------------------------------------
#
# THE ONLY THING IN THIS DRIVER THAT CANNOT BE FAKED BY THE DRIVER. Transmit is
# proved by a capture; receive is proved by ARP, because QEMU's user-mode stack
# ANSWERS a request. The gateway's hardware address, 52:55:0a:00:02:02, is
# generated by slirp and appears nowhere in the ApexRift image -- so printing it
# is evidence the bytes came off the card, not out of a constant.
#
# THE NEGATIVE ROW MATTERS AS MUCH: 10.0.2.99 is inside the slirp subnet and
# nothing answers for it. An `arp` that reported success there would be reporting
# its own request back to itself.
echo "=== receive ==="
RXPCAP="$DIR/build-net/rx.pcap"
rm -f "$RXPCAP"
RXOUT="$(printf '\narp\narp 10.0.2.99\narp 10.0.2\narp 300.1.1.1\nlink\npoweroff\n' \
    | timeout 120 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 -device e1000,netdev=n0 \
    -object "filter-dump,id=f0,netdev=n0,file=$RXPCAP" -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rxcheck() {
    if printf '%s' "$RXOUT" | grep -qF "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1"
        printf '%s' "$RXOUT" | grep -iE 'arp|rx ring' | sed 's/^/        /' | head -8
    fi
}
rxcheck "rx ring initialises"            "[nic] rx ring up"
rxcheck "the request is asked out loud"  "arp: who has 10.0.2.2? tell 10.0.2.15"
# 64, not 68: RCTL.SECRC tells the card to strip the FCS, so the length it
# reports is the frame slirp sent and not that frame plus a checksum.
rxcheck "the gateway answers, and the MAC is the card's" \
                    "arp: 10.0.2.2 is at 52:55:0a:00:02:02 (64 bytes)"
# TWO, and the second one is the interesting one. The first `arp` retransmits at
# 0.5 s while QEMU's one-second receive gate is still shut, so slirp answers
# twice and BOTH replies are flushed together when the gate opens. The resolver
# takes the first and returns; the spare stays in the ring until the next
# command polls, which is `arp 10.0.2.99` -- and that stale reply from 10.0.2.2
# is exactly what the sender-address check in arp_consume exists to reject.
# MEASURED: without that check, 10.0.2.99 "resolves" to the gateway's MAC.
rxcheck "both frames are counted"        "rx ring      : ready, 2 frame(s) received"
rxcheck "silence is reported as silence" "arp: no reply after 3000 ms (E188)"
rxcheck "a short address is refused"     "arp: not a dotted-quad address (E187)"
# THE REFUSAL MUST ALSO MEAN NOTHING WAS SENT. Measured: without the parts!=3
# check, "10.0.2" parses to 0.10.0.2 and goes out on the wire, while the
# out-of-range row above still prints the same refusal for 300.1.1.1 -- one
# string covering two rules covers neither.
if printf '%s' "$RXOUT" | grep -qF "arp: who has 0.10.0.2"; then
    FAIL=$((FAIL+1)); echo "  FAIL: a three-octet address was shifted and sent as 0.10.0.2"
else
    PASS=$((PASS+1)); echo "  PASS: a refused address never reaches the wire"
fi
if printf '%s' "$RXOUT" | grep -qF "arp: who has 10.0.2.99"; then
    PASS=$((PASS+1)); echo "  PASS: an unanswered address is still asked"
else
    FAIL=$((FAIL+1)); echo "  FAIL: 10.0.2.99 was never put on the wire"
fi
# 300.1.1.1 must be refused BEFORE anything is sent: an octet that overflows is
# a typo, and asking about whatever it wrapped to is worse than refusing.
if printf '%s' "$RXOUT" | grep -qF "arp: who has 44.1.1.1"; then
    FAIL=$((FAIL+1)); echo "  FAIL: 300.1.1.1 wrapped to 44.1.1.1 and was sent"
else
    PASS=$((PASS+1)); echo "  PASS: an out-of-range octet is refused, not wrapped"
fi
RXV="$(python3 - "$RXPCAP" <<'PYEOF'
import struct, sys
try:
    d = open(sys.argv[1], 'rb').read()
except Exception:
    print("NOPCAP"); raise SystemExit
req = rep = 0
off = 24
while off + 16 <= len(d):
    _, _, incl, _ = struct.unpack_from('<IIII', d, off)
    off += 16
    p = d[off:off+incl]; off += incl
    if len(p) < 42: continue
    if struct.unpack_from('>H', p, 12)[0] != 0x0806: continue
    a = p[14:42]
    htype, ptype = struct.unpack_from('>HH', a, 0)
    hlen, plen, op = a[4], a[5], struct.unpack_from('>H', a, 6)[0]
    sha = ':'.join(f'{b:02x}' for b in a[8:14])
    spa = '.'.join(str(b) for b in a[14:18])
    tpa = '.'.join(str(b) for b in a[24:28])
    if (htype, ptype, hlen, plen) != (1, 0x0800, 6, 4): continue
    # Our request: broadcast, our MAC, our address, and the target unknown.
    if op == 1 and p[0:6] == b'\xff'*6 and sha == '52:54:00:12:34:56' \
       and spa == '10.0.2.15' and a[18:24] == b'\x00'*6 and tpa in ('10.0.2.2', '10.0.2.99'):
        req += 1
    if op == 2 and spa == '10.0.2.2':
        rep += 1
print("OK" if req >= 2 and rep >= 1 else f"BAD:req={req},rep={rep}")
PYEOF
)"
if [ "$RXV" = "OK" ]; then
    PASS=$((PASS+1)); echo "  PASS: well-formed requests on the wire and a reply behind them"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the ARP exchange is not in the capture ($RXV)"
fi

# --- the ring wraps ------------------------------------------------------------
#
# SIXTY-FOUR DESCRIPTORS, EIGHTY FRAMES. One exchange proves a frame can
# arrive; it cannot prove the ring keeps working, because a driver that never
# returns a descriptor still has sixty-three spare. MEASURED: with the RDT bump
# in e1k_recv deleted, the single-frame session above passes unchanged -- this
# is the row that notices. The count tracks E1K_RXDESCS: when the ring grew
# from 16 to 64 (the cold-start truncation fix, net/e1000.kr), twenty frames
# stopped wrapping it and this row would have gone green while testing nothing.
powered_off "receive session" "$RXOUT"
echo "=== the receive ring wraps ==="
# FED BY A DIRECT PIPELINE, not through a variable. MEASURED: building the
# script with `$(...)` cost this section 120 seconds -- command substitution
# STRIPS TRAILING NEWLINES, so `poweroff` arrived without a line terminator, the
# shell never saw a complete line, and the session ran until `timeout` killed it.
# Every assertion still passed, because the guest had already done the work and
# printed it: a green row and a hung machine look identical from here, and the
# only symptom was wall-clock time nobody was measuring.
WRAPOUT="$({ printf '\n'; for i in $(seq 80); do printf 'arp\n'; done; printf 'link\npoweroff\n'; } | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 -device e1000,netdev=n0 \
    -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
n_ok="$(printf '%s' "$WRAPOUT" | grep -cF "is at 52:55:0a:00:02:02")"
if [ "$n_ok" = 80 ]; then
    PASS=$((PASS+1)); echo "  PASS: 80 consecutive resolutions across a 64-entry ring"
else
    FAIL=$((FAIL+1)); echo "  FAIL: only $n_ok/80 resolutions answered"
fi
# rx == tx, NOT rx == the command count, and the change is not a loosening --
# it is the difference between asserting a number and asserting an invariant.
#
# WHY THE COMMAND COUNT WAS THE WRONG NUMBER. Every ARP request draws exactly
# one reply, so the frames received must equal the frames sent. That is not the
# command count: QEMU 8.2.2 refuses inbound frames for a full second after the
# driver enables the receiver (set_rx_control arms flush_queue_timer for
# 1000 ms of virtual time and e1000_can_receive is false until it fires -- see
# the note in net/arp.kr), so the first resolve of a boot retransmits and the
# wire carries one or two more exchanges than commands (measured: 21 or 22 for
# 20, back when the loop was 20). The row passed only because the surplus reply
# was normally still undrained when `link` read the counter, and it went red
# the times it was not. It was measuring a race, and reporting it as a frame
# count.
#
# WHAT rx == tx STILL CATCHES, which is the whole reason the row exists: a
# descriptor whose DD is never cleared hands the same frame back when the ring
# comes round, so the driver counts a receive the wire never carried and rx
# exceeds tx. A dropped or missed frame gives rx < tx. Both are caught exactly,
# and neither depends on how many times the host made us retransmit.
#
# The counts are now stable because arp_resolve drains the ring before asking:
# measured rx == tx on five consecutive runs (21 == 21, when the loop was 20),
# where before the drain the backlog sat at one frame and occasionally moved.
wrap_tx="$(printf '%s' "$WRAPOUT" | grep -oE 'ready, [0-9]+ frame\(s\) sent' | grep -oE '[0-9]+')"
wrap_rx="$(printf '%s' "$WRAPOUT" | grep -oE 'ready, [0-9]+ frame\(s\) received' | grep -oE '[0-9]+')"
# BOTH must have parsed, or the comparison is vacuous: with either empty, `=`
# compares two empty strings and passes.
if [ -z "$wrap_tx" ] || [ -z "$wrap_rx" ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: could not read the tx/rx counters from the wrap session"
elif [ "$wrap_rx" = "$wrap_tx" ]; then
    PASS=$((PASS+1)); echo "  PASS: every frame sent drew exactly one received ($wrap_rx of $wrap_tx), no descriptor re-read"
elif [ "$wrap_rx" -gt "$wrap_tx" ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: rx $wrap_rx > tx $wrap_tx -- a descriptor was read twice"
else
    FAIL=$((FAIL+1)); echo "  FAIL: rx $wrap_rx < tx $wrap_tx -- $((wrap_tx - wrap_rx)) reply/replies never reached the driver"
fi

# --- IP and ICMP ---------------------------------------------------------------
#
# The checksums are verified by an INDEPENDENT parser, not by whether slirp
# answered. A wrong checksum is dropped silently by the receiver and looks
# identical to a peer that is not there, so "we got a reply" is necessary and
# not sufficient -- the gate reads the bytes and folds the sum itself.
echo "=== ip + icmp ==="
PINGPCAP="$DIR/build-net/ping.pcap"
mkdir -p "$DIR/build-net"; rm -f "$PINGPCAP"
PINGOUT="$(printf '\nping 10.0.2.2 3\nping 10.0.2.99 1\nping 192.0.2.1 1\narp cache\nlink\npoweroff\n' \
    | timeout 120 qemu-system-x86_64 -m 1024 -display none -serial stdio \
      -netdev user,id=n0 -device e1000,netdev=n0 \
      -object "filter-dump,id=f0,netdev=n0,file=$PINGPCAP" -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
pingcheck() {
    if printf '%s' "$PINGOUT" | grep -qF "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1"
        printf '%s' "$PINGOUT" | grep -iE 'ping|bytes from|loss|10\.0\.2' | sed 's/^/        /' | head -8
    fi
}
pingcheck "the gateway answers an echo"   "bytes from 10.0.2.2"
pingcheck "three round trips, no loss"    "3 sent, 3 received, 0% loss"
# NEGATIVE, and it carries the same weight as the positive: an address nobody
# answers for must report loss, not a round trip. A ping that always succeeds is
# reporting its own request back to itself.
pingcheck "an unanswered address is 100% loss" "1 sent, 0 received, 100% loss"
# E191, not E192, and the difference is the whole point of having codes. Nothing
# answers ARP for 10.0.2.99, so ip_send cannot fill in a destination MAC and no
# ICMP is ever built -- the failure is "no route", not "no echo reply". Reporting
# 192 here would send a reader looking at ICMP for a problem in ARP.
pingcheck "unreachable is reported as no-route, not as a lost echo" "no reply from 10.0.2.99 (E191)"
pingcheck "the cache learned the gateway" "10.0.2.2  52:55:0a:00:02:02"
pingcheck "link reports the ip counters"  "0 ip dropped, 0 unknown ethertype"
PINGV="$(python3 - "$PINGPCAP" <<'PYEOF'
import struct, sys
def fold(b):
    s = 0
    for i in range(0, len(b) - 1, 2): s += (b[i] << 8) | b[i+1]
    if len(b) % 2: s += b[-1] << 8
    while s >> 16: s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF
try: d = open(sys.argv[1], 'rb').read()
except Exception: print("NOPCAP"); raise SystemExit
req = rep = badck = 0
seqs = []
offlink = []
off = 24
while off + 16 <= len(d):
    _, _, incl, _ = struct.unpack_from('<IIII', d, off); off += 16
    p = d[off:off+incl]; off += incl
    if len(p) < 34 or struct.unpack_from('>H', p, 12)[0] != 0x0800: continue
    h = p[14:34]
    ihl = (h[0] & 0x0F) * 4
    tot = struct.unpack_from('>H', h, 2)[0]
    if h[9] != 1: continue
    if fold(p[14:14+ihl]) != 0: badck += 1; continue
    m = p[14+ihl:14+tot]
    if len(m) < 8 or fold(m) != 0: badck += 1; continue
    src = '.'.join(str(b) for b in h[12:16])
    dst = '.'.join(str(b) for b in h[16:20])
    ident, seq = struct.unpack_from('>HH', m, 4)
    if m[0] == 8 and src == '10.0.2.15' and ident == 0x4152 and m[8:16] == b'abcdefgh':
        req += 1; seqs.append(seq)
    if m[0] == 0 and src == '10.0.2.2' and ident == 0x4152:
        rep += 1
    if dst == '192.0.2.1':
        offlink.append((dst, ':'.join(f'{b:02x}' for b in p[0:6])))
# FOUR requests from five pings. The one for 10.0.2.99 never becomes a datagram:
# it is on-link, nothing answers ARP for it, and ip_send refuses when it cannot
# supply a next-hop MAC -- a stack that emitted a packet there would be sending
# it to a broadcast or a zeroed address. The one for 192.0.2.1 DOES go out,
# because an off-link address does not need its own ARP entry, only the
# gateway's. That asymmetry is the routing decision, visible on the wire.
#
# Sequence 4 is missing from `seqs` for the same reason: it was allocated to the
# 10.0.2.99 attempt and never transmitted. Gaps are fine; repeats are not.
# THE OFF-LINK ROW. 192.0.2.1 (TEST-NET-1) is outside our /24 and answers
# nothing, so no reply is expected -- but the REQUEST must still leave with the
# far address in the IP header and the GATEWAY's address on the frame. Getting
# that backwards produces a packet that is correct on paper and undeliverable,
# and no reply-based assertion can tell the difference from an unreachable host.
gw = [f for f in offlink if f[1] == '52:55:0a:00:02:02']
ok = (req == 4 and rep == 3 and badck == 0 and seqs == sorted(set(seqs))
      and len(offlink) >= 1 and len(gw) == len(offlink))
print("OK" if ok else f"BAD:req={req},rep={rep},badck={badck},seqs={seqs},offlink={offlink}")
PYEOF
)"
if [ "$PINGV" = OK ]; then
    PASS=$((PASS+1)); echo "  PASS: checksums fold to zero, sequences distinct, off-link goes via the gateway"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the echo exchange is wrong on the wire ($PINGV)"
fi

# --- the rejection paths, which no peer can reach -------------------------------
#
# A live peer only ever sends CORRECT packets, so every validation in ip_handle
# and icmp_handle is unreachable from any test above. MEASURED: with the inbound
# IP checksum check deleted, the whole network gate passes unchanged. nettest
# synthesises frames and feeds them to net_dispatch -- the same entry point
# net_poll uses after e1k_recv, so only the DMA is skipped.
powered_off "ring-wrap session" "$WRAPOUT"
echo "=== synthesised frames: the paths a peer cannot exercise ==="
NTPCAP="$DIR/build-net/nettest.pcap"; rm -f "$NTPCAP"
NTOUT="$(printf '\nnettest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 -device e1000,netdev=n0 \
    -object "filter-dump,id=f0,netdev=n0,file=$NTPCAP" \
    -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$NTOUT" | grep -qF "NETTEST OK"; then
    PASS=$((PASS+1)); echo "  PASS: every synthesised frame is classified correctly"
else
    FAIL=$((FAIL+1)); echo "  FAIL: nettest reported a failure"
    printf '%s' "$NTOUT" | grep -iE 'nettest' | sed 's/^/        /' | head -12
fi
# The count is asserted so a nettest that silently stops running cases cannot
# pass by reporting "0 passed, 0".
if printf '%s' "$NTOUT" | grep -qF "nettest: 25 passed, 0"; then
    PASS=$((PASS+1)); echo "  PASS: all 25 cases ran"
else
    FAIL=$((FAIL+1)); echo "  FAIL: wrong number of nettest cases ran"
    printf '%s' "$NTOUT" | grep -iE 'nettest' | sed 's/^/        /' | head -4
fi
# === console scrollback ======================================================
#
# The grid console is the GRAPHICAL one, so a headless serial boot never calls
# term_scroll_grid and the gate cannot reach any of this by running the shell.
# Every bound in the ring -- the wrap, the clamp, the restore -- is unreachable
# from a live test, which is the same case nettest makes for synthesised frames.
# scrolltest drives the real grid through the real entry points and reads back
# the real buffers; only the display is skipped.
#
# MUTATION-CHECKED, all four caught: not retaining the departing row, dropping
# the clamp, never saving the live page, and a one-line off-by-one in the
# composed page.
echo "=== console scrollback: the ring, the clamp and the restore ==="
SCOUT="$(printf '\nscrolltest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$SCOUT" | grep -qF "SCROLLTEST OK"; then
    PASS=$((PASS+1)); echo "  PASS: scrollback retains, clamps, wraps and restores"
else
    FAIL=$((FAIL+1)); echo "  FAIL: scrolltest reported a failure"
    printf '%s' "$SCOUT" | grep -iE 'scrolltest' | sed 's/^/        /' | head -12
fi
if printf '%s' "$SCOUT" | grep -qF "scrolltest: 12 passed, 0"; then
    PASS=$((PASS+1)); echo "  PASS: all 12 scrolltest cases ran"
else
    FAIL=$((FAIL+1)); echo "  FAIL: wrong number of scrolltest cases ran"
    printf '%s' "$SCOUT" | grep -iE 'scrolltest' | sed 's/^/        /' | head -4
fi

# === DHCP: the option walker, and the broadcast paths it uncovered ===========
#
# A live DHCP server only ever sends well-formed messages, so every bound in the
# option walker is unreachable from a real exchange -- and the walker parses a
# buffer written by SOMEONE ELSE'S server, which is exactly the input that must
# not be trusted. MEASURED: with the `(i + 2 + l) > n` bound deleted, an exchange
# against a real router still succeeds and reports the right address.
#
# It also covers two IP-layer defects that nothing else in this gate can reach,
# because ARP has its own ethertype and ICMP and TCP are unicast: ip_handle
# dropped every datagram not addressed to our own address, so IP broadcast did
# not work at all on receive; and udp_handle verified the checksum against
# net_ip() rather than the datagram's own destination, so a broadcast datagram
# failed verification and was counted as corrupt. Both are mutation-checked --
# and so is the opposite mistake, a fix so permissive it accepts every address.
echo "=== DHCP: a malformed option block, and broadcast in both directions ==="
DHOUT="$(printf '\ndhcptest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 -device e1000,netdev=n0 \
    -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$DHOUT" | grep -qF "DHCPTEST OK"; then
    PASS=$((PASS+1)); echo "  PASS: the option walker and the broadcast paths hold"
else
    FAIL=$((FAIL+1)); echo "  FAIL: dhcptest reported a failure"
    printf '%s' "$DHOUT" | grep -iE 'dhcptest' | sed 's/^/        /' | head -12
fi
# The count is asserted for the reason nettest's is: a test that silently stops
# running cases would otherwise pass by reporting "0 passed, 0".
if printf '%s' "$DHOUT" | grep -qF "dhcptest: 36 passed, 0"; then
    PASS=$((PASS+1)); echo "  PASS: all 36 dhcptest cases ran"
else
    FAIL=$((FAIL+1)); echo "  FAIL: wrong number of dhcptest cases ran"
    printf '%s' "$DHOUT" | grep -iE 'dhcptest' | sed 's/^/        /' | head -4
fi

# WHAT THE RESPONDER PUT ON THE WIRE, not what it counted. An echo reply must
# carry the REQUEST's identifier, sequence and payload back unchanged -- the
# sender matches on all three, so regenerating any of them turns a reply into a
# non-answer. nettest's own counters cannot see this: it counts replies sent,
# and a reply with the wrong sequence is still a reply sent.
NTV="$(python3 - "$NTPCAP" <<'PYEOF'
import struct, sys
def fold(b):
    s = 0
    for i in range(0, len(b) - 1, 2): s += (b[i] << 8) | b[i+1]
    if len(b) % 2: s += b[-1] << 8
    while s >> 16: s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF
try: d = open(sys.argv[1], 'rb').read()
except Exception: print("NOPCAP"); raise SystemExit
seen = []
off = 24
while off + 16 <= len(d):
    _, _, incl, _ = struct.unpack_from('<IIII', d, off); off += 16
    p = d[off:off+incl]; off += incl
    if len(p) < 34 or struct.unpack_from('>H', p, 12)[0] != 0x0800: continue
    h = p[14:34]
    ihl = (h[0] & 0x0F) * 4
    tot = struct.unpack_from('>H', h, 2)[0]
    if h[9] != 1: continue
    if fold(p[14:14+ihl]) != 0: print("BAD:ipck"); raise SystemExit
    m = p[14+ihl:14+tot]
    if len(m) < 8 or fold(m) != 0: print("BAD:icmpck"); raise SystemExit
    if m[0] != 0: continue
    ident, seq = struct.unpack_from('>HH', m, 4)
    seen.append((ident, seq, len(m) - 8, m[8:16]))
# Three answered requests: 32-byte, empty, and odd 33-byte payloads.
want_seqs = [7, 8, 9]
ok = ([s for _, s, _, _ in seen] == want_seqs
      and all(i == 0x1111 for i, _, _, _ in seen)
      and [n for _, _, n, _ in seen] == [32, 0, 33]
      and seen[0][3] == b'ABCDEFGH')
print("OK" if ok else f"BAD:{seen}")
PYEOF
)"
if [ "$NTV" = OK ]; then
    PASS=$((PASS+1)); echo "  PASS: each reply echoes the request's id, sequence and payload back"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the responder altered what it echoed ($NTV)"
fi
# AND THE MTU ON THE WIRE: nettest's 1500-byte UDP datagram is in the capture,
# whole, and the 1501-byte one it was refused is not.
NTMTU="$(python3 - "$NTPCAP" <<'PYEOF'
import struct, sys
try: d = open(sys.argv[1], 'rb').read()
except Exception: print("NOPCAP"); raise SystemExit
tots = []
off = 24
while off + 16 <= len(d):
    _, _, incl, _ = struct.unpack_from('<IIII', d, off); off += 16
    p = d[off:off+incl]; off += incl
    if len(p) < 34 or struct.unpack_from('>H', p, 12)[0] != 0x0800 or p[23] != 17: continue
    tots.append((struct.unpack_from('>H', p, 16)[0], len(p)))
ok = (1500, 1514) in tots and not any(t > 1500 for t, _ in tots)
print("OK" if ok else f"BAD:{tots}")
PYEOF
)"
if [ "$NTMTU" = OK ]; then
    PASS=$((PASS+1)); echo "  PASS: a 1500-byte datagram reaches the wire whole, and nothing larger does"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the MTU on the wire ($NTMTU)"
fi

# --- two machines, and QEMU's stack is not one of them --------------------------
#
# EVERY TEST ABOVE PROVES ONLY THAT APEXRIFT CAN ASK. The responder paths --
# answering an ARP request, answering an echo -- are unreachable on a slirp link,
# because nothing there ever asks us anything. So this runs a SECOND ApexRift on
# a socket netdev and has the first one ping it. Neither side is QEMU's protocol
# implementation; the only thing in the middle is a socket carrying ethernet
# frames.
#
# It also tests something no single-machine run can: that ApexRift answers while
# sitting at an idle prompt. Until net_idle_poll existed it answered only during
# the milliseconds it spent inside `arp` or `ping`, and was otherwise, from the
# link's point of view, a machine that is not there.
powered_off "nettest session" "$NTOUT"
powered_off "ip+icmp session" "$PINGOUT"
echo "=== two ApexRift machines on one link ==="
PEERPORT=18099
PEEROUT="$DIR/build-net/peer_b.out"
PEERPCAP="$DIR/build-net/peer.pcap"
rm -f "$PEEROUT" "$PEERPCAP"
( printf '\nipaddr 10.0.2.50\n'; sleep 12; printf 'ipaddr\nlink\npoweroff\n' ) \
    | timeout 45 qemu-system-x86_64 -m 512 -display none -serial stdio \
      -netdev socket,id=n0,listen=127.0.0.1:$PEERPORT \
      -device e1000,netdev=n0,mac=52:54:00:00:00:50 -kernel "$IMG" > "$PEEROUT" 2>/dev/null &
PEERPID=$!
# Wait for the listener rather than sleeping a guess: if A connects first, its
# QEMU exits immediately and the whole section fails for a reason that has
# nothing to do with the stack.
for _ in $(seq 40); do
    if grep -q "rx ring up" "$PEEROUT" 2>/dev/null; then break; fi
    sleep 0.25
done
AOUT="$( ( printf '\nipaddr 10.0.2.60\n'; sleep 1; printf 'ping 10.0.2.50 3\narp cache\npoweroff\n' ) \
    | timeout 45 qemu-system-x86_64 -m 512 -display none -serial stdio \
      -netdev socket,id=n0,connect=127.0.0.1:$PEERPORT \
      -device e1000,netdev=n0,mac=52:54:00:00:00:60 \
      -object "filter-dump,id=f0,netdev=n0,file=$PEERPCAP" -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
wait $PEERPID 2>/dev/null
BOUT="$(tr -d '\r' < "$PEEROUT" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$AOUT" | grep -qF "3 sent, 3 received, 0% loss"; then
    PASS=$((PASS+1)); echo "  PASS: one ApexRift pings another, no loss"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the peer ping did not complete"
    printf '%s' "$AOUT" | grep -iE 'ping|loss|bytes' | sed 's/^/        A: /' | head -6
fi
if printf '%s' "$AOUT" | grep -qF "10.0.2.50  52:54:00:00:00:50"; then
    PASS=$((PASS+1)); echo "  PASS: the peer's real MAC is learned, not assumed"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the cache does not hold the peer's MAC"
fi
# THE ROW THAT MATTERS: B answered, from its prompt, without being asked to.
# THE ECHO COUNT IS DETERMINISTIC AND THE ARP COUNT IS NOT. Three pings mean
# three echoes answered, always. The ARP count is whatever the other machine
# happened to ask for: CI answered TWO on 2026-09-21 and this row failed on a
# literal "1 arp" while every neighbouring row passed -- A's pings completed
# 3/3 with 0% loss, A learned B's real MAC, and B accepted 3 ip with 0 dropped.
# The claim this row makes is that B answered from its prompt unasked, and a
# second ARP does not weaken that. So: echo pinned exactly, arp at least one.
if printf '%s' "$BOUT" | grep -qE "answered: [1-9][0-9]* arp, 3 echo"; then
    PASS=$((PASS+1)); echo "  PASS: the peer answers arp and echo while idle at a prompt"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the peer did not answer"
    printf '%s' "$BOUT" | grep -iE 'answered|address|rx ring' | sed 's/^/        B: /' | head -6
fi
if printf '%s' "$BOUT" | grep -qF "3 ip, 0 ip dropped"; then
    PASS=$((PASS+1)); echo "  PASS: the peer accepted every datagram it was sent"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the peer dropped datagrams"
fi

# --- TCP and HTTP ---------------------------------------------------------------
#
# HERMETIC, and that matters more here than anywhere else in this file. It would
# be easy to point this at a real web server and call a 200 a pass, but then the
# gate measures somebody else's uptime. QEMU's `guestfwd` runs a command per
# connection and pipes the TCP stream to it, so the responses below are fixed,
# local, and chosen to be awkward on purpose.
#
# THE FINGERPRINT IS THE POINT. A body of the right LENGTH is not the right body:
# a de-chunker that drops or duplicates a boundary byte produces exactly that
# near-miss. The gate compares an FNV-1a of the decoded body against the same
# fold computed on the host over the bytes the server was told to send.
powered_off "peer session" "$AOUT"
echo "=== tcp + http ==="
mkdir -p "$DIR/build-net"
cat > "$DIR/build-net/gate_chunked.sh" <<'SRVEOF'
#!/bin/bash
# Requires a Host header, exactly as a shared/virtual host does. Without this
# the gate cannot see a client that omits one -- and omitting one is a 403 on
# most of the real web.
read -r -t 2 line
host=""
while read -r -t 1 h; do
    h="${h%$'\r'}"
    [ -z "$h" ] && break
    case "$h" in [Hh][Oo][Ss][Tt]:*) host="${h#*:}" ;; esac
done
if [ -z "$host" ]; then
    printf 'HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
    exit 0
fi
printf 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n'
printf '10\r\nABCDEFGHIJKLMNOP\r\n'
printf '5\r\nQRSTU\r\n'
printf '0\r\n\r\n'
SRVEOF
cat > "$DIR/build-net/gate_plain.sh" <<'SRVEOF'
#!/bin/bash
read -r -t 2 line
while read -r -t 1 h; do [ "$h" = $'\r' ] && break; [ -z "$h" ] && break; done
body='plain-body-0123456789'
printf 'HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "${#body}" "$body"
SRVEOF
cat > "$DIR/build-net/gate_badstatus.sh" <<'SRVEOF'
#!/bin/bash
# A status line with a two-digit code. Nothing on the real web sends this, which
# is exactly why the check for it is otherwise unreachable.
read -r -t 2 line
while read -r -t 1 h; do [ "$h" = $'\r' ] && break; [ -z "$h" ] && break; done
printf 'HTTP/1.1 20 Weird\r\nContent-Length: 3\r\nConnection: close\r\n\r\nxyz'
SRVEOF
# A BODY LARGER THAN TCP'S RECEIVE BUFFER (2 MiB), for `sink`: only a client that
# hashes and discards as it goes gets to the end of it. Pseudo-random from a fixed
# seed rather than one repeated byte, so a dropped, duplicated or reordered
# segment changes the fingerprint instead of producing the same bytes.
python3 -c "
import random, sys
r = random.Random(20260915)
sys.stdout.buffer.write(bytes(r.getrandbits(8) for _ in range(3145728)))" > "$DIR/build-net/sink3m.bin"
cat > "$DIR/build-net/gate_big.sh" <<SRVEOF
#!/bin/bash
read -r -t 2 line
while read -r -t 1 h; do [ "\$h" = \$'\\r' ] && break; [ -z "\$h" ] && break; done
printf 'HTTP/1.1 200 OK\\r\\nContent-Length: 3145728\\r\\nConnection: close\\r\\n\\r\\n'
cat "$DIR/build-net/sink3m.bin"
SRVEOF
cat > "$DIR/build-net/gate_cut.sh" <<'SRVEOF'
#!/bin/bash
# THE HEADER NEVER ENDS: part of a status line and a header name, then the close.
# A client whose stall clock restarts whenever bytes are buffered waits on these
# bytes forever; one that watches the FIN reports the missing header end at once.
read -r -t 2 line
while read -r -t 1 h; do [ "$h" = $'\r' ] && break; [ -z "$h" ] && break; done
printf 'HTTP/1.1 200 OK\r\nContent-'
SRVEOF
cat > "$DIR/build-net/gate_hold.sh" <<'SRVEOF'
#!/bin/bash
# THE HEADER STALLS WITH THE CONNECTION OPEN: the same partial bytes, then
# silence and no close. Only the stall clock can end this one, and only if it
# runs from progress -- a clock restarted whenever bytes sit in the buffer never
# expires, because these bytes sit there for good.
read -r -t 2 line
while read -r -t 1 h; do [ "$h" = $'\r' ] && break; [ -z "$h" ] && break; done
printf 'HTTP/1.1 200 OK\r\nContent-'
sleep 20
SRVEOF
chmod +x "$DIR/build-net/gate_chunked.sh" "$DIR/build-net/gate_plain.sh" "$DIR/build-net/gate_badstatus.sh" "$DIR/build-net/gate_big.sh" "$DIR/build-net/gate_cut.sh" "$DIR/build-net/gate_hold.sh"
SINKFNV="$(python3 "$DIR/tools/fnv.py" < "$DIR/build-net/sink3m.bin")"
CHUNKFNV="$(printf 'ABCDEFGHIJKLMNOPQRSTU' | python3 "$DIR/tools/fnv.py")"
PLAINFNV="$(printf 'plain-body-0123456789' | python3 "$DIR/tools/fnv.py")"
HTTPOUT="$(printf '\nsave early.txt\nget 10.0.2.100 test.local /hello\nsave body.txt\ncat body.txt\ncat body.txt > copy.txt\nls\nget 10.0.2.2 nobody /\nsave stale.txt\nget http://10.0.2.100/hello\nsave url.txt\nget https://10.0.2.100/hello\ngets http://10.0.2.100/hello\nget http://10.0.2.100\nget 10.0.2.101 test.local /nope\nget 10.0.2.102 test.local /odd\nget 10.0.2.2 nobody /\nsink 10.0.2.103 80 /big\nsink 10.0.2.100 80 /hello\nsink 10.0.2.104 80 /cut\nsink 10.0.2.105 80 /hold\nsink 10.0.2.103 /big\nlink\npoweroff\n' \
    | timeout 180 qemu-system-x86_64 -m 1024 -display none -serial stdio \
      -netdev "user,id=n0,guestfwd=tcp:10.0.2.100:80-cmd:$DIR/build-net/gate_chunked.sh,guestfwd=tcp:10.0.2.101:80-cmd:$DIR/build-net/gate_plain.sh,guestfwd=tcp:10.0.2.102:80-cmd:$DIR/build-net/gate_badstatus.sh,guestfwd=tcp:10.0.2.103:80-cmd:$DIR/build-net/gate_big.sh,guestfwd=tcp:10.0.2.104:80-cmd:$DIR/build-net/gate_cut.sh,guestfwd=tcp:10.0.2.105:80-cmd:$DIR/build-net/gate_hold.sh" \
      -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
httpcheck() {
    if printf '%s' "$HTTPOUT" | grep -qF "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1"
        printf '%s' "$HTTPOUT" | grep -iE 'get|fnv|bytes|tcp' | sed 's/^/        /' | head -10
    fi
}
httpcheck "a chunked 200 is fetched"      "200 -- 92 bytes of headers, 21 bytes of body (chunked)"
httpcheck "the de-chunked body is byte-exact"  "fnv1a 0x$CHUNKFNV"
httpcheck "the body reassembles in order" "| ABCDEFGHIJKLMNOPQRSTU"
# A 404 must be REPORTED, not treated as a failure to fetch. The request
# succeeded; the resource did not exist, and those are different outcomes.
httpcheck "a 404 is a result, not an error"    "404 -- 91 bytes of headers, 21 bytes of body"
httpcheck "a content-length body is byte-exact" "fnv1a 0x$PLAINFNV"
# NOT chunked: the absence must be detected as surely as the presence, or a
# de-chunker runs over a body that was never chunked and mangles it.
if printf '%s' "$HTTPOUT" | grep -qF "21 bytes of body (chunked)
  1"; then :; fi
if printf '%s' "$HTTPOUT" | grep -qE "404 -- 91 bytes of headers, 21 bytes of body$"; then
    PASS=$((PASS+1)); echo "  PASS: a content-length response is not treated as chunked"
else
    FAIL=$((FAIL+1)); echo "  FAIL: chunked framing was inferred where there is none"
fi
# Refused is not the same as silent, and the codes say so.
httpcheck "a refused connection reports E194" "connection refused (E194)"

# --- `save`: the body reaches a file ------------------------------------------
#
# WHY THIS IS NOT A REDIRECTION TEST. `get` never PRINTS the body -- it prints a
# status line, a length, a fingerprint and the first 72 bytes -- so
# `get host / > out.html` writes a file of summary text, which is what
# redirection promises and not at all what a user asking for the page wants.
# `save` reads the buffer the fetch left behind instead.
httpcheck "save writes the body, and only the body"  "[21 bytes -> body.txt]"
httpcheck "and the file on disk is that long"        "21	body.txt"
httpcheck "and holds the de-chunked bytes"           "ABCDEFGHIJKLMNOPQRSTU"
# THE COPY MUST BE THE SAME SIZE. `cat` used to end with an unconditional
# newline, so a redirected copy was one byte longer than its source -- measured
# on a real page, 54395 in and 54396 out -- and nothing said so. The newline is a
# display affordance and now happens only when output is going to a display.
httpcheck "cat through a redirect is byte-exact"     "[21 bytes -> copy.txt]"
httpcheck "so the copy matches the original's size"  "21	copy.txt"
# THE STALE-BODY REFUSAL, which is the reason `save` has a valid flag at all.
# Neither fetch path clears its buffer on failure, so without it a `save` after
# a failed fetch would write the PREVIOUS document under the new name.
httpcheck "save before any fetch is refused"         "save: no response body to save (E249)"
if printf '%s' "$HTTPOUT" | grep -qE "^[0-9]+	stale.txt"; then
    FAIL=$((FAIL+1)); echo "  FAIL: save after a FAILED fetch wrote the previous body"
else
    PASS=$((PASS+1)); echo "  PASS: save after a failed fetch writes nothing, stale body refused"
fi

# --- URLs ---------------------------------------------------------------------
#
# `get https://kernrift.org/index.html` used to read the WHOLE STRING as a
# hostname and ask DNS for it, so a wrong-command mistake surfaced as
# "no such name" and sent the reader to the resolver instead of to their
# command line.
httpcheck "an http:// URL is split into host and path" "GET http://10.0.2.100/hello"
httpcheck "and fetches the same body as the positional form" "fnv1a 0x$CHUNKFNV"
httpcheck "so save writes it too" "[21 bytes -> url.txt]"
# A URL WITH NO PATH IS THE ROOT. `http://host` and `http://host/` are the same
# request, and a GET line with an empty target is malformed -- so the default
# has to be applied, not passed through.
httpcheck "a URL with no path requests /" "GET http://10.0.2.100/  "
# THE SCHEME IS A REFUSAL, NOT AN UPGRADE, in both directions. Routing an https
# URL through `get` would send it in the clear after the user asked for TLS;
# routing it through `gets` behind their back would fail on a missing pin and
# look like a network fault.
httpcheck "https:// given to get is refused, not silently downgraded" "get: wrong URL scheme for this command (E250)"
httpcheck "and the refusal names the command that does speak it" "try: gets 10.0.2.100 /hello"
httpcheck "http:// given to gets is refused too" "gets: wrong URL scheme for this command (E250)"
httpcheck "and points back the other way" "try: get 10.0.2.100 /hello"

echo "=== http under stress ==="
# ADVERSARIAL, NOT REASSURING. The rows above prove the happy path works on a
# 21-byte body. These exist to break it: a body far larger than one segment, a
# chunk header torn across TCP segments, a server that lies about its length,
# one that dies mid-chunk, and an empty body. Every one of these is something a
# real server or a real network does, and a client that only ever meets the
# happy path fails all of them silently -- with a body that is quietly wrong
# rather than an error, which is the failure mode that matters.
#
# THE WIRE BYTES ARE GENERATED BY PYTHON, NOT BY BASH. Chunking 100 KB in shell
# means byte-mangling and encoding surprises; the servers below just stream a
# file that was built exactly, so a mismatch is the guest's fault and nothing
# else's.
python3 - "$DIR/build-net" <<'GENEOF'
import sys, os
d = sys.argv[1]
os.makedirs(d, exist_ok=True)
# Deterministic, varied, printable. All-'A' would pass a de-chunker that
# duplicated or dropped a byte inside a run; varied content will not.
body = bytearray()
x = 0x2545F491
while len(body) < 100000:
    x = (x * 1103515245 + 12345) & 0xFFFFFFFF
    body.append(32 + (x >> 16) % 95)
body = bytes(body[:100000])
open(os.path.join(d, "big.bin"), "wb").write(body)
h = 14695981039346656037
for b in body:
    h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
open(os.path.join(d, "big.fnv"), "w").write("%016x" % h)
hdr = (b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
       b"Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
wire = bytearray(hdr)
# 1000-byte chunks: 100 of them, so chunk boundaries land all over the TCP
# segmentation rather than tidily at one.
for i in range(0, len(body), 1000):
    part = body[i:i+1000]
    wire += b"%x\r\n" % len(part) + part + b"\r\n"
wire += b"0\r\n\r\n"
open(os.path.join(d, "big_wire.bin"), "wb").write(bytes(wire))
GENEOF
BIGFNV="$(cat "$DIR/build-net/big.fnv")"

# A helper every stress server uses: swallow the request head, then stream.
cat > "$DIR/build-net/eat_request.sh" <<'SRVEOF'
read -r -t 2 line
while read -r -t 1 h; do h="${h%$'
'}"; [ -z "$h" ] && break; done
SRVEOF

cat > "$DIR/build-net/gate_big.sh" <<SRVEOF
#!/bin/bash
. "$DIR/build-net/eat_request.sh"
cat "$DIR/build-net/big_wire.bin"
SRVEOF

# A CHUNK-SIZE LINE TORN IN HALF, and then a body torn in half. A parser that
# assumes a chunk header arrives whole in one read sees a lone "1", then the
# remainder as a separate event, and computes a length of 1 instead of 16.
cat > "$DIR/build-net/gate_split.sh" <<SRVEOF
#!/bin/bash
. "$DIR/build-net/eat_request.sh"
printf 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n'
printf '1'; sleep 0.3
printf '0\r\nABCDEFGH'; sleep 0.3
printf 'IJKLMNOP\r\n'; sleep 0.3
printf '5\r\nQRSTU\r\n0\r\n\r\n'
SRVEOF

# A CHUNK THAT PROMISES 20 BYTES AND DELIVERS 5, then closes. The right answer
# is an error. The wrong one is 5 bytes reported as a complete document.
cat > "$DIR/build-net/gate_trunc.sh" <<SRVEOF
#!/bin/bash
. "$DIR/build-net/eat_request.sh"
printf 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n'
printf '14\r\nABCDE'
SRVEOF

# CONTENT-LENGTH THAT LIES: says 100, sends 10, closes. The client must not
# claim 100 bytes it never received.
cat > "$DIR/build-net/gate_short.sh" <<SRVEOF
#!/bin/bash
. "$DIR/build-net/eat_request.sh"
printf 'HTTP/1.1 200 OK\r\nContent-Length: 100\r\nConnection: close\r\n\r\n'
printf '0123456789'
SRVEOF

# AN EMPTY BODY IS A VALID RESPONSE. A de-chunker that assumes at least one data
# chunk reads past the terminator or reports garbage.
cat > "$DIR/build-net/gate_empty.sh" <<SRVEOF
#!/bin/bash
. "$DIR/build-net/eat_request.sh"
printf 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n'
printf '0\r\n\r\n'
SRVEOF
chmod +x "$DIR/build-net/gate_big.sh" "$DIR/build-net/gate_split.sh" \
         "$DIR/build-net/gate_trunc.sh" "$DIR/build-net/gate_short.sh" \
         "$DIR/build-net/gate_empty.sh"

# THE FIRST FETCH IS THE 100 KB ONE, COLD, ON PURPOSE. This suite used to need
# a small warm-up fetch first: the very first TCP connection after boot
# truncated a large body at byte 87234, every time. Root cause, found from the
# wire (docs/NETWORK.md): the guest advertised a 65535-byte window against a
# 16-descriptor rx ring, slirp delivered the whole window at memory speed, the
# ring overran, and recovery ran on slirp's retransmit timer -- whose cold-boot
# ladder (3 s then 6 s; the first handshake straddles slirp's 500 ms slow-timer
# tick and inflates its one RTT sample) outlasted tcp_drain's 5 s no-progress
# limit. Fixed by making the ring able to hold a full advertised window --
# E1K_RXDESCS grew 16 -> 64 (65535 bytes is at most 45 MSS frames), and the
# window stays explicitly capped at what the ring can honour (TCP_WIN_CAP in
# net/tcp.kr, where the invariant is stated). The big fetch running FIRST and
# cold is the regression row for exactly that defect; putting any fetch before
# it would un-test it.
STRESSOUT="$(printf '\nget 10.0.2.103 big.local /b\nsave big.txt\ncat big.txt > copy100.txt\nls\nget 10.0.2.104 s.local /s\nget 10.0.2.105 t.local /t\nget 10.0.2.106 h.local /h\nget 10.0.2.107 e.local /e\nget 10.0.2.103 big.local /b\nget 10.0.2.103 big.local /b\nlink\npoweroff\n' \
    | timeout 300 qemu-system-x86_64 -m 1024 -display none -serial stdio \
      -netdev "user,id=n0,guestfwd=tcp:10.0.2.103:80-cmd:$DIR/build-net/gate_big.sh,guestfwd=tcp:10.0.2.104:80-cmd:$DIR/build-net/gate_split.sh,guestfwd=tcp:10.0.2.105:80-cmd:$DIR/build-net/gate_trunc.sh,guestfwd=tcp:10.0.2.106:80-cmd:$DIR/build-net/gate_short.sh,guestfwd=tcp:10.0.2.107:80-cmd:$DIR/build-net/gate_empty.sh" \
      -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
scheck() {
    if printf '%s' "$STRESSOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"
         printf '%s' "$STRESSOUT" | grep -iE 'bytes of body|fnv|E1[0-9][0-9]|E2[0-9][0-9]' | sed 's/^/        /' | head -8; fi
}
# 100 KB in 100 chunks, against a hash the host computed from the bytes it sent.
# A length alone would not show a de-chunker that dropped or duplicated a byte
# at a boundary; a fingerprint over varied content will.
scheck "a 100 KB body across 100 chunks arrives" "100000 bytes of body (chunked)"
scheck "and is byte-exact against the host's own hash" "fnv1a 0x$BIGFNV"
scheck "and save writes all of it" "[100000 bytes -> big.txt]"
scheck "and the file on disk is that long" "100000	big.txt"
# 100 KB THROUGH THE REDIRECT, which the old 64 KiB buffer refused outright
# (248, now retired). The buffer spills to the file when it fills, so the only
# ceiling left is the filesystem's -- and the copy matching the source's size is
# what says the twelve spills joined up in the right order with nothing lost.
scheck "a 100 KB redirect streams rather than hitting a ceiling" "[100000 bytes -> copy100.txt]"
scheck "and the streamed copy is the same size as its source" "100000	copy100.txt"
# The torn chunk header. 0x10 = 16, so a parser that read only the "1" would
# report 1 + 5 = 6 bytes instead of 21.
scheck "a chunk-size line split across segments is reassembled" "21 bytes of body (chunked)"
# The three malformed responses must each be REFUSED, and refused differently
# from each other where the cause differs.
scheck "a truncated chunk is an error, not a short document" "E201"
scheck "a Content-Length that overstates the body does not report the promised length" "10 bytes of body"
scheck "an empty chunked body is 0 bytes and not an error" "0 bytes of body (chunked)"
# REPEATED FETCHES MUST AGREE. This is not a heap-leak check -- nothing here can
# read the free list -- it catches state that is not reset between requests:
# a receive offset never rewound, de-chunker carry-over, a stale body length.
# Those show up as the second fetch disagreeing with the first.
sfnv="$(printf '%s' "$STRESSOUT" | grep -cF "fnv1a 0x$BIGFNV")"
if [ "$sfnv" -eq 3 ]; then
    PASS=$((PASS+1)); echo "  PASS: three fetches of the same 100 KB body all agree byte-for-byte"
else
    FAIL=$((FAIL+1)); echo "  FAIL: repeated fetches disagree -- $sfnv of 3 matched the reference"
fi
# THE HOST HEADER, tested by a server that behaves like the web does. MEASURED:
# with a server that ignores it, deleting the Host header from the request
# passed every row above -- and the same client gets 403 from Cloudflare.
httpcheck "the request carries a Host header"  "200 -- 92 bytes"
# A STATUS CODE IS THREE DIGITS. Accepting "20" yields a status of 20, which is
# not a status at all, and every downstream decision made from it is nonsense.
httpcheck "a two-digit status is refused"      "no parseable status line (E199)"
# `sink`: a body past the receive buffer, streamed. The length proves it got to
# the end; the fingerprint proves the bytes were the server's, in order.
httpcheck "sink streams a body larger than the receive buffer" "200 -- 3145728 bytes of body, peer closed"
httpcheck "the streamed body is byte-exact"    "fnv1a 0x$SINKFNV"
httpcheck "sink refuses a chunked body"        "sink: a chunked body cannot be streamed (E336)"
httpcheck "a header cut off by the close is reported, not waited on" "sink: headers never ended (E200)"
httpcheck "a header that stalls with the connection open ends at the stall timeout" "sink: no parseable status line (E199)"
httpcheck "sink without a port prints its usage" "usage: sink <ip> <port> <path> (E140)"

# --- synthesised segments: the half of TCP no server will exercise -------------
#
# A live server sends correct, in-order segments to the right port. So the
# rejection and ordering half of tcp_handle is unreachable from every row above
# -- MEASURED: with the inbound TCP checksum check deleted, the whole tcp+http
# section passes, and so does a real fetch of kernrift.org.
powered_off "tcp+http session" "$HTTPOUT"
echo "=== synthesised tcp segments ==="
TTOUT="$(printf '\ntcptest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 -device e1000,netdev=n0 \
    -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$TTOUT" | grep -qF "TCPTEST OK"; then
    PASS=$((PASS+1)); echo "  PASS: every synthesised segment is handled correctly"
else
    FAIL=$((FAIL+1)); echo "  FAIL: tcptest reported a failure"
    printf '%s' "$TTOUT" | grep -iE 'tcptest' | sed 's/^/        /' | head -12
fi
if printf '%s' "$TTOUT" | grep -qF "tcptest: 196 passed, 0"; then
    PASS=$((PASS+1)); echo "  PASS: all 196 tcptest cases ran"
else
    FAIL=$((FAIL+1)); echo "  FAIL: wrong number of tcptest cases ran"
fi

# --- UDP and DNS ----------------------------------------------------------------
#
# HERMETIC, and the resolver is deliberately hostile-adjacent: it answers with a
# COMPRESSION POINTER, which is the part of a DNS reply a parser is most likely
# to get wrong and which nothing else in this gate produces.
#
# It answers gate.test with 10.0.2.100 -- the address of the chunked HTTP server
# above -- so the last row is the whole pipeline in one command: a name, resolved
# over UDP, connected over TCP, fetched over HTTP, and verified by fingerprint.
powered_off "tcptest session" "$TTOUT"
echo "=== udp + dns ==="
cat > "$DIR/build-net/dnsd.py" <<'DNSEOF'
#!/usr/bin/env python3
import socket, struct, sys
PORT = int(sys.argv[1]); WANT = b'gate.test'; ADDR = bytes([10,0,2,100])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(60)
s.bind(('0.0.0.0', PORT))
while True:
    try:
        data, peer = s.recvfrom(2048)
    except Exception:
        break
    if len(data) < 12: continue
    tid = data[0:2]
    flags = int.from_bytes(data[2:4], 'big')
    off, labels = 12, []
    while off < len(data) and data[off]:
        n = data[off]; labels.append(data[off+1:off+1+n]); off += 1 + n
    off += 1
    q = data[12:off+4]
    qtype = int.from_bytes(data[off:off+2], 'big') if len(data) >= off+2 else 0
    # A REAL RESOLVER ANSWERS THE QUESTION IT WAS ASKED. Without these two, a
    # client that forgets the recursion-desired bit or asks for the wrong record
    # type still gets the answer it wanted, and the gate cannot see either bug.
    if not (flags & 0x0100) or qtype != 1:
        s.sendto(tid + b'\x81\x85' + struct.pack('>HHHH',1,0,0,0) + q, peer)
        continue
    if b'.'.join(labels).lower() != WANT:
        s.sendto(tid + b'\x81\x83' + struct.pack('>HHHH',1,0,0,0) + q, peer)
        continue
    # 0xC00C: a pointer back to offset 12, where the question's name lives.
    ans = b'\xc0\x0c' + struct.pack('>HHIH', 1, 1, 300, 4) + ADDR
    s.sendto(tid + b'\x81\x80' + struct.pack('>HHHH',1,1,0,0) + q + ans, peer)
DNSEOF
python3 "$DIR/build-net/dnsd.py" 5354 >/dev/null 2>&1 &
DNSPID=$!
sleep 1
DNSOUT="$(printf '\nresolve gate.test 10.0.2.2 5354\nresolve other.test\nget gate.test /hello\nlink\npoweroff\n' \
    | timeout 180 qemu-system-x86_64 -m 1024 -display none -serial stdio \
      -netdev "user,id=n0,guestfwd=tcp:10.0.2.100:80-cmd:$DIR/build-net/gate_chunked.sh" \
      -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
kill $DNSPID 2>/dev/null; wait $DNSPID 2>/dev/null
dnscheck() {
    if printf '%s' "$DNSOUT" | grep -qF "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1"
        printf '%s' "$DNSOUT" | grep -iE 'resolv|is |GET|200|fnv|E2' | sed 's/^/        /' | head -10
    fi
}
dnscheck "a name resolves over udp"        "gate.test is 10.0.2.100"
dnscheck "the record's ttl is reported"    "ttl 300s"
dnscheck "an unknown name is nxdomain"     "resolve: no such name (E206)"
# THE WHOLE PIPELINE IN ONE COMMAND: name -> udp -> dns -> arp -> tcp -> http.
dnscheck "a page is fetched BY NAME"       "GET http://gate.test/hello  [10.0.2.100]"
dnscheck "... and the body is byte-exact"  "fnv1a 0x$CHUNKFNV"

# --- synthesised dns replies ----------------------------------------------------
#
# A working resolver sends well-formed replies, so none of the parser's refusals
# are reachable from the rows above. They matter more here than anywhere else in
# this stack: the reply arrives over UDP from whoever answers first, so every
# field is attacker-controlled to anyone who can guess a port and an id.
#
# Two of the cases cannot fail politely. A compression pointer that points at
# itself is an infinite walk in an unbounded parser, and a length that runs past
# the message is a read out of a network-filled buffer. For the loop cases, the
# gate REACHING ITS NEXT LINE is the assertion.
powered_off "udp+dns session" "$DNSOUT"
echo "=== synthesised dns replies ==="
DTOUT="$(printf '\ndnstest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 -device e1000,netdev=n0 \
    -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$DTOUT" | grep -qF "DNSTEST OK"; then
    PASS=$((PASS+1)); echo "  PASS: every synthesised reply is classified correctly"
else
    FAIL=$((FAIL+1)); echo "  FAIL: dnstest reported a failure"
    printf '%s' "$DTOUT" | grep -iE 'dnstest' | sed 's/^/        /' | head -12
fi
if printf '%s' "$DTOUT" | grep -qF "dnstest: 81 passed, 0"; then
    PASS=$((PASS+1)); echo "  PASS: all 81 cases ran, so no pointer loop hung the parser"
else
    FAIL=$((FAIL+1)); echo "  FAIL: wrong number of dnstest cases ran"
fi

# --- chacha20, against implementations that are not ours ------------------------
#
# A CIPHER CANNOT BE TESTED AGAINST ITSELF. Wrong output is still random-looking,
# still round-trips against its own decrypt, and still passes every statistical
# check -- it simply cannot talk to anything else, or is weak in a way nothing
# local reveals. So the keystream is compared byte-for-byte against OpenSSL AND
# python-cryptography, and tools/cc_ref.py fails if those two disagree with each
# other: if the references differ the vector is wrong and no verdict here is safe.
#
# The vectors are RFC 8439 §2.4.2, the same key at counter 0 (a block function
# debugged at one counter can be wrong at another), two blocks in one call (a
# stream that repeats its first block is not a stream cipher), and a different
# key and nonce so nothing passes by hardcoding one answer.
echo "=== chacha20 known answers ==="
if python3 "$DIR/tools/cc_ref.py" > "$DIR/build-net/cc_ref.txt" 2>/dev/null; then
    CCOUT="$(printf '\ncctest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    ccbad=""
    while read -r vname vhex; do
        if ! printf '%s' "$CCOUT" | grep -qF "cc $vname: $vhex"; then
            ccbad="$ccbad $vname"
        fi
    done < "$DIR/build-net/cc_ref.txt"
    # No rowset_check here: cc_ref.txt is a bare `name value` list with no row prefix,
    # so there are no row NAMES on the guest side to compare against.
    nvec="$(wc -l < "$DIR/build-net/cc_ref.txt")"
    if [ -z "$ccbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $nvec keystreams match openssl and python-cryptography"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: keystream differs from the references:$ccbad"
        printf '%s' "$CCOUT" | grep -E '^cc ' | sed 's/^/        got:  /' | head -6
        sed 's/^/        want: cc /' "$DIR/build-net/cc_ref.txt" | head -6
    fi
    if printf '%s' "$CCOUT" | grep -qF "CCTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: cctest did not finish"
    fi
else
    # NOT SKIPPED SILENTLY. A crypto check that quietly does not run is worse
    # than no check, because the row it would have failed is simply absent.
    FAIL=$((FAIL+1)); echo "  FAIL: the reference implementations are unavailable or disagree"
fi

# --- randomness -----------------------------------------------------------------
#
# NOTHING HERE TESTS RANDOMNESS, and it cannot: a counter encrypted under a fixed
# key passes every statistical check that fits in a boot. What these rows do
# establish is that the plumbing works and that the machine reports its source
# HONESTLY, which is the only thing a gate can check about entropy.
#
# BOTH CPU MODELS ARE RUN, and that is the point of the section. The default
# qemu64 advertises neither RDRAND nor RDSEED, so it exercises the jitter
# fallback and must SAY it is weak; -cpu max advertises both and must use them.
# A generator that reported "rdseed" on a machine without the instruction, or
# stayed silent on a machine with no hardware source, would pass a
# single-configuration test.
powered_off "dnstest session" "$DTOUT"
powered_off "chacha20 session" "$CCOUT"
# --- poly1305 and the AEAD, against strangers -----------------------------------
#
# A MAC CANNOT BE TESTED AGAINST ITSELF, exactly like the cipher: a wrong tag is
# still sixteen plausible bytes, and a wrong AEAD still decrypts its own output
# perfectly. tools/poly_ref.py asks OpenSSL's POLY1305 and python-cryptography's
# ChaCha20Poly1305 and fails if THEY disagree, because then the vector is wrong
# and no verdict here means anything.
#
# The vectors are chosen against specific ways of being wrong: the RFC 8439
# vector; an exact 32-byte message; an EMPTY message (no block runs at all, and a
# careless loop authenticates padding that is not there); one byte (the appended
# 1 bit must land at byte 1, not bit 128); and exactly one full block (the
# boundary the `>= 16` condition decides).
echo "=== poly1305 + chacha20-poly1305 ==="
if python3 "$DIR/tools/poly_ref.py" > "$DIR/build-net/poly_ref.txt" 2>/dev/null; then
    PLOUT="$(printf '\npolytest\npoweroff\n' | timeout 90 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    printf '%s' "$PLOUT" > "$DIR/build-net/poly_got.txt"
    PLV="$(python3 "$DIR/tools/poly_check.py" "$DIR/build-net/poly_ref.txt" "$DIR/build-net/poly_got.txt" 2>/dev/null)"
    if [ "$PLV" = OK ]; then
        n="$(wc -l < "$DIR/build-net/poly_ref.txt")"
        PASS=$((PASS+1)); echo "  PASS: all $n tags and sealed messages match the references"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: poly1305/aead differs from the references ($PLV)"
        printf '%s' "$PLOUT" | grep -E '^\s*(poly|aead)' | sed 's/^/        /' | head -10
    fi
    # COMPUTING THE RIGHT TAG IS HALF OF IT. An AEAD that verifies its own output
    # and accepts everything else is not an AEAD, so each of the three inputs the
    # tag covers is flipped in turn and all three must be refused.
    if printf '%s' "$PLOUT" | grep -qF "aead verify: good=1 flipped-tag=0 flipped-ct=0 flipped-aad=0"; then
        PASS=$((PASS+1)); echo "  PASS: a forged tag, ciphertext or aad is refused"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the aead accepted something it should not"
        printf '%s' "$PLOUT" | grep -F "aead verify" | sed 's/^/        /'
    fi
    if printf '%s' "$PLOUT" | grep -qF "POLYTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: polytest did not finish"
    fi
    powered_off "polytest session" "$PLOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the reference implementations are unavailable or disagree"
fi

echo "=== the clock (cmos rtc) ==="
# TWO WITNESSES, because neither is enough. The calendar arithmetic is compared against
# Python's datetime -- a different algorithm from the era arithmetic in core/cmos.kr -- and
# the LIVE clock is compared against the host's, because QEMU's RTC is the host's. Only the
# live row can catch a wrong register offset or a BCD conversion; only the pure rows can ask
# about noon, a leap day, or the year 2100.
if python3 "$DIR/tools/rtc_ref.py" --ref > "$DIR/build-net/rtc_ref.txt" 2>/dev/null; then
    HOSTNOW="$(python3 "$DIR/tools/rtc_ref.py" --now)"
    RTOUT="$(printf '\nrtctest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    rtbad=""
    while read -r _ rname rval; do
        printf '%s' "$RTOUT" | grep -qxF "rtc ${rname%:}: $rval" || rtbad="$rtbad ${rname%:}"
    done < "$DIR/build-net/rtc_ref.txt"
    # No rowset_check here: rtctest also prints live rows -- `rtc unix`, `rtc mono`,
    # `rtc build` -- which named checks below consume and the pure-vector reference has
    # no business naming.
    n="$(wc -l < "$DIR/build-net/rtc_ref.txt")"
    if [ -z "$rtbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n calendar, hour and floor values match"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: clock arithmetic differs:$rtbad"
    fi
    for pair in "noon in 24-hour mode is noon, not midnight:rtc h24_bcd_12: 12" \
                "12 AM in 12-hour mode is hour 0:rtc h12_bcd_12a: 0" \
                "12 PM in 12-hour mode is hour 12:rtc h12_bcd_12p: 12" \
                "an hour of 13 on a 12-hour clock is refused:rtc h12_bcd_13: 24" \
                "1 PM is 13, not 1:rtc h12_bcd_01p: 13" \
                "2000 was a leap year (the 400-year rule):rtc civil_2000: 951868800" \
                "2100 is not (the 100-year rule):rtc civil_2100: 4107542400" \
                "the last second of a leap day:rtc civil_leap: 1709251199" \
                "a clock reading before the build is refused:rtc floor_below: 0" \
                "a clock reading after it is kept:rtc floor_above: 1" \
                "two reads never go backwards:rtc mono: 1"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$RTOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    # The live row. 180 seconds of tolerance covers the whole session's runtime; the point
    # is not precision, it is that the guest and the host agree about what year, day and
    # hour it is -- which nothing in the pure rows can establish.
    GT="$(printf '%s' "$RTOUT" | grep '^rtc unix: ' | cut -d' ' -f3)"
    if [ -n "$GT" ] && [ "$GT" -gt 0 ] 2>/dev/null; then
        D=$((GT - HOSTNOW)); [ "$D" -lt 0 ] && D=$((-D))
        if [ "$D" -le 180 ]; then
            PASS=$((PASS+1)); echo "  PASS: the guest's clock agrees with the host's (${D}s apart)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: the guest's clock is ${D}s from the host's (guest $GT, host $HOSTNOW)"
        fi
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the guest reported no usable clock"
    fi
    # THE CLOCK, MADE NEARLY DETERMINISTIC. `-rtc base` fixes where the RTC STARTS; it then
    # runs, so the guest reads base plus however long boot took. This row demanded an exact
    # second and was wrong to: it passed on an idle machine and failed under load, reading
    # base+1 after a boot that crossed a second boundary. The window is FORWARD ONLY and a
    # few seconds wide -- a clock that reads before its base, or drifts past the window, is
    # broken in a way no amount of boot latency explains.
    #
    # A few seconds still costs nothing in detection, which is the point a plain tolerance
    # got wrong elsewhere: these bases are chosen so every mutant lands far outside it. At
    # 12:34:56 a swapped minutes/seconds register reads 12:56:34, twenty-two minutes off,
    # and the 12/24-hour bug that started all this zeroed the hour entirely.
    #
    # One base is at 12:34:56, the hour that bug zeroed; one at 23:59:59, the far end of the
    # day, where a tick into the next day is the correct answer and the window accepts it;
    # and one before this image was built, which must be refused outright -- that row is an
    # exact 0 because a refusal is not a clock reading and has nothing to drift.
    # Separated by '|', not ':' -- a timestamp is full of colons, and the first version of
    # this loop cut "2026-09-15T12:34:56" at the "12", compared the guest against a
    # truncated base, and reported the clock as broken when it was exactly right.
    for spec in "1789475696|2026-09-15T12:34:56|noon|5" \
                "1789516799|2026-09-15T23:59:59|the last second of a day|5" \
                "0|2020-01-01T00:00:00|a clock from before the build|0"; do
        want="${spec%%|*}"; rest="${spec#*|}"; base="${rest%%|*}"; rest="${rest#*|}"
        what="${rest%|*}"; slack="${rest##*|}"
        got="$(printf '\nrtctest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
            -rtc base="$base" -display none -serial stdio -kernel "$IMG" 2>/dev/null \
            | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' \
            | grep '^rtc unix: ' | cut -d' ' -f3)"
        if [ -n "$got" ] && [ "$got" -ge "$want" ] 2>/dev/null \
                         && [ "$got" -le $((want + slack)) ] 2>/dev/null; then
            PASS=$((PASS+1)); echo "  PASS: a fixed RTC reads right at $what ($got, base+$((got - want)))"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: a fixed RTC at $what read $got, wanted $want..$((want + slack))"
        fi
    done
    # `date`, at a fixed clock -- and at a clock from before the build, where the answer must
    # be the refusal rather than a plausible date. The second row is the only place E211 is
    # exercised end to end.
    #
    # This was a frozen string, "unix 1789475696  (2026-09-15T12:34:56Z)", and carried the
    # same boot race as the rows above: one second of latency and the whole row was red. What
    # it is really asserting is that the two renderings AGREE, so it now reads both out of the
    # line and has the host convert the epoch itself. That survives the tick and is the
    # stronger check -- the frozen string agreed with one precomputed instant, this agrees
    # with an independent implementation at whatever second the guest actually read.
    DOUT="$(printf '\ndate\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
        -rtc base=2026-09-15T12:34:56 -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    DLINE="$(printf '%s' "$DOUT" | grep -E '^unix [0-9]+ ' | head -1)"
    dn="$(printf '%s' "$DLINE" | awk '{print $2}')"
    diso="$(printf '%s' "$DLINE" | sed -n 's/.*(\(.*\)).*/\1/p')"
    hiso="$(date -u -d "@${dn:-x}" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"
    if [ -n "$dn" ] && [ "$dn" -ge 1789475696 ] 2>/dev/null \
                    && [ "$dn" -le 1789475701 ] 2>/dev/null \
                    && [ -n "$diso" ] && [ "$diso" = "$hiso" ]; then
        PASS=$((PASS+1)); echo "  PASS: date prints the fixed clock, epoch and ISO agreeing ($diso)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: date printed '$DLINE' (host makes $dn '$hiso')"
    fi
    DOUT2="$(printf '\ndate\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
        -rtc base=2020-01-01T00:00:00 -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    if printf '%s' "$DOUT2" | grep -qF "date: no usable clock (E211)"; then
        PASS=$((PASS+1)); echo "  PASS: date refuses a pre-build clock with E211"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: date did not raise E211 on a pre-build clock"
    fi
    if printf '%s' "$RTOUT" | grep -qF "RTCTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every clock row ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: rtctest did not finish"
    fi
    powered_off "rtctest session" "$RTOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the clock reference is unavailable"
fi

echo "=== sha1 and the WPA2 primitives ==="
# WPA2 IS DEFINED OVER SHA-1, which is why a collision-broken hash is in this
# tree at all -- see crypto/sha1.kr for where it may and may not be used. The
# PMK is PBKDF2(HMAC-SHA1, passphrase, SSID, 4096, 256) and CCMP is AES-CCM, so
# these five primitives are one dependency chain and are gated as one.
#
# THE REFERENCES ANCHOR THEMSELVES FIRST. tools/sha1_ref.py and
# tools/wpa2_ref.py each reproduce the published vectors -- FIPS 180, RFC 2202,
# RFC 6070, IEEE 802.11i, FIPS-197, RFC 3610 -- before they will judge the
# guest, so a broken hashlib or `cryptography` cannot quietly become the
# reference. AES's key schedule is expanded independently in the ref rather than
# taken from a constant: the ciphertext alone can survive some schedule errors.
for _reftool in sha1 wpa2; do
    _reffile="$DIR/build-net/${_reftool}_ref.txt"
    if python3 "$DIR/tools/${_reftool}_ref.py" > "$_reffile" 2>/dev/null; then
        WOUT="$(printf "\n${_reftool}test\npoweroff\n" | timeout 300 qemu-system-x86_64 -m 1024 \
            -display none -serial stdio -kernel "$IMG" 2>/dev/null \
            | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
        wbad=""
        while read -r _ wname wval; do
            # -x, the whole line: a prefix match passes when the guest prints the
            # right value followed by more, which is how a wrong length once
            # survived in the TLS rows.
            printf '%s' "$WOUT" | grep -qxF "${_reftool} ${wname%:}: $wval" || wbad="$wbad ${wname%:}"
        done < "$_reffile"
        rowset_check "$_reftool" "$_reftool" "$_reffile" "$WOUT"
        n="$(wc -l < "$_reffile")"
        if [ -z "$wbad" ]; then
            PASS=$((PASS+1)); echo "  PASS: all $n $_reftool vectors match the reference"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $_reftool differs:$wbad"
        fi
        if printf '%s' "$WOUT" | grep -qF "$(printf '%s' "$_reftool" | tr 'a-z' 'A-Z')TEST DONE"; then
            PASS=$((PASS+1)); echo "  PASS: every $_reftool vector ran"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: ${_reftool}test did not finish"
        fi
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the $_reftool reference is unavailable"
    fi
done

echo "=== sha512 ==="
# Ed25519 is DEFINED over SHA-512, so this is a prerequisite rather than an extra.
# hashlib is the independent implementation; tools/sha512_ref.py anchors it against
# the published NIST vectors first, so a broken hashlib cannot quietly become the
# reference.
#
# The lengths are chosen, not arbitrary: 111/112/113 and 127/128/129 bracket the two
# places SHA-512 padding goes wrong. The 0x80 marker plus a 16-byte length trailer
# needs 17 bytes, so 112 is the largest buffered length still fitting one block. An
# implementation off by one there hashes every short message correctly.
if python3 "$DIR/tools/sha512_ref.py" > "$DIR/build-net/sha512_ref.txt" 2>/dev/null; then
    SHOUT="$(printf '\nsha512test\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    shbad=""
    while read -r _ sname shex; do
        # -x: THE WHOLE LINE, not a substring. Every one of these loops used -F alone,
        # which passes when the guest prints the expected value followed by MORE -- a
        # 36-byte key share still contains the right 32 bytes as a prefix. A mutation of
        # crypto/tls_handshake.kr that reported the wrong share length survived exactly that
        # way, and the code was innocent: the comparison was.
        printf '%s' "$SHOUT" | grep -qxF "sha512 ${sname%:}: $shex" || shbad="$shbad ${sname%:}"
    done < "$DIR/build-net/sha512_ref.txt"
    rowset_check "sha512" "sha512" "$DIR/build-net/sha512_ref.txt" "$SHOUT"
    n="$(wc -l < "$DIR/build-net/sha512_ref.txt")"
    if [ -z "$shbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n SHA-512 digests match (incl. padding boundaries)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: SHA-512 differs:$shbad"
    fi
    if printf '%s' "$SHOUT" | grep -qF "SHA512TEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every SHA-512 vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: sha512test did not finish"
    fi
    powered_off "sha512test session" "$SHOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the SHA-512 reference is unavailable"
fi

# The 88 constants are DERIVED from cube and square roots of the first 80 primes,
# not transcribed. This checks the file still matches the derivation, so a typo in a
# 64-bit literal cannot drift in unnoticed.
#
# RUN FROM `/`, deliberately. This row passed locally and failed in CI on the same tree for
# three commits, because the tool opened "crypto/sha512.kr" relative to the CALLER's directory
# -- fine from the tree root, a FileNotFoundError from anywhere else, and back then CI
# invoked the gate from one level up. The tree has since been promoted to the repository
# root, so the two directories are the same one and the original bug would no longer show
# itself. That is a reason to keep this row hostile, not to relax it: a tool that silently
# depends on the caller's directory turns the gate into a measurement of where it was
# invoked, so this one is still invoked from the one directory that has nothing in it.
if (cd / && python3 "$DIR/tools/gen_sha512_consts.py" --check) >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: all 88 SHA-512 constants match their derivation"
else
    FAIL=$((FAIL+1)); echo "  FAIL: SHA-512 constants differ from the derivation"
fi

# @naked BINDS TO THE NEXT FUNCTION, and a declaration inserted between the
# attribute and the function it was written for silently steals it. That cost a
# hung handset: svc_trampoline lost its @naked, got a compiler prologue under a
# hand-written frame, and the phone took a PC alignment fault on the first
# program it launched. The arm64 witness catches it too -- nine rows, including
# caller-frame-intact -- but only after a QEMU boot, and only on the half of the
# tree that runs there. The same edit had been made in the x86 half and was
# sitting undetected; this check found it in under a second.
NAKED_OUT="$(python3 "$DIR/tools/check_naked.py" 2>&1)"
if [ $? -eq 0 ]; then
    PASS=$((PASS+1)); echo "$NAKED_OUT"
else
    FAIL=$((FAIL+1)); echo "$NAKED_OUT"
fi

# THE WHOLE CLASS, not just the instance above. Any tool the gate invokes may be run from a
# directory it did not choose, so a bare relative open() is a latent CI-only failure. This is
# a grep rather than an execution because it costs nothing and covers tools whose check modes
# have side effects.
TOOLBAD="$(grep -ln 'open("[a-z]' "$DIR"/tools/*.py 2>/dev/null | while read -r f; do
    grep -q '__file__' "$f" || printf '%s ' "$(basename "$f")"
done)"
if [ -z "$TOOLBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: no tool opens a path relative to the caller's directory"
else
    FAIL=$((FAIL+1)); echo "  FAIL: tools depend on the caller's directory: $TOOLBAD"
fi

# THE ERROR REGISTRY, which had no gate at all -- and it showed. "Next free code" pointed at
# 211 while 211 through 226 were in use, so anyone following it would have collided with a
# live code: the exact failure the registry exists to prevent, in the field that exists to
# prevent it. The check compares the table against every `static uint64 E_* = N` in the tree,
# so a code raised by the kernel and documented nowhere is a failing row rather than a
# discovery someone makes later.
# THE BLOB ADDRESSES ARE WRITTEN TWICE AND NOTHING COMPARED THEM. The build
# script PLACES each blob at its own constant and the driver LOOKS for it at
# another, in another file and another language, with a comment in each saying
# they must agree. A disagreement is silent in the worst way: the image builds,
# the handset boots, and the feature that reads the blob finds zeros. For the
# touch firmware that is a phone with no touch and no error anywhere.
#
# It stopped being hypothetical on 2026-09-25: the kernel grew past the touch
# firmware's slot, the build script refused, and moving the address meant
# editing two files that only a comment held together.
#
# DERIVED FROM BOTH SIDES, so this cannot be satisfied by editing a list here.
# READ OUT OF THE BUILD SCRIPT'S OWN SLOT TABLE, not a copy of it kept here.
# Each SLOTS entry is ADDRESS:CONSTANT:FILE:KIND:PATH, so the address, the name
# of the kernel constant it must equal and the file that defines it all travel
# together and this row derives the pairing rather than restating it. Adding a
# sixth blob is then covered the moment it is added.
#
# The build script checks the same thing before it builds. This row exists
# because a build runs when somebody is making an image and a gate runs on
# every change, including the one that moves a constant without rebuilding.
BLOBMISS=""
BLOBN=0
while IFS= read -r slot; do
    slot="${slot%\"}"; slot="${slot#*\"}"
    addr="${slot%%:*}"; rest="${slot#*:}"
    krname="${rest%%:*}"; rest="${rest#*:}"
    krfile="${rest%%:*}"
    [ -n "$krname" ] || continue
    BLOBN=$((BLOBN+1))
    # `_` separators are legal in the KernRift literal, so both sides are
    # normalised before they are compared.
    a="$(printf '%s' "$addr" | tr -d '_')"
    krval="$(sed -n "s/^static uint64 $krname *= *\(0x[0-9A-Fa-f_]*\).*/\1/p" "$DIR/$krfile" | head -1 | tr -d '_')"
    if [ -z "$krval" ]; then
        BLOBMISS="$BLOBMISS $krname(not in $krfile)"
    elif [ "$(printf '%d' "$a")" != "$(printf '%d' "$krval")" ]; then
        BLOBMISS="$BLOBMISS $krname=$a/kernel=$krval"
    fi
done < <(sed -n '/^SLOTS=(/,/^)/p' "$DIR/tools/build-begonia-boot.sh" | grep '^    "0x')
# A table that stopped being found would leave this row green with nothing
# compared, which is the one way a check like this fails silently.
if [ "$BLOBN" -lt 5 ]; then
    BLOBMISS="$BLOBMISS (only $BLOBN slots parsed, expected at least 5)"
fi
if [ -z "$BLOBMISS" ]; then
    PASS=$((PASS+1)); echo "  PASS: every blob address agrees between the build script and the kernel"
else
    FAIL=$((FAIL+1)); echo "  FAIL: blob addresses disagree:$BLOBMISS"
fi

if python3 "$DIR/tools/check_errors.py" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: the error registry matches the codes the tree raises"
else
    FAIL=$((FAIL+1)); echo "  FAIL: $(python3 "$DIR/tools/check_errors.py" 2>&1 | sed -n '2p')"
fi
# THE STATUS COLUMN, which check_errors.py does not read at all. It compares
# numbers and constants; whether a row marked `live` has anyone raising it is a
# claim in prose, and prose rots. It rotted here: code 239 shipped as `live`
# with no raise site while the section below the table asserted, in so many
# words, that no row was live in name only.
#
# The rule this pins is the cheap half and the one that decays: a row marked
# `silent` must be TRACKED, by number, in "Outstanding work implied by this
# table". A code parked as silent and forgotten is indistinguishable from one
# nobody ever wired up, which is the whole reason that section exists.
#
# WHAT IT DOES NOT PIN, said plainly so nobody reads more into a green row than
# it earns: it cannot tell a `live` row that has a raise site from one that does
# not. Mark every silent row `live` and this passes with an empty set. Catching
# that needs the tree searched for an actual raise per row, which is real work
# and is not done anywhere yet -- 239 is currently kept honest by hand.
#
# AND IT IS NOW PASSING OVER AN EMPTY SET: 239 flipped to `live` when the event
# ring landed and rec_init started raising it, and no row is marked `silent` any
# more. That is the limitation above arriving in practice rather than a new one.
# The row still earns its place -- it fails the moment anyone parks a code as
# silent without tracking it -- but a green here proves nothing about 239 in
# particular.
#
# 239 ITSELF IS NO LONGER ON ANYONE'S HONOUR. It used to be exercised only by
# hand -- scribble the magic, warm reset, read `rec tail` -- and by no row in
# this file. The four-boot capture in "the event ring survives a warm reset"
# now does exactly that with `rec clobber`, and reads the event back on the
# boot after. This paragraph is the pointer; that row is the proof.
SILENT_ROWS="$(grep -oE '^\| [0-9]+ \|.*\| silent \|$' "$DIR/docs/ERRORS.md" | grep -oE '^\| [0-9]+' | grep -oE '[0-9]+' | sort -un)"
OUTSTANDING="$(sed -n '/^## Outstanding work implied by this table/,$p' "$DIR/docs/ERRORS.md")"
SILENT_UNTRACKED=""
for sc in $SILENT_ROWS; do
    # STRUCK ENTRIES DO NOT COUNT. Completed items stay in the section as
    # ~~**20** (...)~~ history, so without this filter a silent row that reused
    # a retired number would match its own obituary and report as tracked.
    printf '%s' "$OUTSTANDING" | grep -v '~~' | grep -qE "\*\*$sc\*\*" || SILENT_UNTRACKED="$SILENT_UNTRACKED $sc"
done
if [ -z "$SILENT_UNTRACKED" ]; then
    PASS=$((PASS+1)); echo "  PASS: every silent row is tracked as outstanding work ($(printf '%s' "${SILENT_ROWS:-none}" | tr '\n' ' '))"
else
    FAIL=$((FAIL+1)); echo "  FAIL: silent rows nobody is tracking:$SILENT_UNTRACKED"
fi

# EVERY MUTATION ANCHOR MUST MATCH ITS TARGET EXACTLY ONCE. The campaigns apply a mutant with
# replace(old, new, 1), so an anchor matching twice mutates whichever copy comes first, and
# adding a function earlier in that file silently moves the mutant somewhere it was never
# about. Adding bn_add to crypto/bignum.kr did exactly that to two long-standing mutants, which
# then reported as survivors while pointing at the wrong code. Three others in mutate_tlsconn
# had matched NOTHING since the multi-algorithm dispatch landed.
#
# The campaigns refuse an ambiguous anchor at runtime now, but one takes half an hour and
# this takes a second, so the drift is caught between runs rather than during one.
# THE TWO PLACES `rec` DOCUMENTS ITSELF, which had already drifted apart. `help`
# said `rec [tail|mark]` while the usage line said `rec [tail|last|mark]`: `last`
# was added to one and not the other, and nothing compared them, so the drift
# was invisible until someone read both. A subcommand that exists and is not in
# `help` is a feature nobody finds; one in `help` that does not exist is a lie.
#
# COMPARED AT SOURCE LEVEL rather than by driving the shell, because the usage
# line only prints on a bad argument and putting a deliberate error in the
# session to read it back is a worse trade than a grep. Both sides must be
# FOUND, or a rename makes the comparison vacuous by leaving two empty strings
# equal to each other.
# The character class admits a SPACE as well, because `clobber yes` is one
# subcommand spelled in two words -- it takes an explicit confirm. Without the
# space the extraction returns empty, which this row's own found-check then
# reports rather than comparing two empty strings and passing.
# GREEDY TO THE LAST BRACKET, because a subcommand may carry its own: `rec tail
# [N]` nests one inside the list, and a character class stops at the first `]`,
# extracting nothing. This row's found-check then reports that rather than
# comparing two empty strings -- which is how it caught the change, for the
# third time. It has now caught every edit to these two strings.
RECHELP="$(sed -n 's/^ *putsn("  rec \(\[.*\]\).*/\1/p' "$SRC" | head -1)"
RECUSE="$(sed -n 's/^ *sh_usage("rec \(\[.*\]\)").*/\1/p' "$SRC" | head -1)"
if [ -z "$RECHELP" ] || [ -z "$RECUSE" ]; then
    FAIL=$((FAIL+1))
    echo "  FAIL: could not find both 'rec' usage forms in kernel.kr"
    echo "        (help='$RECHELP' usage='$RECUSE') -- if either was reworded,"
    echo "        update this check, or the two will drift again unwatched"
elif [ "$RECHELP" = "$RECUSE" ]; then
    PASS=$((PASS+1)); echo "  PASS: help and the usage line agree on rec's subcommands ($RECHELP)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: help says 'rec $RECHELP' and the usage line says 'rec $RECUSE'"
fi

# EVERY DISPATCHABLE COMMAND MUST SURVIVE BEING CALLED WRONG.
#
# Fifty-one commands take arguments and most are only ever typed correctly, by a
# gate row written alongside them. The failure this guards is the ordinary one:
# a command that dereferences an argument it did not get, or parses one it did
# not expect, and takes the machine down with it. Nothing else in this file runs
# them all.
#
# TWO PASSES AND TWO SENTINELS. The first gives every command no arguments, the
# second gives each one junk -- an over-long hex number, a negative, and a
# format specifier. A sentinel `echo` after each pass is the whole assertion: if
# any command killed the shell, the echo never runs and its line is absent.
#
# The destructive and the slow are excluded BY NAME and the list says why:
# poweroff/halt/reboot end the session, ring3hang/ring3spin/ring3busy are
# designed to run long, and the *test suites are minutes of work already covered
# by their own rows.
SMOKECMDS="$(grep -oP 'cstr_eq\(cmd, "\K[a-z0-9_-]+' "$SRC" | sort -u \
    | grep -vE '^(poweroff|halt|reboot|ring3hang|ring3spin|ring3busy)$' | grep -v 'test$')"
SMOKEN="$(printf '%s\n' "$SMOKECMDS" | grep -c .)"
SMOKEOUT="$({ printf '\n'
    printf '%s\n' "$SMOKECMDS"
    printf 'echo SENTINEL_NOARGS\n'
    printf '%s 0xFFFFFFFFFFFFFFFF -1 %%s\n' $SMOKECMDS
    printf 'echo SENTINEL_JUNK\npoweroff\n'; } \
    | timeout 250 qemu-system-x86_64 -m 1024 -no-reboot -display none -serial stdio \
        -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if [ "${SMOKEN:-0}" -lt 30 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: only ${SMOKEN:-0} commands to smoke -- the extraction broke"
elif printf '%s' "$SMOKEOUT" | grep -q 'SENTINEL_NOARGS'; then
    PASS=$((PASS+1)); echo "  PASS: all $SMOKEN commands survive being called with no arguments"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the shell died partway through the no-argument pass"
    printf '%s' "$SMOKEOUT" | tail -6 | sed 's/^/      /'
fi
if printf '%s' "$SMOKEOUT" | grep -q 'SENTINEL_JUNK'; then
    PASS=$((PASS+1)); echo "  PASS: and all $SMOKEN survive junk arguments"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the shell died partway through the junk-argument pass"
    printf '%s' "$SMOKEOUT" | tail -6 | sed 's/^/      /'
fi

# EVERY DISPATCHABLE COMMAND MUST BE DISCOVERABLE.
#
# `help` listed forty commands while the shell answered ninety-five: `run`,
# `insmod`, `crypt`, `modkey` and half the self-tests could only be found by
# reading kernel.kr. That is a documentation bug with a structural fix -- the
# dispatcher is a single form, `cstr_eq(cmd, "...")`, so the set of commands can
# be extracted and compared against what `help` actually prints.
#
# NO EXCLUSION LIST, DELIBERATELY. A list of "commands that need not appear"
# would be the thing that rots: entries outlive the commands they name and
# nobody notices. Requiring ALL of them means adding a command forces a decision
# about how a user is meant to find it, which is the point.
HELPOUT="$(printf '\nhelp\npoweroff\n' | timeout 30 qemu-system-x86_64 -m 1024 \
    -no-reboot -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g')"
HELPMISS="$(printf '%s' "$HELPOUT" | python3 -c '
import re, sys
help_txt = sys.stdin.read()
src = open("'"$SRC"'").read()
names = set(re.findall(r"cstr_eq\(cmd, \"([a-z0-9_-]+)\"", src))
missing = [n for n in sorted(names)
           if not re.search(r"(?<![a-z0-9_-])" + re.escape(n) + r"(?![a-z0-9_-])", help_txt)]
print(" ".join(missing))
print(len(names))
')"
HELPN="$(printf '%s' "$HELPMISS" | tail -1)"
HELPMISS="$(printf '%s' "$HELPMISS" | head -1)"
if [ -z "$HELPN" ] || [ "$HELPN" -lt 50 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: only ${HELPN:-0} commands found in the dispatcher -- the extraction broke"
elif [ -z "$HELPMISS" ]; then
    PASS=$((PASS+1)); echo "  PASS: all $HELPN dispatchable commands appear in help"
else
    FAIL=$((FAIL+1)); echo "  FAIL: dispatchable but absent from help:$HELPMISS"
fi

# THE SAME INVARIANT FOR THE HANDSET SHELL, checked from source rather than from
# a boot -- begonia.kr is an arm64 image this gate cannot run, and the property
# is structural anyway: both the dispatcher and the help text live in that one
# file, so comparing them needs no hardware. Twelve commands were dispatchable
# and undocumented when this row was written, including insmod/lsmod/rmmod and
# every diagnostic added for the power-path work.
BEGSRC="$DIR/boards/begonia/begonia.kr"
BEGMISS="$(python3 -c '
import re, sys
src = open(sys.argv[1]).read()
names = sorted(set(re.findall(r"cstr_eq\(p, \"([a-z0-9_-]+)\"", src)))
m = re.search(r"fn beg_sh_help\(\).*?\n\}", src, re.S)
if not m:
    print("HELPFN-MISSING"); print(0); raise SystemExit
h = m.group(0)
print(" ".join(n for n in names
                if not re.search(r"(?<![a-z0-9_-])" + re.escape(n) + r"(?![a-z0-9_-])", h)))
print(len(names))
' "$BEGSRC")"
BEGN="$(printf '%s' "$BEGMISS" | tail -1)"
BEGMISS="$(printf '%s' "$BEGMISS" | head -1)"
if [ "$BEGMISS" = "HELPFN-MISSING" ] || [ -z "$BEGN" ] || [ "$BEGN" -lt 50 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: could not read begonia's dispatcher/help (${BEGN:-0} commands)"
elif [ -z "$BEGMISS" ]; then
    PASS=$((PASS+1)); echo "  PASS: all $BEGN handset commands appear in its help"
else
    FAIL=$((FAIL+1)); echo "  FAIL: dispatchable on the handset but absent from its help:$BEGMISS"
fi

# THE HANDSET HAS NO disctest. The x86_64 stand-in must never ship in the begonia
# image (the phone answers discovery only while its real server is up). Checked
# as an IDENTIFIER with strings and comments blanked, so printed text cannot
# satisfy or trip it.
if python3 -I - "$BEGSRC" <<'PYEOF'
import re, sys
s = open(sys.argv[1]).read()
out, i, n = [], 0, len(s)
while i < n:
    c = s[i]
    if c == '/' and s[i+1:i+2] == '/':
        j = s.find('\n', i); j = n if j < 0 else j
        out.append(' ' * (j - i)); i = j
    elif c == '"':
        j = i + 1
        while j < n and s[j] != '"':
            j += 2 if s[j] == '\\' else 1
        out.append('"' + ' ' * (j - i - 1) + '"'); i = j + 1
    else:
        out.append(c); i += 1
sys.exit(1 if re.search(r"\bcmd_disctest\b", ''.join(out)) else 0)
PYEOF
then
    PASS=$((PASS+1)); echo "  PASS: the begonia source does not contain cmd_disctest"
else
    FAIL=$((FAIL+1)); echo "  FAIL: boards/begonia/begonia.kr contains cmd_disctest (the x86_64 test stand-in)"
fi

# THE ERROR REGISTRY IS CHECKED AGAINST THE SOURCE, not trusted.
#
# docs/ERRORS.md's first rule is "every distinct failure has its own number", and
# rule 3 is that a number is permanent and never repointed at a different
# condition. Both are properties of the PAIR (docs, source) and neither is
# checkable by reading one of them. A code added without an entry, a number reused
# for a second name, a name moved to a different number, or a code marked RETIRED
# that something starts raising again are all silent today -- and this registry is
# how anyone turns a number printed on a phone screen back into a cause.
#
# ONLY CANONICAL DEFINITIONS COUNT: `static uint64 E_NAME = <number>`. A looser
# grep for E_[A-Z_]+ finds RSA exponent VARIABLES in tests/rsatest.kr and comments
# naming codes that were removed, which is how a first attempt produced six false
# positives.
#
# THE SAME NAME IN SEVERAL FILES IS NORMAL. KernRift has no cross-file statics
# without an import, so a shared code is redefined per entry -- 131 definition
# lines for 77 distinct names. What is checked is that every definition of one name
# agrees on the number.
ERROUT="$(python3 "$DIR/tools/errreg_check.py" "$DIR")"
ERRN="$(printf '%s' "$ERROUT" | tail -1)"
ERRBAD="$(printf '%s' "$ERROUT" | head -1)"
if [ -z "$ERRN" ] || [ "$ERRN" -lt 50 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: could not read the error registry (${ERRN:-0} codes found)"
elif [ -z "$ERRBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: all $ERRN error codes agree with docs/ERRORS.md"
else
    FAIL=$((FAIL+1)); echo "  FAIL: error codes disagree with docs/ERRORS.md: $ERRBAD"
fi

# THE HANDSET'S HEALTH HOOKS, from source for the same reason as the two blocks
# around it: begonia.kr is an arm64 image this gate cannot boot, and these are
# properties of WHERE code sits rather than of what it computes.
#
# The first two are one rule seen from both ends. kstage_arrived() and
# begonia_boot_attempts_set(0) used to run just before the main loop, on the
# grounds that a shell about to print its prompt means the boot worked. It does
# not: at that point not one check has been evaluated, so a jumped kernel that
# came up alive and broken -- which is what two of seven swaps did on
# 2026-09-20/21 -- cleared the latch and the counter on its way to being
# broken, and the flashed kernel it left behind had nothing to read. They live
# in hl_board_verdict now, which runs once, when every check has resolved, and
# never on BAD. So: both calls inside that function, and neither of them
# between kstage_autoboot() and the main loop.
#
# The third has no other way to be checked. With no tick, no deadline can pass,
# so nothing resolves, no verdict arrives, and the two clears above never run
# -- every such boot would leave the boot-attempt counter raised and the third
# would land in fastboot. hl_start(0) is what tells core/health.kr to call an
# undecidable check UNKNOWN at once instead. No handset boot lacks a clock, so
# a runtime test would mean breaking the phone's timer on purpose.
echo "=== the handset's health hooks ==="
HLOUT="$(python3 - "$BEGSRC" "$DIR/boards/begonia/board_begonia.kr" "$DIR/boards/begonia/mtu3.kr" "$DIR/tools/begonia-swap.sh" "$DIR/boards/begonia/fallback.kr" "$DIR/boards/begonia/link_wifi.kr" "$DIR/arch/arm64/mmu_arm64.kr" "$DIR/net/arsh_srv.kr" <<'PYEOF'
import re, sys

src = open(sys.argv[1]).read()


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


bare = strip(src)
# THE SECOND SOURCE, AND WHY THERE IS ONE. The watchdog custody gate lives in
# board_begonia.kr, not here: that file imports nothing, because test-arm64.sh
# compiles every standalone importer of it on its own and one of them
# (begonia_r1probe.kr) has no record, no journal and no health module in its
# world. The gate is therefore split across two files by construction -- the
# state and the decision there, the report and the milestones here -- and a rule
# that could only read one of them could not see the feature at all.
board = strip(open(sys.argv[2]).read())
# THE THIRD SOURCE. The USB controller driver is its own file, and the two rules
# below are about the one register write that makes a kexec'd kernel start from
# the same controller state a flashed one does. Reading it here rather than in a
# separate block keeps the boot-handoff rules together: what beg_kexec hands
# over and what mtu3 leaves behind are one story.
mtu3 = strip(open(sys.argv[3]).read())
# THE FIFTH SOURCE: the fallback chain is its own file for the same reason the
# rules about it are their own block -- every piece of it decides whether the
# next boot happens at all.
fbsrc = strip(open(sys.argv[5]).read())
# THE SIXTH SOURCE: the receive path's own stage timers. They are here rather
# than in a block of their own because they are a handset-only instrument --
# no desktop target has a radio, so nothing but a source rule can hold them --
# and because what they measure is the same question the watchdog rules ask
# from the other end: where does this phone's time actually go.
lwsrc = strip(open(sys.argv[6]).read())


def mlw(name):
    i = lwsrc.find('fn ' + name + '(')
    if i < 0:
        return ''
    ob = lwsrc.find('{', i)
    d = 0
    for k in range(ob, len(lwsrc)):
        if lwsrc[k] == '{':
            d += 1
        elif lwsrc[k] == '}':
            d -= 1
            if d == 0:
                return lwsrc[ob:k + 1]
    return ''


def mfb(name):
    i = fbsrc.find('fn ' + name + '(')
    if i < 0:
        return ''
    ob = fbsrc.find('{', i)
    d = 0
    for k in range(ob, len(fbsrc)):
        if fbsrc[k] == '{':
            d += 1
        elif fbsrc[k] == '}':
            d -= 1
            if d == 0:
                return fbsrc[ob:k + 1]
    return ''


def mfn(name):
    i = mtu3.find('fn ' + name + '(')
    if i < 0:
        return ''
    ob = mtu3.find('{', i)
    d = 0
    for k in range(ob, len(mtu3)):
        if mtu3[k] == '{':
            d += 1
        elif mtu3[k] == '}':
            d -= 1
            if d == 0:
                return mtu3[ob:k + 1]
    return ''


def block(ob):
    d = 0
    for k in range(ob, len(bare)):
        if bare[k] == '{':
            d += 1
        elif bare[k] == '}':
            d -= 1
            if d == 0:
                return ob, k + 1
    return None


def fn(name):
    m = re.search(r'^fn ' + re.escape(name) + r'\(', bare, re.M)
    if not m:
        return None
    return block(bare.index('{', m.end()))


def fn_in(text, name):
    """`fn` again, against any stripped source -- board_begonia.kr has its own."""
    m = re.search(r'^fn ' + re.escape(name) + r'\(', text, re.M)
    if not m:
        return None
    ob, d = text.index('{', m.end()), 0
    for k in range(ob, len(text)):
        if text[k] == '{':
            d += 1
        elif text[k] == '}':
            d -= 1
            if d == 0:
                return ob, k + 1
    return None


def span(s, i):
    """The brace block that opens at or after index i in s, as (open, close)."""
    if i < 0 or '{' not in s[i:]:
        return -1, -1
    ob, d = s.index('{', i), 0
    for k in range(ob, len(s)):
        if s[k] == '{':
            d += 1
        elif s[k] == '}':
            d -= 1
            if d == 0:
                return ob, k
    return ob, -1


def leaves(body):
    """True if `body` -- a block's CONTENTS, braces excluded -- leaves at its
    OWN statement level. A `return` nested one level deeper is a CONDITIONAL
    exit and does not count: the branch can still fall through past it, which
    is the whole difference between the two rules that use this."""
    d, i, n = 0, 0, len(body)
    while i < n:
        c = body[i]
        if c == '{':
            d += 1
        elif c == '}':
            d -= 1
        elif d == 0 and body.startswith('return', i) \
                and (i == 0 or not (body[i - 1].isalnum() or body[i - 1] == '_')) \
                and (i + 6 >= n or not (body[i + 6].isalnum() or body[i + 6] == '_')):
            return True
        i += 1
    return False


def say(ok, text):
    print(('PASS ' if ok else 'FAIL ') + text)


v = fn('hl_board_verdict')
vb = bare[v[0]:v[1]] if v else ''
say(v is not None and 'kstage_arrived()' in vb and 'begonia_boot_attempts_set(0)' in vb,
    'the verdict clears the kstage latch and the boot-attempt counter')

m = fn('main')
tail = None
if m is not None:
    k = bare.find('kstage_autoboot()', m[0], m[1])
    # The MAIN LOOP's `while 1 {`, which is the first one after the loader --
    # main has an earlier `while 1 { }` on the watchdog's give-up path.
    w = bare.find('while 1 {', k, m[1]) if k >= 0 else -1
    if 0 <= k < w:
        tail = bare[k:w]
say(tail is not None and 'kstage_arrived()' not in tail
    and 'begonia_boot_attempts_set(' not in tail,
    'neither clear runs at shell start any more')

say('if beg_clock_ok() == 0 { hl_start(0) } else { hl_start(BEG_HL_HZ) }' in bare
    and bare.count('hl_start(') == 2,
    'a boot with no tick starts the check table with no deadlines')

# THE STALE-CACHE WITNESS IS A THREE-LINE SEQUENCE AND THE ORDER IS THE TEST.
# beg_hlog_put keeps its RAM shadow only while beg_hl_mmu_on is 0, and
# mmu_activate() is the SCTLR write -- so the flag must be set AFTER that call,
# or the last pre-MMU tag is left out of the shadow and the compare fails on
# every healthy boot. And it must be set BEFORE the KX MMOK put, because that
# put cleans the cache lines the compare exists to read back stale. There is no
# runtime test for this: a boot where the order is wrong is a boot that reports
# a DRAM fault it does not have, and the handset is the only machine that can
# have the fault at all.
ok = False
if m is not None:
    a = bare.find('mmu_activate()', m[0], m[1])
    b = bare.find('beg_hlog_put(0x4B58204D4D4F4B)', m[0], m[1])   # the "KX MMOK" tag
    if 0 <= a < b:
        seq = bare[a:b]
        ok = ('beg_hl_mmu_on = 1' in seq and 'beg_hl_stale_check()' in seq
              and seq.index('beg_hl_mmu_on = 1') < seq.index('beg_hl_stale_check()')
              and 'beg_hlog_put(' not in seq)
say(ok, 'the stale-cache witness runs between mmu_activate() and the next log tag')

# THE RATE WINDOW IS BOUNDED BY ITS OWN UNKNOWN, one second before the module's
# 12 s deadline could turn it into a FAIL. An early command RESTARTS the window
# (the swap tool types `version` at once), so without this the restart could
# push the window past the deadline and a healthy, fast boot would be judged
# BAD -- and BAD is what resets a jumped kernel. Same shape as the USB check's
# 19 s rule. Unreachable from a gate that cannot boot this image.
r = fn('beg_hl_eval_rate')
rb = bare[r[0]:r[1]] if r else ''
say(r is not None and 'sys_ticks() - beg_hl_t0 >= 11 * BEG_HL_HZ' in rb
    and 'return HL_UNKNOWN' in rb,
    'an unfinished rate window is UNKNOWN at 11 s, before its deadline')

# THE NEXT TWO ARE THE PLAN'S OWN FALLBACKS, and they are here because the two
# runtime mutants they stand in for cannot be run: the handset that was to run
# them came up alive and broken on the swap that carried this code, which is the
# very state this plan exists to catch.
#
# The USB check must look at DTR BEFORE it can pass. A phone booted with no host
# attached has an untouched TX ring, so an eval that reached its PASS arms
# without asking whether anything is even listening would report a carrying
# cable on a phone with no cable in it -- and then the check proves nothing on
# every boot, including the broken ones.
#
# AND MENTIONING DTR IS NOT ENOUGH, which was measured rather than assumed: the
# first version of this row only required `usb_cdc_attached()` to appear before
# the first `return HL_PASS`, and the reviewer wrote the real mutant-7 behaviour
# -- `if usb_cdc_attached() == 0 { return HL_PASS }` -- and the row stayed
# GREEN. The DTR test was still there, still first, and the check passed with no
# host in the room. So the branch itself is the test: whatever the eval does
# when nothing is attached, it must not be to pass.
#
# AND "NO PASS INSIDE" IS STILL NOT ENOUGH, which is the same lesson a third
# time. A branch that merely does something else and then FALLS THROUGH lands on
# the code below it, and the code below it passes: the reviewer wrote
# `if usb_cdc_attached() == 0 { beg_usb_c0 = 0  beg_usb_c0_set = 1 }` -- no
# HL_PASS anywhere inside it -- and the eval returned HL_PASS with no host,
# which is mutant 7 again in a third spelling. So the branch must LEAVE, and
# leave unconditionally: `leaves` reads the branch's own statement level, so a
# `return` buried one `if` deeper does not count as an exit.
u = fn('beg_hl_eval_usb')
ub = bare[u[0]:u[1]] if u else ''
ok = False
if u is not None and 'usb_cdc_attached()' in ub and 'return HL_PASS' in ub:
    ob, cb = span(ub, ub.find('if usb_cdc_attached() == 0 {'))
    ok = (ub.index('usb_cdc_attached()') < ub.index('return HL_PASS')
          and cb > 0 and 'HL_PASS' not in ub[ob + 1:cb] and leaves(ub[ob + 1:cb]))
say(ok, 'the USB check asks whether a host is attached before it can pass, '
        'and the no-host branch leaves without passing')

# And the early-command restart has to actually MOVE the window's start. `version`
# is typed by the swap tool the moment the console node appears; a restart that
# forgot t0 would leave the window running from the shell's first tick, which is
# indistinguishable from no hook at all on a fast boot and only shows up as a
# resolution tick a few tens of ticks out.
#
# AND BOTH GUARDS' POLARITY IS PART OF THE ROW, for the same measured reason as
# the one above: the reviewer flipped the first to `if beg_rate_open != 0
# { return }`, which leaves both assignments sitting there unreachable, and the
# row stayed GREEN. An assignment that cannot run restarts nothing -- and the
# row that pinned only the FIRST guard could be beaten the same way by flipping
# the SECOND, `if beg_hz != 0 { return }`, which on a board where beg_hz is
# always non-zero is every bit as dead. Pin both, and pin them ahead of the
# assignments, because a guard that runs after the restart has not guarded it.
e = fn('beg_rate_cmd_end')
eb = bare[e[0]:e[1]] if e else ''
say(e is not None and 'if beg_rate_open == 0 { return }' in eb
    and 'beg_rate_open != 0' not in eb
    and 'if beg_hz == 0 { return }' in eb and 'beg_hz != 0' not in eb
    and 'beg_rate_t0 = rdtsc()' in eb and 'beg_rate_l0 = beg_loops' in eb
    and eb.index('if beg_rate_open == 0 { return }') < eb.index('beg_rate_t0 = rdtsc()')
    and eb.index('if beg_hz == 0 { return }') < eb.index('beg_rate_t0 = rdtsc()'),
    'an early command restarts the rate window instead of ending it')

# AND THE OTHER HALF OF THE PAIR, whose body was checked by NOTHING -- the rule
# below only ever asked that the CALL sites existed. Emptying beg_rate_cmd_begin
# leaves both hooks in place, every gate green, and the early close gone: a
# command typed after a full second has elapsed would no longer close the
# window, so `rate` stays PENDING until its 12 s deadline turns it into a FAIL
# on a phone that is answering commands perfectly. The elapsed test is the part
# that carries the meaning, so it is pinned by its text and required to come
# before the close -- a close that runs first closes every window, including the
# quarter-second one the swap tool's `version` produces.
g0 = fn('beg_rate_cmd_begin')
gb = bare[g0[0]:g0[1]] if g0 else ''
say(g0 is not None and 'if beg_rate_open == 0 { return }' in gb
    and 'if beg_hz == 0 { return }' in gb
    and 'if rdtsc() - beg_rate_t0 < beg_hz { return }' in gb
    and 'beg_rate_close()' in gb
    and gb.index('if rdtsc() - beg_rate_t0 < beg_hz { return }') < gb.index('beg_rate_close()'),
    'a command closes the rate window early only once a full second has run')

# BOTH HOOKS, ROUND BOTH CALL SITES, AND THERE ARE EXACTLY TWO. All four lines
# could be deleted with every gate green -- the plan's mutant 8 was the only
# thing that would have noticed, and it needs a handset. Without them the
# window is never restarted and never closed early, so a swapped boot measures
# the few hundred milliseconds it spent enumerating and a healthy phone can be
# judged BAD. They are deliberately NOT inside beg_sh_exec (it returns from a
# hundred places), which is exactly why the call sites have to be checked.
#
# THE CONSTRAINT IS "NOTHING EXECUTABLE BETWEEN THEM", NOT "ON ITS OWN LINE",
# and the first version of this row could not tell the two apart: it compared
# whole stripped lines, so `beg_rate_cmd_begin()  uint64 wd = beg_sh_exec(...)`
# -- legal KernRift, and how this very file already spells a guard and its body
# on one line -- reddened the row for a reformat that changed no behaviour. A
# false-red in a structural gate is not harmless: it teaches whoever meets it
# that the row is noise, and the next real regression reads the same. So the
# match is on the TEXT between the anchors rather than on the lines: `bare` has
# already blanked comments, \s* absorbs any layout, and the one thing allowed to
# sit between the opening hook and the call is the call's own assignment target
# (`uint64 wd = `), which is part of the same statement. Anything else -- a
# second call, a store -- fails the match, and that is the half the loosening
# had to keep.
ARG = r'\((?:[^()]|\([^()]*\))*\)'
# NESTED SELF-CALLS ARE EXCLUDED, and they have to be. `wifi auto` drives the
# dispatcher with the same strings an operator types -- fourteen of them, from
# inside beg_sh_exec itself -- and every one of those is already covered by the
# bracket around the OUTER call that got there. What this rule is about is the
# two places command execution is ENTERED from the main loop, the panel session
# and the USB one; a nested call cannot escape a hook it is running inside.
#
# Counting them all would have forced fourteen redundant hook pairs, or -- far
# likelier -- the rule to be deleted as noise the first time somebody added a
# scripted command. Excluding beg_sh_exec's own body keeps the property exact.
#
# beg_rep_build IS EXCLUDED FOR THE SAME REASON, and the reason is worth saying
# because the two exclusions look like a slippery slope and are not. What this
# rule counts is entries into command execution from OUTSIDE it. beg_sh_exec's
# own body cannot escape a hook it is running inside; beg_rep_build's six calls
# are reached only through `report now` (already inside beg_sh_exec) or through
# beg_report_poll (which brackets them), so they are covered either way. The
# test for adding a name here is not "it has a lot of calls" -- it is "every
# path that reaches this function is already bracketed", and both of these are
# checked by the count below: if beg_report_poll ever lost its hooks, the count
# of BRACKETED entries would drop to three while the count of entries stayed at
# four, and this row goes red.
_se = fn('beg_sh_exec')
_rb = fn('beg_rep_build')
_ar = fn('beg_asrv_run')
_pf = fn('beg_asrv_put_finish')
cut = sorted([x for x in [_se, _rb, _ar, _pf] if x], reverse=True)
outer = bare
for lo, hi in cut:
    outer = outer[:lo] + outer[hi:]
# SEVEN ENTRIES NOW: the panel session, the USB session, the automatic join that
# fires once after boot, the diagnostic report that follows it, a command
# arriving over the network from an authenticated client, the finalise of a
# file pushed by one -- the checksum walk over the whole staging buffer, which
# is one non-iterating pass and would otherwise read as a stall -- and the
# discovery reply (disc_service_poll), whose send can wait out a 3 s ARP
# resolve for a spoofed on-link source. Those last three run inside one pass
# of the main loop; the two arsh entries are commands whose timing an
# authenticated peer controls, and the discovery reply's wait is one any host on
# the LAN that knows the public key can provoke. The join
# arrived without its hooks and this rule is what caught it -- `wifi auto`
# spends about twenty seconds downloading firmware and associating, inside a
# single pass of the main loop, which is exactly the shape the hooks exist to
# stop being read as a stalled kernel. The report has the same shape: it runs
# six commands and then pushes tens of kilobytes over TCP.
# POSITIONAL, NOT ADJACENT, and the change was forced by a correct edit. The
# rule used to require the call to sit IMMEDIATELY after beg_rate_cmd_begin(),
# optionally behind a declaration. That is a pattern, not the property: the
# report's entry grew an `if` around it -- so that the two ways report.cfg can
# fail journal different codes -- and the row went red over a bracket that was
# still perfectly correct. What the rule means is that the call happens BETWEEN
# a begin and its end, which is what this now checks, and it survives any
# rearrangement that keeps that true.
#
# THE INTERVALS ARE CHECKED FOR SANITY FIRST. Equal counts, each begin before
# its end, and no interval starting before the previous one closed -- otherwise
# a missing end would silently extend one bracket over the whole file and every
# call site would look covered.
# FOUR CALLEES, ONE INVARIANT. Neither the report nor the inbound shell enters
# the dispatcher directly -- beg_report_poll calls beg_rep_run through
# beg_rep_build, and beg_asrv_poll calls beg_asrv_run -- so counting only
# beg_sh_exec would leave both entries unchecked while the row stayed green at
# three. The first draft of this change did exactly that, and raising the
# expected count was what exposed it: the number did not move, because the call
# it was meant to count is not a beg_sh_exec at all. What the rule is about is
# long work entered from the main loop, and the fourth way in is a file push:
# beg_asrv_poll calls beg_asrv_put_finish, which walks the whole pushed image
# for its checksum -- one non-iterating main-loop pass, exactly the shape the
# hooks keep from being read as a stall.
#
# THE BODIES ARE EXCISED for the reason beg_sh_exec's is: every path that
# reaches them is already bracketed, so their inner calls cannot escape a hook
# they are running inside. The test for adding a name is not "it has a lot of
# calls" -- it is "every path that reaches this function is already bracketed",
# and the count below is what checks it: lose a hook and the covered count drops
# while the entry count does not.
ENTRY = r'(?<!fn )(?:beg_sh_exec|beg_rep_run|beg_asrv_run|beg_asrv_put_finish|disc_service_poll)\('
# `(?<!fn )` ON THE HOOKS TOO, because their own definitions live in this file
# and match their own names -- eight "begins" for seven call sites. The old
# regex never noticed: it required a begin, a call and an end in sequence, so a
# bare definition could not take part. Counting them separately does not have
# that accident to protect it.
_b = [m.start() for m in re.finditer(r'(?<!fn )beg_rate_cmd_begin\(\)', outer)]
_e = [m.start() for m in re.finditer(r'(?<!fn )beg_rate_cmd_end\(\)', outer)]
_hits = [m.start() for m in re.finditer(ENTRY, outer)]
_sane = (len(_b) == len(_e) == 7
         and all(x < y for x, y in zip(_b, _e))
         and all(_e[i] < _b[i + 1] for i in range(len(_b) - 1)))
_covered = [p for p in _hits if any(x < p < y for x, y in zip(_b, _e))]
# AND NOTHING INSIDE A BRACKET TOUCHES THE RATE MACHINERY. Dropping adjacency
# for position let a real mutant back in, which is how this half was found: a
# `beg_rate_close()` wedged after the hook and before the call closes the
# measurement window at the KEYSTROKE instead of at the command, and both hooks
# are still present, still round the call, still one per line. Adjacency used to
# forbid that by forbidding any statement at all -- too strong, since the report
# entry legitimately needs an `if` in there to journal two different codes.
#
# So the rule says what actually went wrong: a bracket may contain statements,
# and none of them may be another call into the rate machinery.
_inner = ''.join(outer[x:y] for x, y in zip(_b, _e))
_meddles = re.findall(r'beg_rate_(?!cmd_begin\(\))\w*\(', _inner)
say(len(_hits) == 7 and _sane and len(_covered) == 7 and not _meddles,
    'both rate hooks bracket each entry into command execution')

# NEVER ON BAD, AND THIS IS THE ONLY THING THAT CAN SAY SO. The Global
# Constraint is that both clears happen on GOOD or UNKNOWN and never on BAD --
# and the three rules around it could not see it: a reviewer hoisted both clears
# above the `if v == HV_BAD {` branch, and separately deleted that branch's
# `return`, and every one of them stayed green. The handset cannot see it
# either, and that has got WORSE rather than better: while every check answered
# UNKNOWN a BAD verdict was unreachable by construction, and now that the four
# checks are real it is reachable only on a boot that is already broken -- which
# is a symptom, not an instrument. Nothing that can be run on purpose reaches
# this branch. So the shape is the test: find the BAD block, require it to leave
# the function, and require BOTH clears to sit after its closing brace and
# NOWHERE ELSE -- not before the branch and not inside it. The "nowhere else"
# half is not pedantry: the first version of this rule only looked after the
# brace, and a mutant that ADDED a second pair of clears above the branch (the
# copy after it left in place, which is what a careless merge produces) sailed
# straight through it.
#
# AND THE RETURN HAS TO BE UNCONDITIONAL, which `'return' in inside` did not
# say. `if v == HV_BAD { ... if beg_hold_this_boot == 0 { return } }` contains a
# return, passed the old row, and lets a HELD bad boot fall out of the branch
# and run both clears -- so the one boot deliberately told not to act on its
# verdict becomes the one boot that erases the evidence for it. `leaves` reads
# the branch's own statement level for exactly that reason.
ok = False
if v is not None:
    i = vb.find('if v == HV_BAD {')
    if i >= 0:
        ob = vb.index('{', i)
        d, cb = 0, -1
        for k in range(ob, len(vb)):
            if vb[k] == '{':
                d += 1
            elif vb[k] == '}':
                d -= 1
                if d == 0:
                    cb = k
                    break
        if cb > 0:
            before, inside, after = vb[:i], vb[ob + 1:cb], vb[cb:]
            ok = (leaves(inside)
                  and 'kstage_arrived()' not in before + inside
                  and 'begonia_boot_attempts_set(' not in before + inside
                  and after.count('kstage_arrived()') == 1
                  and after.count('begonia_boot_attempts_set(0)') == 1)
say(ok, 'a BAD verdict leaves before either clear, and both clears sit after it')

# ONE WRITER OWNS THE TARGET RECORD, and it is beg_kexec. kstage_autoboot used
# to write its own beg_tgt_write(1, ...) before calling beg_kexec(1), whose go
# path then wrote beg_tgt_write(4, ...) three lines before the jump -- so `src`
# was NEVER 1 and the staged-image marker was dead code. The payload was
# identical, so nothing observable broke and no runtime row could have noticed;
# plan 5's settle step reads that byte to recognise a staged boot.
#
# AND A WRITER IS A WRITER IN WHATEVER SPELLING, which the first version of this
# row could not see: it counted `beg_tgt_write(` and nothing else, so a second
# writer spelled `beg_rec_write(beg_tgt_at(), beg_tgt_magic(), ...)` -- the
# spelling beg_drec_run itself uses, so not a hypothetical -- was invisible, and
# so were a raw `store64(beg_tgt_at() ...)` and a `beg_drec_copy(beg_tgt_at(),
# ...)` restore. All four spellings are counted now.
#
# THREE REGIONS ARE CUT OUT FIRST, each for its own reason: beg_drec_run and
# beg_drec_selftest are the self-test, which writes and restores records on
# purpose, and `fn beg_tgt_write`'s own body is where the one legitimate
# beg_rec_write(beg_tgt_at(), ...) lives -- it IS the named writer. `(?<!fn )`
# keeps the definition line itself from counting as a call. CLEARS ARE NOT
# COUNTED: beg_tgt_take consumes the record by design, and "who may erase it" is
# a different rule from "who may put one there".
dr = fn('beg_drec_run')
ds = fn('beg_drec_selftest')
tw = fn('beg_tgt_write')
# AND beg_drec_plant, WHICH IS NAMED HERE RATHER THAN PATTERN-MATCHED. It backs
# `hlrecplant`, the command that builds the stale-record case plan 4 Task 6
# Step 3 asks for -- a record naming an image that is not the one that boots.
# It cannot be a recipe instead of a command: the record page is cached, so
# hand-written words are dropped by the warm reset, and only rec_persist (which
# beg_tgt_write calls) gets them to DRAM. Excised by NAME so that the exemption
# cannot widen: a fourth writer, however it is spelled, still fails this row.
dp = fn('beg_drec_plant')
outside = bare
for reg in sorted([x for x in (dr, ds, tw, dp) if x], reverse=True):
    outside = outside[:reg[0]] + outside[reg[1]:]
kx = fn('beg_kexec')
kb = bare[kx[0]:kx[1]] if kx else ''


def writers(t):
    return (len(re.findall(r'(?<!fn )beg_tgt_write\(', t))
            + len(re.findall(r'beg_rec_write\(\s*beg_tgt_at\(\)', t))
            + len(re.findall(r'beg_drec_copy\(\s*beg_tgt_at\(\)', t))
            + len(re.findall(r'store64\(\s*beg_tgt_at\(\)', t)))


say(dr is not None and ds is not None and tw is not None and kx is not None
    and dp is not None
    and writers(outside) == 1 and writers(kb) == 1
    and writers(bare[dp[0]:dp[1]]) == 1,
    'beg_kexec is the only writer of the target record outside hlrectest '
    'and hlrecplant')

# THE RE-ENTRY GUARD, the feature its task is named for, and NOTHING could see
# it until this row: the reviewer deleted the whole `if (sc0 & 5) != 0 {` block
# out of main and test.sh, check_begonia_journal.py and the rules above all
# stayed green. Nothing can see it at runtime either -- the taken branch needs a
# kernel that hands over with the MMU or the D-cache still on, which no entry
# path on this board produces on purpose, and the whole point of the guard is
# that such a boot is already untrustworthy. So the shape is the test, and it is
# four facts, not one:
#   - the block exists, inside main, keyed on the entry SCTLR read at the top;
#   - it records the fact (beg_reentered = 1), leaves a durable tag (KX REENT)
#     and writes the BAD verdict record by hand -- the only three things that
#     are safe before bring-up, and it stashes the number it judged on;
#   - and the event is raised LATER, between the "KX ROK" tag and the
#     record-start take, which is the window the design chose and the row pins
#     both ends of it. Earlier is not a smaller bug but a silent one: rec_write
#     returns at once while rec_region is 0, so an event raised up in the guard
#     is dropped and nothing says it was. The far anchor is jr_set_boot_seq,
#     which decides what the journal calls "recovered after reset", so the
#     event cannot drift across it without the row noticing.
#
# AND THE GUARD'S INPUT IS PART OF THE GUARD, which the row did not say. `sc0`
# was pinned by name only: `uint64 sc0 = 0` compiles, keeps the block, keeps
# every rule green, and makes the condition false on every boot for ever -- a
# dead guard that reads as a live one. Dropping `beg_reentry_sctlr = sc0`
# instead leaves the guard live but blind: the event raised further down carries
# the SCTLR that made the call, and with the stash gone it carries a zero, so
# the one record that could say WHICH bit fired says nothing. So the read is
# pinned to a64_sctlr() -- the only call that answers for the level actually in
# effect -- and it has to come before the block that judges it.
ok = False
if m is not None:
    sc = bare.find('uint64 sc0 = a64_sctlr()', m[0], m[1])
    ob, cb = span(bare, bare.find('if (sc0 & 5) != 0 {', m[0], m[1]))
    rok = bare.find('beg_hlog_put(0x4B5820524F4B)', m[0], m[1])       # "KX ROK"
    ev = bare.find('rec_event(7, E_HL_REENTRY,', m[0], m[1])
    seq = bare.find('jr_set_boot_seq(rec_seq_now())', m[0], m[1])
    if cb > 0:
        g = bare[ob:cb]
        ok = ('beg_reentered = 1' in g
              and 'beg_reentry_sctlr = sc0' in g
              and 'beg_hlog_put(0x4B58205245454E54)' in g              # "KX REENT"
              and 'beg_vrd_write(HV_BAD, 0xFF)' in g
              and 0 <= sc < ob and 0 <= rok < ev < seq)
say(ok, 'the re-entry guard reads the entry SCTLR, tags, records a BAD verdict '
        'and raises its event once the record exists')

# --- WATCHDOG CUSTODY, WHICH IS FIVE FACTS ACROSS TWO FILES ------------------
#
# THE GATE ITSELF. Roughly ninety pet sites in this family are all correct and
# none of them can tell a long read from a spin: both hold the CPU and both pet.
# Custody is the difference -- inside it a pet is honoured only while a bring-up
# milestone keeps advancing -- and it has exactly one runtime test, which is
# stalling a real handset on purpose and watching it reset. That test costs a
# swap and a reboot, so the shape is what the gate reads on every run.
#
# FOUR THINGS, AND THE LAST IS THE ONE THAT MATTERS: the custody block exists
# and is keyed on wdt_custody; it measures a span against CNTFRQ and honours
# every pet when there is no timer (a gate that cannot measure its condition
# must not act on it, or a phone with a dead clock resets itself for ever); it
# reports ONCE, through the entry's hook; and the starve branch LEAVES, so the
# pet store below it is skipped. That last one is the whole feature: a branch
# that counts a withheld pet and then falls through onto
# store32(TOPRGU_RESTART, ...) has fed the dog anyway, and the phone the gate
# exists to reset runs on with a count nobody reads. `leaves` reads the branch's
# own statement level, the same way the USB and never-on-BAD rows do.
pet = fn_in(board, 'begonia_wdt_pet')
pb = board[pet[0]:pet[1]] if pet else ''
ok = False
if pet is not None:
    cob, ccb = span(pb, pb.find('if wdt_custody != 0 {'))
    if ccb > 0:
        cin, cafter = pb[cob + 1:ccb], pb[ccb:]
        sob, scb = span(cin, cin.find('if span > frq * WDT_CUSTODY_S {'))
        starve = cin[sob + 1:scb] if scb > 0 else ''
        ok = ('uint64 frq = a64_cntfrq()' in cin
              and 'if frq != 0 {' in cin and 'frq == 0' not in cin
              and 'uint64 span = a64_cntvct() - wdt_last_mark' in cin
              and scb > 0
              and 'if wdt_withheld == 0 { wdt_custody_starved(span) }' in starve
              and 'wdt_withheld = wdt_withheld + 1' in starve
              and leaves(starve)
              and 'store32(TOPRGU_RESTART' not in cin
              and pb.count('store32(TOPRGU_RESTART') == 1
              and 'store32(TOPRGU_RESTART' in cafter)
say(ok, 'a pet is withheld, and the gate leaves before the pet store, '
        'when no milestone advanced for 30 s')

# BOTH ENDS OF CUSTODY, AND BOTH ARE IN main. It opens immediately after
# begonia_wdt_arm(31) and ONLY on that branch -- the branch above disables the
# watchdog and resets into the bootloader, and withholding pets from a watchdog
# that is off starves nothing and reports a starvation nobody can act on. It
# closes before beg_sh_prompt(), not after it: a person at a prompt is progress
# this gate cannot see, so a shell that sits idle for a minute under custody
# would reset a perfectly healthy phone. Deleting either call leaves a feature
# that is present, compiles, and never runs -- wdt_custody stays 0 for the whole
# boot if the open goes, and every idle second after the prompt starves if the
# close does.
ok = False
if m is not None:
    # The three-strikes branch, then the ELSE beside it: span() returns the
    # block that OPENS at or after the index it is given, so handing it the
    # first block's closing brace returns the second.
    gob, gcb = span(bare, bare.find('if wdt_tries >= 3 {', m[0], m[1]))
    eob, ecb = span(bare, gcb) if gcb > 0 else (-1, -1)
    on = bare.find('wdt_custody_on()', m[0], m[1])
    arm = bare.find('begonia_wdt_arm(31)', m[0], m[1])
    sh = bare.find('beg_hlog_put(0x4B58205348454C4C)', m[0], m[1])   # "KX SHELL"
    off = bare.find('wdt_custody_off()', m[0], m[1])
    pr = bare.find('beg_sh_prompt()', m[0], m[1])
    ok = (ecb > 0 and eob < arm < on < ecb                # inside the ARMED branch
          and 'wdt_custody_on()' not in bare[gob:gcb]     # not the disable branch
          and bare.count('wdt_custody_on()') == 1
          and bare.count('wdt_custody_off()') == 1
          and 0 <= sh < off < pr)
say(ok, 'custody opens with the armed watchdog and closes before the first prompt')

# THE MILESTONES, WHICH ARE WHAT THE GATE READS. Without them every boot starves
# at 30 s and resets, so these are not decoration: beg_boot_mark is the record's
# own "bring-up got here", beg_hlog_put is the KX ladder, and the two explicit
# calls are the long UFS work -- the journal's mount and the armed image read --
# which pet from inside their own loops for seconds at a time and would
# otherwise count as no progress at all.
bm = fn_in(bare, 'beg_boot_mark')
hp = fn_in(bare, 'beg_hlog_put')
jv = fn_in(bare, 'beg_journal_volume')
ka = fn_in(bare, 'kstage_autoboot')
ok = False
if bm and hp and jv and ka:
    kab = bare[ka[0]:ka[1]]
    ri = kab.find('kstage_read_into(dst)')
    ok = ('wdt_milestone()' in bare[bm[0]:bm[1]]
          and 'wdt_milestone()' in bare[hp[0]:hp[1]]
          and 'wdt_milestone()' in bare[jv[0]:jv[1]]
          and bare[jv[0]:jv[1]].index('bd_use_ufs()')
              < bare[jv[0]:jv[1]].index('wdt_milestone()')
          and ri > 0 and 'wdt_milestone()' in kab[:ri])
say(ok, 'every bring-up milestone stamps the custody mark, including both long reads')

# AND THE REPORT CANNOT FEED THE DOG IT IS REPORTING ON. beg_hlog_put stamps a
# milestone -- that is what makes the KX ladder a milestone at all -- so a hook
# that logged through it would refresh the very mark the gate is starving on:
# the pets would resume, the phone would not reset, and its log would carry a
# `KX CUST ` saying it had been. So the hook stores without stamping, and it
# must not stamp by any other route either. The record half is guarded because
# rec_write returns at once while rec_region is 0 and custody opens long before
# rec_reserve runs -- an unguarded event early in bring-up is dropped in
# silence, which is why the tag is the witness that always exists.
cs = fn_in(bare, 'wdt_custody_starved')
csb = bare[cs[0]:cs[1]] if cs else ''
say(cs is not None
    and 'beg_hlog_store(0x4B58204355535420)' in csb          # "KX CUST "
    and 'beg_hlog_put(' not in csb
    and 'wdt_milestone()' not in csb
    and 'if rec_base() != 0 { rec_event(7, E_HL_CUSTODY, span) }' in csb
    and 'rec_base() == 0' not in csb,
    'the starvation report tags the log without stamping a milestone, '
    'and records only once the record exists')

# THE SHADOWS MOVED WITH THE STORE, NOT WITH THE STAMP. beg_hlog_store is the
# half the hook calls, and the RAM shadows and the cap flag are the stale-cache
# witness's accounting for the DRAM page -- so if the split left them behind in
# beg_hlog_put, the one tag written by the hook would be a store the witness
# never counted, and the next boot's compare would report a DRAM fault it does
# not have. A DRAM FAIL is a BAD verdict, and under plan 5 a BAD verdict resets
# the kernel: this row is the difference between reporting a starvation and
# manufacturing a fault while reporting it.
st = fn_in(bare, 'beg_hlog_store')
stb = bare[st[0]:st[1]] if st else ''
pub = bare[hp[0]:hp[1]] if hp else ''
SHADOW = ('beg_hl_all_n = n + 1', 'beg_hl_pre_n = n + 1', 'beg_hl_pre_fnv =',
          'beg_hl_pre_first = n', 'beg_hl_cap_hit = 1')
say(st is not None and hp is not None
    and all(x in stb for x in SHADOW)
    and not any(x in pub for x in SHADOW)
    and 'beg_hlog_store(tag)' in pub,
    'the log shadows and the cap flag live in beg_hlog_store, which is the half '
    'the starvation report calls')

# --- TASK 5: A JUMPED KERNEL THAT JUDGES ITSELF BAD RESETS --------------------
# beg_hl_bad used to log "no action on this build yet" and do nothing. Three
# rows are the plan's own Step 2; two more (below the custody-bound row) are
# the brief's own additions (2b, 2c). Each is scoped the way Task 4's review
# taught: read the branch, not the mention.
hb = fn('beg_hl_bad')
hbb = bare[hb[0]:hb[1]] if hb else ''

# ROW 1: THE DECISION'S OWN INPUTS. hl_should_act(v, jumped, hold) is the
# whole decision (Task 1 proved it); pinning only the call NAME would pass a
# call that hardcodes jumped or hold and so can never act, or never stay. `j`
# has to be READ from beg_jumped() before the call that uses it.
say(hb is not None
    and 'uint64 j = beg_jumped()' in hbb
    and 'hl_should_act(v, j, beg_hold_this_boot)' in hbb
    and hbb.index('uint64 j = beg_jumped()')
        < hbb.index('hl_should_act(v, j, beg_hold_this_boot)'),
    'beg_hl_bad reads beg_jumped() and beg_hold_this_boot into the one call '
    'that decides whether to act')

# ROW 2: THE ORDER. A reset that runs before the decision resets every jumped
# kernel regardless of hold or verdict. `.index` finds the FIRST occurrence of
# each name, so a reset hoisted above the decision is caught even with the
# real, later reset still present and now unreachable.
say(hb is not None
    and 'hl_should_act(' in hbb and 'psci_system_reset()' in hbb
    and hbb.index('hl_should_act(') < hbb.index('psci_system_reset()'),
    'the reset in beg_hl_bad comes after the decision that allows it')

# ROW 3: THE PLACEHOLDER IS GONE. The line was true for as long as the stub
# was; a build still carrying it is a build with no working Task 5 in it.
say('no action on this build yet' not in src,
    'beg_hl_bad no longer claims no action on this build')

# ROW 4 (Step 2b, added by the user's observation on 2026-09-21): THE CUSTODY
# BOUND STAYS UNDER THE WATCHDOG PERIOD IT PRE-EMPTS. WDT_CUSTODY_S and the
# literal handed to begonia_wdt_arm on the branch that opens custody (eob:ecb,
# computed above for the "custody opens" row) are two INDEPENDENT numbers with
# nothing forcing a relationship between them: a board that moves one and
# forgets the other gets a gate that either never fires or fires after the
# watchdog already has, and every row above stays green either way. Same
# shape as the emulator review's array-size-vs-guard literal, where a mutant
# turned one row red while a 13.5 MB read went into an 8 MB buffer and another
# row kept printing PASS.
cs_m = re.search(r'static uint64 WDT_CUSTODY_S\s*=\s*(\d+)', board)
arm_m = re.search(r'begonia_wdt_arm\((\d+)\)', bare[eob:ecb]) if ecb > 0 else None
say(cs_m is not None and arm_m is not None
    and int(cs_m.group(1)) < int(arm_m.group(1)),
    'the custody bound (WDT_CUSTODY_S) stays under the watchdog period armed '
    'on the branch that opens custody')

# ROW 5 (Step 2c): THE WITNESS ITSELF. Two candidate mechanisms separated the
# mute-swap hunt on 2026-09-21 -- mtu3_d_ready_v() == 0 (the pump never runs
# at all) from mtu3_d_txbusy_v() stuck at 1 (a TX descriptor armed, never
# cleared) -- and only one of the two accessors existed before this task. All
# eight fields the brief names, plus the belt-and-braces tag, have to be IN
# THE FUNCTION THAT RUNS ON THE WAY TO A RESET, not merely declared somewhere
# in the file.
uw = fn('beg_hl_bad_usb_witness')
uwb = bare[uw[0]:uw[1]] if uw else ''
WITNESS = ('mtu3_d_ready_v()', 'mtu3_d_txbusy_v()', 'mtu3_d_txpkts_v()',
           'mtu3_d_txbytes_v()', 'mtu3_d_txq_v()', 'mtu3_d_txcpr_v()',
           'usb_cdc_tx_count()', 'usb_cdc_tx_dropped()')
say(uw is not None and all(x in uwb for x in WITNESS)
    and 'beg_hlog_store(0x4B58204241445520)' in uwb,
    'the BAD-path USB witness records all eight counters and the reset-'
    'surviving tag -- including the new mtu3_d_txbusy_v accessor')

# ROW 6: AND IT RUNS BEFORE THE RESET. A witness function that exists and is
# never called records nothing; same order shape as row 2, one call site
# earlier.
say(hb is not None
    and 'beg_hl_bad_usb_witness()' in hbb and 'psci_system_reset()' in hbb
    and hbb.index('beg_hl_bad_usb_witness()') < hbb.index('psci_system_reset()'),
    'beg_hl_bad_usb_witness runs before the reset it explains')

# ROW 24: THE JUMP ANSWER MUST SHOW ITS EVIDENCE. On 2026-09-21 a cold-booted
# FLASHED kernel printed "entered by a jump" and nothing in the source accounts
# for it -- and because the record is consumed and cleared at entry, the sighting
# left nothing to examine. `health` now prints the record that produced the
# answer. Pinning only the strings would pass a block that prints them from
# constants, so the row requires the record's own statics to be READ, and
# requires the print to sit inside beg_cmd_health AFTER the jumped/not-jumped
# line it explains.
ch = fn('beg_cmd_health')
chb = bare[ch[0]:ch[1]] if ch else ''
# The ORDER is pinned on beg_jumped(), not on the display text: strip() blanks
# string bodies, so a row that grepped the printed words would be testing
# something that is not in `bare` at all -- it failed the baseline that way
# once. Identifiers are what survives stripping, and pinning them is stronger:
# a block that kept every label and printed constants still goes red.
say(ch is not None
    and 'beg_tgt_found' in chb
    and 'beg_tgt_jumper_v' in chb
    and 'beg_tgt_src_v' in chb
    and 'beg_stamp_id()' in chb
    and 'beg_jumped()' in chb
    and chb.index('beg_jumped()') < chb.index('beg_tgt_jumper_v'),
    'health prints the target record behind its own jump answer')

# --- PLAN 4 TASK 2: THE ARM RECORD CARRIES THE STAMP --------------------------
#
# ROW 25: THE HAZARD ITSELF. `staged.arm` grew a fourth word between one
# kernel and the next, and `kstage_arm_len()` is what THIS kernel now WRITES
# (32) -- not what every record on a phone already IS. A boot reader that
# demanded 32 and refused anything else would refuse the 24-byte record an
# older kernel wrote, and the boot reader's refusal returns to the ramdisk
# printing nothing of its own: the only symptom is an armed phone reaching a
# shell instead of its staged image, which is the exact incident this row
# exists to keep unreachable. So the two lengths are checked FIRST, ahead of
# the magic check that used to be bundled with the old (single) length check,
# and only a length that is NEITHER gets the new code (349, E_KSTAGE_ARM_LEN)
# -- an old-but-otherwise-good record must never reach it.
kau = fn('kstage_autoboot')
kaub = bare[kau[0]:kau[1]] if kau else ''
say(kau is not None
    and 'got != kstage_arm_len_old() && got != kstage_arm_len()' in kaub
    and 'ar_set_err(E_KSTAGE_ARM_LEN)' in kaub
    and 'load64(arp) != kstage_arm_magic()' in kaub
    and kaub.index('got != kstage_arm_len_old() && got != kstage_arm_len()')
        < kaub.index('load64(arp) != kstage_arm_magic()'),
    'the boot reader accepts either arm-record length before it ever asks '
    'about the magic, and only a length that is neither gets the new code')

# ROW 26: `kstage status` SAYS WHICH FORM IT FOUND. Pinned on the BRANCH, not
# on the mention: a block that read `kstage_arm_len_old()` in its length guard
# (row 25's job, and shared code) but printed the stamp word UNCONDITIONALLY
# would pass a check that only grepped for the identifier's presence. Here the
# stamp load has to sit in the ELSE of the compat check and be ABSENT from the
# old-form branch -- span() walks the braces to find exactly those two blocks,
# not the strings either one prints (strip() blanks those).
kst = fn('kstage_status')
kstb = bare[kst[0]:kst[1]] if kst else ''
ok = False
if kst is not None:
    i = kstb.find('if got == kstage_arm_len_old() {')
    if i >= 0:
        ob, cb = span(kstb, i)
        if cb > 0:
            old_branch = kstb[ob + 1:cb]
            eob, ecb = span(kstb, cb)
            new_branch = kstb[eob + 1:ecb] if ecb > 0 else ''
            ok = ('load64(arp + 24)' not in old_branch
                  and 'load64(arp + 24)' in new_branch)
say(ok, 'kstage status reads the stamp word only for the new 32-byte record, '
        'and says plainly when a record is the old 24-byte form')

# ROW 27: THE SCAN RUNS ONCE, AT ARM TIME, NEVER ON THE AUTOBOOT PATH.
# `kstage_arm` already reads the whole image back and FNVs it; the stamp scan
# belongs on that same in-cache buffer and nowhere else, so this pins BOTH
# ends -- present where the cost is already paid, absent from the path that
# runs on every armed boot. THE NEGATIVE HALF IS SCOPED TO kstage_autoboot's
# OWN BODY, not to `bare` as a whole: that function ends at the call into
# beg_kexec, and plan 4 Task 3 will make beg_kexec's own body pass a scanned
# stamp value to the target record it writes. A row that searched all of
# `bare` for 'st_find(' would go red the day Task 3 lands legitimate code
# nowhere near this path; a row scoped to this function's own extracted text
# cannot, because a callee's body is never inside the caller's span.
kar = fn('kstage_arm')
karb = bare[kar[0]:kar[1]] if kar else ''
say(kar is not None and 'st_find(' in karb
    and kau is not None and 'st_find(' not in kaub,
    'the stamp scan (st_find) runs inside kstage_arm and nowhere in '
    'kstage_autoboot')

# ROW 28: "JUMPED" MEANS THE RECORD WAS WRITTEN FOR ME. The old test was
# `jumper != beg_stamp_id()` -- "somebody else wrote this" -- which is true of
# any record that outlived its jump, and is why a cold-booted FLASHED kernel
# once reported itself jumped. The new test asks the target stamp, and falls
# back to the old one ONLY when that stamp is 0, because three real sources of
# zero exist (a pre-plan-4 writer, an old 24-byte arm record, a failed scan)
# and for all of them the record genuinely cannot say.
#
# THE FALLBACK IS THE PART THAT MUST NOT BE DROPPED, and it is the reason this
# row reads the branch rather than the mention. hl_should_act returns 0 when
# jumped == 0, so beg_hl_bad STAYS UP: a rule that read a zero stamp as
# not-jumped would leave a jumped kernel that judged itself BAD sitting there
# alive and broken -- the incident the health design exists to end, and
# unrecoverable, since the settle step needs a next boot that never comes.
# Until a plan-4 kernel is FLASHED, every staged autoboot writes 0 here, so
# that branch is not a corner case; it is the common one.
tti = fn('beg_tgt_take_into')
ttib = bare[tti[0]:tti[1]] if tti else ''
say(tti is not None
    and 'tstamp == beg_stamp_id()' in ttib
    and 'jumper != beg_stamp_id()' in ttib
    and 'if tstamp != 0 {' in ttib
    and ttib.index('tstamp == beg_stamp_id()') < ttib.index('jumper != beg_stamp_id()'),
    'the take asks the target stamp first and falls back to the jumper test '
    'only when that stamp is absent')

# ROW 29: THE WRITER ACTUALLY FILLS IT. The rule above is inert if beg_kexec
# keeps passing the literal 0 the field held for three plans -- and it would
# be inert SILENTLY, because a 0 stamp is exactly what the fallback treats as
# "cannot say", so every row above would still pass.
kx = fn('beg_kexec')
kxb = bare[kx[0]:kx[1]] if kx else ''
say(kx is not None
    and 'st_find(src, len,' in kxb
    and 'beg_tgt_write(tgt_src, beg_fnv1a(src, len), len, tgt_stamp)' in kxb,
    'beg_kexec scans the image it is about to enter and writes that stamp '
    'into the target record rather than a literal 0')

# --- PLAN 4 TASK 4: SWAPS GO THROUGH STORAGE ----------------------------------
#
# ROW 30: THE REFUSAL, AND THAT IT READS THE RECORD RATHER THAN A BACKEND. The
# rule is "the volume vouched for these bytes", and the tempting way to write it
# -- ask whether the block layer is on UFS -- is wrong in both directions: true
# on a boot where nobody staged anything, false on a healthy session where
# `fstest` went back to the ramdisk. So the row requires beg_stl_valid and the
# two fields it guards, and requires the comparison to be against the BUFFER's
# own FNV rather than a value carried along from somewhere else.
kxb2 = bare[fn('beg_kexec')[0]:fn('beg_kexec')[1]] if fn('beg_kexec') else ''
say(kxb2 != ''
    and 'beg_stl_valid' in kxb2
    and 'beg_stl_len' in kxb2
    and 'beg_stl_fnv' in kxb2
    and 'E_KEXEC_UNVOUCHED' in kxb2
    and 'E_KEXEC_STL_MISMATCH' in kxb2
    # THE COMPARISON ITSELF, not the names it mentions. Naming the three
    # identifiers was not enough: beg_fnv1a(src, len) is also how the target
    # record's stamp is computed further down, and both beg_stl_ fields are
    # printed by the refusal's own message -- so a mutant that deleted the test
    # and kept the message stayed green. The predicate is the row.
    and 'if len != beg_stl_len || have != beg_stl_fnv {' in kxb2,
    'kexec go refuses a buffer the volume never vouched for and refuses one '
    'that has changed since it did')

# ROW 31: THE HATCH IS GATED ON THE FLAG AND NOT ON THE BACKEND. This is the
# step the plan says v1 got wrong by inventing an ungated flag, and the failure
# mode of gating on kstage_persistent() is that unstaged swaps become the normal
# case on every ramdisk boot -- which is the thing spec item 4 refuses. The row
# therefore requires beg_vol_mount_failed by name and requires kstage_persistent
# NOT to be what the hatch consults.
say(kxb2 != ''
    and 'beg_vol_mount_failed' in kxb2
    and 'E_KEXEC_UNSTAGED_SHUT' in kxb2
    and 'kstage_persistent' not in kxb2,
    'the unstaged escape hatch is gated on beg_vol_mount_failed and not on '
    'which backend happens to be mounted')

# ROW 32: AND THE FLAG IS SET WHEREVER A BOOT ENDS WITHOUT A VOLUME. A gate
# whose flag is never raised is a hatch that is always shut -- which strands
# exactly the boot it exists for, on a phone with no volume to stage to and no
# way to say so. All four of beg_journal_volume's returns raise it; a successful
# hand `ufs mount rw` is the only thing that lowers it.
jv = fn('beg_journal_volume')
jvb = bare[jv[0]:jv[1]] if jv else ''
say(jv is not None and jvb.count('beg_vol_mount_failed = 1') == 4,
    'every branch that ends a boot without a persistent volume raises '
    'beg_vol_mount_failed -- all four of them')

# ROW 33: STAGING THE RUNNING KERNEL IS REFUSED AT WRITE TIME. Refusing at arm
# time would leave the volume holding it, and the next `kstage load` would then
# hand `kexec go` the kernel already running. The row also pins that a scan
# which CANNOT say does not refuse: kstage_same_stamp returns 0 on st_find's
# failure, so an image with no sentinel is staged rather than rejected for a
# reason nobody could act on.
kw = fn('kstage_write')
kwb = bare[kw[0]:kw[1]] if kw else ''
kss = fn('kstage_same_stamp')
kssb = bare[kss[0]:kss[1]] if kss else ''
say(kw is not None and kss is not None
    and 'kstage_same_stamp(src, len)' in kwb
    and 'E_KSTAGE_SAME_STAMP' in kwb
    and kwb.index('kstage_same_stamp(src, len)') < kwb.index('fs_create')
    # THE WHOLE STATEMENT, RETURN INCLUDED. A mutant that made a failed scan
    # return 1 -- so an image with no sentinel is refused for a reason nobody
    # can act on -- left this condition true and survived.
    and 'if st_find(src, len, kso) == 0 { return 0 }' in kssb
    and 'beg_stamp_id()' in kssb,
    'kstage refuses an image carrying this kernel stamp before it writes it -- '
    'and a scan that cannot say does not refuse')

# ROW 34: THE SWAP SCRIPT TAKES THE STAGED PATH, IN ORDER. The kernel enforces
# the rule, so a script that skipped kstage would fail loudly rather than
# quietly -- but it would fail on every swap, so this row is what keeps the
# default path working rather than what keeps it honest. Order is the content:
# upload, then kstage, then kstage load, then kexec go.
swap = open(sys.argv[4]).read()
# PINNED ON THE STEPS, NOT ON THEIR TIMEOUTS. An earlier version named
# `run 60 "kstage"`, which made the row fail the moment Task 5's measurement
# replaced the guessed window with a smaller one -- a rule that goes red when
# somebody improves the thing it is about is a rule that will be deleted.
SEQ = ['tools/upload-arx.sh', 'KSOUT="$(run', 'KLOUT="$(run', '"kexec go"']
pos = [swap.find(x) for x in SEQ]
say(all(p >= 0 for p in pos) and pos == sorted(pos),
    'begonia-swap.sh uploads then stages then loads then jumps in that order')

# ROW 35: `hlrecplant` PLANTS THROUGH THE REAL WRITER. The stale-record case --
# a target record naming an image that is NOT the one that boots -- is what a
# jump whose target died leaves behind, and plan 4 Task 6 Step 3 asks for it to
# be constructed rather than waited for. It cannot be built by hand: the record
# page is normal cached memory, so fourteen `mw` writes read back correctly
# through `md` and were gone after the reboot (2026-09-23). beg_tgt_write calls
# rec_persist and that is the entire reason this command exists, so a version
# that stored the words directly would look identical at the prompt and fail the
# one thing it is for.
# IDENTIFIERS, NOT THE COMMAND'S NAME. strip() blanks string bodies, and
# `hlrecplant` exists only inside the cstr_eq literal that dispatches it -- so a
# row grepping for the word could never pass. This file has been caught by that
# once before; see the note on row 24.
say('beg_tgt_write(4, 0, 0, want)' in bare
    and 'beg_drec_plant(want)' in bare
    and 'cstr_parse_hex(rest, pe)' in bare,
    'the planted record goes through beg_tgt_write, which persists it, rather '
    'than storing the words where a warm reset will drop them')

# --- PLAN 5 TASK 1: bad.lst ---------------------------------------------------
#
# ROW 38: ONLY F WRITES IT, AND THE GUARD IS THE ROW. bad.lst decides which
# images this handset will refuse to boot, and a JUMPED kernel that appends to
# it condemns the image it is itself running -- its own target record names
# itself. The rule is "only the kernel that was not jumped", which is
# beg_jumped() == 0, and it is only trustworthy because plan 4 Task 3 made that
# answer right for a stale record. The guard must be the FIRST thing fb_bad_add
# does: a version that checked after creating the file would leave an empty
# bad.lst behind on every jumped boot that tried.
fba = mfb('fb_bad_add')
say(fba != ''
    and 'beg_jumped() != 0' in fba
    and 'fs_create' in fba
    and fba.index('beg_jumped() != 0') < fba.index('fs_create'),
    'only a kernel that was not jumped may append to bad.lst -- and the guard '
    'runs before the file is created')

# ROW 39: THE COUNT ROUNDS PAST A TORN TAIL. Entries are fixed-width, so the
# count is size/17 -- and integer division is what makes a partial line
# invisible to every lookup AND makes the next append land on top of it. A
# reader that scanned for newlines instead would parse the torn tail as an
# entry, and a wrong FNV in bad.lst condemns an image nobody ever tested.
fbc = mfb('fb_bad_count')
say(fbc != ''
    and 'FB_BAD_LINE' in fbc
    and '/ FB_BAD_LINE' in fbc,
    'the bad.lst entry count divides by the fixed line width, so a torn tail '
    'is rounded away rather than parsed')

# ROW 40: AT THE CAP THE OLDEST GOES, NOT THE NEWEST. Refusing the newest is a
# reset loop: the image that just failed would not be recorded and would be
# chosen again immediately. Dropping the oldest is at worst one retry of a
# failure 64 boots old. The row pins the direction by requiring the shifted
# read to start at one line in, which is what "drop the first" means here.
fbadd = mfb('fb_bad_add')
say(fbadd != ''
    and 'fs_read(ino, FB_BAD_LINE, all, keep)' in fbadd
    and 'FB_BAD_MAX - 1' in fbadd,
    'at the bad.lst cap the OLDEST entry is dropped, not the newest refused')

# --- PLAN 5 TASK 2: THE SETTLE ------------------------------------------------
#
# ROW 41: WHERE IT RUNS IS THE WHOLE TASK. The settle needs a mounted volume
# (it appends to bad.lst) and it must be queued BEFORE beg_journal_volume's
# final flush (it journals why it condemned an image, and the next thing main
# does is kstage_autoboot, which can jump away and lose anything queued after
# that flush). Exactly one place satisfies both: inside beg_journal_volume,
# after the mount, ahead of the flush. The row pins the containment AND the
# order -- placement alone would pass with the call sitting after jr_flush.
jvb2 = bare[fn('beg_journal_volume')[0]:fn('beg_journal_volume')[1]] if fn('beg_journal_volume') else ''
say(jvb2 != ''
    and 'fb_settle()' in jvb2
    and 'jr_flush(sys_ticks())' in jvb2
    and jvb2.index('fb_settle()') < jvb2.index('jr_flush(sys_ticks())'),
    'the settle runs inside the journal volume bring-up and before its flush')

# ROW 42: BOTH WAYS A JUMP FAILS. The verdict says BAD -- or there is NO verdict
# and the latch is still set, which is the jumped kernel that never reached a
# verdict at all. The second is the mute swap and it leaves no evidence of its
# own, so a settle that only handled the first would never record the failure
# that matters most. The row pins the else-branch by its predicate, because a
# version keeping the names and dropping the branch reads identically.
fbs = mfb('fb_settle')
say(fbs != ''
    and 'beg_prev_vrd_seen_v() != 0' in fbs
    and 'beg_prev_vrd_value() == HV_BAD' in fbs
    and 'kstage_latch_seen() != 0' in fbs
    and fbs.index('beg_prev_vrd_seen_v() != 0') < fbs.index('kstage_latch_seen() != 0'),
    'a jump is settled as failed when the verdict says BAD or when no verdict '
    'exists and the latch is still set')

# ROW 43: AN UNSTAGED UPLOAD IS NEVER CONDEMNED, and the check must come BEFORE
# the append. Its bytes existed only in the RAM of a kernel that is gone, so the
# FNV names nothing the chooser could pick again -- bad.lst is a list of files
# to skip, not a history. Plan 4 Task 4 writes src = 4 for that path.
say(fbs != ''
    and 'beg_tgt_src_v == 4' in fbs
    and 'fb_bad_add(beg_tgt_fnv_v)' in fbs
    and fbs.index('beg_tgt_src_v == 4') < fbs.index('fb_bad_add(beg_tgt_fnv_v)'),
    'an unstaged upload is never bad-listed and the check precedes the append')

# --- PLAN 5 TASK 3: THE KNOWN-GOOD SLOTS --------------------------------------
#
# ROW 44: THE SLOT INDEX IS RANGE-CHECKED BEFORE IT NAMES A FILE. fb_slot_name
# resolves anything that is not 0 to "b", so a record claiming slot 7 would be
# silently read as slot b and then VERIFIED against b's contents -- a corrupt
# record passing as a good one. The check belongs in the reader, before the
# fields are published.
fgr = mfb('fb_good_read')
say(fgr != ''
    and 'if sl > 1 {' in fgr
    # AGAINST THE FIRST PUBLISH, NOT THE LAST. This compared against
    # `fb_good_valid = 1` and a mutant that moved the check below
    # `fb_good_slot = sl` -- so the bad slot was already stored -- stayed green,
    # because it still sat above the valid flag. The first field written is what
    # "before the record is published" has to mean.
    and 'fb_good_slot  = sl' in fgr
    and fgr.index('if sl > 1 {') < fgr.index('fb_good_slot  = sl'),
    'the known-good slot index is range-checked before the record is published')

# ROW 45: ABSENT AND CORRUPT ARE DIFFERENT ANSWERS. A handset that has never
# promoted anything has no good.arm and that is ordinary -- no code, nothing
# wrong. A record that is PRESENT and the wrong length or magic means something
# wrote over it, and treating that as "absent" would hide a volume going bad
# behind a handset that merely stopped falling back. The row pins that the
# length and magic failures set the code and the missing-file path does not.
say(fgr != ''
    and 'if ino == 0 { return 0 }' in fgr
    and fgr.count('ar_set_err(E_FB_GOOD_RECORD)') >= 3
    and fgr.index('if ino == 0 { return 0 }') < fgr.index('ar_set_err(E_FB_GOOD_RECORD)'),
    'a missing known-good record is not an error but a corrupt one is')

# ROW 46: PROMOTION WRITES THE SLOT THE RECORD DOES NOT NAME -- the invariant
# the two slots exist for. Written in place there is a window, minutes long on
# a 13.5 MB image, in which the handset has no fallback at all. The row pins
# that the live slot is read from the record and that the write target is
# derived from it rather than fixed. (The promotion itself is Task 5; this row
# guards the naming the promotion will use.)
say('fn fb_slot_name(uint64 slot)' in fbsrc
    and 'if slot == 0 { return fb_slot_a_name() }' in fbsrc
    and 'fb_slot_name(fb_good_slot)' in fbsrc,
    'the known-good slot is named from the record rather than fixed')

# --- PLAN 5 TASK 4: THE CHOOSER -----------------------------------------------
#
# ROW 47: THE STAGED IMAGE IS CHECKED AGAINST bad.lst BEFORE IT IS READ BACK.
# This is the check that makes the whole list mean anything: without it the
# settle records a failure every boot and the loader enters the same image
# every boot -- a reset loop that journals itself. Before the read-back, not
# after, because reading 13.5 MB to then refuse it costs ten seconds of a boot
# that has already decided.
kab = bare[fn('kstage_autoboot')[0]:fn('kstage_autoboot')[1]] if fn('kstage_autoboot') else ''
say(kab != ''
    and 'fb_bad_has(want_fnv) != 0' in kab
    and 'kstage_read_into(dst)' in kab
    and kab.index('fb_bad_has(want_fnv) != 0') < kab.index('kstage_read_into(dst)'),
    'the armed image is checked against bad.lst before it is read back')

# ROW 48: THE SECOND BRANCH RUNS ONLY AFTER THE FIRST DECLINES. kstage_autoboot
# jumps and never returns when it takes the staged image, so the known-good
# attempt has to sit after it -- and it must sit after beg_journal_volume too,
# because it needs the volume that call mounts.
say('kstage_autoboot()' in bare
    and 'fb_try_good()' in bare
    and bare.index('beg_journal_volume()') < bare.index('kstage_autoboot()')
    and bare.index('kstage_autoboot()') < bare.index('fb_try_good()'),
    'the known-good attempt runs after the staged one declines and after the '
    'volume is mounted')

# ROW 49: THE FALLBACK HONOURS THE SAME ONE-JUMP-PER-RESET LATCH. The latch
# survives the reset it describes, so a staged kernel that hung leaves it set;
# F coming back up must not then spend the same power cycle jumping into the
# known-good image. A cold boot clears DRAM, which is the operator asking for
# another attempt with the only input a dark phone has. The row also pins that
# a condemned known-good image is not chosen -- the same rule as the staged
# side, and the one that keeps a bad fallback from being entered forever.
ftg = mfb('fb_try_good')
say(ftg != ''
    and 'kstage_latch_seen() != 0 { return }' in ftg
    and 'fb_bad_has(fb_good_fnv_v()) != 0' in ftg
    and 'kstage_latch_set()' in ftg
    and ftg.index('kstage_latch_seen() != 0 { return }') < ftg.index('kstage_latch_set()'),
    'the known-good jump obeys the one-jump-per-reset latch and refuses a '
    'condemned image')

# --- PLAN 5 TASK 5: PROMOTION -------------------------------------------------
#
# ROW 50: "THE MAIN LOOP RUNNING THROUGHOUT" IS THE CALL SITE. The spec asks
# that promotion require ten minutes with the main loop alive, and the honest
# implementation of that is a deadline checked FROM INSIDE the loop -- a loop
# that stops is a promotion that never happens, with no liveness counter to
# keep in sync and no way for the check to pass on a kernel whose loop died.
# The watchdog cannot serve: its custody ends at the prompt, which is where
# these ten minutes begin.
say('fb_promote_poll(sys_ticks())' in bare
    and 'hl_poll(sys_ticks())' in bare
    and bare.index('hl_poll(sys_ticks())') < bare.index('fb_promote_poll(sys_ticks())'),
    'promotion is polled from inside the main loop after the health poll')

# ROW 51: THE VERDICT IS RE-READ EVERY PASS, NOT LATCHED. A check that regresses
# during the ten minutes must reset the clock rather than be outrun by it, so
# the deadline restarts from zero instead of the poll simply returning.
fpp = mfb('fb_promote_poll')
say(fpp != ''
    and 'hl_verdict() != HV_GOOD' in fpp
    and 'fb_prom_t0 = 0' in fpp
    and 'beg_tgt_src_v != 1' in fpp,
    'a regressed check resets the promotion clock and only a staged boot is '
    'promoted')

# ROW 52: THE ATTEMPT FLAG IS SET BEFORE THE WORK. A promotion that fails
# half-way must not be retried on the next main-loop pass: it would spend forty
# seconds and fail the same way, every pass, for ever.
say(fpp != ''
    and 'fb_prom_done = 1' in fpp
    and 'fb_promote()' in fpp
    and fpp.index('fb_prom_done = 1') < fpp.index('fb_promote()'),
    'the promotion attempt is marked before the work so a failure is not '
    'retried every pass')

# ROW 53: THE COMMIT IS LAST AND THE READ-BACK GATES IT. ArFS has no rename, so
# good.arm written last IS the commit point: power loss before it leaves the old
# record over an untouched slot, after it the new record over verified bytes. A
# commit that ran before the verify would name a slot nobody had checked.
fpr = mfb('fb_promote')
say(fpr != ''
    and 'fb_file_fnv(dino' in fpr
    and 'fb_good_write(want' in fpr
    and 'back != beg_tgt_fnv_v' in fpr
    and fpr.index('fb_file_fnv(dino') < fpr.index('fb_good_write(want'),
    'the promotion reads the slot back and commits good.arm only afterwards')

# ROW 54: THE FREE SLOT IS THE ONE THE RECORD DOES NOT NAME. This is the reason
# there are two slots at all: written in place there is a window, tens of
# seconds long, in which the handset has no fallback.
say(fpr != ''
    and 'if fb_good_slot_v() == 0 { want = 1 }' in fpr
    and 'fb_slot_name(want)' in fpr,
    'promotion writes the slot the record does not name')

# ROW 55: THE FAILING CALL'S CODE IS CAPTURED BEFORE ANYTHING ELSE RUNS. `good`
# printed "error 0" on a handset for a record deliberately corrupted to eight
# bytes: the fs_lookup that distinguishes "absent" from "corrupt" SUCCEEDS, and
# a successful call clears errno on its way. Only the phone showed it -- the
# desktop has no volume to corrupt -- and the fix is to read ar_errno() at the
# moment of failure rather than at the moment of printing.
# IDENTIFIERS ONLY -- strip() blanks string bodies, so the printed message this
# row is about does not exist in `bare` at all. What survives is the capture,
# the variable being passed, and the order against the lookup.
say('uint64 gerr = ar_errno()' in bare
    and ', gerr)' in bare
    and bare.index('uint64 gerr = ar_errno()')
        < bare.index('fs_lookup(FS_ROOT_INODE, fb_goodarm_name())'),
    'the known-good error code is captured before the lookup that would clear it')

# --- THE USB CONTROLLER IS HANDED OVER IN RESET -------------------------------
#
# ROW 35: mtu3_quiesce LEAVES THE IP IN RESET. Dropping SOFT_CONN takes the
# device off the wire and stops nothing: the endpoints stay configured, both
# QMU queues stay started and TXQSAR2 still points into the outgoing kernel's
# ring. The kernel being jumped into calls mtu3_power_up, whose whole job is to
# CLEAR SSUSB_IP_SW_RST -- correct from a cold boot, where the bootloader left
# it set, and a no-op after a kexec. So the incoming kernel runs a bring-up
# written for a controller in reset against one that was never stopped.
#
# The ORDER is pinned, not just the presence: asserting the reset BEFORE
# SOFT_CONN is dropped resets the IP while the device is still pulled up, which
# is a different gesture on the wire. And the assert has to come after the
# settle, because the point of the 20 ms is that the host sees the disconnect.
qb = mfn('mtu3_quiesce')
say(qb != ''
    and 'MAC_POWER_MGMT' in qb
    and 'IPPC_PW_CTRL0' in qb
    and 'a64_delay_us' in qb
    and qb.index('MAC_POWER_MGMT') < qb.index('IPPC_PW_CTRL0')
    and qb.index('a64_delay_us') < qb.index('IPPC_PW_CTRL0'),
    'mtu3_quiesce leaves the IP in reset for the next kernel -- after the '
    'pull-up is down and the host has had its settle')

# ROW 36: AND THE INCOMING SIDE ASSERTS BEFORE IT CLEARS. Row 35 only helps
# when the OUTGOING kernel carries it, and the kernel that performs a `kexec
# go` is whatever is flashed -- which for most of this handset's life is an
# older build. So mtu3_power_up asserts the bit itself before clearing it, and
# the assert must come first: the two writes in the other order are a reset
# that is never released.
#
# THE ROW PINS THE ASSERT ITSELF, and that is a correction. It first asked only
# that IPPC_PW_CTRL0, NOT_BIT0 and mtu3_delay_ticks appear in the right order --
# and a mutant that DELETED the assert stayed green, because step 1's own clear
# supplies all three names. The row was vacuous for the one edit it exists to
# catch. Naming the assert's exact write, and requiring it before the delay and
# the delay before the clear, is what makes the three-write sequence checkable.
pb = mfn('mtu3_power_up')
PU_SET = 'mtu3_ippc_wr(IPPC_PW_CTRL0, r | 1)'
PU_CLR = 'mtu3_ippc_wr(IPPC_PW_CTRL0, v & NOT_BIT0)'
say(pb != ''
    and PU_SET in pb
    and PU_CLR in pb
    and 'mtu3_delay_ticks' in pb
    and pb.index(PU_SET) < pb.index('mtu3_delay_ticks') < pb.index(PU_CLR),
    'mtu3_power_up asserts the IP reset and holds it before clearing it -- so '
    'a jump out of an older kernel still starts from a cold controller')

# --- ROWS 37-41: THE RECEIVE PATH'S STAGE TIMERS -------------------------------
#
# Clock scaling proved the 5 GHz ceiling is CPU-bound and could not say WHICH
# CPU work; these five accumulators say it. They are the only instrument that
# can, and an instrument that breaks QUIETLY is worse than none: every way of
# breaking one of these reads as "that stage is free", which is a conclusion,
# not an error. Hence rules rather than a comment.
PT = [('wifi_p_service', 'pt0'), ('wifi_p_inval', 'pt1'), ('wifi_p_parse', 'pt2'),
      ('wifi_p_reorder', 'pt3'), ('wifi_p_recycle', 'pt4')]
rb = mlw('wifi_link_recv_timed')


def order(t, *parts):
    """Every part present, and in this order, without raising.

    THE POINT IS THAT IT CANNOT CRASH. `t.index(a) < t.index(b)` raises
    ValueError the moment a mutant removes either -- and a reader that raises
    prints no `FAIL <row>` at all, so the mutation campaign scores the mutant on
    whatever rows happened to print before the traceback. One of them was being
    scored as a kill by luck for exactly this reason. A missing part is a FAILED
    rule, which is what it means.

    IT ALSO CHECKS SEQUENTIAL ORDER RATHER THAN FIRST OCCURRENCES. `index`
    compares where each part FIRST appears, which says nothing about whether
    there is a `b` after this `a` when either repeats. Searching forward from
    the previous match is the property these rules are all written to mean.
    """
    p = 0
    for part in parts:
        i = t.find(part, p)
        if i < 0:
            return False
        p = i + 1
    return True


def sq(t):
    """Runs of blanks collapsed to one. These declarations are column-aligned
    for reading -- `wifi_p_inval   = 0` -- and a rule that pinned the single
    space would go red the next time someone adds a longer name and re-aligns
    the block. The alignment is not the invariant; the expression is."""
    return ' '.join(t.split())


rbq, bareq = sq(rb), sq(bare)
# The copy bracket is nested INSIDE the parse bracket rather than beside it, so
# it belongs in the bracket and reset checks but not in the per-stage report
# check -- its figure is computed through `pcp`, not through an accessor.
PTB = PT + [('wifi_p_copy', 'pc0')]

# ROW 37: EVERY STAGE IS BRACKETED, AND THE START COMES FIRST. Half a bracket
# is the failure that lies: delete the accumulate and the stage reports zero,
# delete the start and it accumulates against whatever `ptN` held last. Both
# halves are pinned by their exact text, and the start is required to precede
# the accumulate -- reversed, the subtraction underflows to a colossal number
# rather than to nothing, which is at least loud.
ok37 = rbq != ''
for acc, t in PTB:
    start = 'uint64 ' + t + ' = rdtsc()'
    stop = acc + ' = ' + acc + ' + (rdtsc() - ' + t + ')'
    if start not in rbq or stop not in rbq or rbq.index(start) >= rbq.index(stop):
        ok37 = False
say(ok37, 'each receive stage is bracketed by its own CNTVCT pair -- start before accumulate')

# ROW 38: THE RESET RESETS ALL SIX. This one is a bug that already happened --
# `wifi prof reset` printed the counters instead of clearing them, found by
# typing it on the handset -- and a counter that silently survives its reset
# turns the NEXT measurement into the sum of two runs at different clocks.
rs = sq(mlw('wifi_p_reset'))
ok38 = rs != '' and 'wifi_p_frames = 0' in rs and 'wifi_p_copyb = 0' in rs
for acc, t in PTB:
    if (acc + ' = 0') not in rs:
        ok38 = False
say(ok38, 'wifi_p_reset clears every counter including the frame and byte counts')

# ROW 39: FRAMES ARE COUNTED BEFORE THE MSDU-REPORT RETURN, because the divisor
# has to cover the same descriptors the numerators do. The event ring and the
# invalidate are charged for every descriptor including reports; count frames
# after that early return and those two stages are divided by a smaller number
# than they were summed over, inflating both.
say(rbq != ''
    and 'wifi_p_frames = wifi_p_frames + 1' in rbq
    and 'data_is_report(b)' in rbq
    and rbq.index('wifi_p_frames = wifi_p_frames + 1') < rbq.index('data_is_report(b)'),
    'the frame count covers every serviced descriptor including reports')

# ROW 40: THE MULTIPLY HAPPENS BEFORE EITHER DIVIDE. At a 13 MHz CNTVCT a
# per-frame tick count is a few hundred; divide by the frequency first and
# every stage reports 0 ns. The row pins the whole expression rather than its
# names, because the names are identical in the broken order.
ok40 = '(ptot * 1000000000 / phz) / pn' in bareq \
    and '(pcp * 1000000000 / phz) / pn' in bareq \
    and '(pdec * 1000000000 / phz) / pn' in bareq
for acc, t in PT:
    if ('(' + acc + '_v() * 1000000000 / phz) / pn') not in bareq:
        ok40 = False
say(ok40, 'ns/frame multiplies before it divides -- at 13 MHz the other order is all zeroes')

# ROW 41: `wifi prof reset` READS THE SPLIT'S RETURN. cstr_split_word terminates
# the word in place and RETURNS the rest; splitting the already-terminated word
# again yields a pointer at the NUL. That is the exact edit that made the reset
# a no-op, so the row pins the statement, not its parts. It cannot pin the
# literal "reset" -- strip() blanks string bodies, so no rule can ever see it.
PR2 = 'uint64 pr2 = cstr_skip_spaces(cstr_split_word(rest))'
say(PR2 in bareq
    and 'cstr_starts_with(pr2,' in bareq
    and 'wifi_p_reset()' in bareq
    and bareq.index(PR2) < bareq.index('cstr_starts_with(pr2,'),
    'the prof sub-word comes from the split\'s return rather than a second split')

# ROW 42: THE COPY BRACKET IS NESTED INSIDE THE PARSE BRACKET. The decode figure
# is a SUBTRACTION -- parse minus copy -- and that arithmetic is only meaningful
# while one region contains the other. Move the copy bracket outside and the
# subtraction stops describing anything: it would report the decode as whatever
# is left of an interval that no longer includes the copy, and an unsigned
# underflow if the copy is the larger. Nesting is cheaper than a fourth counter
# read too, which is why it is done this way and therefore worth pinning.
PC_S, PC_E = 'uint64 pc0 = rdtsc()', 'wifi_p_copy = wifi_p_copy + (rdtsc() - pc0)'
PP_S, PP_E = 'uint64 pt2 = rdtsc()', 'wifi_p_parse = wifi_p_parse + (rdtsc() - pt2)'
say(rbq != ''
    and PC_S in rbq and PC_E in rbq and PP_S in rbq and PP_E in rbq
    and rbq.index(PP_S) < rbq.index(PC_S)
    and rbq.index(PC_E) < rbq.index(PP_E),
    'the copy region sits inside the parse region so decode can be the difference')

# ROW 43: NS/BYTE IS GUARDED AND MULTIPLIES FIRST. Two failures in one line: a
# frame count can be non-zero while the BYTE count is zero -- every frame a
# runt, a non-data frame or oversize, so no copy ever ran -- and dividing by it
# is a fault, not a wrong number. The multiply has to come first for the same
# reason as row 40.
NSB = 'pcp * 1000000000 / phz / pcb'
say(NSB in bareq
    and 'if pcb != 0 {' in bareq
    and bareq.index('if pcb != 0 {') < bareq.index(NSB),
    'copy ns/byte is guarded against a zero byte count and multiplies first')

# ROW 44: THE BYTE COUNT IS TAKEN WHERE THE COPY IS. Counting bytes anywhere
# else -- at the descriptor, say, or before the oversize check -- charges the
# copy for payload it never touched and reports it faster than it is. The
# increment has to sit inside the same bracket as the call.
say(rbq != ''
    and order(rbq, PC_S, 'wifi_p_copyb = wifi_p_copyb + payload', PP_E),
    'copied bytes are counted inside the copy bracket rather than at the descriptor')

# --- ROWS 45-47: THE BLOCK RETAG, WHICH CAN TAKE THE CONSOLE ------------------
#
# mmu_block_retag exists to answer one question -- how fast Normal NC is on this
# silicon -- and it answered it: NC is marginally SLOWER than Device-nGnRE, so
# the change it was written to evaluate is not happening. What remains is a
# function that rewrites a live translation table entry, and the two ways it can
# go wrong are not equal. Retagging the DMA block takes MTU3's descriptors and
# with them the USB console, which is the channel any diagnosis would arrive
# on. Skipping the cache maintenance leaves lines shadowing memory the CPU is
# about to read directly, which reports as a benchmark result rather than a
# fault. Both are pinned.
mmusrc = strip(open(sys.argv[7]).read())
# net/arsh_srv.kr -- the inbound shell. A network file rather than a board one,
# and read here because the rules that matter about it are about what it does
# BEFORE a peer is trusted, which no runtime test on a friendly network can see.
assrc = strip(open(sys.argv[8]).read())
def mas(name):
    i = assrc.find('fn ' + name + '(')
    if i < 0:
        return ''
    ob = assrc.find('{', i)
    d = 0
    for k in range(ob, len(assrc)):
        if assrc[k] == '{':
            d += 1
        elif assrc[k] == '}':
            d -= 1
            if d == 0:
                return assrc[ob:k + 1]
    return ''


def mmw(name):
    i = mmusrc.find('fn ' + name + '(')
    if i < 0:
        return ''
    ob = mmusrc.find('{', i)
    d = 0
    for k in range(ob, len(mmusrc)):
        if mmusrc[k] == '{':
            d += 1
        elif mmusrc[k] == '}':
            d -= 1
            if d == 0:
                return sq(mmusrc[ob:k + 1])
    return ''


rt = mmw('mmu_block_retag')

# ROW 45: THE DMA BLOCK AND THE FRAMEBUFFER ARE REFUSED, AND BEFORE ANY STORE.
# Order is the rule, not merely presence: a refusal that ran after the
# descriptor had already been rewritten would be a comment, not a guard.
say(rt != ''
    and 'if index == MMU_DMA_L2_INDEX { return 0 }' in rt
    and 'if index >= MMU_FB_L2_INDEX { return 0 }' in rt
    and 'store64(a, va | attr | mmu_ap_fix())' in rt
    and rt.index('if index == MMU_DMA_L2_INDEX { return 0 }')
        < rt.index('store64(a, va | attr | mmu_ap_fix())')
    and rt.index('if index >= MMU_FB_L2_INDEX { return 0 }')
        < rt.index('store64(a, va | attr | mmu_ap_fix())'),
    'the retag refuses the DMA and framebuffer blocks before it writes anything')

# ROW 46: THE CLEAN-AND-INVALIDATE RUNS BEFORE THE DESCRIPTOR CHANGES, and it is
# civac rather than cvac. Cleaning alone is right before a reset, where the only
# question is whether the value reached DRAM; it is wrong here, because a clean
# line left behind is still a line and the block is about to stop being
# cacheable underneath it.
say(rt != ''
    and 'mmu_dc_civac(va + off)' in rt
    and 'store64(a, va | attr | mmu_ap_fix())' in rt
    and rt.index('mmu_dc_civac(va + off)') < rt.index('store64(a, va | attr | mmu_ap_fix())'),
    'the block is cleaned and invalidated by line before its descriptor changes')

# ROW 47: AND THE TLB IS INVALIDATED AFTER. A descriptor store with no TLBI
# leaves the old attribute live in whatever the walker cached, so the pass that
# follows measures the attribute it was trying to replace -- the one failure
# here that produces a plausible number instead of a fault.
say(rt != ''
    and 'mmu_tlbi_all()' in rt
    and rt.index('store64(a, va | attr | mmu_ap_fix())') < rt.index('mmu_tlbi_all()'),
    'the retag invalidates the TLB after the descriptor store and not before')

# --- ROWS 48-49: THE COPY OUT OF THE DMA WINDOW -------------------------------
#
# dmabench measured that an uncached read costs per TRANSACTION and not per
# byte, which makes two things true of this loop that are NOT true of an
# ordinary memcpy, and both of them look like tidying-up to anyone who does not
# know: a byte load from `src` costs as much as an 8-byte one, and a wider load
# is cheaper per byte. Undo either and the copy goes back to 28 us a frame with
# every test still green, because the bytes stay correct -- only the time
# changes. That is precisely the kind of regression a rule has to hold.
cb = mlw('wifi_rx_copy')

# ROW 48: THE 16-BYTE RUN COMES BEFORE THE 8-BYTE ONE. Reversed, the 8-byte
# loop consumes everything and the ldp path never runs -- the whole change,
# silently reverted, with the code for it still sitting there.
say(cb != ''
    and 'a64_cp16(cp)' in cb
    and 'while (c + 16) <= n {' in cb
    and 'while (c + 8) <= n {' in cb
    and cb.index('while (c + 16) <= n {') < cb.index('while (c + 8) <= n {'),
    'the copy runs 16 bytes at a time before it falls back to 8')

# ROW 49: 16-BYTE ALIGNMENT IS REACHED WITH ONE 8-BYTE COPY, NOT WITH BYTES.
# The obvious simplification is to let the byte loop run to 16-alignment and
# delete this branch. On Device memory that is eight transactions instead of
# one, and it was worth 1.2 us a frame when the old loop did it to reach 8.
say(cb != ''
    and 'if ((src + c) & 15) != 0 {' in cb
    and 'store64(dst + c, load64(src + c))' in cb
    and cb.index('if ((src + c) & 15) != 0 {')
        < cb.index('while (c + 16) <= n {'),
    'the copy reaches 16-byte alignment with an 8-byte move rather than bytes')

# ROW 50: A CORRUPT good.arm STOPS A PROMOTION; AN ABSENT ONE DOES NOT.
#
# fb_good_read returns 0 for both, and fb_promote used to treat both as "slot a
# is free". Absent really is free -- no record, nothing live. A record that
# exists and will not parse means a slot IS live and nothing can say which, so
# defaulting to a overwrites what may be the only intact image and breaks the
# invariant this whole file holds: one complete known-good image always
# survives. Seen on the handset on 2026-09-24.
#
# The row pins the DISTINCTION -- the lookup that separates the two cases and
# the return that acts on it -- because the names alone are all still present
# in the broken version.
pb2 = mfb('fb_promote')
say(pb2 != ''
    and 'fs_lookup(FS_ROOT_INODE, fb_goodarm_name())' in pb2
    and 'uint64 gerr = ar_errno()' in pb2
    and pb2.index('uint64 gerr = ar_errno()')
        < pb2.index('fs_lookup(FS_ROOT_INODE, fb_goodarm_name())')
    and 'return' in pb2[pb2.index('fs_lookup(FS_ROOT_INODE, fb_goodarm_name())'):],
    'a promotion refuses a good.arm that is present but unusable')

# ROW 51: AND THE CHOOSER SAYS SO TOO. Same conflation, second site. Staying in
# F is the right ACTION for an absent record and a corrupt one alike, so this
# rule is not about behaviour -- it is about the handset being able to say why
# it has no fallback. A missing record means nothing has been promoted yet,
# which is ordinary and silent. A record that exists and will not parse means a
# promotion's commit is damaged, and until this row the boot that discovered it
# wrote no journal line at all.
tg = mfb('fb_try_good')
say(tg != ''
    and 'fs_lookup(FS_ROOT_INODE, fb_goodarm_name())' in tg
    and 'uint64 terr = ar_errno()' in tg
    and tg.index('uint64 terr = ar_errno()')
        < tg.index('fs_lookup(FS_ROOT_INODE, fb_goodarm_name())'),
    'the chooser journals a good.arm that is present but unusable')

# ROW 52: POLLS ARE COUNTED ON THE OTHER SIDE OF THE EARLY RETURN FROM FRAMES.
#
# This counter exists because the two denominators are different and the tables
# in docs/RADIO.md read for a day as though they were not. wifi_p_service
# accumulates on EVERY call; the invalidate, parse, reorder and recycle stages
# accumulate only on calls that found a descriptor. Dividing all five by frames
# prints per-poll work and per-frame work in one column.
#
# Move the poll count below the `wpdma_rx_ready` early return and it silently
# becomes a second frame counter -- ns/poll then equals ns/frame, the two
# quantities look identical, and the distinction this row exists to preserve is
# gone with every number still plausible.
say(rbq != ''
    and 'wifi_p_polls = wifi_p_polls + 1' in rbq
    and 'wifi_link_service()' in rbq
    and 'wifi_p_frames = wifi_p_frames + 1' in rbq
    and rbq.index('wifi_p_polls = wifi_p_polls + 1') < rbq.index('wifi_link_service()')
    and rbq.index('wifi_p_polls = wifi_p_polls + 1')
        < rbq.index('wifi_p_frames = wifi_p_frames + 1'),
    'polls are counted before the event ring is serviced and before any early return')

# ROW 53: THE EVENT-RING BACKOFF ONLY SKIPS AN EMPTY RING.
#
# Servicing the ring on every poll cost 26 us a frame across 33.8 probes, so it
# now backs off -- but a FULL event ring stops the firmware delivering on the
# data ring too, which makes missing events a throughput CLIFF rather than a
# saving. The property that keeps that safe is that only a pass which DRAINED
# NOTHING is allowed to set the skip: a ring with traffic in it is serviced as
# often as it ever was.
#
# Drop the condition and the skip becomes unconditional. Nothing fails, no test
# reddens, and the ring is simply asked less often than its own traffic needs --
# a regression that shows up as throughput, which is exactly what this suite
# cannot measure.
say(rbq != ''
    and 'uint64 drained0 = wifi_events_drained' in rbq
    and 'if wifi_events_drained == drained0 { wifi_ev_skip = WIFI_EVQ_EVERY - 1 }' in rbq
    and rbq.index('uint64 drained0 = wifi_events_drained') < rbq.index('wifi_link_service()'),
    'the event-ring backoff skips only after a pass that drained nothing')

# ROW 54: THE KEYBOARD'S LAYER KEYS ARE CONSUMED BEFORE THE CHARACTER PATH.
#
# SHIFT and the mode key are codes (0x105, 0x106) rather than characters,
# because a layer switch produces no input at all. If either reaches the
# `if kc != 0` branch below them it is fed to the line editor, which has no
# idea what one is -- so the handling has to come FIRST, and the row pins the
# order rather than the presence.
#
# It also pins the one-shot release. A shift that does not clear on the key it
# modified is a latching shift, and a keyboard whose state outlives the
# keystroke is how a whole command arrives in capitals.
kbb = fn('beg_main_loop')
if kbb is None:
    kbb = fn('main')
kb = sq(bare[kbb[0]:kbb[1]]) if kbb else ''
say(kb != ''
    and 'if kc == KBD_SHIFT {' in kb
    and 'if kc == KBD_MODE {' in kb
    and 'if kc != 0 {' in kb
    and kb.index('if kc == KBD_SHIFT {') < kb.index('if kc != 0 {')
    and kb.index('if kc == KBD_MODE {') < kb.index('if kc != 0 {'),
    'the keyboard layer keys are handled before the character path')

# --- ROWS 55-56: THE USB TX RECOVERY -----------------------------------------
#
# A wedged TX queue is what makes a swapped kernel mute: it reaches its prompt
# and then cannot say so. The recovery is two-staged, and the thing that keeps
# it safe is not the threshold but the HOST GATE.
#
# A long stuck run is NOT by itself a fault. With no host reading, the engine is
# correctly parked on a descriptor nobody has collected and the run grows
# without limit -- 1.79 MILLION was measured on a healthy phone with no reader
# attached. Drop usb_cdc_attached() and the second stage restarts a perfectly
# good queue every idle minute, which no test here can see because the console
# keeps working either way.
rc = mfn('mtu3_bulk_service')
say(rc != ''
    and 'MTU3_TXSTUCK_KICK != 0 && usb_cdc_attached() != 0' in rc
    and 'mtu3_tx_restart()' in rc,
    'the TX recovery acts only while a host has the port open')

# ROW 56: AND THE RESTART PUTS SOFTWARE BACK ON THE HARDWARE'S DESCRIPTOR.
# START replays the ring from TXQSAR, which is GPD[0], so txcur must be reset
# to 0 with it. Leave txcur where it was and the next arm writes the descriptor
# the engine is not sitting on -- which is the exact desynchronisation the
# restart exists to undo, reintroduced by the fix for it.
rr = mfn('mtu3_tx_restart')
say(rr != ''
    and 'mtu3_mac_wr(MAC_TXQSAR2, QMU_TX_GPD)' in rr
    and 'mtu3_mac_wr(MAC_TXQCSR2, QMU_Q_START)' in rr
    and 'mtu3_d_txcur = 0' in rr
    and 'mtu3_dsb()' in rr
    and rr.index('mtu3_dsb()') < rr.index('mtu3_mac_wr(MAC_TXQSAR2, QMU_TX_GPD)'),
    'the TX restart re-owns the descriptors behind a barrier and resets txcur')

# ROW 57: THE INJECTOR HANDS OVER A DESCRIPTOR AND DOES NOT RING THE DOORBELL.
#
# `usbwedge` exists because twelve consecutive clean swaps prove a recovery does
# not MISFIRE and say nothing about whether it works. What it must reproduce is
# a hardware-owned descriptor nobody collects -- so it sets HWO and must NOT
# kick afterwards. Add a kick and the engine takes the descriptor, the queue
# never stalls, and the command silently tests nothing while appearing to pass.
tw = mfn('mtu3_tx_wedge')
say(tw != ''
    and 'store32(cur + 0, GPD_IOC | GPD_HWO)' in tw
    and 'mtu3_d_txbusy = 1' in tw
    and 'mtu3_qmu_kick' not in tw,
    'the TX wedge injector arms a descriptor and deliberately does not kick')

# --- ROWS 58-59: JOINING THE SAVED NETWORK -----------------------------------
#
# A second channel to the handset that does not share a wire with the first.
# The USB console is the only way in today, and when its TX queue wedges the
# phone is a running kernel that cannot speak.

# ROW 58: THE NETWORK IS CHOSEN BY SSID, NEVER BY SCAN INDEX. The index moves
# between boots -- docs/RADIO.md records a join that went to the wrong network
# because the index from the previous scan was reused -- so anything automatic
# resolves through wifi_bss_by_ssid. An index would work on the bench every
# time and pick a neighbour's access point in the field.
wa = fn('beg_sh_exec')
wab = sq(bare[wa[0]:wa[1]]) if wa else ''
say(wab != ''
    and 'beg_sh_exec(wa_setbss, ev)' in wab
    and 'beg_sh_exec(wa_join, ev)' in wab
    and 'wifi_bss_by_ssid(WIFI_CFG_SSID)' in wab,
    'the automatic join selects its network by SSID rather than by scan index')

# ROW 59: THE PASSPHRASE IS SET BEFORE THE JOIN. The access point sends
# EAPOL-Key M1 the instant the association completes, and a station with no key
# answers nothing -- measured on the handset as three M1s and a DEAUTH. The
# order is the whole of it: both lines are present either way.
say(wab != ''
    and 'wifi_psk_set(WIFI_CFG_PSK)' in wab
    and 'beg_sh_exec(wa_join, ev)' in wab
    and wab.index('wifi_psk_set(WIFI_CFG_PSK)') < wab.index('beg_sh_exec(wa_join, ev)'),
    'the saved passphrase is installed before the join, not after it')

# --- ROWS 60-62: WHAT THE UNATTENDED JOIN REPORTS ----------------------------
#
# `wifi auto` is the one command in this shell that runs with nobody watching:
# beg_netboot_poll fires it from the main loop a few seconds after boot, into a
# console that may be the wedged one the whole feature exists to route around.
# So its outcome has to survive the wire it was printed on, and that is what
# docs/ERRORS.md 358-361 and the journal lines are for.

# ROW 60: NO JOURNAL LINE CARRIES THE PASSPHRASE. This is the one rule here
# that is about somebody else's property rather than about the kernel working.
# The ring is flushed to files ON THE VOLUME and printed by `jr`, so a key that
# reaches a journal text is a key that has left the handset -- and the obvious
# way to write 360 is to put the thing that was refused into the line, which is
# exactly the key. Every jr_event argument list in this file is read, not just
# the ones near the radio: a future caller elsewhere is the case a local rule
# would miss.
#
# `bare` AND NOT `src`: the reader blanks string bodies, so a passphrase that
# somehow appeared as a literal would be invisible here. That is accepted --
# the credential is never a literal, it is a buffer with a name, and the name
# is what survives stripping. What this pins is the identifier reaching the
# call, which is how it would actually happen.
#
# THE TWO BUFFER NAMES, NOT THE SUBSTRING `PSK`. The first draft matched `PSK`
# anywhere in an argument list and went red on its own correct code, because
# `E_NETBOOT_PSK` -- the code for "the passphrase was refused" -- contains it.
# A rule that cannot tell the name of a secret from the name of a code about
# that secret is a rule that gets deleted the first time it fires.
jr_args = re.findall(r'jr_event\(((?:[^()]|\([^()]*\))*)\)', bare)
say(len(jr_args) >= 4
    and not any('WIFI_CFG_PSK' in a or 'wifi_cfg_psk' in a for a in jr_args),
    'no journal line carries the saved passphrase')

# ROW 61: THE JOIN IS JUDGED ON AN ADDRESS, NOT ON A SEQUENCE THAT RAN. Every
# step of the preamble can report success while the link ends up unusable: an
# association that holds with a DHCP that never gets an answer looks, at each
# step, exactly like a join that worked. net_ip() is the only outcome here that
# is true only if the other end agreed. The ORDER is the rule -- a check that
# ran before DHCP would read the previous boot's address, or zero, every time.
say(wab != ''
    and 'net_ip() == 0' in wab
    and 'E_NETBOOT_NO_ADDR' in wab
    and 'beg_sh_exec(wa_join, ev)' in wab
    and wab.index('beg_sh_exec(wa_join, ev)') < wab.index('net_ip() == 0'),
    'the automatic join is judged on a leased address after the join')

# ROW 62: A MISSING net.cfg IS NOT AN ERROR AND AN UNREADABLE ONE IS. Saving
# credentials is what opts a handset in, so no file means nobody asked and there
# is nothing to report; a file that will not parse is a credential somebody
# saved and cannot use, and it is the one that strands a boot. Collapsing them
# would either journal every boot of every handset that has never touched the
# radio -- noise burying the lines that matter -- or say nothing about the only
# case worth saying something about.
#
# THE ABSENT PATH IS PINNED BY EXCLUSION, which is the half that rots: adding
# `wifi_cfg_err = E_NETCFG_PARSE` to the `ino == 0` line is a one-word edit that
# looks like tidying up and destroys the distinction.
wc = fn('wifi_cfg_load')
wcb = sq(bare[wc[0]:wc[1]]) if wc else ''
absent = 'if ino == 0 { return 0 }'
say(wcb != ''
    and wcb.count('wifi_cfg_err = E_NETCFG_PARSE') == 3
    and absent in wcb,
    'an absent net.cfg is silent while an unparseable one raises 358')

# --- ROWS 63-67: THE REPORT THE KERNEL SENDS WHEN NOBODY CAN READ IT ---------
#
# Every instrument on this handset answers by PRINTING, and on 2026-09-25 the
# thing that broke was the console: hlog, jr, mtu3 d, rec tail and version were
# all on the far side of the fault while the kernel ran for an hour. The
# reporter reads them through the capture sink and sends the transcript over the
# network the auto-join brought up.

# ROW 63: CAPTURE SITS ABOVE THE MUTE CHECK, and the order is the whole feature.
# The reporter captures WITH beg_mute set, because beg_putc's USB path calls
# beg_tx_drain() and on a wedged QMU queue that is a spin against hardware that
# is not going to move -- the report must not be built down the wire it exists
# to replace. Put the capture below the mute check and it returns nothing in
# precisely the one case it was written for, while every bench test that runs
# with the console healthy still passes.
pc = fn('beg_putc')
pcb = sq(bare[pc[0]:pc[1]]) if pc else ''
say(pcb != ''
    and 'if beg_cap_on != 0' in pcb
    and 'if beg_mute != 0 { return }' in pcb
    and pcb.index('if beg_cap_on != 0') < pcb.index('if beg_mute != 0 { return }'),
    'the capture sink runs before the mute check not after it')

# ROW 64: THE REPORT BUILDER PUTS THE CONSOLE BACK. It mutes the handset to
# build, and a path that leaves without restoring leaves the whole device silent
# for the rest of the boot -- a diagnostic turning into the worst fault on the
# machine. There is ONE exit on purpose, so this pins that: the restore and the
# capture's end both present, and no `return` anywhere inside the body to jump
# over them.
rb = fn('beg_rep_build')
rbb = sq(bare[rb[0]:rb[1]]) if rb else ''
say(rbb != ''
    and 'uint64 was_mute = beg_mute' in rbb
    and 'beg_mute = 1' in rbb
    and 'beg_mute = was_mute' in rbb
    and 'beg_cap_end()' in rbb
    and 'return beg_cap_end()' in rbb
    and rbb.count('return') == 1,
    'building the report restores the console on its single exit')

# ROW 65: DELIVERY MEANS AN ACK, NOT A CLOSE. arshcli's collector sends EXIT only
# after the file is fsynced and renamed under its final name, so that record is
# the one piece of evidence the diagnosis reached somewhere a person can read.
# Accepting the CLOSE alone would report delivery for a transfer whose last
# write failed -- and this is the single code path here whose entire job is to
# be believed about what happened.
#
# BOTH HALVES: a missing EXIT and a non-zero one. A collector that says "I did
# not commit" is not a delivery either, and the obvious implementation reads the
# status byte and never looks at it again.
rs = fn('beg_rep_ship')
rsb = sq(bare[rs[0]:rs[1]]) if rs else ''
say(rsb != ''
    and 'if saw == 0 { return ar_set_err(E_REPORT_NO_ACK) }' in rsb
    and 'if status != 0 { return ar_set_err(E_REPORT_NO_ACK) }' in rsb
    and rsb.rstrip().endswith('return 1 }'),
    'the report is delivered only on a zero exit record from the collector')

# ROW 66: THE COLLECTOR IS PINNED. This connection carries the kernel's own
# internals off the device, so the peer proves it holds the pinned key before a
# byte of that is sent -- arsh_tcp_connect checks the pin before the session goes
# live. The mutation this is really about is passing 0 there, which every other
# test would survive: the report would arrive, at whoever answered.
say(rsb != ''
    and 'arsh_tcp_connect(beg_rep_ip, beg_rep_port, BEG_REP_PIN)' in rsb,
    'the diagnostic report only talks to the pinned collector')

# ROW 67: THE CHUNK COMES FROM THE BINDING'S OWN CAPACITY. arsh_tcp_send refuses
# len + 21 > AT_CAP, so a literal here is a number that has to be kept in step
# with a constant in another file -- and when it drifts, every report fails with
# E_ARSH_RECORD_LONG, on the boot where the report was the only way to find out
# anything.
say(rsb != '' and 'arsh_tcp_cap()' in rsb and 'uint64 chunk = arsh_tcp_cap()' in rsb,
    'the report chunk size is derived from the transport capacity')

# --- ROWS 68-70: THE STAGED IMAGE IS A FALLBACK AND NOT A DEFAULT ------------
#
# Measured on the handset on 2026-09-25 and it cost the night. An armed staged
# image was entered on EVERY cold boot; the one that was armed had a wedged USB
# TX queue, reached its shell, passed its checks and cleared the latch, so every
# power cycle re-entered the same mute kernel. Two things were wrong and both
# are pinned here.

# ROW 68: THE ARM IS SPENT WHEN THE STAGED IMAGE PROVES ITSELF. Clearing only
# the DRAM latch leaves the PMIC bit set, and the bit is what survives a cold
# boot -- so the handset swaps again, and again, with no way to stop it but a
# console that may be the thing that broke. The RTC write is the whole fix and
# it is one line, which is exactly the kind of line a later edit drops.
#
# AND ITS RESULT IS CHECKED. rtc_kstage_arm_write returns 0 when the PMIC did
# not take the write; a handset that believes it is disarmed while the bit is
# still set is back in the loop with nobody expecting it, which is why 366
# exists.
ka = fn('kstage_arrived')
kab = sq(bare[ka[0]:ka[1]]) if ka else ''
say(kab != ''
    and 'kstage_latch_clear()' in kab
    and 'if rtc_kstage_arm_write(0) == 0 {' in kab
    and 'E_KSTAGE_DISARM' in kab,
    'a staged image that arrives spends its arm and checks that it did')

# ROW 69: THE USB CHECK HOLDS ITS ANSWER UNTIL THE QUEUE HAS HAD TIME TO WEDGE.
# "Bytes flowed once" is not the property and reading it as one is what let a
# mute console pass: the buffered boot log drains the instant the host attaches,
# and the queue stops afterwards. So the evidence is LATCHED -- that observation
# is real and must survive being asked again -- and the answer is withheld until
# the settle, then decided against the driver's live state.
#
# AND A WEDGE IS HL_FAIL. Not UNKNOWN: only FAIL reaches a BAD verdict, and only
# a BAD verdict resets a jumped kernel into the flashed one. An UNKNOWN here
# would be a handset that notices it is mute and does nothing about it.
ub = fn('beg_hl_eval_usb')
ubb = sq(bare[ub[0]:ub[1]]) if ub else ''
say(ubb != ''
    and 'beg_usb_flowed = 1' in ubb
    and 'if beg_usb_flowed == 0 { return HL_PENDING }' in ubb
    and 'BEG_HL_USB_SETTLE' in ubb
    and 'if mtu3_tx_wedged() != 0 { return HL_FAIL }' in ubb
    and 'HL_PASS' in ubb
    and ubb.index('BEG_HL_USB_SETTLE') < ubb.index('mtu3_tx_wedged()')
    and ubb.rstrip().endswith('return HL_PASS }'),
    'the usb check latches that bytes flowed and only judges the queue after the settle')

# ROW 69b: AND A QUEUE WITH NO HOST IS NOT A WEDGE. Measured over the radio on
# 2026-09-25 with the cable idle: `stuckmax 1463508  restart 0  busy 0  dtr 0`.
# A million and a half consecutive polls with an uncollected descriptor and
# nothing wrong -- no host had the port open, so nothing was draining the ring
# and the queue was doing exactly what it should.
#
# THE PREDICATE MUST SAY SO ITSELF. Its only caller today reaches it solely when
# attached, so dropping this changes no behaviour and no runtime test -- which
# is precisely why it needs a rule. Its answer feeds a BAD verdict that RESETS
# the handset, and a predicate that is wrong on its own terms is one the next
# caller will be wrong with.
mw_wedged = mfn('mtu3_tx_wedged')
say(mw_wedged != ''
    and order(sq(mw_wedged),
              'if usb_cdc_attached() == 0 { return 0 }',
              'if mtu3_d_txbusy == 0 { return 0 }',
              'MTU3_TXSTUCK_KICK'),
    'a stalled queue with no host attached is not reported as a wedge')

# --- ROWS 78-79: ONE SOCKET, AND WHO MAY HAVE IT ----------------------------
#
# net/tcp.kr has ONE control block. A listener occupies it, so the moment the
# inbound shell is up, tcp_connect returns E_TCP_BUSY and EVERY outbound command
# on the board fails -- the report, `net get`, `net arsh`, `netload`. That is
# not a ceiling somebody might hit one day; it is what the board does as soon as
# a shell is configured.

# ROW 78: EVERY COMMAND THAT TAKES THE SOCKET ASKS FIRST. Each must take the
# socket before it uses it. A new command written without the claim works
# perfectly until somebody configures a shell, and then fails with an errno that
# names the symptom and not the cause.
#
# THE COUNTED SET IS EVERY SOCKET-TAKING OPERATION, NOT JUST THE OUTBOUND ONES,
# and that widening is what this row was missing. It counted `http_get` and
# `arsh_tcp_connect` only, so `usbnet serve` -- a tcp_listen with no claim in
# front of it -- sat here green for weeks while being broken in exactly the way
# the row describes. A listener occupies the single control block just as a
# dialler does; the direction of the connection was never the thing that
# mattered. tcp_listen and http_txsend are counted now.
#
# COUNTED, NOT MERELY PRESENT, so adding an eighth call site without a claim is
# a red row rather than a discovery in the field.
# beg_net_claim's OWN BODY IS EXCISED, the same rule the rate hooks follow: it
# calls arsh_srv_yield to do its job, and counting that would make the helper
# look like a call site. `(?<!fn )` drops the definitions.
_ncl = fn('beg_net_claim')
_outer_n = bare[:_ncl[0]] + bare[_ncl[1]:] if _ncl else bare
_dial = re.findall(r'(?<!fn )(?:http_get|http_txsend|arsh_tcp_connect|tcp_listen)\(', _outer_n)
_claim = re.findall(r'(?<!fn )(?:beg_net_claim|arsh_srv_yield)\(\)', _outer_n)
say(len(_dial) == 7 and len(_claim) == 7,
    'every command that takes the single socket claims it first (%d uses, %d claims)'
    % (len(_dial), len(_claim)))

# ROW 79: AND A LIVE SESSION REFUSES RATHER THAN YIELDS. The obvious
# implementation stops the server and restarts it afterwards, and it is wrong in
# a way that is hard to see: the outbound command may BE a command from the
# remote client, arriving through this very socket. Yielding would close the
# connection the caller is speaking on, so the reply it waits for could never
# arrive and the session would die unexplained at both ends.
#
# AND THE SOCKET COMES BACK IN ONE PLACE. beg_rep_ship alone has five returns;
# a release beside each is one forgotten away from a handset with no inbound
# shell for the rest of the boot and nothing saying so.
ayd = mas('arsh_srv_yield')
apoll = fn('beg_asrv_poll')
apb = sq(bare[apoll[0]:apoll[1]]) if apoll else ''
say(ayd != ''
    and 'if arsh_srv_busy() != 0 { return 0 }' in sq(ayd)
    and order(sq(ayd), 'arsh_srv_busy()', 'arsh_srv_stop()')
    and apb != ''
    and 'if arsh_srv_yielded() != 0 { arsh_srv_resume() }' in apb
    and bare.count('arsh_srv_resume()') == 1,
    'a live session keeps the socket and the loop is the only place it comes back')

# ROW 80: A COMMAND ENDS, THE SESSION DOES NOT. arsh_srv_reply_done used to send
# EXIT and then CLOSE and relisten, so every command cost its own TCP connection
# and its own handshake -- X25519, two Ed25519 operations and a round trip. At
# the 100-500 ms this handset sits at over WiFi, that is what made `arsh`'s
# prompt a sequence of one-shots rather than a shell.
#
# THE EXIT MUST STILL BE THERE AND MUST STILL COME FIRST: a command whose result
# nobody can state is a failure to the client, which is the whole reason the
# record exists. What must NOT be there is the CLOSE, or the relisten -- either
# one puts the per-command teardown straight back, and the client would go on
# working, just slowly, which is exactly the kind of regression nothing notices.
rd = mas('arsh_srv_reply_done')
say(rd != ''
    and 'arsh_srv_send(arsh_ch_exit(), sb, 1)' in sq(rd)
    and 'arsh_ch_close()' not in sq(rd)
    and 'arsh_srv_relisten()' not in sq(rd)
    and 'as_state = ASRV_READY' in sq(rd),
    'a finished command returns to READY instead of closing the session')

# ROW 81: AND THE CLIENT ENDS ON THE EXIT. Both of this board's arsh clients
# waited for a CLOSE that the server above no longer sends; each would have sat
# there until its deadline. Counted rather than merely present, so a third
# client written to the old shape is a red row and not a hang in the field.
_exit_ends = re.findall(r'(?:saw|asaw) = 1\s*\n\s*(?://[^\n]*\n\s*)*(?:running|arunning) = 0', bare)
say(len(_exit_ends) == 2,
    "both of the board's arsh clients end a command on its EXIT record")

# ROW 82: A SESSION WHOSE PEER HAS GONE MUST NOT KEEP THE SOCKET. net/tcp.kr has
# ONE control block, so a peer that vanishes without a CLOSE takes the whole
# board off the network -- no inbound shell, and no outbound `net get`, `net
# arsh` or reporter either -- until it reboots.
#
# THIS WAS MEASURED, NOT IMAGINED. A client frozen mid-session left the server
# in ASRV_READY and a second client could not connect at all. The abrupt case
# was always fine: a killed client's host sends a FIN. Out of radio range there
# is no FIN, and the deadline above deliberately exempts READY.
#
# THE CHECK MUST COME BEFORE THE READ, because a peer that has gone will never
# send the record that would otherwise trigger it. And as_seen has to be
# refreshed in BOTH places: on a record, and when a command finishes -- a
# command that runs longer than the deadline sends nothing while it works, and
# would otherwise lose its session the instant it succeeded.
ap2 = mas('arsh_srv_poll')
rd2 = mas('arsh_srv_reply_done')
_ready = sq(ap2)[sq(ap2).index('if as_state == ASRV_READY {'):] if ap2 and 'if as_state == ASRV_READY {' in sq(ap2) else ''
say(_ready != ''
    and 'sys_ticks() - as_seen > ASRV_IDLE * as_hz' in _ready
    and _ready.index('as_seen > ASRV_IDLE') < _ready.index('arsh_srv_try_recv()'),
    'a session that has gone quiet is reclaimed, and the check precedes the read')
say(_ready != '' and 'as_seen = sys_ticks()' in _ready
    and rd2 != '' and 'as_seen = sys_ticks()' in sq(rd2),
    'the idle clock is refreshed by a record AND by a finished command')

# ROW 84: THE BOOT-TIME JOIN DOES NOT WRITE ITS TRANSCRIPT ONTO THE PANEL.
# At boot the sink is BEG_SINK_BOTH, which is right for a boot log and wrong
# for `wifi auto`: firmware download, a two-band scan, association and DHCP,
# line by line, so the first thing the handset showed its owner was a wall of
# join transcript. Reported from the glass, and invisible over USB -- the cable
# is only ever attached AFTER boot, which is the one moment this cannot happen.
# `fn`, NOT `mfn`: mfn searches mtu3.kr and this function lives in begonia.kr,
# so the first version of this row returned an empty body and failed against a
# correct tree. A matcher that looks in the wrong file fails the same way a real
# defect does.
_nbp = fn('beg_netboot_poll')
nbp = bare[_nbp[0]:_nbp[1]] if _nbp else ''
say(nbp != ''
    and 'beg_sink = BEG_SINK_USB' in nbp
    and 'beg_sink = was_sink' in nbp
    and nbp.index('BEG_SINK_USB') < nbp.index('beg_sh_exec(BEG_NETBOOT_CMD()')
    and nbp.index('beg_sh_exec(BEG_NETBOOT_CMD()') < nbp.index('beg_sink = was_sink'),
    'the boot join sends its detail to the cable, not the panel')


# ROW 70: AND THE SETTLE FITS INSIDE THE CHECK'S OWN DEADLINE. Hold the answer
# past 20 s and the check times out as UNDECIDED (code 343) instead of failing
# -- a different report, and not one that resets anything. The two numbers are
# written in different places, so nothing but this compares them.
_st = re.search(r'static uint64 BEG_HL_USB_SETTLE = (\d+)', bare)
_dl = re.search(r'hl_add\(BEG_HL_USB,\s*"[^"]*",\s*(\d+)\)', src)
say(_st is not None and _dl is not None and int(_st.group(1)) < int(_dl.group(1)),
    'the usb settle resolves before the usb deadline expires')

# --- ROWS 71-72: THE KNOWN-GOOD SLOT IS A FALLBACK AND NOT A PREFERENCE ------
#
# The second of the two mechanisms that can hand a boot away, with the same
# mistake as the first and a worse consequence. fb_try_good used to enter any
# known-good slot whose stamp differed from the running kernel, on every boot,
# unconditionally -- so a freshly flashed kernel booted, was found to differ
# from a slot promoted days earlier, and handed the boot straight back to the
# older image. Measured 2026-09-25: flashed 20260925-022646 and the handset
# reported running 20260925-003330 sixteen seconds later. `fastboot flash`
# reported success and changed nothing that ran.

# ROW 71: AUTOMATIC ENTRY NEEDS A REASON, NOT AN OPPORTUNITY. The running kernel
# runs unless it is condemned by name in bad.lst, or has failed to reach a
# healthy verdict FB_GOOD_AFTER times running -- the watchdog's own counter, and
# the only evidence a handset with no console can gather about itself.
#
# BEFORE THE RECORD IS READ. Not for speed: fb_good_read and fb_good_verify cost
# a full 13.5 MB read, and a boot that was never going to fall back must not pay
# ten seconds to discover it.
ftg = mfb('fb_try_good')
say(ftg != ''
    and 'fb_bad_has(mine)' in ftg
    and 'begonia_boot_attempts() < FB_GOOD_AFTER' in ftg
    and 'fb_good_read()' in ftg
    and ftg.index('begonia_boot_attempts() < FB_GOOD_AFTER') < ftg.index('fb_good_read()'),
    'the known-good slot is entered only against evidence and before the slot is read')

# ROW 72: AND THE FALLBACK GETS ITS CHANCE BEFORE THE HANDSET GIVES UP.
# begonia_boot_attempts sends the phone to fastboot at 3. A threshold at or
# above that means the one automatic recovery this board has could only ever
# fire on the boot that had already stopped trying to recover automatically --
# which is to say never. Two numbers, two files, and nothing else compares them.
_fga = re.search(r'static uint64 FB_GOOD_AFTER = (\d+)', fbsrc)
_wdt = re.search(r'uint64 wdt_tries = begonia_boot_attempts\(\)\s*if wdt_tries >= (\d+)', sq(bare))
say(_fga is not None and _wdt is not None and int(_fga.group(1)) < int(_wdt.group(1)),
    'the known-good fallback fires before the handset gives up and goes to fastboot')

# --- ROWS 73-77: THE INBOUND SHELL -------------------------------------------
#
# A shell onto the handset over the radio. It runs no arbitrary programs -- it
# feeds the built-in dispatcher, which is the surface the USB cable already
# offers unauthenticated to anyone who plugs in. What changes is REACH, and
# every rule here is about the window before a peer is trusted. None of it is
# visible to a runtime test on a friendly network, which is the whole reason
# these are read from source.

# ROW 73: AUTH COMES FIRST, AND EXACTLY ONE RECORD IS READ. Not "read until an
# auth turns up": a peer that sends an EXEC first and an AUTH second must be
# refused, or "before anything else is honoured" is aspiration. The ordering IS
# the property, so the row pins that the opcode test precedes every other thing
# the AUTH state can do.
ap = mas('arsh_srv_poll')


def brace_block(t, opener):
    """The body of `opener { ... }` inside t, or '' if it is not there."""
    i = t.find(opener)
    if i < 0:
        return ''
    ob = t.find('{', i)
    if ob < 0:
        return ''
    d = 0
    for k in range(ob, len(t)):
        if t[k] == '{':
            d += 1
        elif t[k] == '}':
            d -= 1
            if d == 0:
                return t[ob + 1:k]
    return ''


# SCOPED TO THE AUTH BRANCH, and the first draft was not. It compared positions
# across the whole function, so a mutant that inserted an `if as_opcode ==
# arsh_ch_exec() { ... return 1 }` ABOVE the auth test left both of the compared
# strings exactly where they were and the row stayed green -- a peer's EXEC ran
# and the refusal came afterwards. The property is not "the auth test precedes
# the signature test"; it is that NOTHING ELSE IS ACTED ON in this state. So the
# branch is cut out and read on its own, and it may contain no request opcode
# and no path that returns work to the caller.
apa = brace_block(sq(ap), 'if as_state == ASRV_AUTH {')
say(apa != ''
    and order(apa, 'if as_opcode != arsh_ch_auth() {',
              'arsh_auth_check(as_pt + 1, as_paylen, as_ctx)',
              'arsh_srv_trust_has(arsh_auth_key(as_pt + 1))')
    and 'arsh_ch_exec' not in apa
    and 'return 1' not in apa,
    'the inbound shell demands an auth record first and acts on nothing else in that state')

# ROW 74: A VALID SIGNATURE IS NOT ENOUGH. Anybody can make one -- it is their
# own key signing a real session. Only the allow-list stands between a stranger
# and the dispatcher, so the trust test must be present AND must follow the
# signature test rather than replace it.
# `order`, NOT `.index`, and this row is why the helper exists. The mutant that
# deletes the allow-list check removes one of the two strings being compared, so
# `.index` raised ValueError -- the reader died, printed no FAIL for any row,
# and the campaign scored the mutant on whatever had already printed. A rule
# that cannot survive the mutation it exists to catch is not a rule.
say(apa != ''
    and order(apa, 'arsh_auth_check(as_pt + 1, as_paylen, as_ctx)',
              'arsh_srv_trust_has(arsh_auth_key(as_pt + 1))'),
    'a verified signature is still checked against the allow-list')

# ROW 75: AN EMPTY ALLOW-LIST DOES NOT LISTEN AT ALL. The direction is the
# safety of the whole thing: "the file was not there" is what a wrong path, an
# unmounted volume or a skipped step looks like, and it must never become the
# configuration that lets anybody in. Refusing to START is stronger than
# refusing every caller, and it is the difference between an operator who knows
# they have no shell and one who believes they have a locked one.
st = mas('arsh_srv_start')
say(st != ''
    and 'if as_key_set == 0 { return ar_set_err(E_ASRV_LISTEN) }' in sq(st)
    and 'if as_trust_n == 0 { return ar_set_err(E_ASRV_AUTH) }' in sq(st)
    and sq(st).index('as_trust_n == 0') < sq(st).index('tcp_listen(port)'),
    'the inbound shell refuses to listen with no host key or an empty allow-list')

# ROW 76: AN UNAUTHENTICATED PEER CANNOT HOLD THE SOCKET. net/tcp.kr has ONE
# control block, so a peer that connects and says nothing denies the service for
# the rest of the boot -- the cheapest denial available against a listener with
# one socket, and therefore the one worth bounding. The deadline must NOT apply
# to READY: a session that has proved who it is may sit idle as long as its
# operator likes.
say(ap != ''
    and 'if as_state != ASRV_READY && as_state != ASRV_PUT && as_state != ASRV_PUT_DRAIN {' in sq(ap)
    and 'ASRV_DEADLINE * as_hz' in sq(ap)
    and 'arsh_srv_relisten()' in sq(ap),
    'an unauthenticated peer is timed out and the socket goes back to listening')

# ROW 77b: AND THE DEADLINE EXEMPTS A FILE PUSH AS WELL AS AN IDLE SESSION.
# A push is an authenticated client streaming a file that can be many megabytes
# over WiFi -- it legitimately runs past ASRV_DEADLINE, and it only ever reaches
# PUT from READY, so the peer is already proven. Left un-exempt, a big transfer
# would be torn down mid-flight and read as an unauthenticated peer holding the
# socket. The `&& as_state != ASRV_PUT` above is the whole of it, so this pins
# that PUT is named in the exemption and not merely present as a state.
say(ap != ''
    and 'as_state != ASRV_PUT' in sq(ap)
    and sq(ap).index('as_state != ASRV_PUT') < sq(ap).index('ASRV_DEADLINE * as_hz'),
    'a file push is exempt from the unauthenticated-peer deadline, like an idle session')

# ROW 77: A RECORD IS REFUSED ON SIZE BEFORE A BYTE IS COPIED. The length prefix
# is authenticated -- it is the AAD -- but authentication happens AFTER the
# bytes are in the buffer, so a declared length larger than the buffer has to be
# caught by size alone or it is a write past the end. It is the one field an
# unauthenticated peer controls, which makes the ordering the whole rule.
tr = mas('arsh_srv_try_recv')
say(tr != ''
    # ONE SPACE, NOT TWO. sq() collapses runs of blanks, and the source writes
    # `ar_set_err(...)  return 2` with two -- a pinned string carrying the
    # source's spacing can never match text the reader has already normalised.
    and 'if ptlen + 20 > AS_CAP { ar_set_err(E_ASRV_PROTO) return 2 }' in sq(tr)
    and 'arsh_open(as_ctx, 1, as_wire, ptlen + 20, as_pt, AS_CAP)' in sq(tr)
    and sq(tr).index('ptlen + 20 > AS_CAP')
        < sq(tr).index('while i < ptlen + 20 { store8(as_wire')
    and 'if arsh_ch_allowed(as_opcode, 1) == 0' in sq(tr),
    'an oversized record is refused before it is copied and the direction rule is enforced')

# --- ROWS 78a-78f: THE AUTHENTICATED FILE PUSH -------------------------------
#
# A file arrives over the same authenticated session as a command -- the way
# firmware and kernels reach the handset when the USB cable is the thing in
# question. It lands bytes in the upload staging buffer and nothing else: RUNNING
# them is still a separate typed command. None of the rules below is visible to a
# small friendly transfer on a test network -- the window overflow needs
# megabytes, the staging teardown needs an interrupted push, the checksum
# ordering needs a corrupt one -- which is why they are read from source.

# ROW 78a: A MULTI-MEGABYTE PUSH DOES NOT WEDGE ON THE RECEIVE WINDOW. The
# server used to track a running read offset into a fixed 2 MiB buffer and never
# free it; a push crossing 2 MiB shut the advertised window and stalled forever.
# Every complete record -- and the 32-byte ephemeral key at KEX -- is now
# consumed and discarded, so the window reopens and the transfer flows. `not in
# assrc` (the stripped source) is the drift guard: reintroduce ANY running
# offset and the row goes red, because the wedge is exactly a retained offset.
say(tr != ''
    and 'tcp_rx_discard(ptlen + 20)' in sq(tr)
    and 'uint64 base = tcp_rx_base()' in sq(tr)
    and 'tcp_rx_discard(32)' in sq(ap)
    and 'as_rx_pos' not in assrc,
    'the inbound shell discards each consumed record so a multi-megabyte push cannot fill the window')

# ROW 78b: ENTERING A PUSH RETURNS 3, NOT 0, AND THE HEADER IS VALIDATED FIRST.
# The push overwrites the same staging buffer a completed image lives in, so the
# board must tear down the record vouching for that image BEFORE a byte lands --
# 3 is the signal, returned the instant the push is accepted and before any data
# is stored. The one field the peer controls, the declared length, is bounded
# here: zero and past-the-buffer are refused, and a board that wired no sink
# refuses outright.
say(ap != ''
    and 'as_state = ASRV_PUT return 3' in sq(ap)
    and 'if as_put_base == 0 {' in sq(ap)
    and 'if hl == 0 {' in sq(ap)
    and 'if hl > as_put_cap {' in sq(ap),
    'a push validates its header, refuses no-sink and oversize, and returns 3 to let the board clear staging first')

# ROW 78c: A PUSH THAT OVERRUNS ITS DECLARED LENGTH IS REFUSED BEFORE THE STORE.
# The buffer is sized to the cap and the declared length was already bounded by
# it, but a peer that sends MORE than it declared must be refused rather than
# wrapped or clamped -- the check precedes the copy into the sink.
say(ap != ''
    and 'if as_put_got + as_paylen > as_put_len {' in sq(ap)
    and 'store8(as_put_base + as_put_got + j, load8(arsh_srv_payload() + j))' in sq(ap)
    and sq(ap).index('as_put_got + as_paylen > as_put_len')
        < sq(ap).index('store8(as_put_base + as_put_got + j'),
    'a push that overruns its declared length is refused before a byte is stored')

# ROW 78d: THE DEADLINE EXEMPTS A PUSH -- AND ITS DRAIN -- THE SAME WAY IT
# EXEMPTS AN IDLE SESSION. A push is an authenticated client streaming megabytes
# and legitimately outlives the pre-auth deadline; the drain that swallows a
# refused push's in-flight tail must be exempt too, or a refused oversize push
# is torn down as if the peer were unauthenticated. Both names must appear in
# the one guard, so a mutant that drops either is caught.
say(ap != ''
    and 'if as_state != ASRV_READY && as_state != ASRV_PUT && as_state != ASRV_PUT_DRAIN {' in sq(ap),
    'a file push and its drain are exempt from the unauthenticated-peer deadline')

# ROW 78e: THE BOARD CLEARS THE STAGING RECORD THE INSTANT A PUSH IS ACCEPTED.
# On code 3 -- before the first byte -- the record that vouches for a staged
# image is torn down and the length zeroed, so an interrupted push leaves
# "nothing staged" rather than a half-overwritten image wearing the old one's
# length and checksum. And the finalise is bracketed like the exec path and pets
# the watchdog before its full-image checksum walk.
apoll2 = fn('beg_asrv_poll')
apb2 = sq(bare[apoll2[0]:apoll2[1]]) if apoll2 else ''
say(apb2 != ''
    and order(apb2, 'if pr == 3 {', 'beg_stl_clear()', 'fg_st[7] = 0', 'store64(beg_upload_base(), 0)')
    and order(apb2, 'if pr == 2 {', 'beg_rate_cmd_begin()', 'begonia_wdt_pet()', 'beg_asrv_put_finish()', 'beg_rate_cmd_end()'),
    'the board clears its staging record before a byte lands and brackets the finalise checksum')

# ROW 78f: AND THE LENGTH HEADER IS PUBLISHED ONLY AFTER THE CHECKSUM MATCHES.
# fg_st[7] and the length prefix are what a loader reads to find a staged image;
# writing them before the checksum is confirmed is a window in which a loader
# could act on unverified bytes. The publish sits inside the match branch,
# strictly after the FNV is compared.
pf2 = fn('beg_asrv_put_finish')
pfb2 = sq(bare[pf2[0]:pf2[1]]) if pf2 else ''
say(pfb2 != ''
    and order(pfb2, 'beg_fnv1a(beg_upload_base() + 8, len)', 'if got == arsh_srv_put_fnv() {', 'store64(beg_upload_base(), len)', 'fg_st[7] = len'),
    'the pushed length header is published only after the checksum matches')

# ROW 78g: A REFUSED PUT HEADER DRAINS, IT DOES NOT FAULT. The client streams
# the file immediately behind the header, so several data records are in flight
# by the time it hears a refusal. If the refusal returned the server to READY,
# each of those records -- a PUT whose payload is not the 16-byte header --
# would be counted a protocol fault and tear the session down, logging an
# operator who pushed a too-big file as a peer hammering the parser. So every
# refusal site routes through arsh_srv_refuse_put, which parks in ASRV_PUT_DRAIN
# (never READY), and the drain swallows the leftover records to a CLOSE without
# a single proto fault. The `not in` and the count are the drift guards: return
# to READY at any site, or fault inside the drain, and this goes red.
rf = mas('arsh_srv_refuse_put')
drain = brace_block(sq(ap), 'if as_state == ASRV_PUT_DRAIN {')
# SCOPED AND LITERAL, the way the AUTH row is, because the loose version passed
# three mutants: an EXEC inserted in the drain (it would RUN on the board), a
# reply_done appended to refuse_put (state goes back to READY and the whole bug
# returns), and the two exit branches gutted to bare `return 0` (the socket is
# stranded until idle). So: refuse_put must reach DRAIN and never READY and
# never call reply_done; the drain block may fault nothing, run nothing (no
# request opcode, no return of work to the caller), and its two ways out are
# pinned by their exact text so replacing either with a bare return is caught.
say(rf != ''
    and 'as_state = ASRV_PUT_DRAIN' in sq(rf)
    and 'as_state = ASRV_READY' not in sq(rf)
    and 'arsh_srv_reply_done' not in sq(rf)
    and sq(ap).count('arsh_srv_refuse_put(') == 3
    and drain != ''
    and 'arsh_srv_proto_fault' not in drain
    and 'arsh_ch_exec' not in drain
    and 'return 1' not in drain
    and 'return 2' not in drain
    and 'return 3' not in drain
    and 'if rdn == 2 { arsh_srv_relisten() return 0 }' in drain
    and 'if as_opcode == arsh_ch_close() { arsh_srv_relisten() return 0 }' in drain,
    'a refused push parks in drain, never returns to READY, and swallows its tail to a CLOSE without running or faulting anything')

# --- ROWS 79a-79c: THE DVFS GOVERNOR AND ITS SHARED WRITE PATH ---------------
#
# The OS moves the CPU rails by load, and NONE of this can be seen on a runner:
# the write path touches the PMIC, and the governor writes voltage with nobody
# at the keyboard. So the safety is read from source: the one clock+rail
# ordering, and that the governor is opt-in, decides from the proven arithmetic,
# and writes only on a real change.

# ROW 79a: THE ONE SAFE-ORDER PATH, RAISE-BEFORE-CLOCK AND CLOCK-BEFORE-RAIL.
# beg_dvfs_apply is the single place both `cpufreq` and the governor move a
# cluster. Raising, the rail is set BEFORE the PLL word (never clock up on an
# unraised rail); lowering, the PLL word lands, then a settle, THEN the rail
# drops (never drop the rail under a clock still running fast). And the
# direction is taken from a read that is refused when masked -- a timed-out
# 0xFFFFFFFF must not read as "already at the top" and invert the order.
_da = fn('beg_dvfs_apply')
da = sq(bare[_da[0]:_da[1]]) if _da else ''
say(da != ''
    and order(da, 'if dir == VPROC_RAIL_RAISE {', 'pwrap_vproc_set_code(', 'store32(con1,')
    and order(da, 'store32(con1,', 'a64_delay_us(100)', 'pwrap_vproc_set_code(')
    and 'if raw == 0xFFFFFFFF { cur_valid = 0 }' in da,
    'the DVFS apply raises the rail before the clock, lowers the clock before the rail, and never trusts a masked read')

# ROW 79b: THE GOVERNOR IS OPT-IN, DECIDES FROM THE PROVEN ARITHMETIC, AND MOVES
# THE RAILS ONLY ON A CHANGE. gov_on gates the whole poll; the load comes from
# the run queue; the level is vproc_gov_level (host-proven); HOLD and an
# unchanged level both return without a write, so a steady load or a steady idle
# costs no PMIC traffic.
_gp = fn('beg_govern_poll')
gp = sq(bare[_gp[0]:_gp[1]]) if _gp else ''
say(gp != ''
    and 'if gov_on == 0 { return }' in gp
    and 'if want == VPROC_GOV_HOLD { return }' in gp
    and 'if want == gov_level { return }' in gp
    and order(gp, 'sched_running_n() + sched_queued_n()', 'vproc_gov_next_idle(', 'vproc_gov_level(', 'beg_govern_apply_level(')
    # THE LEVEL IS COMMITTED ONLY ON A SUCCESSFUL MOVE, so a refused rail is
    # retried, not recorded. A bare `gov_level = want` before the apply is the
    # regression this forbids, so the assignment must appear only guarded.
    and 'if beg_govern_apply_level(want) != 0 { gov_level = want }' in gp,
    'the governor is opt-in, samples the run queue, decides from vproc_gov_level, and records a level only when the move landed')

# ROW 79c: AND IT IS OFF AT BOOT. It is the one rail write with nobody at the
# keyboard, so its default must be OFF -- an `on` that shipped as the default
# would scale voltage on every boot with no one having asked.
say(bare.count('static uint64 gov_on = 0') == 1
    and 'gov_on = 1' in bare,
    'the DVFS governor is off at boot and only an explicit `govern on` arms it')

# ROW 79d: THE ASYNC PRODUCER FIRES AND RETURNS. The governor's boost half is
# only reachable if the run queue can be occupied WHILE the main loop keeps
# polling; the blocking `sched` self-test spins the main loop until the queue
# drains, so it starves the poll. `sched bg` submits, posts workers, and returns
# without a drain-wait -- it must NOT contain the busy-poll the blocking path
# uses (a64_smp_busy, which now lives only in the shared start helper and the
# blocking loop, never in bg's own body), or it would be another blocking call
# and the governor would never see load. It also refuses a concurrent batch,
# since sched_init would clobber the records live workers complete into.
_bg = fn('beg_do_sched_bg')
bg = sq(bare[_bg[0]:_bg[1]]) if _bg else ''
# NO STRING-LITERAL BODIES: strip() blanks them, so the fn_addr(...) targets are
# matched by the call shape alone, never by the name inside the quotes. And the
# "returns without waiting" is pinned by the ABSENCE of the blocking path's
# drain-wait signature (a64_smp_fault_vector) -- bg uses a64_smp_busy only in its
# bounded start guard, never in a wait loop, so that identifier is the right one.
say(bg != ''
    and 'sched_queued_n() + sched_running_n()' in bg
    and 'sched_submit(fn_addr(' in bg
    and 'a64_smp_post(k, fn_addr(' in bg
    and 'a64_smp_fault_vector' not in bg,
    'sched bg submits and posts workers, refuses a concurrent batch, and returns without a drain-wait so the governor poll keeps running')

# ROW 79e: THE PRODUCER KICKS THE GOVERNOR UP BEFORE DISPATCHING. Measured on the
# handset: a saturating run-queue batch starves the main loop, so the governor
# poll cannot sample the load and never raises the clocks -- moves stayed 1.
# The fix is event-driven: raise NOW, from the producer on the still-free core,
# BEFORE the workers are posted. So beg_govern_kick must raise to HI when the
# queue is non-empty (guarded by gov_on), and the producer must call it before
# the post loop, not after.
_kk = fn('beg_govern_kick')
kk = sq(bare[_kk[0]:_kk[1]]) if _kk else ''
say(kk != ''
    and 'if gov_on == 0 { return }' in kk
    and 'if sched_running_n() + sched_queued_n() == 0 { return }' in kk
    and 'beg_govern_apply_level(VPROC_GOV_HI)' in kk
    and bg != ''
    and 'beg_govern_kick()' in bg
    and bg.index('beg_govern_kick()') < bg.index('a64_smp_post(k, fn_addr('),
    'the producer raises the clocks via beg_govern_kick before it dispatches, since the saturating batch would starve the poll')

# ROW 79f: THE RUN-QUEUE SAFETY GUARDS THE ASYNC PRODUCER MADE NECESSARY. Once a
# batch can be in flight, the blocking `sched` must refuse rather than sched_init
# over live workers (its clobber corrupts the queue); the worker must feed the
# watchdog, because a fire-and-return batch can starve the main loop that
# otherwise pets it; and bg must cap a single job so the gap between per-job pets
# stays inside the 31 s window. All three are absent-before / present-after.
_ds = fn('beg_do_sched')
ds = sq(bare[_ds[0]:_ds[1]]) if _ds else ''
_w = fn('beg_sched_worker')
w = sq(bare[_w[0]:_w[1]]) if _w else ''
say(ds != '' and w != '' and bg != ''
    and 'if sched_queued_n() + sched_running_n() != 0 {' in ds
    and 'begonia_wdt_pet()' in w
    and 'if iters > 500000000 { iters = 500000000 }' in bg,
    'the blocking sched refuses an in-flight batch, the worker feeds the watchdog, and bg caps a single job')
PYEOF

)"
HLN=0
while IFS= read -r hll; do
    case "$hll" in
        "PASS "*) PASS=$((PASS+1)); HLN=$((HLN+1)); echo "  PASS: handset health rule: ${hll#PASS }" ;;
        "FAIL "*) FAIL=$((FAIL+1)); HLN=$((HLN+1)); echo "  FAIL: handset health rule: ${hll#FAIL }" ;;
        *) FAIL=$((FAIL+1)); echo "  FAIL: the handset health reader said: $hll" ;;
    esac
done <<< "$HLOUT"
if [ "$HLN" = "118" ]; then PASS=$((PASS+1)); echo "  PASS: all 118 handset health rules were evaluated"
else FAIL=$((FAIL+1)); echo "  FAIL: only $HLN handset health rules were evaluated (want 118)"; fi

# THE HANDSET JOURNAL'S STRUCTURAL RULES, from source for the same reason as the
# row above. Several guard paths the handset must never take for real -- a
# format, a failed jr_start, a dead timer -- so a runtime check would mean
# damaging the owner's phone. One rule reads tools/ and the gate scripts: none may
# contain the handset's partition-wide write commands, so no automated path can
# type them. tools/check_begonia_journal.py prints one PASS or
# FAIL line per rule and each becomes a row here, so a new rule is a new row
# without editing this file. Fewer than 19 lines is a FAIL of its own: a checker
# that stopped parsing would otherwise report nothing and look green.
# tools/mutate_journal.sh breaks each rule once and requires it to go red.
BJOUT="$(python3 "$DIR/tools/check_begonia_journal.py" "$BEGSRC" 2>&1)"
BJN=0
while IFS= read -r bjl; do
    case "$bjl" in
        "PASS "*) PASS=$((PASS+1)); BJN=$((BJN+1)); echo "  PASS: handset journal rule: ${bjl#PASS }" ;;
        "FAIL "*) FAIL=$((FAIL+1)); BJN=$((BJN+1)); echo "  FAIL: handset journal rule: ${bjl#FAIL }" ;;
        *) FAIL=$((FAIL+1)); echo "  FAIL: check_begonia_journal.py said: $bjl" ;;
    esac
done <<< "$BJOUT"
if [ "$BJN" -ge 19 ]; then PASS=$((PASS+1)); echo "  PASS: all $BJN handset journal rules were evaluated"
else FAIL=$((FAIL+1)); echo "  FAIL: only $BJN handset journal rules were evaluated (want 19)"; fi

# THE FORMAT FLAG, ON THIS SIDE. fs_mkfs refuses a volume that is not the
# ramdisk unless `fs_mkfs_confirm` was set (342, core/arfs.kr), and the flag is
# the whole guard: whoever can set it can format the owner's disk. On the
# handset check_begonia_journal.py's `mkfs-confirm-only-in-the-hand-gated-format`
# holds it to one site inside the handset's hand-gated format command (which
# this file may not spell: the rule above forbids any gate script from carrying
# a partition-wide write a human is supposed to type). This is the same rule
# for the x86_64 kernel, which legitimately has TWO -- `crypt format` (the
# volume was rewritten from block 0 a line earlier) and the boot's "this device
# carries no ArFS at all" branch.
#
# THE SECOND HALF OF THE RULE IS WHAT MAKES IT MORE THAN A COUNT: the flag has
# to sit on the line immediately above the fs_mkfs() call it authorises, so it
# cannot be set in one place and consumed somewhere a reader cannot see. A
# fourth site, or a site that does not sit above a call, is the drift this
# exists to catch -- errtest's mkfs-unconfirmed-refused-342 /
# mkfs-confirmed-past-the-guard / mkfs-confirm-is-consumed rows prove the guard
# itself works, and nothing but this says who may open it.
#
# THE THIRD SITE IS THE TEST'S OWN, in errtest (core/arfs.kr), and it is named
# here rather than waved through by a wildcard: it is the row that proves a
# confirmed call gets past the guard, it runs with the backend set to
# BD_BACKEND_NONE where nothing can be written, and it obeys the same
# above-the-call rule as the two real ones. A second site appearing in that
# file reads exactly like a third site appearing in kernel.kr.
#
# ONE FILE is excluded, boards/begonia/begonia.kr, because the handset checker
# is handed that file and holds it to one site inside the hand-gated format
# handler -- every other .kr under boards/ is swept here. std/ is excluded
# because nothing in it knows this filesystem exists.
# tools/mutate_journal.sh is not a .kr file and is not swept: it writes the
# assignment into a COPY of begonia.kr to prove the handset rule can fail.
echo "=== the format flag: who may set it ==="
MKFSOUT="$(python3 - "$DIR" <<'PYEOF'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
sites = []
bad = []
for f in sorted(root.glob("**/*.kr")):
    rel = f.relative_to(root).as_posix()
    # ONE FILE IS EXCLUDED, NOT ONE DIRECTORY. check_begonia_journal.py is
    # handed begonia.kr and nothing else, so excluding all of boards/ left the
    # other 29 .kr files under boards/begonia/ -- drivers that reach the block
    # layer, blockdev_ufs.kr among them -- covered by neither rule.
    if rel == "boards/begonia/begonia.kr" or rel.startswith(("std/", ".claude/")):
        continue
    lines = f.read_text().splitlines()
    for i, l in enumerate(lines):
        # CODE ONLY. A comment that names the assignment -- fs_mkfs's own
        # header does, and so does this rule's description -- is not a site,
        # and a rule that forbade documenting itself would be worse than none.
        code = l.split("//")[0]
        # ANYWHERE ON THE LINE, not just a line of its own: `fn f() {
        # fs_mkfs_confirm = 1 }` is a site too, and an anchored match let one
        # through when this rule was mutation-tested. `=(?!=)` so a comparison
        # is not read as an assignment.
        m = re.search(r'fs_mkfs_confirm\s*=(?!=)(.*)$', code)
        if m is None:
            continue
        # THE WHOLE VALUE, NOT ITS FIRST TOKEN. Only a bare 0 is exempt -- that
        # is fs_mkfs consuming the flag and the static's own initialiser. A
        # first-token match read `= 0 + 1` as the consume and let the site
        # through, which is how this line came to be written.
        val = m.group(1).strip().rstrip("}").strip()
        if val == "0":
            continue
        sites.append("%s:%d" % (rel, i + 1))
        nxt = lines[i + 1] if i + 1 < len(lines) else ""
        if "fs_mkfs()" not in nxt:
            bad.append("%s:%d" % (rel, i + 1))
print("KERNEL %d" % len([s for s in sites if s.startswith("kernel.kr:")]))
print("ERRTEST %d" % len([s for s in sites if s.startswith("core/arfs.kr:")]))
print("STRAY %s" % ",".join(s for s in sites
                            if not s.startswith(("kernel.kr:", "core/arfs.kr:"))))
print("NOTABOVE %s" % ",".join(bad))
PYEOF
)"
MKFSN="$(printf '%s\n' "$MKFSOUT" | sed -n 's/^KERNEL //p')"
MKFSE="$(printf '%s\n' "$MKFSOUT" | sed -n 's/^ERRTEST //p')"
MKFSOTH="$(printf '%s\n' "$MKFSOUT" | sed -n 's/^STRAY //p')"
MKFSBAD="$(printf '%s\n' "$MKFSOUT" | sed -n 's/^NOTABOVE //p')"
if [ "${MKFSN:-0}" = "2" ] && [ "${MKFSE:-0}" = "1" ] && [ -z "$MKFSOTH" ]; then
    PASS=$((PASS+1)); echo "  PASS: the flag is set in 3 places -- kernel.kr twice, errtest once -- and nowhere else"
else
    FAIL=$((FAIL+1)); echo "  FAIL: fs_mkfs_confirm is set ${MKFSN:-?} time(s) in kernel.kr (want 2), ${MKFSE:-?} in core/arfs.kr (want 1, errtest's own row), and at: ${MKFSOTH:-none} (want none)"
fi
if [ -z "$MKFSBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: every one of them sits on the line above its own fs_mkfs() call"
else
    FAIL=$((FAIL+1)); echo "  FAIL: fs_mkfs_confirm set with no fs_mkfs() on the next line, at: $MKFSBAD"
fi

# THE SKIP MASK IS BOARD CONFIGURATION, AND A TEST THAT SETS ONE PUTS IT BACK.
# jr_reset_for_test deliberately does not clear jr_rec_skip_mask (core/journal.kr
# says why: begonia's kinds 8 and 9 are configuration, not test state), so every
# jrtest row that calls jr_rec_skip_kind owns clearing it -- and a row that
# forgot would leave the LIVE journal kernel.kr restarts after jrtest silently
# dropping that kind for the rest of the boot, which no runtime row would see.
#
# BLOCKS, NOT CALLS. One row sets two kinds (12, and the out-of-range 75) and
# clears once, so a call-for-call count would be red on a correct file. The
# sweep walks the source with one bit of state instead: a jr_rec_skip_kind
# opens a block if none is open, a `jr_rec_skip_mask = 0` closes it, and the
# rule is that the counts match, that no clear fires with nothing set (a clear
# whose row has gone leaves a claim nothing makes any more), and that the file
# does not end with a block open. The floor of 3 is there so a sweep that
# matched nothing cannot pass.
echo "=== jrtest puts the record skip mask back ==="
SKOUT="$(python3 - "$DIR/tests/jrtest.kr" <<'PYEOF'
import pathlib, re, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
# Every row block in jrtest opens with a `// --- <what this proves>` header;
# that is the unit the mask has to be put back inside.
starts = [i for i, l in enumerate(lines) if re.match(r'\s*// --- ', l)] + [len(lines)]
withset = 0
unclosed = []
stray = []
for a, b in zip(starts, starts[1:]):
    sets = [i for i in range(a, b) if "jr_rec_skip_kind(" in lines[i]]
    clears = [i for i in range(a, b) if "jr_rec_skip_mask = 0" in lines[i]]
    if sets:
        withset += 1
        if not [c for c in clears if c > sets[-1]]:
            unclosed.append(str(sets[-1] + 1))
    elif clears:
        stray.append(str(clears[0] + 1))
print("BLOCKS %d" % len(starts))
print("WITHSET %d" % withset)
print("UNCLOSED %s" % ",".join(unclosed))
print("STRAY %s" % ",".join(stray))
PYEOF
)"
SKB="$(printf '%s\n' "$SKOUT" | sed -n 's/^BLOCKS //p')"
SKSET="$(printf '%s\n' "$SKOUT" | sed -n 's/^WITHSET //p')"
SKUNC="$(printf '%s\n' "$SKOUT" | sed -n 's/^UNCLOSED //p')"
SKSTRAY="$(printf '%s\n' "$SKOUT" | sed -n 's/^STRAY //p')"
if [ "${SKB:-0}" -ge 40 ] && [ "${SKSET:-0}" -ge 3 ] && [ -z "$SKUNC" ] && [ -z "$SKSTRAY" ]; then
    PASS=$((PASS+1)); echo "  PASS: each of jrtest's $SKSET rows that skip a kind clears the mask before the next row"
else
    FAIL=$((FAIL+1)); echo "  FAIL: jrtest rows (${SKB:-?}, floor 40) setting a skip kind: ${SKSET:-?} (floor 3); set and never cleared in the same row, at jrtest.kr:${SKUNC:-none}; cleared where the row set nothing, at jrtest.kr:${SKSTRAY:-none}"
fi

if python3 "$DIR/tools/check_mutants.py" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: every mutation anchor matches its target exactly once"
else
    FAIL=$((FAIL+1)); echo "  FAIL: $(python3 "$DIR/tools/check_mutants.py" 2>&1 | head -1)"
fi

# THE INLINE-ASM REGISTER CONTRACT (KernRift #214). A non-@naked asm block must
# name every register it writes; an unnamed write lets the allocator's live value
# in that register be replaced with nothing to say so. krc does not diagnose it,
# so tools/check_asm_contract.py does, over every .kr in the tree.
#
# AND IT HAS TO BE ABLE TO SAY NO. Two mutants, each in a scratch copy of the
# sources: the krc-repin annotation on a64_st_currentel is taken away again, and
# an undeclared `mov x5, x1` is added to an ordinary function. Each must turn the
# checker red AND name the file it broke; a checker that stays green on either
# is not checking.
ASMC_OUT="$(mktemp)"
if python3 "$DIR/tools/check_asm_contract.py" "$DIR" >"$ASMC_OUT" 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: every non-naked asm block names the registers it writes ($(grep -o '^  [0-9]* non-naked' "$ASMC_OUT" | tr -dc 0-9) blocks)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the asm register contract:"; grep 'FAIL' "$ASMC_OUT" | head -5 | sed 's/^/      /'
fi
ASMC_W="$(mktemp -d)"
( cd "$DIR" && find . \( -path ./ci -o -path './build*' -o -path './.*' \) -prune -o -name '*.kr' -print \
    | tar -c -T - ) | ( cd "$ASMC_W" && tar -x )
cp -r "$ASMC_W" "$ASMC_W.b"
sed -i '/^fn a64_st_currentel/,/^}/ s|^    } clobbers(x1)$|    }|' "$ASMC_W/arch/arm64/a64_el.kr"
sed -i 's|^fn a64_current_el() -> uint64 {$|&\n    asm { "mov x5, x1" }|' "$ASMC_W.b/arch/arm64/a64_el.kr"
for ASMC_M in "$ASMC_W:the a64_st_currentel annotation removed:x1" "$ASMC_W.b:an undeclared mov x5, x1 added:x5"; do
    ASMC_D="${ASMC_M%%:*}"; ASMC_R="${ASMC_M#*:}"; ASMC_N="${ASMC_R%:*}"; ASMC_X="${ASMC_R##*:}"
    if cmp -s "$ASMC_D/arch/arm64/a64_el.kr" "$DIR/arch/arm64/a64_el.kr"; then
        FAIL=$((FAIL+1)); echo "  FAIL: asm-contract self-test: $ASMC_N -- the mutation matched nothing (the anchor drifted)"
    elif ! python3 "$DIR/tools/check_asm_contract.py" "$ASMC_D" >"$ASMC_D.out" 2>&1 \
         && grep -q "FAIL: arch/arm64/a64_el.kr:[0-9]* .*writes $ASMC_X without naming it" "$ASMC_D.out"; then
        PASS=$((PASS+1)); echo "  PASS: asm-contract self-test: $ASMC_N turns the checker red, naming a64_el.kr and $ASMC_X"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: asm-contract self-test: $ASMC_N did NOT turn the checker red at a64_el.kr/$ASMC_X"
        head -3 "$ASMC_D.out" | sed 's/^/      /'
    fi
done
rm -rf "$ASMC_W" "$ASMC_W.b" "$ASMC_W.out" "$ASMC_W.b.out" "$ASMC_OUT"

# THE VENDORED STD COPIES ARE THE PINNED ONES (review M-8). std/ holds byte
# copies of KernRift's std files beside ApexRift's own; a pin move that changes
# one upstream (ps2.kr and console.kr at 23ee9d8) left the copy silently stale,
# and nothing said so. Every std/X.kr that ALSO exists in the pinned
# ci/.krc/kernrift/std/ must be byte-identical to it, or be a declared fork.
# THE FORK LIST IS DELIBERATE AND SHORT: alloc, gzip, net and time diverged on
# purpose (ApexRift's allocator, its optimal-parsing DEFLATE, its net stack,
# its clock) and are reconciled by hand, never by copying.
VS_FORKS=" alloc.kr gzip.kr net.kr time.kr "
vs_check() {  # <apex std dir> <pinned std dir> -> prints the stale names
    local f b
    for f in "$1"/*.kr; do
        b="$(basename "$f")"
        [ -f "$2/$b" ] || continue
        case "$VS_FORKS" in *" $b "*) continue ;; esac
        cmp -s "$f" "$2/$b" || printf ' %s' "$b"
    done
}
VS_PIN="$DIR/ci/.krc/kernrift/std"
if [ -d "$VS_PIN" ]; then
    VS_BAD="$(vs_check "$DIR/std" "$VS_PIN")"
    VS_N=0; for VS_F in "$DIR"/std/*.kr; do [ -f "$VS_PIN/$(basename "$VS_F")" ] && VS_N=$((VS_N+1)); done
    if [ -z "$VS_BAD" ]; then
        PASS=$((PASS+1)); echo "  PASS: the $VS_N std/ files the pinned KernRift also ships are its bytes (forks declared:$VS_FORKS)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: std/ copies differ from the pinned KernRift std:$VS_BAD (re-sync them, or declare a fork)"
    fi
    # AND IT CAN SAY NO: one shipped copy with a byte added must be named.
    VS_W="$(mktemp -d)"; cp "$DIR"/std/*.kr "$VS_W/"; printf '\n' >> "$VS_W/ps2.kr"
    if [ "$(vs_check "$VS_W" "$VS_PIN")" = " ps2.kr" ]; then
        PASS=$((PASS+1)); echo "  PASS: vendored-std self-test: a one-byte change to std/ps2.kr is named, and nothing else is"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: vendored-std self-test: a changed std/ps2.kr gave [$(vs_check "$VS_W" "$VS_PIN")], want [ ps2.kr]"
    fi
    rm -rf "$VS_W"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no pinned KernRift std at $VS_PIN -- run ci/bootstrap-krc.sh"
fi

# THE HOST TOOL IS KernRift SOURCE AND MUST NOT BE ALLOWED TO ROT. tools/
# krconsole.kr replaced a Python script, and its syscall layer is a table of
# constants -- the one failure mode no static check can see, because syscall 17
# instead of 16 is a perfectly formed syscall. build-krconsole.sh therefore
# builds tools/hostsys_witness.kr and RUNS it before handing the tool over:
# bytes read back matching bytes written, ENOTTY from an ioctl on a regular
# file, and h_tty_raw exercised against a real /dev/ptmx with every termios flag
# read back. No handset needed.
if bash "$DIR/tools/build-krconsole.sh" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: tools/krconsole.kr builds and the hostsys witness passes"
else
    FAIL=$((FAIL+1)); echo "  FAIL: tools/krconsole.kr: $(bash "$DIR/tools/build-krconsole.sh" 2>&1 | head -2 | tr '\n' ' ')"
fi

echo "=== curve25519 ==="
# THREE PARTIES, ONE ANSWER. The guest prints; tools/x25519_ref.py computes the same
# quantities twice -- once from RFC 7748 s5's pseudocode in plain Python integers,
# once from python-cryptography (OpenSSL) -- and refuses to emit anything if those
# two disagree or if either misses the RFC's own published vectors.
#
# The pseudocode reference deliberately shares NO design decision with the kernel
# code: no limbs, no 26/25 radix, no carry propagation. That matters because the
# first version of ApexRift's ladder was wrong in a way that agreed with itself --
# both sides of a Diffie-Hellman derived the same wrong shared secret -- so nothing
# internal could have caught it.
if python3 "$DIR/tools/x25519_ref.py" > "$DIR/build-net/x25519_ref.txt" 2>/dev/null; then
    XOUT="$(printf '\nf25test\nx25519test\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    xbad=""
    while read -r _ xname xhex; do
        # The colon is part of the guest's format: "x25519 v1: <hex>". Stripping it
        # from the name and not putting it back made every row mismatch while the
        # crypto was correct -- caught only by running the section.
        if ! printf '%s' "$XOUT" | grep -qxF "x25519 ${xname%:}: $xhex"; then
            xbad="$xbad ${xname%:}"
        fi
    done < "$DIR/build-net/x25519_ref.txt"
    # No rowset_check here: x25519test also prints `agree`, `k1_zero` and `lowu_zero`,
    # which are named checks rather than reference vectors.
    n="$(wc -l < "$DIR/build-net/x25519_ref.txt")"
    if [ -z "$xbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n X25519 values match RFC 7748 and OpenSSL"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: X25519 differs from the references:$xbad"
    fi

    # The field, separately from the curve -- a ladder can be right while the field
    # is wrong in a way that cancels. These are the reductions that a "mostly right"
    # implementation gets wrong: p must encode as 0, p+1 as 1, and 0-1 as p-1.
    for pair in "p encodes as zero:f25 p: 0000000000000000000000000000000000000000000000000000000000000000" \
                "p+1 encodes as one:f25 pp1: 0100000000000000000000000000000000000000000000000000000000000000" \
                "p-1 round trips:f25 pm1: ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f" \
                "0-1 wraps to p-1:f25 zero_sub_one: ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f" \
                "a * a^-1 == 1:f25 invmul: 0100000000000000000000000000000000000000000000000000000000000000" \
                "mul_word carries before a multiply:f25 mulword_sq: 81464a7203000000000000000000000000000000000000000000000000000000" \
                "clamp matches RFC 7748 s5 exactly:f25 clamped: a046e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449a44" \
                "the zero check reads all 32 bytes:f25 zcheck_last: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$XOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done

    # Contributory behaviour, RFC 7748 s6.1: the zero check must FIRE on a low-order
    # point and must NOT fire on a real agreement. Both rows, because a function that
    # always returned 1 would satisfy the first on its own.
    if printf '%s' "$XOUT" | grep -qF "x25519 lowu_zero: 1"; then
        PASS=$((PASS+1)); echo "  PASS: all-zero shared secret is detected"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: low-order point not flagged"
    fi
    if printf '%s' "$XOUT" | grep -qF "x25519 k1_zero: 0"; then
        PASS=$((PASS+1)); echo "  PASS: a real shared secret is not flagged as zero"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: zero check fires on a valid secret"
    fi
    if printf '%s' "$XOUT" | grep -qF "X25519TEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every X25519 vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: x25519test did not finish"
    fi
    powered_off "x25519test session" "$XOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the X25519 references are unavailable or disagree"
fi

echo "=== SHA-384, P-384, and the chain that needs them ==="
# WHY THIS EXISTS AT ALL, and it is not "another curve for completeness".
# kernrift.org's own certificate chain is P-384 above the leaf and signed
# ecdsa-with-SHA384 throughout -- measured on the live server, which serves that
# chain WHATEVER the client offers, so there is no RSA alternative to fall back
# to. Without these the project cannot build a path to its own site's root, and
# shipping ISRG Root X2 would mean shipping a root that cannot be used.
#
# HOSTED, NOT BOOTED. Every row here is arithmetic checked against something
# that already knows the answer, and booting a kernel to check arithmetic adds a
# boot to the failure surface and tells you nothing the host cannot.
CRYPTO_OK=1
command -v python3 >/dev/null 2>&1 || CRYPTO_OK=0
python3 -c "import cryptography" >/dev/null 2>&1 || CRYPTO_OK=0
if [ "$CRYPTO_OK" -eq 0 ]; then
    echo "  SKIP: SHA-384 / P-384 rows (python3 with `cryptography` not available)"
else
    CW="$DIR/.crypto384"; rm -rf "$CW"; mkdir -p "$CW"

    # --- SHA-384, against hashlib ------------------------------------------
    # THE LENGTHS ARE THE POINT: 111 and 112 are the padding boundary the
    # sha512.kr header singles out as classic to get wrong, and SHA-384 shares
    # that code. Both digests are emitted because adding SHA-384 SPLIT
    # sha512_final into sha512_pad + sha512_emit -- a refactor that broke
    # SHA-512 would be invisible to a checker that only looked at the new one.
    if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
              "$DIR/tools/sha384_check.kr" -o "$CW/sha384_check" >/dev/null 2>&1; then
        "$CW/sha384_check" > "$CW/got.txt" 2>/dev/null
        python3 - > "$CW/want.txt" <<'SHAEOF'
import hashlib
for n in (0, 1, 55, 56, 111, 112, 127, 128, 129, 255):
    m = bytes((97 + (i % 26)) for i in range(n))
    print(hashlib.sha384(m).hexdigest())
    print(hashlib.sha512(m).hexdigest())
SHAEOF
        if cmp -s "$CW/got.txt" "$CW/want.txt"; then
            PASS=$((PASS+1)); echo "  PASS: sha384 and sha512 both match hashlib across the padding boundary"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: sha384/sha512 disagree with hashlib"
            diff "$CW/got.txt" "$CW/want.txt" | head -4 | sed 's/^/        /'
        fi
    else
        FAIL=$((FAIL+1)); echo "  FAIL: sha384_check did not build"
    fi

    # --- P-384 ECDSA, against cryptography ---------------------------------
    # FRESH KEYS EVERY RUN. A committed vector file proves the code agrees with
    # what it agreed with when the file was written; new keys exercise the
    # arithmetic across the field, which is where a carry bug lives.
    #
    # FIVE SIXTHS OF THE VECTORS MUST BE REFUSED, and that is the half a broken
    # verifier passes: one that returns 1 unconditionally satisfies any
    # accept-only suite. It is not hypothetical -- the first build of p384.kr
    # carried P-256's `rlen > 32` bound, rejected EVERY REAL SIGNATURE, and
    # still "passed" 40 of 48 vectors.
    if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
              "$DIR/tools/p384_check.kr" -o "$CW/p384_check" >/dev/null 2>&1; then
        python3 "$DIR/tools/p384_vectors.py" 12 > "$CW/vec.txt" 2>/dev/null
        VEXP="$(wc -l < "$CW/vec.txt")"
        "$CW/p384_check" < "$CW/vec.txt" > "$CW/vout.txt" 2>/dev/null
        VRC=$?
        VGOT="$(sed -n 's/^n=//p' "$CW/vout.txt")"
        if [ "$VRC" -eq 0 ] && [ "$VGOT" = "$VEXP" ]; then
            PASS=$((PASS+1)); echo "  PASS: P-384 verifies $((VEXP/6)) real signatures and refuses $((VEXP*5/6)) forgeries"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: P-384 vectors (exit $VRC, read ${VGOT:-none} of $VEXP)"
            grep BAD "$CW/vout.txt" | head -4 | sed 's/^/        /'
        fi
        # THE COUNT IS CHECKED, not just the exit status. The checker reads
        # stdin to EOF, and its first version took one h_read as the whole
        # input -- silently checking 138 of 360 vectors and reporting success.
    else
        FAIL=$((FAIL+1)); echo "  FAIL: p384_check did not build"
    fi

    # --- a whole chain, P-384 all the way ----------------------------------
    # WHAT A VECTOR CANNOT REACH: the DER walk, the AlgorithmIdentifier
    # dispatch that must tell 1.2.840.10045.4.3.3 from .4.3.2 by its LAST BYTE,
    # the secp384r1 curve OID (FIVE bytes where P-256's is eight), the digest
    # choice and the 97-byte point parser.
    #
    # GENERATED, NOT THE REAL CHAIN. kernrift.org's is what proved this works
    # and is the right thing to check by hand, but it expires, needs the
    # network, and changes when the CA rotates -- so a red row would mean
    # "Let's Encrypt reissued" far more often than "the verifier broke".
    if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
              "$DIR/tools/chain_check.kr" -o "$CW/chain_check" >/dev/null 2>&1 \
       && python3 "$DIR/tools/gen_p384chain.py" "$CW/p384chain.arb" >/dev/null 2>&1; then
        if "$CW/chain_check" < "$CW/p384chain.arb" > "$CW/cout.txt" 2>/dev/null; then
            PASS=$((PASS+1)); echo "  PASS: a P-384 / SHA-384 chain verifies leaf to self-signed root"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: a P-384 / SHA-384 chain verifies leaf to self-signed root"
            sed 's/^/        /' "$CW/cout.txt" | head -5
        fi
        # NON-VACUITY, measured: one byte flipped in the middle of the
        # intermediate's signature turns the leaf link red and leaves the root's
        # self-signature green, so the row is reading the link it names.
        python3 - "$CW/p384chain.arb" "$CW/bad.arb" <<'BADEOF'
import sys
b = bytearray(open(sys.argv[1], "rb").read())
b[-40] ^= 0x01
open(sys.argv[2], "wb").write(bytes(b))
BADEOF
        if "$CW/chain_check" < "$CW/bad.arb" > "$CW/bout.txt" 2>/dev/null; then
            FAIL=$((FAIL+1)); echo "  FAIL: a corrupted chain still verified"
            sed 's/^/        /' "$CW/bout.txt" | head -5
        else
            PASS=$((PASS+1)); echo "  PASS: and one flipped byte in it is refused"
        fi
    else
        FAIL=$((FAIL+1)); echo "  FAIL: chain_check or the P-384 chain generator did not build"
    fi

    # --- the roots this image actually ships -------------------------------
    # AGAINST THE PEMs ON DISK, not against a constant pasted here. A pinned
    # hex string would have to be re-measured every time roots/ changes, and
    # the version that was not would be a row asserting last month's trust set.
    CAEXP="$(python3 - "$DIR"/roots/*.pem <<'CAEOF'
import hashlib, re, base64, sys
for path in sys.argv[1:]:
    t = open(path).read()
    for m in re.finditer(r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----", t, re.S):
        d = base64.b64decode(re.sub(r"\s+", "", m.group(1)))
        print(hashlib.sha256(d).hexdigest())
CAEOF
)"
    CANUM="$(printf '%s\n' "$CAEXP" | wc -l)"
    if grep -q "roots compiled into this image: $CANUM" "$OUT"; then
        PASS=$((PASS+1)); echo "  PASS: the image reports the $CANUM roots in roots/"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the image reports the $CANUM roots in roots/"
        grep -a "roots compiled" "$OUT" | sed 's/^/        /'
    fi
    CAMISS=0
    for fp in $CAEXP; do
        grep -q "sha256 $fp" "$OUT" || CAMISS=$((CAMISS+1))
    done
    if [ "$CAMISS" -eq 0 ]; then
        PASS=$((PASS+1)); echo "  PASS: and each one by the fingerprint of the file it came from"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $CAMISS of $CANUM roots missing from caroots output"
    fi
    # --- Roughtime: signed time over UDP -----------------------------------
    # WHY IT MATTERS NOW. Certificate expiry became a security boundary the day
    # the CA path started being used for real, and this machine's clock is the
    # CMOS RTC with the build date as a floor -- enough to refuse an obviously
    # wrong time, and NOT enough to stop a clock set backwards INSIDE a
    # certificate's validity window, which makes an expired certificate look
    # current. Roughtime verifies with no handshake, no chain and no clock, so
    # it can bootstrap the time TLS needs.
    #
    # THE VERIFIER ONLY, NOT THE TRANSPORT. rt_check.kr links net/roughtime.kr
    # against stubs for the four UDP calls, so this tests four signature and
    # hash checks over bytes without putting a NIC in the failure surface.
    # tools/roughtime_model.py talks to a real server and is the thing to run by
    # hand; `rtime` does it from the kernel.
    #
    # SIGNED FRESH, NOT REPLAYED. A recorded response is bound to the nonce it
    # answered -- and replay is exactly what the nonce prevents, so a fixture
    # could not test the check that matters. Each vector is signed here.
    if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
              "$DIR/tools/rt_check.kr" -o "$CW/rt_check" >/dev/null 2>&1; then
        python3 "$DIR/tools/roughtime_vectors.py" 8 > "$CW/rtvec.txt" 2>/dev/null
        RTEXP="$(wc -l < "$CW/rtvec.txt")"
        "$CW/rt_check" < "$CW/rtvec.txt" > "$CW/rtout.txt" 2>/dev/null
        RTRC=$?
        RTGOT="$(sed -n 's/^n=//p' "$CW/rtout.txt")"
        if [ "$RTRC" -eq 0 ] && [ "$RTGOT" = "$RTEXP" ]; then
            PASS=$((PASS+1)); echo "  PASS: Roughtime accepts $((RTEXP/6)) signed replies and refuses $((RTEXP*5/6)) bad ones"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: Roughtime vectors (exit $RTRC, read ${RTGOT:-none} of $RTEXP)"
            grep BAD "$CW/rtout.txt" | head -4 | sed 's/^/        /'
        fi
        # EACH REFUSAL BREAKS EXACTLY ONE CHECK, so the five are not one row
        # counted five times. In order: the delegation signature, the response
        # signature, a response signed by a key the certificate never delegated
        # to, a reply to somebody ELSE's nonce, and a MIDP outside the
        # delegation's own window. The fourth is the replay check and the one
        # that cannot be got by inspection.
        #
        # NON-VACUITY, three mutations, all killed:
        #   * the Merkle comparison removed -- a reply to somebody else's nonce
        #     is then accepted, which is a replay
        #   * SREP checked under the LONG-TERM key instead of the delegated one
        #     -- every honest response is refused
        #   * the MIDP window check removed -- a midpoint the long-term key
        #     never authorised is accepted
    else
        FAIL=$((FAIL+1)); echo "  FAIL: rt_check did not build"
    fi

    rm -rf "$CW"
fi

echo "=== hmac / hkdf / tls1.3 key schedule ==="
# Three layers, three published sources: RFC 4231 (HMAC, including the long-key path
# TLS itself never exercises), RFC 5869 (HKDF), and RFC 8448 -- whose byte-level
# handshake trace pins early_secret, the "derived" secret and handshake_secret. Those
# three need no handshake bytes, so the label construction is verifiable before a
# single packet exists.
if python3 "$DIR/tools/hkdf_ref.py" > "$DIR/build-net/hkdf_ref.txt" 2>/dev/null; then
    HKOUT="$(printf '\nhkdftest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    hkbad=""
    while read -r _ hname hval; do
        printf '%s' "$HKOUT" | grep -qxF "hkdf ${hname%:}: $hval" || hkbad="$hkbad ${hname%:}"
    done < "$DIR/build-net/hkdf_ref.txt"
    rowset_check "hkdf" "hkdf" "$DIR/build-net/hkdf_ref.txt" "$HKOUT"
    n="$(wc -l < "$DIR/build-net/hkdf_ref.txt")"
    if [ -z "$hkbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n HMAC/HKDF/TLS-schedule values match"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: HKDF differs:$hkbad"
    fi
    for pair in "RFC 8448 early_secret:hkdf early: 33ad0a1c607ec03b09e6cd9893680ce210adf300aa1f2660e1b22e10f170f92a" \
                "RFC 8448 derived secret:hkdf derived: 6f2615a108c702c5678f54fc9dbab69716c076189c48250cebeac3576c3611ba" \
                "RFC 8448 handshake_secret:hkdf hs: 1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac" \
                "the HkdfLabel wire format:hkdf label: 00200d746c733133206465726976656420e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" \
                "HKDF refuses over 255 blocks:hkdf reject_long: 0" \
                "the label buffer bound is enforced:hkdf reject_cap: 0" \
                "an over-long label is refused:hkdf reject_label: 0" \
                "an over-long context is refused:hkdf reject_ctx: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$HKOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    if printf '%s' "$HKOUT" | grep -qF "HKDFTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every HKDF vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: hkdftest did not finish"
    fi
    powered_off "hkdftest session" "$HKOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the HKDF references are unavailable"
fi

echo "=== tls 1.3 record layer ==="
# CROSS-SEALED, not compared. The guest opens records python-cryptography sealed per
# RFC 8446 s5.2/5.3, and seals one for the reference to check. If the nonce or the
# additional data differ by a single bit the AEAD tag does not verify at all, so there
# is no way for two implementations to agree by accident.
#
# The key/iv derivation is additionally anchored on RFC 8448's PUBLISHED values for
# its client_handshake_traffic_secret. That trace uses AES-128-GCM, which this tree
# does not implement -- but the derivation is cipher-independent, so the published
# 16-byte key still pins the "key" and "iv" labels.
if python3 "$DIR/tools/gen_tlsrectest.py" --ref > "$DIR/build-net/tlsrec_ref.txt" 2>/dev/null; then
    TROUT="$(printf '\ntlsrectest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    trbad=""
    while read -r _ tname tval; do
        printf '%s' "$TROUT" | grep -qxF "tlsrec ${tname%:}: $tval" || trbad="$trbad ${tname%:}"
    done < "$DIR/build-net/tlsrec_ref.txt"
    rowset_check "record layer" "tlsrec" "$DIR/build-net/tlsrec_ref.txt" "$TROUT"
    n="$(wc -l < "$DIR/build-net/tlsrec_ref.txt")"
    if [ -z "$trbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n record-layer values match"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: record layer differs:$trbad"
    fi
    for pair in "RFC 8448 published key:tlsrec aes_key: dbfaa693d1762c5b666af5d950258d01" \
                "RFC 8448 published iv:tlsrec aes_iv: 5bd3c71b836e0b76bb73265f" \
                "opens a record python sealed:tlsrec open0_ct: 22" \
                "strips padding and honours the sequence number:tlsrec open3: 68656c6c6f206170657872696674" \
                "its own seal is byte-identical to python's:tlsrec seal: 17030300190ca107c0d2199780a65dc37d7b98b423b7839ae4bac2523491" \
                "a tampered ciphertext is refused:tlsrec rej_tamper: 0" \
                "a tampered header is refused (AAD covers it):tlsrec rej_hdr: 0" \
                "the wrong sequence number is refused:tlsrec rej_seq: 0" \
                "a lying length field is refused:tlsrec rej_len: 0" \
                "an all-zero inner plaintext is refused:tlsrec rej_allzero: 0" \
                "a too-small output buffer is refused:tlsrec rej_outcap: 0" \
                "a fragment past 2^14 is refused:tlsrec rej_toobig: 0" \
                "the valid record still opens:tlsrec still_ok: 8"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$TROUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    if printf '%s' "$TROUT" | grep -qF "TLSRECTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every record-layer vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: tlsrectest did not finish"
    fi
    powered_off "tlsrectest session" "$TROUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the record-layer reference is unavailable"
fi

echo "=== tls 1.3 hello messages ==="
# THE PARSER IS JUDGED BY RFC 8448, THE ENCODER BY OPENSSL. Neither witness can do the
# other's job: RFC 8448 publishes real ServerHellos (and a real HelloRetryRequest, which
# is the only honest way to test that a HRR is not mistaken for a ServerHello), but it
# publishes nobody's ClientHello but its own -- so the hello this tree builds is handed
# to `openssl s_server`, which either answers with a ServerHello or names what it
# disliked. A byte comparison cannot fail that way.
#
# Every refusal row asserts THE ALERT RFC 8446 s6.2 REQUIRES, not merely that something
# was refused. A rejection that fires for the wrong reason tests nothing, and this tree
# has written three of those.
if python3 "$DIR/tools/gen_tlshstest.py" --ref > "$DIR/build-net/tlshs_ref.txt" 2>/dev/null; then
    HSOUT="$(printf '\ntlshstest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    hsbad=""
    while read -r _ hname hval; do
        # `${hname%:}: ` -- the colon is stripped from the read word and PUT BACK. The
        # same needle without it silently mismatched all 38 rows the first time this ran,
        # exactly as it did in the x25519 gate: correct crypto, wrong grep.
        printf '%s' "$HSOUT" | grep -qxF "tlshs ${hname%:}: $hval" || hsbad="$hsbad ${hname%:}"
    done < "$DIR/build-net/tlshs_ref.txt"
    rowset_check "hello" "tlshs" "$DIR/build-net/tlshs_ref.txt" "$HSOUT"
    n="$(wc -l < "$DIR/build-net/tlshs_ref.txt")"
    if [ -z "$hsbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n hello values match"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: hello handling differs:$hsbad"
    fi
    for pair in "RFC 8448's published ServerHello parses:tlshs sh: 1 0" \
                "the published key share is extracted:tlshs sh_share: c9828876112095fe66762bdbf7c672e156d6cc253b833df1dd69b1b04e751f0f" \
                "a real OpenSSL ServerHello parses to chacha20:tlshs ossl_suite: 1303" \
                "a HelloRetryRequest is not mistaken for a ServerHello:tlshs hrr_hrr: 1" \
                "a HRR key_share is read as a bare group, not a key:tlshs hrr_group: 0017" \
                "RFC 8448's post-retry hello names a group we never offered (47):tlshs sh2: 0 47" \
                "an unoffered cipher suite is refused (47):tlshs notoffered: 0 47" \
                "a session id echo differing in one bit is refused (47):tlshs sidflip: 0 47" \
                "the downgrade sentinel is refused (47):tlshs downgrd: 0 47" \
                "legacy_version 0x0304 is refused (47):tlshs badver: 0 47" \
                "no supported_versions is a version failure (70):tlshs nosv: 0 70" \
                "supported_versions naming TLS 1.2 is a version failure (70):tlshs sv12: 0 70" \
                "an overrunning extension is a decode error (50):tlshs extover: 0 50" \
                "a HRR carrying a full key_share is a decode error (50):tlshs hrrks: 0 50" \
                "a missing key_share is a handshake failure (40):tlshs noks: 0 40" \
                "the builder refuses a buffer one byte short:tlshs ch_cap: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$HSOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    if printf '%s' "$HSOUT" | grep -qF "TLSHSTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every hello vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: tlshstest did not finish"
    fi
    powered_off "tlshstest session" "$HSOUT"

    # The live half: the ClientHello the GUEST printed, parsed by a stranger. Not the
    # reference encoder's -- that one agrees with the model by construction.
    GCH="$(printf '%s' "$HSOUT" | grep '^tlshs ch: ' | cut -d' ' -f3)"
    if [ -n "$GCH" ]; then
        IOP="$(python3 "$DIR/tools/tls_hs_interop.py" --hex "$GCH" 2>&1)"
        if [ $? -eq 0 ]; then
            PASS=$((PASS+1)); echo "  PASS: openssl parsed the guest's ClientHello into a ServerHello"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: openssl refused the guest's ClientHello: $IOP"
        fi
        # Acceptance is not interpretation: this row is the one that says OpenSSL read
        # our cipher_suites list and our session id rather than tolerating them.
        if printf '%s' "$IOP" | grep -qF "openssl chose: suite=1303 group=001d, and echoed our 32-byte session id"; then
            PASS=$((PASS+1)); echo "  PASS: openssl chose our only offered suite and echoed our session id"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: openssl did not negotiate what the hello offered"
        fi
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the guest printed no ClientHello"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: the hello reference is unavailable"
fi

echo "=== tls 1.3 handshake (schedule, transcript, finished) ==="
# RFC 8448 PUBLISHES EVERY INTERMEDIATE of a complete handshake, which is what makes this
# testable with no peer and no packets: the ECDHE shared secret, both "derived" secrets, the
# handshake and master secrets, all four traffic secrets, the exporter and resumption
# secrets, all three transcript hashes, and both Finished MACs. A key schedule fed the wrong
# transcript produces keys that are perfectly self-consistent, so checking against numbers
# this tree did not compute is the only thing that can catch it.
#
# The shared secret is COMPUTED from the trace's own client private key and server public
# key rather than copied, which ties X25519 into the schedule instead of assuming it.
#
# CertificateVerify cannot come from RFC 8448 -- its certificate is RSA, which this tree
# does not implement -- so that half is a real python-cryptography Ed25519 signature over
# the exact 130-byte structure of RFC 8446 s4.4.3, inside a real self-signed X.509
# certificate.
if python3 "$DIR/tools/gen_tlsclienttest.py" --ref > "$DIR/build-net/tlscl_ref.txt" 2>/dev/null; then
    CLOUT="$(printf '\ntlsclienttest\npoweroff\n' | timeout 180 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    clbad=""
    while read -r _ cname cval; do
        printf '%s' "$CLOUT" | grep -qxF "tlscl ${cname%:}: $cval" || clbad="$clbad ${cname%:}"
    done < "$DIR/build-net/tlscl_ref.txt"
    rowset_check "handshake" "tlscl" "$DIR/build-net/tlscl_ref.txt" "$CLOUT"
    n="$(wc -l < "$DIR/build-net/tlscl_ref.txt")"
    if [ -z "$clbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n handshake values match RFC 8448"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the handshake differs:$clbad"
    fi
    for pair in "x25519 computes RFC 8448's published shared secret:tlscl ecdhe: 8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d" \
                "the handshake secret matches the published trace:tlscl hs: 1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac" \
                "the master secret matches:tlscl master: 18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919" \
                "the transcript hash after the ServerHello matches:tlscl th_sh: 860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8" \
                "both handshake traffic secrets match:tlscl s_hs: b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38" \
                "the server's Finished MAC is reproduced exactly:tlscl s_verify: 9b9b141d906337fbd2cbdce71df4deda4ab42c309572cb7fffee5454b78f0718" \
                "the client's Finished MAC is reproduced exactly:tlscl c_verify: a8ec436d677634ae525ac1fcebe11a039ec17694fac6e98527b642f2edd5ce61" \
                "the application secrets match, at the server-Finished point:tlscl c_ap: 9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5" \
                "the resumption secret matches, at the client-Finished point:tlscl res: 7df235f2031d2a051287d02b0241b0bfdaf86cc856231f2d5aba46c434ec196c" \
                "the server's Finished verifies:tlscl verify_ok: 1" \
                "a flipped bit in the MAC is refused:tlscl verify_tamper: 0" \
                "the right MAC under the wrong message type is refused:tlscl verify_type: 0" \
                "a MAC one byte short is refused:tlscl verify_short: 0" \
                "the client's secret does not verify the server's Finished:tlscl verify_wrongsecret: 0" \
                "a real python-signed CertificateVerify verifies:tlscl cv_ed_ok: 1" \
                "a tampered signature is refused:tlscl cv_ed_tamper: 0" \
                "the same signature under an unpinned key is refused:tlscl cv_ed_wrongkey: 0" \
                "valid Ed25519 bytes declared as ECDSA are refused:tlscl cv_ed_wrongscheme: 0" \
                "a signature over a different transcript is refused:tlscl cv_ed_wronghash: 0" \
                "a valid Finished with trailing bytes is refused:tlscl verify_trailing: 0" \
                "a server Certificate with a request context is refused:tlscl cert_ctx: 0" \
                "a 24-bit leaf length is not read as 16:tlscl cert_hilen: 0" \
                "a leaf longer than its list is refused:tlscl cert_overrun: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$CLOUT" | grep -qxF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    # The five rows that tested the Ed25519 prefix SEARCH are gone with it. Finding a key
    # in a certificate is now crypto/der.kr's job and the "DER and X.509" section above tests
    # it against real RSA and ECDSA certificates too -- which the search could never have
    # handled, since neither has a fixed-length shape to look for.
    if printf '%s' "$CLOUT" | grep -qF "TLSCLIENTTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every handshake row ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: tlsclienttest did not finish"
    fi
    powered_off "tlsclienttest session" "$CLOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the handshake reference is unavailable"
fi

echo "=== tls 1.3, live, against openssl ==="
# THE ONE THING PUBLISHED VECTORS CANNOT TEST. Everything the handshake computes is checked
# against RFC 8448 with no peer involved; what only a real connection exercises is where one
# thing ends and the next begins -- a record split across TCP segments, a MESSAGE split
# across records, the epoch changing under the stream, and the change_cipher_spec a
# middlebox-compatible server drops in the middle of it all.
#
# THE PIN IS GENERATED PER RUN and has to travel: printed by the server, typed into ArFS by
# the shell, read back at connect time. A pin baked into the image would let the handshake
# pass while the pinning did nothing, because the guest would be comparing a value it was
# built with against a certificate it was built with.
#
# Several of these cases exist because a mutation survived without them -- the fragmenting
# relay, the 20 KB certificate, the same-length wrong host name and the last-byte-only wrong
# pin each killed a mutant that every simpler case let through.
tls_live () {   # $1 port, $2 server flags, $3 pin line, $4 extra shell lines
    rm -rf "$DIR/build-net/srv$1"; mkdir -p "$DIR/build-net/srv$1"
    python3 "$DIR/tools/tls_live_server.py" --start "$DIR/build-net/srv$1" --port "$1" $2 \
        > "$DIR/build-net/srv$1.log" 2>&1 &
    local i
    for i in $(seq 1 120); do
        grep -q '^ready' "$DIR/build-net/srv$1.log" 2>/dev/null && break
        sleep 0.2
    done
    LIVE_LOG="$DIR/build-net/srv$1.log"
    LIVE_PIN="$(grep '^pin ' "$DIR/build-net/srv$1.log" | cut -d' ' -f2)"
    LIVE_FNV="$(grep '^fnv1a ' "$DIR/build-net/srv$1.log" | cut -d' ' -f2)"
    local flip
    flip="$(printf '%s' "$LIVE_PIN" | sed 's/.$/0/')"
    if [ "$flip" = "$LIVE_PIN" ]; then flip="$(printf '%s' "$LIVE_PIN" | sed 's/.$/1/')"; fi
    local w=""
    if [ -n "$3" ]; then
        w="write pins $(printf '%s' "$3" | sed "s/PINHEX/$LIVE_PIN/; s/PINFLIP/$flip/")\n"
    fi
    LIVE_OUT="$(printf "\n${w}${4}gets 10.0.2.2 kernrift.test /index.html $1\npoweroff\n" \
        | timeout 90 qemu-system-x86_64 -m 1024 -display none -serial stdio \
          -netdev user,id=n0 -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    pkill -f "tls_live_server.py --start $DIR/build-net/srv$1" 2>/dev/null
}


# A live server presenting a REAL hierarchy, with its root installed as the trust store.
#
# This is the only shape that exercises stage 3: the leaf is signed by an intermediate the
# client has never seen, the intermediate by a root it holds, and the client builds that path
# itself. Everything before this pinned a key, where the certificate's contents decided
# nothing.
#
# The store is written in 400-hex-digit pieces because the shell reads 512-byte lines and a
# trust store is bigger than that -- one root is already 370 bytes. Raising the line cap
# would move the wall rather than remove it.
tls_chain_live () {   # $1 port, $2 server flags, $3 extra shell lines before the fetch
    local d="$DIR/build-net/srv$1"
    rm -rf "$d"; mkdir -p "$d"
    python3 "$DIR/tools/tls_live_server.py" --start "$d" --port "$1" $2 > "$d.log" 2>&1 &
    local i
    for i in $(seq 1 120); do
        grep -q '^ready' "$d.log" 2>/dev/null && break
        sleep 0.2
    done
    LIVE_LOG="$d.log"
    local root
    root="$(grep '^root ' "$d.log" | cut -d' ' -f2)"
    if [ -z "$root" ]; then LIVE_OUT="no root published"; return; fi
    python3 "$DIR/tools/mkcabundle.py" "$d/ca.arb" "$root" >/dev/null 2>&1
    python3 - "$d/ca.arb" > "$d/script.txt" <<'PYEOF'
import sys
h = open(sys.argv[1], "rb").read().hex()
lines = ["writehex ca " + h[:400]] + ["appendhex ca " + h[i:i + 400]
                                      for i in range(400, len(h), 400)]
sys.stdout.write("\n".join(lines) + "\n")
PYEOF
    LIVE_OUT="$( { printf '\n'; cat "$d/script.txt"; printf "$3";
                   printf 'gets 10.0.2.2 kernrift.test /index.html %s\npoweroff\n' "$1"; } \
        | timeout 90 qemu-system-x86_64 -m 1024 -display none -serial stdio \
          -netdev user,id=n0 -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    pkill -f "tls_live_server.py --start $d" 2>/dev/null
}

# A FAILING LIVE ROW MUST LEAVE EVIDENCE. These sessions talk to a real openssl
# server over a real socket, so they are the rows most able to fail
# intermittently -- and a bare "FAIL: <description>" is unactionable when it
# happens once in twenty runs and does not reproduce on demand.
#
# Measured, and the reason this exists: hard gate run 3 reddened both
# `--slow --big` rows and printed nothing else. Ten standalone repeats of the
# identical session then passed in 2-3 s each against a 90 s timeout, so the
# one piece of information worth having -- what the guest actually said -- was
# gone. The needle, the guest's last lines and the server's log tail are dumped
# here so the NEXT occurrence is a diagnosis instead of another dead end.
live_row () {   # $1 description, $2 needle
    if printf '%s' "$LIVE_OUT" | grep -qF "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1"
        echo "        wanted: $2"
        printf '%s' "$LIVE_OUT" | grep -aE 'tls|TLS|tcp state|gets:|handshake|fnv1a' \
            | tail -6 | sed 's/^/        guest: /'
        [ -n "$LIVE_LOG" ] && [ -f "$LIVE_LOG" ] && \
            tail -6 "$LIVE_LOG" | sed 's/^/        server: /'
    fi
}

if [ -x "$(command -v openssl)" ] && python3 -c 'import cryptography' 2>/dev/null; then
    tls_live 14461 "" "kernrift.test PINHEX" ""
    live_row "the handshake completes against a real openssl server" "handshake ok"
    live_row "the encrypted request gets a 200 back" "200 -- "
    live_row "the decrypted body is the document openssl served" "| hello from openssl over tls 1.3"
    # BYTE-EXACT, not length-exact: the same FNV-1a fold on both sides. A record boundary
    # mishandled by one byte gives a body of the right length and the wrong content.
    live_row "the body's fingerprint matches the server's ($LIVE_FNV)" "fnv1a 0x$LIVE_FNV"
    powered_off "live tls session" "$LIVE_OUT"

    # A hostile network and a large document at once: 48-byte writes with pauses, so no read
    # returns a whole record, and 35 KB of body across many records.
    tls_live 14462 "--slow --big" "kernrift.test PINHEX" ""
    live_row "the handshake survives a network that fragments every record" "handshake ok"
    live_row "35 KB across many records reassembles byte-exactly" "fnv1a 0x$LIVE_FNV"

    # A certificate MESSAGE larger than a record: ~20 KB of chain, arriving split.
    tls_live 14463 "--chain" "kernrift.test PINHEX" ""
    live_row "a certificate message bigger than one record is reassembled" "handshake ok"

    # --- and the ways it must refuse -----------------------------------------------
    #
    # Each is a separate server and a separate boot: a refusal after a successful handshake
    # in the same session proves nothing about a fresh one.
    # NO PIN AND NO `ca` FILE -- AND THE ANSWER CHANGED WHEN ROOTS STARTED
    # SHIPPING. Until 2026-09-25 there was no trust store at all, so an unpinned
    # host was refused with E218 before a socket was opened. crypto/ca_roots.kr
    # compiles two roots into the image, so the client now has something to
    # validate WITH: it connects, reads the certificate, and refuses on its
    # merits. That is the behaviour the roots exist to produce and the old rows
    # asserted its absence.
    #
    # E230 AND NOT E227, and the reason is worth knowing: this server's default
    # certificate carries `CN = kernrift.test` and NO subjectAltName -- only the
    # chain-CA path adds one. A certificate with no SAN covers no host (RFC 6125
    # deprecated CN for this), so name validation refuses it before trust ever
    # comes up. The pin path never looked at names, which is why this is the
    # first row that could see it.
    tls_live 14464 "" "" ""
    live_row "an unpinned host is refused on the certificate's merits (E230)" \
        "certificate name does not cover this host (E230)"
    # AND IT REACHED THE CERTIFICATE TO DO IT. The old row asserted the opposite
    # -- "0 bytes received" -- because a client with nothing to validate with
    # could refuse without connecting. Keeping that assertion would now be
    # asserting that the roots are NOT consulted.
    if printf '%s' "$LIVE_OUT" | grep -qE "tcp state 0, [1-9][0-9]+ bytes received"; then
        PASS=$((PASS+1)); echo "  PASS: and it got far enough to read the certificate first"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the unpinned case never reached the certificate"
    fi
    # IT MUST NOT HAVE SUCCEEDED, stated separately because every row above is a
    # grep for a refusal string and a client that ALSO served the body would
    # satisfy all of them.
    if printf '%s' "$LIVE_OUT" | grep -qF "hello from openssl over tls 1.3"; then
        FAIL=$((FAIL+1)); echo "  FAIL: an unpinned, untrusted host served its body anyway"
    else
        PASS=$((PASS+1)); echo "  PASS: and no body came back from it"
    fi

    # A pin differing in its LAST byte only -- the shape that separates a full comparison
    # from one that checks a prefix.
    tls_live 14465 "" "kernrift.test PINFLIP" ""
    live_row "one wrong byte at the end of a pin is enough (E219)" "TLS: the certificate key is not the pinned one (E219)"
    if printf '%s' "$LIVE_OUT" | grep -qE "tcp state 0, [1-9][0-9]+ bytes received"; then
        PASS=$((PASS+1)); echo "  PASS: the wrong-pin refusal happens after the certificate arrives"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the wrong-pin case never reached the certificate"
    fi

    # The right key under a host name OF THE SAME LENGTH: a store that compared lengths
    # alone would refuse it for the wrong reason and look correct doing so.
    # THE SAME CHANGE AS ABOVE: with no pin matching THIS host the client falls
    # through to the CA path, so the refusal is now the certificate's rather
    # than the pin store's. The claim the row makes is unchanged and is the one
    # that matters -- a key pinned under another name must not authorise this
    # host -- and it is now checked by the stronger statement that the
    # connection is refused on validation rather than short-circuited.
    tls_live 14466 "" "kernrift.tesX PINHEX" ""
    live_row "a key pinned under a same-length other name is not a pin for this one" \
        "certificate name does not cover this host (E230)"
    if printf '%s' "$LIVE_OUT" | grep -qF "hello from openssl over tls 1.3"; then
        FAIL=$((FAIL+1)); echo "  FAIL: a pin under another name authorised this host"
    else
        PASS=$((PASS+1)); echo "  PASS: and it served no body under the other name's key"
    fi

    # AN RSA SERVER, VERIFIED. The CertificateVerify is a real RSASSA-PSS signature over the
    # 130-byte structure, checked with this tree's own bignum -- 2048-bit modexp, Montgomery
    # reduction and MGF1, none of it borrowed.
    tls_live 14467 "--rsa" "kernrift.test PINHEX" ""
    live_row "an RSA-2048 server handshakes, PSS signature and all" "handshake ok"
    live_row "and its body arrives byte-exact" "fnv1a 0x$LIVE_FNV"

    # An ECDSA P-256 server. This is a real handshake end to end: the certificate's key is a
    # curve point, the CertificateVerify is a DER SEQUENCE of two INTEGERs, and the page comes
    # back -- the shape most of the public internet actually serves.
    tls_live 14472 "--ecdsa" "kernrift.test PINHEX" ""
    live_row "an ECDSA P-256 server handshakes, curve point and DER signature and all" "hello from openssl over tls 1.3"

    # THE CURVE CHECK, which no honest server can reach. A P-384 key signs only
    # ecdsa_secp384r1_sha384, which this client does not offer, so OpenSSL finds no shared
    # signature scheme and sends an alert before any certificate -- measured, E214 and not
    # E226. Serving --p384 therefore tests the offer list, not the curve check.
    #
    # Fault 6 rewrites the leaf's curve OID AFTER the pin has matched, which is the only way
    # to put the client in front of a pinned SPKI naming a curve it cannot do. Rewriting it
    # earlier would fail the pin instead and pass for the wrong reason. Without this row,
    # deleting the curve check leaves every other row green while a P-384 key is read as a
    # P-256 point -- 65 of its 97 bytes are a well-formed point on nothing.
    tls_live 14473 "--ecdsa" "kernrift.test PINHEX" "tlsfault 6\n"
    live_row "a pinned key naming an unsupported curve is refused (E226)" "TLS: unsupported public key algorithm (E226)"

    # And the same server WITHOUT the fault, so the row above is known to be the fault's
    # doing rather than something broken about this port or this certificate.
    tls_live 14474 "--ecdsa" "kernrift.test PINHEX" ""
    live_row "the same ECDSA server without the fault still handshakes" "hello from openssl over tls 1.3"

    # THE THREE AN HONEST PEER CANNOT PRODUCE. openssl will not sign badly, will not send a
    # bad MAC, and will not echo the wrong session id -- and a corrupting proxy cannot help,
    # because the records are authenticated and tampering fails decryption first. One bit,
    # flipped on request between arrival and verification, and the SPECIFIC code must come
    # back. Without these, "the check is skipped" and "the check works" look identical, and
    # mutation testing said so: both mutants survived a live handshake.
    tls_live 14468 "" "kernrift.test PINHEX" "tlsfault 1\n"
    live_row "a bit flipped in CertificateVerify is caught (E220)" "TLS: the CertificateVerify signature is wrong (E220)"
    tls_live 14469 "" "kernrift.test PINHEX" "tlsfault 2\n"
    live_row "a bit flipped in the server's Finished is caught (E221)" "TLS: the server's Finished did not match (E221)"
    tls_live 14470 "" "kernrift.test PINHEX" "tlsfault 3\n"
    live_row "a corrupted session id echo is caught (E215)" "TLS: the ServerHello was refused (E215)"
    live_row "and it names the alert that would be sent" "we would send alert 47"
    # E225 exists for a certificate that parses as DER and is not a certificate. openssl does
    # not send one and corrupting it in flight fails the AEAD first, so without this fault it
    # was a registry row marked live that nothing could reach.
    tls_live 14471 "" "kernrift.test PINHEX" "tlsfault 5\n"
    live_row "an unparseable leaf certificate is caught (E225)" "TLS: the certificate is malformed (E225)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: openssl or python-cryptography is unavailable"
fi

echo "=== HTTPS trusted by a CA chain, not a pin ==="
# STAGE 3, LIVE. No pin for this host at all: the leaf is signed by an intermediate the
# client has never seen, the intermediate by a root installed in ArFS as the trust store, and
# the client builds and verifies that path itself.
if command -v openssl >/dev/null 2>&1; then
    tls_chain_live 14485 "--chain-ca" ""
    live_row "a chain to an installed root validates, with no pin in sight" "hello from openssl over tls 1.3"

    # THE SAME SERVER, ONE THING WRONG EACH TIME. Every refusal below would be a successful
    # connection under stage 1, because a pin does not look at dates or names.
    tls_chain_live 14486 "--chain-expired" ""
    live_row "an expired leaf is refused on a live chain (E229)" "(E229)"
    tls_chain_live 14487 "--chain-badname" ""
    live_row "a leaf for another host is refused on a live chain (E230)" "(E230)"

    # `rm ca` REMOVES THE FILESYSTEM STORE AND NOT THE BUILT-IN ROOTS, which is
    # the whole point of compiling them in: whoever can write the filesystem
    # must not be able to empty the trust set by deleting a file.
    #
    # SO THIS ROW IS STRONGER THAN THE ONE IT REPLACES. It used to say "with no
    # store, refuse" (E218, nothing to check against). It now says the two
    # SHIPPED roots DO NOT VOUCH for a stranger's CA: the server presents a real
    # hierarchy rooted at a test CA that is not ISRG X1 or X2, and the client
    # refuses for want of a path (E227). That is the risk of shipping roots at
    # all, asserted directly.
    tls_chain_live 14488 "--chain-ca" "rm ca\n"
    live_row "the built-in roots do not vouch for a CA they never signed (E227)" \
        "no certificate chain to a trusted root (E227)"
    if printf '%s' "$LIVE_OUT" | grep -qF "hello from openssl over tls 1.3"; then
        FAIL=$((FAIL+1)); echo "  FAIL: an untrusted CA's chain was accepted"
    else
        PASS=$((PASS+1)); echo "  PASS: and that chain served no body"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: openssl is unavailable"
fi

echo "=== DER and X.509 ==="
# THE CERTIFICATES ARE REAL and the expected SubjectPublicKeyInfo hash comes from
# python-cryptography's own `public_key().public_bytes(DER, SubjectPublicKeyInfo)` -- a
# different implementation arriving from a different direction, not a re-reading of what we
# wrote. Three key algorithms, because the whole point of parsing rather than searching is
# that RSA and ECDSA have no fixed-length shape to search for.
#
# The malformed ones are hand-built, one broken rule each, so a refusal cannot be blamed on
# anything but the rule it was written for.
if python3 "$DIR/tools/gen_dertest.py" --ref > "$DIR/build-net/der_ref.txt" 2>/dev/null; then
    DEROUT="$(printf '\ndertest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    derbad=""
    while read -r _ dname dval; do
        printf '%s' "$DEROUT" | grep -qxF "der ${dname%:}: $dval" || derbad="$derbad ${dname%:}"
    done < "$DIR/build-net/der_ref.txt"
    rowset_check "certificate" "der" "$DIR/build-net/der_ref.txt" "$DEROUT"
    n="$(wc -l < "$DIR/build-net/der_ref.txt")"
    if [ -z "$derbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n certificate values match"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: certificate parsing differs:$derbad"
    fi
    for pair in "the Common Name is never consulted for identity:der san_absent: 0" \
                "a wildcard covers one label, not a subtree:der w_twolabels: 0" \
                "a wildcard does not cover the bare domain:der w_bare: 0" \
                "a partial wildcard is refused:der w_partial: 0" \
                "a wildcard outside the leftmost label is refused:der w_middle: 0" \
                "*.test would be a whole registry, and is refused:der w_tld: 0" \
                "a NUL inside a dNSName is refused, not treated as an end:der m_nul: 0" \
                "a SAN entry after the first still matches:der san_alt: 1" \
                "an unrecognised critical extension is refused:der crit_unknown: 0" \
                "a recognised critical extension is not:der crit_ok: 1" \
                "an EKU of serverAuth permits TLS:der eku_srv: 1" \
                "an EKU of clientAuth does not:der eku_cli: 0" \
                "anyExtendedKeyUsage permits TLS:der eku_any: 1" \
                "an absent EKU is unconstrained, not empty:der eku_absent: 2" \
                "digitalSignature authorises CertificateVerify:der ku_sig: 1" \
                "keyEncipherment alone does not:der ku_enc: 0" \
                "one extension of each kind, at most:der exts_dup: 0" \
                "an unparsable extensions block is not an absent one:der exts_bad: 0" \
                "February 30 is not a date:der feb30: 0" \
                "April 31 is not a date:der apr31: 0" \
                "February 29 in a common year is not a date:der feb29_odd: 0" \
                "1900 was not a leap year:der feb29_1900rule: 0" \
                "2028 is, so the check does not over-refuse:der feb29_leap: 1" \
                "2000 was a leap year -- the exception to the exception:der feb29_400: 1" \
                "an EKU that is present and empty permits nothing:der eku_empty: 0" \
                "absent keyUsage still lets the leaf sign the handshake:der ku_hs_absent: 1" \
                "an empty keyUsage does not:der ku_hs_empty: 0" \
                "absent keyUsage means unrestricted, not forbidden:der ku_absent: 1" \
                "a leaf may not sign certificates:der ku_leaf: 0" \
                "no pathLenConstraint is unbounded, not zero:der bc_nopath: 4294967295" \
                "an absent basicConstraints is not cA false:der bc_absent: 0" \
                "an RSA key's SPKI is found and hashed:der rsa_spkilen: 294" \
                "an ECDSA P-256 key's SPKI is found and hashed:der ec_spkilen: 91" \
                "the algorithm OID says Ed25519:der ed_oid: 2b6570" \
                "the algorithm OID says RSA:der rsa_oid: 2a864886f70d010101" \
                "the algorithm OID says ECDSA:der ec_oid: 2a8648ce3d0201" \
                "the key bits skip the unused-bit count:der ec_bitslen: 65" \
                "a v1 certificate with no version field parses:der v1_spki: " \
                "an indefinite length is refused (BER, not DER):der bad_indef: 0" \
                "a non-minimal length is refused:der bad_nonmin: 0" \
                "a byte after the outer SEQUENCE is refused:der bad_trailing: 0" \
                "a truncated certificate is refused:der bad_trunc: 0" \
                "a key whose BIT STRING claims unused bits is refused:der bad_unused: 0" \
                "a validity window that ends before it starts is refused:der bad_window: 0" \
                "a time with no Z is refused:der bad_noz: 0" \
                "a time with a local offset is refused:der bad_offset: 0" \
                "a GeneralizedTime with a UTCTime's length is refused:der bad_genlen: 0" \
                "month 13 is refused:der bad_month: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$DEROUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    # The two-digit year is a SLIDING WINDOW: '98' is 1998, not 2098. Getting it wrong makes
    # a certificate that expired in 1998 look valid for another seventy years, which is the
    # one direction the mistake must not go.
    if printf '%s' "$DEROUT" | grep -qxF "der old_nb: 891756428"; then
        PASS=$((PASS+1)); echo "  PASS: a two-digit year of 98 reads as 1998, not 2098"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the UTCTime sliding window is wrong"
    fi
    if printf '%s' "$DEROUT" | grep -qxF "der gen_na: 2871763198"; then
        PASS=$((PASS+1)); echo "  PASS: a GeneralizedTime past 2050 parses"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: a post-2050 GeneralizedTime does not parse"
    fi
    if printf '%s' "$DEROUT" | grep -qF "DERTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every certificate row ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: dertest did not finish"
    fi
    powered_off "dertest session" "$DEROUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the certificate reference is unavailable"
fi

echo "=== bignum and RSA-PSS ==="
# TWO LAYERS, ANCHORED SEPARATELY. The arithmetic is compared against Python's own
# `pow(b, e, n)` -- a different algorithm reaching the same number -- because Montgomery
# multiplication produces values with no visible structure, so there is nothing to eyeball
# and a missing domain transform is wrong by a factor of R every single time.
#
# The signatures are real RSASSA-PSS made by python-cryptography with a random salt, so the
# value being checked is not one this tree could have computed. The forgeries are RE-SIGNED
# rather than corrupted: each recovers the encoded message, breaks exactly one rule of
# RFC 8017 s9.1.2, and encrypts it again with the private key, so the arithmetic still checks
# out and the only thing wrong is the encoding.
if python3 "$DIR/tools/gen_rsatest.py" --ref > "$DIR/build-net/rsa_ref.txt" 2>/dev/null; then
    RSOUT="$(printf '\nrsatest\npoweroff\n' | timeout 300 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    rsbad=""
    while read -r _ rname rval; do
        printf '%s' "$RSOUT" | grep -qxF "rsa ${rname%:}: $rval" || rsbad="$rsbad ${rname%:}"
    done < "$DIR/build-net/rsa_ref.txt"
    rowset_check "RSA" "rsa" "$DIR/build-net/rsa_ref.txt" "$RSOUT"
    n="$(wc -l < "$DIR/build-net/rsa_ref.txt")"
    if [ -z "$rsbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n arithmetic and signature values match"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: RSA differs:$rsbad"
    fi
    for pair in "a 2048-bit modexp matches python's pow():rsa exp_real65537: " \
                "so does one with exponent 3:rsa exp_real3: " \
                "a modulus of all-ones limbs works (n0inv's hard case):rsa exp_lowff: " \
                "a real python-cryptography PSS signature verifies:rsa verify: 1" \
                "and a second one, over a different message:rsa verify2: 1" \
                "a flipped bit in the signature is refused:rsa bad_tamper: 0" \
                "a re-signed message without the 0xBC trailer is refused:rsa bad_trailer: 0" \
                "a re-signed message with the top bit set is refused:rsa bad_topbit: 0" \
                "a non-zero byte in the PS padding is refused:rsa bad_pad: 0" \
                "a missing 0x01 separator is refused:rsa bad_onebyte: 0" \
                "a flipped bit in the salt is refused:rsa bad_salt: 0" \
                "a signature over a different message is refused:rsa bad_hash: 0" \
                "a signature shorter than the modulus is refused:rsa bad_shortsig: 0" \
                "the right signature under the wrong modulus is refused:rsa bad_wrongkey: 0" \
                "an even exponent is refused:rsa bad_e_even: 0" \
                "an exponent of 1 is refused:rsa bad_e_one: 0" \
                "an even modulus is refused:rsa bad_n_even: 0" \
                "an RSAPublicKey with a third integer is refused:rsa bad_key_extra: 0" \
                "a modulus with a surplus leading zero is refused:rsa bad_key_nonmin: 0" \
                "Montgomery's overflow word decides one result:rsa mont: " \
                "and its final comparison decides another:rsa mont2: " \
                "an even modulus is refused by the arithmetic:rsa exp_even: 0" \
                "a value too large for its byte count is refused:rsa trunc: 0" \
                "a signature whose mask has its top bit set still verifies:rsa verify_masktop: 1" \
                "the same signature one modulus larger is refused:rsa bad_sig_plus_n: 0" \
                "an even modulus in a key is refused:rsa bad_key_even_n: 0" \
                "an even exponent in a key is refused:rsa bad_key_even_e: 0" \
                "an exponent of 1 is refused:rsa bad_key_e1: 0" \
                "a modulus with no sign byte is refused:rsa bad_key_nosign: 0" \
                "a modulus whose top bit is clear is refused:rsa bad_key_topclear: 0" \
                "an exponent with a leading zero it does not need is refused:rsa bad_key_e_nonmin: 0" \
                "a negative exponent is refused:rsa bad_key_e_neg: 0" \
                "a real PKCS#1 v1.5 signature verifies:rsa v15: 1" \
                "and a second one, over a different message:rsa v15b: 1" \
                "a flipped bit in a v1.5 signature is refused:rsa bad_v15_tamper: 0" \
                "a v1.5 signature over a different message is refused:rsa bad_v15_hash: 0" \
                "a v1.5 block without its leading zero is refused:rsa bad_v15_lead: 0" \
                "block type 2 instead of 1 is refused:rsa bad_v15_type: 0" \
                "a padding byte that is not 0xFF is refused:rsa bad_v15_psbyte: 0" \
                "a missing separator before the DigestInfo is refused:rsa bad_v15_sep: 0" \
                "the Bleichenbacher shape -- short padding, slack at the end -- is refused:rsa bad_v15_shortps: 0" \
                "a DigestInfo with the NULL parameters absent is refused:rsa bad_v15_nonull: 0" \
                "a DigestInfo naming SHA-1 over a SHA-256 hash is refused:rsa bad_v15_oid: 0" \
                "the v1.5 verifier refuses a PSS signature:rsa bad_v15_is_pss: 0" \
                "the PSS verifier refuses a v1.5 signature:rsa bad_pss_is_v15: 0" \
                "a v1.5 signature one byte short is refused:rsa bad_v15_shortsig: 0" \
                "a v1.5 signature one byte long is refused:rsa bad_v15_longsig: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$RSOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    if printf '%s' "$RSOUT" | grep -qF "RSATEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every RSA row ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: rsatest did not finish"
    fi
    powered_off "rsatest session" "$RSOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the RSA reference is unavailable"
fi

echo "=== X.509 path validation ==="
# STAGE 3. Stages 1 and 2 pinned a key, so the certificate's CONTENTS decided nothing: an
# expired certificate carried the pinned key, and a root that would sign for anybody was not
# in the picture. Here they decide everything, and each row is an ERROR CODE rather than a
# pass/fail, because a chain refused for the wrong stated reason sends whoever reads the log
# to the wrong place.
#
# Every chain is REAL -- signed by python-cryptography with fixed keys -- so a link that
# verifies does so because the arithmetic works. A "bad signature" made by flipping a byte
# would fail at the DER parse instead and prove nothing about the verifier.
if python3 "$DIR/tools/gen_chaintest.py" --ref > "$DIR/build-net/chain_ref.txt" 2>/dev/null; then
    CHOUT="$(printf '\nchaintest\npoweroff\n' | timeout 300 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    chbad=""
    while read -r _ chname chval; do
        printf '%s' "$CHOUT" | grep -qxF "chain ${chname%:}: $chval" || chbad="$chbad ${chname%:}"
    done < "$DIR/build-net/chain_ref.txt"
    rowset_check "chain" "chain" "$DIR/build-net/chain_ref.txt" "$CHOUT"
    n="$(wc -l < "$DIR/build-net/chain_ref.txt")"
    if [ -z "$chbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n chain outcomes match"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: chains differ:$chbad"
    fi
    for pair in "a leaf, an intermediate and a trusted root validate:chain ok: 0" \
                "the server's ORDER is a hint, not the path:chain ok_shuffled: 0" \
                "an unrelated certificate in the bundle changes nothing:chain ok_extra: 0" \
                "an RSA leaf validates (PKCS#1 v1.5, not PSS):chain ok_rsa_leaf: 0" \
                "an ECDSA P-256 leaf validates:chain ok_ec_leaf: 0" \
                "an RSA-signed LINK validates:chain ok_rsa_link: 0" \
                "an ECDSA-signed LINK validates:chain ok_ec_link: 0" \
                "a chain to a root we do not hold is refused (E227):chain untrusted_root: 227" \
                "a constrained CA validates a name inside its subtree:chain nc_ok: 0" \
                "a name outside every permitted subtree is refused (E310):chain nc_not_permitted: 310" \
                "wwwkernrift.test is NOT inside kernrift.test (E310):chain nc_suffix_trap: 310" \
                "an excluded subtree is refused (E309):chain nc_excluded: 309" \
                "a sibling of an excluded name still validates:chain nc_excluded_sibling_ok: 0" \
                "a wildcard against an exclusion is unevaluable (E308):chain nc_wildcard_vs_excluded: 308" \
                "a constraint type this build cannot judge is refused (E308):chain nc_unsupported_type: 308" \
                "nameConstraints on a leaf is refused (E307):chain nc_on_leaf: 307" \
                "an unconstrained sub-CA cannot launder a constraint (E310):chain nc_laundered: 310" \
                "a root's own constraints are enforced (E310):chain nc_root: 310" \
                "a missing intermediate is refused (E227):chain missing_inter: 227" \
                "an impostor with the right name and the wrong key is refused (E227):chain impostor_inter: 227" \
                "an expired leaf is refused (E229):chain expired: 229" \
                "a leaf that is not valid yet is refused (E229):chain not_yet: 229" \
                "a leaf whose SAN does not cover the host is refused (E230):chain name_mismatch: 230" \
                "an issuer with no basicConstraints is refused (E231):chain issuer_not_ca: 231" \
                "an issuer that withholds keyCertSign is refused (E231):chain issuer_no_certsign: 231" \
                "an unrecognised critical extension is refused (E232):chain critical_ext: 232" \
                "a pathLenConstraint with no room is refused (E233):chain pathlen: 233" \
                "no usable clock refuses rather than defaults (E234):chain no_clock: 234" \
                "a forged leaf-to-intermediate link is refused:chain forged_leaf_link: 227" \
                "a leaf directly under a root validates:chain ok_direct: 0" \
                "a forged leaf-to-root link is refused:chain forged_direct: 227" \
                "an expired INTERMEDIATE is refused, not just an expired leaf:chain inter_expired: 229" \
                "a FORGED RSA link is refused, not just a genuine one accepted:chain forged_rsa_link: 227" \
                "a FORGED ECDSA link is refused, not just a genuine one accepted:chain forged_ec_link: 227" \
                "a leaf issued for client auth is not a server (E235):chain leaf_eku_client: 235" \
                "a leaf issued for server auth validates:chain leaf_eku_server: 0" \
                "a leaf whose key may not sign is refused (E236):chain leaf_no_digsig: 236" \
                "a technically constrained intermediate is refused (E235):chain inter_eku_client: 235" \
                "a critical extension on an INTERMEDIATE is refused:chain inter_critical: 232" \
                "the trust store parses:chain bundle_ok: 2" \
                "a store with the wrong magic is refused:chain bundle_badmagic: 0" \
                "a truncated store is refused:chain bundle_short: 0" \
                "a store with trailing bytes is refused:chain bundle_trailer: 0" \
                "a store whose count exceeds its contents is refused:chain bundle_lies: 0" \
                "a store larger than the table is refused, not truncated:chain bundle_overcap: 0" \
                "a zero-length certificate in the store is refused:chain bundle_zerolen: 0" \
                "a two-certificate Certificate message parses:chain msg_two: 2" \
                "a server certificate_request_context is refused:chain msg_ctx: 0" \
                "an entry whose extensions overrun the list is refused:chain msg_badext: 0" \
                "a chain longer than the table is refused, not truncated:chain msg_overcap: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$CHOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    if printf '%s' "$CHOUT" | grep -qF "CHAINTEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every chain row ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: chaintest did not finish"
    fi
    powered_off "chaintest session" "$CHOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the chain reference is unavailable"
fi

echo "=== P-256 and ECDSA ==="
# THE WITNESS IS AFFINE. Jacobian coordinates are redundant -- (X:Y:Z) and (t^2 X : t^3 Y :
# tZ) are the same affine point -- so a wrong formula produces a point that is perfectly
# self-consistent and converts back without complaint. Nothing internal can catch that, so
# every point row here is compared against tools/p256_model.py's plain-integer affine
# implementation, which has no representation to be self-consistent in. The model found two
# real bugs in this design before it was written: a doubling that subtracted 4*beta instead
# of 8, and a Shamir index built against the wrong table order, which silently swaps the two
# scalars and still lands on the curve.
#
# The signature rows are OUTCOMES, not hex, and deliberately: ECDSA picks a random k, so the
# signature made at --emit time is not the one --ref would make. Hex rows come only from
# fixed inputs -- the private scalar is a literal. Getting that split wrong is what once had
# two rows of the certificate test contradicting each other with neither side wrong.
if python3 "$DIR/tools/gen_p256test.py" --ref > "$DIR/build-net/p256_ref.txt" 2>/dev/null; then
    PSOUT="$(printf '\np256test\npoweroff\n' | timeout 300 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    psbad=""
    while read -r _ pname pval; do
        printf '%s' "$PSOUT" | grep -qxF "p256 ${pname%:}: $pval" || psbad="$psbad ${pname%:}"
    done < "$DIR/build-net/p256_ref.txt"
    rowset_check "P-256" "p256" "$DIR/build-net/p256_ref.txt" "$PSOUT"
    n="$(wc -l < "$DIR/build-net/p256_ref.txt")"
    if [ -z "$psbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n curve and signature values match the affine model"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: P-256 differs:$psbad"
    fi
    for pair in "the base point doubles and adds correctly:p256 gx2: " \
                "(n-1)G is -G, so its x is the base point's:p256 gk3: 6b17d1f2" \
                "P + P falls back to doubling instead of dividing by zero:p256 add_pp: " \
                "P + (-P) is the point at infinity:p256 add_neg: 0" \
                "P + O is P:p256 add_inf: " \
                "doubling infinity stays infinity:p256 dbl_inf: 0" \
                "an operand whose Z is not 1 still adds correctly:p256 add_scaled: " \
                "u1*G + u2*Q by Shamir matches two separate multiplies:p256 shamir: " \
                "inversion by Fermat matches python's pow(a, p-2, p):p256 inv: " \
                "the base point is on the curve:p256 oncurve_g: 1" \
                "a y off by one is not:p256 oncurve_bad: 0" \
                "an x equal to p is refused rather than reduced:p256 oncurve_unreduced: 0" \
                "a real python-cryptography ECDSA signature verifies:p256 verify1: 1" \
                "and a second, over a different message:p256 verify2: 1" \
                "and a third, over the empty message:p256 verify3: 1" \
                "a signature over a different message is refused:p256 bad_hash: 0" \
                "r off by one is refused:p256 bad_r: 0" \
                "s off by one is refused:p256 bad_s: 0" \
                "r = 0 is refused:p256 bad_r0: 0" \
                "s = 0 is refused:p256 bad_s0: 0" \
                "r = n is refused:p256 bad_rn: 0" \
                "s = n is refused:p256 bad_sn: 0" \
                "a public key off the curve is refused:p256 bad_offcurve: 0" \
                "a key with x and y swapped is refused:p256 bad_swapped: 0" \
                "an uncompressed point parses:p256 pk_x: " \
                "a compressed point is refused rather than decompressed:p256 pk_compressed: 0" \
                "a point one byte short is refused:p256 pk_short: 0" \
                "a point with the wrong lead byte is refused:p256 pk_badtag: 0" \
                "the signature's two integers are found:p256 sig_r: " \
                "a byte after the signature SEQUENCE is refused:p256 sig_trailing: 0" \
                "a non-minimal leading zero is refused:p256 sig_nonmin: 0" \
                "a negative INTEGER is refused:p256 sig_negative: 0" \
                "a signature with one integer instead of two is refused:p256 sig_short: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$PSOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    if printf '%s' "$PSOUT" | grep -qF "P256TEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every P-256 row ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: p256test did not finish"
    fi
    powered_off "p256test session" "$PSOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the P-256 reference is unavailable"
fi

echo "=== ed25519 ==="
# Two references: tools/ed25519_model.py (from the spec, its own point arithmetic
# cross-checked against affine) and python-cryptography. Neither is emitted unless
# they agree and both reproduce RFC 8032 s7.1.
#
# The REJECTION rows carry as much weight as the vectors: a verifier that returns 1
# unconditionally passes every signature test ever written.
if python3 "$DIR/tools/ed25519_ref.py" > "$DIR/build-net/ed25519_ref.txt" 2>/dev/null; then
    EDOUT="$(printf '\ned25519test\npoweroff\n' | timeout 200 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    edbad=""
    while read -r _ ename evalue; do
        printf '%s' "$EDOUT" | grep -qxF "ed25519 ${ename%:}: $evalue" || edbad="$edbad ${ename%:}"
    done < "$DIR/build-net/ed25519_ref.txt"
    rowset_check "ed25519" "ed25519" "$DIR/build-net/ed25519_ref.txt" "$EDOUT"
    n="$(wc -l < "$DIR/build-net/ed25519_ref.txt")"
    if [ -z "$edbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $n Ed25519 values match RFC 8032 and python-cryptography"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: Ed25519 differs:$edbad"
    fi
    # Named individually, because "all values match" hides which property broke.
    for pair in "signatures verify:ed25519 ver3: 1" \
                "a modified message is rejected:ed25519 rej_msg: 0" \
                "a corrupted R is rejected:ed25519 rej_R: 0" \
                "a corrupted S is rejected:ed25519 rej_S: 0" \
                "a wrong public key is rejected:ed25519 rej_pk: 0" \
                "S+L is rejected (non-malleable):ed25519 rej_SplusL: 0" \
                "the valid signature still verifies:ed25519 still_ok: 1" \
                "a non-canonical key is rejected:ed25519 rej_noncanon: 0" \
                "an off-curve key is rejected:ed25519 rej_offcurve: 0" \
                "decode refuses an off-curve y:ed25519 dec_offcurve: 0" \
                "decode refuses a non-canonical y:ed25519 dec_noncanon: 0" \
                "decode accepts a valid key:ed25519 dec_valid: 1" \
                "S<L refuses exactly L:ed25519 ltl_l: 0" \
                "S<L accepts L-1:ed25519 ltl_lm1: 1" \
                "a point equals itself:ed25519 eq_self: 1" \
                "a point does not equal its y-negation:ed25519 eq_negy: 0"; do
        d="${pair%%:*}"; needle="${pair#*:}"
        if printf '%s' "$EDOUT" | grep -qF "$needle"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d"
        fi
    done
    if printf '%s' "$EDOUT" | grep -qF "ED25519TEST DONE"; then
        PASS=$((PASS+1)); echo "  PASS: every Ed25519 vector ran"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: ed25519test did not finish"
    fi
    powered_off "ed25519test session" "$EDOUT"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the Ed25519 references are unavailable or disagree"
fi

echo "=== randomness ==="
RNGSOFT="$(printf '\nrngtest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
RNGHARD="$(printf '\nrngtest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 -cpu max \
    -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$RNGSOFT" | grep -qF "RNGTEST OK"; then
    PASS=$((PASS+1)); echo "  PASS: the generator works with no hardware source"
else
    FAIL=$((FAIL+1)); echo "  FAIL: rngtest failed on the fallback path"
    printf '%s' "$RNGSOFT" | grep -iE 'rng' | sed 's/^/        /' | head -8
fi
if printf '%s' "$RNGSOFT" | grep -qF "rdrand: 0  rdseed: 0"; then
    PASS=$((PASS+1)); echo "  PASS: absent instructions are detected as absent"
else
    FAIL=$((FAIL+1)); echo "  FAIL: cpuid claimed instructions qemu64 does not have"
fi
# THE ROW THAT MATTERS MOST IN THIS SECTION. A machine with only jitter must say
# so; silence there is how weak randomness gets used believing it is strong.
if printf '%s' "$RNGSOFT" | grep -qF "NOTE: no hardware source"; then
    PASS=$((PASS+1)); echo "  PASS: a jitter-only seed is declared as such"
else
    FAIL=$((FAIL+1)); echo "  FAIL: a weak seed was not declared"
fi
if printf '%s' "$RNGHARD" | grep -qF "rdrand: 1  rdseed: 1"; then
    PASS=$((PASS+1)); echo "  PASS: present instructions are detected as present"
else
    FAIL=$((FAIL+1)); echo "  FAIL: cpuid missed rdrand/rdseed under -cpu max"
    printf '%s' "$RNGHARD" | grep -iE 'rdrand|seeded' | sed 's/^/        /' | head -4
fi
if printf '%s' "$RNGHARD" | grep -qF "seeded from: rdseed"; then
    PASS=$((PASS+1)); echo "  PASS: the strongest available source is used"
else
    FAIL=$((FAIL+1)); echo "  FAIL: rdseed was available and not used"
fi
if printf '%s' "$RNGHARD" | grep -qF "NOTE: no hardware source"; then
    FAIL=$((FAIL+1)); echo "  FAIL: the weak-source warning fired on a machine with one"
else
    PASS=$((PASS+1)); echo "  PASS: no warning when a hardware source was used"
fi

# --- and that it reaches the wire ------------------------------------------------
#
# The generator being sound is worth nothing if the protocols still use counters.
# This reads a capture of TWO exchanges and requires the values an off-path
# attacker would have to guess to DIFFER between them: the DNS transaction id and
# source port, the TCP initial sequence number and source port, and the IP
# identification field. Sequential values pass every rngtest row above.
RANDPCAP="$DIR/build-net/rand.pcap"; rm -f "$RANDPCAP"
python3 "$DIR/build-net/dnsd.py" 5356 >/dev/null 2>&1 &
RPID=$!
sleep 1
# `dns flush` BETWEEN THE TWO LOOKUPS. Since the resolver cached answers, the
# second `resolve gate.test` is a hit and never reaches the wire -- so the
# capture held ONE transaction id and this check read a working cache as a
# predictable generator. Flushing keeps the sample size the check needs while
# leaving what it measures alone.
printf '\nresolve gate.test 10.0.2.2 5356\ndns flush\nresolve gate.test\nget gate.test /hello\nget gate.test /hello\npoweroff\n' \
    | timeout 180 qemu-system-x86_64 -m 1024 -cpu max -display none -serial stdio \
      -netdev "user,id=n0,guestfwd=tcp:10.0.2.100:80-cmd:$DIR/build-net/gate_chunked.sh" \
      -device e1000,netdev=n0 \
      -object "filter-dump,id=f0,netdev=n0,file=$RANDPCAP" -kernel "$IMG" >/dev/null 2>&1
kill $RPID 2>/dev/null; wait $RPID 2>/dev/null
RANDV="$(python3 - "$RANDPCAP" <<'PYEOF'
import struct, sys
try: d = open(sys.argv[1], 'rb').read()
except Exception: print("NOPCAP"); raise SystemExit
dns_ids, dns_ports, syn_seqs, syn_ports, ip_ids = set(), set(), set(), set(), set()
off = 24
while off + 16 <= len(d):
    _, _, incl, _ = struct.unpack_from('<IIII', d, off); off += 16
    p = d[off:off+incl]; off += incl
    if len(p) < 34 or struct.unpack_from('>H', p, 12)[0] != 0x0800: continue
    h = p[14:34]
    ihl = (h[0] & 0x0F) * 4
    src = '.'.join(str(b) for b in h[12:16])
    if src != '10.0.2.15': continue            # only what WE emitted
    ip_ids.add(struct.unpack_from('>H', h, 4)[0])
    payload = p[14+ihl:]
    if h[9] == 17 and len(payload) >= 20:      # udp: dns query
        dns_ports.add(struct.unpack_from('>H', payload, 0)[0])
        dns_ids.add(struct.unpack_from('>H', payload, 8)[0])
    if h[9] == 6 and len(payload) >= 20:       # tcp
        flags = payload[13]
        if (flags & 0x12) == 0x02:             # SYN without ACK
            syn_ports.add(struct.unpack_from('>H', payload, 0)[0])
            syn_seqs.add(struct.unpack_from('>I', payload, 4)[0])
bad = []
if len(dns_ids) < 2:   bad.append(f"dns_ids={sorted(dns_ids)}")
if len(dns_ports) < 2: bad.append(f"dns_ports={sorted(dns_ports)}")
if len(syn_seqs) < 2:  bad.append(f"isns={sorted(syn_seqs)}")
if len(syn_ports) < 2: bad.append(f"tcp_ports={sorted(syn_ports)}")
if len(ip_ids) < 4:    bad.append(f"ip_ids={len(ip_ids)}")
# Sequential is not random: consecutive ids differing by exactly one is the
# counter this replaced.
for name, vals in (("dns_ids", dns_ids), ("isns", syn_seqs)):
    v = sorted(vals)
    if len(v) == 2 and (v[1] - v[0]) == 1: bad.append(f"{name}-sequential")
print("OK" if not bad else "BAD:" + ",".join(bad))
PYEOF
)"
if [ "$RANDV" = OK ]; then
    PASS=$((PASS+1)); echo "  PASS: ids, ports and sequence numbers differ between exchanges"
else
    FAIL=$((FAIL+1)); echo "  FAIL: something on the wire is still predictable ($RANDV)"
fi

powered_off "rng fallback session" "$RNGSOFT"
powered_off "rng hardware session" "$RNGHARD"
echo "=== NIC identity is read, not assumed ==="
NICOUT="$(printf '\nlink\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -netdev user,id=n0 \
    -device e1000,netdev=n0,mac=52:54:00:ab:cd:ef -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$NICOUT" | grep -qF "mac          : 52:54:00:ab:cd:ef"; then
    PASS=$((PASS+1)); echo "  PASS: the MAC follows the card, not a constant"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the MAC did not track -device e1000,mac="
fi

echo "=== argv through the syscall boundary ==="
AVSRC="$DIR/build-argv/argvdemo.kr"
mkdir -p "$DIR/build-argv"
cat > "$AVSRC" <<'AVEOF'
static uint64 cli_argc = 0
static uint64 cli_argv = 0
fn main() -> uint64 {
    print_str("argc=")
    print(cli_argc)
    print_str("\n")
    uint64 i = 0
    while i < cli_argc {
        print_str("  argv[")
        print(i)
        print_str("] = ")
        print_str(load64(cli_argv + i * 8))
        print_str("\n")
        i = i + 1
    }
    return 0
}
AVEOF
cat "$AVSRC" "$DIR/tools/krc_shim.kr" > "$DIR/build-argv/full.kr"
if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$DIR/build-argv/full.kr" \
        -o "$DIR/build-argv/argvdemo.arx" >/dev/null 2>&1 \
   && cp "$IMG" "$DIR/build-argv/av.img" \
   && python3 "$DIR/tools/mkbundle.py" "$DIR/build-argv/av.img" \
        argvdemo="$DIR/build-argv/argvdemo.arx" >/dev/null 2>&1; then
    AVOUT="$(printf '\nargvdemo alpha beta gamma\necho AVR0\nrun0 /bin/argvdemo alpha beta gamma\necho AVEND\npoweroff\n' | timeout 60 \
        qemu-system-x86_64 -m 1024 -display none -serial stdio \
        -kernel "$DIR/build-argv/av.img" 2>/dev/null | tr -d '\r' \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    for pair in "argv[0] is the program name:argv[0] = argvdemo" \
                "argv reaches the program:argv[1] = alpha" \
                "argv is split, not truncated:argv[3] = gamma" \
                "argc counts name plus arguments:argc=4"; do
        d="${pair%%:*}"; n="${pair#*:}"
        if printf '%s' "$AVOUT" | grep -qF "$n"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d  (missing '$n')"
        fi
    done

    # THE ROWS ABOVE ALREADY RAN UNPRIVILEGED. `argvdemo alpha beta gamma` goes
    # through the /bin lookup into `run`, which is ring 3 -- so argv, the
    # cmdline copy and the program's printing are all covered at CPL 3 by the
    # four rows above rather than by a separate invocation.
    #
    # `(cpl 3 confirmed)` counts traps the CPU itself stamped CPL 3 in the
    # frame's CS, so it cannot be produced by a launch that quietly stayed in
    # ring 0. run0 is the control and must read exactly 0; without it the
    # counter could be counting anything.
    AVR3="$(printf '%s' "$AVOUT" | sed -n '1,/AVR0/p')"
    AVR0="$(printf '%s' "$AVOUT" | sed -n '/AVR0/,/AVEND/p')"
    if printf '%s' "$AVR3" | grep -qF "(cpl 3 confirmed)"; then
        PASS=$((PASS+1)); echo "  PASS: a /bin program runs unprivileged by default"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: a /bin program runs unprivileged by default"
    fi
    if printf '%s' "$AVR0" | grep -qF "argv[3] = gamma"; then
        PASS=$((PASS+1)); echo "  PASS: run0 launches the same program in ring 0"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: run0 launches the same program in ring 0"
    fi
    if printf '%s' "$AVR0" | grep -qF "ring-3 syscalls: 0"; then
        PASS=$((PASS+1)); echo "  PASS: the ring-0 control traps from cpl 3 zero times"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the ring-0 control traps from cpl 3 zero times"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: could not build or bundle the argv program"
fi


echo "=== nothing writes into the bundle window during boot ==="
# THE BUNDLE USED TO SHARE ITS ADDRESSES WITH THE KERNEL'S FIXED BUFFERS, and
# nothing here measured that. `run /bin/krc` failed with E155 (container
# checksum mismatch) on a container that was byte-perfect on disk: krc.arx is
# 1.2 MB, so bundled at 0x500000 its payload ran up past 0x600000, and put_hex
# -- which writes into HEXBUF at 0x602000 -- is called by rec_boot_banner and
# ar_report_memory BEFORE bundle_install copies the payloads into ArFS. The
# bundle's own comment argued the overlap was harmless because the copy happens
# "before the shell runs"; it reasoned about the shell's line buffer and about
# typing, and missed the kernel's own boot-time hex printing.
#
# THE CLAIM IS ABOUT THE WINDOW, NOT ABOUT THOSE SIX BUFFERS. Chasing the
# buffers to their new addresses would test the fix; tiling the first 2 MiB of
# the window with eight identical payloads and demanding all eight read back
# tests the invariant, and keeps testing it for whatever gets placed there next.
# The generator reads BUNDLE_BASE from kernel.kr for the same reason.
#
# NON-VACUITY, measured on the tree before the fix (BUNDLE_BASE 0x500000):
# tile 4 -- 0x6000d0..0x6400d0 -- reads dad8544ac6c57384 against a host value of
# bc95726250234c90, and the other seven are green. That ONE tile is the finding,
# not a detail: HEXBUF at 0x602000 is the only one of the six buffers written
# before bundle_install runs. LINE, EXP, the alias arrays and the history ring
# are written by the shell, which starts after the copy, so a probe that only
# counted red tiles would have over-claimed. The fix still has to move all six,
# because the next payload past the copy is a different question.
BUNSRC="$DIR/build-bundle"
rm -rf "$BUNSRC"; mkdir -p "$BUNSRC"
BUNINFO="$(python3 "$DIR/tools/mkbundle_probe.py" "$BUNSRC")"
BUNTILES="$(printf '%s' "$BUNINFO" | sed -n 1p)"
BUNEXP="$(printf '%s' "$BUNINFO" | sed -n 2p)"
BUNLO="$(printf '%s' "$BUNINFO" | sed -n 3p)"
BUNHI="$(printf '%s' "$BUNINFO" | sed -n 4p)"
BUNARGS=(); BUNCMDS=""
for i in $(seq 0 $((BUNTILES - 1))); do
    BUNARGS+=("p$i=$BUNSRC/copy.bin")
    BUNCMDS="${BUNCMDS}sum /bin/p$i\n"
done
echo "  (tiling $BUNLO..$BUNHI with $BUNTILES copies, host sum $BUNEXP)"
if [ -n "$BUNEXP" ] \
   && cp "$IMG" "$BUNSRC/b.img" \
   && python3 "$DIR/tools/mkbundle.py" "$BUNSRC/b.img" "${BUNARGS[@]}" >/dev/null 2>&1; then
    BUNOUT="$(printf "\n${BUNCMDS}poweroff\n" | timeout 60 \
        qemu-system-x86_64 -m 1024 -display none -serial stdio -no-reboot \
        -kernel "$BUNSRC/b.img" 2>/dev/null | tr -d '\r' \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    # THE CONTROL. Without it a boot that installed nothing would redden every
    # row below for a reason that has nothing to do with corruption, and the
    # count is the bundle's own report rather than the test's arithmetic.
    if printf '%s' "$BUNOUT" | grep -qF "$BUNTILES file(s) from the image"; then
        PASS=$((PASS+1)); echo "  PASS: all $BUNTILES tiles reached /bin"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: all $BUNTILES tiles reached /bin"
        printf '%s' "$BUNOUT" | grep -a '\[bin\]' | sed 's/^/        /' | head -2
    fi
    BUNBAD=""
    for i in $(seq 0 $((BUNTILES - 1))); do
        got="$(printf '%s' "$BUNOUT" | awk -v p="/bin/p$i" '$1 == "sum:" && $NF == p { print $2; exit }')"
        [ "$got" = "$BUNEXP" ] || BUNBAD="$BUNBAD p$i=${got:-<none>}"
    done
    if [ -z "$BUNBAD" ]; then
        PASS=$((PASS+1)); echo "  PASS: every tile of the bundle window survives the boot byte-for-byte"
    else
        FAIL=$((FAIL+1))
        echo "  FAIL: the boot wrote into the bundle window  (host $BUNEXP, got$BUNBAD)"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: could not build or bundle the bundle-window probe"
fi
echo "=== launcher state does not leak between programs ==="
# ORDER-DEPENDENCE IS THE POINT OF THIS ROW. The main session happens to run
# arxtest BEFORE ring3test, and that ordering hid a real bug: the ring-3 exit
# thunk's BLOCK was not in svc_arena_reclaim's keep-set (the set compares block
# payload pointers, and ring3_thunk_addr is an interior pointer), so the sweep
# freed it after every launch. With arxtest first the thunk lands above the
# image and the reused block stops short of it -- survival by luck. With a
# ring3* command first the thunk lands at the bottom of the heap and the next
# image overwrites it, and every later launch returns into whatever replaced it.
#
# So this boots a session in the OPPOSITE order to the main one. A green main
# session proves nothing about it, which is exactly why it is its own row.
LEAKOUT="$(printf '\nring3test\narxtest\npoweroff\n' | timeout 90 \
    qemu-system-x86_64 -m 1024 -display none -serial stdio -no-reboot \
    -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
if printf '%s' "$LEAKOUT" | grep -qF "ARXTEST OK"; then
    PASS=$((PASS+1)); echo "  PASS: arxtest survives a ring-3 launch before it"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arxtest survives a ring-3 launch before it"
    printf '%s' "$LEAKOUT" | grep -aE 'ARXTEST|ring3 exit' | head -4 | sed 's/^/        /'
fi

echo "=== a hostile program, from ring 3 ==="
# SKIPPABLE IN THE HARD GATE'S REPEAT RUNS, on the same reasoning as the UEFI
# rows above: section 1 there is hunting intermittent filesystem and allocator
# failures, and nothing in this section can flake that way. The attacks are
# range checks against a constant, the exit code is a bitmask, and the fstest /
# errtest that follow are the LEAK baseline -- a deterministic claim about a
# count, not a timing-sensitive one. The main session already runs fstest four
# times and errtest twice per pass, so the flake coverage this would add is
# coverage that already exists.
#
# Run 1 carries it, so a regression still reddens the hard gate rather than
# only the plain gate. Measured saving below, with the SMEP rows.
if [ -n "${APEX_SKIP_ISO:-}" ]; then
    echo "  SKIP: hostile-program rows (APEX_SKIP_ISO set)"
else
# THE CONFUSED DEPUTY. The MMU cannot deliver this and never could: the program
# does not touch kernel memory itself, it asks the kernel to, and the kernel is
# allowed to. `ring3fault pf` covers the hardware half (a DIRECT write is
# refused by the U/S bit); this is the other half, and it is the half that has
# to be refused by code.
#
# The target is 0x400000 -- the kernel's own image -- rather than an unmapped
# address, which would be refused by accident. Every attack has a control that
# differs only in the pointer, so "returned 0" cannot be mistaken for EOF, a
# closed handle, or a syscall that was never dispatched.
#
# 40960 is 0xA000 with no failure bits. A base rather than 0, because 0 is also
# what a launch that silently did nothing returns.
#
# NON-VACUITY, measured by making svc_ptr_ok return 1 unconditionally: the exit
# becomes 43664 (= 40960 + 2048 + 512 + 128 + 16) and the console prints the
# leaked kernel bytes. The other two bits stay clear under that mutation because
# the path walk and free() are guarded by svc_path_ok and arena_free's own range
# check -- three mechanisms, and only the rows that depend on the mutated one
# flip.
HOSTSRC="$DIR/build-hostile"
rm -rf "$HOSTSRC"; mkdir -p "$HOSTSRC"
if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$DIR/tools/hostile_prog.kr" \
        -o "$HOSTSRC/hostile.arx" >/dev/null 2>&1 \
   && "$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$DIR/tools/selfwrite_prog.kr" \
        -o "$HOSTSRC/selfwrite.arx" >/dev/null 2>&1 \
   && cp "$IMG" "$HOSTSRC/h.img" \
   && python3 "$DIR/tools/mkbundle.py" "$HOSTSRC/h.img" \
        hostile="$HOSTSRC/hostile.arx" selfwrite="$HOSTSRC/selfwrite.arx" >/dev/null 2>&1; then
    HOUT="$(printf '\nrec mark\nrun /bin/hostile\nrec tail\necho HOSTREC\nmem\necho HOSTSW\nrun /bin/selfwrite\necho HOST0\nrun0 /bin/hostile\necho HOSTFS\nfstest\nerrtest\narxtest\nmem\npoweroff\n' | timeout 60 \
        qemu-system-x86_64 -m 1024 -display none -serial stdio -no-reboot \
        -kernel "$HOSTSRC/h.img" 2>/dev/null | tr -d '\r' \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    # 8 KiB, NOT 0. The baseline is the ring-3 exit thunk's block, which the
    # launcher allocates once and keeps for the life of the boot. It read 0 KiB
    # until the thunk's block was added to svc_arena_reclaim's keep-set -- that
    # is, this row and its twin below were green BECAUSE the sweep was freeing
    # a block the kernel still had a pointer to. A leak baseline passing on a
    # use-after-free is worth remembering the next time one reads LOWER than
    # expected -- that is a finding, not a pass.
    #
    for pair in "the hostile program's own output still works:HOSTILE" \
                "every out-of-arena pointer is refused, from ring 3:run: exit=40960" \
                "and it really was ring 3:(cpl 3 confirmed)" \
                "the arena is intact after it:arena in use    : 8 KiB"; do
        d="${pair%%:*}"; n="${pair#*:}"
        if printf '%s' "$HOUT" | grep -qF "$n"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d  (missing '$n')"
        fi
    done
    # --- EVERY REFUSED CALL LEAVES EXACTLY ONE ENTRY ------------------------
    #
    # The end-to-end check on the whole instrumentation chain, and it is nearly
    # free: the program's attacks are already enumerated and already asserted by
    # the exit bitmask, so the ring has a known number to match.
    #
    # SIX, NOT SEVEN. The brief for this task said seven, taking the number from
    # docs/ISOLATION.md #4, which said "all seven pointer-taking entry points"
    # and was wrong for as long as the program has existed. The failure bits are
    # 16, 128, 256, 512, 1024 and 2048 -- six attacks against five entry points,
    # con_write attacked twice. Four are refused by svc_ptr_ok (182), one by
    # svc_path_ok (183) and one by svc_mem_free (241). Both documents are now
    # corrected; the count here is derived from the bitmask, not from prose.
    #
    # BOUNDED BY A MARK, because this session runs the same program a SECOND
    # time under run0 and then runs fstest, errtest and arxtest. Counting kind-4
    # entries across the capture would be satisfied by the ring-0 run, so the
    # window is `rec mark` / `rec tail` around the ring-3 run alone -- exactly
    # the trap of "a row satisfied by output an earlier command produced" that
    # this plan keeps hitting, arranged so it cannot happen.
    #
    # THE MARK IS THE CONTROL, twice over: it proves the window opened where it
    # is supposed to, and every counted entry is required to sit AFTER it in
    # sequence, which is what makes "six" mean "six from this run".
    HRECSEG="$(printf '%s' "$HOUT" | awk '/rec: marked/ { f = 1; buf = ""; next }
                                          /HOSTREC/ { if (f) exit }
                                          f { buf = buf $0 "\n" }
                                          END { printf "%s", buf }')"
    HMARKSEQ="$(printf '%s' "$HRECSEG" | awk '/kind=1 code=0 arg=0x4d41524b/ { print $1; exit }')"
    if [ -z "$HMARKSEQ" ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: the hostile window never opened (no mark in rec tail)"
        printf '%s' "$HRECSEG" | grep -a 'kind=' | sed 's/^/        /' | head -4
    else
        HK4="$(printf '%s' "$HRECSEG" | awk -v s="$HMARKSEQ" \
            '$1 ~ /^[0-9]+$/ && $1 > s && $0 ~ /kind=4 / { n = n + 1 } END { print n + 0 }')"
        if [ "$HK4" -eq 6 ]; then
            PASS=$((PASS+1)); echo "  PASS: each of the six refused calls left exactly one record entry"
        else
            FAIL=$((FAIL+1))
            echo "  FAIL: the hostile run left $HK4 refusal entries after the mark, expected 6"
            printf '%s' "$HRECSEG" | grep -a 'kind=' | sed 's/^/        /' | head -10
        fi
        # AND THE THREE CODES, each named. A count of six is also satisfied by
        # six copies of one code -- which is what a guard wired to the wrong
        # constant would produce, and the shape the arg check below cannot see.
        for pair in "the buffer guard names 182:kind=4 code=182" \
                    "the path guard names 183:kind=4 code=183" \
                    "the free guard names 241:kind=4 code=241"; do
            d="${pair%%:*}"; n="${pair#*:}"
            if printf '%s' "$HRECSEG" | grep -qF "$n"; then
                PASS=$((PASS+1)); echo "  PASS: $d"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: $d  (no '$n' in the window)"
            fi
        done
        # THE ARGUMENT IS THE ATTACK'S OWN POINTER, not a placeholder. 0x400000
        # is the kernel image the program aimed at; an entry that recorded the
        # right code with a zero or a stale arg would tell a crash reader that a
        # refusal happened and nothing about what was refused.
        if printf '%s' "$HRECSEG" | grep -qF "kind=4 code=182 (syscall buffer pointer outside the caller's arena) arg=0x00400000"; then
            PASS=$((PASS+1)); echo "  PASS: the entry carries the address the program aimed at"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: the refusal entries do not carry arg=0x00400000"
        fi
        # THE OFF-BY-ONE ATTACK, separately. Eight bytes below the arena base is
        # the one attack whose pointer is not 0x400000, and it is the one a lower
        # bound off by a page would let through -- so its entry is what says the
        # record saw the near miss and not only the wild one.
        if printf '%s' "$HRECSEG" | grep -qF "kind=4 code=182 (syscall buffer pointer outside the caller's arena) arg=0x021ffff8"; then
            PASS=$((PASS+1)); echo "  PASS: the just-below-the-arena attack is recorded too"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: no entry for the pointer eight bytes below the arena base"
        fi
    fi

    # W^X, THE OTHER DIRECTION. `ring3fault nx` shows a page a program can write
    # cannot be executed; this shows a page it can execute cannot be written.
    # A kernel enforcing only one would let a program either run what it just
    # wrote, or rewrite what it is running.
    #
    # It has to be a LOADED ARX, not bytes poked into the arena: the property
    # belongs to the container, whose producer marks the code segment R-X and
    # whose loader applies that. Nothing hand-assembled into a heap allocation
    # has a code segment at all.
    #
    # 4242 IS ASSERTED ABSENT. The program exits with it after the store, so its
    # appearance means the write landed -- which is the entire failure being
    # tested, and it would otherwise look like an ordinary successful run.
    # Measured with the loader's flag application replaced by (1,1): the fault
    # disappears and `run: exit=4242`.
    HSW="$(printf '%s' "$HOUT" | sed -n '/HOSTSW/,/HOST0/p')"
    for pair in "the self-writing program reaches ring 3:SELFWRITE" \
                "a program cannot write its own code segment:fault: #PF err=0x7" \
                "and is killed rather than silently patched:run: exit=61454"; do
        d="${pair%%:*}"; n="${pair#*:}"
        if printf '%s' "$HSW" | grep -qF "$n"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d  (missing '$n')"
        fi
    done
    if printf '%s' "$HSW" | grep -qF "4242"; then
        FAIL=$((FAIL+1)); echo "  FAIL: the store to the code segment did not land (4242 present)"
    else
        PASS=$((PASS+1)); echo "  PASS: the store to the code segment did not land"
    fi

    # The same program in RING 0 must be refused identically. That is what
    # "refused by code" means: the guards are range checks, not a side effect of
    # the privilege level, and a kernel that only refused ring-3 callers would
    # still be wrong -- svc_run_program launches ring-0 programs today.
    H0="$(printf '%s' "$HOUT" | sed -n '/HOST0/,$p')"
    if printf '%s' "$H0" | grep -qF "run0: exit=40960"; then
        PASS=$((PASS+1)); echo "  PASS: the same attacks are refused in ring 0, by code"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the same attacks are refused in ring 0, by code"
    fi
    # 8 KiB is the retained exit-thunk block; see the note on the first
    # `arena in use` row above.
    #
    # THE LEAK BASELINES, WITH A HOSTILE PROGRAM IN THE MIX. Both suites count
    # blocks and inodes and require them restored, so running them AFTER two
    # attack runs is what turns "the attacks returned 0" into "the attacks
    # changed nothing". A refusal that still consumed a handle, or a free that
    # marked a block and then bailed, returns 0 and fails here.
    #
    # arxtest is in this session for the ARENA row rather than for its own sake:
    # it launches through arx_run_payload, a third launcher, and the reclaim
    # used to live in cmd_run where that path never reached it. The final
    # `arena in use` therefore covers all three ways a program can start.
    HFS="$(printf '%s' "$HOUT" | sed -n '/HOSTFS/,$p')"
    for pair in "the fs leak baseline holds after the attacks:FSTEST OK" \
                "the errno baseline holds after the attacks:ERRTEST OK" \
                "the loader's own launcher reclaims too:ARXTEST OK" \
                "and the arena is still at its baseline:arena in use    : 8 KiB"; do
        d="${pair%%:*}"; n="${pair#*:}"
        if printf '%s' "$HFS" | grep -qF "$n"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d  (missing '$n' after the hostile runs)"
        fi
    done
else
    FAIL=$((FAIL+1)); echo "  FAIL: could not build or bundle the hostile program"
fi
fi

echo "=== SMEP ==="
# CR4.SMEP makes a CPL-0 instruction fetch from a USER page fault. It is the
# answer to a kernel bug that jumps into memory a program controls: without it,
# corrupting a kernel function pointer buys you arbitrary code at ring 0.
#
# BOTH ARMS OF THE PROBE ARE MEASURED, because QEMU's default CPU model does NOT
# advertise SMEP -- so a single-arm test would report "unsupported" forever and
# never exercise the feature at all. The default model must say unsupported and
# `-cpu qemu64,+smep` must say on; if the default ever gains SMEP the first row
# reddens here rather than surfacing as the ring-0 controls elsewhere in this
# file mysteriously faulting.
#
# THE CANARY IS run0. Loaded images live in the arena, so entering one at CPL 0
# is precisely what SMEP refuses -- and `err=0x11` is the CPU spelling it out:
# bit 0 present, bit 4 instruction fetch, no user bit. The machine then halts,
# correctly, because a fault at CPL 0 has nowhere to unwind to. NOTREACHED is
# asserted ABSENT: without it a run that never executed run0 at all would pass.
#
# The conversion this depends on: every arena payload arxtest used to enter with
# call_ptr at CPL 0 now goes through ring 3. `ARXTEST OK` under +smep is what
# says that conversion is complete, and it is the row that would catch a new
# call_ptr into a loaded image.
#
# Skipped with the hostile rows under APEX_SKIP_ISO, and for a stronger reason:
# these are CPU-feature probes. Two boots to read a CR4 bit back cannot fail
# intermittently, and they depend on the hostile bundle anyway.
if [ -n "${APEX_SKIP_ISO:-}" ]; then
    echo "  SKIP: SMEP rows (APEX_SKIP_ISO set)"
elif [ -f "$HOSTSRC/h.img" ]; then
    SMEPOFF="$(printf '\nmem\npoweroff\n' | timeout 60 qemu-system-x86_64 \
        -m 1024 -display none -serial stdio -no-reboot -kernel "$HOSTSRC/h.img" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    SMEPON="$(printf '\nmem\narxtest\nrun /bin/hostile\necho SMEPCANARY\nrun0 /bin/hostile\necho NOTREACHED\npoweroff\n' \
        | timeout 120 qemu-system-x86_64 -cpu qemu64,+smep \
        -m 1024 -display none -serial stdio -no-reboot -kernel "$HOSTSRC/h.img" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    if printf '%s' "$SMEPOFF" | grep -qF "SMEP            : unsupported by cpu"; then
        PASS=$((PASS+1)); echo "  PASS: SMEP is refused on a cpu that lacks it, not blindly set"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: SMEP is refused on a cpu that lacks it, not blindly set"
    fi
    for pair in "SMEP is on when the cpu has it:SMEP            : on" \
                "the loader's payloads all run unprivileged under SMEP:ARXTEST OK" \
                "a program still runs under SMEP:(cpl 3 confirmed)" \
                "a ring-0 entry into an arena image is refused:EXCEPTION 14 (#PF) err=0x11"; do
        d="${pair%%:*}"; n="${pair#*:}"
        if printf '%s' "$SMEPON" | grep -qF "$n"; then
            PASS=$((PASS+1)); echo "  PASS: $d"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $d  (missing '$n')"
        fi
    done
    if printf '%s' "$SMEPON" | grep -qF "NOTREACHED"; then
        FAIL=$((FAIL+1)); echo "  FAIL: the machine kept going after the SMEP fault"
    else
        PASS=$((PASS+1)); echo "  PASS: the machine halts on the SMEP fault, as a cpl-0 fault must"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: SMEP rows need the hostile bundle, which did not build"
fi

echo "=== the error ladder decodes every documented code ==="
# The crash reader prints code names through ar_strerror. A code that is live in
# ERRORS.md but absent from the ladder prints "unknown error" -- and the codes
# most likely to be missing are the newest, which are exactly the ones a crash
# log carries. Derived from the two files rather than a hand-kept list, so
# adding a code without a string reddens this instead of surfacing in a log.
# COMMENTS STRIPPED, ANCHOR DROPPED, and the two go together. The anchor was
# added because an earlier version matched `if code ==` inside a comment; but
# `^[[:space:]]*` with `grep -o` yields at most ONE match per line, so two ladder
# statements written on a single line would escape the duplicate check entirely.
# Removing the comment text first lets the anchor go, and then every occurrence
# on a line is seen. 166 rungs on 166 lines today, so this changes no result --
# it removes a way for a future edit to hide one.
# THE DOCUMENTED SIDE IS THE PREAMBLE'S errdoc_codes, the one status filter the
# behavioural row in `session` also reads: a `live (host)` row is a desktop
# tool's code that no kernel decodes (F-17), and both ladders exempt it by the
# same derivation or not at all. S-FILTER (section ui-host) counts the callers.
# LEXICAL ORDER INTO comm, BOTH SIDES, IN THE C LOCALE. This used to feed comm
# `sort -un` (numeric) output, which comm reads as unsorted: deleting rung 9 or
# 96 reported 9 plus forty codes that did decode (measured at 1cafa56). It still
# went red, but a row that names the wrong codes sends the reader to the wrong
# rungs. The answer is put back in numeric order only for printing.
LADDER_SRC="$(sed 's,//.*,,' "$DIR/core/arfs.kr")"
LADDER_DOC="$(errdoc_codes kernel)"
LADDER_MISS="$(LC_ALL=C comm -23 \
    <(printf '%s\n' "$LADDER_DOC" | LC_ALL=C sort -u) \
    <(printf '%s' "$LADDER_SRC" | grep -oE 'if code == [0-9]+' | grep -oE '[0-9]+' | LC_ALL=C sort -u) | sort -n)"
LADDER_DUP="$(printf '%s' "$LADDER_SRC" | grep -oE 'if code == [0-9]+' | grep -oE '[0-9]+' | sort -n | uniq -d)"
if [ -z "$LADDER_DOC" ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: ar_strerror coverage: the documented kernel codes could not be read"
elif [ -z "$LADDER_MISS" ] && [ -z "$LADDER_DUP" ]; then
    PASS=$((PASS+1)); echo "  PASS: ar_strerror covers every documented code, with no duplicates"
else
    FAIL=$((FAIL+1)); echo "  FAIL: ar_strerror coverage"
    [ -n "$LADDER_MISS" ] && echo "        undecoded: $(printf '%s' "$LADDER_MISS" | tr '\n' ' ')"
    [ -n "$LADDER_DUP" ]  && echo "        duplicated: $(printf '%s' "$LADDER_DUP" | tr '\n' ' ')"
fi

echo "=== the record region overlaps nothing ==="
# MOSTLY DERIVED, and the exceptions are named because the original claim here
# said "derived, not a hand-kept list" while three of the five ranges below were
# hand-kept constants. That is the same overclaim this section exists to punish.
#
# The first version of this design put the region at 0x1800000 and listed
# "framebuffer/PDs/bundle/arena/heap" as the things to avoid -- omitting BB_MEM,
# which is what actually lives there. A hand-kept list omits the thing you did
# not think of, which is the thing that collides.
#
# FROM THE GUEST: the record base, the arena base and length, the heap base, and
# the framebuffer base. Those move with the kernel and the check follows them.
# HAND-KEPT HERE: BB_MEM's base and length, and the page-directory range --
# neither is reported by `mem`, so both are transcribed constants and both are
# exactly the residue that makes this row weaker than it reads. If either moves
# in kernel.kr without moving here, this row goes green over a real overlap. The
# arena-base equality below is what actually closes the hazard class, because it
# is derived on both sides.
#
# `ring3fault rec` rides along in the same boot: the arithmetic below pins the
# CONVENTION that keeps the region below the arena base, and that one pins the
# PROPERTY the convention exists for.
RECOUT="$(printf '\nmem\nring3fault rec\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -no-reboot -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rec_base_hex="$(printf '%s' "$RECOUT" | sed -n 's/.*record region   : \(0x[0-9a-f]*\).*/\1/p')"
arena_hex="$(printf '%s' "$RECOUT" | sed -n 's/.*arena base      : \(0x[0-9a-f]*\).*/\1/p')"
if [ -z "$rec_base_hex" ] || [ -z "$arena_hex" ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: mem did not report the record region and arena base"
else
    rb=$((rec_base_hex)); re=$((rb + 2097152)); ab=$((arena_hex))
    ok=1
    # BB_MEM is 24 MiB on the multiboot path and 3 MB long. This is the one the
    # original design walked into.
    # 25165824 + 1024*768*4 = 28311552. An earlier draft of this line said
    # 27262976, which is 26 MiB -- the comment said 3 MB and the number encoded
    # 2, so a region at 26-27 MiB would have overlapped BB's last MiB and stayed
    # green.
    [ $rb -lt 28311552 ] && [ $re -gt 25165824 ] && { ok=0; echo "        overlaps BB_MEM (24 MiB + 3 MB)"; }
    # THE FRAMEBUFFER FROM THE GUEST, since `mem` reports it -- one fewer
    # transcribed constant. 3 MB of scanout at 1024x768x4.
    fb_hex="$(printf '%s' "$RECOUT" | sed -n 's/.*framebuffer     : \(0x[0-9a-f]*\).*/\1/p')"
    if [ -z "$fb_hex" ]; then
        ok=0; echo "        could not read the framebuffer base from mem"
    else
        fbb=$((fb_hex)); fbe=$((fbb + 3145728))
        [ $rb -lt $fbe ] && [ $re -gt $fbb ] && { ok=0; echo "        overlaps the framebuffer ($fb_hex)"; }
    fi
    # page directories at 20 MiB + 12 KiB -- hand-kept, see the note above
    [ $rb -lt 20983808 ] && [ $re -gt 20971520 ] && { ok=0; echo "        overlaps the page directories"; }
    # THE BUNDLE WINDOW, 0x640000 .. 0x1400000, which this list did not have
    # when the bundle collided with the shell's buffers inside it. Hand-kept
    # like the two above, and named here so the omission is at least visible.
    # The shell buffers themselves are NOT in this list and no longer can be:
    # they moved into the kernel's BSS, which is one fewer transcribed constant
    # and exactly what the note at the top of this section asks for.
    [ $rb -lt 20971520 ] && [ $re -gt 6553600 ] && { ok=0; echo "        overlaps the bundle window"; }
    # and the arena must start exactly where the region ends
    [ $ab -ne $re ] && { ok=0; echo "        arena base $arena_hex is not the end of the region"; }
    # THE HEAP. The spec's overlap row demanded it and the first draft of this
    # gate dropped it -- which is precisely how the arena/heap overlap above
    # went unnoticed. A gate that omits a region cannot see a bug in it.
    heap_hex="$(printf '%s' "$RECOUT" | sed -n 's/.*heap base       : \(0x[0-9a-f]*\).*/\1/p')"
    alen="$(printf '%s' "$RECOUT" | sed -n 's/.*arena base.*len \([0-9]*\) MiB.*/\1/p')"
    if [ -n "$heap_hex" ] && [ -n "$alen" ]; then
        hb=$((heap_hex)); aend=$((ab + alen * 1048576))
        [ $hb -lt $aend ] && { ok=0; echo "        heap base $heap_hex is inside the arena (ends $aend)"; }
    else
        ok=0; echo "        could not read heap base / arena len from mem"
    fi
    if [ $ok = 1 ]; then
        PASS=$((PASS+1)); echo "  PASS: the record region overlaps nothing ($rec_base_hex, arena at $arena_hex)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the record region overlaps something"
    fi
    # THE SHELL'S BUFFERS ARE INSIDE THE IMAGE, which is the whole claim behind
    # moving them out of 0x600000. That band is EfiConventionalMemory under
    # OVMF -- measured type 7 at 0x00100000..0x00800000 on 256 MiB, 512 MiB and
    # 4 GiB -- so the firmware may allocate from it, and under multiboot there
    # is no map to consult at all. Memory the loader placed is the only memory
    # the kernel owns without asking.
    #
    # DERIVED ON BOTH SIDES: the address comes from `mem` in the guest, and the
    # bound is the load address plus the size of the file this gate just built.
    # A row that compared against 0x400000..0x500000 would be a constant that
    # goes stale the first time the image crosses a megabyte -- and it has, once
    # already, which is why mkbundle's pad had to move.
    #
    # NON-VACUITY, measured: put one buffer back the way it was --
    # `static uint64 LINE = 0x600000` in place of `static u8[512] LINE` -- and
    # `mem` reports 0x00600000 against an image ending at 0x4f7330, which this
    # row calls out by name. The kernel still boots and the shell still works
    # under that mutation, which is the whole difficulty: the old arrangement
    # was indistinguishable from the new one on every machine that happened not
    # to collide.
    shbuf_hex="$(printf '%s' "$RECOUT" | sed -n 's/.*shell buffers   : \(0x[0-9a-f]*\).*/\1/p')"
    imgend=$((4194304 + $(stat -c%s "$IMG")))
    if [ -z "$shbuf_hex" ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: mem did not report the shell buffer base"
    elif [ $((shbuf_hex)) -ge 4194304 ] && [ $((shbuf_hex)) -lt $imgend ]; then
        PASS=$((PASS+1)); echo "  PASS: the shell's buffers live inside the loaded image ($shbuf_hex)"
    else
        FAIL=$((FAIL+1))
        echo "  FAIL: shell buffers at $shbuf_hex are outside the image (0x400000..$(printf '0x%x' $imgend)) -- memory the kernel does not own"
    fi
fi

# THE PROPERTY ITSELF, not the convention that produces it. A ring-3 program
# reads the region's first word; the CPU must refuse it. err=0x5 is present,
# READ, user -- a page perfectly readable from ring 0 and closed to ring 3. A
# read rather than a write, because a write would fault on the W bit even if U
# had leaked and would prove nothing.
rectgt_hex="$(printf '%s' "$RECOUT" | sed -n 's/^ring3 rec target: \(0x[0-9a-f]*\).*/\1/p')"
if [ -n "$rec_base_hex" ] && [ "$rectgt_hex" = "$rec_base_hex" ]; then
    PASS=$((PASS+1)); echo "  PASS: ring3fault rec aimed at the region mem reports ($rectgt_hex)"
else
    # rec_base() is 0 before anything reserves the region, and address 0 faults
    # with the same 0x5 -- so without this row the next one passes with no
    # region at all.
    FAIL=$((FAIL+1)); echo "  FAIL: ring3fault rec target '$rectgt_hex' is not the record base '$rec_base_hex'"
fi
if printf '%s' "$RECOUT" | grep -q 'fault: #PF err=0x5'; then
    PASS=$((PASS+1)); echo "  PASS: a ring-3 read of the record region is refused (#PF err=0x5)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no '#PF err=0x5' -- the record region is readable from ring 3"
    printf '%s' "$RECOUT" | grep -aE 'fault:|ring3 fault exit' | sed 's/^/        /' | head -5
fi
# 61454 = 0xF000 + 14. 7 is the exit the program reaches only if the read
# SUCCEEDED, so it is the outcome this row exists to exclude.
if printf '%s' "$RECOUT" | grep -q 'ring3 fault exit: 61454'; then
    PASS=$((PASS+1)); echo "  PASS: the ring-3 reader was killed with 0xF000+14"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the ring-3 record reader did not die as a #PF"
fi
if printf '%s' "$RECOUT" | grep -q 'ring3 fault exit: 7'; then
    FAIL=$((FAIL+1)); echo "  FAIL: the ring-3 record read SUCCEEDED (exit 7)"
else
    PASS=$((PASS+1)); echo "  PASS: the ring-3 record read never completed"
fi

echo "=== the record survives a warm reset ==="
# THE WHOLE POINT OF THE SUBSYSTEM, and it shipped once with no coverage at all.
# A record that does not outlive the reboot it exists to explain is a 2 MiB
# reservation and nothing else, so the warm branch -- the magic check, the state,
# and the boot-sequence increment -- is proven here rather than argued.
#
# THREE BOOTS IN ONE QEMU, not three invocations. `-kernel` starts every new
# process from zeroed RAM, so a second `qemu-system-x86_64` can only ever
# observe another cold boot; what preserves the region is a RESET of the same
# machine. QMP `system_reset` does exactly that -- the image is re-blitted at
# 0x400000 and the region at 32 MiB is untouched.
#
# AND `-no-reboot` MUST NOT BE SET, which is the whole trick and cost an hour.
# With it, QEMU turns a QMP system_reset into a SHUTDOWN: the machine exits
# instead of resetting, the second `mem` never runs, and the row fails with a
# capture that looks merely short rather than wrong. Every other boot in this
# suite sets -no-reboot to stop a triple fault spinning; here the bound is the
# `timeout` and the polling limits below.
#
# A FIFO on stdin, not a pipeline, because the input has to be interleaved with
# the resets: `mem`, reset, `mem`, reset, `mem`. A here-string would deliver the
# whole script before the first reset and the shell would eat it.
#
# THREE, not two. Two boots cannot tell an increment from a constant: a warm
# branch that stored a literal 2 would satisfy "cold then warm at 2" perfectly.
# The third boot is what makes it a counter.
# THE QMP SOCKET LIVES IN /tmp, NOT UNDER $DIR. An AF_UNIX path caps at 107
# bytes, and $DIR is 111 when the gate runs from a git worktree
# (.claude/worktrees/agent-<40 hex>/) -- QEMU then fails to bind and the whole
# section dies for a reason that has nothing to do with the kernel. Found by a
# reviewer who could not run the gate at all from its worktree.
WD="$DIR/build-warm"; rm -rf "$WD"; mkdir -p "$WD"
WDQ="$(mktemp -d /tmp/apexwarm.XXXXXX)"
mkfifo "$WD/in"
timeout 120 qemu-system-x86_64 -m 128 -display none -serial stdio \
    -qmp "unix:$WDQ/q.sock,server,nowait" \
    -kernel "$IMG" < "$WD/in" > "$WD/out.raw" 2>/dev/null &
WQ=$!
exec 9> "$WD/in"
# Polls for the boot line, types `mem` ONCE, then polls for the answer. Typing
# on every iteration would queue a dozen `mem`s and put extra record lines in
# the capture, which the ordered comparison below would read as extra boots.
warm_phase() {  # $1 = how many 'record region' lines should exist when done
    local sent=0 _i
    for _i in $(seq 1 300); do
        [ "$(grep -ac 'record region' "$WD/out.raw" 2>/dev/null)" -ge "$1" ] && return 0
        if [ "$sent" -eq 0 ] && [ "$(grep -ac '\[mem\] ram=' "$WD/out.raw" 2>/dev/null)" -ge "$1" ]; then
            printf '\nmem\n' >&9; sent=1
        fi
        sleep 0.1
    done
    return 1
}
warm_reset() {
    python3 - "$WDQ/q.sock" <<'QMPEOF' >/dev/null 2>&1 || true
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
def rd(): time.sleep(0.4); return s.recv(65536)
rd(); s.send(b'{"execute":"qmp_capabilities"}\n'); rd()
s.send(b'{"execute":"system_reset"}\n'); rd()
s.close()
QMPEOF
}
warm_phase 1
warm_reset; warm_phase 2
warm_reset; warm_phase 3
exec 9>&-
kill "$WQ" 2>/dev/null; wait "$WQ" 2>/dev/null
WSEQ="$(tr -d '\r' < "$WD/out.raw" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' \
        | sed -n 's/.*record region   : 0x[0-9a-f]*  len [0-9]* KiB  boot \([0-9]*\)  state: \([a-zA-Z]*\).*/\1:\2/p')"
wcount="$(printf '%s\n' "$WSEQ" | grep -c ':')"
wstates="$(printf '%s\n' "$WSEQ" | sed -n 's/^[0-9]*://p' | tr '\n' ' ')"
wnums="$(printf '%s\n' "$WSEQ" | sed -n 's/:.*$//p' | tr '\n' ' ')"
rm -rf "$WD" "$WDQ"
# FIRST, because a short capture would make the two rows below vacuously true:
# "cold" and "1" are both correct prefixes of a run that only ever booted once.
if [ "${wcount:-0}" -eq 3 ]; then
    PASS=$((PASS+1)); echo "  PASS: three boots of one machine reported the record"
else
    FAIL=$((FAIL+1)); echo "  FAIL: warm-reset capture has ${wcount:-0} record reports, want 3 ($wstates)"
fi
# The MAGIC did its job: cold once, then warm for as long as the RAM lives.
# A second `cold` here means the region was re-initialised across a reset, which
# is the failure that makes the whole subsystem pointless -- the fault that
# killed the previous boot would be gone by the time anyone could read it.
if [ "$wstates" = "cold warm warm " ]; then
    PASS=$((PASS+1)); echo "  PASS: cold once, then warm across two resets"
else
    FAIL=$((FAIL+1)); echo "  FAIL: warm-reset states were '$wstates', want 'cold warm warm '"
fi
# THE COUNTER, asserted separately and deliberately not folded into the row
# above. "Which boot did this fault come from" is answered by this number and
# nothing else, and a warm branch that sets the state correctly while storing a
# constant would leave the states row entirely green.
if [ "$wnums" = "1 2 3 " ]; then
    PASS=$((PASS+1)); echo "  PASS: the boot sequence increments 1 -> 2 -> 3 across resets"
else
    FAIL=$((FAIL+1)); echo "  FAIL: boot sequence read '$wnums', want '1 2 3 '"
fi

# --- the ring, the lap, and the state no ordinary boot can reach --------------
#
# ONE MACHINE, FOUR BOOTS, and every one of them earns its place. This started
# as a two-boot capture for the ring alone; the two boots after it were folded
# in rather than given captures of their own, because each needs exactly what
# the previous boot leaves in RAM and a fresh QEMU cannot supply it.
#
#   boot 1  `rec mark`                     -> reset
#   boot 2  read the mark back; run a FULL LAP; mark again  -> reset
#   boot 3  read the lapped mark back; invalidate the header -> reset
#   boot 4  the region is CLOBBERED, and says so with an event
#
# ITS OWN CAPTURE, deliberately not folded into the three-boot one above. That
# capture asserts the HEADER survives -- state and boot counter -- and it stayed
# green for a full task while the ring underneath it was being wiped on every
# event, because nothing read an entry back after a reset. It also types nothing
# but `mem`, and its ordered state/counter comparison reads any extra record
# report as an extra boot, so the commands below cannot be added to it.
#
# THIS IS THE ROW THAT WOULD HAVE CAUGHT THE atomic_store MISCOMPILE. KernRift
# lowered atomic_store to `lock xchg`, which SWAPS: rec_event's `s` came back
# holding the slot's previous contents and the RH_RINGHEAD store wrote that
# instead, leaving the header's ring head at 0. rec_init restores rec_seq from
# that field, so boot 2 resumed at sequence 0 and the reader's `seq == s` filter
# rejected every entry -- a ring that was intact, warm, and entirely unreadable.
# Every single-boot row passed over it, because they all read the ring inside
# the boot that wrote it. Fixed in KernRift 6fe15b4; boots 1-2 are the pin, and
# one mark at sequence 1 is all that failure needs.
#
# BOOT 3 IS THE LAP, and sequence 1 cannot see what it sees. RH_RINGHEAD is a
# MONOTONE COUNT and not a slot index -- record.kr says so at the store, and
# nothing measured it. Store `s % REC_RING_SLOTS` there instead and boots 1-2
# stay perfectly green (1 % 7936 is 1); it is only past the wrap that the two
# spellings diverge, and then the next boot resumes at a sequence the ring has
# already used and the reader rejects the entire ring.
#
# BOOT 4 IS THE STATE NO BOOT REACHES ON ITS OWN. cold, warm and absent all
# happen by themselves; CLOBBERED needs the region to hold somebody else's bytes
# when rec_init runs, and no subsystem writes there yet. It was proved once by a
# probe that was then deleted, which left `rec_st = REC_ST_CLOBBERED` and the
# E_REC_CLOBBERED (239) raise beside it uncovered -- 239 was documented as
# `live` and was never once observed. `rec clobber` invalidates the header and
# does NOT put it back, which is the one hook in this subsystem that may not:
# the damage is what the next boot has to read. See rec_clobber_now.
echo "=== the event ring survives a warm reset ==="
RW="$DIR/build-warmring"; rm -rf "$RW"; mkdir -p "$RW"
RWQS="$(mktemp -d /tmp/apexring.XXXXXX)"   # see the AF_UNIX note above
mkfifo "$RW/in"
timeout 300 qemu-system-x86_64 -m 128 -display none -serial stdio \
    -qmp "unix:$RWQS/q.sock,server,nowait" \
    -kernel "$IMG" < "$RW/in" > "$RW/out.raw" 2>/dev/null &
RWQ=$!
exec 8> "$RW/in"
# Boots are counted on the [mem] BOOT LINE, which ar_report_memory emits from
# exactly one call site -- so an occurrence is a boot and not a report.
# WRITING TO A DEAD GUEST MUST NOT KILL THE SUITE. Every `printf ... >&8` below
# goes into a FIFO whose reader is the QEMU process. If that process fails to
# start, or is killed by its own `timeout`, the next write raises SIGPIPE and
# bash dies -- exit 141, ZERO failures reported, no summary line, and roughly
# two hundred later rows never run. Reproduced three times with an unstartable
# QEMU. A suite that stops early and says nothing is worse than one that fails,
# because the absence of a FAIL reads as success to everything downstream.
#
# Ignoring PIPE turns those writes into harmless EPIPE errors, so the waits
# below time out and report instead.
trap '' PIPE
# AND THE WAITS ARE CHECKED. Their return values were all discarded, so a
# timeout was indistinguishable from success and the rows simply read an empty
# capture. rw_need makes the timeout the failure it is, and latches so the rest
# of the section does not pile identical failures on top of the first.
RWLOST=0
rw_need() {  # <what timed out>
    RWLOST=1
    FAIL=$((FAIL+1))
    echo "  FAIL: ring capture never reached: $1"
    echo "        (guest alive: $(kill -0 "$RWQ" 2>/dev/null && echo yes || echo no); last line: $(tail -1 "$RW/out.raw" 2>/dev/null))"
}
rw_boots() { local n; n="$(grep -ac '\[mem\] ram=' "$RW/out.raw" 2>/dev/null)"; echo "${n:-0}"; }
# A DEAD GUEST ENDS THE WAIT AT ONCE. Without this each wait burns its full 90
# seconds before giving up, and there are twelve of them -- so an unstartable
# QEMU turned a fast, loud failure into eighteen minutes of silence followed by
# the outer timeout killing the suite before it could print a summary. Waiting
# for output from a process that has exited is never going to succeed.
rw_dead() { kill -0 "$RWQ" 2>/dev/null && return 1; return 0; }
rw_waitboot() { local _i; for _i in $(seq 1 900); do [ "$(rw_boots)" -ge "$1" ] && return 0; rw_dead && return 1; sleep 0.1; done; return 1; }
rw_waitstr() { local _i; for _i in $(seq 1 900); do grep -aqF "$1" "$RW/out.raw" 2>/dev/null && return 0; rw_dead && return 1; sleep 0.1; done; return 1; }
# WHEN THE STRING ALREADY HAPPENED ON AN EARLIER BOOT, waiting for its presence
# returns immediately and proves nothing, which is why three bare sleeps stood
# here. Waiting for the Nth occurrence is the same idea done deterministically:
# it cannot pass early, and it cannot pass late on a slow machine.
rw_waitcount() { local _i; for _i in $(seq 1 900); do
    [ "$(grep -acF "$1" "$RW/out.raw" 2>/dev/null)" -ge "$2" ] && return 0
    rw_dead && return 1; sleep 0.1; done; return 1; }
rw_reset() {
    python3 - "$RWQS/q.sock" <<'RQMPEOF' >/dev/null 2>&1 || true
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
def rd(): time.sleep(0.4); return s.recv(65536)
rd(); s.send(b'{"execute":"qmp_capabilities"}\n'); rd()
s.send(b'{"execute":"system_reset"}\n'); rd(); s.close()
RQMPEOF
}
rw_waitboot 1 || rw_need "rw_waitboot 1"
printf '\nrec mark\n' >&8
rw_waitstr 'rec: marked' || rw_need "rw_waitstr 'rec: marked'"
sleep 1
rw_reset
rw_waitboot 2 || rw_need "rw_waitboot 2"
# Read the mark back FIRST, before anything this boot writes can reach the ring.
printf '\nrec\nrec tail\n' >&8
rw_waitstr 'arg=0x4d41524b' || rw_need "rw_waitstr 'arg=0x4d41524b'"
# THE LAP. rectest already writes REC_RING_SLOTS + 1 events -- reused rather
# than reinvented, and it is the only thing in the kernel that wraps the ring.
# The mark after it is the entry boot 3 must find, at a sequence past the wrap.
printf '\nrectest\n' >&8
rw_waitstr 'RECTEST OK: the ring-0 latch held' || rw_need "rw_waitstr 'RECTEST OK: the ring-0 latch held'"
printf '\nrec mark\n' >&8
rw_waitcount 'rec: marked' 2 || rw_need "rw_waitcount 'rec: marked' 2"
rw_reset
rw_waitboot 3 || rw_need "rw_waitboot 3"
printf '\nrec\nrec tail\n' >&8
rw_waitcount 'arg=0x4d41524b' 2 || rw_need "rw_waitcount 'arg=0x4d41524b' 2"
# THE BARE FORM FIRST, and its refusal is asserted below: `rec clobber` destroys
# evidence on the NEXT boot, so it takes an explicit confirm the way the design
# says a destructive rec command must. Typing both here costs one line and pins
# the refusal on the same boot that exercises the hook.
printf '\nrec clobber\nrec clobber yes\n' >&8
rw_waitstr 'rec: clobbered' || rw_need "rw_waitstr 'rec: clobbered'"
sleep 1
rw_reset
rw_waitboot 4 || rw_need "rw_waitboot 4"
printf '\nmem\nrec tail\n' >&8
rw_waitstr 'code=239' || rw_need "rw_waitstr 'code=239'"
# A DRAIN, NOT A CONDITION, and labelled as one. `rw_waitstr 'code=239'` above
# already proves `rec tail` produced its output; this only lets the last bytes
# clear the serial buffer before the FIFO closes.
#
# It replaced a wait on the shell prompt, which never matched and silently spun
# for ninety seconds every run: rw_* grep out.raw, which still carries ANSI
# escapes, and the prompt is coloured -- `apex > ` appears 0 times raw and 2
# times after stripping. Nothing noticed until the waits' return values were
# checked. Any rw_wait* string must be output the guest prints UNCOLOURED.
sleep 1
exec 8>&-
kill "$RWQ" 2>/dev/null; wait "$RWQ" 2>/dev/null
RWOUT="$(tr -d '\r' < "$RW/out.raw" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rm -rf "$RW" "$RWQS"
# ATTRIBUTED TO A BOOT, not merely present in the capture. Four boots print into
# one file, boots 1 and 2 both write a mark, and `rec tail` on a later boot
# reprints entries an earlier boot already showed -- so a row that greps the
# whole capture can be satisfied by output from the wrong boot. This slices the
# capture at the [mem] lines and every row below reads one slice.
rwseg() { printf '%s\n' "$RWOUT" | awk -v n="$1" '/\[mem\] ram=/ { b = b + 1 } b == n { print }'; }
RWBOOTS="$(printf '%s' "$RWOUT" | grep -ac '\[mem\] ram=')"
# CONTROL FIRST. Without it a capture that never reached boot 4 would make the
# clobber rows vacuous -- both are shaped as "this string appears", and a
# capture that stopped early simply has no fourth slice to disagree with them.
# EXACTLY four, not at least: the sibling captures use -eq, and an unexpected
# FIFTH reset would mean the machine rebooted for a reason this script did not
# ask for -- which is a finding, not a pass.
if [ "${RWBOOTS:-0}" -eq 4 ]; then
    PASS=$((PASS+1)); echo "  PASS: the ring capture reached four boots of one machine"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the ring capture has ${RWBOOTS:-0} boots, want exactly 4 -- nothing below is about a later boot"
    printf '%s' "$RWOUT" | tail -6 | sed 's/^/        /'
fi
# The COUNT survives: rec_init restored rec_seq from a header field that really
# holds the ring head. `boot 2  events 1` and not `events 0`.
if rwseg 2 | grep -q 'rec: boot 2  events 1'; then
    PASS=$((PASS+1)); echo "  PASS: the event count survives the reset"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the event count did not survive the reset"
    printf '%s' "$RWOUT" | grep -a 'rec: boot ' | sed 's/^/        /' | head -4
fi
# And the ENTRY reads back, which is the part the count alone does not prove:
# a restored counter with an unreadable ring still fails the seq filter. Pinned
# to sequence 1 and to boot 2's slice, so a later boot's tail cannot supply it.
if rwseg 2 | grep -qE '(^|[^0-9])1 kind=1 code=0 arg=0x4d41524b'; then
    PASS=$((PASS+1)); echo "  PASS: the marked entry reads back after the reset"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the marked entry did not read back after the reset"
fi
# --- the lap survives too, not only the first sequence -----------------------
#
# CONTROL, and it is the one this section would be worthless without: every row
# below is about a sequence number past the wrap, and if the lap never ran there
# is no such sequence and the rows go quiet for a reason that has nothing to do
# with the ring. MEASURED, not assumed: drop `rectest` from the printf above and
# the gate reports 621/3 -- this row plus both lap rows, with this one naming the
# reason and the other two only able to say the ring did not survive.
if rwseg 2 | grep -q 'RECTEST OK: .* events, abandoned slot rejected'; then
    PASS=$((PASS+1)); echo "  PASS: a full lap of the ring was written before the reset"
else
    FAIL=$((FAIL+1)); echo "  FAIL: rectest did not run on boot 2, so the lap rows below prove nothing"
    printf '%s' "$RWOUT" | grep -a 'RECTEST' | sed 's/^/        /' | head -3
fi
# THE GUEST'S OWN SLOT COUNT, read off `rec` rather than copied from record.kr:
# the comparison is "past the wrap", and a hardcoded 7936 here would quietly
# stop meaning that the day the ring is resized.
RWSLOTS="$(rwseg 3 | sed -n 's/^.*rec: boot 3  events [0-9]*  slots \([0-9]*\).*/\1/p' | head -1)"
RWEVENTS="$(rwseg 3 | sed -n 's/^.*rec: boot 3  events \([0-9]*\)  slots [0-9]*.*/\1/p' | head -1)"
if [ -n "$RWSLOTS" ] && [ -n "$RWEVENTS" ] && [ "$RWEVENTS" -gt "$RWSLOTS" ]; then
    PASS=$((PASS+1)); echo "  PASS: the wrapped event count survives the reset ($RWEVENTS events > $RWSLOTS slots)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: boot 3 reports '${RWEVENTS:-none}' events against '${RWSLOTS:-none}' slots, want a count past the wrap"
fi
# AND THE LAPPED ENTRY READS BACK. Its slot held a DIFFERENT, valid entry from
# earlier in the same lap, so this is the reader's seq filter and the restored
# monotone counter agreeing across a reset -- the thing `s % REC_RING_SLOTS` in
# the RH_RINGHEAD store would break while leaving sequence 1 untouched.
RWLAP=0
if [ -n "${RWSLOTS:-}" ]; then
    RWLAP="$(rwseg 3 | awk -v s="$RWSLOTS" '$1 ~ /^[0-9]+$/ && $1 > s && $0 ~ /kind=1 code=0 arg=0x4d41524b/ { n = n + 1 } END { print n + 0 }')"
fi
if [ "${RWLAP:-0}" -ge 1 ]; then
    PASS=$((PASS+1)); echo "  PASS: a mark written past the wrap reads back after the reset"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no post-wrap mark in boot 3's tail -- the ring did not survive the lap"
    rwseg 3 | grep -a 'kind=' | sed 's/^/        /' | tail -4
fi
# --- CLOBBERED is not cold, and it says so on the next boot ------------------
#
# THE REFUSAL, before the control that depends on the confirmed form working.
# Without this, dropping the confirm requirement would go unnoticed -- and the
# failure mode it guards against is a mistyped word at a serial console
# destroying a panic somebody is trying to read.
if rwseg 3 | grep -q 'rec: refusing'; then
    PASS=$((PASS+1)); echo "  PASS: bare 'rec clobber' refuses without an explicit confirm"
else
    FAIL=$((FAIL+1))
    # NOT "acted without a confirm": this row only observes that the refusal
    # line is ABSENT, and a capture that died before the command was typed is
    # absent for a different reason entirely. Say what was observed.
    echo "  FAIL: no refusal from bare 'rec clobber' in the capture -- either the"
    echo "        confirm was dropped, or this boot never reached the command"
fi
# CONTROL. The hook has to have run, or boot 4 is an ordinary warm boot and the
# two rows below are absence-shaped again.
if rwseg 3 | grep -q 'rec: clobbered'; then
    PASS=$((PASS+1)); echo "  PASS: the header was invalidated before the third reset"
else
    FAIL=$((FAIL+1)); echo "  FAIL: 'rec clobber' did not run, so the CLOBBERED rows below prove nothing"
fi
# THE STATE, and the point is which WRONG answer it excludes. A region holding
# foreign bytes is reinitialised either way; what distinguishes the two is
# whether the machine says so. Reported as `cold`, "another subsystem grew into
# this memory" is indistinguishable from a first boot -- and the two demand
# opposite responses.
if rwseg 4 | grep -q 'state: CLOBBERED'; then
    PASS=$((PASS+1)); echo "  PASS: a region holding foreign bytes comes back CLOBBERED, not cold"
else
    FAIL=$((FAIL+1)); echo "  FAIL: boot 4 did not report CLOBBERED"
    rwseg 4 | grep -a 'record region\|state' | sed 's/^/        /' | head -3
fi
# AND THE EVENT, which is the half that outlives the shell. The state word only
# exists while someone is alive to type `mem`; the ring entry is what a machine
# that clobbered its record and then died leaves behind. This is error code 239
# being OBSERVED for the first time -- it has been documented as `live` since
# the ring landed, and until now the only proof it was ever raised was a probe
# that no longer exists.
if rwseg 4 | grep -q 'kind=0 code=239 (record region clobbered by another subsystem)'; then
    PASS=$((PASS+1)); echo "  PASS: the clobber is readable as event 239 on the next boot"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no E239 event on the boot after the clobber"
    rwseg 4 | grep -a 'kind=' | sed 's/^/        /' | head -4
fi


echo "=== CR0.WP binds ring 0 to its own read-only pages ==="
# WHAT THIS SECTION EXISTS FOR. Setting CR0.WP changed nothing any other row in
# this file can see: every one of them passed before the bit was set and after.
# That is not because the bit is idle, it is because WP is about the KERNEL
# writing a read-only page, and the suite's W^X rows -- `ring3fault nx`,
# `selfwrite` -- are ring-3 writes, which WP explicitly does not govern. A green
# gate was therefore no evidence at all, which is the shape of vacuity this
# project keeps rediscovering.
#
# TWO BOOTS, BECAUSE THE POSITIVE CASE KILLS THE MACHINE. `wptest yes` is a
# supervisor store into a page the kernel marked read-only; with WP set that is
# a #PF at CPL 0 and nothing after it runs.
WPC="$(printf '\nmem\nwptest\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -no-reboot -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g')"
WPF="$(printf '\nwptest yes\n' | timeout 60 qemu-system-x86_64 -m 1024 \
    -no-reboot -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g')"

for pair in "mem reports CR0.WP set:CR0.WP          : set" \
            "the scratch page really is mapped read-only:writable bit: clear (read-only)" \
            "with WP clear the same kernel store lands:with WP clear the kernel store LANDED"; do
    d="${pair%%:*}"; n="${pair#*:}"
    if printf '%s' "$WPC" | grep -qF "$n"; then
        PASS=$((PASS+1)); echo "  PASS: $d"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $d  (missing '$n')"
        printf '%s' "$WPC" | grep -a 'wptest\|CR0' | sed 's/^/        /'
    fi
done

# err=0x3 IS THE WHOLE CLAIM, DIGIT BY DIGIT. Bit 0 present, bit 1 write, bit 2
# USER -- and bit 2 is CLEAR here, which is what makes this a supervisor fault
# rather than another ring-3 one. A row matching only "#PF" would pass on the
# ring-3 faults this suite already produces in quantity.
if printf '%s' "$WPF" | grep -qF "EXCEPTION 14 (#PF) err=0x3"; then
    PASS=$((PASS+1)); echo "  PASS: a kernel store into a read-only page takes #PF err=0x3 at CPL 0"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no supervisor #PF err=0x3 from wptest yes"
    printf '%s' "$WPF" | tail -6 | sed 's/^/        /'
fi
# ASSERTED ABSENT, and this is the row that would catch a WP that does not bind:
# the line prints only if execution continued past the store.
if printf '%s' "$WPF" | grep -qF "wptest: STILL RUNNING"; then
    FAIL=$((FAIL+1)); echo "  FAIL: the store landed -- CR0.WP does not bind ring 0"
else
    PASS=$((PASS+1)); echo "  PASS: the store did not land (no STILL RUNNING line)"
fi

echo "=== a kernel fault is readable on the next boot ==="
# THE FEATURE THE WHOLE CRASH RECORD EXISTS FOR, and until this section nothing
# in the gate had ever observed a CPL-0 fault at all. `rec_fault` picks
# E_FAULT_KERNEL (240) in an `else` whose sibling three ring-3 faults exercise
# every session; the kernel half was chosen, written to the slot, and then
# halted over, so the number and the string it decodes to were unread by any
# row in this file.
#
# ONE QEMU PROCESS, TWO BOOTS. `-kernel` starts every new process from zeroed
# RAM, so a second `qemu-system-x86_64` invocation would read a record that
# never existed -- the banner would be absent for the most boring possible
# reason and the row would still look like it was testing something. What makes
# this work is a RESET of the same machine, which the guest arms itself:
# `rec crash` sets a latch, faults at CPL 0, and apex_fault_dispatch pulses the
# 8042 line after rec_fault has written the slot and before idt_report halts.
#
# AND `-no-reboot` MUST NOT BE SET, for the same reason the warm-reset captures
# above omit it: with it, QEMU turns the guest's reset into a shutdown and the
# second boot never happens.
#
# A FIFO rather than a pipeline, because the second boot has to be typed at.
# Everything after `rec crash` in a single `printf` would be sitting in the
# UART's receive FIFO across the reset, where the guest is not draining it --
# which is the same first-byte race the leading '\n' absorbs at every other
# boot in this file, except that here it would eat a whole command.
CD="$DIR/build-crash"; rm -rf "$CD"; mkdir -p "$CD"
mkfifo "$CD/in"
timeout 120 qemu-system-x86_64 -m 1024 -display none -serial stdio \
    -kernel "$IMG" < "$CD/in" > "$CD/out.raw" 2>/dev/null &
CQ=$!
exec 7> "$CD/in"
for _i in $(seq 1 300); do grep -aq '\[mem\] ram=' "$CD/out.raw" 2>/dev/null && break; sleep 0.1; done
# BOTH FORMS. `rec crash` halts the machine on purpose, so it takes the same
# explicit confirm `rec clobber` does; typing the bare form first pins the
# refusal without costing a boot.
printf '\nrec crash\nrec crash yes\n' >&7
for _i in $(seq 1 400); do [ "$(grep -ac '\[mem\] ram=' "$CD/out.raw" 2>/dev/null)" -ge 2 ] && break; sleep 0.1; done
sleep 1
printf '\nrec\nrec last\nrec tail\n' >&7
for _i in $(seq 1 300); do grep -aq 'rec: fault' "$CD/out.raw" 2>/dev/null && break; sleep 0.1; done
sleep 1
exec 7>&-
kill "$CQ" 2>/dev/null; wait "$CQ" 2>/dev/null
CRASHOUT="$(tr -d '\r' < "$CD/out.raw" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rm -rf "$CD"
crashrow () {   # $1 description, $2 needle
    if printf '%s' "$CRASHOUT" | grep -qF "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1"
        printf '%s' "$CRASHOUT" | tail -6 | sed 's/^/        /'
    fi
}
# CONTROL FIRST, and it is not a formality: every row below is a string match on
# a capture that would be missing entirely if the machine had simply halted.
CBOOTS="$(printf '%s' "$CRASHOUT" | grep -ac '\[mem\] ram=')"
if [ "${CBOOTS:-0}" -ge 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: the deliberate kernel fault really rebooted the machine"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the capture has ${CBOOTS:-0} boots, want 2 -- nothing below is about a second boot"
fi
# The headline row that stood here -- matching bare "last boot died: #PF" -- is
# gone: the err/cr2 row below is a strict superset of it, so it could never
# redden independently and only inflated the count.
# THE BANNER IS FROM THE SECOND BOOT, checked by position and not assumed. A
# banner printed before `rec crash` was typed would be reporting a fault from
# some earlier life of the record, which is not the claim this section makes.
CB_LINE="$(printf '%s\n' "$CRASHOUT" | grep -an 'last boot died' | head -1 | cut -d: -f1)"
CF_LINE="$(printf '%s\n' "$CRASHOUT" | grep -an 'faulting the kernel deliberately' | head -1 | cut -d: -f1)"
if [ -n "$CB_LINE" ] && [ -n "$CF_LINE" ] && [ "$CB_LINE" -gt "$CF_LINE" ]; then
    PASS=$((PASS+1)); echo "  PASS: the banner is printed after the crash, by the boot that followed it"
else
    FAIL=$((FAIL+1)); echo "  FAIL: banner at line '${CB_LINE:-none}', crash at line '${CF_LINE:-none}'"
fi
# THE FRAME, not merely the mnemonic. err=0x2 is present|write cleared|set, i.e.
# a WRITE to a not-present page, and cr2 is the 112 TiB address rec_crash_now
# stores to -- so a handler that recorded a zeroed frame, or the wrong fault,
# cannot satisfy this.
if printf '%s' "$CRASHOUT" | grep -qF "rec: refusing"; then
    PASS=$((PASS+1)); echo "  PASS: bare 'rec crash' refuses without an explicit confirm"
else
    FAIL=$((FAIL+1)); echo "  FAIL: 'rec crash' faulted the kernel without a confirm"
fi
crashrow "the banner carries the recorded error code and faulting address" \
    "last boot died: #PF err=0x00000002 cr2=0x700000000000"
# AND IT NAMES THE BOOT IT CAME FROM. Without this the banner could be printed
# from a slot whose RF_BOOT was never written.
crashrow "the banner attributes the fault to the previous boot" "(boot 1)"
# The reading boot is a LATER boot of the same machine: warm, sequence 2. This
# is what separates "the record survived a reset" from "the record was rebuilt".
crashrow "the boot that reads it is the second boot of the same machine" "rec: boot 2"
# CODE 240 AT LAST, from both sides. `rec last` renders the code from the
# recorded CS, and the ring entry carries the number the WRITER chose -- the
# `else` in rec_fault that nothing had ever observed, because a CPL-0 fault
# halts and the slot is only readable on the next boot. This is that next boot.
crashrow "the fault slot decodes as a ring-0 kernel death" \
    "cpl=0 boot 1 (the kernel took a CPU exception at ring 0)"
crashrow "and the ring entry carries error code 240, not the ring-3 code" \
    "kind=2 code=240 (the kernel took a CPU exception at ring 0)"

echo "=== a ring-3 fault does not arm the boot banner ==="
# THE CPL TEST IN rec_boot_banner, and the obvious version of this row is
# vacuous. `ring3fault pf`, `poweroff`, new QEMU: the banner is absent because
# the record is GONE, not because the check works, and the row stays green with
# the CPL test deleted. So the same machine reboots itself with the in-guest
# `reboot` command and the record comes back with it.
#
# WHICH MEANS THE ROW NEEDS A WITNESS THAT THE RECORD SURVIVED. An absence
# assertion over an empty record proves nothing at all, so the second boot is
# asked for `rec last` and must still be holding the CPL-3 fault from the first.
# Those two rows together are the test: the record is there, and the banner
# still did not fire.
#
# rectest RUNS IN BETWEEN, and that is not padding. rec_latchtest fabricates
# faults in the REAL slot to exercise the ring-0 latch, and the last one it
# writes is a CPL-0 fault stamped with the current boot. Left there, the next
# boot reads a valid ring-0 fault from an earlier boot and announces
# `last boot died: #PF rip=0x00c0de01` -- a kernel death that never happened,
# printed unprompted, on hardware as readily as here -- while any real fault
# record it overwrote is gone. rec_latchtest now saves and restores the slot,
# and this boot is where that is checked: the surviving record must still be the
# ring-3 fault with ITS OWN rip, and the banner must still be silent.
PD="$DIR/build-cpl"; rm -rf "$PD"; mkdir -p "$PD"
mkfifo "$PD/in"
timeout 120 qemu-system-x86_64 -m 1024 -display none -serial stdio \
    -kernel "$IMG" < "$PD/in" > "$PD/out.raw" 2>/dev/null &
PQ=$!
exec 7> "$PD/in"
for _i in $(seq 1 300); do grep -aq '\[mem\] ram=' "$PD/out.raw" 2>/dev/null && break; sleep 0.1; done
printf '\nring3fault pf\nrectest\nreboot\n' >&7
for _i in $(seq 1 400); do [ "$(grep -ac '\[mem\] ram=' "$PD/out.raw" 2>/dev/null)" -ge 2 ] && break; sleep 0.1; done
sleep 1
# `rec tail` AS WELL AS `rec last`, because the fabricated fault lands in BOTH
# the slot and the ring, and this section's `0x00c0de01` row can only see what
# the capture actually printed. Without this line the row passed while a
# counterfeit `kind=2 code=240 arg=0x00c0de01` sat in the ring across every
# warm reset -- the slot half was fixed a task earlier and the ring half was
# not, and the row that should have caught it was one typed command short.
printf '\nrec last\nrec tail\n' >&7
for _i in $(seq 1 300); do grep -aq 'rec: fault' "$PD/out.raw" 2>/dev/null && break; sleep 0.1; done
sleep 1
exec 7>&-
kill "$PQ" 2>/dev/null; wait "$PQ" 2>/dev/null
CPLOUT="$(tr -d '\r' < "$PD/out.raw" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rm -rf "$PD"
# COUNTED ON THE BOOT LINE, which is sound only because ar_report_memory has
# exactly ONE call site -- so each occurrence is one boot and not one report.
# Give it a second caller and every two-boot control in this file silently
# starts counting reports instead of boots, and a capture that never rebooted
# would satisfy them.
PBOOTS="$(printf '%s' "$CPLOUT" | grep -ac '\[mem\] ram=')"
if [ "${PBOOTS:-0}" -ge 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: the ring-3 capture reached a second boot"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the ring-3 capture has ${PBOOTS:-0} boots, want 2"
fi
# THE ANTI-VACUITY ROW, and it has to come first in the reader's mind: this is
# what makes the silence below meaningful rather than merely empty.
if printf '%s' "$CPLOUT" | grep -qF "cpl=3 boot 1 (a ring-3 program was killed by a CPU exception)"; then
    PASS=$((PASS+1)); echo "  PASS: the ring-3 fault is still in the slot after the reboot"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the ring-3 fault did not survive the reboot, so the banner's absence proves nothing"
    printf '%s' "$CPLOUT" | grep -a 'rec: ' | sed 's/^/        /' | head -3
fi
# AND THE SELF-TEST MUST ACTUALLY HAVE RUN. Demonstrated, not assumed: drop
# `rectest` from the capture's printf and all four rows below stay green -- the
# fabricated rip is absent because nothing fabricated it, which is the vacuous
# version of the same pass. This capture is the slot save/restore's only
# coverage, so the control belongs here rather than being inferred from the
# rectest section elsewhere in this file, which runs on a different boot.
if printf '%s' "$CPLOUT" | grep -qF "RECTEST OK: the ring-0 latch held"; then
    PASS=$((PASS+1)); echo "  PASS: the self-test ran on the boot whose slot is being checked"
else
    FAIL=$((FAIL+1)); echo "  FAIL: rectest did not run in this capture, so the rows below prove nothing"
    printf '%s' "$CPLOUT" | grep -a 'RECTEST' | sed 's/^/        /' | head -3
fi
# THE FABRICATED RIP BY NAME. The row above would still pass on a slot holding
# rec_latchtest's counterfeit CPL-0 fault if that fault happened to render a
# cpl=3 line, and more importantly this says WHICH record survived rather than
# merely that one did. 0xc0de01 is rec_latchtest's ring-0 rip; it must be absent
# from a capture whose only real fault was in ring 3.
if printf '%s' "$CPLOUT" | grep -qiF "0x00c0de01"; then
    FAIL=$((FAIL+1)); echo "  FAIL: rectest's fabricated ring-0 fault outlived the self-test"
    printf '%s' "$CPLOUT" | grep -ai '0x00c0de01' | sed 's/^/        /' | head -2
else
    PASS=$((PASS+1)); echo "  PASS: rectest leaves the slot as it found it"
fi
if printf '%s' "$CPLOUT" | grep -qF "last boot died"; then
    FAIL=$((FAIL+1)); echo "  FAIL: a ring-3 fault must not arm the boot banner"
    printf '%s' "$CPLOUT" | grep -a 'last boot died' | sed 's/^/        /' | head -2
else
    PASS=$((PASS+1)); echo "  PASS: a ring-3 fault does not arm the boot banner"
fi


echo "=== small machines: skip the carve, report it honestly, keep the shell ==="
# A BAND, NOT A SIZE, and the band is swept for a PROPERTY rather than pinned to
# a threshold. The first version of this section booted 33 MiB alone and passed,
# which is how 34-38 MiB shipped still panicking: the guard asked whether the
# region FITS in ar_ram when the failure it exists to prevent is whether taking
# it leaves a usable heap. 34 through 38 fit and starved. One size cannot see a
# band, and a pinned threshold would have to be edited every time AR_HEAP_BASE,
# REC_SIZE or the 4 MiB top reserve moves -- turning a real regression into an
# expected test edit.
#
# So nothing here knows where the boundary is. Every size must boot to a shell,
# and whichever side of the boundary it lands on, its two reports must AGREE:
#
#   state: absent  <=>  rec=0x00000000   (the carve was skipped, and said so)
#   state: cold    <=>  rec!=0x00000000  (the carve happened, and said so)
#
# THE TWO REPORTS ARE NOT THE SAME WITNESS, which is why agreement is worth
# asserting rather than either alone:
#   - `state:` comes from the `mem` COMMAND, so it only prints if a shell parsed
#     a typed line. It reads rec_st.
#   - `rec=` is on the `[mem]` BOOT LINE, which ar_report_memory emits after
#     bd_init and fs_mkfs and before any shell exists. It reads rec_base().
# A mutation to the state word alone leaves `rec=` green and is caught by the
# disagreement. A mutation to the carve kills the heap and takes the whole boot
# with it -- and that shows up in the SWEEP row alone, not in all three:
# measured, dropping `&& avail > 0x200000` gives 608/1, the single death being
# `34MiB:no-shell(PANIC: heap exhausted (E174))`, with both anti-vacuity rows
# still green. That is the correct behaviour and not a weakness: the sweep row
# is the one that speaks for liveness, and the pair below speak for the band's
# shape. An earlier draft of this comment claimed all three redden together,
# which was never measured and was false -- the same overclaiming this block
# was rewritten to remove.
#
# The last two rows are the anti-vacuity pair. Without them a build where every
# size reported `absent` -- the carve deleted outright -- would satisfy the
# consistency row perfectly, and a build where every size carved would satisfy
# it too. The band has to straddle the boundary for the sweep to mean anything.
#
# 32 MiB is deliberately NOT in the band: AR_HEAP_BASE is itself 32 MiB, so the
# HEAP base leaves physical RAM there, which is a pre-existing limit of the
# fixed layout and nothing to do with the record.
TINYBAD=""; TINY_SKIPPED=0; TINY_CARVED=0; TINY_RECBAD=
for tm in 33 34 36 38 40 48; do
    TINYOUT="$(printf '\necho TINYSHELL\nmem\nrec\nrec mark\npoweroff\n' | timeout 60 qemu-system-x86_64 -m $tm \
        -display none -serial stdio -no-reboot -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    # Twice: once in the terminal's echo of the typed line, once as the command's
    # output. One occurrence is a dead prompt echoing characters.
    tinyn="$(printf '%s' "$TINYOUT" | grep -c 'TINYSHELL')"
    tstate="$(printf '%s' "$TINYOUT" | sed -n 's/.*record region   : 0x[0-9a-f]*  len [0-9]* KiB  boot [0-9]*  state: \([a-zA-Z]*\).*/\1/p' | head -1)"
    # THE SHAPE OF THE BLOCK, not just the word in it. `head -1` above reads the
    # first state and ignores anything after it, which is how a defect here
    # shipped once already: routing `mem` through rec_state_name() made a small
    # machine print "absent" a second time, and a person reading the output
    # caught it, not this file. Reintroducing it leaves every row green.
    #
    # Pinned as ADJACENCY, because that is what a stray print breaks and what a
    # state-word count does not see: the record line is one line, and the arena
    # line follows it immediately. Anything emitted in between -- a duplicated
    # state, a debug line, a second block -- separates them.
    tafter="$(printf '%s' "$TINYOUT" | grep -aA1 'record region   : ' | sed -n '2p')"
    case "$tafter" in
        *"arena base"*) ;;
        *) TINYBAD="$TINYBAD ${tm}MiB:stray-line-after-record-block('$(printf '%s' "$tafter" | tr -d ' ' | cut -c1-20)')" ;;
    esac
    tbase="$(printf '%s' "$TINYOUT" | grep -ao 'rec=0x[0-9a-f]*' | head -1 | sed 's/^rec=//')"
    if [ "${tinyn:-0}" -lt 2 ]; then
        TINYBAD="$TINYBAD ${tm}MiB:no-shell($(printf '%s' "$TINYOUT" | grep -aoE 'PANIC[^(]*\([A-Z0-9]*\)' | head -1))"
        continue
    fi
    if [ "$tstate" = "absent" ]; then
        TINY_SKIPPED=$((TINY_SKIPPED+1))
        [ "$(( ${tbase:-0} ))" -eq 0 ] || TINYBAD="$TINYBAD ${tm}MiB:absent-but-rec=$tbase"
        # AND THE rec COMMAND MUST REFUSE, on the same boot that reported
        # absent. It used to print "rec: marked" over a mark rec_event had
        # discarded, and bare `rec` answered "boot 0  events 0  slots 7936" --
        # the geometry of a ring that does not exist. A machine with no record
        # must not resemble one with an empty record, which is the entire
        # reason the ABSENT state was added.
        printf '%s' "$TINYOUT" | grep -q 'rec: no region' \
            || TINY_RECBAD="$TINY_RECBAD ${tm}MiB:rec-answered"
        printf '%s' "$TINYOUT" | grep -q 'rec: marked' \
            && TINY_RECBAD="$TINY_RECBAD ${tm}MiB:claimed-a-mark"
    elif [ "$tstate" = "cold" ]; then
        TINY_CARVED=$((TINY_CARVED+1))
        [ "$(( ${tbase:-0} ))" -ne 0 ] || TINYBAD="$TINYBAD ${tm}MiB:cold-but-rec=${tbase:-none}"
    else
        TINYBAD="$TINYBAD ${tm}MiB:state='${tstate:-none}'"
    fi
done
if [ -z "$TINYBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: 33-48 MiB all boot, and every state word agrees with its record base"
else
    FAIL=$((FAIL+1)); echo "  FAIL: small-machine sweep --$TINYBAD"
fi
if [ "$TINY_SKIPPED" -ge 1 ]; then
    PASS=$((PASS+1)); echo "  PASS: the band contains machines too small to carve ($TINY_SKIPPED of 6 report absent)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no size in 33-48 MiB skipped the carve -- the guard is untested"
fi
# Guarded on TINY_SKIPPED so this cannot pass by never having run: if no size
# in the band reported absent, the row above is already red and this one would
# otherwise report a clean sweep over an empty set.
if [ "$TINY_SKIPPED" -ge 1 ] && [ -z "$TINY_RECBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: rec refuses on every machine with no region"
elif [ -n "$TINY_RECBAD" ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: rec answered where there is no region --$TINY_RECBAD"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no absent machine in the band, so rec's refusal went untested"
fi
if [ "$TINY_CARVED" -ge 1 ]; then
    PASS=$((PASS+1)); echo "  PASS: the band straddles the boundary ($TINY_CARVED of 6 still carve)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no size in 33-48 MiB carved a region -- the sweep proves nothing"
fi

echo "=== syscall ABI agreement ==="
APXSTD="$DIR/ci/.krc/kernrift/std/apexrift.kr"
[ -f "$APXSTD" ] || APXSTD="$DIR/../KernRift/std/apexrift.kr"
if [ -f "$APXSTD" ]; then
    nums() { grep -E "^static uint64 SYS_[A-Z_]+" "$1" | tr -s " " | sed "s/static uint64 //" | sort; }
    a="$(nums "$DIR/tools/krc_shim.kr")"
    b="$(nums "$APXSTD")"
    if [ "$a" = "$b" ] && [ -n "$a" ]; then
        PASS=$((PASS+1)); echo "  PASS: krc_shim.kr and std/apexrift.kr define the same syscall numbers"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: syscall ABI drift between krc_shim.kr and std/apexrift.kr"
        diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | head -8 | sed 's/^/        /'
    fi
    # The kernel decodes them as literals, so the table must also match dispatch.
    if grep -qE "if n == 1 +\{ return svc_con_write" "$DIR/core/syscall.kr"; then
        PASS=$((PASS+1)); echo "  PASS: sys_dispatch still decodes 1 as con_write"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: sys_dispatch no longer decodes 1 as con_write"
    fi
else
    echo "  SKIP: syscall ABI agreement (no KernRift std/apexrift.kr)"
fi

echo "=== every ArFS importer also pulls in the journal engine ==="
# core/arfs.kr's mkfs/mount now CALL into core/fsjournal.kr (jfs_clear_header,
# jfs_replay) and use JFS_MAX_BLK, so any target that imports arfs.kr but not
# fsjournal.kr fails to compile with undefined symbols -- which is exactly how
# begonia.kr and the arm64 svcprog witness broke when the journal was wired in.
# The codebase imports flat (arfs.kr imports nothing itself), so this cannot be
# fixed by a nested import; every importer must list both. Enforce it.
# TRACKED files only: an ignored, stale generated copy (a root _krcimg_arm64.kr
# from before the journal existed) is not part of the tree and is never built.
AJMISS="$(cd "$DIR" && for f in $(git ls-files -- '*.kr' | xargs -r grep -lE '^import ".*core/arfs\.kr"'); do
    grep -q 'core/fsjournal.kr' "$f" || printf '%s ' "$f"
done)"
if [ -z "$AJMISS" ]; then
    PASS=$((PASS+1)); echo "  PASS: every file importing core/arfs.kr also imports core/fsjournal.kr"
else
    FAIL=$((FAIL+1)); echo "  FAIL: these import arfs.kr but not fsjournal.kr (won't compile): $AJMISS"
fi

echo "=== krc_shim: the two arches share one body ==="
# tools/krc_shim_a64.kr is DERIVED FROM tools/krc_shim.kr and its header promises
# to "track it": everything below the sysN trap layer -- the twelve slot numbers,
# the file_* overrides with their 0-vs-(-1) reconciliation, argv construction,
# the syscall_raw/exec_process refusals -- is the same text, only the mechanism a
# call reaches the kernel by differs (int 0x80 vs svc #0). That promise was
# UNENFORCED: krc_shim_a64.kr appeared in no test, so a fix to the x86 shim's
# file handling could silently miss its twin and misroute every call on arm64.
# The shared span is fenced by KRC-SHIM-SHARED-BEGIN/END in both files; this gate
# makes "must track it" mechanical.
shimbody() { awk '/KRC-SHIM-SHARED-BEGIN/{f=1;next}/KRC-SHIM-SHARED-END/{f=0}f' "$1"; }
shimsys()  { grep -E "^static uint64 SYS_[A-Z_]+" "$1" | tr -s " " | sed "s/static uint64 //" | sort; }
XBODY="$(shimbody "$DIR/tools/krc_shim.kr")"
ABODY="$(shimbody "$DIR/tools/krc_shim_a64.kr")"
# -n guard: if the markers were deleted, shimbody returns "" and "" = "" would
# pass VACUOUSLY. An empty body is a failure, and the marker-presence rows below
# say which file lost its fence.
if [ -n "$XBODY" ] && [ "$XBODY" = "$ABODY" ]; then
    PASS=$((PASS+1)); echo "  PASS: krc_shim.kr and krc_shim_a64.kr share a byte-identical body"
else
    FAIL=$((FAIL+1)); echo "  FAIL: krc_shim.kr and krc_shim_a64.kr drifted in their shared body"
    diff <(printf '%s\n' "$XBODY") <(printf '%s\n' "$ABODY") | head -12 | sed 's/^/        /'
fi
if [ -n "$(shimsys "$DIR/tools/krc_shim.kr")" ] && [ "$(shimsys "$DIR/tools/krc_shim.kr")" = "$(shimsys "$DIR/tools/krc_shim_a64.kr")" ]; then
    PASS=$((PASS+1)); echo "  PASS: both krc_shim arches define the same syscall numbers"
else
    FAIL=$((FAIL+1)); echo "  FAIL: krc_shim.kr and krc_shim_a64.kr disagree on syscall numbers"
fi
for f in krc_shim.kr krc_shim_a64.kr; do
    if grep -q "KRC-SHIM-SHARED-BEGIN" "$DIR/tools/$f" && grep -q "KRC-SHIM-SHARED-END" "$DIR/tools/$f"; then
        PASS=$((PASS+1)); echo "  PASS: $f carries both shared-body markers"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $f is missing a shared-body marker (the body gate would pass vacuously)"
    fi
done

echo "=== svc_prog: the trap variants share one body ==="
# The Stage-1.5 proof program has two trap-based editions -- tools/svc_prog.kr
# (x86, int 0x80) and tools/svc_prog_el0.kr (arm64 EL0, svc #0) -- whose body AND
# _start are the same text; only the header and the sysN layer differ. The el0
# file's own header warns "three copies that drift are three different tests
# wearing one name". The committed fixtures only pin the compiled LENGTH (23130),
# which a body change can preserve while diverging, so this pins the source too.
# (tools/svc_prog_a64.kr is the ring-0 table edition, deliberately separate: its
# _start validates the services table, so it is NOT part of this identity.)
spbody() { awk '/SVC-PROG-SHARED-BEGIN/{f=1;next}/SVC-PROG-SHARED-END/{f=0}f' "$1"; }
SPX="$(spbody "$DIR/tools/svc_prog.kr")"
SPE="$(spbody "$DIR/tools/svc_prog_el0.kr")"
if [ -n "$SPX" ] && [ "$SPX" = "$SPE" ]; then
    PASS=$((PASS+1)); echo "  PASS: svc_prog.kr and svc_prog_el0.kr share a byte-identical body"
else
    FAIL=$((FAIL+1)); echo "  FAIL: svc_prog.kr and svc_prog_el0.kr drifted in their shared body"
    diff <(printf '%s\n' "$SPX") <(printf '%s\n' "$SPE") | head -12 | sed 's/^/        /'
fi
for f in svc_prog.kr svc_prog_el0.kr; do
    if grep -q "SVC-PROG-SHARED-BEGIN" "$DIR/tools/$f" && grep -q "SVC-PROG-SHARED-END" "$DIR/tools/$f"; then
        PASS=$((PASS+1)); echo "  PASS: $f carries both shared-body markers"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $f is missing a shared-body marker (the body gate would pass vacuously)"
    fi
done

echo "=== fat image (three boot paths) ==="
FATIMG="$DIR/apexrift-fat.img"
if python3 "$DIR/tools/mkfatimage.py" >/dev/null 2>&1; then
    fatout="$(printf '\nuname\npoweroff\n' | timeout 60 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$FATIMG" 2>/dev/null | tr -d '\r' \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    echo "  sha256 $(sha256sum "$FATIMG" | cut -c1-16)...  $(stat -c%s "$FATIMG") bytes"
    if printf '%s' "$fatout" | grep -qF "ApexRift x86_64 KernRift bare-metal"; then
        PASS=$((PASS+1)); echo "  PASS: fat image boots via x86_64 multiboot"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: fat image did not boot via multiboot"
    fi
    # THE SAME FILE as a UEFI application. Not a second artefact: it is renamed
    # to BOOTX64.EFI and handed to OVMF, which reads the PE headers krc emitted
    # and that the arm64 Image header shares its first 64 bytes with.
    if [ -r "$UEFI_CODE" ] && [ -z "${APEX_SKIP_UEFI:-}" ]; then
        FESP="$DIR/build-fatesp"; rm -rf "$FESP"; mkdir -p "$FESP/EFI/BOOT"
        cp "$FATIMG" "$FESP/EFI/BOOT/BOOTX64.EFI"
        cp "${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}" "$FESP/vars.fd"
        FULOG="$DIR/fat_uefi.txt"; rm -f "$FULOG"
        # POLLED, NOT WAITED OUT. Serial goes to a file here, so there is no
        # stdin to send `poweroff` down -- run synchronously under `timeout 90`
        # and this boot costs the full ninety seconds every time, for a result
        # that is on disk after three. MEASURED: 90s of test.sh's 159s, and 21
        # runs of test.sh per hard gate.
        #
        # This is the same shape as the UEFI desktop check further down, which
        # already backgrounds QEMU and polls; the log is removed FIRST for the
        # reason documented there -- a stale log from an earlier run matches
        # instantly and reports the previous build's result as though it were
        # fresh.
        timeout 90 qemu-system-x86_64 -M q35 -m 2048 -net none \
            -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE" \
            -drive "if=pflash,format=raw,unit=1,file=$FESP/vars.fd" \
            -drive "format=raw,file=fat:rw:$FESP" \
            -display none -serial "file:$FULOG" >/dev/null 2>&1 &
        FQ=$!
        # Both markers, because both are asserted below: waiting only for the
        # first would race the second and fail intermittently -- which is worse
        # than being slow.
        for _ in $(seq 1 300); do
            if grep -qa "\[mem\] ram=" "$FULOG" 2>/dev/null; then
                grep -qa "\[gop\] console" "$FULOG" 2>/dev/null && break
            fi
            sleep 0.1
        done
        kill $FQ 2>/dev/null
        wait $FQ 2>/dev/null
        if grep -qa "\[mem\] ram=" "$FULOG" 2>/dev/null; then
            PASS=$((PASS+1)); echo "  PASS: the same file boots as a UEFI application"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: fat image did not boot under OVMF"
        fi
        # THIS -m 2048 BOOT IS THE ONLY ONE THAT PROVES THE FRAMEBUFFER MAPPING.
        # The GOP BAR sits at 0x80000000, and 2 GiB is the size where RAM tops
        # out exactly there: an identity map sized from RAM alone stops one byte
        # short of the BAR, and gopcon's first fill kills the machine before the
        # IDT exists. The -m 8192 rows below never see that, because RAM above
        # 4 GiB drags their map to 10 GiB and covers the BAR by accident. The
        # [gop] line only prints after that first fill survives, so its absence
        # here is precisely "the framebuffer is not mapped".
        if grep -qa "\[gop\] console" "$FULOG" 2>/dev/null; then
            PASS=$((PASS+1)); echo "  PASS: GOP framebuffer mapped when RAM ends at the BAR (2 GiB boot)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: GOP framebuffer mapped when RAM ends at the BAR (no [gop] line at -m 2048)"
        fi
        rm -rf "$FESP"
    else
        echo "  SKIP: fat image UEFI path (no OVMF)"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: mkfatimage.py failed"
fi

echo "=== smbios chassis matrix ==="
smb_blob() {  # <path> <chassis-byte>
    python3 -c "
import sys
c = int(sys.argv[2], 0)
open(sys.argv[1],'wb').write(bytes([3,9,0,3,1,c,0,0,0]) + b'ApexTest\x00\x00')
" "$1" "$2"
}
smb_row() { # <description> <chassis> <expected substring>
    local blob out
    blob="$(mktemp /tmp/apex_smb_XXXX.bin)"
    smb_blob "$blob" "$2"
    out="$(printf '\nmachine\npoweroff\n' | timeout 30 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -smbios "file=$blob" -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    rm -f "$blob"
    if printf '%s' "$out" | grep -qF "$3"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing '$3')"
    fi
}
smb_row "smbios: entry point found by BIOS scan" 0x03 "smbios       : bios-scan"
smb_row "smbios: desktop chassis -> desktop"     0x03 "form factor  : desktop  (firmware)"
smb_row "smbios: laptop chassis -> laptop"       0x09 "form factor  : laptop  (firmware)"
smb_row "smbios: tablet chassis -> tablet"       0x1E "form factor  : tablet  (firmware)"
smb_row "smbios: handheld chassis -> handset"    0x0B "form factor  : handset  (firmware)"
smb_row "smbios: rack chassis -> server"         0x17 "form factor  : server  (firmware)"
# Bit 7 is a chassis LOCK flag, not part of the type. Unmasked, a locked desktop
# reads as 0x83 and matches nothing, so this row is the mask.
smb_row "smbios: chassis lock bit is masked off" 0x83 "form factor  : desktop  (firmware)"
# The firmware rung DECIDING, not merely reporting.
smb_row "smbios: laptop drives the ui mode"      0x09 "ui mode      : pointer-first  (firmware)"
# CONTRADICTION. Firmware claims a touch form factor; no touch device exists.
# Capabilities win, the mode falls through to the default rung, and the
# disagreement is reported rather than silently honoured (E178).
smb_row "smbios: tablet without touch does NOT force touch-first" 0x1E "ui mode      : pointer-first  (default)"
smb_row "smbios: the contradiction is reported as E178" 0x1E "conflict     : declared form factor implies touch, none probed (E178)"
# "Other" and "Unknown" are the spec saying it does not know. Honouring them as
# a form factor would be inventing one.
smb_row "smbios: chassis Other stays unknown"    0x01 "form factor  : unknown  (none)"
smb_row "smbios: chassis Unknown stays unknown"  0x02 "form factor  : unknown  (none)"

# --- UEFI: boots as an EFI application and reaches a GOP framebuffer ---------
#
# A SEPARATE BOOT from everything above, under OVMF rather than -kernel, so it
# cannot share the captured output and gets its own run.
#
# Skipped LOUDLY when the firmware is absent. A silent skip reads as coverage,
# and this is the row that will matter most once ApexRift moves off CSM -- the
# legacy path it replaces is exactly what produced the display and GPU trouble
# on real hardware.
if [ -n "${APEX_SKIP_UEFI:-}" ]; then
    echo "  SKIP: uefi rows (APEX_SKIP_UEFI set)"
elif [ ! -r "$UEFI_CODE" ]; then
    echo "  SKIP: uefi boot + GOP (no OVMF at $UEFI_CODE; apt install ovmf)"
else
    UOUT="$DIR/uefi_out.txt"
    # 8 GiB so there IS memory above 4 GiB to map and prove usable. At the
    # probe's default 256 MiB the high-memory row would report "none" and pass
    # vacuously, which is worse than not testing it. QEMU does not commit the
    # memory it is not asked for, so this costs nothing.
    OVMF_MEM=8192 "$DIR/tools/run-uefi-probe.sh" --shot > "$UOUT" 2>&1 || true
    ucheck() {
        if grep -qF "$2" "$UOUT"; then PASS=$((PASS+1)); echo "  PASS: $1"
        else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; fi
    }
    # Each row isolates one link in the chain, so a failure names which broke.
    ucheck "uefi image runs"              "KRUEFI-APEX marker"
    ucheck "uefi entry args survive"      "sig    = 5453595320494249  OK"
    ucheck "MS x64 call into firmware"    "KRUEFI-APEX conout"
    ucheck "GOP framebuffer located"      "locate ret = 0000000000000000"
    ucheck "GOP mode is XRGB-compatible"  "fmt=1"
    # Pixels on x == y, not merely lit: a solid fill looks right with a WRONG
    # pitch, a diagonal skews.
    # Now covers BOTH diagonals -- one drawn before ExitBootServices and one
    # after -- so it also proves the framebuffer outlives the firmware. A
    # separate verdict string distinguishes "died at ExitBootServices" from
    # "never worked", because those are different bugs.
    ucheck "GOP stride, before and after exit" "VERDICT: GOP framebuffer verified"
    # The memory map, which is what retires CMOS. Asserts the CALL succeeded and
    # that the map parsed into a sane descriptor stride -- 48 is what every
    # current firmware uses, but the code strides by the REPORTED size because
    # the spec allows it to grow, and a hardcoded stride reads a garbage map.
    ucheck "GetMemoryMap succeeds"        "getmmap ret = 0000000000000000"
    ucheck "memory map parses"            "desc=48"
    # ExitBootServices is the point of no return: no ConOut, no LocateProtocol,
    # no allocator afterwards. These assert the two things that must outlive it.
    ucheck "ExitBootServices succeeds"    "exitbs ret = 0000000000000000"
    ucheck "serial outlives the firmware" "post-exit: serial alive"
    # Our own page tables, replacing the firmware's. Identity-mapped, so every
    # pointer already in hand stays valid across the CR3 load -- anything else
    # would fault on the very next instruction, which is why "still running" is
    # a real assertion and not a log line.
    ucheck "own page tables load"         "cr3 loaded, still running"
    # The payoff: RAM above 4 GiB, which CMOS cannot see and the legacy identity
    # map does not reach. A READ-BACK, because a write into an unmapped or
    # aliased page can look like it succeeded.
    ucheck "memory above 4 GiB usable"    "read-back OK"

    # --- the KERNEL itself, booted as BOOTX64.EFI -------------------------
    #
    # The probe above proves the mechanisms; this proves ApexRift uses them.
    # Same kernel.kr as the multiboot image -- the boot path is chosen at
    # runtime from the system table's signature, so there is no second build
    # to drift out of step.
    KESP="$DIR/uefi_kesp"; rm -rf "$KESP"; mkdir -p "$KESP/EFI/BOOT"
    KOUT="$DIR/uefi_kernel_out.txt"
    if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/kernel.kr" \
              -o "$KESP/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1; then
        cp "${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}" "$KESP/vars.fd"
        # Stage a program on the ESP so the row below exercises the ONLY
        # mechanism that reaches real UEFI hardware: the firmware's file
        # protocol, read before ExitBootServices. The image bundle needs
        # multiboot's whole-file load and fw_cfg is a QEMU device, so neither
        # applies there. `kr` rather than `krc` because it is 15 KB against
        # 1.1 MB and this runs on every gate.
        ESP_PROG=0
        KRT="$DIR/ci/.krc/kernrift"
        # 2 = the source IS there and did not compile. That is a FAILURE, not a
        # skip: a skip here once claimed "no pinned KernRift source" while the
        # source sat on disk, and the tally just shrank with the gate still green.
        ESP_ERR=""
        if [ -f "$KRT/build/kr-runner.kr" ]; then
            cat "$KRT/build/kr-runner.kr" "$DIR/tools/krc_shim.kr" > "$KESP/kr_arx.kr"
            if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$KESP/kr_arx.kr" \
                      -o "$KESP/EFI/BOOT/kr.arx" >"$DIR/kr_arx.err" 2>&1; then ESP_PROG=1
            else ESP_PROG=2; ESP_ERR="$(grep -m1 ': error:' "$DIR/kr_arx.err" || grep -m1 -v '^[[:space:]]*$' "$DIR/kr_arx.err")"; fi
            rm -f "$KESP/kr_arx.kr" "$DIR/kr_arx.err"
        fi
        # NO poweroff, and no waiting for QEMU to exit. Input handed to the
        # pipe at startup is consumed by OVMF's boot manager during BDS, so a
        # piped `poweroff` never reaches this shell and waiting for a clean
        # shutdown burns the entire timeout on every run. That is 60 s a go, and
        # hardtest.sh runs the gate five times.
        #
        # THE LIMIT IS THE TIMING, NOT THE PATH. This comment used to read
        # "serial input never reaches the shell", which is what kept every UEFI
        # row in this section observing boot-time output alone. Input written
        # AFTER the prompt appears reaches it normally; the command rows at the
        # end of this section do exactly that, over a fifo pair. This capture
        # keeps the cheap shape because it is asserting boot lines and has
        # nothing to type.
        #
        # Poll for the prompt instead and kill it, exactly as the probe does.
        #
        # THE STALE CAPTURE MUST GO FIRST. Without this the poll greps last
        # run's file, matches instantly, kills QEMU before it has booted, and
        # the checks below read the previous run's output as though it were
        # fresh -- a test that reports yesterday's result, which is worse than
        # having no test. Caught exactly that way: a [mem] line survived from a
        # build whose UEFI detection had been broken.
        rm -f "$KOUT.raw" "$KOUT" "$DIR/uefi_screen.ppm"
        timeout 90 qemu-system-x86_64 -M q35 -m 8192 \
            -netdev user,id=un0 -device e1000,netdev=un0,mac=52:54:00:be:ef:01 \
            -no-reboot -display none -serial "file:$KOUT.raw" \
            -qmp "unix:$KESP/qmp.sock,server,nowait" \
            -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE" \
            -drive "if=pflash,format=raw,unit=1,file=$KESP/vars.fd" \
            -drive "format=raw,file=fat:rw:$KESP" >/dev/null 2>&1 &
        KQ=$!
        # '[mem] ram=' rather than the old 'Welcome to ApexRift': the banner is
        # a text-console string, and under UEFI the boot now ends at the
        # desktop, where it legitimately never prints. [mem] is the last line
        # every UEFI boot still puts on serial before the handover.
        for _ in $(seq 1 300); do
            grep -q '\[mem\] ram=' "$KOUT.raw" 2>/dev/null && break
            sleep 0.1
        done
        # THE WITNESS IS THE SCREEN. The GOP framebuffer is the only output a
        # real UEFI machine has -- no VGA text (CSM emulation, gone) and no
        # serial on this project's hardware -- and the boot's success state is
        # now the DESKTOP on it, which serial cannot see at all. The dump is
        # POLLED rather than taken after a fixed sleep: TCG boot times vary by
        # seconds, and an early dump shows the firmware's leftovers, which must
        # read as "not yet" rather than fail the gate.
        #
        # ONE CHECKER, SIX NUMBERS, EVERY COLOUR READ OUT OF THE OPERATOR'S OWN
        # kdeglobals -- ColorScheme=NordicDarker. These are not "colours that
        # look like the desktop": each is a value the scheme states, so a row
        # failing here means the desktop stopped painting what the scheme says.
        #
        #   pct     percent of pixels in desktop (46,52,64) or window-content
        #           (59,66,82) colours -- [Colors:Window] and [Colors:View]
        #   tb      title-bar pixels BELOW the panel. [WM] activeBackground is
        #           47,52,63 and so is the panel, so the count is restricted to
        #           y >= 28 or the panel alone would satisfy it
        #   wide    the panel's hairline present at BOTH screen edges on its
        #           last row -- catches a desktop composed for a hardcoded width
        #           inside a wider mode. It used to test the bottom taskbar; the
        #           panel is at the TOP now because that is where theirs is
        #   green   pixels in ForegroundPositive (163,190,140), which is the
        #           prompt and the caret and nothing else: the caret alone is
        #           16, the 'apex' glyphs push it near 100, so >=40 means the
        #           shell PROMPTED rather than merely rendered
        #   accent  ForegroundActive (61,174,233), drawn ONLY as the focus
        #           underline and the sysmon heading. Their scheme gives active
        #           and inactive title bars the SAME background, so focus is
        #           carried by text colour and by this line -- without a row for
        #           it, a desktop that had stopped indicating focus at all would
        #           pass every other check here
        #   alig    title-bar rows all start at x=25 -- a pitch bug shears rows
        #           progressively sideways, so alignment is the stride assertion
        cat > "$KESP/desk.py" <<'DEOF'
import sys
PANEL_H = 28
try:
    d = open(sys.argv[1], 'rb').read()
    p = d.split(b'\n', 3); w, h = (int(v) for v in p[1].split()); px = p[3]
except Exception:
    print("0 0 0 0 0 0"); raise SystemExit
def at(x, y):
    o = (y * w + x) * 3
    return (px[o], px[o+1], px[o+2])
bg = body = tb = green = accent = 0
for y in range(h):
    base = y * w * 3
    for x in range(w):
        i = base + x * 3
        c = (px[i], px[i+1], px[i+2])
        if c == (46, 52, 64): bg += 1
        elif c == (59, 66, 82): body += 1
        elif c == (61, 174, 233): accent += 1
        # GREEN ONLY BELOW THE PANEL. ForegroundPositive is the prompt and the
        # caret -- and it is also the panel's network indicator when the link is
        # up, 59 pixels of it. Counted whole-screen, "the shell prompted" was
        # satisfied by the network applet alone: a mutant that painted the caret
        # and the prompt in another colour still scored 59 against a threshold
        # of 40. The row names the terminal, so it counts the terminal.
        if c == (163, 190, 140) and y >= PANEL_H: green += 1
        if c == (47, 52, 63) and y >= PANEL_H: tb += 1
pct = 100 * (bg + body) // (w * h)
# The panel's separator hairline, in DecorationFocus, on its last row.
wide = 1 if at(4, PANEL_H - 1) == (76, 86, 106) and at(w - 5, PANEL_H - 1) == (76, 86, 106) else 0
edges = set()
for y in range(50, 71):
    e = -1
    for x in range(w):
        if at(x, y) == (47, 52, 63):
            e = x
            break
    edges.add(e)
alig = 1 if edges == {25} else 0
print("%d %d %d %d %d %d" % (pct, tb, wide, green, alig, accent))
DEOF
        dpct=0; dbar=0; dwide=0; dgreen=0; dalig=0; dacc=0
        for _ in $(seq 1 30); do
            sleep 1
            python3 - "$KESP/qmp.sock" "$DIR/uefi_screen.ppm" <<'QMPEOF' >/dev/null 2>&1 || true
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
def rd(): time.sleep(0.4); return s.recv(65536)
rd(); s.send(b'{"execute":"qmp_capabilities"}\n'); rd()
s.send(('{"execute":"screendump","arguments":{"filename":"%s"}}\n' % sys.argv[2]).encode()); rd()
s.close()
QMPEOF
            read -r dpct dbar dwide dgreen dalig dacc <<< "$(python3 "$KESP/desk.py" "$DIR/uefi_screen.ppm" 2>/dev/null)"
            [ "${dpct:-0}" -ge 40 ] && break
        done
        kill "$KQ" 2>/dev/null; wait "$KQ" 2>/dev/null
        sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g' "$KOUT.raw" > "$KOUT" 2>/dev/null || true
        kcheck() {
            if grep -qF "$2" "$KOUT"; then PASS=$((PASS+1)); echo "  PASS: $1"
            else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; fi
        }
        # THE NIC ON THE OTHER FIRMWARE. Not a duplicate of the legacy row: OVMF
        # assigns the BAR somewhere else entirely (0x81080000 on q35, against
        # 0xfeb80000 under SeaBIOS), so this proves the driver reads the address
        # out of PCI config rather than knowing it. Matched loosely on purpose --
        # pinning OVMF's exact BAR would make the row a hostage to firmware.
        # OVMF puts the BAR somewhere else entirely (0x81080000 on q35, against
        # 0xfeb80000 under SeaBIOS), so the address is matched loosely -- pinning
        # it would make the row a hostage to firmware. The MAC is matched
        # exactly, and it is a DIFFERENT one from the legacy boot's, so a driver
        # reusing the earlier value fails here while passing there.
        kcheck "nic comes up under UEFI too" "mac=52:54:00:be:ef:01 link=up"
        # THE DESKTOP, NOT ITS ABSENCE. These four replaced two rows that
        # grepped 'Welcome to ApexRift' and 'apex:/$' off serial -- text-console
        # strings whose disappearance is exactly what shipping the GUI means, so
        # keeping them would have made the gate fail on success. The UEFI boot
        # must still be proven to reach a working shell; it is just a graphical
        # one now, so the proof is pixels in colours only the desktop paints.
        if [ "${dpct:-0}" -ge 40 ]; then
            PASS=$((PASS+1)); echo "  PASS: kernel boots to the desktop as BOOTX64.EFI (${dpct}% desktop palette)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: kernel boots to the desktop as BOOTX64.EFI (${dpct:-0}% desktop palette, want >=40)"
        fi
        if [ "${dbar:-0}" -ge 5000 ] && [ "${dalig:-0}" -eq 1 ]; then
            PASS=$((PASS+1)); echo "  PASS: title bars drawn and stride-aligned (${dbar} px below the panel, rows at x=25)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: title bars drawn and stride-aligned (bar=${dbar:-0} alig=${dalig:-0})"
        fi
        if [ "${dwide:-0}" -eq 1 ]; then
            PASS=$((PASS+1)); echo "  PASS: the panel spans the full GOP width"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: the panel spans the full GOP width (hairline missing at an edge)"
        fi
        # FOCUS IS INDICATED AT ALL. Measured 2536 px on a 1280x800 OVMF boot,
        # so 100 is far below a real frame and far above the zero a desktop that
        # had stopped drawing the accent would produce.
        if [ "${dacc:-0}" -ge 100 ]; then
            PASS=$((PASS+1)); echo "  PASS: the focused window is indicated (${dacc} accent px)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: the focused window is indicated (accent=${dacc:-0}, want >=100)"
        fi
        # 8144 MiB is the UEFI map's figure at -m 8192. CMOS reports ~2000 here
        # because that is all that fits below the PCI hole, so this number is
        # also the proof that the UEFI path is the one being taken.
        # A THRESHOLD, not the exact figure. The number shifts with whatever
        # the firmware has allocated -- staging a program on the ESP moved it by
        # the size of that allocation -- and pinning it makes an unrelated
        # change look like a memory bug. What discriminates is the ORDER of
        # magnitude: CMOS can only see ~2000 MiB below the PCI hole here, so
        # anything above 8000 proves the UEFI map is the one in use.
        kram=$(grep -ao 'ram=[0-9]*MiB' "$KOUT" | head -1 | tr -dc '0-9')
        if [ "${kram:-0}" -gt 8000 ]; then
            PASS=$((PASS+1)); echo "  PASS: kernel uses the UEFI memory map (${kram}MiB)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: kernel uses the UEFI memory map (got ${kram:-0}MiB, want >8000)"
        fi
        kcheck "arena mapped above 4 GiB"     "u=yes k=no"
        # THE UEFI CARVE, which nothing else in this suite can see. The
        # multiboot rows above all go through `mem` at the shell, and this
        # capture types nothing -- so every record assertion made through `mem`
        # is blind to the UEFI path. Delete the carve out of ar_mm_init_uefi
        # and, without this row, the suite stays green. (The command rows at the
        # end of this section could now run `mem` here too; this row is kept
        # because it reads the boot line, which needs no shell at all.)
        #
        # DERIVED, not pinned: the base is firmware-derived and above 4 GiB
        # here, so the exact value is OVMF's to change. What is asserted is
        # what the code promises -- non-zero (a region was taken) and 2 MiB
        # aligned (the arena that follows it is still PDE-aligned, which is the
        # whole reason the reservation is a full page).
        krec="$(grep -ao 'rec=0x[0-9a-f]*' "$KOUT" | head -1 | sed 's/^rec=//')"
        if [ -n "$krec" ] && [ "$((krec))" -ne 0 ] && [ $(( $((krec)) % 2097152 )) -eq 0 ]; then
            PASS=$((PASS+1)); echo "  PASS: the record region is carved on the UEFI path too ($krec)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: UEFI record base '${krec:-none}' is absent or not 2 MiB aligned"
        fi
        # The PROMPT, not a command result -- and here that restriction is
        # real rather than inherited. This boot keeps its display, so the
        # console is the desktop's terminal window and the only way in is the
        # emulated keyboard; serial can neither read nor write it. The prompt
        # proves the shell loop reached its read. Whether typed input reaches
        # the GUI terminal is still NOT claimed by this suite -- the command
        # rows at the end of this section answer the question for the serial
        # console, on a boot with -vga none, which is a different console. The green is
        # rgb(120,230,150) -- the prompt's 'apex' and the caret, and nothing
        # else on the desktop.
        if [ "${dgreen:-0}" -ge 40 ]; then
            PASS=$((PASS+1)); echo "  PASS: shell prompts in the terminal window (${dgreen} px prompt green)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: shell prompts in the terminal window (${dgreen:-0} px prompt green, want >=40)"
        fi
        if [ "$ESP_PROG" -eq 1 ]; then
            kcheck "/bin loads from the ESP"  "file(s) from the ESP"
        elif [ "$ESP_PROG" -eq 2 ]; then
            FAIL=$((FAIL+1)); echo "  FAIL: /bin from ESP: the pinned kr-runner did not compile: ${ESP_ERR:-no output}"
        else
            echo "  SKIP: /bin from ESP (no pinned KernRift source to build kr)"
        fi
        # Counts pixels in the console's FOREGROUND colour, so it measures
        # glyphs drawn rather than "the screen is not black" -- a cleared
        # background would pass the latter.
        gsam=$(python3 - "$DIR/uefi_screen.ppm" 2>/dev/null <<'GEOF'
import sys
try: d = open(sys.argv[1], 'rb').read()
except Exception: print(0); raise SystemExit
p = d.split(b'\n', 3)
w, h = (int(v) for v in p[1].split()); px = p[3]
n = 0
for y in range(0, h, 2):
    for x in range(0, w, 2):
        o = (y * w + x) * 3
        if px[o] > 0xA0 and px[o+1] > 0xA0 and px[o+2] > 0xA0: n += 1
print(n)
GEOF
)
        if [ "${gsam:-0}" -gt 50 ]; then
            PASS=$((PASS+1)); echo "  PASS: text renders on the GOP framebuffer ($gsam px)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: text renders on the GOP framebuffer (only ${gsam:-0} px)"
        fi

        # --- the record survives a warm reset on the DEFAULT boot path -------
        #
        # THE ONE CLAIM THE WHOLE SUBSYSTEM RESTS ON, MEASURED ON THE FIRMWARE
        # THAT ACTUALLY SHIPS. Every warm-reset row above runs under SeaBIOS via
        # `-kernel`; run.sh boots UEFI, real hardware boots UEFI, and a
        # firmware that scrubs RAM during PEI would leave the crash record with
        # no cross-boot guarantee at all on the path that matters most -- while
        # the multiboot rows stayed green. The design flagged this as unproven.
        # It is proven here: OVMF (edk2, OVMF_CODE_4M) preserves the region
        # across a QMP system_reset, and preserves its ADDRESS with it.
        #
        # NOTHING IS TYPED, by choice rather than by necessity. Three resets
        # with a poll after each is already the long pole here, and the claim is
        # about what survives a reset -- which the [mem] boot line carries in
        # full. That is why rec_base() was joined there by boot= and state=:
        # those two fields are the whole answer, and reading them costs no
        # shell. (Typing is possible on this path -- see the command rows at the
        # end of this section -- it just buys nothing here.)
        #
        # ITS OWN QEMU, and the reason is `-no-reboot`. The kernel capture above
        # sets it so a triple fault cannot spin, and with it set QEMU turns a
        # QMP system_reset into a SHUTDOWN -- the machine exits instead of
        # resetting and there is no second boot to read. The two cannot share a
        # process; everything else is shared, including the BOOTX64.EFI just
        # built and the ESP it sits on.
        #
        # THREE BOOTS, NOT TWO, exactly as the multiboot capture argues: two
        # cannot tell an increment from a constant, and a warm branch storing a
        # literal 2 would satisfy "cold then warm at 2" perfectly.
        UWOUT="$DIR/uefi_warm_out.txt"
        rm -f "$UWOUT"
        timeout 180 qemu-system-x86_64 -M q35 -m 8192 -display none \
            -serial "file:$UWOUT" \
            -qmp "unix:$KESP/warm.sock,server,nowait" \
            -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE" \
            -drive "if=pflash,format=raw,unit=1,file=$KESP/vars.fd" \
            -drive "format=raw,file=fat:rw:$KESP" >/dev/null 2>&1 &
        UWQ=$!
        uw_boots() { local n; n="$(grep -ac '\[mem\] ram=' "$UWOUT" 2>/dev/null)"; echo "${n:-0}"; }
        uw_wait() { local _i; for _i in $(seq 1 600); do [ "$(uw_boots)" -ge "$1" ] && return 0; sleep 0.25; done; return 1; }
        uw_reset() {
            python3 - "$KESP/warm.sock" <<'UQMPEOF' >/dev/null 2>&1 || true
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
def rd(): time.sleep(0.4); return s.recv(65536)
rd(); s.send(b'{"execute":"qmp_capabilities"}\n'); rd()
s.send(b'{"execute":"system_reset"}\n'); rd(); s.close()
UQMPEOF
        }
        uw_wait 1; sleep 1; uw_reset
        uw_wait 2; sleep 1; uw_reset
        uw_wait 3; sleep 1
        kill "$UWQ" 2>/dev/null; wait "$UWQ" 2>/dev/null
        UWTXT="$(tr -d '\r' < "$UWOUT" 2>/dev/null | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
        UWN="$(printf '%s' "$UWTXT" | grep -ac '\[mem\] ram=')"
        UWSTATES="$(printf '%s\n' "$UWTXT" | sed -n 's/.*\[mem\] ram=.* state=\([A-Za-z]*\).*/\1/p' | tr '\n' ' ')"
        UWNUMS="$(printf '%s\n' "$UWTXT" | sed -n 's/.*\[mem\] ram=.* boot=\([0-9]*\) .*/\1/p' | tr '\n' ' ')"
        UWBASES="$(printf '%s\n' "$UWTXT" | grep -ao 'rec=0x[0-9a-f]*' | sort -u | tr '\n' ' ')"
        # FIRST, because both rows below are ordered-prefix comparisons and a
        # capture that only ever booted once would make 'cold' and '1' correct.
        if [ "${UWN:-0}" -eq 3 ]; then
            PASS=$((PASS+1)); echo "  PASS: three UEFI boots of one machine reported the record"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: UEFI warm capture has ${UWN:-0} boot lines, want 3 ($UWSTATES)"
            printf '%s' "$UWTXT" | grep -a '\[mem\] ram=' | sed 's/^/        /' | head -4
        fi
        # THE MEASUREMENT. A firmware that scrubs RAM gives 'cold cold cold '
        # here, and that answer would not be a bug in this row -- it would mean
        # the crash record has no cross-boot guarantee under UEFI at all.
        if [ "$UWSTATES" = "cold warm warm " ]; then
            PASS=$((PASS+1)); echo "  PASS: the record survives a warm reset under OVMF (cold, then warm twice)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: UEFI warm states were '$UWSTATES', want 'cold warm warm ' -- if this reads 'cold cold cold', the firmware scrubbed RAM and the design's cross-boot guarantee does not hold on the default boot path"
        fi
        # THE COUNTER, separately: a warm branch that sets the state correctly
        # and stores a constant leaves the row above entirely green.
        if [ "$UWNUMS" = "1 2 3 " ]; then
            PASS=$((PASS+1)); echo "  PASS: the UEFI boot sequence increments 1 -> 2 -> 3 across resets"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: UEFI boot sequence read '$UWNUMS', want '1 2 3 '"
        fi
        # AND THE ADDRESS HELD STILL. This is the part no multiboot row can
        # test: there the base is a kernel constant, here it is derived from the
        # firmware's memory map on every boot. Surviving RAM is worthless if the
        # region moves -- the next boot would carve a fresh one somewhere else,
        # find it blank, and report a perfectly healthy cold boot over an intact
        # record it can no longer see. `sort -u` collapses the three boots'
        # bases, so anything but one distinct non-zero value fails.
        if [ "$UWBASES" != "rec=0x00000000 " ] && [ "$(printf '%s' "$UWBASES" | wc -w)" -eq 1 ]; then
            PASS=$((PASS+1)); echo "  PASS: the firmware-derived record base is the same on every boot ($UWBASES)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: UEFI record base moved or is absent across resets: '$UWBASES'"
        fi

        # --- a command actually RUNS on this firmware -----------------------
        #
        # EVERY UEFI ROW ABOVE OBSERVES BOOT-TIME OUTPUT AND NOTHING ELSE, on a
        # belief this section repeats four times: "OVMF's boot manager consumes
        # serial input during BDS, so no command ever reaches this shell." That
        # is true of input handed to the pipe at startup, which is what a
        # `printf | qemu` does -- all of it arrives while BDS is still reading.
        # It is NOT a property of the path. Input written AFTER the prompt
        # appears reaches the shell exactly as it does under SeaBIOS, and the
        # four comments have been narrowed to what was actually measured.
        #
        # THIS MATTERS BECAUSE UEFI IS THE DEFAULT AND THE DIRECTION, and until
        # now the gate could not tell a UEFI machine that boots from one that
        # works. The bundle-window bug is the case in point: it made `run
        # /bin/krc` fail on the legacy path and nothing here would have caught
        # the same class of failure on this one.
        #
        # A FIFO PAIR RATHER THAN A PIPE, so the writer can wait. `-serial
        # pipe:BASE` gives QEMU BASE.in to read and BASE.out to write; the
        # writer polls BASE.out for the prompt and only then sends. No fixed
        # sleep: a `sleep 30` would be a guess about OVMF's BDS on this machine
        # and would rot on a slower one.
        #
        # THE FIFOS LIVE OUTSIDE THE ESP. Put inside it they are handed to
        # QEMU's `fat:rw:` driver as directory entries, which has no business
        # seeing them even though it tolerated it when tried.
        #
        # krc, NOT kr, and against the cost argument the boot above makes. A
        # 15 KB payload cannot show this class of failure at all -- the bug
        # needed 1.2 MB to reach the buffers it corrupted -- so the small
        # program is the wrong instrument here however cheap it is. Building it
        # costs 0.53 s, measured.
        USESP="$DIR/uefi_sesp"; rm -rf "$USESP"; mkdir -p "$USESP/EFI/BOOT"
        USPROG=0; USERR=""
        if [ -f "$KRT/build/krc.kr" ] \
           && cp "$KESP/EFI/BOOT/BOOTX64.EFI" "$USESP/EFI/BOOT/BOOTX64.EFI" \
           && cp "${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}" "$USESP/vars.fd"; then
            # 2 = present but did not compile: a FAIL (see ESP_PROG above).
            cat "$KRT/build/krc.kr" "$DIR/tools/krc_shim.kr" > "$DIR/uefi_krc_arx.kr"
            if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$DIR/uefi_krc_arx.kr" \
                      -o "$USESP/EFI/BOOT/krc.arx" >"$DIR/uefi_krc_arx.err" 2>&1; then USPROG=1
            else USPROG=2; USERR="$(grep -m1 ': error:' "$DIR/uefi_krc_arx.err" || grep -m1 -v '^[[:space:]]*$' "$DIR/uefi_krc_arx.err")"; fi
            rm -f "$DIR/uefi_krc_arx.kr" "$DIR/uefi_krc_arx.err"
        fi
        if [ "$USPROG" -eq 2 ]; then
            FAIL=$((FAIL+1)); echo "  FAIL: UEFI command rows: the pinned krc did not compile: ${USERR:-no output}"
        elif [ "$USPROG" -eq 0 ]; then
            echo "  SKIP: UEFI command rows (no pinned KernRift source to build krc)"
        else
            # THE HOST'S OWN VALUE, not a constant: krc.arx is rebuilt here and
            # its checksum changes with every KernRift bump. A pinned number
            # would have to be re-measured on each one, and the version that
            # was not would be a row asserting the payload matches last month.
            USEXP="$(python3 - "$USESP/EFI/BOOT/krc.arx" <<'UFEOF'
import sys
h = 0xCBF29CE484222325
for b in open(sys.argv[1], 'rb').read():
    h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
print(f"{h:016x}")
UFEOF
)"
            USOUT="$DIR/uefi_shell_out.txt"; USP="$DIR/uefi_shell_ser"
            rm -f "$USOUT" "$USP.in" "$USP.out"
            mkfifo "$USP.in" "$USP.out"
            # -vga none DELIBERATELY, and it is what makes this readable at all:
            # with a display device OVMF publishes GOP, wm_init claims it, and
            # the console moves to the desktop's terminal window where serial
            # can neither read nor write. run.sh's `serial` mode passes it for
            # the same reason. The boot above keeps its display and asserts the
            # desktop; this one is the other half of the same firmware.
            timeout 240 qemu-system-x86_64 -M q35 -m 4096 -display none -vga none \
                -no-reboot -net none -serial "pipe:$USP" \
                -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE" \
                -drive "if=pflash,format=raw,unit=1,file=$USESP/vars.fd" \
                -drive "format=raw,file=fat:rw:$USESP" >/dev/null 2>&1 &
            USQ=$!
            cat "$USP.out" > "$USOUT" 2>/dev/null &
            USC=$!
            ( for _ in $(seq 1 240); do
                  grep -aq 'apex >' "$USOUT" 2>/dev/null && break; sleep 0.5
              done
              printf 'echo USMARK\nsum /bin/krc\nrun /bin/krc --version\necho USDONE\npoweroff\n' \
                  > "$USP.in" ) &
            USW=$!
            for _ in $(seq 1 240); do
                grep -aq 'USDONE' "$USOUT" 2>/dev/null && break; sleep 0.5
            done
            sleep 1
            kill "$USQ" "$USC" "$USW" 2>/dev/null; wait "$USQ" "$USC" "$USW" 2>/dev/null
            USTXT="$(tr -d '\r' < "$USOUT" 2>/dev/null | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
            rm -f "$USP.in" "$USP.out"
            # THE CONTROL, and it needs the anchors. Every typed line is echoed
            # back beside the prompt, so a bare grep for the marker matches the
            # ECHO of input that was never executed -- which is precisely the
            # failure this row exists to separate from a corrupt payload. A line
            # that is exactly the marker, with no prompt in front of it, can
            # only be the command's output.
            if printf '%s\n' "$USTXT" | grep -aq '^USMARK$'; then
                PASS=$((PASS+1)); echo "  PASS: the UEFI shell executes a typed command"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: the UEFI shell executes a typed command"
                printf '%s\n' "$USTXT" | tail -4 | sed 's/^/        /'
            fi
            USGOT="$(printf '%s\n' "$USTXT" | awk '$1 == "sum:" && $NF == "/bin/krc" { print $2; exit }')"
            if [ "$USGOT" = "$USEXP" ]; then
                PASS=$((PASS+1)); echo "  PASS: a 1.2 MB program arrives from the ESP byte-for-byte"
            else
                FAIL=$((FAIL+1))
                echo "  FAIL: a 1.2 MB program arrives from the ESP byte-for-byte (guest '${USGOT:-<no sum line>}', host '$USEXP')"
            fi
            # AND IT RUNS, which the sum alone does not establish: the loader
            # checksums the container itself, so a payload that is intact in
            # ArFS still has to survive being read back, verified and entered.
            # This is the row that would have gone red for the bundle bug on the
            # legacy path, and the only one here that exercises ring 3.
            if printf '%s\n' "$USTXT" | grep -aq 'KernRift self-hosted compiler'; then
                PASS=$((PASS+1)); echo "  PASS: that program loads and runs under UEFI"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: that program loads and runs under UEFI"
                printf '%s\n' "$USTXT" | grep -aA1 'run /bin/krc' | sed 's/^/        /' | head -4
            fi
            # NON-VACUITY, three mutations, all measured on these exact rows.
            #
            # 1. Flip one byte of the staged krc.arx AFTER USEXP is taken: the
            #    sum row reads db2f831a32076a44 against the host's, the run row
            #    reads `run: container checksum mismatch (E155)` -- the exact
            #    line that started this hunt -- and the control stays green.
            #    That is what makes the pair a payload finding, not an input one.
            # 2. Flip the same byte BEFORE USEXP: the sum row stays GREEN, and
            #    correctly so -- the host then holds the corrupted bytes too and
            #    the file did arrive intact. Worth writing down because it was
            #    the first mutation tried and it looked like a vacuous row. The
            #    sum row can only be reddened by host and guest disagreeing,
            #    which is precisely the claim it makes.
            # 3. Send the input at startup instead of after the prompt, which is
            #    what a plain `printf | qemu` does: ALL THREE go red. That is the
            #    measurement behind the header comment -- BDS eats input that is
            #    already waiting, and nothing more than that was ever true.
        fi
        rm -rf "$USESP"

        # --- a UEFI-booted kernel kexecs into a MULTIBOOT one ------------------
        #
        # THE REFUSAL USED TO ASK THE WRONG QUESTION -- how THIS machine booted,
        # when what constrains the jump is what the TARGET image is. Those are
        # independent, and this row is the half that was separated out.
        #
        # IT WAS RECORDED AS BROKEN AND WAS NOT RE-RUN. A 2026-09-07 measurement
        # had it triple-faulting with a null GDTR, and the two fixes that
        # followed -- the trampoline switching to its OWN stack before the copy,
        # and clearing CR4.PCIDE before CR0.PG -- landed without anyone taking
        # the measurement again. It has worked ever since and nothing said so.
        # That is exactly the gap a row closes: a capability nobody is testing
        # is a capability nobody will notice losing.
        #
        # WHAT MAKES THE EVIDENCE MORE THAN "IT PRINTED A BANNER". The incoming
        # kernel is built from the SAME kernel.kr, so the banner alone cannot
        # tell the two apart. Three things can:
        #
        #   rec=0x02000000   the multiboot build's record address. The UEFI one
        #                    is 0x100000000, printed on the line above it in the
        #                    same capture, so the pair is a before and an after
        #   hlog carried     the new kernel reads entries the OLD one wrote,
        #                    which no fresh boot of anything could produce
        #   one BdsDxe       -no-reboot is set and firmware starts the disk's
        #                    boot option exactly once, so a second banner
        #                    cannot be a reset
        #
        # THE START LINE IS MATCHED BY WHAT IT BOOTS, NOT BY ITS NUMBER
        # (UEFI_BDS_DISK). Until 2026-11-12 these rows pinned 'BdsDxe: starting
        # Boot0001', and on OVMF 2024.02 Boot0001 WAS the disk: its NVRAM after
        # this boot reads 0000 UiApp, 0001 "UEFI QEMU HARDDISK QM00001 ", 0002
        # the shell. OVMF 2025.11 puts a BootManagerMenuApp at 0000 and UiApp
        # (now "EFI Firmware Setup") at 0001, so the same disk is Boot0002 and
        # nothing prints Boot0001 at all. Both measured 2026-11-12 -- serial and
        # `strings -el vars.fd` -- the old firmware from its .deb, unpacked in
        # /tmp and never installed. The option number is the
        # firmware's enumeration order; the description is what was booted.
        # Exactly the same event is matched: firmware's start line for THE
        # DISK, once. Anchored on the description's QEMU device name, so the
        # BootManagerMenu, the setup app or the shell starting cannot satisfy
        # it, and a firmware that never starts the disk still cannot.
        KXESP="$DIR/uefi_kxesp"; rm -rf "$KXESP"; mkdir -p "$KXESP/EFI/BOOT"
        KXOK=0
        if cp "$KESP/EFI/BOOT/BOOTX64.EFI" "$KXESP/EFI/BOOT/BOOTX64.EFI" \
           && cp "${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}" "$KXESP/vars.fd" \
           && cp "$IMG" "$KXESP/EFI/BOOT/kernel.img"; then KXOK=1; fi
        if [ "$KXOK" -eq 0 ]; then
            echo "  SKIP: UEFI -> multiboot kexec (could not stage the ESP)"
        else
            KXOUT="$DIR/uefi_kexec_out.txt"; KXP="$DIR/uefi_kexec_ser"
            rm -f "$KXOUT" "$KXP.in" "$KXP.out"
            mkfifo "$KXP.in" "$KXP.out"
            timeout 240 qemu-system-x86_64 -M q35 -m 4096 -display none -vga none \
                -no-reboot -net none -serial "pipe:$KXP" \
                -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE" \
                -drive "if=pflash,format=raw,unit=1,file=$KXESP/vars.fd" \
                -drive "format=raw,file=fat:rw:$KXESP" >/dev/null 2>&1 &
            KXQ=$!
            cat "$KXP.out" > "$KXOUT" 2>/dev/null &
            KXC=$!
            # THE PROMPT IS COLOURED, so the poll cannot grep for 'apex >' --
            # there is an ESC[0m between the word and the angle bracket and the
            # match never lands. `for commands` is the line above it, plain
            # text, and printed once per banner. Cost me a run to find.
            ( for _ in $(seq 1 400); do
                  grep -aq 'for commands' "$KXOUT" 2>/dev/null && break; sleep 0.5
              done
              printf 'kexec /bin/kernel.img go\n' > "$KXP.in" ) &
            KXW=$!
            for _ in $(seq 1 240); do
                grep -aq 'rec=0x02000000' "$KXOUT" 2>/dev/null && break; sleep 0.5
            done
            sleep 1
            kill "$KXQ" "$KXC" "$KXW" 2>/dev/null; wait "$KXQ" "$KXC" "$KXW" 2>/dev/null
            KXTXT="$(tr -d '\r' < "$KXOUT" 2>/dev/null | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
            rm -f "$KXP.in" "$KXP.out"
            kxcheck() {
                if printf '%s\n' "$KXTXT" | grep -aqF "$2"; then
                    PASS=$((PASS+1)); echo "  PASS: $1"
                else
                    FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"
                    printf '%s\n' "$KXTXT" | tail -6 | sed 's/^/        /'
                fi
            }
            # THE CONTROL COMES FIRST: this machine really did boot via UEFI.
            # Without it every row below could be satisfied by a plain
            # multiboot boot that never involved firmware at all.
            if printf '%s\n' "$KXTXT" | grep -aqE "$UEFI_BDS_DISK"; then
                PASS=$((PASS+1)); echo "  PASS: the host booted through UEFI firmware"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: the host booted through UEFI firmware  (missing: /$UEFI_BDS_DISK/)"
                printf '%s\n' "$KXTXT" | tail -6 | sed 's/^/        /'
            fi
            kxcheck "and its own mem line says so"          "rec=0x100000000"
            kxcheck "kexec reads the multiboot header off the ESP image" \
                    "load 0x00400000, entry 0x00400020"
            kxcheck "and says the console will not come back"  "kexec: jumping."
            # THE AFTER. A different record address in the same capture as the
            # before: this is the multiboot build running.
            kxcheck "the multiboot kernel comes up on the other side" "rec=0x02000000"
            # CONTINUITY, which no fresh boot can fake: the entries were written
            # by the kernel that is now gone.
            if printf '%s\n' "$KXTXT" | grep -aqE '\[hlog\] [0-9]+ entries carried over'; then
                PASS=$((PASS+1)); echo "  PASS: the new kernel reads the old one's hlog"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: the new kernel reads the old one's hlog"
            fi
            # NOT A REBOOT. -no-reboot is set, so a reset would end the VM
            # rather than start over -- but firmware's own start line is the
            # direct evidence, and it must appear EXACTLY ONCE beside two
            # banners.
            KXBDS="$(printf '%s\n' "$KXTXT" | grep -acE "$UEFI_BDS_DISK" || true)"
            KXBAN="$(printf '%s\n' "$KXTXT" | grep -ac 'Welcome to ApexRift' || true)"
            if [ "$KXBDS" = "1" ] && [ "$KXBAN" = "2" ]; then
                PASS=$((PASS+1)); echo "  PASS: two kernels ran, and firmware started only one of them"
            else
                FAIL=$((FAIL+1))
                echo "  FAIL: two kernels ran, and firmware started only one of them (BdsDxe $KXBDS, banners $KXBAN)"
            fi
            # NON-VACUITY, two mutations, both measured on these exact rows.
            #
            # 1. Far-return target off by one -- `push $0x1600045` instead of
            #    $0x1600044, so compat32 is entered one byte in and decodes as
            #    something else. THREE rows go red (the multiboot kernel, the
            #    hlog, the two-kernel count) and all FOUR controls stay green,
            #    which is the split that makes them controls: the host still
            #    booted via UEFI, still read the header, still said it was
            #    jumping. The rows fail on the jump and on nothing else.
            # 2. The trampoline's own-stack load replaced by nops. ALL SEVEN
            #    STAY GREEN -- which is why x86_kexec.kr no longer claims that
            #    line is what a UEFI reset was. Worth writing down because it
            #    was the first mutation tried, expected to be the decisive one,
            #    and it refuted a comment instead of confirming it.
            rm -f "$KXOUT"
        fi
        rm -rf "$KXESP"

        # --- a UEFI-booted kernel kexecs into a PE, twice ----------------------
        #
        # THE HALF THAT NEEDED BUILDING. A multiboot target loses the GOP
        # framebuffer on the way in, because the incoming kernel looks for VGA
        # or ramfb and this machine has neither. A PE target is the same shape
        # as the kernel running it and keeps everything -- and on real UEFI
        # hardware it is the only kind of image there is.
        #
        # WHAT WAS BLOCKING IT WAS NEVER THE JUMP. `--emit=uefi` enters at the
        # UEFI entry, which calls GetMemoryMap, reads the ESP and then
        # ExitBootServices -- and after a kexec there is no firmware left,
        # because the kernel handing over already exited boot services. The
        # answer is core/handoff.kr's boot record: the outgoing kernel publishes
        # what firmware told IT, and the incoming one adopts it.
        #
        # IT RUNS THE SWAP TWICE, AND THAT IS THE ROW THAT COST A REDESIGN. The
        # first version placed the image directly at 0x400000 and jumped, which
        # works exactly once: after one swap the kernel IS at 0x400000, so the
        # placement wipes the code doing the placing. Measured -- the second
        # `kexec` parsed its headers, printed them, and killed the machine
        # mid-copy. The image is now built on the heap and a 50-byte stub at
        # 22 MiB does the copy, which is the same division of labour the
        # multiboot trampoline uses and for the same reason. A single-swap row
        # would still be green with that bug in place.
        PXESP="$DIR/uefi_pxesp"; rm -rf "$PXESP"; mkdir -p "$PXESP/EFI/BOOT"
        PXOK=0
        if cp "$KESP/EFI/BOOT/BOOTX64.EFI" "$PXESP/EFI/BOOT/BOOTX64.EFI" \
           && cp "$KESP/EFI/BOOT/BOOTX64.EFI" "$PXESP/EFI/BOOT/kernel.efi" \
           && cp "${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}" "$PXESP/vars.fd"; then PXOK=1; fi
        if [ "$PXOK" -eq 0 ]; then
            echo "  SKIP: UEFI -> PE kexec (could not stage the ESP)"
        else
            PXOUT="$DIR/uefi_pe_out.txt"; PXP="$DIR/uefi_pe_ser"
            rm -f "$PXOUT" "$PXP.in" "$PXP.out"
            mkfifo "$PXP.in" "$PXP.out"
            timeout 300 qemu-system-x86_64 -M q35 -m 4096 -display none -vga none \
                -no-reboot -net none -serial "pipe:$PXP" \
                -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE" \
                -drive "if=pflash,format=raw,unit=1,file=$PXESP/vars.fd" \
                -drive "format=raw,file=fat:rw:$PXESP" >/dev/null 2>&1 &
            PXQ=$!
            cat "$PXP.out" > "$PXOUT" 2>/dev/null &
            PXC=$!
            # TYPED TWICE, THE SECOND TIME ONLY AFTER THE FIRST HAS LANDED. A
            # fixed sleep between them would be a guess about how long a 1.7 MB
            # copy and a boot take under TCG, and would rot on a slower machine.
            ( for _ in $(seq 1 400); do
                  grep -aq 'for commands' "$PXOUT" 2>/dev/null && break; sleep 0.5
              done
              printf 'kexec /bin/kernel.efi go\n' > "$PXP.in"
              for _ in $(seq 1 200); do
                  [ "$(grep -ac 'adopted a boot record' "$PXOUT" 2>/dev/null)" -ge 1 ] && break
                  sleep 0.5
              done
              sleep 2
              printf 'kexec /bin/kernel.efi go\n' > "$PXP.in" ) &
            PXW=$!
            for _ in $(seq 1 300); do
                grep -aq 'boot=3' "$PXOUT" 2>/dev/null && break; sleep 0.5
            done
            sleep 1
            kill "$PXQ" "$PXC" "$PXW" 2>/dev/null; wait "$PXQ" "$PXC" "$PXW" 2>/dev/null
            PXTXT="$(tr -d '\r' < "$PXOUT" 2>/dev/null | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
            rm -f "$PXP.in" "$PXP.out"
            pxcheck() {
                if printf '%s\n' "$PXTXT" | grep -aqF "$2"; then
                    PASS=$((PASS+1)); echo "  PASS: $1"
                else
                    FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"
                    printf '%s\n' "$PXTXT" | tail -6 | sed 's/^/        /'
                fi
            }
            pxcheck "the PE target's headers are parsed, not assumed" \
                    "kexec: PE64, 2 sections"
            # The entry is load_at (0x400000) + the PE's entry RVA, and the image
            # is placed at load_at, so the entry must land inside the loaded
            # window. Pinning the top nibbles of the printed address is fragile:
            # the entry RVA rides on the image size, so a few KB of new code walks
            # the address across a 0x100000 boundary (it did -- 0x4ff3d2 -> 0x500400)
            # with nothing wrong. Extract the address and assert it is inside
            # [0x400000, 0x600000): a ~1.7 MB image loaded at 0x400000 falls well
            # within, while 0, a firmware address, or garbage do not.
            PXENTRY="$(printf '%s\n' "$PXTXT" | grep -aoE 'kexec: entering the PE at 0x[0-9a-fA-F]+' | head -1 | grep -aoE '0x[0-9a-fA-F]+')"
            if [ -n "$PXENTRY" ] && [ "$((PXENTRY))" -ge "$((0x400000))" ] && [ "$((PXENTRY))" -lt "$((0x600000))" ]; then
                PASS=$((PASS+1)); echo "  PASS: and it is entered inside the window kexec loads into ($PXENTRY)"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: the PE entry address is not inside the load window (got '$PXENTRY')"
                printf '%s\n' "$PXTXT" | grep -a 'entering the PE' | sed 's/^/        /'
            fi
            # THE ADOPTION IS THE WHOLE MECHANISM. Without it the incoming
            # kernel's uefi_detect() fails on the zeroed system table it was
            # handed and it takes the MULTIBOOT path -- sizing RAM from CMOS and
            # hunting a ramfb that is not there.
            pxcheck "the incoming kernel adopts a boot record instead of calling firmware" \
                    "[handoff] adopted a boot record"
            # THREE KERNELS, ONE FIRMWARE START. boot= counts them and only the
            # kexec path can raise it without firmware running again.
            pxcheck "a second swap works from a kernel that is itself at the load address" \
                    "boot=3 state=warm"
            PXBDS="$(printf '%s\n' "$PXTXT" | grep -acE "$UEFI_BDS_DISK" || true)"
            PXAD="$(printf '%s\n' "$PXTXT" | grep -ac 'adopted a boot record' || true)"
            PXBAN="$(printf '%s\n' "$PXTXT" | grep -ac 'Welcome to ApexRift' || true)"
            if [ "$PXBDS" = "1" ] && [ "$PXAD" = "2" ] && [ "$PXBAN" = "3" ]; then
                PASS=$((PASS+1)); echo "  PASS: three kernels ran, two of them adopted, firmware started one"
            else
                FAIL=$((FAIL+1))
                echo "  FAIL: three kernels ran, two of them adopted, firmware started one (BdsDxe $PXBDS, adopted $PXAD, banners $PXBAN)"
            fi
            # THE /bin BUFFERS SURVIVE, which is a claim about the REGION and
            # the POINTERS together: they are firmware-allocated EfiLoaderData,
            # so the memory map reported them non-conventional and the region
            # carried in the same record already excludes them. Carrying either
            # one alone would leave the new heap free to allocate over them.
            # Counted and compared to EACH OTHER, not to a constant: how many
            # files this ESP carries is a property of the block above, and a
            # pinned number here would redden the day someone stages another.
            PXBIN="$(printf '%s\n' "$PXTXT" | grep -aoE '\[bin\] [0-9]+ file\(s\) from the ESP' | wc -l)"
            PXBINU="$(printf '%s\n' "$PXTXT" | grep -aoE '\[bin\] [0-9]+ file\(s\) from the ESP' | sort -u | wc -l)"
            if [ "$PXBIN" = "3" ] && [ "$PXBINU" = "1" ]; then
                PASS=$((PASS+1)); echo "  PASS: the ESP buffers survive both swaps"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: the ESP buffers survive both swaps ($PXBIN lines, $PXBINU distinct)"
                printf '%s\n' "$PXTXT" | grep -aoE '\[bin\] [0-9]+ file\(s\) from the ESP' | sed 's/^/        /'
            fi
            # MEMORY IS REPORTED IDENTICALLY ACROSS ALL THREE, which is the row
            # that caught the first real bug here: uefi_adopt did not carry
            # uefi_usable and the swapped-in kernel came up saying `ram=0MiB`.
            # Every boot line is compared to the FIRST one rather than to a
            # constant, so this does not have to be re-measured per machine.
            PXMEM="$(printf '%s\n' "$PXTXT" | grep -ao 'ram=[0-9]*MiB heap=[0-9]*MiB volume=[0-9]*MiB' | sort -u | wc -l)"
            if [ "$PXMEM" = "1" ]; then
                PASS=$((PASS+1)); echo "  PASS: all three kernels report the same memory"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: all three kernels report the same memory ($PXMEM distinct lines)"
                printf '%s\n' "$PXTXT" | grep -ao 'ram=[0-9]*MiB heap=[0-9]*MiB volume=[0-9]*MiB' | sed 's/^/        /'
            fi
            # THE TRAIL ACCUMULATES. A count rather than a constant: asserting
            # `12` would redden on any unrelated hlog_puts, which is noise, but
            # "carried over twice" is the claim the mechanism actually makes.
            PXHL="$(printf '%s\n' "$PXTXT" | grep -acE '\[hlog\] [0-9]+ entries carried over' || true)"
            if [ "$PXHL" = "2" ]; then
                PASS=$((PASS+1)); echo "  PASS: each swapped-in kernel reads the previous one's hlog"
            else
                FAIL=$((FAIL+1)); echo "  FAIL: each swapped-in kernel reads the previous one's hlog (saw $PXHL of 2)"
            fi
            # NON-VACUITY, three mutations, all measured on these exact rows.
            #
            # 1. uefi_adopt() made to return 0 -- the incoming PE never adopts.
            #    SIX of eight go red, and the failure is the one the design
            #    predicts: with a zeroed system table uefi_detect() declines,
            #    the kernel takes the MULTIBOOT path, sizes RAM from CMOS
            #    (`ram=2048MiB hi=2048MiB` against the firmware's 4045) and
            #    dies with `EXCEPTION 13 (#GP)`. The two rows that stay green
            #    are the parse rows, correctly: those describe the OUTGOING
            #    kernel, which this mutation does not touch.
            # 2. `uefi_usable` dropped from uefi_adopt. ONLY the memory row
            #    reddens, reading `ram=0MiB` on both swapped-in kernels. That
            #    was a REAL bug found this way before the row existed -- the
            #    biggest region is carried, total usable RAM is a different
            #    number, and nothing else in the boot notices the difference.
            # 3. The image placed directly at 0x400000 instead of staged and
            #    copied by the stub. The FIRST swap is unaffected and the
            #    SECOND kills the machine mid-copy, because by then the kernel
            #    doing the placing is itself at 0x400000. This is why the block
            #    swaps twice: with one swap every row here stays green.
            rm -f "$PXOUT"
        fi
        rm -rf "$PXESP"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: kernel --emit=uefi did not build"
    fi
    rm -rf "$KESP"
fi

echo "=== line editing and history recall ==="
# ASSERTED ON EFFECTS, NOT ON THE ECHO. The transcript of an edited line is full
# of backspaces and overwritten characters, so matching what appears on screen
# would be matching an artefact of the redraw. What each row checks is the
# command that actually RAN -- which is the thing a user cares about and the
# thing a broken editor gets wrong.
#
# The escape sequences below are what a real terminal sends: ESC[D left, ESC[H
# home, ESC[3~ delete. std/ps2.kr already reported arrows as PS2_KEY_* codes and
# read_line dropped them; the serial path is normalised into the same codes.
EDOUT="$(printf '\necho ac\033[Db\nXecho hi\033[H\033[3~\necho zz\033[D\033[D\b\necho h\033[H\033[Fi\necho one\n\033[A\npoweroff\n' \
    | timeout 120 qemu-system-x86_64 -m 1024 -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r\b' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
edcheck() {
    if printf '%s' "$EDOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; fi
}
# INSERT AT THE CURSOR, not append: `echo ac` + left + `b` must run `echo abc`.
# An editor that moves the cursor and then appends anyway prints "acb".
edcheck "left arrow inserts at the cursor, not at the end" "abc"
# HOME then DELETE removes the FIRST character, so `Xecho hi` runs `echo hi`.
edcheck "home plus delete removes the first character" "hi"
# Backspace mid-line takes the character BEFORE the cursor. Two lefts from the
# end of `echo zz` puts the cursor after the space, so backspace eats the space
# and the command becomes `echozz` -- an unknown command, which is the proof.
edcheck "backspace takes the character before the cursor, not the last one" \
    "apexsh: unknown command: echozz"
# END must actually reach the end: home then end then `i` on `echo h` runs
# `echo hi`. If end were ignored the `i` would land at column 0 and the command
# would be `iecho h`, which is unknown.
edcheck "end returns the cursor to the end of the line" "hi"
# THE RING EXISTED AND WAS UNREACHABLE. `history` could print it; nothing could
# get a line back out. Up-arrow then Enter re-runs it, so `one` appears twice.
edn="$(printf '%s' "$EDOUT" | grep -cxF "one")"
if [ "$edn" -eq 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: up-arrow recalls the previous line and it runs again"
else
    FAIL=$((FAIL+1)); echo "  FAIL: history recall -- 'one' ran $edn times, want 2"
fi

echo "=== the desktop terminal: arrows, history, scrolling, the wheel ==="
# THE ROWS ABOVE NEVER REACHED THE WINDOW. They pipe text into -serial stdio
# with -display none, which is the TEXT console's editor. The desktop's
# terminal had a second editor that knew append, backspace and Enter and dropped
# every other key -- and a grid whose scrollback buffers were sized for 88x32
# while wm_init sizes the grid to the window, so the first Page Up in a real
# desktop page-faulted. Both passed every row here.
#
# So this boots the desktop (ramfb, -vga none), types through QEMU's emulated
# PS/2 keyboard and mouse with tools/qmp-drive.py, and reads the window back
# with `termdump`, which prints the grid to serial: the desktop turns serial
# echo off, and a screendump can count pixels but not read a line.
DTQ=$(mktemp -d /tmp/ardt.XXXX)
# BOOT AND HELP ARE WAITED FOR, NOT SLEPT THROUGH. These were `sleep 14` and
# `sleep 3`. On a loaded CI runner boot can take longer than 14 s, and then
# every keystroke after it lands in a kernel that is not at a prompt yet --
# which is what happened on 2026-09-21: the same two rows that had PASSED in the
# previous run failed together, and BOTH read dump 1 while every later dump's
# rows passed. `wait` polls the serial stream with a 60 s deadline, so it costs
# nothing when the guest is quick and does not lie when it is slow.
cat > "$DTQ/steps" <<'DTEOF'
wait 1 apex >
type help\n
wait 1 commands:
type echo ac
key left
type b
key ret
type echo abcdef
key left left left
key ret
type echo xyz
key home right right right right right delete
key ret
key up
key ret
type termdump\n
wait 1 termdump end
serial echo pq\e[Dr\ntermdump\n
wait 2 termdump end
key pgup
type termdump\n
wait 3 termdump end
wheel wheel-up 2
type termdump\n
wait 4 termdump end
type scroll up\n
type termdump\n
wait 5 termdump end
type health\n
type termdump\n
wait 6 termdump end
quit
DTEOF
timeout 300 qemu-system-x86_64 -m 1024 -display none -vga none -device ramfb \
    -serial "unix:$DTQ/s.sock,server,nowait" -qmp "unix:$DTQ/q.sock,server,nowait" \
    -kernel "$IMG" >/dev/null 2>&1 &
DTPID=$!
python3 "$DIR/tools/qmp-drive.py" "$DTQ/q.sock" "$DTQ/s.sock" "$DTQ/steps" "$DTQ/serial.log" 2>"$DTQ/drive.err"
wait $DTPID 2>/dev/null
DTLOG="$(tr -d '\r' < "$DTQ/serial.log")"
# The Nth dump, from its header to its end marker.
dtdump() { printf '%s\n' "$DTLOG" | awk -v n="$1" '/^termdump view=/{k++} k==n{print} /^termdump end/{if(k==n)exit}'; }
# ONE-BASED AND OFF BY ONE ON PURPOSE. Dump 1 is a SYNCHRONISATION POINT, not
# an assertion: it is typed on the KEYBOARD, so the PS/2 device cannot deliver
# it before the edits queued ahead of it, and `wait 1 termdump end` does not
# return until the guest has executed it. Everything the rows read starts at
# dump 2.
DT1="$(dtdump 2)"; DT2="$(dtdump 3)"; DT3="$(dtdump 4)"; DT4="$(dtdump 5)"; DT5="$(dtdump 6)"
# A FAILURE HERE MUST CARRY ITS EVIDENCE, because this section is the one that
# fails on CI and passes locally. Two rows -- the up-arrow recall and the serial
# arrow -- went red on the runner on 2026-09-21 and 2026-09-22 while passing
# every local run, so the race cannot be reproduced on the machine where anyone
# would debug it, and a bare "(missing: 'X')" says nothing about WHY.
#
# What the shape of the failure already tells us: both rows read dump 1, and
# rows from dumps 2-5 pass. The step file drives the guest through TWO input
# paths -- PS/2 via QMP send-key for the edits, and the serial socket for the
# `termdump` that captures them -- and nothing orders them against each other.
# On a slow host the dump can be processed while keystrokes are still queued,
# so the screen it captures has not received the edits yet. That is consistent
# with some greps against the SAME dump matching and others not.
#
# APPLIED 2026-09-25, and the dump printed by the row above is what settled it.
# The runner's dump carried `echo abc`, `echo abcdef` and `echo yz` -- those
# three rows passed -- but `yz` appeared ONCE and `prq` not at all. That is the
# signature of the last two keystrokes (`key up`, `key ret`) still being queued
# when the serial write arrived: both channels feed ONE line editor, so the
# recall and the serial line interleaved into a command that was neither, and
# the `termdump` riding the same serial write then captured it. Nothing else
# explains those two failing TOGETHER while every earlier edit is present.
#
# So the first termdump is now typed on the KEYBOARD and waited for. The PS/2
# device delivers in order, so it cannot overtake the edits queued ahead of it,
# and `wait 1 termdump end` does not return until the guest has executed it.
# That is an ORDERING property, not a timing one -- it does not get worse on a
# slower machine. The dumps the rows read are renumbered 2-6.
#
# WHAT LOCAL REPRODUCTION DID AND DID NOT SHOW, because this matters for
# reading the next failure. Under CPU contention the race is real and
# load-dependent: 6 busy cores leave all eleven rows green, 14 redden them. But
# that regime is HARSHER than the runner's and is a different mechanism -- at
# 14 the `home/right/delete` row fails too, and that edit finishes before any
# serial byte is sent, so those keys are being mangled by send-key overlap
# rather than overtaken. The fix here does not address that, and is not meant
# to. If CI reddens again with `echo yz` among the failures, this is the wrong
# fix for it and the pacing is the thing to look at.
dtrow() {
    if printf '%s' "$2" | grep -qF -- "$3"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$3')"
        printf '%s\n' "$2" | sed 's/^/        dump: /' | head -20
    fi
}
if [ -z "$DT1" ]; then
    echo "  (driver: $(tr '\n' ' ' < "$DTQ/drive.err"))"
fi
# INSERT AT THE CURSOR, through the PS/2 keyboard: `echo ac`, Left, `b`.
dtrow "desktop: left arrow inserts at the cursor" "$DT1" "|apex > echo abc|"
# MOVING OVER TEXT DOES NOT ERASE IT. Three Lefts then Enter: the row on the
# screen must still read the whole command. With the backspace the editor used
# to move by, the window showed `echo abc` while `echo abcdef` ran.
dtrow "desktop: moving left leaves the text on screen" "$DT1" "|apex > echo abcdef|"
# Home, five Rights, Delete removes the `x` of `echo xyz`.
dtrow "desktop: home, right and delete edit mid-line" "$DT1" "|apex > echo yz|"
# Up then Enter runs it again: `yz` printed twice.
dtn=$(printf '%s\n' "$DT1" | grep -cxF "|yz|")
if [ "$dtn" -eq 2 ]; then PASS=$((PASS+1)); echo "  PASS: desktop: up-arrow recalls the last line"
else FAIL=$((FAIL+1)); echo "  FAIL: desktop: up-arrow recall -- 'yz' printed $dtn times, want 2"; fi
# A SERIAL ARROW IN THE DESKTOP IS AN ARROW. The desktop fed serial bytes to
# its editor raw, so ESC [ D typed "[D"; pq, Left, r must run `echo prq`.
dtrow "desktop: an arrow key over serial moves the cursor" "$DT1" "|apex > echo prq|"
# PAGE UP MOVED THE VIEW, and the key that typed `termdump` brought it back and
# recorded from where. Half a screen, clamped to what has scrolled off.
dtpg=$(printf '%s\n' "$DT2" | sed -n 's/.*returned-from=\([0-9]*\).*/\1/p' | head -1)
if [ -n "$dtpg" ] && [ "$dtpg" -gt 0 ]; then PASS=$((PASS+1)); echo "  PASS: desktop: page up scrolls back ($dtpg lines) and a key returns"
else FAIL=$((FAIL+1)); echo "  FAIL: desktop: page up did not move the view (returned-from '$dtpg')"; fi
# THE WHEEL: two notches up, three lines a notch. IntelliMouse 4-byte packets;
# a mouse read as 3-byte would misframe and move nothing, or move the pointer.
dtrow "desktop: the mouse wheel scrolls three lines a notch" "$DT3" "returned-from=6 "
# OUTPUT WHILE SCROLLED BACK GOES TO THE LIVE PAGE. `scroll up` prints a report
# after scrolling; it used to be written into the page from the past and lost
# when the view returned.
dtrow "desktop: output printed while scrolled back is kept" "$DT4" "|lines scrolled back 16|"
# AND THE VIEW STAYS PUT UNDER IT: 16 back, then three report lines scroll the
# live page, so the same page is now 19 back.
dtrow "desktop: a scrolled view stays anchored while output scrolls" "$DT4" "returned-from=19 "
# THE DESKTOP'S IDLE PASS ARMS AND POLLS THE HEALTH TABLE, and this row is the
# only thing in the tree that can say so. wm_run() carries its own copy of the
# two lines read_line has -- hl_arm_once() and hl_poll() -- because a machine
# that came up on the desktop never enters text_repl and would otherwise have no
# anchor at all. Deleting EITHER line leaves hltest, every x86 health row and
# the whole rest of the suite green: hltest drives the module directly, and the
# serial sessions above reach the text shell, not this one.
#
# The verdict is UNKNOWN, not GOOD, and that is the honest answer here: x86_64
# registers no checks, and a table that judged nothing cannot report a healthy
# machine. What the row measures is that a verdict was reached AT ALL -- with no
# arm, or with no poll, `health` prints "verdict none yet" and this goes red.
#
# It costs nothing: the session, the boot, the PS/2 driver and termdump all
# already exist five lines above. A key press also returns the view from the
# scrolled-back page DT4 left it on, so the dump is the live page.
dtrow "desktop: the idle pass arms and polls the health table" "$DT5" "health: verdict UNKNOWN"
if printf '%s' "$DTLOG" | grep -q "EXCEPTION"; then
    FAIL=$((FAIL+1)); echo "  FAIL: desktop: the kernel took an exception: $(printf '%s' "$DTLOG" | grep EXCEPTION | head -1)"
else
    PASS=$((PASS+1)); echo "  PASS: desktop: no exception across the session"
fi
rm -rf "$DTQ"

echo "=== shell output redirection ==="
# THE BUG THIS EXISTS FOR: `get kernrift.org / > out.html` parsed `> out.html`
# into the HTTP path and asked the server for it. A redirect belongs to the line,
# not to an argument, so it is stripped before the command is split off.
#
# The redirect is captured at putc, which is the one place every byte funnels
# through -- puts, print, put_hex, esc, and the `write` builtin a ring-3 program
# reaches through int 0x80. Catching it any higher would work for some commands
# and not others.
RDOUT="$(printf '\nhelp > h.txt\nls\ncat h.txt\necho tail >> h.txt\ncat h.txt\n> nocmd.txt\nhelp >\nnosuchcmd > e.txt\ncat e.txt\nhelp > nodir/x.txt\nls\npoweroff\n' \
    | timeout 120 qemu-system-x86_64 -m 1024 -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
rcheck() {  # <description> <exact line>
    if printf '%s' "$RDOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; fi
}
rabsent() { # <description> <pattern that must NOT appear>
    if printf '%s' "$RDOUT" | grep -qF "$2"; then FAIL=$((FAIL+1)); echo "  FAIL: $1  (unexpected: '$2')"
    else PASS=$((PASS+1)); echo "  PASS: $1"; fi
}
# The byte count is named, not just "it wrote something": a redirect that
# captured a prefix would still produce a file and still print a summary.
#
# THE NUMBER IS READ BACK, NOT PINNED, and that is a correction. It used to be
# the literal 934, which is the length of `help` -- so adding a line to the help
# text broke three rows that have nothing to do with help. The property being
# tested is that the SUMMARY, the FILE and the APPENDED total agree with each
# other; none of it depends on how long the command's output happens to be. The
# floor keeps the row honest: a capture that collapsed to nothing would satisfy
# "they all agree" perfectly.
RDN="$(printf '%s' "$RDOUT" | sed -n 's/.*\[\([0-9][0-9]*\) bytes -> h\.txt\].*/\1/p' | head -1)"
if [ -n "$RDN" ] && [ "$RDN" -gt 500 ]; then
    PASS=$((PASS+1)); echo "  PASS: a redirected command reports the byte count and the target ($RDN)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no plausible '[N bytes -> h.txt]' summary (got '${RDN:-none}')"
    RDN=0
fi
rcheck "and the file on disk is that many bytes" "$RDN	h.txt"
# Content, not just size -- proving the capture is the command's real output and
# not, say, the echoed command line.
# CORROBORATING, NOT INDEPENDENTLY FALSIFIABLE, and that is measured: with
# capture disabled `help` prints to the console instead, so this text still
# appears in the transcript and the row stays green. It earns its place next to
# the 934-byte row -- together they say the file is that many bytes AND holds
# this text -- but on its own it proves nothing. Recorded so nobody reads it as
# a guard it is not.
rcheck "the captured bytes are the command's own output" "ApexShell builtins:"
# THE SUM IS THE PROOF, not the count on its own: N + 5 can only happen if the
# second write started where the first ended. A byte count alone would read
# identically for an append and for a truncate-then-write.
rcheck ">> reports only the appended bytes" "[5 bytes -> h.txt]"
rcheck "and the file grew to the sum, so it appended rather than truncated" "$((RDN + 5))	h.txt"
# Errors land in the file because this shell has no second output stream, and
# the console summary is what keeps that visible rather than silent.
rcheck "a failing command's message is captured, not printed" "[44 bytes -> e.txt]"
rcheck "and the file holds it" "apexsh: unknown command: nosuchcmd"
# COUNTED, NOT MERELY ABSENT. The message has to appear exactly once -- in the
# `cat` of the file -- and a plain absence check cannot say that, because the
# text legitimately appears there. The first version of this check embedded a
# newline in a grep -F pattern, which greps as two independent patterns and
# matched the `cat` output, failing on correct behaviour.
rdn="$(printf '%s' "$RDOUT" | grep -cF "apexsh: unknown command: nosuchcmd")"
if [ "$rdn" -eq 1 ]; then
    PASS=$((PASS+1)); echo "  PASS: the error text reaches the file and not also the console"
else
    FAIL=$((FAIL+1)); echo "  FAIL: 'unknown command' appears $rdn times, want exactly 1 (the cat)"
fi
# Malformed redirects run nothing and create nothing. The second half matters:
# a shell that creates the target before deciding the line is bad leaves an
# empty file behind for every typo.
rcheck "a redirect with no command is refused" "usage: <command> > <file>"
# ANCHORED TO AN ls ENTRY, not to the name anywhere in the transcript: the typed
# command line is echoed back, so `nocmd.txt` is always present as text. What
# must not exist is a directory entry -- `ls` prints "<size>TAB<name>".
if printf '%s' "$RDOUT" | grep -qE "^[0-9]+	nocmd\.txt"; then
    FAIL=$((FAIL+1)); echo "  FAIL: a refused redirect left an empty file behind"
else
    PASS=$((PASS+1)); echo "  PASS: a refused redirect creates no file"
fi
# THE TARGET IS OPENED BEFORE THE COMMAND RUNS. It used to be created at flush
# time, so an unwritable target ran the command, captured everything it said,
# and only then discovered it had nowhere to put it. Opening first is what `>`
# does everywhere else, and it is also what makes streaming possible -- a spill
# mid-command needs somewhere to spill to.
rcheck "an unwritable target is refused" "redirect: no such file (E60)"
# THE PROOF THAT THE COMMAND DID NOT RUN. `help` prints this banner, and the
# session captures it twice (the two `cat h.txt` calls) and runs `help` a third
# time into a refused target. Two occurrences means that third one never
# executed; three would mean it ran and printed to the console after the
# redirect was refused. Counted rather than absence-checked, because the banner
# legitimately appears -- I first wrote `want 1` and forgot the second cat.
rdh="$(printf '%s' "$RDOUT" | grep -cF "ApexShell builtins:")"
if [ "$rdh" -eq 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: a refused target stops the command running at all"
else
    FAIL=$((FAIL+1)); echo "  FAIL: 'ApexShell builtins:' appears $rdh times, want 2 (the two cats)"
fi

echo "=== usb cdc-acm descriptors ==="
# BYTE FOR BYTE AGAINST A REFERENCE DERIVED FROM THE SPECIFICATIONS, not against
# a transcription of core/usb_desc.kr. tools/gen_usbtest.py builds the same
# tables from USB 2.0 chapter 9.6 and CDC 1.1 section 5.2.3 using explicit
# little-endian struct formats, so the two can only agree by being right -- or by
# both being copied from the same wrong source, which is why the reference cites
# its sections and does not read this tree. It also refuses to emit anything
# unless the high-speed and full-speed configurations differ in exactly the
# three fields they are allowed to differ in.
#
# THIS IS THE HALF OF A USB DEVICE THAT CAN BE FINISHED WITHOUT HARDWARE. A
# descriptor error is invisible until a host declines to enumerate, and on a
# machine with no console that is indistinguishable from a controller problem --
# so getting these bytes right here is what makes a later failure on the handset
# attributable to the silicon.
if python3 "$DIR/tools/gen_usbtest.py" --ref > "$DIR/build-net/usb_ref.txt" 2>/dev/null; then
    UOUT="$(printf '\nusbtest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    ubad=""
    # `read -r _ uname uval` discards the `usb` prefix the reference carries, and
    # the grep puts the COLON back. Leaving it out was the first version of this
    # loop: every row then failed to match, which a mutation control caught --
    # a comparison that can only fail is as useless as one that can only pass.
    while read -r _ uname uval; do
        printf '%s' "$UOUT" | grep -qxF "usb ${uname%:}: $uval" || ubad="$ubad ${uname%:}"
    done < "$DIR/build-net/usb_ref.txt"
    # Compared as WHOLE LINES, so one wrong byte anywhere in any descriptor fails
    # its row. There is no field this check does not cover, which is the reason
    # for dumping tables rather than asserting on the fields somebody remembered.
    rowset_check "usb descriptor" "usb" "$DIR/build-net/usb_ref.txt" "$UOUT"
    un="$(wc -l < "$DIR/build-net/usb_ref.txt")"
    if [ -z "$ubad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $un descriptor blobs match the specification reference"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: descriptor blobs differ:$ubad"
    fi
    # wTotalLength is what a host uses to walk the whole block and it is computed
    # rather than written down, so it gets a row that names the number: "the blob
    # matched" would also hold for two implementations agreeing on one wrong length.
    if printf '%s' "$UOUT" | grep -q "^usb config: 0902430002"; then
        PASS=$((PASS+1)); echo "  PASS: wTotalLength is 0x43 (67) and bNumInterfaces is 2"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the configuration header is not 09 02 43 00 02"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: the USB descriptor reference is unavailable"
fi

echo "=== usb chapter 9: a real enumeration, replayed ==="
# EVERY REQUEST A LINUX HOST SENDS, IN THE ORDER IT SENDS THEM, answered by
# core/usb_ch9.kr and checked against expectations derived from USB 2.0 s9.4 and
# CDC 1.1 s6.2. The step list is shared with the reference -- it is an input, and
# inputs must match -- but neither side computes the other's answers.
#
# EACH REFUSAL CARRIES ITS OWN REASON. Seven of these rows are stalls, and a
# check that only asserted "stalled" would pass on a device that stalls
# everything, including the requests it is supposed to answer. The reason code
# distinguishes "no such string index" from "unknown descriptor type" from
# "right request, wrong recipient".
if python3 "$DIR/tools/gen_usbtest.py" --ch9 > "$DIR/build-net/usb_ch9_ref.txt" 2>/dev/null; then
    COUT="$(printf '\nusbch9test\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    cbad=""
    while read -r _ cname cval; do
        printf '%s' "$COUT" | grep -qxF "ch9 ${cname%:}: $cval" || cbad="$cbad ${cname%:}"
    done < "$DIR/build-net/usb_ch9_ref.txt"
    rowset_check "usb chapter 9" "ch9" "$DIR/build-net/usb_ch9_ref.txt" "$COUT"
    cn="$(wc -l < "$DIR/build-net/usb_ch9_ref.txt")"
    if [ -z "$cbad" ]; then
        PASS=$((PASS+1)); echo "  PASS: all $cn control requests answer as the specification requires"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: control requests differ:$cbad"
    fi
    # Named separately because it is the one behaviour in chapter 9 that is a
    # TIMING rule rather than a value: the address must not take effect until
    # the status stage completes, and a device that applies it early fails
    # enumeration in a way that looks like the controller's fault.
    if printf '%s' "$COUT" | grep -qxF "ch9 addrdefer: 0 5"; then
        PASS=$((PASS+1)); echo "  PASS: SET_ADDRESS is deferred to the status stage, not applied on the SETUP"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: SET_ADDRESS is not deferred (want 'ch9 addrdefer: 0 5')"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: the USB chapter 9 reference is unavailable"
fi

echo "=== usb cdc byte pipes ==="
# ASSERTIONS, NOT A REFERENCE DUMP, unlike the two blocks above, and the
# difference is what is being tested. Descriptors and control replies are
# TABLES: the failure is one wrong byte in a field nobody thought to check, so
# dumping everything and diffing beats asserting. A ring buffer fails
# behaviourally -- wrapping, overflow, ordering, and which end loses data -- and
# those are claims, better stated than hex-dumped.
UCOUT="$(printf '\nusbcdctest\npoweroff\n' | timeout 120 qemu-system-x86_64 -m 1024 \
    -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
ucrows="$(printf '%s' "$UCOUT" | grep -c '^cdc ok ' || true)"
ucbad="$(printf '%s' "$UCOUT" | grep -c '^cdc FAIL ' || true)"
# The row COUNT is checked, not just the absence of failures: a guest that died
# after two assertions prints no FAIL either, and "no failures" is exactly what
# a test that never ran looks like.
if [ "$ucrows" -eq 42 ] && [ "$ucbad" -eq 0 ]; then
    PASS=$((PASS+1)); echo "  PASS: all 42 cdc pipe assertions hold"
else
    FAIL=$((FAIL+1)); echo "  FAIL: cdc pipes -- $ucrows ok rows (want 42), $ucbad failed"
    printf '%s' "$UCOUT" | grep '^cdc FAIL ' | sed 's/^/    /'
fi
# ucheck, NOT check. `check` greps $OUT -- the main boot transcript -- and these
# rows live in $UCOUT, this section's own run. The first version used `check`
# and all four failed for looking in the wrong file, which is at least the right
# direction to fail in: a grep against the wrong transcript can only report
# missing, never a false pass.
ucheck() {  # <description> <exact line>
    if printf '%s' "$UCOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"; fi
}
ucheck "the cdc pipe self-test reaches its verdict" "CDC PIPES OK"
# Named on their own because they are the two decisions in that file, and they
# are opposites: output keeps the NEWEST bytes because that is what you attach
# to read, input keeps the OLDEST because discarding keystrokes already typed
# would scramble a command line into an order nobody entered.
ucheck "a full output ring discards the oldest byte, not the newest" \
    "cdc ok   the NEWEST byte survived"
ucheck "a full input ring refuses the newest, keeping what was typed first" \
    "cdc ok   the KEPT bytes are the early ones"
ucheck "an overflowing input ring clamps to the room left, not the capacity" \
    "cdc ok   all 200 B's intact"
ucheck "output is buffered with no host attached" "cdc ok   buffers while detached"

# --- the arch split under core/record.kr --------------------------------------
#
# WHY A GREP AND NOT A COMPILE. core/record.kr deliberately imports NO
# architecture file: it calls save_flags_cli, restore_flags, rdtsc and
# rec_persist and takes whichever the ENTRY supplied -- std/x86.kr plus
# arch/x86_64/x86_cache.kr on x86_64, arch/arm64/a64_sysreg.kr on arm64. Two of
# those four are enforced by the compiler (importing both halves is a
# redefinition error, and std/x86.kr does not build for arm64 at all). The
# fourth is not, and that was MEASURED rather than assumed: I expected the
# `in(addr -> rax)` constraint in x86_cache.kr to reject an arm64 build, built
# it for arm64, and got a clean image full of nonsense bytes. krc2 arch-checks
# TEXTUAL asm only; raw hex passes through, and x86 register names are the only
# names its constraints accept on any target. So nothing in the language stops
# an arm64 entry importing the x86 file, and this is the guard instead.
echo "=== record.kr's architecture split ==="

# 1. record.kr owns none of the four names and imports neither arch file.
if grep -qE '^import "\.\./(std/x86\.kr|arch/)' core/record.kr; then
    FAIL=$((FAIL+1)); echo "  FAIL: core/record.kr imports an architecture file; it must take them from the entry"
else
    PASS=$((PASS+1)); echo "  PASS: core/record.kr imports no architecture file"
fi
recdef=$(grep -cE '^fn (save_flags_cli|restore_flags|rdtsc|rec_persist)\(' core/record.kr)
if [ "$recdef" -eq 0 ]; then
    PASS=$((PASS+1)); echo "  PASS: core/record.kr defines none of the four arch primitives itself"
else
    FAIL=$((FAIL+1)); echo "  FAIL: core/record.kr defines $recdef of the arch primitives; the entry must supply them"
fi

# 2. Every one of the four is defined by BOTH halves, or an entry links against
#    a name that only one architecture has and the failure is a link error on
#    the machine that has no console.
missing=""
for f in save_flags_cli restore_flags rdtsc; do
    grep -qE "^fn $f\(" std/x86.kr           || missing="$missing x86:$f"
    grep -qE "^fn $f\(" arch/arm64/a64_sysreg.kr || missing="$missing arm64:$f"
done
grep -qE '^fn rec_persist\(' arch/x86_64/x86_cache.kr      || missing="$missing x86:rec_persist"
grep -qE '^fn rec_persist\(' arch/arm64/a64_sysreg.kr      || missing="$missing arm64:rec_persist"
if [ -z "$missing" ]; then
    PASS=$((PASS+1)); echo "  PASS: both halves define all four primitives record.kr calls"
else
    FAIL=$((FAIL+1)); echo "  FAIL: primitives missing from one half:$missing"
fi

# 3. NOTHING ARM64 IMPORTS THE x86 HALF. This is the one the compiler will not
#    catch: it would build, and emit x86 opcode bytes as arm64 instructions.
# IMPORT LINES ONLY. The first version of this grep matched any mention of the
# path and failed on the comments in begonia.kr and a64_sysreg.kr that explain
# this very split -- a check that forbids documenting itself.
x86leak=$(grep -rln '^import ".*arch/x86_64/' boards/ arch/arm64/ tests/fixtures/arm64_*.kr 2>/dev/null || true)
if [ -z "$x86leak" ]; then
    PASS=$((PASS+1)); echo "  PASS: no arm64 entry imports arch/x86_64/"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arm64 sources referencing arch/x86_64/: $x86leak"
fi

# 4. ...and the converse: the x86 entry imports the x86 half, BEFORE record.kr.
#    Order is not cosmetic here; it is the same rule that makes std/x86.kr's
#    import at kernel.kr:17 work.
cacheln=$(grep -n '^import "arch/x86_64/x86_cache.kr"' kernel.kr | cut -d: -f1)
recln=$(grep -n '^import "core/record.kr"' kernel.kr | cut -d: -f1)
if [ -n "$cacheln" ] && [ -n "$recln" ] && [ "$cacheln" -lt "$recln" ]; then
    PASS=$((PASS+1)); echo "  PASS: kernel.kr imports arch/x86_64/x86_cache.kr (line $cacheln) before core/record.kr (line $recln)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: kernel.kr must import arch/x86_64/x86_cache.kr before core/record.kr (got '$cacheln' and '$recln')"
fi

# --- --asm-strict on every compile --------------------------------------------
#
# WHY. krc lowers asm only where it is reached, so a file of asm for the OTHER
# machine can sit in a build for months looking fine and fail on the day
# something first calls into it -- possibly on the handset, possibly as silence.
# `--asm-strict` arch-checks every asm block at parse time, reachable or not.
# Adopted 2026-09-06 with ZERO fallout and byte-identical artifacts: all 154
# (entry, emit-mode) pairs the tree can build -- kernel.kr and
# boards/begonia/begonia.kr among them -- came out the same bytes with and
# without the flag, and a deliberately foreign block was refused in all seven
# modes. That is the state this row keeps. A call site
# added without the flag reopens the blind spot for whatever it builds, and
# nothing else would say so.
#
# THE MATCH IS THE LINE THAT NAMES THE COMPILER. Every script puts the flag
# right after "$KRC", on the same line, so a command continued over several
# lines is judged by its first. ci/bootstrap-krc.sh is excluded on purpose: it
# compiles KernRift's own source to make the compiler, not this tree, and its
# contract is byte-identity with the bootstrap chain, not this flag.
#
# A FLOOR ON THE COUNT, so a broken grep cannot pass by matching nothing: the
# tree had 73 shell-script invocations and 3 Python ones when this was written.
echo "=== --asm-strict on every compile ==="
strict_lines=$(grep -nE '("\$KRC(_E)?"|\$KRC) ' test.sh test-arm64.sh hardtest.sh build.sh run.sh run-krcimg.sh test-fdt.sh tools/*.sh \
    | grep -E -- '--(arch|emit|freestanding)|\$IMGFLAGS|HOSTFLAGS' || true)
strict_n=$(printf '%s\n' "$strict_lines" | grep -c -- '--asm-strict' || true)
nostrict=$(printf '%s\n' "$strict_lines" | grep -v -- '--asm-strict' || true)
if [ -z "$nostrict" ] && [ "$strict_n" -ge 60 ]; then
    PASS=$((PASS+1)); echo "  PASS: all $strict_n shell-script krc invocations pass --asm-strict"
else
    FAIL=$((FAIL+1)); echo "  FAIL: krc invoked without --asm-strict ($strict_n with, floor 60):"
    printf '%s\n' "$nostrict" | sed 's/^/        /'
fi
# ONE PYTHON FILE LEFT THAT INVOKES krc. build_begonia_boot.py was the other,
# and it is gone: the phone build is tools/build-begonia-boot.sh plus three
# KernRift tools, so its krc invocations are covered by the shell row above.
# /dev/null IS IN THE LIST ON PURPOSE. `grep -c` prints a bare count for a
# single file and `file:count` for two or more, so with one file left the
# `awk -F:` below silently parsed nothing and the row failed against a correct
# tree. The extra operand forces the prefix; its own 0 is filtered out.
pystrict=$(grep -c -- '"--asm-strict"' tools/mkfatimage.py /dev/null | awk -F: '$2 == 0 {print $1}' | grep -v '^/dev/null$' || true)
pyn=$(grep -c -- '"--asm-strict"' tools/mkfatimage.py /dev/null | awk -F: '{n += $2} END {print n}')
if [ -z "$pystrict" ] && [ "$pyn" -ge 1 ]; then
    PASS=$((PASS+1)); echo "  PASS: the $pyn Python krc invocations (mkfatimage.py) pass --asm-strict"
else
    FAIL=$((FAIL+1)); echo "  FAIL: Python krc invocations without --asm-strict: ${pystrict:-none} ($pyn with, floor 1)"
fi

# --- begonia's DMA window: one page range per driver --------------------------
#
# 0x42E00000-0x43000000 is the one uncached window every begonia DMA driver
# uses, and nothing but a comment said who owned what. ufs.kr put its transfer
# request list and command UPIU at 0x42E01000 and 0x42E02000, which mtu3.kr
# had already given the USB console's TX and RX buffers: the console's armed RX
# buffer WAS the command block, so a keystroke during a storage write could
# rewrite the LBA after the userdata range check had passed. No test on either
# architecture could see that; this row makes the ownership checkable.
#
# Every hex literal in the window, in every begonia source, must fall inside
# the range its file owns, and a file with no range may not use the window at
# all. WPDMA's offsets are added to its base, so those are checked as offsets.
# A FLOOR on the count of literals found, so a broken pattern cannot pass by
# matching nothing.
echo "=== begonia DMA window ownership ==="
DMAOUT="$(python3 - <<'PYEOF'
import re, glob
# A file may own more than one range. WPDMA's second is the data ring: the frame
# pool at 0x42E60000 (64 x 2048) and TX ring 0's 128 descriptors at 0x42E80000.
own = {
    'mtu3.kr': [(0x42E00000, 0x42E10000)],
    'wpdma.kr': [(0x42E10000, 0x42E20000), (0x42E60000, 0x42E81000)],
    'ufs.kr': [(0x42E40000, 0x42E60000)],
}
# The window's own base, named as the EXCLUSIVE upper bound of `bootreason wide`
# so the scan stops short of it. A boundary, not a use.
bounds = {('begonia.kr', 0x42E00000)}
bad = []
n = 0
for path in sorted(glob.glob('boards/begonia/*.kr')):
    name = path.split('/')[-1]
    for ln, line in enumerate(open(path), 1):
        code = line.split('//', 1)[0]
        for m in re.finditer(r'0x42E[0-9A-Fa-f]{5}\b', code):
            v = int(m.group(0), 16)
            n += 1
            ranges = own.get(name, [])
            if (name, v) in bounds:
                continue
            if not any(lo <= v < hi for lo, hi in ranges):
                bad.append('%s:%d %s' % (path, ln, m.group(0)))
        if name == 'wpdma.kr':
            for m in re.finditer(r'WPDMA_DMA_BASE \+ (0x[0-9A-Fa-f]+)', code):
                n += 1
                if int(m.group(1), 16) >= 0x10000:
                    bad.append('%s:%d offset %s' % (path, ln, m.group(1)))
print('literals %d' % n)
for b in bad:
    print('OUTSIDE ' + b)
PYEOF
)"
dma_n=$(printf '%s\n' "$DMAOUT" | sed -n 's/^literals //p')
if ! printf '%s' "$DMAOUT" | grep -q OUTSIDE && [ "${dma_n:-0}" -ge 20 ]; then
    PASS=$((PASS+1)); echo "  PASS: all $dma_n DMA-window addresses sit in their driver's own range"
else
    FAIL=$((FAIL+1)); echo "  FAIL: a DMA-window address outside its owner's range ($dma_n found, floor 20):"
    printf '%s\n' "$DMAOUT" | grep OUTSIDE | sed 's/^/        /'
fi

# --- the other architecture ---------------------------------------------------
#
# WHY THIS IS HERE AT ALL. test-arm64.sh sat beside this script rather than
# inside it, so running it was a decision somebody had to make -- and between
# 1e1a075 and 5918749 nobody made it. core/arx.kr grew a call to ar_mm_protect,
# the arm64 witness never got the matching stub, and the gate died at
# "undefined function" for an entire project while this suite reported 667/0
# and the hard gate reported 39/0. Neither was wrong; neither covered arm64.
#
# THE BREAK WAS A COMPILE ERROR, which is the part that makes this cheap. A
# machine without qemu-system-aarch64 still compiles every arm64 target and
# exits 0 (test-arm64.sh:24-27 and :36-39 fail the compile, :41 skips only the
# running), so delegating here buys the coverage that would have caught it
# even where the emulator is absent. Where it is present the whole gate runs,
# and it costs about four seconds against this suite's several minutes.
#
# CAPTURED, THEN JUDGED -- not `./test-arm64.sh | sed`. A pipeline's status is
# its last command's, so piping for indentation would report sed's success and
# let the gate fail forever unnoticed, which is precisely the failure this
# block exists to end.
# --- ARSH across a real socket ------------------------------------------------
#
# WHY A SEPARATE PROCESS PAIR. The row above ("arsh transport self-check") runs
# tests/arshtest.kr inside the kernel, where both ends of the handshake share
# every static in the image. That arrangement cannot see a wire-format error:
# a field written in one byte order and read back in the same wrong order
# agrees with itself perfectly. tools/arsh-loopback.sh compiles the SAME
# net/arsh.kr for Linux and runs it as two processes over TCP, so the socket is
# the only thing they share -- and both print the exchange hash, which is the
# witness that they derived the same transcript rather than merely completing.
#
# Captured then judged, for the reason the arm64 block below spells out.
echo "=== the CPU rails: vproc arithmetic and the vendor's operating points ==="
# boards/begonia/vproc.kr decides what a 7-bit VOSEL code means in millivolts
# and which of MediaTek's operating points a given clock needs. Not one line of
# it touches a register, which is why it is gated here and not on the handset.
#
# IT IS GATED AT ALL BECAUSE THE NEXT STEP IS WRITING THOSE RAILS. A mistake in
# this arithmetic is not a wrong number on a console; it is a wrong voltage on a
# CPU. The suite also carries 64 vendor table entries transcribed by hand, which
# is the likeliest fault in the whole thing -- see the header there for what the
# checks can and cannot catch.
VW="$DIR/.vproc"; rm -rf "$VW"; mkdir -p "$VW"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/vproc_check.kr" -o "$VW/vproc_check" >/dev/null 2>&1; then
    if "$VW/vproc_check" > "$VW/out.txt" 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: vproc: $(tail -1 "$VW/out.txt")"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the vproc arithmetic or the vendor tables are wrong"
        sed 's/^/        /' "$VW/out.txt" | head -8
    fi
    # DRIFT: THE COUNT IS DECLARED, so that deleting an assertion goes red
    # instead of leaving a green row behind that no longer proves anything.
    # Add a check below and this row fails until the number here is updated.
    if grep -q '^vproc_check: 374/374 ok, 0 bad$' "$VW/out.txt"; then
        PASS=$((PASS+1)); echo "  PASS: vproc: all 374 assertions are still being made"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: vproc assertion count drifted: $(tail -1 "$VW/out.txt")"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: vproc_check did not build"
    FAIL=$((FAIL+1)); echo "  FAIL: vproc assertion count unknown (no build)"
fi
# Both rows have already printed whatever a failure had to say, so the work dir
# is spent. Removed rather than left for the next run's rm -rf, so that a gate
# never leaves an untracked directory behind in a tree someone is about to
# commit from.
rm -rf "$VW"

echo "=== gzip: our own DEFLATE, judged by a decoder that is not ours ==="
# std/gzip.kr is on the critical path to a phone that starts: LK gunzips its
# kernel or it bootloops, so every boot image this tree produces goes through
# this encoder. It parses each block as a SHORTEST PATH over the input, priced
# by a cost model re-derived from its own output, and cuts blocks where cutting
# prices lower -- 4.5% BELOW zlib at its highest setting and level with zopfli,
# where the stored-block encoder it replaced paid eight times the size.
#
# THE WITNESS IS THE SYSTEM gunzip, NOT A DECODER OF OURS. `gzip -t` verifies
# the CRC-32 and the ISIZE trailer rather than merely decoding, and a round trip
# through it proves the bytes come back. Writing our own decoder to check our
# own encoder would agree with itself about any mistake made in both.
#
# BUT THAT WITNESS IS LENIENT AND NARROW, AND MUTATION FOUND BOTH LIMITS.
# zlib adds a length code's base to its extra bits without checking the code's
# declared range, so the 258-byte maximum encoded with the wrong length code
# still decodes -- and the decoder that matters here is a bootloader nobody can
# step through. Worse, a round trip only exercises the paths the payload takes:
# deriving the fixed code over 286 symbols instead of 288 shifts every nine-bit
# code by four, which is wrong for any byte above 143 and invisible in ASCII
# text or in a kernel image whose blocks all go dynamic. Both are why
# tools/gzip_check.kr pins the tables and the Huffman builder directly.
GZW="$DIR/.gzip"; rm -rf "$GZW"; mkdir -p "$GZW"
if ! command -v gzip >/dev/null 2>&1; then
    # NOT A SKIP. Without an outside decoder the strongest rows here cannot be
    # run at all, and a green gate has to mean the property was checked.
    FAIL=$((FAIL+1)); echo "  FAIL: gzip is not installed, so nothing outside this tree can judge the output"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip round trip unknown (no gzip)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip compression ratio unknown (no gzip)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip non-expansion unknown (no gzip)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip reference comparison unknown (no gzip)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip exact output size unknown (no gzip)"
else
# A DETERMINISTIC PAYLOAD, so the size bound below means the same thing on every
# machine. Three regimes in one file because an encoder can be right on one and
# wrong on the next: long zero runs, which is most of what a boot image is;
# ordinary repeating text; and an LCG's output, which does not compress and
# forces the literal path. Sized well past the 32 KiB window so the longest
# match distances are actually reached.
python3 - > "$GZW/pay.bin" <<'PYEOF'
import sys
out = bytearray()
out += b"\x00" * 200000
line = b"the quick brown fox jumps over the lazy dog 0123456789\n"
for i in range(4000):
    out += line + str(i).encode() + b"\n"
s = 0x12345678
for _ in range(200000):
    s = (s * 1103515245 + 12345) & 0xFFFFFFFF
    out.append((s >> 16) & 0xFF)
out += b"\x00" * 100000
out += line * 2000
sys.stdout.buffer.write(bytes(out))
PYEOF
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/krgzip.kr" -o "$GZW/krgzip" >/dev/null 2>&1 \
   && "$GZW/krgzip" < "$GZW/pay.bin" > "$GZW/pay.gz" 2>/dev/null; then
    if gzip -t "$GZW/pay.gz" >/dev/null 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: the system gzip accepts our stream, CRC-32 and ISIZE included"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: gzip -t rejected our own output"
    fi
    gunzip -c "$GZW/pay.gz" > "$GZW/rt.bin" 2>/dev/null
    if cmp -s "$GZW/pay.bin" "$GZW/rt.bin"; then
        PASS=$((PASS+1)); echo "  PASS: and what it decodes is byte-identical to what went in"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the round trip through gunzip changed the bytes"
    fi
    # IT ACTUALLY COMPRESSES. The bound is loose on purpose: it is here to
    # catch the match finder failing, not to pin a ratio. Stored blocks on this
    # payload are 848973 and a broken search lands there.
    GZSZ=$(wc -c < "$GZW/pay.gz")
    if [ "$GZSZ" -lt 240000 ]; then
        PASS=$((PASS+1)); echo "  PASS: 848890 bytes compressed to $GZSZ (stored blocks would be 848973)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: compression regressed: $GZSZ bytes, bound is 240000"
    fi
    # AND IT BEATS THE REFERENCE. The system gzip at its highest setting is the
    # same format and the same problem, solved by other people; this encoder
    # parses each block as a shortest path priced by the code lengths it will
    # actually use, which zlib does not, and comes out smaller. The row is
    # written as "no worse than", because the day a system gzip ships a better
    # parser this should go red and be read rather than quietly loosened.
    #
    # It is also the row that would have stayed green through the whole
    # fixed-Huffman era, when the gap was 16% the other way, if it had been
    # written with a tolerance. It has none.
    gzip -9 -c -n "$GZW/pay.bin" > "$GZW/ref.gz" 2>/dev/null
    REFSZ=$(wc -c < "$GZW/ref.gz")
    if [ "$REFSZ" -gt 0 ] && [ "$GZSZ" -le "$REFSZ" ]; then
        PASS=$((PASS+1)); echo "  PASS: smaller than the system gzip -9 ($GZSZ against $REFSZ)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the system gzip -9 gets $REFSZ where we get $GZSZ"
    fi
    # DRIFT: THE EXACT SIZE IS PINNED. The encoder has no clock, no randomness
    # and no machine dependence, so one deterministic payload has exactly one
    # right answer. Anything that moves it -- a better heuristic, a worse one, a
    # compiler that folds differently -- goes red and gets looked at rather than
    # absorbed. If the change was deliberate and the round trip above still
    # passes, update the number here.
    if [ "$GZSZ" -eq 207757 ]; then
        PASS=$((PASS+1)); echo "  PASS: the output is bit-for-bit the size it was ($GZSZ)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: encoder output size moved: $GZSZ, was 207757"
    fi
    # AND IT NEVER GROWS. Fixed Huffman spends 8 or 9 bits on a literal, so
    # incompressible input comes out about 5% larger unless the encoder falls
    # back to a stored block -- and an encoder on the boot path that can grow
    # its input is a partition that overflows on a payload nobody tested.
    python3 -c "
import sys
s = 0xDEADBEEF
b = bytearray()
for _ in range(262144):
    s = (s * 6364136223846793005 + 1442695040888963407) & 0xFFFFFFFFFFFFFFFF
    b.append((s >> 33) & 0xFF)
sys.stdout.buffer.write(bytes(b))" > "$GZW/rnd.bin"
    if "$GZW/krgzip" < "$GZW/rnd.bin" > "$GZW/rnd.gz" 2>/dev/null \
       && gzip -t "$GZW/rnd.gz" >/dev/null 2>&1; then
        RSZ=$(wc -c < "$GZW/rnd.gz")
        if [ "$RSZ" -le 262500 ]; then
            PASS=$((PASS+1)); echo "  PASS: incompressible input does not grow (262144 -> $RSZ)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: incompressible input grew to $RSZ; the stored-block floor is gone"
        fi
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the encoder failed on incompressible input"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: krgzip did not build or did not run"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip round trip unknown (no encoder)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip compression ratio unknown (no encoder)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip non-expansion unknown (no encoder)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip reference comparison unknown (no encoder)"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip exact output size unknown (no encoder)"
fi
fi
# The tables, pinned directly, for the reason at the top of this section.
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/gzip_check.kr" -o "$GZW/gzip_check" >/dev/null 2>&1; then
    if "$GZW/gzip_check" > "$GZW/out.txt" 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: gzip: $(tail -1 "$GZW/out.txt")"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the DEFLATE tables or the bit writer are wrong"
        sed 's/^/        /' "$GZW/out.txt" | head -8
    fi
    # DRIFT: THE COUNT IS DECLARED, so deleting an assertion goes red instead of
    # leaving a green row behind that no longer proves anything.
    if grep -q '^gzip_check: 89041/89041 ok, 0 bad$' "$GZW/out.txt"; then
        PASS=$((PASS+1)); echo "  PASS: gzip: all 89041 assertions are still being made"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: gzip assertion count drifted: $(tail -1 "$GZW/out.txt")"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: gzip_check did not build"
    FAIL=$((FAIL+1)); echo "  FAIL: gzip assertion count unknown (no build)"
fi
rm -rf "$GZW"

echo "=== the phone build: an Android boot image and an arm64 payload, ours ==="
# The last step between this repository and a phone that starts used to be a
# Python script imported out of phone-os-project -- a tree that cannot be
# vendored here because it holds a proprietary stock boot.img. A fresh clone
# could compile a kernel it had no way to package. tools/mkbootimg.kr and
# tools/begoniapack.kr replaced it, and each was proven by producing a
# byte-identical artifact to the Python before the Python was retired.
#
# NOTHING HERE TOUCHES phone-os-project. The images below are synthesised, so
# these rows run on a machine that has never seen the handset -- which is the
# only way a check on this path runs at all on anything but one laptop.
# WHAT THESE ROWS ASSERT BUT CANNOT FALSIFY. Both tools zero their output
# buffer before filling it, so an unused tail never carries whatever was in that
# memory to a phone. A mutation campaign removed both zeroing loops and both
# rows stayed GREEN -- because these are host tools and Linux hands out fresh
# pages already zeroed, which is the same trap recorded for the kernel itself:
# every harness zero-fills and only the handset exposes an uninitialised read.
# The zeroing stays because it is correct and costs nothing, and this note is
# here so nobody later reads those green rows as proof that it is load-bearing.
# Eleven other mutations of these two tools are caught.
PKW="$DIR/.pack"; rm -rf "$PKW"; mkdir -p "$PKW"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/mkbootimg.kr" -o "$PKW/mkbootimg" >/dev/null 2>&1 \
   && "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/begoniapack.kr" -o "$PKW/begoniapack" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: mkbootimg and begoniapack build"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the packing tools did not build"
fi
if [ -x "$PKW/mkbootimg" ] && [ -x "$PKW/begoniapack" ]; then
# A boot_img_hdr_v2 with every section a different size, none of them a whole
# number of pages, so the padding arithmetic is actually exercised. Built here
# rather than checked in, because a fixture nobody can regenerate is a fixture
# nobody can change.
python3 - "$PKW" <<'PYEOF'
import struct, sys, os, hashlib
w = sys.argv[1]
PAGE = 2048
kernel  = bytes((i * 7 + 3) & 0xFF for i in range(5000))
ramdisk = bytes((i * 11 + 5) & 0xFF for i in range(3000))
second  = b""
dtb     = bytes((i * 13 + 9) & 0xFF for i in range(1500))
hdr = bytearray(PAGE)
hdr[0:8] = b"ANDROID!"
struct.pack_into("<I", hdr, 8, len(kernel))
struct.pack_into("<I", hdr, 12, 0x40080000)
struct.pack_into("<I", hdr, 16, len(ramdisk))
struct.pack_into("<I", hdr, 20, 0x47000000)
struct.pack_into("<I", hdr, 24, len(second))
struct.pack_into("<I", hdr, 28, 0)
struct.pack_into("<I", hdr, 32, 0x4BC00000)
struct.pack_into("<I", hdr, 36, PAGE)
struct.pack_into("<I", hdr, 40, 2)            # header_version
hdr[48:56] = b"begonia\x00"
hdr[64:80] = b"console=ttyMSM0\x00"
struct.pack_into("<I", hdr, 1632, 0)          # recovery_dtbo_size
struct.pack_into("<Q", hdr, 1636, 0)
struct.pack_into("<I", hdr, 1644, 1660)       # header_size
struct.pack_into("<I", hdr, 1648, len(dtb))
struct.pack_into("<Q", hdr, 1652, 0x4BC00000)
def pad(b): return b + bytes((-len(b)) % PAGE)
open(os.path.join(w, "stock.img"), "wb").write(
    bytes(hdr) + pad(kernel) + pad(ramdisk) + pad(second) + pad(dtb))
# The replacement kernel, a different size again.
open(os.path.join(w, "newkernel.bin"), "wb").write(
    bytes((i * 17 + 1) & 0xFF for i in range(9000)))
# What the format says the id must be, computed here and independently of the
# tool being tested: SHA-1 over each section followed by its 32-bit length.
nk = open(os.path.join(w, "newkernel.bin"), "rb").read()
d = hashlib.sha1()
for p in (nk, ramdisk, second, b"", dtb):
    d.update(p); d.update(struct.pack("<I", len(p)))
open(os.path.join(w, "want_id.bin"), "wb").write(d.digest())
PYEOF
    "$PKW/mkbootimg" "$PKW/stock.img" "$PKW/newkernel.bin" "$PKW/out.img" >/dev/null 2>&1
    # THE SECTIONS COME BACK OUT WHERE THE HEADER SAYS THEY ARE, checked by
    # reading the repacked image the way a bootloader would rather than by
    # trusting the tool's own arithmetic.
    if python3 - "$PKW" >/dev/null 2>&1 <<'PYEOF'
import struct, sys, os
w = sys.argv[1]
b = open(os.path.join(w, "out.img"), "rb").read()
nk = open(os.path.join(w, "newkernel.bin"), "rb").read()
st = open(os.path.join(w, "stock.img"), "rb").read()
def up(n, a): return (n + a - 1) // a * a
page = struct.unpack_from("<I", b, 36)[0]
ks   = struct.unpack_from("<I", b, 8)[0]
rs   = struct.unpack_from("<I", b, 16)[0]
ss   = struct.unpack_from("<I", b, 24)[0]
ds   = struct.unpack_from("<I", b, 1648)[0]
hs   = up(struct.unpack_from("<I", b, 1644)[0], page)
assert b[:8] == b"ANDROID!", "magic"
assert ks == len(nk), f"kernel_size {ks} != {len(nk)}"
o = hs
assert b[o:o+ks] == nk, "kernel bytes"
o += up(ks, page)
# the ramdisk and dtb must be the stock ones, byte for byte
sks = struct.unpack_from("<I", st, 8)[0]
so = hs + up(sks, page)
assert b[o:o+rs] == st[so:so+rs], "ramdisk carried across"
o += up(rs, page) + up(ss, page)
so += up(rs, page) + up(ss, page)
assert b[o:o+ds] == st[so:so+ds], "dtb carried across"
# every unused tail byte is zero, or DRAM travels to the phone
for start, size in ((hs, ks), (hs + up(ks, page), rs)):
    assert set(b[start+size:up(start+size, page)]) <= {0}, "padding not zeroed"
# the fields this tool must NOT touch
for off, n in ((12, 4), (20, 4), (32, 4), (48, 16), (64, 16), (1644, 4), (1652, 8)):
    assert b[off:off+n] == st[off:off+n], f"field at {off} was modified"
print("ok")
PYEOF
    then
        PASS=$((PASS+1)); echo "  PASS: the repacked image's sections are where its header says"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the repacked boot image does not read back correctly"
    fi
    # THE id FIELD IS THE FORMAT'S, NOT OURS. Computed independently above by
    # hashlib; if mkbootimg's digest disagrees, one of them is wrong about what
    # boot_img_hdr_v2 says, and only an outside computation can say which.
    if [ "$(dd if="$PKW/out.img" bs=1 skip=576 count=20 status=none | od -An -tx1 | tr -d ' \n')" \
       = "$(od -An -tx1 < "$PKW/want_id.bin" | tr -d ' \n')" ]; then
        PASS=$((PASS+1)); echo "  PASS: the boot id is the SHA-1 the format specifies"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the boot id is not the digest boot_img_hdr_v2 defines"
    fi
    # A v3 header must be refused rather than repacked at v2's offsets, which
    # would put sizes in fields that mean other things.
    cp "$PKW/stock.img" "$PKW/v3.img"
    printf '\3\0\0\0' | dd of="$PKW/v3.img" bs=1 seek=40 conv=notrunc status=none
    if "$PKW/mkbootimg" "$PKW/v3.img" "$PKW/newkernel.bin" "$PKW/v3out.img" >/dev/null 2>&1; then
        FAIL=$((FAIL+1)); echo "  FAIL: a version 3 header was repacked as if it were version 2"
    else
        PASS=$((PASS+1)); echo "  PASS: a header version it does not understand is refused"
    fi

    # --- begoniapack -------------------------------------------------------
    python3 - "$PKW" <<'PYEOF'
import struct, sys, os
w = sys.argv[1]
img = bytearray(4096)
struct.pack_into("<I", img, 0, 0x14000000)        # a branch, krc's, untouched
struct.pack_into("<I", img, 56, 0x644D5241)       # arm64 Image magic
for i in range(64, 4096): img[i] = (i * 3) & 0xFF
open(os.path.join(w, "kimg.bin"), "wb").write(bytes(img))
open(os.path.join(w, "blobA.bin"), "wb").write(bytes((i * 5 + 2) & 0xFF for i in range(700)))
open(os.path.join(w, "blobB.bin"), "wb").write(bytes((i * 9 + 4) & 0xFF for i in range(1300)))
PYEOF
    "$PKW/begoniapack" "$PKW/kimg.bin" 0x40080000 "$PKW/payload.bin" \
        "0x4009_0000:raw:$PKW/blobA.bin" "0x400A0000:len:$PKW/blobB.bin" >/dev/null 2>&1
    if python3 - "$PKW" >/dev/null 2>&1 <<'PYEOF'
import struct, sys, os
w = sys.argv[1]
p = open(os.path.join(w, "payload.bin"), "rb").read()
a = open(os.path.join(w, "blobA.bin"), "rb").read()
b = open(os.path.join(w, "blobB.bin"), "rb").read()
assert struct.unpack_from("<I", p, 56)[0] == 0x644D5241, "magic destroyed"
assert struct.unpack_from("<I", p, 0)[0] == 0x14000000, "branch overwritten"
assert struct.unpack_from("<Q", p, 8)[0] == 0x80000, "text_offset"
assert struct.unpack_from("<Q", p, 24)[0] == 0x2, "flags"
# image_size must be the FINAL length, or LK copies the payload and leaves
# every blob behind.
assert struct.unpack_from("<Q", p, 16)[0] == len(p), \
    f"image_size {struct.unpack_from('<Q', p, 16)[0]} != {len(p)}"
# a raw blob lands bare; a len blob is preceded by its own 64-bit length
oa = 0x40090000 - 0x40080000
assert p[oa:oa+len(a)] == a, "raw blob did not land"
ob = 0x400A0000 - 0x40080000
assert struct.unpack_from("<Q", p, ob)[0] == len(b), "length prefix"
assert p[ob+8:ob+8+len(b)] == b, "len blob did not land"
# the gap between the image and the first blob is zero, not whatever was in
# that memory -- an uninitialised gap travels to the phone
assert set(p[4096:oa]) <= {0}, "gap not zeroed"
print("ok")
PYEOF
    then
        PASS=$((PASS+1)); echo "  PASS: begoniapack lands both blob kinds and stamps the final length"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the packed payload is not laid out as the kernel expects"
    fi
    # A slot the payload has already grown past must be refused. This is the
    # check that fired for real on 2026-09-25 when the kernel outgrew the touch
    # firmware's address; without it the firmware is written over the kernel.
    if "$PKW/begoniapack" "$PKW/kimg.bin" 0x40080000 "$PKW/over.bin" \
        "0x40080100:raw:$PKW/blobA.bin" >/dev/null 2>&1; then
        FAIL=$((FAIL+1)); echo "  FAIL: a blob was written over the kernel instead of refused"
    else
        PASS=$((PASS+1)); echo "  PASS: a slot the payload has outgrown is refused"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: repack round trip unknown (no tools)"
    FAIL=$((FAIL+1)); echo "  FAIL: boot id unknown (no tools)"
    FAIL=$((FAIL+1)); echo "  FAIL: header version refusal unknown (no tools)"
    FAIL=$((FAIL+1)); echo "  FAIL: payload layout unknown (no tools)"
    FAIL=$((FAIL+1)); echo "  FAIL: slot overflow refusal unknown (no tools)"
fi
rm -rf "$PKW"

echo "=== the kernel's lock: what a single core can prove about one ==="
# core/spin.kr is the primitive a scheduler needs and this kernel did not have.
# All eight of begonia's cores take work, but each is handed one job through its
# own block and runs it alone -- arch/arm64/a64_smp.kr says why in so many
# words: "every service a program uses that touches kernel state ... is one
# global with no lock". A shared run queue, an SMP-safe heap and a filesystem
# two cores can write all need this file first.
#
# WHAT THESE ROWS PROVE, AND WHAT THEY CANNOT. One core taking a lock, failing
# to retake it, releasing it and taking it again passes every assertion below
# against a lock that does nothing but remember a flag. MUTUAL EXCLUSION IS NOT
# TESTED HERE and cannot be: it needs two cores wanting the same word at the
# same time, and the only machine here with two cores is the handset. `spin` on
# the phone posts the same increment loop to several cores at once and counts,
# with `spin nolock` as the control that shows the cores really do overlap.
#
# WHAT THEY DO PROVE is that the compiler's atomics mean what the lock assumes.
# `atomic_cas` returns 1 on success rather than the previous value -- KernRift's
# own documentation contradicts itself about this, LANGUAGE.md section 12
# against IR_REFERENCE.md, and it was settled by compiling a program and running
# it on both architectures. A compiler that changed its mind would turn
# spin_lock into a function that returns immediately, always.
SPW="$DIR/.spin"; rm -rf "$SPW"; mkdir -p "$SPW"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/spin_check.kr" -o "$SPW/spin_check" >/dev/null 2>&1; then
    # BOUNDED, because the obvious way to break this lock is to make it never
    # grant. spin_trylock returning 0 for ever turns spin_lock into an infinite
    # loop and spin_bump never returns -- so the check does not fail, it HANGS,
    # and a hung check stalls the gate instead of reddening it. Found by a
    # mutation campaign doing exactly that. 60 s is ~600x what the real thing
    # takes.
    if timeout 60 "$SPW/spin_check" > "$SPW/out.txt" 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: spin: $(tail -1 "$SPW/out.txt")"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the lock's logic or the compiler's atomics are wrong"
        sed 's/^/        /' "$SPW/out.txt" | head -8
    fi
    # DRIFT: THE COUNT IS DECLARED, so deleting an assertion goes red instead of
    # leaving a green row behind that no longer proves anything.
    if grep -q '^spin_check: 49/49 ok, 0 bad$' "$SPW/out.txt"; then
        PASS=$((PASS+1)); echo "  PASS: spin: all 49 assertions are still being made"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: spin assertion count drifted: $(tail -1 "$SPW/out.txt")"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: spin_check did not build"
    FAIL=$((FAIL+1)); echo "  FAIL: spin assertion count unknown (no build)"
fi
# THE LOCK MUST BUILD FOR THE TARGET IT IS FOR. spin_check is an x86_64 host
# tool -- tools/hostsys.kr carries x86_64 syscall numbers and says so -- so
# nothing above this line has compiled core/spin.kr for arm64 at all. On arm64
# `atomic_cas` lowers to an LDAXR/STLXR retry loop rather than one instruction,
# which is a different construction on a different memory model. The arm64 gate
# runs tests/fixtures/a64_spin_witness.kr against QEMU; this row only catches
# the case where it stopped compiling for the handset at all.
if "$KRC" --asm-strict --arch=arm64 --target=none --freestanding --emit=image --image-header \
          --stack-top=0x40800000 --load-addr=0x40080000 \
          "$DIR/tests/fixtures/a64_spin_witness.kr" -o "$SPW/spin.img" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: the lock and its witness compile for arm64 too"
else
    FAIL=$((FAIL+1)); echo "  FAIL: core/spin.kr does not build for arm64, which is the target it is for"
fi

# THE RUN QUEUE ON TOP OF THE LOCK. core/sched.kr is what core/spin.kr's header
# said was coming: a queue several cores pull from, so the caller stops naming
# cores. These rows prove its RULES -- FIFO across a reused slot, a job claimed
# once, a bound that refuses instead of overwriting, and the state machine that
# stops a job being completed twice or released while it runs.
#
# WHAT THEY CANNOT PROVE is exclusion, for the same reason the spin rows above
# cannot: one core. `sched` on the handset posts a worker to every started core
# and each loops on sched_claim for itself, so up to seven cores reach that lock
# at once; the boot core only supervises.
#
# WHAT THEY PROVE THAT THE HANDSET CANNOT ISOLATE is the claim COUNT. On hardware
# a double-claimed job runs twice and the second result overwrites the first, so
# the final state looks right. Here sched_claims_are_unique() compares claims
# against (running + done + released) and a double claim is a number.
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/sched_check.kr" -o "$SPW/sched_check" >/dev/null 2>&1; then
    # BOUNDED, for the reason the spin row is: a mutation that makes the queue
    # never hand out a job turns the drain loop into an infinite one, so the
    # check would HANG rather than fail and stall the gate instead of reddening
    # it. 60 s is far more than the real thing takes.
    if timeout 60 "$SPW/sched_check" > "$SPW/sout.txt" 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: sched: $(tail -1 "$SPW/sout.txt")"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the run queue's rules are wrong"
        sed 's/^/        /' "$SPW/sout.txt" | head -8
    fi
    # DRIFT: THE COUNT IS DECLARED, so deleting an assertion goes red instead of
    # leaving a green row that no longer proves anything.
    if grep -q '^sched_check: 69/69 ok, 0 bad$' "$SPW/sout.txt"; then
        PASS=$((PASS+1)); echo "  PASS: sched: all 69 assertions are still being made"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: sched assertion count drifted: $(tail -1 "$SPW/sout.txt")"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: sched_check did not build"
    FAIL=$((FAIL+1)); echo "  FAIL: sched assertion count unknown (no build)"
fi
rm -rf "$SPW"

echo "=== ARSH over a socket ==="
ARSHOUT="$DIR/arsh_loopback_run.txt"
"$DIR/tools/arsh-loopback.sh" >"$ARSHOUT" 2>&1
arshrc=$?
if [ $arshrc -eq 0 ]; then
    PASS=$((PASS+1)); echo "  PASS: two ARSH processes agree over loopback"
else
    sed 's/^/  /' "$ARSHOUT"
    FAIL=$((FAIL+1)); echo "  FAIL: the ARSH loopback exchange (exit $arshrc)"
fi
# WHAT IT CLAIMED TO CHECK, not merely that it exited 0. That script's final
# line names every property it proved, and deleting a whole block from it leaves
# a script that still passes -- with fewer claims. Pinning the claims here makes
# a removal a red row instead of a quiet narrowing, which is the same failure
# this file catches elsewhere by counting rules.
ARSHCLAIMS=0
for claim in "handshake agreed" "pin enforced" "shell channel live" "a real pty" \
             "reads bounded" "collector round-trips intact" \
             "a cut transfer commits nothing" "EXEC refused"; do
    grep -qF "$claim" "$ARSHOUT" || ARSHCLAIMS=$((ARSHCLAIMS+1))
done
if [ "$ARSHCLAIMS" = 0 ]; then
    PASS=$((PASS+1)); echo "  PASS: the loopback witness still claims all eight properties"
else
    FAIL=$((FAIL+1)); echo "  FAIL: $ARSHCLAIMS of the loopback witness's claims went missing"
    tail -1 "$ARSHOUT" | sed 's/^/        /'
fi

# @@section arsh-windows
APX_SEEN="$APX_SEEN arsh-windows"
echo "=== ARSH: the Windows client, under Wine, against a Linux server ==="
# tools/arshcli.kr's client core runs on KernRift's portable std/sys.kr, so the
# same source builds a native arsh.exe. tools/arsh-windows.sh builds it for both
# Windows CPUs (a Linux-only syscall left reachable is a located compile error)
# and runs the x86_64 one under Wine as the CLIENT of the Linux build: session
# ids, exec, auth by --key, a quiet command past --idle, a command reading its
# stdin, send, connect, the argument errors, E393 for every Linux-only mode,
# and the saved-profile store in a throwaway Wine prefix (setup, save, list,
# default, forget, -p, words on the default, a held/short/oversized/CRLF
# config). One line per claim.
#
# WINE: APEX_WINE=<path>, else `wine` on PATH. Neither is a printed SKIP of the
# run rows (like the python-cryptography rows); APEX_WINE pointing at nothing
# is a FAIL, so a typo cannot turn them into silence.
AWOUT="$DIR/arsh_windows_run.txt"
"$DIR/tools/arsh-windows.sh" >"$AWOUT" 2>&1
AWN=0; AWSKIP=0
while IFS= read -r awl; do
    case "$awl" in
        "PASS "*) PASS=$((PASS+1)); AWN=$((AWN+1)); echo "  PASS: ${awl#PASS }" ;;
        "FAIL "*) FAIL=$((FAIL+1)); AWN=$((AWN+1)); echo "  FAIL: ${awl#FAIL }" ;;
        "SKIP "*) AWSKIP=1; echo "  SKIP: ${awl#SKIP }" ;;
        "COUNT "*) ;;
        *) FAIL=$((FAIL+1)); echo "  FAIL: arsh-windows.sh said: $awl" ;;
    esac
done < "$AWOUT"
# DRIFT: THE CLAIM COUNT IS DECLARED. 34 with Wine, 5 without (the builds, the
# Winsock structure, the one-write EXEC+CLOSE, the idle clamp). A deleted claim is a red row here rather
# than a quieter script.
AWWANT=34; [ "$AWSKIP" = 1 ] && AWWANT=5
if [ "$AWN" = "$AWWANT" ] && grep -q '^COUNT ' "$AWOUT"; then
    PASS=$((PASS+1)); echo "  PASS: all $AWWANT Windows-client claims were evaluated"
else
    FAIL=$((FAIL+1)); echo "  FAIL: $AWN Windows-client claims were evaluated (want $AWWANT), or the run did not finish"
fi
rm -f "$AWOUT"

# @@section middle
APX_SEEN="$APX_SEEN middle"
# --- x86emu: an interpreter for the architecture this tree lives on ------------
#
# WHY OWN ONE AT ALL. Every x86_64 claim here is checked by booting QEMU and
# grepping a serial log, and that has a blind spot which has cost real time: the
# machine is unobservable from inside the guest, so a witness that prints
# nothing cannot be told apart from one that faulted on its first instruction.
# tools/a64emu.kr answers that for arm64; this is the other half.
#
# THE PARITY ROW IS THE POINT AND ALSO THE WEAKEST. "The emulator agrees with
# QEMU" keeps passing perfectly for an interpreter that has quietly stopped
# executing anything, which is why the LAST row here asserts the discipline
# directly rather than the agreement.
echo "=== x86emu ==="
mkdir -p "$DIR/build-x86emu"
XE="$DIR/build-x86emu/x86emu"
XEOK=1
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/tools/x86emu.kr" -o "$XE" >/dev/null 2>&1 || XEOK=0
XEFLAGS="--asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000"
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_uart_witness.kr" -o "$DIR/build-x86emu/w.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_unknown_witness.kr" -o "$DIR/build-x86emu/u.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_timer_witness.kr" -o "$DIR/build-x86emu/t.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_ramfb_witness.kr" -o "$DIR/build-x86emu/ramfb.img" >/dev/null 2>&1 || XEOK=0
if [ "$XEOK" -eq 1 ]; then
    PASS=$((PASS+1)); echo "  PASS: x86emu and its witnesses build"
else
    FAIL=$((FAIL+1)); echo "  FAIL: x86emu or a witness does not build"
fi

if [ "$XEOK" -eq 1 ]; then
    XW="$DIR/build-x86emu/w.img"
    timeout 60 qemu-system-x86_64 -no-reboot -m 64 -display none -serial stdio \
        -kernel "$XW" >"$DIR/build-x86emu/qemu.out" 2>/dev/null
    "$XE" "$XW" 0x400000 20000000 >"$DIR/build-x86emu/emu.out" 2>"$DIR/build-x86emu/emu.err"
    "$XE" --devlog "$XW" 0x400000 20000000 >"$DIR/build-x86emu/log.out" 2>"$DIR/build-x86emu/log.err"

    # BYTE FOR BYTE, against the machine it models. The witness prints only
    # COMPUTED numbers -- a signed comparison, an arithmetic shift, a division
    # loop, a 64-bit split -- so an emulator that got any of them wrong prints a
    # different character rather than a missing line.
    if cmp -s "$DIR/build-x86emu/emu.out" "$DIR/build-x86emu/qemu.out"; then
        PASS=$((PASS+1)); echo "  PASS: x86emu's transcript is byte-identical to QEMU's"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: x86emu disagrees with QEMU"
        diff "$DIR/build-x86emu/qemu.out" "$DIR/build-x86emu/emu.out" 2>&1 | sed 's/^/        /' | head -12
    fi
    # AND IT MUST HAVE SAID SOMETHING. Two empty files compare equal, which is
    # exactly what a run that faulted immediately produces.
    if [ -s "$DIR/build-x86emu/qemu.out" ] && grep -q '^done$' "$DIR/build-x86emu/qemu.out"; then
        PASS=$((PASS+1)); echo "  PASS: the witness ran to completion under QEMU"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the QEMU reference transcript is empty or truncated"
    fi
    # IT RAN THE REAL BOOT STUB, not just the 64-bit half: the mode change is
    # read from the L bit of the descriptor the guest's own lgdt installed.
    if grep -q 'mode is now 64' "$DIR/build-x86emu/log.err"; then
        PASS=$((PASS+1)); echo "  PASS: x86emu runs the 32-bit stub and takes the long-mode jump"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: x86emu never left 32-bit mode"
        sed 's/^/        /' "$DIR/build-x86emu/log.err" | head -6
    fi
    if cmp -s "$DIR/build-x86emu/emu.out" "$DIR/build-x86emu/log.out"; then
        PASS=$((PASS+1)); echo "  PASS: --devlog leaves the guest transcript byte-identical"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: --devlog changed the guest transcript"
    fi
    # AND THE LOG MUST NAME BOTH KINDS OF DECISION. "Identical stdout" is
    # satisfied perfectly by a flag that does nothing; the dropped access is the
    # reason the flag exists, because nothing inside the guest can tell a
    # device that accepted a write from one that was never there.
    xacc=$(grep -c 'THR: character emitted' "$DIR/build-x86emu/log.err" 2>/dev/null || true)
    if [ "${xacc:-0}" -gt 0 ]; then
        PASS=$((PASS+1)); echo "  PASS: --devlog names the device writes it accepted ($xacc)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: --devlog named no accepted device access"
    fi
    if grep -q 'NOT TRANSLATED here' "$DIR/build-x86emu/log.err"; then
        PASS=$((PASS+1)); echo "  PASS: --devlog admits paging is modelled as identity"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: --devlog does not say what it does with CR0.PG"
    fi

    # --- AND THE REAL KERNEL, WHOLE ---------------------------------------
    #
    # THE ROW THIS EMULATOR WAS BUILT FOR. Not a fixture: apexrift.img itself,
    # booted from its first instruction through the 32-bit stub, the long-mode
    # switch, the memory map, the filesystem format, the device probes and the
    # banner, then DRIVEN THROUGH A SHELL SESSION and powered off -- and the
    # whole transcript compared byte for byte against QEMU running the same
    # image.
    #
    # THE MACHINES MUST MATCH OR THE COMPARISON IS MEANINGLESS: `-m 512` because
    # the emulator gives its guest 512 MiB and the `[mem]` line reports it, and
    # `-nic none` because this emulator models an empty PCI bus. A difference in
    # either would show up as a diff that says nothing about the interpreter.
    #
    # THE LEADING NEWLINE IS FOR QEMU ONLY. Every other session in this file
    # starts with one to absorb a first-byte boot race; the emulator has no such
    # race and drops nothing, so giving it the same newline produces one extra
    # prompt. That difference is the emulator being MORE deterministic, not less
    # correct, and it is handled by giving each the input it actually needs.
    # BOTH ARE CUT AT THE SOFT-OFF LINE. QEMU sometimes lets the guest print a
    # few bytes after the ACPI write before it exits -- measured on the e1000
    # row, and this row flaked once under load with its diff unrecorded, so the
    # same race is the likeliest cause, not a proven one -- and the emulator
    # stops at the write itself.
    XKSCRIPT='uname\nversion\nmem\nhelp\npoweroff\n'
    printf "\n$XKSCRIPT" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 -nic none \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed '/ACPI soft-off\./q' > "$DIR/build-x86emu/kq.out"
    printf "$XKSCRIPT" | timeout 300 "$XE" "$IMG" 0x400000 200000000 \
        2>"$DIR/build-x86emu/ke.err" | tr -d '\r' | sed '/ACPI soft-off\./q' > "$DIR/build-x86emu/ke.out"
    if cmp -s "$DIR/build-x86emu/kq.out" "$DIR/build-x86emu/ke.out"; then
        PASS=$((PASS+1))
        echo "  PASS: the real kernel's whole session is byte-identical ($(wc -c < "$DIR/build-x86emu/kq.out") bytes)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the real kernel diverges between QEMU and x86emu"
        diff "$DIR/build-x86emu/kq.out" "$DIR/build-x86emu/ke.out" 2>&1 | sed 's/^/        /' | head -14
    fi
    # AND IT MUST BE A REAL SESSION. Two identical failures compare equal, and
    # an image that faulted on its first instruction produces one.
    if grep -q "Type 'help' for commands" "$DIR/build-x86emu/ke.out" \
       && grep -q 'ACPI soft-off' "$DIR/build-x86emu/ke.out"; then
        PASS=$((PASS+1)); echo "  PASS: it booted to a prompt and powered off on command"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the emulated kernel did not complete a session"
        sed 's/^/        /' "$DIR/build-x86emu/ke.out" | tail -6
    fi
    # A POWER-OFF IS NOT A CRASH. The emulator distinguishes them, and a run
    # that ended by fault would otherwise be indistinguishable from one that
    # ended because the guest asked.
    # --- both doors into the kernel, at a real privilege level ---------------
    #
    # UNTIL 2026-09-25 THIS MACHINE HAD ONE RING. `iretq` discarded CS and SS,
    # so a guest dropping to ring 3 came back to ring 0 and the difference was
    # invisible -- and `ring3test` stopped on an unmodelled 0xCD the moment the
    # program made its first call. Both doors now run here.
    #
    # THE LINE THAT PROVES THE CPL IS REAL IS `user : 2`, NOT `exit: 42`.
    # sys_dispatch counts a call as user by `cs & 3`, so an emulator pushing a
    # kernel CS would report a ring-3 program's syscalls as the kernel's own --
    # every other row green and the machine wrong about the one thing the test
    # asks. The exit code passes either way, which is why byte-identity against
    # QEMU is the assertion rather than a grep for success.
    #
    # THE LEADING NEWLINE GOES TO QEMU ONLY, exactly as the session rows above
    # do it: fed to both, the emulator echoes it as an empty command and prints
    # one extra prompt. That is a property of how each consumes input at boot,
    # not of the CPU, and matching the existing convention keeps it out of the
    # comparison.
    for xrcmd in ring3test ring3fast; do
        printf "\n$xrcmd\npoweroff\n" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 \
            -nic none -display none -serial stdio -kernel "$IMG" 2>/dev/null \
            | tr -d '\r' | sed -n "/> $xrcmd/,/ACPI soft-off\./p" > "$DIR/build-x86emu/r-$xrcmd.q"
        printf "$xrcmd\npoweroff\n" | timeout 300 "$XE" "$IMG" 0x400000 400000000 2>/dev/null \
            | tr -d '\r' | sed -n "/> $xrcmd/,/ACPI soft-off\./p" > "$DIR/build-x86emu/r-$xrcmd.e"
        if [ ! -s "$DIR/build-x86emu/r-$xrcmd.q" ]; then
            FAIL=$((FAIL+1)); echo "  FAIL: $xrcmd produced nothing under QEMU"
        elif cmp -s "$DIR/build-x86emu/r-$xrcmd.q" "$DIR/build-x86emu/r-$xrcmd.e"; then
            PASS=$((PASS+1)); echo "  PASS: $xrcmd is byte-identical to QEMU under x86emu"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $xrcmd diverges between QEMU and x86emu"
            diff "$DIR/build-x86emu/r-$xrcmd.q" "$DIR/build-x86emu/r-$xrcmd.e" 2>&1 \
                | sed 's/^/        /' | head -10
        fi
    done
    # AND THE RING IS REPORTED, not merely survived. This is the row a
    # one-privilege-level emulator fails while every byte-identity row above it
    # could still pass on a kernel that never checked.
    if grep -q 'ring3fast user : 2' "$DIR/build-x86emu/r-ring3fast.e"; then
        PASS=$((PASS+1)); echo "  PASS: and the emulated CPU reports the calls as ring 3"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: x86emu did not report ring-3 syscalls as user calls"
        sed 's/^/        /' "$DIR/build-x86emu/r-ring3fast.e" | head -6
    fi
    # AND THE RING IS ENFORCED ON I/O, which is the half a CPL without checks
    # does not have. `ring3fault gp` runs `out dx, al` from ring 3.
    #
    # THIS ROW CANNOT BE A PARITY ROW, and that is the honest shape of it: QEMU
    # raises #GP and ApexRift kills the program; this machine has no exception
    # delivery, so it HALTS and names the reason. Asserting on the stop is the
    # only thing that can be asserted, and it is worth asserting because the
    # alternative outcome is silent -- before the check existed the run stopped
    # on "unmodelled port", which was LUCK: that port happens not to be
    # modelled, and an `out` to the UART would have SUCCEEDED from ring 3. A
    # capability answered wrongly is worse than a stop.
    printf 'ring3fault gp\npoweroff\n' | timeout 300 "$XE" "$IMG" 0x400000 400000000 \
        >/dev/null 2>"$DIR/build-x86emu/gp.err"
    if grep -q 'a privileged instruction at CPL 3' "$DIR/build-x86emu/gp.err"; then
        PASS=$((PASS+1)); echo "  PASS: and a ring-3 port write is refused as privileged, not as an unknown port"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: x86emu did not refuse a ring-3 port write on privilege"
        tail -3 "$DIR/build-x86emu/gp.err" | sed 's/^/        /'
    fi
    if grep -q 'the guest powered the machine off' "$DIR/build-x86emu/ke.err"; then
        PASS=$((PASS+1)); echo "  PASS: and the stop is reported as a power-off, not a fault"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the emulator did not report an orderly shutdown"
        tail -2 "$DIR/build-x86emu/ke.err" | sed 's/^/        /'
    fi

    # INTERRUPTS, AGAINST QEMU. The timer witness prints counts the PIC, the
    # PIT, IDT delivery, the STI shadow and a waiting `hlt` each have to get
    # right; see docs/EMULATOR.md for what each wrong model prints instead.
    # It powers off through ACPI, so neither run waits for a timeout.
    timeout 60 qemu-system-x86_64 -no-reboot -m 64 -display none -serial stdio \
        -kernel "$DIR/build-x86emu/t.img" 2>/dev/null | tr -d '\r' > "$DIR/build-x86emu/tq.out"
    timeout 120 "$XE" "$DIR/build-x86emu/t.img" 0x400000 2000000000 \
        2>"$DIR/build-x86emu/te.err" | tr -d '\r' > "$DIR/build-x86emu/te.out"
    if cmp -s "$DIR/build-x86emu/tq.out" "$DIR/build-x86emu/te.out" \
       && grep -q '^nested=0$' "$DIR/build-x86emu/tq.out" && grep -q '^done$' "$DIR/build-x86emu/tq.out"; then
        PASS=$((PASS+1)); echo "  PASS: timer interrupts: the witness is byte-identical to QEMU's"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: timer interrupts: x86emu disagrees with QEMU"
        diff "$DIR/build-x86emu/tq.out" "$DIR/build-x86emu/te.out" 2>&1 | sed 's/^/        /' | head -12
    fi
    # AND THE REAL KERNEL'S CLOCK MOVES, identically on every run. Under the
    # model before interrupts `uptime` was 0.00 forever; a host-clock model
    # would move and differ run to run. Both are wrong answers.
    XKUP='uptime\nhelp\nhelp\nhelp\nhelp\nhelp\nhelp\nuptime\npoweroff\n'
    XU1="$(printf "$XKUP" | timeout 120 "$XE" "$IMG" 0x400000 200000000 2>/dev/null | tr -d '\r' | grep -a '^uptime:' | tail -1)"
    XU2="$(printf "$XKUP" | timeout 120 "$XE" "$IMG" 0x400000 200000000 2>/dev/null | tr -d '\r' | grep -a '^uptime:' | tail -1)"
    if [ -n "$XU1" ] && [ "$XU1" = "$XU2" ] && ! printf '%s' "$XU1" | grep -q 'uptime: 0.00 '; then
        PASS=$((PASS+1)); echo "  PASS: the emulated kernel ticks, deterministically ($XU1)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the emulated kernel's clock: '$XU1' then '$XU2'"
    fi

    # THE NETWORK PATH, through our own card. `--nic` puts an e1000 where QEMU's
    # default -nic puts one, with a gateway that answers ARP and ICMP echo for
    # 10.0.2.2 and nothing else; the session runs `arp` and `ping` through the
    # guest's driver, ARP cache, IP and ICMP. Compared with QEMU's, except the
    # round-trip time: QEMU's first ping reports 10 ms or 0 ms depending on its
    # own scheduling, and this machine's clock says 0 every time. And both end at
    # the soft-off line: QEMU sometimes lets the guest print a few more bytes
    # after the ACPI write before it exits, and the emulator stops at the write.
    XNSCRIPT='arp 10.0.2.2\nping 10.0.2.2 3\nuname\npoweroff\n'
    printf "\n$XNSCRIPT" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 \
        -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/time=[0-9]* ms/time=N ms/; /ACPI soft-off\./q' > "$DIR/build-x86emu/nq.out"
    printf "$XNSCRIPT" | timeout 300 "$XE" --nic "$IMG" 0x400000 400000000 2>/dev/null \
        | tr -d '\r' | sed 's/time=[0-9]* ms/time=N ms/; /ACPI soft-off\./q' > "$DIR/build-x86emu/ne.out"
    if cmp -s "$DIR/build-x86emu/nq.out" "$DIR/build-x86emu/ne.out" \
       && grep -q '3 sent, 3 received, 0% loss' "$DIR/build-x86emu/ne.out" \
       && grep -qF 'arp: 10.0.2.2 is at 52:55:0a:00:02:02 (64 bytes)' "$DIR/build-x86emu/ne.out"; then
        PASS=$((PASS+1)); echo "  PASS: arp and ping through the emulated e1000 match QEMU's session"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the emulated e1000 session differs from QEMU's"
        diff "$DIR/build-x86emu/nq.out" "$DIR/build-x86emu/ne.out" 2>&1 | sed 's/^/        /' | head -12
    fi

    # THE SECOND CONSOLE. putc writes every character to the VGA text buffer as
    # well as the UART, so a session leaves a screen at 0xB8000 that no serial
    # transcript checks. QEMU's copy is taken with the monitor's pmemsave once
    # the session has visibly finished; the emulator's with --vga when it stops.
    # All 4000 bytes, attributes included. And the screen must hold the session,
    # or two blank buffers would compare equal.
    XVM="$(mktemp -u /tmp/apex_vgamon_XXXX)"
    rm -f "$DIR/build-x86emu/qvga.bin" "$DIR/build-x86emu/evga.bin"
    ( sleep 3; printf '\nuname\nversion\n'; sleep 40 ) | timeout 60 qemu-system-x86_64 -no-reboot -m 512 -nic none \
        -display none -serial stdio -monitor "unix:$XVM,server,nowait" -kernel "$IMG" \
        > "$DIR/build-x86emu/qvga.txt" 2>/dev/null &
    XVQ=$!
    for _i in $(seq 1 200); do grep -aq 'firmware multiboot' "$DIR/build-x86emu/qvga.txt" 2>/dev/null && break; sleep 0.2; done
    sleep 1
    python3 - "$XVM" "$DIR/build-x86emu/qvga.bin" <<'VGAEOF' >/dev/null 2>&1 || true
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1]); time.sleep(0.5); s.recv(4096)
s.sendall(('pmemsave 0xb8000 4000 "%s"\n' % sys.argv[2]).encode())
for _ in range(40):
    time.sleep(0.1)
    try:
        import os
        if os.path.getsize(sys.argv[2]) == 4000: break
    except OSError:
        pass
s.sendall(b"quit\n"); time.sleep(0.3)
VGAEOF
    kill "$XVQ" 2>/dev/null; wait "$XVQ" 2>/dev/null
    rm -f "$XVM"
    printf '\nuname\nversion\n' | timeout 120 "$XE" --screen --vga "$DIR/build-x86emu/evga.bin" "$IMG" 0x400000 30000000 \
        >/dev/null 2>"$DIR/build-x86emu/evga.err"
    if cmp -s "$DIR/build-x86emu/qvga.bin" "$DIR/build-x86emu/evga.bin" \
       && grep -q '^firmware multiboot' "$DIR/build-x86emu/evga.err"; then
        PASS=$((PASS+1)); echo "  PASS: the VGA text screen is byte-identical to QEMU's (4000 bytes)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the VGA text screen differs from QEMU's"
        cmp -l "$DIR/build-x86emu/qvga.bin" "$DIR/build-x86emu/evga.bin" 2>&1 | head -4 | sed 's/^/        /'
    fi

    # THE DISCIPLINE ROW. An unknown opcode must STOP the machine and name it --
    # never skip, never guess. Everything above keeps passing for an interpreter
    # that silently executes nothing, and only this notices.
    "$XE" --devlog "$DIR/build-x86emu/u.img" 0x400000 500000 \
        >"$DIR/build-x86emu/unk.out" 2>"$DIR/build-x86emu/unk.err"
    XURC=$?
    if [ "$XURC" -ne 0 ]; then
        PASS=$((PASS+1)); echo "  PASS: an unmodelled instruction fails the run"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: an unmodelled instruction was skipped and the run passed"
    fi
    # NAMED ON THE LINE EVERYBODY READS. It used to be named only under
    # --devlog, which meant the last line said "unknown opcode" and left the
    # reader to turn a flag on and run it again. A stop should explain itself.
    if grep -q 'unknown opcode 0x00000000000000cc first seen at' "$DIR/build-x86emu/unk.err"; then
        PASS=$((PASS+1)); echo "  PASS: and it names the opcode and where, without a flag"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the stop did not name the opcode"
        sed 's/^/        /' "$DIR/build-x86emu/unk.err" | tail -4
    fi
    # --- the trace ring -----------------------------------------------------
    #
    # A serial log tells you the guest stopped; it cannot tell you how it got
    # there, and that gap is the reason this emulator exists at all. `--trace`
    # keeps the last 256 instructions and prints them on ANY stop, oldest first,
    # so a fault arrives with the path that led to it rather than only its
    # coordinates.
    "$XE" --trace "$DIR/build-x86emu/u.img" 0x400000 500000 \
        >"$DIR/build-x86emu/tr.out" 2>"$DIR/build-x86emu/tr.err"
    if cmp -s "$DIR/build-x86emu/unk.out" "$DIR/build-x86emu/tr.out"; then
        PASS=$((PASS+1)); echo "  PASS: --trace leaves the guest transcript byte-identical"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: --trace changed the guest transcript"
    fi
    if grep -q 'instructions, oldest first' "$DIR/build-x86emu/tr.err"; then
        PASS=$((PASS+1)); echo "  PASS: a stop comes with the path that led to it"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: --trace printed no path"
        tail -3 "$DIR/build-x86emu/tr.err" | sed 's/^/        /'
    fi
    # THE LAST TRACED ADDRESS MUST BE THE ONE THAT STOPPED IT. A ring that
    # printed the first 256 instructions instead of the last would be a
    # perfectly plausible log of somewhere else entirely.
    XTLAST=$(grep -oE '^  0x[0-9a-f]+' "$DIR/build-x86emu/tr.err" | tail -1 | tr -d ' ')
    if grep -q "unknown opcode 0x[0-9a-f]* first seen at $XTLAST" "$DIR/build-x86emu/tr.err"; then
        PASS=$((PASS+1)); echo "  PASS: and the last instruction traced is the one that stopped it"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the trace does not end where the machine did (last was $XTLAST)"
        grep -E 'unknown 0F|^  0x' "$DIR/build-x86emu/tr.err" | tail -3 | sed 's/^/        /'
    fi
    # THE PATH IS NOT PRINTED UNLESS ASKED FOR -- and that is exactly what this
    # row checks, no more. The RECORDING is guarded separately and its guard is
    # a PERFORMANCE property: three words per instruction is the difference
    # between running a kernel in a second and not. Measured, a mutation that
    # recorded unconditionally changed no result here, because the dump is
    # guarded too. Timing it in a gate would be flaky, so the guard on recording
    # is stated in tools/x86emu.kr and not asserted.
    if ! grep -q 'instructions, oldest first' "$DIR/build-x86emu/unk.err"; then
        PASS=$((PASS+1)); echo "  PASS: and the path is not printed unless asked for"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the trace was printed without --trace"
    fi

    # WHAT IT PRINTED BEFORE THE STOP MUST STILL BE THERE, and what comes after
    # must not. A stop that discarded the transcript would hide how far the
    # guest got, which is the one thing this emulator exists to show.
    if grep -q '^before$' "$DIR/build-x86emu/unk.out" && ! grep -q '^after$' "$DIR/build-x86emu/unk.out"; then
        PASS=$((PASS+1)); echo "  PASS: the transcript stops exactly where the machine did"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the transcript does not match where the machine stopped"
        sed 's/^/        /' "$DIR/build-x86emu/unk.out" | head -4
    fi

    # --- virtio-blk: a real disk, and the same filesystem session under both ----
    #
    # x86emu modelled an EMPTY PCI bus, so every storage test in this tree ran
    # only under QEMU. tools/x86emu.kr now presents the transitional
    # virtio-blk-pci at 00:04.0 that QEMU's `-drive if=virtio` gives, backed by
    # --disk, so the filesystem the guest builds on it is comparable byte for
    # byte. A blank volume is auto-formatted at boot; `write` creates and fills a
    # file (block WRITES down the virtqueue), `cat` reads it back (block READS),
    # `ls` walks the directory, and `mem` reports the device's own capacity
    # (volume=16MiB, not the ramdisk default). Each engine gets its OWN fresh
    # copy of the same blank image, so identical sessions leave identical bytes.
    XDQ="$(mktemp -u /tmp/apex_xdq_XXXX.raw)"
    XDE="$(mktemp -u /tmp/apex_xde_XXXX.raw)"
    qemu-img create -f raw "$XDQ" 16M >/dev/null 2>&1
    qemu-img create -f raw "$XDE" 16M >/dev/null 2>&1
    XDSCRIPT='write /hello virtioblkworks\ncat /hello\nls /\nmem\npoweroff\n'
    printf "\n$XDSCRIPT" | timeout 200 qemu-system-x86_64 -no-reboot -m 512 -nic none \
        -drive "if=virtio,format=raw,file=$XDQ" -display none -serial stdio -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' > "$DIR/build-x86emu/dq.out"
    printf "$XDSCRIPT" | timeout 300 "$XE" --disk "$XDE" "$IMG" 0x400000 300000000 2>/dev/null \
        | tr -d '\r' > "$DIR/build-x86emu/de.out"
    if cmp -s "$DIR/build-x86emu/dq.out" "$DIR/build-x86emu/de.out" \
       && grep -q '^virtioblkworks$' "$DIR/build-x86emu/de.out" \
       && grep -q 'volume=16MiB' "$DIR/build-x86emu/de.out"; then
        PASS=$((PASS+1)); echo "  PASS: a virtio-blk filesystem session is byte-identical to QEMU ($(wc -c < "$DIR/build-x86emu/dq.out") bytes)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the virtio-blk session differs from QEMU"
        diff "$DIR/build-x86emu/dq.out" "$DIR/build-x86emu/de.out" 2>&1 | sed 's/^/        /' | head -12
    fi

    # PERSISTENCE, AS ITS OWN ROW. The row above would pass even if the disk were
    # a write-back cache discarded at exit: the file it wrote and the file it read
    # belong to one run. This writes in ONE emulator run and reads in a SECOND
    # against the same --disk file, so a model that only held the data in RAM
    # comes back EMPTY on the reboot -- the "flush that does not flush" the
    # driver's flush path exists to catch. It is also what makes the WRITE path
    # non-vacuous: a fresh kernel that shares nothing but the file cannot read
    # back a write that never landed.
    XDP="$(mktemp -u /tmp/apex_xdp_XXXX.raw)"
    qemu-img create -f raw "$XDP" 16M >/dev/null 2>&1
    printf 'write /keep survivesreboot\npoweroff\n' | timeout 200 "$XE" --disk "$XDP" "$IMG" 0x400000 300000000 >/dev/null 2>&1
    XDPR="$(printf 'cat /keep\npoweroff\n' | timeout 200 "$XE" --disk "$XDP" "$IMG" 0x400000 300000000 2>/dev/null | tr -d '\r' | grep -a '^survivesreboot$')"
    if [ -n "$XDPR" ]; then
        PASS=$((PASS+1)); echo "  PASS: a file written to the disk survives a reboot (flush persists to the file)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the disk did not persist across a reboot"
    fi
    rm -f "$XDQ" "$XDE" "$XDP"

    # --- ramfb: a real framebuffer over fw_cfg, and its bring-up byte for byte -
    #
    # The block device let the guest keep state; ramfb lets it DRAW. x86emu now
    # models QEMU's ramfb: the guest finds etc/ramfb in the fw_cfg directory and
    # writes a big-endian RAMFBCfg over the fw_cfg DMA channel (--fb turns the
    # device on, the way `-device ramfb` does for QEMU). The witness brings it up,
    # draws a coordinate-derived pattern INTO the framebuffer, and prints whether
    # init succeeded (ramfb=1), an FNV of the pixels, and the geometry. The
    # checksum is over the framebuffer memory, so it is the hash of a blank buffer
    # if nothing was configured -- which is why a byte-identical transcript is the
    # whole functional proof and no memory dump is needed. Both power off at the
    # end, so QEMU exits at once rather than idling on hlt.
    XR="$DIR/build-x86emu/ramfb.img"
    timeout 60 qemu-system-x86_64 -no-reboot -m 64 -device ramfb -vga none -display none \
        -serial stdio -kernel "$XR" 2>/dev/null | tr -d '\r' > "$DIR/build-x86emu/rfq.out"
    "$XE" --fb "$DIR/build-x86emu/rfe.bin" "$XR" 0x400000 60000000 2>/dev/null | tr -d '\r' > "$DIR/build-x86emu/rfe.out"
    if cmp -s "$DIR/build-x86emu/rfq.out" "$DIR/build-x86emu/rfe.out" && grep -q '^ramfb=1$' "$DIR/build-x86emu/rfe.out"; then
        PASS=$((PASS+1)); echo "  PASS: the ramfb bring-up is byte-identical to QEMU (fw_cfg DMA + a drawn pattern)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the ramfb bring-up differs from QEMU"
        diff "$DIR/build-x86emu/rfq.out" "$DIR/build-x86emu/rfe.out" 2>&1 | sed 's/^/        /' | head -10
    fi
    # THE ADDRESS THE GUEST SENT. The transcript above proves the device answered
    # and the pixels are right, but the guest draws to its OWN fixed address, so it
    # would pass even if the emulator parsed the config's address wrong. --devlog
    # prints what the model actually took out of the 28-byte big-endian RAMFBCfg,
    # which is where a byte-order or offset mistake would show.
    if "$XE" --devlog --fb "$DIR/build-x86emu/rfe.bin" "$XR" 0x400000 60000000 2>&1 >/dev/null \
       | grep -q 'ramfb: configured 256x128 stride 1024 at 0x0000000001000000'; then
        PASS=$((PASS+1)); echo "  PASS: the emulator parsed the RAMFBCfg address and geometry from the DMA write"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the emulator misparsed the ramfb config"
    fi
    # NON-VACUOUS: without --fb the device is absent, the DMA write has nowhere to
    # go, ramfb_init returns 0, and the witness says so. If this printed ramfb=1
    # the rows above would be testing nothing.
    if "$XE" "$XR" 0x400000 60000000 2>/dev/null | grep -q '^ramfb=0$'; then
        PASS=$((PASS+1)); echo "  PASS: without --fb there is no framebuffer (the device is load-bearing)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: ramfb reported present without --fb"
    fi
fi

# --- upload / runup -----------------------------------------------------------
#
# A FILE INTO RAM OVER THE CONSOLE, AND THEN RUN IT. `import` needs the host to
# have handed the file to QEMU through fw_cfg BEFORE the machine booted, and
# `get` needs a network; this needs neither, which is what you have left when
# the filesystem or the network is the thing being debugged. begonia has had the
# pair since its kexec work and x86_64 had not.
#
# THE CHECKSUM IS THE ROW. A length that matches proves only that the right
# NUMBER of bytes arrived -- and the first thing this path had to get right is
# that a NUL is not a missing byte, which serial_poll cannot express. An FNV-1a
# computed on the host and reproduced by the guest is the only assertion that
# separates "1259088 bytes" from "1259088 correct bytes".
echo "=== upload + runup ==="
mkdir -p "$DIR/build-upload"
UPBLOB="$DIR/build-upload/blob.bin"
# DELIBERATELY FULL OF ZEROES as well as random bytes: a run of NULs is exactly
# what a raw serial read confuses with an empty UART, and an ARX container is
# mostly zeroes. A purely random blob would almost never contain a long one.
#
# AND DELIBERATELY 2.5 MiB, which is the second thing this row buys. The stall
# deadline is six seconds (600 ticks at 100 Hz) measured FROM THE LAST BYTE, and
# the console moves about 300 KB/s -- so any transfer past roughly 1.8 MiB
# outlasts it and only completes because the deadline resets on progress. A
# small blob cannot tell the two apart: measured, a 6 KiB row passed unchanged
# with the reset deleted. This one takes about nine seconds and is the only
# thing in the suite that fails when it goes.
head -c 1048576 /dev/urandom > "$UPBLOB"
head -c 524288 /dev/zero >> "$UPBLOB"
head -c 1048576 /dev/urandom >> "$UPBLOB"
UPLEN=$(stat -c%s "$UPBLOB")
UPFNV="$(python3 "$DIR/tools/fnv.py" < "$UPBLOB")"
UPOUT="$({ printf '\nupload %x\n' "$UPLEN"; cat "$UPBLOB"; printf '\nmemclaim\ndiag\nrunup\nupload 0\nupload 20000000\npoweroff\n'; } \
    | timeout 180 qemu-system-x86_64 -m 1024 -display none -serial stdio \
      -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
upcheck() {
    if printf '%s' "$UPOUT" | grep -qF "$2"; then PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1  (missing: '$2')"
        printf '%s' "$UPOUT" | grep -a 'upload\|runup' | sed 's/^/        /' | head -8
    fi
}
upcheck "upload: it announces before it reads"  "upload: receiving 0x00280000 bytes"
upcheck "upload: every byte arrives, NULs included" "upload: received 0x00280000 fnv1a 0x$UPFNV"
# THE BUFFER IS IN THE AUDIT, not merely at an address somebody picked. That is
# what stops the next fixed region from being placed on top of it.
# THE BUFFER IS ALLOCATED, NOT PINNED, and `memclaim` is the reason. The first
# version pinned it at 0x4000000 -- a number read off this very audit on a 1 GiB
# machine, where the heap starts at 0x11600000. THE HEAP MOVES WITH RAM SIZE: on
# this session it starts at 0x3600000, and the audit reported the collision on
# the next run. A staging buffer needs no fixed address; the trampoline, the
# handoff block and the log do, which is why they have one. So the assertion is
# that the audit stays CLEAN with an upload live -- and the buffer is reported
# by `diag`, where a live figure belongs.
upcheck "upload: diag reports what is held"       "bytes held        2621440"
upcheck "upload: and it collides with nothing"    "no overlaps"
upcheck "upload: a zero length is refused"        "length must be non-zero"
upcheck "upload: and one past the cap is refused" "too big; the cap is"
# runup runs LAST here and the buffer holds a random blob, so it must refuse it
# rather than jump into noise. `run` proves the loader works; this proves the
# loader is still the thing deciding.
if printf '%s' "$UPOUT" | grep -qE "runup: (exit=|.*E1[0-9][0-9])"; then
    PASS=$((PASS+1)); echo "  PASS: upload: runup puts the blob through the ARX loader"
else
    FAIL=$((FAIL+1)); echo "  FAIL: upload: runup did not report a loader verdict"
    printf '%s' "$UPOUT" | grep -a 'runup' | sed 's/^/        /' | head -4
fi

# AND A REAL PROGRAM, uploaded and run at ring 3 with its arguments. The blob
# above proves the transfer; this proves the thing the transfer is for.
if [ -r "$DIR/build-argv/argvdemo.arx" ]; then
    AVLEN=$(stat -c%s "$DIR/build-argv/argvdemo.arx")
    # THEN A THREE-BYTE UPLOAD WHOSE CHECKSUM STARTS WITH ZEROS. "baa" hashes to
    # 0x0039231913392937. The big row above uses a random blob, so it only
    # catches a checksum printed without its leading zeros one run in sixteen,
    # which is how that bug hid as a flake until Task 4 round 1's gate hit it.
    # This one catches it every run.
    UP2="$({ printf '\nupload %x\n' "$AVLEN"; cat "$DIR/build-argv/argvdemo.arx"; printf '\nrunup alpha beta\nupload 3\n'; printf 'baa'; printf '\npoweroff\n'; } \
        | timeout 120 qemu-system-x86_64 -m 1024 -display none -serial stdio \
          -kernel "$IMG" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    if printf '%s' "$UP2" | grep -qF "argv[2] = beta"; then
        PASS=$((PASS+1)); echo "  PASS: upload: an uploaded program runs with its arguments"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: upload: the uploaded program did not run"
        printf '%s' "$UP2" | grep -a 'upload\|runup\|argv' | sed 's/^/        /' | head -8
    fi
    if printf '%s' "$UP2" | grep -qF "runup: exit=0"; then
        PASS=$((PASS+1)); echo "  PASS: upload: and reports its exit status"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: upload: no exit status from the uploaded program"
    fi
    if printf '%s' "$UP2" | grep -qxF "upload: received 0x00000003 fnv1a 0x0039231913392937"; then
        PASS=$((PASS+1)); echo "  PASS: upload: a checksum keeps its leading zeros"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: upload: the checksum of 'baa' did not print as 0x0039231913392937"
        printf '%s' "$UP2" | grep -a 'upload: received' | sed 's/^/        /' | head -3
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: upload: build-argv/argvdemo.arx is missing, so nothing was run"
fi

# --- ApexRift as the ARSH client, against a Linux peer -------------------------
#
# THIS IS THE ROW THE WHOLE PROTOCOL WAS BUILT FOR. Everything above runs ARSH on
# one machine: inside the kernel image, or between two Linux processes. Here the
# guest's OWN TCP stack, its OWN X25519, its OWN Ed25519 and its OWN
# ChaCha20-Poly1305 complete a handshake with a peer that shares nothing but the
# protocol source, and then RUN A PROGRAM ON IT -- stdout back on the guest's
# console, stderr marked separately, the exit status reported as its own.
#
# Both ends print the exchange hash, so a disagreement about any field in the
# transcript shows up as two different session ids rather than as "decryption
# failed" three layers later.
#
# HERMETIC, the same way the HTTP rows are: guestfwd runs a command per
# connection and pipes the stream to it, so the peer is local, fixed, and holds a
# host key generated seconds earlier. No key is committed and none is reused.
# TWO peers, because the second proves the direction table: an ECHO server must
# refuse an EXEC rather than answer it with the command echoed back.
echo "=== ARSH: the guest runs a command on a Linux peer ==="
mkdir -p "$DIR/build-net"
ARSHBIN="$DIR/build-net/arshcli"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
        "$DIR/tools/arshcli.kr" -o "$ARSHBIN" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: the protocol source builds for Linux too"
else
    FAIL=$((FAIL+1)); echo "  FAIL: tools/arshcli.kr does not compile for a hosted target"
fi
ARSHKEYS="$("$ARSHBIN" keygen)"
ARSHSK=$(printf '%s\n' "$ARSHKEYS" | sed -n 's/^sk //p')
ARSHPK=$(printf '%s\n' "$ARSHKEYS" | sed -n 's/^pk //p')
# ONE HEX DIGIT DIFFERENT, and the change has to be one-way. This was
# `sed 's/^0/1/; s/^[1-9a-f]/0/'`, under which a key beginning with 0 became 1
# and then went straight back to 0 -- an unperturbed key one run in sixteen,
# which would have made the pin row pass by accident.
ARSHBAD="${ARSHPK%?}"
case "${ARSHPK#"${ARSHPK%?}"}" in
    0) ARSHBAD="${ARSHBAD}1" ;;
    *) ARSHBAD="${ARSHBAD}0" ;;
esac
ARSHLOG="$DIR/build-net/arsh_peer.log"; rm -f "$ARSHLOG"
ARSHELOG="$DIR/build-net/arsh_echo.log"; rm -f "$ARSHELOG"
ARSHHLOG="$DIR/build-net/arsh_hostile.log"; rm -f "$ARSHHLOG"
cat > "$DIR/build-net/arsh_peer.sh" <<PEEREOF
#!/bin/bash
# Diagnostics to a file, because in these modes fd 1 IS the encrypted wire.
exec 2>>"$ARSHLOG"
exec "$ARSHBIN" shell "$ARSHSK"
PEEREOF
cat > "$DIR/build-net/arsh_echo.sh" <<PEEREOF
#!/bin/bash
exec 2>>"$ARSHELOG"
exec "$ARSHBIN" stdio "$ARSHSK"
PEEREOF
# A THIRD PEER THAT BREAKS THE RULE ON PURPOSE. `arsh_ch_allowed` refuses EXEC
# from a server, and no correct peer ever sends one -- so that check was
# unreachable from every row in this file, and deleting it changed no result.
# This peer reaches it. It handshakes honestly: the question is what the guest
# does with an AUTHENTICATED record it should never have been sent.
cat > "$DIR/build-net/arsh_hostile.sh" <<PEEREOF
#!/bin/bash
exec 2>>"$ARSHHLOG"
exec "$ARSHBIN" hostile-exec "$ARSHSK"
PEEREOF
chmod +x "$DIR/build-net/arsh_peer.sh" "$DIR/build-net/arsh_echo.sh" "$DIR/build-net/arsh_hostile.sh"
# THE LAST BLOCK IS AN INTERACTIVE SESSION. `arsh <ip> <port> <key>` with no
# command asks for a TERMINAL, and everything after it is typed AT THE REMOTE
# SHELL rather than at ApexRift's, until `exit`.
#
# Note what is NOT grepped for below: anything the session types. A pty echoes
# its input, so every keystroke comes back in this capture, and a row matching
# a string its own command contained would be matching its own typing. That
# exact mistake passed with the controlling terminal removed until it was
# caught -- see tools/arsh-loopback.sh.
ARSHOUT2="$(printf '\narsh 10.0.2.100 9000 %s uname -sm\narsh 10.0.2.100 9000 %s exit 7\narsh 10.0.2.100 9000 %s ls /definitely-not-here-9f2a\narsh 10.0.2.100 9000 %s uname\narsh 10.0.2.101 9000 %s uname\narsh 10.0.2.102 9000 %s uname\narsh 10.0.2.100 9000 abc cmd\narsh 10.0.2.100\narsh 10.0.2.100 9000 %s\ntty\nstty size\necho $((6*7))\nprintf "\\033[1;32mGREEN\\033[0m and \\033[31mRED\\033[0m\\n"\nprintf "\\033]0;title\\007after-the-title\\n"\nexit\npoweroff\n' \
        "$ARSHPK" "$ARSHPK" "$ARSHPK" "$ARSHBAD" "$ARSHPK" "$ARSHPK" "$ARSHPK" \
    | timeout 180 qemu-system-x86_64 -m 1024 -display none -serial stdio \
      -netdev "user,id=n0,guestfwd=tcp:10.0.2.100:9000-cmd:$DIR/build-net/arsh_peer.sh,guestfwd=tcp:10.0.2.101:9000-cmd:$DIR/build-net/arsh_echo.sh,guestfwd=tcp:10.0.2.102:9000-cmd:$DIR/build-net/arsh_hostile.sh" \
      -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
arshcheck() {
    if printf '%s' "$ARSHOUT2" | grep -qF "$2"; then
        PASS=$((PASS+1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1"
        printf '%s' "$ARSHOUT2" | grep -a 'arsh\|stderr\|Linux' | sed 's/^/        /' | head -10
    fi
}
# THE PROGRAM ACTUALLY RAN. `uname -sm` is answered by the HOST kernel, so this
# string cannot come from anywhere inside the guest.
arshcheck "a program runs on the peer and its output comes back" "Linux x86_64"
arshcheck "a successful command reports exit 0"  "arsh: exit 0"
arshcheck "the exit status is the program's own" "arsh: exit 7"
# STDERR IS MARKED, not merged. A diagnostic read as output is how a failed
# command looks like a successful one that printed something odd.
arshcheck "stderr arrives on its own opcode"     "[stderr] "
arshcheck "and it is the program's real stderr"  "definitely-not-here-9f2a"
arshcheck "a host key that is not the pin is refused" "arsh: the host key is not the pinned one (E319)"
arshcheck "the key that answered is named, not guessed at" "  peer offered $ARSHPK"
# THE DIRECTION TABLE, from the guest's side: the echo peer holds the same host
# key and runs nothing, so it refuses the EXEC and drops the session without a
# CLOSE record -- which the guest must report as a cut session rather than as a
# command that produced no output.
arshcheck "an echo peer refuses to run anything" "arsh: the ARSH session was cut, not closed (E323)"
# THE DIRECTION RULE IS ENFORCED, NOT DOCUMENTED. A guest that acted on an EXEC
# from a server would run whatever the far end asked it to.
arshcheck "an EXEC from a server is refused" "arsh: an unknown ARSH channel opcode (E326)"
arshcheck "a key that is not 64 hex digits is a usage error" "  the host key is 64 hex digits"
arshcheck "a missing argument is a usage error"  "usage: arsh <ip> <port> <host-key-hex> [command] (E140)"

# --- the interactive session --------------------------------------------------
#
# A REAL TERMINAL, ASKED FOR BY THE GUEST AND CREATED BY THE PEER. Without one
# `sh -i` refuses to be interactive: no prompt, no echo, no job control, so an
# operator sees nothing they type and nothing to type at.
arshcheck "the remote program's stdin is a terminal"  "/dev/pts/"
arshcheck "and the shell prompted on it"              "arsh$"
# THE SIZE IS ApexRift's OWN CONSOLE, 32 rows by 88 columns, sent as a WINCH
# record before the request so the pty is created with it. A fresh pty is 0x0,
# and a byte-swapped 32 would arrive as 8192.
arshcheck "the terminal has the guest's console size" "32 88"
# 42 IS THE ARITHMETIC, NOT THE COMMAND. `echo $((6*7))` echoes as written and
# prints as 42, so this row cannot be satisfied by the pty's echo of its own
# input -- and it is machine-independent, which `id -un` was not.
arshcheck "and commands typed into it run"            "42"
# ESCAPE SEQUENCES ARRIVE AND DO NOT LAND ON THE CONSOLE. `printf` emits real
# SGR codes; what must appear is the text between them, with no full stops where
# the escapes were. This is the end-to-end half of `ansitest` -- the unit rows
# prove the shapes, this proves the shapes are what a real shell sends.
arshcheck "colour codes are swallowed, not printed" "GREEN and RED"
arshcheck "and an OSC title does not reach the screen" "after-the-title"
arshcheck "the interactive session ends cleanly"      "arsh: exit 0"

# THE WITNESS. Two independent programs, one transcript.
GUESTSID=$(printf '%s' "$ARSHOUT2" | sed -n 's/^arsh: session //p' | head -1)
PEERSID=$(sed -n 's/^session //p' "$ARSHLOG" 2>/dev/null | head -1)
if [ -n "$GUESTSID" ] && [ "$GUESTSID" = "$PEERSID" ]; then
    PASS=$((PASS+1)); echo "  PASS: guest and peer derived the same session id"
else
    FAIL=$((FAIL+1)); echo "  FAIL: session ids differ -- guest [$GUESTSID], peer [$PEERSID]"
fi
if grep -q '^exec uname -sm$' "$ARSHLOG" 2>/dev/null; then
    PASS=$((PASS+1)); echo "  PASS: the peer opened the guest's EXEC record"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the peer never read the guest's command"
    sed 's/^/        /' "$ARSHLOG" 2>/dev/null | head -8
fi
if grep -q '^exit 7$' "$ARSHLOG" 2>/dev/null; then
    PASS=$((PASS+1)); echo "  PASS: the peer reaped the child and reported its status"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the peer did not report an exit status of 7"
    sed 's/^/        /' "$ARSHLOG" 2>/dev/null | head -8
fi
if grep -q '^exec-pty $' "$ARSHLOG" 2>/dev/null; then
    PASS=$((PASS+1)); echo "  PASS: the peer was asked for a terminal, not three pipes"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the guest never requested a pty"
    sed 's/^/        /' "$ARSHLOG" 2>/dev/null | head -12
fi
if grep -q '^sent an EXEC as the server$' "$ARSHHLOG" 2>/dev/null; then
    PASS=$((PASS+1)); echo "  PASS: the hostile peer really did send one"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the hostile peer never sent its EXEC, so nothing was tested"
    sed 's/^/        /' "$ARSHHLOG" 2>/dev/null | head -8
fi
if grep -q 'it runs nothing' "$ARSHELOG" 2>/dev/null; then
    PASS=$((PASS+1)); echo "  PASS: the echo peer refused the EXEC by name"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the echo peer did not refuse the EXEC"
    sed 's/^/        /' "$ARSHELOG" 2>/dev/null | head -8
fi
# The refused connection must NOT have produced a second agreed session on the
# shell peer: the guest walked away after checking the key.
if grep -q '^truncated$' "$ARSHLOG" 2>/dev/null; then
    PASS=$((PASS+1)); echo "  PASS: the wrong-pin connection left the peer with nothing"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the wrong-pin connection did not end where it should"
    sed 's/^/        /' "$ARSHLOG" 2>/dev/null | head -12
fi

echo "=== the PMIC thermal sensors: the two traps, pinned ==="
# boards/begonia/pwrap.kr converts an AUXADC count into Celsius using MediaTek's
# per-part eFuse trim. Two things in that conversion were got wrong on the way
# in, and both produced a NUMBER rather than an error, so neither would be
# caught by anything but a rule written down here.
TW="$DIR/.thermal"; rm -rf "$TW"; mkdir -p "$TW"
python3 - "$DIR/boards/begonia/pwrap.kr" > "$TW/out.txt" 2>&1 <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
# comments stripped, for the same reason the handset health reader strips them:
# a rule that matches its own explanation is not a rule.
bare = re.sub(r'//[^\n]*', '', src)

def fn(name):
    m = re.search(r'\nfn %s\(' % re.escape(name), bare)
    if not m: return ''
    i = m.start()
    depth = 0; j = bare.index('{', i)
    k = j
    while k < len(bare):
        if bare[k] == '{': depth += 1
        elif bare[k] == '}':
            depth -= 1
            if depth == 0: return bare[i:k+1]
        k += 1
    return ''

ok = 0; bad = 0
def say(cond, what):
    global ok, bad
    if cond: ok += 1; print("PASS " + what)
    else: bad += 1; print("FAIL " + what)

# TRAP 1: the vendor's NAMES disagree with its CODE about which trim point each
# sensor uses. mt6359vproc_get_hw_temp calls tsbuck2, which reads o_vts_3;
# vcore calls tsbuck1 and o_vts_2. Following the names puts VPROC's reading on
# VCORE's trim point -- a plausible temperature, wrong by however far the two
# sensors were trimmed apart, and wrong in a way nothing else would reveal.
v = fn('tempc_vts')
say('if i == 1 { return tcal_vts3 }' in v, 'vproc reads trim point o_vts_3, not o_vts_2')
say('if i == 2 { return tcal_vts2 }' in v, 'vcore reads trim point o_vts_2')
say('if i == 3 { return tcal_vts4 }' in v, 'vgpu reads trim point o_vts_4')
say('if i == 0 { return tcal_vts }' in v,  'the PMIC die reads the plain o_vts')

# The PMIC die and the three bucks have different factors, from the same source.
f = fn('tempc_factor')
say('return 1681' in f and 'return 1863' in f, 'the die factor is 1681 and the bucks 1863')

# TRAP 2: y_curr is MILLIVOLTS, not the raw count -- the vendor feeds its
# converter the result of iio_read_channel_PROCESSED, and only the parameter is
# named `ret`. Feeding it the count printed -469 C on real hardware.
m = fn('tempc_milli')
say('(raw * 1800) >> tempc_bits(i)' in m, 'the raw count is scaled to millivolts first')
say('uint64 fall = (1000000 * mv) / s2' in m, 'and it is the millivolt value that is divided')

# The four channels must not collide: same request register AND bit, or the same
# result register, would silently report one sensor as another.
ridx = fn('tempc_result_idx'); rbit = fn('tempc_rqst_bit'); rreg = fn('tempc_rqst_reg')
# The TABLE ENTRIES only: a bare `return (\d+)` also matches the 0 inside the
# 0xFFFF sentinel, which made this row fail on correct code the first time.
idxs = re.findall(r'if i ==\s*\d+\s*\{ return (\d+) \}', ridx)
bits = re.findall(r'if i ==\s*\d+\s*\{ return (\d+) \}', rbit)
say(len(idxs) == 4 and len(set(idxs)) == 4, 'the four sensors answer in four different registers')
say(len(bits) == 4, 'and each has its own request bit')
say(fn('tempc_result_reg').count('MT6359_AUXADC_ADC0 + (idx << 1)') == 1,
    'the result register is the base plus twice the result index')
# The die is the only one in RQST0; the three bucks live in RQST1.
say('if i == 0 { return MT6359_AUXADC_RQST0 }' in rreg and 'return MT6359_AUXADC_RQST1' in rreg,
    'only the die is requested through RQST0, the bucks through RQST1')

# The vendor's own fallback, reproduced rather than improved on, so an untrimmed
# handset reads the same here as under the vendor's kernel.
l = fn('tcal_load')
say('tcal_vts  = 1600' in l and 'tcal_degc = 50' in l, "an untrimmed part uses the vendor's constants")
say('if tcal_degc < 38 { tcal_degc = 53 }' in l and 'if tcal_degc > 60 { tcal_degc = 53 }' in l,
    'a degc_cali outside 38..60 is clamped the way the vendor clamps it')
print("COUNT %d %d" % (ok, bad))
PYEOF
TN=0
while IFS= read -r tl; do
    case "$tl" in
        "PASS "*) PASS=$((PASS+1)); TN=$((TN+1)); echo "  PASS: thermal: ${tl#PASS }" ;;
        "FAIL "*) FAIL=$((FAIL+1)); TN=$((TN+1)); echo "  FAIL: thermal: ${tl#FAIL }" ;;
        "COUNT "*) ;;
        *) FAIL=$((FAIL+1)); echo "  FAIL: the thermal reader said: $tl" ;;
    esac
done < "$TW/out.txt"
if [ "$TN" = "13" ]; then PASS=$((PASS+1)); echo "  PASS: all 13 thermal rules were evaluated"
else FAIL=$((FAIL+1)); echo "  FAIL: only $TN thermal rules were evaluated (want 13)"; fi
rm -rf "$TW"

# @@section arsh
APX_SEEN="$APX_SEEN arsh"
echo "=== arsh: the saved identity, the saved machines, and the version ==="
# tools/arshcfg.kr is what turns a sixty-character paste into `arsh`. The text
# format is gated first, on the host, with no filesystem; the rows after it
# drive the real binary against its own server, which is the only way to prove
# that a saved profile and a saved identity actually reach a connection.
#
# EVERY ROW BELOW POINTS XDG_CONFIG_HOME AT A SCRATCH DIRECTORY. Without that
# the suite would read -- and `arsh setup` would WRITE -- the identity key of
# whoever ran it. A test that can replace a developer's credentials is not one
# to have in a gate.
AW="$DIR/.arshcfg"; rm -rf "$AW"; mkdir -p "$AW"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/arshcfg_check.kr" -o "$AW/arshcfg_check" >/dev/null 2>&1; then
    if "$AW/arshcfg_check" > "$AW/cfg.txt" 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: arshcfg: $(tail -1 "$AW/cfg.txt")"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the arsh config parser is wrong"
        sed 's/^/        /' "$AW/cfg.txt" | head -8
    fi
    # DRIFT: the declared count, for the reason the vproc section gives.
    if grep -q '^arshcfg_check: 95/95 ok, 0 bad$' "$AW/cfg.txt"; then
        PASS=$((PASS+1)); echo "  PASS: arshcfg: all 95 assertions are still being made"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arshcfg assertion count drifted: $(tail -1 "$AW/cfg.txt")"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: arshcfg_check did not build"
    FAIL=$((FAIL+1)); echo "  FAIL: arshcfg assertion count unknown (no build)"
fi

# --- arsh discovery, the phone half, on the host (discovery spec Plan A) ------
# tools/disc_check.kr links the REAL net/udp.kr with the codec and the
# responder, and stubs only the layer below udp.kr. Probes enter through
# udp_handle with a real checksum, so the assertions exercise the service-port
# placement the kernel uses -- and a re-entrant probe during the send, the way
# arp_resolve's dispatch delivers one.
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/disc_check.kr" -o "$AW/disc_check" >/dev/null 2>&1; then
    if "$AW/disc_check" > "$AW/disc.txt" 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: discovery responder: $(tail -1 "$AW/disc.txt")"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the discovery responder is wrong"
        sed 's/^/        /' "$AW/disc.txt" | head -8
    fi
    if grep -q '^disc_check: 85/85 ok, 0 bad$' "$AW/disc.txt"; then
        PASS=$((PASS+1)); echo "  PASS: discovery responder: all 85 assertions are still being made"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: disc_check assertion count drifted: $(tail -1 "$AW/disc.txt")"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: tools/disc_check.kr did not build"
    FAIL=$((FAIL+1)); echo "  FAIL: disc_check assertion count unknown (no build)"
fi

# --- the begonia glue (discovery spec D2), from source --------------------------
# begonia is an arm64 image this gate cannot run, and the property is
# structural. In beg_asrv_poll, AFTER the server-started early-return block and
# right after arsh_srv_poll(): the responder is synced from the server's REAL
# state (running AND keyed -> enable with BEG_HL_HZ, else disable), then a
# pending reply is serviced INSIDE the loop-rate bracket -- sync before service,
# so a probe mailboxed in the pass the server went down is never answered. The
# service port is set once, right before the main loop; no stand-in command
# exists on the phone. `arsh-srv stop` only raises beg_asrv_stopped (stopping
# inside the arm would be undone by the session's own reply), and the stop is
# beg_asrv_poll's FIRST act: a stopped server is stopped, a never-started one
# returns before the one-shot's tried test (so beg_asrv_retry cannot start it),
# and a yielded socket is not resumed. Comments are stripped; identifiers are
# matched.
BGV="$(python3 -I - "$DIR/boards/begonia/begonia.kr" <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
bare = re.sub(r'//[^\n]*', '', src)
def fn(name):
    m = re.search(r'\nfn %s\(' % re.escape(name), bare)
    if not m: return ''
    j = bare.index('{', m.start()); d = 0; k = j
    while k < len(bare):
        if bare[k] == '{': d += 1
        elif bare[k] == '}':
            d -= 1
            if d == 0: return bare[m.start():k + 1]
        k += 1
    return ''
p = fn('beg_asrv_poll')
marks = [
    ('the server-started early return', 'if beg_asrv_started == 0 {\n'),
    ('arsh_srv_poll', 'uint64 pr = arsh_srv_poll()'),
    ('the running-and-keyed condition', 'if arsh_srv_running() != 0 && arsh_srv_key_set() != 0 {'),
    ('disc_enable(host key, BEG_HL_HZ)', 'disc_enable(arsh_srv_host_pk(), BEG_HL_HZ)'),
    ('the else disc_disable', '} else {\n        disc_disable()\n    }'),
    ('the pending test', 'if disc_pending() != 0 {'),
    ('the bracketed service', 'beg_rate_cmd_begin()  disc_service_poll()  beg_rate_cmd_end()'),
    ('the pr dispatch', 'if pr == 1 {'),
]
why = []
pos = []
for name, s in marks:
    i = p.find(s)
    if i < 0: why.append('missing: ' + name)
    pos.append(i)
if not why and pos != sorted(pos): why.append('out of order: ' + ' < '.join(n for n, _ in marks))
if bare.count('disc_service_poll()') != 1: why.append('disc_service_poll() appears %d times in begonia.kr (want 1)' % bare.count('disc_service_poll()'))
if not re.search(r'udp_set_service_port\(DISC_PORT\)\s*\n\s*while 1 \{', bare): why.append('udp_set_service_port(DISC_PORT) is not the statement before the main loop')
if 'disctest' in src: why.append('begonia.kr mentions the x86_64 stand-in')
# `arsh-srv stop` DEFERS: the arm raises the flag and returns, and stops
# nothing itself -- a stop inside the arm is undone by arsh_srv_reply_done when
# the command came over a session.
s = bare.find('if cstr_eq(p, "arsh-srv") != 0 && cstr_eq(rest, "stop") != 0 {')
e = bare.find('return 0', s) if s >= 0 else -1
if s < 0 or e < 0: why.append('missing: the arsh-srv stop arm')
else:
    arm = bare[s:e]
    if 'beg_asrv_stopped = 1' not in arm: why.append('arsh-srv stop does not raise beg_asrv_stopped')
    if 'arsh_srv_stop()' in arm: why.append('arsh-srv stop stops in the arm instead of deferring')
# ONE WRITER. The arm's `= 1` is the only assignment after the declaration:
# nothing (beg_asrv_retry, `arsh allow`, `arsh-keygen`) may clear a stop.
nw = len(re.findall(r'(?<!uint64 )\bbeg_asrv_stopped\s*=(?!=)', bare))
if nw != 1: why.append('beg_asrv_stopped is assigned %d times outside its declaration (want 1, the arm)' % nw)
# AND `arsh-srv` SAYS SO: `listening 0` alone reads the same as never started.
ss = bare.find('if cstr_eq(p, "arsh-srv") != 0 || (cstr_eq(p, "arsh-srv") != 0 && load8(rest) == 0) {')
se = bare.find('return 0', ss) if ss >= 0 else -1
if ss < 0 or se < 0: why.append('missing: the arsh-srv status arm')
elif 'beg_sh_dec("  stopped until reboot", beg_asrv_stopped)' not in bare[ss:se]: why.append('arsh-srv status does not print beg_asrv_stopped')
# beg_asrv_poll acts on it FIRST: stop a running server; a never-started one
# returns before the start block (stop-before-start, and beg_asrv_retry only
# clears beg_asrv_tried, which is read after this return); the yielded-socket
# resume happens only when NOT stopped.
STOP = ('if beg_asrv_stopped != 0 {\n'
        '        if arsh_srv_running() != 0 { arsh_srv_stop() }\n'
        '        if beg_asrv_started == 0 { return }\n'
        '    } else {\n'
        '        if arsh_srv_yielded() != 0 { arsh_srv_resume() }\n'
        '    }')
k = p.find(STOP)
if k < 0: why.append('missing: the stopped block (stop, never-started return, resume only when not stopped) in beg_asrv_poll')
elif p.find('if beg_asrv_started == 0 {\n') < k + len(STOP): why.append('the stopped block is not before the server-start block')
print('OK' if not why else '; '.join(why))
PYEOF
)"
if [ "$BGV" = OK ]; then
    PASS=$((PASS+1)); echo "  PASS: begonia: discovery follows the arsh server's state, serviced inside the rate bracket"
else
    FAIL=$((FAIL+1)); echo "  FAIL: begonia discovery glue: $BGV"
fi

# --- the build stamp ---------------------------------------------------------
#
# `arsh version` exists to answer "which build is this", and it can only answer
# it if the placeholder survives compilation and the patcher finds exactly one
# copy. Both halves are checked: unstamped first, then stamped.
ARSHB="$AW/arsh"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
          "$DIR/tools/arshcli.kr" -o "$ARSHB" >/dev/null 2>&1; then
    if "$ARSHB" version | head -1 | grep -q '^arsh unstamped'; then
        PASS=$((PASS+1)); echo "  PASS: arsh version reports 'unstamped' before it is stamped"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh version, unstamped: $("$ARSHB" version | head -1)"
    fi
    ARSHSZ=$(stat -c %s "$ARSHB")
    if python3 "$DIR/tools/stamp-image.py" "$ARSHB" "gate-arsh-d15ea5e" >/dev/null 2>&1; then
        PASS=$((PASS+1)); echo "  PASS: the arsh binary carries exactly one build-id placeholder"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: stamp-image could not stamp the arsh binary"
    fi
    if [ "$(stat -c %s "$ARSHB")" = "$ARSHSZ" ]; then
        PASS=$((PASS+1)); echo "  PASS: stamping does not change the binary's length"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: stamping resized the binary ($ARSHSZ -> $(stat -c %s "$ARSHB"))"
    fi
    if "$ARSHB" version | head -1 | grep -q '^arsh gate-arsh-d15ea5e$'; then
        PASS=$((PASS+1)); echo "  PASS: arsh version reports the id that was patched in"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh version after stamping: $("$ARSHB" version | head -1)"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: tools/arshcli.kr does not build with the arsh front end"
    for _ in 1 2 3; do FAIL=$((FAIL+1)); echo "  FAIL: arsh stamp rows skipped (no build)"; done
fi

# THE VERSION IS SEMVER FROM A v* TAG, NEVER FROM ANOTHER TAG. Every case of
# tools/arsh-version.sh against a throwaway repository: no tag, a non-version tag
# (the `rust-final` marker), on the tag, dirty on the tag, commits after it,
# dirty after it, and a newer tag winning.
AVR="$(mktemp -d)"
avv() { bash "$DIR/tools/arsh-version.sh" "$AVR"; }
avc() { git -C "$AVR" -c user.email=gate@x -c user.name=gate commit -q --allow-empty -m "$1"; }
AVOUT=""
git -C "$AVR" init -q && avc a
h1=$(git -C "$AVR" rev-parse --short=7 HEAD)
AVOUT="$AVOUT|$(avv)=0.0.0+g$h1"
git -C "$AVR" tag rust-final
AVOUT="$AVOUT|$(avv)=0.0.0+g$h1"
git -C "$AVR" tag v0.1.0
AVOUT="$AVOUT|$(avv)=0.1.0"
echo x > "$AVR/f"; git -C "$AVR" add f
AVOUT="$AVOUT|$(avv)=0.1.0+dirty"
avc b; avc c
h3=$(git -C "$AVR" rev-parse --short=7 HEAD)
AVOUT="$AVOUT|$(avv)=0.1.0+2.g$h3"
echo y >> "$AVR/f"
AVOUT="$AVOUT|$(avv)=0.1.0+2.g$h3.dirty"
git -C "$AVR" add f; avc d; git -C "$AVR" tag v0.2.10
AVOUT="$AVOUT|$(avv)=0.2.10"
rm -rf "$AVR"
AVBAD="$(printf '%s' "$AVOUT" | tr '|' '\n' | awk -F= 'NF==2 && $1!=$2')"
if [ -n "$AVOUT" ] && [ -z "$AVBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: arsh version is semver from v* tags only (7 cases)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh-version.sh got/want: $(printf '%s' "$AVBAD" | tr '\n' ' ')"
fi

# A 32-BYTE STAMP USED TO GROW THE FILE BY ONE BYTE. The payload is 32 and the
# writer appends a NUL, so at exactly 32 the slice assignment lengthened the
# bytearray and shifted everything after the stamp -- which for a kernel image
# moves the appended bundle. Refused now; this row is why it stays refused.
printf 'HEAD' > "$AW/st.bin"; printf 'ARSTAMP:' >> "$AW/st.bin"
printf '................................' >> "$AW/st.bin"; printf 'TAILTAIL' >> "$AW/st.bin"
STBEFORE=$(stat -c %s "$AW/st.bin")
if python3 "$DIR/tools/stamp-image.py" "$AW/st.bin" "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "  FAIL: stamp-image accepted a 32-byte stamp (it grows the file)"
else
    PASS=$((PASS+1)); echo "  PASS: stamp-image refuses a stamp that would not leave room for its NUL"
fi
python3 "$DIR/tools/stamp-image.py" "$AW/st.bin" "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" >/dev/null 2>&1 || true
if [ "$(stat -c %s "$AW/st.bin")" = "$STBEFORE" ]; then
    PASS=$((PASS+1)); echo "  PASS: a 31-byte stamp leaves the file the same length"
else
    FAIL=$((FAIL+1)); echo "  FAIL: a 31-byte stamp resized the file"
fi

# --- the identity key, in a scratch home -------------------------------------
export XDG_CONFIG_HOME="$AW/cfg"
AID="$XDG_CONFIG_HOME/arsh/id"
if "$ARSHB" setup > "$AW/setup.txt" 2>&1 && [ -f "$AID" ]; then
    PASS=$((PASS+1)); echo "  PASS: arsh setup writes an identity key"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh setup did not write an identity key"
fi
if [ "$(stat -c %a "$AID" 2>/dev/null)" = "600" ]; then
    PASS=$((PASS+1)); echo "  PASS: the identity key is written 0600"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the identity key is mode $(stat -c %a "$AID" 2>/dev/null), wanted 600"
fi
# A SECOND setup MUST NOT REPLACE IT. Overwriting a key silently invalidates
# every allow-list that holds the old one, with nothing said.
if "$ARSHB" setup >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "  FAIL: a second arsh setup replaced the identity key"
else
    PASS=$((PASS+1)); echo "  PASS: a second arsh setup refuses to replace the key"
fi
# A KEY THAT EXISTS BUT CANNOT BE READ IS NOT A MISSING KEY. setup without
# --force replaces only what is missing or malformed (E384); it used to refuse
# only on E382, so an id it could not open (E385) or not read whole (E395) fell
# through, and a fresh key was renamed over the real one. Mode 000 passes the
# permission check (no group or other bits) and fails the open: E385. As root
# the open would succeed and the row would prove nothing, so it is refused.
cp "$AID" "$AW/id.keep"
chmod 000 "$AID"
if [ -r "$AID" ]; then
    chmod 600 "$AID"
    FAIL=$((FAIL+1)); echo "  FAIL: precondition: a mode-000 id is still readable (root?), so the unreadable-key row cannot run"
    FAIL=$((FAIL+1)); echo "  FAIL: unreadable-key byte-identity row skipped (no precondition)"
else
    "$ARSHB" setup > "$AW/setup-unread.txt" 2>&1; ASU=$?
    chmod 600 "$AID"
    if [ "$ASU" != 0 ] && grep -q '(error 385)' "$AW/setup-unread.txt"; then
        PASS=$((PASS+1)); echo "  PASS: setup refuses to replace a key it cannot read (E385)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: setup over an unreadable key (exit $ASU): $(head -1 "$AW/setup-unread.txt")"
    fi
    if [ -f "$AID" ] && [ ! -L "$AID" ] && cmp -s "$AID" "$AW/id.keep"; then
        PASS=$((PASS+1)); echo "  PASS: after the refused setup the unreadable key is byte-identical"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: setup replaced a key it could not read"
        cp "$AW/id.keep" "$AID"; chmod 600 "$AID"
    fi
fi
# --- profiles ----------------------------------------------------------------
APK1="3f9a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8"
APK2="00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
"$ARSHB" save phone 192.168.1.42 2222 "$APK1" >/dev/null 2>&1
"$ARSHB" save qemu 127.0.0.1 2223 "$APK2" >/dev/null 2>&1
if [ "$("$ARSHB" list | grep -c .)" = 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: two saved profiles survive a write and a re-read"
else
    FAIL=$((FAIL+1)); echo "  FAIL: saved profiles did not round-trip through the config file"
fi
if "$ARSHB" list | grep -q '^\* phone'; then
    PASS=$((PASS+1)); echo "  PASS: the first profile saved becomes the default"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the first profile saved is not the default"
fi
# FORGETTING THE DEFAULT LEAVES NONE, and a re-read must not invent one. This
# was a real bug: acfg_set promotes the first profile, which is right when
# adding and wrong when parsing, so the next command silently pointed bare
# `arsh` at a DIFFERENT MACHINE after announcing there was no default.
"$ARSHB" forget phone >/dev/null 2>&1
if "$ARSHB" list | grep -q '^\*'; then
    FAIL=$((FAIL+1)); echo "  FAIL: re-reading the config invented a default after the default was forgotten"
else
    PASS=$((PASS+1)); echo "  PASS: forgetting the default leaves none, across a re-read"
fi
if "$ARSHB" >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "  FAIL: bare arsh connected with no default set"
else
    PASS=$((PASS+1)); echo "  PASS: bare arsh refuses rather than guessing which machine"
fi
"$ARSHB" default qemu >/dev/null 2>&1
if "$ARSHB" list | grep -q '^\* qemu'; then
    PASS=$((PASS+1)); echo "  PASS: arsh default moves the default"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh default did not move the default"
fi
# AND A KEY OTHERS CAN READ IS REFUSED RATHER THAN REPAIRED.
#
# THIS ROW HAS TO COME AFTER A PROFILE EXISTS. `arsh` resolves the machine
# before it loads the key, so with nothing saved this refused for the ordinary
# "nothing saved yet" reason and never reached the permission check at all --
# a row that passed for the wrong reason until it was moved here.
chmod 644 "$AID"
if "$ARSHB" -- version >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "  FAIL: arsh used an identity key readable by other accounts"
else
    if "$ARSHB" -- version 2>&1 | grep -q 'read by other accounts'; then
        PASS=$((PASS+1)); echo "  PASS: an identity key others can read is refused, and says so"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the open-permission refusal did not name the reason"
        "$ARSHB" -- version 2>&1 | sed 's/^/        /' | head -3
    fi
fi
chmod 600 "$AID"
for bad in "name/slash 1.2.3.4 22 $APK1" "ok 1.2.3 22 $APK1" "ok 1.2.3.4 22 deadbeef" "ok 1.2.3.4 99999 $APK1"; do
    # shellcheck disable=SC2086
    if "$ARSHB" save $bad >/dev/null 2>&1; then
        FAIL=$((FAIL+1)); echo "  FAIL: arsh save accepted '$bad'"
    else
        PASS=$((PASS+1)); echo "  PASS: arsh save refuses '$(echo $bad | cut -c1-28)...'"
    fi
done

# --- the store's guards (profiles spec C3) ------------------------------------
#
# "NEVER LOSE THE CONFIG" HAS THREE GUARDS -- full write, close, rename -- in
# that order, each checked. The first was dead: h_write_all returns a COUNT and
# the old code tested it as an errno, so a short write went on to rename a
# cut-short file over the config. This row builds a MUTANT client whose write
# loop reports one byte fewer than it was asked to write, and requires its
# `save` to fail with the config byte-identical. The mutant is a sed over
# acfg_write_all's last line; if that line moves, the row says so and fails.
ACFG="$XDG_CONFIG_HOME/arsh/config"
AMW="$AW/mutw"; rm -rf "$AMW"; mkdir -p "$AMW/tools"
for d in ci core crypto net std; do ln -s "$DIR/$d" "$AMW/$d"; done
cp "$DIR/tools/arshcli.kr" "$DIR/tools/hostsys.kr" "$AMW/tools/"
sed '/^fn acfg_write_all(/,/^}/ s/^    return off$/    return off - 1/' "$DIR/tools/arshcfg.kr" > "$AMW/tools/arshcfg.kr"
if [ "$(diff "$DIR/tools/arshcfg.kr" "$AMW/tools/arshcfg.kr" | grep -c '^>')" != 1 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: the short-write mutant did not apply (acfg_write_all's last line moved)"
    FAIL=$((FAIL+1)); echo "  FAIL: short-write config row skipped (no mutant)"
elif ! "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$AMW/tools/arshcli.kr" -o "$AW/arsh-mutw" >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "  FAIL: the short-write mutant does not build"
    FAIL=$((FAIL+1)); echo "  FAIL: short-write config row skipped (no build)"
else
    cp "$ACFG" "$AW/config.before"
    if "$AW/arsh-mutw" save mutw 10.9.9.9 2222 "$APK1" > "$AW/mutw.txt" 2>&1; then
        FAIL=$((FAIL+1)); echo "  FAIL: a save whose write came up one byte short reported success"
    else
        PASS=$((PASS+1)); echo "  PASS: a short write refuses the save before the rename"
    fi
    if cmp -s "$ACFG" "$AW/config.before"; then
        PASS=$((PASS+1)); echo "  PASS: after the refused short write the config is byte-identical"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the short write changed the config"
    fi
fi
rm -rf "$AMW"
# A CONFIG LARGER THAN ITS BUFFER IS REFUSED (E381), NOT HALF-READ -- a read cut
# at 8191 bytes parses as fewer machines and the next save would write that
# back. THE BOUNDARY IS EXACT (Review Focus 2): 8191 bytes is a whole file.
cp "$ACFG" "$AW/config.keep"
AKS=$(stat -c %s "$AW/config.keep")
# THE PAD IS ONE `#` AND THEN SPACES: a comment line of the right length. A
# single 8 KB `#` token could never parse -- the tokenizer copies the first
# word into an 80-byte buffer before it looks for `#` -- so the 8191 row would
# fail E380 for a reason that has nothing to do with the size.
amkcfg() { { cat "$AW/config.keep"; printf '#'; head -c "$(($1 - 1))" /dev/zero | tr '\0' ' '; printf '\n'; } > "$ACFG"; }
amkcfg $((8191 - AKS - 1))
if [ "$(stat -c %s "$ACFG")" = 8191 ] && "$ARSHB" list 2>&1 | grep -q '^\* qemu'; then
    PASS=$((PASS+1)); echo "  PASS: a config of exactly 8191 bytes loads whole"
else
    FAIL=$((FAIL+1)); echo "  FAIL: an 8191-byte config did not load (size $(stat -c %s "$ACFG")): $("$ARSHB" list 2>&1 | head -1)"
fi
amkcfg $((8192 - AKS - 1))
if [ "$(stat -c %s "$ACFG")" = 8192 ] && "$ARSHB" list 2>&1 | grep -q '(error 381)'; then
    PASS=$((PASS+1)); echo "  PASS: a config of 8192 bytes is refused (E381)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: an 8192-byte config was not refused E381: $("$ARSHB" list 2>&1 | head -1)"
fi
amkcfg 9000
cp "$ACFG" "$AW/config.big"
"$ARSHB" save big 10.9.9.8 2222 "$APK1" > "$AW/big.txt" 2>&1
if grep -q '(error 381)' "$AW/big.txt" && cmp -s "$ACFG" "$AW/config.big"; then
    PASS=$((PASS+1)); echo "  PASS: a config larger than 8191 bytes refuses the save (E381) and is left untouched"
else
    FAIL=$((FAIL+1)); echo "  FAIL: a 9000-byte config: $(head -1 "$AW/big.txt")"
fi
cp "$AW/config.keep" "$ACFG"
# A READ THAT STOPS SHORT OF THE SIZE THE FILE REPORTS IS E395. LINUX ONLY:
# nothing on Wine makes ReadFile stop short on demand. A sysfs attribute
# reports 4096 bytes and yields a few. NOT a /proc file: seq_file rejects
# SEEK_END, file_size fails, and the row would pass with or without the
# compare. The 4096 is measured on this host first, not assumed.
ASYS=/sys/kernel/uevent_seqnum
if [ "$(python3 -I -c 'import os, sys; f = os.open(sys.argv[1], os.O_RDONLY); print(os.lseek(f, 0, 2))' "$ASYS" 2>/dev/null)" != 4096 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: precondition: $ASYS does not report 4096 bytes here, so the short-read row cannot run"
else
    mv "$ACFG" "$AW/config.keep2"; ln -s "$ASYS" "$ACFG"
    "$ARSHB" list > "$AW/sys.txt" 2>&1
    rm -f "$ACFG"; mv "$AW/config.keep2" "$ACFG"
    if grep -q '(error 395)' "$AW/sys.txt"; then
        PASS=$((PASS+1)); echo "  PASS: a config that reads short of its reported size is refused (E395)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: a short read was not refused E395: $(head -1 "$AW/sys.txt")"
    fi
fi
# THE CHMOD IS CHECKED BEFORE A BYTE IS WRITTEN. A leftover config.new that is
# a symlink to a file this account does not own (here /dev/null) opens for
# writing but refuses the chmod (EPERM); unchecked, the save wrote into it and
# renamed the SYMLINK over the config, which then read as empty. As root the
# chmod would succeed -- on /dev/null -- so the row is refused there.
if [ "$(id -u)" = 0 ]; then
    FAIL=$((FAIL+1)); echo "  FAIL: precondition: running as root, so the chmod-refused row cannot run"
else
    cp "$ACFG" "$AW/config.keep3"
    # rm first: the short-write row above leaves a regular config.new behind.
    rm -f "$ACFG.new"; ln -s /dev/null "$ACFG.new"
    "$ARSHB" save chm 10.9.9.7 2222 "$APK1" > "$AW/chm.txt" 2>&1; ACH=$?
    rm -f "$ACFG.new"
    if [ "$ACH" != 0 ] && grep -q '(error 385)' "$AW/chm.txt" && [ -f "$ACFG" ] && [ ! -L "$ACFG" ] && cmp -s "$ACFG" "$AW/config.keep3"; then
        PASS=$((PASS+1)); echo "  PASS: a refused chmod refuses the save (E385) and leaves the config untouched"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: a save whose chmod failed (exit $ACH): $(head -1 "$AW/chm.txt"); config $(stat -c %F "$ACFG" 2>/dev/null)"
        rm -f "$ACFG"; cp "$AW/config.keep3" "$ACFG"
    fi
fi

# --- the store on arm64 Linux, under qemu (profiles spec Testing) ----------------
# hostsys.kr's numbers were x86_64 only and arshcfg never asked h_supported():
# the arm64 build issued syscall 4 (io_getevents there) for a stat. The store
# is on std/sys.kr now; these rows run the arm64 build under
# QEMU's static user-mode emulator, which is what proves S2's per-arch numbers
# end to end (mkdirat, renameat, fchmodat, newfstatat with st_mode at +16).
# Found by tools/qemu-user.sh: qemu-aarch64-static on pre-10 packaging, the
# static /usr/bin/qemu-aarch64 from QEMU 10 on. These six SKIPPED silently for
# a day on the bare -static name with the emulator installed under the other.
. "$DIR/tools/qemu-user.sh"
qemu_aarch64_user || true
AQ="$QEMU_AARCH64"
if [ -z "$AQ" ]; then
    echo "  SKIP: the 6 arm64 store rows ($QEMU_AARCH64_WHY)"
elif ! "$KRC" --asm-strict --arch=arm64 --target=linux --emit=elfexe "$DIR/tools/arshcli.kr" -o "$AW/arsh-a64" >/dev/null 2>&1; then
    for _ in 1 2 3 4 5 6; do FAIL=$((FAIL+1)); echo "  FAIL: the arm64 arsh does not build"; done
else
    A64C="$AW/cfg64"
    a64() { XDG_CONFIG_HOME="$A64C" timeout 60 "$AQ" "$AW/arsh-a64" "$@"; }
    if a64 setup >/dev/null 2>&1 && [ "$(stat -c %a "$A64C/arsh/id" 2>/dev/null)" = 600 ] && [ "$(stat -c %a "$A64C/arsh" 2>/dev/null)" = 700 ]; then
        PASS=$((PASS+1)); echo "  PASS: arm64: setup writes the key 0600 in a 0700 directory"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arm64: setup (id $(stat -c %a "$A64C/arsh/id" 2>/dev/null), dir $(stat -c %a "$A64C/arsh" 2>/dev/null))"
    fi
    if a64 setup >/dev/null 2>&1; then
        FAIL=$((FAIL+1)); echo "  FAIL: arm64: a second setup replaced the key"
    else
        PASS=$((PASS+1)); echo "  PASS: arm64: a second setup refuses to replace the key"
    fi
    a64 save phone 192.168.1.42 2222 "$APK1" >/dev/null 2>&1
    a64 save qemu 127.0.0.1 2223 "$APK2" >/dev/null 2>&1
    if [ "$(a64 list | grep -c .)" = 2 ] && a64 list | grep -q '^\* phone'; then
        PASS=$((PASS+1)); echo "  PASS: arm64: two profiles round-trip through renameat; the first is the default"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arm64: profiles did not round-trip: $(a64 list 2>&1 | tr '\n' '|')"
    fi
    a64 forget phone >/dev/null 2>&1
    a64 default qemu >/dev/null 2>&1
    if [ "$(a64 list | grep -c .)" = 1 ] && a64 list | grep -q '^\* qemu'; then
        PASS=$((PASS+1)); echo "  PASS: arm64: forget and default rewrite the config"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arm64: forget/default: $(a64 list 2>&1 | tr '\n' '|')"
    fi
    # st_mode is at +16 on arm64: a 0600 key is ACCEPTED (the client goes on to
    # connect, and nothing listens on 2223), a 0644 key is refused E382.
    # --to 127.0.0.1:1: the failed saved connect now rediscovers (discovery spec
    # D3), and --to keeps those probes on loopback instead of the gate's LAN.
    A64O=$(a64 --to 127.0.0.1:1 -- version 2>&1)
    if ! printf '%s' "$A64O" | grep -q 'read by other accounts' && printf '%s' "$A64O" | grep -q 'connect failed'; then
        PASS=$((PASS+1)); echo "  PASS: arm64: a 0600 key is accepted (its mode is read correctly)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arm64: a 0600 key: $(printf '%s' "$A64O" | head -2 | tr '\n' '|')"
    fi
    chmod 644 "$A64C/arsh/id"
    if a64 --to 127.0.0.1:1 -- version 2>&1 | grep -q 'read by other accounts'; then
        PASS=$((PASS+1)); echo "  PASS: arm64: a key others can read is refused (E382)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arm64: a 0644 key was not refused"
    fi
fi

# --- end to end, against arsh's own server -----------------------------------
#
# THIS IS THE ROW THE REST EXIST FOR. A saved profile and a saved identity are
# only worth anything if they reach a connection with nothing else supplied --
# no --key=, no address, no host key on the command line.
AKEYS=$("$ARSHB" keygen)
ASK=$(printf '%s\n' "$AKEYS" | sed -n 's/^sk //p')
AHPK=$(printf '%s\n' "$AKEYS" | sed -n 's/^pk //p')
sed -n 's/^public key //p' "$AW/setup.txt" > "$AW/auth"
APORT=$(( 21000 + $$ % 30000 ))
rm -f "$AW/fifo"; mkfifo "$AW/fifo"
timeout 25 "$ARSHB" --auth="$AW/auth" shell-serve "$APORT" "$ASK" > "$AW/fifo" 2>&1 &
ASRV=$!
exec 7< "$AW/fifo"
AREADY=0
IFS= read -r -t 10 _ <&7 || true
IFS= read -r -t 10 _ <&7 || true
IFS= read -r -t 10 ALINE <&7 || true
[ "$ALINE" = "listening" ] && AREADY=1
if [ "$AREADY" = 1 ]; then
    "$ARSHB" save local 127.0.0.1 "$APORT" "$AHPK" >/dev/null 2>&1
    "$ARSHB" default local >/dev/null 2>&1
    AOUT=$("$ARSHB" echo saved profile works 2>&1 || true)
    if printf '%s' "$AOUT" | grep -q '^saved profile works$'; then
        PASS=$((PASS+1)); echo "  PASS: a saved profile and identity run a command with nothing else given"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the saved-profile connection did not run the command"
        printf '%s\n' "$AOUT" | sed 's/^/        /' | head -5
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: the loopback arsh server never listened"
fi
exec 7<&- || true
kill "$ASRV" 2>/dev/null || true
wait "$ASRV" 2>/dev/null || true

# --- bare `arsh`: the prompt, and the bug that hid behind a one-line test ----
#
# THE HANDSET HAS NO pty. arsh_srv.kr refuses EXEC_PTY by name, so bare `arsh`
# gives a local prompt and sends each line as an EXEC over ONE session. The
# first version asked for a pty and got one line back -- "this server has no
# pty" -- which no row here noticed, because the loopback server DOES have one.
# The handset found it in a second.
#
# AND THE LOOPBACK SERVER HOLDS A SESSION TOO, so three piped lines really do
# make three round trips over one connection. It used to serve one command and
# close, which is what these rows caught the moment the client stopped
# reconnecting per line. The handset agrees: three commands at one prompt left
# `arsh-srv` reporting one session authenticated and three commands run.
#
# THEN THE PROMPT ATE ITS OWN INPUT. exec forwards this process's stdin to the
# peer, which is right for `arsh cmd < file` and fatal in a loop: the first
# command drained every remaining line, so the second silently never ran.
#
# COUNTING PROMPTS IS WHAT CATCHES THAT, and it needs no second server. One
# prompt is printed before each read, so three piped lines must produce three
# prompts whatever the commands do -- two means stdin was swallowed. The server
# below serves one connection, so only the first command answers; that is
# deliberate, since the property under test is that the READS happen at all.
AKEYS2=$("$ARSHB" keygen)
ASK2=$(printf '%s\n' "$AKEYS2" | sed -n 's/^sk //p')
AHPK2=$(printf '%s\n' "$AKEYS2" | sed -n 's/^pk //p')
APORT2=$(( 21000 + ($$ + 7919) % 30000 ))
rm -f "$AW/fifo2"; mkfifo "$AW/fifo2"
timeout 25 "$ARSHB" --auth="$AW/auth" shell-serve "$APORT2" "$ASK2" > "$AW/fifo2" 2>&1 &
ASRV2=$!
exec 8< "$AW/fifo2"
AREADY2=0
IFS= read -r -t 10 _ <&8 || true
IFS= read -r -t 10 _ <&8 || true
IFS= read -r -t 10 ALINE2 <&8 || true
[ "$ALINE2" = "listening" ] && AREADY2=1
if [ "$AREADY2" = 1 ]; then
    "$ARSHB" save loop2 127.0.0.1 "$APORT2" "$AHPK2" >/dev/null 2>&1
    "$ARSHB" default loop2 >/dev/null 2>&1
    RAW=$(printf 'echo first\necho second\nexit\n' | timeout 30 "$ARSHB" 2>&1 || true)
    NPROMPT=$(printf '%s' "$RAW" | grep -o 'loop2> ' | wc -l)
    if [ "$NPROMPT" -ge 3 ]; then
        PASS=$((PASS+1)); echo "  PASS: the prompt reads every line instead of feeding them to the first command"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the prompt read $NPROMPT lines of 3 (stdin is being forwarded)"
        printf '%s\n' "$RAW" | sed 's/^/        /' | head -6
    fi
    # BOTH COMMANDS, ON ONE CONNECTION -- which is the whole point of the
    # session and is not provable from the prompt count alone. Unanchored,
    # because the prompt carries no newline and the output lands on the same
    # line as it: `loop2> first`.
    if printf '%s' "$RAW" | grep -q 'first' && printf '%s' "$RAW" | grep -q 'second'; then
        PASS=$((PASS+1)); echo "  PASS: two commands run over one session, no pty asked for"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the session did not carry both commands"
        printf '%s\n' "$RAW" | sed 's/^/        /' | head -6
    fi
    # AND IT MUST HAVE TAKEN THE PROMPT PATH, checked by the banner only ac_repl
    # prints. Grepping for the server's "no pty" refusal instead was the obvious
    # thing and it is VACUOUS HERE: this loopback server HAS a pty, so putting
    # the pty request back leaves that string absent and the row green. It was
    # green through exactly that mutation before this replaced it.
    if printf '%s' "$RAW" | grep -q 'session open on'; then
        PASS=$((PASS+1)); echo "  PASS: bare arsh takes the prompt path, not the pty path"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: bare arsh did not take the prompt path"
    fi
    # THE CLIENT'S HALF OF THE IDLE DEADLINE. The server takes the socket back
    # after ASRV_IDLE, which would drop somebody who simply stopped to think --
    # so the client says it is still there while it waits for a keystroke.
    #
    # BOTH READERS MUST DO IT. ac_read_line read stdin directly at first, so a
    # typed session was kept alive and a piped one silently lost its socket
    # after two minutes. Two paths into the same server disagreeing about
    # whether the peer is alive is the shape of three bugs already today.
    if grep -q 'uint64 ch = ac_getb()' "$DIR/tools/arshcli.kr" \
       && grep -q 'if r == 0 { ac_beat()  continue }' "$DIR/tools/arshcli.kr"; then
        PASS=$((PASS+1)); echo "  PASS: both readers heartbeat while they wait"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: a reader waits on stdin without keeping the session alive"
    fi
    # A heartbeat that were not an ignorable record would be a protocol change;
    # WINCH is one every client may send and the server already ignores.
    if grep -q 'arsh_ch_winch()' "$DIR/tools/arshcli.kr"; then
        PASS=$((PASS+1)); echo "  PASS: the heartbeat reuses WINCH rather than inventing an opcode"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: the heartbeat does not use WINCH"
    fi
else
    for _ in 1 2 3; do FAIL=$((FAIL+1)); echo "  FAIL: the second loopback server never listened"; done
fi
exec 8<&- || true
kill "$ASRV2" 2>/dev/null || true
wait "$ASRV2" 2>/dev/null || true

# --- arsh discovery on the wire: the x86_64 stand-in over QEMU's slirp ---------
# (discovery spec D2, user-approved 2026-10-19). The x86_64 kernel has no arsh
# server, so `disctest <hostkey> <secs>` plays its part: the responder on, with
# PIT_HZ, for <secs>, then off. QEMU forwards a host UDP port to the guest's
# 2222. A probe built here from the LITERAL layout goes in; the reply must come
# back FROM the forwarded port with the probe's nonce and the key -- and a
# probe naming another key must get nothing. The begonia image has no disctest.
DQHK=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
# Per-PID and below the Linux ephemeral range (32768+), so two gates are unlikely
# to share it; QEMU holds it until `wait "$DQPID"` below.
DQPORT=$(( 24000 + ($$ + 3571) % 8000 ))
DQRAW="$AW/disctest.raw"; : > "$DQRAW"
printf '\ndisctest %s 12\npoweroff\n' "$DQHK" | timeout 90 qemu-system-x86_64 -m 1024 -no-reboot \
    -display none -serial stdio -netdev "user,id=n0,hostfwd=udp:127.0.0.1:$DQPORT-:2222" \
    -device e1000,netdev=n0 -kernel "$IMG" > "$DQRAW" 2> "$AW/disctest.err" &
DQPID=$!
DQI=0
while [ "$DQI" -lt 600 ] && ! grep -aq 'DISCTEST ON' "$DQRAW"; do
    kill -0 "$DQPID" 2>/dev/null || break
    sleep 0.1; DQI=$((DQI+1))
done
if ! grep -aq 'DISCTEST ON' "$DQRAW"; then
    FAIL=$((FAIL+1)); echo "  FAIL: disctest never came up under QEMU: $(tail -c 300 "$AW/disctest.err" | tr -d '\r' | tr '\n' '|')"
    FAIL=$((FAIL+1)); echo "  FAIL: no discovery wire check (no disctest)"
    FAIL=$((FAIL+1)); echo "  FAIL: no arsh find wire check (no disctest)"
    FAIL=$((FAIL+1)); echo "  FAIL: no arsh find wrong-key wire check (no disctest)"
else
    DQV="$(python3 -I - "$DQPORT" "$DQHK" <<'PYEOF'
import os, socket, sys, time
port = int(sys.argv[1]); hk = bytes.fromhex(sys.argv[2])
def probe(n, k): return b"ARSHDISC" + bytes([1, 1, 0, 0]) + n + k
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 0)); s.settimeout(2.0)
out = []
n = os.urandom(4)
s.sendto(probe(n, hk), ("127.0.0.1", port))
try:
    d, a = s.recvfrom(2048)
    good = d == b"ARSHDISC" + bytes([1, 2, 0, 0]) + n + hk and a[1] == port
    out.append("right:" + ("OK" if good else "BAD(%s from %s)" % (d.hex(), a)))
except socket.timeout:
    out.append("right:NONE")
time.sleep(0.3)
wk = bytes([hk[0] ^ 0xFF]) + hk[1:]
s.sendto(probe(os.urandom(4), wk), ("127.0.0.1", port))
try:
    s.recvfrom(2048); out.append("wrong:ANSWERED")
except socket.timeout:
    out.append("wrong:SILENT")
print(" ".join(out))
PYEOF
)"
    case "$DQV" in
        *right:OK*) PASS=$((PASS+1)); echo "  PASS: discovery: a probe naming the key is answered from the forwarded port, nonce echoed" ;;
        *) FAIL=$((FAIL+1)); echo "  FAIL: discovery wire: $DQV" ;;
    esac
    # SILENCE PROVES NOTHING FROM A MUTE RESPONDER: this row counts only when the
    # right-key probe WAS answered, and the guest's own counters (below) agree.
    case "$DQV" in
        *right:OK*wrong:SILENT*) PASS=$((PASS+1)); echo "  PASS: discovery: a probe naming another key gets nothing" ;;
        *wrong:SILENT*) FAIL=$((FAIL+1)); echo "  FAIL: wrong-key row unproven: responder never answered: $DQV" ;;
        *) FAIL=$((FAIL+1)); echo "  FAIL: discovery wire, wrong key: $DQV" ;;
    esac
    # The client itself, through the same forwarded port (Plan B over Plan A).
    DQF=$("$ARSHB" --to "127.0.0.1:$DQPORT" find "$DQHK" 2>&1); DQFRC=$?
    if [ "$DQFRC" = 0 ] && [ "$DQF" = "127.0.0.1" ]; then
        PASS=$((PASS+1)); echo "  PASS: arsh find finds the QEMU stand-in through slirp"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh find vs the QEMU stand-in: rc=$DQFRC [$(printf '%s' "$DQF" | tr '\n' '|')]"
    fi
    DQF=$("$ARSHB" --to "127.0.0.1:$DQPORT" find "${DQHK%?}0" 2>&1); DQFRC=$?
    if [ "$DQFRC" = 2 ] && printf '%s' "$DQF" | grep -q '(E396)$'; then
        PASS=$((PASS+1)); echo "  PASS: arsh find with another key gets nothing from the stand-in (E396)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh find, wrong key vs the stand-in: rc=$DQFRC [$(printf '%s' "$DQF" | tr '\n' '|')]"
    fi
fi
wait "$DQPID" 2>/dev/null
# The python probes count one answered + one wrong-key; the two `arsh find` rows
# above add 1..3 answered (a slow guest may need a second round) and 3 wrong-
# key probes (never answered, so all three rounds are sent): so ok = sent in 2..4
# and wrongkey == 4, NF==13 keeps the old line-end anchor, with the responder off, no bad probe and the port released.
if tr -d '\r' < "$DQRAW" | grep -a 'DISCTEST OFF ' | awk '{ if ($3=="on=0" && $4=="ok" && $6=="bad" && $7==0 && $8=="wrongkey" && $10=="sent" && $9==4 && $5>=2 && $5<=4 && $5==$11 && $12=="port" && $13==0 && NF==13) ok=1 } END { exit !ok }'; then
    PASS=$((PASS+1)); echo "  PASS: disctest ends with the responder off, the service port released, and every answered probe counted (python's one + the client's), no bad probe"
else
    FAIL=$((FAIL+1)); echo "  FAIL: disctest did not end with the responder off: $(tr -d '\r' < "$DQRAW" | grep -a DISCTEST | tr '\n' '|')"
fi

# disctest's refusals, on a guest with NO NIC (so a refusal that fell through
# would reach the link check or run, and print something else): trailing junk
# after the seconds and seconds above 3600 are usage errors, and with no link
# the command says E185 instead of idling for <seconds> printing zeros.
DQN="$(printf '\ndisctest %s 12abc\ndisctest %s 3601\ndisctest %s 5\npoweroff\n' "$DQHK" "$DQHK" "$DQHK" \
    | timeout 60 qemu-system-x86_64 -m 1024 -no-reboot -display none -serial stdio -nic none -kernel "$IMG" 2>/dev/null | tr -d '\r')"
DQNU="$(printf '%s\n' "$DQN" | grep -ac '^usage: disctest <hostkey-64-hex> <seconds> (E140)')"
if [ "$DQNU" = 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: disctest refuses trailing junk and more than 3600 seconds"
else
    FAIL=$((FAIL+1)); echo "  FAIL: disctest seconds refusals: $DQNU usage lines, want 2"
fi
if printf '%s\n' "$DQN" | grep -aq '^disctest: .*(E185)' && ! printf '%s\n' "$DQN" | grep -aq 'DISCTEST ON'; then
    PASS=$((PASS+1)); echo "  PASS: disctest with no link says E185 and never turns the responder on"
else
    FAIL=$((FAIL+1)); echo "  FAIL: disctest with no link: $(printf '%s\n' "$DQN" | grep -a -i disctest | tr '\n' '|')"
fi
# --- arsh find (discovery spec D3, Plan B) ----------------------------------------
# STRACE ROWS: a host without a usable strace SKIPS them, and the skips are
# COUNTED (DSKIP) and reported on the section's last line, never silent.
DSKIP=0   # strace rows skipped on this host: counted, and reported at the end of the section
dskip() { DSKIP=$((DSKIP+1)); echo "  SKIP: $1 (strace missing or ptrace denied; ptrace_scope=$(cat /proc/sys/kernel/yama/ptrace_scope 2>/dev/null || echo n/a))"; }
# A FAKE PHONE: `arshcli disc-respond <host-pk> <port> <variant> <secs>` on
# 127.0.0.1, built from the same codec (so the layout itself is pinned by
# tools/disc_check.kr's literal bytes, not here). --to aims every discovery at
# it, and its port becomes the reply source the client requires.
DRK=$("$ARSHB" keygen); DRPK=$(printf '%s\n' "$DRK" | sed -n 's/^pk //p')
DRP=$(( 21000 + ($$ + 2203) % 30000 ))
dresp() {   # dresp <variant> <secs>: a fake phone on 127.0.0.1:$DRP; sets DRPID
    : > "$AW/dresp.log"
    timeout 30 "$ARSHB" disc-respond "$DRPK" "$DRP" "$1" "$2" > "$AW/dresp.log" 2>&1 &
    DRPID=$!
    local i=0
    while [ "$i" -lt 500 ] && ! grep -q '^disc-respond listening$' "$AW/dresp.log"; do sleep 0.02; i=$((i+1)); done
}
dresp_done() { kill "$DRPID" 2>/dev/null; wait "$DRPID" 2>/dev/null; }
dresp plain 10
DFO=$("$ARSHB" --to "127.0.0.1:$DRP" find "$DRPK" 2>&1); DFRC=$?
dresp_done
if [ "$DFRC" = 0 ] && [ "$DFO" = "127.0.0.1" ]; then
    PASS=$((PASS+1)); echo "  PASS: arsh find prints the address of the phone holding the key (exit 0)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh find: rc=$DFRC [$(printf '%s' "$DFO" | tr '\n' '|')]"
fi
dresp plain 10
DFO=$("$ARSHB" find "$DRPK" --to "127.0.0.1:$DRP" 2>&1); DFRC=$?
dresp_done
if [ "$DFRC" = 0 ] && [ "$DFO" = "127.0.0.1" ]; then
    PASS=$((PASS+1)); echo "  PASS: arsh find <key> --to <ip>:<port> (the trailing form) works too"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh find, trailing --to: rc=$DFRC [$(printf '%s' "$DFO" | tr '\n' '|')]"
fi
for DFV in wrongkey wrongnonce otherport; do
    dresp "$DFV" 10
    DFO=$("$ARSHB" --to "127.0.0.1:$DRP" find "$DRPK" 2>&1); DFRC=$?
    dresp_done
    if [ "$DFRC" = 2 ] && printf '%s' "$DFO" | grep -q 'no phone answered discovery for that host key (E396)$' \
       && grep -q '^disc-respond answered$' "$AW/dresp.log"; then
        PASS=$((PASS+1)); echo "  PASS: arsh find ignores a reply with the $DFV and ends E396 (exit 2)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh find accepted a $DFV reply: rc=$DFRC [$(printf '%s' "$DFO" | tr '\n' '|')]"
    fi
done
# Review Focus 3: wrong key, wrong nonce and a 47-byte datagram arrive BEFORE
# the good reply; the client must keep reading and take the good one.
dresp junkfirst 10
DFO=$("$ARSHB" --to "127.0.0.1:$DRP" find "$DRPK" 2>&1); DFRC=$?
dresp_done
if [ "$DFRC" = 0 ] && [ "$DFO" = "127.0.0.1" ]; then
    PASS=$((PASS+1)); echo "  PASS: arsh find reads past three bad datagrams to the good reply"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh find gave up on bad datagrams before the good one: rc=$DFRC [$(printf '%s' "$DFO" | tr '\n' '|')]"
fi
# `arsh -p <name> find`: the PROFILE's key (the saved address is only a hint).
"$ARSHB" save fp 10.9.9.9 2222 "$DRPK" >/dev/null 2>&1
dresp plain 10
DFO=$("$ARSHB" --to "127.0.0.1:$DRP" -p fp find 2>&1); DFRC=$?
dresp_done
"$ARSHB" forget fp >/dev/null 2>&1
if [ "$DFRC" = 0 ] && [ "$DFO" = "127.0.0.1" ]; then
    PASS=$((PASS+1)); echo "  PASS: arsh -p <name> find uses the profile's host key"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh -p <name> find: rc=$DFRC [$(printf '%s' "$DFO" | tr '\n' '|')]"
fi
DFBAD=""
"$ARSHB" find > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD no-key"
"$ARSHB" find abc > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD short-key"
"$ARSHB" --to nonsense find "$DRPK" > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD bad-to"
"$ARSHB" --to 127.0.0.1:0 find "$DRPK" > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD port-0"
"$ARSHB" --to 0.0.0.0:9 find "$DRPK" > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD to-ip-0"
"$ARSHB" find "$DRPK" --to 0.0.0.0:9 > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD to-ip-0-trailing"
# Each of these once reached the socket and BROADCAST onto the LAN before ending
# E396 (exit 2); the usage check now runs first, so exit 1 is also "nothing sent".
"$ARSHB" find "$DRPK" --to > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD to-no-value"
"$ARSHB" find "$DRPK" junk > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD junk-arg"
"$ARSHB" find "$DRPK" --to 127.0.0.1:9 extra > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD trailing-extra"
"$ARSHB" find "$DRPK" nope 127.0.0.1:9 > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD not-dash-dash-to"
"$ARSHB" -p nosuch find "$DRPK" > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD p-with-key"
"$ARSHB" disc-respond "$DRPK" 0 plain > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD respond-port-0"
"$ARSHB" disc-respond "$DRPK" 70000 plain > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD respond-port-big"
"$ARSHB" disc-respond "$DRPK" 5 plain abc > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD respond-secs-junk"
"$ARSHB" disc-respond "$DRPK" 5 plain 0 > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD respond-secs-0"
"$ARSHB" disc-respond "$DRPK" 5 plain 3601 > /dev/null 2>&1; [ $? = 1 ] || DFBAD="$DFBAD respond-secs-big"
if [ -z "$DFBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: arsh find's argument errors exit 1"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh find argument errors:$DFBAD"
fi
# I3: a socket that cannot be made is its own failure, not "no phone answered".
# (ulimit -n 3: fds 0-2 are taken, so socket() gets EMFILE.)
DFS=$( (ulimit -n 3; "$ARSHB" --to "127.0.0.1:$DRP" find "$DRPK") 2>&1 ); DFSRC=$?
if [ "$DFSRC" = 2 ] && printf '%s' "$DFS" | grep -q '^arshcli: socket failed$' && ! printf '%s' "$DFS" | grep -q 'E396'; then
    PASS=$((PASS+1)); echo "  PASS: arsh find with no socket to make says so (exit 2), not E396"
else
    FAIL=$((FAIL+1)); echo "  FAIL: arsh find, socket failure: rc=$DFSRC [$(printf '%s' "$DFS" | tr '\n' '|')]"
fi
# SO_BROADCAST refused (injected ENOPROTOOPT under strace): without --to the
# client must say so and exit 2 BEFORE any bind or sendto; with --to (no
# broadcast needed) it proceeds. Needs strace with -e inject (>= 4.22) and
# ptrace -- the precheck exercises injection itself; else a declared SKIP.
if strace -qq -e trace=none -e inject=setsockopt:error=ENOPROTOOPT -e inject=sendto:error=EPERM true >/dev/null 2>&1; then
    # sendto is injected to fail too (EPERM), so a regression that gets as far as
    # sending still puts nothing on the LAN; the row counts the ATTEMPTS.
    SBO=$(strace -qq -f -e trace=setsockopt,bind,sendto -e inject=setsockopt:error=ENOPROTOOPT -e inject=sendto:error=EPERM "$ARSHB" find "$DRPK" 2>&1); SBRC=$?
    SBN=$(printf '%s\n' "$SBO" | grep -c '^\(bind\|sendto\)(')
    if [ "$SBRC" = 2 ] && [ "$SBN" = 0 ] && printf '%s\n' "$SBO" | grep -q '^arshcli: could not enable broadcast on the socket$' \
       && printf '%s\n' "$SBO" | grep -q 'SO_BROADCAST.*INJECTED'; then
        PASS=$((PASS+1)); echo "  PASS: arsh find without --to refuses a socket that cannot broadcast (exit 2, no bind, no sendto)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh find, SO_BROADCAST refused: rc=$SBRC bind/sendto=$SBN [$(printf '%s' "$SBO" | tr '\n' '|' | cut -c1-300)]"
    fi
    SBO=$(strace -qq -f -e trace=setsockopt,bind,sendto -e inject=setsockopt:error=ENOPROTOOPT "$ARSHB" --to "127.0.0.1:$DRP" find "$DRPK" 2>&1)
    SBB=$(printf '%s\n' "$SBO" | grep -c '^bind(.* = 0$')
    SBS=$(printf '%s\n' "$SBO" | grep -c '^sendto(.*sin_addr=inet_addr("127.0.0.1").* = 48$')
    if [ "$SBB" = 1 ] && [ "$SBS" = 3 ] && ! printf '%s\n' "$SBO" | grep -q 'could not enable broadcast'; then
        PASS=$((PASS+1)); echo "  PASS: arsh find --to carries on when SO_BROADCAST is refused (bind ok, 3 probes to 127.0.0.1)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh find --to, SO_BROADCAST refused: bind=$SBB sendto=$SBS"
    fi
else
    dskip "SO_BROADCAST-refused rows"
fi
# The destination list, WITHOUT sending (disc-dests). The hidden knob
# --ifaces <spec> replaces the interface enumeration with a fixed list (spec =
# "none", or comma-separated <ip>/<prefix>[:<flags>], flags a subset of u b l),
# so every row below is host-independent except the one that reads the real
# interfaces (and that one computes its expectation from `ip`).
DD1=$("$ARSHB" --ifaces none disc-dests 10.9.9.9 2>&1); DD0=$("$ARSHB" --ifaces none disc-dests 2>&1)
DD2=$("$ARSHB" --ifaces none --to 127.0.0.1:99 disc-dests 10.9.9.9 2>&1)
if [ "$DD1" = "255.255.255.255:2222 10.9.9.255:2222" ] && [ "$DD0" = "255.255.255.255:2222" ] && [ "$DD2" = "127.0.0.1:99" ]; then
    PASS=$((PASS+1)); echo "  PASS: discovery destinations with no interfaces: limited broadcast always, the hint's /24 directed broadcast when saved, only --to's address under --to"
else
    FAIL=$((FAIL+1)); echo "  FAIL: discovery destinations (no interfaces): hint [$DD1] none [$DD0] --to [$DD2]"
fi
# b. the hint's /24 comes right after the limited broadcast; every up,
#    broadcast-capable, non-loopback interface then adds its directed
#    broadcast, in enumeration order.
DDB=$("$ARSHB" --ifaces 192.168.50.7/24,10.1.0.9/16 disc-dests 10.9.9.9 2>&1)
if [ "$DDB" = "255.255.255.255:2222 10.9.9.255:2222 192.168.50.255:2222 10.1.255.255:2222" ]; then
    PASS=$((PASS+1)); echo "  PASS: discovery destinations: limited broadcast, then the hint's, then each interface's directed broadcast in order"
else
    FAIL=$((FAIL+1)); echo "  FAIL: discovery destinations with two interfaces: [$DDB]"
fi
# c. what an interface must NOT contribute: each case is one bad interface
#    beside one good one, so a single dropped filter shows by name.
DDCBAD=""
ddc() {   # ddc <label> <bad-spec>: only the good interface's broadcast may appear
    local got
    got=$("$ARSHB" --ifaces "$2,192.168.9.9/24" disc-dests 2>&1)
    [ "$got" = "255.255.255.255:2222 192.168.9.255:2222" ] || DDCBAD="$DDCBAD $1=[$got]"
}
ddc loopback 127.0.0.1/8:ubl
ddc loopback-only-flag 127.0.0.1/8:l
ddc down 172.16.0.5/16:b
ddc no-broadcast 172.17.0.5/16:u
ddc host-route 10.2.3.4/32
ddc point-to-point 10.2.3.4/31
ddc tailscale-like 100.64.1.2/32:ub
ddc all-ones 0.0.0.0/0
ddc no-flags 172.18.0.5/16:
if [ -z "$DDCBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: discovery destinations skip loopback, down, no-broadcast, /31, /32 and all-ones interfaces"
else
    FAIL=$((FAIL+1)); echo "  FAIL: discovery destinations kept an interface they must skip:$DDCBAD"
fi
# d. de-duplication: the hint's /24 is an interface's own broadcast; two
#    addresses on one subnet.
DDD1=$("$ARSHB" --ifaces 192.168.2.7/24 disc-dests 192.168.2.11 2>&1)
DDD2=$("$ARSHB" --ifaces 192.168.2.7/24,192.168.2.8/24 disc-dests 2>&1)
# a NON-adjacent repeat: the hint duplicates the interface two places on
DDD3=$("$ARSHB" --ifaces 192.168.2.7/24,10.0.0.1/24,172.16.0.5/24 disc-dests 10.0.0.9 2>&1)
if [ "$DDD1" = "255.255.255.255:2222 192.168.2.255:2222" ] && [ "$DDD2" = "255.255.255.255:2222 192.168.2.255:2222" ] \
   && [ "$DDD3" = "255.255.255.255:2222 10.0.0.255:2222 192.168.2.255:2222 172.16.0.255:2222" ]; then
    PASS=$((PASS+1)); echo "  PASS: discovery destinations never repeat an address"
else
    FAIL=$((FAIL+1)); echo "  FAIL: discovery destinations duplicated: hint-in-subnet [$DDD1] same-subnet [$DDD2] hint-repeats-later-interface [$DDD3]"
fi
# e. the cap: at most 8 destinations, the limited broadcast first, the hint
#    second (the cap never drops it), then interfaces in order (the last ones
#    are what a full list drops).
DDEI=""; DDEN=1; while [ "$DDEN" -le 10 ]; do DDEI="$DDEI${DDEI:+,}10.0.$DDEN.1/24"; DDEN=$((DDEN+1)); done
DDE=$("$ARSHB" --ifaces "$DDEI" disc-dests 10.9.9.9 2>&1)
if [ "$DDE" = "255.255.255.255:2222 10.9.9.255:2222 10.0.1.255:2222 10.0.2.255:2222 10.0.3.255:2222 10.0.4.255:2222 10.0.5.255:2222 10.0.6.255:2222" ]; then
    PASS=$((PASS+1)); echo "  PASS: discovery destinations are capped at 8, limited broadcast first and the hint second"
else
    FAIL=$((FAIL+1)); echo "  FAIL: discovery destinations with 10 interfaces: [$DDE]"
fi
# f. --to replaces the WHOLE list, enumeration included.
DDF=$("$ARSHB" --ifaces 192.168.50.7/24 --to 127.0.0.1:99 disc-dests 10.9.9.9 2>&1)
if [ "$DDF" = "127.0.0.1:99" ]; then
    PASS=$((PASS+1)); echo "  PASS: --to still yields only its own address when interfaces exist"
else
    FAIL=$((FAIL+1)); echo "  FAIL: --to with --ifaces: [$DDF]"
fi
# g. the REAL enumeration, on this host, against `ip`: limited broadcast, then
#    the brd address of every up interface (kernel order; lo has none; a
#    255.255.255.255 brd is the limited one), de-duplicated, capped at 8.
if command -v ip >/dev/null 2>&1; then
    DDG_WANT="255.255.255.255:2222"; DDG_N=1; DDG_SEEN=" 255.255.255.255 "
    for DDG_B in $(ip -4 -o addr show up 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="brd") print $(i+1)}'); do
        case "$DDG_SEEN" in *" $DDG_B "*) continue ;; esac
        [ "$DDG_N" -ge 8 ] && break
        DDG_SEEN="$DDG_SEEN$DDG_B "; DDG_WANT="$DDG_WANT $DDG_B:2222"; DDG_N=$((DDG_N+1))
    done
    DDG=$("$ARSHB" disc-dests 2>&1)
    if [ "$DDG" = "$DDG_WANT" ]; then
        PASS=$((PASS+1)); echo "  PASS: discovery destinations on this host are the limited broadcast plus the brd of each up interface from ip (${DDG_N} destination(s))"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: real interface enumeration: arsh [$DDG] ip [$DDG_WANT]"
    fi
else
    DSKIP=$((DSKIP+1)); echo "  SKIP: the real interface enumeration row (the ip command is missing)"
fi
# h. a failing enumeration is "no interfaces": today's list, no error. (ioctl
#    injected to fail under strace; the precheck exercises injection itself.)
if strace -qq -e trace=none -e inject=ioctl:error=EPERM true >/dev/null 2>&1; then
    DDH=$(strace -qq -f -e trace=ioctl -e inject=ioctl:error=EPERM "$ARSHB" disc-dests 10.9.9.9 2>/dev/null); DDHRC=$?
    if [ "$DDHRC" = 0 ] && [ "$DDH" = "255.255.255.255:2222 10.9.9.255:2222" ]; then
        PASS=$((PASS+1)); echo "  PASS: a failing interface enumeration degrades to the limited broadcast and the hint, no error"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: failing enumeration: rc=$DDHRC [$DDH]"
    fi
else
    dskip "failing-enumeration row"
fi
# j. a real discovery enumerates ONCE and walks that list every round: three
#    rounds x every destination = the sendto attempts, one SIOCGIFCONF. sendto
#    is injected to fail (EPERM), so NOTHING reaches the LAN; the row counts
#    the attempts, as the SO_BROADCAST rows above do.
if strace -qq -e trace=none -e inject=sendto:error=EPERM true >/dev/null 2>&1; then
    DDJN=$(printf '%s\n' $("$ARSHB" disc-dests 2>&1) | wc -l)
    DDJ=$(strace -qq -f -e trace=ioctl,sendto -e inject=sendto:error=EPERM "$ARSHB" find "$DRPK" 2>&1)
    DDJS=$(printf '%s\n' "$DDJ" | grep -c '^sendto(')
    DDJI=$(printf '%s\n' "$DDJ" | grep -c '^ioctl(.*SIOCGIFCONF')
    if [ "$DDJS" = $((DDJN * 3)) ] && [ "$DDJI" = 1 ]; then
        PASS=$((PASS+1)); echo "  PASS: arsh find enumerates the interfaces once and sends 3 rounds to each of its $DDJN destinations (sendto injected to fail: nothing left the host)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: arsh find: sendto attempts=$DDJS (want $((DDJN * 3))) SIOCGIFCONF calls=$DDJI (want 1)"
    fi
else
    dskip "the discovery send-count row"
fi
# i. a malformed --ifaces is a usage error (exit 1), before anything runs.
DDIBAD=""
for DDIS in "" "x" "10.0.0.1" "10.0.0.1/33" "10.0.0.1/24:z" "300.1.1.1/24" "10.0.0.1/24,," "10.0.0.1/24x" "none,10.0.0.1/24" "10.0.0.1/"; do
    "$ARSHB" --ifaces "$DDIS" disc-dests >/dev/null 2>&1; [ $? = 1 ] || DDIBAD="$DDIBAD [$DDIS]"
done
"$ARSHB" --ifaces >/dev/null 2>&1; [ $? = 1 ] || DDIBAD="$DDIBAD [no-value]"
# every word taken by the options (nothing left for the mode) must not read a
# missing argument: `-p <unknown>` alone is "no such profile" (exit 1), not a crash.
"$ARSHB" -p nosuch-ifaces-row >/dev/null 2>&1; [ $? = 1 ] || DDIBAD="$DDIBAD [options-take-every-word]"
if [ -z "$DDIBAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: a malformed --ifaces spec exits 1"
else
    FAIL=$((FAIL+1)); echo "  FAIL: malformed --ifaces accepted:$DDIBAD"
fi
# --- discovery on the saved-profile path (discovery spec D3) -----------------------
# A saved profile is connected with a 2 s deadline. A connect failure of ANY
# kind (refused and timed out can be one outcome on Windows), or exit 4 (the old
# address now holds a different key), starts discovery; exit 9 and auth
# failures never do -- the right key's holder misbehaving must not re-point the
# profile. Found at the SAME address: no retry, the original failure stands.
# Found elsewhere: a NEW socket, a timed connect and a full handshake, and only
# when that returns 0 is the profile rewritten.
DSK=$("$ARSHB" keygen); DHSK=$(printf '%s\n' "$DSK" | sed -n 's/^sk //p'); DHPK=$(printf '%s\n' "$DSK" | sed -n 's/^pk //p')
DWK=$("$ARSHB" keygen); DWSK=$(printf '%s\n' "$DWK" | sed -n 's/^sk //p')
DSP=$(( 21000 + ($$ + 4409) % 30000 ))
DWP=$(( 21000 + ($$ + 5501) % 30000 ))
DHP=$(( 21000 + ($$ + 6607) % 30000 ))
DCL=$(( 21000 + ($$ + 7717) % 30000 ))
DRPK="$DHPK"   # the fake phone names THIS host key from here on
dsrv() {   # dsrv <mode> <port> <sk>: one-connection server; sets DSRVPID
    : > "$AW/dsrv.log"
    timeout 30 "$ARSHB" --auth="$AW/auth" "$1" "$2" "$3" > "$AW/dsrv.log" 2>&1 &
    DSRVPID=$!
    local i=0
    while [ "$i" -lt 500 ] && ! grep -q '^listening$' "$AW/dsrv.log"; do sleep 0.02; i=$((i+1)); done
}
dsrv_done() { kill "$DSRVPID" 2>/dev/null; wait "$DSRVPID" 2>/dev/null; }
# NOTHING HERE TOUCHES THE LAN. A profile is saved at 127.0.0.2 -- a loopback
# address the fake phone (127.0.0.1) is NOT, so "found elsewhere" is real -- on
# a port where nothing listens yet: the connect is refused at once (a failure of
# any kind starts discovery; the timeout path has its own row, 1b). The server
# the new address needs shares that port, and binds every address, so it cannot
# be up first (it would answer 127.0.0.2 too): dmove starts the client, WAITS
# for its "connect failed", and only then brings up the real server and the
# fake phone (server first, so the answer can never outrun it). Discovery
# probes at 0, 300 and 600 ms: the phone is bound well inside the second round.
# dmove <server-mode> <port> <server-sk> <client args...>; sets DOUT, DRC.
# DPFX, when set, wraps the client (strace).
dmove() {
    local mode="$1" port="$2" sk="$3"; shift 3
    : > "$AW/dm.out"
    ${DPFX:-} "$ARSHB" --to "127.0.0.1:$DRP" "$@" > "$AW/dm.out" 2>&1 &
    local cp=$! i=0
    while [ "$i" -lt 500 ] && ! grep -q 'arshcli: connect failed' "$AW/dm.out"; do sleep 0.02; i=$((i+1)); done
    dsrv "$mode" "$port" "$sk"; dresp plain 20
    wait "$cp"; DRC=$?
    DOUT=$(cat "$AW/dm.out")
    dsrv_done; dresp_done
}
# 1. moved: saved at a refused loopback address; the phone (fake) is found on 127.0.0.1 where
#    the real server listens on the saved port.
"$ARSHB" save phone 127.0.0.2 "$DSP" "$DHPK" >/dev/null 2>&1
dmove shell-serve "$DSP" "$DHSK" -p phone echo moved-ok
if [ "$DRC" = 0 ] && printf '%s\n' "$DOUT" | grep -qx 'moved-ok' && printf '%s\n' "$DOUT" | grep -q 'arshcli: connect failed' \
   && printf '%s\n' "$DOUT" | grep -qx 'arsh: phone moved to 127.0.0.1, profile updated'; then
    PASS=$((PASS+1)); echo "  PASS: a saved profile whose phone moved is rediscovered and the command runs"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the moved phone: rc=$DRC [$(printf '%s' "$DOUT" | tr '\n' '|' | cut -c1-200)]"
fi
if grep -q "^profile phone 127.0.0.1 $DSP $DHPK\$" "$XDG_CONFIG_HOME/arsh/config"; then
    PASS=$((PASS+1)); echo "  PASS: ... and the profile now holds the new address"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the profile was not rewritten: $(grep '^profile phone' "$XDG_CONFIG_HOME/arsh/config")"
fi
# 1b. a saved address that does not ANSWER (a loopback black hole: a listener
#    with backlog 0 and one un-accepted filler connection, so every further SYN
#    is dropped) gives up after the 2 s deadline, then discovery finds nobody.
DBHF="$AW/bh.port"; : > "$DBHF"
python3 -I -c '
import socket, time
l = socket.socket(); l.bind(("127.0.0.2", 0)); l.listen(0)
f = socket.socket(); f.setblocking(False)
try: f.connect(l.getsockname())
except BlockingIOError: pass
time.sleep(0.2)
print(l.getsockname()[1], flush=True); time.sleep(40)' > "$DBHF" 2>/dev/null &
DBHPID=$!
i=0; while [ "$i" -lt 100 ] && [ ! -s "$DBHF" ]; do sleep 0.05; i=$((i+1)); done
DBHP=$(cat "$DBHF")
if [ -n "$DBHP" ]; then
    "$ARSHB" save bh 127.0.0.2 "$DBHP" "$DHPK" >/dev/null 2>&1
    : > "$AW/bh.out"
    DT0=$(date +%s%N)
    "$ARSHB" --to "127.0.0.1:$DCL" -p bh echo x > "$AW/bh.out" 2>&1 &
    DCP=$!
    i=0; while [ "$i" -lt 500 ] && ! grep -q 'arshcli: connect failed' "$AW/bh.out"; do sleep 0.02; i=$((i+1)); done
    DT1=$(date +%s%N)
    wait "$DCP"; DRC=$?
    DMS=$(( (DT1 - DT0) / 1000000 ))
    if [ "$DRC" = 2 ] && [ "$DMS" -ge 1800 ] && [ "$DMS" -le 3500 ] && grep -q '(E396)$' "$AW/bh.out"; then
        PASS=$((PASS+1)); echo "  PASS: a saved address that never answers is abandoned after the 2 s deadline (${DMS} ms), then discovery runs"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: black-hole saved address: rc=$DRC connect-failed after ${DMS} ms [$(tr '\n' '|' < "$AW/bh.out" | cut -c1-200)]"
    fi
    "$ARSHB" forget bh >/dev/null 2>&1
else
    FAIL=$((FAIL+1)); echo "  FAIL: the loopback black hole did not start (python3 -I)"
fi
kill "$DBHPID" 2>/dev/null; wait "$DBHPID" 2>/dev/null
# 2. exit 4 discovers (nothing answers: E396 after the host-key refusal)
"$ARSHB" save wk 127.0.0.1 "$DWP" "$DHPK" >/dev/null 2>&1
dsrv shell-serve "$DWP" "$DWSK"
DOUT=$("$ARSHB" --to "127.0.0.1:$DCL" -p wk echo x 2>&1); DRC=$?
dsrv_done
if [ "$DRC" = 2 ] && printf '%s\n' "$DOUT" | grep -qx 'host-key-refused' && printf '%s\n' "$DOUT" | grep -q '(E396)$'; then
    PASS=$((PASS+1)); echo "  PASS: a host-key mismatch at the saved address starts discovery"
else
    FAIL=$((FAIL+1)); echo "  FAIL: exit 4: rc=$DRC [$(printf '%s' "$DOUT" | tr '\n' '|')]"
fi
# 3. exit 9 never discovers, and the profile is untouched
"$ARSHB" save sig 127.0.0.1 "$DHP" "$DHPK" >/dev/null 2>&1
cp "$XDG_CONFIG_HOME/arsh/config" "$AW/cfg.sig"
dsrv hostile-sig "$DHP" "$DHSK"
DOUT=$("$ARSHB" --to "127.0.0.1:$DCL" -p sig echo x 2>&1); DRC=$?
dsrv_done
if [ "$DRC" = 9 ] && printf '%s\n' "$DOUT" | grep -qx 'handshake-refused' && ! printf '%s' "$DOUT" | grep -q 'E396' \
   && cmp -s "$XDG_CONFIG_HOME/arsh/config" "$AW/cfg.sig"; then
    PASS=$((PASS+1)); echo "  PASS: a broken signature from the right key never starts discovery"
else
    FAIL=$((FAIL+1)); echo "  FAIL: exit 9: rc=$DRC [$(printf '%s' "$DOUT" | tr '\n' '|')]"
fi
# 4. the rewrite waits for hs == 0: found elsewhere, but THAT handshake fails
"$ARSHB" save phone 127.0.0.2 "$DWP" "$DHPK" >/dev/null 2>&1
cp "$XDG_CONFIG_HOME/arsh/config" "$AW/cfg.d4"
dmove shell-serve "$DWP" "$DWSK" -p phone echo x
if [ "$DRC" = 4 ] && ! printf '%s' "$DOUT" | grep -q 'moved to' && cmp -s "$XDG_CONFIG_HOME/arsh/config" "$AW/cfg.d4" \
   && printf '%s\n' "$DOUT" | grep -q 'answered discovery from 127.0.0.1'; then
    PASS=$((PASS+1)); echo "  PASS: an address whose handshake fails is never written into the profile"
else
    FAIL=$((FAIL+1)); echo "  FAIL: rewrite before the handshake: rc=$DRC [$(printf '%s' "$DOUT" | tr '\n' '|')]"
fi
# 4b. ... and the socket of that FAILED second attempt is closed (every socket
#    the client opens is closed again: 3 here -- the saved TCP, the discovery
#    UDP, the retry TCP). Under strace; a declared, counted skip without it.
if strace -qq -f -e trace=socket,close true >/dev/null 2>&1; then
    DPFX="strace -qq -f -e trace=socket,close" dmove shell-serve "$DWP" "$DWSK" -p phone echo x
    DSOCK=$(printf '%s\n' "$DOUT" | grep -c '^socket(')
    DLEAK=$(printf '%s\n' "$DOUT" | awk '/^socket\(.* = [0-9]+$/ { open[$NF]=1 } /^close\([0-9]+\)/ { fd=$0; sub(/^close\(/,"",fd); sub(/\).*/,"",fd); delete open[fd] } END { n=0; for (k in open) n++; print n }')
    if [ "$DRC" = 4 ] && [ "$DSOCK" = 3 ] && [ "$DLEAK" = 0 ]; then
        PASS=$((PASS+1)); echo "  PASS: a failed retry closes its socket (3 sockets opened, none left open)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: retry socket leak: rc=$DRC sockets=$DSOCK left-open=$DLEAK [$(printf '%s' "$DOUT" | tr '\n' '|' | cut -c1-300)]"
    fi
else
    dskip "the retry-socket-closed row"
fi
# 5. found at the SAME address: no retry, the original failure is the answer
"$ARSHB" save same 127.0.0.1 "$DCL" "$DHPK" >/dev/null 2>&1
dresp plain 20
DOUT=$("$ARSHB" --to "127.0.0.1:$DRP" -p same echo x 2>&1); DRC=$?
dresp_done
if [ "$DRC" = 2 ] && [ "$(printf '%s\n' "$DOUT" | grep -c 'arshcli: connect failed')" = 1 ] && ! printf '%s' "$DOUT" | grep -q 'moved to\|E396'; then
    PASS=$((PASS+1)); echo "  PASS: rediscovered at the address that just failed, the failure stands (no retry)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: same address: rc=$DRC [$(printf '%s' "$DOUT" | tr '\n' '|')]"
fi
# 5b. a rediscovery that cannot even START (its UDP socket refused, injected
#    EMFILE under strace) is its own failure: "socket failed", exit 2, no E396,
#    and NO further connect -- a "found" read from a discovery that never ran
#    would connect to whatever the address buffer held (it was 0.0.0.0).
#    sendto is injected to fail too, so a regression still sends nothing.
if strace -qq -e trace=none -e inject=socket:error=EMFILE:when=2 -e inject=sendto:error=EPERM true >/dev/null 2>&1; then
    DOUT=$(strace -qq -f -e trace=socket -e inject=socket:error=EMFILE:when=2 -e inject=sendto:error=EPERM \
        "$ARSHB" --to "127.0.0.1:$DRP" -p same echo x 2>&1); DRC=$?
    DSN=$(printf '%s\n' "$DOUT" | grep -c '^socket(')
    if [ "$DRC" = 2 ] && [ "$DSN" = 2 ] && printf '%s\n' "$DOUT" | grep -qx 'arshcli: socket failed' \
       && [ "$(printf '%s\n' "$DOUT" | grep -c 'arshcli: connect failed')" = 1 ] && ! printf '%s' "$DOUT" | grep -q 'E396'; then
        PASS=$((PASS+1)); echo "  PASS: a saved-profile rediscovery that cannot make its socket says so (exit 2), not E396, and connects nowhere else"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: rediscovery setup failure: rc=$DRC sockets=$DSN [$(printf '%s' "$DOUT" | tr '\n' '|' | cut -c1-300)]"
    fi
else
    dskip "the rediscovery setup-failure row"
fi
# 6. an explicit address never discovers (the fake phone must hear nothing)
dresp plain 4
DOUT=$("$ARSHB" --to "127.0.0.1:$DRP" exec 127.0.0.1 "$DCL" "$DHPK" true 2>&1); DRC=$?
wait "$DRPID" 2>/dev/null
if [ "$DRC" = 2 ] && grep -q '^disc-respond: no probe$' "$AW/dresp.log" && ! printf '%s' "$DOUT" | grep -q 'E396'; then
    PASS=$((PASS+1)); echo "  PASS: exec <ip> never discovers"
else
    FAIL=$((FAIL+1)); echo "  FAIL: exec discovered: rc=$DRC phone [$(tr '\n' '|' < "$AW/dresp.log")]"
fi
# 7. the rewrite changes ONLY the address: a store with two profiles and no
#    default keeps no default (acfg_set would otherwise promote the profile it
#    touched). Its own throwaway store, holding the gate's temporary id.
DND="$AW/nodef"; mkdir -p "$DND/arsh"; chmod 700 "$DND/arsh"
cp "$XDG_CONFIG_HOME/arsh/id" "$DND/arsh/id"; chmod 600 "$DND/arsh/id"
printf 'profile other 10.0.0.9 2222 %s\nprofile phone 127.0.0.2 %s %s\n' "$DHPK" "$DSP" "$DHPK" > "$DND/arsh/config"; chmod 600 "$DND/arsh/config"
DXDG="$XDG_CONFIG_HOME"; export XDG_CONFIG_HOME="$DND"
dmove shell-serve "$DSP" "$DHSK" -p phone echo nodef-ok
DLS=$("$ARSHB" list 2>&1)
export XDG_CONFIG_HOME="$DXDG"
if [ "$DRC" = 0 ] && grep -q "^profile other 10.0.0.9 2222 $DHPK\$" "$DND/arsh/config" && printf '%s\n' "$DOUT" | grep -qx 'nodef-ok' && grep -q "^profile phone 127.0.0.1 $DSP $DHPK\$" "$DND/arsh/config" \
   && ! grep -q '^default' "$DND/arsh/config" && printf '%s\n' "$DLS" | grep -qF '(no default -- `arsh default <name>`)'; then
    PASS=$((PASS+1)); echo "  PASS: a rediscovered profile in a store with no default is rewritten, the store still has no default and the other profile survives"
else
    FAIL=$((FAIL+1)); echo "  FAIL: no-default store: rc=$DRC [$(printf '%s' "$DOUT" | tr '\n' '|' | cut -c1-200)] config [$(tr '\n' '|' < "$DND/arsh/config")]"
fi
rm -rf "$DND"
echo "  NOTE: arsh discovery strace/ip rows skipped on this host: $DSKIP of 6"
"$ARSHB" forget wk >/dev/null 2>&1; "$ARSHB" forget sig >/dev/null 2>&1; "$ARSHB" forget same >/dev/null 2>&1; "$ARSHB" forget phone >/dev/null 2>&1

unset XDG_CONFIG_HOME
rm -rf "$AW"

# @@section licence
APX_SEEN="$APX_SEEN licence"
echo "=== licence: every source file names its licence ==="
# EVERY SOURCE FILE CARRIES AN SPDX LINE OR IS IN THE MANIFEST. ApexRift is
# GPL-3.0-only; the KernRift copies in std/, the app toolkit and the Apex Sans
# font are Apache-2.0 (NOTICE). A file whose bytes are pinned -- a vendored copy
# the vendored-std row compares with KernRift, generated output, a fixture whose
# line numbers a row asserts -- cannot take a line, and is listed in .reuse/dep5
# instead. tools/check_spdx.py reads both. BOOTS NOTHING.
LIC_PIN="$DIR/ci/.krc/kernrift/std"
LIC_OUT="$(python3 "$DIR/tools/check_spdx.py" "$DIR" --kernrift-std "$LIC_PIN" 2>&1)"
if [ -d "$LIC_PIN" ] && printf '%s\n' "$LIC_OUT" | grep -q '^ok [0-9]* files: '; then
    PASS=$((PASS+1)); echo "  PASS: every source file names its licence: ${LIC_OUT#ok }"
else
    FAIL=$((FAIL+1)); echo "  FAIL: the licence check${LIC_PIN:+ (pinned std: $LIC_PIN)}:"; printf '%s\n' "$LIC_OUT" | head -8 | sed 's/^/      /'
fi
# AND IT CAN SAY NO. Each mutant is a scratch copy of the files the checker
# reads, with ONE thing broken; the checker must go red AND name that thing.
# The unbroken copy must pass first, or a red mutant proves only that the
# scratch was incomplete.
lic_copy() {  # <dest>: the tree's source files, the manifest and the licence texts
    ( cd "$DIR" && python3 -c 'import sys; sys.path.insert(0, "tools"); import check_spdx as c; print("\n".join(c.walk(".")))' \
        | { cat; echo .reuse/dep5; ls LICENSES/* LICENSE LICENSE-EXCEPTION NOTICE; } | tar -c -T - ) | ( cd "$1" && tar -x )
}
LIC_W="$(mktemp -d)"; lic_copy "$LIC_W"
if python3 "$DIR/tools/check_spdx.py" "$LIC_W" --kernrift-std "$LIC_PIN" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "  PASS: licence self-test: the unbroken scratch copy passes"
else
    FAIL=$((FAIL+1)); echo "  FAIL: licence self-test: the unbroken scratch copy fails: $(python3 "$DIR/tools/check_spdx.py" "$LIC_W" --kernrift-std "$LIC_PIN" 2>&1 | head -2 | tr '\n' ' ')"
fi
lic_mutant() {  # <description> <expected FAIL line, fixed string> <shell run inside the copy>
    local w; w="$(mktemp -d)"; cp -a "$LIC_W/." "$w/"
    ( cd "$w" && eval "$3" )
    local o; o="$(python3 "$DIR/tools/check_spdx.py" "$w" --kernrift-std "$LIC_PIN" 2>&1)"; local rc=$?
    if [ "$rc" = 1 ] && printf '%s\n' "$o" | grep -qxF "FAIL: $2"; then
        PASS=$((PASS+1)); echo "  PASS: licence self-test: $1 turns it red: $2"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: licence self-test: $1 gave rc=$rc [$(printf '%s' "$o" | head -3 | tr '\n' '|')], want [FAIL: $2]"
    fi
    rm -rf "$w"
}
lic_mutant 'kernel.kr with its SPDX line removed' 'NO-SPDX kernel.kr' \
    "sed -i '/^\/\/ SPDX-License-Identifier: GPL-3.0-only\$/d' kernel.kr"
lic_mutant 'a wrong identifier in std/ui.kr' "BAD-ID std/ui.kr 'GPL-2.0-only'" \
    "sed -i 's|^// SPDX-License-Identifier: Apache-2.0\$|// SPDX-License-Identifier: GPL-2.0-only|' std/ui.kr"
# The paragraph that lists std/ps2.kr, by its first line: the checker names a manifest entry by it.
LIC_L="$(grep -n '^Files: std/color.kr ' "$DIR/.reuse/dep5" | cut -d: -f1)"
lic_mutant 'a stale manifest entry (std/ps2.kr deleted)' "STALE .reuse/dep5:$LIC_L std/ps2.kr names no file" \
    "rm std/ps2.kr"
lic_mutant 'a manifest-listed std/ps2.kr that also takes an SPDX line' 'BOTH std/ps2.kr has an SPDX line and a manifest entry' \
    "sed -i '1i // SPDX-License-Identifier: Apache-2.0' std/ps2.kr"
lic_mutant 'a new copy of KernRift std/args.kr marked GPL' 'KR-NOT-APACHE std/args.kr is GPL-3.0-only' \
    "{ echo '// SPDX-License-Identifier: GPL-3.0-only'; cat '$LIC_PIN/args.kr'; } > std/args.kr"
lic_mutant 'a file with no SPDX line and no manifest entry (tools/new.py)' 'NO-SPDX tools/new.py' \
    "printf 'print(1)\n' > tools/new.py"
lic_mutant 'a manifest licence outside the allowed set' "BAD-ID .reuse/dep5:$LIC_L 'MIT'" \
    "sed -i '0,/^License: Apache-2.0\$/ s//License: MIT/' .reuse/dep5"
rm -rf "$LIC_W"

# @@section ui-host
APX_SEEN="$APX_SEEN ui-host"
echo "=== ui-host: SP1's host rows (font, toolkit, error registry) ==="
# BOOTS NOTHING, so `APEX_ONLY=ui-host` needs no gate lock and no `compile`.
# Every row here prints `PASS: <ID> ...` / `FAIL: <ID> ...`, and
# tools/mutate_ui.sh judges a mutant by that FAIL line. Scratch lives in $UW,
# made fresh here and removed at the end (the $AW pattern of `arsh`).
UW="$DIR/.uihost"; rm -rf "$UW"; mkdir -p "$UW"
# COUNTED SKIPS: a row that cannot be armed yet prints `SKIP: <ID> (<reason>)` through uw_skip,
# which records the ID. S-SKIP (end of section) demands that the recorded set is exactly the
# declared one, so a row left unarmed after the freeze goes red.
UWSKIP=0; UWSKIPS=""
uw_skip () { UWSKIP=$((UWSKIP+1)); UWSKIPS="$UWSKIPS $1"; echo "  SKIP: $1 ($2)"; }
# fz_get <key>: the value of the ONE docs/FONT.md line `<key>: <value>`, or @@<n> when the count is not 1
fz_get () { awk -v k="$1:" 'index($0, k " ") == 1 { n++; v = substr($0, length(k) + 2) } END { if (n == 1) print v; else print "@@" n + 0 }' "$DIR/docs/FONT.md"; }
# --- F1a: tools/fontgen.kr, the host error block 443-461, the bad-source corpus ---
# THE REFUSAL TABLE IS DERIVED, never a range: R is the registry's host rows whose
# `raised by` names fontgen, C is the constants tools/fontgen.kr declares, F is
# the fixtures under tests/fontsrc plus the three codes that need none (443 no
# such file, 444 an output stage, 461 a bad command line). R = C = F or the row
# says which codes differ. The registry is read ONCE here, for both the codes and
# their names, so H5.1 below needs no second reader of docs/ERRORS.md.
H50_ROWS="$(awk '/^\| [0-9]+ \|/ { s=$0; sub(/[ \t\r]+$/,"",s); if (s !~ /\|$/) next; sub(/\|$/,"",s); sub(/\|[^|]*$/,"",s); r=s; sub(/.*\|/,"",r); if (r !~ /fontgen/) next; n=$0; sub(/^\| /,"",n); sub(/ .*/,"",n); nm=$0; sub(/^\| [0-9]+ \| `?/,"",nm); sub(/[` ].*/,"",nm); print n, nm }' "$DIR/docs/ERRORS.md")"
H50_R="$(comm -12 <(printf '%s\n' "$H50_ROWS" | cut -d' ' -f1 | LC_ALL=C sort -u) <(errdoc_codes host | LC_ALL=C sort -u))"
H50_C="$(grep -oE '^static uint64 E_FONT_[A-Z_]+ *= *[0-9]+' "$DIR/tools/fontgen.kr" | sed 's/.*= *//' | LC_ALL=C sort -u)"
H50_F="$( { for f in "$DIR"/tests/fontsrc/bad_*.strokes; do b="${f##*/bad_}"; echo "${b%.strokes}"; done; echo 443; echo 444; echo 461; } | LC_ALL=C sort -u)"
if [ -n "$H50_R" ] && [ "$H50_R" = "$H50_C" ] && [ "$H50_R" = "$H50_F" ]; then
    PASS=$((PASS+1)); echo "  PASS: H5.0 the registry's fontgen rows, fontgen.kr's constants and the corpus are one set ($(printf '%s\n' "$H50_R" | wc -l) = $(printf '%s\n' "$H50_C" | wc -l) = $(printf '%s\n' "$H50_F" | wc -l))"
else
    FAIL=$((FAIL+1)); echo "  FAIL: H5.0 registry [$(printf '%s' "$H50_R" | tr '\n' ' ')] constants [$(printf '%s' "$H50_C" | tr '\n' ' ')] corpus [$(printf '%s' "$H50_F" | tr '\n' ' ')]; registry-only [$(comm -23 <(printf '%s\n' "$H50_R") <(printf '%s\n' "$H50_C") | tr '\n' ' ')] constants-only [$(comm -13 <(printf '%s\n' "$H50_R") <(printf '%s\n' "$H50_C") | tr '\n' ' ')] corpus-vs-registry [$(comm -3 <(printf '%s\n' "$H50_F") <(printf '%s\n' "$H50_R") | tr '\n' ' ')]"
fi
UWFG="$UW/fontgen"
if "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/fontgen.kr" -o "$UWFG" >"$UW/fontgen_build.txt" 2>&1; then
    # H5.1: each refusal prints ONE line, `fontgen: E<c> <NAME>: <detail> (<file>:<line>)`,
    # and nothing else on stderr or stdout (461 adds its usage text after the line),
    # with the exit status the code carries. Every fixture NAMES ITS OWN LINE in its
    # first line (`# E<c> line <N>`) and the printed line must be exactly that, so a
    # refusal that cites the wrong line cannot pass. The status comes from a case of
    # exactly three arms. 444 and 460 are the output stage (Task F1b) and run the
    # generator itself, with --partial because the fixtures hold a few glyphs.
    h51_run () {  # h51_run <code> <name> <exitwant> <locregex> <label> <args...>
        local c="$1" nm="$2" rcw="$3" loc="$4" lab="$5" err out got n
        shift 5
        # H51_UL, when set, is an address-space limit in KiB for this one run (ulimit -v
        # in a subshell, so the gate itself is never limited)
        # H51_FSZ, when set, is a file-size limit in KiB (ulimit -f) with SIGXFSZ ignored,
        # so a write past it fails with EFBIG instead of killing the tool: a SHORT WRITE
        err="$( ( if [ -n "${H51_UL:-}" ]; then ulimit -v "$H51_UL" || exit 99; fi; if [ -n "${H51_FSZ:-}" ]; then trap '' XFSZ; ulimit -f "$H51_FSZ" || exit 99; fi; exec "$UWFG" "$@" ) 2>"$UW/h51.err" >"$UW/h51.out"; echo $? >"$UW/h51.rc"; cat "$UW/h51.err")"
        got="$(cat "$UW/h51.rc")"; out="$(cat "$UW/h51.out")"
        n="$(printf '%s\n' "$err" | grep -c '^fontgen: E')"
        local ok=0
        if [ "$got" = "$rcw" ] && [ "$n" = 1 ] && [ -z "$out" ] \
           && printf '%s\n' "$err" | head -1 | grep -qE "^fontgen: E$c $nm: .*${H51_DET:-}.* \(.*$loc\)\$"; then
            if [ "$c" = 461 ] || [ "$(printf '%s\n' "$err" | wc -l)" = 1 ]; then ok=1; fi
        fi
        if [ "$ok" = 1 ]; then
            PASS=$((PASS+1)); echo "  PASS: H5.1 E$c $nm is refused with one line, exit $rcw ($lab)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: H5.1 E$c $nm ($lab): exit $got (want $rcw), $n E-lines, stdout [$(printf '%s' "$out" | head -c 60)], stderr [$(printf '%s' "$err" | head -2 | tr '\n' '|' | cut -c1-200)]"
        fi
    }
    h51_fixture_line () {  # the `# E<c> line <N>` first line of a fixture: prints N, or nothing
        sed -n "1s/^# E$2 line \([0-9][0-9]*\)\$/\1/p" "$1"
    }
    for H51_C in $H50_R; do
        H51_NAME="$(printf '%s\n' "$H50_ROWS" | awk -v c="$H51_C" '$1 == c { print $2 }')"
        case "$H51_C" in 461) H51_RC=2 ;; 444|460) H51_RC=1 ;; *) H51_RC=1 ;; esac
        case "$H51_C" in
            # The directory below must live on a filesystem whose directory size can be READ (ext4, btrfs, xfs),
            # so that the PROBE READ in fp_slurp is the refusal under test (mutant R89 proves it). On tmpfs (a
            # tmpfs /tmp on kernel 7.0.0-43) or a merged overlay directory, file_size fails first and the message
            # is "cannot read the source's size": this row goes red there by design, never silently green.
            443) h51_run 443 "$H51_NAME" 1 ':0' nonexistent --check /nonexistent/x.strokes
                 H51_DET='not a regular file' h51_run 443 "$H51_NAME" 1 ':0' 'a directory, poisoned' --check --poison /usr ;;
            444) # the output directory is missing; then a write that is cut short (a file-size limit)
                 H51_GM="$DIR/tests/fontsrc/good_min.strokes"
                 H51_DET='cannot create' h51_run 444 "$H51_NAME" 1 ':0' 'the output directory is missing' "$H51_GM" /nonexistent/dir --partial
                 mkdir -p "$UW/h51o444"
                 H51_FSZ=1 H51_DET='short write' h51_run 444 "$H51_NAME" 1 ':0' 'a write cut short by a file-size limit' "$H51_GM" "$UW/h51o444" --partial ;;
            460) H51_FX="$DIR/tests/fontsrc/bad_460.strokes"
                 H51_LN="$(h51_fixture_line "$H51_FX" 460)"
                 if [ "$H51_LN" != 0 ]; then
                     FAIL=$((FAIL+1)); echo "  FAIL: H5.1 E460 $H51_NAME: bad_460.strokes has no first line '# E460 line 0'"; continue
                 fi
                 mkdir -p "$UW/h51o460"
                 h51_run 460 "$H51_NAME" 1 ':0' 'bad_460: the bitmaps pass 256 KiB' "$H51_FX" "$UW/h51o460" --partial ;;
            461) h51_run 461 "$H51_NAME" 2 '-:0' 'no arguments' ;;
            *)   H51_FX="$DIR/tests/fontsrc/bad_$H51_C.strokes"
                 H51_LN="$(h51_fixture_line "$H51_FX" "$H51_C")"
                 if [ -z "$H51_LN" ]; then
                     FAIL=$((FAIL+1)); echo "  FAIL: H5.1 E$H51_C $H51_NAME: bad_$H51_C.strokes has no first line '# E$H51_C line <N>'"; continue
                 fi
                 if [ "$H51_C" = 458 ]; then H51_FL=(--check); else H51_FL=(--check --partial); fi
                 h51_run "$H51_C" "$H51_NAME" "$H51_RC" ":$H51_LN" "bad_$H51_C, line $H51_LN" "${H51_FL[@]}" "$H51_FX" ;;
        esac
    done
    # THE VARIANTS: tests/fontsrc/var_<code>_<tag>.strokes, every OTHER trigger of a
    # code that has several. H5.0's corpus glob is bad_*, so these are not in the
    # one-fixture-per-code set; the code is the number in the name, the line the
    # one in the first line, and each is judged exactly as a bad_ fixture is. The
    # code must be one the registry says fontgen raises (it is looked up there).
    H51_NV=0
    for H51_FX in "$DIR"/tests/fontsrc/var_*.strokes; do
        H51_B="${H51_FX##*/var_}"; H51_B="${H51_B%.strokes}"; H51_C="${H51_B%%_*}"
        H51_NAME="$(printf '%s\n' "$H50_ROWS" | awk -v c="$H51_C" '$1 == c { print $2 }')"
        H51_LN="$(h51_fixture_line "$H51_FX" "$H51_C")"
        if [ -z "$H51_NAME" ] || [ -z "$H51_LN" ]; then
            FAIL=$((FAIL+1)); echo "  FAIL: H5.1 var_$H51_B: its code E$H51_C is not a fontgen row, or its first line is not '# E$H51_C line <N>'"; continue
        fi
        H51_NV=$((H51_NV+1))
        # an arm of a code that differs from its neighbour only in the detail names it
        case "$H51_B" in
            452_aliaspart)  H51_DET='names the part' ;;
            452_aliasalias) H51_DET='alias of an alias' ;;
            446_fontnone)   H51_DET='quoted name' ;;
            446_usenone)    H51_DET='use takes a part name' ;;
            446_dxops)      H51_DET='dx takes' ;;
            446_dyops)      H51_DET='dy takes' ;;
            447_atbad)      H51_DET='not a decimal' ;;
            447_constref)   H51_DET='not an @name' ;;
            448_after)      H51_DET='after the first record' ;;
            448_repeat)     H51_DET='repeated' ;;
            449_kw)         H51_DET='is expected' ;;
            454_empty)      H51_DET='empty stroke' ;;
            *)              H51_DET='' ;;
        esac
        H51_DET="$H51_DET" h51_run "$H51_C" "$H51_NAME" 1 ":$H51_LN" "var_$H51_B, line $H51_LN" --check --partial "$H51_FX"
    done
    if [ "$H51_NV" = 82 ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.1 $H51_NV variant fixtures ran (exactly 82)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.1 only $H51_NV variant fixtures ran, 82 expected"
    fi
    # Repeated flags are refused (461), each flag on its own.
    for H51_FLG in --check --refs --partial --poison; do
        H51_DET="$H51_FLG given twice" h51_run 461 E_FONT_USAGE 2 '-:0' "$H51_FLG twice" "$H51_FLG" "$H51_FLG" "$DIR/tests/fontsrc/good_crlf.strokes"
    done
    # Every other 461 arm of the command line, one run each.
    H51_GOOD="$DIR/tests/fontsrc/good_crlf.strokes"
    H51_DET='unknown flag' h51_run 461 E_FONT_USAGE 2 '-:0' 'an unknown flag' --bogus
    H51_DET='exclusive' h51_run 461 E_FONT_USAGE 2 '-:0' '--check with --refs' --check --refs "$H51_GOOD"
    H51_DET='does not take --partial' h51_run 461 E_FONT_USAGE 2 '-:0' '--refs with --partial' --refs --partial "$H51_GOOD"
    H51_DET='does not take --poison' h51_run 461 E_FONT_USAGE 2 '-:0' '--refs with --poison' --refs --poison "$H51_GOOD"
    H51_DET='no source file' h51_run 461 E_FONT_USAGE 2 '-:0' '--check with no source' --check
    H51_DET='no outdir' h51_run 461 E_FONT_USAGE 2 '-:0' '--check given an outdir' --check "$H51_GOOD" "$UW/out"
    H51_DET='expected <src> <outdir>' h51_run 461 E_FONT_USAGE 2 '-:0' 'a generate run with one path' "$H51_GOOD"
    # E473: an allocation that fails is a coded refusal, never a write through a null
    # pointer (krc's alloc returns 0 when its mmap fails). One glyph of 20 000 dot
    # lines needs ~80 MB in 4 KiB maps; the same file validates unlimited, and under
    # ulimit -v 40000 it must be refused, with or without --poison.
    { sed -n 2,5p "$DIR/tests/fontsrc/bad_445.strokes"; echo 'glyph U+0041 adv 600'
      awk 'BEGIN { for (i = 0; i < 20000; i++) print "  dot 100 100" }'; echo end; } > "$UW/big.strokes"
    BIG_OUT="$("$UWFG" --check --partial "$UW/big.strokes" 2>&1)"; BIG_RC=$?
    if [ "$BIG_RC" = 0 ] && [ "$BIG_OUT" = ok ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.1 a 20 000-item glyph validates with no limit"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.1 the 20 000-item glyph is not valid unlimited: exit $BIG_RC [$(printf '%s' "$BIG_OUT" | head -c 120)]"
    fi
    H512_P0=$PASS; H512_473=0
    H51_UL=40000 h51_run 473 E_TOOL_NO_MEMORY 1 ':0' 'ulimit -v 40000' --check --partial "$UW/big.strokes"
    [ "$PASS" -gt "$H512_P0" ] && H512_473=1   # H5.12's trigger for 473 (no new run)
    H51_UL=40000 h51_run 473 E_TOOL_NO_MEMORY 1 ':0' 'ulimit -v 40000, poisoned' --check --poison --partial "$UW/big.strokes"
    # THE ACCEPTING SIDE of every inclusive bound: sources sitting exactly ON each edge
    # must validate. good_edges_a: em 2000, pen = em/50, adv = 2 em, a 63-byte font
    # name, a 31-byte part and const name, a 6-digit U+, +4000 and -4000 literals,
    # use nesting of exactly 4, a dot exactly on each of the four ink edges.
    # good_edges_b: em 256 and top - bottom = 2 em exactly. good_edges_c: pen = em/5.
    for H51_G in a b c; do
        H51_GOUT="$("$UWFG" --check --partial "$DIR/tests/fontsrc/good_edges_$H51_G.strokes" 2>&1)"; H51_GRC=$?
        if [ "$H51_GRC" = 0 ] && [ "$H51_GOUT" = ok ]; then
            PASS=$((PASS+1)); echo "  PASS: H5.1 good_edges_$H51_G validates (every bound accepts its own edge)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: H5.1 good_edges_$H51_G: exit $H51_GRC [$(printf '%s' "$H51_GOUT" | head -c 160)]"
        fi
    done
    # A byte-order mark is skipped (a Windows editor writes one); a source that starts
    # with it validates and lists exactly as without it.
    { printf '\xef\xbb\xbf'; cat "$DIR/tests/fontsrc/good_crlf.strokes"; } > "$UW/bom.strokes"
    BOM_OUT="$("$UWFG" --check --partial "$UW/bom.strokes" 2>&1)"; BOM_RC=$?
    if [ "$BOM_RC" = 0 ] && [ "$BOM_OUT" = ok ] && [ "$("$UWFG" --refs "$UW/bom.strokes" | wc -l)" -ge 3 ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.1 a UTF-8 byte-order mark is skipped"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.1 BOM source: exit $BOM_RC, output [$(printf '%s' "$BOM_OUT" | head -c 160)]"
    fi
    # A refusal echoes a bad token bounded (40 bytes then ...) and with every byte
    # outside 0x20..0x7E as \xHH: no raw control byte, no 300 KB token on a terminal.
    { sed -n 2,5p "$DIR/tests/fontsrc/bad_445.strokes"; printf '\033[31m%0300d 1\n' 0; } > "$UW/echo.strokes"
    ECHO_ERR="$("$UWFG" --check --partial "$UW/echo.strokes" 2>&1 >/dev/null)"
    if printf '%s' "$ECHO_ERR" | grep -q '^fontgen: E445 ' && [ "$(printf '%s' "$ECHO_ERR" | wc -c)" -lt 250 ] \
       && printf '%s' "$ECHO_ERR" | grep -qF "'\\x1B[31m" && printf '%s' "$ECHO_ERR" | grep -qF "...'" \
       && ! printf '%s' "$ECHO_ERR" | LC_ALL=C grep -q "$(printf '\033')"; then
        PASS=$((PASS+1)); echo "  PASS: H5.1 a bad token is echoed bounded and escaped"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.1 echo of a bad token: [$(printf '%s' "$ECHO_ERR" | head -c 200 | cat -v)]"
    fi
    # RF1 (Review Focus 1): a source with CRLF line endings and no final newline
    # parses exactly like the LF one -- CR is whitespace, EOF ends the last line.
    # Measured against a real LF copy: --refs lists the same thing byte for byte.
    tr -d '\r' < "$DIR/tests/fontsrc/good_crlf.strokes" > "$UW/good_lf.strokes"
    RF1_OUT="$("$UWFG" --check --partial "$DIR/tests/fontsrc/good_crlf.strokes" 2>&1)"; RF1_RC=$?
    "$UWFG" --refs "$DIR/tests/fontsrc/good_crlf.strokes" > "$UW/refs_crlf.txt" 2>&1
    "$UWFG" --refs "$UW/good_lf.strokes" > "$UW/refs_lf.txt" 2>&1
    if [ "$RF1_RC" = 0 ] && [ "$RF1_OUT" = ok ] && [ "$(tail -c 1 "$DIR/tests/fontsrc/good_crlf.strokes" | od -An -c | tr -d ' ')" = d ] \
       && grep -q $'\r' "$DIR/tests/fontsrc/good_crlf.strokes" && ! grep -q $'\r' "$UW/good_lf.strokes" \
       && [ "$(wc -l < "$UW/refs_crlf.txt")" -ge 3 ] && cmp -s "$UW/refs_crlf.txt" "$UW/refs_lf.txt"; then
        PASS=$((PASS+1)); echo "  PASS: RF1 a CRLF source with no final newline validates and lists like the LF one"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: RF1 good_crlf.strokes: exit $RF1_RC, output [$(printf '%s' "$RF1_OUT" | head -2 | cut -c1-160)], refs differ or are short"
    fi

    # ---- F1b: the rasteriser, the writer, --poison, the seed, font_check ----------
    # EVERY ROW BELOW RUNS ON A FRESH GENERATION in $UW, never on the checked-in
    # std/font_data_*.kr, so a mutant of the generator is seen. The one exception is
    # H4's last comparison, which is exactly "the checked-in data is what the tool
    # makes". coverage: partial|complete (docs/FONT.md) says whether --partial is used.
    FB_SEED="$DIR/tools/fonts/apexsans.strokes"
    FB_COV="$(grep -E '^coverage: (partial|complete)$' "$DIR/docs/FONT.md")"
    FB_NCOV="$(printf '%s\n' "$FB_COV" | grep -c .)"
    FB_PART=()
    [ "$FB_COV" = "coverage: partial" ] && FB_PART=(--partial)
    FB_KFLAGS=(--asm-strict --arch=x86_64 --target=linux --emit=elfexe)
    # fb_gen <src> <outdir> [extra flags]: generate, true iff exit 0 and the three files exist
    fb_gen () {
        local src="$1" out="$2"; shift 2
        mkdir -p "$out"
        "$UWFG" "$src" "$out" "$@" >"$out/.gen.out" 2>&1 || return 1
        [ -s "$out/font_data_16.kr" ] && [ -s "$out/font_data_24.kr" ] && [ -s "$out/font_data_32.kr" ]
    }
    # fb_check_build <dir>: a font_check built INSIDE <dir>/tools so that ../std/ is <dir>/std
    fb_check_build () {
        mkdir -p "$1/tools" "$1/std"; cp "$DIR/tools/font_check.kr" "$1/tools/font_check.kr"
        cp "$DIR/std/font_aa.kr" "$DIR/std/fb.kr" "$1/std/"
        "$KRC" "${FB_KFLAGS[@]}" "$1/tools/font_check.kr" -o "$1/fc" >"$1/fc_build.txt" 2>&1
    }
    # H4: the generator is deterministic, and the checked-in data is its output.
    FB_T0="$(date +%s.%N)"
    FB_G1=0; fb_gen "$FB_SEED" "$UW/gen/std" "${FB_PART[@]}" || FB_G1=1
    FB_T1="$(date +%s.%N)"
    FB_G2=0; fb_gen "$FB_SEED" "$UW/h4b" "${FB_PART[@]}" --poison || FB_G2=1
    FB_SECS="$(awk -v a="$FB_T0" -v b="$FB_T1" 'BEGIN { printf "%.2f", b - a }')"
    FB_H4=1; FB_H4W=""
    [ "$FB_NCOV" = 1 ] || { FB_H4=0; FB_H4W="$FB_H4W docs/FONT.md has $FB_NCOV coverage: lines, not 1;"; }
    [ "$FB_G1" = 0 ] || { FB_H4=0; FB_H4W="$FB_H4W the plain run failed [$(head -c 200 "$UW/gen/std/.gen.out" 2>/dev/null)];"; }
    [ "$FB_G2" = 0 ] || { FB_H4=0; FB_H4W="$FB_H4W the --poison run failed [$(head -c 200 "$UW/h4b/.gen.out" 2>/dev/null)];"; }
    if [ "$FB_H4" = 1 ]; then
        for FB_N in 16 24 32; do
            cmp -s "$UW/gen/std/font_data_$FB_N.kr" "$UW/h4b/font_data_$FB_N.kr" || { FB_H4=0; FB_H4W="$FB_H4W font_data_$FB_N.kr differs between a plain and a --poison run (an output byte depends on uninitialised heap);"; }
            cmp -s "$UW/gen/std/font_data_$FB_N.kr" "$DIR/std/font_data_$FB_N.kr" || { FB_H4=0; FB_H4W="$FB_H4W font_data_$FB_N.kr differs from the checked-in std/font_data_$FB_N.kr;"; }
        done
    fi
    # THE TIME IS PRINTED WHETHER H4 PASSES OR FAILS (a failing run is the likely slow one)
    echo "  H4 fontgen ${FB_SECS} s"
    if awk -v s="$FB_SECS" 'BEGIN { exit !(s > 60) }'; then echo "  NOTE: H4 fontgen took ${FB_SECS} s, over the 60 s finding threshold (SPEC 6.3)"; fi
    if [ "$FB_H4" = 1 ]; then
        PASS=$((PASS+1)); echo "  PASS: H4 fontgen is deterministic: plain = --poison = the checked-in std/font_data_{16,24,32}.kr (fontgen ${FB_SECS} s)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H4$FB_H4W"
    fi
    # H5.2: good_min (--partial) and good_thin generate with exit 0, every output is
    # well formed (an independent Python judge recomputes the lengths and the FNVs),
    # and font_check's `thin` mode shows the pen floor lifted good_thin's pen (below).
    FB_G3=0; fb_gen "$DIR/tests/fontsrc/good_min.strokes" "$UW/gen_min" --partial || FB_G3=1
    FB_G4=0; fb_gen "$DIR/tests/fontsrc/good_thin.strokes" "$UW/gen_thin/std" --partial || FB_G4=1
    # fb_form <dir> <source> <alias pairs, hex "aa:bb ...">: the independent Python judge. It reads
    # each generated file as TEXT (shape, header comment, LEN, FNV, literal), recomputes the
    # lengths and FNVs, and parses the ARF1 blob on its own: header fields, the glyph table
    # in ascending codepoint order with tofu LAST (cp 0xFFFFFFFF, tofu_index = count - 1), an
    # empty glyph's w = h = 0, every bitmap inside the data, the bitmap area a multiple of 4
    # and exactly the distinct bitmaps' size, and each alias equal to its target in every
    # field but cp (the offset included).
    fb_form () {
        python3 -I - "$1" "$2" "$3" <<'PYEOF'
import re, struct, sys
d, src, aliases = sys.argv[1], sys.argv[2], sys.argv[3].split()
def fnv(b):
    h = 14695981039346656037
    for x in b:
        h = ((h ^ x) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h
sb = open(src, 'rb').read()
base = src.rsplit('/', 1)[-1]
bad = []
for n in (16, 24, 32):
    t = open('%s/font_data_%d.kr' % (d, n)).read()
    L = t.split('\n')
    if len(L) != 8 or L[7] != '' or L[3] != '' or L[4] != 'fn fd%d_blob() -> uint64 {' % n or L[6] != '}':
        bad.append('%d: shape' % n); continue
    m = re.fullmatch(r'// GENERATED by tools/fontgen.kr from %s \(source FNV-1a 64 ([0-9a-f]{16})\) -- do not edit' % re.escape(base), L[0])
    ln = re.fullmatch(r'static uint64 FD%d_LEN = ([0-9]+)' % n, L[1])
    fn = re.fullmatch(r'static uint64 FD%d_FNV = 0x([0-9a-f]{16})' % n, L[2])
    bm = re.fullmatch(r'    return "((?:\\x[0-9a-f]{2})*)"', L[5])
    if not (m and ln and fn and bm):
        bad.append('%d: header, LEN, FNV or literal malformed' % n); continue
    blob = bytes(int(x, 16) for x in re.findall(r'\\x([0-9a-f]{2})', bm.group(1)))
    if int(m.group(1), 16) != fnv(sb): bad.append('%d: source FNV' % n)
    if len(blob) != int(ln.group(1)): bad.append('%d: LEN %s != %d' % (n, ln.group(1), len(blob)))
    if fnv(blob) != int(fn.group(1), 16): bad.append('%d: blob FNV' % n)
    if blob[:4] != b'ARF1': bad.append('%d: magic' % n); continue
    px, asc, desc, lh, cnt, tofu = struct.unpack('<6H', blob[4:16])
    if px != n: bad.append('%d: px field %d' % (n, px))
    if tofu != cnt - 1: bad.append('%d: tofu_index %d of %d' % (n, tofu, cnt))
    if lh < asc + desc - 1: bad.append('%d: line height %d < ascent %d + descent %d - 1' % (n, lh, asc, desc))
    area = 16 + 12 * cnt
    if len(blob) < area or (len(blob) - area) % 4: bad.append('%d: bitmap area not a multiple of 4' % n); continue
    recs = []
    for i in range(cnt):
        recs.append(struct.unpack('<IHbbBBH', blob[16 + 12 * i:28 + 12 * i]))
    cps = [r[0] for r in recs]
    if cps[-1] != 0xFFFFFFFF: bad.append('%d: the last record is not tofu' % n)
    if cps[:-1] != sorted(set(cps[:-1])): bad.append('%d: codepoints not strictly ascending' % n)
    used = set()
    for r in recs:
        w, h, off = r[4], r[5], r[6]
        if (w == 0) != (h == 0): bad.append('%d: U+%X has w=%d h=%d' % (n, r[0], w, h))
        if w and h:
            size = (((w + 3) // 4) * h + 3) // 4 * 4
            if area + off * 4 + size > len(blob): bad.append('%d: U+%X bitmap outside the data' % (n, r[0]))
            used.add((off, size))
    if sum(sz for _, sz in used) != len(blob) - area: bad.append('%d: bitmap area is not the distinct bitmaps (%d vs %d)' % (n, sum(sz for _, sz in used), len(blob) - area))
    by = {r[0]: r for r in recs}
    for pair in aliases:
        a, tg = [int(x, 16) for x in pair.split(':')]
        if a not in by or tg not in by or by[a][1:] != by[tg][1:]: bad.append('%d: alias U+%X is not U+%X in every field but cp' % (n, a, tg))
    if aliases and 0x20 in by and (by[0x20][4], by[0x20][5]) != (0, 0): bad.append('%d: space is not empty' % n)
print('ok' if not bad else 'BAD ' + '; '.join(bad))
PYEOF
    }
    FB_FORM=""; FB_FORM_MIN=""
    if [ "$FB_G1" = 0 ]; then FB_FORM="$(fb_form "$UW/gen/std" "$FB_SEED" "")"; fi
    if [ "$FB_G3" = 0 ]; then FB_FORM_MIN="$(fb_form "$UW/gen_min" "$DIR/tests/fontsrc/good_min.strokes" "397:48")"; fi
    FB_THINOUT=""; FB_THINRC=1; FB_MAINOUT=""; FB_MAINRC=1
    FB_BUILD_OK=1
    if [ "$FB_G1" = 0 ]; then fb_check_build "$UW/gen" || FB_BUILD_OK=0; else FB_BUILD_OK=0; fi
    if [ "$FB_G4" = 0 ]; then
        fb_check_build "$UW/gen_thin" || FB_BUILD_OK=0
    else FB_BUILD_OK=0; fi
    if [ "$FB_BUILD_OK" = 1 ]; then
        FB_MAINOUT="$("$UW/gen/fc" quality 2>&1)"; FB_MAINRC=$?
        FB_THINOUT="$("$UW/gen_thin/fc" thin 2>&1)"; FB_THINRC=$?
    fi
    # fb_ids <output> <ID>: "<n ok> <n FAIL>" lines of that ID
    fb_ids () { printf '%s\n' "$1" | awk -v id="$2" 'BEGIN { o = 0; f = 0 } index($0, id ": ok ") == 1 { o++ } index($0, id ": FAIL ") == 1 { f++ } END { print o, f }'; }
    if [ "$FB_G3" = 0 ] && [ "$FB_G4" = 0 ] && [ "$FB_FORM" = ok ] && [ "$FB_FORM_MIN" = ok ] && [ "$FB_BUILD_OK" = 1 ] && [ "$(fb_ids "$FB_THINOUT" H5.2)" = "6 0" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.2 good_min and good_thin generate; the outputs are well formed (LEN, FNV, source FNV recomputed; ARF1 header, table order, tofu last, bitmaps, an alias equal to its target); good_thin renders a solid pixel at every size"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.2 good_min exit $FB_G3, good_thin exit $FB_G4, form [${FB_FORM:-not checked}] / good_min [${FB_FORM_MIN:-not checked}], build $FB_BUILD_OK, thin H5.2 lines [$(fb_ids "$FB_THINOUT" H5.2)] (want 6 0): $(printf '%s\n' "$FB_THINOUT" | grep 'H5.2: FAIL' | head -2 | tr '\n' '|')"
    fi
    # H5.4: every run of non-zero pixels on a stem's sampled line is the canonical profile
    # (a table in font_check, derived from the pen, independent of the generator): the seed
    # at pen 90, and good_thin at pen 40 (profile 1 3 1 at every size, the pen floor).
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_MAINRC" = 0 ] && [ "$FB_THINRC" = 0 ] \
       && [ "$(fb_ids "$FB_MAINOUT" H5.4 | cut -d' ' -f2)" = 0 ] && [ "$(fb_ids "$FB_MAINOUT" H5.4 | cut -d' ' -f1)" -ge 1 ] \
       && [ "$(fb_ids "$FB_THINOUT" H5.4 | cut -d' ' -f2)" = 0 ] && [ "$(fb_ids "$FB_THINOUT" H5.4 | cut -d' ' -f1)" -ge 1 ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.4 stems are crisp at 16/24/32 px: seed [$(fb_ids "$FB_MAINOUT" H5.4 | cut -d' ' -f1) runs checked], good_thin [$(fb_ids "$FB_THINOUT" H5.4 | cut -d' ' -f1)]"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.4 build $FB_BUILD_OK, seed exit $FB_MAINRC, thin exit $FB_THINRC: $(printf '%s\n%s\n' "$FB_MAINOUT" "$FB_THINOUT" | grep 'H5.4: FAIL' | head -3 | tr '\n' '|')"
    fi
    # H5.4-neg: THE CHECKER REJECTS BAD DATA. Each case runs font_check over data that must
    # fail it, and pins the exact summary line (so a rule that stops firing changes a count):
    #   font under `thin`     the pen-90 stems are not the thin profile at 24 and 32 px
    #                         (shorter run, then equal-length different levels): of 10 lines a size
    #                         (4 V glyphs, 4 H glyphs, the solid l and -) all 8 stem lines are bad at
    #                         24 and 32 px and the 4 solid-pixel lines are ok, so 14/30 at F3 (3/15 on
    #                         the 12-glyph seed, where l and hyphen were missing for H5.2); F4 adds the dotless i
    #                         as a fifth V glyph: 11 lines a size, 15/33; F5 adds the Greek Eta (V) and Epsilon and Xi (H): 14 lines a size, 18/42
    #   good_thin under `quality`  the thin stems are not the pen-90 profile at 24 (longer) and 32
    #   neg_wide under `quality`   pen 130: a stem one pixel LONGER than the profile at 24 and 32 px
    #                              (the same leading levels), refused
    #   neg_narrow under `quality` pen 70: 32 px stems one pixel SHORTER (same leading levels),
    #                              refused; 16 px matches (the pen floor) and passes
    #   neg_blank under `thin`     glyphs that render nothing: no ink on the sampled line
    #   neg_none under `quality`   neither a V nor an H glyph present
    #   neg_vonly under `thin`     a V glyph but no H glyph, no hyphen
    fb_neg () {  # fb_neg <name> <source|-> <mode> <want summary>; "-" = the seed data already generated
        local nm="$1" src="$2" mode="$3" want="$4" dir out rc
        if [ "$src" = "-" ]; then dir="$UW/gen"; else
            dir="$UW/neg_$nm"; fb_gen "$src" "$dir/std" --partial || { echo "$nm: generation failed"; return 1; }
            fb_check_build "$dir" || { echo "$nm: font_check did not build"; return 1; }
        fi
        out="$("$dir/fc" "$mode" 2>&1)"; rc=$?
        if [ "$rc" = 1 ] && [ "$(printf '%s\n' "$out" | tail -1)" = "$want" ]; then return 0; fi
        echo "$nm: exit $rc, ends [$(printf '%s\n' "$out" | tail -1)] (want $want)"; return 1
    }
    FB_NEG_BAD=""
    FB_NEG_BAD="$FB_NEG_BAD $(fb_neg seed - thin 'font_check: 18/42 ok, 24 bad')"
    FB_NEG_BAD="$FB_NEG_BAD $(fb_neg thin "$DIR/tests/fontsrc/good_thin.strokes" quality 'font_check: 4/12 ok, 8 bad')"
    FB_NEG_BAD="$FB_NEG_BAD $(fb_neg blank "$DIR/tests/fontsrc/neg_blank.strokes" thin 'font_check: 0/12 ok, 12 bad')"
    FB_NEG_BAD="$FB_NEG_BAD $(fb_neg wide "$DIR/tests/fontsrc/neg_wide.strokes" quality 'font_check: 0/6 ok, 6 bad')"
    FB_NEG_BAD="$FB_NEG_BAD $(fb_neg narrow "$DIR/tests/fontsrc/neg_narrow.strokes" quality 'font_check: 2/6 ok, 4 bad')"
    FB_NEG_BAD="$FB_NEG_BAD $(fb_neg none "$DIR/tests/fontsrc/neg_none.strokes" quality 'font_check: 0/6 ok, 6 bad')"
    FB_NEG_BAD="$FB_NEG_BAD $(fb_neg vonly "$DIR/tests/fontsrc/neg_vonly.strokes" thin 'font_check: 6/12 ok, 6 bad')"
    if [ "$FB_BUILD_OK" = 1 ] && [ -z "$(printf '%s' "$FB_NEG_BAD" | tr -d ' ')" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.4-neg font_check refuses the wrong profile, a longer or shorter run, blank glyphs and a missing glyph set (7 cases, exact counts)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.4-neg build $FB_BUILD_OK:$FB_NEG_BAD"
    fi
    # H5.4-dot: a dot's point snaps on both axes, so a full stop's middle row and column are the
    # DOT profile (font_check derives it: 3 / 3 3 / 3 3 3). good_dot = an H (the V and H glyphs
    # `quality` demands: 2 per size) + a `.`: 6 + 6 assertions.
    FB_DOT_OK=0
    if fb_gen "$DIR/tests/fontsrc/good_dot.strokes" "$UW/gen_dot/std" --partial && fb_check_build "$UW/gen_dot"; then
        FB_DOTOUT="$("$UW/gen_dot/fc" quality 2>&1)"; FB_DOTRC=$?
        if [ "$FB_DOTRC" = 0 ] && [ "$(printf '%s\n' "$FB_DOTOUT" | tail -1)" = 'font_check: 12/12 ok, 0 bad' ] \
           && [ "$(printf '%s\n' "$FB_DOTOUT" | grep -c 'px dot, middle')" = 6 ]; then FB_DOT_OK=1; fi
    fi
    if [ "$FB_DOT_OK" = 1 ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.4-dot a full stop is one solid pixel at 16 px, 2x2 at 24, 3 wide at 32 (middle row and column)"
    else
        # print the FAILING dot lines (and the summary), not good_dot's passing H lines
        FAIL=$((FAIL+1)); echo "  FAIL: H5.4-dot exit ${FB_DOTRC:-?}: $(printf '%s\n' "${FB_DOTOUT:-did not generate or build}" | grep -E 'FAIL|^font_check:|did not' | head -4 | tr '\n' '|' | cut -c1-400)"
    fi
    # H5.4-tie: a source coordinate that scales to EXACTLY k*256+128 at a boundary target (em 768,
    # pen 64 = 2.0 px at 24 px) snaps toward +infinity. tests/fontsrc/tie768.strokes at 24 px: l has
    # left bearing 2 and - has top 7 (one pixel lower on a toward -infinity tie). Read by an
    # independent Python parser of the generated text.
    FB_TIE=""
    if fb_gen "$DIR/tests/fontsrc/tie768.strokes" "$UW/gen_tie" --partial; then
        FB_TIE="$(python3 -I - "$UW/gen_tie/font_data_24.kr" <<'PYEOF'
import re, struct, sys
t = open(sys.argv[1]).read()
blob = bytes(int(x, 16) for x in re.findall(r'\\x([0-9a-f]{2})', t))
cnt = struct.unpack('<H', blob[12:14])[0]
r = {}
for i in range(cnt):
    cp, adv, lsb, top, w, h, off = struct.unpack('<IHbbBBH', blob[16 + 12 * i:28 + 12 * i])
    r[cp] = (lsb, top)
print('ok' if r.get(0x6C, (None,))[0] == 2 and r.get(0x2D, (0, None))[1] == 7 else 'BAD l=%s -=%s' % (r.get(0x6C), r.get(0x2D)))
PYEOF
)"
    fi
    if [ "$FB_TIE" = ok ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.4-tie a tie at a pixel-boundary target (em 768, 24 px) snaps toward +infinity: l bearing 2, - top 7"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.4-tie [${FB_TIE:-did not generate}] (want l bearing 2, - top 7)"
    fi
    # the pinned count lines (disc_check pattern): any checker change re-pins the total, so
    # a dropped assertion shows. quality = 3 sizes x (V: l I H n ı Η, H: - = E Ε Ξ H) = 36 at F5 (24 at F3, 33 at F4), plus the full stop's middle row and column (6) = 42; thin = 3 x (l, I, -, = and two solid checks) = 18.
    FB_QPIN='font_check: 42/42 ok, 0 bad'; FB_TPIN='font_check: 18/18 ok, 0 bad'
    if [ "$(printf '%s\n' "$FB_MAINOUT" | tail -1)" = "$FB_QPIN" ] && [ "$(printf '%s\n' "$FB_THINOUT" | tail -1)" = "$FB_TPIN" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.4-count font_check pins '$FB_QPIN' (quality) and '$FB_TPIN' (thin)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.4-count quality ends [$(printf '%s\n' "$FB_MAINOUT" | tail -1)] (want $FB_QPIN), thin ends [$(printf '%s\n' "$FB_THINOUT" | tail -1)] (want $FB_TPIN), build $FB_BUILD_OK"
    fi
    # ---- F3: H5.7 advances and H5.8 ink inside the box (font_check metrics / metricsself) ------------
    # `metrics` runs on the FRESH generation: per size 6 H5.7 lines (digits, space, the three of F6: NBSP, U+00AD's
    # advance and its emptiness, every other record) and 1 H5.8 line, so 18 and 3. The detail line carries the record count, which the row pins: 411
    # advances (EVERY record: 95 ASCII glyphs, 190 Latin letters of F4, 73 Greek codepoints of F5, 52 symbols of F6, the tofu; no exemption) and 411 records, so a dropped glyph
    # or a loop that stops early re-pins here. F4, F5 and F6 re-pin both numbers as they add records.
    # `metricsself` runs the predicates on hand-made edge values (each bound at its edge and one past
    # it): the one place `top > ascent` can be seen to fire, because no valid source can reach it.
    FB_METOUT=""; FB_METRC=1; FB_SELFOUT=""; FB_SELFRC=1
    if [ "$FB_BUILD_OK" = 1 ]; then
        FB_METOUT="$("$UW/gen/fc" metrics 2>&1)"; FB_METRC=$?
        FB_SELFOUT="$("$UW/gen/fc" metricsself 2>&1)"; FB_SELFRC=$?
    fi
    FB_MET_N57=411; FB_MET_N58=411
    fb_metrow () {  # fb_metrow <ID> <ok lines> <output> <exit> <pinned detail regexp or -> <text>
        local io pn
        io="$(fb_ids "$3" "$1")"
        pn=-; [ "$5" = - ] || pn="$(printf '%s\n' "$3" | grep -c -E "^$1: ok $5")"
        if [ "$FB_BUILD_OK" = 1 ] && [ "$io" = "$2 0" ] && { [ "$5" = - ] || [ "$pn" = 3 ]; }; then
            PASS=$((PASS+1)); echo "  PASS: $1 $6 ($2 lines)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $1 $6: [$io] (want $2 0), exit $4, build $FB_BUILD_OK$([ "$5" = - ] || printf ', detail pin: %s of 3 lines match %s' "$pn" "$5"): $(printf '%s\n' "$3" | grep "^$1: FAIL" | head -3 | tr '\n' '|' | cut -c1-300)"
        fi
    }
    fb_metrow H5.7 18 "$FB_METOUT" "$FB_METRC" "[0-9]+px: $FB_MET_N57 advances in" 'the ten digits share one advance, the space is 20..35 percent of the size, every advance is in [1 px, 1.5 em] (3 sizes)'
    fb_metrow H5.8 3 "$FB_METOUT" "$FB_METRC" "(16px: $FB_MET_N58 records inside their box \\(ascent 16, descent 4\\)|24px: $FB_MET_N58 records inside their box \\(ascent 24, descent 6\\)|32px: $FB_MET_N58 records inside their box \\(ascent 31, descent 8\\))\$" 'every record: bearing >= -1, right edge <= advance + 1, top <= ascent, bottom within descent + 1 (3 sizes)'
    fb_metrow H5.7-self 22 "$FB_SELFOUT" "$FB_SELFRC" - 'the H5.7 predicates at each edge and one past it (space at two sizes, other advances, the digit rule)'
    fb_metrow H5.8-self 24 "$FB_SELFOUT" "$FB_SELFRC" - 'the H5.8 predicate at each edge and one past it, the signed-byte bias, and the record decode on a hand-made two-record blob'
    FB_MPIN='font_check: 21/21 ok, 0 bad'; FB_SPIN='font_check: 46/46 ok, 0 bad'
    if [ "$FB_BUILD_OK" = 1 ] && [ "$(printf '%s\n' "$FB_METOUT" | tail -1)" = "$FB_MPIN" ] && [ "$(printf '%s\n' "$FB_SELFOUT" | tail -1)" = "$FB_SPIN" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.7-count font_check pins '$FB_MPIN' (metrics) and '$FB_SPIN' (metricsself)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.7-count metrics ends [$(printf '%s\n' "$FB_METOUT" | tail -1)] (want $FB_MPIN), metricsself ends [$(printf '%s\n' "$FB_SELFOUT" | tail -1)] (want $FB_SPIN), build $FB_BUILD_OK"
    fi
    # H5.7-neg: THE METRICS CHECKER REJECTS BAD DATA (the fb_neg shape, exact summary lines).
    #   neg_metrics under `metrics`  a digit 5 one pixel wider, a space of 0.6 em, W of 1.7 em, A under
    #                                a pixel: per size the digits, the space and two other advances
    #                                fail (4 lines) and H5.8 is ok, so 3/15 ok, 12 bad at F3; F6 adds three lines a size that fail on a font with no NBSP or U+00AD: 3/24 ok, 21 bad
    #   neg_none under `metrics`     no digit and no space (2 lines a size), the o and the tofu are
    #                                fine advances and H5.8 is ok, so 6/12 ok, 6 bad at F3; with F6's lines 6/21 ok, 15 bad
    FB_NEGM_BAD=""
    FB_NEGM_BAD="$FB_NEGM_BAD $(fb_neg metrics "$DIR/tests/fontsrc/neg_metrics.strokes" metrics 'font_check: 3/24 ok, 21 bad')"
    FB_NEGM_BAD="$FB_NEGM_BAD $(fb_neg nonem "$DIR/tests/fontsrc/neg_none.strokes" metrics 'font_check: 6/21 ok, 15 bad')"
    # WHICH RECORD IS THE SPACE: neg_metrics' space is 600 units, so round(9.6) = 10 px at 16 px, and
    # this exact line can only come from U+0020; a lookup of any other cp prints "missing" instead
    FB_NEGM_SP=""
    if [ -x "$UW/neg_metrics/fc" ]; then
        "$UW/neg_metrics/fc" metrics 2>&1 | grep -qFx 'H5.7: FAIL 16px space: advance 10 (want 100*adv within 20*S..35*S)' || FB_NEGM_SP=" the 16px space line is not 'advance 10' (the space lookup is not U+0020?);"
    else FB_NEGM_SP=" no neg_metrics checker built;"; fi
    if [ "$FB_BUILD_OK" = 1 ] && [ -z "$(printf '%s' "$FB_NEGM_BAD" | tr -d ' ')" ] && [ -z "$FB_NEGM_SP" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.7-neg font_check metrics refuses an odd digit, a wide space, an over-wide and an under-pixel advance, and a font with no digits and no space (2 cases, exact counts, and the space line)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.7-neg build $FB_BUILD_OK:$FB_NEGM_BAD$FB_NEGM_SP"
    fi
    # ---- F4: H5.6 a precomposed letter uses its base (font_check refs <file>) -------------------
    # The refs file is `fontgen --refs` of the SAME source the fresh generation was made from, so a
    # source mutant (mutant 43: a letter that carries a copy of its base's strokes) is seen. The table
    # of 204 bases lives in font_check.kr (its header comment says where it came from and the two
    # entries that differ from Unicode on purpose). One line per table entry: 204 ok.
    FB_RFS="$UW/refs_seed.txt"; FB_RFOUT=""; FB_RFRC=1; FB_RFNEG=""
    if [ "$FB_BUILD_OK" = 1 ]; then
        "$UWFG" --refs "$FB_SEED" > "$FB_RFS" 2>"$UW/refs_seed.err" || FB_RFNEG="$FB_RFNEG fontgen --refs failed;"
        FB_RFOUT="$("$UW/gen/fc" refs "$FB_RFS" 2>&1)"; FB_RFRC=$?
    fi
    FB_RFPIN='font_check: 208/208 ok, 0 bad'
    if [ "$FB_BUILD_OK" = 1 ] && [ -z "$FB_RFNEG" ] && [ "$FB_RFRC" = 0 ] && [ "$(fb_ids "$FB_RFOUT" H5.6)" = "208 0" ] \
       && [ "$(printf '%s\n' "$FB_RFOUT" | tail -1)" = "$FB_RFPIN" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.6 each of the 208 table letters uses its base codepoint at dy 0 (the seven accented i name the dotless U+0131, U+0135 and U+006A name stem.j, U+0069 names stem.i; the codepoints strictly increase)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.6 build $FB_BUILD_OK, exit $FB_RFRC, [$(fb_ids "$FB_RFOUT" H5.6)] (want 208 0), ends [$(printf '%s\n' "$FB_RFOUT" | tail -1)] (want $FB_RFPIN):$FB_RFNEG $(printf '%s\n' "$FB_RFOUT" | grep '^H5.6: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
    # H5.6-neg: THE REFS CHECKER REJECTS A BAD REFS FILE. Each case edits the valid refs with sed and
    # pins the exact summary line (and the exit status: 1 when anything is bad, 0 when not).
    fb_rfneg () {  # fb_rfneg <label> <want summary> <sed script>
        local out rc
        sed -e "$3" "$FB_RFS" > "$UW/refs_neg.txt"
        out="$("$UW/gen/fc" refs "$UW/refs_neg.txt" 2>&1)"; rc=$?
        if [ "$(printf '%s\n' "$out" | tail -1)" = "$2" ] && { { [ "$rc" = 0 ] && case "$2" in *' 0 bad') true;; *) false;; esac; } || { [ "$rc" = 1 ] && case "$2" in *' 0 bad') false;; *) true;; esac; }; }; then return 0; fi
        echo " $1: exit $rc, ends [$(printf '%s\n' "$out" | tail -1)] (want $2);"; return 1
    }
    if [ "$FB_BUILD_OK" = 1 ] && [ -s "$FB_RFS" ]; then
        # the first use of A in A-acute is U+0041@<dx>,0: a wrong base, a dy of 7, a dy of 10, a base that is
        # only a prefix of the token, the glyph's line missing, its cp followed by a digit, a base that is the
        # dotted i (the table says the dotless one), and stem.j replaced by another part
        FB_RFNEG="$(
            fb_rfneg 'wrong base'      'font_check: 207/208 ok, 1 bad' 's/^\(U+00C1\) U+0041@/\1 U+0042@/'
            fb_rfneg 'dy 7'            'font_check: 207/208 ok, 1 bad' 's/^\(U+00C1\) U+0041@\([-0-9]*\),0/\1 U+0041@\2,7/'
            fb_rfneg 'dy 10'           'font_check: 207/208 ok, 1 bad' 's/^\(U+00C1\) U+0041@\([-0-9]*\),0/\1 U+0041@\2,10/'
            fb_rfneg 'prefix only'     'font_check: 207/208 ok, 1 bad' 's/^\(U+00C1\) U+0041@/\1 U+00411@/'
            fb_rfneg 'line missing'    'font_check: 207/208 ok, 1 bad' '/^U+00C1 /d'
            fb_rfneg 'cp then digit'   'font_check: 207/208 ok, 1 bad' 's/^U+00C1 /U+00C10 /'
            fb_rfneg 'dotted i base'   'font_check: 207/208 ok, 1 bad' 's/^\(U+00ED\) U+0131@/\1 U+0069@/'
            fb_rfneg 'stem.j swapped'  'font_check: 207/208 ok, 1 bad' 's/^\(U+0135\) stem.j@/\1 stem.i@/'
            fb_rfneg 'a copy, no use'  'font_check: 207/208 ok, 1 bad' 's/^\(U+00C1\) U+0041@[-0-9,]*/\1/'
            fb_rfneg 'alias refused'   'font_check: 207/208 ok, 1 bad' 's/^\(U+00C1\) .*/\1 =U+0041/'
            fb_rfneg 'j is a copy'     'font_check: 207/208 ok, 1 bad' 's/^\(U+006A\) stem.j@[-0-9,]* /\1 /'
            fb_rfneg 'Greek wrong base' 'font_check: 207/208 ok, 1 bad' 's/^\(U+0386 .*\)U+0391@/\1U+0392@/'
            fb_rfneg 'Greek dy 7'      'font_check: 207/208 ok, 1 bad' 's/^\(U+038F .*U+03A9@[-0-9]*\),0/\1,7/'
            fb_rfneg 'Greek missing'   'font_check: 207/208 ok, 1 bad' '/^U+03CE /d'
            fb_rfneg 'base second'     'font_check: 208/208 ok, 0 bad' 's/^\(U+00C1\) \(U+0041@[-0-9,]*\) \(.*\)$/\1 \3 \2/'
        )"
        # usage and a file that cannot be opened: exit 2, and no summary line
        "$UW/gen/fc" refs >"$UW/refs_u.txt" 2>&1; FB_RFU=$?
        "$UW/gen/fc" refs "$UW/no-such-refs-file" >"$UW/refs_o.txt" 2>&1; FB_RFO=$?
        [ "$FB_RFU" = 2 ] && grep -q '^font_check: FAIL usage: font_check refs <file>$' "$UW/refs_u.txt" || FB_RFNEG="$FB_RFNEG usage: exit $FB_RFU;"
        [ "$FB_RFO" = 2 ] && grep -q 'cannot open the refs file' "$UW/refs_o.txt" || FB_RFNEG="$FB_RFNEG unopenable: exit $FB_RFO;"
    else FB_RFNEG="$FB_RFNEG no refs to edit;"; fi
    if [ "$FB_BUILD_OK" = 1 ] && [ -z "$(printf '%s' "$FB_RFNEG" | tr -d ' ')" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.6-neg font_check refs refuses a wrong base, a dy of 7 or 10, a prefix of the base, a missing line, a cp followed by a digit, the dotted i, a swapped stem.j and a copy with no use, and a Greek wrong base, dy and missing line (exact counts), refuses an alias, accepts the base in second position, exits 2 on no argument and on an unopenable file"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.6-neg build $FB_BUILD_OK:$FB_RFNEG"
    fi
    # ---- F5: H5.5 the Greek twins are the Latin glyphs, H5.9 a tonos capital has no ink above H ------
    # `font_check aliases` and `capaccent` run on the FRESH generation (a source mutant is seen).
    # H5.5: 18 pairs (F6 adds U+00B5/U+03BC and U+00B7/U+0387) x 3 sizes x 2 assertions (the record fields but cp, the bitmap bytes) = 108 lines.
    # H5.9: 7 capitals x 3 sizes = 21 lines.
    FB_ALOUT=""; FB_ALRC=1; FB_CAOUT=""; FB_CARC=1
    if [ "$FB_BUILD_OK" = 1 ]; then
        FB_ALOUT="$("$UW/gen/fc" aliases 2>&1)"; FB_ALRC=$?
        FB_CAOUT="$("$UW/gen/fc" capaccent 2>&1)"; FB_CARC=$?
    fi
    FB_ALPIN='font_check: 108/108 ok, 0 bad'; FB_CAPIN='font_check: 21/21 ok, 0 bad'
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_ALRC" = 0 ] && [ "$(fb_ids "$FB_ALOUT" H5.5)" = "108 0" ] && [ "$(printf '%s\n' "$FB_ALOUT" | tail -1)" = "$FB_ALPIN" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.5 the 18 twins (14 Greek capitals, omicron, U+037E, the micro sign and the middle dot) equal their partners in every record field but cp and in the bitmap bytes, at 16/24/32 px (108 lines)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.5 build $FB_BUILD_OK, exit $FB_ALRC, [$(fb_ids "$FB_ALOUT" H5.5)] (want 108 0), ends [$(printf '%s\n' "$FB_ALOUT" | tail -1)] (want $FB_ALPIN): $(printf '%s\n' "$FB_ALOUT" | grep '^H5.5: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_CARC" = 0 ] && [ "$(fb_ids "$FB_CAOUT" H5.9)" = "21 0" ] && [ "$(printf '%s\n' "$FB_CAOUT" | tail -1)" = "$FB_CAPIN" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.9 the seven tonos capitals reach at most one pixel above H at 16/24/32 px (21 lines)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.9 build $FB_BUILD_OK, exit $FB_CARC, [$(fb_ids "$FB_CAOUT" H5.9)] (want 21 0), ends [$(printf '%s\n' "$FB_CAOUT" | tail -1)] (want $FB_CAPIN): $(printf '%s\n' "$FB_CAOUT" | grep '^H5.9: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
    # H5.5-self and H5.9-self: the two comparisons on hand-made blobs and at each edge (a rule that
    # stops firing is seen without a bad font): 13 and 6 lines.
    FB_ASOUT=""; FB_ASRC=1; FB_CSOUT=""; FB_CSRC=1
    if [ "$FB_BUILD_OK" = 1 ]; then
        FB_ASOUT="$("$UW/gen/fc" aliasself 2>&1)"; FB_ASRC=$?
        FB_CSOUT="$("$UW/gen/fc" capaccentself 2>&1)"; FB_CSRC=$?
    fi
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_ASRC" = 0 ] && [ "$(fb_ids "$FB_ASOUT" H5.5-self)" = "13 0" ] && [ "$(printf '%s\n' "$FB_ASOUT" | tail -1)" = 'font_check: 13/13 ok, 0 bad' ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.5-self the alias comparison sees each record field (advance, bearing, top, w, h, offset), the bitmap's first, middle and last byte, and not a byte past it (13 cases)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.5-self build $FB_BUILD_OK, exit $FB_ASRC, [$(fb_ids "$FB_ASOUT" H5.5-self)] (want 13 0), ends [$(printf '%s\n' "$FB_ASOUT" | tail -1)]: $(printf '%s\n' "$FB_ASOUT" | grep '^H5.5-self: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_CSRC" = 0 ] && [ "$(fb_ids "$FB_CSOUT" H5.9-self)" = "6 0" ] && [ "$(printf '%s\n' "$FB_CSOUT" | tail -1)" = 'font_check: 6/6 ok, 0 bad' ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.9-self the cap-accent rule passes level with H and one pixel above, fails two and four pixels above, and passes below (6 cases)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.9-self build $FB_BUILD_OK, exit $FB_CSRC, [$(fb_ids "$FB_CSOUT" H5.9-self)] (want 6 0), ends [$(printf '%s\n' "$FB_CSOUT" | tail -1)]: $(printf '%s\n' "$FB_CSOUT" | grep '^H5.9-self: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
    # H5.5-neg: THE ALIAS CHECKER REJECTS A BAD TWIN (fb_neg, on the seed edited with sed; exact counts).
    #   moved point   Alpha is a copy of A's strokes with the apex 10 units right: the record fields (the
    #                 bitmap offset) and the bitmap bytes differ at all three sizes: 3 x 2 = 6 bad of 108
    #   moved1        the apex 1 unit right: the bitmap differs at 24 and 32 px only (the offset field at all
    #                 three): 3 + 2 = 5 bad, so a checker that reads the 16 px data at every size is seen
    #   identical     Alpha is a copy of A's strokes, unmoved: the bitmap is not shared (the generator
    #                 shares only an alias's), so the offset field differs and the bytes do not: 3 bad
    #   missing       Zeta's line is deleted: both assertions fail at each size: 6 bad
    FB_ANEG=""
    fb_aneg () {  # fb_aneg <name> <sed script> <want summary>
        sed -e "$2" "$FB_SEED" > "$UW/neg5_$1.strokes"
        cmp -s "$UW/neg5_$1.strokes" "$FB_SEED" && { echo " $1: the sed changed nothing;"; return 1; }
        fb_neg "n5$1" "$UW/neg5_$1.strokes" aliases "$3"
    }
    FB_ANEG="$FB_ANEG $(fb_aneg moved 's/^glyph U+0391 = U+0041.*$/glyph U+0391 adv 660\n  stroke M 80 0 L 340 700 L 580 0\n  stroke M 162 230 L 498 230\nend/' 'font_check: 102/108 ok, 6 bad')"
    FB_ANEG="$FB_ANEG $(fb_aneg moved1 's/^glyph U+0391 = U+0041.*$/glyph U+0391 adv 660\n  stroke M 80 0 L 331 700 L 580 0\n  stroke M 162 230 L 498 230\nend/' 'font_check: 103/108 ok, 5 bad')"
    FB_ANEG="$FB_ANEG $(fb_aneg identical 's/^glyph U+0391 = U+0041.*$/glyph U+0391 adv 660\n  stroke M 80 0 L 330 700 L 580 0\n  stroke M 162 230 L 498 230\nend/' 'font_check: 105/108 ok, 3 bad')"
    FB_ANEG="$FB_ANEG $(fb_aneg missing '/^glyph U+0396 = U+005A/d' 'font_check: 102/108 ok, 6 bad')"
    if [ "$FB_BUILD_OK" = 1 ] && [ -z "$(printf '%s' "$FB_ANEG" | tr -d ' ')" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.5-neg font_check aliases refuses an Alpha with a moved point (102/108), one that differs at 24 and 32 px only (103/108), an unshared identical copy (105/108, only the offset) and a missing twin (102/108)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.5-neg build $FB_BUILD_OK:$FB_ANEG"
    fi
    # H5.9-left: the tonos stands to the LEFT (SPEC 6.5): with the base's dx from the refs, L: the composite's ink
    # begins at least the tonos' width left of the base's; R: it ends no further right. 7 x 3 x 2 = 42 lines;
    # -self runs both at each edge and the dx parser on refs lines (21).
    FB_CLOUT=""; FB_CLRC=1; FB_CLSOUT=""; FB_CLSRC=1
    if [ "$FB_BUILD_OK" = 1 ]; then
        FB_CLOUT="$("$UW/gen/fc" capleft "$FB_RFS" 2>&1)"; FB_CLRC=$?
        FB_CLSOUT="$("$UW/gen/fc" capleftself 2>&1)"; FB_CLSRC=$?
    fi
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_CLRC" = 0 ] && [ "$(fb_ids "$FB_CLOUT" H5.9-left)" = "42 0" ] && [ "$(printf '%s\n' "$FB_CLOUT" | tail -1)" = 'font_check: 42/42 ok, 0 bad' ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.9-left each tonos capital's ink begins at least the tonos' width left of its base's (L) and ends no further right (R), the base's dx read from the refs, at 16/24/32 px (42 lines)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.9-left build $FB_BUILD_OK, exit $FB_CLRC, [$(fb_ids "$FB_CLOUT" H5.9-left)] (want 42 0), ends [$(printf '%s\n' "$FB_CLOUT" | tail -1)]: $(printf '%s\n' "$FB_CLOUT" | grep '^H5.9-left: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_CLSRC" = 0 ] && [ "$(fb_ids "$FB_CLSOUT" H5.9-left-self)" = "21 0" ] && [ "$(printf '%s\n' "$FB_CLSOUT" | tail -1)" = 'font_check: 21/21 ok, 0 bad' ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.9-left-self rule L and rule R at their edges and one past them, the tonos width and the rounded dx at each size, and the dx read from a refs line (a negative, empty or comma-less dx, a missing base and a missing dx refused) (21 cases)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.9-left-self build $FB_BUILD_OK, exit $FB_CLSRC, [$(fb_ids "$FB_CLSOUT" H5.9-left-self)] (want 21 0), ends [$(printf '%s\n' "$FB_CLSOUT" | tail -1)]"
    fi
    # H5.6-tonos: the tonos has ONE stroke source. tonos.cap is `use tonos dy -60` and dialytikatonos holds two
    # dots and `use tonos dy 140`; neither carries a stroke of its own (a restyled tonos would otherwise leave the
    # capitals and U+0385 behind). Read from the SOURCE: no row reads parts (fontgen --refs prints glyph uses only).
    FB_TN="$(awk '
        /^part / { cur = $2; next }
        /^end/ { cur = ""; next }
        cur == "tonos" && /^  stroke / { tst++ }
        cur == "tonos.cap" && /^  stroke / { cs++ }
        cur == "tonos.cap" && /^  use tonos dy -60$/ { cu++ }
        cur == "dialytikatonos" && /^  stroke / { ds++ }
        cur == "dialytikatonos" && /^  dot -100 640$/ { dd++ }
        cur == "dialytikatonos" && /^  dot 100 640$/ { dd++ }
        cur == "dialytikatonos" && /^  use tonos dy 140$/ { du++ }
        END { print tst+0, cs+0, cu+0, ds+0, dd+0, du+0 }' "$FB_SEED")"
    if [ "$FB_TN" = "1 0 1 0 2 1" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.6-tonos the tonos has one stroke source: tonos.cap is use tonos dy -60, dialytikatonos is two dots and use tonos dy 140, neither has a stroke of its own"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.6-tonos [tonos strokes, cap strokes, cap uses, dialytika strokes, dots, uses] = [$FB_TN] (want [1 0 1 0 2 1])"
    fi
    # H5.9-neg: THE CAP-ACCENT CHECKER REJECTS A RAISED TONOS (fb_neg on the seed edited with sed).
    #   raised  all seven capitals' tonos with dy 60: the ink is 60 units higher, which is under a pixel
    #           more at 16 px (still within the one-pixel slack) and two rows at 24 and 32: 7 x 2 = 14 bad
    #   missing Omega-tonos deleted: its three lines fail
    fb_cneg () {  # fb_cneg <name> <sed script> <want summary>
        sed -e "$2" "$FB_SEED" > "$UW/neg9_$1.strokes"
        cmp -s "$UW/neg9_$1.strokes" "$FB_SEED" && { echo " $1: the sed changed nothing;"; return 1; }
        fb_neg "n9$1" "$UW/neg9_$1.strokes" capaccent "$3"
    }
    FB_CNEG=""
    FB_CNEG="$FB_CNEG $(fb_cneg raised 's/^  use tonos.cap dx 70$/  use tonos.cap dx 70 dy 60/' 'font_check: 7/21 ok, 14 bad')"
    FB_CNEG="$FB_CNEG $(fb_cneg missing '/^glyph U+038F adv/,/^end/d' 'font_check: 18/21 ok, 3 bad')"
    if [ "$FB_BUILD_OK" = 1 ] && [ -z "$(printf '%s' "$FB_CNEG" | tr -d ' ')" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.9-neg font_check capaccent refuses a tonos raised by 60 units (fails at 24 and 32 px, not at 16) and a missing capital"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.9-neg build $FB_BUILD_OK:$FB_CNEG"
    fi
    # H1.2-self (F6): the two H1.2 verdicts (the set, the tofu) on hand-made counts at each edge. The real-data rows
    # cannot reach a missing or an extra record from a valid source (fontgen refuses both), so this is where each term is seen.
    FB_H12S=""; FB_H12SRC=1
    if [ "$FB_BUILD_OK" = 1 ]; then FB_H12S="$("$UW/gen/fc" h12self 2>&1)"; FB_H12SRC=$?; fi
    if [ "$FB_BUILD_OK" = 1 ] && [ "$FB_H12SRC" = 0 ] && [ "$(fb_ids "$FB_H12S" H1.2-self)" = "26 0" ] && [ "$(printf '%s\n' "$FB_H12S" | tail -1)" = 'font_check: 26/26 ok, 0 bad' ]; then
        PASS=$((PASS+1)); echo "  PASS: H1.2-self the set verdict fails one missing, one extra, a duplicate, a short table and a table out of order; the tofu verdict fails none, two, a second beyond U+10FFFF, an index past the end and an index naming another record (26 cases; the range-table functions on hand-made tables: overlapping, touching, reversed, out of order, membership at each edge)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H1.2-self build $FB_BUILD_OK, exit $FB_H12SRC, [$(fb_ids "$FB_H12S" H1.2-self)] (want 26 0), ends [$(printf '%s\n' "$FB_H12S" | tail -1)]: $(printf '%s\n' "$FB_H12S" | grep '^H1.2-self: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
    # ---- F2: std/font_aa.kr, tools/fontspec.kr, tools/font-sheets.sh --------------------------
    # Rows H1.1 H1.3 H1.4 H1.5 H1.7 RF2 come from `font_check h1`, built on the FRESH generation
    # (so a generator mutant is seen); H1.1 is also run on the checked-in data, built in the
    # tree. fb_ids (above) turns the checker's lines into "<n ok> <n FAIL>".
    FB_H1OUT=""; FB_H1RC=1; FB_H1TREE=""; FB_H1T_OK=1
    if [ "$FB_BUILD_OK" = 1 ]; then FB_H1OUT="$("$UW/gen/fc" h1 2>&1)"; FB_H1RC=$?; fi
    "$KRC" "${FB_KFLAGS[@]}" "$DIR/tools/font_check.kr" -o "$UW/fc_tree" >"$UW/fc_tree_build.txt" 2>&1 || FB_H1T_OK=0
    if [ "$FB_H1T_OK" = 1 ]; then FB_H1TREE="$("$UW/fc_tree" h1 2>&1)"; fi
    fb_h1row () {  # fb_h1row <ID> <text>: PASS iff >= 1 ok line and no FAIL line of that ID
        local io ie
        if [ "$FB_BUILD_OK" != 1 ]; then FAIL=$((FAIL+1)); echo "  FAIL: $1 font_check did not build"; return; fi
        # A CRASH BEFORE THE SUMMARY IS RED: lines printed before it would otherwise pass the row
        if [ "$(printf '%s\n' "$FB_H1OUT" | tail -1 | cut -c1-12)" != "font_check: " ]; then
            FAIL=$((FAIL+1)); echo "  FAIL: $1 font_check h1 did not finish (exit $FB_H1RC; last line: $(printf '%s\n' "$FB_H1OUT" | tail -1 | cut -c1-100))"; return
        fi
        io="$(fb_ids "$FB_H1OUT" "$1")"
        if [ "${io% *}" -ge 1 ] && [ "${io#* }" = 0 ]; then
            PASS=$((PASS+1)); echo "  PASS: $1 $2 (${io% *} lines)"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: $1 $2: $io (ok FAIL), exit $FB_H1RC: $(printf '%s\n' "$FB_H1OUT" | grep "^$1: FAIL" | head -3 | tr '\n' '|' | cut -c1-300)"
        fi
    }
    fb_h1row H1.2 'the glyph set is exactly SPEC 6.1 (a range table of 410 codepoints; the records at each size equal it; one tofu record, and tofu_index names it)'
    fb_h1row H1.3 'every bitmap lies inside the data, and every padding bit is zero (3 sizes)'
    fb_h1row H1.4 'UTF-8 vectors: valid 1-4 bytes, overlongs, surrogates, > U+10FFFF, truncations'
    fb_h1row H1.5 'U+4E00 is the tofu record at every size; font_glyph finds every record; font_register refuses bad blobs'
    fb_h1row H1.7 'line height >= ascent + descent - 1 at every size'
    fb_h1row H1.8 'font_draw on a hand-assembled blob is pixel-exact (palette, alpha, signed bearing and top, a refused bitmap, the tofu, the advance)'
    fb_h1row RF2 'text partly off the surface changes nothing outside fb and clip'
    # H1.1 on BOTH the fresh generation and the checked-in data
    if [ "$FB_H1T_OK" != 1 ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: H1.1 font_check did not build in the tree"
    else
        FB_I1="$(fb_ids "$FB_H1OUT" H1.1)"; FB_I2="$(fb_ids "$FB_H1TREE" H1.1)"
        if [ "${FB_I1% *}" = 3 ] && [ "${FB_I1#* }" = 0 ] && [ "${FB_I2% *}" = 3 ] && [ "${FB_I2#* }" = 0 ]; then
            PASS=$((PASS+1)); echo "  PASS: H1.1 FDNN_LEN and FDNN_FNV match the blob at 16/24/32 px, in the fresh generation and in the checked-in data"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: H1.1 fresh [$FB_I1] tree [$FB_I2]: $(printf '%s\n%s\n' "$FB_H1OUT" "$FB_H1TREE" | grep '^H1.1: FAIL' | head -3 | tr '\n' '|' | cut -c1-300)"
        fi
    fi
    # the pinned count line, for h1 (the disc_check pattern): 5 refusals + 3 sizes x (LEN/FNV,
    # padding, tofu, every record, line height) + 28 UTF-8 vectors + 5 H1.8 + 12 RF2 + (F6) H1.2: 1 table sum + 3 sizes x 2 = 7: 72
    FB_H1PIN='font_check: 72/72 ok, 0 bad'
    if [ "$(printf '%s\n' "$FB_H1OUT" | tail -1)" = "$FB_H1PIN" ] && [ "$(printf '%s\n' "$FB_H1TREE" | tail -1)" = "$FB_H1PIN" ]; then
        PASS=$((PASS+1)); echo "  PASS: H1-count font_check h1 pins '$FB_H1PIN'"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H1-count fresh ends [$(printf '%s\n' "$FB_H1OUT" | tail -1)], tree ends [$(printf '%s\n' "$FB_H1TREE" | tail -1)] (want $FB_H1PIN)"
    fi
    # H1.6: the Greek line rendered at each size; armed per line (`pin H1.6 NN:`), a counted SKIP while unset
    FB_H16_BAD=""; FB_H16_UNSET=0; FB_H16_SET=0
    for FB_N in 16 24 32; do
        FB_PINV="$(fz_get "pin H1.6 $FB_N")"
        FB_GOT="$(printf '%s\n' "$FB_H1OUT" | sed -n "s/^H1.6 render $FB_N fnv=\\([0-9a-f]\\{16\\}\\)\$/\\1/p")"
        if [ "$FB_PINV" = unset ]; then FB_H16_UNSET=1
        elif [ -n "$FB_GOT" ] && [ "$FB_PINV" = "$FB_GOT" ]; then FB_H16_SET=$((FB_H16_SET+1))
        else FB_H16_BAD="$FB_H16_BAD $FB_N px: render [$FB_GOT] pin [$FB_PINV];"; fi
    done
    if [ -n "$FB_H16_BAD" ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: H1.6$FB_H16_BAD"
    elif [ "$FB_H16_UNSET" = 1 ]; then
        uw_skip H1.6 'unarmed: pin unset'
    else
        PASS=$((PASS+1)); echo "  PASS: H1.6 the Greek render matches its pin at 16/24/32 px"
    fi
    # (H1.2, armed at F6, is a font_check h1 row: see fb_h1row H1.2 above.)
    # H5.11: the FNV-1a 64 of each std/font_data_NN.kr equals its `fnv font_data_NN:` line; armed
    # per line, a counted SKIP while unset
    FB_H511_BAD=""; FB_H511_UNSET=0
    for FB_N in 16 24 32; do
        FB_PINV="$(fz_get "fnv font_data_$FB_N")"
        FB_GOT="$(python3 -I "$DIR/tools/fnv.py" < "$DIR/std/font_data_$FB_N.kr")"
        if [ "$FB_PINV" = unset ]; then FB_H511_UNSET=1
        elif [ "$FB_PINV" != "$FB_GOT" ]; then FB_H511_BAD="$FB_H511_BAD $FB_N px: file [$FB_GOT] record [$FB_PINV];"; fi
    done
    if [ -n "$FB_H511_BAD" ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: H5.11$FB_H511_BAD"
    elif [ "$FB_H511_UNSET" = 1 ]; then
        uw_skip H5.11 'unarmed: pin unset'
    else
        PASS=$((PASS+1)); echo "  PASS: H5.11 the FNV-1a 64 of std/font_data_{16,24,32}.kr equal the freeze record"
    fi
    # H5.10: fontspec on the fresh generation, six PNGs, judged by Python's zlib (not our code):
    # every chunk CRC, the Adler-32 (inflating checks it), the width, the inflated size.
    FB_FS_OK=0
    if [ "$FB_G1" = 0 ]; then
        mkdir -p "$UW/gen/tools" "$UW/gen/std"; cp "$DIR/tools/fontspec.kr" "$UW/gen/tools/fontspec.kr"
        cp "$DIR/std/font_aa.kr" "$DIR/std/fb.kr" "$DIR/std/font.kr" "$DIR/std/gzip.kr" "$UW/gen/std/"
        if "$KRC" "${FB_KFLAGS[@]}" "$UW/gen/tools/fontspec.kr" -o "$UW/gen/fs" >"$UW/gen/fs_build.txt" 2>&1; then FB_FS_OK=1; fi
    fi
    if [ "$FB_FS_OK" != 1 ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: H5.10 tools/fontspec.kr did not build: $(grep -m1 error "$UW/gen/fs_build.txt" 2>/dev/null)"
    else
        mkdir -p "$UW/spec"; "$UW/gen/fs" "$UW/spec" >"$UW/spec.out" 2>&1; FB_FSRC=$?
        FB_PNGJ="$(python3 -I - "$UW/spec" <<'PYEOF'
import struct, sys, zlib
d = sys.argv[1]
bad = []
for n in (16, 24, 32):
    for k in ('grid', 'text'):
        f = '%s/specimen_%d_%s.png' % (d, n, k)
        try:
            b = open(f, 'rb').read()
        except OSError as e:
            bad.append('%s: %s' % (f.rsplit('/', 1)[-1], e)); continue
        if b[:8] != b'\x89PNG\r\n\x1a\n': bad.append('%s: signature' % f); continue
        p, idat, w, h, kinds, ihdr = 8, b'', 0, 0, [], b''
        while p + 12 <= len(b):
            ln, = struct.unpack('>I', b[p:p + 4]); t = b[p + 4:p + 8]; body = b[p + 8:p + 8 + ln]
            if len(body) != ln: bad.append('%s: chunk %r cut short' % (f, t)); break
            c, = struct.unpack('>I', b[p + 8 + ln:p + 12 + ln])
            if zlib.crc32(t + body) & 0xFFFFFFFF != c: bad.append('%s: %r crc' % (f, t))
            kinds.append(t)
            if t == b'IHDR': w, h = struct.unpack('>II', body[:8]); ihdr = body
            if t == b'IDAT': idat += body
            p += 12 + ln
        if kinds[:1] != [b'IHDR'] or kinds[-1:] != [b'IEND']: bad.append('%s: chunk order %r' % (f, kinds))
        if not 0 < w <= 1024: bad.append('%s: width %d' % (f, w))
        if ihdr[8:] != bytes([8, 2, 0, 0, 0]): bad.append('%s: not 8-bit RGB' % f)
        try:
            raw = zlib.decompress(idat)
        except zlib.error as e:
            bad.append('%s: inflate/adler: %s' % (f, e)); continue
        if len(raw) != h * (1 + 3 * w): bad.append('%s: inflated %d, want %d' % (f, len(raw), h * (1 + 3 * w)))
print('ok' if not bad else 'BAD ' + '; '.join(bad))
PYEOF
)"
        if [ "$FB_FSRC" = 0 ] && [ "$FB_PNGJ" = ok ]; then
            PASS=$((PASS+1)); echo "  PASS: H5.10 fontspec writes six well-formed PNGs (CRC per chunk, Adler-32, width <= 1024, inflated size h*(1+3w))"
        else
            FAIL=$((FAIL+1)); echo "  FAIL: H5.10 fontspec exit $FB_FSRC: $(printf '%s' "$FB_PNGJ" | cut -c1-300) $(head -c 200 "$UW/spec.out")"
        fi
    fi
    # H5.12 (D22): THE NON-fontgen HOST CODES ARE PRINTED. R' = the registry's host rows (the
    # one shared status filter) minus H5.0's R, so a row nothing triggers is red and so is a
    # trigger for no row. Every code has one or more triggers (tool, command, exit); each
    # must print exactly one stderr line `^<tool>: E<code> ` and exit as listed. 473's trigger
    # is the EXISTING fontgen `ulimit -v` row of H5.1 (its PASS is recorded in H512_473), not
    # a new run. The bash script's two bad copies live under $UW and the script resolves its
    # tree from its own location, so they never touch the real tree.
    H512_R="$(comm -23 <(errdoc_codes host | LC_ALL=C sort -u) <(printf '%s\n' "$H50_R" | LC_ALL=C sort -u))"
    H512_SEEN=""; H512_BAD=""
    h512_run () {  # h512_run <code> <tool> <exit> <label> <cmd...>
        local c="$1" tool="$2" rcw="$3" lab="$4" err n got
        shift 4
        H512_SEEN="$H512_SEEN $c"
        err="$( ("$@" >/dev/null 2>"$UW/h512.err"; echo $? >"$UW/h512.rc"); cat "$UW/h512.err")"
        got="$(cat "$UW/h512.rc")"
        n="$(printf '%s\n' "$err" | grep -c "^$tool: E$c .*${H512_DET:-}")"
        if [ "$got" = "$rcw" ] && [ "$n" = 1 ]; then return 0; fi
        H512_BAD="$H512_BAD [E$c $lab: exit $got (want $rcw), $n matching lines, stderr: $(printf '%s' "$err" | head -1 | cut -c1-120)]"
    }
    H512_C5="$UW/sheets_bad465"; mkdir -p "$H512_C5/tools" "$H512_C5/docs"
    cp "$DIR/tools/font-sheets.sh" "$H512_C5/tools/"; grep -v '^coverage:' "$DIR/docs/FONT.md" > "$H512_C5/docs/FONT.md"
    H512_C6="$UW/sheets_bad466"; mkdir -p "$H512_C6/tools/fonts" "$H512_C6/docs"
    cp "$DIR/tools/font-sheets.sh" "$DIR"/tools/fontgen*.kr "$H512_C6/tools/"
    cp "$DIR/tools/fonts/apexsans.strokes" "$H512_C6/tools/fonts/"; cp "$DIR/docs/FONT.md" "$H512_C6/docs/"
    cp -rL "$DIR/std" "$H512_C6/std"
    { cat "$DIR/tools/fontspec.kr"; echo 'fn this_does_not_parse( {'; } > "$H512_C6/tools/fontspec.kr"
    if [ "$FB_FS_OK" = 1 ]; then
        h512_run 462 fontspec 2 'no argument' "$UW/gen/fs"
        H512_DET='exactly one argument' h512_run 462 fontspec 2 'two arguments' "$UW/gen/fs" "$UW/a" "$UW/b"
        H512_DET='a --flag' h512_run 462 fontspec 2 'a --flag' "$UW/gen/fs" --bogus
        H512_DET='cannot create' h512_run 463 fontspec 1 'an output directory that does not exist' "$UW/gen/fs" /nonexistent/dir
        # a write cut short: a file-size limit with SIGXFSZ ignored makes the write fail with EFBIG
        mkdir -p "$UW/specfsz"
        H512_DET='short write' h512_run 463 fontspec 1 'a write cut short by ulimit -f' bash -c 'trap "" XFSZ; ulimit -f 1 || exit 99; exec "$0" "$@"' "$UW/gen/fs" "$UW/specfsz"
        # an allocation that fails: a sheet needs ~5 MB of canvas plus as much again for the rows
        mkdir -p "$UW/specvm"
        H512_DET='out of memory' h512_run 473 fontspec 1 'ulimit -v 8000' bash -c 'ulimit -v 8000 || exit 99; exec "$0" "$@"' "$UW/gen/fs" "$UW/specvm"
    else
        H512_BAD="$H512_BAD [E462 E463: fontspec did not build]"; H512_SEEN="$H512_SEEN 462 463"
    fi
    h512_run 464 font-sheets.sh 2 'an argument' bash "$DIR/tools/font-sheets.sh" x
    h512_run 465 font-sheets.sh 1 'FONT.md without a coverage line' env KRC="$KRC" bash "$H512_C5/tools/font-sheets.sh"
    H512_DET='refused tools/fontspec.kr' h512_run 466 font-sheets.sh 1 'a fontspec.kr krc refuses' env KRC="$KRC" bash "$H512_C6/tools/font-sheets.sh"
    # 463 from the script: build is a regular file, so build/font cannot be made
    H512_C3="$UW/sheets_bad463"; mkdir -p "$H512_C3/tools" "$H512_C3/docs"
    cp "$DIR/tools/font-sheets.sh" "$H512_C3/tools/"; cp "$DIR/docs/FONT.md" "$H512_C3/docs/"; : > "$H512_C3/build"
    H512_DET='cannot create' h512_run 463 font-sheets.sh 1 'build/font cannot be created' env KRC="$KRC" bash "$H512_C3/tools/font-sheets.sh"
    h512_run 467 font-sheets.sh 1 'KRC=/nonexistent' env KRC=/nonexistent bash "$DIR/tools/font-sheets.sh"
    h512_run 467 font-sheets.sh 1 'KRC is a file that is not executable' env KRC="$DIR/docs/FONT.md" bash "$DIR/tools/font-sheets.sh"
    h512_run 467 font-sheets.sh 1 'KRC is a directory' env KRC="$DIR/docs" bash "$DIR/tools/font-sheets.sh"
    # build-app.sh (Task T3): 468 usage (exit 2), 469 no such app, 470 krc refuses (a copy whose
    # apps/bad.kr does not parse; the script resolves its tree from its own location), 467 again
    h512_run 468 build-app.sh 2 'no arguments' bash "$DIR/tools/build-app.sh"
    H512_DET='x86_64 or arm64' h512_run 468 build-app.sh 2 'an unknown architecture' env KRC="$KRC" bash "$DIR/tools/build-app.sh" hello riscv
    H512_DET='bare name' h512_run 468 build-app.sh 2 'an app name with a slash' env KRC="$KRC" bash "$DIR/tools/build-app.sh" sub/hello x86_64
    H512_DET='bare name' h512_run 468 build-app.sh 2 'an app name that starts with a dot' env KRC="$KRC" bash "$DIR/tools/build-app.sh" .hello x86_64
    H512_DET='bare name' h512_run 468 build-app.sh 2 'an empty app name' env KRC="$KRC" bash "$DIR/tools/build-app.sh" '' x86_64
    h512_run 469 build-app.sh 1 'no apps/nosuch.kr' env KRC="$KRC" bash "$DIR/tools/build-app.sh" nosuch x86_64
    H512_C7="$UW/app_bad"; mkdir -p "$H512_C7/tools" "$H512_C7/apps"
    cp "$DIR/tools/build-app.sh" "$H512_C7/tools/"; cp -rL "$DIR/std" "$H512_C7/std"
    printf 'fn app_main() -> uint64 {\n    return this does not parse {\n' > "$H512_C7/apps/bad.kr"
    H512_DET='refused apps/bad.kr' h512_run 470 build-app.sh 1 'a source krc refuses' env KRC="$KRC" bash "$H512_C7/tools/build-app.sh" bad x86_64
    # 469 for a TOOLKIT file (not only the app): a copy whose std/color.kr is gone
    H512_C8="$UW/app_nocolor"; mkdir -p "$H512_C8/tools" "$H512_C8/apps"
    cp "$DIR/tools/build-app.sh" "$H512_C8/tools/"; cp -rL "$DIR/std" "$H512_C8/std"; rm "$H512_C8/std/color.kr"
    cp "$H512_C7/apps/bad.kr" "$H512_C8/apps/bad.kr"
    H512_DET='std/color.kr' h512_run 469 build-app.sh 1 'a toolkit file is missing' env KRC="$KRC" bash "$H512_C8/tools/build-app.sh" bad x86_64
    # 475 twice: build-app is a regular file (the directory cannot be made), and a work file that
    # cannot be written (a file-size limit with SIGXFSZ ignored, so cat fails with EFBIG)
    H512_C9="$UW/app_nodir"; mkdir -p "$H512_C9/tools" "$H512_C9/apps"
    cp "$DIR/tools/build-app.sh" "$H512_C9/tools/"; cp -rL "$DIR/std" "$H512_C9/std"; cp "$H512_C7/apps/bad.kr" "$H512_C9/apps/bad.kr"; : > "$H512_C9/build-app"
    H512_DET='cannot create' h512_run 475 build-app.sh 1 'build-app cannot be made' env KRC="$KRC" bash "$H512_C9/tools/build-app.sh" bad x86_64
    H512_DET='cannot write' h512_run 475 build-app.sh 1 'the work file cannot be written (ulimit -f)' bash -c 'trap "" XFSZ; ulimit -f 1 || exit 99; KRC="$1" exec bash "$2" bad x86_64' _ "$KRC" "$H512_C7/tools/build-app.sh"
    h512_run 467 build-app.sh 1 'KRC=/nonexistent' env KRC=/nonexistent bash "$DIR/tools/build-app.sh" hello x86_64
    h512_run 467 build-app.sh 1 'KRC is a file that is not executable' env KRC="$DIR/docs/FONT.md" bash "$DIR/tools/build-app.sh" hello x86_64
    h512_run 467 build-app.sh 1 'KRC is a directory' env KRC="$DIR/docs" bash "$DIR/tools/build-app.sh" hello x86_64
    H512_SEEN="$H512_SEEN 473"
    [ "${H512_473:-0}" = 1 ] || H512_BAD="$H512_BAD [E473: the existing H5.1 fontgen ulimit -v row did not pass]"
    H512_SEENS="$(printf '%s\n' $H512_SEEN | LC_ALL=C sort -u)"
    if [ -n "$H512_R" ] && [ "$H512_R" = "$H512_SEENS" ] && [ -z "$H512_BAD" ]; then
        PASS=$((PASS+1)); echo "  PASS: H5.12 every non-fontgen host code ($(printf '%s' "$H512_R" | tr '\n' ' ')) has a trigger that prints exactly its code with its exit status"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: H5.12 registry [$(printf '%s' "$H512_R" | tr '\n' ' ')] triggers [$(printf '%s' "$H512_SEENS" | tr '\n' ' ')]; registry-only [$(comm -23 <(printf '%s\n' "$H512_R") <(printf '%s\n' "$H512_SEENS") | tr '\n' ' ')] trigger-only [$(comm -13 <(printf '%s\n' "$H512_R") <(printf '%s\n' "$H512_SEENS") | tr '\n' ' ')]$H512_BAD"
    fi
else
    FAIL=$((FAIL+1)); echo "  FAIL: H5.1 tools/fontgen.kr did not build: $(grep -m1 error "$UW/fontgen_build.txt")"
    FAIL=$((FAIL+1)); echo "  FAIL: RF1 tools/fontgen.kr did not build"
    for FB_ID in H4 H5.2 H5.4 H5.4-count H5.4-neg H5.4-dot H5.4-tie H5.5 H5.5-self H5.5-neg H5.9 H5.9-self H5.9-neg H5.9-left H5.9-left-self H5.6-tonos H5.6 H5.6-neg H1.1 H1.2 H1.2-self H1.3 H1.4 H1.5 H1.7 H1.8 RF2 H1-count H1.6 H5.10 H5.11 H5.12; do
        FAIL=$((FAIL+1)); echo "  FAIL: $FB_ID tools/fontgen.kr did not build"
    done
fi
# ---- SP1 Plan A Task T1: std/ui.kr on the fake trap (tools/ui_check.kr) ------------------
# tools/ui_check.kr runs the toolkit with no kernel: tools/ui_trap_fake.kr answers the four UI
# services from statics and fills every heap block with 0xA5, so a buffer the toolkit forgot to
# clear reads poison. It runs on the CHECKED-IN font data (a font generator mutant is the font
# rows' business). One row per ID: PASS iff >= 1 `ok` line, no FAIL line, and the run reached its
# summary line; H2-count pins the exact total, so a dropped assertion shows (plan: row conventions).
UI_KFLAGS=(--asm-strict --arch=x86_64 --target=linux --emit=elfexe)
UI_OUT=""; UI_RC=1; UI_BUILD_OK=1
"$KRC" "${UI_KFLAGS[@]}" "$DIR/tools/ui_check.kr" -o "$UW/ui_check" >"$UW/ui_check_build.txt" 2>&1 || UI_BUILD_OK=0
if [ "$UI_BUILD_OK" = 1 ]; then UI_OUT="$(timeout 30 "$UW/ui_check" "$UW" 2>&1)"; UI_RC=$?; fi
ui_ids () { printf '%s\n' "$1" | awk -v id="$2" 'BEGIN { o = 0; f = 0 } index($0, id ": ok ") == 1 { o++ } index($0, id ": FAIL ") == 1 { f++ } END { print o, f }'; }
ui_row () {  # ui_row <ID> <text>
    local io
    if [ "$UI_BUILD_OK" != 1 ]; then FAIL=$((FAIL+1)); echo "  FAIL: $1 tools/ui_check.kr did not build: $(grep -m1 error "$UW/ui_check_build.txt")"; return; fi
    # A CRASH BEFORE THE SUMMARY IS RED: the lines printed before it would otherwise pass the row
    if [ "$(printf '%s\n' "$UI_OUT" | tail -1 | cut -c1-10)" != "ui_check: " ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: $1 ui_check did not finish (exit $UI_RC; last line: $(printf '%s\n' "$UI_OUT" | tail -1 | cut -c1-100))"; return
    fi
    io="$(ui_ids "$UI_OUT" "$1")"
    if [ "${io% *}" -ge 1 ] && [ "${io#* }" = 0 ]; then
        PASS=$((PASS+1)); echo "  PASS: $1 $2 (${io% *} lines)"
    else
        FAIL=$((FAIL+1)); echo "  FAIL: $1 $2: $io (ok FAIL), exit $UI_RC: $(printf '%s\n' "$UI_OUT" | grep "^$1: FAIL" | head -3 | tr '\n' '|' | cut -c1-300)"
    fi
}
ui_row H2.L 'layout rules (D11): a column, a label, a row of three buttons share the width and the remainder goes to the last'
ui_row H2.2 'a button activates at (x, y) and (x+w-1, y+h-1) and not at (x+w, y), (x, y+h), (x-1, y); an unmatched up, a press dragged off, the right button, touch'
ui_row H2.5 'theme px per class; a refused surface_info or buffer; a cleared buffer over poisoned memory; EV_RESIZE moves visible_h and the dirty rect stays above it'
ui_row H2.fill 'every text draw fills its rect with the background first: no stale pixels after a shorter text, none inside the text rect over garbage'
ui_row H2.3 'the field: insert, cursor keys, BS and DEL by codepoint, the selection, ENTER, a tap and a drag, growth by doubling, scroll, caret and selection drawn, width in a row; the tab order and the focus ring'
ui_row H2.4 'the list: wheel and drag clamped to [0, items - rows], a click in one row with < a unit of net and gross movement selects, the four hit edges, rows drawn from the offset, a wheel over a field is not a scroll'
ui_row RF3 'an unmatched up and an EV_OVERFLOW in a batch: nothing activates, later events still run, UI_PF_TEXT follows the focus'
ui_row RF4 'invalid UTF-8 in a field: cursor steps and BS take one byte over an invalid byte and a whole valid sequence, no write past the buffer'
ui_row RF5 'an empty and an underfull list: wheel and drag leave offset 0, a click below the last item selects nothing'
ui_row H2.T 'the fake trap refuses in the kernel order (401 399 400 182 398, 404, 403) and poisons fresh (0xA5) and freed (0x5A) blocks'
ui_row H2.1 'hello: every widget rect on class 1 and class 2, the 30 alternating list items, the title bytes, the --rects lines (exact command line only)'
ui_row H2.6s 'hello first frame: mostly background, ink on it, every screen pixel opaque after the first present'
ui_row H2.7 'hello: clock text (zone sign, midnight wrap, no wall time), the console lines (raw unix, echo bytes), tap counter, exit codes 3 4 5, no leaked block'
# H2.6: the FNV-1a 64 of the WHOLE screen after hello's first flush, per class, armed per line
# (`pin H2.6 C:` of docs/FONT.md, D15). `unset` is a counted SKIP; any other value is compared. A
# mismatch leaves the frame as $UW/h26_<C>.ppm (ui_check writes it) and copies it to
# /tmp/claude-1000/h26_<C>.ppm, because $UW is removed at the end of the section.
for H26_C in 1 2; do
    H26_PIN="$(fz_get "pin H2.6 $H26_C")"
    H26_GOT="$(printf '%s\n' "$UI_OUT" | sed -n "s/^H2.6 frame $H26_C fnv=\\([0-9a-f]\\{16\\}\\)\$/\\1/p")"
    if [ "$UI_BUILD_OK" != 1 ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: H2.6 class $H26_C tools/ui_check.kr did not build"
    elif [ -z "$H26_GOT" ]; then
        FAIL=$((FAIL+1)); echo "  FAIL: H2.6 class $H26_C ui_check printed no 'H2.6 frame $H26_C fnv=' line"
    elif [ "$H26_PIN" = unset ]; then
        uw_skip H2.6 "unarmed: pin H2.6 $H26_C unset"
    elif [ "$H26_PIN" = "$H26_GOT" ]; then
        PASS=$((PASS+1)); echo "  PASS: H2.6 class $H26_C: hello's first frame matches its pin ($H26_GOT)"
    else
        mkdir -p /tmp/claude-1000; cp "$UW/h26_$H26_C.ppm" "/tmp/claude-1000/h26_$H26_C.ppm" 2>/dev/null
        FAIL=$((FAIL+1)); echo "  FAIL: H2.6 class $H26_C: frame [$H26_GOT] pin [$H26_PIN]; frame written to $UW/h26_$H26_C.ppm (copy: /tmp/claude-1000/h26_$H26_C.ppm)"
    fi
done
UI_PIN='ui_check: 528/528 ok, 0 bad'
if [ "$UI_BUILD_OK" = 1 ] && [ "$(printf '%s\n' "$UI_OUT" | tail -1)" = "$UI_PIN" ] && [ "$UI_RC" = 0 ]; then
    PASS=$((PASS+1)); echo "  PASS: H2-count ui_check pins '$UI_PIN'"
else
    FAIL=$((FAIL+1)); echo "  FAIL: H2-count ui_check ends [$(printf '%s\n' "$UI_OUT" | tail -1)] (want $UI_PIN), exit $UI_RC, build $UI_BUILD_OK"
fi
# S-FILTER: THE TWO LADDERS READ docs/ERRORS.md THROUGH ONE FILTER, AND ONLY IT.
# errdoc_codes (preamble) is what exempts the `live (host)` block from both
# ladder rows. A second, private reader in either row is how one ladder would
# begin to demand rungs for host codes while the other exempts them -- or worse,
# both would drift together and exempt something a kernel does decode. So,
# over EVERY non-comment line of this file, the preamble included (a shared
# helper lands in the preamble, which is exactly where a second reader would
# be put and, if the preamble were skipped, never seen):
#  (a) the kernel filter is called on exactly 2 lines: the structural row and
#      the behavioural row;
#  (b) the path docs/ERRORS.md, in ANY spelling ("$DIR/...", ${DIR}, unquoted,
#      relative), is on exactly SF_K lines, SF_KE of them also holding `echo `.
#      Today 7 and 3: the filter's own two (its readable-check, which is one
#      of the echo lines, and its awk input), the REC_CODE_MAX ceiling (which
#      must count host rows too), the silent-row check's two, and the errreg
#      row's two echo lines. TWO COUNTS so a new reader cannot be paid for by
#      rewording a message. A task that adds a reader raises SF_K in the same
#      commit (F1a: 8, for H5.0's raised-by grep; SF_KE stays 3), so a new
#      reader is a decision somebody wrote down rather than one a diff slipped
#      in;
#  (c) the behavioural row's python program, found exactly once, reads no
#      file: none of open( read_text read_bytes fdopen, and no ERRORS name.
# Comment lines are skipped so this prose cannot count itself; the needles
# below are assembled from pieces for the same reason.
SF_K=8
SF_KE=3
SF_NEEDLE_A="errdoc_codes"" kernel"
SF_NEEDLE_B="docs/""ERRORS.md"
SF_BODY="$(grep -v '^[[:space:]]*#' "$DIR/test.sh")"
SF_NA="$(printf '%s\n' "$SF_BODY" | grep -cF "$SF_NEEDLE_A")"
SF_NB="$(printf '%s\n' "$SF_BODY" | grep -cF "$SF_NEEDLE_B")"
SF_NBE="$(printf '%s\n' "$SF_BODY" | grep -F "$SF_NEEDLE_B" | grep -cF "echo ")"
SF_PY="$(awk -v q="'" -v lead="REC_LADDER""_DIFF=" '
    blk && substr($0, 1, 1) == q { ends++; blk = 0; next }
    blk { print; next }
    $0 ~ ("^[ \t]*" lead) && substr($0, length($0) - 11) == "python3 -c " q { starts++; blk = 1 }
    END { print "@@SF " starts + 0 " " ends + 0 }' "$DIR/test.sh")"
SF_PYN="$(printf '%s\n' "$SF_PY" | sed -n 's/^@@SF //p')"
SF_NC="$(printf '%s\n' "$SF_PY" | grep -v '^@@SF ' | grep -cE "open""\(|read_""text|read_""bytes|fd""open|ERR""ORS")"
SF_BAD=""
[ "$SF_NA" = 2 ] || SF_BAD="$SF_BAD (a) the kernel filter is called on $SF_NA lines, not 2;"
[ "$SF_NB" = "$SF_K" ] || SF_BAD="$SF_BAD (b) the ERRORS.md path is on $SF_NB lines, not $SF_K;"
[ "$SF_NBE" = "$SF_KE" ] || SF_BAD="$SF_BAD (b) $SF_NBE of the path lines are echo lines, not $SF_KE;"
if [ "$SF_PYN" != "1 1" ]; then
    SF_BAD="$SF_BAD (c) the behavioural python block was not found exactly once (starts/ends: $SF_PYN);"
elif [ "$SF_NC" != 0 ]; then
    SF_BAD="$SF_BAD (c) the behavioural python reads a file ($SF_NC lines);"
fi
if [ -z "$SF_BAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: S-FILTER both ladders read ERRORS.md through the one status filter (2 calls, $SF_K path lines of which $SF_KE echo, no file read in the python)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-FILTER$SF_BAD"
fi
# S-TRAP: THE TWO TRAP FILES SHARE ONE BODY (SPEC 7.1; plan D12, Task 0 measured `two-files`). Only
# the header and sysN layer (int 0x80 vs svc #0) may differ; the numbers, the overrides, the four
# wrappers and the entry are byte-identical between the markers (the SVC-PROG-SHARED pattern).
utbody() { awk '/UI-TRAP-SHARED-BEGIN/{f=1;next}/UI-TRAP-SHARED-END/{f=0}f' "$1"; }
UTX="$(utbody "$DIR/std/ui_trap_x86.kr")"
UTA="$(utbody "$DIR/std/ui_trap_a64.kr")"
UT_BAD=""
[ -n "$UTX" ] && [ "$UTX" = "$UTA" ] || UT_BAD="$UT_BAD the shared bodies differ or are empty: $(diff <(printf '%s\n' "$UTX") <(printf '%s\n' "$UTA") | head -4 | tr '\n' '|');"
for UT_F in ui_trap_x86.kr ui_trap_a64.kr; do
    grep -q 'UI-TRAP-SHARED-BEGIN' "$DIR/std/$UT_F" && grep -q 'UI-TRAP-SHARED-END' "$DIR/std/$UT_F" || UT_BAD="$UT_BAD $UT_F is missing a marker (the body gate would pass vacuously);"
done
if [ -z "$UT_BAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: S-TRAP std/ui_trap_x86.kr and std/ui_trap_a64.kr share a byte-identical body ($(printf '%s\n' "$UTX" | wc -l) lines) and both carry both markers"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-TRAP$UT_BAD"
fi
# S-TRAPABI: EACH TRAP FILE ON ITS OWN is the kernel's ABI (clauses a, b, c below). Split from S-TRAP so
# that a single-file mutant of the ABI is red here independently of the body-equality row.
UT_BAD=""
# (a) THE sysN LAYER IS A BYTE COPY of the proven one (tools/svc_prog.kr for int 0x80, tools/svc_prog_el0.kr
# for svc #0), extracted BY FUNCTION (fn sys1 through the end of fn sys3), not by line.
sysnbody() { awk '/^fn sys1\(/{f=1} f{print} f&&/^}/{n++; if(n==3) exit}' "$1"; }
for UT_P in "ui_trap_x86.kr svc_prog.kr" "ui_trap_a64.kr svc_prog_el0.kr"; do
    set -- $UT_P
    UT_A="$(sysnbody "$DIR/std/$1")"; UT_B="$(sysnbody "$DIR/tools/$2")"
    [ -n "$UT_A" ] && [ "$(printf '%s\n' "$UT_A" | grep -c '^fn sys')" = 3 ] && [ "$UT_A" = "$UT_B" ] || UT_BAD="$UT_BAD std/$1's sys1-sys3 are not a byte copy of tools/$2's;"
done
# (b) THE NUMBERS 1-12 ARE THE DISPATCHER'S: each `static uint64 UI_SVC_<X> = K` equals the K of
# `if n == K { return svc_<x>(` in core/syscall.kr; 13-16 are pinned as literals (Plan B's row will
# tie them to the kernel). Each name is declared exactly once, in the shared body.
for UT_M in CON_WRITE:con_write:1 F_OPEN:f_open:2 F_READ:f_read:3 F_WRITE:f_write:4 F_CLOSE:f_close:5 F_SIZE:f_size:6 MEM_ALLOC:mem_alloc:7 MEM_FREE:mem_free:8 PROC_EXIT:proc_exit:9 CMDLINE:cmdline:10 TIME_NS:time_ns:11 PROGNAME:progname:12 SURFACE_INFO::13 PRESENT::14 EVENT_WAIT::15 CLOCK::16; do
    UT_N="${UT_M%%:*}"; UT_R="${UT_M#*:}"; UT_FN="${UT_R%%:*}"; UT_K="${UT_R#*:}"
    if [ -n "$UT_FN" ]; then
        UT_KD="$(sed -n "s/^    if n == \([0-9]*\) *{ return svc_${UT_FN}(.*/\1/p" "$DIR/core/syscall.kr")"
        [ "$UT_KD" = "$UT_K" ] || UT_BAD="$UT_BAD the dispatcher's svc_$UT_FN is number [$UT_KD], not $UT_K;"
    fi
    for UT_F in ui_trap_x86.kr ui_trap_a64.kr; do
        UT_V="$(utbody "$DIR/std/$UT_F" | sed -n "s/^static uint64 UI_SVC_${UT_N} = \([0-9]*\)\$/\1/p")"
        [ "$UT_V" = "$UT_K" ] || UT_BAD="$UT_BAD $UT_F: UI_SVC_$UT_N is [$UT_V], want $UT_K;"
    done
done
# (c) THE OVERRIDE, WRAPPER AND ENTRY LINES ARE PINNED: each of these lines appears exactly once between the markers.
UT_PINS='    return sys2(UI_SVC_CON_WRITE, buf, len)
    if want == 0 { want = 1 }
    return sys1(UI_SVC_MEM_ALLOC, want)
    sys1(UI_SVC_MEM_FREE, p)
    sys1(UI_SVC_PROC_EXIT, code)
    return sys1(UI_SVC_TIME_NS, 0)
    return sys3(UI_SVC_SURFACE_INFO, out, out_len, hint)
    return sys3(UI_SVC_PRESENT, buf, rect, flags)
    return sys3(UI_SVC_EVENT_WAIT, out, max, timeout_ms)
    return sys3(UI_SVC_CLOCK, out, out_len, 0)
    return sys1(UI_SVC_CMDLINE, 0)
    exit(app_main())'
for UT_F in ui_trap_x86.kr ui_trap_a64.kr; do
    UT_B="$(utbody "$DIR/std/$UT_F")"
    while IFS= read -r UT_L; do
        [ "$(printf '%s\n' "$UT_B" | grep -cxF -- "$UT_L")" = 1 ] || UT_BAD="$UT_BAD $UT_F: the line [${UT_L# }] is not there exactly once;"
    done <<< "$UT_PINS"
done
if [ -z "$UT_BAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: S-TRAPABI each trap file on its own: the sysN layer is a copy of svc_prog*.kr, numbers 1-12 are the dispatcher's (13-16 pinned), the override, wrapper and entry lines are pinned"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-TRAPABI$UT_BAD"
fi
# S-CONCAT: the file list tools/build-app.sh concatenates is SPEC 7.1's, in its order, in ONE cat line,
# and each architecture names its own trap file.
SC_CAT="$(grep -E '^if ! cat ' "$DIR/tools/build-app.sh")"
SC_N="$(printf '%s\n' "$SC_CAT" | grep -c .)"
SC_GOT="$(printf '%s\n' "$SC_CAT" | sed -e 's/^if ! cat //' -e 's/ > .*$//' -e 's/"\$DIR\///g' -e 's/"//g')"
SC_WANT='$SRC std/ui.kr std/font_aa.kr std/font_data_16.kr std/font_data_24.kr std/font_data_32.kr std/fb.kr std/color.kr std/font.kr std/widget.kr std/$TRAP.kr'
SC_LOOP="$(grep -E '^for IN in ' "$DIR/tools/build-app.sh" | sed -e 's/^for IN in //' -e 's/; do$//' -e 's/"\$DIR\///g' -e 's/"//g')"
SC_BAD=""
[ "$SC_LOOP" = "$SC_WANT" ] || SC_BAD="$SC_BAD the up-front input check lists [$SC_LOOP], want [$SC_WANT];"
[ "$SC_N" = 1 ] || SC_BAD="$SC_BAD $SC_N cat lines, not 1;"
[ "$SC_GOT" = "$SC_WANT" ] || SC_BAD="$SC_BAD concatenated [$SC_GOT], want [$SC_WANT];"
grep -qE '^[[:space:]]*x86_64\)[[:space:]]+TRAP=ui_trap_x86[[:space:]]*;;' "$DIR/tools/build-app.sh" || SC_BAD="$SC_BAD x86_64 does not select ui_trap_x86;"
grep -qE '^[[:space:]]*arm64\)[[:space:]]+TRAP=ui_trap_a64[[:space:]]*;;' "$DIR/tools/build-app.sh" || SC_BAD="$SC_BAD arm64 does not select ui_trap_a64;"
SC_KFLAGS="$(grep -cF '"$KRC" --asm-strict --arch="$ARCH" --target=none --emit=arx "$WORKKR" -o "$OUT/${NAME}_$ARCH.arx"' "$DIR/tools/build-app.sh")"
[ "$SC_KFLAGS" = 1 ] || SC_BAD="$SC_BAD the krc command line is not exactly '--asm-strict --arch=<arch> --target=none --emit=arx <src> -o build-app/<name>_<arch>.arx' ($SC_KFLAGS lines);"
if [ -z "$SC_BAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: S-CONCAT tools/build-app.sh concatenates exactly SPEC 7.1's ten files in order, each arch with its own trap file"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-CONCAT$SC_BAD"
fi
# S-APP: both builds succeed and the header is an ARX container for that architecture: magic
# 7F 41 52 58, the u16 at 8 is 1 (x86_64) or 2 (arm64), and the u16 flags at 10 are EXACTLY 0x0001
# (PIC; WANTS_SERVICES and MODULE clear: docs/ARX_FORMAT.md, M-17). Flag bit 1 clear is what makes
# the entry's arity 0 (plan D12).
SA_BAD=""
for SA_A in x86_64 arm64; do
    rm -f "$DIR/build-app/hello_$SA_A.arx"
    SA_OUT="$("$DIR/tools/build-app.sh" hello "$SA_A" 2>&1)"; SA_RC=$?
    if [ "$SA_RC" != 0 ]; then SA_BAD="$SA_BAD $SA_A: build-app.sh exit $SA_RC ($(printf '%s' "$SA_OUT" | tail -1 | cut -c1-120));"; continue; fi
    SA_V="$(python3 -I - "$DIR/build-app/hello_$SA_A.arx" "$SA_A" <<'PYEOF'
import struct, sys
try:
    d = open(sys.argv[1], 'rb').read()
except OSError as e:
    print('BAD cannot read: %s' % e); sys.exit(0)
want = {'x86_64': 1, 'arm64': 2}[sys.argv[2]]
bad = []
if len(d) < 64: bad.append('%d bytes' % len(d))
else:
    if d[0:4] != b'\x7fARX': bad.append('magic %r' % d[0:4])
    arch, flags = struct.unpack_from('<HH', d, 8)
    if arch != want: bad.append('arch %d, want %d' % (arch, want))
    if flags != 1: bad.append('flags 0x%04x, want 0x0001' % flags)
print('ok' if not bad else 'BAD ' + ', '.join(bad))
PYEOF
)"
    [ "$SA_V" = ok ] || SA_BAD="$SA_BAD $SA_A: $SA_V;"
    SA_W="$(ls -A "$DIR/build-app" | grep -c '^\.work\.')"
    [ "$SA_W" = 0 ] || SA_BAD="$SA_BAD $SA_A: $SA_W work files are left in build-app/;"
done
if [ -z "$SA_BAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: S-APP build-app.sh builds hello for x86_64 and arm64: ARX magic, arch 1 / 2, flags exactly 0x0001"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-APP$SA_BAD"
fi
# S-SVC (SPEC 4.1: trap-only): the services TABLE stays 12 slots, and svc_init names no UI function.
SV_BAD=""
[ "$(grep -cE '^static uint64 SVC_COUNT[[:space:]]*=[[:space:]]*12[[:space:]]*(//.*)?$' "$DIR/core/arxsvc.kr")" = 1 ] || SV_BAD="$SV_BAD core/arxsvc.kr does not hold exactly one 'static uint64 SVC_COUNT = 12';"
SV_BODY="$(awk '/^fn svc_init/{f=1} f{print} f&&/^}/{exit}' "$DIR/core/arxsvc.kr" | sed 's,//.*$,,')"
[ "$(printf '%s\n' "$SV_BODY" | grep -c 'svc_table')" -ge 3 ] || SV_BAD="$SV_BAD svc_init's body was not found (the row would pass vacuously);"
SV_HIT="$(printf '%s\n' "$SV_BODY" | grep -E 'ui_|comp_|surface|present|event_wait|clock' | head -2 | tr '\n' '|')"
[ -z "$SV_HIT" ] || SV_BAD="$SV_BAD svc_init names a UI service: $SV_HIT"
if [ -z "$SV_BAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: S-SVC SVC_COUNT is 12 and svc_init names none of ui_ comp_ surface present event_wait clock"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-SVC$SV_BAD"
fi
# S-SWAPGS: no new swapgs. Over every .kr outside ci/ (and .git and this section's scratch), the
# non-comment lines of the RAW source (not string-stripped: the instruction is a string) hold
# `"swapgs` exactly twice, both in core/syscall.kr.
SG_HITS="$(find "$DIR" \( -path "$DIR/ci" -o -path "$DIR/.git" -o -path "$DIR/.uihost" \) -prune -o -name '*.kr' -type f -print0 | xargs -0 grep -n '"swapgs' 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//')"
SG_N="$(printf '%s\n' "$SG_HITS" | grep -c .)"
SG_K="$(printf '%s\n' "$SG_HITS" | grep -c "^$DIR/core/syscall.kr:")"
if [ "$SG_N" = 2 ] && [ "$SG_K" = 2 ]; then
    PASS=$((PASS+1)); echo "  PASS: S-SWAPGS exactly two non-comment \"swapgs lines, both in core/syscall.kr"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-SWAPGS $SG_N non-comment lines ($SG_K in core/syscall.kr), want 2 and 2: $(printf '%s\n' "$SG_HITS" | head -4 | tr '\n' '|')"
fi
# S-VEC8 (D26): a64_svc_install patches vector entry 8 only: exactly one `base + 8 * 128` and exactly one store32( in its body.
V8_BODY="$(awk '/^fn a64_svc_install/{f=1} f{print} f&&/^}/{exit}' "$DIR/arch/arm64/a64_svc.kr" | sed 's,//.*$,,')"
V8_A="$(printf '%s\n' "$V8_BODY" | grep -c 'base + 8 \* 128')"
V8_B="$(printf '%s\n' "$V8_BODY" | grep -c 'store32(')"
if [ "$V8_A" = 1 ] && [ "$V8_B" = 1 ]; then
    PASS=$((PASS+1)); echo "  PASS: S-VEC8 a64_svc_install has one 'base + 8 * 128' and one store32( (vector entry 8 only)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-VEC8 a64_svc_install body has $V8_A 'base + 8 * 128' and $V8_B 'store32(' (want 1 and 1)"
fi
# S-SKIP: THE COUNTED SKIP LIST IS EXACTLY THE DECLARED ONE (SPEC 11.1, "Arming"; plan D15).
# Expected = {H1.6 while any `pin H1.6 NN:` reads unset} +
# {H5.11 while any `fnv font_data_NN:` reads unset} + {H2.6 while any `pin H2.6 C:` reads unset}. The recorded set (uw_skip)
# must equal it, and the coupling must hold: `approved: none` means EVERY pin line reads
# unset; any other value means none does and `coverage: complete`. Each key must be one line.
SS_COV="$(grep -E '^coverage: (partial|complete)$' "$DIR/docs/FONT.md")"
SS_APPR="$(fz_get approved)"
SS_BAD=""; SS_ANYUNSET=0; SS_ALLUNSET=1; SS_W16=0; SS_W511=0; SS_W26=0
for SS_K in "fnv font_data_16" "fnv font_data_24" "fnv font_data_32" "pin H1.6 16" "pin H1.6 24" "pin H1.6 32" "pin H2.6 1" "pin H2.6 2"; do
    SS_V="$(fz_get "$SS_K")"
    case "$SS_V" in @@*) SS_BAD="$SS_BAD '$SS_K:' is on ${SS_V#@@} lines, not 1;" ;; esac
    if [ "$SS_V" = unset ]; then
        SS_ANYUNSET=1
        case "$SS_K" in "pin H1.6"*) SS_W16=1 ;; "pin H2.6"*) SS_W26=1 ;; "fnv "*) SS_W511=1 ;; esac
    else
        SS_ALLUNSET=0
    fi
done
case "$SS_APPR" in @@*) SS_BAD="$SS_BAD 'approved:' is on ${SS_APPR#@@} lines, not 1;" ;; esac
if [ "$SS_APPR" = none ]; then
    [ "$SS_ALLUNSET" = 1 ] || SS_BAD="$SS_BAD approved: none, but a pin line is set;"
else
    [ "$SS_ANYUNSET" = 0 ] || SS_BAD="$SS_BAD approved: $SS_APPR, but a pin line still reads unset;"
    [ "$SS_COV" = "coverage: complete" ] || SS_BAD="$SS_BAD approved: $SS_APPR, but the coverage line is [$SS_COV];"
fi
SS_WANT=""
[ "$SS_W16" = 1 ] && SS_WANT="$SS_WANT H1.6"
[ "$SS_W511" = 1 ] && SS_WANT="$SS_WANT H5.11"
[ "$SS_W26" = 1 ] && SS_WANT="$SS_WANT H2.6"
SS_WANT="$(printf '%s\n' $SS_WANT | LC_ALL=C sort -u | tr '\n' ' ')"
SS_GOT="$(printf '%s\n' $UWSKIPS | LC_ALL=C sort -u | tr '\n' ' ')"
[ "$SS_WANT" = "$SS_GOT" ] || SS_BAD="$SS_BAD skipped [$SS_GOT] but the freeze record declares [$SS_WANT];"
if [ -z "$SS_BAD" ]; then
    PASS=$((PASS+1)); echo "  PASS: S-SKIP the counted skip list is exactly [$SS_GOT] (approved: $SS_APPR)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: S-SKIP$SS_BAD"
fi
echo "  NOTE: ui-host counted SKIPs: $UWSKIP [$(printf '%s\n' $UWSKIPS | LC_ALL=C sort -u | tr '\n' ' ')]"
rm -rf "$UW"

# @@section arm64
APX_SEEN="$APX_SEEN arm64"
echo "=== arm64 (delegated to test-arm64.sh) ==="
A64OUT="$DIR/arm64_gate_run.txt"
"$DIR/test-arm64.sh" >"$A64OUT" 2>&1
a64rc=$?
a64pass=$(grep -c "PASS:" "$A64OUT" 2>/dev/null || echo 0)
if [ $a64rc -eq 0 ]; then
    # Quiet on success: the delegated gate prints ~80 rows of its own and this
    # suite already prints hundreds. Everything is in $A64OUT either way.
    PASS=$((PASS+1)); echo "  PASS: the arm64 gate passes ($a64pass rows; full output in ${A64OUT##*/})"
else
    sed 's/^/  /' "$A64OUT"
    FAIL=$((FAIL+1)); echo "  FAIL: the arm64 gate (exit $a64rc)"
fi

# @@section filter-selftest
APX_SEEN="$APX_SEEN filter-selftest"
# The one row filter-check runs THROUGH the filter (APEX_ONLY=filter-selftest):
# that the cut-down run reaches a section's rows at all. COUNTED ONLY THERE: in
# a full run this row could not fail, and a row that cannot fail is vacuous.
# The full run's evidence that this section was entered is filter-check's
# coverage row, not this one.
if [ -n "${APEX_ONLY_CHILD:-}" ]; then
    PASS=$((PASS+1)); echo "  PASS: the section filter reaches a section's rows"
else
    echo "  SKIP: the filter's own reach is counted only through the filter (filter-check runs it)"
fi
# @@section filter-check
APX_SEEN="$APX_SEEN filter-check"
echo "=== the APEX_ONLY section filter: never a gate, never a silent skip ==="
# A FULL RUN ENTERED EVERY SECTION. Each `# @@section <name>` marker is followed
# by `APX_SEEN="$APX_SEEN <name>"`, so a run without APEX_ONLY that reaches this
# line has been through every marked section in file order. A filter that
# misfired in a full run, an `exit` left in a section, or a marker without its
# line reddens this.
APX_WANT="$(sed -n 's/^# @@section \([a-z0-9-]*\)$/ \1/p' "$DIR/test.sh" | tr -d '\n')"
if [ -n "${APEX_ONLY_CHILD:-}" ]; then
    # Uncounted: a cut-down run cannot prove what a full run entered.
    echo "  SKIP: section coverage is a full-run property (this is an APEX_ONLY run)"
elif [ -z "${APEX_ONLY:-}" ] && [ -n "$APX_WANT" ] && [ "$APX_SEEN" = "$APX_WANT" ]; then
    PASS=$((PASS+1)); echo "  PASS: a full run entered every section:$APX_SEEN"
else
    FAIL=$((FAIL+1)); echo "  FAIL: sections entered [$APX_SEEN], declared [$APX_WANT], APEX_ONLY='${APEX_ONLY:-}'"
fi
# THE MARKERS ARE WELL FORMED: one preamble end, one tail after every section,
# names unique, each marker followed by its own APX_SEEN line, none before the
# preamble ends.
APX_FORM="$(awk '
    /^# @@preamble-end$/ { pe++; pel = NR }
    /^# @@tail$/ { tl++; tll = NR }
    prev != "" { if ($0 != "APX_SEEN=\"$APX_SEEN " prev "\"") bad = bad " " prev "-no-seen-line"; prev = "" }
    /^# @@section / { n++; if (seen[$3]++) bad = bad " dup-" $3; if (pel == 0) bad = bad " before-preamble-" $3; last = NR; prev = $3 }
    END { if (pe != 1) bad = bad " preamble-end-x" pe; if (tl != 1) bad = bad " tail-x" tl
          if (tll < last) bad = bad " tail-before-a-section"; if (n != 10) bad = bad " sections-" n
          print (bad == "" ? "OK" : bad) }' "$DIR/test.sh")"
if [ "$APX_FORM" = OK ]; then
    PASS=$((PASS+1)); echo "  PASS: the section markers are well formed (10 sections, one tail)"
else
    FAIL=$((FAIL+1)); echo "  FAIL: section markers:$APX_FORM"
fi
# AN UNKNOWN NAME IS AN ERROR, never an empty run that reports nothing failed.
# The two recursive rows first check the filter is THERE: without it a nested
# test.sh would be a second full gate writing the same image and logs. They are
# launched with APEX_ONLY_CHILD CLEARED (env -u): inside an APEX_ONLY run that
# flag is inherited, and a grandchild that saw it would skip the filter and run
# the whole gate. Depth: 1 in the full gate, 2 under APEX_ONLY=filter-check.
APX_HAVE=0
grep -q '^    APEX_ONLY_CHILD=1 bash "$APX_CUT" <&0 & APX_PID=$!; wait "$APX_PID"; APX_RC=$?; APX_PID=""$' "$DIR/test.sh" && APX_HAVE=1
# THE STATUS IS COLLECTED THROUGH `||`, so these rows never depend on the
# shell's errexit state: under `set -e` a bare `X="$(...)"` whose status is the
# expected 2 would end the gate instead of being read by the row.
APX_O="no filter in test.sh"; APX_RC=x
if [ "$APX_HAVE" = 1 ]; then
    APX_RC=0; APX_O="$(env -u APEX_ONLY_CHILD APEX_ONLY=no-such-section timeout 60 "$DIR/test.sh" 2>&1)" || APX_RC=$?
fi
if [ "$APX_RC" = 2 ] && printf '%s' "$APX_O" | grep -q 'APEX_ONLY: no such section: no-such-section'; then
    PASS=$((PASS+1)); echo "  PASS: APEX_ONLY with an unknown section name exits 2 and names it"
else
    FAIL=$((FAIL+1)); echo "  FAIL: APEX_ONLY=no-such-section: rc=$APX_RC [$(printf '%s' "$APX_O" | tail -2 | tr '\n' '|')]"
fi
# THROUGH THE FILTER: the real section's row runs, nothing else does, and the
# tally says NOT A GATE (it does not match the gate's `=== N passed, M failed ===`).
APX_O="no filter in test.sh"; APX_RC=x
if [ "$APX_HAVE" = 1 ]; then
    APX_RC=0; APX_O="$(env -u APEX_ONLY_CHILD APEX_ONLY=filter-selftest timeout 120 "$DIR/test.sh" 2>&1)" || APX_RC=$?
fi
if [ "$APX_RC" = 0 ] && printf '%s' "$APX_O" | grep -q "PASS: the section filter reaches a section's rows" \
   && printf '%s' "$APX_O" | grep -qx '=== APEX_ONLY=filter-selftest (NOT A GATE): 1 passed, 0 failed ===' \
   && ! printf '%s' "$APX_O" | grep -q '^=== compile' && ! printf '%s' "$APX_O" | grep -qE '^=== [0-9]+ passed'; then
    PASS=$((PASS+1)); echo "  PASS: APEX_ONLY runs exactly the named section and is never reported as a gate"
else
    FAIL=$((FAIL+1)); echo "  FAIL: APEX_ONLY=filter-selftest: rc=$APX_RC [$(printf '%s' "$APX_O" | tail -3 | tr '\n' '|')]"
fi

# @@tail
GATE_DONE=1
if [ -n "${APEX_ONLY_CHILD:-}" ]; then
    echo "=== APEX_ONLY=${APEX_ONLY:-?} (NOT A GATE): $PASS passed, $FAIL failed ==="
else
    echo "=== $PASS passed, $FAIL failed ==="
fi
[ "$FAIL" -eq 0 ]
