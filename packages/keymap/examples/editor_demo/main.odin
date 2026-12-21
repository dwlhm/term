package keymap_editor_demo

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "vendor:sdl3"
import keymap "../.."

SCOPE_PANE   :: keymap.Scope(1)
SCOPE_EDITOR :: keymap.Scope(2)

CMD_SAVE             :: keymap.Command(1)
CMD_SAVE_ALL         :: keymap.Command(2)
CMD_PANE_CLOSE       :: keymap.Command(3)
CMD_EDITOR_CLOSE_TAB :: keymap.Command(4)
CMD_MOVE_LEFT        :: keymap.Command(5)
CMD_UNDO             :: keymap.Command(6)

ALL_COMMANDS := [?]keymap.Command {
	CMD_SAVE,
	CMD_SAVE_ALL,
	CMD_PANE_CLOSE,
	CMD_EDITOR_CLOSE_TAB,
	CMD_MOVE_LEFT,
	CMD_UNDO,
}

HOST_PLATFORM :: keymap.Platform.Mac when ODIN_OS == .Darwin else keymap.Platform.Windows when ODIN_OS == .Windows else keymap.Platform.Linux

User_Binding_JSON :: struct {
	seq:     string `json:"seq"`,
	kind:    string `json:"kind"`,
	command: string `json:"command"`,
	scope:   string `json:"scope"`,
}

key_event_from_sdl :: proc(e: sdl3.KeyboardEvent) -> keymap.Key_Event {
	m: keymap.Mods
	if e.mod & sdl3.KMOD_SHIFT != sdl3.KMOD_NONE do m += {.Shift}
	if e.mod & sdl3.KMOD_CTRL != sdl3.KMOD_NONE do m += {.Ctrl}
	if e.mod & sdl3.KMOD_ALT != sdl3.KMOD_NONE do m += {.Alt}
	if e.mod & sdl3.KMOD_GUI != sdl3.KMOD_NONE do m += {.Super}
	return {key = keymap.Key(e.key), mods = m, down = e.down, repeat = e.repeat}
}

command_name :: proc(c: keymap.Command) -> string {
	switch c {
	case CMD_SAVE:             return "file.save"
	case CMD_SAVE_ALL:         return "file.save_all"
	case CMD_PANE_CLOSE:       return "pane.close"
	case CMD_EDITOR_CLOSE_TAB: return "editor.close_tab"
	case CMD_MOVE_LEFT:        return "editor.move_left"
	case CMD_UNDO:             return "editor.undo"
	}
	return "unknown"
}

scope_name :: proc(s: keymap.Scope) -> string {
	switch s {
	case keymap.ROOT:  return "root"
	case SCOPE_PANE:   return "pane"
	case SCOPE_EDITOR: return "editor"
	}
	return "unknown"
}

parse_platform_flag :: proc(s: string) -> (keymap.Platform, bool) {
	switch strings.to_lower(s, context.temp_allocator) {
	case "mac", "macos", "darwin": return .Mac, true
	case "windows", "win":         return .Windows, true
	case "linux":                  return .Linux, true
	}
	return .Linux, false
}

register_all :: proc(km: ^keymap.Keymap) {
	keymap.scope_register(km, SCOPE_PANE, "pane")
	keymap.scope_register(km, SCOPE_EDITOR, "editor")

	keymap.command_register(km, CMD_SAVE, {name = "file.save", repeat = false})
	keymap.command_register(km, CMD_SAVE_ALL, {name = "file.save_all", repeat = false})
	keymap.command_register(km, CMD_PANE_CLOSE, {name = "pane.close", repeat = false})
	keymap.command_register(km, CMD_EDITOR_CLOSE_TAB, {name = "editor.close_tab", repeat = false})
	keymap.command_register(km, CMD_MOVE_LEFT, {name = "editor.move_left", repeat = true})
	keymap.command_register(km, CMD_UNDO, {name = "editor.undo", repeat = true})
}

load_user_json :: proc(
	km: ^keymap.Keymap,
	path: string,
	out_specs: ^[dynamic]keymap.Binding_Spec,
	out_errors: ^[dynamic]string,
) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		append(out_errors, fmt.aprintf("cannot read user keymap %q: %v", path, err))
		return
	}
	defer delete(data)

	entries: []User_Binding_JSON
	uerr := json.unmarshal(data, &entries, allocator = context.allocator)
	if uerr != nil {
		append(out_errors, fmt.aprintf("invalid JSON in %q: %v", path, uerr))
		return
	}
	// Note: entries' strings are kept alive via cloning below; free parsed slice at end.
	defer {
		for e in entries {
			delete(e.seq)
			delete(e.kind)
			delete(e.command)
			delete(e.scope)
		}
		delete(entries)
	}

	for entry, idx in entries {
		kind: keymap.Target_Kind = .Run
		switch entry.kind {
		case "", "run":
			kind = .Run
		case "disable":
			kind = .Disable
		case "unbind":
			kind = .Unbind
		case:
			append(out_errors, fmt.aprintf("user entry #%d: unknown kind %q", idx, entry.kind))
			continue
		}

		scope_str := entry.scope if len(entry.scope) > 0 else "root"
		sc, sc_ok := keymap.scope_lookup(km, scope_str)
		if !sc_ok {
			append(out_errors, fmt.aprintf("user entry #%d: unknown scope %q", idx, scope_str))
			continue
		}

		cmd := keymap.COMMAND_NONE
		if kind == .Run || kind == .Unbind {
			c, c_ok := keymap.command_lookup(km, entry.command)
			if !c_ok {
				append(out_errors, fmt.aprintf("user entry #%d: unknown command %q", idx, entry.command))
				continue
			}
			cmd = c
		}

		append(out_specs, keymap.Binding_Spec{
			seq     = strings.clone(entry.seq),
			command = cmd,
			kind    = kind,
			scope   = sc,
		})
	}
}

build_demo_keymap :: proc(
	km: ^keymap.Keymap,
	platform: keymap.Platform,
	user_specs: []keymap.Binding_Spec,
) -> bool {
	default_bindings := [?]keymap.Binding_Spec {
		{seq = "left", command = CMD_MOVE_LEFT, scope = SCOPE_EDITOR},
		{seq = "primary+z", command = CMD_UNDO, scope = SCOPE_EDITOR},
		{seq = "primary+w", command = CMD_PANE_CLOSE, scope = SCOPE_PANE},
		{seq = "primary+w", command = CMD_EDITOR_CLOSE_TAB, scope = SCOPE_EDITOR},
	}
	app_bindings := [?]keymap.Binding_Spec {
		{seq = "primary+s", command = CMD_SAVE, scope = SCOPE_EDITOR},
		{seq = "primary+k primary+s", command = CMD_SAVE_ALL, scope = keymap.ROOT},
	}

	layers: [3]keymap.Layer
	layer_count := 2
	layers[0] = {source = .Default, name = "default", bindings = default_bindings[:]}
	layers[1] = {source = .App, name = "app", bindings = app_bindings[:]}
	if len(user_specs) > 0 {
		layers[2] = {source = .User, name = "user", bindings = user_specs}
		layer_count = 3
	}

	problems := keymap.keymap_build(km, platform, layers[:layer_count])
	for p in problems {
		fmt.printfln("build_%s: %s", "error" if p.severity == .Error else "warning", p.message)
	}
	return keymap.keymap_ready(km)
}

format_menu_line :: proc(km: ^keymap.Keymap, cmd: keymap.Command, path: []keymap.Scope, platform: keymap.Platform, buf: []u8) -> string {
	live: [4]keymap.Sequence
	n := keymap.bindings_of(km, cmd, path, live[:])
	if n == 0 {
		return fmt.bprintf(buf, "%s: (unbound)", command_name(cmd))
	}
	lbl_buf: [64]u8
	label := keymap.sequence_format(live[0], platform, lbl_buf[:])
	return fmt.bprintf(buf, "%s: %s", command_name(cmd), label)
}

format_path :: proc(path: []keymap.Scope, buf: []u8) -> string {
	b := strings.builder_from_bytes(buf)
	for sc, i in path {
		if i > 0 do strings.write_byte(&b, '/')
		strings.write_string(&b, scope_name(sc))
	}
	return strings.to_string(b)
}

parse_sdl_key_name :: proc(name: string) -> (sdl3.Keycode, bool) {
	lower := strings.to_lower(name, context.temp_allocator)
	if len(lower) == 1 && lower[0] >= 'a' && lower[0] <= 'z' {
		return sdl3.Keycode(lower[0]), true
	}
	if len(lower) == 1 && lower[0] >= '0' && lower[0] <= '9' {
		return sdl3.Keycode(lower[0]), true
	}
	switch lower {
	case "left":      return sdl3.K_LEFT, true
	case "right":     return sdl3.K_RIGHT, true
	case "up":        return sdl3.K_UP, true
	case "down":      return sdl3.K_DOWN, true
	case "tab":       return sdl3.K_TAB, true
	case "enter":     return sdl3.K_RETURN, true
	case "esc":       return sdl3.K_ESCAPE, true
	case "backspace": return sdl3.K_BACKSPACE, true
	case "space":     return sdl3.K_SPACE, true
	}
	return sdl3.K_UNKNOWN, false
}

parse_sdl_mods :: proc(spec: string, platform: keymap.Platform) -> (sdl3.Keymod, bool) {
	if len(spec) == 0 || strings.equal_fold(spec, "none") {
		return sdl3.KMOD_NONE, true
	}
	mod := sdl3.KMOD_NONE
	rest := spec
	for part in strings.split_iterator(&rest, "+") {
		switch strings.to_lower(part, context.temp_allocator) {
		case "shift":   mod |= sdl3.KMOD_LSHIFT
		case "ctrl":    mod |= sdl3.KMOD_LCTRL
		case "alt":     mod |= sdl3.KMOD_LALT
		case "super", "cmd", "gui":
			mod |= sdl3.KMOD_LGUI
		case "primary":
			if platform == .Mac {
				mod |= sdl3.KMOD_LGUI
			} else {
				mod |= sdl3.KMOD_LCTRL
			}
		case "mode", "altgr":
			mod |= sdl3.KMOD_MODE
		case "caps":
			mod |= sdl3.KMOD_CAPS
		case "num":
			mod |= sdl3.KMOD_NUM
		case:
			return sdl3.KMOD_NONE, false
		}
	}
	return mod, true
}

run_headless :: proc(km: ^keymap.Keymap, platform: keymap.Platform, script_path: string) -> int {
	data, err := os.read_entire_file(script_path, context.allocator)
	if err != nil {
		fmt.eprintfln("cannot read script %q: %v", script_path, err)
		return 1
	}
	defer delete(data)

	resolver: keymap.Resolver
	focus_buf: [4]keymap.Scope = {keymap.ROOT, SCOPE_PANE, SCOPE_EDITOR, keymap.ROOT}
	focus_len := 3

	text_buf: strings.Builder
	strings.builder_init(&text_buf, 0, 128)
	defer strings.builder_destroy(&text_buf)

	src := string(data)
	line_no := 0
	for raw_line in strings.split_lines_iterator(&src) {
		line_no += 1
		line := strings.trim_space(raw_line)
		if len(line) == 0 || strings.has_prefix(line, "#") do continue

		fields := strings.fields(line, context.temp_allocator)
		if len(fields) == 0 do continue

		switch fields[0] {
		case "focus":
			if len(fields) != 2 {
				fmt.eprintfln("%s:%d: focus expects <scope1/scope2/...>", script_path, line_no)
				return 1
			}
			was_pending := resolver.pending.len > 0
			keymap.resolver_reset(&resolver)

			new_len := 0
			path_str := fields[1]
			for seg in strings.split_iterator(&path_str, "/") {
				sc, ok := keymap.scope_lookup(km, seg)
				if !ok || new_len >= len(focus_buf) {
					fmt.eprintfln("%s:%d: invalid scope %q in focus path", script_path, line_no, seg)
					return 1
				}
				focus_buf[new_len] = sc
				new_len += 1
			}
			focus_len = new_len
			pbuf: [64]u8
			fmt.printfln("focus %s (pending_cleared=%v)", format_path(focus_buf[:focus_len], pbuf[:]), was_pending)

		case "menu":
			pbuf: [64]u8
			fmt.printfln("menu [%s]:", format_path(focus_buf[:focus_len], pbuf[:]))
			mbuf: [128]u8
			for cmd in ALL_COMMANDS {
				fmt.printfln("  %s", format_menu_line(km, cmd, focus_buf[:focus_len], platform, mbuf[:]))
			}

		case "key":
			if len(fields) < 2 {
				fmt.eprintfln("%s:%d: key expects <key_name> [mods=...] [down=...] [repeat=...] [text=...]", script_path, line_no)
				return 1
			}
			sdl_key, kok := parse_sdl_key_name(fields[1])
			if !kok {
				fmt.eprintfln("%s:%d: unknown key %q", script_path, line_no, fields[1])
				return 1
			}
			sdl_mod := sdl3.KMOD_NONE
			down := true
			repeat := false
			typed_text := ""
			mods_label := "none"

			for tok in fields[2:] {
				if strings.has_prefix(tok, "mods=") {
					mods_label = tok[len("mods="):]
					m, mok := parse_sdl_mods(mods_label, platform)
					if !mok {
						fmt.eprintfln("%s:%d: unknown mods %q", script_path, line_no, mods_label)
						return 1
					}
					sdl_mod = m
				} else if strings.has_prefix(tok, "down=") {
					down = tok[len("down="):] == "true"
				} else if strings.has_prefix(tok, "repeat=") {
					repeat = tok[len("repeat="):] == "true"
				} else if strings.has_prefix(tok, "text=") {
					typed_text = tok[len("text="):]
				} else {
					fmt.eprintfln("%s:%d: unknown key option %q", script_path, line_no, tok)
					return 1
				}
			}

			sdl_ev := sdl3.KeyboardEvent{
				key    = sdl_key,
				mod    = sdl_mod,
				down   = down,
				repeat = repeat,
			}
			kev := key_event_from_sdl(sdl_ev)
			res := keymap.resolve(km, &resolver, focus_buf[:focus_len], kev)

			switch res.kind {
			case .Command:
				fmt.printfln("key %s mods=%s -> Command(%s, scope=%s)", fields[1], mods_label, command_name(res.command), scope_name(res.scope))
			case .Pending:
				sbuf: [64]u8
				pstr := keymap.sequence_format(resolver.pending, platform, sbuf[:])
				fmt.printfln("key %s mods=%s -> Pending(%s)", fields[1], mods_label, pstr)
			case .Unbound:
				fmt.printfln("key %s mods=%s -> Unbound", fields[1], mods_label)
			case .Discarded:
				fmt.printfln("key %s mods=%s -> Discarded", fields[1], mods_label)
			case .Ignored_Repeat:
				fmt.printfln("key %s mods=%s -> Ignored_Repeat", fields[1], mods_label)
			case .Unhandled:
				if down && len(typed_text) > 0 {
					strings.write_string(&text_buf, typed_text)
					fmt.printfln("key %s mods=%s -> Unhandled text=%q buf=%q", fields[1], mods_label, typed_text, strings.to_string(text_buf))
				} else {
					fmt.printfln("key %s mods=%s -> Unhandled", fields[1], mods_label)
				}
			}

		case:
			fmt.eprintfln("%s:%d: unknown directive %q", script_path, line_no, fields[0])
			return 1
		}
	}

	return 0
}

run_gui :: proc(km: ^keymap.Keymap, platform: keymap.Platform) -> int {
	if !sdl3.Init({.VIDEO}) {
		fmt.eprintfln("SDL_Init failed: %s", sdl3.GetError())
		return 1
	}
	defer sdl3.Quit()

	win := sdl3.CreateWindow("keymap editor_demo", 640, 360, {})
	if win == nil {
		fmt.eprintfln("SDL_CreateWindow failed: %s", sdl3.GetError())
		return 1
	}
	defer sdl3.DestroyWindow(win)

	ren := sdl3.CreateRenderer(win, nil)
	if ren == nil {
		fmt.eprintfln("SDL_CreateRenderer failed: %s", sdl3.GetError())
		return 1
	}
	defer sdl3.DestroyRenderer(ren)

	_ = sdl3.StartTextInput(win)
	defer _ = sdl3.StopTextInput(win)

	resolver: keymap.Resolver
	focus_in_editor := true
	path_editor := [?]keymap.Scope{keymap.ROOT, SCOPE_PANE, SCOPE_EDITOR}
	path_pane := [?]keymap.Scope{keymap.ROOT, SCOPE_PANE}

	text_buf: strings.Builder
	strings.builder_init(&text_buf, 0, 256)
	defer strings.builder_destroy(&text_buf)

	last_status := "Ready (press F2 to toggle focus: editor <-> pane)"
	last_key_consumed := false

	render :: proc(
		ren: ^sdl3.Renderer,
		km: ^keymap.Keymap,
		r: ^keymap.Resolver,
		path: []keymap.Scope,
		platform: keymap.Platform,
		status: string,
		text: string,
	) {
		_ = sdl3.SetRenderDrawColor(ren, 24, 24, 37, 255)
		_ = sdl3.RenderClear(ren)
		_ = sdl3.SetRenderDrawColor(ren, 205, 214, 244, 255)

		pbuf: [64]u8
		line_buf: [256]u8
		y: f32 = 16

		_ = sdl3.RenderDebugText(ren, 16, y, fmt.ctprintf("Focus: %s (F2 toggles editor/pane)", format_path(path, pbuf[:])))
		y += 20

		if r.pending.len > 0 {
			sbuf: [64]u8
			_ = sdl3.RenderDebugText(ren, 16, y, fmt.ctprintf("Pending: %s ...", keymap.sequence_format(r.pending, platform, sbuf[:])))
		} else {
			_ = sdl3.RenderDebugText(ren, 16, y, "Pending: (idle)")
		}
		y += 20

		_ = sdl3.RenderDebugText(ren, 16, y, fmt.ctprintf("Last: %s", status))
		y += 24

		_ = sdl3.RenderDebugText(ren, 16, y, "Menu bindings (bindings_of + sequence_format):")
		y += 16
		for cmd in ALL_COMMANDS {
			_ = sdl3.RenderDebugText(ren, 24, y, fmt.ctprintf("%s", format_menu_line(km, cmd, path, platform, line_buf[:])))
			y += 14
		}
		y += 12

		_ = sdl3.RenderDebugText(ren, 16, y, fmt.ctprintf("Text: %s_", text))
		_ = sdl3.RenderPresent(ren)
	}

	active_path := path_editor[:]
	render(ren, km, &resolver, active_path, platform, last_status, strings.to_string(text_buf))

	ev: sdl3.Event
	running := true
	for running {
		if !sdl3.WaitEvent(&ev) do break
		#partial switch ev.type {
		case .QUIT:
			running = false
		case .KEY_DOWN:
			if ev.key.key == sdl3.K_F2 {
				focus_in_editor = !focus_in_editor
				active_path = path_editor[:] if focus_in_editor else path_pane[:]
				keymap.resolver_reset(&resolver)
				last_status = "Focus changed (resolver_reset)"
				last_key_consumed = true
				render(ren, km, &resolver, active_path, platform, last_status, strings.to_string(text_buf))
				continue
			}
			kev := key_event_from_sdl(ev.key)
			res := keymap.resolve(km, &resolver, active_path, kev)
			last_key_consumed = res.kind != .Unhandled
			switch res.kind {
			case .Command:
				last_status = fmt.tprintf("Command(%s, scope=%s)", command_name(res.command), scope_name(res.scope))
			case .Pending:
				sbuf: [64]u8
				last_status = fmt.tprintf("Pending(%s)", keymap.sequence_format(resolver.pending, platform, sbuf[:]))
			case .Unbound:
				last_status = "Unbound (disabled)"
			case .Discarded:
				last_status = "Discarded"
			case .Ignored_Repeat:
				last_status = "Ignored_Repeat"
			case .Unhandled:
				last_status = "Unhandled"
			}
			fmt.println(last_status)
			render(ren, km, &resolver, active_path, platform, last_status, strings.to_string(text_buf))
		case .TEXT_INPUT:
			if !last_key_consumed {
				strings.write_string(&text_buf, string(ev.text.text))
				render(ren, km, &resolver, active_path, platform, last_status, strings.to_string(text_buf))
			}
		case .WINDOW_EXPOSED, .WINDOW_SHOWN, .WINDOW_RESIZED:
			render(ren, km, &resolver, active_path, platform, last_status, strings.to_string(text_buf))
		}
		free_all(context.temp_allocator)
	}
	return 0
}

run :: proc() -> int {
	script_path := ""
	user_path := ""
	platform := HOST_PLATFORM

	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--script":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --script")
				return 2
			}
			i += 1
			script_path = args[i]
		case "--user":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --user")
				return 2
			}
			i += 1
			user_path = args[i]
		case "--platform":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --platform")
				return 2
			}
			i += 1
			p, ok := parse_platform_flag(args[i])
			if !ok {
				fmt.eprintfln("unknown platform %q (use mac, windows, or linux)", args[i])
				return 2
			}
			platform = p
		case:
			fmt.eprintfln("unknown argument %q", args[i])
			return 2
		}
	}

	km: keymap.Keymap
	if err := keymap.keymap_init(&km); err != nil {
		fmt.eprintfln("keymap_init failed: %v", err)
		return 1
	}
	defer keymap.keymap_destroy(&km)

	register_all(&km)

	user_specs: [dynamic]keymap.Binding_Spec
	defer {
		for s in user_specs do delete(s.seq)
		delete(user_specs)
	}
	user_errors: [dynamic]string
	defer {
		for e in user_errors do delete(e)
		delete(user_errors)
	}

	if len(user_path) > 0 {
		load_user_json(&km, user_path, &user_specs, &user_errors)
		for e in user_errors {
			fmt.printfln("user_json_error: %s", e)
		}
	}

	if !build_demo_keymap(&km, platform, user_specs[:]) {
		return 1
	}

	if len(script_path) > 0 {
		return run_headless(&km, platform, script_path)
	}
	return run_gui(&km, platform)
}

main :: proc() {
	os.exit(run())
}
