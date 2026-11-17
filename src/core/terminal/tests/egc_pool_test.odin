package terminal_tests

// The Extended Grapheme Cluster pool: deduplicated clusters by stable index,
// growing past any small fixed size; a full pool sweeps what its owner no
// longer marks live, never an index a cell still shows.

import "core:testing"
import egc "../egc"
import term ".."

@(private = "file")
_Live :: struct { keep: []bool }

@(private = "file")
_mark :: proc(user: rawptr, live: []bool) {
	l := (^_Live)(user)
	for k, i in l.keep do if k && i < len(live) do live[i] = true
}

@test
test_egc_pool_grows_and_deduplicates :: proc(t: ^testing.T) {
	pool: egc.Egc_Pool
	egc.egc_pool_init(&pool)
	defer egc.egc_pool_destroy(&pool)
	first := egc.egc_pool_get(&pool, 0)
	testing.expect(t, first == nil, "nothing in an empty pool")
	idx := make([]int, 5000, context.temp_allocator)
	for i in 0 ..< 5000 {
		ok: bool
		idx[i], ok = egc.egc_pool_alloc(&pool, []rune{0x10EEEE, rune(0x300 + i % 100), rune(0x300 + i / 100)})
		if !testing.expectf(t, ok, "cluster %d refused", i) do return
	}
	runes0 := egc.egc_pool_get(&pool, idx[0]) // pages never move: this stays valid
	again, _ := egc.egc_pool_alloc(&pool, []rune{0x10EEEE, 0x300 + 7, 0x300})
	testing.expect_value(t, again, idx[7])
	testing.expect_value(t, egc.egc_pool_live(&pool), 5000)
	testing.expect(t, len(runes0) == 3 && runes0[1] == 0x300, "earlier runes did not move")
}

@test
test_egc_pool_sweeps_only_what_is_not_live :: proc(t: ^testing.T) {
	pool: egc.Egc_Pool
	egc.egc_pool_init(&pool)
	defer egc.egc_pool_destroy(&pool)
	live := _Live{keep = make([]bool, egc.MAX_EGC_ENTRIES)}
	defer delete(live.keep)
	pool.on_full, pool.user = _mark, &live
	for i in 0 ..< egc.MAX_EGC_ENTRIES {
		k, ok := egc.egc_pool_alloc(&pool, []rune{'a', rune(i)})
		if !ok do return
		live.keep[k] = i % 2 == 0 // cells still show every other one
	}
	kept, _ := egc.egc_pool_alloc(&pool, []rune{'a', 0})
	n, ok := egc.egc_pool_alloc(&pool, []rune{'b', 1}) // full: sweep, then room
	testing.expect(t, ok, "a full pool swept and took a new cluster")
	testing.expect(t, live.keep[kept] && !live.keep[n], "the new cluster took a freed index")
	r := egc.egc_pool_get(&pool, kept)
	testing.expect(t, len(r) == 2 && r[0] == 'a' && r[1] == 0, "a live cluster keeps its index and runes")
	testing.expect_value(t, egc.egc_pool_live(&pool), egc.MAX_EGC_ENTRIES / 2 + 1)
	// everything live: nothing to free, the cluster is refused
	for &k in live.keep do k = true
	for i in 0 ..< egc.MAX_EGC_ENTRIES do _, _ = egc.egc_pool_alloc(&pool, []rune{'c', rune(i)})
	_, full := egc.egc_pool_alloc(&pool, []rune{'d', 1})
	testing.expect(t, !full, "with every cluster live the pool refuses")
}

// Through a Terminal: clusters a cell shows survive a sweep; overwritten ones go.
@test
test_egc_terminal_marks_cells_live :: proc(t: ^testing.T) {
	tm: term.Terminal
	term.terminal_init(&tm, 4, 10)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "é")
	c := term.terminal_get_cell(&tm, 0, 0)
	for i in 0 ..< egc.MAX_EGC_ENTRIES do _, _ = egc.egc_pool_alloc(&tm.egc_pool, []rune{'z', rune(i)})
	r := egc.egc_pool_get(&tm.egc_pool, int(c.char - egc.EGC_INDEX_BASE))
	testing.expect(t, len(r) == 2 && r[1] == 0x301, "the shown cluster survived the sweep")
	testing.expect(t, egc.egc_pool_live(&tm.egc_pool) < 10, "clusters no cell shows were freed")
}
