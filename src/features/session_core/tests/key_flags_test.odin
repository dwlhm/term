package feature_session_core_tests

import "core:testing"
import core ".."
import ss "../../../../packages/state_sync"
import terminal "../../../../packages/vt"
import ie "../../../../packages/vt/input_encode"

@(test)
test_key_input_kitty_super_keys_flag :: proc(t: ^testing.T) {
	term: terminal.Terminal
	terminal.terminal_init(&term, 24, 80)
	defer terminal.terminal_destroy(&term)
	terminal.terminal_feed_string(&term, "\x1b[>1u") // kitty flag 1 (disambiguate)

	out := make([dynamic]u8, context.temp_allocator)
	with_flag := ie.Key_Event{key = .Left, mods = {.Super}, kind = .Press, kitty_super_keys = true}
	testing.expect_value(t, core.core_encode_input(&term.parser, with_flag, &out), ss.Error.None)
	testing.expect_value(t, string(out[:]), "\x1b[1;9D")

	clear(&out)
	without_flag := ie.Key_Event{key = .Left, mods = {.Super}, kind = .Press, kitty_super_keys = false}
	testing.expect_value(t, core.core_encode_input(&term.parser, without_flag, &out), ss.Error.None)
	testing.expect_value(t, string(out[:]), "\x01")
}
