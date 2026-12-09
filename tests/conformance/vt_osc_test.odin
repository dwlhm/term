package conformance

// Output-side protocols: what the program sends and how Term answers.
//   xterm ctlseqs — https://invisible-island.net/xterm/ctlseqs/ctlseqs.html
//   Synchronized output (2026) — https://gist.github.com/christianparpart/d8a62cc1ab659194337d73e399004036
//   OSC 8 — https://gist.github.com/egmontkob/eb114294efbcd5adb1944c9f3cb5feda
//   OSC 133 — https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md
//   OSC 9;4 — ConEmu / Windows Terminal progress; OSC 99 — kitty desktop notifications
//   Mode 2027 — https://github.com/contour-terminal/terminal-unicode-core
//   Mode 2031 — https://contour-terminal.org/vt-extensions/color-palette-update-notifications/
//   Mode 2048 — https://gist.github.com/rockorager/e695fb2924d36b2bcf1fff4a3704bd83
//   OSC 66 — https://sw.kovidgoyal.net/kitty/text-sizing-protocol/
//   iTerm2 OSC 1337 File — https://iterm2.com/documentation-images.html
//   Sixel — DEC STD 070 / VT340, xterm ctlseqs "Sixel Graphics"

import "core:fmt"
import "core:strings"
import "core:testing"
import terminal "../../src/core/terminal"
import cell "../../src/core/terminal/cell"
import extension "../../src/core/terminal/extension"
import session "../../src/features/session"

@(private = "file") clip_text: string

@(private = "file")
clip_sink :: proc(user: rawptr, text: string) -> bool {
	clip_text = strings.clone(text, context.temp_allocator)
	return true
}

@(private = "file")
at :: proc(c: ^Ctx, row, col: int) -> cell.Semantic_Cell { return terminal.terminal_get_cell(&c.sess.term, row, col) }

@(private = "file")
dc :: proc(c: ^Ctx, row, col: int) -> cell.Direct_Color { return terminal.terminal_get_direct_color(&c.sess.term, row, col) }

@(private = "file")
row_text :: proc(c: ^Ctx, row, n: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for col in 0..<n do strings.write_rune(&b, at(c, row, col).char)
	return strings.to_string(b)
}

// progress_is: the OSC 9;4 progress the terminal holds is st with value v.
@(private = "file")
progress_is :: proc(c: ^Ctx, st: extension.Progress_State, v: int) -> bool {
	p := c.sess.term.progress
	ok := p.state == st && int(p.value) == v
	if !ok do c.why = fmt.tprintf("got %v %d, want %v %d", p.state, p.value, st, v)
	return ok
}

// sixel_image: the newest image a sixel stream created.
@(private = "file")
sixel_image :: proc(c: ^Ctx) -> ^extension.Kitty_Image {
	best: ^extension.Kitty_Image
	k := kitty(c)
	for &img in k.images do if img.id >= 0x82000000 && (best == nil || img.id > best.id) do best = &img
	return best
}

VT_MODES_CASES := [?]Case{
	{id = "2026.set", spec = "CSI ? 2026 h holds presentation", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2026h")
		return terminal.terminal_sync_output(&c.sess.term)
	}},
	{id = "2026.reset", spec = "CSI ? 2026 l ends it", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2026h\x1b[?2026l")
		return !terminal.terminal_sync_output(&c.sess.term)
	}},
	{id = "2026.decrqm", spec = "DECRQM ?2026 answers 1 or 2 (supported)", run = proc(c: ^Ctx) -> bool {
		if ask(c, "\x1b[?2026$p") != "\x1b[?2026;2$y" do return false
		feed(c, "\x1b[?2026h")
		return expect_reply(c, "\x1b[?2026$p", "\x1b[?2026;1$y")
	}},
	{id = "1049.enter-clears", spec = "?1049 h saves the cursor and shows a cleared alternate screen", run = proc(c: ^Ctx) -> bool {
		feed(c, "MAIN\x1b[?1049hX\x1b[?1049l\x1b[?1049h")
		return terminal.terminal_in_alt_screen(&c.sess.term) && at(c, 0, 0).char == ' ' || at(c, 0, 0).char == 0
	}},
	{id = "1049.exit-restores", spec = "?1049 l restores the main screen and cursor", run = proc(c: ^Ctx) -> bool {
		feed(c, "MAIN\x1b[?1049h\x1b[10;10HALT\x1b[?1049l")
		row, col := cursor(c)
		return !terminal.terminal_in_alt_screen(&c.sess.term) && row_text(c, 0, 4) == "MAIN" && row == 0 && col == 4
	}},
	{id = "1047.alt", spec = "?1047 switches screens without saving the cursor", run = proc(c: ^Ctx) -> bool {
		feed(c, "MAIN\x1b[?1047hALT\x1b[?1047l")
		return row_text(c, 0, 4) == "MAIN"
	}},
	{id = "1048.save-cursor", spec = "?1048 h/l save and restore the cursor position as DECSC/DECRC", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;6H\x1b[?1048h\x1b[1;1H\x1b[?1048l")
		row, col := cursor(c)
		return row == 4 && col == 5
	}},
	{id = "1048.restores-origin-mode", spec = "?1048 l restores DECOM as DECRC does (VT510 DECSC: state of origin mode)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1048h\x1b[5;10r\x1b[?6h\x1b[?1048l\x1b[1;1HX\x1b[r\x1b[?6l")
		return at(c, 0, 0).char == 'X'
	}},
	{id = "1048.restores-sgr", spec = "?1048 l restores SGR attributes as DECRC does (VT510 DECSC: character attributes)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1m\x1b[?1048h\x1b[0m\x1b[?1048lX")
		return .Bold in at(c, 0, 0).style
	}},
	{id = "1048.same-screen", spec = "?1048 saves the cursor only: it does not switch to the alternate screen", run = proc(c: ^Ctx) -> bool {
		feed(c, "MAIN\x1b[?1048h")
		return !terminal.terminal_in_alt_screen(&c.sess.term) && row_text(c, 0, 4) == "MAIN"
	}},
	{id = "1048.decrqm", spec = "DECRQM ?1048 answers 1 or 2: the mode is recognised", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b[?1048$p")
		return r == "\x1b[?1048;1$y" || r == "\x1b[?1048;2$y"
	}},
	{id = "decscusr.shapes", spec = "CSI Ps SP q: 1/2 block, 3/4 underline, 5/6 bar; odd blinks", run = proc(c: ^Ctx) -> bool {
		want := [7]struct{ shape: string, blink: bool }{{"Block", true}, {"Block", true}, {"Block", false}, {"Underline", true}, {"Underline", false}, {"Beam", true}, {"Beam", false}}
		params := [7]string{"0", "1", "2", "3", "4", "5", "6"}
		for w, i in want {
			feed(c, "\x1b[")
			feed(c, params[i])
			feed(c, " q")
			shape, blink, _ := terminal.terminal_cursor_style(&c.sess.term)
			name := "Block" if shape == .Block else ("Underline" if shape == .Underline else "Beam")
			if name != w.shape || blink != w.blink do return false
		}
		return true
	}},
	{id = "decrqm.irm", spec = "DECRQM 4 reports IRM: 2 reset at power-on, 1 after SM 4, 2 after RM 4 (ctlseqs DECRQM; esctest DECRQM_ANSI_IRM)", run = proc(c: ^Ctx) -> bool {
		if got := ask(c, "\x1b[4$p"); got != "\x1b[4;2$y" { c.why = fmt_q(got, "\x1b[4;2$y"); return false }
		feed(c, "\x1b[4h")
		if got := ask(c, "\x1b[4$p"); got != "\x1b[4;1$y" { c.why = fmt_q(got, "\x1b[4;1$y"); return false }
		feed(c, "\x1b[4l")
		return expect_reply(c, "\x1b[4$p", "\x1b[4;2$y")
	}},
	{id = "decrqm.unknown", spec = "an unknown mode answers 0", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?31337$p", "\x1b[?31337;0$y")
	}},
	// terminal-unicode-core "Feature and Mode State Detection": DECRQM ?2027
	// reports the mode's state. Term always segments by grapheme cluster and
	// has no legacy mode, so the answer is DECRPM Pm = 3, permanently set
	// (ctlseqs DECRQM: "3 - permanently set").
	{id = "2027.grapheme-mode", spec = "DECRQM ?2027 answers 3, permanently set (terminal-unicode-core; ctlseqs DECRQM)", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?2027$p", "\x1b[?2027;3$y")
	}},
	{id = "2027.reset-keeps-set", spec = "DECRST ?2027 cannot turn a permanently set mode off: DECRQM still answers 3", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2027l")
		return expect_reply(c, "\x1b[?2027$p", "\x1b[?2027;3$y")
	}},
	// In-band resize, https://gist.github.com/rockorager/e695fb2924d36b2bcf1fff4a3704bd83
	// (rev a1e61ea): "CSI 48 ; height_chars ; width_chars ; height_pix ;
	// width_pix t"; "When first enabled, the terminal MUST send a report of the
	// current size"; "If the mode is already enabled, the terminal MUST
	// immediately report the current size if an attempt is made to enable the
	// feature"; "The reported area MUST be the text area size. Font size
	// changes can also affect the text area size"; detection by DECRQM.
	{id = "2048.in-band-resize", spec = "?2048 h reports CSI 48;rows;cols;hpx;wpx t at once", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?2048h", "\x1b[48;24;80;480;800t")
	}},
	{id = "2048.enable-again", spec = "?2048 h while set reports again", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2048h")
		return expect_reply(c, "\x1b[?2048h", "\x1b[48;24;80;480;800t")
	}},
	{id = "2048.on-resize", spec = "a resize sends a report of the new size", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2048h")
		_ = reply(c)
		session.session_resize(c.sess, 100, 30, 1000, 600)
		got := reply(c)
		if got != "\x1b[48;30;100;600;1000t" do c.why = fmt_q(got, "\x1b[48;30;100;600;1000t")
		return got == "\x1b[48;30;100;600;1000t"
	}},
	{id = "2048.on-cell-size", spec = "a new cell size with the same grid changes the text area: report it", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2048h")
		_ = reply(c)
		session.session_resize(c.sess, 80, 24, 960, 576)
		got := reply(c)
		if got != "\x1b[48;24;80;576;960t" do c.why = fmt_q(got, "\x1b[48;24;80;576;960t")
		return got == "\x1b[48;24;80;576;960t"
	}},
	{id = "2048.same-size", spec = "a resize to the same size changes nothing: no report", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2048h")
		_ = reply(c)
		session.session_resize(c.sess, 80, 24, 800, 480)
		return reply(c) == ""
	}},
	{id = "2048.off", spec = "with ?2048 reset a resize sends nothing", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2048h\x1b[?2048l")
		_ = reply(c)
		session.session_resize(c.sess, 100, 30, 1000, 600)
		return reply(c) == ""
	}},
	{id = "2048.decrqm", spec = "DECRQM ?2048 answers 2 (supported, reset), then 1 once set", run = proc(c: ^Ctx) -> bool {
		if !expect_reply(c, "\x1b[?2048$p", "\x1b[?2048;2$y") do return false
		feed(c, "\x1b[?2048h")
		_ = reply(c)
		return expect_reply(c, "\x1b[?2048$p", "\x1b[?2048;1$y")
	}},
	{id = "2048.ris", spec = "RIS resets ?2048", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2048h\x1bc")
		return expect_reply(c, "\x1b[?2048$p", "\x1b[?2048;2$y")
	}},
}

SGR_CASES := [?]Case{
	{id = "sgr.38-2-semicolon", spec = "38;2;r;g;b direct foreground", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2;1;2;3mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {1, 2, 3}
	}},
	{id = "sgr.38-2-colon", spec = "38:2::r:g:b (ITU T.416, empty colour space)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:2::1:2:3mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {1, 2, 3}
	}},
	// ITU T.416 8.1.3 / ECMA-48 5.4.2: a colon joins the selector and its
	// sub-parameters into one parameter, so the parameter after `;` is a new
	// attribute. Direct colour `2` takes an optional colour-space id; xterm
	// (charproc.c parse_extended_colors: "3 after 2 (no color space
	// identifier), 4 or more after 2 (color space identifier)"), foot (csi.c
	// have_color_space_id = sub.idx >= 5) and kitty (cursor.c parse_color)
	// count the sub-parameters to tell; T.416 parameters 6-8 are ignored.
	{id = "sgr.38-2-colon-no-cs", spec = "38:2:r:g:b;1 is rgb(r,g,b) and bold (T.416 8.1.3; xterm: 3 after 2 = no colour space)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:2:10:20:30;1mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.38-2-colon-empty-cs", spec = "38:2::r:g:b;1 is rgb(r,g,b) and bold (T.416 8.1.3, empty colour-space id)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:2::10:20:30;1mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.38-2-colon-cs", spec = "38:2:cs:r:g:b;1 skips the colour-space id (T.416 8.1.3)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:2:1:10:20:30;1mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.38-2-colon-extra", spec = "38:2:cs:r:g:b:p6:p7:p8;1 ignores parameters 6-8 (T.416 8.1.3; xterm ignores 6 and above)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:2:0:10:20:30:0:0:0;1mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.38-2-colon-too-few", spec = "38:2:r:g;1 sets no colour and the 1 after ';' stays bold (xterm, foot, kitty: fewer than 3 values is not a colour)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:2:1:2;1mX")
		return !dc(c, 0, 0).has_fg && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.38-5-colon", spec = "38:5:n;1 is palette n and bold (T.416 8.1.3)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:5:200;1mX")
		return at(c, 0, 0).fg == 200 && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.48-2-colon-no-cs", spec = "48:2:r:g:b;4 is background rgb(r,g,b) and underline (T.416 8.1.3)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[48:2:10:20:30;4mX")
		d := dc(c, 0, 0)
		return d.has_bg && d.bg == {10, 20, 30} && .Underline in at(c, 0, 0).style
	}},
	{id = "sgr.58-2-colon-no-cs", spec = "58:2:r:g:b;1 is underline colour rgb(r,g,b) and bold (kitty underline colour, T.416 form)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;58:2:10:20:30;1mX")
		u := dc(c, 0, 0).underline
		return u.mode == .Rgb && u.rgb == {10, 20, 30} && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.38-semi-2-colon", spec = "38;2:r:g:b;1 is rgb(r,g,b) and bold (xterm accepts CSI 38 ; 2 : 1 : 2 : 3 m)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2:10:20:30;1mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.38-semi-2-colon-cs", spec = "38;2:cs:r:g:b;1 skips the colour-space id (xterm: 4 or more after 2)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2:1:10:20:30;1mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.48-2", spec = "48;2;r;g;b direct background", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[48;2;4;5;6mX")
		d := dc(c, 0, 0)
		return d.has_bg && d.bg == {4, 5, 6}
	}},
	{id = "sgr.38-5", spec = "38;5;n indexed foreground", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;5;200mX")
		return at(c, 0, 0).fg == 200
	}},
	{id = "sgr.bright", spec = "90–97 are palette 8–15", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[91;102mX")
		return at(c, 0, 0).fg == 9 && at(c, 0, 0).bg == 10
	}},
	{id = "sgr.after-direct-continues", spec = "parameters after 38;2;r;g;b still apply", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2;1;2;3;1mX")
		return .Bold in at(c, 0, 0).style
	}},
	{id = "sgr.4-3-curly", spec = "4:3 curly underline", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4:3mX")
		return dc(c, 0, 0).underline_style == .Curly
	}},
	{id = "sgr.4-0-off", spec = "4:0 removes the underline", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4:3m\x1b[4:0mX")
		return .Underline not_in at(c, 0, 0).style && dc(c, 0, 0).underline_style <= .None
	}},
	{id = "sgr.21-double", spec = "21 double underline", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[21mX")
		return dc(c, 0, 0).underline_style == .Double
	}},
	{id = "sgr.58-2", spec = "58;2;r;g;b underline colour", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;58;2;7;8;9mX")
		u := dc(c, 0, 0).underline
		return u.mode != .Default && u.rgb == {7, 8, 9}
	}},
	{id = "sgr.58-5", spec = "58:5:n indexed underline colour", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;58:5:33mX")
		u := dc(c, 0, 0).underline
		return u.mode != .Default && u.index == 33
	}},
	{id = "sgr.59", spec = "59 resets the underline colour", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;58;2;7;8;9m\x1b[59mX")
		return dc(c, 0, 0).underline.mode == .Default
	}},
	{id = "sgr.basic", spec = "1 2 3 5 7 8 9 set bold dim italic blink inverse hidden strike", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;2;3;5;7;8;9mX")
		s := at(c, 0, 0).style
		return s >= {.Bold, .Dim, .Italic, .Blink, .Invert, .Hidden, .Strike}
	}},
	{id = "sgr.resets", spec = "22 23 25 27 28 29 24 clear them again", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;2;3;4;5;7;8;9m\x1b[22;23;24;25;27;28;29mX")
		return at(c, 0, 0).style == {}
	}},
	// ECMA-48 8.3.117 SGR: 53 overlined, 55 not overlined. The cell keeps it
	// and the repaint (paint_sgr) sends it on.
	{id = "sgr.53-overline", spec = "53 overline, 55 removes it (ECMA-48 8.3.117)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[53mX\x1b[55mY")
		out := make([dynamic]u8, context.temp_allocator)
		terminal.terminal_paint(&c.sess.term, &out, 0)
		return overline_on_x_only(c, string(out[:]))
	}},
	{id = "sgr.53-in-reset", spec = "SGR 0 ends the overline too (ECMA-48 8.3.117: 0 cancels every attribute)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[53mX\x1b[0mY")
		out := make([dynamic]u8, context.temp_allocator)
		terminal.terminal_paint(&c.sess.term, &out, 0)
		return overline_on_x_only(c, string(out[:]))
	}},
	// ECMA-48 5th ed. 5.4.2 b): "bit combination 03/10 may be used as a
	// separator in a parameter sub-string, for example, to separate the
	// fractional part of a decimal number from the integer part of that
	// number." c): "Parameter sub-strings are separated by one bit combination
	// 03/11." So `1:2` is ONE parameter, not codes 1 and 2. xterm ctlseqs
	// (Patch #413) defines colon sub-parameters only for the ISO-8613-6
	// colours 38/48; Term also reads 4:n (underline style) and 58. A
	// sub-parameter on any other code is ignored and the code still applies
	// (as VTE sgr.hh, foot csi.c and kitty cursor.c do).
	{id = "sgr.subparam-1-2", spec = "1:2 is one parameter: bold, the :2 sub-parameter is ignored, no dim (ECMA-48 5.4.2 b, c)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1:2mX")
		return at(c, 0, 0).style == {.Bold}
	}},
	{id = "sgr.subparam-0-1", spec = "0:1 resets only: the :1 sub-parameter is ignored, no bold (ECMA-48 5.4.2 b, c)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[3m\x1b[0:1mX")
		return at(c, 0, 0).style == {}
	}},
	{id = "sgr.subparam-mid", spec = "7:1;3 is inverse and italic: the :1 is ignored, the 3 after ';' applies (ECMA-48 5.4.2 b, c)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[7:1;3mX")
		return at(c, 0, 0).style == {.Invert, .Italic}
	}},
	{id = "sgr.subparam-colour", spec = "31:1 is red foreground only: the :1 is ignored (ECMA-48 5.4.2 b, c)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[31:1mX")
		return at(c, 0, 0).fg == 1 && at(c, 0, 0).style == {}
	}},
	{id = "sgr.subparam-after-rgb", spec = "38;2;10;20;30:5;1 is rgb and bold: the :5 belongs to the 30 sub-string and is ignored (ECMA-48 5.4.2 b, c)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2;10;20;30:5;1mX")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && at(c, 0, 0).style == {.Bold}
	}},
	{id = "sgr.subparam-38-5-trailing", spec = "38:5:200:1 is palette 200 only: the trailing :1 is part of the colour sub-string (ECMA-48 5.4.2; T.416 8.1.3)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38:5:200:1mX")
		return at(c, 0, 0).fg == 200 && at(c, 0, 0).style == {}
	}},
}

OSC_CASES := [?]Case{
	// OSC 8
	{id = "osc8.link", spec = "OSC 8 ; params ; URI links the following cells", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]8;;https://example.com\x1b\\L\x1b]8;;\x1b\\P")
		_, a := terminal.terminal_cell_hyperlink(&c.sess.term, 0, 0)
		_, b := terminal.terminal_cell_hyperlink(&c.sess.term, 0, 1)
		return a == "https://example.com" && b == ""
	}},
	{id = "osc8.file-uri", spec = "file:// URIs (ls --hyperlink) are kept", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]8;;file://host/tmp/a\x1b\\F")
		_, a := terminal.terminal_cell_hyperlink(&c.sess.term, 0, 0)
		return a == "file://host/tmp/a"
	}},
	{id = "osc8.id-param", spec = "id= in params is accepted, the link still applies", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]8;id=x1;https://example.com\x1b\\L")
		_, a := terminal.terminal_cell_hyperlink(&c.sess.term, 0, 0)
		return a == "https://example.com"
	}},
	{id = "osc8.many-links", spec = "a long listing of distinct links keeps working", run = proc(c: ^Ctx) -> bool {
		buf: [64]u8
		for i in 0..<200 {
			feed(c, "\x1b]8;;https://example.com/")
			n := len(itoa(buf[:], i))
			feed(c, string(buf[:n]))
			feed(c, "\x1b\\L\x1b]8;;\x1b\\\r\n")
		}
		_, last := terminal.terminal_cell_hyperlink(&c.sess.term, 22, 0) // the final CR LF left row 23 empty
		if last != "https://example.com/199" do c.why = fmt_q(last, "https://example.com/199")
		return last == "https://example.com/199"
	}},
	// OSC 52
	{id = "osc52.write", spec = "OSC 52 ; c ; base64 writes the clipboard", run = proc(c: ^Ctx) -> bool {
		clip_text = ""
		session.session_set_clipboard_sink(c.sess, clip_sink, nil)
		feed(c, "\x1b]52;c;aGVsbG8=\x07")
		return clip_text == "hello"
	}},
	{id = "osc52.empty-target", spec = "an empty selection means s 0 (still writes)", run = proc(c: ^Ctx) -> bool {
		clip_text = ""
		session.session_set_clipboard_sink(c.sess, clip_sink, nil)
		feed(c, "\x1b]52;;aGk=\x07")
		return clip_text == "hi"
	}},
	{id = "osc52.read-refused", spec = "a read (?) may be refused: then nothing is answered", run = proc(c: ^Ctx) -> bool {
		return ask(c, "\x1b]52;c;?\x07") == ""
	}},
	// OSC 133
	{id = "osc133.prompt", spec = "A starts the prompt", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ ")
		return c.sess.in_prompt && !c.sess.command_running
	}},
	{id = "osc133.running", spec = "C: the command runs", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B\x07ls\r\n\x1b]133;C\x07")
		return !c.sess.in_prompt && c.sess.command_running
	}},
	{id = "osc133.finished", spec = "D;exit ends the command", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07\x1b]133;C\x07\x1b]133;D;0\x07")
		return !c.sess.command_running
	}},
	// OSC 7, 0/2, 22
	{id = "osc7.cwd", spec = "OSC 7 file://host/path sets the working directory", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]7;file://host/tmp/dir\x07")
		return session.session_get_cwd_path(c.sess) == "/tmp/dir"
	}},
	{id = "osc7.percent-decoded", spec = "the path is percent-encoded", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]7;file://host/tmp/a%20b\x07")
		return session.session_get_cwd_path(c.sess) == "/tmp/a b"
	}},
	{id = "osc7.empty-host", spec = "file:///path (empty host) is a path", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]7;file:///tmp/dir\x07")
		return session.session_get_cwd_path(c.sess) == "/tmp/dir"
	}},
	{id = "osc7.utf8-percent", spec = "percent-encoded UTF-8 decodes to the bytes", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]7;file://host/tmp/caf%C3%A9\x07")
		return session.session_get_cwd_path(c.sess) == "/tmp/caf\u00e9"
	}},
	{id = "osc7.nul-rejected", spec = "a path decoding to NUL is not a path", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]7;file://host/tmp/a%00b\x07")
		p := session.session_get_cwd_path(c.sess)
		return !strings.contains_rune(p, 0) && p != "/tmp/a"
	}},
	{id = "osc2.title", spec = "OSC 2 sets the title", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]2;hello\x07")
		return session.session_get_title(c.sess) == "hello"
	}},
	{id = "osc22.pointer", spec = "OSC 22 sets the pointer shape", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]22;pointer\x07")
		return session.session_get_pointer_shape(c.sess) == "pointer"
	}},
	// Notifications and progress
	{id = "osc9.notify", spec = "OSC 9 ; text notifies", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;build done\x07")
		n, ok := session.session_take_notification(c.sess)
		return ok && extension.terminal_notification_body(&n) == "build done"
	}},
	{id = "osc777.notify", spec = "OSC 777 ; notify ; title ; body", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]777;notify;Title;Body\x07")
		n, ok := session.session_take_notification(c.sess)
		return ok && extension.terminal_notification_title(&n) == "Title" && extension.terminal_notification_body(&n) == "Body"
	}},
	{id = "osc9-4.not-a-notification", spec = "OSC 9 ; 4 ; st ; pr is progress, never a notification", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;50\x07")
		_, ok := session.session_take_notification(c.sess)
		return !ok
	}},
	// OSC 9;4 progress. ConEmu (the author), https://conemu.github.io/en/AnsiEscapeCodes.html:
	// "ESC ] 9 ; 4 ; st ; pr ST ... When st is 0: remove progress. When st is 1:
	// set progress value to pr (number, 0-100). When st is 2: set error state ...,
	// pr is optional. When st is 3: set indeterminate state. When st is 4: set
	// paused state, pr is optional." Windows Terminal
	// (learn.microsoft.com/windows/terminal/tutorials/progress-bar-sequences,
	// 2025-08-21): 3 "ignores the <progress> value"; 4 is "Warning". Neither says
	// what a value over 100, an omitted value or an unknown state does: Term's
	// reading is in BASELINE.md Decisions.
	{id = "osc9-4.progress", spec = "st 1 sets the progress value (0-100)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;50\x07")
		return progress_is(c, .Normal, 50)
	}},
	{id = "osc9-4.remove", spec = "st 0 removes progress", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;50\x07\x1b]9;4;0\x07")
		return progress_is(c, .None, 0)
	}},
	{id = "osc9-4.error", spec = "st 2 sets the error state with a value", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;2;30\x1b\\")
		return progress_is(c, .Error, 30)
	}},
	{id = "osc9-4.error-keeps-value", spec = "st 2 without pr (\"pr is optional\") keeps the value", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;40\x07\x1b]9;4;2\x07")
		return progress_is(c, .Error, 40)
	}},
	{id = "osc9-4.indeterminate", spec = "st 3 is indeterminate and ignores pr", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;20\x07\x1b]9;4;3;70\x07")
		return progress_is(c, .Indeterminate, 20)
	}},
	{id = "osc9-4.paused", spec = "st 4 is paused/warning with a value", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;4;80\x07")
		return progress_is(c, .Paused, 80)
	}},
	{id = "osc9-4.over-100", spec = "a value over 100 is held at 100 (Term's reading)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;150\x07")
		return progress_is(c, .Normal, 100)
	}},
	{id = "osc9-4.unknown-state", spec = "an unknown st changes nothing (Term's reading)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;20\x07\x1b]9;4;7;50\x07\x1b]9;4;x\x07")
		return progress_is(c, .Normal, 20)
	}},
	{id = "osc9-4.ris", spec = "RIS removes progress (Term's reading)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]9;4;1;50\x07\x1bc")
		return progress_is(c, .None, 0)
	}},
	{id = "osc99.notify", spec = "OSC 99 kitty notifications", gap = "OSC 99 is not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]99;;Hello\x1b\\")
		_, ok := session.session_take_notification(c.sess)
		return ok
	}},
	// Colours
	{id = "osc10.query", spec = "OSC 10 ; ? answers OSC 10 ; rgb:… ST", run = proc(c: ^Ctx) -> bool {
		return strings.has_prefix(ask(c, "\x1b]10;?\x1b\\"), "\x1b]10;rgb:")
	}},
	{id = "osc11.query", spec = "OSC 11 ; ? answers OSC 11 ; rgb:… ST", run = proc(c: ^Ctx) -> bool {
		return strings.has_prefix(ask(c, "\x1b]11;?\x1b\\"), "\x1b]11;rgb:")
	}},
	{id = "osc11.query-after-set", spec = "the answer is the current background", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/00/00\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/0000/0000\x1b\\")
	}},
	{id = "osc10.query-after-set", spec = "the answer is the current foreground", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]10;rgb:00/ff/00\x1b\\")
		return expect_reply(c, "\x1b]10;?\x1b\\", "\x1b]10;rgb:0000/ffff/0000\x1b\\")
	}},
	{id = "osc111.query-after-reset", spec = "after OSC 111 the answer is the default again", run = proc(c: ^Ctx) -> bool {
		before := ask(c, "\x1b]11;?\x1b\\")
		feed(c, "\x1b]11;rgb:ff/00/00\x1b\\\x1b]111\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", before)
	}},
	// XParseColor (Xlib §6 "Color Strings"): rgb:<r>/<g>/<b>, each h|hh|hhh|hhhh
	// scaled to 16 bits (f → ffff, 8 → 8888), digit counts may differ per
	// component; #RGB/#RRGGBB/#RRRGGGBBB/#RRRRGGGGBBBB are the most significant
	// bits instead ("#3a7" is "#3000a0007000"). Term keeps 8 bits per component
	// (the high byte) and answers it repeated: 0xf0 → f0f0.
	{id = "osc11.rgb-1-digit", spec = "XParseColor rgb:h/h/h: h scaled to 16 bits (f → ffff, 8 → 8888)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:f/0/8\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/0000/8888\x1b\\")
	}},
	{id = "osc11.rgb-2-digit", spec = "XParseColor rgb:hh/hh/hh", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ea/75/52\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:eaea/7575/5252\x1b\\")
	}},
	{id = "osc11.rgb-3-digit", spec = "XParseColor rgb:hhh/hhh/hhh (12 bits scaled)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ccc/320/fff\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:cccc/3232/ffff\x1b\\")
	}},
	{id = "osc11.rgb-4-digit", spec = "XParseColor rgb:hhhh/hhhh/hhhh (16 bits)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:1234/abcd/FFFF\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:1212/abab/ffff\x1b\\")
	}},
	{id = "osc11.rgb-mixed-digits", spec = "XParseColor rgb:ff/a5/0: components may differ in digit count", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/a5/0\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/a5a5/0000\x1b\\")
	}},
	{id = "osc11.rgb-5-digit-rejected", spec = "a component of 5+ digits is not a colour: the background stays", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/ff/ff\x1b\\\x1b]11;rgb:00000/00/00\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/ffff/ffff\x1b\\")
	}},
	{id = "osc11.sharp-rgb", spec = "XParseColor #RGB: 4 most significant bits (#f80 is #f00080000000)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;#f80\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:f0f0/8080/0000\x1b\\")
	}},
	{id = "osc11.sharp-rrggbb", spec = "XParseColor #RRGGBB", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;#ea7552\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:eaea/7575/5252\x1b\\")
	}},
	{id = "osc11.sharp-rrrgggbbb", spec = "XParseColor #RRRGGGBBB: 12 most significant bits", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;#123456789\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:1212/4545/7878\x1b\\")
	}},
	{id = "osc11.sharp-rrrrggggbbbb", spec = "XParseColor #RRRRGGGGBBBB: 16 bits", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;#1234abcdFFFF\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:1212/abab/ffff\x1b\\")
	}},
	{id = "osc11.sharp-bad-length", spec = "# with other than 3, 6, 9 or 12 digits is not a colour: the background stays", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/ff/ff\x1b\\\x1b]11;#1234567\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/ffff/ffff\x1b\\")
	}},
	{id = "osc11.bel-terminator", spec = "the answer ends with the query's terminator (BEL)", run = proc(c: ^Ctx) -> bool {
		got := ask(c, "\x1b]11;?\x07")
		if !strings.has_suffix(got, "\x07") do c.why = fmt_q(got, "\x1b]11;rgb:…\x07")
		return strings.has_suffix(got, "\x07")
	}},
	{id = "osc11.bel-terminator-after-set", spec = "a BEL query of a set background answers OSC 11 ; rgb:… BEL", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/00/00\x1b\\")
		return expect_reply(c, "\x1b]11;?\x07", "\x1b]11;rgb:ffff/0000/0000\x07")
	}},
	{id = "osc11.st-terminator", spec = "an ST query is answered with ST", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/00/00\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/0000/0000\x1b\\")
	}},
	{id = "osc10.bel-terminator", spec = "the answer ends with the query's terminator (BEL)", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b]10;?\x07")
		return strings.has_prefix(r, "\x1b]10;rgb:") && strings.has_suffix(r, "\x07") && !strings.contains(r, "\x1b\\")
	}},
	{id = "osc10.st-terminator", spec = "an ST query is answered with ST", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b]10;?\x1b\\")
		return strings.has_prefix(r, "\x1b]10;rgb:") && strings.has_suffix(r, "\x1b\\") && !strings.contains(r, "\x07")
	}},
	{id = "osc111.reset", spec = "OSC 111 restores the default background", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/00/00\x1b\\")
		feed(c, "\x1b]111\x1b\\")
		_, set := terminal.terminal_dynamic_color(&c.sess.term, .Background)
		return !set
	}},
	{id = "osc12.query", spec = "OSC 12 ; ? answers the cursor colour", run = proc(c: ^Ctx) -> bool {
		return strings.has_prefix(ask(c, "\x1b]12;?\x1b\\"), "\x1b]12;rgb:")
	}},
	// Other image and text protocols
	{id = "osc1337.file", spec = "OSC 1337 ; File=inline=1:<base64> shows an image", gap = "only ScrollSpeed= is read", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]1337;File=inline=1:iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPgEpH7DwABpAE8k4sOtwAAAABJRU5ErkJggg==\x07")
		return placements(c, 0) > 0
	}},
	{id = "osc66.text-size", spec = "OSC 66 ; s=2 ; text draws scaled text", gap = "OSC 66 is not handled", run = nil},
}

DEVICE_CASES := [?]Case{
	{id = "da1.form", spec = "CSI c answers CSI ? Pp ; Ps… c", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b[c")
		return strings.has_prefix(r, "\x1b[?") && strings.has_suffix(r, "c")
	}},
	{id = "da1.sixel", spec = "DA1 lists 4 (sixel) when sixel is supported", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b[c")
		return strings.contains(r, ";4;") || strings.has_suffix(r, ";4c")
	}},
	{id = "da2.form", spec = "CSI > c answers CSI > Pp ; Pv ; Pc c", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b[>c")
		return strings.has_prefix(r, "\x1b[>") && strings.has_suffix(r, "c") && strings.count(r, ";") == 2
	}},
	{id = "xtversion.form", spec = "CSI > q answers DCS > | name(version) ST", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b[>q")
		return strings.has_prefix(r, "\x1bP>|") && strings.has_suffix(r, "\x1b\\")
	}},
	{id = "xtversion.real-version", spec = "name(version) carries Term's own version", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b[>q")
		want := strings.concatenate({"\x1bP>|term(", terminal.VERSION, ")\x1b\\"}, context.temp_allocator)
		if r != want do c.why = fmt_q(r, want)
		return r == want
	}},
	// XTGETTCAP and DECRQSS: device_query_test.odin.
}

SIXEL_CASES := [?]Case{
	{id = "sixel.basic", spec = "DCS q #0;2;100;0;0 #0 ~ draws a 1×6 red column", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;2;100;0;0#0~\x1b\\")
		img := sixel_image(c)
		return img != nil && img.width == 1 && img.height == 6 && img.pixels[0] == 255 && img.pixels[1] == 0
	}},
	{id = "sixel.raster", spec = "\" Pan;Pad;Ph;Pv sets the image size", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq\"1;1;4;6#0;2;0;100;0#0~\x1b\\")
		img := sixel_image(c)
		return img != nil && img.width == 4 && img.height == 6
	}},
	{id = "sixel.repeat", spec = "!n repeats a sixel", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;2;0;0;100#0!5~\x1b\\")
		img := sixel_image(c)
		return img != nil && img.width == 5
	}},
	{id = "sixel.newline", spec = "- starts the next band of six rows", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;2;0;0;100#0~-~\x1b\\")
		img := sixel_image(c)
		return img != nil && img.height == 12
	}},
	// HLS hues: VT330/VT340 Programmer Reference vol. 2, §2.4.4.2 "HLS System" —
	// blue 0°, red 120°, green 240° (xterm graphics.c hls2rgb: "Rotate so that blue is
	// at 0 degrees"). Full saturation at 50% lightness is the pure primary.
	{id = "sixel.hls.blue-0", spec = "#n;1;0;50;100 is pure blue (VT340 §2.4.4.2: blue 0°)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;1;0;50;100#0~\x1b\\")
		img := sixel_image(c)
		if img == nil do return false
		p := img.pixels
		if p[0] == 255 do c.why = "decoded as red"
		return p[0] == 0 && p[1] == 0 && p[2] == 255 && p[3] == 255
	}},
	{id = "sixel.hls.red-120", spec = "#n;1;120;50;100 is pure red (VT340 §2.4.4.2: red 120°)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;1;120;50;100#0~\x1b\\")
		img := sixel_image(c)
		if img == nil do return false
		p := img.pixels
		if p[1] == 255 do c.why = "decoded as green"
		return p[0] == 255 && p[1] == 0 && p[2] == 0 && p[3] == 255
	}},
	{id = "sixel.hls.green-240", spec = "#n;1;240;50;100 is pure green (VT340 §2.4.4.2: green 240°)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;1;240;50;100#0~\x1b\\")
		img := sixel_image(c)
		if img == nil do return false
		p := img.pixels
		if p[2] == 255 do c.why = "decoded as blue"
		return p[0] == 0 && p[1] == 255 && p[2] == 0 && p[3] == 255
	}},
	{id = "sixel.hls.wrap-360", spec = "hue 360° is the same angle as 0°: pure blue (hue is an angle, VT340 Table 14-1)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;1;360;50;100#0~\x1b\\")
		img := sixel_image(c)
		if img == nil do return false
		p := img.pixels
		if p[0] == 255 do c.why = "decoded as red"
		return p[0] == 0 && p[1] == 0 && p[2] == 255 && p[3] == 255
	}},
	{id = "sixel.hls.grey-s0", spec = "saturation 0 is achromatic: r = g = b = lightness (xterm hls2rgb), 50% → 127 or 128", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq#0;1;0;50;0#0~\x1b\\")
		img := sixel_image(c)
		if img == nil do return false
		p := img.pixels
		return p[0] == p[1] && p[1] == p[2] && (p[0] == 127 || p[0] == 128) && p[3] == 255
	}},
	{id = "sixel.p2-1-transparent", spec = "P2=1: unset pixels stay transparent", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bP0;1q\"1;1;1;6#0;2;100;0;0#0@\x1b\\")
		img := sixel_image(c)
		return img != nil && img.pixels[4 * 5 + 3] == 0
	}},
	{id = "sixel.p2-default-fills", spec = "P2 omitted = 0 (VT340 PRM ch. 14, \"0 or 2 (default)\"): unset pixels are set to the background, colour register 0 (xterm graphics_sixel.c)", gap = "by decision (2026-12-07): an omitted P2 stays transparent, because libsixel/img2sixel send ESC P q and rely on unpainted pixels for transparency; see docs/BUG_BACKLOG.md E", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq\"1;1;1;6#0;2;100;0;0#0@\x1b\\")
		img := sixel_image(c)
		return img != nil && img.pixels[4 * 5 + 3] == 255
	}},
	{id = "sixel.cursor-below", spec = "with sixel scrolling the cursor ends below the image", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bPq\"1;1;1;60#0;2;100;0;0#0~-~-~-~-~-~-~-~-~-~\x1b\\")
		row, _ := cursor(c)
		return row > 0
	}},
	// DECSDM (?80). ctlseqs (xterm patch #413) DECRST 80: "Disable Sixel Display
	// Mode (DECSDM) ... Turns on "Sixel Scrolling"". xterm 413 ptyx.h:3823
	// SixelScrolling(xw) is !(flags & MODE_DECSDM); with it off graphics_sixel.c
	// init_sixel_background places the image at 0,0 and finished_parsing leaves
	// the cursor alone. Default reset (charproc.c:754 sixelScrolling True), and
	// RIS restores it (ReallyReset). The VT330/VT340 manual reads the mode the
	// other way round; Term follows xterm (BASELINE.md Decisions).
	{id = "sixel.decsdm-80", spec = "?80 h (xterm DECSDM, no sixel scrolling): the cursor does not move", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;5H\x1b[?80h\x1bPq#0;2;100;0;0#0~\x1b\\")
		row, col := cursor(c)
		return row == 4 && col == 4
	}},
	{id = "sixel.decsdm-80.home", spec = "?80 h: the image is placed at the top-left of the screen (xterm get_new_graphic(xw, 0, 0))", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;5H\x1b[?80h\x1bPq#0;2;100;0;0#0~\x1b\\")
		img := sixel_image(c)
		if img == nil do return false
		p := placement(c, img.id, 0)
		return p != nil && p.y_row == 0 && p.x_col == 0
	}},
	{id = "sixel.decsdm-80.decrqm", spec = "DECRQM ?80 reports reset by default and set after ?80 h", run = proc(c: ^Ctx) -> bool {
		if !expect_reply(c, "\x1b[?80$p", "\x1b[?80;2$y") do return false
		feed(c, "\x1b[?80h")
		return expect_reply(c, "\x1b[?80$p", "\x1b[?80;1$y")
	}},
	{id = "sixel.decsdm-80.ris", spec = "RIS resets DECSDM to its default (xterm ReallyReset)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?80h\x1bc")
		return expect_reply(c, "\x1b[?80$p", "\x1b[?80;2$y")
	}},
	// XTSMGRAPHICS, ctlseqs (xterm patch #413): "CSI ? Pi ; Pa ; Pv S ... xterm
	// replies with a control sequence of the same form: CSI ? Pi ; Ps ; Pv S",
	// Ps 0 success, 1 error in Pi, 2 error in Pa, 3 failure. xterm 413
	// charproc.c CASE_GRAPHICS_ATTRIBUTES: no reply unless there are exactly 3
	// parameters; Pv follows only on success; geometry is width;height.
	// Term's sixel decoder has a fixed 256 registers, so set fails (Ps 3), and
	// its largest image every limit allows is 4096×4096 (kitty_limits.odin).
	{id = "sixel.xtsmgraphics", spec = "?1;1;0 S reads the colour register count", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?1;1;0S", "\x1b[?1;0;256S")
	}},
	{id = "sixel.xtsmgraphics.colors-max", spec = "?1;4;0 S reads the maximum register count", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?1;4;0S", "\x1b[?1;0;256S")
	}},
	{id = "sixel.xtsmgraphics.colors-reset", spec = "?1;2;0 S resets the count to its default and answers it", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?1;2;0S", "\x1b[?1;0;256S")
	}},
	{id = "sixel.xtsmgraphics.colors-set", spec = "?1;3;Pv S on a fixed register count answers failure (Ps 3) without Pv", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?1;3;16S", "\x1b[?1;3S")
	}},
	{id = "sixel.xtsmgraphics.geometry", spec = "?2;1;0 S reads the sixel geometry, width;height in pixels, the window bounded by the maximum", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?2;1;0S", "\x1b[?2;0;800;480S")
	}},
	{id = "sixel.xtsmgraphics.geometry-max", spec = "?2;4;0 S reads the maximum sixel geometry", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?2;4;0S", "\x1b[?2;0;4096;4096S")
	}},
	{id = "sixel.xtsmgraphics.geometry-set", spec = "?2;3;0 S: setting the geometry fails (xterm: \"disallows modifying those sizes\")", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?2;3;0S", "\x1b[?2;3S")
	}},
	{id = "sixel.xtsmgraphics.bad-item", spec = "?3;1;0 S (ReGIS, which Term lacks) answers error in Pi", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?3;1;0S", "\x1b[?3;1S")
	}},
	{id = "sixel.xtsmgraphics.bad-action", spec = "?1;5;0 S answers error in Pa", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?1;5;0S", "\x1b[?1;2S")
	}},
	{id = "sixel.xtsmgraphics.two-params", spec = "a request without exactly 3 parameters gets no reply", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?1;1S", "")
	}},
	{id = "sixel.xtsmgraphics.not-su", spec = "CSI ? … S is not SU: the screen does not scroll", run = proc(c: ^Ctx) -> bool {
		feed(c, "A\x1b[?1;1;0S")
		if at(c, 0, 0).char != 'A' do c.why = "the screen scrolled"
		return at(c, 0, 0).char == 'A'
	}},
	// ?1070, ctlseqs (xterm patch #413): "use private color registers for each
	// graphic". xterm 413: default set (charproc.c:762 privateColorRegisters
	// True); graphics.c init_graphic starts private registers from the
	// defaults, shared ones persist across graphics; RIS restores the default
	// mode and re-initialises the shared registers (reset_displayed_graphics).
	{id = "sixel.1070-private-registers", spec = "?1070 is set by default: a colour one image defines does not reach the next", run = proc(c: ^Ctx) -> bool {
		if !expect_reply(c, "\x1b[?1070$p", "\x1b[?1070;1$y") do return false
		feed(c, "\x1bPq#1;2;100;0;0#1~\x1b\\\x1bPq#1~\x1b\\")
		img := sixel_image(c)
		return img != nil && img.pixels[0] == extension.DEFAULT_SIXEL_PALETTE[1][0] && img.pixels[2] == extension.DEFAULT_SIXEL_PALETTE[1][2]
	}},
	{id = "sixel.1070.shared", spec = "?1070 l: the registers are shared, a colour one image defines reaches the next", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1070l")
		if !expect_reply(c, "\x1b[?1070$p", "\x1b[?1070;2$y") do return false
		feed(c, "\x1bPq#1;2;100;0;0#1~\x1b\\\x1bPq#1~\x1b\\")
		img := sixel_image(c)
		return img != nil && img.pixels[0] == 255 && img.pixels[1] == 0 && img.pixels[2] == 0
	}},
	{id = "sixel.1070.ris", spec = "RIS sets ?1070 again and resets the shared registers to their defaults", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1070l\x1bPq#1;2;100;0;0#1~\x1b\\\x1bc")
		if !expect_reply(c, "\x1b[?1070$p", "\x1b[?1070;1$y") do return false
		feed(c, "\x1b[?1070l\x1bPq#1~\x1b\\")
		img := sixel_image(c)
		return img != nil && img.pixels[0] == extension.DEFAULT_SIXEL_PALETTE[1][0] && img.pixels[2] == extension.DEFAULT_SIXEL_PALETTE[1][2]
	}},
}

// DECSC (ESC 7) / DECRC (ESC 8) and their aliases SCOSC/SCORC (CSI s / CSI u)
// and ?1048 h/l.
//   VT510 DECSC — https://vt100.net/docs/vt510-rm/DECSC.html: cursor position,
//     SGR attributes, character sets in GL and GR, wrap flag, DECOM, selective
//     erase attribute, pending SS2/SS3.
//   VT510 DECRC — https://vt100.net/docs/vt510-rm/DECRC.html: with nothing
//     saved, home, DECOM reset, attributes off, ASCII in GL.
//   xterm cursor.c CursorSave/CursorRestore: one saved cursor per screen
//     buffer (screen->sc[screen->whichBuf]); the restore mask DECSC_FLAGS is
//     ATTRIBUTES|ORIGIN|PROTECTED, so DECAWM is not restored, while the wrap
//     (last-column) flag do_wrap is. charproc.c CASE_ANSI_SC saves through the
//     same CursorSave when DECLRMM is off.
DECSC_CASES := [?]Case{
	{id = "decsc.sgr", spec = "DECRC restores the SGR attributes DECSC saved, set or reset (VT510 DECSC: character attributes set by SGR)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;31m\x1b7\x1b[0m\x1b8A\x1b[0m\x1b7\x1b[4m\x1b8B")
		a, b := at(c, 0, 0), at(c, 0, 1)
		return .Bold in a.style && a.fg == 1 && b.style == {} && b.fg == 7
	}},
	{id = "decsc.direct-colour", spec = "DECRC restores a direct (24-bit) colour (xterm CursorSave saves the colour state)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2;10;20;30;48;2;1;2;3m\x1b7\x1b[0m\x1b8X")
		d := dc(c, 0, 0)
		return d.has_fg && d.fg == {10, 20, 30} && d.has_bg && d.bg == {1, 2, 3}
	}},
	{id = "decsc.charsets", spec = "DECRC restores the G0-G3 designations (VT510 DECSC: character sets)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b(0\x1b7\x1b(B\x1b8q")
		return at(c, 0, 0).char == 0x2500
	}},
	{id = "decsc.gl-shift", spec = "DECRC restores which G-set is in GL (VT510 DECSC: character sets currently in GL)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b)0\x0e\x1b7\x0f\x1b8q")
		return at(c, 0, 0).char == 0x2500
	}},
	{id = "decsc.single-shift", spec = "DECRC restores a pending SS2/SS3 (VT510 DECSC: any single shift 2 or 3 sent)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b*0\x1bN\x1b7a\x1b8q")
		return at(c, 0, 0).char == 0x2500
	}},
	{id = "decsc.origin-mode", spec = "DECRC restores DECOM, set or reset (VT510 DECSC: state of origin mode)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;10r\x1b[?6h\x1b7\x1b[?6l\x1b8")
		set_ok := expect_reply(c, "\x1b[?6$p", "\x1b[?6;1$y")
		feed(c, "\x1b[?6l\x1b7\x1b[?6h\x1b8")
		return set_ok && expect_reply(c, "\x1b[?6$p", "\x1b[?6;2$y")
	}},
	{id = "decsc.wrap-flag", spec = "DECRC restores the last-column (wrap) flag (VT510 DECSC: wrap flag; xterm CursorRestore: do_wrap = wrap_flag)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;80HA\x1b7\x1b[5;5H\x1b8B")
		row, col := cursor(c)
		return at(c, 0, 79).char == 'A' && at(c, 1, 0).char == 'B' && row == 1 && col == 1
	}},
	{id = "decsc.decawm-not-restored", spec = "DECRC leaves DECAWM alone (xterm cursor.c DECSC_FLAGS = ATTRIBUTES|ORIGIN|PROTECTED; esctest SaveRestoreCursor_Wrap, xterm mode)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?7h\x1b7\x1b[?7l\x1b8")
		return expect_reply(c, "\x1b[?7$p", "\x1b[?7;2$y")
	}},
	{id = "decsc.per-screen", spec = "main and alternate screen each keep their own saved cursor (xterm CursorSave: screen->sc[screen->whichBuf])", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[3;2H\x1b7\x1b[?47h\x1b[7;6H\x1b7\x1b[?47l\x1b8")
		mr, mc := cursor(c)
		feed(c, "\x1b[?47h\x1b8")
		ar, ac := cursor(c)
		return mr == 2 && mc == 1 && ar == 6 && ac == 5
	}},
	{id = "decsc.1049-keeps-main", spec = "?1049 l restores the main screen's cursor even after a DECSC on the alternate screen (xterm: per-screen saved cursor)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;3H\x1b[?1049h\x1b[9;9H\x1b7\x1b[?1049l")
		row, col := cursor(c)
		return row == 3 && col == 2
	}},
	{id = "decrc.without-save", spec = "DECRC with nothing saved homes the cursor, resets DECOM, turns attributes off, maps ASCII into GL (VT510 DECRC)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;10r\x1b[?6h\x1b[1m\x1b(0\x1b[3;4H\x1b8")
		origin_ok := expect_reply(c, "\x1b[?6$p", "\x1b[?6;2$y")
		row, col := cursor(c)
		feed(c, "q")
		a := at(c, 0, 0)
		return origin_ok && row == 0 && col == 0 && a.char == 'q' && a.style == {}
	}},
	{id = "scosc.same-as-decsc", spec = "SCOSC/SCORC (CSI s / CSI u) save and restore what DECSC/DECRC do (xterm charproc.c CASE_ANSI_SC: CursorSave)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1m\x1b(0\x1b[s\x1b[0m\x1b(B\x1b[uq")
		a := at(c, 0, 0)
		return .Bold in a.style && a.char == 0x2500
	}},
}

@(private = "file")
itoa :: proc(buf: []u8, v: int) -> string {
	n, i := v, len(buf)
	if n == 0 { i -= 1; buf[i] = '0' }
	for n > 0 { i -= 1; buf[i] = u8('0' + n % 10); n /= 10 }
	copy(buf, buf[i:])
	return string(buf[:len(buf) - i])
}

@test
test_conformance_vt_osc :: proc(t: ^testing.T) {
	run_suite(t, "vt-modes", VT_MODES_CASES[:])
	run_suite(t, "decsc", DECSC_CASES[:])
	run_suite(t, "sgr", SGR_CASES[:])
	run_suite(t, "osc", OSC_CASES[:])
	run_suite(t, "device-queries", DEVICE_CASES[:])
	run_suite(t, "sixel", SIXEL_CASES[:])
}
