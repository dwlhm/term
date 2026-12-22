# `packages/text`

`packages/text` is a standalone, zero-allocation-in-steady-state Unicode 18.0.0 text processing, shaping, rasterization, and paragraph layout suite for Odin.

## Architecture

The suite is split into five packages arranged in two layers: three pure-Odin Unicode algorithm packages (zero C dependencies) and two shaping/layout packages built on FreeType 2 and HarfBuzz.

```
         ┌─────────────────────────────────────────┐
         │                 layout                  │
         │  multi-span wrapping, bidi reorder,     │
         │  hit testing, caret & selection rects   │
         └───┬──────────┬──────────┬──────────┬────┘
             │          │          │          │
             ▼          │          │          ▼
         ┌───────┐      │          │     ┌───────────┐
         │ core  │──────┼──────────┼────▶│  segment  │
         │FT2+HB │      │          │     │  UAX #29  │
         │cache  │      ▼          ▼     └───────────┘
         └───────┘  ┌──────┐  ┌───────────┐
                    │ bidi │  │ linebreak │
                    │UAX #9│  │  UAX #14  │
                    └──────┘  └───────────┘
```

| Package | Standard / Backing | External Deps | Purpose |
| --- | --- | --- | --- |
| [`segment`](segment/) | Unicode 18.0.0 UAX #29 | None (pure Odin) | Forward & backward extended grapheme cluster and word boundary segmentation |
| [`bidi`](bidi/) | Unicode 18.0.0 UAX #9 | None (pure Odin) | Single-paragraph embedding level resolution (P2–P3, X1–X10, W1–W7, N0–N2, I1–I2, L1), L2 visual reordering, BD16 paired brackets, L4 mirroring lookup |
| [`linebreak`](linebreak/) | Unicode 18.0.0 UAX #14 (rev 57) | None (pure Odin) | Default line breaking rules LB1–LB31 via O(1)-space streaming `Iterator` |
| [`core`](core/) | FreeType 2 + HarfBuzz + UTS #51 | `freetype`, `harfbuzz` (+ OS fallback) | Face loading (disk/memory), LTR/RTL line shaping, OpenType features & variable fonts (`fvar`/`MVAR`), line metrics (`OS/2`/`hhea`/strike/native), per-grapheme fallback chains, fixed-capacity LRU glyph bitmap cache |
| [`layout`](layout/) | Combines `core`, `bidi`, `linebreak`, `segment` | Transitively `core` | Rich multi-span paragraph layout, UAX #14 wrapping, emergency grapheme wrap, alignment, `max_lines` + ellipsis truncation, hit testing, caret rect, selection rects |

## Conformance

All Unicode property tables are generated from Unicode 18.0.0 UCD files (`make gen-text-*`) and verified against the official conformance suites with zero skips:

| Package | Specification | Test Suite | Result |
| --- | --- | --- | --- |
| `segment` | UAX #29 (Unicode 18.0.0) | `GraphemeBreakTest.txt` | **853 / 853** (forward + backward) |
| `segment` | UAX #29 (Unicode 18.0.0) | `WordBreakTest.txt` | **1,944 / 1,944** (forward + backward) |
| `bidi` | UAX #9 (Unicode 18.0.0) | `BidiCharacterTest.txt` | **91,707 / 91,707** (levels + reorder + base level) |
| `bidi` | UAX #9 (Unicode 18.0.0) | `BidiTest.txt` | **770,241 / 770,241** (levels + reorder across direction bits) |
| `linebreak` | UAX #14 rev 57 (Unicode 18.0.0) | `LineBreakTest.txt` | **19,346 / 19,346** |
| `core` | OpenType shaping & variations | `unicode-org/text-rendering-tests` (`26cfb96d094b`, judged by `check.py`) | **503 pass**, 19 excluded (`@rtl` in single-run LTR harness), 231 locked known diffs (`tests/conformance/text-rendering-tests-expected.tsv`: 130 viewBox/typo-metrics convention, 75 HarfBuzz dotted-circle, 20 Mac-only cmap, etc.) |

## Performance & Zero-Allocation Contract

All five packages perform **zero Odin heap allocations** in steady state after initialization (`bidi.scratch_init`, `core.library_init`, `layout.layout_init`). Capacity limits are explicit via `Config` structs; buffers never silently truncate and return `Error.Capacity` (or `ok = false`) instead. Note that C libraries (FreeType, HarfBuzz, CoreText, Fontconfig) still allocate internally via `malloc`.

Measured on macOS by `make bench-text-core` ([core/bench/main.odin](core/bench/main.odin), median of 25 runs, `-o:speed`):

| Operation | Typical Median (macOS) | Odin Heap Allocs |
| --- | --- | --- |
| `shape_line` (80-char Latin, Noto Sans, warm) | ~7.4 µs | `0` |
| `glyph_raster` (cache hit, Gray8 / BGRA) | ~10 ns | `0` |

## Platform Support

The three pure-Odin packages (`segment`, `bidi`, `linebreak`) run on any Odin target without C libraries. `core` and `layout` require FreeType 2 and HarfBuzz:

| Platform | `segment` / `bidi` / `linebreak` | `core` Shaping & Raster (`FT2` + `HB`) | `core.fallback_system` (OS Fallback) |
| --- | --- | --- | --- |
| **macOS** | Supported | Supported | Supported — CoreText (`fallback_darwin.odin`) |
| **Linux** | Supported | Supported | Supported — Fontconfig (`fallback_linux.odin`) |
| **Windows** | Supported | Supported (`system:freetype`, `system:harfbuzz`) | Supported — DirectWrite (`fallback_windows.odin`) |

### C Dependencies

- **macOS (Homebrew)**:
  ```sh
  brew install freetype harfbuzz
  ```
  CoreText and CoreFoundation are system frameworks linked automatically.
- **macOS / Linux (Nix)**:
  ```sh
  nix develop
  ```
  Provides pinned Odin, FreeType, HarfBuzz, and Fontconfig.
- **Linux (Debian / Ubuntu)**:
  ```sh
  sudo apt-get install libfreetype-dev libharfbuzz-dev libfontconfig-dev
  ```
- **Windows (vcpkg)**:
  ```powershell
  vcpkg install freetype harfbuzz
  ```
  Ensure `freetype.lib` and `harfbuzz.lib` are on `LIB` (and their DLLs on `PATH` if dynamically linked). `core.fallback_system` uses Windows DirectWrite (`dwrite.lib`, shipped with Windows).

## Quickstart

```odin
package main

import "core:fmt"
import "core:os"
import text_core "packages/text/core"
import text_layout "packages/text/layout"

main :: proc() {
	lib: text_core.Library
	if err := text_core.library_init(&lib); err != .None {
		fmt.eprintfln("library_init failed: %v", err)
		os.exit(1)
	}
	defer text_core.library_destroy(&lib)

	face, ferr := text_core.face_load(&lib, "packages/text/core/tests/fonts/NotoSans-Regular.ttf")
	if ferr != .None {
		fmt.eprintfln("face_load failed: %v", ferr)
		os.exit(1)
	}

	lay: text_layout.Layout
	if err := text_layout.layout_init(&lay); err != .None {
		fmt.eprintfln("layout_init failed: %v", err)
		os.exit(1)
	}
	defer text_layout.layout_destroy(&lay)

	text := "Hello, world! Zero-allocation paragraph wrapping in Odin."
	style := text_core.Style{face = face, size_px = 16}
	spans := [?]text_layout.Span{{start = 0, end = len(text), style = style}}

	if err := text_layout.layout_paragraph(&lay, &lib, text, spans[:], {max_width = 200}); err != .None {
		fmt.eprintfln("layout_paragraph failed: %v", err)
		os.exit(1)
	}

	lines := text_layout.layout_lines(&lay)
	fmt.printfln("Laid out %d lines (%.1f x %.1f px)", len(lines), lay.width, lay.height)

	hit := text_layout.layout_hit_test(&lay, 40, 8)
	fmt.printfln("Hit at (40, 8) -> line=%d byte=%d trailing=%v", hit.line_index, hit.byte_offset, hit.trailing)

	if len(lines) > 0 && len(lines[0].glyphs) > 0 {
		bmp, rerr := text_core.glyph_raster(&lib, lines[0].glyphs[0].glyph, style)
		if rerr == .None {
			fmt.printfln("First glyph bitmap: %dx%d format=%v", bmp.width, bmp.height, bmp.format)
		}
	}
}
```

See [API.md](API.md) for the complete symbol reference across all five packages, and [examples/paragraph_demo/main.odin](examples/paragraph_demo/main.odin) for a runnable multi-span, bidi, OpenType feature, selection, and rasterization demo.

## Testing & Verification

```sh
make test-text               # run all 5 package test suites (segment, bidi, linebreak, core, layout)
make bench-text-core         # zero-alloc and latency benchmarks for core
make conformance-text-core   # unicode-org/text-rendering-tests conformance runner
```
