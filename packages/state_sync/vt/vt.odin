package state_sync_vt

// The VT encoding of the model (spec 2, S8): what a client's Screen_Mirror
// holds, written as standard escape sequences for a host terminal (a pane of
// tmux, a terminal over SSH). It parses nothing and keeps no history: the
// host shows grid 0's screen, the cursor and the program's input modes, so
// bytes typed on the host are already what the program expects (D7).
// Lossy on purpose: images and OSC 8400 surfaces are not shown.

import "core:fmt"
import ss ".."
import parser "../../../src/core/terminal/parser"

Vt :: struct {
	rows, cols: int,            // the host's size
	top:        ss.Line,        // the line drawn at host row 0
	drawn:      bool,           // the host screen shows the mirror
	modes:      ss.Input_Modes, // what the host was asked for
	cursor:     string,         // DECTCEM + DECSCUSR sent last
}

// vt_begin takes the host terminal: its alternate screen, no autowrap (a row
// wider than the host is cut, not wrapped), an empty screen.
vt_begin :: proc(v: ^Vt, rows, cols: int, out: ^[dynamic]u8) {
	v^ = {rows = rows, cols = cols}
	append(out, "\x1b[?1049h\x1b[?7l\x1b[0m\x1b[2J\x1b[H")
}

// vt_end gives the host terminal back: modes off, cursor shown, main screen.
vt_end :: proc(v: ^Vt, out: ^[dynamic]u8) {
	_modes(v, {}, out)
	append(out, "\x1b[0m\x1b[?25h\x1b[0 q\x1b[?7h\x1b[?1049l")
}

// vt_resize: the host changed size; the next frame redraws everything.
vt_resize :: proc(v: ^Vt, rows, cols: int) {
	v.rows, v.cols, v.drawn = rows, cols, false
}

// vt_frame writes what the frame just applied to m changed on screen;
// new_epoch = m was replaced whole.
vt_frame :: proc(v: ^Vt, m: ^ss.Screen_Mirror, f: ^ss.Frame, new_epoch: bool, events: []ss.Event, out: ^[dynamic]u8) {
	if _, changed := f.hints.?; changed || new_epoch do _modes(v, m.hints.input_modes, out)
	if g := ss.mirror_grid(m, 0); g != nil do _screen(v, m, g, f, new_epoch, out)
	for ev in events do _event(ev, out)
	_cursor(v, m.cursor, out)
}

// _screen scrolls the host as far as top_line moved, then draws the rows
// that are new on screen or changed.
@(private = "file")
_screen :: proc(v: ^Vt, m: ^ss.Screen_Mirror, g: ^ss.Mirror_Grid, f: ^ss.Frame, new_epoch: bool, out: ^[dynamic]u8) {
	shown := min(int(g.rows), v.rows)
	moved := g.top_line - v.top
	dirty := make([]bool, shown, context.temp_allocator)
	if !v.drawn || new_epoch || moved < 0 || moved >= i64(shown) {
		append(out, "\x1b[0m\x1b[2J")
		for &d in dirty do d = true
	} else if moved > 0 {
		_put(out, "\x1b[0m\x1b[%dS", moved) // the whole screen scrolls: rows stay, only new ones are drawn
		for i in shown - int(moved) ..< shown do dirty[i] = true
	}
	for view in f.views do if view.grid == 0 {
		for row in view.changed {
			i := row.line - g.top_line
			if i >= 0 && i < i64(shown) do dirty[i] = true
		}
	}
	for d, i in dirty do if d do _row(v, m, i, out)
	v.top, v.drawn = g.top_line, true
}

// _row draws visible row i of grid 0 whole: its runs, then blank to the end.
// A row as wide as the host is not erased after: with autowrap off the cursor
// stays on the last column, and EL would erase the cell just written there.
@(private = "file")
_row :: proc(v: ^Vt, m: ^ss.Screen_Mirror, i: int, out: ^[dynamic]u8) {
	_put(out, "\x1b[%d;1H", i + 1)
	cells := 0
	if r, held := ss.mirror_row(m, 0, i); held {
		for run in r.runs {
			cells += int(run.cells)
			_sgr(m.styles[run.style], out)
			uri := m.links[run.link] if run.link != 0 else ""
			if uri != "" do _put(out, "\x1b]8;;%s\x1b\\", uri)
			append(out, run.text)
			if uri != "" do append(out, "\x1b]8;;\x1b\\")
		}
	}
	append(out, "\x1b[0m\x1b[K" if cells < v.cols else "\x1b[0m")
}

@(private = "file")
_cursor :: proc(v: ^Vt, c: ss.Cursor, out: ^[dynamic]u8) {
	_put(out, "\x1b[%d;%dH", int(c.row) + 1, int(c.col) + 1)
	shape := 2 // DECSCUSR: blinking = odd, steady = even
	switch c.shape {
	case .Block:     shape = 2
	case .Underline: shape = 4
	case .Beam:      shape = 6
	}
	if c.blink do shape -= 1
	state := fmt.tprintf("\x1b[?25%c\x1b[%d q", 'h' if c.visible && c.grid == 0 else 'l', shape)
	if state == v.cursor do return
	append(out, state)
	delete(v.cursor)
	v.cursor = fmt.aprint(state)
}

// vt_destroy frees what v keeps.
vt_destroy :: proc(v: ^Vt) {
	delete(v.cursor)
	v.cursor = ""
}

// _modes asks the host for what the program asked of its terminal, so the
// host encodes keys, mouse, pastes and focus as the program expects.
@(private = "file")
_modes :: proc(v: ^Vt, want: ss.Input_Modes, out: ^[dynamic]u8) {
	have := v.modes
	if want.key.app_cursor != have.key.app_cursor do _flag(out, 1, want.key.app_cursor)
	if want.key.kitty_flags != have.key.kitty_flags {
		if have.key.kitty_flags != 0 do append(out, "\x1b[<u")
		if want.key.kitty_flags != 0 do _put(out, "\x1b[>%du", want.key.kitty_flags)
	}
	if want.mouse.mode != have.mouse.mode {
		if n := _tracking(have.mouse.mode); n != 0 do _flag(out, n, false)
		if n := _tracking(want.mouse.mode); n != 0 do _flag(out, n, true)
	}
	if want.mouse.format != have.mouse.format {
		if n := _format(have.mouse.format); n != 0 do _flag(out, n, false)
		if n := _format(want.mouse.format); n != 0 do _flag(out, n, true)
	}
	if want.bracketed_paste != have.bracketed_paste do _flag(out, 2004, want.bracketed_paste)
	if want.report_focus != have.report_focus do _flag(out, 1004, want.report_focus)
	v.modes = want
}

@(private = "file")
_tracking :: proc(m: parser.Mouse_Tracking_Mode) -> int {
	switch m {
	case .None:         return 0
	case .X10:          return 9
	case .Normal:       return 1000
	case .Button_Event: return 1002
	case .Any_Event:    return 1003
	}
	return 0
}

@(private = "file")
_format :: proc(f: parser.Mouse_Format) -> int {
	switch f {
	case .X10:       return 0
	case .Sgr:       return 1006
	case .Sgr_Pixel: return 1016
	case .Utf8:      return 1005
	case .Urxvt:     return 1015
	}
	return 0
}

@(private = "file")
_flag :: proc(out: ^[dynamic]u8, mode: int, on: bool) {
	_put(out, "\x1b[?%d%c", mode, 'h' if on else 'l')
}

@(private)
_put :: proc(out: ^[dynamic]u8, format: string, args: ..any) {
	append(out, fmt.tprintf(format, ..args))
}
