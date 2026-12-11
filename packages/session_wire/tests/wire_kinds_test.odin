package session_wire_tests

// The message kinds W1 and W2 run over (wire_roundtrip_test.odin,
// wire_fuzz_test.odin): every encoder/decoder pair of the package, each with
// a generator that draws a valid message at one edge of every field's range.
// Not visited: dec_empty (an empty body, no encoder) and dec_act_mouse (only
// inside an ACT, visited there); enc_snapshot_head/_snap_row/_snap_link,
// enc_act_keys/_text/_mouse/_batch, enc_create_tail and
// enc_block_event_header are pieces of the snapshot, act, create and block
// encoders below.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:testing"
import "core:time"
import ipc "../../ipc"
import proto ".."
import codec "../../ipc/codec"

// Edge: which values a generator draws. Zero draws 0, false and the shortest
// strings and lists; Min and Max the ends of every range; Random any value,
// with lengths up to RANDOM_* so a sample stays small enough to fuzz.
Edge :: enum {
	Zero,
	Min,
	Max,
	Random,
}

// The longest string and list the Max edge draws where the contract sets no cap.
UNCAPPED_STR_BYTES :: 32
UNCAPPED_LIST_LEN  :: 4

RANDOM_STR_BYTES :: 16
RANDOM_LIST_LEN  :: 3

// ENCODE_BUF_BYTES holds the largest Max message (a snapshot of
// SNAPSHOT_HISTORY_MAX rows): fitting a frame is the link's check, not the codec's.
ENCODE_BUF_BYTES :: 4 * ipc.STREAM_MAX_PAYLOAD

Gen :: struct {
	edge:    Edge,
	state:   u64, // xorshift64: the same state draws the same message
	variant: int, // the tag a tagged message (ACT, its items) takes off the Random edge
}

Law :: enum {
	Round_Trip, // W1
	Total,      // W2
}

Visit :: struct {
	t:      ^testing.T,
	law:    Law,
	gen:    Gen,
	buf:    []u8, // ENCODE_BUF_BYTES
	mutant: []u8, // W2: a mutated copy of the frame
	track:  ^mem.Tracking_Allocator, // W2: what one decode allocates
	failed: bool, // W2 stops at a kind's first failure
}

Decoder :: struct($T: typeid) {
	plain: proc(r: ^codec.Wire_Reader) -> T,
	alloc: proc(r: ^codec.Wire_Reader, allocator: runtime.Allocator) -> T,
}

kind_decode :: proc(d: Decoder($T), r: ^codec.Wire_Reader, allocator: runtime.Allocator) -> T {
	return d.alloc(r, allocator) if d.alloc != nil else d.plain(r)
}

@(private = "file")
_visit_plain :: proc(v: ^Visit, name: string, gen: proc(g: ^Gen) -> $T, enc: proc(w: ^codec.Wire_Writer, m: T), dec: proc(r: ^codec.Wire_Reader) -> T) {
	_visit_kind(v, name, gen, enc, Decoder(T){plain = dec})
}

@(private = "file")
_visit_alloc :: proc(v: ^Visit, name: string, gen: proc(g: ^Gen) -> $T, enc: proc(w: ^codec.Wire_Writer, m: T), dec: proc(r: ^codec.Wire_Reader, allocator: runtime.Allocator) -> T) {
	_visit_kind(v, name, gen, enc, Decoder(T){alloc = dec})
}

@(private = "file")
_visit :: proc{_visit_plain, _visit_alloc}

// _visit_kind draws one message of a kind, encodes it and hands the frame to v.law.
@(private = "file")
_visit_kind :: proc(v: ^Visit, name: string, gen: proc(g: ^Gen) -> $T, enc: proc(w: ^codec.Wire_Writer, m: T), dec: Decoder(T)) {
	defer free_all(context.temp_allocator)
	seed := v.gen.state
	m := gen(&v.gen)
	w := codec.wire_writer(v.buf)
	enc(&w, m)
	if !testing.expectf(v.t, w.ok, "%s (edge %v, seed %#x): the message does not fit %d bytes", name, v.gen.edge, seed, len(v.buf)) do return
	frame := codec.wire_bytes_written(&w)
	switch v.law {
	case .Round_Trip:
		law_round_trip(v, name, seed, m, frame, dec)
	case .Total:
		law_total(v, name, seed, frame, dec)
	}
}

// visit_kinds visits every kind once at v.gen.edge (tagged kinds once per tag).
visit_kinds :: proc(v: ^Visit) {
	_visit(v, "hello", _hello, proto.enc_hello, proto.dec_hello)
	_visit(v, "size", _size, proto.enc_size, proto.dec_size)
	_visit(v, "spawn", _spawn, _enc_spawn, _dec_spawn)
	_visit(v, "exit", _exit, proto.enc_exit, proto.dec_exit)
	_visit(v, "proc_info", _proc_info, proto.enc_proc_info, proto.dec_proc_info)
	_visit(v, "welcome", _welcome, proto.enc_welcome, proto.dec_welcome)
	_visit(v, "held", _held, proto.enc_held, proto.dec_held)
	_visit(v, "theme", _theme, proto.enc_theme, _dec_theme)
	_visit(v, "attach", _attach, proto.enc_attach, proto.dec_attach)
	_visit(v, "row", _row, proto.enc_row, proto.dec_row)
	_visit(v, "finish_event", _finish_event, proto.enc_finish_event, proto.dec_finish_event)
	_visit(v, "observe_result", _observe_result, proto.enc_observe_result, proto.dec_observe_result)
	_visit(v, "watch_req", _watch_req, proto.enc_watch_req, proto.dec_watch_req)
	_visit(v, "watch_result", _watch_result, proto.enc_watch_result, proto.dec_watch_result)

	_visit(v, "kill", _u32, codec.ww_u32, proto.dec_id)
	_visit(v, "create", _create, _enc_create, proto.dec_create)
	_visit(v, "observe_req", _observe_req, proto.enc_observe_req, proto.dec_observe_req)
	_visit(v, "read_req", _read_req, proto.enc_read_req, proto.dec_read_req)
	_visit(v, "send_req", _send_req, proto.enc_send_req, proto.dec_send_req)
	_visit(v, "signal_req", _signal_req, proto.enc_signal_req, proto.dec_signal_req)
	_visit(v, "size_req", _size_req, proto.enc_size_req, proto.dec_size_req)
	_visit(v, "lease_req", _lease_req, proto.enc_lease_req, proto.dec_lease_req)
	_visit(v, "lease_flag", _lease_flag, proto.enc_lease_flag, proto.dec_lease_flag)
	for i in 0 ..< _span(proto.Act_Kind) {
		v.gen.variant = i
		_visit(v, "act", _act, _enc_act, proto.dec_act)
	}
	_visit(v, "narrow", _narrow, proto.enc_narrow, proto.dec_narrow)
	_visit(v, "guest_start", _guest_start, proto.enc_guest_start, proto.dec_guest_start)
	_visit(v, "client_row", _client_row, proto.enc_client_row, proto.dec_client_row)
	_visit(v, "client_detach", _client_detach, proto.enc_client_detach, proto.dec_client_detach)

	_visit(v, "transport_hello", _transport_hello, proto.enc_transport_hello, proto.dec_transport_hello)
	_visit(v, "transport_open", _transport_open, proto.enc_transport_open, proto.dec_transport_open)
	_visit(v, "transport_channel", _transport_channel, proto.enc_transport_channel, proto.dec_transport_channel)
	_visit(v, "transport_refuse", _transport_refuse, proto.enc_transport_refuse, proto.dec_transport_refuse)

	_visit(v, "pair_start_req", _pair_start_req, proto.enc_pair_start_req, proto.dec_pair_start_req)
	_visit(v, "pair_code", _pair_code, proto.enc_pair_code, proto.dec_pair_code)
	_visit(v, "pair_confirm_req", _pair_confirm_req, proto.enc_pair_confirm_req, proto.dec_pair_confirm_req)
	_visit(v, "pair_result", _pair_result, proto.enc_pair_result, proto.dec_pair_result)

	_visit(v, "snapshot_req", _snapshot_req, proto.enc_snapshot_req, proto.dec_snapshot_req)
	_visit(v, "snapshot", _snapshot, _enc_snapshot, proto.dec_snapshot)
	_visit(v, "settle_req", _settle_req, proto.enc_settle_req, proto.dec_settle_req)
	_visit(v, "settle_result", _settle_result, proto.enc_settle_result, proto.dec_settle_result)
	_visit(v, "act_key", _act_key, proto.enc_act_key, proto.dec_act_key)
	for i in 0 ..< _span(proto.Target_Kind) {
		v.gen.variant = i
		_visit(v, "act_target", _act_target, proto.enc_act_target, proto.dec_act_target)
	}
	for i in 0 ..< _span(proto.Act_Item_Kind) {
		v.gen.variant = i
		_visit(v, "act_batch_item", _act_batch_item, proto.enc_act_batch_item, proto.dec_act_batch_item)
	}
	_visit(v, "lease_event", _lease_event, proto.enc_lease_event, proto.dec_lease_event)
	_visit(v, "element_report", _element_report, proto.enc_element_report, proto.dec_element_report)

	_visit(v, "expiry", _expiry, proto.enc_expiry, proto.dec_expiry)
	_visit(v, "sess_rule", _sess_rule, proto.enc_sess_rule, _dec_sess_rule)
	_visit(v, "sess_entry", _sess_entry, proto.enc_sess_entry, _dec_sess_entry)
	_visit(v, "contract", _contract, proto.enc_contract, _dec_contract)

	_visit(v, "block_event", _block_event, proto.enc_block_event, proto.dec_block_event)
	_visit(v, "block_sub_req", _block_sub_req, proto.enc_block_sub_req, proto.dec_block_sub_req)

	_visit(v, "history_meta", _history_meta, proto.enc_history_meta, proto.dec_history_meta)
	_visit(v, "history_list_req", _history_list_req, proto.enc_history_list_req, proto.dec_history_list_req)
	_visit(v, "history_list_result", _history_list_result, proto.enc_history_list_result, proto.dec_history_list_result)
	_visit(v, "history_read_req", _history_read_req, proto.enc_history_read_req, proto.dec_history_read_req)
	_visit(v, "history_block_result", _history_block_result, proto.enc_history_block_result, proto.dec_history_block_result)
}

// Draws.

gen_next :: proc(g: ^Gen) -> u64 {
	g.state ~= g.state << 13
	g.state ~= g.state >> 7
	g.state ~= g.state << 17
	return g.state
}

@(private = "file")
_int :: proc(g: ^Gen, $T: typeid) -> T where intrinsics.type_is_integer(T) {
	switch g.edge {
	case .Zero:   return 0
	case .Min:    return min(T)
	case .Max:    return max(T)
	case .Random: return T(gen_next(g))
	}
	return 0
}

// _int_in: a value in [lo, hi]; Zero and Min draw lo.
@(private = "file")
_int_in :: proc(g: ^Gen, lo, hi: $T) -> T where intrinsics.type_is_integer(T) {
	switch g.edge {
	case .Zero, .Min: return lo
	case .Max:        return hi
	case .Random:     return lo + T(gen_next(g) % (u64(hi - lo) + 1))
	}
	return lo
}

@(private = "file")
_bool :: proc(g: ^Gen) -> bool {
	switch g.edge {
	case .Zero, .Min: return false
	case .Max:        return true
	case .Random:     return gen_next(g) & 1 == 1
	}
	return false
}

@(private = "file")
_span :: proc($E: typeid) -> int where intrinsics.type_is_enum(E) {
	return int(max(E)) - int(min(E)) + 1
}

// _enum_in: a member in [lo, hi] (every enum drawn here has no gaps).
@(private = "file")
_enum_in :: proc(g: ^Gen, lo, hi: $E) -> E where intrinsics.type_is_enum(E) {
	return E(_int_in(g, int(lo), int(hi)))
}

@(private = "file")
_enum :: proc(g: ^Gen, $E: typeid) -> E where intrinsics.type_is_enum(E) {
	return _enum_in(g, min(E), max(E))
}

// _tag: the i-th member (wrapping) off the Random edge, so a list of tagged
// items at Max holds every tag; any member on it.
@(private = "file")
_tag :: proc(g: ^Gen, $E: typeid, i: int) -> E where intrinsics.type_is_enum(E) {
	if g.edge == .Random do return _enum(g, E)
	return E(int(min(E)) + i % _span(E))
}

// _present: an optional entry is there at every edge but Random.
@(private = "file")
_present :: proc(g: ^Gen) -> bool {
	return g.edge != .Random || gen_next(g) & 1 == 1
}

@(private = "file")
_len :: proc(g: ^Gen, lo, hi, random_max: int) -> int {
	if g.edge == .Random do return _int_in(g, lo, min(hi, lo + random_max))
	return _int_in(g, lo, hi)
}

@(private = "file")
_count :: proc(g: ^Gen, lo, hi: int) -> int { return _len(g, lo, hi, RANDOM_LIST_LEN) }

@(private = "file")
_fill :: proc(g: ^Gen, b: []u8) { for &x in b do x = _int(g, u8) }

@(private = "file")
_bytes :: proc(g: ^Gen, cap := UNCAPPED_STR_BYTES) -> []u8 {
	b := make([]u8, _len(g, 0, cap, RANDOM_STR_BYTES), context.temp_allocator)
	_fill(g, b)
	return b
}

@(private = "file")
_str :: proc(g: ^Gen, cap := UNCAPPED_STR_BYTES) -> string { return string(_bytes(g, cap)) }

@(private = "file")
_strs :: proc(g: ^Gen, hi := UNCAPPED_LIST_LEN, lo := 0) -> []string {
	out := make([]string, _count(g, lo, hi), context.temp_allocator)
	for &s in out do s = _str(g)
	return out
}

// Generators, in visit order.

@(private = "file")
_u32 :: proc(g: ^Gen) -> u32 { return _int(g, u32) }

@(private = "file")
_hello :: proc(g: ^Gen) -> proto.Hello_Msg {
	return {version = _int(g, u32), role = _enum(g, proto.Stream_Role), caps = _int(g, u64), build = _str(g)}
}

@(private = "file")
_size :: proc(g: ^Gen) -> proto.Size_Msg {
	return {cols = _int(g, u16), rows = _int(g, u16), xpixel = _int(g, u16), ypixel = _int(g, u16)}
}

// _spawn: a program needs argv[0] and a grid of at least one cell.
@(private = "file")
_spawn :: proc(g: ^Gen) -> (m: proto.Spawn_Msg) {
	m.name = _str(g)
	m.argc = _count(g, 1, proto.STREAM_MAX_ARGV)
	for &s in m.argv[:m.argc] do s = _str(g)
	m.envc = _count(g, 0, proto.STREAM_MAX_ENV)
	for &s in m.env[:m.envc] do s = _str(g)
	m.cwd = _str(g)
	m.size = {cols = _int_in(g, u16(1), max(u16)), rows = _int_in(g, u16(1), max(u16)), xpixel = _int(g, u16), ypixel = _int(g, u16)}
	return
}

@(private = "file")
_enc_spawn :: proc(w: ^codec.Wire_Writer, m: proto.Spawn_Msg) {
	m := m
	proto.enc_spawn(w, &m)
}

@(private = "file")
_dec_spawn :: proc(r: ^codec.Wire_Reader) -> (m: proto.Spawn_Msg) {
	proto.dec_spawn(r, &m)
	return
}

@(private = "file")
_exit :: proc(g: ^Gen) -> proto.Exit_Msg {
	return {code = _int(g, i32), signal = _int(g, i32), signaled = _bool(g)}
}

@(private = "file")
_proc_info :: proc(g: ^Gen) -> proto.Proc_Info_Msg {
	return {pgid = _int(g, i32), name = _str(g), cwd = _str(g)}
}

@(private = "file")
_welcome :: proc(g: ^Gen) -> proto.Welcome_Msg {
	return {version = _int(g, u32), instance = _int(g, u64), pid = _int(g, u32), build = _str(g), previous = _int(g, u8), crashes = _int(g, u32), count = _int(g, u32)}
}

@(private = "file")
_held :: proc(g: ^Gen) -> proto.Held_Session {
	return {id = _int(g, u32), pid = _int(g, u32), started_unix = _int(g, i64), size = _size(g), exited = _bool(g), exit = _exit(g)}
}

@(private = "file")
_theme :: proc(g: ^Gen) -> (m: proto.Theme) {
	_fill(g, m.foreground[:])
	_fill(g, m.background[:])
	_fill(g, m.cursor[:])
	for &c in m.palette do _fill(g, c[:])
	return
}

@(private = "file")
_dec_theme :: proc(r: ^codec.Wire_Reader) -> proto.Theme {
	m, _ := proto.dec_theme(r)
	return m
}

@(private = "file")
_attach :: proc(g: ^Gen) -> proto.Attach_Msg {
	return {id = _int(g, u32), size = _size(g), observe = _bool(g), caps = _int(g, u64), budget_min = _int(g, u64), budget_max = _int(g, u64), model = _int(g, u32)}
}

@(private = "file")
_row :: proc(g: ^Gen) -> proto.Session_Row {
	return {
		id = _int(g, u32), state = _enum(g, proto.Session_State), source = _enum(g, proto.State_Source),
		suspect = _bool(g), active = _bool(g), attached = _bool(g),
		pid = _int(g, u32), elapsed_s = _int(g, u32), quiet_s = _int(g, u32), exit_code = _int(g, i32),
		cols = _int(g, u16), rows = _int(g, u16),
		cmd_seq = _int(g, u32), last_cmd_exit = _int(g, i32), has_cmd_exit = _bool(g),
		finish_seq = _int(g, u32), finish_status = _enum(g, proto.Finish_Status),
		has_finish_code = _bool(g), finish_code = _int(g, i32),
		name = _str(g), process = _str(g), command = _str(g, proto.ROW_COMMAND_MAX),
		cwd = _str(g), title = _str(g), status = _str(g), app = _str(g), kind = _str(g),
		controller = _str(g, proto.LEASE_OWNER_MAX), controller_pass = _bool(g),
	}
}

// _finish_event: a FINISH reports a command that ended, Ok or Error.
@(private = "file")
_finish_event :: proc(g: ^Gen) -> proto.Finish_Event {
	return {id = _int(g, u32), seq = _int(g, u32), has_code = _bool(g), exit_code = _int(g, i32), status = _enum_in(g, proto.Finish_Status.Ok, proto.Finish_Status.Error)}
}

@(private = "file")
_observe_result :: proc(g: ^Gen) -> proto.Observe_Result {
	return {
		row = _row(g), cols = _int(g, u16), rows = _int(g, u16), is_alt = _bool(g),
		prompt_state = _enum(g, proto.Prompt_State), has_cmd_exit = _bool(g),
		cmd_exit_code = _int(g, i32), cmd_seq = _int(g, u32), text = _str(g),
	}
}

@(private = "file")
_watch_req :: proc(g: ^Gen) -> proto.Watch_Request {
	known := transmute(u8)proto.Watch_Event_Flags{.Prompt, .Executing, .Exit}
	return {id = _int(g, u32), events = transmute(proto.Watch_Event_Flags)(_int(g, u8) & known), timeout_ms = _int(g, u32), has_since = _bool(g), since = _int(g, u32)}
}

@(private = "file")
_watch_result :: proc(g: ^Gen) -> proto.Watch_Result {
	return {id = _int(g, u32), event = _enum(g, proto.Watch_Event), exit_code = _int(g, i32), prompt_state = _enum(g, proto.Prompt_State), cmd_seq = _int(g, u32)}
}

// _create: raw is the Spawn_Msg as sent, so a valid request carries its encoding.
@(private = "file")
_create :: proc(g: ^Gen) -> (m: proto.Create_Request) {
	m.spec = _spawn(g)
	m.caps, m.budget_min, m.budget_max = _int(g, u64), _int(g, u64), _int(g, u64)
	m.model, m.notify = _int(g, u32), _int(g, u32)
	raw := make([]u8, ENCODE_BUF_BYTES, context.temp_allocator)
	w := codec.wire_writer(raw)
	proto.enc_spawn(&w, &m.spec)
	m.raw = codec.wire_bytes_written(&w)
	return
}

@(private = "file")
_enc_create :: proc(w: ^codec.Wire_Writer, m: proto.Create_Request) {
	spec := m.spec
	proto.enc_spawn(w, &spec)
	proto.enc_create_tail(w, m)
}

@(private = "file")
_observe_req :: proc(g: ^Gen) -> proto.Observe_Request { return {id = _int(g, u32), lines = _int(g, u32)} }

@(private = "file")
_read_req :: proc(g: ^Gen) -> proto.Read_Request { return {id = _int(g, u32), history = _int(g, u32), last = _bool(g)} }

@(private = "file")
_send_req :: proc(g: ^Gen) -> proto.Send_Request { return {id = _int(g, u32), bytes = _bytes(g)} }

@(private = "file")
_signal_req :: proc(g: ^Gen) -> proto.Signal_Request { return {id = _int(g, u32), signal = _int(g, i32)} }

@(private = "file")
_size_req :: proc(g: ^Gen) -> proto.Size_Request { return {id = _int(g, u32), size = _size(g)} }

@(private = "file")
_lease_req :: proc(g: ^Gen) -> proto.Lease_Request { return {id = _int(g, u32), owner = _str(g, proto.LEASE_OWNER_MAX)} }

@(private = "file")
_lease_flag :: proc(g: ^Gen) -> proto.Lease_Flag_Request { return {id = _int(g, u32), on = _bool(g)} }

// _act: an ACT of kind g.variant; a Keys or Batch body holds at least one.
@(private = "file")
_act :: proc(g: ^Gen) -> (m: proto.Act_Request) {
	m.id = _int(g, u32)
	m.kind = _tag(g, proto.Act_Kind, g.variant)
	switch m.kind {
	case .Keys:
		m.n_keys = _count(g, 1, proto.ACT_KEYS_MAX)
		for &k in m.keys[:m.n_keys] do k = _act_key(g)
	case .Text:
		m.paste, m.text = _bool(g), _str(g, proto.ACT_TEXT_MAX)
	case .Mouse:
		m.mouse = {kind = _int(g, u8), button = _int(g, u8), mods = _int(g, u8), col = _int(g, u16), row = _int(g, u16)}
	case .Batch:
		m.n_items = _count(g, 1, proto.ACT_ITEMS_MAX)
		for &item, i in m.items[:m.n_items] do item = _batch_item(g, _tag(g, proto.Act_Item_Kind, i), i)
	}
	return
}

@(private = "file")
_enc_act :: proc(w: ^codec.Wire_Writer, m: proto.Act_Request) {
	switch m.kind {
	case .Keys:
		keys := m.keys
		proto.enc_act_keys(w, m.id, keys[:m.n_keys])
	case .Text:
		proto.enc_act_text(w, m.id, m.text, m.paste)
	case .Mouse:
		proto.enc_act_mouse(w, m.id, m.mouse)
	case .Batch:
		items := m.items
		proto.enc_act_batch(w, m.id, items[:m.n_items])
	}
}

@(private = "file")
_act_key :: proc(g: ^Gen) -> proto.Act_Key {
	return {key = _enum(g, proto.Key), char = _int(g, u32), mods = transmute(proto.Mods)_int(g, u8)}
}

@(private = "file")
_act_target :: proc(g: ^Gen) -> proto.Act_Target { return _target_of(g, _tag(g, proto.Target_Kind, g.variant)) }

@(private = "file")
_target_of :: proc(g: ^Gen, kind: proto.Target_Kind) -> (t: proto.Act_Target) {
	t.kind = kind
	switch kind {
	case .Pos:  t.row, t.col = _int(g, u16), _int(g, u16)
	case .Ref:  t.ref = _int(g, u32)
	case .Text: t.text = _str(g)
	}
	return
}

@(private = "file")
_act_batch_item :: proc(g: ^Gen) -> proto.Act_Batch_Item {
	return _batch_item(g, _tag(g, proto.Act_Item_Kind, g.variant), g.variant)
}

// _batch_item: an item of kind; i picks its targets' kinds, so a full batch
// holds every target kind too.
@(private = "file")
_batch_item :: proc(g: ^Gen, kind: proto.Act_Item_Kind, i: int) -> (item: proto.Act_Batch_Item) {
	item.kind = kind
	switch kind {
	case .Keys:
		item.n_keys = _count(g, 0, proto.ACT_KEYS_MAX)
		for &k in item.keys[:item.n_keys] do k = _act_key(g)
	case .Text:
		item.paste, item.text = _bool(g), _str(g, proto.ACT_TEXT_MAX)
	case .Raw:
		item.text = _str(g, proto.ACT_TEXT_MAX)
	case .Click:
		item.target = _target_of(g, _tag(g, proto.Target_Kind, i))
		item.button, item.double = _int(g, u8), _bool(g)
	case .Scroll:
		item.target = _target_of(g, _tag(g, proto.Target_Kind, i))
		item.dir, item.count = _int(g, u8), _int(g, u16)
	case .Drag:
		item.target = _target_of(g, _tag(g, proto.Target_Kind, i))
		item.to_target = _target_of(g, _tag(g, proto.Target_Kind, i + 1))
	}
	return
}

@(private = "file")
_narrow :: proc(g: ^Gen) -> proto.Narrow_Request {
	return {contract = _contract(g), principal = _str(g, proto.NARROW_PRINCIPAL_MAX), remote = _bool(g)}
}

@(private = "file")
_guest_start :: proc(g: ^Gen) -> proto.Guest_Start_Request {
	return {pid = _int(g, u32), start_ns = _int(g, i64), name = _str(g, proto.NARROW_PRINCIPAL_MAX), contract = _contract(g), auth = _int(g, u8)}
}

@(private = "file")
_client_row :: proc(g: ^Gen) -> (m: proto.Client_Row) {
	m.id, m.role, m.control, m.local = _int(g, u32), _enum(g, proto.Stream_Role), _bool(g), _bool(g)
	m.principal, m.idle_s = _str(g, proto.NARROW_PRINCIPAL_MAX), _int(g, u32)
	m.attaches = make([]proto.Client_Attach, _count(g, 0, proto.CLIENT_MAX_ATTACHES), context.temp_allocator)
	for &a in m.attaches do a = {session = _int(g, u32), observe = _bool(g), frames = _bool(g)}
	m.remote = _bool(g)
	return
}

@(private = "file")
_client_detach :: proc(g: ^Gen) -> proto.Client_Detach_Request { return {client = _int(g, u32), session = _int(g, u32)} }

@(private = "file")
_transport_hello :: proc(g: ^Gen) -> proto.Transport_Hello { return {version = _int(g, u32), link = _int(g, u32)} }

@(private = "file")
_transport_open :: proc(g: ^Gen) -> proto.Transport_Open { return {id = _int(g, u32), claim = _str(g, proto.TRANSPORT_CLAIM_MAX)} }

@(private = "file")
_transport_channel :: proc(g: ^Gen) -> proto.Transport_Channel { return {id = _int(g, u32), control = _bool(g), create = _bool(g)} }

@(private = "file")
_transport_refuse :: proc(g: ^Gen) -> proto.Transport_Refuse { return {id = _int(g, u32), reason = _str(g)} }

@(private = "file")
_pair_start_req :: proc(g: ^Gen) -> proto.Pair_Start_Request { return {session = _int(g, u32), name = _str(g, proto.PAIR_NAME_MAX)} }

@(private = "file")
_pair_code :: proc(g: ^Gen) -> (m: proto.Pair_Code_Notice) {
	m.session, m.name = _int(g, u32), _str(g, proto.PAIR_NAME_MAX)
	_fill(g, m.code[:])
	return
}

@(private = "file")
_pair_confirm_req :: proc(g: ^Gen) -> (m: proto.Pair_Confirm_Request) {
	m.session, m.ok = _int(g, u32), _bool(g)
	_fill(g, m.code[:])
	return
}

@(private = "file")
_pair_result :: proc(g: ^Gen) -> (m: proto.Pair_Result) {
	m.session, m.name, m.ok = _int(g, u32), _str(g, proto.PAIR_NAME_MAX), _bool(g)
	_fill(g, m.remote_public[:])
	_fill(g, m.local_public[:])
	_fill(g, m.local_private[:])
	return
}

@(private = "file")
_snapshot_req :: proc(g: ^Gen) -> proto.Snapshot_Request { return {id = _int(g, u32), history = _int(g, u32), since = _int(g, i64)} }

@(private = "file")
_snapshot :: proc(g: ^Gen) -> (m: proto.Snapshot) {
	m.id, m.gen = _int(g, u32), _int(g, u64)
	m.cols, m.rows, m.top_line = _int(g, u16), _int(g, u16), _int(g, i64)
	m.cursor_row, m.cursor_col, m.cursor_shape = _int(g, u16), _int(g, u16), _int(g, u8)
	m.cursor_visible, m.cursor_blinking, m.alt_screen = _bool(g), _bool(g), _bool(g)
	m.app_cursor, m.bracketed_paste, m.report_focus, m.sync_output = _bool(g), _bool(g), _bool(g), _bool(g)
	m.kitty_flags, m.mouse_mode, m.mouse_format = _int(g, u8), _int(g, u8), _int(g, u8)
	m.prompt_state, m.has_cmd_exit = _enum(g, proto.Prompt_State), _bool(g)
	m.cmd_exit_code, m.cmd_seq = _int(g, i32), _int(g, u32)
	m.output_start, m.output_end = _int(g, i64), _int(g, i64)
	m.exited, m.exit_code = _bool(g), _int(g, i32)
	m.status_state, m.status_app, m.status_kind, m.status_msg = _int(g, u8), _str(g), _str(g), _str(g)
	m.title, m.process, m.history_truncated = _str(g), _str(g), _bool(g)
	m.input_gen, m.prompt_gen, m.status_gen = _int(g, u64), _int(g, u64), _int(g, u64)
	m.state, m.source, m.suspect = _enum(g, proto.Session_State), _enum(g, proto.State_Source), _bool(g)
	m.finish_seq, m.finish_status = _int(g, u32), _enum(g, proto.Finish_Status)
	m.has_finish_code, m.finish_code = _bool(g), _int(g, i32)
	m.history = _snap_rows(g, proto.SNAPSHOT_HISTORY_MAX)
	m.screen = _snap_rows(g, UNCAPPED_LIST_LEN)
	m.links = make([]proto.Snap_Link, _count(g, 0, UNCAPPED_LIST_LEN), context.temp_allocator)
	for &l in m.links do l = {id = _int(g, u16), uri = _str(g)}
	return
}

@(private = "file")
_snap_rows :: proc(g: ^Gen, hi: int) -> []proto.Snap_Row {
	rows := make([]proto.Snap_Row, _count(g, 0, hi), context.temp_allocator)
	for &row in rows {
		row.line, row.wrap, row.prompt = _int(g, i64), _bool(g), _bool(g)
		row.runs = make([]proto.Snap_Run, _count(g, 0, UNCAPPED_LIST_LEN), context.temp_allocator)
		for &run in row.runs {
			run.cells = _int(g, u16)
			s := &run.style
			s.fg, s.bg, s.has_fg_rgb, s.has_bg_rgb = _int(g, u8), _int(g, u8), _bool(g), _bool(g)
			_fill(g, s.fg_rgb[:])
			_fill(g, s.bg_rgb[:])
			s.style, s.underline, s.link = _int(g, u8), _int(g, u8), _int(g, u16)
			run.text = _str(g)
		}
	}
	return rows
}

// _enc_snapshot writes a SNAPSHOT_RESULT as the core streams it:
// head · u32 n + n history rows · u32 n + n screen rows · u32 n + n links.
@(private = "file")
_enc_snapshot :: proc(w: ^codec.Wire_Writer, m: proto.Snapshot) {
	proto.enc_snapshot_head(w, m)
	for rows in ([2][]proto.Snap_Row{m.history, m.screen}) {
		codec.ww_u32(w, u32(len(rows)))
		for row in rows do proto.enc_snap_row(w, row.line, row.wrap, row.prompt, row.runs)
	}
	codec.ww_u32(w, u32(len(m.links)))
	for l in m.links do proto.enc_snap_link(w, l)
}

@(private = "file")
_settle_req :: proc(g: ^Gen) -> proto.Settle_Request {
	return {id = _int(g, u32), since = _int(g, u64), quiet_ms = _int(g, u32), timeout_ms = _int(g, u32)}
}

@(private = "file")
_settle_result :: proc(g: ^Gen) -> proto.Settle_Result {
	return {id = _int(g, u32), gen = _int(g, u64), exited = _bool(g), exit_code = _int(g, i32)}
}

@(private = "file")
_lease_event :: proc(g: ^Gen) -> proto.Lease_Event {
	return {id = _int(g, u32), kind = _enum(g, proto.Lease_Event_Kind), interrupt = _bool(g), held = _int(g, u32), exit_code = _int(g, i32), bytes = _str(g, proto.LEASE_HELD_MAX)}
}

@(private = "file")
_element_report :: proc(g: ^Gen) -> proto.Element_Report {
	return {
		ref = _int(g, u32), role = _int(g, u8),
		row = _int(g, u16), col = _int(g, u16), width = _int(g, u16), height = _int(g, u16),
		state = _int(g, u8), name = _str(g), text = _str(g),
	}
}

// _expiry: a duration is never negative.
@(private = "file")
_expiry :: proc(g: ^Gen) -> proto.Expiry_Field {
	return {use_limit = _enum(g, proto.Use_Limit), duration = time.Duration(_int_in(g, i64(0), max(i64))), local_only = _bool(g)}
}

@(private = "file")
_targets :: proc(g: ^Gen) -> []proto.Session_Target {
	out := make([]proto.Session_Target, _count(g, 0, proto.NARROW_MAX_SESSIONS), context.temp_allocator)
	for &t in out do t = {id = _int(g, u32), name = _str(g)}
	return out
}

@(private = "file")
_sess_rule :: proc(g: ^Gen) -> proto.Sess_Rule {
	return {sessions = {any = _bool(g), own = _bool(g), targets = _targets(g), owned_targets = _targets(g)}, expiry = _expiry(g)}
}

// _sess_entry: an omitted entry carries no rule on the wire.
@(private = "file")
_sess_entry :: proc(g: ^Gen) -> (e: proto.Entry(proto.Sess_Rule)) {
	e.omitted = !_present(g)
	if !e.omitted do e.rule = _sess_rule(g)
	return
}

@(private = "file")
_contract :: proc(g: ^Gen) -> (c: proto.Contract) {
	c.guests = _strs(g, proto.CONTRACT_GUESTS_MAX)
	c.spawn.omitted = !_present(g)
	if !c.spawn.omitted do c.spawn.rule = {max = {present = _bool(g), limit = _int(g, u32)}, expiry = _expiry(g)}
	c.observe, c.act, c.kill, c.shape = _sess_entry(g), _sess_entry(g), _sess_entry(g), _sess_entry(g)
	return
}

// The contract decoders read into a caller's scratch; these keep one per
// thread, as dec_narrow does.
@(private = "file")
_dec_sess_rule :: proc(r: ^codec.Wire_Reader) -> proto.Sess_Rule {
	@(thread_local) targets, owned: [proto.NARROW_MAX_SESSIONS]proto.Session_Target
	return proto.dec_sess_rule(r, targets[:], owned[:])
}

@(private = "file")
_dec_sess_entry :: proc(r: ^codec.Wire_Reader) -> proto.Entry(proto.Sess_Rule) {
	@(thread_local) targets, owned: [proto.NARROW_MAX_SESSIONS]proto.Session_Target
	return proto.dec_sess_entry(r, targets[:], owned[:])
}

@(private = "file")
_dec_contract :: proc(r: ^codec.Wire_Reader) -> proto.Contract {
	@(thread_local) scratch: proto.Contract_Scratch
	return proto.dec_contract(r, &scratch)
}

@(private = "file")
_block_event :: proc(g: ^Gen) -> proto.Block_Event {
	return {
		session_id = _int(g, u32), block_id = _int(g, u32),
		kind = _enum(g, proto.Block_Kind), source = _enum(g, proto.Block_Source),
		command = _str(g), has_exit_code = _bool(g), exit_code = _int(g, i32),
		status = _enum(g, proto.Finish_Status), cwd = _str(g),
		started_ns = _int(g, i64), ended_ns = _int(g, i64),
		alt = _bool(g), cont_head = _bool(g), cont_tail = _bool(g),
		lines = _strs(g),
	}
}

@(private = "file")
_block_sub_req :: proc(g: ^Gen) -> proto.Block_Sub_Request { return {id = _int(g, u32), enable = _bool(g)} }

@(private = "file")
_history_meta :: proc(g: ^Gen) -> proto.History_Meta {
	return {
		id = _int(g, u32), source = _enum(g, proto.Block_Source), command = _str(g),
		has_exit_code = _bool(g), exit_code = _int(g, i32), status = _enum(g, proto.Finish_Status),
		cwd = _str(g), started_ns = _int(g, i64), ended_ns = _int(g, i64),
		lines = _int(g, u32), gap = _bool(g), alt = _bool(g), truncated = _bool(g),
	}
}

@(private = "file")
_history_list_req :: proc(g: ^Gen) -> proto.History_List_Req { return {session = _int(g, u32)} }

@(private = "file")
_history_list_result :: proc(g: ^Gen) -> proto.History_List_Result {
	items := make([]proto.History_Meta, _count(g, 0, UNCAPPED_LIST_LEN), context.temp_allocator)
	for &m in items do m = _history_meta(g)
	return {items = items}
}

@(private = "file")
_history_read_req :: proc(g: ^Gen) -> proto.History_Read_Req {
	return {session = _int(g, u32), sel = _enum(g, proto.History_Sel), arg = _int(g, u32), from_line = _int(g, u32), max_lines = _int(g, u32)}
}

@(private = "file")
_history_block_result :: proc(g: ^Gen) -> proto.History_Block_Result {
	return {meta = _history_meta(g), total_lines = _int(g, u32), from_line = _int(g, u32), lines = _strs(g)}
}
