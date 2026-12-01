#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for SP1 Plan A: the font, the toolkit, and the gate rows that
# keep the error registry honest about both.
#
# A MUTANT IS KILLED ONLY IF EVERY ROW IT NAMES PRINTS ITS OWN `FAIL:` LINE.
# Each invocation is
#
#     mutate "$F_X" "<id> [<ROW>,<ROW>] <what the mutant does>" 'old' 'new'
#
# (check_mutants.py's CALLV form; anchors never contain a single quote). A
# mutant that turns some OTHER row red, or that breaks the script so that no
# row prints at all, is SURVIVED, not killed: a kill nobody can attribute is the
# vacuous kind this campaign exists to rule out.
#
# The rows map to judges here:
#   H*, S-*, RF*   APEX_ONLY=ui-host ./test.sh; the line `  FAIL: <ID> ...`.
#                  Boots nothing, needs no lock.
#   LADDER-B       the behavioural ladder row (section session):
#                  `  FAIL: ar_strerror's behaviour and ERRORS.md disagree`.
#   LADDER-S       the structural ladder row (section session):
#                  `  FAIL: ar_strerror coverage`.
#                  Both run APEX_ONLY=compile,session UNDER THE GATE LOCK
#                  ($GATE_LOCK), which the worktrees of this repo share. If a
#                  caller already holds it (`flock $GATE_LOCK tools/mutate_ui.sh`,
#                  which flock(1) shows as an open fd on the lock file in this
#                  process), the ladder runs under THAT hold; a second flock
#                  would wait for the first forever, and the other worktree's
#                  gate with it. Otherwise it takes the lock with a timeout
#                  ($GATE_LOCK_WAIT s, default 3600) and stops loudly when that
#                  runs out, never waiting forever.
#   CHECK-ERRORS   python3 tools/check_errors.py exits non-zero AND its output
#                  matches the ERE in $CE_NEEDLE, set on the line before the
#                  mutate call (mutate clears it after every mutant). A
#                  CHECK-ERRORS row with no needle stops the campaign: any red
#                  is not a kill, an unrelated breakage would read as one.
#
# WHERE IT RUNS. The baseline may run in a checkout (hardtest.sh section 4 runs
# every campaign with MUTATE_BASELINE_ONLY=1). The MUTATION PHASE REFUSES to run
# where $DIR/.git exists: it edits test.sh and the registry checkers in place,
# and a campaign killed halfway through a real checkout leaves a mutant behind
# (memory mutation-campaign-clobbers-edits). Make the scratch with
#     git -C <wt> archive HEAD | tar -x -C /tmp/claude-1000/sp1a-mu.XXXX
#     cp -a <wt>/ci/.krc /tmp/claude-1000/sp1a-mu.XXXX/ci/.krc
# ci/.krc IS A SOURCE INPUT, not only the compiler: tools/arshcli.kr,
# tools/arshcfg.kr and tools/x86emu.kr import KernRift's std through
# ../ci/.krc/kernrift/std/, and tools/mkfatimage.py ignores $KRC. Without it every
# mutant of an importing host tool is "killed" by a compile failure. So both
# phases refuse to run without a real (not symlinked) ci/.krc.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
GATE_LOCK="${GATE_LOCK:-/tmp/claude-1000/gate.lock}"

if [ -L "$DIR/ci/.krc" ] || [ ! -d "$DIR/ci/.krc/kernrift/std" ]; then
    echo "mutate_ui: $DIR/ci/.krc/kernrift/std is missing, or ci/.krc is a symlink."
    echo "    Copy it in: cp -a <worktree>/ci/.krc $DIR/ci/.krc (a copy, never a symlink)."
    exit 1
fi
[ -x "$KRC" ] || { echo "mutate_ui: KRC=$KRC is not executable"; exit 1; }

# The targets. Every one is F_<name>="$DIR/<path>", which check_mutants.py
# resolves for any extension (FANYVAR).
F_TEST="$DIR/test.sh"
F_ERRDOC="$DIR/docs/ERRORS.md"
F_FONTGEN="$DIR/tools/fontgen.kr"
F_FPARSE="$DIR/tools/fontgen_parse.kr"
F_CRLF="$DIR/tests/fontsrc/good_crlf.strokes"
GATE_LOCK_WAIT="${GATE_LOCK_WAIT:-3600}"
CE_NEEDLE=""

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mutate_ui.XXXX")"
BAKS="$WORK/bak"; mkdir -p "$BAKS"
# BAK RESTORE: every file a mutant touched goes back on any exit. The backup is
# taken the first time a file is mutated, from the unmutated tree.
restore_all () {
    local b
    for b in "$BAKS"/*.orig; do
        [ -e "$b" ] || continue
        cp "$b" "$(cat "${b%.orig}.path")"
    done
}
# P31_MADE: P31 removes the file it made on any exit, and only that file.
P31_MADE=0
trap 'restore_all; [ "$P31_MADE" = 1 ] && rm -f "$DIR/tools/x.sh"; rm -rf "$WORK"' EXIT

killed=0; survived=0; noop=0

# --- judges -------------------------------------------------------------------
# Each prints the run's output into $WORK/<kind>.txt once per mutant.
run_uihost () { APEX_ONLY=ui-host KRC="$KRC" timeout 600 "$DIR/test.sh" > "$WORK/uihost.txt" 2>&1; }
# gate_lock_inherited: 0 iff an fd of THIS process is open on $GATE_LOCK, which
# is what `flock <lock> <cmd>` leaves in <cmd> while it holds the lock.
gate_lock_inherited () {
    local real fd
    real="$(readlink -f "$GATE_LOCK" 2>/dev/null)"
    [ -n "$real" ] || return 1
    for fd in /proc/$$/fd/*; do
        [ "$(readlink "$fd" 2>/dev/null)" = "$real" ] && return 0
    done
    return 1
}
# gate_locked <cmd...>: run <cmd> holding the gate lock, without ever waiting
# forever. Returns <cmd>'s status, or 75 if the lock could not be had.
gate_locked () {
    if gate_lock_inherited; then "$@"; return; fi
    # A MISSING LOCK DIRECTORY is not "a ladder row is red": flock fails before
    # running anything, and the baseline used to report that as a red row with
    # an empty excerpt.
    mkdir -p "$(dirname "$GATE_LOCK")" || return 75
    flock -w "${GATE_LOCK_WAIT:-3600}" -E 75 "$GATE_LOCK" "$@"
}
run_ladder () {
    local rc=0
    gate_locked env APEX_ONLY=compile,session KRC="$KRC" timeout 3000 "$DIR/test.sh" \
        > "$WORK/ladder.txt" 2>&1 || rc=$?
    if [ "$rc" = 75 ]; then
        echo "mutate_ui: could not take the gate lock $GATE_LOCK within ${GATE_LOCK_WAIT}s"
        echo "    (another gate holds it, or its directory cannot be made) -- stopping, no verdict"
        exit 2
    fi
}
row_red () {  # row_red <ROW> -- 0 iff that row printed its FAIL line
    case "$1" in
        H*|S-*|RF*)
            awk -v id="$1" 'index($0, "  FAIL: " id " ") == 1 || $0 == "  FAIL: " id { f = 1 } END { exit !f }' \
                "$WORK/uihost.txt" ;;
        LADDER-B) grep -qF "  FAIL: ar_strerror's behaviour and ERRORS.md disagree" "$WORK/ladder.txt" ;;
        LADDER-S) grep -qF "  FAIL: ar_strerror coverage" "$WORK/ladder.txt" ;;
        CHECK-ERRORS)
            if [ -z "$CE_NEEDLE" ]; then
                echo "mutate_ui: a CHECK-ERRORS row needs CE_NEEDLE (the message that is the kill)" >&2; exit 2
            fi
            if python3 "$DIR/tools/check_errors.py" > "$WORK/checkerr.txt" 2>&1; then return 1; fi
            grep -qE "$CE_NEEDLE" "$WORK/checkerr.txt" ;;
        *) echo "mutate_ui: no judge for row '$1'" >&2; exit 2 ;;
    esac
}
judge () {  # judge <ROW,ROW,...> -- 0 iff every named row is red
    local rows="$1" r need_ui=0 need_lad=0
    for r in ${rows//,/ }; do
        case "$r" in H*|S-*|RF*) need_ui=1 ;; LADDER-*) need_lad=1 ;; esac
    done
    [ "$need_ui" = 1 ] && run_uihost
    # A MUTANT THAT BREAKS THE BUILD IS NOT A KILL: the rows then print FAIL for the
    # wrong reason ("tools/fontgen.kr did not build"), and every mutant of the tool
    # would read as killed. It is reported as a bad mutant instead.
    # THE RULE IS NARROW (Task T3 fix round 1): it applies when a row the mutant NAMES prints
    # `did not build`. A mutant of the generator's parser that makes the shipped font refuse to
    # generate (S12-S14) turns fontcheck / fontspec rows red with `did not build` downstream, while
    # the named row H5.1 is red on its own account; those downstream lines are not a build failure
    # of the mutant's own tool, so they no longer void the kill. SOME ROWS SAY IT AS `build 0` (H2-count,
    # H5.2-H5.4, H5.7, H5.8 and their counts print their build flag), so a named row whose FAIL line
    # carries `build 0` voids the kill too (T3 fix round 2, r1-m1).
    if [ "$need_ui" = 1 ]; then
        for r in ${rows//,/ }; do
            case "$r" in H*|S-*|RF*)
                if awk -v id="$r" 'index($0, "  FAIL: " id " ") == 1 && (index($0, "did not build") || $0 ~ /build 0([^0-9]|$)/) { f = 1 } END { exit !f }' "$WORK/uihost.txt"; then
                    echo "            the mutant does not BUILD (row $r says so): not a kill"; return 1
                fi ;;
            esac
        done
    fi
    [ "$need_lad" = 1 ] && run_ladder
    for r in ${rows//,/ }; do
        row_red "$r" || { echo "            row $r stayed green"; return 1; }
    done
    return 0
}

# --- mutate <file> <"id [ROWS] text"> <old> <new> ---------------------------
mutate () {
    local f="$1" name="$2" old="$3" new="$4" key rows n
    rows="$(printf '%s' "$name" | sed -n 's/^[^ ]* \[\([^]]*\)\].*/\1/p')"
    if [ -z "$rows" ]; then echo "mutate_ui: '$name' names no [ROWS]" >&2; exit 2; fi
    key="$BAKS/$(printf '%s' "$f" | md5sum | cut -c1-16)"
    if [ ! -e "$key.orig" ]; then cp "$f" "$key.orig"; printf '%s' "$f" > "$key.path"; fi
    key="$key.orig"
    cp "$key" "$f"
    # THE NO-OP GUARD, and exactly once: an anchor that matches twice mutates
    # whichever copy comes first (check_mutants.py says why that is not
    # hypothetical), and one that matches nothing leaves the tree unmutated and
    # every row green. Neither is a verdict.
    n="$(python3 - "$f" "$old" <<'PYEOF'
import sys
print(open(sys.argv[1]).read().count(sys.argv[2]))
PYEOF
)"
    if [ "$n" != 1 ]; then
        # CE_NEEDLE IS CLEARED HERE TOO: a stale needle left by a stale anchor would
        # judge the next CHECK-ERRORS mutant that forgot its own.
        echo "  NO-OP:    $name  (anchor matches $n times -- NOT a kill)"; noop=$((noop+1)); CE_NEEDLE=""; return
    fi
    python3 - "$f" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    if judge "$rows"; then echo "  killed:   $name"; killed=$((killed+1))
    else echo "  SURVIVED: $name"; survived=$((survived+1)); fi
    cp "$key" "$f"
    CE_NEEDLE=""
}

# --- baseline -----------------------------------------------------------------
echo "=== baseline ==="
run_uihost
if grep -q '^  FAIL: ' "$WORK/uihost.txt" || ! grep -qE '^=== APEX_ONLY=ui-host \(NOT A GATE\): [0-9]+ passed, 0 failed ===$' "$WORK/uihost.txt"; then
    echo "  BASELINE FAILS: APEX_ONLY=ui-host is not clean -- fix that before reading anything below"
    grep -E '^  FAIL: |^=== ' "$WORK/uihost.txt" | head -8 | sed 's/^/    /'
    exit 1
fi
echo "  ui-host: $(tail -1 "$WORK/uihost.txt")"
if ! python3 "$DIR/tools/check_errors.py" > "$WORK/checkerr.txt" 2>&1; then
    echo "  BASELINE FAILS: tools/check_errors.py is red unmutated"; sed -n '1,4p' "$WORK/checkerr.txt" | sed 's/^/    /'
    exit 1
fi
echo "  check_errors.py: $(tail -1 "$WORK/checkerr.txt")"
[ -e "$DIR/tools/x.sh" ] && { echo "  BASELINE FAILS: tools/x.sh exists; P31 creates it"; exit 1; }

# SELF-TEST OF THE BUILD RULE: a mutant that breaks the build must NOT be judged a
# kill, whichever tool it breaks. fontgen.kr is made unbuildable, judge() is asked
# about H5.1, and it must answer "not a kill" and say why. (Boots nothing.)
selftest_build () {
    local f="$DIR/tools/fontgen.kr" key rc out
    key="$BAKS/$(printf '%s' "$f" | md5sum | cut -c1-16)"
    if [ ! -e "$key.orig" ]; then cp "$f" "$key.orig"; printf '%s' "$f" > "$key.path"; fi
    printf '\nfn this_does_not_compile( {\n' >> "$f"
    out="$(judge H5.1 2>&1)"; rc=$?
    cp "$key.orig" "$f"
    if [ "$rc" = 0 ] || ! printf '%s' "$out" | grep -q 'does not BUILD'; then
        echo "  BASELINE FAILS: judge() counts a mutant that does not build as a kill"; exit 1
    fi
    echo "  build rule: a mutant that does not build is not a kill (self-tested)"
}
selftest_build
# THE SAME, for the rows that say `build 0` instead of `did not build`: font_check.kr and
# ui_check.kr are made unbuildable in turn and judge() is asked about H5.7 and H2-count.
selftest_build0 () {  # selftest_build0 <file> <row>
    local f="$1" key rc out
    key="$BAKS/$(printf '%s' "$f" | md5sum | cut -c1-16)"
    if [ ! -e "$key.orig" ]; then cp "$f" "$key.orig"; printf '%s' "$f" > "$key.path"; fi
    printf '\nfn this_does_not_compile( {\n' >> "$f"
    out="$(judge "$2" 2>&1)"; rc=$?
    cp "$key.orig" "$f"
    if [ "$rc" = 0 ] || ! printf '%s' "$out" | grep -q 'does not BUILD'; then
        echo "  BASELINE FAILS: judge() counts an unbuildable ${f##*/} as a kill of $2"; exit 1
    fi
    echo "  build rule: an unbuildable ${f##*/} is not a kill of $2 (self-tested, the 'build 0' rows)"
}
selftest_build0 "$DIR/tools/font_check.kr" H5.7
selftest_build0 "$DIR/tools/font_check.kr" H5.4
selftest_build0 "$DIR/tools/ui_check.kr" H2-count

# BASELINE-ONLY MODE, for hardtest.sh: proves the campaign still measures
# something without sitting through the mutants. It stops BEFORE the ladder
# baseline, which boots QEMU and takes the gate lock that hardtest's caller may
# already hold.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

if [ -e "$DIR/.git" ]; then
    echo "mutate_ui: $DIR/.git exists -- the mutation phase runs only in a git-archive scratch copy"
    exit 1
fi
if gate_lock_inherited; then
    echo "  (ladder baseline: APEX_ONLY=compile,session; gate lock inherited from the caller)"
else
    echo "  (ladder baseline: APEX_ONLY=compile,session under $GATE_LOCK, waiting at most ${GATE_LOCK_WAIT}s)"
fi
run_ladder
if [ ! -s "$WORK/ladder.txt" ]; then
    echo "  BASELINE FAILS: the ladder run printed nothing (test.sh did not start) -- not a ladder verdict"
    exit 1
fi
if ! grep -qF "  PASS: every documented code decodes when ar_strerror is actually called" "$WORK/ladder.txt" \
   || ! grep -qF "  PASS: ar_strerror covers every documented code, with no duplicates" "$WORK/ladder.txt"; then
    echo "  BASELINE FAILS: a ladder row is not green unmutated"
    grep -E "ar_strerror|decode comparison|documented kernel codes" "$WORK/ladder.txt" | head -6 | sed 's/^/    /'
    exit 1
fi
echo "  both ladder rows green"

echo "=== F1a-gate: the shared status filter and the registry checkers ==="
mutate "$F_TEST" "50 [LADDER-B] the ladders' host filter widened from exactly live (host) to any status starting live" \
    '(st == "live (host)")' \
    '(st ~ /^live/)'
mutate "$F_TEST" "P2 [S-FILTER] the behavioural python rebuilds its documented set from the file, REC_DOC_CODES left in place" \
    'doc = set(int(x) for x in os.environ["REC_DOC_CODES"].split())' \
    'doc = set(int(x) for x in os.environ["REC_DOC_CODES"].split())
doc = set(int(m.group(1)) for m in (re.match(r"\| (\d+) \|", l) for l in open("$DIR/docs/ERRORS.md")) if m)'
mutate "$F_TEST" "G1 [S-FILTER] the structural ladder reads ERRORS.md itself again instead of the shared filter" \
    'LADDER_DOC="$(errdoc_codes kernel)"' \
    'LADDER_DOC="$(sed -n "s/^| \([0-9]*\) |.*/\1/p" "$DIR/docs/ERRORS.md")"'
mutate "$F_TEST" "G4 [S-FILTER] a second ERRORS.md reader placed in the preamble, where a shared helper would go" \
    'APX_SEEN=""
# THE ONE STATUS FILTER' \
    'APX_SEEN=""
LADDER_PRE="$(grep -c x "$DIR/docs/ERRORS.md")"
# THE ONE STATUS FILTER'
mutate "$F_TEST" "G5 [S-FILTER] the behavioural python reads the registry through pathlib, with no open( and no whole name" \
    'if not doc: sys.exit(3)' \
    'if not doc: sys.exit(3)
_t = __import__("pathlib").Path(os.environ.get("D", ".") + "/docs/" + "ERR" + "ORS.md").read_text()'
mutate "$F_TEST" "G6 [S-FILTER] the structural row gains a reader of the RELATIVE path" \
    'LADDER_SRC="$(sed' \
    'LADDER_REL="$(grep -c x docs/ERRORS.md)"
LADDER_SRC="$(sed'
CE_NEEDLE='^  1 E_BD_RANGE is `live \(host\)` but is declared in core/blockdev\.kr, not under tools/$'
mutate "$F_ERRDOC" "G3 [CHECK-ERRORS] a kernel code (1, E_BD_RANGE, core/blockdev.kr) relabelled live (host), which both ladders would then exempt" \
    '| 1 | `E_BD_RANGE` | Block index ≥ device block count (read, write, or zero) | `bdram_read`/`bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`) | live |' \
    '| 1 | `E_BD_RANGE` | Block index ≥ device block count (read, write, or zero) | `bdram_read`/`bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`) | live (host) |'
CE_NEEDLE='^  row 1 E_BD_RANGE: status column unreadable \(no trailing `\|`\?\)$'
mutate "$F_ERRDOC" "G7 [CHECK-ERRORS] row 1 loses its trailing pipe, so no status regex reads it (and a host label on it would exempt it unseen)" \
    '| 1 | `E_BD_RANGE` | Block index ≥ device block count (read, write, or zero) | `bdram_read`/`bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`) | live |' \
    '| 1 | `E_BD_RANGE` | Block index ≥ device block count (read, write, or zero) | `bdram_read`/`bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`) | live'
CE_NEEDLE="^  row 1 E_BD_RANGE: status '' is not one of live, live \\(\\.\\.\\.\\), future, reserved, retired, silent$"
mutate "$F_ERRDOC" "G8 [CHECK-ERRORS] row 1's status cell emptied, which check 4 and the host guard would both skip" \
    '| 1 | `E_BD_RANGE` | Block index ≥ device block count (read, write, or zero) | `bdram_read`/`bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`) | live |' \
    '| 1 | `E_BD_RANGE` | Block index ≥ device block count (read, write, or zero) | `bdram_read`/`bdram_write`/`bdram_zero` (`core/blockdev_ram.kr`) ||'
mutate "$F_TEST" "G2 [LADDER-S] the structural ladder gets an empty documented set (it must fail, not pass over nothing)" \
    'LADDER_DOC="$(errdoc_codes kernel)"' \
    'LADDER_DOC="$(errdoc_codes kernel | head -0)"'

echo "=== F1a: fontgen's parser, its refusals and the bad-source corpus ==="
mutate "$F_FPARSE" "39 [H5.1] the 457 ink check never fires" \
    'if bad != 0 {' \
    'if bad != 0 && bad == 2 {'
mutate "$F_FPARSE" "42 [H5.1] --partial also waives 452: an undefined use goes through" \
    'if t == 0 {' \
    'if t == 0 && fp_partial == 0 {'
mutate "$F_FPARSE" "48 [H5.1] 452 prints the code of 451" \
    'fp_die(E_FONT_UNDEF, ' \
    'fp_die(E_FONT_DUP, '
CE_NEEDLE='^  999 E_FONT_GHOST is marked live and no `static uint64 E_FONT_GHOST = 999`'
mutate "$F_ERRDOC" "49 [CHECK-ERRORS,H5.0] a live (host) fontgen row no source declares" \
    'or `--poison` (exit 2) | `tools/fontgen.kr` | live (host) |' \
    'or `--poison` (exit 2) | `tools/fontgen.kr` | live (host) |
| 999 | `E_FONT_GHOST` | a row with no constant | `tools/fontgen.kr` | live (host) |'
mutate "$F_FPARSE" "P1 [RF1] CR is not whitespace, so a CRLF source does not parse" \
    'if c == 32 || c == 9 || c == 13 { return 1 }' \
    'if c == 32 || c == 9 { return 1 }'
mutate "$F_FONTGEN" "P32 [H5.1] the usage path prints usage: and exits 2 without the E461 line" \
    '    fg_fail_line(E_FONT_USAGE, "E_FONT_USAGE", detail, "-", 0)' \
    '    fg_say("usage: fontgen <src> <outdir>\n")'
# Extra mutants (X*, not in the plan's list): each of H5.1's conditions
# -- exit status, location, name, code -- needs a mutant of its own.
mutate "$F_FPARSE" "X1 [H5.1] a refusal exits 0 instead of 1" \
    'fg_fail(code, name, fg_mbuf, fg_file, line, 1)' \
    'fg_fail(code, name, fg_mbuf, fg_file, line, 0)'
mutate "$F_FONTGEN" "X2 [H5.1] the usage refusal exits 1 instead of 2" \
    '    fg_usage_text()
    exit(2)' \
    '    fg_usage_text()
    exit(1)'
mutate "$F_FONTGEN" "X3 [H5.1] the line number is printed one too high (the :0 of 443, 458 and -:0 of 461)" \
    'fg_say_dec(line)' \
    'fg_say_dec(line + 1)'
mutate "$F_FPARSE" "X4 [H5.1] 450's line carries a different name" \
    'fp_die(E_FONT_PEN, "E_FONT_PEN", line)' \
    'fp_die(E_FONT_PEN, "E_FONT_PIN", line)'
mutate "$F_FONTGEN" "X5 [H5.0,H5.1] a constant disagrees with its registry row" \
    'static uint64 E_FONT_DUP = 451' \
    'static uint64 E_FONT_DUP = 4510'
mutate "$F_CRLF" "X6 [RF1] the fixture's alias names a glyph that is not there, so validation must fail" \
    'glyph U+0391 = U+0041' \
    'glyph U+0391 = U+0099'

# X7 IS NOT A SUBSTITUTION (the P31 shape): RF1 also asserts that its fixture IS a
# CRLF file with no final newline, because a fixture an editor, git or a tool has
# normalised to LF would validate green and prove nothing. So the fixture is
# REWRITTEN twice -- (a) CRLF to LF, (b) CRLF kept, a final newline added -- and RF1
# must be red both times. check_mutants.py parses only `mutate` calls, so it does
# not see this step.
x7 () {
    local f="$F_CRLF" ok=1 v key
    # registered with the exit-trap's restore, like every file `mutate` touches
    key="$BAKS/$(printf '%s' "$f" | md5sum | cut -c1-16)"
    if [ ! -e "$key.orig" ]; then cp "$f" "$key.orig"; printf '%s' "$f" > "$key.path"; fi
    cp "$f" "$WORK/crlf.orig"
    for v in a b; do
        python3 - "$f" "$WORK/crlf.orig" "$v" <<'PYEOF'
import sys
d = open(sys.argv[2], "rb").read()
if sys.argv[3] == "a":
    d = d.replace(b"\r\n", b"\n")
else:
    d = d + b"\r\n"
open(sys.argv[1], "wb").write(d)
PYEOF
        if cmp -s "$f" "$WORK/crlf.orig"; then echo "            variant $v changed nothing"; ok=0; fi
        run_uihost
        row_red RF1 || { echo "            variant $v: RF1 stayed green"; ok=0; }
    done
    cp "$WORK/crlf.orig" "$f"
    if [ "$ok" = 1 ]; then echo "  killed:   X7 [RF1] the CRLF fixture rewritten to LF / given a final newline"; killed=$((killed+1))
    else echo "  SURVIVED: X7 [RF1] the CRLF fixture rewritten to LF / given a final newline"; survived=$((survived+1)); fi
}
x7

echo "=== F1a fix round 1: every trigger of every code, and every property H5.1 asserts ==="
# Each R mutant disables ONE arm of a refusal (the whole condition, or one clause
# of an ||) or one property (line, exit status, stdout, escaping). The variant
# fixture var_<code>_<tag> that exercises the arm is what must go red. They are
# generated from a table, one per arm of SPEC 6.2's condition column, and a mutant
# that breaks the BUILD is not a kill: judge() refuses it (see there).
mutate "$F_FPARSE" "R1 [H5.1] 445 an unknown path command is not refused" \
    '        if fp_tl(i) != 1 || want == 0xFF {' \
    '        if (0 == 1) && (fp_tl(i) != 1 || want == 0xFF) {'
mutate "$F_FPARSE" "R2 [H5.1] 445 an unknown keyword is accepted and the line ignored" \
    '    if fp_teq(0, "use") != 0 { fp_use_line()  return }' \
    '    if fp_teq(0, "use") != 0 { fp_use_line()  return }
    if 1 == 1 { return }'
mutate "$F_FPARSE" "R3 [H5.1] 446 const with the wrong operand count is not refused" \
    '    if n != 3 {' \
    '    if (0 == 1) && (n != 3) {'
mutate "$F_FPARSE" "R4 [H5.1] 446 a malformed const name is not refused" \
    '        fg_m_str("const takes a name and an integer")
        fp_e446(fp_line)
    }
    if fp_name_ok(fp_tp(1), fp_tl(1)) == 0 {
        fg_m_reset()' \
    '        fg_m_str("const takes a name and an integer")
        fp_e446(fp_line)
    }
    if (0 == 1) && (fp_name_ok(fp_tp(1), fp_tl(1)) == 0) {
        fg_m_reset()'
mutate "$F_FPARSE" "R5 [H5.1] 446 a malformed part name is not refused" \
    '        fg_m_str("part takes a name")
        fp_e446(fp_line)
    }
    if fp_name_ok(fp_tp(1), fp_tl(1)) == 0 {
        fg_m_reset()' \
    '        fg_m_str("part takes a name")
        fp_e446(fp_line)
    }
    if (0 == 1) && (fp_name_ok(fp_tp(1), fp_tl(1)) == 0) {
        fg_m_reset()'
mutate "$F_FPARSE" "R6 [H5.1] 446 pen with the wrong operand count is not refused" \
    '    if fp_tn() != 4 {' \
    '    if (0 == 1) && (fp_tn() != 4) {'
mutate "$F_FPARSE" "R7 [H5.1] 446 dot with the wrong operand count is not refused" \
    '    if fp_tn() != 3 {' \
    '    if (0 == 1) && (fp_tn() != 3) {'
mutate "$F_FPARSE" "R8 [H5.1] 446 a path command with the wrong operand count is not refused" \
    '        if got != want {' \
    '        if (0 == 1) && (got != want) {'
mutate "$F_FPARSE" "R9 [H5.1] 446 use options out of order or extra is not refused" \
    '    if pos != n {' \
    '    if (0 == 1) && (pos != n) {'
mutate "$F_FPARSE" "R10 [H5.1] 446 end with operands is not refused" \
    '    if fp_tn() != 1 {' \
    '    if (0 == 1) && (fp_tn() != 1) {'
mutate "$F_FPARSE" "R11 [H5.1] 446 metrics with the wrong pair count is not refused" \
    '    if fp_tn() != 13 {' \
    '    if (0 == 1) && (fp_tn() != 13) {'
mutate "$F_FPARSE" "R12 [H5.1] 446 a font line with no quoted name is not refused" \
    '    if q1 >= fp_le || q2 <= q1 + 1 {' \
    '    if (0 == 1) && (q1 >= fp_le || q2 <= q1 + 1) {'
mutate "$F_FPARSE" "R13 [H5.1] 446 em with the wrong operand count is not refused" \
    '    if fp_tn() != 2 {' \
    '    if (0 == 1) && (fp_tn() != 2) {'
mutate "$F_FPARSE" "R14 [H5.1] 446 part with no name is not refused" \
    '    fp_seen_rec = 1
    uint64 n = fp_tn()
    if n < 2 {
        fg_m_reset()
        fg_m_str("part takes a name")' \
    '    fp_seen_rec = 1
    uint64 n = fp_tn()
    if (0 == 1) && (n < 2) {
        fg_m_reset()
        fg_m_str("part takes a name")'
mutate "$F_FPARSE" "R15 [H5.1] 446 glyph with no codepoint is not refused" \
    '    fp_seen_rec = 1
    uint64 n = fp_tn()
    if n < 2 {
        fg_m_reset()
        fg_m_str("glyph takes a codepoint")' \
    '    fp_seen_rec = 1
    uint64 n = fp_tn()
    if (0 == 1) && (n < 2) {
        fg_m_reset()
        fg_m_str("glyph takes a codepoint")'
mutate "$F_FPARSE" "R16 [H5.1] 446 adv with the wrong operand count is not refused" \
    '    if fp_teq(2, "adv") != 0 {
        if n != 4 {' \
    '    if fp_teq(2, "adv") != 0 {
        if (0 == 1) && (n != 4) {'
mutate "$F_FPARSE" "R17 [H5.1] 446 = with the wrong operand count is not refused" \
    '    if fp_teq(2, "=") != 0 {
        if n != 4 {' \
    '    if fp_teq(2, "=") != 0 {
        if (0 == 1) && (n != 4) {'
mutate "$F_FPARSE" "R18 [H5.1] 446 a malformed use or = target name is not refused" \
    '    if fp_name_ok(fp_tp(i), fp_tl(i)) == 0 {' \
    '    if (0 == 1) && (fp_name_ok(fp_tp(i), fp_tl(i)) == 0) {'
mutate "$F_FPARSE" "R19 [H5.1] 446 use with no target is not refused" \
    '    fp_open_check("use")
    uint64 n = fp_tn()
    if n < 2 {
        fg_m_reset()' \
    '    fp_open_check("use")
    uint64 n = fp_tn()
    if (0 == 1) && (n < 2) {
        fg_m_reset()'
mutate "$F_FPARSE" "R20 [H5.1] 446 dx with no value is not refused" \
    '    if pos < n && fp_teq(pos, "dx") != 0 {
        if pos + 1 >= n {' \
    '    if pos < n && fp_teq(pos, "dx") != 0 {
        if (0 == 1) && (pos + 1 >= n) {'
mutate "$F_FPARSE" "R21 [H5.1] 446 dy with no value is not refused" \
    '    if pos < n && fp_teq(pos, "dy") != 0 {
        if pos + 1 >= n {' \
    '    if pos < n && fp_teq(pos, "dy") != 0 {
        if (0 == 1) && (pos + 1 >= n) {'
mutate "$F_FPARSE" "R22 [H5.1] 446 a glyph followed by neither adv nor = is accepted" \
    '        fv_push(fp_glyphs, al)
        return
    }' \
    '        fv_push(fp_glyphs, al)
        return
    }
    if 1 == 1 { return }'
mutate "$F_FPARSE" "R23 [H5.1] 446 a font name of length 0 is accepted" \
    'nl < 1 ||' \
    '0 == 1 ||'
mutate "$F_FPARSE" "R24 [H5.1] 446 a font name of 64 bytes is accepted" \
    'nl > 63 ||' \
    '0 == 1 ||'
mutate "$F_FPARSE" "R25 [H5.1] 446 a font name with a quote inside is accepted" \
    'inner_quote != 0 ||' \
    '0 == 1 ||'
mutate "$F_FPARSE" "R26 [H5.1] 446 a font line with trailing text is accepted" \
    '|| trail != 0' \
    '|| 0 == 1'
mutate "$F_FPARSE" "R27 [H5.1] 447 a number past 4000 is accepted" \
    'if v > 4000 { return 2 }' \
    'if v > 4000000 { return 2 }'
mutate "$F_FPARSE" "R28 [H5.1] 447 a non-digit in a number is accepted" \
    '        if ch < 48 || ch > 57 { return 1 }' \
    '        if (0 == 1) && (ch < 48 || ch > 57) { return 1 }'
mutate "$F_FPARSE" "R29 [H5.1] 447 a lone minus is a number" \
    '    if k >= l { return 1 }' \
    '    if (0 == 1) && (k >= l) { return 1 }'
mutate "$F_FPARSE" "R30 [H5.1] 447 an undefined @const is accepted as 0" \
    '        if cr == 0 { return 3 }' \
    '        if (0 == 1) && (cr == 0) { return 3 }'
mutate "$F_FPARSE" "R31 [H5.1] 447 a malformed @name is looked up anyway" \
    '        if fp_name_ok(p + 1, l - 1) == 0 { return 1 }' \
    '        if (0 == 1) && (fp_name_ok(p + 1, l - 1) == 0) { return 1 }'
mutate "$F_FPARSE" "R32 [H5.1] 447 a codepoint under 4 digits is accepted" \
    'l < 6 ||' \
    '0 == 1 ||'
mutate "$F_FPARSE" "R33 [H5.1] 447 a codepoint over 6 digits is accepted" \
    '|| l > 8' \
    '|| 0 == 1'
mutate "$F_FPARSE" "R34 [H5.1] 447 a non-hex digit in a codepoint is accepted" \
    '        if h == 0xFF { return 1 }' \
    '        if (0 == 1) && (h == 0xFF) { return 1 }'
mutate "$F_FPARSE" "R35 [H5.1] 447 a const value that is an @name gets the number error" \
    '    if load8(fp_tp(2)) == 64 {' \
    '    if (0 == 1) && (load8(fp_tp(2)) == 64) {'
mutate "$F_FPARSE" "R36 [H5.1] 448 a header line after the first record is accepted" \
    '    if fp_seen_rec != 0 {' \
    '    if (0 == 1) && (fp_seen_rec != 0) {'
mutate "$F_FPARSE" "R37 [H5.1] 448 a repeated header line is accepted" \
    '    if seen != 0 {' \
    '    if (0 == 1) && (seen != 0) {'
mutate "$F_FPARSE" "R38 [H5.1] 448 a missing font line is accepted" \
    '    if fp_hl_font == 0 {' \
    '    if (0 == 1) && (fp_hl_font == 0) {'
mutate "$F_FPARSE" "R39 [H5.1] 448 a missing em line is accepted" \
    '    if fp_hl_em == 0 {' \
    '    if (0 == 1) && (fp_hl_em == 0) {'
mutate "$F_FPARSE" "R40 [H5.1] 448 a missing metrics line is accepted" \
    '    if fp_hl_met == 0 {' \
    '    if (0 == 1) && (fp_hl_met == 0) {'
mutate "$F_FPARSE" "R41 [H5.1] 448 a missing pen line is accepted" \
    '    if fp_hl_pen == 0 {' \
    '    if (0 == 1) && (fp_hl_pen == 0) {'
mutate "$F_FPARSE" "R42 [H5.1] 449 em under 256 is accepted" \
    'signed_lt(fp_em, 256)' \
    'signed_lt(fp_em, 0)'
mutate "$F_FPARSE" "R43 [H5.1] 449 em over 2000 is accepted" \
    'signed_gt(fp_em, 2000)' \
    'signed_gt(fp_em, 20000)'
mutate "$F_FPARSE" "R44 [H5.1] 449 a metrics keyword out of order is accepted" \
    '        if fp_teq(1 + k * 2, fp_metric_name(k)) == 0 {' \
    '        if (0 == 1) && (fp_teq(1 + k * 2, fp_metric_name(k)) == 0) {'
mutate "$F_FPARSE" "R45 [H5.1] 449 the metrics comparison 0 (of 6) is not made" \
    '    if signed_ge(a0, a1) { ok = 0 }' \
    '    if (0 == 1) && (signed_ge(a0, a1)) { ok = 0 }'
mutate "$F_FPARSE" "R46 [H5.1] 449 the metrics comparison 1 (of 6) is not made" \
    '    if signed_ge(a1, a2) { ok = 0 }' \
    '    if (0 == 1) && (signed_ge(a1, a2)) { ok = 0 }'
mutate "$F_FPARSE" "R47 [H5.1] 449 the metrics comparison 2 (of 6) is not made" \
    '    if signed_ge(a2, a3) { ok = 0 }' \
    '    if (0 == 1) && (signed_ge(a2, a3)) { ok = 0 }'
mutate "$F_FPARSE" "R48 [H5.1] 449 the metrics comparison 3 (of 6) is not made" \
    '    if signed_ge(a3, a4) { ok = 0 }' \
    '    if (0 == 1) && (signed_ge(a3, a4)) { ok = 0 }'
mutate "$F_FPARSE" "R49 [H5.1] 449 the metrics comparison 4 (of 6) is not made" \
    '    if signed_ge(a4, a5) { ok = 0 }' \
    '    if (0 == 1) && (signed_ge(a4, a5)) { ok = 0 }'
mutate "$F_FPARSE" "R50 [H5.1] 449 the metrics comparison 5 (of 6) is not made" \
    '    if signed_ge(a5, a6) { ok = 0 }' \
    '    if (0 == 1) && (signed_ge(a5, a6)) { ok = 0 }'
mutate "$F_FPARSE" "R51 [H5.1] 449 top minus bottom above 2 em is accepted" \
    '    if signed_gt(span, fp_em * 2) {' \
    '    if (0 == 1) && (signed_gt(span, fp_em * 2)) {'
mutate "$F_FPARSE" "R52 [H5.1] 450 a pen under em/50 is accepted" \
    'signed_lt(fp_pen * 50, fp_em)' \
    '0 == 1'
mutate "$F_FPARSE" "R53 [H5.1] 450 a pen over em/5 is accepted" \
    'signed_gt(fp_pen * 5, fp_em)' \
    '0 == 1'
mutate "$F_FPARSE" "R54 [H5.1] 450 a cap style other than round is accepted" \
    '    if fp_teq(2, "round") == 0 {' \
    '    if (0 == 1) && (fp_teq(2, "round") == 0) {'
mutate "$F_FPARSE" "R55 [H5.1] 450 a join style other than round is accepted" \
    '    if fp_teq(3, "round") == 0 {' \
    '    if (0 == 1) && (fp_teq(3, "round") == 0) {'
mutate "$F_FPARSE" "R56 [H5.1] 451 a duplicate const is accepted" \
    '    if fp_find_const(fp_tp(1), fp_tl(1)) != 0 {' \
    '    if (0 == 1) && (fp_find_const(fp_tp(1), fp_tl(1)) != 0) {'
mutate "$F_FPARSE" "R57 [H5.1] 451 a duplicate part is accepted" \
    '    if fp_find_part(fp_tp(1), fp_tl(1)) != 0 {' \
    '    if (0 == 1) && (fp_find_part(fp_tp(1), fp_tl(1)) != 0) {'
mutate "$F_FPARSE" "R58 [H5.1] 451 a duplicate codepoint is accepted" \
    '    if fp_find_glyph(cp) != 0 {' \
    '    if (0 == 1) && (fp_find_glyph(cp) != 0) {'
mutate "$F_FPARSE" "R59 [H5.1] 452 an alias of nothing is accepted" \
    '        if tgt == 0 {' \
    '        if (0 == 1) && (tgt == 0) {'
mutate "$F_FPARSE" "R60 [H5.1] 452 an alias of an alias is accepted" \
    '        if load64(tgt + R_KIND) == 3 {' \
    '        if (0 == 1) && (load64(tgt + R_KIND) == 3) {'
mutate "$F_FPARSE" "R61 [H5.1] 452 an alias of a part names the part" \
    '        if fp_find_part(load64(al + R_TNP), load64(al + R_TNL)) != 0 {' \
    '        if (0 == 1) && (fp_find_part(load64(al + R_TNP), load64(al + R_TNL)) != 0) {'
mutate "$F_FPARSE" "R62 [H5.1] 452 a use of nothing is accepted" \
    '    if t == 0 {' \
    '    if (0 == 1) && (t == 0) {'
mutate "$F_FPARSE" "R63 [H5.1] 453 a component cycle is accepted" \
    '    uint64 st = load64(rec + R_STATE)
    if st == 1 {' \
    '    uint64 st = load64(rec + R_STATE)
    if (0 == 1) && (st == 1) {'
mutate "$F_FPARSE" "R64 [H5.1] 453 nesting deeper than 4 is accepted" \
    '            if h > 4 {' \
    '            if (0 == 1) && (h > 4) {'
mutate "$F_FPARSE" "R65 [H5.1] 454 a stroke starting with a non-command is accepted" \
    '    if n >= 2 && fp_is_alpha(load8(fp_tp(1))) == 0 {' \
    '    if (0 == 1) && (n >= 2 && fp_is_alpha(load8(fp_tp(1))) == 0) {'
mutate "$F_FPARSE" "R66 [H5.1] 454 a stroke not starting with M is accepted" \
    '        if ncmd == 0 && c != 77 {' \
    '        if (0 == 1) && (ncmd == 0 && c != 77) {'
mutate "$F_FPARSE" "R67 [H5.1] 454 a second M is accepted" \
    '        if ncmd > 0 && c == 77 {' \
    '        if (0 == 1) && (ncmd > 0 && c == 77) {'
mutate "$F_FPARSE" "R68 [H5.1] 454 a Z that is not last is accepted" \
    '        if seen_z != 0 {' \
    '        if (0 == 1) && (seen_z != 0) {'
mutate "$F_FPARSE" "R69 [H5.1] 454 an empty stroke is accepted" \
    '    if ncmd == 0 {' \
    '    if (0 == 1) && (ncmd == 0) {'
mutate "$F_FPARSE" "R70 [H5.1] 454 an M with no segment is accepted" \
    '    if nseg == 0 {' \
    '    if (0 == 1) && (nseg == 0) {'
mutate "$F_FPARSE" "R71 [H5.1] 454 Z counts as a segment again" \
    'if ncmd > 0 && c != 90 { nseg = nseg + 1 }' \
    'if ncmd > 0 { nseg = nseg + 1 }'
mutate "$F_FPARSE" "R72 [H5.1] 455 a body line outside a record is accepted" \
    'fn fp_open_check(uint64 what) {
    if fp_cur == 0 {' \
    'fn fp_open_check(uint64 what) {
    if (0 == 1) && (fp_cur == 0) {'
mutate "$F_FPARSE" "R73 [H5.1] 455 a part inside a record is accepted" \
    'fn fp_part_line() {
    if fp_cur != 0 {' \
    'fn fp_part_line() {
    if (0 == 1) && (fp_cur != 0) {'
mutate "$F_FPARSE" "R74 [H5.1] 455 a glyph inside a record is accepted" \
    'fn fp_glyph_line() {
    if fp_cur != 0 {' \
    'fn fp_glyph_line() {
    if (0 == 1) && (fp_cur != 0) {'
mutate "$F_FPARSE" "R75 [H5.1] 455 an end with no record is accepted" \
    'fn fp_end_line() {
    if fp_cur == 0 {' \
    'fn fp_end_line() {
    if (0 == 1) && (fp_cur == 0) {'
mutate "$F_FPARSE" "R76 [H5.1] 455 a const inside a record is accepted" \
    '        if fp_cur != 0 {' \
    '        if (0 == 1) && (fp_cur != 0) {'
mutate "$F_FPARSE" "R77 [H5.1] 455 a record left open at the end of the file is accepted" \
    '    fp_pass(2)
    if fp_cur != 0 {' \
    '    fp_pass(2)
    if (0 == 1) && (fp_cur != 0) {'
mutate "$F_FPARSE" "R78 [H5.1] 456 a part with adv is accepted" \
    '        if fp_teq(2, "adv") != 0 {' \
    '        if (0 == 1) && (fp_teq(2, "adv") != 0) {'
mutate "$F_FPARSE" "R79 [H5.1] 456 a glyph with no adv is accepted" \
    '    if n == 2 {' \
    '    if (0 == 1) && (n == 2) {'
mutate "$F_FPARSE" "R80 [H5.1] 456 adv of 0 or less is accepted" \
    'signed_le(adv, 0)' \
    '0 == 1'
mutate "$F_FPARSE" "R81 [H5.1] 456 adv above 2 em is accepted" \
    'signed_gt(adv, fp_em * 2)' \
    '0 == 1'
mutate "$F_FPARSE" "R82 [H5.1] 457 the left edge of the ink box is not checked" \
    '    if signed_lt(x + x, pen) { bad = 1 }' \
    '    if (0 == 1) && (signed_lt(x + x, pen)) { bad = 1 }'
mutate "$F_FPARSE" "R83 [H5.1] 457 the right edge of the ink box is not checked" \
    '    if signed_gt(x + x + pen, fp_cg_adv * 2) { bad = 1 }' \
    '    if (0 == 1) && (signed_gt(x + x + pen, fp_cg_adv * 2)) { bad = 1 }'
mutate "$F_FPARSE" "R84 [H5.1] 457 the bottom edge of the ink box is not checked" \
    '    if signed_lt(y + y, (fp_mv(0) * 2) + pen) { bad = 1 }' \
    '    if (0 == 1) && (signed_lt(y + y, (fp_mv(0) * 2) + pen)) { bad = 1 }'
mutate "$F_FPARSE" "R85 [H5.1] 457 the top edge of the ink box is not checked" \
    '    if signed_gt(y + y + pen, fp_mv(5) * 2) { bad = 1 }' \
    '    if (0 == 1) && (signed_gt(y + y + pen, fp_mv(5) * 2)) { bad = 1 }'
mutate "$F_FPARSE" "R86 [H5.1] 457 a component offset is dropped from the ink check" \
    '            fp_ink_walk(load64(it + I_G), dx + load64(it + I_E), dy + load64(it + I_F), line)
        }
        i = i + 1
    }
}

// The fixed coverage' \
    '            fp_ink_walk(load64(it + I_G), dx, dy, line)
        }
        i = i + 1
    }
}

// The fixed coverage'
mutate "$F_FPARSE" "R87 [H5.1] 458 coverage is never checked" \
    '    if fp_partial == 0 {' \
    '    if (0 == 1) && (fp_partial == 0) {'
mutate "$F_FPARSE" "R88 [H5.1] 459 a glyph outside the coverage list is accepted" \
    '        if fp_in_coverage(load64(g5 + R_CP)) == 0 {' \
    '        if (0 == 1) && (fp_in_coverage(load64(g5 + R_CP)) == 0) {'
mutate "$F_FPARSE" "R89 [H5.1] 443 a source that cannot be read is trusted for its size" \
    '    if fg_is_err(pr) != 0 {' \
    '    if (0 == 1) && (fg_is_err(pr) != 0) {'
mutate "$F_FONTGEN" "R90 [H5.1] 461 --check twice is accepted" \
    '            if check != 0 { fg_usage_fail("--check given twice") }' \
    '            if (0 == 1) && (check != 0) { fg_usage_fail("--check given twice") }'
mutate "$F_FONTGEN" "R91 [H5.1] 461 --refs twice is accepted" \
    '            if refs != 0 { fg_usage_fail("--refs given twice") }' \
    '            if (0 == 1) && (refs != 0) { fg_usage_fail("--refs given twice") }'
mutate "$F_FONTGEN" "R92 [H5.1] 461 --partial twice is accepted" \
    '            if partial != 0 { fg_usage_fail("--partial given twice") }' \
    '            if (0 == 1) && (partial != 0) { fg_usage_fail("--partial given twice") }'
mutate "$F_FONTGEN" "R93 [H5.1] 461 --poison twice is accepted" \
    '            if poison != 0 { fg_usage_fail("--poison given twice") }' \
    '            if (0 == 1) && (poison != 0) { fg_usage_fail("--poison given twice") }'
mutate "$F_FONTGEN" "R94 [H5.1] 461 --check with --refs is accepted" \
    '    if check != 0 && refs != 0 { fg_usage_fail("--check and --refs are exclusive") }' \
    '    if (0 == 1) && (check != 0 && refs != 0) { fg_usage_fail("--check and --refs are exclusive") }'
mutate "$F_FONTGEN" "R95 [H5.1] 461 --refs with --partial is accepted" \
    '    if refs != 0 && partial != 0 { fg_usage_fail("--refs does not take --partial") }' \
    '    if (0 == 1) && (refs != 0 && partial != 0) { fg_usage_fail("--refs does not take --partial") }'
mutate "$F_FONTGEN" "R96 [H5.1] 461 --refs with --poison is accepted" \
    '    if refs != 0 && poison != 0 { fg_usage_fail("--refs does not take --poison") }' \
    '    if (0 == 1) && (refs != 0 && poison != 0) { fg_usage_fail("--refs does not take --poison") }'
mutate "$F_FONTGEN" "R97 [H5.1] 461 --check with no source is accepted" \
    '        if npos == 0 { fg_usage_fail("no source file given") }' \
    '        if (0 == 1) && (npos == 0) { fg_usage_fail("no source file given") }'
mutate "$F_FONTGEN" "R98 [H5.1] 461 --check with an outdir is accepted" \
    '        if npos > 1 { fg_usage_fail("--check and --refs take no outdir") }' \
    '        if (0 == 1) && (npos > 1) { fg_usage_fail("--check and --refs take no outdir") }'
mutate "$F_FONTGEN" "R99 [H5.1] 461 a generate run with the wrong path count is accepted" \
    '        if npos != 2 { fg_usage_fail("expected <src> <outdir>") }' \
    '        if (0 == 1) && (npos != 2) { fg_usage_fail("expected <src> <outdir>") }'
mutate "$F_FONTGEN" "R100 [H5.1] 461 an unknown flag is taken for a path" \
    'load8(s) == 45 && load8(s + 1) == 45' \
    '0 == 1'
mutate "$F_FPARSE" "R101 [H5.1] BOM a leading byte-order mark is not skipped" \
    '    if fp_n >= 3 && load8(fp_src) == 0xEF && load8(fp_src + 1) == 0xBB && load8(fp_src + 2) == 0xBF { p = 3 }' \
    '    if (0 == 1) && (fp_n >= 3 && load8(fp_src) == 0xEF && load8(fp_src + 1) == 0xBB && load8(fp_src + 2) == 0xBF) { p = 3 }'
mutate "$F_FONTGEN" "R102 [H5.1] echo a bad token is echoed unbounded" \
    'if lim > 40 { lim = 40 }' \
    'if lim > 40 { lim = n }'
mutate "$F_FONTGEN" "R103 [H5.1] echo control bytes are echoed raw" \
    '        if c >= 0x20 && c <= 0x7E {' \
    '        if (0 == 1) && (c >= 0x20 && c <= 0x7E) {'
mutate "$F_FONTGEN" "R104 [H5.1] echo a cut token gets no ..." \
    '    if n > 40 { fg_m_str("...") }' \
    '    if (0 == 1) && (n > 40) { fg_m_str("...") }'
mutate "$F_FONTGEN" "R105 [H5.1] refusal a second stderr line follows the refusal" \
    '    fg_say(")\n")
}' \
    '    fg_say(")\n")
    fg_say("extra\n")
}'
mutate "$F_FONTGEN" "R106 [H5.1] refusal an ok on stdout precedes the exit" \
    '    fg_fail_line(code, name, detail, file, line)
    exit(status)' \
    '    fg_fail_line(code, name, detail, file, line)
    println("ok")
    exit(status)'
mutate "$F_FPARSE" "R107 [H5.1] line 445 cites the line after the offending one" \
    'fn fp_e445(uint64 line) { fp_die(E_FONT_DIRECTIVE, "E_FONT_DIRECTIVE", line) }' \
    'fn fp_e445(uint64 line) { fp_die(E_FONT_DIRECTIVE, "E_FONT_DIRECTIVE", line + 1) }'
mutate "$F_FPARSE" "R108 [RF1] refs depend on the line endings of the source" \
    '        fg_m_str("\n")
        fg_write_all(1, fg_mbuf, fg_mlen)' \
    '        if load8(fp_src + 16) == 13 { fg_m_str(" ") }
        fg_m_str("\n")
        fg_write_all(1, fg_mbuf, fg_mlen)'
echo "=== F1a fix round 2: the accepting side of every bound, and the allocation failure ==="
mutate "$F_FPARSE" "S1 [H5.1] adv = 2 em is refused" \
    'signed_gt(adv, fp_em * 2)' \
    'signed_ge(adv, fp_em * 2)'
mutate "$F_FPARSE" "S2 [H5.1] +-4000 is refused (limit 3999)" \
    'if v > 4000 { return 2 }' \
    'if v > 3999 { return 2 }'
mutate "$F_FPARSE" "S3 [H5.1] a 31-byte name is refused (limit 30)" \
    'if l == 0 || l > 31 { return 0 }' \
    'if l == 0 || l > 30 { return 0 }'
mutate "$F_FPARSE" "S4 [H5.1] a 63-byte font name is refused (limit 62)" \
    'nl > 63 ||' \
    'nl > 62 ||'
mutate "$F_FPARSE" "S5 [H5.1] a 6-digit U+ is refused (limit 5)" \
    'l < 6 || l > 8' \
    'l < 6 || l > 7'
mutate "$F_FPARSE" "S6 [H5.1] em = 2000 is refused" \
    'signed_gt(fp_em, 2000)' \
    'signed_ge(fp_em, 2000)'
mutate "$F_FPARSE" "S7 [H5.1] pen = em/50 is refused" \
    'signed_lt(fp_pen * 50, fp_em)' \
    'signed_le(fp_pen * 50, fp_em)'
mutate "$F_FPARSE" "S8 [H5.1] em = 256 is refused" \
    'signed_lt(fp_em, 256)' \
    'signed_le(fp_em, 256)'
mutate "$F_FPARSE" "S9 [H5.1] top - bottom = 2 em is refused" \
    'signed_gt(span, fp_em * 2)' \
    'signed_ge(span, fp_em * 2)'
mutate "$F_FPARSE" "S10 [H5.1] pen = em/5 is refused" \
    'signed_gt(fp_pen * 5, fp_em)' \
    'signed_ge(fp_pen * 5, fp_em)'
mutate "$F_FPARSE" "S11 [H5.1] use nesting of exactly 4 is refused" \
    'if h > 4 {' \
    'if h > 3 {'
mutate "$F_FPARSE" "S12 [H5.1] an ink point exactly on the left edge is refused" \
    'signed_lt(x + x, pen)' \
    'signed_le(x + x, pen)'
mutate "$F_FPARSE" "S13 [H5.1] an ink point exactly on the right edge is refused" \
    'signed_gt(x + x + pen, fp_cg_adv * 2)' \
    'signed_ge(x + x + pen, fp_cg_adv * 2)'
mutate "$F_FPARSE" "S14 [H5.1] an ink point exactly on the bottom edge is refused" \
    'signed_lt(y + y, (fp_mv(0) * 2) + pen)' \
    'signed_le(y + y, (fp_mv(0) * 2) + pen)'
mutate "$F_FPARSE" "S15 [H5.1] an ink point exactly on the top edge is refused" \
    'signed_gt(y + y + pen, fp_mv(5) * 2)' \
    'signed_ge(y + y + pen, fp_mv(5) * 2)'
mutate "$F_FPARSE" "S16 [H5.1] the left ink edge is 3 sub-units looser than the pen radius" \
    'signed_lt(x + x, pen)' \
    'signed_lt(x + x + 3, pen)'
mutate "$F_FPARSE" "S17 [H5.1] adv = 1 is refused (the lower edge of adv)" \
    'signed_le(adv, 0)' \
    'signed_le(adv, 1)'
mutate "$F_FONTGEN" "N1 [H5.1] a failed allocation is written through (the 473 check removed)" \
    '    if p == 0 {
        fg_fail(E_TOOL_NO_MEMORY' \
    '    if p == 1 {
        fg_fail(E_TOOL_NO_MEMORY'

F_VMZ="$DIR/tests/fontsrc/var_454_mz.strokes"
mutate "$F_VMZ" "V1 [H5.1] a variant fixture names the wrong line" \
    '# E454 line 7' \
    '# E454 line 9'
mutate "$F_VMZ" "V2 [H5.1] a variant fixture names a different code than its file name" \
    '# E454 line 7' \
    '# E455 line 7'
# V3 IS NOT A SUBSTITUTION (the X7 shape): the variant count is pinned, so a
# variant fixture that goes missing must turn the count row red. The file is moved
# away, the row judged, the file put back; it is registered with the exit-trap's
# restore first, like every file `mutate` touches.
v3 () {
    local f="$F_VMZ" key ok=1
    key="$BAKS/$(printf '%s' "$f" | md5sum | cut -c1-16)"
    if [ ! -e "$key.orig" ]; then cp "$f" "$key.orig"; printf '%s' "$f" > "$key.path"; fi
    mv "$f" "$WORK/var_454_mz.moved"
    run_uihost
    row_red H5.1 || { echo "            H5.1 stayed green with a variant fixture missing"; ok=0; }
    grep -qF '  FAIL: H5.1 only 81 variant fixtures ran' "$WORK/uihost.txt" || { echo "            the count row did not say 81"; ok=0; }
    mv "$WORK/var_454_mz.moved" "$f"
    if [ "$ok" = 1 ]; then echo "  killed:   V3 [H5.1] a variant fixture removed"; killed=$((killed+1))
    else echo "  SURVIVED: V3 [H5.1] a variant fixture removed"; survived=$((survived+1)); fi
}
v3

echo "=== F1b: the rasteriser, the ARF1 writer, --poison, the seed and font_check ==="
F_RASTER="$DIR/tools/fontgen_raster.kr"
F_EMIT="$DIR/tools/fontgen_emit.kr"
F_FCHECK="$DIR/tools/font_check.kr"
F_SEED="$DIR/tools/fonts/apexsans.strokes"
# The plan's six: 22, 36, 37, 38, 41 and P3.
mutate "$F_RASTER" "22 [H4] the coverage quantiser rounds differently (+ 8 becomes + 7)" \
    'uint64 lv = (cov * 3 + 8) / 16' \
    'uint64 lv = (cov * 3 + 7) / 16'
mutate "$F_RASTER" "36 [H5.4] the stem x-snap is skipped" \
    '    if fr_vec_has(fr_xs, x) != 0 { return fr_snap(v) }' \
    '    if fr_vec_has(fr_xs, x) != 0 { return v }'
mutate "$F_RASTER" "37 [H5.4] the metric and bar y-snap is skipped" \
    '        fv_push(fr_ys, fr_snap(fr_sc(fv_get(fr_ya, i)) + FR_MARGIN))' \
    '        fv_push(fr_ys, fr_sc(fv_get(fr_ya, i)) + FR_MARGIN)'
mutate "$F_RASTER" "38 [H5.4] the 1.25 px pen minimum is ignored" \
    '    if ps < 320 { ps = 320 }' \
    '    if ps < 0 { ps = 320 }'
mutate "$F_RASTER" "41 [H5.2,H5.4] the pen floor compare is reversed (< 320 becomes > 320)" \
    '    if ps < 320 { ps = 320 }' \
    '    if ps > 320 { ps = 320 }'
mutate "$F_EMIT" "P3 [H1.2] the writer skips the last source glyph in codepoint order" \
    '    uint64 n = fp_count(font)
    uint64 count = n + 1' \
    '    uint64 n = fp_count(font) - 1
    uint64 count = n + 1'
# Extra mutants (X*, not in the plan's list): every other assertion F1b adds.
# -- the output stage (444, 460)
mutate "$F_EMIT" "X11 [H5.1] a missing output directory is not noticed at file_open (the 444 reports a short write instead)" \
    '        if fg_is_err(fd) != 0 { fe_e444(path, "cannot create the output file") }' \
    '        if fg_is_err(fd) != 0 && fd == 1 { fe_e444(path, "cannot create the output file") }'
mutate "$F_EMIT" "X12 [H5.1] a short write is taken for success" \
    '        if got != want { fe_e444(path, "short write") }' \
    '        if got != want && want == 0 { fe_e444(path, "short write") }'
mutate "$F_EMIT" "X13 [H5.1] the 460 offset check never fires" \
    '                if run / 4 > 0xFFFF { fe_e460(cp, size, run) }' \
    '                if run / 4 > 0xFFFFFFF { fe_e460(cp, size, run) }'
mutate "$F_EMIT" "X14 [H5.1] 460 prints another code" \
    '    fg_fail(E_FONT_RECORD, "E_FONT_RECORD", fg_mbuf, fg_file, 0, 1)' \
    '    fg_fail(E_FONT_OUT_WRITE, "E_FONT_RECORD", fg_mbuf, fg_file, 0, 1)'
mutate "$F_EMIT" "X15 [H5.1] 444 cites line 1 instead of :0" \
    '    fg_fail(E_FONT_OUT_WRITE, "E_FONT_OUT_WRITE", fg_mbuf, path, 0, 1)' \
    '    fg_fail(E_FONT_OUT_WRITE, "E_FONT_OUT_WRITE", fg_mbuf, path, 1, 1)'
# -- determinism and --poison (H4)
mutate "$F_RASTER" "X16 [H4] the coverage mask is not zeroed (a fresh mmap is zero, so only --poison shows it)" \
    '    while z < gw * gh {
        store16(mask + z * 2, 0)' \
    '    while z < 0 {
        store16(mask + z * 2, 0)'
mutate "$F_EMIT" "X17 [H4] the blob is not zeroed before the pixels are OR-ed in (same: only --poison shows it)" \
    '    while z < total {
        store8(blob + z, 0)' \
    '    while z < 0 {
        store8(blob + z, 0)'
mutate "$F_SEED" "X18 [H4] the seed source is edited without regenerating the checked-in data" \
    '  stroke M 105 350 L 575 350' \
    '  stroke M 105 351 L 575 351'
mutate "$F_RASTER" "X19 [H4] the flattening bound is looser (cubic: 3 * larger <= 64 becomes <= 640)" \
    '            if m3 * 3 <= 64 { flat = 1 }' \
    '            if m3 * 3 <= 640 { flat = 1 }'
mutate "$F_RASTER" "X20 [H4] the flattening depth cap is 2, not 8" \
    '        if depth >= 8 { flat = 1 }' \
    '        if depth >= 2 { flat = 1 }'
mutate "$F_RASTER" "X21 [H4] the baseline row is one row too high" \
    '    fr_base_row = fr_mapy(0) / 256' \
    '    fr_base_row = fr_mapy(0) / 256 + 1'
mutate "$F_RASTER" "X22 [H4] the quadratic flatten bound is looser (n's arch is two Q's)" \
    '            if m2 <= 64 { flat = 1 }' \
    '            if m2 <= 640 { flat = 1 }'
mutate "$F_RASTER" "X23 [H4] the header ascent is one row too many" \
    '    store64(out, fr_mapy(top) / 256 - fr_base_row + 1)' \
    '    store64(out, fr_mapy(top) / 256 - fr_base_row + 2)'
mutate "$F_RASTER" "X24 [H4] the tofu is a third of an em wide, not a half" \
    '    uint64 x1 = pen + fr_em / 2' \
    '    uint64 x1 = pen + fr_em / 3'
mutate "$F_EMIT" "X25 [H4] pixel 0 sits in bits 1:0, not 7:6" \
    '                    uint64 sh = 6 - 2 * (c & 3)' \
    '                    uint64 sh = 2 * (c & 3)'
mutate "$F_EMIT" "X26 [H4] a bitmap is not padded to a multiple of 4" \
    '    return ((stride * h + 3) / 4) * 4' \
    '    return stride * h'
mutate "$F_EMIT" "X27 [H5.2] an alias does not share its target's bitmap offset (good_min's Eta points at 0)" \
    '        uint64 off = load64(offs + src * 8)' \
    '        uint64 off = load64(offs + i * 8)'
# -- the writer's constants and text (H5.2)
mutate "$F_EMIT" "X28 [H5.2] FDNN_FNV is taken over one byte too few" \
    '    uint64 fnv = fe_fnv(blob, len)' \
    '    uint64 fnv = fe_fnv(blob, len - 1)'
mutate "$F_EMIT" "X29 [H5.2] the source FNV in the header comment is off by one" \
    '    uint64 srcfnv = fp_src_fnv(font)' \
    '    uint64 srcfnv = fp_src_fnv(font) + 1'
mutate "$F_EMIT" "X30 [H5.2] FDNN_LEN is one too large" \
    '    fe_put_dec(len)
    fe_put_str("\nstatic uint64 FD")' \
    '    fe_put_dec(len + 1)
    fe_put_str("\nstatic uint64 FD")'
mutate "$F_EMIT" "X31 [H5.2] the header comment names the whole path, not the basename" \
    '    uint64 srcname = fe_base(srcpath)' \
    '    uint64 srcname = srcpath'
mutate "$F_FCHECK" "X32 [H5.2] the solid-pixel test looks for level 4" \
    '                if fc_lev(b, r, x, y) == 3 { found = 1 }' \
    '                if fc_lev(b, r, x, y) == 4 { found = 1 }'
# -- font_check's own assertions (H5.4 and its pinned count)
mutate "$F_FCHECK" "X33 [H5.4-count] one V glyph (n) is no longer sampled: the total changes" \
    '    nv = nv + fc_stem_glyph(0x6E, size, 1)' \
    '    nv = nv + 0'
mutate "$F_FCHECK" "X34 [H5.4] the 32 px canonical profile is wrong (3 3 1)" \
    '    if mode == 0 && size == 32 {
        a = 3
        c = 3' \
    '    if mode == 0 && size == 32 {
        a = 3
        c = 1'
mutate "$F_FCHECK" "X35 [H5.4] the 24 px canonical profile has the wrong length (3 3 1)" \
    '        fc_plen = 2
        a = 3
        b = 3' \
    '        fc_plen = 3
        a = 3
        b = 3'
mutate "$F_FCHECK" "X36 [H5.4] the thin profile is 1 3 (length 2)" \
    '    uint64 a = 1
    uint64 b = 3
    uint64 c = 1
    fc_plen = 3' \
    '    uint64 a = 1
    uint64 b = 3
    uint64 c = 1
    fc_plen = 2'
mutate "$F_FCHECK" "X37 [H5.4] the V line is sampled at the bottom row, not 1/4 up" \
    '        fc_lf = h - 1 - h / 4' \
    '        fc_lf = h - 1'
mutate "$F_FCHECK" "X39 [H5.4-neg] a longer run is accepted (the length test is < instead of !=)" \
    '            if j - i != fc_plen { good = 0 }' \
    '            if j - i < fc_plen { good = 0 }'
mutate "$F_FCHECK" "X40 [H5.4-neg] a shorter run is accepted (the length test is > instead of !=)" \
    '            if j - i != fc_plen { good = 0 }' \
    '            if j - i > fc_plen { good = 0 }'
# -- the checker rejects bad data (H5.4-neg): each of its rules has a case that needs it
mutate "$F_FCHECK" "X45 [H5.4-neg] a sampled line with no ink counts as a run (blank glyphs pass)" \
    '    if runs == 0 { fc_fi = 0xFFFFFFFFFFFFFFFF }
    return runs' \
    '    if runs == 0 { fc_fi = 0xFFFFFFFFFFFFFFFF }
    return runs + 1'
mutate "$F_FCHECK" "X46 [H5.4-neg] a missing V set is not reported" \
    '    if nv == 0 {' \
    '    if nv == 99 {'
mutate "$F_FCHECK" "X47 [H5.4-neg] a missing H set is not reported" \
    '    if nh == 0 {' \
    '    if nh == 99 {'
mutate "$F_FCHECK" "X48 [H5.4-neg] a missing glyph passes the solid-pixel check" \
    '    uint64 found = 0
    if r != 0 {' \
    '    uint64 found = 1
    if r != 0 {'
# -- F1b fix round 1: Z sides, dots, the boundary tie
mutate "$F_RASTER" "Z1 [H5.4] a Z closing line is not a stem candidate" \
    '                if mx == px && my != py { fv_push(stems, mx) }' \
    '                if mx == px && my != py && 0 == 1 { fv_push(stems, mx) }'
mutate "$F_RASTER" "Z2 [H5.4] a Z closing line is not a bar candidate" \
    '                if my == py && mx != px { fv_push(bars, my - fr_bot) }' \
    '                if my == py && mx != px && 0 == 1 { fv_push(bars, my - fr_bot) }'
mutate "$F_RASTER" "D1 [H5.4-dot,H4] a dot's point is not snapped (the x axis)" \
    '                uint64 dxs = fr_snap(fr_mapx(fv_get(s, k)))' \
    '                uint64 dxs = fr_mapx(fv_get(s, k))'
mutate "$F_RASTER" "D2 [H5.4-dot,H4] a dot's point is not snapped (the y axis)" \
    '                uint64 dys = fr_snap(fr_mapy(fv_get(s, k + 1)))' \
    '                uint64 dys = fr_mapy(fv_get(s, k + 1))'
mutate "$F_RASTER" "R1 [H5.4-tie] a tie at a pixel-boundary target snaps toward -infinity (em 768, 24 px)" \
    '    return ((v + 128) / 256) * 256' \
    '    return ((v + 127) / 256) * 256'
mutate "$F_RASTER" "D3 [H5.4-dot] a dot snaps its x to the wrong target kind (always a boundary)" \
    '                uint64 dxs = fr_snap(fr_mapx(fv_get(s, k)))' \
    '                uint64 dxs = ((fr_mapx(fv_get(s, k)) + 128) / 256) * 256'
# r2: a failing H5.4-dot row must print the failing dot line, not good_dot's passing H lines.
# Its own step (it judges the OUTPUT TEXT of the row, not only that it is red).
r2 () {
    local f="$F_RASTER" key ok=1 line
    key="$BAKS/$(printf '%s' "$f" | md5sum | cut -c1-16)"
    if [ ! -e "$key.orig" ]; then cp "$f" "$key.orig"; printf '%s' "$f" > "$key.path"; fi
    python3 - "$f" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
a = '                uint64 dxs = fr_snap(fr_mapx(fv_get(s, k)))'
assert s.count(a) == 1
p.write_text(s.replace(a, '                uint64 dxs = fr_mapx(fv_get(s, k))'))
PYEOF
    run_uihost
    cp "$key.orig" "$f"
    line="$(grep -F '  FAIL: H5.4-dot ' "$WORK/uihost.txt")"
    printf '%s' "$line" | grep -q 'H5.4: FAIL U+002E 16px dot' || { echo "            the FAIL line does not show the failing dot: [$line]"; ok=0; }
    printf '%s' "$line" | grep -q 'U+0048 16px V: 2 run' && { echo "            the FAIL line still shows a passing H line"; ok=0; }
    if [ "$ok" = 1 ]; then echo "  killed:   R2 [H5.4-dot] a failing H5.4-dot prints the failing dot line"; killed=$((killed+1))
    else echo "  SURVIVED: R2 [H5.4-dot] a failing H5.4-dot prints the failing dot line"; survived=$((survived+1)); fi
}
r2
# -- the rasteriser's circle test: the equality is load-bearing
mutate "$F_RASTER" "X41 [H5.4] the segment-body circle test is < instead of <= (the 1 3 1 equality case)" \
    '    if 4 * (cr * cr) <= p2 * len2 { return 1 }' \
    '    if 4 * (cr * cr) < p2 * len2 { return 1 }'
mutate "$F_RASTER" "X42 [H5.4] the supersample offsets are 33, 97, 161, 225" \
    '                        uint64 sx = qx * 256 + 32 + (j & 3) * 64' \
    '                        uint64 sx = qx * 256 + 33 + (j & 3) * 64'
mutate "$F_RASTER" "X43 [H5.4] the snap target parity is inverted (boundary at 16 px)" \
    '    fr_centre = rp & 1' \
    '    fr_centre = (rp + 1) & 1'
mutate "$F_RASTER" "X44 [H4] a tie at a pixel-centre target snaps toward -infinity (the baseline ties at 16 and 32 px)" \
    '    if fr_centre != 0 { return (v / 256) * 256 + 128 }' \
    '    if fr_centre != 0 { return ((v + 255) / 256) * 256 - 128 }'

# P31 IS NOT A SUBSTITUTION: it CREATES a bash tool declaring a code, so it is
# its own step and check_mutants.py (which parses mutate invocations) does not
# see it. Nine variants, each judged by BOTH registry checkers, each by its own
# message (an unrelated failure is not a kill):
#   1. E_P31_PROBE=999  a code with no row        -> "has no row" / absent-from-registry
#   2. E_P31_PROBE=452   a row under another name  -> the name mismatch
#   3. E_P31_PROBE=999 # note   a declaration the strict form cannot parse
#                              -> "0 of 1 E_ declarations parsed"
#   4-9. `readonly E_P31_PROBE=999`, an indented one, `E_P31_PROBE=0999`,
#        `local -r …`, `readonly -a …`, `typeset …`: the same, so a prefixed
#        (with or without flags), indented or zero-led declaration is named
# THE PROBE NAME IS E_P31_PROBE, NOT A FONT NAME: from Task F1a on E_FONT_DUP is a
# real constant (451), so a probe declaring it would be a legitimate redeclaration
# and both checkers would report a disagreement, not the absent row the variant is
# there to prove. Variant 2 uses 452 (E_FONT_UNDEF, a row since F1a); until F1a it
# used 397, because 452 had no row and would have printed variant 1's message.
p31 () {
    local f="$DIR/tools/x.sh" ok=1 o e
    P31_MADE=1
    p31_variant () {  # p31_variant <line> <check_errors needle (ERE)> <errreg needle (ERE)>
        printf '%s\n' "$1" > "$f"
        if o="$(python3 "$DIR/tools/check_errors.py" 2>&1)"; then
            echo "            [$1] check_errors.py stayed green"; ok=0
        elif ! printf '%s\n' "$o" | grep -qE "$2"; then
            echo "            [$1] check_errors.py red, but not with /$2/: $(printf '%s\n' "$o" | sed -n 2p)"; ok=0
        fi
        e="$(python3 "$DIR/tools/errreg_check.py" "$DIR" 2>&1 | head -1)"
        printf '%s\n' "$e" | grep -qE "$3" || { echo "            [$1] errreg_check.py did not report /$3/: '$e'"; ok=0; }
    }
    p31_variant 'E_P31_PROBE=999' 'E_P31_PROBE = 999 in tools/x\.sh has no row' 'E_P31_PROBE=999\(absent-from-registry\)'
    p31_variant 'E_P31_PROBE=452' '452 is E_[A-Z_0-9]+ in the table but E_P31_PROBE in tools/x\.sh' '452\(source-says-E_P31_PROBE-registry-says-E_[A-Z_0-9]+\)'
    p31_variant 'E_P31_PROBE=999 # note' 'tools/x\.sh: 0 of 1 E_ declarations parsed' 'tools/x\.sh\(0-of-1-E_-declarations-parsed\)'
    p31_variant 'readonly E_P31_PROBE=999' 'tools/x\.sh: 0 of 1 E_ declarations parsed' 'tools/x\.sh\(0-of-1-E_-declarations-parsed\)'
    p31_variant '    E_P31_PROBE=999' 'tools/x\.sh: 0 of 1 E_ declarations parsed' 'tools/x\.sh\(0-of-1-E_-declarations-parsed\)'
    p31_variant 'E_P31_PROBE=0999' 'tools/x\.sh: 0 of 1 E_ declarations parsed' 'tools/x\.sh\(0-of-1-E_-declarations-parsed\)'
    p31_variant 'local -r E_P31_PROBE=999' 'tools/x\.sh: 0 of 1 E_ declarations parsed' 'tools/x\.sh\(0-of-1-E_-declarations-parsed\)'
    p31_variant 'readonly -a E_P31_PROBE=999' 'tools/x\.sh: 0 of 1 E_ declarations parsed' 'tools/x\.sh\(0-of-1-E_-declarations-parsed\)'
    p31_variant 'typeset E_P31_PROBE=999' 'tools/x\.sh: 0 of 1 E_ declarations parsed' 'tools/x\.sh\(0-of-1-E_-declarations-parsed\)'
    rm -f "$f"; P31_MADE=0
    if [ "$ok" = 1 ]; then echo "  killed:   P31 [CHECK-ERRORS] a bash tool declares E_P31_PROBE with no row / under another row's number / unparseably"; killed=$((killed+1))
    else echo "  SURVIVED: P31 [CHECK-ERRORS] a bash tool declares E_P31_PROBE with no row / under another row's number / unparseably"; survived=$((survived+1)); fi
}
p31

echo "=== F2: font_aa, fontspec, font-sheets.sh, the freeze record and the counted SKIPs ==="
F_AA="$DIR/std/font_aa.kr"
F_UI="$DIR/std/ui.kr"
F_WIDGET="$DIR/std/widget.kr"
F_FAKE="$DIR/tools/ui_trap_fake.kr"
F_FSPEC="$DIR/tools/fontspec.kr"
F_SHEETS="$DIR/tools/font-sheets.sh"
F_FONTMD="$DIR/docs/FONT.md"
F_D16="$DIR/std/font_data_16.kr"
F_D24="$DIR/std/font_data_24.kr"
# THE FREEZE (Task Z). docs/FONT.md's record is approved and every pin is set. The three mutants of the
# SKIP machinery (P9, A22, A23) can only bite while some pin is UNARMED, and S-SKIP is green unmutated
# only before the approval; prefreeze puts the pre-freeze record (approved none, every pin unset) into
# THIS scratch copy, and postfreeze puts the real one back (the trap does too, on any exit).
fontmd_register () {
    local k="$BAKS/$(printf '%s' "$F_FONTMD" | md5sum | cut -c1-16)"
    if [ ! -e "$k.orig" ]; then cp "$F_FONTMD" "$k.orig"; printf '%s' "$F_FONTMD" > "$k.path"; fi
    printf '%s' "$k.orig"
}
prefreeze () {
    local k; k="$(fontmd_register)"; cp "$k" "$F_FONTMD"
    sed -i -e 's/^approved: .*$/approved: none/' \
        -e 's/^\(fnv font_data_[0-9]*\|pin H[0-9.]* [0-9]*\): .*$/\1: unset/' "$F_FONTMD"
    grep -qx 'approved: none' "$F_FONTMD" && [ "$(grep -c ': unset$' "$F_FONTMD")" = 8 ] \
        || { echo "mutate_ui: prefreeze did not produce the pre-freeze record" >&2; exit 2; }
    # THE WITNESS: P9, A22, A23 and H2h judge S-SKIP red, which means nothing unless S-SKIP is GREEN
    # on this record unmutated. A harness error (exit 2), not a verdict, if it is not.
    run_uihost
    if grep -q '^  PASS: S-SKIP the counted skip list is exactly \[H1.6 H2.6 H5.11 \]' "$WORK/uihost.txt" \
       && ! grep -q '^  FAIL: ' "$WORK/uihost.txt"; then
        echo "  armed:    prefreeze: S-SKIP green on the pre-freeze record [H1.6 H2.6 H5.11 ]"
    else
        echo "mutate_ui: prefreeze: the pre-freeze record is not green at S-SKIP; P9 A22 A23 H2h would be vacuous" >&2
        grep -E '^  (FAIL|PASS): S-SKIP|^  FAIL: ' "$WORK/uihost.txt" | head -4 | sed 's/^/            /' >&2
        exit 2
    fi
}
postfreeze () { cp "$(fontmd_register)" "$F_FONTMD"; }
# H2h needs its own body: mutate() starts by copying the FROZEN original over the file, which would undo
# prefreeze. Here the mutation is applied to the pre-freeze record (the no-op guard counts there).
mutate_prefreeze_fontmd () {  # <name> <old> <new>   (name: "id [ROWS] text"; old is a whole line)
    local name="$1" old="$2" new="$3" rows n
    rows="$(printf '%s' "$name" | sed -n 's/^[^ ]* \[\([^]]*\)\].*/\1/p')"
    prefreeze
    n="$(grep -cxF -- "$old" "$F_FONTMD")"
    if [ "$n" != 1 ]; then
        echo "  NO-OP:    $name  (anchor matches $n times -- NOT a kill)"; noop=$((noop+1)); postfreeze; return
    fi
    python3 - "$F_FONTMD" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); L = p.read_text().split('\n')
L[L.index(sys.argv[2])] = sys.argv[3]
p.write_text('\n'.join(L))
PYEOF
    if judge "$rows"; then echo "  killed:   $name"; killed=$((killed+1))
    else echo "  SURVIVED: $name"; survived=$((survived+1)); fi
    postfreeze
}
# -- the plan's mutants (15 16 47 P4-P9 P26-P28 P30)
mutate "$F_AA" "15 [H1.4] an overlong two-byte form (C0 AF) is accepted" \
    '    if b0 >= 0xC2 && b0 <= 0xDF {' \
    '    if b0 >= 0xC0 && b0 <= 0xDF {'
mutate "$F_AA" "16 [H1.5] the tofu fallback is nothing: an unknown code point finds no glyph" \
    '    return blob + 16 + 12 * fa_u16(blob + 14)' \
    '    return 0'
mutate "$F_FSPEC" "47 [H5.10] the Adler-32 is seeded 0, not 1" \
    '    uint64 a1 = 1' \
    '    uint64 a1 = 0'
mutate "$F_EMIT" "P4 [H1.1] FDNN_LEN is written one short" \
    '    fe_put_dec(len)
    fe_put_str("\nstatic uint64 FD")' \
    '    fe_put_dec(len - 1)
    fe_put_str("\nstatic uint64 FD")'
mutate "$F_EMIT" "P5 [H1.3] a row's padding bits are written as 1s (0xFF)" \
    '                    c = c + 1
                }
                r = r + 1' \
    '                    c = c + 1
                }
                if (w & 3) != 0 {
                    uint64 pc = area + off + r * stride + stride - 1
                    store8(pc, load8(pc) | (0xFF >> (2 * (w & 3))))
                }
                r = r + 1'
mutate "$F_EMIT" "P26 [H1.3] the 4-byte alignment padding after a bitmap is written as 0xA5" \
    '        if src == i && w != 0 {
            uint64 stride = (w + 3) / 4' \
    '        if src == i && w != 0 {
            uint64 stride = (w + 3) / 4
            uint64 pz = stride * h
            while pz % 4 != 0 {
                store8(area + off + pz, 0xA5)
                pz = pz + 1
            }'
mutate "$F_EMIT" "P27 [H1.3] the tofu record's offset is area_len / 4 (past the last bitmap)" \
    '        fe_u16(rec + 10, off / 4)' \
    '        uint64 ooff = off
        if i == count - 1 { ooff = run }
        fe_u16(rec + 10, ooff / 4)'
mutate "$F_RASTER" "P6 [H1.7] the header ascent is three rows too many" \
    '    store64(out, fr_mapy(top) / 256 - fr_base_row + 1)' \
    '    store64(out, fr_mapy(top) / 256 - fr_base_row + 4)'
mutate "$F_AA" "P7 [RF2] font_draw skips the y0 clip (rows above the surface are written)" \
    '            if signed_lt(gy, cy0) { r_lo = cy0 - gy }' \
    '            if signed_lt(gy, 0 - 4096) { r_lo = cy0 - gy }'
mutate "$F_FONTMD" "P8 [H1.6] pin H1.6 16 is a (wrong) hex value in the frozen record" \
    'pin H1.6 16: 4a31077b79806447' \
    'pin H1.6 16: 0123456789abcdef'
prefreeze
mutate "$F_TEST" "P9 [S-SKIP] H5.11's SKIP branch is deleted: the row reports PASS while unarmed" \
    '        uw_skip H5.11 ' \
    '        PASS=$((PASS+1)); echo "  PASS: H5.11 (mutant)"; : '
postfreeze
# the pin is the TRUE value on purpose: a wrong one makes H1.6 FAIL instead of skip, and the skip-list
# check would then catch it by itself; with the true value only the ALLUNSET coupling check sees it
mutate_prefreeze_fontmd "H2h [S-SKIP] approved is none while ONE pin is set (none means every pin unset)" \
    'pin H1.6 16: unset' \
    'pin H1.6 16: 4a31077b79806447'
mutate "$F_FSPEC" "P28 [H5.12] fontspec's PNG failure prints E444" \
    'static uint64 E_FONTSPEC_PNG_WRITE = 463' \
    'static uint64 E_FONTSPEC_PNG_WRITE = 444'
CE_NEEDLE='^  999 E_SHEETS_GHOST is marked live and no'
mutate "$F_ERRDOC" "P30 [H5.12,CHECK-ERRORS] a live (host) row with no trigger and no declaration (999, a code no tree will hold)" \
    '| 473 | `E_TOOL_NO_MEMORY` | An SP1 desktop tool asked' \
    '| 999 | `E_SHEETS_GHOST` | a row nothing declares or triggers | tools/font-sheets.sh | live (host) |
| 473 | `E_TOOL_NO_MEMORY` | An SP1 desktop tool asked'
# -- utf8_next: every refusal arm and every length guard (H1.4)
mutate "$F_AA" "F2a [H1.4] a three-byte overlong (E0 80 80) is accepted" \
    '                if cp3 >= 0x800 && (cp3 < 0xD800 || cp3 > 0xDFFF) {' \
    '                if cp3 >= 0 && (cp3 < 0xD800 || cp3 > 0xDFFF) {'
mutate "$F_AA" "F2b [H1.4] a surrogate (ED A0 80) is accepted" \
    '                if cp3 >= 0x800 && (cp3 < 0xD800 || cp3 > 0xDFFF) {' \
    '                if cp3 >= 0x800 {'
mutate "$F_AA" "F2c [H1.4] a four-byte overlong (F0 80 80 80) is accepted" \
    '                if cp4 >= 0x10000 && cp4 <= 0x10FFFF {' \
    '                if cp4 >= 0 && cp4 <= 0x10FFFF {'
mutate "$F_AA" "F2d [H1.4] a value above U+10FFFF (F4 90 80 80) is accepted" \
    '                if cp4 >= 0x10000 && cp4 <= 0x10FFFF {' \
    '                if cp4 >= 0x10000 && cp4 <= 0x1FFFFF {'
mutate "$F_AA" "F2e [H1.4] a truncated two-byte sequence reads past len" \
    '        if len >= 2 {' \
    '        if len >= 1 {'
mutate "$F_AA" "F2f [H1.4] a truncated three-byte sequence reads past len" \
    '        if len >= 3 {' \
    '        if len >= 1 {'
mutate "$F_AA" "F2g [H1.4] a truncated four-byte sequence reads past len" \
    '        if len >= 4 {' \
    '        if len >= 1 {'
mutate "$F_AA" "F2h [H1.4] an empty input is not refused with 0 consumed" \
    '    if len == 0 { return (0 << 32) | 0xFFFD }' \
    '    if len == 99 { return (0 << 32) | 0xFFFD }'
mutate "$F_AA" "F2i [H1.4] a continuation byte only needs its high bit (C3 C3 accepted)" \
    '            if (b1 & 0xC0) == 0x80 {' \
    '            if (b1 & 0x80) == 0x80 {'
# -- font_register and font_glyph (H1.5)
mutate "$F_AA" "F2j [H1.5] font_register does not compare the px field with the size" \
    '    if fa_u16(blob + 4) != size { return 0 }' \
    '    if fa_u16(blob + 4) != size && 0 == 1 { return 0 }'
mutate "$F_AA" "F2k [H1.5] font_register checks only the header's length, not the glyph table's" \
    '    if len < 16 + 12 * count { return 0 }' \
    '    if len < 16 { return 0 }'
mutate "$F_AA" "F2l [H1.5] font_register does not check the magic" \
    '    if fa_u32(blob) != 0x31465241 { return 0 }' \
    '    if fa_u32(blob) != 0x31465241 && 0 == 1 { return 0 }'
mutate "$F_AA" "F2n [H1.5] font_register accepts a tofu index equal to the glyph count (and so a count of 0)" \
    '    if fa_u16(blob + 14) >= count { return 0 }' \
    '    if fa_u16(blob + 14) >= count + 9999 { return 0 }'
mutate "$F_AA" "F2o [H1.5] the binary search steps past an equal record (< becomes <=)" \
    '        if fa_u32(blob + 16 + 12 * mid) < cp {' \
    '        if fa_u32(blob + 16 + 12 * mid) <= cp {'
# -- font_draw: every clip arm (RF2)
mutate "$F_AA" "F2p [RF2] font_draw skips the x0 clip (columns left of the clip are written)" \
    '            if signed_lt(gx, cx0) { c_lo = cx0 - gx }' \
    '            if signed_lt(gx, 0 - 4096) { c_lo = cx0 - gx }'
mutate "$F_AA" "F2q [RF2] font_draw skips the x1 clip (columns past the clip are written)" \
    '            } else if signed_gt(gx + w, cx1) {' \
    '            } else if signed_gt(gx + w, cx1 + 4096) {'
mutate "$F_AA" "F2r [RF2] font_draw skips the y1 clip (rows below the surface are written)" \
    '            } else if signed_gt(gy + h, cy1) {' \
    '            } else if signed_gt(gy + h, cy1 + 4096) {'
mutate "$F_AA" "F2s [RF2] a glyph wholly below the surface is not dropped" \
    '            if signed_ge(gy, cy1) {' \
    '            if signed_ge(gy, cy1 + 4096) {'
mutate "$F_AA" "F2t [RF2] a glyph wholly right of the surface is not dropped" \
    '            if signed_ge(gx, cx1) {' \
    '            if signed_ge(gx, cx1 + 4096) {'
# -- font_draw on the hand-assembled blob (H1.8)
mutate "$F_AA" "F2u [H1.8] the 1/3 and 2/3 palette entries are swapped" \
    '    uint64 pal1 = fa_mix(fg, bg, 1)' \
    '    uint64 pal1 = fa_mix(fg, bg, 2)'
mutate "$F_AA" "F2v [H1.8] the solid pixel keeps the caller's alpha instead of 0xFF" \
    '    uint64 pal3 = 0xFF000000 | (fg & 0xFFFFFF)' \
    '    uint64 pal3 = fg'
mutate "$F_AA" "F2w [H1.8] a signed byte is not sign-extended (bearing -2, top -1)" \
    '    if b >= 128 { return b | 0xFFFFFFFFFFFFFF00 }' \
    '    if b >= 256 { return b | 0xFFFFFFFFFFFFFF00 }'
mutate "$F_AA" "F2x [H1.8] the top is added to the baseline, not subtracted from it" \
    '            uint64 gy = y - fa_s8(load8(rec + 7))' \
    '            uint64 gy = y + fa_s8(load8(rec + 7))'
mutate "$F_AA" "F2y [H1.8] the left bearing is ignored" \
    '            uint64 gx = pen + fa_s8(load8(rec + 6))' \
    '            uint64 gx = pen'
mutate "$F_AA" "F2z [H1.8] pixel 0 is read from bits 1:0, not 7:6" \
    '(load8(bits + row * stride + col / 4) >> (6 - 2 * (col & 3))) & 3' \
    '(load8(bits + row * stride + col / 4) >> (2 * (col & 3))) & 3'
mutate "$F_AA" "G2a [H1.8] a row is (w + 2) / 4 bytes, not (w + 3) / 4" \
    '        uint64 stride = (w + 3) / 4' \
    '        uint64 stride = (w + 2) / 4'
mutate "$F_AA" "G2b [H1.8] a bitmap offset is read in bytes, not in units of 4" \
    '        uint64 off = fa_u16(rec + 10) * 4' \
    '        uint64 off = fa_u16(rec + 10)'
mutate "$F_AA" "G2c [H1.8] the pen does not advance" \
    '        pen = pen + fa_u16(rec + 4)' \
    '        pen = pen + 0'
mutate "$F_AA" "G2d [H1.8] a bitmap outside the registered data is drawn" \
    '        if can != 0 && w != 0 && h != 0 && area + off + stride * h <= blen {' \
    '        if can != 0 && w != 0 && h != 0 {'
mutate "$F_AA" "G2e [H1.8] font_ascent reads the descent field" \
    '    return fa_u16(load64(s) + 6)' \
    '    return fa_u16(load64(s) + 8)'
mutate "$F_AA" "G2f [H1.8] font_text_width adds the left bearing, not the advance" \
    '        w = w + fa_u16(fa_find(blob, r & 0xFFFFFFFF) + 4)' \
    '        w = w + fa_u16(fa_find(blob, r & 0xFFFFFFFF) + 6)'
mutate "$F_AA" "G2g [H1.8] size 20 is a valid size (it shares 16's slot)" \
    '    if size != 16 && size != 24 && size != 32 { return 0 }
    uint64 s = fa_reg + (size / 8) * 16
    if load64(s) == 0 { return 0 }' \
    '    if size != 16 && size != 24 && size != 32 && size != 20 { return 0 }
    uint64 s = fa_reg + (size / 8) * 16
    if load64(s) == 0 { return 0 }'
mutate "$F_AA" "G2h [H1.8] an unregistered size is not detected" \
    '    uint64 s = fa_reg + (size / 8) * 16
    if load64(s) == 0 { return 0 }' \
    '    uint64 s = fa_reg + (size / 8) * 16
    if load64(s) == 99 { return 0 }'
# -- the checker's own pin, and the checked-in data (H1.1, H1-count)
mutate "$F_FCHECK" "G2i [H1-count] one UTF-8 vector is no longer run: the total changes, H1.4 stays green" \
    '    fc_h14("1-byte DEL", 1, 0x7F, 0, 0, 0, 0x7F, 1)' \
    '    uint64 g2i = 0'
mutate "$F_D16" "G2j [H1.1] the checked-in std/font_data_16.kr says FD16_LEN one more than the blob (the fresh generation is right)" \
    'static uint64 FD16_LEN = ' \
    'static uint64 FD16_LEN = 1 + '
# -- PNG (H5.10)
mutate "$F_FSPEC" "G2k [H5.10] the IDAT CRC leaves out the last data byte" \
    '    fs_be32(id + 8 + dlen, crc32_compute(id + 4, 4 + dlen, fs_crc_tbl))' \
    '    fs_be32(id + 8 + dlen, crc32_compute(id + 4, 3 + dlen, fs_crc_tbl))'
mutate "$F_FSPEC" "G2l [H5.10] NLEN is not the complement of LEN" \
    '        store8(q + 3, (0xFFFF ^ n) & 255)' \
    '        store8(q + 3, (0xFFFE ^ n) & 255)'
mutate "$F_FSPEC" "G2m [H5.10] a stored block is 65536 bytes (LEN wraps to 0)" \
    '            n = 65535
            last = 0' \
    '            n = 65536
            last = 0'
mutate "$F_FSPEC" "G2n [H5.10] the IHDR says RGBA (colour type 6)" \
    '    store8(ih + 17, 2)' \
    '    store8(ih + 17, 6)'
mutate "$F_FSPEC" "G2o [H5.10] the grid has 17 cells to a row: 1088 px wide" \
    '    uint64 cols = 16' \
    '    uint64 cols = 17'
mutate "$F_FSPEC" "G2p [H5.10] the raw image is two bytes longer than h * (1 + 3w)" \
    '    uint64 rawlen = h * (1 + 3 * w)' \
    '    uint64 rawlen = h * (1 + 3 * w) + 2'
# -- fontspec's refusals (H5.12)
mutate "$F_FSPEC" "G2q [H5.12] fontspec accepts two arguments" \
    '    if cli_argc != 2 {' \
    '    if cli_argc < 2 {'
mutate "$F_FSPEC" "G2r [H5.12] fontspec does not refuse a --flag" \
    '    if load8(a) == 45 && load8(a + 1) == 45 {' \
    '    if load8(a) == 45 && load8(a + 1) == 45 && 0 == 1 {'
mutate "$F_FSPEC" "G2s [H5.12] a short write is not noticed" \
    '    if got != total {' \
    '    if got != total && 0 == 1 {'
mutate "$F_FSPEC" "G2t [H5.12] a file that cannot be created is not noticed (the write then fails short)" \
    '    if fd > 0xFFFFFFFFFFFFF000 {' \
    '    if fd > 0xFFFFFFFFFFFFF000 && 0 == 1 {'
mutate "$F_FSPEC" "G2u [H5.12] a failed allocation is not noticed" \
    '    uint64 p = alloc(n)
    if p == 0 {' \
    '    uint64 p = alloc(n)
    if p == 1 {'
mutate "$F_FSPEC" "G2v [H5.12] a usage refusal exits 1, not 2" \
    '    fs_say("  writes <outdir>/specimen_{16,24,32}_{grid,text}.png\n")
    exit(2)' \
    '    fs_say("  writes <outdir>/specimen_{16,24,32}_{grid,text}.png\n")
    exit(1)'
# -- font-sheets.sh's refusals (H5.12)
mutate "$F_SHEETS" "G2w [H5.12] the usage refusal exits 1, not 2" \
    '    exit 2
fi
if [ ! -f' \
    '    exit 1
fi
if [ ! -f'
mutate "$F_SHEETS" "G2x [H5.12] a missing coverage line is not noticed" \
    'if [ "$NCOV" != 1 ]; then' \
    'if [ "$NCOV" = 99 ]; then'
mutate "$F_SHEETS" "G2y [H5.12] a compiler that is not executable is accepted" \
    'if [ ! -f "$KRC" ] || [ ! -x "$KRC" ]; then' \
    'if [ ! -f "$KRC" ]; then'
mutate "$F_SHEETS" "G2z [H5.12] a compiler that is a directory is accepted" \
    'if [ ! -f "$KRC" ] || [ ! -x "$KRC" ]; then' \
    'if [ ! -x "$KRC" ]; then'
mutate "$F_SHEETS" "H2a [H5.12] a refused compile exits 0" \
    '        refuse "$E_SHEETS_COMPILE" E_SHEETS_COMPILE "krc refused $1" 1' \
    '        refuse "$E_SHEETS_COMPILE" E_SHEETS_COMPILE "krc refused $1" 0'
mutate "$F_SHEETS" "H2b [H5.12] the compile refusal names no file" \
    '"krc refused $1" 1' \
    '"krc refused" 1'
# -- the freeze record's coupling (S-SKIP, H5.11)
mutate "$F_FONTMD" "H2c [S-SKIP] approved is set while a pin line reads unset" \
    'pin H1.6 24: 5954db6c88fb0e7f' \
    'pin H1.6 24: unset'
mutate "$F_FONTMD" "H2d [S-SKIP] approved is set and every pin is set, but coverage is partial" \
    'coverage: complete
approved: 2026-11-12' \
    'coverage: partial
approved: 2026-11-12'
mutate "$F_FONTMD" "H2e [H5.11] fnv font_data_16 is a wrong hex value in the frozen record" \
    'fnv font_data_16: 07327fe925852469' \
    'fnv font_data_16: 0123456789abcdef'
mutate "$F_FONTMD" "H2f [S-SKIP] a pin line is duplicated" \
    'pin H2.6 2: 5c0c123e41151b21' \
    'pin H2.6 2: 5c0c123e41151b21
pin H2.6 2: 5c0c123e41151b21'
mutate "$F_FONTMD" "H2g [S-SKIP] approved reads none while every pin is set (the coupling runs both ways)" \
    'approved: 2026-11-12 (user: "I approve")' \
    'approved: none'

# -- F2 fix round 1 (review I1, I2, m1, m7)
mutate "$F_AA" "R1a [RF2] a clip's x0 is clamped with an unsigned compare (a negative origin becomes huge: the clip is empty)" \
    '        if signed_lt(qx0, 0) { qx0 = 0 }' \
    '        if qx0 > fbw { qx0 = fbw }'
mutate "$F_AA" "R1b [RF2] a clip's y0 is clamped with an unsigned compare" \
    '        if signed_lt(qy0, 0) { qy0 = 0 }' \
    '        if qy0 > fbh { qy0 = fbh }'
mutate "$F_AA" "R1c [RF2] a clip's x0 is not clamped at 0 (columns left of the fb are written)" \
    '        if signed_lt(qx0, 0) { qx0 = 0 }' \
    '        if qx0 == 77 { qx0 = 0 }'
mutate "$F_AA" "R1d [RF2] a clip's y0 is not clamped at 0 (rows above the fb are written)" \
    '        if signed_lt(qy0, 0) { qy0 = 0 }' \
    '        if qy0 == 77 { qy0 = 0 }'
mutate "$F_AA" "R2a [RF2] a clip's x1 is not clamped to the fb width" \
    '        if signed_gt(qx1, fbw) { qx1 = fbw }' \
    '        if qx1 == 77 { qx1 = fbw }'
mutate "$F_AA" "R2b [RF2] a clip's y1 is not clamped to the fb height" \
    '        if signed_gt(qy1, fbh) { qy1 = fbh }' \
    '        if qy1 == 77 { qy1 = fbh }'
mutate "$F_AA" "R2c [RF2] the pen-left-of-the-fb test is unsigned (gx < cx0): columns at negative x are written" \
    '            if signed_lt(gx, cx0) { c_lo = cx0 - gx }' \
    '            if gx < cx0 { c_lo = cx0 - gx }'
mutate "$F_AA" "R2d [RF2] the glyph-right-of-the-edge test is unsigned (gx >= cx1): a glyph partly left of the fb is dropped" \
    '            if signed_ge(gx, cx1) {' \
    '            if gx >= cx1 {'
mutate "$F_AA" "R3 [H1.8] the synthetic blob is refused by font_register (len needs 999 more bytes)" \
    '    if len < 16 + 12 * count { return 0 }' \
    '    if len < 16 + 12 * count + 999 { return 0 }'
mutate "$F_AA" "R5a [RF2] a clip's x1 is clamped with an unsigned compare (a negative bound becomes huge)" \
    '        if signed_gt(qx1, fbw) { qx1 = fbw }' \
    '        if qx1 > fbw { qx1 = fbw }'
mutate "$F_AA" "R5b [RF2] a clip's y1 is clamped with an unsigned compare" \
    '        if signed_gt(qy1, fbh) { qy1 = fbh }' \
    '        if qy1 > fbh { qy1 = fbh }'
mutate "$F_SHEETS" "R4a [H5.12] a build/font that cannot be created is not noticed" \
    'if ! mkdir -p "$WORK"; then' \
    'if ! mkdir -p "$WORK" && false; then'
mutate "$F_SHEETS" "R4b [H5.12] a build/font that cannot be created prints the compile code" \
    '    refuse "$E_FONTSPEC_PNG_WRITE" E_FONTSPEC_PNG_WRITE "cannot create' \
    '    refuse "$E_SHEETS_COMPILE" E_FONTSPEC_PNG_WRITE "cannot create'

# -- SP1 Plan A Task T1: std/ui.kr core on the fake trap (rows H2.L H2.2 H2.5 H2.fill)
mutate "$F_WIDGET" "P10 [H2.2] button_contains takes the right edge (<=): a click at x+w activates" \
    'if mx >= x && mx < x + w && my >= y && my < y + h {' \
    'if mx >= x && mx <= x + w && my >= y && my < y + h {'
mutate "$F_UI" "P11 [H2.5] class 2's small text is 32 px, not 24" \
    'store64(ctx + UC_SMALL, 24)' \
    'store64(ctx + UC_SMALL, 32)'
mutate "$F_UI" "P12 [H2.5] ui_open skips the clear: the buffer keeps the arena's poison" \
    'uint64 px = stride / 4 * h' \
    'uint64 px = 0'
mutate "$F_UI" "P33 [H2.5] EV_RESIZE is ignored" \
    'if kind == UI_EV_RESIZE {' \
    'if kind == 9999 {'
mutate "$F_UI" "T1a [H2.fill] ui_text drops its fill (a zero-wide rect): old pixels show through" \
    'ui_fill(ctx, x, y, adv, ui_text_h(size), bg)' \
    'ui_fill(ctx, x, y, 0, ui_text_h(size), bg)'
mutate "$F_UI" "T1b [H2.fill] ui_draw drops the background fill over the dirty rect: a shorter label text leaves the old one" \
    'ui_fill(ctx, 0, 0, load64(ctx + UC_W), load64(ctx + UC_VIS), UI_C_BG)' \
    'ui_fill(ctx, 0, 0, 0, load64(ctx + UC_VIS), UI_C_BG)'
mutate "$F_UI" "T1c [H2.L] a column ignores its gap" \
    'cy = cy + ch + gap' \
    'cy = cy + ch'
mutate "$F_UI" "T1d [H2.L] a row does not give the division's remainder to its last child" \
    'if seen == nfree { kw = kw + extra }' \
    'if seen == 99 { kw = kw + extra }'
mutate "$F_UI" "T1e [H2.L] a label is exactly its text size high (no unit)" \
    'if kind == UI_K_LABEL { return ui_size_px(w) + unit }' \
    'if kind == UI_K_LABEL { return ui_size_px(w) }'
mutate "$F_UI" "T1f [H2.5] the dirty rect is not clipped to the visible rows" \
    'if signed_gt(y1, vis) { y1 = vis }' \
    'if signed_gt(y1, 99999) { y1 = vis }'
mutate "$F_UI" "T1g [H2.2] a release outside the button still activates it" \
    'if button_contains(load64(p + UW_DESC), x, y) == 1 { return p }' \
    'if p != 0 { return p }'
mutate "$F_UI" "T1h [H2.2] the right button presses too" \
    'if a == 1 { return ui_press(ctx, x, y, b) }' \
    'if a != 0 { return ui_press(ctx, x, y, b) }'
mutate "$F_UI" "T1i [H2.2] touch down is ignored" \
    'if kind == UI_EV_TOUCH_DOWN { return ui_press(ctx, x, y, 1) }' \
    'if kind == 9999 { return ui_press(ctx, x, y, 1) }'
mutate "$F_UI" "T1j [H2.5] a refused surface_info is reported as a refused allocation" \
    '        ui_why = 1
        ui_code = rc' \
    '        ui_why = 2
        ui_code = rc'
mutate "$F_UI" "T1k [H2.5] ui_next stops at the first event even when it activated nothing" \
    'if act != 0 { return act }' \
    'return act'
mutate "$F_UI" "T1l [H2.5] a resize does not repaint the area (the dirty rect is left as it was)" \
    '        ui_mark(ctx, 0, 0, load64(ctx + UC_W), vis)
        return 0' \
    '        return 0'
mutate "$F_UI" "T1m [H2.2] a down does not hold the widget: a lone up activates" \
    '            store64(ctx + UC_PRESS, h)' \
    '            store64(ctx + UC_PRESS, 0)'
mutate "$F_UI" "T1n [H2.5] the flush's flags-only present is a full-surface one when nothing is dirty" \
    '    uint64 rect = 0
    if load64(ctx + UC_DIRTY) != 0 {' \
    '    uint64 rect = 1 | (1 << 32) | (1 << 48)
    if load64(ctx + UC_DIRTY) != 0 {'

# -- SP1 Plan A Task T1, fix round 1 (review I1 I2 I3 m1-m11)
mutate "$F_WIDGET" "P10b [H2.2] button_contains takes the bottom edge (<=)" \
    'my < y + h {' \
    'my <= y + h {'
mutate "$F_WIDGET" "P10c [H2.2] button_contains takes one pixel left of the button" \
    'if mx >= x && mx < x + w' \
    'if mx + 1 >= x && mx < x + w'
mutate "$F_WIDGET" "P10d [H2.2] button_contains takes one pixel above the button" \
    'my >= y && my < y + h {' \
    'my + 1 >= y && my < y + h {'
mutate "$F_UI" "S1 [H2.fill] ui_fill clamps x0 with an unsigned compare" \
    'if signed_lt(x0, load64(q)) { x0 = load64(q) }' \
    'if x0 < load64(q) { x0 = load64(q) }'
mutate "$F_UI" "S2 [H2.fill] ui_fill clamps y0 with an unsigned compare" \
    'if signed_lt(y0, load64(q + 8)) { y0 = load64(q + 8) }' \
    'if y0 < load64(q + 8) { y0 = load64(q + 8) }'
mutate "$F_UI" "S3 [H2.fill] ui_fill clamps x1 with an unsigned compare" \
    'if signed_gt(x1, load64(q + 16)) { x1 = load64(q + 16) }' \
    'if x1 > load64(q + 16) { x1 = load64(q + 16) }'
mutate "$F_UI" "S4 [H2.fill] ui_fill clamps y1 with an unsigned compare" \
    'if signed_gt(y1, load64(q + 24)) { y1 = load64(q + 24) }' \
    'if y1 > load64(q + 24) { y1 = load64(q + 24) }'
mutate "$F_UI" "S5 [H2.fill] ui_fill tests an empty rect unsigned" \
    '    if signed_le(x1, x0) || signed_le(y1, y0) { return }
    fb_rect(' \
    '    if x1 <= x0 || y1 <= y0 { return }
    fb_rect('
mutate "$F_UI" "S6 [H2.fill] ui_fill does not clamp x0 at the clip (columns left of it are written)" \
    'if signed_lt(x0, load64(q)) { x0 = load64(q) }' \
    'if x0 == 77 { x0 = load64(q) }'
mutate "$F_UI" "K1 [H2.5] ui_mark does not clamp x0 at 0" \
    'if signed_lt(x0, 0) { x0 = 0 }' \
    'if x0 == 77 { x0 = 0 }'
mutate "$F_UI" "K2 [H2.5] ui_mark does not clamp y0 at 0" \
    'if signed_lt(y0, 0) { y0 = 0 }' \
    'if y0 == 77 { y0 = 0 }'
mutate "$F_UI" "K3 [H2.5] ui_mark clamps x1 to the width with an unsigned compare" \
    'if signed_gt(x1, sw) { x1 = sw }' \
    'if x1 > sw { x1 = sw }'
mutate "$F_UI" "K4 [H2.5] ui_mark clamps y1 to the visible rows with an unsigned compare" \
    'if signed_gt(y1, vis) { y1 = vis }' \
    'if y1 > vis { y1 = vis }'
mutate "$F_UI" "K5 [H2.5] ui_mark tests an empty rect unsigned" \
    '    if signed_le(x1, x0) || signed_le(y1, y0) { return }
    store64(ctx + UC_STALE, 1)
    if load64(ctx + UC_DIRTY) == 0 {' \
    '    if x1 <= x0 || y1 <= y0 { return }
    store64(ctx + UC_STALE, 1)
    if load64(ctx + UC_DIRTY) == 0 {'
mutate "$F_UI" "M5 [H2.5] ui_mark does not clip to the surface width" \
    'if signed_gt(x1, sw) { x1 = sw }' \
    'if signed_gt(x1, 99999) { x1 = sw }'
mutate "$F_UI" "M3 [H2.5] ui_clip_reset clips to the surface height, not the visible rows" \
    'ui_clip_set(ctx, 0, 0, load64(ctx + UC_W), load64(ctx + UC_VIS))
}' \
    'ui_clip_set(ctx, 0, 0, load64(ctx + UC_W), load64(ctx + UC_H))
}'
mutate "$F_UI" "M4 [H2.5] a widget is not cut to the bottom of the dirty rect" \
    'if signed_gt(cy1, qy1) { cy1 = qy1 }' \
    'if signed_gt(cy1, 99999) { cy1 = qy1 }'
mutate "$F_UI" "M4b [H2.5] ui_draw clips to the whole visible area, not the dirty rect" \
    '    ui_clip_set(ctx, load64(ctx + UC_DX0), load64(ctx + UC_DY0), load64(ctx + UC_DX1), load64(ctx + UC_DY1))
    ui_fill(' \
    '    ui_clip_set(ctx, 0, 0, load64(ctx + UC_W), load64(ctx + UC_VIS))
    ui_fill('
mutate "$F_UI" "A1 [H2.5] ui_open_undo leaks the pixel buffer" \
    'if load64(ctx + UC_BUF) != 0 { dealloc(load64(ctx + UC_BUF)) }' \
    'if load64(ctx + UC_BUF) == 77 { dealloc(load64(ctx + UC_BUF)) }'
mutate "$F_UI" "A2 [H2.5] ui_open_undo leaks the event buffer" \
    'if load64(ctx + UC_EV) != 0 { dealloc(load64(ctx + UC_EV)) }' \
    'if load64(ctx + UC_EV) == 77 { dealloc(load64(ctx + UC_EV)) }'
mutate "$F_UI" "A3 [H2.5] ui_label returns a widget although the text copy was refused" \
    '    uint64 t = ui_dup(utf8)
    if t == 0 { return 0 }
    uint64 w = ui_node(load64(parent + UW_CTX), UI_K_LABEL, parent)' \
    '    uint64 t = ui_dup(utf8)
    uint64 w = ui_node(load64(parent + UW_CTX), UI_K_LABEL, parent)'
mutate "$F_UI" "A4 [H2.5] ui_label leaks its text when the node is refused" \
    '    if w == 0 {
        dealloc(t)
        return 0
    }
    store64(w + UW_TEXT, t)
    return w' \
    '    if w == 0 {
        return 0
    }
    store64(w + UW_TEXT, t)
    return w'
mutate "$F_UI" "A5 [H2.5] ui_button returns a widget although the text copy was refused" \
    '    uint64 t = ui_dup(utf8)
    if t == 0 { return 0 }
    uint64 w = ui_node(ctx, UI_K_BUTTON, parent)' \
    '    uint64 t = ui_dup(utf8)
    uint64 w = ui_node(ctx, UI_K_BUTTON, parent)'
mutate "$F_UI" "A6 [H2.5] ui_close leaks the event buffer" \
    '    dealloc(load64(ctx + UC_EV))
    dealloc(load64(ctx + UC_BUF))' \
    '    dealloc(load64(ctx + UC_BUF))'
mutate "$F_UI" "A7 [H2.5] a refused event buffer is reported as why 3" \
    '        ui_why = 2
        ui_open_undo(0, ctx)
        return 0
    }
    store64(ctx + UC_EV, evb)' \
    '        ui_why = 3
        ui_open_undo(0, ctx)
        return 0
    }
    store64(ctx + UC_EV, evb)'
mutate "$F_UI" "A8 [H2.5] ui_close leaks the widget tree" \
    '    ui_free_tree(load64(ctx + UC_ROOT))
' \
    '    '
mutate "$F_UI" "L1 [H2.L] a column height drops its 2 * pad" \
    'uint64 sum = 2 * load64(w + UW_PAD)' \
    'uint64 sum = 0'
mutate "$F_UI" "L2 [H2.L] a row height is its LAST child's, not the tallest" \
    'if hh > mx { mx = hh }' \
    'mx = hh'
mutate "$F_UI" "L3 [H2.L] every container pads by the unit, not only the root" \
    'if parent == 0 { store64(w + UW_PAD, load64(ctx + UC_UNIT)) }' \
    'store64(w + UW_PAD, load64(ctx + UC_UNIT))'
mutate "$F_UI" "L4 [H2.L] the root pads 0" \
    'if parent == 0 { store64(w + UW_PAD, load64(ctx + UC_UNIT)) }' \
    'if parent == 99 { store64(w + UW_PAD, load64(ctx + UC_UNIT)) }'
mutate "$F_UI" "F1 [H2.5] ui_flush reports success for a refused present" \
    '    if rc != 1 {
        ui_code = rc
        return rc
    }' \
    '    if rc != 1 {
        ui_code = rc
        return 1
    }'
mutate "$F_UI" "F2 [H2.5] ui_next loses the code of a refused event_wait" \
    'ui_code = r & 0x7FFFFFFFFFFFFFFF' \
    'ui_code = 0'
mutate "$F_UI" "F3 [H2.5] ui_flush forgets the dirty rect before the present is known to have worked" \
    '    uint64 rc = ui_svc_present(load64(ctx + UC_BUF), rect, flags)' \
    '    store64(ctx + UC_DIRTY, 0)
    uint64 rc = ui_svc_present(load64(ctx + UC_BUF), rect, flags)'
mutate "$F_UI" "V1 [H2.5] EV_RESIZE does not clamp visible_h to the height" \
    'if vis > load64(ctx + UC_H) { vis = load64(ctx + UC_H) }' \
    'if vis > 999999 { vis = load64(ctx + UC_H) }'
mutate "$F_UI" "V2 [H2.5] ui_open does not clamp visible_h to the height" \
    'if vis > h { vis = h }' \
    'if vis > 999999 { vis = h }'
mutate "$F_UI" "B1 [H2.fill] the baseline row is one row too low" \
    'font_draw(load64(ctx + UC_FB), size, x, y + asc - 1,' \
    'font_draw(load64(ctx + UC_FB), size, x, y + asc,'
mutate "$F_UI" "B2 [H2.fill] the baseline row is one row too high" \
    'font_draw(load64(ctx + UC_FB), size, x, y + asc - 1,' \
    'font_draw(load64(ctx + UC_FB), size, x, y + asc - 2,'
mutate "$F_UI" "C1 [H2.fill] ui_text fills with UI_C_BG, not the bg it was given" \
    'ui_fill(ctx, x, y, adv, ui_text_h(size), bg)' \
    'ui_fill(ctx, x, y, adv, ui_text_h(size), UI_C_BG)'
mutate "$F_UI" "C2 [H2.fill] a label is not centred vertically" \
    'ui_text(ctx, x, ui_centre_y(y, ht, px), px, text, UI_C_FG, UI_C_BG)' \
    'ui_text(ctx, x, y, px, text, UI_C_FG, UI_C_BG)'
mutate "$F_UI" "C3 [H2.fill] a button's fill is dropped" \
    'ui_fill(ctx, x, y, wd, ht, fillc)' \
    'ui_fill(ctx, x, y, 0, ht, fillc)'
mutate "$F_UI" "C4 [H2.fill] a pressed button keeps its normal colour" \
    'if load64(d + 64) != 0 { fillc = UI_C_SEL }' \
    'if load64(d + 64) == 77 { fillc = UI_C_SEL }'
mutate "$F_FAKE" "T2a [H2.T] a misaligned buffer is not refused" \
    '(buf & 3) != 0' \
    '(buf & 3) == 77'
mutate "$F_FAKE" "T2b [H2.T] a buffer outside the arena is not refused" \
    'if buf < fk_pool + fk_arena0 || buf + fk_w * fk_h * 4 > fk_pool + fk_poolsz { return FK_E_PTR }' \
    'if buf == 77 { return FK_E_PTR }'
mutate "$F_FAKE" "T2c [H2.T] a rect past the right edge is accepted" \
    'if x + w > fk_w || y + h > fk_h { return FK_E_RECT }' \
    'if x + w > fk_w + 1000 || y + h > fk_h { return FK_E_RECT }'
mutate "$F_FAKE" "T2d [H2.T] unknown flag bits are accepted" \
    'if (flags & 0xFFFFFFFFFFFFFFFE) != 0 { return FK_E_FLAGS }' \
    'if (flags & 0xFFFFFFFFFFFFFFFE) == 77 { return FK_E_FLAGS }'
mutate "$F_FAKE" "T2e [H2.T] a freed block is not poisoned" \
    'memset(p, 90, load64(p - 16))' \
    'memset(p, 90, 0)'
mutate "$F_FAKE" "T2f [H2.T] a fresh block is zero, not poison" \
    'memset(p, fk_poison, want)' \
    'memset(p, 0, want)'
mutate "$F_FAKE" "T2g [H2.T] event_wait with no surface does not answer 401" \
    'if fk_have_surface == 0 { return 0x8000000000000000 | FK_E_NO_SURFACE }' \
    'if fk_have_surface == 77 { return 0x8000000000000000 | FK_E_NO_SURFACE }'
mutate "$F_FAKE" "T2h [H2.T] clock accepts a 23-byte buffer" \
    'if out_len < 24 { return FK_E_INFO_SHORT }' \
    'if out_len < 1 { return FK_E_INFO_SHORT }'
mutate "$F_FAKE" "T2i [H2.T] surface_info accepts a 47-byte buffer" \
    'if out_len < 48 { return FK_E_INFO_SHORT }' \
    'if out_len < 1 { return FK_E_INFO_SHORT }'
mutate "$F_FAKE" "T2j [H2.5] the live-block count never goes down" \
    'if fk_live != 0 { fk_live = fk_live - 1 }' \
    'if fk_live == 77 { fk_live = fk_live - 1 }'
mutate "$F_FAKE" "T2k [H2.5] fake_fail_alloc_nth never fails an allocation" \
    'if fk_nth == 0 { return 0 }' \
    'if fk_nth == 99 { return 0 }'

# -- fix round 2 (re-review N1, N2)
mutate "$F_UI" "R6 [H2.5] the merged dirty rect never grows left" \
    'if x0 < load64(ctx + UC_DX0) { store64(ctx + UC_DX0, x0) }' \
    'if x0 == 77 { store64(ctx + UC_DX0, x0) }'
mutate "$F_UI" "R9 [H2.5] never grows up" \
    'if y0 < load64(ctx + UC_DY0) { store64(ctx + UC_DY0, y0) }' \
    'if y0 == 77 { store64(ctx + UC_DY0, y0) }'
mutate "$F_UI" "R10 [H2.5] never grows right" \
    'if x1 > load64(ctx + UC_DX1) { store64(ctx + UC_DX1, x1) }' \
    'if x1 == 77 { store64(ctx + UC_DX1, x1) }'
mutate "$F_UI" "R7 [H2.5] never grows down" \
    'if y1 > load64(ctx + UC_DY1) { store64(ctx + UC_DY1, y1) }' \
    'if y1 == 77 { store64(ctx + UC_DY1, y1) }'
mutate "$F_FAKE" "X1 [H2.T] the 182 check runs before the 400 check" \
    '    if (buf & 3) != 0 { return FK_E_BUF_ALIGN }
    // the WHOLE buffer must lie in the arena (SPEC 4.3: not just the rect)
    if buf < fk_pool + fk_arena0 || buf + fk_w * fk_h * 4 > fk_pool + fk_poolsz { return FK_E_PTR }
' \
    '    // the WHOLE buffer must lie in the arena (SPEC 4.3: not just the rect)
    if buf < fk_pool + fk_arena0 || buf + fk_w * fk_h * 4 > fk_pool + fk_poolsz { return FK_E_PTR }
    if (buf & 3) != 0 { return FK_E_BUF_ALIGN }
'
mutate "$F_FAKE" "X2 [H2.T] the 182 upper bound checks the first word, not the whole buffer" \
    'buf + fk_w * fk_h * 4 > fk_pool + fk_poolsz' \
    'buf + 4 > fk_pool + fk_poolsz'
mutate "$F_FAKE" "X3 [H2.T] the 182 lower bound is the arena base, so the fake screen is accepted" \
    'if buf < fk_pool + fk_arena0 ||' \
    'if buf < fk_pool ||'
echo "=== F3: Latin basic; H5.7 advances, H5.8 ink inside the box ==="
# (the 1's foot ends at x 465, so an advance of 500 needs the foot pulled in to 455 or fontgen
# refuses the source with E457; the mutant does both, and the digits stay the only thing it breaks)
mutate "$F_SEED" "44 [H5.7] the digit 1 is given adv 500 (the other nine are 560)" \
    'glyph U+0031 adv 560           # 1 (flag and foot, unlike I and l)
  stroke M 135 570 L 305 700 L 305 0
  stroke M 135 0 L 465 0' \
    'glyph U+0031 adv 500           # 1 (flag and foot, unlike I and l)
  stroke M 135 570 L 305 700 L 305 0
  stroke M 135 0 L 455 0'
# 45 [H5.8,H1.6] (plan F3 Step 4, C-2): the trim keeps ONE EMPTY TOP ROW and leaves `top` alone,
# so the whole glyph is drawn a row too low. The new row is written as an explicit zero (reading row
# rmax + 1 of `lev` would read past the buffer for most glyphs and be zero only by luck). Two halves in one mutant: (a) a scratch `pin H1.6 NN:`
# is set to the UNMUTATED run's value and H1.6 must PASS; (b) then the mutant is applied and H1.6
# must FAIL (the pin is what sees a pixel shift), and so must H5.8 (a glyph already at the descent
# limit, g [ ] at 16 px, is pushed one row past it). Since the freeze (Task Z), half (a) uses the real pins (a line that reads
# `unset` would still get a scratch value), and S-SKIP is green in half (a); it is not a row of this mutant.
f3_45 () {
    local fm="$F_FONTMD" fr="$F_RASTER" km kr d n part=() ok=1 pins out
    km="$BAKS/$(printf '%s' "$fm" | md5sum | cut -c1-16)"
    if [ ! -e "$km.orig" ]; then cp "$fm" "$km.orig"; printf '%s' "$fm" > "$km.path"; fi
    kr="$BAKS/$(printf '%s' "$fr" | md5sum | cut -c1-16)"
    if [ ! -e "$kr.orig" ]; then cp "$fr" "$kr.orig"; printf '%s' "$fr" > "$kr.path"; fi
    cp "$km.orig" "$fm"; cp "$kr.orig" "$fr"
    d="$WORK/f45"; rm -rf "$d"; mkdir -p "$d/tools" "$d/std"
    grep -qx 'coverage: partial' "$fm" && part=(--partial)
    "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/fontgen.kr" -o "$d/fontgen" > "$d/b1.txt" 2>&1 \
        && "$d/fontgen" "$F_SEED" "$d/std" "${part[@]}" > "$d/g.txt" 2>&1 \
        && cp "$DIR/tools/font_check.kr" "$d/tools/" && cp "$DIR/std/font_aa.kr" "$DIR/std/fb.kr" "$d/std/" \
        && "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$d/tools/font_check.kr" -o "$d/fc" > "$d/b2.txt" 2>&1 \
        || { echo "            the unmutated measurement did not build or generate"; ok=0; }
    pins=""
    if [ "$ok" = 1 ]; then
        out="$("$d/fc" h1 2>&1)"
        for n in 16 24 32; do
            pins="$pins $(printf '%s\n' "$out" | sed -n "s/^H1.6 render $n fnv=\\([0-9a-f]\\{16\\}\\)\$/\\1/p")"
        done
        set -- $pins
        if [ $# != 3 ]; then echo "            no H1.6 render lines in the unmutated run"; ok=0; fi
    fi
    if [ "$ok" = 1 ]; then
        # a scratch pin is written ONLY over a line that reads `unset`; a line that already holds a
        # value (Task Z: the real pin) is used as it is; anything else is an error, not silence
        python3 - "$fm" "$1" "$2" "$3" <<'PYEOF' || { echo "            the pin-writing step failed: a pin H1.6 line is neither unset nor a 16-hex value"; ok=0; }
import re, sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
for n, v in zip((16, 24, 32), sys.argv[2:5]):
    a = 'pin H1.6 %d: unset' % n
    if s.count(a) == 1:
        s = s.replace(a, 'pin H1.6 %d: %s' % (n, v))
    elif len(re.findall(r'(?m)^pin H1\.6 %d: [0-9a-f]{16}$' % n, s)) == 1:
        print('            (pin H1.6 %d is already set: the real pin is used)' % n)
    else:
        sys.exit(1)
p.write_text(s)
PYEOF
        run_uihost
        grep -qF '  PASS: H1.6 the Greek render matches its pin at 16/24/32 px' "$WORK/uihost.txt" \
            || { echo "            half (a): H1.6 does not PASS against the unmutated run's own value"; ok=0; }
        n="$(python3 - "$fr" <<'PYEOF'
import sys
print(open(sys.argv[1]).read().count('''    uint64 h = rmax - rmin + 1
    uint64 out = fg_alloc(w * h)
    uint64 r = 0
    while r < h {
        uint64 c = 0
        while c < w {
            store8(out + r * w + c, load8(lev + (rmax - r) * gw + cmin + c))'''))
PYEOF
)"
        if [ "$n" != 1 ]; then echo "  NO-OP:    45 [H5.8,H1.6] (anchor matches $n times -- NOT a kill)"; noop=$((noop+1)); cp "$km.orig" "$fm"; return; fi
        python3 - "$fr" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
a = '''    uint64 h = rmax - rmin + 1
    uint64 out = fg_alloc(w * h)
    uint64 r = 0
    while r < h {
        uint64 c = 0
        while c < w {
            store8(out + r * w + c, load8(lev + (rmax - r) * gw + cmin + c))'''
b = '''    uint64 h = rmax - rmin + 2
    uint64 out = fg_alloc(w * h)
    uint64 r = 0
    while r < h {
        uint64 c = 0
        while c < w {
            uint64 v45 = 0
            if r != 0 { v45 = load8(lev + (rmax + 1 - r) * gw + cmin + c) }
            store8(out + r * w + c, v45)'''
p.write_text(s.replace(a, b, 1))
PYEOF
        judge "H5.8,H1.6" || ok=0
    fi
    if [ "$ok" = 1 ]; then echo "  killed:   45 [H5.8,H1.6] the trim keeps one empty top row (a pin set to the unmutated value first PASSES)"; killed=$((killed+1))
    else echo "  SURVIVED: 45 [H5.8,H1.6] the trim keeps one empty top row"; survived=$((survived+1)); fi
    cp "$km.orig" "$fm"; cp "$kr.orig" "$fr"
}
f3_45
# The checker's own predicates, one mutant per bound (each is killed by the -self row of that rule)
mutate "$F_FCHECK" "F3a [H5.8-self] the left bearing bound is -2, not -1" \
    '    if lsbb < 127 { bad = bad | 1 }' \
    '    if lsbb < 126 { bad = bad | 1 }'
mutate "$F_FCHECK" "F3b [H5.8-self] the right edge may pass adv + 2" \
    '    if lsbb + w > adv + 129 { bad = bad | 2 }' \
    '    if lsbb + w > adv + 130 { bad = bad | 2 }'
mutate "$F_FCHECK" "F3c [H5.8-self] top may pass the ascent by one" \
    '    if topb > asc + 128 { bad = bad | 4 }' \
    '    if topb > asc + 129 { bad = bad | 4 }'
mutate "$F_FCHECK" "F3d [H5.8-self] the bottom may pass descent + 1 by one" \
    '    if h + 128 > topb + desc + 2 { bad = bad | 8 }' \
    '    if h + 128 > topb + desc + 3 { bad = bad | 8 }'
mutate "$F_FCHECK" "F3e [H5.8-self] the signed-byte bias is dropped (a negative bearing reads as 255)" \
    'fn fc_bias(uint64 v) -> uint64 { return v + 128 - 256 * (v / 128) }' \
    'fn fc_bias(uint64 v) -> uint64 { return v + 128 }'
mutate "$F_FCHECK" "F3f [H5.8-self] the box loop stops one record early" \
    '    fc_m58_nbad = 0
    uint64 i = 0
    while i < n {' \
    '    fc_m58_nbad = 0
    uint64 i = 0
    while i + 1 < n {'
mutate "$F_FCHECK" "F3g [H5.8-self] top is read from the left-bearing byte" \
    'fc_bias(fc_u8(r + 7)), fc_u8(r + 9), asc, desc)' \
    'fc_bias(fc_u8(r + 6)), fc_u8(r + 9), asc, desc)'
mutate "$F_FCHECK" "F3h [H5.8] the box check counts one record fewer (only the pinned record count sees a short count)" \
    '    uint64 checked = fc_m58_run(b, size, 1)' \
    '    uint64 checked = fc_m58_run(b, size, 1) - 1'
mutate "$F_FCHECK" "F3i [H5.7-self] the space may be exactly 0.20 em too small (the lower compare is strict)" \
    'if 100 * adv >= 20 * size && 100 * adv <= 35 * size { return 1 }' \
    'if 100 * adv > 20 * size && 100 * adv <= 35 * size { return 1 }'
mutate "$F_FCHECK" "F3j [H5.7-self] the space upper compare is strict" \
    'if 100 * adv >= 20 * size && 100 * adv <= 35 * size { return 1 }' \
    'if 100 * adv >= 20 * size && 100 * adv < 35 * size { return 1 }'
mutate "$F_FCHECK" "F3k [H5.7-self] an advance of 0 passes" \
    '    if adv >= 1 && 2 * adv <= 3 * size { return 1 }' \
    '    if adv >= 0 && 2 * adv <= 3 * size { return 1 }'
mutate "$F_FCHECK" "F3l [H5.7-self] an advance of exactly 1.5 em fails (the upper compare is strict)" \
    '    if adv >= 1 && 2 * adv <= 3 * size { return 1 }' \
    '    if adv >= 1 && 2 * adv < 3 * size { return 1 }'
mutate "$F_FCHECK" "F3m [H5.7-self] the digit rule ignores the last digit" \
    '        if fc_dgv(i) != fc_dgv(0) { return 0 }' \
    '        if fc_dgv(i) != fc_dgv(0) && i != 9 { return 0 }'
mutate "$F_FCHECK" "F3n [H5.7-neg] the digit rule does not demand all ten digits" \
    '    if have == 10 && fc_m57_equal10() != 0 { fc_begin("H5.7", 1) } else { fc_begin("H5.7", 0) }' \
    '    if fc_m57_equal10() != 0 { fc_begin("H5.7", 1) } else { fc_begin("H5.7", 0) }'
mutate "$F_FCHECK" "F3o [H5.7-neg] a missing space is not reported" \
    '    if sok != 0 { fc_begin("H5.7", 1) } else { fc_begin("H5.7", 0) }' \
    '    if sok != 0 || sp == 0 { fc_begin("H5.7", 1) } else { fc_begin("H5.7", 0) }'
mutate "$F_FCHECK" "F3q [H5.7-neg] the space is looked up at U+0021, not U+0020 (the real space is never judged)" \
    '    uint64 sp = fc_find(b, 0x20)' \
    '    uint64 sp = fc_find(b, 0x21)'
mutate "$F_FCHECK" "F3q2 [H5.7-neg] the space is looked up at U+002E" \
    '    uint64 sp = fc_find(b, 0x20)' \
    '    uint64 sp = fc_find(b, 0x2E)'
mutate "$F_FCHECK" "F3q3 [H5.7-neg] the space is looked up at U+0027" \
    '    uint64 sp = fc_find(b, 0x20)' \
    '    uint64 sp = fc_find(b, 0x27)'
mutate "$F_FCHECK" "F3r [H5.8] H5.8 reads the 32 px blob at every size (the pinned line carries ascent and descent)" \
    '    uint64 b = fc_blob(size)
    uint64 checked = fc_m58_run(b, size, 1)' \
    '    uint64 b = fc_blob(32)
    uint64 checked = fc_m58_run(b, size, 1)'
mutate "$F_FCHECK" "F3r2 [H5.8] H5.8 reads the 16 px blob at every size" \
    '    uint64 b = fc_blob(size)
    uint64 checked = fc_m58_run(b, size, 1)' \
    '    uint64 b = fc_blob(16)
    uint64 checked = fc_m58_run(b, size, 1)'
mutate "$F_FCHECK" "F3s [H5.7] the advance loop exempts a record again (U+0021 skipped): the count falls to 97" \
    '        uint64 q = fc_rec(b, i)
        checked = checked + 1' \
    '        uint64 q = fc_rec(b, i)
        if fc_u32(q) == 0x21 { i = i + 1 }
        q = fc_rec(b, i)
        checked = checked + 1'
mutate "$F_FCHECK" "F3p [H5.7] the advance loop stops one record early (only the pinned detail count sees it)" \
    '    while i < n {
        uint64 q = fc_rec(b, i)' \
    '    while i + 1 < n {
        uint64 q = fc_rec(b, i)'
echo "=== F4: Latin letters and the mark parts; H5.6 a precomposed letter uses its base ==="
mutate "$F_SEED" "43 [H5.6] A-acute carries a copy of A's strokes instead of using U+0041" \
    'glyph U+00C1 adv 660           # Á
  use U+0041
  use acute.cap' \
    'glyph U+00C1 adv 660           # Á
  stroke M 80 0 L 330 700 L 580 0
  stroke M 162 230 L 498 230
  use acute.cap'
mutate "$F_SEED" "F4o [H5.4] the dotless i stem leans (its sampled stem line is no longer the canonical profile)" \
    '  stroke M 130 0 L 130 500
end' \
    '  stroke M 130 0 L 160 500
end'
mutate "$F_SEED" "F4q [H5.6] the dotted i is used under the grave of i-grave (the base is the dotless U+0131)" \
    'glyph U+00EC adv 260           # ì
  use U+0131' \
    'glyph U+00EC adv 260           # ì
  use U+0069'
mutate "$F_FCHECK" "F4a [H5.6-neg] the dy is not compared to 0 (a dy of 7 passes)" \
    '                if load8(t + n - 1) != 48 { same = 0 }' \
    '                if load8(t + n - 1) == 77 { same = 0 }'
mutate "$F_FCHECK" "F4b [H5.6-neg] the dy may have several digits (a dy of 10 passes)" \
    '                if c != n - 1 { same = 0 }' \
    '                if c == 77 { same = 0 }'
mutate "$F_FCHECK" "F4c [H5.6-neg] the base need only be a prefix of the token" \
    '                if load8(t + bl) != 64 { same = 0 }' \
    '                if load8(t + bl) == 77 { same = 0 }'
mutate "$F_FCHECK" "F4t [H5.6-neg] an alias line for a table letter passes" \
    '            fc_begin("H5.6", 0)
            fc_cp(cp)
            fc_s(" is an alias; a precomposed letter must use its base")' \
    '            fc_begin("H5.6", 1)
            fc_cp(cp)
            fc_s(" is an alias; a precomposed letter must use its base")'
mutate "$F_FCHECK" "F4e [H5.6] the table names the dotted i for U+00ED" \
    '00ED=0131' \
    '00ED=0069'
mutate "$F_FCHECK" "F4f [H5.6] the table drops its first entry (182 lines, not 183)" \
    '"0069=stem.i ' \
    '"'
mutate "$F_FCHECK" "F4r [H5.6] the table lists U+00E0 twice and U+00E1 never (the count stays 183)" \
    '00E1=0061' \
    '00E0=0061'
mutate "$F_SEED" "F4s [H5.6] j carries its own copy of the stem instead of using stem.j" \
    'glyph U+006A adv 280           # j
  use stem.j' \
    'glyph U+006A adv 280           # j
  stroke M 150 500 L 150 -90 Q 150 -205 50 -205'
mutate "$F_FCHECK" "F4g [H5.6-neg] a cp followed by another digit still finds the line" \
    '            if d == cp && (e == 32 || e == 10 || e == 0) { return p }' \
    '            if d == cp { return p }'
mutate "$F_FCHECK" "F4h [H5.6-neg] the use search runs past the end of the line" \
    '    while load8(p + i) != 10 && load8(p + i) != 0 {
        if load8(p + i) == 32 {' \
    '    while load8(p + i) != 0 {
        if load8(p + i) == 32 {'
mutate "$F_FCHECK" "F4i [H5.6] U+0135 names U+006A, whose dot would stay under the circumflex" \
    '0135=stem.j' \
    '0135=006A'
mutate "$F_FCHECK" "F4j [H5.6] a capital hex digit F reads as 0 (the table cp U+00CF is not found)" \
    '    if c >= 65 && c <= 70 { return c - 55 }' \
    '    if c >= 65 && c <= 69 { return c - 55 }'
mutate "$F_FCHECK" "F4k [H5.6-neg] no argument is not refused (it reads argv[2])" \
    '        if cli_argc < 3 {' \
    '        if cli_argc < 2 {'
mutate "$F_FCHECK" "F4l [H5.6-neg] a file that cannot be opened is not refused" \
    '    if fd > 0xFFFFFFFFFFFFF000 {
        fc_err("font_check: cannot open the refs file\n")' \
    '    if fd == 77 {
        fc_err("font_check: cannot open the refs file\n")'
echo "=== F5: monotonic Greek; H5.5 the Latin twins, H5.6 (Greek), H5.9 a tonos capital stands left ==="
mutate "$F_SEED" "40 [H5.5] Alpha is a copy of A's strokes with one point moved 10 units instead of an alias of A" \
    'glyph U+0391 = U+0041           # Α' \
    'glyph U+0391 adv 660           # Α
  stroke M 80 0 L 340 700 L 580 0
  stroke M 162 230 L 498 230
end'
mutate "$F_SEED" "46 [H5.9] the tonos of Alpha-tonos is used with dy @capdy (above the capital, not left of it)" \
    'glyph U+0386 adv 760            # Ά
  use tonos.cap dx 70' \
    'glyph U+0386 adv 760            # Ά
  use tonos.cap dx 70 dy @capdy'
mutate "$F_SEED" "F5a [H5.5] the Greek question mark is a copy of the semicolon with its comma shortened" \
    'glyph U+037E = U+003B           # the Greek question mark is the semicolon' \
    'glyph U+037E adv 280           # the Greek question mark
  dot 140 455
  stroke M 140 45 L 100 -150
end'
mutate "$F_SEED" "F5b [H5.6] alpha-tonos carries a copy of alpha's strokes instead of using U+03B1" \
    'glyph U+03AC adv 580            # ά
  use U+03B1' \
    'glyph U+03AC adv 580            # ά
  stroke M 275 500 C 375 500 455 388 455 250 C 455 112 375 0 275 0 C 175 0 95 112 95 250 C 95 388 175 500 275 500 Z
  stroke M 455 500 L 455 110 C 455 40 485 0 525 0'
mutate "$F_SEED" "F5c [H5.6] iota-dialytika-tonos is built on the dotless Latin i, not on iota" \
    'glyph U+0390 adv 330            # ΐ
  use U+03B9 dx 60' \
    'glyph U+0390 adv 330            # ΐ
  use U+0131 dx 60'
mutate "$F_SEED" "F5d [H5.6] Omega-tonos has no base: the capital's strokes are a copy of Omega's" \
    'glyph U+038F adv 820            # Ώ
  use tonos.cap dx 70
  use U+03A9 dx 100' \
    'glyph U+038F adv 820            # Ώ
  use tonos.cap dx 70
  stroke M 185 0 L 340 0 C 230 90 185 200 185 330 C 185 540 305 700 460 700 C 615 700 735 540 735 330 C 735 200 690 90 580 0 L 735 0'
mutate "$F_SEED" "F5z [H5.4] the middle bar of Xi is not horizontal (a run of the sampled column is no longer the canonical profile)" \
    '  stroke M 165 350 L 435 350
  stroke M 90 0 L 510 0' \
    '  stroke M 165 350 L 435 390
  stroke M 90 0 L 510 0'
mutate "$F_FCHECK" "F5f [H5.5-self] the alias comparison skips the bitmap bytes (the length is 0)" \
    '        uint64 n = ((w + 3) / 4) * h
        uint64 i = 0
        while i < n {
            if load8(pa + i) != load8(pb + i) { bits = bits | 2 }' \
    '        uint64 n = ((w + 3) / 4) * h * 0
        uint64 i = 0
        while i < n {
            if load8(pa + i) != load8(pb + i) { bits = bits | 2 }'
mutate "$F_FCHECK" "F5g [H5.5-self] the record fields are compared only up to the offset's low byte" \
    '    uint64 k = 4
    while k < 12 {
        if load8(ra + k) != load8(rb + k) { bits = bits | 1 }' \
    '    uint64 k = 4
    while k < 11 {
        if load8(ra + k) != load8(rb + k) { bits = bits | 1 }'
mutate "$F_FCHECK" "F5h [H5.5-self] the offset is not compared at all (fields up to the height only)" \
    '    uint64 k = 4
    while k < 12 {
        if load8(ra + k) != load8(rb + k) { bits = bits | 1 }' \
    '    uint64 k = 4
    while k < 10 {
        if load8(ra + k) != load8(rb + k) { bits = bits | 1 }'
mutate "$F_FCHECK" "F5i [H5.5-self] the advance is not compared (the fields start at the bearing)" \
    '    uint64 k = 4
    while k < 12 {
        if load8(ra + k) != load8(rb + k) { bits = bits | 1 }' \
    '    uint64 k = 6
    while k < 12 {
        if load8(ra + k) != load8(rb + k) { bits = bits | 1 }'
mutate "$F_FCHECK" "F5j [H5.5-self] the bitmap comparison stops one byte early" \
    '        while i < n {
            if load8(pa + i) != load8(pb + i) { bits = bits | 2 }' \
    '        while i + 1 < n {
            if load8(pa + i) != load8(pb + i) { bits = bits | 2 }'
mutate "$F_FCHECK" "F5k [H5.5-neg] the 16 px data is read at every size" \
    '    uint64 blob = fc_blob(size)
    uint64 ra = fc_find(blob, a)' \
    '    uint64 blob = fc_blob(16)
    uint64 ra = fc_find(blob, a)'
mutate "$F_FCHECK" "F5l [H5.5] only two sizes are checked (64 lines)" \
    'fn fc_aliases() {
    uint64 s = 0
    while s < 3 {' \
    'fn fc_aliases() {
    uint64 s = 0
    while s < 2 {'
mutate "$F_FCHECK" "F5m [H5.5] the last pair (omicron) is never reached" \
    '        uint64 tab = fc_alias_table()
        uint64 i = 0
        uint64 prev = 0
        while load8(tab + i) != 0 {' \
    '        uint64 tab = fc_alias_table()
        uint64 i = 0
        uint64 prev = 0
        while load8(tab + i + 9) != 0 {'
mutate "$F_FCHECK" "F5n [H5.5] the Greek question mark is paired with the colon" \
    '037E=003B' \
    '037E=003A'
mutate "$F_FCHECK" "F5o [H5.5-neg] a missing twin counts as equal" \
    '    uint64 bits = 3
    if ra != 0 && rb != 0 { bits = fc_alias_cmp(blob, ra, rb) }' \
    '    uint64 bits = 0
    if ra != 0 && rb != 0 { bits = fc_alias_cmp(blob, ra, rb) }'
mutate "$F_FCHECK" "F5p [H5.9-self] the slack is three pixels" \
    '    if tb <= thb + 1 { return 1 }' \
    '    if tb <= thb + 3 { return 1 }'
mutate "$F_FCHECK" "F5q [H5.9-self] the slack is none (level with H only)" \
    '    if tb <= thb + 1 { return 1 }' \
    '    if tb <= thb { return 1 }'
mutate "$F_FCHECK" "F5r [H5.9-neg] the capital's top is read unbiased" \
    '        t = fc_bias(fc_u8(r + 7))' \
    '        t = fc_u8(r + 7)'
mutate "$F_FCHECK" "F5s [H5.9-neg] a missing capital counts as good" \
    '    uint64 good = 0
    uint64 t = 0
    uint64 th = 0' \
    '    uint64 good = 1
    uint64 t = 0
    uint64 th = 0'
mutate "$F_FCHECK" "F5t [H5.9-neg] the 16 px data is read at every size" \
    '    uint64 blob = fc_blob(size)
    uint64 r = fc_find(blob, cp)
    uint64 rh = fc_find(blob, 0x48)' \
    '    uint64 blob = fc_blob(16)
    uint64 r = fc_find(blob, cp)
    uint64 rh = fc_find(blob, 0x48)'
mutate "$F_FCHECK" "F5v [H5.9,H5.9-left] the capital table stops before Omega-tonos (18 lines)" \
    ' 038F=03A9"' \
    '"'
mutate "$F_FCHECK" "F5w [H5.6] the table names epsilon for alpha-tonos" \
    '03AC=03B1' \
    '03AC=03B5'
mutate "$F_FCHECK" "F5x [H5.6,H5.6-neg] the table's entry for omega-tonos is missing (207 lines)" \
    ' 03CE=03C9 ' \
    ' '
mutate "$F_FCHECK" "F5y [H5.6] the table lists U+03AF twice and U+03B0 never (the count stays 207)" \
    '03B0=03C5' \
    '03AF=03B9'
echo "=== F5 fix round 1: the pair and capital tables are sets; one tonos source; the tonos stands left ==="
mutate "$F_FCHECK" "F5aa [H5.5] the pair table lists U+039D twice and U+039C never (the count stays 108 lines a size)" \
    '039C=004D 039D=004E' \
    '039D=004E 039D=004E'
mutate "$F_FCHECK" "F5ab [H5.9,H5.9-left] the capital table lists U+038E twice and U+038F never (the count stays 21)" \
    '038E=03A5 038F=03A9"' \
    '038E=03A5 038E=03A5"'
mutate "$F_FCHECK" "F5ac [H5.5] the pair table ends with omicron twice, so U+03A7/X is dropped" \
    '03A7=0058 03BF=006F"' \
    '03BF=006F 03BF=006F"'
mutate "$F_FCHECK" "F5ad [H5.5] U+037E is out of order: Alpha comes before the question mark" \
    '037E=003B 0391=0041' \
    '0391=0041 037E=003B 0392=0042 0391=0041'
mutate "$F_SEED" "F5ae [H5.6-tonos] tonos.cap carries its own copy of the stroke instead of using tonos" \
    'part tonos.cap
  use tonos dy -60' \
    'part tonos.cap
  stroke M -20 590 L 20 700'
mutate "$F_SEED" "F5af [H5.6-tonos] dialytikatonos carries its own copy of the stroke" \
    '  dot 100 640
  use tonos dy 140' \
    '  dot 100 640
  stroke M -20 790 L 20 900'
mutate "$F_SEED" "F5ag [H5.9-left] the tonos of Alpha-tonos stands over A's apex (inside the letter), not to its left" \
    'glyph U+0386 adv 760            # Ά
  use tonos.cap dx 70' \
    'glyph U+0386 adv 760            # Ά
  use tonos.cap dx 430'
mutate "$F_FCHECK" "F5ah [H5.9-left-self] the tonos width is computed from 100 units (1, 2, 3 px)" \
    'fn fc_cl_min(uint64 size) -> uint64 { return (130 * size) / 1000 }' \
    'fn fc_cl_min(uint64 size) -> uint64 { return (100 * size) / 1000 }'
mutate "$F_FCHECK" "F5ai [H5.9-left-self] rule L allows two pixels of slack, not one" \
    '    if bc + minw <= bb + dxp + 1 { return 1 }' \
    '    if bc + minw <= bb + dxp + 2 { return 1 }'
mutate "$F_FCHECK" "F5aq [H5.9-left-self] rule R allows two pixels of slack, not one" \
    '    if bc + wc <= bb + wb + dxp + 1 { return 1 }' \
    '    if bc + wc <= bb + wb + dxp + 2 { return 1 }'
mutate "$F_SEED" "F5al [H5.9-left] the tonos of Alpha-tonos stands on the RIGHT of A (dx 690, the base at dx 0)" \
    'glyph U+0386 adv 760            # Ά
  use tonos.cap dx 70
  use U+0391 dx 100' \
    'glyph U+0386 adv 760            # Ά
  use U+0391
  use tonos.cap dx 690'
mutate "$F_SEED" "F5am [H5.9-left] the tonos on the right and the advance widened to 900 (trailing space)" \
    'glyph U+0386 adv 760            # Ά
  use tonos.cap dx 70
  use U+0391 dx 100' \
    'glyph U+0386 adv 900            # Ά
  use U+0391 dx 100
  use tonos.cap dx 790'
mutate "$F_FCHECK" "F5an [H5.9-left-self] rule R is always true" \
    '    if bc + wc <= bb + wb + dxp + 1 { return 1 }
    return 0' \
    '    return 1'
mutate "$F_FCHECK" "F5ao [H5.9-left-self] the dx is read as 0 from every refs line" \
    '                if nd == 0 || load8(d) != 44 { return 0xFFFFFFFF }
                return v' \
    '                if nd == 0 || load8(d) != 44 { return 0xFFFFFFFF }
                return 0'
mutate "$F_FCHECK" "F5ap [H5.9-left-self] an empty dx (no digits) is read as 0" \
    '                if nd == 0 || load8(d) != 44 { return 0xFFFFFFFF }' \
    '                if load8(d) != 44 { return 0xFFFFFFFF }'
mutate "$F_FCHECK" "F5as [H5.9-left-self] a dx need not be followed by a comma" \
    '                if nd == 0 || load8(d) != 44 { return 0xFFFFFFFF }' \
    '                if nd == 0 { return 0xFFFFFFFF }'
mutate "$F_FCHECK" "F5ar [H5.9-left] the base's dx is not read: dx 0 for every capital" \
    '        dxp = fc_cl_dxp(dx, size)' \
    '        dxp = fc_cl_dxp(0, size)'
mutate "$F_FCHECK" "F5aj [H5.6,H5.6-neg] the table drops Theta (203 entries)" \
    ' 0398=004F' \
    ''
mutate "$F_FCHECK" "F5ak [H5.6] the table names the dotted-i-free base wrongly: Theta from Omicron's lowercase" \
    '0398=004F' \
    '0398=006F'
# -- SP1 Plan A Task T2: field, list, focus order (rows H2.3 H2.4 RF3 RF4 RF5, and H2.fill for the signed intersection)
mutate "$F_UI" "17 [H2.3] BS deletes one byte, not the codepoint before the cursor" \
    '            s = ui_f_prev(f, s)' \
    '            s = s - 1'
mutate "$F_UI" "P13 [H2.4] a list scrolls above its first row (no clamp at the top)" \
    'if signed_lt(o, 0) { o = 0 }' \
    'if signed_lt(o, 0) { o = o }'
mutate "$F_UI" "P14 [RF3] an up with no press held counts as a click on whatever is under it" \
    '    uint64 p = load64(ctx + UC_PRESS)
    if p == 0 { return 0 }
    store64(ctx + UC_PRESS, 0)
    uint64 pk' \
    '    uint64 p = load64(ctx + UC_PRESS)
    if p == 0 { p = ui_hit(load64(ctx + UC_ROOT), x, y) }
    if p == 0 { return 0 }
    store64(ctx + UC_PRESS, 0)
    uint64 pk'
mutate "$F_UI" "P15 [RF4] a codepoint step takes any byte at or above 0x80 as one byte (a valid pair is split)" \
    '    return utf8_next(load64(f + UW_TEXT) + pos, len - pos, load64(f + UW_CTX) + UC_SCR)' \
    '    if load8(load64(f + UW_TEXT) + pos) >= 0x80 { return 1 }
    return utf8_next(load64(f + UW_TEXT) + pos, len - pos, load64(f + UW_CTX) + UC_SCR)'
mutate "$F_UI" "P16 [RF5] the list clamp has no max(0, ...): items - rows wraps for an underfull list" \
    '    if n > rows { return n - rows }
    return 0' \
    '    return n - rows'
mutate "$F_UI" "P34 [RF3] UI_PF_TEXT is never set" \
    'if f != 0 && load64(f + UW_KIND) == UI_K_FIELD { flags = 1 }' \
    'if f != 0 && load64(f + UW_KIND) == UI_K_FIELD { flags = 0 }'
mutate "$F_UI" "P35 [H2.3] TAB does not wrap from the last focusable to the first" \
    '    if want > total { want = 1 }' \
    '    if want > total { want = want }'
mutate "$F_UI" "T2a [H2.3] shift+RIGHT does not extend the selection" \
    'ui_f_move(f, cur + ui_f_step(f, cur), ext)' \
    'ui_f_move(f, cur + ui_f_step(f, cur), 0)'
mutate "$F_UI" "T2a2 [H2.3] shift+LEFT does not extend the selection" \
    'ui_f_move(f, ui_f_prev(f, cur), ext)' \
    'ui_f_move(f, ui_f_prev(f, cur), 0)'
mutate "$F_UI" "T2b [H2.3] a plain RIGHT extends and a shifted one does not" \
    'ui_f_move(f, cur + ui_f_step(f, cur), ext)' \
    'ui_f_move(f, cur + ui_f_step(f, cur), ext ^ 1)'
mutate "$F_UI" "T2c [H2.3] HOME does not move the cursor" \
    'if key == UI_KEY_HOME { ui_f_move(f, 0, ext) }' \
    'if key == UI_KEY_HOME { ui_f_move(f, cur, 0) }'
mutate "$F_UI" "T2d [H2.3] END goes to 0" \
    'if key == UI_KEY_END { ui_f_move(f, load64(f + UW_FLEN), ext) }' \
    'if key == UI_KEY_END { ui_f_move(f, 0, 0) }'
mutate "$F_UI" "T2e [H2.3] BS and DEL delete a codepoint even when there is a selection" \
    '    if s == e {
        if fwd != 0 {' \
    '    if 1 == 1 {
        if fwd != 0 {'
mutate "$F_UI" "T2f [H2.3] BS deletes forward and DEL backward" \
    '        if fwd != 0 {
            e = s + ui_f_step(f, s)' \
    '        if fwd == 0 {
            e = s + ui_f_step(f, s)'
mutate "$F_UI" "T2g [H2.3] ENTER returns nothing" \
    '
    if key == UI_KEY_ENTER { return f }' \
    '
    if key == UI_KEY_ENTER { return 0 }'
mutate "$F_UI" "T2h [H2.3] EV_TEXT does not replace the selection" \
    'if ui_f_splice(f, s, ui_f_hi(f), src, n) == 0 { return }' \
    'if ui_f_splice(f, s, s, src, n) == 0 { return }'
mutate "$F_UI" "T2i [H2.3] an EV_TEXT with a count of 0 inserts" \
    'a >= 1 && a <= 4 { ui_f_edit' \
    'a <= 4 { ui_f_edit'
mutate "$F_UI" "T2i2 [H2.3] an EV_TEXT with a count above 4 inserts" \
    'a >= 1 && a <= 4 { ui_f_edit' \
    'a >= 1 && a <= 8 { ui_f_edit'
mutate "$F_UI" "T2j [H2.3] the overlap-safe copy always copies forward (an insert in the middle smears the tail)" \
    '    if dst < src {
        while i < n {' \
    '    if dst < src + 1000000 {
        while i < n {'
mutate "$F_UI" "T2j2 [H2.3] the overlap-safe copy always copies backward (a delete in the middle smears the tail)" \
    '    if dst < src {
        while i < n {' \
    '    if dst > src + 1000000 {
        while i < n {'
mutate "$F_UI" "T2k [H2.3] a growth drops the text before the edit" \
    '        memcpy(nb, buf, s)' \
    '        memcpy(nb, buf, 0)'
mutate "$F_UI" "T2l [H2.3] a growth drops the text after the edit" \
    '        memcpy(nb + s + n, buf + e, len - e)' \
    '        memcpy(nb + s + n, buf + e, 0)'
mutate "$F_UI" "T2m [H2.3] a growth adds 16 bytes instead of doubling" \
    '        while newlen + 1 > nc { nc = nc * 2 }' \
    '        while newlen + 1 > nc { nc = nc + 16 }'
mutate "$F_UI" "T2n [H2.3] a growth leaks the buffer it replaced" \
    '        dealloc(buf)
        store64(f + UW_TEXT, nb)' \
    '        store64(f + UW_TEXT, nb)'
mutate "$F_UI" "T2n2 [H2.3] a refused growth is not checked (the copy goes to address 0) (killed by a crash, not by an assertion)" \
    '        if nb == 0 { return 0 }
        memcpy(nb, buf, s)' \
    '        memcpy(nb, buf, s)'
mutate "$F_UI" "T2p [H2.3] an edit that fits does not re-terminate the text" \
    '        ui_mmove(buf + s, src, n)
        store8(buf + newlen, 0)' \
    '        ui_mmove(buf + s, src, n)'
mutate "$F_UI" "T2q [RF4] the buffer is full one byte late: the NUL lands past the allocation" \
    '    if newlen + 1 > cap {' \
    '    if newlen > cap {'
mutate "$F_UI" "T2s [H2.3] ui_field_set leaves the cursor at 0" \
    '        store64(f + UW_FSCR, 0)
        ui_f_move(f, n, 0)' \
    '        store64(f + UW_FSCR, 0)
        ui_f_move(f, 0, 0)'
mutate "$F_UI" "T2t [H2.3] a field in a row takes width_em * unit, not * body" \
    'return load64(w + UW_FEM) * load64(load64(w + UW_CTX) + UC_BODY)' \
    'return load64(w + UW_FEM) * load64(load64(w + UW_CTX) + UC_UNIT)'
mutate "$F_UI" "T2u [H2.3] a tap picks the boundary to its left, never the nearer one" \
    '        if 2 * rel < w + w2 { return b }' \
    '        if rel < w2 { return b }'
mutate "$F_UI" "T2v [H2.3] a tap past the end puts the cursor at 0" \
    '        w = w2
    }
    return len
}' \
    '        w = w2
    }
    return 0
}'
mutate "$F_UI" "T2w [H2.3] a tap left of the text only catches x == the text origin (a negative offset wraps to the end)" \
    '    if signed_le(rel, 0) { return 0 }' \
    '    if rel == 0 { return 0 }'
mutate "$F_UI" "T2x [H2.3] a drag moves the anchor with the cursor: nothing is selected" \
    'if pk == UI_K_FIELD { ui_f_move(p, ui_f_at(p, x), 1) }' \
    'if pk == UI_K_FIELD { ui_f_move(p, ui_f_at(p, x), 0) }'
mutate "$F_UI" "T2y [H2.3,H2.4] a pointer move drags with no button held" \
    'if (a & 1) != 0 { ui_motion(ctx, x, y) }' \
    'ui_motion(ctx, x, y)'
mutate "$F_UI" "T2z [H2.3] the press is not released by an up: a later move still drags" \
    '    store64(ctx + UC_PRESS, 0)
    uint64 pk = load64(p + UW_KIND)' \
    '    uint64 pk = load64(p + UW_KIND)'
mutate "$F_UI" "S1 [H2.3] an event x is not sign-extended (a drag left of the surface goes to the far right)" \
    'uint64 x = ui_sx(load32(ev + 8))' \
    'uint64 x = load32(ev + 8)'
mutate "$F_UI" "S2 [H2.4] an event y is not sign-extended (a drag above the surface scrolls nothing)" \
    'uint64 y = ui_sx(load32(ev + 12))' \
    'uint64 y = load32(ev + 12)'
mutate "$F_UI" "S3 [H2.4] a wheel count is not sign-extended (-5 scrolls to the end)" \
    'load64(wl + UW_LOFF) + ui_sx(a)' \
    'load64(wl + UW_LOFF) + a'
mutate "$F_UI" "S4 [H2.4] a wheel scrolls the wrong way" \
    'load64(wl + UW_LOFF) + ui_sx(a)' \
    'load64(wl + UW_LOFF) - ui_sx(a)'
mutate "$F_UI" "S5 [H2.3] the mods of a key are not read (shift never extends)" \
    'return ui_key(ctx, a, load16(ev + 2))' \
    'return ui_key(ctx, a, 0)'
mutate "$F_UI" "S6 [H2.3] EV_TEXT reads its bytes from the wrong offset" \
    'ui_f_edit(tf, ev + 24, a)' \
    'ui_f_edit(tf, ev + 25, a)'
mutate "$F_UI" "F1 [H2.3] a focus change does not repaint the widget that lost it" \
    '    if old != 0 { ui_invalidate(old) }' \
    '    if old != 0 { old = old }'
mutate "$F_UI" "F2 [H2.3] a focus change does not repaint the widget that gained it" \
    '    if w != 0 { ui_invalidate(w) }' \
    '    if w != 0 { w = w }'
mutate "$F_UI" "F3 [H2.3] a label is focusable" \
    '    if k == UI_K_BUTTON || k == UI_K_FIELD || k == UI_K_LIST { return 1 }' \
    '    if k == UI_K_BUTTON || k == UI_K_FIELD || k == UI_K_LIST || k == UI_K_LABEL { return 1 }'
mutate "$F_UI" "F5 [H2.3] TAB from no focus skips the first focusable" \
    '    uint64 want = load64(ctx + UC_SCAN_CUR) + 1' \
    '    uint64 want = load64(ctx + UC_SCAN_CUR) + 2'
mutate "$F_UI" "F6 [H2.3] a click does not move the focus" \
    '            ui_focus_set(ctx, h)
            store64(ctx + UC_PRESS, h)' \
    '            store64(ctx + UC_PRESS, h)'
mutate "$F_UI" "F7 [H2.3,H2.4] the focus ring is never drawn" \
    'if load64(ctx + UC_FOCUS) == w && kind != UI_K_LABEL { ui_ring(ctx, x, y, wd, ht) }' \
    'if load64(ctx + UC_FOCUS) == w && kind == 99 { ui_ring(ctx, x, y, wd, ht) }'
mutate "$F_UI" "F7a [H2.3] the ring has no top edge" \
    '    ui_fill(ctx, x, y, w, t, UI_C_FOCUS)' \
    '    ui_fill(ctx, x, y, 0, t, UI_C_FOCUS)'
mutate "$F_UI" "F7b [H2.3] the ring has no bottom edge" \
    '    ui_fill(ctx, x, y + h - t, w, t, UI_C_FOCUS)' \
    '    ui_fill(ctx, x, y + h, w, t, UI_C_FOCUS)'
mutate "$F_UI" "F7c [H2.3] the ring has no left edge" \
    '    ui_fill(ctx, x, y, t, h, UI_C_FOCUS)' \
    '    ui_fill(ctx, x, y, 0, h, UI_C_FOCUS)'
mutate "$F_UI" "F7d [H2.3] the ring has no right edge" \
    '    ui_fill(ctx, x + w - t, y, t, h, UI_C_FOCUS)' \
    '    ui_fill(ctx, x + w, y, t, h, UI_C_FOCUS)'
mutate "$F_UI" "E1 [H2.3,H2.4] a field or list hit starts one pixel early at its left" \
    'if x >= wx && x < wx + load64(w + UW_W)' \
    'if x + 1 >= wx && x < wx + load64(w + UW_W)'
mutate "$F_UI" "E2 [H2.3,H2.4] a field or list hit includes its right edge" \
    'x < wx + load64(w + UW_W) && y >= wy' \
    'x <= wx + load64(w + UW_W) && y >= wy'
mutate "$F_UI" "E3 [H2.3,H2.4] a field or list hit starts one pixel early at its top" \
    '&& y >= wy && y < wy + load64(w + UW_H)' \
    '&& y + 1 >= wy && y < wy + load64(w + UW_H)'
mutate "$F_UI" "E4 [H2.3,H2.4] a field or list hit includes its bottom edge" \
    'y < wy + load64(w + UW_H) { return 1 }' \
    'y <= wy + load64(w + UW_H) { return 1 }'
mutate "$F_UI" "E5 [H2.3,H2.4] a field or list hit misses its first pixel" \
    'if x >= wx && x < wx + load64(w + UW_W)' \
    'if x > wx && x < wx + load64(w + UW_W)'
mutate "$F_UI" "E6 [H2.4] a list cannot be hit" \
    'if load64(w + UW_KIND) == UI_K_FIELD || load64(w + UW_KIND) == UI_K_LIST {' \
    'if load64(w + UW_KIND) == UI_K_FIELD {'
mutate "$F_UI" "D1 [H2.3] a field is drawn on the window background" \
    'ui_fill(ctx, x, y, load64(f + UW_W), load64(f + UW_H), UI_C_VIEW)' \
    'ui_fill(ctx, x, y, load64(f + UW_W), load64(f + UW_H), UI_C_BG)'
mutate "$F_UI" "D2 [H2.3] the selected run is drawn on the plain background" \
    'text + s, e - s, UI_C_FG, UI_C_SEL)' \
    'text + s, e - s, UI_C_FG, UI_C_VIEW)'
mutate "$F_UI" "D3 [H2.3] the caret is not drawn" \
    'ty, ui_thick(ctx), ui_text_h(body), UI_C_FG)' \
    'ty, 0, ui_text_h(body), UI_C_FG)'
mutate "$F_UI" "D3b [H2.3] the caret is drawn whether or not the field has focus" \
    '    if load64(ctx + UC_FOCUS) == f {
        ui_fill(ctx, tx' \
    '    if 1 == 1 {
        ui_fill(ctx, tx'
mutate "$F_UI" "D3c [H2.3] the caret is two pixels wide" \
    'ty, ui_thick(ctx), ui_text_h(body), UI_C_FG)' \
    'ty, 2, ui_text_h(body), UI_C_FG)'
mutate "$F_UI" "D4a [H2.3] the text before the selection is not drawn" \
    '    cx = cx + ui_text_n(ctx, cx, ty, body, text, s, UI_C_FG, UI_C_VIEW)' \
    '    cx = cx + font_text_width(body, text, s)'
mutate "$F_UI" "D4b [H2.3] the text after the selection is not drawn" \
    '    ui_text_n(ctx, cx, ty, body, text + e, len - e, UI_C_FG, UI_C_VIEW)
' \
    '    cx = cx
'
mutate "$F_UI" "D4c [H2.3] the selected run does not advance the pen" \
    '    if e > s { cx = cx + ui_text_n(' \
    '    if e > s { ui_text_n('
mutate "$F_UI" "Sc1 [H2.3] the field never scrolls to the caret" \
    '    if cpx + t > scr + avail { scr = cpx + t - avail }' \
    '    if cpx + t > scr + avail { scr = scr }'
mutate "$F_UI" "Sc2 [H2.3] the field does not scroll back left to the caret" \
    '    if cpx < scr { scr = cpx }' \
    '    if cpx < scr { scr = scr }'
mutate "$F_UI" "Sc3 [H2.3] the field scrolls past the end of its text" \
    '    if scr > maxs { scr = maxs }' \
    '    if scr > maxs { scr = scr }'
mutate "$F_UI" "Sc4 [H2.3] the furthest scroll is always 0" \
    '    if tw + t > avail { maxs = tw + t - avail }' \
    '    if tw + t > avail { maxs = 0 }'
mutate "$F_UI" "Sc5 [H2.3] a tap ignores the scroll" \
    '    uint64 rel = x + load64(f + UW_FSCR) - (load64(f + UW_X) + load64(ctx + UC_UNIT))' \
    '    uint64 rel = x - (load64(f + UW_X) + load64(ctx + UC_UNIT))'
mutate "$F_UI" "L3 [H2.4] a list drag scrolls the wrong way" \
    '    uint64 d = load64(l + UW_PY) - y' \
    '    uint64 d = y - load64(l + UW_PY)'
mutate "$F_UI" "L4 [H2.4] a list drag divides by the unit, not the row height" \
    'ui_sdiv(d, ui_l_rowh(l))' \
    'ui_sdiv(d, load64(load64(l + UW_CTX) + UC_UNIT))'
mutate "$F_UI" "L5 [H2.4] a list drag ignores the offset the press found" \
    'load64(l + UW_POFF) + ui_sdiv(' \
    '0 + ui_sdiv('
mutate "$F_UI" "L6 [H2.4] a signed division of a negative count is unsigned" \
    '    if signed_lt(a, 0) { return 0 - ((0 - a) / b) }
    return a / b' \
    '    return a / b'
mutate "$F_UI" "L7 [H2.4] a drag rounds a part of a row up" \
    '    return a / b
}

fn ui_in' \
    '    return (a + b - 1) / b
}

fn ui_in'
mutate "$F_UI" "L8 [H2.4] a touch move does not drag" \
    'if kind == UI_EV_TOUCH_MOVE {' \
    'if kind == 9998 {'
mutate "$F_UI" "L9 [H2.4] a list press does not remember x (every release counts as a long slide)" \
    '                store64(h + UW_PX, x)' \
    '                store64(h + UW_PX, 0)'
mutate "$F_UI" "L10 [H2.4] a click may move a whole unit sideways and still select" \
    'if ui_sdist(x, load64(l + UW_PX)) >= unit ||' \
    'if ui_sdist(x, load64(l + UW_PX)) > unit ||'
mutate "$F_UI" "L11 [H2.4] a click may move a whole unit vertically and still select" \
    'ui_sdist(y, load64(l + UW_PY)) >= unit { return 0 }' \
    'ui_sdist(y, load64(l + UW_PY)) > unit { return 0 }'
mutate "$F_UI" "L12 [H2.4] a press and release in different rows still select" \
    '    if (load64(l + UW_PY) - ly) / rh != row { return 0 }' \
    '    if 0 == 1 { return 0 }'
mutate "$F_UI" "L13 [RF5] a click below the last item selects it anyway" \
    '    if idx >= load64(l + UW_LN) { return 0 }' \
    '    if idx >= 100000 { return 0 }'
mutate "$F_UI" "L14 [H2.4] drawing ignores the list offset" \
    'load64(items + (off + i) * 8)' \
    'load64(items + i * 8)'
mutate "$F_UI" "L15 [H2.4] the selected row is found without the offset" \
    '        if off + i == load64(l + UW_LSEL) {' \
    '        if i == load64(l + UW_LSEL) {'
mutate "$F_UI" "L16 [H2.4] the selected row is not filled across" \
    '            ui_fill(ctx, x, ry, wd, rh, bg)' \
    '            ui_fill(ctx, x, ry, 0, rh, bg)'
mutate "$F_UI" "L17 [H2.4] a drag does not scroll the list" \
    '        ui_l_drag(p, y)
' \
    ''
mutate "$F_UI" "L18 [H2.4] a list release is never an activation" \
    'if pk == UI_K_LIST { return ui_l_release(p, x, y) }' \
    'if pk == UI_K_LIST { ui_l_release(p, x, y) }'
mutate "$F_UI" "L19 [H2.4] a click selects but leaves the list unrepainted" \
    '    store64(l + UW_LSEL, idx)
    ui_invalidate(l)
    return l' \
    '    store64(l + UW_LSEL, idx)
    return l'
mutate "$F_UI" "L20 [H2.4] the first visible row is not remembered by a scroll" \
    '        store64(l + UW_LOFF, o)
        ui_invalidate(l)' \
    '        ui_invalidate(l)'
mutate "$F_UI" "I1 [H2.fill] a widget above the surface: the widget/dirty intersection is unsigned at the top (killed by a crash: the wrapped fill faults, so every row says did not finish)" \
    '    if signed_lt(cy0, qy0) { cy0 = qy0 }' \
    '    if cy0 < qy0 { cy0 = qy0 }'
mutate "$F_UI" "I2 [H2.fill] a widget left of the surface: the widget/dirty intersection is unsigned at the left" \
    '    if signed_lt(cx0, qx0) { cx0 = qx0 }' \
    '    if cx0 < qx0 { cx0 = qx0 }'
mutate "$F_UI" "I1b [H2.fill] a widget above the surface is skipped" \
    '    if signed_lt(cy0, qy0) { cy0 = qy0 }' \
    '    if signed_lt(cy0, qy0) { cy0 = cy1 }'
mutate "$F_UI" "I2b [H2.fill] a widget left of the surface is skipped" \
    '    if signed_lt(cx0, qx0) { cx0 = qx0 }' \
    '    if signed_lt(cx0, qx0) { cx0 = cx1 }'
mutate "$F_UI" "O1 [RF3] an EV_OVERFLOW drops the rest of its batch" \
    '    uint64 kind = load16(ev)
    uint64 x = ui_sx(' \
    '    uint64 kind = load16(ev)
    if kind == 12 { store64(ctx + UC_EVI, load64(ctx + UC_EVN)) }
    uint64 x = ui_sx('
mutate "$F_UI" "F8 [H2.3] ENTER on a focused button returns nothing" \
    '        if key == UI_KEY_ENTER { return f }
        return 0
    }
    if fk == UI_K_LIST' \
    '        return 0
    }
    if fk == UI_K_LIST'
mutate "$F_UI" "KB2 [H2.3] any text (not only SPACE) presses a focused button" \
    'a == 1 && load8(ev + 24) == 32 { return tf }' \
    'a == 1 { return tf }'
mutate "$F_UI" "KB2b [H2.3] SPACE does not press a focused button" \
    'a == 1 && load8(ev + 24) == 32 { return tf }' \
    'a == 1 && load8(ev + 24) == 32 { return 0 }'
mutate "$F_UI" "KB3 [H2.3] DOWN with nothing selected picks row 1" \
    'ui_l_select(l, 0)' \
    'ui_l_select(l, 1)'
mutate "$F_UI" "KB4 [H2.3] DOWN runs past the last row" \
    'if sel + 1 < n { ui_l_select(l, sel + 1) }' \
    'if sel + 1 < n + 5 { ui_l_select(l, sel + 1) }'
mutate "$F_UI" "KB5 [H2.3] UP with nothing selected moves to the last possible row" \
    'if sel != UI_NONE && sel > 0 { ui_l_select(l, sel - 1) }' \
    'if sel > 0 { ui_l_select(l, sel - 1) }'
mutate "$F_UI" "KB6 [H2.3] UP at row 0 wraps" \
    'if sel != UI_NONE && sel > 0 { ui_l_select(l, sel - 1) }' \
    'if sel != UI_NONE { ui_l_select(l, sel - 1) }'
mutate "$F_UI" "KB7 [H2.3] UP never moves" \
    'if sel != UI_NONE && sel > 0 { ui_l_select(l, sel - 1) }' \
    'if sel != UI_NONE && sel > 99999 { ui_l_select(l, sel - 1) }'
mutate "$F_UI" "KB8 [H2.3] ENTER on a list with nothing selected returns the list" \
    'if key == UI_KEY_ENTER && sel != UI_NONE { return l }' \
    'if key == UI_KEY_ENTER { return l }'
mutate "$F_UI" "KB9 [H2.3] ENTER on a list returns nothing" \
    'if key == UI_KEY_ENTER && sel != UI_NONE { return l }' \
    'if key == UI_KEY_ENTER && sel != UI_NONE { return 0 }'
mutate "$F_UI" "KB10 [H2.3] DOWN on an empty list selects row 0" \
    '    if n == 0 { return 0 }
    if key == UI_KEY_DOWN {' \
    '    if key == UI_KEY_DOWN {'
mutate "$F_UI" "KB11 [H2.3] a selection above the first visible row does not scroll up" \
    '    if i < load64(l + UW_LOFF) { ui_l_scroll_to(l, i) }' \
    '    if i < load64(l + UW_LOFF) { i = i }'
mutate "$F_UI" "KB12 [H2.3] a selection below the last visible row does not scroll down" \
    '    if i >= load64(l + UW_LOFF) + load64(l + UW_LROWS) { ui_l_scroll_to(l, i + 1 - load64(l + UW_LROWS)) }' \
    '    if i >= load64(l + UW_LOFF) + load64(l + UW_LROWS) { i = i }'
mutate "$F_UI" "KB13 [H2.3] a selection below the view scrolls it to the top of the view" \
    'ui_l_scroll_to(l, i + 1 - load64(l + UW_LROWS))' \
    'ui_l_scroll_to(l, i)'
mutate "$F_UI" "KB14 [H2.3] a key selection does not repaint" \
    '    ui_invalidate(l)
}

// UP / DOWN move' \
    '}

// UP / DOWN move'
mutate "$F_UI" "KB15 [H2.3] Shift+TAB goes forward" \
    '    if back != 0 {' \
    '    if 0 != 0 {'
mutate "$F_UI" "KB16 [H2.3] Shift+TAB from the first does not wrap" \
    'if load64(ctx + UC_SCAN_CUR) <= 1 { want = total }' \
    'if load64(ctx + UC_SCAN_CUR) <= 0 { want = total }'
mutate "$F_UI" "KB17 [H2.3] the mods of TAB are not read" \
    'ui_focus_move(ctx, mods & 1)' \
    'ui_focus_move(ctx, 0)'
mutate "$F_UI" "KB18 [H2.3] Shift+TAB skips one" \
    'want = load64(ctx + UC_SCAN_CUR) - 1
' \
    'want = load64(ctx + UC_SCAN_CUR) - 2
'
mutate "$F_UI" "Tn1 [H2.3] the tab walk does not enter containers below the root" \
    '    uint64 c = load64(w + UW_FIRST)
    while c != 0 {
        ui_fscan(ctx, c, pick)' \
    '    uint64 c = load64(w + UW_FIRST)
    if load64(w + UW_PARENT) != 0 { c = 0 }
    while c != 0 {
        ui_fscan(ctx, c, pick)'
mutate "$F_UI" "Sk1 [H2.3] Shift+HOME does not extend" \
    'ui_f_move(f, 0, ext)' \
    'ui_f_move(f, 0, 0)'
mutate "$F_UI" "Sk2 [H2.3] Shift+END does not extend" \
    'ui_f_move(f, load64(f + UW_FLEN), ext)' \
    'ui_f_move(f, load64(f + UW_FLEN), 0)'
mutate "$F_UI" "Sk3 [H2.3] a plain LEFT over a selection steps from the cursor" \
    '        if ext == 0 && lo != hi {
            ui_f_move(f, lo, 0)' \
    '        if 0 == 1 && lo != hi {
            ui_f_move(f, lo, 0)'
mutate "$F_UI" "Sk4 [H2.3] a plain RIGHT over a selection steps from the cursor" \
    '        if ext == 0 && lo != hi {
            ui_f_move(f, hi, 0)' \
    '        if 0 == 1 && lo != hi {
            ui_f_move(f, hi, 0)'
mutate "$F_UI" "Sk5 [H2.3] a plain LEFT over a selection goes to its end" \
    'ui_f_move(f, lo, 0)' \
    'ui_f_move(f, hi, 0)'
mutate "$F_UI" "Sk6 [H2.3] a plain RIGHT over a selection goes to its start" \
    'ui_f_move(f, hi, 0)' \
    'ui_f_move(f, lo, 0)'
mutate "$F_UI" "Tp1 [H2.3] a tap picks the boundary by a floored midpoint (an odd advance goes the wrong way)" \
    '        if 2 * rel < w + w2 { return b }' \
    '        if rel < (w + w2) / 2 { return b }'
mutate "$F_UI" "Tp2 [H2.3] a tap exactly halfway goes left" \
    '        if 2 * rel < w + w2 { return b }' \
    '        if 2 * rel <= w + w2 { return b }'
mutate "$F_UI" "CL1 [H2.3] a widget is clipped to the dirty rect alone, not to its own rect" \
    'ui_clip_set(ctx, cx0, cy0, cx1, cy1)' \
    'ui_clip_set(ctx, qx0, qy0, qx1, qy1)'
mutate "$F_UI" "CL2 [H2.3] a field draws its text over the whole field, pads included" \
    'ui_clip_set(ctx, nx0, s1, nx1, s3)' \
    'ui_clip_set(ctx, s0, s1, s2, s3)'
mutate "$F_UI" "CL3 [H2.3] the field text box has no right pad" \
    '    uint64 nx1 = x + load64(f + UW_W) - load64(ctx + UC_UNIT)' \
    '    uint64 nx1 = x + load64(f + UW_W)'
mutate "$F_UI" "CL4 [H2.3] the field text box has no left pad" \
    '    uint64 nx0 = x + load64(ctx + UC_UNIT)' \
    '    uint64 nx0 = x'
mutate "$F_UI" "CL5 [H2.3] a field leaves the narrowed clip set (its ring loses its pad edges)" \
    '    ui_clip_set(ctx, s0, s1, s2, s3)
}' \
    '}'
mutate "$F_UI" "Th1 [H2.3] the ring and the caret are always 1 px" \
    '    if t == 0 { return 1 }
    return t' \
    '    return 1'
mutate "$F_UI" "Th2 [H2.3] the ring and the caret are body / 8 px" \
    'uint64 t = load64(ctx + UC_BODY) / 16' \
    'uint64 t = load64(ctx + UC_BODY) / 8'
mutate "$F_UI" "Th3 [H2.3] the ring and the caret are body / 32 px (1 px on both classes)" \
    'uint64 t = load64(ctx + UC_BODY) / 16' \
    'uint64 t = load64(ctx + UC_BODY) / 32'
mutate "$F_UI" "St1 [H2.fill] ui_flush never paints a stale rect" \
    '    if load64(ctx + UC_STALE) != 0 { ui_draw(ctx) }' \
    '    if 0 != 0 { ui_draw(ctx) }'
mutate "$F_UI" "St2 [H2.fill] ui_flush always repaints (it erases the app's own drawing)" \
    '    if load64(ctx + UC_STALE) != 0 { ui_draw(ctx) }' \
    '    if 1 == 1 { ui_draw(ctx) }'
mutate "$F_UI" "St3 [H2.fill] ui_draw leaves the stale flag set" \
    '    ui_draw_widget(ctx, load64(ctx + UC_ROOT))
    store64(ctx + UC_STALE, 0)' \
    '    ui_draw_widget(ctx, load64(ctx + UC_ROOT))'
mutate "$F_UI" "St4 [H2.fill] ui_mark does not set the stale flag" \
    '    store64(ctx + UC_STALE, 1)
    if load64(ctx + UC_DIRTY) == 0 {' \
    '    if load64(ctx + UC_DIRTY) == 0 {'
mutate "$F_UI" "W1 [H2.4] a wheel scrolls whatever it is over" \
    'if wl != 0 && load64(wl + UW_KIND) == UI_K_LIST {' \
    'if wl != 0 {'
mutate "$F_UI" "G1 [H2.3] ui_label_set works on any widget" \
    '    if load64(w + UW_KIND) != UI_K_LABEL && load64(w + UW_KIND) != UI_K_BUTTON { return }
' \
    ''
mutate "$F_UI" "G2 [H2.3] ui_list_add works on any widget" \
    '    if load64(l + UW_KIND) != UI_K_LIST { return 0 }
    uint64 q' \
    '    uint64 q'
mutate "$F_UI" "G3 [H2.4] ui_list_sel reads any widget" \
    '    if load64(l + UW_KIND) != UI_K_LIST { return UI_NONE }
' \
    ''
mutate "$F_UI" "G4 [H2.4] ui_list_offset reads any widget" \
    '    if load64(l + UW_KIND) != UI_K_LIST { return 0 }
    return load64(l + UW_LOFF)' \
    '    return load64(l + UW_LOFF)'
mutate "$F_UI" "G5 [H2.3] ui_field_text reads any widget" \
    '    if load64(f + UW_KIND) != UI_K_FIELD { return 0 }
    return load64(f + UW_TEXT)' \
    '    return load64(f + UW_TEXT)'
mutate "$F_UI" "G6 [H2.3] ui_field_cursor reads any widget" \
    '    if load64(f + UW_KIND) != UI_K_FIELD { return 0 }
    return load64(f + UW_FCUR)' \
    '    return load64(f + UW_FCUR)'
mutate "$F_UI" "G7 [H2.3] ui_field_sel reads any widget" \
    '    if load64(f + UW_KIND) != UI_K_FIELD {
        store64(out2, 0)
        store64(out2 + 8, 0)
        return 0
    }
' \
    ''
mutate "$F_UI" "G8 [H2.4] ui_field_set works on any widget (a list: crashes on its null buffer)" \
    '    if load64(f + UW_KIND) != UI_K_FIELD { return }
    uint64 n' \
    '    uint64 n'
mutate "$F_UI" "T2g2 [H2.4] EV_TEXT goes to a focused widget of any kind (a list: crashes on its null buffer)" \
    'if tf != 0 && load64(tf + UW_KIND) == UI_K_FIELD && a >= 1 && a <= 4 { ui_f_edit' \
    'if tf != 0 && a >= 1 && a <= 4 { ui_f_edit'
mutate "$F_UI" "Sc6 [H2.3] the scroll reserves 1 column for the caret, not ui_thick (a 2 px caret is cut)" \
    '    if cpx + t > scr + avail { scr = cpx + t - avail }' \
    '    if cpx + 1 > scr + avail { scr = cpx + 1 - avail }'
mutate "$F_UI" "Sc7 [H2.3] the furthest scroll reserves 1 column, not ui_thick" \
    '    if tw + t > avail { maxs = tw + t - avail }' \
    '    if tw + 1 > avail { maxs = tw + 1 - avail }'
mutate "$F_UI" "Ls1 [H2.4] a list release left of or above its press is measured as a long slide" \
    '    if signed_lt(d, 0) { return 0 - d }
    return d' \
    '    return d'
mutate "$F_UI" "Ls2 [H2.4] ui_list_add does not repaint" \
    '    store64(l + UW_LN, n + 1)
    ui_invalidate(l)
    return 1' \
    '    store64(l + UW_LN, n + 1)
    return 1'
mutate "$F_UI" "Ls3 [H2.4] ui_close leaks the list items" \
    '            dealloc(load64(items + i * 8))' \
    '            items = items'
mutate "$F_UI" "Ls4 [H2.4] ui_close leaks the list item array" \
    '        if items != 0 { dealloc(items) }' \
    '        if items == 0 { dealloc(items) }'
mutate "$F_UI" "Ls5 [RF5] a list draws rows past its items" \
    'while i < load64(l + UW_LROWS) && off + i < load64(l + UW_LN) {' \
    'while i < load64(l + UW_LROWS) {'
mutate "$F_UI" "Mv1 [H2.4] a held list press never notes that it moved" \
    '>= u { store64(p + UW_PMOV, 1) }' \
    '>= u { store64(p + UW_PMOV, 0) }'
mutate "$F_UI" "Mv2 [H2.4] a release ignores that the press moved" \
    '    if load64(l + UW_PMOV) != 0 { return 0 }
' \
    ''
mutate "$F_UI" "Mv3 [H2.4] a press does not clear the moved flag of the one before" \
    '
                store64(h + UW_PMOV, 0)' \
    ''
mutate "$F_UI" "Mv4 [H2.4] a sideways slide of exactly one unit does not count as moving" \
    'if ui_sdist(x, load64(p + UW_PX)) >= u ||' \
    'if ui_sdist(x, load64(p + UW_PX)) > u ||'
mutate "$F_UI" "Mv5 [H2.4] a vertical slide of exactly one unit does not count as moving" \
    'ui_sdist(y, load64(p + UW_PY)) >= u { store64' \
    'ui_sdist(y, load64(p + UW_PY)) > u { store64'
mutate "$F_UI" "P15b [RF4] a codepoint step back is the textbook scan over continuation bytes (a stray one drags the byte before it along)" \
    '    uint64 q = 0
    uint64 last = 0
    while q < pos {
        last = q
        q = q + ui_f_step(f, q)
    }
    return last' \
    '    if pos == 0 { return 0 }
    uint64 q = pos - 1
    while q > 0 && (load8(load64(f + UW_TEXT) + q) & 0xC0) == 0x80 { q = q - 1 }
    return q'

echo "=== F6: symbols, coverage complete; H1.2 armed, H5.7 NBSP and U+00AD, H5.5 the micro sign and the middle dot ==="
mutate "$F_EMIT" "P23 [H1.2] emission writes U+00FF's record under U+00FE (U+00FF is skipped)" \
    '            cpi = fp_cp(font, i)
            uint64 t = fp_alias_of(font, i)' \
    '            cpi = fp_cp(font, i)
            if cpi == 0xFF { cpi = 0xFE }
            uint64 t = fp_alias_of(font, i)'
mutate "$F_EMIT" "F6e [H1.2] emission writes U+00FF's record under U+02FF (one missing, one extra)" \
    '            cpi = fp_cp(font, i)
            uint64 t = fp_alias_of(font, i)' \
    '            cpi = fp_cp(font, i)
            if cpi == 0xFF { cpi = 0x2FF }
            uint64 t = fp_alias_of(font, i)'
mutate "$F_FCHECK" "F6a [H1.2] the range table lacks the euro sign (409)" \
    ' 20AC-20AC' \
    ''
mutate "$F_FCHECK" "F6b [H1.2] the Latin range ends at U+017E (409, and U+017F is extra)" \
    '00A0-017F' \
    '00A0-017E'
mutate "$F_FCHECK" "F6c [H1.2] tofu_index is read from the wrong header field" \
    '    uint64 ti = fc_u16(b + 14)' \
    '    uint64 ti = fc_u16(b + 12)'
mutate "$F_FCHECK" "F6d [H1.2-self] the set verdict ignores the record count" \
    '    if missing == 0 && extra == 0 && found == sum && sum == 410 { return 1 }' \
    '    if missing == 0 && extra == 0 && sum == 410 { return 1 }'
mutate "$F_FCHECK" "F6f [H1.2-self] the set verdict ignores the table sum" \
    '    if missing == 0 && extra == 0 && found == sum && sum == 410 { return 1 }' \
    '    if missing == 0 && extra == 0 && found == sum { return 1 }'
mutate "$F_FCHECK" "F6g [H1.2-self] the set verdict ignores extras" \
    '    if missing == 0 && extra == 0 && found == sum && sum == 410 { return 1 }' \
    '    if missing == 0 && found == sum && sum == 410 { return 1 }'
mutate "$F_FCHECK" "F6h [H1.2-self] the set verdict ignores missing records" \
    '    if missing == 0 && extra == 0 && found == sum && sum == 410 { return 1 }' \
    '    if extra == 0 && found == sum && sum == 410 { return 1 }'
mutate "$F_FCHECK" "F6i [H1.2-self] the tofu verdict takes two tofus (>= 1)" \
    '    if tofus == 1 && big == 1 && ti < n && tcp == 0xFFFFFFFF { return 1 }' \
    '    if tofus >= 1 && big == 1 && ti < n && tcp == 0xFFFFFFFF { return 1 }'
mutate "$F_FCHECK" "F6j [H1.2-self] the tofu verdict ignores records beyond U+10FFFF" \
    '    if tofus == 1 && big == 1 && ti < n && tcp == 0xFFFFFFFF { return 1 }' \
    '    if tofus == 1 && ti < n && tcp == 0xFFFFFFFF { return 1 }'
mutate "$F_FCHECK" "F6k [H1.2-self] tofu_index may equal the record count" \
    '    if tofus == 1 && big == 1 && ti < n && tcp == 0xFFFFFFFF { return 1 }' \
    '    if tofus == 1 && big == 1 && ti <= n && tcp == 0xFFFFFFFF { return 1 }'
mutate "$F_FCHECK" "F6l [H1.2-self] the tofu verdict does not look at the record tofu_index names" \
    '    if tofus == 1 && big == 1 && ti < n && tcp == 0xFFFFFFFF { return 1 }' \
    '    if tofus == 1 && big == 1 && ti < n { return 1 }'
mutate "$F_SEED" "F6m [H5.7] the soft hyphen's advance is 400, not the hyphen's 380" \
    'glyph U+00AD adv 380' \
    'glyph U+00AD adv 400'
mutate "$F_SEED" "F6n [H5.7] the no-break space is 300 wide, not the space's 280" \
    'glyph U+00A0 adv 280' \
    'glyph U+00A0 adv 300'
mutate "$F_SEED" "F6o [H5.7] the soft hyphen draws a dot" \
    'glyph U+00AD adv 380           # soft hyphen: nothing to draw' \
    'glyph U+00AD adv 380
  dot 190 300
# soft hyphen: nothing to draw'
mutate "$F_SEED" "F6p [H5.7] the no-break space draws a dot" \
    'glyph U+00A0 adv 280           # no-break space: the space' \
    'glyph U+00A0 adv 280
  dot 140 300'
mutate "$F_SEED" "F6q [H5.5] the micro sign is its own copy of mu's strokes (not shared)" \
    'glyph U+00B5 = U+03BC          # ' \
    'glyph U+00B5 adv 560
  stroke M 95 -205 L 95 500
  stroke M 95 170 Q 95 0 280 0 Q 465 0 465 160
  stroke M 465 500 L 465 0
end
# '
mutate "$F_SEED" "F6r [H5.5] the middle dot sits at 340, not on the ano teleia's 330" \
    'glyph U+00B7 = U+0387          # ' \
    'glyph U+00B7 adv 260
  dot 130 340
end
# '
mutate "$F_FCHECK" "F6s [H5.5] the pair table lacks the middle dot (102 lines)" \
    '00B7=0387 ' \
    ''
mutate "$F_FCHECK" "F6t [H5.5] the pair table lists the micro sign twice and the middle dot never (108 lines)" \
    '00B5=03BC 00B7=0387' \
    '00B5=03BC 00B5=03BC'

echo "=== F6 fix round 2: the symbols' bases are pinned by H5.6 ==="
mutate "$F_SEED" "M5 [H5.6] the cent sign is built on the capital C again (the cedi sign)" \
    'glyph U+00A2 adv 520           # ¢ (the x-height c with a bar; a capital C with a bar would be the cedi sign)
  use U+0063' \
    'glyph U+00A2 adv 640           # ¢ (the x-height c with a bar; a capital C with a bar would be the cedi sign)
  use U+0043'
mutate "$F_SEED" "F6z [H5.6] the euro sign is built on the lowercase c" \
    'glyph U+20AC adv 640           # €
  use U+0043' \
    'glyph U+20AC adv 640           # €
  use U+0063'
mutate "$F_SEED" "F6aa [H5.6] the yen sign is a copy of the strokes of Y, not a use" \
    'glyph U+00A5 adv 620           # ¥
  use U+0059' \
    'glyph U+00A5 adv 620           # ¥
  stroke M 70 700 L 310 340 L 550 700
  stroke M 310 340 L 310 0'
mutate "$F_SEED" "F6ab [H5.6] the ellipsis is built on three commas" \
    '  use U+002E
  use U+002E dx 220
  use U+002E dx 440' \
    '  use U+002C
  use U+002C dx 220
  use U+002C dx 440'
mutate "$F_FCHECK" "F6ac [H5.6] the table lists U+00A2 twice and U+00A5 never (the count stays 208)" \
    '00A2=0063 00A5=0059' \
    '00A2=0063 00A2=0063'
mutate "$F_FCHECK" "F6ad [H5.6] the table names the capital C for the cent sign" \
    '00A2=0063' \
    '00A2=0043'

echo "=== F6 fix round 1: the range-table functions take their table; the cent sign is the x-height c ==="
mutate "$F_FCHECK" "F6u [H1.2-self] the table's overlap/touch check is deleted (M1)" \
    '        if prev != 0 && lo <= prev + 1 { return 0xFFFFFFFF }' \
    ''
mutate "$F_FCHECK" "F6v [H1.2-self] the reversed-range check is deleted (M2)" \
    '        if lo > hi { return 0xFFFFFFFF }' \
    ''
mutate "$F_FCHECK" "F6w [H1.2-self] every codepoint is a member of the table, so no record is ever extra (M3)" \
    '        if cp >= fc_h12_hex(tab + i) && cp <= fc_h12_hex(tab + i + 5) { return 1 }' \
    '        if cp >= 0 { return 1 }'
mutate "$F_FCHECK" "F6x [H1.2-self] a range includes its lo but not its hi" \
    'cp <= fc_h12_hex(tab + i + 5) { return 1 }' \
    'cp < fc_h12_hex(tab + i + 5) { return 1 }'
mutate "$F_FCHECK" "F6y [H1.2-self] a range includes its hi but not its lo" \
    '        if cp >= fc_h12_hex(tab + i) &&' \
    '        if cp > fc_h12_hex(tab + i) &&'

echo "=== T3: trap files, apps/hello.kr, tools/build-app.sh, the registry rows, the structural rows ==="
F_HELLO="$DIR/apps/hello.kr"
F_BAPP="$DIR/tools/build-app.sh"
F_TX86="$DIR/std/ui_trap_x86.kr"
F_TA64="$DIR/std/ui_trap_a64.kr"
F_ARXSVC="$DIR/core/arxsvc.kr"
F_A64SVC="$DIR/arch/arm64/a64_svc.kr"
F_ARXX86="$DIR/arch/x86_64/arxsvc_x86.kr"
mutate "$F_UI" "P17 [H2.1] a column ignores its gap when stacking children" \
    '            cy = cy + ch + gap' \
    '            cy = cy + ch'
mutate "$F_HELLO" "P18 [H2.7] the zone sign is inverted (the two branches of the local-time computation swap)" \
    '        local = (sod + 86400 - m) % 86400
    } else {
        local = (sod + m) % 86400' \
    '        local = (sod + m) % 86400
    } else {
        local = (sod + 86400 - m) % 86400'
mutate "$F_TA64" "P19 [S-TRAP] one byte of the a64 shared body changed (present is 15)" \
    'static uint64 UI_SVC_PRESENT = 14' \
    'static uint64 UI_SVC_PRESENT = 15'
mutate "$F_BAPP" "P20 [S-CONCAT] std/fb.kr and std/color.kr swapped in the concatenation" \
    '"$DIR/std/fb.kr" "$DIR/std/color.kr" "$DIR/std/font.kr" "$DIR/std/widget.kr" "$DIR/std/$TRAP.kr" > "$WORKKR"' \
    '"$DIR/std/color.kr" "$DIR/std/fb.kr" "$DIR/std/font.kr" "$DIR/std/widget.kr" "$DIR/std/$TRAP.kr" > "$WORKKR"'
mutate "$F_BAPP" "P21 [S-APP] --arch=x86_64 is hard-coded, so the arm64 build is an x86_64 container" \
    '"$KRC" --asm-strict --arch="$ARCH"' \
    '"$KRC" --asm-strict --arch=x86_64'
mutate "$F_TX86" "P25 [S-APP] _start takes an argument, so krc sets WANTS_SERVICES (flags 0x0003)" \
    'fn _start() -> uint64 {' \
    'fn _start(uint64 _s) -> uint64 {'
CE_NEEDLE='E_APP_USAGE'
mutate "$F_BAPP" "P29 [H5.12,CHECK-ERRORS] E_APP_USAGE=467 in build-app.sh (the number off by one)" \
    'E_APP_USAGE=468' \
    'E_APP_USAGE=467'
mutate "$F_HELLO" "P36 [H2.7] exits 4 and 5 swapped (an allocation refused exits 5, present refused exits 4)" \
    '        if ui_open_why() == 2 { return 4 }
        return 3
    }
    if hello_build(ctx) == 0 {
        ui_close(ctx)
        return 4
    }
    ui_layout(ctx)
    // the kernel passes only the arguments after the program path, and 0 when it could not
    // allocate them: never read a 0
    uint64 cl = app_cmdline()
    if cl != 0 && hello_streq(cl, "--rects") == 1 { hello_print_rects() }
    hello_clock_tick(ctx)
    if hello_present(ctx) != 1 {
        ui_close(ctx)
        return 5
    }' \
    '        if ui_open_why() == 2 { return 5 }
        return 3
    }
    if hello_build(ctx) == 0 {
        ui_close(ctx)
        return 5
    }
    ui_layout(ctx)
    // the kernel passes only the arguments after the program path, and 0 when it could not
    // allocate them: never read a 0
    uint64 cl = app_cmdline()
    if cl != 0 && hello_streq(cl, "--rects") == 1 { hello_print_rects() }
    hello_clock_tick(ctx)
    if hello_present(ctx) != 1 {
        ui_close(ctx)
        return 4
    }'
mutate "$F_HELLO" "P37 [H2.7] the unix= field prints the zone-shifted value" \
    '        hello_d(unix)' \
    '        hello_d(unix + tz)'
mutate "$F_ARXSVC" "P38 [S-SVC] SVC_COUNT is 13" \
    'static uint64 SVC_COUNT   = 12' \
    'static uint64 SVC_COUNT   = 13'
mutate "$F_ARXX86" "P39 [S-SWAPGS] a third swapgs outside core/syscall.kr, on a non-comment line" \
    'fn svc_trampoline(uint64 entry, uint64 arg, uint64 stack_top, uint64 save_fn) -> uint64 {' \
    'fn swapgs_extra() {
    asm { "swapgs" }
}
fn svc_trampoline(uint64 entry, uint64 arg, uint64 stack_top, uint64 save_fn) -> uint64 {'
mutate "$F_A64SVC" "P40 [S-VEC8] a second vector entry patched (entry 9)" \
    '    store32(slot, a64_enc_b(slot, stub))' \
    '    store32(slot, a64_enc_b(slot, stub))
    store32(base + 9 * 128, a64_enc_b(base + 9 * 128, stub))'
# ---- extras (X*): one for each assertion the plan's list leaves unproven ----
mutate "$F_A64SVC" "A6 [S-VEC8] the entry-8 slot expression is spelled another way" \
    '    uint64 slot = base + 8 * 128' \
    '    uint64 slot = base + 1024'
mutate "$F_ARXSVC" "A7 [S-SVC] svc_init puts a UI service in the table" \
    '    store64(svc_table + 8,  fn_addr("svc_con_write"))' \
    '    store64(svc_table + 8,  fn_addr("comp_svc"))'
mutate "$F_TA64" "A8 [S-TRAP] the a64 file loses its END marker (the bodies still compare equal)" \
    '}
// UI-TRAP-SHARED-END' \
    '}
// END'
mutate "$F_TX86" "A9 [S-TRAP] one wrapper of the x86 shared body calls the wrong service number" \
    '    return sys3(UI_SVC_EVENT_WAIT, out, max, timeout_ms)' \
    '    return sys3(UI_SVC_PRESENT, out, max, timeout_ms)'
mutate "$F_BAPP" "A10 [S-CONCAT] the compile drops --asm-strict" \
    '--asm-strict --arch="$ARCH"' \
    '--arch="$ARCH"'
mutate "$F_BAPP" "A11 [S-CONCAT] arm64 selects the x86 trap file" \
    'arm64)  TRAP=ui_trap_a64 ;;' \
    'arm64)  TRAP=ui_trap_x86 ;;'
mutate "$F_BAPP" "A12 [S-APP] the container is written under another name" \
    '-o "$OUT/${NAME}_$ARCH.arx" >' \
    '-o "$OUT/${NAME}.arx" >'
mutate "$F_BAPP" "A13 [S-APP] the argument count test wants three" \
    'if [ $# -ne 2 ]; then' \
    'if [ $# -ne 3 ]; then'
mutate "$F_BAPP" "A14 [H5.12] an unknown architecture builds for x86_64" \
    '    *) usage "the architecture is x86_64 or arm64, got ' \
    '    *) TRAP=ui_trap_x86 ; : "the architecture is x86_64 or arm64, got '
mutate "$F_BAPP" "A15 [H5.12] an app name with a slash is accepted" \
    '*/*|.*) usage' \
    '.*) usage'
mutate "$F_BAPP" "A30 [H5.12] an app name that starts with a dot is accepted" \
    '*/*|.*) usage' \
    '*/*) usage'
mutate "$F_BAPP" "A31 [H5.12] an empty app name is accepted" \
    '""|*/*|.*) usage' \
    '*/*|.*) usage'
mutate "$F_BAPP" "A16 [H5.12] a missing input (apps/<name>.kr or a toolkit file) is not refused" \
    'if [ ! -f "$IN" ] || [ ! -r "$IN" ]; then' \
    'if false; then'
mutate "$F_BAPP" "A17 [H5.12] a krc refusal raises 469" \
    'refuse "$E_APP_COMPILE" E_APP_COMPILE' \
    'refuse "$E_APP_NO_SOURCE" E_APP_NO_SOURCE'
mutate "$F_BAPP" "A18 [H5.12] a KRC that is not executable passes the 467 test" \
    'if [ ! -f "$KRC" ] || [ ! -x "$KRC" ]; then' \
    'if [ ! -f "$KRC" ]; then'
mutate "$F_BAPP" "A19 [H5.12] a KRC that is not a regular file passes the 467 test" \
    'if [ ! -f "$KRC" ] || [ ! -x "$KRC" ]; then' \
    'if [ ! -x "$KRC" ]; then'
mutate "$F_BAPP" "A20 [H5.12] usage exits 1, not 2" \
    '>&2
    exit 2
}' \
    '>&2
    exit 1
}'
CE_NEEDLE='E_APP_NO_SOURCE'
mutate "$F_ERRDOC" "A21 [H5.12,CHECK-ERRORS] row 469 is removed from the registry while build-app.sh still raises it" \
    '| 469 | `E_APP_NO_SOURCE` | A file the build concatenates does not exist or is not a readable regular file: `apps/<name>.kr`, or one of the ten toolkit files (`std/ui.kr` ... `std/ui_trap_<x86|a64>.kr`); the detail names it (exit 1) | `tools/build-app.sh` | live (host) |
' \
    ''
prefreeze
mutate "$F_TEST" "A22 [S-SKIP] the declared skip list forgets H2.6" \
    '[ "$SS_W26" = 1 ] && SS_WANT="$SS_WANT H2.6"' \
    ': '
mutate "$F_TEST" "A23 [S-SKIP] the unarmed H2.6 pin is not counted as a skip" \
    'uw_skip H2.6 "unarmed: pin H2.6 $H26_C unset"' \
    ': '
postfreeze

mutate "$F_HELLO" "H1 [H2.1] the field is 11 ems wide" \
    'HELLO_FIELD = ui_field(row, 12)' \
    'HELLO_FIELD = ui_field(row, 11)'
mutate "$F_HELLO" "H2 [H2.1] the title keeps the body size" \
    '    ui_label_size(HELLO_TITLE, UI_PX_TITLE)' \
    '    HELLO_N = HELLO_N'
mutate "$F_HELLO" "H3 [H2.1] the list shows 7 rows" \
    'HELLO_LIST = ui_list(root, 8)' \
    'HELLO_LIST = ui_list(root, 7)'
mutate "$F_HELLO" "H4 [H2.1] the list holds 29 items" \
    '    while i < 30 {' \
    '    while i < 29 {'
mutate "$F_HELLO" "H5 [H2.1] the second list item is Latin too" \
    'store64(words + 8, "\xCE\xAC\xCE\xBB\xCF\x86\xCE\xB1")' \
    'store64(words + 8, "alpha2")'
mutate "$F_HELLO" "H6 [H2.1] the title loses its em dash" \
    '"Hello, ApexRift \xE2\x80\x94 \xCE\x93' \
    '"Hello, ApexRift - \xCE\x93'
mutate "$F_HELLO" "H7 [H2.1] the --rects comparison accepts a longer command line (prefix match)" \
    '    return 0
}

// ---- the clock label (D17)' \
    '    if load8(b + i) == 0 { return 1 }
    return 0
}

// ---- the clock label (D17)'
mutate "$F_HELLO" "H8 [H2.1] every command line is --rects" \
    '    uint64 i = 0
    while load8(a + i) == load8(b + i) {' \
    '    uint64 i = 0
    return 1
    while load8(a + i) == load8(b + i) {'
mutate "$F_HELLO" "H9 [H2.1] the tap rect is named tab" \
    'hello_rect_line("tap", HELLO_TAP)' \
    'hello_rect_line("tab", HELLO_TAP)'
mutate "$F_HELLO" "H10 [H2.1] a rect line prints h before w" \
    '    hello_d(load64(r + 16))
    hello_s(" ")
    hello_d(load64(r + 24))' \
    '    hello_d(load64(r + 24))
    hello_s(" ")
    hello_d(load64(r + 16))'
mutate "$F_HELLO" "H11 [H2.1] the list rect is not printed" \
    '    hello_rect_line("list", HELLO_LIST)' \
    '    HELLO_N = HELLO_N'
mutate "$F_HELLO" "H12 [H2.1] the rect lines say rects" \
    '    hello_s("hello: rect ")' \
    '    hello_s("hello: rects ")'
mutate "$F_HELLO" "F1 [H2.6s] hello never presents (the first flush is skipped)" \
    '    uint64 rc = ui_flush(ctx)' \
    '    uint64 rc = 1'
mutate "$F_UI" "F2 [H2.6s] ui_draw paints no widgets (background only)" \
    '    ui_draw_widget(ctx, load64(ctx + UC_ROOT))
    store64(ctx + UC_STALE, 0)' \
    '    store64(ctx + UC_STALE, 0)'
mutate "$F_UI" "F3 [H2.6s] ui_draw paints the view colour as the background" \
    '    ui_fill(ctx, 0, 0, load64(ctx + UC_W), load64(ctx + UC_VIS), UI_C_BG)' \
    '    ui_fill(ctx, 0, 0, load64(ctx + UC_W), load64(ctx + UC_VIS), UI_C_VIEW)'
mutate "$F_FAKE" "F4 [H2.6s] the fake screen keeps the app buffer's alpha" \
    '                store32(fk_screen + o, load32(buf + o) | 0xFF000000)' \
    '                store32(fk_screen + o, load32(buf + o) & 0x00FFFFFF)'
mutate "$F_HELLO" "C1 [H2.7] a positive offset does not wrap past midnight" \
    '        local = (sod + m) % 86400' \
    '        local = sod + m'
mutate "$F_HELLO" "C2 [H2.7] a negative offset does not add a day before subtracting" \
    '        local = (sod + 86400 - m) % 86400' \
    '        local = (sod - m) % 86400'
mutate "$F_HELLO" "C3 [H2.7] the offset minutes ignore the hour part" \
    '    uint64 om = (mag % 3600) / 60' \
    '    uint64 om = mag / 60'
mutate "$F_HELLO" "C4 [H2.7] any non-zero flags mean wall time valid" \
    '    if (flags & 1) != 0 {' \
    '    if flags != 0 {'
mutate "$F_HELLO" "C5 [H2.7] the zone sign characters are swapped" \
    '    if neg != 0 { store8(out + 9, 45) } else { store8(out + 9, 43) }' \
    '    if neg != 0 { store8(out + 9, 43) } else { store8(out + 9, 45) }'
mutate "$F_HELLO" "C6 [H2.7] the clock text length is 14" \
    '    n = 15' \
    '    n = 14'
mutate "$F_HELLO" "C7 [H2.7] the minutes are local / 6" \
    '    uint64 mm = (local % 3600) / 60' \
    '    uint64 mm = (local % 3600) / 6'
mutate "$F_HELLO" "C8 [H2.7] the clock line is never marked as printed" \
    '    HELLO_CLOCK_SEEN = 1
}' \
    '    HELLO_CLOCK_SEEN = 0
}'
mutate "$F_HELLO" "C9 [H2.7] an unchanged-minute tick returns on a CHANGE instead" \
    'hello_streq(t, HELLO_CLOCK_BUF) == 1 { return }' \
    'hello_streq(t, HELLO_CLOCK_BUF) == 0 { return }'
mutate "$F_HELLO" "C10 [H2.7] the clock label is never set" \
    '    ui_label_set(HELLO_CLOCK, HELLO_CLOCK_BUF)' \
    '    HELLO_N = HELLO_N'
mutate "$F_HELLO" "E1 [H2.7] the echo bytes are uppercase hex" \
    '    uint64 HEX = "0123456789abcdef"' \
    '    uint64 HEX = "0123456789ABCDEF"'
mutate "$F_HELLO" "E2 [H2.7] the echo bytes are not space-separated" \
    '        if i != 0 { hello_s(" ") }' \
    '        HELLO_N = HELLO_N'
mutate "$F_HELLO" "E3 [H2.7] the echo omits the text" \
    '    while j < shown {' \
    '    while j < 0 {'
mutate "$F_HELLO" "E4 [H2.7] the echo cap is 161 bytes" \
    '    if shown > 160 { shown = 160 }' \
    '    if shown > 161 { shown = 161 }'
mutate "$F_HELLO" "E5 [H2.7] the echoed label is not set" \
    '    ui_label_set(HELLO_ECHOED, t)' \
    '    HELLO_N = HELLO_N'
mutate "$F_HELLO" "T1 [H2.7] a tap counts two" \
    '        HELLO_N = HELLO_N + 1' \
    '        HELLO_N = HELLO_N + 2'
mutate "$F_HELLO" "T2 [H2.7] Enter in the field is not an echo" \
    '    if w == HELLO_ECHO || w == HELLO_FIELD {' \
    '    if w == HELLO_ECHO {'
mutate "$F_HELLO" "T3 [H2.7] the Echo button is not an echo" \
    '    if w == HELLO_ECHO || w == HELLO_FIELD {' \
    '    if w == HELLO_FIELD {'
mutate "$F_HELLO" "T4 [H2.7] hello_on claims every widget" \
    '    return 0
}

// ---- the app' \
    '    return 1
}

// ---- the app'
mutate "$F_HELLO" "T5 [H2.7] a rebuilt tree keeps the old tap count" \
    '    HELLO_N = 0
    HELLO_CLOCK_SEEN = 0' \
    '    HELLO_CLOCK_SEEN = 0'
mutate "$F_HELLO" "T6 [H2.7] the tap label reads Tap me [" \
    '    hello_s("Tap me (")' \
    '    hello_s("Tap me [")'
mutate "$F_HELLO" "A25 [H2.7] a refused surface_info that is not a buffer refusal exits 4" \
    '        if ui_open_why() == 2 { return 4 }' \
    '        if ui_open_why() == 1 { return 4 }'
mutate "$F_HELLO" "A26 [H2.7] a refused present is not reported" \
    '        hello_s("hello: present refused ")' \
    '        hello_s("")'
mutate "$F_HELLO" "A27 [H2.7] the app does not close its context (a leak)" \
    '    ui_close(ctx)
    return 0
}' \
    '    return 0
}'
mutate "$F_HELLO" "A28 [H2.7] the 30 words array is leaked" \
    '    dealloc(words)
    return root' \
    '    return root'
mutate "$F_HELLO" "A29 [H2.7] the first present failing does not stop the app" \
    '    if hello_present(ctx) != 1 {
        ui_close(ctx)
        return 5
    }
    while' \
    '    hello_present(ctx)
    while'

# ---- T3 fix round 1 (review I1 I2 m1 m3) ----
mutate "$F_HELLO" "B1 [H2.1] --rects is compared against the whole line again (hello --rects)" \
    'hello_streq(cl, "--rects") == 1' \
    'hello_streq(cl, "hello --rects") == 1'
mutate "$F_HELLO" "B2 [H2-count,H2.1] a null command line is read (the guard is gone; ui_check faults before its summary)" \
    '    if cl != 0 && hello_streq(cl, "--rects") == 1 { hello_print_rects() }' \
    '    if hello_streq(cl, "--rects") == 1 { hello_print_rects() }'
mutate "$F_TX86" "R1 [S-TRAPABI] x86 sys3 passes a3 in rcx, not rdx" \
    'in(n -> rax, a1 -> rdi, a2 -> rsi, a3 -> rdx)' \
    'in(n -> rax, a1 -> rdi, a2 -> rsi, a3 -> rcx)'
mutate "$F_TA64" "R1b [S-TRAPABI] a64 sys1 passes a1 in x1, not x0" \
    'asm { "svc #0" } in(n -> x8, a1 -> x0) out(x0 -> r)' \
    'asm { "svc #0" } in(n -> x8, a1 -> x1) out(x0 -> r)'
mutate "$F_TX86" "R2 [S-TRAPABI] the write override passes fd instead of buf (x86)" \
    '    return sys2(UI_SVC_CON_WRITE, buf, len)' \
    '    return sys2(UI_SVC_CON_WRITE, fd, len)'
mutate "$F_TA64" "R2b [S-TRAPABI] the write override passes fd instead of buf (a64)" \
    '    return sys2(UI_SVC_CON_WRITE, buf, len)' \
    '    return sys2(UI_SVC_CON_WRITE, fd, len)'
mutate "$F_TX86" "R3 [S-TRAPABI] UI_SVC_PRESENT is 15 (x86)" \
    'static uint64 UI_SVC_PRESENT = 14' \
    'static uint64 UI_SVC_PRESENT = 15'
mutate "$F_TX86" "R4 [S-TRAPABI] alloc loses its 0 -> 1 guard" \
    '    if want == 0 { want = 1 }' \
    '    want = want'
mutate "$F_TX86" "R5 [S-TRAPABI] x86 sys1 traps with int 0x81" \
    'asm { "int 0x80" } in(n -> rax, a1 -> rdi) out(rax -> r) clobbers(rcx)' \
    'asm { "int 0x81" } in(n -> rax, a1 -> rdi) out(rax -> r) clobbers(rcx)'
mutate "$F_TX86" "R6 [S-TRAPABI] _start returns app_main() without exit" \
    '    exit(app_main())' \
    '    return app_main()'
mutate "$F_TA64" "R7 [S-TRAPABI] UI_SVC_CMDLINE is 11 (a64): numbers 1-12 follow the dispatcher" \
    'static uint64 UI_SVC_CMDLINE = 10' \
    'static uint64 UI_SVC_CMDLINE = 11'
F_SYSCALL="$DIR/core/syscall.kr"
mutate "$F_SYSCALL" "R8 [S-TRAPABI] the dispatcher renumbers time_ns to 17" \
    '    if n == 11 { return svc_time_ns() }' \
    '    if n == 17 { return svc_time_ns() }'
mutate "$F_BAPP" "B3 [H5.12] a build-app/ that cannot be made is not refused" \
    'if ! mkdir -p "$OUT"; then' \
    'if false; then'
mutate "$F_BAPP" "B4 [H5.12] the concatenation is never made (a missing work file is a krc refusal)" \
    'if ! cat "$SRC"' \
    'if false && ! cat "$SRC"'
mutate "$F_BAPP" "B5 [H5.12,S-CONCAT] the up-front input check forgets std/color.kr" \
    '"$DIR/std/fb.kr" "$DIR/std/color.kr" "$DIR/std/font.kr" "$DIR/std/widget.kr" "$DIR/std/$TRAP.kr"; do' \
    '"$DIR/std/fb.kr" "$DIR/std/font.kr" "$DIR/std/widget.kr" "$DIR/std/$TRAP.kr"; do'
mutate "$F_BAPP" "B6 [H5.12] a missing input raises 468" \
    'refuse "$E_APP_NO_SOURCE" E_APP_NO_SOURCE "${IN#' \
    'refuse "$E_APP_USAGE" E_APP_NO_SOURCE "${IN#'
mutate "$F_BAPP" "B7 [H5.12] a build-app/ that cannot be made raises 470" \
    'refuse "$E_TOOL_WRITE" E_TOOL_WRITE "cannot create' \
    'refuse "$E_APP_COMPILE" E_TOOL_WRITE "cannot create'
CE_NEEDLE='E_TOOL_WRITE'
mutate "$F_BAPP" "B8 [H5.12,CHECK-ERRORS] E_TOOL_WRITE=474 in build-app.sh (the number off by one)" \
    'E_TOOL_WRITE=475' \
    'E_TOOL_WRITE=474'
CE_NEEDLE='E_TOOL_WRITE'
mutate "$F_ERRDOC" "B9 [H5.12,CHECK-ERRORS] row 475 is removed from the registry while build-app.sh still raises it" \
    '| 475 | `E_TOOL_WRITE` | A desktop tool cannot create its output directory or write its work file (`tools/build-app.sh`: `build-app/` cannot be made, or the concatenated source cannot be written; exit 1, the path is named) | `tools/build-app.sh` | live (host) |
' \
    ''
mutate "$F_BAPP" "B10 [S-APP] the work files are not removed on exit" \
    'trap cleanup EXIT' \
    ':'
mutate "$F_HELLO" "B11 [H2.7] the first-present exit does not close its context" \
    '        ui_close(ctx)
        return 5
    }
    while' \
    '        return 5
    }
    while'
mutate "$F_HELLO" "B12 [H2.7] the in-loop present exit does not close its context" \
    '            ui_close(ctx)
            return 5' \
    '            return 5'

# ---- P22 [H2.6] (C-2, Task Z): the arming is real, against the REAL pins now. docs/FONT.md is frozen, so
# the unmutated run must PASS H2.6 (class 1) first (baseline is clean, but P22 says it again about the
# row it names); then UI_C_BG is changed and the row must go red.
run_uihost
if grep -q "^  PASS: H2.6 class 1: " "$WORK/uihost.txt" && ! grep -q "^  FAIL: H2.6" "$WORK/uihost.txt"; then
    echo "  armed:    P22 the real pin H2.6 1 passes the unmutated run (class 1)"
    mutate "$F_UI" "P22 [H2.6] UI_C_BG changed to 0xFFFF0000 against the real pin" \
        'const u64 UI_C_BG = 0xFF2E3440' \
        'const u64 UI_C_BG = 0xFFFF0000'
else
    echo "  SURVIVED: P22 [H2.6] the real pin does not PASS the unmutated run"; survived=$((survived+1))
    grep -E '^  (FAIL|PASS|SKIP): H2.6' "$WORK/uihost.txt" | head -4 | sed 's/^/            /'
fi

# ---- P24 [H5.11] (Task Z): one generated byte of std/font_data_24.kr changes; the file no longer
# matches its `fnv font_data_24:` line.
mutate "$F_D24" "P24 [H5.11] one generated byte of std/font_data_24.kr changes (a header word 0x9b -> 0x9c)" \
    '\x1d\x00\x9b\x01\x9a' \
    '\x1d\x00\x9c\x01\x9a'

echo "=== killed=$killed survived=$survived no-op=$noop ==="
[ "$survived" = 0 ] && [ "$noop" = 0 ]
