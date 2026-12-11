package session_wire_tests

// W2 (Term core Spec v0, tab session_wire): any bytes decode to a message or
// a failure, never a panic or a read past the frame, and a decode allocates
// at most ALLOC_PER_FRAME_BYTE bytes per byte of its frame. Every kind's
// Zero sample and FUZZ_SAMPLES random ones (from FUZZ_SEED) go in whole,
// truncated at every length, with FUZZ_FLIPS single bit flips, with each
// OVERSIZE value over every u32 of the frame, and next to FUZZ_RANDOM_FRAMES
// frames of random bytes. (The pattern of packages/ipc/contract/fuzz_test.odin.)

import "core:mem"
import "core:mem/virtual"
import "core:testing"
import ipc "../../ipc"
import codec "../../ipc/codec"

FUZZ_SEED          :: u64(0x5eed_0002)
FUZZ_SAMPLES       :: 32
FUZZ_FLIPS         :: 64
FUZZ_RANDOM_FRAMES :: 64
FUZZ_RANDOM_BYTES  :: 256

// A length or count far past any frame, negative as i32, or one past the largest frame.
OVERSIZE := [?]u32{max(u32), 1 << 31, u32(ipc.STREAM_MAX_PAYLOAD) + 1}

// ALLOC_PER_FRAME_BYTE: the densest thing a decoder allocates is one string
// view per u32 length prefix (BLOCK lines); every other element takes more
// wire bytes per byte of memory.
ALLOC_PER_FRAME_BYTE :: size_of(string) / size_of(u32)

@(test)
test_w2_every_decoder_is_total :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil, "no arena") do return
	defer virtual.arena_destroy(&arena)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, virtual.arena_allocator(&arena))
	defer mem.tracking_allocator_destroy(&track)

	buf := make([]u8, ENCODE_BUF_BYTES)
	defer delete(buf)
	mutant := make([]u8, ENCODE_BUF_BYTES)
	defer delete(mutant)
	v := Visit{t = t, law = .Total, gen = {state = FUZZ_SEED}, buf = buf, mutant = mutant, track = &track}
	v.gen.edge = .Zero
	visit_kinds(&v)
	v.gen.edge = .Random
	for _ in 0 ..< FUZZ_SAMPLES do visit_kinds(&v)
}

law_total :: proc(v: ^Visit, name: string, seed: u64, frame: []u8, dec: Decoder($T)) {
	v.failed = false
	_decode_once(v, name, seed, frame, dec)
	for cut in 0 ..< len(frame) do _decode_once(v, name, seed, frame[:cut], dec)
	mutant := v.mutant[:len(frame)]
	if len(frame) > 0 {
		for _ in 0 ..< FUZZ_FLIPS {
			copy(mutant, frame)
			bit := gen_next(&v.gen) % u64(len(frame) * 8)
			mutant[bit / 8] ~= 1 << (bit % 8)
			_decode_once(v, name, seed, mutant, dec)
		}
	}
	for off in 0 ..< len(frame) - size_of(u32) + 1 {
		for big in OVERSIZE {
			copy(mutant, frame)
			w := codec.wire_writer(mutant[off:])
			codec.ww_u32(&w, big)
			_decode_once(v, name, seed, mutant, dec)
		}
	}
	for _ in 0 ..< FUZZ_RANDOM_FRAMES {
		noise := v.mutant[:gen_next(&v.gen) % (FUZZ_RANDOM_BYTES + 1)]
		for &b in noise do b = u8(gen_next(&v.gen))
		_decode_once(v, name, seed, noise, dec)
	}
}

// _decode_once decodes frame with every allocator tracked and checks what it took.
@(private = "file")
_decode_once :: proc(v: ^Visit, name: string, seed: u64, frame: []u8, dec: Decoder($T)) {
	if v.failed do return
	tracked := mem.tracking_allocator(v.track)
	before := v.track.total_memory_allocated
	{
		context.allocator, context.temp_allocator = tracked, tracked
		r := codec.wire_reader(frame)
		_ = kind_decode(dec, &r, tracked)
	}
	used := v.track.total_memory_allocated - before
	free_all(tracked)
	if used > i64(len(frame) * ALLOC_PER_FRAME_BYTE) {
		v.failed = true
		testing.expectf(v.t, false, "W2 %s (edge %v, seed %#x): a %d-byte frame made the decoder allocate %d bytes: % x", name, v.gen.edge, seed, len(frame), used, frame)
	}
}
