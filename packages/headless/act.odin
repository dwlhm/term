package headless

// ACT: keys, text, mouse input and atomic batches for automation, encoded
// with the modes the program asked for (the single input encoder), and
// typed as one run like a SEND. A batch item may aim at a position, an
// element (@eN) or a label on the screen.

import "core:strings"
import "core:unicode/utf8"
import ie "../vt/input_encode"
import parser "../vt/parser"
import ss "../state_sync"
import proto "../session_wire"
import el "elements"

// ACT_MODS_MAX: the highest modifier bit set a wire mouse event may carry.
ACT_MODS_MAX :: 0xF

@(private = "file")
Act_Fail :: Maybe(Fail)

@(private)
_act :: proc(e: ^Engine, s: ^Session, from: Client_Id, m: proto.Act_Request) -> Result {
	if f, refused := _input_fail(e, s, from).?; refused do return f
	clear(&e.input)
	m := m
	fail: Act_Fail
	switch m.kind {
	case .Keys:  fail = _act_keys(e, s, m.keys[:m.n_keys])
	case .Text:  fail = _act_text(e, s, m.text, m.paste)
	case .Mouse: fail = _act_mouse(e, s, m.mouse)
	case .Batch:
		for &item in m.items[:m.n_items] {
			fail = _act_item(e, s, &item)
			if fail != nil do break
		}
	}
	if f, failed := fail.?; failed do return f
	if f, full := _room_fail(e, s, len(e.input)).?; full do return f
	_type(e, s, e.input[:])
	return proto.Act_Result{id = s.term.session_id, input_gen = s.input_gen, finish_seq = s.sm.finish_seq, block_id = block_last_ended(s)}
}

@(private = "file")
_act_item :: proc(e: ^Engine, s: ^Session, item: ^proto.Act_Batch_Item) -> Act_Fail {
	switch item.kind {
	case .Keys:   return _act_keys(e, s, item.keys[:item.n_keys])
	case .Text:   return _act_text(e, s, item.text, item.paste)
	case .Raw:    append(&e.input, item.text)
	case .Click:  return _act_click(e, s, item^)
	case .Scroll: return _act_scroll(e, s, item^)
	case .Drag:   return _act_drag(e, s, item^)
	}
	return nil
}

@(private = "file")
_act_keys :: proc(e: ^Engine, s: ^Session, keys: []proto.Act_Key) -> Act_Fail {
	for k in keys {
		ev, ok := _key_event(k)
		if !ok do return Fail{.Bad_Request, "malformed key"}
		if !_tap(e, &s.term.parser, ev) do return Fail{.Unsupported, "the program has no encoding for that key"}
	}
	return nil
}

@(private = "file")
_key_event :: proc(k: proto.Act_Key) -> (ev: ie.Key_Event, ok: bool) {
	// The wire's Key and Mod are input_encode's, value for value (key_parity_test).
	if k.key == .None || u8(k.key) > u8(max(ie.Key)) do return {}, false
	ev = {key = ie.Key(u8(k.key)), mods = transmute(ie.Mods)k.mods, kind = .Press}
	if ev.key == .Char {
		if k.char < 0x20 || k.char > 0x7E do return {}, false
		ev.char = rune(k.char)
	}
	return ev, true
}

// _tap types one key: a press, then the release when the program asked to
// hear releases; both through the single input encoder.
@(private = "file")
_tap :: proc(e: ^Engine, p: ^parser.Parser, key: ie.Key_Event) -> bool {
	ev := key
	ev.kind = .Press
	if ev.key == .Char && ev.char >= 'A' && ev.char <= 'Z' {
		ev.char, ev.mods = ev.char + ('a' - 'A'), ev.mods + {.Shift}
	}
	if encode_input(p, ev, &e.input) != .None do return false
	ev.kind = .Release
	_ = encode_input(p, ev, &e.input) // writes nothing unless releases are reported
	return true
}

// ACT_TEXT_CONTROL: why typed text with a control character is refused.
ACT_TEXT_CONTROL :: "text holds a control character; send it as a key"

// _act_control: a C0 or C1 control or DEL other than the newline, return and
// tab that typed text turns into keys.
@(private = "file")
_act_control :: proc(ch: rune) -> bool {
	if ch == '\n' || ch == '\r' || ch == '\t' do return false
	return ch < 0x20 || (ch >= 0x7f && ch < 0xa0)
}

@(private = "file")
_act_text :: proc(e: ^Engine, s: ^Session, text: string, want_paste: bool) -> Act_Fail {
	if len(text) == 0 || len(text) > proto.ACT_TEXT_MAX do return Fail{.Bad_Request, "text must be 1 byte to 64 KiB"}
	p := &s.term.parser
	if want_paste && p.bracketed_paste {
		_ = encode_input(p, ss.Paste_Input{text = text}, &e.input)
		return nil
	}
	typed, _ := strings.replace_all(text, "\r\n", "\n", _out_allocator(e))
	// Typed text is characters: a control is a key (Keys), and an ESC here
	// could carry a terminal reply to the program (input_raw.odin).
	for ch in typed do if _act_control(ch) do return Fail{.Bad_Request, ACT_TEXT_CONTROL}
	for ch in typed {
		switch ch {
		case '\n', '\r':    _tap(e, p, {key = .Enter})
		case '\t':          _tap(e, p, {key = .Tab})
		case 0x20 ..= 0x7E: _tap(e, p, {key = .Char, char = ch})
		case:
			b, n := utf8.encode_rune(ch)
			append(&e.input, ..b[:n])
		}
	}
	return nil
}

@(private = "file")
_act_mouse :: proc(e: ^Engine, s: ^Session, m: proto.Act_Mouse) -> Act_Fail {
	t := &s.term
	if m.kind > u8(max(ie.Mouse_Kind)) || m.button > u8(max(ie.Mouse_Button)) || m.mods > ACT_MODS_MAX ||
	   m.col == 0 || int(m.col) > t.cols || m.row == 0 || int(m.row) > t.rows {
		return Fail{.Bad_Request, "malformed mouse event"}
	}
	// A wheel goes where the GUI's wheel goes, mouse reporting or not.
	#partial switch ie.Mouse_Kind(m.kind) {
	case .Wheel_Up:   return _wheel(e, s, true, 1, int(m.row), int(m.col), transmute(ie.Mods)m.mods)
	case .Wheel_Down: return _wheel(e, s, false, 1, int(m.row), int(m.col), transmute(ie.Mods)m.mods)
	}
	ev := _mouse_event(&t.parser, ie.Mouse_Kind(m.kind), ie.Mouse_Button(m.button), int(m.row), int(m.col))
	ev.mods = transmute(ie.Mods)m.mods
	if encode_input(&t.parser, ev, &e.input) != .None do return Fail{.Unsupported, "the program does not report that mouse event"}
	return nil
}

@(private = "file")
_act_click :: proc(e: ^Engine, s: ^Session, item: proto.Act_Batch_Item) -> Act_Fail {
	p := &s.term.parser
	if p.mouse_mode == .None do return _fail(e, .Unsupported, "session %d does not take the mouse", s.term.session_id)
	row, col := _target(e, s, item.target) or_return
	btn := _mouse_button(item.button)
	for _ in 0 ..< (2 if item.double else 1) {
		_mouse(e, p, .Press, btn, row, col)
		_mouse(e, p, .Release, btn, row, col)
	}
	return nil
}

@(private = "file")
_act_scroll :: proc(e: ^Engine, s: ^Session, item: proto.Act_Batch_Item) -> Act_Fail {
	row, col := _target(e, s, item.target) or_return
	return _wheel(e, s, item.dir == 0, int(item.count), row, col)
}

@(private = "file")
_act_drag :: proc(e: ^Engine, s: ^Session, item: proto.Act_Batch_Item) -> Act_Fail {
	p := &s.term.parser
	if p.mouse_mode != .Button_Event && p.mouse_mode != .Any_Event {
		return _fail(e, .Unsupported, "session %d does not take mouse motion", s.term.session_id)
	}
	r1, c1 := _target(e, s, item.target) or_return
	r2, c2 := _target(e, s, item.to_target) or_return
	btn := _mouse_button(item.button)
	_mouse(e, p, .Press, btn, r1, c1)
	_mouse(e, p, .Motion, btn, r2, c2)
	_mouse(e, p, .Release, btn, r2, c2)
	return nil
}

// _wheel sends count wheel steps at row, col (1-based) where a real wheel
// would send them (ie.wheel_route, the GUI's table). Where the wheel scrolls
// a viewer's view, or sends nothing (?1007 l), nothing is sent and the act is
// refused with the reason: the view is the viewer's, not the program's input.
@(private = "file")
_wheel :: proc(e: ^Engine, s: ^Session, up: bool, count: int, row, col: int, mods: ie.Mods = {}) -> Act_Fail {
	p := &s.term.parser
	id := s.term.session_id
	#partial switch ie.wheel_route(ie.wheel_modes(p)) {
	case .View:
		return _fail(e, .Unsupported, "session %d: the wheel would scroll the view into history (main screen, no mouse reporting); termctl does not move a viewer's view", id)
	case .None:
		return _fail(e, .Unsupported, "session %d: the alternate screen turned alternate scroll off (?1007 l); the wheel sends nothing", id)
	}
	cw, ch := _cell_px(p)
	w := ss.Wheel_Input{
		steps = 1 if up else -1, mods = mods,
		col = col, row = row,
		px = (col - 1) * cw + 1, py = (row - 1) * ch + 1,
	}
	for _ in 0 ..< count {
		if encode_input(p, w, &e.input) != .None do return _fail(e, .Unsupported, "session %d does not take the wheel", id)
	}
	return nil
}

// _target: the cell (1-based) an item aims at: a position on the screen,
// the middle of element @eN, or of the one element labelled text.
@(private = "file")
_target :: proc(e: ^Engine, s: ^Session, target: proto.Act_Target) -> (row, col: int, fail: Act_Fail) {
	t := &s.term
	switch target.kind {
	case .Pos:
		r, c := int(target.row), int(target.col)
		if r < 1 || r > t.rows || c < 1 || c > t.cols {
			return 0, 0, _fail(e, .Bad_Request, "%d,%d is outside the %dx%d screen", r, c, t.cols, t.rows)
		}
		return r, c, nil
	case .Ref:
		ref := element_ref(s, target.ref)
		if ref == nil {
			return 0, 0, _fail(e, .Bad_Request, "no @e%d in session %d: read --elements first", target.ref, t.session_id)
		}
		boxes := _labelled(e, s, ref.text, int(ref.role))
		switch len(boxes) {
		case 0: return 0, 0, _fail(e, .Unsupported, "@e%d (%s \"%s\") is not on the screen", target.ref, _role_name(ref.role), ref.text)
		case 1: return _middle(boxes[0])
		}
		return 0, 0, _fail(e, .Unsupported, "@e%d (%s \"%s\") matches %d elements: at %d,%d and %d,%d",
			target.ref, _role_name(ref.role), ref.text, len(boxes),
			boxes[0].row + 1, boxes[0].col + 1, boxes[1].row + 1, boxes[1].col + 1)
	case .Text:
		boxes := _labelled(e, s, target.text, ANY_ROLE)
		switch len(boxes) {
		case 0: return 0, 0, _fail(e, .Unsupported, "no \"%s\" on the screen", target.text)
		case 1: return _middle(boxes[0])
		}
		return 0, 0, _fail(e, .Unsupported, "%d matches for \"%s\": at %d,%d and %d,%d — click by position",
			len(boxes), target.text, boxes[0].row + 1, boxes[0].col + 1, boxes[1].row + 1, boxes[1].col + 1)
	}
	return 0, 0, Fail{.Bad_Request, "unknown target kind"}
}

// ANY_ROLE: _labelled matches an element of any role.
@(private = "file")
ANY_ROLE :: -1

// _labelled: the boxes of the elements on s's screen labelled label (their
// name, else their text), of role unless ANY_ROLE.
@(private = "file")
_labelled :: proc(e: ^Engine, s: ^Session, label: string, role: int) -> []el.Box {
	boxes := make([dynamic]el.Box, _out_allocator(e))
	for &it in elements(s, _out_allocator(e)) {
		name := it.name if len(it.name) > 0 else it.text
		if name == label && (role == ANY_ROLE || int(it.role) == role) do append(&boxes, it.box)
	}
	return boxes[:]
}

@(private = "file")
_middle :: proc(b: el.Box) -> (row, col: int, fail: Act_Fail) {
	return b.row + b.height / 2 + 1, b.col + b.width / 2 + 1, nil
}

@(private = "file")
_role_name :: proc(r: u8) -> string {
	names := [el.Role]string{
		.Panel = "panel", .Dialog = "dialog", .Button = "button",
		.Checkbox = "checkbox", .Radio = "radio", .Input = "input",
		.Listitem = "listitem", .Tab = "tab", .Scrollbar = "scrollbar",
		.Statusbar = "statusbar", .Link = "link", .Prompt = "prompt",
		.Output = "output",
	}
	if int(r) < len(names) do return names[el.Role(r)]
	return "element"
}

@(private = "file")
_mouse_button :: proc(btn: u8) -> ie.Mouse_Button {
	switch btn {
	case 1: return .Right
	case 2: return .Middle
	}
	return .Left
}

// _mouse types one mouse event at row, col; nothing when the program does
// not report it.
@(private = "file")
_mouse :: proc(e: ^Engine, p: ^parser.Parser, kind: ie.Mouse_Kind, btn: ie.Mouse_Button, row, col: int) {
	_ = encode_input(p, _mouse_event(p, kind, btn, row, col), &e.input)
}

@(private = "file")
_mouse_event :: proc(p: ^parser.Parser, kind: ie.Mouse_Kind, btn: ie.Mouse_Button, row, col: int) -> ie.Mouse_Event {
	cw, ch := _cell_px(p)
	return {kind = kind, button = btn, col = col, row = row, px = (col - 1) * cw + 1, py = (row - 1) * ch + 1}
}

// _cell_px: a cell's size in pixels (1 when the program never said).
@(private = "file")
_cell_px :: proc(p: ^parser.Parser) -> (w, h: int) {
	return p.cell_w if p.cell_w > 0 else 1, p.cell_h if p.cell_h > 0 else 1
}
