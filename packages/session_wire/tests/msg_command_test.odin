package session_wire_tests

import "core:strings"
import "core:testing"
import proto ".."
import codec "../../ipc/codec"

@test
test_session_row_codec_command_roundtrip :: proc(t: ^testing.T) {
	buf: [1024]u8
	w := codec.wire_writer(buf[:])

	orig := proto.Session_Row{
		id       = 42,
		state    = .Running,
		source   = .Osc133,
		process  = "sleep",
		command  = "sleep 5",
		cwd      = "/tmp",
		title    = "sleep 5",
	}
	proto.enc_row(&w, orig)
	testing.expect(t, w.ok, "enc_row succeeds")

	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got := proto.dec_row(&r)
	testing.expect(t, codec.wr_done(&r), "dec_row completes")
	testing.expect_value(t, got.id, orig.id)
	testing.expect_value(t, got.state, orig.state)
	testing.expect_value(t, got.process, orig.process)
	testing.expect_value(t, got.command, orig.command)
	testing.expect_value(t, got.cwd, orig.cwd)
	testing.expect_value(t, got.title, orig.title)

	// Empty command roundtrip
	w_empty := codec.wire_writer(buf[:])
	empty_row := orig
	empty_row.command = ""
	proto.enc_row(&w_empty, empty_row)
	r_empty := codec.wire_reader(codec.wire_bytes_written(&w_empty))
	got_empty := proto.dec_row(&r_empty)
	testing.expect(t, codec.wr_done(&r_empty))
	testing.expect_value(t, got_empty.command, "")
}

@test
test_sanitize_command_limits_and_strips_controls :: proc(t: ^testing.T) {
	dst: [512]u8

	// 1. Empty command
	n0 := proto.sanitize_command(dst[:], "")
	testing.expect_value(t, n0, 0)
	testing.expect_value(t, string(dst[:n0]), "")

	// 2. Control characters dropped (\x00..\x1f, \x7f, \x80..\x9f)
	ctrl_input := "echo\x00 hello\x1b[31m world\x07 \t \x7f \n foo"
	n1 := proto.sanitize_command(dst[:], ctrl_input)
	// \x00, \x1b, \x07, \t, \x7f, \n are dropped (since < 0x20 or == 0x7f)
	testing.expect_value(t, string(dst[:n1]), "echo hello[31m world    foo")

	// 3. Exactly 256 bytes UTF-8 utuh
	long_str := strings.repeat("a", 256, context.temp_allocator)
	n2 := proto.sanitize_command(dst[:], long_str)
	testing.expect_value(t, n2, 256)
	testing.expect_value(t, string(dst[:n2]), long_str)

	// 4. Over 256 bytes capped at 256
	oversized := strings.repeat("b", 300, context.temp_allocator)
	n3 := proto.sanitize_command(dst[:], oversized)
	testing.expect_value(t, n3, 256)
	testing.expect_value(t, string(dst[:n3]), strings.repeat("b", 256, context.temp_allocator))

	// 5. UTF-8 multi-byte cut exactly at boundary
	// "é" is 2 bytes (0xC3 0xA9). 127 "a" + "é" = 129 bytes.
	// 255 "a" + "é" = 257 bytes. Limit 256 must cut BEFORE "é", giving 255 bytes of "a".
	prefix := strings.repeat("a", 255, context.temp_allocator)
	input_multibyte := strings.concatenate({prefix, "é"}, context.temp_allocator)
	n4 := proto.sanitize_command(dst[:], input_multibyte)
	testing.expect_value(t, n4, 255)
	testing.expect_value(t, string(dst[:n4]), prefix)

	// Multi-byte inside 256 limit preserved
	valid_mb := "echo 🚀 salam dunia"
	n5 := proto.sanitize_command(dst[:], valid_mb)
	testing.expect_value(t, string(dst[:n5]), valid_mb)
}
