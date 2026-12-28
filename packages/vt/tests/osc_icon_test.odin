package terminal_tests

// OSC 8403 (program icon via KGP image id) parser and terminal state tests.

import "core:encoding/base64"
import "core:fmt"
import "core:testing"
import term ".."
import ext "../extension"

_osc_icon_feed_rgba :: proc(tm: ^term.Terminal, id: u32, w, h: int, rgba: []u8) {
	enc := base64.encode(rgba, allocator = context.temp_allocator)
	seq := fmt.tprintf("\x1b_Ga=t,i=%d,f=32,s=%d,v=%d,q=2;%s\x1b\\", id, w, h, enc)
	term.terminal_feed_string(tm, seq)
}

@(test)
test_osc_icon_parse :: proc(t: ^testing.T) {
	cmd, ok := ext.osc_icon_parse("?")
	testing.expect(t, ok && cmd.is_probe, "probe parses")

	cmd, ok = ext.osc_icon_parse("1;S;7")
	testing.expect(t, ok && !cmd.is_probe && cmd.op == .Set && cmd.image_id == 7, "set parses")

	cmd, ok = ext.osc_icon_parse("1;S;4294967295")
	testing.expect(t, ok && cmd.op == .Set && cmd.image_id == max(u32), "max u32 parses")

	cmd, ok = ext.osc_icon_parse("1;C")
	testing.expect(t, ok && !cmd.is_probe && cmd.op == .Clear, "clear parses")

	for bad in ([]string{
		"",
		"0",
		"2;S;7",
		"1",
		"1;S",
		"1;S;0",
		"1;S;-1",
		"1;S;4294967296",
		"1;S;abc",
		"1;S;7;extra",
		"1;C;extra",
		"1;X;7",
		"?;extra",
	}) {
		_, bad_ok := ext.osc_icon_parse(bad)
		testing.expectf(t, !bad_ok, "expected reject for %q", bad)
	}
}

@(test)
test_osc_icon_probe_reply :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 8, 40)
	defer term.terminal_destroy(&tm)
	term.terminal_register_extension(&tm, ext.kitty_graphics_extension_make())

	term.terminal_feed_string(&tm, "\x1b]8403;?\x1b\\")
	got: [64]u8
	n := term.terminal_drain_response(&tm, got[:])
	testing.expect_value(t, string(got[:n]), "\x1b]8403;?1;icon=1\x1b\\")
}

@(test)
test_osc_icon_pin_replace_clear_and_reset :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 8, 40)
	defer term.terminal_destroy(&tm)
	term.terminal_register_extension(&tm, ext.kitty_graphics_extension_make())
	ks := term.terminal_kitty_state(&tm)

	px: [16]u8 = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255}
	_osc_icon_feed_rgba(&tm, 7, 2, 2, px[:])
	_osc_icon_feed_rgba(&tm, 9, 2, 2, px[:])

	// Missing id is ignored.
	term.terminal_feed_string(&tm, "\x1b]8403;1;S;99\x1b\\")
	testing.expect_value(t, tm.icon_image_id, u32(0))

	// Set valid id 7 pins it.
	term.terminal_feed_string(&tm, "\x1b]8403;1;S;7\x1b\\")
	testing.expect_value(t, tm.icon_image_id, u32(7))
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "id 7 pinned")

	// Re-setting same id does not double-pin.
	term.terminal_feed_string(&tm, "\x1b]8403;1;S;7\x1b\\")
	for p in ks.pins {
		if p.id == 7 do testing.expect_value(t, p.count, 1)
	}

	// Missing id does NOT drop previous valid icon.
	term.terminal_feed_string(&tm, "\x1b]8403;1;S;404\x1b\\")
	testing.expect_value(t, tm.icon_image_id, u32(7))
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "id 7 still pinned")

	// Replacing with id 9 unpins 7 and pins 9.
	term.terminal_feed_string(&tm, "\x1b]8403;1;S;9\x1b\\")
	testing.expect_value(t, tm.icon_image_id, u32(9))
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "id 7 unpinned")
	testing.expect(t, ext.kitty_is_pinned(ks, 9), "id 9 pinned")

	// Clear unpins 9 and zeroes icon_image_id.
	term.terminal_feed_string(&tm, "\x1b]8403;1;C\x1b\\")
	testing.expect_value(t, tm.icon_image_id, u32(0))
	testing.expect(t, !ext.kitty_is_pinned(ks, 9), "id 9 unpinned on clear")

	// RIS clears and unpins.
	term.terminal_feed_string(&tm, "\x1b]8403;1;S;7\x1b\\")
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "id 7 pinned before RIS")
	term.terminal_feed_string(&tm, "\x1bc")
	testing.expect_value(t, tm.icon_image_id, u32(0))
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "id 7 unpinned on RIS")

	// terminal_reset clears and unpins.
	_osc_icon_feed_rgba(&tm, 7, 2, 2, px[:])
	term.terminal_feed_string(&tm, "\x1b]8403;1;S;7\x1b\\")
	testing.expect_value(t, tm.icon_image_id, u32(7))
	term.terminal_reset(&tm)
	testing.expect_value(t, tm.icon_image_id, u32(0))
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "id 7 unpinned on terminal_reset")
}
