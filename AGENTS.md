# Agents and `term`

Shells in term are sessions you can drive with `term session …`. The agent guide
is the bundled skill — read it instead of guessing:

```bash
term skill show          # how to run commands, send and take requests, wait, observe
term session --help      # every verb; term session <verb> --help for its flags
term session whoami      # your own session id ($TERM_SESSION_ID)
```

`term session` is not Luvus: do not use the luvus CLI or skill for term sessions.

## Testing a build of term without touching the user's Term

The user's own Term runs while you work. Give a test build its own session dir:

```bash
export TERM_SESSION_DIR=/tmp/term-sbx-$$     # short: the socket paths must fit 104 bytes
./bin/term session new -- <prog>             # a core of its own starts in that dir
./bin/term session kill <id>                 # end what you started, one id at a time
```

The sandbox core exits by itself about 3 s after its last session ends; nothing else
needs cleaning up. Run `make test-app` and other suites with `TMPDIR=<scratch dir>`.

## UI & Chrome Architecture (Two-Pass Immediate Scene + RectCut)

- **`packages/ui/` (Hulu)**: Pure `contextless` RectCut layout (`box.odin`), damped springs (`spring.odin`), Catppuccin Mocha design tokens (`theme.odin`), fixed-size Z-ordered `Ui_Scene` (`scene.odin`, zero steady-state allocations), structural/containment verifier (`verify.odin`), `draw_list/` (`Ui_Draw_List` + FNV-1a hash), `splits/` (binary split tree), and `components/` (standalone Web-style UI Component Library: `atoms`, `pill_banner`, `search_bar`, `scroll_divider`, `tab_bar`, `dialog`, `command_palette`).
- **`packages/composer/` (Hilir)**: Retained multi-layer GPU texture pool (`layer/`, `blit/`, `pipeline/`), `frame_tick` (`frame/`), `Frame_Scheduler` (`scheduler/`), `transition/`, and `chrome_gpu/` (WGPU batch/SDF/surface rasterizer guarded by `draw_list.ui_draw_list_hash`).
- **Strict Rules for Future UI Work**:
  1. `src/app/term/` must **NEVER** import `draw_list` directly (only `chrome_view.odin`, `drop_effect*.odin`, and `*_test.odin` may — enforced by `src/app/term/ui_boundary_test.odin`).
  2. `src/app/term/` must **NEVER** mutate hit/layout rects inside render/emit functions; all hit-testing and cursor routing go through `ui.ui_scene_hit_test(&cv.scene, mx, my)`.
  3. All new widgets go in `packages/ui/components/` as Two-Pass (`resolve` + `emit`) using `ui.box_cut_*` / `ui.box_inset` / `ui.box_center_y`, and must pass `ui.ui_verify_scene`.
