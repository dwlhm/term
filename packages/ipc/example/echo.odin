package ipc_example

// Echo over the IPC package, with nothing from term: a Server on a Poll_Set
// in a thread of its own answers ECHO with the text it got, and a Client in
// main calls it. Exit 0 = the answer came back intact. It is the proof that
// the package stands alone (spec 7.1) and the shortest complete use of it.

import "core:fmt"
import "core:os"
import "core:sync"
import "core:thread"
import ipc "../"
import codec "../codec"
import wait "../../wait"
import wait_host "../../wait/driver/host"

ROLE_CLIENT :: u8(1)
ECHO        :: u8(20) // str text → ECHO_BACK
ECHO_BACK   :: u8(21) // str text

catalog := [?]codec.Msg_Spec{{request = ECHO, answer = ECHO_BACK}}

protocol :: proc() -> codec.Protocol {
	return {name = "ipc echo", version = {0, 1, 0}, roles = {int(ROLE_CLIENT)}, catalog = catalog[:]}
}

Echo_Server :: struct {
	set:      wait.Poll_Set,
	srv:      ipc.Server,
	stopping: bool, // atomic
}

decode_text :: proc(r: ^codec.Wire_Reader) -> string { return codec.wr_str(r) }

serve :: proc(s: ^Echo_Server) {
	for !sync.atomic_load(&s.stopping) {
		wait.wait(&s.set, -1)
		for ev in ipc.server_next(&s.srv) {
			req, ok := ev.(ipc.Request)
			if !ok do continue
			text: string
			if !ipc.request_decode(&req, &text, decode_text) do continue // FAIL Bad_Request is sent
			buf: [512]u8
			w := codec.wire_writer(buf[:])
			codec.ww_str(&w, text)
			ipc.reply(&s.srv, req, codec.wire_bytes_written(&w))
		}
	}
}

call :: proc(at: ipc.Endpoint, text: string, out: []u8) -> (got: string, err: ipc.Error) {
	c: ipc.Client
	if err = ipc.client_open(&c, at, protocol(), {role = ROLE_CLIENT}); err.kind != .None do return
	defer ipc.client_close(&c)
	buf: [512]u8
	w := codec.wire_writer(buf[:])
	codec.ww_str(&w, text)
	a: ipc.Answer
	if a, err = ipc.client_call(&c, ECHO, codec.wire_bytes_written(&w)); err.kind != .None do return
	r := codec.wire_reader(a.body)
	s := codec.wr_str(&r)
	if !codec.wr_done(&r) || len(s) > len(out) {
		err = {kind = .Bad_Reply}
		return
	}
	copy(out, s)
	return string(out[:len(s)]), {}
}

// run serves and calls once; Error is a struct, so every step checks kind.
run :: proc() -> (err: ipc.Error) {
	dir_buf: [256]u8
	dir: string
	if dir, err = ipc.private_dir(dir_buf[:], "ipc-echo"); err.kind != .None do return
	at := ipc.Endpoint{dir, fmt.tprintf("echo-%d.sock", os.get_pid())}
	s: Echo_Server
	if wait.init(&s.set, 16) != .None do return {kind = .Start_Failed, reason = "cannot init poll set"}
	defer wait.destroy(&s.set)
	if err = ipc.server_open(&s.srv, at, protocol(), &s.set); err.kind != .None do return
	defer ipc.server_close(&s.srv)
	th := thread.create_and_start_with_poly_data(&s, serve)
	defer {
		sync.atomic_store(&s.stopping, true)
		wait.poke(&s.set)
		thread.join(th)
		thread.destroy(th)
	}
	out: [64]u8
	got: string
	if got, err = call(at, "hello", out[:]); err.kind != .None do return
	if got != "hello" do return {kind = .Bad_Reply, reason = got}
	fmt.println("echo:", got)
	return
}

main :: proc() {
	wait_host.register()
	if err := run(); err.kind != .None {
		fmt.eprintln("ipc echo:", ipc.error_message(err), err.reason)
		os.exit(1)
	}
}
