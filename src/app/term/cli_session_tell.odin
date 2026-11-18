package term

// The sender's side of requests: `term session tell` asks a session (a worker
// waiting in `next` takes it) and waits for its answer unless --async;
// `result` reads, waits for or cancels one later by its id. The sender is
// this process's own session ($TERM_SESSION_ID; none outside term).

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:time"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

AGENT_EXIT_REJECTED :: 5
TELL_DEFAULT_S      :: 30 * 60.0
RESULT_DEFAULT_S    :: 600.0
TELL_GRACE_MS       :: 5000 // the core answers its own timeout; this covers the trip

app_cli_session_tell :: proc(args: []string) -> int {
	a, parsed := _req_parse("tell", args, {.Json, .Async, .Timeout, .Parent})
	if !parsed do return 1
	if len(a.words) != 2 do return app_session_usage("tell")
	to, is_id := _parse_id(a.words[0])
	if !is_id do return app_session_usage("tell")
	body, read := _req_text(a.words[1])
	if !read do return 1
	timeout_s := a.timeout_s if .Timeout in a.set else TELL_DEFAULT_S
	from, _ := app_agent_self_id()
	wait := .Async not_in a.set
	msg := make([]u8, len(body) + 64, context.temp_allocator)
	w := plat_ipc.wire_writer(msg)
	proto.enc_tell_req(&w, {to = to, from = from, timeout_ms = u32(timeout_s * 1000), parent = a.parent, wait = wait, body = body})
	res, code := _tell_call(proto.MSG_TELL, plat_ipc.wire_bytes_written(&w), _wait_for(timeout_s) if wait else plat_ipc.CALL_DEFAULT, .Json in a.set)
	if code != 0 do return code
	return _tell_print(res, .Json in a.set)
}

// app_cli_session_result: `term session result <request>… [--wait|--follow]
// [-t s] [--json]` or `result <request> --cancel`.
app_cli_session_result :: proc(args: []string) -> int {
	a, parsed := _req_parse("result", args, {.Json, .Wait, .Follow, .Timeout, .Cancel})
	if !parsed do return 1
	req: proto.Result_Request
	for word in a.words {
		id, is_id := _req_id(word)
		if !is_id do return 1
		if req.n_ids == proto.RESULT_MAX_IDS do return app_session_usage("result")
		req.ids[req.n_ids] = id
		req.n_ids += 1
	}
	req.wait, req.follow = .Wait in a.set || .Follow in a.set, .Follow in a.set
	if req.n_ids == 0 || (req.n_ids > 1 && (!req.wait || req.follow)) do return app_session_usage("result")
	if .Cancel in a.set {
		if req.n_ids > 1 || a.set != {.Cancel} do return app_session_usage("result")
		b: [8]u8
		w := plat_ipc.wire_writer(b[:])
		plat_ipc.ww_u64(&w, req.ids[0])
		return app_agent_request_ok(proto.MSG_CANCEL, plat_ipc.wire_bytes_written(&w))
	}
	timeout_s := a.timeout_s if .Timeout in a.set else RESULT_DEFAULT_S
	req.timeout_ms = u32(timeout_s * 1000) if req.wait else 0
	b: [128]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_result_req(&w, req)
	res, code := _tell_call(proto.MSG_RESULT, plat_ipc.wire_bytes_written(&w), _wait_for(timeout_s) if req.wait else plat_ipc.CALL_DEFAULT, .Json in a.set)
	if code != 0 do return code
	return _tell_print(res, .Json in a.set)
}

@(private = "file")
_wait_for :: proc(timeout_s: f64) -> time.Duration {
	return time.Duration(timeout_s * f64(time.Second)) + TELL_GRACE_MS * time.Millisecond
}

// _tell_call sends a TELL or RESULT and waits for its final TELL_RESULT,
// printing the progress notes that come first (stderr; --json: stdout lines).
@(private = "file")
_tell_call :: proc(kind: u8, body: []u8, timeout: time.Duration, as_json: bool) -> (res: proto.Tell_Result, code: int) {
	as_json := as_json
	answer: []u8
	if answer, code = app_agent_call(kind, body, {timeout = timeout, on_event = _tell_progress, data = &as_json}); code != 0 do return
	r := plat_ipc.wire_reader(answer)
	res = proto.dec_tell_result(&r)
	if !plat_ipc.wr_done(&r) {
		fmt.eprintln("term: malformed result from the session core")
		return {}, 1
	}
	return res, 0
}

@(private = "file")
_tell_progress :: proc(data: rawptr, ev: plat_ipc.Client_Event) -> plat_ipc.Event_Action {
	p, is_progress := ev.(plat_ipc.Progress)
	if !is_progress do return .Continue
	r := plat_ipc.wire_reader(p.body)
	res := proto.dec_tell_result(&r)
	if !plat_ipc.wr_done(&r) || res.phase != .Progress do return .Continue // Accepted: the wait goes on
	if (^bool)(data)^ do _tell_json(res)
	else do fmt.eprintfln("[#%d progress] %s", res.id, res.progress)
	return .Continue
}

// _tell_print: exit 0 accepted, running or done; 5 rejected; 3 timed out;
// 1 failed, cancelled or an error.
@(private = "file")
_tell_print :: proc(res: proto.Tell_Result, as_json: bool) -> int {
	if as_json do _tell_json(res)
	switch res.phase {
	case .Rejected:
		if !as_json do fmt.eprintfln("term: %s", _reject_reason(res))
		return AGENT_EXIT_REJECTED
	case .Accepted:
		if !as_json do fmt.println(res.id) // ID=$(term session tell … --async)
		return 0
	case .Running, .Progress:
		if !as_json do fmt.printfln("[#%d running]%s%s", res.id, " " if len(res.progress) > 0 else "", res.progress)
		return 0
	case .Finished:
	}
	if !as_json {
		if len(res.text) > 0 {
			os.write(os.stdout, transmute([]u8)res.text)
			if res.text[len(res.text) - 1] != '\n' do fmt.println()
		}
		fmt.eprintfln("[#%d %s]", res.id, _status_word(res.status))
	}
	switch res.status {
	case .Done:                      return 0
	case .Timeout:                   return AGENT_EXIT_TIMEOUT
	case .Failed, .Cancelled, .Error: return 1
	}
	return 1
}

@(private = "file")
_tell_json :: proc(res: proto.Tell_Result) {
	data, err := json.marshal(res, {use_enum_names = true}, context.temp_allocator)
	fmt.println(string(data) if err == nil else "{}")
}

@(private = "file")
_status_word :: proc(s: proto.Tell_Status) -> string {
	switch s {
	case .Done:      return "done"
	case .Failed:    return "failed"
	case .Cancelled: return "cancelled"
	case .Timeout:   return "timed out"
	case .Error:     return "error"
	}
	return "?"
}

@(private = "file")
_reject_reason :: proc(res: proto.Tell_Result) -> string {
	switch res.reject {
	case .None, .Busy:   return fmt.tprintf("session %d is busy: its workers are all taken", res.to)
	case .Not_Listening: return fmt.tprintf("session %d takes no requests: no worker waits in `term session next`", res.to)
	case .Empty:         return "empty request"
	case .Too_Large:     return fmt.tprintf("request over %d bytes", proto.TELL_BODY_MAX)
	case .Full:          return "too many requests in flight"
	}
	return "rejected"
}
