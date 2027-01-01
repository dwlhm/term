package gui_widgets

// Generic modal Settings sheet: a sidebar of sections, a scrollable list of
// labeled rows (each showing its config key, an inline control, and an optional
// "Reset to <default>" button shown only on modified options), and a footer bar.
//
// Zero Term concepts; configurable theme; zero steady-state heap allocations.

import gui ".."
import keymap "../../keymap"

Settings_Theme :: struct {
	scrim_bg:          gui.Color,
	bg:                gui.Color,
	sidebar_bg:        gui.Color,
	border:            gui.Color,
	top_highlight:     gui.Color,
	divider:           gui.Color,
	shadow:            gui.Shadow,
	title_text:        gui.Color,
	text:              gui.Color,
	muted_text:        gui.Color,
	accent:            gui.Color,
	accent_text:       gui.Color,
	row_hover_bg:      gui.Color,
	control_bg:        gui.Color,
	control_hover_bg:  gui.Color,
	toggle_off_bg:     gui.Color,
	knob_bg:           gui.Color,
	keycap_bg:         gui.Color,
	radius:            f32,
}

SETTINGS_THEME_DEFAULT :: Settings_Theme {
	scrim_bg         = 0x11111BA6, // Catppuccin Mocha crust, 65%
	bg               = 0x1E1E2EFF, // base
	sidebar_bg       = 0x181825FF, // mantle
	border           = 0xFFFFFF14, // 0.08
	top_highlight    = 0xFFFFFF17, // 0.09
	divider          = 0x313244FF, // surface0
	shadow           = {offset = {0, 20}, blur = 56, spread = 0, color = 0x00000099},
	title_text       = 0xCDD6F4FF, // text
	text             = 0xCDD6F4FF, // text
	muted_text       = 0x9399B2FF, // overlay2
	accent           = 0x89B4FAFF, // blue
	accent_text      = 0x11111BFF, // crust
	row_hover_bg     = 0x31324466, // surface0, 0.40
	control_bg       = 0x313244FF, // surface0
	control_hover_bg = 0x45475AFF, // surface1
	toggle_off_bg    = 0x45475AFF, // surface1
	knob_bg          = 0xCDD6F4FF, // text
	keycap_bg        = 0x313244FF, // surface0
	radius           = 14,
}

Settings_Section :: struct {
	id:    u64,
	title: string,
}

Settings_Row_Kind :: enum u8 {
	Toggle,
	Stepper,
	Choice,
	Action,
	Info, // read-only display row
}

Settings_Row :: struct {
	id:           u64,
	section:      int, // index into Settings_Props.sections
	icon:         gui.Image_Ref, // optional leading icon (key != 0)
	label:        string,
	key_label:    string, // config key shown muted under label
	value_text:   string, // formatted value for Stepper / Choice / Info
	kind:         Settings_Row_Kind,
	on:           bool,   // Toggle state
	changed:      bool,   // true = show reset pill
	reset_label:  string, // e.g. "Reset to 13"
	action_label: string, // button label for Action kind
}

Settings_Props :: struct {
	title:          string,
	subtitle:       string,
	close_label:    string, // e.g. "Close Settings"
	sections:       []Settings_Section,
	active_section: int,
	rows:           []Settings_Row,
	opacity:        f32, // 0 treated as 1
	theme:          Settings_Theme, // zero = SETTINGS_THEME_DEFAULT
}

Settings_Result :: struct {
	shown:           bool,
	close:           bool,
	section_changed: bool,
	section_index:   int,
	row_id:          u64,
	toggled:         bool,
	step_delta:      int, // -1 or +1
	choice_cycled:   bool,
	action_clicked:  bool,
	reset_clicked:   bool,
}

@(private = "file")
SET_CARD_W :: f32(720)
@(private = "file")
SET_CARD_H :: f32(520)
@(private = "file")
SET_CARD_MARGIN :: f32(28)
@(private = "file")
SET_SIDEBAR_W :: f32(172)
@(private = "file")
SET_HEADER_H :: f32(56)
@(private = "file")
SET_FOOTER_H :: f32(38)
@(private = "file")
SET_CLOSE_GAP :: f32(8) // vertical gap between floating Close pill and card top edge
@(private = "file")
SET_CLOSE_H :: f32(28)
@(private = "file")
SET_TOGGLE_W :: f32(36)
@(private = "file")
SET_TOGGLE_H :: f32(20)
@(private = "file")
SET_KNOB :: f32(14)
@(private = "file")
SET_STEP_BTN :: f32(24)
@(private = "file")
SET_ROW_ICON_SIZE :: f32(22)

@(private = "file")
_set_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(base * clamp(a, 0, 1) * 255 + 0.5))
}

@(private = "file")
_set_theme_resolve :: proc "contextless" (t: Settings_Theme) -> Settings_Theme {
	if t == {} do return SETTINGS_THEME_DEFAULT
	return t
}

settings_modal :: proc(ui: ^gui.Ui, props: Settings_Props, key: u64 = 0, loc := #caller_location) -> (res: Settings_Result) {
	if ui == nil || ui.width <= 0 || ui.height <= 0 do return
	theme := _set_theme_resolve(props.theme)
	opacity := clamp(props.opacity, f32(0), f32(1)) if props.opacity > 0 else f32(1)
	res.shown = true

	card_w := min(SET_CARD_W, max(f32(360), ui.width - 2 * SET_CARD_MARGIN))
	top_reserve := SET_CARD_MARGIN + SET_CLOSE_H + SET_CLOSE_GAP
	card_h := min(SET_CARD_H, max(f32(260), ui.height - top_reserve - SET_CARD_MARGIN))
	card_x := (ui.width - card_w) * 0.5
	card_y := top_reserve + (ui.height - top_reserve - SET_CARD_MARGIN - card_h) * 0.5

	root_n := gui.node_open(ui, "settings_root", {position = .Absolute, width = gui.pct(100), height = gui.pct(100)}, {flags = {.Modal}}, key = key, loc = loc)
	defer gui.node_close(ui)

	// Dimmed scrim closes on click.
	scrim := gui.node_open(ui, "settings_scrim", {position = .Absolute, width = gui.pct(100), height = gui.pct(100)}, {
		bg    = _set_alpha(theme.scrim_bg, opacity),
		flags = {.Hit},
	})
	if .Clicked in gui.response(ui, scrim) do res.close = true
	gui.node_close(ui)

	card_shadow := theme.shadow
	card_shadow.color = _set_alpha(card_shadow.color, opacity)
	card_style := gui.Style {
		position  = .Absolute,
		inset     = {left = gui.px(card_x), top = gui.px(card_y)},
		width     = gui.px(card_w),
		height    = gui.px(card_h),
		direction = .Row,
	}
	card_n := gui.node_open(ui, "settings_card", card_style, {
		bg            = _set_alpha(theme.bg, opacity),
		top_highlight = _set_alpha(theme.top_highlight, opacity),
		border_color  = _set_alpha(theme.border, opacity),
		border_width  = 1,
		radius        = theme.radius,
		shadow        = card_shadow,
		flags         = {.Hit, .Clip, .Focusable},
	})
	// Keep focus on the modal card whenever Settings is on screen (including when opened
	// on top of another modal or after clicking non-focusable rows), so Esc always closes Settings.
	gui.focus_set(ui, card_n)
	if gui.key_pressed(ui, root_n, keymap.K_ESCAPE) || gui.key_pressed(ui, card_n, keymap.K_ESCAPE) {
		res.close = true
	}

	// Left sidebar of sections.
	sidebar_style := gui.Style {
		width     = gui.px(SET_SIDEBAR_W),
		height    = gui.pct(100),
		direction = .Column,
		padding   = {left = gui.px(12), right = gui.px(12), top = gui.px(18), bottom = gui.px(14)},
		row_gap   = gui.px(4),
		shrink    = 0,
	}
	gui.node_open(ui, "settings_sidebar", sidebar_style, {bg = _set_alpha(theme.sidebar_bg, opacity)})
	title := props.title if len(props.title) > 0 else "Settings"
	gui.node_open(ui, "settings_title", {margin = {left = gui.px(10), bottom = gui.px(12)}, shrink = 0}, {
		text_color  = _set_alpha(theme.title_text, opacity),
		font_size   = 15,
		font_weight = .Semi_Bold,
	}, title)
	gui.node_close(ui)

	for sec, i in props.sections {
		active := i == props.active_section
		sec_style := gui.Style {
			width       = gui.pct(100),
			height      = gui.px(32),
			padding     = {left = gui.px(10), right = gui.px(10)},
			align_items = .Center,
			shrink      = 0,
		}
		sn := gui.node_open(ui, "settings_sec", sec_style, {}, key = sec.id if sec.id != 0 else u64(i))
		sr := gui.response(ui, sn)
		sbg: gui.Color = 0
		if active {
			sbg = _set_alpha(theme.control_bg, opacity)
		} else if .Hovered in sr {
			sbg = _set_alpha(theme.row_hover_bg, opacity)
		}
		gui.node_set_visual(ui, sn, {bg = sbg, radius = 8, cursor = .Pointer, flags = {.Hit}})
		fg := theme.text if active else theme.muted_text
		gui.node_open(ui, "settings_sec_lbl", {shrink = 0}, {
			text_color  = _set_alpha(fg, opacity),
			font_size   = 12,
			font_weight = .Semi_Bold if active else .Medium,
		}, sec.title)
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in sr && !active {
			res.section_changed = true
			res.section_index = i
		}
	}
	gui.node_close(ui) // sidebar

	// Right column divider.
	gui.node_open(ui, "settings_vdiv", {width = gui.px(1), height = gui.pct(100), shrink = 0}, {bg = _set_alpha(theme.divider, opacity)})
	gui.node_close(ui)

	// Right pane: header + rows + footer.
	gui.node_open(ui, "settings_body", {grow = 1, height = gui.pct(100), direction = .Column, min_width = gui.px(0)}, {})

	// Header shows active section title.
	sec_title := ""
	if props.active_section >= 0 && props.active_section < len(props.sections) {
		sec_title = props.sections[props.active_section].title
	}
	hdr_style := gui.Style {
		width       = gui.pct(100),
		height      = gui.px(SET_HEADER_H),
		padding     = {left = gui.px(22), right = gui.px(22)},
		align_items = .Center,
		shrink      = 0,
	}
	gui.node_open(ui, "settings_hdr", hdr_style, {})
	gui.node_open(ui, "settings_hdr_title", {shrink = 0}, {
		text_color  = _set_alpha(theme.title_text, opacity),
		font_size   = 14,
		font_weight = .Semi_Bold,
	}, sec_title)
	gui.node_close(ui)
	gui.node_close(ui)

	gui.node_open(ui, "settings_hdiv1", {width = gui.pct(100), height = gui.px(1), shrink = 0}, {bg = _set_alpha(theme.divider, opacity)})
	gui.node_close(ui)

	// Scrollable rows container (vertical stack, keyed per section so each tab keeps its scroll).
	rows_style := gui.Style {
		width      = gui.pct(100),
		grow       = 1,
		min_height = gui.px(0),
		padding    = {left = gui.px(22), right = gui.px(22), top = gui.px(10), bottom = gui.px(10)},
	}
	thumb := _set_alpha(theme.muted_text, 0.5)
	if _, ok := scroll_area(ui, rows_style, gap = 2, key = u64(max(props.active_section, 0)), thumb = thumb, thumb_hover = theme.muted_text); ok {
		for &row in props.rows {
			if row.section != props.active_section do continue
			_settings_row(ui, &row, &theme, opacity, &res)
		}
	}

	// Footer.
	gui.node_open(ui, "settings_hdiv2", {width = gui.pct(100), height = gui.px(1), shrink = 0}, {bg = _set_alpha(theme.divider, opacity)})
	gui.node_close(ui)

	ftr_style := gui.Style {
		width       = gui.pct(100),
		height      = gui.px(SET_FOOTER_H),
		padding     = {left = gui.px(22), right = gui.px(18)},
		align_items = .Center,
		justify     = .Space_Between,
		shrink      = 0,
	}
	gui.node_open(ui, "settings_ftr", ftr_style, {})
	gui.node_open(ui, "settings_sub", {shrink = 0}, {text_color = _set_alpha(theme.muted_text, opacity), font_size = 11}, props.subtitle)
	gui.node_close(ui)
	gui.node_close(ui) // footer
	gui.node_close(ui) // body
	gui.node_close(ui) // card

	// Floating Close pill outside the card, above its top-right corner (matches popup chrome 9h/9i).
	close_lbl := props.close_label if len(props.close_label) > 0 else "Close"
	close_y := max(f32(8), card_y - SET_CLOSE_GAP - SET_CLOSE_H)
	cn := gui.node_open(ui, "settings_close", {
		position    = .Absolute,
		inset       = {right = gui.px(ui.width - (card_x + card_w)), top = gui.px(close_y)},
		height      = gui.px(SET_CLOSE_H),
		padding     = {left = gui.px(12), right = gui.px(10)},
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(7),
	}, {})
	cr := gui.response(ui, cn)
	cbg := theme.control_hover_bg if .Hovered in cr else theme.control_bg
	close_shadow_rgb := theme.shadow.color & ~gui.Color(0xFF)
	close_shadow_a := u8(min(u32(0x66), u32(theme.shadow.color & 0xFF)))
	close_shadow := gui.Shadow{offset = {0, 2}, blur = 8, color = _set_alpha(close_shadow_rgb | gui.Color(close_shadow_a), opacity)}
	gui.node_set_visual(ui, cn, {
		bg            = _set_alpha(cbg, opacity),
		top_highlight = _set_alpha(theme.top_highlight, opacity),
		border_color  = _set_alpha(theme.border, opacity),
		border_width  = 1,
		radius        = SET_CLOSE_H / 2,
		shadow        = close_shadow,
		cursor        = .Pointer,
		flags         = {.Hit},
	})
	gui.node_open(ui, "settings_close_lbl", {shrink = 0}, {text_color = _set_alpha(theme.text, opacity), font_size = 11, font_weight = .Medium}, close_lbl)
	gui.node_close(ui)
	gui.node_open(ui, "settings_close_key", {shrink = 0}, {text_color = _set_alpha(theme.muted_text, opacity), font_size = 10}, "esc")
	gui.node_close(ui)
	gui.node_close(ui)
	if .Clicked in cr do res.close = true

	_ = root_n
	return res
}

@(private = "file")
_settings_row :: proc(ui: ^gui.Ui, row: ^Settings_Row, theme: ^Settings_Theme, opacity: f32, res: ^Settings_Result) {
	style := gui.Style {
		width       = gui.pct(100),
		min_height  = gui.px(52),
		padding     = {left = gui.px(10), right = gui.px(10), top = gui.px(8), bottom = gui.px(8)},
		direction   = .Row,
		justify     = .Space_Between,
		align_items = .Center,
		column_gap  = gui.px(12),
		shrink      = 0,
	}
	rn := gui.node_open(ui, "settings_row", style, {}, key = row.id)
	defer gui.node_close(ui)
	if .Hovered in gui.response(ui, rn) {
		gui.node_set_visual(ui, rn, {bg = _set_alpha(theme.row_hover_bg, opacity), radius = 8})
	}

	// Left: optional leading icon + label + muted config key.
	if row.icon.key != 0 {
		gui.node_open(ui, "settings_row_icon", {
			width  = gui.px(SET_ROW_ICON_SIZE),
			height = gui.px(SET_ROW_ICON_SIZE),
			shrink = 0,
		}, {image = row.icon, radius = icon_radius(SET_ROW_ICON_SIZE), opacity = opacity})
		gui.node_close(ui)
	}
	gui.node_open(ui, "settings_row_info", {direction = .Column, row_gap = gui.px(2), min_width = gui.px(0), grow = 1}, {})
	gui.node_open(ui, "settings_row_lbl", {shrink = 0}, {text_color = _set_alpha(theme.text, opacity), font_size = 13, font_weight = .Medium}, row.label)
	gui.node_close(ui)
	if len(row.key_label) > 0 {
		gui.node_open(ui, "settings_row_key", {shrink = 0}, {text_color = _set_alpha(theme.muted_text, opacity), font_size = 10}, row.key_label)
		gui.node_close(ui)
	}
	gui.node_close(ui)

	// Right: optional Reset pill + control.
	gui.node_open(ui, "settings_row_ctrl", {direction = .Row, align_items = .Center, column_gap = gui.px(8), shrink = 0}, {})
	if row.changed {
		rl := row.reset_label if len(row.reset_label) > 0 else "Reset"
		bn := gui.node_open(ui, "settings_reset", {
			height      = gui.px(22),
			padding     = {left = gui.px(8), right = gui.px(8)},
			justify     = .Center,
			align_items = .Center,
			shrink      = 0,
		}, {})
		br := gui.response(ui, bn)
		rbg := theme.control_hover_bg if .Hovered in br else theme.control_bg
		gui.node_set_visual(ui, bn, {bg = _set_alpha(rbg, opacity), radius = 11, cursor = .Pointer, flags = {.Hit}})
		gui.node_open(ui, "settings_reset_lbl", {shrink = 0}, {text_color = _set_alpha(theme.muted_text, opacity), font_size = 10, font_weight = .Medium}, rl)
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in br {
			res.row_id = row.id
			res.reset_clicked = true
		}
	}

	switch row.kind {
	case .Toggle:
		tn := gui.node_open(ui, "settings_toggle", {width = gui.px(SET_TOGGLE_W), height = gui.px(SET_TOGGLE_H), shrink = 0}, {})
		tr := gui.response(ui, tn)
		track_bg := theme.accent if row.on else theme.toggle_off_bg
		gui.node_set_visual(ui, tn, {bg = _set_alpha(track_bg, opacity), radius = SET_TOGGLE_H / 2, cursor = .Pointer, flags = {.Hit}})
		kx := SET_TOGGLE_W - SET_KNOB - 3 if row.on else f32(3)
		gui.node_open(ui, "settings_knob", {
			position = .Absolute,
			inset    = {left = gui.px(kx), top = gui.px(3)},
			width    = gui.px(SET_KNOB),
			height   = gui.px(SET_KNOB),
		}, {bg = _set_alpha(theme.knob_bg, opacity), radius = SET_KNOB / 2})
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in tr {
			res.row_id = row.id
			res.toggled = true
		}

	case .Stepper:
		gui.node_open(ui, "settings_stepper", {direction = .Row, align_items = .Center, column_gap = gui.px(4), shrink = 0}, {})
		if _settings_step_btn(ui, "−", theme, opacity, 0) {
			res.row_id = row.id
			res.step_delta = -1
		}
		gui.node_open(ui, "settings_step_val", {min_width = gui.px(48), justify = .Center, align_items = .Center, shrink = 0}, {})
		gui.node_open(ui, "settings_step_txt", {shrink = 0}, {text_color = _set_alpha(theme.text, opacity), font_size = 12, font_weight = .Medium}, row.value_text)
		gui.node_close(ui)
		gui.node_close(ui)
		if _settings_step_btn(ui, "+", theme, opacity, 1) {
			res.row_id = row.id
			res.step_delta = 1
		}
		gui.node_close(ui)

	case .Choice:
		cn := gui.node_open(ui, "settings_choice", {
			height      = gui.px(26),
			padding     = {left = gui.px(10), right = gui.px(10)},
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(6),
			shrink      = 0,
		}, {})
		cr := gui.response(ui, cn)
		cbg := theme.control_hover_bg if .Hovered in cr else theme.control_bg
		gui.node_set_visual(ui, cn, {bg = _set_alpha(cbg, opacity), radius = 13, cursor = .Pointer, flags = {.Hit}})
		gui.node_open(ui, "settings_choice_lbl", {shrink = 0}, {text_color = _set_alpha(theme.text, opacity), font_size = 11, font_weight = .Medium}, row.value_text)
		gui.node_close(ui)
		gui.node_open(ui, "settings_choice_arr", {shrink = 0}, {text_color = _set_alpha(theme.muted_text, opacity), font_size = 11}, "›")
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in cr {
			res.row_id = row.id
			res.choice_cycled = true
		}

	case .Action:
		if len(row.value_text) > 0 {
			gui.node_open(ui, "settings_action_val", {max_width = gui.px(160), shrink = 1}, {text_color = _set_alpha(theme.muted_text, opacity), font_size = 11, flags = {.Clip}}, row.value_text)
			gui.node_close(ui)
		}
		lbl := row.action_label if len(row.action_label) > 0 else "Apply"
		an := gui.node_open(ui, "settings_action", {
			height      = gui.px(26),
			padding     = {left = gui.px(12), right = gui.px(12)},
			justify     = .Center,
			align_items = .Center,
			shrink      = 0,
		}, {})
		ar := gui.response(ui, an)
		abg := theme.control_hover_bg if .Hovered in ar else theme.control_bg
		gui.node_set_visual(ui, an, {bg = _set_alpha(abg, opacity), radius = 13, cursor = .Pointer, flags = {.Hit}})
		gui.node_open(ui, "settings_action_lbl", {shrink = 0}, {text_color = _set_alpha(theme.text, opacity), font_size = 11, font_weight = .Medium}, lbl)
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in ar {
			res.row_id = row.id
			res.action_clicked = true
		}

	case .Info:
		gui.node_open(ui, "settings_info_val", {shrink = 0}, {text_color = _set_alpha(theme.muted_text, opacity), font_size = 11}, row.value_text)
		gui.node_close(ui)
	}
	gui.node_close(ui) // ctrl
}

@(private = "file")
_settings_step_btn :: proc(ui: ^gui.Ui, glyph: string, theme: ^Settings_Theme, opacity: f32, key: u64) -> bool {
	n := gui.node_open(ui, "settings_step_btn", {
		width       = gui.px(SET_STEP_BTN),
		height      = gui.px(SET_STEP_BTN),
		justify     = .Center,
		align_items = .Center,
		shrink      = 0,
	}, {}, key = key)
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	bg := theme.control_hover_bg if .Hovered in r else theme.control_bg
	gui.node_set_visual(ui, n, {bg = _set_alpha(bg, opacity), radius = SET_STEP_BTN / 2, cursor = .Pointer, flags = {.Hit}})
	gui.node_open(ui, "settings_step_glyph", {shrink = 0}, {text_color = _set_alpha(theme.text, opacity), font_size = 13, font_weight = .Medium}, glyph)
	gui.node_close(ui)
	return .Clicked in r
}
