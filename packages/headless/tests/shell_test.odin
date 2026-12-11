package headless_tests

// Hostile and edge input for the shell-reported command line and cwd
// (shell.odin): bounded, no control characters, no half runes.

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import terminal "../../vt"
import hl ".."

@(private = "file")
feed :: proc(sess: ^hl.Terminal_Model, s: string) {
	terminal.terminal_feed_string(&sess.term, s)
}

// _model: a session's terminal model, with no media loader and no hooks.
@(private = "file")
_model :: proc() -> ^hl.Terminal_Model {
	m := new(hl.Terminal_Model)
	hl.model_init(m, {cols = MODEL_COLS, rows = MODEL_ROWS}, MODEL_ID, {}, {}, context.allocator)
	return m
}

@(private = "file")
_model_free :: proc(m: ^hl.Terminal_Model) {
	hl.model_destroy(m)
	free(m)
}

@(private = "file")
MODEL_COLS :: 80
@(private = "file")
MODEL_ROWS :: 24
@(private = "file")
MODEL_ID :: 1

@(private = "file")
no_controls :: proc(s: string) -> bool {
	if !utf8.valid_string(s) do return false
	for r in s do if r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f) do return false
	return true
}

@test
test_shell_command_is_bounded :: proc(t: ^testing.T) {
	sess := _model()
	defer _model_free(sess)

	long := strings.repeat("%C3%BC", 4000, context.temp_allocator) // 8000 bytes of ü decoded
	feed(sess, strings.concatenate({"\x1b]133;A\x07\x1b]133;C;cmdline_url=", long, "\x07"}, context.temp_allocator))
	got := hl.model_shell_command(sess)
	testing.expect(t, len(got) <= hl.SHELL_COMMAND_MAX && len(got) >= hl.SHELL_COMMAND_MAX - 1, "the command is cut at its bound")
	testing.expect(t, utf8.valid_string(got), "no half rune at the cut")

	feed(sess, strings.concatenate({"\x1b]633;E;", strings.repeat("\\x41", 3000, context.temp_allocator), "\x07"}, context.temp_allocator))
	testing.expect_value(t, len(hl.model_shell_command(sess)), hl.SHELL_COMMAND_MAX)
}

@test
test_shell_command_drops_controls :: proc(t: ^testing.T) {
	sess := _model()
	defer _model_free(sess)

	cases := [?]string{
		"\x1b]133;C;cmdline_url=a%1b[31mb%00c%c2%9bd%ffe%\x07",
		"\x1b]133;C;cmdline=$'a\\e[31mb\\x00c\\302\\233d'\\\x07",
		"\x1b]633;E;a\\x1b[31mb\\x00c\\x7fd\\\x07",
	}
	for c in cases {
		feed(sess, "\x1b]133;D\x07\x1b]133;A\x07")
		feed(sess, c)
		got := hl.model_shell_command(sess)
		testing.expectf(t, no_controls(got), "%q: no control characters, got %q", c, got)
		testing.expectf(t, strings.contains(got, "[31m"), "%q keeps the text around them, got %q", c, got)
	}
	// malformed escapes stay as text
	feed(sess, "\x1b]133;D\x07\x1b]133;A\x07\x1b]133;C;cmdline_url=100%zz%4\x07")
	testing.expect_value(t, hl.model_shell_command(sess), "100%zz%4")
	feed(sess, "\x1b]133;D\x07\x1b]133;A\x07\x1b]633;E;a\\xZZ\\q\\x4\x07")
	testing.expect_value(t, hl.model_shell_command(sess), "a\\xZZ\\q\\x4")
}

@test
test_shell_command_lifetime :: proc(t: ^testing.T) {
	sess := _model()
	defer _model_free(sess)

	feed(sess, "\x1b]133;A\x07$ \x1b]633;E;make\x07\x1b]133;C\x07")
	testing.expect_value(t, hl.model_shell_command(sess), "make")
	feed(sess, "\x1b]133;D;0\x07")
	testing.expect_value(t, hl.model_shell_command(sess), "")
	// a secondary prompt keeps the command being entered; a new prompt drops it
	feed(sess, "\x1b]633;E;ls\x07\x1b]133;A;k=s\x07")
	testing.expect_value(t, hl.model_shell_command(sess), "ls")
	feed(sess, "\x1b]133;A\x07")
	testing.expect_value(t, hl.model_shell_command(sess), "")
}

@test
test_vscode_cwd_needs_an_absolute_path :: proc(t: ^testing.T) {
	sess := _model()
	defer _model_free(sess)

	feed(sess, "\x1b]633;P;Cwd=/tmp/\xc3\xbc 100%\x07")
	testing.expect_value(t, hl.model_cwd_path(sess), "/tmp/\xc3\xbc 100%")
	testing.expect_value(t, hl.model_cwd(sess), "file:///tmp/%C3%BC%20100%25")
	for bad in ([]string{"Cwd=relative", "Cwd=", "Cwd=/a\\x00b", "Cwd=C:\\\\x"}) {
		feed(sess, strings.concatenate({"\x1b]633;P;", bad, "\x07"}, context.temp_allocator))
		testing.expectf(t, hl.model_cwd_path(sess) == "/tmp/\xc3\xbc 100%", "%q leaves the cwd", bad)
	}
	feed(sess, strings.concatenate({"\x1b]633;P;Cwd=/", strings.repeat("%", 400, context.temp_allocator), "\x07"}, context.temp_allocator))
	testing.expect_value(t, hl.model_cwd_path(sess), "/tmp/\xc3\xbc 100%") // 1200 bytes encoded: does not fit
}
