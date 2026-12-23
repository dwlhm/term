package feature_session_core_tests

// A core round ends with its temp allocator empty: what a request puts there
// (a FAIL reason, an audit line) must not pile up in a core that runs for days.

import "core:mem"
import "core:testing"
import core ".."
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

@(test)
test_core_round_frees_its_temp_allocator :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v := rig_open(&r)
	if !testing.expect(t, v != nil, "viewer") do return
	v.contract = {} // every gated request is denied, its reason made with tprintf

	temp_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp_track, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&temp_track)
	context.temp_allocator = mem.tracking_allocator(&temp_track)

	spec: proto.Spawn_Msg
	spec.argv[0], spec.argc, spec.cols, spec.rows = "/bin/true", 1, 80, 24
	b: [256]u8
	w := codec.wire_writer(b[:])
	proto.enc_spawn(&w, &spec)
	for round in 0 ..< 3 {
		ok, code := rig_request(&r, &r.peers[i], proto.MSG_CREATE, codec.wire_bytes_written(&w))
		testing.expect(t, !ok && code == u8(proto.Fail_Code.Forbidden), "CREATE denied")
		testing.expect(t, temp_track.current_memory_allocated > 0, "the denial used the temp allocator")
		core.core_round(r.c)
		testing.expectf(t, temp_track.current_memory_allocated == 0, "round %d left %d temp bytes", round, temp_track.current_memory_allocated)
	}
}
