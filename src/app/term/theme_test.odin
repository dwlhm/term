package term

import "core:testing"
import ui "../../../packages/ui"
import render_terminal "../../core/render/terminal"
import core_terminal "../../core/terminal"
import cell "../../core/terminal/cell"

@test
test_theme_palette_single_source_index_0_is_base :: proc(t: ^testing.T) {
	raw := ui.ANSI_PALETTE_RGB
	testing.expect_value(t, raw[0], [3]u8{30, 30, 46})

	def := ui.ansi_palette_default()
	testing.expect(t, abs(def[0][0] - ui.COLOR_PANE_BG[0]) < 0.005, "index 0 R matches Base")
	testing.expect(t, abs(def[0][1] - ui.COLOR_PANE_BG[1]) < 0.005, "index 0 G matches Base")
	testing.expect(t, abs(def[0][2] - ui.COLOR_PANE_BG[2]) < 0.005, "index 0 B matches Base")

	cfg_pal, has_pal := config_resolve_theme_palette(nil)
	testing.expect(t, !has_pal, "nil config has no palette override")
	testing.expect_value(t, cfg_pal[0], def[0])
}

@test
test_theme_config_palette_recolors_rendered_cells :: proc(t: ^testing.T) {
	defer render_terminal.init_palette_colors()

	cfg := config_default()
	cfg.theme.palette[1] = "#00ff00"
	cfg.theme.palette[4] = "#ff0000"

	pal, has_pal := config_resolve_theme_palette(&cfg)
	testing.expect(t, has_pal, "custom palette must be detected")

	pre := render_terminal.precompute_palette(pal)
	testing.expect(t, pre[1][1] > 0.95 && pre[1][0] < 0.05, "pure precompute maps index 1 to green")
	testing.expect(t, pre[4][0] > 0.95 && pre[4][2] < 0.05, "pure precompute maps index 4 to red")

	theme_apply_palette(pal)
	c := cell.Semantic_Cell{fg = 1, bg = 4}
	fg, bg := render_terminal._terminal_renderer_resolve_colors(c, {}, false, ui.COLOR_PANE_BG, true)
	testing.expect_value(t, fg, pre[1])
	testing.expect_value(t, bg, pre[4])
	testing.expect_value(t, color_from_palette_256(1), pre[1])
}

// A 256-colour index (SGR 38;5 / 48;5 / 58;5) renders as that palette entry,
// not as the base colour its low 4 bits name (xterm ctlseqs: 16-231 cube,
// 232-255 grey ramp).
@test
test_theme_256_colour_indices_render_their_own_colour :: proc(t: ^testing.T) {
	render_terminal.init_palette_colors()
	c := cell.Semantic_Cell{fg = 200, bg = 196}
	fg, bg := render_terminal._terminal_renderer_resolve_colors(c, {}, false, ui.COLOR_PANE_BG, true)
	testing.expect_value(t, fg, render_terminal.palette_color_256(200))
	testing.expect_value(t, bg, render_terminal.palette_color_256(196))

	grey := cell.Semantic_Cell{fg = 244}
	fg, _ = render_terminal._terminal_renderer_resolve_colors(grey, {}, false, ui.COLOR_PANE_BG, true)
	testing.expect_value(t, fg, render_terminal.palette_color_256(244))

	dc := cell.Direct_Color{}
	dc.underline = {mode = .Palette, index = 202}
	testing.expect_value(t, render_terminal._terminal_renderer_underline_rgb(dc, fg), render_terminal.palette_color_256(202))
}

// OSC 10 colours the cells drawn in the default foreground (palette 7, what
// SGR 39 leaves), bold ones too, and nothing an SGR colour picked.
@test
test_theme_osc10_foreground_recolors_default_cells :: proc(t: ^testing.T) {
	render_terminal.init_palette_colors()
	green := [4]f32{0, 1, 0, 1}

	fg, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, ui.COLOR_PANE_BG, true, green)
	testing.expect_value(t, fg, green)
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, style = {.Bold}}, {}, false, ui.COLOR_PANE_BG, true, green)
	testing.expect_value(t, fg, green)

	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 1}, {}, false, ui.COLOR_PANE_BG, true, green)
	testing.expect_value(t, fg, render_terminal.PALETTE_PRECOMPUTED[1])
	direct := cell.Direct_Color{fg = {255, 0, 0}, has_fg = true}
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, flags = {.Has_Direct_Color}}, direct, false, ui.COLOR_PANE_BG, true, green)
	testing.expect_value(t, fg, [4]f32{1, 0, 0, 1})

	// Without OSC 10 the palette draws it, bold brightening to 15 as before.
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, ui.COLOR_PANE_BG, true)
	testing.expect_value(t, fg, render_terminal.PALETTE_PRECOMPUTED[7])
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, style = {.Bold}}, {}, false, ui.COLOR_PANE_BG, true)
	testing.expect_value(t, fg, render_terminal.PALETTE_PRECOMPUTED[15])
}

// DECSCNM (?5) draws the whole screen in reverse video (xterm): the default
// foreground and background swap, the theme's or the ones OSC 10/11 set.
@test
test_theme_decscnm_swaps_default_colours :: proc(t: ^testing.T) {
	render_terminal.init_palette_colors()
	term: core_terminal.Terminal
	core_terminal.terminal_init(&term, 4, 20)
	defer core_terminal.terminal_destroy(&term)
	rgb :: proc(r, g, b: f32) -> [4]f32 { return {r / 255, g / 255, b / 255, 1} }

	fg, bg := render_terminal.terminal_default_colors(&term)
	testing.expect(t, fg == nil && bg == nil, "normal video: the theme's own colours")

	core_terminal.terminal_feed_string(&term, "\x1b[?5h")
	fg, bg = render_terminal.terminal_default_colors(&term)
	testing.expect_value(t, fg.? or_else {}, ui.COLOR_PANE_BG)
	testing.expect_value(t, bg.? or_else {}, render_terminal.PALETTE_PRECOMPUTED[7])
	// A cell in the default foreground is drawn in the background's colour;
	// one an SGR colour picked keeps its colour.
	cell_fg, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, bg.? or_else {}, true, fg)
	testing.expect_value(t, cell_fg, ui.COLOR_PANE_BG)
	cell_fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 1}, {}, false, bg.? or_else {}, true, fg)
	testing.expect_value(t, cell_fg, render_terminal.PALETTE_PRECOMPUTED[1])

	core_terminal.terminal_feed_string(&term, "\x1b]10;#010203\x1b\\\x1b]11;#040506\x1b\\")
	fg, bg = render_terminal.terminal_default_colors(&term)
	testing.expect_value(t, fg.? or_else {}, rgb(4, 5, 6))
	testing.expect_value(t, bg.? or_else {}, rgb(1, 2, 3))

	core_terminal.terminal_feed_string(&term, "\x1b[?5l")
	fg, bg = render_terminal.terminal_default_colors(&term)
	testing.expect_value(t, fg.? or_else {}, rgb(1, 2, 3))
	testing.expect_value(t, bg.? or_else {}, rgb(4, 5, 6))
}

// _theme_drawn_colors feeds `vt` to a fresh 1x8 terminal and resolves the cells
// of row 0 as the renderer does: OSC 10 as the default foreground, OSC 11 (or
// the pane's theme background) as the default background.
@(private = "file")
_theme_drawn_colors :: proc(vt: string) -> (fg, bg: [8][4]f32) {
	tm: core_terminal.Terminal
	core_terminal.terminal_init(&tm, 1, 8)
	defer core_terminal.terminal_destroy(&tm)
	core_terminal.terminal_feed_string(&tm, vt)
	default_fg: Maybe([4]f32)
	if c, ok := core_terminal.terminal_dynamic_color_f32(&tm, .Foreground); ok do default_fg = c
	default_bg := ui.COLOR_PANE_BG
	if c, ok := core_terminal.terminal_dynamic_color_f32(&tm, .Background); ok do default_bg = c
	for col in 0 ..< 8 {
		c := core_terminal.terminal_get_cell(&tm, 0, col)
		dc := core_terminal.terminal_get_direct_color(&tm, 0, col)
		fg[col], bg[col] = render_terminal._terminal_renderer_resolve_colors(c, dc, false, default_bg, true, default_fg)
	}
	return
}

// SGR 37 draws palette 7 (White) and SGR 39 the default foreground; OSC 10
// recolours only the default (xterm ctlseqs: 37 White, 39 default (original);
// OSC 10 sets the VT100 text foreground). Bold 37 brightens to palette 15.
@test
test_theme_sgr_37_draws_white_apart_from_39 :: proc(t: ^testing.T) {
	render_terminal.init_palette_colors()
	white, bright := render_terminal.PALETTE_PRECOMPUTED[7], render_terminal.PALETTE_PRECOMPUTED[15]
	sgr :: "\x1b[37mA\x1b[39mB\x1b[1;37mC\x1b[39mD"

	// Without OSC 10 the default foreground is palette 7 (theme.foreground sets it).
	fg, _ := _theme_drawn_colors(sgr)
	testing.expect_value(t, fg[0], white)
	testing.expect_value(t, fg[1], white)
	testing.expect_value(t, fg[2], bright)

	green := [4]f32{0, 1, 0, 1}
	fg, _ = _theme_drawn_colors("\x1b]10;rgb:00/ff/00\x1b\\" + sgr)
	testing.expect_value(t, fg[0], white)
	testing.expect_value(t, fg[1], green)
	testing.expect_value(t, fg[2], bright)
	testing.expect_value(t, fg[3], green)
}

// SGR 40 draws palette 0 (Black) and SGR 49 the default background: the
// theme's, or OSC 11's (xterm ctlseqs: 40 Black, 49 default (original)). An
// erase keeps whichever the pen has (bce).
@test
test_theme_sgr_40_draws_black_apart_from_49 :: proc(t: ^testing.T) {
	render_terminal.init_palette_colors()
	black := render_terminal.palette_color_256(0)
	sgr :: "\x1b[40mA\x1b[49mB\x1b[40m\x1b[K"

	_, bg := _theme_drawn_colors(sgr)
	testing.expect_value(t, bg[0], black)
	testing.expect_value(t, bg[1], ui.COLOR_PANE_BG)
	testing.expect_value(t, bg[7], black)

	blue := [4]f32{0, 0, 1, 1}
	_, bg = _theme_drawn_colors("\x1b]11;rgb:00/00/ff\x1b\\" + sgr)
	testing.expect_value(t, bg[0], black)
	testing.expect_value(t, bg[1], blue)
	testing.expect_value(t, bg[7], black)
}
