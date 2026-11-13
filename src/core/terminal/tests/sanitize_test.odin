package terminal_tests

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import term "../"
import extension "../extension"

Sanitize_Notification_Capture :: struct {
	call_cnt:  int,
	last_notif: extension.Terminal_Notification,
}

_sanitize_test_notify_sink :: proc(user_data: rawptr, notif: extension.Terminal_Notification) -> bool {
	capture := (^Sanitize_Notification_Capture)(user_data)
	if capture == nil do return false
	capture.call_cnt += 1
	capture.last_notif = notif
	return true
}

@test
test_osc_title_sanitizes_controls_and_preserves_utf8 :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 4, 80)
	defer term.terminal_destroy(&terminal)

	term.terminal_feed_string(&terminal, "\x1b]2;héllo ✓\x01\x02\x08\x0b\x1f\x7f\u009b!\x1b\\")
	testing.expect_value(t, term.terminal_title(&terminal), "héllo ✓!")
	testing.expect(t, utf8.valid_string(term.terminal_title(&terminal)))

	prefix := strings.repeat("A", 255)
	defer delete(prefix)
	term.terminal_feed_string(&terminal, "\x1b]2;")
	term.terminal_feed_string(&terminal, prefix)
	term.terminal_feed_string(&terminal, "✓B\x1b\\")
	testing.expect_value(t, terminal.title_len, 255)
	testing.expect_value(t, term.terminal_title(&terminal), prefix)
	testing.expect(t, utf8.valid_string(term.terminal_title(&terminal)), "title limit must not split UTF-8")
}

@test
test_sanitize_copy_drops_esc_and_invalid_utf8 :: proc(t: ^testing.T) {
	input := []u8{'A', 0x1b, 0xff, 'B', 0xc2, 0x9b, 'C'}
	output: [16]u8
	n := extension.sanitize_copy(output[:], string(input))
	testing.expect_value(t, string(output[:n]), "ABC")
}

@test
test_osc_notifications_strip_del_and_c1_but_keep_tab :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 4, 80)
	defer term.terminal_destroy(&terminal)

	capture := Sanitize_Notification_Capture{}
	ctx := extension.Osc_Notify_Context{
		sink      = _sanitize_test_notify_sink,
		user_data = rawptr(&capture),
	}
	term.terminal_register_osc(&terminal, extension.OSC_NOTIFY_9, extension.osc_9_handler, rawptr(&ctx))
	term.terminal_register_osc(&terminal, extension.OSC_NOTIFY_777, extension.osc_777_handler, rawptr(&ctx))

	term.terminal_feed_string(&terminal, "\x1b]9;N\x7f\u009b\t héllo ✓\x07")
	testing.expect_value(t, extension.terminal_notification_body(&capture.last_notif), "N\t héllo ✓")

	term.terminal_feed_string(&terminal, "\x1b]777;notify;Ti\x7f\u0080tle;Bo\u009bdy\t!\x07")
	testing.expect_value(t, extension.terminal_notification_title(&capture.last_notif), "Title")
	testing.expect_value(t, extension.terminal_notification_body(&capture.last_notif), "Body\t!")
	testing.expect_value(t, capture.call_cnt, 2)
}

@test
test_osc8_rejects_unsafe_uris_but_prints_text :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 4, 80)
	defer term.terminal_destroy(&terminal)

	term.terminal_feed_string(&terminal, "\x1b]8;;https://x.example\x1b\\A")
	link_id, uri := term.terminal_cell_hyperlink(&terminal, 0, 0)
	testing.expect(t, link_id != 0)
	testing.expect_value(t, uri, "https://x.example")
	testing.expect_value(t, term.terminal_get_cell(&terminal, 0, 0).char, 'A')

	term.terminal_feed_string(&terminal, "\x1b]8;;javascript:alert(1)\x1b\\B")
	_, uri = term.terminal_cell_hyperlink(&terminal, 0, 1)
	testing.expect_value(t, uri, "")
	testing.expect_value(t, term.terminal_get_cell(&terminal, 0, 1).char, 'B')

	term.terminal_feed_string(&terminal, "\x1b]8;;data:text/plain,raw\x1b\\C")
	_, uri = term.terminal_cell_hyperlink(&terminal, 0, 2)
	testing.expect_value(t, uri, "")
	testing.expect_value(t, term.terminal_get_cell(&terminal, 0, 2).char, 'C')

	term.terminal_feed_string(&terminal, "\x1b]8;;https://bad.example/\x01\x1b\\D")
	_, uri = term.terminal_cell_hyperlink(&terminal, 0, 3)
	testing.expect_value(t, uri, "")
	testing.expect_value(t, term.terminal_get_cell(&terminal, 0, 3).char, 'D')

	// Raw ESC aborts the OSC in the parser; the following SGR and text still run.
	term.terminal_feed_string(&terminal, "\x1b]8;;https://bad.example/\x1b[0mE")
	_, uri = term.terminal_cell_hyperlink(&terminal, 0, 4)
	testing.expect_value(t, uri, "")
	testing.expect_value(t, term.terminal_get_cell(&terminal, 0, 4).char, 'E')

	used := 0
	for entry in terminal.hyperlinks.entries do if entry.used do used += 1
	testing.expect_value(t, used, 1)

	term.terminal_feed_string(&terminal, "\x1b]8;;HTTPS://x.example\x1b\\F")
	_, uri = term.terminal_cell_hyperlink(&terminal, 0, 5)
	testing.expect_value(t, uri, "HTTPS://x.example")
}
