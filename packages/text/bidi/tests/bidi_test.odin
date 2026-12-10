package bidi_tests

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import bidi ".."

@(test)
utf8_string_api_and_reorder :: proc(t: ^testing.T) {
	scratch: bidi.Scratch
	testing.expect_value(t, bidi.scratch_init(&scratch, 64), nil)
	defer bidi.scratch_destroy(&scratch)

	// "abc " + Hebrew alef bet gimel ("אבג") + " 123"
	text := "abc \u05D0\u05D1\u05D2 123"
	levels: [64]u8
	order: [64]i32

	count, base, ok := bidi.bidi_levels(text, .Auto_LTR, levels[:], &scratch)
	testing.expect(t, ok, "expected ok")
	testing.expect_value(t, base, u8(0))
	testing.expect_value(t, count, 11)

	// UAX #9: space between R (אבג) and EN (123) resolves to R (level 1), EN resolves to level 2.
	want_levels := [11]u8{0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2}
	for i in 0 ..< 11 {
		testing.expect_value(t, levels[i], want_levels[i])
	}

	vis_count, reorder_ok := bidi.bidi_reorder(levels[:count], order[:])
	testing.expect(t, reorder_ok, "expected reorder ok")
	testing.expect_value(t, vis_count, 11)
	want_order := [11]i32{0, 1, 2, 3, 8, 9, 10, 7, 6, 5, 4}
	for i in 0 ..< 11 {
		testing.expect_value(t, order[i], want_order[i])
	}
}

@(test)
mirroring_glyph_lookup :: proc(t: ^testing.T) {
	m, ok := bidi.bidi_mirroring_glyph('(')
	testing.expect(t, ok, "expected '(' to have mirroring glyph")
	testing.expect_value(t, m, rune(')'))

	m, ok = bidi.bidi_mirroring_glyph(')')
	testing.expect(t, ok, "expected ')' to have mirroring glyph")
	testing.expect_value(t, m, rune('('))

	m, ok = bidi.bidi_mirroring_glyph('[')
	testing.expect(t, ok, "expected '[' to have mirroring glyph")
	testing.expect_value(t, m, rune(']'))

	_, ok = bidi.bidi_mirroring_glyph('A')
	testing.expect(t, !ok, "expected 'A' to have no mirroring glyph")
}

@(test)
buffer_limits_report_not_ok :: proc(t: ^testing.T) {
	scratch: bidi.Scratch
	testing.expect_value(t, bidi.scratch_init(&scratch, 4), nil)
	defer bidi.scratch_destroy(&scratch)

	levels: [4]u8
	order: [2]i32

	// Scratch too small for 6-rune string.
	_, _, ok := bidi.bidi_levels("abcdef", .Auto_LTR, levels[:], &scratch)
	testing.expect(t, !ok, "expected ok=false when scratch/levels too small")

	// Levels slice too small.
	_, _, ok = bidi.bidi_levels("abcd", .Auto_LTR, levels[:2], &scratch)
	testing.expect(t, !ok, "expected ok=false when levels too small")

	// Nil scratch.
	_, _, ok = bidi.bidi_levels("a", .Auto_LTR, levels[:], nil)
	testing.expect(t, !ok, "expected ok=false when scratch is nil")

	// Reorder output slice too small.
	count, _, ok2 := bidi.bidi_levels("abcd", .Auto_LTR, levels[:], &scratch)
	testing.expect(t, ok2)
	_, reorder_ok := bidi.bidi_reorder(levels[:count], order[:])
	testing.expect(t, !reorder_ok, "expected reorder ok=false when order too small")
}

@(test)
steady_bidi_allocates_nothing :: proc(t: ^testing.T) {
	scratch: bidi.Scratch
	testing.expect_value(t, bidi.scratch_init(&scratch, 256), nil)
	defer bidi.scratch_destroy(&scratch)

	samples := [?]string{
		"Hello, world!",
		"\u05E9\u05DC\u05D5\u05DD (world) 123!",
		"car means \u0633\u064A\u0627\u0631\u0629 in Arabic.",
		"\u2068\u05D0\u05D1\u05D2\u2069 [test (1+2)] \u202Eabc\u202C",
	}
	levels: [256]u8
	order: [256]i32

	// Warmup outside tracking.
	for s in samples {
		n, _, ok := bidi.bidi_levels(s, .Auto_LTR, levels[:], &scratch)
		testing.expect(t, ok)
		_, rok := bidi.bidi_reorder(levels[:n], order[:])
		testing.expect(t, rok)
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)

	for _ in 0 ..< 20 {
		for s in samples {
			for dir in bidi.Direction {
				n, _, ok := bidi.bidi_levels(s, dir, levels[:], &scratch)
				testing.expect(t, ok)
				_, rok := bidi.bidi_reorder(levels[:n], order[:])
				testing.expect(t, rok)
			}
		}
		_, _ = bidi.bidi_mirroring_glyph('(')
	}

	testing.expect_value(t, track.total_allocation_count, 0)
}

// The package may import only Odin's core and base packages and itself.
@(test)
imports_stay_inside_the_library :: proc(t: ^testing.T) {
	root, _ := os.split_path(strings.trim_right(#directory, "/"))
	files: [dynamic]string
	files.allocator = context.temp_allocator
	collect_odin_files(root, &files)
	testing.expect(t, len(files) >= 3, "expected bidi source files")
	for path in files {
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil do continue
		src := string(data)
		for line in strings.split_lines_iterator(&src) {
			l := strings.trim_space(line)
			if !strings.has_prefix(l, "import ") do continue
			q := strings.index_byte(l, '"')
			if q < 0 do continue
			target := l[q + 1:]
			target = target[:strings.index_byte(target, '"')]
			ok :=
				strings.has_prefix(target, "core:") ||
				strings.has_prefix(target, "base:") ||
				strings.has_prefix(target, "..")
			if strings.contains(target, "src/") || strings.contains(target, "packages/") do ok = false
			testing.expectf(t, ok, "%s imports %q", path, target)
		}
	}
}

@(private = "file")
collect_odin_files :: proc(dir: string, out: ^[dynamic]string) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		if e.type == .Directory {
			collect_odin_files(e.fullpath, out)
		} else if strings.has_suffix(e.name, ".odin") {
			append(out, e.fullpath)
		}
	}
}
