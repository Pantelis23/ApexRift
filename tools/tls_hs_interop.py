#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""tls_hs_interop.py — hand a ClientHello to OpenSSL and see whether it is real TLS.

THIS IS THE HALF THE RFC CANNOT TEST. RFC 8448 anchors the parser, because its bytes
come from an implementation that is not this one. Nothing anchors the ENCODER the same
way: our ClientHello is not RFC 8448's, and a Python model written by the same hand as
the KernRift version agrees with it for reasons that have nothing to do with TLS.

So the encoder is judged by a stranger. `openssl s_server` parses the bytes and either
answers with a ServerHello -- meaning every length, every nesting, and every extension
was acceptable to an implementation with no interest in being kind -- or answers with
an alert, which names what it disliked. A byte comparison cannot fail that way.

  --self-check     use the Python reference encoder's ClientHello
  --hex <hex>      use the ClientHello the guest printed
  --print-sh       print the ServerHello OpenSSL replied with, as hex

Exit status is 0 only if OpenSSL replied with a ServerHello.
"""
import os
import re
import socket
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import tls_hs_ref as R  # noqa: E402


def make_cert(d):
    """A throwaway self-signed certificate, so s_server will start at all.

    Named kernrift.test, not kernrift.org. `.test` is reserved by RFC 6761 s6.2 and can
    never be registered by anyone, so a certificate carrying it cannot be mistaken for one
    that names a real party -- and this tree's owner owns kernrift.org, which is precisely
    the name a throwaway key should not be claiming.
    """
    key, crt = os.path.join(d, "k.pem"), os.path.join(d, "c.pem")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                    "-keyout", key, "-out", crt, "-days", "1",
                    "-subj", "/CN=kernrift.test"],
                   check=True, capture_output=True)
    return key, crt


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def records(buf):
    """Split a byte stream into TLS records: (type, version, body)."""
    out, i = [], 0
    while i + 5 <= len(buf):
        t = buf[i]
        ver = (buf[i + 1] << 8) | buf[i + 2]
        n = (buf[i + 3] << 8) | buf[i + 4]
        if i + 5 + n > len(buf):
            break
        out.append((t, ver, buf[i + 5:i + 5 + n]))
        i += 5 + n
    return out


def ask_openssl(ch):
    """Send one ClientHello to s_server. Returns (ok, detail, server_hello_bytes)."""
    with tempfile.TemporaryDirectory() as d:
        key, crt = make_cert(d)
        port = free_port()
        srv = subprocess.Popen(
            ["openssl", "s_server", "-tls1_3", "-accept", str(port),
             "-cert", crt, "-key", key, "-naccept", "1", "-quiet"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        try:
            # s_server needs a moment to bind. Poll rather than sleep blindly: a fixed
            # sleep is how a test starts measuring the sleep instead of the work.
            sock = None
            for _ in range(100):
                try:
                    sock = socket.create_connection(("127.0.0.1", port), timeout=5)
                    break
                except OSError:
                    time.sleep(0.05)
            if sock is None:
                return False, "s_server never accepted a connection", b""

            # The outer record for an initial ClientHello uses legacy version 0x0301.
            rec = bytes([22, 0x03, 0x01, (len(ch) >> 8) & 0xFF, len(ch) & 0xFF]) + ch
            sock.sendall(rec)
            sock.settimeout(5)
            buf = b""
            try:
                while len(buf) < 4096:
                    chunk = sock.recv(4096)
                    if not chunk:
                        break
                    buf += chunk
                    if any(t == 22 for t, _, _ in records(buf)):
                        break
            except socket.timeout:
                pass
            sock.close()

            if not buf:
                return False, "OpenSSL closed without a reply", b""
            for t, _, body in records(buf):
                if t == 21 and len(body) >= 2:
                    return False, "alert level=%d description=%d" % (body[0], body[1]), b""
                if t == 22 and body and body[0] == 2:
                    n = (body[1] << 16) | (body[2] << 8) | body[3]
                    return True, "ServerHello, %d octets" % (n + 4), body[:n + 4]
            return False, "no ServerHello in the reply: %s" % buf[:32].hex(), b""
        finally:
            srv.kill()
            srv.wait()


def main():
    if "--hex" in sys.argv:
        h = sys.argv[sys.argv.index("--hex") + 1]
        if not re.fullmatch(r"[0-9a-fA-F]+", h) or len(h) % 2:
            sys.exit("not a hex string")
        ch = bytes.fromhex(h)
    else:
        ch = R.client_hello()

    ok, detail, sh = ask_openssl(ch)
    print("openssl: " + detail)
    if not ok:
        sys.exit(1)

    # ACCEPTANCE IS NOT ENOUGH. A ServerHello back proves OpenSSL could parse the
    # bytes; it does not prove it read the fields we meant. So check what it chose:
    # the session id it echoes must be the one WE sent (so it found our session id,
    # not a run of bytes that happened to parse), and the suite must be the only one
    # we offered (so it read our cipher_suites list rather than falling back to a
    # default). Both are properties of OUR hello, reported by a stranger.
    sent_sid = ch[4 + 2 + 32 + 1: 4 + 2 + 32 + 1 + ch[4 + 2 + 32]]
    try:
        r = R.server_hello(sh, want_sid=sent_sid,
                           offered=(R.TLS_CHACHA20_POLY1305_SHA256,))
    except R.Reject as e:
        print("openssl replied with something we refuse: %s" % e)
        sys.exit(1)
    if len(r["share"]) != 32 or r["group"] != R.GROUP_X25519:
        print("openssl did not send an x25519 share")
        sys.exit(1)
    print("openssl chose: suite=%04x group=%04x, and echoed our %d-byte session id"
          % (r["suite"], r["group"], len(sent_sid)))
    if "--print-sh" in sys.argv:
        print("serverhello: " + sh.hex())
    sys.exit(0)


if __name__ == "__main__":
    main()
