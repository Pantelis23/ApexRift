#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/check_perf.sh -- the rows for the `perf` instruments (test.sh section perf; mutants:
# tools/mutate_perf.sh).
#
# usage: tools/check_perf.sh            (IMG=<kernel image> to use a prebuilt one; else kernel.kr is built)
#
# ONE BOOT under TCG runs tools/perf_prog.kr three ways -- instruments off, `perf trapbench`, then
# `perf trace` + `perf prof 1000` -- and `perf dump`s to a -debugcon file. Every row is judged from
# NUMBERS whose right value is known without the instrument: the program's syscall and allocation
# counts are fixed by its source (tools/perf_prog.kr), the replay is checked by tools/allocreplay.kr
# against the guest's own offsets and heap digest, and the tick count is checked against the TSC.
# Each row prints `<ID>: ok <detail>` or `<ID>: FAIL <detail>`; the last line is
# `check_perf: <ok>/<rows> ok, <bad> bad`, and the exit status is 0 only when bad is 0 and every row ran.
#
#   P1  the syscall histogram is the syscalls: its slots sum to the kernel's own ring-3 count, and to
#       the 740 the program's source makes
#   P2  the slots are the right slots: mem_alloc 401 and mem_free 335, as the source makes
#   P2b the handler cycles are the handlers': all slots' together <= the run's, con_write's > 0,
#       mem_alloc's > mem_free's, and none charged to slot 0
#   P3  allocreplay replays the guest's trace on the host: every allocation at the guest's offset and
#       the final heap digest equal (REPLAY MATCH, exit 0). The dump is taken after `perf off` and a
#       trapbench that allocates in the arena, so the digest must be the one fixed at `perf off`
#   P4  the replay checks are live: an allocation offset tampered in a copy of the dump is E561, and so
#       is the guest's digest tampered alone
#   P5  the guest's allocator instrument and the host replay agree exactly: allocations, bytes asked
#       (before rounding: a trace that recorded rounded sizes replays identically and only this sees it)
#       and bytes poisoned;
#       and the cycle split is nested: search, poison and peak walk each > 0, their sum <= the allocations' total
#   P6  the sampler: samples taken, none lost, at most 5% in kernel mode (the launch and the teardown
#       inside the run bracket are kernel code; a syscall is not, IF is clear), and at 1000 Hz tick_count still runs
#       at 100 Hz (ticks x tsc_hz / 100 within 30% of the run's cycles)
#   P7  the profile names the hot function: pp_burn has the most samples, and none fall outside the image
#   P8  off is off: a run before `perf on` counts no syscall and no allocation, but the always-on run
#       bracket still timed it
#   P8b off puts the machine back: after `perf off` a run counts nothing more and tick_count is at
#       100 Hz again against the TSC
#   P9  perf prof refuses a rate the tick cannot divide (50 and 150: E556)
#   P10 trapbench: an int 0x80 round trip costs more than the loop around it, and SYSCALL was timed
#       through its own door (more than the loop, and under 2/3 of int 0x80: it measures about half
#       under both TCG and KVM. A bare "less than" let the mutant that times int 0x80 twice through
#       on a coin flip, two medians of the same door differing only by noise)
#   P11 the arena's running in-use counter (core/arena.kr arena_used, what arena_note_peak reads since
#       perf-mem Task 2) equals its oracle, the full walk: in the host replay after EVERY operation of the
#       guest's trace, with the peak it kept equal to the walk's and to the guest's (COUNTER MATCH); in
#       the guest, `perf show` after the runs reads heap_live = heap_inuse, and arena_reclaim's check at
#       every program exit ran (checks > 0) and never disagreed (bad 0), so the peak is not marked
#       inexact (arena_peak_inexact 0)
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
W="$(mktemp -d -p /var/tmp ax-perf-chk.XXXXXX)"
trap 'rm -rf "$W"' EXIT
OK=0; BAD=0; ROWS=13
row() { # <id> <0|1> <detail>
    if [ "$2" = 1 ]; then OK=$((OK+1)); echo "$1: ok $3"; else BAD=$((BAD+1)); echo "$1: FAIL $3"; fi
}
finish() { echo "check_perf: $OK/$ROWS ok, $BAD bad"; [ "$BAD" = 0 ] && [ "$OK" = "$ROWS" ]; exit $?; }

if [ -z "${IMG:-}" ]; then
    IMG="$W/apexrift.img"
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000 \
        "$DIR/kernel.kr" -o "$IMG" >"$W/k.log" 2>&1 || { echo "check_perf: kernel.kr does not compile"; tail -5 "$W/k.log"; BAD=$ROWS; finish; }
fi
cat "$DIR/tools/perf_prog.kr" "$DIR/tools/krc_shim.kr" > "$W/pp.kr"
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=arx "$W/pp.kr" -o "$W/pp.arx" >"$W/pp.log" 2>&1 \
    && "$KRC" --asm-strict --arch=x86_64 --target=none --emit=asm "$W/pp.kr" -o "$W/pp.s" >>"$W/pp.log" 2>&1 \
    && "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/tools/allocreplay.kr" -o "$W/allocreplay" >>"$W/pp.log" 2>&1 \
    || { echo "check_perf: the program or allocreplay does not compile"; tail -5 "$W/pp.log"; BAD=$ROWS; finish; }

OUT="$(printf '\nmkdir /bin\nimport opt/pp /bin/pp\necho PP_OFF\nrun /bin/pp\nperf show\necho PP_BENCH\nperf trapbench\necho PP_PROF\nperf prof 50\nperf prof 150\nperf trace\nperf prof 1000\nrun /bin/pp\nperf off\nperf trapbench\nperf show\nperf dump\necho PP_AFTER\nrun /bin/pp\nperf show\necho PP_END\npoweroff\n' \
    | timeout 300 qemu-system-x86_64 -m 1024 -no-reboot -display none -serial stdio -nic none \
        -kernel "$IMG" -fw_cfg "name=opt/pp,file=$W/pp.arx" -debugcon "file:$W/dump.bin" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g')"
printf '%s\n' "$OUT" > "$W/serial.txt"
SEG_OFF="$(printf '%s\n' "$OUT" | sed -n '/^PP_OFF$/,/^PP_BENCH$/p')"
SEG_BENCH="$(printf '%s\n' "$OUT" | sed -n '/^PP_BENCH$/,/^PP_PROF$/p')"
SEG_PROF="$(printf '%s\n' "$OUT" | sed -n '/^PP_PROF$/,/^PP_AFTER$/p')"
SEG_AFTER="$(printf '%s\n' "$OUT" | sed -n '/^PP_AFTER$/,/^PP_END$/p')"
CHK="$(python3 -I "$DIR/tools/perf_report.py" "$W/dump.bin" --check 2>&1)"
kv() { printf '%s\n' "$CHK" | tr ' ' '\n' | sed -n "s/^$1=//p"; }

# P1
R3="$(printf '%s\n' "$SEG_PROF" | sed -n 's/^ring-3 syscalls: \([0-9]*\).*/\1/p' | head -1)"
HS="$(kv hist_sum)"
if [ -n "$HS" ] && [ "$HS" = "${R3:-x}" ] && [ "$HS" = 740 ]; then
    row P1 1 "histogram sum $HS = the kernel's ring-3 count = the source's 740"
else
    row P1 0 "histogram sum '${HS}', ring-3 count '${R3}', the source makes 740 [$CHK]"
fi
# P2
if [ "$(kv alloc_slot)" = 401 ] && [ "$(kv free_slot)" = 335 ]; then
    row P2 1 "mem_alloc 401, mem_free 335"
else
    row P2 0 "mem_alloc '$(kv alloc_slot)' (want 401), mem_free '$(kv free_slot)' (want 335)"
fi
# P2b: THE CYCLES, not only the counts. Every handler's cycles together fit inside the run's; the
# one con_write was timed; mem_alloc (search, poison, peak walk) costs more than mem_free (a flag);
# and nothing was charged to slot 0, which the program never calls. (Not "mem_alloc >= arena_alloc":
# the launch makes 3 arena allocations of its own, outside any syscall -- 404 against 401 -- and
# arena_alloc's clock counts those too.)
HC="$(kv hist_cyc)"; WC="$(kv conw_cyc)"; MC="$(kv alloc_slot_cyc)"; FC0="$(kv free_slot_cyc)"; RC0="$(kv run_cyc)"
if [ -n "$HC" ] && [ -n "$MC" ] && [ -n "$FC0" ] && [ "$HC" -gt 0 ] && [ "$HC" -le "${RC0:-0}" ] && [ "$MC" -gt "$FC0" ] \
   && [ "${WC:-0}" -gt 0 ] && [ "$(kv bad_slot_cyc)" = 0 ]; then
    row P2b 1 "handler cycles: all $HC <= run $RC0, con_write $WC, mem_alloc $MC > mem_free $FC0, slot 0 none"
else
    row P2b 0 "all '$HC' vs run '$RC0', con_write '$WC', mem_alloc '$MC' vs mem_free '$FC0', slot 0 '$(kv bad_slot_cyc)'"
fi
# P3 (the dump is taken after `perf off` and a trapbench that allocates in the arena: the digest the
# replay must reach is the one fixed when the trace stopped)
RP="$("$W/allocreplay" "$W/dump.bin" --stats 2>&1)"; RPRC=$?
if [ "$RPRC" = 0 ] && printf '%s\n' "$RP" | grep -q '^allocreplay: REPLAY MATCH'; then
    row P3 1 "$(printf '%s\n' "$RP" | grep '^allocreplay: final' | head -1)"
else
    row P3 0 "allocreplay rc $RPRC: $(printf '%s\n' "$RP" | head -3 | tr '\n' ' ')"
fi
# P4: two tampered copies. The first ALLOC record's offset (op 1) gets 16 added; then, separately,
# PHDR word 13 (the guest's digest) gets one bit flipped.
python3 -I - "$W/dump.bin" "$W/t1.bin" "$W/t2.bin" <<'PY'
import struct, sys
d = bytearray(open(sys.argv[1], "rb").read())
w = lambda i: struct.unpack_from("<Q", d, i * 8)[0]
i, sec = 1, {}
while i + 2 <= len(d) // 8:
    t, n = w(i), w(i + 1); sec[t] = i + 2; i += 2 + n
    if t == int.from_bytes(b"END".ljust(8, b"\0"), "little"): break
tr = sec[int.from_bytes(b"PTRCE".ljust(8, b"\0"), "little")]
hd = sec[int.from_bytes(b"PHDR".ljust(8, b"\0"), "little")]
a = bytearray(d); k = 0
while w(tr + 3 * k) != 1: k += 1
struct.pack_into("<Q", a, (tr + 3 * k + 2) * 8, w(tr + 3 * k + 2) + 16)
open(sys.argv[2], "wb").write(a)
b = bytearray(d)
struct.pack_into("<Q", b, (hd + 13) * 8, w(hd + 13) ^ 1)
open(sys.argv[3], "wb").write(b)
PY
T1="$("$W/allocreplay" "$W/t1.bin" 2>&1)"; T1RC=$?
T2="$("$W/allocreplay" "$W/t2.bin" 2>&1)"; T2RC=$?
if [ "$T1RC" = 1 ] && printf '%s\n' "$T1" | grep -q "E561 diverged at record .* (an allocation's offset)" \
   && [ "$T2RC" = 1 ] && printf '%s\n' "$T2" | grep -q "E561 diverged at record .* (the final heap digest)"; then
    row P4 1 "a tampered offset and a tampered digest are both E561"
else
    row P4 0 "tampered offset rc $T1RC [$T1]; tampered digest rc $T2RC [$T2]"
fi
# P5
RA="$(printf '%s\n' "$RP" | sed -n 's/^allocreplay: allocs \([0-9]*\) .*/\1/p')"
RQ="$(printf '%s\n' "$RP" | sed -n 's/^allocreplay: allocs .* requested_bytes \([0-9]*\)$/\1/p')"
RB="$(printf '%s\n' "$RP" | sed -n 's/^stats: bytes poisoned \([0-9]*\) .*/\1/p')"
# and the split is a split: search, poison and the peak walk each timed (> 0), and nested inside the
# allocation's own time, so their sum cannot exceed it
AC="$(kv alloc_cyc)"; FC="$(kv fit_cyc)"; PC="$(kv poison_cyc)"; KC="$(kv peak_cyc)"; CC="$(kv coal_cyc)"
if [ -n "$RA" ] && [ "$RA" = "$(kv alloc_n)" ] && [ -n "$RQ" ] && [ "$RQ" = "$(kv req_bytes)" ] && [ -n "$RB" ] && [ "$RB" = "$(kv poison_bytes)" ] && [ "$RB" -gt 0 ] \
   && [ "${FC:-0}" -gt 0 ] && [ "${PC:-0}" -gt 0 ] && [ "${KC:-0}" -gt 0 ] && [ $(( FC + PC + KC + CC )) -le "${AC:-0}" ]; then
    row P5 1 "guest and replay: $RA allocations of $RQ bytes asked, $RB bytes poisoned; search $FC + poison $PC + peak walk $KC <= $AC cycles"
else
    row P5 0 "guest alloc_n '$(kv alloc_n)' asked '$(kv req_bytes)' (replay '$RQ') poison '$(kv poison_bytes)'; replay allocs '$RA' poison '$RB'; cycles fit '$FC' poison '$PC' peak '$KC' coal '$CC' of '$AC'"
fi
# P6
SN="$(kv smp_n)"; TK="$(kv run_ticks)"; CY="$(kv run_cyc)"; HZ="$(kv tsc_hz)"
P6OK=0
if [ -n "$SN" ] && [ "$SN" -gt 0 ] && [ "$(kv smp_lost)" = 0 ] && [ $(( $(kv smp_kernel) * 20 )) -le "$SN" ] && [ "$(kv prof_hz)" = 1000 ] \
   && [ -n "$TK" ] && [ "$TK" -gt 0 ] && [ -n "$HZ" ] && [ "$HZ" -gt 0 ]; then
    EXP=$(( CY * 100 / HZ ))
    [ "$EXP" -gt 0 ] && [ $(( TK * 100 )) -ge $(( EXP * 70 )) ] && [ $(( TK * 100 )) -le $(( EXP * 130 + 100 )) ] && P6OK=1
fi
row P6 "$P6OK" "samples $SN (lost $(kv smp_lost), kernel $(kv smp_kernel)) at $(kv prof_hz) Hz; ticks $TK against ${EXP:-?} from the TSC"
# P7
PR="$(python3 -I "$DIR/tools/perf_report.py" "$W/dump.bin" --arx "$W/pp.arx" --asm "$W/pp.s" --top 3 2>&1)"
TOPF="$(printf '%s\n' "$PR" | sed -n '/^| rank | function |/,$p' | sed -n 's/^| 1 | \([A-Za-z0-9_]*\) |.*/\1/p')"
if [ "$TOPF" = pp_burn ] && printf '%s\n' "$PR" | grep -q '; 0 samples outside the image$'; then
    row P7 1 "the hottest function is pp_burn and every sample mapped"
else
    row P7 0 "hottest '$TOPF' (want pp_burn): $(printf '%s\n' "$PR" | sed -n '/^symbols:/,$p' | head -5 | tr '\n' ' ')"
fi
# P8
OFFN="$(printf '%s\n' "$SEG_OFF" | sed -n 's/^perf sys_total_n *\([0-9]*\)$/\1/p')"
OFFA="$(printf '%s\n' "$SEG_OFF" | sed -n 's/^perf alloc_n *\([0-9]*\)$/\1/p')"
OFFC="$(printf '%s\n' "$SEG_OFF" | sed -n 's/^perf last_run_cycles *\([0-9]*\)$/\1/p')"
if [ "$OFFN" = 0 ] && [ "$OFFA" = 0 ] && [ -n "$OFFC" ] && [ "$OFFC" -gt 0 ] && printf '%s\n' "$SEG_OFF" | grep -q '^perf instruments *on=0 trace=0/lost 0 prof_hz=0$'; then
    row P8 1 "off: 0 syscalls and 0 allocations counted, the run still timed ($OFFC cycles)"
else
    row P8 0 "off: syscalls '$OFFN', allocations '$OFFA', run cycles '$OFFC'"
fi
# P8b: `perf off` puts the machine back. After it, the same program runs with every instrument off:
# nothing more is counted (the arena's clock hook is cleared) and tick_count is back at 100 Hz
# against the TSC (the PIT reprogrammed, the divisor 1).
AFN="$(printf '%s\n' "$SEG_AFTER" | sed -n 's/^perf sys_total_n *\([0-9]*\)$/\1/p')"
AFA="$(printf '%s\n' "$SEG_AFTER" | sed -n 's/^perf alloc_n *\([0-9]*\)$/\1/p')"
AFC="$(printf '%s\n' "$SEG_AFTER" | sed -n 's/^perf last_run_cycles *\([0-9]*\)$/\1/p')"
AFT="$(printf '%s\n' "$SEG_AFTER" | sed -n 's/^perf last_run_ticks *\([0-9]*\)$/\1/p')"
PRN="$(printf '%s\n' "$SEG_PROF" | sed -n 's/^perf sys_total_n *\([0-9]*\)$/\1/p')"
PRA="$(printf '%s\n' "$SEG_PROF" | sed -n 's/^perf alloc_n *\([0-9]*\)$/\1/p')"
P8BOK=0
if [ -n "$AFN" ] && [ "$AFN" = "$PRN" ] && [ -n "$AFA" ] && [ "$AFA" = "$PRA" ] && [ -n "$AFC" ] && [ -n "$AFT" ] && [ -n "$HZ" ] && [ "$HZ" -gt 0 ]; then
    AEXP=$(( AFC * 100 / HZ ))
    [ "$AEXP" -gt 0 ] && [ $(( AFT * 100 )) -ge $(( AEXP * 70 )) ] && [ $(( AFT * 100 )) -le $(( AEXP * 130 + 100 )) ] && P8BOK=1
fi
row P8b "$P8BOK" "after perf off: syscalls $AFN (was $PRN), allocations $AFA (was $PRA); ticks $AFT against ${AEXP:-?} at 100 Hz from the TSC"
# P9
N556="$(printf '%s\n' "$SEG_PROF" | grep -c '^perf: .*(E556)$')"
if [ "$N556" = 2 ] && printf '%s\n' "$SEG_PROF" | grep -q '^perf: prof hz=1000$'; then
    row P9 1 "50 and 150 refused with E556, 1000 taken"
else
    row P9 0 "E556 lines $N556 (want 2): $(printf '%s\n' "$SEG_PROF" | grep '^perf' | head -4 | tr '\n' ' ')"
fi
# P10
TB="$(printf '%s\n' "$SEG_BENCH" | grep '^perf trapbench n=')"
TI="$(printf '%s\n' "$TB" | sed -n 's/.* int80=\([0-9]*\) .*/\1/p')"
TS="$(printf '%s\n' "$TB" | sed -n 's/.* syscall=\([0-9]*\) .*/\1/p')"
TL="$(printf '%s\n' "$TB" | sed -n 's/.* loop=\([0-9]*\)$/\1/p')"
if [ -n "$TI" ] && [ -n "$TL" ] && [ -n "$TS" ] && [ "$TI" -gt $(( TL * 4 )) ] && [ "$TS" -gt "$TL" ] && [ $(( TS * 3 )) -lt $(( TI * 2 )) ] && [ "$TL" -gt 0 ]; then
    row P10 1 "int 0x80 $TI cycles, SYSCALL $TS (under 2/3 of it, so it was the SYSCALL door), loop $TL"
else
    row P10 0 "trapbench line '$TB'"
fi
# P11 (the replayed run makes 401 allocations and 335 frees of its own plus the launch's: > 700 checks)
RPC="$(printf '%s\n' "$RP" | grep '^allocreplay: COUNTER MATCH ')"
RPK="$(printf '%s\n' "$RPC" | sed -n 's/.* checks \([0-9]*\) .*/\1/p')"
RPP="$(printf '%s\n' "$RPC" | sed -n 's/.* peak \([0-9]*\) guest_peak.*/\1/p')"
RPG="$(printf '%s\n' "$RPC" | sed -n 's/.* guest_peak \([0-9]*\)$/\1/p')"
SHOW="$(printf '%s\n' "$SEG_PROF" | sed -n '/^PP_PROF$/,$p')"
GIU="$(printf '%s\n' "$SHOW" | sed -n 's/^perf heap_inuse *\([0-9]*\)$/\1/p' | tail -1)"
GLV="$(printf '%s\n' "$SHOW" | sed -n 's/^perf heap_live *\([0-9]*\)$/\1/p' | tail -1)"
GLC="$(printf '%s\n' "$SHOW" | sed -n 's/^perf heap_live_checks *\([0-9]*\)$/\1/p' | tail -1)"
GLB="$(printf '%s\n' "$SHOW" | sed -n 's/^perf heap_live_bad *\([0-9]*\)$/\1/p' | tail -1)"
GPI="$(printf '%s\n' "$SHOW" | sed -n 's/^perf arena_peak_inexact *\([0-9]*\)$/\1/p' | tail -1)"
if [ "$RPRC" = 0 ] && [ -n "$RPK" ] && [ "$RPK" -gt 700 ] && [ -n "$RPP" ] && [ "$RPP" -gt 0 ] && [ "$RPP" = "$RPG" ] \
   && [ -n "$GIU" ] && [ "$GIU" = "$GLV" ] && [ -n "$GLC" ] && [ "$GLC" -gt 0 ] && [ "$GLB" = 0 ] && [ "$GPI" = 0 ]; then
    row P11 1 "replay: counter = walk at $RPK checks, peak $RPP = the guest's; guest: live $GLV = walk $GIU, $GLC exit checks, 0 bad, peak exact"
else
    row P11 0 "replay rc $RPRC [$RPC]; guest heap_live '$GLV' heap_inuse '$GIU' checks '$GLC' bad '$GLB' inexact '$GPI'"
fi
finish
