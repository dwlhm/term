package cli

// Argument parsing for `termctl read` (command-catalog.md, W2-2b).
// Parses -n, --last, --clean, --elements, --tail, repeatable --until <cond>,
// -t/--timeout, --json, and --output.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:time"
import decimal "../../../packages/decimal"
import api "../../features/session_api"

Cli_Read_Options :: struct {
	id:          u32,
	ref:         string,
	lines:       u32,
	last:        bool,
	clean:       bool,
	elements:    bool,
	as_json:     bool,
	tail:        bool,
	untils:      [MAX_READ_UNTILS]Read_Until_Cond,
	until_count: int,
	timeout_sec: f64,
	block:       Read_Block_Sel,
	err_msg:     string,
}

app_cli_parse_read :: proc(
	ref: string,
	args: []string,
) -> (opts: Cli_Read_Options, ok: bool) {
	if len(ref) == 0 {
		opts.err_msg = "usage: termctl <id|name|.> read [options]"
		return opts, false
	}
	if ref == "." {
		self_id, inside := app_agent_self_id()
		if !inside {
			opts.err_msg = "termctl: '.' requires $TERM_SESSION_ID (not inside a term session)"
			return opts, false
		}
		opts.id = self_id
	} else {
		opts.ref = ref
		if v, is_id := api.api_parse_id(ref); is_id do opts.id = v
	}

	i := 0
	for i < len(args) {
		a := args[i]
		if strings.has_prefix(a, "-") {
			if !_parse_read_flag(args, &i, &opts) do return opts, false
		} else {
			opts.err_msg = "too many arguments for read"
			return opts, false
		}
		i += 1
	}
	return opts, _validate_read_opts(&opts) && _validate_block_opts(&opts)
}

@(private = "file")
_validate_read_opts :: proc(opts: ^Cli_Read_Options) -> bool {
	if (opts.tail || opts.until_count > 0) && (opts.last || opts.elements) {
		opts.err_msg = "--tail/--until follows the screen: not with --last/--elements"
		return false
	}
	return true
}

@(private = "file")
_parse_read_flag :: proc(
	args: []string,
	i: ^int,
	opts: ^Cli_Read_Options,
) -> bool {
	a := args[i^]
	switch {
	case a == "--until":
		return _parse_until_arg(args, i, opts)
	case strings.has_prefix(a, "--until="):
		return _add_until_cond(a[len("--until="):], opts)
	case a == "-n":
		return _parse_lines(args, i, opts)
	case a == "--last":
		opts.last = true
	case a == "--block":
		return _parse_block_arg(args, i, opts)
	case strings.has_prefix(a, "--block="):
		return _parse_block_val(a[len("--block="):], opts)
	case a == "--clean":
		opts.clean = true
	case a == "--elements":
		opts.elements = true
	case a == "--tail":
		opts.tail = true
	case a == "-t" || a == "--timeout":
		return _parse_timeout_arg(args, i, opts)
	case strings.has_prefix(a, "--timeout="):
		return _parse_timeout_val(a[len("--timeout="):], opts)
	case a == "--json":
		opts.as_json = true
	case a == "--output":
		return _parse_output_arg(args, i, opts)
	case strings.has_prefix(a, "--output="):
		return _parse_output_val(a[len("--output="):], opts)
	case:
		opts.err_msg = fmt.tprintf("unknown option '%s'", a)
		return false
	}
	return true
}

@(private = "file")
_parse_lines :: proc(args: []string, i: ^int, opts: ^Cli_Read_Options) -> bool {
	i^ += 1
	if i^ >= len(args) {
		opts.err_msg = "-n takes a number of lines"
		return false
	}
	val, ok := decimal.parse_u32(args[i^])
	if !ok {
		opts.err_msg = "-n takes a number of lines"
		return false
	}
	opts.lines = val
	return true
}

@(private = "file")
_parse_until_arg :: proc(
	args: []string,
	i: ^int,
	opts: ^Cli_Read_Options,
) -> bool {
	i^ += 1
	if i^ >= len(args) {
		opts.err_msg = "--until takes a condition (prompt, running, blocked, idle, finish, exit, idle:<dur>, text:<regex>)"
		return false
	}
	return _add_until_cond(args[i^], opts)
}

@(private = "file")
_add_until_cond :: proc(raw: string, opts: ^Cli_Read_Options) -> bool {
	if opts.until_count >= MAX_READ_UNTILS {
		opts.err_msg = "too many --until conditions"
		return false
	}
	cond, err_msg, ok := app_parse_until_cond(raw)
	if !ok {
		opts.err_msg = err_msg
		return false
	}
	opts.untils[opts.until_count] = cond
	opts.until_count += 1
	return true
}

@(private = "file")
_parse_timeout_arg :: proc(
	args: []string,
	i: ^int,
	opts: ^Cli_Read_Options,
) -> bool {
	i^ += 1
	if i^ >= len(args) {
		opts.err_msg = "-t/--timeout takes a duration (e.g. 5, 500ms, 2s, 1m)"
		return false
	}
	return _parse_timeout_val(args[i^], opts)
}

@(private = "file")
_parse_timeout_val :: proc(raw: string, opts: ^Cli_Read_Options) -> bool {
	if dur, ok := app_parse_duration(raw); ok {
		opts.timeout_sec = time.duration_seconds(dur)
		return true
	}
	val, ok := strconv.parse_f64(raw)
	if !ok || math.is_nan(val) || math.is_inf(val, 0) || val <= 0 {
		opts.err_msg = "-t/--timeout takes a duration (e.g. 5, 500ms, 2s, 1m)"
		return false
	}
	opts.timeout_sec = val
	return true
}

@(private = "file")
_parse_output_arg :: proc(
	args: []string,
	i: ^int,
	opts: ^Cli_Read_Options,
) -> bool {
	i^ += 1
	if i^ >= len(args) || (args[i^] != "json" && args[i^] != "text") {
		opts.err_msg = "--output takes text or json"
		return false
	}
	opts.as_json = args[i^] == "json"
	return true
}

@(private = "file")
_parse_output_val :: proc(val: string, opts: ^Cli_Read_Options) -> bool {
	if val != "json" && val != "text" {
		opts.err_msg = "--output takes text or json"
		return false
	}
	opts.as_json = val == "json"
	return true
}
