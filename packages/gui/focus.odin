package gui

// Keyboard input, keymap resolution, scopes, and focus. Key events queue
// between frames; each build resolves one batch of them against the keymap
// and the scope path of the focused node on screen, cutting the batch when
// a focus-navigation command follows an already-delivered event so keys and
// focus moves keep their order (keymap spec L7).
//
// Focus navigation (focus.next / focus.prev, default Tab / Shift+Tab at ROOT)
// moves focus along the tree order of the Focusable nodes on screen, as
// WAI-ARIA APG describes the tab sequence ("The default order of elements in
// the tab sequence is the order of elements in the DOM",
// https://www.w3.org/WAI/ARIA/apg/practices/keyboard-interface/). The sequence
// wraps at both ends, as HTML allows when there is no browser chrome to move
// to (HTML §6.6.5, "restart these steps with the starting point being the
// top-level traversable itself").

import keymap "../keymap"

KEY_QUEUE :: 64
MAX_KEYS_HELD :: 16
MAX_SCOPE_PATH :: 64
INPUT_TEXT_BYTES :: 1024
PREEDIT_BYTES :: 512

FOCUS_NEXT :: keymap.Command(0x0101)
FOCUS_PREV :: keymap.Command(0x0102)

FOCUS_KEYS := []keymap.Binding_Spec {
	{seq = "tab", command = FOCUS_NEXT, scope = keymap.ROOT},
	{seq = "shift+tab", command = FOCUS_PREV, scope = keymap.ROOT},
}

// commands_register registers gui's core commands on km. Call before
// keymap.keymap_build when building an app-owned keymap with gui.FOCUS_KEYS.
commands_register :: proc(km: ^keymap.Keymap) {
	keymap.command_register(km, FOCUS_NEXT, {name = "focus.next", repeat = true})
	keymap.command_register(km, FOCUS_PREV, {name = "focus.prev", repeat = true})
}

// Text_Event is a UTF-8 text string delivered to the focused node from
// input_text (SDL_EVENT_TEXT_INPUT).
Text_Event :: struct {
	text: string,
}

// Node_Event is one keyboard or text event delivered to a node this frame, in
// input order: a resolved keymap.Command (to the node owning the winning
// scope), a raw keymap.Key_Event (Unhandled or IME preedit, to the focused
// node), or a Text_Event (to the focused node).
Node_Event :: union {
	keymap.Command,
	keymap.Key_Event,
	Text_Event,
}

@(private)
Input_Item :: struct {
	is_text: bool,
	key:     keymap.Key_Event,
	text:    Text_Ref,
}

@(private)
Node_Event_Span :: struct {
	target: Id,
	start:  u16,
	len:    u16,
}

// input_key queues a key press (down) or release with the modifiers held.
// Key repeats are presses with repeat set.
input_key :: proc "contextless" (ui: ^Ui, key: keymap.Key, down: bool, mods: keymap.Mods, repeat := false) {
	ui.input_seen = true
	ui.dirty = true
	if ui.key_count >= KEY_QUEUE {
		ui.keys_dropped += 1
		return
	}
	ui.keys[ui.key_count] = {key = {key = key, mods = mods, down = down, repeat = repeat}}
	ui.key_count += 1
}

// input_text queues committed UTF-8 text (SDL_EVENT_TEXT_INPUT) in input order
// with key events (keymap spec L7).
input_text :: proc "contextless" (ui: ^Ui, s: string) {
	if len(s) == 0 do return
	ui.input_seen = true
	ui.dirty = true
	if ui.key_count >= KEY_QUEUE || ui.input_text_len + len(s) > INPUT_TEXT_BYTES {
		ui.text_input_dropped += 1
		return
	}
	off := ui.input_text_len
	copy(ui.input_text_buf[off:], s)
	ui.input_text_len += len(s)
	ui.keys[ui.key_count] = {is_text = true, text = {u32(off), u32(len(s))}}
	ui.key_count += 1
}

// input_preedit updates the active IME composition preedit text and caret byte
// offset (SDL_EVENT_TEXT_EDITING). While text is non-empty, gui skips
// keymap.resolve and delivers key events raw to the focused node (keymap spec
// L10). Passing an empty string ends/cancels the composition.
input_preedit :: proc "contextless" (ui: ^Ui, text: string, caret: int) {
	n := len(text)
	if n > PREEDIT_BYTES {
		ui.preedit_overflow = true
		n = PREEDIT_BYTES
	}
	c := clamp(caret, 0, n)
	if n == ui.preedit_len && c == ui.preedit_caret {
		same := true
		for i in 0 ..< n {
			if ui.preedit_buf[i] != text[i] {
				same = false
				break
			}
		}
		if same do return
	}
	copy(ui.preedit_buf[:n], text[:n])
	ui.preedit_len = n
	ui.preedit_caret = c
	ui.input_seen = true
	ui.dirty = true
}

// preedit returns the active IME composition preedit text and caret byte
// offset. Empty string means no active preedit.
preedit :: proc "contextless" (ui: ^Ui) -> (text: string, caret: int) {
	if ui.preedit_len == 0 do return "", 0
	return string(ui.preedit_buf[:ui.preedit_len]), ui.preedit_caret
}

// node_events returns the commands and raw key events delivered to node n
// this frame, in input order.
node_events :: proc "contextless" (ui: ^Ui, n: u32) -> []Node_Event {
	if n == NONE || ui.node_ev_span_count == 0 do return nil
	id := ui.frames[ui.cur].id[n]
	for i in 0 ..< ui.node_ev_span_count {
		s := ui.node_ev_spans[i]
		if s.target == id do return ui.node_ev_buf[s.start:s.start + s.len]
	}
	return nil
}

// command_received reports whether command c was delivered to node n this frame.
command_received :: proc "contextless" (ui: ^Ui, n: u32, c: keymap.Command) -> bool {
	for ev in node_events(ui, n) {
		if cmd, ok := ev.(keymap.Command); ok && cmd == c do return true
	}
	return false
}

// key_pressed reports whether key went down (or repeated) with exactly mods
// held while node n has focus, this frame.
key_pressed :: proc "contextless" (ui: ^Ui, n: u32, key: keymap.Key, mods: keymap.Mods = {}) -> bool {
	for ev in node_events(ui, n) {
		if e, ok := ev.(keymap.Key_Event); ok && e.down && e.key == key && e.mods == mods do return true
	}
	return false
}

// key_released reports whether key went up while node n has focus, this
// frame, whatever the modifiers.
key_released :: proc "contextless" (ui: ^Ui, n: u32, key: keymap.Key) -> bool {
	for ev in node_events(ui, n) {
		if e, ok := ev.(keymap.Key_Event); ok && !e.down && e.key == key do return true
	}
	return false
}

// key_down reports whether key is held after this frame's key events.
key_down :: proc "contextless" (ui: ^Ui, key: keymap.Key) -> bool {
	for i in 0 ..< ui.keys_held_count {
		if ui.keys_held[i] == key do return true
	}
	return false
}

// key_status returns the last non-Unhandled keymap.Result (for a status line).
key_status :: proc "contextless" (ui: ^Ui) -> keymap.Result {
	return ui.last_key_status
}

// focus_set gives node n focus from code, e.g. the first field of a form.
// Focus shows as visible only when it already did (Selectors 4 §9.4: "If the
// previously-focused element indicated focus, and a script causes focus to
// move elsewhere, indicate focus on the newly focused element.").
focus_set :: proc "contextless" (ui: ^Ui, n: u32) {
	if n == NONE do return
	ui.focus = ui.frames[ui.cur].id[n]
}

// ---------------------------------------------------------------------------
// Internals

@(private)
keys_held_add :: proc "contextless" (ui: ^Ui, key: keymap.Key) {
	if key == keymap.K_UNKNOWN do return
	for i in 0 ..< ui.keys_held_count {
		if ui.keys_held[i] == key do return
	}
	if ui.keys_held_count < MAX_KEYS_HELD {
		ui.keys_held[ui.keys_held_count] = key
		ui.keys_held_count += 1
	} else {
		ui.keys_held_dropped += 1
	}
}

@(private)
keys_held_remove :: proc "contextless" (ui: ^Ui, key: keymap.Key) {
	for i in 0 ..< ui.keys_held_count {
		if ui.keys_held[i] == key {
			ui.keys_held_count -= 1
			ui.keys_held[i] = ui.keys_held[ui.keys_held_count]
			return
		}
	}
}

@(private)
reset_resolver :: proc "contextless" (ui: ^Ui) {
	keymap.resolver_reset(&ui.resolver)
	if ui.last_key_status.kind == .Pending {
		ui.last_key_status = {}
	}
}

@(private)
find_in_frame :: proc "contextless" (ui: ^Ui, f: ^Frame, buf_idx: int, id: Id) -> u32 {
	if id == 0 || f.tree.count == 0 do return NONE
	if s := state_find(ui, id); s != nil {
		idx := s.node[buf_idx]
		if idx < u32(f.tree.count) && f.id[idx] == id do return idx
	}
	for i in 0 ..< u32(f.tree.count) {
		if f.id[i] == id do return i
	}
	return NONE
}

// scope_path_sync computes the current scope path P from the frame on screen
// (prev) and ui.focus, resets ui.resolver if focus or P changed, and stores P.
@(private)
scope_path_sync :: proc "contextless" (ui: ^Ui, prev: ^Frame) {
	root_id := prev.id[0] if prev.tree.count > 0 else 0
	if ui.focus == 0 {
		if ui.resolver_focus != 0 || ui.resolver_path_len != 1 || ui.resolver_path[0] != keymap.ROOT {
			reset_resolver(ui)
		}
		ui.resolver_focus = 0
		ui.resolver_path[0] = keymap.ROOT
		ui.resolver_owners[0] = root_id
		ui.resolver_path_len = 1
		return
	}

	scopes: [MAX_SCOPE_PATH]keymap.Scope
	owners: [MAX_SCOPE_PATH]Id
	scopes[0] = keymap.ROOT
	owners[0] = root_id
	n := 1

	fi := find_in_frame(ui, prev, 1 - ui.cur, ui.focus) if prev.has_scopes else NONE
	if fi != NONE {
		for cur := fi; cur != NONE; cur = prev.parent[cur] {
			sc := prev.scope[cur]
			if sc == keymap.ROOT do continue
			if n < MAX_SCOPE_PATH {
				scopes[n] = sc
				owners[n] = prev.id[cur]
				n += 1
			} else {
				ui.scopes_dropped += 1
			}
		}
		// Reverse scopes[1:n] and owners[1:n] so P is top-down (outermost -> focused).
		lo, hi := 1, n - 1
		for lo < hi {
			scopes[lo], scopes[hi] = scopes[hi], scopes[lo]
			owners[lo], owners[hi] = owners[hi], owners[lo]
			lo += 1
			hi -= 1
		}
	}

	changed := ui.focus != ui.resolver_focus || n != ui.resolver_path_len
	if !changed {
		for i in 0 ..< n {
			if scopes[i] != ui.resolver_path[i] {
				changed = true
				break
			}
			if i > 0 && owners[i] != ui.resolver_owners[i] {
				changed = true
				break
			}
		}
	}
	if changed {
		reset_resolver(ui)
	}
	ui.resolver_focus = ui.focus
	ui.resolver_path_len = n
	for i in 0 ..< n {
		ui.resolver_path[i] = scopes[i]
		ui.resolver_owners[i] = owners[i]
	}
}

@(private)
scope_owner :: proc "contextless" (ui: ^Ui, scope: keymap.Scope) -> Id {
	for i := ui.resolver_path_len - 1; i >= 0; i -= 1 {
		if ui.resolver_path[i] == scope do return ui.resolver_owners[i]
	}
	return 0
}

// key_batch_take resolves queued key events against ui.km and the scope path
// of the focused node on screen, grouping delivered events per target node
// while preserving input order (L7). A focus.next/focus.prev command after
// any event delivered to a widget cuts the batch so earlier events reach the
// previously focused node.
@(private)
key_batch_take :: proc "contextless" (ui: ^Ui, prev: ^Frame) {
	ui.node_ev_count = 0
	ui.node_ev_span_count = 0
	ui.frame_text_len = 0
	ui.key_batch = 0

	scope_path_sync(ui, prev)
	if ui.key_count == 0 do return

	Routed :: struct {
		target: Id,
		ev:     Node_Event,
	}
	routed: [KEY_QUEUE]Routed
	routed_count := 0
	delivered := false

	i := 0
	batch: for ; i < ui.key_count; i += 1 {
		item := ui.keys[i]
		if item.is_text {
			if ui.focus != 0 {
				t := item.text
				off := ui.frame_text_len
				copy(ui.frame_text_buf[off:], ui.input_text_buf[t.off:t.off + t.len])
				ui.frame_text_len += int(t.len)
				routed[routed_count] = {
					target = ui.focus,
					ev     = Text_Event{text = string(ui.frame_text_buf[off:off + int(t.len)])},
				}
				routed_count += 1
				delivered = true
			}
			continue
		}

		e := item.key

		// L10: while IME preedit is active, skip resolve and deliver raw to focused node.
		if ui.preedit_len > 0 {
			if e.down {keys_held_add(ui, e.key)} else {keys_held_remove(ui, e.key)}
			if ui.focus != 0 {
				routed[routed_count] = {target = ui.focus, ev = e}
				routed_count += 1
				delivered = true
			}
			continue
		}

		saved_resolver := ui.resolver
		res := keymap.resolve(ui.km, &ui.resolver, ui.resolver_path[:ui.resolver_path_len], e)

		switch res.kind {
		case .Command:
			if res.command == FOCUS_NEXT || res.command == FOCUS_PREV {
				if delivered {
					ui.resolver = saved_resolver
					break batch
				}
				ui.last_key_status = res
				if e.down {keys_held_add(ui, e.key)} else {keys_held_remove(ui, e.key)}
				focus_step(ui, prev, res.command == FOCUS_PREV)
				ui.focus_visible = true
				scope_path_sync(ui, prev)
				continue
			}
			ui.last_key_status = res
			if e.down {keys_held_add(ui, e.key)} else {keys_held_remove(ui, e.key)}
			if owner := scope_owner(ui, res.scope); owner != 0 {
				routed[routed_count] = {target = owner, ev = res.command}
				routed_count += 1
				delivered = true
			}
		case .Unhandled:
			if e.down {keys_held_add(ui, e.key)} else {keys_held_remove(ui, e.key)}
			if ui.focus != 0 {
				routed[routed_count] = {target = ui.focus, ev = e}
				routed_count += 1
				delivered = true
			}
		case .Pending, .Unbound, .Discarded, .Ignored_Repeat:
			ui.last_key_status = res
			if e.down {keys_held_add(ui, e.key)} else {keys_held_remove(ui, e.key)}
		}
	}
	ui.key_batch = i

	// Group routed events by target node Id into contiguous spans, preserving order.
	for r_idx in 0 ..< routed_count {
		target := routed[r_idx].target
		seen := false
		for s_idx in 0 ..< ui.node_ev_span_count {
			if ui.node_ev_spans[s_idx].target == target {
				seen = true
				break
			}
		}
		if seen do continue
		start := u16(ui.node_ev_count)
		for k in r_idx ..< routed_count {
			if routed[k].target == target {
				ui.node_ev_buf[ui.node_ev_count] = routed[k].ev
				ui.node_ev_count += 1
			}
		}
		ui.node_ev_spans[ui.node_ev_span_count] = {
			target = target,
			start  = start,
			len    = u16(ui.node_ev_count) - start,
		}
		ui.node_ev_span_count += 1
	}
}

// key_batch_drop removes the events the build has seen, compacting any
// queued text bytes that belong to later batches.
@(private)
key_batch_drop :: proc "contextless" (ui: ^Ui) {
	rest := ui.key_count - ui.key_batch
	if rest == 0 {
		ui.key_count = 0
		ui.key_batch = 0
		ui.input_text_len = 0
		return
	}
	// Compact remaining text bytes into the front of input_text_buf.
	new_text_len := 0
	for j in 0 ..< rest {
		item := ui.keys[ui.key_batch + j]
		if item.is_text {
			off := int(item.text.off)
			ln := int(item.text.len)
			if new_text_len != off {
				copy(ui.input_text_buf[new_text_len:], ui.input_text_buf[off:off + ln])
			}
			item.text.off = u32(new_text_len)
			new_text_len += ln
		}
		ui.keys[j] = item
	}
	ui.key_count = rest
	ui.key_batch = 0
	ui.input_text_len = new_text_len
}

// focus_step moves focus to the next (or, back, the previous) Focusable node
// of f in tree order, wrapping around. A node counts only when part of it is
// on screen: hidden nodes have no size, and nodes clipped out of view are
// skipped until focus can scroll them into view. An active modal keeps the
// sequence inside its subtree ("Tab and Shift + Tab do not move focus outside
// the dialog", https://www.w3.org/WAI/ARIA/apg/patterns/dialog-modal/); focus
// that is still outside enters at the first (or, back, the last) node.
@(private)
focus_step :: proc "contextless" (ui: ^Ui, f: ^Frame, back: bool) {
	Clip :: struct {
		end:  u32,
		rect: Layout_Rect,
	}
	clips: [64]Clip
	depth := 0
	cur, first, last, before, after := NONE, NONE, NONE, NONE, NONE
	from, end, _ := input_range(f)
	// Nodes before the range still matter: they may clip it.
	for i in 0 ..< end {
		for depth > 0 && clips[depth - 1].end <= i do depth -= 1
		r := abs_rect(f, i)
		if depth > 0 do r = rect_intersect(r, clips[depth - 1].rect)
		if i >= from && f.id[i] == ui.focus do cur = i
		if i >= from && .Focusable in f.visual[i].flags && r.w > 0 && r.h > 0 {
			if first == NONE do first = i
			last = i
			if cur == NONE {
				before = i
			} else if after == NONE && i != cur {
				after = i
			}
		}
		if .Clip in f.visual[i].flags && depth < len(clips) {
			clips[depth] = {i + f.size[i], r}
			depth += 1
		}
	}
	to := after if after != NONE else first
	if back do to = before if cur != NONE && before != NONE else last
	if to != NONE do ui.focus = f.id[to]
}

// focus_check drops focus whose node is gone from frame f and resets any
// pending key sequence when focus vanishes.
@(private)
focus_check :: proc "contextless" (ui: ^Ui, f: ^Frame) {
	if ui.focus == 0 do return
	if s := state_find(ui, ui.focus); s != nil {
		if s.seen != ui.build {
			ui.focus = 0
			reset_resolver(ui)
		}
		return
	}
	// No state slot (a full table): look through the frame.
	for id in f.id[:f.tree.count] {
		if id == ui.focus do return
	}
	ui.focus = 0
	reset_resolver(ui)
}
