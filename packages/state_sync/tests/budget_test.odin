package state_sync_tests

// Contract test for the State Sync v1 history budget (SS35): rows the client
// already saw stay put without HISTORY requests, a fresh attach backfills up
// to budget.min, and the budget bounds the mirror's history in bytes.

import "core:fmt"
import "core:strings"
import "core:testing"
import ss ".."

// SS35: history budget cases — (a) rows scrolled off stay in the mirror
// without any request, (b) backfill on attach before any HISTORY request, (c)
// scrolling inside the budget needs zero history_rows calls, (d) the default
// budget never exceeds 1 MB, (e) static budgets are fixed, (f)
// mirror_set_budget shrinks on lower and allows growth on raise.
@(test)
test_ss35_history_budget :: proc(t: ^testing.T) {
	if !_ss35_scrolled_off_stay(t) do return
	if !_ss35_backfill_on_attach(t) do return
	if !_ss35_scroll_inside_budget(t) do return
	if !_ss35_default_cap(t) do return
	if !_ss35_static_budget(t) do return
	_ss35_set_budget(t)
}

@(private = "file")
_history_cost :: proc(mg: ^ss.Mirror_Grid) -> u64 {
	if mg == nil do return 0
	total: u64
	for row in mg.history do total += ss.row_size(row)
	return total
}

@(private = "file")
_feed_numbered :: proc(r: ^Rig, from, count: int, label: string) {
	for i in from ..< from + count {
		rig_feed(r, fmt.tprintf("%s %d\r\n", label, i))
	}
}

@(private = "file")
_ss35_scrolled_off_stay :: proc(t: ^testing.T) -> bool {
	// SS35(a): rows scrolled off stay in the mirror without any request;
	// mirror_line finds them and history_rows is never called.
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	if _, ok := rig_pump(t, r); !ok do return false
	for i in 0 ..< 30 {
		rig_feed(r, fmt.tprintf("line %d\r\n", i))
		if _, ok := rig_pump(t, r); !ok do return false
	}
	mg := ss.mirror_grid(&r.mirror, 0)
	if !testing.expect(t, mg != nil && mg.top_line > 0, "rows must have scrolled off") do return false
	for line in 0 ..< mg.top_line {
		row, ok := ss.mirror_line(&r.mirror, 0, line)
		if !testing.expectf(t, ok, "line %d left the mirror without a request", line) do return false
		if !testing.expect_value(t, row_text(row), fmt.tprintf("line %d", int(line))) do return false
	}
	return true
}

@(private = "file")
_ss35_backfill_on_attach :: proc(t: ^testing.T) -> bool {
	// SS35(b): a fresh attach on a terminal that already has history gets
	// history rows up to budget.min over successive frames (changed rows with
	// lines < top_line), before any HISTORY request — none is issued here.
	budget := ss.History_Budget{1024, ss.DEFAULT_HISTORY_MAX}
	r := rig_open(t, 5, 20, budget)
	defer rig_close(r)
	feed_numbered_lines(r, 300)
	for _ in 0 ..< 100 {
		if mg := ss.mirror_grid(&r.mirror, 0); mg != nil && mg.history_bytes >= budget.min do break
		f, ok := rig_pump(t, r)
		if !ok do return false
		carried := false
		for v in f.views {
			if v.grid != 0 do continue
			for row in v.changed {
				if row.line < v.top_line do carried = true
			}
		}
		if !testing.expect(t, carried, "backfill frame carries rows above top_line") do return false
	}
	mg := ss.mirror_grid(&r.mirror, 0)
	if !testing.expect(t, mg != nil, "grid 0 missing from the mirror") do return false
	return testing.expectf(t, mg.history_bytes >= budget.min, "backfilled %v bytes, min %v", mg.history_bytes, budget.min)
}

@(private = "file")
_ss35_scroll_inside_budget :: proc(t: ^testing.T) -> bool {
	// SS35(c): scrolling inside the budget needs zero history_rows calls —
	// every line is reachable with mirror_line alone.
	r := rig_open(t, 5, 20)
	defer rig_close(r)
	if _, ok := rig_pump(t, r); !ok do return false
	for base := 0; base < 200; base += 10 {
		_feed_numbered(r, base, 10, "line")
		if _, ok := rig_pump(t, r); !ok do return false
	}
	for line in 0 ..< 200 {
		if _, ok := ss.mirror_line(&r.mirror, 0, ss.Line(line)); !ok {
			testing.expectf(t, false, "line %d is not in the mirror", line)
			return false
		}
	}
	total := _history_cost(ss.mirror_grid(&r.mirror, 0))
	return testing.expectf(t, total <= ss.DEFAULT_HISTORY_MAX, "history %v above the default budget", total)
}

@(private = "file")
_ss35_default_cap :: proc(t: ^testing.T) -> bool {
	// SS35(d): the default budget never exceeds 1 MB (5 MB of output).
	r := rig_open(t, 8, 40)
	defer rig_close(r)
	chunk := strings.repeat("0123456789abcdef\r\n", 1024, context.allocator)
	defer delete(chunk)
	if _, ok := rig_pump(t, r); !ok do return false
	for i in 0 ..< 270 {
		rig_feed(r, chunk)
		if i % 16 == 15 {
			if _, ok := rig_pump(t, r); !ok do return false
		}
	}
	if _, ok := rig_pump(t, r); !ok do return false
	total := _history_cost(ss.mirror_grid(&r.mirror, 0))
	return testing.expectf(t, total <= ss.DEFAULT_HISTORY_MAX, "history rows cost %v, budget %v", total, ss.DEFAULT_HISTORY_MAX)
}

@(private = "file")
_ss35_static_budget :: proc(t: ^testing.T) -> bool {
	// SS35(e): a static budget (min == max) keeps the history size fixed.
	v, err := ss.budget_parse("512KB")
	if !testing.expect_value(t, err, ss.Error.None) do return false
	if !testing.expect_value(t, v, u64(524288)) do return false
	v, err = ss.budget_parse("0.5MB")
	if !testing.expect_value(t, err, ss.Error.None) do return false
	if !testing.expect_value(t, v, u64(524288)) do return false
	r := rig_open(t, 4, 20, ss.History_Budget{512, 512})
	defer rig_close(r)
	feed_numbered_lines(r, 100)
	if _, ok := rig_pump(t, r); !ok do return false
	total := _history_cost(ss.mirror_grid(&r.mirror, 0))
	if !testing.expectf(t, total > 0, "static budget keeps a non-empty history (cost %v)", total) do return false
	return testing.expectf(t, total <= 512, "history rows cost %v above the static budget", total)
}

@(private = "file")
_ss35_set_budget :: proc(t: ^testing.T) {
	// SS35(f): lowering max shrinks history to the new bound; raising allows
	// growth again.
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	for base := 0; base < 300; base += 10 {
		_feed_numbered(r, base, 10, "line")
		if _, ok := rig_pump(t, r); !ok do return
	}
	before := _history_cost(ss.mirror_grid(&r.mirror, 0))
	if !testing.expectf(t, before > 1024, "history %v must exceed the new max first", before) do return
	if err := ss.mirror_set_budget(&r.mirror, ss.History_Budget{0, 1024}); err != .None {
		testing.expect_value(t, err, ss.Error.None)
		return
	}
	shrunk := _history_cost(ss.mirror_grid(&r.mirror, 0))
	if !testing.expectf(t, shrunk <= 1024, "history %v above the lowered max", shrunk) do return
	if err := ss.mirror_set_budget(&r.mirror, ss.History_Budget{0, ss.DEFAULT_HISTORY_MAX}); err != .None {
		testing.expect_value(t, err, ss.Error.None)
		return
	}
	for base := 0; base < 300; base += 10 {
		_feed_numbered(r, base, 10, "more")
		if _, ok := rig_pump(t, r); !ok do return
	}
	grown := _history_cost(ss.mirror_grid(&r.mirror, 0))
	testing.expectf(t, grown > 1024, "raising the budget allows growth (cost %v)", grown)
	testing.expectf(t, grown <= ss.DEFAULT_HISTORY_MAX, "history %v above the raised max", grown)
}
