package cli

// `termctl queue` subcommands:
//   termctl queue [session] [--state pending|claimed|done] [--urgency u] [--json]
//   termctl queue show <req> [--since <msg>] [--json]
//   termctl queue claim [session] [--max n] [--no-wait] [-t d] [--json] | queue claim <req> [--json]
//   termctl queue release <req> [--json]
//   termctl queue wait <req> [--for reply|done] [--timeout d] [--since <msg>] [--json]
//   termctl queue set [session] [--max-claim n] [--cap n] [--json]

import "core:fmt"
import "core:strings"
import "core:time"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"

app_cli_session_queue :: proc(args: []string) -> int {
	if len(args) > 0 {
		switch args[0] {
		case "show":    return _queue_show(args[1:])
		case "claim":   return _queue_claim(args[1:])
		case "release": return _queue_release(args[1:])
		case "wait":    return _queue_wait(args[1:])
		case "set":     return _queue_set(args[1:])
		}
	}
	return _queue_list(args)
}

@(private = "file")
_queue_list :: proc(args: []string) -> int {
	a, ok := _queue_parse("queue", args, {.Json, .State, .Urgency})
	if !ok || len(a.words) > 1 do return _queue_usage()
	c: plat_ipc.Client
	if err := proto.session_open(&c, .Cli, false); err.kind != .None do return _queue_fail(err)
	defer plat_ipc.client_close(&c)
	sid, sid_ok := _queue_self_or_arg(&c, a.words[:])
	if !sid_ok do return EXIT_USAGE
	b: [16]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_queue_list_req(&w, {
		session        = sid,
		filter_state   = u8(a.state) if .State in a.set else 0,
		filter_urgency = u8(a.urgency) if .Urgency in a.set else 0,
	})
	answer, code := _queue_call_on(&c, proto.MSG_QUEUE_LIST, plat_ipc.wire_bytes_written(&w))
	if code != EXIT_OK do return code
	r := plat_ipc.wire_reader(answer)
	res := proto.dec_queue_list_res(&r, context.temp_allocator)
	if !plat_ipc.wr_done(&r) {
		fmt.eprintln("termctl: malformed queue list answer")
		return EXIT_ERROR
	}
	_print_queue_list(res, .Json in a.set)
	return EXIT_OK
}

@(private = "file")
_queue_show :: proc(args: []string) -> int {
	a, ok := _queue_parse("queue show", args, {.Json, .Since})
	if !ok || len(a.words) != 1 do return _queue_usage()
	tid, parsed := proto.queue_parse_task_id(a.words[0])
	if !parsed do return _queue_bad("queue show", "expected <session>#<seq>")
	since, sok := _resolve_since(tid, a)
	if !sok do return EXIT_USAGE
	b: [16]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_queue_show_req(&w, {session = tid.session, seq = tid.seq, since_msg = since})
	answer, code := _queue_call(proto.MSG_QUEUE_SHOW, plat_ipc.wire_bytes_written(&w))
	if code != EXIT_OK do return code
	r := plat_ipc.wire_reader(answer)
	res := proto.dec_queue_show_res(&r, context.temp_allocator)
	if !plat_ipc.wr_done(&r) {
		fmt.eprintln("termctl: malformed queue show answer")
		return EXIT_ERROR
	}
	_print_queue_show(res, .Json in a.set)
	return EXIT_OK
}

@(private = "file")
_queue_claim :: proc(args: []string) -> int {
	a, ok := _queue_parse("queue claim", args, {.Json, .Max, .No_Wait, .Timeout})
	if !ok || len(a.words) > 1 do return _queue_usage()
	c: plat_ipc.Client
	if err := proto.session_open(&c, .Cli, false); err.kind != .None do return _queue_fail(err)
	defer plat_ipc.client_close(&c)
	wsid, _ := app_agent_self_id()
	req := proto.Queue_Claim_Request{
		worker_session = wsid,
		max_count      = a.max_count if .Max in a.set else 1,
		timeout_ms     = a.timeout_ms,
		no_wait        = .No_Wait in a.set,
	}
	if len(a.words) == 1 && strings.contains_rune(a.words[0], '#') {
		if .Max in a.set || .No_Wait in a.set do return _queue_bad("queue claim", "claiming a specific task does not take --max or --no-wait")
		tid, parsed := proto.queue_parse_task_id(a.words[0])
		if !parsed do return _queue_bad("queue claim", "expected <session>#<seq>")
		req.session, req.seq = tid.session, tid.seq
	} else {
		sid, sid_ok := _queue_self_or_arg(&c, a.words[:])
		if !sid_ok do return EXIT_USAGE
		req.session = sid
	}
	b: [32]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_queue_claim_req(&w, req)
	wait := _claim_wait_dur(req)
	answer, code := _queue_call_on(&c, proto.MSG_QUEUE_CLAIM, plat_ipc.wire_bytes_written(&w), wait)
	if code != EXIT_OK do return code
	r := plat_ipc.wire_reader(answer)
	res := proto.dec_queue_claim_res(&r, context.temp_allocator)
	if !plat_ipc.wr_done(&r) {
		fmt.eprintln("termctl: malformed queue claim answer")
		return EXIT_ERROR
	}
	_print_queue_claim(res.tasks, .Max in a.set, .Json in a.set)
	return EXIT_OK
}

@(private = "file")
_queue_release :: proc(args: []string) -> int {
	a, ok := _queue_parse("queue release", args, {.Json})
	if !ok || len(a.words) != 1 do return _queue_usage()
	tid, parsed := proto.queue_parse_task_id(a.words[0])
	if !parsed do return _queue_bad("queue release", "expected <session>#<seq>")
	wsid, _ := app_agent_self_id()
	b: [16]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_queue_release_req(&w, {session = tid.session, seq = tid.seq, worker_session = wsid})
	if _, code := _queue_call(proto.MSG_QUEUE_RELEASE, plat_ipc.wire_bytes_written(&w)); code != EXIT_OK do return code
	_print_queue_release(tid, .Json in a.set)
	return EXIT_OK
}

@(private = "file")
_queue_wait :: proc(args: []string) -> int {
	a, ok := _queue_parse("queue wait", args, {.Json, .For, .Timeout, .Since})
	if !ok || len(a.words) != 1 do return _queue_usage()
	tid, parsed := proto.queue_parse_task_id(a.words[0])
	if !parsed do return _queue_bad("queue wait", "expected <session>#<seq>")
	since, sok := _resolve_since(tid, a)
	if !sok do return EXIT_USAGE
	wf := a.wait_for if .For in a.set else .Done
	b: [32]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_queue_wait_req(&w, {session = tid.session, seq = tid.seq, since_msg = since, timeout_ms = a.timeout_ms, wait_for = wf})
	wait := time.Duration(a.timeout_ms) * time.Millisecond + QUEUE_GRACE_MS * time.Millisecond if a.timeout_ms > 0 else plat_ipc.WAIT_FOREVER
	answer, code := _queue_call(proto.MSG_QUEUE_WAIT, plat_ipc.wire_bytes_written(&w), wait)
	if code != EXIT_OK do return code
	r := plat_ipc.wire_reader(answer)
	res := proto.dec_queue_wait_res(&r)
	if !plat_ipc.wr_done(&r) {
		fmt.eprintln("termctl: malformed queue wait answer")
		return EXIT_ERROR
	}
	_print_queue_wait(res, .Json in a.set)
	return _wait_exit_code(res.task, wf)
}

@(private = "file")
_queue_set :: proc(args: []string) -> int {
	a, ok := _queue_parse("queue set", args, {.Json, .Max_Claim, .Cap})
	if !ok || len(a.words) > 1 do return _queue_usage()
	if .Max_Claim not_in a.set && .Cap not_in a.set {
		return _queue_bad("queue set", "pass --max-claim <n> and/or --cap <n>")
	}
	c: plat_ipc.Client
	if err := proto.session_open(&c, .Cli, false); err.kind != .None do return _queue_fail(err)
	defer plat_ipc.client_close(&c)
	sid, sid_ok := _queue_self_or_arg(&c, a.words[:])
	if !sid_ok do return EXIT_USAGE
	b: [16]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_queue_set_req(&w, {session = sid, max_claim = a.max_claim, cap = a.cap})
	if _, code := _queue_call_on(&c, proto.MSG_QUEUE_SET, plat_ipc.wire_bytes_written(&w)); code != EXIT_OK do return code
	_print_queue_set(sid, a.max_claim, a.cap, .Json in a.set)
	return EXIT_OK
}

@(private = "file")
_resolve_since :: proc(tid: proto.Queue_Task_Id, a: Queue_Args) -> (u32, bool) {
	if .Since not_in a.set do return 0, true
	mtid, mseq, has_task, ok := proto.queue_parse_msg_id(a.since_raw)
	if !ok || (has_task && mtid != tid) {
		fmt.eprintfln("termctl: bad --since value %q", a.since_raw)
		return 0, false
	}
	return mseq, true
}

@(private = "file")
_claim_wait_dur :: proc(req: proto.Queue_Claim_Request) -> time.Duration {
	if req.no_wait || req.seq > 0 do return plat_ipc.CALL_DEFAULT
	if req.timeout_ms > 0 do return time.Duration(req.timeout_ms) * time.Millisecond + QUEUE_GRACE_MS * time.Millisecond
	return plat_ipc.WAIT_FOREVER
}

@(private = "file")
_wait_exit_code :: proc(t: proto.Queue_Task_Summary, wf: proto.Queue_Wait_For) -> int {
	switch t.state {
	case .Done:      return EXIT_OK if t.done_result == .Ok else EXIT_ERROR
	case .Cancelled: return EXIT_ERROR
	case .Timeout:   return EXIT_TIMEOUT
	case .Pending, .Claimed:
		return EXIT_OK if wf == .Reply else EXIT_ERROR
	}
	return EXIT_ERROR
}

@(private = "file")
_queue_usage :: proc() -> int {
	_ = app_session_usage("queue")
	return EXIT_USAGE
}

@(private = "file")
_queue_bad :: proc(verb, msg: string) -> int {
	fmt.eprintfln("termctl %s: %s", verb, msg)
	return EXIT_USAGE
}
