#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/arsh-windows.sh -- the WINDOWS arsh client, built from tools/arshcli.kr
# and run under Wine against the Linux build of the same source.
#
# WHAT THIS IS FOR. tools/arshcli.kr's client core runs on KernRift's portable
# std/sys.kr, so `--target=windows --emit=pe` gives a native arsh.exe: Winsock
# sockets, BCryptGenRandom entropy, a select()-driven record pump with no stdin
# multiplex, and argv parsed from GetCommandLineA. None of that is exercised by
# tools/arsh-loopback.sh, which runs two LINUX processes. This runs the Windows
# binary -- under Wine, which executes the real PE and its real imports -- as the
# CLIENT of a Linux arshcli SERVER over a loopback socket. The wire is all the
# two share, and the witness is the same as the Linux harness's: both ends print
# the session id, and two equal ids mean two independently derived transcripts.
#
# OUTPUT IS ONE LINE PER CLAIM, for test.sh to count:
#     PASS <claim>
#     FAIL <claim>: <why>
#     SKIP <why>             (no Wine at all: the run rows are not attempted)
# and a last line `COUNT <pass> <fail>`. Every claim is printed exactly once
# whether it passes or not -- a claim that cannot be checked (no build) is a
# FAIL, never a missing line -- so test.sh can pin how many there are.
#
# WINE. APEX_WINE=<path> picks one; unset, `wine` on PATH is used. APEX_WINE set
# to something that is not an executable file is a FAIL, not a SKIP: a mistyped
# path must not turn the run rows into silence. No Wine at all is a SKIP.
set -u

DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
SRC="$DIR/tools/arshcli.kr"

W=$(mktemp -d)
SRVPID=
HOLDPID=
PFX=
WINE=
CLEANED=
cleanup() {
    # ONCE IT HAS STARTED, NO FURTHER SIGNAL CUTS IT SHORT. A second TERM ran this
    # again inside the first call, which returned at once, and `exit 143` then left
    # before the rm below. First line, so a signal before CLEANED is set still cleans
    # up in full. Children inherit the ignored TERM, so the timeouts below need -k.
    trap '' INT TERM HUP
    # IDEMPOTENT: a signal runs it, then the `exit` in that trap runs it again
    # through the EXIT trap. The second call must find nothing to do.
    [ -n "$CLEANED" ] && return 0
    CLEANED=1
    [ -n "$SRVPID" ] && kill "$SRVPID" 2>/dev/null
    [ -n "$HOLDPID" ] && kill "$HOLDPID" 2>/dev/null
    SRVPID=; HOLDPID=
    # The run's throwaway prefix has a wineserver of its own; it must be
    # gone before the prefix is deleted under it. -k first: a killed launcher
    # leaves its Windows process running (hold.exe is re-parented away from the
    # PID we saved), and only this prefix's wineserver can reach it. The prefix
    # is ours alone, so -k touches nothing else; -w then waits for the end.
    # WHERE wineserver IS: beside wine in an upstream install, but Debian and
    # Ubuntu keep it in the library folder and put no link beside /usr/bin/wine,
    # so looking only there skipped this step in silence. -k and -w find the
    # server by the prefix, so any of these answers for it.
    local ws=
    if [ -n "$PFX" ] && [ -d "$PFX" ]; then
        for ws in "$(dirname -- "$WINE")/wineserver" "$(dirname -- "$(readlink -f -- "$WINE")")/wineserver" \
                  /usr/lib/*/wine/wineserver /usr/lib/wine/wineserver ""; do
            [ -n "$ws" ] && [ -x "$ws" ] && break
        done
    fi
    if [ -n "$ws" ]; then
        WINEPREFIX="$PFX" timeout -k 5 60 "$ws" -k 2>/dev/null
        WINEPREFIX="$PFX" timeout -k 5 60 "$ws" -w
    fi
    rm -rf "$W"
}
# A SIGNAL ENDS THE RUN. `trap cleanup INT TERM` alone would clean up and then
# carry on, so a stopped run would go on to print a COUNT and exit 0 -- which
# reads as a finished run. 143 = 128 + SIGTERM; no COUNT line is printed, and
# test.sh's drift row fails on a run without one.
trap cleanup EXIT
trap 'cleanup; exit 143' INT TERM

NP=0; NF=0
ok()  { echo "PASS $1"; NP=$((NP+1)); }
# WHY: what srv_done saw of the last client run and its server, for the rows judged from them.
WHY=
bad() { echo "FAIL $1: $2$WHY"; NF=$((NF+1)); }
finish() { echo "COUNT $NP $NF"; exit 0; }

# The claims the Wine half makes, in order. Listed once so that a run that
# cannot reach them still reports each by name.
WINE_CLAIMS=(
    "windows: version runs and reports the build"
    "windows: keygen draws two different keys from the OS pool"
    "windows: a host key made on Windows is the key Linux derives from it"
    "windows: exec runs on a Linux peer, stdout and stderr apart, exit status kept"
    "windows: client and server derived the same session id"
    "windows: --key authenticates (the key file is read on Windows)"
    "windows: without a key an auth-requiring server cuts the session (exit 5)"
    "windows: a quiet command outlives --idle (the wait for a record is unbounded)"
    "windows: send delivers stdin to a collector byte for byte"
    "windows: connect is the echo client"
    "windows: a closed port is a connect failure (exit 2)"
    "windows: usage and argument errors exit 1"
    "windows: every Linux-only mode answers E393 with exit 13"
    "windows: a command that reads its stdin sees EOF and ends (cat)"
    "windows: with no .arsh\\config yet, setup and save succeed (missing is a fresh install)"
    "windows: save, list, default, -p <name> <cmd>, <cmd> on the default, and forget work against the Linux server"
    "windows: a config another process holds with share mode 0 refuses save (E385) before any write"
    "windows: a config held for reading blocks the replace-rename (E385) and stays byte-identical"
    "windows: a short write never reaches the rename (E385, config byte-identical)"
    "windows: a config larger than 8191 bytes is refused (E381) and untouched"
    "windows: a config with CRLF line ends loads"
    "windows: an interactive session (-p <name> or -- with no command) still answers E393"
    "windows: after the saves exactly one config is left, no config.new, and XDG_CONFIG_HOME was ignored"
    "windows: find locates a Linux fake phone by its host key (--to)"
    "windows: a phone briefly down (socket closed, re-bound) is found by a later round"
    "windows: a saved profile whose phone moved is rediscovered, reconnected on a new socket and rewritten"
    "windows: with nothing answering, a saved-profile failure ends E396 (exit 2)"
    "windows: disc-dests lists 255.255.255.255:2222 first and only well-formed destinations after it (the real interface enumeration)"
    "windows: --ifaces turns a fixed interface list into directed broadcasts (limited, the hint, then each interface)"
)

# --- the builds -----------------------------------------------------------------
#
# Both Windows CPUs. A syscall_raw left reachable in either slice is a LOCATED
# compile error, so these two rows are also the proof that nothing Linux-only is
# reachable on Windows -- the first error is quoted when they fail.
EXE="$W/arsh.exe"
if "$KRC" --asm-strict --arch=x86_64 --target=windows --emit=pe "$SRC" -o "$EXE" > "$W/b1.txt" 2>&1; then
    ok "arshcli builds for Windows x86_64 (PE)"
else
    rm -f "$EXE"
    bad "arshcli builds for Windows x86_64 (PE)" "$(grep -m1 'error' "$W/b1.txt")"
fi
if "$KRC" --asm-strict --arch=arm64 --target=windows --emit=pe "$SRC" -o "$W/arsh-a64.exe" > "$W/b2.txt" 2>&1; then
    ok "arshcli builds for Windows arm64 (PE)"
else
    bad "arshcli builds for Windows arm64 (PE)" "$(grep -m1 'error' "$W/b2.txt")"
fi
LIN="$W/arshcli"
if ! "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$SRC" -o "$LIN" > "$W/b3.txt" 2>&1; then
    rm -f "$LIN"
fi
# THE SHARE-MODE HOLDER is KernRift's own fixture (profiles spec S6) from the
# bootstrapped tree: no builtin can hold a file with share mode 0, because
# file_open always grants FILE_SHARE_READ. THE SHORT-WRITE MUTANT is the store
# with its write loop reporting one byte fewer than it wrote -- the same sed as
# test.sh's Linux row; if acfg_write_all's last line moves, the claim says so.
HOLDWHY=""
"$KRC" --asm-strict --arch=x86_64 --target=windows --emit=pe "$DIR/ci/.krc/kernrift/tests/fixtures/w32_hold.kr" -o "$W/hold.exe" > "$W/b4.txt" 2>&1 \
    || { rm -f "$W/hold.exe"; HOLDWHY="holder build: $(grep -m1 error "$W/b4.txt")"; }
MUTWHY=""
MW="$W/mut"; mkdir -p "$MW/tools"
for d in ci core crypto net std; do ln -s "$DIR/$d" "$MW/$d"; done
cp "$DIR/tools/arshcli.kr" "$DIR/tools/hostsys.kr" "$MW/tools/"
sed '/^fn acfg_write_all(/,/^}/ s/^    return off$/    return off - 1/' "$DIR/tools/arshcfg.kr" > "$MW/tools/arshcfg.kr"
if [ "$(diff "$DIR/tools/arshcfg.kr" "$MW/tools/arshcfg.kr" | grep -c '^>')" != 1 ]; then
    MUTWHY="the short-write mutant did not apply (acfg_write_all's last line moved)"
elif ! "$KRC" --asm-strict --arch=x86_64 --target=windows --emit=pe "$MW/tools/arshcli.kr" -o "$W/arsh-mutw.exe" > "$W/b5.txt" 2>&1; then
    rm -f "$W/arsh-mutw.exe"; MUTWHY="mutant build: $(grep -m1 error "$W/b5.txt")"
fi

# --- the Winsock start, which no Wine run can make fail -------------------------
#
# WSAStartup(2.2) does not fail on a working Windows or under Wine, so E394 is
# not reachable from a run and is pinned by STRUCTURE instead: the handshake asks
# ac_net_ready() before its first socket and dies with AC_EXIT_WSA when it says
# no, and ac_net_ready's Windows arm calls std's public sys_net_init and reports
# E_ARSH_WSA_INIT. Comments are stripped first, so an explanation cannot satisfy
# a rule; identifiers are matched, not message text.
python3 - "$SRC" > "$W/wsa.txt" 2>&1 <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
bare = re.sub(r'//[^\n]*', '', src)
def fn(name):
    m = re.search(r'\nfn %s\(' % re.escape(name), bare)
    if not m: return ''
    i = m.start(); j = bare.index('{', i); d = 0; k = j
    while k < len(bare):
        if bare[k] == '{': d += 1
        elif bare[k] == '}':
            d -= 1
            if d == 0: return bare[i:k+1]
        k += 1
    return ''
hs = fn('ac_client_handshake')
nr = fn('ac_net_ready')
why = []
if 'if ac_net_ready() == 0 { return AC_EXIT_WSA }' not in hs: why.append('handshake does not refuse on ac_net_ready() == 0 with AC_EXIT_WSA')
elif hs.index('ac_net_ready()') > hs.find('sys_socket('): why.append('ac_net_ready() is not asked before sys_socket')
if 'get_target_os() == 2' not in nr: why.append('ac_net_ready has no Windows arm')
if 'sys_net_init()' not in nr: why.append('ac_net_ready does not start Winsock (sys_net_init)')
if '_kr_w32_' in nr: why.append('ac_net_ready reaches into std/win32.kr private names')
# The RESULT must decide: a call whose value is dropped leaves E394 unreachable.
if 'e = sys_net_init()' not in nr: why.append('ac_net_ready does not keep the sys_net_init() result')
if 'if ac_is_err(e) != 0' not in nr: why.append('ac_net_ready does not test the sys_net_init() result')
if 'E_ARSH_WSA_INIT' not in nr: why.append('ac_net_ready does not report E_ARSH_WSA_INIT')
if 'return 0' not in nr: why.append('ac_net_ready never refuses')
if not re.search(r'\nstatic uint64 E_ARSH_WSA_INIT = 394\n', bare): why.append('E_ARSH_WSA_INIT is not 394')
if not re.search(r'\nstatic uint64 AC_EXIT_WSA = 14\n', bare): why.append('AC_EXIT_WSA is not 14')
print('OK' if not why else '; '.join(why))
PYEOF
if [ "$(cat "$W/wsa.txt")" = "OK" ]; then
    ok "a Winsock start failure is its own code (E394, exit 14) before the first socket"
else
    bad "a Winsock start failure is its own code (E394, exit 14) before the first socket" "$(head -1 "$W/wsa.txt")"
fi

# --- EXEC and its CLOSE leave in ONE write (Windows) ------------------------------
#
# The Windows client sends CLOSE right behind its request. The handset runs a
# command without servicing TCP, so a CLOSE in a SEPARATE segment -- what two
# writes become once Nagle is off -- would sit unacknowledged through a long
# command and Windows would drop the connection. One write makes the shared
# segment this client's property. Pinned by structure (no Wine run can tell
# one write from two while Nagle coalesces them): the helper seals the two
# records back to back into AC_WIRE and calls ac_send_all exactly once, and
# ac_exec's Windows arm uses it, leaving one ac_send_op (the end-of-session
# CLOSE, which closed_sent suppresses on Windows).
python3 - "$SRC" > "$W/pair.txt" 2>&1 <<'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
bare = re.sub(r'//[^\n]*', '', src)
def fn(name):
    m = re.search(r'\nfn %s\(' % re.escape(name), bare)
    if not m: return ''
    i = m.start(); j = bare.index('{', i); d = 0; k = j
    while k < len(bare):
        if bare[k] == '{': d += 1
        elif bare[k] == '}':
            d -= 1
            if d == 0: return bare[i:k+1]
        k += 1
    return ''
pc = fn('ac_send_exec_close')
ex = fn('ac_exec')
why = []
if not pc: why.append('ac_send_exec_close is gone')
if pc.count('ac_send_all(') != 1: why.append('ac_send_exec_close does not write exactly once (%d ac_send_all)' % pc.count('ac_send_all('))
if pc.count('arsh_seal(') != 2: why.append('ac_send_exec_close does not seal exactly two records')
if 'ac_send_framed(' in pc or 'ac_send_op(' in pc: why.append('ac_send_exec_close sends a record on its own')
if 'AC_WIRE + n1' not in pc: why.append('the CLOSE is not sealed right behind the request')
if 'ac_send_all(wfd, AC_WIRE, n1 + n2)' not in pc: why.append('the one write is not both records')
if 'ac_send_exec_close(fd, ctx, clen + 1)' not in ex: why.append('ac_exec does not use ac_send_exec_close')
if ex.count('ac_send_op(') != 1: why.append('ac_exec sends %d separate ops (want 1: the end-of-session CLOSE)' % ex.count('ac_send_op('))
print('OK' if not why else '; '.join(why))
PYEOF
if [ "$(cat "$W/pair.txt")" = "OK" ]; then
    ok "the Windows EXEC and its CLOSE leave in one write"
else
    bad "the Windows EXEC and its CLOSE leave in one write" "$(head -1 "$W/pair.txt")"
fi

# --- the idle deadline cannot wrap into a short one (Linux) ----------------------
#
# ac_wait_readable converts seconds to milliseconds for sys_wait_readable. An
# --idle so large that the multiply wraps would leave a deadline of a fraction
# of a second -- 18446744073709552 s wraps to 384 ms. A server that sends a
# record header and then nothing makes the deadline the only thing that ends
# the read: with the clamp the client is still waiting when `timeout` stops it
# (124); a wrapped deadline reports the cut within half a second (5).
IDLE_CLAIM="an --idle too large to multiply stays a long deadline, not a wrapped one"
if [ -x "$LIN" ]; then
    KEYS=$("$LIN" keygen); TSK=$(printf '%s\n' "$KEYS" | sed -n 's/^sk //p'); TPK=$(printf '%s\n' "$KEYS" | sed -n 's/^pk //p')
    # hostile-truncate speaks on fd 0/1 (the inetd shape), so a few lines of
    # python accept one connection on a kernel-chosen port and hand the socket
    # to it as stdin and stdout. Port 0, so there is nothing to collide with.
    # The server holds the connection for ten minutes by design; its own
    # `timeout 10` reaps it, since killing python would leave the child.
    : > "$W/ht.port"
    timeout 20 python3 -c '
import socket, subprocess, sys
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(1)
open(sys.argv[1], "w").write("%d\n" % s.getsockname()[1])
c, _ = s.accept()
subprocess.run(sys.argv[2:], stdin=c, stdout=c, stderr=subprocess.DEVNULL)
' "$W/ht.port" timeout 10 "$LIN" hostile-truncate "$TSK" > /dev/null 2>&1 &
    HTPID=$!
    i=0; while [ ! -s "$W/ht.port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
    HTPORT=$(cat "$W/ht.port")
    HT_RC=x
    if [ -n "$HTPORT" ]; then
        timeout 3 "$LIN" --idle=18446744073709552 exec 127.0.0.1 "$HTPORT" "$TPK" true > "$W/ht.out" 2>&1
        HT_RC=$?
    fi
    kill "$HTPID" 2>/dev/null; wait "$HTPID" 2>/dev/null
    if [ "$HT_RC" = 124 ]; then ok "$IDLE_CLAIM"
    elif [ "$HT_RC" = x ]; then bad "$IDLE_CLAIM" "the hostile server never announced a port"
    else bad "$IDLE_CLAIM" "client exited $HT_RC within 3 s: $(tr '\n' '|' < "$W/ht.out")"; fi
else
    bad "$IDLE_CLAIM" "the Linux build failed: $(grep -m1 'error' "$W/b3.txt")"
fi

# --- Wine -----------------------------------------------------------------------
WINE=""
if [ "${APEX_WINE+set}" = set ]; then
    if [ -n "$APEX_WINE" ] && [ -f "$APEX_WINE" ] && [ -x "$APEX_WINE" ]; then
        WINE="$APEX_WINE"
    else
        for c in "${WINE_CLAIMS[@]}"; do bad "$c" "APEX_WINE='$APEX_WINE' is not an executable file"; done
        finish
    fi
else
    WINE="$(command -v wine 2>/dev/null || true)"
    if [ -z "$WINE" ]; then
        echo "SKIP the ${#WINE_CLAIMS[@]} Windows run rows: no Wine (set APEX_WINE=<path to wine>)"
        finish
    fi
fi
if [ ! -f "$EXE" ] || [ ! -x "$LIN" ]; then
    for c in "${WINE_CLAIMS[@]}"; do bad "$c" "no Windows or Linux build to run"; done
    finish
fi

# --- a Wine prefix of this run's own, before the first Windows process ----------
#
# WINE OPENS SOCKETS IN THE WINESERVER, NOT IN THE CLIENT, and every process of
# one prefix shares one wineserver. So a client in a shared prefix connects from
# wherever THAT server was started. INFERRED, NOT SEEN: on 2026-12-14 three rows
# here failed with "connect failed" at a server that was listening, while another
# suite ran Wine under `bwrap --unshare-net`. If that run had started ~/.wine's
# wineserver, this script's clients were in its private network. A replay of
# exactly that failed the same three rows every time, with errno 111; the failed
# run itself recorded no errno. Nothing here may touch the caller's prefix: the
# export covers every Wine call in this script, whatever the caller had set.
#
# The same prefix is the throwaway USERPROFILE of the saved-profile rows below.
# FIRST, and with the long timeout: this run creates the prefix (~20 s). wrun's
# timeout 90 assumes it exists -- reorder this and the first wrun may hit 124.
PFX="$W/pfx"; mkdir -p "$PFX"
export WINEPREFIX="$PFX"
UP=$(cd "$W" && WINEDEBUG=-all timeout 180 "$WINE" cmd /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r' | tail -1)

# Run the Windows client: wrun <stdin-file> <stdout-file> <stderr-file> args...
# WINEDEBUG=-all and a bounded run. One retry on Wine's own launch failure
# (status 53 with nothing printed), the flake KernRift's suite has seen: that is
# Wine failing to start the process, not the program answering.
# One optional variable, read here and nowhere else: WRUN_EXE runs another build
# than ./arsh.exe (the short-write mutant).
wrun() {
    local in="$1" out="$2" err="$3"; shift 3
    local rc t=0 exe="${WRUN_EXE:-./arsh.exe}" t0="${EPOCHREALTIME//[.,]/}" ms
    WHY=
    while :; do
        (cd "$W" && WINEDEBUG=-all timeout 90 "$WINE" "$exe" "$@" < "$in" > "$out" 2> "$err")
        rc=$?
        if [ "$rc" = 53 ] && [ ! -s "$out" ] && [ "$t" = 0 ]; then t=1; continue; fi
        break
    done
    tr -d '\r' < "$out" > "$out.n" && mv "$out.n" "$out"
    tr -d '\r' < "$err" > "$err.n" && mv "$err.n" "$err"
    # A file, not a variable: one call runs in the background. For srv_done.
    ms=$(( (${EPOCHREALTIME//[.,]/} - t0) / 1000 ))
    printf '%s %d.%03d\n' "$rc" $((ms / 1000)) $((ms % 1000)) > "$W/wrun.res"
    return "$rc"
}
: > "$W/null.in"

# A Linux server on a free port, synchronised on its "listening" line.
# srv <mode> <host-sk> [flags...]; sets PORT and SRVPID; the log is $W/srv.log.
#
# IT OUTLIVES THE CLIENT: 200 s against wrun's 90, which wrun may spend twice (status 53).
# With 60 a client that Wine was slow to start met a closed port and reported it as a
# connect failure.
SRV_LIFE=200
srv() {
    local mode="$1" sk="$2"; shift 2
    local try=0 cand i
    [ -n "$SRVPID" ] && { kill "$SRVPID" 2>/dev/null; wait "$SRVPID" 2>/dev/null; SRVPID=; }
    while [ "$try" -lt 8 ]; do
        cand=$(( 20000 + ($$ + try * 1471 + RANDOM) % 40000 ))
        : > "$W/srv.log"
        timeout "$SRV_LIFE" "$LIN" "$@" "$mode" "$cand" "$sk" "${SRVARG[@]}" >> "$W/srv.log" 2>&1 &
        SRVPID=$!
        i=0
        while [ "$i" -lt 100 ]; do
            grep -q '^listening$' "$W/srv.log" && { PORT=$cand; return 0; }
            kill -0 "$SRVPID" 2>/dev/null || break
            sleep 0.1; i=$((i+1))
        done
        kill "$SRVPID" 2>/dev/null; wait "$SRVPID" 2>/dev/null; SRVPID=
        try=$((try+1))
    done
    return 1
}
# One connection per server run: it exits after it, and its log is then whole. After
# a client that could not connect it is still waiting for one, so it is stopped.
#
# WHY TELLS A REFUSED CONNECTION FROM A SERVER THAT HAD GONE: whether the server was
# still alive when the client ended, and how long that client ran.
srv_done() {
    [ -n "$SRVPID" ] || return 0
    local rc=0 secs="?" is="had ended"
    kill -0 "$SRVPID" 2>/dev/null && is="was alive"
    read -r rc secs < "$W/wrun.res"
    WHY=" (the client ran $secs s; the server $is when it ended)"
    [ "$rc" != 0 ] && grep -q 'arshcli: connect failed' "$W/e" && kill "$SRVPID" 2>/dev/null
    wait "$SRVPID" 2>/dev/null; SRVPID=
}
SRVARG=()

# --- version ---
wrun "$W/null.in" "$W/o" "$W/e" version; rc=$?
if [ "$rc" = 0 ] && [ "$(head -1 "$W/o")" = "arsh unstamped......................." ]; then
    ok "${WINE_CLAIMS[0]}"
else bad "${WINE_CLAIMS[0]}" "rc=$rc first line [$(head -1 "$W/o")]"; fi

# --- keygen: two draws, both well-formed, not equal ---
wrun "$W/null.in" "$W/k1" "$W/e" keygen; rc1=$?
wrun "$W/null.in" "$W/k2" "$W/e" keygen; rc2=$?
HSK=$(sed -n 's/^sk //p' "$W/k1"); HPK=$(sed -n 's/^pk //p' "$W/k1")
HSK2=$(sed -n 's/^sk //p' "$W/k2")
if [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && printf '%s' "$HSK" | grep -qE '^[0-9a-f]{64}$' \
   && printf '%s' "$HPK" | grep -qE '^[0-9a-f]{64}$' && [ "$HSK" != "$HSK2" ]; then
    ok "${WINE_CLAIMS[1]}"
else bad "${WINE_CLAIMS[1]}" "rc=$rc1/$rc2 sk=[$HSK] sk2=[$HSK2]"; fi

# A client identity, made on Linux, authorised on the server.
CK=$("$LIN" keygen)
printf '%s\n' "$CK" | sed -n 's/^sk //p' > "$W/client.key"
printf '%s\n' "$CK" | sed -n 's/^pk //p' > "$W/auth.lst"

# --- exec, authenticated, against the Windows-made host key ---
SRVARG=()
if srv shell-serve "$HSK" "--auth=$W/auth.lst"; then
    wrun "$W/null.in" "$W/o" "$W/e" "--key=client.key" exec 127.0.0.1 "$PORT" "$HPK" \
         'echo hello-from-linux; echo err-line >&2; exit 7'; rc=$?
    srv_done
    SPK=$(sed -n 's/^pk //p' "$W/srv.log")
    if [ -n "$SPK" ] && [ "$SPK" = "$HPK" ]; then ok "${WINE_CLAIMS[2]}"
    else bad "${WINE_CLAIMS[2]}" "Windows said [$HPK], the Linux server derived [$SPK]"; fi
    if [ "$rc" = 7 ] && [ "$(cat "$W/o")" = "hello-from-linux" ] && grep -qx 'err-line' "$W/e"; then
        ok "${WINE_CLAIMS[3]}"
    else bad "${WINE_CLAIMS[3]}" "rc=$rc stdout=[$(tr '\n' '|' < "$W/o")] stderr=[$(grep -v -i 'wine\|freetype' "$W/e" | tr '\n' '|')]"; fi
    CSID=$(sed -n 's/^session //p' "$W/e"); SSID=$(sed -n 's/^session //p' "$W/srv.log")
    if [ -n "$CSID" ] && [ "$CSID" = "$SSID" ]; then ok "${WINE_CLAIMS[4]}"
    else bad "${WINE_CLAIMS[4]}" "client [$CSID] server [$SSID]"; fi
    if grep -q '^auth ' "$W/srv.log" && grep -q '^exec echo hello-from-linux' "$W/srv.log"; then ok "${WINE_CLAIMS[5]}"
    else bad "${WINE_CLAIMS[5]}" "server log: $(tr '\n' '|' < "$W/srv.log")"; fi
else
    for i in 2 3 4 5; do bad "${WINE_CLAIMS[$i]}" "no Linux server came up"; done
fi

# --- the same server, no key: refused, and the client says the session was cut ---
if srv shell-serve "$HSK" "--auth=$W/auth.lst"; then
    wrun "$W/null.in" "$W/o" "$W/e" exec 127.0.0.1 "$PORT" "$HPK" 'echo should-not-run'; rc=$?
    srv_done
    if [ "$rc" = 5 ] && grep -qx 'truncated' "$W/e" && ! grep -q 'should-not-run' "$W/o"; then ok "${WINE_CLAIMS[6]}"
    else bad "${WINE_CLAIMS[6]}" "rc=$rc stdout=[$(tr '\n' '|' < "$W/o")]"; fi
else bad "${WINE_CLAIMS[6]}" "no Linux server came up"; fi

# --- a command quieter than --idle ---
#
# The client waits for the first byte of each record with NO deadline and
# applies --idle only inside a record. `sleep 3` with --idle=1 therefore runs to
# completion; a pump that bounded the outer wait by the idle deadline would
# print "truncated" after one second and exit 5.
if srv shell-serve "$HSK" "--auth=$W/auth.lst"; then
    wrun "$W/null.in" "$W/o" "$W/e" --idle=1 "--key=client.key" exec 127.0.0.1 "$PORT" "$HPK" 'sleep 3; echo late'; rc=$?
    srv_done
    if [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "late" ]; then ok "${WINE_CLAIMS[7]}"
    else bad "${WINE_CLAIMS[7]}" "rc=$rc stdout=[$(tr '\n' '|' < "$W/o")] stderr=[$(grep -v -i 'wine\|freetype' "$W/e" | tr '\n' '|')]"; fi
else bad "${WINE_CLAIMS[7]}" "no Linux server came up"; fi

# --- send: stdin to a collector, larger than one record ---
head -c 70001 /dev/urandom > "$W/payload.bin"
SRVARG=("$W/got.bin")
if srv collect "$HSK"; then
    wrun "$W/payload.bin" "$W/o" "$W/e" send 127.0.0.1 "$PORT" "$HPK"; rc=$?
    srv_done
    if [ "$rc" = 0 ] && cmp -s "$W/payload.bin" "$W/got.bin" && grep -qx 'delivered' "$W/e"; then ok "${WINE_CLAIMS[8]}"
    else bad "${WINE_CLAIMS[8]}" "rc=$rc stderr=[$(grep -v -i 'wine\|freetype' "$W/e" | tr '\n' '|')]"; fi
else bad "${WINE_CLAIMS[8]}" "no Linux collector came up"; fi
SRVARG=()

# --- connect: the echo client ---
if srv serve "$HSK"; then
    wrun "$W/null.in" "$W/o" "$W/e" connect 127.0.0.1 "$PORT" "$HPK" "windows says hi"; rc=$?
    srv_done
    if [ "$rc" = 0 ] && grep -qx 'reply echo: windows says hi' "$W/o" && grep -qx 'recv windows says hi' "$W/srv.log"; then ok "${WINE_CLAIMS[9]}"
    else bad "${WINE_CLAIMS[9]}" "rc=$rc stdout=[$(tr '\n' '|' < "$W/o")]"; fi
else bad "${WINE_CLAIMS[9]}" "no Linux server came up"; fi

# --- a port nobody listens on ---
# The port a server just used and released: free, and ours to pick.
wrun "$W/null.in" "$W/o" "$W/e" exec 127.0.0.1 "$PORT" "$HPK" true; rc=$?
if [ "$rc" = 2 ] && grep -qx 'arshcli: connect failed' "$W/e"; then ok "${WINE_CLAIMS[10]}"
else bad "${WINE_CLAIMS[10]}" "rc=$rc stderr=[$(grep -v -i 'wine\|freetype' "$W/e" | tr '\n' '|')]"; fi

# --- usage and argument errors ---
UBAD=""
wrun "$W/null.in" "$W/o" "$W/e" exec 127.0.0.1; rc=$?
{ [ "$rc" = 1 ] && grep -q '^usage: arsh' "$W/o"; } || UBAD="$UBAD exec-short(rc=$rc)"
# ONE argument short, which is what an off-by-one arity check lets through --
# and then reads past argv's end. For exec that is a missing host key (the
# command is optional: `exec <ip> <port> <key>` is a valid empty command), for
# connect a missing message.
wrun "$W/null.in" "$W/o" "$W/e" exec 127.0.0.1 1; rc=$?
{ [ "$rc" = 1 ] && grep -q '^usage: arsh' "$W/o"; } || UBAD="$UBAD exec-one-short(rc=$rc)"
wrun "$W/null.in" "$W/o" "$W/e" connect 127.0.0.1 1 "$HPK"; rc=$?
{ [ "$rc" = 1 ] && grep -q '^usage: arsh' "$W/o"; } || UBAD="$UBAD connect-one-short(rc=$rc)"
wrun "$W/null.in" "$W/o" "$W/e" exec 127.0.0 1 "$HPK" true; rc=$?
{ [ "$rc" = 1 ] && grep -qx 'arshcli: bad address' "$W/o"; } || UBAD="$UBAD bad-address(rc=$rc)"
wrun "$W/null.in" "$W/o" "$W/e" exec 127.0.0.1 99999 "$HPK" true; rc=$?
{ [ "$rc" = 1 ] && grep -qx 'arshcli: bad port' "$W/o"; } || UBAD="$UBAD bad-port(rc=$rc)"
wrun "$W/null.in" "$W/o" "$W/e" exec 127.0.0.1 1 abc true; rc=$?
{ [ "$rc" = 1 ] && grep -qx 'arshcli: bad pinned key' "$W/o"; } || UBAD="$UBAD bad-key(rc=$rc)"
wrun "$W/null.in" "$W/o" "$W/e" --key=no-such-file exec 127.0.0.1 1 "$HPK" true; rc=$?
{ [ "$rc" = 1 ] && grep -qx 'arshcli: --key file is not 64 hex digits' "$W/o"; } || UBAD="$UBAD missing-key-file(rc=$rc)"
if [ -z "$UBAD" ]; then ok "${WINE_CLAIMS[11]}"; else bad "${WINE_CLAIMS[11]}" "$UBAD"; fi

# --- the Linux-only modes ---
#
# Every form main() guards: each must print its E393 line and exit 13 -- the
# runtime half of the guard whose compile-time half is the build rows above.
# The interactive session's other two forms (`-p <name>` and `--` with no
# command) need a saved profile to get that far, so they are claim 21, run in
# the store block's own prefix below.
EBAD=""; EN=0
e393() {   # <label> args...
    local label="$1"; shift
    EN=$((EN+1))
    wrun "$W/null.in" "$W/o" "$W/e" "$@"; local rc=$?
    { [ "$rc" = 13 ] && grep -q "not supported on Windows yet (E393)$" "$W/o"; } || EBAD="$EBAD $label(rc=$rc)"
    # The "this build runs" line names find (discovery runs on Windows).
    grep -q "this build runs:.* find," "$W/o" || EBAD="$EBAD $label(no-find-in-runs-line)"
}
e393 bare
e393 serve serve 1 "$HSK"
e393 shell-serve shell-serve 1 "$HSK"
e393 collect collect 1 "$HSK" f
e393 put-serve put-serve 1 "$HSK" f
e393 stdio stdio "$HSK"
e393 shell shell "$HSK"
e393 hostile-exec hostile-exec "$HSK"
e393 hostile-truncate hostile-truncate "$HSK"
e393 attack attack 127.0.0.1 1 "$HPK" len-zero
e393 put put f
e393 putto putto 127.0.0.1 1 "$HPK" f
e393 disc-respond disc-respond "$HPK" 1 plain 1
e393 hostile-sig hostile-sig 1 "$HSK"
# A CLIENT mode after it, so a flag silently ignored would show as a connect
# attempt (exit 2) rather than as the E393 of a server mode.
e393 auth-flag "--auth=$W/auth.lst" exec 127.0.0.1 1 "$HPK" true
if [ -z "$EBAD" ] && [ "$EN" = 15 ]; then ok "${WINE_CLAIMS[12]}"
else bad "${WINE_CLAIMS[12]}" "of $EN forms:$EBAD"; fi

# --- a command that reads its stdin ---
#
# The Windows client forwards no stdin, so it says so at once: CLOSE right
# after the request, which the server turns into EOF on the child's stdin. A
# client that did not would leave `cat` waiting for input that never comes
# and itself waiting, with no deadline, for `cat` -- the run below would be
# ended by `timeout` instead.
if srv shell-serve "$HSK" "--auth=$W/auth.lst"; then
    wrun "$W/null.in" "$W/o" "$W/e" "--key=client.key" exec 127.0.0.1 "$PORT" "$HPK" 'cat; echo after-cat'; rc=$?
    srv_done
    if [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "after-cat" ]; then ok "${WINE_CLAIMS[13]}"
    else bad "${WINE_CLAIMS[13]}" "rc=$rc stdout=[$(tr '\n' '|' < "$W/o")]"; fi
else bad "${WINE_CLAIMS[13]}" "no Linux server came up"; fi

# --- find (discovery spec D3) ------------------------------------------------------
# The Windows client against the LINUX fake phone. The second claim is a
# FUNCTIONAL check only: the fake phone takes the first probe, closes its socket
# (the next probe draws an ICMP port-unreachable), re-binds and answers a later
# round. THE WINDOWS UDP TRAP (std/sys.kr: WSAECONNRESET on the NEXT recvfrom)
# IS NOT PROVED HERE: measured, Wine does not surface it, so the mutant "any
# recvfrom error ends the wait" survives this claim. Task 13 Step 2 (native
# Windows) is its kill.
DRP=$(( 20000 + ($$ + 977) % 40000 ))
drun() {   # drun <variant>: the Linux fake phone on 127.0.0.1:$DRP; sets DRPID
    : > "$W/dr.log"
    timeout 30 "$LIN" disc-respond "$HPK" "$DRP" "$1" 20 > "$W/dr.log" 2>&1 &
    DRPID=$!
    local i=0
    while [ "$i" -lt 100 ] && ! grep -q '^disc-respond listening$' "$W/dr.log"; do sleep 0.1; i=$((i+1)); done
}
drun plain
wrun "$W/null.in" "$W/o" "$W/e" --to "127.0.0.1:$DRP" find "$HPK"; rc=$?
kill "$DRPID" 2>/dev/null; wait "$DRPID" 2>/dev/null
if [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "127.0.0.1" ]; then ok "${WINE_CLAIMS[23]}"
else bad "${WINE_CLAIMS[23]}" "rc=$rc [$(tr '\n' '|' < "$W/o")]"; fi
drun reopen
wrun "$W/null.in" "$W/o" "$W/e" --to "127.0.0.1:$DRP" find "$HPK"; rc=$?
kill "$DRPID" 2>/dev/null; wait "$DRPID" 2>/dev/null
if [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "127.0.0.1" ] && grep -q '^disc-respond answered$' "$W/dr.log"; then ok "${WINE_CLAIMS[24]}"
else bad "${WINE_CLAIMS[24]}" "rc=$rc [$(tr '\n' '|' < "$W/o")] phone [$(tr '\n' '|' < "$W/dr.log")]"; fi

# --- the saved-profile store on Windows (profiles spec C2-C4) --------------------
#
# A THROWAWAY WINE PREFIX IS THE THROWAWAY USERPROFILE. Wine sets USERPROFILE
# itself (measured: an exported USERPROFILE is replaced by C:\users\<user>), so
# these rows rely on this run's own prefix (made above), and the store's Unix
# path is read back from that prefix, not assumed. No row above saves anything.
#
# THE DECOY XDG_CONFIG_HOME IS SET INSIDE THE WINDOWS ENVIRONMENT (claim 22),
# not exported from here: Wine renames every host XDG_* variable to
# WINE_HOST_XDG_* (measured: XDG_CONFIG_HOME=/tmp/x arrives as
# WINE_HOST_XDG_CONFIG_HOME=/tmp/x and XDG_CONFIG_HOME is unset), so an exported
# decoy could never be honoured and the claim could never fail. The decoy
# directory EXISTS, so a store that honoured it would succeed there and be seen
# as xdg-decoy/arsh -- not merely fail on a missing parent.
mkdir -p "$W/xdg-decoy"
WDECOY="Z:$(printf '%s' "$W/xdg-decoy" | tr '/' '\\')"
STORE="$PFX/drive_c/$(printf '%s' "${UP#?:\\}" | tr '\\' '/')/.arsh"
WSTORE="$UP\\.arsh"
# hold <share 0|1> <seconds>: w32_hold.exe holds the config in $PFX; sets HOLDPID.
hold() {
    : > "$W/hold.out"
    (cd "$W" && WINEDEBUG=-all timeout 60 "$WINE" ./hold.exe "$WSTORE\\config" "$1" "$2" > "$W/hold.out" 2>/dev/null) &
    HOLDPID=$!
    local i=0
    while [ "$i" -lt 300 ] && ! tr -d '\r' < "$W/hold.out" | grep -q '^held$'; do sleep 0.1; i=$((i+1)); done
    tr -d '\r' < "$W/hold.out" | grep -q '^held$'
}
# unhold: WAIT the holder out, never kill it. Measured: killing the saved PID
# ends the `timeout` and `wine` launchers, but the Windows process itself is
# re-parented away from them and keeps its handle for the rest of its seconds,
# so the next claim would meet the last one's holder. Waiting is bounded by the
# <seconds> the holder was given; an interrupted run is covered by cleanup's
# `wineserver -w` on this prefix.
unhold() { wait "$HOLDPID" 2>/dev/null; HOLDPID=; }
if [ -z "$UP" ] || [ "${UP#?:\\}" = "$UP" ]; then
    for i in 14 15 16 17 18 19 20 21 22 25 26; do bad "${WINE_CLAIMS[$i]}" "the throwaway prefix reported no USERPROFILE ('$UP')"; done
else
    # 14 -- nothing saved yet. First the nothing-saved help, as a Windows user
    # meets it: it must point at what this build runs, not at bare `arsh`
    # (the interactive session, E393 on Windows).
    wrun "$W/null.in" "$W/o" "$W/e" uname -s; rc0=$?
    HELP14=""
    { [ "$rc0" = 1 ] && grep -q '^arsh: nothing saved yet' "$W/o" && grep -qF 'Then `arsh <command>` runs it on the phone.' "$W/o" \
      && ! grep -qF 'alone opens a session' "$W/o"; } || HELP14="help rc=$rc0 [$(tail -1 "$W/o")] "
    wrun "$W/null.in" "$W/o" "$W/e" setup; rc1=$?
    PCPK=$(sed -n 's/^public key //p' "$W/o")
    wrun "$W/null.in" "$W/o2" "$W/e2" save lin 127.0.0.1 1 "$HPK"; rc2=$?
    if [ -z "$HELP14" ] && [ "$rc1" = 0 ] && [ -s "$STORE/id" ] && [ -n "$PCPK" ] && [ "$rc2" = 0 ] && grep -q "^profile lin 127.0.0.1 1 $HPK\$" "$STORE/config"; then ok "${WINE_CLAIMS[14]}"
    else bad "${WINE_CLAIMS[14]}" "${HELP14}setup rc=$rc1 [$(head -2 "$W/o" | tr '\n' '|')] save rc=$rc2 [$(head -2 "$W/o2" | tr '\n' '|')] store [$STORE]"; fi
    printf '%s\n' "$PCPK" > "$W/auth2.lst"
    # 15 -- the workflow, against the Linux server, with the store's own id
    PBAD=""
    SRVARG=()
    if srv shell-serve "$HSK" "--auth=$W/auth2.lst"; then
        wrun "$W/null.in" "$W/o" "$W/e" save lin 127.0.0.1 "$PORT" "$HPK" || PBAD="$PBAD save-port"
        wrun "$W/null.in" "$W/o" "$W/e" save other 10.0.0.1 2222 "$HPK" || PBAD="$PBAD save-other"
        wrun "$W/null.in" "$W/o" "$W/e" list
        grep -q "^\* lin  127.0.0.1:$PORT  $HPK\$" "$W/o" || PBAD="$PBAD list[$(tr '\n' '|' < "$W/o")]"
        wrun "$W/null.in" "$W/o" "$W/e" default other
        wrun "$W/null.in" "$W/o" "$W/e" list
        grep -q '^\* other' "$W/o" || PBAD="$PBAD default"
        wrun "$W/null.in" "$W/o" "$W/e" -p lin uname -s; rc=$?
        srv_done
        { [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "Linux" ]; } || PBAD="$PBAD -p(rc=$rc,[$(tr '\n' '|' < "$W/o")])"
    else PBAD="$PBAD no-server-1"; fi
    if srv shell-serve "$HSK" "--auth=$W/auth2.lst"; then
        # srv picked a NEW port: point the profile at it before the words run.
        wrun "$W/null.in" "$W/o" "$W/e" save lin 127.0.0.1 "$PORT" "$HPK"
        wrun "$W/null.in" "$W/o" "$W/e" default lin
        wrun "$W/null.in" "$W/o" "$W/e" echo via-the-default; rc=$?
        srv_done
        { [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "via-the-default" ]; } || PBAD="$PBAD words(rc=$rc,[$(tr '\n' '|' < "$W/o")])"
    else PBAD="$PBAD no-server-2"; fi
    wrun "$W/null.in" "$W/o" "$W/e" forget other
    wrun "$W/null.in" "$W/o" "$W/e" list
    { [ "$(grep -c . "$W/o")" = 1 ] && grep -q '^\* lin' "$W/o"; } || PBAD="$PBAD forget[$(tr '\n' '|' < "$W/o")]"
    if [ -z "$PBAD" ]; then ok "${WINE_CLAIMS[15]}"; else bad "${WINE_CLAIMS[15]}" "$PBAD"; fi
    # 22 -- one file, no leftover, and the decoy XDG_CONFIG_HOME untouched: a
    # save made with the decoy set (through cmd, see above) lands in the
    # profile's store, and is then forgotten again.
    WRUN_EXE=cmd wrun "$W/null.in" "$W/o" "$W/e" /c "set XDG_CONFIG_HOME=$WDECOY&& arsh.exe save decoy 10.0.0.6 2222 $HPK"; rcd=$?
    grep -q "^profile decoy 10.0.0.6 2222 $HPK\$" "$STORE/config" 2>/dev/null || rcd="$rcd,not-in-store"
    wrun "$W/null.in" "$W/o" "$W/e" forget decoy
    wrun "$W/null.in" "$W/o" "$W/e" list; rc=$?
    if [ "$rcd" = 0 ] && [ "$rc" = 0 ] && [ -f "$STORE/config" ] && [ ! -e "$STORE/config.new" ] && [ ! -e "$W/xdg-decoy/arsh" ]; then ok "${WINE_CLAIMS[22]}"
    else bad "${WINE_CLAIMS[22]}" "decoy-save rc=$rcd list rc=$rc config.new=$([ -e "$STORE/config.new" ] && echo left || echo none) decoy=$([ -e "$W/xdg-decoy/arsh" ] && echo USED || echo untouched)"; fi
    # 21 -- an interactive session is Stage 2
    E21=""
    wrun "$W/null.in" "$W/o" "$W/e" -p lin; rc=$?
    { [ "$rc" = 13 ] && grep -q "not supported on Windows yet (E393)$" "$W/o"; } || E21="$E21 -p(rc=$rc)"
    wrun "$W/null.in" "$W/o" "$W/e" --; rc=$?
    { [ "$rc" = 13 ] && grep -q "not supported on Windows yet (E393)$" "$W/o"; } || E21="$E21 --(rc=$rc)"
    if [ -z "$E21" ]; then ok "${WINE_CLAIMS[21]}"; else bad "${WINE_CLAIMS[21]}" "$E21"; fi
    cp "$STORE/config" "$W/cfg.lf"
    # 20 -- CRLF, as Notepad writes it
    printf 'default lin\r\nprofile lin 127.0.0.1 %s %s\r\n' "$PORT" "$HPK" > "$STORE/config"
    wrun "$W/null.in" "$W/o" "$W/e" list; rc=$?
    if [ "$rc" = 0 ] && grep -q '^\* lin' "$W/o"; then ok "${WINE_CLAIMS[20]}"
    else bad "${WINE_CLAIMS[20]}" "rc=$rc [$(tr '\n' '|' < "$W/o")]"; fi
    cp "$W/cfg.lf" "$STORE/config"
    # 19 -- larger than the buffer
    { cat "$W/cfg.lf"; head -c 9000 /dev/zero | tr '\0' '#'; printf '\n'; } > "$STORE/config"
    cp "$STORE/config" "$W/cfg.big"
    wrun "$W/null.in" "$W/o" "$W/e" save big 10.0.0.4 2222 "$HPK"; rc=$?
    if [ "$rc" != 0 ] && grep -q '(error 381)' "$W/o" && cmp -s "$STORE/config" "$W/cfg.big"; then ok "${WINE_CLAIMS[19]}"
    else bad "${WINE_CLAIMS[19]}" "rc=$rc [$(head -1 "$W/o")]"; fi
    cp "$W/cfg.lf" "$STORE/config"
    # 18 -- the short-write mutant
    if [ -f "$W/arsh-mutw.exe" ]; then
        rm -f "$STORE/config.new"; cp "$STORE/config" "$W/cfg.before"
        WRUN_EXE=./arsh-mutw.exe wrun "$W/null.in" "$W/o" "$W/e" save mutw 10.0.0.3 2222 "$HPK"; rc=$?
        if [ "$rc" != 0 ] && grep -q 'could not write the config (error 385)' "$W/o" && cmp -s "$STORE/config" "$W/cfg.before"; then ok "${WINE_CLAIMS[18]}"
        else bad "${WINE_CLAIMS[18]}" "rc=$rc [$(head -1 "$W/o")]"; fi
        rm -f "$STORE/config.new"
    else bad "${WINE_CLAIMS[18]}" "$MUTWHY"; fi
    # 16 -- held with share mode 0: the LOAD refuses, so nothing is written. The
    # missing config.new is what tells this apart from a "missing" misreading,
    # which would render a one-profile config into config.new and then fail
    # only at the rename -- E385 and an intact config either way.
    if [ -f "$W/hold.exe" ]; then
        rm -f "$STORE/config.new"; cp "$STORE/config" "$W/cfg.before"
        if hold 0 5; then
            wrun "$W/null.in" "$W/o" "$W/e" save held 10.0.0.2 2222 "$HPK"; rc=$?
            unhold
            if [ "$rc" != 0 ] && grep -q 'cannot read the saved profiles (error 385)' "$W/o" && cmp -s "$STORE/config" "$W/cfg.before" && [ ! -e "$STORE/config.new" ]; then ok "${WINE_CLAIMS[16]}"
            else bad "${WINE_CLAIMS[16]}" "rc=$rc [$(head -1 "$W/o")] config.new=$([ -e "$STORE/config.new" ] && echo written || echo none)"; fi
        else unhold; bad "${WINE_CLAIMS[16]}" "the holder never held the config: [$(tr -d '\r' < "$W/hold.out")]"; fi
        # 17 -- held for READING (FILE_SHARE_READ, no FILE_SHARE_DELETE): the read
        # open still succeeds, the replace-rename cannot. E385, asserted as a code
        # (MoveFileExA may say 5 or 32); config.new is left for the next save.
        rm -f "$STORE/config.new"; cp "$STORE/config" "$W/cfg.before"
        if hold 1 5; then
            wrun "$W/null.in" "$W/o" "$W/e" save heldr 10.0.0.5 2222 "$HPK"; rc=$?
            unhold
            if [ "$rc" != 0 ] && grep -q 'could not write the config (error 385)' "$W/o" && cmp -s "$STORE/config" "$W/cfg.before" && [ -e "$STORE/config.new" ]; then ok "${WINE_CLAIMS[17]}"
            else bad "${WINE_CLAIMS[17]}" "rc=$rc [$(head -1 "$W/o")]"; fi
        else unhold; bad "${WINE_CLAIMS[17]}" "the holder never held the config: [$(tr -d '\r' < "$W/hold.out")]"; fi
        rm -f "$STORE/config.new"
    else
        bad "${WINE_CLAIMS[16]}" "$HOLDWHY"; bad "${WINE_CLAIMS[17]}" "$HOLDWHY"
    fi
    # 25 -- the moved phone, on Windows: the profile is saved at 127.0.0.2 (a
    # loopback address the fake phone is not) on a port where nothing listens
    # yet, so the connect fails at once and NOTHING TOUCHES THE LAN. The Linux
    # server that port needs binds every address, so it can only come up AFTER
    # the failure: the client runs in the background, and once its "connect
    # failed" shows the server and then the fake phone are started (probe rounds
    # are at 0, 300, 600 ms). The Linux fake phone answers from 127.0.0.1, the
    # Linux server is reached on a NEW socket (Winsock will not reconnect a
    # handle whose connect failed) and the profile is rewritten.
    DRP2=$(( 20000 + ($$ + 1999) % 40000 ))
    if srv shell-serve "$HSK" "--auth=$W/auth2.lst"; then
        kill "$SRVPID" 2>/dev/null; wait "$SRVPID" 2>/dev/null; SRVPID=   # only its free port is wanted
        wrun "$W/null.in" "$W/o" "$W/e" save mv 127.0.0.2 "$PORT" "$HPK"
        : > "$W/e"
        wrun "$W/null.in" "$W/o" "$W/e" --to "127.0.0.1:$DRP2" -p mv echo moved-ok &
        WCP=$!
        i=0; while [ "$i" -lt 500 ] && ! grep -q 'arshcli: connect failed' "$W/e" 2>/dev/null; do sleep 0.02; i=$((i+1)); done
        : > "$W/srv.log"
        timeout "$SRV_LIFE" "$LIN" "--auth=$W/auth2.lst" shell-serve "$PORT" "$HSK" >> "$W/srv.log" 2>&1 &
        SRVPID=$!
        i=0; while [ "$i" -lt 500 ] && ! grep -q '^listening$' "$W/srv.log"; do sleep 0.02; i=$((i+1)); done
        : > "$W/dr2.log"
        timeout 30 "$LIN" disc-respond "$HPK" "$DRP2" plain 20 > "$W/dr2.log" 2>&1 &
        DR2PID=$!
        i=0; while [ "$i" -lt 500 ] && ! grep -q '^disc-respond listening$' "$W/dr2.log"; do sleep 0.02; i=$((i+1)); done
        wait "$WCP"; rc=$?
        srv_done; kill "$DR2PID" 2>/dev/null; wait "$DR2PID" 2>/dev/null
        if [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "moved-ok" ] && grep -qx 'arsh: mv moved to 127.0.0.1, profile updated' "$W/e" \
           && grep -q 'answered discovery from 127.0.0.1' "$W/e" \
           && grep -q "^profile mv 127.0.0.1 $PORT $HPK\$" "$STORE/config"; then ok "${WINE_CLAIMS[25]}"
        else bad "${WINE_CLAIMS[25]}" "rc=$rc out [$(tr '\n' '|' < "$W/o")] err [$(grep -v -i 'wine\|freetype' "$W/e" | tr '\n' '|')]"; fi
    else bad "${WINE_CLAIMS[25]}" "no Linux server came up"; fi
    # 26 -- nothing answers: the original failure, then E396, exit 2
    wrun "$W/null.in" "$W/o" "$W/e" save gone 127.0.0.1 "$PORT" "$HPK"
    wrun "$W/null.in" "$W/o" "$W/e" --to "127.0.0.1:$PORT" -p gone echo x; rc=$?
    if [ "$rc" = 2 ] && grep -q 'arshcli: connect failed' "$W/e" && grep -q '(E396)$' "$W/e"; then ok "${WINE_CLAIMS[26]}"
    else bad "${WINE_CLAIMS[26]}" "rc=$rc err [$(grep -v -i 'wine\|freetype' "$W/e" | tr '\n' '|')]"; fi
fi

# --- discovery destinations (they send nothing) ---
#
# 27 -- the real enumeration (WSAIoctl SIO_GET_INTERFACE_LIST under Wine): the
# limited broadcast first, then only a.b.c.d:2222 entries, at most 8, no repeats.
wrun "$W/null.in" "$W/o" "$W/e" disc-dests; rc=$?
DDW=$(cat "$W/o")
DDWBAD=""
[ "$rc" = 0 ] || DDWBAD="$DDWBAD rc=$rc"
[ "${DDW%% *}" = "255.255.255.255:2222" ] || DDWBAD="$DDWBAD first=[${DDW%% *}]"
for DDWT in $DDW; do
    printf '%s' "$DDWT" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}:2222$' || DDWBAD="$DDWBAD malformed=[$DDWT]"
done
[ "$(printf '%s\n' $DDW | wc -l)" -le 8 ] || DDWBAD="$DDWBAD over-8"
[ "$(printf '%s\n' $DDW | sort | uniq -d | wc -l)" = 0 ] || DDWBAD="$DDWBAD repeated"
if [ -z "$DDWBAD" ]; then ok "${WINE_CLAIMS[27]}"; else bad "${WINE_CLAIMS[27]}" "$DDWBAD [$DDW]"; fi
# 28 -- the fixed list, through the same code the enumeration feeds.
wrun "$W/null.in" "$W/o" "$W/e" --ifaces 192.168.50.7/24,10.1.0.9/16 disc-dests 10.9.9.9; rc=$?
if [ "$rc" = 0 ] && [ "$(cat "$W/o")" = "255.255.255.255:2222 10.9.9.255:2222 192.168.50.255:2222 10.1.255.255:2222" ]; then ok "${WINE_CLAIMS[28]}"
else bad "${WINE_CLAIMS[28]}" "rc=$rc [$(tr '\n' '|' < "$W/o")]"; fi

finish
