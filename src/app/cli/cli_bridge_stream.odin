package cli

// `termd bridge-stream <nama>`: one inbound stream of a linked peer. termbridge
// runs it with the stream's bytes as stdin and stdout, and the peer's client
// speaks a whole session link on them, HELLO first. termd keeps the policy
// (spec doc tab "termbridge riset", decisions 5, 11, 17): the stream acts as
// principal <nama>, Remote, under grants/<nama>.lua, or under a contract that
// allows nothing when that grant is missing, broken or expired, so the core
// answers every request Forbidden (laws R2, R3). The core is started when none
// runs. It connects as a Cli whatever role the client names: pixels come as
// frames, since no fd crosses a pipe.

import "core:fmt"
import "core:os"
import "core:time"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import wait "../../../packages/wait"

BRIDGE_STREAM_USAGE :: "usage: termd bridge-stream <nama>   (run by term-bridge: stdin/stdout carry one inbound stream)"

// A refusal's FAIL body: u32 req · u8 code · str reason, the reason cut to fit.
BRIDGE_FAIL_MAX  :: 512
BRIDGE_FAIL_HEAD :: size_of(u32) + size_of(u8) + size_of(u32)

Bridge_Hello_Verdict :: enum {
	Accept,
	Drop,           // not a HELLO: closed without a word, as the core does
	Refuse_Version, // HELLO + FAIL Version
	Refuse_Role,    // HELLO + FAIL Bad_Request
}

// bridge_hello_judge: what the core would say to this first frame.
bridge_hello_judge :: proc(kind: u8, channel: u32, payload: []u8) -> (v: Bridge_Hello_Verdict, h: plat_ipc.Hello_Info) {
	ok: bool
	h, ok = plat_ipc.hello_decode(payload)
	switch {
	case kind != proto.MSG_HELLO || channel != 0 || !ok:
		return .Drop, h
	case !plat_ipc.version_match(h.version, proto.SESSION_VERSION):
		return .Refuse_Version, h
	case int(h.role) >= 64 || int(h.role) not_in proto.session().roles:
		return .Refuse_Role, h
	}
	return .Accept, h
}

// bridge_stream_contract: the peer's grant, or contract_nothing and why.
bridge_stream_contract :: proc(name: string) -> (c: proto.Contract, why: string) {
	path, ok := grant_path(name)
	if !ok do return proto.contract_nothing(), "no grant directory"
	if !os.exists(path) do return proto.contract_nothing(), "no grant"
	loaded, expired := grant_load(path)
	if expired do return proto.contract_nothing(), "the grant expired"
	if !loaded.ok do return proto.contract_nothing(), loaded.err
	return loaded.contract, ""
}

app_cli_bridge_stream :: proc(args: []string) -> int {
	if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") {
		fmt.println(BRIDGE_STREAM_USAGE)
		fmt.println("  the stream acts as principal <nama>, Remote, under $XDG_CONFIG_HOME/term/grants/<nama>.lua;")
		fmt.println("  without a usable grant every request is Forbidden")
		fmt.println("  exits 0 stream or core ended · 1 no HELLO or no core · 2 bad argument · 5 HELLO refused")
		return EXIT_OK
	}
	if len(args) != 1 {
		fmt.eprintln(BRIDGE_STREAM_USAGE)
		return EXIT_USAGE
	}
	name := args[0]
	if problem := grant_name_problem(name); problem != "" {
		fmt.eprintfln("termd bridge-stream: %s", problem)
		return EXIT_USAGE
	}
	hb: [plat_ipc.HELLO_MAX]u8
	kind, channel, payload, read := _bridge_read_hello(wait.std_stream(.In), hb[:])
	if !read {
		fmt.eprintfln("termd bridge-stream %s: no HELLO within %d ms", name, plat_ipc.SERVER_HELLO_MS)
		return EXIT_ERROR
	}
	verdict, h := bridge_hello_judge(kind, channel, payload)
	switch verdict {
	case .Accept:
	case .Drop:
		fmt.eprintfln("termd bridge-stream %s: the first frame is not a HELLO", name)
		return EXIT_ERROR
	case .Refuse_Version:
		return _bridge_refuse(plat_ipc.FAIL_VERSION, plat_ipc.version_reason(proto.session().name, h.version, proto.SESSION_VERSION))
	case .Refuse_Role:
		return _bridge_refuse(plat_ipc.FAIL_BAD_REQUEST, "this role may not connect")
	}
	contract, why := bridge_stream_contract(name)
	if why != "" do fmt.eprintfln("termd bridge-stream %s: %s: every request is Forbidden", name, why)
	link, err := link_narrow({contract = contract, principal = name, remote = true})
	#partial switch err.kind {
	case .None:
	case .Busy:    return _bridge_refuse(plat_ipc.FAIL_BUSY, err.reason)
	case .Version: return _bridge_refuse(plat_ipc.FAIL_VERSION, err.reason)
	case .Failed:
		// The core's remote connections are all taken: the client hears Busy.
		if err.code == plat_ipc.FAIL_BUSY do return _bridge_refuse(plat_ipc.FAIL_BUSY, err.reason)
		app_fail(err)
		return EXIT_ERROR
	case:
		app_fail(err)
		return EXIT_ERROR
	}
	defer link_close(&link)
	ob: [plat_ipc.STREAM_HEADER + plat_ipc.HELLO_MAX]u8
	if wait.stream_write_all(wait.std_stream(.Out), _bridge_hello_frame(ob[:])) != .None do return EXIT_ERROR
	link_bridge(link)
	return EXIT_OK
}

// _bridge_read_hello reads exactly one frame header and its payload from s
// (never a byte past them: the rest belongs to the core) within
// SERVER_HELLO_MS. ok = false on EOF, timeout, or a payload over HELLO_MAX.
@(private = "file")
_bridge_read_hello :: proc(s: wait.Stream, payload_buf: []u8) -> (kind: u8, channel: u32, payload: []u8, ok: bool) {
	due := time.tick_now()._nsec + i64(plat_ipc.SERVER_HELLO_MS) * i64(time.Millisecond)
	head: [plat_ipc.STREAM_HEADER]u8
	if !_bridge_read_full(s, head[:], due) do return
	n: int
	kind, channel, n, ok = plat_ipc.stream_parse_header(head[:], len(payload_buf))
	if !ok do return
	payload = payload_buf[:n]
	ok = _bridge_read_full(s, payload, due)
	return
}

@(private = "file")
_bridge_read_full :: proc(s: wait.Stream, dst: []u8, due: i64) -> bool {
	src := wait.stream_wait_source(s)
	for off := 0; off < len(dst); {
		left_ns := due - time.tick_now()._nsec
		if left_ns <= 0 do return false
		left_ms := i32(clamp((left_ns + 999_999) / 1_000_000, 1, i64(max(i32))))
		_, _, st := wait.wait_one(src, {.Readable}, left_ms)
		if st != .Ready do return false
		n, eof, wb, err := wait.stream_read(s, dst[off:])
		if eof || err != .None do return false
		if wb do continue
		off += n
	}
	return true
}

// _bridge_hello_frame: our HELLO as a whole frame in buf.
@(private = "file")
_bridge_hello_frame :: proc(buf: []u8) -> []u8 {
	body := plat_ipc.hello_encode(buf[plat_ipc.STREAM_HEADER:], proto.SESSION_VERSION, 0)
	plat_ipc.stream_put_header(buf, proto.MSG_HELLO, 0, len(body))
	return buf[:plat_ipc.STREAM_HEADER + len(body)]
}

// _bridge_refuse answers the client as the core refuses one: HELLO, then
// FAIL with req 0, then the end of the stream.
@(private = "file")
_bridge_refuse :: proc(code: u8, reason: string) -> int {
	hb: [plat_ipc.STREAM_HEADER + plat_ipc.HELLO_MAX]u8
	fb: [plat_ipc.STREAM_HEADER + BRIDGE_FAIL_MAX]u8
	w := codec.wire_writer(fb[plat_ipc.STREAM_HEADER:])
	codec.ww_u32(&w, 0)
	codec.ww_u8(&w, code)
	codec.ww_str(&w, reason[:min(len(reason), BRIDGE_FAIL_MAX - BRIDGE_FAIL_HEAD)])
	body := codec.wire_bytes_written(&w)
	plat_ipc.stream_put_header(fb[:], proto.MSG_FAIL, 0, len(body))
	fmt.eprintfln("termd bridge-stream: refused (%d): %s", code, reason)
	out_s := wait.std_stream(.Out)
	ok := wait.stream_write_all(out_s, _bridge_hello_frame(hb[:])) == .None &&
		wait.stream_write_all(out_s, fb[:plat_ipc.STREAM_HEADER + len(body)]) == .None
	return EXIT_REJECTED if ok else EXIT_ERROR
}
