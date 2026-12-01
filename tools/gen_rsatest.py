#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""gen_rsatest.py — generate tests/rsatest.kr and the reference values for crypto/bignum.kr and
crypto/rsa.kr.

TWO LAYERS, ANCHORED SEPARATELY.

  * THE ARITHMETIC against Python's own `pow(base, e, n)`. Montgomery multiplication is the
    kind of code that is either exactly right or produces numbers with no visible structure,
    so there is nothing to eyeball -- and a missing domain transform is wrong by a factor of
    R every time, which reads as a stable bug rather than an intermittent one. The vectors
    include a modulus whose top limb is 1 (so R is barely larger than n), one whose low limb
    is 0xFFFFFFFF (so the n0inv Newton iteration has to be right), and an exponent of 3 as
    well as 65537.

  * THE SIGNATURES against python-cryptography, which produces real RSASSA-PSS with a random
    salt -- so the value being checked is not one this tree could have computed. Alongside
    them, eight ways to be wrong, each breaking one rule of RFC 8017 s9.1.2: the trailer, the
    top bit, the padding, the 0x01, the salt, the hash, the length, and the exponent.

  --emit   write the KernRift test to stdout
  --ref    write `rsa <name>: <value>` reference lines to stdout
"""
import hashlib
import sys

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa

# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# A fixed key, so this is a vector. Generating one per run is what made the certificate
# tests disagree with themselves.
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
KEY = serialization.load_pem_private_key(RSA_PEM, password=None)
PUB = KEY.public_key()
N = PUB.public_numbers().n
E = PUB.public_numbers().e
NBYTES = N.bit_length() // 8 + (1 if N.bit_length() % 8 else 0)

MSG = b"the CertificateVerify structure would go here"

# TWO Montgomery pairs, because CIOS has two ways of ending up too large and they are
# different branches. Both were found by searching the model rather than guessed -- n - 1
# squared reaches neither.
#
#   the first overflows into the extra word, so the branch that tests that word must subtract
#   the second lands at or above n with the extra word ZERO, so only the COMPARISON can
MONT_N = (1 << 96) - 17
MONT_A = 0xe23e13b106baaf4552f113b1
MONT_B = 0xf37165a9b03e5deaad573151
MONT2_N = (1 << 80) - 1
MONT2_A = 0x88f24aac1de80bb0e182
MONT2_B = 0x70bb051608bdd27afa65


def be(x, n):
    return x.to_bytes(n, "big")


# --- arithmetic vectors -------------------------------------------------------------
#
# Each modulus is chosen for a way the arithmetic can be wrong:
#   small       a value that fits in two limbs, where an error is still visible by eye
#   lowff       low limb 0xFFFFFFFF, which the n0inv Newton iteration must handle
#   toponebit   top limb exactly 1, so R is barely above n and the conditional subtraction
#               at the end of CIOS decides the answer
#   real        the 2048-bit modulus above, with e = 65537 and e = 3
MODEXP = [
    ("small", 0xFFFFFFFB, 0x12345678, 65537, 8),
    # 2^96 - 1: every limb 0xFFFFFFFF, and odd. The first version of this line computed
    # 2^96 - 2 by accident, which Montgomery cannot use at all -- the guest refused it and
    # was right to.
    ("lowff", (1 << 96) - 1, 0xDEADBEEFCAFE, 3, 16),
    ("toponebit", (1 << 64) + 1, 0xFEDCBA9876543210, 65537, 12),
    ("real65537", N, int.from_bytes(hashlib.sha256(b"base").digest(), "big"), 65537, NBYTES),
    ("real3", N, int.from_bytes(hashlib.sha256(b"other").digest(), "big"), 3, NBYTES),
]


def rows():
    out = []
    for name, n, base, e, nb in MODEXP:
        # Python's pow is the reference: a completely different algorithm reaching the same
        # number, which is what makes agreement mean something.
        out.append(("exp_" + name, be(pow(base % n, e, n), nb).hex()))
    out.append(("n0inv", "%08x" % ((-pow(N & 0xFFFFFFFF, -1, 1 << 32)) % (1 << 32))))
    out.append(("rr", be(pow(2, 2 * 32 * ((NBYTES + 3) // 4), N), NBYTES).hex()))

    # MGF1 against a direct construction, including a length that is not a multiple of the
    # hash size -- where a counter that does not advance is invisible.
    seed = bytes(range(32))
    for ln in (32, 48, 100):
        mask = b""
        c = 0
        while len(mask) < ln:
            mask += hashlib.sha256(seed + c.to_bytes(4, "big")).digest()
            c += 1
        out.append(("mgf1_%d" % ln, mask[:ln].hex()))

    # Montgomery multiplication on its own, with a pair FOUND BY SEARCH: the raw CIOS result
    # for these operands overflows into the extra word, so the final conditional subtraction
    # is the only thing that makes the answer right. n - 1 squared does not reach it -- the
    # first version of this vector used that and the mutant survived.
    mn = MONT_N
    ml = 3
    R = 1 << (32 * ml)
    out.append(("mont", be((MONT_A * MONT_B * pow(R, -1, mn)) % mn, 12).hex()))
    out.append(("mont2", be((MONT2_A * MONT2_B * pow(R, -1, MONT2_N)) % MONT2_N, 12).hex()))
    # And an even modulus, which Montgomery cannot use at all: a refusal, not a number.
    out.append(("exp_even", "0"))
    # bn_to_bytes must refuse to drop a high limb rather than truncate silently.
    out.append(("trunc", "0"))
    out.append(("key_nlen", str(NBYTES)))
    out.append(("key_e", be(E, 3).hex()))
    out.append(("verify", "1"))
    out.append(("verify2", "1"))
    # A valid signature whose mask has its top bit set: it verifies only if the leftmost bit
    # of DB is cleared after unmasking.
    out.append(("verify_masktop", "1"))
    for nm in ["tamper", "trailer", "topbit", "pad", "onebyte", "salt", "hash",
               "shortsig", "longsig", "wrongkey", "e_even", "e_one", "n_even",
               "key_extra", "key_nonmin", "key_even_n", "key_even_e", "key_e1",
               "key_nosign", "key_topclear", "key_e_nonmin", "key_e_neg", "sig_plus_n"]:
        out.append(("bad_" + nm, "0"))
    # PKCS#1 v1.5, the scheme certificates are signed with.
    out.append(("v15", "1"))
    out.append(("v15b", "1"))
    for nm in ["v15_tamper", "v15_hash", "v15_lead", "v15_type", "v15_psbyte", "v15_sep",
               "v15_shortps", "v15_nonull", "v15_oid", "v15_is_pss", "pss_is_v15",
               "v15_shortsig", "v15_longsig"]:
        out.append(("bad_" + nm, "0"))
    return out


def sign(msg):
    """A real RSASSA-PSS signature with a hLen salt, which is what TLS 1.3 requires."""
    return KEY.sign(msg, padding.PSS(mgf=padding.MGF1(hashes.SHA256()),
                                     salt_length=32), hashes.SHA256())


SIG = sign(MSG)
MSG2 = b"a second message, so one signature is not a coincidence"
SIG2 = sign(MSG2)

# Forgeries. Each is built by recovering EM, breaking exactly one rule, and re-encrypting
# with the PRIVATE key -- so the arithmetic still checks out and only the encoding is wrong.
# Tampering with the signature bytes directly would fail at a different step and prove
# nothing about the encoding checks.
D = KEY.private_numbers().d


def em_of(sig):
    return be(pow(int.from_bytes(sig, "big"), E, N), NBYTES)


def resign(em):
    return be(pow(int.from_bytes(em, "big"), D, N), NBYTES)


_em = bytearray(em_of(SIG))
_em[-1] = 0xBD
BAD_TRAILER = resign(bytes(_em))

# THE TOP-BIT FORGERY MUST STILL BE BELOW THE MODULUS, or it cannot be recovered: s^e mod n
# gives EM mod n, so an EM above n comes back as something else entirely and the row tests
# nothing. The first version ignored that and the mutant survived. So: search messages until
# one whose encoded message stays below n with its top bit set.
def masktop_message():
    """A message whose PSS dbMask has its top bit SET.

    RFC 8017 s9.1.2 step 9 clears the leftmost bit of DB after unmasking, and whether that
    matters depends on the mask: if the mask's top bit is zero the clearing is invisible, and
    a valid signature verifies either way. Half of messages, so the row has to pick one --
    the first version did not and the mutant survived.
    """
    i = 0
    while i < 8000:
        m = b"masktop probe %d" % i
        em = em_of(sign(m))
        dblen = NBYTES - 32 - 1
        h = em[dblen:dblen + 32]
        mask = hashlib.sha256(h + (0).to_bytes(4, "big")).digest()
        if mask[0] & 0x80:
            return m, sign(m)
        i += 1
    raise SystemExit("no message produced a mask with its top bit set")


def topbit_forgery():
    i = 0
    while i < 4000:
        m = b"topbit probe %d" % i
        em = bytearray(em_of(sign(m)))
        em[0] |= 0x80
        if int.from_bytes(em, "big") < N:
            return m, resign(bytes(em))
        i += 1
    raise SystemExit("no message produced a top-bit EM below the modulus")


TOPBIT_MSG, BAD_TOPBIT = topbit_forgery()
MASKTOP_MSG, MASKTOP_SIG = masktop_message()

# A non-zero byte inside PS. Recovering DB, changing it and re-masking keeps H intact, so
# only the padding check can see it.
def rebuild(dbmut):
    em = bytearray(em_of(SIG))
    dblen = NBYTES - 32 - 1
    h = bytes(em[dblen:dblen + 32])
    mask = b""
    c = 0
    while len(mask) < dblen:
        mask += hashlib.sha256(h + c.to_bytes(4, "big")).digest()
        c += 1
    db = bytearray(bytes(a ^ b for a, b in zip(em[:dblen], mask[:dblen])))
    db[0] &= 0x7F
    dbmut(db)
    remask = bytes(a ^ b for a, b in zip(db, mask[:dblen]))
    out = bytearray(remask + h + b"\xbc")
    out[0] &= 0x7F
    return resign(bytes(out))


BAD_PAD = rebuild(lambda db: db.__setitem__(3, 0x01))
BAD_ONEBYTE = rebuild(lambda db: db.__setitem__(len(db) - 33, 0x02))
BAD_SALT = rebuild(lambda db: db.__setitem__(len(db) - 1, db[len(db) - 1] ^ 1))

# A signature over a different message: everything is well formed and H' will not match.
BAD_HASH = SIG2

# A signature whose leading byte is zero, so dropping it leaves THE SAME INTEGER in 255
# bytes. Only the length rule can refuse that -- and the first version of this row used an
# arbitrary truncation, which fails the arithmetic instead and let the mutant live.
def leading_zero_sig():
    i = 0
    while i < 8000:
        m = b"short probe %d" % i
        sg = sign(m)
        if sg[0] == 0:
            return m, sg
        i += 1
    raise SystemExit("no signature began with a zero byte")


SHORT_MSG, SHORT_FULL = leading_zero_sig()
SHORT_SIG = SHORT_FULL[1:]
LONG_SIG = b"\x00" + SIG

# A second key, for "the right signature under the wrong modulus".
OTHER = rsa.generate_private_key(public_exponent=65537, key_size=2048)
OTHER_N = be(OTHER.public_key().public_numbers().n, 256)



# --- PKCS#1 v1.5, RFC 8017 s8.2 -------------------------------------------------------
#
# The certificate half of the web PKI is signed with sha256WithRSAEncryption, which is v1.5.
# TLS 1.3 bans v1.5 in CertificateVerify and that is a different signature entirely, so both
# schemes have to exist here and NEITHER may accept the other's signatures -- one of the rows
# below feeds each verifier the other's output.
#
# THE FORGERIES ARE THE POINT. Bleichenbacher's 2006 attack was not against the arithmetic:
# it was against verifiers that PARSE the encoded message. With a small exponent, an attacker
# who can get the parser to tolerate a short PS, or bytes after the DigestInfo, or a sloppy
# length, can build a perfect cube whose front looks correct. Every forgery here is therefore
# re-signed with the private key so the modular arithmetic checks out exactly, and only the
# encoding is wrong -- which is the only shape of input that can tell a verifier that BUILDS
# the expected encoding from one that reads what it was sent.
DI_SHA256 = bytes.fromhex("3031300d060960864801650304020105000420")


def v15_em(msg, ps_len=None, ps_byte=0xFF, lead=b"\x00\x01", sep=0x00,
           digestinfo=None, tail=b""):
    """Assemble a v1.5 encoded message, with every field an argument so a forgery can break
    exactly one of them."""
    di = DI_SHA256 if digestinfo is None else digestinfo
    body = di + hashlib.sha256(msg).digest() + tail
    if ps_len is None:
        ps_len = NBYTES - len(lead) - 1 - len(body)
    return lead + bytes([ps_byte]) * ps_len + bytes([sep]) + body


def v15_sign(msg):
    """A real RSASSA-PKCS1-v1_5 signature from python-cryptography."""
    return KEY.sign(msg, padding.PKCS1v15(), hashes.SHA256())


V15_SIG = v15_sign(MSG)
V15_SIG2 = v15_sign(MSG2)

# Each forgery breaks ONE rule and is re-signed, so the arithmetic is right either way.
# THE SAME TRICK FOR v1.5, and for the same reason: an arbitrary truncation fails the
# arithmetic and proves nothing about the length rule. A signature whose leading byte is zero
# is the SAME INTEGER in 255 bytes, so only `siglen != nlen` can refuse it -- and without
# that row the length check survived mutation.
def v15_leading_zero_sig():
    i = 0
    while i < 8000:
        m = b"v15 short probe %d" % i
        sg = v15_sign(m)
        if sg[0] == 0:
            return m, sg
        i += 1
    raise SystemExit("no v1.5 signature began with a zero byte")


V15_SHORT_MSG, V15_SHORT_FULL = v15_leading_zero_sig()
V15_SHORT_SIG = V15_SHORT_FULL[1:]
V15_LONG_SIG = b"\x00" + V15_SIG

V15_BAD_LEAD = resign(v15_em(MSG, lead=b"\x01\x01"))          # no leading zero
V15_BAD_TYPE = resign(v15_em(MSG, lead=b"\x00\x02"))          # block type 2, not 1
V15_BAD_PSBYTE = resign(bytes(bytearray(v15_em(MSG))[:5] + bytearray([0xFE]) +
                              bytearray(v15_em(MSG))[6:]))      # one PS byte is not 0xFF
V15_BAD_SEP = resign(v15_em(MSG, sep=0x01))                     # no 0x00 before DigestInfo
# THE BLEICHENBACHER SHAPE: PS cut short and the slack moved to the END, after the hash.
# A verifier that walks forward to the DigestInfo and stops accepts this; one that builds the
# whole expected block and compares cannot.
V15_BAD_SHORTPS = resign(v15_em(MSG, ps_len=8, tail=b"\x00" * (NBYTES - 8 - 3 - 19 - 32)))
# The RFC 4055 form, with the NULL parameters absent. A legal encoding of the same intent for
# some algorithms, and NOT the one RFC 8017 specifies -- accepting both would mean two
# encodings verify, which is the ambiguity the whole comparison design exists to remove.
V15_BAD_NONULL = resign(v15_em(MSG, digestinfo=bytes.fromhex("302f300b06096086480165030402010420")))
# The SHA-1 OID with a SHA-256 hash: the digest is right and the algorithm it claims is not.
V15_BAD_OID = resign(v15_em(MSG, digestinfo=bytes.fromhex("3031300d060960864801650304020205000420")))

def kr_lit(b):
    return '"' + "".join("\\x%02x" % c for c in b) + '"'


def emit():
    a = []
    p = a.append
    p('''// tests/rsatest.kr — GENERATED by tools/gen_rsatest.py. Do not edit by hand.
//
// NO EXPECTED VALUE LIVES HERE. The arithmetic is compared against Python's `pow(b, e, n)`
// -- a different algorithm reaching the same number -- and the signatures are real
// RSASSA-PSS made by python-cryptography with a random salt, so the value being checked is
// not one this tree could have computed.
//
// THE FORGERIES ARE RE-SIGNED, not corrupted. Each one recovers the encoded message, breaks
// exactly one rule of RFC 8017 s9.1.2, and encrypts it again with the private key -- so the
// modular arithmetic still checks out and the ONLY thing wrong is the encoding. Flipping a
// bit in the signature instead would fail at the first step and prove nothing about the
// checks that follow it.

fn rsa_hexrow(uint64 name, uint64 p, uint64 n) {
    puts("rsa "); puts(name); puts(": ")
    uint64 i = 0
    while i < n { put_hex2(load8(p + i)); i = i + 1 }
    nl()
}

fn rsa_numrow(uint64 name, uint64 v) {
    puts("rsa "); puts(name); puts(": "); print(v); nl()
}

// One arena, named offsets -- see the note in crypto/rsa.kr about the static table.
const u64 RT_N = 0
const u64 RT_B = 1024
const u64 RT_O = 2048
const u64 RT_1 = 3072
const u64 RT_2 = 4096
const u64 RT_S = 5120
const u64 RT_OUT = 6160
// The mask shares the output buffer: they are never live at the same time.
static u8[6672] rt_arena

fn rt_exp(uint64 name, uint64 nb, uint64 nlen, uint64 bb, uint64 blen,
          uint64 eb, uint64 elen) {
    uint64 limbs = (nlen + 3) / 4
    bn_from_bytes(rt_arena + RT_N, limbs, nb, nlen)
    bn_from_bytes(rt_arena + RT_B, limbs, bb, blen)
    if bn_modexp(rt_arena + RT_O, rt_arena + RT_B, rt_arena + RT_N, limbs, eb, elen, rt_arena + RT_1, rt_arena + RT_2, rt_arena + RT_S) == 0 {
        rsa_numrow(name, 0)
        return
    }
    bn_to_bytes(rt_arena + RT_OUT, nlen, rt_arena + RT_O, limbs)
    rsa_hexrow(name, rt_arena + RT_OUT, nlen)
}

fn cmd_rsatest() {
''')

    for name, n, base, e, nb in MODEXP:
        elen = (e.bit_length() + 7) // 8
        blen = (base.bit_length() + 7) // 8
        p('    uint64 EN_%s = %s\n' % (name.upper(), kr_lit(be(n, nb))))
        p('    uint64 EB_%s = %s\n' % (name.upper(), kr_lit(be(base, blen))))
        p('    uint64 EE_%s = %s\n' % (name.upper(), kr_lit(be(e, elen))))
        p('    uint64 NM_%s = "exp_%s"\n' % (name.upper(), name))
        p('    rt_exp(NM_%s, EN_%s, %d, EB_%s, %d, EE_%s, %d)\n'
          % (name.upper(), name.upper(), nb, name.upper(), blen, name.upper(), elen))

    nlimbs = (NBYTES + 3) // 4
    p('''
    // n0inv and R^2, the two Montgomery constants. Wrong values here produce numbers with
    // no structure at all, so they are checked directly rather than only through a result.
    uint64 NREAL = %s
    bn_from_bytes(rt_arena + RT_N, %d, NREAL, %d)
    puts("rsa n0inv: "); put_hex2((bn_n0inv(load64(rt_arena + RT_N)) >> 24) & 0xFF)
    put_hex2((bn_n0inv(load64(rt_arena + RT_N)) >> 16) & 0xFF)
    put_hex2((bn_n0inv(load64(rt_arena + RT_N)) >> 8) & 0xFF)
    put_hex2(bn_n0inv(load64(rt_arena + RT_N)) & 0xFF)
    nl()
    bn_mont_rr(rt_arena + RT_O, rt_arena + RT_N, %d)
    bn_to_bytes(rt_arena + RT_OUT, %d, rt_arena + RT_O, %d)
    uint64 NM_RR = "rr"
    rsa_hexrow(NM_RR, rt_arena + RT_OUT, %d)

    // MGF1, including a length that is not a multiple of the hash size.
    uint64 SEED = %s
''' % (kr_lit(be(N, NBYTES)), nlimbs, NBYTES, nlimbs, NBYTES, nlimbs, NBYTES,
       kr_lit(bytes(range(32)))))
    for ln in (32, 48, 100):
        p('    rsa_mgf1(SEED, 32, rt_arena + RT_OUT, %d)\n' % ln)
        p('    uint64 NM_M%d = "mgf1_%d"\n' % (ln, ln))
        p('    rsa_hexrow(NM_M%d, rt_arena + RT_OUT, %d)\n' % (ln, ln))

    # the key, parsed out of a real SPKI
    spki = PUB.public_bytes(serialization.Encoding.DER,
                            serialization.PublicFormat.SubjectPublicKeyInfo)
    # the BIT STRING contents, i.e. the RSAPublicKey DER
    rsapub = PUB.public_bytes(serialization.Encoding.DER,
                              serialization.PublicFormat.PKCS1)
    p('''
    // --- Montgomery on its own, and two refusals in the arithmetic ---------------
    //
    // A PAIR FOUND BY SEARCH, not guessed: the raw CIOS product of these two operands
    // overflows into the extra word, so the final conditional subtraction is the only thing
    // that makes the answer right. The obvious choice -- n - 1 squared -- does not reach it,
    // and the mutant that drops the subtraction survived until this vector existed.
    uint64 MN = %s
    uint64 MA = %s
    uint64 MB = %s
    bn_from_bytes(rt_arena + RT_N, 3, MN, 12)
    bn_from_bytes(rt_arena + RT_B, 3, MA, 12)
    bn_from_bytes(rt_arena + RT_1, 3, MB, 12)
    bn_mont_mul(rt_arena + RT_O, rt_arena + RT_B, rt_arena + RT_1, rt_arena + RT_N,
                bn_n0inv(load64(rt_arena + RT_N)), 3, rt_arena + RT_S)
    bn_to_bytes(rt_arena + RT_OUT, 12, rt_arena + RT_O, 3)
    uint64 NM_MONT = "mont"
    rsa_hexrow(NM_MONT, rt_arena + RT_OUT, 12)

    // The second pair: the raw result is at or above n with the extra word ZERO, so only the
    // COMPARISON at the end of CIOS can bring it down. The pair above exercises the other
    // branch, the one that tests the extra word.
    uint64 M2N = %s
    uint64 M2A = %s
    uint64 M2B = %s
    bn_from_bytes(rt_arena + RT_N, 3, M2N, 12)
    bn_from_bytes(rt_arena + RT_B, 3, M2A, 12)
    bn_from_bytes(rt_arena + RT_1, 3, M2B, 12)
    bn_mont_mul(rt_arena + RT_O, rt_arena + RT_B, rt_arena + RT_1, rt_arena + RT_N,
                bn_n0inv(load64(rt_arena + RT_N)), 3, rt_arena + RT_S)
    bn_to_bytes(rt_arena + RT_OUT, 12, rt_arena + RT_O, 3)
    uint64 NM_MONT2 = "mont2"
    rsa_hexrow(NM_MONT2, rt_arena + RT_OUT, 12)

    // An even modulus: Montgomery has no inverse to work with, so this is a refusal.
    uint64 MEVEN = %s
    uint64 E3 = "\x03"
    bn_from_bytes(rt_arena + RT_N, 3, MEVEN, 12)
    bn_from_bytes(rt_arena + RT_B, 3, MA, 12)
    uint64 NM_EV = "exp_even"
    rsa_numrow(NM_EV, bn_modexp(rt_arena + RT_O, rt_arena + RT_B, rt_arena + RT_N, 3,
                                E3, 1, rt_arena + RT_1, rt_arena + RT_2, rt_arena + RT_S))

    // A value that does not fit the requested byte count must be refused, not truncated.
    // The high limb is set, so four bytes cannot hold it.
    bn_from_bytes(rt_arena + RT_O, 3, MN, 12)
    uint64 NM_TR = "trunc"
    rsa_numrow(NM_TR, bn_to_bytes(rt_arena + RT_OUT, 4, rt_arena + RT_O, 3))

    // --- the key, read out of a real RSAPublicKey -------------------------------
    uint64 PUBDER = %s
    u64[1] knp
    u64[1] knl
    u64[1] kep
    u64[1] kel
    uint64 pknp = knp
    uint64 pknl = knl
    uint64 pkep = kep
    uint64 pkel = kel
    uint64 NM_KL = "key_nlen"
    uint64 NM_KE = "key_e"
    if rsa_pubkey_parse(PUBDER, %d, pknp, pknl, pkep, pkel) == 0 {
        rsa_numrow(NM_KL, 0)
        rsa_numrow(NM_KE, 0)
    } else {
        rsa_numrow(NM_KL, load64(pknl))
        puts("rsa key_e: ")
        uint64 ei = 0
        while ei < load64(pkel) { put_hex2(load8(load64(pkep) + ei)); ei = ei + 1 }
        nl()
    }
''' % (kr_lit(be(MONT_N, 12)), kr_lit(be(MONT_A, 12)), kr_lit(be(MONT_B, 12)),
       kr_lit(be(MONT2_N, 12)), kr_lit(be(MONT2_A, 12)), kr_lit(be(MONT2_B, 12)),
       kr_lit(be(MONT_N - 1, 12)), kr_lit(rsapub), len(rsapub)))

    p('''
    // --- real signatures, and eight ways to be wrong ----------------------------
    uint64 KN = %s
    uint64 KE = %s
    uint64 MSG1 = %s
    uint64 MSG2 = %s
''' % (kr_lit(be(N, NBYTES)), kr_lit(be(E, 3)), kr_lit(MSG),
       kr_lit(b"a second message, so one signature is not a coincidence")))

    # EACH CASE CARRIES ITS OWN MESSAGE. Two of them have to: the top-bit forgery and the
    # short signature were both built over messages chosen by search, and verifying them
    # against a different message would fail for the wrong reason -- which is how both of
    # their mutants survived a run.
    msgs = {"MSG1": MSG, "MSG2": MSG2, "MSG3": TOPBIT_MSG, "MSG4": SHORT_MSG,
            "MSG5": MASKTOP_MSG, "MSG6": PLUSN_MSG, "MSG7": V15_SHORT_MSG}
    p('    uint64 MSG3 = %s\n' % kr_lit(TOPBIT_MSG))
    p('    uint64 MSG4 = %s\n' % kr_lit(SHORT_MSG))
    p('    uint64 MSG5 = %s\n' % kr_lit(MASKTOP_MSG))
    p('    uint64 MSG6 = %s\n' % kr_lit(PLUSN_MSG))
    p('    uint64 MSG7 = %s\n' % kr_lit(V15_SHORT_MSG))
    cases = [("verify", SIG, "MSG1"),
             ("verify2", SIG2, "MSG2"),
             ("bad_tamper", bytes(SIG[:-1] + bytes([SIG[-1] ^ 1])), "MSG1"),
             ("bad_trailer", BAD_TRAILER, "MSG1"),
             ("bad_topbit", BAD_TOPBIT, "MSG3"),
             ("bad_pad", BAD_PAD, "MSG1"),
             ("bad_onebyte", BAD_ONEBYTE, "MSG1"),
             ("bad_salt", BAD_SALT, "MSG1"),
             ("bad_hash", BAD_HASH, "MSG1"),
             ("bad_shortsig", SHORT_SIG, "MSG4"),
             ("bad_longsig", LONG_SIG, "MSG1"),
             ("verify_masktop", MASKTOP_SIG, "MSG5")]
    for i, (nm, sig, msg) in enumerate(cases):
        p('    uint64 SG%d = %s\n' % (i, kr_lit(sig)))
        p('    uint64 NS%d = "%s"\n' % (i, nm))
        p('    rsa_numrow(NS%d, rsa_pss_verify_sha256(KN, %d, KE, 3, %s, %d, SG%d, %d))\n'
          % (i, NBYTES, msg, len(msgs[msg]), i, len(sig)))

    p('''
    // --- PKCS#1 v1.5: the scheme CERTIFICATES are signed with -----------------------
    //
    // Every forgery below is RE-SIGNED, so the modular arithmetic is exactly right and the
    // only thing wrong is the encoding. That is the only input shape that can tell a
    // verifier which BUILDS the expected block from one which reads what it was sent --
    // and reading what you were sent is precisely how Bleichenbacher's 2006 forgeries got
    // in.
''')
    v15cases = [("v15", V15_SIG, "MSG1"),
                ("v15b", V15_SIG2, "MSG2"),
                ("bad_v15_tamper", bytes(V15_SIG[:-1] + bytes([V15_SIG[-1] ^ 1])), "MSG1"),
                ("bad_v15_hash", V15_SIG, "MSG2"),
                ("bad_v15_lead", V15_BAD_LEAD, "MSG1"),
                ("bad_v15_type", V15_BAD_TYPE, "MSG1"),
                ("bad_v15_psbyte", V15_BAD_PSBYTE, "MSG1"),
                ("bad_v15_sep", V15_BAD_SEP, "MSG1"),
                ("bad_v15_shortps", V15_BAD_SHORTPS, "MSG1"),
                ("bad_v15_nonull", V15_BAD_NONULL, "MSG1"),
                ("bad_v15_oid", V15_BAD_OID, "MSG1"),
                # The SAME integer in 255 bytes, and in 257. Only the length rule objects.
                ("bad_v15_shortsig", V15_SHORT_SIG, "MSG7"),
                ("bad_v15_longsig", V15_LONG_SIG, "MSG1")]
    for i, (nm, sig, msg) in enumerate(v15cases):
        p('    uint64 VG%d = %s\n' % (i, kr_lit(sig)))
        p('    uint64 VN%d = "%s"\n' % (i, nm))
        p('    rsa_numrow(VN%d, rsa_pkcs1_verify_sha256(KN, %d, KE, 3, %s, %d, VG%d, %d))\n'
          % (i, NBYTES, msg, len(msgs[msg]), i, len(sig)))

    p('''
    // NEITHER SCHEME MAY ACCEPT THE OTHER'S SIGNATURES. Both are RSA over the same key and
    // the same hash, both fill the modulus, and neither length nor arithmetic separates
    // them -- only the encoding does. A verifier that accepted both would let a peer pick
    // which rules apply to it.
    uint64 NM_V15PSS = "bad_v15_is_pss"
    uint64 NM_PSSV15 = "bad_pss_is_v15"
    rsa_numrow(NM_V15PSS, rsa_pkcs1_verify_sha256(KN, %d, KE, 3, MSG1, %d, SG0, %d))
    rsa_numrow(NM_PSSV15, rsa_pss_verify_sha256(KN, %d, KE, 3, MSG1, %d, VG0, %d))
''' % (NBYTES, len(MSG), len(SIG), NBYTES, len(MSG), len(V15_SIG)))

    p('''
    // The right signature under a DIFFERENT modulus. Well formed, correct length, and it
    // decrypts to noise -- which is what a pin exists to make irrelevant and what a
    // verifier must still refuse on its own.
    uint64 OTHERN = %s
    uint64 NM_WK = "bad_wrongkey"
    rsa_numrow(NM_WK, rsa_pss_verify_sha256(OTHERN, 256, KE, 3, MSG1, %d, SG0, %d))

    // Exponents and moduli that cannot be a key.
    uint64 E_EVEN = "\\x01\\x00\\x02"
    uint64 NM_EE = "bad_e_even"
    rsa_numrow(NM_EE, rsa_pss_verify_sha256(KN, %d, E_EVEN, 3, MSG1, %d, SG0, %d))
    uint64 E_ONE = "\\x01"
    uint64 NM_E1 = "bad_e_one"
    rsa_numrow(NM_E1, rsa_pss_verify_sha256(KN, %d, E_ONE, 1, MSG1, %d, SG0, %d))
    uint64 NEVEN = %s
    uint64 NM_NE = "bad_n_even"
    rsa_numrow(NM_NE, rsa_pss_verify_sha256(NEVEN, %d, KE, 3, MSG1, %d, SG0, %d))
''' % (kr_lit(OTHER_N), len(MSG), len(SIG), NBYTES, len(MSG), len(SIG),
       NBYTES, len(MSG), len(SIG), kr_lit(be(N - 1, NBYTES)), NBYTES, len(MSG), len(SIG)))

    # key parsing refusals
    extra = rsapub[:-0] # placeholder replaced below
    import struct  # noqa: F401
    # RSAPublicKey with a third INTEGER appended
    body = rsapub[rsapub[1] == 0x82 and 4 or 3:]
    p('''
    // A key structure with a third integer, and one whose modulus keeps a leading zero it
    // does not need. Both parse as DER and neither is an RSAPublicKey.
    uint64 KEXTRA = %s
    uint64 NM_KX = "bad_key_extra"
    rsa_numrow(NM_KX, rsa_pubkey_parse(KEXTRA, %d, pknp, pknl, pkep, pkel))
    uint64 KNONMIN = %s
    uint64 NM_KN = "bad_key_nonmin"
    rsa_numrow(NM_KN, rsa_pubkey_parse(KNONMIN, %d, pknp, pknl, pkep, pkel))

    // Four key structures that parse as DER and cannot be keys.
    uint64 KEVN = %s
    uint64 NM_KEVN = "bad_key_even_n"
    rsa_numrow(NM_KEVN, rsa_pubkey_parse(KEVN, %d, pknp, pknl, pkep, pkel))
    uint64 KEVE = %s
    uint64 NM_KEVE = "bad_key_even_e"
    rsa_numrow(NM_KEVE, rsa_pubkey_parse(KEVE, %d, pknp, pknl, pkep, pkel))
    uint64 KE1 = %s
    uint64 NM_KE1 = "bad_key_e1"
    rsa_numrow(NM_KE1, rsa_pubkey_parse(KE1, %d, pknp, pknl, pkep, pkel))
    uint64 KNS = %s
    uint64 NM_KNS = "bad_key_nosign"
    rsa_numrow(NM_KNS, rsa_pubkey_parse(KNS, %d, pknp, pknl, pkep, pkel))

    // Three the parser used to take. The first is refused for its SHAPE -- a modulus whose
    // top bit is clear is not the size it claims, and the PSS verifier assumes it is. The
    // other two are the exponent held to the same encoding rules as the modulus: one number,
    // one encoding, or a key has as many identities as it has spellings.
    uint64 KTC = %s
    uint64 NM_KTC = "bad_key_topclear"
    rsa_numrow(NM_KTC, rsa_pubkey_parse(KTC, %d, pknp, pknl, pkep, pkel))
    uint64 KEN = %s
    uint64 NM_KEN = "bad_key_e_nonmin"
    rsa_numrow(NM_KEN, rsa_pubkey_parse(KEN, %d, pknp, pknl, pkep, pkel))
    uint64 KENG = %s
    uint64 NM_KENG = "bad_key_e_neg"
    rsa_numrow(NM_KENG, rsa_pubkey_parse(KENG, %d, pknp, pknl, pkep, pkel))

    // A signature whose integer is n larger than the real one: the same residue, a different
    // number, and RFC 8017 s8.1.2 says a signature must be below the modulus.
    uint64 SPN = %s
    uint64 NM_SPN = "bad_sig_plus_n"
    rsa_numrow(NM_SPN, rsa_pss_verify_sha256(KN, %d, KE, 3, MSG6, %d, SPN, %d))

    putsn("RSATEST DONE")
}
''' % (kr_lit(key_extra()), len(key_extra()),
       kr_lit(key_nonmin()), len(key_nonmin()),
       kr_lit(key_even_n()), len(key_even_n()),
       kr_lit(key_even_e()), len(key_even_e()),
       kr_lit(key_e1()), len(key_e1()),
       kr_lit(key_nosign()), len(key_nosign()),
       kr_lit(key_topclear()), len(key_topclear()),
       kr_lit(key_e_nonmin()), len(key_e_nonmin()),
       kr_lit(key_e_neg()), len(key_e_neg()),
       kr_lit(PLUSN_SIG), NBYTES, len(PLUSN_MSG), len(PLUSN_SIG)))
    return "".join(a)


def der_tlv(tag, body):
    n = len(body)
    if n < 0x80:
        return bytes([tag, n]) + body
    if n < 0x100:
        return bytes([tag, 0x81, n]) + body
    return bytes([tag, 0x82, n >> 8, n & 0xFF]) + body


def key_extra():
    """RSAPublicKey with a third INTEGER: two fields is the whole structure."""
    n = der_tlv(0x02, b"\x00" + be(N, NBYTES))
    e = der_tlv(0x02, be(E, 3))
    extra = der_tlv(0x02, b"\x07")
    return der_tlv(0x30, n + e + extra)


def key_nonmin():
    """A modulus with a leading zero in front of a byte whose top bit is CLEAR.

    DER requires the minimal encoding, so that zero is not a sign byte -- it is a second way
    to write the same number, and accepting it means two encodings of one key.
    """
    # Shifted until the top BIT is clear, not merely the top byte reduced. The first
    # version shifted by 8, which left the high bit set -- so the leading zero was required
    # and the encoding was minimal after all. The guest accepted it, correctly.
    small = N
    while small >> (small.bit_length() - 1) and (small >> (((small.bit_length() + 7) // 8 - 1) * 8)) & 0x80:
        small >>= 1
    nb2 = (small.bit_length() + 7) // 8
    n = der_tlv(0x02, b"\x00" + be(small, nb2))
    e = der_tlv(0x02, be(E, 3))
    return der_tlv(0x30, n + e)


def sig_plus_n():
    """A signature plus the modulus: the same residue, a larger integer, the same length.

    SEARCHED, not taken from the first signature to hand. s + n fits in the modulus length
    only when s < 2^k - n, which is about a third of signatures for this key -- and when it
    does not fit, the row has to fall back to something the arithmetic refuses for a
    different reason, which is how this mutant survived a run.
    """
    i = 0
    while i < 8000:
        m = b"plusn probe %d" % i
        sg = sign(m)
        v = int.from_bytes(sg, "big") + N
        if v.bit_length() <= NBYTES * 8:
            return m, be(v, NBYTES)
        i += 1
    raise SystemExit("no signature left room for s + n")


def key_even_n():
    """A key whose modulus is even: not a product of two odd primes, and Montgomery cannot
    reduce modulo it at all."""
    n = der_tlv(0x02, b"\x00" + be(N - 1, NBYTES))
    return der_tlv(0x30, n + der_tlv(0x02, be(E, 3)))


def key_even_e():
    """An even public exponent, which has no inverse modulo phi(n)."""
    n = der_tlv(0x02, b"\x00" + be(N, NBYTES))
    return der_tlv(0x30, n + der_tlv(0x02, be(65538, 3)))


def key_e1():
    """e = 1: the identity, so the signature would be the encoded message in clear."""
    n = der_tlv(0x02, b"\x00" + be(N, NBYTES))
    return der_tlv(0x30, n + der_tlv(0x02, b"\x01"))


def key_nosign():
    """A modulus whose top bit is set and which has NO leading zero, so as a DER INTEGER it
    is negative. Minimal encoding is not optional: the same bytes must mean one number."""
    n = der_tlv(0x02, be(N, NBYTES))
    return der_tlv(0x30, n + der_tlv(0x02, be(E, 3)))


def key_topclear():
    """A modulus whose top BIT is clear, encoded minimally -- so it is valid DER.

    This one is refused for what it IS, not how it is written. A k-bit RSA modulus is the
    product of two primes that each have their own top bit set, so bit k-1 is set by
    construction and the top byte's bit 7 is set. A modulus without it is not 8*nlen bits,
    and the PSS verifier takes emLen = nlen and clears exactly ONE leftmost bit of maskedDB
    where RFC 8017 would derive emBits from the real length and clear more. The choice is a
    second arithmetic path no real key would exercise, or requiring the shape the code
    already assumes. It requires it, and this row is the proof it fails closed.
    """
    small = N >> 1
    while (small >> ((small.bit_length() + 7) // 8 - 1) * 8) & 0x80:
        small >>= 1
    small |= 1                                    # odd, so the parity check is not what fires
    nb2 = (small.bit_length() + 7) // 8
    return der_tlv(0x30, der_tlv(0x02, be(small, nb2)) + der_tlv(0x02, be(E, 3)))


def key_e_nonmin():
    """e = 65537 with a leading zero it does not need: 00 01 00 01.

    The exponent branch used to strip a leading zero without asking whether one was
    required, so this and the honest 01 00 01 were two encodings of one key.
    """
    n = der_tlv(0x02, b"\x00" + be(N, NBYTES))
    return der_tlv(0x30, n + der_tlv(0x02, b"\x00" + be(E, 3)))


def key_e_neg():
    """An exponent whose top bit is set with no leading zero, so as a DER INTEGER it is
    negative. It is odd and above 3, so only the sign rule can refuse it."""
    n = der_tlv(0x02, b"\x00" + be(N, NBYTES))
    return der_tlv(0x30, n + der_tlv(0x02, b"\x83"))


# After the definitions, because these run a search each and Python needs the function first.
PLUSN_MSG, PLUSN_SIG = sig_plus_n()


def main():
    if "--emit" in sys.argv:
        sys.stdout.write(emit())
    elif "--ref" in sys.argv:
        for n, v in rows():
            print("rsa %s: %s" % (n, v))
    else:
        sys.exit("use --emit or --ref")


main()
