package cli

// Condition parsing and evaluation for `termctl read --until <condition>`.
// Supports: prompt, running, blocked, idle (agent), finish, exit, idle:<duration> (quiet), text:<regex>.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:time"

MAX_READ_UNTILS :: 16

Read_Until_Kind :: enum {
	Prompt,
	Running,
	Blocked,
	Finish,
	Exit,
	Quiet,
	Agent_Idle,
	Text,
}

Read_Until_Cond :: struct {
	kind:     Read_Until_Kind,
	raw:      string,
	idle_dur: time.Duration,
	pattern:  string,
	re:       regex.Regular_Expression,
}

Until_Match :: struct {
	matched:       bool,
	cond:          Read_Until_Cond,
	has_exit:      bool,
	exit_code:     i32,
	cli_exit_code: int,
}

app_parse_until_cond :: proc(raw: string) -> (cond: Read_Until_Cond, err_msg: string, ok: bool) {
	switch raw {
	case "prompt":
		return Read_Until_Cond{kind = .Prompt, raw = raw}, "", true
	case "running":
		return Read_Until_Cond{kind = .Running, raw = raw}, "", true
	case "blocked":
		return Read_Until_Cond{kind = .Blocked, raw = raw}, "", true
	case "finish":
		return Read_Until_Cond{kind = .Finish, raw = raw}, "", true
	case "exit":
		return Read_Until_Cond{kind = .Exit, raw = raw}, "", true
	case "idle":
		return Read_Until_Cond{kind = .Agent_Idle, raw = raw}, "", true
	}
	if strings.has_prefix(raw, "idle:") {
		dur, dur_ok := app_parse_duration(raw[len("idle:"):])
		if !dur_ok {
			return {}, fmt.tprintf("invalid idle duration in %q (use e.g. 500ms, 2s, 1m)", raw), false
		}
		return Read_Until_Cond{kind = .Quiet, raw = raw, idle_dur = dur}, "", true
	}
	if strings.has_prefix(raw, "text:") {
		return _parse_text_cond(raw)
	}
	return {}, fmt.tprintf(
		"unknown --until condition %q (use prompt, running, blocked, idle, finish, exit, idle:<dur>, text:<regex>)",
		raw,
	), false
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

// _read_cond_of: the first condition of kind (opts must have one).
_read_cond_of :: proc(opts: Cli_Read_Options, kind: Read_Until_Kind) -> Read_Until_Cond {
	for i in 0 ..< opts.until_count do if opts.untils[i].kind == kind do return opts.untils[i]
	return {}
}

_read_find_cond :: proc(opts: Cli_Read_Options, kind: Read_Until_Kind) -> (Read_Until_Cond, bool) {
	for i in 0 ..< opts.until_count {
		if opts.untils[i].kind == kind do return opts.untils[i], true
	}
	return {}, false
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
