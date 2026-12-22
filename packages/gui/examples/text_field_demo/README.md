# `gui` Text Field Demo

Real SDL3 window demo for `packages/gui` + `packages/gui/widgets.text_field` (Kontrak K3): real IME (`SDL_StartTextInput` / `SDL_StopTextInput` / `SDL_SetTextInputArea`), real system clipboard, real caret blink, HiDPI text through `packages/text/core` (FreeType + HarfBuzz shaping, OS font fallback, color emoji) drawn from an SDL_Renderer glyph atlas, and an `F1` grapheme-boundary tick overlay.

It needs the system fonts: the base face (macOS: `/System/Library/Fonts/SFNS.ttf`, the system UI font) has no CJK, Arabic or emoji glyphs, so `fallback_system` asks the OS (CoreText on macOS, Fontconfig on Linux) for a face per grapheme. Graphemes no installed font covers are drawn as the base face's `.notdef` box and counted on the status line (`missing graphemes`), never dropped silently.

## Build & Run

Inside the Nix dev shell (`nix develop`):

```sh
make run-text-field-demo
```

Options (when running `./bin/gui_text_field_demo` directly):

- `--font <path>`: the base face (TrueType/OpenType/TTC face 0; default on macOS: `/System/Library/Fonts/SFNS.ttf`; required on other OSes). OS fallback still applies after it.
- `--blink <ms>`: caret blink half-period in milliseconds (`0` disables blinking; default `600`).
- `--log-events`: print every key, text input, preedit and window-focus event to stderr with the SDL text-input state, plus the field contents whenever they change and every gui error. Use it when an input method (emoji picker, IME) seems to drop text: the log shows where the text stops.
- `--smoke`: hidden-window scripted SDL event test (`make test-gui-examples`). Verifies SDL event wiring, clipboard, `max_len`, `SDL_StartTextInput`/`StopTextInput`, and a typed line mixing Latin, 日本語, Arabic letters and 13 emoji sequences (caret count = graphemes + 1, no missing graphemes on macOS, color glyphs uploaded, Backspace removes a whole flag and a whole ZWJ family); does **not** prove real OS IME works or that the text looks right.

## Text: measure, carets, draw

`font.odin` shapes every string with one `text_core.shape_line` call (base face + fallback chain, logical font size). `font_measure_text` returns that line's width, `font_text_carets` returns its carets (one per UAX #29 grapheme boundary), and `font_draw_text` draws its glyphs, so carets and drawn glyphs come from the same shaping. Lines are laid out left to right (text/core has no bidi yet): Arabic letters are joined, but a right-to-left word is not reordered.

Glyphs are rasterized at `font_size * density` into two atlas textures: Gray8 coverage tinted by the text colour (`SDL_BLENDMODE_BLEND`), and premultiplied BGRA color glyphs (`SDL_BLENDMODE_BLEND_PREMULTIPLIED`), scaled by `Bitmap.scale` for fixed-strike emoji fonts.

## Manual Test Checklist

Run `make run-text-field-demo` and verify by hand:

- **Japanese IME**: switch to Japanese Romaji input, type `nihon` -> convert to `にほん` -> `日本`, check underlined preedit, candidate window position near the caret (`SDL_SetTextInputArea`), and commit.
- **Press-and-hold accent (macOS)**: hold `e`, select `é`, verify committed character and caret position.
- **Dead key**: press `⌥E` then `E` -> `é`.
- **Emoji picker**: `⌃⌘Space`, insert emoji in color (not empty boxes), including a skin tone (👍🏽), a ZWJ family (👨‍👩‍👧‍👦), a keycap (1️⃣) and a flag (🇮🇩 🇯🇵); verify each shows as one glyph, and that arrow keys and Backspace treat it as one cluster (press `F1` to inspect ticks).
- **CJK**: type or paste `日本語 中文 한국어`; verify glyphs (no boxes), carets between characters, and the same baseline as Latin text.
- **Arabic shaping**: paste `العربية`; verify the letters are joined (contextual forms, not isolated letters). Order is left to right for now (no bidi).
- **Missing glyphs**: paste a private-use code point (e.g. U+10FFFD); verify a box is drawn and the status line shows `missing graphemes: 1` in red.
- **Copy/paste with another app**: copy from Field 1 (`⌘C`) and paste into another app; copy CJK/UTF-8 text from another app and paste into Field 1 (`⌘V`).
- **Word moves & deletes**: `⌥←` / `⌥→`, `⇧⌥←` / `⇧⌥→`, `⌥⌫`, `⌘←` / `⌘→`.
- **Mouse selection**: single click to place caret, double-click to select word, triple-click to select all, click-drag to select range.
- **Undo / redo**: type a word, `⌘Z` undoes the coalesced word, `⇧⌘Z` redoes; Tab away and back, type again, verify undo history is preserved across focus loss.
- **`max_len` rejection**: Tab to Field 2 (10-byte limit), type or paste >10 UTF-8 bytes (e.g. 4 kanji = 12 bytes), verify the field stays unchanged and the status bar shows the `max_len` error.
- **Blink setting 0**: run `./bin/gui_text_field_demo --blink 0`, verify the caret stays steady without blinking.
- **HiDPI**: move the window between Retina (2x) and non-Retina (1x) displays if available, verify sharp text and aligned `F1` grapheme ticks (Density readout updates).
