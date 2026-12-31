package headless

// Waits (SETTLE, WATCH): a client waits for a session's screen to settle,
// for a shell edge (OSC 133), for its state (FM-2) to become Blocked or Idle,
// or for its exit.
//
// Law H4: a wait ends with its condition when that held at some time before
// its deadline, else with Timeout once the deadline is reached, whatever
// times the embedder steps at (formal/headless/wait.py). So at every instant
// the embedder judges the waits that are due first, with the state before
// that instant's input, then applies the input:
//
//	waits_due(now)                  a step with no input (and before any input)
//	feed output / exit / removal    then waits_output, waits_exited, waits_session_gone

import proto "../session_wire"
import vt_ext "../vt/extension"

WAITS_SETTLE_MAX :: 32
WAITS_WATCH_MAX  :: 32
WAITS_MAX        :: WAITS_SETTLE_MAX + WAITS_WATCH_MAX

// NO_DEADLINE: a wait that only its condition ends.
NO_DEADLINE :: i64(0)

// Ticket: a request, from the moment it is made until it is answered or its
// client goes; never NO_TICKET, never given twice by one Engine.
Ticket :: distinct u64

NO_TICKET :: Ticket(0)

// Settle_Cond: the screen moved past generation since, then nothing was
// printed for quiet_ns.
Settle_Cond :: struct {
	since:    u64,
	quiet_ns: i64,
}

// Watch_Cond: the next of events (Exit always ends a watch).
Watch_Cond :: struct {
	events: proto.Watch_Event_Flags,
}

Wait :: struct {
	ticket:  Ticket, // NO_TICKET = a free slot
	from:    Client_Id,
	session: u32,
	due_ns:  i64, // NO_DEADLINE = none
	cond:    Wait_Cond,
}

Wait_Cond :: union #no_nil { Settle_Cond, Watch_Cond }

Waits :: struct {
	slots: [WAITS_MAX]Wait,
}

Wait_Error :: enum u8 {
	None,
	No_Event, // a watch names no event
	Full,     // WAITS_SETTLE_MAX or WAITS_WATCH_MAX waits of that kind are open
}

WAIT_REMOVED          :: "session was removed"
WAIT_SETTLE_TIMED_OUT :: "the screen did not settle in time"
WAIT_WATCH_TIMED_OUT  :: "watch timed out"

// Shell_Edges: the OSC 133 edges one output produced.
Shell_Edges :: struct {
	started:  bool, // a command started (also one that ended in the same chunk)
	finished: bool, // 133;D moved cmd_seq
	prompted: bool, // a prompt appeared after none or a command
}

// session_printed records that s's program printed at now (after the bytes
// were fed): the screen generation moves, a settle's quiet starts again, and
// the OSC 133 edges and OSC 7501 change it brought are stamped.
session_printed :: proc(s: ^Session, now: i64) -> Shell_Edges {
	s.output_ns = now
	s.gen += 1
	edges := _shell_edges(s)
	if edges.prompted || s.term.parser.prompt_state == .Prompt do s.prompt_gen = s.gen
	session_status_seen(s, s.program_status.state) // also a status the engine dropped, with no report
	if s.status_moved {
		s.status_moved = false
		s.status_gen = s.gen
	}
	return edges
}

// session_status_seen notes the OSC 7501 state now; a new one is stamped by
// the next session_printed.
@(private)
session_status_seen :: proc(s: ^Session, state: vt_ext.Program_State) {
	if state == s.last_status do return
	s.last_status = state
	s.status_moved = true
}

// _shell_edges reads the edges the last output produced. A fast command's
// start and end can arrive in one chunk: the state looks unchanged but
// cmd_seq moved.
@(private = "file")
_shell_edges :: proc(s: ^Session) -> (e: Shell_Edges) {
	p := &s.term.parser
	prev, curr := s.last_prompt_state, proto.Prompt_State(p.prompt_state)
	ran := p.cmd_seq != s.last_cmd_seq
	if prev == curr && !ran do return
	s.last_prompt_state, s.last_cmd_seq = curr, p.cmd_seq
	at_prompt := curr == .Prompt || curr == .Input
	e.started = (curr == .Executing && prev != .Executing) || (ran && prev != .Executing)
	e.finished = ran
	e.prompted = at_prompt && (prev == .None || prev == .Executing)
	return
}

// wait_settle makes a SETTLE wait on s (timeout_ns 0 = no deadline); one that
// already holds is answered into out at once.
wait_settle :: proc(w: ^Waits, s: ^Session, t: Ticket, from: Client_Id, cond: Settle_Cond, timeout_ns, now: i64, out: ^[dynamic]Answer) -> Wait_Error {
	i := _wait_slot(w, Settle_Cond, WAITS_SETTLE_MAX) or_return
	_wait_open(w, i, s, t, from, cond, timeout_ns, now)
	if session_exited(s) {
		_answer(w, i, out, _settle_result(s))
	} else {
		_settle_due(w, i, s, now, out)
	}
	return .None
}

// wait_watch makes a WATCH wait on s; an exited session, with has_since a
// command that finished after since, or a session already in a state it
// names (Blocked, Idle) answers into out at once.
wait_watch :: proc(w: ^Waits, s: ^Session, t: Ticket, from: Client_Id, cond: Watch_Cond, has_since: bool, since: u32, timeout_ns, now: i64, out: ^[dynamic]Answer) -> Wait_Error {
	if cond.events == {} do return .No_Event
	i := _wait_slot(w, Watch_Cond, WAITS_WATCH_MAX) or_return
	_wait_open(w, i, s, t, from, cond, timeout_ns, now)
	state, is_state := state_event(s.sm.state)
	switch {
	case session_exited(s):
		_answer(w, i, out, _watch_result(s, .Exit))
	case .Prompt in cond.events && has_since && s.term.parser.cmd_seq > since:
		_answer(w, i, out, _watch_result(s, .Prompt))
	case is_state && state in cond.events:
		_answer(w, i, out, _watch_result(s, state))
	}
	return .None
}

// state_event: the watch event a session state is (ok = false: none).
state_event :: proc(state: proto.Session_State) -> (event: proto.Watch_Event, ok: bool) {
	#partial switch state {
	case .Blocked: return .Blocked, true
	case .Idle:    return .Idle, true
	}
	return {}, false
}

// waits_state answers s's watches for event: its state just became that.
waits_state :: proc(w: ^Waits, s: ^Session, event: proto.Watch_Event, out: ^[dynamic]Answer) {
	_watch_fire(w, s, event, out)
}

// waits_due judges s's waits at now, before any input of that instant:
// a screen that settled before its deadline settles, a deadline reached
// times out.
waits_due :: proc(w: ^Waits, s: ^Session, now: i64, out: ^[dynamic]Answer) {
	for &wt, i in w.slots {
		if wt.ticket == NO_TICKET || wt.session != s.term.session_id do continue
		switch _ in wt.cond {
		case Settle_Cond:
			_settle_due(w, i, s, now, out)
		case Watch_Cond:
			if _deadline_reached(&wt, now) do _answer(w, i, out, Fail{.Timeout, WAIT_WATCH_TIMED_OUT})
		}
	}
}

// waits_output answers s's waits after output at now: the watches its edges
// match, and the settles a quiet of 0 lets go at once.
waits_output :: proc(w: ^Waits, s: ^Session, edges: Shell_Edges, now: i64, out: ^[dynamic]Answer) {
	if edges.started do _watch_fire(w, s, .Executing, out)
	if edges.finished || edges.prompted do _watch_fire(w, s, .Prompt, out)
	waits_due(w, s, now, out)
}

// waits_exited answers every wait on s: its program ended.
waits_exited :: proc(w: ^Waits, s: ^Session, out: ^[dynamic]Answer) {
	for &wt, i in w.slots {
		if wt.ticket == NO_TICKET || wt.session != s.term.session_id do continue
		switch _ in wt.cond {
		case Settle_Cond: _answer(w, i, out, _settle_result(s))
		case Watch_Cond:  _answer(w, i, out, _watch_result(s, .Exit))
		}
	}
}

// waits_session_gone fails every wait on session id: it was removed (killed:
// there is no exit code to report).
waits_session_gone :: proc(w: ^Waits, id: u32, out: ^[dynamic]Answer) {
	for &wt, i in w.slots {
		if wt.ticket != NO_TICKET && wt.session == id do _answer(w, i, out, Fail{.Not_Found, WAIT_REMOVED})
	}
}

// waits_client_gone drops a client's waits unanswered: nobody is left to tell.
waits_client_gone :: proc(w: ^Waits, from: Client_Id) {
	for &wt in w.slots do if wt.ticket != NO_TICKET && wt.from == from do wt = {}
}

// waits_next_due: the next time waits_due has something to judge on s
// (-1 = none until an input).
waits_next_due :: proc(w: ^Waits, s: ^Session) -> (due: i64) {
	due = -1
	for &wt in w.slots {
		if wt.ticket == NO_TICKET || wt.session != s.term.session_id do continue
		if wt.due_ns != NO_DEADLINE do due = _earliest(due, wt.due_ns)
		if c, is_settle := wt.cond.(Settle_Cond); is_settle {
			if quiet, ok := _settle_point(s, c); ok do due = _earliest(due, quiet)
		}
	}
	return
}

// _settle_point: when s's screen settled for c (true = it moved past since).
@(private = "file")
_settle_point :: proc(s: ^Session, c: Settle_Cond) -> (at: i64, ok: bool) {
	if s.gen <= c.since do return 0, false
	return s.output_ns + c.quiet_ns, true
}

// _settle_due: the screen settled before the deadline (and by now), or the
// deadline is reached.
@(private = "file")
_settle_due :: proc(w: ^Waits, i: int, s: ^Session, now: i64, out: ^[dynamic]Answer) {
	wt := &w.slots[i]
	if at, ok := _settle_point(s, wt.cond.(Settle_Cond)); ok && at <= now && (wt.due_ns == NO_DEADLINE || at < wt.due_ns) {
		_answer(w, i, out, _settle_result(s))
	} else if _deadline_reached(wt, now) {
		_answer(w, i, out, Fail{.Timeout, WAIT_SETTLE_TIMED_OUT})
	}
}

@(private = "file")
_watch_fire :: proc(w: ^Waits, s: ^Session, event: proto.Watch_Event, out: ^[dynamic]Answer) {
	for &wt, i in w.slots {
		if wt.ticket == NO_TICKET || wt.session != s.term.session_id do continue
		if c, is_watch := wt.cond.(Watch_Cond); is_watch && event in c.events {
			_answer(w, i, out, _watch_result(s, event))
		}
	}
}

@(private = "file")
_deadline_reached :: proc(wt: ^Wait, now: i64) -> bool {
	return wt.due_ns != NO_DEADLINE && now >= wt.due_ns
}

@(private = "file")
_wait_slot :: proc(w: ^Waits, $T: typeid, limit: int) -> (free: int, err: Wait_Error) {
	free = -1
	open := 0
	for &wt, i in w.slots {
		if wt.ticket == NO_TICKET {
			if free < 0 do free = i
		} else if _, same := wt.cond.(T); same {
			open += 1
		}
	}
	if open >= limit || free < 0 do return -1, .Full
	return free, .None
}

@(private = "file")
_wait_open :: proc(w: ^Waits, i: int, s: ^Session, t: Ticket, from: Client_Id, cond: Wait_Cond, timeout_ns, now: i64) {
	assert(t != NO_TICKET)
	w.slots[i] = {
		ticket  = t,
		from    = from,
		session = s.term.session_id,
		due_ns  = now + timeout_ns if timeout_ns > 0 else NO_DEADLINE,
		cond    = cond,
	}
}

@(private = "file")
_answer :: proc(w: ^Waits, i: int, out: ^[dynamic]Answer, result: Result) {
	wt := &w.slots[i]
	append(out, Answer{ticket = wt.ticket, from = wt.from, session = wt.session, result = result})
	wt^ = {}
}

@(private = "file")
_settle_result :: proc(s: ^Session) -> proto.Settle_Result {
	return {id = s.term.session_id, gen = s.gen, exited = session_exited(s), exit_code = i32(session_exit_code(s))}
}

@(private = "file")
_watch_result :: proc(s: ^Session, event: proto.Watch_Event) -> proto.Watch_Result {
	p := &s.term.parser
	return {
		id           = s.term.session_id,
		event        = event,
		exit_code    = i32(session_exit_code(s)) if event == .Exit else (p.last_cmd_exit if p.has_cmd_exit else 0),
		prompt_state = proto.Prompt_State(p.prompt_state),
		cmd_seq      = p.cmd_seq,
	}
}

@(private = "file")
_earliest :: proc(a, b: i64) -> i64 { return b if a < 0 || b < a else a }
