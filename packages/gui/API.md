# `packages/gui` API Reference

Public declarations exported by:

- [`package gui`](#package-gui) (`packages/gui`)
- [`package gui_widgets`](#package-gui_widgets) (`packages/gui/widgets`)

---

## `package gui`

Import path: `packages/gui`. Zero heap allocations after `init`.

### Core Types

```odin
Id    :: distinct u64
Color :: distinct u32 // 0xRRGGBBAA in sRGB with straight alpha
rgba  :: proc "contextless" (r, g, b: u8, a: u8 = 255) -> Color

Cursor :: enum u8 { Default, Pointer, Text, Col_Resize, Row_Resize, Not_Allowed }

Node_Flag :: enum u8 { Hit, Focusable, Text_Input, Clip, Reads_Size, Modal }
Node_Flags :: bit_set[Node_Flag; u8]

Font_Weight :: enum u8 { Regular, Medium, Semi_Bold, Bold }
Shadow      :: struct { offset: [2]f32, blur: f32, spread: f32, color: Color }
Image_Ref   :: struct { key: u64, version: u32, uv: [4]f32 } // key 0 = none; uv = {u0, v0, u1, v1}

Visual :: struct {
	bg:           Color,
	border_color: Color,
	border_width: f32,
	radius:       f32,
	text_color:   Color,
	font_size:    f32,
	cursor:       Cursor,
	flags:        Node_Flags,
	font_weight:  Font_Weight,
	opacity:      Maybe(f32), // nil = 1; clamped to [0, 1]
	shadow:       Shadow,
	image:        Image_Ref,
	custom:       u64,        // host-defined content; 0 = none
}

Response_Flag :: enum u8 { Hovered, Pressed, Clicked, Focused, Focus_Visible, Changed }
Response      :: bit_set[Response_Flag; u8]

Cmd_Kind :: enum u8 { Rect, Border, Text, Clip_Push, Clip_Pop, Shadow, Image, Custom }
Cmd :: struct {
	kind:         Cmd_Kind,
	font_weight:  Font_Weight, // Text
	color:        Color,
	rect:         Layout_Rect, // the node's rect; a Shadow draws outside it
	radius:       f32,         // Clip_Push: corner radius of the clip
	border_width: f32,
	font_size:    f32,
	opacity:      f32,         // effective; not yet applied to color
	text:         string,
	shadow:       Shadow,      // Shadow
	image:        Image_Ref,   // Image
	custom:       u64,         // Custom
}
```

- **Paint order** of one node: `Shadow`, `Rect`, `Image`, `Border`, `Custom`, `Text`, then `Clip_Push`, its children, `Clip_Pop`.
- **Shadow** is emitted when `shadow.color` has alpha and the node has a size.
- **Opacity** is the node's own times its ancestors', on each command. Overlapping commands blend one by one; it is not CSS group opacity. Clip commands carry `1`.
- **Font weight** reaches the `Text` command only. `Text_Measure_Proc` does not receive it, so layout measures every weight alike.
- **Damage** (`Ui.damage`) covers a changed node's rect in the old and the new frame, each grown per axis by its shadow's reach: `abs(offset) + max(spread, 0) + ceil(1.5 * blur) + 2`. Raise `Image_Ref.version` when the pixels behind `key` change; the node then repaints.
- **Command budget**: 8 per node of `Config.max_nodes`, the most one node can emit. If commands are ever dropped, `cmd_overflow` returns true and `errors_take` says how many; the list is then cut short and clips may be left open.

### Modal

A node with `.Modal` that is on screen (it has a size) keeps pointer hits, wheel scrolling and Tab / Shift+Tab inside its subtree. With several, the last in tree order wins, so a nested modal beats its parent.

- It works from the frame on screen: a modal traps input from the frame after the one that first builds it.
- It does not move focus. Call `focus_set` when it opens; until then keys still go to the node focused before. Tab from outside enters at the first node, Shift+Tab at the last.
- `pointer_over_ui` is true over any `.Hit` node, blocked or not, and over any node of the modal's subtree. To keep the mouse from content beside the dialog, make the modal node a backdrop that fills the window.

### Style (CSS Flexbox Level 1 Subset)

```odin
Unit :: enum u8 { Unset, Auto, Px, Pct }
Dim  :: struct { unit: Unit, value: f32 }
AUTO :: Dim{unit = .Auto}
px   :: proc "contextless" (v: f32) -> Dim
pct  :: proc "contextless" (v: f32) -> Dim

Sides          :: struct { left, right, top, bottom: Dim }
Flex_Direction :: enum u8 { Row, Column, Row_Reverse, Column_Reverse }
Justify        :: enum u8 { Flex_Start, Flex_End, Start, End, Center, Space_Between, Space_Around, Space_Evenly }
Align          :: enum u8 { Stretch, Flex_Start, Flex_End, Start, End, Center }
Align_Self     :: enum u8 { Auto, Stretch, Flex_Start, Flex_End, Start, End, Center }
Align_Content  :: enum u8 { Stretch, Flex_Start, Flex_End, Start, End, Center, Space_Between, Space_Around, Space_Evenly }
Overflow       :: enum u8 { Visible, Clip, Hidden }
Position       :: enum u8 { Relative, Absolute }
```

`Style{}` is a plain `display: flex` box with CSS initial values (`shrink = nil` defaults to `1`).

### Callbacks & Configuration

```odin
Text_Measure_Proc  :: #type proc(user: rawptr, text: string, font_size: f32) -> [2]f32
Text_Carets_Proc   :: #type proc(user: rawptr, text: string, font_size: f32, out: []f32) -> (count: int, ok: bool)
Clipboard_Get_Proc :: #type proc(user: rawptr, buf: []u8) -> (n: int, ok: bool)
Clipboard_Set_Proc :: #type proc(user: rawptr, text: string) -> bool

Text_Carets_Measure :: struct { measure: Text_Measure_Proc, user: rawptr }
text_carets_from_measure :: proc "contextless" (m: ^Text_Carets_Measure) -> (Text_Carets_Proc, rawptr)
```

`Config` (with `DEFAULT_CONFIG` defaults) sets arena capacities (`max_nodes`, `max_states`, `state_ttl`, `text_bytes`, `max_depth`, `max_text_carets`, `clipboard_buf_bytes`, `extra_state_slots`, `extra_state_bytes`, `max_errors`), text/clipboard callbacks, `caret_blink_interval` (`DEFAULT_CARET_BLINK_INTERVAL = 600ms`), and optional app-owned `keymap: ^keymap.Keymap`.

### Lifecycle & Frame Loop

```odin
init         :: proc(ui: ^Ui, cfg := DEFAULT_CONFIG, allocator := context.allocator) -> Init_Error
destroy      :: proc(ui: ^Ui)
wants_frame  :: proc "contextless" (ui: ^Ui, now: time.Duration) -> bool
next_wake    :: proc "contextless" (ui: ^Ui) -> (deadline: time.Duration, ok: bool)
invalidate   :: proc "contextless" (ui: ^Ui)
frame_begin  :: proc(ui: ^Ui, width, height: f32, now: time.Duration, loc := #caller_location)
frame_end    :: proc(ui: ^Ui)
commands     :: proc "contextless" (ui: ^Ui) -> []Cmd
cmd_overflow :: proc "contextless" (ui: ^Ui) -> bool
errors_take  :: proc(ui: ^Ui, allocator := context.temp_allocator) -> []string
dump         :: proc(ui: ^Ui, b: ^strings.Builder)
```

### Node Tree, Memoization & State

```odin
node_open       :: proc(ui: ^Ui, name: string, style: Style = {}, visual: Visual = {}, text: string = "", key: u64 = 0, scope: keymap.Scope = keymap.ROOT, loc := #caller_location) -> u32
node_close      :: proc(ui: ^Ui)
node_set_visual :: proc(ui: ^Ui, n: u32, visual: Visual)
response        :: proc "contextless" (ui: ^Ui, n: u32) -> Response
node_rect       :: proc "contextless" (ui: ^Ui, n: u32) -> (r: Layout_Rect, ok: bool)
scroll_delta    :: proc "contextless" (ui: ^Ui, n: u32) -> [2]f32
node_active     :: proc "contextless" (ui: ^Ui, n: u32) -> bool
measure_text    :: proc(ui: ^Ui, text: string, font_size: f32) -> [2]f32
text_carets     :: proc(ui: ^Ui, text: string, font_size: f32, loc := #caller_location) -> (xs: []f32, ok: bool)

// Deferred-close subtree memoization: skips body when deps hash matches previous frame.
memo            :: proc(ui: ^Ui, deps: u64, style: Style = {}, key: u64 = 0, loc := #caller_location) -> bool

// Fixed-size per-node persistent state (<= STATE_BYTES) and extra pool slice.
state           :: proc(ui: ^Ui, n: u32, $T: typeid) -> ^T where size_of(T) <= STATE_BYTES
state_extra     :: proc(ui: ^Ui, n: u32, loc := #caller_location) -> []u8
```

### Input, Focus & Keymap

```odin
commands_register  :: proc(km: ^keymap.Keymap)
input_mouse_move   :: proc "contextless" (ui: ^Ui, x, y: f32)
input_mouse_button :: proc "contextless" (ui: ^Ui, down: bool, clicks: u8 = 1)
input_scroll       :: proc "contextless" (ui: ^Ui, dx, dy: f32)
input_key          :: proc "contextless" (ui: ^Ui, key: keymap.Key, down: bool, mods: keymap.Mods, repeat := false)
input_text         :: proc "contextless" (ui: ^Ui, s: string)
input_preedit      :: proc "contextless" (ui: ^Ui, text: string, caret: int)

pointer_over_ui    :: proc "contextless" (ui: ^Ui, pos: [2]f32) -> bool
modal_active       :: proc "contextless" (ui: ^Ui) -> bool // a Modal node is on screen
mouse_pos          :: proc "contextless" (ui: ^Ui) -> [2]f32
mouse_down         :: proc "contextless" (ui: ^Ui) -> bool
mouse_pressed      :: proc "contextless" (ui: ^Ui) -> bool
mouse_clicks       :: proc "contextless" (ui: ^Ui) -> u8
preedit            :: proc "contextless" (ui: ^Ui) -> (text: string, caret: int)
text_input_wanted  :: proc "contextless" (ui: ^Ui) -> (rect: Layout_Rect, ok: bool)
set_text_input_rect :: proc "contextless" (ui: ^Ui, n: u32, r: Layout_Rect)

node_events        :: proc "contextless" (ui: ^Ui, n: u32) -> []Node_Event
command_received   :: proc "contextless" (ui: ^Ui, n: u32, c: keymap.Command) -> bool
key_pressed        :: proc "contextless" (ui: ^Ui, n: u32, key: keymap.Key, mods: keymap.Mods = {}) -> bool
key_released       :: proc "contextless" (ui: ^Ui, n: u32, key: keymap.Key) -> bool
key_down           :: proc "contextless" (ui: ^Ui, key: keymap.Key) -> bool
key_status         :: proc "contextless" (ui: ^Ui) -> keymap.Result
focus_set          :: proc "contextless" (ui: ^Ui, n: u32)
```

---

## `package gui_widgets`

Import path: `packages/gui/widgets`.

### Layout & Text

```odin
box          :: proc(ui: ^gui.Ui, style: gui.Style = {}, visual: gui.Visual = {}, key: u64 = 0, scope: keymap.Scope = keymap.ROOT, loc := #caller_location) -> bool
row          :: proc(ui: ^gui.Ui, gap: f32 = 0, key: u64 = 0, loc := #caller_location) -> bool
column       :: proc(ui: ^gui.Ui, gap: f32 = 0, key: u64 = 0, loc := #caller_location) -> bool
text         :: proc(ui: ^gui.Ui, s: string, key: u64 = 0, loc := #caller_location)

Text_Wrapped_Options :: struct {
	color:     gui.Color, // 0 uses THEME.text
	font_size: f32,       // 0 uses THEME.font_size
	line_gap:  f32,
	max_width: f32,       // 0 uses container's previous-frame width
}
text_wrapped :: proc(ui: ^gui.Ui, s: string, opts: Text_Wrapped_Options = {}, key: u64 = 0, loc := #caller_location)
```

`text_wrapped` wraps lines using UAX #14 (`packages/text/linebreak`) with UAX #29 (`packages/text/segment`) grapheme-cluster fallback for over-long unbreakable tokens, with zero heap allocations.

### Interactive Widgets

```odin
button :: proc(ui: ^gui.Ui, label: string, key: u64 = 0, loc := #caller_location) -> gui.Response

List :: struct { first, last: int, item: gui.Style, offset, total, view: f32 }
list :: proc(ui: ^gui.Ui, count: int, item_height: f32, style: gui.Style = {grow = 1}, overscan := 1, key: u64 = 0, loc := #caller_location) -> (l: List, ok: bool)

Scroll_Area :: struct { offset, content_h, view_h, max_offset: f32, view_node: u32 }
scroll_area :: proc(ui: ^gui.Ui, style: gui.Style = {grow = 1}, visual: gui.Visual = {}, gap: f32 = 0, key: u64 = 0, loc := #caller_location) -> (sa: Scroll_Area, ok: bool)
```

`scroll_area` supports mouse-wheel scrolling, viewport clipping, and a draggable overlay scrollbar thumb when `content_h > view_h`.

### Single-Line Text Field

```odin
text_commands_register :: proc(km: ^keymap.Keymap)
text_default_bindings  :: proc() -> []keymap.Binding

Text_Field_Options :: struct {
	placeholder:       string,
	max_len:           int, // max UTF-8 byte length; 0 = unlimited
	style:             gui.Style,
	bg:                gui.Color,
	border_color:      gui.Color,
	focus_ring:        gui.Color,
	text_color:        gui.Color,
	placeholder_color: gui.Color,
	selection_color:   gui.Color,
	caret_color:       gui.Color,
	caret_width:       f32,
	font_size:         f32,
	radius:            f32,
}

text_field :: proc(ui: ^gui.Ui, value: ^[dynamic]u8, opts: Text_Field_Options = {}, key: u64 = 0, loc := #caller_location) -> gui.Response
```

Requires `Config.text_carets` and `text_commands_register` on the active keymap; clipboard operations require `Config.clipboard_get` / `Config.clipboard_set`.
