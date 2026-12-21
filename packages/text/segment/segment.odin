package segment

// UAX #29 (Unicode 18.0.0) grapheme cluster and word segmentation for UTF-8 strings.
// Zero heap allocations; all property lookups use generated two-stage rodata tables.

import "core:unicode/utf8"

@(private)
GCB_Prop :: enum u8 {
	Other              = 0,
	CR                 = 1,
	LF                 = 2,
	Control            = 3,
	Extend             = 4,
	ZWJ                = 5,
	Regional_Indicator = 6,
	Prepend            = 7,
	SpacingMark        = 8,
	L                  = 9,
	V                  = 10,
	T                  = 11,
	LV                 = 12,
	LVT                = 13,
}

@(private)
InCB_Prop :: enum u8 {
	None      = 0,
	Consonant = 1,
	Extend    = 2,
	Linker    = 3,
}

@(private)
WB_Prop :: enum u8 {
	Other              = 0,
	CR                 = 1,
	LF                 = 2,
	Newline            = 3,
	Extend             = 4,
	ZWJ                = 5,
	Regional_Indicator = 6,
	Format             = 7,
	Katakana           = 8,
	Hebrew_Letter      = 9,
	ALetter            = 10,
	Single_Quote       = 11,
	Double_Quote       = 12,
	MidNumLet          = 13,
	MidLetter          = 14,
	MidNum             = 15,
	Numeric            = 16,
	ExtendNumLet       = 17,
	WSegSpace          = 18,
}

@(private = "file")
Ext_Pict_State :: enum u8 {
	None,
	Ext_Pict,
	Ext_Pict_ZWJ,
}

@(private = "file")
gcb_lookup :: proc(r: rune) -> (gcb: GCB_Prop, incb: InCB_Prop, ext_pict: bool) {
	cp := u32(r)
	if cp >= 0x110000 {
		return .Other, .None, false
	}
	blk := u32(GCB_STAGE1[cp >> 8])
	entry := GCB_STAGE2[(blk << 8) | (cp & 0xFF)]
	gcb = GCB_Prop(entry & 0x0F)
	incb = InCB_Prop((entry >> 4) & 0x03)
	ext_pict = (entry & 0x40) != 0
	return
}

@(private = "file")
wb_lookup :: proc(r: rune) -> (wb: WB_Prop, ext_pict: bool) {
	cp := u32(r)
	if cp >= 0x110000 {
		return .Other, false
	}
	blk := u32(WB_STAGE1[cp >> 8])
	entry := WB_STAGE2[(blk << 8) | (cp & 0xFF)]
	wb = WB_Prop(entry & 0x1F)
	ext_pict = (entry & 0x80) != 0
	return
}

// grapheme_next returns the byte offset of the next extended grapheme cluster
// boundary in s strictly after start, according to UAX #29 (Unicode 18.0.0).
// If start >= len(s), returns len(s). If start < 0, clamps start to 0.
@(require_results)
grapheme_next :: proc(s: string, start: int) -> int {
	pos := start
	if pos < 0 {
		pos = 0
	}
	if pos >= len(s) {
		return len(s)
	}

	r0, sz0 := utf8.decode_rune_in_string(s[pos:])
	pos += sz0

	prev_gcb, prev_incb, prev_ext_pict := gcb_lookup(r0)
	incb_linker_seen := prev_incb == .Linker
	ext_pict_state := Ext_Pict_State.Ext_Pict if prev_ext_pict else Ext_Pict_State.None
	ri_odd := prev_gcb == .Regional_Indicator

	for pos < len(s) {
		r, sz := utf8.decode_rune_in_string(s[pos:])
		cur_gcb, cur_incb, cur_ext_pict := gcb_lookup(r)

		no_break := false
		// GB3: CR × LF
		if prev_gcb == .CR && cur_gcb == .LF {
			no_break = true
		// GB4: (Control | CR | LF) ÷
		} else if prev_gcb == .Control || prev_gcb == .CR || prev_gcb == .LF {
			return pos
		// GB5: ÷ (Control | CR | LF)
		} else if cur_gcb == .Control || cur_gcb == .CR || cur_gcb == .LF {
			return pos
		// GB6: L × (L | V | LV | LVT)
		} else if prev_gcb == .L && (cur_gcb == .L || cur_gcb == .V || cur_gcb == .LV || cur_gcb == .LVT) {
			no_break = true
		// GB7: (LV | V) × (V | T)
		} else if (prev_gcb == .LV || prev_gcb == .V) && (cur_gcb == .V || cur_gcb == .T) {
			no_break = true
		// GB8: (LVT | T) × T
		} else if (prev_gcb == .LVT || prev_gcb == .T) && cur_gcb == .T {
			no_break = true
		// GB9: × (Extend | ZWJ)
		} else if cur_gcb == .Extend || cur_gcb == .ZWJ {
			no_break = true
		// GB9a: × SpacingMark
		} else if cur_gcb == .SpacingMark {
			no_break = true
		// GB9b: Prepend ×
		} else if prev_gcb == .Prepend {
			no_break = true
		// GB9c: \p{InCB=Linker} \p{InCB=Extend}* × \p{InCB=Consonant}
		} else if incb_linker_seen && cur_incb == .Consonant {
			no_break = true
		// GB11: \p{Extended_Pictographic} Extend* ZWJ × \p{Extended_Pictographic}
		} else if ext_pict_state == .Ext_Pict_ZWJ && cur_ext_pict {
			no_break = true
		// GB12/GB13: (RI RI)* RI × RI
		} else if ri_odd && cur_gcb == .Regional_Indicator {
			no_break = true
		}

		if !no_break {
			// GB999: Any ÷ Any
			return pos
		}

		pos += sz

		if cur_incb == .Linker {
			incb_linker_seen = true
		} else if incb_linker_seen && cur_incb == .Extend {
			incb_linker_seen = true
		} else {
			incb_linker_seen = false
		}

		if cur_ext_pict {
			ext_pict_state = .Ext_Pict
		} else if ext_pict_state == .Ext_Pict && cur_gcb == .Extend {
			ext_pict_state = .Ext_Pict
		} else if ext_pict_state == .Ext_Pict && cur_gcb == .ZWJ {
			ext_pict_state = .Ext_Pict_ZWJ
		} else {
			ext_pict_state = .None
		}

		if cur_gcb == .Regional_Indicator {
			ri_odd = !ri_odd
		} else {
			ri_odd = false
		}

		prev_gcb = cur_gcb
	}

	// GB2: Any ÷ eot
	return pos
}

// If start points strictly inside a valid multi-byte UTF-8 sequence (a
// continuation byte 0x80..0xBF whose preceding lead byte decodes across start),
// returns (lead, true). Otherwise returns (start, false) — including for ASCII,
// lead bytes, and lone/invalid continuation bytes (which utf8.decode_rune_in_string
// treats as 1-byte U+FFFD code points starting at start).
@(private = "file")
utf8_codepoint_start :: proc(s: string, start: int) -> (cp_start: int, mid_cp: bool) {
	if start <= 0 || start >= len(s) {
		return start, false
	}
	if (s[start] & 0xC0) != 0x80 {
		return start, false
	}
	// A valid UTF-8 sequence is at most 4 bytes, so a lead byte is at most 3 bytes back.
	min_lead := max(0, start - 3)
	for lead := start - 1; lead >= min_lead; lead -= 1 {
		if (s[lead] & 0xC0) != 0x80 {
			_, sz := utf8.decode_rune_in_string(s[lead:])
			if lead + sz > start {
				return lead, true
			}
			return start, false
		}
	}
	return start, false
}

// Checks GB9c left context: \p{InCB=Linker} \p{InCB=Extend}* immediately before
// the candidate boundary, where left_incb is the InCB property of the rune
// ending at the boundary and left_pos is that rune's start offset.
@(private = "file")
gcb_has_incb_linker_before :: proc(s: string, left_pos: int, left_incb: InCB_Prop) -> bool {
	if left_incb == .Linker {
		return true
	}
	if left_incb != .Extend {
		return false
	}
	i := left_pos
	for i > 0 {
		r, sz := utf8.decode_last_rune_in_string(s[:i])
		i -= sz
		_, incb, _ := gcb_lookup(r)
		if incb == .Linker {
			return true
		}
		if incb != .Extend {
			return false
		}
	}
	return false
}

// Checks GB11 left context: \p{Extended_Pictographic} Extend* immediately before
// a ZWJ starting at left_pos.
@(private = "file")
gcb_has_ext_pict_before :: proc(s: string, left_pos: int) -> bool {
	i := left_pos
	for i > 0 {
		r, sz := utf8.decode_last_rune_in_string(s[:i])
		i -= sz
		gcb, _, ext_pict := gcb_lookup(r)
		if ext_pict {
			return true
		}
		if gcb != .Extend {
			return false
		}
	}
	return false
}

// Checks GB12/GB13 parity: counts contiguous Regional_Indicator runes ending at
// the candidate boundary (the rune at left_pos is already known to be RI).
@(private = "file")
gcb_ri_run_odd :: proc(s: string, left_pos: int) -> bool {
	odd := true
	i := left_pos
	for i > 0 {
		r, sz := utf8.decode_last_rune_in_string(s[:i])
		gcb, _, _ := gcb_lookup(r)
		if gcb != .Regional_Indicator {
			break
		}
		odd = !odd
		i -= sz
	}
	return odd
}

// grapheme_prev returns the byte offset of the previous extended grapheme
// cluster boundary in s strictly before start, according to UAX #29
// (Unicode 18.0.0, rev 49, Section 3.1.1).
//
// Edge cases:
//   - start <= 0 or len(s) == 0: returns 0.
//   - start > len(s): clamps start to len(s).
//   - start strictly inside a valid multi-byte UTF-8 sequence: steps back to
//     that code point's start first; if that offset is itself a boundary
//     (strictly < start), returns it, otherwise continues backward. This
//     always equals the largest forward boundary < start.
//
// Backward context depth per UAX #29 Section 3.1.1 rule (no rescan from 0):
//   - GB1 (sot ÷ Any), GB2 (Any ÷ eot): 0 context.
//   - GB3 (CR × LF), GB4 ((Control|CR|LF) ÷), GB5 (÷ (Control|CR|LF)),
//     GB6..GB8 (Hangul), GB9 (× (Extend|ZWJ)), GB9a (× SpacingMark),
//     GB9b (Prepend ×): 1 rune left + 1 rune right.
//   - GB9c (\p{InCB=Linker} \p{InCB=Extend}* × \p{InCB=Consonant}): scans back
//     only across the contiguous InCB=Extend run immediately before the boundary.
//   - GB11 (\p{Extended_Pictographic} Extend* ZWJ × \p{Extended_Pictographic}):
//     when right is Extended_Pictographic and left is ZWJ, scans back only
//     across the contiguous GCB=Extend run before ZWJ.
//   - GB12/GB13 ((sot | [^RI]) (RI RI)* RI × RI): when both sides are RI,
//     counts only the contiguous RI run immediately before the boundary.
//   - GB999 (Any ÷ Any): 0 extra context.
@(require_results)
grapheme_prev :: proc(s: string, start: int) -> int {
	pos := start
	if pos <= 0 || len(s) == 0 {
		return 0
	}
	if pos > len(s) {
		pos = len(s)
	}

	r_right: rune
	if cp_start, mid := utf8_codepoint_start(s, pos); mid {
		pos = cp_start
		r_right, _ = utf8.decode_rune_in_string(s[pos:])
	} else {
		sz: int
		r_right, sz = utf8.decode_last_rune_in_string(s[:pos])
		pos -= sz
	}

	right_gcb, right_incb, right_ext_pict := gcb_lookup(r_right)

	for pos > 0 {
		r_left, sz_left := utf8.decode_last_rune_in_string(s[:pos])
		left_pos := pos - sz_left
		left_gcb, left_incb, left_ext_pict := gcb_lookup(r_left)

		no_break := false
		// GB3: CR × LF
		if left_gcb == .CR && right_gcb == .LF {
			no_break = true
		// GB4: (Control | CR | LF) ÷
		} else if left_gcb == .Control || left_gcb == .CR || left_gcb == .LF {
			return pos
		// GB5: ÷ (Control | CR | LF)
		} else if right_gcb == .Control || right_gcb == .CR || right_gcb == .LF {
			return pos
		// GB6: L × (L | V | LV | LVT)
		} else if left_gcb == .L && (right_gcb == .L || right_gcb == .V || right_gcb == .LV || right_gcb == .LVT) {
			no_break = true
		// GB7: (LV | V) × (V | T)
		} else if (left_gcb == .LV || left_gcb == .V) && (right_gcb == .V || right_gcb == .T) {
			no_break = true
		// GB8: (LVT | T) × T
		} else if (left_gcb == .LVT || left_gcb == .T) && right_gcb == .T {
			no_break = true
		// GB9: × (Extend | ZWJ)
		} else if right_gcb == .Extend || right_gcb == .ZWJ {
			no_break = true
		// GB9a: × SpacingMark
		} else if right_gcb == .SpacingMark {
			no_break = true
		// GB9b: Prepend ×
		} else if left_gcb == .Prepend {
			no_break = true
		// GB9c: \p{InCB=Linker} \p{InCB=Extend}* × \p{InCB=Consonant}
		} else if right_incb == .Consonant && gcb_has_incb_linker_before(s, left_pos, left_incb) {
			no_break = true
		// GB11: \p{Extended_Pictographic} Extend* ZWJ × \p{Extended_Pictographic}
		} else if right_ext_pict && left_gcb == .ZWJ && gcb_has_ext_pict_before(s, left_pos) {
			no_break = true
		// GB12/GB13: (RI RI)* RI × RI
		} else if left_gcb == .Regional_Indicator && right_gcb == .Regional_Indicator && gcb_ri_run_odd(s, left_pos) {
			no_break = true
		}

		if !no_break {
			// GB999: Any ÷ Any
			return pos
		}

		pos = left_pos
		right_gcb = left_gcb
		right_incb = left_incb
		right_ext_pict = left_ext_pict
	}

	// GB1: sot ÷ Any
	return 0
}

@(private = "file")
is_ahletter :: proc(wb: WB_Prop) -> bool {
	return wb == .ALetter || wb == .Hebrew_Letter
}

@(private = "file")
is_mid_num_let_q :: proc(wb: WB_Prop) -> bool {
	return wb == .MidNumLet || wb == .Single_Quote
}

@(private = "file")
is_wb_ignorable :: proc(wb: WB_Prop) -> bool {
	return wb == .Extend || wb == .Format || wb == .ZWJ
}

@(private = "file")
is_wb_newline :: proc(wb: WB_Prop) -> bool {
	return wb == .Newline || wb == .CR || wb == .LF
}

// Skips WB4-ignorable characters (Extend | Format | ZWJ) starting at pos and
// returns the WB_Prop of the next non-ignorable rune (or .Other at eot).
@(private = "file")
wb_peek_next :: proc(s: string, pos: int) -> WB_Prop {
	i := pos
	for i < len(s) {
		r, sz := utf8.decode_rune_in_string(s[i:])
		wb, _ := wb_lookup(r)
		if !is_wb_ignorable(wb) {
			return wb
		}
		i += sz
	}
	return .Other
}

// word_next returns the byte offset of the next word boundary in s strictly
// after start, according to UAX #29 (Unicode 18.0.0).
// If start >= len(s), returns len(s). If start < 0, clamps start to 0.
@(require_results)
word_next :: proc(s: string, start: int) -> int {
	pos := start
	if pos < 0 {
		pos = 0
	}
	if pos >= len(s) {
		return len(s)
	}

	r0, sz0 := utf8.decode_rune_in_string(s[pos:])
	pos += sz0

	wb0, _ := wb_lookup(r0)
	raw_prev := wb0
	prev_eff := wb0
	prev2_eff := WB_Prop.Other
	ri_odd := wb0 == .Regional_Indicator

	for pos < len(s) {
		r, sz := utf8.decode_rune_in_string(s[pos:])
		cur_wb, cur_ext_pict := wb_lookup(r)

		no_break := false
		// WB3: CR × LF
		if raw_prev == .CR && cur_wb == .LF {
			no_break = true
		// WB3a: (Newline | CR | LF) ÷
		} else if is_wb_newline(raw_prev) {
			return pos
		// WB3b: ÷ (Newline | CR | LF)
		} else if is_wb_newline(cur_wb) {
			return pos
		// WB3c: ZWJ × \p{Extended_Pictographic}
		} else if raw_prev == .ZWJ && cur_ext_pict {
			no_break = true
		// WB3d: WSegSpace × WSegSpace
		} else if raw_prev == .WSegSpace && cur_wb == .WSegSpace {
			no_break = true
		// WB4: X (Extend | Format | ZWJ)* → X
		} else if is_wb_ignorable(cur_wb) {
			no_break = true
		// WB5: AHLetter × AHLetter
		} else if is_ahletter(prev_eff) && is_ahletter(cur_wb) {
			no_break = true
		// WB6: AHLetter × (MidLetter | MidNumLetQ) AHLetter
		} else if is_ahletter(prev_eff) && (cur_wb == .MidLetter || is_mid_num_let_q(cur_wb)) && is_ahletter(wb_peek_next(s, pos + sz)) {
			no_break = true
		// WB7: AHLetter (MidLetter | MidNumLetQ) × AHLetter
		} else if is_ahletter(prev2_eff) && (prev_eff == .MidLetter || is_mid_num_let_q(prev_eff)) && is_ahletter(cur_wb) {
			no_break = true
		// WB7a: Hebrew_Letter × Single_Quote
		} else if prev_eff == .Hebrew_Letter && cur_wb == .Single_Quote {
			no_break = true
		// WB7b: Hebrew_Letter × Double_Quote Hebrew_Letter
		} else if prev_eff == .Hebrew_Letter && cur_wb == .Double_Quote && wb_peek_next(s, pos + sz) == .Hebrew_Letter {
			no_break = true
		// WB7c: Hebrew_Letter Double_Quote × Hebrew_Letter
		} else if prev2_eff == .Hebrew_Letter && prev_eff == .Double_Quote && cur_wb == .Hebrew_Letter {
			no_break = true
		// WB8: Numeric × Numeric
		} else if prev_eff == .Numeric && cur_wb == .Numeric {
			no_break = true
		// WB9: AHLetter × Numeric
		} else if is_ahletter(prev_eff) && cur_wb == .Numeric {
			no_break = true
		// WB10: Numeric × AHLetter
		} else if prev_eff == .Numeric && is_ahletter(cur_wb) {
			no_break = true
		// WB11: Numeric (MidNum | MidNumLetQ) × Numeric
		} else if prev2_eff == .Numeric && (prev_eff == .MidNum || is_mid_num_let_q(prev_eff)) && cur_wb == .Numeric {
			no_break = true
		// WB12: Numeric × (MidNum | MidNumLetQ) Numeric
		} else if prev_eff == .Numeric && (cur_wb == .MidNum || is_mid_num_let_q(cur_wb)) && wb_peek_next(s, pos + sz) == .Numeric {
			no_break = true
		// WB13: Katakana × Katakana
		} else if prev_eff == .Katakana && cur_wb == .Katakana {
			no_break = true
		// WB13a: (AHLetter | Numeric | Katakana | ExtendNumLet) × ExtendNumLet
		} else if (is_ahletter(prev_eff) || prev_eff == .Numeric || prev_eff == .Katakana || prev_eff == .ExtendNumLet) && cur_wb == .ExtendNumLet {
			no_break = true
		// WB13b: ExtendNumLet × (AHLetter | Numeric | Katakana)
		} else if prev_eff == .ExtendNumLet && (is_ahletter(cur_wb) || cur_wb == .Numeric || cur_wb == .Katakana) {
			no_break = true
		// WB15/WB16: (RI RI)* RI × RI
		} else if ri_odd && cur_wb == .Regional_Indicator {
			no_break = true
		}

		if !no_break {
			// WB999: Any ÷ Any
			return pos
		}

		pos += sz
		raw_prev = cur_wb
		if !is_wb_ignorable(cur_wb) {
			prev2_eff = prev_eff
			prev_eff = cur_wb
			if cur_wb == .Regional_Indicator {
				ri_odd = !ri_odd
			} else {
				ri_odd = false
			}
		}
	}

	// WB2: Any ÷ eot
	return pos
}

// Skips WB4-ignorable characters (Extend | Format | ZWJ) strictly before pos
// and returns the WB_Prop and start byte offset of the previous non-ignorable
// rune (or .Other, 0 at sot).
@(private = "file")
wb_prev_eff :: proc(s: string, pos: int) -> (wb: WB_Prop, eff_pos: int) {
	i := pos
	for i > 0 {
		r, sz := utf8.decode_last_rune_in_string(s[:i])
		i -= sz
		w, _ := wb_lookup(r)
		if !is_wb_ignorable(w) {
			return w, i
		}
	}
	return .Other, 0
}

// Checks WB15/WB16 parity: counts contiguous Regional_Indicator runes (ignoring
// WB4 Extend | Format | ZWJ per UAX #29 Section 6.2) ending at prev_eff_pos
// (which is already known to be RI).
@(private = "file")
wb_ri_run_odd :: proc(s: string, prev_eff_pos: int) -> bool {
	odd := true
	i := prev_eff_pos
	for i > 0 {
		r, sz := utf8.decode_last_rune_in_string(s[:i])
		i -= sz
		w, _ := wb_lookup(r)
		if is_wb_ignorable(w) {
			continue
		}
		if w != .Regional_Indicator {
			break
		}
		odd = !odd
	}
	return odd
}

// word_prev returns the byte offset of the previous word boundary in s strictly
// before start, according to UAX #29 (Unicode 18.0.0, rev 49, Section 4.1.1).
//
// Edge cases:
//   - start <= 0 or len(s) == 0: returns 0.
//   - start > len(s): clamps start to len(s).
//   - start strictly inside a valid multi-byte UTF-8 sequence: steps back to
//     that code point's start first; if that offset is itself a boundary
//     (strictly < start), returns it, otherwise continues backward. This
//     always equals the largest forward boundary < start.
//
// Backward context depth per UAX #29 Section 4.1.1 & Section 6.2 rule (no rescan from 0):
//   - WB1 (sot ÷ Any), WB2 (Any ÷ eot): 0 context.
//   - WB3 (CR × LF), WB3a ((Newline|CR|LF) ÷), WB3b (÷ (Newline|CR|LF)),
//     WB3c (ZWJ × \p{Extended_Pictographic}), WB3d (WSegSpace × WSegSpace):
//     1 raw rune left + 1 raw rune right (applied before WB4 ignore).
//   - WB4 (X (Extend | Format | ZWJ)* → X): right ignorable never breaks after
//     non-newline; for WB5..WB16, left effective property skips only the
//     contiguous (Extend | Format | ZWJ)* run immediately before the boundary.
//   - WB5, WB7a, WB8, WB9, WB10, WB13, WB13a, WB13b: 1 effective rune left
//     (skipping WB4 ignorables) + 1 rune right.
//   - WB6, WB7b, WB12: 1 effective rune left + 1 rune right + 1 effective rune
//     ahead (wb_peek_next, skipping WB4 ignorables forward).
//   - WB7, WB7c, WB11: 2 effective runes left (skipping WB4 ignorables) + 1 rune right.
//   - WB15/WB16 ((sot | [^RI]) (RI RI)* RI × RI): when both effective sides are
//     RI, counts only the contiguous RI run (skipping WB4 ignorables) before the boundary.
//   - WB999 (Any ÷ Any): 0 extra context.
@(require_results)
word_prev :: proc(s: string, start: int) -> int {
	pos := start
	if pos <= 0 || len(s) == 0 {
		return 0
	}
	if pos > len(s) {
		pos = len(s)
	}

	r_right: rune
	right_sz: int
	if cp_start, mid := utf8_codepoint_start(s, pos); mid {
		pos = cp_start
		r_right, right_sz = utf8.decode_rune_in_string(s[pos:])
	} else {
		r_right, right_sz = utf8.decode_last_rune_in_string(s[:pos])
		pos -= right_sz
	}

	right_wb, right_ext_pict := wb_lookup(r_right)

	for pos > 0 {
		r_left, sz_left := utf8.decode_last_rune_in_string(s[:pos])
		left_pos := pos - sz_left
		left_wb, left_ext_pict := wb_lookup(r_left)

		no_break := false
		// WB3: CR × LF
		if left_wb == .CR && right_wb == .LF {
			no_break = true
		// WB3a: (Newline | CR | LF) ÷
		} else if is_wb_newline(left_wb) {
			return pos
		// WB3b: ÷ (Newline | CR | LF)
		} else if is_wb_newline(right_wb) {
			return pos
		// WB3c: ZWJ × \p{Extended_Pictographic}
		} else if left_wb == .ZWJ && right_ext_pict {
			no_break = true
		// WB3d: WSegSpace × WSegSpace
		} else if left_wb == .WSegSpace && right_wb == .WSegSpace {
			no_break = true
		// WB4: X (Extend | Format | ZWJ)* → X
		} else if is_wb_ignorable(right_wb) {
			no_break = true
		} else {
			prev_eff := left_wb
			prev_eff_pos := left_pos
			if is_wb_ignorable(left_wb) {
				prev_eff, prev_eff_pos = wb_prev_eff(s, left_pos)
			}

			// WB5: AHLetter × AHLetter
			if is_ahletter(prev_eff) && is_ahletter(right_wb) {
				no_break = true
			// WB6: AHLetter × (MidLetter | MidNumLetQ) AHLetter
			} else if is_ahletter(prev_eff) && (right_wb == .MidLetter || is_mid_num_let_q(right_wb)) && is_ahletter(wb_peek_next(s, pos + right_sz)) {
				no_break = true
			// WB7: AHLetter (MidLetter | MidNumLetQ) × AHLetter
			} else if is_ahletter(right_wb) && (prev_eff == .MidLetter || is_mid_num_let_q(prev_eff)) {
				prev2_eff, _ := wb_prev_eff(s, prev_eff_pos)
				if is_ahletter(prev2_eff) {
					no_break = true
				}
			// WB7a: Hebrew_Letter × Single_Quote
			} else if prev_eff == .Hebrew_Letter && right_wb == .Single_Quote {
				no_break = true
			// WB7b: Hebrew_Letter × Double_Quote Hebrew_Letter
			} else if prev_eff == .Hebrew_Letter && right_wb == .Double_Quote && wb_peek_next(s, pos + right_sz) == .Hebrew_Letter {
				no_break = true
			// WB7c: Hebrew_Letter Double_Quote × Hebrew_Letter
			} else if right_wb == .Hebrew_Letter && prev_eff == .Double_Quote {
				prev2_eff, _ := wb_prev_eff(s, prev_eff_pos)
				if prev2_eff == .Hebrew_Letter {
					no_break = true
				}
			// WB8: Numeric × Numeric
			} else if prev_eff == .Numeric && right_wb == .Numeric {
				no_break = true
			// WB9: AHLetter × Numeric
			} else if is_ahletter(prev_eff) && right_wb == .Numeric {
				no_break = true
			// WB10: Numeric × AHLetter
			} else if prev_eff == .Numeric && is_ahletter(right_wb) {
				no_break = true
			// WB11: Numeric (MidNum | MidNumLetQ) × Numeric
			} else if right_wb == .Numeric && (prev_eff == .MidNum || is_mid_num_let_q(prev_eff)) {
				prev2_eff, _ := wb_prev_eff(s, prev_eff_pos)
				if prev2_eff == .Numeric {
					no_break = true
				}
			// WB12: Numeric × (MidNum | MidNumLetQ) Numeric
			} else if prev_eff == .Numeric && (right_wb == .MidNum || is_mid_num_let_q(right_wb)) && wb_peek_next(s, pos + right_sz) == .Numeric {
				no_break = true
			// WB13: Katakana × Katakana
			} else if prev_eff == .Katakana && right_wb == .Katakana {
				no_break = true
			// WB13a: (AHLetter | Numeric | Katakana | ExtendNumLet) × ExtendNumLet
			} else if (is_ahletter(prev_eff) || prev_eff == .Numeric || prev_eff == .Katakana || prev_eff == .ExtendNumLet) && right_wb == .ExtendNumLet {
				no_break = true
			// WB13b: ExtendNumLet × (AHLetter | Numeric | Katakana)
			} else if prev_eff == .ExtendNumLet && (is_ahletter(right_wb) || right_wb == .Numeric || right_wb == .Katakana) {
				no_break = true
			// WB15/WB16: (RI RI)* RI × RI
			} else if prev_eff == .Regional_Indicator && right_wb == .Regional_Indicator && wb_ri_run_odd(s, prev_eff_pos) {
				no_break = true
			}
		}

		if !no_break {
			// WB999: Any ÷ Any
			return pos
		}

		pos = left_pos
		right_sz = sz_left
		right_wb = left_wb
		right_ext_pict = left_ext_pict
	}

	// WB1: sot ÷ Any
	return 0
}
