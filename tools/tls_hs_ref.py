#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""tls_hs_ref.py — an independent model of RFC 8446 s4.1.2/4.1.3, and the reference
values the guest's handshake encoder and parser are judged against.

TWO KINDS OF WITNESS, because they cover different halves:

  * THE PARSER is judged against RFC 8448's published bytes, extracted by machine in
    tools/tls_hs_vectors.py. Those are quotes of a real handshake produced by an
    implementation that is not this one, so nothing about them owes anything to what
    ApexRift believes -- including the HelloRetryRequest of s5, which is the only
    honest way to test that a HRR is not mistaken for a ServerHello.

  * THE ENCODER cannot be judged that way: our ClientHello is not RFC 8448's, and a
    reference encoder written by the same hand as the real one proves only that the
    hand was consistent. So the byte comparison here is for DETERMINISM, and validity
    is established by tools/tls_hs_interop.py, which hands the bytes to OpenSSL and
    checks that OpenSSL parses them into a real ServerHello instead of an alert.

Fixed inputs so the ClientHello is a vector rather than a sample. The private key is
RFC 7748 s6.1's Alice, whose public key the RFC publishes, so even the key_share
contents are anchored outside this tree.

  --ch          print the reference ClientHello hex
  --parse       print what a correct parser extracts from each RFC 8448 vector
  --emit        write tests/tlshstest.kr to stdout
  --ref         write `tlshs <name>: <value>` reference lines to stdout
"""
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import tls_hs_vectors as V  # noqa: E402

# --- the fixed inputs -----------------------------------------------------------

# Deliberately not a run of zeros or a counter from 0: a value whose every byte is
# distinct catches a field written at the wrong offset, which zeros hide completely.
CH_RANDOM = bytes(range(0xA0, 0xC0))

# 32 bytes, i.e. "middlebox compatibility mode" (RFC 8446 s4.1.2 / appendix D.4). A
# client that sends an empty session id is legal but is refused by a startling amount
# of middleware, so this tree sends one -- and the server must echo it back exactly,
# which is the check that makes the field worth anything.
CH_SESSION_ID = bytes(range(0x20, 0x40))

# RFC 7748 s6.1: Alice's private key, and the public key the RFC publishes for it.
X25519_PRIV = bytes.fromhex(
    "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
X25519_PUB = bytes.fromhex(
    "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")

# RFC 6761 s6.2 reserves `.test` and guarantees it resolves nowhere. Test vectors should
# not carry a name that belongs to somebody -- including this tree's own owner.
SNI = b"kernrift.test"

# --- constants -------------------------------------------------------------------

HS_CLIENT_HELLO = 1
HS_SERVER_HELLO = 2

TLS_AES_128_GCM_SHA256       = 0x1301
TLS_CHACHA20_POLY1305_SHA256 = 0x1303

GROUP_X25519 = 0x001D

EXT_SERVER_NAME          = 0
EXT_SUPPORTED_GROUPS     = 10
EXT_SIGNATURE_ALGORITHMS = 13
EXT_SUPPORTED_VERSIONS   = 43
EXT_KEY_SHARE            = 51

SIG_ED25519                    = 0x0807
SIG_RSA_PSS_RSAE_SHA256        = 0x0804
SIG_ECDSA_SECP256R1_SHA256     = 0x0403

# RFC 8446 s4.1.3: a server that sends a HelloRetryRequest puts this exact value in
# ServerHello.random. It is SHA-256 of "HelloRetryRequest", and it is the ONLY thing
# distinguishing a HRR from a ServerHello -- they share a message type.
HRR_SENTINEL = bytes.fromhex(
    "cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")

# RFC 8446 s4.1.3: a TLS 1.3 server that negotiates 1.2 or below sets the last eight
# bytes of random to one of these. A client offering 1.3 that sees one is looking at a
# downgrade attack and must abort.
DOWNGRADE_12 = b"DOWNGRD\x01"
DOWNGRADE_11 = b"DOWNGRD\x00"

# The alert this tree raises for each refusal, RFC 8446 s6.2. Returning the alert
# rather than a bare zero is what makes a rejection row able to prove it rejected for
# the RIGHT reason -- the failure this tree has now hit three times.
ALERT_HANDSHAKE_FAILURE  = 40
ALERT_ILLEGAL_PARAMETER  = 47
ALERT_DECODE_ERROR       = 50
ALERT_PROTOCOL_VERSION   = 70


def u16(n):
    return bytes([(n >> 8) & 0xFF, n & 0xFF])


def vec8(b):
    assert len(b) < 256
    return bytes([len(b)]) + b


def vec16(b):
    assert len(b) < 65536
    return u16(len(b)) + b


def ext(kind, body):
    return u16(kind) + vec16(body)


# --- the encoder ----------------------------------------------------------------

def client_hello(random32=CH_RANDOM, sid=CH_SESSION_ID, pub=X25519_PUB, sni=SNI):
    """The ClientHello this tree sends, as a handshake message (with its 4-byte header).

    Extension order is the order the KernRift encoder writes them. RFC 8446 places no
    meaning on the order, but a test that compares bytes does, so both sides fix it.
    """
    exts = b""
    if sni:
        # server_name is a list of named entries, each with a type byte -- two nested
        # lengths around a single name, which is the shape everyone gets wrong once.
        exts += ext(EXT_SERVER_NAME, vec16(b"\x00" + vec16(sni)))
    exts += ext(EXT_SUPPORTED_GROUPS, vec16(u16(GROUP_X25519)))
    exts += ext(EXT_SIGNATURE_ALGORITHMS, vec16(
        u16(SIG_ED25519) + u16(SIG_ECDSA_SECP256R1_SHA256)
        + u16(SIG_RSA_PSS_RSAE_SHA256)))
    exts += ext(EXT_SUPPORTED_VERSIONS, vec8(u16(0x0304)))
    exts += ext(EXT_KEY_SHARE, vec16(u16(GROUP_X25519) + vec16(pub)))

    body = (u16(0x0303)                      # legacy_version, frozen at TLS 1.2
            + random32
            + vec8(sid)
            + vec16(u16(TLS_CHACHA20_POLY1305_SHA256))
            + vec8(b"\x00")                  # legacy_compression_methods: null only
            + vec16(exts))
    return bytes([HS_CLIENT_HELLO]) + len(body).to_bytes(3, "big") + body


MAX_SNI = 65535


def len_no_sni():
    """The length of the same hello without SNI: shorter by exactly that extension."""
    return len(client_hello(sni=b""))


# --- the parser -----------------------------------------------------------------

class Reject(Exception):
    def __init__(self, alert, why):
        super().__init__("%s (alert %d)" % (why, alert))
        self.alert = alert
        self.why = why


def walk_exts(buf):
    """Every extension in an extension block, as (kind, body). Bounds are the point."""
    out = []
    i = 0
    while i < len(buf):
        if i + 4 > len(buf):
            raise Reject(ALERT_DECODE_ERROR, "extension header runs past the end")
        kind = (buf[i] << 8) | buf[i + 1]
        n = (buf[i + 2] << 8) | buf[i + 3]
        if i + 4 + n > len(buf):
            raise Reject(ALERT_DECODE_ERROR, "extension body runs past the end")
        out.append((kind, buf[i + 4:i + 4 + n]))
        i += 4 + n
    return out


def server_hello(msg, want_sid=b"", offered=(TLS_CHACHA20_POLY1305_SHA256,)):
    """Parse a ServerHello, or raise Reject with the alert RFC 8446 requires.

    Returns a dict of the fields that matter: the cipher suite, the peer's key share,
    and whether this is really a HelloRetryRequest wearing a ServerHello's message type.
    """
    if len(msg) < 4:
        raise Reject(ALERT_DECODE_ERROR, "shorter than a handshake header")
    if msg[0] != HS_SERVER_HELLO:
        raise Reject(ALERT_ILLEGAL_PARAMETER, "not a ServerHello")
    body_len = (msg[1] << 16) | (msg[2] << 8) | msg[3]
    if body_len + 4 != len(msg):
        raise Reject(ALERT_DECODE_ERROR, "declared length disagrees with the message")
    b = msg[4:]

    if len(b) < 2 + 32 + 1:
        raise Reject(ALERT_DECODE_ERROR, "too short for version, random and session id")
    # legacy_version is frozen at 0x0303 in TLS 1.3; the real version travels in an
    # extension. A server that puts 0x0304 here is not following RFC 8446.
    if (b[0] << 8) | b[1] != 0x0303:
        raise Reject(ALERT_ILLEGAL_PARAMETER, "legacy_record_version is not 0x0303")
    random = b[2:34]
    i = 34
    sidlen = b[i]
    i += 1
    if sidlen > 32 or i + sidlen > len(b):
        raise Reject(ALERT_DECODE_ERROR, "session id length is out of range")
    sid = b[i:i + sidlen]
    i += sidlen
    # RFC 8446 s4.1.3: the echo must be what the client sent, or abort. Middleboxes
    # that rewrite it are the reason this field still exists.
    if sid != want_sid:
        raise Reject(ALERT_ILLEGAL_PARAMETER, "session id echo does not match")

    if i + 3 > len(b):
        raise Reject(ALERT_DECODE_ERROR, "no room for cipher suite and compression")
    suite = (b[i] << 8) | b[i + 1]
    i += 2
    if suite not in offered:
        raise Reject(ALERT_ILLEGAL_PARAMETER, "cipher suite was not offered")
    if b[i] != 0:
        raise Reject(ALERT_ILLEGAL_PARAMETER, "compression method is not null")
    i += 1

    if i + 2 > len(b):
        raise Reject(ALERT_DECODE_ERROR, "no extension block")
    elen = (b[i] << 8) | b[i + 1]
    i += 2
    if i + elen != len(b):
        raise Reject(ALERT_DECODE_ERROR, "extension block length disagrees")
    exts = dict(walk_exts(b[i:i + elen]))

    # The downgrade sentinels are checked BEFORE the version extension, because their
    # whole purpose is to be visible to a client whose peer is pretending 1.3 was never
    # offered -- by which point there is no supported_versions to read.
    if random[24:] in (DOWNGRADE_12, DOWNGRADE_11):
        raise Reject(ALERT_ILLEGAL_PARAMETER, "server signalled a version downgrade")

    if EXT_SUPPORTED_VERSIONS not in exts:
        raise Reject(ALERT_PROTOCOL_VERSION, "no supported_versions: not TLS 1.3")
    sv = exts[EXT_SUPPORTED_VERSIONS]
    if len(sv) != 2:
        raise Reject(ALERT_DECODE_ERROR, "supported_versions is not one version")
    if (sv[0] << 8) | sv[1] != 0x0304:
        raise Reject(ALERT_PROTOCOL_VERSION, "negotiated version is not TLS 1.3")

    is_hrr = 1 if random == HRR_SENTINEL else 0

    group = 0
    share = b""
    if EXT_KEY_SHARE in exts:
        ks = exts[EXT_KEY_SHARE]
        if is_hrr:
            # In a HRR the key_share extension is a bare group -- the server is naming
            # the group it wants, not sending a share. Reading it as a share is how a
            # HRR turns into a garbage shared secret.
            if len(ks) != 2:
                raise Reject(ALERT_DECODE_ERROR, "HRR key_share is not a bare group")
            group = (ks[0] << 8) | ks[1]
        else:
            if len(ks) < 4:
                raise Reject(ALERT_DECODE_ERROR, "key_share is too short")
            group = (ks[0] << 8) | ks[1]
            n = (ks[2] << 8) | ks[3]
            if 4 + n != len(ks):
                raise Reject(ALERT_DECODE_ERROR, "key_share length disagrees")
            share = ks[4:]
            if group != GROUP_X25519:
                raise Reject(ALERT_ILLEGAL_PARAMETER, "key_share group was not offered")
            if len(share) != 32:
                raise Reject(ALERT_ILLEGAL_PARAMETER, "x25519 share is not 32 bytes")
    elif not is_hrr:
        raise Reject(ALERT_HANDSHAKE_FAILURE, "no key_share: nothing to agree on")

    return {"suite": suite, "group": group, "share": share, "hrr": is_hrr,
            "random": random, "sid": sid}


# --- what the guest is asked to reproduce ---------------------------------------

def parse_rows():
    """(name, vector, want_sid) for every RFC 8448 hello this tree parses."""
    return [
        ("sh", V.SH_SIMPLE, b""),
        ("hrr", V.SH_HRR, b""),
        ("sh2", V.SH_AFTER_HRR, b""),
    ]


def main():
    if "--ch" in sys.argv:
        print(client_hello().hex())
        return

    if "--parse" in sys.argv:
        for name, vec, sid in parse_rows():
            r = server_hello(vec, want_sid=sid,
                             offered=(TLS_AES_128_GCM_SHA256,
                                      TLS_CHACHA20_POLY1305_SHA256))
            print(name, "suite=%04x" % r["suite"], "group=%04x" % r["group"],
                  "hrr=%d" % r["hrr"], "share=" + r["share"].hex())
        return

    sys.exit(__doc__.strip().splitlines()[-1])


if __name__ == "__main__":
    main()
