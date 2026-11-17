package state_sync

// Capabilities and versions (D13, D17), grants (D15, D21), semantic input
// (D7) and the errors every operation of the model returns.

import ie "../../src/core/terminal/input_encode"

Error :: enum u8 {
	None,
	Not_Implemented,
	Unknown_Seq,   // an ack for a frame that was never sent
	Stale_Frame,   // base_seq is not the state the mirror holds
	Bad_Range,     // a history range outside the grid
	Unsupported,   // the program did not ask for this input, or the grant forbids it
	Bad_Budget,    // a budget text that is not "<n>KB" or "<n>MB"
	Bad_Input,     // raw input that is not UTF-8 outside escape sequences, or over INPUT_MAX_BYTES (SS26)
}

// INPUT_MAX_BYTES: the most one input (raw bytes, a paste) may carry.
INPUT_MAX_BYTES :: 1 << 20

// Image_Shm: image pixels may come as read-only shared memory fds (a local
// client whose IPC connection takes fds); otherwise it asks for IMAGE_DATA.
Cap :: enum u8 { State_Sync, Semantic_Input, Images, Surfaces, History, Raw_Stream, Image_Shm }
Caps :: bit_set[Cap; u64] // ATTACH carries want_caps; the core answers with want & offered

Model_Version :: struct { major, minor, patch: u8 }

MODEL_VERSION :: Model_Version{0, 1, 0}

// model_pack / model_unpack: the version as a u32 (major << 16 | minor << 8 | patch), as on the wire.
model_pack :: proc(v: Model_Version) -> u32 { return u32(v.major) << 16 | u32(v.minor) << 8 | u32(v.patch) }
model_unpack :: proc(n: u32) -> Model_Version { return {u8(n >> 16), u8(n >> 8), u8(n)} }

// model_compatible: before 1.0 major and minor must match (unstable); from 1.0
// on a minor only adds kinds and tail fields, so the major decides.
model_compatible :: proc(a, b: Model_Version) -> bool {
	if a.major != b.major do return false
	return a.major > 0 || a.minor == b.minor
}

Mode :: enum u8 { Observe, Control }

// Grant: what a transport let one client do (D21). Only the built-in local
// transport sets local, which alone allows SHUTDOWN and closing sessions of
// other principals; no ticket can carry it.
Grant :: struct {
	mode:         Mode,
	create:       bool,  // may CREATE sessions, which its principal then owns
	all_sessions: bool,  // scope: every session of the owner
	sessions:     []u32, // scope when not all_sessions
	expires_unix: i64,   // 0 = never
	local:        bool,
}

// GRANT_LOCAL: what the built-in local transport gives a client of the same uid.
GRANT_LOCAL :: Grant{mode = .Control, create = true, all_sessions = true, local = true}

// grant_within: inner allows nothing outer does not (a client may only
// narrow its own grant, never widen it).
grant_within :: proc(inner, outer: Grant) -> bool {
	if inner.local && !outer.local do return false
	if inner.mode == .Control && outer.mode != .Control do return false
	if inner.create && !(outer.create || outer.local) do return false
	if outer.expires_unix != 0 && (inner.expires_unix == 0 || inner.expires_unix > outer.expires_unix) do return false
	if outer.local || outer.all_sessions do return true
	if inner.all_sessions do return false
	for id in inner.sessions do if !_grant_covers(outer, id) do return false
	return true
}

// Manage: see and manage the clients themselves (term client ls/kick/detach),
// on the local transport only (D21).
Action :: enum u8 { Read, Input, Resize, Lease, Create, Kill, Shutdown, Manage }

// grant_allows decides one action on one session; owned = the session was
// created by this client's principal.
grant_allows :: proc(g: Grant, action: Action, session: u32, owned: bool, now_unix: i64) -> (bool, Error) {
	if g.expires_unix != 0 && now_unix >= g.expires_unix do return false, .None
	switch action {
	case .Shutdown, .Manage:
		return g.local, .None
	case .Create:
		return g.local || g.create, .None
	case .Read:
		return _grant_covers(g, session), .None
	case .Input, .Resize, .Lease:
		return g.mode == .Control && _grant_covers(g, session), .None
	case .Kill:
		return g.mode == .Control && _grant_covers(g, session) && (owned || g.local), .None
	}
	return false, .None
}

@(private = "file")
_grant_covers :: proc(g: Grant, session: u32) -> bool {
	if g.local || g.all_sessions do return true
	for id in g.sessions do if id == session do return true
	return false
}

Wheel_Input  :: struct { steps: i16, col, row, px, py: int, mods: ie.Mods } // steps > 0 = up
Paste_Input  :: struct { text: string }
Focus_Input  :: struct { focused: bool }
Resize_Input :: struct { cols, rows, xpixel, ypixel: u16 }
Raw_Input    :: struct { bytes: []u8 } // agents and VT adapters; sanitized by the core (D7)

// Surface_Input: the viewer acting on an OSC 8400 surface (D9). The core
// applies it to its own surface and tells the program (OSC 8400;9/6/8).
Surface_Op    :: enum u8 { Resize, Close, Focus }
Surface_Input :: struct { op: Surface_Op, id: Grid_Id, cols, rows: u16 }

// Input: what a client sends; the core encodes it for the program's modes.
Input :: union {
	ie.Key_Event,
	ie.Mouse_Event,
	Wheel_Input,
	Paste_Input,
	Focus_Input,
	Resize_Input,
	Raw_Input,
	Surface_Input,
}
