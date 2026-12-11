package feature_session_client

import "core:time"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

History_Client :: struct {
	conn: ipc.Client,
}

history_client_open :: proc(c: ^History_Client, timeout := 2 * time.Second) -> ipc.Error {
	dir_buf: [256]u8
	at, err := rt.history_endpoint(dir_buf[:])
	if err.kind != .None do return err
	opts := ipc.Client_Opts{role = u8(proto.Stream_Role.Cli)}
	return ipc.client_open(&c.conn, at, proto.history(), opts)
}

history_client_close :: proc(c: ^History_Client) {
	ipc.client_close(&c.conn)
}

history_client_list :: proc(
	c: ^History_Client,
	session: u32,
	allocator := context.temp_allocator,
	timeout := 5 * time.Second,
) -> (items: []proto.History_Meta, err: ipc.Error) {
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_history_list_req(&w, {session = session})
	ans: ipc.Answer
	ans, err = ipc.client_call(&c.conn, proto.MSG_HISTORY_LIST, codec.wire_bytes_written(&w), {timeout = timeout})
	if err.kind != .None do return
	r := codec.wire_reader(ans.body)
	res := proto.dec_history_list_result(&r, allocator)
	if !r.ok {
		err = {kind = .Bad_Reply, reason = "failed to decode history list result"}
		return
	}
	return res.items, {}
}

history_client_read_page :: proc(
	c: ^History_Client,
	session: u32,
	sel: proto.History_Sel,
	arg: u32,
	from_line: u32,
	max_lines: u32,
	allocator := context.temp_allocator,
	timeout := 5 * time.Second,
) -> (res: proto.History_Block_Result, err: ipc.Error) {
	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_history_read_req(&w, {
		session   = session,
		sel       = sel,
		arg       = arg,
		from_line = from_line,
		max_lines = max_lines,
	})
	ans: ipc.Answer
	ans, err = ipc.client_call(&c.conn, proto.MSG_HISTORY_READ, codec.wire_bytes_written(&w), {timeout = timeout})
	if err.kind != .None do return
	r := codec.wire_reader(ans.body)
	res = proto.dec_history_block_result(&r, allocator)
	if !r.ok {
		err = {kind = .Bad_Reply, reason = "failed to decode history block result"}
	}
	return
}

history_client_read_all :: proc(
	c: ^History_Client,
	session: u32,
	sel: proto.History_Sel,
	arg: u32,
	allocator := context.allocator,
	timeout := 5 * time.Second,
) -> (meta: proto.History_Meta, lines: []string, err: ipc.Error) {
	context.allocator = allocator
	all_lines := make([dynamic]string, allocator)
	defer if err.kind != .None {
		for line in all_lines do delete(line, allocator)
		delete(all_lines)
	}

	from: u32 = 0
	for {
		page, perr := history_client_read_page(c, session, sel, arg, from, 0, context.temp_allocator, timeout)
		if perr.kind != .None do return meta, nil, perr
		meta = page.meta
		if len(page.lines) == 0 && page.total_lines > 0 && from < page.total_lines {
			// Protection against progress stall
			return meta, nil, {kind = .Bad_Reply, reason = "server returned zero lines before total_lines reached"}
		}
		for line in page.lines {
			append(&all_lines, strings_clone(line, allocator))
		}
		from += u32(len(page.lines))
		if from >= page.total_lines || len(page.lines) == 0 {
			break
		}
	}
	return meta, all_lines[:], {}
}

@(private = "file")
strings_clone :: proc(s: string, allocator := context.allocator) -> string {
	if len(s) == 0 do return ""
	b := make([]u8, len(s), allocator)
	copy(b, s)
	return string(b)
}
