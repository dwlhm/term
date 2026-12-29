package headless

// Attaches: a client that shows a session. A state-sync attach gets frames
// of the screen (state_sync), each once the screen moved on and the viewer
// is not too far behind, and sends back acks, history requests and its
// input; a raw-stream attach gets the program's bytes, read-only. The
// attach that is not observing and was active last leads: the session takes
// its size, and the program sees its theme.
//
// The engine keeps what an attach means for the session; the embedder keeps
// the connection it lives on, checks its grant before each use, and sends
// what comes out: Frame and Raw on the attach's stream, Resize_Req to the
// PTY holder.

import "base:runtime"
import terminal "../vt"
import grid "../vt/grid"
import vt_ext "../vt/extension"
import pal "../vt/palette"
import ss "../state_sync"
import ssb "../state_sync/build"
import wire "../state_sync/wire"
import proto "../session_wire"

// ATTACH_MAX: the attaches one session takes at once.
ATTACH_MAX :: 8

// ATTACH_EVENTS_MAX / ATTACH_EVENTS_BYTES_MAX: per-attach event queue bounds
// so a viewer that stops taking frames cannot grow memory without limit (H5).
// Events turned away are counted in events_dropped and delivered as one
// Dropped_Event on the next frame (V7).
ATTACH_EVENTS_MAX       :: terminal.TERMINAL_OUTBOX_MAX
ATTACH_EVENTS_BYTES_MAX :: 2 << 20

// Attach_Id: an attach, never NO_ATTACH, never handed out twice by one engine.
Attach_Id :: distinct u32

NO_ATTACH :: Attach_Id(0)

Attach :: struct {
	id:             Attach_Id, // NO_ATTACH = a free slot
	from:           Client_Id,
	observe:        bool, // reads only: never leads, never types
	sync:           ^ss.Attach_Sync, // nil = a raw-stream attach
	size:           proto.Size_Msg, // what it shows the session at
	active_ns:      i64, // when it last typed, resized or focused
	theme:          Maybe(pal.Palette), // the colours it draws (nil = none told)
	events:         [dynamic]ss.Event, // for its next frame; strings owned here
	events_bytes:   int, // payload bytes held in events
	events_dropped: u32, // events turned away since the last frame
	frame_gen:      u64, // the screen generation its last frame showed
}

Attach_Spec :: struct {
	from:    Client_Id,
	observe: bool,
	caps:    ss.Caps, // granted; no State_Sync = a raw stream
	budget:  ss.History_Budget, // 0 max = the default
	size:    proto.Size_Msg,
}

// What an attach sends besides its frames' acks.
Frame_Ack     :: struct { seq: ss.Seq }
History_Want  :: struct { from, to: ss.Line }
Viewer_Input  :: struct { input: ss.Input, grid: ss.Grid_Id }
Viewer_Size   :: distinct proto.Size_Msg
Viewer_Theme  :: distinct pal.Palette
Viewer_Takeover :: struct {}

Attach_Input :: union #no_nil { Frame_Ack, History_Want, Viewer_Input, Viewer_Size, Viewer_Theme, Viewer_Takeover }

// Frame: one encoded state-sync frame (length-prefixed) for an attach.
Frame :: struct {
	attach:  Attach_Id,
	session: u32,
	bytes:   []u8,
}

// Raw: the program's bytes for a raw-stream attach.
Raw :: struct {
	attach:  Attach_Id,
	session: u32,
	bytes:   []u8,
}

// Resize_Req: the session's PTY takes this size (the holder is told before
// any report of it reaches the program).
Resize_Req :: struct {
	session: u32,
	size:    proto.Size_Msg,
}

// engine_attach adds an attach to session; NO_ATTACH = no such session, or
// ATTACH_MAX are attached. Its first frame (a new epoch) comes with the next
// engine_frames.
engine_attach :: proc(e: ^Engine, session: u32, spec: Attach_Spec, now: i64) -> Attach_Id {
	s := engine_session(e, session)
	if s == nil do return NO_ATTACH
	for &a in s.attaches {
		if a.id != NO_ATTACH do continue
		_begin(e)
		e.now = now
		e.last_attach += 1
		a = {id = e.last_attach, from = spec.from, observe = spec.observe, size = spec.size, active_ns = now}
		if .State_Sync in spec.caps {
			budget := spec.budget
			if budget.max == 0 do budget = {ss.DEFAULT_HISTORY_MIN, ss.DEFAULT_HISTORY_MAX}
			budget.min = min(budget.min, budget.max)
			a.sync = new(ss.Attach_Sync, e.allocator)
			_ = ss.sync_init(a.sync, spec.caps, budget, e.allocator)
			a.events = make([dynamic]ss.Event, e.allocator)
		}
		_apply_leader(e, s)
		return a.id
	}
	return NO_ATTACH
}

// engine_detach ends an attach; the leader may change.
engine_detach :: proc(e: ^Engine, id: Attach_Id) {
	s, a := engine_attach_of(e, id)
	if a == nil do return
	_begin(e)
	_attach_free(e, a)
	_apply_leader(e, s)
}

// engine_attach_of: an attach and its session (nil = no such attach).
engine_attach_of :: proc(e: ^Engine, id: Attach_Id) -> (^Session, ^Attach) {
	if id == NO_ATTACH do return nil, nil
	for s in e.sessions do if s != nil {
		for &a in s.attaches do if a.id == id do return s, &a
	}
	return nil, nil
}

// engine_attach_input takes what an attach sent at now. The embedder checked
// its grant (Act to type or take over, Shape to resize).
engine_attach_input :: proc(e: ^Engine, id: Attach_Id, input: Attach_Input, now: i64) {
	s, a := engine_attach_of(e, id)
	if a == nil do return
	_begin(e)
	e.now = now
	switch x in input {
	case Frame_Ack:
		if a.sync != nil do _ = ss.sync_ack(a.sync, x.seq)
	case History_Want:
		if a.sync != nil do _ = ss.sync_request_history(a.sync, x.from, x.to)
	case Viewer_Input:
		if a.sync != nil && !a.observe do _viewer_input(e, s, a, x)
	case Viewer_Size:
		if x.cols == 0 || x.rows == 0 do return
		a.size = proto.Size_Msg(x)
		_touch(e, s, a)
	case Viewer_Theme:
		// Any attach may say what it draws; only the leader's reaches the
		// program, and telling it is not activity (it does not lead).
		a.theme = pal.Palette(x)
		_apply_theme(e, s, _leader(s))
	case Viewer_Takeover:
		if !a.observe && _notice(e, lease_takeover(s)) do append(&e.out, Session_Changed{s.term.session_id})
	}
}

// engine_frames encodes a frame for every state-sync attach whose screen
// moved on (or owes history, or starts a new epoch) and that may take one.
// The embedder checks each attach's grant first.
engine_frames :: proc(e: ^Engine) {
	_begin(e)
	for s in e.sessions do if s != nil {
		for &a in s.attaches do if a.id != NO_ATTACH && a.sync != nil {
			if a.frame_gen == s.gen && !a.sync.full && !ss.sync_history_due(a.sync) && len(a.events) == 0 && a.events_dropped == 0 do continue
			if may, _ := ss.sync_may_send(a.sync); may do _frame(e, s, &a)
		}
	}
}

// engine_frame_lost: the attach's stream dropped its backlog (a frame did
// not fit): its next frame starts a new epoch.
engine_frame_lost :: proc(e: ^Engine, id: Attach_Id) {
	if _, a := engine_attach_of(e, id); a != nil && a.sync != nil do _ = ss.sync_lost(a.sync)
}

// engine_repaint: session id's screen changed without frames (a tail
// replayed): every state-sync attach starts a new epoch.
engine_repaint :: proc(e: ^Engine, id: u32) {
	s := engine_session(e, id)
	if s == nil do return
	for &a in s.attaches do if a.id != NO_ATTACH && a.sync != nil do _ = ss.sync_new_epoch(a.sync)
}

// _client_resize: a resize a client asked for always shows (the cells'
// pixels may have changed even when their count did not).
@(private)
_client_resize :: proc(e: ^Engine, s: ^Session, size: proto.Size_Msg) {
	if !_resize(e, s, size) do s.gen += 1
}

// engine_drop_events forgets what the program sent besides screen state:
// output replayed into the model is no news for any viewer.
engine_drop_events :: proc(e: ^Engine, id: u32) {
	s := engine_session(e, id)
	if s == nil do return
	events := make([dynamic]terminal.Terminal_Event, context.temp_allocator)
	terminal.terminal_take_events(&s.term, &events)
	for ev in events do terminal.terminal_event_free(&s.term, ev)
}

// attach_leader: the attach session s takes its size and theme from (nil =
// none: every attach observes, or none is attached).
attach_leader :: proc(s: ^Session) -> ^Attach {
	return _leader(s)
}

// attach_shown: a non-observing attach shows s (a window leads its size).
attach_shown :: proc(s: ^Session) -> bool {
	for a in s.attaches do if a.id != NO_ATTACH && !a.observe do return true
	return false
}

@(private = "file")
_leader :: proc(s: ^Session) -> ^Attach {
	leader: ^Attach
	for &a in s.attaches {
		if a.id != NO_ATTACH && !a.observe && (leader == nil || a.active_ns > leader.active_ns) do leader = &a
	}
	return leader
}

// _touch: typing, resizing or focusing makes an attach the size leader.
@(private = "file")
_touch :: proc(e: ^Engine, s: ^Session, a: ^Attach) {
	if a.observe do return
	a.active_ns = e.now
	_apply_leader(e, s)
}

@(private = "file")
_apply_leader :: proc(e: ^Engine, s: ^Session) {
	leader := _leader(s)
	_apply_theme(e, s, leader)
	if leader == nil || leader.size.cols == 0 || leader.size.rows == 0 || leader.size == s.size do return
	_ = _resize(e, s, leader.size)
}

// _resize sizes s's model and PTY; pixels alone change too (a font size,
// another display): the model answers size and kitty queries with them.
@(private = "file")
_resize :: proc(e: ^Engine, s: ^Session, size: proto.Size_Msg) -> (reflow: bool) {
	reflow = int(size.cols) != s.term.cols || int(size.rows) != s.term.rows
	s.size = size
	report := model_resize(s, int(size.cols), int(size.rows), int(size.xpixel), int(size.ypixel))
	if !session_exited(s) do append(&e.out, Resize_Req{session = s.term.session_id, size = size})
	if report do model_report_resize(s)
	_replies(e, s) // an in-band resize report (?2048), after the holder was told
	if !reflow do return
	s.gen += 1 // the screen reflowed
	_ = terminal.terminal_consume_damage(&s.term)
	return
}

// _apply_theme gives s's model the theme its program sees: the leader's,
// else pal.PALETTE_DEFAULT. A changed theme can answer a program that
// subscribed to mode 2031.
@(private = "file")
_apply_theme :: proc(e: ^Engine, s: ^Session, leader: ^Attach) {
	theme := pal.PALETTE_DEFAULT
	if leader != nil do theme = leader.theme.? or_else theme
	if terminal.terminal_set_theme(&s.term, theme) do _replies(e, s)
}

// _replies sends what s's model queued for its program outside a feed.
@(private)
_replies :: proc(e: ^Engine, s: ^Session) {
	buf: [REPLY_CHUNK]u8
	for {
		n := terminal.terminal_drain_response(&s.term, buf[:])
		if n <= 0 do break
		if !session_exited(s) && !s.replaying do _to_pty(e, s.term.session_id, buf[:n])
	}
}

@(private = "file")
_viewer_input :: proc(e: ^Engine, s: ^Session, a: ^Attach, v: Viewer_Input) {
	#partial switch x in v.input {
	case ss.Resize_Input:
		if x.cols == 0 || x.rows == 0 do return
		a.size = {cols = x.cols, rows = x.rows, xpixel = x.xpixel, ypixel = x.ypixel}
		_touch(e, s, a)
		return
	case ss.Surface_Input:
		_surface(e, s, a, x)
		return
	case ss.Clear_History_Input:
		if v.grid == ss.ROOT_GRID {
			terminal.terminal_clear_history(&s.term)
		} else if g, _, _ := terminal.terminal_surface_parts(&s.term, u16(v.grid)); g != nil {
			grid.grid_clear_history(g)
		}
		s.gen += 1
		return
	case ss.Focus_Input:
		_touch(e, s, a)
		clear(&e.input)
		if input_for(&s.term, v.grid, v.input, &e.input) == .None do _program_input(e, s, e.input[:])
		return
	}
	clear(&e.input)
	if input_for(&s.term, v.grid, v.input, &e.input) != .None || len(e.input) == 0 do return
	_touch(e, s, a)
	s.input_gen = s.gen
	held, notice := lease_human_input(s, e.input[:])
	_notice(e, notice)
	if !held do _program_input(e, s, e.input[:])
}

// _program_input: bytes a person's viewer sends the program (none once it
// ended).
@(private = "file")
_program_input :: proc(e: ^Engine, s: ^Session, bytes: []u8) {
	// A person's keys that do not fit are not sent: their viewer gets no
	// answer to carry a refusal, and a stuck program shows on its screen.
	if !session_exited(s) && input_fits(s, len(bytes)) do _to_pty(e, s.term.session_id, bytes)
}

// _surface applies a viewer's surface action to the model and tells the
// program (OSC 8400;9 resize, ;6 closed, ;8 focus). Only the size leader
// resizes (EC-10).
@(private = "file")
_surface :: proc(e: ^Engine, s: ^Session, a: ^Attach, x: ss.Surface_Input) {
	switch x.op {
	case .Resize:
		if leader := _leader(s); leader != nil && leader != a do return
		cols, rows := max(1, int(x.cols)), max(1, int(x.rows))
		if x.id == ss.ROOT_GRID {
			if model_root_differs(s, cols, rows, 0, 0) do _ = _resize(e, s, {cols = u16(cols), rows = u16(rows)})
		} else {
			_ = model_resize_surface(s, u16(x.id), cols, rows, x.width_px, x.height_px, x.scale_pct)
		}
	case .Close: model_close_surface(s, u16(x.id))
	case .Focus: model_focus_surface(s, u16(x.id))
	}
	s.gen += 1 // the surfaces changed: the next frames tell every viewer
}

@(private = "file")
_frame :: proc(e: ^Engine, s: ^Session, a: ^Attach) {
	pushed_dropped := false
	if a.events_dropped > 0 {
		append(&a.events, ss.Dropped_Event{count = a.events_dropped})
		pushed_dropped = true
	}
	f: ss.Frame
	if ssb.frame_build(&s.term, a.sync, &f, _out_allocator(e), a.events[:]) != .None {
		if pushed_dropped do pop(&a.events)
		return
	}
	out := make([dynamic]u8, _out_allocator(e))
	at := wire.begin_message(&out)
	wire.encode_frame(&f, &out)
	wire.end_message(&out, at)
	_free_events(a) // the frame carries them; a dropped backlog loses them with it
	a.frame_gen = s.gen
	append(&e.out, Frame{attach = a.id, session = s.term.session_id, bytes = out[:]})
}

// _attach_events gives every state-sync attach of s a bounded copy of what
// the program sent besides screen state (OSC 9/777 notifications, OSC 52).
@(private)
_attach_events :: proc(e: ^Engine, s: ^Session) {
	if !terminal.terminal_has_events(&s.term) do return
	events := make([dynamic]terminal.Terminal_Event, context.temp_allocator)
	terminal.terminal_take_events(&s.term, &events)
	for ev in events {
		for &a in s.attaches do if a.id != NO_ATTACH && a.sync != nil do _attach_push_event(&a, ev, e.allocator)
		terminal.terminal_event_free(&s.term, ev)
	}
}

@(private = "file")
_attach_push_event :: proc(a: ^Attach, ev: terminal.Terminal_Event, allocator: runtime.Allocator) {
	if d, is_drop := ev.(terminal.Effects_Dropped); is_drop {
		_add_dropped(&a.events_dropped, d.count)
		return
	}
	ev_bytes := _terminal_event_bytes(ev)
	if len(a.events) >= ATTACH_EVENTS_MAX || (a.events_bytes > 0 && a.events_bytes + ev_bytes > ATTACH_EVENTS_BYTES_MAX) {
		_add_dropped(&a.events_dropped, 1)
		return
	}
	if mapped := ssb.event_of(ev, allocator); mapped != nil {
		append(&a.events, mapped)
		a.events_bytes += ev_bytes
	}
}

@(private = "file")
_terminal_event_bytes :: proc(ev: terminal.Terminal_Event) -> int {
	#partial switch e in ev {
	case vt_ext.Terminal_Notification: return e.title_len + e.body_len
	case terminal.Clipboard_Write:     return len(e.text)
	case terminal.Effects_Dropped:     return 0
	}
	return 0
}

@(private = "file")
_add_dropped :: proc(dst: ^u32, count: int) {
	if count <= 0 do return
	room := max(u32) - dst^
	if u64(count) >= u64(room) do dst^ = max(u32)
	else do dst^ += u32(count)
}

// _attach_raw gives every raw-stream attach of s the program's bytes.
@(private)
_attach_raw :: proc(e: ^Engine, s: ^Session, bytes: []u8) {
	if len(bytes) == 0 do return
	for a in s.attaches do if a.id != NO_ATTACH && a.sync == nil {
		append(&e.out, Raw{attach = a.id, session = s.term.session_id, bytes = _clone_bytes(e, bytes)})
	}
}

@(private)
_attach_free :: proc(e: ^Engine, a: ^Attach) {
	if a.sync != nil {
		_free_events(a)
		delete(a.events)
		ss.sync_destroy(a.sync)
		free(a.sync, e.allocator)
	}
	a^ = {}
}

@(private = "file")
_free_events :: proc(a: ^Attach) {
	for ev in a.events {
		#partial switch x in ev {
		case ss.Notify_Event:    delete(x.title, a.events.allocator); delete(x.body, a.events.allocator)
		case ss.Clipboard_Event: delete(x.data, a.events.allocator)
		}
	}
	clear(&a.events)
	a.events_bytes = 0
	a.events_dropped = 0
}

@(private = "file")
_clone_bytes :: proc(e: ^Engine, b: []u8) -> []u8 {
	out := make([]u8, len(b), _out_allocator(e))
	copy(out, b)
	return out
}
