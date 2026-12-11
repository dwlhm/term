package history_tests

// The laws of packages/history (Term core Spec v0, tab history): B1 the
// budget holds after every ingest, B4 any order of events keeps it and never
// panics, B5 the package is pure (base: and core:, no os, sys or time).

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import hist ".."

@(private = "file")
LAW_SEED :: 0x5eed_b10c

@(private = "file")
LAW_STEPS :: 4000

@(private = "file")
LAW_SESSIONS :: 4

// LAW_OPTS: a budget small enough that random events hit every limit.
@(private = "file")
LAW_OPTS :: hist.History_Opts{max_total_bytes = 16 * 1024, max_block_bytes = 2 * 1024, max_blocks_per_session = 8}

@(private = "file")
_random_lines :: proc(r: ^rand.Generator) -> []string {
	n := rand.int_max(6, r^)
	out := make([]string, n, context.temp_allocator)
	for &l in out do l = strings.repeat("x", rand.int_max(400, r^), context.temp_allocator)
	return out
}

// _random_event: any kind, any id (0, a repeat, an older one), any flags.
@(private = "file")
_random_event :: proc(r: ^rand.Generator) -> hist.Event {
	u := hist.Block_Update{
		block_id  = u32(rand.int_max(12, r^)),
		command   = strings.repeat("c", rand.int_max(64, r^), context.temp_allocator),
		cwd       = "/tmp",
		alt       = rand.int_max(8, r^) == 0,
		cont_head = rand.int_max(2, r^) == 0,
		cont_tail = rand.int_max(2, r^) == 0,
		lines     = _random_lines(r),
	}
	if rand.int_max(2, r^) == 0 do u.exit_code = i32(rand.int_max(3, r^))
	switch rand.int_max(10, r^) {
	case 0:    return hist.Gap{}
	case 1:    return hist.Clear{}
	case 2..=5: return hist.Partial(u)
	}
	return hist.Complete(u)
}

// _check_budget: B1 over the whole store.
@(private = "file")
_check_budget :: proc(t: ^testing.T, store: ^hist.History_Store, step: int) -> bool {
	ok := testing.expectf(t, store.total_bytes <= store.opts.max_total_bytes, "step %d: total %d > %d", step, store.total_bytes, store.opts.max_total_bytes)
	for _, sh in store.sessions {
		ok &= testing.expectf(t, sh.block_count <= store.opts.max_blocks_per_session, "step %d: session %d holds %d blocks", step, sh.id, sh.block_count)
		if sh.has_open_block {
			ok &= testing.expectf(t, sh.open.open_bytes <= store.opts.max_block_bytes, "step %d: open block %d is %d bytes", step, sh.open.id, sh.open.open_bytes)
		}
		for n := sh.blocks_head; n != nil; n = n.next_sess {
			ok &= testing.expectf(t, n.block.byte_size <= store.opts.max_block_bytes, "step %d: block %d is %d bytes", step, n.block.id, n.block.byte_size)
		}
	}
	return ok
}

@(test)
test_b1_b4_random_events_keep_the_budget :: proc(t: ^testing.T) {
	gen := rand.create(LAW_SEED)
	r := rand.default_random_generator(&gen)
	store: hist.History_Store
	hist.history_init(&store, LAW_OPTS)
	defer hist.history_destroy(&store)
	for step in 0 ..< LAW_STEPS {
		session := u32(1 + rand.int_max(LAW_SESSIONS, r))
		if rand.int_max(200, r) == 0 {
			hist.history_forget(&store, session)
		} else {
			hist.history_ingest(&store, session, _random_event(&r))
		}
		if !_check_budget(t, &store, step) {
			fmt.eprintfln("seed %x", LAW_SEED)
			return
		}
		free_all(context.temp_allocator)
	}
}

@(private = "file")
FORBIDDEN_IMPORTS :: [?]string{`"core:os`, `"core:sys/`, `"core:time`}

@(test)
test_b5_package_is_pure :: proc(t: ^testing.T) {
	entries, err := os.read_all_directory_by_path(#directory + "/..", context.temp_allocator)
	if !testing.expectf(t, err == nil, "cannot read the package (%v)", err) do return
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if !testing.expectf(t, read_err == nil, "%s: cannot read (%v)", e.name, read_err) do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			open := strings.index_byte(l, '"')
			if !strings.has_prefix(l, "import ") || open < 0 do continue
			path := l[open:]
			pure := strings.has_prefix(path, `"base:`) || strings.has_prefix(path, `"core:`)
			for f in FORBIDDEN_IMPORTS do if strings.has_prefix(path, f) do pure = false
			testing.expectf(t, pure, "packages/history imports %s: %s", e.name, l)
		}
	}
}

// B1 for one line that never ends: each event continues the open line
// (cont_head) and leaves it open (cont_tail), so no line is ever committed.
@(test)
test_b1_an_endless_line_keeps_the_block_bound :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store, LAW_OPTS)
	defer hist.history_destroy(&store)
	piece := strings.repeat("y", LAW_OPTS.max_block_bytes / 4, context.temp_allocator)
	for step in 0 ..< 16 {
		hist.history_ingest(&store, 1, hist.Partial{block_id = 1, lines = {piece}, cont_head = step > 0, cont_tail = true})
		if !_check_budget(t, &store, step) do return
	}
}

// A cut line keeps whole runes: "é" is two bytes, and no budget lands the cut
// between them.
@(test)
test_b1_a_cut_line_keeps_whole_runes :: proc(t: ^testing.T) {
	for budget in LAW_OPTS.max_block_bytes - 3 ..= LAW_OPTS.max_block_bytes {
		store: hist.History_Store
		hist.history_init(&store, {max_total_bytes = LAW_OPTS.max_total_bytes, max_block_bytes = budget})
		hist.history_ingest(&store, 1, hist.Complete{block_id = 1, lines = {strings.repeat("é", budget, context.temp_allocator)}})
		b, ok := hist.history_last(&store, 1)
		if testing.expectf(t, ok && len(b.lines) == 1, "budget %d: one block, one line", budget) {
			testing.expectf(t, utf8.valid_string(b.lines[0]), "budget %d: the cut line is valid UTF-8", budget)
			testing.expectf(t, b.truncated, "budget %d: the block says it was cut", budget)
		}
		hist.history_destroy(&store)
	}
}
