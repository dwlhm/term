# Conformance

Every public or third-party protocol Term implements has a conformance suite
here, derived from its spec. **Conformance first:** before a protocol is
implemented or fixed, its suite exists; the fix then turns cases green.

| Suite | Spec |
|---|---|
| `kitty_graphics_test.odin` | https://sw.kovidgoyal.net/kitty/graphics-protocol/ |
| `input_test.odin` | Kitty keyboard, xterm PC-style keys, xterm mouse (1000–1016), bracketed paste |
| `vt_osc_test.odin` | modes 1047/1048/1049/2026/2027/2048, DECSCUSR, SGR, OSC 7/8/9/9;4/10/11/12/22/52/66/99/133/777/1337, DA/XTVERSION, Sixel |
| `device_query_test.odin` | XTGETTCAP and DECRQSS (xterm ctlseqs; esctest DECRQSSTests): what Term answers, each capability checked against its effect |
| `shell_integration_test.odin` | OSC 133 semantic prompts (https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md) with kitty's extensions (https://sw.kovidgoyal.net/kitty/shell-integration/), OSC 633 (https://code.visualstudio.com/docs/terminal/shell-integration) |
| `colors_test.odin` | the theme OSC 10/11/12 start from, OSC 4/104 palette (xterm ctlseqs, 256colres.h), mode 2031 (https://contour-terminal.org/vt-extensions/color-palette-update-notifications/) |
| `baseline_core_test.odin` | Core baseline rows (BASELINE.md): SGR 0/4/30-49, DECTCEM, BCE, ED in a region, scrollback, alt-screen history, CJK width, DEC Special Graphics/G0-G1, UTF-8 (WHATWG decoder), OSC 0/1, ED 3, RIS, DECSTR, DECSCNM, CPL |
| `baseline_modern_test.odin` | Modern/Unicode baseline rows (BASELINE.md): CNL, SGR 4:4/4:5/48;5, modifyOtherKeys, ?9, ?1004, ?47, ?1007, the scrolled-back view, DSR 5, CSI 18 t, OSC 10/12 set and OSC 110/112 undo, dynamic colours reaching a viewer, overline reaching a viewer, IRM, DECKPAM/DECKPNM keypad, DECALN and ESC intermediates, grapheme widths |
| `bridge/auth/tests/noise_vectors.rs` (Rust, `make test-termbridge`) | Noise_XX_25519_ChaChaPoly_SHA256 (https://noiseprotocol.org/noise.html rev 34) on snow, termbridge's Noise implementation; vectors from cacophony and snow |
| `esctest-expected-failures.txt` | esctest2 (VT100–VT520/xterm), run by `scripts/conformance/esctest.sh` |
| `text-rendering-tests-expected.tsv` | unicode-org/text-rendering-tests (OpenType shaping and outlines) for `packages/text/core`, judged by the suite's own `check.py` via `scripts/conformance/text_rendering_tests.py`; each fail or exclusion names its cause, and a fail whose glyphs match with the viewBox left out carries `viewbox-convention` (a later glyph mismatch in it fails the run) |

The target these suites serve, the Core, Modern and Unicode tiers of a modern
terminal baseline, is mapped feature by feature in [BASELINE.md](BASELINE.md).

## Cases

A case names the clause it checks (`spec`). It either must pass, or carries
`gap`: why Term does not meet the clause yet. The runner fails on both drifts —
a case without a gap that fails (regression), and a gap that passes (remove the
gap). `run = nil` marks a clause the API cannot express yet; it counts as a gap.

Assert only what the spec requires: where it says "may" or "not necessarily",
either behaviour conforms and there is no case.

## Running

```sh
make test-conformance                          # part of make test
make test-conformance CONFORMANCE_VERBOSE=true # also every gap and why
make conformance-esctest                       # esctest2, headless, sandboxed core
make conformance-esctest ARGS=--update         # rewrite the expected failures
make conformance-text-core                     # text-rendering-tests on text/core (fetches the suite once)
make conformance-text-core ARGS=--update       # rewrite pass/fail, keep reasons
```

Each suite prints `passed/total` and its gap count.
