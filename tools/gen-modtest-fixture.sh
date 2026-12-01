#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Regenerate tests/fixtures/mod_e2e_fixture.kr -- a real krc-produced ARX MODULE,
# committed as source so the gate can load it without needing a compiler.
#
# Same arrangement, and the same reason, as tools/gen-arx-fixture.sh: ApexRift's
# CI pins a KernRift commit, and committing the bytes decouples the gate from
# the pin. Only REGENERATING needs the compiler.
#
# WHAT THIS FIXTURE PROVES THAT A HAND-BUILT ONE COULD NOT. A hand-assembled
# payload can be made to return a constant, which shows the loader validates,
# copies and enters. It cannot show that a module still WORKS at an address the
# compiler never saw -- and a module does more of that than a program does: it
# reads its services table through a static, takes fn_addr of two of its own
# functions, hands both to the kernel, and is called back through them long
# after its init returned. Every one of those is a position-independent
# reference that the loader has to have got right.
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${KRC:-$DIR/ci/.krc/kernrift/build/krc2}"
[ -x "$KRC" ] || KRC="$DIR/../KernRift/build/krc2"
OUT="$DIR/tests/fixtures/mod_e2e_fixture.kr"
SRC="$(mktemp /tmp/mod_e2e_XXXX.kr)"
BIN="$(mktemp /tmp/mod_e2e_XXXX.arxm)"
trap 'rm -f "$SRC" "$BIN"' EXIT

cat > "$SRC" <<'KREOF'
// The gate's module. Deliberately exercises every part of the contract:
// it reads the services table, refuses a wrong ABI, registers a command,
// returns a descriptor with a working exit, and keeps state across calls.
static u64[4] gm_desc
static uint64 gm_svc = 0
static uint64 gm_calls = 0

fn gm_cmd(uint64 args) -> uint64 {
    gm_calls = gm_calls + 1
    // Returns its own call count, so the kernel can prove the callback ran and
    // that the module's statics survived the load.
    return gm_calls
}

fn gm_exit() -> uint64 { return 0 }

fn main(uint64 services) -> uint64 {
    // THE MODULE CHECKS TOO, and this is not redundant with the loader's check.
    // The loader compares the container's declared ABI against its own; this
    // compares the TABLE IT WAS ACTUALLY HANDED. They are the same number today
    // and would diverge the moment a kernel passed a table it had not updated.
    if load32(services) != 1 { return 0 }
    if load32(services + 4) < 8 { return 0 }
    gm_svc = services
    if call_ptr(load64(services + 56), "gatemod", fn_addr("gm_cmd")) == 0 { return 0 }
    gm_desc[0] = 32
    gm_desc[1] = fn_addr("gm_exit")
    gm_desc[2] = 0
    gm_desc[3] = 0
    return gm_desc
}
KREOF

# THE SECOND MODULE EXISTS BECAUSE THE FIRST ONE BEHAVES. Every check after the
# entry -- the descriptor bounds, the exit-pointer bounds, and the teardown of a
# module that has already been marked live -- is unreachable from a module that
# returns a good descriptor, so those paths were mutation-tested and SURVIVED:
# nothing in the suite ever reached them. This one returns its services pointer,
# which is kernel memory and by definition outside its own image.
SRC2="$(mktemp /tmp/mod_bad_XXXX.kr)"
BIN2="$(mktemp /tmp/mod_bad_XXXX.arxm)"
trap 'rm -f "$SRC" "$BIN" "$SRC2" "$BIN2"' EXIT
cat > "$SRC2" <<'KREOF'
// A module that passes every check the loader can make WITHOUT running it, and
// then returns a descriptor that is not inside its own image. The point is to
// reach the refusal path that only exists once a module has been entered and
// marked live -- the one that has to undo a partial load.
static uint64 bm_svc = 0
fn main(uint64 services) -> uint64 {
    bm_svc = services
    // AN ADDRESS THAT IS CANONICAL AND NOT MAPPED, chosen deliberately over a
    // merely wrong-but-readable pointer such as `services`.
    //
    // The loader makes TWO checks on a descriptor: that the fixed 32 bytes lie
    // inside the image, and then that the size it reads from them does too. The
    // second alone catches a readable pointer -- the size read out of kernel
    // memory is absurd -- so a readable one cannot tell the two apart, and the
    // mutant that deletes the FIRST check survived a fixture that returned
    // `services`. The first check's whole job is to make the read that follows
    // it safe, and only a pointer that cannot be read demonstrates that.
    //
    // 0x700000000000 is 112 TiB: below the canonical hole, so it is a legal
    // address the CPU will attempt, and far past any memory this kernel maps.
    return 0x700000000000
}
KREOF
"$KRC" --asm-strict --arch=x86_64 --target=none --emit=arxmod --mod-name=badmod --mod-abi=1 \
       --mod-version=7 "$SRC2" -o "$BIN2" >/dev/null

"$KRC" --asm-strict --arch=x86_64 --target=none --emit=arxmod --mod-name=gatemod --mod-abi=1 \
       --mod-version=42 "$SRC" -o "$BIN" >/dev/null
python3 - "$BIN" "$OUT" "$KRC" "$BIN2" <<'PY'
import sys, subprocess
binp, outp, krc, binp2 = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
d = open(binp, 'rb').read()
d2 = open(binp2, 'rb').read()
ver = subprocess.run([krc, '--version'], capture_output=True, text=True).stdout.strip()
nz = [(i, b) for i, b in enumerate(d) if b]
L = []
L.append("// GENERATED by tools/gen-modtest-fixture.sh -- do not hand-edit.")
L.append("//")
L.append("// A real krc-produced ARX MODULE (--emit=arxmod). Its init reads the")
L.append("// services table, registers a command through it, and returns a descriptor")
L.append("// holding fn_addr of its own exit -- so a correct load depends on")
L.append("// rip-relative statics and two function addresses surviving placement at an")
L.append("// address the compiler never saw.")
L.append("//")
L.append(f"// Built with: {ver}")
L.append(f"// Container: {len(d)} bytes, {len(nz)} of them nonzero (the 4096-byte header")
L.append("// region is mostly padding, so only nonzero bytes are stored below).")
L.append("")
L.append(f"static uint64 MOD_E2E_LEN = {len(d)}")
L.append("// What gm_cmd returns the first time it is called: its own call counter.")
L.append("static uint64 MOD_E2E_FIRST_CALL = 1")
L.append("static uint64 MOD_E2E_VERSION = 42")
L.append("")
L.append("// Zero the buffer, then write the bytes that are not zero.")
L.append("fn mod_e2e_build(uint64 b) -> uint64 {")
L.append(f"    memset(b, 0, {len(d)})")
for i, byte in nz:
    L.append(f"    store8(b + {i}, {byte})")
L.append(f"    return {len(d)}")
L.append("}")
L.append("")
nz2 = [(i, b) for i, b in enumerate(d2) if b]
L.append("// A module whose init returns a descriptor pointer OUTSIDE its own image --")
L.append("// its services pointer, which is kernel memory. It exists to reach the")
L.append("// refusal paths that only run after a module has been entered and marked")
L.append("// live; without it those were mutation-tested and survived, because nothing")
L.append("// in the suite ever got that far.")
L.append(f"static uint64 MOD_BAD_LEN = {len(d2)}")
L.append("fn mod_bad_build(uint64 b) -> uint64 {")
L.append(f"    memset(b, 0, {len(d2)})")
for i, byte in nz2:
    L.append(f"    store8(b + {i}, {byte})")
L.append(f"    return {len(d2)}")
L.append("}")
open(outp, 'w').write("\n".join(L) + "\n")
print(f"wrote {outp}: {len(d)} + {len(d2)} bytes, {len(nz)} + {len(nz2)} nonzero")
PY
