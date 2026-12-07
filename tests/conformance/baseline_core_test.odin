package conformance

// Core tier of terminfo.dev's "Terminal Baseline 2026" (BASELINE.md, Core):
// the rows no other suite checks. terminfo.dev only scopes the feature; each
// case's behaviour comes from the spec named in `spec`:
//   ECMA-48 5th ed. — https://ecma-international.org/publications-and-standards/standards/ecma-48/
//   xterm ctlseqs   — https://invisible-island.net/xterm/ctlseqs/ctlseqs.html
//   VT510 manual    — https://vt100.net/docs/vt510-rm/
//   VT100 User Guide, Table 3-9 (Special Graphics) — https://vt100.net/docs/vt100-ug/chapter3.html
//   WHATWG Encoding, UTF-8 decoder — https://encoding.spec.whatwg.org/#utf-8-decoder
//   UAX #11 East Asian Width — https://www.unicode.org/reports/tr11/
//
// The spawn environment (TERM, COLORTERM, TERM_PROGRAM) is not reachable from
// a Ctx: src/platform/pty/tests/pty_raw_test.odin checks it where it is built.

import "core:fmt"
import "core:strings"
import "core:testing"
import terminal "../../src/core/terminal"
import cell "../../src/core/terminal/cell"

@(private = "file")
at :: proc(c: ^Ctx, row, col: int) -> cell.Semantic_Cell { return terminal.terminal_get_cell(&c.sess.term, row, col) }

@(private = "file")
dc :: proc(c: ^Ctx, row, col: int) -> cell.Direct_Color { return terminal.terminal_get_direct_color(&c.sess.term, row, col) }

// runes: the characters of row's first n columns, skipping the right half of
// a wide character, so a case does not depend on how wide each one is.
@(private = "file")
runes :: proc(c: ^Ctx, row, n: int) -> []rune {
	out := make([dynamic]rune, context.temp_allocator)
	for col in 0..<n {
		a := at(c, row, col)
		if .Wide_Continuation in a.flags do continue
		append(&out, a.char)
	}
	return out[:]
}

@(private = "file")
runes_are :: proc(c: ^Ctx, row: int, want: []rune) -> bool {
	got := runes(c, row, len(want) * 2)[:]
	ok := len(got) >= len(want)
	if ok {
		for r, i in want {
			if got[i] != r { ok = false; break }
		}
	}
	if !ok do c.why = fmt.tprintf("got %v, want %v", got[:min(len(got), len(want) + 2)], want)
	return ok
}

// same_pen: a and b carry the same colours and attributes (the character aside).
@(private = "file")
same_pen :: proc(c: ^Ctx, ar, ac, br, bc: int) -> bool {
	a, b := at(c, ar, ac), at(c, br, bc)
	ad, bd := dc(c, ar, ac), dc(c, br, bc)
	pen :: proc(x: cell.Semantic_Cell, d: cell.Direct_Color) -> (u8, u8, cell.Style_Flags, bool, bool, cell.Underline_Style) {
		direct := .Has_Direct_Color in x.flags
		return x.fg, x.bg, x.style, direct && d.has_fg, direct && d.has_bg, cell.cell_underline_style(x, d)
	}
	a1, a2, a3, a4, a5, a6 := pen(a, ad)
	b1, b2, b3, b4, b5, b6 := pen(b, bd)
	ok := a1 == b1 && a2 == b2 && a3 == b3 && a4 == b4 && a5 == b5 && a6 == b6 && .Has_Underline_Decor not_in b.flags
	if !ok do c.why = fmt.tprintf("cell %v %v vs %v %v", a, ad, b, bd)
	return ok
}

// fill writes `ch` at column 0 of every row.
@(private = "file")
fill :: proc(c: ^Ctx, ch: string) {
	for r in 1..=24 do feed(c, fmt.tprintf("\x1b[%d;1H%s", r, ch))
}

@(private = "file")
history :: proc(c: ^Ctx) -> int { return terminal.terminal_history_count(&c.sess.term) }

// lines prints n lines "L0".."L<n-1>", each ended by CR LF.
@(private = "file")
lines :: proc(c: ^Ctx, n: int) {
	for i in 0..<n do feed(c, fmt.tprintf("L%d\r\n", i))
}

@(private = "file")
row_starts :: proc(c: ^Ctx, row: int, want: string) -> bool {
	b := strings.builder_make(context.temp_allocator)
	for col in 0..<len(want) do strings.write_rune(&b, at(c, row, col).char)
	got := strings.to_string(b)
	if got != want do c.why = fmt.tprintf("row %d: %s", row, fmt_q(got, want))
	return got == want
}

BASELINE_SGR_CASES := [?]Case{
	{id = "core.sgr.4-underline", spec = "SGR 4: singly underlined (ECMA-48 8.3.117)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4mX")
		return .Underline in at(c, 0, 0).style && cell.cell_underline_style(at(c, 0, 0), dc(c, 0, 0)) == .Single
	}},
	{id = "core.sgr.30-37", spec = "SGR 30-37: foreground colour 0-7 (ECMA-48 8.3.117; xterm ctlseqs: Set foreground color to Black..White)", run = proc(c: ^Ctx) -> bool {
		for n in 0..<8 do feed(c, fmt.tprintf("\x1b[%dmX", 30 + n))
		for n in 0..<8 do if at(c, 0, n).fg != u8(n) || .Has_Direct_Color in at(c, 0, n).flags {
			c.why = fmt.tprintf("SGR %d: fg %d", 30 + n, at(c, 0, n).fg)
			return false
		}
		return true
	}},
	{id = "core.sgr.40-47", spec = "SGR 40-47: background colour 0-7 (ECMA-48 8.3.117; xterm ctlseqs: Set background color to Black..White)", run = proc(c: ^Ctx) -> bool {
		for n in 0..<8 do feed(c, fmt.tprintf("\x1b[%dmX", 40 + n))
		for n in 0..<8 do if at(c, 0, n).bg != u8(n) || .Has_Direct_Color in at(c, 0, n).flags {
			c.why = fmt.tprintf("SGR %d: bg %d", 40 + n, at(c, 0, n).bg)
			return false
		}
		return true
	}},
	{id = "core.sgr.39", spec = "SGR 39: default foreground, as a cell never coloured (ECMA-48 8.3.117; xterm ctlseqs: Set foreground color to default (original))", run = proc(c: ^Ctx) -> bool {
		feed(c, "D\x1b[31m\x1b[39mX\x1b[38;2;1;2;3m\x1b[39mY\x1b[38;5;200m\x1b[39mZ")
		return same_pen(c, 0, 0, 0, 1) && same_pen(c, 0, 0, 0, 2) && same_pen(c, 0, 0, 0, 3)
	}},
	{id = "core.sgr.49", spec = "SGR 49: default background, as a cell never coloured (ECMA-48 8.3.117; xterm ctlseqs: Set background color to default (original))", run = proc(c: ^Ctx) -> bool {
		feed(c, "D\x1b[41m\x1b[49mX\x1b[48;2;1;2;3m\x1b[49mY")
		return same_pen(c, 0, 0, 0, 1) && same_pen(c, 0, 0, 0, 2)
	}},
	{id = "core.sgr.37-apart-from-39", spec = "SGR 37 (White) is a colour of its own, not the default foreground of SGR 39 (xterm ctlseqs: 37 White, 39 default (original))",
	 gap = "one palette byte per colour: fg 7 is both White and the default, so SGR 37 cells take the default (renderer terminal_colors.odin:117; OSC 10 reports c6d0f0, palette 7 is bac2de)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[37mA\x1b[39mB")
		return !same_pen(c, 0, 0, 0, 1)
	}},
	{id = "core.sgr.40-apart-from-49", spec = "SGR 40 (Black) is a colour of its own, not the default background of SGR 49 (xterm ctlseqs: 40 Black, 49 default (original))",
	 gap = "one palette byte per colour: bg 0 is both Black and the default, so SGR 40 cells show the default background (renderer terminal_colors.odin:118)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[40mA\x1b[49mB")
		return !same_pen(c, 0, 0, 0, 1)
	}},
	{id = "core.sgr.0-reset-all", spec = "SGR 0: default rendition, every attribute and colour off (ECMA-48 8.3.117: cancels the effect of any preceding SGR)", run = proc(c: ^Ctx) -> bool {
		feed(c, "D\x1b[1;2;3;4;5;7;8;9;31;42m\x1b[0mX\x1b[38;2;1;2;3;48;2;4;5;6;4:3;58;2;9;9;9m\x1b[0mY")
		return same_pen(c, 0, 0, 0, 1) && same_pen(c, 0, 0, 0, 2)
	}},
	{id = "core.sgr.empty-is-0", spec = "CSI m: an omitted parameter is 0 (ECMA-48 5.4.2; 8.3.117 default 0)", run = proc(c: ^Ctx) -> bool {
		feed(c, "D\x1b[1;4;7;31;42mx\x1b[mX")
		return same_pen(c, 0, 0, 0, 2)
	}},
	{id = "core.sgr.0-in-list", spec = "0 inside a list clears what came before it, later parameters still apply (ECMA-48 8.3.117: parameters in order)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;3;31;42;0;4mX")
		a := at(c, 0, 0)
		return a.style == {.Underline} && a.fg == cell.CELL_DEFAULT.fg && a.bg == cell.CELL_DEFAULT.bg
	}},
	{id = "core.sgr.0-then-text", spec = "after SGR 0 new text has no attribute of the old pen (ECMA-48 8.3.117)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;4;7;9;33;44mA\x1b[0mB")
		return .Bold in at(c, 0, 0).style && at(c, 0, 1).style == {} && at(c, 0, 1).fg == cell.CELL_DEFAULT.fg && at(c, 0, 1).bg == cell.CELL_DEFAULT.bg
	}},
}

BASELINE_SCREEN_CASES := [?]Case{
	{id = "core.dectcem.hide-show", spec = "CSI ? 25 l hides the cursor, CSI ? 25 h shows it (VT510 DECTCEM)", run = proc(c: ^Ctx) -> bool {
		_, _, v0 := terminal.terminal_cursor_style(&c.sess.term)
		feed(c, "\x1b[?25l")
		_, _, v1 := terminal.terminal_cursor_style(&c.sess.term)
		feed(c, "\x1b[?25h")
		_, _, v2 := terminal.terminal_cursor_style(&c.sess.term)
		return v0 && !v1 && v2
	}},
	{id = "core.dectcem.decrqm", spec = "DECRQM ?25 reports set (1) or reset (2) (VT510 DECRQM, DECTCEM)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?25l")
		if !expect_reply(c, "\x1b[?25$p", "\x1b[?25;2$y") do return false
		feed(c, "\x1b[?25h")
		return expect_reply(c, "\x1b[?25$p", "\x1b[?25;1$y")
	}},
	// BCE: TERM=xterm-256color advertises `bce` (terminfo(5): screen erased
	// with background color), so erasing must fill with the current background.
	{id = "core.bce.el", spec = "EL 0/1/2 erase with the current background (xterm-256color terminfo bce; ECMA-48 8.3.41)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;5H\x1b[41m\x1b[K\x1b[2;5H\x1b[42m\x1b[1K\x1b[3;5H\x1b[43m\x1b[2K\x1b[0m")
		return at(c, 0, 79).bg == 1 && at(c, 0, 4).bg == 1 && at(c, 0, 3).bg != 1 &&
			at(c, 1, 0).bg == 2 && at(c, 1, 4).bg == 2 && at(c, 1, 5).bg != 2 &&
			at(c, 2, 0).bg == 3 && at(c, 2, 79).bg == 3
	}},
	{id = "core.bce.ed", spec = "ED 0/1/2 erase with the current background (xterm-256color terminfo bce; ECMA-48 8.3.39)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[44m\x1b[2J\x1b[0m")
		all := at(c, 0, 0).bg == 4 && at(c, 23, 79).bg == 4
		feed(c, "\x1b[0m\x1b[2J\x1b[12;40H\x1b[45m\x1b[J\x1b[0m")
		below := at(c, 11, 39).bg == 5 && at(c, 23, 0).bg == 5 && at(c, 11, 38).bg != 5
		feed(c, "\x1b[2J\x1b[12;40H\x1b[46m\x1b[1J\x1b[0m")
		above := at(c, 0, 0).bg == 6 && at(c, 11, 39).bg == 6 && at(c, 11, 40).bg != 6
		return all && below && above
	}},
	{id = "core.bce.direct", spec = "erasing keeps a direct (24-bit) background too (xterm-256color terminfo bce)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[48;2;1;2;3m\x1b[K\x1b[0m")
		d := dc(c, 0, 40)
		return .Has_Direct_Color in at(c, 0, 40).flags && d.has_bg && d.bg == {1, 2, 3}
	}},
	{id = "core.ed.ignores-region-below", spec = "ED 0 inside a scroll region erases to the end of the display, not of the region (VT510 ED: from the cursor through the end of the display)", run = proc(c: ^Ctx) -> bool {
		fill(c, "R")
		feed(c, "\x1b[5;10r\x1b[7;1H\x1b[J")
		return at(c, 5, 0).char == 'R' && at(c, 6, 0).char == ' ' && at(c, 12, 0).char == ' ' && at(c, 23, 0).char == ' '
	}},
	{id = "core.ed.ignores-region-above", spec = "ED 1 inside a scroll region erases from the start of the display (VT510 ED: from the beginning of the display through the cursor)", run = proc(c: ^Ctx) -> bool {
		fill(c, "R")
		feed(c, "\x1b[5;10r\x1b[7;1H\x1b[1J")
		return at(c, 0, 0).char == ' ' && at(c, 3, 0).char == ' ' && at(c, 6, 0).char == ' ' && at(c, 7, 0).char == 'R'
	}},
	{id = "core.ed.2-ignores-region", spec = "ED 2 inside a scroll region erases the whole display and leaves the cursor (VT510 ED 2)", run = proc(c: ^Ctx) -> bool {
		fill(c, "R")
		feed(c, "\x1b[5;10r\x1b[7;3H\x1b[2J")
		row, col := cursor(c)
		return at(c, 0, 0).char == ' ' && at(c, 23, 0).char == ' ' && row == 6 && col == 2
	}},
	{id = "core.scrollback.accumulates", spec = "lines scrolled off the top of a full screen are kept as scrollback, oldest first (xterm saveLines)", run = proc(c: ^Ctx) -> bool {
		lines(c, 30)
		h := history(c)
		if h != 7 { c.why = fmt.tprintf("history %d, want 7", h); return false }
		return row_starts(c, -7, "L0") && row_starts(c, -1, "L6") && row_starts(c, 0, "L7")
	}},
	{id = "core.scrollback.total-lines", spec = "scrollback plus the screen hold every line written while within the limit (xterm saveLines)", run = proc(c: ^Ctx) -> bool {
		lines(c, 200)
		h := history(c)
		// 200 lines and the empty line the cursor is on.
		if h + 24 != 201 { c.why = fmt.tprintf("history %d + 24 rows, want 201", h); return false }
		return row_starts(c, -h, "L0 ") && row_starts(c, 22, "L199")
	}},
	{id = "core.alt.no-scrollback", spec = "the alternate screen keeps no saved lines: scrolling it adds nothing to history (xterm ctlseqs: the alternate screen buffer contains no additional saved lines)", run = proc(c: ^Ctx) -> bool {
		lines(c, 30)
		h0 := history(c)
		feed(c, "\x1b[?1049h")
		lines(c, 50)
		in_alt := history(c)
		feed(c, "\x1b[?1049l")
		h1 := history(c)
		if in_alt != 0 || h1 != h0 { c.why = fmt.tprintf("history main %d -> %d, alt %d", h0, h1, in_alt); return false }
		return row_starts(c, -h0, "L0")
	}},
	{id = "core.wide.cjk-2-cols", spec = "an East Asian Wide character takes 2 columns; the cursor moves 2 (UAX #11: W; xterm wcwidth)", run = proc(c: ^Ctx) -> bool {
		feed(c, "中文X")
		_, col := cursor(c)
		a, b := at(c, 0, 0), at(c, 0, 1)
		return a.char == 0x4e2d && .Wide_Lead in a.flags && .Wide_Continuation in b.flags && at(c, 0, 2).char == 0x6587 && at(c, 0, 4).char == 'X' && col == 5
	}},
	{id = "core.wide.cjk-wraps", spec = "a Wide character that does not fit in the last column goes to the next line (xterm: wide character wraps whole)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;80H中")
		a := at(c, 1, 0)
		return a.char == 0x4e2d && .Wide_Lead in a.flags && at(c, 0, 79).char != 0x4e2d
	}},
}

// Erasing the saved lines, the resets and the screen mode (Core 30, 38, 44,
// 72, 73). esctest2 pins each too: EDTests.test_ED_3, RISTests,
// DECSTRTests, DECRCTests/SCORCTests _Reset, DECRQMTests DECSCNM, CPLTests.
BASELINE_RESET_CASES := [?]Case{
	{id = "core.ed.3-erases-history", spec = "ED 3 erases the saved lines (xterm ctlseqs: CSI 3 J Erase Saved Lines)", run = proc(c: ^Ctx) -> bool {
		lines(c, 30)
		feed(c, "\x1b[3J")
		h := history(c)
		if h != 0 do c.why = fmt.tprintf("history %d, want 0", h)
		return h == 0
	}},
	{id = "core.ed.3-keeps-screen", spec = "ED 3 erases only the saved lines: the screen and the cursor stay (xterm ctlseqs: Erase Saved Lines; esctest EDTests.test_ED_3)",
	 gap = "ED 3 runs ED 2 too (csi.odin `case 2, 3`): the screen is erased with the scrollback", run = proc(c: ^Ctx) -> bool {
		lines(c, 30)
		feed(c, "\x1b[5;7H\x1b[3J")
		row, col := cursor(c)
		if row != 4 || col != 6 { c.why = fmt.tprintf("cursor %d,%d, want 4,6", row, col); return false }
		return row_starts(c, 0, "L7") && row_starts(c, 22, "L29")
	}},
	{id = "core.ris.main-screen", spec = "RIS returns to the main screen, erased; the alternate screen is erased too (VT510 RIS: initial state; xterm ReallyReset leaves the alternate screen; esctest RISTests.test_RIS_ExitAltScreen)",
	 gap = "RIS resets the parser's alt-screen flag but leaves the alternate grid shown, the main one kept behind it", run = proc(c: ^Ctx) -> bool {
		feed(c, "m\x1b[?1049h\x1b[Ha\x1bc")
		if !expect_reply(c, "\x1b[?1049$p", "\x1b[?1049;2$y") do return false
		if at(c, 0, 0).char != ' ' { c.why = fmt.tprintf("after RIS: %q", at(c, 0, 0).char); return false }
		feed(c, "\x1b[?47h")
		if at(c, 0, 0).char != ' ' { c.why = fmt.tprintf("the other screen after RIS: %q", at(c, 0, 0).char); return false }
		return true
	}},
	{id = "core.decstr.cursor-stays", spec = "DECSTR leaves the cursor where it is (VT510 DECSTR: the cursor position is not among the states it resets; esctest DECSTRTests.test_DECSTR_CursorStaysPut)",
	 gap = "DECSTR homes the cursor (charset.odin _parser_soft_reset)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[6;5H\x1b[!p")
		row, col := cursor(c)
		if row != 5 || col != 4 do c.why = fmt.tprintf("cursor %d,%d, want 5,4", row, col)
		return row == 5 && col == 4
	}},
	{id = "core.decstr.saved-cursor-home", spec = "after DECSTR, DECRC restores the home position (VT510 DECSTR: Save cursor state (DECSC) Home position; esctest DECRCTests.test_SaveRestoreCursor_Reset)",
	 gap = "DECSTR homes the cursor, so `b` lands on column 1 and `c` overwrites it", run = proc(c: ^Ctx) -> bool {
		feed(c, "a\x1b7\x1b[!pb\x1b8c")
		return row_starts(c, 0, "cb")
	}},
	{id = "core.decscnm.decrqm", spec = "CSI ? 5 h / l set and reset reverse video; DECRQM ?5 reports 1 / 2 (VT510 DECSCNM, DECRQM; xterm ctlseqs: Ps = 5 Reverse Video (DECSCNM))",
	 gap = "DECSCNM is not modelled: DECRQM ?5 answers 0", run = proc(c: ^Ctx) -> bool {
		if !expect_reply(c, "\x1b[?5$p", "\x1b[?5;2$y") do return false
		feed(c, "\x1b[?5h")
		if !expect_reply(c, "\x1b[?5$p", "\x1b[?5;1$y") do return false
		feed(c, "\x1b[?5l")
		return expect_reply(c, "\x1b[?5$p", "\x1b[?5;2$y")
	}},
	{id = "core.decscnm.keeps-cells", spec = "DECSCNM changes how the screen is shown, not its characters or their colours (VT510 DECSCNM)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[31mA\x1b[0mB\x1b[?5h")
		return at(c, 0, 0).char == 'A' && at(c, 0, 0).fg == 1 && same_pen(c, 0, 1, 0, 2)
	}},
	{id = "core.decscnm.ris-resets", spec = "RIS returns DECSCNM to normal video (VT510 RIS: modes to their initial state; DECSCNM default reset)",
	 gap = "DECSCNM is not modelled: DECRQM ?5 answers 0", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?5h\x1bc")
		return expect_reply(c, "\x1b[?5$p", "\x1b[?5;2$y")
	}},
	{id = "core.decscnm.reaches-viewer", spec = "reverse video set in the core is the viewer's: a viewer draws the session through state-sync frames (docs/PROTOCOL.md HINTS)",
	 gap = "DECSCNM is not modelled, so HINTS cannot carry it", run = proc(c: ^Ctx) -> bool {
		v: Viewer
		viewer_open(&v)
		defer viewer_close(&v)
		feed(c, "\x1b[?5h")
		viewer_push(c, &v)
		if got := viewer_reply(&v, "\x1b[?5$p"); got != "\x1b[?5;1$y" { c.why = fmt.tprintf("viewer after ?5 h: %s", fmt_q(got, "\x1b[?5;1$y")); return false }
		feed(c, "\x1b[?5l")
		viewer_push(c, &v)
		got := viewer_reply(&v, "\x1b[?5$p")
		if got != "\x1b[?5;2$y" do c.why = fmt.tprintf("viewer after ?5 l: %s", fmt_q(got, "\x1b[?5;2$y"))
		return got == "\x1b[?5;2$y"
	}},
	// CPL (Core 30) without DECLRMM; with it the column is xterm's
	// marginOptions (ctlseqs XTMARGINS), outside the baseline.
	{id = "core.cpl.stops-at-top-margin", spec = "CPL inside a scroll region stops at the top margin, in column 1 (ECMA-48 8.3.13: the first character position of the n-th preceding line; xterm CursorPrevLine)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[2;4r\x1b[3;5H\x1b[99F")
		row, col := cursor(c)
		if row != 1 || col != 0 do c.why = fmt.tprintf("cursor %d,%d, want 1,0", row, col)
		return row == 1 && col == 0
	}},
	{id = "core.cpl.above-region-to-first-line", spec = "CPL begun above the scroll region stops at the first line, in column 1 (ECMA-48 8.3.13; xterm CursorUp outside the margins)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;5r\x1b[3;5H\x1b[99F")
		row, col := cursor(c)
		if row != 0 || col != 0 do c.why = fmt.tprintf("cursor %d,%d, want 0,0", row, col)
		return row == 0 && col == 0
	}},
}

// viewer_reply asks the viewer's own terminal and returns its answer: the
// modes a viewer applies from HINTS are the ones it reports.
@(private = "file")
viewer_reply :: proc(v: ^Viewer, q: string) -> string {
	buf: [256]u8
	for terminal.terminal_drain_response(&v.sess.term, buf[:]) > 0 {}
	terminal.terminal_feed_string(&v.sess.term, q)
	n := terminal.terminal_drain_response(&v.sess.term, buf[:])
	return strings.clone(string(buf[:max(n, 0)]), context.temp_allocator)
}

BASELINE_CHARSET_CASES := [?]Case{
	{id = "core.charset.dec-graphics", spec = "ESC ( 0 designates DEC Special Graphics into G0; ESC ( B returns to ASCII (VT510 SCS)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b(0lqk\x1b(Bq")
		return runes_are(c, 0, {0x250C, 0x2500, 0x2510, 'q'})
	}},
	{id = "core.charset.line-drawing", spec = "the DEC Special Graphics glyphs 0x60-0x7E (VT100 User Guide Table 3-9; xterm charsets.c Unicode mapping)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b(0`abcdefghijklmnopqrstuvwxyz{|}~\x1b(B")
		return runes_are(c, 0, {
			0x25C6, 0x2592, 0x2409, 0x240C, 0x240D, 0x240A, 0x00B0, 0x00B1, 0x2424, 0x240B,
			0x2518, 0x2510, 0x250C, 0x2514, 0x253C, 0x23BA, 0x23BB, 0x2500, 0x23BC, 0x23BD,
			0x251C, 0x2524, 0x2534, 0x252C, 0x2502, 0x2264, 0x2265, 0x03C0, 0x2260, 0x00A3, 0x00B7,
		})
	}},
	{id = "core.charset.graphics-keeps-ascii", spec = "DEC Special Graphics leaves 0x20-0x5E as ASCII (VT100 User Guide Table 3-9)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b(0AZ09 [\x1b(B")
		return runes_are(c, 0, {'A', 'Z', '0', '9', ' ', '['})
	}},
	{id = "core.charset.so-si", spec = "SO (LS1) maps G1 into GL, SI (LS0) maps G0 back (ECMA-35 9.3.1; VT510 SO/SI)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b)0q\x0eq\x0fq")
		return runes_are(c, 0, {'q', 0x2500, 'q'})
	}},
	{id = "core.charset.g1-ascii-g0-graphics", spec = "the shifts select whichever set is designated: G0 graphics with G1 ASCII (ECMA-35 9.3.1)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b(0\x1b)Bq\x0eq\x0fq\x1b(B")
		return runes_are(c, 0, {0x2500, 'q', 0x2500})
	}},
	{id = "core.utf8.decode", spec = "2-, 3- and 4-byte UTF-8 sequences decode to their scalar values (WHATWG Encoding UTF-8 decoder; RFC 3629)", run = proc(c: ^Ctx) -> bool {
		feed(c, "é中\U00010348A")
		return runes_are(c, 0, {0x00e9, 0x4e2d, 0x10348, 'A'})
	}},
	{id = "core.utf8.split-feeds", spec = "a sequence split across reads still decodes (WHATWG Encoding: the decoder keeps its state between bytes)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\xe4")
		feed(c, "\xb8")
		feed(c, "\xadA")
		return runes_are(c, 0, {0x4e2d, 'A'})
	}},
	{id = "core.utf8.invalid-byte", spec = "a byte that cannot start a sequence (0x80-0xBF, 0xC0, 0xC1, 0xF5-0xFF) is one U+FFFD (WHATWG Encoding UTF-8 decoder)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x80A\xffB\xc1C")
		return runes_are(c, 0, {0xFFFD, 'A', 0xFFFD, 'B', 0xFFFD, 'C'})
	}},
	{id = "core.utf8.truncated", spec = "a sequence cut short by a byte that does not continue it is one U+FFFD, then that byte (WHATWG Encoding UTF-8 decoder)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\xe4\xb8A\xf0\x90\x8d\r\nB")
		return runes_are(c, 0, {0xFFFD, 'A', 0xFFFD}) && runes_are(c, 1, {'B'})
	}},
	{id = "core.utf8.overlong", spec = "an overlong form is not decoded: each byte of it is a U+FFFD (WHATWG Encoding UTF-8 decoder; Unicode 3.9 Table 3-8)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\xc0\xafA\xe0\x80\xafB")
		return runes_are(c, 0, {0xFFFD, 0xFFFD, 'A', 0xFFFD, 0xFFFD, 0xFFFD, 'B'})
	}},
	{id = "core.utf8.surrogate", spec = "an encoded surrogate (ED A0..BF) is not decoded: three U+FFFD (WHATWG Encoding UTF-8 decoder; Unicode 3.9 Table 3-8)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\xed\xa0\x80A")
		return runes_are(c, 0, {0xFFFD, 0xFFFD, 0xFFFD, 'A'})
	}},
	{id = "core.utf8.above-max", spec = "F4 90.. (above U+10FFFF) is not decoded: four U+FFFD (WHATWG Encoding UTF-8 decoder)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\xf4\x90\x80\x80A")
		return runes_are(c, 0, {0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 'A'})
	}},
	{id = "core.utf8.cut-by-escape", spec = "an ESC inside a sequence ends it with U+FFFD and still starts the escape sequence (WHATWG Encoding UTF-8 decoder)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\xe4\x1b[1mA")
		return runes_are(c, 0, {0xFFFD, 'A'}) && .Bold in at(c, 0, 1).style
	}},
}

BASELINE_OSC_CASES := [?]Case{
	{id = "core.osc1.icon-name", spec = "OSC 1 ; Pt changes the icon name (xterm ctlseqs: Ps = 1 Change Icon Name to Pt)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]1;icon\x07")
		return icon_is(c, "icon")
	}},
	{id = "core.osc1.keeps-title", spec = "OSC 1 does not change the window title (xterm ctlseqs: Ps = 1 Change Icon Name)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]2;title\x07\x1b]1;icon\x07")
		return session_title_is(c, "title")
	}},
	{id = "core.osc0.icon-and-title", spec = "OSC 0 ; Pt changes the icon name and the window title (xterm ctlseqs: Ps = 0 Change Icon Name and Window Title to Pt)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]0;both\x1b\\")
		return session_title_is(c, "both") && icon_is(c, "both")
	}},
	{id = "core.osc2.keeps-icon", spec = "OSC 2 changes only the window title (xterm ctlseqs: Ps = 2 Change Window Title to Pt)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]1;icon\x07\x1b]2;title\x07")
		return session_title_is(c, "title") && icon_is(c, "icon")
	}},
}

@(private = "file")
session_title_is :: proc(c: ^Ctx, want: string) -> bool {
	got := terminal.terminal_title(&c.sess.term)
	if got != want do c.why = fmt_q(got, want)
	return got == want
}

@(private = "file")
icon_is :: proc(c: ^Ctx, want: string) -> bool {
	got := terminal.terminal_icon_name(&c.sess.term)
	if got != want do c.why = fmt_q(got, want)
	return got == want
}

@test
test_conformance_baseline_core :: proc(t: ^testing.T) {
	run_suite(t, "core-sgr", BASELINE_SGR_CASES[:])
	run_suite(t, "core-screen", BASELINE_SCREEN_CASES[:])
	run_suite(t, "core-reset", BASELINE_RESET_CASES[:])
	run_suite(t, "core-charset-utf8", BASELINE_CHARSET_CASES[:])
	run_suite(t, "core-osc", BASELINE_OSC_CASES[:])
}
