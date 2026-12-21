# `gui` Text Field Demo

Real SDL3 window demo for `packages/gui` + `packages/gui/widgets.text_field` (Kontrak K3): real IME (`SDL_StartTextInput` / `SDL_StopTextInput` / `SDL_SetTextInputArea`), real system clipboard, real caret blink, HiDPI `stb_truetype` glyph atlas, and an `F1` grapheme-boundary tick overlay.

## Build & Run

Inside the Nix dev shell (`nix develop`):

```sh
make run-text-field-demo
```

Options (when running `./bin/gui_text_field_demo` directly):

- `--font <path>`: override the TrueType/TTC font (default on macOS: `/System/Library/Fonts/Hiragino Sans GB.ttc`).
- `--blink <ms>`: caret blink half-period in milliseconds (`0` disables blinking; default `600`).
- `--smoke`: hidden-window scripted SDL event test (`make test-gui-examples`). Verifies SDL event wiring, clipboard, `max_len`, and `SDL_StartTextInput`/`StopTextInput`; does **not** prove real OS IME works.

## `text_carets` Implementation

`font.odin` implements a precise per-grapheme `gui.Text_Carets_Proc` (`font_text_carets`) using `packages/text/segment` (UAX #29) and `vendor:stb/truetype` glyph advances plus inter-grapheme kerning (`GetGlyphKernAdvance`), matching `font_measure_text` and `font_draw_text` exactly.

## Manual Test Checklist

Run `make run-text-field-demo` and verify by hand:

- **Japanese IME**: switch to Japanese Romaji input, type `nihon` -> convert to `にほん` -> `日本`, check underlined preedit, candidate window position near the caret (`SDL_SetTextInputArea`), and commit.
- **Press-and-hold accent (macOS)**: hold `e`, select `é`, verify committed character and caret position.
- **Dead key**: press `⌥E` then `E` -> `é`.
- **Emoji picker**: `⌃⌘Space`, insert an emoji, verify grapheme movement and deletion treat it as one cluster (press `F1` to inspect ticks).
- **Copy/paste with another app**: copy from Field 1 (`⌘C`) and paste into another app; copy CJK/UTF-8 text from another app and paste into Field 1 (`⌘V`).
- **Word moves & deletes**: `⌥←` / `⌥→`, `⇧⌥←` / `⇧⌥→`, `⌥⌫`, `⌘←` / `⌘→`.
- **Mouse selection**: single click to place caret, double-click to select word, triple-click to select all, click-drag to select range.
- **Undo / redo**: type a word, `⌘Z` undoes the coalesced word, `⇧⌘Z` redoes; Tab away and back, type again, verify undo history is preserved across focus loss.
- **`max_len` rejection**: Tab to Field 2 (10-byte limit), type or paste >10 UTF-8 bytes (e.g. 4 kanji = 12 bytes), verify the field stays unchanged and the status bar shows the `max_len` error.
- **Blink setting 0**: run `./bin/gui_text_field_demo --blink 0`, verify the caret stays steady without blinking.
- **HiDPI**: move the window between Retina (2x) and non-Retina (1x) displays if available, verify sharp text and aligned `F1` grapheme ticks (Density readout updates).
