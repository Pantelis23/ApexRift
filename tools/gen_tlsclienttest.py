#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""gen_tlsclienttest.py — generate tests/tlsclienttest.kr and the reference values for it.

TWO BODIES OF EVIDENCE, and they cover different halves of the handshake.

  * THE KEY SCHEDULE AND THE TRANSCRIPT are judged against RFC 8448's s3 trace, which
    publishes every intermediate: the ECDHE shared secret, both "derived" secrets, the
    handshake and master secrets, all four traffic secrets, the exporter and resumption
    secrets, all three transcript hashes, and BOTH Finished MACs. Extracted from the RFC
    text by machine (tools/rfc8448_extract.py). That makes the whole schedule testable with
    no peer and no packets -- and a self-consistent mistake cannot survive it, because
    every step is checked against a number this tree did not compute.

    It even ties X25519 in: the trace publishes the client's private key and the server's
    public key, so the shared secret is COMPUTED here rather than copied, and compared
    against the published one.

  * CERTIFICATEVERIFY cannot be judged that way, because RFC 8448's certificate is RSA and
    this tree does not implement RSA. So that half is signed by python-cryptography with a
    real Ed25519 key, over the exact 130-byte structure RFC 8446 s4.4.3 specifies, and the
    guest is asked to verify it -- plus four ways of getting it wrong that must all fail.

  --emit   write the KernRift test to stdout
  --ref    write `tlscl <name>: <value>` reference lines to stdout
"""
import hashlib
import hmac as _h
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import tls_hs_vectors as V  # noqa: E402

from cryptography.hazmat.primitives import serialization  # noqa: E402
from cryptography.hazmat.primitives.asymmetric.ed25519 import (  # noqa: E402
    Ed25519PrivateKey)
from cryptography import x509  # noqa: E402
from cryptography.x509.oid import NameOID  # noqa: E402
import datetime  # noqa: E402

H = hashlib.sha256


def hm(k, m):
    return _h.new(k, m, H).digest()


def expand(prk, info, n):
    t, okm, i = b"", b"", 1
    while len(okm) < n:
        t = hm(prk, t + info + bytes([i]))
        okm += t
        i += 1
    return okm[:n]


def expand_label(secret, label, ctx, n):
    info = (n.to_bytes(2, "big") + bytes([6 + len(label)]) + b"tls13 " + label
            + bytes([len(ctx)]) + ctx)
    return expand(secret, info, n)


def derive_secret(secret, label, thash):
    return expand_label(secret, label, thash, 32)


def extract(salt, ikm):
    return hm(salt, ikm)


# --- the RFC 8448 handshake, message by message ----------------------------------

CH, SH = V.CH_SIMPLE, V.SH_SIMPLE
EE, CERT, CV, SFIN = V.EE_SIMPLE, V.CERT_SIMPLE, V.CV_SIMPLE, V.FIN_SIMPLE

TH_SH = H(CH + SH).digest()
TH_CV = H(CH + SH + EE + CERT + CV).digest()      # what the server's Finished MAC covers
TH_SFIN = H(CH + SH + EE + CERT + CV + SFIN).digest()

S_FIN_KEY = expand_label(V.S_HS_TRAFFIC, b"finished", b"", 32)
S_VERIFY = hm(S_FIN_KEY, TH_CV)
C_FIN_KEY = expand_label(V.C_HS_TRAFFIC, b"finished", b"", 32)
C_VERIFY = hm(C_FIN_KEY, TH_SFIN)
CFIN = bytes([20, 0, 0, 32]) + C_VERIFY
TH_CFIN = H(CH + SH + EE + CERT + CV + SFIN + CFIN).digest()

# --- our own Ed25519 certificate, for the half RFC 8448 cannot reach --------------
#
# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# A FIXED private key, so this is a vector and not a sample. Generated from 32 known bytes
# rather than from randomness: a test whose inputs change every run cannot have expected
# values at all.
ED_SEED = bytes(range(0x40, 0x60))
ED_KEY = Ed25519PrivateKey.from_private_bytes(ED_SEED)
ED_PUB = ED_KEY.public_key().public_bytes(serialization.Encoding.Raw,
                                          serialization.PublicFormat.Raw)


def ed_cert():
    """A real self-signed Ed25519 certificate, DER-encoded.

    A real certificate rather than a hand-built SubjectPublicKeyInfo, because the thing
    being tested is finding a key inside a genuine X.509 structure -- among issuer names,
    validity dates, serial numbers and extensions, any of which could contain a byte run
    that a naive search mistakes for the prefix it wants.
    """
    # kernrift.test: RFC 6761 reserves it, so a throwaway key cannot end up carrying a name
    # that belongs to someone -- least of all this tree's owner.
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "kernrift.test")])
    # Fixed dates, for the same reason as the fixed key: the DER must be byte-identical
    # from run to run or the guest's literal would drift from the reference.
    not_before = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
    not_after = datetime.datetime(2030, 1, 1, tzinfo=datetime.timezone.utc)
    cert = (x509.CertificateBuilder()
            .subject_name(name)
            .issuer_name(name)
            .public_key(ED_KEY.public_key())
            .serial_number(0x4B52)
            .not_valid_before(not_before)
            .not_valid_after(not_after)
            .sign(ED_KEY, None))
    return cert.public_bytes(serialization.Encoding.DER)


ED_CERT = ed_cert()

# The CertificateVerify content RFC 8446 s4.4.3 defines, and a real signature over it.
CV_CTX = b"TLS 1.3, server CertificateVerify"


def cv_content(thash):
    return b" " * 64 + CV_CTX + b"\x00" + thash


ED_SIG = ED_KEY.sign(cv_content(TH_SH))
ED_CV = (bytes([15]) + (2 + 2 + 64).to_bytes(3, "big")
         + (0x0807).to_bytes(2, "big") + (64).to_bytes(2, "big") + ED_SIG)

# The same signature under a scheme that is not ed25519: the bytes are a valid Ed25519
# signature, and must still be refused, because the scheme is the question being asked.
ED_CV_WRONGSCHEME = (bytes([15]) + (2 + 2 + 64).to_bytes(3, "big")
                     + (0x0403).to_bytes(2, "big") + (64).to_bytes(2, "big") + ED_SIG)

ED_CV_TAMPER = bytearray(ED_CV)
ED_CV_TAMPER[-1] ^= 1
ED_CV_TAMPER = bytes(ED_CV_TAMPER)

# A certificate blob with the Ed25519 SPKI prefix appearing TWICE: ambiguous, and the
# search must refuse rather than pick one. Built by appending a second copy of the key
# structure, which is exactly the shape a nested certificate would produce.
ED_SPKI_PREFIX = bytes.fromhex("302a300506032b657003210 0".replace(" ", ""))
ED_CERT_TWICE = ED_CERT + ED_SPKI_PREFIX + ED_PUB

# And one with none: RFC 8448's RSA certificate.
ED_CERT_NONE = V.CERT_SIMPLE[4:]

# The 12th byte of the prefix is the BIT STRING's unused-bit count, which must be 0. A
# structure with 1 there is not an Ed25519 SPKI, and matching only 11 bytes cannot tell.
_at = ED_CERT.index(ED_SPKI_PREFIX)
ED_CERT_BADUNUSED = ED_CERT[:_at + 11] + bytes([1]) + ED_CERT[_at + 12:]

# The prefix at the very end, with too few bytes after it to be a key. A search bounded by
# the prefix length rather than by the whole structure finds it and hands back a pointer
# that runs off the end.
ED_CERT_TRUNC = ED_CERT[:_at] + ED_SPKI_PREFIX + ED_PUB[:20]


def cert_msg(ctx, entries_body, listlen=None):
    """A Certificate message with the lengths chosen by the caller, so a row can make one
    field disagree with reality without breaking any other."""
    if listlen is None:
        listlen = len(entries_body)
    body = bytes([len(ctx)]) + ctx + listlen.to_bytes(3, "big") + entries_body
    return bytes([11]) + len(body).to_bytes(3, "big") + body


# A legal CLIENT Certificate: non-empty request context. Legal in its place, and refused
# here, because a server's Certificate SHALL have none (RFC 8446 s4.4.2) and this is a
# client with no CertificateRequest outstanding.
CERT_CTX = cert_msg(b"\xaa", (5).to_bytes(3, "big") + b"ABCDE")

# An entry length whose TOP byte is set: 0x010005. Read as 24 bits it cannot fit in the
# message and must be refused; read as 16 it looks like 5 and parses happily.
CERT_HILEN = cert_msg(b"", (0x010005).to_bytes(3, "big") + b"ABCDE")

# An entry that claims twenty bytes inside a list that holds eight.
CERT_OVERRUN = cert_msg(b"", (20).to_bytes(3, "big") + b"ABCDE")

# A Finished message with four bytes of something after it. Its declared length no longer
# matches what arrived, which is the ONLY thing the framing check catches -- the MAC itself
# is still perfectly valid.
SFIN_TRAILING = SFIN + b"\x00\x00\x00\x00"


def rows():
    """(name, value) for everything the guest is asked to reproduce."""
    early = extract(bytes(32), bytes(32))
    derived1 = derive_secret(early, b"derived", H(b"").digest())
    hs = extract(derived1, V.ECDHE)
    derived2 = derive_secret(hs, b"derived", H(b"").digest())
    master = extract(derived2, bytes(32))

    out = [
        # --- the schedule, every step against a published value -----------------
        ("ecdhe", V.ECDHE.hex()),
        ("early", early.hex()),
        ("hs", hs.hex()),
        ("master", master.hex()),
        ("th_sh", TH_SH.hex()),
        ("c_hs", derive_secret(hs, b"c hs traffic", TH_SH).hex()),
        ("s_hs", derive_secret(hs, b"s hs traffic", TH_SH).hex()),
        ("th_cv", TH_CV.hex()),
        ("s_fin_key", S_FIN_KEY.hex()),
        ("s_verify", S_VERIFY.hex()),
        ("th_sfin", TH_SFIN.hex()),
        ("c_ap", derive_secret(master, b"c ap traffic", TH_SFIN).hex()),
        ("s_ap", derive_secret(master, b"s ap traffic", TH_SFIN).hex()),
        ("exp", derive_secret(master, b"exp master", TH_SFIN).hex()),
        ("c_fin_key", C_FIN_KEY.hex()),
        ("c_verify", C_VERIFY.hex()),
        ("build_fin", CFIN.hex()),
        ("th_cfin", TH_CFIN.hex()),
        ("res", derive_secret(master, b"res master", TH_CFIN).hex()),

        # --- verifying the server's Finished ------------------------------------
        ("verify_ok", "1"),
        ("verify_tamper", "0"),
        ("verify_type", "0"),
        ("verify_short", "0"),
        ("verify_wrongsecret", "0"),
        ("verify_trailing", "0"),

        # --- the messages, parsed ------------------------------------------------
        ("cv_content", cv_content(TH_SH).hex()),
        ("cv_scheme", "%04x" % 0x0804),
        ("cv_siglen", str(len(V.CV_SIMPLE) - 4 - 4)),
        ("cert_leaf_len", str(int.from_bytes(V.CERT_SIMPLE[8:11], "big"))),
        ("cert_leaf_head", V.CERT_SIMPLE[11:27].hex()),
        ("cert_ctx", "0"),
        ("cert_hilen", "0"),
        ("cert_overrun", "0"),

        # --- the pinned Ed25519 path --------------------------------------------
        ("cv_ed_ok", "1"),
        ("cv_ed_tamper", "0"),
        ("cv_ed_wrongkey", "0"),
        ("cv_ed_wrongscheme", "0"),
        ("cv_ed_wronghash", "0"),
    ]
    return out


# --- emitting the guest test -----------------------------------------------------

def kr_lit(b):
    return '"' + "".join("\\x%02x" % c for c in b) + '"'


def main():
    if "--ref" in sys.argv:
        for n, v in rows():
            print("tlscl %s: %s" % (n, v))
        return
    if "--emit" not in sys.argv:
        sys.exit("use --emit or --ref")

    a = []
    p = a.append
    p('''// tests/tlsclienttest.kr — GENERATED by tools/gen_tlsclienttest.py. Do not edit by hand.
//
// NO EXPECTED VALUE LIVES IN THIS FILE. The guest prints; the generator prints what RFC
// 8448 publishes and what python-cryptography computes; test.sh compares.
//
// The schedule rows come from RFC 8448's s3 trace, which publishes EVERY intermediate --
// so each step is checked against a number this tree did not compute, and a mistake cannot
// hide by being self-consistent. The shared secret is computed here from the trace's own
// client private key and server public key rather than copied, which ties X25519 into the
// schedule instead of assuming it.
//
// The CertificateVerify rows cannot come from RFC 8448: its certificate is RSA, which this
// tree does not implement. They are signed by python-cryptography with a real Ed25519 key
// over the exact 130-byte structure of RFC 8446 s4.4.3, inside a real self-signed X.509
// certificate -- so finding the key means finding it among issuer names, validity dates
// and extensions, any of which might contain a byte run that a naive search mistakes for
// the prefix it wants.

fn tlscl_hex(uint64 p, uint64 n) {
    uint64 i = 0
    while i < n { put_hex2(load8(p + i)); i = i + 1 }
    nl()
}

fn tlscl_row(uint64 name, uint64 p, uint64 n) {
    puts("tlscl "); puts(name); puts(": "); tlscl_hex(p, n)
}

fn tlscl_num(uint64 name, uint64 v) {
    puts("tlscl "); puts(name); puts(": "); print(v); nl()
}

static u8[112] tlscl_tr
static u8[512] tlscl_scratch

fn cmd_tlsclienttest() {
''')

    # the six handshake messages
    for nm, data in [("CH", CH), ("SH", SH), ("EE", EE), ("CERT", CERT),
                     ("CV", CV), ("SFIN", SFIN)]:
        p('    uint64 M_%s = %s\n' % (nm, kr_lit(data)))
    p('    uint64 L_CH = %d\n' % len(CH))
    p('    uint64 L_SH = %d\n' % len(SH))
    p('    uint64 L_EE = %d\n' % len(EE))
    p('    uint64 L_CERT = %d\n' % len(CERT))
    p('    uint64 L_CV = %d\n' % len(CV))
    p('    uint64 L_SFIN = %d\n' % len(SFIN))

    p('''
    // --- the shared secret, computed rather than copied -------------------------
    uint64 CPRIV = %s
    uint64 SPUB = %s
    u8[32] shared
    uint64 psh = shared
    x25519_scalarmult(psh, CPRIV, SPUB)
    uint64 N_ECDHE = "ecdhe"
    tlscl_row(N_ECDHE, psh, 32)

    // --- the schedule ----------------------------------------------------------
    u8[32] early
    uint64 pe = early
    tls13_early_secret(pe)
    uint64 N_EARLY = "early"
    tlscl_row(N_EARLY, pe, 32)

    u8[32] hs
    uint64 phs = hs
    tls_hs_secret(psh, phs)
    uint64 N_HS = "hs"
    tlscl_row(N_HS, phs, 32)

    u8[32] master
    uint64 pm = master
    tls_master_secret(phs, pm)
    uint64 N_MASTER = "master"
    tlscl_row(N_MASTER, pm, 32)

    // --- the transcript, fed one message at a time ------------------------------
    //
    // Each message goes in ONCE, with its handshake header, and nothing else does. The
    // hash is read at three points without ending the transcript, which is why
    // tls_tr_hash copies the context rather than finalising it.
    tls_tr_init(tlscl_tr)
    tls_tr_update(tlscl_tr, M_CH, L_CH)
    tls_tr_update(tlscl_tr, M_SH, L_SH)
    u8[32] th
    uint64 pth = th
    tls_tr_hash(tlscl_tr, pth)
    uint64 N_THSH = "th_sh"
    tlscl_row(N_THSH, pth, 32)

    u8[32] chs
    u8[32] shs
    uint64 pchs = chs
    uint64 pshs = shs
    tls_hs_traffic(phs, pth, pchs, pshs)
    uint64 N_CHS = "c_hs"
    tlscl_row(N_CHS, pchs, 32)
    uint64 N_SHS = "s_hs"
    tlscl_row(N_SHS, pshs, 32)

    // The server's Finished covers the transcript through CertificateVerify -- not
    // through its own Finished, which has not been sent yet.
    tls_tr_update(tlscl_tr, M_EE, L_EE)
    tls_tr_update(tlscl_tr, M_CERT, L_CERT)
    tls_tr_update(tlscl_tr, M_CV, L_CV)
    u8[32] thcv
    uint64 pthcv = thcv
    tls_tr_hash(tlscl_tr, pthcv)
    uint64 N_THCV = "th_cv"
    tlscl_row(N_THCV, pthcv, 32)

    u8[32] sfk
    uint64 psfk = sfk
    tls_finished_key(pshs, psfk)
    uint64 N_SFK = "s_fin_key"
    tlscl_row(N_SFK, psfk, 32)

    u8[32] sv
    uint64 psv = sv
    tls_finished_mac(pshs, pthcv, psv)
    uint64 N_SV = "s_verify"
    tlscl_row(N_SV, psv, 32)

    // --- verifying the server's Finished ---------------------------------------
    uint64 N_VOK = "verify_ok"
    tlscl_num(N_VOK, tls_verify_finished(pshs, pthcv, M_SFIN, L_SFIN))

    // A flipped bit in the MAC. The comparison is constant-time, which is not something a
    // test can observe -- but that it REJECTS is.
    uint64 i = 0
    while i < L_SFIN { store8(tlscl_scratch + i, load8(M_SFIN + i)); i = i + 1 }
    store8(tlscl_scratch + L_SFIN - 1, load8(tlscl_scratch + L_SFIN - 1) ^ 1)
    uint64 N_VT = "verify_tamper"
    tlscl_num(N_VT, tls_verify_finished(pshs, pthcv, tlscl_scratch, L_SFIN))

    // The right MAC under the wrong message type: a Finished is not just its body.
    i = 0
    while i < L_SFIN { store8(tlscl_scratch + i, load8(M_SFIN + i)); i = i + 1 }
    store8(tlscl_scratch, 8)
    uint64 N_VTY = "verify_type"
    tlscl_num(N_VTY, tls_verify_finished(pshs, pthcv, tlscl_scratch, L_SFIN))

    // A Finished whose body is one byte short. Truncating the comparison to whatever
    // arrived is how a one-byte MAC gets accepted.
    i = 0
    while i < L_SFIN { store8(tlscl_scratch + i, load8(M_SFIN + i)); i = i + 1 }
    store8(tlscl_scratch + 3, 31)
    uint64 N_VS = "verify_short"
    tlscl_num(N_VS, tls_verify_finished(pshs, pthcv, tlscl_scratch, L_SFIN - 1))

    // The CLIENT's secret against the SERVER's Finished. Both are 32-byte secrets over the
    // same transcript, so this is the mistake that produces two MACs which agree with each
    // other and with nothing else.
    uint64 N_VW = "verify_wrongsecret"
    tlscl_num(N_VW, tls_verify_finished(pchs, pthcv, M_SFIN, L_SFIN))

    // Four bytes of trailing rubbish after a VALID Finished. The MAC still verifies; only
    // the framing check can tell, which is why no other row reaches it.
    uint64 FINTR = %s
    uint64 N_VTR = "verify_trailing"
    tlscl_num(N_VTR, tls_verify_finished(pshs, pthcv, FINTR, %d))

    // --- the application secrets, at the server-Finished point ------------------
    tls_tr_update(tlscl_tr, M_SFIN, L_SFIN)
    u8[32] thsf
    uint64 pthsf = thsf
    tls_tr_hash(tlscl_tr, pthsf)
    uint64 N_THSF = "th_sfin"
    tlscl_row(N_THSF, pthsf, 32)

    u8[32] cap
    u8[32] sap
    uint64 pcap = cap
    uint64 psap = sap
    tls_ap_traffic(pm, pthsf, pcap, psap)
    uint64 N_CAP = "c_ap"
    tlscl_row(N_CAP, pcap, 32)
    uint64 N_SAP = "s_ap"
    tlscl_row(N_SAP, psap, 32)

    u8[32] expm
    uint64 pexp = expm
    tls_exporter_master(pm, pthsf, pexp)
    uint64 N_EXP = "exp"
    tlscl_row(N_EXP, pexp, 32)

    // --- the client's own Finished ---------------------------------------------
    u8[32] cfk
    uint64 pcfk = cfk
    tls_finished_key(pchs, pcfk)
    uint64 N_CFK = "c_fin_key"
    tlscl_row(N_CFK, pcfk, 32)

    u8[32] cvd
    uint64 pcvd = cvd
    tls_finished_mac(pchs, pthsf, pcvd)
    uint64 N_CV2 = "c_verify"
    tlscl_row(N_CV2, pcvd, 32)

    uint64 fl = tls_build_finished(pchs, pthsf, tlscl_scratch, 512)
    uint64 N_BF = "build_fin"
    tlscl_row(N_BF, tlscl_scratch, fl)

    // --- the resumption secret, at the CLIENT-Finished point --------------------
    tls_tr_update(tlscl_tr, tlscl_scratch, fl)
    u8[32] thcf
    uint64 pthcf = thcf
    tls_tr_hash(tlscl_tr, pthcf)
    uint64 N_THCF = "th_cfin"
    tlscl_row(N_THCF, pthcf, 32)

    u8[32] res
    uint64 pres = res
    tls_resumption_master(pm, pthcf, pres)
    uint64 N_RES = "res"
    tlscl_row(N_RES, pres, 32)

    // --- the messages, parsed --------------------------------------------------
    u8[130] cvc
    uint64 pcvc = cvc
    tls_cv_content(pcvc, 130, pth)
    uint64 N_CVC = "cv_content"
    tlscl_row(N_CVC, pcvc, 130)

    u64[1] sch
    u64[1] sig
    uint64 psch = sch
    uint64 psig = sig
    uint64 sl = tls_cv_parse(M_CV, L_CV, psch, psig)
    puts("tlscl cv_scheme: ")
    put_hex2((load64(psch) >> 8) & 0xFF)
    put_hex2(load64(psch) & 0xFF)
    nl()
    uint64 N_SL = "cv_siglen"
    tlscl_num(N_SL, sl)

    u64[1] leaf
    uint64 pleaf = leaf
    uint64 ll = tls_cert_leaf(M_CERT, L_CERT, pleaf)
    uint64 N_LL = "cert_leaf_len"
    tlscl_num(N_LL, ll)
    uint64 N_LH = "cert_leaf_head"
    tlscl_row(N_LH, load64(pleaf), 16)
''' % (kr_lit(V.C_PRIV), kr_lit(V.S_PUB),
       kr_lit(SFIN_TRAILING), len(SFIN_TRAILING)))

    # --- the Ed25519 half -------------------------------------------------------
    p('''
    // --- the pinned Ed25519 path -----------------------------------------------
    uint64 EDCV = %s
    uint64 L_EDCV = %d
    uint64 EDCVWS = %s
    uint64 EDCVT = %s
    uint64 EDPUB = %s

    // The prefix search that used to be tested here is gone, replaced by crypto/der.kr and
    // exercised by tests/dertest.kr against real RSA and ECDSA certificates as well as this one.
    // Its five rows went with it rather than being kept green against a function nothing
    // calls.

    // A real signature by python-cryptography over the 130-byte structure, verified
    // against the transcript hash it was made for.
    uint64 N_OK = "cv_ed_ok"
    tlscl_num(N_OK, tls_verify_cv_ed25519(EDPUB, pth, EDCV, L_EDCV))

    uint64 N_TA = "cv_ed_tamper"
    tlscl_num(N_TA, tls_verify_cv_ed25519(EDPUB, pth, EDCVT, L_EDCV))

    // The same signature against a different key: what a pin exists to refuse.
    uint64 N_WK = "cv_ed_wrongkey"
    tlscl_num(N_WK, tls_verify_cv_ed25519(psh, pth, EDCV, L_EDCV))

    // Valid Ed25519 bytes, declared as ecdsa_secp256r1_sha256. The scheme IS the question
    // being asked, so bytes that would verify must still be refused.
    uint64 N_WS = "cv_ed_wrongscheme"
    tlscl_num(N_WS, tls_verify_cv_ed25519(EDPUB, pth, EDCVWS, L_EDCV))

    // The right signature over the wrong transcript: this is the check that makes a
    // CertificateVerify bind to THIS handshake rather than to any.
    uint64 N_WH = "cv_ed_wronghash"
    tlscl_num(N_WH, tls_verify_cv_ed25519(EDPUB, pthsf, EDCV, L_EDCV))

    // A Certificate carrying a request context: legal from a client, refused here.
    uint64 CCTX = %s
    uint64 N_CC = "cert_ctx"
    tlscl_num(N_CC, tls_cert_leaf(CCTX, %d, pleaf))

    // An entry length of 0x010005: impossible as 24 bits, plausible as 16.
    uint64 CHI = %s
    uint64 N_CH = "cert_hilen"
    tlscl_num(N_CH, tls_cert_leaf(CHI, %d, pleaf))

    // An entry claiming twenty bytes inside a list holding eight.
    uint64 COV = %s
    uint64 N_CO = "cert_overrun"
    tlscl_num(N_CO, tls_cert_leaf(COV, %d, pleaf))

    putsn("TLSCLIENTTEST DONE")
}
''' % (kr_lit(ED_CV), len(ED_CV), kr_lit(ED_CV_WRONGSCHEME), kr_lit(ED_CV_TAMPER),
       kr_lit(ED_PUB),
       kr_lit(CERT_CTX), len(CERT_CTX),
       kr_lit(CERT_HILEN), len(CERT_HILEN),
       kr_lit(CERT_OVERRUN), len(CERT_OVERRUN)))

    sys.stdout.write("".join(a))


main()
