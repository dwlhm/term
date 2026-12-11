package feature_session_core_tests

// Processes of their own for the guest tests: scripts/stress/guest_probe.py
// connects to the core from its own pid, so the core sees a real process
// tree. Lines go in, answers come out (the script's header lists them).

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import pi "../../../platform/procinfo"
import codec "../../../../packages/ipc/codec"

Probe :: struct {
	handle: os.Process,
	in_w:  ^os.File,
	out_r: ^os.File,
	pid:   i32,
}

probe_start :: proc(sock: string) -> (p: Probe, ok: bool) {
	in_r, in_w, e1 := os.pipe()
	out_r, out_w, e2 := os.pipe()
	if e1 != nil || e2 != nil do return
	defer { os.close(in_r); os.close(out_w) }
	proc_, err := os.process_start({command = {"/usr/bin/env", "python3", "-I", "scripts/stress/guest_probe.py", sock}, stdin = in_r, stdout = out_w, stderr = os.stderr})
	if err != nil do return
	p = {handle = proc_, in_w = in_w, out_r = out_r}
	pid, got := strconv.parse_int(strings.trim_prefix(_probe_line(&p), "ready "))
	p.pid = i32(pid)
	return p, got && p.pid == i32(proc_.pid)
}

// probe_stop ends the probe (and the one below it) and reaps it.
probe_stop :: proc(p: ^Probe) {
	os.close(p.in_w)
	_, _ = os.process_wait(p.handle)
	os.close(p.out_r)
}

// probe_ask sends one line; its one-line answer.
probe_ask :: proc(p: ^Probe, line: string) -> string {
	_, _ = os.write_string(p.in_w, fmt.tprintf("%s\n", line))
	return _probe_line(p)
}

@(private = "file")
_probe_line :: proc(p: ^Probe) -> string {
	b := make([dynamic]u8, context.temp_allocator)
	one: [1]u8
	for {
		n, err := os.read(p.out_r, one[:])
		if n == 0 || err != nil || one[0] == '\n' do break
		append(&b, one[0])
	}
	return string(b[:])
}

// probe_raw sends one channel 0 request ("child " in front of via goes to
// the probe below): Fail_Code{} when it was answered, else the FAIL's code.
probe_raw :: proc(p: ^Probe, kind: u8, body: []u8, via := "") -> proto.Fail_Code {
	hx := hex.encode(body, context.temp_allocator)
	answer := probe_ask(p, fmt.tprintf("%sraw %d %s", via, kind, string(hx)))
	if strings.has_prefix(answer, "ok ") do return {}
	code, _ := strconv.parse_int(strings.trim_prefix(answer, "fail "))
	return proto.Fail_Code(code) if strings.has_prefix(answer, "fail ") else proto.Fail_Code(255)
}

probe_send_body :: proc(buf: []u8, id: u32) -> []u8 {
	w := codec.wire_writer(buf)
	proto.enc_send_req(&w, {id = id, bytes = transmute([]u8)string("x")})
	return codec.wire_bytes_written(&w)
}

probe_read_body :: proc(buf: []u8, id: u32) -> []u8 {
	w := codec.wire_writer(buf)
	proto.enc_read_req(&w, {id = id})
	return codec.wire_bytes_written(&w)
}

// guest_start asks, as conn, for a guest of the process (its real start time
// unless start_ns says otherwise); the guest's id when it answered.
guest_start :: proc(conn: ^Cli, pid: i32, name: string, c: proto.Contract, start_ns: Maybe(i64) = nil, auth: u8 = 0) -> (id: u32, code: proto.Fail_Code) {
	_, real, _ := pi.proc_info(pid)
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_guest_start(&w, {pid = u32(pid), start_ns = start_ns.? or_else real, name = name, contract = c, auth = auth})
	cli_send(conn, proto.MSG_GUEST_START, codec.wire_bytes_written(&w))
	f, ok := cli_answer(conn, proto.MSG_GUEST_STARTED, 3000)
	if !ok do return 0, .Timeout
	if f.kind == proto.MSG_FAIL do return 0, cli_fail_code(f.payload)
	r := codec.wire_reader(f.payload)
	return codec.wr_u32(&r), {}
}

// guest_start_body: the request body for a probe to send (hex-encoded by probe_raw).
guest_start_body :: proc(buf: []u8, pid: i32, name: string, c: proto.Contract) -> []u8 {
	_, real, _ := pi.proc_info(pid)
	w := codec.wire_writer(buf)
	proto.enc_guest_start(&w, {pid = u32(pid), start_ns = real, name = name, contract = c})
	return codec.wire_bytes_written(&w)
}

// audit_count: lines of the audit log holding every one of parts.
audit_count :: proc(parts: ..string) -> (n: int) {
	buf: [512]u8
	data, err := os.read_entire_file(rt.log_path(buf[:], rt.AUDIT_LOG), context.temp_allocator)
	if err != nil do return 0
	lines: for line in strings.split_lines(string(data), context.temp_allocator) {
		for p in parts do if !strings.contains(line, p) do continue lines
		n += 1
	}
	return
}
