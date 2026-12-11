package feature_session_core

import "base:runtime"
import "core:unicode/utf8"
import terminal "../../../packages/vt"
import grid "../../../packages/vt/grid"
import parser "../../../packages/vt/parser"
import proto "../../../packages/session_wire"
import session "../session"

BLOCK_CAP_BYTES      :: 64 * 1024
BLOCK_CAP_LINES      :: 4096
BLOCK_INIT_TEXT_CAP  :: 64 * 1024
BLOCK_INIT_SPANS_CAP :: 512
BLOCK_INIT_LINE_CAP  :: 256

Line_Span :: struct {
	start: int,
	len:   int,
}

Core_Block :: struct {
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
	cmd_buf:        [1024]u8,
	cmd_len:        int,
	cmd_out_buf:    [proto.ROW_COMMAND_MAX]u8,
	cwd_buf:        [512]u8,
	cwd_len:        int,
	text:           [dynamic]u8,
	spans:          [dynamic]Line_Span,
	curr_line:      [dynamic]u8,
	allocator:      runtime.Allocator,
}

core_block_init :: proc(b: ^Core_Block, allocator: runtime.Allocator) {
	b^ = {}
	b.allocator = allocator
	b.text = make([dynamic]u8, 0, BLOCK_INIT_TEXT_CAP, allocator)
	b.spans = make([dynamic]Line_Span, 0, BLOCK_INIT_SPANS_CAP, allocator)
	b.curr_line = make([dynamic]u8, 0, BLOCK_INIT_LINE_CAP, allocator)
}

core_block_reset_buffers :: proc(b: ^Core_Block) {
	if cap(b.text) > BLOCK_INIT_TEXT_CAP {
		delete(b.text)
		b.text = make([dynamic]u8, 0, BLOCK_INIT_TEXT_CAP, b.allocator)
	} else {
		clear(&b.text)
	}
	if cap(b.spans) > BLOCK_INIT_SPANS_CAP {
		delete(b.spans)
		b.spans = make([dynamic]Line_Span, 0, BLOCK_INIT_SPANS_CAP, b.allocator)
	} else {
		clear(&b.spans)
	}
	if cap(b.curr_line) > BLOCK_INIT_LINE_CAP {
		delete(b.curr_line)
		b.curr_line = make([dynamic]u8, 0, BLOCK_INIT_LINE_CAP, b.allocator)
	} else {
		clear(&b.curr_line)
	}
}

core_block_destroy :: proc(b: ^Core_Block) {
	delete(b.text)
	delete(b.spans)
	delete(b.curr_line)
	b^ = {}
}

core_link_on_clear :: proc(user: rawptr, mode: int) {
	l := (^Core_Link)(user)
	if s := core_session_find(l.core, l.id); s != nil {
		core_block_on_clear(l.core, s, mode)
	}
}

core_link_on_alt_screen :: proc(user: rawptr, enter: bool) {
	l := (^Core_Link)(user)
	if s := core_session_find(l.core, l.id); s != nil {
		core_block_on_alt(l.core, s, enter)
	}
}

core_link_on_retire_row :: proc(user: rawptr, row: ^grid.Row, line: i64) {
	l := (^Core_Link)(user)
	if s := core_session_find(l.core, l.id); s != nil {
		core_block_on_retire(l.core, s, row, line)
	}
}

core_block_on_osc133_b :: proc(s: ^Core_Session) {
	if s.sm.pgrp == .Child do return
	p := &s.sess.term.parser
	g := &s.sess.term.grid
	s.block.has_prompt_pos = true
	s.block.prompt_line = g.scrolled + i64(p.cursor.row)
	s.block.prompt_col = p.cursor.col
	s.block.cmd_len = 0
}

// core_block_on_osc133_c: the command is the line the shell reported (133;C
// cmdline/cmdline_url, 633;E) when it reported one, else the text between
// 133;B and here on the screen.
core_block_on_osc133_c :: proc(c: ^Core, s: ^Core_Session) {
	if s.block.active do return
	if line := session.session_shell_command(s.sess); len(line) > 0 {
		s.block.has_prompt_pos = false
		s.block.cmd_len = copy(s.block.cmd_buf[:], line)
	} else {
		_extract_cmd_text(s)
	}
	core_block_start(c, s, .Osc133)
}

core_block_start :: proc(c: ^Core, s: ^Core_Session, source: proto.Block_Source) {
	if s.block.active do return
	s.next_block_id += 1
	b := &s.block
	b.active = true
	b.id = s.next_block_id
	b.source = source
	b.started_ns = c.clock.mono_ns
	b.alt = s.sess.term.parser.in_alt_screen
	core_block_reset_buffers(b)
	b.cmd_start_line = s.sess.term.grid.scrolled + i64(s.sess.term.parser.cursor.row)
	b.cmd_start_col = s.sess.term.parser.cursor.col
	cwd := session.session_get_cwd(s.sess)
	b.cwd_len = copy(b.cwd_buf[:], cwd)
}

core_block_on_retire :: proc(c: ^Core, s: ^Core_Session, row: ^grid.Row, line: i64) {
	b := &s.block
	if !b.active || b.alt || line < b.cmd_start_line do return
	from_col := b.cmd_start_col if line == b.cmd_start_line else 0
	core_block_append_row_cells(c, s, row, from_col, -1)
}

core_block_on_clear :: proc(c: ^Core, s: ^Core_Session, mode: int) {
	if mode != parser.CLEAR_HISTORY && mode != parser.CLEAR_ALL do return // the scrollback went
	ev := proto.Block_Event{
		session_id = s.id,
		block_id   = 0,
		kind       = .Clear,
	}
	core_block_emit(c, s, ev)
	if s.block.active {
		core_block_reset_buffers(&s.block)
	}
	s.block.cont_head = false
}

core_block_on_alt :: proc(c: ^Core, s: ^Core_Session, enter: bool) {
	if enter {
		if !s.block.active {
			core_block_start(c, s, .Pgrp)
		}
		s.block.alt = true
		core_block_reset_buffers(&s.block)
	}
}

@(private = "file")
_extract_cmd_text :: proc(s: ^Core_Session) {
	b := &s.block
	if !b.has_prompt_pos do return
	b.has_prompt_pos = false
	g := &s.sess.term.grid
	p := &s.sess.term.parser
	start_r := int(b.prompt_line - g.scrolled)
	cur_r := p.cursor.row
	cur_c := p.cursor.col
	end_r := cur_r - 1 if (cur_c == 0 && cur_r > start_r) else cur_r
	start_r = clamp(start_r, -g.history_count, g.row_count - 1)
	end_r = clamp(end_r, start_r, g.row_count - 1)
	b.cmd_len = 0

	for r in start_r..=end_r {
		row := grid.grid_get_row(g, r)
		if row == nil do continue
		from_col := b.prompt_col if r == start_r else 0
		last := terminal.terminal_row_last_content_col(row)
		if r == cur_r && cur_c > 0 do last = min(last, cur_c - 1)
		if last < from_col do continue
		for col in from_col..=last {
			cell := row.cells[col]
			if .Wide_Continuation in cell.flags do continue
			ch := cell.char if cell.char != 0 else ' '
			buf, n := utf8.encode_rune(ch)
			if b.cmd_len + n <= len(b.cmd_buf) {
				copy(b.cmd_buf[b.cmd_len:], buf[:n])
				b.cmd_len += n
			}
		}
	}
	for b.cmd_len > 0 && b.cmd_buf[b.cmd_len - 1] == ' ' do b.cmd_len -= 1
}

core_block_append_row_cells :: proc(c: ^Core, s: ^Core_Session, row: ^grid.Row, from_col, end_col: int) {
	b := &s.block
	last := terminal.terminal_row_last_content_col(row)
	if end_col >= 0 do last = min(last, end_col - 1)
	if last >= from_col {
		for col in from_col..=last {
			cell := row.cells[col]
			if .Wide_Continuation in cell.flags do continue
			ch := cell.char if cell.char != 0 else ' '
			buf, n := utf8.encode_rune(ch)
			if len(b.text) + len(b.curr_line) + n > BLOCK_CAP_BYTES do core_block_split(c, s)
			append(&b.curr_line, ..buf[:n])
		}
	}
	if !row.wrap {
		core_block_commit_line(c, s)
	}
}

core_block_commit_line :: proc(c: ^Core, s: ^Core_Session) {
	b := &s.block
	core_block_push_line(s)
	if cap(b.curr_line) > BLOCK_INIT_LINE_CAP {
		delete(b.curr_line)
		b.curr_line = make([dynamic]u8, 0, BLOCK_INIT_LINE_CAP, b.allocator)
	}
	if len(b.spans) >= BLOCK_CAP_LINES || len(b.text) >= BLOCK_CAP_BYTES {
		core_block_emit_partial(c, s, false)
	}
}

// core_block_split ends the open line here: its last line is open in this partial
// and the next event continues it.
core_block_split :: proc(c: ^Core, s: ^Core_Session) {
	core_block_push_line(s)
	core_block_emit_partial(c, s, true)
}

@(private = "file")
core_block_push_line :: proc(s: ^Core_Session) {
	b := &s.block
	start := len(b.text)
	append(&b.text, ..b.curr_line[:])
	append(&b.spans, Line_Span{start = start, len = len(b.curr_line)})
	clear(&b.curr_line)
}
