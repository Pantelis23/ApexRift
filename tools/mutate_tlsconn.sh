#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation testing for crypto/tls_conn.kr, driven by a REAL handshake against openssl.
#
# Every other mutation campaign in this tree runs against published vectors. This one cannot:
# what tls_conn.kr does is not arithmetic, it is framing and sequencing, and the only witness
# to those is a peer that disagrees. So each mutant is compiled into the kernel, booted, and
# made to talk to `openssl s_server` with a freshly generated Ed25519 certificate.
#
# Nine cases per mutant, and every one of them earned its place -- the first version of this
# script used three, and twelve mutants lived through it:
#
#   1. the ordinary handshake, with the body checked BYTE-EXACT by fingerprint
#   2. the same through a relay that writes 48 bytes at a time, serving 35 KB, so no read
#      returns a whole record and the response spans many of them
#   3. a certificate message of ~20 KB, larger than one record, so it must be reassembled
#   4. a pin differing in its LAST byte only
#   5. an RSA certificate whose pin MATCHES, so the algorithm check is what refuses it
#   6. the right key pinned under a name of THE SAME LENGTH
#   7-9. one bit flipped, on request, in the CertificateVerify, in the server's Finished, and
#      in the session id echo -- the three refusals an honest peer cannot produce
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
F="$DIR/crypto/tls_conn.kr"
IMG="$DIR/build-mutconn.img"
BAK="$(mktemp)"; cp "$F" "$BAK"
trap 'cp "$BAK" "$F"; rm -f "$BAK" "$IMG"; pkill -f "tls_live_server.py --start $DIR/build-net/mut" 2>/dev/null' EXIT
mkdir -p "$DIR/build-net"

# A HOST PORT NOBODY ELSE HOLDS, free for TCP and UDP alike (the same helper as
# test.sh's preamble; this campaign used 14471-14484, test.sh's own range). Fixed numbers
# (18099, 5354, 5356) made two gates on one machine fight over them: with the
# gate lock gone (user, 2026-12-06), two parallel runs both failed "the peer did
# not answer" and the DNS rows. The kernel hands out an unused port for port 0;
# the loop keeps one that UDP can take too. The port is released before QEMU or
# the DNS server binds it, so another process could take it in between -- a far
# smaller window than a constant everyone shares.
free_port() {
    python3 -c '
import socket
for _ in range(50):
    t = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    t.bind(("127.0.0.1", 0)); p = t.getsockname()[1]
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        u.bind(("0.0.0.0", p))
    except OSError:
        t.close(); continue
    u.close(); t.close(); print(p); break
else:
    raise SystemExit("free_port: no port free for both TCP and UDP")
'
}

# One server, one boot, one answer. Returns the guest's output in LIVE_OUT.
live () {   # $1 label (names the directory; the port is free_port's), $2 server flags, $3 pin line (PINHEX substituted; empty for none),
            # $4 extra shell lines before the fetch
    local d="$DIR/build-net/mut$1"
    rm -rf "$d"; mkdir -p "$d"
    local port; port="$(free_port)"
    python3 "$DIR/tools/tls_live_server.py" --start "$d" --port "$port" $2 > "$d.log" 2>&1 &
    local i
    for i in $(seq 1 100); do
        grep -q '^ready' "$d.log" 2>/dev/null && break
        sleep 0.2
    done
    LIVE_PIN="$(grep '^pin ' "$d.log" | cut -d' ' -f2)"
    LIVE_FNV="$(grep '^fnv1a ' "$d.log" | cut -d' ' -f2)"
    # PINHEX is this run's real pin; PINFLIP is the same key with its LAST hex digit
    # changed -- the shape that separates a full comparison from one that checks a prefix.
    local flip
    flip="$(printf '%s' "$LIVE_PIN" | sed 's/.$/0/')"
    if [ "$flip" = "$LIVE_PIN" ]; then flip="$(printf '%s' "$LIVE_PIN" | sed 's/.$/1/')"; fi
    local w=""
    if [ -n "$3" ]; then
        w="write pins $(printf '%s' "$3" | sed "s/PINHEX/$LIVE_PIN/; s/PINFLIP/$flip/")\n"
    fi
    LIVE_OUT="$(printf "\n${w}${4}gets 10.0.2.2 kernrift.test /index.html ${port}\npoweroff\n" \
        | timeout 90 qemu-system-x86_64 -m 1024 -display none -serial stdio \
          -netdev user,id=n0 -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    pkill -f "tls_live_server.py --start $d" 2>/dev/null
}

# Nine cases per mutant. Each exists because something survived without it -- the first
# version of this script used only three, and twelve mutants lived.

# A server presenting a REAL hierarchy, with its root installed as the trust store. The
# pinned cases above cannot reach the CA path at all -- a pin short-circuits it -- so without
# this every stage-3 mutant would survive for want of a vector rather than for being right.
live_chain () {   # $1 label, $2 server flags, $3 extra shell lines
    local d="$DIR/build-net/mut$1"
    rm -rf "$d"; mkdir -p "$d"
    local port; port="$(free_port)"
    python3 "$DIR/tools/tls_live_server.py" --start "$d" --port "$port" $2 > "$d.log" 2>&1 &
    local i
    for i in $(seq 1 100); do
        grep -q '^ready' "$d.log" 2>/dev/null && break
        sleep 0.2
    done
    local root
    root="$(grep '^root ' "$d.log" | cut -d' ' -f2)"
    if [ -z "$root" ]; then LIVE_OUT="no root"; return; fi
    python3 "$DIR/tools/mkcabundle.py" "$d/ca.arb" "$root" >/dev/null 2>&1
    python3 - "$d/ca.arb" > "$d/script.txt" <<'PYEOF'
import sys
h = open(sys.argv[1], "rb").read().hex()
lines = ["writehex ca " + h[:400]] + ["appendhex ca " + h[i:i + 400]
                                      for i in range(400, len(h), 400)]
sys.stdout.write("\n".join(lines) + "\n")
PYEOF
    LIVE_OUT="$( { printf '\n'; cat "$d/script.txt"; printf "$3";
                   printf 'gets 10.0.2.2 kernrift.test /index.html %s\npoweroff\n' "$port"; } \
        | timeout 90 qemu-system-x86_64 -m 1024 -display none -serial stdio \
          -netdev user,id=n0 -device e1000,netdev=n0 -kernel "$IMG" 2>/dev/null \
        | tr -d '\r' | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g')"
    pkill -f "tls_live_server.py --start $d" 2>/dev/null
}

run () {
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 \
        --load-addr=0x400000 "$DIR/kernel.kr" -o "$IMG" >/dev/null 2>&1 || return 1

    # 1. The ordinary path.
    live 14471 "" "kernrift.test PINHEX" ""
    printf '%s' "$LIVE_OUT" | grep -qF "handshake ok" || return 1
    printf '%s' "$LIVE_OUT" | grep -qF "fnv1a 0x$LIVE_FNV" || return 1

    # 2. A HOSTILE NETWORK AND A BIG DOCUMENT AT ONCE: 48-byte writes with pauses, so no
    #    read returns a whole record, and 35 KB of body, so the response spans many records
    #    and has to be accumulated. Reading "one record per read" and forgetting to
    #    accumulate both survived every other case.
    live 14472 "--slow --big" "kernrift.test PINHEX" ""
    printf '%s' "$LIVE_OUT" | grep -qF "handshake ok" || return 1
    printf '%s' "$LIVE_OUT" | grep -qF "fnv1a 0x$LIVE_FNV" || return 1

    # 3. A CERTIFICATE MESSAGE BIGGER THAN A RECORD: ~20 KB of chain, so the message arrives
    #    split and must be reassembled before it parses. Every other case has messages that
    #    fit in the record that carried them, which left "a partial message is treated as
    #    complete" indistinguishable from working code.
    live 14479 "--chain" "kernrift.test PINHEX" ""
    printf '%s' "$LIVE_OUT" | grep -qF "handshake ok" || return 1
    printf '%s' "$LIVE_OUT" | grep -qF "fnv1a 0x$LIVE_FNV" || return 1

    # 4. A pin differing in ITS LAST BYTE ONLY. The obvious wrong pin differs in the first,
    #    which a comparison of four bytes still catches.
    live 14474 "" "kernrift.test PINFLIP" ""
    printf '%s' "$LIVE_OUT" | grep -qF "(E219)" || return 1
    printf '%s' "$LIVE_OUT" | grep -qE "tcp state 0, [1-9][0-9]+ bytes received" || return 1

    # 5. AN RSA CERTIFICATE, which now VERIFIES. This row asserted E226 until RSA-PSS
    #    landed, and stayed that way for two commits: the baseline was wrong rather than the
    #    code, so this whole campaign had not run green since. A campaign whose baseline
    #    fails reports nothing at all, which is why it went unnoticed.
    live 14480 "--rsa" "kernrift.test PINHEX" ""
    printf '%s' "$LIVE_OUT" | grep -qF "handshake ok" || return 1

    # 5b. And an ECDSA P-256 certificate, for the same reason.
    live 14483 "--ecdsa" "kernrift.test PINHEX" ""
    printf '%s' "$LIVE_OUT" | grep -qF "handshake ok" || return 1

    # 5c. E226 still has to be reachable, and now only an unsupported CURVE reaches it. A
    #     P-384 server cannot: its key signs a scheme we do not offer, so OpenSSL alerts
    #     before sending any certificate. Fault 6 rewrites the curve OID after the pin has
    #     matched, which is the only way to stand in front of that refusal.
    live 14484 "--ecdsa" "kernrift.test PINHEX" "tlsfault 6\n"
    printf '%s' "$LIVE_OUT" | grep -qF "(E226)" || return 1

    # 6. The right key under a name OF THE SAME LENGTH, differing only in its last byte.
    #    "kernrift.tesX" is 13 characters like "kernrift.test", so a pin store comparing
    #    lengths alone would match it. It must not. This row asserted E218 until the curated
    #    root staging landed (commit 1ce4613): the design is now "a pin if there is one, a
    #    chain otherwise", so a pin that does not apply to this host no longer refuses before
    #    the socket -- it falls to the CA path. The default leaf carries a CommonName and NO
    #    subjectAltName, and the client consults only the SAN, so the name does not cover the
    #    host and it is refused with E230. A pin comparison that matched too loosely would
    #    take the pin path with the correct key and hand back "handshake ok", which E230
    #    still distinguishes -- so the row keeps its teeth. Baseline rot exactly like case 5.
    live 14475 "" "kernrift.tesX PINHEX" ""
    printf '%s' "$LIVE_OUT" | grep -qF "(E230)" || return 1

    # 7-9. The three checks an honest peer cannot fail: openssl will not sign badly, will not
    #      send a bad MAC, and will not echo the wrong session id. One bit, flipped between
    #      arrival and verification, and the SPECIFIC code must come back.
    live 14476 "" "kernrift.test PINHEX" "tlsfault 1\n"
    printf '%s' "$LIVE_OUT" | grep -qF "(E220)" || return 1
    live 14477 "" "kernrift.test PINHEX" "tlsfault 2\n"
    printf '%s' "$LIVE_OUT" | grep -qF "(E221)" || return 1
    live 14478 "" "kernrift.test PINHEX" "tlsfault 3\n"
    printf '%s' "$LIVE_OUT" | grep -qF "(E215)" || return 1
    live 14482 "" "kernrift.test PINHEX" "tlsfault 5\n"
    printf '%s' "$LIVE_OUT" | grep -qF "(E225)" || return 1

    # 10-12. THE CA PATH, which no pinned case reaches. A real hierarchy with its root
    #        installed, then the same hierarchy with one thing wrong -- each of which would
    #        have connected happily under a pin, because a pin looks at neither dates nor
    #        names.
    live_chain 14485 "--chain-ca" ""
    printf '%s' "$LIVE_OUT" | grep -qF "handshake ok" || return 1
    live_chain 14486 "--chain-expired" ""
    printf '%s' "$LIVE_OUT" | grep -qF "(E229)" || return 1
    live_chain 14487 "--chain-badname" ""
    printf '%s' "$LIVE_OUT" | grep -qF "(E230)" || return 1
    return 0
}

echo "=== baseline (must PASS) ==="
if run; then echo "  baseline: PASS"; else echo "  baseline: FAIL"; exit 1; fi

# BASELINE-ONLY MODE, for hardtest.sh. A campaign whose baseline fails prints nothing and
# stops -- which is how this one stayed broken for two commits after RSA verification landed
# and its "an RSA certificate is refused" row stopped being true. The hard gate runs every
# campaign this far and no further, so a stale expectation is caught in minutes instead of
# whenever someone next sits through the mutants.
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# TEN REASONED SURVIVORS, each with its proof. Every one is a check an honest peer cannot
# make fail, and the fault hook covers the three that could be reached with a single flipped
# bit -- these are what is left.
#
#   "the low-order point check is dropped"
#       openssl will not send a low-order key share and nothing here can make it. The check
#       defends against a peer trying to FIX the shared secret, which is an attack rather
#       than a configuration.
#
#   "the record length bound is dropped"
#       A record claiming more than 2^14+256 octets is refused before its body is waited
#       for. openssl never sends one; the bound stops a bogus header becoming a 64 KiB wait.
#
#   "the initial record version is 0x0303"
#       RFC 8446 s5.1 says a server MUST accept either, and openssl does. The 0x0301 sent
#       here is what everything else sends, which matters only to middleboxes -- and this
#       harness has none.
#
#   "the write counter never advances"
#       This flow sends exactly ONE record per write epoch: a Finished, then a GET that fits
#       in a single record. So the counter is never read twice in one epoch and its advance
#       cannot be observed. It IS covered offline -- tlsrectest drives nonces at sequence 0,
#       1 and 255 against python-cryptography -- and it becomes live-testable the day this
#       client sends a request bigger than a record.
#
#   "a HelloRetryRequest is accepted as a ServerHello"
#       This client offers exactly one group, so an honest server either uses x25519 or gives
#       up: openssl with -groups P-384 answers with alert 40 rather than a retry. Forcing the
#       sentinel with fault 4 does not reach this check either, because a real ServerHello's
#       36-byte key_share is not the bare group a HRR carries, so tls_sh_parse refuses it
#       first with decode_error. The check is what refuses a GENUINE retry, and that a
#       genuine retry is recognised at all is proved offline: tlsclienttest parses RFC 8448's
#       published HelloRetryRequest and reports hrr=1.
#
#   "the key extraction failure is ignored"
#       PROVED unreachable behind the pin: the pin is a hash of the WHOLE
#       SubjectPublicKeyInfo, so any certificate whose SPKI parses far enough to be hashed
#       and matches a pin has an SPKI the operator chose. Reaching this line with an
#       unparseable one means the operator pinned a malformed certificate.
#
#   "the algorithm OID is not compared at all"  (every 3-byte OID becomes Ed25519)
#       The reasoning here USED TO BE that RSA and ECDSA are refused by the length test
#       before any comparison runs. That argument is retired: all three algorithms are now
#       verifiable, so the flags decide which verifier runs rather than whether to refuse.
#       What remains true is that no certificate a peer can send carries a three-byte
#       algorithm OID other than Ed25519's -- X25519's 1.3.101.110 differs only in its last
#       byte, and it is a key-agreement key that cannot sign, so no server has one.
#
#   "the OID length is not checked"  (the 3-byte gate always passes)
#       Redundant because the comparison behind it is against Ed25519's three bytes, and
#       RSA's and ECDSA's OIDs differ within their first three. The length test is what
#       stops those three bytes being read past the end of a shorter OID, which is why it
#       stays.
#
#   "the key length is not checked"  (pkeyl != 32)
#       Unreachable behind the OID check: an SPKI that says Ed25519 and carries anything but
#       32 bytes is not something openssl will produce, and a certificate that says anything
#       else has already been refused. The check is what stops a wrong-length key reaching a
#       verifier that assumes 32.
#
#   "a missing trust store is not an error"  (nroots == 0 is never true)
#       True while crypto/ca_roots.kr compiles roots in (two: ISRG Root X1 and X2),
#       tls_ca_load counts them before it opens the `ca` file, which can only add to them
#       (ca_bundle_parse returns 0 or a count no larger than the free space), and the test
#       follows the load directly. NOT IN THE LIST BELOW: roots_built_in() compares those
#       lines with the source, whole and without comments or spacing, and the mutant counts
#       as a survivor again the day one of them reads differently. Then reason again.
#
#   "a post-handshake message is read as body bytes"
#       PROVED redundant by the line after it: `if ict != TLS_CT_APPDATA { continue }` skips
#       handshake records anyway. The explicit test names what is expected there -- session
#       tickets and KeyUpdates -- rather than lumping them in with the unknown.
EQUIV="the key extraction failure is ignored|the algorithm OID is not compared at all|the OID length is not checked|the key length is not checked|the low-order point check is dropped|the record length bound is dropped|the initial record version is 0x0303|the write counter never advances|a HelloRetryRequest is accepted as a ServerHello|a post-handshake message is read as body bytes"

# Does every call of tls_ca_load return at least one root, whatever is on the volume?
roots_built_in () { python3 -I - "$BAK" "$(dirname "$F")/ca_roots.kr" "$(dirname "$F")/chain.kr" <<'PYEOF'
import re, sys
conn, roots, chain = (open(p).read() for p in sys.argv[1:])
n = re.findall(r'^fn ca_roots_count\(\) -> uint64 \{ return (\d+) \}$', roots, re.M)
ders = re.findall(r'^    if i == (\d+) \{ return "\\x30\\x82', roots, re.M)
bare = lambda s: ''.join(re.sub(r'//[^\n]*', '', s).split())      # no comments, no white space
def body(src, head):
    m = re.findall(r'^fn ' + re.escape(head) + r' -> uint64 \{\n(.*?)^\}', src, re.M | re.S)
    return re.sub(r'//[^\n]*', '', m[0]) if len(m) == 1 else ''
load = bare('''
    uint64 nb = 0
    while nb < ca_roots_count() {
        if nb >= cap { break }
        store64(out_tbl + nb * 16, ca_root_der(nb))
        store64(out_tbl + nb * 16 + 8, ca_root_len(nb))
        nb = nb + 1
    }
    uint64 ino = fs_lookup(1, "ca")
    if ino == 0 { return nb }
    uint64 n = fs_read(ino, 0, tls_cabuf, 65536)
    if n == 0 { return nb }
    if n == FS_ERR { return nb }
    uint64 nf = ca_bundle_parse(tls_cabuf, n, out_tbl + nb * 16, cap - nb)
    return nb + nf''')
use = bare('''
    uint64 nroots = 0
    if have_pin == 0 {
        nroots = tls_ca_load(tls_catbl, 32)
        if nroots == 0 { return ar_set_err(E_TLS_NO_PIN) }
    }''')
parse = body(chain, 'ca_bundle_parse(uint64 buf, uint64 blen, uint64 tbl, uint64 cap)')
ok = (len(n) == 1 and int(n[0]) > 0 and ders == [str(i) for i in range(int(n[0]))]
      and bare(body(conn, 'tls_ca_load(uint64 out_tbl, uint64 cap)')) == load
      and bare(conn).count(use) == 1 and bare(conn).count('tls_ca_load(') == 2
      # the parser: 0, or the count once it has been held to the free space
      and set(re.findall(r'\breturn\b\s*([^\n}]*?)\s*[\n}]', parse)) == {'0', 'count'}
      and len(re.findall(r'\bcount\s*=(?!=)', parse)) == 1 and 'ifcount>cap{return0}' in bare(parse))
sys.exit(0 if ok else 1)
PYEOF
}
if roots_built_in; then EQUIV="$EQUIV|a missing trust store is not an error"
else echo "NOTE: the built-in roots are no longer certain, so 'a missing trust store' must be killed by a row"; fi

killed=0; survived=0; noop=0; equiv=0
mutate () {
    cp "$BAK" "$F"
    local name="$1" old="$2" new="$3" before after
    before=$(md5sum "$F" | cut -d' ' -f1)
    python3 - "$F" "$old" "$new" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PYEOF
    after=$(md5sum "$F" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then echo "  NO-OP:    $name"; noop=$((noop+1)); return; fi
    if run; then
        if printf '%s' "$name" | grep -qE "^($EQUIV)$"; then
            echo "  redundant (reasoned): $name"; equiv=$((equiv+1))
        else
            echo "  SURVIVED: $name"; survived=$((survived+1))
        fi
    else echo "  killed:   $name"; killed=$((killed+1)); fi
}

echo "=== the epochs and their counters ==="
mutate "the read sequence number survives a key change" 'fn tls_set_read_keys(uint64 secret32) -> uint64 {
    if tls_traffic_key(secret32, tls_k_read, 32) == 0 { return 0 }
    if tls_traffic_iv(secret32, tls_iv_read, 12) == 0 { return 0 }
    tls_rseq = 0' 'fn tls_set_read_keys(uint64 secret32) -> uint64 {
    if tls_traffic_key(secret32, tls_k_read, 32) == 0 { return 0 }
    if tls_traffic_iv(secret32, tls_iv_read, 12) == 0 { return 0 }'
mutate "the write sequence number survives a key change" 'fn tls_set_write_keys(uint64 secret32) -> uint64 {
    if tls_traffic_key(secret32, tls_k_write, 32) == 0 { return 0 }
    if tls_traffic_iv(secret32, tls_iv_write, 12) == 0 { return 0 }
    tls_wseq = 0' 'fn tls_set_write_keys(uint64 secret32) -> uint64 {
    if tls_traffic_key(secret32, tls_k_write, 32) == 0 { return 0 }
    if tls_traffic_iv(secret32, tls_iv_write, 12) == 0 { return 0 }'
mutate "the read counter never advances" '            tls_rseq = tls_rseq + 1
            uint64 ict = load64(pic)' '            uint64 ict = load64(pic)'
mutate "the write counter never advances" '    tls_wseq = tls_wseq + 1
    return n' '    return n'
mutate "the application read epoch is the server handshake secret" 'if tls_set_read_keys(tls_sap) == 0' 'if tls_set_read_keys(tls_shs) == 0'
mutate "the application write epoch is the client handshake secret" 'if tls_set_write_keys(tls_cap) == 0' 'if tls_set_write_keys(tls_chs) == 0'
mutate "our Finished is sealed under the application keys" 'if tls_set_write_keys(tls_chs) == 0 { tcp_close(100); return ar_set_err(E_TLS_BAD_RECORD) }
    u8[64] fin' 'if tls_set_write_keys(tls_cap) == 0 { tcp_close(100); return ar_set_err(E_TLS_BAD_RECORD) }
    u8[64] fin'
mutate "the read epoch uses the client's handshake secret" 'if tls_set_read_keys(tls_shs) == 0' 'if tls_set_read_keys(tls_chs) == 0'

echo "=== change_cipher_spec, and the record stream ==="
mutate "change_cipher_spec is treated as a handshake record" '        if ct == 20 { continue }

        if ct == TLS_CT_ALERT {' '        if ct == 99 { continue }

        if ct == TLS_CT_ALERT {'
mutate "the record body is not waited for" '    if tcp_wait(tls_rx_pos + total, timeout) < (tls_rx_pos + total) { return 0 }
    return total' '    return total'
mutate "the record length bound is dropped" 'if n > TLS_MAX_RECORD { return 0 }' 'if n > 0xFFFFFFFF { return 0 }'
mutate "the read cursor does not advance" '        tls_rx_pos = tls_rx_pos + total

        // change_cipher_spec' '        tls_rx_pos = tls_rx_pos + 0

        // change_cipher_spec'
mutate "the reassembly buffer is appended at a fixed offset" 'tls_hs_len = tls_hs_len + n' 'tls_hs_len = n'
mutate "a partial handshake message is treated as complete" '        if have >= 4 {
            uint64 need = 4 + tls_hs_body_len(tls_hsbuf + tls_hs_at)
            if have >= need { return need }
        }' '        if have >= 4 {
            uint64 need = 4 + tls_hs_body_len(tls_hsbuf + tls_hs_at)
            return need
        }'
mutate "consumed messages are not skipped" 'fn tls_hs_consume(uint64 n) { tls_hs_at = tls_hs_at + n }' 'fn tls_hs_consume(uint64 n) { tls_hs_at = tls_hs_at + 0 }'

echo "=== the transcript ==="
mutate "the ServerHello is left out of the transcript" '    tls_tr_update(tls_tr, sh, shn)
    tls_hs_consume(shn)' '    tls_hs_consume(shn)'
mutate "EncryptedExtensions is left out of the transcript" '    tls_tr_update(tls_tr, msg, n)
    tls_hs_consume(n)

    // --- Certificate' '    tls_hs_consume(n)

    // --- Certificate'
mutate "the certificate is left out of the transcript" '    tls_tr_update(tls_tr, msg, n)
    tls_hs_consume(n)

    // The signature covers' '    tls_hs_consume(n)

    // The signature covers'
mutate "the signature is checked against the transcript INCLUDING CertificateVerify" '    u8[32] th_cert
    uint64 pthc = th_cert
    tls_tr_hash(tls_tr, pthc)' '    u8[32] th_cert
    uint64 pthc = th_cert'
mutate "the server Finished is checked against the transcript before CertificateVerify" '    u8[32] th_cv
    uint64 pthcv = th_cv
    tls_tr_hash(tls_tr, pthcv)' '    u8[32] th_cv
    uint64 pthcv = th_cert'
mutate "our Finished covers the transcript without the server's" '    u8[32] th_sfin
    uint64 pthsf = th_sfin
    tls_tr_hash(tls_tr, pthsf)' '    u8[32] th_sfin
    uint64 pthsf = th_cv'
mutate "the ClientHello is left out of the transcript" '    tls_tr_init(tls_tr)
    tls_tr_update(tls_tr, tls_chbuf, chn)' '    tls_tr_init(tls_tr)'

echo "=== the flight, and what it accepts ==="
mutate "EncryptedExtensions may be any message" 'if tls_hs_type(msg) != TLS_HS_ENCRYPTED_EXTENSIONS {' 'if tls_hs_type(msg) != 0xFF {'
mutate "the Certificate message may be any message" 'if tls_hs_type(msg) != TLS_HS_CERTIFICATE {' 'if tls_hs_type(msg) != 0xFF {'
mutate "CertificateVerify may be any message" 'if tls_hs_type(msg) != TLS_HS_CERTIFICATE_VERIFY {' 'if tls_hs_type(msg) != 0xFF {'
mutate "the server's Finished is not verified" 'if tls_verify_finished(tls_shs, pthcv, msg, n) == 0 {' 'if tls_verify_finished(tls_shs, pthcv, msg, n) == 2 {'
# The three OID mutants below were STALE, matching nothing, from the commit that turned this
# dispatch into one that handles Ed25519, RSA and ECDSA. They were applying no change and the
# campaign was reporting them as no-ops nobody read. tools/check_mutants.py exists so that a
# stale anchor fails in a second rather than surviving until someone runs a half-hour campaign
# and reads the summary carefully.
mutate "the CertificateVerify signature is not verified" 'if cvok == 0 {' 'if cvok == 2 {'
mutate "a HelloRetryRequest is accepted as a ServerHello" 'if load64(pres + TLS_SH_HRR) == 1 {' 'if load64(pres + TLS_SH_HRR) == 2 {'
mutate "the ServerHello parse verdict is ignored" 'if tls_sh_parse(sh, shn, tls_sid, 32, tls_offered_suites(), 1, pres) == 0 {' 'if tls_sh_parse(sh, shn, tls_sid, 32, tls_offered_suites(), 1, pres) == 2 {'
mutate "the session id we send is not the one we check" 'if tls_sh_parse(sh, shn, tls_sid, 32, tls_offered_suites(), 1, pres) == 0 {' 'if tls_sh_parse(sh, shn, tls_my_pub, 32, tls_offered_suites(), 1, pres) == 0 {'
mutate "the low-order point check is dropped" 'if x25519_is_zero(pshared) == 1 { tcp_close(100); return ar_set_err(E_TLS_LOW_ORDER) }' 'if x25519_is_zero(pshared) == 2 { tcp_close(100); return ar_set_err(E_TLS_LOW_ORDER) }'
mutate "the shared secret uses our own public key" 'x25519_scalarmult(pshared, tls_my_priv, load64(pres + TLS_SH_SHARE))' 'x25519_scalarmult(pshared, tls_my_priv, tls_my_pub)'
mutate "the initial record version is 0x0303" 'if tls_send_plain(TLS_CT_HANDSHAKE, 0x01, tls_chbuf, chn) == 0 {' 'if tls_send_plain(TLS_CT_HANDSHAKE, 0x03, tls_chbuf, chn) == 0 {'

echo "=== the pin store ==="
mutate "the pin comparison is skipped" 'if tls_bytes_eq(psh2, ppin, 32) == 0 {' 'if tls_bytes_eq(psh2, ppin, 32) == 2 {'
mutate "the pin is compared over four bytes" 'if tls_bytes_eq(psh2, ppin, 32) == 0 {' 'if tls_bytes_eq(psh2, ppin, 4) == 0 {'
mutate "any host in the store matches" '        if hl == hostlen {
            if tls_bytes_eq(tls_pinbuf + start, host, hostlen) == 1 { matched = 1 }
        }' '        matched = 1'
mutate "the host name is matched on its length alone" '            if tls_bytes_eq(tls_pinbuf + start, host, hostlen) == 1 { matched = 1 }' '            matched = 1'
mutate "a pin shorter than 64 hex digits is accepted" 'if hexn != 64 { return 0 }' 'if hexn != 0xFF { return 0 }'
# The pin lookup no longer refuses on its own -- a missing pin means "try the chain" now --
# so this mutant became stale the moment stage 3 landed. Rewritten for the shape that exists.
mutate "an absent pin is treated as a pin that matched" \
    'uint64 have_pin = tls_pin_lookup(host, hostlen, ppin)' \
    'uint64 have_pin = 1'

echo "=== the CA path ==="
# EVERY MUTANT HERE MAKES MORE CONNECTIONS SUCCEED, which is the shape of a trust bug: the
# pinned rows above stay green under all of them, and only the live chain rows notice.
mutate "a missing trust store is not an error" \
    '        if nroots == 0 { return ar_set_err(E_TLS_NO_PIN) }' \
    '        if nroots == 0xFFFF { return ar_set_err(E_TLS_NO_PIN) }'
mutate "the chain verdict is ignored" \
    '        if bad != 0 {
            tcp_close(100)
            return ar_set_err(bad)
        }' \
    '        if bad == 0xFFFF {
            tcp_close(100)
            return ar_set_err(bad)
        }'
mutate "the chain is validated against no roots at all" \
    '        uint64 bad = chain_verify(chaintbl, nc, tls_catbl, nroots, host, hostlen,' \
    '        uint64 bad = chain_verify(chaintbl, nc, tls_catbl, 0, host, hostlen,'
mutate "the chain is validated for the wrong host" \
    'uint64 bad = chain_verify(chaintbl, nc, tls_catbl, nroots, host, hostlen,' \
    'uint64 bad = chain_verify(chaintbl, nc, tls_catbl, nroots, host, hostlen - 1,'
mutate "the store is read but its contents are not parsed" \
    '    uint64 nf = ca_bundle_parse(tls_cabuf, n, out_tbl + nb * 16, cap - nb)' \
    '    uint64 nf = 0'
# THE BUILT-IN ROOTS ARE THE OTHER HALF OF THE SAME CLAIM, and they arrived with
# the curated set (crypto/ca_roots.kr). A store that loads only what is on the
# filesystem is exactly the machine the compiled-in roots exist to prevent:
# whoever can write `ca` would again decide the whole trust set, including by
# deleting it.
mutate "the compiled-in roots are skipped, leaving only the filesystem's" \
    '    while nb < ca_roots_count() {' \
    '    while nb < 0 {'
mutate "the SPKI hash failure is ignored" 'if x509_spki_hash(load64(pleaf), clen, psh2) == 0 {' 'if x509_spki_hash(load64(pleaf), clen, psh2) == 2 {'
mutate "the key extraction failure is ignored" 'if x509_pubkey_bits(load64(pleaf), clen, pkeyp, pkeyl) == 0 {' 'if x509_pubkey_bits(load64(pleaf), clen, pkeyp, pkeyl) == 2 {'
mutate "the algorithm check accepts RSA's OID" 'uint64 ED_OID = "\x2b\x65\x70"' 'uint64 ED_OID = "\x2a\x86\x48"'
mutate "the algorithm OID is not compared at all" 'if tls_bytes_eq(load64(palg + TLV_VAL), ED_OID, 3) == 1 { alg_ed = 1 }' 'alg_ed = 1'
mutate "the OID length is not checked" 'if load64(palg + TLV_LEN) == 3 {
        if tls_bytes_eq(load64(palg + TLV_VAL), ED_OID, 3) == 1 { alg_ed = 1 }' 'if load64(palg + TLV_LEN) != 0xFFFF {
        if tls_bytes_eq(load64(palg + TLV_VAL), ED_OID, 3) == 1 { alg_ed = 1 }'
mutate "the key length is not checked" 'if load64(pkeyl) != 32 {' 'if load64(pkeyl) != 0xFF {'

echo "=== application data ==="
mutate "a post-handshake message is read as body bytes" '        if ict == TLS_CT_HANDSHAKE { continue }' '        if ict == 0xFF { continue }'
mutate "the request is sent in the clear" 'if tls_send_sealed(TLS_CT_APPDATA, buf + sent, take) == 0 {' 'if tls_send_plain(TLS_CT_APPDATA, 0x03, buf + sent, take) == 0 {'
mutate "the response is not accumulated" '        got = got + n' '        got = n'

echo "=== killed=$killed redundant=$equiv survived=$survived no-op=$noop ==="
[ "$survived" -eq 0 ] && [ "$noop" -eq 0 ]
