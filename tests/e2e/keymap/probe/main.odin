package keymap_e2e_probe

import "core:fmt"
import "core:os"
import "core:strings"
import "vendor:sdl3"
import keymap "../../../../packages/keymap"

CMD_REDO  :: keymap.Command(1)
CMD_COPY  :: keymap.Command(2)
CMD_ALT_F :: keymap.Command(3)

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
	case CMD_REDO:  return "edit.redo"
	case CMD_COPY:  return "edit.copy"
	case CMD_ALT_F: return "test.alt_f"
	}
	return ""
}

result_kind_name :: proc(k: keymap.Result_Kind) -> string {
	switch k {
	case .Unhandled:      return "Unhandled"
	case .Pending:        return "Pending"
	case .Command:        return "Command"
	case .Unbound:        return "Unbound"
	case .Discarded:      return "Discarded"
	case .Ignored_Repeat: return "Ignored_Repeat"
	}
	return "Unknown"
}

write_json_escaped :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\b': strings.write_string(b, `\b`)
		case '\f': strings.write_string(b, `\f`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, `\u%04x`, ch)
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

write_sdl_mods :: proc(b: ^strings.Builder, mod: sdl3.Keymod) {
	Flag_Name :: struct {
		flag: sdl3.KeymodFlag,
		name: string,
	}
	flags := [?]Flag_Name{
		{.LSHIFT, "LSHIFT"},
		{.RSHIFT, "RSHIFT"},
		{.LEVEL5, "LEVEL5"},
		{.LCTRL,  "LCTRL"},
		{.RCTRL,  "RCTRL"},
		{.LALT,   "LALT"},
		{.RALT,   "RALT"},
		{.LGUI,   "LGUI"},
		{.RGUI,   "RGUI"},
		{.NUM,    "NUM"},
		{.CAPS,   "CAPS"},
		{.MODE,   "MODE"},
		{.SCROLL, "SCROLL"},
	}
	strings.write_byte(b, '[')
	first := true
	for fn in flags {
		if fn.flag in mod {
			if !first do strings.write_byte(b, ',')
			first = false
			write_json_escaped(b, fn.name)
		}
	}
	strings.write_byte(b, ']')
}

write_km_mods :: proc(b: ^strings.Builder, mods: keymap.Mods) {
	Mod_Name :: struct {
		m:    keymap.Mod,
		name: string,
	}
	names := [?]Mod_Name{
		{.Shift, "Shift"},
		{.Ctrl,  "Ctrl"},
		{.Alt,   "Alt"},
		{.Super, "Super"},
	}
	strings.write_byte(b, '[')
	first := true
	for mn in names {
		if mn.m in mods {
			if !first do strings.write_byte(b, ',')
			first = false
			write_json_escaped(b, mn.name)
		}
	}
	strings.write_byte(b, ']')
}

emit_line :: proc(line: string) {
	_, _ = os.write_string(os.stdout, line)
	_, _ = os.write_string(os.stdout, "\n")
}

emit_simple_event :: proc(b: ^strings.Builder, event_name: string, extra_key := "", extra_val := "") {
	strings.builder_reset(b)
	strings.write_string(b, `{"event":`)
	write_json_escaped(b, event_name)
	if len(extra_key) > 0 {
		strings.write_byte(b, ',')
		write_json_escaped(b, extra_key)
		strings.write_byte(b, ':')
		write_json_escaped(b, extra_val)
	}
	strings.write_byte(b, '}')
	emit_line(strings.to_string(b^))
}

emit_key_event :: proc(
	b: ^strings.Builder,
	ev_name: string,
	e: sdl3.KeyboardEvent,
	kev: keymap.Key_Event,
	res: keymap.Result,
) {
	strings.builder_reset(b)
	sc_name := string(sdl3.GetScancodeName(e.scancode))
	key_name := string(sdl3.GetKeyName(e.key))
	mod_bits := transmute(u16)e.mod

	strings.write_string(b, `{"event":`)
	write_json_escaped(b, ev_name)
	fmt.sbprintf(b, `,"scancode":%d,"scancode_name":`, u32(e.scancode))
	write_json_escaped(b, sc_name)
	fmt.sbprintf(b, `,"key":%d,"key_hex":"0x%x","key_name":`, u32(e.key), u32(e.key))
	write_json_escaped(b, key_name)
	fmt.sbprintf(b, `,"raw":%d,"mod_bits":%d,"mod_hex":"0x%04x","mods_sdl":`, u32(e.raw), u32(mod_bits), u32(mod_bits))
	write_sdl_mods(b, e.mod)
	fmt.sbprintf(b, `,"down":%v,"repeat":%v,"text":""`, e.down, e.repeat)

	strings.write_string(b, `,"km_event":{"key":`)
	fmt.sbprintf(b, `%d,"key_hex":"0x%x","mods":`, u32(kev.key), u32(kev.key))
	write_km_mods(b, kev.mods)
	fmt.sbprintf(b, `,"down":%v,"repeat":%v`, kev.down, kev.repeat)
	strings.write_string(b, `},"km_result":{"kind":`)
	write_json_escaped(b, result_kind_name(res.kind))
	fmt.sbprintf(b, `,"command":%d,"command_name":`, u32(res.command))
	write_json_escaped(b, command_name(res.command))
	fmt.sbprintf(b, `,"scope":%d`, u32(res.scope))
	strings.write_string(b, `}}`)

	emit_line(strings.to_string(b^))
}

main :: proc() {
	km: keymap.Keymap
	if err := keymap.keymap_init(&km); err != nil {
		fmt.eprintfln("keymap_init failed: %v", err)
		os.exit(1)
	}
	defer keymap.keymap_destroy(&km)

	keymap.command_register(&km, CMD_REDO, {name = "edit.redo", repeat = false})
	keymap.command_register(&km, CMD_COPY, {name = "edit.copy", repeat = false})
	keymap.command_register(&km, CMD_ALT_F, {name = "test.alt_f", repeat = false})

	bindings := [?]keymap.Binding_Spec{
		{seq = "ctrl+shift+z", command = CMD_REDO,  scope = keymap.ROOT},
		{seq = "ctrl+c",       command = CMD_COPY,  scope = keymap.ROOT},
		{seq = "alt+f",        command = CMD_ALT_F, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer{
		{source = .App, name = "probe", bindings = bindings[:]},
	}
	problems := keymap.keymap_build(&km, .Linux, layers[:])
	for p in problems {
		if p.severity == .Error {
			fmt.eprintfln("keymap_build error: %s", p.message)
			os.exit(1)
		}
	}

	if !sdl3.Init({.VIDEO}) {
		fmt.eprintfln("SDL_Init failed: %s", sdl3.GetError())
		os.exit(1)
	}
	defer sdl3.Quit()

	win := sdl3.CreateWindow("keymap-probe", 320, 240, {})
	if win == nil {
		fmt.eprintfln("SDL_CreateWindow failed: %s", sdl3.GetError())
		os.exit(1)
	}
	defer sdl3.DestroyWindow(win)

	ren := sdl3.CreateRenderer(win, nil)
	if ren == nil {
		fmt.eprintfln("SDL_CreateRenderer(nil) failed: %s", sdl3.GetError())
		os.exit(1)
	}
	defer sdl3.DestroyRenderer(ren)

	_ = sdl3.ShowWindow(win)
	_ = sdl3.RaiseWindow(win)

	// Commit an initial software frame so Wayland compositors map and focus the surface.
	_ = sdl3.RenderClear(ren)
	_ = sdl3.RenderPresent(ren)

	if !sdl3.StartTextInput(win) {
		fmt.eprintfln("SDL_StartTextInput failed: %s", sdl3.GetError())
		os.exit(1)
	}
	defer _ = sdl3.StopTextInput(win)

	b: strings.Builder
	strings.builder_init(&b, 0, 1024)
	defer strings.builder_destroy(&b)

	driver := string(sdl3.GetCurrentVideoDriver())
	emit_simple_event(&b, "ready", "video_driver", driver)

	resolver: keymap.Resolver
	path := [?]keymap.Scope{keymap.ROOT}

	ev: sdl3.Event
	running := true
	for running {
		if !sdl3.WaitEvent(&ev) {
			fmt.eprintfln("SDL_WaitEvent failed: %s", sdl3.GetError())
			os.exit(1)
		}
		#partial switch ev.type {
		case .QUIT:
			emit_simple_event(&b, "exit", "reason", "quit")
			running = false
		case .WINDOW_EXPOSED, .WINDOW_SHOWN, .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED:
			_ = sdl3.RenderClear(ren)
			_ = sdl3.RenderPresent(ren)
		case .WINDOW_FOCUS_GAINED:
			emit_simple_event(&b, "focus_gained")
		case .KEYMAP_CHANGED:
			emit_simple_event(&b, "keymap_changed")
		case .KEY_DOWN:
			if ev.key.scancode == .F12 || ev.key.key == sdl3.K_F12 {
				emit_simple_event(&b, "exit", "reason", "marker_f12")
				running = false
				continue
			}
			if ev.key.scancode == .F11 || ev.key.key == sdl3.K_F11 {
				emit_simple_event(&b, "marker", "key", "F11")
				continue
			}
			kev := key_event_from_sdl(ev.key)
			res := keymap.resolve(&km, &resolver, path[:], kev)
			emit_key_event(&b, "key_down", ev.key, kev, res)
		case .KEY_UP:
			if ev.key.scancode == .F12 || ev.key.key == sdl3.K_F12 || ev.key.scancode == .F11 || ev.key.key == sdl3.K_F11 {
				continue
			}
			kev := key_event_from_sdl(ev.key)
			res := keymap.resolve(&km, &resolver, path[:], kev)
			emit_key_event(&b, "key_up", ev.key, kev, res)
		case .TEXT_INPUT:
			txt := string(ev.text.text)
			emit_simple_event(&b, "text_input", "text", txt)
		}
	}
}
