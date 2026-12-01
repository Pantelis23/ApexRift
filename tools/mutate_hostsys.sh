#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for tools/hostsys.kr.
#
# THE ONLY FAILURE MODE THAT MATTERS HERE IS A WRONG NUMBER, and it is the one
# no static check can see: syscall 17 instead of 16 is a perfectly formed
# syscall. `syscall_raw` means krc owns the lowering, so there is no register bet
# and no hand-assembled instruction left to verify -- what is left to get wrong
# is the table, and the flags.
#
# The judge is tools/hostsys_witness.kr, which exercises the layer against
# outcomes only the real kernel produces: bytes read back matching bytes
# written, ENOTTY from ioctl on a regular file, ENOENT from a missing path,
# EBADF from a double close, and a monotonic clock that advances by the length of
# a sleep.
#
# THIS CAMPAIGN CHANGED THE WITNESS RATHER THAN THE VERDICT. The first run
# killed 14 of 26 and the twelve survivors were all real gaps in the test, not
# equivalent mutants:
#
#   read->17 and write->18 are pread64/pwrite64, indistinguishable from read and
#   write until a SECOND sequential call; O_CREAT->128 survived on a file the
#   previous run had left behind; O_WRONLY->2 needs a read that fails to be
#   detected; the short-write guard needed a write that actually fails; the errno
#   predicate needed to be asked about its own boundaries; and TCGETS->TCSETS
#   plus all four termios masks needed a real tty, which /dev/ptmx provides on
#   every Linux. Every one of those became a row.
#
# ONE MUTANT IS LEFT IN EQUIV and it is genuinely unobservable here rather than
# merely inconvenient -- see the comment on that entry.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/tools/hostsys.kr"
BIN="${TMPDIR:-/tmp}/mutate_hostsys_witness"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$BIN"' EXIT

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
        "$DIR/tools/hostsys_witness.kr" -o "$BIN" >/dev/null 2>&1 || return 1
    chmod +x "$BIN"
    # timeout, because a mutated nanosleep number can block forever and a
    # mutated exit number can leave the process spinning -- both of which are
    # kills, not hangs of this script.
    timeout 30 "$BIN" >/dev/null 2>&1
}

# h_supported() returning 1 unconditionally is CORRECT on this host: this build
# IS Linux x86_64, so the guard and the mutant agree on every observable. Only a
# cross-build could tell them apart -- compiling the witness with --arch=arm64
# and running it under the static qemu-aarch64 (tools/qemu-user.sh) would kill it, at the cost of making
# this campaign depend on an emulator. Left in EQUIV with that trade stated,
# rather than dressed up as a kill.
EQUIV="every architecture is claimed to be Linux x86_64"

killed=0; survived=0; noop=0; equiv=0
mutate () {  # mutate <name> <old> <new>
    cp "$BAK" "$F"
    local name="$1" old="$2" new="$3" before after
    before=$(md5sum "$F" | cut -d' ' -f1)
    python3 - "$F" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    after=$(md5sum "$F" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then
        echo "  NO-OP:    $name  (anchor stale -- NOT a kill)"; noop=$((noop+1)); return
    fi
    if run; then
        if printf '%s' "$name" | grep -qE "^($EQUIV)$"; then
            echo "  not observable here (reasoned): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== baseline ==="
if run; then echo "  the witness passes unmutated"
else echo "  BASELINE FAILS -- fix that before reading anything below"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline has gone stale
# prints a wall of kills that mean nothing, which is how a broken expectation
# survives for commits at a time. The hard gate runs every campaign this far and
# no further, so that is caught in minutes instead of whenever someone next sits
# through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

echo "=== the syscall numbers ==="
mutate "read is 17, not 0" 'static uint64 SYS_READ          = 0' 'static uint64 SYS_READ          = 17'
mutate "write is 18, not 1" 'static uint64 SYS_WRITE         = 1' 'static uint64 SYS_WRITE         = 18'
mutate "open is 257 (openat), not 2" 'static uint64 SYS_OPEN          = 2' 'static uint64 SYS_OPEN          = 257'
mutate "close is 4, not 3" 'static uint64 SYS_CLOSE         = 3' 'static uint64 SYS_CLOSE         = 4'
mutate "ioctl is 17, not 16" 'static uint64 SYS_IOCTL         = 16' 'static uint64 SYS_IOCTL         = 17'
mutate "nanosleep is 34, not 35" 'static uint64 SYS_NANOSLEEP     = 35' 'static uint64 SYS_NANOSLEEP     = 34'
mutate "clock_gettime is 229, not 228" 'static uint64 SYS_CLOCK_GETTIME = 228' 'static uint64 SYS_CLOCK_GETTIME = 229'

mutate "access is 22, not 21" 'static uint64 SYS_ACCESS        = 21' 'static uint64 SYS_ACCESS        = 22'
mutate "unlink is 88, not 87" 'static uint64 SYS_UNLINK        = 87' 'static uint64 SYS_UNLINK        = 88'
mutate "h_exists opens the path instead of asking about it" 'fn h_exists(uint64 path) -> uint64 {
    if h_is_err(syscall_raw(SYS_ACCESS, path, 0, 0, 0, 0, 0)) != 0 { return 0 }
    return 1
}' 'fn h_exists(uint64 path) -> uint64 {
    return 1
}'

echo "=== the errno convention ==="
mutate "an error is anything above 0x7FFF... (half the address space)" 'fn h_is_err(uint64 r) -> uint64 { return is_errno(r) }' 'fn h_is_err(uint64 r) -> uint64 { if r > 0x7FFFFFFFFFFFFFFF { return 1 }  return 0 }'
mutate "nothing is ever an error" 'fn h_is_err(uint64 r) -> uint64 { return is_errno(r) }' 'fn h_is_err(uint64 r) -> uint64 { return 0 }'
mutate "errno is returned unnegated" 'fn h_errno(uint64 r) -> uint64 { return get_errno(r) }' 'fn h_errno(uint64 r) -> uint64 { return r }'

echo "=== open flags ==="
mutate "O_CREAT is 128, not 64" 'static uint64 O_CREAT    = 64' 'static uint64 O_CREAT    = 128'
mutate "O_TRUNC is 1024, not 512" 'static uint64 O_TRUNC    = 512' 'static uint64 O_TRUNC    = 1024'
mutate "O_WRONLY is 2 (O_RDWR), not 1" 'static uint64 O_WRONLY   = 1' 'static uint64 O_WRONLY   = 2'

echo "=== the short-write loop ==="
mutate "a short write is reported as the full count" '        if h_is_err(w) != 0 { return off }' '        if h_is_err(w) != 0 { return n }'
mutate "one write is assumed to be enough" '    uint64 off = 0
    uint64 spins = 0
    while off < n {' '    uint64 off = 0
    uint64 spins = 0
    while off < 0 {'

echo "=== the timespec layout ==="
mutate "seconds and nanoseconds are swapped" '    store64(H_TS, ms / 1000)
    store64(H_TS + 8, (ms % 1000) * 1000000)' '    store64(H_TS, (ms % 1000) * 1000000)
    store64(H_TS + 8, ms / 1000)'
mutate "the nanosecond field is milliseconds" '    store64(H_TS + 8, (ms % 1000) * 1000000)' '    store64(H_TS + 8, ms % 1000)'
mutate "the realtime read takes seconds from the nanosecond word" '    return load64(H_TS2)
}' '    return load64(H_TS2 + 8)
}'
mutate "the monotonic clock is not converted from nanoseconds" 'fn h_mono_ms() -> uint64 { return time_ns() / 1000000 }' 'fn h_mono_ms() -> uint64 { return time_ns() }'
mutate "CLOCK_REALTIME is 1 (monotonic)" 'static uint64 CLOCK_REALTIME  = 0' 'static uint64 CLOCK_REALTIME  = 1'

echo "=== the termios request codes and masks ==="
mutate "TCGETS is 0x5402 (TCSETS)" 'static uint64 TCGETS = 0x5401' 'static uint64 TCGETS = 0x5402'
mutate "the iflag mask keeps IXON" 'load32(H_TIO + T_IFLAG) & 0xFFFFEA1D' 'load32(H_TIO + T_IFLAG) & 0xFFFFEE1D'
mutate "the lflag mask keeps ECHO" 'load32(H_TIO + T_LFLAG) & 0xFFFF7FB4' 'load32(H_TIO + T_LFLAG) & 0xFFFF7FBC'
mutate "the cflag stops setting CLOCAL and CREAD" 'load32(H_TIO + T_CFLAG) | 0x880' 'load32(H_TIO + T_CFLAG) | 0'
mutate "VMIN is 1 rather than 0" '    store8(H_TIO + T_CC + VMIN, 0)' '    store8(H_TIO + T_CC + VMIN, 1)'

echo "=== the arch guard ==="
mutate "every architecture is claimed to be Linux x86_64" 'fn h_supported() -> uint64 {
    if get_arch_id() == 1 { return 1 }
    return 0
}' 'fn h_supported() -> uint64 {
    return 1
}'

echo "=== killed=$killed not-observable=$equiv survived=$survived no-op=$noop ==="
[ "$survived" = 0 ] && [ "$noop" = 0 ]
