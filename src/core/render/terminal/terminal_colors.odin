package render_terminal

// Terminal Palette, Direct Color, Selection & Hyperlink Highlight Resolution.

import "core:math"
import ui "../../theme"
import core_terminal "../../../../packages/vt"
import cell "../../../../packages/vt/cell"
import extension "../../../../packages/vt/extension"

COLOR_WORDS_PER_CELL :: 3 // fg ARGB, bg ARGB, underline ARGB (0 = use fg)
COLOR_BYTES_PER_CELL :: COLOR_WORDS_PER_CELL * size_of(u32)

PALETTE_PRECOMPUTED: [16][4]f32

// Hyperlink_Highlight marks the contiguous OSC 8 run under the pointer.
// `row` is a logical grid row and the column range is inclusive.
Hyperlink_Highlight :: struct {
	active:    bool,
	row:       int,
	col_start: int,
	col_end:   int,
	blocked:   bool,
}

HOVER_OPENABLE_BG :: ui.COLOR_HYPERLINK_OPENABLE_BG
HOVER_BLOCKED_BG  :: ui.COLOR_HYPERLINK_BLOCKED_BG

COLOR_CURSOR_BLOCK_DEFAULT: [4]f32 : {0.28, 0.68, 1.00, 0.90}
COLOR_CURSOR_TEXT_DEFAULT:  [4]f32 : {0.08, 0.09, 0.12, 1.00}

rgb_to_r5g6b5 :: #force_inline proc "contextless" (r, g, b: u8) -> u16 {
	r5 := (u16(r) * 31 + 127) / 255
	g6 := (u16(g) * 63 + 127) / 255
	b5 := (u16(b) * 31 + 127) / 255
	return (r5 << 11) | (g6 << 5) | b5
}

unpack_r5g6b5 :: #force_inline proc "contextless" (packed: u16) -> [4]f32 {
	r := math.round(f32((packed >> 11) & 0x1F) / 31.0 * 255.0) / 255.0
	g := math.round(f32((packed >> 5) & 0x3F) / 63.0 * 255.0) / 255.0
	b := math.round(f32(packed & 0x1F) / 31.0 * 255.0) / 255.0
	return {r, g, b, 1.0}
}

precompute_palette :: proc "contextless" (palette: [16][4]f32) -> (out: [16][4]f32) {
	for i in 0..<16 {
		r := u8(clamp(math.round(palette[i][0] * 255.0), 0.0, 255.0))
		g := u8(clamp(math.round(palette[i][1] * 255.0), 0.0, 255.0))
		b := u8(clamp(math.round(palette[i][2] * 255.0), 0.0, 255.0))
		out[i] = unpack_r5g6b5(rgb_to_r5g6b5(r, g, b))
	}
	return out
}

set_palette_colors :: proc(palette: [16][4]f32) {
	PALETTE_PRECOMPUTED = precompute_palette(palette)
}

// init_palette_colors syncs PALETTE_PRECOMPUTED from the active terminal_theme
// so initializing a new pane renderer (new tab / split) never resets a Light or
// custom theme back to Dark Catppuccin Mocha.
init_palette_colors :: proc() {
	palette: [16][4]f32
	for c, i in ui.terminal_theme.palette do palette[i] = ui.rgb_f32(c)
	set_palette_colors(palette)
}

// palette_color_256: palette entry idx as drawn: the one a program set with
// OSC 4 (`program`, the Terminal's), else the theme's.
palette_color_256 :: proc "contextless" (idx: u8, program: ^extension.Palette_Colors = nil) -> [4]f32 {
	if program != nil && extension.palette_is_set(program, idx) do return ui.rgb_f32(program.rgb[idx])
	if idx < 16 do return PALETTE_PRECOMPUTED[idx]
	return ui.rgb_f32(ui.ansi_256_rgb(ui.terminal_theme.palette, idx))
}

// theme_default_fg, theme_default_bg: the theme's default foreground and
// background (ui.terminal_theme), drawn where no program set its own.
theme_default_fg :: proc "contextless" () -> [4]f32 { return ui.rgb_f32(ui.terminal_theme.foreground) }
theme_default_bg :: proc "contextless" () -> [4]f32 { return ui.rgb_f32(ui.terminal_theme.background) }

// terminal_default_colors: the colours a cell left in the default
// foreground and background is drawn in, nil where the theme's own apply
// (OSC 10 and 11 unset). DECSCNM (?5) swaps the two, as xterm reverses the
// whole screen, so both are then set from the theme's where unset.
terminal_default_colors :: proc(term: ^core_terminal.Terminal) -> (fg, bg: Maybe([4]f32)) {
	if c, ok := core_terminal.terminal_dynamic_color_f32(term, .Foreground); ok do fg = c
	if c, ok := core_terminal.terminal_dynamic_color_f32(term, .Background); ok do bg = c
	if !core_terminal.terminal_reverse_video(term) do return
	return bg.? or_else theme_default_bg(), fg.? or_else theme_default_fg()
}

theme_selection_fg :: proc "contextless" () -> [4]f32 { return ui.chrome_palette().selection_fg }
theme_selection_bg :: proc "contextless" () -> [4]f32 { return ui.chrome_palette().selection_bg }
theme_search_match_fg :: proc "contextless" () -> [4]f32 { return ui.chrome_palette().search_match_fg }
theme_search_match_bg :: proc "contextless" () -> [4]f32 { return ui.chrome_palette().search_match_bg }

_terminal_renderer_resolve_active_bg :: proc(
	term: ^core_terminal.Terminal,
	scroll_offset: int,
	has_custom_bg: bool,
	custom_bg: [4]f32,
	is_focused: bool,
	pane_opacity: f32,
) -> [4]f32 {
	eff_opacity := clamp(pane_opacity, 0.0, 1.0)
	active_bg := ui.rgb_f32(ui.terminal_theme.background, eff_opacity)
	if has_custom_bg {
		active_bg = {custom_bg[0], custom_bg[1], custom_bg[2], custom_bg[3] * eff_opacity}
	} else if dc, pal, ok := core_terminal.terminal_sample_bg(term, scroll_offset); ok {
		if dc.has_bg {
			active_bg = {f32(dc.bg[0]) / 255.0, f32(dc.bg[1]) / 255.0, f32(dc.bg[2]) / 255.0, eff_opacity}
		} else {
			p_col := palette_color_256(pal, &term.colors.palette)
			active_bg = {p_col[0], p_col[1], p_col[2], eff_opacity}
		}
	}
	if !is_focused {
		luma := 0.2126 * active_bg[0] + 0.7152 * active_bg[1] + 0.0722 * active_bg[2]
		if luma < 0.4 {
			active_bg = {active_bg[0] * 0.70, active_bg[1] * 0.70, active_bg[2] * 0.70, eff_opacity}
		} else {
			active_bg = {active_bg[0] * 0.94, active_bg[1] * 0.94, active_bg[2] * 0.95, eff_opacity}
		}
	}
	return active_bg
}

SELECTION_DEFAULT_FG :: [4]f32{1.0, 1.0, 1.0, 1.0}
SELECTION_DEFAULT_BG :: [4]f32{0.23, 0.39, 0.70, 0.60}
// High-contrast search match highlight (Catppuccin Mocha Crust on Yellow, 9b FocusFind).
SEARCH_MATCH_FG      :: [4]f32{0.067, 0.067, 0.106, 1.0} // #11111b
SEARCH_MATCH_BG      :: [4]f32{0.976, 0.886, 0.686, 1.0} // #f9e2af

_terminal_renderer_resolve_colors :: #force_inline proc(
	cell_val: cell.Semantic_Cell,
	dc: cell.Direct_Color,
	is_selected: bool,
	default_bg: [4]f32,
	is_focused: bool = true,
	default_fg: Maybe([4]f32) = nil, // the OSC 10 foreground, nil = the theme's
	palette: ^extension.Palette_Colors = nil, // the OSC 4 entries a program set
	sel_fg: [4]f32 = SELECTION_DEFAULT_FG,
	sel_bg: [4]f32 = SELECTION_DEFAULT_BG,
) -> (fg, bg: [4]f32) {
	has_direct_fg := .Has_Direct_Color in cell_val.flags && dc.has_fg
	has_direct_bg := .Has_Direct_Color in cell_val.flags && dc.has_bg
	// The default foreground (SGR 39) is OSC 10's or the theme's, never
	// palette 7 (SGR 37).
	is_default_fg := !has_direct_fg && cell.cell_fg_is_default(cell_val)
	has_palette_bg := !cell.cell_bg_is_default(cell_val)

	fg = {f32(dc.fg[0]) / 255.0, f32(dc.fg[1]) / 255.0, f32(dc.fg[2]) / 255.0, 1.0} if has_direct_fg else palette_color_256(cell_val.fg, palette)
	if is_default_fg do fg = default_fg.? or_else theme_default_fg()
	bg = {f32(dc.bg[0]) / 255.0, f32(dc.bg[1]) / 255.0, f32(dc.bg[2]) / 255.0, 1.0} if has_direct_bg else (palette_color_256(cell_val.bg, palette) if has_palette_bg else default_bg)

	// Bold brightens the 8 base colours an SGR picked, not the default.
	if .Bold in cell_val.style && cell_val.fg < 8 && !has_direct_fg && !is_default_fg {
		fg = palette_color_256((cell_val.fg + 8) & 15, palette)
	}
	if .Dim in cell_val.style {
		fg[0] = fg[0] * 0.60 + bg[0] * 0.40
		fg[1] = fg[1] * 0.60 + bg[1] * 0.40
		fg[2] = fg[2] * 0.60 + bg[2] * 0.40
	}
	if .Invert in cell_val.style {
		fg, bg = bg, fg
	}
	if is_selected {
		fg = sel_fg
		bg = sel_bg
	} else if !is_focused {
		fg[0] = fg[0] * 0.55 + default_bg[0] * 0.45
		fg[1] = fg[1] * 0.55 + default_bg[1] * 0.45
		fg[2] = fg[2] * 0.55 + default_bg[2] * 0.45
		fg[3] = 1.0

		if has_direct_bg || has_palette_bg {
			bg[0] = bg[0] * 0.70 + default_bg[0] * 0.30
			bg[1] = bg[1] * 0.70 + default_bg[1] * 0.30
			bg[2] = bg[2] * 0.70 + default_bg[2] * 0.30
			bg[3] = 1.0
		}
	}
	return fg, bg
}

// _terminal_renderer_underline_rgb resolves the stored SGR 58 colour, falling
// back to the cell's foreground for the default pen colour (SGR 59).
_terminal_renderer_underline_rgb :: #force_inline proc(
	dc: cell.Direct_Color,
	fg: [4]f32,
	palette: ^extension.Palette_Colors = nil,
) -> [4]f32 {
	switch dc.underline.mode {
	case .Rgb:
		return {f32(dc.underline.rgb[0]) / 255.0, f32(dc.underline.rgb[1]) / 255.0, f32(dc.underline.rgb[2]) / 255.0, fg[3]}
	case .Palette:
		return palette_color_256(dc.underline.index, palette)
	case .Default:
	}
	return fg
}

_terminal_renderer_is_cell_selected :: #force_inline proc "contextless" (
	logical_r, c: int,
	selection_active: bool,
	sel_r_start, sel_c_start, sel_r_end, sel_c_end: int,
) -> bool {
	if !selection_active do return false
	sr, sc, er, ec := sel_r_start, sel_c_start, sel_r_end, sel_c_end
	if sr > er || (sr == er && sc > ec) {
		sr, er = er, sr
		sc, ec = ec, sc
	}
	if logical_r < sr || logical_r > er do return false
	if sr == er && sc >= 0 && ec >= 0 {
		return c >= sc && c <= ec
	}
	if logical_r == sr && sc >= 0 do return c >= sc
	if logical_r == er && ec >= 0 do return c <= ec
	return true
}

_terminal_renderer_is_cell_hovered :: #force_inline proc "contextless" (
	logical_r, c: int,
	hover: Hyperlink_Highlight,
) -> bool {
	if !hover.active || logical_r != hover.row do return false
	return c >= hover.col_start && c <= hover.col_end
}
