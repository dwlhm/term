package gui_bench

// Frame cost on the operations of js-framework-benchmark
// (https://github.com/krausest/js-framework-benchmark, README operation
// names). The browser numbers there are not comparable; these time one
// gui frame (build + layout + commands + damage) on the CPU and count heap
// allocations during it.
//
//	odin run packages/gui/bench -o:speed

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import gui ".."
import w "../widgets"

Row :: struct {
	id:       u64,
	label:    [32]u8,
	len:      int,
	selected: bool,
}

App :: struct {
	rows:    [dynamic]Row,
	next_id: u64,
	memo:    bool,
}

row_label :: proc(r: ^Row) -> string {return string(r.label[:r.len])}

set_label :: proc(r: ^Row, s: string) {
	r.len = copy(r.label[:], s)
}

add_rows :: proc(app: ^App, n: int) {
	for _ in 0 ..< n {
		app.next_id += 1
		r := Row{id = app.next_id}
		buf: [32]u8
		set_label(&r, fmt.bprintf(buf[:], "row %d label", app.next_id))
		append(&app.rows, r)
	}
}

fixed_measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 7, 14}
}

row_deps :: proc(r: ^Row) -> u64 {
	h := r.id * 0x9E3779B97F4A7C15
	for b in r.label[:r.len] do h = (h ~ u64(b)) * 0x100000001B3
	return h ~ u64(r.selected)
}

frame :: proc(ui: ^gui.Ui, app: ^App) {
	gui.frame_begin(ui, 1200, 800, 0)
	if w.column(ui) {
		for &r in app.rows {
			style := gui.Style{column_gap = gui.px(8)}
			if app.memo {
				if gui.memo(ui, row_deps(&r), style, key = r.id) do row_body(ui, &r)
			} else {
				if w.box(ui, style, key = r.id) do row_body(ui, &r)
			}
		}
	}
	gui.frame_end(ui)
}

row_body :: proc(ui: ^gui.Ui, r: ^Row) {
	buf: [24]u8
	w.text(ui, fmt.bprintf(buf[:], "%d", r.id))
	w.text(ui, row_label(r))
}

Op :: struct {
	name:  string,
	setup: proc(app: ^App), // state before the timed frame
	apply: proc(app: ^App), // the change the timed frame renders
}

OPS := [?]Op {
	{"create rows (1k)", proc(a: ^App) {}, proc(a: ^App) {add_rows(a, 1000)}},
	{"replace all rows (1k)", proc(a: ^App) {add_rows(a, 1000)}, proc(a: ^App) {clear(&a.rows); add_rows(a, 1000)}},
	{"partial update (10k, every 10th)", proc(a: ^App) {add_rows(a, 10_000)}, proc(a: ^App) {
			for i := 0; i < len(a.rows); i += 10 {
				r := &a.rows[i]
				buf: [32]u8
				set_label(r, fmt.bprintf(buf[:], "%s !!!", row_label(r)))
			}
		}},
	{"select row (1k)", proc(a: ^App) {add_rows(a, 1000)}, proc(a: ^App) {a.rows[500].selected = true}},
	{"swap rows (1k)", proc(a: ^App) {add_rows(a, 1000)}, proc(a: ^App) {a.rows[1], a.rows[998] = a.rows[998], a.rows[1]}},
	{"remove row (1k)", proc(a: ^App) {add_rows(a, 1000)}, proc(a: ^App) {ordered_remove(&a.rows, 500)}},
	{"create many rows (10k)", proc(a: ^App) {}, proc(a: ^App) {add_rows(a, 10_000)}},
	{"append rows to large table (10k+1k)", proc(a: ^App) {add_rows(a, 10_000)}, proc(a: ^App) {add_rows(a, 1000)}},
	{"clear rows (1k)", proc(a: ^App) {add_rows(a, 1000)}, proc(a: ^App) {clear(&a.rows)}},
	{"update one row (10k)", proc(a: ^App) {add_rows(a, 10_000)}, proc(a: ^App) {set_label(&a.rows[5000], "changed")}},
	{"idle frame (10k)", proc(a: ^App) {add_rows(a, 10_000)}, proc(a: ^App) {}},
}

// Virtual table: 100k data rows in a list, of which only the rows in view
// become nodes. Each row is a memo box holding a row box (its background
// shows selection) with `cols` cells, so a frame shows about
// 52 * (cols + 2) nodes.
Table :: struct {
	rows:    [dynamic]Row,
	next_id: u64,
	cols:    int,
	ui:      ^gui.Ui,
}

TABLE_W :: 1200
TABLE_H :: 1000
ROW_H :: 20

table_frame :: proc(ui: ^gui.Ui, tb: ^Table) {
	gui.frame_begin(ui, TABLE_W, TABLE_H, 0)
	if w.column(ui) {
		if l, ok := w.list(ui, len(tb.rows), ROW_H); ok {
			for i in l.first ..< l.last {
				r := &tb.rows[i]
				if gui.memo(ui, row_deps(r), l.item, key = r.id) do table_row(ui, r, tb.cols)
			}
		}
	}
	gui.frame_end(ui)
}

table_row :: proc(ui: ^gui.Ui, r: ^Row, cols: int) {
	bg := gui.rgba(0x45, 0x47, 0x5A) if r.selected else 0
	if w.box(ui, {grow = 1, column_gap = gui.px(4)}, {bg = bg}) {
		buf: [24]u8
		w.text(ui, fmt.bprintf(buf[:], "%d", r.id))
		w.text(ui, row_label(r))
		for c in 2 ..< cols do w.text(ui, fmt.bprintf(buf[:], "%d", (r.id * 31 + u64(c)) % 1000), key = u64(c))
	}
}

table_add :: proc(tb: ^Table, n: int) {
	app := App{rows = tb.rows, next_id = tb.next_id}
	add_rows(&app, n)
	tb.rows, tb.next_id = app.rows, app.next_id
}

// Targets (gui Spec v0, "Sasaran terukur"), locked on what a screen shows:
// up to about 3k nodes in view, median frame time on the CPU.
ONE_CHANGE_MS :: 0.2
ALL_CHANGE_MS :: 2.0

Table_Op :: struct {
	name:  string,
	setup: proc(tb: ^Table),
	apply: proc(tb: ^Table),
	limit: f64, // ms: ONE_CHANGE_MS or ALL_CHANGE_MS
}

TABLE_OPS := [?]Table_Op {
	{"create rows (100k)", proc(tb: ^Table) {}, proc(tb: ^Table) {table_add(tb, 100_000)}, ALL_CHANGE_MS},
	{"replace all rows (100k)", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {clear(&tb.rows); table_add(tb, 100_000)}, ALL_CHANGE_MS},
	{"partial update (every 10th)", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {
			for i := 0; i < len(tb.rows); i += 10 {
				r := &tb.rows[i]
				buf: [32]u8
				set_label(r, fmt.bprintf(buf[:], "%s !!!", row_label(r)))
			}
		}, ALL_CHANGE_MS},
	{"select row", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {tb.rows[20].selected = true}, ONE_CHANGE_MS},
	{"swap rows", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {tb.rows[1], tb.rows[40] = tb.rows[40], tb.rows[1]}, ONE_CHANGE_MS},
	{"remove row", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {ordered_remove(&tb.rows, 5)}, ONE_CHANGE_MS},
	{"update one row", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {set_label(&tb.rows[25], "changed")}, ONE_CHANGE_MS},
	{"scroll 1 px", proc(tb: ^Table) {table_add(tb, 100_000); gui.input_mouse_move(tb.ui, 10, 10)}, proc(tb: ^Table) {gui.input_scroll(tb.ui, 0, 1)}, ONE_CHANGE_MS},
	{"scroll one row", proc(tb: ^Table) {table_add(tb, 100_000); gui.input_mouse_move(tb.ui, 10, 10)}, proc(tb: ^Table) {gui.input_scroll(tb.ui, 0, ROW_H)}, ONE_CHANGE_MS},
	{"scroll one page", proc(tb: ^Table) {table_add(tb, 100_000); gui.input_mouse_move(tb.ui, 10, 10)}, proc(tb: ^Table) {gui.input_scroll(tb.ui, 0, TABLE_H)}, ALL_CHANGE_MS},
	{"append rows (100k+1k)", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {table_add(tb, 1000)}, ONE_CHANGE_MS},
	{"clear rows (100k)", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {clear(&tb.rows)}, ONE_CHANGE_MS},
	{"idle frame", proc(tb: ^Table) {table_add(tb, 100_000)}, proc(tb: ^Table) {}, ONE_CHANGE_MS},
}

RUNS :: 15

Sample :: struct {
	total, build, layout: [RUNS]f64,
	allocs:               i64,
	nodes:                int,
}

// timed runs frame once under a tracking allocator and records its cost.
timed :: proc(ui: ^gui.Ui, s: ^Sample, run: int, frame: proc(ui: ^gui.Ui, data: rawptr), data: rawptr) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		start := time.tick_now()
		frame(ui, data)
		s.total[run] = time.duration_milliseconds(time.tick_since(start))
	}
	s.build[run] = time.duration_milliseconds(ui.stats.build)
	s.layout[run] = time.duration_milliseconds(ui.stats.layout)
	s.nodes = ui.stats.nodes
	s.allocs += track.total_allocation_count
	mem.tracking_allocator_destroy(&track)
	if errs := gui.errors_take(ui); len(errs) > 0 do fmt.println("  error:", errs[0])
}

report :: proc(name: string, variant: string, s: ^Sample, limit: f64 = 0) -> (ok: bool) {
	slice.sort(s.total[:])
	slice.sort(s.build[:])
	slice.sort(s.layout[:])
	fmt.printfln(
		"%-37s %-6s %6d %9.3f %8.3f %9.3f %10.3f %7d",
		name,
		variant,
		s.nodes,
		s.total[RUNS / 2],
		s.total[RUNS - 1],
		s.build[RUNS / 2],
		s.layout[RUNS / 2],
		s.allocs,
	)
	if limit > 0 && (s.total[RUNS / 2] >= limit || s.allocs != 0) {
		fmt.printfln("  FAIL %s: median %.3f ms, target < %.2f ms and 0 allocations", name, s.total[RUNS / 2], limit)
		return false
	}
	return true
}

main :: proc() {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 40_000
	cfg.max_states = 65_536
	cfg.text_bytes = 1 << 20
	cfg.measure_text = fixed_measure

	fmt.println("js-framework-benchmark: every row is a node")
	fmt.println("op                                    memo    nodes median ms   max ms   build ms  layout ms  allocs")
	for memo in ([?]bool{true, false}) {
		for op in OPS {
			s: Sample
			for run in 0 ..< RUNS {
				ui: gui.Ui
				if gui.init(&ui, cfg) != nil do panic("init")
				app := App{memo = memo}
				op.setup(&app)
				frame(&ui, &app)
				frame(&ui, &app)
				reserve(&app.rows, len(app.rows) + 2000)
				op.apply(&app)
				timed(&ui, &s, run, proc(ui: ^gui.Ui, data: rawptr) {frame(ui, (^App)(data))}, &app)
				delete(app.rows)
				gui.destroy(&ui)
			}
			report(op.name, "true" if memo else "false", &s)
		}
	}

	failed := 0
	fmt.println()
	fmt.printfln("virtual table: 100k rows in a list, %dx%d window, rows %d px", TABLE_W, TABLE_H, ROW_H)
	fmt.println("op                                    cols    nodes median ms   max ms   build ms  layout ms  allocs")
	for cols in ([?]int{18, 56}) {
		for op in TABLE_OPS {
			s: Sample
			for run in 0 ..< RUNS {
				ui: gui.Ui
				if gui.init(&ui, cfg) != nil do panic("init")
				tb := Table{cols = cols, ui = &ui}
				op.setup(&tb)
				table_frame(&ui, &tb)
				table_frame(&ui, &tb)
				reserve(&tb.rows, len(tb.rows) + 2000)
				op.apply(&tb)
				timed(&ui, &s, run, proc(ui: ^gui.Ui, data: rawptr) {table_frame(ui, (^Table)(data))}, &tb)
				delete(tb.rows)
				gui.destroy(&ui)
			}
			buf: [8]u8
			if !report(op.name, fmt.bprintf(buf[:], "%d", cols), &s, op.limit) do failed += 1
		}
	}
	fmt.printfln("targets (<= 3k nodes in view): one change < %.2f ms, all change < %.2f ms, 0 allocations: %s", ONE_CHANGE_MS, ALL_CHANGE_MS, "met" if failed == 0 else "MISSED")
	if failed > 0 do os.exit(1)
}
