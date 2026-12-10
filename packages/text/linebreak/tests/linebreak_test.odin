package linebreak_tests

// Conformance, zero-allocation, import-boundary, and API tests for
// packages/text/linebreak against Unicode 18.0.0 LineBreakTest.txt.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import lb ".."

LINE_BREAK_TEST :: #load("data/LineBreakTest.txt", string)

@(test)
uax14_conformance :: proc(t: ^testing.T) {
	src := LINE_BREAK_TEST
	line_no := 0
	passed := 0
	failed := 0

	text_buf: [dynamic]u8
	defer delete(text_buf)
	expected: [dynamic]int
	defer delete(expected)
	got: [dynamic]int
	defer delete(got)

	first_failures: [dynamic]string
	defer {
		for f in first_failures do delete(f)
		delete(first_failures)
	}

	for raw_line in strings.split_lines_iterator(&src) {
		line_no += 1
		line := raw_line
		if hash := strings.index_byte(line, '#'); hash >= 0 {
			line = line[:hash]
		}
		line = strings.trim_space(line)
		if len(line) == 0 do continue

		clear(&text_buf)
		clear(&expected)
		clear(&got)

		// Parse alternating break markers (÷ / ×) and hex codepoints.
		// Example: × 2757 × 0020 ÷ 2757 ÷
		rest := line
		expect_marker := true
		for len(rest) > 0 {
			rest = strings.trim_left_space(rest)
			if len(rest) == 0 do break
			tok_end := strings.index_any(rest, " \t")
			tok: string
			if tok_end < 0 {
				tok = rest
				rest = ""
			} else {
				tok = rest[:tok_end]
				rest = rest[tok_end + 1:]
			}

			if expect_marker {
				if tok == "÷" {
					append(&expected, len(text_buf))
				} else if tok == "×" {
					// no break
				} else {
					fmt.eprintfln("LineBreakTest.txt:%d: unexpected marker %q", line_no, tok)
					failed += 1
					break
				}
				expect_marker = false
			} else {
				cp, ok := strconv.parse_int(tok, 16)
				if !ok {
					fmt.eprintfln("LineBreakTest.txt:%d: invalid hex codepoint %q", line_no, tok)
					failed += 1
					break
				}
				encoded, n := utf8.encode_rune(rune(cp))
				for b in encoded[:n] {
					append(&text_buf, b)
				}
				expect_marker = true
			}
		}

		text := string(text_buf[:])
		it := lb.iterator_make(text)
		for pos, _ in lb.iterator_next(&it) {
			append(&got, pos)
		}

		// Also verify line_break_next produces the exact same break positions.
		match := len(got) == len(expected)
		if match {
			for i in 0 ..< len(got) {
				if got[i] != expected[i] {
					match = false
					break
				}
			}
		}

		if match && len(text) > 0 {
			cursor := 0
			idx := 0
			for cursor < len(text) {
				pos, _ := lb.line_break_next(text, cursor)
				if idx >= len(expected) || pos != expected[idx] {
					match = false
					break
				}
				cursor = pos
				idx += 1
			}
			if idx != len(expected) {
				match = false
			}
		}

		if match {
			passed += 1
		} else {
			failed += 1
			if len(first_failures) < 20 {
				append(
					&first_failures,
					fmt.aprintf("line %d: got %v want %v | %s", line_no, got[:], expected[:], strings.trim_space(raw_line)),
				)
			}
		}
	}

	fmt.printfln("uax14 LineBreakTest.txt (Unicode 18.0.0): %d pass, %d fail", passed, failed)
	for f in first_failures {
		fmt.printfln("  FAIL %s", f)
	}

	testing.expect(t, passed > 0, "expected conformance test cases to run")
	testing.expect_value(t, failed, 0)
}

@(test)
zero_allocations :: proc(t: ^testing.T) {
	samples := [?]string{
		"",
		"Hello, world! This is a test of UAX #14 line breaking.",
		"Line 1\r\nLine 2\nLine 3\rLine 4\u0085Line 5\u2028Line 6\u2029End",
		"日本語のテキスト「ユニコード」$(12.35) 12.54¢ -1/12",
		"Flags: 🇺🇸🇯🇵🇮🇩 Emoji: 👨‍👩‍👧‍👦 👍🏽",
		"Hebrew: א-ב-ג, word-initial -abc, Brahmic: \u1B05\u1B44\u1B05",
		"Quotes: \"hello\" ‘world’ «bonjour» \u200B   after-zw",
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)

	for s in samples {
		it := lb.iterator_make(s)
		for _, _ in lb.iterator_next(&it) {}

		cursor := 0
		for cursor < len(s) {
			pos, _ := lb.line_break_next(s, cursor)
			if pos <= cursor do break
			cursor = pos
		}
	}

	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
mandatory_vs_allowed_and_edge_cases :: proc(t: ^testing.T) {
	// Empty string: no breaks.
	{
		it := lb.iterator_make("")
		pos, kind, ok := lb.iterator_next(&it)
		testing.expect_value(t, pos, 0)
		testing.expect_value(t, kind, lb.Break.Mandatory)
		testing.expect_value(t, ok, false)

		p2, k2 := lb.line_break_next("", 0)
		testing.expect_value(t, p2, 0)
		testing.expect_value(t, k2, lb.Break.Mandatory)
	}

	// Hard breaks (LF, CRLF, CR, NEL, LS, PS) are Mandatory; spaces are Allowed.
	{
		s := "ab cd\r\nef\ngh"
		it := lb.iterator_make(s)
		p1, k1, ok1 := lb.iterator_next(&it)
		testing.expect_value(t, ok1, true)
		testing.expect_value(t, p1, 3) // after "ab "
		testing.expect_value(t, k1, lb.Break.Allowed)

		p2, k2, ok2 := lb.iterator_next(&it)
		testing.expect_value(t, ok2, true)
		testing.expect_value(t, p2, 7) // after "cd\r\n"
		testing.expect_value(t, k2, lb.Break.Mandatory)

		p3, k3, ok3 := lb.iterator_next(&it)
		testing.expect_value(t, ok3, true)
		testing.expect_value(t, p3, 10) // after "ef\n"
		testing.expect_value(t, k3, lb.Break.Mandatory)

		p4, k4, ok4 := lb.iterator_next(&it)
		testing.expect_value(t, ok4, true)
		testing.expect_value(t, p4, len(s)) // eot
		testing.expect_value(t, k4, lb.Break.Mandatory)

		_, _, ok5 := lb.iterator_next(&it)
		testing.expect_value(t, ok5, false)
	}

	// Invalid UTF-8 bytes do not hang and finish cleanly at len(s).
	{
		bad_bytes := [?]u8{0xFF, 0xFE, ' ', 0x80}
		bad := string(bad_bytes[:])
		it := lb.iterator_make(bad)
		count := 0
		last := 0
		for pos, _ in lb.iterator_next(&it) {
			testing.expect(t, pos > last, "positions must strictly increase")
			last = pos
			count += 1
		}
		testing.expect_value(t, last, len(bad))
		testing.expect(t, count > 0, "expected at least eot break")
	}
}

// The package may import only Odin's core and base packages and itself.
@(test)
imports_stay_inside_the_library :: proc(t: ^testing.T) {
	root, _ := os.split_path(strings.trim_right(#directory, "/"))
	files: [dynamic]string
	files.allocator = context.temp_allocator
	collect_odin_files(root, &files)
	testing.expect(t, len(files) >= 4, "expected package source files")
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
			ok := strings.has_prefix(target, "core:") || strings.has_prefix(target, "base:") || strings.has_prefix(target, "..")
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
