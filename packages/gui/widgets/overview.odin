package gui_widgets

// Full-window card grid: a centred filter field on top, a scrolling grid of
// previews with their labels below them, and bars floating over the bottom
// corners: breadcrumbs on the left, key hints on the right.
//
//	res := w.overview(ui, {cards = cards[:], selected = &sel, esc = {"Close", "esc"}})
//	if res.activated do open(res.activated_id)
//	if res.esc_pressed do close()
//
// Contract notes:
//   - The caller owns the cards, strings, filter buffer and selection. A close,
//     menu or sub-label click is only reported; no card is removed here.
//   - Call it outside other layout: it covers ui.width x ui.height from the
//     top left of its parent, as a Modal backdrop. The top_inset pixels at the
//     top stay the host's: nothing is drawn there and no pointer input taken.
//   - It takes focus when it appears (the filter if there is one, else the
//     grid) and again whenever nothing has focus. Focus set on another node
//     afterwards, e.g. a menu on top, is left alone.
//   - Arrow keys, Enter and Esc work from the grid and from the filter. Left
//     and Right stay with the filter's caret while it holds text.
//   - Only rows near the viewport become nodes, so cost follows the window,
//     not the number of cards.
//   - Rename: while rename_id names a card, the field in its label holds the
//     focus and edits rename_buf in place. Enter and Esc are only reported; the
//     host ends the rename by clearing rename_id. Clicks elsewhere still count.
//   - Reorder: the host moves the card. drop_index is a gap in cards as passed:
//     the dragged card goes before cards[drop_index], or last at len(cards).
//     A drop outside the grid, or one that changes nothing, reports nothing.
//   - A click on a label opens the card at once, so a host that closes on it
//     never sees a double click; label_click_waits holds the first click back.
//   - Multi-select: a long press on a selectable card is only reported; the host
//     turns multi_select on and off and keeps each card's checked. While it is
//     on, a click anywhere on a selectable card but its sub-label reports
//     toggled, and no card can be dragged. Enter still opens the selected card.

import "core:math"
import "core:time"
import gui ".."
import keymap "../../keymap"

Overview_Theme :: struct {
	backdrop_bg:          gui.Color,

	// Cards
	preview_bg:           gui.Color,
	tile_bg:              gui.Color, // the inset tiles of a tinted preview
	card_border:          gui.Color,
	card_shadow:          gui.Shadow,
	card_selected_border: gui.Color, // also under the pointer
	card_selected_shadow: gui.Shadow,
	pill_bg:              gui.Color, // status pill, and the button of an empty grid
	pill_hover_bg:        gui.Color,
	pill_shadow:          gui.Shadow,
	button_bg:            gui.Color, // close and menu, and the outline of an action card
	button_hover_bg:      gui.Color,
	button_shadow:        gui.Shadow,

	// Text, from the strongest to the faintest
	text:                 gui.Color,
	text_soft:            gui.Color,
	text_muted:           gui.Color,
	text_faint:           gui.Color,
	badge_text:           gui.Color,

	// Filter
	field_bg:             gui.Color,
	field_border:         gui.Color,
	field_shadow:         gui.Shadow,
	field_icon:           gui.Color,

	// Floating bars
	bar_bg:               gui.Color,
	bar_hover_bg:         gui.Color,
	bar_border:           gui.Color,
	bar_shadow:           gui.Shadow,
	bar_divider:          gui.Color,
	keycap_bg:            gui.Color,

	// Bevels: light on the top edge, shade on the bottom one; 0 = none
	card_top_highlight:   gui.Color,
	card_bottom_shade:    gui.Color,
	pill_top_highlight:   gui.Color, // floating bars, and the button of an empty grid
	pill_bottom_shade:    gui.Color,
	status_top_highlight: gui.Color,
	button_top_highlight: gui.Color, // close and menu
	field_top_highlight:  gui.Color,
	field_bottom_shade:   gui.Color,
	keycap_top_highlight: gui.Color,
	keycap_bottom_shade:  gui.Color,

	card_radius:          f32,
	card_min_w:           f32, // cards are at least this wide while the window allows; <= 0 uses the default
	row_h:                f32, // a card with its label; <= 0 uses the default
	column_gap:           f32,
	row_gap:              f32,
	padding:              f32, // left and right of the grid
	title_font_size:      f32, // <= 0 uses the default
	sub_font_size:        f32, // <= 0 uses the default
}

OVERVIEW_THEME_DEFAULT :: Overview_Theme {
	backdrop_bg          = 0x18181BFF,
	preview_bg           = 0x27272AFF,
	tile_bg              = 0x27272AFF,
	card_border          = 0xFFFFFF0D,
	card_shadow          = {offset = {0, 6}, blur = 18, color = 0x00000073},
	card_selected_border = 0x60A5FAFF,
	card_selected_shadow = {offset = {0, 10}, blur = 28, color = 0x0000008C},
	pill_bg              = 0x3F3F46FF,
	pill_hover_bg        = 0x52525BFF,
	pill_shadow          = {offset = {0, 2}, blur = 6, color = 0x00000066},
	button_bg            = 0x52525BFF,
	button_hover_bg      = 0x71717AFF,
	button_shadow        = {offset = {0, 1}, blur = 4, color = 0x00000080},
	text                 = 0xF4F4F5FF,
	text_soft            = 0xD4D4D8FF,
	text_muted           = 0xA1A1AAFF,
	text_faint           = 0x71717AFF,
	badge_text           = 0x18181BFF,
	field_bg             = 0x27272AFF,
	field_border         = 0xFFFFFF12,
	field_shadow         = {offset = {0, 4}, blur = 14, color = 0x00000059},
	field_icon           = 0xA1A1AAFF,
	bar_bg               = 0x3F3F46F0,
	bar_hover_bg         = 0x52525BF0,
	bar_border           = 0xFFFFFF0F,
	bar_shadow           = {offset = {0, 4}, blur = 14, color = 0x00000066},
	bar_divider          = 0xFFFFFF1A,
	keycap_bg            = 0x52525BFF,
	card_top_highlight   = 0xFFFFFF1A, // 0.10
	card_bottom_shade    = 0x00000059, // 0.35
	pill_top_highlight   = 0xFFFFFF1F, // 0.12
	pill_bottom_shade    = 0x00000059, // 0.35
	status_top_highlight = 0xFFFFFF1A, // 0.10
	button_top_highlight = 0xFFFFFF24, // 0.14
	field_top_highlight  = 0xFFFFFF0F, // 0.06
	field_bottom_shade   = 0x00000040, // 0.25
	keycap_top_highlight = 0xFFFFFF1F, // 0.12
	keycap_bottom_shade  = 0x00000066, // 0.40
	card_radius          = 10,
	card_min_w           = 260,
	row_h                = 236,
	column_gap           = 20,
	row_gap              = 22,
	padding              = 24,
	title_font_size      = 12,
	sub_font_size        = 11,
}

Overview_Card :: struct {
	id:             u64, // unique among the cards of one frame

	// The label below the preview, one centred line: badge, icon, title, caption, sub_label.
	title:          string,
	icon:           gui.Image_Ref, // key != 0 draws an icon beside the title
	icon_letter:    Letter_Tile, // drawn instead without an icon
	title_in_badge: bool, // the title itself is a badge in badge_color
	badge:          string,
	badge_color:    gui.Color, // 0 uses the theme's pill_bg
	caption:        string,
	sub_label:      string, // clickable; "" = none

	// The preview: its pictures, or without any the lines subtitle and meta.
	subtitle:       string,
	meta:           string,
	images:         [4]gui.Image_Ref, // key 0 is a tile without a picture
	image_aspects:  [4]f32, // width / height; the preview shows the top left part that fits, 0 stretches the whole
	image_count:    int, // over 1 = inset tiles
	preview_tint:   gui.Color, // background of a preview that always has inset tiles; 0 = theme's preview_bg
	status_text:    string, // "" = no status pill
	status_color:   gui.Color, // 0 uses the theme's text
	closable:       bool,
	has_menu:       bool,
	is_action_card: bool, // an outline with a plus instead of a preview, e.g. a trailing "New" card
	draggable:      bool,
	accepts_drop:   bool, // a card can be dropped on the middle half of this one
	selectable:     bool, // reports long presses, and toggles while multi_select is on
	checked:        bool, // its check mark while multi_select is on
}

Overview_Crumb :: struct {
	label:       string,
	badge_color: gui.Color, // 0 = plain text
}

// Overview_Hint is an action and the key that does it; key may be "".
Overview_Hint :: struct {
	label: string,
	key:   string,
}

Overview_Props :: struct {
	top_inset:          f32, // left free for the host, e.g. for window buttons
	breadcrumbs:        []Overview_Crumb,
	filter:             ^[dynamic]u8, // text_field's value; nil = no filter
	filter_placeholder: string,
	cards:              []Overview_Card,
	selected:           ^int, // index into cards, < 0 = none; nil = no keyboard selection
	hints:              []Overview_Hint, // not clickable
	esc:                Overview_Hint, // where Esc goes; clickable, no label = no bar
	empty_title:        string,
	empty_primary:      Overview_Hint, // Enter while there are no cards; no label = none
	rename_id:          u64, // the card whose label is a text field; 0 = none
	rename_buf:         ^[dynamic]u8, // its text; required with rename_id
	label_click_waits:  bool, // a click on a label opens its card only once no second click came
	multi_select:       bool, // selectable cards wobble, show a check mark and toggle on a click
	non_modal:          bool, // leave pointer/wheel outside top_inset to sibling host chrome
	theme:              Overview_Theme, // all zero uses OVERVIEW_THEME_DEFAULT
}

Overview_Result :: struct {
	activated:             bool, // card clicked, or Enter on the selected one
	activated_id:          u64,
	activated_index:       int,
	closed:                bool,
	closed_id:             u64,
	menu_clicked:          bool,
	menu_id:               u64,
	sub_clicked:           bool,
	sub_id:                u64,
	breadcrumb_clicked:    int, // -1 = none
	hint_clicked:          int, // -1 = none
	esc_pressed:           bool, // Esc, or a click on the esc bar
	empty_primary_clicked: bool, // a click, or Enter while there are no cards
	filter_changed:        bool,
	menu_anchor:           gui.Layout_Rect, // the clicked menu button, else the selected card; empty without one
	rename_committed:      bool, // Enter in the rename field
	rename_cancelled:      bool, // Esc in it
	double_clicked_id:     u64, // card whose label was clicked twice; 0 = none
	reordered:             bool, // drag_id was dropped at drop_index
	drag_id:               u64, // the card that was dropped; 0 = none
	drop_index:            int,
	dropped_on_id:         u64, // the card drag_id was dropped on; 0 = none
	long_pressed:          bool, // a selectable card was held, outside multi_select
	long_pressed_id:       u64,
	toggled:               bool, // a selectable card was clicked during multi_select
	toggled_id:            u64,
}

// Card
@(private = "file")
LABEL_GAP :: f32(9) // preview to label
@(private = "file")
LABEL_PAD_X :: f32(2)
@(private = "file")
TITLE_GAP :: f32(4) // title to the text beside it
@(private = "file")
CARD_ICON_SIZE :: f32(14)
@(private = "file")
BADGE_GAP :: f32(7)
@(private = "file")
CARD_BORDER_W :: f32(1)
@(private = "file")
SELECTED_BORDER_W :: f32(2)
@(private = "file")
ACTION_BORDER_W :: f32(1.5)
@(private = "file")
PLUS_LENGTH :: f32(16)
@(private = "file")
PLUS_WIDTH :: f32(2)
@(private = "file")
FACE_PAD :: f32(12) // text of a preview without a picture
@(private = "file")
FACE_LINE_GAP :: f32(4)
@(private = "file")
TILES_INSET :: f32(8)
@(private = "file")
TILE_GAP :: f32(5)
@(private = "file")
TILE_RADIUS :: f32(6)

@(private = "file")
STATUS_H :: f32(20)
@(private = "file")
STATUS_INSET :: f32(10)
@(private = "file")
STATUS_PAD_X :: f32(8)
@(private = "file")
STATUS_GAP :: f32(6)
@(private = "file")
STATUS_DOT :: f32(7)
@(private = "file")
STATUS_FONT :: f32(10)

@(private = "file")
ICON_BUTTON :: f32(22)
@(private = "file")
ICON_INSET :: f32(6)
@(private = "file")
ICON_GAP :: f32(4)
@(private = "file")
ICON_DOT :: f32(3)
@(private = "file")
ICON_DOT_GAP :: f32(1)
@(private = "file")
ICON_CLOSE_FONT :: f32(14)

// Check mark of multi-select
@(private = "file")
CHECK_SIZE :: f32(20)
@(private = "file")
CHECK_INSET :: f32(8)
@(private = "file")
CHECK_RING_ALPHA :: gui.Color(0x99) // 0.60, so the bevel shows through

// Rename field, laid over the label
@(private = "file")
RENAME_H :: f32(24)
@(private = "file")
RENAME_BORDER_W :: f32(1.5)
@(private = "file")
RENAME_FIELD_PAD :: f32(8) // text_field's own, beside its text
@(private = "file")
DOUBLE_CLICK :: 400 * time.Millisecond

// Drag
@(private = "file")
DRAG_THRESHOLD :: f32(6)
@(private = "file")
DROP_LINE_W :: f32(2)
@(private = "file")
DROP_EDGE :: f32(0.25) // part of a card on each side that means beside it, not on it
@(private = "file")
DROP_TINT_ALPHA :: gui.Color(0x33) // 0.20
@(private = "file")
DRAGGED_OPACITY :: f32(0.5)

// Filter
@(private = "file")
HEADER_PAD_TOP :: f32(6)
@(private = "file")
HEADER_PAD_BOTTOM :: f32(16)
@(private = "file")
FILTER_W :: f32(400)
@(private = "file")
FILTER_H :: f32(30)
@(private = "file")
FILTER_FONT :: f32(13)
@(private = "file")
FILTER_FOCUS_W :: f32(1.5)
@(private = "file")
FILTER_TEXT_X :: f32(25) // the field pads 8 more: 12 + 13 (icon) + 8 to the text
@(private = "file")
FILTER_TEXT_RIGHT :: f32(4)
@(private = "file")
LENS_RING :: f32(10)
@(private = "file")
LENS_RING_W :: f32(1.5)
@(private = "file")
LENS_AT :: [2]f32{13, 9}
@(private = "file")
LENS_HANDLE_AT :: [2]f32{21, 17}
@(private = "file")
LENS_HANDLE_W :: f32(2)
@(private = "file")
LENS_HANDLE_DOTS :: 3

// Top of the grid
@(private = "file")
GRID_PAD_TOP :: f32(14) // below the filter, so a wobbling card's corners are not clipped
@(private = "file")
MIST_H :: f32(36) // cards scrolled up dissolve in it

// Floating bars
@(private = "file")
BAR_H :: f32(30)
@(private = "file")
BAR_INSET :: f32(8)
@(private = "file")
BAR_GAP :: f32(8) // between bars, and between the things on one
@(private = "file")
BAR_PAD_TEXT :: f32(12) // beside text
@(private = "file")
BAR_PAD_BADGE :: f32(8) // beside a badge
@(private = "file")
BAR_PAD_KEY :: f32(5) // beside a keycap
@(private = "file")
BAR_FONT :: f32(11)
@(private = "file")
BAR_TEXT_MAX_W :: f32(240)
@(private = "file")
DIVIDER_H :: f32(14)
@(private = "file")
DIVIDER_MARGIN :: f32(2)
@(private = "file")
KEYCAP_H :: f32(20)
@(private = "file")
KEYCAP_PAD_X :: f32(6)
@(private = "file")
KEYCAP_FONT :: f32(10)

// Empty grid
@(private = "file")
EMPTY_GAP :: f32(14)
@(private = "file")
EMPTY_FONT :: f32(13)
@(private = "file")
EMPTY_BUTTON_FONT :: f32(12)

@(private = "file")
OVERSCAN_ROWS :: 1

@(private = "file")
TRANSPARENT :: gui.Color(0xFFFFFF00) // not 0, which text_field takes for its default
@(private = "file")
SELECTION_ALPHA :: gui.Color(0x59) // 0.35

@(private = "file")
Badge_Size :: struct {
	height, pad_x, radius, font: f32,
}
@(private = "file")
BADGE_CARD :: Badge_Size{18, 6, 5, 10}
@(private = "file")
BADGE_BAR :: Badge_Size{16, 5, 4, 9}

@(private = "file")
Overview_State :: struct { // fills gui.STATE_BYTES
	offset:               f32, // pixels the grid is scrolled from its top
	focus_filter:         bool, // where focus returns when nothing has it
	enter_pending:        bool, // Enter came with a filter edit: wait for the new cards
	dragging:             bool, // the pressed card has moved past the threshold
	multi_selecting:      bool, // multi_select as of the last frame
	cols:                 i32, // columns on screen, which arrow keys move by
	shown:                i32, // 1 + the selection last scrolled into view; 0 = none
	press_id:             u64, // draggable card under a held button; 0 = none
	press_at:             [2]f32,
	click_id:             u64, // card whose label was clicked last; 0 = none
	click_at:             time.Duration,
	rename_id:            u64, // the rename that has been given focus; 0 = none
	multi_select_started: time.Duration, // when multi_select last turned on
}

@(private)
Nav :: enum u8 {
	None,
	Left,
	Right,
	Up,
	Down,
	Enter,
	Escape,
}

@(private = "file")
Grid :: struct {
	cols, rows:   int,
	card:         [2]f32, // with its label
	title_h:      f32,
	pitch:        [2]f32, // from one card to the next
	left, top:    f32, // of the first card
	bottom:       f32, // room below the last row, clear of the floating bars
	total_h:      f32,
	view:         gui.Layout_Rect, // of the grid, in the window
	rename:       int, // index of the card being renamed, -1 = none
	rename_field: u32, // its field's node
}

// Drag is the card being dragged and what a drop here would do. Without a
// target both onto and slot are -1.
@(private = "file")
Drag :: struct {
	card:     int, // index, -1 = none
	onto:     int, // card it would drop on
	slot:     int, // or the gap between cards
	line:     gui.Layout_Rect, // marks slot, from the top left of the content
	released: bool, // the button is up: this frame drops it
}

overview :: proc(ui: ^gui.Ui, props: Overview_Props, key: u64 = 0, loc := #caller_location) -> (res: Overview_Result) {
	res.breadcrumb_clicked = -1
	res.hint_clicked = -1
	theme := theme_resolve(props.theme)
	count := len(props.cards)

	top := clamp(props.top_inset, 0, ui.height)
	root_style := gui.Style {
		direction = .Column,
		position  = .Absolute,
		inset     = {left = gui.px(0), top = gui.px(top)},
		width     = gui.px(ui.width),
		height    = gui.px(ui.height - top),
	}
	root_flags := gui.Node_Flags{.Hit, .Focusable}
	if !props.non_modal do root_flags += {.Modal}
	root := gui.node_open(ui, "overview", root_style, {bg = theme.backdrop_bg, flags = root_flags}, key = key, loc = loc)
	defer gui.node_close(ui)
	st := gui.state(ui, root, Overview_State)
	if st == nil do return

	_, on_screen := gui.node_rect(ui, root)
	if !on_screen do st^ = {focus_filter = true}
	if props.multi_select && !st.multi_selecting {
		st.multi_select_started = gui.frame_time(ui)
		st.press_id, st.dragging, st.click_id = 0, false, 0
	}
	st.multi_selecting = props.multi_select
	if props.selected != nil && props.selected^ >= count do props.selected^ = count - 1

	// Enter held back by a filter edit runs on the cards that edit led to.
	if st.enter_pending {
		st.enter_pending = false
		enter(&res, props)
	}

	renaming := rename_index(ui, props)
	field, field_focused := header(ui, props, &theme, &res)
	root_focused := .Focused in gui.response(ui, root)
	if renaming < 0 {
		if root_focused do st.focus_filter = false
		if field_focused do st.focus_filter = true

		// During an IME composition the keys belong to the input method.
		if composing, _ := gui.preedit(ui); len(composing) == 0 {
			keys_handle(ui, field if field_focused else root, field_focused, st, props, &res)
		}
	}

	rename_field := gui.NONE
	if count > 0 {
		rename_field = grid_build(ui, props, &theme, renaming, st, &res)
	} else {
		st.shown = 0
		st.press_id, st.dragging = 0, false
		empty_build(ui, props, &theme, &res)
	}
	breadcrumbs(ui, props, &theme, &res)
	footer(ui, props, &theme, &res)
	label_click_settle(ui, props, st, &res)

	if rename_field != gui.NONE {
		// Clicking outside the rename field commits the edit (unless Esc / Cancel was pressed).
		if st.rename_id == props.rename_id && gui.mouse_pressed(ui) && !res.esc_pressed && !res.rename_cancelled && !res.rename_committed {
			if rr, seen := gui.node_rect(ui, rename_field); seen {
				mp := gui.mouse_pos(ui)
				inside := mp.x >= rr.x && mp.x < rr.x + rr.w && mp.y >= rr.y && mp.y < rr.y + rr.h
				if !inside {
					res.rename_committed = true
					res.activated = false
					res.activated_id = 0
					res.activated_index = 0
				}
			}
		}
		// Focus on a node that is not the overview's, e.g. a menu's, stays there
		// once the rename has started.
		if st.rename_id != props.rename_id || ui.focus == 0 || root_focused || field_focused {
			gui.focus_set(ui, rename_field)
		}
		st.rename_id = props.rename_id
	} else {
		st.rename_id = 0
		if !on_screen || ui.focus == 0 {
			gui.focus_set(ui, field if st.focus_filter && field != gui.NONE else root)
		}
	}
	return
}

// rename_index is the card to show a rename field on, or -1.
@(private = "file")
rename_index :: proc(ui: ^gui.Ui, props: Overview_Props) -> int {
	if props.rename_id == 0 do return -1
	if props.rename_buf == nil {
		gui.report_contract_error(ui, "gui: overview: rename_id %d needs rename_buf, the text to edit", props.rename_id)
		return -1
	}
	return card_index(props, props.rename_id)
}

@(private = "file")
card_index :: proc "contextless" (props: Overview_Props, id: u64) -> int {
	for &card, i in props.cards do if card.id == id do return i
	return -1
}

// label_click_settle opens the card of a label click that waited in vain for a
// second one. Anything else that happens in the meantime calls it off.
@(private = "file")
label_click_settle :: proc(ui: ^gui.Ui, props: Overview_Props, st: ^Overview_State, res: ^Overview_Result) {
	if !props.label_click_waits || st.click_id == 0 do return
	quiet := Overview_Result{breadcrumb_clicked = -1, hint_clicked = -1, menu_anchor = res.menu_anchor}
	if res^ != quiet || props.rename_id != 0 {
		st.click_id = 0
		return
	}
	due := st.click_at + DOUBLE_CLICK
	if gui.frame_time(ui) < due {
		gui.request_wake(ui, due)
		return
	}
	if i := card_index(props, st.click_id); i >= 0 do activate(res, props, i)
	st.click_id = 0
}

@(private = "file")
theme_resolve :: proc "contextless" (theme: Overview_Theme) -> Overview_Theme {
	def := OVERVIEW_THEME_DEFAULT
	if theme == {} do return def
	out := theme
	// Zero for these would leave the grid without a size.
	if out.card_min_w <= 0 do out.card_min_w = def.card_min_w
	if out.row_h <= 0 do out.row_h = def.row_h
	if out.title_font_size <= 0 do out.title_font_size = def.title_font_size
	if out.sub_font_size <= 0 do out.sub_font_size = def.sub_font_size
	out.column_gap = max(out.column_gap, 0)
	out.row_gap = max(out.row_gap, 0)
	out.padding = max(out.padding, 0)
	return out
}

// ---------------------------------------------------------------------------
// Keyboard

@(private)
nav_of :: proc "contextless" (ev: gui.Node_Event) -> Nav {
	#partial switch v in ev {
	case keymap.Command:
		// The filter's keymap scope turns plain arrows into text commands.
		switch v {
		case TEXT_MOVE_LEFT:
			return .Left
		case TEXT_MOVE_RIGHT:
			return .Right
		case TEXT_MOVE_UP:
			return .Up
		case TEXT_MOVE_DOWN:
			return .Down
		}
	case keymap.Key_Event:
		if !v.down || v.mods != {} do return .None
		switch v.key {
		case keymap.K_LEFT:
			return .Left
		case keymap.K_RIGHT:
			return .Right
		case keymap.K_UP:
			return .Up
		case keymap.K_DOWN:
			return .Down
		case keymap.K_ENTER, keymap.K_KP_ENTER:
			// A held key must not run on into whatever Enter opened.
			return .None if v.repeat else .Enter
		case keymap.K_ESCAPE:
			return .None if v.repeat else .Escape
		}
	}
	return .None
}

@(private = "file")
keys_handle :: proc(ui: ^gui.Ui, n: u32, in_filter: bool, st: ^Overview_State, props: Overview_Props, res: ^Overview_Result) {
	for ev in gui.node_events(ui, n) {
		nav := nav_of(ev)
		switch nav {
		case .None:
		case .Left, .Right, .Up, .Down:
			horizontal := nav == .Left || nav == .Right
			if horizontal && in_filter && len(props.filter) > 0 do continue
			if props.selected != nil do props.selected^ = nav_step(props.selected^, len(props.cards), int(st.cols), nav)
		case .Enter:
			if res.filter_changed {
				st.enter_pending = true
			} else {
				enter(res, props)
			}
			return
		case .Escape:
			res.esc_pressed = true
			return
		}
	}
}

// nav_step moves sel by one card or one row. Left and Right run on across row
// ends; Down from above a short last row lands on its last card.
@(private = "file")
nav_step :: proc "contextless" (sel, count, cols: int, nav: Nav) -> int {
	if count == 0 do return sel
	if sel < 0 do return 0
	c := max(cols, 1)
	#partial switch nav {
	case .Left:
		return max(sel - 1, 0)
	case .Right:
		return min(sel + 1, count - 1)
	case .Up:
		return sel - c if sel >= c else sel
	case .Down:
		return min(sel + c, count - 1) if sel / c < (count - 1) / c else sel
	}
	return sel
}

@(private = "file")
enter :: proc "contextless" (res: ^Overview_Result, props: Overview_Props) {
	if len(props.cards) == 0 {
		res.empty_primary_clicked = len(props.empty_primary.label) > 0
		return
	}
	if props.selected == nil || props.selected^ < 0 do return
	activate(res, props, props.selected^)
}

@(private = "file")
activate :: proc "contextless" (res: ^Overview_Result, props: Overview_Props, index: int) {
	res.activated = true
	res.activated_id = props.cards[index].id
	res.activated_index = index
}

// ---------------------------------------------------------------------------
// Filter and empty state

// header returns the filter's node (NONE without one) and whether it has focus.
@(private = "file")
header :: proc(ui: ^gui.Ui, props: Overview_Props, theme: ^Overview_Theme, res: ^Overview_Result) -> (field: u32, focused: bool) {
	field = gui.NONE
	if props.filter == nil do return

	style := gui.Style {
		justify = .Center,
		shrink  = 0,
		padding = {
			left   = gui.px(theme.padding),
			right  = gui.px(theme.padding),
			top    = gui.px(HEADER_PAD_TOP),
			bottom = gui.px(HEADER_PAD_BOTTOM),
		},
	}
	gui.node_open(ui, "overview_header", style, {})
	defer gui.node_close(ui)

	capsule_style := gui.Style {
		width       = gui.px(FILTER_W),
		min_width   = gui.px(0),
		height      = gui.px(FILTER_H),
		align_items = .Center,
	}
	capsule := gui.node_open(ui, "overview_filter", capsule_style, {})
	defer gui.node_close(ui)
	// The capsule draws the box; the field in it only has the text.
	opts := Text_Field_Options {
		placeholder       = props.filter_placeholder,
		style             = {
			grow      = 1,
			min_width = gui.px(0),
			margin    = {left = gui.px(FILTER_TEXT_X), right = gui.px(FILTER_TEXT_RIGHT)},
		},
		bg                = TRANSPARENT,
		border_color      = TRANSPARENT,
		focus_ring        = TRANSPARENT,
		text_color        = theme.text,
		placeholder_color = theme.text_faint,
		selection_color   = theme.card_selected_border & ~gui.Color(0xFF) | SELECTION_ALPHA,
		caret_width       = 1,
		font_size         = FILTER_FONT,
	}
	r := text_field(ui, props.filter, opts)
	res.filter_changed = .Changed in r
	focused = .Focused in r

	// Nodes are numbered in the order they open, so the field follows the
	// capsule; the lens's number shows that it did open.
	lens_ring := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(LENS_AT.x), top = gui.px(LENS_AT.y)},
		width    = gui.px(LENS_RING),
		height   = gui.px(LENS_RING),
	}
	lens := gui.node_open(
		ui,
		"overview_lens",
		lens_ring,
		{border_color = theme.field_icon, border_width = LENS_RING_W, radius = LENS_RING / 2},
	)
	gui.node_close(ui)
	for i in 0 ..< LENS_HANDLE_DOTS {
		dot := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(LENS_HANDLE_AT.x + f32(i)), top = gui.px(LENS_HANDLE_AT.y + f32(i))},
			width    = gui.px(LENS_HANDLE_W),
			height   = gui.px(LENS_HANDLE_W),
		}
		if box(ui, dot, {bg = theme.field_icon, radius = LENS_HANDLE_W / 2}, key = u64(i)) {}
	}
	if capsule != gui.NONE && lens != gui.NONE && lens > capsule + 1 do field = capsule + 1

	// The filter has focus from the start; the ring shows that it is in use.
	in_use := focused && len(props.filter) > 0
	gui.node_set_visual(ui, capsule, {
		bg            = theme.field_bg,
		top_highlight = theme.field_top_highlight,
		bottom_shade  = theme.field_bottom_shade,
		border_color  = theme.card_selected_border if in_use else theme.field_border,
		border_width  = FILTER_FOCUS_W if in_use else CARD_BORDER_W,
		radius        = FILTER_H / 2,
		shadow        = theme.field_shadow,
	})
	return
}

@(private = "file")
empty_build :: proc(ui: ^gui.Ui, props: Overview_Props, theme: ^Overview_Theme, res: ^Overview_Result) {
	style := gui.Style {
		direction   = .Column,
		align_items = .Center,
		row_gap     = gui.px(EMPTY_GAP),
		grow        = 1,
		padding     = {left = gui.px(theme.padding), right = gui.px(theme.padding)},
	}
	if props.filter == nil do style.padding.top = gui.px(theme.padding)
	if box(ui, style) {
		if len(props.empty_title) > 0 do label(ui, props.empty_title, theme.text_soft, EMPTY_FONT)
		if len(props.empty_primary.label) > 0 {
			look := gui.Visual {
				bg            = theme.pill_bg,
				top_highlight = theme.pill_top_highlight,
				bottom_shade  = theme.pill_bottom_shade,
				radius        = BAR_H / 2,
			}
			if .Clicked in hint_button(ui, props.empty_primary, look, theme.pill_hover_bg, theme.text, EMPTY_BUTTON_FONT, theme) {
				res.empty_primary_clicked = true
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Floating bars

@(private = "file")
bar_visual :: proc "contextless" (theme: ^Overview_Theme) -> gui.Visual {
	return {
		bg            = theme.bar_bg,
		top_highlight = theme.pill_top_highlight,
		bottom_shade  = theme.pill_bottom_shade,
		border_color  = theme.bar_border,
		border_width  = CARD_BORDER_W,
		radius        = BAR_H / 2,
		shadow        = theme.bar_shadow,
		flags         = {.Hit}, // a click must not reach the card below
	}
}

@(private = "file")
bar_style :: proc "contextless" (left, right: f32) -> gui.Style {
	return {
		height      = gui.px(BAR_H),
		shrink      = 0,
		align_items = .Center,
		column_gap  = gui.px(BAR_GAP),
		padding     = {left = gui.px(left), right = gui.px(right)},
	}
}

@(private = "file")
breadcrumbs :: proc(ui: ^gui.Ui, props: Overview_Props, theme: ^Overview_Theme, res: ^Overview_Result) {
	if len(props.breadcrumbs) == 0 do return
	last := len(props.breadcrumbs) - 1
	style := bar_style(
		BAR_PAD_BADGE if props.breadcrumbs[0].badge_color != 0 else BAR_PAD_TEXT,
		BAR_PAD_BADGE if props.breadcrumbs[last].badge_color != 0 else BAR_PAD_TEXT,
	)
	style.position = .Absolute
	style.inset = {left = gui.px(BAR_INSET), bottom = gui.px(BAR_INSET)}
	if box(ui, style, bar_visual(theme)) {
		for crumb, i in props.breadcrumbs {
			if i > 0 do label(ui, "›", theme.field_icon, BAR_FONT, key = u64(i))
			n := gui.node_open(ui, "overview_crumb", {height = gui.px(BAR_H), align_items = .Center}, {cursor = .Pointer, flags = {.Hit}}, key = u64(i))
			r := gui.response(ui, n)
			if crumb.badge_color != 0 {
				badge(ui, crumb.label, crumb.badge_color, BADGE_BAR, theme)
			} else {
				color := theme.text if i == last || .Hovered in r else theme.text_soft
				weight := gui.Font_Weight.Semi_Bold if i == last else .Regular
				clipped_text(ui, crumb.label, color, BAR_FONT, weight, {max_width = gui.px(BAR_TEXT_MAX_W)})
			}
			gui.node_close(ui)
			if .Clicked in r do res.breadcrumb_clicked = i
		}
	}
}

@(private = "file")
footer :: proc(ui: ^gui.Ui, props: Overview_Props, theme: ^Overview_Theme, res: ^Overview_Result) {
	if len(props.hints) == 0 && len(props.esc.label) == 0 do return
	style := gui.Style {
		position   = .Absolute,
		inset      = {right = gui.px(BAR_INSET), bottom = gui.px(BAR_INSET)},
		column_gap = gui.px(BAR_GAP),
	}
	if box(ui, style) {
		if len(props.hints) > 0 {
			last := props.hints[len(props.hints) - 1]
			outer_left := f32(4)
			outer_right := f32(3) if len(last.key) > 0 else f32(4)
			if box(ui, bar_style(outer_left, outer_right), bar_visual(theme)) {
				for hint, i in props.hints {
					if i > 0 {
						divider := gui.Style {
							width  = gui.px(1),
							height = gui.px(DIVIDER_H),
							shrink = 0,
							margin = {left = gui.px(DIVIDER_MARGIN), right = gui.px(DIVIDER_MARGIN)},
						}
						if box(ui, divider, {bg = theme.bar_divider}, key = u64(i)) {}
					}
					item_right := f32(2) if len(hint.key) > 0 else f32(8)
					item_style := gui.Style {
						height      = gui.px(BAR_H - 4),
						padding     = {left = gui.px(8), right = gui.px(item_right)},
						column_gap  = gui.px(BAR_GAP),
						align_items = .Center,
					}
					hn := gui.node_open(ui, "overview_footer_hint", item_style, {}, key = u64(i))
					hr := gui.response(ui, hn)
					hvis := gui.Visual {
						bg     = theme.bar_hover_bg if .Hovered in hr else 0,
						radius = (BAR_H - 4) / 2,
						cursor = .Pointer,
						flags  = {.Hit},
					}
					gui.node_set_visual(ui, hn, hvis)
					hint_build(ui, hint, theme.text, BAR_FONT, theme, key = u64(i))
					gui.node_close(ui)
					if .Clicked in hr {
						res.hint_clicked = i
						if r, seen := gui.node_rect(ui, hn); seen do res.menu_anchor = r
					}
				}
			}
		}
		if len(props.esc.label) > 0 {
			if .Clicked in hint_button(ui, props.esc, bar_visual(theme), theme.bar_hover_bg, theme.text_soft, BAR_FONT, theme) {
				res.esc_pressed = true
			}
		}
	}
}

// hint_build puts a hint's label and keycap on the open bar.
@(private = "file")
hint_build :: proc(ui: ^gui.Ui, hint: Overview_Hint, color: gui.Color, font_size: f32, theme: ^Overview_Theme, key: u64 = 0) {
	clipped_text(ui, hint.label, color, font_size, .Regular, {max_width = gui.px(BAR_TEXT_MAX_W), shrink = 0}, key = key)
	if len(hint.key) == 0 do return
	keycap := gui.Style {
		height      = gui.px(KEYCAP_H),
		min_width   = gui.px(KEYCAP_H),
		shrink      = 0,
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
	if box(ui, keycap, visual, key = key) {
		label(ui, hint.key, theme.text, KEYCAP_FONT, .Medium)
	}
}

@(private = "file")
hint_button :: proc(
	ui: ^gui.Ui,
	hint: Overview_Hint,
	look: gui.Visual,
	hover_bg, color: gui.Color,
	font_size: f32,
	theme: ^Overview_Theme,
	loc := #caller_location,
) -> gui.Response {
	n := gui.node_open(ui, "overview_hint", bar_style(BAR_PAD_TEXT, BAR_PAD_KEY if len(hint.key) > 0 else BAR_PAD_TEXT), {}, loc = loc)
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	visual := look
	visual.cursor = .Pointer
	visual.flags += {.Hit}
	if .Hovered in r do visual.bg = hover_bg
	gui.node_set_visual(ui, n, visual)
	hint_build(ui, hint, color, font_size, theme)
	return r
}

// ---------------------------------------------------------------------------
// Grid

@(private = "file")
grid_measure :: proc(ui: ^gui.Ui, props: Overview_Props, theme: ^Overview_Theme, view_w: f32) -> (g: Grid) {
	count := len(props.cards)
	g.left = theme.padding
	g.top = theme.padding if props.filter == nil else GRID_PAD_TOP // on top of the filter's own distance
	g.bottom = theme.padding
	if len(props.breadcrumbs) > 0 || len(props.hints) > 0 || len(props.esc.label) > 0 do g.bottom += BAR_INSET + BAR_H

	avail := max(view_w - 2 * theme.padding, 1)
	g.cols = max(int((avail + theme.column_gap) / (theme.card_min_w + theme.column_gap)), 1)
	g.rows = (count + g.cols - 1) / g.cols
	g.title_h = math.ceil(gui.measure_text(ui, "Ag", theme.title_font_size).y)
	g.card = {max((avail - f32(g.cols - 1) * theme.column_gap) / f32(g.cols), 1), theme.row_h}
	g.pitch = g.card + {theme.column_gap, theme.row_gap}
	g.total_h = g.top + f32(g.rows) * g.pitch.y - theme.row_gap + g.bottom
	return
}

@(private = "file")
grid_build :: proc(
	ui: ^gui.Ui,
	props: Overview_Props,
	theme: ^Overview_Theme,
	renaming: int,
	st: ^Overview_State,
	res: ^Overview_Result,
) -> (
	rename_field: u32,
) {
	// Footer never overlaps bottom row of cards: reserve BAR_INSET + BAR_H + 8 below the grid.
	has_footer := len(props.breadcrumbs) > 0 || len(props.hints) > 0 || len(props.esc.label) > 0
	view_style := gui.Style {
		direction  = .Column,
		grow       = 1,
		basis      = gui.px(0),
		min_height = gui.px(0),
		margin     = {bottom = gui.px(BAR_INSET + BAR_H + 8) if has_footer else gui.px(0)},
		overflow   = {.Hidden, .Hidden},
	}
	n := gui.node_open(ui, "overview_grid", view_style, {flags = {.Clip, .Reads_Size}})
	defer gui.node_close(ui)
	// The first frame assumes the window; Reads_Size brings one more.
	view, seen := gui.node_rect(ui, n)
	if !seen do view = {0, 0, ui.width, ui.height}
	g := grid_measure(ui, props, theme, view.w)
	g.view = view
	g.rename = renaming
	g.rename_field = gui.NONE
	if i32(g.cols) != st.cols do st.shown = 0
	st.cols = i32(g.cols)

	st.offset += gui.scroll_delta(ui, n).y
	selected := props.selected^ if props.selected != nil else -1
	if seen && selected >= 0 && st.shown != i32(selected + 1) {
		st.shown = i32(selected + 1)
		st.offset = offset_showing_row(st.offset, view.h, &g, selected / g.cols)
	}
	if renaming >= 0 && st.rename_id != props.rename_id {
		st.offset = offset_showing_row(st.offset, view.h, &g, renaming / g.cols)
	}
	st.offset = clamp(st.offset, 0, max(g.total_h - view.h, 0))
	if selected >= 0 {
		spot := card_spot(&g, selected) + {view.x, view.y - st.offset}
		res.menu_anchor = {spot.x, spot.y, g.card.x, g.card.y}
	}
	drag := drag_update(ui, props, st, &g, theme, res)

	// Cards sit at fixed spots under one parent, so their ids survive a
	// change of columns and rows out of view need no nodes.
	content := gui.Style {
		height = gui.px(g.total_h),
		shrink = 0,
		inset  = {top = gui.px(-st.offset)},
	}
	if box(ui, content) {
		first := max(int((st.offset - g.top) / g.pitch.y) - OVERSCAN_ROWS, 0)
		last := min(int((st.offset + view.h - g.top) / g.pitch.y) + 1 + OVERSCAN_ROWS, g.rows)
		from, to := first * g.cols, min(last * g.cols, len(props.cards))
		for i in from ..< to {
			card_build(ui, props, i, i == selected, &g, &drag, theme, st, res)
		}
		// Scrolled out of view, the field must still be there to keep the focus.
		if renaming >= 0 && (renaming < from || renaming >= to) {
			card_build(ui, props, renaming, renaming == selected, &g, &drag, theme, st, res)
		}
		if drag.slot >= 0 && !drag.released {
			line := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(drag.line.x), top = gui.px(drag.line.y)},
				width    = gui.px(drag.line.w),
				height   = gui.px(drag.line.h),
			}
			if box(ui, line, {bg = theme.card_selected_border, radius = DROP_LINE_W / 2}) {}
		}
	}
	mist(ui, st.offset, theme)
	return g.rename_field
}

// mist lies over the cards at the top edge of the open grid view and takes no
// input. It comes in with the first pixels of scrolling: at the top of the grid
// nothing is cut off, and it would only dim the first row. The filter's capsule
// ends above the view, so the mist never covers it.
@(private = "file")
mist :: proc(ui: ^gui.Ui, offset: f32, theme: ^Overview_Theme) {
	style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.pct(100),
		height   = gui.px(MIST_H),
	}
	visual := gui.Visual {
		bg          = theme.backdrop_bg,
		bg_end      = theme.backdrop_bg & ~gui.Color(0xFF),
		bg_gradient = .Vertical,
		opacity     = clamp(offset / GRID_PAD_TOP, 0, 1),
	}
	if box(ui, style, visual) {}
}

// card_spot is the top left of a card from the top left of the content.
@(private = "file")
card_spot :: proc "contextless" (g: ^Grid, index: int) -> [2]f32 {
	return [2]f32{g.left, g.top} + [2]f32{f32(index % g.cols), f32(index / g.cols)} * g.pitch
}

@(private = "file")
label_height :: proc "contextless" (card: ^Overview_Card, g: ^Grid) -> f32 {
	return max(g.title_h, BADGE_CARD.height) if card.title_in_badge || len(card.badge) > 0 else g.title_h
}

@(private = "file")
preview_height :: proc "contextless" (card: ^Overview_Card, g: ^Grid) -> f32 {
	return max(g.card.y - LABEL_GAP - label_height(card, g), 0)
}

// drag_update follows a press on a draggable card; once the pointer has moved
// past the threshold it is a drag until the button is up, wherever it goes.
@(private = "file")
drag_update :: proc(ui: ^gui.Ui, props: Overview_Props, st: ^Overview_State, g: ^Grid, theme: ^Overview_Theme, res: ^Overview_Result) -> (drag: Drag) {
	drag = {card = -1, onto = -1, slot = -1}
	if st.press_id == 0 do return
	mouse := gui.mouse_pos(ui)
	// A new press means that the release of the old one went by unseen.
	from := card_index(props, st.press_id) if !gui.mouse_pressed(ui) else -1
	if from < 0 {
		st.press_id, st.dragging = 0, false
		return
	}
	moved := mouse - st.press_at
	st.dragging ||= moved.x * moved.x + moved.y * moved.y > DRAG_THRESHOLD * DRAG_THRESHOLD
	if st.dragging {
		drag.card = from
		drag_target(props, st.offset, mouse, g, theme, &drag)
	}
	if gui.mouse_down(ui) do return

	st.press_id, st.dragging = 0, false
	drag.released = true
	if drag.onto >= 0 {
		res.drag_id = props.cards[from].id
		res.dropped_on_id = props.cards[drag.onto].id
	} else if drag.slot >= 0 {
		res.drag_id = props.cards[from].id
		res.reordered = true
		res.drop_index = drag.slot
	}
	return
}

@(private = "file")
drag_target :: proc "contextless" (props: Overview_Props, offset: f32, mouse: [2]f32, g: ^Grid, theme: ^Overview_Theme, drag: ^Drag) {
	if !contains(g.view, mouse) do return
	at := mouse - {g.view.x + g.left, g.view.y + g.top - offset}
	gap := [2]f32{theme.column_gap, theme.row_gap}
	cell := (at + gap / 2) / g.pitch
	col := clamp(int(math.floor(cell.x)), 0, g.cols - 1)
	row := clamp(int(math.floor(cell.y)), 0, g.rows - 1)
	index := row * g.cols + col
	count := len(props.cards)
	across := (at.x - f32(col) * g.pitch.x) / g.card.x
	if index >= count do index, across = count - 1, 1 // the empty end of the last row

	card := &props.cards[index]
	inside := across >= DROP_EDGE && across < 1 - DROP_EDGE && at.y >= f32(row) * g.pitch.y && at.y < f32(row) * g.pitch.y + g.card.y
	if card.accepts_drop && inside && index != drag.card {
		drag.onto = index
		return
	}
	// Nothing goes behind an action card such as a trailing "New".
	after := across >= 0.5 && !card.is_action_card
	slot := index + 1 if after else index
	if slot == drag.card || slot == drag.card + 1 do return // where it is already
	drag.slot = slot
	spot := card_spot(g, index)
	x := spot.x + g.card.x + gap.x / 2 if after else spot.x - gap.x / 2
	drag.line = {max(x - DROP_LINE_W / 2, 0), spot.y, DROP_LINE_W, preview_height(card, g)}
}

// offset_showing_row is the scroll offset nearest to offset with the row in
// view, clear of the mist and the floating bars.
@(private = "file")
offset_showing_row :: proc "contextless" (offset, view_h: f32, g: ^Grid, index: int) -> f32 {
	row := g.top + f32(index) * g.pitch.y
	bottom := row + g.card.y + g.bottom
	return min(max(offset, bottom - view_h), max(row - max(MIST_H, g.top), 0))
}

@(private = "file")
card_build :: proc(
	ui: ^gui.Ui,
	props: Overview_Props,
	index: int,
	selected: bool,
	g: ^Grid,
	drag: ^Drag,
	theme: ^Overview_Theme,
	st: ^Overview_State,
	res: ^Overview_Result,
) {
	card := &props.cards[index]
	dragging := drag.card >= 0 && !drag.released
	size := [2]f32{g.card.x, preview_height(card, g)}
	spot := card_spot(g, index)
	style := gui.Style {
		direction = .Column,
		position  = .Absolute,
		inset     = {left = gui.px(spot.x), top = gui.px(spot.y)},
		width     = gui.px(g.card.x),
		height    = gui.px(g.card.y),
		row_gap   = gui.px(LABEL_GAP),
	}
	visual := gui.Visual {
		cursor = .Pointer,
		flags  = {.Hit},
	}
	if dragging && index == drag.card do visual.opacity = DRAGGED_OPACITY
	choosing := props.multi_select && card.selectable
	if choosing {
		visual.rotation = gui.wobble(ui, true, st.multi_select_started, card.id)
	} else if card.selectable {
		// Not while choosing: there a slow click must still toggle.
		visual.flags += {.Long_Press}
	}
	n := gui.node_open(ui, "overview_card", style, visual, key = card.id)
	defer gui.node_close(ui)
	rect, seen := gui.node_rect(ui, n)
	mouse := gui.mouse_pos(ui)

	// While it is renamed, a card is only its field: a click just beside the
	// field must not open it. A drag that ends on a card is not a click either.
	r := gui.response(ui, n)
	if index != g.rename {
		if .Pressed in r && gui.mouse_pressed(ui) && card.draggable && !props.multi_select {
			st.press_id, st.press_at, st.dragging = card.id, mouse, false
		}
		if .Long_Pressed in r && card.selectable && !props.multi_select && drag.card < 0 {
			st.press_id, st.click_id = 0, 0
			res.long_pressed = true
			res.long_pressed_id = card.id
		}
		if .Clicked in r && drag.card < 0 {
			if choosing {
				if props.selected != nil do props.selected^ = index
				res.toggled = true
				res.toggled_id = card.id
			} else {
				card_click(ui, props, index, mouse.y >= rect.y + size.y, st, res)
			}
		}
	}

	// Hover by position, since the card's own buttons take .Hovered from it.
	hovered := !dragging && seen && contains(rect, mouse) && contains(g.view, mouse)
	if card.has_menu && index != g.rename && gui.mouse_right_pressed(ui) && hovered {
		if props.selected != nil do props.selected^ = index
		res.menu_clicked = true
		res.menu_id = card.id
		res.menu_anchor = {mouse.x, mouse.y, 1, 1}
	}
	target := dragging && index == drag.onto
	card_preview(ui, card, size, selected || target, hovered && !selected && !target, target, props.multi_select, theme, res)
	if index == g.rename {
		g.rename_field = rename_build(ui, props.rename_buf, g.card.x, label_height(card, g), theme, res)
	} else {
		card_label(ui, card, label_height(card, g), g.card.x, theme, res)
	}
}

@(private = "file")
card_click :: proc(ui: ^gui.Ui, props: Overview_Props, index: int, on_label: bool, st: ^Overview_State, res: ^Overview_Result) {
	if props.selected != nil do props.selected^ = index
	card := &props.cards[index]
	if !on_label || card.is_action_card {
		st.click_id = 0
		activate(res, props, index)
		return
	}
	now := gui.frame_time(ui)
	if st.click_id == card.id && now - st.click_at <= DOUBLE_CLICK {
		st.click_id = 0 // a third click starts anew
		res.double_clicked_id = card.id
		return
	}
	st.click_id, st.click_at = card.id, now
	if !props.label_click_waits do activate(res, props, index)
}

// rename_build puts a text field where the label was. It is taller than the
// label but laid over it, so the card keeps its size. field is NONE when there
// was no room for its node.
@(private = "file")
rename_build :: proc(ui: ^gui.Ui, buf: ^[dynamic]u8, width, label_h: f32, theme: ^Overview_Theme, res: ^Overview_Result) -> (field: u32) {
	field = gui.NONE
	if box(ui, {height = gui.px(label_h), shrink = 0}) {
		style := gui.Style {
			position    = .Absolute,
			inset       = {left = gui.px(0), top = gui.px(math.floor((label_h - RENAME_H) / 2))},
			width       = gui.px(width),
			height      = gui.px(RENAME_H),
			align_items = .Center,
		}
		visual := gui.Visual {
			bg           = theme.field_bg,
			border_color = theme.card_selected_border,
			border_width = RENAME_BORDER_W,
			radius       = RENAME_H / 2,
			cursor       = .Text,
			flags        = {.Hit},
		}
		capsule := gui.node_open(ui, "overview_rename", style, visual)
		defer gui.node_close(ui)
		// text_field starts its text at its left, so its margin centres it.
		text_w := gui.measure_text(ui, string(buf[:]), theme.title_font_size).x
		opts := Text_Field_Options {
			style           = {
				grow      = 1,
				min_width = gui.px(0),
				margin    = {left = gui.px(max(math.floor((width - text_w) / 2) - RENAME_FIELD_PAD, 0))},
			},
			bg              = TRANSPARENT,
			border_color    = TRANSPARENT,
			focus_ring      = TRANSPARENT,
			text_color      = theme.text,
			selection_color = theme.card_selected_border & ~gui.Color(0xFF) | SELECTION_ALPHA,
			caret_width     = 1,
			font_size       = theme.title_font_size,
		}
		text_field(ui, buf, opts)
		// Nodes are numbered in the order they open: the field follows the capsule.
		if capsule == gui.NONE || ui.frames[ui.cur].tree.count <= int(capsule) + 1 do return
		field = capsule + 1

		// During an IME composition the keys belong to the input method.
		if composing, _ := gui.preedit(ui); len(composing) > 0 do return
		for ev in gui.node_events(ui, field) {
			#partial switch nav_of(ev) {
			case .Enter:
				res.rename_committed = true
				return
			case .Escape:
				res.rename_cancelled = true
				return
			}
		}
	}
	return
}

@(private = "file")
card_preview :: proc(ui: ^gui.Ui, card: ^Overview_Card, size: [2]f32, selected, hovered_only, drop_target, multi_select: bool, theme: ^Overview_Theme, res: ^Overview_Result) {
	lit := selected || hovered_only
	images := clamp(card.image_count, 0, len(card.images))
	tiled := card.preview_tint != 0 || images > 1
	visual := gui.Visual {
		radius       = theme.card_radius,
		border_color = theme.card_border,
		border_width = CARD_BORDER_W,
	}
	pictured := images == 1 && !tiled && !card.is_action_card
	if card.is_action_card {
		visual.border_color = theme.button_bg
		visual.border_width = ACTION_BORDER_W
		visual.border_dash = {5, 4}
	} else {
		visual.bg = card.preview_tint if card.preview_tint != 0 else theme.preview_bg
		visual.shadow = theme.card_selected_shadow if selected else theme.card_shadow
		if pictured {
			visual.image = image_cropped(card.images[0], card.image_aspects[0], size)
		} else {
			visual.top_highlight = theme.card_top_highlight
			visual.bottom_shade = theme.card_bottom_shade
		}
	}
	if selected {
		visual.border_color = theme.card_selected_border
		visual.border_width = SELECTED_BORDER_W
	} else if hovered_only {
		visual.border_color = theme.button_hover_bg
		visual.border_width = CARD_BORDER_W + 0.5
	}

	if box(ui, {height = gui.px(size.y), shrink = 0}, visual) {
		// The picture would cover the preview's own bevel, so it lies on top. The
		// border of a lit card is opaque and has none, as on the other cards.
		if pictured && !lit {
			over := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(0), top = gui.px(0)},
				width    = gui.px(size.x),
				height   = gui.px(size.y),
			}
			bevel := gui.Visual {
				top_highlight = theme.card_top_highlight,
				bottom_shade  = theme.card_bottom_shade,
				radius        = theme.card_radius,
			}
			if box(ui, over, bevel) {}
		}
		if card.is_action_card {
			plus(ui, size, theme.text_soft)
		} else if tiled {
			tiles_build(ui, card, images, size, theme)
		} else if images == 0 {
			face_build(ui, card, theme)
		}
		status(ui, card, theme)
		if drop_target {
			over := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(0), top = gui.px(0)},
				width    = gui.px(size.x),
				height   = gui.px(size.y),
			}
			tint := theme.card_selected_border & ~gui.Color(0xFF) | DROP_TINT_ALPHA
			if box(ui, over, {bg = tint, radius = theme.card_radius}) {}
		}

		if multi_select {
			// No buttons: a click where one was must toggle the card.
			if card.selectable {
				spot := gui.Style {
					position = .Absolute,
					inset    = {left = gui.px(CHECK_INSET), top = gui.px(CHECK_INSET)},
				}
				ring := theme.text_muted & ~gui.Color(0xFF) | CHECK_RING_ALPHA
				if box(ui, spot) do check_circle(ui, card.checked, theme.card_selected_border, ring, theme.pill_bg, CHECK_SIZE, dot_color = theme.badge_text)
			}
			return
		}

		// The buttons hide when the card is not lit but take clicks all the same.
		right := ICON_INSET
		if card.closable {
			if clicked, _ := icon_button(ui, .Close, lit, right, theme); clicked {
				res.closed = true
				res.closed_id = card.id
			}
			right += ICON_BUTTON + ICON_GAP
		}
		if card.has_menu {
			if clicked, rect := icon_button(ui, .Menu, lit, right, theme); clicked {
				res.menu_clicked = true
				res.menu_id = card.id
				res.menu_anchor = rect
			}
		}
	}
}

// tiles_build fills the preview with one tile, or two columns of them.
@(private = "file")
tiles_build :: proc(ui: ^gui.Ui, card: ^Overview_Card, count: int, size: [2]f32, theme: ^Overview_Theme) {
	if count == 0 do return
	cols := 1 if count == 1 else 2
	rows := (count + cols - 1) / cols
	cells := [2]f32{f32(cols), f32(rows)}
	tile := (size - 2 * TILES_INSET - (cells - 1) * TILE_GAP) / cells
	if tile.x <= 0 || tile.y <= 0 do return
	for i in 0 ..< count {
		spot := TILES_INSET + [2]f32{f32(i % cols), f32(i / cols)} * (tile + TILE_GAP)
		style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(spot.x), top = gui.px(spot.y)},
			width    = gui.px(tile.x),
			height   = gui.px(tile.y),
		}
		visual := gui.Visual {
			bg     = theme.tile_bg,
			radius = TILE_RADIUS,
			image  = image_cropped(card.images[i], card.image_aspects[i], tile),
		}
		if box(ui, style, visual, key = u64(i)) {}
	}
}

// face_build says in words what a card without a picture stands for.
@(private = "file")
face_build :: proc(ui: ^gui.Ui, card: ^Overview_Card, theme: ^Overview_Theme) {
	style := gui.Style {
		direction = .Column,
		row_gap   = gui.px(FACE_LINE_GAP),
		grow      = 1,
		min_width = gui.px(0),
		padding   = {left = gui.px(FACE_PAD), right = gui.px(FACE_PAD), top = gui.px(FACE_PAD), bottom = gui.px(FACE_PAD)},
	}
	if box(ui, style) {
		clipped_text(ui, card.subtitle, theme.text_muted, theme.sub_font_size, .Regular, {shrink = 0})
		clipped_text(ui, card.meta, theme.text_muted, theme.sub_font_size, .Regular, {shrink = 0})
	}
}

// image_cropped narrows image to its top left part with the shape of size.
@(private = "file")
image_cropped :: proc "contextless" (image: gui.Image_Ref, aspect: f32, size: [2]f32) -> gui.Image_Ref {
	out := image
	if image.key == 0 || !(aspect > 0) || size.x <= 0 || size.y <= 0 do return out
	part := size.x / size.y / aspect
	if part < 1 {
		out.uv[2] = out.uv[0] + (out.uv[2] - out.uv[0]) * part
	} else {
		out.uv[3] = out.uv[1] + (out.uv[3] - out.uv[1]) / part
	}
	return out
}

@(private = "file")
_overview_ellipsize :: proc(ui: ^gui.Ui, s: string, font_size, max_w: f32, buf: []u8) -> string {
	if len(s) == 0 || max_w <= 0 || ui == nil do return s
	if gui.measure_text(ui, s, font_size).x <= max_w do return s
	ELL :: "…"
	ell_w := gui.measure_text(ui, ELL, font_size).x
	if ell_w >= max_w || len(buf) < len(ELL) do return ELL
	target := max_w - ell_w
	best := 0
	for i := 0; i < len(s); {
		next := i + 1
		for next < len(s) && (s[next] & 0xC0) == 0x80 do next += 1
		if next + len(ELL) > len(buf) do break
		if gui.measure_text(ui, s[:next], font_size).x > target do break
		best = next
		i = next
	}
	n := copy(buf[:], s[:best])
	n += copy(buf[n:], ELL)
	return string(buf[:n])
}

@(private = "file")
card_label :: proc(ui: ^gui.Ui, card: ^Overview_Card, height: f32, card_w: f32, theme: ^Overview_Theme, res: ^Overview_Result) {
	style := gui.Style {
		height      = gui.px(height),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
		column_gap  = gui.px(BADGE_GAP if card.title_in_badge || len(card.badge) > 0 else TITLE_GAP),
		padding     = {left = gui.px(LABEL_PAD_X), right = gui.px(LABEL_PAD_X)},
	}
	if box(ui, style) {
		badge_color := card.badge_color if card.badge_color != 0 else theme.pill_bg
		avail_w := max(f32(48), card_w - 2 * LABEL_PAD_X)
		if len(card.caption) > 0 do avail_w = max(f32(40), avail_w - gui.measure_text(ui, card.caption, theme.sub_font_size).x - TITLE_GAP)
		if len(card.sub_label) > 0 do avail_w = max(f32(40), avail_w - gui.measure_text(ui, card.sub_label, theme.sub_font_size).x - TITLE_GAP)
		title_buf: [160]u8
		badge_buf: [128]u8
		if len(card.badge) > 0 {
			b_disp := _overview_ellipsize(ui, card.badge, BADGE_CARD.font, min(f32(110), avail_w * 0.45), badge_buf[:])
			badge(ui, b_disp, badge_color, BADGE_CARD, theme)
			avail_w = max(f32(36), avail_w - gui.measure_text(ui, b_disp, BADGE_CARD.font).x - 2 * BADGE_CARD.pad_x - BADGE_GAP)
		}
		if card.title_in_badge {
			t_disp := _overview_ellipsize(ui, card.title, BADGE_CARD.font, max(f32(36), avail_w - 2 * BADGE_CARD.pad_x), title_buf[:])
			badge(ui, t_disp, badge_color, BADGE_CARD, theme)
		} else {
			if has_icon_or_letter(card.icon, card.icon_letter) {
				icon_or_letter(ui, card.icon, card.icon_letter, CARD_ICON_SIZE)
				avail_w = max(f32(36), avail_w - CARD_ICON_SIZE - TITLE_GAP)
			}
			color := theme.text_soft if card.is_action_card else theme.text
			t_disp := _overview_ellipsize(ui, card.title, theme.title_font_size, avail_w, title_buf[:])
			clipped_text(ui, t_disp, color, theme.title_font_size, .Medium, {})
		}
		clipped_text(ui, card.caption, theme.text_faint if card.title_in_badge else theme.text_muted, theme.sub_font_size, .Regular, {})
		if len(card.sub_label) > 0 {
			n := gui.node_open(ui, "overview_sub", {height = gui.px(height), shrink = 0, align_items = .Center}, {cursor = .Pointer, flags = {.Hit}})
			r := gui.response(ui, n)
			label(ui, card.sub_label, theme.text if .Hovered in r else theme.text_muted, theme.sub_font_size)
			gui.node_close(ui)
			if .Clicked in r {
				res.sub_clicked = true
				res.sub_id = card.id
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Parts

@(private)
contains :: proc "contextless" (r: gui.Layout_Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h
}

// label is a node of its own: text is drawn from the top left of its node,
// whatever the padding, so the box around it does the placing.
@(private)
label :: proc(ui: ^gui.Ui, s: string, color: gui.Color, font_size: f32, weight := gui.Font_Weight.Regular, key: u64 = 0, loc := #caller_location) {
	gui.node_open(ui, "overview_label", {shrink = 0}, {text_color = color, font_size = font_size, font_weight = weight}, s, key, loc = loc)
	gui.node_close(ui)
}

// clipped_text is one line cut off at the edge of its box. The box clips with
// Overflow.Clip, not Hidden, which would take the wheel from the grid.
@(private)
clipped_text :: proc(
	ui: ^gui.Ui,
	s: string,
	color: gui.Color,
	font_size: f32,
	weight: gui.Font_Weight,
	style: gui.Style,
	key: u64 = 0,
	loc := #caller_location,
) {
	if len(s) == 0 do return
	clip := style
	clip.min_width = gui.px(0)
	clip.overflow = {.Clip, .Clip}
	if box(ui, clip, {flags = {.Clip}}, key = key, loc = loc) do label(ui, s, color, font_size, weight)
}

@(private = "file")
badge :: proc(ui: ^gui.Ui, s: string, color: gui.Color, size: Badge_Size, theme: ^Overview_Theme, loc := #caller_location) {
	style := gui.Style {
		height      = gui.px(size.height),
		max_width   = gui.px(BAR_TEXT_MAX_W),
		align_items = .Center,
		padding     = {left = gui.px(size.pad_x), right = gui.px(size.pad_x)},
	}
	if box(ui, style, {bg = color, radius = size.radius}, loc = loc) {
		clipped_text(ui, s, theme.badge_text, size.font, .Bold, {})
	}
}

@(private = "file")
status :: proc(ui: ^gui.Ui, card: ^Overview_Card, theme: ^Overview_Theme) {
	if len(card.status_text) == 0 do return
	color := card.status_color if card.status_color != 0 else theme.text
	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(STATUS_INSET), bottom = gui.px(STATUS_INSET)},
		height      = gui.px(STATUS_H),
		padding     = {left = gui.px(STATUS_PAD_X), right = gui.px(STATUS_PAD_X)},
		column_gap  = gui.px(STATUS_GAP),
		align_items = .Center,
	}
	pill := gui.Visual {
		bg            = theme.pill_bg,
		top_highlight = theme.status_top_highlight,
		radius        = STATUS_H / 2,
		shadow        = theme.pill_shadow,
	}
	if box(ui, style, pill) {
		dot := gui.Style {
			width  = gui.px(STATUS_DOT),
			height = gui.px(STATUS_DOT),
			shrink = 0,
		}
		if box(ui, dot, {bg = color, radius = STATUS_DOT / 2}) {}
		label(ui, card.status_text, color, STATUS_FONT, .Semi_Bold)
	}
}

@(private = "file")
plus :: proc(ui: ^gui.Ui, size: [2]f32, color: gui.Color) {
	bars := [2][2]f32{{PLUS_LENGTH, PLUS_WIDTH}, {PLUS_WIDTH, PLUS_LENGTH}}
	center := [2]f32{math.floor(size.x / 2), math.floor(size.y / 2)}
	for bar, i in bars {
		style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(center.x - bar.x / 2), top = gui.px(center.y - bar.y / 2)},
			width    = gui.px(bar.x),
			height   = gui.px(bar.y),
		}
		if box(ui, style, {bg = color, radius = PLUS_WIDTH / 2}, key = u64(i)) {}
	}
}

@(private = "file")
Icon :: enum u8 {
	Close,
	Menu,
}

// icon_button always takes clicks but only draws while its card is lit, so a
// click that lands before the hover frame does not fall through to the card.
@(private = "file")
icon_button :: proc(ui: ^gui.Ui, icon: Icon, shown: bool, right: f32, theme: ^Overview_Theme) -> (clicked: bool, rect: gui.Layout_Rect) {
	style := gui.Style {
		position    = .Absolute,
		inset       = {right = gui.px(right), top = gui.px(ICON_INSET)},
		width       = gui.px(ICON_BUTTON),
		height      = gui.px(ICON_BUTTON),
		justify     = .Center,
		align_items = .Center,
		column_gap  = gui.px(ICON_DOT_GAP),
	}
	n := gui.node_open(ui, "overview_icon", style, {}, key = u64(icon))
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	visual := gui.Visual {
		cursor = .Pointer,
		flags  = {.Hit},
		radius = ICON_BUTTON / 2,
	}
	if shown {
		visual.bg = theme.button_hover_bg if .Hovered in r else theme.button_bg
		visual.top_highlight = theme.button_top_highlight
		visual.shadow = theme.button_shadow
	}
	gui.node_set_visual(ui, n, visual)
	if shown {
		switch icon {
		case .Close:
			label(ui, "×", theme.text, ICON_CLOSE_FONT)
		case .Menu:
			for i in 0 ..< 3 {
				if box(ui, {width = gui.px(ICON_DOT), height = gui.px(ICON_DOT), shrink = 0}, {bg = theme.text, radius = ICON_DOT / 2}, key = u64(i)) {}
			}
		}
	}
	rect, _ = gui.node_rect(ui, n)
	return .Clicked in r, rect
}
