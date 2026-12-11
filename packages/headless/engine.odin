package headless

// Engine: what a client asks of a session goes in as a Request
// (engine_request) and what the engine wants done comes out as Outputs the
// embedder drains (engine_take): bytes for a session's program, answers, and
// lease notices. The engine opens no socket and reads no clock: each call
// carries the time it happens at (now, monotonic ns).
//
// The embedder still keeps the sessions and passes the one a call is about;
// the engine keeps the waits and the outputs.
//
// Output memory (bytes, text, rows, reasons) belongs to the engine: it stays
// valid until the next engine call other than engine_take, so drain the
// outputs before calling the engine again.

import "base:runtime"
import "core:mem/virtual"
import proto "../session_wire"

Engine_Config :: struct {
	// answer_max: the largest answer the embedder can carry, encoded as
	// session_wire: a text read keeps its tail, a snapshot less history, a
	// lease event fewer typed bytes.
	answer_max: int,
}

// ENGINE_OUT_RESERVE: the outputs one step usually makes, reserved at init.
ENGINE_OUT_RESERVE :: 64

// LEASE_EVENT_FIELDS_MAX: a lease event's fields besides its typed bytes.
LEASE_EVENT_FIELDS_MAX :: 64

Engine :: struct {
	cfg:     Engine_Config,
	waits:   Waits,
	last:    Ticket, // the last ticket handed out
	out:     [dynamic]Output,
	taken:   int, // outputs engine_take already handed out
	arena:   virtual.Arena, // the outputs' memory, freed once all are taken
	answers: [dynamic]Answer, // the waits' answers of one call, before they are queued
	input:   [dynamic]u8, // one ACT's encoded input
	measure: []u8, // an answer encoded to see whether it fits
}

// To_Pty: bytes for a session's program, in the order the program must get
// them; one request's bytes are one To_Pty (law H2).
To_Pty :: struct {
	session: u32,
	bytes:   []u8,
}

// Notice: a lease event for the client that holds (or just lost) a lease.
Notice :: struct {
	to:    Client_Id,
	event: proto.Lease_Event,
}

Output :: union #no_nil { To_Pty, Answer, Notice }

Engine_Error :: enum u8 { None, Out_Of_Memory }

engine_init :: proc(e: ^Engine, cfg: Engine_Config, allocator := context.allocator) -> Engine_Error {
	assert(cfg.answer_max > LEASE_EVENT_FIELDS_MAX)
	e.cfg = cfg
	if virtual.arena_init_growing(&e.arena) != nil do return .Out_Of_Memory
	e.out = make([dynamic]Output, 0, ENGINE_OUT_RESERVE, allocator)
	e.answers = make([dynamic]Answer, 0, WAITS_MAX, allocator)
	e.input = make([dynamic]u8, allocator)
	e.measure = make([]u8, cfg.answer_max, allocator)
	return .None
}

engine_destroy :: proc(e: ^Engine) {
	delete(e.measure, e.out.allocator)
	delete(e.input)
	delete(e.answers)
	delete(e.out)
	virtual.arena_destroy(&e.arena)
	e^ = {}
}

// engine_take moves the next outputs, in the order they were made, into
// out; 0 = none left.
engine_take :: proc(e: ^Engine, out: []Output) -> int {
	n := copy(out, e.out[e.taken:])
	e.taken += n
	return n
}

// engine_pending: outputs not taken yet.
engine_pending :: proc(e: ^Engine) -> int {
	return len(e.out) - e.taken
}

// _begin starts an engine call: outputs all taken free their memory.
@(private)
_begin :: proc(e: ^Engine) {
	if e.taken < len(e.out) do return
	clear(&e.out)
	e.taken = 0
	virtual.arena_free_all(&e.arena)
}

@(private)
_out_allocator :: proc(e: ^Engine) -> runtime.Allocator {
	return virtual.arena_allocator(&e.arena)
}

@(private)
_ticket :: proc(e: ^Engine) -> Ticket {
	e.last += 1
	return e.last
}

// _to_pty queues bytes (copied) for session's program; none = nothing.
@(private)
_to_pty :: proc(e: ^Engine, session: u32, bytes: []u8) {
	if len(bytes) == 0 do return
	b := make([]u8, len(bytes), _out_allocator(e))
	copy(b, bytes)
	append(&e.out, To_Pty{session = session, bytes = b})
}

// _notice queues a lease event; its typed bytes are copied, cut to fit one
// answer.
@(private)
_notice :: proc(e: ^Engine, notice: Maybe(Lease_Notice)) -> bool {
	n := notice.? or_return
	ev := n.event
	keep := min(len(ev.bytes), e.cfg.answer_max - LEASE_EVENT_FIELDS_MAX)
	ev.bytes = _clone(e, ev.bytes[:keep])
	append(&e.out, Notice{to = n.to, event = ev})
	return true
}

// _queue_answers moves the waits' answers of this call to the outputs.
@(private)
_queue_answers :: proc(e: ^Engine) {
	for a in e.answers do append(&e.out, a)
	clear(&e.answers)
}

@(private)
_clone :: proc(e: ^Engine, s: string) -> string {
	b := make([]u8, len(s), _out_allocator(e))
	copy(b, s)
	return string(b)
}

// What happens to a session reaches the engine in the order law H4 asks
// for: engine_due before that instant's input, then engine_printed,
// engine_exited or engine_removed.

// engine_due judges s's waits at now (reading: a read scrolls s).
engine_due :: proc(e: ^Engine, s: ^Session, now: i64, reading: bool) {
	_begin(e)
	waits_due(&e.waits, s, now, reading, &e.answers)
	_queue_answers(e)
}

// engine_next_due: the next time engine_due has something to judge on s
// (-1 = none until an input).
engine_next_due :: proc(e: ^Engine, s: ^Session, reading: bool) -> i64 {
	return waits_next_due(&e.waits, s, reading)
}

// engine_printed: s's program printed at now (its bytes already fed).
engine_printed :: proc(e: ^Engine, s: ^Session, now: i64, reading: bool) {
	_begin(e)
	waits_output(&e.waits, s, session_printed(s, now), now, reading, &e.answers)
	_queue_answers(e)
}

// engine_exited: s's program ended (s.exit is set); true = its lease ended.
engine_exited :: proc(e: ^Engine, s: ^Session) -> bool {
	_begin(e)
	waits_exited(&e.waits, s, &e.answers)
	_queue_answers(e)
	return _notice(e, lease_session_ended(s, false))
}

// engine_removed: s is being removed; true = its lease ended.
engine_removed :: proc(e: ^Engine, s: ^Session) -> bool {
	_begin(e)
	waits_session_gone(&e.waits, s.term.session_id, &e.answers)
	_queue_answers(e)
	return _notice(e, lease_session_ended(s, true))
}

// engine_client_gone drops c's waits unanswered: nobody is left to tell.
engine_client_gone :: proc(e: ^Engine, c: Client_Id) {
	waits_client_gone(&e.waits, c)
}

// engine_human_input: a person typed into s. true = held for the lease
// holder (the embedder must not deliver it).
engine_human_input :: proc(e: ^Engine, s: ^Session, typed: []u8) -> bool {
	_begin(e)
	held, notice := lease_human_input(s, typed)
	_notice(e, notice)
	return held
}

// engine_takeover: a person took s back in a window; true = a lease ended.
engine_takeover :: proc(e: ^Engine, s: ^Session) -> bool {
	_begin(e)
	return _notice(e, lease_takeover(s))
}
