package vt

// Events a program sends through the VT stream that are not screen state
// (D11 / Term core Spec v0, tab vt): closed Effect union (Bell, Title,
// Icon_Name, Cwd, Clipboard_Write, Clipboard_Read, Notification, Progress,
// Prompt_Mark, Program_Status, Screen_Mode, Unknown_Sequence, Effects_Dropped).
//
// The Terminal keeps enabled effects in its bounded outbox until its owner
// takes them (V7: effects past TERMINAL_OUTBOX_MAX are counted in
// Effects_Dropped). Asynchronous queries (Clipboard_Read) carry a Request_Id
// and hold an ordered slot in the reply queue until vt_answer resolves them (V6).

import "core:encoding/base64"
import "core:fmt"
import extension "extension"
import parser "parser"

TERMINAL_OUTBOX_MAX      :: 32       // effects past this are counted in Effects_Dropped (V7)
TERMINAL_CLIPBOARD_MAX   :: 1 << 20  // a larger OSC 52 write/answer is refused
TERMINAL_ASYNC_REPLY_MAX :: parser.ASYNC_REPLY_MAX

// Request_Id identifies an asynchronous VT query (e.g. Clipboard_Read) until
// vt_answer resolves it; 0 is never issued.
Request_Id :: distinct u64

Bell :: struct {}

Title_Effect :: struct {
	text: string, // owned by Terminal.allocator until terminal_event_free
}

Icon_Name_Effect :: struct {
	text: string, // owned by Terminal.allocator until terminal_event_free
}

Cwd_Effect :: struct {
	uri: string, // owned by Terminal.allocator until terminal_event_free
}

Clipboard_Write :: struct {
	text: string, // owned by Terminal.allocator until terminal_event_free
}

Clipboard_Read :: struct {
	req:           Request_Id,
	selection:     [8]u8,
	selection_len: int,
}

clipboard_read_selection :: proc "contextless" (c: ^Clipboard_Read) -> string {
	if c == nil || c.selection_len <= 0 do return "c"
	return string(c.selection[:c.selection_len])
}

Progress_Effect :: struct {
	progress: extension.Terminal_Progress,
}

Prompt_Mark_Effect :: struct {
	osc_id:  int,    // 133 or 633
	payload: string, // owned by Terminal.allocator until terminal_event_free
}

Screen_Mode_Kind :: enum u8 {
	Alt_Screen,
	Clear,
}

Screen_Mode_Effect :: struct {
	kind:       Screen_Mode_Kind,
	alt_screen: bool, // .Alt_Screen: true = enter, false = leave
	clear_mode: int,  // .Clear: parser.CLEAR_*
}

Sequence_Kind :: enum u8 {
	OSC,
	APC,
	DCS,
}

Unknown_Sequence_Effect :: struct {
	kind:   Sequence_Kind,
	osc_id: int,  // .OSC only
	data:   []u8, // raw payload; owned by Terminal.allocator until terminal_event_free
}

// Effects_Dropped: how many effects the full outbox turned away since the
// last take (V7: none is lost without a trace). It comes after the effects
// that were kept, since the ones it counts came after them.
Effects_Dropped :: struct {
	count: int,
}

Terminal_Event :: union {
	Bell,
	Title_Effect,
	Icon_Name_Effect,
	Cwd_Effect,
	Clipboard_Write,
	Clipboard_Read,
	extension.Terminal_Notification,
	Progress_Effect,
	Prompt_Mark_Effect,
	extension.Program_Status,
	Screen_Mode_Effect,
	Unknown_Sequence_Effect,
	Effects_Dropped,
}

Effect :: Terminal_Event

Effect_Kind :: enum u8 {
	Bell,
	Title,
	Icon_Name,
	Cwd,
	Clipboard_Write,
	Clipboard_Read,
	Notification,
	Progress,
	Prompt_Mark,
	Program_Status,
	Screen_Mode,
	Unknown_Sequence,
}

Effect_Mask :: bit_set[Effect_Kind]

// DEFAULT_EFFECT_MASK: effects emitted by default so existing embedders
// (headless / state_sync) receive notifications, clipboard writes, and opted-in
// clipboard reads without filling the 32-slot outbox with title/prompt traffic.
DEFAULT_EFFECT_MASK :: Effect_Mask{.Notification, .Clipboard_Write, .Clipboard_Read}

EFFECT_MASK_ALL :: Effect_Mask{
	.Bell,
	.Title,
	.Icon_Name,
	.Cwd,
	.Clipboard_Write,
	.Clipboard_Read,
	.Notification,
	.Progress,
	.Prompt_Mark,
	.Program_Status,
	.Screen_Mode,
	.Unknown_Sequence,
}

@(private)
_Pending_Clipboard_Read :: struct {
	used:           bool,
	id:             Request_Id,
	selection:      [8]u8,
	selection_len:  int,
	terminator:     [2]u8,
	terminator_len: int,
}

@(private)
_terminal_events_init :: proc(t: ^Terminal) {
	t.effect_mask = DEFAULT_EFFECT_MASK
	t.notify_ctx = {sink = _outbox_notify, user_data = rawptr(t), progress = &t.progress}
	t.clipboard_ctx = {sink = _outbox_clipboard, user_data = rawptr(t)}
}

// terminal_set_effect_mask selects which Effect kinds are queued into t's
// outbox (Effects_Dropped is always emitted when enabled effects overflow).
terminal_set_effect_mask :: proc(t: ^Terminal, mask: Effect_Mask) {
	if t != nil do t.effect_mask = mask
}

// terminal_set_clipboard_read controls whether OSC 52 "?" clipboard queries
// emit Clipboard_Read effects and reserve async reply slots (false by default
// to prevent remote clipboard snooping).
terminal_set_clipboard_read :: proc(t: ^Terminal, allow: bool) {
	if t != nil do t.allow_clipboard_read = allow
}

// _terminal_events_osc: OSC 9/777/52/7/133/633/7501 that no registered handler
// took go to the outbox (an embedder registering its own handler overrides).
@(private)
_terminal_events_osc :: proc(t: ^Terminal, osc_id: int, payload: string, term: rawptr, terminator: string) -> bool {
	switch osc_id {
	case extension.OSC_NOTIFY_9:
		if payload == "4" || (len(payload) >= 2 && payload[:2] == "4;") {
			ok := extension.osc_9_handler(&t.notify_ctx, osc_id, payload, term, terminator)
			if ok && .Progress in t.effect_mask {
				_outbox_push(t, Progress_Effect{progress = t.progress})
			}
			return ok
		}
		return extension.osc_9_handler(&t.notify_ctx, osc_id, payload, term, terminator)
	case extension.OSC_NOTIFY_777:
		return extension.osc_777_handler(&t.notify_ctx, osc_id, payload, term, terminator)
	case 52:
		if sel, is_query := extension.osc_52_parse_query(payload); is_query {
			return _outbox_clipboard_read(t, sel, terminator)
		}
		return extension.osc_52_handler(&t.clipboard_ctx, osc_id, payload, term, terminator)
	case 7:
		if .Cwd in t.effect_mask {
			_outbox_push(t, Cwd_Effect{uri = _clone(payload, t)})
			return true
		}
	case 133, 633:
		if .Prompt_Mark in t.effect_mask {
			_outbox_push(t, Prompt_Mark_Effect{osc_id = osc_id, payload = _clone(payload, t)})
			return true
		}
		return true
	case extension.OSC_PROGRAM_STATUS:
		if .Program_Status in t.effect_mask {
			if st, ok := extension.osc_7501_parse(payload); ok {
				_outbox_push(t, st)
				return true
			}
		}
	}
	return false
}

@(private)
_terminal_events_destroy :: proc(t: ^Terminal) {
	for ev in t.outbox do terminal_event_free(t, ev)
	delete(t.outbox)
	t.outbox = nil
	t.outbox_dropped = 0
	t.pending_clip_reads = {}
}

// terminal_take_events (vt_take_effects) moves the outbox into out, oldest
// first, then an Effects_Dropped when the full outbox turned any away; free
// each with terminal_event_free once handled.
terminal_take_events :: proc(t: ^Terminal, out: ^[dynamic]Terminal_Event) {
	if t == nil do return
	append(out, ..t.outbox[:])
	clear(&t.outbox)
	if t.outbox_dropped > 0 {
		append(out, Effects_Dropped{count = t.outbox_dropped})
		t.outbox_dropped = 0
	}
}

vt_take_effects :: terminal_take_events

// terminal_has_events: whether terminal_take_events has anything to give.
terminal_has_events :: proc(t: ^Terminal) -> bool {
	return t != nil && (len(t.outbox) > 0 || t.outbox_dropped > 0)
}

// terminal_answer (vt_answer) supplies the asynchronous reply for a pending
// Clipboard_Read effect. When allow is true and data fits TERMINAL_CLIPBOARD_MAX,
// data is base64-encoded into an OSC 52 reply matching the query's selection
// and terminator and spliced into the response queue at the exact query
// position (V6). When allow is false, the query is denied without emitting a
// reply and any replies queued behind it are unblocked.
terminal_answer :: proc(t: ^Terminal, req: Request_Id, data: []u8, allow := true) -> bool {
	if t == nil || req == 0 do return false
	slot: ^_Pending_Clipboard_Read
	for &p in t.pending_clip_reads {
		if p.used && p.id == req {
			slot = &p
			break
		}
	}
	if slot == nil do return false
	saved := slot^
	slot^ = {}

	if !allow || len(data) > TERMINAL_CLIPBOARD_MAX {
		return parser.parser_resolve_async_reply(&t.parser, u64(req), nil, t.allocator)
	}
	sel := string(saved.selection[:saved.selection_len])
	term_str := string(saved.terminator[:saved.terminator_len])
	if len(term_str) == 0 do term_str = "\x07"
	encoded := base64.encode(data, allocator = context.temp_allocator)
	reply := fmt.tprintf("\x1b]52;%s;%s%s", sel, encoded, term_str)
	return parser.parser_resolve_async_reply(&t.parser, u64(req), transmute([]u8)reply, t.allocator)
}

vt_answer :: terminal_answer

terminal_event_free :: proc(t: ^Terminal, ev: Terminal_Event) {
	if t == nil do return
	#partial switch e in ev {
	case Title_Effect:            delete(e.text, t.allocator)
	case Icon_Name_Effect:        delete(e.text, t.allocator)
	case Cwd_Effect:              delete(e.uri, t.allocator)
	case Clipboard_Write:         delete(e.text, t.allocator)
	case Prompt_Mark_Effect:      delete(e.payload, t.allocator)
	case Unknown_Sequence_Effect: delete(e.data, t.allocator)
	}
}

@(private)
_outbox_push :: proc(t: ^Terminal, ev: Terminal_Event) -> bool {
	if t.outbox == nil do t.outbox = make([dynamic]Terminal_Event, 0, 4, t.allocator)
	if len(t.outbox) >= TERMINAL_OUTBOX_MAX {
		terminal_event_free(t, ev) // the new one goes; it is counted (V7)
		t.outbox_dropped += 1
		return false
	}
	append(&t.outbox, ev)
	return true
}

@(private)
_outbox_emit_bell :: proc(t: ^Terminal) {
	if .Bell in t.effect_mask do _outbox_push(t, Bell{})
}

@(private)
_outbox_emit_title :: proc(t: ^Terminal, text: string) {
	if .Title in t.effect_mask do _outbox_push(t, Title_Effect{text = _clone(text, t)})
}

@(private)
_outbox_emit_icon_name :: proc(t: ^Terminal, text: string) {
	if .Icon_Name in t.effect_mask do _outbox_push(t, Icon_Name_Effect{text = _clone(text, t)})
}

@(private)
_outbox_emit_screen_mode :: proc(t: ^Terminal, kind: Screen_Mode_Kind, alt_screen: bool, clear_mode: int) {
	if .Screen_Mode in t.effect_mask {
		_outbox_push(t, Screen_Mode_Effect{kind = kind, alt_screen = alt_screen, clear_mode = clear_mode})
	}
}

@(private)
_outbox_emit_unknown :: proc(t: ^Terminal, kind: Sequence_Kind, osc_id: int, data: []u8) {
	if .Unknown_Sequence in t.effect_mask {
		_outbox_push(t, Unknown_Sequence_Effect{kind = kind, osc_id = osc_id, data = _clone_bytes(data, t)})
	}
}

@(private = "file")
_outbox_notify :: proc(user_data: rawptr, notif: extension.Terminal_Notification) -> bool {
	t := (^Terminal)(user_data)
	if .Notification not_in t.effect_mask do return false
	_outbox_push(t, notif)
	return true
}

@(private = "file")
_outbox_clipboard :: proc(user_data: rawptr, text: string) -> bool {
	t := (^Terminal)(user_data)
	if .Clipboard_Write not_in t.effect_mask do return false
	if len(text) == 0 || len(text) > TERMINAL_CLIPBOARD_MAX do return false
	_outbox_push(t, Clipboard_Write{text = _clone(text, t)})
	return true
}

@(private = "file")
_outbox_clipboard_read :: proc(t: ^Terminal, selection, terminator: string) -> bool {
	if !t.allow_clipboard_read || .Clipboard_Read not_in t.effect_mask do return false
	// Refuse if the outbox is full or no async slot is available: count the
	// drop (V7) and never leave an unanswered barrier stalled in the parser.
	if len(t.outbox) >= TERMINAL_OUTBOX_MAX {
		t.outbox_dropped += 1
		return true
	}
	slot: ^_Pending_Clipboard_Read
	for &p in t.pending_clip_reads {
		if !p.used {
			slot = &p
			break
		}
	}
	if slot == nil {
		t.outbox_dropped += 1
		return true
	}
	t.next_req_id += 1
	req_id := Request_Id(t.next_req_id)
	if !parser.parser_reserve_async_reply(&t.parser, u64(req_id)) {
		t.outbox_dropped += 1
		return true
	}
	slot.used = true
	slot.id = req_id
	slot.selection_len = copy(slot.selection[:], selection)
	slot.terminator_len = copy(slot.terminator[:], terminator)

	ev := Clipboard_Read{req = req_id}
	ev.selection_len = copy(ev.selection[:], selection)
	_ = _outbox_push(t, ev)
	return true
}

@(private = "file")
_clone :: proc(s: string, t: ^Terminal) -> string {
	b := make([]u8, len(s), t.allocator)
	copy(b, s)
	return string(b)
}

@(private = "file")
_clone_bytes :: proc(data: []u8, t: ^Terminal) -> []u8 {
	b := make([]u8, len(data), t.allocator)
	copy(b, data)
	return b
}
