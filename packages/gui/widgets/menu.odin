package gui_widgets

// Floating menu: rows of actions, separators and colour swatches beside an
// anchor, e.g. the button that opened it.
//
//	if menu_open {
//		res := w.menu(ui, {anchor = anchor, items = items[:]})
//		if res.activated do run(res.item_id)
//		if res.activated || res.closed do menu_open = false
//	}
//
// Contract notes:
//   - The caller owns the items and whether the menu is open: every result is
//     only reported, and the menu stays until the caller stops building it.
//   - Call it outside other layout and after what it covers: it is a clear Modal
//     backdrop over ui.width x ui.height from the top left of its parent.
//   - It holds the focus while it is built. A menu built after it (a submenu,
//     anchored to the item_rect of the row that opened it, with another key)
//     takes over focus and pointer until it is gone.
//   - Up and Down skip separators and wrap around, Left and Right move along
//     the swatches, Right opens a submenu row, Enter activates, Esc closes.
//   - Rows that do not fit the window scroll.

import "core:math"
import gui ".."

Menu_Theme :: struct {
	bg:                   gui.Color,
	border:               gui.Color,
	top_highlight:        gui.Color,
	bottom_shade:         gui.Color,
	shadow:               gui.Shadow,
	row_current_bg:       gui.Color, // the row the pointer or the keyboard is on
	text:                 gui.Color,
	danger_text:          gui.Color,
	separator:            gui.Color,
	keycap_bg:            gui.Color,
	keycap_text:          gui.Color,
	keycap_top_highlight: gui.Color,
	keycap_bottom_shade:  gui.Color,
	swatch_ring:          gui.Color, // around the swatch in use
	swatch_current_ring:  gui.Color, // around the one Enter picks

	width:                f32, // <= 0 uses the default
	radius:               f32,
	font_size:            f32, // <= 0 uses the default
}

MENU_THEME_DEFAULT :: Menu_Theme {
	bg                   = 0x24253AFF,
	border               = 0xFFFFFF12, // 0.07
	top_highlight        = 0xFFFFFF17, // 0.09
	bottom_shade         = 0x00000059, // 0.35
	shadow               = {offset = {0, 14}, blur = 36, color = 0x00000099},
	row_current_bg       = 0x313244FF,
	text                 = 0xCDD6F4FF,
	danger_text          = 0xF38BA8FF,
	separator            = 0x45475AFF,
	keycap_bg            = 0x45475AFF,
	keycap_text          = 0xCDD6F4FF,
	keycap_top_highlight = 0xFFFFFF14, // 0.08
	keycap_bottom_shade  = 0x00000059, // 0.35
	swatch_ring          = 0xCDD6F4FF,
	swatch_current_ring  = 0xCDD6F480,
	width                = 200,
	radius               = 10,
	font_size            = 12,
}

Menu_Item_Kind :: enum u8 {
	Action,
	Swatches, // a label and a row of colours to pick from
	Separator,
}

Menu_Item :: struct {
	kind:     Menu_Item_Kind,
	id:       u64, // the caller's; only reported back
	label:    string,

	// Action
	shortcut: string, // shown in a keycap; "" = none
	danger:   bool,
	submenu:  bool, // shows a chevron; opening the submenu is the caller's

	// Swatches
	swatches: []gui.Color,
	swatch:   gui.Color, // the one in use, 0 = none
}

Menu_Props :: struct {
	anchor: gui.Layout_Rect, // in window pixels; a point has no size
	items:  []Menu_Item,
	theme:  Menu_Theme, // all zero uses MENU_THEME_DEFAULT
}

Menu_Result :: struct {
	activated:    bool, // a click, Enter, or a picked swatch
	item_id:      u64,
	item_index:   int,
	item_rect:    gui.Layout_Rect, // of the activated row
	swatch_index: int, // -1 = the row is not a swatch row
	swatch_color: gui.Color,
	closed:       bool, // Esc, or a press outside the menu
}

@(private = "file")
WINDOW_MARGIN :: f32(8)
@(private = "file")
ANCHOR_GAP :: f32(6)
@(private = "file")
PAD :: f32(5)
@(private = "file")
BORDER_W :: f32(1)

@(private = "file")
ROW_H :: f32(28)
@(private = "file")
ROW_GAP :: f32(1)
@(private = "file")
ROW_RADIUS :: f32(6)
@(private = "file")
ROW_PAD_LEFT :: f32(9)
@(private = "file")
ROW_PAD_RIGHT :: f32(5)
@(private = "file")
ROW_COLUMN_GAP :: f32(6)

@(private = "file")
SEPARATOR_LINE :: f32(1)
@(private = "file")
SEPARATOR_MARGIN_X :: f32(4)
@(private = "file")
SEPARATOR_MARGIN_Y :: f32(3)

@(private = "file")
KEYCAP_H :: f32(18)
@(private = "file")
KEYCAP_PAD_X :: f32(5)
@(private = "file")
KEYCAP_FONT :: f32(10)

@(private = "file")
SWATCH_CELL_W :: f32(22) // less when the row has no room
@(private = "file")
SWATCH_RING :: f32(20)
@(private = "file")
SWATCH_RING_W :: f32(1.5)
@(private = "file")
SWATCH_DOT :: f32(14)
@(private = "file")
SWATCH_LABEL_MIN_W :: f32(40)

@(private = "file")
Menu_State :: struct {
	current: int, // index of the highlighted item, -1 = none
	swatch:  int, // the highlighted swatch, when current is a swatch row
	offset:  f32, // pixels the rows are scrolled
	mouse:   [2]f32, // a resting pointer leaves the highlight to the keyboard
}

menu :: proc(ui: ^gui.Ui, props: Menu_Props, key: u64 = 0, loc := #caller_location) -> (res: Menu_Result) {
	res.swatch_index = -1
	theme := menu_theme_resolve(props.theme)

	backdrop := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(ui.width),
		height   = gui.px(ui.height),
	}
	root := gui.node_open(ui, "menu", backdrop, {flags = {.Hit, .Focusable, .Modal}}, key = key, loc = loc)
	defer gui.node_close(ui)
	st := gui.state(ui, root, Menu_State)
	if st == nil do return

	r := gui.response(ui, root)
	mouse := gui.mouse_pos(ui)
	if _, on_screen := gui.node_rect(ui, root); !on_screen {
		st^ = {current = -1, mouse = mouse}
	}
	if .Focused not_in r do gui.focus_set(ui, root)
	if gui.mouse_pressed(ui) && .Hovered in r do res.closed = true

	// The caller may have changed the items since the last frame.
	if st.current < 0 || st.current >= len(props.items) || props.items[st.current].kind == .Separator {
		current_set(st, props.items, item_step(props.items, -1, 1))
	}

	content_h := content_height(props.items)
	rect := panel_place(props.anchor, {theme.width, content_h}, {ui.width, ui.height})
	style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(rect.x), top = gui.px(rect.y)},
		width    = gui.px(rect.w),
		height   = gui.px(rect.h),
		overflow = {.Hidden, .Hidden},
	}
	visual := gui.Visual {
		bg            = theme.bg,
		top_highlight = theme.top_highlight,
		bottom_shade  = theme.bottom_shade,
		border_color  = theme.border,
		border_width  = BORDER_W,
		radius        = theme.radius,
		shadow        = theme.shadow,
		flags         = {.Hit, .Clip},
	}
	panel := gui.node_open(ui, "menu_panel", style, visual)
	defer gui.node_close(ui)

	wheel := gui.scroll_delta(ui, panel).y
	max_offset := max(content_h - rect.h, 0)
	st.offset = clamp(st.offset + wheel, 0, max_offset)

	// Rows have known heights, so the one under the pointer is known before any
	// is built and the highlight is right in this very frame.
	if (mouse != st.mouse || wheel != 0 || gui.mouse_pressed(ui)) && contains(rect, mouse) {
		if i := item_at(props.items, mouse.y - rect.y + st.offset); i >= 0 {
			if i != st.current do current_set(st, props.items, i)
			if s := swatch_at(&props.items[i], rect.w - 2 * PAD, mouse.x - rect.x - PAD); s >= 0 do st.swatch = s
		}
	}
	st.mouse = mouse

	if composing, _ := gui.preedit(ui); len(composing) == 0 {
		if menu_keys(ui, root, st, props.items, &res) {
			top := item_top(props.items, st.current)
			st.offset = min(max(st.offset, top + ROW_H + PAD - rect.h), top - PAD)
			st.offset = clamp(st.offset, 0, max_offset)
		}
	}

	rows := gui.Style {
		direction = .Column,
		width     = gui.px(rect.w),
		height    = gui.px(content_h),
		shrink    = 0,
		inset     = {top = gui.px(-st.offset)},
		padding   = {left = gui.px(PAD), right = gui.px(PAD), top = gui.px(PAD), bottom = gui.px(PAD)},
		row_gap   = gui.px(ROW_GAP),
	}
	if box(ui, rows) {
		for &item, i in props.items {
			switch item.kind {
			case .Separator:
				line := gui.Style {
					height = gui.px(SEPARATOR_LINE),
					shrink = 0,
					margin = {
						left   = gui.px(SEPARATOR_MARGIN_X),
						right  = gui.px(SEPARATOR_MARGIN_X),
						top    = gui.px(SEPARATOR_MARGIN_Y),
						bottom = gui.px(SEPARATOR_MARGIN_Y),
					},
				}
				if box(ui, line, {bg = theme.separator}, key = u64(i)) {}
			case .Action:
				if action_row(ui, &item, i, i == st.current, &theme) do item_activate(&res, &item, i)
			case .Swatches:
				if swatch_row(ui, &item, i, st, rect.w - 2 * PAD, &theme) {
					item_activate(&res, &item, i, st.swatch)
				}
			}
		}
	}
	if res.activated {
		top := item_top(props.items, res.item_index)
		res.item_rect = {rect.x + PAD, rect.y + top - st.offset, max(rect.w - 2 * PAD, 0), ROW_H}
	}
	return
}

@(private = "file")
menu_theme_resolve :: proc "contextless" (theme: Menu_Theme) -> Menu_Theme {
	def := MENU_THEME_DEFAULT
	if theme == {} do return def
	out := theme
	if out.width <= 0 do out.width = def.width
	if out.font_size <= 0 do out.font_size = def.font_size
	return out
}

// panel_place puts the menu right of the anchor with their tops level, on the
// left where the right has no room, and always inside the window.
@(private = "file")
panel_place :: proc "contextless" (anchor: gui.Layout_Rect, size, window: [2]f32) -> gui.Layout_Rect {
	w := clamp(size.x, 0, max(window.x - 2 * WINDOW_MARGIN, 0))
	h := clamp(size.y, 0, max(window.y - 2 * WINDOW_MARGIN, 0))
	right_most := max(window.x - WINDOW_MARGIN - w, 0)
	x := anchor.x + anchor.w + ANCHOR_GAP
	if left := anchor.x - ANCHOR_GAP - w; x > right_most && left >= WINDOW_MARGIN do x = left
	x = clamp(x, min(WINDOW_MARGIN, right_most), right_most)
	bottom_most := max(window.y - WINDOW_MARGIN - h, 0)
	y := clamp(anchor.y, min(WINDOW_MARGIN, bottom_most), bottom_most)
	return {math.floor(x), math.floor(y), w, h}
}

// ---------------------------------------------------------------------------
// Rows

@(private = "file")
item_height :: proc "contextless" (item: Menu_Item) -> f32 {
	return SEPARATOR_LINE + 2 * SEPARATOR_MARGIN_Y if item.kind == .Separator else ROW_H
}

// item_top is where item index starts, from the top of the unscrolled menu.
@(private = "file")
item_top :: proc "contextless" (items: []Menu_Item, index: int) -> f32 {
	y := PAD
	for i in 0 ..< index do y += item_height(items[i]) + ROW_GAP
	return y
}

@(private = "file")
content_height :: proc "contextless" (items: []Menu_Item) -> f32 {
	if len(items) == 0 do return 2 * PAD
	return item_top(items, len(items)) - ROW_GAP + PAD
}

// item_at is the item at y from the top of the unscrolled menu, or -1 between
// items and on a separator.
@(private = "file")
item_at :: proc "contextless" (items: []Menu_Item, y: f32) -> int {
	top := PAD
	for item, i in items {
		h := item_height(item)
		if y >= top && y < top + h do return -1 if item.kind == .Separator else i
		top += h + ROW_GAP
	}
	return -1
}

// item_step is the next item from index in direction dir (1 or -1) that is not
// a separator, around the ends, or -1 when there is none.
@(private = "file")
item_step :: proc "contextless" (items: []Menu_Item, index, dir: int) -> int {
	n := len(items)
	i := index
	for _ in 0 ..< n {
		i = (i + dir + n) % n
		if items[i].kind != .Separator do return i
	}
	return -1
}

@(private = "file")
current_set :: proc "contextless" (st: ^Menu_State, items: []Menu_Item, index: int) {
	st.current = index
	st.swatch = 0
	if index < 0 || items[index].kind != .Swatches do return
	for color, i in items[index].swatches do if color == items[index].swatch do st.swatch = i
}

@(private = "file")
item_activate :: proc "contextless" (res: ^Menu_Result, item: ^Menu_Item, index: int, swatch := -1) {
	res.activated = true
	res.item_id = item.id
	res.item_index = index
	res.swatch_index = swatch
	res.swatch_color = item.swatches[swatch] if swatch >= 0 else 0
}

// menu_keys reports whether the highlight moved.
@(private = "file")
menu_keys :: proc(ui: ^gui.Ui, root: u32, st: ^Menu_State, items: []Menu_Item, res: ^Menu_Result) -> (moved: bool) {
	for ev in gui.node_events(ui, root) {
		nav := nav_of(ev)
		if nav == .Escape {
			res.closed = true
			return
		}
		if nav == .None || st.current < 0 do continue

		item := &items[st.current]
		swatches := len(item.swatches) if item.kind == .Swatches else 0
		st.swatch = clamp(st.swatch, 0, max(swatches - 1, 0))
		switch nav {
		case .None, .Escape:
		case .Up, .Down:
			current_set(st, items, item_step(items, st.current, 1 if nav == .Down else -1))
			moved = true
		case .Left:
			st.swatch = max(st.swatch - 1, 0)
		case .Right:
			if item.kind == .Action && item.submenu {
				item_activate(res, item, st.current)
				return
			}
			st.swatch = min(st.swatch + 1, max(swatches - 1, 0))
		case .Enter:
			if item.kind == .Action {
				item_activate(res, item, st.current)
				return
			}
			if swatches > 0 {
				item_activate(res, item, st.current, st.swatch)
				return
			}
		}
	}
	return
}

@(private = "file")
row_style :: proc "contextless" () -> gui.Style {
	return {
		height      = gui.px(ROW_H),
		shrink      = 0,
		align_items = .Center,
		column_gap  = gui.px(ROW_COLUMN_GAP),
		padding     = {left = gui.px(ROW_PAD_LEFT), right = gui.px(ROW_PAD_RIGHT)},
	}
}

@(private = "file")
action_row :: proc(ui: ^gui.Ui, item: ^Menu_Item, index: int, current: bool, theme: ^Menu_Theme) -> (clicked: bool) {
	visual := gui.Visual {
		bg     = theme.row_current_bg if current else 0,
		radius = ROW_RADIUS,
		cursor = .Pointer,
		flags  = {.Hit},
	}
	n := gui.node_open(ui, "menu_item", row_style(), visual, key = u64(index))
	defer gui.node_close(ui)
	clipped_text(ui, item.label, theme.danger_text if item.danger else theme.text, theme.font_size, .Regular, {grow = 1})
	if len(item.shortcut) > 0 do menu_keycap(ui, item.shortcut, theme)
	if item.submenu do menu_keycap(ui, "›", theme)
	return .Clicked in gui.response(ui, n)
}

@(private = "file")
menu_keycap :: proc(ui: ^gui.Ui, s: string, theme: ^Menu_Theme, loc := #caller_location) {
	style := gui.Style {
		height      = gui.px(KEYCAP_H),
		min_width   = gui.px(KEYCAP_H),
		shrink      = 0,
		margin      = {left = gui.AUTO}, // to the right, also of a row without a label
		justify     = .Center,
		align_items = .Center,
		padding     = {left = gui.px(KEYCAP_PAD_X), right = gui.px(KEYCAP_PAD_X)},
	}
	visual := gui.Visual {
		bg            = theme.keycap_bg,
		top_highlight = theme.keycap_top_highlight,
		bottom_shade  = theme.keycap_bottom_shade,
		radius        = KEYCAP_H / 2,
	}
	if box(ui, style, visual, loc = loc) do label(ui, s, theme.keycap_text, KEYCAP_FONT)
}

// swatch_cell_width shares what the label leaves of a row width wide.
@(private = "file")
swatch_cell_width :: proc "contextless" (item: ^Menu_Item, width: f32) -> f32 {
	room := width - ROW_PAD_LEFT - ROW_PAD_RIGHT
	if len(item.label) > 0 do room -= SWATCH_LABEL_MIN_W + ROW_COLUMN_GAP
	return clamp(math.floor(room / f32(max(len(item.swatches), 1))), 1, SWATCH_CELL_W)
}

// swatch_at is the swatch at x from the left of a row width wide, or -1.
@(private = "file")
swatch_at :: proc "contextless" (item: ^Menu_Item, width, x: f32) -> int {
	if item.kind != .Swatches do return -1
	cell := swatch_cell_width(item, width)
	i := int(math.floor((x - (width - ROW_PAD_RIGHT - cell * f32(len(item.swatches)))) / cell))
	return i if i >= 0 && i < len(item.swatches) else -1
}

// swatch_row reports a click on a swatch, which is st.swatch by then.
@(private = "file")
swatch_row :: proc(ui: ^gui.Ui, item: ^Menu_Item, index: int, st: ^Menu_State, width: f32, theme: ^Menu_Theme) -> (clicked: bool) {
	current := index == st.current
	if box(ui, row_style(), {bg = theme.row_current_bg if current else 0, radius = ROW_RADIUS}, key = u64(index)) {
		clipped_text(ui, item.label, theme.text, theme.font_size, .Regular, {grow = 1})
		cell := swatch_cell_width(item, width)
		if box(ui, {shrink = 0, margin = {left = gui.AUTO}}) {
			for color, i in item.swatches {
				cell_style := gui.Style {
					width       = gui.px(cell),
					height      = gui.px(ROW_H),
					shrink      = 0,
					justify     = .Center,
					align_items = .Center,
				}
				n := gui.node_open(ui, "menu_swatch", cell_style, {cursor = .Pointer, flags = {.Hit}}, key = u64(i))
				defer gui.node_close(ui)
				if .Clicked in gui.response(ui, n) {
					st.swatch = i
					clicked = true
				}
				ring := gui.Visual {
					radius       = SWATCH_RING / 2,
					border_width = SWATCH_RING_W,
				}
				if color == item.swatch {
					ring.border_color = theme.swatch_ring
				} else if current && i == st.swatch {
					ring.border_color = theme.swatch_current_ring
				}
				ring_w := min(SWATCH_RING, cell)
				ring_style := gui.Style {
					width       = gui.px(ring_w),
					height      = gui.px(ring_w),
					shrink      = 0,
					justify     = .Center,
					align_items = .Center,
				}
				dot := min(SWATCH_DOT, max(cell - 2, 1))
				if box(ui, ring_style, ring) {
					if box(ui, {width = gui.px(dot), height = gui.px(dot), shrink = 0}, {bg = color, radius = dot / 2}) {}
				}
			}
		}
	}
	return
}
