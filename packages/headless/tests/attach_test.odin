package headless_tests

// Attaches: the attach that is not observing and was active last leads, so
// the session takes its size (the holder hears a Resize_Req); a raw-stream
// attach gets the program's bytes as they came; a state-sync attach gets a
// frame once the screen moved on, not again until it moves; an observer
// never types.

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:testing"
import ss "../../state_sync"
import wire "../../state_sync/wire"
import hl ".."

@(private = "file")
AID :: 4

@(private = "file")
SYNC_CAPS :: ss.Caps{.State_Sync, .Semantic_Input}

@(private = "file")
_kit :: proc(t: ^testing.T) -> ^hl.Engine {
	e := new(hl.Engine)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	testing.expect(t, hl.engine_add(e, AID, {cols = 40, rows = 10}, {}, {}, 0) != nil)
	return e
}

@(private = "file")
_done :: proc(e: ^hl.Engine) {
	hl.engine_destroy(e)
	free(e)
	free_all(context.temp_allocator)
}

@(private = "file")
_outs :: proc(e: ^hl.Engine, to_pty: ^[dynamic]u8 = nil) -> []hl.Output {
	d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator), notices = make([dynamic]hl.Notice, context.temp_allocator), states = make([dynamic]hl.Output, context.temp_allocator)}
	drain(e, to_pty, &d)
	return d.states[:]
}

@(test)
test_the_last_active_viewer_leads_the_size :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	a := hl.engine_attach(e, AID, {caps = SYNC_CAPS, size = {cols = 80, rows = 24}}, 1)
	b := hl.engine_attach(e, AID, {caps = SYNC_CAPS, size = {cols = 100, rows = 30}}, 2)
	o := hl.engine_attach(e, AID, {caps = SYNC_CAPS, observe = true, size = {cols = 50, rows = 5}}, 3)
	testing.expect(t, a != hl.NO_ATTACH && b != hl.NO_ATTACH && o != hl.NO_ATTACH)
	s := hl.engine_session(e, AID)
	testing.expect_value(t, s.term.cols, 100) // b was active last; the observer never leads
	_ = _outs(e)

	hl.engine_attach_input(e, a, hl.Viewer_Input{input = ss.Raw_Input{bytes = transmute([]u8)string("x")}}, 4)
	testing.expect_value(t, s.term.cols, 80)
	resized := false
	for x in _outs(e) do if r, is := x.(hl.Resize_Req); is && r.size.cols == 80 do resized = true
	testing.expect(t, resized, "the holder is told the leader's size")

	hl.engine_detach(e, a)
	testing.expect_value(t, s.term.cols, 100)
}

@(test)
test_an_observer_never_types :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	o := hl.engine_attach(e, AID, {caps = SYNC_CAPS, observe = true, size = {cols = 40, rows = 10}}, 1)
	to_pty := make([dynamic]u8, context.temp_allocator)
	_ = _outs(e, &to_pty)
	hl.engine_attach_input(e, o, hl.Viewer_Input{input = ss.Raw_Input{bytes = transmute([]u8)string("rm -rf\r")}}, 2)
	_ = _outs(e, &to_pty)
	testing.expect_value(t, len(to_pty), 0)
}

@(test)
test_a_raw_attach_gets_the_bytes_as_they_came :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	r := hl.engine_attach(e, AID, {caps = {.Raw_Stream}, size = {cols = 40, rows = 10}}, 1)
	_ = _outs(e)
	_ = hl.engine_pty_data(e, AID, transmute([]u8)string("hello\x1b[31m!"), 2)
	got: []u8
	for x in _outs(e) do if raw, is := x.(hl.Raw); is && raw.attach == r do got = raw.bytes
	testing.expect_value(t, string(got), "hello\x1b[31m!")
}

@(test)
test_a_frame_follows_a_change_and_only_a_change :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	v := hl.engine_attach(e, AID, {caps = SYNC_CAPS, size = {cols = 40, rows = 10}}, 1)
	frames :: proc(e: ^hl.Engine, v: hl.Attach_Id) -> (n: int) {
		hl.engine_frames(e)
		for x in _outs(e) do if f, is := x.(hl.Frame); is && f.attach == v && len(f.bytes) > 0 do n += 1
		return
	}
	testing.expect_value(t, frames(e, v), 1) // the first frame, a new epoch
	testing.expect_value(t, frames(e, v), 0) // nothing moved
	_ = hl.engine_pty_data(e, AID, transmute([]u8)string("moved"), 2)
	_ = _outs(e)
	testing.expect_value(t, frames(e, v), 1)
	testing.expect_value(t, frames(e, v), 0)
}

@(test)
test_stalled_viewer_events_are_bounded_and_dropped_counted :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	v := hl.engine_attach(e, AID, {caps = SYNC_CAPS, size = {cols = 40, rows = 10}}, 1)
	testing.expect(t, v != hl.NO_ATTACH)
	_ = _outs(e)

	// Send 500 notifications one per engine_pty_data call (so vt's outbox never
	// overflows on its own; only the stalled viewer's a.events would grow).
	TOTAL :: 500
	for i in 0 ..< TOTAL {
		msg := fmt.tprintf("\x1b]9;n-%d\x07", i)
		_ = hl.engine_pty_data(e, AID, transmute([]u8)msg, i64(i + 2))
		_ = _outs(e)
	}
	_, a := hl.engine_attach_of(e, v)
	testing.expect(t, a != nil)
	if a == nil do return
	testing.expect_value(t, len(a.events), hl.ATTACH_EVENTS_MAX)
	testing.expect_value(t, a.events_dropped, u32(TOTAL - hl.ATTACH_EVENTS_MAX))

	// When the viewer finally takes a frame, it receives the kept events + one Dropped_Event.
	hl.engine_frames(e)
	got_notifs := 0
	got_dropped := 0
	for x in _outs(e) {
		f, is := x.(hl.Frame)
		if !is || f.attach != v do continue
		stream := make([dynamic]u8, context.temp_allocator)
		msg := make([dynamic]u8, context.temp_allocator)
		append(&stream, ..f.bytes)
		if !testing.expect_value(t, wire.take_message(&stream, &msg), wire.Take_Result.Message) do return
		dec: ss.Frame
		if !testing.expect(t, wire.decode_frame(msg[:], &dec, context.temp_allocator), "decode frame") do return
		for ev in dec.events {
			#partial switch ev_t in ev {
			case ss.Notify_Event:  got_notifs += 1
			case ss.Dropped_Event: got_dropped += int(ev_t.count)
			}
		}
	}
	testing.expect_value(t, got_notifs, hl.ATTACH_EVENTS_MAX)
	testing.expect_value(t, got_dropped, TOTAL - hl.ATTACH_EVENTS_MAX)
	testing.expect_value(t, got_notifs + got_dropped, TOTAL)
	testing.expect_value(t, len(a.events), 0)
	testing.expect_value(t, a.events_dropped, u32(0))
}

@(test)
test_stalled_viewer_clipboard_events_bounded_by_bytes :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	v := hl.engine_attach(e, AID, {caps = SYNC_CAPS, size = {cols = 40, rows = 10}}, 1)
	testing.expect(t, v != hl.NO_ATTACH)
	_ = _outs(e)

	// 10 clipboard writes of 512 KiB each = 5 MiB > ATTACH_EVENTS_BYTES_MAX (2 MiB).
	payload_raw := strings.repeat("A", 512 * 1024, context.temp_allocator)
	encoded := base64.encode(transmute([]u8)payload_raw, allocator = context.temp_allocator)
	osc := fmt.tprintf("\x1b]52;c;%s\x07", encoded)
	COUNT :: 10
	for i in 0 ..< COUNT {
		_ = hl.engine_pty_data(e, AID, transmute([]u8)osc, i64(i + 2))
		_ = _outs(e)
	}
	_, a := hl.engine_attach_of(e, v)
	testing.expect(t, a != nil)
	if a == nil do return
	testing.expect(t, a.events_bytes <= hl.ATTACH_EVENTS_BYTES_MAX, "byte budget enforced")
	testing.expect(t, len(a.events) < COUNT, "excess clipboard writes dropped")
	testing.expect_value(t, len(a.events) + int(a.events_dropped), COUNT)
}
