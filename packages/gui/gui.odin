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
import "core:mem"
import "core:time"
import keymap "../keymap"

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
	Clip, // clips children to its rect
	// The build read the node's size from the frame on screen (node_rect);
	// when layout gives it another size, frame_end asks for one more frame.
	Reads_Size,
}
Node_Flags :: bit_set[Node_Flag;u8]

Visual :: struct {
	bg:           Color,
	border_color: Color,
	border_width: f32,
	radius:       f32,
	text_color:   Color,
	font_size:    f32,
	cursor:       Cursor,
	flags:        Node_Flags,
}

// Text_Measure_Proc returns the size of one line of text.
Text_Measure_Proc :: #type proc(user: rawptr, text: string, font_size: f32) -> [2]f32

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
	max_nodes:    int,
	max_states:   int,
	state_ttl:    int, // builds a state survives unseen
	text_bytes:   int, // text copied per frame
	max_depth:    int,
	measure_text: Text_Measure_Proc, // nil: an estimate until text/core lands
	measure_user: rawptr,
	// Optional app-owned keymap built with gui's layers included. When nil,
	// gui.init builds its own keymap from gui's Default layers only.
	keymap:       ^keymap.Keymap,
}

DEFAULT_CONFIG :: Config {
	max_nodes  = 4096,
	max_states = 8192,
	state_ttl  = 120,
	text_bytes = 64 * 1024,
	max_depth  = 128,
}

Response_Flag :: enum u8 {
	Hovered,
	Pressed,
	Clicked,
	Focused,
	Focus_Visible, // focused, and focus came from the keyboard
}
Response :: bit_set[Response_Flag;u8]

Cmd_Kind :: enum u8 {
	Rect,
	Border,
	Text,
	Clip_Push,
	Clip_Pop,
}

// Cmd is one drawing command in absolute pixels. Text commands carry the
// text as a slice into the frame's text buffer.
Cmd :: struct {
	kind:         Cmd_Kind,
	color:        Color,
	rect:         Layout_Rect,
	radius:       f32,
	border_width: f32,
	font_size:    f32,
	text:         string,
}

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
	cmds:       []Cmd,
	cmd_count:  int,
}

// Frame_Stats breaks down the cost of the last frame.
Frame_Stats :: struct {
	build, layout, paint, damage: time.Duration,
	nodes, clean:                 int,
}

ERROR_SLOTS :: 8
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
	mouse_released: bool,
	scroll:         [2]f32, // wheel delta since the last frame
	scroll_target:  Id, // innermost scroll container under the pointer
	hot, active:    Id,
	focus:          Id,
	focus_visible:  bool,
	focus_built:    Id, // focus as the build began, to see changes during it
	cursor:         Cursor,
	dirty:          bool,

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
	ime_preedit:      bool,

	// Keys, fed by input_key; resolved into per-node event spans each frame.
	keys:              [KEY_QUEUE]keymap.Key_Event,
	key_count:         int,
	key_batch:         int,
	keys_dropped:      int,
	keys_held:         [MAX_KEYS_HELD]keymap.Key,
	keys_held_count:   int,
	keys_held_dropped: int,
	node_ev_buf:       [KEY_QUEUE]Node_Event,
	node_ev_count:     int,
	node_ev_spans:     [KEY_QUEUE]Node_Event_Span,
	node_ev_span_count: int,

	// Results of the last frame_end.
	damage:     Layout_Rect,
	has_damage: bool,
	stats:      Frame_Stats,
	built_at:   time.Tick,

	errors:      [ERROR_SLOTS]Error_Msg,
	error_count: int,
	allocator:   mem.Allocator,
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
		f.cmds = make([]Cmd, 5 * n, allocator) or_return
		f.tree.measure = leaf_measure
		f.tree.measure_user = ui
		f.tree.cache = ui.layout_cache
		f.tree.cache_ref = f.slot
	}
	ui.stack = make([]u32, cfg.max_depth, allocator) or_return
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
		delete(f.cmds, a)
	}
	delete(ui.stack, a)
	delete(ui.states, a)
	delete(ui.layout_cache, a)
	ui^ = {}
}

// wants_frame reports whether anything changed since the last frame_end.
// When it is false the app can sleep until the next input event.
wants_frame :: proc "contextless" (ui: ^Ui) -> bool {return ui.dirty}

// invalidate asks for a frame, e.g. after app state changed off-input.
invalidate :: proc "contextless" (ui: ^Ui) {ui.dirty = true}

frame_begin :: proc(ui: ^Ui, width, height: f32, loc := #caller_location) {
	ui.build += 1
	ui.cur = int(ui.build & 1)
	ui.width, ui.height = width, height
	ui.error_count = 0

	prev := &ui.frames[1 - ui.cur]
	hot_index, scroll_index := hit_test(prev, ui.mouse)
	ui.hot = prev.id[hot_index] if hot_index != NONE else 0
	ui.scroll_target = prev.id[scroll_index] if scroll_index != NONE else 0
	ui.cursor = prev.visual[hot_index].cursor if hot_index != NONE else .Default
	if ui.mouse_pressed {
		ui.active = ui.hot
		ui.focus = ui.hot if hot_index != NONE && .Focusable in prev.visual[hot_index].flags else 0
		ui.focus_visible = false
	}
	if ui.keys_dropped > 0 {
		report(ui, "gui: %d key events dropped: over %d arrived between frames; build a frame whenever wants_frame is true", ui.keys_dropped, KEY_QUEUE)
		ui.keys_dropped = 0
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
	ui.mouse_released = false
	ui.scroll = {}
	state_sweep(ui)
	focus_check(ui, f)
	key_batch_drop(ui)
	// A focus change during the build, or keys left for the next batch,
	// need one more frame.
	ui.dirty = resized || ui.focus != ui.focus_built || ui.key_count > 0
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
	if ui.active == id && ui.mouse_released && ui.hot == id do r += {.Clicked}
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

// errors returns the misuse reports of the current frame.
errors :: proc(ui: ^Ui, allocator := context.temp_allocator) -> []string {
	out := make([]string, min(ui.error_count, ERROR_SLOTS), allocator)
	for &e, i in out do e = string(ui.errors[i].buf[:ui.errors[i].len])
	return out
}

// ---------------------------------------------------------------------------
// Input

input_mouse_move :: proc "contextless" (ui: ^Ui, x, y: f32) {
	ui.mouse = {x, y}
	ui.dirty = true
}

input_mouse_button :: proc "contextless" (ui: ^Ui, down: bool) {
	if down == ui.mouse_down do return
	ui.mouse_down = down
	if down {ui.mouse_pressed = true} else {ui.mouse_released = true}
	ui.dirty = true
}

// input_scroll adds a wheel or touchpad movement in pixels; positive dy
// scrolls toward the end of the content.
input_scroll :: proc "contextless" (ui: ^Ui, dx, dy: f32) {
	ui.scroll += {dx, dy}
	ui.dirty = true
}

// ---------------------------------------------------------------------------
// Internals

@(private)
report :: proc(ui: ^Ui, format: string, args: ..any) {
	if ui.error_count < ERROR_SLOTS {
		e := &ui.errors[ui.error_count]
		e.len = len(fmt.bprintf(e.buf[:], format, ..args))
	}
	ui.error_count += 1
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

@(private)
node_equal :: proc(f: ^Frame, n: u32, prev: ^Frame, p: u32) -> bool {
	if mem.compare_ptrs(&f.tree.style[n], &prev.tree.style[p], size_of(Style)) != 0 do return false
	if f.visual[n] != prev.visual[p] do return false
	return node_text(f, n) == node_text(prev, p)
}

@(private)
leaf_measure :: proc(user: rawptr, node: u32, known: [2]Maybe(f32), avail: [2]Avail) -> [2]f32 {
	ui := (^Ui)(user)
	f := &ui.frames[ui.cur]
	text := node_text(f, node)
	if len(text) == 0 do return {}
	size := f.visual[node].font_size
	if size <= 0 do size = 14
	if ui.cfg.measure_text != nil do return ui.cfg.measure_text(ui.cfg.measure_user, text, size)
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * size * 0.6, size * 1.25}
}

// hit_test returns the topmost Hit node and the innermost scroll container
// under p, honouring Clip ancestors.
@(private)
hit_test :: proc(f: ^Frame, p: [2]f32) -> (hit, scroll: u32) {
	Clip :: struct {
		end:  u32,
		rect: Layout_Rect,
	}
	clips: [64]Clip
	depth := 0
	hit, scroll = NONE, NONE
	for i in 0 ..< u32(f.tree.count) {
		for depth > 0 && clips[depth - 1].end <= i do depth -= 1
		r := abs_rect(f, i)
		visible := depth == 0 || rect_contains(clips[depth - 1].rect, p)
		if visible && rect_contains(r, p) {
			if .Hit in f.visual[i].flags do hit = i
			if is_scroll_container(&f.tree.style[i]) do scroll = i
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
	}
}

@(private)
emit_commands :: proc(ui: ^Ui, f: ^Frame) {
	ends: [64]u32
	depth := 0
	for i in 0 ..< u32(f.tree.count) {
		for depth > 0 && ends[depth - 1] <= i {
			depth -= 1
			push_cmd(f, {kind = .Clip_Pop})
		}
		v := &f.visual[i]
		r := abs_rect(f, i)
		if u32(v.bg) & 0xFF != 0 do push_cmd(f, {kind = .Rect, color = v.bg, rect = r, radius = v.radius})
		if v.border_width > 0 && u32(v.border_color) & 0xFF != 0 {
			push_cmd(f, {kind = .Border, color = v.border_color, rect = r, radius = v.radius, border_width = v.border_width})
		}
		if f.text[i].len > 0 {
			size := v.font_size if v.font_size > 0 else 14
			push_cmd(f, {kind = .Text, color = v.text_color, rect = r, font_size = size, text = node_text(f, i)})
		}
		if .Clip in v.flags && depth < len(ends) {
			push_cmd(f, {kind = .Clip_Push, rect = r})
			ends[depth] = i + f.size[i]
			depth += 1
		}
	}
	for ; depth > 0; depth -= 1 do push_cmd(f, {kind = .Clip_Pop})
}

// compute_damage unions the old and new rects of every node that appeared,
// vanished, moved, resized or changed its look. A vanished node's state slot
// is freed at once unless it holds widget state (state()), which lives for
// state_ttl builds: its layout cache and memo deps serve only the next frame,
// and a long scroll would otherwise fill the table with them.
@(private)
compute_damage :: proc(ui: ^Ui, f: ^Frame) {
	prev := &ui.frames[1 - ui.cur]
	d: Layout_Rect
	for i in 0 ..< u32(f.tree.count) {
		r := abs_rect(f, i)
		p := f.prev_index[i]
		if p == NONE {
			d = rect_union(d, r)
			continue
		}
		pr := abs_rect(prev, p)
		if pr != r || !f.same[i] {
			d = rect_union(d, pr)
			d = rect_union(d, r)
		}
	}
	if ui.build > 1 {
		for j in 0 ..< u32(prev.tree.count) {
			s := slot_of(ui, prev, j)
			if s != nil && s.seen == ui.build do continue
			d = rect_union(d, abs_rect(prev, j))
			if s != nil && s.data_type == nil do state_remove(ui, int(state_index(ui, s)))
		}
	}
	ui.damage = d
	ui.has_damage = d.w > 0 && d.h > 0
}
