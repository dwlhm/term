package term

import "core:fmt"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import sess_feat "../../features/session"

@(private = "file")
QUIT_BADGE_KEEP :: gui.Color(0xA6E3A1FF) // Catppuccin Mocha green
@(private = "file")
QUIT_BADGE_KILL :: gui.Color(0xF38BA8FF) // Catppuccin Mocha red

quit_dialog_props :: proc(
	d: ^Quit_Dialog_State,
	cands: []Quit_Candidate,
	rows_buf: ^[APP_QUIT_MAX]gui_widgets.Dialog_Row,
	btns_buf: ^[len(Quit_Button)]gui_widgets.Dialog_Button,
	hints_buf: ^[2]gui_widgets.Dialog_Hint,
	sub_buf: ^[160]u8,
	title := "Quit Term?",
	action := "Quit",
	kind := End_Kind.Quit,
) -> (props: gui_widgets.Dialog_Props, ok: bool) {
	if d == nil || rows_buf == nil || btns_buf == nil || hints_buf == nil || sub_buf == nil || !modal_anim_shown(d.anim) {
		return {}, false
	}
	n := min(len(cands), APP_QUIT_MAX)
	for i in 0 ..< n {
		c := &cands[i]
		row_title := sess_feat.registry_text(&c.title)
		rows_buf[i] = gui_widgets.Dialog_Row{
			title       = row_title if len(row_title) > 0 else "program",
			subtitle    = sess_feat.registry_text(&c.detail),
			badge       = "Keep running" if c.keep else "Kill",
			badge_color = QUIT_BADGE_KEEP if c.keep else QUIT_BADGE_KILL,
			selected    = (i == d.selected),
		}
	}

	for b in Quit_Button {
		look: gui_widgets.Dialog_Button_Kind = .Primary if b == .Quit else (.Danger if b == .Kill_All else .Secondary)
		btns_buf[b] = gui_widgets.Dialog_Button{
			id    = u64(b),
			label = action if b == .Quit else QUIT_BUTTON_LABELS[b],
			kind  = look,
		}
	}
	buttons := btns_buf[:]
	hints_buf^ = {{key = "space", label = "Toggle"}, {key = "esc", label = "Cancel"}}
	hints := hints_buf[:]

	sub: string
	if kind == .Kill_Session {
		btns_buf[Quit_Button.Kill_All].label = action
		buttons = btns_buf[:int(Quit_Button.Kill_All) + 1]
		sub = "It runs without a tab. Killing it ends its program."
		hints_buf[0] = {key = "esc", label = "Cancel"}
		hints = hints_buf[:1]
	} else if n == 1 {
		sub = "1 program is still running. Kept ones continue in Background Sessions."
	} else {
		sub = fmt.bprintf(sub_buf[:], "%d programs are still running. Kept ones continue in Background Sessions.", n)
	}

	return gui_widgets.Dialog_Props{
		title            = title,
		body_text        = sub,
		rows             = rows_buf[:n],
		rows_interactive = kind != .Kill_Session,
		buttons          = buttons,
		hints            = hints,
		opacity          = chrome_modal_ease(d.anim.t),
	}, true
}

gui_quit_dialog_build :: proc(ui: ^gui.Ui, quit: ^App_Quit_State) -> (res: gui_widgets.Dialog_Result, shown: bool) {
	if ui == nil || quit == nil || !modal_anim_shown(quit.dialog.anim) do return {}, false
	rows_buf: [APP_QUIT_MAX]gui_widgets.Dialog_Row
	btns_buf: [len(Quit_Button)]gui_widgets.Dialog_Button
	hints_buf: [2]gui_widgets.Dialog_Hint
	sub_buf: [160]u8
	title, action := end_dialog_words(quit)
	props, ok := quit_dialog_props(&quit.dialog, quit.candidates[:quit.count], &rows_buf, &btns_buf, &hints_buf, &sub_buf, title, action, quit.kind)
	if !ok do return {}, false
	return gui_widgets.dialog(ui, props, key = 1), true
}
