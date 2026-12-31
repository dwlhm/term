package cli

// The conditions of `termctl wait`: --while <state>, and --until prompt,
// running, blocked, idle (agent), finish, exit, idle:<duration> (quiet) or
// text:<regex>.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:time"
import proto "../../../packages/session_wire"

MAX_WAIT_CONDS :: 16

UNTIL_NAMES :: "prompt, running, blocked, idle, finish, exit, idle:<dur>, text:<regex>"
WHILE_NAMES :: "running, blocked, idle, prompt"

TIMEOUT_HINT :: "-t/--timeout takes a duration (e.g. 5, 500ms, 2s, 1m)"

Wait_Cond_Kind :: enum {
	While, // the session left state
	Prompt,
	Running,
	Blocked,
	Finish,
	Exit,
	Quiet,
	Agent_Idle,
	Text,
}

Wait_Cond :: struct {
	kind:     Wait_Cond_Kind,
	raw:      string,
	state:    proto.Session_State, // While
	idle_dur: time.Duration,
	pattern:  string,
	re:       regex.Regular_Expression,
}

Wait_Match :: struct {
	matched:       bool,
	cond:          Wait_Cond,
	has_exit:      bool,
	exit_code:     i32,
	cli_exit_code: int,
}

app_parse_while_cond :: proc(raw: string) -> (cond: Wait_Cond, err_msg: string, ok: bool) {
	state: proto.Session_State
	switch raw {
	case "running": state = .Running
	case "blocked": state = .Blocked
	case "idle":    state = .Idle
	case "prompt":  state = .Prompt
	case:
		return {}, fmt.tprintf("--while takes a state (%s), not %q", WHILE_NAMES, raw), false
	}
	return Wait_Cond{kind = .While, raw = fmt.tprintf("while %s", raw), state = state}, "", true
}

app_parse_until_cond :: proc(raw: string) -> (cond: Wait_Cond, err_msg: string, ok: bool) {
	switch raw {
	case "prompt":
		return Wait_Cond{kind = .Prompt, raw = raw}, "", true
	case "running":
		return Wait_Cond{kind = .Running, raw = raw}, "", true
	case "blocked":
		return Wait_Cond{kind = .Blocked, raw = raw}, "", true
	case "finish":
		return Wait_Cond{kind = .Finish, raw = raw}, "", true
	case "exit":
		return Wait_Cond{kind = .Exit, raw = raw}, "", true
	case "idle":
		return Wait_Cond{kind = .Agent_Idle, raw = raw}, "", true
	}
	if strings.has_prefix(raw, "idle:") {
		dur, dur_ok := app_parse_duration(raw[len("idle:"):])
		if !dur_ok {
			return {}, fmt.tprintf("invalid idle duration in %q (use e.g. 500ms, 2s, 1m)", raw), false
		}
		return Wait_Cond{kind = .Quiet, raw = raw, idle_dur = dur}, "", true
	}
	if strings.has_prefix(raw, "text:") {
		return _parse_text_cond(raw)
	}
	return {}, fmt.tprintf("--until takes a condition (%s), not %q", UNTIL_NAMES, raw), false
}

@(private = "file")
_parse_text_cond :: proc(raw: string) -> (cond: Wait_Cond, err_msg: string, ok: bool) {
	pat := raw[len("text:"):]
	if len(pat) == 0 {
		return {}, "invalid --until text: regex cannot be empty", false
	}
	re, err := regex.create(pat, {}, context.temp_allocator, context.temp_allocator)
	if err != nil {
		return {}, fmt.tprintf("invalid regex in %q: %v", raw, err), false
	}
	return Wait_Cond{kind = .Text, raw = raw, pattern = pat, re = re}, "", true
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

// app_parse_timeout: a -t value in seconds, a duration or a bare number.
app_parse_timeout :: proc(raw: string) -> (sec: f64, ok: bool) {
	if dur, is_dur := app_parse_duration(raw); is_dur do return time.duration_seconds(dur), true
	val, is_num := strconv.parse_f64(raw)
	if !is_num || math.is_nan(val) || math.is_inf(val, 0) || val <= 0 do return 0, false
	return val, true
}

_wait_find_cond :: proc(opts: Cli_Wait_Options, kind: Wait_Cond_Kind) -> (Wait_Cond, bool) {
	for i in 0 ..< opts.cond_count {
		if opts.conds[i].kind == kind do return opts.conds[i], true
	}
	return {}, false
}

_wait_has_cond :: proc(opts: Cli_Wait_Options, kind: Wait_Cond_Kind) -> bool {
	_, has := _wait_find_cond(opts, kind)
	return has
}

// _wait_cond_met_by: the first condition a session in state meets (nil =
// none): --until that state, or --while another one. An exit is no way to
// leave a state: it ends the wait as the session's end.
_wait_cond_met_by :: proc(opts: Cli_Wait_Options, state: proto.Session_State) -> Maybe(Wait_Cond) {
	for i in 0 ..< opts.cond_count {
		c := opts.conds[i]
		met := false
		switch c.kind {
		case .While:      met = state != c.state && state != .Exit
		case .Prompt:     met = state == .Prompt
		case .Running:    met = state == .Running
		case .Blocked:    met = state == .Blocked
		case .Agent_Idle: met = state == .Idle
		case .Exit:       met = state == .Exit
		case .Finish, .Quiet, .Text:
		}
		if met do return c
	}
	return nil
}

_wait_conds_summary :: proc(opts: Cli_Wait_Options) -> string {
	if opts.cond_count == 0 do return "the session's end"
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< opts.cond_count {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, opts.conds[i].raw)
	}
	return strings.to_string(b)
}
