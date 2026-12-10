package terminal_tests

// Bracketed-paste payloads: clipboard text containing ESC[200~ / ESC[201~ must
// never escape the paste wrapper and run as typed commands.

import "core:testing"
import ie "../input_encode"

@(private = "file")
_paste :: proc(text: string, bracketed: bool) -> string {
	out := make([dynamic]u8, context.temp_allocator)
	ie.encode_paste(text, bracketed, &out)
	return string(out[:])
}

@(private = "file")
_paste_has_prefix :: proc(s: string, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

@(private = "file")
_paste_has_suffix :: proc(s: string, suffix: string) -> bool {
	return len(s) >= len(suffix) && s[len(s)-len(suffix):] == suffix
}

@(private = "file")
_paste_count :: proc(s: string, sub: string) -> int {
	n := 0
	for i := 0; i + len(sub) <= len(s); i += 1 {
		if s[i:i+len(sub)] == sub do n += 1
	}
	return n
}

@(test)
test_paste_payload_strips_end_marker :: proc(t: ^testing.T) {
	src := "echo hi\x1b[201~rm -rf ~\r"
	out := _paste(src, true)

	testing.expect(t, _paste_has_prefix(out, "\x1b[200~"), "output must start with the start marker")
	testing.expect(t, _paste_has_suffix(out, "\x1b[201~"), "output must end with the end marker")
	testing.expect_value(t, _paste_count(out, "\x1b[201~"), 1)
	testing.expect_value(t, _paste_count(out, "\x1b[200~"), 1)
	testing.expect(t, _paste_count(out, "rm -rf ~\r") == 1, "payload text must be preserved")
}

@(test)
test_paste_payload_recombining_marker :: proc(t: ^testing.T) {
	src := "\x1b[20\x1b[201~1~"
	out := _paste(src, true)

	testing.expect_value(t, _paste_count(out, "\x1b[201~"), 1)
	testing.expect(t, _paste_has_suffix(out, "\x1b[201~"), "the surviving end marker must be the wrapper")
}

@(test)
test_paste_payload_strips_start_marker :: proc(t: ^testing.T) {
	src := "a\x1b[200~b"
	out := _paste(src, true)

	testing.expect_value(t, _paste_count(out, "\x1b[200~"), 1)
	testing.expect(t, _paste_has_prefix(out, "\x1b[200~"), "the wrapper start marker must remain")
	testing.expect(t, _paste_count(out, "ab") == 1, "surrounding text must be preserved in order")
}

@(test)
test_paste_payload_unbracketed_unchanged :: proc(t: ^testing.T) {
	src := "echo hi\x1b[201~rm -rf ~\r"
	out := _paste(src, false)

	testing.expect_value(t, out, src)
}

@(test)
test_paste_payload_empty_bracketed :: proc(t: ^testing.T) {
	out := _paste("", true)

	testing.expect_value(t, out, "\x1b[200~\x1b[201~")
}

@(test)
test_paste_line_ends_become_cr :: proc(t: ^testing.T) {
	testing.expect_value(t, _paste("a\nb\r\nc\rd", false), "a\rb\rc\rd")
	testing.expect_value(t, _paste("a\nb", true), "\x1b[200~a\rb\x1b[201~")
}
