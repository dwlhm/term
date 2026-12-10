package gui

// Per-ID state that outlives a frame: where the node sat in each frame
// buffer, its memo key, and a small typed slot for widget state (scroll
// offset, caret, ...). Open addressing with linear probing and backward-shift
// deletion, sized once at init.

STATE_BYTES :: 64

@(private)
State_Slot :: struct {
	id:        Id, // 0 = empty
	seen:      u64, // last build that created a node with this id
	prev_seen: u64, // the build before that
	node:      [2]u32, // node index in frame buffer 0 / 1
	memo_deps: u64,
	has_memo:  bool,
	data_type: typeid,
	data:      [STATE_BYTES]u8 `align:"16"`,
}

@(private)
state_home :: #force_inline proc "contextless" (ui: ^Ui, id: Id) -> int {
	return int(u64(id) * 0x9E3779B97F4A7C15 >> 20) & (len(ui.states) - 1)
}

// state_find returns the slot for id, or nil.
@(private)
state_find :: proc "contextless" (ui: ^Ui, id: Id) -> ^State_Slot {
	mask := len(ui.states) - 1
	for i := state_home(ui, id);; i = (i + 1) & mask {
		s := &ui.states[i]
		if s.id == id do return s
		if s.id == 0 do return nil
	}
}

// slot_of returns the state slot of node j of frame f: where the node left
// it, unless a removal has shifted it since, else by lookup.
@(private)
slot_of :: #force_inline proc "contextless" (ui: ^Ui, f: ^Frame, j: u32) -> ^State_Slot {
	if i := f.slot[j]; i != NONE && ui.states[i].id == f.id[j] do return &ui.states[i]
	return state_find(ui, f.id[j])
}

// state_get returns the slot for id, inserting it; nil when the table is full.
@(private)
state_get :: proc "contextless" (ui: ^Ui, id: Id) -> ^State_Slot {
	mask := len(ui.states) - 1
	for i := state_home(ui, id);; i = (i + 1) & mask {
		s := &ui.states[i]
		if s.id == id do return s
		if s.id == 0 {
			if ui.state_count >= ui.cfg.max_states do return nil
			s^ = {id = id, node = {NONE, NONE}}
			ui.state_count += 1
			return s
		}
	}
}

@(private)
state_index :: #force_inline proc "contextless" (ui: ^Ui, s: ^State_Slot) -> u32 {
	return u32((uintptr(s) - uintptr(&ui.states[0])) / size_of(State_Slot))
}

// state_remove empties slot at, shifting later entries of its probe run back;
// each slot's layout cache moves with it.
@(private)
state_remove :: proc "contextless" (ui: ^Ui, at: int) {
	mask := len(ui.states) - 1
	i := at
	ui.states[i] = {}
	ui.layout_cache[i].stamp = 0 // stale: no layout pass has stamp 0
	ui.state_count -= 1
	for j := (i + 1) & mask; ui.states[j].id != 0; j = (j + 1) & mask {
		h := state_home(ui, ui.states[j].id)
		// Move j back into the hole at i unless its home lies in (i, j].
		in_range := (i < j) ? (h > i && h <= j) : (h > i || h <= j)
		if !in_range {
			ui.states[i] = ui.states[j]
			ui.layout_cache[i] = ui.layout_cache[j]
			ui.states[j] = {}
			ui.layout_cache[j].stamp = 0
			i = j
		}
	}
}

// state_sweep frees slots not seen for state_ttl builds, a few per build so
// the cost stays flat.
@(private)
state_sweep :: proc "contextless" (ui: ^Ui) {
	n := len(ui.states)
	step := max(64, n / max(1, ui.cfg.state_ttl))
	for _ in 0 ..< step {
		i := ui.sweep_at
		ui.sweep_at = (ui.sweep_at + 1) % n
		s := &ui.states[i]
		if s.id != 0 && s.seen + u64(ui.cfg.state_ttl) < ui.build {
			state_remove(ui, i)
			ui.sweep_at = i // the shift may have moved a live slot into i
		}
	}
}

// state returns this frame's persistent T for the node n, zeroed the first
// time or when T changes. T must fit STATE_BYTES; keep larger state yourself.
state :: proc(ui: ^Ui, n: u32, $T: typeid) -> ^T where size_of(T) <= STATE_BYTES {
	if n == NONE do return nil
	s := state_find(ui, ui.frames[ui.cur].id[n])
	if s == nil do return nil
	if s.data_type != T {
		s.data = {}
		s.data_type = T
	}
	return (^T)(&s.data[0])
}
