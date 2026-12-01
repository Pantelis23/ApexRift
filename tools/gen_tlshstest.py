#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""gen_tlshstest.py — generate tests/tlshstest.kr, and the reference values that judge it.

Both come from one place, so the vectors the guest parses and the answers it is checked
against cannot drift apart.

WHERE EACH VECTOR COMES FROM, because it is the only thing that makes the rows worth
running:

  * RFC 8448's published ServerHello, HelloRetryRequest, and post-retry ServerHello,
    extracted from the RFC text by tools/rfc8448_extract.py. Real bytes from an
    implementation that is not this one.
  * A real `openssl s_server` ServerHello, captured once (below). It echoes this tree's
    own 32-byte session id, which RFC 8448's traces cannot test because their clients
    send an empty one.
  * Mutations of those, each engineered to trip ONE check, and each asserting the ALERT
    RFC 8446 requires rather than merely a refusal. A rejection row that rejects for the
    wrong reason tests nothing, and this tree has written three of those already.

  --emit   write the KernRift test to stdout
  --ref    write `tlshs <name>: <value>` reference lines to stdout
"""
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import tls_hs_ref as R          # noqa: E402
import tls_hs_vectors as V      # noqa: E402

# A ServerHello produced by OpenSSL 3.0.13 in reply to the ClientHello this tree builds,
# captured with tools/tls_hs_interop.py. Frozen here because a captured value has to be
# stable to be a vector -- but the interop test re-runs live in the gate, so the encoder
# is checked against a fresh OpenSSL every time rather than against this snapshot.
#
# It is here for one thing RFC 8448 cannot provide: a 32-byte session id echo. Its
# random and key share are of no interest and are not asserted beyond parsing.
SH_OPENSSL = bytes.fromhex(
    "02000076030351412123bf696a7eb3b7e0f85d13870cbf55cb20ad864dc970e395518fdd346c"
    "20202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f"
    "130300002e002b0002030400330024001d0020"
    "c6cbecd2fb16d1166aa5de4d548d45b1f43c0f04a47c9506015f62dbdaf5ae7d")

BOTH_SUITES = (R.TLS_AES_128_GCM_SHA256, R.TLS_CHACHA20_POLY1305_SHA256)
CHACHA_ONLY = (R.TLS_CHACHA20_POLY1305_SHA256,)


# --- taking a ServerHello apart so it can be put back together ------------------

class SH:
    """A ServerHello, in pieces, so a mutation can change one field and stay coherent.

    Mutating raw bytes is how you get a test that rejects the message for a length that
    no longer adds up instead of for the thing you meant to break.
    """

    def __init__(self, msg):
        b = msg[4:]
        self.version = (b[0] << 8) | b[1]
        self.random = bytearray(b[2:34])
        n = b[34]
        self.sid = bytearray(b[35:35 + n])
        i = 35 + n
        self.suite = (b[i] << 8) | b[i + 1]
        self.comp = b[i + 2]
        elen = (b[i + 3] << 8) | b[i + 4]
        self.exts = [[k, bytearray(v)] for k, v in R.walk_exts(b[i + 5:i + 5 + elen])]

    def ext(self, kind):
        for e in self.exts:
            if e[0] == kind:
                return e
        return None

    def drop(self, kind):
        self.exts = [e for e in self.exts if e[0] != kind]

    def bytes(self):
        exts = b"".join(R.u16(k) + R.vec16(bytes(v)) for k, v in self.exts)
        body = (R.u16(self.version) + bytes(self.random) + R.vec8(bytes(self.sid))
                + R.u16(self.suite) + bytes([self.comp]) + R.vec16(exts))
        return bytes([R.HS_SERVER_HELLO]) + len(body).to_bytes(3, "big") + body


def mutate(base, fn):
    sh = SH(base)
    fn(sh)
    return sh.bytes()



def assemble(version, random, sid, suite, comp, extblock, elen=None, bodylen=None):
    """A ServerHello from raw pieces, with the two lengths overridable.

    For the rows whose whole point is a length that disagrees with reality. Building
    those by patching a finished message risks breaking a different field than the one
    intended -- here the disagreement is explicit.
    """
    if elen is None:
        elen = len(extblock)
    body = (R.u16(version) + bytes(random) + R.vec8(bytes(sid))
            + R.u16(suite) + bytes([comp]) + R.u16(elen) + bytes(extblock))
    n = len(body) if bodylen is None else bodylen
    return bytes([R.HS_SERVER_HELLO]) + n.to_bytes(3, "big") + body


def ext_block(sh):
    """The serialized extension block of a parsed ServerHello."""
    return b"".join(R.u16(k) + R.vec16(bytes(v)) for k, v in sh.exts)


OUR_SID = R.CH_SESSION_ID


def cases():
    """(name, message, want_sid, offered, note) for every parse row.

    The note is what the row is for; it goes into the generated file so a row that stops
    proving anything can be recognised as such rather than kept because it is green.
    """
    out = []

    def add(name, msg, sid, offered, note):
        out.append((name, msg, sid, offered, note))

    # --- real bytes, accepted ---------------------------------------------------
    add("sh", V.SH_SIMPLE, b"", BOTH_SUITES,
        "RFC 8448's published ServerHello, parsed as-is")
    add("hrr", V.SH_HRR, b"", BOTH_SUITES,
        "RFC 8448's HelloRetryRequest: same message type, must not become a ServerHello")
    add("ossl", SH_OPENSSL, OUR_SID, BOTH_SUITES,
        "a real OpenSSL ServerHello echoing this tree's 32-byte session id")

    # --- real bytes, refused, and the refusal is the point ----------------------
    add("sh2", V.SH_AFTER_HRR, b"", BOTH_SUITES,
        "RFC 8448's post-retry ServerHello names secp256r1, which we never offer: "
        "a published, perfectly well-formed hello that must still be refused")
    add("notoffered", V.SH_SIMPLE, b"", CHACHA_ONLY,
        "the same published ServerHello, now naming a suite we did not offer")
    add("sidflip", SH_OPENSSL, bytes(OUR_SID[:31]) + bytes([OUR_SID[31] ^ 1]),
        BOTH_SUITES,
        "OpenSSL's echo against a session id differing in ONE bit of the last byte")

    # --- engineered, one check each ---------------------------------------------
    def set_version(sh):
        sh.version = 0x0304
    add("badver", mutate(V.SH_SIMPLE, set_version), b"", BOTH_SUITES,
        "legacy_version 0x0304: the real version belongs in an extension")

    def set_comp(sh):
        sh.comp = 1
    add("comp", mutate(V.SH_SIMPLE, set_comp), b"", BOTH_SUITES,
        "a compression method other than null")

    def drop_sv(sh):
        sh.drop(R.EXT_SUPPORTED_VERSIONS)
    add("nosv", mutate(V.SH_SIMPLE, drop_sv), b"", BOTH_SUITES,
        "no supported_versions at all: this is not TLS 1.3")

    def sv_12(sh):
        sh.ext(R.EXT_SUPPORTED_VERSIONS)[1] = bytearray(R.u16(0x0303))
    add("sv12", mutate(V.SH_SIMPLE, sv_12), b"", BOTH_SUITES,
        "supported_versions naming TLS 1.2")

    def sv_len3(sh):
        sh.ext(R.EXT_SUPPORTED_VERSIONS)[1] = bytearray(b"\x03\x04\x00")
    add("svlen", mutate(V.SH_SIMPLE, sv_len3), b"", BOTH_SUITES,
        "supported_versions with three bytes where one version belongs")

    def downgrade(sh):
        sh.random[24:] = bytearray(R.DOWNGRADE_12)
    add("downgrd", mutate(V.SH_SIMPLE, downgrade), b"", BOTH_SUITES,
        "the RFC 8446 s4.1.3 downgrade sentinel: an attacker stripped the 1.3 offer")

    def downgrade0(sh):
        sh.random[24:] = bytearray(R.DOWNGRADE_11)
    add("downgrd0", mutate(V.SH_SIMPLE, downgrade0), b"", BOTH_SUITES,
        "the other sentinel, DOWNGRD\\x00 for 1.1 and below")

    def drop_ks(sh):
        sh.drop(R.EXT_KEY_SHARE)
    add("noks", mutate(V.SH_SIMPLE, drop_ks), b"", BOTH_SUITES,
        "no key_share in a real ServerHello: nothing to agree on")

    def ks31(sh):
        e = sh.ext(R.EXT_KEY_SHARE)
        e[1] = bytearray(R.u16(R.GROUP_X25519) + R.vec16(bytes(e[1][4:35])))
    add("ks31", mutate(V.SH_SIMPLE, ks31), b"", BOTH_SUITES,
        "a 31-byte x25519 share")

    def ks_group(sh):
        e = sh.ext(R.EXT_KEY_SHARE)
        e[1] = bytearray(R.u16(0x0017) + R.vec16(bytes(e[1][4:])))
    add("ksgrp", mutate(V.SH_SIMPLE, ks_group), b"", BOTH_SUITES,
        "a share labelled secp256r1, which we never offered")

    def hrr_full_share(sh):
        sh.ext(R.EXT_KEY_SHARE)[1] = bytearray(R.u16(0x0017) + R.u16(0))
    add("hrrks", mutate(V.SH_HRR, hrr_full_share), b"", BOTH_SUITES,
        "a HelloRetryRequest whose key_share is four bytes: in a HRR it is a bare group, "
        "and reading it as a share is how two bytes of group become a public key")

    # Byte-level, past the structural rebuild: these break lengths on purpose.
    good = V.SH_SIMPLE
    add("hdrlen", good[:3] + bytes([good[3] - 1]) + good[4:], b"", BOTH_SUITES,
        "a declared body length one short of the message")
    add("type", bytes([8]) + good[1:], b"", BOTH_SUITES,
        "message type 8 (EncryptedExtensions) where a ServerHello belongs")
    add("short", good[:3], b"", BOTH_SUITES,
        "three bytes: shorter than a handshake header")
    add("sidlen", good[:4 + 34] + bytes([33]) + good[4 + 35:], b"", BOTH_SUITES,
        "a session id length of 33, which cannot be legal")

    # --- cases added so that mutation testing can reach a check at all -----------
    #
    # Each of these exists because a mutant survived without it, or would have: the
    # check it isolates was covered only by a LATER check that produced the same alert,
    # which is indistinguishable from the check not being there.

    # blen < 35: a header that agrees with a body far too short to hold a random.
    # Distinct from "short", which never gets past the 4-byte header test.
    add("stub", bytes([R.HS_SERVER_HELLO, 0, 0, 2, 0x03, 0x03]), b"", BOTH_SUITES,
        "a consistent header over a two-byte body: no room for random or session id")

    # (i + sidlen) > blen: a session id length that is legal on its own but runs off
    # the end of the message.
    add("sidover",
        assemble(0x0303, bytearray(range(32)), b"", R.TLS_AES_128_GCM_SHA256, 0, b"",
                 bodylen=36)[:4] + R.u16(0x0303) + bytes(range(32)) + bytes([32, 0]),
        b"", BOTH_SUITES,
        "a 32-byte session id declared in a 36-byte body: legal length, runs off the end")

    # sidlen != want_sidlen, in the direction bytes_eq cannot catch: the echo is a
    # PREFIX of what we sent, so comparing sidlen bytes succeeds.
    add("sidlong", SH_OPENSSL, bytes(OUR_SID) + bytes(range(16)), BOTH_SUITES,
        "OpenSSL's 32-byte echo against a 48-byte session id it is a prefix of")

    # (i + elen) != blen, with a block that is VALID at the shorter length -- so the
    # only thing that can reject it is the length disagreement itself.
    sh_short = SH(V.SH_SIMPLE)
    blk = ext_block(sh_short)
    sv_len = 4 + len(sh_short.ext(R.EXT_SUPPORTED_VERSIONS)[1])
    add("extshort",
        assemble(sh_short.version, sh_short.random, sh_short.sid, sh_short.suite,
                 sh_short.comp, blk, elen=len(blk) - sv_len),
        b"", BOTH_SUITES,
        "an extension block length that stops short of the body, while still parsing")

    # (i + 4) > elen inside the walker: two trailing bytes, too few for a header.
    add("exthdr",
        assemble(sh_short.version, sh_short.random, sh_short.sid, sh_short.suite,
                 sh_short.comp, blk[:len(blk) - sv_len] + b"\x00\x2b"),
        b"", BOTH_SUITES,
        "two trailing bytes where an extension header belongs")

    # The downgrade check must DISCRIMINATE, not ban the prefix: a random that ends in
    # "DOWNGRD" followed by anything other than 0x01 or 0x00 is perfectly legal.
    def downgrade_ok(sh):
        sh.random[24:] = bytearray(b"DOWNGRD\x55")
    add("downgrdok", mutate(V.SH_SIMPLE, downgrade_ok), b"", BOTH_SUITES,
        "a random ending in DOWNGRD but not a sentinel: legal, and must be ACCEPTED")

    # The HRR sentinel must be compared over all 32 bytes. This differs from it in the
    # last byte only, so it is a ServerHello -- whose 2-byte key_share is then too short.
    def hrr_last_byte(sh):
        sh.random[31] = sh.random[31] ^ 1
    add("hrr31", mutate(V.SH_HRR, hrr_last_byte), b"", BOTH_SUITES,
        "the HRR sentinel with its last byte flipped: a ServerHello, not a retry")

    # A HRR need not carry a key_share at all -- it may be retrying for a cookie. This
    # row is why the "no key_share" refusal cannot be unconditional.
    def hrr_drop_ks(sh):
        sh.drop(R.EXT_KEY_SHARE)
    add("hrrnoks", mutate(V.SH_HRR, hrr_drop_ks), b"", BOTH_SUITES,
        "a HelloRetryRequest with no key_share: legal, retrying for something else")

    # (4 + klen) != kslen: the inner key length lies about a share that is otherwise
    # the right group and the right declared size.
    def ks_lie(sh):
        e = sh.ext(R.EXT_KEY_SHARE)
        e[1] = bytearray(R.u16(R.GROUP_X25519) + R.u16(32) + bytes(e[1][4:35]))
    add("kslie", mutate(V.SH_SIMPLE, ks_lie), b"", BOTH_SUITES,
        "a key_share declaring 32 bytes of key while carrying 31")

    # ext_valid must walk the WHOLE block, and it must be consulted at all. A malformed
    # extension placed AFTER the two this parser reads is the only shape that separates a
    # validating parser from a non-validating one: an unbounded search finds key_share and
    # supported_versions before it ever reaches the damage, and returns success. Two
    # mutants -- dropping the validator call, and dropping its body bound -- survived every
    # other row for exactly that reason.
    tail = ext_block(sh_short) + R.u16(0x1234) + R.u16(0xFFFF)
    add("exttail",
        assemble(sh_short.version, sh_short.random, sh_short.sid, sh_short.suite,
                 sh_short.comp, tail),
        b"", BOTH_SUITES,
        "a trailing extension claiming 65535 bytes of body, AFTER the ones we read: "
        "a parser that only searches finds everything it needs and never notices")

    ext_over = bytearray(good)
    # The last extension in RFC 8448's ServerHello is supported_versions, whose body
    # length is the final two bytes but one. Growing it by one makes it overrun the
    # extension block while the block's own length still adds up.
    ext_over[-3] = ext_over[-3] + 1
    add("extover", bytes(ext_over), b"", BOTH_SUITES,
        "the last extension's body overruns the extension block")

    return out


def expect(msg, sid, offered):
    """What a correct parser does, from the independent model."""
    try:
        r = R.server_hello(msg, want_sid=sid, offered=offered)
        return 1, 0, r
    except R.Reject as e:
        return 0, e.alert, None


def ref_lines():
    out = []
    ch = R.client_hello()
    out.append(("ch", ch.hex()))
    out.append(("chlen", str(len(ch))))
    # The builder's refusals. Each is a separate row because they are separate checks
    # and a single "returns 0" row would let any one of them rot.
    out.append(("ch_cap", "0"))
    out.append(("ch_sid33", "0"))
    out.append(("ch_nosni", str(R.len_no_sni())))
    out.append(("ch_snibig", "0"))
    # A handshake length is 24 bits, and nothing else in this test has a body over
    # 65535 bytes -- so without this row the top byte could be ignored entirely.
    out.append(("hs24", "1"))
    out.append(("hs24_off", "0"))

    for name, msg, sid, offered, _ in cases():
        ok, alert, r = expect(msg, sid, offered)
        out.append((name, "%d %d" % (ok, alert)))
        if ok:
            out.append((name + "_suite", "%04x" % r["suite"]))
            out.append((name + "_group", "%04x" % r["group"]))
            out.append((name + "_hrr", str(r["hrr"])))
            out.append((name + "_share", r["share"].hex() if r["share"] else "-"))
    return out


# --- emitting the KernRift test --------------------------------------------------

def kr_lit(b):
    return '"' + "".join("\\x%02x" % c for c in b) + '"'


HEAD = '''// tests/tlshstest.kr — GENERATED by tools/gen_tlshstest.py. Do not edit by hand.
//
// NO EXPECTED VALUE LIVES IN THIS FILE. The guest prints; tools/gen_tlshstest.py prints
// what a correct implementation of RFC 8446 s4.1.2/4.1.3 produces for the same inputs,
// computed by a separate model in tools/tls_hs_ref.py; test.sh compares. Hardcoding the
// answers here would make the test agree with whatever this tree happens to do.
//
// The vectors are not this tree's either:
//
//   * RFC 8448's published ServerHello, HelloRetryRequest and post-retry ServerHello,
//     extracted from the RFC text by machine (tools/rfc8448_extract.py) rather than
//     transcribed -- a hand-typed vector has already cost this tree an afternoon.
//   * A real `openssl s_server` ServerHello, for the one thing RFC 8448 cannot test:
//     a 32-byte session id echo.
//   * Mutations of those, one per check, each asserting THE ALERT RFC 8446 REQUIRES.
//     A rejection row that rejects for the wrong reason proves nothing, and asserting
//     the alert code is what makes the difference visible.
//
// The ClientHello is checked twice over: byte-compared against the model for
// determinism, and handed to `openssl s_server` by tools/tls_hs_interop.py, which
// requires a ServerHello back rather than an alert. Only the second one can tell us the
// bytes are valid TLS, because a model written by the same hand as the encoder agrees
// with it for reasons unrelated to the protocol.

fn tlshs_hex(uint64 p, uint64 n) {
    uint64 i = 0
    while i < n {
        put_hex2(load8(p + i))
        i = i + 1
    }
    nl()
}

fn tlshs_set(uint64 p, uint64 s, uint64 n) {
    uint64 i = 0
    while i < n { store8(p + i, load8(s + i)); i = i + 1 }
}

// The suites this tree offers, and the pair RFC 8448's traces need. Passed into the
// parser rather than compiled into it, so the published traces -- which negotiate
// AES-128-GCM, a cipher this tree does not implement -- can still be parsed.
static u8[4] tlshs_both
static u8[2] tlshs_chacha
static u8[64] tlshs_res

fn tlshs_suites() {
    store8(tlshs_both, 0x13)
    store8(tlshs_both + 1, 0x01)
    store8(tlshs_both + 2, 0x13)
    store8(tlshs_both + 3, 0x03)
    store8(tlshs_chacha, 0x13)
    store8(tlshs_chacha + 1, 0x03)
}

// One parse row: the outcome and the alert, then the fields if it parsed. Printing the
// ALERT and not just the outcome is the whole design -- see the file header.
fn tlshs_case(uint64 name, uint64 msg, uint64 mlen, uint64 sid, uint64 sidlen,
              uint64 offered, uint64 noffered) {
    uint64 res = tlshs_res
    uint64 ok = tls_sh_parse(msg, mlen, sid, sidlen, offered, noffered, res)
    puts("tlshs "); puts(name); puts(": ");
    print(ok); puts(" "); print(load64(res + TLS_SH_ALERT)); nl()
    if ok == 0 { return }
    puts("tlshs "); puts(name); puts("_suite: ")
    put_hex2((load64(res + TLS_SH_SUITE) >> 8) & 0xFF)
    put_hex2(load64(res + TLS_SH_SUITE) & 0xFF)
    nl()
    puts("tlshs "); puts(name); puts("_group: ")
    put_hex2((load64(res + TLS_SH_GROUP) >> 8) & 0xFF)
    put_hex2(load64(res + TLS_SH_GROUP) & 0xFF)
    nl()
    puts("tlshs "); puts(name); puts("_hrr: ")
    print(load64(res + TLS_SH_HRR)); nl()
    puts("tlshs "); puts(name); puts("_share: ")
    if load64(res + TLS_SH_SHARELEN) == 0 {
        puts("-"); nl()
    } else {
        tlshs_hex(load64(res + TLS_SH_SHARE), load64(res + TLS_SH_SHARELEN))
    }
}

static u8[1024] tlshs_ch

fn cmd_tlshstest() {
    tlshs_suites()
'''


def emit():
    out = [HEAD]
    a = out.append

    # --- the ClientHello -------------------------------------------------------
    a('''
    // --- the ClientHello -------------------------------------------------------
    //
    // Fixed inputs, so this is a vector and not a sample. The x25519 key is RFC 7748
    // s6.1's Alice, whose public key the RFC publishes, so even the key_share contents
    // are anchored outside this tree. The random's bytes are all distinct on purpose: a
    // field written at the wrong offset is invisible against a run of zeros.
    uint64 RND = %s
    uint64 SID = %s
    uint64 PUB = %s
    // Taken from tls_hs_ref.py rather than written out again: this literal and the one the
    // reference encoder uses are the same string, and having it twice meant a rename
    // reached one of them.
    uint64 SNI = %s
    uint64 chn = tls_ch_build(tlshs_ch, 1024, RND, SID, 32, PUB, SNI, %d)
    puts("tlshs chlen: "); print(chn); nl()
    puts("tlshs ch: "); tlshs_hex(tlshs_ch, chn)

    // The builder's refusals, one row each.
    //
    // ch_cap: one byte short of what tls_ch_len says it needs. THE BOUND IS COMPUTED
    // FROM THE FUNCTION UNDER TEST, so this row cannot go stale by hardcoding a length
    // that stops being the right one.
    uint64 need = tls_ch_len(32, %d)
    puts("tlshs ch_cap: "); print(tls_ch_build(tlshs_ch, need - 1, RND, SID, 32, PUB, SNI, %d)); nl()
    puts("tlshs ch_sid33: "); print(tls_ch_build(tlshs_ch, 1024, RND, SID, 33, PUB, SNI, %d)); nl()
    // Without SNI the hello is shorter by exactly the extension: a length row rather
    // than a refusal, because omitting SNI is legal.
    puts("tlshs ch_nosni: "); print(tls_ch_build(tlshs_ch, 1024, RND, SID, 32, PUB, SNI, 0)); nl()
    // An SNI length near 2^64. THIS ROW IS A HANG IF THE BOUND IS REMOVED, and that is
    // the point: without it tls_ch_len wraps to a small total, the capacity check
    // passes, and the copy loop runs for 2^64 iterations. A row that cannot merely
    // print the wrong number is the strongest kind there is.
    puts("tlshs ch_snibig: "); print(tls_ch_build(tlshs_ch, 1024, RND, SID, 32, PUB, SNI, 0xFFFFFFFFFFFFFF9C)); nl()
''' % (kr_lit(R.CH_RANDOM), kr_lit(R.CH_SESSION_ID), kr_lit(R.X25519_PUB),
       kr_lit(R.SNI), len(R.SNI), len(R.SNI), len(R.SNI), len(R.SNI)))

    # The 24-bit handshake length, checked on its own. Every message in this test has a
    # body under 65536 octets, so the top byte is zero in all of them -- a parser that
    # ignored it entirely would agree with the reference on every other row.
    a('\n    // --- the 24-bit handshake length -------------------------------------------\n')
    a('    //\n')
    a('    // A header declaring 0x010000 body octets: only a 24-bit read gets it right.\n')
    a('    // The second row is that same header against the wrong buffer length, so the\n')
    a('    // pair cannot be satisfied by a function that always answers 1.\n')
    a('    uint64 BIG = "\\x02\\x01\\x00\\x00"\n')
    a('    puts("tlshs hs24: "); print(tls_hs_ok(BIG, 65540)); nl()\n')
    a('    puts("tlshs hs24_off: "); print(tls_hs_ok(BIG, 4)); nl()\n')

    # --- the parse rows --------------------------------------------------------
    a("\n    // --- the ServerHello rows --------------------------------------------------\n")
    for idx, (name, msg, sid, offered, note) in enumerate(cases()):
        suites = "tlshs_both" if len(offered) == 2 else "tlshs_chacha"
        a("\n    // %s\n" % note)
        a("    uint64 M%d = %s\n" % (idx, kr_lit(msg)))
        if sid:
            a("    uint64 S%d = %s\n" % (idx, kr_lit(sid)))
            sidexpr, sidlen = "S%d" % idx, len(sid)
        else:
            # An empty session id needs a pointer that is never dereferenced for zero
            # bytes; the buffer keeps it a real address rather than 0.
            sidexpr, sidlen = "tlshs_ch", 0
        a('    tlshs_case("%s", M%d, %d, %s, %d, %s, %d)\n'
          % (name, idx, len(msg), sidexpr, sidlen, suites, len(offered)))

    a('\n    putsn("TLSHSTEST DONE")\n}\n')
    return "".join(out)


def main():
    if "--emit" in sys.argv:
        sys.stdout.write(emit())
    elif "--ref" in sys.argv:
        for name, val in ref_lines():
            print("tlshs %s: %s" % (name, val))
    else:
        sys.exit("use --emit or --ref")


if __name__ == "__main__":
    main()
