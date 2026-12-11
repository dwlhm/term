package headless

// Lease: one client holds a session's input (an automation). While it does,
// what a person types is held (or passed through in pass mode) and reported
// to that client, every other client's input is refused (law H3), and the
// session's row names the holder. The lease ends on release, when its client
// goes, when a person takes the session back, or when the session ends.

import "core:strings"
import proto "../session_wire"

// Client_Id: the client a request came from, opaque to headless. The
// embedder never hands the same id to two clients: a reused id lets a new
// client inherit the old one's lease (formal/headless/lease.py, mutant
// reuse_id).
Client_Id :: distinct u32

// NO_CLIENT: no client; never the id of one.
NO_CLIENT :: Client_Id(0)

// LEASE_HELD_RESERVE: held input's first allocation, made when a lease starts.
LEASE_HELD_RESERVE :: 4096

Lease :: struct {
	owner:    Client_Id, // NO_CLIENT = not leased
	pass:     bool,      // a person's input goes through (a handoff)
	name_buf: [proto.LEASE_OWNER_MAX]u8,
	name_len: int,
	held:     [dynamic]u8, // a person's input while the lease holds it (≤ proto.LEASE_HELD_MAX)
}

Lease_Error :: enum u8 {
	None,
	Bad_Name,  // the owner's name is empty or longer than proto.LEASE_OWNER_MAX
	Busy,      // another client holds the lease
	Not_Owner, // the client holds no lease on the session
}

// Lease_Notice: an event for the client that holds (or just lost) a lease.
// event.bytes points into the input it reports: send it before that changes.
Lease_Notice :: struct {
	to:    Client_Id,
	event: proto.Lease_Event,
}

lease_held :: proc(s: ^Session) -> bool {
	return s.lease.owner != NO_CLIENT
}

// lease_blocks: another client than from holds s's lease.
lease_blocks :: proc(s: ^Session, from: Client_Id) -> bool {
	return lease_held(s) && s.lease.owner != from
}

// lease_owner_name: the name the holder gave ("" = not leased).
lease_owner_name :: proc(s: ^Session) -> string {
	return string(s.lease.name_buf[:s.lease.name_len])
}

lease_passes :: proc(s: ^Session) -> bool {
	return lease_held(s) && s.lease.pass
}

lease_acquire :: proc(s: ^Session, from: Client_Id, name: string) -> Lease_Error {
	assert(from != NO_CLIENT)
	switch {
	case len(name) == 0 || len(name) > proto.LEASE_OWNER_MAX: return .Bad_Name
	case lease_held(s):                                       return .Busy
	}
	l := &s.lease
	l.owner, l.pass = from, false
	l.name_len = copy(l.name_buf[:], name)
	reserve(&l.held, LEASE_HELD_RESERVE)
	return .None
}

// lease_release ends from's lease; with flush, what a person typed while it
// held goes to the program, appended to to_pty in one run.
lease_release :: proc(s: ^Session, from: Client_Id, flush: bool, to_pty: ^[dynamic]u8) -> Lease_Error {
	if !lease_held(s) || s.lease.owner != from do return .Not_Owner
	if flush && !session_exited(s) do append(to_pty, ..s.lease.held[:])
	_lease_end(s)
	return .None
}

// lease_set_pass: from's lease holds a person's input (false) or passes it
// through (true).
lease_set_pass :: proc(s: ^Session, from: Client_Id, pass: bool) -> Lease_Error {
	if !lease_held(s) || s.lease.owner != from do return .Not_Owner
	s.lease.pass = pass
	return .None
}

// lease_human_input takes what a person typed into s: reported to the
// holder, and held (true: the caller must not deliver it) unless the lease
// passes it through. Held input past proto.LEASE_HELD_MAX is dropped.
lease_human_input :: proc(s: ^Session, typed: []u8) -> (held: bool, notice: Maybe(Lease_Notice)) {
	if !lease_held(s) do return false, nil
	l := &s.lease
	if !l.pass {
		room := max(0, proto.LEASE_HELD_MAX - len(l.held))
		append(&l.held, ..typed[:min(len(typed), room)])
	}
	notice = _lease_notice(s, {kind = .Human, interrupt = is_interrupt(typed), held = u32(len(l.held)), bytes = string(typed)})
	return !l.pass, notice
}

// lease_takeover: a person took s back in a window. What they typed while
// it was held is dropped: it was typed at another screen.
lease_takeover :: proc(s: ^Session) -> Maybe(Lease_Notice) {
	if !lease_held(s) do return nil
	n := _lease_notice(s, {kind = .Takeover})
	_lease_end(s)
	return n
}

// lease_session_ended: s's program exited, or s was removed.
lease_session_ended :: proc(s: ^Session, removed: bool) -> Maybe(Lease_Notice) {
	if !lease_held(s) do return nil
	n := _lease_notice(s, {kind = .Removed if removed else .Exited, exit_code = i32(session_exit_code(s))})
	_lease_end(s)
	return n
}

// lease_client_gone ends c's lease on s; true = it held one. Its held input
// is dropped: nobody is left to release it.
lease_client_gone :: proc(s: ^Session, c: Client_Id) -> bool {
	if !lease_held(s) || s.lease.owner != c do return false
	_lease_end(s)
	return true
}

// is_interrupt: ^C or Esc stops what runs.
is_interrupt :: proc(typed: []u8) -> bool {
	s := string(typed)
	switch {
	case strings.index_byte(s, 0x03) >= 0, s == "\x1b", strings.has_prefix(s, "\x1b[27;5;99~"):
		return true
	case strings.has_prefix(s, "\x1b[99;5u"), strings.has_prefix(s, "\x1b[27u"):
		return true
	}
	return false
}

// _lease_end frees held input (it lasts only as long as a lease) and keeps
// its allocator for the next one.
@(private = "file")
_lease_end :: proc(s: ^Session) {
	allocator := s.lease.held.allocator
	delete(s.lease.held)
	s.lease = {held = make([dynamic]u8, allocator)}
}

@(private = "file")
_lease_notice :: proc(s: ^Session, ev: proto.Lease_Event) -> Lease_Notice {
	e := ev
	e.id = s.term.session_id
	return {to = s.lease.owner, event = e}
}
