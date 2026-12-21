package keymap

import "base:runtime"
import "core:mem"

keymap_init :: proc(k: ^Keymap, cfg: Config = DEFAULT_CONFIG, allocator := context.allocator) -> mem.Allocator_Error {
	max_cmds := cfg.max_commands if cfg.max_commands > 0 else DEFAULT_CONFIG.max_commands
	max_binds := cfg.max_bindings if cfg.max_bindings > 0 else DEFAULT_CONFIG.max_bindings
	max_probs := cfg.max_problems if cfg.max_problems > 0 else DEFAULT_CONFIG.max_problems
	msg_bytes := cfg.message_buf_bytes if cfg.message_buf_bytes > 0 else DEFAULT_CONFIG.message_buf_bytes
	bucket_cap := next_pow2(max(max_binds * 2, 16))

	k^ = {}
	k.allocator = allocator

	err: mem.Allocator_Error
	k.commands, err = make([]Command_Entry, max_cmds, allocator)
	if err != nil { keymap_destroy(k); return err }
	k.reg_errors, err = make([]Reg_Error, max_probs, allocator)
	if err != nil { keymap_destroy(k); return err }
	k.bindings, err = make([]Binding, max_binds, allocator)
	if err != nil { keymap_destroy(k); return err }
	k.staging, err = make([]Binding, max_binds, allocator)
	if err != nil { keymap_destroy(k); return err }
	k.staging_meta, err = make([]Staged_Meta, max_binds, allocator)
	if err != nil { keymap_destroy(k); return err }
	k.buckets, err = make([]Index_Bucket, bucket_cap, allocator)
	if err != nil { keymap_destroy(k); return err }
	k.problems, err = make([]Problem, max_probs, allocator)
	if err != nil { keymap_destroy(k); return err }
	k.msg_buf, err = make([]u8, msg_bytes, allocator)
	if err != nil { keymap_destroy(k); return err }

	return nil
}

keymap_destroy :: proc(k: ^Keymap) {
	if k.allocator.procedure == nil do return
	delete(k.commands, k.allocator)
	delete(k.reg_errors, k.allocator)
	delete(k.bindings, k.allocator)
	delete(k.staging, k.allocator)
	delete(k.staging_meta, k.allocator)
	delete(k.buckets, k.allocator)
	delete(k.problems, k.allocator)
	delete(k.msg_buf, k.allocator)
	k^ = {}
}

// command_register registers a command id with its metadata. Reused ids,
// COMMAND_NONE, or exceeding Config.max_commands are recorded and reported as
// Error problems by keymap_build (zero allocations).
command_register :: proc(k: ^Keymap, id: Command, info: Command_Info) {
	if id == COMMAND_NONE {
		record_reg_error(k, {.Zero_Id, id, info.name})
		return
	}
	for i in 0 ..< k.command_count {
		if k.commands[i].id == id {
			record_reg_error(k, {.Duplicate_Id, id, info.name})
			return
		}
	}
	if k.command_count >= len(k.commands) {
		record_reg_error(k, {.Capacity, id, info.name})
		return
	}
	k.commands[k.command_count] = {id = id, info = info}
	k.command_count += 1
}

@(private = "file")
record_reg_error :: proc(k: ^Keymap, e: Reg_Error) {
	if k.reg_error_count < len(k.reg_errors) {
		k.reg_errors[k.reg_error_count] = e
		k.reg_error_count += 1
	}
}

@(private)
command_find :: proc "contextless" (k: ^Keymap, id: Command) -> (Command_Info, bool) {
	if id == COMMAND_NONE do return {}, false
	for i in 0 ..< k.command_count {
		if k.commands[i].id == id {
			return k.commands[i].info, true
		}
	}
	return {}, false
}

// keymap_build validates all layers and builds the indexed keymap into k's
// pre-allocated buffers (zero heap allocations). If any Error-severity problem
// is found, no bindings are installed (k.binding_count = 0). Warnings do not
// reject the build.
keymap_build :: proc(k: ^Keymap, platform: Platform, layers: []Layer) -> []Problem {
	k.problem_count = 0
	k.msg_len = 0
	has_error := false

	// Report any registration errors from command_register.
	for i in 0 ..< k.reg_error_count {
		re := k.reg_errors[i]
		has_error = true
		switch re.kind {
		case .Zero_Id:
			emit_problem(k, .Unknown_Command, .Error, .Default, "", -1, {},
				"keymap: command id 0 is reserved (COMMAND_NONE); pick a non-zero Command id")
		case .Duplicate_Id:
			msg := fmt_dup_command(k, re.id, re.name)
			emit_problem(k, .Duplicate, .Error, .Default, "", -1, {}, msg)
		case .Capacity:
			msg := fmt_cmd_capacity(k)
			emit_problem(k, .Capacity, .Error, .Default, "", -1, {}, msg)
		}
	}

	staging_count := 0
	total_bindings := 0
	capacity_reported := false
	order_by_source: [Source]u32

	for layer in layers {
		for spec, entry_idx in layer.bindings {
			total_bindings += 1
			if staging_count >= len(k.staging) {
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

			entry_err := false

			// Check registered command for Run and Unbind.
			if spec.kind == .Run || spec.kind == .Unbind {
				if _, ok := command_find(k, spec.command); !ok {
					has_error = true
					entry_err = true
					msg := fmt_unknown_command(k, spec.command, layer.source, layer.name, entry_idx, spec.loc)
					emit_problem(k, .Unknown_Command, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
				}
			}

			// L5: reject any printable chord in the sequence.
			for ci in 0 ..< int(seq.len) {
				ch := seq.chords[ci]
				if chord_is_printable(ch, platform) {
					has_error = true
					entry_err = true
					msg := fmt_printable(k, ch, platform, spec.scope, layer.source, layer.name, entry_idx, spec.loc)
					emit_problem(k, .Printable, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
					break
				}
			}

			// Warnings apply only to Default and App layers; User is never warned.
			if !entry_err && layer.source != .User {
				for ci in 0 ..< int(seq.len) {
					ch := seq.chords[ci]
					if reserved, reason := chord_is_reserved(ch, platform); reserved {
						msg := fmt_reserved(k, ch, platform, reason, layer.source, layer.name, entry_idx, spec.loc)
						emit_problem(k, .Reserved, .Warning, layer.source, layer.name, entry_idx, spec.loc, msg)
					}
					if chord_is_layout_sensitive(ch) {
						msg := fmt_layout_sensitive(k, ch, platform, layer.source, layer.name, entry_idx, spec.loc)
						emit_problem(k, .Layout_Sensitive, .Warning, layer.source, layer.name, entry_idx, spec.loc, msg)
					}
					if chord_is_alt_letter(ch, platform) {
						msg := fmt_alt_letter(k, ch, platform, layer.source, layer.name, entry_idx, spec.loc)
						emit_problem(k, .Alt_Letter, .Warning, layer.source, layer.name, entry_idx, spec.loc, msg)
					}
				}
			}

			// Duplicate & Prefix checks within the same (scope, source).
			for pi in 0 ..< staging_count {
				prev := k.staging[pi]
				if prev.scope != spec.scope || prev.source != layer.source do continue
				prev_meta := k.staging_meta[pi]
				if sequence_equal(prev.seq, seq) {
					has_error = true
					entry_err = true
					msg := fmt_duplicate(k, seq, platform, spec.scope, layer.source,
						prev_meta.layer, prev_meta.entry_index, prev_meta.loc,
						layer.name, entry_idx, spec.loc)
					emit_problem(k, .Duplicate, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
				} else if sequence_is_proper_prefix(prev.seq, seq) {
					has_error = true
					entry_err = true
					msg := fmt_prefix(k, prev.seq, seq, platform, spec.scope, layer.source,
						prev_meta.layer, prev_meta.entry_index, prev_meta.loc,
						layer.name, entry_idx, spec.loc)
					emit_problem(k, .Prefix, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
				} else if sequence_is_proper_prefix(seq, prev.seq) {
					has_error = true
					entry_err = true
					msg := fmt_prefix(k, seq, prev.seq, platform, spec.scope, layer.source,
						layer.name, entry_idx, spec.loc,
						prev_meta.layer, prev_meta.entry_index, prev_meta.loc)
					emit_problem(k, .Prefix, .Error, layer.source, layer.name, entry_idx, spec.loc, msg)
				}
			}

			// Stage the binding so subsequent duplicate/prefix checks see it too.
			ord := order_by_source[layer.source]
			order_by_source[layer.source] = ord + 1
			k.staging[staging_count] = Binding {
				seq     = seq,
				kind    = spec.kind,
				command = spec.command,
				scope   = spec.scope,
				source  = layer.source,
				order   = ord,
			}
			k.staging_meta[staging_count] = Staged_Meta {
				layer       = layer.name,
				entry_index = entry_idx,
				loc         = spec.loc,
			}
			staging_count += 1
		}
	}

	if has_error {
		// Never install rejected bindings.
		k.binding_count = 0
		clear_buckets(k.buckets)
		return k.problems[:k.problem_count]
	}

	// Copy staged bindings to active table, sort by first chord, and build index.
	copy(k.bindings[:staging_count], k.staging[:staging_count])
	k.binding_count = staging_count
	sort_bindings_by_first_chord(k.bindings[:staging_count])
	build_first_chord_index(k)

	return k.problems[:k.problem_count]
}

// build_from_bindings builds k directly from pre-parsed Binding slices (used by
// tests and exhaustive verification without going through string parsing).
// Still enforces L9 validation (Unknown_Command, Printable, Duplicate, Prefix,
// Too_Long, Capacity) and never installs rejected bindings.
keymap_build_bindings :: proc(k: ^Keymap, platform: Platform, bindings: []Binding) -> []Problem {
	k.problem_count = 0
	k.msg_len = 0
	has_error := false

	for i in 0 ..< k.reg_error_count {
		re := k.reg_errors[i]
		has_error = true
		switch re.kind {
		case .Zero_Id:
			emit_problem(k, .Unknown_Command, .Error, .Default, "", -1, {}, "keymap: command id 0 is reserved")
		case .Duplicate_Id:
			msg := fmt_dup_command(k, re.id, re.name)
			emit_problem(k, .Duplicate, .Error, .Default, "", -1, {}, msg)
		case .Capacity:
			msg := fmt_cmd_capacity(k)
			emit_problem(k, .Capacity, .Error, .Default, "", -1, {}, msg)
		}
	}

	staging_count := 0
	capacity_reported := false
	order_by_source: [Source]u32

	for b, idx in bindings {
		if staging_count >= len(k.staging) {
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
				emit_problem(k, .Parse, .Error, b.source, "bindings", idx, {}, "keymap: empty sequence")
			}
			continue
		}
		if b.kind == .Run || b.kind == .Unbind {
			if _, ok := command_find(k, b.command); !ok {
				has_error = true
				msg := fmt_unknown_command(k, b.command, b.source, "bindings", idx, {})
				emit_problem(k, .Unknown_Command, .Error, b.source, "bindings", idx, {}, msg)
			}
		}
		for ci in 0 ..< int(b.seq.len) {
			ch := b.seq.chords[ci]
			if chord_is_printable(ch, platform) {
				has_error = true
				msg := fmt_printable(k, ch, platform, b.scope, b.source, "bindings", idx, {})
				emit_problem(k, .Printable, .Error, b.source, "bindings", idx, {}, msg)
				break
			}
		}
		for pi in 0 ..< staging_count {
			prev := k.staging[pi]
			if prev.scope != b.scope || prev.source != b.source do continue
			if sequence_equal(prev.seq, b.seq) {
				has_error = true
				emit_problem(k, .Duplicate, .Error, b.source, "bindings", idx, {}, "keymap: duplicate binding")
			} else if sequence_is_proper_prefix(prev.seq, b.seq) || sequence_is_proper_prefix(b.seq, prev.seq) {
				has_error = true
				emit_problem(k, .Prefix, .Error, b.source, "bindings", idx, {}, "keymap: prefix conflict")
			}
		}

		staged := b
		staged.order = order_by_source[b.source]
		order_by_source[b.source] += 1
		k.staging[staging_count] = staged
		staging_count += 1
	}

	if has_error {
		k.binding_count = 0
		clear_buckets(k.buckets)
		return k.problems[:k.problem_count]
	}

	copy(k.bindings[:staging_count], k.staging[:staging_count])
	k.binding_count = staging_count
	sort_bindings_by_first_chord(k.bindings[:staging_count])
	build_first_chord_index(k)
	return k.problems[:k.problem_count]
}

@(private = "file")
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
	if k.problem_count >= len(k.problems) do return
	k.problems[k.problem_count] = Problem {
		code        = code,
		severity    = severity,
		source      = source,
		layer       = layer,
		entry_index = entry_index,
		loc         = loc,
		message     = msg,
	}
	k.problem_count += 1
}

@(private = "file")
next_pow2 :: proc "contextless" (v: int) -> int {
	p := 1
	for p < v do p <<= 1
	return p
}

@(private = "file")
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

@(private = "file")
binding_first_chord_less :: proc "contextless" (a, b: Binding) -> bool {
	ca := a.seq.chords[0]
	cb := b.seq.chords[0]
	if ca.key != cb.key do return ca.key < cb.key
	ma := transmute(u8)ca.mods
	mb := transmute(u8)cb.mods
	if ma != mb do return ma < mb
	if a.source != b.source do return a.source < b.source
	return a.order < b.order
}

@(private = "file")
sort_bindings_by_first_chord :: proc "contextless" (bs: []Binding) {
	// Insertion sort: zero allocations, fast for keymap sizes (<= few thousand).
	// For larger arrays, Shell sort with Ciura gaps keeps O(n log n) with zero allocs.
	gaps := [?]int{701, 301, 132, 57, 23, 10, 4, 1}
	n := len(bs)
	for gap in gaps {
		if gap >= n do continue
		for i in gap ..< n {
			tmp := bs[i]
			j := i
			for j >= gap && binding_first_chord_less(tmp, bs[j - gap]) {
				bs[j] = bs[j - gap]
				j -= gap
			}
			bs[j] = tmp
		}
	}
}

@(private = "file")
build_first_chord_index :: proc "contextless" (k: ^Keymap) {
	clear_buckets(k.buckets)
	if k.binding_count == 0 do return
	mask := u64(len(k.buckets) - 1)
	i := 0
	for i < k.binding_count {
		ch := k.bindings[i].seq.chords[0]
		start := i
		for i < k.binding_count && k.bindings[i].seq.chords[0] == ch {
			i += 1
		}
		slot := int(chord_hash(ch) & mask)
		for k.buckets[slot].used {
			slot = (slot + 1) & int(mask)
		}
		k.buckets[slot] = Index_Bucket {
			chord = ch,
			start = u32(start),
			count = u32(i - start),
			used  = true,
		}
	}
}

// --- Zero-allocation diagnostic message formatting into k.msg_buf ---

@(private = "file")
msg_begin :: proc(k: ^Keymap) -> int {
	return k.msg_len
}

@(private = "file")
msg_str :: proc(k: ^Keymap, s: string) {
	k.msg_len = buf_append(k.msg_buf, k.msg_len, s)
}

@(private = "file")
msg_int :: proc(k: ^Keymap, v: int) {
	k.msg_len = buf_append_int(k.msg_buf, k.msg_len, v)
}

@(private = "file")
msg_end :: proc(k: ^Keymap, start: int) -> string {
	return string(k.msg_buf[start:k.msg_len])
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

@(private = "file")
fmt_dup_command :: proc(k: ^Keymap, id: Command, name: string) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: command id ")
	msg_int(k, int(id))
	if len(name) > 0 {
		msg_str(k, " (\"")
		msg_str(k, name)
		msg_str(k, "\")")
	}
	msg_str(k, " registered twice; use unique Command ids")
	return msg_end(k, s)
}

@(private = "file")
fmt_cmd_capacity :: proc(k: ^Keymap) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: more than ")
	msg_int(k, len(k.commands))
	msg_str(k, " commands; raise Config.max_commands")
	return msg_end(k, s)
}

@(private = "file")
fmt_bind_capacity :: proc(k: ^Keymap, count: int, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_int(k, count)
	msg_str(k, " bindings")
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, "; raise Config.max_bindings")
	return msg_end(k, s)
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
fmt_unknown_command :: proc(k: ^Keymap, id: Command, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	s := msg_begin(k)
	msg_str(k, "keymap: command ")
	msg_int(k, int(id))
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " is not registered; call command_register before keymap_build")
	return msg_end(k, s)
}

@(private = "file")
fmt_printable :: proc(k: ^Keymap, ch: Chord, platform: Platform, scope: Scope, source: Source, layer: string, entry_idx: int, loc: runtime.Source_Code_Location) -> string {
	tmp: [64]u8
	label := chord_format(ch, platform, tmp[:])
	s := msg_begin(k)
	msg_str(k, "keymap: ")
	msg_str(k, label)
	msg_str(k, " in scope ")
	msg_int(k, int(scope))
	msg_origin(k, source, layer, entry_idx, loc)
	msg_str(k, " types text; bind a chord with Ctrl, Alt or Super instead")
	return msg_end(k, s)
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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
	msg_int(k, int(scope))
	msg_str(k, ", first")
	msg_origin(k, source, prev_layer, prev_idx, prev_loc)
	msg_str(k, ", again")
	msg_origin(k, source, cur_layer, cur_idx, cur_loc)
	msg_str(k, "; remove one")
	return msg_end(k, s)
}

@(private = "file")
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
	msg_int(k, int(scope))
	msg_str(k, "; rebind one")
	return msg_end(k, s)
}
