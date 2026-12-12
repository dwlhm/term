package ipc

// HELLO on every link (spec 7.10): u32 version · u8 role · u64 caps · str
// build, no req. The connecting side sends it first; the other side answers
// with its own. Before 1.0 major and minor must match; from 1.0, major only.

import "core:fmt"
import codec "codec"

// HELLO_MAX: the bound of a HELLO payload (a build id is a few dozen bytes).
HELLO_MAX :: 256

// SERVER_HELLO_MS: how long a server waits for a new peer's HELLO (Server_Opts.hello_ms 0).
SERVER_HELLO_MS :: 2000

// Hello_Info: a decoded HELLO.
Hello_Info :: struct {
	version: codec.Version,
	role:    u8,
	caps:    u64,
	build:   string,
}

// version_u32: v as HELLO carries it (major<<16 | minor<<8 | patch).
version_u32 :: proc(v: codec.Version) -> u32 { return u32(v.major) << 16 | u32(v.minor) << 8 | u32(v.patch) }

// version_of: a HELLO version number as a Version.
version_of :: proc(n: u32) -> codec.Version { return {u8(n >> 16), u8(n >> 8), u8(n)} }

// version_match: whether two ends may talk (before 1.0 major and minor, from 1.0 major).
version_match :: proc(a, b: codec.Version) -> bool {
	return a.major == b.major && (a.major != 0 || a.minor == b.minor)
}

// version_reason: "<proto>: client X.Y.Z, server X.Y.Z".
version_reason :: proc(name: string, client, server: codec.Version) -> string {
	return fmt.tprintf("%s: client %d.%d.%d, server %d.%d.%d", name, client.major, client.minor, client.patch, server.major, server.minor, server.patch)
}

// hello_encode encodes our HELLO; build is the executable's build id.
hello_encode :: proc(buf: []u8, v: codec.Version, role: u8) -> []u8 {
	bb: [64]u8
	w := codec.wire_writer(buf)
	codec.ww_u32(&w, version_u32(v))
	codec.ww_u8(&w, role)
	codec.ww_u64(&w, 0)
	codec.ww_str(&w, _build_id(bb[:]))
	return codec.wire_bytes_written(&w)
}

// hello_decode: a HELLO payload; ok = it decoded whole.
hello_decode :: proc(payload: []u8) -> (h: Hello_Info, ok: bool) {
	r := codec.wire_reader(payload)
	h.version = version_of(codec.wr_u32(&r))
	h.role = codec.wr_u8(&r)
	h.caps = codec.wr_u64(&r)
	h.build = codec.wr_str(&r)
	return h, codec.wr_done(&r)
}
