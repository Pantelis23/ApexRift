# Apex Sans (font) -- notes

## Measurements (Task 0, 2026-11-03, krc d8f2a56)

Produced by `bash tools/probe-sp1.sh` (QEMU x86_64 and arm64 virt, a 65 536-byte
`\xHH` literal with bytes 0, 1, 4095, 4096, 65535 forced to `\x00`, FNV-1a 64
read back by the guest and compared with `tools/fnv.py`).

```
LIT64K x86_64 ok
LIT64K arm64 ok
NUL ok
DEADASM two-files
```

- Emitter shape: **one literal per size** (no 4 KB chunking; D6's copy path is
  not needed).
- **Embedded `\x00` bytes are proven by the FNV, not by `NUL ok`.** The literal
  forces bytes 0, 1, 4095, 4096 and 65535 to zero, and the guest's FNV over all
  65 536 bytes matching `tools/fnv.py` is what shows they survive. `NUL ok`
  (`load8(lit() + 65536) == 0`) reads only the byte after the literal; it would
  also pass on zero padding, so it is not discriminating and nothing relies on it
  (D6 uses `FDNN_LEN`, not a terminator).
- **What was run.** The two LIT64K guests are raw images, not ARX: x86_64
  `--asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000
  --load-addr=0x400000` (the `test.sh` `XEFLAGS`) and arm64 `--asm-strict
  --freestanding --emit=image --image-header --arch=arm64 --target=none
  --stack-top=0x41000000 --load-addr=0x40080000` (the `test-arm64.sh` flags). Apps
  are ARX. The review compiled a 192 KB literal to ARX on both arches, but no ARX
  run was measured here; T3's hello rows are the run proof.
- **DEADASM.** `--asm-strict` arch-checks asm in a branch that is dead for the
  target: `get_arch_id() == 10` under x86_64 is refused with `unrecognized asm
  instruction 'svc #0'`, and the arm64 build refuses `int 0x80` likewise (each
  native-only control compiles). So the app trap layer is **two files**,
  `std/ui_trap_x86.kr` and `std/ui_trap_a64.kr` (T3). Without `--asm-strict` the
  dead-arm file compiles on both arches, and the x86_64 image carries no
  `d4000001`, so the refusal is purely the strict arch-check (D20); SPEC 7.1
  mandates `--asm-strict`. The probe reads the verdict from the compiled ARX
  bytes (an `--emit=asm` listing disassembles in the target's own ISA, so a
  foreign instruction would appear only as bare bytes), and self-tests that
  byte search on raw-byte fixtures before it trusts it.

## Source format (`tools/fonts/apexsans.strokes`)

One UTF-8 text file, line-oriented, read whole by `tools/fontgen.kr`. The full
grammar is SPEC section 6.2; this is the working summary and the decisions the
spec left open.

```
font "Apex Sans"                  # 1..63 bytes between the first and last quote
em 1000                           # 256..2000
metrics bottom -250 descender -205 xheight 500 cap 700 ascender 740 top 960
pen 90 round round                # diameter, cap, join; only `round` exists
const capdy 200                   # a named integer, used as @capdy
part acute                        # a component, never emitted, no advance
  stroke M 250 560 L 330 690
end
glyph U+0041 adv 640              # emitted; `end` closes it
  stroke M 50 0 L 320 700 L 590 0
  stroke M 145 230 L 495 230
end
glyph U+0391 = U+0041             # an alias: one line, no `end`
glyph U+00C1 adv 640
  use U+0041
  use acute dx 40 dy @capdy       # dx before dy, both optional
end
glyph U+00B7 adv 280
  dot 140 300
end
```

- `#` starts a comment. Tokens are separated by spaces and tabs. **CR is
  whitespace (D18)**, so a CRLF file from a Windows editor parses exactly like the
  LF one, and the end of the file ends the last line (fixture `good_crlf.strokes`,
  row RF1).
- Coordinates are decimal integers in -4000..4000, y up from the baseline, every
  one a pen **centreline**. `@name` stands wherever a number does.
- Path commands inside `stroke`: `M x y` first and once, then `L x y`,
  `Q cx cy x y`, `C c1x c1y c2x c2y x y`, and an optional last `Z`.
- **Order in the file is free.** A `use`, an `=` and an `@name` may name something
  defined later. A `const` value is a decimal integer, never another `@name`.
- Metrics are six keyword and value pairs in the fixed order shown (the seventh
  anchor, the baseline, is 0). They must be strictly increasing around 0.
- A part or const name is `[A-Za-z0-9_.]+`, at most 31 bytes. A codepoint is `U+`
  and 4 to 6 upper-case hex digits.
- `use U+XXXX` may name an alias and resolves through it; `=` must name an
  emitted, non-alias glyph. `use` nests up to 4 deep.
- There are no fixed caps: every table grows through `fg_alloc`.

### Which error comes first

`fontgen` stops at the first refusal, in this order, and the order matters only
for a file with several faults:

1. Every `const` line is read first (446, 447, 451), wherever it sits, so that an
   `@name` can name a later const.
2. Every other line, in file order: header lines and their operands, then records
   and bodies. The header is checked as a whole (448 missing, 449, 450) when the
   first `const`, `part` or `glyph` arrives, or at the end of the file.
3. After the whole file: aliases and `use`s (452), cycles and depth (453), ink
   (457), coverage (458, waived only by `--partial`), extras (459).

### Command line

```
fontgen <src> <outdir> [--partial] [--poison]    writes font_data_{16,24,32}.kr
fontgen --check <src> [--partial] [--poison]     validates only, prints ok
fontgen --refs <src>                             each glyph's direct uses
```

`--refs` lists the glyphs the file holds and never judges coverage, so a partial
source can be listed: it loads with 458 waived, every other check still running.
It takes neither `--partial` nor `--poison` (461).

## Refusals

Every refusal is one line on stderr, `fontgen: E<code> <NAME>: <detail>
(<file>:<line>)`, exit 1; codes with no source line print `<file>:0`. They are the
`live (host)` block of `docs/ERRORS.md`, 443-461, and no kernel decodes them. Row
H5.0 keeps the registry, the constants in `tools/fontgen.kr` and the corpus
`tests/fontsrc/bad_<code>.strokes` one set; row H5.1 runs each.

| code | name | trigger, and its fixture |
|---|---|---|
| 443 | `E_FONT_SRC_READ` | the source cannot be opened or read whole; run on `/nonexistent/x.strokes` |
| 444 | `E_FONT_OUT_WRITE` | an output file cannot be created, or a write comes up short; no fixture: run on an outdir that does not exist (`good_min` with `--partial`) and under a file-size limit that cuts the first write |
| 445 | `E_FONT_DIRECTIVE` | unknown keyword at the start of a line, or an unknown path command; `bad_445` |
| 446 | `E_FONT_OPERANDS` | wrong operand count, or a malformed name or quoted string; `bad_446` |
| 447 | `E_FONT_NUMBER` | not a decimal integer, outside -4000..4000, an undefined `@const`, a malformed `U+`; `bad_447` |
| 448 | `E_FONT_HEADER` | a header line missing, repeated or after the first record; `bad_448` (no `pen`) |
| 449 | `E_FONT_METRIC_ORDER` | `em` outside 256..2000, metrics out of order, `top - bottom` above 2 em; `bad_449` |
| 450 | `E_FONT_PEN` | diameter outside em/50..em/5, or a style other than `round`; `bad_450` (`square`) |
| 451 | `E_FONT_DUP` | a codepoint, part or const defined twice; `bad_451` |
| 452 | `E_FONT_UNDEF` | `use` or `=` names nothing (also under `--partial`), a part, or an alias; `bad_452` |
| 453 | `E_FONT_CYCLE` | a `use` cycle, or nesting deeper than 4; `bad_453` |
| 454 | `E_FONT_PATH` | a stroke not starting with `M`, an `M` alone, a second `M`, a `Z` not last; `bad_454` |
| 455 | `E_FONT_BLOCK` | `stroke`, `dot` or `use` outside a record, an unclosed record, a stray `end`; `bad_455` |
| 456 | `E_FONT_ADVANCE` | no `adv`, `adv` of 0 or above 2 em, `adv` on a part; `bad_456` |
| 457 | `E_FONT_INK` | a point plus the pen radius outside x 0..adv, y bottom..top; `bad_457` |
| 458 | `E_FONT_MISSING` | a coverage codepoint has no glyph; `bad_458` (run without `--partial`) |
| 459 | `E_FONT_EXTRA` | a glyph outside the coverage list; `bad_459` |
| 460 | `E_FONT_RECORD` | a bitmap offset does not fit its record (the bitmaps pass 256 KiB); `bad_460`, 305 full-box glyphs, run WITHOUT `--check`, with `--partial` and an outdir |
| 461 | `E_FONT_USAGE` | a malformed command line, exit 2, then the usage text; run with no arguments |

Each fixture is the smallest source that trips exactly its code, validated with
`--check --partial` (458 without it). `bad_460` is generated once by a loop and
checked in verbatim: no generator runs in the gate. It validates under `--check`; the rasteriser refuses it at 32 px.

**Every trigger of a code that has several is proven.** `tests/fontsrc/var_<code>_<tag>.strokes`
are the variant fixtures (one per arm of SPEC 6.2's condition column: 82 of them, pinned),
under a prefix H5.0 never reads, so the one-fixture-per-code set stays what it was. The code
is the number in the file name; the first line says where the refusal must land
(`# E452 line 9`), and H5.1 compares the printed line exactly. A few arms share a code
with a neighbour and differ only in the detail (an alias of an alias, `=` naming a part, a
metrics keyword out of order, an empty stroke): H5.1 checks that detail text too. Every
arm has a mutant in `tools/mutate_ui.sh` (`R1`..`R108`) that disables it.

**The accepting side is pinned too.** `good_edges_a/b/c.strokes` sit exactly on every inclusive
bound (em 256 and 2000, top - bottom = 2 em, pen = em/50 and em/5, adv = 2 em, +-4000, a 31-byte
name, a 63-byte font name, a 6-digit `U+`, use depth exactly 4, an ink point on each of the
four edges) and must validate; each bound has a one-step-stricter mutant.

**Out of memory is its own code, 473** (`E_TOOL_NO_MEMORY`, shared by every SP1 desktop tool):
krc's `alloc` returns 0 when its mmap fails, `fg_alloc` tests for it, and the gate runs a
20 000-item glyph under `ulimit -v 40000` and requires the coded refusal, with and without
`--poison`. There is **no source size cap** (SPEC 6.2: no fixed caps); a huge source simply
runs out of memory.

### Decisions and edges

- **Stroke grammar.** `M` first and once, then at least one `L`, `Q` or `C`, then an
  optional final `Z`. `M x y Z` is 454: a `Z` is not a segment.
- **A const value is a decimal integer, never an `@name`** (a narrowing of SPEC 6.2's
  "`@name` may stand wherever a number does", for the controller to record: allowing it
  needs a const-cycle check, and no code fits that). The detail says so.
- **A source that is not a regular readable file** (a directory) is 443. One byte is read
  before the size is trusted, because `file_size` of a directory is
  0x7FFFFFFFFFFFFFFF.
- **A leading UTF-8 byte-order mark is skipped.**
- **Refusal details echo a bad token at most 40 bytes long** (then `...`), with every
  byte outside 0x20..0x7E as `\xHH`.
- **A flag given twice is refused (461).**
- **Resolution order (452).** Aliases first, then the uses of every part, then the uses
  of every glyph, so with two 452s the one reported is not always the first in the file.

## Generation

The state of the glyph set is one machine-read line, `coverage: partial|complete` (D15). `--partial` is used by every
generation and by H4 while it reads `partial`, and never once it reads `complete`. Task F6
flipped it: the gate generates the seed without `--partial` now (only the fixtures and the
edited sources of the negative rows still pass it), and H1.2 asserts the 410. The line itself sits
at the head of the freeze record (below).

### Generator (`tools/fontgen.kr`, SPEC 6.3)

`fontgen <src> <outdir> [--partial] [--poison]` writes `font_data_16.kr`, `_24.kr` and
`_32.kr`. It is three files imported by `tools/fontgen.kr`: `fontgen_parse.kr` (the
source), `fontgen_raster.kr` (strokes to bitmaps) and `fontgen_emit.kr` (the ARF1
blobs and the `.kr` text). Integer maths only, in 1/256 px, and only non-negative
values are divided or shifted (the type-directed `/ % >>` of G25): y is biased by
-bottom and both axes by a 4 px margin, and the glyph origin is pixel column 4.

Per size S, per glyph:

1. **Scale** `v_sub = (v*S*256 + em/2) / em` on the biased value.
2. **Pen** `pen_sub = max(pen*S*256/em, 320)` (an `if`; never under 1.25 px).
   `round(pen_px) = (pen_sub+128)/256`; odd puts the snap targets on pixel CENTRES,
   even on pixel BOUNDARIES (16 and 32 px: centre; 24 px: boundary).
3. **y-snap**: the anchors are the seven metrics and every bar y of the glyph (a
   source y with an exactly horizontal `L` or `Z` closing line). Each snaps to the nearest target, ties toward +infinity, and every other y
   maps piecewise-linearly between consecutive snapped anchors, rounding half up.
4. **Stem x-snap**: a source x with an exactly vertical `L` or `Z` closing line snaps, and every point with
   that same source x moves with it; any other x is only scaled.
5. **Flatten** `Q` and `C` by midpoint subdivision (integer `(a+b)/2`) until the
   second-difference bound is at most 16 sub-units (quadratic: the larger component of
   P0-2P1+P2 at most 64; cubic: 3 times the larger of its two second differences at most
   64), depth cap 8. An explicit stack replaces recursion; segment order is irrelevant.
6. **Coverage**: a 4x4 supersample at sub-offsets 32, 96, 160, 224. A sample is inked
   when it lies within the pen's radius of some segment, by ONE circle `4*d^2 <=
   pen_sub^2` with no division. The `<=` is load-bearing (the `1 3 1` profile rests on
   the equality `4*160^2 = 320^2`). A dot is a zero-length segment whose
   point snaps to the target on BOTH axes (ties toward +infinity, after the y map and the
   stem x map; it is not an anchor for other points), so it is one solid pixel at 16 px,
   a solid 2x2 at 24. The 16 sample bits per
   pixel are OR-ed, so overlapping strokes never darken.
7. **Quantise** `(cov*3 + 8) / 16`; 8. **trim** and record: the advance is
   `round(adv*S/em)`, `top` is the highest inked row minus the baseline row
   `b = r(B)` (B is a snapped target, a multiple of 128: the row containing it, or at 24 px
   the row just above it), and the header's ascent and descent come from the SNAPPED metrics.

The tofu is a rectangle of four explicit `L`s, centreline x from `pen` to `pen + em/2`,
y from 0 to `cap`, drawn with the font's own pen; its advance is the box plus a pen on
each side. It is not a source glyph.

**ARF1 layout (D7)**, little-endian: a 16-byte header with no reserved byte
(`"ARF1"`, u16 px, ascent, descent, line_h, count, tofu_index); the 12-byte glyph
records (`u32 cp, u16 advance, i8 left bearing, i8 top, u8 w, u8 h, u16 offset/4`) in
codepoint order with **tofu last** (`cp = 0xFFFFFFFF`, so `tofu_index = count-1`); then
the bitmaps at 2 bpp, **pixel 0 in bits 7:6**, rows padded to a byte and each bitmap
zero-padded to a multiple of 4. An **alias shares its target's offset**. An empty glyph
has w = h = 0 and offset 0.

**Shape of a generated file (D6)**, one literal per size (Task 0 measured that 64 KB
literals survive on both arches, so no chunking):

```
// GENERATED by tools/fontgen.kr from apexsans.strokes (source FNV-1a 64 <16 hex>) -- do not edit
static uint64 FD16_LEN = <bytes>
static uint64 FD16_FNV = 0x<16 hex>

fn fd16_blob() -> uint64 {
    return "\x41\x52..."
}
```

The comment uses the source's basename and never a date. `FDNN_FNV` is FNV-1a 64 of the
blob. **All three blobs are built before any file is written**, so a 460 at 32 px
leaves the output directory as it was; a refusal at the output stage (444: a file
that cannot be created, or a write that comes up short) names the output file.

**460** is the offset arm only: with the 2 em box (449, 456) w, h and the bearings
always fit, so the only reachable arm is a bitmap offset above 65535*4 bytes, i.e.
the bitmaps passing 256 KiB.

**`--poison`** fills every `fg_alloc` with 0xA5 before use. Row H4 compares a poisoned
run with a plain one (every Linux harness zero-fills, so only the poison shows an
uninitialised read). Statics are zero by the language and are not poisoned.

**Run time** (measured 2026-11-09, x86_64 Linux, the 12-glyph seed): well under 0.1 s;
`bad_460` (305 full-box glyphs at 3 sizes) about 0.15 s. Row H4 prints it and anything
over 60 s is a finding. The bounding-box cull is the lever if the full set is slow.

**The CRLF note (RF1, D18).** CR is whitespace, so a source saved by a Windows editor
parses exactly like the LF one; the last line needs no newline.

### Checking it (`tools/font_check.kr`, rows H5.2-H5.4, H5.7, H5.8)

`font_check` has its own ARF1 reader and imports `../std/font_data_NN.kr` relatively,
so the gate builds one copy inside each fresh generation. Modes: `quality` (H5.4 at
pen 90), `thin` (H5.4 and H5.2 at pen 40), `metrics` (F3: H5.7 and H5.8 over every record at
the three sizes), `metricsself` (F3: the same predicates on hand-made edge values), `h1` (F2: H1.1, H1.3-H1.5, H1.7, H1.8, RF2 and
the H1.6 render FNVs; it also imports `../std/font_aa.kr` and `../std/fb.kr`, so the gate
copies those into each fresh generation too) and `refs <file>` (F4: H5.6, below). The canonical stem profiles are derived
in the file's header comment: pen 90 gives `1 3 1` at 16 px, `3 3` at 24, `3 3 3` at 32;
`good_thin` gives `1 3 1` at every size.

Row **H5.4-dot** runs `quality` over `good_dot` (an H and a full stop): a dot's middle row and
column are the DOT profile, 3 / 3 3 / 3 3 3. Row **H5.4-tie** generates `tie768` (em 768, pen 64,
24 px: a coordinate scaling to exactly k*256+128 at a boundary target) and requires `l` left
bearing 2 and `-` top 7. `good_thin` also holds an `I` and an `=` whose only vertical / only
horizontal side is a `Z` closing line.

Row **H5.4-neg** runs the checker over data that must fail it and pins the exact summary
line: the seed under `thin`, `good_thin` under `quality`, and `neg_wide` (pen 130: runs one
pixel longer than the profile, same leading levels), `neg_narrow` (pen 70: a 32 px run one
pixel shorter), `neg_blank` (glyphs that render nothing) and `neg_none` / `neg_vonly` (no
V or H glyph at all, or no H glyph). They are valid sources under `--partial`; their only
job is to make each rule of the checker fire once.

**H5.7 and H5.8 (F3).** `metrics` prints, per size, six H5.7 lines (F6 added three: NBSP has the space's advance and is empty, U+00AD has `-`'s advance, U+00AD is empty; the ten digits share one
advance; the space is in [S*20/100, S*35/100] px; every record, the space and the tofu included, is in
[1 px, 1.5 em]) and one H5.8 line (every record has left bearing >= -1, left bearing + w <=
advance + 1, top <= ascent, and h - top - 1 <= descent + 1, SPEC 11's amended form). Both
detail lines carry a record count, which the gate pins (98 advances and 98 records at F3, 288 and 288 at F4, 359 and 359 at F5, 411 and 411 at F6:
every ASCII glyph, the 190 Latin letters, the 73 Greek codepoints, the 52 symbols, and the tofu; no record is exempt, the space
included, and the H5.8 line is pinned whole, ascent and descent too), so a loop that stops early
re-pins; F4 to F6 re-pin it as they add records. `top <= ascent` cannot fail on a valid source
(the header's ascent is a row above the tallest possible ink), so `metricsself` is where that
bound is seen to fire, together with every other bound at its edge and one past it, the
signed-byte bias and the record decode on a two-record blob. Row **H5.7-neg** runs `metrics`
over `neg_metrics` (a wide digit, a 0.6 em space, a 1.7 em and an under-pixel advance) and
`neg_none` (no digit, no space); both now also fail the three F6 lines (no NBSP, no U+00AD): 3/24 ok, 21 bad and 6/21 ok, 15 bad. On the F3 data the tightest H5.8 glyphs sit exactly on the
bound at 16 px: `g`, `[` and `]` reach 5 rows below the baseline with descent 4, which the
descent + 1 tolerance allows; no glyph needed its hook raised.

**H5.6 (F4).** `font_check refs <file>` reads `fontgen --refs <source>` and, for each of 208 table
entries (204 at F5; F6 added U+00A2 on c, U+00A5 on Y, U+2026 on the full stop and U+20AC on C; U+00B1 and U+00F7 are built at a dy, so H5.6's dy 0 rule cannot hold them), requires the glyph's line to hold a use of the base CODEPOINT with dy 0, in any position
(D23). A table entry that is an alias is REFUSED (no precomposed letter is an alias, and an alias has
no components), and the table's codepoints must strictly increase, so a duplicated entry cannot drop
a letter. The table is Python `unicodedata` canonical decompositions (161 of the 190 letters), the
plan's eight bar letters, O/o for U+00D8 U+00F8, U+0132 0133 013F 0140 0149 by their compatibility
decompositions, U+00E6 00F0 00FE 0152 0153 (built from a, o, p, O, o), and the two dotless chains
U+0069 -> `stem.i` and U+006A -> `stem.j`. The departures from Unicode's first character: the seven
accented dotted-i letters (U+00EC-00EF, 0129, 012B, 012D) name the dotless U+0131, because
`use U+0069` would keep the dot under the mark; U+0135 names the part `stem.j` (U+0237 is not in the
font). `j` is `use stem.j` + `use dotabove dx 20` and ĵ is `use stem.j` + `use circumflex`, so the
stem has one source. Rows **H5.6** (208 ok) and **H5.6-neg** (edited refs files with exact counts,
an alias and a copy of j among them; usage and an unopenable file exit 2).

**H5.5, H5.9 (F5, F6).** `font_check aliases` checks the 18 twins (Α Β Ε Ζ Η Ι Κ Μ Ν Ο Ρ Τ Υ Χ, ο, U+037E / `;`, and from F6 the micro sign U+00B5 / μ and the middle dot U+00B7 / the ano teleia U+0387) at
each size: all record fields but cp (advance, bearing, top, w, h and the bitmap offset, D7) equal, and the two bitmaps
byte-identical, as two assertions a pair: 18 x 3 x 2 = 108 lines. The generator shares a bitmap only for an alias, so a
copy of A's strokes fails the offset even when unmoved; `aliasself` runs the comparison on hand-made blobs a field and
a byte at a time. `font_check capaccent` checks the seven tonos capitals (Ά Έ Ή Ί Ό Ύ Ώ) against H at each size: the
record's top at most H's top + 1 (the one-pixel snap slack, as H5.8; at 16 px the real tonos capitals use it: top 12 against H's 11, a level-1 fringe): 21 lines; `capaccentself` runs the rule at each
edge. Rows **H5.5**, **H5.5-self**, **H5.5-neg** (a moved apex, one that differs at 24 and 32 px only, an unshared
copy, a missing twin), **H5.9**, **H5.9-self**, **H5.9-neg** (a tonos raised 60 units, a missing capital). The pair table (U+00B5 first) and the capital table must each strictly increase, so a duplicate cannot drop a letter. **H5.9-left** (`capleft <refs>`, with `capleftself`): with the base's `use` dx read from the `fontgen --refs` file (dxp = dx in pixels, rounded), two assertions per capital per size, 42 lines: **L** `bc + minw <= bb + dxp + 1` (the composite's ink begins at least the tonos' own width, 2, 3, 4 px, left of the base's) and **R** `bc + wc <= bb + wb + dxp + 1` (nothing reaches past the base's right edge, so the tonos is not on the right, trailing space or not). The 1 px is the snap of a base drawn at a fractional offset; on real data R's slack is 0 for Ά at 24 and 32 px and for Έ at 24 px. A bounding-box rule: a tonos tucked into the shoulder of the base would fail L. **H5.6-tonos** reads the source: no stroke in `tonos.cap` or `dialytikatonos`. H5.6
gained the 20 tonos and dialytika letters and Θ (204 entries, listed in the checker's comment; 208 from F6).

### The symbols (F6) and the size

52 records: U+00A0-00BF (32), U+00D7, U+00F7, the 17 punctuation codepoints (U+2013 2014 2018 2019 201A 201C 201D 201E
2020 2021 2022 2026 2030 2039 203A 20AC 2122) and U+FFFD. With them the set is the 410 of SPEC 6.1 (**H1.2**: its own
range table sums to 410; the records with cp <= U+10FFFF at each size are exactly the table; exactly one record is
0xFFFFFFFF and `tofu_index` names it). Row H5.3 (the generated set is the source's glyph list) is deleted: H1.2 judges
the set against the spec, not against the source.

Built from existing pieces: ¢ is `use U+0063` (the x-height c, advance 520) plus a bar through the bowl (a capital C with a bar would be the cedi sign), € is `use U+0043` plus two bars, ¥ is `use U+0059` and two bars, ± is
`use U+002B dy 130` and a bar, ÷ is `use U+002D dx 100 dy 40` and two dots, × is the part `times`, … is three `use U+002E`,
the spacing accents are the F4 marks (`diaeresis`, `macron`, `acute`, `cedilla`), the guillemets are the parts `chev.l` and
`chev.r` (« and » use two, ‹ and › one), the curly quotes are the parts `quote.r` and `quote.l` (‚ „ shift them down by
`dy -640`), and the superscripts and the vulgar fractions share the parts `sup1`-`sup4` (a denominator is a `use` at
`dy -410`). Aliases: U+00B5 = U+03BC and U+00B7 = U+0387 (H5.5). U+00A0 is empty with the space's advance (280) and
U+00AD is empty with `-`'s (380): both are checked by H5.7. ¡ and ¿ are the ! and ? turned about the middle of the
ascender-descender span, so they hang to the descender line and ¡ is never an i. No glyph of F1b-F5 changed.

*Size (SPEC 6.4, for Plan C1).* `FD16_LEN` 18 964, `FD24_LEN` 29 776, `FD32_LEN` 47 564 bytes: **96 304 bytes** in all
against the ~86 KB estimate (about 12 percent over). The phone's 24 and 32 px share is 77 340 bytes (80 percent), against SPEC 6.4's "about 60 KB" (29 percent over: Plan C1 re-measures its headroom from this); the
generated `.kr` text is 76 081, 119 329 and 190 481 bytes.

### The Greek (F5)

73 codepoints: U+037E, U+0384-0387, 0388-038A, 038C, 038E-03A1, 03A3-03CE. Fourteen capitals, ο and U+037E are
aliases; Γ Δ Θ Λ Ξ Π Σ Φ Ψ Ω are drawn (Ω is the seed's, Θ is O plus a bar, Ξ is three exact horizontals so
H5.4 samples it like E). The lowercase is drawn in the Latin lowercase's proportions (bowls on the o ellipse, stems
at x 95, tails as in l and t); ι has a small tail like l, ς is c with a tail, ν is a narrow v, υ is a rounded u with
no stem. ά έ ή ί ό ύ ώ ϊ ϋ and the capitals Ϊ Ϋ are composites of the Greek base codepoint (H5.6).

*The tonos.* A steep acute, 40 across and 110 up (70 degrees; the Latin acute is 110 by 125). `tonos` is drawn about x 0
in the lowercase position (centreline y 650..760) and centred over the letter. **On a capital the tonos stands to
its left at cap height**: `tonos.cap` is the same stroke at y 590..700 (ink top 745 = H's), used at dx 70 beside the
capital, which is `use`d at a dx (its tonos width) with the advance widened by the same amount: Ά 100, Έ 130, Ή 130,
Ί 165, Ό 105, Ύ 160, Ώ 100 (Ί and Ύ need more because the top bar and the arms reach the tonos). H5.9 pins that no ink
rises above H (a tonos with `dy @capdy`, as on a Latin capital, is mutant 46). U+0384 is `use tonos` alone.

`tonos.cap` is `use tonos dy -60` and `dialytikatonos` uses `tonos dy 140`: the stroke has one source (row H5.6-tonos).

*Dialytika tonos* (`dialytikatonos`, U+0385, ΐ and ΰ): two dots at y 640, 100 either side of the centre, with the
tonos stacked above and between them (centreline y 790..900, ink top 945, under `top` 960). ϊ ϋ use the F4
`diaeresis`, Ϊ Ϋ the capital one with `dy @capdy`. U+0387 (ano teleia) is a dot at mid x-height.

### The mark parts (F4)

Lowercase marks are drawn about x 0 in their lowercase position (ink bottom 620, top at most 835,
over the x-height 500 and level with the i's dot at 670) and used with `dx` = the base's centre. The
`*.cap` variants (acute grave circumflex caron tilde diaeresis ring macron breve doubleacute
dotabove) are flattened: shifted by `dy @capdy` (200) their centrelines span 845..915, so the ink
reaches exactly `top` 960 (E457) and clears a capital's ink top (745) by about 45 units. That height
is the limit: a capital's ring is a solid disc (r 40) and the flat accents are about 70 units tall.
Cedilla and ogonek hang from the baseline to -205. `apos` is the tick of d' l' t' L'. `stem.j` is the
dotless j. A mark wider than its base widens the advance (ink keeps 20 units clear on both sides).
ĥ and ĺ do not take a mark over the ascender (no room under `top`): ĥ's circumflex stands beside the
stem, ĺ's acute is the capital one beside it (dx 250, advance 375, clear of the stem at 16/24/32 px).
Ķ ķ Ļ ļ Ņ ņ Ŗ ŗ Ģ take a comma below (`commabelow`), as Latvian does; Ş ş Ţ ţ Ç ç keep the cedilla.
The capital double acute's strokes are 140 units apart each side (centrelines 220), so Ő and Ű do not fuse at 24 px.

## Renderer (`std/font_aa.kr`, SPEC 6.4)

No imports; it reads the ARF1 blob and the `std/fb.kr` descriptor by their byte layout
(every multi-byte read is built from bytes: begonia can run MMU-off, where an unaligned load
traps). `utf8_next` rejects overlongs, surrogates, values above U+10FFFF and truncation (each
gives U+FFFD and consumes 1). `font_register(NN, fdNN_blob(), FDNN_LEN)` validates the magic,
px, count, tofu index and that `len` holds the glyph table. `font_glyph` is a binary search
over every record but the last (tofu), falling back to tofu. `font_draw` puts the baseline row
at screen row `y` and a bitmap's first row at `y - top`, clips against the fb and an optional
`{x0, y0, x1, y1}` rect (exclusive), and **never reads the target**.

Two decisions the spec left open:
- **A level-0 pixel is not written.** The palette is `{bg, 1/3, 2/3, fg}` per channel with
  alpha forced to `0xFF`, but entry 0 is never stored: the caller's background (a selection, a
  guide line) shows through, and a blank pixel of a glyph with a negative left bearing cannot
  erase its neighbour's ink. The residual limit: the 1/3 and 2/3 fringes are stored opaque, so
  where two ink boxes overlap the later glyph's fringe wins (no pair overlaps today; F3's `f`
  and `j` may change that). A bitmap covers only its ink box, so **callers must fill the
  text's rect with `bg` before `font_draw`**, or old text shows through; `bg` is what the 1/3
  and 2/3 levels mix toward, so it must be that fill colour.
- **The clip is intersected with the fb with signed compares**, so a clip that starts left of
  or above the fb (a list item scrolled half out of view) draws its visible part.
- **A bitmap that lies outside the registered data, and an fb that is not 32 bpp, draw
  nothing** (no read past the blob, no wrong-width store).

Rows H1.1, H1.3-H1.5, H1.7, H1.8 and RF2 are `font_check h1` (the checker's own ARF1 reader; only
the code under test, `utf8_next`, `font_register`, `font_glyph`, `font_draw`, is `font_aa`).
RF2 draws a 32 px string longer than a 64x64 fb, with a baseline near row 0 and a pen past the
right edge, into a canvas pre-filled with `0xDEADBEEF` (the renderer forces alpha `0xFF`, so
no draw can produce that value), and requires that nothing outside fb and clip changed and
that something inside did.

## Specimen sheets (`tools/fontspec.kr`, `tools/font-sheets.sh`, SPEC 6.6)

`tools/font-sheets.sh` (no argument) regenerates `std/font_data_*` from the strokes and
writes six PNGs to `build/font/specimen_{16,24,32}_{grid,text}.png`, each 1024 px wide
(not checked in), then prints their six paths. It edits the tree: never run it while a gate
of this worktree runs. `fontspec <outdir>` is the renderer half.

- **grid**: every glyph plus the tofu in codepoint order, 16 cells to a row, each with its
  `U+` label (`std/font.kr`, never Apex Sans) and three faint guides: red is the baseline
  row, blue the x-height row (the top ink row of `x`), green the cap-height row (the top ink
  row of `H`). The guides come from the glyphs, not from constants, so a changed metric moves
  them.
- **text**: the calibration glyphs, the Latin pangram, a Czech and a Polish line for Latin
  Extended-A, the Greek pangram, hello's strings, OSK labels and the clock digits, each drawn
  dark-on-light and Nord light-on-dark. At 16 and 24 px only, a x4 nearest-neighbour
  enlargement of 240 px of the first dark-on-light band, starting at its space-free run `Hnopxaeg0άΩ;`, so single pixels can be judged. Until
  the glyph set is complete every uncovered character, the space included, is the tofu.
- The PNG writer is new code (signature, IHDR RGB, IDAT = `78 01` + stored blocks of at most
  65535 bytes + Adler-32 seeded 1, IEND, CRCs from `crc32_compute`). Row H5.10 has Python's
  `zlib` check every chunk CRC, the Adler-32 (by inflating) and the inflated size.

## Style sample (SPEC 6.6 step 1)

The user approved the STYLE of Apex Sans on **2026-11-10**, in their words: "the font is
good. I approve". They judged it on a full-ASCII DRAFT (U+0020-007E, 95 records, drawn in a
scratch copy and rendered at 16, 24 and 32 px), which Task F3 took over as its source without
restyling it. Decided there and kept: pen 90, x-height 500, cap 700, ascender 740, descender
-205, n 560, o 580, H 680, digits tabular at 560, the unslashed `0`, and the draft's wider
`l` 290, `j` 280, `k` 545, `r` 380 and `W` 940.

This is the style sample, **not the freeze record**: it approves the look, not the glyph
set. The full review of all 410 glyphs and the freeze are USER STOP 2 and the record below.

## Freeze record (SPEC 6.6 step 3, plan D15)

Only the user's OK changes the lines from `approved:` down; an agent never edits them to make a row green. (`coverage:` is not one of them: the agent task that finished the set, F6, set it, and S-SKIP couples it to the approval.)
`approved:` is read by the structural row S-SKIP only: while it reads `none`, every other
line here must read `unset` and each row they arm is a counted SKIP; after approval none may
read `unset` and the `coverage:` line (the first line below) must read `complete`. Each pinned
row arms on its own line: H1.6 on `pin H1.6 NN:`, H2.6 on `pin H2.6 C:`, H5.11 on
`fnv font_data_NN:` (the FNV-1a 64 of the whole file, as `tools/fnv.py` prints it).

coverage: complete
approved: 2026-11-12 (user: "I approve")
fnv font_data_16: 07327fe925852469
fnv font_data_24: 43b05887eb181523
fnv font_data_32: 792e9a75604c1c3d
pin H1.6 16: 4a31077b79806447
pin H1.6 24: 5954db6c88fb0e7f
pin H1.6 32: 4742c628d92cd13a
pin H2.6 1: 6d43323ddc01ce72
pin H2.6 2: 5c0c123e41151b21

**The approval (2026-11-12).** The user's words were "I approve". They came after the full sheets
(the six specimens, and the font-draft sheets: alphabets, accented letters, Greek, symbols and the
complete set) and after twelve design points had been listed for them; the user asked to change
none of those twelve. Apex Sans is frozen: every pin above is a measured value (the `fnv` lines
from `tools/fnv.py`, the `H1.6 render` and `H2.6 frame` lines from `font_check h1` and
`ui_check`), `coverage:` reads `complete`, and no row is a counted SKIP any more. A later change
to the font is a new approval and a new record, never an edit made to turn a row green.

**Two commits named "WIP".** `7204dc2` ("sp1/T3 fix round 1 (WIP)") and `4f53e4a` ("sp1/T3 fix
round 1 (WIP 2)") are the one fix round of Task T3 (the desktop toolkit), committed in two
pieces: the `--rects` argument, the S-TRAP pins, error 475, the `build-app.sh` rework and the
narrowing of the build rule in `tools/mutate_ui.sh`; then the repair of the A29 mutant's anchor.
History was not rewritten; this paragraph is the explanation.

## Design guide

Implementer agents write the glyph records from this guide (SPEC 6.5); each authoring
task renders the specimen sheets and looks at them.

- **Metrics** (centrelines, em 1000): x-height 500, cap 700, ascender 740, descender -205,
  top 960, bottom -250, pen 90. A starting point; the style sample confirms or changes
  them. **A centreline must lie within bottom + pen/2 .. top - pen/2 (-205 .. 915)**, or
  it is 457; that is why the descender is -205 and not -210: a descender stem ends ON the
  descender anchor and its ink reaches the -250 bottom exactly.
- **Style.** A plain humanist sans, monoline, upright, open apertures, single-storey `g`,
  double-storey `a`.
- **Proportions** (advances): n 560, o 580, H 680, O 740, M 800, i and l 260, space 280.
  Side bearings from ink to the advance edge: about 60 units for straight sides and 45
  for round ones, so a centreline is about 105 / 90 from the edge. **Digits are tabular**:
  all ten take 560. NBSP equals space.
- **Stroke rules.**
  - Straight stems and bars are single, **exactly** vertical or horizontal `L` segments, so
    the snaps find them.
  - Bowls are `C` (an `o` is four cubics and a `Z`); shoulders and arches are `Q` or `C`
    joined at a stem point that has **the stem's exact x**, so the arch stays attached when
    the stem snaps.
  - Joins happen at shared points; the round pen closes them.
  - Keep control points inside the ink box (457).
  - A `dot`'s point snaps on both axes: one solid pixel at 16 px, a solid 2x2 at 24 (row
    H5.4-dot).
  - A `Z` closing line is a straight side like an `L`: a box closed by `Z` has snapped sides.
- **Reuse.** A Greek letter that is the Latin one is an **alias**; marks are **parts** in
  their lowercase position and `use`d with `dy @capdy` on capitals; a spacing mark is a
  glyph that `use`s its part. `i` is `use stem.i` plus `use dotabove`; `ı` is `use stem.i`
  alone; `j` is `use stem.j` plus `use dotabove`. Đ Ħ Ł Ŧ đ ħ ł ŧ are the base letter plus one bar stroke.
- **D23: a precomposed letter `use`s its base CODEPOINT.** `í` is `use U+0131` + `use acute`
  (the seven accented i use the dotless base; `use U+0069` would keep the dot); j is
  `use stem.j` + `use dotabove` and ĵ is `use stem.j` + `use circumflex`. `fontgen --refs`
  prints direct `use`s only, and a table letter that is an alias is refused by H5.6. Three
  table entries name a part: U+0069 -> `stem.i`, U+006A and U+0135 -> `stem.j`.
- **Greek forms.** α is one bowl with a tail on the right. β γ ζ η μ ξ ρ φ χ ψ descend;
  β δ ζ θ λ ξ φ ascend. ε is the two-bowl form; ι is a short stem with no dot; κ has its
  arms at x-height; ν is pointed; υ is a rounded `u` with no stem; ω is a double bowl; σ
  has a right-hand bar and ς is a separate final form. Γ Δ Θ Λ Ξ Π Σ Φ Ψ Ω are drawn.
- **Tonos and dialytika.** The tonos (U+0384) is a steep acute, about 70 degrees, distinct
  from ´; on lowercase it is centred over the letter. **On capitals it stands to the left at
  cap height**, never above: Ά is `use tonos.cap` at the left plus `use U+0391 dx <width>`, with
  the advance widened by the same amount (H5.9 pins "no ink above cap height"). Dialytika
  is two `dot`s; ΐ and ΰ use dialytika-tonos centred. Details: "The Greek (F5)" above.
- **Task F3 (done)** replaced the seed's records with the user-approved ASCII draft (see
  "Style sample"): all 95 of U+0020-007E, plus the seed's U+03AC and U+03A9. Of the
  seed's calibration glyphs `H n o p x` and the two Greek ones are unchanged; `a e g 0 ;` were
  redrawn in the draft and the approved forms are the draft's.
- **Task F5 (done)** drew the 73 Greek codepoints; the seed's `ά` is now `use U+03B1` plus `use tonos` (D10),
  and its `tonos` part was redrawn about x 0 like the F4 marks; Ω is unchanged.
- **The seed (Task F1b)** was the header and the calibration set `H n o p x a e g 0 ά Ω ;`,
  12 of the 410; `ά` carried its own alpha strokes (D10). F3 Latin basic (95), F4 Latin letters (190), F5 Greek (73) and F6
  symbols (52) absorbed the seed and finished the set (`coverage: complete`).
