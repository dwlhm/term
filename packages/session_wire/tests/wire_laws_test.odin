package session_wire_tests

// The laws of packages/session_wire (Term core Spec v0, tab session_wire):
// W3 a closed catalog, W4 bytes fixed per link version, W6 retired kinds
// stay retired.

import "core:encoding/hex"
import "core:fmt"
import "core:testing"
import proto ".."
import codec "../../ipc/codec"

// W3: every channel 0 kind is a request with exactly one final answer, or a
// notice; no kind is listed twice (the server answers any other kind FAIL).
@(test)
test_w3_catalog_is_closed :: proc(t: ^testing.T) {
	for catalog, name in ([?][]codec.Msg_Spec{proto.session_catalog[:], proto.history_catalog[:]}) {
		seen: [256]bool
		for spec in catalog {
			testing.expectf(t, !seen[spec.request], "catalog %d lists kind %d twice", name, spec.request)
			seen[spec.request] = true
			testing.expectf(t, spec.notice != (spec.answer != 0), "catalog %d kind %d: an answer or a notice, not both or neither", name, spec.request)
		}
	}
}

// W6: no retired kind is a request or an answer of the session catalog.
@(test)
test_w6_retired_kinds_stay_retired :: proc(t: ^testing.T) {
	for k in proto.RETIRED_KINDS {
		for spec in proto.session_catalog {
			testing.expectf(t, spec.request != k && spec.answer != k, "retired kind %d is back in the catalog", k)
		}
	}
}

// W4: the bytes of these messages are those of link FIXTURE_VERSION. A change
// to them without a SESSION_VERSION bump fails here; after a bump, record the
// new bytes (the failure prints them) with the new version.
@(private = "file")
FIXTURE_VERSION :: codec.Version{0, 24, 0}

@(private = "file")
Fixture :: struct {
	name: string,
	hex:  string,
}

@(private = "file")
FIXTURES := [?]Fixture{
	{"row", "070000000300000000921000000000000000000000ffffffff500018000000000000000000000000000000000000000003000000726576020000007368040000006d616b65040000002f746d700100000074030000006d736703000000626f7401080000006f70656e636f64650a0000007065726d697373696f6e01"},
	{"narrow", "000001ffffffff03000000000000000001000000020000000300000000000000050000000000000000000000030000000000000000010000000200000003000000000000000500000000000000000000000300000000000000000100000002000000030000000000000005000000000000000000000003000000000000000001000000020000000300000000000000050000000000000000000000030000000000000000010a0000007373683a6c6170746f7001"},
	{"act_keys", "0900000001030000000163000000044a0000000000650000000081"},
	{"act_result", "070000000b000000000000000d00000005000000"},
	{"theme", "01020304050607080900000001020302040603060904080c050a0f060c12070e1508101809121b0a141e0b16210c18240d1a270e1c2a0f1e2d"},
	{"attach", "07000000500018002003e001015f000000000000000000000000000000000000000000000000000000"},
	{"send", "070000006c730d"},
	{"snapshot", "0700000064000000ffffffffffffffff"},
	{"watch", "070000001cf40100000000000000"},
	{"create_confined", "000000000100000006000000636c617564650000000000000000500018000000000000000000000000000000000000000000000000000000000000000000000001ffffffff0300000000000000000100010000000000000000000300000000000000000100010000000000000000000300000000000000000100010000000000000000000300000000000000000100010000000000000000000300000000000000000106000000636c61756465"},
}

@(private = "file")
_encode :: proc(name: string, w: ^codec.Wire_Writer) {
	switch name {
	case "row":
		proto.enc_row(w, {id = 7, state = .Blocked, pid = 4242, cols = 80, rows = 24, exit_code = -1, name = "rev", process = "sh", command = "make", cwd = "/tmp", title = "t", status = "msg", app = "opencode", kind = "permission", controller = "bot", controller_pass = true, working = true})
	case "narrow":
		scratch: proto.Contract_Scratch
		ids := [?]u32{3, 5}
		proto.enc_narrow(w, {contract = proto.narrow_contract(true, true, false, ids[:], 0, true, &scratch), principal = "ssh:laptop", remote = true})
	case "act_keys":
		keys := [?]proto.Act_Key{{key = .Char, char = 'c', mods = {.Ctrl}}, {key = .F35}, {key = .ISO_Level5_Shift, mods = {.Shift, .Num_Lock}}}
		proto.enc_act_keys(w, 9, keys[:])
	case "act_result":
		proto.enc_act_result(w, {id = 7, input_gen = 11, finish_seq = 13, block_id = 5})
	case "theme":
		th: proto.Theme = {foreground = {1, 2, 3}, background = {4, 5, 6}, cursor = {7, 8, 9}}
		for &c, i in th.palette do c = {u8(i), u8(i * 2), u8(i * 3)}
		proto.enc_theme(w, th)
	case "attach":
		proto.enc_attach(w, {id = 7, size = {cols = 80, rows = 24, xpixel = 800, ypixel = 480}, observe = true, caps = 0x5f})
	case "send":
		proto.enc_send_req(w, {id = 7, bytes = transmute([]u8)string("ls\r")})
	case "watch":
		proto.enc_watch_req(w, {id = 7, events = {.Exit, .Blocked, .Idle}, timeout_ms = 500})
	case "snapshot":
		proto.enc_snapshot_req(w, {id = 7, history = 100, since = -1})
	case "create_confined":
		spec := proto.Spawn_Msg{argc = 1, size = {cols = 80, rows = 24}}
		spec.argv[0] = "claude"
		proto.enc_spawn(w, &spec)
		scratch: proto.Contract_Scratch
		proto.enc_create_tail(w, {confine = true, contract = proto.narrow_contract(true, true, true, nil, 0, false, &scratch), principal = "claude"})
	}
}

@(test)
test_w4_bytes_are_fixed_per_version :: proc(t: ^testing.T) {
	if !testing.expectf(t, proto.SESSION_VERSION == FIXTURE_VERSION, "SESSION_VERSION is %v, the fixtures are %v: record them anew", proto.SESSION_VERSION, FIXTURE_VERSION) do return
	for f in FIXTURES {
		buf: [4096]u8
		w := codec.wire_writer(buf[:])
		_encode(f.name, &w)
		got := string(hex.encode(codec.wire_bytes_written(&w), context.temp_allocator))
		testing.expectf(t, got == f.hex, "%s changed without a version bump:\n%s", f.name, fmt.tprintf("{{%q, %q}},", f.name, got))
	}
}
