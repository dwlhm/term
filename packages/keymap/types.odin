package keymap

import "base:runtime"

MAX_SEQ :: 4

// Key uses SDL3's SDL_Keycode numbering: Unicode code point without Shift for
// character keys, bit 30 (K_SCANCODE_MASK) for named keys, plus C0 control
// codes (Backspace 0x08, Tab 0x09, Return/Enter 0x0D, Escape 0x1B) and DEL
// (0x7F). Values match Odin vendor:sdl3/sdl3_keycode.odin; keymap does not
// import vendor:sdl3.
Key :: distinct u32

@(private)
K_EXTENDED_MASK :: u32(1 << 29)
@(private)
K_SCANCODE_MASK :: u32(1 << 30)

K_UNKNOWN       :: Key(0x00000000)
K_BACKSPACE     :: Key(0x00000008)
K_TAB           :: Key(0x00000009)
K_RETURN        :: Key(0x0000000d)
K_ENTER         :: K_RETURN
K_ESCAPE        :: Key(0x0000001b)
K_SPACE         :: Key(0x00000020)
K_EXCLAIM       :: Key(0x00000021)
K_DBLAPOSTROPHE :: Key(0x00000022)
K_HASH          :: Key(0x00000023)
K_DOLLAR        :: Key(0x00000024)
K_PERCENT       :: Key(0x00000025)
K_AMPERSAND     :: Key(0x00000026)
K_APOSTROPHE    :: Key(0x00000027)
K_LEFTPAREN     :: Key(0x00000028)
K_RIGHTPAREN    :: Key(0x00000029)
K_ASTERISK      :: Key(0x0000002a)
K_PLUS          :: Key(0x0000002b)
K_COMMA         :: Key(0x0000002c)
K_MINUS         :: Key(0x0000002d)
K_PERIOD        :: Key(0x0000002e)
K_SLASH         :: Key(0x0000002f)
K_0             :: Key(0x00000030)
K_1             :: Key(0x00000031)
K_2             :: Key(0x00000032)
K_3             :: Key(0x00000033)
K_4             :: Key(0x00000034)
K_5             :: Key(0x00000035)
K_6             :: Key(0x00000036)
K_7             :: Key(0x00000037)
K_8             :: Key(0x00000038)
K_9             :: Key(0x00000039)
K_COLON         :: Key(0x0000003a)
K_SEMICOLON     :: Key(0x0000003b)
K_LESS          :: Key(0x0000003c)
K_EQUALS        :: Key(0x0000003d)
K_GREATER       :: Key(0x0000003e)
K_QUESTION      :: Key(0x0000003f)
K_AT            :: Key(0x00000040)
K_LEFTBRACKET   :: Key(0x0000005b)
K_BACKSLASH     :: Key(0x0000005c)
K_RIGHTBRACKET  :: Key(0x0000005d)
K_CARET         :: Key(0x0000005e)
K_UNDERSCORE    :: Key(0x0000005f)
K_GRAVE         :: Key(0x00000060)
K_A             :: Key(0x00000061)
K_B             :: Key(0x00000062)
K_C             :: Key(0x00000063)
K_D             :: Key(0x00000064)
K_E             :: Key(0x00000065)
K_F             :: Key(0x00000066)
K_G             :: Key(0x00000067)
K_H             :: Key(0x00000068)
K_I             :: Key(0x00000069)
K_J             :: Key(0x0000006a)
K_K             :: Key(0x0000006b)
K_L             :: Key(0x0000006c)
K_M             :: Key(0x0000006d)
K_N             :: Key(0x0000006e)
K_O             :: Key(0x0000006f)
K_P             :: Key(0x00000070)
K_Q             :: Key(0x00000071)
K_R             :: Key(0x00000072)
K_S             :: Key(0x00000073)
K_T             :: Key(0x00000074)
K_U             :: Key(0x00000075)
K_V             :: Key(0x00000076)
K_W             :: Key(0x00000077)
K_X             :: Key(0x00000078)
K_Y             :: Key(0x00000079)
K_Z             :: Key(0x0000007a)
K_LEFTBRACE     :: Key(0x0000007b)
K_PIPE          :: Key(0x0000007c)
K_RIGHTBRACE    :: Key(0x0000007d)
K_TILDE         :: Key(0x0000007e)
K_DELETE        :: Key(0x0000007f)

K_CAPSLOCK      :: Key(0x40000039)
K_F1            :: Key(0x4000003a)
K_F2            :: Key(0x4000003b)
K_F3            :: Key(0x4000003c)
K_F4            :: Key(0x4000003d)
K_F5            :: Key(0x4000003e)
K_F6            :: Key(0x4000003f)
K_F7            :: Key(0x40000040)
K_F8            :: Key(0x40000041)
K_F9            :: Key(0x40000042)
K_F10           :: Key(0x40000043)
K_F11           :: Key(0x40000044)
K_F12           :: Key(0x40000045)
K_PRINTSCREEN   :: Key(0x40000046)
K_SCROLLLOCK    :: Key(0x40000047)
K_PAUSE         :: Key(0x40000048)
K_INSERT        :: Key(0x40000049)
K_HOME          :: Key(0x4000004a)
K_PAGEUP        :: Key(0x4000004b)
K_END           :: Key(0x4000004d)
K_PAGEDOWN      :: Key(0x4000004e)
K_RIGHT         :: Key(0x4000004f)
K_LEFT          :: Key(0x40000050)
K_DOWN          :: Key(0x40000051)
K_UP            :: Key(0x40000052)
K_NUMLOCKCLEAR  :: Key(0x40000053)
K_KP_DIVIDE     :: Key(0x40000054)
K_KP_MULTIPLY   :: Key(0x40000055)
K_KP_MINUS      :: Key(0x40000056)
K_KP_PLUS       :: Key(0x40000057)
K_KP_ENTER      :: Key(0x40000058)
K_KP_1          :: Key(0x40000059)
K_KP_2          :: Key(0x4000005a)
K_KP_3          :: Key(0x4000005b)
K_KP_4          :: Key(0x4000005c)
K_KP_5          :: Key(0x4000005d)
K_KP_6          :: Key(0x4000005e)
K_KP_7          :: Key(0x4000005f)
K_KP_8          :: Key(0x40000060)
K_KP_9          :: Key(0x40000061)
K_KP_0          :: Key(0x40000062)
K_KP_PERIOD     :: Key(0x40000063)
K_APPLICATION   :: Key(0x40000065)
K_KP_EQUALS     :: Key(0x40000067)
K_F13           :: Key(0x40000068)
K_F14           :: Key(0x40000069)
K_F15           :: Key(0x4000006a)
K_F16           :: Key(0x4000006b)
K_F17           :: Key(0x4000006c)
K_F18           :: Key(0x4000006d)
K_F19           :: Key(0x4000006e)
K_F20           :: Key(0x4000006f)
K_F21           :: Key(0x40000070)
K_F22           :: Key(0x40000071)
K_F23           :: Key(0x40000072)
K_F24           :: Key(0x40000073)
K_MENU          :: Key(0x40000076)

K_LCTRL         :: Key(0x400000e0)
K_LSHIFT        :: Key(0x400000e1)
K_LALT          :: Key(0x400000e2)
K_LGUI          :: Key(0x400000e3)
K_RCTRL         :: Key(0x400000e4)
K_RSHIFT        :: Key(0x400000e5)
K_RALT          :: Key(0x400000e6)
K_RGUI          :: Key(0x400000e7)
K_MODE          :: Key(0x40000101)

K_LEFT_TAB          :: Key(0x20000001)
K_LEVEL5_SHIFT      :: Key(0x20000002)
K_MULTI_KEY_COMPOSE :: Key(0x20000003)
K_LMETA             :: Key(0x20000004)
K_RMETA             :: Key(0x20000005)
K_LHYPER            :: Key(0x20000006)
K_RHYPER            :: Key(0x20000007)

Mod :: enum u8 {
	Shift,
	Ctrl,
	Alt,
	Super,
}
Mods :: bit_set[Mod; u8]

Chord :: struct {
	key:  Key,
	mods: Mods,
}

Sequence :: struct {
	chords: [MAX_SEQ]Chord,
	len:    u8,
}

Command :: distinct u32
COMMAND_NONE :: Command(0)

Scope :: distinct u32
ROOT :: Scope(0)
SCOPE_NONE :: Scope(max(u32))

Source :: enum u8 {
	Default,
	App,
	User,
}

Target_Kind :: enum u8 {
	Run,
	Disable,
	Unbind,
}

Platform :: enum u8 {
	Mac,
	Windows,
	Linux,
}

Command_Info :: struct {
	name:   string,
	repeat: bool,
}

Binding_Spec :: struct {
	seq:     string,
	command: Command,
	kind:    Target_Kind,
	scope:   Scope,
	loc:     runtime.Source_Code_Location,
}

Layer :: struct {
	source:   Source,
	name:     string,
	bindings: []Binding_Spec,
}

@(private)
Binding :: struct {
	seq:     Sequence,
	kind:    Target_Kind,
	command: Command,
	scope:   Scope,
	source:  Source,
	order:   u32,
}

Key_Event :: struct {
	key:    Key,
	mods:   Mods,
	down:   bool,
	repeat: bool,
}

Resolver :: struct {
	pending: Sequence,
}

Result_Kind :: enum u8 {
	Unhandled,
	Pending,
	Command,
	Unbound,
	Discarded,
	Ignored_Repeat,
}

Result :: struct {
	kind:    Result_Kind,
	command: Command,
	scope:   Scope,
}

Severity :: enum u8 {
	Warning,
	Error,
}

Problem_Code :: enum u8 {
	Printable,
	Duplicate,
	Prefix,
	Too_Long,
	Unknown_Command,
	Unknown_Scope,
	Bad_Name,
	Duplicate_Name,
	Capacity,
	Parse,
	Reserved,
	Layout_Sensitive,
	Alt_Letter,
}

Problem :: struct {
	code:        Problem_Code,
	severity:    Severity,
	source:      Source,
	layer:       string,
	entry_index: int,
	loc:         runtime.Source_Code_Location,
	message:     string,
}

Parse_Error_Kind :: enum u8 {
	None,
	Empty,
	Too_Long,
	Unknown_Modifier,
	Duplicate_Modifier,
	Unknown_Key,
	Missing_Key,
	Modifier_As_Key,
}

Parse_Error :: struct {
	kind:        Parse_Error_Kind,
	token:       string,
	chord_index: int,
	chord_count: int,
}

Config :: struct {
	max_commands:      int,
	max_scopes:        int,
	max_bindings:      int,
	max_problems:      int,
	message_buf_bytes: int,
}

DEFAULT_CONFIG :: Config {
	max_commands      = 256,
	max_scopes        = 64,
	max_bindings      = 1024,
	max_problems      = 256,
	message_buf_bytes = 32 * 1024,
}

@(private)
Command_Entry :: struct {
	id:   Command,
	info: Command_Info,
}

@(private)
Scope_Entry :: struct {
	id:   Scope,
	name: string,
}

@(private)
Reg_Error_Kind :: enum u8 {
	Cmd_Zero_Id,
	Cmd_Duplicate_Id,
	Cmd_Bad_Name,
	Cmd_Duplicate_Name,
	Cmd_Capacity,
	Scope_None_Id,
	Scope_Duplicate_Id,
	Scope_Bad_Name,
	Scope_Duplicate_Name,
	Scope_Capacity,
}

@(private)
Reg_Error :: struct {
	kind: Reg_Error_Kind,
	id:   u32,
	name: string,
}

@(private)
Index_Bucket :: struct {
	chord: Chord,
	start: u32,
	count: u32,
	used:  bool,
}

@(private)
Staged_Meta :: struct {
	layer:       string,
	entry_index: int,
	loc:         runtime.Source_Code_Location,
}

@(private)
Conflict_Pair :: struct {
	cur:  u32,
	prev: u32,
}

@(private)
Keymap_Impl :: struct {
	allocator:       runtime.Allocator,
	commands:        []Command_Entry,
	command_count:   int,
	cmd_index:       []u32, // open-addressed hash table by Command id: 0 = empty, else index + 1
	scopes:          []Scope_Entry,
	scope_count:     int,
	scope_index:     []u32, // open-addressed hash table by Scope id: 0 = empty, else index + 1
	reg_errors:      []Reg_Error,
	reg_error_count: int,
	bindings:        []Binding,
	binding_count:   int,
	staging:         []Binding,
	staging_meta:    []Staged_Meta,
	sorted_idx:      []u32,
	conflict_heap:   []Conflict_Pair,
	buckets:         []Index_Bucket,
	problems:        []Problem,
	problem_count:   int,
	msg_buf:         []u8,
	msg_len:         int,
	ready:           bool,
}

// Keymap holds the compiled, indexed keymap and its pre-allocated buffers.
// _impl is internal and not part of the public contract; interact with Keymap
// only through the package's public procedures.
Keymap :: struct {
	_impl: Keymap_Impl,
}

key_is_modifier :: proc "contextless" (k: Key) -> bool {
	switch k {
	case K_LCTRL, K_LSHIFT, K_LALT, K_LGUI,
	     K_RCTRL, K_RSHIFT, K_RALT, K_RGUI,
	     K_CAPSLOCK, K_NUMLOCKCLEAR, K_SCROLLLOCK,
	     K_MODE, K_LEVEL5_SHIFT, K_LMETA, K_RMETA, K_LHYPER, K_RHYPER:
		return true
	}
	return false
}

// key_is_graphic reports whether k is a graphic character key (L5):
// no bit 30 (scancode mask), no bit 29 (extended mask), outside C0 0x00..0x1F
// and DEL 0x7F; space (0x20) counts as graphic.
key_is_graphic :: proc "contextless" (k: Key) -> bool {
	v := u32(k)
	if v & (K_SCANCODE_MASK | K_EXTENDED_MASK) != 0 do return false
	if v < 0x20 || v == 0x7f || v > 0x10ffff do return false
	return true
}

@(private)
sequence_equal :: proc "contextless" (a, b: Sequence) -> bool {
	if a.len != b.len do return false
	for i in 0 ..< int(a.len) {
		if a.chords[i] != b.chords[i] do return false
	}
	return true
}

@(private)
sequence_is_prefix :: proc "contextless" (prefix, full: Sequence) -> bool {
	if prefix.len > full.len do return false
	for i in 0 ..< int(prefix.len) {
		if prefix.chords[i] != full.chords[i] do return false
	}
	return true
}

@(private)
sequence_is_proper_prefix :: proc "contextless" (prefix, full: Sequence) -> bool {
	return prefix.len < full.len && sequence_is_prefix(prefix, full)
}
