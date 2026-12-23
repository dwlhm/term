package terminal_tests

// V1 (Term core Spec v0, tab vt): the same stream cut at any byte gives the
// same state (the painted screen and history), the same replies and the
// same effects as fed whole. Seeded streams (fuzz_stream plus queries and
// notifications) are cut at random points, one to many cuts.

import "core:testing"
import term ".."

@(private = "file")
V1_SEEDS :: 40

@(private = "file")
V1_HISTORY :: 1000

// V1_EXTRA: queries and an OSC 9 notification, so replies and effects are
// compared as well as the screen.
@(private = "file")
V1_EXTRA :: "\x1b[c\x1b]9;done\x07\x1b[6n\x1b]2;title\x07\x1b[5n"

@(private = "file")
Fed :: struct {
	paint:   [dynamic]u8,
	replies: [dynamic]u8,
	events:  int,
}

@(private = "file")
_feed :: proc(stream: []u8, cuts: []int) -> (f: Fed) {
	tv: term.Terminal
	term.terminal_init(&tv, 12, 50)
	defer term.terminal_destroy(&tv)
	f.paint = make([dynamic]u8, context.temp_allocator)
	f.replies = make([dynamic]u8, context.temp_allocator)
	from := 0
	for at in cuts {
		term.terminal_feed_bytes(&tv, stream[from:at])
		from = at
	}
	term.terminal_feed_bytes(&tv, stream[from:])
	buf: [512]u8
	for {
		n := term.terminal_drain_response(&tv, buf[:])
		if n <= 0 do break
		append(&f.replies, ..buf[:n])
	}
	f.events = len(tv.outbox) + tv.outbox_dropped
	term.terminal_paint(&tv, &f.paint, V1_HISTORY)
	return
}

@(test)
test_V1_a_cut_anywhere_changes_nothing :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for seed in 1 ..= u64(V1_SEEDS) {
		base := fuzz_stream(seed)
		stream := make([dynamic]u8, context.temp_allocator)
		append(&stream, ..base)
		append(&stream, V1_EXTRA)
		whole := _feed(stream[:], nil)
		rng := Fuzz_Rng{seed * 7 | 1}
		n := 1 + fuzz_next(&rng, 64)
		cuts := make([dynamic]int, context.temp_allocator)
		at := 0
		for _ in 0 ..< n {
			at += 1 + fuzz_next(&rng, max(1, len(stream) / n))
			if at >= len(stream) do break
			append(&cuts, at)
		}
		cut := _feed(stream[:], cuts[:])
		if !testing.expectf(t, string(cut.paint[:]) == string(whole.paint[:]), "seed %d, %d cuts: the screen differs", seed, len(cuts)) do return
		if !testing.expectf(t, string(cut.replies[:]) == string(whole.replies[:]), "seed %d, %d cuts: the replies differ", seed, len(cuts)) do return
		if !testing.expectf(t, cut.events == whole.events, "seed %d, %d cuts: %d effects, not %d", seed, len(cuts), cut.events, whole.events) do return
	}
}
