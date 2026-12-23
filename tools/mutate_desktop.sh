#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation gate for the desktop's six screendump rows.
#
# A PIXEL COUNT IS THE EASIEST ASSERTION IN THIS TREE TO WRITE VACUOUSLY. Every
# row here is "at least N pixels of colour C", and on a 1280x800 frame there is
# almost always at least N pixels of something -- the palette has thirteen
# colours and they are all near-greys. A row can therefore be satisfied by a
# completely different part of the screen than the one it names, which is
# exactly what happened to the title-bar row when the panel moved to the top and
# started painting 35 840 pixels of the very colour that row counted.
#
# So each mutant below breaks ONE thing the desktop draws, and the row named
# after it must fail. Every colour is a value read out of the operator's own
# ~/.config/kdeglobals; see the palette block in kernel.kr.
#
# Each round is a build plus an OVMF boot and a QMP screendump, about ninety
# seconds. The legacy ramfb path is not exercised here -- the desktop rows in
# test.sh are the UEFI ones, because that is the path with a GOP.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
F=kernel.kr
cp "$F" /tmp/kernel_desktop.orig
restore() { cp /tmp/kernel_desktop.orig "$F"; }
trap 'restore; rm -rf "$D"; rm -f "$SOCK"' EXIT
D=$(mktemp -d)
SOCK=/tmp/mut-desktop.sock
KILLED=0; SURVIVED=0

OVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
[ -r "$OVMF_CODE" ] || OVMF_CODE=/usr/share/OVMF/OVMF_CODE.fd
OVMF_VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
[ -r "$OVMF_VARS" ] || OVMF_VARS=/usr/share/OVMF/OVMF_VARS.fd
[ -r "$OVMF_CODE" ] || { echo "no OVMF firmware; skipping"; exit 0; }

KRC="$(ci/bootstrap-krc.sh 2>/dev/null | tail -1)"
[ -x "$KRC" ] || { echo "no compiler"; exit 1; }

# The same six numbers test.sh computes, from the same colours.
cat > "$D/desk.py" <<'DEOF'
import sys
PANEL_H = 28
try:
    d = open(sys.argv[1], 'rb').read()
    p = d.split(b'\n', 3); w, h = (int(v) for v in p[1].split()); px = p[3]
except Exception:
    print("0 0 0 0 0 0"); raise SystemExit
def at(x, y):
    o = (y * w + x) * 3
    return (px[o], px[o+1], px[o+2])
bg = body = tb = green = accent = 0
for y in range(h):
    base = y * w * 3
    for x in range(w):
        i = base + x * 3
        c = (px[i], px[i+1], px[i+2])
        if c == (46, 52, 64): bg += 1
        elif c == (59, 66, 82): body += 1
        elif c == (61, 174, 233): accent += 1
        # GREEN ONLY BELOW THE PANEL. ForegroundPositive is the prompt and the
        # caret -- and it is also the panel's network indicator when the link is
        # up, 59 pixels of it. Counted whole-screen, "the shell prompted" was
        # satisfied by the network applet alone: a mutant that painted the caret
        # and the prompt in another colour still scored 59 against a threshold
        # of 40. The row names the terminal, so it counts the terminal.
        if c == (163, 190, 140) and y >= PANEL_H: green += 1
        if c == (47, 52, 63) and y >= PANEL_H: tb += 1
pct = 100 * (bg + body) // (w * h)
wide = 1 if at(4, PANEL_H - 1) == (76, 86, 106) and at(w - 5, PANEL_H - 1) == (76, 86, 106) else 0
edges = set()
for y in range(50, 71):
    e = -1
    for x in range(w):
        if at(x, y) == (47, 52, 63):
            e = x
            break
    edges.add(e)
alig = 1 if edges == {25} else 0
print("%d %d %d %d %d %d" % (pct, tb, wide, green, alig, accent))
DEOF

# Boot the current tree under OVMF and print the six numbers.
measure() {
    rm -rf "$D/esp" "$D/shot.ppm"; mkdir -p "$D/esp/EFI/BOOT"
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$F" \
        -o "$D/esp/EFI/BOOT/BOOTX64.EFI" >"$D/build.txt" 2>&1 || { echo "BUILD"; return; }
    cp "$OVMF_VARS" "$D/vars.fd"; rm -f "$SOCK"
    qemu-system-x86_64 -M q35 -m 4096 -display none -qmp "unix:$SOCK,server,nowait" \
        -netdev user,id=n0 -device e1000,netdev=n0,mac=52:54:00:be:ef:01 \
        -drive "if=pflash,format=raw,unit=0,readonly=on,file=$OVMF_CODE" \
        -drive "if=pflash,format=raw,unit=1,file=$D/vars.fd" \
        -drive "format=raw,file=fat:rw:$D/esp" -serial null >/dev/null 2>&1 &
    local qp=$!
    local out="0 0 0 0 0 0"
    local i
    for i in $(seq 1 25); do
        sleep 1
        python3 - "$SOCK" "$D/shot.ppm" >/dev/null 2>&1 <<'QEOF' || continue
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
def rd(): time.sleep(0.4); return s.recv(65536)
rd(); s.send(b'{"execute":"qmp_capabilities"}\n'); rd()
s.send(('{"execute":"screendump","arguments":{"filename":"%s"}}\n' % sys.argv[2]).encode()); rd()
s.close()
QEOF
        out="$(python3 "$D/desk.py" "$D/shot.ppm" 2>/dev/null)"
        set -- $out
        # Stop as soon as the frame has settled: a nonzero accent means the
        # windows AND the panel are both painted, which is the last thing to
        # appear. Polling on pct alone would sample a half-composed frame.
        [ "${6:-0}" -gt 0 ] && break
    done
    kill "$qp" 2>/dev/null; wait "$qp" 2>/dev/null
    echo "$out"
}

run_case() {   # run_case <name> <field-index 1..6> <description>
    local name="$1" idx="$2" what="$3"
    local out; out="$(measure)"
    if [ "$out" = "BUILD" ]; then
        echo "  $name: killed (build failed: $(grep -m1 'error:' "$D/build.txt" | head -c 100))"
        KILLED=$((KILLED+1)); return
    fi
    set -- $out
    local got; eval "got=\${$idx}"
    local base; eval "base=\${BASE$idx}"
    if [ "$got" = "$base" ]; then
        echo "  $name: SURVIVED -- $what unchanged ($got), numbers: $out"
        SURVIVED=$((SURVIVED+1))
    else
        echo "  $name: killed ($what $base -> $got)"
        KILLED=$((KILLED+1))
    fi
}

echo "=== baseline ==="
restore
BASE="$(measure)"
[ "$BASE" = "BUILD" ] && { echo "  baseline: BUILD FAILED"; exit 1; }
set -- $BASE
BASE1=$1 BASE2=$2 BASE3=$3 BASE4=$4 BASE5=$5 BASE6=$6
echo "  baseline: pct=$BASE1 titlebar=$BASE2 wide=$BASE3 green=$BASE4 alig=$BASE5 accent=$BASE6"
# A BASELINE THAT DID NOT RENDER MAKES EVERY KILL BELOW MEANINGLESS: a mutant
# "killed" because the desktop never came up proves nothing about the rows.
[ "$BASE1" -ge 40 ] && [ "$BASE3" -eq 1 ] && [ "$BASE5" -eq 1 ] && [ "$BASE6" -gt 0 ] \
    || { echo "  baseline: FAIL -- a clean tree does not render"; exit 1; }
echo "  baseline: PASS"
[ -n "${MUTATE_BASELINE_ONLY:-}" ] && exit 0

echo "=== M1: window interiors stop using [Colors:View] ==="
restore
sed -i 's|    fb_rect(fbp, x, y, w, h, NORD_VIEW)                    // content|    fb_rect(fbp, x, y, w, h, rgb(0, 0, 0))|' "$F"
grep -q 'fb_rect(fbp, x, y, w, h, rgb(0, 0, 0))' "$F" || { echo "  M1 did not apply"; exit 2; }
run_case M1 1 "desktop palette percentage"

echo "=== M2: title bars stop using [WM] activeBackground ==="
restore
sed -i 's|    fb_rect(fbp, x, y, w, 24, NORD_TITLE)                  // title bar|    fb_rect(fbp, x, y, w, 24, NORD_VIEW)|' "$F"
grep -q 'fb_rect(fbp, x, y, w, 24, NORD_VIEW)' "$F" || { echo "  M2 did not apply"; exit 2; }
run_case M2 2 "title-bar pixels below the panel"

echo "=== M3: the panel is composed for a hardcoded width ==="
restore
sed -i 's|    fb_rect(fbp, 0, PANEL_H - 1, FBW, 1, NORD_SEL)|    fb_rect(fbp, 0, PANEL_H - 1, 1024, 1, NORD_SEL)|' "$F"
grep -q 'PANEL_H - 1, 1024, 1' "$F" || { echo "  M3 did not apply"; exit 2; }
run_case M3 3 "panel reaching both edges"

echo "=== M4: the caret stops using ForegroundPositive ==="
restore
sed -i 's|^    if term_view == 0 { fb_rect(fbp, cx + tcx \* 8, cy + tcy \* 16 + 14, 8, 2, NORD_OK) }$|    if term_view == 0 { fb_rect(fbp, cx + tcx * 8, cy + tcy * 16 + 14, 8, 2, NORD_DIM) }|' "$F"
sed -i 's|    if n == 2 { return rgb(163, 190, 140) }   // #A3BE8C, ForegroundPositive|    if n == 2 { return rgb(102, 106, 115) }|' "$F"
grep -q 'if term_view == 0 { fb_rect(fbp, cx + tcx \* 8, cy + tcy \* 16 + 14, 8, 2, NORD_DIM) }' "$F" \
    && grep -q 'if n == 2 { return rgb(102, 106, 115) }' "$F" || { echo "  M4 did not apply"; exit 2; }
run_case M4 4 "prompt green"

echo "=== M5: the window border stops separating the title bar from the edge ==="
restore
sed -i 's|    fb_rect_outline(fbp, x, y, w, h, NORD_SEL)|    fb_rect_outline(fbp, x, y, w, h, NORD_TITLE)|' "$F"
grep -q 'fb_rect_outline(fbp, x, y, w, h, NORD_TITLE)' "$F" || { echo "  M5 did not apply"; exit 2; }
run_case M5 5 "title-bar row alignment"

echo "=== M6: focus is no longer indicated ==="
restore
python3 - <<'M6PY'
p = 'kernel.kr'
s = open(p).read()
old = """    if i == wfocus {
        fb_rect(fbp, x, y + 24, w, 2, NORD_ACCENT)
    }"""
new = """    if i == wfocus {
        fb_rect(fbp, x, y + 24, w, 2, NORD_TITLE)
    }"""
assert s.count(old) == 1
s = s.replace(old, new)
old2 = "            if i == wfocus { fb_rect(fbp, tx, PANEL_H - 5, PANEL_TASK_W, 2, NORD_ACCENT) }"
new2 = "            if i == wfocus { fb_rect(fbp, tx, PANEL_H - 5, PANEL_TASK_W, 2, NORD_BUTTON) }"
assert s.count(old2) == 1
s = s.replace(old2, new2)
old3 = '    fb_text(fbp, cx, cy, "ApexRift  -  live", NORD_ACCENT)'
new3 = '    fb_text(fbp, cx, cy, "ApexRift  -  live", NORD_FG)'
assert s.count(old3) == 1
open(p, 'w').write(s.replace(old3, new3))
M6PY
grep -q 'fb_rect(fbp, x, y + 24, w, 2, NORD_TITLE)' "$F" || { echo "  M6 did not apply"; exit 2; }
run_case M6 6 "focus accent pixels"

restore
echo "=== $KILLED killed / $SURVIVED survived ==="
[ "$SURVIVED" -eq 0 ]
