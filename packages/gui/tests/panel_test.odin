package gui_tests

// Panel widget: the default look (artboard 9h), the action pill with its clicks
// and drag, theme overrides, opacity, rejected input and the progress bar
// (artboard 9i).

import "core:math"
import "core:mem"
import "core:testing"
import "core:time"
import gui ".."
import w "../widgets"

@(private = "file")
CONTENT :: gui.Layout_Rect{150, 120, 500, 320}
@(private = "file")
MINIMIZE :: "−"
@(private = "file")
CLOSE :: "×"

@(private = "file")
measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 7, size * 1.2}
}

@(private = "file")
draw :: proc(t: ^testing.T, u: ^gui.Ui, props: w.Panel_Props) {
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	testing.expect_value(t, gui.init(u, cfg), nil)
	_ = frame_at(u, props, 0)
}

@(private = "file")
frame_at :: proc(u: ^gui.Ui, props: w.Panel_Props, now: time.Duration) -> w.Panel_Result {
	gui.frame_begin(u, 800, 600, now)
	res := w.panel(u, props)
	gui.frame_end(u)
	return res
}

@(private = "file")
find :: proc(u: ^gui.Ui, kind: gui.Cmd_Kind, color: gui.Color) -> (gui.Cmd, bool) {
	for c in gui.commands(u) {
		if c.kind == kind && c.color == color do return c, true
	}
	return {}, false
}

@(private = "file")
find_text :: proc(u: ^gui.Ui, text: string) -> (gui.Cmd, bool) {
	for c in gui.commands(u) {
		if c.kind == .Text && c.text == text do return c, true
	}
	return {}, false
}

@(private = "file")
mid :: proc(r: gui.Layout_Rect) -> [2]f32 {
	return {r.x + r.w / 2, r.y + r.h / 2}
}

// click presses and releases at pos and returns what the panel said about it.
@(private = "file")
click :: proc(u: ^gui.Ui, props: w.Panel_Props, pos: [2]f32) -> (press, release: w.Panel_Result) {
	gui.input_mouse_move(u, pos.x, pos.y)
	_ = frame_at(u, props, 0)
	gui.input_mouse_button(u, true)
	press = frame_at(u, props, 0)
	gui.input_mouse_button(u, false)
	release = frame_at(u, props, 0)
	return
}

@(test)
panel_default_look :: proc(t: ^testing.T) {
	u: gui.Ui
	draw(t, &u, {content_rect = CONTENT, modal = true})
	defer gui.destroy(&u)

	scrim, has_scrim := find(&u, .Rect, 0x11111B9E)
	testing.expect(t, has_scrim, "scrim")
	testing.expect_value(t, scrim.rect, gui.Layout_Rect{0, 0, 800, 600})

	face, has_face := find(&u, .Rect, 0x1E1E2EFF)
	testing.expect(t, has_face, "face")
	testing.expect_value(t, face.rect, CONTENT)
	testing.expect_value(t, face.radius, f32(10))
	testing.expect_value(t, face.top_highlight, gui.Color(0xFFFFFF1A))
	testing.expect_value(t, face.bottom_shade, gui.Color(0))

	border, has_border := find(&u, .Border, 0xFFFFFF14)
	testing.expect(t, has_border, "border")
	testing.expect_value(t, border.border_width, f32(1))

	drop, has_drop := find(&u, .Shadow, 0x00000099)
	testing.expect(t, has_drop, "drop shadow")
	testing.expect_value(t, drop.shadow, gui.Shadow{offset = {0, 20}, blur = 56, color = 0x00000099})

	outline, has_outline := find(&u, .Shadow, 0x00000080)
	testing.expect(t, has_outline, "outline")
	testing.expect_value(t, outline.rect, CONTENT)
	testing.expect_value(t, outline.radius, f32(10))
	testing.expect_value(t, outline.shadow, gui.Shadow{spread = 1, color = 0x00000080})
	testing.expect_value(t, len(gui.errors_take(&u)), 0)
}

@(test)
panel_pill_look :: proc(t: ^testing.T) {
	for status in ([?]string{"", "failed"}) {
		u: gui.Ui
		props := w.Panel_Props{content_rect = CONTENT, status = status, status_color = RED}
		draw(t, &u, props)
		defer gui.destroy(&u)

		pill, ok := find(&u, .Rect, 0x313244FF)
		if !testing.expect(t, ok, "pill") do return
		testing.expect_value(t, pill.rect.y, CONTENT.y - w.PANEL_PILL_RISE)
		testing.expect_value(t, pill.rect.h, f32(28))
		testing.expect(t, abs(pill.rect.x + pill.rect.w - CONTENT.x - CONTENT.w) <= 1, "ends with the card")
		testing.expect_value(t, pill.radius, f32(14))
		testing.expect_value(t, pill.top_highlight, gui.Color(0xFFFFFF14))
		testing.expect_value(t, pill.bottom_shade, gui.Color(0x00000059))
		border, _ := find(&u, .Border, 0xFFFFFF0F)
		testing.expect_value(t, border.border_width, f32(1))
		shadow, _ := find(&u, .Shadow, 0x00000066)
		testing.expect_value(t, shadow.shadow, gui.Shadow{offset = {0, 2}, blur = 8, color = 0x00000066})

		want := w.panel_pill_rect(&u, props)
		testing.expect(t, abs(want.x - pill.rect.x) <= 1 && abs(want.w - pill.rect.w) <= 1, "panel_pill_rect says where it is")
		testing.expect_value(t, [2]f32{want.y, want.h}, [2]f32{pill.rect.y, pill.rect.h})

		// Two round buttons inside the pill, minimize left of close, status left of both.
		buttons := 0
		for c in gui.commands(&u) {
			if c.kind != .Rect || c.color != 0x45475AFF do continue
			buttons += 1
			testing.expect_value(t, [3]f32{c.rect.w, c.rect.h, c.radius}, [3]f32{22, 22, 11})
			testing.expect(t, c.rect.x >= pill.rect.x && c.rect.x + c.rect.w <= pill.rect.x + pill.rect.w, "inside the pill")
			testing.expect_value(t, c.rect.y, pill.rect.y + 3)
		}
		testing.expect_value(t, buttons, 2)
		minimize, has_minimize := find_text(&u, MINIMIZE)
		close, has_close := find_text(&u, CLOSE)
		testing.expect(t, has_minimize && has_close && minimize.rect.x < close.rect.x, "minimize, then close")
		label, has_label := find_text(&u, "failed")
		testing.expect_value(t, has_label, status != "")
		if has_label {
			testing.expect_value(t, label.color, RED)
			testing.expect(t, label.rect.x > pill.rect.x && label.rect.x + label.rect.w < minimize.rect.x, "left of the buttons")
		}
	}
}

// A card narrower than its pill, at the window's left edge.
@(test)
panel_pill_stays_whole_on_a_narrow_card :: proc(t: ^testing.T) {
	u: gui.Ui
	draw(t, &u, {content_rect = {4, 100, 30, 30}, status = "running"})
	defer gui.destroy(&u)
	pill, ok := find(&u, .Rect, 0x313244FF)
	testing.expect(t, ok && pill.rect.x == 0, "from the left edge")
}

@(test)
panel_buttons_and_scrim_report_their_clicks :: proc(t: ^testing.T) {
	u: gui.Ui
	props := w.Panel_Props{content_rect = CONTENT, modal = true, scrim_rect = {0, 50, 800, 550}}
	draw(t, &u, props)
	defer gui.destroy(&u)

	minimize, _ := find_text(&u, MINIMIZE)
	close, _ := find_text(&u, CLOSE)
	Case :: struct {
		pos:  [2]f32,
		want: w.Panel_Result,
	}
	for c in ([?]Case {
		{mid(minimize.rect), {minimize_clicked = true}},
		{mid(close.rect), {close_clicked = true}},
		{{20, 300}, {scrim_clicked = true}},
		{{20, 20}, {}}, // above the scrim
		{mid(CONTENT), {}}, // the content is the host's
	}) {
		press, release := click(&u, props, c.pos)
		testing.expect_value(t, press, w.Panel_Result{})
		testing.expect_value(t, release, c.want)
		testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
	}
	testing.expect(t, !gui.pointer_over_ui(&u, mid(CONTENT)), "the host has the pointer on the content")
	testing.expect(t, gui.pointer_over_ui(&u, {20, 300}), "and not on the scrim")

	// Hovered, a button gets lighter.
	pos := mid(close.rect)
	gui.input_mouse_move(&u, pos.x, pos.y)
	_ = frame_at(&u, props, 0)
	_ = frame_at(&u, props, 0)
	hovered, ok := find(&u, .Rect, 0x585B70FF)
	testing.expect(t, ok && hovered.rect.x < pos.x && hovered.rect.x + hovered.rect.w > pos.x, "hover")
}

@(test)
panel_pill_drag_reports_the_way_of_the_pointer :: proc(t: ^testing.T) {
	u: gui.Ui
	props := w.Panel_Props{content_rect = CONTENT}
	draw(t, &u, props)
	defer gui.destroy(&u)
	pill := w.panel_pill_rect(&u, props)
	at := [2]f32{pill.x + 6, pill.y + 14}

	gui.input_mouse_move(&u, at.x, at.y)
	testing.expect(t, !frame_at(&u, props, 0).dragged, "hovering is no drag")
	gui.input_mouse_button(&u, true)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{dragged = true})

	// The card follows, as a host would do it: the sum is the way of the pointer.
	sum: [2]f32
	for step in ([?][2]f32{{10, 5}, {-300, 40}, {0, 0}, {7, -90}}) {
		at += step
		gui.input_mouse_move(&u, at.x, at.y)
		res := frame_at(&u, props, 0)
		testing.expect(t, res.dragged, "held")
		testing.expect_value(t, res.drag_delta, step)
		sum += res.drag_delta
		props.content_rect.x, props.content_rect.y = CONTENT.x + sum.x, CONTENT.y + sum.y
	}
	// Moved and released between two frames.
	at += {3, 4}
	gui.input_mouse_move(&u, at.x, at.y)
	gui.input_mouse_button(&u, false)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{dragged = true, drag_delta = {3, 4}})
	gui.input_mouse_move(&u, at.x + 50, at.y)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
}

@(test)
panel_pill_title :: proc(t: ^testing.T) {
	u: gui.Ui
	draw(t, &u, {content_rect = CONTENT})
	defer gui.destroy(&u)
	plain := w.panel_pill_rect(&u, {content_rect = CONTENT}).w
	with_status := w.panel_pill_rect(&u, {content_rect = CONTENT, status = "failed"}).w
	LONG :: "a title that is a good deal longer than any pill has room for"

	Case :: struct {
		title:  string,
		status: string,
		card_w: f32,
		title_w: f32, // on the pill; 0 = left out
		cut:    bool,
	}
	for c in ([?]Case {
		{"logs", "", 500, 28, false}, // 7 px each
		{"logs", "failed", 500, 28, false},
		{LONG, "", 500, 160, true},
		{LONG, "", plain + 4 + 50, 50, true}, // the pill is as wide as the card
		{LONG, "failed", with_status + 4 + 50, 50, true},
		{LONG, "", plain + 4 + 10, 0, false}, // no room worth having
		{"ab", "", plain + 4 + 14, 14, false}, // but a short one fits
		{"logs", "", 30, 0, false},
		{"", "", 500, 0, false},
	}) {
		props := w.Panel_Props{content_rect = {150, 120, c.card_w, 320}, title = c.title, status = c.status}
		_ = frame_at(&u, props, 0)
		base := plain if c.status == "" else with_status
		pill := w.panel_pill_rect(&u, props)
		testing.expect(t, abs(pill.w - (base + (4 + c.title_w if c.title_w > 0 else 0))) < 0.01, "the pill has room for the title")

		title, shown := find_text(&u, c.title)
		testing.expect_value(t, shown, c.title_w > 0)
		clip: gui.Cmd
		clipped := false
		for cmd in gui.commands(&u) do if cmd.kind == .Clip_Push do clip, clipped = cmd, true
		testing.expect_value(t, clipped, c.cut)
		if !shown do continue
		testing.expect_value(t, title.color, gui.Color(0xCDD6F4FF))
		testing.expect_value(t, title.font_size, f32(11))
		testing.expect_value(t, title.font_weight, gui.Font_Weight.Semi_Bold)
		next, _ := find_text(&u, c.status if c.status != "" else MINIMIZE)
		right := clip.rect.x + clip.rect.w if c.cut else title.rect.x + title.rect.w
		testing.expect(t, title.rect.x > pill.x + 10 && right <= next.rect.x, "between the grip and what follows")
		if c.cut do testing.expect(t, abs(clip.rect.w - c.title_w) <= 1, "cut to its room")
	}
	testing.expect_value(t, len(gui.errors_take(&u)), 0)
}

@(test)
panel_title_drags_the_pill :: proc(t: ^testing.T) {
	u: gui.Ui
	props := w.Panel_Props{content_rect = CONTENT, title = "logs"}
	draw(t, &u, props)
	defer gui.destroy(&u)
	title, _ := find_text(&u, "logs")
	at := mid(title.rect)
	gui.input_mouse_move(&u, at.x, at.y)
	_ = frame_at(&u, props, 0)
	gui.input_mouse_button(&u, true)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{dragged = true})
	gui.input_mouse_move(&u, at.x + 12, at.y - 7)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{dragged = true, drag_delta = {12, -7}})
}

@(test)
panel_corner_resize_reports_the_way_of_the_pointer :: proc(t: ^testing.T) {
	u: gui.Ui
	props := w.Panel_Props{content_rect = CONTENT}
	draw(t, &u, props)
	defer gui.destroy(&u)
	corner := [2]f32{CONTENT.x + CONTENT.w, CONTENT.y + CONTENT.h}
	at := corner - 8

	// The zone is the corner's 16 by 16; the rest of the card is the host's.
	for p in ([?][2]f32{corner - 1, corner - 15}) do testing.expect(t, gui.pointer_over_ui(&u, p), "on the handle")
	for p in ([?][2]f32{corner - 17, corner - {17, 2}, corner - {2, 17}, corner + 1}) do testing.expect(t, !gui.pointer_over_ui(&u, p), "beside it")

	dots :: proc(u: ^gui.Ui) -> (n: int) {
		for c in gui.commands(u) do if c.kind == .Rect && c.color == 0x7F849CFF && c.rect.y > CONTENT.y do n += 1
		return
	}
	testing.expect_value(t, dots(&u), 0)
	gui.input_mouse_move(&u, at.x, at.y)
	_ = frame_at(&u, props, 0)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
	testing.expect_value(t, dots(&u), 6)

	gui.input_mouse_button(&u, true)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{resized = true})
	// The card follows only down to a smallest size, as a host would do it.
	sum: [2]f32
	for step in ([?][2]f32{{10, 5}, {-900, -700}, {0, 0}, {950, 720}}) {
		at += step
		gui.input_mouse_move(&u, at.x, at.y)
		testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{resized = true, resize_delta = step})
		testing.expect_value(t, dots(&u), 6)
		sum += step
		props.content_rect.w, props.content_rect.h = max(50, CONTENT.w + sum.x), max(50, CONTENT.h + sum.y)
	}
	at += {3, 4}
	gui.input_mouse_move(&u, at.x, at.y)
	gui.input_mouse_button(&u, false)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{resized = true, resize_delta = {3, 4}})
	gui.input_mouse_move(&u, 20, 20)
	_ = frame_at(&u, props, 0)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
	testing.expect_value(t, dots(&u), 0)
}

@(test)
panel_no_resize_leaves_the_corner_to_the_host :: proc(t: ^testing.T) {
	at := [2]f32{CONTENT.x + CONTENT.w - 8, CONTENT.y + CONTENT.h - 8}
	for no_resize in ([?]bool{false, true}) {
		u: gui.Ui
		props := w.Panel_Props{content_rect = CONTENT, no_resize = no_resize}
		draw(t, &u, props)
		defer gui.destroy(&u)
		testing.expect_value(t, gui.pointer_over_ui(&u, at), !no_resize)

		gui.input_mouse_move(&u, at.x, at.y)
		_ = frame_at(&u, props, 0)
		_ = frame_at(&u, props, 0)
		dots := 0
		for c in gui.commands(&u) do if c.kind == .Rect && c.color == 0x7F849CFF && c.rect.y > CONTENT.y do dots += 1
		testing.expect_value(t, dots, 0 if no_resize else 6)

		gui.input_mouse_button(&u, true)
		testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{resized = !no_resize})
		gui.input_mouse_move(&u, at.x + 30, at.y + 20)
		testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{resized = !no_resize, resize_delta = {} if no_resize else {30, 20}})
		gui.input_mouse_button(&u, false)
		_ = frame_at(&u, props, 0)

		// The pill works either way.
		minimize, _ := find_text(&u, MINIMIZE)
		_, release := click(&u, props, mid(minimize.rect))
		testing.expect(t, release.minimize_clicked)
		testing.expect_value(t, len(gui.errors_take(&u)), 0)
	}
}

// The handle that is held goes away: the resize ends, and does not go on by itself later.
@(test)
panel_no_resize_ends_a_resize :: proc(t: ^testing.T) {
	u: gui.Ui
	props := w.Panel_Props{content_rect = CONTENT}
	draw(t, &u, props)
	defer gui.destroy(&u)
	at := [2]f32{CONTENT.x + CONTENT.w - 8, CONTENT.y + CONTENT.h - 8}
	gui.input_mouse_move(&u, at.x, at.y)
	_ = frame_at(&u, props, 0)
	gui.input_mouse_button(&u, true)
	testing.expect(t, frame_at(&u, props, 0).resized)
	props.no_resize = true
	gui.input_mouse_move(&u, at.x + 30, at.y)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
	gui.input_mouse_button(&u, false)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
	props.no_resize = false
	_ = frame_at(&u, props, 0)
	testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
}

@(test)
panel_theme_override_and_opacity :: proc(t: ^testing.T) {
	u: gui.Ui
	draw(t, &u, {
		content_rect = CONTENT,
		opacity      = 0.5,
		theme        = {outline = 0x112233FF, bottom_shade = 0x000000FF, pill_bg = 0x445566FF},
	})
	defer gui.destroy(&u)

	_, has_outline := find(&u, .Shadow, 0x11223380)
	testing.expect(t, has_outline, "own outline, faded")
	face, has_face := find(&u, .Rect, 0x1E1E2E80)
	testing.expect(t, has_face, "default face, faded")
	testing.expect_value(t, face.bottom_shade, gui.Color(0x00000080))
	_, has_pill := find(&u, .Rect, 0x44556680)
	testing.expect(t, has_pill, "own pill, faded")
	_, has_scrim := find(&u, .Rect, 0x11111B4F)
	testing.expect(t, !has_scrim, "no scrim unless modal")
}

@(test)
panel_without_size_draws_nothing :: proc(t: ^testing.T) {
	for rect in ([?]gui.Layout_Rect{{}, {10, 10, 0, 50}, {10, 10, 50, -1}}) {
		u: gui.Ui
		props := w.Panel_Props{content_rect = rect, status = "failed", modal = true}
		draw(t, &u, props)
		testing.expect_value(t, frame_at(&u, props, 0), w.Panel_Result{})
		testing.expect_value(t, len(gui.commands(&u)), 0)
		testing.expect_value(t, w.panel_pill_rect(&u, props), gui.Layout_Rect{})
		gui.destroy(&u)
	}
}

@(private = "file")
BLUE :: gui.Color(0x89B4FAFF)
@(private = "file")
RED :: gui.Color(0xF38BA8FF)
@(private = "file")
MS :: time.Millisecond

// measure_counted counts its calls, since layout measures only what it lays out.
@(private = "file")
measure_counted :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	(^int)(user)^ += 1
	return {f32(len(text)) * 7, size * 1.2}
}

@(test)
panel_progress_determinate :: proc(t: ^testing.T) {
	Case :: struct {
		progress: f32,
		color:    gui.Color, // as given
		drawn:    gui.Color,
		width:    f32, // 0 = no bar
	}
	cases := [?]Case {
		{0.62, 0, BLUE, 310},
		{1, RED, RED, 500}, // failed
		{7, 0, BLUE, 500},
		{math.inf_f32(1), 0, BLUE, 500},
		{0, 0, BLUE, 0},
		{-1, 0, BLUE, 0},
		{math.nan_f32(), 0, BLUE, 0},
	}
	for c in cases {
		u: gui.Ui
		draw(t, &u, {
			content_rect   = CONTENT,
			progress_mode  = .Determinate,
			progress       = c.progress,
			progress_color = c.color,
		})
		defer gui.destroy(&u)

		bar, ok := find(&u, .Rect, c.drawn)
		testing.expectf(t, ok == (c.width > 0), "progress %v: bar drawn = %v", c.progress, ok)
		_, wakes := gui.next_wake(&u)
		testing.expect(t, !wakes, "a still bar asks for no frame")
		if !ok do continue
		testing.expect(t, abs(bar.rect.w - c.width) < 0.01, "width")
		testing.expect_value(t, [3]f32{bar.rect.x, bar.rect.y, bar.rect.h}, [3]f32{CONTENT.x, CONTENT.y, 2})

		// The bar sits inside a clip with the panel's shape.
		clip: gui.Cmd
		clipped := false
		for cmd in gui.commands(&u) {
			#partial switch cmd.kind {
			case .Clip_Push:
				clip = cmd
			case .Clip_Pop:
				clip = {}
			case .Rect:
				if cmd.color == c.drawn do clipped = clip.rect == CONTENT && clip.radius == 10
			}
		}
		testing.expect(t, clipped, "clipped to the panel")
	}
}

@(test)
panel_progress_none_draws_no_bar :: proc(t: ^testing.T) {
	plain, unused: gui.Ui
	draw(t, &plain, {content_rect = CONTENT})
	defer gui.destroy(&plain)
	draw(t, &unused, {content_rect = CONTENT, progress = 0.5, progress_color = RED})
	defer gui.destroy(&unused)

	testing.expect_value(t, len(gui.commands(&unused)), len(gui.commands(&plain)))
	for c in gui.commands(&plain) {
		testing.expect(t, c.kind != .Clip_Push && c.color != BLUE, "no bar and no clip")
	}
	_, wakes := gui.next_wake(&unused)
	testing.expect(t, !wakes, "no wake")
}

@(test)
panel_progress_fades_with_the_panel :: proc(t: ^testing.T) {
	u: gui.Ui
	draw(t, &u, {content_rect = CONTENT, opacity = 0.5, progress_mode = .Determinate, progress = 1})
	defer gui.destroy(&u)
	_, ok := find(&u, .Rect, 0x89B4FA80)
	testing.expect(t, ok, "faded bar")
}

@(test)
panel_progress_indeterminate_slides_without_layout :: proc(t: ^testing.T) {
	u: gui.Ui
	measured: int
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure_counted
	cfg.measure_user = &measured
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	props := w.Panel_Props{content_rect = CONTENT, progress_mode = .Indeterminate}
	_ = frame_at(&u, props, 0)
	_ = frame_at(&u, props, 0)
	measured = 0

	// One cycle: from just off the left edge to just off the right, never back.
	last := CONTENT.x - 151
	for now := time.Duration(0); now < 1600 * MS; now += 16 * MS {
		_ = frame_at(&u, props, now)
		bar, ok := find(&u, .Rect, BLUE)
		testing.expect(t, ok, "bar")
		testing.expect(t, abs(bar.rect.w - 150) < 0.01 && bar.rect.h == 2, "30% wide, 2 px high")
		testing.expect(t, bar.rect.x > last, "moves right")
		last = bar.rect.x
		wake, wakes := gui.next_wake(&u)
		testing.expect(t, wakes, "asks for the next frame")
		testing.expect_value(t, wake, now + 16 * MS)
		testing.expect_value(t, u.stats.clean, u.stats.nodes - 1) // all but the root, which is not counted
	}
	testing.expect_value(t, measured, 0)

	Point :: struct {
		now: time.Duration,
		x:   f32,
	}
	for p in ([?]Point{{0, 0}, {800 * MS, 325}, {1600 * MS, 0}, {2400 * MS, 325}}) {
		_ = frame_at(&u, props, p.now)
		bar, _ := find(&u, .Rect, BLUE)
		testing.expectf(t, abs(bar.rect.x - (CONTENT.x - 150 + p.x)) < 0.01, "at %v: x = %v", p.now, bar.rect.x)
	}

	props.progress_mode = .None
	_ = frame_at(&u, props, 2416 * MS)
	_, wakes := gui.next_wake(&u)
	testing.expect(t, !wakes, "stops asking once the bar is gone")
}

@(test)
panel_frames_do_not_allocate :: proc(t: ^testing.T) {
	for mode in ([?]w.Panel_Progress_Mode{.Determinate, .Indeterminate}) {
		u: gui.Ui
		props := w.Panel_Props{content_rect = CONTENT, modal = true, title = "logs", status = "running", progress_mode = mode}
		draw(t, &u, props)
		defer gui.destroy(&u)
		for i in 1 ..= 3 do _ = frame_at(&u, props, time.Duration(i) * 16 * MS)
		pill := w.panel_pill_rect(&u, props)

		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		{
			context.allocator = mem.tracking_allocator(&track)
			context.temp_allocator = mem.tracking_allocator(&track)
			gui.input_mouse_move(&u, pill.x + 6, pill.y + 6)
			_ = frame_at(&u, props, 0)
			gui.input_mouse_button(&u, true)
			for i in 4 ..= 100 {
				props.progress = f32(i) / 100
				gui.input_mouse_move(&u, pill.x + f32(i), pill.y + 6)
				res := frame_at(&u, props, time.Duration(i) * 16 * MS)
				testing.expect(t, res.dragged)
				props.content_rect.x += res.drag_delta.x
			}
			gui.input_mouse_button(&u, false)
			_ = frame_at(&u, props, 0)

			card := props.content_rect
			corner := [2]f32{card.x + card.w - 8, card.y + card.h - 8}
			gui.input_mouse_move(&u, corner.x, corner.y)
			_ = frame_at(&u, props, 0)
			gui.input_mouse_button(&u, true)
			for i in 0 ..< 50 {
				gui.input_mouse_move(&u, corner.x + f32(i), corner.y + f32(i))
				res := frame_at(&u, props, time.Duration(i) * 16 * MS)
				testing.expect(t, res.resized)
				props.content_rect.w += res.resize_delta.x
				props.content_rect.h += res.resize_delta.y
			}
		}
		testing.expect_value(t, track.total_allocation_count, 0)
	}
}
