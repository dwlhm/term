package terminal_extension

// OSC 9 (iTerm2 / ConEmu) & OSC 777 (urxvt) Terminal Notification Protocol
// Part of Autonomous Core Terminal Engine (src/core/terminal/extension/*).
//
// Invariant: Wire format parsing of desktop notification sequences.
// Zero heap allocations in steady-state reporting.

import "core:strings"
import "core:unicode/utf8"

MAX_NOTIFY_TITLE_LEN :: 128
MAX_NOTIFY_BODY_LEN  :: 1024

OSC_NOTIFY_9   :: 9
OSC_NOTIFY_777 :: 777

Terminal_Notification :: struct {
	title_buf: [MAX_NOTIFY_TITLE_LEN]u8,
	title_len: int,
	body_buf:  [MAX_NOTIFY_BODY_LEN]u8,
	body_len:  int,
}

terminal_notification_title :: proc "contextless" (n: ^Terminal_Notification) -> string {
	if n == nil || n.title_len == 0 do return ""
	return string(n.title_buf[:n.title_len])
}

terminal_notification_body :: proc "contextless" (n: ^Terminal_Notification) -> string {
	if n == nil || n.body_len == 0 do return ""
	return string(n.body_buf[:n.body_len])
}

Osc_Notify_Sink :: #type proc(user_data: rawptr, notif: Terminal_Notification) -> bool

Osc_Notify_Context :: struct {
	sink:      Osc_Notify_Sink,
	user_data: rawptr,
	progress:  ^Terminal_Progress, // where OSC 9;4 progress goes (nil: dropped)
}

// Progress_State: the ConEmu OSC 9;4 states, st 0-4.
Progress_State :: enum u8 {
	None,          // 0: no progress shown
	Normal,        // 1
	Error,         // 2
	Indeterminate, // 3
	Paused,        // 4: ConEmu "paused", Windows Terminal "Warning"
}

// Terminal_Progress is what a program last reported with OSC 9;4.
Terminal_Progress :: struct {
	state: Progress_State,
	value: u8, // 0-100
}

// sanitize_copy strips terminal controls and invalid UTF-8 without truncating
// a valid sequence when the destination reaches its limit.
sanitize_copy :: proc(dst: []u8, src: string) -> int {
	out := 0
	for i := 0; i < len(src); {
		r, size := utf8.decode_rune_in_string(src[i:])
		if size <= 0 do break
		if r == utf8.RUNE_ERROR && size == 1 {
			i += 1
			continue
		}
		if (r < 0x20 && r != '\t') || r == 0x7f || (r >= 0x80 && r <= 0x9f) {
			i += size
			continue
		}
		if size > len(dst) - out do break
		copy(dst[out:out + size], src[i:i + size])
		out += size
		i += size
	}
	return out
}

// osc_9_handler parses iTerm2 / ConEmu notification payload.
// Format: `ESC ] 9 ; <message> ST` or `ESC ] 9 ; 1 ; <message> ST`.
osc_9_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	ctx := (^Osc_Notify_Context)(user_data)
	if ctx == nil do return false

	// ConEmu progress (`9 ; 4 ; st ; pr`, also used by Windows Terminal) is
	// not a notification: it updates the terminal's progress and is consumed.
	if payload == "4" || strings.has_prefix(payload, "4;") {
		if ctx.progress != nil do osc_9_4_apply(ctx.progress, payload)
		return true
	}
	if ctx.sink == nil do return false

	body := payload
	if strings.has_prefix(body, "1;") {
		body = body[2:]
	}

	notif := Terminal_Notification{}
	notif.body_len = sanitize_copy(notif.body_buf[:], body)
	if notif.body_len == 0 do return false

	return ctx.sink(ctx.user_data, notif)
}

// osc_9_4_apply reads `4 ; st [; pr]` (ConEmu, AnsiEscapeCodes.html) into p.
// Where ConEmu and Windows Terminal say nothing, Term's reading
// (tests/conformance/BASELINE.md Decisions): an unknown or missing st changes
// nothing, an omitted or non-numeric pr keeps the value, pr over 100 is 100,
// and st 3 (indeterminate) ignores pr.
osc_9_4_apply :: proc(p: ^Terminal_Progress, payload: string) {
	st_text, pr_text := "", ""
	rest := payload[min(len(payload), 2):] // after "4;"
	if i := strings.index_byte(rest, ';'); i >= 0 {
		st_text, pr_text = rest[:i], rest[i + 1:]
	} else {
		st_text = rest
	}
	st, st_ok := _osc_9_4_number(st_text)
	if !st_ok || st > 4 do return
	state := Progress_State(st)
	if state == .None {
		p^ = {}
		return
	}
	p.state = state
	if state == .Indeterminate do return
	if pr, ok := _osc_9_4_number(pr_text); ok do p.value = u8(min(pr, 100))
}

@(private = "file")
_osc_9_4_number :: proc "contextless" (s: string) -> (n: int, ok: bool) {
	if len(s) == 0 || len(s) > 9 do return 0, false
	for c in transmute([]u8)s {
		if c < '0' || c > '9' do return 0, false
		n = n * 10 + int(c - '0')
	}
	return n, true
}

// osc_777_handler parses urxvt notification payload.
// Format: `ESC ] 777 ; notify ; <title> ; <message> ST`.
osc_777_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	ctx := (^Osc_Notify_Context)(user_data)
	if ctx == nil || ctx.sink == nil do return false

	rem := payload
	action, has_action := strings.split_iterator(&rem, ";")
	if !has_action || action != "notify" do return false

	title, _ := strings.split_iterator(&rem, ";")
	body, _ := strings.split_iterator(&rem, ";")

	notif := Terminal_Notification{}
	notif.title_len = sanitize_copy(notif.title_buf[:], title)
	notif.body_len = sanitize_copy(notif.body_buf[:], body)
	if notif.title_len == 0 && notif.body_len == 0 do return false

	return ctx.sink(ctx.user_data, notif)
}
