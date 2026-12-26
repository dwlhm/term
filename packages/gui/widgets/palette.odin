package gui_widgets

// Generic modal command palette: search input, sectioned virtualized row list
// (headers + selectable items with shortcut hints), empty state, footer hints.
//
// Zero Term concepts; no steady-state heap allocations.

import "core:math"
import gui ".."
import keymap "../../keymap"

Palette_Row_Kind :: enum u8 {
	Header,
	Item,
}

Palette_Row :: struct {
	kind:     Palette_Row_Kind,
	id:       u64,
	title:    string,
	subtitle: string,
	shortcut: string,
}

Palette_Hint :: struct {
	key:   string,
	label: string,
}

Palette_Theme :: struct {
	scrim_bg:          gui.Color,
	panel_bg:          gui.Color,
	panel_border:      gui.Color,
	panel_top_hl:      gui.Color,
	panel_bottom_sh:   gui.Color,
	panel_shadow:      gui.Shadow,
	input_text:        gui.Color,
	placeholder_color: gui.Color,
	selection_color:   gui.Color,
	sep_color:         gui.Color,
	header_color:      gui.Color,
	row_text:          gui.Color,
	row_sub_text:      gui.Color,
	row_hover_bg:      gui.Color,
	row_selected_bg:   gui.Color,
	row_selected_bdr:  gui.Color,
	shortcut_color:    gui.Color,
	keycap_bg:         gui.Color,
	keycap_text:       gui.Color,
	width:             f32,
	radius:            f32,
}

PALETTE_THEME_DEFAULT :: Palette_Theme {
	scrim_bg          = 0x11111BB3, // Catppuccin Mocha crust, 70%
	panel_bg          = 0x1E1E2EFF, // base
	panel_border      = 0x45475AFF, // surface1
	panel_top_hl      = 0xFFFFFF1A,
	panel_bottom_sh   = 0x00000059,
	panel_shadow      = {offset = {0, 14}, blur = 36, spread = 0, color = 0x000000A6},
	input_text        = 0xCDD6F4FF, // text
	placeholder_color = 0x6C7086FF, // overlay0
	selection_color   = 0x89B4FA59, // blue 35%
	sep_color         = 0x313244FF, // surface0
	header_color      = 0x6C7086FF, // overlay0
	row_text          = 0xCDD6F4FF, // text
	row_sub_text      = 0xA6ADC8FF, // subtext0
	row_hover_bg      = 0x2A2B3DFF,
	row_selected_bg   = 0x313244FF, // surface0
	row_selected_bdr  = 0x89B4FA80, // blue 50%
	shortcut_color    = 0x9399B2FF, // overlay2
	keycap_bg         = 0x313244FF, // surface0
	keycap_text       = 0xCDD6F4FF, // text
	width             = 560,
	radius            = 12,
}

Palette_Props :: struct {
	query:       ^[dynamic]u8,
	placeholder: string,
	rows:        []Palette_Row,
	selected:    int, // index into rows; < 0 = none
	empty_text:  string,
	hints:       []Palette_Hint,
	opacity:     f32,
	focus_query: bool,
	theme:       Palette_Theme,
}

Palette_Result :: struct {
	query_changed:   bool,
	activated:       bool,
	activated_index: int,
	activated_id:    u64,
	nav_delta:       int,
	esc_pressed:     bool,
	scrim_clicked:   bool,
}

@(private = "file")
Palette_State :: struct {
	scroll:        f32,
	last_selected: int,
	focus_inited:  bool,
}

@(private = "file")
PAL_INPUT_H :: f32(44)
@(private = "file")
PAL_ROW_H :: f32(40)
@(private = "file")
PAL_HDR_H :: f32(26)
@(private = "file")
PAL_LIST_MAX_H :: f32(360)
@(private = "file")
PAL_FOOTER_H :: f32(32)
@(private = "file")
PAL_TRANSPARENT :: gui.Color(0xFFFFFF00)

@(private = "file")
pal_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	clamped := clamp(a, 0, 1)
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(clamp(base * clamped, 0, 1) * 255))
}

@(private = "file")
pal_theme_resolve :: proc(t: Palette_Theme) -> Palette_Theme {
	t := t
	z := Palette_Theme{}
	def := PALETTE_THEME_DEFAULT
	if t.scrim_bg == z.scrim_bg do t.scrim_bg = def.scrim_bg
	if t.panel_bg == z.panel_bg do t.panel_bg = def.panel_bg
	if t.panel_border == z.panel_border do t.panel_border = def.panel_border
	if t.panel_top_hl == z.panel_top_hl do t.panel_top_hl = def.panel_top_hl
	if t.panel_bottom_sh == z.panel_bottom_sh do t.panel_bottom_sh = def.panel_bottom_sh
	if t.panel_shadow.color == z.panel_shadow.color && t.panel_shadow.blur == 0 && t.panel_shadow.offset == {} && t.panel_shadow.spread == 0 {
		t.panel_shadow = def.panel_shadow
	}
	if t.input_text == z.input_text do t.input_text = def.input_text
	if t.placeholder_color == z.placeholder_color do t.placeholder_color = def.placeholder_color
	if t.selection_color == z.selection_color do t.selection_color = def.selection_color
	if t.sep_color == z.sep_color do t.sep_color = def.sep_color
	if t.header_color == z.header_color do t.header_color = def.header_color
	if t.row_text == z.row_text do t.row_text = def.row_text
	if t.row_sub_text == z.row_sub_text do t.row_sub_text = def.row_sub_text
	if t.row_hover_bg == z.row_hover_bg do t.row_hover_bg = def.row_hover_bg
	if t.row_selected_bg == z.row_selected_bg do t.row_selected_bg = def.row_selected_bg
	if t.row_selected_bdr == z.row_selected_bdr do t.row_selected_bdr = def.row_selected_bdr
	if t.shortcut_color == z.shortcut_color do t.shortcut_color = def.shortcut_color
	if t.keycap_bg == z.keycap_bg do t.keycap_bg = def.keycap_bg
	if t.keycap_text == z.keycap_text do t.keycap_text = def.keycap_text
	if t.width == 0 do t.width = def.width
	if t.radius == 0 do t.radius = def.radius
	return t
}

@(private = "file")
pal_row_height :: proc "contextless" (kind: Palette_Row_Kind) -> f32 {
	return PAL_HDR_H if kind == .Header else PAL_ROW_H
}

palette :: proc(ui: ^gui.Ui, props: Palette_Props, key: u64 = 0, loc := #caller_location) -> (res: Palette_Result) {
	if ui == nil do return
	theme := pal_theme_resolve(props.theme)
	opacity := clamp(props.opacity if props.opacity > 0 else f32(1), 0, 1)

	scrim_style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(ui.width),
		height   = gui.px(ui.height),
	}
	root := gui.node_open(ui, "palette", scrim_style, {bg = pal_alpha(theme.scrim_bg, opacity), flags = {.Hit, .Modal}}, key = key, loc = loc)
	defer gui.node_close(ui)
	if .Clicked in gui.response(ui, root) do res.scrim_clicked = true

	st := gui.state(ui, root, Palette_State)
	if st == nil do return

	// Compute total list height and selected row y-range.
	total_h: f32 = 0
	sel_top, sel_bot: f32 = 0, 0
	for row, i in props.rows {
		rh := pal_row_height(row.kind)
		if i == props.selected {
			sel_top = total_h
			sel_bot = total_h + rh
		}
		total_h += rh
	}
	list_h := min(max(total_h, f32(56)), PAL_LIST_MAX_H)
	max_scroll := max(f32(0), total_h - list_h)
	if props.selected != st.last_selected && props.selected >= 0 && props.selected < len(props.rows) {
		st.last_selected = props.selected
		if sel_top < st.scroll do st.scroll = sel_top
		if sel_bot > st.scroll + list_h do st.scroll = sel_bot - list_h
	}
	st.scroll = clamp(st.scroll, 0, max_scroll)

	pw := min(theme.width, max(f32(200), ui.width - 32))
	footer_h := (PAL_FOOTER_H + 1) if len(props.hints) > 0 else f32(0)
	ph := PAL_INPUT_H + 1 + list_h + 12 + footer_h
	px := math.floor((ui.width - pw) * 0.5)
	py := max(f32(52), math.floor(ui.height * 0.14))

	panel_style := gui.Style {
		position  = .Absolute,
		inset     = {left = gui.px(px), top = gui.px(py)},
		width     = gui.px(pw),
		height    = gui.px(ph),
		direction = .Column,
	}
	panel_vis := gui.Visual {
		bg            = pal_alpha(theme.panel_bg, opacity),
		top_highlight = pal_alpha(theme.panel_top_hl, opacity),
		bottom_shade  = pal_alpha(theme.panel_bottom_sh, opacity),
		border_color  = pal_alpha(theme.panel_border, opacity),
		border_width  = 1,
		radius        = theme.radius,
		shadow        = {offset = theme.panel_shadow.offset, blur = theme.panel_shadow.blur, spread = theme.panel_shadow.spread, color = pal_alpha(theme.panel_shadow.color, opacity)},
		flags         = {.Hit, .Clip},
	}
	gui.node_open(ui, "palette_panel", panel_style, panel_vis)
	defer gui.node_close(ui)

	// Input row
	input_row_style := gui.Style {
		width       = gui.px(pw),
		height      = gui.px(PAL_INPUT_H),
		padding     = {left = gui.px(10), right = gui.px(10)},
		direction   = .Row,
		align_items = .Center,
		shrink      = 0,
	}
	input_wrap := gui.node_open(ui, "palette_input_wrap", input_row_style, {})
	if props.query != nil {
		opts := Text_Field_Options {
			placeholder       = props.placeholder,
			max_len           = 256,
			style             = {grow = 1, min_width = gui.px(0), height = gui.px(PAL_INPUT_H - 6)},
			bg                = PAL_TRANSPARENT,
			border_color      = PAL_TRANSPARENT,
			focus_ring        = PAL_TRANSPARENT,
			text_color        = pal_alpha(theme.input_text, opacity),
			placeholder_color = pal_alpha(theme.placeholder_color, opacity),
			selection_color   = pal_alpha(theme.selection_color, opacity),
			caret_color       = pal_alpha(theme.input_text, opacity),
			caret_width       = 1.5,
			font_size         = 14,
		}
		r := text_field(ui, props.query, opts)
		if .Changed in r do res.query_changed = true
		if input_wrap != gui.NONE && ui.frames[ui.cur].tree.count > int(input_wrap) + 1 {
			field := input_wrap + 1
			if !st.focus_inited || props.focus_query {
				gui.focus_set(ui, field)
				st.focus_inited = true
			}
			if composing, _ := gui.preedit(ui); len(composing) == 0 {
				for ev in gui.node_events(ui, field) {
					#partial switch v in ev {
					case keymap.Command:
						switch v {
						case TEXT_MOVE_DOWN: res.nav_delta = 1
						case TEXT_MOVE_UP:   res.nav_delta = -1
						}
					case keymap.Key_Event:
						if !v.down do continue
						switch v.key {
						case keymap.K_ESCAPE:
							res.esc_pressed = true
						case keymap.K_DOWN:
							res.nav_delta = 1
						case keymap.K_UP:
							res.nav_delta = -1
						case keymap.K_ENTER:
							if props.selected >= 0 && props.selected < len(props.rows) && props.rows[props.selected].kind == .Item {
								res.activated = true
								res.activated_index = props.selected
								res.activated_id = props.rows[props.selected].id
							}
						}
					}
				}
			}
		}
	}
	gui.node_close(ui) // input_wrap

	// Separator
	gui.node_open(ui, "palette_sep", {width = gui.px(pw), height = gui.px(1), shrink = 0}, {bg = pal_alpha(theme.sep_color, opacity)})
	gui.node_close(ui)

	// Scrollable list area
	list_style := gui.Style {
		width     = gui.px(pw),
		height    = gui.px(list_h + 12),
		padding   = {left = gui.px(6), right = gui.px(6), top = gui.px(6), bottom = gui.px(6)},
		direction = .Column,
		overflow  = {.Hidden, .Hidden},
		shrink    = 0,
	}
	list_node := gui.node_open(ui, "palette_list", list_style, {flags = {.Clip}})
	st.scroll += gui.scroll_delta(ui, list_node).y
	st.scroll = clamp(st.scroll, 0, max_scroll)

	inner_w := max(f32(0), pw - 12)
	if len(props.rows) == 0 {
		empty_lbl := props.empty_text if len(props.empty_text) > 0 else "No results"
		gui.node_open(ui, "palette_empty", {width = gui.px(inner_w), height = gui.px(list_h), align_items = .Center, justify = .Center}, {})
		gui.node_open(ui, "palette_empty_text", {}, {text_color = pal_alpha(theme.placeholder_color, opacity), font_size = 12}, empty_lbl)
		gui.node_close(ui)
		gui.node_close(ui)
	} else {
		content_style := gui.Style {
			direction = .Column,
			width     = gui.px(inner_w),
			height    = gui.px(total_h),
			inset     = {top = gui.px(-st.scroll)},
			shrink    = 0,
		}
		gui.node_open(ui, "palette_rows", content_style, {})
		y: f32 = 0
		top_sp: f32 = 0
		bot_sp: f32 = 0
		started := false
		for row, i in props.rows {
			rh := pal_row_height(row.kind)
			row_top := y
			row_bot := y + rh
			y = row_bot
			if row_bot < st.scroll {
				top_sp += rh
				continue
			}
			if row_top > st.scroll + list_h {
				bot_sp += rh
				continue
			}
			if !started && top_sp > 0 {
				gui.node_open(ui, "palette_top_sp", {width = gui.px(1), height = gui.px(top_sp), shrink = 0}, {})
				gui.node_close(ui)
			}
			started = true

			if row.kind == .Header {
				hdr_style := gui.Style {
					width       = gui.px(inner_w),
					height      = gui.px(PAL_HDR_H),
					padding     = {left = gui.px(10), right = gui.px(10)},
					direction   = .Row,
					align_items = .Center,
					shrink      = 0,
				}
				gui.node_open(ui, "palette_hdr", hdr_style, {}, key = u64(i + 1))
				gui.node_open(ui, "palette_hdr_text", {}, {text_color = pal_alpha(theme.header_color, opacity), font_size = 11, font_weight = .Semi_Bold}, row.title)
				gui.node_close(ui)
				gui.node_close(ui)
			} else {
				is_sel := i == props.selected
				row_style := gui.Style {
					width       = gui.px(inner_w),
					height      = gui.px(PAL_ROW_H),
					padding     = {left = gui.px(10), right = gui.px(10)},
					direction   = .Row,
					align_items = .Center,
					column_gap  = gui.px(8),
					shrink      = 0,
				}
				row_vis := gui.Visual {
					bg           = pal_alpha(theme.row_selected_bg, opacity) if is_sel else 0,
					border_color = pal_alpha(theme.row_selected_bdr, opacity) if is_sel else 0,
					border_width = 1 if is_sel else 0,
					radius       = 6,
					cursor       = .Pointer,
					flags        = {.Hit},
				}
				rn := gui.node_open(ui, "palette_item", row_style, row_vis, key = u64(i + 1))
				rr := gui.response(ui, rn)
				if !is_sel && .Hovered in rr {
					row_vis.bg = pal_alpha(theme.row_hover_bg, opacity)
					gui.node_set_visual(ui, rn, row_vis)
				}
				if .Clicked in rr {
					res.activated = true
					res.activated_index = i
					res.activated_id = row.id
				}

				sc_w := (gui.measure_text(ui, row.shortcut, 11).x + 12) if len(row.shortcut) > 0 else f32(0)
				left_w := max(f32(40), inner_w - 20 - sc_w - (8 if sc_w > 0 else 0))

				gui.node_open(ui, "palette_item_txt", {width = gui.px(left_w), height = gui.px(PAL_ROW_H), direction = .Column, justify = .Center, shrink = 0}, {})
				gui.node_open(ui, "palette_item_title", {width = gui.px(left_w), height = gui.px(16), shrink = 0}, {text_color = pal_alpha(theme.row_text, opacity), font_size = 13}, row.title)
				gui.node_close(ui)
				if len(row.subtitle) > 0 {
					gui.node_open(ui, "palette_item_sub", {width = gui.px(left_w), height = gui.px(14), shrink = 0}, {text_color = pal_alpha(theme.row_sub_text, opacity), font_size = 11}, row.subtitle)
					gui.node_close(ui)
				}
				gui.node_close(ui) // txt

				if sc_w > 0 {
					sc_style := gui.Style {
						width       = gui.px(sc_w),
						height      = gui.px(20),
						align_items = .Center,
						justify     = .Center,
						shrink      = 0,
					}
					gui.node_open(ui, "palette_item_sc", sc_style, {bg = pal_alpha(theme.keycap_bg, opacity), radius = 4})
					gui.node_open(ui, "palette_item_sc_text", {}, {text_color = pal_alpha(theme.shortcut_color, opacity), font_size = 11}, row.shortcut)
					gui.node_close(ui)
					gui.node_close(ui)
				}

				gui.node_close(ui) // item
			}
		}
		if bot_sp > 0 {
			gui.node_open(ui, "palette_bot_sp", {width = gui.px(1), height = gui.px(bot_sp), shrink = 0}, {})
			gui.node_close(ui)
		}
		gui.node_close(ui) // rows
	}
	gui.node_close(ui) // list

	// Footer hints
	if len(props.hints) > 0 {
		gui.node_open(ui, "palette_fsep", {width = gui.px(pw), height = gui.px(1), shrink = 0}, {bg = pal_alpha(theme.sep_color, opacity)})
		gui.node_close(ui)

		foot_style := gui.Style {
			width       = gui.px(pw),
			height      = gui.px(PAL_FOOTER_H),
			padding     = {left = gui.px(14), right = gui.px(14)},
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(14),
			shrink      = 0,
		}
		gui.node_open(ui, "palette_footer", foot_style, {})
		for hnt, i in props.hints {
			gui.node_open(ui, "palette_hint", {direction = .Row, align_items = .Center, column_gap = gui.px(6), height = gui.px(20), shrink = 0}, {}, key = u64(i + 1))
			if len(hnt.key) > 0 {
				kw := max(f32(20), gui.measure_text(ui, hnt.key, 10).x + 10)
				gui.node_open(ui, "palette_hk", {width = gui.px(kw), height = gui.px(18), align_items = .Center, justify = .Center, shrink = 0}, {bg = pal_alpha(theme.keycap_bg, opacity), radius = 4})
				gui.node_open(ui, "palette_hk_text", {}, {text_color = pal_alpha(theme.keycap_text, opacity), font_size = 10}, hnt.key)
				gui.node_close(ui)
				gui.node_close(ui)
			}
			if len(hnt.label) > 0 {
				gui.node_open(ui, "palette_hl", {shrink = 0}, {text_color = pal_alpha(theme.row_sub_text, opacity), font_size = 11}, hnt.label)
				gui.node_close(ui)
			}
			gui.node_close(ui)
		}
		gui.node_close(ui)
	}

	return
}
