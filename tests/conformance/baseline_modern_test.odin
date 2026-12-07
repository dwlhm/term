package conformance

// The Modern and Unicode tiers of terminfo.dev's "Terminal Baseline 2026"
// (BASELINE.md) that no other suite pins. terminfo.dev only scopes them; every
// case cites the spec clause it checks:
//   xterm ctlseqs — https://invisible-island.net/xterm/ctlseqs/ctlseqs.html
//   xterm modifyOtherKeys — xterm(1) "modifyOtherKeys", input.c ModifyOtherKeys
//   kitty underline styles — https://sw.kovidgoyal.net/kitty/underlines/
//   VT510 DSR — https://vt100.net/docs/vt510-rm/DSR-OS.html
//   Unicode width — https://github.com/contour-terminal/terminal-unicode-core
//     (grapheme clusters are the unit, a cluster with emoji presentation is two
//     columns), UAX #11 East Asian Width, UAX #29 grapheme clusters.
//
// Input goes through core_encode_input: the one encoder every viewer and
// automation input reaches the program through.

import "core:fmt"
import "core:testing"
import ss "../../packages/state_sync"
import terminal "../../src/core/terminal"
import cell "../../src/core/terminal/cell"
import extension "../../src/core/terminal/extension"
import ie "../../src/core/terminal/input_encode"
import core "../../src/features/session_core"
import session "../../src/features/session"
import wire "../../packages/state_sync/wire"
import build "../../packages/state_sync/build"

@(private = "file")
at :: proc(c: ^Ctx, row, col: int) -> cell.Semantic_Cell { return terminal.terminal_get_cell(&c.sess.term, row, col) }

@(private = "file")
dc :: proc(c: ^Ctx, row, col: int) -> cell.Direct_Color { return terminal.terminal_get_direct_color(&c.sess.term, row, col) }

// input encodes in for the program the way the core does; "" when the program
// did not ask for it.
@(private = "file")
input :: proc(c: ^Ctx, in_: ss.Input) -> string {
	out := make([dynamic]u8, context.temp_allocator)
	if core.core_encode_input(&c.sess.term.parser, in_, &out) != .None do return ""
	return string(out[:])
}

@(private = "file")
key :: proc(c: ^Ctx, k: ie.Key, ch: rune = 0, mods: ie.Mods = {}) -> string {
	return input(c, ie.Key_Event{key = k, char = ch, mods = mods, kind = .Press})
}

@(private = "file")
is :: proc(c: ^Ctx, got, want: string) -> bool {
	if got != want do c.why = fmt_q(got, want)
	return got == want
}

// cols_after prints s at the home position and returns the column the cursor
// moved to: the cells s occupies.
@(private = "file")
cols_after :: proc(c: ^Ctx, s: string) -> int {
	feed(c, "\x1b[H")
	feed(c, s)
	_, col := cursor(c)
	return col
}

@(private = "file")
width_is :: proc(c: ^Ctx, s: string, want: int) -> bool {
	got := cols_after(c, s)
	if got != want do c.why = fmt_q(fmt_int(got), fmt_int(want))
	return got == want
}

@(private = "file")
fmt_int :: proc(v: int) -> string {
	buf := make([]u8, 24, context.temp_allocator)
	n, i := v, len(buf)
	if n == 0 { i -= 1; buf[i] = '0' }
	for n > 0 { i -= 1; buf[i] = u8('0' + n % 10); n /= 10 }
	return string(buf[i:])
}

// push_frame gives a viewer session the frame a core sends when the screen's
// top is grid line top (top lines of history), as session_test.odin does.
@(private = "file")
push_frame :: proc(c: ^Ctx, seq: u64, top: i64) {
	rows := make([dynamic]ss.Row, context.temp_allocator)
	for line := top + 23; line >= 0; line -= 1 {
		run := new_clone([1]ss.Run{{cells = 4, text = fmt.tprintf("L%02d", line)}}, context.temp_allocator)
		append(&rows, ss.Row{line = line, gen = 1, runs = run[:]})
	}
	view := new_clone([1]ss.Grid_View{{top_line = top, history_count = top, rows = 24, cols = 80, changed = rows[:]}}, context.temp_allocator)
	f := ss.Frame{seq = seq, base_seq = seq - 1, epoch = 1, views = view[:]}
	msg := make([dynamic]u8, context.temp_allocator)
	at := wire.begin_message(&msg)
	wire.encode_frame(&f, &msg)
	wire.end_message(&msg, at)
	session.session_inbox_push(c.sess, msg[:])
	_, _ = session.session_drain(c.sess)
}

BASELINE_MODERN_CASES := [?]Case{
	// --- CNL (Modern 16): without DECLRMM; with it the column is xterm's
	// marginOptions (ctlseqs XTMARGINS), outside the baseline -------------
	{id = "cnl.stops-at-bottom-margin", spec = "CNL inside a scroll region stops at the bottom margin, in column 1 (ECMA-48 8.3.12: the first character position of the n-th following line; xterm CursorNextLine)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[2;4r\x1b[3;5H\x1b[99E")
		row, col := cursor(c)
		if row != 3 || col != 0 do c.why = fmt.tprintf("cursor %d,%d, want 3,0", row, col)
		return row == 3 && col == 0
	}},
	{id = "cnl.below-region-to-last-line", spec = "CNL begun below the scroll region stops at the last line, in column 1 (ECMA-48 8.3.12; xterm CursorDown outside the margins)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[2;4r\x1b[6;5H\x1b[99E")
		row, col := cursor(c)
		if row != 23 || col != 0 do c.why = fmt.tprintf("cursor %d,%d, want 23,0", row, col)
		return row == 23 && col == 0
	}},
	// --- SGR (Modern 3, 4, 11) --------------------------------------------
	{id = "sgr.4-4-dotted", spec = "SGR 4:4 dotted underline (kitty underlines: 4:4 dotted)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4:4mX")
		return .Underline in at(c, 0, 0).style && dc(c, 0, 0).underline_style == .Dotted
	}},
	{id = "sgr.4-5-dashed", spec = "SGR 4:5 dashed underline (kitty underlines: 4:5 dashed)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4:5mX")
		return .Underline in at(c, 0, 0).style && dc(c, 0, 0).underline_style == .Dashed
	}},
	{id = "sgr.48-5", spec = "SGR 48;5;Ps: background from the 256-colour palette (ctlseqs CSI Pm m, 48;5;Ps)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[48;5;200mX")
		return at(c, 0, 0).bg == 200 && !dc(c, 0, 0).has_bg
	}},
	{id = "sgr.48-5-colon", spec = "SGR 48:5:Ps, the ITU T.416 form of 48;5;Ps", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[48:5:17mX")
		return at(c, 0, 0).bg == 17
	}},

	// --- modifyOtherKeys (Modern 25) --------------------------------------
	// ctlseqs CSI > Pp ; Pv m (XTMODKEYS), Pp = 4: modifyOtherKeys; xterm(1):
	// 1 modifies other keys except those with well-known behaviour (Control+
	// letter, Control-Space → NUL), 2 modifies them too. formatOtherKeys 0
	// sends CSI 27 ; modifier ; code ~. Function keys are not affected.
	{id = "mok.2.ctrl-letter", spec = "modifyOtherKeys 2: Control+a is CSI 27;5;97 ~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2m")
		return is(c, key(c, .Char, 'a', {.Ctrl}), "\x1b[27;5;97~")
	}},
	{id = "mok.2.ctrl-space", spec = "modifyOtherKeys 2 includes the exceptions of 1: Control-Space is CSI 27;5;32 ~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2m")
		return is(c, key(c, .Char, ' ', {.Ctrl}), "\x1b[27;5;32~")
	}},
	{id = "mok.2.ctrl-digit", spec = "modifyOtherKeys 2: Control+1 is CSI 27;5;49 ~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2m")
		return is(c, key(c, .Char, '1', {.Ctrl}), "\x1b[27;5;49~")
	}},
	{id = "mok.2.ctrl-enter", spec = "modifyOtherKeys 2: a modified Return is CSI 27;mod;13 ~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2m")
		return is(c, key(c, .Enter, 0, {.Ctrl}), "\x1b[27;5;13~")
	}},
	{id = "mok.2.function-keys", spec = "modifyOtherKeys does not apply to function keys: Control+Up stays CSI 1;5 A", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2m")
		return is(c, key(c, .Up, 0, {.Ctrl}), "\x1b[1;5A")
	}},
	{id = "mok.1.ctrl-letter", spec = "modifyOtherKeys 1 keeps Control+letter well-known: Control+a is 0x01", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;1m")
		return is(c, key(c, .Char, 'a', {.Ctrl}), "\x01")
	}},
	{id = "mok.1.ctrl-space", spec = "modifyOtherKeys 1 keeps Control-Space a NUL", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;1m")
		return is(c, key(c, .Char, ' ', {.Ctrl}), "\x00")
	}},
	{id = "mok.1.ctrl-alt-letter", spec = "modifyOtherKeys 1: Control+Alt+a has no well-known form, CSI 27;7;97 ~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;1m")
		return is(c, key(c, .Char, 'a', {.Ctrl, .Alt}), "\x1b[27;7;97~")
	}},
	{id = "mok.1.ctrl-enter", spec = "modifyOtherKeys 1: a modified Return is CSI 27;mod;13 ~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;1m")
		return is(c, key(c, .Enter, 0, {.Ctrl}), "\x1b[27;5;13~")
	}},
	{id = "mok.0.off", spec = "CSI > 4 ; 0 m turns modifyOtherKeys off", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2m\x1b[>4;0m")
		return is(c, key(c, .Char, 'a', {.Ctrl}), "\x01")
	}},
	{id = "mok.reset", spec = "CSI > 4 m (no value) resets modifyOtherKeys to its initial value, off", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2m\x1b[>4m")
		return is(c, key(c, .Char, 'a', {.Ctrl}), "\x01")
	}},
	{id = "mok.not-sgr", spec = "CSI > 4 ; 2 m is XTMODKEYS, not SGR: the pen stays", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4;2mX")
		return .Underline not_in at(c, 0, 0).style
	}},

	// --- X10 mouse ?9 (Modern 27) -----------------------------------------
	// ctlseqs "X10 compatibility mode": an escape sequence only on button
	// press, CSI M Cb Cx Cy with Cb the button; modifiers are not reported
	// (those are Normal tracking's next three bits).
	{id = "mouse.9.press", spec = "?9: a press is CSI M Cb Cx Cy, +32 offsets", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?9h")
		return is(c, input(c, ie.Mouse_Event{kind = .Press, button = .Left, col = 1, row = 1}), "\x1b[M !!")
	}},
	{id = "mouse.9.no-release", spec = "?9 reports presses only: a release sends nothing", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?9h")
		return is(c, input(c, ie.Mouse_Event{kind = .Release, button = .Left, col = 1, row = 1}), "")
	}},
	{id = "mouse.9.no-motion", spec = "?9 reports presses only: a drag sends nothing", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?9h")
		return is(c, input(c, ie.Mouse_Event{kind = .Motion, button = .Left, col = 2, row = 2}), "")
	}},
	{id = "mouse.9.no-modifiers",spec = "?9 does not report modifiers: Shift+Ctrl+press is still Cb = button", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?9h")
		return is(c, input(c, ie.Mouse_Event{kind = .Press, button = .Right, mods = {.Shift, .Ctrl}, col = 1, row = 1}), "\x1b[M\"!!")
	}},

	// --- Focus ?1004 (Modern 34) ------------------------------------------
	{id = "focus.1004.in-out", spec = "?1004: focus in is CSI I, focus out CSI O", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1004h")
		return is(c, input(c, ss.Focus_Input{focused = true}), "\x1b[I") && is(c, input(c, ss.Focus_Input{focused = false}), "\x1b[O")
	}},
	{id = "focus.off", spec = "without ?1004 focus changes are not reported", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1004h\x1b[?1004l")
		return is(c, input(c, ss.Focus_Input{focused = true}), "")
	}},

	// --- ?47 legacy alternate screen (Modern 39) --------------------------
	{id = "47.switch", spec = "?47 h shows the alternate screen, ?47 l the normal one again", run = proc(c: ^Ctx) -> bool {
		feed(c, "MAIN\x1b[?47h")
		in_alt := terminal.terminal_in_alt_screen(&c.sess.term) && at(c, 0, 0).char != 'M'
		feed(c, "\x1b[?47l")
		return in_alt && !terminal.terminal_in_alt_screen(&c.sess.term) && at(c, 0, 0).char == 'M'
	}},
	{id = "47.keeps-cursor", spec = "?47 does not save or restore the cursor (unlike ?1049)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[2;3H\x1b[?47h\x1b[5;6H\x1b[?47l")
		row, col := cursor(c)
		return row == 4 && col == 5
	}},

	// --- Alternate scroll ?1007 (Modern 42) -------------------------------
	// ctlseqs ?1007 "Enable Alternate Scroll Mode" (xterm alternateScroll): on
	// the alternate screen, without mouse tracking, the wheel sends cursor
	// up/down keys; reset disables it.
	{id = "1007.wheel-arrows", spec = "?1007 h: on the alternate screen the wheel sends Up/Down", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1007h\x1b[?1049h")
		return is(c, input(c, ss.Wheel_Input{steps = 1, col = 1, row = 1}), "\x1b[A") &&
			is(c, input(c, ss.Wheel_Input{steps = -2, col = 1, row = 1}), "\x1b[B\x1b[B")
	}},
	{id = "1007.decckm", spec = "?1007 sends the cursor keys as DECCKM encodes them (SS3 A)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1007h\x1b[?1h\x1b[?1049h")
		return is(c, input(c, ss.Wheel_Input{steps = 1, col = 1, row = 1}), "\x1bOA")
	}},
	{id = "1007.reset", spec = "?1007 l disables alternate scroll: the wheel sends no keys", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1007l\x1b[?1049h")
		return is(c, input(c, ss.Wheel_Input{steps = 1, col = 1, row = 1}), "")
	}},
	{id = "1007.mouse-tracking-wins", spec = "with mouse tracking on, the wheel is a mouse report, not keys", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1007h\x1b[?1049h\x1b[?1000h\x1b[?1006h")
		return is(c, input(c, ss.Wheel_Input{steps = 1, col = 3, row = 4}), "\x1b[<64;3;4M")
	}},
	{id = "1007.main-screen", spec = "alternate scroll applies to the alternate screen only", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1007h")
		return is(c, input(c, ss.Wheel_Input{steps = 1, col = 1, row = 1}), "")
	}},

	// --- Viewport holds on output (Modern 43) -----------------------------
	// No VT spec covers the view: xterm(1) makes it a choice (scrollTtyOutput,
	// "whether output … should automatically cause the scrollbar to go to the
	// bottom"); the baseline asks for scrollTtyOutput false, as kitty, Ghostty
	// and WezTerm behave. The view lives in a viewer, so these cases make the
	// session a viewer and feed it the state-sync frames a core sends.
	{id = "viewport.holds-on-output", spec = "xterm scrollTtyOutput false: a view scrolled into history keeps its lines while output scrolls the screen",
	 run = proc(c: ^Ctx) -> bool {
		session.session_enable_sync(c.sess)
		push_frame(c, 1, 10)
		c.sess.scroll_offset = 5
		before := c.sess.term.grid.scrolled - i64(c.sess.scroll_offset)
		push_frame(c, 2, 13) // three lines of output scrolled into history
		after := c.sess.term.grid.scrolled - i64(c.sess.scroll_offset)
		if after != before do c.why = fmt_q(fmt_int(int(after)), fmt_int(int(before)))
		return after == before
	}},
	{id = "viewport.bottom-follows", spec = "a view at the bottom keeps following output", run = proc(c: ^Ctx) -> bool {
		session.session_enable_sync(c.sess)
		push_frame(c, 1, 10)
		push_frame(c, 2, 13)
		return c.sess.scroll_offset == 0
	}},

	// --- Reports (Modern 53, 56) ------------------------------------------
	{id = "dsr.5", spec = "DSR 5 (CSI 5 n) answers CSI 0 n, no malfunction (VT510 DSR operating status)", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[5n", "\x1b[0n")
	}},
	{id = "xtwinops.18", spec = "CSI 18 t answers CSI 8 ; rows ; cols t (ctlseqs XTWINOPS 18: text area in characters)", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[18t", "\x1b[8;24;80t")
	}},

	// --- Dynamic colour resets (Modern 66, 68) ----------------------------
	{id = "osc110.reset", spec = "OSC 110 resets the text foreground: OSC 10 ; ? answers the default again", run = proc(c: ^Ctx) -> bool {
		before := ask(c, "\x1b]10;?\x1b\\")
		feed(c, "\x1b]10;rgb:00/ff/00\x1b\\\x1b]110\x1b\\")
		return expect_reply(c, "\x1b]10;?\x1b\\", before)
	}},
	{id = "osc110.only-fg", spec = "OSC 110 resets the foreground only: a set background stays", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/00/00\x1b\\\x1b]110\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/0000/0000\x1b\\")
	}},
	{id = "osc112.reset", spec = "OSC 112 resets the cursor colour: OSC 12 ; ? answers the default again", run = proc(c: ^Ctx) -> bool {
		before := ask(c, "\x1b]12;?\x1b\\")
		feed(c, "\x1b]12;rgb:ff/00/00\x1b\\\x1b]112\x1b\\")
		got := ask(c, "\x1b]12;?\x1b\\")
		if got != before || len(got) < 9 || got[:9] != "\x1b]12;rgb:" do c.why = fmt_q(got, before)
		return got == before && len(got) >= 9 && got[:9] == "\x1b]12;rgb:"
	}},
	{id = "osc12.query-after-set", spec = "OSC 12 ; ? answers the cursor colour OSC 12 set (ctlseqs: Ps = 12 text cursor color)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]12;rgb:ff/00/00\x1b\\")
		return expect_reply(c, "\x1b]12;?\x1b\\", "\x1b]12;rgb:ffff/0000/0000\x1b\\")
	}},
	{id = "osc112.only-cursor", spec = "OSC 112 resets the cursor colour only: a set background stays", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;rgb:ff/00/00\x1b\\\x1b]112\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:ffff/0000/0000\x1b\\")
	}},
	// Setting OSC 10 / 12 (Modern 47, 64) and undoing it (66, 68). ctlseqs:
	// "Ps = 1 0 -> Change VT100 text foreground color to Pt", "Ps = 1 2 ->
	// Change text cursor color to Pt", "The dynamic colors can also be reset
	// to their default (resource) values: Ps = 1 1 0 … 1 1 2".
	{id = "osc110.undoes-set", spec = "OSC 110 undoes an OSC 10 set: the answer goes from the set colour back to the default", run = proc(c: ^Ctx) -> bool {
		before := ask(c, "\x1b]10;?\x1b\\")
		feed(c, "\x1b]10;rgb:00/ff/00\x1b\\")
		if !expect_reply(c, "\x1b]10;?\x1b\\", "\x1b]10;rgb:0000/ffff/0000\x1b\\") do return false
		feed(c, "\x1b]110\x1b\\")
		return expect_reply(c, "\x1b]10;?\x1b\\", before)
	}},
	{id = "osc112.undoes-set", spec = "OSC 112 undoes an OSC 12 set: the answer goes from the set colour back to the default", run = proc(c: ^Ctx) -> bool {
		before := ask(c, "\x1b]12;?\x1b\\")
		feed(c, "\x1b]12;rgb:ff/00/00\x1b\\")
		if !expect_reply(c, "\x1b]12;?\x1b\\", "\x1b]12;rgb:ffff/0000/0000\x1b\\") do return false
		feed(c, "\x1b]112\x1b\\")
		return expect_reply(c, "\x1b]12;?\x1b\\", before)
	}},
	{id = "osc110.keeps-cursor", spec = "OSC 110 resets the foreground only: a set cursor colour stays", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]10;rgb:00/ff/00\x1b\\\x1b]12;rgb:ff/00/00\x1b\\\x1b]110\x1b\\")
		return expect_reply(c, "\x1b]12;?\x1b\\", "\x1b]12;rgb:ffff/0000/0000\x1b\\")
	}},
	{id = "osc10.bel-after-set", spec = "a BEL query of a set foreground answers OSC 10 ; rgb:… BEL (the query's terminator, as OSC 11)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]10;rgb:12/34/56\x07")
		return expect_reply(c, "\x1b]10;?\x07", "\x1b]10;rgb:1212/3434/5656\x07")
	}},
	{id = "osc12.sharp-form", spec = "OSC 12 reads XParseColor #RRGGBB as OSC 11 does", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]12;#ea7552\x1b\\")
		return expect_reply(c, "\x1b]12;?\x1b\\", "\x1b]12;rgb:eaea/7575/5252\x1b\\")
	}},
	// The colours a program sets are drawn by the viewer, which sees the core
	// only through state-sync frames: they must travel in them.
	{id = "osc11.reaches-viewer", spec = "an OSC 11 background set in the core is the viewer's background", run = proc(c: ^Ctx) -> bool {
		v: Viewer
		viewer_open(&v)
		defer viewer_close(&v)
		feed(c, "\x1b]11;rgb:12/34/56\x1b\\")
		viewer_push(c, &v)
		return viewer_color(c, &v, .Background, {0x12, 0x34, 0x56})
	}},
	{id = "osc10.reaches-viewer", spec = "an OSC 10 foreground set in the core is the viewer's default foreground", run = proc(c: ^Ctx) -> bool {
		v: Viewer
		viewer_open(&v)
		defer viewer_close(&v)
		feed(c, "\x1b]10;rgb:ab/cd/ef\x1b\\")
		viewer_push(c, &v)
		return viewer_color(c, &v, .Foreground, {0xab, 0xcd, 0xef})
	}},
	{id = "osc12.reaches-viewer", spec = "an OSC 12 cursor colour set in the core is the viewer's cursor colour", run = proc(c: ^Ctx) -> bool {
		v: Viewer
		viewer_open(&v)
		defer viewer_close(&v)
		feed(c, "\x1b]12;#ff8000\x1b\\")
		viewer_push(c, &v)
		return viewer_color(c, &v, .Cursor, {0xff, 0x80, 0x00})
	}},
	{id = "osc110.reaches-viewer", spec = "OSC 110/111/112 in the core return the viewer to its own colours", run = proc(c: ^Ctx) -> bool {
		v: Viewer
		viewer_open(&v)
		defer viewer_close(&v)
		feed(c, "\x1b]10;#010203\x1b\\\x1b]11;#040506\x1b\\\x1b]12;#070809\x1b\\")
		viewer_push(c, &v)
		if !viewer_color(c, &v, .Cursor, {7, 8, 9}) do return false
		feed(c, "\x1b]110\x1b\\\x1b]111\x1b\\\x1b]112\x1b\\")
		viewer_push(c, &v)
		for which in extension.Dynamic_Color {
			if _, set := terminal.terminal_dynamic_color(&v.sess.term, which); set {
				c.why = fmt.tprintf("%v still set in the viewer", which)
				return false
			}
		}
		return true
	}},
}

// Viewer: a viewer session showing c's core session through state-sync
// frames, built, encoded, decoded and acknowledged as a core and a viewer do
// (the Core cases use it too).
Viewer :: struct {
	sync: ss.Attach_Sync,
	sess: ^session.Terminal_Session,
}

viewer_open :: proc(v: ^Viewer) {
	_ = ss.sync_init(&v.sync, {.State_Sync}, {0, ss.DEFAULT_HISTORY_MAX})
	v.sess = session.session_create({cols = 80, rows = 24, xpixel = 800, ypixel = 480}, 0, {})
	session.session_enable_sync(v.sess)
}

viewer_close :: proc(v: ^Viewer) {
	session.session_destroy(v.sess)
	ss.sync_destroy(&v.sync)
}

// viewer_push sends the viewer the frame for c's state now.
viewer_push :: proc(c: ^Ctx, v: ^Viewer) {
	f: ss.Frame
	_ = build.frame_build(&c.sess.term, &v.sync, &f, context.temp_allocator)
	msg := make([dynamic]u8, context.temp_allocator)
	at := wire.begin_message(&msg)
	wire.encode_frame(&f, &msg)
	wire.end_message(&msg, at)
	session.session_inbox_push(v.sess, msg[:])
	_, _ = session.session_drain(v.sess)
	_ = ss.sync_ack(&v.sync, f.seq)
}

@(private = "file")
viewer_color :: proc(c: ^Ctx, v: ^Viewer, which: extension.Dynamic_Color, want: [3]u8) -> bool {
	got, set := terminal.terminal_dynamic_color(&v.sess.term, which)
	if !set || got != want do c.why = fmt.tprintf("viewer %v: got %v (set %v), want %v", which, got, set, want)
	return set && got == want
}

// Term segments every line into grapheme clusters (UAX #29) and gives a
// cluster one width (unicode_width.cluster_width), always: the behaviour
// terminal-unicode-core specifies for mode 2027 set. These cases assert that
// spec; whether DECRQM reports it is Unicode 7 (`2027.grapheme-mode`).
BASELINE_UNICODE_CASES := [?]Case{
	{id = "width.emoji", spec = "an emoji with default emoji presentation (UAX #11 W, U+1F600) is two columns", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "\U0001F600", 2) && .Wide_Lead in at(c, 0, 0).flags
	}},
	{id = "width.zwj-sequence", spec = "terminal-unicode-core: a ZWJ sequence (👨‍👩‍👧) is one cluster of two columns", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "\U0001F468‍\U0001F469‍\U0001F467", 2)
	}},
	{id = "width.flag", spec = "terminal-unicode-core: a regional-indicator pair (🇯🇵, UAX #29 GB12) is one cluster of two columns", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "\U0001F1EF\U0001F1F5", 2)
	}},
	{id = "width.flag-then-flag", spec = "UAX #29 GB12/13: regional indicators pair up, so two flags are two clusters (four columns)", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "\U0001F1EF\U0001F1F5\U0001F1FA\U0001F1F8", 4)
	}},
	{id = "width.vs16", spec = "terminal-unicode-core: VS16 gives a text-default emoji (❤ U+2764) emoji presentation, two columns", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "❤️", 2)
	}},
	{id = "width.text-default", spec = "without VS16 a text-default emoji (❤ U+2764, UAX #11 N) is one column", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "❤", 1)
	}},
	{id = "width.combining", spec = "a combining mark (U+0301, Mn) takes no column: it joins the base cluster (UAX #29 GB9)", run = proc(c: ^Ctx) -> bool {
		if !width_is(c, "é", 1) do return false
		return .Has_Egc in at(c, 0, 0).flags && at(c, 0, 1).char != 0x0301
	}},
	{id = "width.combining-stack", spec = "several combining marks still take no column", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "à̖̗b", 2)
	}},
	{id = "width.ambiguous-narrow", spec = "East Asian Ambiguous (UAX #11 A: α U+03B1, ① U+2460, ─ U+2500) is narrow, as in a non-CJK context", run = proc(c: ^Ctx) -> bool {
		return width_is(c, "α①─", 3)
	}},
	{id = "wrap.wide-at-last-column", spec = "a wide character that does not fit in the last column goes whole to the next line (terminal-unicode-core; xterm)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;80H中")
		row, col := cursor(c)
		return row == 1 && col == 2 && at(c, 1, 0).char == 0x4E2D && .Wide_Lead in at(c, 1, 0).flags && at(c, 0, 79).char != 0x4E2D
	}},
	{id = "wrap.wide-fits-last-two", spec = "a wide character that fits in the last two columns stays on the line", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;79H中")
		return at(c, 0, 78).char == 0x4E2D && .Wide_Continuation in at(c, 0, 79).flags
	}},
}

@test
test_conformance_baseline :: proc(t: ^testing.T) {
	run_suite(t, "baseline-modern", BASELINE_MODERN_CASES[:])
	run_suite(t, "baseline-unicode", BASELINE_UNICODE_CASES[:])
}
