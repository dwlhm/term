package session_wire_tests

// W1 (Term core Spec v0, tab session_wire): decode(encode(m)) == m for every
// kind, and the decoder reads exactly the bytes the encoder wrote. Each kind
// is drawn at its Zero, Min and Max edges (the documented caps where there
// are any) and ROUND_TRIP_RUNS times at random from ROUND_TRIP_SEED.

import "base:runtime"
import "core:fmt"
import "core:reflect"
import "core:testing"
import "core:thread"
import proto ".."
import codec "../../ipc/codec"

ROUND_TRIP_RUNS :: 256
ROUND_TRIP_SEED :: u64(0x5eed_0001)

@(test)
test_w1_every_kind_round_trips :: proc(t: ^testing.T) {
	buf := make([]u8, ENCODE_BUF_BYTES)
	defer delete(buf)
	v := Visit{t = t, law = .Round_Trip, gen = {state = ROUND_TRIP_SEED}, buf = buf}
	for edge in ([?]Edge{.Zero, .Min, .Max}) {
		v.gen.edge = edge
		visit_kinds(&v)
	}
	v.gen.edge = .Random
	for _ in 0 ..< ROUND_TRIP_RUNS do visit_kinds(&v)
}

// The contract of a NARROW or GUEST_START lives in its decoder's scratch
// until the receiver keeps it; a decode on another thread must not change it.
@(test)
test_w1_contract_scratch_is_per_thread :: proc(t: ^testing.T) {
	ours, theirs: [2][64]u8
	_encode_narrow(ours[0][:], 1)
	_encode_narrow(theirs[0][:], 2)
	_encode_guest_start(ours[1][:], 1)
	_encode_guest_start(theirs[1][:], 2)

	rn := codec.wire_reader(ours[0][:])
	narrow := proto.dec_narrow(&rn)
	rg := codec.wire_reader(ours[1][:])
	guest := proto.dec_guest_start(&rg)
	th := thread.create_and_start_with_poly_data(&theirs, proc(frames: ^[2][64]u8) {
		rn := codec.wire_reader(frames[0][:])
		_ = proto.dec_narrow(&rn)
		rg := codec.wire_reader(frames[1][:])
		_ = proto.dec_guest_start(&rg)
	})
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, narrow.contract.observe.rule.sessions.targets[0].id, 1)
	testing.expect_value(t, guest.contract.observe.rule.sessions.targets[0].id, 1)
}

// _encode_narrow writes a NARROW whose contract observes session id alone
// (and _encode_guest_start a GUEST_START with that contract) into buf.
@(private = "file")
_encode_narrow :: proc(buf: []u8, id: u32) {
	scratch: proto.Contract_Scratch
	ids := [?]u32{id}
	w := codec.wire_writer(buf)
	proto.enc_narrow(&w, {contract = proto.narrow_contract(false, false, false, ids[:], 0, false, &scratch)})
}

@(private = "file")
_encode_guest_start :: proc(buf: []u8, id: u32) {
	scratch: proto.Contract_Scratch
	ids := [?]u32{id}
	w := codec.wire_writer(buf)
	proto.enc_guest_start(&w, {name = "g", contract = proto.narrow_contract(false, false, false, ids[:], 0, false, &scratch)})
}

law_round_trip :: proc(v: ^Visit, name: string, seed: u64, want: $T, frame: []u8, dec: Decoder(T)) {
	r := codec.wire_reader(frame)
	got := kind_decode(dec, &r, context.temp_allocator)
	testing.expectf(v.t, codec.wr_done(&r), "W1 %s (edge %v, seed %#x): the decoder stops at byte %d of %d (ok %v)", name, v.gen.edge, seed, r.off, len(frame), r.ok)
	if d := _first_difference(want, got, name); d != "" {
		testing.expectf(v.t, false, "W1 %s (edge %v, seed %#x): decode(encode(m)) != m at %s", name, v.gen.edge, seed, d)
	}
}

// _first_difference names the first field where a and b differ ("" when
// equal), down through structs, arrays and slices.
@(private = "file")
_first_difference :: proc(a, b: any, path: string) -> string {
	if reflect.equal(a, b, including_indirect_array_recursion = true) do return ""
	#partial switch info in runtime.type_info_base(type_info_of(a.id)).variant {
	case runtime.Type_Info_Struct:
		for i in 0 ..< int(info.field_count) {
			id := info.types[i].id
			x := any{rawptr(uintptr(a.data) + info.offsets[i]), id}
			y := any{rawptr(uintptr(b.data) + info.offsets[i]), id}
			if d := _first_difference(x, y, fmt.tprintf("%s.%s", path, info.names[i])); d != "" do return d
		}
	case runtime.Type_Info_Array, runtime.Type_Info_Enumerated_Array, runtime.Type_Info_Slice:
		na, nb := reflect.length(a), reflect.length(b)
		if na != nb do return fmt.tprintf("%s: %d items != %d", path, na, nb)
		for i in 0 ..< na {
			if d := _first_difference(reflect.index(a, i), reflect.index(b, i), fmt.tprintf("%s[%d]", path, i)); d != "" do return d
		}
	}
	return fmt.tprintf("%s: %v != %v", path, a, b)
}
