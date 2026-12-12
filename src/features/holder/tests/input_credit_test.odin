package feature_holder_tests

// Input credit (WELCOME 3; the link HELLO stays 0.0.2): the holder tells its core how
// many bytes left each session's input queue (MSG_INPUT_TAKEN), so the core
// never sends more than the queue holds and never has to drop a send.

import "core:testing"
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

@(private = "file")
CREDIT_ID :: 3

@(private = "file")
CREDIT_BYTES :: 4000

@(test)
test_holder_reports_the_input_it_took :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	wi := client_wait_kind(c, proto.MSG_WELCOME, 0, 3000)
	if testing.expect(t, wi >= 0, "WELCOME") {
		r := codec.wire_reader(c.log[wi].data)
		w := proto.dec_welcome(&r)
		testing.expect_value(t, w.version, u32(proto.STREAM_PROTO_VERSION))
	}
	client_spawn(c, CREDIT_ID, {"/bin/sh", "-c", "stty raw -echo; cat >/dev/null"})
	_ = client_wait_kind(c, proto.MSG_SPAWNED, CREDIT_ID, 3000)
	payload := make([]u8, CREDIT_BYTES, context.temp_allocator)
	defer free_all(context.temp_allocator)
	for &b in payload do b = 'x'
	client_send(c, proto.MSG_INPUT, CREDIT_ID, payload[:CREDIT_BYTES / 2])
	client_send(c, proto.MSG_INPUT, CREDIT_ID, payload[CREDIT_BYTES / 2:])
	taken := 0
	for _ in 0 ..< 60 {
		client_pump(c, 50)
		taken = 0
		for rec in c.log do if rec.kind == proto.MSG_INPUT_TAKEN && rec.channel == CREDIT_ID {
			r := codec.wire_reader(rec.data)
			taken += int(codec.wr_u32(&r))
		}
		if taken >= CREDIT_BYTES do break
	}
	testing.expect_value(t, taken, CREDIT_BYTES)
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}
