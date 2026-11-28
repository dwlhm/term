package term

// Condition parsing and evaluation for `termctl read --until <condition>`.
// Supports: prompt, exit, idle:<duration>, text:<regex>.
// Rejects running, blocked, finish (deferred to W3-1) with exit 2.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:time"
import proto "../../features/session_proto"

MAX_READ_UNTILS :: 16

Read_Until_Kind :: enum {
	Prompt,
	Exit,
	Idle,
	Text,
}

Read_Until_Cond :: struct {
	kind:     Read_Until_Kind,
	raw:      string,
	idle_dur: time.Duration,
	pattern:  string,
	re:       regex.Regular_Expression,
}

app_parse_until_cond :: proc(raw: string) -> (cond: Read_Until_Cond, err_msg: string, ok: bool) {
	switch raw {
	case "prompt":
		return Read_Until_Cond{kind = .Prompt, raw = raw}, "", true
	case "exit":
		return Read_Until_Cond{kind = .Exit, raw = raw}, "", true
	case "running", "blocked", "finish":
		return {}, fmt.tprintf("--until %s: needs the session state (W3-1)", raw), false
	}
	if strings.has_prefix(raw, "idle:") {
		dur, dur_ok := app_parse_duration(raw[len("idle:"):])
		if !dur_ok {
			return {}, fmt.tprintf("invalid idle duration in %q (use e.g. 500ms, 2s, 1m)", raw), false
		}
		return Read_Until_Cond{kind = .Idle, raw = raw, idle_dur = dur}, "", true
	}
	if strings.has_prefix(raw, "text:") {
		return _parse_text_cond(raw)
	}
	return {}, fmt.tprintf("unknown --until condition %q (use prompt, exit, idle:<dur>, text:<regex>)", raw), false
}

@(private = "file")
_parse_text_cond :: proc(raw: string) -> (cond: Read_Until_Cond, err_msg: string, ok: bool) {
	pat := raw[len("text:"):]
	if len(pat) == 0 {
		return {}, "invalid --until text: regex cannot be empty", false
	}
	re, err := regex.create(pat, {}, context.temp_allocator, context.temp_allocator)
	if err != nil {
		return {}, fmt.tprintf("invalid regex in %q: %v", raw, err), false
	}
	return Read_Until_Cond{kind = .Text, raw = raw, pattern = pat, re = re}, "", true
}

app_parse_duration :: proc(s: string) -> (dur: time.Duration, ok: bool) {
	if len(s) == 0 do return 0, false
	unit_mult: f64
	num_str: string
	switch {
	case strings.has_suffix(s, "ms"):
		unit_mult = 1e6
		num_str = s[:len(s) - 2]
	case strings.has_suffix(s, "s"):
		unit_mult = 1e9
		num_str = s[:len(s) - 1]
	case strings.has_suffix(s, "m"):
		unit_mult = 60.0 * 1e9
		num_str = s[:len(s) - 1]
	case strings.has_suffix(s, "h"):
		unit_mult = 3600.0 * 1e9
		num_str = s[:len(s) - 1]
	case:
		return 0, false
	}
	if len(num_str) == 0 do return 0, false
	val, val_ok := strconv.parse_f64(num_str)
	if !val_ok || math.is_nan(val) || math.is_inf(val, 0) || val <= 0 {
		return 0, false
	}
	ns := val * unit_mult
	if ns < 1.0 || ns > f64(max(i64)) do return 0, false
	return time.Duration(i64(ns)), true
}

_read_has_cond :: proc(opts: Cli_Read_Options, kind: Read_Until_Kind) -> bool {
	for i in 0 ..< opts.until_count {
		if opts.untils[i].kind == kind do return true
	}
	return false
}

_read_find_cond :: proc(opts: Cli_Read_Options, kind: Read_Until_Kind) -> (Read_Until_Cond, bool) {
	for i in 0 ..< opts.until_count {
		if opts.untils[i].kind == kind do return opts.untils[i], true
	}
	return {}, false
}

_read_rows_match_regex :: proc(rows: []proto.Snap_Row, re: regex.Regular_Expression) -> bool {
	for row in rows {
		line := strings.trim_right(_read_row_to_string(row), " ")
		if _, matched := regex.match(re, line, context.temp_allocator, context.temp_allocator); matched {
			return true
		}
	}
	return false
}

_read_row_to_string :: proc(row: proto.Snap_Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	for run in row.runs do strings.write_string(&b, run.text)
	return strings.to_string(b)
}

_read_conds_summary :: proc(opts: Cli_Read_Options) -> string {
	if opts.until_count == 0 do return "condition"
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< opts.until_count {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, opts.untils[i].raw)
	}
	return strings.to_string(b)
}

@(private = "package")
_prompt_ready :: proc(snap: ^proto.Snapshot) -> bool {
	return snap.prompt_gen > snap.input_gen && snap.prompt_state != .Executing
}

@(private = "package")
_check_idle_cond :: proc(
	opts: Cli_Read_Options,
	last_activity: time.Time,
) -> (cond: Read_Until_Cond, met: bool) {
	elapsed := time.since(last_activity)
	for i in 0 ..< opts.until_count {
		c := opts.untils[i]
		if c.kind == .Idle && elapsed >= c.idle_dur {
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
		if c.kind != .Idle do continue
		rem_ms := time.duration_milliseconds(c.idle_dur - idle_elapsed)
		to_ms = min(to_ms, u32(max(1.0, rem_ms)))
	}
	return to_ms
}

@(private = "package")
_match_snap_cond :: proc(
	opts: Cli_Read_Options,
	snap: ^proto.Snapshot,
	include_history: bool,
) -> (cond: Read_Until_Cond, exit_code: i32, has_exit: bool, matched: bool) {
	for i in 0 ..< opts.until_count {
		c := opts.untils[i]
		switch c.kind {
		case .Prompt:
			if _prompt_ready(snap) {
				return c, snap.cmd_exit_code, snap.has_cmd_exit, true
			}
		case .Exit:
			if snap.exited {
				return c, snap.exit_code, true, true
			}
		case .Text:
			if (include_history && _read_rows_match_regex(snap.history, c.re)) ||
			   _read_rows_match_regex(snap.screen, c.re) {
				return c, 0, false, true
			}
		case .Idle:
		}
	}
	return {}, 0, false, false
}
