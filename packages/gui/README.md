# `packages/gui`

An immediate-mode UI API over a retained, incremental layout and command engine in pure Odin.

## Design Goals

- **Zero steady-state allocations**: `gui.init` pre-allocates double-buffered frame arenas, state slots, and command buffers; warm frames allocate `0` bytes.
- **Pure Odin, renderer-agnostic**: `packages/gui` imports only Odin's `core:`/`base:`, `packages/keymap`, `packages/text/segment`, and `packages/text/linebreak`. It never imports GPU, windowing, or C font libraries (`vendor:` / `packages/text/core`). Text measurement, caret positions, clipboard, and rendering are wired by the host application.
- **CSS Flexbox Level 1 layout**: Single-line flexbox (`layout.odin`) verified against Taffy flex conformance fixtures (`tests/taffy_flex_test.odin`).
- **Event-driven wakeups**: `wants_frame` and `next_wake` let the host sleep at 0 Hz when idle and wake only on input or caret blink deadlines.
- **Incremental memoization**: `gui.memo(ui, deps_hash, ...)` copies unchanged subtrees from the previous frame buffer without rebuilding them.

## Package Layout

- `packages/gui` (`package gui`) — core engine: `Ui`, frame lifecycle (`frame_begin`/`frame_end`), `Style` (CSS Flexbox), node tree, hit-testing, focus & keymap routing, `memo`, fixed-capacity `state` / `state_extra`, damage rects, and flat `Cmd` draw list.
- `packages/gui/widgets` (`package gui_widgets`) — widgets built solely on `gui`'s public API:
  - Layout & display: `box`, `row`, `column`, `text`, `text_wrapped` (UAX #14 + UAX #29 fallback)
  - Interactive: `button` (pointer + WAI-ARIA Enter/Space activation), `list` (virtualized fixed-height list), `scroll_area` (vertical scroll container with mouse wheel, clipping, and draggable overlay scrollbar thumb), `text_field` (single-line UTF-8 text input with IME preedit, grapheme/word navigation, selection, clipboard, and fixed-pool undo/redo).
- `packages/gui/tests` — unit tests, Taffy flexbox conformance suite, import-boundary check, focus/keymap tests, widget tests, and zero-allocation checks.
- `packages/gui/bench` — microbenchmarks for layout, memoization, virtual list, and text field frames.
- `packages/gui/examples/text_field_demo` — standalone SDL3 + `packages/text/core` interactive demo with real IME, clipboard, HiDPI text, `scroll_area`, and `text_wrapped`.

## Quick Start

```odin
import gui "packages/gui"
import w "packages/gui/widgets"
import keymap "packages/keymap"

km: keymap.Keymap
gui.commands_register(&km)
w.text_commands_register(&km)
// add default layers + keymap.build(&km, ...)

ui: gui.Ui
err := gui.init(&ui, gui.Config{
	max_nodes    = 4096,
	measure_text = my_measure_proc,
	measure_user = &my_font,
	text_carets  = my_carets_proc,
	text_carets_user = &my_font,
	keymap       = &km,
})
defer gui.destroy(&ui)

// Per frame (when gui.wants_frame(&ui, now) is true):
gui.frame_begin(&ui, width, height, now)
if w.column(&ui, gap = 8) {
	w.text(&ui, "Hello, gui")
	if .Clicked in w.button(&ui, "OK") {
		// handle click
	}
}
gui.frame_end(&ui)

for cmd in gui.commands(&ui) {
	// rasterize .Rect, .Border, .Text, .Clip_Push, .Clip_Pop
}
```

## Building & Testing

```bash
make test-gui            # unit tests + Taffy flex conformance + import boundary
make test-gui-examples   # SDL3 hidden-window smoke test (macOS)
make bench-gui           # layout, memo, list, and text_field benchmarks
make run-text-field-demo # interactive SDL3 demo window
```

Or directly with Odin (Linux, macOS, Windows):

```bash
odin check packages/gui -strict-style -no-entry-point
odin check packages/gui/widgets -strict-style -no-entry-point
odin test packages/gui/tests -strict-style -define:ODIN_TEST_THREADS=1
odin run packages/gui/bench -o:speed -strict-style
```

See [API.md](API.md) for the complete public API reference.
