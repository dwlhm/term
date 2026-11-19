package feature_session_proto_tests

// SS32: every public message kind — a request, answer, progress or notice of
// the session catalog, and every kind on an attach channel (MSG_V_*) — is
// documented in docs/PROTOCOL.md as its name followed by its number:
// `NARROW` (116 …). The kinds are read from this package's source, so a new
// kind fails here until the docs name it.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private = "file")
PROTO_DIR :: "src/features/session_proto/"

@(test)
test_ss32_every_public_kind_is_documented :: proc(t: ^testing.T) {
	values := _kind_values()
	doc, err := os.read_entire_file("docs/PROTOCOL.md", context.temp_allocator)
	if !testing.expectf(t, err == nil, "docs/PROTOCOL.md: %v", err) do return
	public := _public_kinds(values)
	testing.expectf(t, len(public) > 40, "found the public kinds (%d)", len(public))
	for name in public {
		short := name[len("MSG_"):]
		testing.expectf(t, _documented(string(doc), short, values[name]), "docs/PROTOCOL.md does not document `%s` (%d)", short, values[name])
	}
}

// _kind_values: every MSG_NAME :: u8(N) of the package's msg*.odin files.
@(private = "file")
_kind_values :: proc() -> map[string]int {
	out := make(map[string]int, context.temp_allocator)
	files, _ := os.read_directory_by_path(PROTO_DIR, -1, context.temp_allocator)
	for f in files {
		if !strings.has_prefix(f.name, "msg") || !strings.has_suffix(f.name, ".odin") do continue
		src, _ := os.read_entire_file(f.fullpath, context.temp_allocator)
		for line in strings.split_lines(string(src), context.temp_allocator) {
			if !strings.has_prefix(line, "MSG_") do continue
			name := strings.trim_space(line[:strings.index(line, "::") if strings.contains(line, "::") else 0])
			at := strings.index(line, ":: u8(")
			if at < 0 || name == "" do continue
			rest := line[at + len(":: u8("):]
			if v, ok := strconv.parse_int(rest[:strings.index_byte(rest, ')')]); ok do out[name] = v
		}
	}
	return out
}

// _public_kinds: the kinds named in session_catalog, and the MSG_V_* ones.
@(private = "file")
_public_kinds :: proc(values: map[string]int) -> []string {
	src, _ := os.read_entire_file(PROTO_DIR + "protocol.odin", context.temp_allocator)
	s := string(src)
	from := strings.index(s, "session_catalog :=")
	catalog := s[from:][:strings.index(s[from:], "\n}")]
	out := make([dynamic]string, context.temp_allocator)
	for name in values {
		if strings.has_prefix(name, "MSG_V_") || _names(catalog, name) do append(&out, name)
	}
	return out[:]
}

// _names: text has name as a whole word.
@(private = "file")
_names :: proc(text, name: string) -> bool {
	for at := 0; at < len(text); {
		i := strings.index(text[at:], name)
		if i < 0 do return false
		i += at
		end := i + len(name)
		if (i == 0 || !_word(text[i - 1])) && (end == len(text) || !_word(text[end])) do return true
		at = end
	}
	return false
}

// _documented: doc has short (a whole word), then optionally "`", then " (",
// then its number.
@(private = "file")
_documented :: proc(doc, short: string, value: int) -> bool {
	want := fmt.tprintf("(%d", value)
	for at := 0; at < len(doc); {
		i := strings.index(doc[at:], short)
		if i < 0 do return false
		i += at
		end := i + len(short)
		at = end
		if i > 0 && _word(doc[i - 1]) || end < len(doc) && _word(doc[end]) do continue
		rest := strings.trim_left(strings.trim_prefix(doc[end:], "`"), " ")
		if strings.has_prefix(rest, want) && (len(rest) == len(want) || !_digit(rest[len(want)])) do return true
	}
	return false
}

@(private = "file")
_word :: proc(b: u8) -> bool { return b == '_' || _digit(b) || (b | 0x20 >= 'a' && b | 0x20 <= 'z') }

@(private = "file")
_digit :: proc(b: u8) -> bool { return b >= '0' && b <= '9' }
