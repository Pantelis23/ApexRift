# The desktop

x86_64 only. A compositor over a back buffer: every frame redraws the whole
scene — background, windows in z-order, panel, pointer — and presents. There is
no damage tracking and no clipping, so **position is the guard**: a draw that
would run off a scanline is prevented by never putting it there.

## It is not a generic dark theme

**Every colour in `kernel.kr`'s palette block is read out of the operator's own
`~/.config/kdeglobals`**, on the machine this is developed on, which has
`ColorScheme=NordicDarker` and `LookAndFeelPackage=Nordic-darker`. They are not
values chosen to look like Nord.

That distinction is not pedantry. The interesting parts of a real scheme are the
ones nobody would invent:

| Token | Value | Where it comes from |
|---|---|---|
| `NORD_BG` | 46,52,64 | `[Colors:Window] BackgroundNormal` — the desktop |
| `NORD_TITLE` | 47,52,63 | `[WM] activeBackground` — panel and title bars |
| `NORD_VIEW` | 59,66,82 | `[Colors:View] BackgroundNormal` — window interiors |
| `NORD_BUTTON` | 60,68,84 | `[Colors:Button] BackgroundNormal` |
| `NORD_SEL` | 76,86,106 | `[Colors:Selection] BackgroundNormal`, `DecorationFocus` |
| `NORD_FG` | 216,222,233 | `ForegroundNormal` |
| `NORD_FG_WM` | 211,218,227 | `[WM] activeForeground` |
| `NORD_DIM` | 102,106,115 | `ForegroundInactive` |
| `NORD_OK` / `NORD_BAD` / `NORD_WARN` | 163,190,140 / 191,97,106 / 208,135,112 | `ForegroundPositive` / `Negative` / `Neutral` |
| `NORD_LINK` | 94,129,172 | `[Colors:View] ForegroundLink` |
| `NORD_ACCENT` | 61,174,233 | `ForegroundActive` |

**The one that would never have been guessed:** `[WM]` gives `activeBackground`
and `inactiveBackground` **the same value**. A focused window and an unfocused
one have identical title bars, and focus is carried entirely by
`activeForeground` against `inactiveForeground`. That is faithfully reproduced —
and it is also nearly invisible, which is presumably why Breeze draws its own
accent on the active window. The 2-pixel underline under the focused title bar
is **ours**, in their `ForegroundActive`, and it is the one thing on a window
their config did not ask for.

## The panel is at the top, because theirs is

The only `org.kde.panel` containment in
`plasma-org.kde.plasma.desktop-appletsrc` has `location=3` — TopEdge. This
desktop previously had a decorative gradient strip at the top *and* a taskbar at
the bottom. There is now one real panel, where theirs is, and windows get the
full height beneath it.

The order is theirs too. `[Containments][73][General] AppletOrder` is
`74;75;86;88;89;76;91;77`, which resolves to:

```
kickoff | icontasks | icon icon icon | panelspacer | networkmanagement | digitalclock
```

so: launcher hard left, one button per window, three quick-launch slots,
then everything the spacer pushes right — status, then the clock last. What is
built:

- **kickoff** — an `Apex` button. Their launcher opens a menu of applications;
  there is one application here and two windows of it, so what the button
  honestly does is move focus between them. Said plainly rather than dressed up
  as a menu with one entry.
- **icontasks** — one button per window, the focused one lit in `NORD_SEL` with
  an accent underline. Clicking raises that window.
- **the three icons** — no counterpart yet; there is nothing to launch. Their
  *slot* is what the layout keeps.
- **networkmanagement** — `net`, in `ForegroundPositive` when the link is up and
  `ForegroundNegative` when it is not.
- **digitalclock** — uptime, hard right. Not a wall clock: this machine has an
  RTC, but the desktop is not the place to argue about time zones, and seconds
  since boot is the number that is actually true.

**The panel is drawn after the windows**, not before. There is no strut
machinery here, so a window dragged upwards would paint over it. `wm_drag`
clamps to `PANEL_H` as well; drawing last is the belt to that braces, and it is
what makes the panel always reachable. `wm_panel_click` is likewise tested
*before* the windows, or a window that had crept under the panel would swallow
clicks aimed at a task button.

## Text is the one thing that can be too wide

Everywhere else in this compositor an over-wide draw is prevented by position.
Two places take a string that is not under the layout's control — a task button
is a fixed 168 pixels, and a window title is whatever the window called itself —
and `fb_text` does not clip. The first render of the panel showed exactly that:
`ApexShell  -  terminal` ran out of its button and over the one beside it.

`wm_text_clip` truncates to a character budget with an ellipsis. The font is 8
pixels wide and fixed, so cells are pixels ÷ 8 and callers work in the unit they
have.

## The terminal's eight colours

`ansi_rgb` is the same scheme. Four of the eight are stated outright in their
kdeglobals — negative, positive, neutral, and the view's link colour — and the
other four are Nord's own, which is the palette NordicDarker is built from.
Which half is which is written next to each entry, so a later reader does not
have to work it out.

## Typing and scrolling in the terminal window

The window's terminal runs the same line editor as the text console
(`rl_key` in `kernel.kr`), one key per event:

| key | does |
|---|---|
| Left / Right, Home / End | move the cursor within the line |
| Delete, Backspace | remove at or before the cursor |
| Up / Down | walk the history ring (32 lines) |
| Page Up / Page Down | move the view half a screen through the scrollback (240 lines) |
| mouse wheel | move the view three lines a notch |
| any other key | returns the view to the live page, then acts |

Until this, the window had a second editor that knew append, Backspace and
Enter and silently dropped everything else, so the serial console had arrows
and the window did not.

**Moving left does not erase.** The editor moves with `ESC [ n D`, not a
backspace. Every screen in the tree treats a backspace as an erase, so Left and
Home used to blank the characters they passed while the buffer kept them.
`term_feed` now moves the cursor on `CSI D` and `CSI C`, for the grid, the GOP
console and VGA text alike. VGA text needed `vga_set_pos`, added to KernRift's
`std/vga_text.kr` and synced here.

**A scrolled-back view is a window, not a destination.** While the view is back,
output keeps going to the live page, parked where the view cannot see it. It
used to be written into the page on screen and lost when the view came back,
which is how `scroll up` lost its own report. The view also stays anchored: as
new lines retire into the ring, its offset grows with them.

**The scrollback is sized with the grid.** Its buffers were statics for an
88x32 grid, but `wm_init` sizes the grid to the window (39 rows on 1024x768).
The first Page Up in a real desktop page-faulted. `term_grid_alloc` now makes
the grid, the ring and the parked live page together.

**The wheel** needs the IntelliMouse handshake: sample rates 200, 100 and 80,
then GET ID. A device answering 3 sends a fourth byte carrying the wheel
movement. It is asked for, not assumed, because reading a 3-byte mouse as a
4-byte one misframes every packet. This is in KernRift's `std/mouse.kr`
(`mouse_take_wheel_up`/`_down`).

**Input is drained before a frame.** The loop took one key per pass and
repainted the whole desktop after each, so a line pasted over serial arrived at
the frame rate.

`termdump` prints the grid to serial: the view offset, how far back the view
was when a key last returned it, the cursor, and every non-blank row.

## Testing

Six rows in `test.sh`, all taken from a QMP screendump of a real OVMF boot,
because serial cannot see a desktop at all. Every colour they count is a value
the scheme states.

| Row | Measures | Baseline |
|---|---|---|
| desktop palette | pct of pixels in `[Colors:Window]` or `[Colors:View]` background | 92% |
| title bars | `[WM] activeBackground` pixels **below the panel** | 27 258 |
| panel width | the panel's hairline present at both screen edges | yes |
| prompt | `ForegroundPositive` pixels **below the panel** | 96 |
| stride | title-bar rows all start at x=25 | yes |
| focus | `ForegroundActive` pixels | 2 536 |

**Two of those restrictions are there because a mutant walked through the gap.**
The title-bar row counts `47,52,63`, and so does the panel — 35 840 pixels of
it — so a row that counted the whole screen would be satisfied by the panel
alone with every window undecorated. And the prompt row counts
`ForegroundPositive`, which is also the network indicator: a mutant that painted
the caret and the prompt in another colour still scored 59 against a threshold
of 40, so "the shell prompted" was being proved by the network applet. Both are
now restricted to `y >= PANEL_H`, which is what the rows always claimed to be
measuring.

`tools/mutate_desktop.sh` breaks one drawn thing per round and requires the row
named after it to move: **6 killed, 0 survived**. Each round is a build, an OVMF
boot and a screendump.

### Typing, scrolling and the wheel

`test.sh`, "the desktop terminal: arrows, history, scrolling, the wheel". It
boots the desktop (`-device ramfb -vga none`) and types with
`tools/qmp-drive.py`, which goes through QEMU's emulated PS/2 keyboard and mouse
(`send-key`, `input-send-event`) and carries the serial port. The window is read
back with `termdump`. Eleven rows: insert at the cursor, Left leaves the text on
screen, Home/Right/Delete, Up recalls, a serial arrow in the desktop, Page Up,
the wheel at three lines a notch, output while scrolled back is kept, the view
stays anchored, the idle pass arms and polls the health table (added in
602c548), and no exception.

Each of these was mutated and each mutation turned at least one row red: Left
a no-op, moving by backspace, serial bytes fed raw, the wheel ignored, no
IntelliMouse handshake, output written to the viewed page, no anchoring, Page Up
ignored, no `CSI D` in the terminal, Delete a no-op, Up a no-op, the live page
sized 88x32, and keys not returning the view to live. The first raw-serial
mutation survived: the loop had two feed sites and only one was mutated. The
sites were merged into one.

`send-key` holds each key 100 ms, so the driver paces at 150 ms. Keys sent 40 ms
apart overlapped into chords and the tail of a line went missing.

## What is deliberately absent

- **arm64.** The handset has a framebuffer and a touch keyboard, not a pointer
  and a window manager; see `docs/PHONE.md`.
- **Resize, minimise, maximise.** The close button is drawn because a title bar
  with no button reads as a window that cannot be closed; the others would be
  affordances for things the compositor cannot do.
- **A real application menu**, wallpaper, and the desktop folder-view
  containments their config also has.
