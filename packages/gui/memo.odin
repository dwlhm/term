package gui

import "base:runtime"
import keymap "../keymap"

// memo opens a box whose children are rebuilt only when deps changes. With
// the same deps as the previous frame it copies the children from that frame
// (with their layout cache), skips the body and returns false:
//
//	for &row in rows {
//		if gui.memo(ui, hash_of(row), key = row.id) {
//			... build the row's children ...
//		}
//	}
//
// deps must cover everything the children read; key is the box's identity,
// as for any node. The box's own style is applied every frame.
@(deferred_in_out = memo_end)
memo :: proc(ui: ^Ui, deps: u64, style: Style = {}, key: u64 = 0, loc := #caller_location) -> bool {
	n := node_open(ui, "memo", style, {}, key = key, loc = loc)
	if n == NONE do return false
	f := &ui.frames[ui.cur]
	s := state_find(ui, f.id[n])
	if s == nil do return true
	reuse := s.has_memo && s.memo_deps == deps && f.prev_index[n] != NONE
	s.memo_deps = deps
	s.has_memo = true
	if !reuse do return true
	if !copy_children(ui, f, &ui.frames[1 - ui.cur], n, f.prev_index[n]) do return true
	return false
}

@(private)
memo_end :: proc(ui: ^Ui, deps: u64, style: Style, key: u64, loc: runtime.Source_Code_Location, open: bool) {
	node_close(ui)
}

// copy_children appends the previous frame's subtree under p as the children
// of n. It fails, copying nothing, when the frame cannot hold it.
//
// The subtree is a contiguous index range in both frames, and so is its text
// (nodes copy their text in creation order), so every array moves as one
// block and only the links are shifted afterwards.
@(private)
copy_children :: proc(ui: ^Ui, f, prev: ^Frame, n, p: u32) -> bool {
	count := int(prev.size[p] - 1)
	if count == 0 do return true
	start := f.tree.count
	if start + count > ui.cfg.max_nodes do return false
	from := int(p + 1)
	text_from, text_bytes := 0, 0
	for j in from ..< from + count {
		t := prev.text[j]
		if t.len == 0 do continue
		if text_bytes == 0 do text_from = int(t.off)
		text_bytes += int(t.len)
	}
	if f.text_len + text_bytes > len(f.text_buf) do return false

	block :: #force_inline proc "contextless" (dst, src: $T/[]$E, at, from, count: int) {
		// A call to memmove costs more than a short loop.
		if count <= 8 {
			for k in 0 ..< count do dst[at + k] = src[from + k]
		} else {
			copy(dst[at:at + count], src[from:from + count])
		}
	}
	block(f.tree.style, prev.tree.style, start, from, count)
	block(f.tree.first_child, prev.tree.first_child, start, from, count)
	block(f.tree.next_sibling, prev.tree.next_sibling, start, from, count)
	block(f.tree.rect, prev.tree.rect, start, from, count)
	block(f.id, prev.id, start, from, count)
	block(f.parent, prev.parent, start, from, count)
	block(f.last_child, prev.last_child, start, from, count)
	block(f.size, prev.size, start, from, count)
	block(f.name, prev.name, start, from, count)
	block(f.visual, prev.visual, start, from, count)
	if prev.has_scopes {
		if !f.has_scopes {
			for j in 0 ..< start do f.scope[j] = keymap.ROOT
			f.has_scopes = true
		}
		block(f.scope, prev.scope, start, from, count)
	} else if f.has_scopes {
		for j in start ..< start + count do f.scope[j] = keymap.ROOT
	}
	block(f.loc, prev.loc, start, from, count)
	block(f.text, prev.text, start, from, count)
	copy(f.text_buf[f.text_len:], prev.text_buf[text_from:][:text_bytes])

	shift := u32(start - from)
	text_shift := u32(f.text_len - text_from)
	for i in u32(start) ..< u32(start + count) {
		j := i - shift
		if v := f.tree.first_child[i]; v != NONE do f.tree.first_child[i] = v + shift
		if v := f.tree.next_sibling[i]; v != NONE do f.tree.next_sibling[i] = v + shift
		if v := f.last_child[i]; v != NONE do f.last_child[i] = v + shift
		f.parent[i] = n if f.parent[i] == p else f.parent[i] + shift
		if f.text[i].len > 0 do f.text[i].off += text_shift
		f.tree.clean[i] = true
		f.same[i] = true
		f.prev_index[i] = j
		f.slot[i] = NONE
		if s := slot_of(ui, prev, j); s != nil {
			s.prev_seen = s.seen
			s.seen = ui.build
			s.node[ui.cur] = i
			f.slot[i] = state_index(ui, s)
		}
	}
	f.text_len += text_bytes
	// The copied subtree's last top-level sibling ends the list under n.
	f.tree.first_child[n] = u32(start)
	last := u32(start)
	for f.tree.next_sibling[last] != NONE do last = f.tree.next_sibling[last]
	f.last_child[n] = last
	f.tree.count += count
	return true
}
