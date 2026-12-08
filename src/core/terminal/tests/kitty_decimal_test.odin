package terminal_tests

import "core:testing"
import term "../"
import extension "../extension"

// Kitty graphics keys are 32-bit numbers (only z is signed). An id that
// overflows does not wrap round to another image: i=4294967338 is not i=42.
@test
test_kitty_numbers_parse_decimal_only :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 24, 80)
	defer term.terminal_destroy(&terminal)
	term.terminal_register_extension(&terminal, extension.kitty_graphics_extension_make())
	for i in 0 ..< terminal.extensions.ext_count {
		e := &terminal.extensions.extensions[i]
		if e.name == "kitty_graphics" && e.user_data != nil {
			(^extension.Kitty_Extension)(e.user_data).responder = proc(term_ptr: rawptr, resp: []u8) -> bool {
				return term.terminal_emit_response(term_ptr, resp)
			}
		}
	}
	for id in ([]string{"4294967338", "18446744073709551658", "0x2a", "+42", "4_2", "-42"}) {
		term.terminal_feed_string(&terminal, "\x1b_Ga=q,s=1,v=1,f=24,t=d,i=")
		term.terminal_feed_string(&terminal, id)
		term.terminal_feed_string(&terminal, ";AAAA\x1b\\")
		buf: [128]u8
		n := term.terminal_drain_response(&terminal, buf[:])
		testing.expectf(t, string(buf[:n]) != "\x1b_Gi=42;OK\x1b\\", "i=%s does not name image 42", id)
	}
	term.terminal_feed_string(&terminal, "\x1b_Ga=q,s=1,v=1,f=24,t=d,i=42;AAAA\x1b\\")
	buf: [128]u8
	n := term.terminal_drain_response(&terminal, buf[:])
	testing.expect_value(t, string(buf[:n]), "\x1b_Gi=42;OK\x1b\\")
}
