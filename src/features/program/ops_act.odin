package feature_program

// p:send(sess, input…): the inputs term.input builds, as one MSG_ACT batch
// the core encodes for the modes the program asked for —
//   {kind = "keys", keys = {"Ctrl+C", "Enter", …}}
//   {kind = "text", text = s, paste = bool}
//   {kind = "raw", bytes = s}
//   {kind = "click", row, col, button = left|right|middle, double = bool}
//   {kind = "scroll", row, col, n}            (n < 0: up)
//   {kind = "drag", row, col, to_row, to_col}
// Rows and columns are 1-based screen cells. The answer is the screen
// generation the input went in at.

import "core:c"
import "core:fmt"
import proto "../../../packages/session_wire"
import lua "../../platform/lua"
import codec "../../../packages/ipc/codec"

// op_start_act: stack index 2 = {id, inputs = {input…}}.
op_start_act :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "send takes a session"
	lua.getfield(L, 2, "inputs")
	defer lua.pop(L, 1)
	n := int(lua.rawlen(L, -1))
	if n == 0 do return {}, "send: nothing to send"
	if n > proto.ACT_ITEMS_MAX do return {}, fmt.tprintf("send: over %d inputs at once", proto.ACT_ITEMS_MAX)
	items := make([]proto.Act_Batch_Item, n, context.temp_allocator)
	size := 16
	for i in 0 ..< n {
		lua.rawgeti(L, -1, lua.Integer(i + 1))
		err := _item(L, lua.gettop(L), &items[i])
		lua.pop(L, 1)
		if len(err) > 0 do return {}, fmt.tprintf("send: input %d: %s", i + 1, err)
		size += len(items[i].text) + proto.ACT_KEYS_MAX * 6 + 32
	}
	w := codec.wire_writer(make([]u8, size, context.temp_allocator))
	proto.enc_act_batch(&w, id, items)
	return core_start(pg, proto.MSG_ACT, codec.wire_bytes_written(&w), push_act_gen)
}

@(private = "file")
_item :: proc(L: ^lua.State, at: c.int, item: ^proto.Act_Batch_Item) -> string {
	if lua.type(L, at) != .Table do return "an input is a table (build it with term.input)"
	switch kind := field_str(L, at, "kind"); kind {
	case "keys":
		names := field_list(L, at, "keys")
		if len(names) == 0 || len(names) > proto.ACT_KEYS_MAX do return fmt.tprintf("1 to %d keys", proto.ACT_KEYS_MAX)
		item.kind, item.n_keys = .Keys, len(names)
		for name, i in names {
			k, ok := proto.parse_key(name)
			if !ok do return fmt.tprintf("unknown key %q (names like Enter, Escape, Ctrl+C, ArrowUp, F5, a)", name)
			item.keys[i] = k
		}
	case "text", "raw":
		item.kind = .Text if kind == "text" else .Raw
		item.text = field_str(L, at, "text" if kind == "text" else "bytes")
		item.paste = field_bool(L, at, "paste")
		if len(item.text) == 0 || len(item.text) > proto.ACT_TEXT_MAX do return fmt.tprintf("1 byte to %d KiB of text", proto.ACT_TEXT_MAX / 1024)
	case "click", "scroll", "drag":
		return _pointer(L, at, kind, item)
	case:
		return fmt.tprintf("kind %q is not keys, text, raw, click, scroll or drag", kind)
	}
	return ""
}

@(private = "file")
_pointer :: proc(L: ^lua.State, at: c.int, kind: string, item: ^proto.Act_Batch_Item) -> (err: string) {
	if item.target, err = _pos(L, at, "row", "col"); len(err) > 0 do return
	switch kind {
	case "click":
		item.kind, item.double = .Click, field_bool(L, at, "double")
		switch field_str(L, at, "button") {
		case "", "left": item.button = 0
		case "right":    item.button = 1
		case "middle":   item.button = 2
		case:            return "button is left, right or middle"
		}
	case "scroll":
		steps := int(field_num(L, at, "n", 1))
		item.kind, item.dir, item.count = .Scroll, 0 if steps < 0 else 1, u16(clamp(abs(steps), 1, 100))
	case "drag":
		item.kind = .Drag
		item.to_target, err = _pos(L, at, "to_row", "to_col")
	}
	return
}

@(private = "file")
_pos :: proc(L: ^lua.State, at: c.int, row, col: cstring) -> (t: proto.Act_Target, err: string) {
	r, cl := field_num(L, at, row), field_num(L, at, col)
	if r < 1 || cl < 1 || r > 0xFFFF || cl > 0xFFFF do return {}, fmt.tprintf("%s and %s are 1-based cells", row, col)
	return {kind = .Pos, row = u16(r), col = u16(cl)}, ""
}
