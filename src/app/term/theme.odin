package term

// Term Visual Constants & Color Palette
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:unicode/utf8"
import atlas "../../core/render/atlas"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"

RADIUS_SM:            f32 : ui.RADIUS_SM
RADIUS_MD:            f32 : ui.RADIUS_MD
RADIUS_LG:            f32 : ui.RADIUS_LG

WINDOW_MARGIN:        f32 : 8.0
PANE_GAP:             f32 : 8.0
BORDER_RADIUS:        f32 : RADIUS_LG
TAB_BAR_HEIGHT:       f32 : 40.0
AUTO_HIDE_TRIGGER_Y:  f32 : 48.0

DEFAULT_CELL_WIDTH:   f32 : 9.5
DEFAULT_CELL_HEIGHT:  f32 : 21.5

// 3-Tier Chrome UI Typography Scale (single source in packages/ui/theme.odin)
FONT_CHROME_TITLE:    f32 : ui.FONT_CHROME_TITLE
FONT_CHROME_BODY:     f32 : ui.FONT_CHROME_BODY
FONT_CHROME_META:     f32 : ui.FONT_CHROME_META

Visual_Metrics :: struct {
	scale:               f32,
	cell_w:              f32,
	cell_h:              f32,
	ui_cell_w:           f32,
	ui_cell_h:           f32,
	ui_atlas:            ^atlas.Atlas,
	window_margin:       f32,
	pane_gap:            f32,
	border_radius:       f32,
	tab_bar_height:      f32,
	auto_hide_trigger_y: f32,
	traffic_clearance:   f32,
	pane_pad_x:          f32,
	pane_pad_y:          f32,
	pane_opacity:        f32,
}

visual_metrics_make :: proc(scale: f32 = 1.0, pad_x: f32 = DEFAULT_PANE_PAD_X, pad_y: f32 = DEFAULT_PANE_PAD_Y, pane_opacity: f32 = 0.45) -> Visual_Metrics {
	s := max(1.0, scale)
	return Visual_Metrics{
		scale               = s,
		cell_w              = DEFAULT_CELL_WIDTH * s,
		cell_h              = DEFAULT_CELL_HEIGHT * s,
		window_margin       = WINDOW_MARGIN * s,
		pane_gap            = PANE_GAP * s,
		border_radius       = BORDER_RADIUS * s,
		tab_bar_height      = TAB_BAR_HEIGHT * s,
		auto_hide_trigger_y = AUTO_HIDE_TRIGGER_Y * s,
		traffic_clearance   = 78.0 * s,
		pane_pad_x          = pad_x * s,
		pane_pad_y          = pad_y * s,
		pane_opacity        = pane_opacity,
	}
}

// Catppuccin Mocha 16-Color ANSI Palette
PALETTE_COLORS := [16][4]f32{
	{0.271, 0.278, 0.353, 1.0}, // 0: Black / Surface1 (#45475a)
	{0.953, 0.545, 0.659, 1.0}, // 1: Red (#f38ba8)
	{0.651, 0.890, 0.631, 1.0}, // 2: Green (#a6e3a1)
	{0.976, 0.886, 0.686, 1.0}, // 3: Yellow (#f9e2af)
	{0.537, 0.706, 0.980, 1.0}, // 4: Blue (#89b4fa)
	{0.796, 0.651, 0.969, 1.0}, // 5: Magenta / Mauve (#cba6f7)
	{0.580, 0.886, 0.835, 1.0}, // 6: Cyan / Teal (#94e2d5)
	{0.729, 0.761, 0.871, 1.0}, // 7: Light Gray / Subtext1 (#bac2de)
	{0.345, 0.357, 0.439, 1.0}, // 8: Dark Gray / Surface2 (#585b70)
	{0.953, 0.545, 0.659, 1.0}, // 9: Bright Red (#f38ba8)
	{0.651, 0.890, 0.631, 1.0}, // 10: Bright Green (#a6e3a1)
	{0.976, 0.886, 0.686, 1.0}, // 11: Bright Yellow (#f9e2af)
	{0.537, 0.706, 0.980, 1.0}, // 12: Bright Blue (#89b4fa)
	{0.796, 0.651, 0.969, 1.0}, // 13: Bright Magenta (#cba6f7)
	{0.580, 0.886, 0.835, 1.0}, // 14: Bright Cyan (#94e2d5)
	{0.804, 0.839, 0.957, 1.0}, // 15: Bright White / Text (#cdd6f4)
}

theme_apply_palette :: proc(palette: [16][4]f32) {
	PALETTE_COLORS = palette
}

color_from_palette_256 :: proc(idx: u8) -> [4]f32 {
	if idx < 16 {
		return PALETTE_COLORS[idx]
	}

	if idx < 232 {
		// 6x6x6 RGB color cube (indices 16..231)
		c := idx - 16
		b_val := c % 6
		g_val := (c / 6) % 6
		r_val := c / 36

		r := f32(r_val == 0 ? 0 : r_val * 40 + 55) / 255.0
		g := f32(g_val == 0 ? 0 : g_val * 40 + 55) / 255.0
		b := f32(b_val == 0 ? 0 : b_val * 40 + 55) / 255.0
		return {r, g, b, 1.0}
	}

	// 24-step grayscale ramp (indices 232..255)
	gray := f32((idx - 232) * 10 + 8) / 255.0
	return {gray, gray, gray, 1.0}
}

// Background & Card Colors (Catppuccin Mocha)
COLOR_WINDOW_BG       := [4]f32{0.067, 0.067, 0.106, 1.0} // Crust (#11111b)
COLOR_PANE_BG         := [4]f32{0.118, 0.118, 0.180, 1.0} // Base (#1e1e2e)
COLOR_PANE_BORDER     := [4]f32{0.000, 0.000, 0.000, 0.0} // Borderless
COLOR_PANE_FOCUS      := [4]f32{0.537, 0.706, 0.980, 0.0} // Borderless

// Tab Colors (Catppuccin Mocha segmented tabs, zero borders)
COLOR_TAB_INACTIVE_BG     := [4]f32{0.000, 0.000, 0.000, 0.00} // Transparent idle (single active capsule, never "dua kotak terpisah")
COLOR_TAB_HOVER_BG        := [4]f32{0.271, 0.278, 0.353, 0.50} // Surface1 (#45475a) hover
COLOR_TAB_ACTIVE_BG       := [4]f32{0.192, 0.196, 0.267, 1.00} // Surface0 (#313244) solid capsule
COLOR_TAB_ACTIVE_LINE     := [4]f32{0.537, 0.706, 0.980, 0.95} // Blue (#89b4fa)
COLOR_TAB_ACTIVE_BORDER   := [4]f32{0.000, 0.000, 0.000, 0.00} // Zero border
COLOR_TAB_INACTIVE_BORDER := [4]f32{0.000, 0.000, 0.000, 0.00} // Zero border
COLOR_TAB_TEXT_ACTIVE     := [4]f32{0.920, 0.940, 0.990, 1.00} // Text (#cdd6f4)
COLOR_TAB_TEXT_HOVER      := [4]f32{0.804, 0.839, 0.957, 1.00} // Subtext0 / Text
COLOR_TAB_TEXT_INACT      := [4]f32{0.680, 0.710, 0.800, 0.88} // Subtext0, crisp and legible

// Cursor & Selection Colors
COLOR_CURSOR_BLOCK    := [4]f32{0.537, 0.706, 0.980, 0.85} // Blue
COLOR_SELECTION_BG    := [4]f32{0.345, 0.357, 0.439, 0.45} // Surface2

// Hyperlink hover highlight colors (theme tokens; overridable via config.json
// under the "theme" object).
COLOR_HYPERLINK_OPENABLE_BG := [4]f32{0.141, 0.322, 0.220, 1.0}
COLOR_HYPERLINK_BLOCKED_BG  := [4]f32{0.380, 0.161, 0.149, 1.0}

// Chrome surface tokens (modals, palettes, pills). Pure surface elevation and
// soft ambient shadows, zero border strokes.
COLOR_CHROME_BACKDROP      := [4]f32{0.000, 0.000, 0.000, 0.35}
COLOR_CHROME_SURFACE       := [4]f32{0.094, 0.094, 0.145, 0.96} // Mantle (#181825)
COLOR_CHROME_RAISED        := [4]f32{0.192, 0.196, 0.267, 1.00} // Surface0 (#313244)
COLOR_CHROME_HOVER         := [4]f32{0.271, 0.278, 0.353, 0.50} // Surface1 (#45475a)
COLOR_CHROME_BORDER        := [4]f32{0.000, 0.000, 0.000, 0.00} // Zero border
COLOR_CHROME_SHADOW        := [4]f32{0.000, 0.000, 0.000, 0.35}
COLOR_CHROME_TEXT          := [4]f32{0.804, 0.839, 0.957, 1.00} // Text (#cdd6f4)
COLOR_CHROME_TEXT_MUTED    := [4]f32{0.651, 0.678, 0.784, 1.00} // Subtext0 (#a6adc8)
COLOR_CHROME_TEXT_FAINT    := [4]f32{0.424, 0.439, 0.525, 1.00} // Overlay0 (#6c7086)
COLOR_CHROME_ACCENT        := [4]f32{0.537, 0.706, 0.980, 1.00} // Blue (#89b4fa)
COLOR_CHROME_ACCENT_SOFT   := [4]f32{0.537, 0.706, 0.980, 0.16}
COLOR_CHROME_SUCCESS       := [4]f32{0.651, 0.890, 0.631, 1.00} // Green (#a6e3a1)
COLOR_CHROME_WARNING       := [4]f32{0.976, 0.886, 0.686, 1.00} // Yellow (#f9e2af)
COLOR_CHROME_DANGER        := [4]f32{0.953, 0.545, 0.659, 1.00} // Red (#f38ba8)
COLOR_CHROME_KEYCAP_BG     := [4]f32{0.192, 0.196, 0.267, 0.80} // Surface0
COLOR_CHROME_KEYCAP_BORDER := [4]f32{0.000, 0.000, 0.000, 0.00} // Zero border

// chrome_with_alpha scales a token's alpha (fade animations).
chrome_with_alpha :: #force_inline proc "contextless" (c: [4]f32, a: f32) -> [4]f32 {
	return {c[0], c[1], c[2], c[3] * a}
}

// chrome_text_advance is the fallback per-rune advance of chrome text drawn at height
// text_h when no proportional UI atlas is bound.
chrome_text_advance :: proc(m: Visual_Metrics, text_h: f32) -> f32 {
	if m.cell_h <= 0 do return text_h * 0.5
	return text_h * m.cell_w / m.cell_h
}

@(private = "file")
_chrome_glyph_advance :: #force_inline proc(m: Visual_Metrics, ch: rune, font_h: f32) -> f32 {
	if m.ui_atlas != nil && m.ui_cell_h > 0 {
		scale := font_h / m.ui_cell_h
		if slot, ok := atlas.atlas_lookup_pinned_slot(ch); ok && m.ui_atlas.slots[slot].valid {
			return max(m.ui_atlas.slots[slot].advance * scale, 1.0)
		}
		return max(m.ui_cell_w * scale, 1.0)
	}
	return chrome_text_advance(m, font_h)
}

// chrome_text_width is the drawn width of text at height text_h (using proportional
// Geist Sans glyph advances when ui_atlas is bound).
chrome_text_width :: proc(m: Visual_Metrics, text: string, text_h: f32) -> f32 {
	total: f32 = 0.0
	for ch in text {
		total += _chrome_glyph_advance(m, ch, text_h)
	}
	return total
}

@(private = "file")
_chrome_text_measure_proc :: proc(ctx: rawptr, text: string, height: f32) -> f32 {
	if ctx == nil do return f32(len(text)) * height * 0.52
	return chrome_text_width((^Visual_Metrics)(ctx)^, text, height)
}

metrics_text_measure :: proc(m: ^Visual_Metrics) -> comp.Text_Measure {
	return comp.Text_Measure{ctx = m, width = _chrome_text_measure_proc}
}

// chrome_text_byte_index_at_x returns byte offset in text nearest to target_x,
// matching chrome_text_width glyph advances.
chrome_text_byte_index_at_x :: proc(m: Visual_Metrics, text: string, target_x, font_h: f32) -> int {
	if target_x <= 0 || len(text) == 0 do return 0
	current_x: f32 = 0.0
	offset := 0
	for offset < len(text) {
		ch, size := utf8.decode_rune_in_string(text[offset:])
		if size <= 0 do break
		adv := _chrome_glyph_advance(m, ch, font_h)
		if target_x < current_x + adv * 0.5 {
			return offset
		}
		current_x += adv
		offset += size
	}
	return len(text)
}

// chrome_text_slice_for_viewport returns UTF-8 substring visible inside avail_w window
// when horizontally scrolled by scroll_x.
chrome_text_slice_for_viewport :: proc(m: Visual_Metrics, text: string, scroll_x, avail_w, font_h: f32) -> (sub: string, draw_offset_x: f32) {
	if avail_w <= 0 || len(text) == 0 do return "", 0.0
	start_byte := -1
	end_byte := 0
	first_glyph_x: f32 = 0.0
	current_x: f32 = 0.0
	offset := 0
	for offset < len(text) {
		ch, size := utf8.decode_rune_in_string(text[offset:])
		if size <= 0 do break
		adv := _chrome_glyph_advance(m, ch, font_h)
		glyph_right := current_x + adv
		if glyph_right > scroll_x && current_x < scroll_x + avail_w {
			if start_byte < 0 {
				start_byte = offset
				first_glyph_x = current_x
			}
			end_byte = offset + size
		} else if current_x >= scroll_x + avail_w {
			break
		}
		current_x += adv
		offset += size
	}
	if start_byte < 0 do return "", 0.0
	return text[start_byte:end_byte], first_glyph_x - scroll_x
}
