package term

// No color of the chrome or the terminal may leave the Flexoki palette. The
// table is copied from https://github.com/kepano/flexoki README.md, "Base" and
// "Extended palette", so that it does not depend on src/core/theme.

import "core:math"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "core:testing"
import gui "../../../packages/gui"
import ui "../../core/theme"
import render_terminal "../../core/render/terminal"

@(private = "file", rodata)
FLEXOKI := [?]u32 {
	// paper, base-50 to base-950, black
	0xFFFCF0, 0xF2F0E5, 0xE6E4D9, 0xDAD8CE, 0xCECDC3, 0xB7B5AC, 0x9F9D96, 0x878580,
	0x6F6E69, 0x575653, 0x403E3C, 0x343331, 0x282726, 0x1C1B1A, 0x100F0F,
	// red-50 to red-950
	0xFFE1D5, 0xFFCABB, 0xFDB2A2, 0xF89A8A, 0xE8705F, 0xD14D41, 0xC03E35, 0xAF3029, 0x942822, 0x6C201C, 0x551B18, 0x3E1715, 0x261312,
	// orange
	0xFFE7CE, 0xFED3AF, 0xFCC192, 0xF9AE77, 0xEC8B49, 0xDA702C, 0xCB6120, 0xBC5215, 0x9D4310, 0x71320D, 0x59290D, 0x40200D, 0x27180E,
	// yellow
	0xFAEEC6, 0xF6E2A0, 0xF1D67E, 0xECCB60, 0xDFB431, 0xD0A215, 0xBE9207, 0xAD8301, 0x8E6B01, 0x664D01, 0x503D02, 0x3A2D04, 0x241E08,
	// green
	0xEDEECF, 0xDDE2B2, 0xCDD597, 0xBEC97E, 0xA0AF54, 0x879A39, 0x768D21, 0x66800B, 0x536907, 0x3D4C07, 0x313D07, 0x252D09, 0x1A1E0C,
	// cyan
	0xDDF1E4, 0xBFE8D9, 0xA2DECE, 0x87D3C3, 0x5ABDAC, 0x3AA99F, 0x2F968D, 0x24837B, 0x1C6C66, 0x164F4A, 0x143F3C, 0x122F2C, 0x101F1D,
	// blue, purple and magenta: the steps of the standard palette
	0x4385BE, 0x205EA6, 0x8B7EC8, 0x5E409D, 0xCE5D97, 0xA02F6F,
}

@(private = "file")
_is_flexoki :: proc(rgb: u32) -> bool {
	for c in FLEXOKI do if c == rgb do return true
	return false
}

// _expect_rgba: a color is in the palette, or a translucent black or white
// (shadows, shades and highlights), or not drawn at all.
@(private = "file")
_expect_rgba :: proc(t: ^testing.T, c: u32, type: typeid, field: string, loc := #caller_location) {
	rgb, alpha := c >> 8, c & 0xFF
	if alpha == 0 {
		// Left out on purpose. Any other zero is a color Term forgot to pass.
		switch field {
		case "row_bg", "row_alt_bg", "row_selected_bdr", "bottom_shade":
		case:
			testing.expectf(t, false, "%v.%s has no color", type, field, loc = loc)
		}
		return
	}
	if alpha < 0xFF && (rgb == 0x000000 || rgb == 0xFFFFFF) do return
	testing.expectf(t, _is_flexoki(rgb), "%v.%s is #%06x, which is not a Flexoki color", type, field, rgb, loc = loc)
}

@(private = "file")
_expect_rgb :: proc(t: ^testing.T, c: [3]u8, type: typeid, field: string, loc := #caller_location) {
	rgb := u32(c[0]) << 16 | u32(c[1]) << 8 | u32(c[2])
	testing.expectf(t, _is_flexoki(rgb), "%v.%s is #%06x, which is not a Flexoki color", type, field, rgb, loc = loc)
}

// _expect_fields checks every color in a struct and returns how many it found.
@(private = "file")
_expect_fields :: proc(t: ^testing.T, value: any, loc := #caller_location) -> (n: int) {
	for f in reflect.struct_fields_zipped(value.id) {
		v := reflect.struct_field_value(value, f)
		switch x in v {
		case gui.Color:
			_expect_rgba(t, u32(x), value.id, f.name, loc)
		case u32:
			_expect_rgba(t, x, value.id, f.name, loc)
		case gui.Shadow:
			_expect_rgba(t, u32(x.color), value.id, f.name, loc)
		case ui.Shadow_Token:
			_expect_rgba(t, x.color, value.id, f.name, loc)
		case [3]u8:
			_expect_rgb(t, x, value.id, f.name, loc)
		case [6][3]u8:
			for c in x do _expect_rgb(t, c, value.id, f.name, loc)
		case [16][3]u8:
			for c in x do _expect_rgb(t, c, value.id, f.name, loc)
		case [6]u32:
			for c in x do _expect_rgba(t, c, value.id, f.name, loc)
		case [4]f32:
			rgb: [3]u8
			for &out, i in rgb do out = u8(math.round(x[i] * 255))
			_expect_rgb(t, rgb, value.id, f.name, loc)
			testing.expectf(t, x[3] == 1, "%v.%s is translucent: it mixes with the color under it", value.id, f.name, loc = loc)
		case:
			continue
		}
		n += 1
	}
	return n
}

@(test)
test_theme_has_only_flexoki_colors :: proc(t: ^testing.T) {
	for scheme in ui.Color_Scheme {
		p := ui.chrome_palette_for(scheme)
		// Every field but the scheme holds a color.
		testing.expect_value(t, _expect_fields(t, p), reflect.struct_field_count(ui.Chrome_Palette) - 1)
		testing.expect_value(t, _expect_fields(t, ui.terminal_theme_for(scheme)), reflect.struct_field_count(ui.Terminal_Theme))

		// What the widgets get, including the fields an adapter takes from a widget's default.
		testing.expect(t, _expect_fields(t, term_dialog_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_palette_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_settings_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_menu_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_toast_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_popup_chips_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_corner_pill_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_banner_theme(p)) > 0)
		testing.expect(t, _expect_fields(t, term_panel_theme(p)) > 0)
		for level in Overview_Level do testing.expect(t, _expect_fields(t, term_overview_theme(p, level)) > 0)
	}
}

// The ANSI colors reach the screen as the theme has them, without rounding.
@(test)
test_ansi_colors_are_drawn_exactly :: proc(t: ^testing.T) {
	saved, saved_scheme := ui.terminal_theme, ui.active_scheme
	defer theme_apply(saved, nil, saved_scheme)
	for scheme in ui.Color_Scheme {
		theme := ui.terminal_theme_for(scheme)
		theme_apply(theme, nil, scheme)
		for rgb, i in theme.palette do testing.expect_value(t, render_terminal.palette_color_256(u8(i)), ui.rgb_f32(rgb))
	}
}

// The character under the block cursor is readable on both themes' cursors.
@(test)
test_cursor_text_is_readable :: proc(t: ^testing.T) {
	rgba :: proc(c: [3]u8) -> u32 { return u32(c[0]) << 24 | u32(c[1]) << 16 | u32(c[2]) << 8 | 0xFF }
	for scheme in ui.Color_Scheme {
		cursor := ui.terminal_theme_for(scheme).cursor
		text := cursor_text_rgb(cursor)
		_expect_rgb(t, text, [3]u8, "cursor text")
		testing.expect(t, ui.color_contrast_ratio(rgba(text), rgba(cursor)) >= 7, "cursor text contrast")
	}
}

// A running tab and a failed one must not look alike, nor either like the accent.
@(test)
test_status_colors_differ :: proc(t: ^testing.T) {
	for scheme in ui.Color_Scheme {
		p := ui.chrome_palette_for(scheme)
		status := [?]u32{p.accent, p.running, p.success, p.warning, p.danger}
		for a, i in status do for b in status[i + 1:] do testing.expectf(t, a != b, "%v: #%08x is used twice", scheme, a)
		testing.expect(t, ui.color_contrast_ratio(p.running, p.surface) >= 4.5, "running is readable")
	}
}

// A fill that marks something must differ from what it lies on.
@(test)
test_fills_differ_from_their_background :: proc(t: ^testing.T) {
	Fill :: struct {
		name:     string,
		fill, on: gui.Color,
		min:      f32, // contrast ratio
	}
	for scheme in ui.Color_Scheme {
		p := ui.chrome_palette_for(scheme)
		menu, settings := term_menu_theme(p), term_settings_theme(p)
		fills := [?]Fill {
			{"menu row", menu.row_current_bg, menu.bg, 1.1},
			{"menu keycap", menu.keycap_bg, menu.row_current_bg, 1.1},
			{"settings section", settings.control_bg, settings.sidebar_bg, 1.1},
			{"settings control", settings.control_bg, settings.bg, 1.1},
			{"settings hovered control", settings.control_hover_bg, settings.control_bg, 1.1},
			{"settings toggle", settings.toggle_off_bg, settings.bg, 1.1},
			{"settings knob", settings.knob_bg, settings.toggle_off_bg, 1.3},
			{"split line", gui.Color(p.surface_hover), gui.Color(p.canvas_bg), 1.3},
			{"button on a surface", gui.Color(p.surface_raised), gui.Color(p.surface), 1.1},
		}
		for f in fills {
			r := ui.color_contrast_ratio(u32(f.fill), u32(f.on))
			testing.expectf(t, f32(r) >= f.min, "%v %s: contrast %.2f < %.2f", scheme, f.name, r, f.min)
		}
	}
}

// No chrome file may hold a color of its own: it would not follow the theme.
@(test)
test_chrome_has_no_colors_of_its_own :: proc(t: ^testing.T) {
	files := #load_directory(".")
	testing.expect(t, len(files) > 0)
	for f in files {
		if !_has_suffix(f.name, ".odin") || _has_suffix(f.name, "_test.odin") do continue
		src := string(f.data)
		for i in 0 ..< max(len(src) - 10, 0) {
			if src[i:i + 2] != "0x" || !_all_hex(src[i + 2:i + 10]) do continue
			if i + 10 < len(src) && _all_hex(src[i + 10:i + 11]) do continue
			testing.expectf(t, !_is_drawn(src[i + 2:i + 10]), "%s holds the color %s: take it from term_palette()", f.name, src[i:i + 10])
		}
		// The same color written as four fractions: {0.98, 0.98, 1.0, 1.0}
		for c, i in transmute([]u8)src {
			if c != '{' do continue
			end := strings.index_byte(src[i:], '}')
			if end < 0 do break
			body := src[i + 1:i + end]
			testing.expectf(t, !_is_fraction_color(body), "%s holds the color {{%s}}: take it from the theme", f.name, body)
		}
	}

	_is_fraction_color :: proc(body: string) -> bool {
		rest := body
		n, colored := 0, false
		for part in strings.split_iterator(&rest, ",") {
			v, ok := strconv.parse_f64(strings.trim_space(part))
			if !ok || v < 0 || v > 1 do return false
			if n < 3 && v > 0 && v < 1 do colored = true
			n += 1
		}
		return n == 4 && colored
	}

	_has_suffix :: proc(s, suffix: string) -> bool {
		return len(s) >= len(suffix) && s[len(s) - len(suffix):] == suffix
	}
	_all_hex :: proc(s: string) -> bool {
		for c in transmute([]u8)s {
			switch c {
			case '0' ..= '9', 'a' ..= 'f', 'A' ..= 'F':
			case:
				return false
			}
		}
		return true
	}
	// 0xRRGGBBAA draws something unless AA is 00.
	_is_drawn :: proc(hex: string) -> bool {
		return hex[6:] != "00"
	}
}
