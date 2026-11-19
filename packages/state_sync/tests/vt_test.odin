package state_sync_tests

// The VT encoding (spec 2, S8): frames the core built, applied to a client's
// mirror and written as escape sequences into a host terminal (a Terminal of
// Term's own playing tmux or SSH's terminal), show what the core shows.

import "core:fmt"
import "core:strings"
import "core:testing"
import ss ".."
import vt "../vt"
import terminal "../../../src/core/terminal"

@(private = "file")
_Host :: struct {
	term: terminal.Terminal,
	v:    vt.Vt,
	out:  [dynamic]u8,
}

@(private = "file")
_host_open :: proc(rows, cols: int) -> ^_Host {
	h := new(_Host)
	terminal.terminal_init(&h.term, rows, cols)
	vt.vt_begin(&h.v, rows, cols, &h.out)
	return h
}

@(private = "file")
_host_close :: proc(h: ^_Host) {
	vt.vt_destroy(&h.v)
	terminal.terminal_destroy(&h.term)
	delete(h.out)
	free(h)
}

// _show: the core's next frame reaches the mirror, then the host as bytes
// (sent: what went to the host).
@(private = "file")
_show :: proc(t: ^testing.T, r: ^Rig, h: ^_Host) -> (sent: string, ok: bool) {
	epoch := r.mirror.epoch
	clear(&r.events)
	f := rig_pump(t, r) or_return
	vt.vt_frame(&h.v, &r.mirror, &f, r.mirror.epoch != epoch, r.events[:], &h.out)
	terminal.terminal_feed_bytes(&h.term, h.out[:])
	sent = strings.clone(string(h.out[:]), context.temp_allocator)
	clear(&h.out)
	return sent, true
}

@(private = "file")
_text :: proc(t: ^terminal.Terminal, row: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in 0 ..< t.cols do terminal.terminal_cell_append_utf8(&b, &t.egc_pool, terminal.terminal_get_cell(t, row, c))
	return strings.trim_right_space(strings.to_string(b))
}

// _same: the host shows the core's screen, colours and cursor.
@(private = "file")
_same :: proc(t: ^testing.T, r: ^Rig, h: ^_Host, loc := #caller_location) -> bool {
	for row in 0 ..< r.term.rows {
		if !testing.expectf(t, _text(&h.term, row) == _text(&r.term, row), "row %d: host %q, core %q", row, _text(&h.term, row), _text(&r.term, row), loc = loc) do return false
		for col in 0 ..< r.term.cols {
			a, b := terminal.terminal_get_cell(&r.term, row, col), terminal.terminal_get_cell(&h.term, row, col)
			da, db := terminal.terminal_get_direct_color(&r.term, row, col), terminal.terminal_get_direct_color(&h.term, row, col)
			same := a.style == b.style && (da.has_fg || a.fg == b.fg) && (da.has_bg || a.bg == b.bg) && da.has_fg == db.has_fg && da.fg == db.fg
			if !testing.expectf(t, same, "cell %d,%d style differs", row, col, loc = loc) do return false
		}
	}
	cc, hc := r.term.parser.cursor, h.term.parser.cursor
	return testing.expectf(t, cc.row == hc.row && cc.col == hc.col, "cursor %d,%d vs host %d,%d", cc.row, cc.col, hc.row, hc.col, loc = loc)
}

@(test)
test_vt_host_shows_the_core_screen :: proc(t: ^testing.T) {
	r := rig_open(t, 8, 40)
	defer rig_close(r)
	h := _host_open(8, 40)
	defer _host_close(h)
	rig_feed(r, "\x1b[1;31mred\x1b[0m \x1b[38;2;1;2;3mrgb\x1b[0m 漢字 é\r\n$ ")
	if _, ok := _show(t, r, h); !ok || !_same(t, r, h) do return
	for i in 0 ..< 20 do rig_feed(r, fmt.tprintf("line %d\r\n", i))
	if _, ok := _show(t, r, h); !ok || !_same(t, r, h) do return
	// one more line scrolls the host by one and draws only what is new
	rig_feed(r, "one more\r\n")
	sent, ok := _show(t, r, h)
	if !ok || !_same(t, r, h) do return
	testing.expectf(t, strings.contains(sent, "\x1b[1S") && !strings.contains(sent, "\x1b[2J") && strings.count(sent, "\x1b[K") <= 2, "a one-line scroll redrew more: %q", sent)
	// a full-screen program on the alternate screen, and back
	rig_feed(r, "\x1b[?1049h\x1b[2J\x1b[3;5Hin vim\x1b[5;1H~")
	if _, ok2 := _show(t, r, h); !ok2 || !_same(t, r, h) do return
	rig_feed(r, "\x1b[?1049l")
	if _, ok3 := _show(t, r, h); !ok3 || !_same(t, r, h) do return
}

// A row as wide as the host keeps its last cell, drawn alone or redrawn
// whole when the main screen comes back from the alternate one.
@(test)
test_vt_host_keeps_the_last_column :: proc(t: ^testing.T) {
	r := rig_open(t, 6, 20)
	defer rig_close(r)
	h := _host_open(6, 20)
	defer _host_close(h)
	rig_feed(r, "abcdefghijklmnopqrstUVWXYZ\r\n$ ")
	if _, ok := _show(t, r, h); !ok || !_same(t, r, h) do return
	rig_feed(r, "\x1b[?1049h\x1b[2Jalt")
	if _, ok := _show(t, r, h); !ok || !_same(t, r, h) do return
	rig_feed(r, "\x1b[?1049l")
	if _, ok := _show(t, r, h); !ok || !_same(t, r, h) do return
	testing.expect_value(t, _text(&h.term, 0), "abcdefghijklmnopqrst")
}

@(test)
test_vt_host_gets_the_program_modes_and_events :: proc(t: ^testing.T) {
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	h := _host_open(4, 20)
	defer _host_close(h)
	rig_feed(r, "\x1b[?2004h\x1b[?1h\x1b[?1000h\x1b[?1006h\x1b[?1004h\x1b[>1u\x1b]2;my title\x07")
	if _, ok := _show(t, r, h); !ok do return
	p := &h.term.parser
	testing.expect(t, p.bracketed_paste && p.cursor_key_mode && p.report_focus, "paste, DECCKM and focus reach the host")
	testing.expect(t, p.mouse_mode == .Normal && p.mouse_format == .Sgr, "mouse tracking reaches the host")
	testing.expect_value(t, terminal.terminal_kitty_keyboard_flags(&h.term), u8(1))
	testing.expect_value(t, terminal.terminal_title(&h.term), "my title")
	// the program drops them: so does the host; vt_end leaves it clean
	rig_feed(r, "\x1b[?2004l\x1b[?1000l\x1b[<u")
	if _, ok := _show(t, r, h); !ok do return
	testing.expect(t, !p.bracketed_paste && p.mouse_mode == .None && terminal.terminal_kitty_keyboard_flags(&h.term) == 0, "dropped modes are dropped on the host")
	vt.vt_end(&h.v, &h.out)
	terminal.terminal_feed_bytes(&h.term, h.out[:])
	testing.expect(t, !p.cursor_key_mode && !p.report_focus && !p.in_alt_screen, "the host is given back as it was")
}
