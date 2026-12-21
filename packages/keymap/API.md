# `keymap` API Reference

All public declarations exported by `package keymap`. Every symbol in this file matches the golden contract list in `tests/public_api_test.odin`; `tests/docs_test.odin` fails if any symbol is missing or extra.

---

## Constants & Configuration

### `MAX_SEQ`

```odin
MAX_SEQ :: 4
```

Maximum number of chords in a `Sequence`. Sequences with more than `MAX_SEQ` chords fail validation with `Problem_Code.Too_Long`.

### `COMMAND_NONE`

```odin
COMMAND_NONE :: Command(0)
```

Sentinel command value representing no command. Registering `COMMAND_NONE` produces an `Error` problem at build time.

### `ROOT`

```odin
ROOT :: Scope(0)
```

Root scope, pre-registered as `"root"` by `keymap_init`. Every scope path passed to `resolve` or `bindings_of` must start with `ROOT` at index 0.

### `SCOPE_NONE`

```odin
SCOPE_NONE :: Scope(max(u32))
```

Sentinel scope value representing no scope, returned by `scope_lookup` on a miss. Registering `SCOPE_NONE` with `scope_register` is recorded and reported as an `Error` problem at build time, and any binding whose `scope` is `SCOPE_NONE` fails validation with `Problem_Code.Unknown_Scope`.

### `Config`

```odin
Config :: struct {
	max_commands:      int,
	max_scopes:        int,
	max_bindings:      int,
	max_problems:      int,
	message_buf_bytes: int,
}
```

Capacity limits for pre-allocated buffers in `keymap_init`. Every field must be `> 0` or `keymap_init` returns `.Invalid_Argument`.

### `DEFAULT_CONFIG`

```odin
DEFAULT_CONFIG :: Config {
	max_commands      = 256,
	max_scopes        = 64,
	max_bindings      = 1024,
	max_problems      = 256,
	message_buf_bytes = 32 * 1024,
}
```

Default `Config` used when `cfg` is omitted in `keymap_init`.

---

## Key & Chord Types

### `Key`

```odin
Key :: distinct u32
```

Logical key code using SDL3's `SDL_Keycode` numbering: Unicode code point without Shift for character keys, bit 30 for named keys, plus C0 control codes (`0x08`, `0x09`, `0x0D`, `0x1B`) and DEL (`0x7F`). Cast directly from `sdl3.Keycode`.

### `Mod`

```odin
Mod :: enum u8 {
	Shift,
	Ctrl,
	Alt,
	Super,
}
```

Chord modifier keys. `Super` is Command on macOS and the Windows/Super key elsewhere; CapsLock, NumLock, ScrollLock, and AltGr (`SDL_KMOD_MODE`) are excluded.

### `Mods`

```odin
Mods :: bit_set[Mod; u8]
```

Bit set of active `Mod` flags on a `Chord` or `Key_Event`.

### `Chord`

```odin
Chord :: struct {
	key:  Key,
	mods: Mods,
}
```

Single keystroke combining an unmodified logical `Key` and exact `Mods`.

### `Sequence`

```odin
Sequence :: struct {
	chords: [MAX_SEQ]Chord,
	len:    u8,
}
```

Fixed-capacity sequence of `1..=MAX_SEQ` chords (or `len == 0` when empty/idle).

### `key_is_graphic`

```odin
key_is_graphic :: proc "contextless" (k: Key) -> bool
```

Reports whether `k` is a graphic character key under Law L5: no scancode or extended mask bit, outside C0 (`0x00..0x1F`) and DEL (`0x7F`), and within Unicode range (`<= 0x10FFFF`); space (`0x20`) counts as graphic.

### `key_is_modifier`

```odin
key_is_modifier :: proc "contextless" (k: Key) -> bool
```

Reports whether `k` is a modifier or lock key (Left/Right Ctrl, Shift, Alt, GUI, CapsLock, NumLock, ScrollLock, Mode, Level5 Shift, Meta, Hyper). Modifier-only presses always resolve to `.Unhandled`.

---

## Keymap Types

### `Command`

```odin
Command :: distinct u32
```

Application-defined non-zero command identifier. Registered with a stable name and repeat flag via `command_register`.

### `Scope`

```odin
Scope :: distinct u32
```

Application-defined focus scope identifier. `ROOT` (`0`) is pre-registered as `"root"`; all other scopes must be registered via `scope_register`.

### `Source`

```odin
Source :: enum u8 {
	Default,
	App,
	User,
}
```

Binding layer origin ordered by precedence (`Default < App < User`). `User` layers never emit validation warnings, and `User` bindings on `ROOT` take the deepest depth of the active scope path.

### `Target_Kind`

```odin
Target_Kind :: enum u8 {
	Run,
	Disable,
	Unbind,
}
```

Action of a binding: `.Run` executes `command`, `.Disable` suppresses lower-precedence bindings with `source <= d.source` (yielding `.Unbound` if none survive), and `.Unbind` removes lower-precedence `.Run` bindings for `command` on the exact same sequence.

### `Platform`

```odin
Platform :: enum u8 {
	Mac,
	Windows,
	Linux,
}
```

Target operating system. Controls `"primary"` expansion (`Super` on Mac, `Ctrl` elsewhere), printable-chord checks (L5), platform warnings (`Reserved`, `Alt_Letter`), and `sequence_format` modifier ordering.

### `platform_host`

```odin
platform_host :: proc "contextless" () -> Platform
```

Returns the `Platform` corresponding to the compile-time `ODIN_OS`: `.Darwin` returns `.Mac`, `.Windows` returns `.Windows`, and every other target (Linux, BSDs such as FreeBSD/OpenBSD/NetBSD, and other non-Darwin/non-Windows Unix-like or freestanding targets) returns `.Linux`.

### `Command_Info`

```odin
Command_Info :: struct {
	name:   string,
	repeat: bool,
}
```

Metadata for a registered command: stable name matching `[a-z0-9_.]+` (e.g. `"file.save"`) and whether key-repeat events may trigger it (L8).

### `Binding_Spec`

```odin
Binding_Spec :: struct {
	seq:     string,
	command: Command,
	kind:    Target_Kind,
	scope:   Scope,
	loc:     runtime.Source_Code_Location,
}
```

Declarative binding entry passed to `keymap_build`. `seq` is parsed against `platform`; `kind` defaults to `.Run`; optional `loc` is included in diagnostic messages when set.

### `Layer`

```odin
Layer :: struct {
	source:   Source,
	name:     string,
	bindings: []Binding_Spec,
}
```

Named group of `Binding_Spec` entries belonging to a `Source`. Layer name and entry index appear in build diagnostics.

### `Keymap`

```odin
Keymap :: struct {
	_impl: Keymap_Impl,
}
```

Compiled, first-chord-indexed keymap and its pre-allocated buffers. Treat `_impl` as opaque; interact only through the public procedures.

---

## Lifecycle & Registration

### `keymap_init`

```odin
keymap_init :: proc(k: ^Keymap, cfg: Config = DEFAULT_CONFIG, allocator := context.allocator) -> mem.Allocator_Error
```

Pre-allocates all buffers for `k` according to `cfg` and pre-registers `ROOT` as `"root"`. No further heap allocations occur in `command_register`, `scope_register`, `keymap_build`, `resolve`, or `bindings_of`.

### `keymap_destroy`

```odin
keymap_destroy :: proc(k: ^Keymap)
```

Frees all buffers owned by `k` using the allocator given to `keymap_init` and zeroes `k`. Safe to call on a zeroed or already-destroyed `Keymap`.

### `command_register`

```odin
command_register :: proc(k: ^Keymap, id: Command, info: Command_Info)
```

Registers command `id` with `info`. Invalid names, `COMMAND_NONE`, duplicate IDs or names, or exceeding `Config.max_commands` are recorded without allocating and reported as `Error` problems by `keymap_build`.

### `command_registered`

```odin
command_registered :: proc "contextless" (k: ^Keymap, id: Command) -> bool
```

Reports whether `id` has been successfully registered on `k`.

### `scope_register`

```odin
scope_register :: proc(k: ^Keymap, id: Scope, name: string)
```

Registers scope `id` with stable `name` matching `[a-z0-9_.]+`. `SCOPE_NONE`, duplicate IDs or names, invalid names, or exceeding `Config.max_scopes` are recorded and reported as `Error` problems by `keymap_build`.

### `command_lookup`

```odin
command_lookup :: proc "contextless" (k: ^Keymap, name: string) -> (Command, bool)
```

Looks up a registered `Command` by its exact name (for loading user config files). Returns `(COMMAND_NONE, false)` if not found.

### `scope_lookup`

```odin
scope_lookup :: proc "contextless" (k: ^Keymap, name: string) -> (Scope, bool)
```

Looks up a registered `Scope` by its exact name, including `"root"`. Returns `(SCOPE_NONE, false)` if not found (including for an empty name), never `ROOT`.

### `command_name`

```odin
command_name :: proc "contextless" (k: ^Keymap, c: Command) -> (string, bool)
```

Returns the registered name for command `c` in O(1) via the command ID index, or `("", false)` if `c` is `COMMAND_NONE` or not registered.

### `scope_name`

```odin
scope_name :: proc "contextless" (k: ^Keymap, s: Scope) -> (string, bool)
```

Returns the registered name for scope `s` in O(1) via the scope ID index (`ROOT` returns `("root", true)`), or `("", false)` if `s` is `SCOPE_NONE` or not registered.

### `command_list`

```odin
command_list :: proc "contextless" (k: ^Keymap, out: []Command) -> int
```

Writes registered `Command` IDs into `out` in registration order, up to `len(out)`, and returns the number written. Performs no heap allocations.

---

## Building & Diagnostics

### `keymap_build`

```odin
keymap_build :: proc(k: ^Keymap, platform: Platform, layers: []Layer) -> []Problem
```

Validates all registrations and layers for `platform` and installs the indexed bindings into `k`'s pre-allocated buffers (zero allocations). If any `Error`-severity problem exists, no bindings are installed and `keymap_ready(k)` becomes `false`; warnings do not reject the build.

### `keymap_problems`

```odin
keymap_problems :: proc "contextless" (k: ^Keymap) -> []Problem
```

Returns the slice of problems produced by the most recent `keymap_build` (empty before the first build). Valid until the next `keymap_build` or `keymap_destroy`.

### `keymap_ready`

```odin
keymap_ready :: proc "contextless" (k: ^Keymap) -> bool
```

Reports whether the most recent `keymap_build` succeeded with zero `Error`-severity problems. False before the first build and after a failed build.

### `Severity`

```odin
Severity :: enum u8 {
	Warning,
	Error,
}
```

Diagnostic severity. Any `Error` rejects the build (L9); `Warning` is advisory and never emitted for `Source.User`.

### `Problem_Code`

```odin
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
```

Machine-readable validation diagnostic category. See `README.md` for the full table of codes, severities, and fixes.

### `Problem`

```odin
Problem :: struct {
	code:        Problem_Code,
	severity:    Severity,
	source:      Source,
	layer:       string,
	entry_index: int,
	loc:         runtime.Source_Code_Location,
	message:     string,
}
```

Single validation diagnostic returned by `keymap_build`. `message` points into `k`'s internal message buffer and includes origin details and a prescriptive fix.

---

## Resolution & Introspection

### `Key_Event`

```odin
Key_Event :: struct {
	key:    Key,
	mods:   Mods,
	down:   bool,
	repeat: bool,
}
```

Platform-independent key event passed to `resolve`.

### `Resolver`

```odin
Resolver :: struct {
	pending: Sequence,
}
```

Per-window multi-chord state. Zero-initialized idle; inspect `pending` to display a pending-chord status indicator, and call `resolver_reset` when focus changes.

### `Result_Kind`

```odin
Result_Kind :: enum u8 {
	Unhandled,
	Pending,
	Command,
	Unbound,
	Discarded,
	Ignored_Repeat,
}
```

Outcome of `resolve`: no match (`.Unhandled`), waiting for next chord (`.Pending`), matched command (`.Command`), suppressed by `Disable` (`.Unbound`), broken multi-chord prefix (`.Discarded`), or repeat on a non-repeatable command (`.Ignored_Repeat`).

### `Result`

```odin
Result :: struct {
	kind:    Result_Kind,
	command: Command,
	scope:   Scope,
}
```

Return value of `resolve`. `command` and `scope` are populated only when `kind == .Command`.

### `resolve`

```odin
resolve :: proc "contextless" (k: ^Keymap, r: ^Resolver, path: []Scope, e: Key_Event) -> Result
```

Deterministically resolves `e` against `k`, focus scope `path` (asserts `len(path) > 0 && path[0] == ROOT`), and pending state `r`. Pure given `(k, path, r.pending, e)`, no clock, zero allocations.

### `resolver_reset`

```odin
resolver_reset :: proc "contextless" (r: ^Resolver)
```

Clears any pending sequence in `r` back to idle. Call whenever the active focus path changes (L4).

### `bindings_of`

```odin
bindings_of :: proc(k: ^Keymap, c: Command, path: []Scope, out: []Sequence) -> int
```

Writes into `out` the live sequences that actually trigger `c` on `path`, ordered by descending precedence and deduplicated, returning the count written. Performs no heap allocations; asserts `path` starts with `ROOT`.

---

## Parsing & Formatting

### `chord_parse`

```odin
chord_parse :: proc(text: string, platform: Platform) -> (seq: Sequence, err: Parse_Error)
```

Parses a whitespace-separated sequence of `1..=MAX_SEQ` chords (e.g. `"primary+k primary+s"`). `platform` is required because `"primary"` maps to `Super` on Mac and `Ctrl` on Windows and Linux; zero allocations.

### `sequence_format`

```odin
sequence_format :: proc(seq: Sequence, platform: Platform, buf: []u8) -> string
```

Formats `seq` into `buf` for menus, palettes, and status lines without allocating. Modifier order follows platform conventions: Mac `⌃⌥⇧⌘`, Windows `Ctrl+Shift+Alt+Win+`, Linux `Shift+Ctrl+Alt+Super+`.

### `Parse_Error_Kind`

```odin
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
```

Failure category returned in `Parse_Error.kind` by `chord_parse`.

### `Parse_Error`

```odin
Parse_Error :: struct {
	kind:        Parse_Error_Kind,
	token:       string,
	chord_index: int,
	chord_count: int,
}
```

Detailed parse failure from `chord_parse`. `token` is a slice of the input string; `chord_index` is 0-based; `chord_count` is set when `kind == .Too_Long`.

---

## Key Constants (`K_*`)

Values match `vendor:sdl3`'s `SDL_Keycode` constants so `keymap.Key(e.key)` is a direct cast.

### Control & Whitespace

| Constant | Value | Notes |
| --- | --- | --- |
| `K_UNKNOWN` | `0x00000000` | Unknown key (always `.Unhandled`) |
| `K_BACKSPACE` | `0x00000008` | Backspace (non-graphic) |
| `K_TAB` | `0x00000009` | Tab (non-graphic) |
| `K_RETURN` | `0x0000000d` | Return / Enter (non-graphic) |
| `K_ENTER` | `K_RETURN` | Alias for `K_RETURN` |
| `K_ESCAPE` | `0x0000001b` | Escape (non-graphic) |
| `K_SPACE` | `0x00000020` | Space (graphic under L5) |
| `K_DELETE` | `0x0000007f` | Delete (non-graphic) |

### Punctuation & Symbols

| Constant | Value | Char |
| --- | --- | --- |
| `K_EXCLAIM` | `0x00000021` | `!` |
| `K_DBLAPOSTROPHE` | `0x00000022` | `"` |
| `K_HASH` | `0x00000023` | `#` |
| `K_DOLLAR` | `0x00000024` | `$` |
| `K_PERCENT` | `0x00000025` | `%` |
| `K_AMPERSAND` | `0x00000026` | `&` |
| `K_APOSTROPHE` | `0x00000027` | `'` |
| `K_LEFTPAREN` | `0x00000028` | `(` |
| `K_RIGHTPAREN` | `0x00000029` | `)` |
| `K_ASTERISK` | `0x0000002a` | `*` |
| `K_PLUS` | `0x0000002b` | `+` |
| `K_COMMA` | `0x0000002c` | `,` |
| `K_MINUS` | `0x0000002d` | `-` |
| `K_PERIOD` | `0x0000002e` | `.` |
| `K_SLASH` | `0x0000002f` | `/` |
| `K_COLON` | `0x0000003a` | `:` |
| `K_SEMICOLON` | `0x0000003b` | `;` |
| `K_LESS` | `0x0000003c` | `<` |
| `K_EQUALS` | `0x0000003d` | `=` |
| `K_GREATER` | `0x0000003e` | `>` |
| `K_QUESTION` | `0x0000003f` | `?` |
| `K_AT` | `0x00000040` | `@` |
| `K_LEFTBRACKET` | `0x0000005b` | `[` |
| `K_BACKSLASH` | `0x0000005c` | `\` |
| `K_RIGHTBRACKET` | `0x0000005d` | `]` |
| `K_CARET` | `0x0000005e` | `^` |
| `K_UNDERSCORE` | `0x0000005f` | `_` |
| `K_GRAVE` | `0x00000060` | `` ` `` |
| `K_LEFTBRACE` | `0x0000007b` | `{` |
| `K_PIPE` | `0x0000007c` | `\|` |
| `K_RIGHTBRACE` | `0x0000007d` | `}` |
| `K_TILDE` | `0x0000007e` | `~` |

### Digits

| Constant | Value |
| --- | --- |
| `K_0` | `0x00000030` |
| `K_1` | `0x00000031` |
| `K_2` | `0x00000032` |
| `K_3` | `0x00000033` |
| `K_4` | `0x00000034` |
| `K_5` | `0x00000035` |
| `K_6` | `0x00000036` |
| `K_7` | `0x00000037` |
| `K_8` | `0x00000038` |
| `K_9` | `0x00000039` |

### Letters

| Constant | Value |
| --- | --- |
| `K_A` | `0x00000061` |
| `K_B` | `0x00000062` |
| `K_C` | `0x00000063` |
| `K_D` | `0x00000064` |
| `K_E` | `0x00000065` |
| `K_F` | `0x00000066` |
| `K_G` | `0x00000067` |
| `K_H` | `0x00000068` |
| `K_I` | `0x00000069` |
| `K_J` | `0x0000006a` |
| `K_K` | `0x0000006b` |
| `K_L` | `0x0000006c` |
| `K_M` | `0x0000006d` |
| `K_N` | `0x0000006e` |
| `K_O` | `0x0000006f` |
| `K_P` | `0x00000070` |
| `K_Q` | `0x00000071` |
| `K_R` | `0x00000072` |
| `K_S` | `0x00000073` |
| `K_T` | `0x00000074` |
| `K_U` | `0x00000075` |
| `K_V` | `0x00000076` |
| `K_W` | `0x00000077` |
| `K_X` | `0x00000078` |
| `K_Y` | `0x00000079` |
| `K_Z` | `0x0000007a` |

### Function Keys

| Constant | Value |
| --- | --- |
| `K_F1` | `0x4000003a` |
| `K_F2` | `0x4000003b` |
| `K_F3` | `0x4000003c` |
| `K_F4` | `0x4000003d` |
| `K_F5` | `0x4000003e` |
| `K_F6` | `0x4000003f` |
| `K_F7` | `0x40000040` |
| `K_F8` | `0x40000041` |
| `K_F9` | `0x40000042` |
| `K_F10` | `0x40000043` |
| `K_F11` | `0x40000044` |
| `K_F12` | `0x40000045` |
| `K_F13` | `0x40000068` |
| `K_F14` | `0x40000069` |
| `K_F15` | `0x4000006a` |
| `K_F16` | `0x4000006b` |
| `K_F17` | `0x4000006c` |
| `K_F18` | `0x4000006d` |
| `K_F19` | `0x4000006e` |
| `K_F20` | `0x4000006f` |
| `K_F21` | `0x40000070` |
| `K_F22` | `0x40000071` |
| `K_F23` | `0x40000072` |
| `K_F24` | `0x40000073` |

### Navigation, System & Editing

| Constant | Value |
| --- | --- |
| `K_PRINTSCREEN` | `0x40000046` |
| `K_PAUSE` | `0x40000048` |
| `K_INSERT` | `0x40000049` |
| `K_HOME` | `0x4000004a` |
| `K_PAGEUP` | `0x4000004b` |
| `K_END` | `0x4000004d` |
| `K_PAGEDOWN` | `0x4000004e` |
| `K_RIGHT` | `0x4000004f` |
| `K_LEFT` | `0x40000050` |
| `K_DOWN` | `0x40000051` |
| `K_UP` | `0x40000052` |
| `K_APPLICATION` | `0x40000065` |
| `K_MENU` | `0x40000076` |

### Keypad

| Constant | Value |
| --- | --- |
| `K_KP_DIVIDE` | `0x40000054` |
| `K_KP_MULTIPLY` | `0x40000055` |
| `K_KP_MINUS` | `0x40000056` |
| `K_KP_PLUS` | `0x40000057` |
| `K_KP_ENTER` | `0x40000058` |
| `K_KP_1` | `0x40000059` |
| `K_KP_2` | `0x4000005a` |
| `K_KP_3` | `0x4000005b` |
| `K_KP_4` | `0x4000005c` |
| `K_KP_5` | `0x4000005d` |
| `K_KP_6` | `0x4000005e` |
| `K_KP_7` | `0x4000005f` |
| `K_KP_8` | `0x40000060` |
| `K_KP_9` | `0x40000061` |
| `K_KP_0` | `0x40000062` |
| `K_KP_PERIOD` | `0x40000063` |
| `K_KP_EQUALS` | `0x40000067` |

### Modifiers & Lock Keys

| Constant | Value | Notes |
| --- | --- | --- |
| `K_CAPSLOCK` | `0x40000039` | Modifier/lock (`key_is_modifier == true`) |
| `K_SCROLLLOCK` | `0x40000047` | Modifier/lock |
| `K_NUMLOCKCLEAR` | `0x40000053` | Modifier/lock |
| `K_LCTRL` | `0x400000e0` | Left Control |
| `K_LSHIFT` | `0x400000e1` | Left Shift |
| `K_LALT` | `0x400000e2` | Left Alt / Option |
| `K_LGUI` | `0x400000e3` | Left Super / Command |
| `K_RCTRL` | `0x400000e4` | Right Control |
| `K_RSHIFT` | `0x400000e5` | Right Shift |
| `K_RALT` | `0x400000e6` | Right Alt / Option |
| `K_RGUI` | `0x400000e7` | Right Super / Command |
| `K_MODE` | `0x40000101` | Mode / AltGr |

### Extended Keys

| Constant | Value | Notes |
| --- | --- | --- |
| `K_LEFT_TAB` | `0x20000001` | Extended key |
| `K_LEVEL5_SHIFT` | `0x20000002` | Modifier (`key_is_modifier == true`) |
| `K_MULTI_KEY_COMPOSE` | `0x20000003` | Compose key |
| `K_LMETA` | `0x20000004` | Modifier |
| `K_RMETA` | `0x20000005` | Modifier |
| `K_LHYPER` | `0x20000006` | Modifier |
| `K_RHYPER` | `0x20000007` | Modifier |
