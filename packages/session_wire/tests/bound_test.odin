package session_wire_tests

// Bounds a decoded or derived value must keep before it is stored or
// allocated: a contract never names more targets than a keep holds, and a
// count read off the wire never allocates more than the rest of the payload
// could carry.

import "core:mem"
import "core:testing"
import proto ".."
import codec "../../ipc/codec"

@(private = "file")
_observe_only :: proc(targets, owned: []proto.Session_Target) -> proto.Contract {
	exp := proto.Expiry_Field{use_limit = .Unlimited}
	return {
		spawn   = {omitted = true},
		observe = {rule = {sessions = {own = true, targets = targets, owned_targets = owned}, expiry = exp}},
		act     = {omitted = true},
		kill    = {omitted = true},
		shape   = {omitted = true},
	}
}

@(test)
test_keep_refuses_an_intersection_longer_than_it_holds :: proc(t: ^testing.T) {
	a_t, a_o, b_t, b_o: [proto.NARROW_MAX_SESSIONS]proto.Session_Target
	for i in 0 ..< proto.NARROW_MAX_SESSIONS {
		a_t[i] = {id = u32(1 + i)}
		a_o[i] = {id = u32(65 + i)}
		b_t[i] = {id = u32(129 + i)}
		b_o[i] = {id = u32(193 + i)}
	}
	// each side is what a decoder accepts (every list ≤ NARROW_MAX_SESSIONS);
	// their intersection unions the owned lists of both
	both := proto.contract_intersect(_observe_only(a_t[:], a_o[:]), _observe_only(b_t[:], b_o[:]), .Remote, context.temp_allocator)
	testing.expect(t, len(both.observe.rule.sessions.owned_targets) > proto.NARROW_MAX_SESSIONS, "the intersection is longer than a keep holds")

	k := new(proto.Contract_Keep)
	defer free(k)
	_, ok := proto.contract_keep(k, both)
	testing.expect(t, !ok, "a keep refuses a list it cannot hold")
	testing.expect_value(t, k.used, 0)

	kept, fits := proto.contract_keep(k, _observe_only(a_t[:], a_o[:]))
	testing.expect(t, fits, "a full list still fits")
	testing.expect_value(t, len(kept.observe.rule.sessions.owned_targets), proto.NARROW_MAX_SESSIONS)
}

// _hostile_count: a payload of `prefix` then a count with nothing behind it.
@(private = "file")
_hostile_count :: proc(buf: []u8, prefix: []u8, n: u32) -> []u8 {
	w := codec.wire_writer(buf)
	for b in prefix do codec.ww_u8(&w, b)
	codec.ww_u32(&w, n)
	return codec.wire_bytes_written(&w)
}

@(private = "file")
_expect_no_allocation :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, what: string) {
	testing.expectf(t, track.total_memory_allocated < 4096, "%s allocated %d bytes for a count its payload cannot carry", what, track.total_memory_allocated)
}

@(test)
test_history_list_result_refuses_a_count_its_payload_cannot_carry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	buf: [16]u8
	r := codec.wire_reader(_hostile_count(buf[:], nil, 1 << 20))
	m := proto.dec_history_list_result(&r, mem.tracking_allocator(&track))
	testing.expect(t, !r.ok, "a count of 2^20 metas in 4 bytes is malformed")
	testing.expect_value(t, len(m.items), 0)
	_expect_no_allocation(t, &track, "dec_history_list_result")
}

@(test)
test_history_block_result_refuses_a_count_its_payload_cannot_carry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	buf: [256]u8
	w := codec.wire_writer(buf[:])
	proto.enc_history_meta(&w, {id = 1, command = "ls"})
	codec.ww_u32(&w, 10) // total_lines
	codec.ww_u32(&w, 0)  // from_line
	codec.ww_u32(&w, 1 << 20)
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	m := proto.dec_history_block_result(&r, mem.tracking_allocator(&track))
	testing.expect(t, !r.ok, "a count of 2^20 lines with no bytes behind it is malformed")
	testing.expect_value(t, len(m.lines), 0)
	_expect_no_allocation(t, &track, "dec_history_block_result")
}

@(test)
test_block_event_refuses_a_count_its_payload_cannot_carry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	buf: [256]u8
	w := codec.wire_writer(buf[:])
	proto.enc_block_event_header(&w, {session_id = 1, block_id = 2, kind = .Complete, command = "ls"}, 1 << 20)
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	m := proto.dec_block_event(&r, mem.tracking_allocator(&track))
	testing.expect(t, !r.ok, "a count of 2^20 lines with no bytes behind it is malformed")
	testing.expect_value(t, len(m.lines), 0)
	_expect_no_allocation(t, &track, "dec_block_event")
}

// W2 found it: a count under CLIENT_MAX_ATTACHES with no attaches behind it
// allocated them all.
@(test)
test_client_row_refuses_a_count_its_payload_cannot_carry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	buf: [64]u8
	w := codec.wire_writer(buf[:])
	proto.enc_client_row(&w, {id = 1, role = .Cli, principal = "p"})
	row := codec.wire_bytes_written(&w)
	// the u32 count of attaches (none), before the remote flag
	row[len(row) - size_of(bool) - size_of(u32)] = proto.CLIENT_MAX_ATTACHES
	r := codec.wire_reader(row)
	m := proto.dec_client_row(&r, mem.tracking_allocator(&track))
	testing.expect(t, !r.ok, "a count of CLIENT_MAX_ATTACHES with no attaches behind it is malformed")
	testing.expect_value(t, len(m.attaches), 0)
	testing.expect_value(t, track.total_memory_allocated, 0)
}

// A watch names only events there are: a byte with other bits set asks for an
// answer that never comes. (No event at all is the engine's to refuse, with
// its own reason: hl.engine_request, "a watch needs an event".)
@(test)
test_watch_request_refuses_unknown_events :: proc(t: ^testing.T) {
	for bits, i in ([]u8{0x80, 0x20, 0x21, 0x40}) {
		buf: [32]u8
		w := codec.wire_writer(buf[:])
		codec.ww_u32(&w, 7)
		codec.ww_u8(&w, bits)
		codec.ww_u32(&w, 1000)
		codec.ww_bool(&w, false)
		codec.ww_u32(&w, 0)
		r := codec.wire_reader(codec.wire_bytes_written(&w))
		_ = proto.dec_watch_req(&r)
		testing.expectf(t, !r.ok, "events byte %d (0x%02x) is refused", i, bits)
	}
	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_watch_req(&w, {id = 7, events = {.Prompt, .Exit}, timeout_ms = 1000})
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	m := proto.dec_watch_req(&r)
	testing.expect(t, r.ok && m.events == {.Prompt, .Exit}, "known events decode")
	w = codec.wire_writer(buf[:])
	proto.enc_watch_req(&w, {id = 7, events = proto.WATCH_EVENTS, timeout_ms = 1000})
	r = codec.wire_reader(codec.wire_bytes_written(&w))
	m = proto.dec_watch_req(&r)
	testing.expect(t, r.ok && m.events == proto.WATCH_EVENTS, "every event there is decodes (0.18.0: blocked, idle)")
}

// After the model version a CREATE holds a contract and a principal or
// nothing (0.19.0 removed the notify id that followed it; 0.21.0 added the
// confinement): other bytes there are refused, never read as something else.
@(test)
test_create_after_the_model_is_a_confinement_or_nothing :: proc(t: ^testing.T) {
	buf: [256]u8
	w := codec.wire_writer(buf[:])
	spec := proto.Spawn_Msg{argc = 1, size = {cols = 80, rows = 24}} // a spawn has a size (dec_spawn)
	spec.argv[0] = "/bin/true"
	proto.enc_spawn(&w, &spec)
	// the 0.19.0 tail, written field by field: caps, budget, model
	codec.ww_u64(&w, 0)
	codec.ww_u64(&w, 0)
	codec.ww_u64(&w, 0)
	codec.ww_u32(&w, 0x000300)
	whole := codec.wire_bytes_written(&w)
	r := codec.wire_reader(whole)
	_ = proto.dec_create(&r)
	testing.expect(t, codec.wr_done(&r), "a CREATE up to its model decodes")

	codec.ww_u32(&w, 42) // what 0.18.0 sent as notify: no contract (0.21.0)
	r = codec.wire_reader(codec.wire_bytes_written(&w))
	_ = proto.dec_create(&r)
	testing.expect(t, !codec.wr_done(&r), "a CREATE whose bytes after its model are no contract is refused")
}
