package feature_multiplexer

// feature_multiplexer: Multi-pane focus routing, swap, layout operations, and pane lifecycle.
// Part of Tier 2 Feature Composition Layer.
//
// Zero horizontal coupling with other features.
// Manages Terminal PTY panes.

import "base:runtime"
import chrome_splits "../../../packages/splits"
import session "../session"

Pane_Kind :: enum {
	Terminal,
}

Pane_Entry :: struct {
	id:           u32,
	kind:         Pane_Kind,
	session:      ^session.Terminal_Session,
	surface_id:   u16,           // 0 = Root session pane, >0 = OSC 8400 surface
	is_floating:  bool,          // true for floating/popup panes (OSC 8400;3)
	z:            int,           // stacking order for floating panes; focus raises it
	program_z:    int,           // the z the pane's program last asked for
	is_minimized: bool,          // a floating pane the user put away: no rect until it gets focus
	placed:               Maybe([2]f32), // where the user dragged it, logical px from the content area's origin
	sized:                Maybe([2]f32), // the size the user gave it, logical px; not a delta: the program's size follows it
	resize_want:          [2]f32,        // during a resize: the size at the pointer, past any limit
	popup_maximized:      bool,          // floating popup expanded to fill content area
	popup_restore_placed: Maybe([2]f32),
	popup_restore_sized:  Maybe([2]f32),
	popup:                Popup_Session, // set for a floating pane that shows a session of its own in a tab
	rect:         [4]f32,
	is_focused:   bool,
	is_zoomed:    bool,
	saved_rect:   [4]f32,
}

POPUP_TITLE_MAX :: 64

// Popup_Session: a session shown as a popup of a tab. It is no surface of another program, and
// is in no split tree.
Popup_Session :: struct {
	tab_id:         u32, // the tab it belongs to; 0 = the pane is no popup session
	return_pane_id: u32, // the tab's pane that gets the focus back
	title_buf:      [POPUP_TITLE_MAX]u8,
	title_len:      int,
}

Multiplexer :: struct {
	panes:           [dynamic]Pane_Entry,
	focused_pane_id: u32,
	next_pane_id:    u32,
	zoomed_pane_id:  u32, // 0 if no pane zoomed
	provider:        session.Session_Provider,
	allocator:       runtime.Allocator,
}

multiplexer_init :: proc(m: ^Multiplexer, provider: session.Session_Provider, allocator := context.allocator) {
	if m == nil do return
	m.provider = provider
	m.allocator = allocator
	m.next_pane_id = 1
	m.focused_pane_id = 0
	m.zoomed_pane_id = 0
	m.panes = make([dynamic]Pane_Entry, allocator)
}

// multiplexer_destroy releases every pane's session; kill_sessions = false
// leaves their programs running in the background (a viewer that goes away).
multiplexer_destroy :: proc(m: ^Multiplexer, kill_sessions: bool) {
	if m == nil do return
	for &p in m.panes {
		if p.surface_id == 0 {
			session.session_provider_release(&m.provider, p.session, kill_sessions)
		}
		p.session = nil
	}
	delete(m.panes)
	m.panes = nil
	m.focused_pane_id = 0
	m.zoomed_pane_id = 0
}

// multiplexer_create_terminal_pane starts config's program through the provider. 0 = it could not.
multiplexer_create_terminal_pane :: proc(m: ^Multiplexer, config: session.Session_Config) -> (pane_id: u32) {
	if m == nil || m.provider.spawn == nil do return 0
	sess := m.provider.spawn(m.provider.user, config)
	if sess == nil do return 0
	return multiplexer_add_terminal_pane(m, sess)
}

// multiplexer_add_terminal_pane shows an existing session (an attached background one) in a new pane.
multiplexer_add_terminal_pane :: proc(m: ^Multiplexer, sess: ^session.Terminal_Session, surface_id: u16 = 0) -> (pane_id: u32) {
	if m == nil || sess == nil do return 0
	pane_id = m.next_pane_id
	m.next_pane_id += 1

	p: Pane_Entry
	p.id = pane_id
	p.kind = .Terminal
	p.session = sess
	p.surface_id = surface_id
	p.is_focused = (len(m.panes) == 0)
	p.is_zoomed = false

	append(&m.panes, p)
	if p.is_focused {
		m.focused_pane_id = pane_id
	}

	return pane_id
}

pane_is_popup_session :: proc(p: ^Pane_Entry) -> bool {
	return p != nil && p.popup.tab_id != 0
}

// pane_popup_title points into p.
pane_popup_title :: proc(p: ^Pane_Entry) -> string {
	return string(p.popup.title_buf[:p.popup.title_len])
}

// multiplexer_make_popup_session makes a popup of tab_id out of a session's own pane. title is cut
// to POPUP_TITLE_MAX bytes; the caller cuts it at a rune.
multiplexer_make_popup_session :: proc(m: ^Multiplexer, pane_id, tab_id: u32, title: string) -> bool {
	p := multiplexer_get_pane(m, pane_id)
	if p == nil || p.surface_id != 0 || tab_id == 0 do return false
	p.is_floating = true
	p.popup = {tab_id = tab_id}
	p.popup.title_len = copy(p.popup.title_buf[:], title)
	return true
}

multiplexer_find_surface_pane :: proc(m: ^Multiplexer, sess: ^session.Terminal_Session, surface_id: u16) -> ^Pane_Entry {
	if m == nil || sess == nil do return nil
	for i in 0 ..< len(m.panes) {
		if m.panes[i].session == sess && m.panes[i].surface_id == surface_id {
			return &m.panes[i]
		}
	}
	return nil
}

// multiplexer_close_pane removes a pane. kill: its terminal session ends
// (false: the program keeps running in the core, a background session). The
// caller decides; a surface pane only closes its surface.
multiplexer_close_pane :: proc(m: ^Multiplexer, pane_id: u32, kill: bool) -> bool {
	if m == nil do return false

	idx := -1
	for i in 0..<len(m.panes) {
		if m.panes[i].id == pane_id {
			idx = i
			break
		}
	}
	if idx < 0 do return false

	if m.panes[idx].surface_id == 0 {
		session.session_provider_release(&m.provider, m.panes[idx].session, kill)
	} else {
		session.session_close_pane(m.panes[idx].session, m.panes[idx].surface_id)
	}
	m.panes[idx].session = nil

	ordered_remove(&m.panes, idx)

	if m.zoomed_pane_id == pane_id {
		m.zoomed_pane_id = 0
	}

	// Update focus if closed pane was focused
	if m.focused_pane_id == pane_id {
		if len(m.panes) > 0 {
			m.focused_pane_id = 0
			if next := _heir(m, min(idx, len(m.panes) - 1)); next != nil do multiplexer_focus_pane(m, next.id)
		} else {
			m.focused_pane_id = 0
		}
	}

	return true
}

multiplexer_get_pane :: proc(m: ^Multiplexer, pane_id: u32) -> ^Pane_Entry {
	if m == nil do return nil
	for i in 0..<len(m.panes) {
		if m.panes[i].id == pane_id {
			return &m.panes[i]
		}
	}
	return nil
}

multiplexer_get_focused_pane :: proc(m: ^Multiplexer) -> ^Pane_Entry {
	if m == nil || m.focused_pane_id == 0 do return nil
	return multiplexer_get_pane(m, m.focused_pane_id)
}

// multiplexer_raise_pane puts a floating pane above all others.
multiplexer_raise_pane :: proc(m: ^Multiplexer, p: ^Pane_Entry) {
	if m == nil || p == nil || !p.is_floating do return
	top := min(int)
	for &other in m.panes {
		if other.is_floating && other.id != p.id do top = max(top, other.z)
	}
	if p.z > top do return
	if top == max(int) {
		// No z above it: the others make room. Only a program that asks for max(int) gets here.
		for &other in m.panes {
			if other.is_floating && other.z > min(int) do other.z -= 1
		}
		top -= 1
	}
	p.z = top + 1
}

// multiplexer_show_pane brings a floating pane to the front, out of its minimized state. The
// focus stays where it is.
multiplexer_show_pane :: proc(m: ^Multiplexer, p: ^Pane_Entry) {
	if m == nil || p == nil || !p.is_floating do return
	p.is_minimized = false
	multiplexer_raise_pane(m, p)
}

// multiplexer_pane_takes_input: false for a popup that only shows something.
multiplexer_pane_takes_input :: proc(p: ^Pane_Entry) -> bool {
	return p != nil && session.session_pane_takes_input(p.session, p.surface_id)
}

@(private = "file")
_focus_candidate :: proc(p: ^Pane_Entry) -> bool {
	return !p.is_minimized && multiplexer_pane_takes_input(p)
}

// _heir is the pane that gets the focus of a closed one: the nearest from idx down, else the first
// above it. Focus would bring a minimized pane back, and one that takes no input cannot have it. A
// popup session may be of a tab that is not shown.
@(private = "file")
_heir :: proc(m: ^Multiplexer, idx: int) -> ^Pane_Entry {
	fits :: proc(p: ^Pane_Entry) -> bool { return _focus_candidate(p) && !pane_is_popup_session(p) }
	#reverse for &p in m.panes[:idx + 1] do if fits(&p) do return &p
	for &p in m.panes[idx + 1:] do if fits(&p) do return &p
	return nil
}

// multiplexer_focus_pane also shows a floating pane (multiplexer_show_pane). false, and nothing
// changes, for a pane that is gone or takes no input.
multiplexer_focus_pane :: proc(m: ^Multiplexer, pane_id: u32) -> bool {
	if m == nil do return false
	target := multiplexer_get_pane(m, pane_id)
	if target != nil && !multiplexer_pane_takes_input(target) do return false
	multiplexer_show_pane(m, target)
	found := false
	for i in 0..<len(m.panes) {
		if m.panes[i].id == pane_id {
			m.panes[i].is_focused = true
			if m.panes[i].kind == .Terminal && m.panes[i].session != nil {
				session.session_focus_pane(m.panes[i].session, m.panes[i].surface_id)
			}
			found = true
		} else {
			m.panes[i].is_focused = false
		}
	}
	if found {
		m.focused_pane_id = pane_id
	}
	return found
}

MAX_FLOATING_ORDER :: 256

// multiplexer_floating_before is the single z rule: ascending z, ties by pane
// creation order (id). Hit-testing, rendering and composer ordering share it.
multiplexer_floating_before :: proc "contextless" (a, b: ^Pane_Entry) -> bool {
	if a.z != b.z do return a.z < b.z
	return a.id < b.id
}

// multiplexer_floating_pane_order fills out with visible floating panes in the
// same back-to-front order used by rendering and the composer.
multiplexer_floating_pane_order :: proc(m: ^Multiplexer, out: []^Pane_Entry) -> int {
	if m == nil do return 0
	n := 0
	for i in 0 ..< len(m.panes) {
		p := &m.panes[i]
		if !p.is_floating || p.rect[2] <= 0 || p.rect[3] <= 0 do continue
		if n >= len(out) do break
		j := n
		for j > 0 && multiplexer_floating_before(p, out[j-1]) {
			out[j] = out[j-1]
			j -= 1
		}
		out[j] = p
		n += 1
	}
	return n
}

// multiplexer_pane_at resolves the topmost visible pane under `(x, y)` (floating
// panes ordered by highest `z` first, then tiled panes).
multiplexer_pane_at :: proc(m: ^Multiplexer, x, y: f32) -> ^Pane_Entry {
	if m == nil do return nil
	var_top: ^Pane_Entry = nil
	for i in 0 ..< len(m.panes) {
		p := &m.panes[i]
		if !p.is_floating || p.rect[2] <= 0 || p.rect[3] <= 0 do continue
		if x >= p.rect[0] && x <= p.rect[0] + p.rect[2] && y >= p.rect[1] && y <= p.rect[1] + p.rect[3] {
			if var_top == nil || multiplexer_floating_before(var_top, p) do var_top = p
		}
	}
	if var_top != nil do return var_top
	for i in 0 ..< len(m.panes) {
		p := &m.panes[i]
		if p.is_floating || p.rect[2] <= 0 || p.rect[3] <= 0 do continue
		if x >= p.rect[0] && x <= p.rect[0] + p.rect[2] && y >= p.rect[1] && y <= p.rect[1] + p.rect[3] {
			return p
		}
	}
	return nil
}

multiplexer_cycle_focus :: proc(m: ^Multiplexer, forward: bool = true) -> u32 {
	if m == nil || len(m.panes) == 0 do return 0
	if len(m.panes) == 1 {
		multiplexer_focus_pane(m, m.panes[0].id)
		return m.panes[0].id
	}

	cur_idx := 0
	for i in 0..<len(m.panes) {
		if m.panes[i].id == m.focused_pane_id {
			cur_idx = i
			break
		}
	}

	step := 1 if forward else len(m.panes) - 1
	next_idx := (cur_idx + step) % len(m.panes)
	for next_idx != cur_idx && !_focus_candidate(&m.panes[next_idx]) do next_idx = (next_idx + step) % len(m.panes)

	target_id := m.panes[next_idx].id
	multiplexer_focus_pane(m, target_id)
	return target_id
}

multiplexer_toggle_zoom :: proc(m: ^Multiplexer, pane_id: u32) -> bool {
	if m == nil do return false
	p := multiplexer_get_pane(m, pane_id)
	if p == nil do return false

	if m.zoomed_pane_id == pane_id {
		// Restore unzoomed
		m.zoomed_pane_id = 0
		p.is_zoomed = false
		return false
	} else {
		// Unzoom any currently zoomed pane
		if m.zoomed_pane_id != 0 {
			old_p := multiplexer_get_pane(m, m.zoomed_pane_id)
			if old_p != nil do old_p.is_zoomed = false
		}
		m.zoomed_pane_id = pane_id
		p.is_zoomed = true
		multiplexer_focus_pane(m, pane_id)
		return true
	}
}

// multiplexer_drain_all drains every pane's session: bytes taken, and
// whether anything shown changed (session_drain).
multiplexer_drain_all :: proc(m: ^Multiplexer) -> (bytes: int, shown: bool) {
	if m == nil do return 0, false
	for &p in m.panes {
		if p.session != nil && p.surface_id == 0 {
			n, changed := session.session_drain(p.session)
			bytes += n
			shown ||= changed
		}
	}
	return
}

multiplexer_has_pending_data :: proc(m: ^Multiplexer) -> bool {
	if m == nil do return false
	for &p in m.panes {
		if p.session != nil && p.surface_id == 0 && session.session_inbox_pending(p.session) {
			return true
		}
	}
	return false
}

multiplexer_sync_split_rects :: proc(m: ^Multiplexer, root: ^chrome_splits.Split_Node) {
	if m == nil do return
	for &p in m.panes {
		p.rect = {}
	}
	if root == nil do return

	if m.zoomed_pane_id != 0 && chrome_splits.split_tree_find_leaf(root, m.zoomed_pane_id) != nil {
		if p := multiplexer_get_pane(m, m.zoomed_pane_id); p != nil {
			p.rect = root.rect
			return
		}
	}

	_walk_splits(m, root)
}

_walk_splits :: proc(m: ^Multiplexer, node: ^chrome_splits.Split_Node) {
	if node == nil do return
	if node.kind == .Leaf {
		p := multiplexer_get_pane(m, node.pane_id)
		if p != nil {
			p.rect = node.rect
		}
		return
	}
	_walk_splits(m, node.left)
	_walk_splits(m, node.right)
}
