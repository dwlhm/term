package term

import "core:testing"
import ui "../../../packages/ui"
import render_terminal "../../core/render/terminal"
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
