package gui_tests

// Toast: the look and layout of the default theme, its two buttons, what is
// left out when empty, long titles, and zero allocations per frame.

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"

@(private = "file")
RED :: gui.Color(0xF38BA8FF)
@(private = "file")
RED_RIM :: gui.Color(0xF38BA842)
@(private = "file")
WIN :: [2]f32{800, 600}

// With 6 px a rune: dot 20..28, title 36..60, context 64..100, status 108..144,
// Open 152..192, divider 200, +N 209..235, right padding to 241.
@(private = "file")
PROPS :: w.Toast_Props {
	x             = 8,
	y             = 8,
	title         = "vite",
	context_label = "in WEB",
	status        = "failed",
	accent_color  = RED,
	rim_color     = RED_RIM,
	more_count    = 2,
}

@(private = "file")
measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * 6, size + 2} // even heights at 12 and 10 px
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
frame :: proc(ui: ^gui.Ui, props: w.Toast_Props) -> w.Toast_Result {
	gui.frame_begin(ui, WIN.x, WIN.y, 0)
	res := w.toast(ui, props)
	gui.frame_end(ui)
	return res
}

// click returns the results of the press and of the release.
@(private = "file")
click :: proc(ui: ^gui.Ui, props: w.Toast_Props, p: [2]f32) -> (press, release: w.Toast_Result) {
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

@(private = "file")
has_rect :: proc(ui: ^gui.Ui, rect: gui.Layout_Rect, color: gui.Color, radius: f32) -> bool {
	for c in gui.commands(ui) do if c.kind == .Rect && c.rect == rect && c.color == color && c.radius == radius do return true
	return false
}

@(private = "file")
count :: proc(ui: ^gui.Ui, kind: gui.Cmd_Kind) -> (n: int) {
	for c in gui.commands(ui) do if c.kind == kind do n += 1
	return
}

@(test)
toast_default_look :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	testing.expect_value(t, frame(&u, PROPS), w.Toast_Result{})
	testing.expect(t, gui.wants_frame(&u, 0), "the first frame asks for one that knows the rect")
	res := frame(&u, PROPS)
	pill := gui.Layout_Rect{8, 8, 233, 30}
	testing.expect_value(t, res.rect, pill)
	testing.expect(t, !gui.wants_frame(&u, 0), "then it is at rest")

	for c in gui.commands(&u) {
		#partial switch c.kind {
		case .Shadow:
			testing.expect_value(t, c.shadow, gui.Shadow{offset = {0, 6}, blur = 18, color = 0x00000073})
		case .Border:
			testing.expect_value(t, c.rect, pill)
			testing.expect_value(t, c.color, RED_RIM)
			testing.expect_value(t, c.border_width, 1)
		case .Rect:
			if c.rect != pill do continue
			testing.expect_value(t, c.color, gui.Color(0x313244F5))
			testing.expect_value(t, c.top_highlight, gui.Color(0xFFFFFF17))
			testing.expect_value(t, c.bottom_shade, gui.Color(0x00000059))
			testing.expect_value(t, c.radius, 15)
		}
	}
	testing.expect_value(t, count(&u, .Shadow), 1)
	testing.expect_value(t, count(&u, .Border), 1)
	testing.expect_value(t, count(&u, .Rect), 5) // pill, dot, Open, divider, +N

	testing.expect(t, has_rect(&u, {20, 19, 8, 8}, RED, 4), "status dot")
	testing.expect(t, has_rect(&u, {152, 13, 40, 20}, 0xFFFFFF14, 10), "Open")
	testing.expect(t, has_rect(&u, {200, 16, 1, 14}, 0xFFFFFF1A, 0), "divider")
	testing.expect(t, has_rect(&u, {209, 13, 26, 20}, 0x45475AFF, 10), "+N")

	Want :: struct {
		text:   string,
		x:      f32,
		color:  gui.Color,
		size:   f32,
		weight: gui.Font_Weight,
	}
	wants := [?]Want {
		{"vite", 36, 0xCDD6F4FF, 12, .Semi_Bold},
		{"in WEB", 64, 0xA6ADC8FF, 12, .Regular},
		{"failed", 108, RED, 12, .Semi_Bold},
		{"Open", 160, 0xCDD6F4FF, 11, .Regular},
		{"+2", 216, 0xCDD6F4FF, 10, .Bold},
	}
	testing.expect_value(t, count(&u, .Text), len(wants))
	for want in wants {
		c := text_cmd(t, &u, want.text)
		testing.expect_value(t, c.rect.x, want.x)
		testing.expect_value(t, c.color, want.color)
		testing.expect_value(t, c.font_size, want.size)
		testing.expect_value(t, c.font_weight, want.weight)
		testing.expectf(t, abs(center(c.rect).y - center(pill).y) <= 0.5, "%q is centered vertically: %v", want.text, c.rect)
	}
}

@(test)
toast_buttons_report_their_own_click :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	frame(&u, PROPS)

	press, release := click(&u, PROPS, center(text_cmd(t, &u, "Open").rect))
	testing.expect(t, !press.action_clicked, "a press alone is no click")
	testing.expect(t, release.action_clicked && !release.more_clicked, "Open")
	testing.expect(t, !frame(&u, PROPS).action_clicked, "a click is reported once")

	press, release = click(&u, PROPS, center(text_cmd(t, &u, "+2").rect))
	testing.expect(t, !press.more_clicked, "a press alone is no click")
	testing.expect(t, release.more_clicked && !release.action_clicked, "+N")
	testing.expect(t, !frame(&u, PROPS).more_clicked, "a click is reported once")

	title := center(text_cmd(t, &u, "vite").rect)
	_, release = click(&u, PROPS, title)
	testing.expect(t, !release.action_clicked && !release.more_clicked, "the title is not a button")
	testing.expect(t, gui.pointer_over_ui(&u, title), "but keeps the pointer from what is below")

	// Let go somewhere else: no click.
	open := center(text_cmd(t, &u, "Open").rect)
	gui.input_mouse_move(&u, open.x, open.y)
	frame(&u, PROPS)
	gui.input_mouse_button(&u, true)
	frame(&u, PROPS)
	gui.input_mouse_move(&u, title.x, title.y)
	gui.input_mouse_button(&u, false)
	testing.expect(t, !frame(&u, PROPS).action_clicked, "released outside the button")
}

@(test)
toast_buttons_light_up_under_the_pointer :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	frame(&u, PROPS)

	open, more := gui.Layout_Rect{152, 13, 40, 20}, gui.Layout_Rect{209, 13, 26, 20}
	theme := w.TOAST_THEME_DEFAULT
	gui.input_mouse_move(&u, center(open).x, center(open).y)
	frame(&u, PROPS)
	testing.expect(t, has_rect(&u, open, theme.button_hover_bg, 10) && has_rect(&u, more, theme.more_bg, 10), "only Open")
	testing.expect_value(t, u.cursor, gui.Cursor.Pointer)
	gui.input_mouse_move(&u, center(more).x, center(more).y)
	frame(&u, PROPS)
	testing.expect(t, has_rect(&u, open, theme.button_bg, 10) && has_rect(&u, more, theme.more_hover_bg, 10), "only +N")
}

@(test)
toast_more_count_boundaries :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	props := PROPS
	for n in ([]int{0, -1, min(int)}) {
		props.more_count = n
		frame(&u, props)
		testing.expect_value(t, frame(&u, props).rect, gui.Layout_Rect{8, 8, 190, 30}) // Open, then the padding
		testing.expect_value(t, count(&u, .Rect), 3) // pill, dot, Open
		testing.expect_value(t, count(&u, .Text), 4)
	}
	props.more_count = 1
	frame(&u, props)
	text_cmd(t, &u, "+1")
	props.more_count = max(int)
	frame(&u, props)
	text_cmd(t, &u, "+9223372036854775807")
}

@(test)
toast_defaults_and_empty_parts :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	frame(&u, {})
	testing.expect_value(t, len(gui.commands(&u)), 0) // no title, no toast

	frame(&u, {title = "vite"})
	testing.expect_value(t, count(&u, .Text), 2)
	text_cmd(t, &u, "Open")
	testing.expect(t, has_rect(&u, {12, 11, 8, 8}, w.TOAST_THEME_DEFAULT.accent, 4), "the theme's accent")
	for c in gui.commands(&u) {
		testing.expect_value(t, c.opacity, 1)
		if c.kind == .Border do testing.expect_value(t, c.color, w.TOAST_THEME_DEFAULT.rim)
	}

	// A theme that names no sizes gets the default ones.
	frame(&u, {title = "vite", action_label = "Show", opacity = 0.5, theme = {bg = 0x112233FF}})
	testing.expect_value(t, text_cmd(t, &u, "Show").font_size, 11)
	found := false
	for c in gui.commands(&u) {
		if c.kind != .Clip_Push && c.kind != .Clip_Pop do testing.expect_value(t, c.opacity, 0.5)
		found ||= c.kind == .Rect && c.color == 0x112233FF && c.rect.h == 30
	}
	testing.expect(t, found, "the host's colour at the default height")
}

@(test)
toast_long_title_gives_way_to_the_buttons :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	props := PROPS
	props.x = 500
	props.title = "a title much longer than the room that is left beside the edge of the window"
	frame(&u, props)
	res := frame(&u, props)
	testing.expect_value(t, res.rect, gui.Layout_Rect{500, 8, 292, 30}) // 8 px from the window's edge
	clip: gui.Layout_Rect
	for c in gui.commands(&u) do if c.kind == .Clip_Push && clip == {} do clip = c.rect
	status := text_cmd(t, &u, "failed").rect
	testing.expect(t, clip.w > 0 && clip.x + clip.w <= status.x, "the title is cut before the status")
	testing.expect_value(t, status.w, 36)
	_, release := click(&u, props, center(text_cmd(t, &u, "+2").rect))
	testing.expect(t, release.more_clicked, "the buttons keep their size and place")
}

@(test)
toast_context_gives_way_before_the_title :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	props := PROPS
	props.context_label = "a context much longer than the toast may be"
	props.max_width = 233
	frame(&u, props)
	testing.expect_value(t, frame(&u, props).rect, gui.Layout_Rect{8, 8, 233, 30})
	clips: [dynamic]gui.Layout_Rect
	defer delete(clips)
	for c in gui.commands(&u) do if c.kind == .Clip_Push do append(&clips, c.rect)
	if !testing.expect_value(t, len(clips), 2) do return
	testing.expect(t, abs(clips[0].w - 24) <= 1, "the whole title")
	testing.expect(t, abs(clips[1].w - 36) <= 1, "the context has the rest")

	// A max_width past the window's edge does not count.
	props.x, props.max_width = 700, 500
	frame(&u, props)
	testing.expect_value(t, frame(&u, props).rect.w, 92)
}

@(private = "file")
COMPACT :: w.Toast_Props {
	x            = 8,
	y            = 8,
	title        = "vite",
	status       = "failed",
	accent_color = RED,
	hide_action  = true,
}

@(test)
toast_without_action_is_one_button :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	frame(&u, COMPACT)
	res := frame(&u, COMPACT)
	testing.expect_value(t, res.rect, gui.Layout_Rect{8, 8, 108, 30}) // dot, title, status, 12 at both ends
	testing.expect_value(t, count(&u, .Text), 2)
	testing.expect_value(t, count(&u, .Rect), 2) // pill and dot
	testing.expect(t, !res.action_clicked)

	title, status := center(text_cmd(t, &u, "vite").rect), center(text_cmd(t, &u, "failed").rect)
	for p in ([?][2]f32{title, status, {11, 23}, {113, 23}}) {
		press, release := click(&u, COMPACT, p)
		testing.expect(t, !press.action_clicked, "a press alone is no click")
		testing.expectf(t, release.action_clicked && !release.more_clicked, "a click at %v", p)
		testing.expect_value(t, u.cursor, gui.Cursor.Pointer)
		testing.expect(t, !frame(&u, COMPACT).action_clicked, "a click is reported once")
	}
	_, release := click(&u, COMPACT, {200, 23})
	testing.expect(t, !release.action_clicked, "beside the toast")

	// "+N" keeps its own click.
	props := COMPACT
	props.more_count = 2
	frame(&u, props)
	_, release = click(&u, props, center(text_cmd(t, &u, "+2").rect))
	testing.expect(t, release.more_clicked && !release.action_clicked, "+N")
	_, release = click(&u, props, title)
	testing.expect(t, release.action_clicked && !release.more_clicked, "the rest")

	props.non_interactive = true
	_, release = click(&u, props, title)
	testing.expect(t, release == {rect = release.rect}, "a toast that fades out takes no click")
}

@(test)
toast_leading_icon_and_no_dot :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	props := COMPACT
	props.leading_icon = "!"
	frame(&u, props)
	testing.expect_value(t, count(&u, .Rect), 1) // only the pill
	icon := text_cmd(t, &u, "!")
	testing.expect_value(t, icon.rect.x, 20)
	testing.expect_value(t, icon.color, w.TOAST_THEME_DEFAULT.title_text)
	testing.expect_value(t, text_cmd(t, &u, "vite").rect.x, 34)

	props.no_dot = true
	frame(&u, props)
	testing.expect_value(t, text_cmd(t, &u, "!").rect.x, 20)

	props.leading_icon = ""
	frame(&u, props)
	testing.expect_value(t, count(&u, .Rect), 1)
	testing.expect_value(t, text_cmd(t, &u, "vite").rect.x, 20)
}

@(test)
toast_measured_width_is_the_drawn_one :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)

	testing.expect_value(t, w.toast_measure_width(&u, PROPS), 233)
	testing.expect_value(t, w.toast_measure_width(&u, COMPACT), 108)
	testing.expect_value(t, w.toast_measure_width(&u, {}), 0)
	testing.expect_value(t, w.toast_measure_width(nil, PROPS), 0)

	variants: [6]w.Toast_Props
	for &v in variants do v = PROPS
	variants[0].hide_action = true
	variants[1].hide_action, variants[1].more_count = true, 0
	variants[2].leading_icon, variants[2].context_label = "!!", ""
	variants[3].no_dot, variants[3].status = true, ""
	variants[4].action_label, variants[4].more_count = "Show it", 12345
	variants[5].theme = w.TOAST_THEME_DEFAULT
	variants[5].theme.title_gap = 20
	for v, i in variants {
		frame(&u, v)
		testing.expectf(t, frame(&u, v).rect.w == w.toast_measure_width(&u, v), "variant %d", i)
	}

	limited := PROPS
	limited.max_width = 100
	testing.expect_value(t, w.toast_measure_width(&u, limited), 233)
}

@(test)
toast_frames_do_not_allocate :: proc(t: ^testing.T) {
	u: gui.Ui
	start(t, &u)
	defer stop(t, &u)
	for _ in 0 ..< 3 do frame(&u, PROPS)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 5 do frame(&u, PROPS) // idle
		testing.expect(t, !u.has_damage, "an idle frame repaints nothing")
		props := PROPS
		for i in 0 ..< 20 {
			props.more_count = i * 37
			props.opacity = f32(i + 1) / 20
			click(&u, props, {172, 23}) // Open
			click(&u, props, {222, 23}) // +N
			props.hide_action, props.leading_icon = i % 2 == 0, "!" if i % 3 == 0 else ""
			props.max_width = w.toast_measure_width(&u, props) - f32(i)
			click(&u, props, {50, 23})
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}
