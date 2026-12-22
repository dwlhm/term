package text_core

// Character properties for font fallback (TC3), from tables.odin
// (make gen-text-core, Unicode 18.0.0).
//
// Presentation rules, UTS #51 Unicode Emoji, Version 18.0, Revision 31
// (https://www.unicode.org/reports/tr51/tr51-31.html):
//   ED-6  "default emoji presentation character — A character that, by default,
//         should appear with an emoji presentation in well-formed sequences,
//         rather than a text presentation.
//         default_emoji_presentation_character := \p{Emoji_Presentation}"
//   ED-8a "text presentation sequence — A variation sequence consisting of an
//         emoji character followed by a text presentation selector.
//         text_presentation_sequence := emoji_character text_presentation_selector"
//   ED-9a "emoji presentation sequence — A variation sequence consisting of an
//         emoji character followed by an emoji presentation selector.
//         emoji_presentation_sequence := emoji_character emoji_presentation_selector"
//   2.7.1 "emoji modifier sequence ... should be displayed with an emoji
//         presentation by default, whether or not the modifier base has
//         Emoji_Presentation=Yes"
//   ED-8 text presentation selector := \x{FE0E}; ED-9 emoji presentation selector := \x{FE0F}.

@(private = "file")
FLAG_EMOJI_PRESENTATION :: u8(0x01)
@(private = "file")
FLAG_EMOJI_MODIFIER_BASE :: u8(0x02)
@(private = "file")
FLAG_EMOJI_MODIFIER :: u8(0x04)
@(private = "file")
FLAG_DEFAULT_IGNORABLE :: u8(0x08)

@(private = "file")
TEXT_PRESENTATION_SELECTOR :: rune(0xFE0E)
@(private = "file")
EMOJI_PRESENTATION_SELECTOR :: rune(0xFE0F)

Presentation :: enum u8 {
	Text,        // default text presentation: the chain in order
	Text_Forced, // text presentation sequence (base + U+FE0E): non-color faces first
	Emoji,       // emoji presentation: color faces first
}

@(private = "file")
_char_props :: #force_inline proc(r: rune) -> u8 {
	cp := u32(r)
	if cp >= 0x110000 do return 0
	blk := u32(CHAR_PROPS_STAGE1[cp >> 8])
	return CHAR_PROPS_STAGE2[(blk << 8) | (cp & 0xFF)]
}

is_emoji_presentation :: proc(r: rune) -> bool {return _char_props(r) & FLAG_EMOJI_PRESENTATION != 0}
is_emoji_modifier_base :: proc(r: rune) -> bool {return _char_props(r) & FLAG_EMOJI_MODIFIER_BASE != 0}
is_emoji_modifier :: proc(r: rune) -> bool {return _char_props(r) & FLAG_EMOJI_MODIFIER != 0}
is_default_ignorable :: proc(r: rune) -> bool {return _char_props(r) & FLAG_DEFAULT_IGNORABLE != 0}

// grapheme_presentation classifies one grapheme cluster from its first two
// code points (UTS #51 rules quoted above). first is the grapheme's first
// code point; second is the next one in the same grapheme, or -1.
grapheme_presentation :: proc(first: rune, second: rune) -> Presentation {
	if second == TEXT_PRESENTATION_SELECTOR do return .Text_Forced // ED-8a
	if is_emoji_presentation(first) do return .Emoji // ED-6
	if second == EMOJI_PRESENTATION_SELECTOR do return .Emoji // ED-9a
	if second >= 0 && is_emoji_modifier_base(first) && is_emoji_modifier(second) do return .Emoji // 2.7.1
	return .Text
}

// needs_glyph reports whether a face must map r to a glyph to cover a
// grapheme that contains it. Default_Ignorable_Code_Point characters need none:
// HarfBuzz hides them (harfbuzz 14.5.1 src/hb-ot-shape.cc:817-840,
// hb_ot_hide_default_ignorables: "Replace default-ignorables with a
// zero-advance invisible glyph."), except the ones its is_default_ignorable
// leaves visible (src/hb-unicode.hh:128-134: "While U+115F, U+1160, U+3164 and
// U+FFA0 are Default_Ignorable, we do NOT want to hide them ... Also ignoring
// U+1BCA0..1BCA3"), which a face must still map.
needs_glyph :: proc(r: rune) -> bool {
	if !is_default_ignorable(r) do return true
	switch r {
	case 0x115F, 0x1160, 0x3164, 0xFFA0, 0x1BCA0 ..= 0x1BCA3:
		return true
	}
	return false
}
