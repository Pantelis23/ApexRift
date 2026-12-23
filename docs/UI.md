# UI apps: the service ABI and the toolkit

What a UI app sees. `std/ui.kr` is the app-side implementation of everything below, and
`apps/hello.kr` is the sample. This is the **app side**; the kernel side (the compositor, the
four service rungs, the hang kill) is the last section, "The kernel side".

An app is **unprivileged** (ring 3 on x86_64, EL0 on arm64) and reaches the kernel only by a
trap: `int 0x80` on x86_64, `svc #0` on arm64. There is no services table (the 12-slot
`svc_table` of `core/arxsvc.kr` is for ring-0 programs and stays at 12 slots).

## The build

```
tools/build-app.sh <name> <x86_64|arm64>     ->  build-app/<name>_<arch>.arx
KRC=<path to krc2> tools/build-app.sh hello x86_64
```

It concatenates, in this fixed order, into one import-free source and compiles it with
`--asm-strict --arch=<arch> --target=none --emit=arx`:

```
apps/<name>.kr  std/ui.kr  std/font_aa.kr  std/font_data_16.kr  std/font_data_24.kr
std/font_data_32.kr  std/fb.kr  std/color.kr  std/font.kr  std/widget.kr
std/ui_trap_<x86|a64>.kr
```

- **An app has no imports and no `main`.** It defines `fn app_main() -> uint64`, whose return
  value is the exit code. The trap file's `_start` calls it and then `exit`s.
- **`_start` takes no argument.** That leaves ARX flag bit 1 (WANTS_SERVICES) clear: the app
  gets no services table. The header flags of a UI app are exactly `0x0001` (PIC).
- "Runs unchanged on both" means **one source and two containers**: an ARX container is
  single-architecture. `std/ui_trap_x86.kr` and `std/ui_trap_a64.kr` differ only in their
  `sys1`-`sys3` layer; everything between `UI-TRAP-SHARED-BEGIN` and `UI-TRAP-SHARED-END` is
  byte-identical, and the gate row S-TRAP enforces it.
- The trap files hold the service numbers 1-16 (`UI_SVC_*`), the `@builtin_override`s of
  `write` (service 1), `alloc` (7), `dealloc` (8), `exit` (9) and `time_ns` (11), the four UI
  wrappers `ui_svc_surface_info`, `ui_svc_present`, `ui_svc_event_wait`, `ui_svc_clock`, and
  `app_cmdline()` (service 10).

The concatenation and krc's log are written as `build-app/.work.<pid>.*` and removed on exit. Refusals are one line on stderr, `build-app.sh: E<code> <NAME>: <detail>`, and the codes are
host-tool codes of `docs/ERRORS.md` that no kernel decodes:

| code | name | when | exit |
|---|---|---|---|
| 467 | `E_TOOL_NO_KRC` | `$KRC` (default `ci/.krc/kernrift/build/krc2`) is not an executable file | 1 |
| 468 | `E_APP_USAGE` | not exactly two arguments, an architecture other than `x86_64`/`arm64`, or an app name that is empty, contains `/`, or starts with `.`; the usage text follows | 2 |
| 469 | `E_APP_NO_SOURCE` | `apps/<name>.kr`, or one of the ten toolkit files it concatenates, does not exist or cannot be read (the detail names it) | 1 |
| 470 | `E_APP_COMPILE` | krc refused the concatenated app; krc's own diagnostics come first | 1 |
| 475 | `E_TOOL_WRITE` | `build-app/` cannot be made, or the concatenated source cannot be written there | 1 |

## Return conventions

- **The four UI services return 1 on success and any other value is a registry code.** This
  departs from the old "0 means failure", deliberately and for these services only: an app
  cannot read `ar_errno`, so the code itself is the only way to learn why a call was refused.
- **No code a UI service can return is ever 1.** Registry code 1 exists ("block index out of
  range", `core/arfs.kr`); every UI code is 182 or 397 and up, so 1 is unambiguous. The same
  rule is at the top of `docs/ERRORS.md`.
- `event_wait` returns a **count**, so its refusals are `(1 << 63) | code`, which can never be
  a count.
- `std/ui.kr`'s own handles are u64 and **0 means failure** (`ui_open`, every widget
  constructor). After a failed `ui_open`, `ui_open_why()` is 1 when `surface_info` was refused
  (the code is `ui_last_code()`), or 2 when an allocation was refused (the surface buffer or a toolkit block).

## The services

| nr | name | args (x86_64 rdi, rsi, rdx; arm64 x0, x1, x2; nr in rax / x8) | returns |
|---|---|---|---|
| 13 | `surface_info` | `out, out_len, size_hint` | 1, or a registry code |
| 14 | `present` | `buf, rect, flags` | 1, or a registry code |
| 15 | `event_wait` | `out, max_events, timeout_ms` | count 0..max, or `(1<<63) \| code` |
| 16 | `clock` | `out, out_len, 0` | 1, or a registry code |

### `surface_info` (nr 13): 48 bytes, every byte written

| off | type | field | value |
|---|---|---|---|
| 0 | u32 | `abi` | 1 |
| 4 | u32 | `size` | 48 |
| 8 | u32 | `width` | px of the app surface |
| 12 | u32 | `height` | px |
| 16 | u32 | `stride` | bytes per row of the app buffer = `width * 4` (fixed; the app may not choose) |
| 20 | u32 | `format` | 1 = `UI_FMT_XRGB8888`: one little-endian u32 per pixel, `0xAARRGGBB`; alpha is ignored |
| 24 | u32 | `visible_h` | rows not covered by the on-screen keyboard (`height` until the keyboard shows) |
| 28 | u32 | `ui_class` | 1 = window (PC), 2 = full-screen handset |
| 32 | u32 | `ppi` | 395 on begonia; 96 (nominal) on QEMU |
| 36 | u32 | `input` | bit 0 touch, bit 1 pointer, bit 2 hardware keyboard, bit 3 on-screen keyboard |
| 40 | u32 | `max_events` | 64 (the most one `event_wait` returns) |
| 44 | u32 | reserved | 0 |

The first call creates the surface (the app "has a UI"); later calls return the same values,
except `visible_h`. `size_hint` is `w | h << 16`, 0 meaning the default (PC: clamped, default
640x480; phone: ignored, the surface is always 1080 x (2340 - 64)). The toolkit passes 0.

### `present` (nr 14)

`rect` is `x | y << 16 | w << 32 | h << 48` (u16 each); `w == 0` or `h == 0` means flags-only,
and nothing is copied. `flags` bit 0 is `UI_PF_TEXT`, "a text field has focus; I want the
on-screen keyboard"; every other bit must be 0. The kernel stores `buf` as the app's current
frame and copies the rect to the screen synchronously, forcing alpha to `0xFF`. The rect is a
hint of what changed, not a promise about what the kernel reads: **the app keeps the whole
buffer valid.** The checks, in order: 401 no surface, 399 unknown flag bits, 400 `buf` not
4-byte aligned, 182 the whole buffer is not in the app's memory, 398 the rect is not inside
the surface (never clipped silently). When it returns, the app may draw again at once.

### `event_wait` (nr 15): 32-byte records

| off | type | field |
|---|---|---|
| 0 | u16 | `kind` |
| 2 | u16 | `mods`: bit 0 shift, bit 1 ctrl, bit 2 alt, bit 3 caps |
| 4 | u32 | `t_ms`: low 32 bits of monotonic milliseconds |
| 8 | i32 | `x`: surface coordinates |
| 12 | i32 | `y` |
| 16 | u32 | `a` |
| 20 | u32 | `b` |
| 24 | u8[8] | `text`: UTF-8 of one codepoint, NUL-padded |

| kind | name | payload |
|---|---|---|
| 1 | `EV_TOUCH_DOWN` | x, y |
| 2 | `EV_TOUCH_MOVE` | x, y (coalescable) |
| 3 | `EV_TOUCH_UP` | x, y (last position) |
| 4 | `EV_POINTER_MOVE` | x, y; a = buttons held (bit 0 L, bit 1 R, bit 2 M) (coalescable) |
| 5 | `EV_POINTER_BUTTON` | x, y; a = 1 L / 2 R / 3 M; b = 1 down, 0 up |
| 6 | `EV_WHEEL` | x, y; a = i32 notches (+ = toward the user, scroll down) |
| 7 | `EV_KEY` | a = key code; mods |
| 8 | `EV_TEXT` | a = byte count 1..4; text = UTF-8 |
| 9 | `EV_RESIZE` | a = width, b = visible_h |
| 10 | `EV_FOCUS` | a = 1 foreground, 0 background |
| 11 | `EV_QUIT` | the user closed the app |
| 12 | `EV_OVERFLOW` | a = motion events dropped, b = other input events dropped, both since the last overflow event |

- **Key codes**: 8 BACKSPACE, 9 TAB, 13 ENTER, 27 ESC; `0x100` UP, `0x101` DOWN, `0x102` LEFT,
  `0x103` RIGHT, `0x104` HOME, `0x105` END, `0x106` DELETE, `0x107` PGUP, `0x108` PGDN.
  Ctrl+letter is `EV_KEY` with `a` = the lowercase ASCII letter and the ctrl bit set.
- **The text rule**: anything that produces a character produces **only** `EV_TEXT`, never
  `EV_KEY` as well (so SPACE arrives as `EV_TEXT " "`); editing and navigation produce only
  `EV_KEY`. Nothing is handled twice.
- **Blocking**: `timeout_ms = 0` polls once; `0xFFFFFFFF` waits forever. Refusals: no surface
  `(1<<63) | 401`; `max_events` 0 or over 64 `(1<<63) | 404`; a bad `out` `(1<<63) | 182`.
- **The queue and what an app sees of its drop policy.** The kernel holds 128 events. A full
  queue never kills the app. `EV_RESIZE`, `EV_FOCUS` and `EV_QUIT` are never dropped (at most
  one of each is queued, and a newer `EV_RESIZE` or `EV_FOCUS` replaces the older, so the app
  sees the latest value). Motion is coalesced and dropped first, then the oldest input events.
  **`EV_OVERFLOW` takes no slot**: when anything was dropped, the next `event_wait` returns one
  as its first record, carrying the counts, and they restart from zero. A dropped
  `EV_TOUCH_DOWN` can leave an `EV_TOUCH_UP` without its down; the toolkit treats an unmatched
  up as nothing.
- **A cancelled press.** When the kernel can no longer know whether a button is still down (mouse
  packets were lost), the app gets that button's release at x = y = -32768. It is outside every
  widget, so code that acts on a release over a widget does nothing; an app that drops a drag
  wherever the release is must treat it as "cancel".
- While the app is in the background, input and motion are not queued; `EV_FOCUS`, `EV_QUIT`
  and `EV_RESIZE` still are.

### `clock` (nr 16): 24 bytes

| off | type | field |
|---|---|---|
| 0 | u64 | unix seconds, UTC (0 = unknown) |
| 8 | u64 | time-zone offset in seconds, two's complement (-3600 is `0xFFFF...F1F0`) |
| 16 | u32 | flags: bit 0 wall time valid, bit 1 zone set by the user |
| 20 | u32 | reserved, 0 |

Refusals: `out_len < 24` is 403; a bad pointer is 182. Monotonic time stays service 11
(`time_ns`).

## The liveness rule (10 s)

An app that has a surface must **return from any of services 13-16 at least every 10 seconds
of wall time**, or the kernel closes it (exit `0xE002`, recorded as `E_UI_APP_HUNG`). A loop
that only calls `present`, or only polls `clock`, is alive; an app that stays in its own code
is hung. A user close queues `EV_QUIT` and gives the app 3 seconds to exit before it is killed
(`0xE001`). Waiting in `event_wait` with a timeout under 10 s keeps an app alive.

## The toolkit (`std/ui.kr`)

Text is NUL-terminated UTF-8. The app's buffer is the whole surface (`width * height * 4`),
and `ui_open` allocates it and **clears it to `UI_C_BG`** (the allocator may hand out dirty
memory).

### Layout (what `ui_layout` does)

Layout never measures text, so a font change cannot move a rect. The rules:

- The root's pad defaults to the unit and every other container's to 0, so a nested row or
  column lines up with its siblings; gap defaults to the unit everywhere. A column's pad
  insets all four sides (its height is 2·pad + its children + the gaps); a row's pad insets
  left and right only (its height is its tallest child's); a row's division remainder goes to
  its last child that has no fixed width.
- a col stacks children at x + pad, full content width, gap apart;
- a row's height is the max of its children's; a field takes `width_em` x `body`, and the
  others split the remainder minus gaps equally, the remainder going to the last child;
- label h = (its size px) + unit;
- button and field h = body + 2·unit;
- list h = rows · (body + unit).

The theme (`ui_theme_px`): class 1 is body 16, small 16, title 24; class 2 is body 32, small 24,
title 32; the unit is body / 2. The root is a column laid into the **visible rows**
(`ui_visible_h`, initially `surface_info`'s `visible_h` and moved by `EV_RESIZE`'s `b`), and all
drawing and the dirty rect are clipped to them: nothing is drawn under the on-screen keyboard.

### Drawing

- **Every text draw fills its rect with the background first.** `font_draw` never writes a
  level-0 pixel and never reads its target, and a glyph's bitmap covers only its ink box, so
  old text would show through a new, shorter one. `ui_text` does the fill; an app that draws
  text some other way must fill the rect with its background colour itself, before `font_draw`.
- **The order is `ui_draw`, then the app's own drawing, then `ui_flush`.** `ui_draw` paints the
  dirty region (the background, then every widget). The app may then draw over it with
  `ui_fill` and `ui_text`. `ui_flush` presents the one accumulated dirty rect and returns 1, or
  the code `present` refused. **`ui_flush` paints a change nobody painted**: any widget change
  (`ui_label_set`, `ui_list_add`, a focus move, `ui_invalidate`, `EV_RESIZE`) marks the region
  "needs paint", and `ui_flush` runs `ui_draw` first when that flag is set, so a program that
  never calls `ui_draw` still shows its changes. With the flag clear it leaves the app's own
  drawing alone. With nothing dirty, `ui_flush` sends a flags-only present (so the keyboard
  request still follows the focus).
- An app that draws over a widget should `ui_invalidate` it (or `ui_mark` a rect) so the next
  flush covers it.
- `ui_flush` sets `UI_PF_TEXT` while a field has focus.
- **`ui_clip_set` callers must pass a rect inside the visible rows**: the toolkit no longer
  clamps it to `visible_h`, and `ui_clip_reset` restores the visible area.
- The focus ring and the caret are `max(1, body / 16)` px thick: **1 px on class 1 and 2 px on
  class 2 (the phone)**.

### Events and focus (what `ui_next` does)

`ui_next(ctx, timeout_ms)` pumps `event_wait` once when nothing is buffered, dispatches the
buffered events in order, and returns the widget one of them **activated** (the rest stay
buffered for the next call), or 0. A refused `event_wait` leaves its code in `ui_last_code()`.
`ui_quit_requested(ctx)` reports `EV_QUIT`.

The key map:

| key | effect |
|---|---|
| TAB | focus the next button, field or list, in **tree order** (depth first, children in insertion order), wrapping; from no focus, the first |
| Shift+TAB | the previous one, wrapping; from no focus, the last |
| ENTER, or SPACE (which arrives as `EV_TEXT " "`) | presses the focused **button** (`ui_next` returns it) |
| UP / DOWN | move the focused **list's** selection by one (from no selection DOWN picks row 0 and UP does nothing); ENTER activates the selected row |
| ENTER | in a **field**: the field's activation (`ui_next` returns the field) |
| LEFT / RIGHT | move the field's cursor by one **codepoint**; with Shift, extend the selection; without Shift over a selection, collapse it to its near edge |
| HOME / END | the start / end of the field's text; with Shift, extend the selection |
| BACKSPACE / DELETE | delete the selection, or the previous / next **codepoint** (a 2-byte Greek letter goes whole) |
| `EV_TEXT` | inserts into the focused field, replacing the selection |
| wheel | scrolls the list under the pointer by `a` rows (+ = down) |

- A **press** (a left button down, or a touch down) focuses the widget under it. **A press on
  empty space keeps the current focus.** (An app with a lone field should therefore give the
  user a button too: the on-screen keyboard follows `UI_PF_TEXT`, i.e. the focus.)
- A release activates a button only if the press began on it and the release is still inside
  it; a release with no press held is nothing. A touch tap on a field places the cursor, and a
  drag selects. A press and release in one list row with less than one unit of movement selects
  the row and activates the list; a drag scrolls it. List scrolling is clamped to
  `[0, max(0, items - rows)]`.
- A field's text may be invalid UTF-8: a cursor step takes one byte over an invalid byte and a
  whole sequence over a valid one, and never writes past the buffer. The buffer grows by
  doubling, so a field has no length cap.
- Event coordinates are i32 and are sign-extended before any arithmetic.

### What `apps/hello.kr` prints

The gate reads these lines over the console instead of trusting a screen font. Every one starts
`hello: `.

| line | when |
|---|---|
| `clock HH:MM UTC+hh:mm unix=<n>` | the first time the clock label is set; `n` is the raw `clock` seconds, never shifted by the zone; `--:--` when the wall time is not valid |
| `echo <hex bytes> <text>` | Echo pressed, or ENTER in the field: the field's bytes in lowercase hex, space-separated, then the text (at most 160 bytes are echoed) |
| `rect <name> x y w h` | with the argument `--rects` (`run hello.arx --rects`: the kernel passes an app only the text after its path), once after the first layout, for `title tap field echo echoed clock list` |
| `present refused <code>` | `ui_flush` was refused; the exit code is 5 |

Exit codes: 0 on `EV_QUIT`; 3 no display (`surface_info` refused); 4 an allocation
refused (the surface buffer, a toolkit block or a widget); 5 `present` refused.

## The kernel side

x86_64 only so far (Plan B); the arm64 binding is Plan C1's. `core/compositor.kr` is
architecture-neutral and host-tested (`tools/comp_check.kr`); `arch/x86_64/comp_pc.kr` is the PC layer.

**`comp_svc` and its one exit.** Services 13-16 are rungs of `sys_dispatch_body`
(`core/syscall.kr`), each `return sys_ui(frame, K, a1, a2, a3)`. `sys_ui` refuses a caller that
is not ring 3 (the `int 0x80` door's saved CS) with 407, `(1 << 63) | 407` for `event_wait`, and
otherwise calls `comp_svc(nr, a1, a2, a3)`. `comp_svc` is the only way in and has **one exit**:
every return from a service, refusals included, is "the app is alive" (`comp_last_alive`), and
the call leaves the interrupts masked as the trap's return path expects. The `syscall` door
stamps ring 3 on its way back, so the 407 refusal is the `int 0x80` door's.

**The layer hooks.** The compositor reaches the machine only through `comp_layer_take`,
`_release`, `_copy`, `_tick`, `_display`, `_size`, `_class`, `_ppi`, `_input`, `_unix`,
`_time_ms`, and `comp_irq_on`, `comp_irq_off`, `comp_idle`. `comp_irq_on/off/idle` are exactly
`sti`, `cli`, `hlt` (row S-UIIRQ). The compositor never touches a framebuffer or a port.

**The PC window.** The app's window is window type 2 in the desktop's `wm_*` arrays, slot 2.
Its client is `comp_size_clamp(hint, FBW - 80, FBH - 28 - 24 - 80)`: 0 means 640 x 480, each axis
is clamped to [320, max] by [240, max], and a screen with no room is no display (`surface_info`
answers 397). The window is centred under the panel: `x = (FBW - w) / 2`,
`y = 28 + (FBH - 28 - (h + 24)) / 2`, so 640 x 480 on a 1024 x 768 screen is `192 146 640 504`.
The app window is always on top while it lives; focus still moves, only the stacking is fixed.
The close button is the last 20 pixels of the title: it requests quit on the release of a press
that began in it. While an app runs nothing reaches the terminal and the panel still works.
Keys reach the app only while it has focus. Ctrl+Backspace, Ctrl+Tab and Ctrl+Enter arrive as
Ctrl+H, Ctrl+I and Ctrl+J: the PS/2 layer cannot tell them apart (D10). PS/2 Ctrl+C is a key
for the app, never a quit; only a serial 0x03 quits.

**The queue (D19).** 128 slots, 3 reserved for the quit and the overflow record. Pointer and
touch motion coalesces. When the queue is full a motion is evicted before an input; the motion
evicted raises the overflow record's `a`, an input evicted raises `b`. While the app is not in
the foreground, motion and input posts are discarded uncounted (they are not overflow).
A second quit request neither extends the grace nor queues a second `EV_QUIT`.

**The kill rules (D4).** Three ways an app dies, and one reason is recorded for each in
`prog_kill_code` (`core/arxsvc.kr`), set by `prog_kill_mark` at the kill site, zeroed at launch:

- **quit not honoured:** a close, a Ctrl+Alt+Q or a serial 0x03 queues `EV_QUIT` and starts a 3 s
  grace (300 ticks); past it the app is killed, exit `0xE001`, code 405. An app blocked inside
  `event_wait` is killed by the service itself, after its tick (`comp_quit_check`); an app in its
  own code by the timer (`ui_timer_verdict` in `irq0_handle`).
- **hung:** an app with a surface that has returned from none of 13-16 for the hang budget
  (`uihang`, default 1000 ticks) is killed by the timer, exit `0xE002`, code 406.
- **a fault** (a ring-3 trap) is marked in `apex_fault_dispatch` and is not a UI code.

One kill per launch: `ui_timer_verdict` returns 0 once a kill is marked. **Ctrl+Alt+Q does
nothing to an app spinning in its own code.** The keys are read only by the tick that runs inside
a service, so an app that calls none never has a quit requested; the hang rule ends it (E406
after `uihang` ticks), not the 3 s grace. The same goes for the close button and a serial 0x03.

**Attribution and the reason lines.** `comp_end(rc, name)` runs at all eight launchers
(`run_arx`, `cmd_runup`, and the six ring-3 self-tests; row S-UIEND). It prints
`<name>: <N> console bytes discarded` when N > 0, releases the layer, empties the queue, and,
iff `prog_kill_code_v() == rc` with `rc` 0xE001 or 0xE002, records crash-record kind 13 (arg =
the exit code, code 405 or 406) and sets the shell error. The launcher then prints
`<name>: exit=N` and, when attributed, `comp_say_reason`: `<name>: APP_EXIT_KILLED: UI app
killed after the quit grace (E405)` or `<name>: APP_EXIT_HUNG: UI app killed as hung (E406)`.

**The shell commands.** `ui` prints the compositor's state, ten lines: `ui: surface ...`,
`ui: last window ...`, `ui: presents ... kills ...`, `ui: queue ...`, `ui: pointer packets N resyncs R`,
`ui: keyboard bytes lost N` (both since boot), `ui: last wait ticks ...`,
`ui: last quit->end ...`, `ui: hang <n> ticks, tz <+HH:MM>`, `ui: ist1 high-water <n> of 16384
bytes`. `tz [+-HH:MM]` sets the zone the app's `clock` flags carry (sign and two digits each,
-12:00..+14:00; E409 otherwise); `uihang [<ticks>]` sets the hang budget (decimal, 1..2500;
E408 otherwise). Each with no argument prints its value.

**The `[ui]` serial lines.** While an app has a surface its console output, and the kernel's, is
also written to serial when a UART answers (`serial_present(0x3F8)` at take; the desktop
otherwise sends nothing to serial). Two serial-only lines are added: `[ui] window <x> <y> <w> <h>`
(the whole window, title included) at creation and after each drag of it ends, and `[ui] closed`
at release. The gate waits on them; the launcher's `run:` and reason lines are read from a
`termdump`.

**IRQ handlers touch no compositor state (SPEC 4.4).** An IRQ handler may write only its tick
counter, its controller registers, the preemption state (`prog_deadline`, and `prog_kill_code`
through `prog_kill_mark` on the path that then calls `svc_proc_exit`) and the PS/2 rings; it may
call `prog_tick`, `ui_timer_verdict` (which reads compositor state and writes none),
`prog_kill_mark` and `svc_proc_exit`. Rows S-UIKILL and S-UIIRQ pin it. The tick itself runs on
the IST1 stack with interrupts on, so every frame it can reach is budgeted from the compiled
code, for the multiboot build and for the `--emit=uefi` one (row S-UISTACK; the UEFI lowering
of `call_ptr` adds 32 bytes of shadow space at each call).

**On UEFI** the same kernel boots to the GOP desktop and the window is centred on the GOP size
read at boot (row X9).

**For the arm64 binding (Plan C1).** `ui_timer_verdict` has no `prog_remote` guard. That is
unreachable on x86_64, where a program runs on the boot core, but on arm64 a program can run on
another core, and the verdict must not kill a program the timer's core is not running: C1 Task 1
adds the guard.
