package term

// Parity between the window and the CLIs (docs/internal/CLI_SURFACE.md): every
// GUI action, command center outcome and Overview card has a CLI form, or a
// reason it lives in the window only. A new one without a row fails here.

import "core:strings"
import "core:testing"
import ctrl_feat "../../features/control"

@(private = "file")
Parity :: struct {
	cli:    string, // the command, with <s> for a session and <t> for a tab
	direct: string, // why it stays in the window ("" when cli is set)
}

@(private = "file")
DIRECT_INTERACTION :: "direct interaction in the window"

@(private = "file")
ACTION_PARITY := #partial [Action_Id]Parity{
	.None                  = {direct = "no action"},
	.Tab_New               = {cli = "term tab new"},
	.Tab_Close             = {cli = "term tab <t> close"},
	.Tab_Detach            = {cli = "term <s> detach"},
	.Tab_Select_1          = {cli = "term tab <t> select"},
	.Tab_Select_2          = {cli = "term tab <t> select"},
	.Tab_Select_3          = {cli = "term tab <t> select"},
	.Tab_Select_4          = {cli = "term tab <t> select"},
	.Tab_Select_5          = {cli = "term tab <t> select"},
	.Tab_Select_6          = {cli = "term tab <t> select"},
	.Tab_Select_7          = {cli = "term tab <t> select"},
	.Tab_Select_8          = {cli = "term tab <t> select"},
	.Tab_Select_9          = {cli = "term tab <t> select"},
	.Tab_Next              = {direct = "next/previous tab is relative to what the person sees (CS1)"},
	.Tab_Prev              = {direct = "next/previous tab is relative to what the person sees (CS1)"},
	.Pane_Split_Right      = {cli = "term <s> split --dir h"},
	.Pane_Split_Down       = {cli = "term <s> split --dir v"},
	.Pane_Close            = {cli = "term <s> close"},
	.Pane_Focus_Next       = {cli = "term <s> focus"},
	.Pane_Focus_Prev       = {cli = "term <s> focus"},
	.Pane_Toggle_Zoom      = {cli = "term <s> zoom"},
	.App_Reload_Config     = {cli = "term app reload"},
	.Settings_Toggle       = {direct = DIRECT_INTERACTION},
	.Automation_Takeover   = {direct = "a person taking a session back from automation (CS1)"},
	.Toggle_Fullscreen     = {direct = "kept in the window (GC1)"},
	.Theme_Toggle_Mode     = {direct = DIRECT_INTERACTION},
	.Theme_Use_System      = {direct = DIRECT_INTERACTION},
	.App_Quit              = {direct = "kept in the window (GC1)"},
	.Command_Center_Toggle = {direct = DIRECT_INTERACTION},
	.Search_Toggle         = {direct = DIRECT_INTERACTION},
	.Sessions_Toggle       = {direct = DIRECT_INTERACTION},
	.Tab_Overview_Toggle   = {direct = DIRECT_INTERACTION},
	.Tab_List_Toggle       = {direct = DIRECT_INTERACTION},
	.Overview_Actions      = {direct = DIRECT_INTERACTION},
	.Scroll_Page_Up        = {direct = DIRECT_INTERACTION},
	.Scroll_Page_Down      = {direct = DIRECT_INTERACTION},
	.Scroll_Line_Up        = {direct = DIRECT_INTERACTION},
	.Scroll_Line_Down      = {direct = DIRECT_INTERACTION},
	.Scroll_To_Top         = {direct = DIRECT_INTERACTION},
	.Scroll_To_Bottom      = {direct = DIRECT_INTERACTION},
	.Scroll_Clear          = {direct = DIRECT_INTERACTION},
	.Clipboard_Copy        = {direct = DIRECT_INTERACTION},
	.Clipboard_Paste       = {direct = DIRECT_INTERACTION},
	.Select_All            = {direct = DIRECT_INTERACTION},
	.Select_Left           = {direct = DIRECT_INTERACTION},
	.Select_Right          = {direct = DIRECT_INTERACTION},
	.Select_Up             = {direct = DIRECT_INTERACTION},
	.Select_Down           = {direct = DIRECT_INTERACTION},
	.Select_Word_Left      = {direct = DIRECT_INTERACTION},
	.Select_Word_Right     = {direct = DIRECT_INTERACTION},
	.Select_Line_Start     = {direct = DIRECT_INTERACTION},
	.Select_Line_End       = {direct = DIRECT_INTERACTION},
	.Font_Zoom_In          = {direct = DIRECT_INTERACTION},
	.Font_Zoom_Out         = {direct = DIRECT_INTERACTION},
	.Font_Zoom_Reset       = {direct = DIRECT_INTERACTION},
}

@(private = "file")
OUTCOME_PARITY := #partial [Command_Center_Outcome]Parity{
	.None       = {direct = "no outcome"},
	.Run_Action = {direct = "runs an action: that action's row holds"},
}

@(private = "file")
NO_SUCH_BUTTON :: "the card has no close button"

// What opening a card of the Overview does, and what its close button does.
@(private = "file")
OVERVIEW_OPEN_PARITY := #partial [Overview_Target_Kind]Parity{
	.None       = {direct = "no card"},
	.Group      = {direct = DIRECT_INTERACTION},
	.Tab        = {cli = "term tab <t> select"},
	.Popup      = {direct = DIRECT_INTERACTION},
	.Session    = {direct = "a peek is direct interaction; its Open in Tab is term <s> attach"},
	.Background = {direct = DIRECT_INTERACTION},
	.New_Tab    = {cli = "term tab new"},
	.New_Group  = {cli = "term group new"},
}
@(private = "file")
OVERVIEW_CLOSE_PARITY := #partial [Overview_Target_Kind]Parity{
	.None       = {direct = NO_SUCH_BUTTON},
	.Group      = {cli = "term group <g> close"},
	.Tab        = {cli = "term tab <t> close"},
	.Popup      = {cli = "term popup close <s>"},
	.Session    = {cli = "termctl <s> kill"},
	.Background = {direct = NO_SUCH_BUTTON},
	.New_Tab    = {direct = NO_SUCH_BUTTON},
	.New_Group  = {direct = NO_SUCH_BUTTON},
}

@(test)
test_every_gui_action_has_a_cli_form_or_a_reason :: proc(t: ^testing.T) {
	for p, a in ACTION_PARITY do _check_row(t, p, a)
	for p, o in OUTCOME_PARITY do _check_row(t, p, o)
	for p, k in OVERVIEW_OPEN_PARITY do _check_row(t, p, k)
	for p, k in OVERVIEW_CLOSE_PARITY do _check_row(t, p, k)
}

// _check_row: exactly one of cli and direct, and a term command the window's
// parser accepts (with a session, tab and group id in place of <s>, <t> and <g>).
@(private = "file")
_check_row :: proc(t: ^testing.T, p: Parity, what: $E) {
	if !testing.expectf(t, (p.cli == "") != (p.direct == ""), "%v: give a CLI form or a reason, not both or neither", what) do return
	if !strings.has_prefix(p.cli, "term ") do return
	line, _ := strings.replace_all(p.cli[len("term "):], "<s>", "7", context.temp_allocator)
	line, _ = strings.replace_all(line, "<t>", "1", context.temp_allocator)
	line, _ = strings.replace_all(line, "<g>", "1", context.temp_allocator)
	if !strings.has_prefix(line, "tab ") && !strings.has_prefix(line, "app ") && !strings.has_prefix(line, "group ") && !strings.has_prefix(line, "view ") && !strings.has_prefix(line, "popup ") {
		line = strings.concatenate({"session ", line}, context.temp_allocator)
	}
	_, err := ctrl_feat.control_parse_request(line)
	testing.expectf(t, err == .None, "%v: %q does not parse (%v)", what, p.cli, err)
}
