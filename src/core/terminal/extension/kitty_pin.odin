package terminal_extension

// A pinned image id is bound to at least one OSC 8400 surface: LRU and budget
// reclaim never evict it, and a transfer for it must deliver a whole frame
// (no zero-filled tail). Pins are kept by id, so they survive the image being
// retransmitted or deleted and apply to an id bound before its first frame.
// Half the store at most, so unpinned images always have room.
MAX_KITTY_PINS :: MAX_KITTY_IMAGES / 2

Kitty_Pin :: struct {
	id:    u32,
	count: int, // surfaces bound to id
}

kitty_pin :: proc(state: ^Kitty_Extension, id: u32) -> bool {
	if state == nil || id == 0 do return false
	free_slot := -1
	for &p, i in state.pins {
		if p.id == id {
			p.count += 1
			return true
		}
		if p.id == 0 && free_slot < 0 do free_slot = i
	}
	if free_slot < 0 do return false
	state.pins[free_slot] = {id = id, count = 1}
	return true
}

kitty_unpin :: proc(state: ^Kitty_Extension, id: u32) {
	if state == nil || id == 0 do return
	for &p in state.pins {
		if p.id != id do continue
		p.count -= 1
		if p.count <= 0 do p = {}
		return
	}
}

kitty_is_pinned :: proc(state: ^Kitty_Extension, id: u32) -> bool {
	if state == nil || id == 0 do return false
	for p in state.pins {
		if p.id == id do return true
	}
	return false
}
