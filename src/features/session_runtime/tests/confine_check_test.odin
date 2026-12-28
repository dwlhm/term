package feature_session_runtime_tests

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import codec "../../../../packages/ipc/codec"
import proto "../../../../packages/session_wire"
import pi "../../../platform/procinfo"
import rt "../"

@(private = "file")
_write_state :: proc(path: string, sid, holder_pid: i32, session_live: bool) {
	scratch: proto.Contract_Scratch
	k := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	buf: [4096]u8
	w := codec.wire_writer(buf[:])
	codec.ww_u32(&w, rt.GRANT_STATE_MAGIC_4)
	codec.ww_u32(&w, 2) // next_id
	codec.ww_u32(&w, 1) // 1 confinement
	codec.ww_u32(&w, 1) // id
	codec.ww_u32(&w, 7) // session
	codec.ww_i32(&w, sid)
	codec.ww_i32(&w, holder_pid)
	codec.ww_bool(&w, session_live)
	codec.ww_str(&w, "worker")
	codec.ww_u32(&w, 0) // parent
	codec.ww_u8(&w, 0)  // kind
	codec.ww_i64(&w, 1) // granted_at
	for _ in proto.Grant_Class do codec.ww_u32(&w, 0)
	proto.enc_contract(&w, k)
	codec.ww_u32(&w, 0) // kept sessions
	codec.ww_u32(&w, 0) // principal uses
	_ = os.write_entire_file(path, codec.wire_bytes_written(&w))
}

@(test)
test_pid_is_confined_matches_posix_sid_and_fails_closed :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	self := i32(posix.getpid())
	sid, ok := pi.proc_sid(self)
	if !testing.expect(t, ok, "read own sid") do return

	dir := fmt.tprintf("/tmp/tqc-%d", self)
	os.remove_all(dir)
	_ = os.make_directory(dir)
	defer os.remove_all(dir)
	state_path := fmt.tprintf("%s/%s", dir, rt.GRANT_STATE_FILE)

	// No grants.state => not confined.
	testing.expect(t, !rt.pid_is_confined(self, dir), "no grants.state")

	// Live confinement for our POSIX sid => confined.
	_write_state(state_path, sid, 0, true)
	testing.expect(t, rt.pid_is_confined(self, dir), "own sid matches live confinement")

	// Live confinement for a different sid => our pid is NOT confined,
	// while an untraceable (gone) pid fails closed.
	_write_state(state_path, sid + 999999, 0, true)
	testing.expect(t, !rt.pid_is_confined(self, dir), "other sid does not confine us")
	testing.expect(t, rt.pid_is_confined(99999999, dir), "gone pid fails closed while confinement lives")

	// Dead confinement (session_live = false, no live members) => not confined.
	_write_state(state_path, sid + 999999, 0, false)
	testing.expect(t, !rt.pid_is_confined(self, dir), "dead confinement does not confine")
	testing.expect(t, !rt.pid_is_confined(99999999, dir), "gone pid allowed when no confinement lives")

	// Corrupt grants.state => fails closed.
	_ = os.write_entire_file(state_path, transmute([]u8)string("corrupt"))
	testing.expect(t, rt.pid_is_confined(self, dir), "corrupt grants.state fails closed")
}
