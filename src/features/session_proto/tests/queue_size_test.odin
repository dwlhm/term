package feature_session_proto_tests

import "core:strings"
import "core:testing"
import proto ".."
import ipc "../../../../packages/ipc"

// queue_task_summary_size is what enc_queue_task_summary writes: a claim
// sizes its answer with it before it claims anything.
@(test)
test_queue_task_summary_size_matches_its_encoding :: proc(t: ^testing.T) {
	buf: [64 * 1024]u8
	for principal in ([]string{"", "local", "ssh:laptop"}) {
		for n in ([]int{0, 1, 300, proto.QUEUE_TEXT_MAX}) {
			m := proto.Queue_Task_Summary{session = 3, seq = 9, state = .Claimed, urgency = .High, claimer_session = 4, claimer_principal = principal, msg_count = 2, text = strings.repeat("x", n, context.temp_allocator)}
			w := ipc.wire_writer(buf[:])
			proto.enc_queue_task_summary(&w, m)
			testing.expectf(t, w.ok && len(ipc.wire_bytes_written(&w)) == proto.queue_task_summary_size(m), "principal %q, text %d bytes", principal, n)
		}
	}
}
