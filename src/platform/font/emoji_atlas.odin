package platform_font

// Color Emoji Atlas (RGBA8) for the modern terminal shell, backed by
// packages/text/core (HarfBuzz shaping + FreeType color bitmap rasterization
// with zero heap allocations per glyph).
// Platform Font Subsystem (src/platform/font/*).

import "core:mem"
import "core:unicode/utf8"
import contract "../../../packages/composer/backend"
import tc "../../../packages/text/core"

EMOJI_ATLAS_DIM :: 1024

EMOJI_FONT_CANDIDATES := []string{
	"/System/Library/Fonts/Apple Color Emoji.ttc",
	"/System/Library/Fonts/Supplemental/Apple Color Emoji.ttc",
	"/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf",
	"/usr/share/fonts/google-noto-color-emoji/NotoColorEmoji.ttf",
	"/usr/share/fonts/NotoColorEmoji.ttf",
	"assets/fonts/NotoColorEmoji.ttf",
}

Emoji_Glyph :: struct {
	u0, v0, u1, v1: f32,
	width:          f32,
	height:         f32,
}

Emoji_Atlas_Manager :: struct {
	lib:         tc.Library,
	lib_ready:   bool,
	face:        tc.Face,
	has_font:    bool,
	pixel_size:  f32,
	pixels:      []u8, // RGBA8 (DIM * DIM * 4)
	cursor_x:    int,
	cursor_y:    int,
	row_height:  int,
	glyphs:      map[u64]Emoji_Glyph, // keyed by FNV1a hash of cluster runes
	gpu_texture: contract.Gpu_Texture,
	gpu_view:    contract.Gpu_TextureView,
	gpu_dirty:   bool,
}

emoji_atlas_init :: proc(ea: ^Emoji_Atlas_Manager, pixel_size: f32) -> bool {
	if ea == nil do return false
	ea.pixels = make([]u8, EMOJI_ATLAS_DIM * EMOJI_ATLAS_DIM * 4)
	if ea.pixels == nil do return false
	mem.zero_slice(ea.pixels)
	ea.glyphs = make(map[u64]Emoji_Glyph, 64)
	ea.cursor_x = 1
	ea.cursor_y = 1
	ea.row_height = 0
	ea.has_font = false
	ea.lib_ready = false
	ea.face = 0
	ea.pixel_size = pixel_size if pixel_size > 0 else 16.0

	// Emoji_Atlas_Manager caches packed bitmaps in its own RGBA8 atlas + map,
	// so keep text/core's internal cache compact (256 KiB fits a 160x160 BGRA strike).
	emoji_cfg := tc.Config{
		max_faces           = 4,
		glyph_cache_entries = 4,
		glyph_cache_bytes   = 256 * 1024,
		line_glyph_cap      = 32,
		line_caret_cap      = 33,
	}
	if tc.library_init(&ea.lib, emoji_cfg) != .None {
		return true
	}
	ea.lib_ready = true

	for p in EMOJI_FONT_CANDIDATES {
		if path, ok := resolve_font_path(p, context.temp_allocator); ok {
			if face, err := tc.face_load(&ea.lib, path); err == .None {
				ea.face = face
				ea.has_font = true
				break
			}
		}
	}
	return true
}

emoji_atlas_reset :: proc(ea: ^Emoji_Atlas_Manager, pixel_size: f32) -> bool {
	if ea == nil do return false
	mem.zero_slice(ea.pixels)
	clear(&ea.glyphs)
	ea.cursor_x = 1
	ea.cursor_y = 1
	ea.row_height = 0
	if pixel_size > 0 {
		ea.pixel_size = pixel_size
	}
	ea.gpu_dirty = true
	return ea.has_font
}

emoji_atlas_destroy :: proc(ea: ^Emoji_Atlas_Manager) {
	if ea == nil do return
	if ea.lib_ready {
		tc.library_destroy(&ea.lib)
		ea.lib_ready = false
	}
	ea.face = 0
	ea.has_font = false
	delete(ea.glyphs)
	if len(ea.pixels) > 0 {
		delete(ea.pixels)
		ea.pixels = nil
	}
	if rawptr(ea.gpu_view) != nil && contract.destroy_texture_view != nil {
		contract.destroy_texture_view(ea.gpu_view)
		ea.gpu_view = contract.Gpu_TextureView(nil)
	}
	if rawptr(ea.gpu_texture) != nil && contract.destroy_texture != nil {
		contract.destroy_texture(ea.gpu_texture)
		ea.gpu_texture = contract.Gpu_Texture(nil)
	}
}

emoji_atlas_has_codepoint :: proc(ea: ^Emoji_Atlas_Manager, cp: rune) -> bool {
	if ea == nil || !ea.has_font || !ea.lib_ready do return false
	buf, n := utf8.encode_rune(cp)
	if n <= 0 do return false
	line, err := tc.shape_line(&ea.lib, string(buf[:n]), tc.Style{face = ea.face, size_px = ea.pixel_size})
	return err == .None && line.missing_graphemes == 0 && len(line.glyphs) > 0 && line.glyphs[0].glyph_id != 0
}

// emoji_atlas_get rasterizes and packs a single color emoji codepoint.
emoji_atlas_get :: proc(ea: ^Emoji_Atlas_Manager, cp: rune) -> (Emoji_Glyph, bool) {
	runes := [1]rune{cp}
	return emoji_atlas_get_runes(ea, runes[:])
}

// emoji_atlas_get_runes shapes a grapheme cluster (ZWJ emoji, keycap, regional
// indicator pair, VS16) via packages/text/core and packs the resulting color
// bitmap into the RGBA8 atlas, keyed by an FNV1a hash of the cluster runes.
emoji_atlas_get_runes :: proc(ea: ^Emoji_Atlas_Manager, runes: []rune) -> (glyph: Emoji_Glyph, ok: bool) {
	if ea == nil || !ea.has_font || !ea.lib_ready || len(runes) == 0 do return {}, false
	key := _cluster_hash(runes)
	if g, found := ea.glyphs[key]; found do return g, true

	utf8_buf: [256]u8
	utf8_len := 0
	for r in runes {
		encoded, n := utf8.encode_rune(r)
		if n <= 0 || utf8_len + n > len(utf8_buf) do return {}, false
		copy(utf8_buf[utf8_len:], encoded[:n])
		utf8_len += n
	}

	style := tc.Style{face = ea.face, size_px = ea.pixel_size}
	line, shape_err := tc.shape_line(&ea.lib, string(utf8_buf[:utf8_len]), style)
	if shape_err != .None || len(line.glyphs) == 0 || line.glyphs[0].glyph_id == 0 {
		return {}, false
	}

	bmp, raster_err := tc.glyph_raster(&ea.lib, line.glyphs[0], style)
	if raster_err != .None || bmp.width <= 0 || bmp.height <= 0 || bmp.pixels == nil {
		return {}, false
	}
	if bmp.width + 2 > EMOJI_ATLAS_DIM || bmp.height + 2 > EMOJI_ATLAS_DIM {
		return {}, false
	}

	if ea.cursor_x + bmp.width + 1 > EMOJI_ATLAS_DIM {
		ea.cursor_x = 1
		ea.cursor_y += ea.row_height + 1
		ea.row_height = 0
	}
	if ea.cursor_y + bmp.height + 1 > EMOJI_ATLAS_DIM {
		ea.cursor_x = 1
		ea.cursor_y = 1
		ea.row_height = 0
		clear(&ea.glyphs)
		mem.zero_slice(ea.pixels)
	}

	dst_x := ea.cursor_x
	dst_y := ea.cursor_y
	switch bmp.format {
	case .BGRA8_Premultiplied:
		for y in 0 ..< bmp.height {
			src_row := y * bmp.pitch
			for x in 0 ..< bmp.width {
				src := src_row + x * 4
				dst := ((dst_y + y) * EMOJI_ATLAS_DIM + (dst_x + x)) * 4
				ea.pixels[dst + 0] = bmp.pixels[src + 2] // B -> R
				ea.pixels[dst + 1] = bmp.pixels[src + 1] // G
				ea.pixels[dst + 2] = bmp.pixels[src + 0] // R -> B
				ea.pixels[dst + 3] = bmp.pixels[src + 3] // A
			}
		}
	case .Gray8:
		for y in 0 ..< bmp.height {
			src_row := y * bmp.pitch
			for x in 0 ..< bmp.width {
				v := bmp.pixels[src_row + x]
				dst := ((dst_y + y) * EMOJI_ATLAS_DIM + (dst_x + x)) * 4
				ea.pixels[dst + 0] = v
				ea.pixels[dst + 1] = v
				ea.pixels[dst + 2] = v
				ea.pixels[dst + 3] = v
			}
		}
	}

	glyph = Emoji_Glyph{
		u0     = f32(dst_x) / f32(EMOJI_ATLAS_DIM),
		v0     = f32(dst_y) / f32(EMOJI_ATLAS_DIM),
		u1     = f32(dst_x + bmp.width) / f32(EMOJI_ATLAS_DIM),
		v1     = f32(dst_y + bmp.height) / f32(EMOJI_ATLAS_DIM),
		width  = f32(bmp.width),
		height = f32(bmp.height),
	}
	ea.glyphs[key] = glyph
	ea.cursor_x += bmp.width + 1
	ea.row_height = max(ea.row_height, bmp.height)
	ea.gpu_dirty = true
	return glyph, true
}

emoji_atlas_upload :: proc(ea: ^Emoji_Atlas_Manager, device: contract.Gpu_Device, queue: contract.Gpu_Queue) -> bool {
	if ea == nil do return false
	if !ea.gpu_dirty && rawptr(ea.gpu_texture) != nil do return true

	if rawptr(ea.gpu_texture) == nil {
		usage := contract.Gpu_Texture_Usage.Copy_Dst | contract.Gpu_Texture_Usage.Texture_Binding
		ea.gpu_texture = contract.create_texture(device, EMOJI_ATLAS_DIM, EMOJI_ATLAS_DIM, .RGBA8_Unorm, usage)
		if rawptr(ea.gpu_texture) == nil do return false
		ea.gpu_view = contract.create_texture_view(ea.gpu_texture)
		if rawptr(ea.gpu_view) == nil do return false
	}

	if contract.write_texture != nil && len(ea.pixels) > 0 {
		contract.write_texture(queue, ea.gpu_texture, ea.pixels, EMOJI_ATLAS_DIM, EMOJI_ATLAS_DIM)
		ea.gpu_dirty = false
		return true
	}
	return false
}
