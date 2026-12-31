package headless

// Command blocks: the output of each command (OSC 133 C to its finish) or
// of each program the shell started (a foreground process group), as the
// lines that scroll off and the rows left on screen when it ends. The
// engine sends them as Block outputs: a Partial when the open block reaches
// BLOCK_CAP_LINES or BLOCK_CAP_BYTES (a line cut there is open at its end,
// cont_tail, and continued by the next event, cont_head), a Complete when
// it finishes, and a Clear when the scrollback is cleared. A full-screen
// program's block (the alternate screen) carries no lines.

import "base:runtime"
import "core:unicode/utf8"
import terminal "../vt"
import grid "../vt/grid"
import parser "../vt/parser"
import proto "../session_wire"

BLOCK_CAP_BYTES      :: 64 * 1024
BLOCK_CAP_LINES      :: 4096
BLOCK_INIT_TEXT_CAP  :: 64 * 1024
BLOCK_INIT_SPANS_CAP :: 512
BLOCK_INIT_LINE_CAP  :: 256

// BLOCK_COMMAND_MAX: the command line a block keeps.
BLOCK_COMMAND_MAX :: 1024

// Block: one block's output, as lines that went to the scrollback.
Block :: struct {
	event: proto.Block_Event, // lines and strings in the outputs' memory
}

Line_Span :: struct {
	start: int,
	len:   int,
}

Command_Block :: struct {
	active:         bool,
	id:             u32,
	source:         proto.Block_Source,
	started_ns:     i64,
	alt:            bool,
	cont_head:      bool,
	has_prompt_pos: bool,
	prompt_line:    i64,
	prompt_col:     int,
	cmd_start_line: i64,
	cmd_start_col:  int,
	cmd_buf:        [BLOCK_COMMAND_MAX]u8,
	cmd_len:        int,
	cmd_out_buf:    [proto.ROW_COMMAND_MAX]u8,
	cwd_buf:        [CWD_MAX]u8,
	cwd_len:        int,
	text:           [dynamic]u8,
	spans:          [dynamic]Line_Span,
	curr_line:      [dynamic]u8,
	allocator:      runtime.Allocator,
	next_id:        u32, // the last block id handed out
}

block_init :: proc(b: ^Command_Block, allocator: runtime.Allocator) {
	b^ = {allocator = allocator}
	b.text = make([dynamic]u8, 0, BLOCK_INIT_TEXT_CAP, allocator)
	b.spans = make([dynamic]Line_Span, 0, BLOCK_INIT_SPANS_CAP, allocator)
	b.curr_line = make([dynamic]u8, 0, BLOCK_INIT_LINE_CAP, allocator)
}

block_destroy :: proc(b: ^Command_Block) {
	delete(b.text)
	delete(b.spans)
	delete(b.curr_line)
	b^ = {}
}

// block_command: the command of s's running OSC 133 block ("" when none, on
// the alternate screen, or a program's block), sanitized for a session row.
block_command :: proc(s: ^Session) -> string {
	b := &s.block
	if s == nil || !b.active || b.alt || b.source != .Osc133 do return ""
	n := proto.sanitize_command(b.cmd_out_buf[:], string(b.cmd_buf[:b.cmd_len]))
	return string(b.cmd_out_buf[:n])
}

// block_active: a block is open on s.
block_active :: proc(s: ^Session) -> bool {
	return s.block.active
}

// block_last_ended: the id of the last block that ended on s (0 = none).
block_last_ended :: proc(s: ^Session) -> u32 {
	return s.block.next_id - 1 if s.block.active else s.block.next_id
}

@(private)
_block_on_osc133_b :: proc(s: ^Session) {
	if s.sm.pgrp == .Child do return
	b := &s.block
	b.has_prompt_pos = true
	b.prompt_line = s.term.grid.scrolled + i64(s.term.parser.cursor.row)
	b.prompt_col = s.term.parser.cursor.col
	b.cmd_len = 0
}

// _block_on_osc133_c: the command is the line the shell reported (133;C
// cmdline/cmdline_url, 633;E) when it reported one, else the text between
// 133;B and here on the screen.
@(private)
_block_on_osc133_c :: proc(e: ^Engine, s: ^Session) {
	b := &s.block
	if b.active do return
	if line := model_shell_command(s); len(line) > 0 {
		b.has_prompt_pos = false
		b.cmd_len = copy(b.cmd_buf[:], line)
	} else {
		_extract_cmd_text(s)
	}
	_block_start(e, s, .Osc133)
}

@(private)
_block_start :: proc(e: ^Engine, s: ^Session, source: proto.Block_Source) {
	b := &s.block
	if b.active do return
	b.next_id += 1
	b.active, b.id, b.source = true, b.next_id, source
	b.started_ns = e.now
	b.alt = s.term.parser.in_alt_screen
	_reset_buffers(b)
	b.cmd_start_line = s.term.grid.scrolled + i64(s.term.parser.cursor.row)
	b.cmd_start_col = s.term.parser.cursor.col
	b.cwd_len = copy(b.cwd_buf[:], model_cwd(s))
}

@(private)
_block_on_retire :: proc(e: ^Engine, s: ^Session, row: ^grid.Row, line: i64) {
	b := &s.block
	if !b.active || b.alt || line < b.cmd_start_line do return
	_append_row_cells(e, s, row, b.cmd_start_col if line == b.cmd_start_line else 0, -1)
}

@(private)
_block_on_clear :: proc(e: ^Engine, s: ^Session, mode: int) {
	if mode != parser.CLEAR_HISTORY && mode != parser.CLEAR_ALL do return // the scrollback went
	_emit(e, s, {session_id = s.term.session_id, kind = .Clear}, false)
	if s.block.active do _reset_buffers(&s.block)
	s.block.cont_head = false
}

@(private)
_block_on_alt :: proc(e: ^Engine, s: ^Session, enter: bool) {
	if !enter do return
	if !s.block.active do _block_start(e, s, .Pgrp)
	s.block.alt = true
	_reset_buffers(&s.block)
}

// _block_finish ends s's open block with how its command or program ended.
@(private)
_block_finish :: proc(e: ^Engine, s: ^Session, step: State_Step) {
	b := &s.block
	if !b.active do return
	if !b.alt do _gather_remaining_rows(e, s)
	ev := _event(e, s, .Complete)
	ev.has_exit_code, ev.exit_code, ev.status = step.has_code, step.finish_code, step.finish_status
	ev.alt = b.alt
	_emit(e, s, ev, !b.alt)
	_reset_buffers(b)
	b.active, b.alt, b.cont_head = false, false, false
	b.cmd_len = 0
}

@(private = "file")
_event :: proc(e: ^Engine, s: ^Session, kind: proto.Block_Kind) -> proto.Block_Event {
	b := &s.block
	return {
		session_id = s.term.session_id,
		block_id   = b.id,
		kind       = kind,
		source     = b.source,
		command    = string(b.cmd_buf[:b.cmd_len]),
		cwd        = string(b.cwd_buf[:b.cwd_len]),
		started_ns = b.started_ns,
		ended_ns   = e.now,
		cont_head  = b.cont_head,
	}
}

// _emit queues ev (with the block's lines when with_lines), copied into the
// outputs' memory. A replay tells no one.
@(private = "file")
_emit :: proc(e: ^Engine, s: ^Session, ev: proto.Block_Event, with_lines: bool) {
	if s.replaying do return
	out := ev
	out.command, out.cwd = _clone(e, ev.command), _clone(e, ev.cwd)
	if with_lines {
		b := &s.block
		lines := make([]string, len(b.spans), _out_allocator(e))
		for span, i in b.spans do lines[i] = _clone(e, string(b.text[span.start:span.start + span.len]))
		out.lines = lines
	}
	append(&e.out, Block{out})
}

@(private = "file")
_emit_partial :: proc(e: ^Engine, s: ^Session, open_tail: bool) {
	b := &s.block
	ev := _event(e, s, .Partial)
	ev.cont_tail = open_tail
	_emit(e, s, ev, true)
	b.cont_head = open_tail
	clear(&b.text)
	clear(&b.spans)
	clear(&b.curr_line)
}

@(private = "file")
_reset_buffers :: proc(b: ^Command_Block) {
	_shrink(&b.text, BLOCK_INIT_TEXT_CAP, b.allocator)
	_shrink(&b.spans, BLOCK_INIT_SPANS_CAP, b.allocator)
	_shrink(&b.curr_line, BLOCK_INIT_LINE_CAP, b.allocator)
}

// _shrink empties buf, giving back what one large block made it grow to.
@(private = "file")
_shrink :: proc(buf: ^[dynamic]$T, init_cap: int, allocator: runtime.Allocator) {
	if cap(buf) > init_cap {
		delete(buf^)
		buf^ = make([dynamic]T, 0, init_cap, allocator)
	} else {
		clear(buf)
	}
}

@(private = "file")
_extract_cmd_text :: proc(s: ^Session) {
	b := &s.block
	if !b.has_prompt_pos do return
	b.has_prompt_pos = false
	g := &s.term.grid
	p := &s.term.parser
	start_r := int(b.prompt_line - g.scrolled)
	cur_r, cur_c := p.cursor.row, p.cursor.col
	end_r := cur_r - 1 if (cur_c == 0 && cur_r > start_r) else cur_r
	start_r = clamp(start_r, -g.history_count, g.row_count - 1)
	end_r = clamp(end_r, start_r, g.row_count - 1)
	b.cmd_len = 0
	for r in start_r ..= end_r {
		row := grid.grid_get_row(g, r)
		if row == nil do continue
		from_col := b.prompt_col if r == start_r else 0
		last := terminal.terminal_row_last_content_col(row)
		if r == cur_r && cur_c > 0 do last = min(last, cur_c - 1)
		if last < from_col do continue
		for col in from_col ..= last {
			cell := row.cells[col]
			if .Wide_Continuation in cell.flags do continue
			buf, n := utf8.encode_rune(cell.char if cell.char != 0 else ' ')
			if b.cmd_len + n <= len(b.cmd_buf) {
				copy(b.cmd_buf[b.cmd_len:], buf[:n])
				b.cmd_len += n
			}
		}
	}
	for b.cmd_len > 0 && b.cmd_buf[b.cmd_len - 1] == ' ' do b.cmd_len -= 1
}

@(private = "file")
_append_row_cells :: proc(e: ^Engine, s: ^Session, row: ^grid.Row, from_col, end_col: int) {
	b := &s.block
	last := terminal.terminal_row_last_content_col(row)
	if end_col >= 0 do last = min(last, end_col - 1)
	if last >= from_col {
		for col in from_col ..= last {
			cell := row.cells[col]
			if .Wide_Continuation in cell.flags do continue
			buf, n := utf8.encode_rune(cell.char if cell.char != 0 else ' ')
			if len(b.text) + len(b.curr_line) + n > BLOCK_CAP_BYTES do _split(e, s)
			append(&b.curr_line, ..buf[:n])
		}
	}
	if !row.wrap do _commit_line(e, s)
}

@(private = "file")
_commit_line :: proc(e: ^Engine, s: ^Session) {
	b := &s.block
	_push_line(b)
	if cap(b.curr_line) > BLOCK_INIT_LINE_CAP {
		delete(b.curr_line)
		b.curr_line = make([dynamic]u8, 0, BLOCK_INIT_LINE_CAP, b.allocator)
	}
	if len(b.spans) >= BLOCK_CAP_LINES || len(b.text) >= BLOCK_CAP_BYTES do _emit_partial(e, s, false)
}

// _split ends the open line here: its last line is open in this partial and
// the next event continues it.
@(private = "file")
_split :: proc(e: ^Engine, s: ^Session) {
	_push_line(&s.block)
	_emit_partial(e, s, true)
}

@(private = "file")
_push_line :: proc(b: ^Command_Block) {
	append(&b.spans, Line_Span{start = len(b.text), len = len(b.curr_line)})
	append(&b.text, ..b.curr_line[:])
	clear(&b.curr_line)
}

@(private = "file")
_gather_remaining_rows :: proc(e: ^Engine, s: ^Session) {
	b := &s.block
	g := &s.term.grid
	p := &s.term.parser
	from_r := clamp(int(b.cmd_start_line - g.scrolled), 0, g.row_count)
	to_r := p.cursor.row + (1 if p.cursor.col > 0 else 0)
	if p.cmd_out.ended do to_r = int(p.cmd_out.end - g.scrolled) + (1 if p.cmd_out.end_col > 0 else 0)
	to_r = clamp(to_r, from_r, g.row_count)
	for r in from_r ..< to_r {
		row := grid.grid_get_row(g, r)
		if row == nil do continue
		from_col := b.cmd_start_col if (g.scrolled + i64(r)) == b.cmd_start_line else 0
		end_col := -1
		if p.cmd_out.ended && r == int(p.cmd_out.end - g.scrolled) && p.cmd_out.end_col > 0 {
			end_col = p.cmd_out.end_col
		} else if r == p.cursor.row && p.cursor.col > 0 {
			end_col = p.cursor.col
		}
		_append_row_cells(e, s, row, from_col, end_col)
	}
	if len(b.curr_line) > 0 do _commit_line(e, s)
}
