package term

// The corner of a pane its status pill sits in (chrome-on-demand 9q): one default and one per
// program, like a browser's settings per site. The Find bar and the automation banner use the
// same corner.
//
// config.json5 keeps it as
//
//	status_corner: { default: "top-right", programs: { "tmux": "bottom-right" } }
//
// Dragging the pill changes only that value in the file; everything else in it stays as the
// user wrote it.

import "core:encoding/json"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:unicode/utf8"
import gui_widgets "../../../packages/gui/widgets"
import hl "../../../packages/headless"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

Status_Corner :: enum u8 {
	Top_Right,
	Top_Left,
	Bottom_Left,
	Bottom_Right,
	Hidden, // no pill; the edge line stays
}

@(private = "file")
CORNER_NAMES := [Status_Corner]string {
	.Top_Right    = "top-right",
	.Top_Left     = "top-left",
	.Bottom_Left  = "bottom-left",
	.Bottom_Right = "bottom-right",
	.Hidden       = "hidden",
}

STATUS_CORNER_KEY :: "status_corner" // of App_Config.status_corner in config.json5
STATUS_CORNER_MAX_PROGRAMS :: 64
STATUS_CORNER_NAME_BYTES :: 64

Status_Corner_Program :: struct {
	name_buf: [STATUS_CORNER_NAME_BYTES]u8,
	name_len: int,
	corner:   Status_Corner,
}

// Status_Corner_Programs is sorted by name. It holds its texts itself, because the strings of a
// parsed config live in temp memory.
Status_Corner_Programs :: struct {
	items: [STATUS_CORNER_MAX_PROGRAMS]Status_Corner_Program,
	count: int,
}

// Status_Corner_Json is the setting as config.json5 spells it. config_parse_json5 reads it into
// App_Config.status_corner_default and status_corner_programs, and clears it.
Status_Corner_Json :: struct {
	fallback: string            `json:"default"`,
	programs: map[string]string `json:"programs"`,
}

@(private = "file")
_program_name :: proc(p: ^Status_Corner_Program) -> string {
	return string(p.name_buf[:p.name_len])
}

// _program_find returns where prog is in the sorted list, or where it would go.
@(private = "file")
_program_find :: proc(programs: ^Status_Corner_Programs, prog: string) -> (at: int, found: bool) {
	for &p, i in programs.items[:programs.count] {
		order := strings.compare(_program_name(&p), prog)
		if order >= 0 do return i, order == 0
	}
	return programs.count, false
}

// status_corner_for_program is the corner chosen for prog, else the default. cfg may be nil.
status_corner_for_program :: proc(cfg: ^App_Config, prog: string) -> Status_Corner {
	if cfg == nil do return .Top_Right
	at, found := _program_find(&cfg.status_corner_programs, prog)
	return cfg.status_corner_programs.items[at].corner if found else cfg.status_corner_default
}

// status_corner_set_program is false when prog cannot be kept: it has no name, one that is too
// long or not UTF-8, or the list is full.
status_corner_set_program :: proc(cfg: ^App_Config, prog: string, corner: Status_Corner) -> bool {
	if cfg == nil || len(prog) == 0 || len(prog) > STATUS_CORNER_NAME_BYTES || !utf8.valid_string(prog) do return false
	programs := &cfg.status_corner_programs
	at, found := _program_find(programs, prog)
	if !found {
		if programs.count == len(programs.items) do return false
		copy(programs.items[at + 1:programs.count + 1], programs.items[at:programs.count])
		programs.count += 1
		programs.items[at] = {name_len = len(prog)}
		copy(programs.items[at].name_buf[:], prog)
	}
	programs.items[at].corner = corner
	return true
}

// status_corner_reset_program gives prog the default again. False: it had no corner of its own.
status_corner_reset_program :: proc(cfg: ^App_Config, prog: string) -> bool {
	if cfg == nil do return false
	programs := &cfg.status_corner_programs
	at := _program_find(programs, prog) or_return
	copy(programs.items[at:programs.count - 1], programs.items[at + 1:programs.count])
	programs.count -= 1
	programs.items[programs.count] = {}
	return true
}

// status_corner_anchor is corner for what must stay visible: a hidden one gives way to the
// default, and a hidden default to the top right.
status_corner_anchor :: proc(cfg: ^App_Config, corner: Status_Corner) -> gui_widgets.Corner {
	corner := corner
	if corner == .Hidden && cfg != nil do corner = cfg.status_corner_default
	switch corner {
	case .Top_Left:            return .Top_Left
	case .Bottom_Left:         return .Bottom_Left
	case .Bottom_Right:        return .Bottom_Right
	case .Top_Right, .Hidden:  return .Top_Right
	}
	return .Top_Right
}

status_corner_from_anchor :: proc(corner: gui_widgets.Corner) -> Status_Corner {
	switch corner {
	case .Top_Right:    return .Top_Right
	case .Top_Left:     return .Top_Left
	case .Bottom_Left:  return .Bottom_Left
	case .Bottom_Right: return .Bottom_Right
	}
	return .Top_Right
}

// _session_program names the program in the foreground of sess; empty when none is known.
@(private = "file")
_session_program :: proc(sess: ^sess_feat.Terminal_Session, name_buf: []u8) -> string {
	return hl.clean_process_name(hl.session_foreground_process(sess, name_buf))
}

// status_corner_of_session is the corner for the program in the foreground of sess.
status_corner_of_session :: proc(cfg: ^App_Config, sess: ^sess_feat.Terminal_Session) -> Status_Corner {
	name_buf: [ZOOM_NAME_BYTES]u8
	return status_corner_for_program(cfg, _session_program(sess, name_buf[:]))
}

// ----------------------------------------------------------------------------
// config.json5
// ----------------------------------------------------------------------------

@(private = "file")
_corner_parse :: proc(name: string) -> (corner: Status_Corner, ok: bool) {
	for known, c in CORNER_NAMES do if known == name do return c, true
	return .Top_Right, false
}

// status_corner_config_take moves what the parser read into the fields the app uses. An entry
// that makes no sense is reported and left out; the rest of the config still counts.
status_corner_config_take :: proc(cfg: ^App_Config) {
	read := cfg.status_corner
	cfg.status_corner = {}
	if len(read.fallback) > 0 {
		corner, ok := _corner_parse(read.fallback)
		if ok do cfg.status_corner_default = corner
		else do fmt.eprintfln("term: config: %s.default: %q is not a corner", STATUS_CORNER_KEY, read.fallback)
	}
	for prog, name in read.programs {
		corner, ok := _corner_parse(name)
		if !ok {
			fmt.eprintfln("term: config: %s.programs: %q is not a corner, for %q", STATUS_CORNER_KEY, name, prog)
		} else if !status_corner_set_program(cfg, prog, corner) {
			fmt.eprintfln("term: config: %s.programs: cannot keep %q (at most %d names of up to %d bytes)", STATUS_CORNER_KEY, prog, STATUS_CORNER_MAX_PROGRAMS, STATUS_CORNER_NAME_BYTES)
		}
	}
}

// _corner_value is the setting as JSON5, for a key that is indented by two spaces.
@(private = "file")
_corner_value :: proc(cfg: ^App_Config, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "{{\n    default: \"%s\",\n    programs: {{", CORNER_NAMES[cfg.status_corner_default])
	for &p in cfg.status_corner_programs.items[:cfg.status_corner_programs.count] {
		strings.write_string(&b, "\n      ")
		_, _ = io.write_quoted_string(strings.to_writer(&b), _program_name(&p), for_json = true) // a builder does not fail
		fmt.sbprintf(&b, ": \"%s\",", CORNER_NAMES[p.corner])
	}
	if cfg.status_corner_programs.count > 0 do strings.write_string(&b, "\n    ")
	strings.write_string(&b, "},\n  }")
	return strings.to_string(b)
}

// status_corner_config_edit returns source, a config that parses, with cfg's corners in it. It
// replaces the value of the one key, or adds the key at the end.
status_corner_config_edit :: proc(source: string, cfg: ^App_Config, allocator := context.temp_allocator) -> (edited: string, ok: bool) {
	value := _corner_value(cfg, allocator)
	if len(strings.trim_space(source)) == 0 {
		return strings.concatenate({"{\n  ", STATUS_CORNER_KEY, ": ", value, ",\n}\n"}, allocator), true
	}

	t := json.make_tokenizer(source, .JSON5)
	token, err := json.get_token(&t)
	if err != nil || token.kind != .Open_Brace do return "", false
	depth := 1
	value_start := -1 // of the key's value, once it was seen
	key_next, is_ours := true, false
	for {
		last := token
		token, err = json.get_token(&t)
		if err != nil do return "", false
		start, end := token.offset, token.offset + len(token.text)
		if is_ours && value_start < 0 && token.kind != .Colon do value_start = start

		#partial switch token.kind {
		case .Open_Brace, .Open_Bracket:
			depth += 1
		case .Close_Brace, .Close_Bracket:
			depth -= 1
		}
		if depth == 0 {
			if value_start >= 0 do return "", false // the key has no value
			before := source[:last.offset + len(last.text)]
			comma := "" if last.kind == .Comma || last.kind == .Open_Brace else ","
			between := source[len(before):start]
			newline := "" if strings.has_suffix(between, "\n") else "\n"
			return strings.concatenate({before, comma, between, newline, "  ", STATUS_CORNER_KEY, ": ", value, ",\n", source[start:]}, allocator), true
		}
		if depth > 1 do continue

		if value_start >= 0 {
			// The value ends here: it is a single token, or this closes it.
			return strings.concatenate({source[:value_start], value, source[end:]}, allocator), true
		}
		if token.kind == .Comma {
			key_next = true
		} else if key_next {
			key_next = false
			is_ours = strings.trim(token.text, "\"'") == STATUS_CORNER_KEY
		}
	}
}

// status_corner_save changes one corner in the config file at path: that of program, or the
// default when program is empty; nil takes program's corner away. The rest is read from the
// file again, since another window may have changed it.
status_corner_save :: proc(path, program: string, corner: Maybe(Status_Corner)) -> (failure: string) {
	// A config that is a link, as dotfile managers make, stays one.
	real_buf: [4096]u8 // PATH_MAX is at most this on macOS and Linux
	real := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator), raw_data(real_buf[:]))
	if real == nil do return fmt.tprintf("cannot find %q", path)
	target := string(real)

	source, read_err := os.read_entire_file(target, context.temp_allocator)
	if read_err != nil do return fmt.tprintf("cannot read %q (%v)", path, read_err)
	cfg := new(App_Config, context.temp_allocator)
	if !config_parse_json5(cfg, source) do return fmt.tprintf("%q is not valid JSON5", path)

	chosen, set := corner.?
	switch {
	case program == "":
		cfg.status_corner_default = chosen // nil: back to the built-in default
	case set:
		if !status_corner_set_program(cfg, program, chosen) do return fmt.tprintf("cannot keep a corner for %q", program)
	case:
		_ = status_corner_reset_program(cfg, program)
	}
	edited, ok := status_corner_config_edit(string(source), cfg)
	if !ok do return fmt.tprintf("cannot edit %q", path)

	// Never leave half a config behind: write a new file, then put it in place.
	info, stat_err := os.stat(target, context.temp_allocator)
	if stat_err != nil do return fmt.tprintf("cannot read %q (%v)", path, stat_err)
	tmp := fmt.tprintf("%s.tmp.%d", target, os.get_pid())
	err := os.write_entire_file(tmp, edited, info.mode)
	if err == nil do err = os.rename(tmp, target)
	if err != nil {
		_ = os.remove(tmp)
		return fmt.tprintf("cannot write %q (%v)", path, err)
	}
	return ""
}

// app_move_status_corner is the drop of a pane's status pill: the corner is for the program that
// runs there, or the default when none is known. When it cannot be saved it holds until Term ends.
app_move_status_corner :: proc(app: ^Term_App, pane_id: u32, corner: Status_Corner) {
	pane := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if pane == nil || pane.session == nil do return // it closed since the drop
	name_buf: [ZOOM_NAME_BYTES]u8
	program := _session_program(pane.session, name_buf[:])
	if program == "" {
		app.config.status_corner_default = corner
	} else if !status_corner_set_program(&app.config, program, corner) {
		fmt.eprintfln("term: status corner: cannot keep one for %q", program)
		return
	}

	path, found := config_resolve_path()
	if !found do path, found = config_ensure_default_file()
	failure := status_corner_save(path, program, corner) if found else "no config file"
	if failure != "" do fmt.eprintfln("term: status corner: not saved: %s", failure)
}
