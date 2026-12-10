package cli

// `termctl tell`:
//   termctl tell [session] <text|-> [--urgency low|normal|high|critical] [--timeout d] [--json]
//   termctl tell <req> <text|-> [--json]
//   termctl tell <req> --done ok|fail [text|-] [--json]
//   termctl tell <req> --cancel [--json]

import "core:fmt"
import "core:strings"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"

app_cli_session_tell :: proc(args: []string) -> int {
	a, ok := _queue_parse("tell", args, {.Json, .Urgency, .Timeout, .Done, .Cancel})
	if !ok do return EXIT_USAGE
	if .Done in a.set && .Cancel in a.set do return _tell_bad("cannot combine --done and --cancel")
	c: plat_ipc.Client
	if err := proto.session_open(&c, .Cli, false); err.kind != .None do return _queue_fail(err)
	defer plat_ipc.client_close(&c)
	req, valid := _build_tell_req(&c, a)
	if !valid do return EXIT_USAGE
	msg := make([]u8, len(req.text) + 64, context.temp_allocator)
	w := plat_ipc.wire_writer(msg)
	proto.enc_queue_tell_req(&w, req)
	answer, code := _queue_call_on(&c, proto.MSG_TELL, plat_ipc.wire_bytes_written(&w))
	if code != EXIT_OK do return code
	r := plat_ipc.wire_reader(answer)
	res := proto.dec_queue_tell_res(&r)
	if !plat_ipc.wr_done(&r) {
		fmt.eprintln("termctl: malformed tell answer from core")
		return EXIT_ERROR
	}
	_print_tell_res(res, req.action, .Json in a.set)
	return EXIT_OK
}

@(private = "file")
_build_tell_req :: proc(c: ^plat_ipc.Client, a: Queue_Args) -> (req: proto.Queue_Tell_Request, ok: bool) {
	from, _ := app_agent_self_id()
	req.from = from
	if .Done in a.set do return _build_tell_done(a, from)
	if .Cancel in a.set do return _build_tell_cancel(a, from)
	return _build_tell_create_or_reply(c, a, from)
}

@(private = "file")
_build_tell_done :: proc(a: Queue_Args, from: u32) -> (req: proto.Queue_Tell_Request, ok: bool) {
	if .Urgency in a.set || .Timeout in a.set {
		_ = _tell_bad("--done does not take --urgency or --timeout")
		return {}, false
	}
	if len(a.words) < 1 || len(a.words) > 2 {
		_ = app_session_usage("tell")
		return {}, false
	}
	tid, parsed := proto.queue_parse_task_id(a.words[0])
	if !parsed {
		_ = _tell_bad("not a task id (expected <session>#<seq>)")
		return {}, false
	}
	text := ""
	if len(a.words) == 2 {
		t, read_ok := _req_text(a.words[1])
		if !read_ok do return {}, false
		text = t
	}
	act := proto.Queue_Tell_Action.Done_Ok if a.done_result == .Ok else .Done_Fail
	return {session = tid.session, seq = tid.seq, from = from, action = act, text = text}, true
}

@(private = "file")
_build_tell_cancel :: proc(a: Queue_Args, from: u32) -> (req: proto.Queue_Tell_Request, ok: bool) {
	if .Urgency in a.set || .Timeout in a.set || len(a.words) != 1 {
		_ = app_session_usage("tell")
		return {}, false
	}
	tid, parsed := proto.queue_parse_task_id(a.words[0])
	if !parsed {
		_ = _tell_bad("not a task id (expected <session>#<seq>)")
		return {}, false
	}
	return {session = tid.session, seq = tid.seq, from = from, action = .Cancel}, true
}

@(private = "file")
_build_tell_create_or_reply :: proc(c: ^plat_ipc.Client, a: Queue_Args, from: u32) -> (req: proto.Queue_Tell_Request, ok: bool) {
	if len(a.words) == 1 {
		if from == 0 {
			_ = _tell_bad("which session? (pass <session> or run inside a term session)")
			return {}, false
		}
		text, read_ok := _req_text(a.words[0])
		if !read_ok do return {}, false
		urg := a.urgency if .Urgency in a.set else .Normal
		return {session = from, from = from, action = .Create, urgency = urg, timeout_ms = a.timeout_ms, text = text}, true
	}
	if len(a.words) != 2 {
		_ = app_session_usage("tell")
		return {}, false
	}
	text, read_ok := _req_text(a.words[1])
	if !read_ok do return {}, false
	if strings.contains_rune(a.words[0], '#') {
		if .Urgency in a.set || .Timeout in a.set {
			_ = _tell_bad("thread reply does not take --urgency or --timeout")
			return {}, false
		}
		tid, parsed := proto.queue_parse_task_id(a.words[0])
		if !parsed {
			_ = _tell_bad("not a task id (expected <session>#<seq>)")
			return {}, false
		}
		return {session = tid.session, seq = tid.seq, from = from, action = .Reply, text = text}, true
	}
	sid, err := app_session_ref(c, a.words[0])
	if err.code != EXIT_OK {
		_ = app_session_ref_fail(err)
		return {}, false
	}
	urg := a.urgency if .Urgency in a.set else .Normal
	return {session = sid, from = from, action = .Create, urgency = urg, timeout_ms = a.timeout_ms, text = text}, true
}

@(private = "file")
_tell_bad :: proc(msg: string) -> int {
	fmt.eprintfln("termctl tell: %s", msg)
	return EXIT_USAGE
}
