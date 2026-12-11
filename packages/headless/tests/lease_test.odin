package headless_tests

// H3 (Term core Spec v0, tab headless): while a client holds a session's
// lease, every other client's send is Busy, and the lease always ends when
// its holder goes. A small model check: every sequence of up to LEASE_DEPTH
// steps (lease, release with and without flush, pass mode, send, gone, a
// person typing, a takeover, the program ending) by two clients is run
// against hl and checked step by step against a reference model. A client
// that went never acts again (the embedder never reuses an id).

import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
LEASE_DEPTH :: 5

@(private = "file")
LEASE_CLIENTS :: 2

@(private = "file")
LEASE_NAME :: "h3"

@(private = "file")
TYPED :: "ab"

@(private = "file")
SENT :: "s"

@(private = "file")
Op_Kind :: enum u8 { Acquire, Release, Release_Flush, Pass, Send, Gone, Human, Takeover, Exit }

// Ops by a client, then ops by nobody in particular.
@(private = "file")
CLIENT_OPS :: bit_set[Op_Kind]{.Acquire, .Release, .Release_Flush, .Pass, .Send, .Gone}

@(private = "file")
Op :: struct {
	kind: Op_Kind,
	who:  hl.Client_Id,
}

// Ref: the reference model, and what of the session the model restores
// between branches.
@(private = "file")
Ref :: struct {
	owner:  hl.Client_Id,
	pass:   bool,
	held:   int, // bytes of a person's input held
	exited: bool,
	gone:   bit_set[1 ..= LEASE_CLIENTS],
}

@(private = "file")
Checker :: struct {
	t:      ^testing.T,
	s:      ^hl.Session,
	path:   [LEASE_DEPTH]Op,
	to_pty: [dynamic]u8,
	runs:   int,
	failed: bool,
}

@(test)
test_H3_lease_holds_input_until_its_holder_goes :: proc(t: ^testing.T) {
	s := new(hl.Session)
	defer free(s)
	hl.session_init(s, {cols = 40, rows = 6}, 1, {}, {}, context.allocator)
	defer hl.session_destroy(s)
	k := Checker{t = t, s = s, to_pty = make([dynamic]u8)}
	defer delete(k.to_pty)
	_explore(&k, {}, 0)
	testing.expectf(t, k.runs > 0, "explored %d sequences", k.runs)
}

@(private = "file")
_explore :: proc(k: ^Checker, ref: Ref, depth: int) {
	if k.failed do return
	if depth == LEASE_DEPTH {
		k.runs += 1
		return
	}
	for kind in Op_Kind {
		if kind in CLIENT_OPS {
			for who in 1 ..= LEASE_CLIENTS {
				if who in ref.gone do continue
				_branch(k, ref, depth, {kind, hl.Client_Id(who)})
			}
		} else {
			_branch(k, ref, depth, {kind, hl.NO_CLIENT})
		}
	}
}

@(private = "file")
_branch :: proc(k: ^Checker, ref: Ref, depth: int, op: Op) {
	if k.failed do return
	_restore(k.s, ref)
	k.path[depth] = op
	next, ok := _step(k, ref, op)
	if !ok {
		k.failed = true
		testing.expectf(k.t, false, "H3 broken after %v", k.path[:depth + 1])
		return
	}
	_explore(k, next, depth + 1)
}

// _step applies op to the session and the model; false = they disagree.
@(private = "file")
_step :: proc(k: ^Checker, ref: Ref, op: Op) -> (next: Ref, ok: bool) {
	s := k.s
	next = ref
	leased := ref.owner != hl.NO_CLIENT
	clear(&k.to_pty)
	switch op.kind {
	case .Acquire:
		want := hl.Lease_Error.Busy if leased else .None
		if hl.lease_acquire(s, op.who, LEASE_NAME) != want do return
		if !leased do next.owner, next.pass, next.held = op.who, false, 0
	case .Release, .Release_Flush:
		flush := op.kind == .Release_Flush
		mine := leased && ref.owner == op.who
		want := hl.Lease_Error.None if mine else .Not_Owner
		if hl.lease_release(s, op.who, flush, &k.to_pty) != want do return
		flushed := ref.held if mine && flush && !ref.exited else 0
		if len(k.to_pty) != flushed do return
		if mine do next.owner, next.pass, next.held = hl.NO_CLIENT, false, 0
	case .Pass:
		mine := leased && ref.owner == op.who
		if hl.lease_set_pass(s, op.who, true) != (hl.Lease_Error.None if mine else .Not_Owner) do return
		if mine do next.pass = true
	case .Send:
		// H3: while another client holds the lease, a send is Busy.
		want := hl.Send_Error.None
		switch {
		case ref.exited:                    want = .Exited
		case leased && ref.owner != op.who: want = .Busy
		}
		if hl.send(s, op.who, transmute([]u8)string(SENT), &k.to_pty) != want do return
		if len(k.to_pty) != (len(SENT) if want == .None else 0) do return
	case .Gone:
		// H3: the lease ends when its holder goes, and only then.
		ended := hl.lease_client_gone(s, op.who)
		if ended != (leased && ref.owner == op.who) do return
		if ended do next.owner, next.pass, next.held = hl.NO_CLIENT, false, 0
		next.gone += {int(op.who)}
	case .Human:
		held, notice := hl.lease_human_input(s, transmute([]u8)string(TYPED))
		if held != (leased && !ref.pass) do return
		n, has := notice.?
		if has != leased || (has && (n.to != ref.owner || n.event.kind != .Human)) do return
		if held do next.held = min(ref.held + len(TYPED), proto.LEASE_HELD_MAX)
	case .Takeover:
		n, has := hl.lease_takeover(s).?
		if has != leased || (has && (n.to != ref.owner || n.event.kind != .Takeover)) do return
		next.owner, next.pass, next.held = hl.NO_CLIENT, false, 0
	case .Exit:
		if ref.exited do return next, true
		s.exit = proto.Exit_Msg{}
		n, has := hl.lease_session_ended(s, false).?
		if has != leased || (has && (n.to != ref.owner || n.event.kind != .Exited)) do return
		next.owner, next.pass, next.held, next.exited = hl.NO_CLIENT, false, 0, true
	}
	return next, _agrees(s, next)
}

// _agrees: the session's lease is the model's.
@(private = "file")
_agrees :: proc(s: ^hl.Session, ref: Ref) -> bool {
	leased := ref.owner != hl.NO_CLIENT
	switch {
	case hl.lease_held(s) != leased:                                    return false
	case leased && hl.lease_owner_name(s) != LEASE_NAME:                return false
	case !leased && hl.lease_owner_name(s) != "":                       return false
	case hl.lease_passes(s) != (leased && ref.pass):                    return false
	case len(s.lease.held) != ref.held:                                 return false
	case hl.session_exited(s) != ref.exited:                            return false
	}
	for c in 1 ..= LEASE_CLIENTS {
		// H3 from every client's side: blocked exactly when another holds it.
		if hl.lease_blocks(s, hl.Client_Id(c)) != (leased && ref.owner != hl.Client_Id(c)) do return false
	}
	return true
}

// _restore writes ref's lease and exit into the session's fields, without
// the code under test: the model explores from one session instead of
// building one per sequence.
@(private = "file")
_restore :: proc(s: ^hl.Session, ref: Ref) {
	l := &s.lease
	l.owner, l.pass = ref.owner, ref.pass
	l.name_len = copy(l.name_buf[:], LEASE_NAME) if ref.owner != hl.NO_CLIENT else 0
	clear(&l.held)
	for _ in 0 ..< ref.held / len(TYPED) do append(&l.held, ..transmute([]u8)string(TYPED))
	s.exit = proto.Exit_Msg{} if ref.exited else nil
}
