# `keymap`

`packages/keymap` is a standalone, zero-allocation layered keyboard shortcut resolver for Odin. It maps platform-independent key events and a focus scope path to registered commands, supports multi-chord sequences without timers, validates every layer at build time, and formats live menu labels directly from the compiled table.

## Why

- **Layered overrides**: Separate `Default`, `App`, and `User` layers let defaults, application bindings, and user config compose cleanly with `Run`, `Disable`, and `Unbind`.
- **No timeout**: Prefix conflicts are decided by the same precedence rule as full matches, so multi-chord sequences never stall on a 1-second timer.
- **Explicit contract**: Ten laws (L1–L10) define exact resolution, validation, repeat, and text-input separation; exhaustive tests and mutation checks enforce them.

## Install

Odin has no package manager. Copy `packages/keymap` into your repository and import it by relative path or collection. The library imports only `core:` and `base:` (never `vendor:`, SDL, or UI code); `tests/imports_test.odin` enforces this boundary.

## Minimal Example

<!-- snippet: examples/snippets/minimal/main.odin -->
```odin
package snippet_minimal

import "core:fmt"
import "core:os"
import keymap "../../.."

SCOPE_EDITOR :: keymap.Scope(1)

CMD_SAVE     :: keymap.Command(1)
CMD_SAVE_ALL :: keymap.Command(2)

main :: proc() {
	km: keymap.Keymap
	if err := keymap.keymap_init(&km); err != nil {
		fmt.eprintfln("keymap_init failed: %v", err)
		os.exit(1)
	}
	defer keymap.keymap_destroy(&km)

	keymap.scope_register(&km, SCOPE_EDITOR, "editor")
	keymap.command_register(&km, CMD_SAVE, {name = "file.save", repeat = false})
	keymap.command_register(&km, CMD_SAVE_ALL, {name = "file.save_all", repeat = false})

	app_bindings := [?]keymap.Binding_Spec {
		{seq = "primary+s", command = CMD_SAVE, scope = SCOPE_EDITOR},
		{seq = "primary+k primary+s", command = CMD_SAVE_ALL, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .App, name = "app", bindings = app_bindings[:]},
	}

	problems := keymap.keymap_build(&km, .Mac, layers[:])
	if !keymap.keymap_ready(&km) {
		for p in problems {
			fmt.eprintln(p.message)
		}
		os.exit(1)
	}

	resolver: keymap.Resolver
	path := [?]keymap.Scope{keymap.ROOT, SCOPE_EDITOR}

	// Single-chord match: Cmd+S on Mac.
	res := keymap.resolve(&km, &resolver, path[:], {key = keymap.K_S, mods = {.Super}, down = true})
	fmt.printfln("Cmd+S -> kind=%v command=%d scope=%d", res.kind, res.command, res.scope)

	// Two-chord sequence: Cmd+K then Cmd+S.
	r1 := keymap.resolve(&km, &resolver, path[:], {key = keymap.K_K, mods = {.Super}, down = true})
	r2 := keymap.resolve(&km, &resolver, path[:], {key = keymap.K_S, mods = {.Super}, down = true})
	fmt.printfln("Cmd+K -> %v; Cmd+S -> %v (command=%d)", r1.kind, r2.kind, r2.command)

	// Menu label from the live keymap.
	live: [4]keymap.Sequence
	n := keymap.bindings_of(&km, CMD_SAVE, path[:], live[:])
	if n > 0 {
		buf: [64]u8
		fmt.printfln("Save label: %s", keymap.sequence_format(live[0], .Mac, buf[:]))
	}
}
```

See [API.md](API.md) for every public symbol and [examples/editor_demo/](examples/editor_demo/) for an SDL3 + JSON user-keymap demo with headless script tests.

## Model

- **Key / Chord / Sequence**: `Key` uses SDL3's `SDL_Keycode` numbering (unmodified code point for character keys, bit 30 for named keys). `Mods` is `{Shift, Ctrl, Alt, Super}`. A `Chord` is `{key, mods}` matched exactly; a `Sequence` holds `1..=MAX_SEQ` (4) chords.
- **Scope path**: Each focusable node may attach a `Scope`. Resolution takes the active scope path `P` from `ROOT` (index 0) to the focused node. Deeper scopes beat shallower scopes. Exception: `Source.User` bindings on `ROOT` use `len(P) - 1` so global user overrides beat scoped defaults.
- **Source layers**: `Default < App < User`. Precedence for a binding on `P` is the lexicographic tuple `(depth, source, order)` where `order` is declaration order within the source.
- **Target kinds**:
  - `.Run`: executes `command` on the owner of the winning binding's `scope`.
  - `.Disable`: when its sequence equals the current input sequence `s'`, suppresses every lower-precedence candidate with `source <= d.source` (including longer sequences); stronger sources survive even if shallower.
  - `.Unbind`: removes lower-precedence `.Run` bindings for the same `command` and exact sequence, leaving other commands on that chord intact.
- **Six results** (`Result_Kind`):
  - `Unhandled`: key release, modifier-only key, repeat while pending, or no matching binding from idle.
  - `Pending`: highest-precedence surviving candidate is longer than `s'`; `s'` is saved in `Resolver.pending`.
  - `Command`: exact match on a surviving `.Run` candidate; returns `command` and target `scope`, resets to idle.
  - `Unbound`: all `.Run` candidates were suppressed and a `.Disable` matched `s'`; swallows the key and resets to idle.
  - `Discarded`: `Resolver.pending` was non-empty and `s'` matched no candidate; drops pending state and resets to idle.
  - `Ignored_Repeat`: exact match on a key-repeat event whose command has `repeat == false`; resets to idle.

## Laws (L1–L10)

| # | Name | Contract |
| --- | --- | --- |
| L1 | Deterministic | `resolve(k, path, pending, event)` is pure with unique candidate precedence and no clock. |
| L2 | Precedence | Among matching `.Run` bindings, higher `(depth, source, order)` always wins. |
| L3 | Disable & Unbind | `Disable` suppresses lower-precedence `source <= d.source` (yielding `Unbound` if none survive); `Unbind(c)` removes only lower-precedence `Run(c)` on the same sequence. |
| L4 | Prefix without timeout | `Pending` occurs only when the winning candidate is longer than `s'`; pending length never exceeds `MAX_SEQ - 1` and clears on the next chord or focus change (`resolver_reset`). |
| L5 | Text separate from commands | Build rejects any printable chord (graphic key with `{Shift}` subset; Mac also `{Shift, Alt}`; Windows also `{Ctrl, Alt}` with optional `Shift`). |
| L6 | Target scope | `Command(c, scope)` is delivered only to the owner of `scope`, which is present in `path`. |
| L7 | Input order | Resolution results and text events reach targets in input order. |
| L8 | Repeat & release | Releases never trigger commands; repeats trigger only commands with `repeat == true` and never extend a pending sequence. |
| L9 | Complete validation | `keymap_build` installs bindings if and only if zero `Error` problems exist; cross-source duplicates and prefixes are allowed. |
| L10 | IME first | While IME preedit is non-empty, the integrator does not call `resolve` and leaves key events to the IME. |

## Validation Problems

`keymap_build` checks all registrations and layers in one pass into pre-allocated buffers. Any `Error` rejects the build (`keymap_ready == false`); `Warning` never rejects and is never emitted for `Source.User`.

| Code | Severity | When | Fix |
| --- | --- | --- | --- |
| `Printable` | Error | Chord types text under L5 for `platform` | Add `Ctrl`, `Alt`, or `Super` (avoid Option-only on Mac and `Ctrl+Alt` on Windows) |
| `Duplicate` | Error | Same `(scope, source, seq)` bound twice, or duplicate Command/Scope ID | Remove one binding or use unique IDs |
| `Prefix` | Error | One sequence is a proper prefix of another in the same `(scope, source)` | Rebind one sequence or move override to a higher `Source` |
| `Too_Long` | Error | Sequence has more than `MAX_SEQ` (4) chords | Shorten to at most 4 chords |
| `Unknown_Command` | Error | `.Run` or `.Unbind` references an unregistered `Command` (or `COMMAND_NONE`) | Register with `command_register` before `keymap_build` |
| `Unknown_Scope` | Error | Binding references an unregistered `Scope` (or `SCOPE_NONE`), or `scope_register` called with `SCOPE_NONE` | Register a valid `Scope` with `scope_register` before `keymap_build` |
| `Bad_Name` | Error | Command or scope name is empty or outside `[a-z0-9_.]` | Rename using lowercase ASCII letters, digits, `_`, or `.` |
| `Duplicate_Name` | Error | Two commands or two scopes share the same name | Give each command/scope a unique name |
| `Capacity` | Error | Registrations or bindings exceed `Config` limits | Raise `max_commands`, `max_scopes`, or `max_bindings` in `Config` |
| `Parse` | Error | Malformed chord string (empty, unknown/duplicate modifier, missing/unknown key, modifier as key) | Fix chord syntax |
| `Reserved` | Warning | `Default`/`App` layer binds an OS-reserved shortcut on `platform` | Pick another chord (ignored on `User` layer) |
| `Layout_Sensitive` | Warning | `Default`/`App` layer uses punctuation that shifts across layouts (`@ $ {} [] \ ~ \| ^ ' < >`) | Prefer a letter or function key |
| `Alt_Letter` | Warning | `Default`/`App` layer binds `Alt+<letter>` on Windows or Linux | Use `Ctrl` to avoid menu access-key collisions |

## Platform Notes

Applications map platform events at a single boundary. With SDL3, `keymap.Key(e.key)` is a direct cast and `KMOD_MODE` / lock keys are dropped:

<!-- snippet: examples/snippets/sdl3_map/main.odin -->
```odin
package snippet_sdl3_map

import "vendor:sdl3"
import keymap "../../.."

// Map an SDL3 KeyboardEvent to keymap.Key_Event.
// KMOD_MODE (AltGr on Linux), CapsLock, NumLock, and ScrollLock are dropped.
key_event_from_sdl :: proc(e: sdl3.KeyboardEvent) -> keymap.Key_Event {
	m: keymap.Mods
	if e.mod & sdl3.KMOD_SHIFT != sdl3.KMOD_NONE do m += {.Shift}
	if e.mod & sdl3.KMOD_CTRL != sdl3.KMOD_NONE do m += {.Ctrl}
	if e.mod & sdl3.KMOD_ALT != sdl3.KMOD_NONE do m += {.Alt}
	if e.mod & sdl3.KMOD_GUI != sdl3.KMOD_NONE do m += {.Super}
	return {key = keymap.Key(e.key), mods = m, down = e.down, repeat = e.repeat}
}

main :: proc() {
	ev := sdl3.KeyboardEvent{key = sdl3.K_S, mod = sdl3.KMOD_LCTRL, down = true}
	_ = key_event_from_sdl(ev)
}
```

- **AltGr**:
  - **Linux (X11 & Wayland)**: Level 3 arrives as `SDL_KMOD_MODE`, never `Ctrl` or `Alt`. Dropping `MODE` leaves empty `Mods`, so AltGr chords resolve to `Unhandled` and text input delivers the typed character (e.g. `@`).
  - **Windows**: Windows interprets `Ctrl+Alt` as AltGr on some layouts, so L5 rejects graphic keys with `{Ctrl, Alt}` (and optional `Shift`) on `.Windows`.
  - **macOS**: Option types characters, so L5 rejects graphic keys with `{Alt}` or `{Shift, Alt}` on `.Mac`.
- **`latin_letters`**: SDL3 defaults `SDL_HINT_KEYCODE_OPTIONS` to `"french_numbers,latin_letters"`, mapping non-Latin layouts (e.g. Russian) to Latin keycodes so shortcuts like `Ctrl+C` still deliver `K_C`.
- **IME (L10)**: SDL still emits `KEY_DOWN` events during IME composition (verified in SDL 3.4.18 `SDL_waylandevents.c`). Integrators must skip `resolve` while IME preedit text is non-empty.

### Linux E2E Evidence

Verified by `make e2e-keymap-linux` ([scripts/e2e/keymap_driver.py](../../scripts/e2e/keymap_driver.py), [tests/e2e/keymap/probe/main.odin](../../tests/e2e/keymap/probe/main.odin)) on SDL 3.4.18 across both X11 (`Xvfb` + `xdotool`) and Wayland (`sway` headless + `zwp_virtual_keyboard_v1`):

| Case | Backend | Layout | SDL `key` / `mod` / `text` | `keymap` Result |
| --- | --- | --- | --- | --- |
| `altgr_q_de` | X11, Wayland | `de` | `key=q (0x71)`, `mod=MODE`, `text='@'` | `Unhandled` |
| `ctrl_shift_z_us` | X11, Wayland | `us` | `key=z (0x7a)`, `mod=LCTRL+LSHIFT` | `Command(edit.redo)` |
| `ctrl_c_ru` | X11, Wayland | `ru` | `key=c (0x63)`, `mod=LCTRL` | `Command(edit.copy)` |
| `alt_f_us` | X11, Wayland | `us` | `key=f (0x66)`, `mod=LALT` | `Command(test.alt_f)` |
| `shift_a_us` | X11, Wayland | `us` | `key=a (0x61)`, `mod=LSHIFT`, `text='A'` | `Unhandled` |

## Performance

Measured by `make bench-keymap` ([bench/main.odin](bench/main.odin)) at 1,000 bindings across 8 scopes (median of 25 runs, `-o:speed`). Zero heap allocations after `keymap_init` and every latency target are hard failures:

| Operation | Target (median) | Heap Allocs |
| --- | --- | --- |
| `resolve` (1k bindings: hit, miss, two-chord, depth 8) | `< 200 ns` | `0` |
| `bindings_of` (1k bindings, 3 live chords) | `< 50 µs` | `0` |
| `keymap_build` (1k bindings) | `< 1 ms` | `0` |

## Testing

```sh
make test-keymap          # unit, law, equivalence, API, import, and doc drift tests
make test-keymap-mutants  # kills 7 compile-time mutants against L2/L3/L4/L8
make test-keymap-examples # runs headless editor_demo scripts against golden outputs
make bench-keymap         # zero-alloc and latency regression gate (1k bindings)
make e2e-keymap-linux     # Linux SDL3 X11 + Wayland probe in container
```

## License

MIT. See [LICENSE](../../LICENSE).
