package feature_history

import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"

MAX_HISTORY_PAYLOAD :: 1 << 20 // 1 MiB ipc server max payload limit

history_server_open :: proc(srv: ^ipc.Server, set: ^ipc.Poll_Set) -> ipc.Error {
	dir_buf: [256]u8
	dir, err := rt.session_dir(dir_buf[:])
	if err.kind != .None do return err
	at: ipc.Endpoint = {dir, rt.HISTORY_SOCKET}
	return ipc.server_open(srv, at, proto.history(), set)
}

history_server_drain :: proc(srv: ^ipc.Server, store: ^History_Store) {
	for ev in ipc.server_next(srv) {
		#partial switch e in ev {
		case ipc.Request:
			_handle_history_request(srv, store, e)
		}
	}
}

@(private = "file")
_handle_history_request :: proc(srv: ^ipc.Server, store: ^History_Store, req: ipc.Request) {
	req_var := req
	switch req.kind {
	case proto.MSG_HISTORY_LIST:
		m: proto.History_List_Req
		if !ipc.request_decode(&req_var, &m, proto.dec_history_list_req) {
			return
		}
		_reply_history_list(srv, store, req, m.session)
	case proto.MSG_HISTORY_READ:
		m: proto.History_Read_Req
		if !ipc.request_decode(&req_var, &m, proto.dec_history_read_req) {
			return
		}
		_reply_history_read(srv, store, req, m)
	case:
		ipc.fail(srv, req, u8(proto.Fail_Code.Bad_Request), "unknown request kind")
	}
}

@(private = "file")
_block_to_meta :: proc(b: ^History_Block) -> proto.History_Meta {
	return proto.History_Meta{
		id            = b.id,
		source        = b.source,
		command       = b.command,
		has_exit_code = b.has_exit_code,
		exit_code     = b.exit_code,
		status        = b.status,
		cwd           = b.cwd,
		started_ns    = b.started_ns,
		ended_ns      = b.ended_ns,
		lines         = u32(len(b.lines)),
		gap           = b.gap,
		alt           = b.alt,
		truncated     = b.truncated,
	}
}

@(private = "file")
_reply_history_list :: proc(srv: ^ipc.Server, store: ^History_Store, req: ipc.Request, session: u32) {
	items := history_list(store, session, context.temp_allocator)
	meta_items := make([]proto.History_Meta, len(items), context.temp_allocator)
	for it, i in items {
		meta_items[i] = proto.History_Meta{
			id            = it.id,
			source        = it.source,
			command       = it.command,
			has_exit_code = it.has_exit_code,
			exit_code     = it.exit_code,
			status        = it.status,
			cwd           = it.cwd,
			started_ns    = it.started_ns,
			ended_ns      = it.ended_ns,
			lines         = u32(it.num_lines),
			gap           = it.gap,
			alt           = it.alt,
			truncated     = it.truncated,
		}
	}
	buf := make([]u8, MAX_HISTORY_PAYLOAD, context.temp_allocator)
	w := ipc.wire_writer(buf)
	proto.enc_history_list_result(&w, {items = meta_items})
	if !w.ok {
		ipc.fail(srv, req, u8(proto.Fail_Code.Busy), "history list response exceeded payload limit")
		return
	}
	ipc.reply(srv, req, ipc.wire_bytes_written(&w))
}

@(private = "file")
_reply_history_read :: proc(srv: ^ipc.Server, store: ^History_Store, req: ipc.Request, m: proto.History_Read_Req) {
	b: ^History_Block
	ok: bool
	switch m.sel {
	case .Last:
		b, ok = history_last(store, m.session)
	case .Nth:
		b, ok = history_nth(store, m.session, int(m.arg))
	case .Id:
		b, ok = history_by_id(store, m.session, m.arg)
	case:
		ipc.fail(srv, req, u8(proto.Fail_Code.Bad_Request), "unknown history selector")
		return
	}
	if !ok || b == nil {
		ipc.fail(srv, req, u8(proto.Fail_Code.Not_Found), "session or block not found")
		return
	}
	_encode_and_reply_block(srv, req, b, m.from_line, m.max_lines)
}

@(private = "file")
_encode_and_reply_block :: proc(srv: ^ipc.Server, req: ipc.Request, b: ^History_Block, from_line, max_lines: u32) {
	total_lines := u32(len(b.lines))
	start := min(from_line, total_lines)
	avail := total_lines - start
	take := avail if max_lines == 0 else min(avail, max_lines)
	slice := b.lines[start:][:take]
	buf := make([]u8, MAX_HISTORY_PAYLOAD, context.temp_allocator)
	res := proto.History_Block_Result{
		meta        = _block_to_meta(b),
		total_lines = total_lines,
		from_line   = start,
		lines       = slice,
	}
	for {
		w := ipc.wire_writer(buf)
		proto.enc_history_block_result(&w, res)
		if w.ok {
			ipc.reply(srv, req, ipc.wire_bytes_written(&w))
			return
		}
		if len(res.lines) <= 1 {
			ipc.fail(srv, req, u8(proto.Fail_Code.Busy), "single line exceeded frame payload limit")
			return
		}
		res.lines = res.lines[:len(res.lines) / 2]
	}
}
