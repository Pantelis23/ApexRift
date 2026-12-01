#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build the pinned KernRift compiler that ApexRift is verified against.
#
# Chain: a released krc binary (SEED) compiles the PINNED source, and the
# self-compiled result is what builds ApexRift. The seed is only a bootstrap
# rung -- it is never the compiler under test, which matters because the pinned
# source contains fixes the newest release does not (see ci/KERNRIFT_PIN).
#
# Prints the absolute path of the built compiler on stdout as its LAST line, so
# callers can do:  KRC="$(ci/bootstrap-krc.sh | tail -1)"
# Everything else goes to stderr to keep that contract clean.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${KRC_BUILD_DIR:-$DIR/.krc}"

# shellcheck disable=SC2046
eval $(grep -E '^[A-Z_]+=' "$DIR/KERNRIFT_PIN")
: "${KERNRIFT_REPO:?}" "${KERNRIFT_REF:?}" "${SEED_RELEASE:?}" "${SEED_ASSET:?}"

mkdir -p "$OUT"
KR="$OUT/kernrift"
SEED="$OUT/seed-krc"

if [ ! -x "$SEED" ]; then
    echo "=== fetching seed compiler $SEED_RELEASE/$SEED_ASSET ===" >&2
    # Unauthenticated so CI needs no token for this public repo. Follows
    # redirects; --fail so an HTTP error body is never saved as if it were a
    # binary.
    #
    # RETRIES ARE NOT OPTIONAL HERE. GitHub's release-asset storage returns
    # transient 503s and drops connections: observed twice within an hour --
    # `curl: (56) Connection died` locally, and five consecutive 503s in
    # KernRift's own CI, which failed a build that had nothing wrong with it.
    # KernRift's workflow hardened its equivalent download for exactly this;
    # this script shipped without it and would have inherited the same red run.
    # --retry-all-errors is the load-bearing flag: plain --retry ignores a 503
    # that arrives as a well-formed HTTP response.
    #
    # NO FIXED --retry-delay. With one, five retries spanned 15 s, and on
    # 2026-12-01 the public repo's first CI run got six 500s inside that window
    # and failed with nothing wrong (the same URL answered 200 minutes later).
    # Without it curl backs off exponentially (1, 2, 4 ... s), so eight retries
    # ride out about four minutes of a bad patch; --retry-max-time caps it.
    curl --fail --location --silent --show-error \
         --retry 8 --retry-max-time 300 --retry-all-errors --connect-timeout 15 \
         -o "$SEED.tmp" \
        "https://github.com/Heniokhos-Systems/KernRift/releases/download/$SEED_RELEASE/$SEED_ASSET"
    # Sanity-check before trusting it as a compiler: an ELF of a plausible size.
    # Without this a truncated or error-page download becomes a confusing
    # "cannot execute binary file" several steps later.
    SEED_SZ=$(wc -c < "$SEED.tmp")
    SEED_MAGIC=$(head -c 4 "$SEED.tmp" | xxd -p)
    if [ "$SEED_MAGIC" != "7f454c46" ] || [ "$SEED_SZ" -lt 1048576 ]; then
        echo "seed download is not a valid ELF: size=$SEED_SZ magic=0x$SEED_MAGIC" >&2
        rm -f "$SEED.tmp"
        exit 1
    fi
    chmod +x "$SEED.tmp"
    mv "$SEED.tmp" "$SEED"
fi
"$SEED" --version >&2

if [ ! -d "$KR/.git" ]; then
    echo "=== cloning KernRift ===" >&2
    git clone -q --filter=blob:none --no-checkout "$KERNRIFT_REPO" "$KR"
fi
echo "=== checking out pinned $KERNRIFT_REF ===" >&2
# Skip the fetch when the cache already has the commit AND its trees/blobs.
# This is a blob:none partial clone, so a bare `cat-file -t` on the commit is
# not enough -- the objects the checkout needs may still be absent and would be
# demand-fetched from the promisor remote mid-checkout. `rev-list --objects`
# forces that resolution now, so a success here means the checkout cannot go
# back to the network.
#
# Worth having beyond offline convenience: a warm cache otherwise re-hits GitHub
# on every run, and that fetch is exactly what failed here (curl 92, then DNS).
if git -C "$KR" rev-list --objects -1 "$KERNRIFT_REF" >/dev/null 2>&1; then
    echo "    (already in cache; no fetch)" >&2
else
    git -C "$KR" fetch -q --depth 1 origin "$KERNRIFT_REF"
fi
git -C "$KR" checkout -q --detach "$KERNRIFT_REF"

mkdir -p "$KR/build"
KRC2="$KR/build/krc2"

# Concatenate the pinned sources using KernRift's OWN SRCS list, so this never
# drifts when a file is added there.
echo "=== generating krc.kr from pinned SRCS ===" >&2
rm -f "$KR/build/krc.kr"
make -C "$KR" build/krc.kr >&2

# AND build/kr-runner.kr, which is NOT part of the compiler and is needed
# anyway. test.sh stages `kr` on the UEFI ESP to exercise the one path that
# reaches real firmware -- the file protocol, read before ExitBootServices --
# and it looks for this file. Nothing here ever created it: the row passed only
# on residue left in the cache by some earlier run, so it SKIPPED the moment the
# cache was rebuilt, which is also what it would have done on a fresh CI clone.
# A row that quietly becomes a SKIP is worse than one that fails.
make -C "$KR" build/kr-runner.kr >&2

# Compile EXPLICITLY rather than via `make build`.
#
# `make build` decides by timestamp, and seeding build/krc2 makes it newer than
# build/krc.kr -- so on a warm cache make concludes the compiler is up to date
# and SKIPS the self-compile, silently leaving the seed in place as the
# "bootstrapped" compiler. That is the precise failure this pin exists to
# prevent: the seed release predates the @naked fix, so the whole gate would run
# on a compiler that miscompiles every IRQ stub. It bit the hard-gate job on the
# first cache hit, where it presented as every single check failing in 30ms
# because v2.9.0 cannot compile current kernel.kr at all. A loud failure that
# time; on a smaller version gap it would have been a silent flake instead.
echo "=== self-compiling pinned source with the seed ===" >&2
"$SEED" --arch=x86_64 "$KR/build/krc.kr" -o "$KR/build/krc2.new" >&2

# Verify BEFORE publishing to $KRC2. Positive proof the self-compile happened:
# a result byte-identical to the seed means it did not, and everything measured
# downstream would be about the wrong compiler.
#
# Checking before the mv is deliberate. CI caches this whole directory, so
# publishing first and validating after would leave a seed-as-krc2 on disk for
# the cache to pick up -- turning a one-run failure into a poisoned cache that
# breaks every later run until the key changes.
[ -s "$KR/build/krc2.new" ] || { echo "bootstrap produced no compiler" >&2; exit 1; }
if cmp -s "$SEED" "$KR/build/krc2.new"; then
    echo "bootstrap FAILED: built compiler is byte-identical to the seed," >&2
    echo "so the pinned source was never self-compiled. Refusing to continue." >&2
    rm -f "$KR/build/krc2.new"
    exit 1
fi
mv "$KR/build/krc2.new" "$KRC2"
chmod +x "$KRC2"
[ -x "$KRC2" ] || { echo "bootstrap produced no compiler at $KRC2" >&2; exit 1; }

# --- CARRY ON TO THE FIXED POINT --------------------------------------------
#
# THE SEED'S OUTPUT IS NOT THE COMPILER TO USE. What exists at this point is
# generation 1: the pinned source compiled by an OLD RELEASE. It runs, and it is
# not what KernRift's own suite tests -- that project verifies a bootstrap fixed
# point (krc3 == krc4) precisely because a compiler built by a different
# compiler can differ from one built by itself.
#
# THIS IS NOT THEORETICAL AND IT WAS MEASURED HERE. At pin 4403bb6 the gen-1
# compiler and the fixed point produce DIFFERENT kernel.kr images -- md5
# 2a1334c3... against 513c5999... -- from byte-identical source. The gate passed
# either way, which is the problem: nothing distinguished them, and the one being
# shipped was the one nobody upstream had run a test against.
#
# One more rung converges: gen2 here is byte-identical to the fixed point built
# by `make build` in a KernRift working tree. The equality check below is what
# says so rather than assuming two rungs are always enough.
echo "=== self-compiling again, to the fixed point ===" >&2
"$KRC2" --arch=x86_64 "$KR/build/krc.kr" -o "$KR/build/krc3" >&2
chmod +x "$KR/build/krc3"
"$KR/build/krc3" --arch=x86_64 "$KR/build/krc.kr" -o "$KR/build/krc4" >&2
if ! cmp -s "$KR/build/krc3" "$KR/build/krc4"; then
    echo "bootstrap FAILED: no fixed point -- krc3 != krc4." >&2
    echo "  A compiler that does not reproduce itself cannot be pinned: the" >&2
    echo "  bytes ApexRift is built with would depend on which rung was taken." >&2
    exit 1
fi
mv "$KR/build/krc3" "$KRC2"
chmod +x "$KRC2"
rm -f "$KR/build/krc4"

"$KRC2" --version >&2
echo "$KRC2"
