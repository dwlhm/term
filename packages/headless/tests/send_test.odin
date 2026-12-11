package headless_tests

// H2 (Term core Spec v0, tab headless): one SEND is one To_Pty, its bytes
// whole, and they reach the program side by side; nothing from another send, a person's held input or
// a lease flush lands in between. Two clients send payloads up to 64 KiB in a
// seeded random order while one of them takes and releases the lease and a
// person types; what reaches the program (the engine's To_Pty outputs, and
// what the embedder delivers of a person's input) must be exactly the
// accepted runs in the order they were accepted.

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
	hl.session_init(s, {cols = 40, rows = 6}, SEND_SESSION, {}, {}, context.allocator)
	defer hl.session_destroy(s)
	e := new(hl.Engine)
	defer free(e)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	defer hl.engine_destroy(e)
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
			ticket := hl.engine_request(e, s, from, proto.Send_Request{id = SEND_SESSION, bytes = bytes}, 0, false)
			d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator)}
			drain(e, &to_pty, &d)
			if !testing.expect_value(t, len(d.answers), 1) || !testing.expect_value(t, d.answers[0].ticket, ticket) do return
			f, refused := d.answers[0].result.(hl.Fail)
			testing.expect_value(t, refused, blocked)
			testing.expect_value(t, d.runs, 0 if refused else 1) // one To_Pty per accepted send
			if refused do testing.expect_value(t, f.code, proto.Fail_Code.Busy)
			else do append(&want, Run{from, bytes})
		case 2: // the lessee takes the lease (Busy while it holds it)
			_ = ask(e, s, lessee, proto.Lease_Request{id = SEND_SESSION, owner = LESSEE_NAME}, &to_pty)
		case 3: // a person types; held while the lease holds it
			typed := _payload(hl.NO_CLIENT, step, 1 + rand.int_max(proto.LEASE_HELD_MAX / 8))
			if !hl.engine_human_input(e, s, typed) {
				append(&want, Run{hl.NO_CLIENT, typed})
				append(&to_pty, ..typed) // delivered by the embedder
			}
			drain(e, &to_pty, nil)
		case 4: // the lessee releases, flushing what was held
			flushed := len(s.lease.held)
			held := make([]u8, flushed, context.temp_allocator)
			copy(held, s.lease.held[:])
			if failed(ask(e, s, lessee, hl.Lease_Release_Request{id = SEND_SESSION, on = true}, &to_pty)) == nil && flushed > 0 {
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

@(private = "file")
SEND_SESSION :: 1
