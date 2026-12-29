package term

// The banner on a pane a program holds a lease on: who drives it and how
// to take it back. It turns into a warning for a few seconds after a person
// types there (the input is held, not delivered), and into an invitation when
// the automation hands the session over (it waits for the person to type).

import "core:fmt"
import "core:time"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

AUTOMATION_HELD_NOTICE :: 3 * time.Second

@(private = "file")
BANNER_DOT_ACCENT :: gui.Color(0x89B4FAFF) // Catppuccin Mocha blue
@(private = "file")
BANNER_DOT_SUCCESS :: gui.Color(0xA6E3A1FF) // green
@(private = "file")
BANNER_DOT_WARNING :: gui.Color(0xF9E2AFFF) // yellow
@(private = "file")
BANNER_DOT_FAINT :: gui.Color(0x6C7086FF) // overlay0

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

// automation_banner_props builds gui_widgets.Banner_Props for a pane's banner (logical pixels).
automation_banner_props :: proc(
	pane: ^mux_feat.Pane_Entry,
	notice: Maybe(Automation_Notice_Kind),
	density: f32,
	text_buf: ^[192]u8,
	takeover_shortcut: string = "",
	corner := gui_widgets.Corner.Top_Right,
) -> (props: gui_widgets.Banner_Props, ok: bool) {
	if pane == nil || pane.session == nil || text_buf == nil do return {}, false
	owner, pass := sess_feat.session_controller(pane.session)
	kind, noticed := notice.?
	if len(owner) == 0 && !(noticed && kind == .None) do return {}, false
	held := noticed && kind == .Held
	p := term_palette()
	text: string
	dot := term_color(p.accent)
	switch {
	case len(owner) == 0:
		text, dot = "No program is controlling this pane", term_color(p.text_faint)
	case pass:
		text, dot = fmt.bprintf(text_buf[:], "%s waits for you: type here", owner), term_color(p.success)
	case held:
		dot = term_color(p.warning)
		if len(takeover_shortcut) > 0 {
			text = fmt.bprintf(text_buf[:], "%s holds this session: your input is held · %s take over", owner, takeover_shortcut)
		} else {
			text = fmt.bprintf(text_buf[:], "%s holds this session: your input is held", owner)
		}
	case:
		if len(takeover_shortcut) > 0 {
			text = fmt.bprintf(text_buf[:], "%s drives this session · %s take over", owner, takeover_shortcut)
		} else {
			text = fmt.bprintf(text_buf[:], "%s drives this session", owner)
		}
	}
	inv := 1.0 / max(f32(1.0), density)
	return gui_widgets.Banner_Props{
		bounds    = {pane.rect[0] * inv, pane.rect[1] * inv, pane.rect[2] * inv, pane.rect[3] * inv},
		corner    = corner,
		text      = text,
		dot_color = dot,
		highlight = pass || held,
		clickable = len(owner) > 0 && !pass,
		opacity   = 1.0,
		theme     = term_banner_theme(p),
	}, true
}
