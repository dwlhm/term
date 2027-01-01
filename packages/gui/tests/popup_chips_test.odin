package gui_tests

// Popup chips: the row of chips and the avatar stack that replaces it, the
// width where one becomes the other, their clicks, and zero allocations per
// frame.

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"

@(private = "file")
GREEN :: gui.Color(0xA6E3A1FF)
@(private = "file")
PEACH :: gui.Color(0xFAB387FF)
@(private = "file")
SKY :: gui.Color(0x89DCEBFF)
@(private = "file")
BLUE :: gui.Color(0x89B4FAFF)
@(private = "file")
RED :: gui.Color(0xF38BA8FF)
@(private = "file")
TEXT :: gui.Color(0xCDD6F4FF)
@(private = "file")
WIN :: [2]f32{800, 600}
@(private = "file")
RIGHT :: f32(792)
@(private = "file")
Y :: f32(8)

// With 6 px a rune the chips are 67, 85 and 97 px wide: a row of 265.
@(private = "file")
THREE := [3]w.Popup_Chip {
	{id = 11, letter = "H", label = "htop", avatar_color = GREEN},
	{id = 12, letter = "L", label = "lazygit", avatar_color = PEACH},
	{id = 13, letter = "T", label = "tail logs", avatar_color = SKY},
}
@(private = "file")
THREE_W :: f32(265)
@(private = "file")
THREE_RECTS :: [3]gui.Layout_Rect{{527, Y, 67, 30}, {602, Y, 85, 30}, {695, Y, 97, 30}}

@(private = "file")
measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * 6, size + 2}
}

@(private = "file")
start :: proc(t: ^testing.T, ui: ^gui.Ui) {
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	testing.expect_value(t, gui.init(ui, cfg), nil)
	gui.input_mouse_move(ui, -1, -1)
}

@(private = "file")
stop :: proc(t: ^testing.T, ui: ^gui.Ui, loc := #caller_location) {
	for e in gui.errors_take(ui) do testing.expectf(t, false, "gui error: %s", e, loc = loc)
	gui.destroy(ui)
}

@(private = "file")
props_of :: proc(chips: []w.Popup_Chip, max_width: f32) -> w.Popup_Chips_Props {
	return {right_x = RIGHT, y = Y, max_width = max_width, chips = chips}
}

@(private = "file")
frame :: proc(ui: ^gui.Ui, props: w.Popup_Chips_Props) -> w.Popup_Chips_Result {
	gui.frame_begin(ui, WIN.x, WIN.y, 0)
	res := w.popup_chips(ui, props)
	gui.frame_end(ui)
	return res
}

// click returns the results of the press and of the release.
@(private = "file")
click :: proc(ui: ^gui.Ui, props: w.Popup_Chips_Props, p: [2]f32) -> (press, release: w.Popup_Chips_Result) {
	gui.input_mouse_move(ui, p.x, p.y)
	frame(ui, props)
	gui.input_mouse_button(ui, true)
	press = frame(ui, props)
	gui.input_mouse_button(ui, false)
	release = frame(ui, props)
	return
}

@(private = "file")
center :: proc(r: gui.Layout_Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

@(private = "file")
text_cmd :: proc(t: ^testing.T, ui: ^gui.Ui, s: string, loc := #caller_location) -> gui.Cmd {
	for c in gui.commands(ui) do if c.kind == .Text && c.text == s do return c
	testing.expectf(t, false, "%q is not on screen", s, loc = loc)
	return {}
}

// find_cmd returns the first command of a kind that covers exactly rect.
@(private = "file")
find_cmd :: proc(t: ^testing.T, ui: ^gui.Ui, kind: gui.Cmd_Kind, rect: gui.Layout_Rect, loc := #caller_location) -> gui.Cmd {
	for c in gui.commands(ui) do if c.kind == kind && c.rect == rect do return c
	testing.expectf(t, false, "no %v at %v", kind, rect, loc = loc)
	return {}
}

@(private = "file")
count :: proc(ui: ^gui.Ui, kind: gui.Cmd_Kind) -> (n: int) {
	for c in gui.commands(ui) do if c.kind == kind do n += 1
	return
}

@(private = "file")
expect_centered :: proc(t: ^testing.T, ui: ^gui.Ui, loc := #caller_location) {
	for c in gui.commands(ui) {
		if c.kind == .Text do testing.expectf(t, abs(center(c.rect).y - (Y + 15)) <= 0.5, "%q is centered vertically: %v", c.text, c.rect, loc = loc)
	}
}

@(private = "file")
many :: proc(chips: []w.Popup_Chip) {
	for &c, i in chips do c = {id = u64(i + 1), letter = "A", label = "program", avatar_color = GREEN}
}

@(test)
popup_chips_row_look :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	frame(&u, props_of(THREE[:], THREE_W)) // exactly wide enough

	testing.expect_value(t, count(&u, .Shadow), 3)
	testing.expect_value(t, count(&u, .Border), 3)
	testing.expect_value(t, count(&u, .Rect), 6) // pills and avatars
	testing.expect_value(t, count(&u, .Text), 6)
	for rect, i in THREE_RECTS {
		pill := find_cmd(t, &u, .Rect, rect)
		testing.expect_value(t, pill.color, gui.Color(0x313244F0))
		testing.expect_value(t, pill.top_highlight, gui.Color(0xFFFFFF17))
		testing.expect_value(t, pill.bottom_shade, gui.Color(0x00000059))
		testing.expect_value(t, pill.radius, 15)
		testing.expect_value(t, find_cmd(t, &u, .Shadow, rect).shadow, gui.Shadow{offset = {0, 4}, blur = 14, color = 0x00000066})
		border := find_cmd(t, &u, .Border, rect)
		testing.expect_value(t, border.color, gui.Color(0xFFFFFF0F))
		testing.expect_value(t, border.border_width, 1)

		circle := find_cmd(t, &u, .Rect, {rect.x + 5, Y + 5, 20, 20})
		testing.expect_value(t, circle.color, THREE[i].avatar_color)
		testing.expect_value(t, circle.radius, w.letter_tile_radius(20))
		letter := text_cmd(t, &u, THREE[i].letter)
		testing.expect_value(t, letter.color, gui.Color(0x11111BFF))
		testing.expect_value(t, letter.font_size, 10)
		testing.expect_value(t, letter.font_weight, gui.Font_Weight.Bold)
		testing.expect_value(t, center(letter.rect).x, center(circle.rect).x)
		name := text_cmd(t, &u, THREE[i].label)
		testing.expect_value(t, name.rect.x, rect.x + 32)
		testing.expect_value(t, name.color, TEXT)
		testing.expect_value(t, name.font_size, 11)
	}
	expect_centered(t, &u)
}

@(test)
popup_chips_report_the_clicked_chip :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	props := props_of(THREE[:], 400)
	frame(&u, props)

	for rect, i in THREE_RECTS {
		// On the avatar and on the right padding: the whole chip is the button.
		for p in ([][2]f32{{rect.x + 15, Y + 15}, {rect.x + rect.w - 4, Y + 15}}) {
			press, release := click(&u, props, p)
			testing.expect_value(t, press, w.Popup_Chips_Result{})
			testing.expect_value(t, release, w.Popup_Chips_Result{clicked = true, clicked_id = THREE[i].id})
			testing.expect_value(t, u.cursor, gui.Cursor.Pointer)
			testing.expect_value(t, frame(&u, props), w.Popup_Chips_Result{})
		}
	}

	_, release := click(&u, props, {598, Y + 15})
	testing.expect_value(t, release, w.Popup_Chips_Result{})
	testing.expect(t, !gui.pointer_over_ui(&u, {598, Y + 15}), "the gap lets the pointer through")

	// Pressed on one chip, let go on another: no click.
	gui.input_mouse_move(&u, 540, Y + 15)
	frame(&u, props)
	gui.input_mouse_button(&u, true)
	frame(&u, props)
	gui.input_mouse_move(&u, 640, Y + 15)
	gui.input_mouse_button(&u, false)
	testing.expect_value(t, frame(&u, props), w.Popup_Chips_Result{})
}

@(test)
popup_chips_open_ring :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	chips := THREE
	chips[1].open = true
	frame(&u, props_of(chips[:], 400))
	for rect, i in THREE_RECTS {
		border := find_cmd(t, &u, .Border, rect)
		testing.expect_value(t, border.color, BLUE if i == 1 else gui.Color(0xFFFFFF0F))
		testing.expect_value(t, border.border_width, 1.5 if i == 1 else 1)
	}
}

@(test)
popup_chips_status_and_running :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	// 80 + 8 + 53 + 8 + 98 = 247 wide.
	chips := [?]w.Popup_Chip {
		{id = 1, letter = "C", label = "ab", avatar_color = GREEN, status = "62%", status_color = BLUE},
		{id = 2, letter = "P", avatar_color = PEACH, running = true},
		{id = 3, letter = "T", label = "ab", avatar_color = SKY, status = "failed", status_color = RED},
	}
	frame(&u, props_of(chips[:], 247))
	testing.expect_value(t, count(&u, .Shadow), 3) // a row: the estimate counts the indicators
	x := RIGHT - (80 + 8 + 53 + 8 + 98)
	find_cmd(t, &u, .Rect, {x, Y, 80, 30})
	find_cmd(t, &u, .Rect, {x + 88, Y, 53, 30})
	find_cmd(t, &u, .Rect, {x + 149, Y, 98, 30})

	for want in ([]struct {
			text:  string,
			x:     f32,
			color: gui.Color,
		}{{"62%", x + 51, BLUE}, {"failed", x + 200, RED}}) {
		c := text_cmd(t, &u, want.text)
		testing.expect_value(t, c.rect.x, want.x)
		testing.expect_value(t, c.color, want.color)
		testing.expect_value(t, c.font_size, 11)
		testing.expect_value(t, c.font_weight, gui.Font_Weight.Semi_Bold)
	}
	ring := find_cmd(t, &u, .Border, {x + 88 + 32, Y + 10, 10, 10})
	testing.expect_value(t, ring.color, BLUE) // the theme's
	testing.expect_value(t, ring.border_width, 1.6)
	expect_centered(t, &u)

	chips[1].status_color = RED
	chips[2].status_color = 0
	frame(&u, props_of(chips[:], 247))
	testing.expect_value(t, find_cmd(t, &u, .Border, {x + 88 + 32, Y + 10, 10, 10}).color, RED)
	testing.expect_value(t, text_cmd(t, &u, "failed").color, TEXT)

	// One pixel less than the row: indicators count for the fit.
	frame(&u, props_of(chips[:], 246))
	testing.expect_value(t, count(&u, .Border), 1)
}

// A transparent icon keeps its outline: it is not cut round, and nothing is drawn behind it but
// the chip or the stack.
@(test)
popup_chips_transparent_icon :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	chips: [24]w.Popup_Chip
	many(chips[:])
	for &c in chips do c.icon = {key = 7, version = 1, uv = {0, 0, 1, 1}}

	frame(&u, props_of(chips[:], 300))
	avatar := gui.Layout_Rect{RIGHT - 158 + 7, Y + 7, 16, 16}
	testing.expect_value(t, find_cmd(t, &u, .Image, avatar).radius, w.icon_radius(16))
	testing.expect_value(t, count(&u, .Image), 5)
	testing.expect_value(t, count(&u, .Rect), 1)

	frame(&u, props_of(chips[:1], 300))
	testing.expect_value(t, count(&u, .Image), 1)
	testing.expect_value(t, count(&u, .Rect), 1)
}

@(test)
popup_chips_stack_look :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	chips: [24]w.Popup_Chip
	many(chips[:])
	chips[1].open = true
	frame(&u, props_of(chips[:], 300))

	// 4 + 5 * 22 + 5 * 2 + 30 + 4: the avatars are side by side, none covers another.
	pill := gui.Layout_Rect{RIGHT - 158, Y, 158, 30}
	testing.expect_value(t, find_cmd(t, &u, .Rect, pill).color, gui.Color(0x313244F0))
	testing.expect_value(t, find_cmd(t, &u, .Border, pill).color, gui.Color(0xFFFFFF14)) // also with an open chip
	testing.expect_value(t, count(&u, .Shadow), 1) // the pill's
	testing.expect_value(t, count(&u, .Rect), 7) // pill, 5 avatars, the open one's fill
	testing.expect_value(t, count(&u, .Text), 6)

	for i in 0 ..< 5 {
		slot := gui.Layout_Rect{pill.x + 4 + 24 * f32(i), Y + 4, 22, 22}
		tile := find_cmd(t, &u, .Rect, {slot.x + 3, slot.y + 3, 16, 16})
		testing.expect_value(t, tile.color, GREEN)
		testing.expect_value(t, tile.radius, w.letter_tile_radius(16))
		if i == 1 {
			testing.expect_value(t, find_cmd(t, &u, .Rect, slot).color, gui.Color(0x45475AFF))
			testing.expect_value(t, find_cmd(t, &u, .Border, slot).color, gui.Color(0xFFFFFF14))
		}
	}
	badge := gui.Layout_Rect{pill.x + 124, Y + 4, 30, 22}
	more := text_cmd(t, &u, "+19")
	testing.expect_value(t, more.color, TEXT)
	testing.expect_value(t, more.font_size, 10)
	testing.expect_value(t, more.font_weight, gui.Font_Weight.Bold)
	testing.expect_value(t, center(more.rect).x, center(badge).x)
	expect_centered(t, &u)
}

@(test)
popup_chips_stack_click_and_hover :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	chips: [24]w.Popup_Chip
	many(chips[:])
	props := props_of(chips[:], 300)
	frame(&u, props)

	badge := gui.Layout_Rect{758, Y + 4, 30, 22}
	for p in ([][2]f32{center(badge), {649, Y + 15}}) { // "+N" and the first avatar
		press, release := click(&u, props, p)
		testing.expect_value(t, press, w.Popup_Chips_Result{})
		testing.expect_value(t, release, w.Popup_Chips_Result{overflow_clicked = true})
		testing.expect_value(t, find_cmd(t, &u, .Rect, badge).color, gui.Color(0x45475A80))
		testing.expect_value(t, u.cursor, gui.Cursor.Pointer)
		testing.expect_value(t, frame(&u, props), w.Popup_Chips_Result{})
	}
	_, release := click(&u, props, {620, Y + 15})
	testing.expect_value(t, release, w.Popup_Chips_Result{})
	for c in gui.commands(&u) do testing.expect(t, !(c.kind == .Rect && c.rect == badge), "no fill behind the badge at rest")
}

@(test)
popup_chips_fit_boundaries :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	chips: [24]w.Popup_Chip
	many(chips[:])

	Case :: struct {
		chips:     []w.Popup_Chip,
		max_width: f32,
		avatars:   int,
		more:      string, // "" = no badge
		width:     f32,
	}
	cases := [?]Case {
		{THREE[:], THREE_W - 1, 3, "", 78}, // all have an avatar: nothing left to count
		{THREE[:], 78, 3, "", 78},
		{THREE[:], 77, 1, "+2", 56}, // two and "+1" would take 80
		{THREE[:], 55, 0, "+3", 32},
		{THREE[:], 0, 0, "+3", 32}, // still reachable
		{THREE[:], -10, 0, "+3", 32},
		{THREE[:1], 66, 1, "", 30},
		{chips[:5], 300, 5, "", 126},
		{chips[:6], 300, 5, "+1", 152},
		{chips[:6], 4000, 5, "+1", 152}, // > 5 always stacks, even with ample width
		{chips[:11], 4000, 5, "+6", 152},
		{chips[:], 158, 5, "+19", 158},
		{chips[:], 157, 4, "+20", 134},
	}
	for c in cases {
		frame(&u, props_of(c.chips, c.max_width))
		pill := gui.Layout_Rect{RIGHT - c.width, Y, c.width, 30}
		find_cmd(t, &u, .Rect, pill)
		testing.expectf(t, count(&u, .Rect) == 1 + c.avatars, "%d chips in %v px: %d boxes", len(c.chips), c.max_width, count(&u, .Rect))
		badges := 1 if len(c.more) > 0 else 0
		testing.expectf(t, count(&u, .Text) == c.avatars + badges, "%d chips in %v px: %d texts", len(c.chips), c.max_width, count(&u, .Text))
		if badges > 0 do text_cmd(t, &u, c.more)
	}

	// Up to 5 chips with ample width still render as individual pills.
	frame(&u, props_of(chips[:5], 4000))
	testing.expect_value(t, count(&u, .Shadow), 5)

	// A stack without a badge opens the overview too.
	props := props_of(THREE[:], 100)
	frame(&u, props)
	_, release := click(&u, props, {RIGHT - 35, Y + 15})
	testing.expect_value(t, release, w.Popup_Chips_Result{overflow_clicked = true})
}

@(test)
popup_chips_defaults_and_empty_parts :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	testing.expect_value(t, frame(&u, props_of(nil, 300)), w.Popup_Chips_Result{})
	testing.expect_value(t, len(gui.commands(&u)), 0)
	frame(&u, props_of(nil, 0))
	testing.expect_value(t, len(gui.commands(&u)), 0)

	// Only an avatar, without a letter: no gap is left for the missing parts.
	bare := [1]w.Popup_Chip{{id = 1, avatar_color = GREEN}}
	frame(&u, props_of(bare[:], 36))
	find_cmd(t, &u, .Rect, {RIGHT - 36, Y, 36, 30})
	testing.expect_value(t, count(&u, .Text), 0)
	for c in gui.commands(&u) do testing.expect_value(t, c.opacity, 1)

	// A theme that names no sizes gets the default ones.
	props := props_of(THREE[:1], 300)
	props.opacity = 0.5
	props.theme = {bg = 0x112233FF}
	frame(&u, props)
	testing.expect_value(t, find_cmd(t, &u, .Rect, {RIGHT - 67, Y, 67, 30}).color, gui.Color(0x112233FF))
	testing.expect_value(t, text_cmd(t, &u, "htop").font_size, 11)
	testing.expect_value(t, text_cmd(t, &u, "H").font_size, 10)
	for c in gui.commands(&u) do testing.expect_value(t, c.opacity, 0.5)
}

@(test)
popup_chips_frames_do_not_allocate :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	chips: [24]w.Popup_Chip
	many(chips[:])
	row, stack := props_of(THREE[:], 300), props_of(chips[:], 300)
	for _ in 0 ..< 3 do frame(&u, row)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 5 do frame(&u, row) // idle
		testing.expect(t, !u.has_damage, "an idle frame repaints nothing")
		for i in 0 ..< 20 {
			row.opacity = f32(i + 1) / 20
			_, a := click(&u, row, {540, Y + 15})
			_, b := click(&u, stack, {770, Y + 15})
			testing.expect(t, a.clicked && b.overflow_clicked, "both modes ran")
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
popup_chips_overlap_tightens_spacing_without_covering_labels :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	theme := w.POPUP_CHIPS_THEME_DEFAULT
	theme.gap = 0
	theme.chip_overlap = 4

	props := props_of(THREE[:], 400)
	props.theme = theme
	frame(&u, props)
	// First chip ends 4 px past second chip's left edge; label stays clear.
	c0_lbl := text_cmd(t, &u, "htop")
	c1_av := find_cmd(t, &u, .Rect, {RIGHT - 97 - (85 - 4) + 5, Y + 5, 20, 20})
	testing.expect(t, c0_lbl.rect.x + c0_lbl.rect.w < c1_av.rect.x, "chip label stays readable before next avatar")
	// Total row width reflects overlap: 67 + 85 + 97 - 2*4 = 241.
	c0_pill_x := RIGHT - (67 + 85 + 97 - 8)
	_ = find_cmd(t, &u, .Rect, {c0_pill_x, Y, 67, 30})
}

@(test)
popup_chips_unified_always_stack_with_count_and_inline_add :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	props := props_of(THREE[:], 400)
	props.always_stack = true
	props.show_count = true
	props.show_add_button = true
	frame(&u, props)

	// Labels are not expanded; stacked avatars + total count "3" are shown in one pill.
	cnt := text_cmd(t, &u, "3")
	_ = text_cmd(t, &u, "H")
	for c in gui.commands(&u) {
		testing.expect(t, !(c.kind == .Text && c.text == "htop"), "always_stack never spreads chip labels")
	}

	// Clicking the count/avatar cluster triggers overflow_clicked (not add_clicked).
	_, res := click(&u, props, center(cnt.rect))
	testing.expect(t, res.overflow_clicked && !res.add_clicked, "stack click reports overflow_clicked")

	// Clicking the trailing inline add button triggers add_clicked (not overflow_clicked).
	_, res = click(&u, props, {RIGHT - 15, Y + 15})
	testing.expect(t, res.add_clicked && !res.overflow_clicked, "inline add click reports add_clicked")
}

@(test)
popup_chips_clickable_stack_avatars_direct_click_and_hover :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	props := props_of(THREE[:], 400)
	props.always_stack = true
	props.clickable_stack_avatars = true
	props.show_count = true
	props.count_hint = "Show all popups"
	props.show_add_button = true
	frame(&u, props)

	h_av := text_cmd(t, &u, "H")
	cnt := text_cmd(t, &u, "3")

	// Hovering an avatar shows pointer cursor, a fill behind it, and its popup title hint.
	gui.input_mouse_move(&u, center(h_av.rect).x, center(h_av.rect).y)
	frame(&u, props)
	frame(&u, props)
	testing.expect_value(t, u.cursor, gui.Cursor.Pointer)
	_ = text_cmd(t, &u, "htop")
	c := center(h_av.rect)
	testing.expect_value(t, find_cmd(t, &u, .Rect, {c.x - 11, c.y - 11, 22, 22}).color, gui.Color(0x45475A80))

	// Clicking an avatar reports clicked + its chip id directly (NOT overflow_clicked).
	_, res := click(&u, props, center(h_av.rect))
	testing.expect_value(t, res, w.Popup_Chips_Result{clicked = true, clicked_id = THREE[0].id})

	// Hovering the count badge shows its hint; clicking it opens overflow.
	gui.input_mouse_move(&u, center(cnt.rect).x, center(cnt.rect).y)
	frame(&u, props)
	frame(&u, props)
	_ = text_cmd(t, &u, "Show all popups")
	_, res = click(&u, props, center(cnt.rect))
	testing.expect_value(t, res, w.Popup_Chips_Result{overflow_clicked = true})
}
