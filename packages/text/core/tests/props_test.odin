package text_core_tests

// TC3 character properties: the generated tables against the UCD 18.0.0 files
// they come from, and the UTS #51 presentation rules.

import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import core ".."

EMOJI_DATA :: #load("data/emoji-data.txt", string)
DERIVED_CORE_PROPERTIES :: #load("data/DerivedCoreProperties.txt", string)

// _ucd_property_set marks every code point the UCD file lists with property name.
@(private = "file")
_ucd_property_set :: proc(t: ^testing.T, src: string, name: string, set: []bool) -> int {
	count := 0
	rest := src
	for line in strings.split_lines_iterator(&rest) {
		body := line
		if idx := strings.index_byte(body, '#'); idx >= 0 do body = body[:idx]
		body = strings.trim_space(body)
		if len(body) == 0 do continue
		semi := strings.index_byte(body, ';')
		if semi < 0 do continue
		if strings.trim_space(body[semi + 1:]) != name do continue
		rng := strings.trim_space(body[:semi])
		lo_s, hi_s := rng, rng
		if dots := strings.index(rng, ".."); dots >= 0 {
			lo_s, hi_s = rng[:dots], rng[dots + 2:]
		}
		lo, ok_lo := strconv.parse_u64(lo_s, 16)
		hi, ok_hi := strconv.parse_u64(hi_s, 16)
		testing.expectf(t, ok_lo && ok_hi && lo <= hi && hi < 0x110000, "bad range %q", rng)
		if !(ok_lo && ok_hi && lo <= hi && hi < 0x110000) do continue
		for cp in lo ..= hi {
			if !set[cp] do count += 1
			set[cp] = true
		}
	}
	return count
}

// The committed tables.odin must match the UCD 18.0.0 files it was generated
// from (tests/data holds unmodified copies; make gen-text-core regenerates).
@(test)
test_char_props_match_ucd_18 :: proc(t: ^testing.T) {
	has_ver := false
	ver_rest := EMOJI_DATA
	for line in strings.split_lines_iterator(&ver_rest) {
		if strings.trim_right(line, "\r") == "# Version: 18.0.0" {
			has_ver = true
			break
		}
	}
	testing.expect(t, has_ver, "emoji-data.txt must be version 18.0.0")
	testing.expect(t, strings.has_prefix(DERIVED_CORE_PROPERTIES, "# DerivedCoreProperties-18.0.0.txt"),
		"DerivedCoreProperties.txt must be version 18.0.0")

	Prop :: struct {
		src:    string,
		name:   string,
		lookup: proc(r: rune) -> bool,
	}
	props := [?]Prop{
		{EMOJI_DATA, "Emoji_Presentation", core.is_emoji_presentation},
		{EMOJI_DATA, "Emoji_Modifier_Base", core.is_emoji_modifier_base},
		{EMOJI_DATA, "Emoji_Modifier", core.is_emoji_modifier},
		{DERIVED_CORE_PROPERTIES, "Default_Ignorable_Code_Point", core.is_default_ignorable},
	}
	set := make([]bool, 0x110000)
	defer delete(set)
	for p in props {
		mem.zero_slice(set)
		n := _ucd_property_set(t, p.src, p.name, set)
		testing.expectf(t, n > 0, "%s: no code points parsed", p.name)
		mismatches := 0
		for cp in 0 ..< 0x110000 {
			if p.lookup(rune(cp)) != set[cp] {
				if mismatches < 5 do testing.expectf(t, false, "%s: U+%04X table=%v ucd=%v", p.name, cp, p.lookup(rune(cp)), set[cp])
				mismatches += 1
			}
		}
		testing.expectf(t, mismatches == 0, "%s: %d code points differ from the UCD", p.name, mismatches)
	}
	testing.expect(t, !core.is_emoji_presentation(0x110000), "out of range code point has no properties")
}

// UTS #51 rev 31: ED-6, ED-8a, ED-9a, 2.7.1 (quoted in props.odin).
@(test)
test_grapheme_presentation_rules :: proc(t: ^testing.T) {
	Case :: struct {
		first, second: rune,
		want:          core.Presentation,
	}
	cases := [?]Case{
		{'A', -1, .Text},
		{'#', -1, .Text},              // Emoji=Yes, Emoji_Presentation=No
		{'#', 0xFE0F, .Emoji},         // ED-9a
		{'#', 0xFE0E, .Text_Forced},   // ED-8a
		{0x2764, -1, .Text},
		{0x2764, 0xFE0F, .Emoji},
		{0x1F600, -1, .Emoji},         // ED-6
		{0x1F600, 0xFE0E, .Text_Forced},
		{0x1F1EE, 0x1F1E9, .Emoji},    // regional indicators: Emoji_Presentation=Yes
		{0x261D, 0x1F3FB, .Emoji},     // 2.7.1: modifier base with Emoji_Presentation=No
		{0x261D, -1, .Text},
		{'A', 0x1F3FB, .Text},         // not a modifier base
	}
	for c in cases {
		got := core.grapheme_presentation(c.first, c.second)
		testing.expectf(t, got == c.want, "U+%04X U+%04X: got %v want %v", c.first, c.second, got, c.want)
	}

	testing.expect(t, !core.needs_glyph(0x200D), "ZWJ is default ignorable")
	testing.expect(t, !core.needs_glyph(0xFE0F), "VS16 is default ignorable")
	testing.expect(t, !core.needs_glyph(0xE0067), "tag characters are default ignorable")
	testing.expect(t, core.needs_glyph(0x3164), "HarfBuzz keeps U+3164 visible")
	testing.expect(t, core.needs_glyph(0x20E3), "keycap is not default ignorable")
	testing.expect(t, core.needs_glyph('a'))
}

