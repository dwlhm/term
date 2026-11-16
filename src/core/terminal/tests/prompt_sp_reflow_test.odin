package terminal_tests

// zsh's PROMPT_SP: after output with no final newline it prints an inverse
// "%", then COLUMNS-1 spaces, which soft-wrap into the next row, then CR and
// the prompt there. That wrap is padding, not text: once the prompt's command
// ran (its prompt rows are no longer marked), a resize must still not pull
// that prompt up onto the "%" row.

import "core:strings"
import "core:testing"
import term "../"

@(private = "file")
_row_text :: proc(t: ^term.Terminal, row: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for col in 0 ..< t.cols do strings.write_rune(&b, rune(term.terminal_get_cell(t, row, col).char))
	return strings.trim_right(strings.to_string(b), " ")
}

@(test)
test_prompt_sp_padding_survives_widening :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 10, 20)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]133;A\x07$ \x1b]133;B\x07printf x\r\n\x1b]133;C\x07output")
	term.terminal_feed_string(&tm, "\x1b]133;D;0\x07\x1b[7m%\x1b[0m")
	term.terminal_feed_string(&tm, strings.repeat(" ", 19, context.temp_allocator))
	// The next prompt, then its command runs: the prompt rows lose their mark.
	term.terminal_feed_string(&tm, "\r\x1b]133;A\x07$ \x1b]133;B\x07ls\r\n\x1b]133;C\x07a b\r\n\x1b]133;D;0\x07")
	for cols in ([]int{30, 25, 40}) {
		term.terminal_resize(&tm, 10, cols)
		for row in 0 ..< tm.rows {
			text := _row_text(&tm, row)
			if !strings.contains(text, "%") do continue
			testing.expectf(t, !strings.contains(text, "$"), "cols %d, row %d joins the prompt onto the %%: %q", cols, row, text)
		}
	}
}
