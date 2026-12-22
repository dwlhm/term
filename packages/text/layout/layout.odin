package text_layout

// Paragraph & multi-line rich text layout engine built on packages/text/core
// (HarfBuzz/FreeType shaping & fallback), packages/text/bidi (UAX #9),
// packages/text/linebreak (UAX #14), and packages/text/segment (UAX #29).
//
// Invariant: layout_paragraph, layout_hit_test, layout_caret_rect, and
// layout_selection_rects perform zero Odin heap allocations after layout_init,
// returning Error.Capacity rather than silently truncating buffers.

import "base:runtime"
import "core:math"
import "core:unicode/utf8"
import "../bidi"
import "../core"
import lb "../linebreak"
import seg "../segment"

@(private = "file")
DEFAULT_MAX_CODEPOINTS :: 4096
@(private = "file")
DEFAULT_MAX_LINES :: 256
@(private = "file")
DEFAULT_MAX_GLYPHS :: 8192
@(private = "file")
DEFAULT_MAX_RUNS_PER_LINE :: 256

Error :: enum u8 {
	None = 0,
	Invalid_Argument,
	Init_Failed,
	Capacity,
	Core_Error, // underlying text/core error recorded in Layout.last_core_error
}

Align :: enum u8 {
	Start,  // Left for LTR paragraph, Right for RTL paragraph
	Center,
	End,    // Right for LTR paragraph, Left for RTL paragraph
	Left,
	Right,
}

Base_Direction :: enum u8 {
	Auto, // UAX #9 P2-P3 (defaults to LTR if no strong character)
	LTR,
	RTL,
}

// Span assigns a Style and caller user_id to UTF-8 byte range [start, end).
Span :: struct {
	start:   int,
	end:     int,
	style:   core.Style,
	user_id: u32,
}

Paragraph_Options :: struct {
	max_width:         f32,            // <= 0 or +Inf = no word wrapping (break only on hard breaks)
	align:             Align,          // default .Start
	base_direction:    Base_Direction, // default .Auto
	line_height_scale: f32,            // 0 uses 1.0
	max_lines:         int,            // 0 = unlimited (infinity); > 0 caps line count; < 0 = Invalid_Argument
	ellipsis:          string,         // optional suffix appended when truncated by max_lines
}

Config :: struct {
	max_codepoints:    int, // 0 uses default (4096)
	max_lines:         int, // 0 uses default (256)
	max_glyphs:        int, // 0 uses default (8192)
	max_runs_per_line: int, // 0 uses default (256)
}

Layout_Glyph :: struct {
	using glyph: core.Glyph, // cluster is a UTF-8 byte offset into the paragraph text
	span_index:  int,
	user_id:     u32,
	rtl:         bool,
}

Visual_Line :: struct {
	start_byte:   int,            // logical UTF-8 byte start in paragraph text
	end_byte:     int,            // logical UTF-8 byte end (excluding trailing hard break)
	raw_end_byte: int,            // logical UTF-8 byte end (including trailing hard break)
	glyphs:       []Layout_Glyph, // visual left-to-right order; x includes alignment x_offset
	x_offset:     f32,
	width:        f32,
	ascent:       f32,
	descent:      f32,
	height:       f32,
	baseline_y:   f32, // y-down baseline from paragraph top (y = 0)
	top_y:        f32, // y-down top of line box
	rtl:          bool,
	truncated:    bool,
}

Rect :: struct {
	x, y, w, h: f32,
}

Hit_Result :: struct {
	byte_offset: int,
	line_index:  int,
	trailing:    bool,
}

@(private = "file")
_Line_Run :: struct {
	start:      int,
	end:        int,
	span_index: int,
	level:      u8,
}

Layout :: struct {
	lines:           []Visual_Line,
	line_count:      int,
	glyphs:          []Layout_Glyph,
	glyph_count:     int,
	width:           f32, // widest visual line width
	height:          f32, // total paragraph height
	base_rtl:        bool,
	text_len:        int,
	text:            string, // non-owning slice from last layout_paragraph call
	last_core_error: core.Error,

	// Reusable scratch buffers allocated once in layout_init.
	levels:          []u8,
	rune_bytes:      []int, // byte offset of each rune; len = max_codepoints + 1
	rune_count:      int,
	bidi_scratch:    bidi.Scratch,
	run_buf:         []_Line_Run,
	run_levels:      []u8,
	run_order:       []i32,
	tmp_glyphs:      []core.Glyph,
	tmp_carets:      []f32,
	allocator:       runtime.Allocator,
}

@(require_results)
layout_init :: proc(l: ^Layout, cfg: Config = {}, allocator := context.allocator) -> Error {
	if l == nil do return .Invalid_Argument
	if cfg.max_codepoints < 0 || cfg.max_lines < 0 || cfg.max_glyphs < 0 || cfg.max_runs_per_line < 0 {
		return .Invalid_Argument
	}

	max_cp := cfg.max_codepoints if cfg.max_codepoints > 0 else DEFAULT_MAX_CODEPOINTS
	max_lines := cfg.max_lines if cfg.max_lines > 0 else DEFAULT_MAX_LINES
	max_glyphs := cfg.max_glyphs if cfg.max_glyphs > 0 else DEFAULT_MAX_GLYPHS
	max_runs := cfg.max_runs_per_line if cfg.max_runs_per_line > 0 else DEFAULT_MAX_RUNS_PER_LINE

	l^ = Layout{allocator = allocator}

	e1, e2, e3, e4, e5, e6, e7, e8, e9, e10: runtime.Allocator_Error
	l.lines, e1 = make([]Visual_Line, max_lines, allocator)
	l.glyphs, e2 = make([]Layout_Glyph, max_glyphs, allocator)
	l.levels, e3 = make([]u8, max_cp, allocator)
	l.rune_bytes, e4 = make([]int, max_cp + 1, allocator)
	e5 = bidi.scratch_init(&l.bidi_scratch, max_cp, allocator)
	l.run_buf, e6 = make([]_Line_Run, max_runs, allocator)
	l.run_levels, e7 = make([]u8, max_runs, allocator)
	l.run_order, e8 = make([]i32, max_runs, allocator)
	l.tmp_glyphs, e9 = make([]core.Glyph, max_glyphs, allocator)
	l.tmp_carets, e10 = make([]f32, max_cp + 1, allocator)
	if e1 != nil || e2 != nil || e3 != nil || e4 != nil || e5 != nil ||
	   e6 != nil || e7 != nil || e8 != nil || e9 != nil || e10 != nil {
		layout_destroy(l)
		return .Init_Failed
	}
	return .None
}

layout_destroy :: proc(l: ^Layout) {
	if l == nil do return
	delete(l.lines, l.allocator)
	delete(l.glyphs, l.allocator)
	delete(l.levels, l.allocator)
	delete(l.rune_bytes, l.allocator)
	bidi.scratch_destroy(&l.bidi_scratch, l.allocator)
	delete(l.run_buf, l.allocator)
	delete(l.run_levels, l.allocator)
	delete(l.run_order, l.allocator)
	delete(l.tmp_glyphs, l.allocator)
	delete(l.tmp_carets, l.allocator)
	l^ = {}
}

// layout_lines returns the finalized visual lines of the last layout_paragraph call.
layout_lines :: proc(l: ^Layout) -> []Visual_Line {
	if l == nil do return nil
	return l.lines[:l.line_count]
}

@(require_results)
layout_paragraph :: proc(
	l: ^Layout,
	lib: ^core.Library,
	text: string,
	spans: []Span,
	opts: Paragraph_Options = {},
) -> Error {
	if l == nil || lib == nil || len(spans) == 0 do return .Invalid_Argument
	if math.is_nan(opts.max_width) || opts.max_lines < 0 {
		return .Invalid_Argument
	}
	if opts.line_height_scale < 0 || math.is_nan(opts.line_height_scale) || math.is_inf(opts.line_height_scale) {
		return .Invalid_Argument
	}

	// Validate spans cover 0..len(text) contiguously.
	if len(text) > 0 {
		if spans[0].start != 0 || spans[len(spans) - 1].end != len(text) {
			return .Invalid_Argument
		}
		for s, i in spans {
			if s.start >= s.end do return .Invalid_Argument
			if i > 0 && s.start != spans[i - 1].end do return .Invalid_Argument
		}
	}

	l.line_count = 0
	l.glyph_count = 0
	l.width = 0
	l.height = 0
	l.text_len = len(text)
	l.text = text
	l.last_core_error = .None

	lh_scale := opts.line_height_scale if opts.line_height_scale > 0 else 1.0
	wrap_enabled := opts.max_width > 0 && !math.is_inf(opts.max_width)

	// Empty paragraph: emit 1 empty Visual_Line with the first span's metrics.
	if len(text) == 0 {
		if len(l.lines) < 1 do return .Capacity
		fm, ferr := core.face_metrics(lib, spans[0].style)
		if ferr != .None {
			l.last_core_error = ferr
			return .Core_Error
		}
		base_rtl := opts.base_direction == .RTL
		l.base_rtl = base_rtl
		h := fm.line_height * lh_scale
		l.lines[0] = Visual_Line{
			start_byte   = 0,
			end_byte     = 0,
			raw_end_byte = 0,
			glyphs       = l.glyphs[:0],
			x_offset     = 0,
			width        = 0,
			ascent       = fm.ascent,
			descent      = fm.descent,
			height       = h,
			baseline_y   = fm.ascent + (h - (fm.ascent - fm.descent)) * 0.5,
			top_y        = 0,
			rtl          = base_rtl,
		}
		l.line_count = 1
		l.height = h
		return .None
	}

	// Build rune byte-offset table and resolve UAX #9 bidi levels.
	r_count := 0
	for off := 0; off < len(text); {
		if r_count >= len(l.levels) do return .Capacity
		l.rune_bytes[r_count] = off
		_, w := utf8.decode_rune_in_string(text[off:])
		off += w
		r_count += 1
	}
	l.rune_bytes[r_count] = len(text)
	l.rune_count = r_count

	bidi_dir: bidi.Direction
	switch opts.base_direction {
	case .Auto: bidi_dir = .Auto_LTR
	case .LTR:  bidi_dir = .LTR
	case .RTL:  bidi_dir = .RTL
	}
	_, resolved_base, bidi_ok := bidi.bidi_levels(text, bidi_dir, l.levels[:r_count], &l.bidi_scratch)
	if !bidi_ok do return .Capacity
	l.base_rtl = (resolved_base & 1) != 0

	// Walk hard lines (separated by mandatory UAX #14 breaks), wrapping each
	// hard line into visual lines.
	it := lb.iterator_make(text)
	line_start := 0
	cur_width: f32 = 0
	cur_end := 0
	has_content := false
	truncated := false
	ended_with_hard_break := false

	for pos, kind in lb.iterator_next(&it) {
		seg_start := cur_end if has_content else line_start
		seg_end := pos
		is_mandatory := kind == .Mandatory
		hard_end := seg_end
		if is_mandatory {
			seg_end = _strip_trailing_hard_break(text, line_start, seg_end)
		}

		// Measure the candidate segment [seg_start..seg_end).
		seg_w, seg_trim_w, merr := _measure_segment(l, lib, text, spans, seg_start, seg_end)
		if merr != .None do return merr

		if !wrap_enabled {
			cur_end = seg_end
			cur_width += seg_w
			has_content = true
		} else {
			if !has_content {
				// First segment on an empty line: if it fits (ignoring trailing space), take it.
				if seg_trim_w <= opts.max_width || seg_start == seg_end {
					cur_end = seg_end
					cur_width = seg_w
					has_content = true
				} else {
					// Emergency grapheme-level wrap for an over-long unbreakable token.
					g_pos := seg_start
					for g_pos < seg_end {
						next_end, next_w, gerr := _fit_graphemes(l, lib, text, spans, g_pos, seg_end, opts.max_width)
						if gerr != .None do return gerr
						if next_end < seg_end {
							if opts.max_lines > 0 && l.line_count + 1 >= opts.max_lines {
								eerr := _emit_visual_line(l, lib, text, spans, g_pos, next_end, next_end, lh_scale, opts, true)
								if eerr != .None do return eerr
								truncated = true
								break
							}
							eerr := _emit_visual_line(l, lib, text, spans, g_pos, next_end, next_end, lh_scale, opts, false)
							if eerr != .None do return eerr
							g_pos = next_end
							line_start = g_pos
						} else {
							line_start = g_pos
							cur_end = next_end
							cur_width = next_w
							has_content = true
							break
						}
					}
					if truncated do break
				}
			} else if cur_width + seg_trim_w <= opts.max_width {
				cur_end = seg_end
				cur_width += seg_w
				has_content = true
			} else {
				// Current line is full; flush [line_start..cur_end) and start a new line.
				if opts.max_lines > 0 && l.line_count + 1 >= opts.max_lines {
					err := _emit_visual_line(l, lib, text, spans, line_start, cur_end, cur_end, lh_scale, opts, true)
					if err != .None do return err
					truncated = true
					break
				}
				err := _emit_visual_line(l, lib, text, spans, line_start, cur_end, cur_end, lh_scale, opts, false)
				if err != .None do return err

				line_start = seg_start
				cur_end = seg_start
				cur_width = 0
				has_content = false

				// Place [seg_start..seg_end) onto the fresh line (with grapheme fallback if still too wide).
				if seg_trim_w <= opts.max_width || seg_start == seg_end {
					cur_end = seg_end
					cur_width = seg_w
					has_content = true
				} else {
					g_pos := seg_start
					for g_pos < seg_end {
						next_end, next_w, gerr := _fit_graphemes(l, lib, text, spans, g_pos, seg_end, opts.max_width)
						if gerr != .None do return gerr
						if next_end < seg_end {
							if opts.max_lines > 0 && l.line_count + 1 >= opts.max_lines {
								eerr := _emit_visual_line(l, lib, text, spans, g_pos, next_end, next_end, lh_scale, opts, true)
								if eerr != .None do return eerr
								truncated = true
								break
							}
							eerr := _emit_visual_line(l, lib, text, spans, g_pos, next_end, next_end, lh_scale, opts, false)
							if eerr != .None do return eerr
							g_pos = next_end
							line_start = g_pos
						} else {
							line_start = g_pos
							cur_end = next_end
							cur_width = next_w
							has_content = true
							break
						}
					}
					if truncated do break
				}
			}
		}

		if is_mandatory {
			has_more := hard_end < len(text)
			is_last_allowed := opts.max_lines > 0 && l.line_count + 1 >= opts.max_lines && has_more
			err := _emit_visual_line(l, lib, text, spans, line_start, cur_end, hard_end, lh_scale, opts, is_last_allowed)
			if err != .None do return err
			if is_last_allowed {
				truncated = true
				break
			}
			ended_with_hard_break = hard_end > cur_end
			line_start = hard_end
			cur_end = hard_end
			cur_width = 0
			has_content = false
		}
	}

	// Trailing hard break at end of text (e.g. "hello\n") produces a final empty line
	// unless capped by max_lines.
	if !truncated && ended_with_hard_break && (opts.max_lines == 0 || l.line_count < opts.max_lines) {
		err := _emit_visual_line(l, lib, text, spans, len(text), len(text), len(text), lh_scale, opts, false)
		if err != .None do return err
	}

	// Apply horizontal alignment and stack line boxes vertically (y-down).
	max_w: f32 = 0
	for i in 0 ..< l.line_count {
		if l.lines[i].width > max_w do max_w = l.lines[i].width
	}
	l.width = max_w

	container_w := opts.max_width if wrap_enabled else max_w
	eff_align := opts.align
	if eff_align == .Start {
		eff_align = .Right if l.base_rtl else .Left
	} else if eff_align == .End {
		eff_align = .Left if l.base_rtl else .Right
	}

	y: f32 = 0
	for i in 0 ..< l.line_count {
		ln := &l.lines[i]
		x_off: f32 = 0
		switch eff_align {
		case .Left, .Start:
			x_off = 0
		case .Center:
			x_off = max(0, (container_w - ln.width) * 0.5)
		case .Right, .End:
			x_off = max(0, container_w - ln.width)
		}
		ln.x_offset = x_off
		if x_off != 0 {
			for &g in ln.glyphs {
				g.x += x_off
			}
		}
		ln.top_y = y
		leading := ln.height - (ln.ascent - ln.descent)
		ln.baseline_y = y + leading * 0.5 + ln.ascent
		y += ln.height
	}
	l.height = y
	return .None
}

// layout_hit_test maps a paragraph-local point (x, y) (y growing downward from
// paragraph top) to the nearest UTF-8 byte offset and visual line index.
layout_hit_test :: proc(l: ^Layout, x, y: f32) -> Hit_Result {
	if l == nil || l.line_count == 0 do return {}

	line_idx := l.line_count - 1
	if y < 0 {
		line_idx = 0
	} else {
		for i in 0 ..< l.line_count {
			ln := &l.lines[i]
			if y < ln.top_y + ln.height {
				line_idx = i
				break
			}
		}
	}

	ln := &l.lines[line_idx]
	if len(ln.glyphs) == 0 {
		return Hit_Result{byte_offset = ln.start_byte, line_index = line_idx, trailing = false}
	}

	// Before the left edge of the line's glyphs.
	if x <= ln.x_offset {
		first := ln.glyphs[0]
		if first.rtl {
			return Hit_Result{byte_offset = _cluster_end_byte(l.text, int(first.cluster), ln.end_byte), line_index = line_idx, trailing = true}
		}
		return Hit_Result{byte_offset = int(first.cluster), line_index = line_idx, trailing = false}
	}

	// Walk visual clusters left-to-right.
	pen_x := ln.x_offset
	gi := 0
	for gi < len(ln.glyphs) {
		g0 := ln.glyphs[gi]
		cluster := int(g0.cluster)
		rtl := g0.rtl
		adv: f32 = 0
		for gi < len(ln.glyphs) && int(ln.glyphs[gi].cluster) == cluster && ln.glyphs[gi].rtl == rtl {
			adv += ln.glyphs[gi].x_advance
			gi += 1
		}
		x_end := pen_x + adv
		if x < x_end {
			mid := pen_x + adv * 0.5
			c_end := _cluster_end_byte(l.text, cluster, ln.end_byte)
			if !rtl {
				if x >= mid {
					return Hit_Result{byte_offset = c_end, line_index = line_idx, trailing = true}
				}
				return Hit_Result{byte_offset = cluster, line_index = line_idx, trailing = false}
			} else {
				// RTL: right half is logical start (cluster), left half is logical end (c_end).
				if x >= mid {
					return Hit_Result{byte_offset = cluster, line_index = line_idx, trailing = false}
				}
				return Hit_Result{byte_offset = c_end, line_index = line_idx, trailing = true}
			}
		}
		pen_x = x_end
	}

	// Past the right edge of the line's glyphs.
	last := ln.glyphs[len(ln.glyphs) - 1]
	if last.rtl {
		return Hit_Result{byte_offset = int(last.cluster), line_index = line_idx, trailing = false}
	}
	return Hit_Result{byte_offset = _cluster_end_byte(l.text, int(last.cluster), ln.end_byte), line_index = line_idx, trailing = true}
}

// layout_caret_rect returns a zero-width vertical caret Rect at byte_offset.
layout_caret_rect :: proc(l: ^Layout, byte_offset: int) -> Rect {
	if l == nil || l.line_count == 0 do return {}
	b := clamp(byte_offset, 0, l.text_len)

	// Find the visual line containing b.
	line_idx := l.line_count - 1
	for i in 0 ..< l.line_count {
		ln := &l.lines[i]
		if b <= ln.end_byte || (b < ln.raw_end_byte && i == l.line_count - 1) {
			line_idx = i
			break
		}
		if b < ln.raw_end_byte {
			line_idx = i
			break
		}
	}
	ln := &l.lines[line_idx]
	if len(ln.glyphs) == 0 {
		return Rect{x = ln.x_offset, y = ln.top_y, w = 0, h = ln.height}
	}

	// Walk visual clusters to find the cluster containing or matching b.
	pen_x := ln.x_offset
	gi := 0
	for gi < len(ln.glyphs) {
		g0 := ln.glyphs[gi]
		cluster := int(g0.cluster)
		rtl := g0.rtl
		adv: f32 = 0
		for gi < len(ln.glyphs) && int(ln.glyphs[gi].cluster) == cluster && ln.glyphs[gi].rtl == rtl {
			adv += ln.glyphs[gi].x_advance
			gi += 1
		}
		c_end := _cluster_end_byte(l.text, cluster, ln.end_byte)
		if b == cluster {
			cx := (pen_x + adv) if rtl else pen_x
			return Rect{x = cx, y = ln.top_y, w = 0, h = ln.height}
		}
		if b > cluster && b < c_end {
			// Interior of a multi-byte/ligature cluster: interpolate linearly.
			t := f32(b - cluster) / f32(c_end - cluster)
			cx := (pen_x + adv * (1.0 - t)) if rtl else (pen_x + adv * t)
			return Rect{x = cx, y = ln.top_y, w = 0, h = ln.height}
		}
		if b == c_end && b == ln.end_byte {
			cx := pen_x if rtl else (pen_x + adv)
			return Rect{x = cx, y = ln.top_y, w = 0, h = ln.height}
		}
		pen_x += adv
	}

	// Fallback: visual end of line according to paragraph direction.
	cx := ln.x_offset if ln.rtl else (ln.x_offset + ln.width)
	return Rect{x = cx, y = ln.top_y, w = 0, h = ln.height}
}

// layout_selection_rects writes visual highlight rectangles for UTF-8 byte range
// [start_byte, end_byte) into out and returns the populated slice. Adjacent
// visual clusters on the same line are merged into one rectangle; mixed LTR/RTL
// selections produce separate rectangles per contiguous visual run.
layout_selection_rects :: proc(l: ^Layout, start_byte, end_byte: int, out: []Rect) -> []Rect {
	if l == nil || l.line_count == 0 || len(out) == 0 do return out[:0]
	lo := clamp(min(start_byte, end_byte), 0, l.text_len)
	hi := clamp(max(start_byte, end_byte), 0, l.text_len)
	if lo == hi do return out[:0]

	count := 0
	for i in 0 ..< l.line_count {
		ln := &l.lines[i]
		if hi <= ln.start_byte || lo >= ln.raw_end_byte do continue

		pen_x := ln.x_offset
		gi := 0
		has_run := false
		run_x0: f32 = 0
		run_x1: f32 = 0

		for gi < len(ln.glyphs) {
			g0 := ln.glyphs[gi]
			cluster := int(g0.cluster)
			rtl := g0.rtl
			adv: f32 = 0
			for gi < len(ln.glyphs) && int(ln.glyphs[gi].cluster) == cluster && ln.glyphs[gi].rtl == rtl {
				adv += ln.glyphs[gi].x_advance
				gi += 1
			}
			c_end := _cluster_end_byte(l.text, cluster, ln.end_byte)
			selected := cluster < hi && c_end > lo
			if selected {
				if !has_run {
					run_x0 = pen_x
					run_x1 = pen_x + adv
					has_run = true
				} else {
					run_x1 = pen_x + adv
				}
			} else if has_run {
				if count < len(out) {
					out[count] = Rect{x = run_x0, y = ln.top_y, w = run_x1 - run_x0, h = ln.height}
					count += 1
				}
				has_run = false
			}
			pen_x += adv
		}
		if has_run && count < len(out) {
			out[count] = Rect{x = run_x0, y = ln.top_y, w = run_x1 - run_x0, h = ln.height}
			count += 1
		}
	}
	return out[:count]
}

// -------------------------------------------------------------------------
// Internal helpers
// -------------------------------------------------------------------------

@(private = "file")
_cluster_end_byte :: proc(text: string, cluster: int, line_end: int) -> int {
	if cluster >= line_end do return line_end
	next := seg.grapheme_next(text, cluster)
	return min(next, line_end)
}

@(private = "file")
_strip_trailing_hard_break :: proc(text: string, start, end: int) -> int {
	e := end
	if e > start && text[e - 1] == '\n' {
		e -= 1
		if e > start && text[e - 1] == '\r' do e -= 1
		return e
	}
	if e > start && text[e - 1] == '\r' {
		return e - 1
	}
	// UTF-8 NEL (U+0085: C2 85), LS (U+2028: E2 80 A8), PS (U+2029: E2 80 A9).
	if e - start >= 2 && text[e - 2] == 0xC2 && text[e - 1] == 0x85 {
		return e - 2
	}
	if e - start >= 3 && text[e - 3] == 0xE2 && text[e - 2] == 0x80 && (text[e - 1] == 0xA8 || text[e - 1] == 0xA9) {
		return e - 3
	}
	return e
}

@(private = "file")
_trim_trailing_spaces :: proc(text: string, start, end: int) -> int {
	e := end
	for e > start && text[e - 1] == ' ' {
		e -= 1
	}
	return e
}

// _rune_index_for_byte finds the rune index at byte offset `b` via binary search.
@(private = "file")
_rune_index_for_byte :: proc(l: ^Layout, b: int) -> int {
	lo := 0
	hi := l.rune_count
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if l.rune_bytes[mid] < b {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// _span_index_for_byte returns the span containing byte offset `b`.
@(private = "file")
_span_index_for_byte :: proc(spans: []Span, b: int) -> int {
	lo := 0
	hi := len(spans) - 1
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if spans[mid].end <= b {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// _effective_level returns the bidi level at rune index r_idx, resolving
// LEVEL_REMOVED (X9) to the nearest surrounding level or paragraph base level.
@(private = "file")
_effective_level :: proc(l: ^Layout, r_idx: int) -> u8 {
	if r_idx < 0 || r_idx >= l.rune_count do return 1 if l.base_rtl else 0
	lvl := l.levels[r_idx]
	if lvl != bidi.LEVEL_REMOVED do return lvl
	for i := r_idx - 1; i >= 0; i -= 1 {
		if l.levels[i] != bidi.LEVEL_REMOVED do return l.levels[i]
	}
	return 1 if l.base_rtl else 0
}

// _itemize_range splits [start..end) into maximal runs of constant (span_index, bidi_level).
@(private = "file")
_itemize_range :: proc(l: ^Layout, spans: []Span, start, end: int) -> (count: int, err: Error) {
	if start >= end do return 0, .None
	r_idx := _rune_index_for_byte(l, start)
	sp_idx := _span_index_for_byte(spans, start)

	pos := start
	for pos < end {
		for sp_idx + 1 < len(spans) && spans[sp_idx].end <= pos {
			sp_idx += 1
		}
		lvl := _effective_level(l, r_idx)
		run_start := pos
		sp_end := min(spans[sp_idx].end, end)

		for pos < sp_end {
			r_next_byte := l.rune_bytes[r_idx + 1]
			next_lvl := _effective_level(l, r_idx)
			if next_lvl != lvl do break
			pos = r_next_byte
			r_idx += 1
		}
		if count >= len(l.run_buf) do return 0, .Capacity
		l.run_buf[count] = _Line_Run{
			start      = run_start,
			end        = pos,
			span_index = sp_idx,
			level      = lvl,
		}
		count += 1
	}
	return count, .None
}

// _measure_segment measures the shaped width of [start..end) and of its
// trailing-space-trimmed prefix [start..trim_end).
@(private = "file")
_measure_segment :: proc(
	l: ^Layout,
	lib: ^core.Library,
	text: string,
	spans: []Span,
	start, end: int,
) -> (full_w, trim_w: f32, err: Error) {
	if start >= end do return 0, 0, .None
	trim_end := _trim_trailing_spaces(text, start, end)

	n_runs, ierr := _itemize_range(l, spans, start, end)
	if ierr != .None do return 0, 0, ierr

	for i in 0 ..< n_runs {
		run := l.run_buf[i]
		st := spans[run.span_index].style
		st.direction = .RTL if (run.level & 1) != 0 else .LTR
		shaped, serr := core.shape_line(lib, text[run.start:run.end], st, l.tmp_glyphs, l.tmp_carets)
		if serr != .None {
			l.last_core_error = serr
			return 0, 0, .Core_Error
		}
		full_w += shaped.width
		if run.end <= trim_end {
			trim_w += shaped.width
		} else if run.start < trim_end {
			t_shaped, terr := core.shape_line(lib, text[run.start:trim_end], st, l.tmp_glyphs, l.tmp_carets)
			if terr != .None {
				l.last_core_error = terr
				return 0, 0, .Core_Error
			}
			trim_w += t_shaped.width
		}
	}
	return full_w, trim_w, .None
}

// _fit_graphemes finds the longest grapheme-aligned prefix of [start..end)
// whose shaped width fits in max_width (always advancing by at least 1 grapheme).
@(private = "file")
_fit_graphemes :: proc(
	l: ^Layout,
	lib: ^core.Library,
	text: string,
	spans: []Span,
	start, end: int,
	max_width: f32,
) -> (fit_end: int, fit_w: f32, err: Error) {
	first_end := min(seg.grapheme_next(text, start), end)
	w, _, merr := _measure_segment(l, lib, text, spans, start, first_end)
	if merr != .None do return 0, 0, merr
	fit_end = first_end
	fit_w = w

	for fit_end < end {
		next_end := min(seg.grapheme_next(text, fit_end), end)
		nw, _, nerr := _measure_segment(l, lib, text, spans, start, next_end)
		if nerr != .None do return 0, 0, nerr
		if nw > max_width do break
		fit_end = next_end
		fit_w = nw
	}
	return fit_end, fit_w, .None
}

// _emit_visual_line shapes and reorders [start..end) into a finalized
// Visual_Line in l.lines[l.line_count].
@(private = "file")
_emit_visual_line :: proc(
	l: ^Layout,
	lib: ^core.Library,
	text: string,
	spans: []Span,
	start, end, raw_end: int,
	lh_scale: f32,
	opts: Paragraph_Options,
	truncated: bool,
) -> Error {
	if l.line_count >= len(l.lines) do return .Capacity

	eff_end := end
	use_ellipsis := truncated && len(opts.ellipsis) > 0
	ellipsis_style := spans[_span_index_for_byte(spans, max(start, min(end, len(text) - 1)))].style
	ellipsis_w: f32 = 0

	if use_ellipsis {
		el_st := ellipsis_style
		el_st.direction = .RTL if l.base_rtl else .LTR
		el_line, el_err := core.shape_line(lib, opts.ellipsis, el_st, l.tmp_glyphs, l.tmp_carets)
		if el_err != .None {
			l.last_core_error = el_err
			return .Core_Error
		}
		ellipsis_w = el_line.width
		if opts.max_width > 0 && !math.is_inf(opts.max_width) {
			budget := max(0, opts.max_width - ellipsis_w)
			for eff_end > start {
				w, _, merr := _measure_segment(l, lib, text, spans, start, eff_end)
				if merr != .None do return merr
				if w <= budget do break
				eff_end = seg.grapheme_prev(text, eff_end)
			}
		}
	}

	glyph_start := l.glyph_count
	pen_x: f32 = 0
	max_ascent: f32 = 0
	min_descent: f32 = 0
	max_line_h: f32 = 0
	has_metrics := false

	if start < eff_end {
		n_runs, ierr := _itemize_range(l, spans, start, eff_end)
		if ierr != .None do return ierr

		for i in 0 ..< n_runs {
			l.run_levels[i] = l.run_buf[i].level
		}
		ord_count, ord_ok := bidi.bidi_reorder(l.run_levels[:n_runs], l.run_order[:n_runs])
		if !ord_ok do return .Capacity

		for vi in 0 ..< ord_count {
			run := l.run_buf[l.run_order[vi]]
			sp := spans[run.span_index]
			st := sp.style
			is_rtl := (run.level & 1) != 0
			st.direction = .RTL if is_rtl else .LTR

			shaped, serr := core.shape_line(lib, text[run.start:run.end], st, l.tmp_glyphs, l.tmp_carets)
			if serr != .None {
				l.last_core_error = serr
				return .Core_Error
			}
			if !has_metrics {
				max_ascent = shaped.ascent
				min_descent = shaped.descent
				max_line_h = shaped.line_height
				has_metrics = true
			} else {
				max_ascent = max(max_ascent, shaped.ascent)
				min_descent = min(min_descent, shaped.descent)
				max_line_h = max(max_line_h, shaped.line_height)
			}

			if l.glyph_count + len(shaped.glyphs) > len(l.glyphs) do return .Capacity
			for g in shaped.glyphs {
				lg := g
				lg.x += pen_x
				lg.cluster += u32(run.start)
				l.glyphs[l.glyph_count] = Layout_Glyph{
					glyph      = lg,
					span_index = run.span_index,
					user_id    = sp.user_id,
					rtl        = is_rtl,
				}
				l.glyph_count += 1
			}
			pen_x += shaped.width
		}
	}

	if use_ellipsis {
		el_sp_idx := _span_index_for_byte(spans, max(start, min(eff_end, len(text) - 1)))
		el_sp := spans[el_sp_idx]
		el_st := el_sp.style
		el_st.direction = .RTL if l.base_rtl else .LTR
		el_line, el_err := core.shape_line(lib, opts.ellipsis, el_st, l.tmp_glyphs, l.tmp_carets)
		if el_err != .None {
			l.last_core_error = el_err
			return .Core_Error
		}
		if !has_metrics {
			max_ascent = el_line.ascent
			min_descent = el_line.descent
			max_line_h = el_line.line_height
			has_metrics = true
		} else {
			max_ascent = max(max_ascent, el_line.ascent)
			min_descent = min(min_descent, el_line.descent)
			max_line_h = max(max_line_h, el_line.line_height)
		}
		if l.glyph_count + len(el_line.glyphs) > len(l.glyphs) do return .Capacity
		for g in el_line.glyphs {
			lg := g
			lg.x += pen_x
			lg.cluster = u32(eff_end)
			l.glyphs[l.glyph_count] = Layout_Glyph{
				glyph      = lg,
				span_index = el_sp_idx,
				user_id    = el_sp.user_id,
				rtl        = l.base_rtl,
			}
			l.glyph_count += 1
		}
		pen_x += el_line.width
	}

	if !has_metrics {
		sp_idx := _span_index_for_byte(spans, min(start, len(text) - 1))
		fm, ferr := core.face_metrics(lib, spans[sp_idx].style)
		if ferr != .None {
			l.last_core_error = ferr
			return .Core_Error
		}
		max_ascent = fm.ascent
		min_descent = fm.descent
		max_line_h = fm.line_height
	}

	l.lines[l.line_count] = Visual_Line{
		start_byte   = start,
		end_byte     = eff_end,
		raw_end_byte = raw_end,
		glyphs       = l.glyphs[glyph_start:l.glyph_count],
		width        = pen_x,
		ascent       = max_ascent,
		descent      = min_descent,
		height       = max_line_h * lh_scale,
		rtl          = l.base_rtl,
		truncated    = truncated,
	}
	l.line_count += 1
	return .None
}
