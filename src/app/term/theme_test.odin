package term

import "core:testing"
import gui "../../../packages/gui"
import ui "../../core/theme"
import render_terminal "../../core/render/terminal"
import tabs_feat "../../features/tabs"
import core_terminal "../../../packages/vt"
import cell "../../../packages/vt/cell"
import vt_palette "../../../packages/vt/palette"

// _theme_reset puts the built-in theme back (tests change the live one).
@(private = "file")
_theme_reset :: proc() {
	theme_apply(ui.TERMINAL_THEME_DEFAULT)
}

// One source: the default theme is Flexoki Dark, its palette the ANSI table,
// its background black (the L0 canvas), its foreground and cursor base-200.
@test
test_theme_single_source_default :: proc(t: ^testing.T) {
	def := ui.TERMINAL_THEME_DEFAULT
	testing.expect_value(t, def.palette, ui.ANSI_PALETTE_RGB)
	testing.expect_value(t, def.background, [3]u8{0x10, 0x0f, 0x0f})
	testing.expect_value(t, def.foreground, [3]u8{0xce, 0xcd, 0xc3})
	testing.expect_value(t, def.cursor, [3]u8{0xce, 0xcd, 0xc3})
	testing.expect(t, ui.terminal_theme_is_dark(def), "Flexoki Dark is dark")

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
	testing.expect_value(t, fg[0], ui.rgb_f32({0xce, 0xcd, 0xc3}))
	bg := render_terminal._terminal_renderer_resolve_active_bg(&tm, 0, false, {}, true, 1)
	testing.expect_value(t, bg, ui.rgb_f32({0x10, 0x0f, 0x0f}))

	light := ui.TERMINAL_THEME_DEFAULT
	light.foreground, light.background = {0x4c, 0x4f, 0x69}, {0xef, 0xf1, 0xf5}
	theme_apply(light)
	fg, _ = _theme_drawn_colors("A")
	testing.expect_value(t, fg[0], ui.rgb_f32(light.foreground))
	bg = render_terminal._terminal_renderer_resolve_active_bg(&tm, 0, false, {}, true, 1)
	testing.expect_value(t, bg, ui.rgb_f32(light.background))
}

// config.theme.foreground/background/cursor change the theme's default
// colours, not palette 7, 15 or 0 (SGR 37/97/40 keep the palette's).
@test
test_theme_config_defaults_leave_the_palette :: proc(t: ^testing.T) {
	defer _theme_reset()
	cfg: App_Config
	config_init_default(&cfg)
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

	cfg: App_Config
	config_init_default(&cfg)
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

// Reverse video (SGR 7) draws the text in the background's colour, and opaque:
// a popup's background has alpha 0 (its card is drawn by the gui) and a
// translucent pane's less than 1, neither of which may fade the text.
@test
test_theme_inverse_text_is_opaque_on_any_background :: proc(t: ^testing.T) {
	_theme_reset()
	theme_fg, theme_bg := render_terminal.theme_default_fg(), render_terminal.theme_default_bg()
	c := cell.Semantic_Cell{fg = 7, style = {.Invert}}
	for alpha in ([3]f32{0, 0.45, 1}) {
		pane_bg := theme_bg
		pane_bg[3] = alpha
		fg, bg := render_terminal._terminal_renderer_resolve_colors(c, {}, false, pane_bg, true, theme_fg)
		testing.expect_value(t, fg, theme_bg)
		testing.expect_value(t, bg, theme_fg)
	}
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

// Both the Dark and the Light (Flexoki) palettes must satisfy
// WCAG 2.x AA contrast: >= 4.5:1 for text & semantic status labels, >= 3.0:1 for
// faint/placeholder UI tokens.
@test
test_theme_wcag_contrast_dark_and_light :: proc(t: ^testing.T) {
	rgb_u32 :: proc(rgb: [3]u8) -> u32 {
		return (u32(rgb[0]) << 24) | (u32(rgb[1]) << 16) | (u32(rgb[2]) << 8) | 0xFF
	}
	for scheme in ([2]ui.Color_Scheme{.Dark, .Light}) {
		p := ui.chrome_palette_for(scheme)
		tt := ui.terminal_theme_for(scheme)

		term_ratio := ui.color_contrast_ratio(rgb_u32(tt.foreground), rgb_u32(tt.background))
		testing.expectf(t, term_ratio >= 7.0, "%v terminal fg/bg contrast %.2f < 7.0", scheme, term_ratio)

		for bg in ([2]u32{p.canvas_bg, p.surface}) {
			testing.expectf(t, ui.color_contrast_ratio(p.text, bg) >= 7.0, "%v text contrast too low", scheme)
			testing.expectf(t, ui.color_contrast_ratio(p.text_soft, bg) >= 4.5, "%v text_soft contrast too low", scheme)
			testing.expectf(t, ui.color_contrast_ratio(p.text_muted, bg) >= 4.5, "%v text_muted contrast too low", scheme)
		}
		testing.expectf(t, ui.color_contrast_ratio(p.text_faint, p.canvas_bg) >= 3.0, "%v text_faint on canvas_bg contrast too low", scheme)
		if scheme == .Light {
			testing.expectf(t, ui.color_contrast_ratio(p.text_faint, p.surface) >= 3.0, "Light text_faint on surface contrast too low")
		}

		for sem in ([6]u32{p.accent, p.running, p.success, p.warning, p.danger, p.controlled}) {
			r := ui.color_contrast_ratio(sem, p.surface)
			testing.expectf(t, r >= 4.5, "%v semantic 0x%08x on surface contrast %.2f < 4.5", scheme, sem, r)
		}

		testing.expectf(t, ui.color_contrast_ratio(p.text_on_accent, p.accent) >= 4.5, "%v primary button contrast < 4.5", scheme)
		testing.expectf(t, ui.color_contrast_ratio(p.text_on_accent, p.danger) >= 4.5, "%v danger button contrast < 4.5", scheme)
		for g in p.group_accents {
			r := ui.color_contrast_ratio(p.text_on_accent, rgb_u32(g))
			testing.expectf(t, r >= 4.5, "%v group badge contrast %.2f < 4.5", scheme, r)
		}
		for av in p.popup_avatars {
			r := ui.color_contrast_ratio(p.text_on_accent, av)
			testing.expectf(t, r >= 4.5, "%v popup avatar 0x%08x contrast %.2f < 4.5", scheme, av, r)
		}
	}
}

@test
test_theme_mode_config_and_resolution :: proc(t: ^testing.T) {
	cfg: App_Config
	config_init_default(&cfg)
	testing.expect_value(t, config_resolve_theme_mode(nil), ui.Theme_Mode.System)
	testing.expect_value(t, config_resolve_theme_mode(&cfg), ui.Theme_Mode.System)

	testing.expect_value(t, config_resolve_color_scheme(&cfg, .LIGHT), ui.Color_Scheme.Light)
	testing.expect_value(t, config_resolve_color_scheme(&cfg, .DARK), ui.Color_Scheme.Dark)
	testing.expect_value(t, config_resolve_color_scheme(&cfg, .UNKNOWN), ui.Color_Scheme.Dark)

	cfg.theme.mode = "  LIGHT "
	testing.expect_value(t, config_resolve_theme_mode(&cfg), ui.Theme_Mode.Light)
	testing.expect_value(t, config_resolve_color_scheme(&cfg, .DARK), ui.Color_Scheme.Light)

	cfg.theme.mode = "dark"
	testing.expect_value(t, config_resolve_theme_mode(&cfg), ui.Theme_Mode.Dark)
	testing.expect_value(t, config_resolve_color_scheme(&cfg, .LIGHT), ui.Color_Scheme.Dark)

	cfg.theme.mode = "invalid-mode"
	testing.expect_value(t, config_resolve_theme_mode(&cfg), ui.Theme_Mode.System)

	parsed: App_Config
	ok := config_parse_json5(&parsed, transmute([]u8)string(`{ theme: { mode: "light", cursor: "#112233" } }`))
	testing.expect(t, ok, "json5 theme.mode parses")
	testing.expect_value(t, config_resolve_theme_mode(&parsed), ui.Theme_Mode.Light)
	light, changed := config_resolve_terminal_theme(&parsed, .Light)
	testing.expect(t, changed, "cursor override applied on top of the light theme")
	testing.expect_value(t, light.background, ui.TERMINAL_THEME_LIGHT.background)
	testing.expect_value(t, light.foreground, ui.TERMINAL_THEME_LIGHT.foreground)
	testing.expect_value(t, light.cursor, [3]u8{0x11, 0x22, 0x33})
	testing.expect_value(t, light.palette, ui.ANSI_PALETTE_LIGHT_RGB)
	testing.expect(t, !ui.terminal_theme_is_dark(light), "Flexoki Light is light")
}

// Dim (SGR 2) and unfocused pane dimming must reduce contrast by moving fg toward
// bg in BOTH Dark and Light modes (never darkening text in Light mode).
@test
test_theme_light_mode_dim_and_unfocused_move_toward_bg :: proc(t: ^testing.T) {
	defer _theme_reset()
	luma :: proc(c: [4]f32) -> f32 { return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }

	tm: core_terminal.Terminal
	core_terminal.terminal_init(&tm, 2, 8)
	defer core_terminal.terminal_destroy(&tm)

	// Light mode: dark text on bright bg -> Dim and unfocused must become LIGHTER.
	theme_apply(ui.TERMINAL_THEME_LIGHT, nil, .Light)
	bg_focused := render_terminal._terminal_renderer_resolve_active_bg(&tm, 0, false, {}, true, 1.0)
	bg_unfocused := render_terminal._terminal_renderer_resolve_active_bg(&tm, 0, false, {}, false, 1.0)
	testing.expect(t, luma(bg_unfocused) > 0.80 && luma(bg_unfocused) < luma(bg_focused), "light unfocused bg recesses gently without turning muddy")

	fg_normal, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, bg_focused, true)
	fg_dim, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, style = {.Dim}}, {}, false, bg_focused, true)
	fg_unfocused, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, bg_unfocused, false)
	testing.expect(t, luma(fg_dim) > luma(fg_normal), "light SGR 2 Dim moves dark fg toward bright bg")
	testing.expect(t, luma(fg_unfocused) > luma(fg_normal), "light unfocused fg moves toward bright bg")

	// Dark mode: light text on dark bg -> Dim and unfocused must become DARKER.
	theme_apply(ui.TERMINAL_THEME_DARK, nil, .Dark)
	dbg := render_terminal._terminal_renderer_resolve_active_bg(&tm, 0, false, {}, true, 1.0)
	dfg_normal, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, dbg, true)
	dfg_dim, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7, style = {.Dim}}, {}, false, dbg, true)
	dfg_unfocused, _ := render_terminal._terminal_renderer_resolve_colors(cell.Semantic_Cell{fg = 7}, {}, false, dbg, false)
	testing.expect(t, luma(dfg_dim) < luma(dfg_normal), "dark SGR 2 Dim moves bright fg toward dark bg")
	testing.expect(t, luma(dfg_unfocused) < luma(dfg_normal), "dark unfocused fg moves toward dark bg")
}

@test
test_theme_chrome_widgets_and_group_refresh :: proc(t: ^testing.T) {
	defer _theme_reset()
	dark := ui.chrome_palette_for(.Dark)
	light := ui.chrome_palette_for(.Light)

	// Every widget theme adapter produces distinct dark vs light palettes.
	testing.expect(t, term_dialog_theme(dark).panel_bg != term_dialog_theme(light).panel_bg, "dialog bg switches")
	testing.expect(t, term_palette_theme(dark).panel_bg != term_palette_theme(light).panel_bg, "palette bg switches")
	testing.expect(t, term_settings_theme(dark).bg != term_settings_theme(light).bg, "settings bg switches")
	testing.expect(t, term_menu_theme(dark).bg != term_menu_theme(light).bg, "menu bg switches")
	testing.expect(t, term_overview_theme(dark).backdrop_bg != term_overview_theme(light).backdrop_bg, "overview backdrop switches")
	testing.expect(t, term_toast_theme(dark).bg != term_toast_theme(light).bg, "toast bg switches")
	testing.expect(t, term_popup_chips_theme(dark).bg != term_popup_chips_theme(light).bg, "popup chips bg switches")
	testing.expect(t, term_corner_pill_theme(dark).bg != term_corner_pill_theme(light).bg, "corner pill bg switches")
	testing.expect(t, term_banner_theme(dark).bg != term_banner_theme(light).bg, "banner bg switches")
	testing.expect(t, term_panel_theme(dark).bg != term_panel_theme(light).bg, "panel bg switches")

	// Existing tab groups refresh their badge color when switching Dark <-> Light.
	tm: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tm)
	defer tabs_feat.tabs_manager_destroy(&tm)
	theme_apply(ui.TERMINAL_THEME_DARK, nil, .Dark)
	gid, ok := tabs_feat.tabs_manager_create_group(&tm, "web", .Named)
	testing.expect(t, ok)
	_ = tabs_feat.tabs_manager_set_group_color(&tm, gid, 0) // Blue
	g := tabs_feat.tabs_manager_find_group(&tm, gid)
	dark_blue := g.color

	theme_apply(ui.TERMINAL_THEME_LIGHT, nil, .Light)
	tabs_feat.tabs_manager_refresh_group_colors(&tm)
	light_blue := g.color
	testing.expect(t, light_blue != dark_blue, "group color updates to the light blue")
	testing.expect_value(t, light_blue, ui.rgb_f32(light.group_accents[0]))

	// Identity pill emits Light surface + Light text when active_scheme == .Light.
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, text: string, size: f32) -> [2]f32 { return {f32(len(text)) * 7, size * 1.2} }
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)
	gui.frame_begin(&u, 800, 600, 0)
	_ = gui_pill_build(&u, {
		screen_w = 800, bar_h = 52, alpha = 1, interactive = true,
		traffic_clearance = 79, window_margin = 8, title = "zsh",
		group_name = "web", group_color = gui_pill_rgba_f32(light_blue),
	})
	gui.frame_end(&u)
	saw_light_pill, saw_light_text, saw_white_badge_text := false, false, false
	for c in gui.commands(&u) {
		if c.kind == .Rect && c.color == gui.Color(light.surface_pill) do saw_light_pill = true
		if c.kind == .Text && c.text == "zsh" && c.color == gui.Color(light.text) do saw_light_text = true
		if c.kind == .Text && c.text == "WEB" && c.color == gui.Color(light.text_on_accent) do saw_white_badge_text = true
	}
	testing.expect(t, saw_light_pill && saw_light_text && saw_white_badge_text, "identity pill renders in Light palette")
}

@test
test_backdrop_fullscreen_disables_blur_and_restores_windowed :: proc(t: ^testing.T) {
	defer _theme_reset()
	app := new(Term_App)
	defer free(app)
	config_init_default(&app.config)
	app.config.blur = true
	app.config.window.blur = true
	app.config.theme.mode = "light"
	layout_init(&app.layout)

	// Windowed with blur: transparent clear color + blurred default pane opacity.
	app.layout.is_fullscreen = false
	app_apply_backdrop(app)
	testing.expect_value(t, app.composer.pipe.clear_color[3], f64(0.0))
	testing.expect_value(t, app.layout.metrics.pane_opacity, DEFAULT_PANE_OPACITY_BLUR)

	// Fullscreen: solid light window backdrop + opaque pane (no wallpaper bleed).
	app.layout.is_fullscreen = true
	app_apply_backdrop(app)
	light_rgb := ui.chrome_palette_for(.Light).window_bg_rgb
	testing.expect_value(t, app.composer.pipe.clear_color[3], f64(1.0))
	testing.expect(t, abs(app.composer.pipe.clear_color[0] - f64(light_rgb[0]) / 255.0) < 1e-6, "fullscreen light clear R")
	testing.expect_value(t, app.layout.metrics.pane_opacity, DEFAULT_PANE_OPACITY_SOLID)

	// Exiting fullscreen restores blurred windowed backdrop.
	app.layout.is_fullscreen = false
	app_apply_backdrop(app)
	testing.expect_value(t, app.composer.pipe.clear_color[3], f64(0.0))
	testing.expect_value(t, app.layout.metrics.pane_opacity, DEFAULT_PANE_OPACITY_BLUR)

	// Explicit config opacities are preserved when calling with default opts (no zero-struct clobber).
	app.config.window.opacity = 0.70
	app.config.pane.opacity = 0.85
	app_apply_backdrop(app)
	testing.expect(t, abs(app.composer.pipe.clear_color[3] - 0.70) < 1e-6, "explicit window.opacity preserved")
	testing.expect(t, abs(app.layout.metrics.pane_opacity - 0.85) < 1e-6, "explicit pane.opacity preserved")
}

@test
test_new_pane_init_palette_preserves_light_theme :: proc(t: ^testing.T) {
	defer _theme_reset()
	theme_apply(ui.TERMINAL_THEME_LIGHT, nil, .Light)
	light_green := render_terminal.palette_color_256(2)
	// Simulates creating a second tab / pane renderer after switching to Light mode.
	render_terminal.init_palette_colors()
	after_green := render_terminal.palette_color_256(2)
	testing.expect_value(t, after_green, light_green)
	// Confirm it is the light theme's green-600, not the dark theme's green-400 (#879a39).
	testing.expect_value(t, after_green, ui.rgb_f32({0x66, 0x80, 0x0b}))
}
