package term

import "core:fmt"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import sess_feat "../../features/session"

quit_dialog_props :: proc(
	d: ^Quit_Dialog_State,
	cands: []Quit_Candidate,
	layout: ^Layout_State,
	rows_buf: ^[comp.MAX_LIST_DIALOG_ROWS]comp.List_Dialog_Row,
	btns_buf: ^[len(Quit_Button)]comp.List_Dialog_Button,
	hints_buf: ^[2][2]string,
	title := "Quit Term?",
	action := "Quit",
	kind := End_Kind.Quit,
) -> (props: comp.List_Dialog_Props, ok: bool) {
	if d == nil || layout == nil || rows_buf == nil || btns_buf == nil || hints_buf == nil || !modal_anim_shown(d.anim) {
		return {}, false
	}
	n := len(cands)
	rows := min(n, min(QUIT_VISIBLE_ROWS, comp.MAX_LIST_DIALOG_ROWS))
	first := clamp(d.selected - rows + 1, 0, max(0, n - rows))

	for k in 0..<rows {
		i := first + k
		c := &cands[i]
		row_title := sess_feat.registry_text(&c.title)
		rows_buf[k] = comp.List_Dialog_Row{
			index       = i,
			title       = row_title if len(row_title) > 0 else "program",
			detail      = sess_feat.registry_text(&c.detail),
			badge       = "Keep running" if c.keep else "Kill",
			badge_color = ui.COLOR_CHROME_SUCCESS if c.keep else ui.COLOR_CHROME_DANGER,
			selected    = (i == d.selected),
			hovered     = (i == d.hover),
		}
	}

	for b in Quit_Button {
		look: comp.Button_Kind = .Primary if b == .Quit else (.Danger if b == .Kill_All else .Normal)
		btns_buf[b] = comp.List_Dialog_Button{
			label = action if b == .Quit else QUIT_BUTTON_LABELS[b],
			kind  = look,
		}
	}
	buttons, hints := btns_buf[:], hints_buf[:]

	sub := "1 program is still running." if n == 1 else fmt.tprintf("%d programs are still running.", n)
	sub = fmt.tprintf("%s Kept ones continue in Background Sessions.", sub)
	hints_buf^ = {{"space", "Toggle"}, {"esc", "Cancel"}}
	if kind == .Kill_Session {
		btns_buf[Quit_Button.Kill_All].label = action
		buttons = btns_buf[:int(Quit_Button.Kill_All) + 1]
		sub = "It runs without a tab. Killing it ends its program."
		hints_buf[0] = {"esc", "Cancel"}
		hints = hints_buf[:1]
	}

	return comp.List_Dialog_Props{
		screen_w = layout.screen_w,
		screen_h = layout.screen_h,
		scale    = max(1.0, layout.metrics.scale),
		anim     = d.anim,
		title    = title,
		subtitle = sub,
		rows     = rows_buf[:rows],
		buttons  = buttons,
		hints    = hints,
		measure  = metrics_text_measure(&layout.metrics),
	}, true
}
