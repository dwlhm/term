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

Node_Flag :: enum u8 { Hit, Focusable, Text_Input, Clip, Reads_Size, Modal, Long_Press, Host_Input }
Node_Flags :: bit_set[Node_Flag; u8]

Font_Weight :: enum u8 { Regular, Medium, Semi_Bold, Bold }
Shadow      :: struct { offset: [2]f32, blur: f32, spread: f32, color: Color }
Image_Ref   :: struct { key: u64, version: u32, uv: [4]f32 } // key 0 = none; uv = {u0, v0, u1, v1}

Gradient_Dir :: enum u8 { None, Vertical, Horizontal } // solid, top to bottom, left to right

Visual :: struct {
	bg:           Color,
	bg_end:       Color,        // the fill at the far edge; unused while bg_gradient is None
	bg_gradient:  Gradient_Dir,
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
	offset:       [2]f32,     // moves the node and its subtree after layout
	rotation:     f32,        // turns them around the node's center; radians, clockwise
}

Response_Flag :: enum u8 { Hovered, Pressed, Clicked, Right_Clicked, Long_Pressed, Focused, Focus_Visible, Changed }
Response      :: bit_set[Response_Flag; u8]

Cmd_Kind :: enum u8 { Rect, Border, Text, Clip_Push, Clip_Pop, Shadow, Image, Custom }
Cmd :: struct {
	kind:         Cmd_Kind,
	font_weight:  Font_Weight, // Text
	gradient_dir: Gradient_Dir, // Rect: the fill runs from color to bg_end
	color:        Color,
	bg_end:       Color,       // Rect; unused while gradient_dir is None
	rect:         Layout_Rect, // the node's rect before rotation; a Shadow draws outside it
	radius:       f32,         // Clip_Push: corner radius of the clip
	border_width: f32,
	font_size:    f32,
	opacity:      f32,         // effective; not yet applied to color
	text:         string,
	shadow:       Shadow,      // Shadow
	image:        Image_Ref,   // Image
	custom:       u64,         // Custom
	rotation:     f32,         // radians, clockwise on screen, around pivot; 0 = none
	pivot:        [2]f32,      // absolute pixels, like rect
}
```

- **Paint order** of one node: `Shadow`, `Rect`, `Image`, `Border`, `Custom`, `Text`, then `Clip_Push`, its children, `Clip_Pop`.
- **Shadow** is emitted when `shadow.color` has alpha and the node has a size.
- **Rect** is emitted when `bg`, a bevel color or, with a `bg_gradient`, `bg_end` has alpha.
- **Gradient**: with `bg_gradient` set the fill runs linearly from `bg` (top or left edge) to `bg_end` (bottom or right edge). Either end may be transparent. To fade a color out, keep its RGB and clear the alpha: `bg_end = bg & ~Color(0xFF)`. `opacity` applies to both ends.
- **Opacity** is the node's own times its ancestors', on each command. Overlapping commands blend one by one; it is not CSS group opacity. Clip commands carry `1`.
- **Offset** works like CSS `transform: translate`: it adds up down the tree and moves every command of the subtree, clips included, as well as hit tests and `node_rect`. Siblings keep their place. A frame that changes only offsets runs no layout, but does repaint. A value that is not finite counts as 0.
- **Rotation** turns a node and its subtree as one rigid body around the node's center, offset included. Every command of the subtree carries the same `rotation` and `pivot`, `Clip_Push` included (the clip shape turns too) and `Clip_Pop` not. To draw one, turn everything the command paints, shadow offset included, around `pivot`; `rect` is the box before the turn.
  - A rotated node inside a rotated one: the angles add up, `pivot` is its center as moved by the ancestors, and `rect` is moved to be centered on it. Nothing else is needed to draw it.
  - A frame that changes only rotations runs no layout, but does repaint. A value that is not finite counts as 0.
  - Hit tests, scrolling, `node_rect` and `text_input_wanted` ignore rotation: they use the box before the turn.
- **Font weight** reaches the `Text` command only. `Text_Measure_Proc` does not receive it, so layout measures every weight alike.
- **Damage** (`Ui.damage`) covers a changed node's rect in the old and the new frame, each grown per axis by its shadow's reach: `abs(offset) + max(spread, 0) + ceil(1.5 * blur) + 2`. For a rotated node it is the axis-aligned box around that grown rect once turned. The whole is rounded outward to full pixels. Raise `Image_Ref.version` when the pixels behind `key` change; the node then repaints.
- **Command budget**: 8 per node of `Config.max_nodes`, the most one node can emit. If commands are ever dropped, `cmd_overflow` returns true and `errors_take` says how many; the list is then cut short and clips may be left open.

### Modal

A node with `.Modal` that is on screen (it has a size) keeps pointer hits, wheel scrolling and Tab / Shift+Tab inside its subtree. With several, the last in tree order wins, so a nested modal beats its parent.

- It works from the frame on screen: a modal traps input from the frame after the one that first builds it.
- It does not move focus. Call `focus_set` when it opens; until then keys still go to the node focused before. Tab from outside enters at the first node, Shift+Tab at the last.
- `pointer_over_ui` is true over any `.Hit` node, blocked or not, and over any node of the modal's subtree. To keep the mouse from content beside the dialog, make the modal node a backdrop that fills the window.

### Host Input

A node with `.Host_Input` is a window onto content the host draws itself: over it the pointer is the host's. Nodes it covers get no hits and no wheel, and `pointer_over_ui` is false there. Nodes above it still take input, and so does a `.Modal` node it is not part of.

### Long Press

A node with `.Hit` and `.Long_Press` gets `.Long_Pressed` for one frame once the button has been held on it for `Config.long_press_duration` (`DEFAULT_CONFIG`: 420 ms; `0` = disabled).

- Moving more than `Config.long_press_slop` pixels (default 6) from the press cancels it for the rest of that press, so drags are unaffected.
- The release after a long press is not `.Clicked`.
- Without `.Long_Press` a node has no timer, and a click counts however long the button was held. The flag is read when the button goes down.
- `next_wake` includes the deadline, so a host that honours it builds the frame that fires.

### Motion

```odin
spring_step :: proc "contextless" (x, v, target, omega, zeta, dt: f32) -> (nx, nv: f32)
sway        :: proc(ui: ^Ui, active: bool, start: time.Duration, seed: u64, amplitude: f32 = 2.2, freq_hz: f32 = 2.6, ramp_s: f32 = 0.14) -> f32
wobble      :: proc(ui: ^Ui, active: bool, start: time.Duration, seed: u64, max_rad: f32 = 0.024, freq_hz: f32 = 3.2, ramp_s: f32 = 0.14) -> f32
```

- `spring_step` is the exact solution of a damped spring after `dt` seconds, so step size does not matter. `omega` is in rad/s; `zeta` below 1 overshoots, from 0.9999 on it is critically damped.
- `sway` is a sideways wobble for `Visual.offset.x` that grows from 0 after `start`, with a phase from `seed`. While `active` it wakes the ui every 16 ms; otherwise it returns 0.
- `wobble` is the same motion as an angle in radians, for `Visual.rotation`.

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

`Config` (with `DEFAULT_CONFIG` defaults) sets arena capacities (`max_nodes`, `max_states`, `state_ttl`, `text_bytes`, `max_depth`, `max_text_carets`, `clipboard_buf_bytes`, `extra_state_slots`, `extra_state_bytes`, `max_errors`), text/clipboard callbacks, `caret_blink_interval` (`DEFAULT_CARET_BLINK_INTERVAL = 600ms`), `long_press_duration` (`420ms`, 0 = disabled), `long_press_slop` (`6` px), and optional app-owned `keymap: ^keymap.Keymap`.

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

### Check Circle

```odin
check_circle :: proc(ui: ^gui.Ui, checked: bool, accent, border, bg: gui.Color, size: f32 = 20, key: u64 = 0, loc := #caller_location)
```

A round check mark: a `border` ring around `bg`, or when checked a disc of `accent` with a white dot. It only shows a state; clicks go to the node around it.

### Overview: Multi-Select

`overview` is documented at the top of `widgets/overview.odin`. Its multi-select fields:

| Field | Meaning |
| --- | --- |
| `Overview_Card.selectable` | the card reports long presses, and toggles while `multi_select` is on |
| `Overview_Card.checked` | its check mark while `multi_select` is on |
| `Overview_Props.multi_select` | the mode, owned by the host |
| `Overview_Result.long_pressed`, `long_pressed_id` | a selectable card was held, outside `multi_select` |
| `Overview_Result.toggled`, `toggled_id` | a selectable card was clicked during `multi_select` |

While `multi_select` is on, selectable cards wobble around their centers and show a check circle, no card shows its close and menu buttons, and none can be dragged. Cards that are not selectable, Enter, right clicks and sub-labels work as outside it.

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
