package gui_tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import gui ".."
import w "../widgets"

@(private = "file")
fixed_measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 10, 10}
}

@(private = "file")
list_ui :: proc(ui: ^gui.Ui) {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 512
	cfg.measure_text = fixed_measure
	_ = gui.init(ui, cfg)
}

// list_frame shows count items of 10 px in a window of width x height and
// returns what the list built.
@(private = "file")
list_frame :: proc(ui: ^gui.Ui, count: int, width: f32 = 200, height: f32 = 100) -> (out: w.List) {
	gui.frame_begin(ui, width, height, 0)
	if w.column(ui) {
		if l, ok := w.list(ui, count, 10); ok {
			out = l
			for i in l.first ..< l.last {
				if w.box(ui, l.item, key = u64(i)) {
					buf: [16]u8
					w.text(ui, fmt.bprintf(buf[:], "item %d", i))
				}
			}
		}
	}
	gui.frame_end(ui)
	return
}

@(private = "file")
item_line :: proc(ui: ^gui.Ui, i: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	gui.dump(ui, &b)
	want := fmt.tprintf("\"item %d\"", i)
	for line in strings.split_lines(strings.to_string(b), context.temp_allocator) {
		if strings.contains(line, want) do return strings.trim_space(line)
	}
	return ""
}

@(test)
list_builds_only_the_items_in_view :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	l := list_frame(&ui, 1_000_000)
	// 100 px of 10 px items, one more for a partly shown item, one overscan.
	testing.expect_value(t, l.first, 0)
	testing.expect_value(t, l.last, 12)
	testing.expect_value(t, l.total, 10_000_000)
	testing.expect_value(t, ui.stats.nodes, 4 + 2 * 12)
	testing.expect_value(t, item_line(&ui, 3), `text "item 3" [0,30 60x10]`)
}

@(test)
list_scrolls_by_the_wheel_under_the_pointer :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	list_frame(&ui, 1000)
	gui.input_mouse_move(&ui, 50, 50)
	gui.input_scroll(&ui, 0, 25)
	l := list_frame(&ui, 1000)
	testing.expect_value(t, l.offset, 25)
	testing.expect_value(t, l.first, 1)
	testing.expect_value(t, l.last, 14)
	// Item 3 starts 30 px down the content, 25 px of which scrolled away.
	testing.expect_value(t, item_line(&ui, 3), `text "item 3" [0,5 60x10]`)
	testing.expect_value(t, item_line(&ui, 0), "")

	// The offset holds on a frame with no wheel input.
	l = list_frame(&ui, 1000)
	testing.expect_value(t, l.offset, 25)

	// The pointer outside the list: the wheel does nothing.
	gui.input_mouse_move(&ui, 50, 150)
	gui.input_scroll(&ui, 0, 40)
	l = list_frame(&ui, 1000, height = 200)
	testing.expect_value(t, l.offset, 25)
}

@(test)
list_offset_stops_at_both_ends :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	list_frame(&ui, 1000)
	gui.input_mouse_move(&ui, 50, 50)
	gui.input_scroll(&ui, 0, 1e9)
	l := list_frame(&ui, 1000)
	testing.expect_value(t, l.offset, 10_000 - 100)
	testing.expect_value(t, l.last, 1000)
	testing.expect_value(t, item_line(&ui, 999), `text "item 999" [0,90 80x10]`)

	gui.input_scroll(&ui, 0, -1e9)
	l = list_frame(&ui, 1000)
	testing.expect_value(t, l.offset, 0)

	// Fewer items than fit: nothing to scroll.
	gui.input_scroll(&ui, 0, 30)
	l = list_frame(&ui, 3)
	testing.expect_value(t, l.offset, 0)
	testing.expect_value(t, l.last, 3)
}

@(test)
list_asks_for_a_frame_after_it_resizes :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	list_frame(&ui, 1000, height = 100)
	list_frame(&ui, 1000, height = 100)
	testing.expect(t, !gui.wants_frame(&ui, 0), "a steady list needs no frame")

	// Built for 100 px, laid out at 300: the rows for 300 px come next frame.
	l := list_frame(&ui, 1000, height = 300)
	testing.expect_value(t, l.last, 12)
	testing.expect(t, gui.wants_frame(&ui, 0), "a resized list asks for one more frame")
	l = list_frame(&ui, 1000, height = 300)
	testing.expect_value(t, l.last, 32)
	testing.expect(t, !gui.wants_frame(&ui, 0), "the second frame settles")
}

@(test)
list_size_comes_from_its_parent_not_its_items :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	// Items need 1000 px; the list still fits the 100 px window.
	for _ in 0 ..< 2 do list_frame(&ui, 100)
	b := strings.builder_make(context.temp_allocator)
	gui.dump(&ui, &b)
	lines := strings.split_lines(strings.to_string(b), context.temp_allocator)
	// 70 wide: the column takes its widest item ("item 11") in the row root.
	testing.expect_value(t, strings.trim_space(lines[2]), "list [0,0 70x100]")
}

@(test)
nested_lists_scroll_the_innermost :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	frame :: proc(ui: ^gui.Ui) -> (outer, inner: w.List) {
		gui.frame_begin(ui, 200, 100, 0)
		if l, ok := w.list(ui, 100, 50); ok {
			outer = l
			for i in l.first ..< l.last {
				if w.box(ui, l.item, key = u64(i)) {
					if il, iok := w.list(ui, 100, 10); iok {
						if i == 0 do inner = il
						for j in il.first ..< il.last {
							if w.box(ui, il.item, key = u64(j)) do w.text(ui, "x")
						}
					}
				}
			}
		}
		gui.frame_end(ui)
		return
	}
	frame(&ui)
	frame(&ui)
	gui.input_mouse_move(&ui, 10, 10)
	gui.input_scroll(&ui, 0, 20)
	outer, inner := frame(&ui)
	testing.expect_value(t, inner.offset, 20)
	testing.expect_value(t, outer.offset, 0)
}

@(test)
scrolling_a_list_allocates_nothing :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	for _ in 0 ..< 3 do list_frame(&ui, 100_000)
	gui.input_mouse_move(&ui, 50, 50)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	for i in 0 ..< 50 {
		gui.input_scroll(&ui, 0, f32(i * 7))
		list_frame(&ui, 100_000)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

// Scrolling through many items creates ids faster than state_ttl frees
// them; a vanished node without widget state must give its slot back.
@(test)
scrolling_far_keeps_the_state_table_small :: proc(t: ^testing.T) {
	ui: gui.Ui
	list_ui(&ui)
	defer gui.destroy(&ui)
	list_frame(&ui, 1_000_000)
	gui.input_mouse_move(&ui, 50, 50)
	l: w.List
	for _ in 0 ..< 600 {
		gui.input_scroll(&ui, 0, 100)
		l = list_frame(&ui, 1_000_000)
	}
	testing.expect_value(t, l.offset, 60_000)
	testing.expectf(t, ui.state_count <= 4 * ui.stats.nodes, "%d states for %d nodes", ui.state_count, ui.stats.nodes)
	testing.expect_value(t, item_line(&ui, 6005), `text "item 6005" [0,50 90x10]`)
}
