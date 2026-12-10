package segment_tests

// UAX #29 (Unicode 18.0.0) conformance tests against Unicode's official
// GraphemeBreakTest.txt and WordBreakTest.txt, plus zero-allocation and
// edge-case checks. License for test data: data/license.txt.

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import seg ".."

GRAPHEME_BREAK_TEST :: #load("data/GraphemeBreakTest.txt", string)
WORD_BREAK_TEST     :: #load("data/WordBreakTest.txt", string)

@(private = "file")
Next_Proc :: #type proc(s: string, start: int) -> int

@(private = "file")
run_break_test_file :: proc(t: ^testing.T, label: string, data: string, next_fn: Next_Proc) {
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

@(test)
grapheme_break_conformance_18_0_0 :: proc(t: ^testing.T) {
	run_break_test_file(t, "GraphemeBreakTest.txt", GRAPHEME_BREAK_TEST, seg.grapheme_next)
}

@(test)
word_break_conformance_18_0_0 :: proc(t: ^testing.T) {
	run_break_test_file(t, "WordBreakTest.txt", WORD_BREAK_TEST, seg.word_next)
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
}
