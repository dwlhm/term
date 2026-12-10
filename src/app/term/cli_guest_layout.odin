package term

// The second forced command, `termctl guest <g> --layout`, carries one request
// per stdin line to Term.app's ctl.sock. The principal is always <g> from argv;
// the guest cannot name another one. `tab new -- cmd` creates the session on a
// NARROWed core link first (A-I1), then asks the app for the tab.

import "core:fmt"
import "core:strings"
import "core:sys/posix"

import ctrl_feat "../../features/control"
import api "../../features/session_api"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"

Guest_Layout_Send :: proc(line: string, buf: []u8) -> (reply: string, err: plat_ipc.Error)
Guest_Layout_Create :: proc(name: string, contract: proto.Contract, spec: ^proto.Spawn_Msg, data: rawptr) -> (id: u32, err: plat_ipc.Error)

app_cli_guest_layout_with :: proc(name: string, contract: proto.Contract, send: Guest_Layout_Send, create: Guest_Layout_Create, data: rawptr) -> int {
	send_fn: Guest_Layout_Send = send
	create_fn: Guest_Layout_Create = create
	if send_fn == nil do send_fn = _guest_layout_send
	if create_fn == nil do create_fn = _guest_layout_create
	line_buf: [8192]u8
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	last := 0
	for {
		line, eof, ok := _guest_layout_read_line(line_buf[:])
		if !ok {
			_guest_layout_print("err bad_request request line is too long\n")
			return 1
		}
		if eof do return last
		s := strings.trim_space(line)
		if len(s) == 0 do continue
		if strings.has_prefix(s, "as=") {
			last = max(last, _guest_layout_error(.Bad_Request, "the forced command names the principal"))
			continue
		}
		last = max(last, _guest_layout_one(name, contract, s, send_fn, create_fn, data, reply_buf[:]))
	}
}

@(private = "file")
_guest_layout_one :: proc(name: string, contract: proto.Contract, s: string, send: Guest_Layout_Send, create: Guest_Layout_Create, data: rawptr, reply_buf: []u8) -> int {
	if _guest_layout_wants_spawn(s) do return _guest_layout_spawn(name, contract, s, send, create, data, reply_buf)
	req, perr := ctrl_feat.control_parse_request(s)
	if perr != .None do return _guest_layout_error(.Bad_Request, ctrl_feat.control_parse_error_message(perr))
	if !control_guest_verb_allowed(req.verb) do return _guest_layout_deny(CONTROL_GUEST_FORBIDDEN)
	req.as = name
	buf: [8192]u8
	line := ctrl_feat.control_format_request(req, buf[:])
	if len(line) == 0 do return _guest_layout_error(.Bad_Request, "invalid request")
	reply, err := send(line, reply_buf)
	if err.kind != .None do return _guest_layout_error(.GUI_Unavailable, plat_ipc.error_message(err))
	return _guest_layout_reply(reply)
}

@(private = "file")
_guest_layout_wants_spawn :: proc(s: string) -> bool {
	if !strings.has_prefix(s, "tab new ") do return false
	return strings.contains(s, " -- ") || strings.has_suffix(s, " --")
}

@(private = "file")
_guest_layout_spawn :: proc(name: string, contract: proto.Contract, s: string, send: Guest_Layout_Send, create: Guest_Layout_Create, data: rawptr, reply_buf: []u8) -> int {
	tokens := strings.split(s, " ", context.temp_allocator)
	if len(tokens) < 4 || tokens[0] != "tab" || tokens[1] != "new" {
		return _guest_layout_error(.Bad_Request, "tab new needs a command")
	}
	spec: proto.Spawn_Msg
	if !app_cli_parse_new(tokens[2:], &spec) {
		return _guest_layout_error(.Bad_Request, "cannot parse spawn arguments")
	}
	spawn_req := proto.Guest_Req{cls = .Spawn, used = 0, now = 0}
	if !proto.contract_allows(contract, spawn_req, .Remote) {
		return _guest_layout_error(.Forbidden, "this client may not spawn")
	}
	id, err := create(name, contract, &spec, data)
	if err.kind != .None {
		fmt.eprintfln("termctl guest %s: %s", name, plat_ipc.error_message(err))
		return _guest_layout_error(.Internal, "the session could not be created")
	}
	fmt.printfln("%d", id) // A-I1: the session survives an unreachable app.
	reply, serr := send(fmt.tprintf("as=%s tab new --session %d", name, id), reply_buf)
	if serr.kind != .None do return _guest_layout_error(.GUI_Unavailable, plat_ipc.error_message(serr))
	return _guest_layout_reply(reply)
}

@(private = "file")
_guest_layout_read_line :: proc(buf: []u8) -> (line: string, eof: bool, ok: bool) {
	n := 0
	for n < len(buf) {
		b: [1]u8
		got := posix.read(0, raw_data(b[:]), 1)
		if got < 0 {
			if posix.errno() == .EINTR do continue
			return "", false, false
		}
		if got == 0 do break
		if b[0] == '\n' do return string(buf[:n]), false, true
		if b[0] != '\r' {
			buf[n] = b[0]
			n += 1
		}
	}
	if n == len(buf) do return "", false, false
	return string(buf[:n]), n == 0, true
}

@(private = "file")
_guest_layout_send :: proc(line: string, buf: []u8) -> (reply: string, err: plat_ipc.Error) {
	at_buf: [256]u8
	at, aerr := proto.control_endpoint(at_buf[:])
	if aerr.kind != .None do return "", aerr
	return app_control_request(at, line, buf)
}

@(private = "file")
_guest_layout_create :: proc(name: string, contract: proto.Contract, spec: ^proto.Spawn_Msg, data: rawptr) -> (id: u32, err: plat_ipc.Error) {
	_ = data
	c: plat_ipc.Client
	if err = api.api_open(&c, false); err.kind != .None do return
	defer plat_ipc.client_close(&c)
	buf: [4096]u8
	w := plat_ipc.wire_writer(buf[:])
	proto.enc_narrow(&w, {contract = contract, principal = name, remote = true})
	if _, err = plat_ipc.client_call(&c, proto.MSG_NARROW, plat_ipc.wire_bytes_written(&w)); err.kind != .None do return
	return api.api_new(&c, spec)
}

@(private = "file")
_guest_layout_reply :: proc(reply: string) -> int {
	_guest_layout_print(reply)
	ok, code, _, _, well := ctrl_feat.control_split_reply(reply)
	if well && !ok do return app_ctl_exit_code(code)
	return 0
}

@(private = "file")
_guest_layout_deny :: proc(message: string) -> int {
	return _guest_layout_error(.Forbidden, message)
}

@(private = "file")
_guest_layout_error :: proc(code: ctrl_feat.Control_Err_Code, message: string) -> int {
	b := strings.builder_make(context.temp_allocator)
	ctrl_feat.control_write_err(&b, code, message)
	_guest_layout_print(strings.to_string(b))
	return app_ctl_exit_code(_guest_layout_code(code))
}

@(private = "file")
_guest_layout_code :: proc(code: ctrl_feat.Control_Err_Code) -> string {
	#partial switch code {
	case .GUI_Unavailable: return "gui_unavailable"
	case .Forbidden, .Busy: return "forbidden"
	case .Timeout: return "timeout"
	case .Exited: return "exited"
	}
	return "internal"
}

@(private = "file")
_guest_layout_print :: proc(reply: string) {
	fmt.print(reply)
	if !strings.has_suffix(reply, "\n") do fmt.println()
}
