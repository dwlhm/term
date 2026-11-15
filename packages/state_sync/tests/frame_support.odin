package state_sync_tests

// Helpers shared by the State Sync v1 contract tests: deterministic feeds and
// assertions that compare the emitted frame/mirror against the core terminal.

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import ss ".."
import terminal "../../../src/core/terminal"

// feed_random_mix writes a seeded mix of printable text, SGR (palette and
// 38;2 truecolor, bold/italic/underline), CR LF and CSI H moves.
@(private)
feed_random_mix :: proc(r: ^Rig) {
	rand.reset(0x551)
	seqs := [?]string{
		"\x1b[0m", "\x1b[1m", "\x1b[3m", "\x1b[4m", "\x1b[7m",
		"\x1b[31m", "\x1b[38;5;45m", "\x1b[48;5;17m", "\x1b[38;2;10;20;30m",
	}
	words := [?]string{"alpha ", "beta ", "gamma ", "delta ", "seq ", "1 2 3 "}
	for _ in 0 ..< 120 {
		switch rand.int_max(5) {
		case 0:
			rig_feed(r, seqs[rand.int_max(len(seqs))])
		case 1:
			rig_feed(r, words[rand.int_max(len(words))])
		case 2:
			rig_feed(r, "\r\n")
		case 3:
			row, col := 1 + rand.int_max(24), 1 + rand.int_max(80)
			rig_feed(r, fmt.tprintf("\x1b[%d;%dH", row, col))
		case:
			rig_feed(r, "0123456789")
		}
	}
}

@(private)
feed_numbered_lines :: proc(r: ^Rig, count: int) {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	for i in 0 ..< count do fmt.sbprintf(&b, "line %d\r\n", i)
	rig_feed(r, strings.to_string(b))
}

@(private)
style_rgb :: proc(i: int) -> [3]u8 {
	return {u8(i & 0xFF), u8((i >> 8) & 0xFF), u8((i >> 16) & 0xFF)}
}

// run_style_at finds the run whose cells cover col (cells, not bytes, address
// a run) and resolves its style id against the mirror's table.
@(private)
run_style_at :: proc(m: ^ss.Screen_Mirror, row: ss.Row, col: int) -> (style: ss.Style, ok: bool) {
	off := 0
	for run in row.runs {
		width := int(run.cells)
		if col >= off && col < off + width do return m.styles[run.style]
		off += width
	}
	return {}, false
}

// expect_cell_style: the mirror run covering (row, col) has the same style
// flags as the core cell, and its colour matches the core's palette index or
// direct truecolor.
@(private)
expect_cell_style :: proc(t: ^testing.T, r: ^Rig, row, col: int) -> bool {
	c := terminal.terminal_get_cell(&r.term, row, col)
	dc := terminal.terminal_get_direct_color(&r.term, row, col)
	mr, row_ok := ss.mirror_row(&r.mirror, 0, row)
	if !row_ok {
		testing.expectf(t, false, "mirror row %d missing", row)
		return false
	}
	st, style_ok := run_style_at(&r.mirror, mr, col)
	if !style_ok {
		testing.expectf(t, false, "no mirror run covers %d,%d", row, col)
		return false
	}
	if st.flags != c.style {
		testing.expectf(t, false, "cell %d,%d flags %v, want %v", row, col, st.flags, c.style)
		return false
	}
	if dc.has_fg {
		if st.fg.kind != .Rgb || st.fg.rgb != dc.fg {
			testing.expectf(t, false, "cell %d,%d fg %v, want rgb %v", row, col, st.fg, dc.fg)
			return false
		}
	} else if c.fg != 7 {
		if st.fg.kind != .Palette || st.fg.index != c.fg {
			testing.expectf(t, false, "cell %d,%d fg %v, want palette %d", row, col, st.fg, c.fg)
			return false
		}
	}
	return true
}

// expect_full_frame pumps one round trip and checks the frame starts a new
// epoch and carries every visible row of grid 0 in changed.
@(private)
expect_full_frame :: proc(t: ^testing.T, r: ^Rig, want_epoch: ss.Epoch) -> bool {
	f, ok := rig_pump(t, r)
	if !ok do return false
	testing.expect_value(t, f.epoch, want_epoch)
	if f.epoch != want_epoch do return false
	if len(f.views) != 1 {
		testing.expectf(t, false, "want 1 view, got %d", len(f.views))
		return false
	}
	v := f.views[0]
	if v.grid != 0 || len(v.changed) != int(v.rows) {
		testing.expectf(t, false, "full frame: grid %d, %d of %d rows", v.grid, len(v.changed), v.rows)
		return false
	}
	seen := make([]bool, int(v.rows), context.temp_allocator)
	defer delete(seen, context.temp_allocator)
	for row in v.changed {
		i := int(row.line - v.top_line)
		if i < 0 || i >= int(v.rows) || seen[i] {
			testing.expectf(t, false, "changed line %d outside %d..<%d", row.line, v.top_line, v.top_line + ss.Line(v.rows))
			return false
		}
		seen[i] = true
	}
	return true
}
