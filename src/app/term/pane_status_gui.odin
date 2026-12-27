package term

// What a tiled pane shows of its state (chrome-on-demand 9q): a line along its top edge, which
// never moves, and a status pill the user can drag to another corner.

import "core:fmt"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

Pane_Status_Kind :: enum u8 {
	None,
	Progress, // OSC 9;4 with a percentage
	Running, // OSC 9;4 without one
	Needs_You,
	Failed,
}

Pane_Status :: struct {
	kind:      Pane_Status_Kind,
	percent:   u8, // Progress only: 0..100
	exit_code: int, // Failed only; 0 = not known
}

// Status_Drop is a status pill the user dropped in a corner of its pane.
Status_Drop :: struct {
	pane_id: u32, // 0 = none
	corner:  gui_widgets.Corner,
}

// pane_status is what pane has to say, the most urgent first. Popups say it on their own frame.
pane_status :: proc(pane: ^mux_feat.Pane_Entry) -> (status: Pane_Status) {
	// A status is a session's, so only the pane of its main surface shows it.
	if pane == nil || pane.session == nil || pane.is_floating || pane.surface_id != 0 do return
	sess := pane.session
	facts := app_pane_facts(sess)
	progress := sess.term.progress
	switch {
	case tabs_feat.group_status_of(facts) == .Failed:
		return {kind = .Failed, exit_code = _failed_exit_code(sess, facts)}
	case facts.blocked:
		return {kind = .Needs_You}
	}
	switch progress.state {
	case .None:
	case .Error:           return {kind = .Failed}
	case .Normal, .Paused: return {kind = .Progress, percent = min(progress.value, 100)}
	case .Indeterminate:   return {kind = .Running}
	}
	return
}

@(private = "file")
_failed_exit_code :: proc(sess: ^sess_feat.Terminal_Session, facts: tabs_feat.Pane_Facts) -> int {
	if !facts.alive do return facts.exit_code
	return int(sess.core.finish_code) if sess.core.has && sess.core.has_finish_code else 0
}

// gui_pane_status_build draws status on pane (logical pixels, with rounded corners). Without
// show_pill there is only the line. lift is the height of what is stacked below the pill in its
// corner.
gui_pane_status_build :: proc(
	ui: ^gui.Ui,
	pane: gui.Layout_Rect,
	radius: f32,
	status: Pane_Status,
	corner: gui_widgets.Corner,
	show_pill: bool,
	lift: f32,
	key: u64,
) -> (res: gui_widgets.Corner_Pill_Result) {
	if ui == nil || pane.w <= 0 || pane.h <= 0 do return
	mode := gui_widgets.Panel_Progress_Mode.Determinate
	progress := f32(1)
	props := gui_widgets.Corner_Pill_Props{bounds = pane, corner = corner, lift = lift}
	detail_buf, percent_buf: [32]u8 // the nodes copy the texts
	switch status.kind {
	case .None:
		return
	case .Failed:
		props.mark, props.label, props.color = .Cross, overview_status_text(.Failed), PANE_FAILED
		if status.exit_code != 0 do props.detail = fmt.bprintf(detail_buf[:], "exit %d", status.exit_code)
	case .Needs_You:
		props.mark, props.label, props.color = .Dot, overview_status_text(.Needs_You), overview_status_color(.Needs_You)
	case .Progress:
		progress = f32(status.percent) / 100
		props.label, props.color = fmt.bprintf(percent_buf[:], "%d%%", status.percent), PANE_ACCENT
	case .Running:
		mode = .Indeterminate
		props.label, props.color = overview_status_text(.Running), PANE_ACCENT
	}
	gui_widgets.edge_progress(ui, pane, radius, mode, progress, props.color, key = key)
	if !show_pill do return
	return gui_widgets.corner_pill(ui, props, key = key)
}
