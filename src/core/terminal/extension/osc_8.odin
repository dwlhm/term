package terminal_extension

// OSC 8 hyperlinks: OSC 8 ; <params> ; <uri> ST sets the hyperlink for every
// subsequently written cell, and an empty URI clears it.

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"

// Link ids are u16 and never recycled: cells and state-sync viewers keep an id
// for as long as the session lives, and a click must never resolve to another
// URL. The table grows with the distinct URIs a session prints (ls
// --hyperlink in a large directory) up to the id space.
MAX_HYPERLINKS :: int(max(u16))
MAX_HYPERLINK_URI :: 512 // longer URIs are kept truncated, as before

// Hyperlink_Set_Proc hands the parser the numeric id of the active link (0 for
// none). Ids are stable for the lifetime of the URI in the table.
Hyperlink_Set_Proc :: #type proc(term: rawptr, link_id: u16)

Hyperlink_Table :: struct {
	uris:      [dynamic]string, // id - 1 → URI (owned)
	ids:       map[string]u16,  // URI → id, keys borrow from uris
	active:    u16,
	set_proc:  Hyperlink_Set_Proc,
	allocator: runtime.Allocator,
}

hyperlinks_init :: proc(table: ^Hyperlink_Table, set_proc: Hyperlink_Set_Proc, allocator := context.allocator) {
	if table == nil do return
	table^ = {set_proc = set_proc, allocator = allocator}
	table.uris = make([dynamic]string, allocator)
	table.ids = make(map[string]u16, allocator = allocator)
}

hyperlinks_destroy :: proc(table: ^Hyperlink_Table) {
	if table == nil do return
	for uri in table.uris do delete(uri, table.allocator)
	delete(table.uris)
	delete(table.ids)
	table^ = {}
}

// hyperlinks_count: the number of distinct URIs stored.
hyperlinks_count :: proc(table: ^Hyperlink_Table) -> int {
	return len(table.uris) if table != nil else 0
}

hyperlinks_uri :: proc(table: ^Hyperlink_Table, link_id: u16) -> string {
	if table == nil || link_id == 0 do return ""
	index := int(link_id) - 1
	if index >= len(table.uris) do return ""
	return table.uris[index]
}

@(private = "file")
_hyperlink_scheme_equal :: proc(value, allowed: string) -> bool {
	if len(value) != len(allowed) do return false
	for i in 0..<len(value) {
		b := value[i]
		if b >= 'A' && b <= 'Z' do b += 'a' - 'A'
		if b != allowed[i] do return false
	}
	return true
}

@(private = "file")
_hyperlink_uri_allowed :: proc(uri: string) -> bool {
	colon := strings.index_byte(uri, ':')
	if colon <= 0 do return false
	scheme := uri[:colon]
	allowed := false
	for candidate in ([?]string{"http", "https", "file", "mailto", "ssh"}) {
		if _hyperlink_scheme_equal(scheme, candidate) {
			allowed = true
			break
		}
	}
	if !allowed do return false

	for i := 0; i < len(uri); {
		r, size := utf8.decode_rune_in_string(uri[i:])
		if size <= 0 || (r == utf8.RUNE_ERROR && size == 1) do return false
		if r <= 0x20 || (r >= 0x7f && r <= 0x9f) do return false
		i += size
	}
	return true
}

// hyperlinks_set makes `uri` the active hyperlink and returns its id. An empty
// URI clears the active link, matching the protocol's terminator sequence.
hyperlinks_set :: proc(table: ^Hyperlink_Table, uri: string) -> u16 {
	if table == nil do return 0
	if len(uri) == 0 {
		table.active = 0
		return 0
	}
	if !_hyperlink_uri_allowed(uri) {
		table.active = 0
		return 0
	}

	kept := uri[:min(len(uri), MAX_HYPERLINK_URI)]
	if id, seen := table.ids[kept]; seen {
		table.active = id
		return id
	}
	if len(table.uris) >= MAX_HYPERLINKS {
		// The id space is spent; ids are never recycled, so new links are dropped.
		table.active = 0
		return 0
	}
	owned := strings.clone(kept, table.allocator)
	append(&table.uris, owned)
	id := u16(len(table.uris))
	table.ids[owned] = id
	table.active = id
	return id
}

// osc_8_handler parses "<params>;<uri>" payloads and applies them.
osc_8_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term: rawptr, _: string) -> bool {
	table := (^Hyperlink_Table)(user_data)
	if table == nil do return false

	semicolon := strings.index_byte(payload, ';')
	uri := payload if semicolon < 0 else payload[semicolon + 1:]
	link_id := hyperlinks_set(table, strings.trim_space(uri))
	if table.set_proc != nil do table.set_proc(term, link_id)
	return true
}
