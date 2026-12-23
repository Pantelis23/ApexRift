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

## App windows (SP1 Plan B)

A UI app (`apps/hello.kr`, built by `tools/build-app.sh`) gets a window of its own: **type 2, slot 2** of the
window arrays (the terminal and the system monitor are 0 and 1). It exists from the app's first `surface_info`
to the end of the run; `core/compositor.kr` owns the state and `arch/x86_64/comp_pc.kr` is the PC layer that
answers its hooks. The window is the client size plus a 24 px title, centred under the panel, and its client is
the app's own pixels, blitted last (alpha forced).

- **It stays on top while it lives.** `wm_render` draws it after every other window whatever has focus, and
  `wm_window_at` tests it first. Without that, a click on the terminal (which the app window covers most of)
  would raise the terminal over the app and the click that is meant to refocus the app would land on terminal
  pixels. Focus still moves (title colour, accent line, task button); only the stacking is fixed.
- **Pointer events reach the app in client coordinates** (i32, so above or left of the client is negative),
  with the buttons held in `EV_POINTER_MOVE`'s `a` (bit0 L, bit1 R, bit2 M) and `EV_POINTER_BUTTON`'s `a` = 1/2/3,
  `b` = 1/0. A press in the client starts an **implicit grab**: from it to the release every move and the
  release go to the app wherever the pointer is. A wheel notch over the client of the focused app is
  `EV_WHEEL` (+ = down); over any other window the wheel does nothing while an app runs.
- **Focus and refocus.** A press anywhere in the unfocused app window refocuses it and is consumed together with
  its release: the app sees neither (a press in the title bar still starts a drag). Focus changes from any
  source (a window click, the task button, the kickoff) are told to the app as `EV_FOCUS`.
- **The close button is real for app windows, and acts on RELEASE.** It is the last 20 px of the title. A press
  there starts no drag and is never delivered; the release asks the app to quit (the same quit as serial 0x03)
  only if it is also inside the button, focused or not. Pressed and released elsewhere it does nothing.
- **Keys** go to the app only while it has focus; while the terminal has focus during an app they go nowhere
  (nothing typed reaches the shell until the app has exited). Every key record carries the modifiers as one word
  (bit0 shift, bit1 ctrl, **bit2 alt**, bit3 caps): Alt+Q reaches the app as `EV_TEXT q` with bit 2 set.
  **Ctrl+Alt+Q** is the kernel's: it is consumed before delivery, focused or not, tested as `(mods & 6) == 6`, and
  raises the quit; the app never sees it. Alt (left, and the right Alt / AltGr) and the right Ctrl are tracked by
  `std/ps2.kr` itself (`ps2_alt_held()`), at the poll that pops the byte, so an Alt released after a chord closed
  an app, or held while a window appears, is always known.
  Ctrl+Alt+Q does nothing to an app spinning in its own code: the keys are read only by the tick inside a service,
  so no quit is ever requested; the hang rule ends it (E406 after `uihang` ticks, default 1000), not the 3 s grace.
- **The terminal says it is busy:** its title reads `ApexShell  -  terminal  -  busy: <program>` while an app
  holds the desktop, and its own title is put back at the end.
- **Serial.** While a UI app has a surface its console output, and the kernel's, is also written to serial when
  a UART is present, with two serial-only lines, `[ui] window <x> <y> <w> <h>` (at creation and after each drag
  of the app window ends) and `[ui] closed`.
- **What happened is applied in the order it happened.** The mouse may have sent many packets between two polls (a
  stalled frame, an app computing). `mouse_poll_edge()` (`std/mouse.kr`) stops right after each press, release
  or wheel notch; the compositor's tick and the desktop loop both apply the motion first, with the buttons as they
  were, then the change, and poll again (at most `COMP_STOPS_MAX` further stops a pass, the rest in the next). So a
  short click is a click, and a drag ends where the button was let go. In an app's window **keys and
  the pointer are taken in one order, the order they were made** (`std/ps2.kr` numbers the bytes of both rings): a key
  typed right after a click acts on what the click chose, and a click carries the modifiers held at it. The bare desktop
  (`wm_run`) takes the pointer, then the keys: there every key goes to the shell whatever was clicked, and a click
  carries no modifiers, so the order can change two small things in one pass: whether a key or a wheel notch has the last
  word on the terminal's scrolled view, and, when `run <app>` and Enter are followed by a click, that the click still
  acts on the desktop (the focus, or the start of a drag, which the app's window ends) instead of being discarded with
  what was pending when the window opened.
- **Input belongs to the window it was made in.** When an app's window opens, and when it goes, what is pending is
  consumed and given to nobody: keys typed and clicks made while the app was still starting do not reach it, and
  what an app that hung never read reaches neither the shell nor the desktop's windows. A button held at that moment
  does nothing until it has been let go and pressed again. That includes **Ctrl+Alt+Q**: pressed while the app is still
  starting it is discarded with the other keys, and has to be pressed again once the window is there. Serial is not
  window input: a 0x03 sent early is kept and still quits.
- **Lost packets cancel.** The mouse ring holds 63 packets. Past that the packets that fitted are used, the mouse is
  resynchronised, and whatever a held button had begun is cancelled, not completed: no close, no focusing press,
  a window drag stops where it is, and an app holding the button gets its `EV_POINTER_BUTTON` release at x = y = -32768,
  outside every widget. The mouse is then asked which buttons are down (command 0xEB, `mouse_ask`): one that is up
  presses normally the next time, even if the mouse has not moved in between, and one that is still down must come up
  first. So what is lost is what was done in the gap itself, between the first packet that found no room and the end of
  the resync: clicks made there, and a press made there and still held. If the mouse does not answer, only the buttons
  that were down before the loss must come up first; after two unanswered questions in a row it is not asked again.
  **What a mouse that does not answer costs:** each command it ignores is one wait, with interrupts masked, so timer ticks
  are lost and clocks stand still for it. The wait ends after 200 million TSC cycles: 43 ms measured under KVM on a 4.7 GHz
  host, 40 to 100 ms at 5 to 2 GHz (on real hardware that is computed, not measured). One that answers is done in 0.2 ms
  under KVM, and an estimated 10 to 60 ms at the speed of a real PS/2 line. "Reporting on" is sent up to four times. If it
  fails, the pointer is silent, and the resync is tried again after about a second, then ever more rarely (at most 32 times
  that gap), at one wait for each attempt, until the mouse takes it. So a mouse that is gone for good costs five waits once
  and then one now and then, and `resyncs R` counts those attempts too. A controller that takes no byte costs two such
  waits each time. A mouse that obeys but answers later than the wait stays switched on; until it moves, it is
  resynchronised at those intervals as well.
- **Lost keys let go of the modifiers.** The keyboard ring holds 255 bytes (about 127 keys). Past that the newest are
  dropped, a release of Ctrl perhaps among them, so from that point on Shift, Ctrl and Alt count as up: one that is really
  still held has to be pressed again, and a Ctrl+key that is held and repeating past that point goes on as the plain letter
  (Ctrl+C held through an overflow types `c`). The other choice, keeping them, could leave every later key and click a Ctrl+key and
  a Ctrl+click. `ui` prints how many packets arrived, how many times packets were lost, and how many keyboard bytes
  were (`ui: pointer packets N resyncs R`, `ui: keyboard bytes lost N`).

### How the pointer is tested

Rows XB18 and XB20-XB34 (`test.sh`, section `ui-x86`, group `pointer`) need several packets to wait for one poll, on any
host at any speed. A guest program (`tools/ui_hostile.kr`, modes `--gate`, `--late`, and the key `g` in `--events`)
therefore stops at a *gate*: it marks a block of its memory and spins until the mark changes. The guest's RAM is a
file, so `tools/qmp-drive.py` finds the block (`waitgate`), sends the input, and lets the program go on (`opengate`).
Pausing the VM instead does not work: QEMU drops input while it is paused. QEMU's own PS/2 queue holds four packets, so
`batch` refuses a fifth; `packets` writes down how many were sent and XB20 compares that with the guest's count.

## What is deliberately absent

- **arm64.** The handset has a framebuffer and a touch keyboard, not a pointer
  and a window manager; see `docs/PHONE.md`.
- **Resize, minimise, maximise.** The close button is drawn because a title bar
  with no button reads as a window that cannot be closed; the others would be
  affordances for things the compositor cannot do.
- **A real application menu**, wallpaper, and the desktop folder-view
  containments their config also has.
