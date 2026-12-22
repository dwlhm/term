package text_core

// Text shaping core: FreeType/HarfBuzz library & face management (TC1),
// LTR line shaping with HB_BUFFER_CLUSTER_LEVEL_MONOTONE_GRAPHEMES, UAX #29
// grapheme-boundary caret positioning (including GDEF ligature carets with
// kerning fix-up and even-advance fallback), and per-grapheme font fallback
// (TC3, fallback.odin): each grapheme is shaped with the first face of the
// style face's chain that covers it. Line metrics come from the font's tables
// by an explicit rule (TC6, metrics.odin), and a Style can set variation axes
// (TC6, variations.odin).
//
// Invariant: shape_line performs zero Odin heap allocations after warm-up and
// writes into caller-provided buffers (or Library's fixed internal buffers
// when glyphs_buf / carets_buf is nil), returning Error.Capacity rather than
// silently truncating.

import "base:runtime"
import "core:c"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "ffi"
import seg "../segment"

@(private = "file")
DEFAULT_MAX_FACES :: 64
@(private = "file")
DEFAULT_HB_BUFFER_CAP :: 1024
@(private = "file")
DEFAULT_GLYPH_CACHE_ENTRIES :: 256
@(private = "file")
DEFAULT_GLYPH_CACHE_BYTES_PER_ENTRY :: 64 * 1024
@(private = "file")
MAX_GDEF_LIGATURE_CARETS :: 32
@(private = "file")
MAX_PATH_BYTES :: 4096
@(private = "file")
DEFAULT_MAX_VARIATIONS :: 16
@(private = "file")
DEFAULT_MAX_VAR_INSTANCES :: 64
@(private = "file")
DEFAULT_MAX_FEATURES :: 32
@(private = "file")
DEFAULT_LINE_GLYPH_CAP :: 1024
@(private = "file")
DEFAULT_LINE_CARET_CAP :: 1025

Error :: enum u8 {
	None = 0,
	Invalid_Argument,
	Init_Failed,
	File_Not_Found,
	Invalid_Font,
	Capacity,
	Unsupported, // fallback_system on an OS without a fallback backend
}

// Face is an opaque handle to a loaded font face inside a Library.
// Zero is invalid; valid handles are 1-based indices into Library.faces.
Face :: distinct u32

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
	scale:  f32,
}

Config :: struct {
	max_faces:           int, // 0 uses default (64)
	hb_buffer_cap:       int, // 0 uses default (1024)
	glyph_cache_entries: int, // 0 uses default (256)
	glyph_cache_bytes:   int, // 0 uses default (glyph_cache_entries * 64 KiB)
	max_variations:      int, // 0 uses default (16): the longest Style.variations
	max_var_instances:   int, // 0 uses default (64): distinct (face, coordinates) kept; the least recently used is recycled
	max_features:        int, // 0 uses default (32): the longest Style.features
	line_glyph_cap:      int, // 0 uses default (1024): internal glyph buffer capacity when shape_line glyphs_buf is nil
	line_caret_cap:      int, // 0 uses default (1025): internal caret buffer capacity when shape_line carets_buf is nil
}

@(private)
Face_Entry :: struct {
	ft_face:      ffi.FT_Face,
	hb_font:      ffi.hb_font_t,
	path:         string, // owned copy (Library.allocator): finds a face the OS names again; empty for memory faces
	font_data:    []u8,   // owned copy (Library.allocator) for face_load_memory; freed after FT_Done_Face
	face_index:   int,
	last_size_px: f32,
	strike_scale: f32, // 1.0 for scalable faces; size_px / strike_px for fixed-strike bitmap faces
	units:        Unit_Metrics, // OS/2, hhea table values (metrics.odin)
	metrics:      Face_Metrics, // px at last_size_px and the applied coordinates
	applied:      Var_Id,       // variation instance set on ft_face and hb_font (VAR_ID_NONE: none yet)
	// Variation data (variations.odin), owned (Library.allocator); nil for a
	// face that is not variable.
	axes:            []Axis,
	base_coords:     []f32, // design coordinates at face_load: the axis defaults, or a named instance's (face_index bits 16-30)
	hb_vars:         []ffi.hb_variation_t, // scratch: one per axis
	ft_coords:       []ffi.FT_Fixed,       // scratch: one per axis
	instance_names:  []string,
	instance_coords: []f32, // len(instance_names) * len(axes)
	chain:        []Face, // fallback faces after this one, in order; nil until the first fallback_* call
	chain_len:    int,
	system:       bool,   // fallback_system was called: ask the OS when the chain misses
	os_font:      rawptr, // the OS's handle for this face (CTFontRef on macOS), owned; set by fallback_system
}

Library :: struct {
	ft_lib:      ffi.FT_Library,
	hb_buf:      ffi.hb_buffer_t,
	faces:       []Face_Entry,
	face_count:  int,
	glyph_cache: Glyph_Cache,
	miss_cache:  [FALLBACK_MISS_CACHE_SIZE]Fallback_Miss,
	// Variation instances (variations.odin): max_var_instances slots, each with
	// max_variations coordinates in var_coords.
	max_variations: int,
	var_instances:  []Var_Instance,
	var_coords:     []Var_Coord,
	var_scratch:    []Var_Coord,
	var_clock:      u64,
	// Fixed internal output buffers used by shape_line when glyphs_buf /
	// carets_buf is nil. Allocated once in library_init.
	line_glyphs: []Glyph,
	line_carets: []f32,
	// Pre-allocated scratch buffer for OpenType features passed to hb_shape.
	hb_features: []ffi.hb_feature_t,
	allocator:   runtime.Allocator,
}

// Feature enables, disables, or selects an OpenType layout feature (e.g.
// Tag{'l','i','g','a'}, Tag{'s','s','0','1'}) over a UTF-8 byte range of text.
// When end == 0 (the zero value), the feature applies through the end of text
// (HB_FEATURE_GLOBAL_END).
Feature :: struct {
	tag:   Tag,
	value: u32, // 0 = off, 1 = on (or alternate index)
	start: u32, // UTF-8 byte offset in text
	end:   u32, // UTF-8 byte offset in text; 0 = end of text
}

// Direction is the shaping direction of a single run/line.
Direction :: enum u8 {
	LTR = 0,
	RTL = 1,
}

// Style is the face, size, variation coordinates, OpenType features,
// letter spacing, and shaping direction a line is shaped and its glyphs drawn
// with. variations: empty = the default instance; otherwise every tag must be
// an axis of face, at most once, with a finite value (values out of the axis
// range are clamped). Fallback faces take only the variations of axes they
// have (variations.odin).
Style :: struct {
	face:           Face,
	size_px:        f32,
	variations:     []Variation,
	features:       []Feature,
	letter_spacing: f32,       // extra horizontal advance (px) added per grapheme cluster
	direction:      Direction, // default .LTR; .RTL shapes with HB_DIRECTION_RTL
}

Glyph :: struct {
	face:      Face,
	glyph_id:  u32,
	cluster:   u32, // UTF-8 byte offset in input text
	x:         f32, // pen x + x_offset (px)
	// y and y_offset grow UPWARD (font space, as HarfBuzz positions them): a
	// mark stacked above gets a larger y, a mark stacked below a smaller one.
	// To draw in a y-down screen space, use baseline - y.
	y:         f32, // pen y + y_offset (px)
	x_advance: f32, // horizontal advance (px)
	y_advance: f32, // vertical advance (px)
	x_offset:  f32, // horizontal placement offset (px)
	y_offset:  f32, // vertical placement offset (px)
}

Line :: struct {
	glyphs:      []Glyph,
	carets:      []f32, // one x per UAX #29 grapheme boundary (len = graphemes + 1)
	width:       f32,
	ascent:      f32, // the largest ascent of the faces the line uses
	descent:     f32, // the lowest descent (most negative) of the faces the line uses
	line_height: f32, // the largest line height of the faces the line uses
	// The metric set the rule of metrics.odin picks for style.face. A fallback
	// face merged into ascent, descent and line_height uses its own pick
	// (face_metrics tells which).
	metrics_source: Metric_Source,
	// Graphemes no face in the chain covers: shaped with the style face (its
	// .notdef glyph), never dropped.
	missing_graphemes:       int,
	// Of missing_graphemes, those an OS fallback font covers but that could not
	// be loaded because the face table is full (Config.max_faces).
	over_capacity_graphemes: int,
}

// library_init initializes FreeType, a reusable HarfBuzz buffer, the
// fixed-capacity face table, and the fixed-capacity LRU glyph cache from cfg.
@(require_results)
library_init :: proc(lib: ^Library, cfg: Config = {}, allocator := context.allocator) -> Error {
	if lib == nil do return .Invalid_Argument
	if cfg.max_faces < 0 || cfg.hb_buffer_cap < 0 || cfg.glyph_cache_entries < 0 || cfg.glyph_cache_bytes < 0 ||
	   cfg.max_variations < 0 || cfg.max_var_instances < 0 || cfg.max_features < 0 || cfg.line_glyph_cap < 0 || cfg.line_caret_cap < 0 {
		return .Invalid_Argument
	}

	max_faces := cfg.max_faces if cfg.max_faces > 0 else DEFAULT_MAX_FACES
	hb_cap := cfg.hb_buffer_cap if cfg.hb_buffer_cap > 0 else DEFAULT_HB_BUFFER_CAP
	cache_entries := cfg.glyph_cache_entries if cfg.glyph_cache_entries > 0 else DEFAULT_GLYPH_CACHE_ENTRIES
	cache_bytes := cfg.glyph_cache_bytes if cfg.glyph_cache_bytes > 0 else cache_entries * DEFAULT_GLYPH_CACHE_BYTES_PER_ENTRY
	max_variations := cfg.max_variations if cfg.max_variations > 0 else DEFAULT_MAX_VARIATIONS
	max_var_instances := cfg.max_var_instances if cfg.max_var_instances > 0 else DEFAULT_MAX_VAR_INSTANCES
	max_features := cfg.max_features if cfg.max_features > 0 else DEFAULT_MAX_FEATURES
	line_glyph_cap := cfg.line_glyph_cap if cfg.line_glyph_cap > 0 else DEFAULT_LINE_GLYPH_CAP
	line_caret_cap := cfg.line_caret_cap if cfg.line_caret_cap > 0 else DEFAULT_LINE_CARET_CAP

	lib^ = Library{allocator = allocator, max_variations = max_variations}

	if ffi.FT_Init_FreeType(&lib.ft_lib) != 0 || lib.ft_lib == nil {
		lib.ft_lib = nil
		return .Init_Failed
	}

	lib.hb_buf = ffi.hb_buffer_create()
	if lib.hb_buf == nil {
		ffi.FT_Done_FreeType(lib.ft_lib)
		lib.ft_lib = nil
		return .Init_Failed
	}
	ffi.hb_buffer_pre_allocate(lib.hb_buf, c.uint(hb_cap))

	faces, alloc_err := make([]Face_Entry, max_faces, allocator)
	if alloc_err != nil {
		ffi.hb_buffer_destroy(lib.hb_buf)
		ffi.FT_Done_FreeType(lib.ft_lib)
		lib^ = {}
		return .Init_Failed
	}
	lib.faces = faces

	if cache_err := _glyph_cache_init(&lib.glyph_cache, cache_entries, cache_bytes, allocator); cache_err != .None {
		delete(lib.faces, allocator)
		ffi.hb_buffer_destroy(lib.hb_buf)
		ffi.FT_Done_FreeType(lib.ft_lib)
		lib^ = {}
		return cache_err
	}

	e1, e2, e3, e4, e5, e6: runtime.Allocator_Error
	lib.var_instances, e1 = make([]Var_Instance, max_var_instances, allocator)
	lib.var_coords, e2 = make([]Var_Coord, max_var_instances * max_variations, allocator)
	lib.var_scratch, e3 = make([]Var_Coord, max_variations, allocator)
	lib.line_glyphs, e4 = make([]Glyph, line_glyph_cap, allocator)
	lib.line_carets, e5 = make([]f32, line_caret_cap, allocator)
	lib.hb_features, e6 = make([]ffi.hb_feature_t, max_features, allocator)
	if e1 != nil || e2 != nil || e3 != nil || e4 != nil || e5 != nil || e6 != nil {
		library_destroy(lib)
		lib^ = {}
		return .Init_Failed
	}
	return .None
}

// library_destroy releases the glyph cache, all loaded faces, the reusable
// HarfBuzz buffer, and the FreeType library handle.
library_destroy :: proc(lib: ^Library) {
	if lib == nil do return

	_glyph_cache_destroy(&lib.glyph_cache)
	delete(lib.var_instances, lib.allocator)
	delete(lib.var_coords, lib.allocator)
	delete(lib.var_scratch, lib.allocator)
	delete(lib.line_glyphs, lib.allocator)
	delete(lib.line_carets, lib.allocator)
	delete(lib.hb_features, lib.allocator)
	lib.var_instances, lib.var_coords, lib.var_scratch = nil, nil, nil
	lib.line_glyphs, lib.line_carets, lib.hb_features = nil, nil, nil
	if lib.hb_buf != nil {
		ffi.hb_buffer_destroy(lib.hb_buf)
		lib.hb_buf = nil
	}
	for i in 0 ..< lib.face_count {
		entry := &lib.faces[i]
		_os_fallback_release(entry)
		_free_variations(lib, entry)
		if entry.chain != nil {
			delete(entry.chain, lib.allocator)
			entry.chain = nil
		}
		if len(entry.path) > 0 {
			delete(entry.path, lib.allocator)
			entry.path = ""
		}
		if entry.hb_font != nil {
			ffi.hb_font_destroy(entry.hb_font)
			entry.hb_font = nil
		}
		if entry.ft_face != nil {
			ffi.FT_Done_Face(entry.ft_face)
			entry.ft_face = nil
		}
		// Must be freed AFTER FT_Done_Face (freetype VER-2-14-3 freetype.h:2611).
		if entry.font_data != nil {
			delete(entry.font_data, lib.allocator)
			entry.font_data = nil
		}
	}
	lib.face_count = 0
	if lib.faces != nil {
		delete(lib.faces, lib.allocator)
		lib.faces = nil
	}
	if lib.ft_lib != nil {
		ffi.FT_Done_FreeType(lib.ft_lib)
		lib.ft_lib = nil
	}
}

// library_glyph_cache_stats returns a snapshot of lib's glyph cache counters
// and occupancy.
library_glyph_cache_stats :: proc(lib: ^Library) -> Glyph_Cache_Stats {
	if lib == nil do return {}
	c := &lib.glyph_cache
	return Glyph_Cache_Stats{
		hits           = c.hits,
		misses         = c.misses,
		evictions      = c.evictions,
		count          = c.count,
		capacity       = len(c.entries),
		bytes_used     = c.live_bytes,
		bytes_capacity = len(c.pixel_buf),
	}
}

// face_load loads a font face from disk into lib's fixed-capacity face table.
// Scalable SFNT and sbix faces use OpenType OS/2 and hhea metrics; bitmap-only
// SFNT faces (CBDT/CBLC, EBDT/EBLC) use strike metrics; non-SFNT faces
// (Type 1, BDF, PCF, FNT) use FreeType's native format metrics (metrics.odin).
@(require_results)
face_load :: proc(lib: ^Library, path: string, face_index: int = 0) -> (Face, Error) {
	if lib == nil || lib.ft_lib == nil || len(path) == 0 || face_index < 0 {
		return 0, .Invalid_Argument
	}
	if len(path) >= MAX_PATH_BYTES {
		return 0, .Invalid_Argument
	}
	if lib.face_count >= len(lib.faces) {
		return 0, .Capacity
	}
	if !os.exists(path) {
		return 0, .File_Not_Found
	}

	path_buf: [MAX_PATH_BYTES]u8
	copy(path_buf[:len(path)], path)
	path_buf[len(path)] = 0

	ft_face: ffi.FT_Face
	if ffi.FT_New_Face(lib.ft_lib, cstring(raw_data(path_buf[:])), ffi.FT_Long(face_index), &ft_face) != 0 || ft_face == nil {
		return 0, .Invalid_Font
	}

	path_copy, alloc_err := strings.clone(path, lib.allocator)
	if alloc_err != nil {
		ffi.FT_Done_Face(ft_face)
		return 0, .Init_Failed
	}
	return _register_face(lib, ft_face, path_copy, nil, face_index)
}

// face_load_memory loads a font face from an in-memory byte slice into lib's
// fixed-capacity face table. The bytes are cloned with lib's allocator so the
// caller may free or reuse data immediately after face_load_memory returns
// (freetype VER-2-14-3 include/freetype/freetype.h:2610-2618).
@(require_results)
face_load_memory :: proc(lib: ^Library, data: []u8, face_index: int = 0) -> (Face, Error) {
	if lib == nil || lib.ft_lib == nil || len(data) == 0 || face_index < 0 {
		return 0, .Invalid_Argument
	}
	if lib.face_count >= len(lib.faces) {
		return 0, .Capacity
	}

	data_copy, alloc_err := make([]u8, len(data), lib.allocator)
	if alloc_err != nil {
		return 0, .Init_Failed
	}
	copy(data_copy, data)

	ft_face: ffi.FT_Face
	if ffi.FT_New_Memory_Face(lib.ft_lib, raw_data(data_copy), ffi.FT_Long(len(data_copy)), ffi.FT_Long(face_index), &ft_face) != 0 || ft_face == nil {
		delete(data_copy, lib.allocator)
		return 0, .Invalid_Font
	}

	return _register_face(lib, ft_face, "", data_copy, face_index)
}

// face_glyph_index returns the glyph index for codepoint r in face, or 0 if
// lib/face is invalid or the face's cmap does not map r
// (freetype VER-2-14-3 include/freetype/freetype.h:4166-4199).
@(require_results)
face_glyph_index :: proc(lib: ^Library, face: Face, r: rune) -> u32 {
	if lib == nil || lib.ft_lib == nil || !_face_valid(lib, face) || r < 0 {
		return 0
	}
	entry := &lib.faces[int(face) - 1]
	return u32(ffi.FT_Get_Char_Index(entry.ft_face, ffi.FT_ULong(r)))
}

// face_is_color reports whether face carries color glyph tables (sbix, CBDT,
// COLR, SVG: FT_FACE_FLAG_COLOR in freetype VER-2-14-3 freetype.h:1299).
// Returns false if lib or face is invalid.
@(require_results)
face_is_color :: proc(lib: ^Library, face: Face) -> bool {
	if lib == nil || lib.ft_lib == nil || !_face_valid(lib, face) {
		return false
	}
	entry := &lib.faces[int(face) - 1]
	return (entry.ft_face.face_flags & ffi.FT_FACE_FLAG_COLOR) != 0
}

// _register_face takes ownership of ft_face, path_copy, and data_copy (freeing
// them on error) and appends the initialized Face_Entry to lib.faces.
@(private = "file")
_register_face :: proc(lib: ^Library, ft_face: ffi.FT_Face, path_copy: string, data_copy: []u8, face_index: int) -> (Face, Error) {
	hb_font := ffi.hb_ft_font_create_referenced(ft_face)
	if hb_font == nil {
		ffi.FT_Done_Face(ft_face)
		if len(path_copy) > 0 do delete(path_copy, lib.allocator)
		if data_copy != nil do delete(data_copy, lib.allocator)
		return 0, .Invalid_Font
	}

	units, units_err := _read_unit_metrics(ft_face, hb_font)
	if units_err != .None {
		ffi.hb_font_destroy(hb_font)
		ffi.FT_Done_Face(ft_face)
		if len(path_copy) > 0 do delete(path_copy, lib.allocator)
		if data_copy != nil do delete(data_copy, lib.allocator)
		return 0, units_err
	}

	entry := Face_Entry{
		ft_face    = ft_face,
		hb_font    = hb_font,
		path       = path_copy,
		font_data  = data_copy,
		face_index = face_index,
		units      = units,
		applied    = VAR_ID_NONE,
	}
	if var_err := _load_variations(lib, &entry); var_err != .None {
		_free_variations(lib, &entry)
		ffi.hb_font_destroy(hb_font)
		ffi.FT_Done_Face(ft_face)
		if len(path_copy) > 0 do delete(path_copy, lib.allocator)
		if data_copy != nil do delete(data_copy, lib.allocator)
		return 0, var_err
	}
	lib.faces[lib.face_count] = entry
	lib.face_count += 1
	return Face(lib.face_count), .None
}

// _ensure_face_state sets entry's FreeType face and HarfBuzz font to size_px
// and variation instance id, and computes entry.metrics, when either changed.
@(private = "file")
_ensure_face_state :: proc(lib: ^Library, entry: ^Face_Entry, size_px: f32, id: Var_Id) -> Error {
	if entry.last_size_px == size_px && entry.applied == id {
		return .None
	}
	if entry.applied != id {
		entry.applied = VAR_ID_NONE
		entry.last_size_px = 0
		if len(entry.axes) > 0 {
			if err := _apply_coords(lib, entry, id); err != .None do return err
		}
	}
	if err := _set_face_size(entry, size_px); err != .None do return err
	if len(entry.axes) > 0 {
		if err := _apply_hb_coords(entry); err != .None do return err
	}
	entry.metrics = _scale_metrics(entry, size_px)
	entry.applied = id
	entry.last_size_px = size_px
	return .None
}

@(private = "file")
_set_face_size :: proc(entry: ^Face_Entry, size_px: f32) -> Error {
	ft_face := entry.ft_face
	is_bitmap_only :=
		(ft_face.face_flags & ffi.FT_FACE_FLAG_SCALABLE) == 0 &&
		(ft_face.face_flags & ffi.FT_FACE_FLAG_FIXED_SIZES) != 0 &&
		ft_face.num_fixed_sizes > 0 &&
		ft_face.available_sizes != nil

	if is_bitmap_only {
		// Non-scalable bitmap-only face (e.g. CBDT/sbix color emoji): select the
		// nearest fixed strike via FT_Select_Size instead of FT_Set_Char_Size
		// (freetype VER-2-14-3 include/freetype/freetype.h:470-516, 1297-1305,
		// 2892-2927, 3075). Do not resample bitmaps on the CPU; return
		// strike_scale = size_px / strike_px so the renderer scales when drawing
		// and shape_line scales advances/metrics to match style.size_px.
		best_idx := 0
		best_strike_px: f32 = 0
		best_diff := math.inf_f32(1)
		for i in 0 ..< int(ft_face.num_fixed_sizes) {
			bs := ft_face.available_sizes[i]
			strike_px := f32(bs.y_ppem) / 64.0 if bs.y_ppem > 0 else f32(bs.height)
			if !(strike_px > 0) do continue
			diff := math.abs(strike_px - size_px)
			if diff < best_diff || (diff == best_diff && strike_px > best_strike_px) {
				best_diff = diff
				best_strike_px = strike_px
				best_idx = i
			}
		}
		if !(best_strike_px > 0) {
			return .Invalid_Font
		}
		if ffi.FT_Select_Size(ft_face, ffi.FT_Int(best_idx)) != 0 {
			return .Invalid_Font
		}
		entry.strike_scale = size_px / best_strike_px
		ffi.hb_ft_font_changed(entry.hb_font)
		return .None
	}

	// At 72 DPI, 1 pt == 1 px in 26.6 fixed point, preserving fractional sizes.
	size_26_6 := ffi.FT_F26Dot6(math.round(size_px * 64.0))
	if size_26_6 <= 0 {
		size_26_6 = 64
	}
	ft_err := ffi.FT_Set_Char_Size(ft_face, 0, size_26_6, 72, 72)
	if ft_err != 0 {
		px_uint := ffi.FT_UInt(max(1, int(math.round(size_px))))
		ft_err = ffi.FT_Set_Pixel_Sizes(ft_face, 0, px_uint)
		if ft_err != 0 {
			return .Invalid_Font
		}
	}
	entry.strike_scale = 1.0
	ffi.hb_ft_font_changed(entry.hb_font)
	return .None
}

// face_metrics returns style.face's three line-metric sets (sTypo*, hhea,
// usWin*) in px at style.size_px, with the MVAR deltas of style.variations,
// and the set the rule of metrics.odin picks.
@(require_results)
face_metrics :: proc(lib: ^Library, style: Style) -> (Face_Metrics, Error) {
	if lib == nil || lib.ft_lib == nil || !_face_valid(lib, style.face) do return {}, .Invalid_Argument
	if !(style.size_px > 0) || math.is_inf(style.size_px) do return {}, .Invalid_Argument
	if err := _check_variations(lib, style); err != .None do return {}, err
	entry := &lib.faces[int(style.face) - 1]
	id := _var_instance(lib, style.face, style.variations)
	if err := _ensure_face_state(lib, entry, style.size_px, id); err != .None do return {}, err
	return entry.metrics, .None
}

// shape_line shapes an LTR line into glyphs_buf and carets_buf.
//
// When glyphs_buf or carets_buf is nil (default), shape_line writes into lib's
// fixed internal buffer (sized by Config.line_glyph_cap / Config.line_caret_cap).
// Slices backed by lib's internal buffers remain valid until the next shape_line
// call on lib or library_destroy(lib). A non-nil empty slice (e.g. buf[:0]) is
// treated as a caller-provided zero-capacity buffer and returns Error.Capacity.
//
// Itemization (TC3): text is split into UAX #29 graphemes (packages/text/segment);
// each grapheme takes the first face of style.face's fallback chain that has a
// glyph for each of its code points (fallback.odin: _resolve_grapheme), and
// consecutive graphemes on the same face are shaped as one HarfBuzz run with
// the whole text as context. A grapheme no face covers is shaped with
// style.face and counted in Line.missing_graphemes.
//
// Cluster level is HB_BUFFER_CLUSTER_LEVEL_MONOTONE_GRAPHEMES
// (harfbuzz 14.5.1 src/hb-buffer.h:419-433).
//
// Carets contains one x coordinate per UAX #29 grapheme boundary from
// packages/text/segment (len = graphemes + 1). Inside a ligature covering
// multiple graphemes, GDEF ligature carets are queried via
// hb_ot_layout_get_ligature_carets and fixed up for kerning
// (harfbuzz 14.5.1 src/hb-ot-layout.h:176-181, src/hb-ot-layout.cc:385-393);
// when the font has no matching GDEF carets, the cluster advance is split evenly.
@(require_results)
shape_line :: proc(
	lib: ^Library,
	text: string,
	style: Style,
	glyphs_buf: []Glyph = nil,
	carets_buf: []f32 = nil,
) -> (line: Line, err: Error) {
	if lib == nil || lib.ft_lib == nil || lib.hb_buf == nil {
		return {}, .Invalid_Argument
	}
	face_idx := int(style.face) - 1
	if style.face == 0 || face_idx < 0 || face_idx >= lib.face_count {
		return {}, .Invalid_Argument
	}
	if !(style.size_px > 0) || math.is_inf(style.size_px) {
		return {}, .Invalid_Argument
	}
	if math.is_nan(style.letter_spacing) || math.is_inf(style.letter_spacing) {
		return {}, .Invalid_Argument
	}
	if var_err := _check_variations(lib, style); var_err != .None {
		return {}, var_err
	}
	if len(style.features) > len(lib.hb_features) {
		return {}, .Capacity
	}
	for f, i in style.features {
		end := max(c.uint) if f.end == 0 else c.uint(f.end)
		if c.uint(f.start) > end {
			return {}, .Invalid_Argument
		}
		lib.hb_features[i] = ffi.hb_feature_t{
			tag   = ffi.hb_tag_t(f.tag[0]) << 24 | ffi.hb_tag_t(f.tag[1]) << 16 | ffi.hb_tag_t(f.tag[2]) << 8 | ffi.hb_tag_t(f.tag[3]),
			value = f.value,
			start = c.uint(f.start),
			end   = end,
		}
	}

	gbuf := lib.line_glyphs if raw_data(glyphs_buf) == nil else glyphs_buf
	cbuf := lib.line_carets if raw_data(carets_buf) == nil else carets_buf

	entry := &lib.faces[face_idx]
	if state_err := _ensure_face_state(lib, entry, style.size_px, _var_instance(lib, style.face, style.variations)); state_err != .None {
		return {}, state_err
	}

	if len(text) == 0 {
		if len(cbuf) < 1 {
			return {}, .Capacity
		}
		cbuf[0] = 0
		return Line{
			glyphs         = gbuf[:0],
			carets         = cbuf[:1],
			width          = 0,
			ascent         = entry.metrics.ascent,
			descent        = entry.metrics.descent,
			line_height    = entry.metrics.line_height,
			metrics_source = entry.metrics.source,
		}, .None
	}

	// Count UAX #29 grapheme clusters upfront so carets_buf capacity is checked
	// before writing anything.
	grapheme_count := 0
	gpos := 0
	for gpos < len(text) {
		gpos = seg.grapheme_next(text, gpos)
		grapheme_count += 1
	}
	caret_count := grapheme_count + 1
	if len(cbuf) < caret_count {
		return {}, .Capacity
	}

	line = Line{
		ascent         = entry.metrics.ascent,
		descent        = entry.metrics.descent,
		line_height    = entry.metrics.line_height,
		metrics_source = entry.metrics.source,
	}
	glyph_count := 0
	pen_x: f32 = 0
	pen_y: f32 = 0

	run_face := Face(0)
	run_start := 0
	g_start := 0
	if style.direction == .RTL {
		// In RTL, visual left-to-right order is the reverse of logical grapheme
		// run order: shape from the last grapheme run back to the first so
		// glyphs are emitted left-to-right with increasing x.
		g_end := len(text)
		for g_end > 0 {
			g_prev := seg.grapheme_prev(text, g_end)
			face, status := _resolve_grapheme(lib, style.face, text[g_prev:g_end])
			switch status {
			case .Found:
			case .Missing:
				line.missing_graphemes += 1
			case .Over_Capacity:
				line.missing_graphemes += 1
				line.over_capacity_graphemes += 1
			}
			if face != run_face {
				if run_face != 0 {
					glyph_count = _shape_run(lib, text, g_end, run_start, run_face, style,
						gbuf, glyph_count, &pen_x, &pen_y, &line) or_return
				}
				run_face = face
				run_start = g_end
			}
			g_end = g_prev
		}
		glyph_count = _shape_run(lib, text, 0, run_start, run_face, style,
			gbuf, glyph_count, &pen_x, &pen_y, &line) or_return

		_compute_carets_rtl(text, gbuf[:glyph_count], pen_x, cbuf[:caret_count])
	} else {
		for g_start < len(text) {
			g_end := seg.grapheme_next(text, g_start)
			face, status := _resolve_grapheme(lib, style.face, text[g_start:g_end])
			switch status {
			case .Found:
			case .Missing:
				line.missing_graphemes += 1
			case .Over_Capacity:
				line.missing_graphemes += 1
				line.over_capacity_graphemes += 1
			}
			if face != run_face {
				if run_face != 0 {
					glyph_count = _shape_run(lib, text, run_start, g_start, run_face, style,
						gbuf, glyph_count, &pen_x, &pen_y, &line) or_return
				}
				run_face = face
				run_start = g_start
			}
			g_start = g_end
		}
		glyph_count = _shape_run(lib, text, run_start, len(text), run_face, style,
			gbuf, glyph_count, &pen_x, &pen_y, &line) or_return

		_compute_carets(lib, text, gbuf[:glyph_count], pen_x, cbuf[:caret_count])
	}

	line.glyphs = gbuf[:glyph_count]
	line.carets = cbuf[:caret_count]
	line.width = pen_x
	return line, .None
}

// _shape_run shapes text[run_start:run_end] with face (HarfBuzz sees the whole
// text as context, so clusters stay byte offsets into text), appends the glyphs
// at glyphs_buf[glyph_count:], advances the pen, and merges the face's metrics
// into line. face takes the style's variations of the axes it has. Returns the
// new glyph count, or .Capacity when glyphs_buf is full.
@(private = "file")
_shape_run :: proc(
	lib: ^Library,
	text: string,
	run_start, run_end: int,
	face: Face,
	style: Style,
	glyphs_buf: []Glyph,
	glyph_count: int,
	pen_x, pen_y: ^f32,
	line: ^Line,
) -> (int, Error) {
	entry := &lib.faces[int(face) - 1]
	if state_err := _ensure_face_state(lib, entry, style.size_px, _var_instance(lib, face, style.variations)); state_err != .None {
		return glyph_count, state_err
	}
	line.ascent = max(line.ascent, entry.metrics.ascent)
	line.descent = min(line.descent, entry.metrics.descent)
	line.line_height = max(line.line_height, entry.metrics.line_height)

	// Setting direction before guess_segment_properties keeps the requested
	// direction while still guessing script and language
	// (harfbuzz 14.5.1 src/hb-buffer.cc:705-734).
	ffi.hb_buffer_reset(lib.hb_buf)
	ffi.hb_buffer_set_cluster_level(lib.hb_buf, .MONOTONE_GRAPHEMES)
	ffi.hb_buffer_add_utf8(lib.hb_buf, raw_data(text), c.int(len(text)), c.uint(run_start), c.int(run_end - run_start))
	hb_dir := ffi.hb_direction_t.RTL if style.direction == .RTL else ffi.hb_direction_t.LTR
	ffi.hb_buffer_set_direction(lib.hb_buf, hb_dir)
	ffi.hb_buffer_guess_segment_properties(lib.hb_buf)
	feat_ptr := raw_data(lib.hb_features) if len(style.features) > 0 else nil
	ffi.hb_shape(entry.hb_font, lib.hb_buf, feat_ptr, c.uint(len(style.features)))

	hb_count: c.uint
	infos := ffi.hb_buffer_get_glyph_infos(lib.hb_buf, &hb_count)
	positions := ffi.hb_buffer_get_glyph_positions(lib.hb_buf, &hb_count)
	n := int(hb_count)
	if len(glyphs_buf) - glyph_count < n {
		return glyph_count, .Capacity
	}

	// HarfBuzz derives font scale from ft_face->size->metrics via hb_ft_font_changed
	// (harfbuzz 14.5.1 src/hb-ft.cc:1394-1406). For fixed-strike bitmap faces, that
	// reflects the selected strike ppem; multiplying by strike_scale (= size_px / strike_px)
	// brings advances and offsets into style.size_px coordinates (1.0 for scalable faces).
	pos_scale := entry.strike_scale
	spacing := style.letter_spacing
	for i in 0 ..< n {
		x_adv := (f32(positions[i].x_advance) / 64.0) * pos_scale
		if spacing != 0 && (i == n - 1 || infos[i + 1].cluster != infos[i].cluster) {
			x_adv += spacing
		}
		y_adv := (f32(positions[i].y_advance) / 64.0) * pos_scale
		x_off := (f32(positions[i].x_offset) / 64.0) * pos_scale
		y_off := (f32(positions[i].y_offset) / 64.0) * pos_scale
		glyphs_buf[glyph_count + i] = Glyph{
			face      = face,
			glyph_id  = infos[i].codepoint,
			cluster   = infos[i].cluster,
			x         = pen_x^ + x_off,
			y         = pen_y^ + y_off,
			x_advance = x_adv,
			y_advance = y_adv,
			x_offset  = x_off,
			y_offset  = y_off,
		}
		pen_x^ += x_adv
		pen_y^ += y_adv
	}
	return glyph_count + n, .None
}

// _compute_carets maps each UAX #29 grapheme boundary in text to an x position
// in carets (len = graphemes + 1), guaranteeing non-decreasing positions from
// carets[0] == 0 to carets[len-1] == max(0, total_width).
@(private = "file")
_compute_carets :: proc(
	lib: ^Library,
	text: string,
	glyphs: []Glyph,
	total_width: f32,
	carets: []f32,
) {
	carets[0] = 0
	caret_idx := 1
	prev_x: f32 = 0

	if len(glyphs) == 0 {
		for caret_idx < len(carets) {
			carets[caret_idx] = 0
			caret_idx += 1
		}
		return
	}

	// next_b tracks the byte offset of the grapheme boundary at caret_idx.
	next_b := seg.grapheme_next(text, 0)

	g_idx := 0
	run_x_start: f32 = 0
	for g_idx < len(glyphs) && caret_idx < len(carets) {
		cluster_byte := int(glyphs[g_idx].cluster)
		g_start := g_idx
		run_adv: f32 = 0
		for g_idx < len(glyphs) && int(glyphs[g_idx].cluster) == cluster_byte {
			run_adv += glyphs[g_idx].x_advance
			g_idx += 1
		}
		run_x_end := run_x_start + run_adv
		run_byte_end := int(glyphs[g_idx].cluster) if g_idx < len(glyphs) else len(text)

		// Any grapheme boundaries at or before cluster_byte sit at run_x_start.
		for caret_idx < len(carets) && next_b <= cluster_byte {
			cx := max(prev_x, run_x_start)
			carets[caret_idx] = cx
			prev_x = cx
			caret_idx += 1
			if caret_idx < len(carets) {
				next_b = seg.grapheme_next(text, next_b)
			}
		}

		// Count grapheme boundaries strictly inside (cluster_byte, run_byte_end).
		interior_count := 0
		probe_b := next_b
		for probe_b < run_byte_end && caret_idx + interior_count < len(carets) {
			interior_count += 1
			probe_b = seg.grapheme_next(text, probe_b)
		}

		if interior_count > 0 {
			n_parts := interior_count + 1
			clamped_end := max(prev_x, run_x_end)

			used_gdef := false
			if g_idx - g_start == 1 && interior_count <= MAX_GDEF_LIGATURE_CARETS {
				// A cluster never spans two faces: runs split at grapheme boundaries.
				lig_entry := &lib.faces[int(glyphs[g_start].face) - 1]
				pos_scale := lig_entry.strike_scale
				lig_carets: [MAX_GDEF_LIGATURE_CARETS]i32
				req_count := c.uint(MAX_GDEF_LIGATURE_CARETS)
				total_gdef := ffi.hb_ot_layout_get_ligature_carets(
					lig_entry.hb_font,
					.LTR,
					glyphs[g_start].glyph_id,
					0,
					&req_count,
					raw_data(lig_carets[:]),
				)
				if int(total_gdef) == interior_count && int(req_count) == interior_count {
					// Kerning fix-up (harfbuzz 14.5.1 src/hb-ot-layout.cc:390-391):
					// GDEF ligature caret positions are unshaped offsets from the
					// ligature glyph's origin. Left-side kerning via previous glyph's
					// advance is already in run_x_start; GPOS xPlacement on the
					// ligature itself shifts the glyph origin by x_offset. Right-side
					// kerning only alters x_advance after the last component, so we
					// clamp to [prev_x, clamped_end] to preserve monotonicity.
					x_off := glyphs[g_start].x_offset
					for j in 0 ..< interior_count {
						raw_cx := run_x_start + x_off + (f32(lig_carets[j]) / 64.0) * pos_scale
						cx := clamp(raw_cx, prev_x, clamped_end)
						carets[caret_idx] = cx
						prev_x = cx
						caret_idx += 1
						if caret_idx < len(carets) {
							next_b = seg.grapheme_next(text, next_b)
						}
					}
					used_gdef = true
				}
			}

			if !used_gdef {
				span := clamped_end - max(prev_x, run_x_start)
				base_x := max(prev_x, run_x_start)
				for j in 0 ..< interior_count {
					cx := max(prev_x, base_x + span * f32(j + 1) / f32(n_parts))
					carets[caret_idx] = cx
					prev_x = cx
					caret_idx += 1
					if caret_idx < len(carets) {
						next_b = seg.grapheme_next(text, next_b)
					}
				}
			}
		}

		// Boundary landing right at run_byte_end sits at run_x_end.
		if caret_idx < len(carets) && next_b == run_byte_end {
			cx := max(prev_x, run_x_end)
			carets[caret_idx] = cx
			prev_x = cx
			caret_idx += 1
			if caret_idx < len(carets) {
				next_b = seg.grapheme_next(text, next_b)
			}
		}

		run_x_start = run_x_end
	}

	// Fill any trailing grapheme boundaries (e.g. trailing dropped ignorables).
	final_x := max(prev_x, total_width)
	for caret_idx < len(carets) {
		carets[caret_idx] = final_x
		caret_idx += 1
	}
}

// _compute_carets_rtl maps each UAX #29 grapheme boundary of an RTL line to its
// visual x coordinate: carets[0] is the logical start (right edge = total_width),
// decreasing to carets[len-1] == 0 (logical end = left edge).
@(private = "file")
_compute_carets_rtl :: proc(
	text: string,
	glyphs: []Glyph,
	total_width: f32,
	carets: []f32,
) {
	if len(carets) == 0 do return
	carets[0] = max(0, total_width)
	if len(glyphs) == 0 {
		for i in 1 ..< len(carets) {
			carets[i] = 0
		}
		return
	}

	// Glyphs are in visual left-to-right order, so their clusters are
	// non-increasing (from len(text) down to 0). Walk right-to-left (from the
	// last glyph back to glyph 0) to visit clusters in logical ascending order.
	caret_idx := 1
	next_b := seg.grapheme_next(text, 0)
	cur_x := max(0, total_width)

	g_idx := len(glyphs) - 1
	for g_idx >= 0 && caret_idx < len(carets) {
		cluster_byte := int(glyphs[g_idx].cluster)
		run_adv: f32 = 0
		for g_idx >= 0 && int(glyphs[g_idx].cluster) == cluster_byte {
			run_adv += glyphs[g_idx].x_advance
			g_idx -= 1
		}
		run_x_left := max(0, cur_x - run_adv)
		run_byte_end := int(glyphs[g_idx].cluster) if g_idx >= 0 else len(text)

		for caret_idx < len(carets) && next_b <= cluster_byte {
			carets[caret_idx] = cur_x
			caret_idx += 1
			if caret_idx < len(carets) {
				next_b = seg.grapheme_next(text, next_b)
			}
		}

		// Interior grapheme boundaries inside a multi-grapheme cluster split evenly right-to-left.
		interior := 0
		scan := next_b
		for scan < run_byte_end {
			interior += 1
			scan = seg.grapheme_next(text, scan)
		}
		if interior > 0 {
			n_parts := interior + 1
			span := cur_x - run_x_left
			for j in 0 ..< interior {
				carets[caret_idx] = max(0, cur_x - span * f32(j + 1) / f32(n_parts))
				caret_idx += 1
				if caret_idx < len(carets) {
					next_b = seg.grapheme_next(text, next_b)
				}
			}
		}

		if caret_idx < len(carets) && next_b == run_byte_end {
			carets[caret_idx] = run_x_left
			caret_idx += 1
			if caret_idx < len(carets) {
				next_b = seg.grapheme_next(text, next_b)
			}
		}
		cur_x = run_x_left
	}

	for caret_idx < len(carets) {
		carets[caret_idx] = 0
		caret_idx += 1
	}
}

// glyph_raster rasterizes glyph g (from g.face) at style.size_px and
// style.variations (checked against style.face; g.face takes those of the axes
// it has), returning a Bitmap backed by lib's fixed-capacity LRU glyph cache.
//
// Lifetime: Bitmap.pixels is valid until the next glyph_raster call on the
// same Library (which may evict entries or compact the pixel arena).
//
// Pixel formats & scaling (freetype VER-2-14-3):
//   - Outline faces render as Pixel_Format.Gray8 with scale = 1.0.
//   - Color glyphs loaded with FT_LOAD_COLOR return FT_PIXEL_MODE_BGRA "with
//     pre-multiplied color channels" in sRGB
//     (include/freetype/freetype.h:3419-3441, include/freetype/ftimage.h:171-178),
//     mapped to Pixel_Format.BGRA8_Premultiplied.
//   - Fixed-strike bitmap faces (CBDT/sbix) select the nearest strike via
//     FT_Select_Size (include/freetype/freetype.h:2892-2927) without CPU
//     resampling and return scale = style.size_px / strike_px.
//   - Empty glyphs (e.g. space) return an empty Bitmap (pixels = nil, width = 0,
//     height = 0) with Error.None (include/freetype/ftimage.h:270-273).
// subpixel_x shifts scalable outline rasterization horizontally by the
// fractional part of subpixel_x quantized into 4 quarter-pixel bins
// (0, 0.25, 0.5, 0.75 px via FT_Set_Transform, freetype VER-2-14-3
// include/freetype/freetype.h:3675-3685). Fixed-strike bitmap faces ignore
// subpixel_x (bin 0). Passing 0 (default) matches integer-aligned rendering.
@(require_results)
glyph_raster :: proc(lib: ^Library, g: Glyph, style: Style, subpixel_x: f32 = 0) -> (bmp: Bitmap, err: Error) {
	if lib == nil || lib.ft_lib == nil {
		return {}, .Invalid_Argument
	}
	face_idx := int(g.face) - 1
	if g.face == 0 || face_idx < 0 || face_idx >= lib.face_count {
		return {}, .Invalid_Argument
	}
	if !(style.size_px > 0) || math.is_inf(style.size_px) {
		return {}, .Invalid_Argument
	}
	if math.is_nan(subpixel_x) || math.is_inf(subpixel_x) {
		return {}, .Invalid_Argument
	}
	if len(style.variations) > 0 {
		if !_face_valid(lib, style.face) do return {}, .Invalid_Argument
		if var_err := _check_variations(lib, style); var_err != .None do return {}, var_err
	}

	entry := &lib.faces[face_idx]
	if i64(g.glyph_id) >= i64(entry.ft_face.num_glyphs) {
		return {}, .Invalid_Argument
	}

	subpx_bin := Var_Id(0)
	if subpixel_x != 0 && (entry.ft_face.face_flags & ffi.FT_FACE_FLAG_SCALABLE) != 0 {
		frac := subpixel_x - math.floor(subpixel_x)
		subpx_bin = Var_Id(int(math.floor(frac * 4.0)) & 3)
	}

	instance := Var_Id(0)
	if len(style.variations) > 0 {
		instance = _var_instance(lib, g.face, style.variations)
	}
	key := Glyph_Cache_Key{
		face      = g.face,
		glyph_id  = g.glyph_id,
		size_bits = transmute(u32)style.size_px,
		instance  = (instance << 2) | subpx_bin,
	}
	if cached, hit := _glyph_cache_get(&lib.glyph_cache, key); hit {
		return cached, .None
	}
	lib.glyph_cache.misses += 1

	if state_err := _ensure_face_state(lib, entry, style.size_px, instance); state_err != .None {
		return {}, state_err
	}

	if subpx_bin != 0 {
		delta := ffi.FT_Vector{x = ffi.FT_Pos(subpx_bin) * 16, y = 0}
		ffi.FT_Set_Transform(entry.ft_face, nil, &delta)
	}
	load_flags := i32(ffi.FT_LOAD_RENDER | ffi.FT_LOAD_TARGET_NORMAL | ffi.FT_LOAD_COLOR)
	load_err := ffi.FT_Load_Glyph(entry.ft_face, ffi.FT_UInt(g.glyph_id), load_flags)
	if subpx_bin != 0 {
		ffi.FT_Set_Transform(entry.ft_face, nil, nil)
	}
	if load_err != 0 {
		return {}, .Invalid_Font
	}

	slot := entry.ft_face.glyph
	if slot == nil {
		return {}, .Invalid_Font
	}
	ft_bmp := &slot.bitmap
	width := int(ft_bmp.width)
	height := int(ft_bmp.rows)
	left := int(slot.bitmap_left)
	top := int(slot.bitmap_top)
	scale := entry.strike_scale

	// Empty bitmap (e.g. space or zero-area glyph): valid per ftimage.h:270-273.
	if width <= 0 || height <= 0 || ft_bmp.buffer == nil {
		empty_fmt := Pixel_Format.BGRA8_Premultiplied if (entry.ft_face.face_flags & ffi.FT_FACE_FLAG_COLOR) != 0 else Pixel_Format.Gray8
		idx, off, _, res_err := _glyph_cache_reserve(&lib.glyph_cache, 0)
		if res_err != .None {
			return {}, res_err
		}
		return _glyph_cache_commit(&lib.glyph_cache, idx, key, off, 0, 0, 0, 0, left, top, empty_fmt, scale), .None
	}

	mode := ffi.FT_Pixel_Mode(ft_bmp.pixel_mode)
	format: Pixel_Format
	dst_pitch: int
	#partial switch mode {
	case .BGRA:
		format = .BGRA8_Premultiplied
		dst_pitch = width * 4
	case .GRAY, .MONO:
		format = .Gray8
		dst_pitch = width
	case:
		return {}, .Invalid_Font
	}

	need_bytes := dst_pitch * height
	idx, off, dst, res_err := _glyph_cache_reserve(&lib.glyph_cache, need_bytes)
	if res_err != .None {
		return {}, res_err
	}

	// Copy rows top-down. Per ftimage.h:227-232, pitch < 0 means bottom-up flow.
	src_pitch := int(ft_bmp.pitch)
	abs_pitch := abs(src_pitch)
	src_buf := ft_bmp.buffer

	#partial switch mode {
	case .BGRA, .GRAY:
		for y in 0 ..< height {
			src_y := y if src_pitch >= 0 else (height - 1 - y)
			src_row := src_y * abs_pitch
			dst_row := y * dst_pitch
			mem.copy(&dst[dst_row], &src_buf[src_row], dst_pitch)
		}
	case .MONO:
		for y in 0 ..< height {
			src_y := y if src_pitch >= 0 else (height - 1 - y)
			src_row := src_y * abs_pitch
			dst_row := y * dst_pitch
			for x in 0 ..< width {
				b := src_buf[src_row + (x >> 3)]
				bit := (b >> uint(7 - (x & 7))) & 1
				dst[dst_row + x] = 255 if bit != 0 else 0
			}
		}
	}

	return _glyph_cache_commit(&lib.glyph_cache, idx, key, off, need_bytes, width, height, dst_pitch, left, top, format, scale), .None
}
