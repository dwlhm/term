package keymap_bench

// Micro-benchmarks for packages/keymap (1,000 bindings):
//   - resolve: hit, miss, two-chord (pending + command), deep scope path (8)
//   - keymap_build: 1,000 bindings
//   - bindings_of: command with 3 live chords
//
// Prints median/max nanoseconds per operation and heap allocation counts.
// Zero heap allocations after keymap_init is a hard check; latency targets are
// intentionally not enforced here.
//
//	odin run packages/keymap/bench -o:speed

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import km ".."

RUNS :: 25
RESOLVE_BATCH :: 10_000
BINDINGS_OF_BATCH :: 1_000
BUILD_BATCH :: 1

RESOLVE_TARGET_NS :: 200.0
BINDINGS_OF_TARGET_NS :: 50_000.0
BUILD_TARGET_NS :: 1_000_000.0

TARGET_BINDINGS :: 1000

Bench_Result :: struct {
	median_ns: f64,
	max_ns:    f64,
	allocs:    i64,
}

measure :: proc(batch: int, fn: proc(user: rawptr) -> u64, user: rawptr) -> (res: Bench_Result, sink: u64) {
	// Warmup.
	for _ in 0 ..< max(batch / 10, 1) {
		sink ~= fn(user)
	}

	samples: [RUNS]f64
	for run in 0 ..< RUNS {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		{
			context.allocator = mem.tracking_allocator(&track)
			context.temp_allocator = mem.tracking_allocator(&track)
			start := time.tick_now()
			for _ in 0 ..< batch {
				sink ~= fn(user)
			}
			elapsed := time.duration_nanoseconds(time.tick_since(start))
			samples[run] = f64(elapsed) / f64(batch)
		}
		res.allocs += track.total_allocation_count
		mem.tracking_allocator_destroy(&track)
	}

	slice.sort(samples[:])
	res.median_ns = samples[RUNS / 2]
	res.max_ns = samples[RUNS - 1]
	return
}

Bench_Ctx :: struct {
	k:         km.Keymap,
	layers:    [3]km.Layer,
	path_root: [1]km.Scope,
	path_deep: [8]km.Scope,
	cmd_three: km.Command,
}

main :: proc() {
	CMD_HIT       :: km.Command(1)
	CMD_TWO_CHORD :: km.Command(2)
	CMD_DEEP      :: km.Command(3)
	CMD_THREE     :: km.Command(4)

	ctx: Bench_Ctx
	ctx.cmd_three = CMD_THREE

	cfg := km.Config {
		max_commands      = 256,
		max_scopes        = 32,
		max_bindings      = 1024,
		max_problems      = 256,
		message_buf_bytes = 32 * 1024,
	}
	if err := km.keymap_init(&ctx.k, cfg); err != nil {
		fmt.eprintfln("keymap_init failed: %v", err)
		os.exit(1)
	}
	defer km.keymap_destroy(&ctx.k)

	// Register commands with stable unique names.
	cmd_name_bufs: [200][16]u8
	for i in 1 ..= 200 {
		name := fmt.bprintf(cmd_name_bufs[i - 1][:], "cmd.op_%d", i)
		km.command_register(&ctx.k, km.Command(i), {name = name, repeat = (i % 2 == 0)})
	}

	// Register 7 nested scopes (ROOT + 7 = path depth 8).
	scope_name_bufs: [7][16]u8
	ctx.path_root = {km.ROOT}
	ctx.path_deep[0] = km.ROOT
	for i in 1 ..= 7 {
		sc := km.Scope(i)
		name := fmt.bprintf(scope_name_bufs[i - 1][:], "scope.lvl_%d", i)
		km.scope_register(&ctx.k, sc, name)
		ctx.path_deep[i] = sc
	}

	// Build 1,000 valid, non-conflicting bindings across Default, App, and User layers.
	// Using Linux platform with ctrl/shift/alt combinations (no printable chords, no Super).
	specs: [TARGET_BINDINGS]km.Binding_Spec
	seq_storage: [TARGET_BINDINGS][32]u8
	n := 0

	add_spec :: proc(
		specs: ^[TARGET_BINDINGS]km.Binding_Spec,
		storage: ^[TARGET_BINDINGS][32]u8,
		n: ^int,
		seq: string,
		cmd: km.Command,
		scope: km.Scope,
	) {
		if n^ >= TARGET_BINDINGS do return
		idx := n^
		copied := copy(storage[idx][:], seq)
		specs[idx] = {
			seq     = string(storage[idx][:copied]),
			command = cmd,
			scope   = scope,
		}
		n^ += 1
	}

	// Dedicated benchmark bindings at known chords:
	// - hit (root):          ctrl+f1 -> CMD_HIT
	// - deep (path of 8):    ctrl+f2 -> CMD_DEEP at scope 7
	// - two-chord (path 8):  ctrl+f11 ctrl+f12 -> CMD_TWO_CHORD at scope 7
	// - bindings_of (3):     ctrl+shift+f1, ctrl+shift+f2, ctrl+shift+f3 -> CMD_THREE at scope 7
	// - miss:                ctrl+shift+f12 (intentionally unbound)
	add_spec(&specs, &seq_storage, &n, "ctrl+f1", CMD_HIT, km.ROOT)
	add_spec(&specs, &seq_storage, &n, "ctrl+f2", CMD_DEEP, ctx.path_deep[7])
	add_spec(&specs, &seq_storage, &n, "ctrl+f11 ctrl+f12", CMD_TWO_CHORD, ctx.path_deep[7])
	add_spec(&specs, &seq_storage, &n, "ctrl+shift+f1", CMD_THREE, ctx.path_deep[7])
	add_spec(&specs, &seq_storage, &n, "ctrl+shift+f2", CMD_THREE, ctx.path_deep[7])
	add_spec(&specs, &seq_storage, &n, "ctrl+shift+f3", CMD_THREE, ctx.path_deep[7])

	// Fill remaining bindings to reach exactly 1,000 across all 8 scopes.
	// Modifiers: 4 distinct non-printable Linux modifier combos (none is Alt-only).
	mod_prefixes := [?]string{"ctrl+", "ctrl+shift+", "ctrl+alt+", "ctrl+shift+alt+"}
	keys := [?]string{
		"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
		"n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
		"0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
	}

	// Default layer: 8 scopes * 124 bindings = 992 -> stops at n == 1000 (994 added).
	// Partition into Default (first 800), App (next 150), User (last 50).
	tmp: [32]u8
	cmd_cursor := 10
	for sc_idx in 0 ..< len(ctx.path_deep) {
		if n >= TARGET_BINDINGS do break
		sc := ctx.path_deep[sc_idx]
		for mp in mod_prefixes {
			if n >= TARGET_BINDINGS do break
			for key in keys {
				if n >= TARGET_BINDINGS do break
				seq := fmt.bprintf(tmp[:], "%s%s", mp, key)
				add_spec(&specs, &seq_storage, &n, seq, km.Command(cmd_cursor), sc)
				cmd_cursor = 10 + ((cmd_cursor - 10 + 1) % 190)
			}
		}
	}

	if n != TARGET_BINDINGS {
		fmt.eprintfln("expected %d bindings, built %d", TARGET_BINDINGS, n)
		os.exit(1)
	}

	ctx.layers = {
		{source = .Default, name = "default", bindings = specs[:800]},
		{source = .App, name = "app", bindings = specs[800:950]},
		{source = .User, name = "user", bindings = specs[950:1000]},
	}

	probs := km.keymap_build(&ctx.k, .Linux, ctx.layers[:])
	if !km.keymap_ready(&ctx.k) {
		fmt.eprintfln("keymap_build failed with %d problems:", len(probs))
		for p in probs {
			fmt.eprintfln("  %s", p.message)
		}
		os.exit(1)
	}

	// Sanity check every benchmark operation before timing.
	{
		r: km.Resolver
		hit := km.resolve(&ctx.k, &r, ctx.path_root[:], {key = km.K_F1, mods = {.Ctrl}, down = true})
		assert(hit.kind == .Command && hit.command == CMD_HIT, "hit sanity failed")

		miss := km.resolve(&ctx.k, &r, ctx.path_root[:], {key = km.K_F12, mods = {.Ctrl, .Shift}, down = true})
		assert(miss.kind == .Unhandled, "miss sanity failed")

		p1 := km.resolve(&ctx.k, &r, ctx.path_deep[:], {key = km.K_F11, mods = {.Ctrl}, down = true})
		p2 := km.resolve(&ctx.k, &r, ctx.path_deep[:], {key = km.K_F12, mods = {.Ctrl}, down = true})
		assert(p1.kind == .Pending && p2.kind == .Command && p2.command == CMD_TWO_CHORD, "two-chord sanity failed")

		deep := km.resolve(&ctx.k, &r, ctx.path_deep[:], {key = km.K_F2, mods = {.Ctrl}, down = true})
		assert(deep.kind == .Command && deep.command == CMD_DEEP && deep.scope == ctx.path_deep[7], "deep sanity failed")

		out: [4]km.Sequence
		found := km.bindings_of(&ctx.k, CMD_THREE, ctx.path_deep[:], out[:])
		assert(found == 3, "bindings_of sanity failed")
	}

	// Regression bounds on the median, set by the owner on 2026-12-21 from
	// interleaved runs on Apple M2 (min of medians: resolve 6-34 ns,
	// keymap_build 100 µs, bindings_of 8.5 µs). keymap_build at 1 ms still
	// fails the old O(n²) check (1.2 ms).
	Op :: struct {
		name:      string,
		batch:     int,
		target_ns: f64,
		fn:        proc(user: rawptr) -> u64,
	}

	ops := [?]Op {
		{
			name      = "resolve (1k bindings, hit)",
			target_ns = RESOLVE_TARGET_NS,
			batch     = RESOLVE_BATCH,
			fn        = proc(user: rawptr) -> u64 {
				c := (^Bench_Ctx)(user)
				r: km.Resolver
				res := km.resolve(&c.k, &r, c.path_root[:], {key = km.K_F1, mods = {.Ctrl}, down = true})
				return u64(res.command)
			},
		},
		{
			name      = "resolve (1k bindings, miss)",
			target_ns = RESOLVE_TARGET_NS,
			batch     = RESOLVE_BATCH,
			fn        = proc(user: rawptr) -> u64 {
				c := (^Bench_Ctx)(user)
				r: km.Resolver
				res := km.resolve(&c.k, &r, c.path_root[:], {key = km.K_F12, mods = {.Ctrl, .Shift}, down = true})
				return u64(res.kind)
			},
		},
		{
			name      = "resolve (1k bindings, two-chord)",
			target_ns = RESOLVE_TARGET_NS,
			batch     = RESOLVE_BATCH,
			fn        = proc(user: rawptr) -> u64 {
				c := (^Bench_Ctx)(user)
				r: km.Resolver
				r1 := km.resolve(&c.k, &r, c.path_deep[:], {key = km.K_F11, mods = {.Ctrl}, down = true})
				r2 := km.resolve(&c.k, &r, c.path_deep[:], {key = km.K_F12, mods = {.Ctrl}, down = true})
				return u64(r1.kind) + u64(r2.command)
			},
		},
		{
			name      = "resolve (1k bindings, path depth 8)",
			target_ns = RESOLVE_TARGET_NS,
			batch     = RESOLVE_BATCH,
			fn        = proc(user: rawptr) -> u64 {
				c := (^Bench_Ctx)(user)
				r: km.Resolver
				res := km.resolve(&c.k, &r, c.path_deep[:], {key = km.K_F2, mods = {.Ctrl}, down = true})
				return u64(res.command) + u64(res.scope)
			},
		},
		{
			name      = "keymap_build (1k bindings)",
			target_ns = BUILD_TARGET_NS,
			batch     = BUILD_BATCH,
			fn        = proc(user: rawptr) -> u64 {
				c := (^Bench_Ctx)(user)
				ps := km.keymap_build(&c.k, .Linux, c.layers[:])
				return u64(len(ps)) + (1 if km.keymap_ready(&c.k) else 0)
			},
		},
		{
			name      = "bindings_of (1k bindings, 3 chords)",
			target_ns = BINDINGS_OF_TARGET_NS,
			batch     = BINDINGS_OF_BATCH,
			fn        = proc(user: rawptr) -> u64 {
				c := (^Bench_Ctx)(user)
				out: [4]km.Sequence
				cnt := km.bindings_of(&c.k, c.cmd_three, c.path_deep[:], out[:])
				return u64(cnt) + u64(out[0].len)
			},
		},
	}

	fmt.printfln("keymap benchmark: %d bindings, %d runs/op", TARGET_BINDINGS, RUNS)
	fmt.println("op                                      median ns      max ns  allocs   target ns")

	total_sink: u64
	alloc_failed := false
	slow_failed := false
	for op in ops {
		r, s := measure(op.batch, op.fn, &ctx)
		total_sink ~= s
		fmt.printfln("%-38s %10.1f  %10.1f  %6d  %10.0f", op.name, r.median_ns, r.max_ns, r.allocs, op.target_ns)
		if r.allocs != 0 {
			fmt.printfln("  FAIL %s: expected 0 allocations, got %d", op.name, r.allocs)
			alloc_failed = true
		}
		if r.median_ns >= op.target_ns {
			fmt.printfln("  FAIL %s: median %.1f ns, target < %.0f ns; make the code faster, do not raise the target", op.name, r.median_ns, op.target_ns)
			slow_failed = true
		}
	}

	if total_sink == 0xdeadbeef_cafebabe {
		fmt.println(total_sink)
	}
	fmt.printfln("zero allocations check: %s", "PASS" if !alloc_failed else "FAIL")
	fmt.printfln("time targets: %s", "met" if !slow_failed else "MISSED")
	if alloc_failed || slow_failed do os.exit(1)
}
