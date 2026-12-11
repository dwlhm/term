package headless_tests

// H3 (Term core Spec v0, tab headless): while a client holds a session's
// lease, every other client's send is Busy, and the lease always ends when
// its holder goes. A small model check: every sequence of up to LEASE_DEPTH
// steps (lease, release with and without flush, pass mode, send, gone, a
// person typing, a takeover, the program ending) by two clients is run
// through an hl.Engine, as an embedder drives it, and checked step by step
// against a reference model. A client that went never acts again (the
// embedder never reuses an id).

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
	e:      ^hl.Engine,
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
	e := new(hl.Engine)
	defer free(e)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	defer hl.engine_destroy(e)
	k := Checker{t = t, e = e, s = s, to_pty = make([dynamic]u8)}
	defer delete(k.to_pty)
	defer free_all(context.temp_allocator)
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
	s, e := k.s, k.e
	next = ref
	leased := ref.owner != hl.NO_CLIENT
	mine := leased && ref.owner == op.who
	clear(&k.to_pty)
	switch op.kind {
	case .Acquire:
		want: Maybe(proto.Fail_Code)
		switch {
		case ref.exited: want = .Exited
		case leased:     want = .Busy
		}
		if _code_of(ask(e, s, op.who, proto.Lease_Request{id = ID, owner = LEASE_NAME}, &k.to_pty)) != want do return
		if want == nil do next.owner, next.pass, next.held = op.who, false, 0
	case .Release, .Release_Flush:
		flush := op.kind == .Release_Flush
		want := _not_owner(mine)
		if _code_of(ask(e, s, op.who, hl.Lease_Release_Request{id = ID, on = flush}, &k.to_pty)) != want do return
		flushed := ref.held if mine && flush && !ref.exited else 0
		if len(k.to_pty) != flushed do return
		if mine do next.owner, next.pass, next.held = hl.NO_CLIENT, false, 0
	case .Pass:
		if _code_of(ask(e, s, op.who, hl.Lease_Mode_Request{id = ID, on = true}, &k.to_pty)) != _not_owner(mine) do return
		if mine do next.pass = true
	case .Send:
		// H3: while another client holds the lease, a send is Busy.
		want: Maybe(proto.Fail_Code)
		switch {
		case ref.exited:          want = .Exited
		case leased && !mine:     want = .Busy
		}
		if _code_of(ask(e, s, op.who, proto.Send_Request{id = ID, bytes = transmute([]u8)string(SENT)}, &k.to_pty)) != want do return
		if len(k.to_pty) != (len(SENT) if want == nil else 0) do return
	case .Gone:
		// H3: the lease ends when its holder goes, and only then.
		ended := hl.lease_client_gone(s, op.who)
		hl.engine_client_gone(e, op.who)
		if ended != mine do return
		if ended do next.owner, next.pass, next.held = hl.NO_CLIENT, false, 0
		next.gone += {int(op.who)}
	case .Human:
		held := hl.engine_human_input(e, s, transmute([]u8)string(TYPED))
		if held != (leased && !ref.pass) do return
		if !_noticed(k, ref, .Human) do return
		if held do next.held = min(ref.held + len(TYPED), proto.LEASE_HELD_MAX)
	case .Takeover:
		if hl.engine_takeover(e, s) != leased || !_noticed(k, ref, .Takeover) do return
		next.owner, next.pass, next.held = hl.NO_CLIENT, false, 0
	case .Exit:
		if ref.exited do return next, true
		s.exit = proto.Exit_Msg{}
		if hl.engine_exited(e, s) != leased || !_noticed(k, ref, .Exited) do return
		next.owner, next.pass, next.held, next.exited = hl.NO_CLIENT, false, 0, true
	}
	return next, _agrees(s, next)
}

@(private = "file")
ID :: 1

// _not_owner: what a lease request by a client that does not hold it gets.
@(private = "file")
_not_owner :: proc(mine: bool) -> Maybe(proto.Fail_Code) {
	if mine do return nil
	return .Not_Found
}

// _code_of: the fail code of an answer, nil when it succeeded.
@(private = "file")
_code_of :: proc(r: Maybe(hl.Result)) -> Maybe(proto.Fail_Code) {
	f, refused := failed(r).?
	if !refused do return nil
	return f.code
}

// _noticed: the step told the lease holder exactly one kind event (none
// when nothing was leased).
@(private = "file")
_noticed :: proc(k: ^Checker, ref: Ref, kind: proto.Lease_Event_Kind) -> bool {
	d := Drained{notices = make([dynamic]hl.Notice, context.temp_allocator), answers = make([dynamic]hl.Answer, context.temp_allocator)}
	drain(k.e, nil, &d)
	if ref.owner == hl.NO_CLIENT do return len(d.notices) == 0
	return len(d.notices) == 1 && d.notices[0].to == ref.owner && d.notices[0].event.kind == kind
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
