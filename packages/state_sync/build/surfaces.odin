package state_sync_build

// OSC 8400 surfaces in frames (D9): a Grid_Change when a surface appears,
// changes or goes, then its rows the client does not hold, diffed like grid
// 0's. A changed surface has all its rows sent again (its size may differ).

import "core:hash"
import ss ".."
import terminal "../../vt"

@(private)
_surfaces :: proc(b: ^_Builder) -> bool {
	t, s := b.t, b.s
	for &surf in t.surfaces {
		id := ss.Grid_Id(surf.id)
		desc := surface_desc(terminal.terminal_surface_state(&surf))
		print := _fingerprint(desc)
		if old, known := s.grids[id]; !known || old != print {
			append(&b.grids, ss.Grid_Change{op = .Update if known else .Create, desc = desc})
			s.grids[id] = print
			_forget_grid(b, id)
		}
		changed := _changed_rows(b, id, &surf.grid) or_return
		_add_view(b, id, &surf.grid, changed)
	}
	gone := make([dynamic]ss.Grid_Id, 0, 0, b.allocator)
	for id in s.grids do if terminal.terminal_surface_find(t, u16(id)) == nil do append(&gone, id)
	for id in gone {
		append(&b.grids, ss.Grid_Change{op = .Destroy, desc = {id = id}})
		delete_key(&s.grids, id)
		_forget_grid(b, id)
	}
	return true
}

// surface_desc: a core surface as the model describes it.
surface_desc :: proc(st: terminal.Surface_State) -> ss.Grid_Desc {
	flags: ss.Grid_Flags
	if st.resizable do flags += {.Resizable}
	if st.accept_input do flags += {.Accept_Input}
	return {
		id = ss.Grid_Id(st.id), kind = .Popup if st.kind == .Popup else .Split, parent = ss.Grid_Id(st.parent_id),
		dir = u8(st.split_dir), ratio = u8(clamp(st.split_ratio, 0, 100)), z = i32(st.z), anchor = u8(st.anchor),
		rect = {i32(st.req_x), i32(st.req_y), i32(st.cols), i32(st.rows)},
		chrome = u8(st.chrome), visible = st.visible, title = st.title,
		image = st.image_id, fit = u8(st.fit), flags = flags,
	}
}

@(private = "file")
_fingerprint :: proc(d: ss.Grid_Desc) -> u64 {
	fields := [?]i32{i32(d.kind), i32(d.parent), i32(d.dir), i32(d.ratio), d.z, i32(d.anchor), d.rect[0], d.rect[1], d.rect[2], d.rect[3], i32(d.image), i32(d.fit), i32(transmute(u8)d.flags)}
	buf: [len(fields) * 4]u8
	for v, i in fields {
		buf[i * 4], buf[i * 4 + 1], buf[i * 4 + 2], buf[i * 4 + 3] = u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)
	}
	h := hash.fnv64a(buf[:])
	h ~= hash.fnv64a(transmute([]u8)d.title) * 31 + u64(d.chrome) * 7 + (1 if d.visible else 0)
	return h
}

// _forget_grid: the client's rows of a surface no longer count.
@(private = "file")
_forget_grid :: proc(b: ^_Builder, id: ss.Grid_Id) {
	gone := make([dynamic]ss.Sent_Key, 0, 0, b.allocator)
	for key in b.s.sent do if key.grid == id do append(&gone, key)
	for key in gone do delete_key(&b.s.sent, key)
}
