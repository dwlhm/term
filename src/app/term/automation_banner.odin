package term

// The banner on a pane a program holds a lease on: who drives it and how
// to take it back. It turns into a warning for a few seconds after a person
// types there (the input is held, not delivered), and into an invitation when
// the automation hands the session over (it waits for the person to type).

import "core:fmt"
import "core:time"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

AUTOMATION_HELD_NOTICE :: 3 * time.Second

// Automation_Notice: a moment's message on one pane (the session is only
// compared, never read through): its input is held, or a takeover found no
// automation to take the session back from.
Automation_Notice_Kind :: enum u8 { Held, None }

Automation_Notice :: struct {
	session: ^sess_feat.Terminal_Session,
	until:   time.Tick,
	kind:    Automation_Notice_Kind,
}

// app_automation_note_input: a person typed or clicked into sess; when an
// automation holds it, the banner says that the input is held.
app_automation_note_input :: proc(app: ^Term_App, sess: ^sess_feat.Terminal_Session) {
	owner, pass := sess_feat.session_controller(sess)
	if len(owner) == 0 || pass do return
	app.automation_notice = {sess, time.tick_add(time.tick_now(), AUTOMATION_HELD_NOTICE), .Held}
}

// automation_notice_active: the notice shows for sess now.
automation_notice_active :: proc(n: Automation_Notice, sess: ^sess_feat.Terminal_Session) -> bool {
	return sess != nil && n.session == sess && time.tick_diff(time.tick_now(), n.until) > 0
}

// automation_banner_props builds Notice_Banner_Props for a pane's banner.
automation_banner_props :: proc(
	layout: ^Layout_State,
	pane: ^mux_feat.Pane_Entry,
	notice: Maybe(Automation_Notice_Kind),
	takeover_shortcut: string = "",
) -> (props: comp.Notice_Banner_Props, ok: bool) {
	if layout == nil || pane == nil || pane.session == nil do return {}, false
	owner, pass := sess_feat.session_controller(pane.session)
	kind, noticed := notice.?
	if len(owner) == 0 && !(noticed && kind == .None) do return {}, false
	held := noticed && kind == .Held
	text: string
	dot := ui.COLOR_CHROME_ACCENT
	switch {
	case len(owner) == 0:
		text, dot = "No automation drives a pane here", ui.COLOR_CHROME_TEXT_FAINT
	case pass:
		text, dot = fmt.tprintf("%s waits for you: type here", owner), ui.COLOR_CHROME_SUCCESS
	case held:
		dot = ui.COLOR_CHROME_WARNING
		if len(takeover_shortcut) > 0 {
			text = fmt.tprintf("%s holds this session: your input is held · %s take over", owner, takeover_shortcut)
		} else {
			text = fmt.tprintf("%s holds this session: your input is held", owner)
		}
	case:
		if len(takeover_shortcut) > 0 {
			text = fmt.tprintf("%s drives this session · %s take over", owner, takeover_shortcut)
		} else {
			text = fmt.tprintf("%s drives this session", owner)
		}
	}
	return comp.Notice_Banner_Props{
		pane_box     = ui.box_from_rect(pane.rect),
		text         = text,
		dot_color    = dot,
		highlight_bg = pass || held,
		scale        = layout.metrics.scale,
		alpha        = 1.0,
		measure      = metrics_text_measure(&layout.metrics),
	}, true
}
