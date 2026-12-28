package term

// User-picked program icons (chrome-on-demand 9r, tier 1).
// Configured in config.json5 as:
//
//	program_icons: { "nvim": "~/icons/nvim.png" }
//
// Entries are stored in a fixed sorted array inside App_Config so lookup is
// zero-allocation and independent of the JSON5 parse temp allocator. Images are
// decoded on config apply/reload (bounded by ICON_FILE_MAX_BYTES) and copied
// into 64x64 premultiplied RGBA8 GPU textures via icon_copy_square_premul.

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"
import "vendor:sdl3"
import stbi "vendor:stb/image"
import extension "../../../packages/vt/extension"
import tabs_feat "../../features/tabs"
import plat_win "../../platform/window"

PROGRAM_ICONS_KEY       :: "program_icons"
PROGRAM_ICON_CFG_MAX    :: 64
PROGRAM_ICON_NAME_BYTES :: 64
PROGRAM_ICON_PATH_BYTES :: 512
ICON_FILE_MAX_BYTES     :: 4 * 1024 * 1024 // 4 MiB cap on user-picked icon files

User_Icon_Entry :: struct {
	name_buf: [PROGRAM_ICON_NAME_BYTES]u8,
	name_len: int,
	path_buf: [PROGRAM_ICON_PATH_BYTES]u8,
	path_len: int,
}

// User_Icon_Config holds program->path overrides sorted by lowercase program name.
User_Icon_Config :: struct {
	items: [PROGRAM_ICON_CFG_MAX]User_Icon_Entry,
	count: int,
}

user_icon_entry_name :: proc(e: ^User_Icon_Entry) -> string {
	return string(e.name_buf[:e.name_len])
}

user_icon_entry_path :: proc(e: ^User_Icon_Entry) -> string {
	return string(e.path_buf[:e.path_len])
}

@(private = "file")
_user_icon_find :: proc(cfg: ^User_Icon_Config, prog_lower: string) -> (at: int, found: bool) {
	for &item, i in cfg.items[:cfg.count] {
		order := strings.compare(user_icon_entry_name(&item), prog_lower)
		if order >= 0 do return i, order == 0
	}
	return cfg.count, false
}

// user_icon_set stores or updates a program->path mapping. Returns false on
// empty/invalid UTF-8/overlong values or when the fixed table is full.
user_icon_set :: proc(cfg: ^User_Icon_Config, prog, path: string) -> bool {
	if cfg == nil || len(prog) == 0 || len(prog) > PROGRAM_ICON_NAME_BYTES || !utf8.valid_string(prog) do return false
	if len(path) == 0 || len(path) > PROGRAM_ICON_PATH_BYTES || !utf8.valid_string(path) do return false
	name_buf: [PROGRAM_ICON_NAME_BYTES]u8
	low := icon_lower_ascii(prog, name_buf[:])
	at, found := _user_icon_find(cfg, low)
	if !found {
		if cfg.count == len(cfg.items) do return false
		copy(cfg.items[at + 1:cfg.count + 1], cfg.items[at:cfg.count])
		cfg.count += 1
	}
	entry := &cfg.items[at]
	entry^ = {name_len = len(low), path_len = len(path)}
	copy(entry.name_buf[:], low)
	copy(entry.path_buf[:], path)
	return true
}

// user_icon_remove deletes the mapping for prog. Returns false if not present.
user_icon_remove :: proc(cfg: ^User_Icon_Config, prog: string) -> bool {
	if cfg == nil || len(prog) == 0 || len(prog) > PROGRAM_ICON_NAME_BYTES do return false
	name_buf: [PROGRAM_ICON_NAME_BYTES]u8
	low := icon_lower_ascii(prog, name_buf[:])
	at := _user_icon_find(cfg, low) or_return
	copy(cfg.items[at:cfg.count - 1], cfg.items[at + 1:cfg.count])
	cfg.count -= 1
	cfg.items[cfg.count] = {}
	return true
}

// user_icon_path_for returns the configured path for prog (case-insensitive).
user_icon_path_for :: proc(cfg: ^User_Icon_Config, prog: string) -> (path: string, found: bool) {
	if cfg == nil || len(prog) == 0 || len(prog) > PROGRAM_ICON_NAME_BYTES do return "", false
	name_buf: [PROGRAM_ICON_NAME_BYTES]u8
	low := icon_lower_ascii(prog, name_buf[:])
	at, ok := _user_icon_find(cfg, low)
	if !ok do return "", false
	return user_icon_entry_path(&cfg.items[at]), true
}

// user_icon_config_take moves parsed JSON5 program_icons into App_Config's fixed
// sorted table and clears the temporary map.
user_icon_config_take :: proc(cfg: ^App_Config) {
	if cfg == nil do return
	read := cfg.program_icons
	cfg.program_icons = nil
	cfg.program_icons_cfg = {}
	for prog, path in read {
		_ = user_icon_set(&cfg.program_icons_cfg, prog, path)
	}
}

// user_icon_load_file reads, validates, decodes, center-crops, and premultiplies
// a user-picked icon file into dst (ICON_SIZE x ICON_SIZE RGBA8).
user_icon_load_file :: proc(raw_path: string, dst: []u8) -> bool {
	if len(raw_path) == 0 || len(dst) < ICON_BYTES do return false
	path := config_expand_path(raw_path, context.temp_allocator)
	if !os.is_file(path) do return false
	if fi, err := os.stat(path, context.temp_allocator); err != nil || fi.size <= 0 || fi.size > ICON_FILE_MAX_BYTES {
		return false
	}
	data, rerr := os.read_entire_file_from_path(path, context.temp_allocator)
	if rerr != nil || len(data) == 0 || len(data) > ICON_FILE_MAX_BYTES do return false

	w_c, h_c, comp_c: c.int
	if stbi.info_from_memory(raw_data(data), c.int(len(data)), &w_c, &h_c, &comp_c) == 0 do return false
	if !extension.kitty_dims_valid(int(w_c), int(h_c)) do return false

	px := stbi.load_from_memory(raw_data(data), c.int(len(data)), &w_c, &h_c, &comp_c, 4)
	if px == nil do return false
	defer stbi.image_free(px)
	w, h := int(w_c), int(h_c)
	if !extension.kitty_dims_valid(w, h) do return false
	total := u64(w) * u64(h) * 4
	return icon_copy_square_premul(([^]u8)(px)[:total], w, h, 4, dst)
}

// user_icon_config_json5 formats cfg as a JSON5 object value for config.json5.
user_icon_config_json5 :: proc(cfg: ^User_Icon_Config, allocator := context.temp_allocator) -> string {
	if cfg == nil || cfg.count == 0 do return "{}"
	b := strings.builder_make(allocator)
	strings.write_string(&b, "{")
	for &entry in cfg.items[:cfg.count] {
		strings.write_string(&b, "\n    ")
		_, _ = io.write_quoted_string(strings.to_writer(&b), user_icon_entry_name(&entry), for_json = true)
		strings.write_string(&b, ": ")
		_, _ = io.write_quoted_string(strings.to_writer(&b), user_icon_entry_path(&entry), for_json = true)
		strings.write_string(&b, ",")
	}
	strings.write_string(&b, "\n  }")
	return strings.to_string(b)
}

// user_icon_save updates or removes one program's icon path in config.json5 at
// `path`, preserving comments and unrelated keys. nil removes the override.
user_icon_save :: proc(path, program: string, icon_path: Maybe(string)) -> (failure: string) {
	real_buf: [4096]u8
	real := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator), raw_data(real_buf[:]))
	if real == nil do return fmt.tprintf("cannot find %q", path)
	target := string(real)

	source, read_err := os.read_entire_file(target, context.temp_allocator)
	if read_err != nil do return fmt.tprintf("cannot read %q (%v)", path, read_err)
	cfg := new(App_Config, context.temp_allocator)
	if !config_parse_json5(cfg, source) do return fmt.tprintf("%q is not valid JSON5", path)

	if chosen, has := icon_path.?; has {
		if !user_icon_set(&cfg.program_icons_cfg, program, chosen) {
			return fmt.tprintf("cannot keep icon for %q", program)
		}
	} else {
		_ = user_icon_remove(&cfg.program_icons_cfg, program)
	}
	value := user_icon_config_json5(&cfg.program_icons_cfg)
	return config_save_value(path, []string{PROGRAM_ICONS_KEY}, value)
}

// Icon_Picker_State bridges SDL3's async ShowOpenFileDialog callback (which may
// run on a non-main thread) back to the main event loop without touching Term_App
// off-thread. Unlock mutex before calling app_wakeup_callback (AB-BA invariant).
Icon_Picker_State :: struct {
	mutex:    sync.Mutex,
	ready:    bool, // atomic fast-path check in main loop
	active:   bool,
	canceled: bool,
	prog_buf: [PROGRAM_ICON_NAME_BYTES]u8,
	prog_len: int,
	path_buf: [PROGRAM_ICON_PATH_BYTES]u8,
	path_len: int,
}

@(private = "file")
ICON_PICKER_FILTERS := [1]sdl3.DialogFileFilter {
	{name = "Images (PNG, JPEG, BMP, GIF)", pattern = "png;jpg;jpeg;bmp;gif"},
}

@(private = "file")
_icon_picker_callback :: proc "c" (userdata: rawptr, filelist: [^]cstring, _: c.int) {
	app := (^Term_App)(userdata)
	if app == nil do return
	context = runtime.default_context()

	sync.mutex_lock(&app.icon_picker.mutex)
	app.icon_picker.path_len = 0
	if filelist != nil && filelist[0] != nil {
		chosen := string(filelist[0])
		if len(chosen) > 0 && len(chosen) <= len(app.icon_picker.path_buf) {
			app.icon_picker.path_len = copy(app.icon_picker.path_buf[:], chosen)
			app.icon_picker.canceled = false
		} else {
			app.icon_picker.canceled = true
		}
	} else {
		app.icon_picker.canceled = true
	}
	intrinsics.atomic_store_explicit(&app.icon_picker.ready, true, .Release)
	sync.mutex_unlock(&app.icon_picker.mutex)

	app_wakeup_callback(app)
}

// icon_picker_open launches the OS file dialog to pick a tier-1 icon for program.
icon_picker_open :: proc(app: ^Term_App, program: string) {
	if app == nil || len(program) == 0 || len(program) > PROGRAM_ICON_NAME_BYTES do return
	sync.mutex_lock(&app.icon_picker.mutex)
	if app.icon_picker.active {
		sync.mutex_unlock(&app.icon_picker.mutex)
		return
	}
	app.icon_picker.active = true
	app.icon_picker.canceled = false
	app.icon_picker.path_len = 0
	app.icon_picker.prog_len = copy(app.icon_picker.prog_buf[:], program)
	intrinsics.atomic_store_explicit(&app.icon_picker.ready, false, .Release)
	sync.mutex_unlock(&app.icon_picker.mutex)

	sdl3.ShowOpenFileDialog(_icon_picker_callback, app, app.window.handle, raw_data(ICON_PICKER_FILTERS[:]), c.int(len(ICON_PICKER_FILTERS)), nil, false)
}

// icon_picker_apply validates `path` as a decodable image, saves it into
// app.config.program_icons_cfg (and config.json5 when persist is true), and
// refreshes Program_Icon_Store immediately.
icon_picker_apply :: proc(app: ^Term_App, program, path: string, persist := true) -> (ok: bool, err_msg: string) {
	if app == nil || len(program) == 0 || len(path) == 0 do return false, "Invalid icon selection"
	probe: [ICON_BYTES]u8
	if !user_icon_load_file(path, probe[:]) {
		return false, "Could not load image file"
	}
	if !user_icon_set(&app.config.program_icons_cfg, program, path) {
		return false, "Cannot save program icon"
	}
	if persist {
		cfg_path, found := config_resolve_path()
		if !found do cfg_path, found = config_ensure_default_file()
		if found {
			if failure := user_icon_save(cfg_path, program, path); failure != "" {
				fmt.eprintfln("term: settings: program icon not saved: %s", failure)
			}
		}
	}
	_ = program_icon_sync_user_config(&app.gui.icons, &app.config.program_icons_cfg, force = true)
	app_mark_chrome_dirty(app)
	return true, ""
}

// icon_picker_poll drains a completed async file picker result on the main thread.
icon_picker_poll :: proc(app: ^Term_App) -> bool {
	if app == nil || !intrinsics.atomic_load_explicit(&app.icon_picker.ready, .Acquire) do return false

	prog_buf: [PROGRAM_ICON_NAME_BYTES]u8
	path_buf: [PROGRAM_ICON_PATH_BYTES]u8
	prog_len, path_len: int
	canceled: bool

	sync.mutex_lock(&app.icon_picker.mutex)
	canceled = app.icon_picker.canceled
	prog_len = copy(prog_buf[:], app.icon_picker.prog_buf[:app.icon_picker.prog_len])
	path_len = copy(path_buf[:], app.icon_picker.path_buf[:app.icon_picker.path_len])
	app.icon_picker.active = false
	intrinsics.atomic_store_explicit(&app.icon_picker.ready, false, .Release)
	sync.mutex_unlock(&app.icon_picker.mutex)

	// Restore main window key focus & first responder after the native file dialog closes
	// (works around SDL3 macOS focus loss after NSOpenPanel, libsdl-org/SDL#12684).
	plat_win.platform_bring_window_to_front(app.window.handle)
	app.window_focused = true
	app_mark_chrome_dirty(app)

	if canceled || prog_len == 0 || path_len == 0 do return false
	prog := string(prog_buf[:prog_len])
	chosen := string(path_buf[:path_len])
	if ok, err_msg := icon_picker_apply(app, prog, chosen, persist = true); !ok {
		if _, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); tab != nil {
			tab_notice_set(&app.gui.notice, tab.id, err_msg, "", time.since(app.start_time))
			app_mark_chrome_dirty(app)
		}
		return false
	}
	return true
}
