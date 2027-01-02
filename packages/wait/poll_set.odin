package wait

// Poll_Set: a fixed table of watches. A watch is a source with what it waits
// for now and who to tell, and may carry a deadline. Everything is allocated
// in init; a round allocates nothing. One thread owns a set: only poke (while
// the set is open) and wake_signal may come from elsewhere.

import "base:runtime"
import "core:time"

Poll_Set :: struct { // zero = closed
	_impl: rawptr,
}

// Watch names one watch; never 0. A watch that is gone makes its name stale,
// and every call with a stale name is a no-op.
Watch :: distinct u32

Watch_Proc :: #type proc(user: rawptr, ev: Event, reason: Ended_Reason)
Due_Proc :: #type proc(user: rawptr)

POLL_SET_MAX :: 4096 // capacity bound

@(private = "file")
_Slot :: struct {
	src:      Source,
	want:     Want,
	on_ready: Watch_Proc,
	user:     rawptr,
	due:      i64, // 0 = none; cleared before on_due runs
	on_due:   Due_Proc,
	gen:      u16,
	used:     bool,
}

@(private = "file")
_Ref :: struct {
	slot: int,
	gen:  u16,
}

@(private = "file")
_Set :: struct {
	driver:    ^Driver,
	state:     rawptr,
	tok:       Wake_Token,
	slots:     []_Slot, // [0] is never used, so a Watch is never 0
	top:       int,     // slots[top:] are all free
	items:     []Item,
	refs:      []_Ref, // refs[i] owns items[i] this round
	woken:     bool,
	allocator: runtime.Allocator,
}

@(private = "file")
_set :: proc "contextless" (set: ^Poll_Set) -> ^_Set {
	return (^_Set)(set._impl) if set != nil else nil
}

// init allocates all the set will need for capacity watches.
init :: proc(set: ^Poll_Set, capacity: int) -> Error {
	if set == nil || set._impl != nil || capacity < 1 || capacity > POLL_SET_MAX do return .Bad_Opts
	if _driver == nil do return .Unsupported
	state, tok, err := _driver.open(capacity, context.allocator)
	if err != .None do return err
	p := new(_Set)
	p^ = {driver = _driver, state = state, tok = tok, top = 1, allocator = context.allocator}
	p.slots = make([]_Slot, capacity + 1)
	p.items = make([]Item, capacity)
	p.refs = make([]_Ref, capacity)
	set._impl = p
	return .None
}

// destroy forgets every watch and frees the set; safe to call twice.
destroy :: proc(set: ^Poll_Set) {
	p := _set(set)
	if p == nil do return
	for &s in p.slots[:p.top] do if s.used do _free_slot(p, &s)
	context.allocator = p.allocator
	p.driver.close(p.state)
	delete(p.slots)
	delete(p.items)
	delete(p.refs)
	free(p)
	set^ = {}
}

// watch adds src. on_ready runs from wait() with Readable and Writable as
// want asks and, once the source ends, Ended with its reason: the watch is
// gone by then, so the callback may watch again. on_due runs once when due_ns
// (time.tick_now()._nsec; 0 = none) passes, also while the watch is paused,
// and leaves the watch in place; set_due sets the next one. At most one active
// watch per OS handle is allowed in a set.
watch :: proc(set: ^Poll_Set, src: Source, on_ready: Watch_Proc, user: rawptr, want := Want{.Readable}, due_ns: i64 = 0, on_due: Due_Proc = nil) -> (Watch, Error) {
	p := _set(set)
	if p == nil do return 0, .Closed
	if !source_valid(src) || on_ready == nil || (due_ns > 0 && on_due == nil) do return 0, .Bad_Opts
	arms := src._ops.arm != nil
	handle := source_os_handle(src)
	if arms != (src._ops.disarm != nil) || (arms == (handle != 0)) do return 0, .Bad_Opts
	if handle != 0 {
		for s in p.slots[:p.top] {
			if s.used && source_os_handle(s.src) == handle do return 0, .Bad_Opts
		}
	}
	for &s, i in p.slots[1:] {
		if s.used do continue
		s = {src = src, want = want, on_ready = on_ready, user = user, due = due_ns, on_due = on_due, gen = s.gen + 1, used = true}
		p.top = max(p.top, i + 2)
		return Watch(u32(s.gen) << 16 | u32(i + 1)), .None
	}
	return 0, .Busy
}

set_want :: proc(set: ^Poll_Set, id: Watch, want: Want) {
	if s := _slot(_set(set), id); s != nil do s.want = want
}

// set_due moves a watch's deadline (0 = none). Only a watch made with on_due
// has one.
set_due :: proc(set: ^Poll_Set, id: Watch, due_ns: i64) {
	if s := _slot(_set(set), id); s != nil && s.on_due != nil do s.due = due_ns
}

unwatch :: proc(set: ^Poll_Set, id: Watch) {
	p := _set(set)
	if s := _slot(p, id); s != nil do _free_slot(p, s)
}

// wait sleeps until an event, a wake, or the nearest deadline: due_ns
// (time.tick_now()._nsec; -1 = none) or that of a watch.
wait :: proc(set: ^Poll_Set, due_ns: i64) {
	if p := _set(set); p != nil do _round(p, due_ns)
}

// poke wakes wait() from another thread, while the set is open. Not for a
// signal handler, which could race with destroy: that uses wake_signal.
poke :: proc "contextless" (set: ^Poll_Set) {
	wake_signal(wake_token(set))
}

// wake_token: zero when the set is closed.
wake_token :: proc "contextless" (set: ^Poll_Set) -> Wake_Token {
	p := _set(set)
	return p.tok if p != nil else {}
}

// wake_signal wakes the set tok came from without touching the set itself;
// async-signal-safe, no-op for a zero token. Whoever keeps tok forgets it
// before the set is destroyed.
wake_signal :: proc "contextless" (tok: Wake_Token) {
	if tok != {} && _driver != nil do _driver.wake(tok)
}

// woken is true once after wakes; several may count as one. A source that
// arms itself wakes the same way, so it may be true without a poke.
woken :: proc(set: ^Poll_Set) -> bool {
	p := _set(set)
	if p == nil || !p.woken do return false
	p.woken = false
	return true
}

@(private = "file")
_slot :: proc(p: ^_Set, id: Watch) -> ^_Slot {
	i := int(id & 0xffff)
	if p == nil || i == 0 || i >= len(p.slots) do return nil
	s := &p.slots[i]
	return s if s.used && s.gen == u16(id >> 16) else nil
}

// _free_slot frees a slot and lowers top past the free tail.
@(private = "file")
_free_slot :: proc(p: ^_Set, s: ^_Slot) {
	if s.src._ops.disarm != nil do s.src._ops.disarm(s.src._raw)
	s^ = {gen = s.gen}
	for p.top > 1 && !p.slots[p.top - 1].used do p.top -= 1
}

@(private = "file")
_round :: proc(p: ^_Set, due_ns: i64) {
	n, due, ready := 0, due_ns, false
	for &s, i in p.slots[:p.top] {
		if !s.used do continue
		if s.due > 0 && (due < 0 || s.due < due) do due = s.due
		want := s.want - {.Ended}
		if want == {} do continue
		p.items[n], p.refs[n] = {src = s.src, want = want}, {i, s.gen}
		if _arm(p, &p.items[n]) do ready = true
		n += 1
	}
	items := p.items[:n]
	if p.driver.sleep(p.state, items, 0 if ready else _timeout_ms(due)) do p.woken = true
	if !ready do for &it in items do _arm(p, &it) // what happened during the sleep
	for it, i in items {
		s := &p.slots[p.refs[i].slot]
		if s.used && s.gen == p.refs[i].gen do _dispatch(p, s, it) // else gone during this round
	}
	_deadlines(p)
}

// _arm asks a source that arms itself what it has; true = something to report.
@(private = "file")
_arm :: proc(p: ^_Set, it: ^Item) -> bool {
	ops := it.src._ops
	if ops.arm == nil do return false
	err: Error
	it.ready, it.ended, err = ops.arm(it.src._raw, p.tok, it.want)
	if err != .None && it.ended == .None do it.ended = .Error
	return it.ready & it.want != {} || it.ended != .None
}

// _timeout_ms rounds up, so a wait never ends just before its deadline.
@(private = "file")
_timeout_ms :: proc(due: i64) -> i32 {
	if due < 0 do return -1
	rem := due - time.tick_now()._nsec
	if rem <= 0 do return 0
	if rem >= i64(max(i32)) * 1_000_000 do return max(i32)
	return i32((rem + 999_999) / 1_000_000)
}

// _dispatch: Readable while there is input, Writable while there is room,
// then Ended, with the slot already free.
@(private = "file")
_dispatch :: proc(p: ^_Set, s: ^_Slot, it: Item) {
	cb, user, gen := s.on_ready, s.user, s.gen
	ready := it.ready & it.want
	if .Readable in ready && it.ended != .Invalid do cb(user, .Readable, .None)
	if .Writable in ready && it.ended == .None && s.used && s.gen == gen do cb(user, .Writable, .None)
	if it.ended == .None || !s.used || s.gen != gen do return // unwatched (or replaced) in its callback
	_free_slot(p, s)
	cb(user, .Ended, it.ended)
}

@(private = "file")
_deadlines :: proc(p: ^_Set) {
	now := time.tick_now()._nsec
	for &s in p.slots[:p.top] {
		if !s.used || s.due <= 0 || s.due > now do continue
		s.due = 0
		s.on_due(s.user)
	}
}
