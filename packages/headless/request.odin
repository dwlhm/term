package headless

// Requests: what a client asks of one session, and the answer each gets.
// engine_request answers every request exactly once, at once or (a wait)
// later, under the ticket it returns; the embedder checks first that the
// client may ask it; the engine answers a request for a session it does not
// keep with Not_Found.

import "core:fmt"
import "core:strings"
import proto "../session_wire"
import codec "../ipc/codec"

// READ_HISTORY_MAX: scrollback lines a text read returns at most.
READ_HISTORY_MAX :: 10_000

Elements_Request      :: struct { id: u32 }
Lease_Release_Request :: distinct proto.Lease_Flag_Request // on = flush the held input
Lease_Mode_Request    :: distinct proto.Lease_Flag_Request // on = pass a person's input through

Request :: union #no_nil {
	proto.Read_Request,
	proto.Snapshot_Request,
	Elements_Request,
	proto.Send_Request,
	proto.Act_Request,
	proto.Settle_Request,
	proto.Watch_Request,
	proto.Lease_Request,
	Lease_Release_Request,
	Lease_Mode_Request,
	proto.Signal_Request,
	proto.Size_Request,
}

Fail :: struct {
	code:   proto.Fail_Code,
	reason: string,
}

// Done: the request was carried out; nothing more to tell.
Done :: struct {}

Read_Text :: struct { text: string }

Elements_Result :: struct { elements: []proto.Element_Report }

// Act_Result: the screen generation the input went in at.
Act_Result :: struct {
	id:        u32,
	input_gen: u64,
}

Result :: union #no_nil {
	Fail,
	Done,
	Read_Text,
	proto.Snapshot,
	Elements_Result,
	Act_Result,
	proto.Settle_Result,
	proto.Watch_Result,
}

// Answer: how one request ended, for the client it came from.
Answer :: struct {
	ticket:  Ticket,
	from:    Client_Id,
	session: u32,
	result:  Result,
}

// engine_request takes from's request at now and returns the ticket its
// answer will carry.
engine_request :: proc(e: ^Engine, from: Client_Id, req: Request, now: i64) -> Ticket {
	_begin(e)
	e.now = now
	t := _ticket(e)
	id := request_session(req)
	s := engine_session(e, id)
	r: Maybe(Result)
	if s == nil {
		r = Fail{.Not_Found, "no such session"}
	} else {
		switch m in req {
		case proto.Read_Request:     r = _read(e, s, m)
		case proto.Snapshot_Request: r = _snapshot(e, s, m)
		case Elements_Request:       r = _elements(e, s)
		case proto.Send_Request:     r = _send(e, s, from, m.bytes)
		case proto.Act_Request:      r = _act(e, s, from, m)
		case proto.Settle_Request:   r = _settle(e, s, from, t, m, now)
		case proto.Watch_Request:    r = _watch(e, s, from, t, m, now)
		case proto.Lease_Request:    r = _lease(e, s, from, m)
		case Lease_Release_Request:  r = _lease_release(e, s, from, m.on)
		case Lease_Mode_Request:     r = _lease_error(e, lease_set_pass(s, from, m.on))
		case proto.Signal_Request:   r = _signal(e, s, from, m, now)
		case proto.Size_Request:     r = _size(e, s, from, m)
		}
	}
	if result, now_answered := r.?; now_answered {
		append(&e.out, Answer{ticket = t, from = from, session = id, result = result})
	}
	_queue_answers(e)
	return t
}

// request_session: the session req is about.
request_session :: proc(req: Request) -> u32 {
	switch m in req {
	case proto.Read_Request:     return m.id
	case proto.Snapshot_Request: return m.id
	case Elements_Request:       return m.id
	case proto.Send_Request:     return m.id
	case proto.Act_Request:      return m.id
	case proto.Settle_Request:   return m.id
	case proto.Watch_Request:    return m.id
	case proto.Lease_Request:    return m.id
	case Lease_Release_Request:  return m.id
	case Lease_Mode_Request:     return m.id
	case proto.Signal_Request:   return m.id
	case proto.Size_Request:     return m.id
	}
	return 0
}

@(private = "file")
_read :: proc(e: ^Engine, s: ^Session, m: proto.Read_Request) -> Result {
	b := strings.builder_make(_out_allocator(e))
	if !m.last {
		read_screen(s, &b, int(min(m.history, READ_HISTORY_MAX)))
	} else {
		switch read_last(s, &b) {
		case .None:
		case .No_Marks:   return _fail(e, .Bad_Request, "session %d does not mark commands (OSC 133)", s.term.session_id)
		case .No_Command: return Fail{.Bad_Request, "no command has run yet"}
		}
	}
	text := strings.to_string(b)
	return Read_Text{text[len(text) - min(len(text), e.cfg.answer_max):]}
}

// _snapshot: a screen that does not fit in one answer with its history is
// sent with less of it.
@(private = "file")
_snapshot :: proc(e: ^Engine, s: ^Session, m: proto.Snapshot_Request) -> Result {
	history := min(int(m.history), proto.SNAPSHOT_HISTORY_MAX)
	for {
		snap := snapshot(s, m.since, history, _out_allocator(e))
		w := codec.wire_writer(e.measure)
		proto.enc_snapshot(&w, snap)
		if w.ok do return snap
		if history == 0 do return Fail{.Bad_Request, "the screen does not fit in one snapshot"}
		history /= 2
	}
}

@(private = "file")
_elements :: proc(e: ^Engine, s: ^Session) -> Result {
	found := elements(s, _out_allocator(e))
	refs := element_refs(s, found, _out_allocator(e))
	reports := make([]proto.Element_Report, len(found), _out_allocator(e))
	w := codec.wire_writer(e.measure)
	codec.ww_u32(&w, u32(len(found)))
	for &it, i in found {
		reports[i] = {
			ref    = refs[i],
			role   = u8(it.role),
			row    = u16(it.box.row),
			col    = u16(it.box.col),
			width  = u16(it.box.width),
			height = u16(it.box.height),
			state  = _element_state(it.focused, it.selected, it.checked),
			name   = it.name,
			text   = it.text,
		}
		proto.enc_element_report(&w, reports[i])
	}
	if !w.ok do return Fail{.Bad_Request, "the screen's elements do not fit in one answer"}
	return Elements_Result{reports}
}

@(private = "file")
_element_state :: proc(focused, selected, checked: bool) -> (state: u8) {
	if focused do state |= proto.ELEMENT_FOCUSED
	if selected do state |= proto.ELEMENT_SELECTED
	if checked do state |= proto.ELEMENT_CHECKED
	return
}

// _input_fail: why from may not type into s now (send_check), or nil.
@(private)
_input_fail :: proc(e: ^Engine, s: ^Session, from: Client_Id) -> Maybe(Result) {
	switch send_check(s, from) {
	case .None:
	case .Exited: return Result(Fail{.Exited, SESSION_EXITED})
	case .Busy:   return Result(_fail(e, .Busy, "held by %s", lease_owner_name(s)))
	}
	return nil
}

// _room_fail: why n bytes of input do not fit s now, or nil.
@(private)
_room_fail :: proc(e: ^Engine, s: ^Session, n: int) -> Maybe(Result) {
	if input_fits(s, n) do return nil
	return Result(_fail(e, .Busy, INPUT_NO_ROOM, n, s.input_room.? or_else 0))
}

// SESSION_EXITED: why a session whose program ended takes no input or lease.
SESSION_EXITED :: "session has exited"

@(private = "file")
_send :: proc(e: ^Engine, s: ^Session, from: Client_Id, bytes: []u8) -> Result {
	if f, refused := _input_fail(e, s, from).?; refused do return f
	if f, full := _room_fail(e, s, len(bytes)).?; full do return f
	_type(e, s, bytes)
	return Done{}
}

// _type gives what a client typed to s's program, as one run (law H2).
@(private)
_type :: proc(e: ^Engine, s: ^Session, bytes: []u8) {
	_to_pty(e, s.term.session_id, bytes)
	s.input_gen = s.gen
}

@(private = "file")
_settle :: proc(e: ^Engine, s: ^Session, from: Client_Id, t: Ticket, m: proto.Settle_Request, now: i64) -> Maybe(Result) {
	cond := Settle_Cond{since = m.since, quiet_ns = _ms_ns(m.quiet_ms)}
	return _wait_error(wait_settle(&e.waits, s, t, from, cond, _ms_ns(m.timeout_ms), now, &e.answers), "too many settle waits")
}

@(private = "file")
_watch :: proc(e: ^Engine, s: ^Session, from: Client_Id, t: Ticket, m: proto.Watch_Request, now: i64) -> Maybe(Result) {
	err := wait_watch(&e.waits, s, t, from, {events = m.events}, m.has_since, m.since, _ms_ns(m.timeout_ms), now, &e.answers)
	return _wait_error(err, "too many active watchers")
}

// _wait_error: nil when the wait opened (it answers later, or already did
// into e.answers), else why it did not (full: that kind is at its limit).
@(private = "file")
_wait_error :: proc(err: Wait_Error, full: string) -> Maybe(Result) {
	switch err {
	case .None:     return nil
	case .No_Event: return Result(Fail{.Bad_Request, "a watch needs an event"})
	case .Full:     return Result(Fail{.Busy, full})
	}
	return nil
}

@(private = "file")
_lease :: proc(e: ^Engine, s: ^Session, from: Client_Id, m: proto.Lease_Request) -> Result {
	if session_exited(s) do return Fail{.Exited, SESSION_EXITED}
	return _lease_error(e, lease_acquire(s, from, m.owner))
}

@(private = "file")
_lease_release :: proc(e: ^Engine, s: ^Session, from: Client_Id, flush: bool) -> Result {
	if lease_held(s) && s.lease.owner == from && flush {
		if f, full := _room_fail(e, s, len(s.lease.held)).?; full do return f // the lease stays: release again once it fits
	}
	clear(&e.input)
	if err := lease_release(s, from, flush, &e.input); err != .None do return _lease_error(e, err)
	_to_pty(e, s.term.session_id, e.input[:])
	return Done{}
}

@(private = "file")
_lease_error :: proc(e: ^Engine, err: Lease_Error) -> Result {
	switch err {
	case .None:      return Done{}
	case .Bad_Name:  return _fail(e, .Bad_Request, "a lease owner is 1 to %d bytes", proto.LEASE_OWNER_MAX)
	case .Busy:      return Fail{.Busy, "an automation holds this session"}
	case .Not_Owner: return Fail{.Not_Found, "this connection holds no lease on the session"}
	}
	return Done{}
}

// _fail: a Fail whose reason is formatted into the outputs' memory.
@(private)
_fail :: proc(e: ^Engine, code: proto.Fail_Code, format: string, args: ..any) -> Fail {
	return {code, fmt.aprintf(format, ..args, allocator = _out_allocator(e))}
}

@(private = "file")
_ms_ns :: proc(ms: u32) -> i64 { return i64(ms) * 1_000_000 }
