package term

// Term Configuration, Visual Constants & Color Palette
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "vendor:sdl3"
import ui "../../core/theme"
import plat_font "../../platform/font"
import rt "../../features/session_runtime"

DEFAULT_WINDOW_WIDTH:  i32 : 1280
DEFAULT_WINDOW_HEIGHT: i32 : 800
DEFAULT_FONT_SIZE:     f32 : 13.0

Window_Config :: struct {
	width:   i32  `json:"width"`,
	height:  i32  `json:"height"`,
	blur:    bool `json:"blur"`,
	opacity: f32  `json:"opacity"`,
}

Font_Config :: struct {
	size:   f32    `json:"size"`,
	family: string `json:"family"`,
	path:   string `json:"path"`,
}

Padding_Config :: struct {
	x: f32 `json:"x"`,
	y: f32 `json:"y"`,
}

Drop_Config :: struct {
	animation: bool `json:"animation"`,
}

Pane_Config :: struct {
	opacity: f32 `json:"opacity"`,
}

// Theme_Config holds color scheme and overrides driven from config.json5.
// `mode` is "system" (default: follows OS appearance), "dark", or "light".
// Colors use "#RRGGBB" hex strings; empty strings keep the built-in dark/light
// palette defaults. background, foreground and cursor are the terminal's
// default colours; palette[i] is ANSI colour i.
Theme_Config :: struct {
	mode:                  string     `json:"mode"`,
	background:            string     `json:"background"`,
	foreground:            string     `json:"foreground"`,
	cursor:                string     `json:"cursor"`,
	palette:               [16]string `json:"palette"`,
	hyperlink_openable_bg: string     `json:"hyperlink_openable_bg"`,
	hyperlink_blocked_bg:  string     `json:"hyperlink_blocked_bg"`,
}

App_Config :: struct {
	window_width:   i32            `json:"window_width"`,
	window_height:  i32            `json:"window_height"`,
	width:          i32            `json:"width"`,
	height:         i32            `json:"height"`,
	window:         Window_Config  `json:"window"`,
	font_size:      f32            `json:"font_size"`,
	font:           Font_Config    `json:"font"`,
	pad_x:          f32            `json:"pad_x"`,
	pad_y:          f32            `json:"pad_y"`,
	padding:        Padding_Config `json:"padding"`,
	theme:          Theme_Config   `json:"theme"`,
	blur:           bool           `json:"blur"`,
	window_opacity: f32            `json:"window_opacity"`,
	pane_opacity:   f32            `json:"pane_opacity"`,
	pane:           Pane_Config    `json:"pane"`,
	scroll_multiplier: f32         `json:"scroll_multiplier"`,
	scroll_speed:      f32         `json:"scroll_speed"`,
	working_directory: string      `json:"working_directory"`,
	drop_animation:    bool        `json:"drop_animation"`,
	drop:              Drop_Config `json:"drop"`,
	shell_integration: bool        `json:"shell_integration"`,
	kitty_super_keys:  bool        `json:"kitty_super_keys"`,
	status_corner:     Status_Corner_Json `json:"status_corner"`, // empty once parsed
	status_corner_default:  Status_Corner          `json:"-"`,
	status_corner_programs: Status_Corner_Programs `json:"-"`,
	program_icons:          map[string]string      `json:"program_icons"`, // empty once parsed
	program_icons_cfg:      User_Icon_Config       `json:"-"`,
}

// config_init_default resets cfg to built-in defaults in place.
// App_Config is ~43 KiB (inline fixed arrays for status corners and user icons),
// so producers populate it through a pointer instead of returning it by value
// (returning a large struct into a field in a multi-return assignment causes
// LLVM to unpack the entire aggregate byte-by-byte into >125k IR lines).
config_init_default :: proc(cfg: ^App_Config) {
	if cfg == nil do return
	default_blur := true when ODIN_OS == .Darwin else false
	cfg^ = {}
	cfg.window_width = DEFAULT_WINDOW_WIDTH
	cfg.window_height = DEFAULT_WINDOW_HEIGHT
	cfg.font_size = 0
	cfg.pad_x = -1.0
	cfg.pad_y = -1.0
	cfg.padding = {x = -1.0, y = -1.0}
	cfg.blur = default_blur
	cfg.window_opacity = -1.0
	cfg.pane_opacity = -1.0
	cfg.pane = {opacity = -1.0}
	cfg.scroll_multiplier = 1.0
	cfg.scroll_speed = 1.0
	cfg.window = {blur = default_blur, opacity = -1.0}
	cfg.drop_animation = false
	cfg.drop = {animation = false}
	cfg.shell_integration = true
	cfg.kitty_super_keys = false
}

DEFAULT_PANE_PAD_X: f32 : 4.0
DEFAULT_PANE_PAD_Y: f32 : 4.0

// config_resolve_padding extracts configured pad_x and pad_y, falling back to default (4.0).
config_resolve_padding :: proc(cfg: ^App_Config) -> (pad_x, pad_y: f32) {
	pad_x = DEFAULT_PANE_PAD_X
	pad_y = DEFAULT_PANE_PAD_Y
	if cfg != nil {
		if cfg.padding.x >= 0 do pad_x = cfg.padding.x
		else if cfg.pad_x >= 0 do pad_x = cfg.pad_x

		if cfg.padding.y >= 0 do pad_y = cfg.padding.y
		else if cfg.pad_y >= 0 do pad_y = cfg.pad_y
	}
	return pad_x, pad_y
}

// config_resolve_font_size extracts effective font size from config,
// falling back to fallback_size (or DEFAULT_FONT_SIZE = 14.0) if unset or non-positive.
config_resolve_font_size :: proc(cfg: ^App_Config, fallback_size: f32 = DEFAULT_FONT_SIZE) -> f32 {
	if cfg != nil {
		if cfg.font.size > 0 do return cfg.font.size
		if cfg.font_size > 0 do return cfg.font_size
	}
	if fallback_size > 0 do return fallback_size
	return DEFAULT_FONT_SIZE
}

// config_resolve_window_dimensions extracts effective width & height from config,
// falling back to defaults (1280x800) if unset or non-positive.
config_resolve_window_dimensions :: proc(cfg: ^App_Config) -> (width, height: i32) {
	if cfg == nil do return DEFAULT_WINDOW_WIDTH, DEFAULT_WINDOW_HEIGHT

	w := cfg.window_width
	if cfg.width > 0 do w = cfg.width
	if cfg.window.width > 0 do w = cfg.window.width

	h := cfg.window_height
	if cfg.height > 0 do h = cfg.height
	if cfg.window.height > 0 do h = cfg.window.height

	if w <= 0 do w = DEFAULT_WINDOW_WIDTH
	if h <= 0 do h = DEFAULT_WINDOW_HEIGHT

	return w, h
}

// config_resolve_window_blur checks whether native window blur/vibrancy is enabled.
config_resolve_window_blur :: proc(cfg: ^App_Config) -> bool {
	if cfg == nil do return false
	if !cfg.blur do return false
	if !cfg.window.blur do return false
	return true
}

// config_resolve_window_opacity returns the window background opacity (0.0 = fully transparent/blur, 1.0 = solid).
config_resolve_window_opacity :: proc(cfg: ^App_Config) -> f32 {
	if cfg == nil do return 0.0
	if cfg.window.opacity >= 0.0 do return clamp(cfg.window.opacity, 0.0, 1.0)
	if cfg.window_opacity >= 0.0 do return clamp(cfg.window_opacity, 0.0, 1.0)
	return 0.0
}

DEFAULT_PANE_OPACITY_BLUR: f32 : 0.45
DEFAULT_PANE_OPACITY_SOLID: f32 : 1.0

// config_resolve_pane_opacity returns the terminal pane opacity (0.0 = fully transparent, 1.0 = solid).
config_resolve_pane_opacity :: proc(cfg: ^App_Config, window_opacity: f32 = -1.0, blur_enabled: bool = false) -> f32 {
	if cfg != nil {
		if cfg.pane.opacity >= 0.0 do return clamp(cfg.pane.opacity, 0.0, 1.0)
		if cfg.pane_opacity >= 0.0 do return clamp(cfg.pane_opacity, 0.0, 1.0)
		if cfg.window.opacity >= 0.0 do return clamp(cfg.window.opacity, 0.0, 1.0)
		if cfg.window_opacity >= 0.0 do return clamp(cfg.window_opacity, 0.0, 1.0)
	}
	if window_opacity >= 0.0 do return clamp(window_opacity, 0.0, 1.0)
	return DEFAULT_PANE_OPACITY_BLUR if blur_enabled else DEFAULT_PANE_OPACITY_SOLID
}

// config_resolve_scroll_multiplier extracts effective scroll speed multiplier (default 1.0).
config_resolve_scroll_multiplier :: proc(cfg: ^App_Config) -> f32 {
	if cfg == nil do return 1.0
	if cfg.scroll_multiplier > 0.0 do return cfg.scroll_multiplier
	if cfg.scroll_speed > 0.0 do return cfg.scroll_speed
	return 1.0
}

// config_resolve_drop_animation checks whether drag & drop visual ripple & tactile animation is enabled (default false).
config_resolve_drop_animation :: proc(cfg: ^App_Config) -> bool {
	if cfg == nil do return false
	if cfg.drop.animation do return true
	if cfg.drop_animation do return true
	return false
}

// config_resolve_shell_integration checks whether automatic shell integration is enabled (default true).
config_resolve_shell_integration :: proc(cfg: ^App_Config) -> bool {
	if cfg == nil do return true
	return cfg.shell_integration
}

// config_resolve_kitty_super_keys checks whether Cmd+Left/Right/Delete/Backspace
// are sent as Kitty keyboard protocol sequences under kitty flags instead of
// Term's macOS line-editing shortcuts (^A/^E/^U) (default false).
config_resolve_kitty_super_keys :: proc(cfg: ^App_Config) -> bool {
	if cfg == nil do return false
	return cfg.kitty_super_keys
}

_config_hex_digit :: proc(c: u8) -> (int, bool) {
	switch c {
	case '0'..='9': return int(c - '0'), true
	case 'a'..='f': return int(c - 'a' + 10), true
	case 'A'..='F': return int(c - 'A' + 10), true
	}
	return 0, false
}

_config_hex_byte :: proc(s: string) -> (u8, bool) {
	if len(s) < 2 do return 0, false
	hi, ok1 := _config_hex_digit(s[0])
	lo, ok2 := _config_hex_digit(s[1])
	if !ok1 || !ok2 do return 0, false
	return u8((hi << 4) | lo), true
}

// _config_parse_hex_color parses "#RRGGBB" (or "RRGGBB") into an opaque color.
_config_parse_hex_color :: proc(s: string) -> ([4]f32, bool) {
	p := strings.trim_space(s)
	if len(p) > 0 && p[0] == '#' do p = p[1:]
	if len(p) != 6 do return {}, false
	r, ok1 := _config_hex_byte(p[0:2])
	g, ok2 := _config_hex_byte(p[2:4])
	b, ok3 := _config_hex_byte(p[4:6])
	if !ok1 || !ok2 || !ok3 do return {}, false
	return {f32(r) / 255.0, f32(g) / 255.0, f32(b) / 255.0, 1.0}, true
}

// config_resolve_theme_mode resolves theme.mode ("system", "dark", "light"),
// defaulting to .System (follows OS appearance).
config_resolve_theme_mode :: proc(cfg: ^App_Config) -> ui.Theme_Mode {
	if cfg == nil do return .System
	raw := strings.trim_space(cfg.theme.mode)
	if len(raw) == 0 do return .System
	if strings.equal_fold(raw, "dark") do return .Dark
	if strings.equal_fold(raw, "light") do return .Light
	return .System
}

// config_theme_mode_string returns the canonical JSON5 string for mode.
config_theme_mode_string :: proc "contextless" (mode: ui.Theme_Mode) -> string {
	switch mode {
	case .System: return "system"
	case .Dark:   return "dark"
	case .Light:  return "light"
	}
	return "system"
}

// config_resolve_color_scheme turns theme.mode + OS system theme into a
// concrete .Dark or .Light Color_Scheme (.UNKNOWN falls back to .Dark).
config_resolve_color_scheme :: proc(cfg: ^App_Config, system_theme: sdl3.SystemTheme) -> ui.Color_Scheme {
	switch config_resolve_theme_mode(cfg) {
	case .Dark:   return .Dark
	case .Light:  return .Light
	case .System: return .Light if system_theme == .LIGHT else .Dark
	}
	return .Dark
}

// config_resolve_hyperlink_colors resolves the hover highlight colors for scheme,
// falling back to the built-in theme tokens when the config omits them.
config_resolve_hyperlink_colors :: proc(cfg: ^App_Config, scheme := ui.Color_Scheme.Dark) -> (openable, blocked: [4]f32) {
	p := ui.chrome_palette_for(scheme)
	openable = p.hyperlink_openable_bg
	blocked = p.hyperlink_blocked_bg
	if cfg == nil do return
	if len(cfg.theme.hyperlink_openable_bg) > 0 {
		if c, ok := _config_parse_hex_color(cfg.theme.hyperlink_openable_bg); ok do openable = c
	}
	if len(cfg.theme.hyperlink_blocked_bg) > 0 {
		if c, ok := _config_parse_hex_color(cfg.theme.hyperlink_blocked_bg); ok do blocked = c
	}
	return
}

// config_resolve_terminal_theme resolves the terminal theme for scheme: the
// built-in dark (Catppuccin Mocha) or light (Catppuccin Latte) palette with the
// config's overrides. foreground, background and cursor are the default colours
// (SGR 39, SGR 49, the text cursor), not palette entries; palette[i] is ANSI
// colour i. changed = true when any override applied.
config_resolve_terminal_theme :: proc(cfg: ^App_Config, scheme := ui.Color_Scheme.Dark) -> (theme: ui.Terminal_Theme, changed: bool) {
	theme = ui.terminal_theme_for(scheme)
	if cfg == nil do return theme, false
	override :: proc(spec: string, into: ^[3]u8) -> bool {
		if len(spec) == 0 do return false
		c := _config_parse_hex_color(spec) or_return
		into^ = {u8(c[0] * 255 + 0.5), u8(c[1] * 255 + 0.5), u8(c[2] * 255 + 0.5)}
		return true
	}
	for i in 0..<16 do changed |= override(cfg.theme.palette[i], &theme.palette[i])
	changed |= override(cfg.theme.foreground, &theme.foreground)
	changed |= override(cfg.theme.background, &theme.background)
	changed |= override(cfg.theme.cursor, &theme.cursor)
	return theme, changed
}

// config_resolve_font_path resolves custom font configuration (explicit path or family name).
config_resolve_font_path :: proc(cfg: ^App_Config, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	if cfg == nil do return "", false
	if len(cfg.font.path) > 0 {
		expanded := config_expand_path(cfg.font.path, allocator)
		if os.is_file(expanded) do return expanded, true
	}
	if len(cfg.font.family) > 0 {
		if p, found := plat_font.platform_query_font_by_name(cfg.font.family, allocator); found {
			return p, true
		}
	}
	return "", false
}

// config_expand_path resolves ~ and ~/ prefixes against user's $HOME directory.
config_expand_path :: proc(path: string, allocator := context.temp_allocator) -> string {
	if len(path) == 0 do return ""
	if path == "~" || path == "home" {
		home := os.get_env("HOME", allocator)
		if len(home) > 0 do return home
	}
	if strings.has_prefix(path, "~/") {
		home := os.get_env("HOME", allocator)
		if len(home) > 0 {
			return strings.concatenate({home, path[1:]}, allocator)
		}
	}
	return path
}

// config_resolve_working_directory extracts configured working_directory, expanding ~ if present.
config_resolve_working_directory :: proc(cfg: ^App_Config, allocator := context.temp_allocator) -> string {
	if cfg == nil || len(cfg.working_directory) == 0 do return ""
	return config_expand_path(cfg.working_directory, allocator)
}

// config_parse_json5 deserializes in-memory JSON5 payload into cfg in place.
// On failure, cfg is reset to built-in defaults. It has zero knowledge of files
// or filesystem paths.
config_parse_json5 :: proc(cfg: ^App_Config, data: []byte, allocator := context.temp_allocator) -> bool {
	if cfg == nil do return false
	config_init_default(cfg)
	if len(data) == 0 do return true

	err := json.unmarshal(data, cfg, spec = .JSON5, allocator = allocator)
	if err != nil {
		config_init_default(cfg)
		return false
	}
	status_corner_config_take(cfg)
	user_icon_config_take(cfg)
	return true
}

@(private = "file")
_check_config_dir :: proc(dir: string, allocator := context.temp_allocator) -> (string, bool) {
	for name in ([?]string{"config.json5", "config.json"}) {
		p, _ := filepath.join({dir, name}, allocator)
		if os.is_file(p) do return p, true
	}
	return "", false
}

// config_resolve_path discovers the configuration file path by priority:
// 1. $TERM_CONFIG
// 2. Portable next to executable (<exec_dir>/config.json[5])
// 3. Portable next to .app bundle (<exec_dir>/../../../config.json[5])
// 4. Current working directory (./config.json[5])
// 5. $XDG_CONFIG_HOME/term/config.json[5]
// 6. ~/.config/term/config.json[5]
// 7. ~/.term/config.json[5]
config_resolve_path :: proc() -> (string, bool) {
	if val := os.get_env("TERM_CONFIG", context.temp_allocator); len(val) > 0 {
		if os.is_file(val) do return val, true
	}

	if exec_path, err := os.get_executable_path(context.temp_allocator); err == nil && len(exec_path) > 0 {
		exec_dir := filepath.dir(exec_path)
		if p, ok := _check_config_dir(exec_dir); ok do return p, true

		bundle_root, _ := filepath.join({exec_dir, "../../.."}, context.temp_allocator)
		if p, ok := _check_config_dir(bundle_root); ok do return p, true
	}

	if p, ok := _check_config_dir("."); ok do return p, true

	if xdg := os.get_env("XDG_CONFIG_HOME", context.temp_allocator); len(xdg) > 0 {
		dir := strings.concatenate({xdg, "/", rt.APP_NAME}, context.temp_allocator)
		if p, ok := _check_config_dir(dir); ok do return p, true
	}

	if home := os.get_env("HOME", context.temp_allocator); len(home) > 0 {
		dir1 := strings.concatenate({home, "/.config/", rt.APP_NAME}, context.temp_allocator)
		if p, ok := _check_config_dir(dir1); ok do return p, true

		dir2 := strings.concatenate({home, "/.", rt.APP_NAME}, context.temp_allocator)
		if p, ok := _check_config_dir(dir2); ok do return p, true
	}

	return "", false
}

Config_Load_Error :: enum u8 {
	None = 0,
	Create_Failed,
	Read_Failed,
	Parse_Failed,
}

// config_load reads and decodes the user configuration file into cfg via config_parse_json5.
// If absent, it generates ~/.config/term/config.json5 from the default template.
// On failure, resets cfg to built-in defaults alongside a non-.None error and a
// human-readable diagnostic message (allocated with context.temp_allocator) so
// callers report the failure instead of silently falling back.
config_load :: proc(cfg: ^App_Config) -> (err: Config_Load_Error, message: string) {
	if cfg == nil do return .Create_Failed, "nil config target"
	config_init_default(cfg)

	path, found := config_resolve_path()
	if !found {
		if default_path, ok := config_ensure_default_file(); ok {
			path = default_path
			found = true
		} else {
			return .Create_Failed, "could not create default config file; using built-in defaults"
		}
	}

	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil {
		return .Read_Failed, fmt.tprintf("could not read config %q (%v); using built-in defaults", path, read_err)
	}

	if !config_parse_json5(cfg, data) {
		if line := config_parse_error_line(data); line > 0 {
			return .Parse_Failed, fmt.tprintf("config.json5 error on line %d (%q)", line, path)
		}
		return .Parse_Failed, fmt.tprintf("invalid JSON5 in config %q; using built-in defaults", path)
	}

	return .None, ""
}

// config_error_toast_title shortens a config_load diagnostic for the in-window
// toast (dropping the parenthesized file path suffix when present).
config_error_toast_title :: proc(message: string) -> string {
	if len(message) == 0 do return "failed to load configuration"
	if idx := strings.index(message, " (\""); idx > 0 do return message[:idx]
	return message
}

// config_report_load_error logs a config_load failure to stderr and surfaces a
// native warning dialog (fallback when no in-window tab exists to show a toast).
config_report_load_error :: proc(err: Config_Load_Error, message: string, win: ^sdl3.Window = nil, log_stderr := true) {
	if err == .None do return
	msg := message if len(message) > 0 else "failed to load configuration"
	if log_stderr {
		fmt.eprintfln("term: config error: %s", msg)
	}
	cmsg := strings.clone_to_cstring(msg, context.temp_allocator)
	_ = sdl3.ShowSimpleMessageBox({.WARNING}, "Term: config error", cmsg, win)
}

// config_resolve_effective_font_size evaluates font size with fallback priority:
// 1. user config (config.json)
// 2. 16.0 (DEFAULT_FONT_SIZE)
config_resolve_effective_font_size :: proc(cfg: ^App_Config) -> f32 {
	return config_resolve_font_size(cfg, DEFAULT_FONT_SIZE)
}
