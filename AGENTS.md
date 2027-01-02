# Agents and `term`

Shells in term are sessions you can drive with `termctl …`. The agent guide
is the bundled skill — read it instead of guessing:

```bash
termctl docs agent       # how to run commands, send input, wait, observe
termctl --help           # every verb; termctl <verb> --help for its flags
termctl whoami           # your own session id ($TERM_SESSION_ID)
```

`termctl` is not Luvus: do not use the luvus CLI or skill for term sessions.

## Testing a build of term without touching the user's Term

The user's own Term runs while you work. Give a test build its own session dir:

```bash
export TERM_SESSION_DIR=/tmp/term-sbx-$$     # short: the socket paths must fit 104 bytes
./bin/termctl new -- <prog>                  # a core of its own starts in that dir
./bin/termctl kill <id>                      # end what you started, one id at a time
```

The sandbox core exits by itself about 3 s after its last session ends; nothing else
needs cleaning up. Run `make test-app` and other suites with `TMPDIR=<scratch dir>`.

## Third-party rules come from their original source

Any rule, format or behaviour that a third party defines must come from its
original source or its author. This covers escape sequences, protocols, file
formats, APIs, and other programs' behaviour (ECMA-48, VT510, xterm, kitty,
fish, Neovim, terminfo.dev and so on). Use the specification text, the
author's own documentation, or the reference implementation's source and
tests. Quote the exact clause or line with its URL or path and version, in the
conformance case `spec`, the commit body, or the report.

- Memory, summaries, blog posts and another agent's report are leads, not
  evidence. Check them against the original before you rely on them.
- Other implementations (VTE, foot, Ghostty, …) show how a rule is read in
  practice. They are not the rule, unless their author defines the protocol.
- Could not read the original? Say so and mark the claim unverified; do not
  fill the gap. When originals disagree, or say nothing, write down which
  reading Term follows and why (`tests/conformance/BASELINE.md` "Decisions").

## UI & Chrome Architecture (`packages/gui` + `packages/composer`)

- **`packages/gui/` (Hulu)**: Single immediate-mode UI engine with Taffy flexbox layout, hit-testing, focus/modal routing, text editing (`widgets/text_field.odin`), and generic zero-alloc widgets (`packages/gui/widgets/`: `dialog`, `menu`, `overview`, `banner`, `panel`, `palette`, `widgets`). Outputs flat `[]gui.Cmd` (`Rect`, `Border`, `Shadow`, `Image`, `Text`, `Custom`, `Clip_Push`/`Clip_Pop`) with zero steady-state allocations.
- **`packages/composer/` (Hilir)**: Retained multi-layer GPU texture pool (`layer/`, `blit/`, `pipeline/`), `frame_tick` (`frame/`), `Frame_Scheduler` (`scheduler/`), `transition/`, `cmd/` (`Gui_Renderer` consuming `[]gui.Cmd` directly through 4 typed premultiplied-alpha GPU pipelines: `quad`, `shadow`, `image`, `sprite`), `backend/` (the GPU interface: procs bound at init) and `backend/wgpu/` (its only driver; the only place in composer that may import `vendor:`). Composer imports nothing from `src/`, and shaders sit next to the code that loads them (enforced by `src/tests/layer_boundary_test.odin` and `packages/composer/tests/imports_test.odin`).
- **`packages/splits/` & `src/core/theme/`**: Pure split-tree layout (`packages/splits/`) and Flexoki / ANSI terminal color tokens (`src/core/theme/`; `src/app/term/theme_flexoki_test.odin` fails on a color outside the palette).
- **Strict Rules for Future UI Work**:
  1. All generic reusable widgets go in `packages/gui/widgets/` with zero Term concepts, configurable themes, and zero steady-state heap allocations.
  2. Term-specific UI state, styling, and host wiring live in `src/app/term/` (`gui_host.odin`, `overview*.odin`, `identity_pill_gui.odin`, `search_bar_gui.odin`, `pane_chrome_gui.odin`, `water_pass.odin`).
  3. Never re-introduce `packages/ui`, uber-shaders, or draw-list adapters (enforced by `src/app/term/ui_boundary_test.odin`).
