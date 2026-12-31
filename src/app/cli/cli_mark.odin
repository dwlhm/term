package cli

// A mark names the moment an input went in: `termctl <t> send … --mark`
// prints it, `wait --since` and `read --block last --since` take it. It is
// "<finish_seq>.<gen>.<block>"; to a script it is one opaque word.

import "core:fmt"
import "core:strings"
import decimal "../../../packages/decimal"
import proto "../../../packages/session_wire"

MARK_HINT :: "--since takes the mark that 'termctl <t> send … --mark' printed"

Send_Mark :: struct {
	finish_seq: u32, // the last command or turn that had ended
	gen:        u64, // the screen generation
	block_id:   u32, // the last command block that had ended
}

send_mark_of :: proc(r: proto.Act_Result) -> Send_Mark {
	return {finish_seq = r.finish_seq, gen = r.input_gen, block_id = r.block_id}
}

send_mark_text :: proc(m: Send_Mark) -> string {
	return fmt.tprintf("%d.%d.%d", m.finish_seq, m.gen, m.block_id)
}

send_mark_parse :: proc(s: string) -> (m: Send_Mark, ok: bool) {
	parts := strings.split(s, ".", context.temp_allocator)
	if len(parts) != 3 do return {}, false
	m.finish_seq = decimal.parse_u32(parts[0]) or_return
	m.gen = decimal.parse_u64(parts[1]) or_return
	m.block_id = decimal.parse_u32(parts[2]) or_return
	return m, true
}
