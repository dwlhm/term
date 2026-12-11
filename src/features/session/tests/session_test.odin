package feature_session_tests

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import proto "../../../../packages/session_wire"
import extension "../../../../packages/vt/extension"
import vt_media "../../../../packages/vt_media"
import terminal "../../../../packages/vt"
import session "../"
import ss "../../../../packages/state_sync"
import wire "../../../../packages/state_sync/wire"

// Loopback_Link records what a session sends to its program.
Loopback_Link :: struct {
	written:  [dynamic]u8,
	size:     proto.Size_Msg,
	resized:  int,
	consumed: int,
	acked:    u64,
}

loopback_session :: proc(l: ^Loopback_Link, cols: u16 = 80, rows: u16 = 24) -> ^session.Terminal_Session {
	return session.session_create({cols = cols, rows = rows}, 0, {
		write    = proc(user: rawptr, data: []u8) { append(&(^Loopback_Link)(user).written, ..data) },
		resize   = proc(user: rawptr, size: proto.Size_Msg) {
			l := (^Loopback_Link)(user)
			l.size, l.resized = size, l.resized + 1
		},
		consumed = proc(user: rawptr, n: int) { (^Loopback_Link)(user).consumed += n },
		frame_ack = proc(user: rawptr, seq: u64) { (^Loopback_Link)(user).acked = seq },
		user     = l,
	})
}

// feed gives program output to the session's Terminal the way the core does
// (the only tier that parses, D1) and takes the events it raised.
feed :: proc(sess: ^session.Terminal_Session, s: string) {
	terminal.terminal_feed_string(&sess.term, s)
	session.session_take_terminal_events(sess)
}

row_text :: proc(sess: ^session.Terminal_Session, r: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in 0..<sess.term.cols {
		ch := session.session_get_cell(sess, r, c).char
		strings.write_byte(&b, u8(ch) if ch >= 32 && ch <= 126 else ' ')
	}
	return strings.trim_right_space(strings.to_string(b))
}

// A viewer drains frames: it applies them as cells, acknowledges them and
// gives the link its credit back; it parses no PTY bytes.
@test
test_session_drain_applies_frames_and_credits_link :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	session.session_enable_sync(sess)
	run := [1]ss.Run{{cells = 15, text = "REAL_SESSION_OK"}}
	row := [1]ss.Row{{line = 0, gen = 1, runs = run[:]}}
	view := [1]ss.Grid_View{{rows = 24, cols = 80, changed = row[:]}}
	f := ss.Frame{seq = 1, epoch = 1, views = view[:]}
	msg := make([dynamic]u8, context.temp_allocator)
	at := wire.begin_message(&msg)
	wire.encode_frame(&f, &msg)
	wire.end_message(&msg, at)
	session.session_inbox_push(sess, msg[:])
	n, shown := session.session_drain(sess)
	testing.expect(t, n == len(msg) && shown && l.consumed == len(msg), "the frame's bytes were drained and credited")
	testing.expect_value(t, l.acked, u64(1))
	testing.expect_value(t, row_text(sess, 0), "REAL_SESSION_OK")
	none, still := session.session_drain(sess)
	testing.expect(t, none == 0 && !still, "nothing more to drain")
}

@test
test_session_inbox_is_bounded :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	big := make([]u8, session.SESSION_INBOX_BYTES)
	defer delete(big)
	testing.expect(t, session.session_inbox_push(sess, big), "one window fits")
	testing.expect(t, !session.session_inbox_push(sess, big[:1]), "past the window is refused, never grown")
	testing.expect(t, session.session_inbox_pending(sess))
}

@test
test_session_osc_extensions :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	feed(sess, "\x1b]0;My Cool Window\x07\x1b]7;file:///Users/dwlhm/project/term\x07\x1b]133;A\x07")
	testing.expect_value(t, session.session_get_title(sess), "My Cool Window")
	testing.expect_value(t, session.session_get_cwd(sess), "file:///Users/dwlhm/project/term")
	testing.expect_value(t, session.session_get_cwd_path(sess), "/Users/dwlhm/project/term")
	testing.expect(t, session.session_is_in_prompt(sess), "Expected in_prompt == true from OSC 133;A")

	copied_clipboard: string
	session.session_set_clipboard_sink(sess, proc(user_data: rawptr, text: string) -> bool {
		(^string)(user_data)^ = strings.clone(text)
		return true
	}, &copied_clipboard)
	feed(sess, "\x1b]52;c;TmVvdmltQ2xpcA==\x07")
	testing.expect_value(t, copied_clipboard, "NeovimClip")
	delete(copied_clipboard)

	feed(sess, "\x1b]22;pointer\x07\x1b]1337;ScrollSpeed=0.75\x07")
	testing.expect_value(t, session.session_get_pointer_shape(sess), "pointer")
	testing.expect_value(t, sess.custom_scroll_speed, 0.75)

	// Notifications: OSC 9 and OSC 777
	feed(sess, "\x1b]9;Build Finished\x07")
	notif9, ok9 := session.session_take_notification(sess)
	testing.expect(t, ok9, "Expected notification from OSC 9")
	testing.expect_value(t, extension.terminal_notification_body(&notif9), "Build Finished")

	feed(sess, "\x1b]777;notify;Cargo;Done in 3s\x07")
	notif777, ok777 := session.session_take_notification(sess)
	testing.expect(t, ok777, "Expected notification from OSC 777")
	testing.expect_value(t, extension.terminal_notification_title(&notif777), "Cargo")
	testing.expect_value(t, extension.terminal_notification_body(&notif777), "Done in 3s")
}

@test
test_session_resize_reaches_terminal_and_link :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	session.session_resize(sess, 120, 40, 1200, 800)
	testing.expect_value(t, sess.term.cols, 120)
	testing.expect_value(t, sess.term.rows, 40)
	testing.expect_value(t, l.resized, 1)
	testing.expect_value(t, l.size, proto.Size_Msg{cols = 120, rows = 40, xpixel = 1200, ypixel = 800})
}

@test
test_session_title_resolution :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	buf: [256]u8
	testing.expect_value(t, session.session_resolve_title(sess, buf[:], "Fallback"), "Fallback")
	session.session_set_info(sess, 42, 42, true, 0, "nvim", "/tmp")
	testing.expect_value(t, session.session_resolve_title(sess, buf[:], "Fallback"), "nvim")
	session.session_set_info(sess, 42, 42, true, 0, "zsh", "/tmp")
	testing.expect_value(t, session.session_resolve_title(sess, buf[:], "Fallback"), "tmp")
	feed(sess, "\x1b]0;Custom OSC\x07")
	testing.expect_value(t, session.session_resolve_title(sess, buf[:], "Fallback"), "Custom OSC")
}

@test
test_pure_tab_title_selection :: proc(t: ^testing.T) {
	// 1. Rename user menempel (wins over everything)
	t1 := session.session_select_tab_title({
		custom_title  = "Custom Tab",
		program_title = "Claude Task",
		running_cmd   = "make test",
		is_running    = true,
		cwd           = "/Users/dwlhm/project/term",
	})
	testing.expect_value(t, t1, "Custom Tab")

	// 2. Program title > perintah jalan
	t2 := session.session_select_tab_title({
		program_title = "Claude Task",
		running_cmd   = "make test",
		is_running    = true,
		cwd           = "/Users/dwlhm/project/term",
	})
	testing.expect_value(t, t2, "Claude Task")

	// 3. Perintah jalan > folder
	t3 := session.session_select_tab_title({
		running_cmd = "make test",
		is_running  = true,
		cwd         = "/Users/dwlhm/project/term",
	})
	testing.expect_value(t, t3, "make test")

	// 4. Di prompt = nama folder
	t4 := session.session_select_tab_title({
		is_running = false,
		cwd        = "/Users/dwlhm/project/term",
	})
	testing.expect_value(t, t4, "term")

	// 5. Wrapper tidak pernah muncul (.claude-wrapped -> claude)
	t5 := session.session_select_tab_title({
		running_cmd = ".claude-wrapped",
		is_running  = true,
		cwd         = "/Users/dwlhm/project/term",
	})
	testing.expect_value(t, t5, "claude")

	// 6. Non-unwrappable wrapper falls back to folder, never shows wrapper
	t6 := session.session_select_tab_title({
		running_cmd = "generic-wrapped",
		is_running  = true,
		cwd         = "/Users/dwlhm/project/term",
	})
	testing.expect(t, !strings.contains(t6, "wrapped"), "wrapper must never appear")

	// 7. Icon resolution
	testing.expect_value(t, session.session_resolve_icon("claude-code", ""), "✦")
	testing.expect_value(t, session.session_resolve_icon("", "nvim"), "V")
	testing.expect_value(t, session.session_resolve_icon("", ".claude-wrapped"), "✦")
	testing.expect_value(t, session.session_resolve_icon("", "zsh"), ">")
}

@test
test_session_kitty_graphics_stream :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	// 2x2 RGBA is 16 bytes (9 + 7): a short payload is refused (kitty: ENODATA).
	feed(sess, "\x1b_Ga=T,i=400,f=32,s=2,v=2,m=1;AAAAAAAAAAAA\x1b\\\x1b_Gm=0;AAAAAAAAAA==\x1b\\")
	found_image := false
	for i in 0..<sess.term.extensions.ext_count {
		e := &sess.term.extensions.extensions[i]
		if e.name != "kitty_graphics" || e.user_data == nil do continue
		img := extension.kitty_graphics_get_image(e.user_data, 400)
		found_image = img != nil && img.is_active
	}
	testing.expect(t, found_image, "Image 400 must be streamed and activated")
}

@test
test_session_takes_a_core_paint :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	src := loopback_session(&l)
	defer session.session_destroy(src)
	feed(src, "\x1b[31mred\x1b[0m prompt$ ")
	paint: [dynamic]u8
	defer delete(paint)
	terminal.terminal_paint(&src.term, &paint, 100)
	dst := loopback_session(&l)
	feed(dst, string(paint[:]))
	testing.expect_value(t, row_text(dst, 0), "red prompt$")
	session.session_destroy(dst)
}

// _push_frame: a frame of one view whose top is `top`, with rows for lines
// [from, top + 24) given newest first (history comes that way).
@(private = "file")
_push_frame :: proc(sess: ^session.Terminal_Session, seq: u64, epoch: u32, top, from: i64) {
	rows := make([dynamic]ss.Row, context.temp_allocator)
	for line := top + 23; line >= from; line -= 1 {
		run := new_clone([1]ss.Run{{cells = 4, text = fmt.tprintf("L%02d", line)}}, context.temp_allocator)
		append(&rows, ss.Row{line = line, gen = 1, runs = run[:]})
	}
	view := new_clone([1]ss.Grid_View{{top_line = top, history_count = top, rows = 24, cols = 80, changed = rows[:]}}, context.temp_allocator)
	f := ss.Frame{seq = seq, base_seq = seq - 1, epoch = ss.Epoch(epoch), views = view[:]}
	msg := make([dynamic]u8, context.temp_allocator)
	at := wire.begin_message(&msg)
	wire.encode_frame(&f, &msg)
	wire.end_message(&msg, at)
	session.session_inbox_push(sess, msg[:])
	_, _ = session.session_drain(sess)
}

// A view scrolled into history stays inside it when a new epoch (a resize,
// `clear`) leaves the viewer less history.
@test
test_session_view_stays_inside_shrunken_history :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	session.session_enable_sync(sess)
	_push_frame(sess, 1, 1, 10, 0)
	testing.expect_value(t, sess.term.grid.history_count, 10)
	sess.scroll_offset = sess.term.grid.history_count
	_push_frame(sess, 2, 2, 0, 0) // a new epoch with no history
	testing.expect_value(t, sess.term.grid.history_count, 0)
	testing.expect_value(t, sess.scroll_offset, 0)
}

// The id given to session_create scopes the SHM names a surface-bound image may read.
@(test)
test_session_id_scopes_surface_shm :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := session.session_create({cols = 80, rows = 24}, 42, {user = &l})
	defer session.session_destroy(sess)
	ks := terminal.terminal_kitty_state(&sess.term)
	testing.expect_value(t, sess.term.session_id, u32(42))
	testing.expect_value(t, ks.session_id, u32(42))
	testing.expect(t, vt_media.shm_name_allowed(fmt.tprintf("/term-shm-%d-42-a", posix.getuid()), ks.session_id), "own session")
	testing.expect(t, !vt_media.shm_name_allowed(fmt.tprintf("/term-shm-%d-0-a", posix.getuid()), ks.session_id), "another session")
}

@test
test_session_notify_counts_and_saturates :: proc(t: ^testing.T) {
	sess: session.Terminal_Session
	session.session_notify(&sess, {})
	session.session_notify(&sess, {})
	testing.expect_value(t, sess.notify_unread, u32(2))

	sess.notify_unread = max(u32)
	session.session_notify(&sess, {})
	testing.expect_value(t, sess.notify_unread, max(u32))

	_, ok := session.session_take_notification(&sess)
	testing.expect(t, ok, "take returns true while unread > 0")
	testing.expect_value(t, sess.notify_unread, u32(0))
	_, ok2 := session.session_take_notification(&sess)
	testing.expect(t, !ok2, "take returns false once unread == 0")
}
