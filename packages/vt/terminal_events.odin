package vt

// Events a program sends through the VT stream that are not screen state
// (D11): notifications (OSC 9/777) and clipboard writes (OSC 52). The
// Terminal keeps them in its outbox until its owner takes them: a viewer
// session hands them to its UI, the session core forwards them in frames.

import extension "extension"

TERMINAL_OUTBOX_MAX   :: 32       // effects past this are counted in Effects_Dropped (V7)
TERMINAL_CLIPBOARD_MAX :: 1 << 20 // a larger OSC 52 write is refused (the clipboard guard's limit)

Clipboard_Write :: struct {
	text: string, // owned by the Terminal's allocator until terminal_event_free
}

// Effects_Dropped: how many effects the full outbox turned away since the
// last take (V7: none is lost without a trace). It comes after the effects
// that were kept, since the ones it counts came after them.
Effects_Dropped :: struct {
	count: int,
}

Terminal_Event :: union {
	extension.Terminal_Notification,
	Clipboard_Write,
	Effects_Dropped,
}

@(private)
_terminal_events_init :: proc(t: ^Terminal) {
	t.notify_ctx = {sink = _outbox_notify, user_data = rawptr(t), progress = &t.progress}
	t.clipboard_ctx = {sink = _outbox_clipboard, user_data = rawptr(t)}
}

// _terminal_events_osc: OSC 9/777/52 that no registered handler took go to
// the outbox (an embedder registering its own handler still overrides).
@(private)
_terminal_events_osc :: proc(t: ^Terminal, osc_id: int, payload: string, term: rawptr, terminator: string) -> bool {
	switch osc_id {
	case extension.OSC_NOTIFY_9:   return extension.osc_9_handler(&t.notify_ctx, osc_id, payload, term, terminator)
	case extension.OSC_NOTIFY_777: return extension.osc_777_handler(&t.notify_ctx, osc_id, payload, term, terminator)
	case 52:                       return extension.osc_52_handler(&t.clipboard_ctx, osc_id, payload, term, terminator)
	}
	return false
}

@(private)
_terminal_events_destroy :: proc(t: ^Terminal) {
	for ev in t.outbox do terminal_event_free(t, ev)
	delete(t.outbox)
	t.outbox = nil
}

// terminal_take_events moves the outbox into out, oldest first, then an
// Effects_Dropped when the full outbox turned any away; free each with
// terminal_event_free once handled.
terminal_take_events :: proc(t: ^Terminal, out: ^[dynamic]Terminal_Event) {
	if t == nil do return
	append(out, ..t.outbox[:])
	clear(&t.outbox)
	if t.outbox_dropped > 0 {
		append(out, Effects_Dropped{count = t.outbox_dropped})
		t.outbox_dropped = 0
	}
}

// terminal_has_events: whether terminal_take_events has anything to give.
terminal_has_events :: proc(t: ^Terminal) -> bool {
	return t != nil && (len(t.outbox) > 0 || t.outbox_dropped > 0)
}

terminal_event_free :: proc(t: ^Terminal, ev: Terminal_Event) {
	if w, is_clip := ev.(Clipboard_Write); is_clip do delete(w.text, t.allocator)
}

@(private = "file")
_outbox_push :: proc(t: ^Terminal, ev: Terminal_Event) {
	if t.outbox == nil do t.outbox = make([dynamic]Terminal_Event, 0, 4, t.allocator)
	if len(t.outbox) >= TERMINAL_OUTBOX_MAX {
		terminal_event_free(t, ev) // the new one goes; it is counted (V7)
		t.outbox_dropped += 1
		return
	}
	append(&t.outbox, ev)
}

@(private = "file")
_outbox_notify :: proc(user_data: rawptr, notif: extension.Terminal_Notification) -> bool {
	_outbox_push((^Terminal)(user_data), notif)
	return true
}

@(private = "file")
_outbox_clipboard :: proc(user_data: rawptr, text: string) -> bool {
	t := (^Terminal)(user_data)
	if len(text) == 0 || len(text) > TERMINAL_CLIPBOARD_MAX do return false
	_outbox_push(t, Clipboard_Write{text = _clone(text, t)})
	return true
}

@(private = "file")
_clone :: proc(s: string, t: ^Terminal) -> string {
	b := make([]u8, len(s), t.allocator)
	copy(b, s)
	return string(b)
}
