package sprite

// Text_Shaper: fonts by weight, and a fixed-capacity cache of shaped runs.
//
// text_measure, text_carets and sprite_push_text all take their run from
// text_shape, so layout, carets and drawn glyphs come from one shaping result.
//
// Invariants:
// - Lines are shaped at the raster size (size_px * density). Glyph positions
//   are physical pixels; width, carets and line metrics are those values
//   divided by density (logical pixels).
// - No heap allocation after text_shaper_init, except inside text/core when a
//   grapheme makes it load another OS fallback face.
// - A run is found by (text_hash, weight, size_bits, density_bits) and then
//   compared with the cached text, so a hash collision cannot show wrong text.
// - A line longer than a cache slot is shaped on every call, never truncated.

import "base:runtime"
import "core:hash"
import "core:math"
import "core:mem"
import tc "../../../text/core"

RUN_CACHE_WAYS          :: 8
DEFAULT_RUN_CACHE_SETS  :: 32
RUN_MAX_GLYPHS          :: 128
RUN_MAX_CARETS          :: 129
RUN_MAX_TEXT_BYTES      :: 256
DEFAULT_MAX_LINE_GLYPHS :: 16384

// text/core's own bitmap cache only passes a bitmap on to the atlas, so it is
// kept small; it must hold one bitmap of MAX_CELL_EXTENT in BGRA8.
@(private = "file")
RASTER_CACHE_ENTRIES :: 32
@(private = "file")
RASTER_CACHE_BYTES :: 2 * MAX_CELL_EXTENT * MAX_CELL_EXTENT * 4

Font_Weight :: enum u8 {
	Regular,
	Medium,
	Semi_Bold,
	Bold,
}

// WEIGHT_VALUE is each weight on the OpenType scale. OS/2 usWeightClass
// (learn.microsoft.com/typography/opentype/spec/os2): "400 Normal (Regular)",
// "500 Medium", "600 Semi-bold (Demi-bold)", "700 Bold". The 'wght' axis uses
// the same scale (spec/dvaraxistag_wght): "Values can be interpreted in direct
// comparison to values for usWeightClass in the OS/2 table".
@(rodata)
WEIGHT_VALUE := [Font_Weight]f32{
	.Regular   = 400,
	.Medium    = 500,
	.Semi_Bold = 600,
	.Bold      = 700,
}

@(private = "file")
WGHT_TAG :: tc.Tag{'w', 'g', 'h', 't'}
@(private = "file")
WGHT_REGULAR :: f32(400)
@(private = "file")
MAX_FACE_AXES :: 64

Font_Source :: struct {
	path:       string,
	face_index: int,
}

// Font_Set names the font files. weights[.Regular] is required. A weight with
// an empty path uses the Regular file: at its own 'wght' value when that file
// has the axis, otherwise as Regular. It is never emboldened artificially.
Font_Set :: struct {
	weights:         [Font_Weight]Font_Source,
	fallbacks:       []Font_Source, // tried in order for graphemes the weight's face lacks
	system_fallback: bool,          // then ask the OS (no effect where text/core has no backend)
}

Shaper_Config :: struct {
	run_cache_sets:  int, // 0 uses DEFAULT_RUN_CACHE_SETS; must be a power of two; capacity = sets * RUN_CACHE_WAYS
	max_line_glyphs: int, // 0 uses DEFAULT_MAX_LINE_GLYPHS: the longest line, in glyphs and in graphemes
}

// Weight_Source tells where a weight's glyphs come from.
Weight_Source :: enum u8 {
	File,             // its own font file
	Variation,        // the Regular file's 'wght' axis
	Regular_Fallback, // no such weight: drawn as Regular
}

Text_Style :: struct {
	weight:  Font_Weight,
	size_px: f32, // logical font size
	density: f32, // physical pixels per logical pixel
}

// Text_Run is one shaped line. Its slices stay valid until the next call that
// shapes with the same Text_Shaper.
Text_Run :: struct {
	glyphs:                  []tc.Glyph, // physical px from the line start; y grows upward
	carets:                  []f32,      // logical px, one per UAX #29 grapheme boundary
	width:                   f32,        // logical px, as are the metrics below
	ascent:                  f32,
	descent:                 f32,
	line_height:             f32,
	missing_graphemes:       int, // no face covers them: drawn as .notdef
	over_capacity_graphemes: int, // of missing: an OS face covers them, but the face table is full
}

Shaper_Stats :: struct {
	hits:      u64,
	misses:    u64,
	evictions: u64,
	uncached:  u64, // lines too long for a cache slot
}

Text_Shaper :: struct {
	lib:       tc.Library,
	weights:   [Font_Weight]Weight_Face,
	cache:     Run_Cache,
	stats:     Shaper_Stats,
	ready:     bool,
}

@(private)
Weight_Face :: struct {
	face:       tc.Face,
	source:     Weight_Source,
	variations: [1]tc.Variation,
	var_count:  int,
}

@(private)
Run_Key :: struct {
	text_hash:    u64,
	size_bits:    u32,
	density_bits: u32,
	weight:       Font_Weight,
}

@(private)
Run_Slot :: struct {
	key:       Run_Key,
	last_used: u64, // 0 = empty
	text_len:  int,
	run:       Text_Run, // glyphs and carets point into the arrays below
	text:      [RUN_MAX_TEXT_BYTES]u8,
	glyphs:    [RUN_MAX_GLYPHS]tc.Glyph,
	carets:    [RUN_MAX_CARETS]f32,
}

// Run_Cache is set-associative: a key maps to one set of RUN_CACHE_WAYS slots,
// and the least recently used slot of that set is replaced.
@(private)
Run_Cache :: struct {
	slots:     []Run_Slot,
	set_mask:  u64,
	clock:     u64,
	allocator: runtime.Allocator,
}

// text_shaper_init loads the fonts and allocates the cache. A font file that is
// named but cannot be loaded is an error. After an error the shaper is empty.
@(require_results)
text_shaper_init :: proc(s: ^Text_Shaper, fonts: Font_Set, cfg: Shaper_Config = {}, allocator := context.allocator) -> tc.Error {
	if s == nil do return .Invalid_Argument
	s^ = {}
	if len(fonts.weights[.Regular].path) == 0 do return .Invalid_Argument
	if cfg.run_cache_sets < 0 || cfg.max_line_glyphs < 0 do return .Invalid_Argument
	sets := cfg.run_cache_sets if cfg.run_cache_sets > 0 else DEFAULT_RUN_CACHE_SETS
	if !math.is_power_of_two(sets) do return .Invalid_Argument
	line_cap := cfg.max_line_glyphs if cfg.max_line_glyphs > 0 else DEFAULT_MAX_LINE_GLYPHS

	tc.library_init(&s.lib, {
		glyph_cache_entries = RASTER_CACHE_ENTRIES,
		glyph_cache_bytes   = RASTER_CACHE_BYTES,
		line_glyph_cap      = line_cap,
		line_caret_cap      = line_cap + 1,
	}, allocator) or_return

	if err := _load_fonts(s, fonts); err != .None {
		tc.library_destroy(&s.lib)
		s^ = {}
		return err
	}

	slots, alloc_err := make([]Run_Slot, sets * RUN_CACHE_WAYS, allocator)
	if alloc_err != nil {
		tc.library_destroy(&s.lib)
		s^ = {}
		return .Init_Failed
	}
	s.cache = {
		slots     = slots,
		set_mask  = u64(sets - 1),
		allocator = allocator,
	}
	s.ready = true
	return .None
}

text_shaper_destroy :: proc(s: ^Text_Shaper) {
	if s == nil || !s.ready do return
	delete(s.cache.slots, s.cache.allocator)
	tc.library_destroy(&s.lib)
	s^ = {}
}

// text_weight_source reports where weight's glyphs come from.
text_weight_source :: proc "contextless" (s: ^Text_Shaper, weight: Font_Weight) -> Weight_Source {
	return s.weights[weight].source
}

@(private = "file")
_load_fonts :: proc(s: ^Text_Shaper, fonts: Font_Set) -> tc.Error {
	for weight in Font_Weight {
		src := fonts.weights[weight]
		has_file := len(src.path) > 0
		wf := &s.weights[weight]
		if has_file {
			wf.face = tc.face_load(&s.lib, src.path, src.face_index) or_return
			wf.source = .File
		} else {
			// Regular always has a file and comes first in Font_Weight.
			wf.face = s.weights[.Regular].face
			wf.source = .Regular_Fallback
		}

		axis, has_axis := _wght_axis(&s.lib, wf.face) or_return
		if !has_axis do continue
		wf.variations[0] = {WGHT_TAG, WEIGHT_VALUE[weight]}
		wf.var_count = 1
		if !has_file && axis.max > WGHT_REGULAR do wf.source = .Variation
	}

	first_fallback := s.lib.face_count
	for src in fonts.fallbacks {
		_ = tc.face_load(&s.lib, src.path, src.face_index) or_return
	}
	last_fallback := s.lib.face_count

	for weight in Font_Weight {
		wf := s.weights[weight]
		if weight != .Regular && wf.face == s.weights[.Regular].face do continue
		for i in first_fallback ..< last_fallback {
			tc.fallback_append(&s.lib, wf.face, tc.Face(i + 1)) or_return
		}
		if !fonts.system_fallback do continue
		if err := tc.fallback_system(&s.lib, wf.face); err != .None && err != .Unsupported do return err
	}
	return .None
}

@(private = "file")
_wght_axis :: proc(lib: ^tc.Library, face: tc.Face) -> (axis: tc.Axis, found: bool, err: tc.Error) {
	axes: [MAX_FACE_AXES]tc.Axis
	n := tc.face_axes(lib, face, axes[:]) or_return
	for a in axes[:n] {
		if a.tag == WGHT_TAG do return a, true, .None
	}
	return {}, false, .None
}

@(private)
_finite_positive :: proc "contextless" (v: f32) -> bool {
	return v > 0 && !math.is_inf(v)
}

// _core_style is the text/core style a weight is shaped and rasterized with.
@(private)
_core_style :: proc(s: ^Text_Shaper, weight: Font_Weight, raster_px: f32) -> tc.Style {
	wf := &s.weights[weight]
	return {face = wf.face, size_px = raster_px, variations = wf.variations[:wf.var_count]}
}

// text_shape returns text's shaped line, from the cache when it is there.
@(require_results)
text_shape :: proc(s: ^Text_Shaper, text: string, style: Text_Style) -> (run: Text_Run, err: tc.Error) {
	if s == nil || !s.ready do return {}, .Invalid_Argument
	raster_px := style.size_px * style.density
	if !_finite_positive(style.size_px) || !_finite_positive(style.density) || !_finite_positive(raster_px) {
		return {}, .Invalid_Argument
	}

	key := Run_Key{
		text_hash    = hash.fnv64a(transmute([]u8)text),
		size_bits    = transmute(u32)style.size_px,
		density_bits = transmute(u32)style.density,
		weight       = style.weight,
	}
	return _shape_keyed(s, text, style, key)
}

// _shape_keyed is text_shape after validation; tests call it with equal hashes.
@(private)
_shape_keyed :: proc(s: ^Text_Shaper, text: string, style: Text_Style, key: Run_Key) -> (run: Text_Run, err: tc.Error) {
	c := &s.cache
	set := _cache_set(c, key)
	victim := &set[0]
	for &slot in set {
		if slot.last_used != 0 && slot.key == key && string(slot.text[:slot.text_len]) == text {
			c.clock += 1
			slot.last_used = c.clock
			s.stats.hits += 1
			return slot.run, .None
		}
		if slot.last_used < victim.last_used do victim = &slot
	}

	line := tc.shape_line(&s.lib, text, _core_style(s, style.weight, style.size_px * style.density)) or_return
	run = _run_from_line(line, style.density)

	if len(text) > RUN_MAX_TEXT_BYTES || len(run.glyphs) > RUN_MAX_GLYPHS || len(run.carets) > RUN_MAX_CARETS {
		s.stats.uncached += 1
		return run, .None
	}

	s.stats.misses += 1
	if victim.last_used != 0 do s.stats.evictions += 1
	c.clock += 1
	victim.key = key
	victim.last_used = c.clock
	victim.text_len = copy(victim.text[:], text)
	copy(victim.glyphs[:], run.glyphs)
	copy(victim.carets[:], run.carets)
	run.glyphs = victim.glyphs[:len(run.glyphs)]
	run.carets = victim.carets[:len(run.carets)]
	victim.run = run
	return run, .None
}

@(private = "file")
_cache_set :: proc(c: ^Run_Cache, key: Run_Key) -> []Run_Slot {
	h := key.text_hash
	h ~= u64(key.size_bits) << 32 | u64(key.density_bits)
	h ~= u64(key.weight) << 24
	// FNV-1a's 64-bit prime spreads the size, density and weight bits into the
	// high half; the fold brings them down to the bits set_mask reads.
	h *= 0x100000001b3
	h ~= h >> 32
	first := int(h & c.set_mask) * RUN_CACHE_WAYS
	return c.slots[first:][:RUN_CACHE_WAYS]
}

// _run_from_line converts line's carets in place (they are text/core's internal
// buffer) and its metrics to logical pixels.
@(private = "file")
_run_from_line :: proc(line: tc.Line, density: f32) -> Text_Run {
	for &x in line.carets do x /= density
	return {
		glyphs                  = line.glyphs,
		carets                  = line.carets,
		width                   = line.width / density,
		ascent                  = line.ascent / density,
		descent                 = line.descent / density,
		line_height             = line.line_height / density,
		missing_graphemes       = line.missing_graphemes,
		over_capacity_graphemes = line.over_capacity_graphemes,
	}
}

// text_measure returns the line's width and line height in logical pixels.
@(require_results)
text_measure :: proc(s: ^Text_Shaper, text: string, style: Text_Style) -> (size: [2]f32, err: tc.Error) {
	run := text_shape(s, text, style) or_return
	return {run.width, run.line_height}, .None
}

// text_carets writes the x of every UAX #29 grapheme boundary (logical pixels)
// into out and returns how many there are. When out is too short it writes
// nothing and returns that number with Error.Capacity.
@(require_results)
text_carets :: proc(s: ^Text_Shaper, text: string, style: Text_Style, out: []f32) -> (count: int, err: tc.Error) {
	run := text_shape(s, text, style) or_return
	if len(out) < len(run.carets) do return len(run.carets), .Capacity
	copy(out, run.carets)
	return len(run.carets), .None
}

// The size of one cached run, for callers that budget Shaper_Config.
RUN_SLOT_BYTES :: size_of(Run_Slot)
#assert(RUN_SLOT_BYTES < 8 * mem.Kilobyte)
