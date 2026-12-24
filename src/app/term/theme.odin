package term

// Term Visual Constants & Color Palette
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:unicode/utf8"
import atlas "../../core/render/atlas"
import render_terminal "../../core/render/terminal"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import client_feat "../../features/session_client"
import vt_palette "../../../packages/vt/palette"

RADIUS_SM:            f32 : ui.RADIUS_SM
RADIUS_MD:            f32 : ui.RADIUS_MD
RADIUS_LG:            f32 : ui.RADIUS_LG

WINDOW_MARGIN:        f32 : 8.0
PANE_GAP:             f32 : 8.0
BORDER_RADIUS:        f32 : 10.0
TAB_BAR_HEIGHT:       f32 : 52.0 // the native unified toolbar, so the traffic lights sit in its middle
AUTO_HIDE_TRIGGER_Y:  f32 : 60.0
TRAFFIC_LIGHTS_END_X: f32 : 79.0 // right edge of the green button, macOS 26 style, unified toolbar (72 before macOS 26)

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
		traffic_clearance   = TRAFFIC_LIGHTS_END_X * s,
		pane_pad_x          = pad_x * s,
		pane_pad_y          = pad_y * s,
		pane_opacity        = pane_opacity,
	}
}

// theme_apply makes `theme` the terminal theme: the renderer draws it
// (ui.terminal_theme, the base palette), and the session client tells the
// core, which answers colour queries with it (docs/PROTOCOL.md V_THEME).
theme_apply :: proc(theme: ui.Terminal_Theme, clients: ^client_feat.Client_Set = nil) {
	ui.terminal_theme = theme
	palette: [16][4]f32
	for c, i in theme.palette do palette[i] = ui.rgb_f32(c)
	render_terminal.set_palette_colors(palette)
	if clients != nil do client_feat.client_set_theme_all(clients, theme_palette(theme))
}

// theme_palette: the chrome's theme as the engine's palette, the one place the
// two meet (packages/ui may import only base: and core:).
theme_palette :: proc(theme: ui.Terminal_Theme) -> vt_palette.Palette {
	return {foreground = theme.foreground, background = theme.background, cursor = theme.cursor, palette = theme.palette}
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
