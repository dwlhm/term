package feature_session_runtime_tests

import "core:testing"
import "core:strings"
import rt ".."

@(test)
test_bridge_parse_announce_valid_and_invalid :: proc(t: ^testing.T) {
	VALID_KEY :: "x25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
	key, ok := rt.bridge_parse_announce("1;A;" + VALID_KEY)
	testing.expect(t, ok, "expected valid announce")
	testing.expect_value(t, key, VALID_KEY)

	for bad in ([?]string{
		"",
		"2;A;" + VALID_KEY,
		"1;M;1;0;1;AAAA",
		"1;A;x25519:short",
		"1;A;x25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA!",
		"1;A;ed25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
	}) {
		_, bok := rt.bridge_parse_announce(bad)
		testing.expectf(t, !bok, "expected reject for %q", bad)
	}
}

@(test)
test_osc_scanner_splits_fragmented_osc_and_preserves_keys :: proc(t: ^testing.T) {
	Capture :: struct {
		items: [dynamic]string,
	}
	cap := Capture{items = make([dynamic]string)}
	defer {
		for s in cap.items do delete(s)
		delete(cap.items)
	}
	on_osc :: proc(user: rawptr, payload: string) {
		c := (^Capture)(user)
		append(&c.items, strings.clone(payload))
	}

	sc: rt.Osc_Scanner
	keep := make([dynamic]u8)
	defer delete(keep)

	// Fragmented across multiple reads: normal text, OSC 8402 (ST), normal arrow key (CSI),
	// OSC 8402 (BEL), and a lone ESC flushed after timeout.
	chunks := [?]string{
		"hi\x1b]84",
		"02;1;A;x25519:AAAA",
		"\x1b\\ok\x1b[A\x1b]8402;1;M;1;0;1;BBBB\x07!\x1b",
	}
	for ch in chunks {
		rt.osc_scanner_feed(&sc, transmute([]u8)ch, &keep, on_osc, &cap)
	}
	testing.expect(t, sc.esc_pending, "lone trailing ESC should be pending")
	testing.expect(t, rt.osc_scanner_flush_esc(&sc, &keep), "flush should emit pending ESC")
	testing.expect_value(t, string(keep[:]), "hiok\x1b[A!\x1b")
	testing.expect_value(t, len(cap.items), 2)
	testing.expect_value(t, cap.items[0], "1;A;x25519:AAAA")
	testing.expect_value(t, cap.items[1], "1;M;1;0;1;BBBB")
}

@(test)
test_osc_scanner_drops_oversized_without_corrupting_stream :: proc(t: ^testing.T) {
	count := 0
	on_osc :: proc(user: rawptr, _: string) {
		(^int)(user)^ += 1
	}
	sc: rt.Osc_Scanner
	keep := make([dynamic]u8)
	defer delete(keep)

	big := make([]u8, rt.BRIDGE_OSC_MAX + 512)
	defer delete(big)
	for i in 0 ..< len(big) do big[i] = 'A'

	rt.osc_scanner_feed(&sc, transmute([]u8)string("\x1b]8402;1;M;1;0;1;"), &keep, on_osc, &count)
	rt.osc_scanner_feed(&sc, big, &keep, on_osc, &count)
	rt.osc_scanner_feed(&sc, transmute([]u8)string("\x1b\\after\x1b]8402;1;M;2;0;1;AAAA\x1b\\"), &keep, on_osc, &count)

	testing.expect_value(t, string(keep[:]), "after")
	testing.expect_value(t, count, 1)
}
