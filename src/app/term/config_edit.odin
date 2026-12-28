package term

// Comment-preserving JSON5 configuration editor for Settings (chrome-on-demand 9t).
// Edits only the targeted key path so user comments, formatting and unrelated keys stay intact.
// Every write follows symlinks, validates the result with config_parse_json5, and replaces the
// file atomically (temp file + rename keeping file permissions).

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// config_parse_error_line returns the 1-based line number of the first JSON5 syntax error in
// data, or 0 when data tokenizes cleanly (e.g. type mismatch during unmarshal).
config_parse_error_line :: proc(data: []byte) -> int {
	if len(data) == 0 do return 0
	src := string(data)
	t := json.make_tokenizer(src, .JSON5)
	for {
		tok, err := json.get_token(&t)
		if err == .EOF || tok.kind == .EOF do return 0
		if err != nil {
			offset := clamp(t.offset, 0, len(src))
			line := 1
			for i in 0 ..< offset do if src[i] == '\n' do line += 1
			return line
		}
	}
}

// _json5_object_edit replaces or inserts `key` with raw JSON5 `value` inside the JSON5 object
// slice `obj` (which must start with '{' and end with '}').
@(private = "file")
_json5_object_edit :: proc(obj, key, value, indent: string, allocator := context.temp_allocator) -> (edited: string, ok: bool) {
	t := json.make_tokenizer(obj, .JSON5)
	tok, err := json.get_token(&t)
	if err != nil || tok.kind != .Open_Brace do return "", false

	depth := 1
	val_start := -1
	key_next := true
	is_ours := false
	for {
		last := tok
		tok, err = json.get_token(&t)
		if err != nil do return "", false
		start := tok.offset
		end := tok.offset + len(tok.text)

		if is_ours && val_start < 0 && tok.kind != .Colon {
			val_start = start
		}

		// Track brace/bracket nesting, remembering if this token closed our value.
		entering := false
		#partial switch tok.kind {
		case .Open_Brace, .Open_Bracket:
			depth += 1
			entering = true
		case .Close_Brace, .Close_Bracket:
			depth -= 1
		}

		if depth == 0 {
			if val_start >= 0 do return "", false // key had no value
			before := obj[:last.offset + len(last.text)]
			comma := "" if last.kind == .Comma || last.kind == .Open_Brace else ","
			between := obj[len(before):start]
			nl := "" if strings.has_suffix(between, "\n") else "\n"
			// Match closing brace indent (two fewer spaces than inner indent).
			close_nl := "" if len(indent) == 0 else "\n"
			close_indent := indent[:max(0, len(indent) - 2)] if len(indent) >= 2 else ""
			return strings.concatenate({before, comma, between, nl, indent, key, ": ", value, ",", close_nl, close_indent, obj[start:]}, allocator), true
		}

		if depth == 1 && val_start >= 0 {
			// Single-token value or closing brace/bracket of a nested value.
			return strings.concatenate({obj[:val_start], value, obj[end:]}, allocator), true
		}
		if depth > 1 || entering do continue

		if tok.kind == .Comma {
			key_next = true
		} else if key_next {
			key_next = false
			is_ours = strings.trim(tok.text, "\"'") == key
		}
	}
}

// _json5_find_object finds the byte range [start, end) (inclusive of '{' and '}') of the
// direct child object named `key` inside `obj`.
@(private = "file")
_json5_find_object :: proc(obj, key: string) -> (start, end: int, found: bool) {
	t := json.make_tokenizer(obj, .JSON5)
	tok, err := json.get_token(&t)
	if err != nil || tok.kind != .Open_Brace do return 0, 0, false

	depth := 1
	key_next := true
	is_ours := false
	await_val := false
	obj_start := -1
	for {
		tok, err = json.get_token(&t)
		if err != nil do return 0, 0, false
		if await_val && tok.kind != .Colon {
			await_val = false
			if tok.kind == .Open_Brace && depth == 1 {
				obj_start = tok.offset
			} else {
				is_ours = false
			}
		}

		#partial switch tok.kind {
		case .Open_Brace, .Open_Bracket:
			depth += 1
		case .Close_Brace, .Close_Bracket:
			depth -= 1
			if depth == 1 && obj_start >= 0 {
				return obj_start, tok.offset + len(tok.text), true
			}
			if depth == 0 do return 0, 0, false
		}

		if depth == 1 && obj_start < 0 {
			if tok.kind == .Comma {
				key_next = true
			} else if key_next {
				key_next = false
				is_ours = strings.trim(tok.text, "\"'") == key
				if is_ours do await_val = true
			}
		}
	}
}

// config_edit_key_path updates a top-level or nested JSON5 key path (length 1 or 2) inside
// `source`, preserving all comments and unrelated keys. `value_json5` must be a valid JSON5
// value literal (e.g. "13.0", "true", "\"Fira Code\"").
config_edit_key_path :: proc(source: string, path: []string, value_json5: string, allocator := context.temp_allocator) -> (edited: string, ok: bool) {
	if len(path) == 0 || len(path) > 2 || len(value_json5) == 0 do return "", false

	if len(strings.trim_space(source)) == 0 {
		if len(path) == 1 {
			return strings.concatenate({"{\n  ", path[0], ": ", value_json5, ",\n}\n"}, allocator), true
		}
		return strings.concatenate({"{\n  ", path[0], ": {\n    ", path[1], ": ", value_json5, ",\n  },\n}\n"}, allocator), true
	}

	if len(path) == 1 {
		return _json5_object_edit(source, path[0], value_json5, "  ", allocator)
	}

	// Nested key (e.g. font.size): edit inside existing object or append a new parent object.
	if s, e, found := _json5_find_object(source, path[0]); found {
		inner, inner_ok := _json5_object_edit(source[s:e], path[1], value_json5, "    ", allocator)
		if !inner_ok do return "", false
		return strings.concatenate({source[:s], inner, source[e:]}, allocator), true
	}
	nested := strings.concatenate({"{\n    ", path[1], ": ", value_json5, ",\n  }"}, allocator)
	return _json5_object_edit(source, path[0], nested, "  ", allocator)
}

// config_save_value edits one key path in the config file at `path`, validates the resulting
// JSON5, and writes it atomically preserving symlinks and file mode. Empty string = success.
config_save_value :: proc(path: string, key_path: []string, value_json5: string) -> (failure: string) {
	real_buf: [4096]u8
	real := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator), raw_data(real_buf[:]))
	if real == nil do return fmt.tprintf("cannot find %q", path)
	target := string(real)

	source, read_err := os.read_entire_file(target, context.temp_allocator)
	if read_err != nil do return fmt.tprintf("cannot read %q (%v)", path, read_err)
	probe := new(App_Config, context.temp_allocator)
	if !config_parse_json5(probe, source) do return fmt.tprintf("%q is not valid JSON5", path)

	edited, ok := config_edit_key_path(string(source), key_path, value_json5)
	if !ok do return fmt.tprintf("cannot edit %q", path)
	if !config_parse_json5(probe, transmute([]byte)edited) do return fmt.tprintf("edited %q is not valid JSON5", path)

	info, stat_err := os.stat(target, context.temp_allocator)
	if stat_err != nil do return fmt.tprintf("cannot stat %q (%v)", path, stat_err)
	tmp := fmt.tprintf("%s.tmp.%d", target, os.get_pid())
	err := os.write_entire_file(tmp, edited, info.mode)
	if err == nil do err = os.rename(tmp, target)
	if err != nil {
		_ = os.remove(tmp)
		return fmt.tprintf("cannot write %q (%v)", path, err)
	}
	return ""
}
