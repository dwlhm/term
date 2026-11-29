package terminal_tests

// OSC 8400;10 (bind a Kitty image to a surface) and OSC 8400;13 (frame fence).

import "core:fmt"
import "core:testing"
import term "../"
import ext "../extension"

_surface_image_test_init :: proc(tm: ^term.Terminal) -> ^ext.Kitty_Extension {
	term.terminal_init(tm, 10, 40)
	term.terminal_register_extension(tm, ext.kitty_graphics_extension_make())
	term.terminal_feed_string(tm, "\x1b]8400;3;5;20;6;0;0;0;10;1;0\x1b\\") // popup 5, not focused
	return term.terminal_kitty_state(tm)
}

_surface_image_of :: proc(tm: ^term.Terminal, id: u16) -> u32 {
	s := term.terminal_surface_find(tm, id)
	return s.image_id if s != nil else 0
}

@(test)
test_osc_surface_parse_bind_and_fence :: proc(t: ^testing.T) {
	m, ok := ext.osc_surface_parse("10;5;4294967295;1")
	testing.expect(t, ok && m.op == .Bind_Image, "bind parses")
	testing.expect_value(t, m.id, u16(5))
	testing.expect_value(t, m.image_id, max(u32))
	testing.expect_value(t, m.fit, ext.Surface_Fit.Cover)

	m, ok = ext.osc_surface_parse("10;5;7")
	testing.expect(t, ok && m.fit == .Contain, "fit defaults to contain")
	m, ok = ext.osc_surface_parse("10;5;0")
	testing.expect(t, ok && m.image_id == 0, "image 0 unbinds")

	m, ok = ext.osc_surface_parse("13;5;42")
	testing.expect(t, ok && m.op == .Frame_Fence && m.id == 5 && m.seq == 42, "fence parses")

	bad := [?]string{"10;0;7", "10;5", "10;5;-1", "10;5;4294967296", "10;5;7;4", "10;5;7;-1", "13;5", "13;0;1", "13;5;x"}
	for payload in bad {
		_, bad_ok := ext.osc_surface_parse(payload)
		testing.expect(t, !bad_ok, fmt.tprintf("%q must be rejected", payload))
	}
}

@(test)
test_osc_surface_probe_announces_layer_support :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 10, 40)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;?\x1b\\")
	buf: [64]u8
	n := term.terminal_drain_response(&tm, buf[:])
	testing.expect_value(t, string(buf[:n]), "\x1b]8400;?1;layer=1\x1b\\")
}

@(test)
test_surface_bind_pins_image_until_unbound :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)

	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7;2\x1b\\")
	testing.expect_value(t, _surface_image_of(&tm, 5), u32(7))
	testing.expect_value(t, term.terminal_surface_find(&tm, 5).fit, ext.Surface_Fit.Stretch)
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "a bound id is pinned before its first frame")

	term.terminal_feed_string(&tm, "\x1b]8400;10;5;8\x1b\\")
	testing.expect(t, !ext.kitty_is_pinned(ks, 7) && ext.kitty_is_pinned(ks, 8), "rebinding moves the pin")

	term.terminal_feed_string(&tm, "\x1b]8400;10;5;0\x1b\\")
	testing.expect_value(t, _surface_image_of(&tm, 5), u32(0))
	testing.expect(t, !ext.kitty_is_pinned(ks, 8), "unbinding releases the pin")

	term.terminal_feed_string(&tm, "\x1b]8400;10;99;7\x1b\\")
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "binding to an unknown surface does nothing")
}

@(test)
test_surface_bind_needs_kitty_graphics :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 10, 40)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;3;5;20;6;0;0;0;10;1;0\x1b\\")
	testing.expect(t, !term.terminal_surface_bind_image(&tm, 5, 7, .Contain), "no image store, no binding")
	testing.expect_value(t, _surface_image_of(&tm, 5), u32(0))
}

// EC-18: one image shown by two surfaces stays pinned until both let go.
@(test)
test_shared_image_multi_surface :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;2;6;0;0;50;0\x1b\\")
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7;0\x1b\\\x1b]8400;10;6;7;1\x1b\\")
	testing.expect_value(t, _surface_image_of(&tm, 6), u32(7))

	term.terminal_feed_string(&tm, "\x1b]8400;6;5\x1b\\")
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "still bound to surface 6")
	term.terminal_feed_string(&tm, "\x1b]8400;6;6\x1b\\")
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "closing the last surface releases the pin")
}

// EC-5: leaving the alternate screen, RIS and OSC 8400;0 drop every binding.
@(test)
test_alt_screen_exit_releases_layer :: proc(t: ^testing.T) {
	resets := [?]string{"\x1b[?1049l", "\x1bc", "\x1b]8400;0\x1b\\"}
	for reset in resets {
		tm: term.Terminal
		ks := _surface_image_test_init(&tm)
		term.terminal_feed_string(&tm, "\x1b[?1049h\x1b]8400;3;5;20;6;0;0;0;10;1;0\x1b\\\x1b]8400;10;5;7\x1b\\")
		testing.expect(t, ext.kitty_is_pinned(ks, 7), "bound")
		term.terminal_feed_string(&tm, reset)
		testing.expect(t, term.terminal_surface_find(&tm, 5) == nil, fmt.tprintf("%q closes the surface", reset))
		testing.expect(t, !ext.kitty_is_pinned(ks, 7), fmt.tprintf("%q releases the pin", reset))
		term.terminal_destroy(&tm)
	}
}

@(test)
test_surface_pins_are_bounded :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	for id in 1 ..= ext.MAX_KITTY_PINS {
		testing.expect(t, ext.kitty_pin(ks, u32(1000 + id)), "pin fits")
	}
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\")
	testing.expect_value(t, _surface_image_of(&tm, 5), u32(0))
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "a bind beyond the pin limit is refused")
}

@(test)
test_surface_frame_fence_answers_in_order :: proc(t: ^testing.T) {
	tm: term.Terminal
	_surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	buf: [64]u8
	_ = term.terminal_drain_response(&tm, buf[:])

	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\\x1b_Ga=t,q=2,i=7,f=32,s=1,v=1;AAAAAA==\x1b\\\x1b]8400;13;5;42\x1b\\")
	n := term.terminal_drain_response(&tm, buf[:])
	testing.expect_value(t, string(buf[:n]), "\x1b]8400;13;5;42\x1b\\")
	testing.expect(t, ext.kitty_graphics_get_image(rawptr(term.terminal_kitty_state(&tm)), 7) != nil, "frame committed before the fence reply")

	term.terminal_feed_string(&tm, "\x1b]8400;13;99;1\x1b\\")
	testing.expect_value(t, term.terminal_drain_response(&tm, buf[:]), 0)
}
