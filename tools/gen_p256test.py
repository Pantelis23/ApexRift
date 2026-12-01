#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Vectors for crypto/p256.kr.

  --emit   write the KernRift test to stdout
  --ref    write `p256 <name>: <value>` reference lines to stdout

NO EXPECTED VALUE IS COMPUTED BY THE THING UNDER TEST. Every hex row here comes from
tools/p256_model.py's AFFINE implementation -- plain Python integers with modular
inverses, no Jacobian coordinates, no Montgomery domain -- which is a different algorithm
reaching the same point. The model checks itself against python-cryptography before any of
this is trusted.

THE SPLIT BETWEEN HEX ROWS AND OUTCOME ROWS IS DELIBERATE, and it is the trap that bit the
DER generator: ECDSA signing picks a random k, so a signature made during --emit is not the
signature made during --ref. Anything randomised is therefore asserted as a 0/1 OUTCOME,
with the signature bytes themselves living in the generated file. Hex rows are only ever
derived from FIXED inputs -- the private scalar below is a literal, not a generated key.
"""
import hashlib
import sys
import os

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import p256_model as M                                      # noqa: E402

P, N, GX, GY = M.P, M.N, M.GX, M.GY
G = (GX, GY)

# TEST-ONLY KEY MATERIAL, PUBLIC BY DESIGN: published in this repository, so it protects
# nothing. It exists to make test vectors reproducible. Never sign, encrypt or trust with it.
# A FIXED private scalar. Not generated: a generated key makes --emit and --ref disagree,
# which is exactly how two rows of the DER test once contradicted each other with neither
# side wrong.
D = 0x519b423d715f8b581f4fa8ee59f4771a5b44c8130b4e3eacca54a56dda72b464
Q = M.aff_mul(D, G)

# Fixed scalars for the arithmetic rows, chosen to exercise different bit patterns rather
# than being pretty: one with a long run of ones, one sparse, one near n.
K1 = 0x0000000000000000000000000000000000000000000000000000000000000007
K2 = 0x7fffffffffffffffffffffffffffffff00000000000000000000000000000001
K3 = N - 1
U1 = 0x2b0c1a5f8e3d4c7b6a9f8e7d6c5b4a39281706f5e4d3c2b1a09f8e7d6c5b4a39
U2 = 0x59e8d7c6b5a493827160f5e4d3c2b1a0918273645546372819aabbccddeeff01

MSG1 = b"the first message, signed with a real ECDSA key"
MSG2 = b"a second message, so one signature is not a coincidence"
MSG3 = b""                                                  # the empty message hashes fine


def be(x, n=32):
    return x.to_bytes(n, "big")


def kr_lit(b):
    return '"' + "".join("\\x%02x" % c for c in b) + '"'


def hexs(b):
    return "".join("%02x" % c for c in b)


def der_tlv(tag, body):
    n = len(body)
    if n < 0x80:
        return bytes([tag, n]) + body
    if n < 0x100:
        return bytes([tag, 0x81, n]) + body
    return bytes([tag, 0x82, n >> 8, n & 0xFF]) + body


def der_int(x):
    b = be(x, (x.bit_length() + 8) // 8 or 1)
    b = b.lstrip(b"\x00") or b"\x00"
    if b[0] & 0x80:
        b = b"\x00" + b
    return der_tlv(0x02, b)


def der_sig(r, s):
    return der_tlv(0x30, der_int(r) + der_int(s))


def uncompressed(pt):
    return b"\x04" + be(pt[0]) + be(pt[1])


# --- signatures. Randomised, so only their OUTCOMES are asserted. --------------------
def sign(msg):
    """A real ECDSA signature from python-cryptography, over SHA-256."""
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec, utils
    key = ec.derive_private_key(D, ec.SECP256R1())
    der = key.sign(msg, ec.ECDSA(hashes.SHA256()))
    return utils.decode_dss_signature(der)


# A FIXED (r, s) for the DER-parsing rows, so those rows can assert hex. It is not a valid
# signature and does not need to be: the parser's job is to find the two integers, and
# giving it a real signature would make the row depend on a random k.
FIX_R = 0x00c0ffee00000000000000000000000000000000000000000000000000000001
FIX_S = 0x9abcdef000000000000000000000000000000000000000000000000000000002


# --- constructed vectors: the checks no natural signature reaches ---------------------
#
# Each of these exists because a mutant that DELETES a check survived every honest vector.
# A correct signature satisfies checks that are not being made, so only an input built to
# break exactly one rule can tell the check from its absence.

def forge_offcurve():
    """A public key OFF the curve, with a signature that verifies under it.

    This is the actual attack the on-curve check stops, not a proxy for it. With the key
    free of the curve equation, pick u1 and u2 first and work backwards: R = u1*G + u2*Q,
    r = R.x mod n, s = r/u2, e = u1*s. The verifier then recovers exactly the u1 and u2
    that were chosen, lands on the same R, and agrees. Deleting the on-curve check makes
    this verify; keeping it makes it a refusal.
    """
    Qbad = (Q[0], (Q[1] + 1) % P)                       # one off the curve, by construction
    assert not M.on_curve(Qbad)
    u1 = 0x1f2e3d4c5b6a798807162534435261708f9eadbccbdae9f80716253443526170
    u2 = 0x6a5b4c3d2e1f00998877665544332211fedcba98765432100123456789abcdef
    R = M.shamir(u1, u2, Qbad)
    r = R[0] % N
    s = r * pow(u2, N - 2, N) % N
    e = u1 * s % N
    assert 0 < r < N and 0 < s < N
    return Qbad, e, r, s


def forge_bigs():
    """A signature whose s is n + t: congruent to a valid s, and not below n.

    Everything downstream reduces mod n, so the arithmetic agrees and only the range check
    can object. t is small so that n + t still fits in 32 bytes -- above about 2^224 it
    would not, and the length check would refuse it for the wrong reason.
    """
    t = 12345
    s_enc = N + t
    assert s_enc < (1 << 256)
    k = 0x4c8b1f6a3d5e2079b8c7a6950f1e2d3c4b5a69788796a5b4c3d2e1f00918273a
    R = M.aff_mul(k, G)
    r = R[0] % N
    e = (t * k - r * D) % N
    assert 0 < r < N
    return e, r, s_enc


def small_x_point():
    """A real curve point whose x is tiny, so x + p still fits in 32 bytes.

    That is what makes an unreduced coordinate TESTABLE. For a random point x + p needs 257
    bits and cannot be encoded at all, so the only reachable second encoding is one with a
    small coordinate -- and those have to be searched for rather than sampled.
    """
    for x0 in range(1, 100000):
        rhs = (x0 * x0 * x0 - 3 * x0 + M.B) % P
        y0 = pow(rhs, (P + 1) // 4, P)                  # p = 3 mod 4, so this is the root
        if y0 * y0 % P == rhs:
            assert x0 + P < (1 << 256)
            return x0, y0
    raise SystemExit("no small-x point found")



def forge_inf():
    """A signature whose R is the point at infinity.

    Nothing else in the suite reaches that path: u1*G + u2*Q lands on infinity only when
    u1 + u2*d == 0 mod n, which needs the private scalar. The condition reduces to
    e == -r*d, so r and s can be anything in range and e follows.
    """
    r = 0x4c1f8e2d3a5b6c7d8e9f0a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f
    s = 0x1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f809
    e = (-r * D) % N
    assert 0 < r < N and 0 < s < N
    return e, r, s


INF_E, INF_R, INF_S = forge_inf()

OFFCURVE_Q, OFFCURVE_E, OFFCURVE_R, OFFCURVE_S = forge_offcurve()
BIGS_E, BIGS_R, BIGS_S = forge_bigs()
SMALL_X, SMALL_Y = small_x_point()


def rows():
    out = []
    # --- point arithmetic, against the affine witness ---
    out.append(("gx2", hexs(be(M.aff_add(G, G)[0]))))
    out.append(("gx3", hexs(be(M.aff_add(M.aff_add(G, G), G)[0]))))
    out.append(("gk1", hexs(be(M.aff_mul(K1, G)[0]))))
    out.append(("gk2", hexs(be(M.aff_mul(K2, G)[0]))))
    out.append(("gk3", hexs(be(M.aff_mul(K3, G)[0]))))
    out.append(("qx", hexs(be(Q[0]))))
    out.append(("qy", hexs(be(Q[1]))))
    # The degenerate cases. Every one is a case a random pair of points never reaches, and
    # the model showed each is invisible to a self-consistency check.
    out.append(("add_pp", hexs(be(M.aff_add(Q, Q)[0]))))     # P + P must fall back to doubling
    out.append(("add_neg", "0"))                             # P + (-P) is infinity
    out.append(("add_inf", hexs(be(Q[0]))))                  # P + O is P
    out.append(("dbl_inf", "0"))                             # 2O is O
    # u1*G + u2*Q, the shape verification actually computes.
    sh = M.aff_add(M.aff_mul(U1, G), M.aff_mul(U2, Q))
    out.append(("shamir", hexs(be(sh[0]))))
    # A point with Z != 1 feeding an addition, so the Z-normalisation is exercised rather
    # than skipped by every operand arriving affine.
    out.append(("add_scaled", hexs(be(M.aff_add(M.aff_mul(4, Q), Q)[0]))))

    # --- the field and the scalar ring ---
    a = 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef
    out.append(("inv", hexs(be(pow(a, P - 2, P)))))
    out.append(("modn", hexs(be(U1 * U2 % N))))

    # --- the on-curve check ---
    out.append(("oncurve_g", "1"))
    out.append(("oncurve_q", "1"))
    out.append(("oncurve_bad", "0"))            # y + 1
    out.append(("oncurve_unreduced", "0"))      # x = p, a second encoding of zero

    # --- verification outcomes ---
    for nm in ("verify1", "verify2", "verify3"):
        out.append((nm, "1"))
    for nm in ("bad_hash", "bad_r", "bad_s", "bad_r0", "bad_s0", "bad_rn", "bad_sn",
               "bad_offcurve", "bad_swapped"):
        out.append((nm, "0"))

    # --- reading the key ---
    out.append(("pk_x", hexs(be(Q[0]))))
    out.append(("pk_compressed", "0"))
    out.append(("pk_short", "0"))
    out.append(("pk_badtag", "0"))

    # --- reading the signature ---
    out.append(("sig_r", hexs(be(FIX_R))))
    out.append(("sig_s", hexs(be(FIX_S))))
    out.append(("sig_trailing", "0"))
    out.append(("sig_nonmin", "0"))
    out.append(("sig_negative", "0"))
    out.append(("sig_short", "0"))
    out.append(("sig_three", "0"))

    # --- the constructed vectors ---
    out.append(("forge_offcurve", "0"))         # verifies unless the curve is checked
    out.append(("forge_bigs", "0"))             # verifies unless s is required below n
    out.append(("forge_inf", "0"))              # R is the point at infinity
    out.append(("oncurve_xplusp", "0"))         # a second encoding of a real point's x
    out.append(("addmod_p", "0" * 64))          # (p-1) + 1 must reduce to zero, not to p
    out.append(("gy2", hexs(be(M.aff_add(G, G)[1]))))   # a y read back from Z != 1
    return out


def emit():
    r1, s1 = sign(MSG1)
    r2, s2 = sign(MSG2)
    r3, s3 = sign(MSG3)

    a = []
    p = a.append
    p('''// tests/p256test.kr — GENERATED by tools/gen_p256test.py. Do not edit by hand.
//
// NO EXPECTED VALUE LIVES HERE. Every point is checked against tools/p256_model.py's
// AFFINE implementation -- plain Python integers, no Jacobian coordinates and no Montgomery
// domain -- which is the only witness that can catch a redundant-representation bug. The
// signatures are real ECDSA made by python-cryptography under a fixed private scalar.
//
// THE SIGNATURES ARE NOT REPRODUCIBLE and are not meant to be: ECDSA picks a random k, so
// these bytes were made once, at generation time, and the reference asserts only whether
// they verify. Anything asserted as HEX is derived from fixed inputs instead.

fn p256_hexrow(uint64 name, uint64 p, uint64 n) {
    puts("p256 "); puts(name); puts(": ")
    uint64 i = 0
    while i < n { put_hex2(load8(p + i)); i = i + 1 }
    nl()
}

fn p256_numrow(uint64 name, uint64 v) {
    puts("p256 "); puts(name); puts(": "); print(v); nl()
}

// Print a point's affine x, or 0 if it is the point at infinity -- which is how the
// degenerate rows below say "infinity" without inventing a sentinel that could collide
// with a real coordinate.
fn p256_ptrow(uint64 name, uint64 pt) {
    u8[32] xb
    u8[32] yb
    if pt_to_affine(xb, yb, pt) == 0 {
        p256_numrow(name, 0)
        return
    }
    p256_hexrow(name, xb, 32)
}

// k*G as a point, by double-and-add over the scalar's bytes. This is the test's OWN ladder,
// deliberately not p256_shamir: a bug shared between the ladder under test and the ladder
// computing the expected value would cancel out.
fn p256_mulg(uint64 out, uint64 kb) {
    u64[8] gx
    u64[8] gy
    u8[192] base
    bn_from_bytes(gx, 8, p256_gx_bytes(), 32)
    bn_from_bytes(gy, 8, p256_gy_bytes(), 32)
    fe_enter(gx, gx)
    fe_enter(gy, gy)
    pt_from_affine(base, gx, gy)
    pt_set_inf(out)
    uint64 i = 0
    while i < 256 {
        pt_double(out, out)
        if ((load8(kb + (i >> 3)) >> (7 - (i & 7))) & 1) == 1 { pt_add(out, out, base) }
        i = i + 1
    }
}

// Print a point's affine y. Only x is printed elsewhere, which left the y half of the
// affine conversion untested: every point handed to pt_to_affine by those rows arrives
// with Z = 1, where dividing by Z^2 and by Z^3 give the same answer.
fn p256_ptrow_y(uint64 name, uint64 pt) {
    u8[32] xb
    u8[32] yb
    if pt_to_affine(xb, yb, pt) == 0 {
        p256_numrow(name, 0)
        return
    }
    p256_hexrow(name, yb, 32)
}

// Verify with an EXPLICIT hash rather than hashing a message.
//
// This is what the constructed vectors need. A forgery is built by choosing u1 and u2 and
// working backwards to r, s and e -- so e is an OUTPUT of the construction and no message
// hashes to it. Going through SHA-256 would make these vectors unbuildable, which is
// exactly why the checks they exercise had no vector before.
fn p256_verify_raw_row(uint64 name, uint64 qx, uint64 qy, uint64 h,
                       uint64 rb, uint64 rlen, uint64 sb, uint64 slen) {
    p256_numrow(name, p256_ecdsa_verify(qx, qy, h, rb, rlen, sb, slen))
}

fn p256_verify_row(uint64 name, uint64 qb, uint64 msg, uint64 mlen,
                   uint64 sig, uint64 slen) {
    u8[32] qx
    u8[32] qy
    u8[32] h
    u8[8] rp
    u8[8] rl
    u8[8] sp
    u8[8] sl
    if p256_pubkey_parse(qb, 65, qx, qy) == 0 {
        p256_numrow(name, 0)
        return
    }
    if p256_sig_parse(sig, slen, rp, rl, sp, sl) == 0 {
        p256_numrow(name, 0)
        return
    }
    sha256_hash(msg, mlen, h)
    p256_numrow(name, p256_ecdsa_verify(qx, qy, h, load64(rp), load64(rl),
                                        load64(sp), load64(sl)))
}

fn cmd_p256test() {
    if p256_ctx_init() == 0 {
        puts("P256TEST CTX FAILED"); nl()
        return
    }
''')

    # --- point arithmetic ---
    p('    // --- point arithmetic, every row against the affine witness ---')
    p('    u8[192] pg')
    p('    u8[192] tmp')
    p('    u8[192] tmp2')
    p('    u64[8] gx')
    p('    u64[8] gy')
    p('    bn_from_bytes(gx, 8, p256_gx_bytes(), 32)')
    p('    bn_from_bytes(gy, 8, p256_gy_bytes(), 32)')
    p('    fe_enter(gx, gx)')
    p('    fe_enter(gy, gy)')
    p('    pt_from_affine(pg, gx, gy)')
    p('')
    p('    pt_double(tmp, pg)')
    p('    p256_ptrow("gx2", tmp)')
    p('    // The y of the SAME point. Every other row prints x alone, and each of those')
    p('    // points arrives with Z = 1, where dividing by Z^2 and by Z^3 agree -- so the y')
    p('    // half of the affine conversion had no witness at all until this row.')
    p('    p256_ptrow_y("gy2", tmp)')
    p('    pt_add(tmp2, tmp, pg)')
    p('    p256_ptrow("gx3", tmp2)')
    p('')
    for nm, k in (("gk1", K1), ("gk2", K2), ("gk3", K3)):
        p('    p256_mulg(tmp, %s)' % kr_lit(be(k)))
        p('    p256_ptrow("%s", tmp)' % nm)
    p('')
    p('    // The public key, as a point, and its coordinates read back.')
    p('    u8[192] pq')
    p('    u64[8] qxf')
    p('    u64[8] qyf')
    p('    bn_from_bytes(qxf, 8, %s, 32)' % kr_lit(be(Q[0])))
    p('    bn_from_bytes(qyf, 8, %s, 32)' % kr_lit(be(Q[1])))
    p('    fe_enter(qxf, qxf)')
    p('    fe_enter(qyf, qyf)')
    p('    pt_from_affine(pq, qxf, qyf)')
    p('    p256_ptrow("qx", pq)')
    p('    u8[32] qxb')
    p('    u8[32] qyb')
    p('    pt_to_affine(qxb, qyb, pq)')
    p('    p256_hexrow("qy", qyb, 32)')
    p('')
    p('    // THE DEGENERATE CASES. A random pair of points reaches none of these, and each')
    p('    // one is a division by zero or a lost point if the formula misses it.')
    p('    pt_add(tmp, pq, pq)')
    p('    p256_ptrow("add_pp", tmp)                    // must agree with doubling')
    p('    u8[192] pneg')
    p('    pt_copy(pneg, pq)')
    p('    bn_zero(pt_y(pneg), 8)')
    p('    fe_sub(pt_y(pneg), pt_y(pq))                 // -P: negate y in the field')
    p('    pt_add(tmp, pq, pneg)')
    p('    p256_ptrow("add_neg", tmp)                   // infinity')
    p('    u8[192] pinf')
    p('    pt_set_inf(pinf)')
    p('    pt_add(tmp, pq, pinf)')
    p('    p256_ptrow("add_inf", tmp)                   // P')
    p('    pt_double(tmp, pinf)')
    p('    p256_ptrow("dbl_inf", tmp)                   // still infinity')
    p('')
    p('    // A left operand whose Z is not 1, so the Z-normalisation runs for real.')
    p('    pt_double(tmp, pq)')
    p('    pt_double(tmp, tmp)                          // 4P, with Z != 1')
    p('    pt_add(tmp2, tmp, pq)')
    p('    p256_ptrow("add_scaled", tmp2)')
    p('')
    p('    // Shamir, the shape verification actually computes.')
    p('    u64[8] u1')
    p('    u64[8] u2')
    p('    bn_from_bytes(u1, 8, %s, 32)' % kr_lit(be(U1)))
    p('    bn_from_bytes(u2, 8, %s, 32)' % kr_lit(be(U2)))
    p('    p256_shamir(tmp, u1, u2, qxf, qyf)')
    p('    p256_ptrow("shamir", tmp)')
    p('')
    # --- field ---
    a_val = 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef
    p('    // --- the field and the scalar ring ---')
    p('    u64[8] fa')
    p('    u64[8] fb')
    p('    u8[32] fout')
    p('    bn_from_bytes(fa, 8, %s, 32)' % kr_lit(be(a_val)))
    p('    fe_enter(fa, fa)')
    p('    fe_inv(fb, fa)')
    p('    fe_leave(fb, fb)')
    p('    bn_to_bytes(fout, 32, fb, 8)')
    p('    p256_hexrow("inv", fout, 32)')
    p('    modn_mul(fa, u1, u2)')
    p('    bn_to_bytes(fout, 32, fa, 8)')
    p('    p256_hexrow("modn", fout, 32)')
    p('')
    # --- on curve ---
    p('    // --- the on-curve check ---')
    p('    p256_numrow("oncurve_g", p256_on_curve(%s, %s))'
      % (kr_lit(be(GX)), kr_lit(be(GY))))
    p('    p256_numrow("oncurve_q", p256_on_curve(%s, %s))'
      % (kr_lit(be(Q[0])), kr_lit(be(Q[1]))))
    p('    p256_numrow("oncurve_bad", p256_on_curve(%s, %s))'
      % (kr_lit(be(Q[0])), kr_lit(be((Q[1] + 1) % P))))
    p('    // x = p exactly: a second encoding of zero, and a value the field must refuse')
    p('    // rather than reduce, or two different keys verify the same signatures.')
    p('    p256_numrow("oncurve_unreduced", p256_on_curve(%s, %s))'
      % (kr_lit(be(P)), kr_lit(be(Q[1]))))
    p('')
    # --- verification ---
    qb = uncompressed(Q)
    p('    // --- verification, against real python-cryptography signatures ---')
    for nm, msg, (r, s) in (("verify1", MSG1, (r1, s1)),
                            ("verify2", MSG2, (r2, s2)),
                            ("verify3", MSG3, (r3, s3))):
        p('    p256_verify_row("%s", %s, %s, %d, %s, %d)'
          % (nm, kr_lit(qb), kr_lit(msg), len(msg), kr_lit(der_sig(r, s)), len(der_sig(r, s))))
    p('')
    p('    // A signature over a DIFFERENT message: the arithmetic is intact and only the')
    p('    // hash disagrees, which is the forgery a missing final comparison would accept.')
    p('    p256_verify_row("bad_hash", %s, %s, %d, %s, %d)'
      % (kr_lit(qb), kr_lit(MSG2), len(MSG2), kr_lit(der_sig(r1, s1)), len(der_sig(r1, s1))))
    for nm, rr, ss in (("bad_r", (r1 + 1) % N, s1), ("bad_s", r1, (s1 + 1) % N)):
        sg = der_sig(rr, ss)
        p('    p256_verify_row("%s", %s, %s, %d, %s, %d)'
          % (nm, kr_lit(qb), kr_lit(MSG1), len(MSG1), kr_lit(sg), len(sg)))
    p('    // r and s at the two ends of the legal range. Zero has no inverse and n is')
    p('    // congruent to zero; an honest signer produces neither.')
    for nm, rr, ss in (("bad_r0", 0, s1), ("bad_s0", r1, 0),
                       ("bad_rn", N, s1), ("bad_sn", r1, N)):
        sg = der_sig(rr, ss)
        p('    p256_verify_row("%s", %s, %s, %d, %s, %d)'
          % (nm, kr_lit(qb), kr_lit(MSG1), len(MSG1), kr_lit(sg), len(sg)))
    p('    // A key off the curve, and a key whose coordinates are SWAPPED -- the second is')
    p('    // still 65 well-formed bytes, so only the curve equation can object.')
    sg1 = der_sig(r1, s1)
    p('    p256_verify_row("bad_offcurve", %s, %s, %d, %s, %d)'
      % (kr_lit(b"\x04" + be(Q[0]) + be((Q[1] + 1) % P)), kr_lit(MSG1), len(MSG1),
         kr_lit(sg1), len(sg1)))
    p('    p256_verify_row("bad_swapped", %s, %s, %d, %s, %d)'
      % (kr_lit(b"\x04" + be(Q[1]) + be(Q[0])), kr_lit(MSG1), len(MSG1),
         kr_lit(sg1), len(sg1)))
    p('')
    # --- key parsing ---
    p('    // --- reading the key out of a SubjectPublicKeyInfo bit string ---')
    p('    u8[32] kx')
    p('    u8[32] ky')
    p('    if p256_pubkey_parse(%s, 65, kx, ky) == 1 {' % kr_lit(qb))
    p('        p256_hexrow("pk_x", kx, 32)')
    p('    } else {')
    p('        p256_numrow("pk_x", 0)')
    p('    }')
    p('    // A COMPRESSED point is refused rather than decompressed: recovering y means a')
    p('    // square root, and no TLS server sends one.')
    p('    p256_numrow("pk_compressed", p256_pubkey_parse(%s, 33, kx, ky))'
      % kr_lit(b"\x02" + be(Q[0])))
    p('    p256_numrow("pk_short", p256_pubkey_parse(%s, 64, kx, ky))'
      % kr_lit(b"\x04" + be(Q[0]) + be(Q[1])[:31]))
    p('    p256_numrow("pk_badtag", p256_pubkey_parse(%s, 65, kx, ky))'
      % kr_lit(b"\x05" + be(Q[0]) + be(Q[1])))
    p('')
    # --- signature parsing ---
    p('    // --- reading the signature, which is a DER SEQUENCE of two signed INTEGERs ---')
    p('    u8[8] rp')
    p('    u8[8] rl')
    p('    u8[8] sp')
    p('    u8[8] sl')
    fixsig = der_sig(FIX_R, FIX_S)
    p('    if p256_sig_parse(%s, %d, rp, rl, sp, sl) == 1 {' % (kr_lit(fixsig), len(fixsig)))
    p('        u8[32] rb')
    p('        u8[32] sb')
    p('        bn_zero(rb, 4)')
    p('        bn_zero(sb, 4)')
    p('        // Left-pad to 32 bytes, so the row is a fixed width whatever the DER length.')
    p('        uint64 i = 0')
    p('        while i < load64(rl) { store8(rb + 32 - load64(rl) + i, load8(load64(rp) + i)); i = i + 1 }')
    p('        i = 0')
    p('        while i < load64(sl) { store8(sb + 32 - load64(sl) + i, load8(load64(sp) + i)); i = i + 1 }')
    p('        p256_hexrow("sig_r", rb, 32)')
    p('        p256_hexrow("sig_s", sb, 32)')
    p('    } else {')
    p('        p256_numrow("sig_r", 0)')
    p('        p256_numrow("sig_s", 0)')
    p('    }')
    trailing = fixsig + b"\x00"
    p('    // A trailing byte means a second encoding of the same signature exists.')
    p('    p256_numrow("sig_trailing", p256_sig_parse(%s, %d, rp, rl, sp, sl))'
      % (kr_lit(trailing), len(trailing)))
    nonmin = der_tlv(0x30, der_tlv(0x02, b"\x00\x01") + der_int(FIX_S))
    p('    // A leading zero in front of a byte whose top bit is CLEAR is not minimal DER.')
    p('    p256_numrow("sig_nonmin", p256_sig_parse(%s, %d, rp, rl, sp, sl))'
      % (kr_lit(nonmin), len(nonmin)))
    neg = der_tlv(0x30, der_tlv(0x02, b"\x80\x01") + der_int(FIX_S))
    p('    // A negative INTEGER is not a signature value.')
    p('    p256_numrow("sig_negative", p256_sig_parse(%s, %d, rp, rl, sp, sl))'
      % (kr_lit(neg), len(neg)))
    short = der_tlv(0x30, der_int(FIX_R))
    p('    // One integer where there must be two.')
    p('    p256_numrow("sig_short", p256_sig_parse(%s, %d, rp, rl, sp, sl))'
      % (kr_lit(short), len(short)))
    p('')
    three = der_tlv(0x30, der_int(FIX_R) + der_int(FIX_S) + der_int(1))
    p('    // Three integers where there must be two. The TRAILING check is what refuses')
    p('    // this, and the one-integer row above cannot reach that check at all.')
    p('    p256_numrow(\"sig_three\", p256_sig_parse(%s, %d, rp, rl, sp, sl))'
      % (kr_lit(three), len(three)))
    p('')
    p('    // --- CONSTRUCTED VECTORS: the checks no honest signature reaches ----------')
    p('    //')
    p('    // Each of these exists because a mutant DELETING the check it exercises')
    p('    // survived every real signature. A correct signature satisfies checks that')
    p('    // are not being made, so the vector has to be built to break one rule.')
    p('')
    p('    // A key OFF the curve, with a signature that verifies under it. Choose u1 and')
    p('    // u2 first, then r = (u1*G + u2*Q).x, s = r/u2, e = u1*s: the verifier recovers')
    p('    // the chosen u1 and u2 and lands on the same R. Only the curve equation objects.')
    p('    p256_verify_raw_row(\"forge_offcurve\", %s, %s, %s, %s, 32, %s, 32)'
      % (kr_lit(be(OFFCURVE_Q[0])), kr_lit(be(OFFCURVE_Q[1])), kr_lit(be(OFFCURVE_E)),
         kr_lit(be(OFFCURVE_R)), kr_lit(be(OFFCURVE_S))))
    p('')
    p('    // s = n + 12345: congruent to a valid s, so every reduction downstream agrees')
    p('    // and the arithmetic verifies. Only the range check can object.')
    p('    p256_verify_raw_row(\"forge_bigs\", %s, %s, %s, %s, 32, %s, 32)'
      % (kr_lit(be(Q[0])), kr_lit(be(Q[1])), kr_lit(be(BIGS_E)),
         kr_lit(be(BIGS_R)), kr_lit(be(BIGS_S))))
    p('')
    p('    // R lands on the point at infinity: u1 + u2*d == 0 mod n, which reduces to')
    p('    // e == -r*d and so needs the private scalar to arrange. Nothing else in the')
    p('    // suite reaches that path. It does NOT kill the mutant that ignores the')
    p('    // infinity result -- that one reads an unwritten buffer, so killing it would')
    p('    // mean predicting stack garbage -- but the path is executed and pinned here.')
    p('    p256_verify_raw_row("forge_inf", %s, %s, %s, %s, 32, %s, 32)'
      % (kr_lit(be(Q[0])), kr_lit(be(Q[1])), kr_lit(be(INF_E)),
         kr_lit(be(INF_R)), kr_lit(be(INF_S))))
    p('')
    p('    // A REAL curve point whose x is written as x + p. Congruent, so a verifier')
    p('    // that reduces instead of refusing sees a point that is on the curve -- and')
    p('    // one key then has two encodings, which is two pins for one server. Only a')
    p('    // point with a tiny x can be written this way: x + p needs 257 bits for')
    p('    // anything larger, which is why this point had to be searched for.')
    p('    p256_numrow(\"oncurve_xplusp\", p256_on_curve(%s, %s))'
      % (kr_lit(be(SMALL_X + P)), kr_lit(be(SMALL_Y))))
    p('')
    p('    // (p-1) + 1 must be zero, not p. The only input that can tell a reduction on')
    p('    // \"greater than or equal\" from one on \"strictly greater\".')
    p('    u64[8] ea')
    p('    u64[8] eb')
    p('    bn_from_bytes(ea, 8, %s, 32)' % kr_lit(be(P - 1)))
    p('    bn_from_bytes(eb, 8, %s, 32)' % kr_lit(be(1)))
    p('    bn_add_mod(ea, eb, p256_p_l, 8)')
    p('    bn_to_bytes(fout, 32, ea, 8)')
    p('    p256_hexrow(\"addmod_p\", fout, 32)')
    p('')
    p('    puts(\"P256TEST DONE\"); nl()')
    p('}')
    return "\n".join(a) + "\n"


def main():
    if "--emit" in sys.argv:
        sys.stdout.write(emit())
    elif "--ref" in sys.argv:
        for name, val in rows():
            print("p256 %s: %s" % (name, val))
    else:
        sys.stderr.write(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
