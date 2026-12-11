package terminal_tests

// V5 (Term core Spec v0, tab vt): hostile bytes neither panic the terminal
// nor make it hold more and more memory. A long run of seeded streams —
// raw noise, the fuzz streams, unterminated OSC/DCS/APC strings far past
// their caps, huge CSI parameters — is fed; what the terminal holds in the
// second half may not pass the first half's peak by more than V5_SLACK.

import "core:mem"
import "core:strings"
import "core:testing"
import term ".."
import grid "../grid"

@(private = "file")
V5_ROUNDS :: 400

@(private = "file")
V5_SLACK :: 256 * 1024

@(private = "file")
_hostile :: proc(rng: ^Fuzz_Rng) -> []u8 {
	b := strings.builder_make(context.temp_allocator)
	switch fuzz_next(rng, 5) {
	case 0: for _ in 0 ..< 4096 do strings.write_byte(&b, u8(fuzz_next(rng, 256)))
	case 1: strings.write_bytes(&b, fuzz_stream(u64(fuzz_next(rng, 1 << 30))))
	case 2: // an OSC that never ends, past MAX_OSC_BUFFER
		strings.write_string(&b, "\x1b]2;")
		for _ in 0 ..< 3 * 1024 * 1024 / 64 do strings.write_string(&b, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
	case 3: // DCS and APC strings that never end
		strings.write_string(&b, "\x1bP1$q" if fuzz_next(rng, 2) == 0 else "\x1b_Ga=T,f=100;")
		for _ in 0 ..< 64 * 1024 do strings.write_byte(&b, 'A')
	case 4: // huge and many CSI parameters
		strings.write_string(&b, "\x1b[")
		for _ in 0 ..< 2000 do strings.write_string(&b, "99999999999;")
		strings.write_string(&b, "m\x1b[999999999;999999999H\x1b[999999999L")
	}
	return transmute([]u8)strings.to_string(b)
}

@(test)
test_V5_hostile_bytes_stay_bounded :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	// Warm: a full scrollback (its blocks are made on first use, once).
	term.terminal_feed_string(&tv, strings.repeat("warm line\r\n", 2 * grid.DEFAULT_SCROLLBACK, context.temp_allocator))
	free_all(context.temp_allocator)
	rng := Fuzz_Rng{0x5EED_0005 | 1}
	first, second := 0, 0
	buf: [512]u8
	for i in 0 ..< V5_ROUNDS {
		term.terminal_feed_bytes(&tv, _hostile(&rng))
		for term.terminal_drain_response(&tv, buf[:]) > 0 {}
		free_all(context.temp_allocator)
		held := int(track.current_memory_allocated)
		if i < V5_ROUNDS / 2 do first = max(first, held)
		else do second = max(second, held)
	}
	testing.expectf(t, second <= first + V5_SLACK, "held memory grew from %d to %d bytes", first, second)
}
