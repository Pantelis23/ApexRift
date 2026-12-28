#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# =============================================================================
# ApexRift HARD gate. Four things ./test.sh structurally cannot do.
#
# 1. FLAKE DETECTION. test.sh passing once proves little on this kernel: the
#    @naked register-clobber bug presented as a 15-20% fstest failure rate and
#    was mistaken for a filesystem bug for a long time. Repeat the whole gate.
#
# 2. VACUITY GUARD. The recurring defect in this project is not a failing test,
#    it is a PASSING test that cannot detect the bug it claims to cover. Four
#    confirmed instances: an assertion that could not see an orphaned subtree; a
#    59-char fixture sitting exactly on a `> 59` boundary; shell sites printing a
#    hardcoded code constant instead of reading ar_errno() back; and a
#    fault-injection row that passed while the rollback it guarded never ran.
#    So: deliberately break known raise sites and REQUIRE the gate to go red
#    with the expected label. A green run here means the suite still has teeth.
#
# 3. STRESS. Hundreds of create/remove cycles and a deep tree, then fstest --
#    which checks block/inode leak invariants -- to prove nothing accumulates
#    across many operations. test.sh only ever does a handful.
#
# 4. THE CAMPAIGNS' OWN BASELINES. Mutation testing is this project's main defence
#    against vacuous tests, and it can rot silently: mutate_tlsconn.sh spent two
#    commits asserting that an RSA certificate is refused, which stopped being true
#    when RSA verification landed. A campaign whose baseline fails prints nothing
#    and stops, so it looks like nothing rather than like a failure. Every campaign
#    is run as far as its baseline here -- cheap, and it proves each one still
#    measures something.
#
# Mutations run in an isolated COPY of the tree, so this never edits the tree it
# is run from. KernRift imports are file-relative, so a copied directory builds
# identically.
# =============================================================================
set -u
# NEVER A FILTERED GATE. test.sh's APEX_ONLY cut-down run is not a gate, and an
# exported one would turn every gate run below into it. The pass test matches
# only the plain tally, not "(NOT A GATE): ..." and not "... before it stopped".
unset APEX_ONLY APEX_ONLY_CHILD
# THE YES IS FOR THE NAMED HANDSET CAMPAIGNS, NOT FOR EVERYTHING THIS GATE STARTS.
# A merge-time run says APEX_HANDSET=1 APEX_FLASH=1 APEX_MUTANT=1 for the five
# campaigns on HANDSET_CAMPAIGNS below. Left in the environment, it would also
# reach five full test.sh runs and every desktop campaign for hours, and one of
# those reaching a phone script by a route the text scan misses is the
# 2026-12-14 incident again, this time with the guard saying yes. So the three
# are recorded here and taken out of the environment before anything runs;
# section 4 hands them back on the command line of a listed campaign only. An
# unlisted campaign, handset or not, meets the guard's default no and goes red.
HS_YES="${APEX_HANDSET:-}"; HS_FLASH="${APEX_FLASH:-}"; HS_MUTANT="${APEX_MUTANT:-}"
unset APEX_HANDSET APEX_FLASH APEX_MUTANT
DIR="$(cd "$(dirname "$0")" && pwd)"
RUNS="${HARD_RUNS:-5}"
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
export KRC

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }
# A THIRD OUTCOME, AND IT IS NOT A QUIET PASS. A skipped check is counted and
# named in the tally, so a run that measured less than it looks like says so on
# its last line rather than reading as a clean sweep.
nrun() { SKIP=$((SKIP+1)); echo "  SKIP: $1"; }

# --- campaigns that cannot run without the handset ----------------------------
#
# FIVE OF THEM, NAMED, AND THE LIST IS THE POINT. Each one's every round is a
# build plus a flash or a swap plus a console read on a real Redmi Note 8 Pro;
# tools/begonia-cycle.sh exits 2 when no phone answers and the campaign stops.
#
# WITH APEX_HANDSET=1 AN UNPLUGGED PHONE IS STILL RED, ON PURPOSE.
# mutate_begonia_journal.sh says so in as many words -- "WITH THE PHONE
# UNPLUGGED the baseline swap fails and this exits 3 (BLOCKED), so hardtest.sh's
# section 4 goes red" -- and for a run that asked for the phone that is correct:
# someone said it is there, so its absence is a fact worth being told loudly.
#
# ON A CI RUNNER IT IS NEVER THERE, and that is a different question. The
# runner's log reads `phone-os-project not found at /home/runner/work/`, which
# is not a regression and never will be. Six permanent failures on every push
# is a job that can never go green, and a job that can never go green trains
# everyone to stop reading it -- which is what happened: a real, intermittent
# desktop flake sat underneath them for at least two runs and nobody looked.
#
# SO THE SKIP IS BY NAME, AND NARROW. Only campaigns on this list may skip. A
# NEW handset campaign is not on it, so it FAILS -- in CI, locally, and on the
# yes run too, since only listed campaigns are handed the yes -- until someone
# adds it deliberately, which keeps the property section 4
# exists for: a campaign that has stopped measuring must not be able to go
# quiet. The list is checked against the filesystem below, so a rename or a
# deletion is caught rather than silently excusing nothing.
#
# A campaign that flashes also needs APEX_FLASH=1, and the journal one APEX_MUTANT=1
# (tools/handset_guard.sh). With APEX_HANDSET=1 and without that, its baseline row goes red
# here: running the hard gate is not permission to flash a phone or to run mutants on it.
#
# mutate_arxsvc_a64 and mutate_el0_iso were on this list until 2026-12-14. They run under
# QEMU only, so the variable was skipping coverage any machine can have.
HANDSET_CAMPAIGNS="mutate_begonia_journal mutate_blockdev_ufs mutate_poweroff mutate_shsplit mutate_ufs_window"

# --- may this run reach the phone? ----------------------------------------------
#
# ONLY WHEN SOMEBODY SAID SO: APEX_HANDSET=1, exactly, and APEX_NO_HANDSET unset.
# This is the same test tools/handset_guard.sh makes (user, 2026-12-21: "Require
# a yes"), taken once here so the gate and the guard cannot disagree about it.
#
# WHY A RUN WITH NEITHER VARIABLE SKIPS INSTEAD OF GOING RED. Until 2026-12-28
# an unset APEX_NO_HANDSET meant "the phone is here", and an unplugged one went
# red. Under deny-by-default that would be a gate that can never pass without
# typing the yes -- a red that trains people to set APEX_HANDSET=1 out of habit,
# which is the one thing the yes must never become. So without it each handset
# campaign and each 4b row is a NAMED, COUNTED skip with the reason, on the
# tally line. Nothing is
# silent: the count says what this run did not measure. The skip costs nothing
# in safety either way -- the campaigns' guard would refuse them before any
# device access -- it only keeps that refusal from reading as a regression.
#
# APEX_HANDSET=1 RUNS THEM FOR REAL, and an unplugged phone or a missing
# APEX_FLASH/APEX_MUTANT is then red, as it always was: the merge-time run with
# the phone attached is where the yes is typed. (The phone IMAGE is a build
# product, not consent; its campaign below does not read the yes at all.)
#
# APEX_NO_HANDSET STILL WINS. CI sets it (ci.yml): with deny-by-default it is no
# longer what keeps the runner off a phone, but it pins that answer against an
# APEX_HANDSET=1 that leaked into the runner's environment, and it gives the
# skip the reason a reader of a CI log expects.
HANDSET_OFF=""
if [ -n "${APEX_NO_HANDSET:-}" ]; then HANDSET_OFF="APEX_NO_HANDSET is set"
elif [ "$HS_YES" != 1 ]; then HANDSET_OFF="APEX_HANDSET is not 1"; fi

# --- campaigns that cannot measure anything without the phone IMAGE ----------
#
# NOT THE HANDSET -- the build. mutate_a64emu_machine boots build-phone/Image
# under a64emu --machine=begonia; without the image those rows SKIP and 31 of
# its 52 mutants survive by construction (krc-repin, 2026-11-30). It used to
# run here with no image and PASS its baseline, which proved nothing. It now
# refuses with exit 3 when the image is absent, and this list lets that refusal
# be a COUNTED, NAMED skip under APEX_NO_HANDSET=1 or where phone-os-project is
# absent (a machine without it cannot build the image) -- and a FAIL otherwise,
# whatever APEX_HANDSET says: a missing build product on the machine that can
# build it is a red, and the fix is one build that never touches the phone.
# phone-os-project is looked for where test-arm64.sh looks for it.
PHONE_IMAGE_CAMPAIGNS="mutate_a64emu_machine"
PHONE_OS_DIR="${APEX_PHONE_OS:-$DIR/../../phone-os-project}"

# --- 1. flake detection ------------------------------------------------------
echo "=== 1. flake detection ($RUNS full gate runs) ==="
# The UEFI rows, and the ring-3 isolation rows, run on the FIRST pass only. Flake detection is looking for
# intermittent filesystem and allocator failures; two OVMF boots per pass is
# ~16 s of firmware startup that cannot flake in the way this section hunts,
# and at five passes that is most of the section's runtime.
#
# APEX_SKIP_ISO drops the hostile-program and SMEP sections for the same
# reason: three more QEMU boots per pass, of rows that are range checks against
# a constant and a CR4 bit read back -- neither can fail intermittently. Their
# fstest/errtest leak baseline duplicates flake coverage the main session
# already has four times over.
#
# Not skipped entirely: run 1 carries them all, so a regression still reddens
# the hard gate rather than only the plain gate.
for i in $(seq 1 "$RUNS"); do
    if [ "$i" -eq 1 ]; then out="$("$DIR/test.sh" 2>&1)"
    else out="$(APEX_SKIP_UEFI=1 APEX_SKIP_ISO=1 "$DIR/test.sh" 2>&1)"; fi
    if printf '%s' "$out" | grep -qE '^=== [0-9]+ passed, 0 failed ===$'; then
        ok "gate run $i"
    else
        bad "gate run $i"
        printf '%s\n' "$out" | grep -E '  FAIL|FSTEST FAIL|ERRTEST FAIL|passed,' | sed 's/^/      /'
    fi
done

# --- 2. vacuity guard --------------------------------------------------------
# Each row: <file> <sed expr> <label that MUST appear in the failing output>
# The label is checked, not merely "something failed": a mutation that reddens
# some unrelated assertion would otherwise look like proof.
echo "=== 2. vacuity guard (each break MUST redden its own label) ==="
run_mutation() { # <name> <file> <sed-expr> <expected-label>
    local name="$1" file="$2" expr="$3" want="$4"
    local c="$WORK/m"
    # A LEAN COPY, because this runs once per row and the tree is 185 MB of
    # which 171 MB cannot affect the answer: .git (65 MB), the bootstrapped
    # toolchain under ci/.krc (37 MB, which the old code copied and then
    # deleted), the build-* artifact directories (~55 MB) and the images left
    # by the gate runs above. Sixteen rows moved roughly 3 GB for nothing.
    #
    # It is not only slow. The hard gate job on CI died at 64 minutes with "the
    # hosted runner lost communication with the server -- anything that
    # terminates the runner process, starves it for CPU/Memory, or blocks its
    # network access", mid-row and with no summary, on a run whose every
    # completed row had passed. Sustained pointless I/O is the one thing in
    # this script that fits that description.
    #
    # Excludes are by content, not by name-guessing: everything dropped is
    # either version control, a build product, or a toolchain that $KRC already
    # points at absolutely. Checked rather than assumed -- the lean copy is
    # 14 MB, builds kernel.kr to the same 1013040 bytes, and runs errtest.
    rm -rf "$c"; mkdir -p "$c"
    ( cd "$DIR" && tar -c --exclude=./.git --exclude=./ci/.krc \
        --exclude='./build-*' --exclude='*.img' --exclude='*.pcap' . ) \
      | ( cd "$c" && tar -x )
    sed -i "$expr" "$c/$file"
    if diff -q "$c/$file" "$DIR/$file" >/dev/null 2>&1; then
        bad "$name (sed matched nothing -- mutation not applied, guard is blind)"
        return
    fi

    # RUN ONLY WHAT CAN PRODUCE THE LABEL.
    #
    # Every row here asserts that one specific label appears once one specific
    # thing is broken. Running the whole gate to read that label cost 107 s a
    # row against the 1 s the label's own session takes, and 12 of these 16 rows
    # were paying it -- about 21 minutes of a 50-minute hard gate spent booting
    # TLS, DNS and UEFI to find out whether an ArFS rollback still rolls back.
    #
    # The prefix says which session prints it, so no per-row judgement is
    # needed. This does NOT weaken the guard: the row still copies the tree,
    # still applies the mutation, still builds it, and still requires its own
    # label -- which is the entire claim. And it fails SAFE. If a row is scoped
    # to the wrong session the label cannot appear, so the row goes red; the
    # mistake cannot turn into a silent pass, which is the failure mode a
    # vacuity guard exists to prevent.
    local gcmd=""
    case "$want" in
        "ERRTEST FAIL:"*) gcmd=errtest ;;
        "FSTEST FAIL:"*)  gcmd=fstest ;;
        "ARXTEST FAIL:"*) gcmd=arxtest ;;
    esac

    local out
    if [ -n "$gcmd" ]; then
        if ! "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
                    --load-addr=0x400000 "$c/kernel.kr" -o "$c/apexrift.img" \
                    >/dev/null 2>&1; then
            # A mutation that does not COMPILE proves nothing about detection.
            bad "$name (the mutated tree did not build; the guard never ran)"
            return
        fi
        out="$(printf '\n%s\npoweroff\n' "$gcmd" | timeout 120 qemu-system-x86_64 \
               -m 1024 -display none -serial stdio -kernel "$c/apexrift.img" 2>/dev/null \
               | tr -d '\r')"
        if printf '%s' "$out" | grep -qF "$want"; then
            ok "$name -> '$want'"
        else
            bad "$name (expected '$want' from the $gcmd session; it did NOT appear)"
            printf '%s' "$out" | grep -E 'FAIL|DONE' | sort -u | sed 's/^/      /'
        fi
        return
    fi

    # The rest name a label that only the gate's own stdout carries, so they
    # still run it in full.
    #
    # AND THE INNER GATE HAS TO BE ABLE TO PASS. The lean copy above drops
    # ci/.krc, but the host tools test.sh builds import ../ci/.krc/kernrift/std/
    # *.kr, and tools/mkfatimage.py, tools/emu-vs-qemu.sh and tools/x86-vs-qemu.sh
    # name ci/.krc/kernrift/build/krc2 outright. Without them 127 rows of every
    # inner run failed BY CONSTRUCTION (measured 2026-11-24, identically on the
    # old and the new KernRift pin), so these rows were running a gate that could
    # not pass, and a future label that comes from one of those rows would pass
    # with no mutation at all. std/ and build/ are 6 MB; real files, never links.
    if [ -d "$DIR/ci/.krc/kernrift/std" ]; then
        mkdir -p "$c/ci/.krc/kernrift"
        cp -rL "$DIR/ci/.krc/kernrift/std" "$DIR/ci/.krc/kernrift/build" "$c/ci/.krc/kernrift/"
        # tools/arsh-windows.sh builds KernRift's own share-mode holder fixture.
        mkdir -p "$c/ci/.krc/kernrift/tests/fixtures"
        cp -L "$DIR/ci/.krc/kernrift/tests/fixtures/w32_hold.kr" "$c/ci/.krc/kernrift/tests/fixtures/"
    fi
    out="$("$c/test.sh" 2>&1)"
    # THE DRIFT ROW FOR THE LAYOUT ABOVE: an import that reaches outside the lean
    # copy is a red row here, not 127 quiet ones inside it.
    # Both spellings krc uses: `cannot open import: <path>` for an import and
    # `cannot open '<path>'` for a source file -- the first fix round missed the
    # second, and the w32_hold.kr fixture went unnoticed for one run.
    if printf '%s' "$out" | grep -qE "cannot open (import: )?'?[^ ']*/ci/\.krc/"; then
        bad "$name (the lean copy lacks a toolchain input; the inner gate is not a gate)"
        printf '%s' "$out" | grep -m3 -E "cannot open (import: )?'?[^ ']*/ci/\.krc/" | sed 's/^/      /'
        return
    fi
    # Look in BOTH streams. test.sh's stdout carries its own "FAIL: <check>"
    # lines, but fstest/errtest print "ERRTEST FAIL: <label>" to the serial
    # transcript, which lands in test_out.txt and never on stdout. Checking only
    # stdout would report every in-kernel label as undetected.
    if printf '%s' "$out" | grep -qF "$want" || grep -qF "$want" "$c/test_out.txt" 2>/dev/null; then
        ok "$name -> '$want'"
    elif printf '%s' "$out" | grep -q 'GATE DID NOT FINISH'; then
        # NOT "the suite did not detect this break": the suite never got that
        # far. On 2026-11-23 the CR0.WP row's inner gate stopped after 370 rows
        # with every kernel-session row failing, and this row reported a
        # detection failure that two later runs disproved.
        bad "$name (the inner gate did not finish; the guard never ran)"
        printf '%s' "$out" | grep 'GATE DID NOT FINISH' | sed 's/^/      /'
    else
        bad "$name (expected '$want'; the suite did NOT detect this break)"
        printf '%s' "$out" | grep -E '  FAIL|passed,' | sed 's/^/      /'
        grep -E 'FSTEST FAIL|ERRTEST FAIL' "$c/test_out.txt" 2>/dev/null | sort -u | sed 's/^/      /'
    fi
}

# CR0.WP: without it every read-only page this kernel makes is a promise kept
# only to ring 3. Nothing else in the suite can see the bit -- the W^X rows are
# ring-3 writes, which WP does not govern -- so this row is the only thing
# standing between "WP is set" and "WP is asserted". Measured: with the call
# removed, `mem` reports it clear, the supervisor #PF does not happen, and
# wptest runs past its own store.
run_mutation "harden: CR0.WP is actually set" kernel.kr \
    's|^    wp_init()|    // wp_init()|' \
    'FAIL: the store landed -- CR0.WP does not bind ring 0'

# A 596a88d rollback: without it a failed mkdir leaks an inode AND a block.
run_mutation "leak: mkdir dirent-read rollback" core/arfs.kr \
    's|if bd_read_block(b, DIR_BUF) == 0 { return ar_rollback_bi(b, n) }|if bd_read_block(b, DIR_BUF) == 0 { return 0 }|' \
    'ERRTEST FAIL: inj-mkdir-dread-blocks-restored'

# fs_create's rollback: leaks the inode. Since journal Stage B (d3456aa, 2026-10-12) fs_create runs as
# one transaction and its failure path is fs_txn_fail(0, n); the old ar_rollback_bi text matched nothing
# from then on, so this row reported itself blind (found by the 2026-11-13 hard gate).
run_mutation "leak: fs_create inode_write rollback" core/arfs.kr \
    's|if inode_write(n, nino) == 0 { return fs_txn_fail(0, n) }|if inode_write(n, nino) == 0 { return 0 }|' \
    'ERRTEST FAIL: inj-create-inodes-restored'

# Cause preservation: a cleanup free must not relabel the real diagnosis.
run_mutation "preserve: ar_rollback_bi errno restore" core/arfs.kr \
    '/^    ar_set_err(saved)$/d' \
    'ERRTEST FAIL: inj-rollback-preserves-64'

# The 83/85 split: identical input must not report different codes per command.
run_mutation "split: 83 vs 85 by position" core/arfs.kr \
    '/if is_last != 0 { return ar_set_err(E_LEAF_TOO_LONG) }/d' \
    'FAIL: cat long leaf is E85'

# Shell codes must be READ BACK from ar_errno(), not printed from a constant --
# printing the constant keeps the message right even with the raise deleted.
run_mutation "wired: sh_usage raises 140" kernel.kr \
    '/^    ar_set_err(E_SH_USAGE)$/d' \
    'FAIL: mkdir usage reports E140'

# The fault injector's skip derivation. Same block either way, so only the
# skip-count readback can catch this one.
run_mutation "derivation: inj-create skip count" core/arfs.kr \
    's|bd_fail_arm(BD_OP_WRITE, 2, 1, E_BD_IO_WRITE), "inj-create-arm"|bd_fail_arm(BD_OP_WRITE, 2, 0, E_BD_IO_WRITE), "inj-create-arm"|' \
    'ERRTEST FAIL: inj-create-fired-at-inode-table'

# The ARX loader parses untrusted input in a kernel with no MMU, so its
# validation is the highest-consequence code in the tree. Note the first row's
# expected label is a MISSING "ARXTEST OK" rather than a FAIL line: without the
# size>limit guard the kernel dies mid-memcpy and prints nothing further. That
# death IS the corruption the guard prevents.
run_mutation "arx: range_ok size>limit guard" core/arx.kr \
    '/if size > limit { return 0 }/d' \
    'FAIL: arxtest self-check'

run_mutation "arx: entry must be in an X segment" core/arx.kr \
    's|    if entry_ok == 0 { return ar_set_err(E_ARX_ENTRY) }|    entry_ok = 1|' \
    'ARXTEST FAIL: reject-entry-outside-x-seg'

# The fence that stops a Stage 1 loader mis-loading a later-stage file.
run_mutation "arx: MANDATORY unknown-table fence" core/arx.kr \
    's|if (load32(t + T_FLAGS) \& ARX_TFLAG_MANDATORY) != 0 {|if 0 != 0 {|' \
    'ARXTEST FAIL: reject-unknown-mandatory'

run_mutation "arx: image_size cap" core/arx.kr \
    '/if image_size > ARX_MAX_IMAGE { return ar_set_err(E_ARX_IMAGE_SIZE) }/d' \
    'ARXTEST FAIL: reject-image-too-big'

# The only row that proves rip-relative fidelity: a real krc-produced container
# whose program writes a static and calls another function. arxtest's other
# payload is hand-assembled and deliberately cannot show this.
run_mutation "arx: e2e real-program result" tests/fixtures/arx_e2e_fixture.kr \
    's|static uint64 ARX_E2E_EXPECT = 28961|static uint64 ARX_E2E_EXPECT = 28962|' \
    'ARXTEST FAIL: e2e-rip-relative-result'

# The indirect tier. The first row is the one that matters most: a SYMMETRIC
# off-by-one (idx 12 -> entry 1 in both helpers) passes every functional
# assertion -- writes and reads agree, block counts are unchanged -- and would
# surface only at the 1036-block cap as a store four bytes past IND_BUF. Only
# the structural entry0/entry1 check reddens.
run_mutation "arfs: indirect idx off-by-one" core/arfs.kr \
    's|return load32(IND_BUF + (idx - FILE_DIRECT) \* 4)|return load32(IND_BUF + (idx - FILE_DIRECT + 1) * 4)|; s|uint64 slot = (idx - FILE_DIRECT) \* 4|uint64 slot = (idx - FILE_DIRECT + 1) * 4|' \
    'ERRTEST FAIL: big-indirect-entry0-nonzero'

# Leaking the block that held the pointers has no functional symptom at all.
#
# RE-AIMED, and the guard is why. fs_truncate_i was reordered to commit before
# freeing, which deleted the `ifreed`/`efreed` locals these two patterns named --
# so sed matched nothing, the mutation was never applied, and both rows passed
# on an unmutated tree. The guard reported exactly that ("sed matched nothing --
# mutation not applied, guard is blind") rather than going quietly green, which
# is the entire reason it prints that instead of a bare PASS.
run_mutation "arfs: truncate leaks the indirect block" core/arfs.kr \
    's|        if blk_free(ind_snap) == 0 { leaked = 1 }|        if 1 == 0 { leaked = 1 }|' \
    'ERRTEST FAIL: big-truncate-blocks-restored'

# Leaking the data blocks the tier points at.
run_mutation "arfs: truncate skips the entry loop" core/arfs.kr \
    's|                    if blk_free(eb) == 0 { leaked = 1 }|                    if 1 == 0 { leaked = 1 }|' \
    'ERRTEST FAIL: big-truncate-blocks-restored'

# Stage 1.5: the program reaching back into the kernel. Mutating the ROUTING is
# the sharpest check -- it keeps every structural assertion true while making
# the call land on the wrong kernel function, which is the failure a syscall ABI
# is most likely to ship with.
#
# THIS ROW USED TO MUTATE core/arx.kr, shifting the services-table pointer the
# loader hands the program by one slot. That stopped reddening anything the
# moment the guest side moved to int 0x80: the programs no longer read the
# table, so the pointer can be any value at all. The guard caught it -- the row
# went red for "the mutation produced no failure", which is exactly the state a
# vacuity guard exists to find, and it is worth recording that it was found that
# way rather than by anyone noticing.
#
# The dispatcher is where the routing lives now. 5 and 6 are the sharpest pair
# available: file_close and file_size are adjacent, both take a bare handle, and
# both return a plausible number -- so nothing structural notices, and only the
# program's computed result moves.
run_mutation "svc: the dispatcher routes to the wrong slot" core/syscall.kr \
    's|if n == 6  { return svc_f_size(a1) }|if n == 6  { return svc_f_close(a1) }|' \
    'ARXTEST FAIL: svc-program-result'

# Unknown flag bits must be refused, not ignored -- the fence that stops this
# loader silently mis-running an artifact from a later stage.
run_mutation "arx: unknown flag bits ignored" core/arx.kr \
    's|    if (hflags \& ~ARX_FLAGS_KNOWN) != 0 { return ar_set_err(E_ARX_FLAGS_UNKNOWN) }||' \
    'ARXTEST FAIL: reject-unknown-flag-bits'

# --- 3. stress ---------------------------------------------------------------
# Churn well past the inode table's 256 slots in aggregate, nest to near the
# depth cap, remove everything, then let fstest check the leak invariants. A
# rollback that leaks would show up here as exhaustion even if no single
# operation looks wrong.
echo "=== 3. stress (churn + deep tree + leak invariants) ==="
IMG="$WORK/stress.img"
if ! "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image \
        --stack-top=0x3F0000 --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1; then
    bad "stress build"
else
    {
        printf '\n'
        # Three churn passes over 60 files: create, fill, delete. Any per-op
        # leak compounds across 180 create/destroy cycles.
        for pass in 1 2 3; do
            for i in $(seq 1 60); do printf 'touch /f%d\n' "$i"; done
            for i in $(seq 1 60); do printf 'write /f%d data%d\n' "$i" "$i"; done
            for i in $(seq 1 60); do printf 'rm /f%d\n' "$i"; done
        done
        # Nest to 25 (cap is 30), then unwind with rm -r from the root.
        printf 'cd /\n'
        for i in $(seq 1 25); do printf 'mkdir d%d\ncd d%d\n' "$i" "$i"; done
        printf 'cd /\nrm -r /d1\nls /\n'
        # fstest reformats and checks every leak/consistency invariant.
        printf 'fstest\n'
    } > "$WORK/stress.in"
    # Piped as-is: the file already holds real newlines, and command
    # substitution would strip the trailing one, so the final `fstest` line
    # would never be submitted and its result would look like a failure.
    timeout 240 qemu-system-x86_64 \
        -no-reboot -display none -serial stdio -kernel "$IMG" < "$WORK/stress.in" 2>/dev/null \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$WORK/stress.out"

    if grep -q 'FSTEST OK' "$WORK/stress.out"; then
        ok "stress: fstest invariants hold after churn"
    else
        bad "stress: fstest did not report OK"
        grep -E 'FSTEST FAIL|EXCEPTION|PANIC' "$WORK/stress.out" | sort -u | head -5 | sed 's/^/      /'
    fi
    # A crash mid-stress is the #GP class of bug, which no assertion catches.
    if grep -qE 'EXCEPTION|PANIC' "$WORK/stress.out"; then
        bad "stress: kernel fault during churn"
        grep -E 'EXCEPTION|PANIC' "$WORK/stress.out" | head -3 | sed 's/^/      /'
    else
        ok "stress: no kernel fault"
    fi
    # Churn must not exhaust the volume: the last pass has to still work.
    if grep -qE 'no free inode|no free block|E4[01]\)' "$WORK/stress.out"; then
        bad "stress: resource exhaustion (a leak compounding across passes)"
        grep -E 'no free inode|no free block' "$WORK/stress.out" | head -3 | sed 's/^/      /'
    else
        ok "stress: no resource exhaustion across 180 create/destroy cycles"
    fi
fi

# --- 4. the campaigns' own baselines -------------------------------------------
# A MUTATION CAMPAIGN CAN ROT WITHOUT ANYONE NOTICING, and one did. mutate_tlsconn.sh
# asserted "an RSA certificate with a matching pin is refused" -- true until RSA
# verification landed, false for the two commits after, and invisible because a campaign
# whose baseline fails prints nothing and stops. Nobody runs thirteen half-hour campaigns
# to find out that one of them never started.
#
# So the hard gate runs every campaign as far as its baseline and no further. That is the
# expensive part made cheap: it proves each campaign still MEASURES something, without
# sitting through the mutants. tools/check_mutants.py covers the other half of the same
# rot -- anchors that have drifted off the code they were written for.
echo "=== 4. every mutation campaign's baseline still holds ==="
# THE LIST IS CHECKED AGAINST THE FILESYSTEM FIRST. A name that no longer
# matches a campaign excuses nothing and would sit here unnoticed, which is the
# same rot this section exists to catch one level up.
for hname in $HANDSET_CAMPAIGNS $PHONE_IMAGE_CAMPAIGNS; do
    [ -f "$DIR/tools/$hname.sh" ] || bad "handset skip list names $hname, which is not a campaign"
done
for mut in "$DIR"/tools/mutate_*.sh; do
    mname="$(basename "$mut" .sh)"
    if [ -n "$HANDSET_OFF" ] && printf '%s' " $HANDSET_CAMPAIGNS " | grep -q " $mname "; then
        nrun "$mname baseline -- needs the handset, and $HANDSET_OFF"
        continue
    fi
    if printf '%s' " $PHONE_IMAGE_CAMPAIGNS " | grep -q " $mname " && [ ! -f "$DIR/build-phone/Image" ]; then
        if [ -n "${APEX_NO_HANDSET:-}" ]; then
            nrun "$mname baseline -- needs build-phone/Image (phone-os-project), and APEX_NO_HANDSET is set"
        elif [ ! -d "$PHONE_OS_DIR" ]; then
            nrun "$mname baseline -- needs build-phone/Image, and phone-os-project is absent"
        else
            bad "$mname baseline -- build-phone/Image is absent; without it the campaign measures nothing"
        fi
        continue
    fi
    # THE YES GOES BACK ONLY HERE, on a listed handset campaign's own command
    # line (see the top of this file). Every other campaign runs without it.
    if printf '%s' " $HANDSET_CAMPAIGNS " | grep -q " $mname "; then
        env APEX_HANDSET="$HS_YES" APEX_FLASH="$HS_FLASH" APEX_MUTANT="$HS_MUTANT" MUTATE_BASELINE_ONLY=1 "$mut" >"$WORK/$mname.log" 2>&1
    else
        MUTATE_BASELINE_ONLY=1 "$mut" >"$WORK/$mname.log" 2>&1
    fi
    if [ $? = 0 ]; then
        ok "$mname baseline"
    else
        bad "$mname baseline"
        sed -n '1,6p' "$WORK/$mname.log" | sed 's/^/      /'
    fi
done

# --- 4b. handset rows a person runs ---------------------------------------------
# NOT CAMPAIGNS, AND NOT TYPED BY THIS GATE. Each is proved on the phone by hand,
# at the USER STOP of the plan that added it, because it touches the owner's
# volume or the write latch; no script here may talk to the phone for it. It is
# NAMED and COUNTED as a skip on every run, whatever APEX_HANDSET says, so
# the tally line says what this run did not measure rather than reading as a
# clean sweep. One row per line.
# (Not "read-only": on a normal boot the journal holds the UFS write latch OPEN.
# A plain fsck writes nothing because CHECK mode has no write in it.)
HANDSET_ROWS="phone fsck writes nothing on userdata and fsck fix is refused with 338 without ufs mount rw"
echo "=== 4b. handset rows a person runs (declared skips) ==="
while IFS= read -r hrow; do
    [ -n "$hrow" ] || continue
    if [ -n "$HANDSET_OFF" ]; then
        nrun "$hrow -- needs the handset, and $HANDSET_OFF"
    else
        nrun "$hrow -- run by hand at its plan's USER STOP; this gate does not reach the phone"
    fi
done <<< "$HANDSET_ROWS"

# --- 5. the fixed point, from ring 3 -------------------------------------------
# Stage 1b acceptance #1, and the most expensive single claim in this tree: krc
# at CPL 3 compiles its own 75 000-line source and reproduces the host compiler
# byte for byte, with the same compile in ring 0 as the control.
#
# HERE RATHER THAN IN test.sh because that session runs under `timeout 10` and
# each compile is ~6 s of TCG. Here rather than nowhere because "it worked when
# I ran it" is how the services-table mutation in section 2 rotted -- and this
# is the row that would notice a syscall starting to return subtly wrong values,
# which nothing else in this gate can see.
echo "=== 5. the fixed point, from ring 3 ==="
if bash "$DIR/tools/selfhost-ring3.sh" >"$WORK/selfhost3.log" 2>&1; then
    ok "krc self-hosts from ring 3, byte-identically"
    grep -E 'ring-3 syscalls|sum:' "$WORK/selfhost3.log" | sed 's/^/      /'
else
    bad "krc self-hosts from ring 3, byte-identically"
    sed -n '1,20p' "$WORK/selfhost3.log" | sed 's/^/      /'
fi

# THE SKIP COUNT IS ON THE TALLY LINE, not buried in the body. A run that
# skipped five campaigns measured less than one that skipped none, and the last
# line a reader looks at has to say which kind of run it was.
if [ "$SKIP" -eq 0 ]; then
    echo "=== HARD GATE: $PASS passed, $FAIL failed ==="
else
    echo "=== HARD GATE: $PASS passed, $FAIL failed, $SKIP skipped ==="
fi
[ "$FAIL" -eq 0 ]
