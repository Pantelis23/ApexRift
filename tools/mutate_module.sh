#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for core/module.kr and the module half of core/arx.kr.
#
# WHAT modtest LOOKS LIKE IT PROVES AND WHAT IT MIGHT NOT. It ends in "MODTEST
# OK" after loading a module, calling into it, unloading it, and refusing
# thirteen malformed containers. Every one of those refusals is a NEGATIVE
# assertion -- "this was refused, with this code" -- and a negative assertion
# passes for free whenever the thing it names never happens for an unrelated
# reason. A loader that refused EVERYTHING would pass all thirteen.
#
# So the mutants below split into two kinds. Some remove a check and require the
# refusal to stop happening; the rest break the happy path and require the
# module to stop working. Together they pin the loader between "refuses too
# little" and "refuses everything".
#
# THE PRIVILEGE MUTANT (M1) IS THE ONE THAT MATTERS. It makes the loader accept
# a program as a module, which is untrusted code from a user-writable
# filesystem running at kernel privilege with the kernel's service table in its
# first argument. If that mutant survives, nothing else in this campaign counts.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
M=core/module.kr
A=core/arx.kr
cp "$M" /tmp/module.orig
cp "$A" /tmp/arxmod.orig
restore() { cp /tmp/module.orig "$M"; cp /tmp/arxmod.orig "$A"; }
trap restore EXIT
KILLED=0; SURVIVED=0
OUT=/tmp/mut-mod-out.txt

# Build and run modtest, printing the failing rows.
run_case() {
    local name="$1"
    if ! ./build.sh >/tmp/mut-mod-build.txt 2>&1; then
        # A BUILD FAILURE MUST SAY WHY. "it no longer builds" is a kill that
        # names the harness rather than the code, and is indistinguishable from
        # a broken tree.
        echo "  $name: killed (build failed: $(grep -m1 'error:' /tmp/mut-mod-build.txt | head -c 110))"
        KILLED=$((KILLED+1)); return
    fi
    printf '\nmodtest\npoweroff\n' | timeout 40 qemu-system-x86_64 -no-reboot \
        -display none -serial stdio -kernel "$DIR/apexrift.img" 2>/dev/null \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$OUT"
    if grep -a -q 'MODTEST OK' "$OUT"; then
        echo "  $name: SURVIVED -- modtest still reports OK"
        SURVIVED=$((SURVIVED+1))
    elif grep -a -q 'MODTEST FAILED' "$OUT"; then
        echo "  $name: killed ($(grep -a -c 'FAIL:' "$OUT") rows failed)"
        grep -a 'FAIL:' "$OUT" | head -3 | sed 's/^/      /'
        KILLED=$((KILLED+1))
    else
        # A FAULT IS THE EXPECTED KILL FOR M5 AND ONLY FOR M5. That mutant
        # deletes the bounds check whose only job is to make the read after it
        # safe, and badmod hands back an address that cannot be read -- so the
        # kernel taking a #PF is the demonstration, not an accident. For every
        # other mutant this line means something went wrong that is not the
        # mutation, and the row deserves a second look.
        echo "  $name: killed (the kernel faulted and never reported)"
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline ==="
restore
./build.sh >/tmp/mut-mod-build.txt 2>&1 || { echo "  baseline: BUILD FAILED"; exit 1; }
printf '\nmodtest\npoweroff\n' | timeout 40 qemu-system-x86_64 -no-reboot \
    -display none -serial stdio -kernel "$DIR/apexrift.img" 2>/dev/null \
    | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b//g; s/\r//g' > "$OUT"
grep -a -q 'MODTEST OK' "$OUT" || { echo "  baseline: FAIL -- a clean tree does not pass"; exit 1; }
echo "  baseline: PASS"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

# M1 -- THE PRIVILEGE BOUNDARY. The loader stops comparing the container's claim
# against the caller's request, so a program loads as a module.
echo "=== M1: the MODULE flag is no longer checked against the request ==="
restore
python3 - <<'PY'
p='core/arx.kr'; s=open(p).read()
old="    if is_mod != arx_want_module {"
new="    if is_mod != arx_want_module && is_mod == 99 {"
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
PY
grep -q 'is_mod == 99' "$A" || { echo "  M1 did not apply"; exit 2; }
run_case M1

# M2 -- the ABI is recorded but never compared, so a module built for another
# kernel's service table is entered anyway.
echo "=== M2: the module ABI is no longer compared ==="
restore
sed -i 's|    if mod_abi\[slot\] != MOD_ABI { return mod_refuse(slot, E_MOD_ABI) }|    if mod_abi[slot] != 999 { }|' "$M"
grep -q 'mod_abi\[slot\] != 999' "$M" || { echo "  M2 did not apply"; exit 2; }
run_case M2

# M3 -- MODINFO becomes optional, so a module with nothing saying what ABI it
# wants is loaded on the strength of its flag bit alone.
echo "=== M3: MODINFO is no longer required ==="
restore
sed -i 's|        if modfound == 0 { return ar_set_err(E_MOD_NO_MODINFO) }|        if modfound == 0 { }|' "$A"
grep -q 'if modfound == 0 { }' "$A" || { echo "  M3 did not apply"; exit 2; }
run_case M3

# M4 -- the name is no longer required to terminate inside its table, which is
# the over-read this format's one variable-length field exists to prevent.
echo "=== M4: an unterminated module name is accepted ==="
restore
sed -i 's|        if term == 0 { return ar_set_err(E_MOD_NAME) }|        if term == 0 { }|' "$A"
grep -q 'if term == 0 { }' "$A" || { echo "  M4 did not apply"; exit 2; }
run_case M4

# M5 -- the descriptor is taken on the module's word: no bounds check at all.
echo "=== M5: the returned descriptor is not bounds-checked ==="
restore
python3 - <<'PY'
p='core/module.kr'; s=open(p).read()
old="""    if mod_ptr_in_image(slot, desc, MOD_DESC_MIN) == 0 {
        return mod_refuse(slot, E_MOD_DESC_RANGE)
    }"""
new="""    if mod_ptr_in_image(slot, desc, MOD_DESC_MIN) == 99 {
        return mod_refuse(slot, E_MOD_DESC_RANGE)
    }"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
PY
grep -q 'MOD_DESC_MIN) == 99' "$M" || { echo "  M5 did not apply"; exit 2; }
run_case M5

# M6 -- a module may be loaded twice under the same name. The second load
# overwrites the registry row of a module that is still running.
echo "=== M6: duplicate names are allowed ==="
restore
sed -i 's|    if mod_find(mod_name_at(slot)) < MOD_MAX { return mod_refuse(slot, E_MOD_DUPLICATE) }|    if mod_find(mod_name_at(slot)) < 0 { return mod_refuse(slot, E_MOD_DUPLICATE) }|' "$M"
grep -q 'mod_find(mod_name_at(slot)) < 0' "$M" || { echo "  M6 did not apply"; exit 2; }
run_case M6

# M7 -- unloading stops withdrawing the module's commands, so the dispatch table
# keeps a function pointer into memory that has gone back to the allocator.
echo "=== M7: rmmod leaves the module's commands registered ==="
restore
python3 - <<'PY'
p='core/module.kr'; s=open(p).read()
old="""    mod_withdraw_commands(i)
    mod_free_image(i)"""
new="""    mod_free_image(i)"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
PY
grep -q 'mod_withdraw_commands(i)' "$M" && { echo "  M7 did not apply"; exit 2; }
run_case M7

# M8 -- a failed load leaves its image allocated and its slot marked used, which
# is the leak the campaign's final sweep exists to catch.
echo "=== M8: a refused load does not free its image or its slot ==="
restore
python3 - <<'PY'
p='core/module.kr'; s=open(p).read()
old="""    mod_withdraw_commands(slot)
    mod_used[slot] = 0
    store8(mod_name_at(slot), 0)"""
new="""    mod_withdraw_commands(slot)
    store8(mod_name_at(slot), 0)"""
assert s.count(old)==1
open(p,'w').write(s.replace(old,new))
PY
run_case M8

# M9 -- THE HAPPY PATH, so the campaign cannot be satisfied by a loader that
# refuses everything. The command a module registers is credited to no module,
# so the dispatch never finds it.
echo "=== M9: a registered command records the wrong owner ==="
restore
sed -i 's|            modcmd_owner\[i\] = mod_initializing|            modcmd_owner[i] = 0|' "$M"
grep -q 'modcmd_owner\[i\] = 0' "$M" || { echo "  M9 did not apply"; exit 2; }
run_case M9

# M10 -- the other half of the happy path: the module is entered with something
# other than the services table, so its own ABI check refuses and it never
# loads. Proves the table actually reaches the module.
echo "=== M10: the module is entered without its services table ==="
restore
sed -i 's|    uint64 desc = call_ptr(entry, mod_svc_table)|    uint64 desc = call_ptr(entry, 0)|' "$M"
grep -q 'call_ptr(entry, 0)' "$M" || { echo "  M10 did not apply"; exit 2; }
run_case M10

restore
./build.sh >/tmp/mut-mod-build.txt 2>&1
echo "=== $KILLED killed / $SURVIVED survived ==="
[ "$SURVIVED" -eq 0 ]
