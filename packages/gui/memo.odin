package gui

import "base:runtime"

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
@(private)
copy_children :: proc(ui: ^Ui, f, prev: ^Frame, n, p: u32) -> bool {
	count := prev.size[p] - 1
	if count == 0 do return true
	start := u32(f.tree.count)
	if int(start + count) > ui.cfg.max_nodes do return false
	text_bytes := 0
	for j in p + 1 ..< p + 1 + count do text_bytes += int(prev.text[j].len)
	if f.text_len + text_bytes > len(f.text_buf) do return false

	shift :: #force_inline proc "contextless" (v, from, to: u32) -> u32 {
		return v if v == NONE else v - from + to
	}
	from := p + 1
	for j in from ..< from + count {
		i := shift(j, from, start)
		f.tree.style[i] = prev.tree.style[j]
		f.tree.first_child[i] = shift(prev.tree.first_child[j], from, start)
		f.tree.next_sibling[i] = shift(prev.tree.next_sibling[j], from, start)
		f.tree.rect[i] = prev.tree.rect[j]
		f.tree.clean[i] = true
		f.id[i] = prev.id[j]
		f.parent[i] = n if prev.parent[j] == p else shift(prev.parent[j], from, start)
		f.last_child[i] = shift(prev.last_child[j], from, start)
		f.size[i] = prev.size[j]
		f.prev_index[i] = j
		f.name[i] = prev.name[j]
		f.visual[i] = prev.visual[j]
		f.loc[i] = prev.loc[j]
		f.same[i] = true
		t := prev.text[j]
		if t.len > 0 {
			off := f.text_len
			copy(f.text_buf[off:], prev.text_buf[t.off:][:t.len])
			f.text_len += int(t.len)
			f.text[i] = {u32(off), t.len}
		} else {
			f.text[i] = {}
		}
		f.slot[i] = NONE
		if s := state_find(ui, f.id[i]); s != nil {
			s.prev_seen = s.seen
			s.seen = ui.build
			s.node[ui.cur] = i
			f.slot[i] = state_index(ui, s)
		}
	}
	// The copied subtree's last top-level sibling ends the list under n.
	f.tree.first_child[n] = start
	last := start
	for last != NONE && f.tree.next_sibling[last] != NONE do last = f.tree.next_sibling[last]
	f.last_child[n] = last
	f.tree.count += int(count)
	return true
}
