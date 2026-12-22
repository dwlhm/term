package text_core_tests

// TC3 tests without the OS: itemization over an explicit chain
// [Noto Sans, Noto Color Emoji subset].

import "core:mem"
import "core:strings"
import "core:testing"
import core ".."
import seg "../../segment"

@(private = "file")
_init_chain :: proc(t: ^testing.T, cfg: core.Config = {}) -> (lib: core.Library, sans, emoji: core.Face, ok: bool) {
	if err := core.library_init(&lib, cfg); err != .None {
		testing.expect_value(t, err, core.Error.None)
		return {}, 0, 0, false
	}
	err: core.Error
	sans, err = core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, err, core.Error.None)
	emoji_err: core.Error
	emoji, emoji_err = core.face_load(&lib, TEST_EMOJI_FONT_PATH)
	testing.expect_value(t, emoji_err, core.Error.None)
	if err != .None || emoji_err != .None {
		core.library_destroy(&lib)
		return {}, 0, 0, false
	}
	append_err := core.fallback_append(&lib, sans, emoji)
	testing.expect_value(t, append_err, core.Error.None)
	if append_err != .None {
		core.library_destroy(&lib)
		return {}, 0, 0, false
	}
	return lib, sans, emoji, true
}

// _grapheme_faces writes the face of each grapheme of text (from the glyphs
// whose cluster lies in it) into out and checks that one grapheme never mixes
// faces and that every grapheme has at least one glyph.
@(private = "file")
_grapheme_faces :: proc(t: ^testing.T, text: string, line: core.Line, out: []core.Face) -> int {
	n := 0
	g0 := 0
	for g0 < len(text) {
		g1 := seg.grapheme_next(text, g0)
		face := core.Face(0)
		for g in line.glyphs {
			if int(g.cluster) < g0 || int(g.cluster) >= g1 do continue
			if face == 0 do face = g.face
			testing.expectf(t, g.face == face, "grapheme %q mixes faces %v and %v", text[g0:g1], face, g.face)
		}
		testing.expectf(t, face != 0, "grapheme %q has no glyph", text[g0:g1])
		if n < len(out) do out[n] = face
		n += 1
		g0 = g1
	}
	return n
}

@(private = "file")
_expect_carets :: proc(t: ^testing.T, text: string, line: core.Line) {
	graphemes := 0
	pos := 0
	for pos < len(text) {
		pos = seg.grapheme_next(text, pos)
		graphemes += 1
	}
	testing.expectf(t, len(line.carets) == graphemes + 1, "%q: %d carets for %d graphemes", text, len(line.carets), graphemes)
	if len(line.carets) == 0 do return
	testing.expect_value(t, line.carets[0], f32(0))
	for i in 1 ..< len(line.carets) {
		testing.expectf(t, line.carets[i] >= line.carets[i - 1], "%q: carets not monotonic at %d", text, i)
	}
	testing.expect_value(t, line.carets[len(line.carets) - 1], line.width)
}

@(test)
test_explicit_chain_itemization :: proc(t: ^testing.T) {
	lib, sans, emoji, ok := _init_chain(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = sans, size_px = 20}
	glyphs: [256]core.Glyph
	carets: [128]f32
	faces: [64]core.Face

	// One string: Latin, all 13 TC2 emoji samples (emoji-test.txt 18.0, see
	// core_test.odin), and presentation selector cases. Want: the face of each
	// grapheme in order.
	Part :: struct {
		text: string,
		want: core.Face,
	}
	parts := [?]Part{
		{"H", sans}, {"i", sans}, {" ", sans},
		{"\U0001F600", emoji},
		{"\U0001F680", emoji},
		{"\u2764\uFE0F", emoji},
		{"\u2600\uFE0F", emoji},
		{"1\uFE0F\u20E3", emoji},
		{"#\uFE0F\u20E3", emoji},
		{"\U0001F1EE\U0001F1E9", emoji},
		{"\U0001F1EF\U0001F1F5", emoji},
		{"\U0001F44D\U0001F3FD", emoji},
		{"\U0001F44B\U0001F3FB", emoji},
		{"\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466", emoji},
		{"\U0001F469\u200D\U0001F4BB", emoji},
		{"\U0001F468\u200D\U0001F680", emoji},
		{" ", sans},
		{"#", sans},              // text default; Noto Sans maps '#'
		{"#\uFE0F", emoji},       // ED-9a: emoji face first
		{"#\uFE0E", sans},        // ED-8a: text face first
		{"1", sans},
		{"\u2764", emoji},        // text default, but Noto Sans has no U+2764
		{"\u2764\uFE0E", emoji},  // text forced; no text face has it: emoji face, not missing
		{"\U0001F600\uFE0E", emoji},
		{"e\u0301", sans},
	}
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for p in parts do strings.write_string(&b, p.text)
	text := strings.to_string(b)

	line, err := core.shape_line(&lib, text, style, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	if err != .None do return
	testing.expect_value(t, line.missing_graphemes, 0)
	testing.expect_value(t, line.over_capacity_graphemes, 0)
	_expect_carets(t, text, line)

	n := _grapheme_faces(t, text, line, faces[:])
	testing.expect_value(t, n, len(parts))
	for p, i in parts {
		if i >= n do break
		testing.expectf(t, faces[i] == p.want, "grapheme %d %q: face %v, want %v", i, p.text, faces[i], p.want)
	}

	// Every emoji glyph is a real glyph rendered in color from the emoji face.
	for g in line.glyphs {
		if g.face != emoji do continue
		testing.expect(t, g.glyph_id != 0, "emoji glyph must not be .notdef")
	}

	// Each part alone gives the same face as inside the mixed line.
	for p in parts {
		l, e := core.shape_line(&lib, p.text, style, glyphs[:], carets[:])
		testing.expect_value(t, e, core.Error.None)
		if e != .None do continue
		testing.expectf(t, l.missing_graphemes == 0, "%q: missing %d", p.text, l.missing_graphemes)
		one: [1]core.Face
		testing.expect_value(t, _grapheme_faces(t, p.text, l, one[:]), 1)
		testing.expectf(t, one[0] == p.want, "%q alone: face %v, want %v", p.text, one[0], p.want)
		_expect_carets(t, p.text, l)
	}
}

@(test)
test_missing_graphemes_counted :: proc(t: ^testing.T) {
	lib, sans, _, ok := _init_chain(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = sans, size_px = 20}
	glyphs: [64]core.Glyph
	carets: [64]f32

	// U+3042 HIRAGANA A and U+10FFFD (private use) are in neither font.
	text := "a\u3042b\U0010FFFD\u3042"
	line, err := core.shape_line(&lib, text, style, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	testing.expect_value(t, line.missing_graphemes, 3)
	testing.expect_value(t, line.over_capacity_graphemes, 0)
	_expect_carets(t, text, line)

	// Missing graphemes are shaped with the style face (.notdef), not dropped.
	faces: [8]core.Face
	testing.expect_value(t, _grapheme_faces(t, text, line, faces[:]), 5)
	for f in faces[:5] do testing.expect_value(t, f, sans)
	notdef := 0
	for g in line.glyphs {
		if g.glyph_id == 0 do notdef += 1
	}
	testing.expect_value(t, notdef, 3)

	// Invalid UTF-8 is never covered: it is missing too.
	bad := "a\xffb"
	bad_line, bad_err := core.shape_line(&lib, bad, style, glyphs[:], carets[:])
	testing.expect_value(t, bad_err, core.Error.None)
	testing.expect_value(t, bad_line.missing_graphemes, 1)

	// Without a chain, a lone face counts what it lacks the same way.
	lone: core.Library
	testing.expect_value(t, core.library_init(&lone), core.Error.None)
	defer core.library_destroy(&lone)
	lone_face, lone_err := core.face_load(&lone, TEST_FONT_PATH)
	testing.expect_value(t, lone_err, core.Error.None)
	if lone_err != .None do return
	lone_line, le := core.shape_line(&lone, "a\U0001F600b", core.Style{face = lone_face, size_px = 20}, glyphs[:], carets[:])
	testing.expect_value(t, le, core.Error.None)
	testing.expect_value(t, lone_line.missing_graphemes, 1)
}

@(test)
test_fallback_append_errors :: proc(t: ^testing.T) {
	lib, sans, emoji, ok := _init_chain(t, core.Config{max_faces = 2})
	if !ok do return
	defer core.library_destroy(&lib)

	testing.expect_value(t, core.fallback_append(nil, sans, emoji), core.Error.Invalid_Argument)
	testing.expect_value(t, core.fallback_append(&lib, 0, emoji), core.Error.Invalid_Argument)
	testing.expect_value(t, core.fallback_append(&lib, sans, 0), core.Error.Invalid_Argument)
	testing.expect_value(t, core.fallback_append(&lib, sans, 3), core.Error.Invalid_Argument)
	testing.expect_value(t, core.fallback_append(&lib, sans, sans), core.Error.Invalid_Argument)
	// Appending a face already in the chain is a no-op.
	testing.expect_value(t, core.fallback_append(&lib, sans, emoji), core.Error.None)
	// Chains are per face: the emoji face's chain can hold the sans face.
	testing.expect_value(t, core.fallback_append(&lib, emoji, sans), core.Error.None)

	testing.expect_value(t, core.fallback_system(nil, sans), core.Error.Invalid_Argument)
	testing.expect_value(t, core.fallback_system(&lib, 0), core.Error.Invalid_Argument)
	testing.expect_value(t, core.fallback_system(&lib, 7), core.Error.Invalid_Argument)

	// Glyph capacity is checked across runs: no partial Line.
	style := core.Style{face = sans, size_px = 20}
	glyphs: [3]core.Glyph
	carets: [16]f32
	_, err := core.shape_line(&lib, "ab\U0001F600c", style, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Capacity)
	line, ok_err := core.shape_line(&lib, "a\U0001F600c", style, glyphs[:], carets[:])
	testing.expect_value(t, ok_err, core.Error.None)
	testing.expect_value(t, len(line.glyphs), 3)
}

// Line metrics take the largest extent of the faces a line uses.
@(test)
test_line_metrics_merge_faces :: proc(t: ^testing.T) {
	lib, sans, _, ok := _init_chain(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = sans, size_px = 20}
	glyphs: [16]core.Glyph
	carets: [16]f32
	latin, e1 := core.shape_line(&lib, "ab", style, glyphs[:], carets[:])
	testing.expect_value(t, e1, core.Error.None)
	la, ld, lh := latin.ascent, latin.descent, latin.line_height
	mixed, e2 := core.shape_line(&lib, "a\U0001F600", style, glyphs[:], carets[:])
	testing.expect_value(t, e2, core.Error.None)
	testing.expect(t, mixed.ascent >= la && mixed.descent <= ld && mixed.line_height >= lh, "mixed metrics cover Latin metrics")
	emoji_only, e3 := core.shape_line(&lib, "\U0001F600", style, glyphs[:], carets[:])
	testing.expect_value(t, e3, core.Error.None)
	testing.expect_value(t, mixed.ascent, max(la, emoji_only.ascent))
	testing.expect_value(t, mixed.descent, min(ld, emoji_only.descent))
	testing.expect_value(t, mixed.line_height, max(lh, emoji_only.line_height))
}

@(test)
test_explicit_chain_zero_allocations :: proc(t: ^testing.T) {
	lib, sans, _, ok := _init_chain(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = sans, size_px = 16}
	glyphs: [128]core.Glyph
	carets: [128]f32
	samples := [?]string{
		"Hello \U0001F600 world",
		"\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466 #\uFE0F\u20E3 \U0001F1EE\U0001F1E9",
		"#\uFE0E \u2764 a\u3042",
	}
	for s in samples {
		_, err := core.shape_line(&lib, s, style, glyphs[:], carets[:])
		testing.expect_value(t, err, core.Error.None)
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	prev_alloc, prev_temp := context.allocator, context.temp_allocator
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	for _ in 0 ..< 10 {
		for s in samples {
			_, err := core.shape_line(&lib, s, style, glyphs[:], carets[:])
			testing.expect_value(t, err, core.Error.None)
		}
	}
	context.allocator, context.temp_allocator = prev_alloc, prev_temp
	testing.expect_value(t, track.total_allocation_count, 0)
}
