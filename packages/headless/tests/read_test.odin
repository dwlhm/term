package headless_tests

// H1 (Term core Spec v0, tab headless): READ, SNAPSHOT and ELEMENTS change
// nothing in a session but the element refs ELEMENTS hands out. Thousands of
// reads in a seeded random order leave the terminal's state, the session's
// facts and every row as they were.

import "core:hash"
import "core:math/rand"
import "core:mem"
import "core:strings"
import "core:testing"
import terminal "../../vt"
import grid "../../vt/grid"
import hl ".."

@(private = "file")
READ_SEED :: 0x5EED_0001

@(private = "file")
READS :: 3000

@(private = "file")
READ_HISTORY_MAX :: 64

// A screen with history, a marked command, a link and a dialog-like line.
@(private = "file")
READ_SCREEN :: "\x1b]133;A\x07$ \x1b]133;B\x07make\r\n\x1b]133;C\x07" +
	"line 1\r\nline 2\r\n\x1b]8;;https://x.test\x07link\x1b]8;;\x07\r\n" +
	"\x1b[1m[ OK ]\x1b[0m  [ Cancel ]\r\n\x1b]133;D;0\x07"

@(private = "file")
_fingerprint :: proc(s: ^hl.Session) -> u64 {
	t := &s.term
	h := hash.fnv64a(mem.ptr_to_bytes(t))
	h ~= hash.fnv64a(mem.ptr_to_bytes(&t.parser)) * 31
	g := &t.grid
	for row in -g.history_count ..< g.row_count {
		if gr := grid.grid_get_row(g, row); gr != nil do h = h * 131 ~ hash.fnv64a(mem.slice_to_bytes(gr.cells[:]))
	}
	facts := struct{ gen, input, prompt, status: u64, exited: bool, state: u8 }{
		s.gen, s.input_gen, s.prompt_gen, s.status_gen, hl.session_exited(s), u8(s.sm.state),
	}
	return h ~ hash.fnv64a(mem.ptr_to_bytes(&facts))
}

@(test)
test_H1_reads_change_nothing_but_refs :: proc(t: ^testing.T) {
	s := new(hl.Session)
	defer free(s)
	hl.session_init(s, {cols = 40, rows = 6}, 1, {}, {}, context.allocator)
	defer hl.session_destroy(s)
	for _ in 0 ..< 4 do terminal.terminal_feed_string(&s.term, READ_SCREEN)

	before := _fingerprint(s)
	rand.reset(READ_SEED)
	refs_before := len(s.refs)
	for _ in 0 ..< READS {
		b := strings.builder_make(context.temp_allocator)
		switch rand.int_max(4) {
		case 0: hl.read_screen(s, &b, rand.int_max(READ_HISTORY_MAX))
		case 1: _ = hl.read_last(s, &b)
		case 2: _ = hl.snapshot(s, i64(rand.int_max(READ_HISTORY_MAX)) - 1, rand.int_max(READ_HISTORY_MAX), context.temp_allocator)
		case 3:
			els := hl.elements(s, context.temp_allocator)
			_ = hl.element_refs(s, els, context.temp_allocator)
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, _fingerprint(s), before)
	refs_after := len(s.refs)
	testing.expect(t, refs_after >= refs_before && refs_after <= hl.ELEMENT_REFS_MAX, "refs are only added, up to ELEMENT_REFS_MAX")
	// The same screen numbers its elements the same way again.
	els := hl.elements(s, context.temp_allocator)
	_ = hl.element_refs(s, els, context.temp_allocator)
	testing.expect_value(t, len(s.refs), refs_after)
}
