#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Chains for crypto/chain.kr.

  --emit   write the KernRift test to stdout
  --ref    write `chain <name>: <value>` reference lines to stdout

EVERY CHAIN IS REAL. The certificates are signed by python-cryptography with fixed keys, so
a link that is supposed to verify does so because the arithmetic works, and a link that is
supposed to fail fails for the one reason its name gives. Building a "bad signature" by
flipping a byte would fail at the DER parse instead and prove nothing about the verifier.

The expected value of every row is an ERROR CODE, not a boolean, because that is what
chain_verify returns: a chain rejected for the wrong stated reason is how a name mismatch
gets investigated as an expiry.
"""
import datetime
import ipaddress
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, rsa
from cryptography.x509.oid import NameOID

UTC = datetime.timezone.utc

# Codes, mirroring crypto/chain.kr and docs/ERRORS.md.
OK, NO_PATH, BAD_SIG, EXPIRED, NAME, NOT_CA, CRITICAL, TOO_LONG, NO_CLOCK, EKU, LEAF_USE = (
    0, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236)
NC_BAD, NC_UNSUP, NC_EXCL, NC_PERM = 307, 308, 309, 310

# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# FIXED KEYS. A generated key makes --emit and --ref disagree, which is a trap this tree has
# already fallen into once.
ED_ROOT = ed25519.Ed25519PrivateKey.from_private_bytes(bytes(range(0x10, 0x30)))
ED_INT = ed25519.Ed25519PrivateKey.from_private_bytes(bytes(range(0x30, 0x50)))
ED_LEAF = ed25519.Ed25519PrivateKey.from_private_bytes(bytes(range(0x50, 0x70)))
ED_OTHER = ed25519.Ed25519PrivateKey.from_private_bytes(bytes(range(0x70, 0x90)))
EC_LEAF = ec.derive_private_key(
    0x519b423d715f8b581f4fa8ee59f4771a5b44c8130b4e3eacca54a56dda72b464, ec.SECP256R1())

# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# A FIXED throwaway key, embedded rather than generated, so --emit and --ref agree.
# It is a test vector and nothing else: it is public the moment this is committed.
RSA_PEM = b"""-----BEGIN PRIVATE KEY-----
MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQDIIpM2eQp5FSTa
Ra+gaI2g03dSc4qKgbcSgUVqn7rngOcZAMFRf04PJeT5yZAPWttlJJM9QmRCHya5
AVWdz4trR1rggUfjq4VAFQcwOS+KkyWy3ougaINhM7achjKY8e3FTM+ocxeQQtVb
AZymA4U5BeEuN7sd/9/+f55pnDns+bbM37/7qUG9hiOq3J0z0DVbjyd4uHnWQ6kQ
0xAZcoyQbcHHYOCfesk/G0asStBslqJk++y4ja5Nkw+kiaAG1zCtPBp4RKFP9LB0
2/WXkj0qFS4zGUlsyrrzi9rbXfNR/ArsBe3GGfFln9HXus1qpNTzFt7XZ6PhW2+R
GUQQH58FAgMBAAECggEAGbRRHoWwyejkjRE2s55CFHYchO84i74JxptqUD24Kmwk
olI1whMc8jaegFN6SHKVq5mlPJC2okRwe4H3nldt82ccfam1E0FwEZEx1Wh+2eg4
xw6stbs+poEXEubsgDbQYE8Te7HehKWE1BWyqiLZHUALUh2Pz5RRz1TSQoOxb+VP
UBeRm/XAcjyH9m0UwPfFSy1yt3BeSHlz4O2Y3xcgdVjx+ir6gLXVIPh47wP3JfD/
ntgVnViG8b8lV7B1XvwtP500pyxw/BgpOlA7u+zZRkHvAjLfRrheWvO/W699LBvJ
IOz3N8Wc8s9FAVmEnwLzOo0AF8Glac6NzpCC/mMHoQKBgQD2xGVlWTL2co52ZNGn
JfIqbMCU0EkqBiIWKSk8q/GUHXLONSjou2Ktni5vdPTXTtR1klfxin5L0ibXSYWL
6Pa7x+3mmveM+JtJDtm6m8pHnon9N56IP4NMCdPwVOuOvcH+zKoHXPguU3wdlbKI
0blFC7IG4WzVnzJS3sorXdOaZQKBgQDPn4YUfAX6os+GUJ4sYRQeM5Z8TqqFQygE
t30fsSylnj04gB2/GlG7TJHQtzDNc9r13MUKyrl62bPbYsEyawjz+H2GncWDVcVY
/5ORjxpKaVB4Mx4RyxOHqPT0Y40+tA5V6j0QUjhkBc7DotS1wDCSORAjET73HueL
UqfbcE5YIQKBgQCvrKGCxT3CtUs2fg/DLwB3s3RmfOGZSUR7AlKZHs+c4loY8z9s
b/qQH0xvjJPBtB0MlmKFUlMXJ0T/fxfTwsXkaTC0Ox6A/XuPR0M51i7rTbJu0mnK
FW0jdNus/Me1luHEw29ITqdgU47IgQnY3XVH8kuLGnCgo/TviivjM6ixAQKBgDTW
HeL8pPDhmfpObdJRajM9YaCEzHRZYMfCgj8ccYY8PMwyHl/RrNcDZ2A8HllKkIBd
DG/woz8WQ+UivpO8FW0w4ZDueaMwoqZBdCZoyoIBRw8vwwk4KuItJxlCdGFupO9M
SvnqUptxtuqmd4dBP5sWlnq2GtX8sWQNRtZbQDTBAoGBAMrndpZ5TXin623FSOYd
dcKr2Pt9+78usA+kOog8X4LTR1it7L2sNKoTGmoQvZ2h4okgYatlC0vVecJMEdvc
M8hWS66YuRmD/rwlliDqXT4h/2e2VKMa93bp7RJZyHRLKlFDZf9n06L6IOxQT7Z6
UCLs/01UINeqXbfbvm9orrdl
-----END PRIVATE KEY-----"""
RSA_KEY = serialization.load_pem_private_key(RSA_PEM, password=None)

# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# A SECOND fixed RSA key, so a link can be forged while STAYING on the RSA branch. Signing
# the leaf with an Ed25519 key instead would be refused by the key-type check one line
# earlier and would never reach the RSA verification at all -- which is the difference
# between testing the branch and testing the thing in front of it.
RSA_PEM2 = b"""-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCJMHwK90GNOYnd
j4Vbs3fHadP46QReGcEG+8Ktfxh6s49TnvJN8thsuJ2kllh7NIVxwB+s9YPxzDIu
akCRP2Yz6kSMf3Rbf/W/05OxY0PfsRS0TnOkWGSPcr0MLc3l8ZKNgxwJ5dXL/0Wz
7aRxhXZwxEgcbGIYzkekfrTW2+RkU9xKgaM4Asxfw6wUwCGnEcxkYNcS8VpVR/nD
+Et2MYei9s1nT3M1g90VuuBoqejZxBqx0pGGqXedIFpBKAYaI5P/mxkMuGc6Wo71
n4bLawvLuOLjj9bWRfDskHdamw1RvGc2h6on24wkeh7OHqrJd+CEcCpt0DsL5h+T
QLeJranpAgMBAAECggEAIT/GeHPnh74/uxp7JDfxWju8W5HB9LqCLVqcGqd4e9iD
7qzRpfGq4WK3Fjo39JhMlT6OjsEsOtCWAujOgEVg1Ek9Vt3XCgwPt++j1nSr8Q1+
apqu7VBdAuU4iziYs9eiALkbdQymjdvu/UYlujux8m+n2HeuKLvp4iSxWHePuX68
wbRNyCJX4AYf9+n0r66rsRMRmenuwqL7G2qDq2N0FZlROl02uZ+Ggi5mNNVvORyQ
WNCGHSorg/cp439DQOd0bde+qepO0by6zN2cnHAG0sPyTQ8ZODQdIlfK/sCrug5Z
BVHjwIj/CW5csZACU2I/xcjmC5jqWZOlbparNnwPbwKBgQDADnkvy0abytvrycde
4Ool7UuZBfscF1S/ZjrLnCN8f/3AiL4Cas8jt/prqueM779JrXtD13eXjRtfUORq
GYCFJLIKYcMZrpJYXO5KlzEzpaSlHZPWjB6P3z68bAzDE3r2ieqYj/lrR/k+kRTF
WCSQbyZ/++xnR/kNd2vxGuN6+wKBgQC23YcmTeBdcksTEBqzzo3oqcrC4dCv2BOU
ZC1aPEWkCHYdnMcspnhYqrSgsIQ72REZO5PI9HRfXxJ7GeSNoZTcf+zUIpLYpWhr
ToWMqTpIidVFDN7Ab5bNDhw1AxQe7JRpObCwwN2hZf6AKgJEOPY7ioGrFOKo2E53
v8BG7QhZawKBgCcXCw1yR1XQTUDJmf2ys5Wyna9wqzKFgSdPzGnCxupBNsmoS1w8
lxqDCMI/T8+8wGdjmvIs+ddrzgVxdnwt4p224VIBoe8pO/omOA4QheAoN8GvqnaB
oHrSCnfZWiOeZGmnmosgyrhONunIJ70e+po3NVPZV72RxZw7EUpKmcBfAoGAECcf
Ug3c/MQkx4lLoohjVqLw6ygBRBclG52BuA/M4wFwVYtMuK/3v3VMwUj2VUcGUKFH
m5+kS+xc+Iy/+JbGTHfsVoy7RfHOeHQWLeeg41lxgkjxwDPbMT/G1BPyigzBy02y
Qtq2eRRGV9HeI2KYtYe1joQoxVteCwvgEyPK8gMCgYAojO3OfadrMLVJt9sKoWlu
ED+V3NLHhrs75wQ0KxZH3OT/V5y8bPTNVTpf6+p0anGgF0cmS2PxSHfyh9iKR0DL
pD/+Q29yhEohDH9DetOAwqMsSqGx8l8eQE1M6aheq8JbcY80VyblGLDBEfdjSWnp
W7Zkk8Ct89/YpVxvkI4jLw==
-----END PRIVATE KEY-----"""
RSA_KEY2 = serialization.load_pem_private_key(RSA_PEM2, password=None)
EC_KEY2 = ec.derive_private_key(
    0x2c8f7e6d5a4b3c2d1e0f9a8b7c6d5e4f30211203f4e5d6c7b8a9988776655443, ec.SECP256R1())

T0 = datetime.datetime(2026, 1, 1, tzinfo=UTC)
T1 = datetime.datetime(2030, 1, 1, tzinfo=UTC)
NOW = int(datetime.datetime(2027, 6, 15, 12, 0, 0, tzinfo=UTC).timestamp())


def build(subject, issuer_name, key, signer, nb=T0, na=T1, ca=None, pathlen=None,
          sans=None, certsign=True, weird_critical=False, wrong_inner_alg=False,
          eku=None, leaf_ku_sign=None, nc=None, raw_nc=None, ip_sans=None):
    n = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, subject)])
    iss = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, issuer_name)])
    b = (x509.CertificateBuilder().subject_name(n).issuer_name(iss)
         .public_key(key.public_key()).serial_number(0x4B01)
         .not_valid_before(nb).not_valid_after(na))
    if ca is not None:
        b = b.add_extension(x509.BasicConstraints(ca=ca, path_length=pathlen), critical=True)
        if ca:
            b = b.add_extension(x509.KeyUsage(
                digital_signature=False, content_commitment=False, key_encipherment=False,
                data_encipherment=False, key_agreement=False, key_cert_sign=certsign,
                crl_sign=False, encipher_only=False, decipher_only=False), critical=True)
    if sans or ip_sans:
        names = [x509.DNSName(d) for d in (sans or [])]
        names = names + [x509.IPAddress(ipaddress.ip_address(a)) for a in (ip_sans or [])]
        b = b.add_extension(x509.SubjectAlternativeName(names), critical=False)
    if eku is not None:
        purposes = {"server": x509.ObjectIdentifier("1.3.6.1.5.5.7.3.1"),
                    "client": x509.ObjectIdentifier("1.3.6.1.5.5.7.3.2")}
        b = b.add_extension(x509.ExtendedKeyUsage([purposes[p] for p in eku]), critical=True)
    if leaf_ku_sign is not None:
        b = b.add_extension(x509.KeyUsage(
            digital_signature=leaf_ku_sign, content_commitment=False,
            key_encipherment=not leaf_ku_sign, data_encipherment=False, key_agreement=False,
            key_cert_sign=False, crl_sign=False, encipher_only=False,
            decipher_only=False), critical=True)
    if weird_critical:
        # A PRIVATE-ENTERPRISE ARC, DELIBERATELY, AND THIS ROW USED TO USE 2.5.29.30.
        # That is nameConstraints, and the day chain.kr learned to enforce it these two rows
        # stopped testing the unknown-critical path and started testing the nameConstraints
        # parser instead -- silently, because they went on passing with a different code
        # until the reference values were regenerated. An OID under an unassigned private
        # arc cannot acquire a meaning here, so the row cannot rot the same way twice.
        b = b.add_extension(x509.UnrecognizedExtension(
            x509.ObjectIdentifier("1.3.6.1.4.1.99999.1"), b"\x30\x00"), critical=True)
    if raw_nc is not None:
        b = b.add_extension(x509.UnrecognizedExtension(
            x509.ObjectIdentifier("2.5.29.30"), raw_nc), critical=True)
    if nc is not None:
        b = b.add_extension(x509.NameConstraints(
            permitted_subtrees=nc[0], excluded_subtrees=nc[1]), critical=True)
    algo = None if isinstance(signer, ed25519.Ed25519PrivateKey) else hashes.SHA256()
    return b.sign(signer, algo).public_bytes(serialization.Encoding.DER)


ROOT = build("Test Root", "Test Root", ED_ROOT, ED_ROOT, ca=True, pathlen=1)
ROOT_P0 = build("Tight Root", "Tight Root", ED_ROOT, ED_ROOT, ca=True, pathlen=0)
OTHER_ROOT = build("Other Root", "Other Root", ED_OTHER, ED_OTHER, ca=True, pathlen=1)
INTER = build("Test Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0)
INTER_TIGHT = build("Test Intermediate", "Tight Root", ED_INT, ED_ROOT, ca=True, pathlen=0)
LEAF = build("leaf", "Test Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"])
LEAF_RSA = build("leaf", "Test Intermediate", RSA_KEY, ED_INT, sans=["www.kernrift.test"])
LEAF_EC = build("leaf", "Test Intermediate", EC_LEAF, ED_INT, sans=["www.kernrift.test"])

# An intermediate signed with RSA and with ECDSA, so the chain exercises those verifiers on
# a LINK rather than only on a leaf.
INTER_RSA = build("RSA Intermediate", "Test Root", RSA_KEY, ED_ROOT, ca=True, pathlen=0)
LEAF_UNDER_RSA = build("leaf", "RSA Intermediate", ED_LEAF, RSA_KEY,
                       sans=["www.kernrift.test"])
INTER_EC = build("EC Intermediate", "Test Root", EC_LEAF, ED_ROOT, ca=True, pathlen=0)
LEAF_UNDER_EC = build("leaf", "EC Intermediate", ED_LEAF, EC_LEAF, sans=["www.kernrift.test"])

# The refusals.
LEAF_EXPIRED = build("leaf", "Test Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"],
                     nb=datetime.datetime(2020, 1, 1, tzinfo=UTC),
                     na=datetime.datetime(2021, 1, 1, tzinfo=UTC))
LEAF_FUTURE = build("leaf", "Test Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"],
                    nb=datetime.datetime(2040, 1, 1, tzinfo=UTC),
                    na=datetime.datetime(2041, 1, 1, tzinfo=UTC))
LEAF_OTHERNAME = build("leaf", "Test Intermediate", ED_LEAF, ED_INT, sans=["other.test"])
LEAF_CRIT = build("leaf", "Test Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"],
                  weird_critical=True)
# An "intermediate" with no basicConstraints at all: a leaf being used to sign, which is the
# shape of the 2008 "any certificate is a CA" bugs.
INTER_NOTCA = build("Test Intermediate", "Test Root", ED_INT, ED_ROOT)
# A CA that says cA TRUE but withholds keyCertSign.
INTER_NOSIGN = build("Test Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True,
                     pathlen=0, certsign=False)
# The same subject name as the real intermediate, a DIFFERENT key, and a signature that
# therefore does not check out. Names match; only the signature can object.
INTER_IMPOSTOR = build("Test Intermediate", "Test Root", ED_OTHER, ED_OTHER, ca=True,
                       pathlen=0)

# THE TWO LINKS, ISOLATED. impostor_inter above is refused by the ROOT loop -- the impostor's
# own signature does not check out against the root -- so it never exercises the leaf-to-
# intermediate verification at all. These two forge exactly one link each, leaving every
# other part of the chain genuine, so each one fails if and only if that link is verified.
#
# LEAF_FORGED: the issuer NAME says the real intermediate and the signature is by another
# key. Path building matches it by name and only the signature can object.
LEAF_FORGED = build("leaf", "Test Intermediate", ED_LEAF, ED_OTHER, sans=["www.kernrift.test"])
# A leaf directly under the root, genuine and forged, for the root loop's own verification.
LEAF_DIRECT = build("leaf", "Test Root", ED_LEAF, ED_ROOT, sans=["www.kernrift.test"])
LEAF_DIRECT_FORGED = build("leaf", "Test Root", ED_LEAF, ED_OTHER, sans=["www.kernrift.test"])

# An intermediate that is expired, and one carrying a critical extension we do not implement.
# Every date and criticality vector until now was a LEAF, so the issuer-side checks -- which
# are separate code -- had nothing pointed at them.
INTER_EXPIRED = build("Test Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                      nb=datetime.datetime(2020, 1, 1, tzinfo=UTC),
                      na=datetime.datetime(2021, 1, 1, tzinfo=UTC))
INTER_CRIT = build("Test Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                   weird_critical=True)



# --- the trust store, and the Certificate message ----------------------------------------

def arb(certs, magic=b"ARB1", count=None, trailer=b""):
    n = len(certs) if count is None else count
    b = magic + n.to_bytes(4, "big")
    for c in certs:
        b += len(c).to_bytes(4, "big") + c
    return b + trailer


def cert_msg(certs, ext=b"\x00\x00", ctx=b"\x00"):
    """A TLS 1.3 Certificate message. Every entry carries its own extensions field, which is
    the byte a chain reader forgets -- and it only matters once there is a second entry."""
    body = b""
    for c in certs:
        body += len(c).to_bytes(3, "big") + c + ext
    inner = ctx + len(body).to_bytes(3, "big") + body
    return b"\x0b" + len(inner).to_bytes(3, "big") + inner


BUNDLE_OK = arb([ROOT, OTHER_ROOT])
BUNDLE_BADMAGIC = arb([ROOT], magic=b"ARB2")
BUNDLE_SHORT = arb([ROOT])[:-5]
BUNDLE_TRAILER = arb([ROOT], trailer=b"\x00")
BUNDLE_LIES = arb([ROOT], count=3)
BUNDLE_EMPTY = arb([], count=0)
# A certificate of length zero. Nothing else in the store is wrong, so only the length check
# can object -- and without it the walk stores an entry of no bytes and reports a root that
# is not there.
BUNDLE_ZEROLEN = b"ARB1" + (1).to_bytes(4, "big") + (0).to_bytes(4, "big")

MSG_ONE = cert_msg([LEAF])
MSG_TWO = cert_msg([LEAF, INTER])
# A context that is not empty: RFC 8446 s4.4.2 says a server's must be zero length.
MSG_CTX = cert_msg([LEAF], ctx=b"\x01\xaa")
# An entry whose extensions field runs past the end of the list.
MSG_BADEXT = cert_msg([LEAF], ext=b"\xff\xff")
# --- what the security review found missing ---------------------------------------------
#
# EVERY FORGED LINK SO FAR WAS Ed25519. ok_rsa_link and ok_ec_link exercise those two
# branches of x509_verify_by with GENUINE signatures only, so a stub or an argument swap in
# either would have passed the entire suite. These forge one link each while staying on the
# branch being tested.
LEAF_FORGED_RSA = build("leaf", "RSA Intermediate", ED_LEAF, RSA_KEY2,
                        sans=["www.kernrift.test"])
LEAF_FORGED_EC = build("leaf", "EC Intermediate", ED_LEAF, EC_KEY2, sans=["www.kernrift.test"])

# A leaf that is not a server: right name, right chain, wrong purpose.
LEAF_EKU_CLIENT = build("leaf", "Test Intermediate", ED_LEAF, ED_INT,
                        sans=["www.kernrift.test"], eku=["client"])
LEAF_EKU_SERVER = build("leaf", "Test Intermediate", ED_LEAF, ED_INT,
                        sans=["www.kernrift.test"], eku=["server"])
# A leaf whose key may not sign: in TLS 1.3 it has to sign CertificateVerify.
LEAF_NO_DIGSIG = build("leaf", "Test Intermediate", ED_LEAF, ED_INT,
                       sans=["www.kernrift.test"], leaf_ku_sign=False)
# A TECHNICALLY CONSTRAINED SUB-CA: delegated by the root, but not for server auth. The
# constraint is the entire reason such a delegation is safe to hand out.
INTER_EKU_CLIENT = build("Test Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True,
                         pathlen=0, eku=["client"])


def kr_lit(b):
    return '"' + "".join("\\x%02x" % c for c in b) + '"'


# --- nameConstraints (RFC 5280 s4.2.1.10) ------------------------------------------------
#
# Every chain here is otherwise valid, so a row that fails does so for its constraint and
# nothing else. The hosts vary because chain_verify checks the SAN against the requested host
# BEFORE it walks the path -- a leaf whose name does not match the host is refused with 230
# and never reaches the constraint at all, which would make these rows pass for the wrong
# reason.
DNS = x509.DNSName
IPNET = lambda c: x509.IPAddress(ipaddress.ip_network(c))

ROOT_DEEP = build("Deep Root", "Deep Root", ED_ROOT, ED_ROOT, ca=True)          # unbounded

# Permits kernrift.test and nothing else.
INTER_NC = build("NC Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                 nc=([DNS("kernrift.test")], None))
LEAF_NC_IN = build("leaf", "NC Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"])
LEAF_NC_OUT = build("leaf", "NC Intermediate", ED_LEAF, ED_INT, sans=["www.example.test"])
# THE SUFFIX TRAP the RFC calls out by name: `wwwkernrift.test` ends with `kernrift.test`
# but is not inside it, because the character before the suffix is not a dot.
LEAF_NC_SUFFIX = build("leaf", "NC Intermediate", ED_LEAF, ED_INT, sans=["wwwkernrift.test"])
# A wildcard is decidable against permittedSubtrees: everything `*.kernrift.test` can
# produce lies under `kernrift.test`.
LEAF_NC_WILD = build("leaf", "NC Intermediate", ED_LEAF, ED_INT, sans=["*.kernrift.test"])

# Permits kernrift.test, excludes bad.kernrift.test.
INTER_NC_EXCL = build("NCX Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                      nc=([DNS("kernrift.test")], [DNS("bad.kernrift.test")]))
LEAF_NC_EXCL = build("leaf", "NCX Intermediate", ED_LEAF, ED_INT,
                     sans=["x.bad.kernrift.test"])
LEAF_NC_EXCL_OK = build("leaf", "NCX Intermediate", ED_LEAF, ED_INT,
                        sans=["good.kernrift.test"])
# A wildcard against an EXCLUSION is not decidable by stripping it: `*.kernrift.test` can
# produce `bad.kernrift.test`, which is excluded, and `good.kernrift.test`, which is not.
LEAF_NC_EXCL_WILD = build("leaf", "NCX Intermediate", ED_LEAF, ED_INT,
                          sans=["*.kernrift.test"])

# iPAddress constraints: 10.0.0.0/8 permitted.
INTER_NC_IP = build("NCIP Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                    nc=([IPNET("10.0.0.0/8")], None))
LEAF_NC_IP_IN = build("leaf", "NCIP Intermediate", ED_LEAF, ED_INT,
                      sans=["www.kernrift.test"], ip_sans=["10.1.2.3"])
LEAF_NC_IP_OUT = build("leaf", "NCIP Intermediate", ED_LEAF, ED_INT,
                       sans=["www.kernrift.test"], ip_sans=["11.1.2.3"])

# A constraint on a name type this verifier does not evaluate. Refused rather than skipped:
# treating it as absent would widen the CA's authority, which is the opposite of what the
# extension says.
INTER_NC_EMAIL = build("NCE Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                       nc=([x509.RFC822Name("kernrift.test")], None))
LEAF_UNDER_NCE = build("leaf", "NCE Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"])

# Malformed shapes, hand-built because python-cryptography will not emit them.
#   empty:  NameConstraints ::= SEQUENCE {}  -- constrains nothing
#   minmax: a GeneralSubtree carrying `minimum`, which RFC 5280 forbids and DER forbids
#           encoding at all since it is a DEFAULT
NC_RAW_EMPTY = b"\x30\x00"
NC_RAW_MIN = (b"\x30\x16"
              b"\xa0\x14"
              b"\x30\x12"
              b"\x82\x0d" + b"kernrift.test" +
              b"\x80\x01\x01")
INTER_NC_EMPTY = build("NCM Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                       raw_nc=NC_RAW_EMPTY)
INTER_NC_MIN = build("NCM Intermediate", "Test Root", ED_INT, ED_ROOT, ca=True, pathlen=0,
                     raw_nc=NC_RAW_MIN)
LEAF_UNDER_NCM = build("leaf", "NCM Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"])

# nameConstraints belongs to CAs. A leaf carrying one is non-conforming, and now that the
# extension is recognised it would otherwise sail through the critical-extension gate and
# constrain nothing at all.
LEAF_NC_SELF = build("leaf", "Test Intermediate", ED_LEAF, ED_INT, sans=["www.kernrift.test"],
                     nc=([DNS("kernrift.test")], None))

# LAUNDERING, WHICH IS THE WHOLE POINT OF THE EXTENSION. A constrained intermediate signs an
# UNCONSTRAINED sub-CA, which signs a leaf outside the constraint. If constraints bound only
# the certificate directly beneath them, this chain would validate and the limit would be
# worth nothing.
INTER_NC_DEEP = build("NCD Intermediate", "Deep Root", ED_INT, ED_ROOT, ca=True, pathlen=1,
                      nc=([DNS("kernrift.test")], None))
SUBCA_UNDER_NC = build("Sub CA", "NCD Intermediate", ED_OTHER, ED_INT, ca=True, pathlen=0)
LEAF_LAUNDERED = build("leaf", "Sub CA", ED_LEAF, ED_OTHER, sans=["www.example.test"])
LEAF_DEEP_OK = build("leaf", "Sub CA", ED_LEAF, ED_OTHER, sans=["www.kernrift.test"])

# A ROOT may carry constraints too, and a trust store that ships one means it.
ROOT_NC = build("NC Root", "NC Root", ED_ROOT, ED_ROOT, ca=True, pathlen=1,
                nc=([DNS("kernrift.test")], None))
INTER_UNDER_NCROOT = build("Test Intermediate", "NC Root", ED_INT, ED_ROOT, ca=True, pathlen=0)

# name -> (chain, roots, host, now, expected)
CASES = [
    ("ok", [LEAF, INTER], [ROOT], b"www.kernrift.test", NOW, OK),
    # THE SERVER'S ORDER IS A HINT. RFC 8446 asks for leaf-first and permits it to be wrong,
    # so the path is built by matching issuer to subject, not by walking the list.
    ("ok_shuffled", [LEAF, ROOT, INTER], [ROOT], b"www.kernrift.test", NOW, OK),
    # An extra certificate that belongs to nothing must not disturb the search.
    ("ok_extra", [LEAF, OTHER_ROOT, INTER], [ROOT], b"www.kernrift.test", NOW, OK),
    ("ok_rsa_leaf", [LEAF_RSA, INTER], [ROOT], b"www.kernrift.test", NOW, OK),
    ("ok_ec_leaf", [LEAF_EC, INTER], [ROOT], b"www.kernrift.test", NOW, OK),
    # A LINK signed with RSA PKCS#1 v1.5, and one signed with ECDSA P-256.
    ("ok_rsa_link", [LEAF_UNDER_RSA, INTER_RSA], [ROOT], b"www.kernrift.test", NOW, OK),
    ("ok_ec_link", [LEAF_UNDER_EC, INTER_EC], [ROOT], b"www.kernrift.test", NOW, OK),
    # Trust ends at a root we hold, even when the peer sends one we do not.
    ("untrusted_root", [LEAF, INTER], [OTHER_ROOT], b"www.kernrift.test", NOW, NO_PATH),
    ("missing_inter", [LEAF], [ROOT], b"www.kernrift.test", NOW, NO_PATH),
    ("empty", [], [ROOT], b"www.kernrift.test", NOW, NO_PATH),
    ("expired", [LEAF_EXPIRED, INTER], [ROOT], b"www.kernrift.test", NOW, EXPIRED),
    ("not_yet", [LEAF_FUTURE, INTER], [ROOT], b"www.kernrift.test", NOW, EXPIRED),
    ("name_mismatch", [LEAF_OTHERNAME, INTER], [ROOT], b"www.kernrift.test", NOW, NAME),
    ("no_clock", [LEAF, INTER], [ROOT], b"www.kernrift.test", 0, NO_CLOCK),
    ("issuer_not_ca", [LEAF, INTER_NOTCA], [ROOT], b"www.kernrift.test", NOW, NOT_CA),
    ("issuer_no_certsign", [LEAF, INTER_NOSIGN], [ROOT], b"www.kernrift.test", NOW, NOT_CA),
    ("critical_ext", [LEAF_CRIT, INTER], [ROOT], b"www.kernrift.test", NOW, CRITICAL),
    # Same subject, different key: the names line up and the signature does not.
    ("impostor_inter", [LEAF, INTER_IMPOSTOR], [ROOT], b"www.kernrift.test", NOW, NO_PATH),
    # A root whose pathLenConstraint is 0 cannot have an intermediate beneath it.
    ("pathlen", [LEAF, INTER_TIGHT], [ROOT_P0], b"www.kernrift.test", NOW, TOO_LONG),
    # One forged link each, everything else genuine.
    ("forged_leaf_link", [LEAF_FORGED, INTER], [ROOT], b"www.kernrift.test", NOW, NO_PATH),
    ("ok_direct", [LEAF_DIRECT], [ROOT], b"www.kernrift.test", NOW, OK),
    ("forged_direct", [LEAF_DIRECT_FORGED], [ROOT], b"www.kernrift.test", NOW, NO_PATH),
    # The issuer-side date and criticality checks, which no leaf vector reaches.
    ("inter_expired", [LEAF, INTER_EXPIRED], [ROOT], b"www.kernrift.test", NOW, EXPIRED),
    ("inter_critical", [LEAF, INTER_CRIT], [ROOT], b"www.kernrift.test", NOW, CRITICAL),
    # One forged link each, on the RSA and ECDSA branches.
    ("forged_rsa_link", [LEAF_FORGED_RSA, INTER_RSA], [ROOT], b"www.kernrift.test", NOW, NO_PATH),
    ("forged_ec_link", [LEAF_FORGED_EC, INTER_EC], [ROOT], b"www.kernrift.test", NOW, NO_PATH),
    # Purpose, not just identity.
    ("leaf_eku_client", [LEAF_EKU_CLIENT, INTER], [ROOT], b"www.kernrift.test", NOW, EKU),
    ("leaf_eku_server", [LEAF_EKU_SERVER, INTER], [ROOT], b"www.kernrift.test", NOW, OK),
    ("leaf_no_digsig", [LEAF_NO_DIGSIG, INTER], [ROOT], b"www.kernrift.test", NOW, LEAF_USE),
    ("inter_eku_client", [LEAF, INTER_EKU_CLIENT], [ROOT], b"www.kernrift.test", NOW, EKU),

    # nameConstraints.
    ("nc_ok", [LEAF_NC_IN, INTER_NC], [ROOT], b"www.kernrift.test", NOW, OK),
    ("nc_not_permitted", [LEAF_NC_OUT, INTER_NC], [ROOT], b"www.example.test", NOW, NC_PERM),
    ("nc_suffix_trap", [LEAF_NC_SUFFIX, INTER_NC], [ROOT], b"wwwkernrift.test", NOW, NC_PERM),
    ("nc_wildcard_ok", [LEAF_NC_WILD, INTER_NC], [ROOT], b"www.kernrift.test", NOW, OK),
    ("nc_excluded", [LEAF_NC_EXCL, INTER_NC_EXCL], [ROOT], b"x.bad.kernrift.test", NOW, NC_EXCL),
    ("nc_excluded_sibling_ok", [LEAF_NC_EXCL_OK, INTER_NC_EXCL], [ROOT],
     b"good.kernrift.test", NOW, OK),
    ("nc_wildcard_vs_excluded", [LEAF_NC_EXCL_WILD, INTER_NC_EXCL], [ROOT],
     b"good.kernrift.test", NOW, NC_UNSUP),
    ("nc_ip_ok", [LEAF_NC_IP_IN, INTER_NC_IP], [ROOT], b"www.kernrift.test", NOW, OK),
    ("nc_ip_not_permitted", [LEAF_NC_IP_OUT, INTER_NC_IP], [ROOT], b"www.kernrift.test",
     NOW, NC_PERM),
    ("nc_unsupported_type", [LEAF_UNDER_NCE, INTER_NC_EMAIL], [ROOT], b"www.kernrift.test",
     NOW, NC_UNSUP),
    ("nc_empty", [LEAF_UNDER_NCM, INTER_NC_EMPTY], [ROOT], b"www.kernrift.test", NOW, NC_BAD),
    ("nc_minimum", [LEAF_UNDER_NCM, INTER_NC_MIN], [ROOT], b"www.kernrift.test", NOW, NC_BAD),
    ("nc_on_leaf", [LEAF_NC_SELF, INTER], [ROOT], b"www.kernrift.test", NOW, NC_BAD),
    # Constraints bind everything below, not just the next certificate down.
    ("nc_laundered", [LEAF_LAUNDERED, SUBCA_UNDER_NC, INTER_NC_DEEP], [ROOT_DEEP],
     b"www.example.test", NOW, NC_PERM),
    ("nc_deep_ok", [LEAF_DEEP_OK, SUBCA_UNDER_NC, INTER_NC_DEEP], [ROOT_DEEP],
     b"www.kernrift.test", NOW, OK),
    # And a root's own constraints are enforced.
    ("nc_root", [LEAF_OTHERNAME, INTER_UNDER_NCROOT], [ROOT_NC], b"other.test", NOW, NC_PERM),
]


BUNDLE_CASES = [
    ("bundle_ok", BUNDLE_OK, 8, "2"),
    ("bundle_badmagic", BUNDLE_BADMAGIC, 8, "0"),
    ("bundle_short", BUNDLE_SHORT, 8, "0"),
    ("bundle_trailer", BUNDLE_TRAILER, 8, "0"),
    ("bundle_lies", BUNDLE_LIES, 8, "0"),
    ("bundle_empty", BUNDLE_EMPTY, 8, "0"),
    # A store with more certificates than the table holds is refused, not truncated: reading
    # the first two of three would be trusting a store nobody assembled.
    ("bundle_overcap", BUNDLE_OK, 1, "0"),
    ("bundle_zerolen", BUNDLE_ZEROLEN, 8, "0"),
]

MSG_CASES = [
    ("msg_one", MSG_ONE, 8, "1"),
    ("msg_two", MSG_TWO, 8, "2"),
    ("msg_ctx", MSG_CTX, 8, "0"),
    ("msg_badext", MSG_BADEXT, 8, "0"),
    ("msg_overcap", MSG_TWO, 1, "0"),
]


def rows():
    out = [(nm, str(exp)) for nm, _, _, _, _, exp in CASES]
    out += [(nm, exp) for nm, _, _, exp in BUNDLE_CASES]
    out += [(nm, exp) for nm, _, _, exp in MSG_CASES]
    return out


def emit():
    a = []
    p = a.append
    p('''// tests/chaintest.kr — GENERATED by tools/gen_chaintest.py. Do not edit by hand.
//
// Every chain here is real: signed by python-cryptography with fixed keys, so a link that
// verifies does so because the arithmetic works, and a link that fails does so for the one
// reason its name gives. A "bad signature" made by flipping a byte would fail at the DER
// parse instead and would prove nothing about the verifier.
//
// The expected value is an ERROR CODE rather than a boolean, because a chain rejected for
// the wrong stated reason sends whoever reads the log to the wrong place.

fn chain_row(uint64 name, uint64 v) {
    puts("chain "); puts(name); puts(": "); print(v); nl()
}

fn cmd_chaintest() {
    u64[16] tbl
    u64[8] rtbl
''')
    for nm, chain, roots, host, now, _ in CASES:
        p('\n    // %s\n' % nm)
        for i, c in enumerate(chain):
            p('    uint64 %s_c%d = %s\n' % (nm, i, kr_lit(c)))
            p('    store64(tbl + %d, %s_c%d)\n' % (i * 16, nm, i))
            p('    store64(tbl + %d, %d)\n' % (i * 16 + 8, len(c)))
        for i, r in enumerate(roots):
            p('    uint64 %s_r%d = %s\n' % (nm, i, kr_lit(r)))
            p('    store64(rtbl + %d, %s_r%d)\n' % (i * 16, nm, i))
            p('    store64(rtbl + %d, %d)\n' % (i * 16 + 8, len(r)))
        p('    chain_row("%s", chain_verify(tbl, %d, rtbl, %d, %s, %d, %d))\n'
          % (nm, len(chain), len(roots), kr_lit(host), len(host), now))
    p("\n    // --- the trust store ------------------------------------------------\n")
    for nm, blob, cap, _ in BUNDLE_CASES:
        p("    uint64 %s_b = %s\n" % (nm, kr_lit(blob)))
        p('    chain_row("%s", ca_bundle_parse(%s_b, %d, rtbl, %d))\n'
          % (nm, nm, len(blob), cap))
    p("\n    // --- the Certificate message, which is where a chain reader goes wrong --\n")
    p("    // Every entry carries its own extensions field, and skipping it on any entry\n")
    p("    // makes the NEXT one parse as garbage -- invisible until there is a next one.\n")
    for nm, blob, cap, _ in MSG_CASES:
        p("    uint64 %s_m = %s\n" % (nm, kr_lit(blob)))
        p('    chain_row("%s", tls_cert_chain(%s_m, %d, tbl, %d))\n'
          % (nm, nm, len(blob), cap))
    p('\n    putsn("CHAINTEST DONE")\n}\n')
    return "".join(a)


def main():
    if "--emit" in sys.argv:
        sys.stdout.write(emit())
    elif "--ref" in sys.argv:
        for n, v in rows():
            print("chain %s: %s" % (n, v))
    else:
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
