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
