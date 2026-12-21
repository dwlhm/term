package segment_tests

// UAX #29 (Unicode 18.0.0) conformance tests against Unicode's official
// GraphemeBreakTest.txt and WordBreakTest.txt, plus zero-allocation and
// edge-case checks. License for test data: data/license.txt.

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import seg ".."

GRAPHEME_BREAK_TEST :: #load("data/GraphemeBreakTest.txt", string)
WORD_BREAK_TEST     :: #load("data/WordBreakTest.txt", string)

@(private = "file")
Boundary_Proc :: #type proc(s: string, start: int) -> int

@(private = "file")
run_break_test_file :: proc(t: ^testing.T, label: string, data: string, next_fn: Boundary_Proc) {
	src := data
	line_num := 0
	pass := 0
	fail := 0
	failures: [dynamic]string
	defer {
		for f in failures do delete(f)
		delete(failures)
	}

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	want: [dynamic]int
	defer delete(want)
	got: [dynamic]int
	defer delete(got)

	for line in strings.split_lines_iterator(&src) {
		line_num += 1
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue

		code_part := trimmed
		if idx := strings.index_byte(code_part, '#'); idx >= 0 {
			code_part = strings.trim_space(code_part[:idx])
		}
		if len(code_part) == 0 do continue

		strings.builder_reset(&b)
		clear(&want)
		clear(&got)

		fields := strings.fields(code_part, context.temp_allocator)
		for tok in fields {
			if tok == "÷" {
				append(&want, strings.builder_len(b))
			} else if tok == "×" {
				// No break here.
			} else {
				cp, ok := strconv.parse_u64(tok, 16)
				testing.expectf(t, ok, "%s:%d: invalid hex %q", label, line_num, tok)
				if !ok do return
				strings.write_rune(&b, rune(cp))
			}
		}

		s := strings.to_string(b)
		append(&got, 0)
		pos := 0
		for pos < len(s) {
			nxt := next_fn(s, pos)
			if nxt <= pos || nxt > len(s) {
				append(&failures, fmt.aprintf("%s:%d: non-progress or OOB next=%d from pos=%d (len=%d)", label, line_num, nxt, pos, len(s)))
				fail += 1
				break
			}
			pos = nxt
			append(&got, pos)
		}

		if len(got) == len(want) {
			same := true
			for i in 0 ..< len(got) {
				if got[i] != want[i] {
					same = false
					break
				}
			}
			if same {
				pass += 1
				continue
			}
		}

		fail += 1
		if len(failures) < 20 {
			append(&failures, fmt.aprintf("%s:%d: got=%v want=%v | %s", label, line_num, got[:], want[:], trimmed))
		}
	}

	fmt.printfln("%s: %d pass, %d fail (total %d)", label, pass, fail, pass + fail)
	for f in failures {
		fmt.printfln("  FAIL %s", f)
	}
	testing.expect(t, pass > 0, "expected at least one conformance test case")
	testing.expect_value(t, fail, 0)
}

@(private = "file")
run_break_test_file_backward :: proc(t: ^testing.T, label: string, data: string, prev_fn: Boundary_Proc) {
	src := data
	line_num := 0
	pass := 0
	fail := 0
	failures: [dynamic]string
	defer {
		for f in failures do delete(f)
		delete(failures)
	}

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	want: [dynamic]int
	defer delete(want)
	got: [dynamic]int
	defer delete(got)

	for line in strings.split_lines_iterator(&src) {
		line_num += 1
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue

		code_part := trimmed
		if idx := strings.index_byte(code_part, '#'); idx >= 0 {
			code_part = strings.trim_space(code_part[:idx])
		}
		if len(code_part) == 0 do continue

		strings.builder_reset(&b)
		clear(&want)
		clear(&got)

		fields := strings.fields(code_part, context.temp_allocator)
		for tok in fields {
			if tok == "÷" {
				append(&want, strings.builder_len(b))
			} else if tok == "×" {
				// No break here.
			} else {
				cp, ok := strconv.parse_u64(tok, 16)
				testing.expectf(t, ok, "%s:%d: invalid hex %q", label, line_num, tok)
				if !ok do return
				strings.write_rune(&b, rune(cp))
			}
		}

		s := strings.to_string(b)
		append(&got, len(s))
		pos := len(s)
		for pos > 0 {
			prv := prev_fn(s, pos)
			if prv < 0 || prv >= pos {
				append(&failures, fmt.aprintf("%s:%d: non-progress or OOB prev=%d from pos=%d (len=%d)", label, line_num, prv, pos, len(s)))
				fail += 1
				break
			}
			pos = prv
			append(&got, pos)
		}

		slice.reverse(got[:])
		if len(got) == len(want) {
			same := true
			for i in 0 ..< len(got) {
				if got[i] != want[i] {
					same = false
					break
				}
			}
			if same {
				pass += 1
				continue
			}
		}

		fail += 1
		if len(failures) < 20 {
			append(&failures, fmt.aprintf("%s:%d: got=%v want=%v | %s", label, line_num, got[:], want[:], trimmed))
		}
	}

	fmt.printfln("%s (backward): %d pass, %d fail (total %d)", label, pass, fail, pass + fail)
	for f in failures {
		fmt.printfln("  FAIL %s", f)
	}
	testing.expect(t, pass > 0, "expected at least one conformance test case")
	testing.expect_value(t, fail, 0)
}

@(test)
grapheme_break_conformance_18_0_0 :: proc(t: ^testing.T) {
	run_break_test_file(t, "GraphemeBreakTest.txt", GRAPHEME_BREAK_TEST, seg.grapheme_next)
}

@(test)
grapheme_break_conformance_backward_18_0_0 :: proc(t: ^testing.T) {
	run_break_test_file_backward(t, "GraphemeBreakTest.txt", GRAPHEME_BREAK_TEST, seg.grapheme_prev)
}

@(test)
word_break_conformance_18_0_0 :: proc(t: ^testing.T) {
	run_break_test_file(t, "WordBreakTest.txt", WORD_BREAK_TEST, seg.word_next)
}

@(test)
word_break_conformance_backward_18_0_0 :: proc(t: ^testing.T) {
	run_break_test_file_backward(t, "WordBreakTest.txt", WORD_BREAK_TEST, seg.word_prev)
}

@(test)
grapheme_and_word_allocate_nothing :: proc(t: ^testing.T) {
	samples := [?]string{
		"Hello, world! It's 2026-12-10: 3.14, 1,000, don't stop.",
		"👨‍👩‍👧‍👦🇺🇸🇮🇩👍🏽",
		"क्षत्रिय \u094D\u0915 \u179F\u17D2\u178F\u17D2\u179A\u17B8",
		"שלום\"עולם'カタカナ_123\r\n\nnext",
		"\xff\xfea\x80b",
		"",
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)

	for s in samples {
		pos := 0
		for pos < len(s) {
			pos = seg.grapheme_next(s, pos)
		}
		pos = 0
		for pos < len(s) {
			pos = seg.word_next(s, pos)
		}
		pos = len(s)
		for pos > 0 {
			pos = seg.grapheme_prev(s, pos)
		}
		pos = len(s)
		for pos > 0 {
			pos = seg.word_prev(s, pos)
		}
	}

	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
boundary_edge_cases :: proc(t: ^testing.T) {
	// Empty string.
	testing.expect_value(t, seg.grapheme_next("", 0), 0)
	testing.expect_value(t, seg.grapheme_next("", -5), 0)
	testing.expect_value(t, seg.grapheme_next("", 10), 0)
	testing.expect_value(t, seg.word_next("", 0), 0)
	testing.expect_value(t, seg.word_next("", -5), 0)
	testing.expect_value(t, seg.word_next("", 10), 0)

	// Out-of-range start offsets.
	s := "ab"
	testing.expect_value(t, seg.grapheme_next(s, -1), 1)
	testing.expect_value(t, seg.grapheme_next(s, 2), 2)
	testing.expect_value(t, seg.grapheme_next(s, 99), 2)
	testing.expect_value(t, seg.word_next(s, -1), 2)
	testing.expect_value(t, seg.word_next(s, 2), 2)
	testing.expect_value(t, seg.word_next(s, 99), 2)

	// Invalid UTF-8 always makes forward progress and terminates.
	bad := "\xff\x80x\xc0"
	pos := 0
	steps := 0
	for pos < len(bad) {
		nxt := seg.grapheme_next(bad, pos)
		testing.expect(t, nxt > pos && nxt <= len(bad))
		pos = nxt
		steps += 1
	}
	testing.expect_value(t, steps, 4)

	pos = 0
	steps = 0
	for pos < len(bad) {
		nxt := seg.word_next(bad, pos)
		testing.expect(t, nxt > pos && nxt <= len(bad))
		pos = nxt
		steps += 1
	}
	testing.expect_value(t, steps, 4)

	// grapheme_prev edge cases.
	testing.expect_value(t, seg.grapheme_prev("", 0), 0)
	testing.expect_value(t, seg.grapheme_prev("", -5), 0)
	testing.expect_value(t, seg.grapheme_prev("", 10), 0)
	testing.expect_value(t, seg.grapheme_prev(s, 0), 0)
	testing.expect_value(t, seg.grapheme_prev(s, -1), 0)
	testing.expect_value(t, seg.grapheme_prev(s, 2), 1)
	testing.expect_value(t, seg.grapheme_prev(s, 99), 1)

	// Mid-UTF-8 start offsets: steps back to code point start first, returning
	// that offset if it is a boundary (largest forward boundary < start).
	// "aé" = [0:'a', 1..3:'é'] -> boundaries {0, 1, 3}.
	ae := "a\u00e9"
	testing.expect_value(t, seg.grapheme_prev(ae, 3), 1)
	testing.expect_value(t, seg.grapheme_prev(ae, 2), 1) // mid-'é' -> boundary at 1
	testing.expect_value(t, seg.grapheme_prev(ae, 1), 0)
	// "e\u0301" = [0:'e', 1..3:combining acute] -> boundaries {0, 3}.
	e_comb := "e\u0301"
	testing.expect_value(t, seg.grapheme_prev(e_comb, 3), 0)
	testing.expect_value(t, seg.grapheme_prev(e_comb, 2), 0) // mid-combining -> not a boundary -> 0
	testing.expect_value(t, seg.grapheme_prev(e_comb, 1), 0)
	// 4-byte emoji "a😀": [0:'a', 1..5:'😀'] -> boundaries {0, 1, 5}.
	a_emoji := "a\U0001F600"
	testing.expect_value(t, seg.grapheme_prev(a_emoji, 5), 1)
	testing.expect_value(t, seg.grapheme_prev(a_emoji, 4), 1)
	testing.expect_value(t, seg.grapheme_prev(a_emoji, 3), 1)
	testing.expect_value(t, seg.grapheme_prev(a_emoji, 2), 1)
	testing.expect_value(t, seg.grapheme_prev(a_emoji, 1), 0)

	// Invalid UTF-8 backward always makes progress and terminates.
	pos = len(bad)
	steps = 0
	for pos > 0 {
		prv := seg.grapheme_prev(bad, pos)
		testing.expect(t, prv >= 0 && prv < pos)
		pos = prv
		steps += 1
	}
	testing.expect_value(t, steps, 4)

	// Truncated 4-byte sequence: forward treats each byte as U+FFFD, backward matches.
	trunc := "\xf0\x9f\x98"
	testing.expect_value(t, seg.grapheme_prev(trunc, 3), 2)
	testing.expect_value(t, seg.grapheme_prev(trunc, 2), 1)
	testing.expect_value(t, seg.grapheme_prev(trunc, 1), 0)

	// word_prev edge cases.
	testing.expect_value(t, seg.word_prev("", 0), 0)
	testing.expect_value(t, seg.word_prev("", -5), 0)
	testing.expect_value(t, seg.word_prev("", 10), 0)
	testing.expect_value(t, seg.word_prev(s, 0), 0)
	testing.expect_value(t, seg.word_prev(s, -1), 0)
	testing.expect_value(t, seg.word_prev(s, 2), 0)
	testing.expect_value(t, seg.word_prev(s, 99), 0)

	// Mid-UTF-8 start offsets for word_prev.
	// "a é" = [0:'a', 1:' ', 2..4:'é'] -> boundaries {0, 1, 2, 4}.
	a_sp_e := "a \u00e9"
	testing.expect_value(t, seg.word_prev(a_sp_e, 4), 2)
	testing.expect_value(t, seg.word_prev(a_sp_e, 3), 2) // mid-'é' -> boundary at 2
	testing.expect_value(t, seg.word_prev(a_sp_e, 2), 1)
	// "aé" = [0:'a', 1..3:'é'] -> single word {0, 3}.
	testing.expect_value(t, seg.word_prev(ae, 3), 0)
	testing.expect_value(t, seg.word_prev(ae, 2), 0) // mid-'é' -> not a word boundary -> 0
	testing.expect_value(t, seg.word_prev(ae, 1), 0)
	// "a😀" = [0:'a', 1..5:'😀'] -> boundaries {0, 1, 5}.
	testing.expect_value(t, seg.word_prev(a_emoji, 5), 1)
	testing.expect_value(t, seg.word_prev(a_emoji, 4), 1)
	testing.expect_value(t, seg.word_prev(a_emoji, 2), 1)
	testing.expect_value(t, seg.word_prev(a_emoji, 1), 0)

	// Invalid UTF-8 backward always makes progress and terminates for word_prev.
	pos = len(bad)
	steps = 0
	for pos > 0 {
		prv := seg.word_prev(bad, pos)
		testing.expect(t, prv >= 0 && prv < pos)
		pos = prv
		steps += 1
	}
	testing.expect_value(t, steps, 4)

	testing.expect_value(t, seg.word_prev(trunc, 3), 2)
	testing.expect_value(t, seg.word_prev(trunc, 2), 1)
	testing.expect_value(t, seg.word_prev(trunc, 1), 0)
}

@(private = "file")
DIFF_ALPHABET := [?]rune{
	'a', 'b', '1', '2', ' ', '.', ',', '\'', '"', ':', '_',
	'\r', '\n', 0x0085, // CR, LF, Next Line (Control/Newline)
	0x0301,             // Combining Acute Accent (Extend)
	0x200D,             // ZWJ
	0x200C,             // ZWNJ (Extend)
	0x00AD,             // Soft Hyphen (Format / Control)
	0x1F1FA, 0x1F1F8,   // Regional Indicators U, S
	0x1F468, 0x1F469,   // Extended_Pictographic (man, woman)
	0x1F3FD,            // Emoji modifier (Extend)
	0x0915, 0x0937,     // Devanagari KA, SSA (InCB=Consonant)
	0x094D,             // Devanagari Virama (InCB=Linker)
	0x093C,             // Devanagari Nukta (InCB=Extend)
	0x0903,             // Devanagari Visarga (SpacingMark)
	0x0600,             // Arabic Number Sign (Prepend)
	0x1100, 0x1161, 0x11A8, 0xAC00, 0xAC01, // Hangul L, V, T, LV, LVT
	0x05D0,             // Hebrew Alef (Hebrew_Letter)
	0x30A2,             // Katakana A
	0x2000,             // En Quad (WSegSpace)
}

@(private = "file")
check_differential :: proc(t: ^testing.T, label: string, next_fn, prev_fn: Boundary_Proc, seed: u64) {
	rng := rand.create(seed)
	gen := rand.default_random_generator(&rng)

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	fwd: [dynamic]int
	defer delete(fwd)

	for case_idx in 0 ..< 400 {
		strings.builder_reset(&b)
		clear(&fwd)

		n_runes := 1 + int(rand.int63_max(28, gen))
		for _ in 0 ..< n_runes {
			r := DIFF_ALPHABET[int(rand.int63_max(i64(len(DIFF_ALPHABET)), gen))]
			strings.write_rune(&b, r)
		}
		s := strings.to_string(b)

		// Collect all forward boundaries: {0, b1, ..., len(s)}.
		append(&fwd, 0)
		pos := 0
		for pos < len(s) {
			pos = next_fn(s, pos)
			append(&fwd, pos)
		}

		// For every byte offset start in 1..=len(s) (including mid-UTF-8 offsets),
		// prev_fn(s, start) must equal the largest forward boundary strictly < start.
		for start in 1 ..= len(s) {
			want := 0
			for b_off in fwd {
				if b_off < start {
					want = b_off
				} else {
					break
				}
			}
			got := prev_fn(s, start)
			if got != want {
				testing.expectf(t, false, "%s diff case %d start=%d: got=%d want=%d fwd=%v len=%d",
					label, case_idx, start, got, want, fwd[:], len(s))
				return
			}
		}
	}
}

@(test)
grapheme_prev_differential :: proc(t: ^testing.T) {
	check_differential(t, "grapheme", seg.grapheme_next, seg.grapheme_prev, 0x5EED_6A0E_1800)
}

@(test)
word_prev_differential :: proc(t: ^testing.T) {
	check_differential(t, "word", seg.word_next, seg.word_prev, 0x5EED_00D0_1800)
}
