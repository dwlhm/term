package headless_tests

// H2 (Term core Spec v0, tab headless): the bytes of one SEND reach the
// program side by side; nothing from another send, a person's held input or
// a lease flush lands in between. Two clients send payloads up to 64 KiB in a
// seeded random order while one of them takes and releases the lease and a
// person types; what reaches to_pty must be exactly the accepted runs in the
// order they were accepted.

import "core:math/rand"
import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
SEND_SEED :: 0x5EED_0002

@(private = "file")
SEND_STEPS :: 400

@(private = "file")
SEND_PAYLOAD_MAX :: 64 * 1024

@(private = "file")
SEND_CLIENTS :: [2]hl.Client_Id{1, 2}

@(private = "file")
LESSEE_NAME :: "h2"

@(private = "file")
Run :: struct {
	from:  hl.Client_Id, // hl.NO_CLIENT = a person's held input, flushed
	bytes: []u8,
}

// _payload: n bytes that name their sender and their place, so a run that
// is cut or moved cannot match another.
@(private = "file")
_payload :: proc(from: hl.Client_Id, seq, n: int) -> []u8 {
	b := make([]u8, n, context.temp_allocator)
	for i in 0 ..< n do b[i] = u8((int(from) * 131 + seq * 31 + i) & 0xFF)
	return b
}

@(test)
test_H2_send_runs_never_interleave :: proc(t: ^testing.T) {
	s := new(hl.Session)
	defer free(s)
	hl.session_init(s, {cols = 40, rows = 6}, 1, {}, {}, context.allocator)
	defer hl.session_destroy(s)
	defer free_all(context.temp_allocator)

	to_pty := make([dynamic]u8, context.temp_allocator) // what the program gets, in order
	want := make([dynamic]Run, context.temp_allocator)
	clients := SEND_CLIENTS
	lessee := clients[0]
	rand.reset(SEND_SEED)
	for step in 0 ..< SEND_STEPS {
		switch rand.int_max(5) {
		case 0, 1: // a send from either client, 1 byte to 64 KiB
			from := clients[rand.int_max(len(clients))]
			bytes := _payload(from, step, 1 + rand.int_max(SEND_PAYLOAD_MAX))
			blocked := hl.lease_blocks(s, from)
			err := hl.send(s, from, bytes, &to_pty)
			testing.expect_value(t, err, hl.Send_Error.Busy if blocked else .None)
			if err == .None do append(&want, Run{from, bytes})
		case 2: // the lessee takes the lease (Busy while it holds it)
			_ = hl.lease_acquire(s, lessee, LESSEE_NAME)
		case 3: // a person types; held while the lease holds it
			typed := _payload(hl.NO_CLIENT, step, 1 + rand.int_max(proto.LEASE_HELD_MAX / 8))
			if held, _ := hl.lease_human_input(s, typed); !held do append(&want, Run{hl.NO_CLIENT, typed})
			if !hl.lease_held(s) do append(&to_pty, ..typed) // delivered by the embedder
		case 4: // the lessee releases, flushing what was held
			flushed := len(s.lease.held)
			held := make([]u8, flushed, context.temp_allocator)
			copy(held, s.lease.held[:])
			if hl.lease_release(s, lessee, true, &to_pty) == .None && flushed > 0 {
				append(&want, Run{hl.NO_CLIENT, held})
			}
		}
	}

	off := 0
	for r, i in want {
		end := off + len(r.bytes)
		if !testing.expectf(t, end <= len(to_pty), "run %d (from %d) is missing", i, r.from) do return
		if !testing.expectf(t, string(to_pty[off:end]) == string(r.bytes), "run %d (from %d, %d bytes) is not side by side at %d", i, r.from, len(r.bytes), off) do return
		off = end
	}
	testing.expect_value(t, off, len(to_pty))
}
