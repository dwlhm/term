package term

// The worker's side of requests: `term session next` waits for the next
// request to a session (default: the caller's own) and prints it; `answer`
// ends it with a text, `progress` replaces its progress note. The CLI does
// not hold what it took: once `next` returns, any client that may give the
// session input answers it (the agent that worked on it, a script).

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:time"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

Next_Json :: struct {
	id:      u64,
	session: u32,
	from:    u32,
	parent:  u64,
	body:    string,
}

// app_cli_session_next: `term session next [<id>] [-t seconds] [--json]`.
app_cli_session_next :: proc(args: []string) -> int {
	a, parsed := _req_parse("next", args, {.Json, .Timeout})
	if !parsed || len(a.words) > 1 do return app_session_usage("next")
	sid: u32
	if len(a.words) == 1 {
		id, is_id := _parse_id(a.words[0])
		if !is_id do return app_session_usage("next")
		sid = id
	} else {
		id, inside := _req_session(a)
		if !inside do return 1
		sid = id
	}
	timeout_ms := u32(a.timeout_s * 1000) if .Timeout in a.set else 0
	b: [16]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_next_req(&w, {sid = sid, timeout_ms = timeout_ms})
	wait := time.Duration(timeout_ms) * time.Millisecond + TELL_GRACE_MS * time.Millisecond if timeout_ms > 0 else plat_ipc.WAIT_FOREVER
	answer, code := app_agent_call(proto.MSG_NEXT, plat_ipc.wire_bytes_written(&w), {timeout = wait})
	if code != 0 do return code
	r := plat_ipc.wire_reader(answer)
	m := proto.dec_next_result(&r)
	if !plat_ipc.wr_done(&r) {
		fmt.eprintln("term: malformed request from the session core")
		return 1
	}
	if .Json in a.set {
		data, err := json.marshal(Next_Json{m.id, sid, m.from, m.parent, m.body}, {}, context.temp_allocator)
		fmt.println(string(data) if err == nil else "{}")
		return 0
	}
	from := fmt.tprintf("session %d", m.from) if m.from != 0 else "outside term"
	fmt.printfln("request %d from %s (answer: term session answer %d <text|->)", m.id, from, m.id)
	os.write(os.stdout, transmute([]u8)m.body)
	if len(m.body) > 0 && m.body[len(m.body) - 1] != '\n' do fmt.println()
	return 0
}

// app_cli_session_answer: `answer <request> <text|-> [--failed] [--session id]`
// (final) and `progress <request> <text|-> [--session id]`.
app_cli_session_answer :: proc(args: []string, final: bool) -> int {
	verb := "answer" if final else "progress"
	a, parsed := _req_parse(verb, args, {.Failed, .Session} if final else {.Session})
	if !parsed || len(a.words) != 2 do return app_session_usage(verb)
	id, is_id := _req_id(a.words[0])
	if !is_id do return 1
	text, read := _req_text(a.words[1])
	if !read do return 1
	sid, known := _req_session(a)
	if !known do return 1
	msg := make([]u8, len(text) + 32, context.temp_allocator)
	w := plat_ipc.wire_writer(msg)
	proto.enc_answer(&w, {sid = sid, id = id, failed = .Failed in a.set, text = text})
	return app_agent_request_ok(proto.MSG_ANSWER if final else proto.MSG_PROGRESS, plat_ipc.wire_bytes_written(&w))
}
