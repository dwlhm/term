package term

// Quit dialog state + input: one row per running program with a Keep running /
// Kill choice, and buttons Kill all · Keep all running · Quit.
// ↑↓ select · space toggles · ↵ quits · esc cancels.
// Killing a background session shows its row and one Kill button (Kill_All).

import "vendor:sdl3"
import ui "../../../packages/ui"

Quit_Button :: enum u8 { Kill_All, Keep_All, Quit }

QUIT_BUTTON_LABELS := [Quit_Button]string{.Kill_All = "Kill all", .Keep_All = "Keep all running", .Quit = "Quit"}
QUIT_VISIBLE_ROWS :: 7

Quit_Dialog_State :: struct {
	anim:     Modal_Anim,
	selected: int,
	hover:    int, // -1: none
}

quit_dialog_open :: proc(d: ^Quit_Dialog_State) {
	d^ = {hover = -1}
	modal_anim_open(&d.anim)
}

quit_dialog_close :: proc(d: ^Quit_Dialog_State) { modal_anim_close(&d.anim) }

quit_dialog_update :: proc(d: ^Quit_Dialog_State, dt: f32) -> (animating: bool) { return modal_anim_update(&d.anim, dt) }

// quit_dialog_handle_key: true when the dialog consumed the key (it is modal).
quit_dialog_handle_key :: proc(app: ^Term_App, key: sdl3.Keycode) -> bool {
	d := &app.quit.dialog
	if !d.anim.visible do return false
	cands := app_quit_candidates(app)
	switch key {
	case sdl3.K_ESCAPE:
		app_quit_cancel(app)
	case sdl3.K_DOWN, sdl3.K_UP:
		if len(cands) > 0 do d.selected = (d.selected + (1 if key == sdl3.K_DOWN else len(cands) - 1)) % len(cands)
	case sdl3.K_SPACE:
		_toggle_keep(app, d.selected)
	case sdl3.K_RETURN, sdl3.K_KP_ENTER:
		app_quit_finish(app)
	}
	return true
}

quit_dialog_handle_click :: proc(app: ^Term_App, mx, my: f32) -> bool {
	d := &app.quit.dialog
	if !d.anim.visible do return false
	cands := app_quit_candidates(app)
	hit, ok := ui.ui_scene_hit_test(&app.chrome_view.scene, mx, my)
	if ok {
		if hit.kind == .Modal_Row && hit.index >= 0 && hit.index < len(cands) {
			d.selected = hit.index
			_toggle_keep(app, hit.index)
			return true
		}
		if hit.kind == .Modal_Button && hit.index >= 0 && hit.index < len(Quit_Button) {
			_press(app, Quit_Button(hit.index))
			return true
		}
	}
	return true // modal: clicks outside do nothing
}

quit_dialog_handle_motion :: proc(app: ^Term_App, mx, my: f32) -> (changed: bool) {
	d := &app.quit.dialog
	if !d.anim.visible do return false
	hover := -1
	hit, ok := ui.ui_scene_hit_test(&app.chrome_view.scene, mx, my)
	if ok && hit.kind == .Modal_Row {
		hover = hit.index
	}
	changed = hover != d.hover
	d.hover = hover
	return
}

// _toggle_keep: a background session is already kept, so killing one offers no choice.
@(private = "file")
_toggle_keep :: proc(app: ^Term_App, index: int) {
	cands := app_quit_candidates(app)
	if app.quit.kind == .Kill_Session || index < 0 || index >= len(cands) do return
	cands[index].keep = !cands[index].keep
}

@(private = "file")
_press :: proc(app: ^Term_App, b: Quit_Button) {
	switch b {
	case .Kill_All, .Keep_All:
		for &c in app_quit_candidates(app) do c.keep = b == .Keep_All
		app_quit_finish(app)
	case .Quit:
		app_quit_finish(app)
	}
}
