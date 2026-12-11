package headless_tests

// H4 (Term core Spec v0, tab headless): a wait ends with its condition when
// that held at some time before its deadline, else with Timeout once the
// deadline is reached, whatever times the embedder steps at. With a fake
// clock and scripted output, every timeline of up to two outputs (and an
// exit, for WATCH) is run under every schedule of up to two extra ticks, and
// under the schedule the waits ask for (waits_next_due). Each run must give
// the reference answer, at the first step at or after the instant it is due
// (formal/headless/wait.py checks the same rule as a model).

import "core:testing"
import proto "../../session_wire"
import terminal "../../vt"
import hl ".."

@(private = "file")
HORIZON :: 6 // outputs, exits and deadlines fall in 1 ..= HORIZON

@(private = "file")
QUIET_MAX :: 2

// LATE: a step after everything: a schedule's last tick.
@(private = "file")
LATE :: i64(HORIZON + QUIET_MAX + 2)

@(private = "file")
EXTRA_TICKS_MAX :: 2

@(private = "file")
OUTPUTS_MAX :: 2

@(private = "file")
PRINTED :: "x"

@(private = "file")
COMMAND_STARTS :: "\x1b]133;C\x07"

@(private = "file")
NO_TIME :: i64(-1)

@(private = "file")
Kind :: enum u8 { Settle, Watch }

@(private = "file")
Timeline :: struct {
	kind:    Kind,
	quiet:   i64,
	due:     i64,
	outputs: [OUTPUTS_MAX]i64, // NO_TIME = none; ascending
	exit:    i64,              // NO_TIME = none
}

@(private = "file")
Outcome :: struct {
	result: hl.Result,
	at:     i64, // the step it was answered at
}

@(test)
test_H4_waits_end_on_time_under_every_schedule :: proc(t: ^testing.T) {
	runs := 0
	for kind in Kind {
		for quiet in 0 ..= (QUIET_MAX if kind == .Settle else 0) {
			for due in i64(1) ..= HORIZON {
				for o0 in NO_TIME ..= HORIZON {
					if o0 == 0 do continue
					for o1 in NO_TIME ..= HORIZON {
						if o1 == 0 || (o1 != NO_TIME && (o0 == NO_TIME || o1 <= o0)) do continue
						for exit in NO_TIME ..= (HORIZON if kind == .Watch else NO_TIME) {
							if exit == 0 do continue
							tl := Timeline{kind, i64(quiet), due, {o0, o1}, exit}
							if !_check_timeline(t, tl, &runs) do return
						}
					}
				}
			}
		}
	}
	testing.expectf(t, runs > 0, "ran %d schedules", runs)
}

// _check_timeline runs tl under every schedule; false = one disagreed.
@(private = "file")
_check_timeline :: proc(t: ^testing.T, tl: Timeline, runs: ^int) -> bool {
	want := _reference(tl)
	last := i64(HORIZON + QUIET_MAX + 1)
	for a in NO_TIME ..= last {
		for b in NO_TIME ..= last {
			if (a == NO_TIME && b != NO_TIME) || (b != NO_TIME && b <= a) do continue
			got := _run(tl, {a, b}, false)
			runs^ += 1
			if !_same(got, want, tl, {a, b}) {
				testing.expectf(t, false, "%v ticks %v %v: got %v, want %v", tl, a, b, got, want)
				return false
			}
		}
	}
	got := _run(tl, {NO_TIME, NO_TIME}, true)
	runs^ += 1
	if !_same(got, want, tl, {NO_TIME, NO_TIME}, exact = true) {
		testing.expectf(t, false, "%v on the waits' own schedule: got %v, want %v", tl, got, want)
		return false
	}
	return true
}

// _reference: how tl's wait ends, and the instant that is due (law H4).
@(private = "file")
_reference :: proc(tl: Timeline) -> Outcome {
	met, gen := NO_TIME, u64(0)
	switch tl.kind {
	case .Settle:
		// The first instant the screen moved and then stayed quiet for quiet:
		// judged before that instant's output, unless quiet is 0.
		for o, i in tl.outputs {
			if o == NO_TIME do continue
			at := o + tl.quiet
			next := tl.outputs[i + 1] if i + 1 < OUTPUTS_MAX else NO_TIME
			if tl.quiet > 0 && next != NO_TIME && next < at do continue
			met, gen = at, u64(i + 1)
			break
		}
		if met != NO_TIME && met < tl.due {
			return {proto.Settle_Result{id = SESSION_ID, gen = gen}, met}
		}
	case .Watch:
		edge := tl.outputs[0]
		switch {
		case edge != NO_TIME && edge < tl.due && (tl.exit == NO_TIME || edge <= tl.exit):
			return {proto.Watch_Result{id = SESSION_ID, event = .Executing}, edge}
		case tl.exit != NO_TIME && tl.exit < tl.due:
			return {proto.Watch_Result{id = SESSION_ID, event = .Exit}, tl.exit}
		}
	}
	return {hl.Fail{code = .Timeout}, tl.due}
}

@(private = "file")
SESSION_ID :: 1

@(private = "file")
TICKET :: hl.Ticket(1)

// _run steps a fresh session and wait through tl: at each step the waits
// that are due first, then that instant's output or exit (the embedder's
// side of law H4). own: step only at inputs and when waits_next_due says.
@(private = "file")
_run :: proc(tl: Timeline, ticks: [EXTRA_TICKS_MAX]i64, own: bool) -> Outcome {
	s := new(hl.Session)
	defer free(s)
	hl.session_init(s, {cols = 10, rows = 2}, SESSION_ID, {}, {}, context.allocator)
	defer hl.session_destroy(s)
	w := new(hl.Waits)
	defer free(w)
	out := make([dynamic]hl.Answer, context.temp_allocator)
	defer free_all(context.temp_allocator)

	switch tl.kind {
	case .Settle: _ = hl.wait_settle(w, s, TICKET, 1, {since = 0, quiet_ns = tl.quiet}, tl.due, 0, false, &out)
	case .Watch:  _ = hl.wait_watch(w, s, TICKET, 1, {events = {.Executing}}, false, 0, tl.due, 0, &out)
	}
	now := i64(0)
	for len(out) == 0 {
		next := _next_input(tl, now)
		if own {
			if due := hl.waits_next_due(w, s, false); due >= 0 && (next == NO_TIME || due < next) do next = due
		} else {
			for tk in ticks do if tk > now && (next == NO_TIME || tk < next) do next = tk
			if next == NO_TIME do next = LATE // one late tick
		}
		if next == NO_TIME || next <= now do break
		now = next
		hl.waits_due(w, s, now, false, &out)
		if len(out) > 0 do break
		if _output_at(tl, now) {
			terminal.terminal_feed_string(&s.term, COMMAND_STARTS if tl.kind == .Watch else PRINTED)
			hl.waits_output(w, s, hl.session_printed(s, now), now, false, &out)
		}
		if len(out) == 0 && tl.exit == now {
			s.exit = proto.Exit_Msg{}
			hl.waits_exited(w, s, &out)
		}
	}
	if len(out) == 0 do return {hl.Fail{}, NO_TIME}
	return {out[0].result, now}
}

@(private = "file")
_next_input :: proc(tl: Timeline, now: i64) -> i64 {
	next := NO_TIME
	for o in tl.outputs do if o > now && (next == NO_TIME || o < next) do next = o
	if tl.exit > now && (next == NO_TIME || tl.exit < next) do next = tl.exit
	return next
}

@(private = "file")
_output_at :: proc(tl: Timeline, now: i64) -> bool {
	for o in tl.outputs do if o == now do return true
	return false
}

// _same: the same answer, given at the first step at or after the instant
// it is due (exact: at that instant).
@(private = "file")
_same :: proc(got, want: Outcome, tl: Timeline, ticks: [EXTRA_TICKS_MAX]i64, exact := false) -> bool {
	if !_same_result(got.result, want.result) do return false
	if exact do return got.at == want.at
	first := LATE
	for o in tl.outputs do if o >= want.at && o < first do first = o
	if tl.exit >= want.at && tl.exit < first do first = tl.exit
	for tk in ticks do if tk >= want.at && tk < first do first = tk
	return got.at == first
}

@(private = "file")
_same_result :: proc(a, b: hl.Result) -> bool {
	#partial switch x in a {
	case proto.Settle_Result:
		y, ok := b.(proto.Settle_Result)
		return ok && x.gen == y.gen && x.exited == y.exited
	case proto.Watch_Result:
		y, ok := b.(proto.Watch_Result)
		return ok && x.event == y.event
	case hl.Fail:
		y, ok := b.(hl.Fail)
		return ok && x.code == y.code
	}
	return false
}
