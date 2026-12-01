#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""gen_dertest.py — generate tests/dertest.kr and the reference values for crypto/der.kr.

The certificates are REAL: python-cryptography builds them, with Ed25519, RSA-2048 and
ECDSA P-256 keys, and the expected SubjectPublicKeyInfo hash is taken from
`public_key().public_bytes(DER, SubjectPublicKeyInfo)` -- a value produced by a different
implementation from a different direction, not by re-reading what we wrote.

The malformed ones are built by hand, because no library will produce them. Each is a
correct certificate with exactly one rule broken, so a refusal cannot be blamed on anything
else: an indefinite length, a non-minimal length, a byte of rubbish after the outer
SEQUENCE, a BIT STRING claiming unused bits in a key, a validity window that ends before it
starts, and four ways for a time to be wrong.

Two structural cases no library will make either:

  * A V1 CERTIFICATE, with no [0] version field. Every field after it sits one position
    earlier, so a parser that counts positions instead of checking the tag reads the serial
    number as the version and something else entirely as the key -- on a minority of
    certificates, which is the worst possible distribution for a bug.
  * A UTCTIME IN 1998. RFC 5280's two-digit year is a sliding window: 50-99 means 19xx.
    Reading it as 20xx makes a certificate that expired in 1998 look valid until 2098.

  --emit   write the KernRift test to stdout
  --ref    write `der <name>: <value>` reference lines to stdout
"""
import datetime
import hashlib
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, rsa
from cryptography.x509.oid import NameOID

UTC = datetime.timezone.utc


# --- a tiny DER writer, for the shapes no library will produce --------------------

def tlv(tag, body):
    n = len(body)
    if n < 0x80:
        return bytes([tag, n]) + body
    if n < 0x100:
        return bytes([tag, 0x81, n]) + body
    if n < 0x10000:
        return bytes([tag, 0x82, n >> 8, n & 0xFF]) + body
    return bytes([tag, 0x83, n >> 16, (n >> 8) & 0xFF, n & 0xFF]) + body


def tlv_raw(tag, lenbytes, body):
    """A TLV whose length field is written exactly as given.

    For the encodings tlv() will not produce, because they are the ones DER forbids: a short
    value written in long form, a long form with a leading zero, a four-byte length.
    """
    return bytes([tag]) + lenbytes + body


def seq(*parts):
    return tlv(0x30, b"".join(parts))


def oid(*arcs):
    first = arcs[0] * 40 + arcs[1]
    out = bytes([first])
    for a in arcs[2:]:
        if a == 0:
            out += b"\x00"
            continue
        chunks = []
        while a:
            chunks.append(a & 0x7F)
            a >>= 7
        chunks.reverse()
        out += bytes([c | 0x80 for c in chunks[:-1]] + [chunks[-1]])
    return tlv(0x06, out)


ED_OID = oid(1, 3, 101, 112)


def utctime(s):
    return tlv(0x17, s.encode())


def gentime(s):
    return tlv(0x18, s.encode())


def name(cn):
    return seq(tlv(0x31, seq(oid(2, 5, 4, 3) + tlv(0x0C, cn.encode()))))


def spki_ed(pub):
    return seq(seq(ED_OID), tlv(0x03, b"\x00" + pub))


def handmade(version_tag=True, nb=None, na=None, pub=None, spki=None):
    """A structurally valid certificate, assembled by hand.

    Not signed and not verifiable -- this file's job is to READ, and a real signature would
    only make the vectors harder to vary.
    """
    if pub is None:
        pub = bytes(range(0x20, 0x40))
    if spki is None:
        spki = spki_ed(pub)
    fields = []
    if version_tag:
        fields.append(tlv(0xA0, tlv(0x02, b"\x02")))          # [0] v3
    fields.append(tlv(0x02, b"\x4b\x52"))                     # serialNumber
    fields.append(seq(ED_OID))                                # signature
    fields.append(name("issuer.test"))
    fields.append(seq(nb if nb else utctime("260101000000Z"),
                      na if na else utctime("300101000000Z")))
    fields.append(name("subject.test"))
    fields.append(spki)
    tbs = seq(*fields)
    return seq(tbs, seq(ED_OID), tlv(0x03, b"\x00" + bytes(64)))


# --- real certificates ------------------------------------------------------------

def real_cert(key, nb, na):
    n = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.test")])
    b = (x509.CertificateBuilder()
         .subject_name(n).issuer_name(n)
         .public_key(key.public_key())
         .serial_number(0x4B52)
         .not_valid_before(nb).not_valid_after(na))
    if isinstance(key, ed25519.Ed25519PrivateKey):
        cert = b.sign(key, None)
    else:
        cert = b.sign(key, hashes.SHA256())
    return cert.public_bytes(serialization.Encoding.DER)


# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# ALL THREE KEYS ARE FIXED. The first version generated the RSA and EC keys on every
# invocation, so `--emit` built the test with one key and `--ref` computed the expected hash
# from another -- two rows disagreed and neither side was wrong. A vector has to be a
# constant or it is not a vector.
ED_KEY = ed25519.Ed25519PrivateKey.from_private_bytes(bytes(range(0x40, 0x60)))
EC_KEY = ec.derive_private_key(
    0x4b52000000000000000000000000000000000000000000000000000000004b52,
    ec.SECP256R1())
RSA_PEM = b"""-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC5xtua4PXJunXR
iHXj4l6Dxhf3l5M0oX/Gt2ZHRPDCMvwd6pJ+QeapoIWAKijwH8ilHqe87pXkcLj/
zGqkj7K3MDC5NXVCILPLgyVKGakq1GsaU20bIkeNi6QUDOtr7M/AaUZfpD8beWBu
PXuEHdg78l/3B51yflOKqoBiTg/LiF1HtaIDA55/HFuLGnjccehTLyHRuTGv3pwd
qYpHX5JXCz1HeJo02bn1JhBOrRlSlK7SjrlrUKR41vPCnkJ9KGdxJ4G+1wClXIcZ
WrKCxrXMbEai7BU2JjyJV/8eRZeGUKGHvIvCDETCqDeOCsQ6ON4eREYdTbMtz4XH
4tKO5GH7AgMBAAECggEACeg/9999XBe0hssXNmLxFWfwCUUtFYZzUP6g1rYnfMPJ
TDMhQthy26Ly26Xj7wJS6fNbkKjMl5UnWITnPwVmy3wnbQkbyr4BuJ2y1GPP8LfJ
Smsei27lj/fddTBHMcc8QQ+cMCeLMgTkDpz6xE3vJStE0OC4Fc4E2IVFOXjeQMVa
m33FVZ/qIFuMUadyXBkQUFcHE1kPqGXgxxRigy/zfZC/dJfpTZmTr+3w2DEJArca
nz9c6+5xd3GHhwWa0RqX2wIIOIjQL8us+EQ0tqa9ywwtqjjHRM+80MY3a+aONO5s
HC2JjZryYwx6K5ws7S3uOa96vTU4sgQY9T8IOQHmiQKBgQDplIJAxjfK04bN6O2P
JPz0D4859ZRfnnVRP0Quuf26I3SGT35DP3epqdbtrMjpclB8DDzEu7HENsm8Y3yk
T3THL6gQT/2qMRWVgR6W4SxaigDvOgV7GcD6UQTz0PbmXDIzwTE3V/RAkRI+ubQU
24AtI3Ol9bXutiVb/qZ4aKL6JQKBgQDLm7vaSWBkGCkrr9EPQLEPaM8xcjfKkCnY
5hM0LSyeAVLQEUtupzyc9yzMe8+8dM3OQN1CmYvgMWy7sH/mM8BNAK6ZBLX6xukO
wFyO3CrqG4bnT9FTBIQySa6EFBpP7e/EYiXUEwoG1LfL2V4LMkVL/+QBTcH3EGah
hUNGvGdhnwKBgQCgJ/vHfiHzKGZd+UApzirDDYgfLYu2pGe8dazCfTTD1FupXAgv
A+2An7uG69o2dvNImvtvyWJyLz7TtUNZRkHD8aFCzhYYA9/Qyt+2hF5tFgLeBOKN
LXNsLvE+XCFugfjKE8UzNVN8kfv4lkwroPWZ/ZzmRjugmbO0CD8MgHJ/IQKBgEde
Y050gfET9vp1OlaaWnYISvgODThXqBN7MigL3aPU2u5L4aD7xedPTMiwbXSljK5L
VkNOBxWivXZcu7g5U6KqJolEeXVZ279r9gWtbu14kKTr+XecEap+4UkysrZptK2l
qZTYx571WSd/HdPW3ytwmr9KPj8X5KGhUJ+u0p4JAoGAeg7JCfXaIwJ81xCn+CNJ
a3IEyRi5zLfCLL1oQbF5rgHrYz8pZhS737k0KRimMZq0YUf1hAi/Sk3xAJqQwTCv
r00ZYM5b23fbNOSn44ZtwjskvAkcchesyXVnMYJEmiZ0xsV3DeR5N7rssC+0mKl0
CDX2HnXSs4A+OSBDykDQk5g=
-----END PRIVATE KEY-----
"""
RSA_KEY = serialization.load_pem_private_key(RSA_PEM, password=None)

NB = datetime.datetime(2026, 1, 2, 3, 4, 5, tzinfo=UTC)
NA = datetime.datetime(2030, 6, 7, 8, 9, 10, tzinfo=UTC)

CERT_ED = real_cert(ED_KEY, NB, NA)
CERT_RSA = real_cert(RSA_KEY, NB, NA)
CERT_EC = real_cert(EC_KEY, NB, NA)
# not_valid_after in 2060 forces GeneralizedTime; RFC 5280 s4.1.2.5 switches at 2050.
CERT_GEN = real_cert(ED_KEY, NB, datetime.datetime(2060, 12, 31, 23, 59, 58, tzinfo=UTC))
# And a window that started in 1998: '98' must read as 1998, not 2098.
CERT_OLD = real_cert(ED_KEY, datetime.datetime(1998, 4, 5, 6, 7, 8, tzinfo=UTC),
                     datetime.datetime(2049, 1, 1, 0, 0, 0, tzinfo=UTC))



# --- certificates with extensions, for stage 3 ------------------------------------------
#
# Every one is signed by python-cryptography with a FIXED key, so the bytes are the same on
# every invocation -- the rule the RSA and EC keys above exist to satisfy.

def ext_cert(key, sans=None, ca=None, pathlen=None, key_usage=None, weird_critical=False,
             cn="kernrift.test", general_names=None, issuer_cn=None, signer=None):
    """A certificate carrying exactly the extensions a test needs and no others."""
    n = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])
    issuer = n if issuer_cn is None else x509.Name(
        [x509.NameAttribute(NameOID.COMMON_NAME, issuer_cn)])
    b = (x509.CertificateBuilder()
         .subject_name(n).issuer_name(issuer)
         .public_key(key.public_key())
         .serial_number(0x4B53)
         .not_valid_before(NB).not_valid_after(NA))
    if sans is not None:
        b = b.add_extension(x509.SubjectAlternativeName([x509.DNSName(d) for d in sans]),
                            critical=False)
    if general_names is not None:
        b = b.add_extension(x509.SubjectAlternativeName(general_names), critical=False)
    if ca is not None:
        b = b.add_extension(x509.BasicConstraints(ca=ca, path_length=pathlen), critical=True)
    if key_usage is not None:
        b = b.add_extension(x509.KeyUsage(
            digital_signature=key_usage.get("sig", False), content_commitment=False,
            key_encipherment=False, data_encipherment=False, key_agreement=False,
            key_cert_sign=key_usage.get("certsign", False), crl_sign=False,
            encipher_only=False, decipher_only=False), critical=True)
    if weird_critical:
        # A CRITICAL extension no verifier here understands. RFC 5280 s4.2 says reject.
        #
        # IT USED TO BE 2.5.29.30, AND THAT STOPPED BEING UNKNOWN. That OID is
        # nameConstraints, which crypto/chain.kr now enforces -- so on the day it was
        # implemented this fixture quietly changed from "an extension nothing understands"
        # into "an extension that parses", and the row went on passing while testing
        # something else entirely. A private-enterprise arc cannot acquire a meaning here,
        # which is the property this row actually needs.
        b = b.add_extension(x509.UnrecognizedExtension(
            x509.ObjectIdentifier("1.3.6.1.4.1.99999.1"), b"\x30\x00"), critical=True)
    sk = signer if signer is not None else key
    cert = b.sign(sk, None if isinstance(sk, ed25519.Ed25519PrivateKey) else hashes.SHA256())
    return cert.public_bytes(serialization.Encoding.DER)


CERT_SAN = ext_cert(ED_KEY, sans=["kernrift.test", "alt.kernrift.test"])
CERT_WILD = ext_cert(ED_KEY, sans=["*.kernrift.test"])
CERT_WILD_TLD = ext_cert(ED_KEY, sans=["*.test"])
CERT_PARTIAL = ext_cert(ED_KEY, sans=["f*.kernrift.test"])
CERT_NOSAN = ext_cert(ED_KEY, cn="nosan.kernrift.test")
CERT_CA = ext_cert(ED_KEY, ca=True, pathlen=1, key_usage={"certsign": True})
CERT_CA_NOPATH = ext_cert(ED_KEY, ca=True, pathlen=None, key_usage={"certsign": True})
CERT_LEAF = ext_cert(ED_KEY, ca=False, key_usage={"sig": True})
CERT_CRITBAD = ext_cert(ED_KEY, sans=["kernrift.test"], weird_critical=True)
# keyUsage PRESENT with no bits set: `03 01 00`. Not the same as absent, and the difference
# is a CA that grants no usages being read as one that grants every usage. Found by the
# chain vectors, pinned here.
CERT_KU_EMPTY = ext_cert(ED_KEY, ca=True, key_usage={})


# The hostname cases, and why each exists. Every one is a shape a certificate would have to
# be forged to carry, which is why they are asked of the matcher directly.
# --- the five cases the certificates above could not produce -----------------------------
# Each exists because a mutant deleting the check it exercises survived every other vector.

# A SAN carrying a URI whose text is exactly the host. Only the TAG separates it from a
# dNSName, so a matcher that ignores the tag matches it.
CERT_URI = ext_cert(ED_KEY, general_names=[
    x509.UniformResourceIdentifier("kernrift.test"),
    x509.DNSName("other.test")])

# An issuer name that DIFFERS from the subject. Every other certificate here is self-signed,
# so comparing a child's issuer against a parent's issuer instead of its subject was
# indistinguishable from correct.
CERT_CHILD = ext_cert(ED_KEY, sans=["leaf.kernrift.test"], cn="leaf.kernrift.test",
                      issuer_cn="Kernrift Test CA", signer=ED_KEY)
CERT_ISSUER = ext_cert(ED_KEY, ca=True, pathlen=0, key_usage={"certsign": True},
                       cn="Kernrift Test CA")


# --- certificates for the checks the review added ---------------------------------------

def eku_cert(purposes, critical=True):
    """A certificate whose extendedKeyUsage names exactly these purposes."""
    n = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.test")])
    b = (x509.CertificateBuilder().subject_name(n).issuer_name(n)
         .public_key(ED_KEY.public_key()).serial_number(0x4B54)
         .not_valid_before(NB).not_valid_after(NA))
    if purposes is not None:
        b = b.add_extension(x509.ExtendedKeyUsage(purposes), critical=critical)
    return b.sign(ED_KEY, None).public_bytes(serialization.Encoding.DER)


def eku_empty():
    """extendedKeyUsage present with an EMPTY list of purposes.

    The ASN.1 is SIZE (1..MAX), so this is not legal -- and it is the one shape where the
    two readings collide. An empty list constrains the certificate to nothing; treating it
    as an absent extension would make it permit everything, which is the absent-means-
    permissive mistake this file keeps finding. python-cryptography will not build it, so
    the extension's value is re-encoded by hand.
    """
    def transform(exts):
        for i, e in enumerate(exts[1]):
            if e[1][0][1] == b"\x55\x1d\x25":          # id-ce-extKeyUsage, 2.5.29.37
                fields = list(e[1])
                fields[-1] = (0x04, der_encode((0x30, b"")))
                exts[1][i] = (0x30, fields)
        return exts
    return with_extensions(eku_cert([x509.ObjectIdentifier("1.3.6.1.5.5.7.3.1")]), transform)


SRV = x509.ObjectIdentifier("1.3.6.1.5.5.7.3.1")      # id-kp-serverAuth
CLI = x509.ObjectIdentifier("1.3.6.1.5.5.7.3.2")      # id-kp-clientAuth
ANY = x509.ObjectIdentifier("2.5.29.37.0")            # anyExtendedKeyUsage

CERT_EKU_SRV = eku_cert([SRV])
CERT_EKU_CLI = eku_cert([CLI])                        # a client certificate, not a server
CERT_EKU_BOTH = eku_cert([CLI, SRV])                  # serverAuth is not first in the list
CERT_EKU_ANY = eku_cert([ANY])

# keyUsage for a TLS 1.3 leaf: it signs CertificateVerify, so digitalSignature is the bit.
def ku_cert(**flags):
    n = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.test")])
    base = dict(digital_signature=False, content_commitment=False, key_encipherment=False,
                data_encipherment=False, key_agreement=False, key_cert_sign=False,
                crl_sign=False, encipher_only=False, decipher_only=False)
    base.update(flags)
    return (x509.CertificateBuilder().subject_name(n).issuer_name(n)
            .public_key(ED_KEY.public_key()).serial_number(0x4B55)
            .not_valid_before(NB).not_valid_after(NA)
            .add_extension(x509.KeyUsage(**base), critical=True)
            .sign(ED_KEY, None).public_bytes(serialization.Encoding.DER))


CERT_KU_SIG = ku_cert(digital_signature=True)
CERT_KU_ENC = ku_cert(key_encipherment=True)          # cannot sign the handshake

# TWO subjectAltName extensions. RFC 5280 s4.1.2.9 forbids it, and the danger is precise:
# x509_ext_find returns the FIRST copy while the criticality walk sees BOTH, so two parts of
# one file could disagree about one certificate.
#
# python-cryptography will not build such a thing, so it is spliced in and every enclosing
# length recomputed. A tiny recursive re-encoder does that: parsing to a tree and encoding
# back is less error-prone than patching four nested lengths by hand, and it is reusable for
# the malformed-extensions case below.

def der_parse(b, i=0):
    """(tag, body_bytes_or_children, next_index). Constructed tags recurse."""
    tag = b[i]
    n = b[i + 1]
    j = i + 2
    if n & 0x80:
        k = n & 0x7F
        n = int.from_bytes(b[j:j + k], "big")
        j += k
    body = b[j:j + n]
    if tag & 0x20:                       # constructed
        kids, q = [], 0
        while q < len(body):
            kid, q = der_parse(body, q)
            kids.append(kid)
        return (tag, kids), j + n
    return (tag, body), j + n


def der_encode(node):
    tag, val = node
    body = b"".join(der_encode(k) for k in val) if isinstance(val, list) else val
    n = len(body)
    if n < 0x80:
        ln = bytes([n])
    elif n < 0x100:
        ln = bytes([0x81, n])
    else:
        ln = bytes([0x82, n >> 8, n & 0xFF])
    return bytes([tag]) + ln + body


def with_extensions(base_der, transform):
    """Re-encode a certificate with its extensions SEQUENCE passed through `transform`."""
    tree, _ = der_parse(base_der)
    tbs = tree[1][0]
    for idx, field in enumerate(tbs[1]):
        if field[0] == 0xA3:                      # [3] EXPLICIT extensions
            exts = field[1][0]                    # the SEQUENCE inside
            tbs[1][idx] = (0xA3, [transform(exts)])
            return der_encode(tree)
    raise SystemExit("certificate has no extensions to transform")


EKU_EMPTY = eku_empty()
_SAN_BASE = ext_cert(ED_KEY, sans=["kernrift.test"])
CERT_DUP_SAN = with_extensions(_SAN_BASE, lambda e: (e[0], e[1] + [e[1][0]]))
# Extensions present and NOT parseable: the [3] wrapper holds an INTEGER where the SEQUENCE
# belongs. This is the case that used to be read as "no extensions, nothing critical".
CERT_EXTS_BAD = with_extensions(_SAN_BASE, lambda e: (0x02, b"\x01"))

DNS_CASES = [
    ("m_exact", b"kernrift.test", b"kernrift.test", "", "1"),
    ("m_case", b"KernRift.TEST", b"kernrift.test", "DNS is case-insensitive.", "1"),
    ("m_diff", b"other.test", b"kernrift.test", "", "0"),
    ("m_short", b"kernrift.tes", b"kernrift.test", "", "0"),
    ("m_prefixed", b"xkernrift.test", b"kernrift.test", "A suffix match is not a match.", "0"),
    ("m_empty", b"", b"kernrift.test", "", "0"),
    ("m_nul", b"evil.test\x00kernrift.test", b"evil.test",
     "A NUL inside the name: a verifier that stops at one sees evil.test, and everything\n    // length-counted sees the whole string.", "0"),
    ("w_ok", b"*.kernrift.test", b"a.kernrift.test", "", "1"),
    ("w_case", b"*.KERNRIFT.test", b"a.kernrift.test", "", "1"),
    ("w_twolabels", b"*.kernrift.test", b"a.b.kernrift.test",
     "One label, not a subtree.", "0"),
    ("w_bare", b"*.kernrift.test", b"kernrift.test",
     "A wildcard does not cover the bare domain.", "0"),
    ("w_tld", b"*.test", b"a.test", "*.test would be a certificate for a whole registry.", "0"),
    ("w_partial", b"f*.kernrift.test", b"foo.kernrift.test",
     "Partial wildcards are refused: f*.a.test would cover fbank.a.test as well as foo.", "0"),
    ("w_middle", b"a.*.test", b"a.b.test", "Only the LEFTMOST label may be a wildcard.", "0"),
    ("w_nolabel", b"*.kernrift.test", b".kernrift.test", "Nothing in front of the dot.", "0"),
    ("w_wrongsuffix", b"*.kernrift.test", b"b.abcdefgh.test",
     "Same lengths, one label in front, and a DIFFERENT suffix -- the only shape that\n    // notices whether the suffix is compared at all.", "0"),
    ("m_nul_both", b"evil.test\x00kernrift.test", b"evil.test\x00kernrift.test",
     "A name containing a NUL does not match even ITSELF. Length-counted comparison makes\n    // the earlier NUL row pass for a different reason, so this is the one that pins it.", "0"),
]

SAN_CASES = [
    ("san_exact", CERT_SAN, b"kernrift.test", "", "1"),
    ("san_alt", CERT_SAN, b"alt.kernrift.test", "The second name in the list.", "1"),
    ("san_other", CERT_SAN, b"other.test", "", "0"),
    ("san_wild", CERT_WILD, b"x.kernrift.test", "", "1"),
    ("san_absent", CERT_NOSAN, b"nosan.kernrift.test",
     "THE ROW THAT PROVES CN IS NOT CONSULTED: this certificate's Common Name is exactly\n    // the host being asked about, and it carries no SAN at all.", "0"),
    ("san_uri", CERT_URI, b"kernrift.test",
     "A URI whose text IS the host. Only the GeneralName tag separates it from a dNSName,\n    // so a matcher that ignores the tag hands out a certificate meant for something else.", "0"),
]

def spki_of(key):
    return key.public_key().public_bytes(serialization.Encoding.DER,
                                         serialization.PublicFormat.SubjectPublicKeyInfo)


def h(b):
    return hashlib.sha256(b).hexdigest()


# --- the malformed set --------------------------------------------------------------

GOOD = handmade()

# An indefinite length on the outer SEQUENCE: BER, never DER.
BAD_INDEF = b"\x30\x80" + GOOD[2:] + b"\x00\x00"
# 5 bytes of content written with a two-byte length. The same value, encoded twice over.
BAD_NONMIN = b"\x30\x81" + bytes([len(GOOD) - 2]) + GOOD[2:]
# One byte after the outer SEQUENCE ends.
BAD_TRAILING = GOOD + b"\x00"
# The last 20 bytes cut off, with the length still claiming them.
BAD_TRUNC = GOOD[:-20]
# A key whose BIT STRING says one bit is unused. A key is whole bytes.
BAD_UNUSED = handmade(spki=seq(seq(ED_OID), tlv(0x03, b"\x01" + bytes(range(0x20, 0x40)))))
# notAfter before notBefore.
BAD_WINDOW = handmade(nb=utctime("300101000000Z"), na=utctime("260101000000Z"))
# A time with no Z, a time with a local offset, a short one, and an impossible month.
BAD_NOZ = handmade(na=tlv(0x17, b"300101000000"))
BAD_OFFSET = handmade(na=tlv(0x17, b"300101000000+0100"))
BAD_SHORT = handmade(na=tlv(0x17, b"3001010000Z"))
BAD_MONTH = handmade(na=utctime("301301000000Z"))
# A GeneralizedTime carrying a UTCTime's 13 characters. The tag says four year digits and
# the value has two, so "30" would be read as the century.
#
# The first version of this row used "20300101000000Z", which is a perfectly valid
# GeneralizedTime for the year 2030 -- the guest accepted it, correctly, and the row failed
# because the VECTOR was wrong. Worth recording: a rejection row that does not actually
# contain a violation tests the test.
BAD_GENLEN = handmade(na=tlv(0x18, b"300101000000Z"))

V1 = handmade(version_tag=False)

# --- the vectors mutation testing asked for ---------------------------------------
#
# Each of these exists because a mutant survived without it. The first run of
# tools/mutate_der.sh killed 28 of 43, and eleven of the fifteen survivors were simply
# checks that nothing in the suite ever reached.

def handmade_with(serial=None, validity=None, spki=None, outer_tag=0x30, outer="min"):
    """The hand-built certificate, with one piece replaced verbatim."""
    fields = [tlv(0xA0, tlv(0x02, b"\x02"))]
    fields.append(serial if serial else tlv(0x02, b"\x4b\x52"))
    fields.append(seq(ED_OID))
    fields.append(name("issuer.test"))
    fields.append(validity if validity else seq(utctime("260101000000Z"),
                                                utctime("300101000000Z")))
    fields.append(name("subject.test"))
    fields.append(spki if spki else spki_ed(bytes(range(0x20, 0x40))))
    tbs = seq(*fields)
    body = tbs + seq(ED_OID) + tlv(0x03, b"\x00" + bytes(64))
    n = len(body)
    if outer == "nonmin2":
        # A length between 128 and 255 written in TWO bytes. This is the shape the n == 2
        # minimality rule exists for -- a two-byte length below 0x100. Writing a SMALL value
        # that way instead is caught by the short-form rule first, which is how the first
        # version of this vector tested a rule it never reached.
        assert n < 0x100
        return tlv_raw(outer_tag, bytes([0x82, 0x00, n]), body)
    if outer == "len4":
        return tlv_raw(outer_tag, bytes([0x84, 0, 0, n >> 8, n & 0xFF]), body)
    # MINIMAL by default. The first version wrote a two-byte length unconditionally, which
    # for a 200-byte body is itself non-minimal -- so every vector built here was refused by
    # the minimality rule before reaching the rule it was written for, and the one vector
    # that had to PARSE did not. A rejection row that rejects for the wrong reason tests
    # nothing; this file had ten of them at once.
    return tlv(outer_tag, body)


# A two-byte serial written with a long-form length: legal in BER, forbidden in DER.
BAD_NONMIN_SHORT = handmade_with(serial=tlv_raw(0x02, b"\x81\x02", b"\x4b\x52"))
# A length between 128 and 255 written in two bytes: the case the n == 2 minimality rule is
# for. (A SMALL value written in two bytes is caught by the short-form rule first, which is
# what the first version of this vector did -- it never reached the rule it named.)
BAD_NONMIN_TWO = handmade_with(outer="nonmin2")
# A four-byte length, with the body intact so nothing else is wrong with it.
BAD_LEN4 = handmade_with(outer="len4")
# An outer SET where a SEQUENCE belongs.
BAD_OUTER_SET = handmade_with(outer_tag=0x31)
# THE LAST FIELD of the TBSCertificate, claiming forty bytes more than the TBSCertificate
# holds. It has to be the last one: a middle field given extra length still fits inside the
# parent and merely shifts the walk, which is a different bug. Only the final field can
# actually run past its parent's end while staying inside the buffer, so only there does the
# parent's own length decide.
_good = handmade_with()
_spos = _good.index(b"\x30\x2a\x30\x05\x06\x03\x2b\x65\x70")
BAD_NESTED = _good[:_spos + 1] + bytes([0x2a + 40]) + _good[_spos + 2:]
# An algorithm identifier whose first element is not an OID.
BAD_ALGTAG = handmade_with(spki=seq(seq(tlv(0x05, b"")), tlv(0x03, b"\x00" + bytes(32))))
# A key that is an OCTET STRING rather than a BIT STRING.
BAD_KEYTAG = handmade_with(spki=seq(seq(ED_OID), tlv(0x04, b"\x00" + bytes(32))))
# A GeneralizedTime in the 22nd century: the century digits must be read, not assumed.
CERT_2160 = handmade_with(validity=seq(utctime("260101000000Z"),
                                       gentime("21600101000000Z")))
# Day zero, hour 24, and a letter where a digit belongs -- three values that are the right
# length and cannot be a time.
BAD_DAY0 = handmade_with(validity=seq(utctime("260101000000Z"),
                                      utctime("300100000000Z")))
# THE DAY MUST EXIST IN ITS MONTH. `day <= 31` alone accepts the 30th of February, and the
# era arithmetic does not reject it -- it rolls forward, so a notAfter of 300230000000Z
# becomes the 2nd of March and the certificate outlives its own encoding. Every conformant
# verifier rejects the certificate, so this was a disagreement about what the bytes mean.
BAD_FEB30 = handmade_with(validity=seq(utctime("260101000000Z"),
                                       utctime("300230000000Z")))
BAD_APR31 = handmade_with(validity=seq(utctime("260101000000Z"),
                                       utctime("300431000000Z")))
# 2027 is not a leap year; 2028 is. The second must still PARSE, or the fix has replaced one
# wrong answer with another.
BAD_FEB29_ODD = handmade_with(validity=seq(utctime("260101000000Z"),
                                           utctime("270229000000Z")))
OK_FEB29_LEAP = handmade_with(validity=seq(utctime("260101000000Z"),
                                           utctime("280229000000Z")))
# 2100 is divisible by 100 and not by 400, so it is NOT a leap year -- the rule a naive
# `year % 4` gets wrong, and the reason the check is not two lines.
BAD_FEB29_1900RULE = handmade_with(validity=seq(utctime("260101000000Z"),
                                                gentime("21000229000000Z")))
# AND 2000 IS, because it is divisible by 400 -- the exception to the exception. Dropping
# this last rule leaves a check that is right about 2100 and wrong about 2000, and the
# century mutant does not notice: both rules refuse 2100, so only a year-400 date separates
# them. notBefore, since 2000 is in the past and notAfter would then be before it.
OK_FEB29_400 = handmade_with(validity=seq(gentime("20000229000000Z"),
                                          utctime("300101000000Z")))

BAD_HOUR24 = handmade_with(validity=seq(utctime("260101000000Z"),
                                        utctime("300101240000Z")))
BAD_NONDIGIT = handmade_with(validity=seq(utctime("260101000000Z"),
                                          tlv(0x17, b"3001X1000000Z")))


def rows():
    out = []
    for nm, cert, key in [("ed", CERT_ED, ED_KEY), ("rsa", CERT_RSA, RSA_KEY),
                          ("ec", CERT_EC, EC_KEY)]:
        out.append((nm + "_spki", h(spki_of(key))))
        out.append((nm + "_spkilen", str(len(spki_of(key)))))
    # The raw key bits, for the two whose shape is fixed.
    out.append(("ed_bits", ED_KEY.public_key().public_bytes(
        serialization.Encoding.Raw, serialization.PublicFormat.Raw).hex()))
    out.append(("ec_bitslen", "65"))
    out.append(("rsa_bitslen", str(len(spki_of(RSA_KEY)) - 24)))

    out.append(("ed_oid", "2b6570"))
    out.append(("rsa_oid", "2a864886f70d010101"))
    out.append(("ec_oid", "2a8648ce3d0201"))

    out.append(("nb", str(int(NB.timestamp()))))
    out.append(("na", str(int(NA.timestamp()))))
    out.append(("gen_na", str(int(datetime.datetime(2060, 12, 31, 23, 59, 58,
                                                    tzinfo=UTC).timestamp()))))
    out.append(("old_nb", str(int(datetime.datetime(1998, 4, 5, 6, 7, 8,
                                                    tzinfo=UTC).timestamp()))))
    # The hand-built ones: the SPKI hash proves the walk landed on the right field.
    out.append(("hand_spki", h(spki_ed(bytes(range(0x20, 0x40))))))
    out.append(("v1_spki", h(spki_ed(bytes(range(0x20, 0x40))))))

    for nm in ["indef", "nonmin", "trailing", "trunc", "unused", "window",
               "noz", "offset", "short", "month", "genlen",
               "nonmin_short", "nonmin_two", "len4", "outer_set", "nested",
               "algtag", "keytag", "day0", "hour24", "nondigit"]:
        out.append(("bad_" + nm, "0"))
    # A GeneralizedTime in 2160: the century must be read from the value.
    out.append(("na_2160", str(int(datetime.datetime(2160, 1, 1, 0, 0, 0,
                                                     tzinfo=UTC).timestamp()))))
    # --- stage 3 ---
    # DERIVED FROM THE CASE TABLES, not repeated here. A hand-kept second list is how three
    # rows -- m_nul_both, w_wrongsuffix, san_uri -- ended up printed by the guest and
    # compared against nothing: the bulk loop only checks rows the REFERENCE names, so a row
    # missing from it is invisible rather than failing. Their mutants survived accordingly.
    for c in DNS_CASES:
        out.append((c[0], c[4]))
    for c in SAN_CASES:
        out.append((c[0], c[4]))
    for nm, val in [("bc_ca", "1"), ("bc_ca_path", "1"), ("bc_nopath", "4294967295"),
                    ("bc_leaf_ca", "0"), ("bc_absent", "0"), ("ku_ca", "1"),
                    ("ku_leaf", "0"), ("ku_absent", "1"), ("crit_ok", "1"),
                    ("crit_unknown", "0"), ("crit_none", "1"),
                    ("issuer_match", "1"), ("issuer_self", "0"),
                    ("ku_empty", "0"),
                    # --- what the review added ---
                    ("eku_srv", "1"), ("eku_cli", "0"), ("eku_both", "1"),
                    ("eku_any", "1"), ("eku_absent", "2"),
                    ("ku_sig", "1"), ("ku_enc", "0"),
                    ("exts_dup", "0"), ("exts_bad", "0"),
                    ("feb30", "0"), ("apr31", "0"), ("feb29_odd", "0"),
                    ("feb29_leap", "1"), ("feb29_1900rule", "0"),
                    ("feb29_400", "1"), ("eku_empty", "0"), ("ku_hs_absent", "1"),
                    ("ku_hs_empty", "0")]:
        out.append((nm, val))
    return out


def kr_lit(b):
    return '"' + "".join("\\x%02x" % c for c in b) + '"'


HEAD = '''// tests/dertest.kr — GENERATED by tools/gen_dertest.py. Do not edit by hand.
//
// NO EXPECTED VALUE LIVES HERE. The certificates are real, built by python-cryptography with
// Ed25519, RSA-2048 and ECDSA P-256 keys, and the expected SubjectPublicKeyInfo hash comes
// from `public_key().public_bytes(DER, SubjectPublicKeyInfo)` -- a different implementation
// arriving from a different direction, not a re-reading of what we wrote.
//
// The malformed ones are hand-built, because no library will produce them: each is a correct
// certificate with exactly ONE rule broken, so a refusal cannot be blamed on anything else.
//
// And two shapes a library will not make: a V1 certificate with no [0] version field, where
// every later field sits one position earlier, and a UTCTime in 1998, where RFC 5280's
// two-digit year must read as 19xx rather than 20xx.

fn der_hex(uint64 p, uint64 n) {
    uint64 i = 0
    while i < n { put_hex2(load8(p + i)); i = i + 1 }
    nl()
}

fn der_row(uint64 name, uint64 v) {
    puts("der "); puts(name); puts(": "); print(v); nl()
}

static u8[64] dertest_h

// The SPKI hash of one certificate, or 0 if it could not be read.
fn der_spki_row(uint64 name, uint64 cert, uint64 clen) {
    puts("der "); puts(name); puts(": ")
    if x509_spki_hash(cert, clen, dertest_h) == 0 { puts("0"); nl(); return }
    der_hex(dertest_h, 32)
}

fn der_len_row(uint64 name, uint64 cert, uint64 clen) {
    u64[1] sp
    u64[1] sl
    uint64 psp = sp
    uint64 psl = sl
    puts("der "); puts(name); puts(": ")
    if x509_spki(cert, clen, psp, psl) == 0 { puts("0"); nl(); return }
    print(load64(psl)); nl()
}

fn cmd_dertest() {
'''


def emit():
    a = [HEAD]
    p = a.append

    for nm, cert in [("ed", CERT_ED), ("rsa", CERT_RSA), ("ec", CERT_EC)]:
        p('    uint64 C_%s = %s\n' % (nm.upper(), kr_lit(cert)))
        p('    uint64 L_%s = %d\n' % (nm.upper(), len(cert)))
    p('    uint64 C_GEN = %s\n    uint64 L_GEN = %d\n' % (kr_lit(CERT_GEN), len(CERT_GEN)))
    p('    uint64 C_OLD = %s\n    uint64 L_OLD = %d\n' % (kr_lit(CERT_OLD), len(CERT_OLD)))
    p('    uint64 C_HAND = %s\n    uint64 L_HAND = %d\n' % (kr_lit(GOOD), len(GOOD)))
    p('    uint64 C_V1 = %s\n    uint64 L_V1 = %d\n' % (kr_lit(V1), len(V1)))

    p('''
    // --- three real certificates, three key algorithms --------------------------
''')
    for nm in ["ed", "rsa", "ec"]:
        p('    uint64 N_%s = "%s_spki"\n' % (nm.upper(), nm))
        p('    der_spki_row(N_%s, C_%s, L_%s)\n' % (nm.upper(), nm.upper(), nm.upper()))
        p('    uint64 NL_%s = "%s_spkilen"\n' % (nm.upper(), nm))
        p('    der_len_row(NL_%s, C_%s, L_%s)\n' % (nm.upper(), nm.upper(), nm.upper()))

    p('''
    // The raw key bits, past the BIT STRING's unused-bit count. Returning the contents
    // unshifted would put a 0x00 in front of every key.
    u64[1] bp
    u64[1] bl
    uint64 pbp = bp
    uint64 pbl = bl
    puts("der ed_bits: ")
    if x509_pubkey_bits(C_ED, L_ED, pbp, pbl) == 0 { puts("0"); nl() }
    else { der_hex(load64(pbp), load64(pbl)) }
    uint64 N_ECB = "ec_bitslen"
    x509_pubkey_bits(C_EC, L_EC, pbp, pbl)
    der_row(N_ECB, load64(pbl))
    uint64 N_RSB = "rsa_bitslen"
    x509_pubkey_bits(C_RSA, L_RSA, pbp, pbl)
    der_row(N_RSB, load64(pbl))

    // The algorithm OID: what makes the same key bytes under a different algorithm a
    // different pin.
    u8[32] alg
    uint64 pa = alg
    puts("der ed_oid: ")
    if x509_spki_alg(C_ED, L_ED, pa) == 0 { puts("0"); nl() }
    else { der_hex(load64(pa + TLV_VAL), load64(pa + TLV_LEN)) }
    puts("der rsa_oid: ")
    if x509_spki_alg(C_RSA, L_RSA, pa) == 0 { puts("0"); nl() }
    else { der_hex(load64(pa + TLV_VAL), load64(pa + TLV_LEN)) }
    puts("der ec_oid: ")
    if x509_spki_alg(C_EC, L_EC, pa) == 0 { puts("0"); nl() }
    else { der_hex(load64(pa + TLV_VAL), load64(pa + TLV_LEN)) }

    // --- validity ---------------------------------------------------------------
    u64[1] nb
    u64[1] na
    uint64 pnb = nb
    uint64 pna = na
    uint64 N_NB = "nb"
    uint64 N_NA = "na"
    if x509_validity(C_ED, L_ED, pnb, pna) == 0 {
        der_row(N_NB, 0)
        der_row(N_NA, 0)
    } else {
        der_row(N_NB, load64(pnb))
        der_row(N_NA, load64(pna))
    }
    // A notAfter in 2060: GeneralizedTime, which is a different tag and a four-digit year.
    uint64 N_GN = "gen_na"
    if x509_validity(C_GEN, L_GEN, pnb, pna) == 0 { der_row(N_GN, 0) }
    else { der_row(N_GN, load64(pna)) }
    // A notBefore in 1998: the two-digit year must read as 19xx.
    uint64 N_ON = "old_nb"
    if x509_validity(C_OLD, L_OLD, pnb, pna) == 0 { der_row(N_ON, 0) }
    else { der_row(N_ON, load64(pnb)) }

    // --- the structural pair ------------------------------------------------------
    uint64 N_HS = "hand_spki"
    der_spki_row(N_HS, C_HAND, L_HAND)
    // No [0] version field. A parser that counts positions lands on the wrong field here
    // and nowhere else.
    uint64 N_V1 = "v1_spki"
    der_spki_row(N_V1, C_V1, L_V1)

    // --- one broken rule each -----------------------------------------------------
''')

    for nm, blob in [("indef", BAD_INDEF), ("nonmin", BAD_NONMIN),
                     ("trailing", BAD_TRAILING), ("trunc", BAD_TRUNC),
                     ("unused", BAD_UNUSED), ("window", BAD_WINDOW),
                     ("noz", BAD_NOZ), ("offset", BAD_OFFSET), ("short", BAD_SHORT),
                     ("month", BAD_MONTH), ("genlen", BAD_GENLEN)]:
        p('    uint64 B_%s = %s\n' % (nm.upper(), kr_lit(blob)))
        p('    uint64 NB_%s = "bad_%s"\n' % (nm.upper(), nm))
        if nm in ("unused",):
            p('    puts("der bad_%s: "); print(x509_pubkey_bits(B_%s, %d, pbp, pbl)); nl()\n'
              % (nm, nm.upper(), len(blob)))
        elif nm in ("window", "noz", "offset", "short", "month", "genlen"):
            p('    puts("der bad_%s: "); print(x509_validity(B_%s, %d, pnb, pna)); nl()\n'
              % (nm, nm.upper(), len(blob)))
        else:
            p('    der_spki_row(NB_%s, B_%s, %d)\n' % (nm.upper(), nm.upper(), len(blob)))

    # --- the vectors mutation testing asked for --------------------------------
    p('\n    // --- what the first mutation run said was missing -------------------------\n')
    for nm, blob, kind in [("nonmin_short", BAD_NONMIN_SHORT, "spki"),
                           ("nonmin_two", BAD_NONMIN_TWO, "spki"),
                           ("len4", BAD_LEN4, "spki"),
                           ("outer_set", BAD_OUTER_SET, "spki"),
                           ("nested", BAD_NESTED, "spki"),
                           ("algtag", BAD_ALGTAG, "alg"),
                           ("keytag", BAD_KEYTAG, "bits"),
                           ("day0", BAD_DAY0, "time"),
                           ("hour24", BAD_HOUR24, "time"),
                           ("nondigit", BAD_NONDIGIT, "time")]:
        p('    uint64 X_%s = %s\n' % (nm.upper(), kr_lit(blob)))
        p('    uint64 NX_%s = "bad_%s"\n' % (nm.upper(), nm))
        if kind == "spki":
            p('    der_spki_row(NX_%s, X_%s, %d)\n' % (nm.upper(), nm.upper(), len(blob)))
        elif kind == "alg":
            p('    puts("der bad_%s: "); print(x509_spki_alg(X_%s, %d, pa)); nl()\n'
              % (nm, nm.upper(), len(blob)))
        elif kind == "bits":
            p('    puts("der bad_%s: "); print(x509_pubkey_bits(X_%s, %d, pbp, pbl)); nl()\n'
              % (nm, nm.upper(), len(blob)))
        else:
            p('    puts("der bad_%s: "); print(x509_validity(X_%s, %d, pnb, pna)); nl()\n'
              % (nm, nm.upper(), len(blob)))
    p('    uint64 C_2160 = %s\n' % kr_lit(CERT_2160))
    p('    uint64 N_2160 = "na_2160"\n')
    p('    if x509_validity(C_2160, %d, pnb, pna) == 0 { der_row(N_2160, 0) }\n'
      % len(CERT_2160))
    p('    else { der_row(N_2160, load64(pna)) }\n')

    # --- stage 3 ----------------------------------------------------------------
    p("\n    // --- stage 3: hostname matching ------------------------------------\n")
    p("    //\n")
    p("    // dns_name_match is a pure function over two byte strings, so it is asked\n")
    p("    // directly about shapes a certificate would have to be forged to carry.\n")
    for nm, cname, host, why, _ in DNS_CASES:
        if why:
            p("    // %s\n" % why)
        p('    der_row("%s", dns_name_match(%s, %d, %s, %d))\n'
          % (nm, kr_lit(cname), len(cname), kr_lit(host), len(host)))
    p("\n    // --- the same names, read out of a real certificate's SAN ---------\n")
    for nm, cert, host, why, _ in SAN_CASES:
        if why:
            p("    // %s\n" % why)
        p("    uint64 C_%s = %s\n" % (nm.upper(), kr_lit(cert)))
        p('    der_row("%s", x509_san_match(C_%s, %d, %s, %d))\n'
          % (nm, nm.upper(), len(cert), kr_lit(host), len(host)))
    p("\n    // --- basicConstraints and keyUsage --------------------------------\n")
    p("    u64[1] bc_ca\n    u64[1] bc_pl\n")
    p("    uint64 pbca = bc_ca\n    uint64 pbpl = bc_pl\n")
    p("    uint64 C_CA = %s\n" % kr_lit(CERT_CA))
    p("    uint64 C_CANP = %s\n" % kr_lit(CERT_CA_NOPATH))
    p("    uint64 C_LEAF = %s\n" % kr_lit(CERT_LEAF))
    p('    der_row("bc_ca", x509_basic_constraints(C_CA, %d, pbca, pbpl))\n' % len(CERT_CA))
    p('    der_row("bc_ca_path", load64(pbca))\n')
    p("    x509_basic_constraints(C_CANP, %d, pbca, pbpl)\n" % len(CERT_CA_NOPATH))
    p("    // NO pathLenConstraint is not a path length of zero: one means this CA may\n")
    p("    // issue no further CAs, the other means unbounded. Confusing them either\n")
    p("    // breaks real chains or removes the limit entirely.\n")
    p('    der_row("bc_nopath", load64(pbpl))\n')
    p("    x509_basic_constraints(C_LEAF, %d, pbca, pbpl)\n" % len(CERT_LEAF))
    p('    der_row("bc_leaf_ca", load64(pbca))\n')
    p("    // ABSENT is not cA false, and the caller must keep them apart: a leaf has\n")
    p("    // no basicConstraints, and an issuer without one is not a CA.\n")
    p('    der_row("bc_absent", x509_basic_constraints(C_SAN_EXACT, %d, pbca, pbpl))\n' % len(CERT_SAN))
    p('    der_row("ku_ca", x509_can_sign_certs(C_CA, %d))\n' % len(CERT_CA))
    p('    der_row("ku_leaf", x509_can_sign_certs(C_LEAF, %d))\n' % len(CERT_LEAF))
    p("    // Absent keyUsage means unrestricted, RFC 5280 s4.2.1.3. Reading it as no\n")
    p("    // usages would refuse every root that omits it, which many do.\n")
    p('    der_row("ku_absent", x509_can_sign_certs(C_SAN_EXACT, %d))\n' % len(CERT_SAN))
    p("    // PRESENT AND EMPTY is not absent. A keyUsage granting no usages at all was read\n")
    p("    // as one granting every usage, because both answered 0. The chain vectors caught\n")
    p("    // it; this row keeps it caught.\n")
    p("    uint64 C_KUE = %s\n" % kr_lit(CERT_KU_EMPTY))
    p('    der_row("ku_empty", x509_can_sign_certs(C_KUE, %d))\n' % len(CERT_KU_EMPTY))
    p("    // The handshake check carries its own copy of the absent/empty distinction, so\n")
    p("    // it needs its own row: a mutant that read an empty keyUsage as unrestricted\n")
    p("    // survived the whole suite on the strength of the certificate-signing row above.\n")
    p('    der_row("ku_hs_empty", x509_can_sign_handshake(C_KUE, %d))\n' % len(CERT_KU_EMPTY))
    p("\n    // --- an unrecognised CRITICAL extension is a refusal, RFC 5280 s4.2 ---\n")
    p("    // The certificate below carries nameConstraints: critical by rule, present\n")
    p("    // on real intermediates, and ignoring it would validate a chain while\n")
    p("    // disregarding the limits on what that CA may issue for.\n")
    p("    uint64 C_CRIT = %s\n" % kr_lit(CERT_CRITBAD))
    p('    der_row("crit_ok", x509_exts_ok(C_SAN_EXACT, %d))\n' % len(CERT_SAN))
    p('    der_row("crit_unknown", x509_exts_ok(C_CRIT, %d))\n' % len(CERT_CRITBAD))
    p("\n    // --- extendedKeyUsage: named for years, read as of now --------------------\n")
    p("    // A leaf issued for client authentication or code signing carries a perfectly\n")
    p("    // good name and is not a server. Its EKU says so, and nothing read it.\n")
    for nm, cert in (("eku_srv", CERT_EKU_SRV), ("eku_cli", CERT_EKU_CLI),
                     ("eku_both", CERT_EKU_BOTH), ("eku_any", CERT_EKU_ANY)):
        p("    uint64 C_%s = %s\n" % (nm.upper(), kr_lit(cert)))
        p('    der_row("%s", x509_eku_server_auth(C_%s, %d))\n' % (nm, nm.upper(), len(cert)))
    p("    // Absent is 2, and means unrestricted -- distinct from 0, which means forbidden.\n")
    p('    der_row("eku_absent", x509_eku_server_auth(C_SAN_EXACT, %d))\n' % len(CERT_SAN))
    p("\n    // The leaf signs CertificateVerify, so digitalSignature is what authorises it.\n")
    for nm, cert in (("ku_sig", CERT_KU_SIG), ("ku_enc", CERT_KU_ENC)):
        p("    uint64 C_%s = %s\n" % (nm.upper(), kr_lit(cert)))
        p('    der_row("%s", x509_can_sign_handshake(C_%s, %d))\n' % (nm, nm.upper(), len(cert)))
    p("\n    // --- the extension block as a whole ---------------------------------------\n")
    p("    // Two SANs: forbidden by RFC 5280 s4.1.2.9, and python-cryptography refuses this\n")
    p("    // very certificate with DuplicateExtension. ext_find would read the first while\n")
    p("    // the criticality walk saw both.\n")
    p("    uint64 C_DUPSAN = %s\n" % kr_lit(CERT_DUP_SAN))
    p('    der_row("exts_dup", x509_exts_ok(C_DUPSAN, %d))\n' % len(CERT_DUP_SAN))
    p("    // Extensions PRESENT and unparseable. This used to read as \"none, so nothing\n")
    p("    // critical\" -- absent meaning permissive, the same shape as the keyUsage bug.\n")
    p("    uint64 C_EXTSBAD = %s\n" % kr_lit(CERT_EXTS_BAD))
    p('    der_row("exts_bad", x509_exts_ok(C_EXTSBAD, %d))\n' % len(CERT_EXTS_BAD))
    p("\n    // --- a date must exist in its month ---------------------------------------\n")
    for nm, cert in (("feb30", BAD_FEB30), ("apr31", BAD_APR31),
                     ("feb29_odd", BAD_FEB29_ODD), ("feb29_1900rule", BAD_FEB29_1900RULE)):
        p("    uint64 D_%s = %s\n" % (nm.upper(), kr_lit(cert)))
        p('    der_row("%s", x509_validity(D_%s, %d, pnb, pna))\n' % (nm, nm.upper(), len(cert)))
    p("    // 2028 IS a leap year and must still parse -- a fix that refuses this has just\n")
    p("    // replaced one wrong answer with another.\n")
    p("    uint64 D_FEB29L = %s\n" % kr_lit(OK_FEB29_LEAP))
    p('    der_row("feb29_leap", x509_validity(D_FEB29L, %d, pnb, pna))\n' % len(OK_FEB29_LEAP))
    p("    // 2000 is divisible by 400 and IS a leap year. Without this row the century rule\n")
    p("    // and the four-hundred rule are indistinguishable: both refuse 2100.\n")
    p("    uint64 D_FEB29_400 = %s\n" % kr_lit(OK_FEB29_400))
    p('    der_row("feb29_400", x509_validity(D_FEB29_400, %d, pnb, pna))\n' % len(OK_FEB29_400))
    p("\n    // --- an EKU that is present and empty, and a keyUsage that is absent -------\n")
    p("    uint64 C_EKUEMPTY = %s\n" % kr_lit(EKU_EMPTY))
    p('    der_row("eku_empty", x509_eku_server_auth(C_EKUEMPTY, %d))\n' % len(EKU_EMPTY))
    p("    // Absent keyUsage is UNRESTRICTED, so the leaf may sign CertificateVerify. The\n")
    p("    // handshake check has its own copy of that rule and needs its own row.\n")
    p('    der_row("ku_hs_absent", x509_can_sign_handshake(C_SAN_EXACT, %d))\n' % len(CERT_SAN))
    p("    // A certificate with NO extensions at all has nothing critical, and must pass.\n")
    p("    // Reading \"no extensions\" as a refusal rejects every v1 certificate there is.\n")
    p('    der_row("crit_none", x509_exts_ok(C_ED, %d))\n' % len(CERT_ED))
    p("\n    // --- issuer against subject, for chain building ------------------------\n")
    p("    // Every other certificate here is SELF-SIGNED, where issuer and subject are the\n")
    p("    // same bytes -- so comparing a child's issuer against the parent's issuer instead\n")
    p("    // of its subject looked exactly like working code. These two differ.\n")
    p("    uint64 C_CHILD = %s\n" % kr_lit(CERT_CHILD))
    p("    uint64 C_ISSUER = %s\n" % kr_lit(CERT_ISSUER))
    p('    der_row("issuer_match", x509_issuer_is(C_CHILD, %d, C_ISSUER, %d))\n'
      % (len(CERT_CHILD), len(CERT_ISSUER)))
    p('    der_row("issuer_self", x509_issuer_is(C_CHILD, %d, C_CHILD, %d))\n'
      % (len(CERT_CHILD), len(CERT_CHILD)))
    p('\n    putsn("DERTEST DONE")\n}\n')
    return "".join(a)


def main():
    if "--emit" in sys.argv:
        sys.stdout.write(emit())
    elif "--ref" in sys.argv:
        for n, v in rows():
            print("der %s: %s" % (n, v))
    else:
        sys.exit("use --emit or --ref")


main()
