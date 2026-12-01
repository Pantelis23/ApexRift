#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""tls_live_server.py — an OpenSSL TLS 1.3 server for the guest to actually connect to.

The last thing published vectors cannot test. Everything the handshake COMPUTES is already
checked against RFC 8448 with no peer involved; what only a real connection exercises is
where one thing ends and the next begins -- a record split across TCP segments, several
handshake messages coalesced into one record, the epoch changing under the stream, and the
change_cipher_spec a middlebox-compatible server drops in the middle of it all.

The certificate is Ed25519, generated fresh on every run, and SHA-256 of its whole
SubjectPublicKeyInfo is printed so the caller can provision it as the guest's pin. The
WHOLE SPKI, not the raw key: that is one pin format for every algorithm, and it covers the
algorithm identifier, so the same key bytes under a different algorithm are a different pin. FRESH ON PURPOSE: a pin that ships with the
test would let a handshake pass while the pinning logic did nothing, since the guest would
be comparing a value it was built with against a certificate it was built with. Generating
it per run means the pin has to travel -- through the shell, into ArFS, back out at connect
time -- or the row fails.

  --start <dir>   generate a key and cert in <dir>, serve <dir> on --port, print the pin
  --port N        which port to listen on
  --body TEXT     the document to serve (default: a short fixed page)
  --big           serve ~40 KB instead, so the response spans several TLS records
  --slow          relay the connection in 48-byte writes with pauses, so records span TCP
                  segments and no read returns a whole one
  --rsa           serve an RSA certificate instead, which this client can now verify
  --ecdsa         serve an ECDSA P-256 certificate, which this client can now verify
  --chain-ca      serve a real leaf -> intermediate -> root hierarchy, and print the root's
                  PEM path so the caller can pack it into a trust store. The only mode that
                  exercises path validation: the intermediate is one the client has never
                  seen, and it has to build the path itself
  --chain-expired the same hierarchy with an expired leaf
  --chain-badname the same hierarchy with a leaf for another host
  --p384          serve an ECDSA P-384 certificate, which it cannot: the pin matches, the
                  algorithm OID says EC, and only the CURVE parameter can object
  --tls12         speak TLS 1.2 only, so the ServerHello carries no supported_versions
  --hrr           offer only groups the client did not, forcing a HelloRetryRequest
  --chain         send an extra ~20 KB certificate alongside the leaf, so the Certificate
                  MESSAGE is larger than one record and has to be reassembled

Prints, on stdout, lines the caller parses:

  pin <64 hex>     SHA-256 of the server's whole SubjectPublicKeyInfo
  fnv1a <16 hex>   FNV-1a of the document body, the same fold the guest prints
  ready            the listener is accepting

Then it serves ONE connection and exits, so a hung test cannot leave a listener behind.
"""
import hashlib
import os
import socket
import subprocess
import sys
import time

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography import x509
from cryptography.x509.oid import NameOID
import datetime

DEFAULT_BODY = "hello from openssl over tls 1.3\n"

# ~40 KB, which openssl splits across several TLS records. Not repetitive: a body that is
# one byte repeated would let a reader that dropped or duplicated a record boundary produce
# the right fingerprint anyway.
BIG_BODY = "".join("line %05d %s\n" % (i, "abcdefghijklmnopqrstuvwxyz"[i % 26] * 20)
                   for i in range(1100))


def fnv1a(b):
    """The same 64-bit fold kernel.kr prints, so the two numbers are comparable."""
    h = 14695981039346656037
    for c in b:
        h = ((h ^ c) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h


def relay(listen_port, target_port):
    """A deliberately bad network: forward bytes 48 at a time with a pause between writes.

    THE POINT IS FRAGMENTATION. Against loopback, every TLS record arrives whole and a client
    that assumes "one read, one record" works perfectly -- which is the worst way for that
    assumption to fail, because it will hold until the day it meets a real network. This
    guarantees the opposite: no read returns a complete record, and every record spans
    several segments.
    """
    import threading

    def pump(src, dst):
        try:
            while True:
                b = src.recv(4096)
                if not b:
                    break
                for i in range(0, len(b), 48):
                    dst.sendall(b[i:i + 48])
                    time.sleep(0.002)
        except OSError:
            pass
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass

    ls = socket.socket()
    ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    ls.bind(("0.0.0.0", listen_port))
    ls.listen(1)

    def serve():
        c, _ = ls.accept()
        u = socket.create_connection(("127.0.0.1", target_port))
        t1 = threading.Thread(target=pump, args=(c, u), daemon=True)
        t2 = threading.Thread(target=pump, args=(u, c), daemon=True)
        t1.start()
        t2.start()
        t1.join()
        t2.join()
        c.close()
        u.close()
        ls.close()

    threading.Thread(target=serve, daemon=True).start()


def make_chain(d):
    """A second certificate, deliberately enormous, written as a chain file.

    Its size is the point: at ~20 KB the Certificate MESSAGE no longer fits in one 16 KB
    record, so it arrives split and the client has to reassemble it before parsing. Every
    other case in this harness has messages that fit in the record that carried them, which
    left "a partial message is treated as complete" indistinguishable from working code.

    The bulk is one unrecognised extension full of bytes. A real chain reaches this size with
    three or four ordinary certificates; this is the same shape with less waiting.
    """
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.hazmat.primitives import hashes
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.filler")])
    now = datetime.datetime.now(datetime.timezone.utc)
    big = x509.UnrecognizedExtension(x509.ObjectIdentifier("1.3.6.1.4.1.99999.1"),
                                     bytes(20000))
    cert = (x509.CertificateBuilder()
            .subject_name(name).issuer_name(name)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=1))
            .add_extension(big, critical=False)
            .sign(key, hashes.SHA256()))
    cp = os.path.join(d, "chain.pem")
    with open(cp, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    return cp


def spki_sha256(key):
    """SHA-256 of the whole SubjectPublicKeyInfo, which is what a pin is."""
    return hashlib.sha256(key.public_key().public_bytes(
        serialization.Encoding.DER,
        serialization.PublicFormat.SubjectPublicKeyInfo)).digest()


def make_ecdsa_cert(d, curve=None):
    """An ECDSA certificate. P-256 by default, which this client verifies.

    P-384 is the interesting case for E226 now that P-256 works. Its pin MATCHES -- the pin
    is a hash of the whole SubjectPublicKeyInfo and this is a perfectly good one -- and its
    algorithm OID is id-ecPublicKey, exactly as P-256's is. The ONLY thing that can refuse it
    is the curve parameter, so this is the one server that proves the curve is checked rather
    than assumed from the algorithm.
    """
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives import hashes
    key = ec.generate_private_key(curve or ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.test")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder()
            .subject_name(name).issuer_name(name)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=1))
            .sign(key, hashes.SHA256()))
    kp = os.path.join(d, "key.pem")
    cp = os.path.join(d, "cert.pem")
    with open(kp, "wb") as f:
        f.write(key.private_bytes(serialization.Encoding.PEM,
                                  serialization.PrivateFormat.PKCS8,
                                  serialization.NoEncryption()))
    with open(cp, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    return kp, cp, spki_sha256(key)



def make_chain_certs(d, expired=False, badname=False):
    """A real three-certificate hierarchy: root -> intermediate -> leaf.

    This is what stage 3 exists for, and what no self-signed server can exercise: the leaf
    is signed by an intermediate the client has never seen, the intermediate by a root the
    client holds, and the client has to build that path itself.

    The ROOT is written out in PEM so the caller can pack it into a trust store. Nothing
    else about the hierarchy is published -- the client gets the leaf and the intermediate
    over the wire, exactly as a real server sends them.
    """
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives import hashes
    now = datetime.datetime.now(datetime.timezone.utc)

    root_key = ec.generate_private_key(ec.SECP256R1())
    rn = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "ApexRift Test Root")])
    root = (x509.CertificateBuilder().subject_name(rn).issuer_name(rn)
            .public_key(root_key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=3650))
            .add_extension(x509.BasicConstraints(ca=True, path_length=1), critical=True)
            .add_extension(x509.KeyUsage(
                digital_signature=False, content_commitment=False, key_encipherment=False,
                data_encipherment=False, key_agreement=False, key_cert_sign=True,
                crl_sign=True, encipher_only=False, decipher_only=False), critical=True)
            .sign(root_key, hashes.SHA256()))

    int_key = ec.generate_private_key(ec.SECP256R1())
    inm = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "ApexRift Test Intermediate")])
    inter = (x509.CertificateBuilder().subject_name(inm).issuer_name(rn)
             .public_key(int_key.public_key()).serial_number(x509.random_serial_number())
             .not_valid_before(now - datetime.timedelta(days=1))
             .not_valid_after(now + datetime.timedelta(days=1825))
             .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
             .add_extension(x509.KeyUsage(
                 digital_signature=False, content_commitment=False, key_encipherment=False,
                 data_encipherment=False, key_agreement=False, key_cert_sign=True,
                 crl_sign=True, encipher_only=False, decipher_only=False), critical=True)
             .sign(root_key, hashes.SHA256()))

    leaf_key = ec.generate_private_key(ec.SECP256R1())
    host = "other.test" if badname else "kernrift.test"
    ln = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, host)])
    nb = now - datetime.timedelta(days=1)
    na = now + datetime.timedelta(days=365)
    if expired:
        nb = now - datetime.timedelta(days=800)
        na = now - datetime.timedelta(days=400)
    leaf = (x509.CertificateBuilder().subject_name(ln).issuer_name(inm)
            .public_key(leaf_key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(nb).not_valid_after(na)
            .add_extension(x509.SubjectAlternativeName([x509.DNSName(host)]), critical=False)
            .sign(int_key, hashes.SHA256()))

    kp = os.path.join(d, "key.pem")
    cp = os.path.join(d, "cert.pem")
    rp = os.path.join(d, "root.pem")
    with open(kp, "wb") as f:
        f.write(leaf_key.private_bytes(serialization.Encoding.PEM,
                                       serialization.PrivateFormat.PKCS8,
                                       serialization.NoEncryption()))
    # THE INTERMEDIATE GOES IN ITS OWN FILE, and s_server is told about it with
    # -cert_chain. `-cert` sends the FIRST certificate in the file and silently ignores the
    # rest: with both in cert.pem the server offered the leaf alone, the client could not
    # find an issuer, and E227 was the correct answer to a question nobody meant to ask.
    with open(cp, "wb") as f:
        f.write(leaf.public_bytes(serialization.Encoding.PEM))
    with open(os.path.join(d, "chain.pem"), "wb") as f:
        f.write(inter.public_bytes(serialization.Encoding.PEM))
    with open(rp, "wb") as f:
        f.write(root.public_bytes(serialization.Encoding.PEM))
    print("root %s" % rp, flush=True)
    return kp, cp, spki_sha256(leaf_key)


def make_rsa_cert(d):
    """An RSA certificate: a server with no Ed25519 key anywhere in it to find."""
    from cryptography.hazmat.primitives.asymmetric import rsa
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.test")])
    now = datetime.datetime.now(datetime.timezone.utc)
    from cryptography.hazmat.primitives import hashes
    cert = (x509.CertificateBuilder()
            .subject_name(name).issuer_name(name)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=1))
            .sign(key, hashes.SHA256()))
    kp = os.path.join(d, "key.pem")
    cp = os.path.join(d, "cert.pem")
    with open(kp, "wb") as f:
        f.write(key.private_bytes(serialization.Encoding.PEM,
                                  serialization.PrivateFormat.PKCS8,
                                  serialization.NoEncryption()))
    with open(cp, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    # The pin printed is the REAL SPKI hash of this RSA key, so the guest matches the pin
    # and then refuses on the algorithm instead -- which is the interesting failure. A
    # placeholder would have been refused one step earlier, by the pin, and proved nothing
    # about what happens when a pin is correct and the key is unusable.
    return kp, cp, spki_sha256(key)


def make_ed25519_cert(d):
    key = Ed25519PrivateKey.generate()
    pub = spki_sha256(key)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.test")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder()
            .subject_name(name).issuer_name(name)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=1))
            .sign(key, None))
    kp = os.path.join(d, "key.pem")
    cp = os.path.join(d, "cert.pem")
    with open(kp, "wb") as f:
        f.write(key.private_bytes(serialization.Encoding.PEM,
                                  serialization.PrivateFormat.PKCS8,
                                  serialization.NoEncryption()))
    with open(cp, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    return kp, cp, pub


def main():
    # ABSOLUTE, always. openssl is started with cwd=d and is given the certificate paths as
    # arguments, so a relative --start makes it look for d/d/cert.pem -- it exits instantly
    # and the only symptom is "s_server never started listening", which reads like a port
    # problem and is not one.
    d = os.path.abspath(sys.argv[sys.argv.index("--start") + 1])
    port = int(sys.argv[sys.argv.index("--port") + 1])
    body = DEFAULT_BODY
    if "--body" in sys.argv:
        body = sys.argv[sys.argv.index("--body") + 1]
    os.makedirs(d, exist_ok=True)
    if "--rsa" in sys.argv:
        kp, cp, pub = make_rsa_cert(d)
    elif "--chain-ca" in sys.argv:
        kp, cp, pub = make_chain_certs(d)
    elif "--chain-expired" in sys.argv:
        kp, cp, pub = make_chain_certs(d, expired=True)
    elif "--chain-badname" in sys.argv:
        kp, cp, pub = make_chain_certs(d, badname=True)
    elif "--p384" in sys.argv:
        from cryptography.hazmat.primitives.asymmetric import ec
        kp, cp, pub = make_ecdsa_cert(d, ec.SECP384R1())
    elif "--ecdsa" in sys.argv:
        kp, cp, pub = make_ecdsa_cert(d)
    else:
        kp, cp, pub = make_ed25519_cert(d)
    if "--big" in sys.argv:
        body = BIG_BODY
    if "--chain" in sys.argv:
        make_chain(d)

    # -WWW serves files from the current directory with HTTP framing, which is what makes
    # this a test of the whole path rather than of the handshake alone: the guest's HTTP
    # parser runs on bytes that were encrypted, fragmented and reassembled.
    doc = os.path.join(d, "index.html")
    with open(doc, "w") as f:
        f.write(body)

    print("pin " + pub.hex())
    # The fold is over the BODY only, matching what `gets` prints -- s_server's own headers
    # are not part of it.
    print("fnv1a %016x" % fnv1a(body.encode()))
    sys.stdout.flush()

    # With --slow the listener the guest reaches is a fragmenting relay, and openssl sits
    # behind it on a private port.
    srv_port = port
    if "--slow" in sys.argv:
        srv_port = port + 1000

    def start():
        argv = ["openssl", "s_server", "-accept", str(srv_port),
                "-cert", cp, "-key", kp, "-WWW", "-naccept", "1"]
        chain_pem = os.path.join(d, "chain.pem")
        if os.path.exists(chain_pem):
            argv += ["-cert_chain", chain_pem]
        if "--tls12" in sys.argv:
            # No supported_versions in the ServerHello at all: what a client that offered
            # 1.3 must refuse rather than quietly accept.
            argv += ["-tls1_2"]
        else:
            argv += ["-tls1_3",
                     # ChaCha20-Poly1305 only: the one suite this client offers, so a server
                     # that would have fallen back to AES cannot mask a bug in the list.
                     "-ciphersuites", "TLS_CHACHA20_POLY1305_SHA256"]
        if "--chain" in sys.argv:
            argv += ["-cert_chain", os.path.join(d, "chain.pem")]
        if "--hrr" in sys.argv:
            # The client sends an x25519 key share; a server that will only use P-384 must
            # ask it to try again, which is a HelloRetryRequest.
            argv += ["-groups", "P-384"]
        return subprocess.Popen(argv, cwd=d,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    srv = start()

    # Poll for the listener rather than sleeping: a fixed sleep is how a test starts
    # measuring the sleep instead of the work.
    for _ in range(200):
        try:
            s = socket.create_connection(("127.0.0.1", srv_port), timeout=0.2)
            s.close()
            break
        except OSError:
            time.sleep(0.05)
    else:
        srv.kill()
        sys.exit("s_server never started listening")

    # That probe consumed the -naccept 1 slot, so restart with a listener that will still
    # be there when the guest arrives. (Probing first and restarting is deliberate: it
    # proves openssl can bind at all before the guest is told to go.)
    srv.kill()
    srv.wait()
    srv = start()

    # Take the child with us. The cases where the guest refuses BEFORE connecting -- no pin,
    # wrong host name -- leave s_server waiting for a connection that never comes, and a
    # pkill on this wrapper would orphan it holding a port. Two of those were still listening
    # from an earlier run when this was written.
    import signal

    def bye(_sig, _frm):
        srv.kill()
        sys.exit(0)

    signal.signal(signal.SIGTERM, bye)
    signal.signal(signal.SIGINT, bye)
    time.sleep(0.3)
    if "--slow" in sys.argv:
        relay(port, srv_port)
    print("ready")
    sys.stdout.flush()

    # Outlive the guest's attempt, then go away whatever happened.
    try:
        srv.wait(timeout=90)
    except subprocess.TimeoutExpired:
        srv.kill()
        srv.wait()


main()
