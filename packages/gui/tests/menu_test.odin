package gui_tests

// Menu: look and size, placement beside its anchor, keyboard, pointer, swatches,
// scrolling, focus above another widget, and zero allocations per frame.

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

@(private = "file")
WIN :: [2]f32{800, 600}
@(private = "file")
ANCHOR :: gui.Layout_Rect{100, 50, 22, 22}
@(private = "file")
TEAL :: gui.Color(0x94E2D5FF)
@(private = "file")
PINK :: gui.Color(0xF5C2E7FF)
@(private = "file")
MAUVE :: gui.Color(0xCBA6F7FF)

// Index of each item of the harness's menu.
@(private = "file")
OPEN :: 0
@(private = "file")
MOVE :: 1
@(private = "file")
COLOR :: 2
@(private = "file")
LINE :: 3
@(private = "file")
DELETE :: 4

// 5 of padding, then rows of 28 and a separator of 1 + 2 * 3, all 1 apart.
@(private = "file")
TOPS :: [5]f32{5, 34, 63, 92, 100}
@(private = "file")
MENU_H :: f32(100 + 28 + 5)

@(private = "file")
Harness :: struct {
	ui:       gui.Ui,
	swatches: [3]gui.Color,
	items:    [5]w.Menu_Item,
	many:     [40]w.Menu_Item,
	props:    w.Menu_Props,
	size:     [2]f32,
	below:    bool, // build a button below the menu
	below_r:  gui.Response,
	submenu:  bool, // build a second menu above it
	sub_res:  w.Menu_Result,
	res:      w.Menu_Result,
}

@(private = "file")
harness_init :: proc(t: ^testing.T, h: ^Harness) {
	testing.expect_value(t, gui.init(&h.ui), nil)
	h.swatches = {TEAL, PINK, MAUVE}
	h.items = {
		OPEN   = {id = 10, label = "Open", shortcut = "ret"},
		MOVE   = {id = 11, label = "Move to", submenu = true},
		COLOR  = {id = 12, kind = .Swatches, label = "Color", swatches = h.swatches[:], swatch = PINK},
		LINE   = {kind = .Separator},
		DELETE = {id = 13, label = "Delete", shortcut = "del", danger = true},
	}
	h.size = WIN
	h.props = {anchor = ANCHOR, items = h.items[:]}
	gui.input_mouse_move(&h.ui, -1, -1)
}

@(private = "file")
harness_destroy :: proc(t: ^testing.T, h: ^Harness, loc := #caller_location) {
	for e in gui.errors_take(&h.ui) do testing.expectf(t, false, "gui error: %s", e, loc = loc)
	gui.destroy(&h.ui)
}

@(private = "file")
frame :: proc(h: ^Harness) -> w.Menu_Result {
	gui.frame_begin(&h.ui, h.size.x, h.size.y, 0)
	if h.below do h.below_r = w.button(&h.ui, "Below")
	h.res = w.menu(&h.ui, h.props)
	if h.submenu do h.sub_res = w.menu(&h.ui, h.props, key = 1)
	gui.frame_end(&h.ui)
	return h.res
}

@(private = "file")
settle :: proc(t: ^testing.T, h: ^Harness, loc := #caller_location) {
	for _ in 0 ..< 10 {
		frame(h)
		if !gui.wants_frame(&h.ui, 0) do return
	}
	testing.expect(t, false, "menu never stops asking for frames", loc = loc)
}

@(private = "file")
key :: proc(h: ^Harness, k: keymap.Key, repeat := false) -> w.Menu_Result {
	gui.input_key(&h.ui, k, true, {}, repeat)
	gui.input_key(&h.ui, k, false, {})
	return frame(h)
}

@(private = "file")
click :: proc(h: ^Harness, p: [2]f32) -> w.Menu_Result {
	gui.input_mouse_move(&h.ui, p.x, p.y)
	frame(h)
	gui.input_mouse_button(&h.ui, true)
	frame(h)
	gui.input_mouse_button(&h.ui, false)
	return frame(h)
}

@(private = "file")
center :: proc(r: gui.Layout_Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

// panel is the menu's box: the only thing with a shadow.
@(private = "file")
panel :: proc(t: ^testing.T, ui: ^gui.Ui, loc := #caller_location) -> gui.Cmd {
	for c in gui.commands(ui) do if c.kind == .Rect && c.color == w.MENU_THEME_DEFAULT.bg do return c
	testing.expect(t, false, "no menu on screen", loc = loc)
	return {}
}

@(private = "file")
text_cmd :: proc(t: ^testing.T, ui: ^gui.Ui, s: string, loc := #caller_location) -> gui.Cmd {
	for c in gui.commands(ui) do if c.kind == .Text && c.text == s do return c
	testing.expectf(t, false, "%q is not on screen", s, loc = loc)
	return {}
}

@(private = "file")
row_of :: proc(t: ^testing.T, h: ^Harness, index: int, loc := #caller_location) -> gui.Layout_Rect {
	p := panel(t, &h.ui, loc).rect
	tops := TOPS
	return {p.x + 5, p.y + tops[index], 190, 28}
}

// expect_current checks which rows are highlighted: the one at index, or none for -1.
@(private = "file")
expect_current :: proc(t: ^testing.T, h: ^Harness, index: int, loc := #caller_location) {
	n := 0
	for c in gui.commands(&h.ui) {
		if c.kind != .Rect || c.color != w.MENU_THEME_DEFAULT.row_current_bg do continue
		n += 1
		if index >= 0 do testing.expect_value(t, c.rect, row_of(t, h, index, loc), loc)
	}
	testing.expect_value(t, n, 1 if index >= 0 else 0, loc)
}

// dot_of is the middle of a swatch, and ring the colour of the ring around it.
@(private = "file")
dot_of :: proc(t: ^testing.T, h: ^Harness, color: gui.Color, loc := #caller_location) -> (at: [2]f32, ring: gui.Color) {
	found := false
	for c in gui.commands(&h.ui) do if c.kind == .Rect && c.color == color {
		testing.expect(t, c.rect.w == 14 && c.rect.h == 14 && c.radius == 7, "a swatch is a 14 px dot", loc = loc)
		at, found = center(c.rect), true
	}
	testing.expect(t, found, "swatch on screen", loc = loc)
	for c in gui.commands(&h.ui) do if c.kind == .Border && c.rect.w == 20 && center(c.rect) == at do ring = c.color
	return
}

@(private = "file")
activated :: proc(t: ^testing.T, h: ^Harness, index: int) -> w.Menu_Result {
	return {activated = true, item_id = h.items[index].id, item_index = index, item_rect = row_of(t, h, index), swatch_index = -1}
}

@(private = "file")
NOTHING :: w.Menu_Result{swatch_index = -1}

@(test)
menu_looks_like_the_design :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	testing.expect_value(t, frame(&h), NOTHING)
	theme := w.MENU_THEME_DEFAULT

	// In its place and lit from the first frame on.
	box := panel(t, &h.ui)
	testing.expect_value(t, box.rect, gui.Layout_Rect{100 + 22 + 6, 50, 200, MENU_H})
	testing.expect_value(t, box.radius, 10)
	testing.expect(t, box.top_highlight == theme.top_highlight && box.bottom_shade == theme.bottom_shade, "bevel")
	shadow, border: bool
	for c in gui.commands(&h.ui) {
		if c.rect != box.rect do continue
		shadow ||= c.kind == .Shadow && c.shadow == theme.shadow
		border ||= c.kind == .Border && c.color == theme.border && c.border_width == 1
	}
	testing.expect(t, shadow && border, "shadow and border")
	expect_current(t, &h, OPEN)
	settle(t, &h)
	testing.expect_value(t, panel(t, &h.ui).rect, box.rect)

	open := text_cmd(t, &h.ui, "Open")
	testing.expect(t, open.rect.x == box.rect.x + 5 + 9 && open.font_size == 12 && open.color == theme.text, "label")
	testing.expect(t, abs(center(open.rect).y - (box.rect.y + 5 + 14)) <= 1, "label is in the middle of its row")
	testing.expect_value(t, text_cmd(t, &h.ui, "Delete").color, theme.danger_text)

	// Shortcut and chevron sit in pills at the right.
	for s in ([?]string{"ret", "del", "›"}) {
		key := text_cmd(t, &h.ui, s)
		pill: gui.Cmd
		for c in gui.commands(&h.ui) {
			if c.kind == .Rect && c.color == theme.keycap_bg && c.rect.h == 18 && abs(center(c.rect).y - center(key.rect).y) <= 1 do pill = c
		}
		testing.expectf(t, pill.rect.x + pill.rect.w == box.rect.x + 200 - 5 - 5 && pill.rect.w >= 18, "%q: pill %v", s, pill.rect)
		testing.expect(t, pill.radius == 9 && pill.top_highlight == theme.keycap_top_highlight, "pill look")
	}

	line := false
	for c in gui.commands(&h.ui) do line ||= c.kind == .Rect && c.color == theme.separator && c.rect == {box.rect.x + 9, box.rect.y + 95, 182, 1}
	testing.expect(t, line, "separator")

	// The colour in use has a ring.
	at, ring := dot_of(t, &h, PINK)
	testing.expect_value(t, ring, theme.swatch_ring)
	testing.expect_value(t, at.y, box.rect.y + 63 + 14)
	_, ring = dot_of(t, &h, TEAL)
	testing.expect_value(t, ring, 0)
}

@(test)
menu_stays_inside_the_window :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	Case :: struct {
		anchor: gui.Layout_Rect,
		at:     [2]f32,
	}
	cases := [?]Case {
		{{100, 50, 22, 22}, {128, 50}}, // right of it
		{{700, 50, 22, 22}, {700 - 6 - 200, 50}}, // no room: left of it
		{{100, 590, 22, 22}, {128, 600 - 8 - MENU_H}}, // moved up
		{{0, 0, 0, 0}, {8, 8}},
		{{10, 0, 780, 600}, {800 - 8 - 200, 8}}, // room on neither side
		{{-900, -900, 10, 10}, {8, 8}},
		{{9000, 9000, 10, 10}, {800 - 8 - 200, 600 - 8 - MENU_H}},
	}
	for c, i in cases {
		h.props.anchor = c.anchor
		settle(t, &h)
		r := panel(t, &h.ui).rect
		testing.expectf(t, r == {c.at.x, c.at.y, 200, MENU_H}, "case %d: %v", i, r)
	}

	// A window smaller than the menu shows a smaller menu.
	h.size = {120, 60}
	settle(t, &h)
	testing.expect_value(t, panel(t, &h.ui).rect, gui.Layout_Rect{8, 8, 104, 44})
	h.size = {4, 4}
	settle(t, &h)
	for c in gui.commands(&h.ui) do testing.expect(t, c.rect.w >= 0 && c.rect.h >= 0, "no negative sizes")
}

@(test)
menu_keyboard :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	settle(t, &h)

	// Down and Up skip the separator and wrap around.
	for want in ([?]int{MOVE, COLOR, DELETE, OPEN}) {
		testing.expect_value(t, key(&h, keymap.K_DOWN), NOTHING)
		expect_current(t, &h, want)
	}
	for want in ([?]int{DELETE, COLOR, MOVE, OPEN}) {
		testing.expect_value(t, key(&h, keymap.K_UP, repeat = true), NOTHING)
		expect_current(t, &h, want)
	}

	testing.expect_value(t, key(&h, keymap.K_ENTER, repeat = true), NOTHING) // held since before the menu
	testing.expect_value(t, key(&h, keymap.K_ENTER), activated(t, &h, OPEN))
	testing.expect_value(t, key(&h, keymap.K_RIGHT), NOTHING) // not a submenu
	key(&h, keymap.K_DOWN)
	testing.expect_value(t, key(&h, keymap.K_RIGHT), activated(t, &h, MOVE))
	testing.expect_value(t, key(&h, keymap.K_ENTER), activated(t, &h, MOVE))

	// Keys of one frame apply in order.
	gui.input_key(&h.ui, keymap.K_UP, true, {})
	gui.input_key(&h.ui, keymap.K_UP, true, {})
	testing.expect_value(t, key(&h, keymap.K_ENTER), activated(t, &h, DELETE))

	closed := NOTHING
	closed.closed = true
	testing.expect_value(t, key(&h, keymap.K_ESCAPE, repeat = true), NOTHING)
	testing.expect_value(t, key(&h, keymap.K_ESCAPE), closed)

	// Fewer items than before: the highlight goes back to the first.
	h.props.items = h.items[:2]
	settle(t, &h)
	expect_current(t, &h, OPEN)

	// Nothing to choose from is not an error.
	for items in ([?][]w.Menu_Item{nil, h.items[LINE:LINE + 1]}) {
		h.props.items = items
		settle(t, &h)
		expect_current(t, &h, -1)
		for k in ([?]keymap.Key{keymap.K_DOWN, keymap.K_UP, keymap.K_LEFT, keymap.K_RIGHT, keymap.K_ENTER}) {
			testing.expect_value(t, key(&h, k), NOTHING)
		}
		testing.expect_value(t, key(&h, keymap.K_ESCAPE), closed)
	}
}

@(test)
menu_pointer :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	settle(t, &h)

	// The highlight follows the pointer at once, and the keys go on from there.
	p := center(row_of(t, &h, MOVE))
	gui.input_mouse_move(&h.ui, p.x, p.y)
	frame(&h)
	expect_current(t, &h, MOVE)
	key(&h, keymap.K_UP)
	expect_current(t, &h, OPEN)
	frame(&h)
	expect_current(t, &h, OPEN) // a pointer at rest does not take it back

	testing.expect_value(t, click(&h, center(row_of(t, &h, DELETE))), activated(t, &h, DELETE))
	testing.expect_value(t, click(&h, center(row_of(t, &h, MOVE))), activated(t, &h, MOVE))

	// The separator, the padding and the label of a swatch row do nothing.
	box := panel(t, &h.ui).rect
	testing.expect_value(t, click(&h, {center(box).x, box.y + 95}), NOTHING)
	testing.expect_value(t, click(&h, {box.x + 2, box.y + 2}), NOTHING)
	testing.expect_value(t, click(&h, center(text_cmd(t, &h.ui, "Color").rect)), NOTHING)

	// The keys still work after a click.
	testing.expect(t, key(&h, keymap.K_ESCAPE).closed, "the menu keeps the focus")

	// A press on one row that ends on another is no click.
	p = center(row_of(t, &h, OPEN))
	gui.input_mouse_move(&h.ui, p.x, p.y)
	gui.input_mouse_button(&h.ui, true)
	frame(&h)
	p = center(row_of(t, &h, DELETE))
	gui.input_mouse_move(&h.ui, p.x, p.y)
	gui.input_mouse_button(&h.ui, false)
	testing.expect_value(t, frame(&h), NOTHING)
}

@(test)
menu_closes_on_a_press_outside :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	h.below = true
	settle(t, &h)
	testing.expect(t, gui.modal_active(&h.ui), "the menu is modal")
	below := center(text_cmd(t, &h.ui, "Below").rect)
	gui.input_mouse_move(&h.ui, below.x, below.y)
	testing.expect_value(t, frame(&h), NOTHING)
	gui.input_mouse_button(&h.ui, true)
	closed := NOTHING
	closed.closed = true
	testing.expect_value(t, frame(&h), closed)
	gui.input_mouse_button(&h.ui, false)
	testing.expect_value(t, frame(&h), NOTHING) // once, on the press
	testing.expect(t, .Clicked not_in h.below_r, "what is below does not get the click")
}

@(test)
menu_swatches :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	settle(t, &h)
	picked :: proc(t: ^testing.T, h: ^Harness, swatch: int) -> w.Menu_Result {
		r := activated(t, h, COLOR)
		r.swatch_index, r.swatch_color = swatch, h.swatches[swatch]
		return r
	}

	at, _ := dot_of(t, &h, MAUVE)
	testing.expect_value(t, click(&h, at), picked(t, &h, 2))
	_, ring := dot_of(t, &h, MAUVE)
	testing.expect_value(t, ring, w.MENU_THEME_DEFAULT.swatch_current_ring)
	at, _ = dot_of(t, &h, TEAL)
	testing.expect_value(t, click(&h, at), picked(t, &h, 0))

	// The keys start at the colour in use and stop at the ends.
	gui.input_mouse_move(&h.ui, -1, -1)
	key(&h, keymap.K_UP)
	key(&h, keymap.K_DOWN)
	testing.expect_value(t, key(&h, keymap.K_ENTER), picked(t, &h, 1))
	for _ in 0 ..< 3 do testing.expect_value(t, key(&h, keymap.K_RIGHT), NOTHING)
	testing.expect_value(t, key(&h, keymap.K_ENTER), picked(t, &h, 2))
	for _ in 0 ..< 3 do key(&h, keymap.K_LEFT)
	testing.expect_value(t, key(&h, keymap.K_ENTER), picked(t, &h, 0))

	// More colours than fit get narrower cells, all inside the menu.
	many: [12]gui.Color
	for &c, i in many do c = gui.Color(u32(i + 1) << 24 | 0xFF)
	h.items[COLOR].swatches = many[:]
	settle(t, &h)
	inside := panel(t, &h.ui).rect
	dots := 0
	for c in gui.commands(&h.ui) {
		if c.kind != .Rect || c.color & 0xFFFFFF != 0xFF || c.color >> 24 == 0 do continue
		dots += 1
		testing.expect(t, c.rect.x >= inside.x && c.rect.x + c.rect.w <= inside.x + inside.w, "inside the menu")
		if u32(c.color) >> 24 == 12 {
			r := click(&h, center(c.rect))
			testing.expect_value(t, r.swatch_index, 11)
			break
		}
	}
	testing.expect_value(t, dots, 12)

	// A row without colours picks none.
	h.items[COLOR].swatches = nil
	settle(t, &h)
	testing.expect_value(t, key(&h, keymap.K_ENTER), NOTHING)
}

@(test)
menu_taller_than_the_window_scrolls :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	for &item, i in h.many do item = {id = u64(i), label = "First" if i == 0 else "Last" if i == 39 else "Middle"}
	h.props.items = h.many[:]
	settle(t, &h)
	box := panel(t, &h.ui).rect
	testing.expect_value(t, box, gui.Layout_Rect{128, 8, 200, 600 - 16})

	in_view :: proc(r, box: gui.Layout_Rect) -> bool {return r.y >= box.y && r.y + r.h <= box.y + box.h}
	testing.expect(t, in_view(text_cmd(t, &h.ui, "First").rect, box), "starts at the top")
	key(&h, keymap.K_UP)
	testing.expect(t, in_view(text_cmd(t, &h.ui, "Last").rect, box), "keys bring their row into view")
	key(&h, keymap.K_DOWN)
	testing.expect(t, in_view(text_cmd(t, &h.ui, "First").rect, box), "and back")

	gui.input_mouse_move(&h.ui, center(box).x, center(box).y)
	frame(&h)
	gui.input_scroll(&h.ui, 0, 1e6)
	settle(t, &h)
	last := text_cmd(t, &h.ui, "Last").rect
	testing.expect(t, in_view(last, box), "the wheel scrolls")
	r := click(&h, center(last))
	testing.expect(t, r.activated && r.item_id == 39 && in_view(r.item_rect, box), "a scrolled row is where it is drawn")
}

@(test)
menu_takes_and_returns_focus :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	settle(t, &h)

	// The menu built last has the keys, until it is gone.
	h.submenu = true
	settle(t, &h)
	testing.expect_value(t, key(&h, keymap.K_ESCAPE), NOTHING)
	testing.expect(t, h.sub_res.closed, "Esc closes the submenu")
	h.submenu = false
	settle(t, &h)
	testing.expect(t, key(&h, keymap.K_ESCAPE).closed, "then the menu")

	// Reopened, it starts anew.
	key(&h, keymap.K_DOWN)
	gui.frame_begin(&h.ui, h.size.x, h.size.y, 0)
	gui.frame_end(&h.ui)
	settle(t, &h)
	expect_current(t, &h, OPEN)
}

@(test)
menu_uses_the_host_theme :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	h.props.theme = {bg = 0x112233FF} // names no sizes
	settle(t, &h)
	found := false
	for c in gui.commands(&h.ui) do found ||= c.kind == .Rect && c.color == 0x112233FF && c.rect.w == 200 && c.rect.h == MENU_H
	testing.expect(t, found, "the host's colour at the default size")
	testing.expect_value(t, text_cmd(t, &h.ui, "Open").font_size, 12)
}

@(test)
menu_frames_do_not_allocate :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	settle(t, &h)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 5 do frame(&h) // idle
		testing.expect(t, !h.ui.has_damage, "an idle frame repaints nothing")
		for i in 0 ..< 20 {
			click(&h, {f32(100 + i * 12), f32(40 + i * 8)})
			key(&h, keymap.K_DOWN)
			key(&h, keymap.K_RIGHT)
			key(&h, keymap.K_ENTER)
			h.props.anchor.x += 30
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}
