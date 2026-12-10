package input_encode

// kitty's click_events: a shell that marks its prompt with
// OSC 133;A;click_events=1 (or =2) is sent a click in its prompt as an SGR
// mouse press, without asking for mouse tracking, and moves its cursor there.
//   https://sw.kovidgoyal.net/kitty/shell-integration/ (docs/shell-integration.rst,
//   kitty e970d21f): "kitty will thus send a click event to the shell when the
//   user clicks somewhere in the prompt ... A value of 1 will cause the click
//   events to have absolute y co-ordinates, a value of 2 will cause them to
//   have y-coordinates relative to the top line of the current prompt ... The
//   click event is encoded in the SGR encoding from xterm."
//   kitty/mouse.c move_cursor_to_mouse_if_at_shell_prompt: no event unless the
//   cursor is at a shell prompt (screen_cursor_at_a_shell_prompt: main screen,
//   cursor visible, the nearest prompt line at or above it, primary or
//   secondary, with no command output in between) that starts at or above the
//   clicked line; relative mode subtracts that prompt line; the event is
//   encode_mouse_event_impl(&mpos, SGR_PROTOCOL, 1, PRESS, 0): a left press, no
//   modifiers, 1-based x and y. fish 4.2 sends click_events=1.

import "core:fmt"
import parser "../parser"

Prompt_Click_Modes :: struct {
	click:     u8,   // 0 none, 1 absolute y, 2 y relative to the prompt's top line
	at_prompt: bool, // the cursor is in the shell's open prompt on the main screen
	top:       int,  // 1-based screen row of the nearest prompt line (≤ 0: scrolled off)
}

prompt_click_modes :: proc(p: ^parser.Parser) -> (m: Prompt_Click_Modes) {
	g := p.active_grid
	m.click = p.prompt.click
	m.at_prompt = g != nil && p.prompt.has_line && !p.in_alt_screen && p.cursor.visible &&
		(p.prompt_state == .Prompt || p.prompt_state == .Input)
	if g == nil do return
	line := p.prompt.sec_line if p.prompt.has_sec else p.prompt.line
	m.top = int(line - g.scrolled) + 1
	return
}

// encode_prompt_click renders a plain left press in the prompt as the shell
// asked; ok = false when this click is not one to send it.
encode_prompt_click :: proc(ev: Mouse_Event, m: Prompt_Click_Modes) -> (res: Encoded, ok: bool) {
	if m.click == 0 || !m.at_prompt || ev.kind != .Press || ev.button != .Left || ev.mods != {} do return {}, false
	if ev.row < m.top || ev.col < 1 do return {}, false
	y := ev.row - m.top + 1 if m.click == 2 else ev.row
	res.len = len(fmt.bprintf(res.bytes[:], "\x1b[<0;%d;%dM", ev.col, y))
	return res, true
}
