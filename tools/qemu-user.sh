# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-only
# Sourced, never run: the ONE place a script finds QEMU's user-mode aarch64
# emulator. Every row that runs an arm64 Linux binary on this x86_64 host goes
# through qemu_aarch64_user, so a host whose packaging names the emulator
# differently changes one function, not every call site.
#
# WHY TWO NAMES. Ubuntu's old qemu-user-static package installed
# /usr/bin/qemu-aarch64-static; from QEMU 10 (qemu-user 1:10.2.1, installed here
# 2026-11-12) there is no -static package and /usr/bin/qemu-aarch64 IS the
# static build. The test.sh rows were written against the -static name and
# went to SKIP the day the name disappeared, with the emulator still on disk.
#
# WHY IT MUST BE STATIC. The rows assume a self-contained emulator: it is the
# same binary the binfmt handler runs (F flag, opened at registration, so it
# must not need the host's loader or libraries), and a dynamic one would tie an
# arm64 row's result to whatever host libraries happen to be installed. A
# dynamic qemu-aarch64 -- what the pre-10 qemu-user package shipped under this
# very name -- is NOT accepted: the caller gets nothing and says why.
#
#   qemu_aarch64_user        sets QEMU_AARCH64 to the emulator's path and
#                            returns 0, or sets it empty and returns 1. Call it
#                            in THIS shell, not in $(...): the reason below is
#                            a variable, and a subshell would lose it.
#   QEMU_AARCH64_WHY         after a failure: one line saying what was found
qemu_aarch64_user() {
    local c p f
    QEMU_AARCH64=""; QEMU_AARCH64_WHY=""
    for c in qemu-aarch64-static qemu-aarch64; do
        p="$(command -v "$c" 2>/dev/null)" || continue
        [ -n "$p" ] || continue
        if ! command -v file >/dev/null 2>&1; then
            QEMU_AARCH64_WHY="$p found, but no file(1) to check that it is static"
            return 1
        fi
        f="$(file -bL "$p" 2>/dev/null)"
        case "$f" in
            *"statically linked"*|*"static-pie linked"*) QEMU_AARCH64="$p"; return 0 ;;
        esac
        QEMU_AARCH64_WHY="${QEMU_AARCH64_WHY:+$QEMU_AARCH64_WHY; }$p is not static ($(printf '%s' "$f" | cut -c1-60))"
    done
    [ -n "$QEMU_AARCH64_WHY" ] || QEMU_AARCH64_WHY="neither qemu-aarch64-static nor qemu-aarch64 is installed"
    return 1
}
