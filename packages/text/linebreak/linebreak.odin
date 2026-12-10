package linebreak

// UAX #14: Unicode Line Breaking Algorithm (Unicode 18.0.0, Revision 57).
// Spec: https://www.unicode.org/reports/tr14/tr14-57.html
// Implements default rules LB1–LB31 without tailoring and with zero heap allocations.

import "core:unicode/utf8"

// Break describes the kind of line break opportunity at a byte offset.
Break :: enum u8 {
	Allowed,   // Direct or indirect break opportunity (÷)
	Mandatory, // Mandatory break (!): after BK, CR (not before LF), LF, NL, or at eot
}

@(private = "file")
Num_State :: enum u8 {
	None,
	Nu_Sy_Is,
	Nu_Sy_Is_Cl_Cp,
}

// Iterator yields UAX #14 line break opportunities over a UTF-8 string in O(n)
// time and O(1) stack space with zero heap allocations.
Iterator :: struct {
	s:                   string,
	offset:              int,
	started:             bool,
	done:                bool,
	prev_base:           Props,
	prev_raw:            Class,
	after_zw_sp:         bool,
	after_op_sp:         bool,
	after_lb15a_qu_sp:   bool,
	after_cl_cp_sp:      bool,
	after_b2_sp:         bool,
	qu_after_sot_non_ea: bool,
	hy_after_lb20a:      bool,
	hy_after_hl:         bool,
	vi_after_aksara:     bool,
	ri_odd:              bool,
	num_state:           Num_State,
}

// iterator_make initializes a line break iterator starting at byte 0 of `s`.
iterator_make :: proc "contextless" (s: string) -> Iterator {
	return Iterator{s = s}
}

// iterator_next advances `it` to the next line break opportunity.
// Returns the byte offset `pos` in `it.s`, the break kind, and `ok = true`.
// When no more break opportunities remain (including for an empty string),
// returns `(len(it.s), .Mandatory, false)`.
iterator_next :: proc "contextless" (it: ^Iterator) -> (pos: int, kind: Break, ok: bool) {
	if it.done {
		return len(it.s), .Mandatory, false
	}

	if !it.started {
		// LB2: Never break at the start of text (sot ×).
		if len(it.s) == 0 {
			it.done = true
			return 0, .Mandatory, false
		}
		r, w := utf8.decode_rune_in_string(it.s)
		raw := props(r)
		consume_first(it, raw, w)
	}

	for {
		if it.offset >= len(it.s) {
			// LB3: Always break at the end of text (! eot).
			it.done = true
			return len(it.s), .Mandatory, true
		}

		break_pos := it.offset
		r, w := utf8.decode_rune_in_string(it.s[break_pos:])
		raw := props(r)
		next_offset := break_pos + w

		// Check if LB9 absorbs this CM or ZWJ into prev_base.
		absorbed_lb9 := (raw.class == .CM || raw.class == .ZWJ) && !is_lb9_barrier(it.prev_base.class)

		// Evaluate LB4–LB31 for the boundary at `break_pos`.
		decision := eval_break(it, raw, next_offset, absorbed_lb9)

		// Advance state across the rune at `break_pos`.
		if absorbed_lb9 {
			it.prev_raw = raw.class
			it.offset = next_offset
		} else {
			// LB10: Treat any remaining CM or ZWJ as U+0041 A (AL, non-EastAsian, non-ExtPictCn).
			eff := LB10_AL if (raw.class == .CM || raw.class == .ZWJ) else raw
			consume_base(it, eff, raw.class, next_offset)
		}

		switch decision {
		case .None:
			continue
		case .Allowed:
			return break_pos, .Allowed, true
		case .Mandatory:
			return break_pos, .Mandatory, true
		}
	}
}

// line_break_next returns the next line break opportunity strictly after byte
// offset `start` in `s`. If `start >= len(s)`, returns `(len(s), .Mandatory)`.
//
// Note: for full-string iteration with O(n) total time and exact cross-break
// lookbehind context, prefer `iterator_make` + `iterator_next`.
line_break_next :: proc "contextless" (s: string, start: int) -> (pos: int, kind: Break) {
	if start >= len(s) {
		return len(s), .Mandatory
	}
	begin := max(start, 0)
	it := iterator_make(s)
	for p, k in iterator_next(&it) {
		if p > begin {
			return p, k
		}
	}
	return len(s), .Mandatory
}

@(private = "file")
Decision :: enum u8 {
	None,
	Allowed,
	Mandatory,
}

@(private = "file")
eval_break :: proc "contextless" (it: ^Iterator, raw: Props, next_offset: int, absorbed_lb9: bool) -> Decision {
	prev_raw := it.prev_raw
	raw_cls := raw.class

	// LB4: Always break after hard line breaks (BK !).
	if prev_raw == .BK do return .Mandatory

	// LB5: Treat CR followed by LF, as well as CR, LF, and NL as hard line breaks.
	//   CR × LF
	//   CR !
	//   LF !
	//   NL !
	if prev_raw == .CR {
		if raw_cls == .LF do return .None
		return .Mandatory
	}
	if prev_raw == .LF || prev_raw == .NL do return .Mandatory

	// LB6: Do not break before hard line breaks: × (BK | CR | LF | NL).
	if raw_cls == .BK || raw_cls == .CR || raw_cls == .LF || raw_cls == .NL do return .None

	// LB7: Do not break before spaces or zero width space: × SP, × ZW.
	if raw_cls == .SP || raw_cls == .ZW do return .None

	// LB8: Break before any character following a zero-width space, even if one
	// or more spaces intervene: ZW SP* ÷.
	if it.after_zw_sp do return .Allowed

	// LB8a: Do not break after a zero width joiner: ZWJ ×.
	if prev_raw == .ZWJ do return .None

	// LB9: Do not break a combining character sequence; treat X (CM | ZWJ)* as X
	// where X is not in {BK, CR, LF, NL, SP, ZW}.
	if absorbed_lb9 do return .None

	// LB10: Treat any remaining CM or ZWJ as AL (properties of U+0041 A).
	curr := LB10_AL if (raw_cls == .CM || raw_cls == .ZWJ) else raw
	prev := it.prev_base
	pc := prev.class
	cc := curr.class

	// LB11: Do not break before or after Word joiner and related characters: × WJ, WJ ×.
	if cc == .WJ || pc == .WJ do return .None

	// LB12: Do not break after NBSP and related characters: GL ×.
	if pc == .GL do return .None

	// LB12a: Do not break before NBSP and related characters, except after spaces
	// and hyphens: [^SP HY HH] × GL.
	if cc == .GL && pc != .SP && pc != .HY && pc != .HH do return .None

	// LB13: Do not break before ']' or '!' or '/', even after spaces:
	//   × CL, × CP, × EX, × SY.
	if cc == .CL || cc == .CP || cc == .EX || cc == .SY do return .None

	// LB14: Do not break after '[', even after spaces: OP SP* ×.
	if it.after_op_sp do return .None

	// LB15a: Do not break after an unresolved initial punctuation that lies at
	// the start of the line, after a space, after opening punctuation, or after
	// an unresolved quotation mark, even after spaces:
	//   (sot | BK | CR | LF | NL | OP | QU | GL | SP | ZW) [\p{Pi}&QU] SP* ×.
	if it.after_lb15a_qu_sp do return .None

	// LB15b: Do not break before an unresolved final punctuation that lies at
	// the end of the line, before a space, before a prohibited break, or before
	// an unresolved quotation mark, even after spaces:
	//   × [\p{Pf}&QU] (SP | GL | WJ | CL | QU | CP | EX | IS | SY | BK | CR | LF | NL | ZW | eot).
	if cc == .QU_Pf {
		next_p, _, has_next := peek_next_base(it.s, next_offset)
		if !has_next || is_lb15b_after(next_p.class) do return .None
	}

	// LB15c: Break before a decimal mark that follows a space: SP ÷ IS NU.
	if pc == .SP && cc == .IS {
		next_p, _, has_next := peek_next_base(it.s, next_offset)
		if has_next && next_p.class == .NU do return .Allowed
	}

	// LB15d: Otherwise, do not break before ';', ',', or '.', even after spaces: × IS.
	if cc == .IS do return .None

	// LB16: Do not break between closing punctuation and a nonstarter, even with
	// intervening spaces: (CL | CP) SP* × NS.
	if it.after_cl_cp_sp && cc == .NS do return .None

	// LB17: Do not break within '——', even with intervening spaces: B2 SP* × B2.
	if it.after_b2_sp && cc == .B2 do return .None

	// LB18: Break after spaces: SP ÷.
	if pc == .SP do return .Allowed

	// LB19: Do not break before non-initial unresolved quotation marks, nor after
	// non-final unresolved quotation marks:
	//   × [QU - \p{Pi}]
	//   [QU - \p{Pf}] ×
	if cc == .QU || cc == .QU_Pf do return .None
	if pc == .QU || pc == .QU_Pi do return .None

	// LB19a: Unless surrounded by East Asian characters, do not break either side
	// of any unresolved quotation marks:
	//   [^$EastAsian] × QU
	//   × QU ([^$EastAsian] | eot)
	//   QU × [^$EastAsian]
	//   (sot | [^$EastAsian]) QU ×
	if is_qu(cc) {
		if !prev.east_asian do return .None
		next_p, _, has_next := peek_next_base(it.s, next_offset)
		if !has_next || !next_p.east_asian do return .None
	}
	if is_qu(pc) {
		if !curr.east_asian do return .None
		if it.qu_after_sot_non_ea do return .None
	}

	// LB20: Break before and after unresolved CB: ÷ CB, CB ÷.
	if cc == .CB || pc == .CB do return .Allowed

	// LB20a: Do not break after a word-initial hyphen:
	//   (sot | BK | CR | LF | NL | SP | ZW | CB | GL) (HY | HH) × (AL | HL).
	if it.hy_after_lb20a && is_al_or_hl(cc) do return .None

	// LB21: Do not break before hyphen-minus, other hyphens, fixed-width spaces,
	// small kana, and other non-starters, or after acute accents:
	//   × BA, × HH, × HY, × NS, BB ×.
	if cc == .BA || cc == .HH || cc == .HY || cc == .NS || pc == .BB do return .None

	// LB21a: Do not break after the hyphen in Hebrew + Hyphen + non-Hebrew:
	//   HL (HY | HH) × [^HL].
	if it.hy_after_hl && cc != .HL do return .None

	// LB21b: Do not break between Solidus and Hebrew letters: SY × HL.
	if pc == .SY && cc == .HL do return .None

	// LB22: Do not break before ellipses: × IN.
	if cc == .IN do return .None

	// LB23: Do not break between digits and letters: (AL | HL) × NU, NU × (AL | HL).
	if (is_al_or_hl(pc) && cc == .NU) || (pc == .NU && is_al_or_hl(cc)) do return .None

	// LB23a: Do not break between numeric prefixes and ideographs, or between
	// ideographs and numeric postfixes:
	//   PR × (ID | EB | EM)
	//   (ID | EB | EM) × PO
	if pc == .PR && (cc == .ID || cc == .EB || cc == .EM) do return .None
	if (pc == .ID || pc == .EB || pc == .EM) && cc == .PO do return .None

	// LB24: Do not break between numeric prefix/postfix and letters, or between
	// letters and prefix/postfix:
	//   (PR | PO) × (AL | HL)
	//   (AL | HL) × (PR | PO)
	if (pc == .PR || pc == .PO) && is_al_or_hl(cc) do return .None
	if is_al_or_hl(pc) && (cc == .PR || cc == .PO) do return .None

	// LB25: Do not break numbers:
	//   NU (SY | IS)* CL × PO
	//   NU (SY | IS)* CP × PO
	//   NU (SY | IS)* CL × PR
	//   NU (SY | IS)* CP × PR
	//   NU (SY | IS)* × PO
	//   NU (SY | IS)* × PR
	//   PO × OP NU
	//   PO × OP IS NU
	//   PO × NU
	//   PR × OP NU
	//   PR × OP IS NU
	//   PR × NU
	//   HY × NU
	//   IS × NU
	//   NU (SY | IS)* × NU
	if it.num_state == .Nu_Sy_Is_Cl_Cp && (cc == .PO || cc == .PR) do return .None
	if it.num_state == .Nu_Sy_Is && (cc == .PO || cc == .PR || cc == .NU) do return .None
	if (pc == .PO || pc == .PR) && cc == .NU do return .None
	if (pc == .PO || pc == .PR) && cc == .OP {
		p1, off1, ok1 := peek_next_base(it.s, next_offset)
		if ok1 {
			if p1.class == .NU do return .None
			if p1.class == .IS {
				p2, _, ok2 := peek_next_base(it.s, off1)
				if ok2 && p2.class == .NU do return .None
			}
		}
	}
	if (pc == .HY || pc == .IS) && cc == .NU do return .None

	// LB26: Do not break a Korean syllable:
	//   JL × (JL | JV | H2 | H3)
	//   (JV | H2) × (JV | JT)
	//   (JT | H3) × JT
	if pc == .JL && (cc == .JL || cc == .JV || cc == .H2 || cc == .H3) do return .None
	if (pc == .JV || pc == .H2) && (cc == .JV || cc == .JT) do return .None
	if (pc == .JT || pc == .H3) && cc == .JT do return .None

	// LB27: Treat a Korean Syllable Block the same as ID:
	//   (JL | JV | JT | H2 | H3) × PO
	//   PR × (JL | JV | JT | H2 | H3)
	if is_korean(pc) && cc == .PO do return .None
	if pc == .PR && is_korean(cc) do return .None

	// LB28: Do not break between alphabetics: (AL | HL) × (AL | HL).
	if is_al_or_hl(pc) && is_al_or_hl(cc) do return .None

	// LB28a: Do not break inside the orthographic syllables of Brahmic scripts:
	//   AP × (AK | [◌] | AS)
	//   (AK | [◌] | AS) × (VF | VI)
	//   (AK | [◌] | AS) VI × (AK | [◌])
	//   (AK | [◌] | AS) × (AK | [◌] | AS) VF
	if pc == .AP && is_aksara(cc) do return .None
	if is_aksara(pc) && (cc == .VF || cc == .VI) do return .None
	if it.vi_after_aksara && (cc == .AK || cc == .AL_Dotted_Circle) do return .None
	if is_aksara(pc) && is_aksara(cc) {
		next_p, _, has_next := peek_next_base(it.s, next_offset)
		if has_next && next_p.class == .VF do return .None
	}

	// LB29: Do not break between numeric punctuation and alphabetics: IS × (AL | HL).
	if pc == .IS && is_al_or_hl(cc) do return .None

	// LB30: Do not break between letters, numbers, or ordinary symbols and
	// opening or closing parentheses:
	//   (AL | HL | NU) × [OP-$EastAsian]
	//   [CP-$EastAsian] × (AL | HL | NU)
	if (is_al_or_hl(pc) || pc == .NU) && cc == .OP && !curr.east_asian do return .None
	if pc == .CP && !prev.east_asian && (is_al_or_hl(cc) || cc == .NU) do return .None

	// LB30a: Break between two regional indicator symbols if and only if there
	// are an even number of regional indicators preceding the position of the break:
	//   sot (RI RI)* RI × RI
	//   [^RI] (RI RI)* RI × RI
	if pc == .RI && cc == .RI && it.ri_odd do return .None

	// LB30b: Do not break between an emoji base (or potential emoji) and an
	// emoji modifier:
	//   EB × EM
	//   [\p{Extended_Pictographic}&\p{Cn}] × EM
	if cc == .EM && (pc == .EB || prev.ext_pict_cn) do return .None

	// LB31: Break everywhere else: ALL ÷, ÷ ALL.
	return .Allowed
}

@(private = "file")
consume_first :: proc "contextless" (it: ^Iterator, raw: Props, next_offset: int) {
	// LB10: Leading CM or ZWJ at sot is treated as U+0041 A.
	eff := LB10_AL if (raw.class == .CM || raw.class == .ZWJ) else raw
	c := eff.class

	it.started = true
	it.offset = next_offset
	it.prev_base = eff
	it.prev_raw = raw.class

	it.after_zw_sp = c == .ZW
	it.after_op_sp = c == .OP
	it.after_lb15a_qu_sp = c == .QU_Pi // preceded by sot
	it.after_cl_cp_sp = c == .CL || c == .CP
	it.after_b2_sp = c == .B2
	it.qu_after_sot_non_ea = is_qu(c) // preceded by sot
	it.hy_after_lb20a = c == .HY || c == .HH // preceded by sot
	it.hy_after_hl = false
	it.vi_after_aksara = false
	it.ri_odd = c == .RI
	it.num_state = .Nu_Sy_Is if c == .NU else .None
}

@(private = "file")
consume_base :: proc "contextless" (it: ^Iterator, eff: Props, raw_cls: Class, next_offset: int) {
	prev := it.prev_base
	pc := prev.class
	c := eff.class

	// LB8: ZW SP*
	if c == .ZW {
		it.after_zw_sp = true
	} else if c != .SP {
		it.after_zw_sp = false
	}

	// LB14: OP SP*
	if c == .OP {
		it.after_op_sp = true
	} else if c != .SP {
		it.after_op_sp = false
	}

	// LB15a: (sot | BK | CR | LF | NL | OP | QU | GL | SP | ZW) QU_Pi SP*
	if c == .QU_Pi {
		it.after_lb15a_qu_sp = is_lb15a_before(pc)
	} else if c != .SP {
		it.after_lb15a_qu_sp = false
	}

	// LB16: (CL | CP) SP*
	if c == .CL || c == .CP {
		it.after_cl_cp_sp = true
	} else if c != .SP {
		it.after_cl_cp_sp = false
	}

	// LB17: B2 SP*
	if c == .B2 {
		it.after_b2_sp = true
	} else if c != .SP {
		it.after_b2_sp = false
	}

	// LB19a: (sot | [^$EastAsian]) QU
	it.qu_after_sot_non_ea = is_qu(c) && !prev.east_asian

	// LB20a: (sot | BK | CR | LF | NL | SP | ZW | CB | GL) (HY | HH)
	it.hy_after_lb20a = (c == .HY || c == .HH) && is_lb20a_before(pc)

	// LB21a: HL (HY | HH)
	it.hy_after_hl = (c == .HY || c == .HH) && pc == .HL

	// LB28a: (AK | [◌] | AS) VI
	it.vi_after_aksara = c == .VI && is_aksara(pc)

	// LB30a: odd count of consecutive RIs
	if c == .RI {
		it.ri_odd = !it.ri_odd
	} else {
		it.ri_odd = false
	}

	// LB25: NU (SY | IS)* [CL | CP]
	if c == .NU {
		it.num_state = .Nu_Sy_Is
	} else if (c == .SY || c == .IS) && it.num_state == .Nu_Sy_Is {
		// remain .Nu_Sy_Is
	} else if (c == .CL || c == .CP) && it.num_state == .Nu_Sy_Is {
		it.num_state = .Nu_Sy_Is_Cl_Cp
	} else {
		it.num_state = .None
	}

	it.prev_base = eff
	it.prev_raw = raw_cls
	it.offset = next_offset
}

// peek_next_base skips any (CM | ZWJ)* absorbed by the preceding non-barrier
// base character under LB9 and returns the next base character's properties
// and the byte offset immediately after it.
@(private = "file")
peek_next_base :: proc "contextless" (s: string, offset: int) -> (p: Props, after_offset: int, ok: bool) {
	pos := offset
	for pos < len(s) {
		r, w := utf8.decode_rune_in_string(s[pos:])
		pos += w
		rp := props(r)
		if rp.class == .CM || rp.class == .ZWJ do continue
		return rp, pos, true
	}
	return {}, pos, false
}

@(private = "file")
is_lb9_barrier :: #force_inline proc "contextless" (c: Class) -> bool {
	return c == .BK || c == .CR || c == .LF || c == .NL || c == .SP || c == .ZW
}

@(private = "file")
is_qu :: #force_inline proc "contextless" (c: Class) -> bool {
	return c == .QU || c == .QU_Pi || c == .QU_Pf
}

@(private = "file")
is_al_or_hl :: #force_inline proc "contextless" (c: Class) -> bool {
	return c == .AL || c == .AL_Dotted_Circle || c == .HL
}

@(private = "file")
is_aksara :: #force_inline proc "contextless" (c: Class) -> bool {
	return c == .AK || c == .AL_Dotted_Circle || c == .AS
}

@(private = "file")
is_korean :: #force_inline proc "contextless" (c: Class) -> bool {
	return c == .JL || c == .JV || c == .JT || c == .H2 || c == .H3
}

@(private = "file")
is_lb15a_before :: #force_inline proc "contextless" (c: Class) -> bool {
	#partial switch c {
	case .BK, .CR, .LF, .NL, .OP, .QU, .QU_Pi, .QU_Pf, .GL, .SP, .ZW:
		return true
	}
	return false
}

@(private = "file")
is_lb15b_after :: #force_inline proc "contextless" (c: Class) -> bool {
	#partial switch c {
	case .SP, .GL, .WJ, .CL, .QU, .QU_Pi, .QU_Pf, .CP, .EX, .IS, .SY, .BK, .CR, .LF, .NL, .ZW:
		return true
	}
	return false
}

@(private = "file")
is_lb20a_before :: #force_inline proc "contextless" (c: Class) -> bool {
	#partial switch c {
	case .BK, .CR, .LF, .NL, .SP, .ZW, .CB, .GL:
		return true
	}
	return false
}
