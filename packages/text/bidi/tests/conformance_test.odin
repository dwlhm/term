package bidi_tests

// Official UAX #9 conformance runner against Unicode 18.0.0:
//   - data/BidiTest.txt
//   - data/BidiCharacterTest.txt
// Every line (and every paragraph-direction bit in BidiTest.txt) is tested
// for resolved levels, visual reordering, and (in BidiCharacterTest) resolved
// paragraph base level. Zero skips allowed.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import bidi ".."

@(private = "file")
MAX_TEST_LEN :: 512

@(test)
bidi_test_conformance :: proc(t: ^testing.T) {
	path := fmt.tprintf("%sdata/BidiTest.txt", #directory)
	data, err := os.read_entire_file(path, context.allocator)
	testing.expect_value(t, err, nil)
	if err != nil do return
	defer delete(data)

	scratch: bidi.Scratch
	alloc_err := bidi.scratch_init(&scratch, MAX_TEST_LEN)
	testing.expect_value(t, alloc_err, nil)
	defer bidi.scratch_destroy(&scratch)

	want_levels: [MAX_TEST_LEN]u8
	want_levels_len := 0
	want_order: [MAX_TEST_LEN]i32
	want_order_len := 0

	classes_buf: [MAX_TEST_LEN]bidi.Class
	got_levels: [MAX_TEST_LEN]u8
	got_order: [MAX_TEST_LEN]i32

	pass := 0
	fail := 0
	line_no := 0

	src := string(data)
	for raw_line in strings.split_lines_iterator(&src) {
		line_no += 1
		line := strip_comment(raw_line)
		if len(line) == 0 do continue

		if strings.has_prefix(line, "@Levels:") {
			rest := strings.trim_space(line[len("@Levels:"):])
			want_levels_len = parse_levels(rest, want_levels[:])
			continue
		}
		if strings.has_prefix(line, "@Reorder:") {
			rest := strings.trim_space(line[len("@Reorder:"):])
			want_order_len = parse_i32_list(rest, want_order[:])
			continue
		}
		if line[0] == '@' {
			continue
		}

		semi := strings.index_byte(line, ';')
		if semi < 0 {
			fail += 1
			if fail <= 10 {
				fmt.printfln("BidiTest:%d: malformed line %q", line_no, line)
			}
			continue
		}

		input_str := strings.trim_space(line[:semi])
		bitset_str := strings.trim_space(line[semi + 1:])
		bitset, bitset_ok := strconv.parse_u64_of_base(bitset_str, 16)
		if !bitset_ok {
			fail += 1
			if fail <= 10 {
				fmt.printfln("BidiTest:%d: invalid bitset %q", line_no, bitset_str)
			}
			continue
		}

		n, parse_ok := parse_class_list(input_str, classes_buf[:])
		if !parse_ok {
			fail += 1
			if fail <= 10 {
				fmt.printfln("BidiTest:%d: invalid class list %q", line_no, input_str)
			}
			continue
		}

		// Bitset: 1 = auto-LTR, 2 = LTR, 4 = RTL.
		dirs := [3]struct {
			bit: u64,
			dir: bidi.Direction,
		}{
			{1, .Auto_LTR},
			{2, .LTR},
			{4, .RTL},
		}

		for d in dirs {
			if (bitset & d.bit) == 0 do continue

			_, ok := bidi.bidi_levels_classes(classes_buf[:n], d.dir, got_levels[:n], &scratch)
			order_len, reorder_ok := bidi.bidi_reorder(got_levels[:n], got_order[:])

			matched := ok && reorder_ok && n == want_levels_len && order_len == want_order_len
			if matched {
				for i in 0 ..< n {
					if got_levels[i] != want_levels[i] {
						matched = false
						break
					}
				}
			}
			if matched {
				for i in 0 ..< order_len {
					if got_order[i] != want_order[i] {
						matched = false
						break
					}
				}
			}

			if matched {
				pass += 1
			} else {
				fail += 1
				if fail <= 10 {
					fmt.printfln(
						"BidiTest:%d (%v): FAIL input=%q\n  got  levels=%v order=%v\n  want levels=%v order=%v",
						line_no,
						d.dir,
						input_str,
						got_levels[:n],
						got_order[:order_len],
						want_levels[:want_levels_len],
						want_order[:want_order_len],
					)
				}
			}
		}
	}

	fmt.printfln("BidiTest.txt: %d pass, %d fail", pass, fail)
	testing.expect(t, pass > 0, "expected BidiTest.txt cases to run")
	testing.expect_value(t, fail, 0)
}

@(test)
bidi_character_test_conformance :: proc(t: ^testing.T) {
	path := fmt.tprintf("%sdata/BidiCharacterTest.txt", #directory)
	data, err := os.read_entire_file(path, context.allocator)
	testing.expect_value(t, err, nil)
	if err != nil do return
	defer delete(data)

	scratch: bidi.Scratch
	alloc_err := bidi.scratch_init(&scratch, MAX_TEST_LEN)
	testing.expect_value(t, alloc_err, nil)
	defer bidi.scratch_destroy(&scratch)

	runes_buf: [MAX_TEST_LEN]rune
	want_levels: [MAX_TEST_LEN]u8
	want_order: [MAX_TEST_LEN]i32
	got_levels: [MAX_TEST_LEN]u8
	got_order: [MAX_TEST_LEN]i32

	pass := 0
	fail := 0
	line_no := 0

	src := string(data)
	for raw_line in strings.split_lines_iterator(&src) {
		line_no += 1
		line := strip_comment(raw_line)
		if len(line) == 0 do continue

		fields: [5]string
		field_count := 0
		rem := line
		for field_count < 5 {
			semi := strings.index_byte(rem, ';')
			if semi < 0 {
				fields[field_count] = strings.trim_space(rem)
				field_count += 1
				break
			}
			fields[field_count] = strings.trim_space(rem[:semi])
			field_count += 1
			rem = rem[semi + 1:]
		}
		if field_count != 5 {
			fail += 1
			if fail <= 10 {
				fmt.printfln("BidiCharacterTest:%d: expected 5 fields, got %d", line_no, field_count)
			}
			continue
		}

		n := parse_hex_runes(fields[0], runes_buf[:])
		dir_num, _ := strconv.parse_int(fields[1])
		want_base_num, _ := strconv.parse_int(fields[2])
		want_levels_len := parse_levels(fields[3], want_levels[:])
		want_order_len := parse_i32_list(fields[4], want_order[:])

		dir: bidi.Direction
		switch dir_num {
		case 0:
			dir = .LTR
		case 1:
			dir = .RTL
		case 2:
			dir = .Auto_LTR
		case:
			fail += 1
			if fail <= 10 {
				fmt.printfln("BidiCharacterTest:%d: unknown direction %d", line_no, dir_num)
			}
			continue
		}

		got_base, ok := bidi.bidi_levels_runes(runes_buf[:n], dir, got_levels[:n], &scratch)
		order_len, reorder_ok := bidi.bidi_reorder(got_levels[:n], got_order[:])

		matched :=
			ok &&
			reorder_ok &&
			got_base == u8(want_base_num) &&
			n == want_levels_len &&
			order_len == want_order_len
		if matched {
			for i in 0 ..< n {
				if got_levels[i] != want_levels[i] {
					matched = false
					break
				}
			}
		}
		if matched {
			for i in 0 ..< order_len {
				if got_order[i] != want_order[i] {
					matched = false
					break
				}
			}
		}

		if matched {
			pass += 1
		} else {
			fail += 1
			if fail <= 10 {
				fmt.printfln(
					"BidiCharacterTest:%d (%v): FAIL cps=%q\n  got  base=%d levels=%v order=%v\n  want base=%d levels=%v order=%v",
					line_no,
					dir,
					fields[0],
					got_base,
					got_levels[:n],
					got_order[:order_len],
					want_base_num,
					want_levels[:want_levels_len],
					want_order[:want_order_len],
				)
			}
		}
	}

	fmt.printfln("BidiCharacterTest.txt: %d pass, %d fail", pass, fail)
	testing.expect(t, pass > 0, "expected BidiCharacterTest.txt cases to run")
	testing.expect_value(t, fail, 0)
}

@(private = "file")
strip_comment :: proc(line: string) -> string {
	s := line
	if hash := strings.index_byte(s, '#'); hash >= 0 {
		s = s[:hash]
	}
	return strings.trim_space(s)
}

@(private = "file")
next_token :: proc(s: ^string) -> (tok: string, ok: bool) {
	rem := s^
	i := 0
	for i < len(rem) && (rem[i] == ' ' || rem[i] == '\t') {
		i += 1
	}
	if i >= len(rem) {
		s^ = ""
		return "", false
	}
	start := i
	for i < len(rem) && rem[i] != ' ' && rem[i] != '\t' {
		i += 1
	}
	s^ = rem[i:]
	return rem[start:i], true
}

@(private = "file")
parse_levels :: proc(s: string, out: []u8) -> int {
	rem := s
	n := 0
	for tok in next_token(&rem) {
		if tok == "x" {
			out[n] = bidi.LEVEL_REMOVED
		} else {
			v, _ := strconv.parse_u64_of_base(tok, 10)
			out[n] = u8(v)
		}
		n += 1
	}
	return n
}

@(private = "file")
parse_i32_list :: proc(s: string, out: []i32) -> int {
	rem := s
	n := 0
	for tok in next_token(&rem) {
		v, _ := strconv.parse_int(tok)
		out[n] = i32(v)
		n += 1
	}
	return n
}

@(private = "file")
parse_hex_runes :: proc(s: string, out: []rune) -> int {
	rem := s
	n := 0
	for tok in next_token(&rem) {
		v, _ := strconv.parse_u64_of_base(tok, 16)
		out[n] = rune(v)
		n += 1
	}
	return n
}

@(private = "file")
parse_class_list :: proc(s: string, out: []bidi.Class) -> (int, bool) {
	rem := s
	n := 0
	for tok in next_token(&rem) {
		cls, ok := parse_class_token(tok)
		if !ok do return 0, false
		out[n] = cls
		n += 1
	}
	return n, true
}

@(private = "file")
parse_class_token :: proc(tok: string) -> (bidi.Class, bool) {
	switch tok {
	case "L":
		return .L, true
	case "R":
		return .R, true
	case "AL":
		return .AL, true
	case "EN":
		return .EN, true
	case "ES":
		return .ES, true
	case "ET":
		return .ET, true
	case "AN":
		return .AN, true
	case "CS":
		return .CS, true
	case "NSM":
		return .NSM, true
	case "BN":
		return .BN, true
	case "B":
		return .B, true
	case "S":
		return .S, true
	case "WS":
		return .WS, true
	case "ON":
		return .ON, true
	case "LRE":
		return .LRE, true
	case "LRO":
		return .LRO, true
	case "RLE":
		return .RLE, true
	case "RLO":
		return .RLO, true
	case "PDF":
		return .PDF, true
	case "LRI":
		return .LRI, true
	case "RLI":
		return .RLI, true
	case "FSI":
		return .FSI, true
	case "PDI":
		return .PDI, true
	}
	return .L, false
}
