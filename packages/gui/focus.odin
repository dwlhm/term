package gui

// Keyboard input and focus. Key events queue between frames; each build sees
// one batch of them, cut where needed so that keys and focus moves keep their
// order. Tab and Shift+Tab move focus along the tree order of the Focusable
// nodes on screen, as WAI-ARIA APG describes the tab sequence ("The default
// order of elements in the tab sequence is the order of elements in the
// DOM", https://www.w3.org/WAI/ARIA/apg/practices/keyboard-interface/). The
// sequence wraps at both ends, as HTML allows when there is no browser chrome
// to move to (HTML §6.6.5, "restart these steps with the starting point being
// the top-level traversable itself").

KEY_QUEUE :: 64

// Key is a logical key: the platform maps its layout-dependent key code
// (SDL3: SDL_KeyboardEvent.key) to one of these.
Key :: enum u8 {
	None,
	Tab,
	Enter,
	Space,
	Escape,
	Backspace,
	Delete,
	Left,
	Right,
	Up,
	Down,
	Home,
	End,
	Page_Up,
	Page_Down,
}

Mod :: enum u8 {
	Shift,
	Ctrl,
	Alt,
	Super, // Command on macOS
}
Mods :: bit_set[Mod;u8]

@(private)
Key_Event :: struct {
	key:    Key,
	mods:   Mods,
	down:   bool,
	repeat: bool,
}

// input_key queues a key press (down) or release with the modifiers held.
// Key repeats are presses with repeat set.
input_key :: proc "contextless" (ui: ^Ui, key: Key, down: bool, mods: Mods, repeat := false) {
	ui.dirty = true
	if ui.key_count >= KEY_QUEUE {
		ui.keys_dropped += 1
		return
	}
	ui.keys[ui.key_count] = {key, mods, down, repeat}
	ui.key_count += 1
}

// key_pressed reports whether key went down (or repeated) with exactly mods
// held while node n has focus, this frame.
key_pressed :: proc "contextless" (ui: ^Ui, n: u32, key: Key, mods: Mods = {}) -> bool {
	if !has_focus(ui, n) do return false
	for e in ui.keys[:ui.key_batch] {
		if e.down && e.key == key && e.mods == mods do return true
	}
	return false
}

// key_released reports whether key went up while node n has focus, this
// frame, whatever the modifiers.
key_released :: proc "contextless" (ui: ^Ui, n: u32, key: Key) -> bool {
	if !has_focus(ui, n) do return false
	for e in ui.keys[:ui.key_batch] {
		if !e.down && e.key == key do return true
	}
	return false
}

// key_down reports whether key is held after this frame's key events.
key_down :: proc "contextless" (ui: ^Ui, key: Key) -> bool {
	return key in ui.keys_held
}

// focus_set gives node n focus from code, e.g. the first field of a form.
// Focus shows as visible only when it already did (Selectors 4 §9.4: "If the
// previously-focused element indicated focus, and a script causes focus to
// move elsewhere, indicate focus on the newly focused element.").
focus_set :: proc "contextless" (ui: ^Ui, n: u32) {
	if n == NONE do return
	ui.focus = ui.frames[ui.cur].id[n]
}

@(private)
has_focus :: #force_inline proc "contextless" (ui: ^Ui, n: u32) -> bool {
	return n != NONE && ui.focus != 0 && ui.frames[ui.cur].id[n] == ui.focus
}

// key_batch_take picks the events this build sees and applies the Tab moves
// among them over the frame on screen. A Tab after a key that widgets will
// read ends the batch, so that key reaches the node focused before the Tab.
@(private)
key_batch_take :: proc "contextless" (ui: ^Ui, prev: ^Frame) {
	delivered := false
	i := 0
	for ; i < ui.key_count; i += 1 {
		e := &ui.keys[i]
		if e.key != .Tab || e.mods - {.Shift} != {} {
			delivered = true
			if e.down {ui.keys_held += {e.key}} else {ui.keys_held -= {e.key}}
			continue
		}
		if delivered do break
		if e.down {
			focus_step(ui, prev, .Shift in e.mods)
			ui.focus_visible = true
		}
		e.key = .None // navigation, not input
	}
	ui.key_batch = i
}

// key_batch_drop removes the events the build has seen.
@(private)
key_batch_drop :: proc "contextless" (ui: ^Ui) {
	rest := ui.key_count - ui.key_batch
	copy(ui.keys[:rest], ui.keys[ui.key_batch:ui.key_count])
	ui.key_count = rest
	ui.key_batch = 0
}

// focus_step moves focus to the next (or, back, the previous) Focusable node
// of f in tree order, wrapping around. A node counts only when part of it is
// on screen: hidden nodes have no size, and nodes clipped out of view are
// skipped until focus can scroll them into view.
@(private)
focus_step :: proc "contextless" (ui: ^Ui, f: ^Frame, back: bool) {
	Clip :: struct {
		end:  u32,
		rect: Layout_Rect,
	}
	clips: [64]Clip
	depth := 0
	cur, first, last, before, after := NONE, NONE, NONE, NONE, NONE
	for i in 0 ..< u32(f.tree.count) {
		for depth > 0 && clips[depth - 1].end <= i do depth -= 1
		r := abs_rect(f, i)
		if depth > 0 do r = rect_intersect(r, clips[depth - 1].rect)
		if f.id[i] == ui.focus do cur = i
		if .Focusable in f.visual[i].flags && r.w > 0 && r.h > 0 {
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

// focus_check drops focus whose node is gone from frame f.
@(private)
focus_check :: proc "contextless" (ui: ^Ui, f: ^Frame) {
	if ui.focus == 0 do return
	if s := state_find(ui, ui.focus); s != nil {
		if s.seen != ui.build do ui.focus = 0
		return
	}
	// No state slot (a full table): look through the frame.
	for id in f.id[:f.tree.count] {
		if id == ui.focus do return
	}
	ui.focus = 0
}
