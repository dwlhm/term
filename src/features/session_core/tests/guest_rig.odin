package feature_session_core_tests

// Processes of their own for the guest tests: scripts/stress/guest_probe.py
// connects to the core from its own pid, so the core sees a real process
// tree. Lines go in, answers come out (the script's header lists them).

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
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

// probe_stop ends the probe (and the one below it) and reaps it when it is
// this process's child (not a session's program, nor an orphan).
probe_stop :: proc(p: ^Probe) {
	os.close(p.in_w)
	if p.handle.pid != 0 do _, _ = os.process_wait(p.handle)
	os.close(p.out_r)
}

// probe_session_spawn: a CREATE body whose program is a probe on the FIFOs
// <dir>/<tag>.in and .out (made here), so the probe is that session's
// program and leads its POSIX session; confine adds CREATE's confinement.
probe_session_spawn :: proc(buf: []u8, sock, dir, tag: string, confine := proto.Create_Request{}) -> []u8 {
	for end in ([]string{"in", "out"}) {
		path := strings.clone_to_cstring(fmt.tprintf("%s/%s.%s", dir, tag, end), context.temp_allocator)
		posix.unlink(path)
		posix.mkfifo(path, {.IRUSR, .IWUSR})
	}
	cwd, _ := os.get_working_directory(context.temp_allocator)
	script := fmt.tprintf("exec /usr/bin/env python3 -I %s/scripts/stress/guest_probe.py %s <%s/%s.in >%s/%s.out", cwd, sock, dir, tag, dir, tag)
	spec := proto.Spawn_Msg{argc = 3, size = {cols = 80, rows = 24}, cwd = cwd}
	spec.argv[0], spec.argv[1], spec.argv[2] = "/bin/sh", "-c", script
	w := codec.wire_writer(buf)
	proto.enc_spawn(&w, &spec)
	if confine.confine do proto.enc_create_tail(&w, confine)
	return codec.wire_bytes_written(&w)
}

// probe_session_open: the probe a session started from probe_session_spawn
// (blocks until its program opened the FIFOs, which are unlinked then: the
// session dir must be empty when its core ends).
probe_session_open :: proc(dir, tag: string) -> (p: Probe, ok: bool) {
	defer probe_session_unlink(dir, tag)
	in_w, e1 := os.open(fmt.tprintf("%s/%s.in", dir, tag), os.O_WRONLY)
	if e1 != nil do return
	out_r, e2 := os.open(fmt.tprintf("%s/%s.out", dir, tag))
	if e2 != nil {
		os.close(in_w)
		return
	}
	p = {in_w = in_w, out_r = out_r}
	pid, got := strconv.parse_int(strings.trim_prefix(_probe_line(&p), "ready "))
	p.pid = i32(pid)
	return p, got && pid > 0
}

// probe_session_unlink removes the FIFOs probe_session_spawn made.
probe_session_unlink :: proc(dir, tag: string) {
	for end in ([]string{"in", "out"}) do posix.unlink(strings.clone_to_cstring(fmt.tprintf("%s/%s.%s", dir, tag, end), context.temp_allocator))
}

// probe_create sends a CREATE through probe p ("child " via the one below):
// the new session's id, or the FAIL's code.
probe_create :: proc(p: ^Probe, body: []u8, via := "") -> (id: u32, code: proto.Fail_Code) {
	hx := hex.encode(body, context.temp_allocator)
	answer := probe_ask(p, fmt.tprintf("%sraw %d %s", via, proto.MSG_CREATE, string(hx)))
	if strings.has_prefix(answer, "fail ") {
		n, _ := strconv.parse_int(strings.trim_prefix(answer, "fail "))
		return 0, proto.Fail_Code(n)
	}
	words := strings.fields(answer, context.temp_allocator)
	if len(words) != 3 || words[0] != "ok" do return 0, proto.Fail_Code(255)
	payload, decoded := hex.decode(transmute([]u8)words[2], context.temp_allocator)
	if !decoded do return 0, proto.Fail_Code(255)
	r := codec.wire_reader(payload)
	return codec.wr_u32(&r), {}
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
