package keymap

import "base:runtime"
import "core:mem"

keymap_init :: proc(k: ^Keymap, cfg: Config = DEFAULT_CONFIG, allocator := context.allocator) -> mem.Allocator_Error {
	if cfg.max_commands <= 0 || cfg.max_scopes <= 0 || cfg.max_bindings <= 0 || cfg.max_problems <= 0 || cfg.message_buf_bytes <= 0 {
		return .Invalid_Argument
	}
	max_cmds := cfg.max_commands
	max_scopes := cfg.max_scopes
	max_binds := cfg.max_bindings
	max_probs := cfg.max_problems
	msg_bytes := cfg.message_buf_bytes
	bucket_cap := next_pow2(max(max_binds * 2, 16))
	cmd_index_cap := next_pow2(max(max_cmds * 2, 16))
	scope_index_cap := next_pow2(max(max_scopes * 2, 16))

	k^ = {}
	impl := &k._impl
	impl.allocator = allocator

	err: mem.Allocator_Error
	impl.commands, err = make([]Command_Entry, max_cmds, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.cmd_index, err = make([]u32, cmd_index_cap, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.scopes, err = make([]Scope_Entry, max_scopes, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.scope_index, err = make([]u32, scope_index_cap, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.reg_errors, err = make([]Reg_Error, max_probs, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.bindings, err = make([]Binding, max_binds, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.staging, err = make([]Binding, max_binds, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.staging_meta, err = make([]Staged_Meta, max_binds, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.sorted_idx, err = make([]u32, max_binds, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.conflict_heap, err = make([]Conflict_Pair, max_probs, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.buckets, err = make([]Index_Bucket, bucket_cap, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.problems, err = make([]Problem, max_probs, allocator)
	if err != nil { keymap_destroy(k); return err }
	impl.msg_buf, err = make([]u8, msg_bytes, allocator)
	if err != nil { keymap_destroy(k); return err }

	// ROOT is pre-registered as "root".
	impl.scopes[0] = {id = ROOT, name = "root"}
	impl.scope_count = 1
	scope_index_insert(impl.scope_index, ROOT, 0)
	return nil
}

keymap_destroy :: proc(k: ^Keymap) {
	impl := &k._impl
	if impl.allocator.procedure == nil do return
	delete(impl.commands, impl.allocator)
	delete(impl.cmd_index, impl.allocator)
	delete(impl.scopes, impl.allocator)
	delete(impl.scope_index, impl.allocator)
	delete(impl.reg_errors, impl.allocator)
	delete(impl.bindings, impl.allocator)
	delete(impl.staging, impl.allocator)
	delete(impl.staging_meta, impl.allocator)
	delete(impl.sorted_idx, impl.allocator)
	delete(impl.conflict_heap, impl.allocator)
	delete(impl.buckets, impl.allocator)
	delete(impl.problems, impl.allocator)
	delete(impl.msg_buf, impl.allocator)
	k^ = {}
}

@(private = "file")
name_is_valid :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 do return false
	for i in 0 ..< len(name) {
		b := name[i]
		if (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '_' || b == '.' {
			continue
		}
		return false
	}
	return true
}

// command_register registers a command id with its metadata. Invalid names,
// reused ids or names, COMMAND_NONE, or exceeding Config.max_commands are
// recorded and reported as Error problems by keymap_build (zero allocations).
command_register :: proc(k: ^Keymap, id: Command, info: Command_Info) {
	impl := &k._impl
	if id == COMMAND_NONE {
		record_reg_error(k, {.Cmd_Zero_Id, u32(id), info.name})
		return
	}
	if _, exists := command_find(k, id); exists {
		record_reg_error(k, {.Cmd_Duplicate_Id, u32(id), info.name})
		return
	}
	if !name_is_valid(info.name) {
		record_reg_error(k, {.Cmd_Bad_Name, u32(id), info.name})
		return
	}
	for i in 0 ..< impl.command_count {
		if impl.commands[i].info.name == info.name {
			record_reg_error(k, {.Cmd_Duplicate_Name, u32(id), info.name})
			return
		}
	}
	if impl.command_count >= len(impl.commands) {
		record_reg_error(k, {.Cmd_Capacity, u32(id), info.name})
		return
	}
	idx := impl.command_count
	impl.commands[idx] = {id = id, info = info}
	impl.command_count = idx + 1
	cmd_index_insert(impl.cmd_index, id, idx)
}

// scope_register registers a scope id with its stable name (e.g. "text_field").
// ROOT is pre-registered as "root". SCOPE_NONE, invalid names, reused ids or
// names, or exceeding Config.max_scopes are recorded and reported as Error
// problems by keymap_build (zero allocations).
scope_register :: proc(k: ^Keymap, id: Scope, name: string) {
	impl := &k._impl
	if id == SCOPE_NONE {
		record_reg_error(k, {.Scope_None_Id, u32(id), name})
		return
	}
	if _, exists := scope_find(k, id); exists {
		record_reg_error(k, {.Scope_Duplicate_Id, u32(id), name})
		return
	}
	if !name_is_valid(name) {
		record_reg_error(k, {.Scope_Bad_Name, u32(id), name})
		return
	}
	for i in 0 ..< impl.scope_count {
		if impl.scopes[i].name == name {
			record_reg_error(k, {.Scope_Duplicate_Name, u32(id), name})
			return
		}
	}
	if impl.scope_count >= len(impl.scopes) {
		record_reg_error(k, {.Scope_Capacity, u32(id), name})
		return
	}
	idx := impl.scope_count
	impl.scopes[idx] = {id = id, name = name}
	impl.scope_count = idx + 1
	scope_index_insert(impl.scope_index, id, idx)
}

@(private = "file")
record_reg_error :: proc(k: ^Keymap, e: Reg_Error) {
	impl := &k._impl
	if impl.reg_error_count < len(impl.reg_errors) {
		impl.reg_errors[impl.reg_error_count] = e
		impl.reg_error_count += 1
	}
}

// command_registered reports whether command id has been registered on k.
command_registered :: proc "contextless" (k: ^Keymap, id: Command) -> bool {
	_, ok := command_find(k, id)
	return ok
}

// command_lookup looks up a registered command by its name (for config files).
command_lookup :: proc "contextless" (k: ^Keymap, name: string) -> (Command, bool) {
	if len(name) == 0 do return COMMAND_NONE, false
	impl := &k._impl
	for i in 0 ..< impl.command_count {
		if impl.commands[i].info.name == name {
			return impl.commands[i].id, true
		}
	}
	return COMMAND_NONE, false
}

// scope_lookup looks up a registered scope by its name (including "root").
// Returns (SCOPE_NONE, false) if not found (including empty name), never ROOT.
scope_lookup :: proc "contextless" (k: ^Keymap, name: string) -> (Scope, bool) {
	if len(name) == 0 do return SCOPE_NONE, false
	impl := &k._impl
	for i in 0 ..< impl.scope_count {
		if impl.scopes[i].name == name {
			return impl.scopes[i].id, true
		}
	}
	return SCOPE_NONE, false
}

// command_name returns the registered name for command id c in O(1) via the
// command id index, or ("", false) if c is COMMAND_NONE or not registered.
command_name :: proc "contextless" (k: ^Keymap, c: Command) -> (string, bool) {
	info, ok := command_find(k, c)
	if !ok do return "", false
	return info.name, true
}

// scope_name returns the registered name for scope id s in O(1) via the scope
// id index (ROOT -> "root"), or ("", false) if s is SCOPE_NONE or not registered.
scope_name :: proc "contextless" (k: ^Keymap, s: Scope) -> (string, bool) {
	return scope_find(k, s)
}

// command_list writes registered command ids into out in registration order,
// up to len(out), and returns the number written. Zero allocations.
command_list :: proc "contextless" (k: ^Keymap, out: []Command) -> int {
	impl := &k._impl
	n := min(impl.command_count, len(out))
	for i in 0 ..< n {
		out[i] = impl.commands[i].id
	}
	return n
}

// platform_host returns the Platform for ODIN_OS: .Darwin -> .Mac,
// .Windows -> .Windows, and all other targets -> .Linux.
platform_host :: proc "contextless" () -> Platform {
	when ODIN_OS == .Darwin {
		return .Mac
	} else when ODIN_OS == .Windows {
		return .Windows
	} else {
		return .Linux
	}
}

// keymap_problems returns the problems from the last keymap_build, or an empty
// slice before the first build.
keymap_problems :: proc "contextless" (k: ^Keymap) -> []Problem {
	impl := &k._impl
	return impl.problems[:impl.problem_count]
}

// keymap_ready reports whether keymap_build has succeeded with no Error-severity
// problem. False before the first build and after a failed build.
keymap_ready :: proc "contextless" (k: ^Keymap) -> bool {
	return k._impl.ready
}

@(private = "file")
u32_hash :: proc "contextless" (v: u32) -> u32 {
	x := v
	x = (x ~ (x >> 16)) * 0x45d9f3b
	x = (x ~ (x >> 16)) * 0x45d9f3b
	return x ~ (x >> 16)
}

@(private = "file")
cmd_index_insert :: proc "contextless" (table: []u32, id: Command, idx: int) {
	if len(table) == 0 do return
	mask := u32(len(table) - 1)
	slot := int(u32_hash(u32(id)) & mask)
	for table[slot] != 0 {
		slot = (slot + 1) & int(mask)
	}
	table[slot] = u32(idx + 1)
}

@(private = "file")
scope_index_insert :: proc "contextless" (table: []u32, id: Scope, idx: int) {
	if len(table) == 0 do return
	mask := u32(len(table) - 1)
	slot := int(u32_hash(u32(id)) & mask)
	for table[slot] != 0 {
		slot = (slot + 1) & int(mask)
	}
	table[slot] = u32(idx + 1)
}

@(private)
command_find :: proc "contextless" (k: ^Keymap, id: Command) -> (Command_Info, bool) {
	if id == COMMAND_NONE do return {}, false
	impl := &k._impl
	if len(impl.cmd_index) == 0 do return {}, false
	mask := u32(len(impl.cmd_index) - 1)
	slot := int(u32_hash(u32(id)) & mask)
	for {
		entry := impl.cmd_index[slot]
		if entry == 0 do return {}, false
		c := impl.commands[entry - 1]
		if c.id == id do return c.info, true
		slot = (slot + 1) & int(mask)
	}
}

@(private)
scope_find :: proc "contextless" (k: ^Keymap, id: Scope) -> (string, bool) {
	if id == SCOPE_NONE do return "", false
	impl := &k._impl
	if len(impl.scope_index) == 0 do return "", false
	mask := u32(len(impl.scope_index) - 1)
	slot := int(u32_hash(u32(id)) & mask)
	for {
		entry := impl.scope_index[slot]
		if entry == 0 do return "", false
		s := impl.scopes[entry - 1]
		if s.id == id do return s.name, true
		slot = (slot + 1) & int(mask)
	}
}

// keymap_build validates all layers and builds the indexed keymap into k's
// pre-allocated buffers (zero heap allocations). If any Error-severity problem
// is found, no bindings are installed and keymap_ready returns false. Warnings
// do not reject the build.
keymap_build :: proc(k: ^Keymap, platform: Platform, layers: []Layer) -> []Problem {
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

	return validate_and_install_staged(k, platform, staging_count, has_error)
}

// keymap_build_bindings stages pre-parsed Bindings and runs the exact same
// validation and installation path as keymap_build (zero heap allocations).
@(private)
keymap_build_bindings :: proc(k: ^Keymap, platform: Platform, bindings: []Binding) -> []Problem {
	impl := &k._impl
	impl.problem_count = 0
	impl.msg_len = 0
	has_error := false

	staging_count := 0
	capacity_reported := false
	order_by_source: [Source]u32

	for b, idx in bindings {
		if staging_count >= len(impl.staging) {
			has_error = true
			if !capacity_reported {
				capacity_reported = true
				msg := fmt_bind_capacity(k, idx + 1, b.source, "bindings", idx, {})
				emit_problem(k, .Capacity, .Error, b.source, "bindings", idx, {}, msg)
			}
			continue
		}
		if b.seq.len == 0 || int(b.seq.len) > MAX_SEQ {
			has_error = true
			if int(b.seq.len) > MAX_SEQ {
				msg := fmt_too_long(k, int(b.seq.len), b.source, "bindings", idx, {})
				emit_problem(k, .Too_Long, .Error, b.source, "bindings", idx, {}, msg)
			} else {
				msg := fmt_parse_error(k, "", Parse_Error{kind = .Empty}, b.source, "bindings", idx, {})
				emit_problem(k, .Parse, .Error, b.source, "bindings", idx, {}, msg)
			}
			continue
		}

		staged := b
		staged.order = order_by_source[b.source]
		order_by_source[b.source] += 1
		impl.staging[staging_count] = staged
		impl.staging_meta[staging_count] = Staged_Meta {
			layer       = "bindings",
			entry_index = idx,
		}
		staging_count += 1
	}

	return validate_and_install_staged(k, platform, staging_count, has_error)
}

// validate_and_install_staged is the single validation and installation path
// shared by keymap_build and keymap_build_bindings.
@(private = "file")
validate_and_install_staged :: proc(k: ^Keymap, platform: Platform, staging_count: int, pre_error: bool) -> []Problem {
	impl := &k._impl
	has_error := pre_error

	// Report any registration errors from command_register / scope_register.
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

	// Find all Duplicate & Prefix conflicts within the same (scope, source) in
	// O(n log n) via sorted staged indices + open-prefix stack, keeping the
	// earliest (cur, prev) pairs up to len(impl.conflict_heap) so emission order
	// matches the per-entry (i, pi) loop exactly.
	conflict_count := 0
	if staging_count > 1 {
		any_conflict: bool
		conflict_count, any_conflict = find_staged_conflicts(k, staging_count)
		if any_conflict do has_error = true
	}

	conflict_cursor := 0
	for i in 0 ..< staging_count {
		b := impl.staging[i]
		meta := impl.staging_meta[i]
		entry_err := false

		// Check registered scope.
		if _, ok := scope_find(k, b.scope); !ok {
			has_error = true
			entry_err = true
			msg := fmt_unknown_scope(k, b.scope, b.source, meta.layer, meta.entry_index, meta.loc)
			emit_problem(k, .Unknown_Scope, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
		}

		// Check registered command for Run and Unbind.
		if b.kind == .Run || b.kind == .Unbind {
			if _, ok := command_find(k, b.command); !ok {
				has_error = true
				entry_err = true
				msg := fmt_unknown_command(k, b.command, b.source, meta.layer, meta.entry_index, meta.loc)
				emit_problem(k, .Unknown_Command, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			}
		}

		// L5: reject any printable chord in the sequence.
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

		// Warnings apply only to Default and App layers; User is never warned.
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

		// Emit Duplicate & Prefix conflicts for entry i in ascending pi order.
		for conflict_cursor < conflict_count && int(impl.conflict_heap[conflict_cursor].cur) == i {
			pi := int(impl.conflict_heap[conflict_cursor].prev)
			conflict_cursor += 1
			prev := impl.staging[pi]
			prev_meta := impl.staging_meta[pi]
			if prev.seq.len == b.seq.len {
				msg := fmt_duplicate(k, b.seq, platform, b.scope, b.source,
					prev_meta.layer, prev_meta.entry_index, prev_meta.loc,
					meta.layer, meta.entry_index, meta.loc)
				emit_problem(k, .Duplicate, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			} else if prev.seq.len < b.seq.len {
				msg := fmt_prefix(k, prev.seq, b.seq, platform, b.scope, b.source,
					prev_meta.layer, prev_meta.entry_index, prev_meta.loc,
					meta.layer, meta.entry_index, meta.loc)
				emit_problem(k, .Prefix, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			} else {
				msg := fmt_prefix(k, b.seq, prev.seq, platform, b.scope, b.source,
					meta.layer, meta.entry_index, meta.loc,
					prev_meta.layer, prev_meta.entry_index, prev_meta.loc)
				emit_problem(k, .Prefix, .Error, b.source, meta.layer, meta.entry_index, meta.loc, msg)
			}
		}
	}

	if has_error {
		// Never install rejected bindings.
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
staged_index_less :: proc "contextless" (staging: []Binding, ia, ib: u32) -> bool {
	a := staging[ia]
	b := staging[ib]
	if a.scope != b.scope do return a.scope < b.scope
	if a.source != b.source do return a.source < b.source
	min_len := min(int(a.seq.len), int(b.seq.len))
	for i in 0 ..< min_len {
		ca := a.seq.chords[i]
		cb := b.seq.chords[i]
		if ca.key != cb.key do return ca.key < cb.key
		ma := transmute(u8)ca.mods
		mb := transmute(u8)cb.mods
		if ma != mb do return ma < mb
	}
	if a.seq.len != b.seq.len do return a.seq.len < b.seq.len
	return ia < ib
}

@(private = "file")
staged_insertion_sort :: proc "contextless" (staging: []Binding, idx: []u32) {
	for i in 1 ..< len(idx) {
		key := idx[i]
		j := i - 1
		for j >= 0 && staged_index_less(staging, key, idx[j]) {
			idx[j + 1] = idx[j]
			j -= 1
		}
		idx[j + 1] = key
	}
}

@(private = "file")
staged_heap_sift_down :: proc "contextless" (staging: []Binding, idx: []u32, root, n: int) {
	i := root
	for {
		left := i * 2 + 1
		if left >= n do break
		largest := left
		right := left + 1
		if right < n && staged_index_less(staging, idx[largest], idx[right]) {
			largest = right
		}
		if !staged_index_less(staging, idx[i], idx[largest]) do break
		idx[i], idx[largest] = idx[largest], idx[i]
		i = largest
	}
}

@(private = "file")
staged_heapsort :: proc "contextless" (staging: []Binding, idx: []u32) {
	n := len(idx)
	for i := n / 2 - 1; i >= 0; i -= 1 {
		staged_heap_sift_down(staging, idx, i, n)
	}
	for end := n - 1; end > 0; end -= 1 {
		idx[0], idx[end] = idx[end], idx[0]
		staged_heap_sift_down(staging, idx, 0, end)
	}
}

@(private = "file")
staged_introsort :: proc "contextless" (staging: []Binding, idx: []u32, depth_limit: int) {
	s := idx
	depth := depth_limit
	for len(s) > 16 {
		if depth == 0 {
			staged_heapsort(staging, s)
			return
		}
		depth -= 1

		// Median-of-three pivot at 0, mid, len-1.
		lo := 0
		hi := len(s) - 1
		mid := len(s) / 2
		if staged_index_less(staging, s[mid], s[lo]) do s[lo], s[mid] = s[mid], s[lo]
		if staged_index_less(staging, s[hi], s[lo]) do s[lo], s[hi] = s[hi], s[lo]
		if staged_index_less(staging, s[hi], s[mid]) do s[mid], s[hi] = s[hi], s[mid]
		pivot := s[mid]

		// Hoare partition.
		i := -1
		j := len(s)
		for {
			for {
				i += 1
				if !staged_index_less(staging, s[i], pivot) do break
			}
			for {
				j -= 1
				if !staged_index_less(staging, pivot, s[j]) do break
			}
			if i >= j do break
			s[i], s[j] = s[j], s[i]
		}

		// Recurse on smaller partition, loop on larger (O(log n) stack).
		left_len := j + 1
		right_len := len(s) - left_len
		if left_len < right_len {
			staged_introsort(staging, s[:left_len], depth)
			s = s[left_len:]
		} else {
			staged_introsort(staging, s[left_len:], depth)
			s = s[:left_len]
		}
	}
	staged_insertion_sort(staging, s)
}

@(private = "file")
sort_staged_indices :: proc "contextless" (staging: []Binding, idx: []u32) {
	n := len(idx)
	if n <= 1 do return
	depth := 0
	for m := n; m > 1; m >>= 1 {
		depth += 2
	}
	staged_introsort(staging, idx, depth)
}

@(private = "file")
conflict_pair_less :: proc "contextless" (a, b: Conflict_Pair) -> bool {
	if a.cur != b.cur do return a.cur < b.cur
	return a.prev < b.prev
}

@(private = "file")
conflict_heap_sift_down :: proc "contextless" (heap: []Conflict_Pair, root: int) {
	n := len(heap)
	i := root
	for {
		left := i * 2 + 1
		if left >= n do break
		largest := left
		right := left + 1
		if right < n && conflict_pair_less(heap[largest], heap[right]) {
			largest = right
		}
		if !conflict_pair_less(heap[i], heap[largest]) do break
		heap[i], heap[largest] = heap[largest], heap[i]
		i = largest
	}
}

@(private = "file")
conflict_heap_push :: proc "contextless" (heap: []Conflict_Pair, heap_len: ^int, pair: Conflict_Pair) {
	if len(heap) == 0 do return
	if heap_len^ < len(heap) {
		pos := heap_len^
		heap[pos] = pair
		heap_len^ = pos + 1
		for pos > 0 {
			parent := (pos - 1) >> 1
			if !conflict_pair_less(heap[parent], heap[pos]) do break
			heap[parent], heap[pos] = heap[pos], heap[parent]
			pos = parent
		}
		return
	}
	if conflict_pair_less(pair, heap[0]) {
		heap[0] = pair
		conflict_heap_sift_down(heap, 0)
	}
}

@(private = "file")
find_staged_conflicts :: proc "contextless" (k: ^Keymap, staging_count: int) -> (count: int, any_conflict: bool) {
	impl := &k._impl
	idx := impl.sorted_idx[:staging_count]
	for i in 0 ..< staging_count {
		idx[i] = u32(i)
	}
	sort_staged_indices(impl.staging[:staging_count], idx)

	Prefix_Run :: struct {
		start: int,
		end:   int,
		seq:   Sequence,
	}
	stack: [MAX_SEQ]Prefix_Run
	stack_len := 0

	heap := impl.conflict_heap
	heap_len := 0

	pos := 0
	for pos < staging_count {
		first_idx := idx[pos]
		first_b := impl.staging[first_idx]
		run_start := pos
		pos += 1
		for pos < staging_count {
			next_b := impl.staging[idx[pos]]
			if next_b.scope != first_b.scope || next_b.source != first_b.source || !sequence_equal(next_b.seq, first_b.seq) {
				break
			}
			pos += 1
		}
		run_end := pos

		if stack_len > 0 {
			top_b := impl.staging[idx[stack[0].start]]
			if top_b.scope != first_b.scope || top_b.source != first_b.source {
				stack_len = 0
			}
		}

		for stack_len > 0 && !sequence_is_proper_prefix(stack[stack_len - 1].seq, first_b.seq) {
			stack_len -= 1
		}

		// Duplicates within this equal-seq run (already ordered by staged index ascending).
		if run_end - run_start > 1 {
			any_conflict = true
			for b_pos in run_start + 1 ..< run_end {
				cur := idx[b_pos]
				if len(heap) > 0 && heap_len == len(heap) && cur > heap[0].cur {
					break
				}
				for a_pos in run_start ..< b_pos {
					prev := idx[a_pos]
					pair := Conflict_Pair{cur = cur, prev = prev}
					if len(heap) > 0 && heap_len == len(heap) && !conflict_pair_less(pair, heap[0]) {
						break
					}
					conflict_heap_push(heap, &heap_len, pair)
				}
			}
		}

		// Prefixes from the open-prefix stack against this run.
		for s in 0 ..< stack_len {
			any_conflict = true
			pr := stack[s]
			for p_pos in pr.start ..< pr.end {
				p_idx := idx[p_pos]
				if len(heap) > 0 && heap_len == len(heap) && p_idx > heap[0].cur {
					break
				}
				for c_pos in run_start ..< run_end {
					c_idx := idx[c_pos]
					if len(heap) > 0 && heap_len == len(heap) && c_idx > heap[0].cur {
						break
					}
					pair := Conflict_Pair{cur = c_idx, prev = p_idx} if p_idx < c_idx else Conflict_Pair{cur = p_idx, prev = c_idx}
					conflict_heap_push(heap, &heap_len, pair)
				}
			}
		}

		if int(first_b.seq.len) < MAX_SEQ {
			stack[stack_len] = Prefix_Run{start = run_start, end = run_end, seq = first_b.seq}
			stack_len += 1
		}
	}

	// Sort the retained max-heap into ascending (cur, prev) order in place.
	for end := heap_len - 1; end > 0; end -= 1 {
		heap[0], heap[end] = heap[end], heap[0]
		conflict_heap_sift_down(heap[:end], 0)
	}
	return heap_len, any_conflict
}

@(private)
emit_problem :: proc(
	k: ^Keymap,
	code: Problem_Code,
	severity: Severity,
	source: Source,
	layer: string,
	entry_index: int,
	loc: runtime.Source_Code_Location,
	msg: string,
) {
	impl := &k._impl
	if impl.problem_count >= len(impl.problems) do return
	impl.problems[impl.problem_count] = Problem {
		code        = code,
		severity    = severity,
		source      = source,
		layer       = layer,
		entry_index = entry_index,
		loc         = loc,
		message     = msg,
	}
	impl.problem_count += 1
}

@(private = "file")
next_pow2 :: proc "contextless" (v: int) -> int {
	p := 1
	for p < v do p <<= 1
	return p
}

@(private)
clear_buckets :: proc "contextless" (buckets: []Index_Bucket) {
	for i in 0 ..< len(buckets) {
		buckets[i] = {}
	}
}

@(private)
chord_hash :: proc "contextless" (c: Chord) -> u64 {
	x := (u64(c.key) << 8) | u64(transmute(u8)c.mods)
	// SplitMix64 finalizer.
	x = (x ~ (x >> 30)) * 0xbf58476d1ce4e5b9
	x = (x ~ (x >> 27)) * 0x94d049bb133111eb
	return x ~ (x >> 31)
}

// install_bindings_indexed groups staged bindings by their first chord into
// impl.bindings and populates impl.buckets in O(n) via a two-pass counting
// scatter (zero allocations).
@(private)
install_bindings_indexed :: proc "contextless" (k: ^Keymap, staging_count: int) {
	impl := &k._impl
	clear_buckets(impl.buckets)
	impl.binding_count = staging_count
	if staging_count == 0 do return

	mask := u64(len(impl.buckets) - 1)

	// Pass 1: count bindings per distinct first chord.
	for i in 0 ..< staging_count {
		ch := impl.staging[i].seq.chords[0]
		slot := int(chord_hash(ch) & mask)
		for impl.buckets[slot].used && impl.buckets[slot].chord != ch {
			slot = (slot + 1) & int(mask)
		}
		if !impl.buckets[slot].used {
			impl.buckets[slot] = Index_Bucket{chord = ch, used = true}
		}
		impl.buckets[slot].count += 1
	}

	// Prefix sum: assign contiguous start offsets in impl.bindings.
	cursor := u32(0)
	for i in 0 ..< len(impl.buckets) {
		if impl.buckets[i].used {
			impl.buckets[i].start = cursor
			cursor += impl.buckets[i].count
			impl.buckets[i].count = 0
		}
	}

	// Pass 2: scatter staged bindings directly into their bucket slices.
	for i in 0 ..< staging_count {
		b := impl.staging[i]
		ch := b.seq.chords[0]
		slot := int(chord_hash(ch) & mask)
		for impl.buckets[slot].chord != ch {
			slot = (slot + 1) & int(mask)
		}
		dst := impl.buckets[slot].start + impl.buckets[slot].count
		impl.bindings[dst] = b
		impl.buckets[slot].count += 1
	}
}

// --- Zero-allocation diagnostic message formatting into k._impl.msg_buf ---

@(private = "file")
msg_begin :: proc(k: ^Keymap) -> int {
	return k._impl.msg_len
}

@(private = "file")
msg_str :: proc(k: ^Keymap, s: string) {
	k._impl.msg_len = buf_append(k._impl.msg_buf, k._impl.msg_len, s)
}

@(private = "file")
msg_int :: proc(k: ^Keymap, v: int) {
	k._impl.msg_len = buf_append_int(k._impl.msg_buf, k._impl.msg_len, v)
}

@(private = "file")
msg_end :: proc(k: ^Keymap, start: int) -> string {
	return string(k._impl.msg_buf[start:k._impl.msg_len])
}

@(private = "file")
msg_scope :: proc(k: ^Keymap, scope: Scope) {
	if name, ok := scope_find(k, scope); ok {
		msg_str(k, name)
	} else {
		msg_str(k, "#")
		msg_int(k, int(scope))
	}
}

@(private = "file")
source_name :: proc "contextless" (s: Source) -> string {
	switch s {
	case .Default: return "Default"
	case .App:     return "App"
	case .User:    return "User"
	}
	return "Unknown"
}

@(private = "file")
msg_origin :: proc(k: ^Keymap, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) {
	msg_str(k, " (source ")
	msg_str(k, source_name(source))
	msg_str(k, ", layer \"")
	msg_str(k, layer)
	msg_str(k, "\" #")
	msg_int(k, entry_idx)
	if len(loc.file_path) > 0 && loc.line > 0 {
		msg_str(k, ", ")
		msg_str(k, loc.file_path)
		msg_str(k, ":")
		msg_int(k, int(loc.line))
	}
	msg_str(k, ")")
}

@(private)
fmt_dup_id :: proc(k: ^Keymap, kind_label: string, id: u32, name: string, type_name: string) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, kind_label)
	msg_str(k, " id ")
	msg_int(k, int(id))
	if len(name) > 0 {
		msg_str(k, " (\"")
		msg_str(k, name)
		msg_str(k, "\")")
	}
	msg_str(k, " registered twice; use unique ")
	msg_str(k, type_name)
	msg_str(k, " ids")
	return msg_end(k, s)
}

@(private)
fmt_bad_name :: proc(k: ^Keymap, kind_label: string, name: string) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, kind_label)
	msg_str(k, " name \"")
	msg_str(k, name)
	msg_str(k, "\" is invalid; use non-empty [a-z0-9_.]")
	return msg_end(k, s)
}

@(private)
fmt_dup_name :: proc(k: ^Keymap, kind_label: string, name: string) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, kind_label)
	msg_str(k, " name \"")
	msg_str(k, name)
	msg_str(k, "\" registered twice; use unique ")
	msg_str(k, kind_label)
	msg_str(k, " names")
	return msg_end(k, s)
}

@(private)
fmt_reg_capacity :: proc(k: ^Keymap, plural_label: string, cap_val: int, cfg_field: string) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: more than ")
	msg_int(k, cap_val)
	msg_str(k, " ")
	msg_str(k, plural_label)
	msg_str(k, "; raise ")
	msg_str(k, cfg_field)
	return msg_end(k, s)
}

@(private)
fmt_bind_capacity :: proc(k: ^Keymap, count: int, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_int(k, count)
	msg_str(k, " bindings")
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, "; raise Config.max_bindings")
	return msg_end(k, s)
}

@(private)
fmt_too_long :: proc(k: ^Keymap, count: int, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: sequence of ")
	msg_int(k, count)
	msg_str(k, " chords")
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, "; at most ")
	msg_int(k, MAX_SEQ)
	return msg_end(k, s)
}

@(private)
fmt_parse_error :: proc(k: ^Keymap, raw: string, perr: Parse_Error, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: \"")
	msg_str(k, raw)
	msg_str(k, "\"")
	msg_origin(k, source, layer, entry_idx, loc)
	switch perr.kind {
	case .None:
		msg_str(k, ": invalid chord")
	case .Empty:
		msg_str(k, ": empty sequence; specify at least one chord")
	case .Too_Long:
		msg_str(k, ": sequence too long")
	case .Unknown_Modifier:
		msg_str(k, ": unknown modifier \"")
		msg_str(k, perr.token)
		msg_str(k, "\"; use shift, ctrl, alt, super, cmd, or primary")
	case .Duplicate_Modifier:
		msg_str(k, ": duplicate modifier \"")
		msg_str(k, perr.token)
		msg_str(k, "\"; remove the duplicate")
	case .Unknown_Key:
		msg_str(k, ": unknown key \"")
		msg_str(k, perr.token)
		msg_str(k, "\"; check key name")
	case .Missing_Key:
		msg_str(k, ": missing key after '+'; add a key name")
	case .Modifier_As_Key:
		msg_str(k, ": modifier \"")
		msg_str(k, perr.token)
		msg_str(k, "\" cannot be bound alone; add a non-modifier key")
	}
	return msg_end(k, s)
}

@(private)
fmt_unknown_command :: proc(k: ^Keymap, id: Command, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: command ")
	msg_int(k, int(id))
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " is not registered; call command_register before keymap_build")
	return msg_end(k, s)
}

@(private)
fmt_unknown_scope :: proc(k: ^Keymap, id: Scope, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	s := msg_begin(k)
	if id == SCOPE_NONE {
		// SCOPE_NONE is what scope_lookup returns for an unknown name.
		msg_str(k, "keymap: scope SCOPE_NONE")
		msg_origin(k, source, layer, entry_idx, loc)
		msg_str(k, " came from a scope_lookup that found no scope; check the scope name and handle its ok result")
		return msg_end(k, s)
	}
	msg_str(k, "keymap: scope #")
	msg_int(k, int(id))
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " is not registered; call scope_register before keymap_build")
	return msg_end(k, s)
}

@(private)
fmt_printable :: proc(k: ^Keymap, ch: Chord, platform: Platform, scope: Scope, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	tmp: [64]u8
	label := chord_format(ch, platform, tmp[:])
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, label)
	msg_str(k, " in scope ")
	msg_scope(k, scope)
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " types text; bind a chord with Ctrl, Alt or Super instead")
	return msg_end(k, s)
}

@(private)
fmt_reserved :: proc(k: ^Keymap, ch: Chord, platform: Platform, reason: string, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	tmp: [64]u8
	label := chord_format(ch, platform, tmp[:])
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, label)
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " is a ")
	msg_str(k, reason)
	msg_str(k, "; pick another chord")
	return msg_end(k, s)
}

@(private)
fmt_layout_sensitive :: proc(k: ^Keymap, ch: Chord, platform: Platform, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	tmp: [64]u8
	label := chord_format(ch, platform, tmp[:])
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, label)
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " needs AltGr on some layouts; prefer a letter or a function key")
	return msg_end(k, s)
}

@(private)
fmt_alt_letter :: proc(k: ^Keymap, ch: Chord, platform: Platform, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	tmp: [64]u8
	label := chord_format(ch, platform, tmp[:])
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, label)
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " collides with access keys; use Ctrl")
	return msg_end(k, s)
}

@(private)
fmt_duplicate :: proc(
	k: ^Keymap,
	seq: Sequence,
	platform: Platform,
	scope: Scope,
	source: Source,
	prev_layer: string,
	prev_idx: int,
	prev_loc: runtime.Source_Code_Location,
	cur_layer: string,
	cur_idx: int,
	cur_loc: runtime.Source_Code_Location,
) -> string {
	tmp: [128]u8
	label := sequence_format(seq, platform, tmp[:])
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, label)
	msg_str(k, " bound twice in scope ")
	msg_scope(k, scope)
	msg_str(k, ", first")
	msg_origin(k, source, prev_layer, prev_idx, prev_loc)
	msg_str(k, ", again")
	msg_origin(k, source, cur_layer, cur_idx, cur_loc)
	msg_str(k, "; remove one")
	return msg_end(k, s)
}

@(private)
fmt_prefix :: proc(
	k: ^Keymap,
	short_seq, long_seq: Sequence,
	platform: Platform,
	scope: Scope,
	source: Source,
	short_layer: string,
	short_idx: int,
	short_loc: runtime.Source_Code_Location,
	long_layer: string,
	long_idx: int,
	long_loc: runtime.Source_Code_Location,
) -> string {
	tmp1: [128]u8
	tmp2: [128]u8
	l1 := sequence_format(short_seq, platform, tmp1[:])
	l2 := sequence_format(long_seq, platform, tmp2[:])
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, l1)
	msg_origin(k, source, short_layer, short_idx, short_loc)
	msg_str(k, " is a prefix of ")
	msg_str(k, l2)
	msg_origin(k, source, long_layer, long_idx, long_loc)
	msg_str(k, " in scope ")
	msg_scope(k, scope)
	msg_str(k, "; rebind one")
	return msg_end(k, s)
}
