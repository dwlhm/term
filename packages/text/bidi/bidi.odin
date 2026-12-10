package bidi

// Unicode Bidirectional Algorithm (UAX #9, Unicode 18.0.0).
// Single-paragraph level resolution (P2-P3, X1-X10, W1-W7, N0-N2, I1-I2, L1),
// visual reordering (L2), and Bidi_Mirroring_Glyph lookup (L4 helper).
// Zero heap allocations on the resolution and reordering paths.

import "core:mem"
import "core:unicode/utf8"

MAX_DEPTH :: 125
MAX_BRACKET_STACK :: 63

// Sentinel level for characters removed by rule X9 (RLE, LRE, RLO, LRO, PDF, BN).
LEVEL_REMOVED :: u8(0xFF)

Direction :: enum u8 {
	Auto_LTR,
	LTR,
	RTL,
}

Class :: enum u8 {
	L   = 0,
	R   = 1,
	AL  = 2,
	EN  = 3,
	ES  = 4,
	ET  = 5,
	AN  = 6,
	CS  = 7,
	NSM = 8,
	BN  = 9,
	B   = 10,
	S   = 11,
	WS  = 12,
	ON  = 13,
	LRE = 14,
	LRO = 15,
	RLE = 16,
	RLO = 17,
	PDF = 18,
	LRI = 19,
	RLI = 20,
	FSI = 21,
	PDI = 22,
}

Bracket_Type :: enum u8 {
	None,
	Open,
	Close,
}

Level_Run :: struct {
	start:           i32,
	end:             i32,
	next_run:        i32,
	level:           u8,
	is_continuation: bool,
}

Bracket_Pair :: struct {
	open_idx:  i32,
	close_idx: i32,
}

// Caller-supplied working buffers for zero-allocation bidi resolution.
// For a paragraph of N code points:
//   - orig_classes, classes, matching_pdi, run_of_char, runs, seq_indices: len >= N
//   - bracket_pairs: len >= N / 2
//   - runes: len >= N (required only by bidi_levels(text: string, ...))
Scratch :: struct {
	orig_classes:  []Class,
	classes:       []Class,
	runes:         []rune,
	matching_pdi:  []i32,
	run_of_char:   []i32,
	runs:          []Level_Run,
	seq_indices:   []i32,
	bracket_pairs: []Bracket_Pair,
}

// Convenience helper to allocate reusable scratch buffers once for up to `capacity` code points.
scratch_init :: proc(s: ^Scratch, capacity: int, allocator := context.allocator) -> mem.Allocator_Error {
	cap_n := max(capacity, 0)
	pair_cap := max(cap_n / 2, 1)
	s.orig_classes = make([]Class, cap_n, allocator) or_return
	s.classes = make([]Class, cap_n, allocator) or_return
	s.runes = make([]rune, cap_n, allocator) or_return
	s.matching_pdi = make([]i32, cap_n, allocator) or_return
	s.run_of_char = make([]i32, cap_n, allocator) or_return
	s.runs = make([]Level_Run, cap_n, allocator) or_return
	s.seq_indices = make([]i32, cap_n, allocator) or_return
	s.bracket_pairs = make([]Bracket_Pair, pair_cap, allocator) or_return
	return nil
}

scratch_destroy :: proc(s: ^Scratch, allocator := context.allocator) {
	delete(s.orig_classes, allocator)
	delete(s.classes, allocator)
	delete(s.runes, allocator)
	delete(s.matching_pdi, allocator)
	delete(s.run_of_char, allocator)
	delete(s.runs, allocator)
	delete(s.seq_indices, allocator)
	delete(s.bracket_pairs, allocator)
	s^ = {}
}

// Look up the UCD Bidi_Class of a Unicode scalar value.
bidi_class :: proc(cp: rune) -> Class {
	if cp < 0 || cp > 0x10FFFF {
		return .L
	}
	u := u32(cp)
	stage1 := BIDI_CLASS_STAGE1[u >> 8]
	return Class(BIDI_CLASS_STAGE2[int(stage1) * 256 + int(u & 0xFF)])
}

// Look up Bidi_Paired_Bracket and Bidi_Paired_Bracket_Type (BD16).
bidi_bracket :: proc(cp: rune) -> (paired: rune, kind: Bracket_Type) {
	lo := 0
	hi := len(BIDI_BRACKETS)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		e := BIDI_BRACKETS[mid]
		if e.cp < cp {
			lo = mid + 1
		} else if e.cp > cp {
			hi = mid
		} else {
			return e.paired, e.kind
		}
	}
	return 0, .None
}

// Look up Bidi_Mirroring_Glyph (rule L4 helper).
bidi_mirroring_glyph :: proc(cp: rune) -> (mirror: rune, ok: bool) {
	lo := 0
	hi := len(BIDI_MIRRORING)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		e := BIDI_MIRRORING[mid]
		if e.cp < cp {
			lo = mid + 1
		} else if e.cp > cp {
			hi = mid
		} else {
			return e.mirror, true
		}
	}
	return 0, false
}

// Resolve bidi embedding levels for a UTF-8 single-paragraph string.
// Writes one level per Unicode scalar value into `levels[:count]` (with LEVEL_REMOVED
// for X9-removed characters). Returns `ok = false` if `levels` or `scratch` is too small.
bidi_levels :: proc(
	text: string,
	base: Direction,
	levels: []u8,
	scratch: ^Scratch,
) -> (
	count: int,
	resolved_base: u8,
	ok: bool,
) {
	if len(text) == 0 {
		resolved_base = 1 if base == .RTL else 0
		return 0, resolved_base, true
	}
	if scratch == nil {
		return 0, 0, false
	}

	n := 0
	i := 0
	for i < len(text) {
		r, size := utf8.decode_rune_in_string(text[i:])
		if size <= 0 {
			size = 1
		}
		if n >= len(scratch.runes) || n >= len(levels) {
			return 0, 0, false
		}
		scratch.runes[n] = r
		n += 1
		i += size
	}

	resolved_base, ok = bidi_levels_runes(scratch.runes[:n], base, levels[:n], scratch)
	if !ok {
		return 0, 0, false
	}
	return n, resolved_base, true
}

// Resolve bidi embedding levels for a slice of Unicode scalar values.
bidi_levels_runes :: proc(
	runes: []rune,
	base: Direction,
	levels: []u8,
	scratch: ^Scratch,
) -> (
	resolved_base: u8,
	ok: bool,
) {
	n := len(runes)
	if n == 0 {
		return 1 if base == .RTL else 0, true
	}
	if !scratch_has_capacity(scratch, levels, n) {
		return 0, false
	}
	for r, i in runes {
		scratch.orig_classes[i] = bidi_class(r)
	}
	return resolve_paragraph(scratch.orig_classes[:n], runes, base, levels[:n], scratch), true
}

// Resolve bidi embedding levels directly from a sequence of Bidi_Class values
// (no code points / paired brackets). Used by BidiTest.txt conformance tests.
bidi_levels_classes :: proc(
	classes: []Class,
	base: Direction,
	levels: []u8,
	scratch: ^Scratch,
) -> (
	resolved_base: u8,
	ok: bool,
) {
	n := len(classes)
	if n == 0 {
		return 1 if base == .RTL else 0, true
	}
	if !scratch_has_capacity(scratch, levels, n) {
		return 0, false
	}
	copy(scratch.orig_classes[:n], classes)
	return resolve_paragraph(scratch.orig_classes[:n], nil, base, levels[:n], scratch), true
}

// Rule L2: compute visual left-to-right ordering of logical indices from resolved levels.
// Characters with level == LEVEL_REMOVED are omitted from `order`.
// Returns the number of entries written to `order` and `ok = false` if `len(order)` is too small.
bidi_reorder :: proc(levels: []u8, order: []i32) -> (count: int, ok: bool) {
	max_level: u8 = 0
	min_odd_level: u8 = 255
	count = 0

	for lvl, i in levels {
		if lvl == LEVEL_REMOVED {
			continue
		}
		if count >= len(order) {
			return 0, false
		}
		order[count] = i32(i)
		count += 1
		if lvl > max_level {
			max_level = lvl
		}
		if (lvl & 1) == 1 && lvl < min_odd_level {
			min_odd_level = lvl
		}
	}

	if count == 0 || min_odd_level == 255 {
		return count, true
	}

	// Rule L2: From the highest level found in the text to the lowest odd level on each line,
	// reverse any contiguous sequence of characters that are at that level or higher.
	for level := int(max_level); level >= int(min_odd_level); level -= 1 {
		i := 0
		for i < count {
			if int(levels[order[i]]) < level {
				i += 1
				continue
			}
			start := i
			for i < count && int(levels[order[i]]) >= level {
				i += 1
			}
			lo := start
			hi := i - 1
			for lo < hi {
				order[lo], order[hi] = order[hi], order[lo]
				lo += 1
				hi -= 1
			}
		}
	}

	return count, true
}

@(private = "file")
scratch_has_capacity :: proc(s: ^Scratch, levels: []u8, n: int) -> bool {
	if s == nil || len(levels) < n {
		return false
	}
	if len(s.orig_classes) < n ||
	   len(s.classes) < n ||
	   len(s.matching_pdi) < n ||
	   len(s.run_of_char) < n ||
	   len(s.runs) < n ||
	   len(s.seq_indices) < n ||
	   len(s.bracket_pairs) < n / 2 {
		return false
	}
	return true
}

@(private = "file")
Override_Status :: enum u8 {
	Neutral,
	LTR,
	RTL,
}

@(private = "file")
Directional_Status :: struct {
	level:          u8,
	override:       Override_Status,
	isolate_status: bool,
}

@(private = "file")
resolve_paragraph :: proc(
	orig_classes: []Class,
	runes: []rune,
	base: Direction,
	levels: []u8,
	scratch: ^Scratch,
) -> u8 {
	n := len(orig_classes)
	classes := scratch.classes[:n]
	matching_pdi := scratch.matching_pdi[:n]
	run_of_char := scratch.run_of_char[:n]
	runs := scratch.runs[:n]
	seq_indices := scratch.seq_indices[:n]

	// Rules P2-P3: Determine paragraph embedding level.
	paragraph_level: u8
	switch base {
	case .LTR:
		paragraph_level = 0
	case .RTL:
		paragraph_level = 1
	case .Auto_LTR:
		paragraph_level = find_first_strong_level(orig_classes, 0, n)
	}

	// BD9: Precompute matching PDI index for every isolate initiator using seq_indices as stack.
	for i in 0 ..< n {
		matching_pdi[i] = -1
	}
	iso_stack_len := 0
	for i in 0 ..< n {
		c := orig_classes[i]
		if c == .LRI || c == .RLI || c == .FSI {
			seq_indices[iso_stack_len] = i32(i)
			iso_stack_len += 1
		} else if c == .PDI {
			if iso_stack_len > 0 {
				iso_stack_len -= 1
				open_pos := seq_indices[iso_stack_len]
				matching_pdi[open_pos] = i32(i)
			}
		}
	}

	// Rule X1: Initialize directional status stack and counters.
	status_stack: [MAX_DEPTH + 2]Directional_Status
	stack_len := 1
	status_stack[0] = Directional_Status{
		level          = paragraph_level,
		override       = .Neutral,
		isolate_status = false,
	}
	overflow_isolate_count := 0
	overflow_embedding_count := 0
	valid_isolate_count := 0

	copy(classes, orig_classes)

	// Rules X2-X9: Compute explicit embedding levels and overrides.
	for i in 0 ..< n {
		c := orig_classes[i]
		cur := status_stack[stack_len - 1]

		switch c {
		case .RLE:
			// Rule X2
			next_level := least_greater_odd(cur.level)
			if next_level <= MAX_DEPTH && overflow_isolate_count == 0 && overflow_embedding_count == 0 {
				status_stack[stack_len] = Directional_Status{
					level          = next_level,
					override       = .Neutral,
					isolate_status = false,
				}
				stack_len += 1
			} else if overflow_isolate_count == 0 {
				overflow_embedding_count += 1
			}
			// Rule X9
			levels[i] = LEVEL_REMOVED

		case .LRE:
			// Rule X3
			next_level := least_greater_even(cur.level)
			if next_level <= MAX_DEPTH && overflow_isolate_count == 0 && overflow_embedding_count == 0 {
				status_stack[stack_len] = Directional_Status{
					level          = next_level,
					override       = .Neutral,
					isolate_status = false,
				}
				stack_len += 1
			} else if overflow_isolate_count == 0 {
				overflow_embedding_count += 1
			}
			// Rule X9
			levels[i] = LEVEL_REMOVED

		case .RLO:
			// Rule X4
			next_level := least_greater_odd(cur.level)
			if next_level <= MAX_DEPTH && overflow_isolate_count == 0 && overflow_embedding_count == 0 {
				status_stack[stack_len] = Directional_Status{
					level          = next_level,
					override       = .RTL,
					isolate_status = false,
				}
				stack_len += 1
			} else if overflow_isolate_count == 0 {
				overflow_embedding_count += 1
			}
			// Rule X9
			levels[i] = LEVEL_REMOVED

		case .LRO:
			// Rule X5
			next_level := least_greater_even(cur.level)
			if next_level <= MAX_DEPTH && overflow_isolate_count == 0 && overflow_embedding_count == 0 {
				status_stack[stack_len] = Directional_Status{
					level          = next_level,
					override       = .LTR,
					isolate_status = false,
				}
				stack_len += 1
			} else if overflow_isolate_count == 0 {
				overflow_embedding_count += 1
			}
			// Rule X9
			levels[i] = LEVEL_REMOVED

		case .RLI, .LRI, .FSI:
			// Rules X5a (RLI), X5b (LRI), X5c (FSI)
			levels[i] = cur.level
			if cur.override == .LTR {
				classes[i] = .L
			} else if cur.override == .RTL {
				classes[i] = .R
			}

			is_rtl := false
			if c == .RLI {
				is_rtl = true
			} else if c == .FSI {
				pdi := matching_pdi[i]
				end_pos := int(pdi) if pdi >= 0 else n
				is_rtl = find_first_strong_level(orig_classes, i + 1, end_pos) == 1
			}

			next_level := least_greater_odd(cur.level) if is_rtl else least_greater_even(cur.level)
			if next_level <= MAX_DEPTH && overflow_isolate_count == 0 && overflow_embedding_count == 0 {
				valid_isolate_count += 1
				status_stack[stack_len] = Directional_Status{
					level          = next_level,
					override       = .Neutral,
					isolate_status = true,
				}
				stack_len += 1
			} else {
				overflow_isolate_count += 1
			}

		case .PDI:
			// Rule X6a
			if overflow_isolate_count > 0 {
				overflow_isolate_count -= 1
			} else if valid_isolate_count > 0 {
				overflow_embedding_count = 0
				for !status_stack[stack_len - 1].isolate_status {
					stack_len -= 1
				}
				stack_len -= 1
				valid_isolate_count -= 1
			}
			new_cur := status_stack[stack_len - 1]
			levels[i] = new_cur.level
			if new_cur.override == .LTR {
				classes[i] = .L
			} else if new_cur.override == .RTL {
				classes[i] = .R
			}

		case .PDF:
			// Rule X7
			if overflow_isolate_count == 0 {
				if overflow_embedding_count > 0 {
					overflow_embedding_count -= 1
				} else if !cur.isolate_status && stack_len >= 2 {
					stack_len -= 1
				}
			}
			// Rule X9
			levels[i] = LEVEL_REMOVED

		case .B:
			// Rule X8
			levels[i] = paragraph_level
			stack_len = 1
			status_stack[0] = Directional_Status{
				level          = paragraph_level,
				override       = .Neutral,
				isolate_status = false,
			}
			overflow_isolate_count = 0
			overflow_embedding_count = 0
			valid_isolate_count = 0

		case .BN:
			// Rule X9
			levels[i] = LEVEL_REMOVED

		case .L, .R, .AL, .EN, .ES, .ET, .AN, .CS, .NSM, .S, .WS, .ON:
			// Rule X6
			levels[i] = cur.level
			if cur.override == .LTR {
				classes[i] = .L
			} else if cur.override == .RTL {
				classes[i] = .R
			}
		}
	}

	// Rule X10 / BD7: Partition remaining (non-X9) characters into maximal level runs.
	run_count := 0
	for i in 0 ..< n {
		if levels[i] == LEVEL_REMOVED {
			run_of_char[i] = -1
			continue
		}
		if run_count > 0 && runs[run_count - 1].level == levels[i] {
			runs[run_count - 1].end = i32(i) + 1
			run_of_char[i] = i32(run_count - 1)
		} else {
			runs[run_count] = Level_Run{
				start           = i32(i),
				end             = i32(i) + 1,
				next_run        = -1,
				level           = levels[i],
				is_continuation = false,
			}
			run_of_char[i] = i32(run_count)
			run_count += 1
		}
	}

	// Rule X10 / BD13: Chain level runs into isolating run sequences.
	for r in 0 ..< run_count {
		last_idx := int(runs[r].end) - 1
		oc := orig_classes[last_idx]
		if oc == .LRI || oc == .RLI || oc == .FSI {
			pdi := matching_pdi[last_idx]
			if pdi >= 0 {
				next_r := run_of_char[pdi]
				if next_r >= 0 && next_r != i32(r) && runs[next_r].start == pdi {
					runs[r].next_run = next_r
					runs[next_r].is_continuation = true
				}
			}
		}
	}

	// Rule X10: Process each isolating run sequence through W1-W7, N0-N2, and I1-I2.
	for r in 0 ..< run_count {
		if runs[r].is_continuation {
			continue
		}

		// Collect non-removed character indices belonging to this isolating run sequence.
		seq_len := 0
		cur_r := i32(r)
		for cur_r >= 0 {
			run := runs[cur_r]
			for idx := int(run.start); idx < int(run.end); idx += 1 {
				if levels[idx] != LEVEL_REMOVED {
					seq_indices[seq_len] = i32(idx)
					seq_len += 1
				}
			}
			cur_r = run.next_run
		}
		if seq_len == 0 {
			continue
		}

		seq := seq_indices[:seq_len]
		seq_level := runs[r].level

		// Rule X10: Determine sos and eos for this isolating run sequence using explicit run levels.
		prev_level := paragraph_level
		for j := int(seq[0]) - 1; j >= 0; j -= 1 {
			if run_of_char[j] >= 0 {
				prev_level = runs[run_of_char[j]].level
				break
			}
		}
		sos := Class.R if (max(seq_level, prev_level) & 1) == 1 else Class.L

		last_char := int(seq[seq_len - 1])
		last_orig := orig_classes[last_char]
		succ_level := paragraph_level
		if last_orig != .LRI && last_orig != .RLI && last_orig != .FSI {
			for j := last_char + 1; j < n; j += 1 {
				if run_of_char[j] >= 0 {
					succ_level = runs[run_of_char[j]].level
					break
				}
			}
		}
		eos := Class.R if (max(seq_level, succ_level) & 1) == 1 else Class.L

		resolve_weak_types(seq, classes, sos)
		resolve_neutral_types(seq, orig_classes, classes, runes, seq_level, sos, eos, scratch.bracket_pairs)
		resolve_implicit_levels(seq, classes, levels, seq_level)
	}

	// Rule L1: Reset levels of segment separators, paragraph separators, and
	// whitespace/isolate formatting characters preceding them or at end of line.
	reset_ws := true
	for i := n - 1; i >= 0; i -= 1 {
		if levels[i] == LEVEL_REMOVED {
			continue
		}
		oc := orig_classes[i]
		if oc == .B || oc == .S {
			levels[i] = paragraph_level
			reset_ws = true
		} else if reset_ws && (oc == .WS || oc == .FSI || oc == .LRI || oc == .RLI || oc == .PDI) {
			levels[i] = paragraph_level
		} else {
			reset_ws = false
		}
	}

	return paragraph_level
}

// Rules P2-P3 (also used by X5c for FSI).
@(private = "file")
find_first_strong_level :: proc(orig_classes: []Class, start, end: int) -> u8 {
	isolate_depth := 0
	for i := start; i < end; i += 1 {
		c := orig_classes[i]
		switch c {
		case .LRI, .RLI, .FSI:
			isolate_depth += 1
		case .PDI:
			if isolate_depth > 0 {
				isolate_depth -= 1
			}
		case .L:
			if isolate_depth == 0 {
				return 0
			}
		case .R, .AL:
			if isolate_depth == 0 {
				return 1
			}
		case .EN, .ES, .ET, .AN, .CS, .NSM, .BN, .B, .S, .WS, .ON, .LRE, .LRO, .RLE, .RLO, .PDF:
		}
	}
	return 0
}

@(private = "file")
least_greater_odd :: proc(level: u8) -> u8 {
	return (level + 1) | 1
}

@(private = "file")
least_greater_even :: proc(level: u8) -> u8 {
	return (level + 2) & ~u8(1)
}

// Rules W1-W7: Resolving weak types within an isolating run sequence.
@(private = "file")
resolve_weak_types :: proc(seq: []i32, classes: []Class, sos: Class) {
	seq_len := len(seq)

	// Rule W1: Examine each NSM.
	prev := sos
	for k in 0 ..< seq_len {
		idx := seq[k]
		if classes[idx] == .NSM {
			if prev == .LRI || prev == .RLI || prev == .FSI || prev == .PDI {
				classes[idx] = .ON
			} else {
				classes[idx] = prev
			}
		}
		prev = classes[idx]
	}

	// Rule W2: Change EN to AN if the last strong type was AL.
	last_strong := sos
	for k in 0 ..< seq_len {
		idx := seq[k]
		c := classes[idx]
		if c == .L || c == .R || c == .AL {
			last_strong = c
		} else if c == .EN && last_strong == .AL {
			classes[idx] = .AN
		}
	}

	// Rule W3: Change all ALs to R.
	for k in 0 ..< seq_len {
		idx := seq[k]
		if classes[idx] == .AL {
			classes[idx] = .R
		}
	}

	// Rule W4: Single ES between ENs -> EN; single CS between two ENs or two ANs -> that type.
	for k := 1; k < seq_len - 1; k += 1 {
		idx := seq[k]
		c := classes[idx]
		if c == .ES {
			if classes[seq[k - 1]] == .EN && classes[seq[k + 1]] == .EN {
				classes[idx] = .EN
			}
		} else if c == .CS {
			p := classes[seq[k - 1]]
			nx := classes[seq[k + 1]]
			if (p == .EN && nx == .EN) || (p == .AN && nx == .AN) {
				classes[idx] = p
			}
		}
	}

	// Rule W5: Sequence of ETs adjacent to EN changes to EN.
	k := 0
	for k < seq_len {
		if classes[seq[k]] != .ET {
			k += 1
			continue
		}
		start := k
		for k < seq_len && classes[seq[k]] == .ET {
			k += 1
		}
		end := k
		adj_en := (start > 0 && classes[seq[start - 1]] == .EN) || (end < seq_len && classes[seq[end]] == .EN)
		if adj_en {
			for j := start; j < end; j += 1 {
				classes[seq[j]] = .EN
			}
		}
	}

	// Rule W6: Remaining ES, ET, CS change to ON.
	for j in 0 ..< seq_len {
		idx := seq[j]
		c := classes[idx]
		if c == .ES || c == .ET || c == .CS {
			classes[idx] = .ON
		}
	}

	// Rule W7: Change EN to L if the last strong type was L.
	last_strong = sos
	for j in 0 ..< seq_len {
		idx := seq[j]
		c := classes[idx]
		if c == .L || c == .R {
			last_strong = c
		} else if c == .EN && last_strong == .L {
			classes[idx] = .L
		}
	}
}

// Rules N0-N2: Resolving neutral and isolate formatting types.
@(private = "file")
resolve_neutral_types :: proc(
	seq: []i32,
	orig_classes: []Class,
	classes: []Class,
	runes: []rune,
	seq_level: u8,
	sos: Class,
	eos: Class,
	bracket_pairs: []Bracket_Pair,
) {
	seq_len := len(seq)
	embed_dir := Class.R if (seq_level & 1) == 1 else Class.L
	opp_dir := Class.L if embed_dir == .R else Class.R

	// Rule N0 (BD16): Resolve paired brackets when code points are available.
	if len(runes) > 0 {
		Stack_Entry :: struct {
			seq_idx: i32,
			paired:  rune,
		}
		stack: [MAX_BRACKET_STACK]Stack_Entry
		stack_len := 0
		pair_count := 0

		for k in 0 ..< seq_len {
			idx := seq[k]
			if classes[idx] != .ON {
				continue
			}
			r := runes[idx]
			paired, btype := bidi_bracket(r)
			if btype == .Open {
				if stack_len == MAX_BRACKET_STACK {
					// BD16: Stop processing if the stack of 63 elements is full.
					break
				}
				stack[stack_len] = Stack_Entry{
					seq_idx = i32(k),
					paired  = normalize_bracket(paired),
				}
				stack_len += 1
			} else if btype == .Close {
				r_norm := normalize_bracket(r)
				for s := stack_len - 1; s >= 0; s -= 1 {
					if stack[s].paired == r_norm {
						bracket_pairs[pair_count] = Bracket_Pair{
							open_idx  = stack[s].seq_idx,
							close_idx = i32(k),
						}
						pair_count += 1
						stack_len = s
						break
					}
				}
			}
		}

		// Sort pairs by opening bracket position (insertion sort, zero allocations).
		for i := 1; i < pair_count; i += 1 {
			key := bracket_pairs[i]
			j := i - 1
			for j >= 0 && bracket_pairs[j].open_idx > key.open_idx {
				bracket_pairs[j + 1] = bracket_pairs[j]
				j -= 1
			}
			bracket_pairs[j + 1] = key
		}

		for p in 0 ..< pair_count {
			open_pos := int(bracket_pairs[p].open_idx)
			close_pos := int(bracket_pairs[p].close_idx)

			found_embed := false
			found_opp := false
			for k := open_pos + 1; k < close_pos; k += 1 {
				st, is_strong := strong_type_for_n0(classes[seq[k]])
				if !is_strong {
					continue
				}
				if st == embed_dir {
					found_embed = true
					break
				} else if st == opp_dir {
					found_opp = true
				}
			}

			resolved_dir: Class
			has_resolved := false
			if found_embed {
				// Rule N0b
				resolved_dir = embed_dir
				has_resolved = true
			} else if found_opp {
				// Rule N0c
				ctx_dir := sos
				for k := open_pos - 1; k >= 0; k -= 1 {
					if st, ok := strong_type_for_n0(classes[seq[k]]); ok {
						ctx_dir = st
						break
					}
				}
				resolved_dir = ctx_dir
				has_resolved = true
			}

			if has_resolved {
				classes[seq[open_pos]] = resolved_dir
				classes[seq[close_pos]] = resolved_dir
				// N0: Any original NSM immediately following a resolved bracket takes the same type.
				for k := open_pos + 1; k < seq_len && orig_classes[seq[k]] == .NSM; k += 1 {
					classes[seq[k]] = resolved_dir
				}
				for k := close_pos + 1; k < seq_len && orig_classes[seq[k]] == .NSM; k += 1 {
					classes[seq[k]] = resolved_dir
				}
			}
		}
	}

	// Rule N1: Sequences of neutrals between identical strong types take that strong type.
	k := 0
	for k < seq_len {
		if !is_ni(classes[seq[k]]) {
			k += 1
			continue
		}
		start := k
		for k < seq_len && is_ni(classes[seq[k]]) {
			k += 1
		}
		end := k

		prev_strong := sos
		if start > 0 {
			if st, ok := strong_type_for_n0(classes[seq[start - 1]]); ok {
				prev_strong = st
			}
		}
		next_strong := eos
		if end < seq_len {
			if st, ok := strong_type_for_n0(classes[seq[end]]); ok {
				next_strong = st
			}
		}

		if prev_strong == next_strong {
			for j := start; j < end; j += 1 {
				classes[seq[j]] = prev_strong
			}
		}
	}

	// Rule N2: Remaining neutrals take the embedding direction.
	for j in 0 ..< seq_len {
		idx := seq[j]
		if is_ni(classes[idx]) {
			classes[idx] = embed_dir
		}
	}
}

// Rules I1-I2: Resolving implicit levels.
@(private = "file")
resolve_implicit_levels :: proc(seq: []i32, classes: []Class, levels: []u8, seq_level: u8) {
	is_odd := (seq_level & 1) == 1
	for idx in seq {
		c := classes[idx]
		if !is_odd {
			// Rule I1 (even embedding level)
			if c == .R {
				levels[idx] = seq_level + 1
			} else if c == .AN || c == .EN {
				levels[idx] = seq_level + 2
			}
		} else {
			// Rule I2 (odd embedding level)
			if c == .L || c == .EN || c == .AN {
				levels[idx] = seq_level + 1
			}
		}
	}
}

// BD16 canonical equivalence for paired brackets: U+2329 <-> U+3008, U+232A <-> U+3009.
@(private = "file")
normalize_bracket :: proc(cp: rune) -> rune {
	switch cp {
	case 0x2329:
		return 0x3008
	case 0x232A:
		return 0x3009
	}
	return cp
}

@(private = "file")
strong_type_for_n0 :: proc(c: Class) -> (Class, bool) {
	switch c {
	case .L:
		return .L, true
	case .R, .EN, .AN:
		return .R, true
	case .AL, .ES, .ET, .CS, .NSM, .BN, .B, .S, .WS, .ON, .LRE, .LRO, .RLE, .RLO, .PDF, .LRI, .RLI, .FSI, .PDI:
		return .L, false
	}
	return .L, false
}

@(private = "file")
is_ni :: proc(c: Class) -> bool {
	#partial switch c {
	case .B, .S, .WS, .ON, .FSI, .LRI, .RLI, .PDI:
		return true
	}
	return false
}
