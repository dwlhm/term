package gui

// gui: an immediate-mode API over a retained, incremental engine.
//
// Each frame the app calls frame_begin, builds nodes top-down (widgets are
// procs that open and close nodes), then frame_end lays them out and turns
// them into commands. Node data lives in two frame buffers: the one being
// built and the previous one, which answers hit tests and lets memo() copy
// an unchanged subtree instead of rebuilding it. After init nothing allocates.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:time"
import keymap "../keymap"
import segment "../text/segment"

Id :: distinct u64

// Color is 0xRRGGBBAA in sRGB with straight alpha.
Color :: distinct u32

rgba :: #force_inline proc "contextless" (r, g, b: u8, a: u8 = 255) -> Color {
	return Color(u32(r) << 24 | u32(g) << 16 | u32(b) << 8 | u32(a))
}

Cursor :: enum u8 {
	Default,
	Pointer,
	Text,
	Col_Resize,
	Row_Resize,
	Not_Allowed,
}

Node_Flag :: enum u8 {
	Hit, // takes pointer input
	Focusable,
	Text_Input, // accepts text input (IME / SDL_StartTextInput)
	Clip, // clips children to its rect
	// The build read the node's size from the frame on screen (node_rect);
	// when layout gives it another size, frame_end asks for one more frame.
	Reads_Size,
	// While the node is on screen, pointer input and Tab stay inside its
	// subtree. With several, the last one in tree order wins.
	Modal,
	// With Hit: holding the button on the node reports Long_Pressed, and then
	// its release is not a click. Read when the button goes down.
	Long_Press,
	// The host shows content of its own here, so the pointer is the host's: what
	// the node covers gets no hits, and pointer_over_ui is false. Nodes above it,
	// and a modal it is not part of, still take input.
	Host_Input,
}
Node_Flags :: bit_set[Node_Flag;u8]

Font_Weight :: enum u8 {
	Regular,
	Medium,
	Semi_Bold,
	Bold,
}

// Shadow is an outer drop shadow of a node's rounded rect, in pixels. It is
// drawn when color has alpha and the node has a size.
Shadow :: struct {
	offset: [2]f32,
	blur:   f32,
	spread: f32,
	color:  Color,
}

// Image_Ref names a host-owned picture. key 0 is no image; raise version when
// the pixels behind key change, so the node repaints. uv is {u0, v0, u1, v1}
// and is passed on as given ({0, 0, 1, 1} is the whole picture).
Image_Ref :: struct {
	key:     u64,
	version: u32,
	uv:      [4]f32,
}

// Gradient_Dir is the way a box's fill runs from bg to bg_end.
Gradient_Dir :: enum u8 {
	None, // solid bg
	Vertical, // top to bottom
	Horizontal, // left to right
}

Visual :: struct {
	bg:            Color,
	bg_end:        Color, // the fill at the far edge; unused while bg_gradient is None
	bg_gradient:   Gradient_Dir,
	// A bevel on the inside of the edge, like CSS "inset 0 1px 0" and
	// "inset 0 -1px 0"; 0 = none. It is part of the box, so the node's own
	// image and border are drawn over it.
	top_highlight: Color,
	bottom_shade:  Color,
	border_color:  Color,
	border_width:  f32,
	border_dash:   [2]f32, // {dash, gap} in logical pixels; {0, 0} = solid
	radius:        f32,
	text_color:    Color,
	font_size:     f32,
	cursor:        Cursor,
	flags:         Node_Flags,
	font_weight:   Font_Weight,
	opacity:       Maybe(f32), // nil = 1; clamped to [0, 1] and multiplied down the tree
	shadow:        Shadow,
	image:         Image_Ref,
	custom:        u64, // host-defined content drawn in the node's rect; 0 = none
	// Moves the node and its subtree by this many pixels after layout, like CSS
	// "transform: translate": siblings keep their place, a change costs no
	// layout, and hit tests and node_rect follow. A value that is not finite
	// counts as 0.
	offset:        [2]f32,
	// Turns the node and its subtree as one rigid body around the node's own
	// center (offset included), in radians, clockwise on screen. Rotations add
	// up down the tree. Like offset it costs no layout and a value that is not
	// finite counts as 0; unlike offset, hit tests and node_rect do not follow.
	rotation:      f32,
}

// Text_Measure_Proc returns the size of one line of text.
Text_Measure_Proc :: #type proc(user: rawptr, text: string, font_size: f32) -> [2]f32

// Text_Carets_Proc fills out with the x position (in pixels from the start of
// the line) of every UAX #29 grapheme cluster boundary of one line of text:
// out[0] = 0, out[k] = x after the k-th grapheme, out[N] = total width.
// Returns the number of boundaries written and ok = true; returns ok = false
// when out is too small (overflow).
Text_Carets_Proc :: #type proc(user: rawptr, text: string, font_size: f32, out: []f32) -> (count: int, ok: bool)

// Text_Carets_Measure holds the Text_Measure_Proc and user pointer used by
// text_carets_from_measure. Keep this struct alive for the lifetime of Ui.
Text_Carets_Measure :: struct {
	measure: Text_Measure_Proc,
	user:    rawptr,
}

// text_carets_from_measure builds a Text_Carets_Proc and user pointer from an
// app's Text_Measure_Proc using UAX #29 grapheme boundaries from
// packages/text/segment. Because each grapheme is measured individually and
// summed, this helper ignores kerning and ligatures across grapheme boundaries.
text_carets_from_measure :: proc "contextless" (m: ^Text_Carets_Measure) -> (Text_Carets_Proc, rawptr) {
	return text_carets_measure_proc, m
}

@(private)
text_carets_measure_proc :: proc(user: rawptr, text: string, font_size: f32, out: []f32) -> (count: int, ok: bool) {
	m := (^Text_Carets_Measure)(user)
	if m == nil || m.measure == nil do return 0, false
	if len(out) < 1 do return 0, false
	out[0] = 0
	count = 1
	x: f32 = 0
	pos := 0
	for pos < len(text) {
		next := segment.grapheme_next(text, pos)
		if count >= len(out) do return count, false
		x += m.measure(m.user, text[pos:next], font_size).x
		out[count] = x
		count += 1
		pos = next
	}
	return count, true
}

// Clipboard_Get_Proc copies UTF-8 clipboard text into buf and returns the
// number of bytes written and ok = true. Returns ok = false if clipboard text
// is unavailable or does not fit in buf.
Clipboard_Get_Proc :: #type proc(user: rawptr, buf: []u8) -> (n: int, ok: bool)

// Clipboard_Set_Proc writes UTF-8 text to the system clipboard.
Clipboard_Set_Proc :: #type proc(user: rawptr, text: string) -> bool

// DEFAULT_CARET_BLINK_INTERVAL is the default half-period (time between caret
// visibility toggles) used on all platforms when Config.caret_blink_interval
// is not overridden: 600 ms, derived from GTK4 gtk/gtksettings.c (commit
// 1e40065f6810, lines 362-364), where gtk-cursor-blink-time defaults to
// 1200 ms per full blink cycle (600 ms on / 600 ms off).
//
// Applications should pass the OS preference when available:
//   - Windows: GetCaretBlinkTime() returns the half-period in ms directly
//     (INFINITE means no blink -> pass 0).
//   - Linux/GTK: gtk-cursor-blink-time / 2 (or 0 when gtk-cursor-blink is false).
//   - macOS: no public API; NSTextInsertionPointBlinkPeriod is an undocumented
//     user default (unverified; gui does not read it).
DEFAULT_CARET_BLINK_INTERVAL :: 600 * time.Millisecond

// Keymap_Error reports a keymap build or registration failure during gui.init.
Keymap_Error :: enum u8 {
	None,
	Build_Failed,
	Missing_Gui_Commands,
}

Init_Error :: union #shared_nil {
	mem.Allocator_Error,
	Keymap_Error,
}

Config :: struct {
	max_nodes:            int,
	max_states:           int,
	state_ttl:            int, // builds a state survives unseen
	text_bytes:           int, // text copied per frame
	max_depth:            int,
	measure_text:         Text_Measure_Proc, // nil: an estimate until text/core lands
	measure_user:         rawptr,
	// Required by editable text widgets; fills x of every grapheme boundary on a line.
	text_carets:          Text_Carets_Proc,
	text_carets_user:     rawptr,
	max_text_carets:      int, // capacity of the per-frame caret x buffer
	// Required by widgets that perform cut/copy/paste.
	clipboard_get:        Clipboard_Get_Proc,
	clipboard_set:        Clipboard_Set_Proc,
	clipboard_user:       rawptr,
	clipboard_buf_bytes:  int, // scratch buffer for clipboard_get
	// Half-period between caret blink toggles (0 = no blink). See DEFAULT_CARET_BLINK_INTERVAL.
	caret_blink_interval: time.Duration,
	// How long the button is held on a Long_Press node for Long_Pressed; 0 = disabled.
	long_press_duration:  time.Duration,
	// Pixels the pointer may move from the press before it is no long press.
	long_press_slop:      f32,
	// Fixed pool for widget state larger than STATE_BYTES (e.g. text undo history).
	extra_state_slots:    int,
	extra_state_bytes:    int,
	// Fixed-capacity queue for accumulated diagnostic errors (drained via errors_take).
	max_errors:           int,
	// Optional app-owned keymap built with gui's layers included. When nil,
	// gui.init builds its own keymap from gui's Default layers only.
	keymap:               ^keymap.Keymap,
}

DEFAULT_CONFIG :: Config {
	max_nodes            = 4096,
	max_states           = 8192,
	state_ttl            = 120,
	text_bytes           = 64 * 1024,
	max_depth            = 128,
	max_text_carets      = 1024,
	clipboard_buf_bytes  = 16 * 1024,
	caret_blink_interval = DEFAULT_CARET_BLINK_INTERVAL,
	long_press_duration  = 420 * time.Millisecond,
	long_press_slop      = 6,
	extra_state_slots    = 16,
	extra_state_bytes    = 8 * 1024,
	max_errors           = 8,
}

Response_Flag :: enum u8 {
	Hovered,
	Pressed,
	Clicked,
	Right_Clicked,
	Long_Pressed, // a Long_Press node was held for long_press_duration; its release is not a click
	Focused,
	Focus_Visible, // focused, and focus came from the keyboard
	Changed, // widget's app-owned value changed this frame
}
Response :: bit_set[Response_Flag;u8]

Cmd_Kind :: enum u8 {
	Rect,
	Border,
	Text,
	Clip_Push,
	Clip_Pop,
	Shadow,
	Image,
	Custom,
}

// Cmd is one drawing command in absolute pixels. Text commands carry the
// text as a slice into the frame's text buffer. opacity is the node's own
// times its ancestors' and still has to be applied to color, bg_end,
// top_highlight and bottom_shade; it is 1 on clip commands, which draw nothing.
//
// What the command draws, shadow offset and Clip_Push shape included, is turned
// by rotation radians, clockwise on screen, around pivot (absolute pixels, like
// rect). rect is the box before that turn. Both are 0 when nothing is rotated,
// and always on Clip_Pop.
Cmd :: struct {
	kind:          Cmd_Kind,
	font_weight:   Font_Weight,
	gradient_dir:  Gradient_Dir, // Rect only: the fill runs from color to bg_end
	color:         Color,
	bg_end:        Color, // Rect only; unused while gradient_dir is None
	top_highlight: Color, // Rect only, like bottom_shade; see Visual
	bottom_shade:  Color,
	rect:          Layout_Rect,
	radius:        f32, // Clip_Push: corner radius of the clip
	border_width:  f32,
	border_dash:   [2]f32, // Border only: {dash, gap} in logical pixels; {0, 0} = solid
	font_size:     f32,
	opacity:       f32,
	text:          string,
	shadow:        Shadow,
	image:         Image_Ref,
	custom:        u64,
	rotation:      f32,
	pivot:         [2]f32,
}

// Turn is a node's rotation with its ancestors' worked in: move the node's rect
// by shift, then turn it by angle around pivot. shift is 0 until a node inside
// a rotated one has a rotation of its own.
@(private)
Turn :: struct {
	angle:        f32,
	pivot, shift: [2]f32,
}

// One node emits at most Shadow, Rect, Image, Border, Custom, Text, Clip_Push
// and Clip_Pop.
@(private)
CMDS_PER_NODE :: 8

@(private)
Text_Ref :: struct {
	off, len: u32,
}

@(private)
Frame :: struct {
	tree:       Layout_Tree,
	id:         []Id,
	parent:     []u32,
	last_child: []u32,
	size:       []u32, // nodes in the subtree, itself included
	prev_index: []u32, // index of the same id in the previous frame, or NONE
	slot:       []u32, // state slot of the node's id: its layout cache
	name:       []string,
	visual:     []Visual,
	scope:      []keymap.Scope,
	has_scopes: bool,
	text:       []Text_Ref,
	loc:        []runtime.Source_Code_Location,
	same:       []bool, // style, visual and text equal the previous frame's
	abs:        [][2]f32,
	text_buf:   []u8,
	text_len:   int,
	opacity:    []f32, // effective: own times ancestors'
	turn:       []Turn, // effective; only filled in when turned
	turned:     bool, // some node has a rotation
	modal:      u32, // topmost Modal node on screen, or NONE
	cmds:       []Cmd,
	cmd_count:  int,
	cmd_dropped:  int, // commands that did not fit cmds
	cmd_overflow: bool,
}

// Frame_Stats breaks down the cost of the last frame.
Frame_Stats :: struct {
	build, layout, paint, damage: time.Duration,
	nodes, clean:                 int,
}

// A report may name two call sites; room for two PATH_MAX (1024) paths.
ERROR_BYTES :: 2 * 1024 + 256

@(private)
Error_Msg :: struct {
	buf: [ERROR_BYTES]u8,
	len: int,
}

Ui :: struct {
	cfg:         Config,
	frames:      [2]Frame,
	cur:         int,
	build:       u64,
	width:       f32,
	height:      f32,
	stack:       []u32,
	depth:       int,
	states:      []State_Slot,
	state_count: int,
	sweep_at:    int,
	// Layout caches sit beside the state slots, so they outlive a frame.
	layout_cache: []Layout_Cache,
	layout_stamp: u64,

	// Input, fed by the input_* procs.
	mouse:          [2]f32,
	mouse_down:     bool,
	mouse_pressed:  bool,
	right_pressed:  bool,
	// input_seen is set by every discrete input (button, scroll, key, text,
	// preedit); frame_begin moves it to frame_had_input, and frame_end asks
	// for one more frame when the build handled input, because widgets built
	// before the one that reacted still show the old state.
	input_seen:      bool,
	frame_had_input: bool,
	mouse_released: bool,
	// Long press. The input procs keep press_pos, press_moved and
	// release_clicks, so moves and presses between two frames count too.
	press_pos:             [2]f32,
	press_moved:           bool, // past long_press_slop at some point of this press
	release_clicks:        bool, // a release this frame ended a press that was no long press
	active_press_at:       time.Duration,
	long_press_armed:      bool, // the press under way began on a Long_Press node
	long_press_fired:      bool, // by the press under way
	long_press_this_frame: bool,
	mouse_clicks:   u8,
	scroll:         [2]f32, // wheel delta since the last frame
	scroll_target:  Id, // innermost scroll container under the pointer
	hot, active:    Id,
	focus:          Id,
	focus_visible:  bool,
	focus_built:    Id, // focus as the build began, to see changes during it
	cursor:         Cursor,
	dirty:        bool,
	now:          time.Duration,
	wake_at:      time.Duration,
	has_wake:     bool,
	ime_rect:     Layout_Rect,
	ime_owner:    Id,
	has_ime_rect: bool,

	// Pre-allocated scratch buffers and extra state pool.
	text_carets_buf: []f32,
	clipboard_buf:   []u8,
	extra_pool:      []u8,
	extra_used:      []bool,

	// Keymap and resolver (one per Ui).
	km:               ^keymap.Keymap,
	owned_keymap:     keymap.Keymap,
	owns_keymap:      bool,
	resolver:         keymap.Resolver,
	resolver_focus:   Id,
	resolver_path:    [MAX_SCOPE_PATH]keymap.Scope,
	resolver_owners:  [MAX_SCOPE_PATH]Id,
	resolver_path_len: int,
	scopes_dropped:   int,
	last_key_status:  keymap.Result,
	preedit_buf:      [PREEDIT_BYTES]u8,
	preedit_len:      int,
	preedit_caret:    int,
	preedit_overflow: bool,

	// Keys and text input, fed by input_key / input_text; resolved into per-node event spans each frame.
	keys:               [KEY_QUEUE]Input_Item,
	key_count:          int,
	key_batch:          int,
	keys_dropped:       int,
	input_text_buf:     [INPUT_TEXT_BYTES]u8,
	input_text_len:     int,
	frame_text_buf:     [INPUT_TEXT_BYTES]u8,
	frame_text_len:     int,
	text_input_dropped: int,
	keys_held:          [MAX_KEYS_HELD]keymap.Key,
	keys_held_count:    int,
	keys_held_dropped:  int,
	node_ev_buf:        [KEY_QUEUE]Node_Event,
	node_ev_count:      int,
	node_ev_spans:      [KEY_QUEUE]Node_Event_Span,
	node_ev_span_count: int,

	// Results of the last frame_end.
	damage:     Layout_Rect,
	has_damage: bool,
	stats:      Frame_Stats,
	built_at:   time.Tick,

	errors:         []Error_Msg,
	error_count:    int,
	error_overflow: int,
	allocator:      mem.Allocator,
}

// init takes all the memory the Ui will use. max_states is raised to
// 2 * max_nodes when lower, since both frame buffers hold live ids.
// When cfg.keymap is nil, init builds a default keymap with gui's own layers
// only; any Error-severity problem in either keymap makes init fail.
init :: proc(ui: ^Ui, cfg := DEFAULT_CONFIG, allocator := context.allocator) -> Init_Error {
	if cfg.keymap != nil {
		if !keymap.keymap_ready(cfg.keymap) do return Keymap_Error.Build_Failed
		if !keymap.command_registered(cfg.keymap, FOCUS_NEXT) || !keymap.command_registered(cfg.keymap, FOCUS_PREV) {
			return Keymap_Error.Missing_Gui_Commands
		}
	}
	ui^ = {cfg = cfg, allocator = allocator, dirty = true}
	ui.cfg.max_states = max(cfg.max_states, 2 * cfg.max_nodes)
	n := cfg.max_nodes
	// Load factor at most 3/4.
	slots := 1
	for slots * 3 < ui.cfg.max_states * 4 do slots <<= 1
	ui.states = make([]State_Slot, slots, allocator) or_return
	ui.layout_cache = make([]Layout_Cache, slots, allocator) or_return
	for &f in ui.frames {
		layout_tree_init(&f.tree, n, allocator, own_cache = false) or_return
		f.id = make([]Id, n, allocator) or_return
		f.parent = make([]u32, n, allocator) or_return
		f.last_child = make([]u32, n, allocator) or_return
		f.size = make([]u32, n, allocator) or_return
		f.prev_index = make([]u32, n, allocator) or_return
		f.slot = make([]u32, n, allocator) or_return
		f.name = make([]string, n, allocator) or_return
		f.visual = make([]Visual, n, allocator) or_return
		f.scope = make([]keymap.Scope, n, allocator) or_return
		f.text = make([]Text_Ref, n, allocator) or_return
		f.loc = make([]runtime.Source_Code_Location, n, allocator) or_return
		f.same = make([]bool, n, allocator) or_return
		f.abs = make([][2]f32, n, allocator) or_return
		f.text_buf = make([]u8, cfg.text_bytes, allocator) or_return
		f.opacity = make([]f32, n, allocator) or_return
		f.turn = make([]Turn, n, allocator) or_return
		f.modal = NONE
		f.cmds = make([]Cmd, CMDS_PER_NODE * n, allocator) or_return
		f.tree.measure = leaf_measure
		f.tree.measure_user = ui
		f.tree.cache = ui.layout_cache
		f.tree.cache_ref = f.slot
	}
	ui.stack = make([]u32, cfg.max_depth, allocator) or_return
	if cfg.max_text_carets > 0 {
		ui.text_carets_buf = make([]f32, cfg.max_text_carets, allocator) or_return
	}
	if cfg.clipboard_buf_bytes > 0 {
		ui.clipboard_buf = make([]u8, cfg.clipboard_buf_bytes, allocator) or_return
	}
	if cfg.extra_state_slots > 0 && cfg.extra_state_bytes > 0 {
		ui.extra_pool = make([]u8, cfg.extra_state_slots * cfg.extra_state_bytes, allocator) or_return
		ui.extra_used = make([]bool, cfg.extra_state_slots, allocator) or_return
	}
	if cfg.max_errors > 0 {
		ui.errors = make([]Error_Msg, cfg.max_errors, allocator) or_return
	}
	if cfg.keymap != nil {
		ui.km = cfg.keymap
	} else {
		km_cfg := keymap.Config {
			max_commands      = 16,
			max_scopes        = 8,
			max_bindings      = 16,
			max_problems      = 16,
			message_buf_bytes = 2048,
		}
		if err := keymap.keymap_init(&ui.owned_keymap, km_cfg, allocator); err != nil {
			destroy(ui)
			return err
		}
		ui.owns_keymap = true
		commands_register(&ui.owned_keymap)
		layers := [?]keymap.Layer {
			{source = .Default, name = "gui focus", bindings = FOCUS_KEYS},
		}
		_ = keymap.keymap_build(&ui.owned_keymap, keymap.platform_host(), layers[:])
		if !keymap.keymap_ready(&ui.owned_keymap) {
			destroy(ui)
			return Keymap_Error.Build_Failed
		}
		ui.km = &ui.owned_keymap
	}
	ui.resolver_path[0] = keymap.ROOT
	ui.resolver_path_len = 1
	return nil
}

destroy :: proc(ui: ^Ui) {
	a := ui.allocator
	if ui.owns_keymap {
		keymap.keymap_destroy(&ui.owned_keymap)
	}
	for &f in ui.frames {
		layout_tree_destroy(&f.tree, a, own_cache = false)
		delete(f.id, a)
		delete(f.parent, a)
		delete(f.last_child, a)
		delete(f.size, a)
		delete(f.prev_index, a)
		delete(f.slot, a)
		delete(f.name, a)
		delete(f.visual, a)
		delete(f.scope, a)
		delete(f.text, a)
		delete(f.loc, a)
		delete(f.same, a)
		delete(f.abs, a)
		delete(f.text_buf, a)
		delete(f.opacity, a)
		delete(f.turn, a)
		delete(f.cmds, a)
	}
	delete(ui.stack, a)
	delete(ui.text_carets_buf, a)
	delete(ui.clipboard_buf, a)
	delete(ui.extra_pool, a)
	delete(ui.extra_used, a)
	delete(ui.errors, a)
	delete(ui.states, a)
	delete(ui.layout_cache, a)
	ui^ = {}
}

// wants_frame reports whether a frame is needed at time now (the clock of
// frame_begin): input arrived, state is dirty, or a scheduled wake deadline
// has arrived. When it is false the app can sleep until the next input event
// or next_wake.
wants_frame :: proc "contextless" (ui: ^Ui, now: time.Duration) -> bool {
	return ui.dirty || (ui.has_wake && now >= ui.wake_at)
}

// next_wake returns the nearest time gui needs a frame without input (e.g. next
// caret blink toggle or running animation/spring), in the same clock as
// frame_begin's time argument. ok is false when no timed wake is scheduled.
next_wake :: proc "contextless" (ui: ^Ui) -> (deadline: time.Duration, ok: bool) {
	return ui.wake_at, ui.has_wake
}

// invalidate asks for a frame, e.g. after app state changed off-input.
invalidate :: proc "contextless" (ui: ^Ui) {ui.dirty = true}

frame_begin :: proc(ui: ^Ui, width, height: f32, now: time.Duration, loc := #caller_location) {
	ui.build += 1
	ui.cur = int(ui.build & 1)
	ui.width, ui.height = width, height
	ui.now = now
	ui.frame_had_input = ui.input_seen
	ui.input_seen = false
	ui.has_wake = false
	ui.wake_at = 0
	ui.has_ime_rect = false
	ui.ime_rect = {}
	ui.ime_owner = 0

	prev := &ui.frames[1 - ui.cur]
	hot_index, scroll_index, _ := hit_test(prev, ui.mouse)
	ui.hot = prev.id[hot_index] if hot_index != NONE else 0
	ui.scroll_target = prev.id[scroll_index] if scroll_index != NONE else 0
	ui.cursor = prev.visual[hot_index].cursor if hot_index != NONE else .Default
	if ui.mouse_pressed {
		ui.active = ui.hot
		ui.focus = ui.hot if hot_index != NONE && .Focusable in prev.visual[hot_index].flags else 0
		ui.focus_visible = false
		ui.active_press_at = now
		ui.long_press_armed = hot_index != NONE && .Long_Press in prev.visual[hot_index].flags
	}
	long_press_update(ui)
	if ui.keys_dropped > 0 {
		report(ui, "gui: %d key events dropped: over %d arrived between frames; build a frame whenever wants_frame is true", ui.keys_dropped, KEY_QUEUE)
		ui.keys_dropped = 0
	}
	if ui.text_input_dropped > 0 {
		report(ui, "gui: %d text input events dropped: queue or %d-byte text input buffer full", ui.text_input_dropped, INPUT_TEXT_BYTES)
		ui.text_input_dropped = 0
	}
	if ui.preedit_overflow {
		report(ui, "gui: IME preedit exceeded %d bytes and was truncated", PREEDIT_BYTES)
		ui.preedit_overflow = false
	}
	key_batch_take(ui, prev)
	if ui.keys_held_dropped > 0 {
		report(ui, "gui: %d held keys dropped: over %d keys held at once", ui.keys_held_dropped, MAX_KEYS_HELD)
		ui.keys_held_dropped = 0
	}
	if ui.scopes_dropped > 0 {
		report(ui, "gui: %d scopes dropped: focus path has over %d scopes", ui.scopes_dropped, MAX_SCOPE_PATH - 1)
		ui.scopes_dropped = 0
	}
	ui.focus_built = ui.focus

	f := &ui.frames[ui.cur]
	f.tree.count = 0
	f.text_len = 0
	f.cmd_count = 0
	f.cmd_dropped = 0
	f.cmd_overflow = false
	f.modal = NONE
	f.has_scopes = false
	ui.depth = 0
	node_open(ui, "root", {width = px(width), height = px(height)}, {}, loc = loc)
	ui.built_at = time.tick_now()
}

frame_end :: proc(ui: ^Ui) {
	f := &ui.frames[ui.cur]
	for ui.depth > 0 do node_close(ui)
	if f.tree.count == 0 do return
	t0 := time.tick_now()
	ui.stats = {build = time.tick_diff(ui.built_at, t0), nodes = f.tree.count}

	// A subtree identical to last frame's keeps its rects and layout cache.
	prev := &ui.frames[1 - ui.cur]
	for i in 0 ..< f.tree.count {
		if f.tree.clean[i] do f.tree.rect[i] = prev.tree.rect[f.prev_index[i]]
	}
	f.tree.stamp = ui.layout_stamp
	layout_prepare(&f.tree)
	ui.layout_stamp = f.tree.stamp
	layout_run(&f.tree, 0, {definite(ui.width), definite(ui.height)})
	f.abs[0] = {f.tree.rounded[0].x, f.tree.rounded[0].y}
	resized := false
	for i in 1 ..< f.tree.count {
		r := f.tree.rounded[i]
		f.abs[i] = f.abs[f.parent[i]] + {r.x, r.y}
		if o := f.visual[i].offset; o != {} do f.abs[i] += finite_or_zero(o)
		if f.tree.clean[i] do ui.stats.clean += 1
		if .Reads_Size in f.visual[i].flags {
			p := f.prev_index[i]
			resized ||= p == NONE || prev.tree.rounded[p].w != r.w || prev.tree.rounded[p].h != r.h
		}
	}
	t1 := time.tick_now()
	emit_commands(ui, f)
	t2 := time.tick_now()
	compute_damage(ui, f)
	t3 := time.tick_now()
	ui.stats.layout = time.tick_diff(t0, t1)
	ui.stats.paint = time.tick_diff(t1, t2)
	ui.stats.damage = time.tick_diff(t2, t3)

	if ui.mouse_released do ui.active = 0
	ui.mouse_pressed = false
	ui.right_pressed = false
	ui.long_press_this_frame = false
	ui.release_clicks = false
	ui.mouse_released = false
	ui.mouse_clicks = 0
	ui.scroll = {}
	state_sweep(ui)
	focus_check(ui, f)
	key_batch_drop(ui)
	// A focus change during the build, keys left for the next batch, a wake
	// deadline already reached at ui.now, or input this build handled need
	// one more frame.
	wake_due := ui.has_wake && ui.now >= ui.wake_at
	ui.dirty = resized || ui.focus != ui.focus_built || ui.key_count > 0 || wake_due || ui.frame_had_input
}

// ---------------------------------------------------------------------------
// Nodes: the public API widgets are built from.

// node_open starts a node as the last child of the open node and returns its
// index, or NONE when it cannot (frame full, too deep, or inside a node that
// failed). Every node_open needs exactly one node_close, NONE or not.
// The id comes from the call site and key, so a label change keeps state;
// give each node opened from one call site in a loop its own key.
node_open :: proc(
	ui: ^Ui,
	name: string,
	style: Style,
	visual: Visual,
	text := "",
	key: u64 = 0,
	scope: keymap.Scope = keymap.ROOT,
	loc := #caller_location,
) -> u32 {
	f := &ui.frames[ui.cur]
	parent := NONE
	if ui.depth > 0 && ui.depth <= len(ui.stack) do parent = ui.stack[ui.depth - 1]
	fail := ui.depth > 0 && parent == NONE
	if !fail && f.tree.count >= ui.cfg.max_nodes {
		report(ui, "gui: node limit %d reached at %s:%d; raise Config.max_nodes", ui.cfg.max_nodes, loc.file_path, loc.line)
		fail = true
	}
	if !fail && ui.depth >= len(ui.stack) {
		report(ui, "gui: nesting deeper than %d at %s:%d; raise Config.max_depth", len(ui.stack), loc.file_path, loc.line)
		fail = true
	}
	if fail {
		if ui.depth < len(ui.stack) do ui.stack[ui.depth] = NONE
		ui.depth += 1
		return NONE
	}
	parent_id := f.id[parent] if parent != NONE else 0
	id := make_id(parent_id, loc, key)

	n := u32(f.tree.count)
	s := state_get(ui, id)
	if s != nil && s.seen == ui.build {
		other := f.loc[s.node[ui.cur]]
		report(
			ui,
			"gui: two nodes share an id in one frame: %s:%d and %s:%d; pass a distinct key",
			other.file_path,
			other.line,
			loc.file_path,
			loc.line,
		)
		id = Id(u64(id) ~ (u64(n) + 1) * 0x9E3779B97F4A7C15)
		s = state_get(ui, id)
	}
	prev_index := NONE
	f.slot[n] = NONE // no state slot: not cached
	if s != nil {
		f.slot[n] = state_index(ui, s)
		if s.seen + 1 == ui.build do prev_index = s.node[1 - ui.cur]
		s.prev_seen = s.seen
		s.seen = ui.build
		s.node[ui.cur] = n
	}

	f.tree.count += 1
	f.tree.style[n] = style
	f.tree.first_child[n] = NONE
	f.tree.next_sibling[n] = NONE
	f.tree.clean[n] = false
	f.id[n] = id
	f.parent[n] = parent
	f.last_child[n] = NONE
	f.size[n] = 1
	f.prev_index[n] = prev_index
	f.name[n] = name
	f.visual[n] = visual
	if scope != keymap.ROOT {
		if !f.has_scopes {
			for j in 0 ..< n do f.scope[j] = keymap.ROOT
			f.has_scopes = true
		}
		f.scope[n] = scope
	} else if f.has_scopes {
		f.scope[n] = keymap.ROOT
	}
	f.loc[n] = loc
	f.text[n] = copy_text(ui, f, text)
	if parent != NONE {
		if f.last_child[parent] == NONE {
			f.tree.first_child[parent] = n
		} else {
			f.tree.next_sibling[f.last_child[parent]] = n
		}
		f.last_child[parent] = n
	}
	ui.stack[ui.depth] = n
	ui.depth += 1
	return n
}

node_close :: proc(ui: ^Ui) {
	if ui.depth == 0 do return
	ui.depth -= 1
	if ui.depth >= len(ui.stack) do return
	n := ui.stack[ui.depth]
	if n == NONE do return
	f := &ui.frames[ui.cur]
	f.size[n] = u32(f.tree.count) - n
	if f.tree.clean[n] do return // copied whole by memo

	// The node is clean when it and its children match the previous frame
	// exactly, children in the same order.
	p := f.prev_index[n]
	prev := &ui.frames[1 - ui.cur]
	f.same[n] = p != NONE && node_equal(f, n, prev, p)
	clean := f.same[n]
	pc := prev.tree.first_child[p] if p != NONE else NONE
	for c := f.tree.first_child[n]; c != NONE && clean; c = f.tree.next_sibling[c] {
		clean = pc != NONE && f.tree.clean[c] && f.prev_index[c] == pc
		if clean do pc = prev.tree.next_sibling[pc]
	}
	f.tree.clean[n] = clean && pc == NONE
}

// node_set_visual replaces a node's visual after node_open, for widgets
// whose look depends on their own Response.
node_set_visual :: proc(ui: ^Ui, n: u32, visual: Visual) {
	if n == NONE do return
	ui.frames[ui.cur].visual[n] = visual
}

// response reports how the pointer and focus relate to node n this frame.
response :: proc "contextless" (ui: ^Ui, n: u32) -> Response {
	if n == NONE do return {}
	id := ui.frames[ui.cur].id[n]
	r: Response
	if ui.hot == id do r += {.Hovered}
	if ui.active == id && ui.mouse_down do r += {.Pressed}
	if ui.active == id && ui.release_clicks && ui.hot == id do r += {.Clicked}
	if ui.active == id && ui.long_press_this_frame do r += {.Long_Pressed}
	if ui.right_pressed && ui.hot == id do r += {.Right_Clicked}
	if ui.focus == id do r += {.Focused}
	if ui.focus == id && ui.focus_visible do r += {.Focus_Visible}
	return r
}

// node_rect returns where node n's id sits on screen, in absolute pixels:
// its rect in the previous frame, the one responses come from. ok is false
// when it was not there. A node that sizes its body from this rect should
// carry Reads_Size, so a new size is followed by one more frame.
node_rect :: proc "contextless" (ui: ^Ui, n: u32) -> (r: Layout_Rect, ok: bool) {
	if n == NONE do return
	p := ui.frames[ui.cur].prev_index[n]
	if p == NONE do return
	return abs_rect(&ui.frames[1 - ui.cur], p), true
}

// scroll_delta returns the wheel movement for node n this frame: non-zero
// only for the innermost scroll container (a style overflow of Hidden)
// under the pointer. Positive values move toward the end of the content.
scroll_delta :: proc "contextless" (ui: ^Ui, n: u32) -> [2]f32 {
	if n == NONE || ui.scroll_target == 0 do return {}
	return ui.scroll if ui.frames[ui.cur].id[n] == ui.scroll_target else {}
}

// commands returns the last frame's drawing commands in paint order.
commands :: proc "contextless" (ui: ^Ui) -> []Cmd {
	f := &ui.frames[ui.cur]
	return f.cmds[:f.cmd_count]
}

// cmd_overflow reports whether the last frame had more commands than fit, so
// commands() is cut short: its tail is missing and clips may be left open. The
// same frame also queues an error that says how many were dropped.
cmd_overflow :: proc "contextless" (ui: ^Ui) -> bool {
	return ui.frames[ui.cur].cmd_overflow
}

// pointer_over_ui reports whether pos, in absolute pixels, is over a Hit node
// or over any node of the active modal's subtree in the last finished frame,
// so a host knows not to pass the mouse to content below the ui. A Hit node
// counts even while a modal keeps input from it.
pointer_over_ui :: proc "contextless" (ui: ^Ui, pos: [2]f32) -> bool {
	// During a build the frame on screen is the other one.
	f := &ui.frames[1 - ui.cur if ui.depth > 0 else ui.cur]
	_, _, over := hit_test(f, pos)
	return over
}

// modal_active reports whether the last finished frame shows a Modal node, so a
// host knows to keep keys from content below the ui even when nothing has focus.
modal_active :: proc "contextless" (ui: ^Ui) -> bool {
	f := &ui.frames[1 - ui.cur if ui.depth > 0 else ui.cur]
	return f.tree.count > 0 && f.modal != NONE
}

// errors_take drains all diagnostic messages accumulated since the last call
// (across frames) and clears the queue. When more errors arrived than
// Config.max_errors could hold, one final summary line reports how many were
// dropped. Returns nil (zero allocations) when no errors are queued.
errors_take :: proc(ui: ^Ui, allocator := context.temp_allocator) -> []string {
	n := ui.error_count
	overflow := ui.error_overflow
	if n == 0 && overflow == 0 do return nil
	total := n + (1 if overflow > 0 else 0)
	out := make([]string, total, allocator)
	for i in 0 ..< n {
		out[i] = strings.clone(string(ui.errors[i].buf[:ui.errors[i].len]), allocator)
	}
	if overflow > 0 {
		out[n] = fmt.aprintf("gui: %d more error(s) dropped; raise Config.max_errors", overflow, allocator = allocator)
	}
	ui.error_count = 0
	ui.error_overflow = 0
	return out
}

// ---------------------------------------------------------------------------
// Input

input_mouse_move :: proc "contextless" (ui: ^Ui, x, y: f32) {
	ui.mouse = {x, y}
	if ui.mouse_down {
		moved := ui.mouse - ui.press_pos
		ui.press_moved ||= moved.x * moved.x + moved.y * moved.y > ui.cfg.long_press_slop * ui.cfg.long_press_slop
	}
	ui.dirty = true
}

input_mouse_button :: proc "contextless" (ui: ^Ui, down: bool, clicks: u8 = 1) {
	if down == ui.mouse_down do return
	ui.mouse_down = down
	if down {
		ui.mouse_pressed = true
		ui.mouse_clicks = clicks
		ui.press_pos = ui.mouse
		ui.press_moved = false
		ui.long_press_fired = false
	} else {
		ui.mouse_released = true
		ui.release_clicks ||= !ui.long_press_fired
	}
	ui.input_seen = true
	ui.dirty = true
}

input_mouse_right_button :: proc "contextless" (ui: ^Ui, down: bool) {
	if !down do return
	ui.right_pressed = true
	ui.input_seen = true
	ui.dirty = true
}

// ---------------------------------------------------------------------------
// Widget helpers (public API for packages/gui/widgets and app widgets)

frame_time :: proc "contextless" (ui: ^Ui) -> time.Duration {return ui.now}

caret_blink_interval :: proc "contextless" (ui: ^Ui) -> time.Duration {return ui.cfg.caret_blink_interval}

// request_wake schedules a wake at deadline (in the same clock as frame_begin's
// now) for a caret blink toggle, animation, or spring. Multiple calls in one
// frame keep the earliest deadline.
request_wake :: proc "contextless" (ui: ^Ui, deadline: time.Duration) {
	if !ui.has_wake || deadline < ui.wake_at {
		ui.wake_at = deadline
		ui.has_wake = true
	}
}

// set_text_input_rect records the focused text widget's caret rect (in window
// pixels) so text_input_wanted can return it for SDL_SetTextInputArea.
set_text_input_rect :: proc "contextless" (ui: ^Ui, n: u32, r: Layout_Rect) {
	if n == NONE do return
	ui.ime_rect = r
	ui.ime_owner = ui.frames[ui.cur].id[n]
	ui.has_ime_rect = true
}

// text_input_wanted reports whether the currently focused node accepts text
// input (.Text_Input flag) and returns its caret rect in window pixels for
// SDL_SetTextInputArea (falling back to the node's own rect if no caret rect
// was set during the build).
text_input_wanted :: proc "contextless" (ui: ^Ui) -> (rect: Layout_Rect, ok: bool) {
	if ui.focus == 0 do return {}, false
	f := &ui.frames[ui.cur]
	fi := find_in_frame(ui, f, ui.cur, ui.focus)
	if fi == NONE do return {}, false
	if .Text_Input not_in f.visual[fi].flags do return {}, false
	if ui.has_ime_rect && ui.ime_owner == ui.focus {
		return ui.ime_rect, true
	}
	return abs_rect(f, fi), true
}

mouse_pos :: proc "contextless" (ui: ^Ui) -> [2]f32 {return ui.mouse}
mouse_down :: proc "contextless" (ui: ^Ui) -> bool {return ui.mouse_down}
mouse_pressed :: proc "contextless" (ui: ^Ui) -> bool {return ui.mouse_pressed}

mouse_right_pressed :: proc "contextless" (ui: ^Ui) -> bool {return ui.right_pressed}
mouse_clicks :: proc "contextless" (ui: ^Ui) -> u8 {return ui.mouse_clicks}

// node_active reports whether node n is the active pointer-capture target.
node_active :: proc "contextless" (ui: ^Ui, n: u32) -> bool {
	if n == NONE do return false
	return ui.active == ui.frames[ui.cur].id[n] && ui.mouse_down
}

// node_keymap returns the active keymap for ui.
node_keymap :: proc "contextless" (ui: ^Ui) -> ^keymap.Keymap {return ui.km}

// text_carets invokes Config.text_carets into Ui's pre-allocated caret buffer.
// A missing callback is a prescriptive contract error (stops in debug, reports
// in release) with no fallback; buffer overflow is reported.
text_carets :: proc(ui: ^Ui, text: string, font_size: f32, loc := #caller_location) -> (xs: []f32, ok: bool) {
	if ui.cfg.text_carets == nil {
		report_contract_error(
			ui,
			"gui: editable text at %s:%d requires Config.text_carets; set Config.text_carets (or use gui.text_carets_from_measure)",
			loc.file_path,
			loc.line,
		)
		return nil, false
	}
	if len(ui.text_carets_buf) == 0 {
		report(ui, "gui: Config.max_text_carets is 0 at %s:%d; raise Config.max_text_carets", loc.file_path, loc.line)
		return nil, false
	}
	count, fit := ui.cfg.text_carets(ui.cfg.text_carets_user, text, font_size, ui.text_carets_buf)
	if !fit || count > len(ui.text_carets_buf) {
		report(
			ui,
			"gui: text_carets overflow (%d boundaries > Config.max_text_carets %d) at %s:%d; raise Config.max_text_carets",
			count,
			len(ui.text_carets_buf),
			loc.file_path,
			loc.line,
		)
		return nil, false
	}
	return ui.text_carets_buf[:count], true
}

// clipboard_get reads UTF-8 text from Config.clipboard_get into Ui's
// pre-allocated clipboard buffer. A missing callback is a prescriptive error.
clipboard_get :: proc(ui: ^Ui, loc := #caller_location) -> (text: string, ok: bool) {
	if ui.cfg.clipboard_get == nil {
		report_contract_error(
			ui,
			"gui: paste at %s:%d requires Config.clipboard_get; set Config.clipboard_get in gui.init",
			loc.file_path,
			loc.line,
		)
		return "", false
	}
	if len(ui.clipboard_buf) == 0 {
		report(ui, "gui: Config.clipboard_buf_bytes is 0 at %s:%d; raise Config.clipboard_buf_bytes", loc.file_path, loc.line)
		return "", false
	}
	n, got := ui.cfg.clipboard_get(ui.cfg.clipboard_user, ui.clipboard_buf)
	if !got || n < 0 || n > len(ui.clipboard_buf) {
		if !got && n > len(ui.clipboard_buf) {
			report(
				ui,
				"gui: clipboard text (%d bytes) exceeds Config.clipboard_buf_bytes (%d) at %s:%d; raise Config.clipboard_buf_bytes",
				n,
				len(ui.clipboard_buf),
				loc.file_path,
				loc.line,
			)
		}
		return "", false
	}
	return string(ui.clipboard_buf[:n]), true
}

// clipboard_set writes UTF-8 text through Config.clipboard_set. A missing
// callback is a prescriptive error.
clipboard_set :: proc(ui: ^Ui, text: string, loc := #caller_location) -> bool {
	if ui.cfg.clipboard_set == nil {
		report_contract_error(
			ui,
			"gui: copy/cut at %s:%d requires Config.clipboard_set; set Config.clipboard_set in gui.init",
			loc.file_path,
			loc.line,
		)
		return false
	}
	return ui.cfg.clipboard_set(ui.cfg.clipboard_user, text)
}

// report_error records a non-fatal diagnostic message on ui for this frame.
report_error :: proc(ui: ^Ui, format: string, args: ..any) {
	report(ui, format, ..args)
}

// report_contract_error records a prescriptive misuse error and stops loudly
// in debug builds (outside odin test).
report_contract_error :: proc(ui: ^Ui, format: string, args: ..any) {
	when ODIN_DEBUG && !ODIN_TEST {
		idx := ui.error_count
		report(ui, format, ..args)
		if idx < len(ui.errors) {
			e := &ui.errors[idx]
			panic(string(e.buf[:e.len]))
		}
		buf: [ERROR_BYTES]u8
		panic(fmt.bprintf(buf[:], format, ..args))
	} else {
		report(ui, format, ..args)
	}
}

// input_scroll adds a wheel or touchpad movement in pixels; positive dy
// scrolls toward the end of the content.
input_scroll :: proc "contextless" (ui: ^Ui, dx, dy: f32) {
	ui.scroll += {dx, dy}
	ui.input_seen = true
	ui.dirty = true
}

// ---------------------------------------------------------------------------
// Internals

// long_press_update fires the long press of the active node once it is due,
// and until then keeps a wake for it: every frame starts without one.
@(private)
long_press_update :: proc "contextless" (ui: ^Ui) {
	if ui.cfg.long_press_duration <= 0 || ui.active == 0 || !ui.mouse_down do return
	if !ui.long_press_armed || ui.long_press_fired || ui.press_moved do return
	due := ui.active_press_at + ui.cfg.long_press_duration
	if ui.now < due {
		request_wake(ui, due)
		return
	}
	ui.long_press_fired = true
	ui.long_press_this_frame = true
	ui.frame_had_input = true // one more frame shows what it changed
}

// finite_or_zero keeps a NaN or infinite offset out of the subtree's rects.
@(private)
finite_or_zero :: #force_inline proc "contextless" (v: [2]f32) -> [2]f32 {
	return {v.x if v.x - v.x == 0 else 0, v.y if v.y - v.y == 0 else 0}
}

@(private)
report :: proc(ui: ^Ui, format: string, args: ..any) {
	if ui.error_count < len(ui.errors) {
		e := &ui.errors[ui.error_count]
		e.len = len(fmt.bprintf(e.buf[:], format, ..args))
		ui.error_count += 1
	} else {
		ui.error_overflow += 1
	}
}

@(private)
make_id :: #force_inline proc "contextless" (parent: Id, loc: runtime.Source_Code_Location, key: u64) -> Id {
	// The file path's address is stable for the life of the binary.
	h := u64(parent) * 0x100000001B3
	h ~= u64(uintptr(raw_data(loc.file_path)))
	h = (h ~ (h >> 29)) * 0xBF58476D1CE4E5B9
	h ~= u64(loc.line) << 32 | u64(u32(loc.column))
	h = (h ~ (h >> 31)) * 0x94D049BB133111EB
	h ~= key
	h = (h ~ (h >> 30)) * 0xBF58476D1CE4E5B9
	h ~= h >> 31
	return Id(h) if h != 0 else 1
}

@(private)
copy_text :: proc(ui: ^Ui, f: ^Frame, text: string) -> Text_Ref {
	if len(text) == 0 do return {}
	if f.text_len + len(text) > len(f.text_buf) {
		report(ui, "gui: frame text over %d bytes; raise Config.text_bytes", len(f.text_buf))
		return {}
	}
	off := f.text_len
	copy(f.text_buf[off:], text)
	f.text_len += len(text)
	return {u32(off), u32(len(text))}
}

@(private)
node_text :: #force_inline proc "contextless" (f: ^Frame, n: u32) -> string {
	t := f.text[n]
	return string(f.text_buf[t.off:][:t.len])
}

// node_equal leaves out Visual.offset and rotation, which layout does not see,
// so a node that only moves by them stays clean; compute_damage sees the move
// in its rect and turn.
@(private)
node_equal :: proc(f: ^Frame, n: u32, prev: ^Frame, p: u32) -> bool {
	if mem.compare_ptrs(&f.tree.style[n], &prev.tree.style[p], size_of(Style)) != 0 do return false
	if f.visual[n] != prev.visual[p] {
		// Cleared on both sides: a NaN copied across would still differ.
		a, b := f.visual[n], prev.visual[p]
		a.offset, b.offset = {}, {}
		a.rotation, b.rotation = 0, 0
		if a != b do return false
	}
	return node_text(f, n) == node_text(prev, p)
}

// measure_text returns the size of one line of text using Config.measure_text,
// or gui's built-in monospace estimate when measure_text is nil.
measure_text :: proc(ui: ^Ui, text: string, font_size: f32) -> [2]f32 {
	if len(text) == 0 do return {}
	size := font_size if font_size > 0 else 14
	if ui != nil && ui.cfg.measure_text != nil {
		return ui.cfg.measure_text(ui.cfg.measure_user, text, size)
	}
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * size * 0.6, size * 1.25}
}

@(private)
leaf_measure :: proc(user: rawptr, node: u32, known: [2]Maybe(f32), avail: [2]Avail) -> [2]f32 {
	ui := (^Ui)(user)
	f := &ui.frames[ui.cur]
	text := node_text(f, node)
	if len(text) == 0 do return {}
	return measure_text(ui, text, f.visual[node].font_size)
}

// input_range returns the nodes of f that may take pointer input and Tab
// focus: the active modal's subtree, or all of them without one.
@(private)
input_range :: #force_inline proc "contextless" (f: ^Frame) -> (first, end: u32, modal: bool) {
	if f.modal == NONE do return 0, u32(f.tree.count), false
	return f.modal, f.modal + f.size[f.modal], true
}

// hit_test returns the topmost Hit node and the innermost scroll container
// under p that may take input, honouring Clip ancestors. over is true when p
// is on any Hit node, or on any node of the active modal's subtree, unless a
// Host_Input node covers it.
@(private)
hit_test :: proc "contextless" (f: ^Frame, p: [2]f32) -> (hit, scroll: u32, over: bool) {
	Clip :: struct {
		end:  u32,
		rect: Layout_Rect,
	}
	clips: [64]Clip
	depth := 0
	hit, scroll = NONE, NONE
	first, end, modal := input_range(f)
	for i in 0 ..< u32(f.tree.count) {
		for depth > 0 && clips[depth - 1].end <= i do depth -= 1
		r := abs_rect(f, i)
		visible := depth == 0 || rect_contains(clips[depth - 1].rect, p)
		if visible && rect_contains(r, p) {
			takes_input := i >= first && i < end
			hittable := .Hit in f.visual[i].flags
			host := takes_input && .Host_Input in f.visual[i].flags
			if host do hit, scroll, over = NONE, NONE, false
			over ||= hittable || (modal && takes_input)
			if takes_input {
				if hittable do hit = i
				if is_scroll_container(&f.tree.style[i]) do scroll = i
			}
		}
		if .Clip in f.visual[i].flags && depth < len(clips) {
			c := r
			if depth > 0 do c = rect_intersect(c, clips[depth - 1].rect)
			clips[depth] = {i + f.size[i], c}
			depth += 1
		}
	}
	return
}

@(private)
abs_rect :: #force_inline proc "contextless" (f: ^Frame, n: u32) -> Layout_Rect {
	r := f.tree.rounded[n]
	return {f.abs[n].x, f.abs[n].y, r.w, r.h}
}

@(private)
rect_contains :: #force_inline proc "contextless" (r: Layout_Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h
}

@(private)
rect_intersect :: proc "contextless" (a, b: Layout_Rect) -> Layout_Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

@(private)
rect_union :: proc "contextless" (a, b: Layout_Rect) -> Layout_Rect {
	if a.w <= 0 || a.h <= 0 do return b
	if b.w <= 0 || b.h <= 0 do return a
	x0, y0 := min(a.x, b.x), min(a.y, b.y)
	x1, y1 := max(a.x + a.w, b.x + b.w), max(a.y + a.h, b.y + b.h)
	return {x0, y0, x1 - x0, y1 - y0}
}

@(private)
push_cmd :: #force_inline proc "contextless" (f: ^Frame, c: Cmd) {
	if f.cmd_count < len(f.cmds) {
		f.cmds[f.cmd_count] = c
		f.cmd_count += 1
	} else {
		f.cmd_dropped += 1
		f.cmd_overflow = true
	}
}

// effective_opacity multiplies node i's opacity into its parent's; NaN counts
// as 0. Parents come before their children, so theirs is already known.
@(private)
effective_opacity :: #force_inline proc "contextless" (f: ^Frame, i: u32) -> f32 {
	o: f32 = 1
	if own, set := f.visual[i].opacity.?; set do o = min(own, 1) if own > 0 else 0
	return o if f.parent[i] == NONE else o * f.opacity[f.parent[i]]
}

@(private)
casts_shadow :: #force_inline proc "contextless" (s: ^Shadow, r: Layout_Rect) -> bool {
	return u32(s.color) & 0xFF != 0 && r.w > 0 && r.h > 0
}

// paint_rect returns the pixels node n may draw on: its rect, grown on every
// side by the reach of its shadow, and then the box around that once turned.
@(private)
paint_rect :: #force_inline proc "contextless" (f: ^Frame, n: u32) -> Layout_Rect {
	r := abs_rect(f, n)
	s := &f.visual[n].shadow
	if casts_shadow(s, r) {
		reach := max(s.spread, 0) + math.ceil(1.5 * max(s.blur, 0)) + 2
		x, y := abs(s.offset.x) + reach, abs(s.offset.y) + reach
		r = {r.x - x, r.y - y, r.w + 2 * x, r.h + 2 * y}
	}
	return turned_bounds(r, f.turn[n]) if f.turned else r
}

@(private)
rotate :: proc "contextless" (v: [2]f32, angle: f32) -> [2]f32 {
	sin, cos := math.sincos(angle)
	return {v.x * cos - v.y * sin, v.x * sin + v.y * cos}
}

// turn_add gives a node centered on center, before any turn, a rotation of its
// own inside t. Its center goes where t takes it and becomes the new pivot.
@(private)
turn_add :: proc "contextless" (t: Turn, center: [2]f32, own: f32) -> Turn {
	angle := t.angle + own
	if angle - angle != 0 do return t // not finite
	pivot := t.pivot + rotate(center + t.shift - t.pivot, t.angle)
	return {angle, pivot, pivot - center}
}

// turned_bounds is the axis-aligned box around r once turned by t.
@(private)
turned_bounds :: proc "contextless" (r: Layout_Rect, t: Turn) -> Layout_Rect {
	if t == {} || r.w <= 0 || r.h <= 0 do return r
	half := [2]f32{r.w, r.h} / 2
	center := t.pivot + rotate([2]f32{r.x, r.y} + half + t.shift - t.pivot, t.angle)
	sin, cos := math.sincos(t.angle)
	sin, cos = abs(sin), abs(cos)
	reach := [2]f32{half.x * cos + half.y * sin, half.x * sin + half.y * cos}
	return {center.x - reach.x, center.y - reach.y, 2 * reach.x, 2 * reach.y}
}

// effective_turn works node i's rotation into its parent's. Until the first
// rotated node nothing is stored, so a frame without any pays only this check.
@(private)
effective_turn :: #force_inline proc "contextless" (f: ^Frame, i: u32, r: Layout_Rect) -> (t: Turn) {
	own := f.visual[i].rotation
	if !f.turned {
		if own == 0 do return
		f.turned = true
		for &earlier in f.turn[:i] do earlier = {}
	}
	if f.parent[i] != NONE do t = f.turn[f.parent[i]]
	if own != 0 do t = turn_add(t, {r.x + r.w / 2, r.y + r.h / 2}, own)
	f.turn[i] = t
	return
}

@(private)
emit_commands :: proc(ui: ^Ui, f: ^Frame) {
	ends: [64]u32
	depth := 0
	f.turned = false
	for i in 0 ..< u32(f.tree.count) {
		for depth > 0 && ends[depth - 1] <= i {
			depth -= 1
			push_cmd(f, {kind = .Clip_Pop, opacity = 1})
		}
		v := &f.visual[i]
		r := abs_rect(f, i)
		o := effective_opacity(f, i)
		f.opacity[i] = o
		turn := effective_turn(f, i, r)
		r.x += turn.shift.x
		r.y += turn.shift.y
		first := f.cmd_count
		// A modal without a size (hidden, or in a hidden subtree) is not on screen.
		if .Modal in v.flags && r.w > 0 && r.h > 0 do f.modal = i
		if casts_shadow(&v.shadow, r) {
			push_cmd(f, {kind = .Shadow, color = v.shadow.color, rect = r, radius = v.radius, opacity = o, shadow = v.shadow})
		}
		// A box may be only a bevel, e.g. one laid over a picture, and a gradient
		// may start transparent.
		fill_end := v.bg_end if v.bg_gradient != .None else 0
		if u32(v.bg | fill_end | v.top_highlight | v.bottom_shade) & 0xFF != 0 {
			push_cmd(f, {
				kind          = .Rect,
				gradient_dir  = v.bg_gradient,
				color         = v.bg,
				bg_end        = v.bg_end,
				top_highlight = v.top_highlight,
				bottom_shade  = v.bottom_shade,
				rect          = r,
				radius        = v.radius,
				opacity       = o,
			})
		}
		if v.image.key != 0 do push_cmd(f, {kind = .Image, rect = r, radius = v.radius, opacity = o, image = v.image})
		if v.border_width > 0 && u32(v.border_color) & 0xFF != 0 {
			push_cmd(f, {kind = .Border, color = v.border_color, rect = r, radius = v.radius, border_width = v.border_width, border_dash = v.border_dash, opacity = o})
		}
		if v.custom != 0 do push_cmd(f, {kind = .Custom, rect = r, radius = v.radius, opacity = o, custom = v.custom})
		if f.text[i].len > 0 {
			size := v.font_size if v.font_size > 0 else 14
			push_cmd(f, {kind = .Text, color = v.text_color, rect = r, font_size = size, font_weight = v.font_weight, opacity = o, text = node_text(f, i)})
		}
		if .Clip in v.flags && depth < len(ends) {
			push_cmd(f, {kind = .Clip_Push, rect = r, radius = v.radius, opacity = 1})
			ends[depth] = i + f.size[i]
			depth += 1
		}
		if turn.angle != 0 {
			for &c in f.cmds[first:f.cmd_count] do c.rotation, c.pivot = turn.angle, turn.pivot
		}
	}
	for ; depth > 0; depth -= 1 do push_cmd(f, {kind = .Clip_Pop, opacity = 1})
	if f.cmd_overflow {
		report(ui, "gui: %d drawing commands dropped: over %d in one frame; raise Config.max_nodes", f.cmd_dropped, len(f.cmds))
	}
}

// compute_damage unions the old and new painted rects (shadow and rotation
// included) of every node that appeared, vanished, moved, turned, resized or
// changed its look, an ancestor's offset, rotation or opacity included. A
// vanished node's state slot is freed at once unless it holds widget state
// (state()), which lives for state_ttl builds: its layout cache and memo deps
// serve only the next frame, and a long scroll would otherwise fill the table
// with them.
@(private)
compute_damage :: proc(ui: ^Ui, f: ^Frame) {
	prev := &ui.frames[1 - ui.cur]
	d: Layout_Rect
	any_turned := f.turned || prev.turned
	for i in 0 ..< u32(f.tree.count) {
		p := f.prev_index[i]
		if p == NONE {
			d = rect_union(d, paint_rect(f, i))
			continue
		}
		turned := false
		if any_turned {
			was := prev.turn[p] if prev.turned else {}
			is := f.turn[i] if f.turned else {}
			turned = was != is
		}
		if !f.same[i] || turned || abs_rect(prev, p) != abs_rect(f, i) || f.opacity[i] != prev.opacity[p] {
			d = rect_union(d, paint_rect(prev, p))
			d = rect_union(d, paint_rect(f, i))
		}
	}
	if ui.build > 1 {
		for j in 0 ..< u32(prev.tree.count) {
			s := slot_of(ui, prev, j)
			if s != nil && s.seen == ui.build do continue
			d = rect_union(d, paint_rect(prev, j))
			if s != nil && s.data_type == nil && s.extra_slot == 0 do state_remove(ui, int(state_index(ui, s)))
		}
	}
	// An offset can put edges between pixels; damage covers whole ones.
	x0, y0 := math.floor(d.x), math.floor(d.y)
	d = {x0, y0, math.ceil(d.x + d.w) - x0, math.ceil(d.y + d.h) - y0}
	ui.damage = d
	ui.has_damage = d.w > 0 && d.h > 0
}
