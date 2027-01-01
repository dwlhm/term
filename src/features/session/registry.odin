package feature_session

// Background Session Registry: the viewer's mirror of the core's sessions that
// no pane of this viewer shows. The core owns them (they keep running with no
// viewer at all); entries are refreshed from its rows (EVENT / SESSIONS) and
// dropped when the core removes the session or this viewer attaches it.
// A session is (id, peer): ids are only unique per core, and a viewer mirrors
// this machine's core ("" peer) and each linked peer's it holds a client for.

import "base:runtime"
import proto "../../../packages/session_wire"
Detached_Session_Entry :: struct {
	id:        u32,
	peer:      Registry_Text, // the linked machine whose core runs it ("" = this machine)
	state:     proto.Session_State,
	working:   bool, // its program is at work, not merely open
	attention: bool, // set on Running|Blocked→Prompt, any→Blocked, or any→Exit; cleared by clear_attention
	pid:       u32,
	elapsed_s: u32,
	title:     Registry_Text,
	process:   Registry_Text,
	cwd:       Registry_Text,
	status:    Registry_Text,
}

Registry_Text :: struct {
	buf: [256]u8,
	len: int,
}

Session_Registry :: struct {
	entries:   [dynamic]Detached_Session_Entry,
	allocator: runtime.Allocator,
}

registry_text :: proc(t: ^Registry_Text) -> string { return string(t.buf[:t.len]) }

@(private = "file")
_set_text :: proc(t: ^Registry_Text, s: string) { t.len = copy(t.buf[:], s) }

session_registry_init :: proc(reg: ^Session_Registry, allocator := context.allocator) {
	if reg == nil do return
	reg.allocator = allocator
	reg.entries = make([dynamic]Detached_Session_Entry, allocator)
}

session_registry_destroy :: proc(reg: ^Session_Registry) {
	if reg == nil do return
	delete(reg.entries)
	reg.entries = nil
}

// session_registry_apply_row mirrors one row of peer's core ("" = this
// machine's). shown_here = a pane of this viewer shows it (not a background
// session). Returns true if anything changed.
session_registry_apply_row :: proc(reg: ^Session_Registry, row: proto.Session_Row, peer: string, shown_here: bool) -> bool {
	if reg == nil do return false
	if shown_here do return session_registry_remove(reg, row.id, peer)
	state := row.state
	e := session_registry_find(reg, row.id, peer)
	if e == nil {
		append(&reg.entries, Detached_Session_Entry{id = row.id, state = state})
		e = &reg.entries[len(reg.entries) - 1]
		_set_text(&e.peer, peer)
	} else if e.state != state && (state == .Exit || state == .Blocked || ((e.state == .Running || e.state == .Blocked) && (state == .Prompt || state == .Idle))) {
		e.attention = true
	}
	e.state, e.working, e.pid, e.elapsed_s = state, row.working, row.pid, row.elapsed_s
	_set_text(&e.title, row.title)
	_set_text(&e.process, row.process)
	_set_text(&e.cwd, row.cwd)
	_set_text(&e.status, row.status)
	return true
}

// session_registry_remove drops the entry of session id of peer; true if it
// existed.
session_registry_remove :: proc(reg: ^Session_Registry, id: u32, peer: string) -> bool {
	if reg == nil do return false
	for &e, i in reg.entries {
		if e.id == id && registry_text(&e.peer) == peer {
			ordered_remove(&reg.entries, i)
			return true
		}
	}
	return false
}

// session_registry_remove_peer drops every entry of peer (its link ended);
// true if any existed.
session_registry_remove_peer :: proc(reg: ^Session_Registry, peer: string) -> (removed: bool) {
	if reg == nil do return false
	for i := len(reg.entries) - 1; i >= 0; i -= 1 {
		if registry_text(&reg.entries[i].peer) == peer {
			ordered_remove(&reg.entries, i)
			removed = true
		}
	}
	return
}

// session_registry_find returns the entry of session id of peer, a pointer
// into entries (invalidated by any apply/remove), or nil.
session_registry_find :: proc(reg: ^Session_Registry, id: u32, peer: string) -> ^Detached_Session_Entry {
	if reg == nil do return nil
	for &e in reg.entries do if e.id == id && registry_text(&e.peer) == peer do return &e
	return nil
}

session_registry_attention_count :: proc(reg: ^Session_Registry) -> int {
	if reg == nil do return 0
	count := 0
	for entry in reg.entries do if entry.attention do count += 1
	return count
}

// session_registry_clear_attention resets attention on all entries; returns
// true if any flag was set.
session_registry_clear_attention :: proc(reg: ^Session_Registry) -> bool {
	if reg == nil do return false
	had_attention := session_registry_attention_count(reg) > 0
	for &entry in reg.entries do entry.attention = false
	return had_attention
}

session_registry_count :: proc(reg: ^Session_Registry) -> int {
	return len(reg.entries) if reg != nil else 0
}
