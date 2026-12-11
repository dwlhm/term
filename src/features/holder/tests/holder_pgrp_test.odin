package feature_holder_tests

// Holder reports foreground pgid transitions via MSG_PROC_INFO before the
// MSG_OUTPUT that saw the new foreground group, and sends nothing while idle
// or while the foreground group is unchanged (G6).

import "core:testing"
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_proc_info_count :: proc(c: ^Client, id: u32) -> (n: int, last: proto.Proc_Info_Msg) {
	for r in c.log {
		if r.kind != proto.MSG_PROC_INFO || r.channel != id do continue
		rd := codec.wire_reader(r.data)
		info := proto.dec_proc_info(&rd)
		if codec.wr_done(&rd) {
			n += 1
			last = info
		}
	}
	return
}

@(test)
test_holder_reports_pgrp_on_output_and_idle_silent :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	client_spawn(c, 1, {"/bin/sh", "-c", "printf 'one\\n'; /bin/sleep 0.1; printf 'two\\n'; /bin/sleep 5"})
	si := client_wait_kind(c, proto.MSG_SPAWNED, 1, 3000)
	testing.expect(t, si >= 0, "SPAWNED")
	testing.expect(t, client_wait_output(c, 1, "two", 3000), "received both outputs")

	pi := client_find(c, proto.MSG_PROC_INFO, 1)
	oi := client_find(c, proto.MSG_OUTPUT, 1)
	testing.expect(t, pi >= 0 && oi >= 0 && pi < oi, "MSG_PROC_INFO precedes first MSG_OUTPUT")

	count_before, last := _proc_info_count(c, 1)
	testing.expect(t, count_before >= 1 && last.pgid > 0, "valid pgid reported")

	// Idle session must not emit unsolicited PROC_INFO (no busy-poll loop, G6).
	client_pump(c, 300)
	count_after, _ := _proc_info_count(c, 1)
	testing.expect_value(t, count_after, count_before)

	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}
