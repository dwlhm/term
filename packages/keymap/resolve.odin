package keymap

// Compile-time mutant selector for contract verification.
// Empty in production (zero overhead). Valid mutants:
//   "no_depth", "no_source", "no_order", "no_disable", "no_unbind", "no_repeat", "no_prefix"
@(private)
MUTANT :: #config(KEYMAP_MUTANT, "")

@(private)
Precedence :: struct {
	depth:  int,
	source: Source,
	order:  u32,
}

@(private)
prec_less :: proc "contextless" (a, b: Precedence) -> bool {
	when MUTANT != "no_depth" {
		if a.depth != b.depth do return a.depth < b.depth
	}
	when MUTANT != "no_source" {
		if a.source != b.source do return a.source < b.source
	}
	when MUTANT != "no_order" {
		return a.order < b.order
	} else {
		return false
	}
}

@(private)
scope_depth :: proc "contextless" (scope: Scope, path: []Scope) -> (int, bool) {
	// Repeated scope in P uses its deepest occurrence (L1/L6).
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == scope do return i, true
	}
	return -1, false
}

@(private)
binding_precedence :: proc "contextless" (b: Binding, path: []Scope) -> (Precedence, bool) {
	d, ok := scope_depth(b.scope, path)
	if !ok do return {}, false
	// User binding at ROOT uses the deepest depth of P.
	if b.source == .User && b.scope == ROOT {
		d = len(path) - 1
	}
	return Precedence{depth = d, source = b.source, order = b.order}, true
}

@(private)
lookup_first_chord :: proc "contextless" (k: ^Keymap, ch: Chord) -> []Binding {
	impl := &k._impl
	if impl.binding_count == 0 || len(impl.buckets) == 0 do return nil
	mask := u64(len(impl.buckets) - 1)
	slot := int(chord_hash(ch) & mask)
	for _ in 0 ..< len(impl.buckets) {
		b := impl.buckets[slot]
		if !b.used do return nil
		if b.chord == ch {
			return impl.bindings[b.start : b.start + b.count]
		}
		slot = (slot + 1) & int(mask)
	}
	return nil
}

// resolver_reset clears any pending sequence (call when the focus path changes).
resolver_reset :: proc "contextless" (r: ^Resolver) {
	r.pending = {}
}

// resolve maps key event e against keymap k, focus scope path (must start with
// ROOT at index 0), and pending sequence r. Pure given (k, path, r.pending, e),
// no clock, zero allocations.
resolve :: proc "contextless" (k: ^Keymap, r: ^Resolver, path: []Scope, e: Key_Event) -> Result {
	assert_contextless(len(path) > 0 && path[0] == ROOT, "keymap.resolve: path must start with ROOT")

	// Step 1: release, modifier-only/unknown key, or repeat while pending -> Unhandled, state unchanged.
	if !e.down || e.key == K_UNKNOWN || key_is_modifier(e.key) {
		return Result{kind = .Unhandled}
	}
	when MUTANT != "no_repeat" {
		if e.repeat && r.pending.len > 0 {
			return Result{kind = .Unhandled}
		}
	}

	// Build s' = s + c.
	if r.pending.len >= MAX_SEQ {
		r.pending = {}
		return Result{kind = .Discarded}
	}
	s_prime := r.pending
	s_prime.chords[s_prime.len] = Chord{key = e.key, mods = e.mods}
	s_prime.len += 1

	// Step 2: candidates in bucket matching first chord.
	bucket := lookup_first_chord(k, s_prime.chords[0])
	if len(bucket) == 0 {
		if r.pending.len == 0 {
			return Result{kind = .Unhandled}
		}
		r.pending = {}
		return Result{kind = .Discarded}
	}

	// Step 3a: summarize exact-match Disables per source and detect any Unbind in K.
	has_disable: [Source]bool
	max_disable: [Source]Precedence
	has_unbind := false

	for b in bucket {
		if !sequence_is_prefix(s_prime, b.seq) do continue
		prec, in_path := binding_precedence(b, path)
		if !in_path do continue

		switch b.kind {
		case .Run:
		case .Unbind:
			has_unbind = true
		case .Disable:
			// Rev 85: Disable is a candidate only when d.seq == s'.
			if b.seq.len == s_prime.len {
				if !has_disable[b.source] || prec_less(max_disable[b.source], prec) {
					has_disable[b.source] = true
					max_disable[b.source] = prec
				}
			}
		}
	}

	// Step 3b & 5: find highest-precedence surviving Run candidate w.
	has_best := false
	best_binding: Binding
	best_prec: Precedence

	for b in bucket {
		if b.kind != .Run do continue
		if !sequence_is_prefix(s_prime, b.seq) do continue
		prec, in_path := binding_precedence(b, path)
		if !in_path do continue

		// Unbind(c) removes lower-precedence Run(c) with the same seq.
		when MUTANT != "no_unbind" {
			if has_unbind {
				unbound := false
				for u in bucket {
					if u.kind != .Unbind do continue
					if u.command != b.command || !sequence_equal(u.seq, b.seq) do continue
					uprec, u_in_path := binding_precedence(u, path)
					if !u_in_path do continue
					if prec_less(prec, uprec) {
						unbound = true
						break
					}
				}
				if unbound do continue
			}
		}

		// Disable d (seq == s') removes lower-precedence candidates with source <= d.source
		// (including longer sequences); stronger sources survive even when shallower.
		when MUTANT != "no_disable" {
			disabled := false
			for src in Source {
				if src < b.source do continue
				if has_disable[src] && prec_less(prec, max_disable[src]) {
					disabled = true
					break
				}
			}
			if disabled do continue
		}

		if !has_best || prec_less(best_prec, prec) {
			has_best = true
			best_binding = b
			best_prec = prec
		}
	}

	// Step 4 & 5: no surviving Run candidate.
	if !has_best {
		any_disable := false
		when MUTANT != "no_disable" {
			any_disable = has_disable[.Default] || has_disable[.App] || has_disable[.User]
		}
		if any_disable {
			r.pending = {}
			return Result{kind = .Unbound}
		}
		if r.pending.len == 0 {
			return Result{kind = .Unhandled}
		}
		r.pending = {}
		return Result{kind = .Discarded}
	}

	// Step 6: w.seq longer than s' -> Pending, save s'.
	when MUTANT != "no_prefix" {
		if best_binding.seq.len > s_prime.len {
			r.pending = s_prime
			return Result{kind = .Pending}
		}
	} else {
		if best_binding.seq.len > s_prime.len {
			r.pending = {}
			return Result{kind = .Unhandled}
		}
	}

	// Steps 7 & 8 always end in idle.
	r.pending = {}

	// Step 7: repeat on a non-repeatable command -> Ignored_Repeat.
	when MUTANT != "no_repeat" {
		if e.repeat {
			info, ok := command_find(k, best_binding.command)
			if !ok || !info.repeat {
				return Result{kind = .Ignored_Repeat}
			}
		}
	}

	// Step 8: Command(c, w.scope).
	return Result{kind = .Command, command = best_binding.command, scope = best_binding.scope}
}

// bindings_of returns the live sequences that actually trigger command c on
// path, ordered by precedence descending (highest first), deduplicated by
// Sequence. Performs no heap allocations.
bindings_of :: proc(k: ^Keymap, c: Command, path: []Scope, out: []Sequence) -> int {
	assert(len(path) > 0 && path[0] == ROOT, "keymap.bindings_of: path must start with ROOT")
	impl := &k._impl
	if len(out) == 0 || c == COMMAND_NONE || impl.binding_count == 0 do return 0

	count := 0
	for count < len(out) {
		found := false
		best_seq: Sequence
		best_prec: Precedence

		for i in 0 ..< impl.binding_count {
			b := impl.bindings[i]
			if b.kind != .Run || b.command != c do continue
			prec, in_path := binding_precedence(b, path)
			if !in_path do continue

			// Skip sequences already emitted.
			dup := false
			for j in 0 ..< count {
				if sequence_equal(out[j], b.seq) {
					dup = true
					break
				}
			}
			if dup do continue

			// Verify b.seq is actually live for c on path via resolve.
			if !sequence_triggers_command(k, b.seq, c, path) do continue

			if !found || prec_less(best_prec, prec) {
				found = true
				best_seq = b.seq
				best_prec = prec
			}
		}

		if !found do break
		out[count] = best_seq
		count += 1
	}

	return count
}

@(private = "file")
sequence_triggers_command :: proc(k: ^Keymap, seq: Sequence, c: Command, path: []Scope) -> bool {
	if seq.len == 0 do return false
	r: Resolver
	for i in 0 ..< int(seq.len) {
		ch := seq.chords[i]
		res := resolve(k, &r, path, Key_Event{key = ch.key, mods = ch.mods, down = true, repeat = false})
		if i < int(seq.len) - 1 {
			if res.kind != .Pending do return false
		} else {
			return res.kind == .Command && res.command == c
		}
	}
	return false
}
