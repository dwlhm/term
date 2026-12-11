package cli

// CLI entrypoint & interactive event loop for `termctl studio`.

import "core:fmt"
import "core:math"
import "core:os"
import posix "core:sys/posix"
import pty "../../../packages/pty"
import "core:time"

@(private = "file")
_studio_tty: pty.Tty_Saved

@(private = "file")
_studio_sample_telemetry :: proc(s: ^Studio_State) {
	for i in 0 ..< len(s.cpu_history) - 1 {
		s.cpu_history[i] = s.cpu_history[i + 1]
	}
	s.cpu_history[len(s.cpu_history) - 1] = 25.0 + math.sin(f64(s.tick) * 0.15) * 15.0

	usage: posix.rusage
	if posix.getrusage(.SELF, &usage) == .OK {
		when ODIN_OS == .Darwin {
			s.mem_mb = f64(usage.ru_maxrss) / (1024.0 * 1024.0)
		} else {
			s.mem_mb = f64(usage.ru_maxrss) / 1024.0
		}
	}
	studio_paint_telemetry(s)
	studio_paint_root(s)
}

app_cli_studio :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl studio [--demo]\n\nNative multi-surface GPU compositor TUI cockpit.")
		return EXIT_OK
	}
	is_demo := false
	for a in args do if a == "--demo" do is_demo = true

	state: Studio_State
	studio_state_init(&state)
	defer studio_state_destroy(&state)

	_ = studio_session_connect(&state)
	defer studio_session_disconnect(&state)

	studio_osc_write("\x1b[?1049h\x1b[?25l")
	studio_osc_reset()
	_ = pty.tty_raw_enter(posix.FD(0), &_studio_tty)

	defer {
		pty.tty_raw_exit(posix.FD(0), &_studio_tty)
		studio_osc_reset()
		studio_osc_write("\x1b[?25h\x1b[?1049l")
	}

	studio_osc_split(1, 0, .Right, 42, false)
	studio_osc_split(2, 1, .Down, 50, false)

	studio_session_refresh(&state, is_demo)
	studio_session_update_tail(&state, is_demo)
	studio_paint_root(&state)
	studio_paint_telemetry(&state)
	studio_paint_tail(&state)

	if is_demo do return _studio_run_demo(&state)
	return _studio_run_loop(&state)
}

@(private = "file")
_studio_run_demo :: proc(s: ^Studio_State) -> int {
	for step in 1 ..= 4 {
		s.tick += 1
		s.selected_row = (step % max(1, s.session_count)) + 1
		studio_session_update_tail(s, true)
		_studio_sample_telemetry(s)
		studio_paint_tail(s)
		time.sleep(50 * time.Millisecond)
	}
	studio_open_modal(s, .Palette)
	time.sleep(60 * time.Millisecond)
	studio_close_modal(s)
	studio_open_modal(s, .Inspect)
	time.sleep(60 * time.Millisecond)
	studio_close_modal(s)
	return EXIT_OK
}

@(private = "file")
_studio_run_loop :: proc(s: ^Studio_State) -> int {
	events := make([dynamic]Studio_Event, context.temp_allocator)
	buf: [1024]u8

	for {
		s.tick += 1
		pfd := posix.pollfd{fd = posix.FD(0), events = {.IN}}
		res := posix.poll(&pfd, 1, 40) // 40ms -> 25Hz

		if s.tick % 5 == 0 {
			_studio_sample_telemetry(s)
		}
		if !s.stream_paused && s.tick % 25 == 0 {
			studio_session_refresh(s, false)
			studio_session_update_tail(s, false)
			studio_paint_tail(s)
		}

		if res > 0 && .IN in pfd.revents {
			n, rerr := os.read(os.stdin, buf[:])
			if rerr == nil && n > 0 {
				clear(&events)
				studio_demux_chunk(string(buf[:n]), &events, context.temp_allocator)
				for ev in events {
					if _studio_dispatch_event(s, ev) do return EXIT_OK
				}
			}
		}
		free_all(context.temp_allocator)
	}
	return EXIT_OK
}

@(private = "file")
_studio_dispatch_event :: proc(s: ^Studio_State, ev: Studio_Event) -> (should_quit: bool) {
	switch ev.kind {
	case .Focus:
		s.focused_surface = ev.id
		studio_paint_root(s)
	case .Resize:
		studio_paint_root(s)
		studio_paint_telemetry(s)
		studio_paint_tail(s)
	case .Close:
		if s.modal != .None do studio_close_modal(s)
	case .Child_Input, .Raw_Key:
		return studio_handle_key(s, ev.data)
	case .None, .Probe:
	}
	return false
}
