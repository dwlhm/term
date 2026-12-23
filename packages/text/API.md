# `packages/text` API Reference

Public declarations exported by the five packages under `packages/text`:

- [`segment`](#package-segment) — UAX #29 grapheme cluster & word segmentation
- [`bidi`](#package-bidi) — UAX #9 bidirectional algorithm
- [`linebreak`](#package-linebreak) — UAX #14 line breaking
- [`core` (`package text_core`)](#package-text_core) — FreeType/HarfBuzz shaping, metrics, variations, fallback, glyph cache
- [`layout` (`package text_layout`)](#package-text_layout) — multi-span paragraph layout, hit testing, caret & selection geometry

---

## `package segment`

Import path: `packages/text/segment`. Zero heap allocations; all property lookups use generated two-stage rodata tables (Unicode 18.0.0).

### `grapheme_next`

```odin
@(require_results)
grapheme_next :: proc(s: string, start: int) -> int
```

Returns the byte offset of the next extended grapheme cluster boundary in `s` strictly after `start` (UAX #29). Clamps `start < 0` to `0`; returns `len(s)` if `start >= len(s)`.

### `grapheme_prev`

```odin
@(require_results)
grapheme_prev :: proc(s: string, start: int) -> int
```

Returns the byte offset of the previous extended grapheme cluster boundary in `s` strictly before `start` (UAX #29, without rescanning from 0). Returns `0` if `start <= 0` or `len(s) == 0`; clamps `start > len(s)` to `len(s)`. If `start` falls inside a multi-byte UTF-8 sequence, steps back to that code point's start first and returns the largest forward boundary `< start`.

### `word_next`

```odin
@(require_results)
word_next :: proc(s: string, start: int) -> int
```

Returns the byte offset of the next word boundary in `s` strictly after `start` (UAX #29). Clamps `start < 0` to `0`; returns `len(s)` if `start >= len(s)`.

### `word_prev`

```odin
@(require_results)
word_prev :: proc(s: string, start: int) -> int
```

Returns the byte offset of the previous word boundary in `s` strictly before `start` (UAX #29, without rescanning from 0). Same clamping and mid-UTF-8 semantics as `grapheme_prev`.

---

## `package bidi`

Import path: `packages/text/bidi`. Single-paragraph Unicode Bidirectional Algorithm (UAX #9, Unicode 18.0.0). Zero heap allocations on resolution and reordering paths when using caller-supplied `Scratch` buffers.

### Constants

```odin
MAX_DEPTH         :: 125
MAX_BRACKET_STACK :: 63
LEVEL_REMOVED     :: u8(0xFF) // sentinel level for X9-removed characters (RLE, LRE, RLO, LRO, PDF, BN)
```

### Types

```odin
Direction :: enum u8 {
	Auto_LTR,
	LTR,
	RTL,
}

Class :: enum u8 {
	L   = 0,  R   = 1,  AL  = 2,  EN  = 3,  ES  = 4,  ET  = 5,
	AN  = 6,  CS  = 7,  NSM = 8,  BN  = 9,  B   = 10, S   = 11,
	WS  = 12, ON  = 13, LRE = 14, LRO = 15, RLE = 16, RLO = 17,
	PDF = 18, LRI = 19, RLI = 20, FSI = 21, PDI = 22,
}

Bracket_Type :: enum u8 {
	None,
	Open,
	Close,
}

Level_Run :: struct {
	start:           i32,
	end:             i32,
	next_run:        i32,
	level:           u8,
	is_continuation: bool,
}

Bracket_Pair :: struct {
	open_idx:  i32,
	close_idx: i32,
}

Scratch :: struct {
	orig_classes:  []Class,
	classes:       []Class,
	runes:         []rune,
	matching_pdi:  []i32,
	run_of_char:   []i32,
	runs:          []Level_Run,
	seq_indices:   []i32,
	bracket_pairs: []Bracket_Pair,
}
```

For a paragraph of `N` code points, `Scratch` requires `len >= N` for `orig_classes`, `classes`, `matching_pdi`, `run_of_char`, `runs`, `seq_indices`, and `runes` (the last only for `bidi_levels`), and `len >= N / 2` for `bracket_pairs`.

### Procedures

#### `scratch_init` / `scratch_destroy`

```odin
scratch_init    :: proc(s: ^Scratch, capacity: int, allocator := context.allocator) -> mem.Allocator_Error
scratch_destroy :: proc(s: ^Scratch, allocator := context.allocator)
```

Allocates or frees reusable `Scratch` buffers sized for up to `capacity` code points.

#### `bidi_class` / `bidi_bracket` / `bidi_mirroring_glyph`

```odin
bidi_class           :: proc(cp: rune) -> Class
bidi_bracket         :: proc(cp: rune) -> (paired: rune, kind: Bracket_Type)
bidi_mirroring_glyph :: proc(cp: rune) -> (mirror: rune, ok: bool)
```

O(1) / binary-search lookups into generated UCD 18.0.0 rodata tables for `Bidi_Class`, `Bidi_Paired_Bracket` (BD16), and `Bidi_Mirroring_Glyph` (L4 helper).

#### `bidi_levels` / `bidi_levels_runes` / `bidi_levels_classes`

```odin
bidi_levels         :: proc(text: string, base: Direction, levels: []u8, scratch: ^Scratch) -> (count: int, resolved_base: u8, ok: bool)
bidi_levels_runes   :: proc(runes: []rune, base: Direction, levels: []u8, scratch: ^Scratch) -> (resolved_base: u8, ok: bool)
bidi_levels_classes :: proc(classes: []Class, base: Direction, levels: []u8, scratch: ^Scratch) -> (resolved_base: u8, ok: bool)
```

Resolves single-paragraph embedding levels (P2–P3, X1–X10, W1–W7, N0–N2, I1–I2, L1). Writes one level per code point (or `LEVEL_REMOVED` for X9-removed characters) into `levels`. Returns `ok = false` if `levels` or `scratch` has insufficient capacity.

#### `bidi_reorder`

```odin
bidi_reorder :: proc(levels: []u8, order: []i32) -> (count: int, ok: bool)
```

Applies UAX #9 rule L2 to compute visual left-to-right ordering of logical indices from resolved `levels`. Omits `LEVEL_REMOVED` entries. Returns `ok = false` if `len(order)` is too small.

---

## `package linebreak`

Import path: `packages/text/linebreak`. UAX #14 (Unicode 18.0.0, rev 57) default rules LB1–LB31 with zero heap allocations and `contextless` procedures.

### Constants

```odin
MAX_CODEPOINT :: 0x10FFFF
STAGE1_SHIFT  :: 9
STAGE2_SHIFT  :: 4
STAGE2_MASK   :: 0x1F
STAGE3_MASK   :: 0x0F
OUT_OF_RANGE  :: Props{class = .AL}
LB10_AL       :: Props{class = .AL, east_asian = false, ext_pict_cn = false}
```

### Types

```odin
Break :: enum u8 {
	Allowed,   // Direct or indirect break opportunity (÷)
	Mandatory, // Mandatory break (!): after BK, CR (not before LF), LF, NL, or at eot
}

Class :: enum u8 {
	AL, AL_Dotted_Circle, AK, AP, AS, B2, BA, BB, BK, CB, CL, CM, CP, CR,
	EB, EM, EX, GL, H2, H3, HH, HL, HY, ID, IN, IS, JL, JT, JV, LF, NL,
	NS, NU, OP, PO, PR, QU, QU_Pi, QU_Pf, RI, SP, SY, VF, VI, WJ, ZW, ZWJ,
}

Props :: bit_field u8 {
	class:       Class | 6, // Resolved Line_Break class (after LB1)
	east_asian:  bool  | 1, // East_Asian_Width in {F, W, H}
	ext_pict_cn: bool  | 1, // Extended_Pictographic=Yes && General_Category=Cn
}

Iterator :: struct { ... } // O(1) stack state for streaming iteration
```

### Procedures

#### `props`

```odin
props :: #force_inline proc "contextless" (r: rune) -> Props
```

Returns resolved UAX #14 properties for `r` in O(1) via 3-stage rodata tables.

#### `iterator_make` / `iterator_next`

```odin
iterator_make :: proc "contextless" (s: string) -> Iterator
iterator_next :: proc "contextless" (it: ^Iterator) -> (pos: int, kind: Break, ok: bool)
```

Streams all UAX #14 break opportunities over `s` in O(n) total time and O(1) stack space. Returns `(len(it.s), .Mandatory, false)` once exhausted (and immediately for empty strings).

#### `line_break_next`

```odin
line_break_next :: proc "contextless" (s: string, start: int) -> (pos: int, kind: Break)
```

Returns the next break opportunity strictly after byte offset `start` in `s`, or `(len(s), .Mandatory)` when `start >= len(s)`. Prefer `iterator_make` + `iterator_next` for full-string iteration.

---

## `package text_core`

Import path: `packages/text/core`. FreeType 2 + HarfBuzz shaping, OpenType features & variable fonts, line metrics, per-grapheme font fallback, and fixed-capacity LRU glyph rasterization cache. Zero Odin heap allocations on `shape_line` and `glyph_raster` after warm-up.

### Constants

```odin
FALLBACK_MISS_CACHE_SIZE :: 256
```

### Errors & Handles

```odin
Error :: enum u8 {
	None = 0,
	Invalid_Argument,
	Init_Failed,
	File_Not_Found,
	Invalid_Font,
	Capacity,
	Unsupported, // fallback_system on an OS without an OS fallback backend
}

// 1-based opaque handle into Library.faces; 0 is invalid.
Face :: distinct u32

// OpenType 4-byte tag, e.g. Tag{'w', 'g', 'h', 't'} or Tag{'l', 'i', 'g', 'a'}.
Tag :: distinct [4]u8
```

### Configuration & Library

```odin
Config :: struct {
	max_faces:           int, // 0 -> 64
	hb_buffer_cap:       int, // 0 -> 1024
	glyph_cache_entries: int, // 0 -> 256
	glyph_cache_bytes:   int, // 0 -> glyph_cache_entries * 64 KiB
	max_variations:      int, // 0 -> 16 (max len(Style.variations))
	max_var_instances:   int, // 0 -> 64 (distinct (face, coords) kept before LRU recycle)
	max_features:        int, // 0 -> 32 (max len(Style.features))
	line_glyph_cap:      int, // 0 -> 1024 (internal buffer when shape_line glyphs_buf == nil)
	line_caret_cap:      int, // 0 -> 1025 (internal buffer when shape_line carets_buf == nil)
}

Library :: struct { ... }

Glyph_Cache_Stats :: struct {
	hits:           u64,
	misses:         u64,
	evictions:      u64,
	count:          int,
	capacity:       int,
	bytes_used:     int,
	bytes_capacity: int,
}
```

#### `library_init` / `library_destroy` / `library_glyph_cache_stats`

```odin
@(require_results)
library_init              :: proc(lib: ^Library, cfg: Config = {}, allocator := context.allocator) -> Error
library_destroy           :: proc(lib: ^Library)
library_glyph_cache_stats :: proc(lib: ^Library) -> Glyph_Cache_Stats
```

`library_init` initializes FreeType, a reusable HarfBuzz buffer, fixed-capacity face table, variation table, internal shaping buffers, and LRU glyph cache. `library_destroy` releases all faces, OS fallback handles, buffers, and the FreeType library.

### Faces, Metrics & Variations

```odin
Metric_Source :: enum u8 {
	Typo,   // OS/2 sTypoAscender, sTypoDescender, sTypoLineGap
	Hhea,   // hhea ascender, descender, lineGap
	Win,    // OS/2 usWinAscent, -usWinDescent, line_gap = 0
	Strike, // SFNT bitmap-only strike metrics (CBLC/EBLC SbitLineMetrics)
	Native, // Non-SFNT format metrics (Type 1, BDF, PCF, FNT)
}

Line_Metrics :: struct {
	ascent:   f32, // px, y-up (positive above baseline)
	descent:  f32, // px, y-up (typically negative below baseline)
	line_gap: f32,
}

Face_Metrics :: struct {
	typo:        Line_Metrics,
	hhea:        Line_Metrics,
	win:         Line_Metrics,
	has_os2:     bool,
	has_hhea:    bool,
	source:      Metric_Source,
	ascent:      f32,
	descent:     f32,
	line_height: f32, // ascent - descent + line_gap for picked source
}

Variation :: struct {
	tag:   Tag,
	value: f32, // design-space value (clamped to [min, max])
}

Axis :: struct {
	tag:     Tag,
	min:     f32,
	default: f32,
	max:     f32,
	hidden:  bool,
}

Instance :: struct {
	name:   string, // points into Library; valid until library_destroy
	coords: []f32,  // design coordinates in axis order
}
```

#### `face_load` / `face_load_memory`

```odin
@(require_results)
face_load        :: proc(lib: ^Library, path: string, face_index: int = 0) -> (Face, Error)
@(require_results)
face_load_memory :: proc(lib: ^Library, data: []u8, face_index: int = 0) -> (Face, Error)
```

Loads a font face into `lib`'s fixed-capacity face table. `face_load_memory` clones `data` with `lib`'s allocator so the caller may free or reuse `data` immediately after return.

#### `face_metrics` / `face_axes` / `face_instances` / `face_glyph_index` / `face_is_color`

```odin
@(require_results)
face_metrics     :: proc(lib: ^Library, style: Style) -> (Face_Metrics, Error)
@(require_results)
face_axes        :: proc(lib: ^Library, face: Face, out: []Axis) -> (int, Error)
@(require_results)
face_instances   :: proc(lib: ^Library, face: Face, out: []Instance, coord_buf: []f32) -> (int, Error)
@(require_results)
face_glyph_index :: proc(lib: ^Library, face: Face, r: rune) -> u32
@(require_results)
face_is_color    :: proc(lib: ^Library, face: Face) -> bool
```

`face_metrics` returns all three OpenType metric sets (with MVAR deltas at `style.variations`) plus the selected set. `face_axes` and `face_instances` copy variation metadata into caller buffers, returning `(count, .Capacity)` without writing if the buffer is too short. `Instance.name` remains valid until `library_destroy(lib)`. `face_glyph_index` returns the cmap glyph ID for `r` (or `0` if unmapped/invalid). `face_is_color` reports whether `face` has `FT_FACE_FLAG_COLOR`.

### Font Fallback

```odin
Resolve_Status :: enum u8 {
	Found,
	Missing,
	Over_Capacity,
}

Presentation :: enum u8 {
	Text,        // default text presentation
	Text_Forced, // base + U+FE0E (non-color faces preferred)
	Emoji,       // default emoji, base + U+FE0F, or modifier sequence (color faces preferred)
}
```

#### `fallback_append` / `fallback_system`

```odin
@(require_results)
fallback_append :: proc(lib: ^Library, base: Face, face: Face) -> Error
@(require_results)
fallback_system :: proc(lib: ^Library, base: Face) -> Error
```

`fallback_append` appends `face` to `base`'s explicit fallback chain (idempotent). `fallback_system` enables on-demand OS fallback (CoreText on macOS, Fontconfig on Linux, DirectWrite on Windows; returns `.Unsupported` on other OSes) within `Config.max_faces`.

#### System Font Discovery

```odin
System_Font_Class :: enum u8 {
	Mono,
	Sans,
}

Font_Match :: struct {
	path:       string,
	face_index: int,
}

@(require_results)
system_font_default :: proc(class: System_Font_Class, path_buf: []u8) -> (match: Font_Match, ok: bool)
@(require_results)
system_font_by_name :: proc(name: string, path_buf: []u8) -> (match: Font_Match, ok: bool)
@(require_results)
system_font_cascade :: proc(class: System_Font_Class, max_count: int, allocator := context.allocator) -> []Font_Match
@(require_results)
system_font_for_codepoint :: proc(
	lib:        ^Library,
	cp:         rune,
	class:      System_Font_Class,
	want_color: bool,
	path_buf:   []u8,
) -> (match: Font_Match, ok: bool)
```

Cross-platform OS font discovery backed by CoreText (macOS), Fontconfig (Linux), and DirectWrite (Windows, `system_font_for_codepoint`). `system_font_for_codepoint` reuses `lib`'s FreeType handle when non-nil and validates color/non-color and glyph coverage.

#### Character Property Helpers

```odin
is_emoji_presentation  :: proc(r: rune) -> bool
is_emoji_modifier_base :: proc(r: rune) -> bool
is_emoji_modifier      :: proc(r: rune) -> bool
is_default_ignorable   :: proc(r: rune) -> bool
grapheme_presentation  :: proc(first: rune, second: rune) -> Presentation
needs_glyph            :: proc(r: rune) -> bool
```

UTS #51 / UCD 18.0.0 property queries used by fallback resolution.

### Shaping & Rasterization

```odin
Feature :: struct {
	tag:   Tag,
	value: u32, // 0 = off, 1 = on (or alternate index)
	start: u32, // UTF-8 byte offset in text
	end:   u32, // UTF-8 byte offset in text; 0 = end of text
}

Direction :: enum u8 {
	LTR = 0,
	RTL = 1,
}

Style :: struct {
	face:           Face,
	size_px:        f32,
	variations:     []Variation,
	features:       []Feature,
	letter_spacing: f32,       // extra horizontal advance (px) per grapheme cluster
	direction:      Direction, // default .LTR
}

Glyph :: struct {
	face:      Face,
	glyph_id:  u32,
	cluster:   u32, // UTF-8 byte offset in input text
	x:         f32, // pen x + x_offset (px)
	y:         f32, // pen y + y_offset (px, y grows UPWARD; screen y = baseline - y)
	x_advance: f32,
	y_advance: f32,
	x_offset:  f32,
	y_offset:  f32,
}

Line :: struct {
	glyphs:                  []Glyph,
	carets:                  []f32, // one x per UAX #29 grapheme boundary (len = graphemes + 1)
	width:                   f32,
	ascent:                  f32,
	descent:                 f32,
	line_height:             f32,
	metrics_source:          Metric_Source,
	missing_graphemes:       int,
	over_capacity_graphemes: int,
}

Pixel_Format :: enum u8 {
	Gray8,
	BGRA8_Premultiplied,
}

Bitmap :: struct {
	pixels: []u8,
	width:  int,
	height: int,
	pitch:  int,
	left:   int,
	top:    int,
	format: Pixel_Format,
	scale:  f32, // 1.0 for scalable faces; size_px / strike_px for fixed-strike bitmaps
}
```

#### `shape_line`

```odin
@(require_results)
shape_line :: proc(
	lib: ^Library,
	text: string,
	style: Style,
	glyphs_buf: []Glyph = nil,
	carets_buf: []f32 = nil,
) -> (line: Line, err: Error)
```

Shapes a single run (`style.direction` `.LTR` or `.RTL`) with per-grapheme fallback and UAX #29 grapheme-boundary caret positions (including GDEF ligature carets).

- **Buffer lifetime**: When `glyphs_buf` or `carets_buf` is `nil`, `shape_line` uses `lib`'s pre-allocated internal buffer (`Config.line_glyph_cap` / `Config.line_caret_cap`); returned slices remain valid until the next `shape_line` call on `lib` or `library_destroy(lib)`. Passing a non-nil zero-length slice returns `Error.Capacity`.

#### `glyph_raster`

```odin
@(require_results)
glyph_raster :: proc(lib: ^Library, g: Glyph, style: Style, subpixel_x: f32 = 0) -> (bmp: Bitmap, err: Error)
```

Rasterizes `g` from `g.face` at `style.size_px` and `style.variations`, backed by `lib`'s fixed-capacity LRU glyph cache. For scalable faces, the fractional part of `subpixel_x` is quantized into 4 quarter-pixel bins (`0`, `0.25`, `0.5`, `0.75`). Empty glyphs (e.g. space) return `pixels = nil, width = 0, height = 0` with `Error.None`.

- **Bitmap lifetime**: `bmp.pixels` points into `lib`'s glyph cache arena and is valid only until the next `glyph_raster` call on the same `Library` (which may evict entries or compact the arena).

---

## `package text_layout`

Import path: `packages/text/layout`. Multi-line rich paragraph layout built on `core`, `bidi`, `linebreak`, and `segment`. Zero Odin heap allocations on `layout_paragraph`, `layout_hit_test`, `layout_caret_rect`, and `layout_selection_rects` after `layout_init`.

### Types

```odin
Error :: enum u8 {
	None = 0,
	Invalid_Argument,
	Init_Failed,
	Capacity,
	Core_Error, // underlying text/core error recorded in Layout.last_core_error
}

Align :: enum u8 {
	Start,  // Left for LTR paragraph, Right for RTL paragraph
	Center,
	End,    // Right for LTR paragraph, Left for RTL paragraph
	Left,
	Right,
}

Base_Direction :: enum u8 {
	Auto, // UAX #9 P2-P3 (defaults to LTR if no strong character)
	LTR,
	RTL,
}

Span :: struct {
	start:   int, // inclusive UTF-8 byte offset
	end:     int, // exclusive UTF-8 byte offset
	style:   core.Style,
	user_id: u32,
}

Paragraph_Options :: struct {
	max_width:         f32,            // <= 0 or +Inf = no word wrapping (hard breaks only)
	align:             Align,          // default .Start
	base_direction:    Base_Direction, // default .Auto
	line_height_scale: f32,            // 0 uses 1.0
	max_lines:         int,            // 0 = unlimited; > 0 caps line count; < 0 = Invalid_Argument
	ellipsis:          string,         // optional suffix appended when truncated by max_lines
}

Config :: struct {
	max_codepoints:    int, // 0 -> 4096
	max_lines:         int, // 0 -> 256
	max_glyphs:        int, // 0 -> 8192
	max_runs_per_line: int, // 0 -> 256
}

Layout_Glyph :: struct {
	using glyph: core.Glyph, // cluster is a UTF-8 byte offset into the paragraph text
	span_index:  int,
	user_id:     u32,
	rtl:         bool,
}

Visual_Line :: struct {
	start_byte:   int,            // logical UTF-8 byte start
	end_byte:     int,            // logical UTF-8 byte end (excluding trailing hard break)
	raw_end_byte: int,            // logical UTF-8 byte end (including trailing hard break)
	glyphs:       []Layout_Glyph, // visual left-to-right order; x includes alignment x_offset
	x_offset:     f32,
	width:        f32,
	ascent:       f32,
	descent:      f32,
	height:       f32,
	baseline_y:   f32, // y-down baseline from paragraph top (y = 0)
	top_y:        f32, // y-down top of line box
	rtl:          bool,
	truncated:    bool,
}

Rect :: struct {
	x, y, w, h: f32,
}

Hit_Result :: struct {
	byte_offset: int,
	line_index:  int,
	trailing:    bool,
}

Layout :: struct {
	lines:           []Visual_Line,
	line_count:      int,
	glyphs:          []Layout_Glyph,
	glyph_count:     int,
	width:           f32,
	height:          f32,
	base_rtl:        bool,
	text_len:        int,
	text:            string, // non-owning slice from last layout_paragraph call
	last_core_error: core.Error,
	// ... internal reusable scratch buffers
}
```

### Procedures

#### `layout_init` / `layout_destroy`

```odin
@(require_results)
layout_init    :: proc(l: ^Layout, cfg: Config = {}, allocator := context.allocator) -> Error
layout_destroy :: proc(l: ^Layout)
```

Allocates or releases all reusable scratch and output buffers in `l`.

#### `layout_lines`

```odin
layout_lines :: proc(l: ^Layout) -> []Visual_Line
```

Returns `l.lines[:l.line_count]` from the last `layout_paragraph` call. Slices remain valid until the next `layout_paragraph` call or `layout_destroy(l)`.

#### `layout_paragraph`

```odin
@(require_results)
layout_paragraph :: proc(
	l: ^Layout,
	lib: ^core.Library,
	text: string,
	spans: []Span,
	opts: Paragraph_Options = {},
) -> Error
```

Lays out a single paragraph (which may contain hard line breaks) with UAX #9 bidi resolution, UAX #14 wrapping, emergency grapheme wrapping for over-long tokens, alignment, and optional `max_lines` + `ellipsis` truncation.

- **Preconditions**: `len(spans) > 0`. For non-empty `text`, `spans` must contiguously partition `[0, len(text))` with `s.start < s.end` and `spans[i].start == spans[i-1].end`.
- **Lifetime**: `Layout.text` stores `text` without copying; keep `text` alive while querying `layout_hit_test`, `layout_caret_rect`, or `layout_selection_rects`.

#### `layout_hit_test`

```odin
layout_hit_test :: proc(l: ^Layout, x, y: f32) -> Hit_Result
```

Maps a paragraph-local point `(x, y)` (y growing downward from paragraph top) to the nearest UTF-8 `byte_offset`, `line_index`, and `trailing` half flag.

#### `layout_caret_rect`

```odin
layout_caret_rect :: proc(l: ^Layout, byte_offset: int) -> Rect
```

Returns a zero-width vertical caret `Rect` (`w = 0`, `h = line.height`) at `byte_offset`, interpolating linearly inside multi-byte or ligature clusters.

#### `layout_selection_rects`

```odin
layout_selection_rects :: proc(l: ^Layout, start_byte, end_byte: int, out: []Rect) -> []Rect
```

Writes visual highlight rectangles for UTF-8 byte range `[min(start_byte, end_byte), max(start_byte, end_byte))` into `out` and returns the populated sub-slice. Merges adjacent visual clusters on the same line and emits separate rectangles for discontinuous visual runs in mixed LTR/RTL lines.
