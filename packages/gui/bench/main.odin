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
	gui.frame_begin(ui, 1200, 800)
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

RUNS :: 15

main :: proc() {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 40_000
	cfg.max_states = 65_536
	cfg.text_bytes = 1 << 20
	cfg.measure_text = fixed_measure

	fmt.println("op                                    memo   median ms   max ms   build ms  layout ms  allocs")
	for memo in ([?]bool{true, false}) {
		for op in OPS {
			times, builds, layouts: [RUNS]f64
			allocs: i64
			for run in 0 ..< RUNS {
				ui: gui.Ui
				if gui.init(&ui, cfg) != nil do panic("init")
				app := App{memo = memo}
				op.setup(&app)
				frame(&ui, &app)
				frame(&ui, &app)
				reserve(&app.rows, len(app.rows) + 2000)
				op.apply(&app)

				track: mem.Tracking_Allocator
				mem.tracking_allocator_init(&track, context.allocator)
				{
					context.allocator = mem.tracking_allocator(&track)
					context.temp_allocator = mem.tracking_allocator(&track)
					start := time.tick_now()
					frame(&ui, &app)
					times[run] = time.duration_milliseconds(time.tick_since(start))
				}
				builds[run] = time.duration_milliseconds(ui.stats.build)
				layouts[run] = time.duration_milliseconds(ui.stats.layout)
				allocs += track.total_allocation_count
				mem.tracking_allocator_destroy(&track)
				if errs := gui.errors(&ui); len(errs) > 0 do fmt.println("  error:", errs[0])
				delete(app.rows)
				gui.destroy(&ui)
			}
			slice.sort(times[:])
			slice.sort(builds[:])
			slice.sort(layouts[:])
			fmt.printfln(
				"%-37s %-6v %9.3f %8.3f %9.3f %10.3f %7d",
				op.name,
				memo,
				times[RUNS / 2],
				times[RUNS - 1],
				builds[RUNS / 2],
				layouts[RUNS / 2],
				allocs,
			)
		}
	}
}
