package terminal_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import term ".."
import ext "../extension"
import grid "../grid"

@(test)
test_osc_surface_parse_opcodes :: proc(t: ^testing.T) {
	m_probe, ok_p := ext.osc_surface_parse("?")
	testing.expect(t, ok_p && m_probe.is_probe, "probe should parse")

	m_rst, ok_r := ext.osc_surface_parse("0")
	testing.expect(t, ok_r && m_rst.op == .Reset, "reset should parse")

	m_tgt, ok_t := ext.osc_surface_parse("1;42")
	testing.expect(t, ok_t && m_tgt.op == .Target && m_tgt.id == 42, "target 42 should parse")

	m_spl, ok_s := ext.osc_surface_parse("2;1;0;0;35;1")
	testing.expect(t, ok_s && m_spl.op == .Split, "split should parse")
	testing.expect_value(t, m_spl.id, u16(1))
	testing.expect_value(t, m_spl.ratio, 35)
	testing.expect_value(t, m_spl.focus, true)

	// "Confirm" in Base64 is "Q29uZmlybQ=="
	m_pop, ok_pop := ext.osc_surface_parse("3;10;30;8;0;0;0;5;2;1;Q29uZmlybQ==")
	testing.expect(t, ok_pop && m_pop.op == .Popup, "popup should parse")
	testing.expect_value(t, m_pop.id, u16(10))
	testing.expect_value(t, m_pop.w, 30)
	testing.expect_value(t, m_pop.h, 8)
	testing.expect_value(t, m_pop.chrome, ext.Surface_Chrome.Modal)
	testing.expect_value(t, string(m_pop.title_buf[:m_pop.title_len]), "Confirm")

	_, ok_bad := ext.osc_surface_parse("99;1")
	testing.expect(t, !ok_bad, "unknown opcode should fail")
}

@(test)
test_osc_surface_parse_popup_toggles :: proc(t: ^testing.T) {
	Case :: struct { payload: string, resizable, accept_input: bool }
	for c in ([?]Case{
		{"3;1", true, true},
		{"3;1;20;6;0;0;0;5;1;1", true, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==", true, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==;", true, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==;;", true, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==;0", false, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==;1", true, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==;0;0", false, false},
		{"3;1;20;6;0;0;0;5;1;1;eA==;0;1", false, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==;1;0", true, false},
		{"3;1;20;6;0;0;0;5;1;1;eA==;1;1", true, true},
		{"3;1;20;6;0;0;0;5;1;1;eA==;;0", true, false},
		{"3;1;20;6;0;0;0;5;1;1;;0;0", false, false}, // no title
		{"3;1;20;6;0;0;0;5;1;1;eA==;-1;7", true, true}, // any non-zero
		{"3;1;20;6;0;0;0;5;1;1;eA==;x;y", true, true}, // no number: the default
		{"3;1;20;6;0;0;0;5;1;1;eA==;0;0;9", false, false}, // a later field
	}) {
		cmd, ok := ext.osc_surface_parse(c.payload)
		testing.expectf(t, ok && cmd.op == .Popup && cmd.id == 1, "%q parses", c.payload)
		testing.expectf(t, cmd.resizable == c.resizable && cmd.accept_input == c.accept_input, "%q: resizable %v, accept_input %v", c.payload, cmd.resizable, cmd.accept_input)
	}
}

// accept_input = 0: the popup is the output target focus = 1 asks for, but never the focus.
@(test)
test_osc_surface_popup_without_input_never_has_the_focus :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 24, 80)
	defer term.terminal_destroy(&tm)

	term.terminal_feed_string(&tm, "\x1b]8400;2;1;0;0;50;1\x1b\\")
	split := term.terminal_surface_find(&tm, 1)
	testing.expect(t, split.resizable && split.accept_input, "a split has both")
	tm.focus_requested = false

	term.terminal_feed_string(&tm, "\x1b]8400;3;2;20;6;0;0;0;5;1;1;eA==;0;0\x1b\\BODY")
	p := term.terminal_surface_find(&tm, 2)
	testing.expect(t, !p.resizable && !p.accept_input)
	testing.expect_value(t, tm.focused_surface_id, u16(1))
	testing.expect(t, !tm.focus_requested, "nothing asks for the focus")
	testing.expect_value(t, rune(grid.grid_get_cell(&p.grid, 0, 0).char), 'B')

	term.terminal_feed_string(&tm, "\x1b]8400;4;2\x1b\\") // asked for by name
	testing.expect_value(t, tm.focused_surface_id, u16(1))

	// Sent again without the fields it has the defaults, and focus = 1 counts.
	term.terminal_feed_string(&tm, "\x1b]8400;3;2;20;6;0;0;0;5;1;1;eA==\x1b\\")
	testing.expect(t, p.resizable && p.accept_input)
	testing.expect_value(t, tm.focused_surface_id, u16(2))

	// Turned off while it has the focus, it gives it back.
	tm.focus_requested = false
	term.terminal_feed_string(&tm, "\x1b]8400;3;2;20;6;0;0;0;5;1;0;eA==;1;0\x1b\\")
	testing.expect(t, p.resizable && !p.accept_input)
	testing.expect_value(t, tm.focused_surface_id, u16(0))
	testing.expect(t, tm.focus_requested)
}

// A core that takes over from another gets the toggles from the paint, title or not.
@(test)
test_osc_surface_popup_toggles_survive_a_paint :: proc(t: ^testing.T) {
	src, dst: term.Terminal
	term.terminal_init(&src, 24, 80)
	defer term.terminal_destroy(&src)
	term.terminal_init(&dst, 24, 80)
	defer term.terminal_destroy(&dst)
	for title, i in ([2]string{"eA==", ""}) {
		for flags in 0 ..< 4 {
			term.terminal_feed_string(&src, fmt.tprintf("\x1b]8400;3;%d;20;6;0;0;0;5;1;0;%s;%d;%d\x1b\\", i * 4 + flags + 1, title, flags & 1, flags >> 1))
		}
	}
	out := make([dynamic]u8, context.temp_allocator)
	term.terminal_paint(&src, &out, 0)
	term.terminal_feed_bytes(&dst, out[:])
	testing.expect_value(t, len(dst.surfaces), 8)
	for &s in dst.surfaces {
		flags := (int(s.id) - 1) % 4
		testing.expectf(t, s.resizable == (flags & 1 != 0) && s.accept_input == (flags >> 1 != 0), "popup %d: %v %v", s.id, s.resizable, s.accept_input)
	}
}

@(test)
test_osc_surface_probe_and_split_isolation :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 10, 40)
	defer term.terminal_destroy(&tm)

	term.terminal_feed_string(&tm, "\x1b]8400;?\x1b\\")
	buf: [128]u8
	n := term.terminal_drain_response(&tm, buf[:])
	testing.expect_value(t, string(buf[:n]), "\x1b]8400;?1;layer=1\x1b\\")
	term.terminal_feed_string(&tm, "\x1b]8400;?\x07") // a BEL probe gets a BEL reply
	n = term.terminal_drain_response(&tm, buf[:])
	testing.expect_value(t, string(buf[:n]), "\x1b]8400;?1;layer=1\x07")

	// Create right split (id=1, ratio=50, focus=1) and write to both surfaces in one chunk
	term.terminal_feed_string(&tm,
		"\x1b]8400;2;1;0;0;50;1\x1b\\" +
		"RIGHT_PANE\r\nLINE2\r\n" +
		"\x1b]8400;1;0\x07" +
		"LEFT_ROOT",
	)
	n = term.terminal_drain_response(&tm, buf[:])
	testing.expect_value(t, n, 0)

	testing.expect_value(t, tm.grid.col_count, 20)
	testing.expect_value(t, rune(term.terminal_get_cell(&tm, 0, 0).char), 'L')
	testing.expect_value(t, rune(term.terminal_get_cell(&tm, 0, 4).char), '_')

	s1 := term.terminal_surface_find(&tm, 1)
	testing.expect(t, s1 != nil, "surface 1 must exist")
	testing.expect_value(t, s1.cell_rect, [4]int{20, 0, 20, 10})
	testing.expect_value(t, rune(grid.grid_get_cell(&s1.grid, 0, 0).char), 'R')
	testing.expect_value(t, rune(grid.grid_get_cell(&s1.grid, 1, 0).char), 'L')
}

@(test)
test_osc_surface_independent_scroll :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 4, 20)
	defer term.terminal_destroy(&tm)

	term.terminal_feed_string(&tm, "\x1b]8400;2;1;0;0;50;0\x1b\\")
	term.terminal_feed_string(&tm, "\x1b]8400;1;0\x07ROOT_TOP")
	// Switch to split 1 and scroll it 6 lines
	term.terminal_feed_string(&tm, "\x1b]8400;1;1\x07A\r\nB\r\nC\r\nD\r\nE\r\nF")

	// Root (0) row 0 must still be "ROOT_TOP" untouched by split 1's scrolling
	testing.expect_value(t, rune(term.terminal_get_cell(&tm, 0, 0).char), 'R')
	testing.expect_value(t, rune(term.terminal_get_cell(&tm, 0, 5).char), 'T')

	// Split (1) scrolled so row 0..'C', row 1..'D', row 2..'E', row 3..'F'
	s1 := term.terminal_surface_find(&tm, 1)
	testing.expect_value(t, rune(grid.grid_get_cell(&s1.grid, 0, 0).char), 'C')
	testing.expect_value(t, rune(grid.grid_get_cell(&s1.grid, 3, 0).char), 'F')
}

@(test)
test_osc_surface_popup_and_lifecycle_reset :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 24, 80)
	defer term.terminal_destroy(&tm)

	term.terminal_feed_string(&tm, "\x1b[?1049h")
	// Spawn centered modal popup 20x6 with focus=1 and title "Confirm"
	term.terminal_feed_string(&tm, "\x1b]8400;3;10;20;6;0;0;0;5;2;1;Q29uZmlybQ==\x1b\\POPUP_BODY")

	p := term.terminal_surface_find(&tm, 10)
	testing.expect(t, p != nil && p.kind == .Popup && p.visible, "popup 10 must be visible")
	testing.expect_value(t, p.cell_rect, [4]int{30, 9, 20, 6})
	testing.expect_value(t, term.terminal_surface_title(p), "Confirm")
	testing.expect_value(t, rune(grid.grid_get_cell(&p.grid, 0, 0).char), 'P')

	// Hide and re-show without losing grid content
	term.terminal_feed_string(&tm, "\x1b]8400;5;10;0\x1b\\")
	testing.expect(t, !p.visible, "popup 10 should be hidden")
	term.terminal_feed_string(&tm, "\x1b]8400;5;10;1\x1b\\")
	testing.expect(t, p.visible && rune(grid.grid_get_cell(&p.grid, 0, 0).char) == 'P', "popup 10 content preserved")

	// Leaving alternate screen (?1049l) must auto-destroy all child surfaces
	term.terminal_feed_string(&tm, "\x1b[?1049l")
	testing.expect_value(t, len(tm.surfaces), 0)
	testing.expect_value(t, tm.active_surface_id, u16(0))
	testing.expect_value(t, tm.focused_surface_id, u16(0))
}

@(test)
test_osc_surface_probe_and_paint_roundtrip :: proc(t: ^testing.T) {
	src: term.Terminal
	term.terminal_init(&src, 12, 40)
	defer term.terminal_destroy(&src)

	// The probe is answered by the Terminal (the core's: the only parser)
	term.terminal_feed_string(&src, "\x1b]8400;?\x1b\\")
	reply: [64]u8
	n := term.terminal_drain_response(&src, reply[:])
	testing.expect_value(t, string(reply[:n]), "\x1b]8400;?1;layer=1\x1b\\")

	// Create split 1 and popup 2, write content, and roundtrip through terminal_paint
	term.terminal_feed_string(&src,
		"\x1b[?1049h\x1b]8400;2;1;0;0;50;0\x1b\\ROOT_TXT" +
		"\x1b]8400;1;1\x07SPLIT_TXT" +
		"\x1b]8400;3;2;16;4;0;0;0;5;2;1;TW9kYWw=\x1b\\MODAL_TXT",
	)

	paint_buf := make([dynamic]u8)
	defer delete(paint_buf)
	term.terminal_paint(&src, &paint_buf, 0)

	dst: term.Terminal
	term.terminal_init(&dst, 12, 40)
	defer term.terminal_destroy(&dst)
	term.terminal_feed_bytes(&dst, paint_buf[:])

	testing.expect_value(t, len(dst.surfaces), 2)
	testing.expect_value(t, dst.focused_surface_id, u16(2))
	testing.expect_value(t, dst.active_surface_id, u16(2))
	testing.expect_value(t, rune(term.terminal_get_cell(&dst, 0, 0).char), 'R')

	ds1 := term.terminal_surface_find(&dst, 1)
	dp2 := term.terminal_surface_find(&dst, 2)
	testing.expect(t, ds1 != nil && dp2 != nil, "both surfaces reconstructed")
	testing.expect_value(t, rune(grid.grid_get_cell(&ds1.grid, 0, 0).char), 'S')
	testing.expect_value(t, rune(grid.grid_get_cell(&dp2.grid, 0, 0).char), 'M')
	testing.expect_value(t, term.terminal_surface_title(dp2), "Modal")
}

@(test)
test_osc_surface_per_surface_parser_isolation :: proc(t: ^testing.T) {
	src: term.Terminal
	term.terminal_init(&src, 12, 40)
	defer term.terminal_destroy(&src)

	// Root enables Kitty Keyboard Protocol (flags=1) and DECCKM (?1h)
	term.terminal_feed_string(&src, "\x1b[>1u\x1b[?1h")
	// Create Split 1 and enable only bracketed paste (?2004h) inside Split 1
	term.terminal_feed_string(&src, "\x1b]8400;2;1;0;0;50;1\x1b\\\x1b[?2004h")

	_, _, p0 := term.terminal_surface_parts(&src, 0)
	_, _, p1 := term.terminal_surface_parts(&src, 1)
	testing.expect_value(t, p0.kbd_flags[0], u8(1))
	testing.expect_value(t, p0.cursor_key_mode, true)
	testing.expect_value(t, p0.bracketed_paste, false)
	testing.expect_value(t, p1.kbd_depth, 0)
	testing.expect_value(t, p1.cursor_key_mode, false)
	testing.expect_value(t, p1.bracketed_paste, true)
}

@(private = "file")
_popup :: proc(id: int, focus: int) -> string {
	return fmt.tprintf("\x1b]8400;3;%d;10;3;0;0;0;5;0;%d;eA==\x07", id, focus)
}

// One chunk retargets mid-stream: popups created from inside a popup (the
// surface array grows past its capacity and moves), a close that shifts the
// running surface, and a surface that closes itself. Every byte must still
// reach the target that was active when it arrived.
@(test)
test_osc_surface_retarget_within_one_chunk :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 12, 40)
	defer term.terminal_destroy(&tm)

	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, _popup(1, 1))
	strings.write_string(&b, "A")
	for id in 2 ..= 11 do strings.write_string(&b, _popup(id, 0))
	strings.write_string(&b, "B\x1b]8400;1;11\x07Z\x1b]8400;6;2\x07Y")
	// Back to both: a stale parser copy would have left its cursor behind.
	strings.write_string(&b, "\x1b]8400;1;1\x07C\x1b]8400;1;11\x07W")
	strings.write_string(&b, "\x1b]8400;1;10\x07Q\x1b]8400;6;10\x07ROOT")
	term.terminal_feed_string(&tm, strings.to_string(b))

	testing.expect_value(t, len(tm.surfaces), 9)
	testing.expect_value(t, tm.active_surface_id, u16(0))
	p1 := term.terminal_surface_find(&tm, 1)
	p11 := term.terminal_surface_find(&tm, 11)
	testing.expect(t, p1 != nil && p11 != nil, "popups 1 and 11 survive")
	testing.expect_value(t, rune(grid.grid_get_cell(&p1.grid, 0, 0).char), 'A')
	testing.expect_value(t, rune(grid.grid_get_cell(&p1.grid, 0, 1).char), 'B')
	testing.expect_value(t, rune(grid.grid_get_cell(&p1.grid, 0, 2).char), 'C')
	testing.expect_value(t, rune(grid.grid_get_cell(&p11.grid, 0, 0).char), 'Z')
	testing.expect_value(t, rune(grid.grid_get_cell(&p11.grid, 0, 1).char), 'Y')
	testing.expect_value(t, rune(grid.grid_get_cell(&p11.grid, 0, 2).char), 'W')
	for ch, col in "ROOT" do testing.expect_value(t, rune(term.terminal_get_cell(&tm, 0, col).char), ch)
	testing.expect_value(t, rune(term.terminal_get_cell(&tm, 0, 4).char), ' ')
}

// A reset sent from inside a popup destroys that popup's parser; the rest of
// the chunk goes to the root.
@(test)
test_osc_surface_reset_from_inside_a_popup :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 12, 40)
	defer term.terminal_destroy(&tm)

	term.terminal_feed_string(&tm, "R")
	term.terminal_feed_string(&tm, strings.concatenate({_popup(1, 1), "A\x1b]8400;0\x07OK"}, context.temp_allocator))
	testing.expect_value(t, len(tm.surfaces), 0)
	for ch, col in "ROK" do testing.expect_value(t, rune(term.terminal_get_cell(&tm, 0, col).char), ch)
}
