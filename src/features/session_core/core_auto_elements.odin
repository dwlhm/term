package feature_session_core

// MSG_ELEMENTS (spec 4.6): the UI elements a session's screen shows, each
// with its @eN, which keeps its number across queries (hl.element_refs).

import el "../../../packages/headless/elements"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import proto "../../../packages/session_wire"
import hl "../../../packages/headless"

core_viewer_elements :: proc(c: ^Core, req: ^ipc.Request) {
	id: u32
	if !ipc.request_decode(req, &id, proto.dec_id) do return
	s := core_session_find(c, id)
	if s == nil {
		core_viewer_fail(c, req, .Not_Found, "no such session")
		return
	}
	defer free_all(context.temp_allocator)
	elements := hl.elements(s.sess, context.temp_allocator)
	refs := hl.element_refs(s.sess, elements, context.temp_allocator)
	w := codec.wire_writer(c.msg)
	codec.ww_u32(&w, u32(len(elements)))
	for &e, i in elements {
		proto.enc_element_report(&w, {
			ref    = refs[i],
			role   = u8(e.role),
			row    = u16(e.box.row),
			col    = u16(e.box.col),
			width  = u16(e.box.width),
			height = u16(e.box.height),
			state  = _element_state(e),
			name   = e.name,
			text   = e.text,
		})
	}
	ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
}

@(private = "file")
_element_state :: proc(e: el.Element) -> (state: u8) {
	if e.focused do state |= proto.ELEMENT_FOCUSED
	if e.selected do state |= proto.ELEMENT_SELECTED
	if e.checked do state |= proto.ELEMENT_CHECKED
	return
}
