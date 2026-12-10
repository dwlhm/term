package feature_session_proto_tests

// CREATE carries an optional notify id after the model version (wire 0.14.0).
// Old bodies stop at the model and decode as notify = 0.

import "core:testing"
import ipc "../../../../packages/ipc"
import proto ".."
import ss "../../../../packages/state_sync"

@(private = "file")
_spec :: proc() -> proto.Spawn_Msg {
	spec := proto.Spawn_Msg{name = "child", argc = 2, cwd = "/tmp", size = {cols = 80, rows = 24}}
	spec.argv[0], spec.argv[1] = "/bin/sh", "-c"
	return spec
}

@(private = "file")
_create_body :: proc(buf: []u8, notify: u32, with_tail: bool) -> []u8 {
	spec := _spec()
	w := ipc.wire_writer(buf)
	proto.enc_spawn(&w, &spec)
	if with_tail {
		proto.enc_create_tail(&w, {model = ss.model_pack(ss.MODEL_VERSION), notify = notify})
	}
	return ipc.wire_bytes_written(&w)
}

@(test)
test_create_notify_roundtrip :: proc(t: ^testing.T) {
	buf: [1024]u8
	body := _create_body(buf[:], 42, true)
	r := ipc.wire_reader(body)
	m := proto.dec_create(&r)
	testing.expect(t, ipc.wr_done(&r), "the whole CREATE body decodes")
	testing.expect_value(t, m.notify, u32(42))
	testing.expect_value(t, m.model, ss.model_pack(ss.MODEL_VERSION))
	testing.expect_value(t, m.spec.name, "child")

	raw_buf: [1024]u8
	w := ipc.wire_writer(raw_buf[:])
	spec := _spec()
	proto.enc_spawn(&w, &spec)
	testing.expect_value(t, string(m.raw), string(ipc.wire_bytes_written(&w)))
}

@(test)
test_create_without_tail_has_no_notify :: proc(t: ^testing.T) {
	buf: [1024]u8
	body := _create_body(buf[:], 0, false)
	r := ipc.wire_reader(body)
	m := proto.dec_create(&r)
	testing.expect(t, ipc.wr_done(&r), "the old body still decodes")
	testing.expect_value(t, m.notify, u32(0))
	testing.expect_value(t, m.model, u32(0))
}

@(test)
test_create_rejects_truncated_notify :: proc(t: ^testing.T) {
	buf: [1024]u8
	body := _create_body(buf[:], 42, true)
	// A body cut at a field boundary is a valid older shape; only a partial
	// notify (or model) field is corrupt.
	for cut in len(body) - 3 ..< len(body) {
		r := ipc.wire_reader(body[:cut])
		_ = proto.dec_create(&r)
		testing.expectf(t, !ipc.wr_done(&r), "partial notify at %d must fail", cut)
	}
}
