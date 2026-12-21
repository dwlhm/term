package keymap

import "core:fmt"
import "core:testing"

// ============================================================================
// Private O(n^2) reference checker (the original keymap_build validation loop)
// used to prove exact problem-list equivalence against the O(n log n) builder.
// ============================================================================

@(private = "file")
ref_keymap_build_pairwise :: proc(k: ^Keymap, platform: Platform, layers: []Layer) -> []Problem {
	impl := &k._impl
	impl.problem_count = 0
	impl.msg_len = 0
	has_error := false

	staging_count := 0
	total_bindings := 0
	capacity_reported := false
	order_by_source: [Source]u32

	for layer in layers {
		for spec, entry_idx in layer.bindings {
			total_bindings += 1
			if staging_count >= len(impl.staging) {
				has_error = true
				if !capacity_reported {
					capacity_reported = true
					msg := fmt_bind_capacity(k, total_bindings, layer.source, layer.name, entry_idx, spec.loc)
					emit_problem(k, .Capacity, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
				}
				continue
			}

			seq, perr := chord_parse(spec.seq, platform)
			if perr.kind != .None {
				has_error = true
				if perr.kind == .Too_Long {
					msg := fmt_too_long(k, perr.chord_count, layer.source, layer.name, entry_idx, spec.loc)
					emit_problem(k, .Too_Long, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
				} else {
					msg := fmt_parse_error(k, spec.seq, perr, layer.source, layer.name, entry_idx, spec.loc)
					emit_problem(k, .Parse, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
				}
				continue
			}

			ord := order_by_source[layer.source]
			order_by_source[layer.source] = ord + 1
			impl.staging[staging_count] = Binding {
				seq     = seq,
				kind    = spec.kind,
				command = spec.command,
				scope   = spec.scope,
				source  = layer.source,
				order   = ord,
			}
			impl.staging_meta[staging_count] = Staged_Meta {
				layer       = layer.name,
				entry_index = entry_idx,
				loc         = spec.loc,
			}
			staging_count += 1
		}
	}

	for i in 0 ..< impl.reg_error_count {
		re := impl.reg_errors[i]
		has_error = true
		switch re.kind {
		case .Cmd_Zero_Id:
			emit_problem(k, .Unknown_Command, .Error, .Default, "", -1, {},
				"keymap: command id 0 is reserved (COMMAND_NONE); pick a non-zero Command id")
		case .Cmd_Duplicate_Id:
			msg := fmt_dup_id(k, "command", re.id, re.name, "Command")
			emit_problem(k, .Duplicate, .Error, .Default, "", -1, {}, msg)
		case .Cmd_Bad_Name:
			msg := fmt_bad_name(k, "command", re.name)
			emit_problem(k, .Bad_Name, .Error, .Default, "", -1, {}, msg)
		case .Cmd_Duplicate_Name:
			msg := fmt_dup_name(k, "command", re.name)
			emit_problem(k, .Duplicate_Name, .Error, .Default, "", -1, {}, msg)
		case .Cmd_Capacity:
			msg := fmt_reg_capacity(k, "commands", len(impl.commands), "Config.max_commands")
			emit_problem(k, .Capacity, .Error, .Default, "", -1, {}, msg)
		case .Scope_None_Id:
			emit_problem(k, .Unknown_Scope, .Error, .Default, "", -1, {},
				"keymap: scope id max(u32) is reserved (SCOPE_NONE); pick another Scope id")
		case .Scope_Duplicate_Id:
			msg := fmt_dup_id(k, "scope", re.id, re.name, "Scope")
			emit_problem(k, .Duplicate, .Error, .Default, "", -1, {}, msg)
		case .Scope_Bad_Name:
			msg := fmt_bad_name(k, "scope", re.name)
			emit_problem(k, .Bad_Name, .Error, .Default, "", -1, {}, msg)
		case .Scope_Duplicate_Name:
			msg := fmt_dup_name(k, "scope", re.name)
			emit_problem(k, .Duplicate_Name, .Error, .Default, "", -1, {}, msg)
		case .Scope_Capacity:
			msg := fmt_reg_capacity(k, "scopes", len(impl.scopes), "Config.max_scopes")
			emit_problem(k, .Capacity, .Error, .Default, "", -1, {}, msg)
		}
	}

	for i in 0 ..< staging_count {
		b := impl.staging[i]
		meta := impl.staging_meta[i]
		entry_err := false

		if _, ok := scope_find(k, b.scope); !ok {
			has_error = true
			entry_err = true
			msg := fmt_unknown_scope(k, b.scope, b.source, meta.layer, meta.entry_index, meta.loc)
			emit_problem(k, .Unknown_Scope, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
		}

		if b.kind == .Run || b.kind == .Unbind {
			if _, ok := command_find(k, b.command); !ok {
				has_error = true
				entry_err = true
				msg := fmt_unknown_command(k, b.command, b.source, meta.layer, meta.entry_index, meta.loc)
				emit_problem(k, .Unknown_Command, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			}
		}

		for ci in 0 ..< int(b.seq.len) {
			ch := b.seq.chords[ci]
			if chord_is_printable(ch, platform) {
				has_error = true
				entry_err = true
				msg := fmt_printable(k, ch, platform, b.scope, b.source, meta.layer, meta.entry_index, meta.loc)
				emit_problem(k, .Printable, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
				break
			}
		}

		if !entry_err && b.source != .User {
			for ci in 0 ..< int(b.seq.len) {
				ch := b.seq.chords[ci]
				if reserved, reason := chord_is_reserved(ch, platform); reserved {
					msg := fmt_reserved(k, ch, platform, reason, b.source, meta.layer, meta.entry_index, meta.loc)
					emit_problem(k, .Reserved, .Warning, b.source, meta.layer, meta.entry_index, meta.loc, msg)
				}
				if chord_is_layout_sensitive(ch) {
					msg := fmt_layout_sensitive(k, ch, platform, b.source, meta.layer, meta.entry_index, meta.loc)
					emit_problem(k, .Layout_Sensitive, .Warning, b.source, meta.layer, meta.entry_index, meta.loc, msg)
				}
				if chord_is_alt_letter(ch, platform) {
					msg := fmt_alt_letter(k, ch, platform, b.source, meta.layer, meta.entry_index, meta.loc)
					emit_problem(k, .Alt_Letter, .Warning, b.source, meta.layer, meta.entry_index, meta.loc, msg)
				}
			}
		}

		for pi in 0 ..< i {
			prev := impl.staging[pi]
			if prev.scope != b.scope || prev.source != b.source do continue
			prev_meta := impl.staging_meta[pi]
			if sequence_equal(prev.seq, b.seq) {
				has_error = true
				msg := fmt_duplicate(k, b.seq, platform, b.scope, b.source,
					prev_meta.layer, prev_meta.entry_index, prev_meta.loc,
					meta.layer, meta.entry_index, meta.loc)
				emit_problem(k, .Duplicate, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			} else if sequence_is_proper_prefix(prev.seq, b.seq) {
				has_error = true
				msg := fmt_prefix(k, prev.seq, b.seq, platform, b.scope, b.source,
					prev_meta.layer, prev_meta.entry_index, prev_meta.loc,
					meta.layer, meta.entry_index, meta.loc)
				emit_problem(k, .Prefix, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			} else if sequence_is_proper_prefix(b.seq, prev.seq) {
				has_error = true
				msg := fmt_prefix(k, b.seq, prev.seq, platform, b.scope, b.source,
					meta.layer, meta.entry_index, meta.loc,
					prev_meta.layer, prev_meta.entry_index, prev_meta.loc)
				emit_problem(k, .Prefix, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			}
		}
	}

	if has_error {
		impl.binding_count = 0
		impl.ready = false
		clear_buckets(impl.buckets)
		return impl.problems[:impl.problem_count]
	}

	install_bindings_indexed(k, staging_count)
	impl.ready = true
	return impl.problems[:impl.problem_count]
}

@(private = "file")
Eq_Rng :: struct {
	state: u64,
}

@(private = "file")
eq_rng_next :: proc(r: ^Eq_Rng) -> u64 {
	r.state += 0x9e3779b97f4a7c15
	z := r.state
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

@(private = "file")
eq_rng_intn :: proc(r: ^Eq_Rng, n: int) -> int {
	return int(eq_rng_next(r) % u64(n))
}

@(private = "file")
expect_builds_equal :: proc(t: ^testing.T, label: string, k_prod, k_ref: ^Keymap, plat: Platform, layers: []Layer) -> bool {
	p_prod := keymap_build(k_prod, plat, layers)
	p_ref := ref_keymap_build_pairwise(k_ref, plat, layers)

	if keymap_ready(k_prod) != keymap_ready(k_ref) {
		testing.expectf(t, false, "%s: ready mismatch prod=%v ref=%v", label, keymap_ready(k_prod), keymap_ready(k_ref))
		return false
	}
	if len(p_prod) != len(p_ref) {
		testing.expectf(t, false, "%s: problem count mismatch prod=%d ref=%d", label, len(p_prod), len(p_ref))
		return false
	}
	for i in 0 ..< len(p_prod) {
		a := p_prod[i]
		b := p_ref[i]
		if a.code != b.code || a.severity != b.severity || a.source != b.source ||
		   a.layer != b.layer || a.entry_index != b.entry_index || a.loc != b.loc ||
		   a.message != b.message {
			testing.expectf(t, false,
				"%s: problem #%d mismatch:\n  prod: (%v, %v, %v, %q, #%d) %q\n  ref:  (%v, %v, %v, %q, #%d) %q",
				label, i,
				a.code, a.severity, a.source, a.layer, a.entry_index, a.message,
				b.code, b.severity, b.source, b.layer, b.entry_index, b.message)
			return false
		}
	}
	return true
}

@(test)
build_equivalence_l9_brute_force_domain :: proc(t: ^testing.T) {
	C1 :: Command(1)
	C_UNREG :: Command(99)
	S1 :: Scope(1)
	S_UNREG :: Scope(99)

	cfg := Config{max_commands = 8, max_scopes = 8, max_bindings = 16, max_problems = 32, message_buf_bytes = 8192}
	k_prod, k_ref: Keymap
	testing.expect_value(t, keymap_init(&k_prod, cfg), nil)
	defer keymap_destroy(&k_prod)
	testing.expect_value(t, keymap_init(&k_ref, cfg), nil)
	defer keymap_destroy(&k_ref)

	command_register(&k_prod, C1, {name = "c1"})
	command_register(&k_ref, C1, {name = "c1"})
	scope_register(&k_prod, S1, "s1")
	scope_register(&k_ref, S1, "s1")

	tokens := [?]string{"ctrl+a", "ctrl+b", "shift+a", "alt+a", "ctrl+alt+a", "ctrl+["}
	scopes := [3]Scope{ROOT, S1, S_UNREG}

	seq_strs: [len(tokens) + len(tokens) * len(tokens)]string
	seq_storage: [len(tokens) * len(tokens)][32]u8
	s_count := 0
	for tok in tokens {
		seq_strs[s_count] = tok
		s_count += 1
	}
	pair_idx := 0
	for t1 in tokens {
		for t2 in tokens {
			seq_strs[s_count] = fmt.bprintf(seq_storage[pair_idx][:], "%s %s", t1, t2)
			s_count += 1
			pair_idx += 1
		}
	}

	rng := Eq_Rng{state = 0xfeedfacecafebeef}
	spec_buf: [12]Binding_Spec
	layer_buf: [12]Layer
	label_buf: [32]u8

	for case_idx in 0 ..< 2000 {
		plat := Platform(case_idx % 3)
		n := 1 + eq_rng_intn(&rng, 10)
		for i in 0 ..< n {
			sc := scopes[2] if eq_rng_intn(&rng, 12) == 0 else scopes[eq_rng_intn(&rng, 2)]
			src := Source(eq_rng_intn(&rng, 3))
			kind := Target_Kind(eq_rng_intn(&rng, 3))
			cmd := C_UNREG if (kind != .Disable && eq_rng_intn(&rng, 10) == 0) else (C1 if kind != .Disable else COMMAND_NONE)
			si := eq_rng_intn(&rng, s_count)
			spec_buf[i] = {seq = seq_strs[si], command = cmd, kind = kind, scope = sc}
			layer_buf[i] = {source = src, name = "l9", bindings = spec_buf[i : i + 1]}
		}

		lbl := fmt.bprintf(label_buf[:], "l9 #%d", case_idx)
		if !expect_builds_equal(t, lbl, &k_prod, &k_ref, plat, layer_buf[:n]) do return
	}
}

@(test)
build_equivalence_1k_planted_conflicts :: proc(t: ^testing.T) {
	N_BINDS :: 1000
	cfg := Config {
		max_commands      = 256,
		max_scopes        = 16,
		max_bindings      = 1024,
		max_problems      = 256,
		message_buf_bytes = 64 * 1024,
	}

	k_prod, k_ref: Keymap
	testing.expect_value(t, keymap_init(&k_prod, cfg), nil)
	defer keymap_destroy(&k_prod)
	testing.expect_value(t, keymap_init(&k_ref, cfg), nil)
	defer keymap_destroy(&k_ref)

	cmd_names: [64][16]u8
	for i in 1 ..= 64 {
		name := fmt.bprintf(cmd_names[i - 1][:], "cmd.c_%d", i)
		command_register(&k_prod, Command(i), {name = name})
		command_register(&k_ref, Command(i), {name = name})
	}
	scope_names: [7][16]u8
	scopes: [8]Scope
	scopes[0] = ROOT
	for i in 1 ..= 7 {
		scopes[i] = Scope(i)
		name := fmt.bprintf(scope_names[i - 1][:], "scope.s_%d", i)
		scope_register(&k_prod, scopes[i], name)
		scope_register(&k_ref, scopes[i], name)
	}

	mod_prefixes := [?]string{"ctrl+", "ctrl+shift+", "ctrl+alt+", "ctrl+shift+alt+"}
	keys := [?]string{
		"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
		"n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
		"0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
	}

	specs := make([]Binding_Spec, N_BINDS)
	defer delete(specs)
	storage := make([][64]u8, N_BINDS)
	defer delete(storage)

	rng := Eq_Rng{state = 0x13579bdf2468ace0}
	label_buf: [32]u8

	for trial in 0 ..< 10 {
		plat := Platform(trial % 3)

		// Fill 1,000 mostly-unique bindings across scopes.
		n := 0
		for sc_idx in 0 ..< len(scopes) {
			if n >= N_BINDS do break
			for mp in mod_prefixes {
				if n >= N_BINDS do break
				for key in keys {
					if n >= N_BINDS do break
					seq := fmt.bprintf(storage[n][:], "%s%s", mp, key)
					specs[n] = {
						seq     = seq,
						command = Command(1 + eq_rng_intn(&rng, 64)),
						scope   = scopes[sc_idx],
					}
					n += 1
				}
			}
		}

		// Shuffle entries so order is arbitrary.
		for i := N_BINDS - 1; i > 0; i -= 1 {
			j := eq_rng_intn(&rng, i + 1)
			specs[i], specs[j] = specs[j], specs[i]
		}

		// Plant duplicates, multi-level prefix chains (1->2->3->4), out-of-order
		// prefixes (long before short), duplicate prefixes, and non-adjacent prefixes.
		planted := [?]struct {
			slot:  int,
			seq:   string,
			scope: Scope,
		} {
			// Chain of 4 in reverse order (4, 2, 3, 1) with intervening sequences
			{slot = 10,  seq = "ctrl+f1 ctrl+f2 ctrl+f3 ctrl+f4", scope = ROOT},
			{slot = 50,  seq = "ctrl+f1 ctrl+f2",                 scope = ROOT},
			{slot = 90,  seq = "ctrl+f1 ctrl+f2 ctrl+f3",         scope = ROOT},
			{slot = 130, seq = "ctrl+f1",                         scope = ROOT},
			// Duplicate of prefix and duplicate of extension
			{slot = 170, seq = "ctrl+f1",                         scope = ROOT},
			{slot = 210, seq = "ctrl+f1 ctrl+f2",                 scope = ROOT},
			// Non-adjacent prefix: ctrl+f5 is prefix of ctrl+f5 ctrl+a AND ctrl+f5 ctrl+z,
			// separated by ctrl+f5 ctrl+m
			{slot = 250, seq = "ctrl+f5",                         scope = scopes[3]},
			{slot = 260, seq = "ctrl+f5 ctrl+a",                  scope = scopes[3]},
			{slot = 270, seq = "ctrl+f5 ctrl+m",                  scope = scopes[3]},
			{slot = 280, seq = "ctrl+f5 ctrl+z",                  scope = scopes[3]},
			// Same sequence in a different layer (App) -> allowed cross-source, plus App internal dup
			{slot = 810, seq = "ctrl+f5",                         scope = scopes[3]},
			{slot = 850, seq = "ctrl+f5",                         scope = scopes[3]},
			{slot = 890, seq = "ctrl+f5 ctrl+b",                  scope = scopes[3]},
		}
		for p in planted {
			idx := (p.slot + trial * 3) % N_BINDS
			if p.slot < 800 {
				idx = (p.slot + trial * 3) % 800
			} else {
				idx = 800 + ((p.slot - 800 + trial * 3) % 150)
			}
			specs[idx].seq = p.seq
			specs[idx].scope = p.scope
		}

		// Also plant a few extra random duplicates in Default and User.
		for _ in 0 ..< 15 {
			a := eq_rng_intn(&rng, 800)
			b := eq_rng_intn(&rng, 800)
			specs[b].seq = specs[a].seq
			specs[b].scope = specs[a].scope
		}

		layers := [3]Layer {
			{source = .Default, name = "default", bindings = specs[:800]},
			{source = .App, name = "app", bindings = specs[800:950]},
			{source = .User, name = "user", bindings = specs[950:1000]},
		}

		lbl := fmt.bprintf(label_buf[:], "1k trial #%d", trial)
		if !expect_builds_equal(t, lbl, &k_prod, &k_ref, plat, layers[:]) do return
	}
}

@(test)
build_equivalence_tight_problem_cap :: proc(t: ^testing.T) {
	// Pathological case: far more conflicts than max_problems.
	// Proves the bounded max-heap retains the exact same earliest (cur, prev) pairs
	// as the old O(n^2) loop even when truncated at max_problems.
	cfg := Config {
		max_commands      = 8,
		max_scopes        = 4,
		max_bindings      = 128,
		max_problems      = 12,
		message_buf_bytes = 4096,
	}

	k_prod, k_ref: Keymap
	testing.expect_value(t, keymap_init(&k_prod, cfg), nil)
	defer keymap_destroy(&k_prod)
	testing.expect_value(t, keymap_init(&k_ref, cfg), nil)
	defer keymap_destroy(&k_ref)

	command_register(&k_prod, Command(1), {name = "c1"})
	command_register(&k_ref, Command(1), {name = "c1"})

	// Mix of duplicates, prefixes, printable errors, and warnings across 60 entries.
	specs: [60]Binding_Spec
	for i in 0 ..< len(specs) {
		switch i % 6 {
		case 0: specs[i] = {seq = "ctrl+a", command = Command(1), scope = ROOT}
		case 1: specs[i] = {seq = "ctrl+a ctrl+b", command = Command(1), scope = ROOT}
		case 2: specs[i] = {seq = "ctrl+a ctrl+c", command = Command(1), scope = ROOT}
		case 3: specs[i] = {seq = "shift+x", command = Command(1), scope = ROOT} // printable
		case 4: specs[i] = {seq = "ctrl+[", command = Command(1), scope = ROOT}  // warning
		case 5: specs[i] = {seq = "ctrl+z", command = Command(1), scope = ROOT}
		}
	}

	layers := [1]Layer{{source = .Default, name = "d", bindings = specs[:]}}
	expect_builds_equal(t, "tight_cap", &k_prod, &k_ref, .Linux, layers[:])
}
