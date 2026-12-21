package keymap_tests

import km ".."
import "core:testing"

// ============================================================================
// Reference resolver: direct, unindexed transliteration of spec Steps 1–8.
// ============================================================================

@(private = "file")
Ref_Prec :: struct {
	depth:  int,
	source: km.Source,
	order:  u32,
}

@(private = "file")
ref_prec_less :: proc(a, b: Ref_Prec) -> bool {
	if a.depth != b.depth do return a.depth < b.depth
	if a.source != b.source do return a.source < b.source
	return a.order < b.order
}

@(private = "file")
ref_scope_depth :: proc(scope: km.Scope, path: []km.Scope) -> (int, bool) {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == scope do return i, true
	}
	return -1, false
}

@(private = "file")
ref_prec :: proc(b: km.Binding, path: []km.Scope) -> (Ref_Prec, bool) {
	d, ok := ref_scope_depth(b.scope, path)
	if !ok do return {}, false
	if b.source == .User && b.scope == km.ROOT {
		d = len(path) - 1
	}
	return {depth = d, source = b.source, order = b.order}, true
}

@(private = "file")
ref_cmd_repeat :: proc(cmd: km.Command, repeat_cmds: []km.Command) -> bool {
	for rc in repeat_cmds {
		if rc == cmd do return true
	}
	return false
}

// ref_resolve implements steps 1-8 literally on an unindexed binding slice.
@(private = "file")
ref_resolve :: proc(
	bindings: []km.Binding,
	repeat_cmds: []km.Command,
	pending_in: km.Sequence,
	path: []km.Scope,
	e: km.Key_Event,
) -> (res: km.Result, pending_out: km.Sequence) {
	pending_out = pending_in

	// Step 1: release, modifier-only/unknown key, or repeat while pending -> Unhandled, state unchanged.
	if !e.down || e.key == km.K_UNKNOWN || km.key_is_modifier(e.key) {
		return {kind = .Unhandled}, pending_out
	}
	if e.repeat && pending_in.len > 0 {
		return {kind = .Unhandled}, pending_out
	}

	// s' = s + c
	s_prime := pending_in
	if int(s_prime.len) >= km.MAX_SEQ {
		return {kind = .Discarded}, {}
	}
	s_prime.chords[s_prime.len] = {key = e.key, mods = e.mods}
	s_prime.len += 1

	// Step 2: K = bindings with b.scope in P and s' prefix of b.seq;
	// Disable only enters K when b.seq == s' (rev 85).
	cand_buf: [64]km.Binding
	prec_buf: [64]Ref_Prec
	alive: [64]bool
	k_len := 0

	for b in bindings {
		if !km.sequence_is_prefix(s_prime, b.seq) do continue
		if b.kind == .Disable && b.seq.len != s_prime.len do continue
		p, ok := ref_prec(b, path)
		if !ok do continue
		cand_buf[k_len] = b
		prec_buf[k_len] = p
		alive[k_len] = true
		k_len += 1
	}

	// Step 3a: Unbind(c) removes lower-precedence Run(c) with same seq; then drop all Unbind.
	for i in 0 ..< k_len {
		u := cand_buf[i]
		if u.kind != .Unbind do continue
		for j in 0 ..< k_len {
			if !alive[j] do continue
			b := cand_buf[j]
			if b.kind == .Run && b.command == u.command && km.sequence_equal(b.seq, u.seq) && ref_prec_less(prec_buf[j], prec_buf[i]) {
				alive[j] = false
			}
		}
	}
	for i in 0 ..< k_len {
		if cand_buf[i].kind == .Unbind do alive[i] = false
	}

	// Step 3b: Disable d (seq == s') removes lower-precedence candidates with source <= d.source.
	for i in 0 ..< k_len {
		if !alive[i] do continue
		d := cand_buf[i]
		if d.kind != .Disable || !km.sequence_equal(d.seq, s_prime) do continue
		for j in 0 ..< k_len {
			if !alive[j] || i == j do continue
			b := cand_buf[j]
			if b.source <= d.source && ref_prec_less(prec_buf[j], prec_buf[i]) {
				alive[j] = false
			}
		}
	}

	// Step 4: K empty -> Unhandled if s empty, else Discarded (idle).
	any_alive := false
	has_disable := false
	best_idx := -1
	for i in 0 ..< k_len {
		if !alive[i] do continue
		any_alive = true
		if cand_buf[i].kind == .Disable {
			has_disable = true
		} else {
			if best_idx < 0 || ref_prec_less(prec_buf[best_idx], prec_buf[i]) {
				best_idx = i
			}
		}
	}
	if !any_alive {
		if pending_in.len == 0 {
			return {kind = .Unhandled}, {}
		}
		return {kind = .Discarded}, {}
	}

	// Step 5: no non-Disable candidate, K still has Disable -> Unbound (idle).
	if best_idx < 0 && has_disable {
		return {kind = .Unbound}, {}
	}

	w := cand_buf[best_idx]

	// Step 6: w.seq longer than s' -> Pending, save s'.
	if w.seq.len > s_prime.len {
		return {kind = .Pending}, s_prime
	}

	// Step 7: repeat on non-repeatable command -> Ignored_Repeat (idle).
	if e.repeat && !ref_cmd_repeat(w.command, repeat_cmds) {
		return {kind = .Ignored_Repeat}, {}
	}

	// Step 8: Command(c, w.scope), idle.
	return {kind = .Command, command = w.command, scope = w.scope}, {}
}

// ============================================================================
// Deterministic PRNG (SplitMix64) for seeded exhaustive generation.
// ============================================================================

@(private = "file")
Rng :: struct {
	state: u64,
}

@(private = "file")
rng_next :: proc(r: ^Rng) -> u64 {
	r.state += 0x9e3779b97f4a7c15
	z := r.state
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

@(private = "file")
rng_intn :: proc(r: ^Rng, n: int) -> int {
	return int(rng_next(r) % u64(n))
}

// ============================================================================
// Exhaustive enumeration: >= 10,000 seeded random keymaps on small domain,
// all scope paths (incl. repeated scope), all pending seqs, press/repeat/release.
// Checks production == reference AND L1, L2, L3, L4, L6, L8 predicates.
// ============================================================================

@(test)
laws_exhaustive_small_domain :: proc(t: ^testing.T) {
	S0 :: km.ROOT
	S1 :: km.Scope(1)
	S2 :: km.Scope(2)
	scopes := [3]km.Scope{S0, S1, S2}

	CMD_NOREPEAT :: km.Command(1)
	CMD_REPEAT :: km.Command(2)
	cmds := [2]km.Command{CMD_NOREPEAT, CMD_REPEAT}
	repeat_cmds := [1]km.Command{CMD_REPEAT}

	chords := [4]km.Chord {
		{key = km.K_A, mods = {.Ctrl}},
		{key = km.K_B, mods = {.Ctrl}},
		{key = km.K_C, mods = {.Ctrl}},
		{key = km.K_TAB, mods = {}},
	}

	// All representative scope paths, including repeated scopes.
	p0 := [?]km.Scope{S0}
	p1 := [?]km.Scope{S0, S1}
	p2 := [?]km.Scope{S0, S1, S2}
	p3 := [?]km.Scope{S0, S2, S1}
	p4 := [?]km.Scope{S0, S1, S1}       // repeated scope at end
	p5 := [?]km.Scope{S0, S1, S2, S1}   // repeated scope separated by S2
	paths := [?][]km.Scope{p0[:], p1[:], p2[:], p3[:], p4[:], p5[:]}

	// Pending states: idle + each 1-chord pending.
	pendings: [5]km.Sequence
	pendings[0] = {}
	for i in 0 ..< 4 {
		pendings[i + 1] = {chords = {0 = chords[i]}, len = 1}
	}

	// Events: press, repeat, release for 2 chords + modifier-only press.
	events := [?]km.Key_Event {
		{key = chords[0].key, mods = chords[0].mods, down = true, repeat = false},
		{key = chords[0].key, mods = chords[0].mods, down = true, repeat = true},
		{key = chords[0].key, mods = chords[0].mods, down = false, repeat = false},
		{key = chords[1].key, mods = chords[1].mods, down = true, repeat = false},
		{key = chords[1].key, mods = chords[1].mods, down = true, repeat = true},
		{key = km.K_LCTRL, mods = {.Ctrl}, down = true, repeat = false},
	}

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k, {max_commands = 8, max_bindings = 32, max_problems = 32, message_buf_bytes = 4096}), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_NOREPEAT, {name = "cmd.norep", repeat = false})
	km.command_register(&k, CMD_REPEAT, {name = "cmd.rep", repeat = true})

	rng := Rng{state = 0x517cc1b727220a95}
	raw_buf: [12]km.Binding
	valid_buf: [12]km.Binding

	NUM_KEYMAPS :: 10_000
	total_checks := 0

	for km_idx in 0 ..< NUM_KEYMAPS {
		target_n := 1 + rng_intn(&rng, 8)
		order_by_src: [km.Source]u32
		v_len := 0

		// Generate a valid keymap (no duplicate/prefix within same scope+source).
		for _ in 0 ..< target_n {
			sc := scopes[rng_intn(&rng, len(scopes))]
			src := km.Source(rng_intn(&rng, 3))
			kind := km.Target_Kind(rng_intn(&rng, 3))
			cmd := cmds[rng_intn(&rng, len(cmds))] if kind != .Disable else km.COMMAND_NONE

			seq: km.Sequence
			if rng_intn(&rng, 2) == 0 {
				seq.len = 1
				seq.chords[0] = chords[rng_intn(&rng, 4)]
			} else {
				seq.len = 2
				seq.chords[0] = chords[rng_intn(&rng, 4)]
				seq.chords[1] = chords[rng_intn(&rng, 4)]
			}

			// Keep valid wrt L9 within (scope, source).
			conflict := false
			for j in 0 ..< v_len {
				prev := valid_buf[j]
				if prev.scope != sc || prev.source != src do continue
				if km.sequence_equal(prev.seq, seq) || km.sequence_is_proper_prefix(prev.seq, seq) || km.sequence_is_proper_prefix(seq, prev.seq) {
					conflict = true
					break
				}
			}
			if conflict do continue

			valid_buf[v_len] = km.Binding {
				seq     = seq,
				kind    = kind,
				command = cmd,
				scope   = sc,
				source  = src,
				order   = order_by_src[src],
			}
			order_by_src[src] += 1
			v_len += 1
		}

		raw_slice := valid_buf[:v_len]
		_ = raw_buf
		probs := km.keymap_build_bindings(&k, .Linux, raw_slice)
		if len(probs) != 0 {
			testing.expectf(t, false, "keymap #%d unexpectedly failed build with %d problems", km_idx, len(probs))
			return
		}

		// Pick 1 path, 2 pending states, and all events per keymap (and full sweep on first 200 keymaps).
		path_start := 0
		path_end := len(paths) if km_idx < 200 else 1
		p_pick := rng_intn(&rng, len(paths))

		for pi in path_start ..< path_end {
			path := paths[pi] if km_idx < 200 else paths[p_pick]
			pend_end := len(pendings) if km_idx < 200 else 2
			pend_pick := rng_intn(&rng, len(pendings))

			for si in 0 ..< pend_end {
				pend_in := pendings[si] if km_idx < 200 else (pendings[0] if si == 0 else pendings[pend_pick])

				for ev in events {
					total_checks += 1
					r_prod := km.Resolver{pending = pend_in}
					res_prod := km.resolve(&k, &r_prod, path, ev)
					res_ref, pend_ref := ref_resolve(raw_slice, repeat_cmds[:], pend_in, path, ev)

					// Equivalence with unindexed reference resolver.
					if res_prod != res_ref || !km.sequence_equal(r_prod.pending, pend_ref) {
						testing.expectf(t, false,
							"keymap #%d mismatch: prod=(%v, pend=%v) ref=(%v, pend=%v)",
							km_idx, res_prod, r_prod.pending, res_ref, pend_ref)
						return
					}

					// L1: Determinism — identical call produces identical result and state.
					r_prod2 := km.Resolver{pending = pend_in}
					res_prod2 := km.resolve(&k, &r_prod2, path, ev)
					if res_prod2 != res_prod || !km.sequence_equal(r_prod2.pending, r_prod.pending) {
						testing.expectf(t, false, "L1 violation on keymap #%d", km_idx)
						return
					}

					// L4: Pending invariant — pending.len <= MAX_SEQ - 1; only Pending keeps non-empty state
					// (except Step 1 Unhandled which preserves prior pending).
					if int(r_prod.pending.len) > km.MAX_SEQ - 1 {
						testing.expectf(t, false, "L4 violation: pending len %d > MAX_SEQ-1", r_prod.pending.len)
						return
					}
					if res_prod.kind == .Command || res_prod.kind == .Unbound || res_prod.kind == .Discarded || res_prod.kind == .Ignored_Repeat {
						if r_prod.pending.len != 0 {
							testing.expectf(t, false, "L4 violation: non-empty pending after %v", res_prod.kind)
							return
						}
					}

					// L6: Recipient — Command(c, scope) always has scope in path.
					if res_prod.kind == .Command {
						_, in_path := ref_scope_depth(res_prod.scope, path)
						if !in_path {
							testing.expectf(t, false, "L6 violation: scope %v not in path", res_prod.scope)
							return
						}
					}

					// L8: Repeat & release.
					if !ev.down {
						if res_prod.kind != .Unhandled || !km.sequence_equal(r_prod.pending, pend_in) {
							testing.expectf(t, false, "L8 violation: release returned %v", res_prod.kind)
							return
						}
					}
					if ev.down && ev.repeat {
						if pend_in.len > 0 {
							if res_prod.kind != .Unhandled || !km.sequence_equal(r_prod.pending, pend_in) {
								testing.expectf(t, false, "L8 violation: repeat while pending returned %v", res_prod.kind)
								return
							}
						}
						if res_prod.kind == .Command && !ref_cmd_repeat(res_prod.command, repeat_cmds[:]) {
							testing.expectf(t, false, "L8 violation: repeat triggered non-repeatable cmd %v", res_prod.command)
							return
						}
					}
				}
			}
		}
	}

	testing.expect(t, total_checks > 100_000, "expected >100k exhaustive checks")
}

// ============================================================================
// Dedicated law predicates (L2, L3, L4, L8, L9) — each mutant must fail one!
// ============================================================================

@(test)
law_l2_precedence_depth_source_order :: proc(t: ^testing.T) {
	S1 :: km.Scope(1)
	S2 :: km.Scope(2)
	C1 :: km.Command(1)
	C2 :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, C1, {name = "c1"})
	km.command_register(&k, C2, {name = "c2"})

	path := [?]km.Scope{km.ROOT, S1, S2}
	ev := km.Key_Event{key = km.K_A, mods = {.Ctrl}, down = true}

	// 1) Depth beats order (deeper declared earlier still beats shallower declared later).
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "ctrl+a", command = C1, scope = S2}, // order 0, depth 2
				{seq = "ctrl+a", command = C2, scope = S1}, // order 1, depth 1
			},
		},
	})), 0)
	r: km.Resolver
	testing.expect_value(t, km.resolve(&k, &r, path[:], ev), km.Result{kind = .Command, command = C1, scope = S2})

	// 2) Source beats order at same depth (App order 0 beats Default order 1).
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "ctrl+b", command = C2, scope = S1}, // Default order 0
				{seq = "ctrl+a", command = C2, scope = S1}, // Default order 1
			},
		},
		{
			source = .App,
			name = "a",
			bindings = {
				{seq = "ctrl+a", command = C1, scope = S1}, // App order 0
			},
		},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, path[:], ev), km.Result{kind = .Command, command = C1, scope = S1})

	// 3) Order breaks ties at same depth and same source:
	// User at ROOT has depth == deepest depth of P (2), same as User at S2 (depth 2).
	// Declaring S2 after ROOT gives S2 higher order -> S2 must win!
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .User,
			name = "u",
			bindings = {
				{seq = "ctrl+a", command = C1, scope = km.ROOT}, // order 0, effective depth 2
				{seq = "ctrl+a", command = C2, scope = S2},      // order 1, depth 2
			},
		},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, path[:], ev), km.Result{kind = .Command, command = C2, scope = S2})
}

@(test)
law_l3_disable_and_unbind :: proc(t: ^testing.T) {
	S1 :: km.Scope(1)
	C1 :: km.Command(1)
	C2 :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, C1, {name = "c1"})
	km.command_register(&k, C2, {name = "c2"})

	path := [?]km.Scope{km.ROOT, S1}
	ev := km.Key_Event{key = km.K_A, mods = {.Ctrl}, down = true}
	r: km.Resolver

	// Disable suppresses weaker-source Run -> Unbound.
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .Default, name = "d", bindings = {{seq = "ctrl+a", command = C1, scope = S1}}},
		{source = .App, name = "a", bindings = {{seq = "ctrl+a", kind = .Disable, scope = S1}}},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, path[:], ev).kind, km.Result_Kind.Unbound)

	// Unbind(C1) removes C1 but leaves C2 alive.
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .Default, name = "d", bindings = {{seq = "ctrl+a", command = C2, scope = km.ROOT}}},
		{source = .App, name = "a", bindings = {{seq = "ctrl+a", command = C1, scope = S1}}},
		{source = .User, name = "u", bindings = {{seq = "ctrl+a", command = C1, kind = .Unbind, scope = S1}}},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, path[:], ev), km.Result{kind = .Command, command = C2, scope = km.ROOT})
}

@(test)
law_l4_prefix_and_reset :: proc(t: ^testing.T) {
	C1 :: km.Command(1)
	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, C1, {name = "c1"})

	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .Default, name = "d", bindings = {{seq = "ctrl+k ctrl+s", command = C1, scope = km.ROOT}}},
	})), 0)

	path := [?]km.Scope{km.ROOT}
	r: km.Resolver
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_K, mods = {.Ctrl}, down = true}).kind, km.Result_Kind.Pending)
	testing.expect_value(t, r.pending.len, u8(1))

	// Focus path change resets pending without producing an event.
	km.resolver_reset(&r)
	testing.expect_value(t, r.pending.len, u8(0))

	// Pending + unmatched second chord -> Discarded, back to idle.
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_K, mods = {.Ctrl}, down = true}).kind, km.Result_Kind.Pending)
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_X, mods = {.Ctrl}, down = true}).kind, km.Result_Kind.Discarded)
	testing.expect_value(t, r.pending.len, u8(0))
}

@(test)
law_l8_repeat_and_release :: proc(t: ^testing.T) {
	C_NOREP :: km.Command(1)
	C_REP :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, C_NOREP, {name = "norep", repeat = false})
	km.command_register(&k, C_REP, {name = "rep", repeat = true})

	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "ctrl+a", command = C_NOREP, scope = km.ROOT},
				{seq = "ctrl+b", command = C_REP, scope = km.ROOT},
				{seq = "ctrl+k ctrl+s", command = C_REP, scope = km.ROOT},
			},
		},
	})), 0)

	path := [?]km.Scope{km.ROOT}
	r: km.Resolver

	// Release never triggers command.
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_B, mods = {.Ctrl}, down = false}).kind, km.Result_Kind.Unhandled)

	// Repeat on non-repeatable command -> Ignored_Repeat.
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_A, mods = {.Ctrl}, down = true, repeat = true}).kind, km.Result_Kind.Ignored_Repeat)

	// Repeat on repeatable command -> Command.
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_B, mods = {.Ctrl}, down = true, repeat = true}), km.Result{kind = .Command, command = C_REP, scope = km.ROOT})

	// Repeat while pending -> Unhandled, pending unchanged.
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_K, mods = {.Ctrl}, down = true}).kind, km.Result_Kind.Pending)
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_S, mods = {.Ctrl}, down = true, repeat = true}).kind, km.Result_Kind.Unhandled)
	testing.expect_value(t, r.pending.len, u8(1))
}

@(test)
law_l9_validation_brute_force :: proc(t: ^testing.T) {
	// L9: build accepts K iff there are no Error-severity problems (printable,
	// duplicate within scope+source, prefix within scope+source, unknown command,
	// too long, capacity). Cross-source duplicates & prefixes are accepted.
	// Tested directly through the real keymap_build path (Layer + Binding_Spec).
	C1 :: km.Command(1)
	C_UNREG :: km.Command(99)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k, {max_commands = 8, max_bindings = 16, max_problems = 32, message_buf_bytes = 8192}), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, C1, {name = "c1"})

	Token :: struct {
		text:  string,
		chord: km.Chord,
	}
	tokens := [?]Token {
		{"ctrl+a",     {key = km.K_A, mods = {.Ctrl}}},       // non-printable
		{"ctrl+b",     {key = km.K_B, mods = {.Ctrl}}},       // non-printable
		{"shift+a",    {key = km.K_A, mods = {.Shift}}},      // printable everywhere
		{"alt+a",      {key = km.K_A, mods = {.Alt}}},        // printable on Mac only
		{"ctrl+alt+a", {key = km.K_A, mods = {.Ctrl, .Alt}}}, // printable on Windows only
	}
	scopes := [2]km.Scope{km.ROOT, km.Scope(1)}
	rng := Rng{state = 0x123456789abcdef0}

	// Pre-baked 1-chord and 2-chord string table (zero allocations per iteration).
	seq_strs: [len(tokens) + len(tokens) * len(tokens)]string
	seq_vals: [len(tokens) + len(tokens) * len(tokens)]km.Sequence
	seq_storage: [len(tokens) * len(tokens)][32]u8
	s_count := 0
	for tok in tokens {
		seq_strs[s_count] = tok.text
		seq_vals[s_count] = {chords = {0 = tok.chord}, len = 1}
		s_count += 1
	}
	pair_idx := 0
	for t1 in tokens {
		for t2 in tokens {
			p := 0
			for b in transmute([]u8)t1.text { seq_storage[pair_idx][p] = b; p += 1 }
			seq_storage[pair_idx][p] = ' '; p += 1
			for b in transmute([]u8)t2.text { seq_storage[pair_idx][p] = b; p += 1 }
			seq_strs[s_count] = string(seq_storage[pair_idx][:p])
			seq_vals[s_count] = {chords = {0 = t1.chord, 1 = t2.chord}, len = 2}
			s_count += 1
			pair_idx += 1
		}
	}

	Oracle_Entry :: struct {
		seq:    km.Sequence,
		kind:   km.Target_Kind,
		cmd:    km.Command,
		scope:  km.Scope,
		source: km.Source,
	}

	oracle_buf: [8]Oracle_Entry
	spec_buf: [8]km.Binding_Spec
	layer_buf: [8]km.Layer

	for case_idx in 0 ..< 2000 {
		plat := km.Platform(case_idx % 3)
		n := 1 + rng_intn(&rng, 6)
		for i in 0 ..< n {
			sc := scopes[rng_intn(&rng, 2)]
			src := km.Source(rng_intn(&rng, 3))
			kind := km.Target_Kind(rng_intn(&rng, 3))
			cmd := C_UNREG if (kind != .Disable && rng_intn(&rng, 10) == 0) else (C1 if kind != .Disable else km.COMMAND_NONE)
			si := rng_intn(&rng, s_count)
			oracle_buf[i] = {seq = seq_vals[si], kind = kind, cmd = cmd, scope = sc, source = src}
			spec_buf[i] = {seq = seq_strs[si], command = cmd, kind = kind, scope = sc}
			layer_buf[i] = {source = src, name = "l9", bindings = spec_buf[i : i + 1]}
		}

		// Brute-force L9 oracle.
		oracle_has_error := false
		for i in 0 ..< n {
			b := oracle_buf[i]
			if (b.kind == .Run || b.kind == .Unbind) && b.cmd != C1 {
				oracle_has_error = true
			}
			for ci in 0 ..< int(b.seq.len) {
				if km.chord_is_printable(b.seq.chords[ci], plat) {
					oracle_has_error = true
				}
			}
			for j in 0 ..< i {
				a := oracle_buf[j]
				if a.scope == b.scope && a.source == b.source {
					if km.sequence_equal(a.seq, b.seq) || km.sequence_is_proper_prefix(a.seq, b.seq) || km.sequence_is_proper_prefix(b.seq, a.seq) {
						oracle_has_error = true
					}
				}
			}
		}

		probs := km.keymap_build(&k, plat, layer_buf[:n])
		build_has_error := false
		for p in probs {
			if p.severity == .Error {
				build_has_error = true
				break
			}
		}
		if build_has_error != oracle_has_error {
			testing.expectf(t, false, "L9 mismatch on case #%d (plat=%v): build_err=%v oracle_err=%v",
				case_idx, plat, build_has_error, oracle_has_error)
			return
		}
		if oracle_has_error {
			testing.expect_value(t, k.binding_count, 0)
		} else {
			testing.expect_value(t, k.binding_count, n)
		}
	}
}
