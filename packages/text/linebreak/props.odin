package linebreak

// Resolved UAX #14 (Unicode 18.0.0) line breaking classes and properties.
// LB1 resolutions (AI/SG/XX -> AL, SA&[Mn,Mc] -> CM, SA -> AL, CJ -> NS) are
// pre-applied when generating tables.odin.

Class :: enum u8 {
	AL,               // Ordinary Alphabetic and Symbol (also resolved AI, SG, XX, non-mark SA)
	AL_Dotted_Circle, // U+25CC DOTTED CIRCLE (AL; distinguished for LB28a)
	AK,               // Aksara
	AP,               // Aksara Pre-Base
	AS,               // Aksara Start
	B2,               // Break Opportunity Before and After
	BA,               // Break After
	BB,               // Break Before
	BK,               // Mandatory Break
	CB,               // Contingent Break Opportunity
	CL,               // Close Punctuation
	CM,               // Combining Mark (also resolved SA with General_Category Mn or Mc)
	CP,               // Closing Parenthesis
	CR,               // Carriage Return
	EB,               // Emoji Base
	EM,               // Emoji Modifier
	EX,               // Exclamation/Interrogation
	GL,               // Non-breaking ("Glue")
	H2,               // Hangul LV Syllable
	H3,               // Hangul LVT Syllable
	HH,               // Unambiguous Hyphen
	HL,               // Hebrew Letter
	HY,               // Hyphen
	ID,               // Ideographic
	IN,               // Inseparable Characters
	IS,               // Infix Numeric Separator
	JL,               // Hangul L Jamo
	JT,               // Hangul T Jamo
	JV,               // Hangul V Jamo
	LF,               // Line Feed
	NL,               // Next Line
	NS,               // Nonstarters (also resolved CJ)
	NU,               // Numeric
	OP,               // Open Punctuation
	PO,               // Postfix Numeric
	PR,               // Prefix Numeric
	QU,               // Quotation (General_Category neither Pi nor Pf)
	QU_Pi,            // Quotation with General_Category=Pi (LB15a, LB19)
	QU_Pf,            // Quotation with General_Category=Pf (LB15b, LB19)
	RI,               // Regional Indicator
	SP,               // Space
	SY,               // Symbols Allowing Break After
	VF,               // Virama Final
	VI,               // Virama
	WJ,               // Word Joiner
	ZW,               // Zero Width Space
	ZWJ,              // Zero Width Joiner
}

#assert(len(Class) <= 64)

// Compact 1-byte per-codepoint property entry stored in STAGE3.
Props :: bit_field u8 {
	class:       Class | 6, // Resolved Line_Break class (after LB1)
	east_asian:  bool  | 1, // East_Asian_Width in {F, W, H} ($EastAsian)
	ext_pict_cn: bool  | 1, // Extended_Pictographic=Yes && General_Category=Cn (LB30b)
}

#assert(size_of(Props) == 1)

MAX_CODEPOINT :: 0x10FFFF
STAGE1_SHIFT  :: 9 // 32 * 16 = 512 codepoints per stage1 entry
STAGE2_SHIFT  :: 4 // 16 codepoints per stage3 block
STAGE2_MASK   :: 0x1F
STAGE3_MASK   :: 0x0F

// Runes outside the Unicode range behave like XX -> AL (LB1).
OUT_OF_RANGE :: Props{class = .AL}

// LB10 replacement properties: identical to U+0041 LATIN CAPITAL LETTER A.
LB10_AL :: Props{class = .AL, east_asian = false, ext_pict_cn = false}

// props returns the resolved UAX #14 line breaking properties for `r` in O(1).
props :: #force_inline proc "contextless" (r: rune) -> Props #no_bounds_check {
	cp := u32(r)
	if cp > MAX_CODEPOINT do return OUT_OF_RANGE
	s1 := u32(STAGE1[cp >> STAGE1_SHIFT])
	s2 := u32(STAGE2[(s1 << 5) | ((cp >> STAGE2_SHIFT) & STAGE2_MASK)])
	return transmute(Props)STAGE3[(s2 << 4) | (cp & STAGE3_MASK)]
}
