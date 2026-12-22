package text_field_demo

// Text for the demo through packages/text/core: FreeType + HarfBuzz shaping
// with per-grapheme font fallback (the base face, then the OS: CoreText on
// macOS, Fontconfig on Linux), and an SDL_Renderer glyph atlas.
//
// Measure, text_carets and draw all call text_shape (one shape_line with the
// same style), so caret positions, hit-testing and drawn glyphs cannot
// disagree. Lines are shaped at the logical font size; glyphs are rasterized
// at font_size * density and drawn scaled back by 1 / density (HiDPI).
//
// Two atlas textures, one per text/core pixel format:
//   - Gray8 coverage -> white RGBA32 texels with alpha = coverage, blended with
//     SDL_BLENDMODE_BLEND and tinted by the text colour (color + alpha mod).
//   - BGRA8_Premultiplied (color emoji) -> SDL_PIXELFORMAT_BGRA32 texels as
//     FreeType wrote them, blended with SDL_BLENDMODE_BLEND_PREMULTIPLIED.
//     SDL 3.4.18 include/SDL3/SDL_blendmode.h:56:
//       "#define SDL_BLENDMODE_BLEND_PREMULTIPLIED   0x00000010u /**<
//        pre-multiplied alpha blending: dstRGBA = srcRGBA + (dstRGBA * (1-srcA)) */"
//     The text alpha a fades a premultiplied texel only if every channel is
//     scaled by it, so the color texture gets color mod (a, a, a) and alpha
//     mod a: SDL_render.h:1040 "srcC = srcC * (color / 255)" and
//     SDL_render.h:1139 "srcA = srcA * (alpha / 255)".
//     The texel byte order: SDL_pixels.h:695 (little endian)
//     "SDL_PIXELFORMAT_BGRA32 = SDL_PIXELFORMAT_ARGB8888" is the B, G, R, A
//     byte array FreeType's FT_PIXEL_MODE_BGRA describes (freetype VER-2-14-3
//     include/freetype/ftimage.h:171-178, quoted in packages/text/core/core.odin).
// A fixed-strike emoji bitmap (Bitmap.scale != 1) is drawn scaled by
// Bitmap.scale, including its left/top bearings.

import "core:c"
import "core:fmt"
import "core:math"
import "vendor:sdl3"
import tc "../../../text/core"

ATLAS_SIZE :: 1024
ATLAS_PAD  :: 1
// Shape buffers, allocated once. One grapheme can need several glyphs
// (combining marks, ZWJ sequences a font does not ligate).
MAX_LINE_GLYPHS :: 16384
MAX_LINE_CARETS :: 4097

// The height gui lays a text line out with. widgets.text_field uses the same
// font_size * 1.25 for its line box, so the text node and the field agree.
LINE_HEIGHT_FACTOR :: 1.25

Atlas_Kind :: enum u8 {
	Gray,
	Color,
}

Atlas :: struct {
	tex:      ^sdl3.Texture,
	cursor_x: i32,
	cursor_y: i32,
	row_h:    i32,
	uploads:  int, // glyph bitmaps uploaded since start (resets do not clear it)
}

Glyph_Key :: struct {
	face:      tc.Face,
	glyph_id:  u32,
	size_bits: u32, // transmute(u32) of the physical raster size in px
}

Glyph_Entry :: struct {
	kind:       Atlas_Kind,
	u, v, w, h: i32, // texel rect in the atlas
	left, top:  i32, // bitmap bearings in bitmap pixels (FreeType bitmap_left / bitmap_top)
	scale:      f32, // tc.Bitmap.scale: bitmap pixels -> physical pixels
	has_bitmap: bool,
}

// Text_Stats counts what text/core reported while one frame was built and drawn.
Text_Stats :: struct {
	missing:       int, // graphemes no face covers (drawn as the base face's .notdef)
	over_capacity: int, // of missing: an OS face covers them, but the face table is full
	shape_errors:  int, // text/core calls that failed (shape_line, glyph_raster)
	last_error:    tc.Error,
	atlas_errors:  int, // glyphs not drawn: bitmap larger than the atlas, or SDL_UpdateTexture failed
}

Font_Atlas :: struct {
	lib:          tc.Library,
	lib_ready:    bool,
	base:         tc.Face,
	system:       bool, // fallback_system is on for base
	ren:          ^sdl3.Renderer,
	density:      f32,
	atlases:      [Atlas_Kind]Atlas,
	glyphs:       map[Glyph_Key]Glyph_Entry,
	upload_buf:   [dynamic]u8,
	line_glyphs:  []tc.Glyph,
	line_carets:  []f32,
	atlas_resets: int,
	// frame accumulates from font_frame_begin; shown is what the status line
	// printed (the previous frame's totals).
	frame:        Text_Stats,
	shown:        Text_Stats,
}

font_init :: proc(fa: ^Font_Atlas, ren: ^sdl3.Renderer, path: string, density: f32) -> (err_msg: string, ok: bool) {
	fa^ = {
		ren     = ren,
		density = density if density > 0 else 1.0,
	}
	if len(path) == 0 {
		return "no default font on this OS: pass --font <path>", false
	}
	if err := tc.library_init(&fa.lib); err != .None {
		return fmt.tprintf("text/core library_init failed: %v", err), false
	}
	fa.lib_ready = true

	base, load_err := tc.face_load(&fa.lib, path)
	if load_err != .None {
		font_destroy(fa)
		return fmt.tprintf("cannot load font %q: %v (pass --font <path> to override)", path, load_err), false
	}
	fa.base = base

	switch sys_err := tc.fallback_system(&fa.lib, base); sys_err {
	case .None:
		fa.system = true
	case .Unsupported:
		// No OS fallback backend here: only the base face draws text, and every
		// grapheme it lacks is counted as missing on the status line.
		fmt.eprintln("text/core: no OS font fallback on this OS; graphemes outside the base font will show as missing")
	case .Invalid_Argument, .Init_Failed, .File_Not_Found, .Invalid_Font, .Capacity:
		font_destroy(fa)
		return fmt.tprintf("text/core fallback_system failed: %v", sys_err), false
	}

	for kind in Atlas_Kind {
		format := sdl3.PixelFormat.RGBA32 if kind == .Gray else sdl3.PixelFormat.BGRA32
		blend := sdl3.BLENDMODE_BLEND if kind == .Gray else sdl3.BLENDMODE_BLEND_PREMULTIPLIED
		tex := sdl3.CreateTexture(ren, format, .STATIC, ATLAS_SIZE, ATLAS_SIZE)
		if tex == nil {
			msg := fmt.tprintf("SDL_CreateTexture (%v atlas) failed: %s", kind, sdl3.GetError())
			font_destroy(fa)
			return msg, false
		}
		fa.atlases[kind].tex = tex
		if !sdl3.SetTextureBlendMode(tex, blend) {
			msg := fmt.tprintf("SDL_SetTextureBlendMode (%v atlas) failed: %s", kind, sdl3.GetError())
			font_destroy(fa)
			return msg, false
		}
	}
	font_reset_atlas(fa)
	fa.atlas_resets = 0

	fa.glyphs = make(map[Glyph_Key]Glyph_Entry, 512)
	fa.line_glyphs = make([]tc.Glyph, MAX_LINE_GLYPHS)
	fa.line_carets = make([]f32, MAX_LINE_CARETS)
	return "", true
}

font_destroy :: proc(fa: ^Font_Atlas) {
	for &a in fa.atlases {
		if a.tex != nil do sdl3.DestroyTexture(a.tex)
	}
	delete(fa.glyphs)
	delete(fa.upload_buf)
	delete(fa.line_glyphs)
	delete(fa.line_carets)
	if fa.lib_ready do tc.library_destroy(&fa.lib)
	fa^ = {}
}

font_reset_atlas :: proc(fa: ^Font_Atlas) {
	clear(&fa.glyphs)
	for &a in fa.atlases {
		a.cursor_x = ATLAS_PAD
		a.cursor_y = ATLAS_PAD
		a.row_h = 0
	}
	fa.atlas_resets += 1
}

font_set_density :: proc(fa: ^Font_Atlas, density: f32) {
	d := density if density > 0 else 1.0
	if math.abs(d - fa.density) > 0.01 {
		fa.density = d
		font_reset_atlas(fa)
	}
}

// font_frame_begin starts counting text/core reports for a new frame.
font_frame_begin :: proc(fa: ^Font_Atlas) {
	fa.frame = {}
}

// font_frame_end publishes the frame's totals; true when they differ from what
// the status line shows (the caller asks gui for another frame).
font_frame_end :: proc(fa: ^Font_Atlas) -> (changed: bool) {
	changed = fa.frame != fa.shown
	fa.shown = fa.frame
	return
}

@(private = "file")
note_error :: proc(fa: ^Font_Atlas, err: tc.Error) {
	fa.frame.shape_errors += 1
	fa.frame.last_error = err
}

// text_shape shapes one line at the logical font size with the base face and
// its fallback chain. Carets go to carets_buf.
text_shape :: proc(fa: ^Font_Atlas, text: string, font_size: f32, carets_buf: []f32) -> (tc.Line, tc.Error) {
	return tc.shape_line(&fa.lib, text, tc.Style{face = fa.base, size_px = font_size}, fa.line_glyphs, carets_buf)
}

// font_measure_text implements gui.Text_Measure_Proc: the shaped line width.
font_measure_text :: proc(user: rawptr, text: string, font_size: f32) -> [2]f32 {
	fa := (^Font_Atlas)(user)
	h := font_size * LINE_HEIGHT_FACTOR
	if fa == nil do return {0, h}
	line, err := text_shape(fa, text, font_size, fa.line_carets)
	if err != .None {
		note_error(fa, err)
		return {0, h}
	}
	return {line.width, h}
}

// font_text_carets implements gui.Text_Carets_Proc: text/core's caret x per
// UAX #29 grapheme boundary, straight into out.
font_text_carets :: proc(user: rawptr, text: string, font_size: f32, out: []f32) -> (count: int, ok: bool) {
	fa := (^Font_Atlas)(user)
	if fa == nil || len(out) < 1 do return 0, false
	line, err := text_shape(fa, text, font_size, out)
	if err != .None {
		// .Capacity is either out (gui reports the caret overflow) or the
		// glyph buffer; count it so the status line shows it either way.
		note_error(fa, err)
		return len(out), false
	}
	return len(line.carets), true
}

// font_get_glyph returns g's atlas entry at physical size phys_px, rasterizing
// and uploading it on first use.
@(private = "file")
font_get_glyph :: proc(fa: ^Font_Atlas, g: tc.Glyph, phys_px: f32) -> (Glyph_Entry, bool) {
	key := Glyph_Key{face = g.face, glyph_id = g.glyph_id, size_bits = transmute(u32)phys_px}
	if entry, found := fa.glyphs[key]; found {
		return entry, true
	}

	bmp, err := tc.glyph_raster(&fa.lib, g, tc.Style{face = g.face, size_px = phys_px})
	if err != .None {
		note_error(fa, err)
		return {}, false
	}
	if bmp.width <= 0 || bmp.height <= 0 || bmp.pixels == nil {
		entry := Glyph_Entry{has_bitmap = false}
		fa.glyphs[key] = entry
		return entry, true
	}

	kind: Atlas_Kind
	switch bmp.format {
	case .Gray8:               kind = .Gray
	case .BGRA8_Premultiplied: kind = .Color
	}
	w := i32(bmp.width)
	h := i32(bmp.height)
	if w + 2 * ATLAS_PAD > ATLAS_SIZE || h + 2 * ATLAS_PAD > ATLAS_SIZE {
		fa.frame.atlas_errors += 1
		return {}, false
	}

	a := &fa.atlases[kind]
	if a.cursor_x + w + ATLAS_PAD > ATLAS_SIZE {
		a.cursor_x = ATLAS_PAD
		a.cursor_y += a.row_h + ATLAS_PAD
		a.row_h = 0
	}
	if a.cursor_y + h + ATLAS_PAD > ATLAS_SIZE {
		font_reset_atlas(fa)
	}

	// Rows of upload_buf are tightly packed RGBA32 / BGRA32 texels.
	n := int(w * h) * 4
	resize(&fa.upload_buf, n)
	switch kind {
	case .Gray:
		for y in 0 ..< int(h) {
			src := bmp.pixels[y * bmp.pitch:]
			dst := fa.upload_buf[y * int(w) * 4:]
			for x in 0 ..< int(w) {
				dst[x * 4 + 0] = 255
				dst[x * 4 + 1] = 255
				dst[x * 4 + 2] = 255
				dst[x * 4 + 3] = src[x]
			}
		}
	case .Color:
		for y in 0 ..< int(h) {
			copy(fa.upload_buf[y * int(w) * 4:][:int(w) * 4], bmp.pixels[y * bmp.pitch:][:int(w) * 4])
		}
	}

	dst := sdl3.Rect{x = c.int(a.cursor_x), y = c.int(a.cursor_y), w = c.int(w), h = c.int(h)}
	if !sdl3.UpdateTexture(a.tex, &dst, raw_data(fa.upload_buf), c.int(w * 4)) {
		fa.frame.atlas_errors += 1
		return {}, false
	}
	a.uploads += 1

	entry := Glyph_Entry {
		kind       = kind,
		u          = a.cursor_x,
		v          = a.cursor_y,
		w          = w,
		h          = h,
		left       = i32(bmp.left),
		top        = i32(bmp.top),
		scale      = bmp.scale if bmp.scale > 0 else 1,
		has_bitmap = true,
	}
	a.cursor_x += w + ATLAS_PAD
	if h > a.row_h do a.row_h = h
	fa.glyphs[key] = entry
	return entry, true
}

// font_draw_text shapes text and draws it with its first baseline centred in a
// box of height box_h at (x, y). The baseline comes from the base face, so
// pieces of one line drawn separately (preedit prefix / suffix) line up.
font_draw_text :: proc(fa: ^Font_Atlas, text: string, x, y, box_h, font_size: f32, r, g, b, a: u8) {
	if len(text) == 0 do return

	base_line, base_err := text_shape(fa, "", font_size, fa.line_carets)
	if base_err != .None {
		note_error(fa, base_err)
		return
	}
	line, err := text_shape(fa, text, font_size, fa.line_carets)
	if err != .None {
		note_error(fa, err)
		return
	}
	fa.frame.missing += line.missing_graphemes
	fa.frame.over_capacity += line.over_capacity_graphemes

	text_h := base_line.ascent - base_line.descent
	baseline_y := y + (box_h - text_h) * 0.5 + base_line.ascent

	_ = sdl3.SetTextureColorMod(fa.atlases[.Gray].tex, r, g, b)
	_ = sdl3.SetTextureAlphaMod(fa.atlases[.Gray].tex, a)
	_ = sdl3.SetTextureColorMod(fa.atlases[.Color].tex, a, a, a)
	_ = sdl3.SetTextureAlphaMod(fa.atlases[.Color].tex, a)

	phys_px := font_size * fa.density
	inv_d := 1.0 / fa.density
	for gl in line.glyphs {
		entry, ok := font_get_glyph(fa, gl, phys_px)
		if !ok || !entry.has_bitmap do continue
		k := entry.scale * inv_d // bitmap pixels -> logical pixels
		src := sdl3.FRect{x = f32(entry.u), y = f32(entry.v), w = f32(entry.w), h = f32(entry.h)}
		dst := sdl3.FRect {
			x = x + gl.x + f32(entry.left) * k,
			y = baseline_y - gl.y - f32(entry.top) * k,
			w = f32(entry.w) * k,
			h = f32(entry.h) * k,
		}
		_ = sdl3.RenderTexture(fa.ren, fa.atlases[entry.kind].tex, &src, &dst)
	}
}
