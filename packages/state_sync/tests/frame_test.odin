package state_sync_tests

// Contract tests for the State Sync v1 model. The model is stubbed, so these
// tests go red (Not_Implemented) today and must pass once it is implemented.

import "core:fmt"
import "core:strings"
import "core:testing"
import ss ".."
import build "../build"
import terminal "../../vt"
import grid "../../vt/grid"

@(test)
test_reverse_scroll_then_retire_before_frame :: proc(t: ^testing.T) {
	r := rig_open(t, 5, 12)
	defer rig_close(r)
	rig_feed(r, "A\r\nB\r\nC\r\nD\r\nE")
	first, ok := rig_pump(t, r)
	if !ok do return
	g := &r.term.grid
	_ = grid.grid_scroll_down(g, nil, 0, 4, 1)
	_ = grid.grid_scroll_up(g, nil, 0, 4, 2)
	next, delivered := rig_pump(t, r)
	if !delivered || !mirror_matches_core(t, r) do return
	testing.expect_value(t, next.epoch, first.epoch)
	for want, i in ([]string{"", "A"}) {
		line, held := ss.mirror_line(&r.mirror, 0, ss.Line(i))
		testing.expect(t, held)
		testing.expect_value(t, row_text(line), want)
	}
	idle, sent := rig_pump(t, r)
	if !sent do return
	for view in idle.views do testing.expect_value(t, len(view.changed), 0)
	_ = grid.grid_scroll_up(g, nil, 0, 4, 1)
	up, synced := rig_pump(t, r)
	if !synced || !mirror_matches_core(t, r) do return
	testing.expect_value(t, len(up.views[0].changed), 1)
}

@(test)
test_scroll_replaces_rows_with_colliding_generations :: proc(t: ^testing.T) {
	for mode in 0 ..< 3 {
		r := rig_open(t, 5, 12)
		defer rig_close(r)
		rig_feed(r, "A\r\nB\r\nC\r\nD\r\nE")
		if mode == 1 do rig_feed(r, "\x1b[2;1HX")
		if mode == 2 do rig_feed(r, "\x1b[3;1HY")
		first, ok := rig_pump(t, r)
		if !ok do return
		g := &r.term.grid
		switch mode {
		case 0: _ = grid.grid_scroll_down(g, nil, 0, 4, 1)
		case 1: _ = grid.grid_scroll_up(g, nil, 1, 3, 1)
		case 2: _ = grid.grid_scroll_down(g, nil, 1, 3, 1)
		}
		next, delivered := rig_pump(t, r)
		if !delivered || !mirror_matches_core(t, r) do return
		testing.expect_value(t, next.epoch, first.epoch)
		testing.expect_value(t, len(next.views[0].changed), 5 if mode == 0 else 3)
	}
}

// SS1: frame epoch pertama sama dengan layar core (teks, gaya, kursor) untuk
// layar acak.
@(test)
test_ss1_first_epoch_frame_matches_core :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	feed_random_mix(r)
	rig_feed(r, "\x1b[0m\x1b[10;1H\x1b[1;31mBOLD-RED\x1b[0m\x1b[4;38;5;45mUNDER\x1b[0m\x1b[3;38;2;10;20;30mITALIC\x1b[0m\x1b[11;1H\x1b[38;2;200;100;50mTRUE\x1b[0m")
	if _, ok := rig_pump(t, r); !ok do return
	if !mirror_matches_core(t, r) do return
	testing.expect_value(t, r.mirror.cursor.row, u16(r.term.parser.cursor.row))
	testing.expect_value(t, r.mirror.cursor.col, u16(r.term.parser.cursor.col))
	// CSI rows are 1-based: "\x1b[10;1H" is row index 9.
	cells := [4][2]int{{9, 0}, {9, 8}, {9, 13}, {10, 0}}
	for p in cells {
		if !expect_cell_style(t, r, p[0], p[1]) do return
	}
}

// SS2: output yang hanya mengubah baris k -> frame hanya berisi baris k.
@(test)
test_ss2_only_changed_row_is_sent :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	if _, ok := rig_pump(t, r); !ok do return
	rig_feed(r, "\x1b[8;1Hrow seven")
	f, ok := rig_frame(t, r)
	if !ok do return
	testing.expectf(t, len(f.views) == 1, "want 1 view, got %d", len(f.views))
	if len(f.views) != 1 do return
	v := f.views[0]
	testing.expect_value(t, v.grid, ss.Grid_Id(0))
	testing.expect_value(t, len(v.changed), 1)
	if len(v.changed) != 1 do return
	testing.expect_value(t, v.changed[0].line, v.top_line + 7)
}

// SS3: `seq 1 100` -> baris yang sudah terkirim tidak dikirim lagi; hanya
// top_line dan baris baru.
@(test)
test_ss3_scroll_sends_only_new_rows :: proc(t: ^testing.T) {
	r := rig_open(t, 10, 40)
	defer rig_close(r)
	sent := make(map[ss.Line]bool, context.allocator)
	defer delete(sent)
	prev_top: ss.Line
	for i in 1 ..= 100 {
		rig_feed(r, fmt.tprintf("line %d\r\n", i))
		f, ok := rig_pump(t, r)
		if !ok do return
		testing.expectf(t, len(f.views) == 1, "want 1 view, got %d", len(f.views))
		if len(f.views) != 1 do return
		v := f.views[0]
		if v.top_line < prev_top {
			testing.expectf(t, false, "top_line %d went back from %d", v.top_line, prev_top)
			return
		}
		prev_top = v.top_line
		for row in v.changed {
			if len(row.runs) == 0 do continue
			if sent[row.line] {
				testing.expectf(t, false, "line %d sent twice", row.line)
				return
			}
			sent[row.line] = true
		}
	}
	testing.expect(t, prev_top > 0, "top_line advanced")
}

// SS4: banjir 10 MB tanpa ack -> paling banyak 2 frame in flight; setelah ack,
// mirror == core.
@(test)
test_ss4_flood_respects_inflight :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	chunk := strings.repeat("0123456789abcdef\r\n", 3640, context.allocator)
	defer delete(chunk)
	held := make([dynamic]ss.Frame, 0, 4, context.allocator)
	defer delete(held)
	for _ in 0 ..< 160 {
		rig_feed(r, chunk)
		may, err := ss.sync_may_send(&r.sync)
		testing.expect_value(t, err, ss.Error.None)
		if err != .None do return
		if !may do continue
		f, ok := rig_frame(t, r)
		if !ok do return
		append(&held, f)
	}
	testing.expect(t, len(held) >= 1, "a frame was built")
	testing.expectf(t, len(held) <= ss.MAX_INFLIGHT + 1, "%d frames in flight", len(held))
	if len(held) == 0 || len(held) > ss.MAX_INFLIGHT + 1 do return
	for i in 0 ..< len(held) {
		if !rig_deliver(t, r, &held[i]) do return
	}
	for _ in 0 ..< 3 {
		may, err := ss.sync_may_send(&r.sync)
		testing.expect_value(t, err, ss.Error.None)
		if err != .None do return
		testing.expect(t, may, "sync may send after ack")
		if !may do return
		f, ok := rig_frame(t, r)
		if !ok do return
		empty := true
		for v in f.views do if len(v.changed) > 0 do empty = false
		if !rig_deliver(t, r, &f) do return
		if empty do break
	}
	mirror_matches_core(t, r)
}

// SS5 (acceptance): resize seperti drag (lebar -> sempit -> lebar, baris wrap,
// prompt ala zsh) -> mirror == core, tanpa baris kosong sisa.
@(test)
test_ss5_drag_resize_keeps_mirror_equal :: proc(t: ^testing.T) {
	r := rig_open(t, 20, 40)
	defer rig_close(r)
	rig_feed(r, "~/project/term $ ls -la && printf 'one two three four five six seven eight nine ten'\r\n")
	for _ in 0 ..< 4 do rig_feed(r, "wrapped row content that keeps going well past forty columns\r\n")
	rig_feed(r, "~/project/term $ ")
	f, ok := rig_pump(t, r)
	if !ok do return
	prev := f.epoch
	widths := [8]int{35, 30, 25, 20, 25, 30, 35, 40}
	for cols in widths {
		terminal.terminal_resize(&r.term, 20, cols)
		rf, rok := rig_pump(t, r)
		if !rok do return
		if rf.epoch <= prev {
			testing.expectf(t, false, "cols %d: epoch %d did not grow past %d", cols, rf.epoch, prev)
			return
		}
		prev = rf.epoch
		if !mirror_matches_core(t, r) do return
	}
	if _, ok2 := rig_pump(t, r); !ok2 do return
	mirror_matches_core(t, r)
}

// SS6: resize, masuk/keluar alt screen, dan ED 3 (CSI 3 J) -> epoch +1 dan
// frame penuh (setiap baris terlihat ada di changed).
@(test)
test_ss6_epoch_triggers_send_full_frame :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	for i in 0 ..< 30 do rig_feed(r, fmt.tprintf("history %d\r\n", i))
	f, ok := rig_pump(t, r)
	if !ok do return
	prev := f.epoch
	terminal.terminal_resize(&r.term, 24, 50)
	if !expect_full_frame(t, r, prev + 1) do return
	prev += 1
	rig_feed(r, "\x1b[?1049h")
	if !expect_full_frame(t, r, prev + 1) do return
	prev += 1
	rig_feed(r, "\x1b[?1049l")
	if !expect_full_frame(t, r, prev + 1) do return
	prev += 1
	rig_feed(r, "\x1b[3J")
	expect_full_frame(t, r, prev + 1)
}

// SS7: lebih dari 4096 gaya -> epoch reset, isi tetap benar.
@(test)
test_ss7_style_table_overflow_resets_epoch :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	prev: ss.Epoch
	first, saw_reset := true, false
	for i in 0 ..< 5000 {
		rgb := style_rgb(i)
		rig_feed(r, fmt.tprintf("\x1b[38;2;%d;%d;%dmX", rgb[0], rgb[1], rgb[2]))
		if (i + 1) % 500 != 0 do continue
		f, ok := rig_pump(t, r)
		if !ok do return
		if first {
			prev, first = f.epoch, false
		} else if f.epoch > prev {
			saw_reset, prev = true, f.epoch
		}
	}
	last := style_rgb(4999)
	rig_feed(r, fmt.tprintf("\x1b[12;40H\x1b[38;2;%d;%d;%dmX", last[0], last[1], last[2]))
	f, ok := rig_pump(t, r)
	if !ok do return
	if f.epoch > prev do saw_reset = true
	testing.expect(t, saw_reset, "new epoch after the style table filled")
	if !mirror_matches_core(t, r) do return
	mr, row_ok := ss.mirror_row(&r.mirror, 0, 11)
	testing.expectf(t, row_ok, "mirror row 11 missing")
	if !row_ok do return
	st, style_ok := run_style_at(&r.mirror, mr, 39)
	testing.expectf(t, style_ok, "no style at the last cell")
	if !style_ok do return
	testing.expect_value(t, st.fg.kind, ss.Color_Kind.Rgb)
	testing.expect_value(t, st.fg.rgb, last)
}

// SS8: HISTORY_REQ — rentang valid, di luar rentang, dan baris yang sudah
// hilang dari ring (truncated).
@(test)
test_ss8_history_req_ranges :: proc(t: ^testing.T) {
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	feed_numbered_lines(r, 20)
	rows, _, truncated, err := build.history_rows(&r.term, &r.sync, 0, 0, 10, context.temp_allocator)
	testing.expect_value(t, err, ss.Error.None)
	if err != .None do return
	testing.expect(t, !truncated, "full range is not truncated")
	testing.expectf(t, len(rows) == 10, "want 10 rows, got %d", len(rows))
	if len(rows) != 10 do return
	for row, i in rows {
		testing.expect_value(t, row.line, ss.Line(i))
		testing.expect_value(t, row_text(row), fmt.tprintf("line %d", i))
	}
	_, _, _, bad := build.history_rows(&r.term, &r.sync, 0, 100, 101, context.temp_allocator)
	testing.expect_value(t, bad, ss.Error.Bad_Range)
	if bad != .Bad_Range do return
	r2 := rig_open(t, 4, 20)
	defer rig_close(r2)
	feed_numbered_lines(r2, 2054)
	held, _, cut, err2 := build.history_rows(&r2.term, &r2.sync, 0, 0, 10, context.temp_allocator)
	testing.expect_value(t, err2, ss.Error.None)
	if err2 != .None do return
	testing.expect(t, cut, "range older than the ring is truncated")
	// Only lines oldest ..< 10 of the asked range are still in the ring.
	oldest := r2.term.grid.scrolled - i64(r2.term.grid.history_count)
	want := 10 - int(oldest)
	testing.expectf(t, oldest > 0 && want > 0, "ring must have dropped lines 0..<%d", oldest)
	testing.expectf(t, len(held) == want, "want %d held rows, got %d", want, len(held))
	if len(held) != want do return
	for row, i in held {
		testing.expect_value(t, row.line, oldest + ss.Line(i))
		testing.expect_value(t, row_text(row), fmt.tprintf("line %d", int(oldest) + i))
	}
}
