package text_field_demo

// Font loading, measurement, per-grapheme caret placement, and HiDPI glyph
// atlas rasterization using vendor:stb/truetype and vendor:sdl3.
//
// Measure, text_carets, and draw all share the exact same advance + kerning
// walk so rendered glyphs match caret positions and hit-testing.

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "vendor:sdl3"
import stbtt "vendor:stb/truetype"
import segment "../../../text/segment"

ATLAS_SIZE :: 1024
ATLAS_PAD  :: 1

Glyph_Key :: struct {
	glyph:      c.int,
	phys_px_10: i32, // round(font_size * density * 10)
}

Glyph_Entry :: struct {
	u, v, w, h: i32, // physical pixel rect in atlas texture
	x0, y0:     i32, // bitmap offset from pen/baseline in physical pixels
	has_bitmap: bool,
}

Font_Atlas :: struct {
	font_bytes:   []u8,
	info:         stbtt.fontinfo,
	ascent:       c.int,
	descent:      c.int,
	line_gap:     c.int,
	ren:          ^sdl3.Renderer,
	tex:          ^sdl3.Texture,
	density:      f32,
	cursor_x:     i32,
	cursor_y:     i32,
	row_h:        i32,
	glyphs:       map[Glyph_Key]Glyph_Entry,
	alpha_buf:    [dynamic]u8,
	rgba_buf:     [dynamic]u8,
	atlas_resets: int,
}

font_init :: proc(fa: ^Font_Atlas, ren: ^sdl3.Renderer, path: string, density: f32) -> (err_msg: string, ok: bool) {
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		return fmt.tprintf("cannot read font %q: %v (pass --font <path> to override)", path, read_err), false
	}

	offset := stbtt.GetFontOffsetForIndex(raw_data(data), 0)
	if offset < 0 {
		delete(data)
		return fmt.tprintf("invalid TrueType/TTC font file %q", path), false
	}

	info: stbtt.fontinfo
	if !stbtt.InitFont(&info, raw_data(data), offset) {
		delete(data)
		return fmt.tprintf("stbtt.InitFont failed for %q (offset %d)", path, offset), false
	}

	tex := sdl3.CreateTexture(ren, .ABGR8888, .STATIC, ATLAS_SIZE, ATLAS_SIZE)
	if tex == nil {
		delete(data)
		return fmt.tprintf("SDL_CreateTexture failed: %s", sdl3.GetError()), false
	}
	_ = sdl3.SetTextureBlendMode(tex, sdl3.BLENDMODE_BLEND)

	ascent, descent, line_gap: c.int
	stbtt.GetFontVMetrics(&info, &ascent, &descent, &line_gap)

	fa^ = {
		font_bytes = data,
		info       = info,
		ascent     = ascent,
		descent    = descent,
		line_gap   = line_gap,
		ren        = ren,
		tex        = tex,
		density    = density if density > 0 else 1.0,
		cursor_x   = ATLAS_PAD,
		cursor_y   = ATLAS_PAD,
		glyphs     = make(map[Glyph_Key]Glyph_Entry, 256),
	}
	return "", true
}

font_destroy :: proc(fa: ^Font_Atlas) {
	if fa.tex != nil {
		sdl3.DestroyTexture(fa.tex)
	}
	delete(fa.glyphs)
	delete(fa.alpha_buf)
	delete(fa.rgba_buf)
	delete(fa.font_bytes)
	fa^ = {}
}

font_reset_atlas :: proc(fa: ^Font_Atlas) {
	clear(&fa.glyphs)
	fa.cursor_x = ATLAS_PAD
	fa.cursor_y = ATLAS_PAD
	fa.row_h = 0
	fa.atlas_resets += 1
}

font_set_density :: proc(fa: ^Font_Atlas, density: f32) {
	d := density if density > 0 else 1.0
	if math.abs(d - fa.density) > 0.01 {
		fa.density = d
		font_reset_atlas(fa)
	}
}

@(private = "file")
advance_for_rune :: proc(fa: ^Font_Atlas, r: rune, scale: f32, prev_glyph: ^c.int) -> (adv_px: f32, glyph: c.int) {
	glyph = stbtt.FindGlyphIndex(&fa.info, r)
	kern_px: f32 = 0
	if prev_glyph^ >= 0 {
		kern := stbtt.GetGlyphKernAdvance(&fa.info, prev_glyph^, glyph)
		kern_px = f32(kern) * scale
	}
	adv, lsb: c.int
	stbtt.GetGlyphHMetrics(&fa.info, glyph, &adv, &lsb)
	prev_glyph^ = glyph
	return kern_px + f32(adv) * scale, glyph
}

// font_measure_text implements gui.Text_Measure_Proc.
// Uses stb_truetype glyph advances + kerning in logical pixels.
font_measure_text :: proc(user: rawptr, text: string, font_size: f32) -> [2]f32 {
	fa := (^Font_Atlas)(user)
	if fa == nil || len(text) == 0 do return {0, font_size * 1.25}
	scale := stbtt.ScaleForPixelHeight(&fa.info, font_size)
	x: f32 = 0
	prev: c.int = -1
	for r in text {
		dx, _ := advance_for_rune(fa, r, scale, &prev)
		x += dx
	}
	return {x, font_size * 1.25}
}

// font_text_carets implements gui.Text_Carets_Proc.
// Precise per-grapheme caret positions (UAX #29 via packages/text/segment)
// summing stb_truetype advances + inter-grapheme kerning so caret x matches
// font_measure_text and font_draw_text.
font_text_carets :: proc(user: rawptr, text: string, font_size: f32, out: []f32) -> (count: int, ok: bool) {
	fa := (^Font_Atlas)(user)
	if fa == nil || len(out) < 1 do return 0, false
	out[0] = 0
	count = 1
	scale := stbtt.ScaleForPixelHeight(&fa.info, font_size)
	x: f32 = 0
	prev: c.int = -1
	pos := 0
	for pos < len(text) {
		next := segment.grapheme_next(text, pos)
		if count >= len(out) do return count, false
		for r in text[pos:next] {
			dx, _ := advance_for_rune(fa, r, scale, &prev)
			x += dx
		}
		out[count] = x
		count += 1
		pos = next
	}
	return count, true
}

@(private = "file")
font_get_glyph :: proc(fa: ^Font_Atlas, glyph: c.int, font_size: f32) -> (Glyph_Entry, bool) {
	phys_px := font_size * fa.density
	key := Glyph_Key {
		glyph      = glyph,
		phys_px_10 = i32(math.round(phys_px * 10)),
	}
	if entry, found := fa.glyphs[key]; found {
		return entry, true
	}

	phys_scale := stbtt.ScaleForPixelHeight(&fa.info, phys_px)
	x0, y0, x1, y1: c.int
	stbtt.GetGlyphBitmapBox(&fa.info, glyph, phys_scale, phys_scale, &x0, &y0, &x1, &y1)
	w := i32(x1 - x0)
	h := i32(y1 - y0)

	if w <= 0 || h <= 0 {
		entry := Glyph_Entry{has_bitmap = false}
		fa.glyphs[key] = entry
		return entry, true
	}

	if w + 2 * ATLAS_PAD > ATLAS_SIZE || h + 2 * ATLAS_PAD > ATLAS_SIZE {
		return {}, false
	}

	if fa.cursor_x + w + ATLAS_PAD > ATLAS_SIZE {
		fa.cursor_x = ATLAS_PAD
		fa.cursor_y += fa.row_h + ATLAS_PAD
		fa.row_h = 0
	}
	if fa.cursor_y + h + ATLAS_PAD > ATLAS_SIZE {
		font_reset_atlas(fa)
	}

	pixels := int(w * h)
	resize(&fa.alpha_buf, pixels)
	resize(&fa.rgba_buf, pixels * 4)
	stbtt.MakeGlyphBitmap(&fa.info, raw_data(fa.alpha_buf), c.int(w), c.int(h), c.int(w), phys_scale, phys_scale, glyph)

	for i in 0 ..< pixels {
		a := fa.alpha_buf[i]
		base := i * 4
		fa.rgba_buf[base + 0] = 255
		fa.rgba_buf[base + 1] = 255
		fa.rgba_buf[base + 2] = 255
		fa.rgba_buf[base + 3] = a
	}

	dst := sdl3.Rect {
		x = c.int(fa.cursor_x),
		y = c.int(fa.cursor_y),
		w = c.int(w),
		h = c.int(h),
	}
	if !sdl3.UpdateTexture(fa.tex, &dst, raw_data(fa.rgba_buf), c.int(w * 4)) {
		return {}, false
	}

	entry := Glyph_Entry {
		u          = fa.cursor_x,
		v          = fa.cursor_y,
		w          = w,
		h          = h,
		x0         = i32(x0),
		y0         = i32(y0),
		has_bitmap = true,
	}
	fa.cursor_x += w + ATLAS_PAD
	if h > fa.row_h do fa.row_h = h
	fa.glyphs[key] = entry
	return entry, true
}

font_draw_text :: proc(fa: ^Font_Atlas, text: string, x, y, box_h, font_size: f32, r, g, b, a: u8) {
	if len(text) == 0 || fa.tex == nil do return

	_ = sdl3.SetTextureColorMod(fa.tex, r, g, b)
	_ = sdl3.SetTextureAlphaMod(fa.tex, a)

	scale := stbtt.ScaleForPixelHeight(&fa.info, font_size)
	ascent_px := f32(fa.ascent) * scale
	descent_px := f32(fa.descent) * scale
	text_h := ascent_px - descent_px
	baseline_y := y + (box_h - text_h) * 0.5 + ascent_px

	inv_d := 1.0 / fa.density
	pen_x := x
	prev: c.int = -1
	for ch in text {
		glyph := stbtt.FindGlyphIndex(&fa.info, ch)
		if prev >= 0 {
			kern := stbtt.GetGlyphKernAdvance(&fa.info, prev, glyph)
			pen_x += f32(kern) * scale
		}
		if entry, ok := font_get_glyph(fa, glyph, font_size); ok && entry.has_bitmap {
			src := sdl3.FRect {
				x = f32(entry.u),
				y = f32(entry.v),
				w = f32(entry.w),
				h = f32(entry.h),
			}
			dst := sdl3.FRect {
				x = pen_x + f32(entry.x0) * inv_d,
				y = baseline_y + f32(entry.y0) * inv_d,
				w = f32(entry.w) * inv_d,
				h = f32(entry.h) * inv_d,
			}
			_ = sdl3.RenderTexture(fa.ren, fa.tex, &src, &dst)
		}
		adv, lsb: c.int
		stbtt.GetGlyphHMetrics(&fa.info, glyph, &adv, &lsb)
		pen_x += f32(adv) * scale
		prev = glyph
	}
}
