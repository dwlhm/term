package gui_widgets

// Generic modal command palette aligned with FocusSearch (9s), three floating
// parts in one column under a scrim:
//   - Search capsule (Base, 32px pill, accent ring) with a lens and the query.
//   - List card (12px radius, bevel, dark outline) of sectioned, virtualized
//     rows. Only the selected row shows its subtitle. Without rows it is a
//     single line of empty text.
//   - Right-aligned hint pills (30px tall) with inline keycaps.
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
	subtitle: string, // shown while the row is selected
	shortcut: string,
}

Palette_Hint :: struct {
	key:   string,
	label: string,
}

// A zero field takes its value from PALETTE_THEME_DEFAULT.
Palette_Theme :: struct {
	scrim_bg:          gui.Color,
	panel_bg:          gui.Color,
	panel_border:      gui.Color,
	panel_top_hl:      gui.Color,
	panel_bottom_sh:   gui.Color,
	panel_shadow:      gui.Shadow,
	panel_outline:     gui.Color, // 1px ring just outside the list card
	input_bg:          gui.Color,
	input_ring:        gui.Color,
	input_shadow:      gui.Shadow,
	input_icon:        gui.Color,
	input_text:        gui.Color,
	placeholder_color: gui.Color,
	selection_color:   gui.Color,
	sep_color:         gui.Color, // not drawn: the parts float apart, without separators
	header_color:      gui.Color,
	row_text:          gui.Color,
	row_sub_text:      gui.Color,
	row_hover_bg:      gui.Color,
	row_selected_bg:   gui.Color,
	row_selected_bdr:  gui.Color, // 0 = no border
	shortcut_color:    gui.Color,
	empty_color:       gui.Color,
	hint_bg:           gui.Color,
	hint_border:       gui.Color,
	hint_top_hl:       gui.Color,
	hint_shadow:       gui.Shadow,
	hint_text:         gui.Color,
	keycap_bg:         gui.Color,
	keycap_text:       gui.Color,
	width:             f32,
	radius:            f32,
	top:               f32, // from the top of the window to the search capsule
}

PALETTE_THEME_DEFAULT :: Palette_Theme {
	scrim_bg          = 0x11111B9E, // Catppuccin Mocha crust, 62%
	panel_bg          = 0x24253AFF,
	panel_border      = 0xFFFFFF12, // 0.07
	panel_top_hl      = 0xFFFFFF17, // 0.09
	panel_bottom_sh   = 0x00000059, // 0.35, as on the dialog card
	panel_shadow      = {offset = {0, 14}, blur = 36, color = 0x00000099},
	panel_outline     = 0x00000080,
	input_bg          = 0x1E1E2EFF, // base
	input_ring        = 0x89B4FAFF, // blue
	input_shadow      = {offset = {0, 8}, blur = 24, color = 0x00000080},
	input_icon        = 0xA6ADC8FF, // subtext0
	input_text        = 0xCDD6F4FF, // text
	placeholder_color = 0x7F849CFF, // overlay1
	selection_color   = 0x89B4FA59, // blue 35%
	sep_color         = 0x313244FF, // surface0
	header_color      = 0x7F849CFF, // overlay1
	row_text          = 0xCDD6F4FF, // text
	row_sub_text      = 0xA6ADC8FF, // subtext0
	row_hover_bg      = 0xFFFFFF0A,
	row_selected_bg   = 0x3B3D55FF,
	shortcut_color    = 0xA6ADC8FF, // subtext0
	empty_color       = 0xBAC2DEFF, // subtext1
	hint_bg           = 0x313244FF, // surface0
	hint_border       = 0xFFFFFF0F, // 0.06
	hint_top_hl       = 0xFFFFFF17, // 0.09
	hint_shadow       = {offset = {0, 4}, blur = 14, color = 0x00000066},
	hint_text         = 0xCDD6F4FF, // text
	keycap_bg         = 0x45475AFF, // surface1
	keycap_text       = 0xCDD6F4FF, // text
	width             = 520,
	radius            = 12,
	top               = 60,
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
	panel_rect:      gui.Layout_Rect, // where its parts are on screen, zero before they have been
}

@(private = "file")
Palette_State :: struct {
	scroll:         f32,
	last_selected:  int,
	last_list_h:    f32,
	last_row_count: int,
	focus_inited:   bool,
}

@(private = "file")
PAL_GAP :: f32(8) // between the capsule, the card and the hints
@(private = "file")
PAL_MARGIN :: f32(16) // kept free at the window's edges
@(private = "file")
PAL_MIN_W :: f32(200)
@(private = "file")
PAL_TRANSPARENT :: gui.Color(0xFFFFFF00) // not 0, which text_field takes for its default

@(private = "file")
PAL_INPUT_H :: f32(32)
@(private = "file")
PAL_INPUT_RING_W :: f32(1.5)
@(private = "file")
PAL_INPUT_TEXT_X :: f32(25) // the field pads 8 more: 12 + 13 (icon) + 8 to the text
@(private = "file")
PAL_INPUT_TEXT_RIGHT :: f32(4)
@(private = "file")
PAL_LENS_RING :: f32(10)
@(private = "file")
PAL_LENS_RING_W :: f32(1.5)
@(private = "file")
PAL_LENS_AT :: [2]f32{13, 10}
@(private = "file")
PAL_LENS_HANDLE_AT :: [2]f32{21, 18}
@(private = "file")
PAL_LENS_HANDLE_W :: f32(2)
@(private = "file")
PAL_LENS_HANDLE_DOTS :: 3

@(private = "file")
PAL_CARD_PAD :: f32(5)
@(private = "file")
PAL_ROW_H :: f32(32)
@(private = "file")
PAL_HDR_H :: f32(26)
@(private = "file")
PAL_ROW_GAP :: f32(1)
@(private = "file")
PAL_ROW_PAD_X :: f32(10)
@(private = "file")
PAL_ROW_TEXT_GAP :: f32(10)
@(private = "file")
PAL_ROW_RADIUS :: f32(8)
@(private = "file")
PAL_ROW_FONT :: f32(13)
@(private = "file")
PAL_ROW_SUB_FONT :: f32(12)
@(private = "file")
PAL_HDR_FONT :: f32(11)
@(private = "file")
PAL_LIST_MAX_H :: 6 * PAL_ROW_H + 5 * PAL_ROW_GAP // six rows
@(private = "file")
PAL_EMPTY_H :: f32(44)

@(private = "file")
PAL_HINT_H :: f32(30)
@(private = "file")
PAL_HINT_FONT :: f32(11)
@(private = "file")
PAL_KEYCAP_H :: f32(20)
@(private = "file")
PAL_KEYCAP_FONT :: f32(10)

@(private = "file")
pal_shadow_unset :: proc "contextless" (s: gui.Shadow) -> bool {
	return s == gui.Shadow{}
}

@(private = "file")
pal_theme_resolve :: proc(t: Palette_Theme) -> Palette_Theme {
	t := t
	def := PALETTE_THEME_DEFAULT
	if t.scrim_bg == 0 do t.scrim_bg = def.scrim_bg
	if t.panel_bg == 0 do t.panel_bg = def.panel_bg
	if t.panel_border == 0 do t.panel_border = def.panel_border
	if t.panel_top_hl == 0 do t.panel_top_hl = def.panel_top_hl
	if t.panel_bottom_sh == 0 do t.panel_bottom_sh = def.panel_bottom_sh
	if pal_shadow_unset(t.panel_shadow) do t.panel_shadow = def.panel_shadow
	if t.panel_outline == 0 do t.panel_outline = def.panel_outline
	if t.input_bg == 0 do t.input_bg = def.input_bg
	if t.input_ring == 0 do t.input_ring = def.input_ring
	if pal_shadow_unset(t.input_shadow) do t.input_shadow = def.input_shadow
	if t.input_icon == 0 do t.input_icon = def.input_icon
	if t.input_text == 0 do t.input_text = def.input_text
	if t.placeholder_color == 0 do t.placeholder_color = def.placeholder_color
	if t.selection_color == 0 do t.selection_color = def.selection_color
	if t.sep_color == 0 do t.sep_color = def.sep_color
	if t.header_color == 0 do t.header_color = def.header_color
	if t.row_text == 0 do t.row_text = def.row_text
	if t.row_sub_text == 0 do t.row_sub_text = def.row_sub_text
	if t.row_hover_bg == 0 do t.row_hover_bg = def.row_hover_bg
	if t.row_selected_bg == 0 do t.row_selected_bg = def.row_selected_bg
	if t.shortcut_color == 0 do t.shortcut_color = def.shortcut_color
	if t.empty_color == 0 do t.empty_color = def.empty_color
	if t.hint_bg == 0 do t.hint_bg = def.hint_bg
	if t.hint_border == 0 do t.hint_border = def.hint_border
	if t.hint_top_hl == 0 do t.hint_top_hl = def.hint_top_hl
	if pal_shadow_unset(t.hint_shadow) do t.hint_shadow = def.hint_shadow
	if t.hint_text == 0 do t.hint_text = def.hint_text
	if t.keycap_bg == 0 do t.keycap_bg = def.keycap_bg
	if t.keycap_text == 0 do t.keycap_text = def.keycap_text
	if t.width == 0 do t.width = def.width
	if t.radius == 0 do t.radius = def.radius
	if t.top == 0 do t.top = def.top
	return t
}

@(private = "file")
pal_row_height :: proc "contextless" (kind: Palette_Row_Kind) -> f32 {
	return PAL_HDR_H if kind == .Header else PAL_ROW_H
}

palette :: proc(ui: ^gui.Ui, props: Palette_Props, key: u64 = 0, loc := #caller_location) -> (res: Palette_Result) {
	if ui == nil do return
	theme := pal_theme_resolve(props.theme)

	scrim_style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(ui.width),
		height   = gui.px(ui.height),
	}
	scrim_vis := gui.Visual {
		bg      = theme.scrim_bg,
		opacity = min(props.opacity, 1) if props.opacity > 0 else f32(1),
		flags   = {.Hit, .Modal},
	}
	root := gui.node_open(ui, "palette", scrim_style, scrim_vis, key = key, loc = loc)
	defer gui.node_close(ui)
	if .Clicked in gui.response(ui, root) do res.scrim_clicked = true

	st := gui.state(ui, root, Palette_State)
	if st == nil do return

	pw := min(theme.width, max(PAL_MIN_W, ui.width - 2 * PAL_MARGIN))
	stack_style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(math.floor((ui.width - pw) * 0.5)), top = gui.px(theme.top)},
		width       = gui.px(pw),
		direction   = .Column,
		row_gap     = gui.px(PAL_GAP),
		align_items = .End,
	}
	// It takes the clicks between its parts, so that a near miss does not close.
	stack := gui.node_open(ui, "palette_stack", stack_style, {flags = {.Hit, .Reads_Size}})
	res.panel_rect, _ = gui.node_rect(ui, stack)
	defer gui.node_close(ui)

	pal_input(ui, props, &theme, st, pw, &res)
	if len(props.rows) == 0 {
		pal_empty(ui, props.empty_text, &theme, pw)
	} else {
		pal_list(ui, props, &theme, st, pw, &res)
	}
	pal_hints(ui, props.hints, &theme)
	return
}

@(private = "file")
pal_input :: proc(ui: ^gui.Ui, props: Palette_Props, theme: ^Palette_Theme, st: ^Palette_State, pw: f32, res: ^Palette_Result) {
	capsule_style := gui.Style {
		width       = gui.px(pw),
		height      = gui.px(PAL_INPUT_H),
		align_items = .Center,
		shrink      = 0,
	}
	capsule_vis := gui.Visual {
		bg           = theme.input_bg,
		border_color = theme.input_ring,
		border_width = PAL_INPUT_RING_W,
		radius       = PAL_INPUT_H / 2,
		shadow       = theme.input_shadow,
	}
	capsule := gui.node_open(ui, "palette_input", capsule_style, capsule_vis)
	defer gui.node_close(ui)

	if props.query != nil {
		// The capsule draws the box; the field in it only has the text.
		opts := Text_Field_Options {
			placeholder       = props.placeholder,
			max_len           = 256,
			style             = {
				grow      = 1,
				min_width = gui.px(0),
				margin    = {left = gui.px(PAL_INPUT_TEXT_X), right = gui.px(PAL_INPUT_TEXT_RIGHT)},
			},
			bg                = PAL_TRANSPARENT,
			border_color      = PAL_TRANSPARENT,
			focus_ring        = PAL_TRANSPARENT,
			text_color        = theme.input_text,
			placeholder_color = theme.placeholder_color,
			selection_color   = theme.selection_color,
			caret_color       = theme.input_text,
			caret_width       = 1,
			font_size         = PAL_ROW_FONT,
		}
		if .Changed in text_field(ui, props.query, opts) do res.query_changed = true
		if capsule != gui.NONE && ui.frames[ui.cur].tree.count > int(capsule) + 1 {
			field := capsule + 1
			// A press beside the field leaves nothing focused, and the keys would
			// go nowhere.
			if !st.focus_inited || props.focus_query || ui.focus == 0 {
				gui.focus_set(ui, field)
				st.focus_inited = true
			}
			pal_keys(ui, field, props, res)
		}
	}

	lens_ring := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(PAL_LENS_AT.x), top = gui.px(PAL_LENS_AT.y)},
		width    = gui.px(PAL_LENS_RING),
		height   = gui.px(PAL_LENS_RING),
	}
	if box(ui, lens_ring, {border_color = theme.input_icon, border_width = PAL_LENS_RING_W, radius = PAL_LENS_RING / 2}) {}
	for i in 0 ..< PAL_LENS_HANDLE_DOTS {
		dot := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(PAL_LENS_HANDLE_AT.x + f32(i)), top = gui.px(PAL_LENS_HANDLE_AT.y + f32(i))},
			width    = gui.px(PAL_LENS_HANDLE_W),
			height   = gui.px(PAL_LENS_HANDLE_W),
		}
		if box(ui, dot, {bg = theme.input_icon, radius = PAL_LENS_HANDLE_W / 2}, key = u64(i)) {}
	}
}

@(private = "file")
pal_keys :: proc(ui: ^gui.Ui, field: u32, props: Palette_Props, res: ^Palette_Result) {
	if composing, _ := gui.preedit(ui); len(composing) > 0 do return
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

// pal_card_open opens the card's clipped content box; pal_card_close ends it.
@(private = "file")
pal_card_open :: proc(ui: ^gui.Ui, theme: ^Palette_Theme, pw, height: f32) {
	gui.node_open(ui, "palette_card", {width = gui.px(pw), height = gui.px(height), shrink = 0}, {})
	card_style := gui.Style {
		width       = gui.px(pw),
		height      = gui.px(height),
		justify     = .Center,
		align_items = .Center,
		shrink      = 0,
	}
	card_vis := gui.Visual {
		bg            = theme.panel_bg,
		top_highlight = theme.panel_top_hl,
		bottom_shade  = theme.panel_bottom_sh,
		border_color  = theme.panel_border,
		border_width  = 1,
		radius        = theme.radius,
		shadow        = theme.panel_shadow,
		flags         = {.Clip},
	}
	gui.node_open(ui, "palette_panel", card_style, card_vis)
}

@(private = "file")
pal_card_close :: proc(ui: ^gui.Ui, theme: ^Palette_Theme, pw, height: f32) {
	gui.node_close(ui) // palette_panel
	// Outside the panel, which clips; after it, to lie over its shadow.
	outline := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(-1), top = gui.px(-1)},
		width    = gui.px(pw + 2),
		height   = gui.px(height + 2),
	}
	if box(ui, outline, {border_color = theme.panel_outline, border_width = 1, radius = theme.radius + 1}) {}
	gui.node_close(ui) // palette_card
}

@(private = "file")
pal_empty :: proc(ui: ^gui.Ui, text: string, theme: ^Palette_Theme, pw: f32) {
	pal_card_open(ui, theme, pw, PAL_EMPTY_H)
	label(ui, text if len(text) > 0 else "No results", theme.empty_color, PAL_ROW_FONT)
	pal_card_close(ui, theme, pw, PAL_EMPTY_H)
}

@(private = "file")
pal_list :: proc(ui: ^gui.Ui, props: Palette_Props, theme: ^Palette_Theme, st: ^Palette_State, pw: f32, res: ^Palette_Result) {
	// Total height and the selected row's span.
	total_h, sel_top, sel_bot: f32
	for r, i in props.rows {
		if i > 0 do total_h += PAL_ROW_GAP
		if i == props.selected do sel_top = total_h
		total_h += pal_row_height(r.kind)
		if i == props.selected do sel_bot = total_h
	}

	below := (PAL_GAP + PAL_HINT_H) if len(props.hints) > 0 else f32(0)
	room := ui.height - theme.top - PAL_INPUT_H - PAL_GAP - 2 * PAL_CARD_PAD - below - PAL_MARGIN
	list_h := min(total_h, PAL_LIST_MAX_H, max(room, PAL_ROW_H))
	max_scroll := max(f32(0), total_h - list_h)
	st.scroll = clamp(st.scroll, 0, max_scroll)
	sel_changed := props.selected != st.last_selected
	view_changed := list_h != st.last_list_h || len(props.rows) != st.last_row_count
	if (sel_changed || view_changed) && props.selected >= 0 && props.selected < len(props.rows) {
		if sel_top < st.scroll do st.scroll = sel_top
		if sel_bot > st.scroll + list_h do st.scroll = sel_bot - list_h
		st.scroll = clamp(st.scroll, 0, max_scroll)
	}
	st.last_selected = props.selected
	st.last_list_h = list_h
	st.last_row_count = len(props.rows)

	card_h := list_h + 2 * PAL_CARD_PAD
	inner_w := pw - 2 * PAL_CARD_PAD
	pal_card_open(ui, theme, pw, card_h)
	defer pal_card_close(ui, theme, pw, card_h)

	view_style := gui.Style {
		width     = gui.px(inner_w),
		height    = gui.px(list_h),
		direction = .Column,
		overflow  = {.Hidden, .Hidden},
		shrink    = 0,
	}
	view := gui.node_open(ui, "palette_list", view_style, {radius = PAL_ROW_RADIUS, flags = {.Clip}})
	defer gui.node_close(ui)
	st.scroll = clamp(st.scroll + gui.scroll_delta(ui, view).y, 0, max_scroll)

	rows_style := gui.Style {
		width  = gui.px(inner_w),
		height = gui.px(total_h),
		inset  = {top = gui.px(-st.scroll)},
		shrink = 0,
	}
	gui.node_open(ui, "palette_rows", rows_style, {})
	defer gui.node_close(ui)

	y: f32 = 0
	for r, i in props.rows {
		top := y
		bottom := top + pal_row_height(r.kind)
		y = bottom + PAL_ROW_GAP
		if bottom < st.scroll do continue
		if top > st.scroll + list_h do break
		if pal_row(ui, r, i, i == props.selected, theme, top, inner_w) {
			res.activated = true
			res.activated_index = i
			res.activated_id = r.id
		}
	}
}

// pal_row builds one row at top and reports a click on an item.
@(private = "file")
pal_row :: proc(ui: ^gui.Ui, r: Palette_Row, index: int, selected: bool, theme: ^Palette_Theme, top, width: f32) -> (clicked: bool) {
	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(0), top = gui.px(top)},
		width       = gui.px(width),
		height      = gui.px(pal_row_height(r.kind)),
		padding     = {left = gui.px(PAL_ROW_PAD_X), right = gui.px(PAL_ROW_PAD_X)},
		align_items = .Center,
	}
	if r.kind == .Header {
		gui.node_open(ui, "palette_hdr", style, {}, key = u64(index + 1))
		clipped_text(ui, r.title, theme.header_color, PAL_HDR_FONT, .Semi_Bold, {})
		gui.node_close(ui)
		return false
	}

	vis := gui.Visual {
		radius = PAL_ROW_RADIUS,
		cursor = .Pointer,
		flags  = {.Hit},
	}
	if selected {
		vis.bg = theme.row_selected_bg
		vis.border_color = theme.row_selected_bdr
		vis.border_width = 1
	}
	n := gui.node_open(ui, "palette_item", style, vis, key = u64(index + 1))
	defer gui.node_close(ui)
	resp := gui.response(ui, n)
	if !selected && .Hovered in resp {
		vis.bg = theme.row_hover_bg
		gui.node_set_visual(ui, n, vis)
	}

	// The gap is padding inside the clip: text is measured at regular weight,
	// so the medium title may run a little wider than its box.
	gap := gui.Sides{right = gui.px(PAL_ROW_TEXT_GAP)}
	with_sub := selected && len(r.subtitle) > 0
	clipped_text(ui, r.title, theme.row_text, PAL_ROW_FONT, .Medium, {grow = 0 if with_sub else 1, padding = gap})
	if with_sub {
		clipped_text(ui, r.subtitle, theme.row_sub_text, PAL_ROW_SUB_FONT, .Regular, {grow = 1, basis = gui.px(0), padding = gap})
	}
	if len(r.shortcut) > 0 do label(ui, r.shortcut, theme.shortcut_color, PAL_ROW_SUB_FONT)
	return .Clicked in resp
}

@(private = "file")
pal_hints :: proc(ui: ^gui.Ui, hints: []Palette_Hint, theme: ^Palette_Theme) {
	if len(hints) == 0 do return
	gui.node_open(ui, "palette_hints", {column_gap = gui.px(PAL_GAP), shrink = 0}, {})
	defer gui.node_close(ui)
	for h, i in hints {
		pill_style := gui.Style {
			height      = gui.px(PAL_HINT_H),
			padding     = {left = gui.px(12), right = gui.px(5 if len(h.key) > 0 else 12)},
			column_gap  = gui.px(8),
			align_items = .Center,
			shrink      = 0,
		}
		pill_vis := gui.Visual {
			bg            = theme.hint_bg,
			top_highlight = theme.hint_top_hl,
			border_color  = theme.hint_border,
			border_width  = 1,
			radius        = PAL_HINT_H / 2,
			shadow        = theme.hint_shadow,
		}
		gui.node_open(ui, "palette_hint", pill_style, pill_vis, key = u64(i + 1))
		if len(h.label) > 0 do label(ui, h.label, theme.hint_text, PAL_HINT_FONT)
		if len(h.key) > 0 {
			cap_style := gui.Style {
				min_width   = gui.px(PAL_KEYCAP_H),
				height      = gui.px(PAL_KEYCAP_H),
				padding     = {left = gui.px(6), right = gui.px(6)},
				align_items = .Center,
				justify     = .Center,
				shrink      = 0,
			}
			if box(ui, cap_style, {bg = theme.keycap_bg, radius = PAL_KEYCAP_H / 2}) {
				label(ui, h.key, theme.keycap_text, PAL_KEYCAP_FONT)
			}
		}
		gui.node_close(ui)
	}
}
