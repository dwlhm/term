package term

// What a tiled pane shows of its state (chrome-on-demand 9a, 9n, 9q): a line along its top edge,
// which never moves, and a status container (pill) the user can drag to another corner. The same
// container carries the pane's status, recent notification, and hover action buttons.

import "core:fmt"
import "core:time"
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

// Pane_Hover_Action_Kind is one of the three hover buttons in the pane's status container (9a/9n).
Pane_Hover_Action_Kind :: enum u8 {
	None,
	Split_Pane,      // Split Pane (+ along longer axis)
	Change_To_Popup, // Change to Popup
	Close,           // Close Pane
}

// Pane_Hover_Action is a hover button click on a tiled pane, drained by the owner.
Pane_Hover_Action :: struct {
	pane_id: u32, // 0 = none
	kind:    Pane_Hover_Action_Kind,
}

// Pane_Notice is the most recent notification emitted by a tiled pane in the active tab (9q).
Pane_Notice :: struct {
	seq:       u32, // 0 = none
	pane_id:   u32, // 0 = ended or dismissed
	until:     time.Duration, // on the gui's clock
	title_buf: [TOAST_TITLE_BYTES]u8,
	title_len: int,
	body_buf:  [TAB_NOTICE_BODY_BYTES]u8,
	body_len:  int,
}

pane_notice_set :: proc(n: ^Pane_Notice, pane_id: u32, title, body: string, now: time.Duration) {
	if n == nil || pane_id == 0 do return
	n.seq = max(n.seq + 1, 1)
	n.pane_id = pane_id
	n.until = now + TAB_NOTICE_TIME
	n.title_len = copy(n.title_buf[:], _cut_utf8(title, len(n.title_buf)))
	n.body_len = copy(n.body_buf[:], _cut_utf8(body, len(n.body_buf)))
}

@(private = "file")
PANE_CLOSE_HOVER_BG :: gui.Color(0xF38BA838) // Catppuccin Mocha red, 0.22
@(private = "file")
PANE_HOVER_HINT_SPLIT :: "Split Pane"
@(private = "file")
PANE_HOVER_HINT_TO_POPUP :: "Change to Popup"
@(private = "file")
PANE_HOVER_HINT_CLOSE :: "Close Pane"

// Critically-damped entrance/exit physics for the hovered pane's action container.
@(private = "file")
HOVER_OPEN_OMEGA :: f32(28.0) // rad/s (~220ms settle)
@(private = "file")
HOVER_CLOSE_OMEGA :: f32(36.0) // rad/s (~170ms exit)
@(private = "file")
HOVER_SLIDE_PX :: f32(6.0) // logical px slide away from the corner edge
@(private = "file")
HOVER_SETTLE_POS :: f32(0.002)
@(private = "file")
HOVER_SETTLE_VEL :: f32(0.01)
@(private = "file")
HOVER_ANIM_FRAME :: 16 * time.Millisecond

// Translucent resting opacities so corner chrome never obscures terminal text when unfocused;
// hovering directly on the pill (or dragging it) springs opacity smoothly to 1.0.
@(private = "file")
PILL_REST_OPACITY_HOVER :: f32(0.58)
@(private = "file")
PILL_REST_OPACITY_STATUS :: f32(0.70)
@(private = "file")
PILL_REST_OPACITY_URGENT :: f32(0.84)

// Pane_Hover_Anim tracks a single hovered tiled pane's action container spring.
// Zero allocations; schedules wake frames only while moving (0 Hz idle).
Pane_Hover_Anim :: struct {
	pane_id:  u32, // pane currently shown or fading out; 0 = idle
	t:        f32, // 0 = hidden, 1 = shown
	vel:      f32,
	last_now: time.Duration,
	has_time: bool,
}

// pane_hover_anim_step advances the critically-damped entrance/exit spring.
pane_hover_anim_step :: proc(a: ^Pane_Hover_Anim, ui: ^gui.Ui, now: time.Duration, hovered_pane: u32) -> (pane_id: u32, t: f32) {
	if a == nil do return hovered_pane, 1 if hovered_pane != 0 else 0
	just_started := false
	if hovered_pane != 0 && hovered_pane != a.pane_id {
		a.pane_id = hovered_pane
		a.t = 0
		a.vel = 0
		a.has_time = false
		just_started = true
	}
	if a.pane_id == 0 do return 0, 0

	target: f32 = 1.0 if hovered_pane == a.pane_id else 0.0
	if target == 0 && a.t <= HOVER_SETTLE_POS && abs(a.vel) <= HOVER_SETTLE_VEL {
		a^ = {}
		return 0, 0
	}

	dt: f32 = 0
	if a.has_time && !just_started && now > a.last_now {
		dt = min(f32(time.duration_seconds(now - a.last_now)), f32(0.05))
	} else if target == 1.0 && a.t == 0 {
		dt = f32(1.0 / 60.0)
	}
	a.last_now = now
	a.has_time = true

	if dt > 0 {
		omega := HOVER_OPEN_OMEGA if target > 0.5 else HOVER_CLOSE_OMEGA
		a.t, a.vel = gui.spring_step(a.t, a.vel, target, omega, 1.0, dt)
	}

	if abs(a.t - target) <= HOVER_SETTLE_POS && abs(a.vel) <= HOVER_SETTLE_VEL {
		a.t = target
		a.vel = 0
		if target == 0 {
			a^ = {}
			return 0, 0
		}
	} else if ui != nil {
		gui.request_wake(ui, now + HOVER_ANIM_FRAME)
	}
	return a.pane_id, clamp(a.t, f32(0), f32(1))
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

// gui_pane_status_build draws status, notification, and hover buttons on pane (logical pixels,
// with rounded corners). Without show_status there is only the edge line (unless hovered or
// notified); without show_container (e.g. Find bar active) nothing is drawn in the corner.
gui_pane_status_build :: proc(
	ui: ^gui.Ui,
	pane: gui.Layout_Rect,
	radius: f32,
	status: Pane_Status,
	corner: gui_widgets.Corner,
	show_status: bool,
	lift: f32,
	key: u64,
	notice: ^Pane_Notice = nil,
	hovered: bool = false,
	hover_t: f32 = 1,
	can_change_to_popup: bool = false,
	show_container: bool = true,
) -> (res: gui_widgets.Corner_Pill_Result, hover_action: Pane_Hover_Action_Kind, showing_notice: bool) {
	if ui == nil || pane.w <= 0 || pane.h <= 0 do return
	p := term_palette()
	mode := gui_widgets.Panel_Progress_Mode.Determinate
	progress := f32(1)
	edge_color := gui.Color(0)
	props := gui_widgets.Corner_Pill_Props{bounds = pane, corner = corner, lift = lift, grip_hint = "Drag to another corner", theme = term_corner_pill_theme(p)}
	detail_buf, percent_buf: [32]u8 // the nodes copy the texts

	switch status.kind {
	case .None:
	case .Failed:
		edge_color = term_color(p.danger)
		if show_status {
			props.mark, props.label, props.color = .Cross, overview_status_text(.Failed), term_color(p.danger)
			if status.exit_code != 0 do props.detail = fmt.bprintf(detail_buf[:], "exit %d", status.exit_code)
		}
	case .Needs_You:
		edge_color = overview_status_color(.Needs_You)
		if show_status {
			props.mark, props.label, props.color = .Dot, overview_status_text(.Needs_You), edge_color
		}
	case .Progress:
		edge_color = term_color(p.accent)
		progress = f32(status.percent) / 100
		if show_status {
			props.label, props.color = fmt.bprintf(percent_buf[:], "%d%%", status.percent), term_color(p.accent)
		}
	case .Running:
		edge_color = term_color(p.accent)
		mode = .Indeterminate
		if show_status {
			props.label, props.color = overview_status_text(.Running), term_color(p.accent)
		}
	}
	if status.kind != .None {
		gui_widgets.edge_progress(ui, pane, radius, mode, progress, edge_color, key = key)
	}
	if !show_container do return

	// A pane notification shares the same corner, yielding only to Failed / Needs_You.
	if notice != nil && status.kind != .Failed && status.kind != .Needs_You {
		title := string(notice.title_buf[:notice.title_len])
		body := string(notice.body_buf[:notice.body_len])
		if len(title) > 0 || len(body) > 0 {
			props.mark = .Icon
			props.icon = TAB_NOTICE_ICON
			props.color = term_color(p.accent)
			if len(title) > 0 {
				props.label = title
				props.detail = body
			} else {
				props.label = body
				props.detail = ""
			}
			showing_notice = true
		}
	}

	actions_buf: [3]gui_widgets.Corner_Pill_Action
	kinds_buf: [3]Pane_Hover_Action_Kind
	action_count := 0
	if hovered {
		actions_buf[action_count] = {kind = .Plus, hint = PANE_HOVER_HINT_SPLIT}
		kinds_buf[action_count] = .Split_Pane
		action_count += 1
		if can_change_to_popup {
			actions_buf[action_count] = {kind = .Pop_Out, hint = PANE_HOVER_HINT_TO_POPUP}
			kinds_buf[action_count] = .Change_To_Popup
			action_count += 1
		}
		actions_buf[action_count] = {kind = .Close, hint = PANE_HOVER_HINT_CLOSE, hover_bg = term_color(p.danger_soft), hover_icon = term_color(p.danger)}
		kinds_buf[action_count] = .Close
		action_count += 1
		props.actions = actions_buf[:action_count]
	}

	if len(props.label) == 0 && action_count == 0 do return
	// Translucent when peripheral so terminal content underneath stays legible;
	// springs smoothly to 1.0 when hovering directly on the pill or dragging it.
	if len(props.label) == 0 {
		props.resting_opacity = PILL_REST_OPACITY_HOVER
	} else if status.kind == .Failed || status.kind == .Needs_You {
		props.resting_opacity = PILL_REST_OPACITY_URGENT
	} else {
		props.resting_opacity = PILL_REST_OPACITY_STATUS
	}
	// Animate fade/slide only when the pill is shown purely for hover (keep persistent status/notice crisp).
	if len(props.label) == 0 && hovered && hover_t < 0.999 {
		edge_dir: f32 = 1 if (corner == .Bottom_Left || corner == .Bottom_Right) else -1
		props.opacity = clamp(hover_t, f32(0), f32(1))
		props.enter_offset = {0, (1 - clamp(hover_t, f32(0), f32(1))) * edge_dir * HOVER_SLIDE_PX}
	}
	res = gui_widgets.corner_pill(ui, props, key = key)
	if res.action_clicked && res.action_index >= 0 && res.action_index < action_count {
		hover_action = kinds_buf[res.action_index]
	}
	return
}
