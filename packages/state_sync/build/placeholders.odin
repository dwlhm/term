package state_sync_build

// Kitty Unicode placeholders resolved in the core (D10): a program (often
// behind tmux) prints U+10EEEE cells whose colour names the image and whose
// diacritics name the image row and column; clients get explicit placements,
// one per run of cells showing consecutive columns of one image row.

import "core:hash/xxhash"
import ss ".."
import terminal "../../../src/core/terminal"
import extension "../../../src/core/terminal/extension"
import grid "../../../src/core/terminal/grid"

@(private = "file")
_Ph :: struct {
	ok:       bool,
	id:       u32, // the image id from the colour, before the high byte
	row, col: int,
	high:     u32,
}

@(private = "file")
_Run :: struct {
	ph:    _Ph,
	start: int, // its first cell's column
	n:     int,
}

// _virtual_places appends what the placeholders on grid 0's visible rows show.
@(private)
_virtual_places :: proc(t: ^terminal.Terminal, ks: ^extension.Kitty_Extension, out: ^[dynamic]ss.Placement) {
	any_virtual := false
	for &img in ks.images do if img.is_virtual && _has_image(ks, img.id) do any_virtual = true
	if !any_virtual do return
	g := &t.grid
	for row in 0 ..< g.row_count {
		gr := grid.grid_get_row(g, row)
		if gr == nil do continue
		prev: _Ph
		run: _Run
		for c in 0 ..< min(len(gr.cells), g.col_count) {
			ph := _placeholder(t, gr, c, prev)
			if ph.ok && run.n > 0 && ph.id == run.ph.id && ph.high == run.ph.high && ph.row == run.ph.row && ph.col == run.ph.col + run.n {
				run.n += 1
			} else {
				_flush(t, ks, run, row, out)
				run = {ph = ph, start = c, n = 1} if ph.ok else {}
			}
			prev = ph
		}
		_flush(t, ks, run, row, out)
	}
}

// _placeholder reads cell c. Missing diacritics continue the cell on its
// left as kitty does: same row, the next column, the same high byte.
@(private = "file")
_placeholder :: proc(t: ^terminal.Terminal, gr: ^grid.Row, c: int, prev: _Ph) -> (ph: _Ph) {
	cell := gr.cells[c]
	runes: []rune
	if .Has_Egc in cell.flags do runes = terminal.terminal_get_egc_runes(t, cell.char)
	else do runes = {cell.char}
	if len(runes) == 0 || runes[0] != extension.KITTY_PLACEHOLDER do return
	ph.ok = true
	ph.id = u32(cell.fg)
	if .Has_Direct_Color in cell.flags && c < len(gr.direct_colors) && gr.direct_colors[c].has_fg {
		rgb := gr.direct_colors[c].fg
		ph.id = u32(rgb[0]) << 16 | u32(rgb[1]) << 8 | u32(rgb[2])
	}
	marks: [3]int = {-1, -1, -1}
	for r, i in runes[1:] {
		if i >= 3 do break
		marks[i] = extension.kitty_diacritic_number(r)
	}
	follows := prev.ok && prev.id == ph.id
	switch {
	case marks[0] < 0 && follows:
		ph.row, ph.col, ph.high = prev.row, prev.col + 1, prev.high
	case marks[0] < 0:
	case marks[1] < 0:
		ph.row = marks[0]
		if follows && prev.row == ph.row do ph.col, ph.high = prev.col + 1, prev.high
	case:
		ph.row, ph.col = marks[0], marks[1]
		if marks[2] >= 0 do ph.high = u32(marks[2])
		else if follows && prev.row == ph.row && prev.col + 1 == ph.col do ph.high = prev.high
	}
	return
}

// _flush adds the run's placement: the image cells it shows, clipped to the
// image's virtual placement (cols x rows cells over the whole image).
@(private = "file")
_flush :: proc(t: ^terminal.Terminal, ks: ^extension.Kitty_Extension, run: _Run, row: int, out: ^[dynamic]ss.Placement) {
	if run.n == 0 do return
	id := run.ph.id | run.ph.high << 24
	img: ^extension.Kitty_Image
	for &i in ks.images do if i.id == id && i.is_virtual && _has_image(ks, id) do img = &i
	if img == nil || img.cols <= 0 || img.rows <= 0 || run.ph.row >= img.rows || run.ph.col >= img.cols do return
	n := min(run.n, img.cols - run.ph.col)
	x0, x1 := run.ph.col * img.width / img.cols, (run.ph.col + n) * img.width / img.cols
	y0, y1 := run.ph.row * img.height / img.rows, (run.ph.row + 1) * img.height / img.rows
	if x1 <= x0 || y1 <= y0 do return
	pl := ss.Placement{
		image = id, line = t.grid.scrolled + ss.Line(row), col = u16(run.start), cols = u16(n), rows = 1,
		src = {u32(x0), u32(y0), u32(x1 - x0), u32(y1 - y0)},
	}
	key := _u32s(0xFFFF_FFFF, pl.image, u32(pl.line), u32(pl.line >> 32), u32(pl.col), u32(pl.cols), pl.src[0], pl.src[1], pl.src[2], pl.src[3])
	pl.id = u32(xxhash.XXH3_64_default(key)) | 1 // never 0
	append(out, pl)
}
