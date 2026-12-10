package term

import "core:testing"
import ui "../../../packages/ui"
import render_terminal "../../core/render/terminal"
import core_terminal "../../../packages/vt"
import cell "../../../packages/vt/cell"
import vt_palette "../../../packages/vt/palette"

// _theme_reset puts the built-in theme back (tests change the live one).
@(private = "file")
_theme_reset :: proc() {
	theme_apply(ui.TERMINAL_THEME_DEFAULT)
}

// One source: the default theme is Catppuccin Mocha, its palette the ANSI
// table, its background Base (the L0 canvas), its foreground Text.
@test
test_theme_single_source_default :: proc(t: ^testing.T) {
	def := ui.TERMINAL_THEME_DEFAULT
	testing.expect_value(t, def.palette, ui.ANSI_PALETTE_RGB)
	testing.expect_value(t, def.background, [3]u8{0x1e, 0x1e, 0x2e})
	testing.expect_value(t, def.foreground, [3]u8{0xcd, 0xd6, 0xf4})
	testing.expect_value(t, def.cursor, [3]u8{0x89, 0xb4, 0xfa})
	testing.expect(t, ui.terminal_theme_is_dark(def), "Mocha is dark")

	theme, changed := config_resolve_terminal_theme(nil)
	testing.expect(t, !changed, "nil config has no override")
	testing.expect_value(t, theme, def)
}

// The chrome's default theme and the engine's default palette are the same
// colours: a session core with no viewer theme answers queries with what
// the viewer would draw.
@test
test_theme_default_matches_engine_palette :: proc(t: ^testing.T) {
	testing.expect_value(t, theme_palette(ui.TERMINAL_THEME_DEFAULT), vt_palette.PALETTE_DEFAULT)
	testing.expect_value(t, vt_palette.palette_is_dark(vt_palette.PALETTE_DEFAULT), ui.terminal_theme_is_dark(ui.TERMINAL_THEME_DEFAULT))
	for i in 0 ..< 256 do testing.expect_value(t, vt_palette.palette_256_rgb(vt_palette.ANSI_DEFAULT, u8(i)), ui.ansi_256_rgb(ui.ANSI_PALETTE_RGB, u8(i)))
}

// A cell in the default colours (SGR 39/49) with no OSC 10/11 is drawn in the
// theme's foreground and background: the same token the core answers OSC
// 10/11 with, not palette 7 or a separate pane colour.
@test
test_theme_default_colours_are_the_theme :: proc(t: ^testing.T) {
	defer _theme_reset()
	_theme_reset()
	tm: core_terminal.Terminal
	core_terminal.terminal_init(&tm, 2, 8)
	defer core_terminal.terminal_destroy(&tm)

	fg, _ := _theme_drawn_colors("A")
	testing.expect_value(t, fg[0], ui.rgb_f32({0xcd, 0xd6, 0xf4}))
	bg := render_terminal._terminal_renderer_resolve_active_bg(&tm, 0, false, {}, true, 1)
	testing.expect_value(t, bg, ui.rgb_f32({0x1e, 0x1e, 0x2e}))

	latte := ui.TERMINAL_THEME_DEFAULT
	latte.foreground, latte.background = {0x4c, 0x4f, 0x69}, {0xef, 0xf1, 0xf5}
	theme_apply(latte)
	fg, _ = _theme_drawn_colors("A")
	testing.expect_value(t, fg[0], ui.rgb_f32(latte.foreground))
	bg = render_terminal._terminal_renderer_resolve_active_bg(&tm, 0, false, {}, true, 1)
	testing.expect_value(t, bg, ui.rgb_f32(latte.background))
}

// config.theme.foreground/background/cursor change the theme's default
// colours, not palette 7, 15 or 0 (SGR 37/97/40 keep the palette's).
@test
test_theme_config_defaults_leave_the_palette :: proc(t: ^testing.T) {
	defer _theme_reset()
	cfg := config_default()
	cfg.theme.foreground = "#112233"
	cfg.theme.background = "#445566"
	cfg.theme.cursor = "#778899"
	theme, changed := config_resolve_terminal_theme(&cfg)
	testing.expect(t, changed, "overrides detected")
	testing.expect_value(t, theme.foreground, [3]u8{0x11, 0x22, 0x33})
	testing.expect_value(t, theme.background, [3]u8{0x44, 0x55, 0x66})
	testing.expect_value(t, theme.cursor, [3]u8{0x77, 0x88, 0x99})
	testing.expect_value(t, theme.palette, ui.ANSI_PALETTE_RGB)

	theme_apply(theme)
	fg, _ := _theme_drawn_colors("\x1b[39mA\x1b[37mB\x1b[97mC")
	testing.expect_value(t, fg[0], ui.rgb_f32({0x11, 0x22, 0x33}))
	testing.expect_value(t, fg[1], render_terminal.PALETTE_PRECOMPUTED[7])
	testing.expect_value(t, fg[2], render_terminal.PALETTE_PRECOMPUTED[15])
	_, bg := _theme_drawn_colors("\x1b[40mA\x1b[49mB")
	testing.expect_value(t, bg[0], render_terminal.PALETTE_PRECOMPUTED[0])
	testing.expect_value(t, bg[1], ui.rgb_f32({0x44, 0x55, 0x66}))
}

@test
test_theme_config_palette_recolors_rendered_cells :: proc(t: ^testing.T) {
	defer _theme_reset()

	cfg := config_default()
	cfg.theme.palette[1] = "#00ff00"
	cfg.theme.palette[4] = "#ff0000"

	theme, changed := config_resolve_terminal_theme(&cfg)
	testing.expect(t, changed, "custom palette must be detected")
	testing.expect_value(t, theme.palette[1], [3]u8{0, 255, 0})
	testing.expect_value(t, theme.palette[4], [3]u8{255, 0, 0})

	theme_apply(theme)
	pre := render_terminal.PALETTE_PRECOMPUTED
	testing.expect(t, pre[1][1] > 0.95 && pre[1][0] < 0.05, "index 1 is green")
	testing.expect(t, pre[4][0] > 0.95 && pre[4][2] < 0.05, "index 4 is red")
	c := cell.Semantic_Cell{fg = 1, bg = 4}
	fg, bg := render_terminal._terminal_renderer_resolve_colors(c, {}, false, render_terminal.theme_default_bg(), true)
	testing.expect_value(t, fg, pre[1])
	testing.expect_value(t, bg, pre[4])
}

// A 256-colour index (SGR 38;5 / 48;5 / 58;5) renders as that palette entry,
// not as the base colour its low 4 bits name (xterm ctlseqs: 16-231 cube,
// 232-255 grey ramp).
@test
test_theme_256_colour_indices_render_their_own_colour :: proc(t: ^testing.T) {
	_theme_reset()
	c := cell.Semantic_Cell{fg = 200, bg = 196}
	fg, bg := render_terminal._terminal_renderer_resolve_colors(c, {}, false, render_terminal.theme_default_bg(), true)
	testing.expect_value(t, fg, render_terminal.palette_color_256(200))
	testing.expect_value(t, bg, render_terminal.palette_color_256(196))
	testing.expect_value(t, bg, ui.rgb_f32({255, 0, 0}))

	grey := cell.Semantic_Cell{fg = 244}
	fg, _ = render_terminal._terminal_renderer_resolve_colors(grey, {}, false, render_terminal.theme_default_bg(), true)
	testing.expect_value(t, fg, render_terminal.palette_color_256(244))

	dc := cell.Direct_Color{}
	dc.underline = {mode = .Palette, index = 202}
	testing.expect_value(t, render_terminal._terminal_renderer_underline_rgb(dc, fg), render_terminal.palette_color_256(202))
}

// OSC 4 entries a program set are drawn for the cells that use them (fg, bg,
// underline, and a bold base colour's bright entry); other entries stay the
// theme's.
@test
test_theme_osc4_entries_are_drawn :: proc(t: ^testing.T) {
	_theme_reset()
	tm: core_terminal.Terminal
	core_terminal.terminal_init(&tm, 1, 8)
	defer core_terminal.terminal_destroy(&tm)
	core_terminal.terminal_feed_string(&tm, "\x1b]4;1;#00ff00;9;#0000ff;200;#123456\x1b\\")
	pal := &tm.colors.palette
	bg := render_terminal.theme_default_bg()

	fg, cbg := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 1, bg = 200}, {}, false, bg, true, nil, pal)
	testing.expect_value(t, fg, ui.rgb_f32({0, 255, 0}))
	testing.expect_value(t, cbg, ui.rgb_f32({0x12, 0x34, 0x56}))
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 1, style = {.Bold}}, {}, false, bg, true, nil, pal)
	testing.expect_value(t, fg, ui.rgb_f32({0, 0, 255}))
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 2}, {}, false, bg, true, nil, pal)
	testing.expect_value(t, fg, render_terminal.PALETTE_PRECOMPUTED[2])

	dc := cell.Direct_Color{}
	dc.underline = {mode = .Palette, index = 200}
	testing.expect_value(t, render_terminal._terminal_renderer_underline_rgb(dc, fg, pal), ui.rgb_f32({0x12, 0x34, 0x56}))

	core_terminal.terminal_feed_string(&tm, "\x1b]104\x1b\\")
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 1}, {}, false, bg, true, nil, pal)
	testing.expect_value(t, fg, render_terminal.PALETTE_PRECOMPUTED[1])
}

// OSC 10 colours the cells drawn in the default foreground (SGR 39), bold
// ones too, and nothing an SGR colour picked.
@test
test_theme_osc10_foreground_recolors_default_cells :: proc(t: ^testing.T) {
	_theme_reset()
	green := [4]f32{0, 1, 0, 1}
	bg := render_terminal.theme_default_bg()

	fg, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, bg, true, green)
	testing.expect_value(t, fg, green)
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, style = {.Bold}}, {}, false, bg, true, green)
	testing.expect_value(t, fg, green)

	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 1}, {}, false, bg, true, green)
	testing.expect_value(t, fg, render_terminal.PALETTE_PRECOMPUTED[1])
	direct := cell.Direct_Color{fg = {255, 0, 0}, has_fg = true}
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, flags = {.Has_Direct_Color}}, direct, false, bg, true, green)
	testing.expect_value(t, fg, [4]f32{1, 0, 0, 1})

	// Without OSC 10 the theme's foreground draws it, bold too (bold
	// brightens only the base colours an SGR picked).
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, bg, true)
	testing.expect_value(t, fg, render_terminal.theme_default_fg())
	fg, _ = render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, style = {.Bold}}, {}, false, bg, true)
	testing.expect_value(t, fg, render_terminal.theme_default_fg())
}

// DECSCNM (?5) draws the whole screen in reverse video (xterm): the default
// foreground and background swap, the theme's or the ones OSC 10/11 set.
@test
test_theme_decscnm_swaps_default_colours :: proc(t: ^testing.T) {
	_theme_reset()
	term: core_terminal.Terminal
	core_terminal.terminal_init(&term, 4, 20)
	defer core_terminal.terminal_destroy(&term)
	rgb :: proc(r, g, b: f32) -> [4]f32 { return {r / 255, g / 255, b / 255, 1} }
	theme_fg, theme_bg := render_terminal.theme_default_fg(), render_terminal.theme_default_bg()

	fg, bg := render_terminal.terminal_default_colors(&term)
	testing.expect(t, fg == nil && bg == nil, "normal video: the theme's own colours")

	core_terminal.terminal_feed_string(&term, "\x1b[?5h")
	fg, bg = render_terminal.terminal_default_colors(&term)
	testing.expect_value(t, fg.? or_else {}, theme_bg)
	testing.expect_value(t, bg.? or_else {}, theme_fg)
	// A cell in the default foreground is drawn in the background's colour;
	// one an SGR colour picked keeps its colour.
	cell_fg, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, bg.? or_else {}, true, fg)
	testing.expect_value(t, cell_fg, theme_bg)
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
// of row 0 as the renderer does: OSC 10 (or the theme's) as the default
// foreground, OSC 11 (or the theme's) as the default background.
@(private = "file")
_theme_drawn_colors :: proc(vt: string) -> (fg, bg: [8][4]f32) {
	tm: core_terminal.Terminal
	core_terminal.terminal_init(&tm, 1, 8)
	defer core_terminal.terminal_destroy(&tm)
	core_terminal.terminal_feed_string(&tm, vt)
	default_fg, _ := render_terminal.terminal_default_colors(&tm)
	default_bg := render_terminal.theme_default_bg()
	if c, ok := core_terminal.terminal_dynamic_color_f32(&tm, .Background); ok do default_bg = c
	for col in 0 ..< 8 {
		c := core_terminal.terminal_get_cell(&tm, 0, col)
		dc := core_terminal.terminal_get_direct_color(&tm, 0, col)
		fg[col], bg[col] = render_terminal._terminal_renderer_resolve_colors(c, dc, false, default_bg, true, default_fg, &tm.colors.palette)
	}
	return
}

// SGR 37 draws palette 7 (White) and SGR 39 the default foreground; OSC 10
// recolours only the default (xterm ctlseqs: 37 White, 39 default (original);
// OSC 10 sets the VT100 text foreground). Bold 37 brightens to palette 15.
@test
test_theme_sgr_37_draws_white_apart_from_39 :: proc(t: ^testing.T) {
	_theme_reset()
	white, bright := render_terminal.PALETTE_PRECOMPUTED[7], render_terminal.PALETTE_PRECOMPUTED[15]
	sgr :: "\x1b[37mA\x1b[39mB\x1b[1;37mC\x1b[39mD"

	// Without OSC 10 the default foreground is the theme's.
	fg, _ := _theme_drawn_colors(sgr)
	testing.expect_value(t, fg[0], white)
	testing.expect_value(t, fg[1], render_terminal.theme_default_fg())
	testing.expect_value(t, fg[2], bright)
	testing.expect_value(t, fg[3], render_terminal.theme_default_fg())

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
	_theme_reset()
	black := render_terminal.palette_color_256(0)
	sgr :: "\x1b[40mA\x1b[49mB\x1b[40m\x1b[K"

	_, bg := _theme_drawn_colors(sgr)
	testing.expect_value(t, bg[0], black)
	testing.expect_value(t, bg[1], render_terminal.theme_default_bg())
	testing.expect_value(t, bg[7], black)

	blue := [4]f32{0, 0, 1, 1}
	_, bg = _theme_drawn_colors("\x1b]11;rgb:00/00/ff\x1b\\" + sgr)
	testing.expect_value(t, bg[0], black)
	testing.expect_value(t, bg[1], blue)
	testing.expect_value(t, bg[7], black)
}
