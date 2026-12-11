package cli

// Condition evaluation and output formatting for `termctl read --until`.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:text/regex"
import "core:time"
import proto "../../../packages/session_wire"
@(private = "package")
_read_rows_match_regex :: proc(rows: []proto.Snap_Row, re: regex.Regular_Expression) -> bool {
	for row in rows {
		line := strings.trim_right(_read_row_to_string(row), " ")
		if _, matched := regex.match(re, line, context.temp_allocator, context.temp_allocator); matched {
			return true
		}
	}
	return false
}

@(private = "package")
_read_row_to_string :: proc(row: proto.Snap_Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	for run in row.runs do strings.write_string(&b, run.text)
	return strings.to_string(b)
}

@(private = "package")
_finish_cli_exit :: proc(has_code: bool, exit_code: i32, status: proto.Finish_Status) -> int {
	if has_code do return int(exit_code)
	if status == .Error do return EXIT_ERROR
	return EXIT_OK
}

@(private = "package")
_row_matches_state_cond :: proc(
	opts: Cli_Read_Options,
	row: proto.Session_Row,
	init_finish_seq: u32,
) -> bool {
	for i in 0 ..< opts.until_count {
		switch opts.untils[i].kind {
		case .Prompt:  if row.state == .Prompt do return true
		case .Running: if row.state == .Running do return true
		case .Blocked: if row.state == .Blocked do return true
		case .Exit:       if row.state == .Exit do return true
		case .Agent_Idle: if row.state == .Idle do return true
		case .Finish:     if row.finish_seq > init_finish_seq do return true
		case .Quiet, .Text:
		}
	}
	return false
}

@(private = "package")
_check_idle_cond :: proc(
	opts: Cli_Read_Options,
	last_activity: time.Time,
) -> (cond: Read_Until_Cond, met: bool) {
	elapsed := time.since(last_activity)
	for i in 0 ..< opts.until_count {
		c := opts.untils[i]
		if c.kind == .Quiet && elapsed >= c.idle_dur {
			return c, true
		}
	}
	return {}, false
}

@(private = "package")
_next_poll_ms :: proc(opts: Cli_Read_Options, start, last_activity: time.Time) -> u32 {
	to_ms: u32 = 500
	if opts.timeout_sec > 0 {
		rem := opts.timeout_sec - time.duration_seconds(time.since(start))
		to_ms = min(to_ms, u32(max(1.0, rem * 1000.0)))
	}
	idle_elapsed := time.since(last_activity)
	for i in 0 ..< opts.until_count {
		c := opts.untils[i]
		if c.kind != .Quiet do continue
		rem_ms := time.duration_milliseconds(c.idle_dur - idle_elapsed)
		to_ms = min(to_ms, u32(max(1.0, rem_ms)))
	}
	return to_ms
}

@(private = "file")
_match_finish :: proc(
	c: Read_Until_Cond,
	snap: ^proto.Snapshot,
	init_finish_seq: u32,
	finish_ev: proto.Finish_Event,
	has_finish_ev: bool,
) -> (m: Until_Match) {
	if has_finish_ev && finish_ev.seq > init_finish_seq {
		return {
			matched       = true,
			cond          = c,
			has_exit      = finish_ev.has_code,
			exit_code     = finish_ev.exit_code,
			cli_exit_code = _finish_cli_exit(finish_ev.has_code, finish_ev.exit_code, finish_ev.status),
		}
	}
	if snap.finish_seq > init_finish_seq {
		return {
			matched       = true,
			cond          = c,
			has_exit      = snap.has_finish_code,
			exit_code     = snap.finish_code,
			cli_exit_code = _finish_cli_exit(snap.has_finish_code, snap.finish_code, snap.finish_status),
		}
	}
	return {}
}

@(private = "file")
_match_single_cond :: proc(
	c: Read_Until_Cond,
	snap: ^proto.Snapshot,
	init_finish_seq: u32,
	finish_ev: proto.Finish_Event,
	has_finish_ev: bool,
	include_history: bool,
) -> (m: Until_Match) {
	switch c.kind {
	case .Prompt:
		if snap.state == .Prompt do return {true, c, snap.has_finish_code, snap.finish_code, 0}
	case .Running:
		if snap.state == .Running do return {matched = true, cond = c}
	case .Blocked:
		if snap.state == .Blocked do return {matched = true, cond = c}
	case .Finish:
		return _match_finish(c, snap, init_finish_seq, finish_ev, has_finish_ev)
	case .Exit:
		if snap.exited || snap.state == .Exit do return {true, c, true, snap.exit_code, 0}
	case .Text:
		if (include_history && _read_rows_match_regex(snap.history, c.re)) ||
		   _read_rows_match_regex(snap.screen, c.re) {
			return {matched = true, cond = c}
		}
	case .Agent_Idle:
		if snap.state == .Idle do return {matched = true, cond = c}
	case .Quiet:
	}
	return {}
}

@(private = "package")
_match_snap_cond :: proc(
	opts: Cli_Read_Options,
	snap: ^proto.Snapshot,
	init_finish_seq: u32,
	finish_ev: proto.Finish_Event = {},
	has_finish_ev: bool = false,
	include_history: bool = false,
) -> (m: Until_Match) {
	for i in 0 ..< opts.until_count {
		m = _match_single_cond(opts.untils[i], snap, init_finish_seq, finish_ev, has_finish_ev, include_history)
		if m.matched {
			if opts.block.sel != .None do m.cli_exit_code = EXIT_OK
			return m
		}
	}
	return {}
}

@(private = "package")
_report_early_exit :: proc(opts: Cli_Read_Options, exit_code: i32) -> int {
	if opts.until_count > 0 {
		fmt.eprintfln(
			"term: session %d exited (%d) before %s",
			opts.id, exit_code, _read_conds_summary(opts),
		)
		return EXIT_EXITED
	}
	return EXIT_OK
}

@(private = "file")
_print_row_json :: proc(line: string) {
	out := struct {
		ev:   string,
		line: string,
	}{ev = "line", line = line}
	b, _ := json.marshal(out, allocator = context.temp_allocator)
	fmt.println(string(b))
}

@(private = "package")
_print_rows :: proc(rows: []proto.Snap_Row, opts: Cli_Read_Options) {
	if opts.block.sel != .None do return
	clean, as_json := opts.clean, opts.as_json
	for row in rows {
		txt := _read_row_to_string(row)
		if clean do txt = app_clean_text(txt, context.temp_allocator)
		if as_json {
			_print_row_json(txt)
		} else {
			fmt.println(txt)
		}
	}
}

@(private = "file")
_report_until_json :: proc(cond_raw: string, exit_code: i32, has_exit: bool) {
	if has_exit {
		out := struct {
			ev:    string,
			until: string,
			exit:  i32,
		}{ev = "end", until = cond_raw, exit = exit_code}
		b, _ := json.marshal(out, allocator = context.temp_allocator)
		fmt.println(string(b))
	} else {
		out := struct {
			ev:    string,
			until: string,
		}{ev = "end", until = cond_raw}
		b, _ := json.marshal(out, allocator = context.temp_allocator)
		fmt.println(string(b))
	}
}

@(private = "package")
_report_until :: proc(opts: Cli_Read_Options, cond_raw: string, exit_code: i32, has_exit: bool) {
	if opts.as_json {
		_report_until_json(cond_raw, exit_code, has_exit)
		return
	}
	fmt.eprintfln("until: %s", cond_raw)
	if has_exit do fmt.eprintfln("exit: %d", exit_code)
}
