package state_sync_tests

// SS39: one state source. The snapshot (a session read) and a new-epoch frame
// describe the same rows: the same text, the same style, the same cursor and
// the same (line, gen). S2 moves both onto build's row extraction.

import "core:strings"
import "core:testing"
import proto "../../../src/features/session_proto"
import ss ".."

// Norm_Style: one cell's attributes, the way both views can say them.
Norm_Style :: struct {
	kind:    u8, // 0 = default, 1 = palette, 2 = rgb
	idx:     u8,
	rgb:     [3]u8,
	bg_kind: u8,
	bg_idx:  u8,
	bg_rgb:  [3]u8,
	flags:   u8,
	ul:      u8,
}

// SS39_SCRIPT: the program whose screen both views must describe. The line
// ends with CR LF, so the bytes the core reads (a pty turns LF into CR LF)
// are the bytes the local terminal gets.
SS39_SCRIPT :: "printf '\\033[1;31mRED\\033[0m plain\\r\\n\\033[38;2;1;2;3mRGB\\033[0m'; sleep 30"

// SS39_BYTES: what the program prints.
SS39_BYTES :: "\x1b[1;31mRED\x1b[0m plain\r\n\x1b[38;2;1;2;3mRGB\x1b[0m"

// expect_gen_grows: a row whose content changed gets a higher generation.
expect_gen_grows :: proc(t: ^testing.T, r: ^Rig) -> bool {
	before, ok := ss.mirror_row(&r.mirror, 0, 2)
	if !testing.expect(t, ok, "mirror row 2 missing") do return false
	rig_feed(r, "\r\nMORE")
	if _, pumped := rig_pump(t, r); !pumped do return false
	after, found := ss.mirror_row(&r.mirror, 0, 2)
	if !testing.expect(t, found, "mirror row 2 missing") do return false
	return testing.expectf(t, after.gen > before.gen, "row 2 gen %d did not grow past %d", after.gen, before.gen)
}

// expect_snapshot_matches_mirror: every visible row of the mirror reads the
// same as the snapshot row: the same text, the same line and the same style.
expect_snapshot_matches_mirror :: proc(t: ^testing.T, snap: proto.Snapshot, r: ^Rig) -> bool {
	if !testing.expect_value(t, len(snap.screen), r.term.rows) do return false
	for i in 0..<len(snap.screen) {
		row, ok := ss.mirror_row(&r.mirror, 0, i)
		if !testing.expectf(t, ok, "mirror row %d missing", i) do return false
		sr := snap.screen[i]
		if !testing.expect_value(t, row.line, sr.line) do return false
		if !testing.expect_value(t, row_text(row), snap_row_text(sr)) do return false
		if !expect_row_style(t, &r.mirror, row, sr) do return false
	}
	return true
}

// expect_cursor_matches: the mirror shows the cursor the snapshot shows.
expect_cursor_matches :: proc(t: ^testing.T, snap: proto.Snapshot, r: ^Rig) -> bool {
	if !testing.expect_value(t, r.mirror.cursor.row, snap.cursor_row) do return false
	return testing.expect_value(t, r.mirror.cursor.col, snap.cursor_col)
}

// snap_row_text: the text of a snapshot row, its runs joined.
snap_row_text :: proc(sr: proto.Snap_Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	for run in sr.runs do strings.write_string(&b, run.text)
	return strings.to_string(b)
}

// expect_row_style: every cell of the row has the same attributes on both
// sides (colour, style flags and underline shape).
@(private = "file")
expect_row_style :: proc(t: ^testing.T, m: ^ss.Screen_Mirror, row: ss.Row, sr: proto.Snap_Row) -> bool {
	n := min(snap_cells(sr), mirror_cells(row))
	for c in 0..<n {
		a := snap_norm(snap_style_at(sr, c))
		b := mirror_norm(mirror_style_at(m, row, c))
		if a != b {
			testing.expectf(t, false, "cell %d: snapshot %v, mirror %v", c, a, b)
			return false
		}
	}
	return true
}

// snap_cells: the cells a snapshot row covers.
@(private = "file")
snap_cells :: proc(sr: proto.Snap_Row) -> int {
	n := 0
	for run in sr.runs do n += int(run.cells)
	return n
}

// mirror_cells: the cells a mirror row covers.
@(private = "file")
mirror_cells :: proc(row: ss.Row) -> int {
	n := 0
	for run in row.runs do n += int(run.cells)
	return n
}

// snap_style_at: the style of the cell at this column of a snapshot row.
@(private = "file")
snap_style_at :: proc(sr: proto.Snap_Row, cell: int) -> proto.Snap_Style {
	off := 0
	for run in sr.runs {
		if cell < off + int(run.cells) do return run.style
		off += int(run.cells)
	}
	return {}
}

// mirror_style_at: the style of the cell at this column of a mirror row,
// resolved against the mirror's style table.
@(private = "file")
mirror_style_at :: proc(m: ^ss.Screen_Mirror, row: ss.Row, cell: int) -> ss.Style {
	off := 0
	for run in row.runs {
		if cell < off + int(run.cells) do return m.styles[run.style]
		off += int(run.cells)
	}
	return {}
}

// snap_norm: the attributes of a snapshot cell.
@(private = "file")
snap_norm :: proc(s: proto.Snap_Style) -> Norm_Style {
	n: Norm_Style
	n.flags = s.style
	n.ul = s.underline
	// A snapshot does not tell the default foreground (7) from palette 7, nor
	// the default background (0) from palette 0.
	if s.has_fg_rgb { n.kind = 2; n.rgb = s.fg_rgb } else if s.fg != 7 { n.kind = 1; n.idx = s.fg }
	if s.has_bg_rgb { n.bg_kind = 2; n.bg_rgb = s.bg_rgb } else if s.bg != 0 { n.bg_kind = 1; n.bg_idx = s.bg }
	return n
}

// mirror_norm: the attributes of a mirror cell.
@(private = "file")
mirror_norm :: proc(s: ss.Style) -> Norm_Style {
	n: Norm_Style
	n.flags = transmute(u8) s.flags
	n.ul = u8(s.underline)
	n.kind, n.idx, n.rgb = color_norm(s.fg, 7)
	n.bg_kind, n.bg_idx, n.bg_rgb = color_norm(s.bg, 0)
	return n
}

// color_norm: the colour of a cell, the default and its own palette index
// (7 fg, 0 bg) alike, as a snapshot has them.
@(private = "file")
color_norm :: proc(c: ss.Color, default_index: u8) -> (kind: u8, idx: u8, rgb: [3]u8) {
	#partial switch c.kind {
	case .Palette:
		if c.index != default_index { return 1, c.index, c.rgb }
	case .Rgb:
		return 2, c.index, c.rgb
	}
	return 0, 0, {}
}
