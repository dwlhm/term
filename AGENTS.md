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

## UI & Chrome Architecture (Two-Pass Immediate Scene + RectCut)

- **`packages/ui/` (Hulu)**: Pure `contextless` RectCut layout (`box.odin`), damped springs (`spring.odin`), Catppuccin Mocha design tokens (`theme.odin`), fixed-size Z-ordered `Ui_Scene` (`scene.odin`, zero steady-state allocations), structural/containment verifier (`verify.odin`), `draw_list/` (`Ui_Draw_List` + FNV-1a hash), `splits/` (binary split tree), and `components/` (standalone Web-style UI Component Library: `atoms`, `pill_banner`, `search_bar`, `scroll_divider`, `identity_pill`, `dialog`, `command_palette`).
- **`packages/composer/` (Hilir)**: Retained multi-layer GPU texture pool (`layer/`, `blit/`, `pipeline/`), `frame_tick` (`frame/`), `Frame_Scheduler` (`scheduler/`), `transition/`, `cmd/` (chrome batch/SDF/surface rasterizer guarded by `draw_list.ui_draw_list_hash`), `backend/` (the GPU interface: procs bound at init) and `backend/wgpu/` (its only driver; the only place in composer that may import `vendor:`). Composer imports nothing from `src/` except the glyph atlas in `cmd/` and `bench/`, and shaders sit next to the code that loads them (enforced by `src/tests/layer_boundary_test.odin` and `packages/composer/tests/imports_test.odin`).
- **Strict Rules for Future UI Work**:
  1. `src/app/term/` must **NEVER** import `draw_list` directly (only `chrome_view.odin`, `drop_effect*.odin`, and `*_test.odin` may — enforced by `src/app/term/ui_boundary_test.odin`).
  2. `src/app/term/` must **NEVER** mutate hit/layout rects inside render/emit functions; all hit-testing and cursor routing go through `ui.ui_scene_hit_test(&cv.scene, mx, my)`.
  3. All new widgets go in `packages/ui/components/` as Two-Pass (`resolve` + `emit`) using `ui.box_cut_*` / `ui.box_inset` / `ui.box_center_y`, and must pass `ui.ui_verify_scene`.
