package term

// Term Settings window (Cmd+, / chrome-on-demand 9t).
// Reads App_Config directly, applies every change immediately via app_apply_config,
// and writes only the modified key to config.json5 so user comments stay intact.

import "base:intrinsics"
import "core:c"
import "core:fmt"
import "core:io"
import "core:strings"
import "core:sync"
import "core:time"
import "vendor:sdl3"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import core_theme "../../core/theme"
import plat_win "../../platform/window"

FOLDER_PICKER_PATH_BYTES :: 1024

Folder_Picker_State :: struct {
	mutex:    sync.Mutex,
	active:   bool,
	ready:    bool,
	canceled: bool,
	path_buf: [FOLDER_PICKER_PATH_BYTES]u8,
	path_len: int,
}

@(private = "file")
FONT_FAMILY_PRESETS := [?]string {
	"",
	"SF Mono",
	"Menlo",
	"JetBrains Mono",
	"Fira Code",
	"Monaco",
	"MesloLGS NF",
}

Settings_State :: struct {
	open:           bool,
	closing:        bool,
	active_section: int,
	anim:           Modal_Anim,
	last_now:       time.Duration,
	has_time:       bool,
}

Settings_Row_Id :: enum u64 {
	None = 0,
	Theme_Mode,
	Font_Size,
	Font_Family,
	Window_Blur,
	Window_Opacity,
	Pane_Opacity,
	Padding_X,
	Padding_Y,
	Scroll_Speed,
	Shell_Integration,
	Kitty_Super_Keys,
	Status_Default,
	Working_Directory,
	Drop_Animation,
	// Program-specific status corner rows: Program_Base + index into status_corner_programs.
	Program_Base     = 1000,
	// User-configured program icon rows: Icon_User_Base + index into program_icons_cfg.
	Icon_User_Base   = 2000,
	// Built-in preset program icon rows: Icon_Preset_Base + index into ICON_PRESET_PROGRAMS.
	Icon_Preset_Base = 3000,
}

@(private = "file")
ICON_PRESET_PROGRAMS := [?]string {
	"nvim",
	"vim",
	"git",
	"python",
	"node",
	"go",
	"cargo",
	"make",
	"docker",
	"ssh",
	"tmux",
	"claude",
}

@(private = "file")
SETTINGS_SECTIONS := [5]gui_widgets.Settings_Section {
	{id = 1, title = "Appearance"},
	{id = 2, title = "Terminal"},
	{id = 3, title = "Pane Corner"},
	{id = 4, title = "Window"},
	{id = 5, title = "Program Icons"},
}

@(private = "file")
CORNER_LABELS := [Status_Corner]string {
	.Top_Right    = "Top Right",
	.Top_Left     = "Top Left",
	.Bottom_Left  = "Bottom Left",
	.Bottom_Right = "Bottom Right",
	.Hidden       = "Hidden",
}

settings_open :: proc(s: ^Settings_State) {
	if s == nil do return
	s.open = true
	s.closing = false
	modal_anim_open(&s.anim)
}

settings_close :: proc(s: ^Settings_State) {
	if s == nil || !s.open do return
	s.open = false
	s.closing = true
	modal_anim_close(&s.anim)
}

settings_toggle :: proc(s: ^Settings_State) {
	if s == nil do return
	if s.open do settings_close(s)
	else do settings_open(s)
}

settings_visible :: proc(s: ^Settings_State) -> bool {
	return s != nil && (s.open || s.closing)
}

// settings_step advances the open/close spring animation and clears closing when settled.
settings_step :: proc(s: ^Settings_State, ui: ^gui.Ui, now: time.Duration) -> f32 {
	if s == nil || (!s.open && !s.closing) do return 0
	dt: f32 = 0
	if s.has_time && now > s.last_now {
		dt = min(f32(time.duration_seconds(now - s.last_now)), f32(0.05))
	} else if s.open && s.anim.t == 0 {
		dt = f32(1.0 / 60.0)
	}
	s.last_now = now
	s.has_time = true
	animating := modal_anim_update(&s.anim, dt)
	if animating && ui != nil {
		gui.request_wake(ui, now + 16 * time.Millisecond)
	} else if !s.open {
		s.closing = false
		s.has_time = false
		return 0
	}
	return modal_anim_opacity(s.anim)
}

@(private = "file")
_next_theme_mode :: proc(m: core_theme.Theme_Mode) -> core_theme.Theme_Mode {
	switch m {
	case .System: return .Dark
	case .Dark:   return .Light
	case .Light:  return .System
	}
	return .System
}

@(private = "file")
_theme_mode_display :: proc(m: core_theme.Theme_Mode) -> string {
	switch m {
	case .System:
		return "System (Light)" if core_theme.active_scheme == .Light else "System (Dark)"
	case .Dark:
		return "Dark"
	case .Light:
		return "Light"
	}
	return "System"
}

@(private = "file")
_next_font_family :: proc(cur: string) -> string {
	for preset, i in FONT_FAMILY_PRESETS {
		if strings.equal_fold(cur, preset) {
			return FONT_FAMILY_PRESETS[(i + 1) % len(FONT_FAMILY_PRESETS)]
		}
	}
	return FONT_FAMILY_PRESETS[0]
}

@(private = "file")
_folder_picker_callback :: proc "c" (userdata: rawptr, filelist: [^]cstring, _: c.int) {
	if userdata == nil do return
	context = {}
	app := (^Term_App)(userdata)
	sync.mutex_lock(&app.folder_picker.mutex)
	app.folder_picker.path_len = 0
	if filelist != nil && filelist[0] != nil {
		chosen := string(filelist[0])
		if len(chosen) > 0 && len(chosen) <= len(app.folder_picker.path_buf) {
			app.folder_picker.path_len = copy(app.folder_picker.path_buf[:], chosen)
			app.folder_picker.canceled = false
		} else {
			app.folder_picker.canceled = true
		}
	} else {
		app.folder_picker.canceled = true
	}
	intrinsics.atomic_store_explicit(&app.folder_picker.ready, true, .Release)
	sync.mutex_unlock(&app.folder_picker.mutex)
	app_wakeup_callback(app)
}

folder_picker_open :: proc(app: ^Term_App) {
	if app == nil do return
	sync.mutex_lock(&app.folder_picker.mutex)
	if app.folder_picker.active {
		sync.mutex_unlock(&app.folder_picker.mutex)
		return
	}
	app.folder_picker.active = true
	app.folder_picker.canceled = false
	app.folder_picker.path_len = 0
	intrinsics.atomic_store_explicit(&app.folder_picker.ready, false, .Release)
	sync.mutex_unlock(&app.folder_picker.mutex)

	default_dir: cstring = nil
	if len(app.config.working_directory) > 0 {
		default_dir = strings.clone_to_cstring(app.config.working_directory, context.temp_allocator)
	}
	sdl3.ShowOpenFolderDialog(_folder_picker_callback, app, app.window.handle, default_dir, false)
}

folder_picker_poll :: proc(app: ^Term_App) -> bool {
	if app == nil || !intrinsics.atomic_load_explicit(&app.folder_picker.ready, .Acquire) do return false
	path_buf: [FOLDER_PICKER_PATH_BYTES]u8
	path_len: int
	canceled: bool

	sync.mutex_lock(&app.folder_picker.mutex)
	canceled = app.folder_picker.canceled
	path_len = copy(path_buf[:], app.folder_picker.path_buf[:app.folder_picker.path_len])
	app.folder_picker.active = false
	intrinsics.atomic_store_explicit(&app.folder_picker.ready, false, .Release)
	sync.mutex_unlock(&app.folder_picker.mutex)

	plat_win.platform_bring_window_to_front(app.window.handle)
	app.window_focused = true
	app_mark_chrome_dirty(app)

	if canceled || path_len == 0 do return false
	chosen := strings.clone(string(path_buf[:path_len]))
	app.config.working_directory = chosen
	_save_string_long([]string{"working_directory"}, chosen)
	app_apply_config(app)
	app_mark_chrome_dirty(app)
	return true
}

@(private = "file")
_save_string_long :: proc(key_path: []string, s: string) {
	buf: [FOLDER_PICKER_PATH_BYTES + 64]u8
	_save_key(key_path, fmt.bprintf(buf[:], "%q", s))
}

@(private = "file")
_save_string :: proc(key_path: []string, s: string) {
	buf: [64]u8
	_save_key(key_path, fmt.bprintf(buf[:], "%q", s))
}

@(private)
_save_theme_mode :: proc(mode_str: string) {
	_save_string([]string{"theme", "mode"}, mode_str)
}

@(private = "file")
_next_corner :: proc(c: Status_Corner) -> Status_Corner {
	return Status_Corner((int(c) + 1) % len(Status_Corner))
}

@(private = "file")
_save_key :: proc(path_keys: []string, value_json5: string) {
	path, found := config_resolve_path()
	if !found do path, found = config_ensure_default_file()
	if !found {
		fmt.eprintln("term: settings: cannot locate or create config file")
		return
	}
	if failure := config_save_value(path, path_keys, value_json5); failure != "" {
		fmt.eprintfln("term: settings: not saved: %s", failure)
	}
}

@(private = "file")
_save_corner :: proc(program: string, corner: Maybe(Status_Corner)) {
	path, found := config_resolve_path()
	if !found do path, found = config_ensure_default_file()
	if !found {
		fmt.eprintln("term: settings: cannot locate or create config file")
		return
	}
	if failure := status_corner_save(path, program, corner); failure != "" {
		fmt.eprintfln("term: settings: not saved: %s", failure)
	}
}

@(private = "file")
_save_user_icon :: proc(program: string, icon_path: Maybe(string)) {
	path, found := config_resolve_path()
	if !found do path, found = config_ensure_default_file()
	if !found {
		fmt.eprintln("term: settings: cannot locate or create config file")
		return
	}
	if failure := user_icon_save(path, program, icon_path); failure != "" {
		fmt.eprintfln("term: settings: not saved: %s", failure)
	}
}

@(private = "file")
_save_bool :: proc(key_path: []string, v: bool) {
	_save_key(key_path, "true" if v else "false")
}

@(private = "file")
_save_f32 :: proc(key_path: []string, v: f32) {
	buf: [32]u8
	_save_key(key_path, fmt.bprintf(buf[:], "%.2f", v))
}

@(private = "file")
_default_blur :: proc() -> bool {
	return true when ODIN_OS == .Darwin else false
}

// gui_settings_build emits the Settings modal on ui (zero steady-state heap allocations).
gui_settings_build :: proc(ui: ^gui.Ui, s: ^Settings_State, cfg: ^App_Config, icons: ^Program_Icon_Store = nil) -> (res: gui_widgets.Settings_Result, shown: bool) {
	if ui == nil || s == nil || cfg == nil || (!s.open && !s.closing) do return {}, false
	opacity := settings_step(s, ui, gui.frame_time(ui))
	if opacity <= 0.002 && !s.open do return {}, false

	// Formatting scratch buffers on stack (gui copies all strings into its frame buffer).
	val_bufs: [16][48]u8
	key_bufs: [STATUS_CORNER_MAX_PROGRAMS][STATUS_CORNER_NAME_BYTES + 24]u8
	icon_key_bufs: [PROGRAM_ICON_CFG_MAX + len(ICON_PRESET_PROGRAMS)][PROGRAM_ICON_NAME_BYTES + 20]u8
	rows: [16 + STATUS_CORNER_MAX_PROGRAMS + PROGRAM_ICON_CFG_MAX + len(ICON_PRESET_PROGRAMS)]gui_widgets.Settings_Row
	rc := 0

	// --- Appearance (section 0) ---
	tmode := config_resolve_theme_mode(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Theme_Mode),
		section     = 0,
		label       = "Colors",
		key_label   = "Follow macOS appearance or choose dark/light mode",
		value_text  = _theme_mode_display(tmode),
		kind        = .Choice,
		changed     = tmode != .System,
		reset_label = "Reset to System",
	}
	rc += 1

	fs := config_resolve_font_size(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Font_Size),
		section     = 0,
		label       = "Text Size",
		key_label   = "Terminal font size in points",
		value_text  = fmt.bprintf(val_bufs[0][:], "%.1f pt", fs),
		kind        = .Stepper,
		changed     = abs(fs - DEFAULT_FONT_SIZE) > 0.05,
		reset_label = "Reset to 13",
	}
	rc += 1

	fam := cfg.font.family if len(cfg.font.family) > 0 else "System monospace"
	rows[rc] = {
		id          = u64(Settings_Row_Id.Font_Family),
		section     = 0,
		label       = "Font",
		key_label   = "Click to cycle monospace fonts (or edit config.json5)",
		value_text  = fam,
		kind        = .Choice,
		changed     = len(cfg.font.family) > 0,
		reset_label = "Reset to System",
	}
	rc += 1

	blur := config_resolve_window_blur(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Window_Blur),
		section     = 0,
		label       = "Window Blur",
		key_label   = "Translucent desktop blur behind the window",
		kind        = .Toggle,
		on          = blur,
		changed     = blur != _default_blur(),
		reset_label = "Reset to on" if _default_blur() else "Reset to off",
	}
	rc += 1

	win_op := cfg.window.opacity if cfg.window.opacity >= 0 else cfg.window_opacity
	rows[rc] = {
		id          = u64(Settings_Row_Id.Window_Opacity),
		section     = 0,
		label       = "Window Opacity",
		key_label   = "Overall transparency of the window background",
		value_text  = "Auto" if win_op < 0 else fmt.bprintf(val_bufs[1][:], "%.0f%%", win_op * 100),
		kind        = .Stepper,
		changed     = win_op >= 0,
		reset_label = "Reset to auto",
	}
	rc += 1

	def_pane_op := DEFAULT_PANE_OPACITY_BLUR if blur else DEFAULT_PANE_OPACITY_SOLID
	pane_op := config_resolve_pane_opacity(cfg, -1, blur)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Pane_Opacity),
		section     = 0,
		label       = "Pane Background",
		key_label   = "Opacity of each terminal pane surface",
		value_text  = fmt.bprintf(val_bufs[2][:], "%.0f%%", pane_op * 100),
		kind        = .Stepper,
		changed     = cfg.pane.opacity >= 0 || cfg.pane_opacity >= 0,
		reset_label = fmt.bprintf(val_bufs[3][:], "Reset to %.0f%%", def_pane_op * 100),
	}
	rc += 1

	// --- Terminal (section 1) ---
	px, py := config_resolve_padding(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Padding_X),
		section     = 1,
		label       = "Horizontal Padding",
		key_label   = "Left and right margin inside terminal panes",
		value_text  = fmt.bprintf(val_bufs[4][:], "%.0f pt", px),
		kind        = .Stepper,
		changed     = abs(px - DEFAULT_PANE_PAD_X) > 0.05,
		reset_label = "Reset to 4",
	}
	rc += 1

	rows[rc] = {
		id          = u64(Settings_Row_Id.Padding_Y),
		section     = 1,
		label       = "Vertical Padding",
		key_label   = "Top and bottom margin inside terminal panes",
		value_text  = fmt.bprintf(val_bufs[5][:], "%.0f pt", py),
		kind        = .Stepper,
		changed     = abs(py - DEFAULT_PANE_PAD_Y) > 0.05,
		reset_label = "Reset to 4",
	}
	rc += 1

	spd := config_resolve_scroll_multiplier(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Scroll_Speed),
		section     = 1,
		label       = "Scroll Speed",
		key_label   = "Mouse wheel and trackpad scroll speed",
		value_text  = fmt.bprintf(val_bufs[6][:], "%.2f×", spd),
		kind        = .Stepper,
		changed     = abs(spd - 1.0) > 0.01,
		reset_label = "Reset to 1.00×",
	}
	rc += 1

	si := config_resolve_shell_integration(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Shell_Integration),
		section     = 1,
		label       = "Shell Integration",
		key_label   = "Detect running commands, exit status, and folder",
		kind        = .Toggle,
		on          = si,
		changed     = !si,
		reset_label = "Reset to on",
	}
	rc += 1

	ksk := config_resolve_kitty_super_keys(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Kitty_Super_Keys),
		section     = 1,
		label       = "Command Keys in Terminal",
		key_label   = "Pass unbound Command shortcuts to terminal apps (e.g. Neovim)",
		kind        = .Toggle,
		on          = ksk,
		changed     = ksk,
		reset_label = "Reset to off",
	}
	rc += 1

	// --- Pane Corner (section 2) ---
	rows[rc] = {
		id          = u64(Settings_Row_Id.Status_Default),
		section     = 2,
		label       = "Default Corner",
		key_label   = "Where pane status badges and hover buttons appear",
		value_text  = CORNER_LABELS[cfg.status_corner_default],
		kind        = .Choice,
		changed     = cfg.status_corner_default != .Top_Right,
		reset_label = "Reset to Top Right",
	}
	rc += 1

	for i in 0 ..< cfg.status_corner_programs.count {
		prog := &cfg.status_corner_programs.items[i]
		name := string(prog.name_buf[:prog.name_len])
		rows[rc] = {
			id          = u64(Settings_Row_Id.Program_Base) + u64(i),
			section     = 2,
			label       = name,
			key_label   = fmt.bprintf(key_bufs[i][:], "Custom corner when running %s", name),
			value_text  = CORNER_LABELS[prog.corner],
			kind        = .Choice,
			changed     = true,
			reset_label = "Reset",
		}
		rc += 1
	}

	// --- Window (section 3) ---
	wd := cfg.working_directory if len(cfg.working_directory) > 0 else "Inherit or Home"
	rows[rc] = {
		id           = u64(Settings_Row_Id.Working_Directory),
		section      = 3,
		label        = "Starting Folder",
		key_label    = "Folder opened by new tabs and windows",
		value_text   = wd,
		kind         = .Action,
		action_label = "Choose…",
		changed      = len(cfg.working_directory) > 0,
		reset_label  = "Reset",
	}
	rc += 1

	drop_anim := config_resolve_drop_animation(cfg)
	rows[rc] = {
		id          = u64(Settings_Row_Id.Drop_Animation),
		section     = 3,
		label       = "Drop Ripple Effect",
		key_label   = "Show a ripple animation when dropping files onto a pane",
		kind        = .Toggle,
		on          = drop_anim,
		changed     = drop_anim,
		reset_label = "Reset to off",
	}
	rc += 1

	// --- Program Icons (section 4) ---
	ik := 0
	for i in 0 ..< cfg.program_icons_cfg.count {
		entry := &cfg.program_icons_cfg.items[i]
		name := user_icon_entry_name(entry)
		rows[rc] = {
			id           = u64(Settings_Row_Id.Icon_User_Base) + u64(i),
			section      = 4,
			icon         = program_icon_preview_for_name(icons, name),
			label        = name,
			key_label    = fmt.bprintf(icon_key_bufs[ik][:], "Custom icon for %s", name),
			kind         = .Action,
			action_label = "Change…",
			changed      = true,
			reset_label  = "Reset",
		}
		ik += 1
		rc += 1
	}
	for name, i in ICON_PRESET_PROGRAMS {
		if _, has := user_icon_path_for(&cfg.program_icons_cfg, name); has do continue
		rows[rc] = {
			id           = u64(Settings_Row_Id.Icon_Preset_Base) + u64(i),
			section      = 4,
			icon         = program_icon_preview_for_name(icons, name),
			label        = name,
			key_label    = fmt.bprintf(icon_key_bufs[ik][:], "Icon shown in tabs and popups for %s", name),
			kind         = .Action,
			action_label = "Choose…",
			changed      = false,
		}
		ik += 1
		rc += 1
	}

	res = gui_widgets.settings_modal(ui, {
		title          = "Settings",
		subtitle       = "Changes apply and save to config.json5 immediately",
		close_label    = "Close Settings",
		sections       = SETTINGS_SECTIONS[:],
		active_section = s.active_section,
		rows           = rows[:rc],
		opacity        = opacity,
		theme          = term_settings_theme(term_palette()),
	})
	return res, res.shown
}

// settings_apply_result applies a Settings modal interaction immediately to app.config,
// re-applies runtime config, and persists only the changed key to config.json5.
settings_apply_result :: proc(app: ^Term_App, res: gui_widgets.Settings_Result, persist := true) {
	if app == nil do return
	if res.close {
		settings_close(&app.settings)
		app_mark_chrome_dirty(app)
		return
	}
	if res.section_changed {
		app.settings.active_section = clamp(res.section_index, 0, len(SETTINGS_SECTIONS) - 1)
		app_mark_chrome_dirty(app)
		return
	}
	if res.row_id == 0 do return

	cfg := &app.config
	if res.row_id >= u64(Settings_Row_Id.Icon_Preset_Base) {
		idx := int(res.row_id - u64(Settings_Row_Id.Icon_Preset_Base))
		if idx < 0 || idx >= len(ICON_PRESET_PROGRAMS) do return
		if res.action_clicked {
			icon_picker_open(app, ICON_PRESET_PROGRAMS[idx])
		}
		return
	}

	if res.row_id >= u64(Settings_Row_Id.Icon_User_Base) {
		idx := int(res.row_id - u64(Settings_Row_Id.Icon_User_Base))
		if idx < 0 || idx >= cfg.program_icons_cfg.count do return
		entry := &cfg.program_icons_cfg.items[idx]
		name_buf: [PROGRAM_ICON_NAME_BYTES]u8
		n := copy(name_buf[:], entry.name_buf[:entry.name_len])
		name := string(name_buf[:n])
		if res.reset_clicked {
			_ = user_icon_remove(&cfg.program_icons_cfg, name)
			if persist do _save_user_icon(name, nil)
			_ = program_icon_sync_user_config(&app.gui.icons, &cfg.program_icons_cfg, force = true)
			app_mark_chrome_dirty(app)
		} else if res.action_clicked {
			icon_picker_open(app, name)
		}
		return
	}

	if res.row_id >= u64(Settings_Row_Id.Program_Base) {
		idx := int(res.row_id - u64(Settings_Row_Id.Program_Base))
		if idx < 0 || idx >= cfg.status_corner_programs.count do return
		prog := &cfg.status_corner_programs.items[idx]
		name_buf: [STATUS_CORNER_NAME_BYTES]u8
		n := copy(name_buf[:], prog.name_buf[:prog.name_len])
		name := string(name_buf[:n])
		if res.reset_clicked {
			_ = status_corner_reset_program(cfg, name)
			if persist do _save_corner(name, nil)
		} else if res.choice_cycled {
			next := _next_corner(prog.corner)
			_ = status_corner_set_program(cfg, name, next)
			if persist do _save_corner(name, next)
		}
		app_mark_chrome_dirty(app)
		return
	}

	switch Settings_Row_Id(res.row_id) {
	case .None, .Program_Base, .Icon_User_Base, .Icon_Preset_Base:
		return

	case .Font_Family:
		next := "" if res.reset_clicked else _next_font_family(cfg.font.family)
		cfg.font.family = next
		if persist do _save_string([]string{"font", "family"}, next)

	case .Working_Directory:
		if res.reset_clicked {
			cfg.working_directory = ""
			if persist do _save_string([]string{"working_directory"}, "")
		} else if res.action_clicked {
			folder_picker_open(app)
			return
		} else {
			return
		}

	case .Theme_Mode:
		next := core_theme.Theme_Mode.System if res.reset_clicked else _next_theme_mode(config_resolve_theme_mode(cfg))
		mode_str := config_theme_mode_string(next)
		cfg.theme.mode = mode_str
		if persist do _save_string([]string{"theme", "mode"}, mode_str)
		app_apply_theme(app)
		return

	case .Font_Size:
		next := DEFAULT_FONT_SIZE if res.reset_clicked else clamp(config_resolve_font_size(cfg) + f32(res.step_delta), 8.0, 36.0)
		cfg.font.size = next
		cfg.font_size = next
		if persist do _save_f32([]string{"font", "size"}, next)

	case .Window_Blur:
		next := _default_blur() if res.reset_clicked else !config_resolve_window_blur(cfg)
		cfg.blur = next
		cfg.window.blur = next
		if persist do _save_bool([]string{"window", "blur"}, next)

	case .Window_Opacity:
		next: f32
		if res.reset_clicked {
			next = -1.0
		} else {
			cur := cfg.window.opacity if cfg.window.opacity >= 0 else cfg.window_opacity
			if cur < 0 {
				next = 0.85 if res.step_delta < 0 else 1.0
			} else {
				next = clamp(cur + f32(res.step_delta) * 0.05, 0.0, 1.0)
			}
		}
		cfg.window.opacity = next
		cfg.window_opacity = next
		if persist do _save_f32([]string{"window", "opacity"}, next)

	case .Pane_Opacity:
		blur := config_resolve_window_blur(cfg)
		next: f32
		if res.reset_clicked {
			next = -1.0
		} else {
			next = clamp(config_resolve_pane_opacity(cfg, -1, blur) + f32(res.step_delta) * 0.05, 0.0, 1.0)
		}
		cfg.pane.opacity = next
		cfg.pane_opacity = next
		if persist do _save_f32([]string{"pane", "opacity"}, next)

	case .Padding_X:
		px, _ := config_resolve_padding(cfg)
		next := DEFAULT_PANE_PAD_X if res.reset_clicked else clamp(px + f32(res.step_delta) * 2.0, 0.0, 48.0)
		cfg.padding.x = next
		cfg.pad_x = next
		if persist do _save_f32([]string{"padding", "x"}, next)

	case .Padding_Y:
		_, py := config_resolve_padding(cfg)
		next := DEFAULT_PANE_PAD_Y if res.reset_clicked else clamp(py + f32(res.step_delta) * 2.0, 0.0, 48.0)
		cfg.padding.y = next
		cfg.pad_y = next
		if persist do _save_f32([]string{"padding", "y"}, next)

	case .Scroll_Speed:
		next := f32(1.0) if res.reset_clicked else clamp(config_resolve_scroll_multiplier(cfg) + f32(res.step_delta) * 0.25, 0.25, 5.0)
		cfg.scroll_speed = next
		cfg.scroll_multiplier = next
		if persist do _save_f32([]string{"scroll_speed"}, next)

	case .Shell_Integration:
		next := true if res.reset_clicked else !config_resolve_shell_integration(cfg)
		cfg.shell_integration = next
		if persist do _save_bool([]string{"shell_integration"}, next)

	case .Kitty_Super_Keys:
		next := false if res.reset_clicked else !config_resolve_kitty_super_keys(cfg)
		cfg.kitty_super_keys = next
		if persist do _save_bool([]string{"kitty_super_keys"}, next)

	case .Status_Default:
		next := Status_Corner.Top_Right if res.reset_clicked else _next_corner(cfg.status_corner_default)
		cfg.status_corner_default = next
		if persist do _save_corner("", next)
		app_mark_chrome_dirty(app)
		return

	case .Drop_Animation:
		next := false if res.reset_clicked else !config_resolve_drop_animation(cfg)
		cfg.drop.animation = next
		cfg.drop_animation = next
		if persist do _save_bool([]string{"drop", "animation"}, next)
	}

	app_apply_config(app)
	app_mark_chrome_dirty(app)
}

// Keep unused imports clean (io reserved for future string editing).
@(private = "file")
_ :: io.Error
@(private = "file")
_ :: strings.Builder
