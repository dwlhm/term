package headless_tests

// H6 (Term core Spec v0, tab headless): the whole engine runs without a
// process, a socket or a real clock. A seeded simulation drives several
// sessions with hostile PTY bytes, every request kind from several clients
// (some of which go away), foreground changes, exits and removals, under a
// clock it advances itself. It checks that
//
//   - every request is answered at most once, to the client that asked, and
//     every request of a client that stayed is answered by the end;
//   - a wait never outlives its deadline when the engine is ticked at the
//     time engine_next_due names;
//   - the same seed gives the same outputs, byte for byte (nothing but the
//     inputs decides them).
//
// H5: a session's memory stays bounded. The same simulation runs long with
// a tracking allocator under the engine (plus the arena its outputs live
// in, which takes memory from the OS directly); what it holds in the second
// half of the run may not exceed what it held in the first half by more
// than SIM_GROWTH_MAX (a leak, or a table that only grows, fails this).

import "core:fmt"
import "core:hash"
import "core:math/rand"
import "core:mem"
import "core:testing"
import proto "../../session_wire"
import ss "../../state_sync"
import hl ".."

@(private = "file")
SIM_SEED :: 0x5EED_0006

@(private = "file")
SIM_STEPS :: 3000

@(private = "file")
SIM_LONG_STEPS :: 12000

@(private = "file")
SIM_SESSIONS :: 3

@(private = "file")
SIM_STEP_NS :: i64(7_000_000)

// SIM_GROWTH_MAX: what the held memory may grow from the first half of the
// long run to the second (allocator slack, not a trend).
@(private = "file")
SIM_GROWTH_MAX :: 64 * 1024

@(private = "file")
SIM_WAIT_MS_MAX :: 300

@(private = "file")
Sim :: struct {
	t:        ^testing.T,
	e:        ^hl.Engine,
	now:      i64,
	next_id:  u32, // the next session id (never reused)
	ids:      [SIM_SESSIONS]u32, // live session ids
	clients:  [2]hl.Client_Id, // live clients
	next_cl:  hl.Client_Id, // the next client id (never reused)
	asked:    map[hl.Ticket]hl.Client_Id,
	answered: map[hl.Ticket]int,
	gone:     map[hl.Client_Id]bool,
	due:      map[hl.Ticket]i64, // a wait's deadline (by its request)
	trace:    u64, // FNV-1a of every output, in order
	batch:    [16]hl.Output,
}

@(test)
test_H6_the_engine_runs_on_inputs_alone :: proc(t: ^testing.T) {
	a := _run(t, SIM_SEED, SIM_STEPS, nil)
	b := _run(t, SIM_SEED, SIM_STEPS, nil)
	testing.expectf(t, a == b, "the same seed gave different outputs (%x, %x)", a, b)
}

@(test)
test_H5_session_memory_stays_bounded :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	_ = _run(t, SIM_SEED + 1, SIM_LONG_STEPS, &track)
}

// _run drives one simulation and returns its output trace hash. With track,
// the engine allocates through it and its held memory is checked (H5).
@(private = "file")
_run :: proc(t: ^testing.T, seed: u64, steps: int, track: ^mem.Tracking_Allocator) -> u64 {
	rand.reset(seed)
	defer free_all(context.temp_allocator)
	alloc := mem.tracking_allocator(track) if track != nil else context.allocator
	e := new(hl.Engine)
	defer free(e)
	if !testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}, alloc) == .None) do return 0
	sim := Sim{t = t, e = e, next_id = 1, next_cl = 1, trace = hash.fnv64a(nil)} // the FNV-1a offset basis
	defer {
		delete(sim.asked)
		delete(sim.answered)
		delete(sim.gone)
		delete(sim.due)
	}
	for &id in sim.ids do id = _add(&sim)
	for &c in sim.clients do c = _client(&sim)

	first_half_max, second_half_max := 0, 0
	for step in 0 ..< steps {
		_step(&sim)
		_drain(&sim)
		free_all(context.temp_allocator)
		if track != nil {
			// what the engine holds: through its allocator, and its outputs' arena
			held := int(track.current_memory_allocated) + int(e.arena.total_used)
			if step < steps / 2 do first_half_max = max(first_half_max, held)
			else do second_half_max = max(second_half_max, held)
		}
	}
	// The end: every program exits, then time runs past every deadline.
	for id in sim.ids {
		sim.now += SIM_STEP_NS
		_, _, _ = hl.engine_pty_exit(e, id, {code = 0}, sim.now)
		_drain(&sim)
	}
	sim.now += i64(SIM_WAIT_MS_MAX) * 1_000_000 * 2
	_ = hl.engine_tick(e, sim.now)
	_drain(&sim)
	for tk, from in sim.asked {
		if sim.gone[from] do continue
		testing.expectf(t, sim.answered[tk] == 1, "ticket %d of client %d answered %d times", tk, from, sim.answered[tk])
	}
	if track != nil {
		testing.expectf(t, second_half_max <= first_half_max + SIM_GROWTH_MAX,
			"H5: held memory grew from %d to %d bytes over the run", first_half_max, second_half_max)
	}
	hl.engine_destroy(e)
	if track != nil do testing.expectf(t, track.current_memory_allocated == 0, "the engine left %d bytes", track.current_memory_allocated)
	return sim.trace
}

@(private = "file")
_add :: proc(sim: ^Sim) -> u32 {
	id := sim.next_id
	sim.next_id += 1
	testing.expect(sim.t, hl.engine_add(sim.e, id, {cols = 40, rows = 8}, {}, {}, sim.now) != nil)
	return id
}

@(private = "file")
_client :: proc(sim: ^Sim) -> hl.Client_Id {
	c := sim.next_cl
	sim.next_cl += 1
	return c
}

@(private = "file")
_step :: proc(sim: ^Sim) {
	e := sim.e
	// Time moves; a tick comes at the time the engine asked for, or later.
	if due := hl.engine_next_due(e); due >= 0 && due <= sim.now + SIM_STEP_NS {
		sim.now = max(sim.now, due)
		_ = hl.engine_tick(e, sim.now)
		_check_deadlines(sim)
	}
	sim.now += i64(rand.int_max(int(SIM_STEP_NS)))
	slot := rand.int_max(SIM_SESSIONS)
	id := sim.ids[slot]
	hl.engine_frames(e)
	switch rand.int_max(100) {
	case 0 ..< 45:
		_ = hl.engine_pty_data(e, id, _hostile_bytes(), sim.now)
	case 45 ..< 80:
		from := sim.clients[rand.int_max(len(sim.clients))]
		target := id if rand.int_max(10) > 0 else sim.next_id + 100 // sometimes a session nobody keeps
		req := _request(target)
		tk := hl.engine_request(e, from, req, sim.now)
		testing.expect(sim.t, tk not_in sim.asked, "a ticket is handed out once")
		sim.asked[tk] = from
		if ms := _timeout_ms(req); ms > 0 do sim.due[tk] = sim.now + i64(ms) * 1_000_000
	case 80 ..< 85:
		name := "zsh" if rand.int_max(2) == 0 else "agent"
		_, _ = hl.engine_proc_info(e, id, i32(100 + rand.int_max(3)), name, "/tmp", sim.now)
	case 85 ..< 88:
		typed := transmute([]u8)string("x\x03")
		_ = hl.engine_human_input(e, id, typed[:1 + rand.int_max(2)])
	case 88 ..< 90:
		_viewer(sim, id)
	case 90 ..< 93: // a client goes; a new one comes (ids are never reused)
		i := rand.int_max(len(sim.clients))
		sim.gone[sim.clients[i]] = true
		_ = hl.engine_client_gone(e, sim.clients[i])
		sim.clients[i] = _client(sim)
	case 93 ..< 96: // the program exits
		_, _, _ = hl.engine_pty_exit(e, id, {code = i32(rand.int_max(3))}, sim.now)
	case: // the session is removed and a new one takes its place
		_ = hl.engine_removed(e, id, sim.now)
		_drain(sim)
		hl.engine_free(e, id)
		sim.ids[slot] = _add(sim)
	}
}

// _viewer: a viewer comes (state sync or a raw stream), acts (types,
// resizes, tells its theme, asks for history, takes over) or goes.
@(private = "file")
_viewer :: proc(sim: ^Sim, id: u32) {
	e := sim.e
	s := hl.engine_session(e, id)
	if s == nil do return
	slot := rand.int_max(hl.ATTACH_MAX)
	a := s.attaches[slot]
	if a.id == hl.NO_ATTACH {
		caps := ss.Caps{.State_Sync, .Semantic_Input, .History} if rand.int_max(4) > 0 else ss.Caps{.Raw_Stream}
		size := proto.Size_Msg{cols = u16(20 + rand.int_max(60)), rows = u16(4 + rand.int_max(20))}
		_ = hl.engine_attach(e, id, {from = sim.clients[0], observe = rand.int_max(4) == 0, caps = caps, size = size}, sim.now)
		return
	}
	input: hl.Attach_Input
	switch rand.int_max(7) {
	case 0: hl.engine_detach(e, a.id); return
	case 1: input = hl.Viewer_Size{cols = u16(20 + rand.int_max(60)), rows = u16(4 + rand.int_max(20))}
	case 2: input = hl.Viewer_Theme{}
	case 3: input = hl.History_Want{from = -200, to = 0}
	case 4: input = hl.Viewer_Takeover{}
	case 5: input = hl.Frame_Ack{seq = ss.Seq(rand.int_max(8))}
	case:   input = hl.Viewer_Input{input = ss.Raw_Input{bytes = transmute([]u8)string("ab")}}
	}
	hl.engine_attach_input(e, a.id, input, sim.now)
}

// _check_deadlines: no wait is still open past its deadline after a tick.
@(private = "file")
_check_deadlines :: proc(sim: ^Sim) {
	_drain(sim)
	for tk, due in sim.due {
		if sim.answered[tk] > 0 || sim.gone[sim.asked[tk]] do continue
		testing.expectf(sim.t, sim.now < due, "ticket %d is still open at %d, past its deadline %d", tk, sim.now, due)
	}
}

@(private = "file")
_drain :: proc(sim: ^Sim) {
	for {
		n := hl.engine_take(sim.e, sim.batch[:])
		if n == 0 do return
		for o in sim.batch[:n] do _record(sim, o)
	}
}

// _record checks one output and folds it into the trace.
@(private = "file")
_record :: proc(sim: ^Sim, o: hl.Output) {
	_fold :: proc(sim: ^Sim, s: string) { sim.trace = hash.fnv64a(transmute([]u8)s, sim.trace) }
	switch x in o {
	case hl.To_Pty:
		_fold(sim, fmt.tprintf("P%d:", x.session))
		sim.trace = hash.fnv64a(x.bytes, sim.trace)
	case hl.Answer:
		from, known := sim.asked[x.ticket]
		testing.expectf(sim.t, known && from == x.from, "answer %d goes to the client that asked", x.ticket)
		sim.answered[x.ticket] += 1
		testing.expectf(sim.t, sim.answered[x.ticket] == 1, "ticket %d answered twice", x.ticket)
		_fold(sim, fmt.tprintf("A%d:%d:%v", x.ticket, x.session, _result_tag(x.result)))
	case hl.Notice:
		_fold(sim, fmt.tprintf("N%d:%v", x.to, x.event.kind))
	case hl.Finish:
		_fold(sim, fmt.tprintf("F%d:%d", x.session, x.seq))
	case hl.Session_Changed:
		_fold(sim, fmt.tprintf("C%d", x.session))
	case hl.Block:
		_fold(sim, fmt.tprintf("B%d:%d:%v:%d", x.event.session_id, x.event.block_id, x.event.kind, len(x.event.lines)))
		for l in x.event.lines do _fold(sim, l)
	case hl.Frame:
		_fold(sim, fmt.tprintf("V%d:%d:", x.attach, x.session))
		sim.trace = hash.fnv64a(x.bytes, sim.trace)
	case hl.Raw:
		_fold(sim, fmt.tprintf("R%d:", x.attach))
		sim.trace = hash.fnv64a(x.bytes, sim.trace)
	case hl.Resize_Req:
		_fold(sim, fmt.tprintf("Z%d:%dx%d", x.session, x.size.cols, x.size.rows))
	case hl.Signal_Req:
		_fold(sim, fmt.tprintf("S%d:%d", x.session, x.signal))
	}
}

@(private = "file")
_result_tag :: proc(r: hl.Result) -> string {
	switch x in r {
	case hl.Fail:               return fmt.tprintf("fail %v %s", x.code, x.reason)
	case hl.Done:               return "done"
	case hl.Read_Text:          return fmt.tprintf("text %d", len(x.text))
	case proto.Snapshot:        return fmt.tprintf("snap %d", x.gen)
	case hl.Elements_Result:    return fmt.tprintf("elements %d", len(x.elements))
	case hl.Act_Result:         return fmt.tprintf("act %d", x.input_gen)
	case proto.Settle_Result:   return fmt.tprintf("settled %d", x.gen)
	case proto.Watch_Result:    return fmt.tprintf("watch %v", x.event)
	}
	return ""
}

@(private = "file")
_timeout_ms :: proc(req: hl.Request) -> u32 {
	#partial switch m in req {
	case proto.Settle_Request: return m.timeout_ms
	case proto.Watch_Request:  return m.timeout_ms
	}
	return 0
}

@(private = "file")
_request :: proc(id: u32) -> hl.Request {
	wait_ms := u32(rand.int_max(SIM_WAIT_MS_MAX))
	switch rand.int_max(13) {
	case 0: return proto.Read_Request{id = id, last = rand.int_max(2) == 0, history = u32(rand.int_max(50))}
	case 1: return proto.Snapshot_Request{id = id, since = -1, history = u32(rand.int_max(50))}
	case 2: return hl.Elements_Request{id}
	case 3: return proto.Send_Request{id = id, bytes = transmute([]u8)string("ls\r")}
	case 4: return proto.Act_Request{id = id, kind = .Text, text = "hi\n"}
	case 5: return proto.Settle_Request{id = id, quiet_ms = u32(rand.int_max(50)), timeout_ms = wait_ms}
	case 6: return proto.Watch_Request{id = id, events = transmute(proto.Watch_Event_Flags)u8(1 + rand.int_max(31)), timeout_ms = wait_ms}
	case 7: return proto.Lease_Request{id = id, owner = "sim"}
	case 8: return hl.Lease_Release_Request{id = id, on = rand.int_max(2) == 0}
	case 9: return hl.Lease_Mode_Request{id = id, on = rand.int_max(2) == 0}
	case 10: return proto.Signal_Request{id = id, signal = i32(1 + rand.int_max(int(hl.SIGNAL_MAX) + 1))}
	case 11: return proto.Size_Request{id = id, size = {cols = u16(rand.int_max(90)), rows = u16(rand.int_max(30))}}
	}
	act := proto.Act_Request{id = id, kind = .Batch, n_items = 1}
	act.items[0] = {kind = .Click, target = {kind = .Text, text = fmt.tprintf("Btn%d", rand.int_max(1000))}}
	return act
}

// _hostile_bytes: what a program may print: text, control sequences, shell
// marks, program status, queries, endless distinct labels (each a new
// element), and raw noise.
@(private = "file")
_hostile_bytes :: proc() -> []u8 {
	PIECES :: [?]string{
		"plain text ", "\r\n", "\x1b[2J\x1b[H", "\x1b[?1049h", "\x1b[?1049l", "\x1b[31mred\x1b[0m",
		"\x1b]133;A\x07$ ", "\x1b]133;B\x07", "\x1b]133;C\x07", "\x1b]133;D;1\x07",
		"\x1b]7501;state=working\x07", "\x1b]7501;state=blocked\x07", "\x1b]7501;state=idle\x07",
		"\x1b[c", "\x1b[6n", "\x1b]0;title\x07", "\x1b]8;;http://x\x07link\x1b]8;;\x07", "\x1b[?1000h",
	}
	pieces := PIECES
	b := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 1 + rand.int_max(6) {
		switch rand.int_max(10) {
		case 0:
			for _ in 0 ..< rand.int_max(64) do append(&b, u8(rand.int_max(256)))
		case 1:
			s := fmt.tprintf("[ Btn%d ]  [ Item%d ]\r\n", rand.int_max(1_000_000), rand.int_max(1_000_000))
			append(&b, s)
		case:
			append(&b, pieces[rand.int_max(len(pieces))])
		}
	}
	return b[:]
}

// H5 for the element refs: a long-lived program that keeps showing new
// labels, read with ELEMENTS after each, may not make the session's ref
// table (and its memory) grow without end; a button that stays on screen
// keeps its @eN all along, and a label long gone is forgotten.
@(test)
test_H5_element_refs_stay_bounded :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	e := new(hl.Engine)
	defer free(e)
	if !testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}, mem.tracking_allocator(&track)) == .None) do return
	defer hl.engine_destroy(e)
	ID :: 1
	testing.expect(t, hl.engine_add(e, ID, {cols = 40, rows = 8}, {}, {}, 0) != nil)
	first_half_max, second_half_max := 0, 0
	save_ref: u32
	for i in 0 ..< REF_SCREENS {
		screen := fmt.tprintf("\x1b[2J\x1b[H[ Save ]  [ Btn%d ]  [ Ok%d ]\r\n", i, i)
		_ = hl.engine_pty_data(e, ID, transmute([]u8)screen, i64(i))
		r, answered := ask(e, 1, hl.Elements_Request{ID}, nil, i64(i)).?
		if !testing.expect(t, answered) do return
		for el in r.(hl.Elements_Result).elements do if el.text == "Save" || el.name == "Save" {
			if save_ref == 0 do save_ref = el.ref
			testing.expectf(t, el.ref == save_ref, "[ Save ] kept @e%d, not @e%d", save_ref, el.ref)
		}
		free_all(context.temp_allocator)
		held := int(track.current_memory_allocated)
		if i < REF_SCREENS / 2 do first_half_max = max(first_half_max, held)
		else do second_half_max = max(second_half_max, held)
	}
	s := hl.engine_session(e, ID)
	testing.expectf(t, len(s.refs) <= hl.ELEMENT_REFS_MAX, "the session keeps %d refs", len(s.refs))
	testing.expect(t, save_ref != 0, "[ Save ] was found")
	testing.expect(t, hl.element_ref(s, save_ref) != nil, "a ref on every screen is never forgotten")
	testing.expect(t, hl.element_ref(s, save_ref + 1) == nil, "the first screen's other labels are forgotten")
	testing.expectf(t, second_half_max <= first_half_max + SIM_GROWTH_MAX, "H5: held memory grew from %d to %d bytes", first_half_max, second_half_max)
}

@(private = "file")
REF_SCREENS :: 20_000
