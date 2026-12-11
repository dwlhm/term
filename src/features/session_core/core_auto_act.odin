package feature_session_core

// MSG_ACT: keys, text, mouse input, and atomic batch actions for automation.
// Encoded with the modes the program asked for (input_encode).

import "core:strings"
import "core:unicode/utf8"
import terminal "../../../packages/vt"
import ie "../../../packages/vt/input_encode"
import ss "../../../packages/state_sync"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

core_viewer_act :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Act_Request
	if !ipc.request_decode(req, &m, proto.dec_act) do return
	s := core_session_find(c, m.id)
	if !_act_validate(c, req, s) do return

	clear(&c.act)
	code: proto.Fail_Code
	reason: string
	switch m.kind {
	case .Keys:  code, reason = _act_keys(c, s, m.keys[:m.n_keys])
	case .Text:  code, reason = _act_text(c, s, m.text, m.paste)
	case .Mouse: code, reason = _act_mouse(c, s, m.mouse)
	case .Batch: code, reason = _act_batch(c, s, m.items[:m.n_items])
	}
	if code != {} {
		clear(&c.act)
		core_viewer_fail(c, req, code, reason)
		return
	}

	gen := s.sess.gen
	s.sess.input_gen = gen
	core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, c.act[:])
	w := codec.wire_writer(c.msg)
	codec.ww_u32(&w, s.id)
	codec.ww_u64(&w, gen)
	ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
}

@(private = "file")
_act_validate :: proc(
	c: ^Core,
	req: ^ipc.Request,
	s: ^Core_Session,
) -> bool {
	if s == nil {
		core_viewer_fail(c, req, .Not_Found, "no such session")
		return false
	}
	if hl.session_exited(s.sess) {
		core_viewer_fail(c, req, .Exited, "session has exited")
		return false
	}
	if core_lease_fail(c, s, req) do return false
	if s.stitch != nil && s.stitch.active {
		core_viewer_fail(c, req, .Busy, "a read is scrolling this session")
		return false
	}
	return true
}

@(private = "file")
_act_batch :: proc(
	c: ^Core,
	s: ^Core_Session,
	items: []proto.Act_Batch_Item,
) -> (proto.Fail_Code, string) {
	for &item in items {
		code, reason := _act_batch_item(c, s, &item)
		if code != {} do return code, reason
	}
	return {}, ""
}

@(private = "file")
_act_batch_item :: proc(
	c: ^Core,
	s: ^Core_Session,
	item: ^proto.Act_Batch_Item,
) -> (proto.Fail_Code, string) {
	switch item.kind {
	case .Keys:
		return _act_keys(c, s, item.keys[:item.n_keys])
	case .Text:
		return _act_text(c, s, item.text, item.paste)
	case .Raw:
		append(&c.act, item.text)
		return {}, ""
	case .Click:
		return _act_batch_click(c, s, item^)
	case .Scroll:
		return _act_batch_scroll(c, s, item^)
	case .Drag:
		return _act_batch_drag(c, s, item^)
	}
	return .Bad_Request, "unknown batch item kind"
}

@(private = "file")
_act_keys :: proc(
	c: ^Core,
	s: ^Core_Session,
	keys: []proto.Act_Key,
) -> (proto.Fail_Code, string) {
	t := &s.sess.term
	for k in keys {
		ev, ok := _act_key_event(k)
		if !ok do return .Bad_Request, "malformed key"
		if !_act_tap(c, t, ev) {
			return .Unsupported, "the program has no encoding for that key"
		}
	}
	return {}, ""
}

@(private = "file")
_act_key_event :: proc(k: proto.Act_Key) -> (ev: ie.Key_Event, ok: bool) {
	// The wire's Key and Mod are input_encode's, value for value (key_parity_test).
	if k.key == .None || u8(k.key) > u8(max(ie.Key)) do return {}, false
	ev = {key = ie.Key(u8(k.key)), mods = transmute(ie.Mods)k.mods, kind = .Press}
	if ev.key == .Char {
		if k.char < 0x20 || k.char > 0x7E do return {}, false
		ev.char = rune(k.char)
	}
	return ev, true
}

// _act_tap types one key: a press, then the release when the program asked to
// hear releases; both through the single input encoder.
@(private = "file")
_act_tap :: proc(c: ^Core, t: ^terminal.Terminal, key: ie.Key_Event) -> bool {
	ev := key
	ev.kind = .Press
	if ev.key == .Char && ev.char >= 'A' && ev.char <= 'Z' {
		ev.char, ev.mods = ev.char + ('a' - 'A'), ev.mods + {.Shift}
	}
	if hl.encode_input(&t.parser, ev, &c.act) != .None do return false
	ev.kind = .Release
	_ = hl.encode_input(&t.parser, ev, &c.act) // writes nothing unless releases are reported
	return true
}

@(private = "file")
_act_text :: proc(
	c: ^Core,
	s: ^Core_Session,
	text: string,
	want_paste: bool,
) -> (proto.Fail_Code, string) {
	if len(text) == 0 || len(text) > proto.ACT_TEXT_MAX {
		return .Bad_Request, "text must be 1 byte to 64 KiB"
	}
	t := &s.sess.term
	if want_paste && t.parser.bracketed_paste {
		_ = hl.encode_input(&t.parser, ss.Paste_Input{text = text}, &c.act)
		return {}, ""
	}
	typed, _ := strings.replace_all(text, "\r\n", "\n", context.temp_allocator)
	for ch in typed {
		switch ch {
		case '\n':          _act_tap(c, t, {key = .Enter})
		case '\t':          _act_tap(c, t, {key = .Tab})
		case 0x20 ..= 0x7E: _act_tap(c, t, {key = .Char, char = ch})
		case:                _act_rune(c, ch)
		}
	}
	return {}, ""
}

@(private = "file")
_act_rune :: proc(c: ^Core, ch: rune) {
	b, n := utf8.encode_rune(ch)
	append(&c.act, ..b[:n])
}

@(private = "file")
_act_mouse :: proc(
	c: ^Core,
	s: ^Core_Session,
	m: proto.Act_Mouse,
) -> (proto.Fail_Code, string) {
	t := &s.sess.term
	if m.kind > u8(max(ie.Mouse_Kind)) ||
	   m.button > u8(max(ie.Mouse_Button)) ||
	   m.mods > 0xF ||
	   m.col == 0 || int(m.col) > t.cols ||
	   m.row == 0 || int(m.row) > t.rows {
		return .Bad_Request, "malformed mouse event"
	}
	// A wheel goes where the GUI's wheel goes, mouse reporting or not.
	#partial switch ie.Mouse_Kind(m.kind) {
	case .Wheel_Up:   return _act_wheel(c, s, true, 1, int(m.row), int(m.col), transmute(ie.Mods)m.mods)
	case .Wheel_Down: return _act_wheel(c, s, false, 1, int(m.row), int(m.col), transmute(ie.Mods)m.mods)
	}
	cw := t.parser.cell_w if t.parser.cell_w > 0 else 1
	ch := t.parser.cell_h if t.parser.cell_h > 0 else 1
	ev := ie.Mouse_Event{
		kind = ie.Mouse_Kind(m.kind),
		button = ie.Mouse_Button(m.button),
		mods = transmute(ie.Mods)m.mods,
		col = int(m.col),
		row = int(m.row),
		px = (int(m.col) - 1) * cw + 1,
		py = (int(m.row) - 1) * ch + 1,
	}
	if hl.encode_input(&t.parser, ev, &c.act) != .None {
		return .Unsupported, "the program does not report that mouse event"
	}
	return {}, ""
}
