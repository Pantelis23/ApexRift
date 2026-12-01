#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/arsh-loopback.sh — two ARSH endpoints, one socket, no kernel.
#
# WHAT THIS IS FOR. net/arsh.kr's unit suite (tests/arshtest.kr) checks the
# handshake and the record layer inside ONE address space, where both ends share
# every static. That cannot catch a wire-format mistake: a byte order that is
# wrong in both directions, a length field read back from the buffer it was
# written to, a reply the receiver never actually parsed. This runs the same
# source as two Linux processes talking over a real TCP socket, so the wire is
# the only thing they share.
#
# THE WITNESS IS THE SESSION ID, and that is the point of the whole script. Both
# ends print the exchange hash, which binds the version string, both ephemeral
# public keys, the host key and the shared secret. Two processes that print the
# same 32 bytes independently derived the same transcript; if either side had
# hashed a field differently, or read one off the wire in the wrong order, the
# ids would differ and everything downstream would still "work" -- decryption
# would simply fail, which is a much worse thing to debug.
#
# Exit 0 on success. Every failure prints what it expected before it exits.
set -eu

DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
[ -x "$KRC" ] || KRC=krc

W=$(mktemp -d)
cleanup() {
    [ -n "${SRVPID:-}" ] && kill "$SRVPID" 2>/dev/null
    rm -rf "$W"
}
trap cleanup EXIT INT TERM

BIN="$W/arshcli"
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/tools/arshcli.kr" -o "$BIN" >/dev/null

fail() { echo "arsh-loopback: $*" >&2; exit 1; }

# `exec 5<&-` AND NOT `exec 5<&- 2>/dev/null`. An `exec` with no command applies
# its redirections to the SHELL, permanently: the `2>/dev/null` meant to quieten
# a failed close silently sent every later diagnostic -- including `fail`'s own
# message -- to /dev/null for the rest of the run. That is how a caught mutant
# came back as "exit 1" with an empty log, twice, and it cost a trace to find.
# There is nothing to quieten anyway: closing a descriptor that is open does not
# write to stderr.

# EVERY `set -e` EXIT NAMES ITS LINE. Without this a failing bare test -- a
# `[ ... ]` that is false, a pipeline that returns non-zero -- ends the script
# with status 1 and NOT ONE WORD of output, which is the worst behaviour a
# harness can have: the caller sees a red row and no reason for it. It happened
# twice while this file was being extended, and the second time cost a mutation
# run to locate. `set -E` so the trap survives into functions and subshells.
# ONLY WHILE errexit IS ON. Several tests below deliberately run a command that
# must fail, inside `set +e`; without this guard the trap reported each of them
# as an unexplained abort and buried the one real message in noise. `case $-`
# is the state of the flag at the moment the trap fires.
set -E
trap 'rc=$?; case $- in *e*) echo "arsh-loopback: FAILED at line $LINENO with status $rc (set -e, no message)" >&2 ;; esac' ERR

# --- a host key, generated here so no key ever lands in the tree -------------
KEYS=$("$BIN" keygen) || fail "keygen failed"
SK=$(printf '%s\n' "$KEYS" | sed -n 's/^sk //p')
[ ${#SK} -eq 64 ] || fail "keygen gave a ${#SK}-char secret, wanted 64"

# --- start a server on a port nothing else holds -----------------------------
#
# Synchronised through a fifo rather than a sleep: the script blocks until the
# server has actually printed "listening", so there is no race to lose and no
# arbitrary delay to tune.
SRVPID=
start_server() {
    rm -f "$W/srv.fifo"
    mkfifo "$W/srv.fifo"
    timeout 30 "$BIN" "${2:-serve}" "$1" "$SK" > "$W/srv.fifo" 2>&1 &
    SRVPID=$!
    exec 3< "$W/srv.fifo"
    IFS= read -r -t 20 SRV_PK_LINE <&3 || return 1
    case "$SRV_PK_LINE" in
        "pk "*) ;;
        *) return 1 ;;
    esac
    IFS= read -r -t 20 SRV_READY <&3 || return 1
    [ "$SRV_READY" = "listening" ] || return 1
    return 0
}

PORT=0
TRY=0
while [ "$TRY" -lt 8 ]; do
    CAND=$(( 20000 + ($$ + TRY * 1471) % 40000 ))
    if start_server "$CAND"; then
        PORT=$CAND
        break
    fi
    exec 3<&- || true
    kill "$SRVPID" 2>/dev/null || true
    SRVPID=
    TRY=$(( TRY + 1 ))
done
[ "$PORT" -ne 0 ] || fail "could not bind a port in 8 tries"

PK=${SRV_PK_LINE#pk }
[ ${#PK} -eq 64 ] || fail "server announced a ${#PK}-char host key, wanted 64"

# --- the client ---------------------------------------------------------------
MSG="apexrift speaks for itself"
CLI=$("$BIN" connect 127.0.0.1 "$PORT" "$PK" "$MSG") || fail "client failed: $CLI"

CLI_SESSION=$(printf '%s\n' "$CLI" | sed -n 's/^session //p')
CLI_REPLY=$(printf '%s\n' "$CLI" | sed -n 's/^reply //p')
[ -n "$CLI_SESSION" ] || fail "client printed no session id: $CLI"
[ "$CLI_REPLY" = "echo: $MSG" ] || fail "client read back [$CLI_REPLY], wanted [echo: $MSG]"

# The server's remaining output, now that the exchange is over.
SRV_SESSION=
SRV_RECV=
SRV_CLOSED=
while IFS= read -r -t 20 line <&3; do
    case "$line" in
        "session "*) SRV_SESSION=${line#session } ;;
        "recv "*)    SRV_RECV=${line#recv } ;;
        closed)      SRV_CLOSED=yes ;;
        truncated)   fail "server saw a truncated session" ;;
        refused)     fail "server refused a record the client sealed" ;;
    esac
done
exec 3<&-
wait "$SRVPID" || fail "server exited non-zero"
SRVPID=

[ "$SRV_RECV" = "$MSG" ] || fail "server received [$SRV_RECV], wanted [$MSG]"
[ "$SRV_CLOSED" = yes ] || fail "server never saw the authenticated close"
[ "$SRV_SESSION" = "$CLI_SESSION" ] || \
    fail "session ids differ -- client $CLI_SESSION, server $SRV_SESSION"

# --- a pinned key that does not match must be refused ------------------------
#
# Not a formality: the pin check is the ENTIRE trust model, and it is the one
# thing a working handshake cannot demonstrate. Flip one hex digit of the host
# key and the client must refuse BEFORE it derives anything.
# ONE DIGIT DIFFERENT, and the arithmetic has to be one-way. This was
# `sed 's/^0/1/; s/^[1-9a-f]/0/'`, and a key beginning with 0 went 0 -> 1 and
# then straight back to 0 under the second expression -- a key identical to the
# original, one run in sixteen, which turned the pin row into a coin flip. It
# was found by a mutation aimed at something else entirely.
BAD="${PK%?}"
case "${PK#"${PK%?}"}" in
    0) BAD="${BAD}1" ;;
    *) BAD="${BAD}0" ;;
esac
[ "$BAD" != "$PK" ] || fail "could not perturb the host key"
start_server "$PORT" || fail "could not restart the server for the pin test"
set +e
OUT=$("$BIN" connect 127.0.0.1 "$PORT" "$BAD" "$MSG")
RC=$?
set -e
[ "$RC" -eq 4 ] || fail "wrong pin exited $RC, wanted 4 -- output: $OUT"
printf '%s\n' "$OUT" | grep -q '^host-key-refused$' || \
    fail "wrong pin did not say host-key-refused: $OUT"
exec 3<&-
kill "$SRVPID" 2>/dev/null || true
SRVPID=

# --- a second session must not reuse the first one's transcript --------------
#
# Same host key, same port, fresh ephemerals. An id that repeated would mean the
# ephemeral keypair was not ephemeral, which is invisible in a single run.
start_server "$PORT" || fail "could not restart the server for the freshness test"
PK2=${SRV_PK_LINE#pk }
[ "$PK2" = "$PK" ] || fail "the host key changed between runs"
CLI2=$("$BIN" connect 127.0.0.1 "$PORT" "$PK" "$MSG") || fail "second client failed: $CLI2"
CLI2_SESSION=$(printf '%s\n' "$CLI2" | sed -n 's/^session //p')
[ -n "$CLI2_SESSION" ] || fail "second client printed no session id"
[ "$CLI2_SESSION" != "$CLI_SESSION" ] || \
    fail "two sessions share a transcript -- the ephemeral key is not ephemeral"
exec 3<&-
wait "$SRVPID" || fail "server exited non-zero on the second session"
SRVPID=

# --- the same server with the stream already on fd 0 and fd 1 ----------------
#
# `stdio` mode is not a convenience: it is the shape QEMU's guestfwd needs, so
# the x86_64 gate can stand a Linux ARSH peer in front of ApexRift's own TCP
# stack. Exercised here as well as there because a break in it should be visible
# without booting anything, and because this is the only place its DIAGNOSTIC
# ROUTING is checked -- in that mode stdout is the encrypted wire, and a status
# line written to it would be injected into the record stream.
INETD="$W/inetd.py"
cat > "$INETD" <<'PYEOF'
import socket, subprocess, sys
port = int(sys.argv[1])
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(1)
print("listening", flush=True)
c, _ = s.accept()
p = subprocess.run(sys.argv[2:], stdin=c.fileno(), stdout=c.fileno())
c.close()
s.close()
sys.exit(p.returncode)
PYEOF
rm -f "$W/inetd.fifo"; mkfifo "$W/inetd.fifo"
timeout 30 python3 "$INETD" "$PORT" "$BIN" stdio "$SK" > "$W/inetd.fifo" 2>"$W/stdio.err" &
INETDPID=$!
exec 4< "$W/inetd.fifo"
IFS= read -r -t 20 IREADY <&4 || fail "the inetd wrapper never came up"
[ "$IREADY" = listening ] || fail "the inetd wrapper said [$IREADY]"
CLI3=$("$BIN" connect 127.0.0.1 "$PORT" "$PK" "$MSG") || fail "stdio client failed: $CLI3"
exec 4<&-
wait "$INETDPID" || fail "the stdio server exited non-zero"
CLI3_SESSION=$(printf '%s\n' "$CLI3" | sed -n 's/^session //p')
CLI3_REPLY=$(printf '%s\n' "$CLI3" | sed -n 's/^reply //p')
[ "$CLI3_REPLY" = "echo: $MSG" ] || fail "stdio server echoed [$CLI3_REPLY]"
SRV3_SESSION=$(sed -n 's/^session //p' "$W/stdio.err")
[ "$SRV3_SESSION" = "$CLI3_SESSION" ] || \
    fail "stdio session ids differ -- client $CLI3_SESSION, server $SRV3_SESSION"
grep -q '^closed$' "$W/stdio.err" || fail "the stdio server never saw the close"
# Nothing human-readable may have gone to the wire. If a status line had, the
# client would have failed to authenticate a record -- but assert it directly,
# because a diagnostic that lands in the stream between records could go
# unnoticed until a payload happened to straddle it.
grep -q '^pk ' "$W/stdio.err" || fail "the stdio server did not put its key on fd 2"

# --- the shell channel -------------------------------------------------------
#
# WHAT THIS ADDS OVER THE ROWS ABOVE. Everything so far moved bytes. This runs a
# real program on the far end and checks the three things a remote shell is for:
# its stdout arrives, its stderr arrives SEPARATELY, and its exit status is the
# client's own. A channel that merged the two streams, or that reported 0 for
# every command, would pass every transport row in this file.
shell_run() {   # <expected-rc> <command>  -- prints stdout, stderr goes to $W/x.err
    start_server "$PORT" shell-serve || fail "could not start the shell server"
    set +e
    "$BIN" exec 127.0.0.1 "$PORT" "$PK" "$2" 2>"$W/x.err"
    SHRC=$?
    set -e
    exec 3<&-
    wait "$SRVPID" >/dev/null 2>&1 || true
    SRVPID=
    [ "$SHRC" -eq "$1" ] || fail "[$2] exited $SHRC, wanted $1"
}

OUT=$(shell_run 0 'echo hello')
[ "$OUT" = hello ] || fail "the remote stdout was [$OUT], wanted [hello]"

# STDERR MUST NOT BE ON STDOUT. The whole reason stderr has an opcode of its own
# is that a diagnostic mixed into a program's output corrupts whatever consumes
# it -- and the failure is invisible in any test that captures both together.
OUT=$(shell_run 0 'echo out; echo err >&2')
[ "$OUT" = out ] || fail "stderr leaked into stdout: [$OUT]"
grep -q '^err$' "$W/x.err" || fail "the remote stderr never arrived: $(cat "$W/x.err")"

# THE STATUS IS THE CLIENT'S OWN EXIT CODE, which is what makes the client
# usable in a script at all.
OUT=$(shell_run 7 'exit 7')
OUT=$(shell_run 127 'definitely-not-a-command-9f2a')
OUT=$(shell_run 137 'kill -9 $$')

# STDIN IS FORWARDED, and EOF on it becomes a CLOSE record which the far end
# turns into EOF on the program's stdin. Without that, `cat` never finishes.
start_server "$PORT" shell-serve || fail "could not start the shell server for stdin"
set +e
OUT=$(printf 'one\ntwo\n' | "$BIN" exec 127.0.0.1 "$PORT" "$PK" 'cat' 2>"$W/x.err")
SHRC=$?
set -e
exec 3<&-
wait "$SRVPID" >/dev/null 2>&1 || true
SRVPID=
[ "$SHRC" -eq 0 ] || fail "cat over the channel exited $SHRC"
[ "$OUT" = "$(printf 'one\ntwo')" ] || fail "stdin was not forwarded: [$OUT]"

# MORE THAN ONE RECORD OF OUTPUT. 4 KiB is the server's read size, so this
# crosses it several times -- a client that only ever read one record would
# return a short answer and look right.
start_server "$PORT" shell-serve || fail "could not start the shell server for the long run"
set +e
LONG=$("$BIN" exec 127.0.0.1 "$PORT" "$PK" 'head -c 40000 /dev/zero | tr "\\0" "x"' 2>"$W/x.err" | wc -c)
set -e
exec 3<&-
wait "$SRVPID" >/dev/null 2>&1 || true
SRVPID=
[ "$LONG" -eq 40000 ] || fail "40000 bytes of output arrived as $LONG"

# AND THE ECHO SERVER REFUSES AN EXEC. The direction table is not decoration:
# a server that answered a request to run something with an echo of the command
# would look exactly like success to a careless client.
start_server "$PORT" || fail "could not start the echo server for the exec test"
set +e
OUT=$("$BIN" exec 127.0.0.1 "$PORT" "$PK" 'echo hello' 2>&1)
SHRC=$?
set -e
SRVSAID=""
while IFS= read -r -t 5 line <&3; do SRVSAID="$SRVSAID$line
"; done
exec 3<&-
kill "$SRVPID" 2>/dev/null || true
SRVPID=
[ "$SHRC" -ne 0 ] || fail "the echo server accepted an EXEC"
# THE REFUSAL MUST BE BY NAME. A non-zero exit alone proves nothing here: an
# echo server that simply ignored the opcode would also end the session
# non-zero, by hanging until its timeout -- which is what a mutation deleting
# the refusal actually did, and this row passed it.
printf '%s' "$SRVSAID" | grep -q 'it runs nothing' || \
    fail "the echo server did not refuse the EXEC by name: $SRVSAID"

# --- a real terminal ---------------------------------------------------------
#
# WHAT A PTY BUYS THAT THREE PIPES DO NOT, and why it is worth a second spawn
# path: a controlling terminal. Without one `sh -i` refuses to be interactive --
# no prompt, no job control, no echo -- so an operator sees nothing they type
# and nothing to type at. The three rows below are the three things that proves:
# the program's stdin IS a tty, it has the size the client asked for, and the
# shell prompted.
start_server "$PORT" shell-serve || fail "could not start the shell server for the pty"
set +e
# THE MARKER IS SPLIT IN THE COMMAND AND WHOLE IN THE OUTPUT, and that is not
# a flourish. A pty ECHOES what is typed, so everything sent arrives back in the
# capture -- and the first version of this row grepped for a string that the
# command it sent contained verbatim. It passed with the controlling terminal
# deliberately removed, because it was matching its own keystrokes. `HAVE""CTTY`
# echoes as written and prints as one word.
PTYOUT=$(printf 'tty\nstty size\n( : < /dev/tty ) 2>/dev/null && echo HAVE""CTTY || echo NO""CTTY\nexit\n' | "$BIN" pty 127.0.0.1 "$PORT" "$PK" 2>"$W/x.err")
PTYRC=$?
set -e
exec 3<&-
wait "$SRVPID" >/dev/null 2>&1 || true
SRVPID=
[ "$PTYRC" -eq 0 ] || fail "the pty session exited $PTYRC: $(cat "$W/x.err")"
printf '%s' "$PTYOUT" | grep -q '/dev/pts/' || fail "the program's stdin was not a tty: $PTYOUT"
# THE SIZE IS THE ONE THE CLIENT SENT. A fresh pty is 0x0, and a WINCH that
# arrived after the spawn -- or was byte-swapped -- would leave it that way or
# some other number entirely.
printf '%s' "$PTYOUT" | grep -q '24 80' || fail "stty size did not report 24 80: $PTYOUT"
# AND THE SHELL PROMPTED.
printf '%s' "$PTYOUT" | grep -q 'arsh\$' || fail "the shell did not prompt: $PTYOUT"
# A CONTROLLING TERMINAL, which is a stronger claim than "stdin is a tty" and a
# separate mechanism: TIOCSCTTY after setsid. Opening /dev/tty is what fails
# without one. MEASURED: deleting the TIOCSCTTY call left every other row in
# this section green -- dash prompts on any tty, controlling or not -- so the
# ioctl that gives the session job control had no test at all until this line.
printf '%s' "$PTYOUT" | grep -q 'HAVECTTY' || \
    fail "the shell had no CONTROLLING terminal, so ^C would reach nothing: $PTYOUT"

# A pty session reports its exit status like any other.
start_server "$PORT" shell-serve || fail "could not start the shell server for the pty status"
set +e
printf 'exit 9\n' | "$BIN" pty 127.0.0.1 "$PORT" "$PK" >/dev/null 2>"$W/x.err"
PTYRC=$?
set -e
exec 3<&-
wait "$SRVPID" >/dev/null 2>&1 || true
SRVPID=
[ "$PTYRC" -eq 9 ] || fail "a pty session exited $PTYRC, wanted 9"

# --- and the same direction rule on the Linux client -------------------------
#
# The guest gate checks this against `net/arsh_tcp.kr`. This checks the OTHER
# client, because the two enforce it separately and a rule enforced in one
# implementation is not a rule.
rm -f "$W/inetd.fifo"; mkfifo "$W/inetd.fifo"
timeout 30 python3 "$INETD" "$PORT" "$BIN" hostile-exec "$SK" > "$W/inetd.fifo" 2>"$W/hostile.err" &
INETDPID=$!
exec 4< "$W/inetd.fifo"
IFS= read -r -t 20 IREADY <&4 || fail "the hostile wrapper never came up"
[ "$IREADY" = listening ] || fail "the hostile wrapper said [$IREADY]"
set +e
OUT=$("$BIN" exec 127.0.0.1 "$PORT" "$PK" 'echo hello' 2>&1)
SHRC=$?
set -e
exec 4<&-
wait "$INETDPID" >/dev/null 2>&1 || true
[ "$SHRC" -ne 0 ] || fail "the client accepted an EXEC from a server"
printf '%s' "$OUT" | grep -q 'not allowed from a server' || \
    fail "the client did not name the direction rule: $OUT"
grep -q '^sent an EXEC as the server$' "$W/hostile.err" || \
    fail "the hostile peer never sent one, so nothing was tested"

# --- a peer that promises a record and stops ---------------------------------
#
# THE READ DEADLINE, WHICH NOTHING COULD REACH UNTIL THIS PEER EXISTED. ppoll
# says the socket is readable and the four-byte header says how much more is
# coming; a peer that sends the header and then nothing used to block the reader
# for as long as it cared to hold the connection -- one idle peer, one process,
# forever. `hostile-truncate` is that peer, and it handshakes honestly first,
# because the question is what happens to a session that was going fine.
#
# --idle=2 is why this row costs two seconds rather than thirty. The knob is
# also the only way to test the thing at all: a gate that waited out the default
# would spend half a minute asleep on every run.
rm -f "$W/inetd.fifo"; mkfifo "$W/inetd.fifo"
timeout 60 python3 "$INETD" "$PORT" "$BIN" hostile-truncate "$SK" > "$W/inetd.fifo" 2>"$W/trunc.err" &
INETDPID=$!
exec 4< "$W/inetd.fifo"
IFS= read -r -t 20 IREADY <&4 || fail "the truncating wrapper never came up"
[ "$IREADY" = listening ] || fail "the truncating wrapper said [$IREADY]"
T0=$(date +%s)
set +e
OUT=$("$BIN" --idle=2 exec 127.0.0.1 "$PORT" "$PK" 'echo hi' 2>&1)
SHRC=$?
set -e
T1=$(date +%s)
exec 4<&-
kill "$INETDPID" 2>/dev/null || true
[ "$SHRC" -ne 0 ] || fail "a half-sent record was accepted as a session"
printf '%s' "$OUT" | grep -q 'truncated' || fail "the client did not report truncation: $OUT"
# PROMPTLY, which is the whole claim. Without the deadline this returns only
# when something outside kills one end.
[ $(( T1 - T0 )) -lt 10 ] || fail "the deadline took $(( T1 - T0 ))s, so it is not the thing that ended the read"
grep -q '^sent a header and stopped$' "$W/trunc.err" || \
    fail "the peer never sent its half record, so nothing was tested"


# --- the collector: a server that runs nothing -------------------------------
#
# `collect` and `send` are what the handset's reporter does, in the same source
# the handset compiles, so the whole path is exercised here without a phone and
# a radio in it. Three claims, and the second is the one worth the script:
# bytes arrive intact, a CUT session never produces a file that looks complete,
# and a request to run something is refused rather than quietly ignored.

start_collector() {   # <port> <outfile>
    rm -f "$W/col.fifo"
    mkfifo "$W/col.fifo"
    timeout 60 "$BIN" collect "$1" "$SK" "$2" > "$W/col.fifo" 2>&1 &
    COLPID=$!
    exec 5< "$W/col.fifo"
    IFS= read -r -t 20 COL_PK <&5 || return 1
    case "$COL_PK" in "pk "*) ;; *) return 1 ;; esac
    IFS= read -r -t 20 COL_READY <&5 || return 1
    [ "$COL_READY" = listening ] || return 1
    return 0
}

CPORT=$(( PORT + 1 ))
CTRY=0
COLPID=
while [ "$CTRY" -lt 8 ]; do
    if start_collector "$CPORT" "$W/report.txt"; then break; fi
    exec 5<&- || true
    kill "$COLPID" 2>/dev/null || true
    COLPID=
    CTRY=$(( CTRY + 1 ))
    CPORT=$(( CPORT + 7 ))
done
[ "$CTRY" -lt 8 ] || fail "could not bind a collector port in 8 tries"

# A PAYLOAD THAT CROSSES SEVERAL RECORDS, and with NULs in it. One record would
# not exercise the chunking at all, and text-only content would let a copy that
# stops at the first zero byte pass -- which is the classic way a transfer that
# "works" loses the middle of a binary log.
head -c 90000 /dev/urandom > "$W/payload.bin"
head -c 4096 /dev/zero >> "$W/payload.bin"
head -c 90000 /dev/urandom >> "$W/payload.bin"
PLEN=$(stat -c%s "$W/payload.bin")

SENT=$("$BIN" send 127.0.0.1 "$CPORT" "$PK" < "$W/payload.bin" 2>&1) ||     fail "the sender failed: $SENT"
printf '%s' "$SENT" | grep -q '^delivered$' || fail "the sender did not see an ack: $SENT"
exec 5<&- || true
wait "$COLPID" 2>/dev/null || true

cmp -s "$W/payload.bin" "$W/report.txt" || fail "the collected file differs from what was sent"
[ "$(stat -c%s "$W/report.txt")" = "$PLEN" ] || fail "the collected file is the wrong length"
# THE COMMIT IS THE RENAME, so a leftover .part means it never happened even
# though the bytes are right.
[ ! -e "$W/report.txt.part" ] || fail "a committed transfer left its .part behind"

# --- a session that is cut leaves nothing that looks complete -----------------
CPORT=$(( CPORT + 13 ))
CTRY=0
while [ "$CTRY" -lt 8 ]; do
    if start_collector "$CPORT" "$W/cut.txt"; then break; fi
    exec 5<&- || true
    kill "$COLPID" 2>/dev/null || true
    COLPID=
    CTRY=$(( CTRY + 1 ))
    CPORT=$(( CPORT + 7 ))
done
[ "$CTRY" -lt 8 ] || fail "could not bind a second collector port in 8 tries"

# THE FIFO IS HELD OPEN BY THE GROUP, not by `cat` alone. Redirecting only the
# `cat` closes the write end the moment it finishes, the sender sees EOF, sends
# a proper CLOSE and the transfer commits -- which is what the first version of
# this test did, and it duly proved nothing while passing.
rm -f "$W/slow.fifo"; mkfifo "$W/slow.fifo"
( cat "$W/payload.bin"; sleep 30 ) > "$W/slow.fifo" &
FEEDER=$!
"$BIN" send 127.0.0.1 "$CPORT" "$PK" < "$W/slow.fifo" > "$W/cut.out" 2>&1 &
CUTSENDER=$!
sleep 3
kill -9 "$CUTSENDER" 2>/dev/null || true
kill -9 "$FEEDER" 2>/dev/null || true
IFS= read -r -t 20 CUTLINE <&5 || CUTLINE=""
exec 5<&- || true
wait "$COLPID" 2>/dev/null || true

[ ! -e "$W/cut.txt" ] || fail "a cut transfer produced a file named as a complete one"
[ -e "$W/cut.txt.part" ] || fail "a cut transfer left nothing at all, so nothing was tested"
[ -s "$W/cut.txt.part" ] || fail "the .part is empty, so the cut happened before any data"

# --- the collector runs nothing ----------------------------------------------
CPORT=$(( CPORT + 17 ))
CTRY=0
while [ "$CTRY" -lt 8 ]; do
    if start_collector "$CPORT" "$W/never.txt"; then break; fi
    exec 5<&- || true
    kill "$COLPID" 2>/dev/null || true
    COLPID=
    CTRY=$(( CTRY + 1 ))
    CPORT=$(( CPORT + 7 ))
done
[ "$CTRY" -lt 8 ] || fail "could not bind a third collector port in 8 tries"

set +e
EXOUT=$("$BIN" --idle=5 exec 127.0.0.1 "$CPORT" "$PK" 'echo should-not-run' 2>&1)
EXRC=$?
set -e
# THE COLLECTOR'S OWN WORDS, and this is the whole assertion. The first version
# of this test checked only that the client failed and that no file appeared --
# and it PASSED with the refusal deleted from the collector, because an ignored
# EXEC leads to an idle timeout that also fails the client and also commits
# nothing. Two true observations and a vacuous test. Only the refusal line
# distinguishes "refused it" from "sat there".
# EVERYTHING IT SAID, not its next line. The handshake prints `session <hash>`
# first, so a single read returns that and the refusal is still in the pipe --
# which is exactly what the first attempt asserted against. `cat` to EOF, which
# arrives when the collector exits.
COLSAID=$(timeout 20 cat <&5 || true)
exec 5<&- || true
wait "$COLPID" 2>/dev/null || true
case "$COLSAID" in
    *"it runs nothing"*) ;;
    *) fail "the collector did not refuse the EXEC, it said [$COLSAID]" ;;
esac
[ "$EXRC" -ne 0 ] || fail "the collector accepted an EXEC"
# AN `if`, NOT `grep ... && fail`. Under `set -e` the AND-list's status is the
# grep's when it does not match -- which is the PASSING case -- so the script
# exited 1 with nothing printed at all. A silent non-zero exit is the worst
# possible failure mode for a harness whose job is to say what went wrong.
if printf '%s' "$EXOUT" | grep -q 'should-not-run'; then fail "the collector ran the command"; fi
[ ! -e "$W/never.txt" ] || fail "a refused EXEC still committed a file"


# --- the file push: `putto` against a reference `put-serve` ------------------
#
# THIS IS THE PUT WIRE FORMAT CHECKED AGAINST A SECOND IMPLEMENTATION, not
# against itself. The real receiver is net/arsh_srv.kr wired to the kernel's TCP
# stack and cannot run here; `put-serve` mirrors its PUT logic in the same
# source `putto` seals with. So this proves the 16-byte [len][fnv] header is
# decoded the way it is written, and that the FNV the sender computes is the FNV
# the receiver recomputes -- a byte order wrong in both places on the phone
# would still round-trip here, but a DIFFERENCE between the two sides shows up
# as a checksum mismatch or a differing file, which is what this catches.
#
# The collector's `send` moves DATA records and commits on CLOSE; this moves
# opcode-9 PUT records with a length-and-checksum header and commits on a
# checksum match. They are different protocols and each has its own row.
start_putserve() {   # <port> <outfile> [idle-flag e.g. --idle=3]
    rm -f "$W/put.fifo"
    mkfifo "$W/put.fifo"
    timeout 60 "$BIN" ${3:-} put-serve "$1" "$SK" "$2" > "$W/put.fifo" 2>&1 &
    PUTPID=$!
    exec 5< "$W/put.fifo"
    IFS= read -r -t 20 PUT_PK <&5 || return 1
    case "$PUT_PK" in "pk "*) ;; *) return 1 ;; esac
    IFS= read -r -t 20 PUT_READY <&5 || return 1
    [ "$PUT_READY" = listening ] || return 1
    return 0
}

PPORT=$(( PORT + 137 ))
PTRY=0
PUTPID=
while [ "$PTRY" -lt 8 ]; do
    if start_putserve "$PPORT" "$W/pushed.bin"; then break; fi
    exec 5<&- || true
    kill "$PUTPID" 2>/dev/null || true
    PUTPID=
    PTRY=$(( PTRY + 1 ))
    PPORT=$(( PPORT + 11 ))
done
[ "$PTRY" -lt 8 ] || fail "could not bind a put-serve port in 8 tries"

# A PAYLOAD THAT CROSSES THE 8000-BYTE CHUNK SEVERAL TIMES, with NULs, for the
# same reasons the collector's does: one chunk exercises no chunking, and a copy
# that stops at the first zero byte would pass on text.
head -c 70000 /dev/urandom > "$W/push.bin"
head -c 4096 /dev/zero >> "$W/push.bin"
head -c 70000 /dev/urandom >> "$W/push.bin"
UPLEN=$(stat -c%s "$W/push.bin")

set +e
PUSHED=$("$BIN" putto 127.0.0.1 "$PPORT" "$PK" "$W/push.bin" 2>&1)
PUSHRC=$?
set -e
exec 5<&- || true
wait "$PUTPID" 2>/dev/null || true
PUTPID=
[ "$PUSHRC" -eq 0 ] || fail "the push exited $PUSHRC: $PUSHED"
printf '%s' "$PUSHED" | grep -q 'checksum matched' || fail "the push did not report a matched checksum: $PUSHED"
cmp -s "$W/push.bin" "$W/pushed.bin" || fail "the pushed file differs from what was sent"
[ "$(stat -c%s "$W/pushed.bin")" = "$UPLEN" ] || fail "the pushed file is the wrong length"
[ ! -e "$W/pushed.bin.part" ] || fail "a committed push left its .part behind"

# --- a push whose checksum does not describe its bytes is NOT committed -------
#
# This is the row the happy path cannot give: it proves the receiver's mismatch
# branch runs. `putto --lie-fnv` seals a checksum that is off by one, so every
# byte arrives intact and the length is right, and ONLY the checksum comparison
# stands between the bytes and a rename. Without this, flipping the receiver's
# `==` to `!=` would pass the suite. The bytes must stay in `.part` under their
# temporary name and NOTHING may appear under the committed name.
start_putserve "$PPORT" "$W/liar.bin" || fail "could not restart put-serve for the lie test"
set +e
LIED=$("$BIN" putto --lie-fnv 127.0.0.1 "$PPORT" "$PK" "$W/push.bin" 2>&1)
LIERC=$?
set -e
exec 5<&- || true
wait "$PUTPID" 2>/dev/null || true
PUTPID=
[ "$LIERC" -ne 0 ] || fail "a bad-checksum push was accepted (exit 0): $LIED"
[ ! -e "$W/liar.bin" ] || fail "a bad-checksum push was committed under its final name"
[ -e "$W/liar.bin.part" ] || fail "a bad-checksum push left no .part -- the bytes vanished with no diagnosis"
# EVERY BYTE ARRIVED; ONLY THE CHECKSUM BLOCKED THE COMMIT. Without this the row
# would also pass a receiver that died before the comparison ran -- the .part is
# created before the first byte -- so the checksum branch would stay unproven.
cmp -s "$W/push.bin" "$W/liar.bin.part" || fail "the bad-checksum .part is not the bytes that were sent -- the mismatch branch was not what blocked it"

# --- a push that ends short of its declared length commits nothing -----------
#
# The push analogue of the collector's cut-transfer row, and DETERMINISTIC where
# killing a sender mid-stream over loopback is a race (144 KB is gone in
# milliseconds). `--lie-len` declares more bytes than the file has; the client
# sends the file's real length and stops, so the receiver is left waiting for a
# tail that never comes. It must time out, exit non-zero, and NOT rename the
# partial `.part` into place. A short `--idle` on both ends keeps the row fast.
start_putserve "$PPORT" "$W/shortpush.bin" "--idle=3" || fail "could not restart put-serve for the short-push test"
set +e
SHORT=$("$BIN" --idle=3 putto "--lie-len=$(( UPLEN + 10000 ))" 127.0.0.1 "$PPORT" "$PK" "$W/push.bin" 2>&1)
SHORTRC=$?
exec 5<&- || true
wait "$PUTPID" 2>/dev/null
PUTRC=$?
PUTPID=
set -e
[ "$SHORTRC" -ne 0 ] || fail "a short push was accepted by the client (exit 0): $SHORT"
[ "$PUTRC" -ne 0 ] || fail "put-serve reported success for a short push"
[ ! -e "$W/shortpush.bin" ] || fail "a short push was committed under its final name"
# THE FILE'S REAL BYTES ALL ARRIVED; only the gap to the DECLARED length stopped
# the commit. Proves it was the incomplete branch, not an early death, that held
# it back.
[ "$(stat -c%s "$W/shortpush.bin.part" 2>/dev/null)" = "$UPLEN" ] || fail "the short-push .part is not the file's real length -- the incomplete branch was not what blocked it"


# --- client authentication ---------------------------------------------------
#
# The transport proves the SERVER to the client -- the host key signs the
# exchange hash. Nothing proved the client, which was right while the only
# server ran on Linux and was isolated by Linux, and is not right for a server
# on a handset whose shell is the kernel's own. One AUTH record, first, carrying
# a client public key and a signature over the session id.
#
# THE SESSION ID IS WHAT IS SIGNED, behind a domain prefix. It is the exchange
# hash, so it differs for every connection and binds the host key -- a signature
# over it cannot be replayed into another session and cannot be solicited by an
# impostor, who could not have produced the host signature the client already
# checked. The prefix keeps it from being a valid host-key signature over the
# same 32 bytes.

CKEYS=$("$BIN" keygen) || fail "client keygen failed"
CSK=$(printf '%s\n' "$CKEYS" | sed -n 's/^sk //p')
CPK=$(printf '%s\n' "$CKEYS" | sed -n 's/^pk //p')
[ ${#CSK} -eq 64 ] || fail "client keygen gave a ${#CSK}-char secret"
printf '%s\n' "$CSK" > "$W/client.key"
printf '# the authorised client\n%s\n' "$CPK" > "$W/auth.list"

OKEYS=$("$BIN" keygen) || fail "outsider keygen failed"
printf '%s\n' "$(printf '%s\n' "$OKEYS" | sed -n 's/^sk //p')" > "$W/outsider.key"

: > "$W/empty.list"

auth_port() {   # <listfile> -> sets APORT, starts a shell-serve, fd 6 is its output
    local tries=0
    APORT=$(( PORT + 101 ))
    while [ "$tries" -lt 8 ]; do
        rm -f "$W/auth.fifo"; mkfifo "$W/auth.fifo"
        timeout 30 "$BIN" --idle=4 "--auth=$1" shell-serve "$APORT" "$SK" > "$W/auth.fifo" 2>&1 &
        AUTHPID=$!
        exec 6< "$W/auth.fifo"
        if IFS= read -r -t 20 L1 <&6 && IFS= read -r -t 20 L2 <&6 && IFS= read -r -t 20 L3 <&6; then
            # three lines: the key count, the host pk, then `listening`
            case "$L3" in listening) return 0 ;; esac
        fi
        exec 6<&- || true
        kill "$AUTHPID" 2>/dev/null || true
        tries=$(( tries + 1 ))
        APORT=$(( APORT + 11 ))
    done
    return 1
}

# (a) the authorised client gets through and the command runs
auth_port "$W/auth.list" || fail "could not start an auth server"
set +e
AOUT=$("$BIN" "--key=$W/client.key" exec 127.0.0.1 "$APORT" "$PK" 'echo AUTHORISED-OK' 2>&1)
ARC=$?
set -e
ASRV=$(timeout 10 cat <&6 || true); exec 6<&- || true; wait "$AUTHPID" 2>/dev/null || true
[ "$ARC" -eq 0 ] || fail "an authorised client was refused: $AOUT"
printf '%s' "$AOUT" | grep -q 'AUTHORISED-OK' || fail "the authorised command did not run: $AOUT"
printf '%s' "$ASRV" | grep -q "^auth $CPK$" || fail "the server did not report the client key it accepted"

# (b) AN UNLISTED KEY IS REFUSED, and this is the one that matters. The
#     signature is perfectly valid -- it is a real key signing a real session --
#     so only the allow-list stands between it and a shell.
auth_port "$W/auth.list" || fail "could not start an auth server (b)"
set +e
BOUT=$("$BIN" "--key=$W/outsider.key" exec 127.0.0.1 "$APORT" "$PK" 'echo MUST-NOT-RUN' 2>&1)
BRC=$?
set -e
BSRV=$(timeout 10 cat <&6 || true); exec 6<&- || true; wait "$AUTHPID" 2>/dev/null || true
[ "$BRC" -ne 0 ] || fail "an unlisted key was accepted"
printf '%s' "$BSRV" | grep -q 'auth-refused' || fail "the server did not refuse the unlisted key: $BSRV"
if printf '%s%s' "$BOUT" "$BSRV" | grep -q 'MUST-NOT-RUN'; then fail "a refused client still ran its command"; fi

# (c) NO auth at all is refused, and by ORDER rather than by absence: the server
#     reads exactly one record and it must be the AUTH. A client that sends its
#     EXEC first must not be served and then asked.
auth_port "$W/auth.list" || fail "could not start an auth server (c)"
set +e
COUT=$("$BIN" --idle=3 exec 127.0.0.1 "$APORT" "$PK" 'echo MUST-NOT-RUN' 2>&1)
CRC=$?
set -e
CSRV=$(timeout 10 cat <&6 || true); exec 6<&- || true; wait "$AUTHPID" 2>/dev/null || true
[ "$CRC" -ne 0 ] || fail "an unauthenticated client was accepted"
printf '%s' "$CSRV" | grep -q 'the first record was not an auth' || \
    fail "the server did not refuse on ordering: $CSRV"
if printf '%s%s' "$COUT" "$CSRV" | grep -q 'MUST-NOT-RUN'; then fail "an unauthenticated client ran its command"; fi

# (d) AN EMPTY ALLOW-LIST REFUSES EVERYONE. The direction is the safety of the
#     whole scheme: "the file was not there" is what a wrong path, an unmounted
#     volume or a skipped deployment step looks like, and it must never be the
#     configuration that lets anybody in.
auth_port "$W/empty.list" || fail "could not start an auth server (d)"
set +e
DOUT=$("$BIN" "--key=$W/client.key" exec 127.0.0.1 "$APORT" "$PK" 'echo MUST-NOT-RUN' 2>&1)
DRC=$?
set -e
DSRV=$(timeout 10 cat <&6 || true); exec 6<&- || true; wait "$AUTHPID" 2>/dev/null || true
[ "$DRC" -ne 0 ] || fail "an empty allow-list accepted a client"
printf '%s' "$DSRV" | grep -q 'auth-refused' || fail "an empty allow-list did not refuse: $DSRV"
if printf '%s%s' "$DOUT" "$DSRV" | grep -q 'MUST-NOT-RUN'; then fail "an empty allow-list ran a command"; fi


# --- the hostile CLIENT, against a server ------------------------------------
#
# The hostile-* modes above are SERVERS, written when ApexRift was only ever the
# client. It serves now, so the attacks have to run the other way.
#
# THIS RUNS THEM AGAINST arshcli's OWN SERVER, which is not the implementation
# they were written for -- net/arsh_srv.kr on the handset is -- and that is the
# point rather than a compromise. Both parse the same protocol from the same
# net/arsh.kr, so an attack that this one accepts is one worth looking at on the
# other; and it means the attacks stay regression-tested on every gate run
# instead of only when somebody has a phone in front of them.
#
# WHAT IS ASSERTED HERE IS "NOT ANSWERED", and that is less than it sounds.
# arshcli's server handles one connection and exits, so this cannot say whether
# a server SURVIVES an attack -- and a server that silently ignored a hostile
# record would pass this too. Stated rather than left to be assumed.
#
# SURVIVAL WAS PROVEN ON THE HANDSET instead, which is where it matters and
# where the property is even meaningful: all ten sent over the radio, all ten
# refused, and `arsh-srv` afterwards reporting the listener still up, ten
# sessions authenticated and nine protocol faults counted. That run is also what
# showed the faults were not being counted at all, which is the sort of thing
# only a real attack against a real server finds.
#
# The messages are deliberately not compared: a kernel with one socket says
# different things from a Linux process with a fork, and pinning either
# server's wording here would make the other one wrong.
# `ATK` AND NOT `W`, because `$W` is this script's temporary directory -- the
# first draft used it for the attack name too and passed `--key=len-zero/...`.
for ATK in len-zero len-huge len-lie opcode-exit opcode-stderr opcode-bogus \
           exec-first auth-twice tag-flip half-record; do
    auth_port "$W/auth.list" || fail "no auth server for attack $ATK"
    set +e
    AOUT2=$("$BIN" --idle=4 "--key=$W/client.key" attack 127.0.0.1 "$APORT" "$PK" "$ATK" 2>&1)
    ARC2=$?
    set -e
    exec 6<&- || true
    kill "$AUTHPID" 2>/dev/null || true
    wait "$AUTHPID" 2>/dev/null || true
    # A SERVER THAT ANSWERED AN ATTACK IS THE FAILURE. The hostile client says
    # so in as many words and exits 9; anything else is a refusal.
    if printf '%s' "$AOUT2" | grep -q 'THE SERVER ANSWERED'; then
        fail "attack [$ATK] was answered: $AOUT2"
    fi
    [ "$ARC2" -ne 9 ] || fail "attack [$ATK] reported acceptance"
done

echo "arsh-loopback: handshake agreed, both directions carried, pin enforced, sessions fresh, stdio clean, shell channel live, a real pty, direction rule enforced, reads bounded, collector round-trips intact, a cut transfer commits nothing, a file push round-trips with a matched checksum, a bad checksum and a short push each commit nothing, EXEC refused, client auth enforced against an unlisted key an absent one and an empty list, ten hostile records refused"
