#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for core/blockdev_crypt.kr -- the volume encryption LAYER.
#
# crypto/xts.kr has its own campaign and its own published vectors. This one is
# about the layer, where the assertions are much easier to satisfy vacuously:
# almost every row in crypttest would pass on a layer that encrypted NOTHING.
# Reads would return what writes put there, the offset would be right, lock and
# unlock would behave. An identity function passes all of it.
#
# So the mutants split into two kinds. Some remove the encryption and require
# the "the device does NOT contain the plaintext" rows to fail; the rest break
# the key handling and require the refusals to stop refusing. Together they pin
# the layer between "encrypts nothing" and "accepts anything".
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F=core/blockdev_crypt.kr
cp "$F" /tmp/bdcrypt.orig
restore() { cp /tmp/bdcrypt.orig "$F"; }
trap restore EXIT
KILLED=0; SURVIVED=0
OUT=/tmp/mut-cryptfs.txt

run_case() {
    local name="$1"
    if ! ./build.sh >/tmp/mut-cryptfs-build.txt 2>&1; then
        echo "  $name: killed (build failed: $(grep -m1 'error:' /tmp/mut-cryptfs-build.txt | head -c 100))"
        KILLED=$((KILLED+1)); return
    fi
    printf '\ncrypttest\npoweroff\n' | timeout 90 qemu-system-x86_64 -no-reboot \
        -display none -serial stdio -kernel "$DIR/apexrift.img" 2>/dev/null \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$OUT"
    if grep -a -q 'CRYPTTEST OK' "$OUT"; then
        echo "  $name: SURVIVED -- crypttest still reports OK"
        SURVIVED=$((SURVIVED+1))
    elif grep -a -q 'CRYPTTEST FAILED' "$OUT"; then
        echo "  $name: killed ($(grep -a -c 'CRYPTTEST FAIL:' "$OUT") rows failed)"
        grep -a 'CRYPTTEST FAIL:' "$OUT" | head -3 | sed 's/^/      /'
        KILLED=$((KILLED+1))
    else
        echo "  $name: killed (the kernel never reported)"
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline ==="
restore
./build.sh >/tmp/mut-cryptfs-build.txt 2>&1 || { echo "  baseline: BUILD FAILED"; exit 1; }
printf '\ncrypttest\npoweroff\n' | timeout 90 qemu-system-x86_64 -no-reboot \
    -display none -serial stdio -kernel "$DIR/apexrift.img" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$OUT"
grep -a -q 'CRYPTTEST OK' "$OUT" || { echo "  baseline: FAIL -- a clean tree does not pass"; exit 1; }
BASEN="$(grep -a -m1 'crypttest passed' "$OUT" | grep -o '[0-9]*$')"
echo "  baseline: PASS ($BASEN assertions)"
[ -n "$BASEN" ] && [ "$BASEN" -ge 30 ] || { echo "  baseline: FAIL -- too few rows ran"; exit 1; }
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# M1 -- THE LAYER STOPS ENCRYPTING. Writes go to the device verbatim. Every
# functional row still passes; only the rows that read the RAW device can tell.
echo "=== M1: the layer writes plaintext to the device ==="
restore
python3 - <<'M1PY'
p='core/blockdev_crypt.kr'; s=open(p).read()
old = """    if xts_encrypt(dev, buf, BDC_IO, BLOCK_SIZE) == 0 { return 0 }
    return bd_raw_write(dev, BDC_IO)"""
new = """    return bd_raw_write(dev, buf)"""
assert s.count(old)==1
s = s.replace(old,new)
old2 = """    if xts_decrypt(dev, BDC_IO, buf, BLOCK_SIZE) == 0 {
        if buf != 0 { memset(buf, 0, BLOCK_SIZE) }
        return 0
    }
    return 1"""
new2 = """    uint64 i = 0
    while i < BLOCK_SIZE { store8(buf + i, load8(BDC_IO + i))  i = i + 1 }
    return 1"""
assert s.count(old2)==1
open(p,'w').write(s.replace(old2,new2))
M1PY
run_case M1

# M2 -- the data unit number ignores the block, so one keystream covers the
# whole volume and two identical plaintext blocks are identical on disk.
echo "=== M2: every block is encrypted as data unit 0 ==="
restore
sed -i 's|    uint64 dev = n + CRYPT_HDR_BLOCKS|    uint64 dev = 0|g' "$F"   # lines: 2
grep -q 'uint64 dev = 0' "$F" || { echo "  M2 did not apply"; exit 2; }
run_case M2

# M3 -- the wrong passphrase is accepted, because the unwrap's return is not
# checked. THE ROW THIS BREAKS IS THE ONE THAT MATTERS MOST for an operator:
# a wrong passphrase would install a wrong key and the volume would look
# corrupt rather than locked.
echo "=== M3: the key unwrap result is ignored ==="
restore
python3 - <<'M3PY'
p='core/blockdev_crypt.kr'; s=open(p).read()
old = """    if aes_key_unwrap(BDC_KEK, BDC_BUF + CH_WRAPPED, 4, BDC_VOLKEY) == 0 {
        bdc_wipe_keys()
        bdc_locked = 1
        return ar_set_err(E_CRYPT_PASSPHRASE)
    }"""
new = """    aes_key_unwrap(BDC_KEK, BDC_BUF + CH_WRAPPED, 4, BDC_VOLKEY)"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
M3PY
run_case M3

# M4 -- locking drops the key but leaves the layer installed and claims to be
# unlocked, so the filesystem keeps reading through a layer with no key.
echo "=== M4: lock does not lock ==="
restore
python3 - <<'M4PY'
p='core/blockdev_crypt.kr'; s=open(p).read()
old = """fn bdc_lock() {
    bdc_wipe_keys()
    bdc_locked = 1
    bd_crypt_remove()
}"""
new = """fn bdc_lock() {
    bdc_wipe_keys()
    bdc_locked = 1
}"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
M4PY
run_case M4

# M5 -- the header does not cost a block, so the filesystem's block 0 IS the
# header. Silent: the volume works right up until the filesystem writes its
# superblock over the crypto header and the next boot cannot unlock it.
echo "=== M5: the filesystem overlaps the crypto header ==="
restore
sed -i 's|^static uint64 CRYPT_HDR_BLOCKS = 1$|static uint64 CRYPT_HDR_BLOCKS = 0|' "$F"
grep -q 'CRYPT_HDR_BLOCKS = 0' "$F" || { echo "  M5 did not apply"; exit 2; }
run_case M5

# M6 -- a refused read leaves the caller's buffer alone, so the previous block's
# PLAINTEXT stays in it. This is the row that exists because a stale buffer is
# how one block's contents get parsed as another's.
echo "=== M6: a locked read leaves the buffer untouched ==="
restore
python3 - <<'M6PY'
p='core/blockdev_crypt.kr'; s=open(p).read()
old = """    if bdc_locked != 0 { if buf != 0 { memset(buf, 0, BLOCK_SIZE) }  return ar_set_err(E_CRYPT_LOCKED) }"""
new = """    if bdc_locked != 0 { return ar_set_err(E_CRYPT_LOCKED) }"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
M6PY
run_case M6

# M7 -- zeroing writes raw zeroes instead of an encrypted zero, so a "zeroed"
# block reads back as 4096 bytes of noise. A filesystem whose bitmap block comes
# back as noise is quietly, comprehensively wrong.
echo "=== M7: zeroing bypasses the cipher ==="
restore
python3 - <<'M7PY'
p='core/blockdev_crypt.kr'; s=open(p).read()
old = """    memset(BDC_BUF, 0, BLOCK_SIZE)
    return bdc_write(n, BDC_BUF)"""
new = """    memset(BDC_BUF, 0, BLOCK_SIZE)
    return bd_raw_write(n + CRYPT_HDR_BLOCKS, BDC_BUF)"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
M7PY
run_case M7

restore
./build.sh >/tmp/mut-cryptfs-build.txt 2>&1
echo "=== $KILLED killed / $SURVIVED survived ==="
[ "$SURVIVED" -eq 0 ]
