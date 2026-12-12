package feature_session_core

// State-sync attaches (spec 1): instead of PTY bytes the viewer gets frames of
// the core's screen, length-prefixed on the attach channel's DATA, and sends
// back acknowledgements and semantic input. A frame goes out once the screen
// changed since the last one and the viewer is not too far behind (D3).

import "core:fmt"
import ss "../../../packages/state_sync"
import wire "../../../packages/state_sync/wire"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

// CORE_SYNC_CAPS: what this core can serve on a state-sync attach today
// (surfaces and history go to every state-sync attach; granting them says so).
CORE_SYNC_CAPS :: ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm, .Surfaces, .History}

// core_sync_grant: the caps an ATTACH asking for want gets: state sync, or
// else a read-only raw stream of the program's bytes (Q4); empty = neither
// was asked for, and the attach is refused. Image_Shm (pixels as fds) only
// for a connection that takes fds: a Viewer's (session_open); one handed to
// an adapter or carried over a pipe (term transport stdio) gets pixels in
// frames.
core_sync_grant :: proc(want: u64, takes_fds: bool) -> ss.Caps {
	asked := transmute(ss.Caps)want
	if !takes_fds do asked -= {.Image_Shm}
	if .State_Sync in asked do return asked & CORE_SYNC_CAPS
	if .Raw_Stream in asked do return {.Raw_Stream}
	return {}
}

// core_sync_model_problem: why a viewer asking for want cannot have state
// sync in model version model ("" = it can, or it asks for no state sync).
core_sync_model_problem :: proc(want: u64, model: u32) -> string {
	if .State_Sync not_in transmute(ss.Caps)want do return ""
	theirs := ss.model_unpack(model)
	if ss.model_compatible(theirs, ss.MODEL_VERSION) do return ""
	ours := ss.MODEL_VERSION
	return fmt.tprintf("state sync model: client %d.%d.%d, core %d.%d.%d", theirs.major, theirs.minor, theirs.patch, ours.major, ours.minor, ours.patch)
}

// core_sync_flush checks every attach's grant, sends the pixels its viewer
// waits for, then the frames the engine makes for the screens that moved on.
core_sync_flush :: proc(c: ^Core) {
	for &s in c.sessions {
		if !s.used do continue
		for &a in s.attaches {
			if !a.used || !core_attach_recheck(c, &s, &a) do continue
			if ea := core_attach_engine(c, &a); ea != nil && ea.sync != nil do _pixels_send(c, &s, &a, ea.sync)
		}
	}
	hl.engine_frames(&c.engine)
	core_engine_flush(c)
}

// core_sync_input handles what a state-sync viewer sends on its attach
// channel; false = not a state-sync message.
core_sync_input :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, f: ipc.Stream_Input) -> bool {
	input: hl.Attach_Input
	switch f.kind {
	case proto.MSG_V_FRAME_ACK:
		seq, ok := wire.decode_ack(f.body)
		if !ok do return true
		input = hl.Frame_Ack{seq}
	case proto.MSG_V_HISTORY_REQ:
		r := codec.wire_reader(f.body)
		from, to := codec.wr_i64(&r), codec.wr_i64(&r)
		if !codec.wr_done(&r) do return true
		input = hl.History_Want{from, to}
	case proto.MSG_V_IMAGE_REQ:
		if ea := core_attach_engine(c, a); ea != nil && ea.sync != nil do _pixels_want(a, f.body)
		return true
	case proto.MSG_V_EVENT:
		in_, grid, ok := wire.decode_input(f.body)
		if !ok do return true
		_, resize := in_.(ss.Resize_Input)
		if !core_attach_allows(c, s, a, .Act) || (resize && !core_attach_allows(c, s, a, .Shape)) do return true
		input = hl.Viewer_Input{in_, grid}
	case:
		return false
	}
	core_engine_input_room(c, s.id)
	hl.engine_attach_input(&c.engine, a.id, input, c.clock.mono_ns)
	core_engine_flush(c)
	return true
}
