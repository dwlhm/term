package headless

// Engine: what a client asks of a session goes in as a Request
// (engine_request) and what the engine wants done comes out as Outputs the
// embedder drains (engine_take): bytes for a session's program, answers, and
// lease notices. The engine opens no socket and reads no clock: each call
// carries the time it happens at (now, monotonic ns).
//
// The engine keeps the sessions (their terminal models, leases and waits);
// the embedder keeps what it needs beside them (connections, PTY holders)
// under the same session id.
//
// Output memory (bytes, text, rows, reasons) belongs to the engine: it stays
// valid until the next engine call other than engine_take, so drain the
// outputs before calling the engine again.

import "base:runtime"
import "core:mem/virtual"
import terminal "../vt"
import vt_ext "../vt/extension"
import proto "../session_wire"

Engine_Config :: struct {
	// answer_max: the largest answer the embedder can carry, encoded as
	// session_wire: a text read keeps its tail, a snapshot less history, a
	// lease event fewer typed bytes.
	answer_max: int,
	// interrupt_signal: the platform's SIGINT number (signal.odin throttles it).
	interrupt_signal: i32,
}

// ENGINE_OUT_RESERVE: the outputs one step usually makes, reserved at init.
ENGINE_OUT_RESERVE :: 64

// ENGINE_SESSIONS_MAX: the sessions one engine keeps at once.
ENGINE_SESSIONS_MAX :: 256

// LEASE_EVENT_FIELDS_MAX: a lease event's fields besides its typed bytes.
LEASE_EVENT_FIELDS_MAX :: 64

Engine :: struct {
	cfg:       Engine_Config,
	allocator: runtime.Allocator,
	sessions:  [ENGINE_SESSIONS_MAX]^Session, // nil = a free slot
	now:       i64, // the time of the call being served (what model hooks happen at)
	last_attach: Attach_Id, // the last attach id handed out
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

Output :: union #no_nil { To_Pty, Answer, Notice, Finish, Session_Changed, Block, Frame, Raw, Resize_Req, Signal_Req }

Engine_Error :: enum u8 { None, Out_Of_Memory }

engine_init :: proc(e: ^Engine, cfg: Engine_Config, allocator := context.allocator) -> Engine_Error {
	assert(cfg.answer_max > LEASE_EVENT_FIELDS_MAX)
	e.cfg, e.allocator = cfg, allocator
	if virtual.arena_init_growing(&e.arena) != nil do return .Out_Of_Memory
	e.out = make([dynamic]Output, 0, ENGINE_OUT_RESERVE, allocator)
	e.answers = make([dynamic]Answer, 0, WAITS_MAX, allocator)
	e.input = make([dynamic]u8, allocator)
	e.measure = make([]u8, cfg.answer_max, allocator)
	return .None
}

engine_destroy :: proc(e: ^Engine) {
	for s in e.sessions do if s != nil do engine_free(e, s.term.session_id)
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

// A session's life reaches the engine in the order law H4 asks for: each
// call first judges the waits due at its time, with the state before its
// input, then applies the input.

// engine_add starts keeping session id (never 0) with a model of size; nil
// = id is kept already, or ENGINE_SESSIONS_MAX are.
engine_add :: proc(e: ^Engine, id: u32, size: Model_Size, hooks: Model_Hooks, media: vt_ext.Media_Loader, now: i64) -> ^Session {
	assert(id != 0, "session 0 names no session")
	if engine_session(e, id) != nil do return nil
	for &slot in e.sessions {
		if slot != nil do continue
		slot = new(Session, e.allocator)
		session_init(slot, size, id, hooks, media, e.allocator)
		slot.state_sink = _state_sink(e)
		block_init(&slot.block, e.allocator)
		slot.output_ns = now
		return slot
	}
	return nil
}

// engine_session: session id (nil = not kept).
engine_session :: proc(e: ^Engine, id: u32) -> ^Session {
	if id == 0 do return nil
	for s in e.sessions do if s != nil && s.term.session_id == id do return s
	return nil
}

// engine_free forgets session id and its memory, telling no one (after
// engine_removed, or when the embedder shuts down).
engine_free :: proc(e: ^Engine, id: u32) {
	for &slot in e.sessions do if slot != nil && slot.term.session_id == id {
		for &a in slot.attaches do if a.id != NO_ATTACH do _attach_free(e, &a)
		session_destroy(slot)
		free(slot, e.allocator)
		slot = nil
		return
	}
}

// engine_tick judges every session's waits at now, then settles the quiet
// shells to their prompt (S-L1), and returns the next time it has something
// to do (-1 = none until an input).
engine_tick :: proc(e: ^Engine, now: i64) -> (next_due_ns: i64) {
	_begin(e)
	e.now = now
	for s in e.sessions do if s != nil {
		waits_due(&e.waits, s, now, &e.answers)
		_queue_answers(e)
		_state_due(e, s, now)
	}
	return engine_next_due(e)
}

// engine_next_due: the next time engine_tick has something to judge (-1 =
// none until an input).
engine_next_due :: proc(e: ^Engine) -> (due: i64) {
	due = -1
	for s in e.sessions do if s != nil {
		if next := waits_next_due(&e.waits, s); next >= 0 && (due < 0 || next < due) do due = next
		if s.settle_due_ns != 0 && (due < 0 || s.settle_due_ns < due) do due = s.settle_due_ns
	}
	return
}

// engine_pty_data feeds what session id's program printed at now; the
// model's answers to its queries (DA, DSR, ...) go back as To_Pty. false =
// no such session.
engine_pty_data :: proc(e: ^Engine, id: u32, bytes: []u8, now: i64) -> bool {
	s := engine_session(e, id)
	if s == nil do return false
	_due(e, s, now)
	terminal.terminal_feed_bytes(&s.term, bytes)
	buf: [REPLY_CHUNK]u8
	for {
		n := terminal.terminal_drain_response(&s.term, buf[:])
		if n <= 0 do break
		if !session_exited(s) do _to_pty(e, id, buf[:n])
	}
	waits_output(&e.waits, s, session_printed(s, now), now, &e.answers)
	_queue_answers(e)
	_state_printed(s, now)
	_attach_events(e, s)
	_attach_raw(e, s, bytes)
	return true
}

// REPLY_CHUNK: model answers drained at a time.
REPLY_CHUNK :: 4096

// engine_pty_exit: session id's program ended at now with exit. Returns
// its state step and whether its lease ended (ok = false: no such running
// session).
engine_pty_exit :: proc(e: ^Engine, id: u32, exit: proto.Exit_Msg, now: i64) -> (step: State_Step, lease_ended, ok: bool) {
	s := engine_session(e, id)
	if s == nil || session_exited(s) do return
	_due(e, s, now)
	s.exit = exit
	step = _state_exited(e, s)
	_block_finish(e, s, step)
	waits_exited(&e.waits, s, &e.answers)
	_queue_answers(e)
	return step, _notice(e, lease_session_ended(s, false)), true
}

// engine_removed: session id is being removed at now: its waits fail, its
// lease holder is told; true = its lease ended. engine_free forgets it.
engine_removed :: proc(e: ^Engine, id: u32, now: i64) -> bool {
	s := engine_session(e, id)
	if s == nil do return false
	_due(e, s, now)
	waits_session_gone(&e.waits, id, &e.answers)
	_queue_answers(e)
	return _notice(e, lease_session_ended(s, true))
}

// engine_client_gone drops c's waits unanswered (nobody is left to tell)
// and ends its leases; true = a lease ended (session rows change).
engine_client_gone :: proc(e: ^Engine, c: Client_Id) -> (lease_ended: bool) {
	waits_client_gone(&e.waits, c)
	for s in e.sessions do if s != nil && lease_client_gone(s, c) do lease_ended = true
	return
}

// engine_human_input: a person typed into session id. true = held for the
// lease holder (the embedder must not deliver it).
engine_human_input :: proc(e: ^Engine, id: u32, typed: []u8) -> bool {
	s := engine_session(e, id)
	if s == nil do return false
	_begin(e)
	held, notice := lease_human_input(s, typed)
	_notice(e, notice)
	return held
}

// engine_takeover: a person took session id back in a window; true = a
// lease ended.
engine_takeover :: proc(e: ^Engine, id: u32) -> bool {
	s := engine_session(e, id)
	if s == nil do return false
	_begin(e)
	return _notice(e, lease_takeover(s))
}

// _due starts a call about s at now: the waits due by then are judged
// first (law H4).
@(private)
_due :: proc(e: ^Engine, s: ^Session, now: i64) {
	_begin(e)
	e.now = now
	waits_due(&e.waits, s, now, &e.answers)
	_queue_answers(e)
}
