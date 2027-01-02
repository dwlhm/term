package feature_holder_tests

// Test fixture: holder_run in a thread on a unique socket, plus a minimal
// core: an ipc.Link dialled with proto.holder() that logs every frame in
// arrival order.

import "core:fmt"
import "core:os"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import holder ".."
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"
import wait "../../../../packages/wait"

Fixture :: struct {
	dir:      string,
	dir_buf:  [64]u8,
	path:     string,
	path_buf: [80]u8,
	th:       ^thread.Thread,
	code:     int,
	finished: bool, // atomic
}

Rec :: struct {
	kind:    u8,
	channel: u32,
	data:    []u8,
}

Client :: struct {
	set:    wait.Poll_Set,
	link:   ipc.Link,
	log:    [dynamic]Rec,
	closed: bool,
	bytes:  int, // OUTPUT bytes received
	by_ch:  [8]int, // OUTPUT bytes per channel (< 8)
	max_f:  int, // largest OUTPUT payload
	keep:   bool, // false: OUTPUT is counted, not logged
}

@(private = "file")
_fixture_seq: int

// SHELL_STATE_ENV: variables a spawned shell inherits from whatever shell
// runs the tests and that change how bash starts or prompts (an exported
// PROMPT_COMMAND from /etc/bash.bashrc, a user's ENV or BASH_ENV, exported
// shell options). A test that needs one passes it in client_spawn's env.
SHELL_STATE_ENV :: [?]string{"PROMPT_COMMAND", "ENV", "BASH_ENV", "SHELLOPTS", "BASHOPTS", "POSIXLY_CORRECT"}

fixture_start :: proc() -> ^Fixture {
	os.set_env("TERM_HOLDER_NO_CORE", "1")
	os.set_env("TERM_HOLDER_GRACE_MS", "1500")
	for name in SHELL_STATE_ENV do os.unset_env(name)
	f := new(Fixture)
	_fixture_seq += 1
	// The socket's dir must be private to us (0700, not a symlink): /tmp is
	// neither, so each holder gets its own dir under its real path.
	real: [256]u8
	base := string(posix.realpath("/tmp", raw_data(real[:])))
	f.dir = fmt.bprintf(f.dir_buf[:], "%s/th-%d-%d", base, posix.getpid(), _fixture_seq)
	posix.mkdir(fmt.ctprintf("%s", f.dir), posix.S_IRWXU)
	f.path = fmt.bprintf(f.path_buf[:], "%s/h.sock", f.dir)
	f.th = thread.create_and_start_with_poly_data(f, proc(f: ^Fixture) {
		f.code = holder.holder_run(f.path)
		sync.atomic_store(&f.finished, true)
	})
	for _ in 0..<200 {
		if ipc.endpoint_alive({f.dir, "h.sock"}) do break
		time.sleep(5 * time.Millisecond)
	}
	return f
}

fixture_running :: proc(f: ^Fixture) -> bool { return !sync.atomic_load(&f.finished) }

// fixture_stop shuts the holder down (if still running) and joins it.
fixture_stop :: proc(f: ^Fixture) -> int {
	if fixture_running(f) {
		if c := client_connect(f.path); c != nil {
			client_goodbye(c, .Shutdown)
			client_wait_kind(c, proto.MSG_BYE, 0, 6000)
			client_close(c)
		}
	}
	thread.join(f.th)
	thread.destroy(f.th)
	code := f.code
	posix.rmdir(fmt.ctprintf("%s", f.dir)) // the holder unlinked its socket
	free(f)
	return code
}

client_connect :: proc(path: string) -> ^Client {
	c := new(Client)
	c.keep = true
	slash := len(path) - 1
	for slash > 0 && path[slash] != '/' do slash -= 1
	at := ipc.Endpoint{path[:slash], path[slash + 1:]}
	if wait.init(&c.set, 8) != .None || ipc.link_dial(&c.link, at, proto.holder(), u8(proto.Stream_Role.Core), &c.set, {backlog = 2 << 20}).kind != .None {
		client_close(c)
		return nil
	}
	return c
}

client_close :: proc(c: ^Client) {
	for r in c.log do delete(r.data)
	delete(c.log)
	ipc.link_close(&c.link)
	wait.destroy(&c.set)
	free(c)
}

// client_send queues one frame and waits (≤ 1 s) until the link wrote it.
client_send :: proc(c: ^Client, kind: u8, channel: u32, payload: []u8 = nil) {
	ipc.link_send(&c.link, kind, channel, payload)
	for _ in 0..<1000 {
		if ipc.link_backlog(&c.link) == 0 || c.closed do return
		wait.wait(&c.set, time.tick_now()._nsec + 1_000_000)
	}
}

// client_pump waits up to timeout_ms for input and logs every frame.
client_pump :: proc(c: ^Client, timeout_ms: int) {
	if c.closed do return
	wait.wait(&c.set, time.tick_now()._nsec + i64(timeout_ms) * 1_000_000)
	for ev in ipc.link_next(&c.link) {
		#partial switch e in ev {
		case ipc.Link_Down: c.closed = true
		case ipc.Link_Frame:
			if e.kind == proto.MSG_OUTPUT {
				c.bytes += len(e.body)
				if e.channel < len(c.by_ch) do c.by_ch[e.channel] += len(e.body)
				c.max_f = max(c.max_f, len(e.body))
			}
			if e.kind == proto.MSG_OUTPUT && !c.keep do continue
			append(&c.log, Rec{e.kind, e.channel, clone(e.body)})
		}
	}
}

@(private = "file")
clone :: proc(b: []u8) -> []u8 {
	out := make([]u8, len(b))
	copy(out, b)
	return out
}

client_find :: proc(c: ^Client, kind: u8, channel: u32) -> int {
	for r, i in c.log do if r.kind == kind && r.channel == channel do return i
	return -1
}

// client_wait_kind pumps until a frame of kind/channel arrives; its log index or -1.
client_wait_kind :: proc(c: ^Client, kind: u8, channel: u32, timeout_ms: int) -> int {
	deadline := time.tick_now()._nsec + i64(timeout_ms) * 1_000_000
	for {
		if i := client_find(c, kind, channel); i >= 0 do return i
		left := (deadline - time.tick_now()._nsec) / 1_000_000
		if left <= 0 || c.closed do return -1
		client_pump(c, int(min(left, 50)))
	}
}

// client_output concatenates the OUTPUT of channel logged before index `before`.
client_output :: proc(c: ^Client, channel: u32, before := max(int)) -> string {
	out := make([dynamic]u8, context.temp_allocator)
	for r, i in c.log {
		if i >= before do break
		if r.kind == proto.MSG_OUTPUT && r.channel == channel do append(&out, ..r.data)
	}
	return string(out[:])
}

client_wait_output :: proc(c: ^Client, channel: u32, want: string, timeout_ms: int) -> bool {
	deadline := time.tick_now()._nsec + i64(timeout_ms) * 1_000_000
	for time.tick_now()._nsec < deadline && !c.closed {
		if contains(client_output(c, channel), want) do return true
		client_pump(c, 50)
	}
	return contains(client_output(c, channel), want)
}

contains :: proc(s, sub: string) -> bool {
	for i := 0; i + len(sub) <= len(s); i += 1 do if s[i:i + len(sub)] == sub do return true
	return false
}

client_spawn :: proc(c: ^Client, id: u32, argv: []string, cols: u16 = 80, rows: u16 = 24, env: []string = nil) {
	m: proto.Spawn_Msg
	for a, i in argv do m.argv[i] = a
	m.argc = len(argv)
	for e, i in env do m.env[i] = e
	m.envc = len(env)
	m.cols, m.rows = cols, rows
	buf: [4096]u8
	w := codec.wire_writer(buf[:])
	proto.enc_spawn(&w, &m)
	client_send(c, proto.MSG_SPAWN, id, codec.wire_bytes_written(&w))
}

client_signal :: proc(c: ^Client, id: u32, sig: posix.Signal) {
	b: [4]u8
	w := codec.wire_writer(b[:])
	codec.ww_i32(&w, i32(sig))
	client_send(c, proto.MSG_SIGNAL, id, b[:])
}

client_goodbye :: proc(c: ^Client, g: proto.Goodbye) {
	b := [1]u8{u8(g)}
	client_send(c, proto.MSG_GOODBYE, 0, b[:])
}

rec_u32 :: proc(r: Rec) -> u32 {
	rd := codec.wire_reader(r.data)
	return codec.wr_u32(&rd)
}
