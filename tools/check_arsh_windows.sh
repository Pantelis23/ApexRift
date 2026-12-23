#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# tools/check_arsh_windows.sh [script] -- tools/arsh-windows.sh itself: how it ends on
# signals, and what it says when a client cannot connect. The compiler, Wine,
# wineserver and both programs are stubs, so it takes seconds and needs no Wine.
# One `PASS <claim>` or `FAIL <claim>: <why>` line per claim, then `COUNT <pass> <fail>`.
set -u
DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
S=${1:-$DIR/tools/arsh-windows.sh}
T=$(mktemp -d); RP=
trap '[ -n "$RP" ] && kill -KILL "$RP" 2>/dev/null; rm -rf "$T"' EXIT
NP=0; NF=0
ok()  { echo "PASS $1"; NP=$((NP+1)); }
bad() { echo "FAIL $1: $2"; NF=$((NF+1)); }
mkdir "$T/bin" "$T/tmp"
# The "compiler": every output is the stub Linux program.
cat > "$T/bin/krc" <<'X'
#!/bin/bash
while [ $# -gt 1 ]; do [ "$1" = -o ] && cp "$(dirname "$0")/lin" "$2"; shift; done
X
# The Linux program: a server that announces itself and waits, or is gone before its client ends.
cat > "$T/bin/lin" <<'X'
#!/bin/bash
for a in "$@"; do case "$a" in
    keygen) printf 'sk %064d\npk %064d\n' $RANDOM $RANDOM; exit ;;
    shell-serve|serve|collect) echo listening; [ "$STUB" = early ] && exec sleep 0.3; exec sleep 100 ;;
esac; done
X
# Wine: the first client stops the run when a signal test wants it to; an exec is refused after 1 s.
cat > "$T/bin/wine" <<'X'
#!/bin/bash
case " $* " in
    *" version "*) [ "$STUB" = signal ] && { : > "$MARK/client"; sleep 1; }; echo 'arsh unstamped.......................' ;;
    *" keygen "*) printf 'sk %064x\npk %064x\n' $RANDOM $RANDOM ;;
    *" exec "*) sleep 1; echo 'arshcli: connect failed' >&2; exit 2 ;;
esac
X
cat > "$T/bin/wineserver" <<'X'
#!/bin/bash
[ "$1" = -w ] && { : > "$MARK/wait"; sleep 2; : > "$MARK/waited"; }
exit 0
X
chmod +x "$T"/bin/*
start() { rm -rf "$T/m" "$T/tmp"; mkdir "$T/m" "$T/tmp"
    TMPDIR="$T/tmp" MARK="$T/m" STUB="$1" KRC="$T/bin/krc" APEX_WINE="$T/bin/wine" bash "$S" > "$T/out" 2>&1 < /dev/null & RP=$!; }
until_() { local i=0; while [ "$i" -lt 300 ]; do eval "$1" && return 0; sleep 0.1; i=$((i+1)); done; return 1; }

# --- a second signal while the cleanup waits for wineserver ---
for sig in TERM HUP; do
    c="a $sig during the cleanup does not cut it short"
    start signal
    if until_ '[ -e "$T/m/client" ]' && kill -TERM "$RP" && until_ '[ -e "$T/m/wait" ]'; then
        kill -$sig "$RP"; wait "$RP"; rc=$?; RP=
        left=$(ls "$T/tmp")
        if [ "$rc" = 143 ] && [ -z "$left" ] && [ -e "$T/m/waited" ] && ! grep -q '^COUNT' "$T/out"; then ok "$c"
        else bad "$c" "exit $rc, left behind [$left]"; fi
    else bad "$c" "the run never got that far: $(tail -1 "$T/out")"; fi
done

# --- a client that cannot connect ---
# The row says which side it was, and the run does not wait for the server's whole life.
K="windows: exec runs on a Linux peer"
for w in "alive was alive" "early had ended"; do
    c="a connect failure says the server ${w#* }"
    start "${w%% *}"; t0=$SECONDS
    if until_ 'grep -q "^FAIL $K" "$T/out"'; then
        s=$((SECONDS-t0)); l=$(grep -m1 "^FAIL $K" "$T/out")
        if printf '%s' "$l" | grep -qE "\(the client ran 1\.[0-9]{3} s; the server ${w#* } when it ended\)\$" && [ "$s" -lt 20 ]; then ok "$c"
        else bad "$c" "after $s s: $l"; fi
    else bad "$c" "no such row within 30 s: $(tail -1 "$T/out")"; fi
    kill -TERM "$RP" 2>/dev/null; wait "$RP"; RP=
done

# --- the server's limit is longer than the client's, twice: wrun starts a client again on Wine's status 53 ---
c="a Linux server outlives the longest client run"
life=$(sed -n 's/^SRV_LIFE=\([0-9]*\)$/\1/p' "$S"); cl=$(sed -n 's/.*WINEDEBUG=-all timeout \([0-9]*\) "\$WINE" "\$exe".*/\1/p' "$S")
if [ -n "$cl" ] && [ "${life:-0}" -gt $((2*cl)) ] && [ "$(grep -c 'timeout "$SRV_LIFE" "$LIN"' "$S")" = 2 ] \
   && ! grep -E 'timeout [0-9]+ "\$LIN".*(shell-serve|"\$mode")' "$S"; then ok "$c"
else bad "$c" "server [$life] s, client [$cl] s, started up to twice"; fi
echo "COUNT $NP $NF"
