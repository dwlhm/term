package state_sync_tests

// Contract tests for the State Sync v1 model (SS13–SS16, SS18, SS19): restart
// epochs, event decoding, text/style/link fidelity, OSC 8400 grids,
// notifications and the post-stitch epoch. The model is stubbed, so these are
// red (Not_Implemented) today.

import "core:strings"
import "core:testing"
import cell "../../../src/core/terminal/cell"
import ss ".."
import terminal "../../../src/core/terminal"

// SS13: core restart -> the client gets a new epoch, no stale rows.
@(test)
test_ss13_core_restart_new_epoch :: proc(t: ^testing.T) {
	budget := ss.History_Budget{0, ss.DEFAULT_HISTORY_MAX}
	r := rig_open(t, 8, 40, budget)
	defer rig_close(r)
	rig_feed(r, "OLDSIDE stale row\r\n")
	if _, ok := rig_pump(t, r); !ok do return
	old := r.mirror.epoch
	// A restarted core: a fresh Attach_Sync on a terminal with other content.
	// The client counts a full-replacement frame (fresh attach) as a new epoch.
	ss.sync_destroy(&r.sync)
	if !testing.expect_value(t, ss.sync_init(&r.sync, ALL_CAPS, budget), ss.Error.None) do return
	terminal.terminal_reset(&r.term)
	rig_feed(r, "NEWSIDE fresh content\r\n")
	if _, ok := rig_pump(t, r); !ok do return
	if !testing.expectf(t, r.mirror.epoch > old, "epoch %v did not grow past %v", r.mirror.epoch, old) do return
	if !mirror_matches_core(t, r) do return
	for row in 0 ..< r.term.rows {
		if text := mirror_text(r, row); strings.contains(text, "OLDSIDE") {
			testing.expectf(t, false, "row %d still shows %q", row, text)
			return
		}
	}
}

// SS14: the reference decoder ignores unknown kinds and tail fields.
@(test)
test_ss14_unknown_events_ignored :: proc(t: ^testing.T) {
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	body := make([]u8, 2, context.allocator)
	defer delete(body)
	events := make([dynamic]ss.Event, 0, 3, context.allocator)
	defer delete(events)
	append(&events, ss.Title_Event{text = "T"})
	append(&events, ss.Unknown_Event{kind = 999, body = body})
	append(&events, ss.Bell_Event{})
	f := ss.Frame{seq = 1, base_seq = 0, events = events[:]}
	out := make([dynamic]ss.Event, 0, 4, context.allocator)
	defer delete(out)
	if !testing.expect_value(t, ss.mirror_apply(&r.mirror, &f, &out), ss.Error.None) do return
	if !testing.expectf(t, len(out) == 2, "want Title then Bell, got %d events", len(out)) do return
	title, ok := out[0].(ss.Title_Event)
	if !testing.expect(t, ok, "first event is not the title") do return
	if !testing.expect_value(t, title.text, "T") do return
	_, ok = out[1].(ss.Bell_Event)
	if !testing.expect(t, ok, "second event is not the bell") do return
	testing.expect_value(t, r.mirror.title, "T")
}

// SS15: EGC, wide characters, truecolor, underline style/colour, hyperlink.
@(test)
test_ss15_egc_wide_style_link :: proc(t: ^testing.T) {
	r := rig_open(t, 8, 40)
	defer rig_close(r)
	rig_feed(r, "\x1b[1;1He\xcc\x81x\x1b[2;1H\xf0\x9f\x91\x8d\xf0\x9f\x8f\xbdy")
	rig_feed(r, "\x1b[3;1H\x1b[38;5;9m\xe6\xbc\xa2\x1b[0mz")
	rig_feed(r, "\x1b[4;1H\x1b[38;2;10;20;30mTC\x1b[0m")
	rig_feed(r, "\x1b[5;1H\x1b[4:3m\x1b[58;2;1;2;3mCUR\x1b[0m")
	rig_feed(r, "\x1b[6;1H\x1b]8;;https://example.com\x07L\x1b]8;;\x07K")
	if _, ok := rig_pump(t, r); !ok do return
	if !_ss15_text(t, r) do return
	_ss15_styles(t, r)
}

@(private = "file")
_find_run :: proc(row: ss.Row, needle: string) -> (run: ss.Run, ok: bool) {
	for r in row.runs {
		if strings.contains(r.text, needle) do return r, true
	}
	return {}, false
}

@(private = "file")
_ss15_text :: proc(t: ^testing.T, r: ^Rig) -> bool {
	m0, ok := ss.mirror_row(&r.mirror, 0, 0)
	if !testing.expectf(t, ok, "mirror row 0 missing") do return false
	_, found := _find_run(m0, "e\xcc\x81")
	if !testing.expect(t, found, "combining cluster split across runs") do return false
	m1, ok1 := ss.mirror_row(&r.mirror, 0, 1)
	if !testing.expectf(t, ok1, "mirror row 1 missing") do return false
	_, found = _find_run(m1, "\xf0\x9f\x91\x8d\xf0\x9f\x8f\xbd")
	if !testing.expect(t, found, "emoji cluster split across runs") do return false
	m2, ok2 := ss.mirror_row(&r.mirror, 0, 2)
	if !testing.expectf(t, ok2, "mirror row 2 missing") do return false
	wide, found2 := _find_run(m2, "\xe6\xbc\xa2")
	if !testing.expect(t, found2, "wide char missing") do return false
	return testing.expect_value(t, wide.cells, u16(2))
}

@(private = "file")
_ss15_styles :: proc(t: ^testing.T, r: ^Rig) -> bool {
	m3, ok := ss.mirror_row(&r.mirror, 0, 3)
	if !testing.expectf(t, ok, "mirror row 3 missing") do return false
	fg_run, found := _find_run(m3, "TC")
	if !testing.expect(t, found, "no run with TC") do return false
	st := r.mirror.styles[fg_run.style]
	if !testing.expect_value(t, st.fg.kind, ss.Color_Kind.Rgb) do return false
	if !testing.expect_value(t, st.fg.rgb, [3]u8{10, 20, 30}) do return false
	m4, ok4 := ss.mirror_row(&r.mirror, 0, 4)
	if !testing.expectf(t, ok4, "mirror row 4 missing") do return false
	ul_run, found2 := _find_run(m4, "CUR")
	if !testing.expect(t, found2, "no run with CUR") do return false
	st = r.mirror.styles[ul_run.style]
	if !testing.expect_value(t, st.underline, cell.Underline_Style.Curly) do return false
	if !testing.expect_value(t, st.underline_color.kind, ss.Color_Kind.Rgb) do return false
	if !testing.expect_value(t, st.underline_color.rgb, [3]u8{1, 2, 3}) do return false
	if !testing.expect(t, .Underline in st.flags, "curly underline sets the Underline flag") do return false
	m5, ok5 := ss.mirror_row(&r.mirror, 0, 5)
	if !testing.expectf(t, ok5, "mirror row 5 missing") do return false
	link_run, found3 := _find_run(m5, "L")
	if !testing.expect(t, found3 && link_run.link != 0, "the link run has no link id") do return false
	return testing.expect_value(t, r.mirror.links[link_run.link], "https://example.com")
}

// SS16: OSC 8400 popup opened -> a Grid_Change Create; closed -> Destroy; no
// leftovers.
@(test)
test_ss16_osc8400_popup_grid_changes :: proc(t: ^testing.T) {
	r := rig_open(t, 12, 40)
	defer rig_close(r)
	rig_feed(r, "\x1b]8400;3;7;10;3;0;0;0;5;0;1;eA==\x07")
	f, ok := rig_pump(t, r)
	if !ok do return
	gc, found := _grid_change(f, 7)
	if !testing.expect(t, found, "no Grid_Change for popup 7") do return
	if !testing.expect_value(t, gc.op, ss.Grid_Op.Create) do return
	if !testing.expect_value(t, gc.desc.kind, ss.Grid_Kind.Popup) do return
	mg := ss.mirror_grid(&r.mirror, 7)
	if !testing.expect(t, mg != nil, "popup 7 missing from the mirror") do return
	if !testing.expect_value(t, mg.cols, u16(10)) do return
	if !testing.expect_value(t, mg.rows, u16(3)) do return
	rig_feed(r, "\x1b]8400;6;7\x07")
	f2, ok2 := rig_pump(t, r)
	if !ok2 do return
	gc2, found2 := _grid_change(f2, 7)
	if !testing.expect(t, found2, "no Grid_Change for popup 7 on close") do return
	if !testing.expect_value(t, gc2.op, ss.Grid_Op.Destroy) do return
	for v in f2.views {
		if v.grid == 7 {
			testing.expectf(t, false, "destroyed popup 7 still has rows in the frame")
			return
		}
	}
	testing.expect(t, ss.mirror_grid(&r.mirror, 7) == nil, "popup 7 is left over in the mirror")
}

@(private = "file")
_grid_change :: proc(f: ss.Frame, id: ss.Grid_Id) -> (gc: ss.Grid_Change, ok: bool) {
	for g in f.grids {
		if g.desc.id == id do return g, true
	}
	return {}, false
}

// SS18: OSC 9 / OSC 777 reach the client as NOTIFY. The core captures them
// itself (S6); no host sink is registered here.
@(test)
test_ss18_osc9_osc777_notify_events :: proc(t: ^testing.T) {
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	rig_feed(r, "\x1b]9;hello\x07")
	rig_feed(r, "\x1b]777;notify;T;B\x07")
	if _, ok := rig_pump(t, r); !ok do return
	if !testing.expectf(t, len(r.events) == 2, "want 2 notify events, got %d", len(r.events)) do return
	n1, ok := r.events[0].(ss.Notify_Event)
	if !testing.expect(t, ok, "first event is not a notify") do return
	if !testing.expect_value(t, n1.body, "hello") do return
	if !testing.expect_value(t, n1.title, "") do return
	n2, ok2 := r.events[1].(ss.Notify_Event)
	if !testing.expect(t, ok2, "second event is not a notify") do return
	if !testing.expect_value(t, n2.title, "T") do return
	testing.expect_value(t, n2.body, "B")
}

// SS19: during stitch no frames; afterwards one new-epoch frame. The "no
// frames while stitching" half is enforced by the core loop (S2); at model
// level: after sync_new_epoch the next frame has a greater epoch and its
// changed rows cover every visible row.
@(test)
test_ss19_new_epoch_after_stitch :: proc(t: ^testing.T) {
	r := rig_open(t, 6, 40)
	defer rig_close(r)
	if _, ok := rig_pump(t, r); !ok do return
	rig_feed(r, "before stitch\r\n")
	f, ok := rig_pump(t, r)
	if !ok do return
	if !testing.expect_value(t, ss.sync_new_epoch(&r.sync), ss.Error.None) do return
	if !_epoch_covers_screen(t, r, f.epoch) do return
	mirror_matches_core(t, r)
}

@(private = "file")
_epoch_covers_screen :: proc(t: ^testing.T, r: ^Rig, prev: ss.Epoch) -> bool {
	f, ok := rig_pump(t, r)
	if !ok do return false
	if !testing.expectf(t, f.epoch > prev, "epoch %v did not grow past %v", f.epoch, prev) do return false
	if !testing.expectf(t, len(f.views) == 1, "want 1 view, got %d", len(f.views)) do return false
	v := f.views[0]
	for i in 0 ..< int(v.rows) {
		found := false
		for row in v.changed {
			if row.line == v.top_line + ss.Line(i) do found = true
		}
		if !testing.expectf(t, found, "epoch frame misses visible row %d", i) do return false
	}
	return true
}
