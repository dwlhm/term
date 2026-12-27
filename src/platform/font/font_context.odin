package platform_font

// System Font Discovery & FreeType/HarfBuzz Fallback Loader backed by
// packages/text/core (zero per-glyph heap allocations).
// Platform Font Subsystem (src/platform/font/*).

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"
import tc "../../../packages/text/core"
import uw "../../../packages/vt/unicode_width"

// The bundled Nerd Font symbols: icons in the private use area.
SYMBOLS_FONT_PATH :: "assets/fonts/SymbolsNerdFontMono-Regular.ttf"

FONT_DISCOVERY_PATHS := []string{
	"assets/fonts/GeistMonoNerdFont-Regular.otf",
	"assets/fonts/MapleMono-NF-Regular.ttf",
	"assets/fonts/MapleMono-Regular.ttf",
	SYMBOLS_FONT_PATH,
	"/Library/Fonts/MesloLGS NF Regular.ttf",
	"/Library/Fonts/JetBrainsMonoNerdFont-Regular.ttf",
	"/System/Library/Fonts/SFNSMono.ttf",
	"/System/Library/Fonts/Menlo.ttc",
	"/System/Library/Fonts/Monaco.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
}

UI_FONT_DISCOVERY_PATHS := []string{
	"assets/fonts/Geist-Regular.ttf",
	"/System/Library/Fonts/SFNS.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
}

MAX_FALLBACKS :: 32

FALLBACK_DISCOVERY_PATHS := []string{
	SYMBOLS_FONT_PATH,
	"/System/Library/Fonts/SFNSMono.ttf",
	"/System/Library/Fonts/Apple Symbols.ttf",
	"/System/Library/Fonts/Menlo.ttc",
	"/System/Library/Fonts/Monaco.ttf",
	"/Library/Fonts/Arial Unicode.ttf",
}

UI_FALLBACK_DISCOVERY_PATHS := []string{
	SYMBOLS_FONT_PATH,
	"/System/Library/Fonts/SFNS.ttf",
	"/System/Library/Fonts/Apple Symbols.ttf",
	"/Library/Fonts/Arial Unicode.ttf",
}

// Font_Metrics holds resolved cell and baseline measurements for a Font_Context.
Font_Metrics :: struct {
	pixel_size:  f32, // requested pixel size
	ascent:      f32, // pixels above baseline
	descent:     f32, // pixels below baseline (negative)
	line_gap:    f32, // extra spacing between lines
	cell_width:  f32, // advance width for monospace (or average)
	cell_height: f32, // ceil(ascent - descent + line_gap)
}

Font_Context :: struct {
	lib:                 tc.Library,
	lib_ready:           bool,
	primary_face:        tc.Face,
	metrics:             Font_Metrics,
	has_font:            bool,
	style_class:         Font_Style_Class,
	fallbacks:           [MAX_FALLBACKS]tc.Face,
	fallback_paths:      [MAX_FALLBACKS]string,
	fallback_indices:    [MAX_FALLBACKS]int,
	fallback_count:      int,
	pixel_size:          f32,
	active_path:         string,
	primary_cap_px:      int,
	primary_baseline_px: int,
	miss_cache:          [FONT_MISS_CACHE_SIZE]u32,
	font_mutex:          sync.Mutex,
}

// is_symbol_or_pua returns true for PUA, Nerd Font icons, Powerline, and symbol ranges
// that should be centered inside their cell rather than baseline-anchored.
is_symbol_or_pua :: proc "contextless" (cp: u32) -> bool {
	return (cp >= 0xE000 && cp <= 0xF8FF) ||
	       (cp >= 0xF0000 && cp <= 0x10FFFD) ||
	       (cp >= 0x2190 && cp <= 0x21FF) || // Arrows
	       (cp >= 0x2500 && cp <= 0x27BF) || // Box, blocks, geometric shapes, misc symbols
	       (cp >= 0x2800 && cp <= 0x28FF) || // Braille patterns
	       (cp >= 0x2B00 && cp <= 0x2BFF)    // Misc symbols and arrows
}

is_arabic_codepoint :: proc "contextless" (cp: rune) -> bool {
	return (cp >= 0x0600 && cp <= 0x06FF) || // Arabic
	       (cp >= 0x0750 && cp <= 0x077F) || // Arabic Supplement
	       (cp >= 0x08A0 && cp <= 0x08FF) || // Arabic Extended-A
	       (cp >= 0xFB50 && cp <= 0xFDFF) || // Arabic Presentation Forms-A
	       (cp >= 0xFE70 && cp <= 0xFEFF)    // Arabic Presentation Forms-B
}

has_arabic_runes :: proc "contextless" (runes: []rune) -> bool {
	for r in runes {
		if is_arabic_codepoint(r) do return true
	}
	return false
}

// resolve_font_path locates font assets across bundle resources, portable directories, or system paths.
resolve_font_path :: proc(path: string, allocator := context.temp_allocator) -> (resolved: string, ok: bool) {
	if os.is_file(path) {
		return path, true
	}

	prefix :: "assets/fonts/"
	if strings.has_prefix(path, prefix) {
		filename := path[len(prefix):]
		exec_path, err := os.get_executable_path(allocator)
		if err == nil && len(exec_path) > 0 {
			exec_dir := filepath.dir(exec_path)

			// 1. macOS Application Bundle: Term.app/Contents/MacOS/../Resources/fonts/<file>
			bundle_res, _ := filepath.join({exec_dir, "../Resources/fonts", filename}, allocator)
			if os.is_file(bundle_res) {
				return bundle_res, true
			}

			// 2. Relative to executable parent (portable folder or bin/../assets/fonts/<file>)
			portable_res, _ := filepath.join({exec_dir, "../assets/fonts", filename}, allocator)
			if os.is_file(portable_res) {
				return portable_res, true
			}

			// 3. Adjacent fonts folder: <exec_dir>/fonts/<file>
			adjacent_res, _ := filepath.join({exec_dir, "fonts", filename}, allocator)
			if os.is_file(adjacent_res) {
				return adjacent_res, true
			}

			// 4. Linux FHS prefix: <exec_dir>/../share/term/fonts/<file>
			fhs_res, _ := filepath.join({exec_dir, "../share/term/fonts", filename}, allocator)
			if os.is_file(fhs_res) {
				return fhs_res, true
			}
		}
	}

	return "", false
}

@(private = "file")
_expand_home_path :: proc(path: string, allocator := context.temp_allocator) -> string {
	if strings.has_prefix(path, "~/") {
		if home, ok := os.lookup_env("HOME", allocator); ok {
			return strings.concatenate({home, path[1:]}, allocator)
		}
	}
	return path
}

@(private = "file")
_compute_face_metrics :: proc(lib: ^tc.Library, face: tc.Face, pixel_size: f32) -> Font_Metrics {
	m := Font_Metrics{pixel_size = pixel_size}
	style := tc.Style{face = face, size_px = pixel_size}
	if fm, err := tc.face_metrics(lib, style); err == .None {
		m.ascent = fm.ascent
		m.descent = fm.descent
		m.line_gap = max(0, fm.line_height - (fm.ascent - fm.descent))
		m.cell_height = math.ceil(fm.line_height)
	}

	advance_px: f32 = 0
	sample_runes := [?]rune{'M', 'W', 'm', '0', 'A', ' ', 0x2500}
	for sr in sample_runes {
		if tc.face_glyph_index(lib, face, sr) == 0 do continue
		buf, n := utf8.encode_rune(sr)
		if n <= 0 do continue
		if line, err := tc.shape_line(lib, string(buf[:n]), style); err == .None && len(line.glyphs) > 0 {
			if line.glyphs[0].x_advance > 0 {
				advance_px = line.glyphs[0].x_advance
				break
			}
		}
	}
	if advance_px > 0 {
		m.cell_width = math.ceil(advance_px)
	} else {
		m.cell_width = math.ceil(pixel_size * 0.6)
	}
	return m
}

font_context_init :: proc(fc: ^Font_Context, pixel_size: f32 = 32.0, style_class: Font_Style_Class = .Mono) -> bool {
	if fc == nil || pixel_size <= 0 do return false
	fc^ = Font_Context{
		pixel_size  = pixel_size,
		style_class = style_class,
	}

	// Glyph_Atlas_Manager caches packed bitmaps in its own R8 atlas, so keep
	// text/core's internal cache compact while allowing full ligature runs.
	cfg := tc.Config{
		max_faces           = MAX_FALLBACKS + 16,
		glyph_cache_entries = 64,
		glyph_cache_bytes   = 256 * 1024,
		line_glyph_cap      = LIGATURE_RUN_MAX,
		line_caret_cap      = LIGATURE_RUN_MAX + 1,
	}
	if tc.library_init(&fc.lib, cfg) != .None {
		return false
	}
	fc.lib_ready = true

	// 1. Discover Primary Font (Priority A: Bundled / User configured font)
	primary_paths := UI_FONT_DISCOVERY_PATHS if style_class == .Sans else FONT_DISCOVERY_PATHS
	for p in primary_paths {
		if path, ok := resolve_font_path(p, context.temp_allocator); ok {
			if face, err := tc.face_load(&fc.lib, path); err == .None {
				fc.primary_face = face
				fc.has_font = true
				fc.active_path = strings.clone(path)
				break
			}
		}
	}

	// Priority B: OS default font (.Mono fixed-pitch or .Sans system UI)
	if !fc.has_font {
		os_buf: [4096]u8
		if m, ok := tc.system_font_default(_to_core_class(style_class), os_buf[:]); ok {
			if face, err := tc.face_load(&fc.lib, m.path, m.face_index); err == .None {
				fc.primary_face = face
				fc.has_font = true
				fc.active_path = strings.clone(m.path)
			}
		}
	}

	if !fc.has_font {
		tc.library_destroy(&fc.lib)
		fc.lib_ready = false
		return false
	}

	fc.metrics = _compute_face_metrics(&fc.lib, fc.primary_face, pixel_size)
	fc.primary_cap_px, fc.primary_baseline_px = _calibrate_reference(fc)

	// 2. Discover Fallback Fonts (Priority A: Bundled symbol / nerd font & OS defaults)
	fallback_paths := UI_FALLBACK_DISCOVERY_PATHS if style_class == .Sans else FALLBACK_DISCOVERY_PATHS
	for p in fallback_paths {
		if path, ok := resolve_font_path(p, context.temp_allocator); ok {
			_try_append_fallback(fc, path)
		}
	}
	os_fb_buf: [4096]u8
	if m, ok := tc.system_font_default(_to_core_class(style_class), os_fb_buf[:]); ok {
		_try_append_fallback(fc, m.path, m.face_index)
	}

	// Priority B: Dynamic Operating System cascade list (Arabic, CJK, etc.)
	needed := FALLBACK_INIT_LIMIT - fc.fallback_count
	if needed > 0 {
		cascades := tc.system_font_cascade(_to_core_class(style_class), needed, context.temp_allocator)
		for m in cascades {
			_try_append_fallback(fc, m.path, m.face_index)
		}
	}

	return true
}

// font_context_set_primary_font switches the primary font face and pixel size
// on an initialized Font_Context (used for user-configured custom fonts).
font_context_set_primary_font :: proc(fc: ^Font_Context, font_path: string, pixel_size: f32) -> bool {
	if fc == nil || !fc.lib_ready || len(font_path) == 0 || pixel_size <= 0 do return false
	sync.mutex_lock(&fc.font_mutex)
	defer sync.mutex_unlock(&fc.font_mutex)

	actual_path := _expand_home_path(font_path, context.temp_allocator)
	face, err := tc.face_load(&fc.lib, actual_path)
	if err != .None do return false

	fc.primary_face = face
	fc.has_font = true
	fc.pixel_size = pixel_size
	if len(fc.active_path) > 0 {
		delete(fc.active_path)
	}
	fc.active_path = strings.clone(actual_path)
	fc.metrics = _compute_face_metrics(&fc.lib, fc.primary_face, pixel_size)
	fc.primary_cap_px, fc.primary_baseline_px = _calibrate_reference(fc)
	fc.miss_cache = {}
	return true
}

font_context_destroy :: proc(fc: ^Font_Context) {
	if fc == nil do return
	if fc.lib_ready {
		tc.library_destroy(&fc.lib)
		fc.lib_ready = false
	}
	fc.primary_face = 0
	fc.has_font = false
	if len(fc.active_path) > 0 {
		delete(fc.active_path)
		fc.active_path = ""
	}
	for i in 0 ..< fc.fallback_count {
		fc.fallbacks[i] = 0
		if len(fc.fallback_paths[i]) > 0 {
			delete(fc.fallback_paths[i])
			fc.fallback_paths[i] = ""
		}
	}
	fc.fallback_count = 0
}

font_context_set_pixel_size :: proc(fc: ^Font_Context, pixel_size: f32) -> bool {
	if fc == nil || !fc.lib_ready || pixel_size <= 0 do return false
	sync.mutex_lock(&fc.font_mutex)
	defer sync.mutex_unlock(&fc.font_mutex)

	fc.pixel_size = pixel_size
	if fc.has_font {
		fc.metrics = _compute_face_metrics(&fc.lib, fc.primary_face, pixel_size)
		fc.primary_cap_px, fc.primary_baseline_px = _calibrate_reference(fc)
	}
	return fc.has_font
}

font_has_codepoint :: proc(fc: ^Font_Context, cp: u32) -> bool {
	if fc == nil || !fc.lib_ready do return false
	sync.mutex_lock(&fc.font_mutex)
	defer sync.mutex_unlock(&fc.font_mutex)
	return _font_face_for_codepoint(fc, cp) != 0
}

ATLAS_FALLBACK_MAX_SCALE : f32 : 4.0
ATLAS_FALLBACK_FIT_STEP  : f32 : 0.95
ATLAS_FALLBACK_FIT_STEPS : int : 24

_is_box_or_block :: proc(cp: u32) -> bool {
	return (cp >= 0xE0A0 && cp <= 0xE0A3) ||
	       (cp >= 0xE0B0 && cp <= 0xE0D7) ||
	       (cp >= 0xEE00 && cp <= 0xEE0B)
}

@(private = "file")
_measure_glyph_ink_box :: proc(
	fc: ^Font_Context,
	face: tc.Face,
	cp: u32,
	size_px: f32,
	ascent_px: int,
) -> (width, height, top, bottom: int, ok: bool) {
	gid := tc.face_glyph_index(&fc.lib, face, rune(cp))
	if gid == 0 do return
	style := tc.Style{face = face, size_px = size_px}
	bmp, err := tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, style)
	if err != .None || bmp.width <= 0 || bmp.height <= 0 do return
	width = bmp.width
	height = bmp.height
	top = ascent_px - bmp.top
	bottom = top + height - 1
	ok = true
	return
}

_calibrate_reference :: proc(fc: ^Font_Context) -> (cap_px, baseline_px: int) {
	ascent_px := int(math.round(fc.metrics.ascent))
	references := [2]u32{'H', '0'}
	for cp in references {
		_, height, _, bottom, ok := _measure_glyph_ink_box(fc, fc.primary_face, cp, fc.pixel_size, ascent_px)
		if ok do return height, bottom
	}
	return 0, -1
}

@(private = "file")
_blit_tc_bitmap :: proc(
	bmp: tc.Bitmap,
	dst_pixels: []u8,
	pitch: int,
	origin_x, origin_y: int,
	clip_x, clip_y: int,
	clip_w, clip_h: int,
	max_blend: bool = false,
) {
	if bmp.pixels == nil || bmp.width <= 0 || bmp.height <= 0 do return
	for gy in 0 ..< bmp.height {
		dy := origin_y + gy
		if dy < clip_y || dy >= clip_y + clip_h do continue
		src_row := gy * bmp.pitch
		dst_row := dy * pitch
		for gx in 0 ..< bmp.width {
			dx := origin_x + gx
			if dx < clip_x || dx >= clip_x + clip_w do continue
			dst_idx := dst_row + dx
			if dst_idx < 0 || dst_idx >= len(dst_pixels) do continue

			val: u8
			switch bmp.format {
			case .Gray8:
				val = bmp.pixels[src_row + gx]
			case .BGRA8_Premultiplied:
				val = bmp.pixels[src_row + gx * 4 + 3]
			}
			if max_blend {
				if val > dst_pixels[dst_idx] {
					dst_pixels[dst_idx] = val
				}
			} else {
				dst_pixels[dst_idx] = val
			}
		}
	}
}

@(private = "file")
_rasterize_face_glyph_into :: proc(
	fc: ^Font_Context,
	face: tc.Face,
	gid: u32,
	size_px: f32,
	ascent_px: int,
	dst_pixels: []u8,
	pitch: int,
	px, py: int,
	slot_w, slot_h: int,
	clamp_left: bool,
	max_blend: bool = false,
) {
	if gid == 0 do return
	style := tc.Style{face = face, size_px = size_px}
	bmp, err := tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, style)
	if err != .None || bmp.width <= 0 || bmp.height <= 0 do return
	ox := px + (max(0, bmp.left) if clamp_left else bmp.left)
	oy := py + ascent_px - bmp.top
	_blit_tc_bitmap(bmp, dst_pixels, pitch, ox, oy, px, py, slot_w, slot_h, max_blend)
}

_rasterize_symbol_fitted :: proc(
	fc: ^Font_Context,
	face: tc.Face,
	gid: u32,
	dst_pixels: []u8,
	pitch: int,
	px, py: int,
	slot_w, slot_h: int,
	cell_w, cell_h: int,
	is_wide: bool,
) -> (draw_w: f32, offset_x: f32) {
	gw := f32(cell_w * 2 if is_wide else cell_w)
	max_h := max(1, int(f32(cell_h) * 0.90))
	max_w := max(1, min(int(gw), slot_w - 2))

	size := fc.pixel_size
	bmp, err := tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, tc.Style{face = face, size_px = size})
	if err == .None && bmp.width > 0 && bmp.height > 0 {
		if bmp.width > max_w || bmp.height > max_h {
			fit_factor := min(f32(max_w) / f32(bmp.width), f32(max_h) / f32(bmp.height))
			size = max(1, size * fit_factor)
			bmp, err = tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, tc.Style{face = face, size_px = size})
			for err == .None && (bmp.width > max_w || bmp.height > max_h) && size > 2 {
				size *= ATLAS_FALLBACK_FIT_STEP
				bmp, err = tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, tc.Style{face = face, size_px = size})
			}
		}
		if err == .None && bmp.width > 0 && bmp.height > 0 && bmp.pixels != nil {
			ox := px + (int(gw) - bmp.width) / 2
			oy := py + (cell_h - bmp.height) / 2
			_blit_tc_bitmap(bmp, dst_pixels, pitch, ox, oy, px, py, slot_w, slot_h)
			return gw, 0.0
		}
	}

	_rasterize_face_glyph_into(fc, face, gid, fc.pixel_size, int(math.round(fc.metrics.ascent)), dst_pixels, pitch, px, py, slot_w, slot_h, true)
	return gw, 0.0
}

_rasterize_fallback_fitted :: proc(
	fc: ^Font_Context,
	face: tc.Face,
	cp: u32,
	dst_pixels: []u8,
	pitch: int,
	px, py: int,
	slot_w, slot_h: int,
	cell_w, cell_h: int,
	center_w: int,
) -> (draw_w: f32, offset_x: f32) {
	gw := f32(center_w)
	gid := tc.face_glyph_index(&fc.lib, face, rune(cp))
	if gid == 0 do return gw, 0.0

	ascent_px := int(math.round(fc.metrics.ascent))
	base_w, base_h, _, _, measured := _measure_glyph_ink_box(fc, face, cp, fc.pixel_size, ascent_px)
	if fc.primary_cap_px <= 0 || fc.primary_baseline_px < 0 || !measured || base_w <= 0 || base_h <= 0 {
		_rasterize_face_glyph_into(fc, face, gid, fc.pixel_size, ascent_px, dst_pixels, pitch, px, py, slot_w, slot_h, true)
		return gw, 0.0
	}

	// Scale so ink height matches cap-height in .Sans UI, or ~90% cell height in .Mono terminal
	target_h := f32(fc.primary_cap_px) if fc.style_class == .Sans else max(f32(fc.primary_cap_px) * 1.25, f32(cell_h) * 0.90)
	size := fc.pixel_size * target_h / f32(base_h)
	size = min(size, fc.pixel_size * ATLAS_FALLBACK_MAX_SCALE)

	max_w := max(1, min(center_w, slot_w - 2))
	bmp, err := tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, tc.Style{face = face, size_px = size})
	steps := 0
	for err == .None && (bmp.width > max_w || bmp.height > cell_h) && steps < ATLAS_FALLBACK_FIT_STEPS {
		size *= ATLAS_FALLBACK_FIT_STEP
		bmp, err = tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, tc.Style{face = face, size_px = size})
		if err != .None || bmp.height <= 0 do break
		steps += 1
	}

	if err == .None && bmp.width > 0 && bmp.height > 0 {
		ox := (center_w - bmp.width) / 2 if center_w > 0 else bmp.left
		// Bottom-align to primary baseline, clamping top to cell row 0 so oversized glyphs stay whole.
		oy := max(fc.primary_baseline_px - (bmp.height - 1), 0)
		_blit_tc_bitmap(bmp, dst_pixels, pitch, px + ox, py + oy, px, py, slot_w, slot_h)
	}
	return gw, 0.0
}

font_rasterize_glyph_index_into :: proc(
	fc: ^Font_Context,
	glyph_index: u32,
	dst_pixels: []u8,
	pitch: int,
	px, py: int,
	slot_w, slot_h: int,
) {
	if fc == nil || !fc.lib_ready || !fc.has_font || glyph_index == 0 do return
	sync.mutex_lock(&fc.font_mutex)
	defer sync.mutex_unlock(&fc.font_mutex)

	ascent_px := int(math.round(fc.metrics.ascent))
	_rasterize_face_glyph_into(fc, fc.primary_face, glyph_index, fc.pixel_size, ascent_px, dst_pixels, pitch, px, py, slot_w, slot_h, false)
}

font_rasterize_codepoint :: proc(
	fc: ^Font_Context,
	cp: u32,
	dst_pixels: []u8,
	pitch: int,
	px, py: int,
	slot_w, slot_h: int,
	is_wide: bool = false,
) -> (draw_w: f32, offset_x: f32) {
	if fc == nil || !fc.lib_ready do return 0, 0
	sync.mutex_lock(&fc.font_mutex)
	defer sync.mutex_unlock(&fc.font_mutex)
	return _rasterize_codepoint_locked(fc, cp, dst_pixels, pitch, px, py, slot_w, slot_h, is_wide)
}

@(private = "file")
_rasterize_codepoint_locked :: proc(
	fc: ^Font_Context,
	cp: u32,
	dst_pixels: []u8,
	pitch: int,
	px, py: int,
	slot_w, slot_h: int,
	is_wide: bool,
) -> (draw_w: f32, offset_x: f32) {
	cell_w := int(fc.metrics.cell_width) if fc.has_font && fc.metrics.cell_width > 0 else 19
	cell_h := int(fc.metrics.cell_height) if fc.has_font && fc.metrics.cell_height > 0 else 43
	target_w := cell_w * 2 if is_wide else cell_w
	gw := f32(target_w)

	face := _font_face_for_codepoint(fc, cp)
	if face == 0 do return gw, 0.0

	// 1. Procedural box drawing and block elements
	if cp >= 0x2500 && cp <= 0x257F {
		draw_procedural_box(dst_pixels, pitch, px, py, cell_w, cell_h, cp)
		return gw, 0.0
	}
	if cp >= 0x2580 && cp <= 0x259F {
		draw_procedural_block(dst_pixels, pitch, px, py, cell_w, cell_h, cp)
		return gw, 0.0
	}
	if _is_box_or_block(cp) {
		gid := tc.face_glyph_index(&fc.lib, face, rune(cp))
		_rasterize_face_glyph_into(fc, face, gid, fc.pixel_size, int(math.round(fc.metrics.ascent)), dst_pixels, pitch, px, py, slot_w, slot_h, true)
		return gw, 0.0
	}

	// 2. Primary face
	if face == fc.primary_face {
		gid := tc.face_glyph_index(&fc.lib, face, rune(cp))
		style := tc.Style{face = face, size_px = fc.pixel_size}
		ascent_px := int(math.round(fc.metrics.ascent))
		if bmp, err := tc.glyph_raster(&fc.lib, tc.Glyph{face = face, glyph_id = gid}, style); err == .None {
			max_fit_w := slot_w - 2 if fc.style_class == .Sans else target_w
			if bmp.width > max_fit_w || bmp.height > cell_h {
				return _rasterize_symbol_fitted(fc, face, gid, dst_pixels, pitch, px, py, slot_w, slot_h, cell_w, cell_h, is_wide)
			}
			if fc.style_class == .Sans && !is_symbol_or_pua(cp) {
				adv := gw
				buf, n := utf8.encode_rune(rune(cp))
				if n > 0 {
					if line, serr := tc.shape_line(&fc.lib, string(buf[:n]), style); serr == .None && len(line.glyphs) > 0 {
						adv = max(math.ceil(line.glyphs[0].x_advance), f32(max(0, bmp.left) + bmp.width))
						if adv <= 0 do adv = gw
					}
				}
				ox := px + max(0, bmp.left)
				oy := py + ascent_px - bmp.top
				_blit_tc_bitmap(bmp, dst_pixels, pitch, ox, oy, px, py, slot_w, slot_h)
				return adv, 0.0
			}
			ox := px + max(0, bmp.left)
			oy := py + ascent_px - bmp.top
			_blit_tc_bitmap(bmp, dst_pixels, pitch, ox, oy, px, py, slot_w, slot_h)
		}
		return gw, 0.0
	}

	// 3. Fallback face
	return _rasterize_fallback_fitted(fc, face, cp, dst_pixels, pitch, px, py, slot_w, slot_h, cell_w, cell_h, target_w)
}

font_rasterize_cluster_into :: proc(
	fc: ^Font_Context,
	runes: []rune,
	dst_pixels: []u8,
	pitch: int,
	px, py: int,
	slot_w, slot_h: int,
	is_wide: bool,
) -> (draw_w: f32, offset_x: f32) {
	if fc == nil || !fc.lib_ready || len(runes) == 0 do return 0, 0
	sync.mutex_lock(&fc.font_mutex)
	defer sync.mutex_unlock(&fc.font_mutex)

	// 1. If cluster has multiple runes, shape via packages/text/core (HarfBuzz)
	face := _font_face_for_codepoint(fc, u32(runes[0]))
	if face != 0 && len(runes) > 1 {
		utf8_buf: [256]u8
		utf8_len := 0
		encoded_ok := true
		for r in runes {
			enc, n := utf8.encode_rune(r)
			if n <= 0 || utf8_len + n > len(utf8_buf) {
				encoded_ok = false
				break
			}
			copy(utf8_buf[utf8_len:], enc[:n])
			utf8_len += n
		}
		if encoded_ok && utf8_len > 0 {
			dir := tc.Direction.RTL if has_arabic_runes(runes) else tc.Direction.LTR
			style := tc.Style{face = face, size_px = fc.pixel_size, direction = dir}
			if line, err := tc.shape_line(&fc.lib, string(utf8_buf[:utf8_len]), style); err == .None && len(line.glyphs) > 0 {
				ascent_px := int(math.round(fc.metrics.ascent))
				for g in line.glyphs {
					bmp, rerr := tc.glyph_raster(&fc.lib, g, style)
					if rerr != .None || bmp.width <= 0 || bmp.height <= 0 do continue
					ox := px + int(math.round(g.x)) + bmp.left
					oy := py + ascent_px - bmp.top - int(math.round(g.y))
					_blit_tc_bitmap(bmp, dst_pixels, pitch, ox, oy, px, py, slot_w, slot_h, max_blend = true)
				}
				return f32(slot_w), 0.0
			}
		}
	}

	// 2. Fallback base codepoint + stacked mark blitting
	draw_w, offset_x = _rasterize_codepoint_locked(fc, u32(runes[0]), dst_pixels, pitch, px, py, slot_w, slot_h, is_wide)
	ascent_px := int(math.round(fc.metrics.ascent))
	for i in 1 ..< len(runes) {
		mark_cp := u32(runes[i])
		mface := _font_face_for_codepoint(fc, mark_cp)
		if mface == 0 do continue
		gid := tc.face_glyph_index(&fc.lib, mface, rune(mark_cp))
		if gid == 0 do continue
		_rasterize_face_glyph_into(fc, mface, gid, fc.pixel_size, ascent_px, dst_pixels, pitch, px, py, slot_w, slot_h, false, max_blend = true)
	}
	return draw_w, offset_x
}

// is_emoji_cluster reports emoji presentation: an Emoji_Presentation rune, VS16,
// ZWJ sequence or keycap, unless VS15 (U+FE0E) explicitly requests text.
is_emoji_cluster :: proc(runes: []rune) -> bool {
	for r in runes do if r == 0xFE0E do return false
	for r in runes {
		if uw.is_emoji_presentation(r) do return true
		if r == 0x200D || r == 0x20E3 || r == 0xFE0F do return true
	}
	return false
}
