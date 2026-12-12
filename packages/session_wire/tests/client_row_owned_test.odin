package session_wire_tests

// A decoded Client_Row owns everything it holds: a reader's buffer is an
// ipc Answer body, valid only until the client's next call (close too), and
// termd grant ls prints the rows after it closed (a SIGSEGV on Linux when
// principal pointed into the freed body).

import "core:testing"
import proto ".."
import codec "../../ipc/codec"

@(test)
test_client_row_outlives_its_buffer :: proc(t: ^testing.T) {
	buf: [256]u8
	w := codec.wire_writer(buf[:])
	attaches := [1]proto.Client_Attach{{session = 7, observe = true, frames = false}}
	proto.enc_client_row(&w, {id = 3, role = .Cli, principal = "peer", idle_s = 1, attaches = attaches[:], remote = true})
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	row := proto.dec_client_row(&r)
	testing.expect(t, r.ok)
	for &b in buf do b = 0xEE // the body is gone
	testing.expect_value(t, row.principal, "peer")
	testing.expect_value(t, len(row.attaches), 1)
	testing.expect_value(t, row.attaches[0].session, 7)
	free_all(context.temp_allocator)
}
