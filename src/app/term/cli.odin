package term

// Command-line options for the Term application shell.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:testing"
import decimal "../../../packages/decimal"

Cli_Options :: struct {
	initial_cmd:           string, // -e: command typed into the initial shell
	telemetry_path:        string, // --telemetry: per-frame NDJSON stream
	grid_dump_dir:         string, // --grid-dump: grid snapshots on SIGUSR1 and exit
	blur_override:         int,    // 0 = no override, 1 = force disable (--no-blur), 2 = force enable (--blur)
	opacity_override:      f32,    // -1.0 = no override, >= 0.0 = override (--opacity <val>)
	pane_opacity_override: f32,    // -1.0 = no override, >= 0.0 = override (--pane-opacity <val>)
	scroll_speed_override: f32,    // -1.0 = no override, > 0.0 = override (--scroll-speed <val>)
	working_dir_override:  string, // -d, --working-directory: initial working directory
	attach_window:         bool,
	attach_session_id:     u32,
	attach_peer:           string, // --attach-peer: the linked machine attach_session_id lives on
	window_pos_set:        bool,
	window_pos_x:          i32,
	window_pos_y:          i32,
	standalone:            bool,   // --standalone: private session owned by this window; quit kills its tiers
}

CLI_OPTIONS_DEFAULT :: Cli_Options{
	opacity_override      = -1.0,
	pane_opacity_override = -1.0,
	scroll_speed_override = -1.0,
}

_parse_pos :: proc(s: string) -> (x: i32, y: i32, ok: bool) {
	comma := strings.index_byte(s, ',')
	if comma < 0 do return 0, 0, false
	xv, x_ok := decimal.parse_i64(s[:comma])
	yv, y_ok := decimal.parse_i64(s[comma + 1:])
	if !x_ok || !y_ok || xv != i64(i32(xv)) || yv != i64(i32(yv)) do return 0, 0, false
	return i32(xv), i32(yv), true
}

_print_help :: proc() {
	fmt.println("Usage: term [options]")
	fmt.println("  -d, --working-directory <dir> Initial working directory")
	fmt.println("  -e <cmd>             Execute command in initial shell")
	fmt.println("  --attach-window <id> Attach window to session")
	fmt.println("  --attach-peer <name> ... of that linked machine (with --attach-window)")
	fmt.println("  -p, --pos <x>,<y>    Window position")
	fmt.println("  --blur               Enable macOS native background blur (frosted glass)")
	fmt.println("  --no-blur            Disable background blur (opaque window)")
	fmt.println("  --opacity <0.0-1.0>  Window backdrop opacity (0.0 = pure blur, 1.0 = solid)")
	fmt.println("  --pane-opacity <0.0-1.0> Terminal pane opacity (0.0 = fully transparent, 1.0 = solid)")
	fmt.println("  --telemetry <file>   Stream per-frame metrics as NDJSON (summary on exit)")
	fmt.println("  --grid-dump <dir>    Write visible grid snapshots on SIGUSR1 and exit")
	fmt.println("  --standalone         Run in a private owned session (closing window stops its daemons)")
	fmt.println("  -v, --version        Print version information")
	fmt.println("  -h, --help           Show help")
}

_parse_opt :: proc(opts: ^Cli_Options, args: []string, i: ^int) {
	arg := args[i^]
	has_value := i^ + 1 < len(args)
	switch {
	case arg == "-e" && has_value:
		i^ += 1; opts.initial_cmd = args[i^]
	case (arg == "-d" || arg == "--working-directory") && has_value:
		i^ += 1; opts.working_dir_override = args[i^]
	case arg == "--attach-window" && has_value:
		i^ += 1
		opts.attach_window = true
		if val, ok := decimal.parse_u32(args[i^]); ok {
			opts.attach_session_id = val
		}
	case arg == "--attach-peer" && has_value:
		i^ += 1; opts.attach_peer = args[i^]
	case (arg == "-p" || arg == "--pos") && has_value:
		i^ += 1
		if x, y, ok := _parse_pos(args[i^]); ok {
			opts.window_pos_set, opts.window_pos_x, opts.window_pos_y = true, x, y
		}
	case arg == "--blur":    opts.blur_override = 2
	case arg == "--no-blur": opts.blur_override = 1
	case arg == "--opacity" && has_value:
		i^ += 1
		if parsed, ok := strconv.parse_f32(args[i^]); ok && !math.is_nan(parsed) && !math.is_inf(parsed) {
			opts.opacity_override = clamp(parsed, 0.0, 1.0)
		}
	case arg == "--pane-opacity" && has_value:
		i^ += 1
		if parsed, ok := strconv.parse_f32(args[i^]); ok && !math.is_nan(parsed) && !math.is_inf(parsed) {
			opts.pane_opacity_override = clamp(parsed, 0.0, 1.0)
		}
	case (arg == "-s" || arg == "--scroll-speed") && has_value:
		i^ += 1
		if parsed, ok := strconv.parse_f32(args[i^]); ok && parsed > 0.0 && !math.is_inf(parsed) {
			opts.scroll_speed_override = parsed
		}
	case arg == "--telemetry" && has_value:
		i^ += 1; opts.telemetry_path = args[i^]
	case arg == "--grid-dump" && has_value:
		i^ += 1; opts.grid_dump_dir = args[i^]
	case arg == "--standalone":
		opts.standalone = true
	}
}

// app_parse_cli_args parses command-line arguments.
// Returns should_continue = false if the application handled -v or -h and should terminate.
app_parse_cli_args :: proc(args: []string) -> (opts: Cli_Options, should_continue: bool) {
	opts.opacity_override = -1.0
	opts.pane_opacity_override = -1.0
	opts.scroll_speed_override = -1.0
	for i := 1; i < len(args); i += 1 {
		arg := args[i]
		switch {
		case arg == "-v" || arg == "--version":
			fmt.printfln("Term %s (Modern Floating Card Compositor Architecture)", VERSION)
			return {}, false
		case arg == "-h" || arg == "--help":
			_print_help()
			return {}, false
		case:
			_parse_opt(&opts, args, &i)
		}
	}
	return opts, true
}

@(test)
test_cli_attach_window_and_pos :: proc(t: ^testing.T) {
	args := []string{"term", "--attach-window", "42", "--pos", "120,240"}
	opts, ok := app_parse_cli_args(args)
	testing.expect(t, ok, "should continue")
	testing.expect_value(t, opts.attach_window, true)
	testing.expect_value(t, opts.attach_session_id, u32(42))
	testing.expect_value(t, opts.window_pos_set, true)
	testing.expect_value(t, opts.window_pos_x, i32(120))
	testing.expect_value(t, opts.window_pos_y, i32(240))
}

@(test)
test_cli_pos_short_flag :: proc(t: ^testing.T) {
	args := []string{"term", "-p", "-50,100"}
	opts, ok := app_parse_cli_args(args)
	testing.expect(t, ok, "should continue")
	testing.expect_value(t, opts.window_pos_set, true)
	testing.expect_value(t, opts.window_pos_x, i32(-50))
	testing.expect_value(t, opts.window_pos_y, i32(100))
}
