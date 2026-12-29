package term

// Centralized Keyboard Keymap Registry & Action Dispatcher
// Part of Tier 3 Application Shell (src/app/term/*).
// Invariant: Zero side-effect coupling to WGPU or PTY internals.

import "core:fmt"
import "core:strings"
import "vendor:sdl3"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"

Action_Id :: enum {
	None,
	Command_Center_Toggle,
	Search_Toggle,
	Tab_New, Tab_Close, Tab_Detach, Sessions_Toggle,
	Tab_Next, Tab_Prev, Tab_Overview_Toggle, Tab_List_Toggle,
	Tab_Select_1, Tab_Select_2, Tab_Select_3, Tab_Select_4, Tab_Select_5,
	Tab_Select_6, Tab_Select_7, Tab_Select_8, Tab_Select_9,
	Pane_Split_Right, Pane_Split_Down, Pane_Close,
	Pane_Focus_Next, Pane_Focus_Prev, Pane_Toggle_Zoom,
	Scroll_Page_Up, Scroll_Page_Down, Scroll_Line_Up, Scroll_Line_Down,
	Scroll_To_Top, Scroll_To_Bottom, Scroll_Clear,
	Clipboard_Copy, Clipboard_Paste, Select_All,
	Select_Left, Select_Right, Select_Up, Select_Down,
	Select_Word_Left, Select_Word_Right, Select_Line_Start, Select_Line_End,
	Font_Zoom_In, Font_Zoom_Out, Font_Zoom_Reset,
	Toggle_Fullscreen, Theme_Toggle_Mode, Theme_Use_System, App_Quit, App_Reload_Config, Settings_Toggle, Automation_Takeover,
	Overview_Actions,
}

TERM_HOST_PLATFORM :: keymap.Platform.Mac when ODIN_OS == .Darwin else keymap.Platform.Windows when ODIN_OS == .Windows else keymap.Platform.Linux

// Scopes for terminal keymap resolution.
// Focus path: [ROOT, SCOPE_TERMINAL] normally, or
// [ROOT, SCOPE_TERMINAL, SCOPE_TERMINAL_ALT_SCREEN] when the focused pane is
// in alternate screen (e.g. vim), where selection bindings are unbound so
// Shift+arrows resolve Unhandled and stream to the PTY.
SCOPE_TERMINAL            :: keymap.Scope(1)
SCOPE_TERMINAL_ALT_SCREEN :: keymap.Scope(2)

// Action_Category groups the Command Center list; declaration order is display order.
Action_Category :: enum u8 {
	Sessions, Tabs, Panes, Search, Clipboard, Selection, Scroll, View, App,
}

ACTION_CATEGORY_TITLES := [Action_Category]string{
	.Sessions  = "Sessions",
	.Tabs      = "Tabs",
	.Panes     = "Panes",
	.Search    = "Search",
	.Clipboard = "Clipboard",
	.Selection = "Selection",
	.Scroll    = "Scroll",
	.View      = "View",
	.App       = "App",
}

// Action_Metadata is the single source of truth mapping every Action_Id to its
// stable keymap Command name, repeat flag, and Command Center display fields.
// Entries with an empty title (Scroll_Line_Up/Down, Overview_Actions) are
// registered keymap commands not listed in the Command Center.
Action_Metadata :: struct {
	id:          Action_Id,
	name:        string,
	repeat:      bool,
	title:       string,
	description: string,
	category:    Action_Category,
}

ACTION_CATALOG := []Action_Metadata{
	{.Command_Center_Toggle, "app.command_center_toggle", false, "Search",                     "Search commands", .App},
	{.Search_Toggle,         "search.toggle",             false, "Find in Terminal",           "Search the visible grid and scrollback", .Search},
	{.Tab_New,               "tab.new",                   false, "New Tab",                    "Open a new terminal tab", .Tabs},
	{.Tab_Close,             "tab.close",                 false, "Close Tab",                  "Close the active tab", .Tabs},
	{.Tab_Detach,            "tab.detach",                false, "Keep Running in Background", "Close this pane; its program keeps running as a background session", .Sessions},
	{.Sessions_Toggle,       "session.toggle",            false, "Background Sessions",        "Open or kill programs that run without a tab", .Sessions},
	{.Automation_Takeover,   "session.takeover",          false, "Take Back Control",          "Stop another program from typing in this pane", .Sessions},
	{.Tab_Next,              "tab.next",                  true,  "Next Tab",                   "Switch to the next tab", .Tabs},
	{.Tab_Prev,              "tab.prev",                  true,  "Previous Tab",               "Switch to previous tab", .Tabs},
	{.Tab_Overview_Toggle,   "tab.overview_toggle",       false, "Show Overview",              "Show tab groups and tabs as cards", .Tabs},
	{.Tab_List_Toggle,       "tab.list_toggle",           false, "Show All Tabs",              "Show the tabs of every group as cards", .Tabs},
	{.Overview_Actions,      "overview.actions",          false, "",                           "", .Tabs},
	{.Tab_Select_1,          "tab.select_1",             false, "Select Tab 1",               "Switch to tab 1", .Tabs},
	{.Tab_Select_2,          "tab.select_2",              false, "Select Tab 2",               "Switch to tab 2", .Tabs},
	{.Tab_Select_3,          "tab.select_3",              false, "Select Tab 3",               "Switch to tab 3", .Tabs},
	{.Tab_Select_4,          "tab.select_4",              false, "Select Tab 4",               "Switch to tab 4", .Tabs},
	{.Tab_Select_5,          "tab.select_5",              false, "Select Tab 5",               "Switch to tab 5", .Tabs},
	{.Tab_Select_6,          "tab.select_6",              false, "Select Tab 6",               "Switch to tab 6", .Tabs},
	{.Tab_Select_7,          "tab.select_7",              false, "Select Tab 7",               "Switch to tab 7", .Tabs},
	{.Tab_Select_8,          "tab.select_8",              false, "Select Tab 8",               "Switch to tab 8", .Tabs},
	{.Tab_Select_9,          "tab.select_9",              false, "Select Tab 9",               "Switch to tab 9", .Tabs},
	{.Pane_Split_Right,      "pane.split_right",          false, "Split Pane Right",           "Split terminal horizontally", .Panes},
	{.Pane_Split_Down,       "pane.split_down",           false, "Split Pane Down",            "Split terminal vertically", .Panes},
	{.Pane_Close,            "pane.close",                false, "Close Pane",                 "Close active split pane", .Panes},
	{.Pane_Focus_Next,       "pane.focus_next",           true,  "Focus Next Pane",            "Move focus to next pane", .Panes},
	{.Pane_Focus_Prev,       "pane.focus_prev",           true,  "Focus Previous Pane",        "Move focus to previous pane", .Panes},
	{.Pane_Toggle_Zoom,      "pane.toggle_zoom",          false, "Maximize or Restore Pane",   "Show only this pane, or all panes again", .Panes},
	{.Scroll_Page_Up,        "scroll.page_up",            true,  "Scroll Page Up",             "Scroll history page up", .Scroll},
	{.Scroll_Page_Down,      "scroll.page_down",          true,  "Scroll Page Down",           "Scroll history page down", .Scroll},
	{.Scroll_Line_Up,        "scroll.line_up",            true,  "",                           "", .Scroll},
	{.Scroll_Line_Down,      "scroll.line_down",          true,  "",                           "", .Scroll},
	{.Scroll_To_Top,         "scroll.to_top",             false, "Scroll to Top",              "Scroll to top of history", .Scroll},
	{.Scroll_To_Bottom,      "scroll.to_bottom",          false, "Scroll to Bottom",           "Scroll to bottom of history", .Scroll},
	{.Scroll_Clear,          "scroll.clear",              false, "Clear",                      "Erase the screen and the scrollback", .Scroll},
	{.Clipboard_Copy,        "clipboard.copy",            false, "Copy Text",                  "Copy selected text", .Clipboard},
	{.Clipboard_Paste,       "clipboard.paste",           false, "Paste Text",                 "Paste text into terminal", .Clipboard},
	{.Select_All,            "selection.all",             false, "Select All Text",            "Select all terminal text", .Selection},
	{.Select_Left,           "selection.left",            true,  "Select Character Left",      "Expand selection left", .Selection},
	{.Select_Right,          "selection.right",           true,  "Select Character Right",     "Expand selection right", .Selection},
	{.Select_Up,             "selection.up",              true,  "Select Line Up",             "Expand selection up", .Selection},
	{.Select_Down,           "selection.down",            true,  "Select Line Down",           "Expand selection down", .Selection},
	{.Select_Word_Left,      "selection.word_left",       true,  "Select Word Left",           "Expand selection word left", .Selection},
	{.Select_Word_Right,     "selection.word_right",      true,  "Select Word Right",          "Expand selection word right", .Selection},
	{.Select_Line_Start,     "selection.line_start",      false, "Select to Line Start",       "Expand selection to line start", .Selection},
	{.Select_Line_End,       "selection.line_end",        false, "Select to Line End",         "Expand selection to line end", .Selection},
	{.Font_Zoom_In,          "view.font_zoom_in",         true,  "Zoom In Font",               "Increase terminal text size", .View},
	{.Font_Zoom_Out,         "view.font_zoom_out",        true,  "Zoom Out Font",              "Decrease terminal text size", .View},
	{.Font_Zoom_Reset,       "view.font_zoom_reset",      false, "Reset Font Zoom",            "Reset terminal text size", .View},
	{.Toggle_Fullscreen,     "view.toggle_fullscreen",    false, "Toggle Fullscreen",          "Toggle fullscreen mode", .View},
	{.Theme_Toggle_Mode,     "view.theme_toggle",         false, "Toggle Dark / Light Mode",   "Switch between Dark and Light appearance", .View},
	{.Theme_Use_System,      "view.theme_system",         false, "Use System Appearance",      "Follow OS Dark / Light mode automatically", .View},
	{.App_Reload_Config,     "app.reload_config",         false, "Reload Configuration",       "Reload config.json5 from disk", .App},
	{.Settings_Toggle,       "app.settings_toggle",       false, "Settings",                   "Open settings (writes config.json5)", .App},
	{.App_Quit,              "app.quit",                  false, "Quit Term",                  "Quit the app; sessions you keep stay running", .App},
}

action_to_command :: proc "contextless" (act: Action_Id) -> keymap.Command {
	return keymap.Command(act)
}

command_to_action :: proc "contextless" (cmd: keymap.Command) -> (Action_Id, bool) {
	if cmd == keymap.COMMAND_NONE || int(cmd) >= len(Action_Id) {
		return .None, false
	}
	return Action_Id(cmd), true
}

// macOS App layer bindings.
// Matches Term's established Cmd shortcuts; "primary" expands to Super (⌘) on Mac.
// Dead shifted-symbol chords (e.g. Shift+Cmd+Greater) are omitted: SDL3 delivers
// unshifted logical keys (K_PERIOD with Shift).
TERM_KEYS_MAC := []keymap.Binding_Spec{
	// App / window / chrome (ROOT)
	{seq = "shift+primary+p",            command = keymap.Command(Action_Id.Command_Center_Toggle), scope = keymap.ROOT},
	{seq = "primary+f",                  command = keymap.Command(Action_Id.Search_Toggle),         scope = keymap.ROOT},
	{seq = "primary+t",                  command = keymap.Command(Action_Id.Tab_New),               scope = keymap.ROOT},
	{seq = "primary+w",                  command = keymap.Command(Action_Id.Tab_Close),             scope = keymap.ROOT},
	{seq = "alt+primary+b",              command = keymap.Command(Action_Id.Tab_Detach),            scope = keymap.ROOT},
	{seq = "alt+primary+a",              command = keymap.Command(Action_Id.Sessions_Toggle),       scope = keymap.ROOT},
	{seq = "shift+primary+period",       command = keymap.Command(Action_Id.Automation_Takeover),   scope = keymap.ROOT},
	{seq = "ctrl+tab",                   command = keymap.Command(Action_Id.Tab_Next),              scope = keymap.ROOT},
	{seq = "shift+primary+rightbracket", command = keymap.Command(Action_Id.Tab_Next),              scope = keymap.ROOT},
	{seq = "shift+ctrl+tab",             command = keymap.Command(Action_Id.Tab_Prev),              scope = keymap.ROOT},
	{seq = "shift+primary+leftbracket",  command = keymap.Command(Action_Id.Tab_Prev),              scope = keymap.ROOT},
	{seq = "shift+primary+a",            command = keymap.Command(Action_Id.Tab_List_Toggle),       scope = keymap.ROOT},
	{seq = "shift+primary+o",            command = keymap.Command(Action_Id.Tab_Overview_Toggle),   scope = keymap.ROOT},
	{seq = "primary+1",                  command = keymap.Command(Action_Id.Tab_Select_1),          scope = keymap.ROOT},
	{seq = "primary+2",                  command = keymap.Command(Action_Id.Tab_Select_2),          scope = keymap.ROOT},
	{seq = "primary+3",                  command = keymap.Command(Action_Id.Tab_Select_3),          scope = keymap.ROOT},
	{seq = "primary+4",                  command = keymap.Command(Action_Id.Tab_Select_4),          scope = keymap.ROOT},
	{seq = "primary+5",                  command = keymap.Command(Action_Id.Tab_Select_5),          scope = keymap.ROOT},
	{seq = "primary+6",                  command = keymap.Command(Action_Id.Tab_Select_6),          scope = keymap.ROOT},
	{seq = "primary+7",                  command = keymap.Command(Action_Id.Tab_Select_7),          scope = keymap.ROOT},
	{seq = "primary+8",                  command = keymap.Command(Action_Id.Tab_Select_8),          scope = keymap.ROOT},
	{seq = "primary+9",                  command = keymap.Command(Action_Id.Tab_Select_9),          scope = keymap.ROOT},
	{seq = "primary+d",                  command = keymap.Command(Action_Id.Pane_Split_Right),      scope = keymap.ROOT},
	{seq = "shift+primary+d",            command = keymap.Command(Action_Id.Pane_Split_Down),       scope = keymap.ROOT},
	{seq = "shift+primary+w",            command = keymap.Command(Action_Id.Pane_Close),            scope = keymap.ROOT},
	{seq = "primary+rightbracket",       command = keymap.Command(Action_Id.Pane_Focus_Next),       scope = keymap.ROOT},
	{seq = "primary+leftbracket",        command = keymap.Command(Action_Id.Pane_Focus_Prev),       scope = keymap.ROOT},
	{seq = "shift+primary+kp_enter",     command = keymap.Command(Action_Id.Pane_Toggle_Zoom),      scope = keymap.ROOT},
	{seq = "shift+primary+return",       command = keymap.Command(Action_Id.Pane_Toggle_Zoom),      scope = keymap.ROOT},
	{seq = "shift+primary+equals",       command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "shift+primary+plus",         command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "primary+equals",             command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "primary+plus",               command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "primary+kp_plus",            command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "primary+minus",              command = keymap.Command(Action_Id.Font_Zoom_Out),         scope = keymap.ROOT},
	{seq = "primary+kp_minus",           command = keymap.Command(Action_Id.Font_Zoom_Out),         scope = keymap.ROOT},
	{seq = "primary+0",                  command = keymap.Command(Action_Id.Font_Zoom_Reset),       scope = keymap.ROOT},
	{seq = "primary+kp_0",               command = keymap.Command(Action_Id.Font_Zoom_Reset),       scope = keymap.ROOT},
	{seq = "ctrl+primary+f",             command = keymap.Command(Action_Id.Toggle_Fullscreen),     scope = keymap.ROOT},
	{seq = "shift+primary+m",            command = keymap.Command(Action_Id.Theme_Toggle_Mode),     scope = keymap.ROOT},
	// Theme_Use_System has no default macOS shortcut (⌥⌘M is macOS Minimize All); reachable via Command Center & Settings.
	{seq = "shift+primary+r",            command = keymap.Command(Action_Id.App_Reload_Config),     scope = keymap.ROOT},
	{seq = "primary+comma",              command = keymap.Command(Action_Id.Settings_Toggle),       scope = keymap.ROOT},
	{seq = "primary+q",                  command = keymap.Command(Action_Id.App_Quit),              scope = keymap.ROOT},

	// Terminal pane (SCOPE_TERMINAL)
	{seq = "shift+pageup",               command = keymap.Command(Action_Id.Scroll_Page_Up),        scope = SCOPE_TERMINAL},
	{seq = "shift+pagedown",             command = keymap.Command(Action_Id.Scroll_Page_Down),      scope = SCOPE_TERMINAL},
	{seq = "shift+home",                 command = keymap.Command(Action_Id.Scroll_To_Top),         scope = SCOPE_TERMINAL},
	{seq = "shift+end",                  command = keymap.Command(Action_Id.Scroll_To_Bottom),      scope = SCOPE_TERMINAL},
	{seq = "primary+k",                  command = keymap.Command(Action_Id.Scroll_Clear),          scope = SCOPE_TERMINAL},
	{seq = "primary+c",                  command = keymap.Command(Action_Id.Clipboard_Copy),        scope = SCOPE_TERMINAL},
	{seq = "primary+v",                  command = keymap.Command(Action_Id.Clipboard_Paste),       scope = SCOPE_TERMINAL},
	{seq = "primary+a",                  command = keymap.Command(Action_Id.Select_All),            scope = SCOPE_TERMINAL},
	{seq = "shift+left",                 command = keymap.Command(Action_Id.Select_Left),           scope = SCOPE_TERMINAL},
	{seq = "shift+right",                command = keymap.Command(Action_Id.Select_Right),          scope = SCOPE_TERMINAL},
	{seq = "shift+up",                   command = keymap.Command(Action_Id.Select_Up),             scope = SCOPE_TERMINAL},
	{seq = "shift+down",                 command = keymap.Command(Action_Id.Select_Down),           scope = SCOPE_TERMINAL},
	{seq = "shift+alt+left",             command = keymap.Command(Action_Id.Select_Word_Left),      scope = SCOPE_TERMINAL},
	{seq = "shift+alt+right",            command = keymap.Command(Action_Id.Select_Word_Right),     scope = SCOPE_TERMINAL},
	{seq = "shift+primary+left",         command = keymap.Command(Action_Id.Select_Line_Start),     scope = SCOPE_TERMINAL},
	{seq = "shift+primary+right",        command = keymap.Command(Action_Id.Select_Line_End),       scope = SCOPE_TERMINAL},
}

TERM_ALT_SCREEN_UNBINDS_MAC := []keymap.Binding_Spec{
	{seq = "shift+left",          command = keymap.Command(Action_Id.Select_Left),       kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+right",         command = keymap.Command(Action_Id.Select_Right),      kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+up",            command = keymap.Command(Action_Id.Select_Up),         kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+down",          command = keymap.Command(Action_Id.Select_Down),       kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+alt+left",      command = keymap.Command(Action_Id.Select_Word_Left),  kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+alt+right",     command = keymap.Command(Action_Id.Select_Word_Right), kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+primary+left",  command = keymap.Command(Action_Id.Select_Line_Start), kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+primary+right", command = keymap.Command(Action_Id.Select_Line_End),   kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
}

// Linux App layer bindings.
// Primary source: GNOME/gnome-terminal src/org.gnome.Terminal.gschema.xml (master).
// Secondary source where GNOME Terminal has no default or sets 'disabled':
// microsoft/terminal src/cascadia/TerminalSettingsModel/defaults.json (main)
// and Ctrl+Shift terminal convention (Ctrl+letter belongs to the shell; no Super).
TERM_KEYS_LINUX := []keymap.Binding_Spec{
	// App / window / chrome (ROOT)
	// No GNOME Terminal command palette; follows Windows Terminal defaults.json:726 (ctrl+shift+p).
	{seq = "ctrl+shift+p",      command = keymap.Command(Action_Id.Command_Center_Toggle), scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:436 (<Control><Shift>F).
	{seq = "ctrl+shift+f",      command = keymap.Command(Action_Id.Search_Toggle),         scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:372 (<Control><Shift>t).
	{seq = "ctrl+shift+t",      command = keymap.Command(Action_Id.Tab_New),               scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:392 (<Control><Shift>w).
	{seq = "ctrl+shift+w",      command = keymap.Command(Action_Id.Tab_Close),             scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:474 (detach-tab) is 'disabled';
	// chose ctrl+shift+b (parallels Mac ⌥⌘B "Keep Running in Background").
	{seq = "ctrl+shift+b",      command = keymap.Command(Action_Id.Tab_Detach),            scope = keymap.ROOT},
	// Term-specific (no GNOME Terminal equivalent); chose ctrl+shift+s ("Sessions"; ctrl+shift+a is Select_All).
	{seq = "ctrl+shift+s",      command = keymap.Command(Action_Id.Sessions_Toggle),       scope = keymap.ROOT},
	// Term-specific; chose ctrl+shift+period (parallels Mac ⇧⌘.).
	{seq = "ctrl+shift+period", command = keymap.Command(Action_Id.Automation_Takeover),   scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:456 (<Control>Page_Down) + ctrl+tab (WT defaults.json:745).
	{seq = "ctrl+pagedown",     command = keymap.Command(Action_Id.Tab_Next),              scope = keymap.ROOT},
	{seq = "ctrl+tab",          command = keymap.Command(Action_Id.Tab_Next),              scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:452 (<Control>Page_Up) + ctrl+shift+tab (WT defaults.json:746).
	{seq = "ctrl+pageup",       command = keymap.Command(Action_Id.Tab_Prev),              scope = keymap.ROOT},
	{seq = "ctrl+shift+tab",    command = keymap.Command(Action_Id.Tab_Prev),              scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:478 (show-tabs-overview) is 'disabled';
	// chose ctrl+shift+o (parallels Mac ⇧⌘O; ctrl+shift+a is Select_All).
	{seq = "ctrl+shift+o",      command = keymap.Command(Action_Id.Tab_Overview_Toggle),   scope = keymap.ROOT},
	// Term-specific; chose ctrl+shift+l ("List"; Mac's ⇧⌘A would be ctrl+shift+a, which is Select_All).
	{seq = "ctrl+shift+l",      command = keymap.Command(Action_Id.Tab_List_Toggle),       scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:482-516 (<Alt>1 .. <Alt>9).
	{seq = "alt+1",             command = keymap.Command(Action_Id.Tab_Select_1),          scope = keymap.ROOT},
	{seq = "alt+2",             command = keymap.Command(Action_Id.Tab_Select_2),          scope = keymap.ROOT},
	{seq = "alt+3",             command = keymap.Command(Action_Id.Tab_Select_3),          scope = keymap.ROOT},
	{seq = "alt+4",             command = keymap.Command(Action_Id.Tab_Select_4),          scope = keymap.ROOT},
	{seq = "alt+5",             command = keymap.Command(Action_Id.Tab_Select_5),          scope = keymap.ROOT},
	{seq = "alt+6",             command = keymap.Command(Action_Id.Tab_Select_6),          scope = keymap.ROOT},
	{seq = "alt+7",             command = keymap.Command(Action_Id.Tab_Select_7),          scope = keymap.ROOT},
	{seq = "alt+8",             command = keymap.Command(Action_Id.Tab_Select_8),          scope = keymap.ROOT},
	{seq = "alt+9",             command = keymap.Command(Action_Id.Tab_Select_9),          scope = keymap.ROOT},
	// GNOME Terminal has no split panes; chose ctrl+shift+d (parallels Mac ⌘D, Term existing).
	{seq = "ctrl+shift+d",      command = keymap.Command(Action_Id.Pane_Split_Right),      scope = keymap.ROOT},
	// GNOME Terminal has no split panes; chose ctrl+shift+e (Linux Terminator/Tilix convention, Term existing).
	{seq = "ctrl+shift+e",      command = keymap.Command(Action_Id.Pane_Split_Down),       scope = keymap.ROOT},
	// GNOME Terminal binds ctrl+shift+w to close-tab (gschema.xml:392); chose ctrl+shift+x for Pane_Close.
	{seq = "ctrl+shift+x",      command = keymap.Command(Action_Id.Pane_Close),            scope = keymap.ROOT},
	// GNOME Terminal has no split panes. GNOME's default workspace switch takes
	// Ctrl+Alt+Left/Right (gsettings-desktop-schemas schemas/org.gnome.desktop.wm.keybindings.gschema.xml.in:54-60:
	// switch-to-workspace-left/right include '<Control><Alt>Left' / '<Control><Alt>Right'), and
	// Ctrl+Alt+Shift+Left/Right move windows between workspaces in the same schema;
	// use ctrl+shift+rightbracket/leftbracket (parallels Mac ⌘]/⌘[).
	{seq = "ctrl+shift+rightbracket", command = keymap.Command(Action_Id.Pane_Focus_Next), scope = keymap.ROOT},
	{seq = "ctrl+shift+leftbracket",  command = keymap.Command(Action_Id.Pane_Focus_Prev), scope = keymap.ROOT},
	// GNOME Terminal has no split panes; chose ctrl+shift+z (tmux zoom mnemonic, Term existing).
	{seq = "ctrl+shift+z",      command = keymap.Command(Action_Id.Pane_Toggle_Zoom),      scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:630 (<Control>plus), plus equals/shift+equals for US keyboards and keypad.
	{seq = "ctrl+kp_plus",      command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "ctrl+shift+equals", command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "ctrl+equals",       command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "ctrl+plus",         command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:634 (<Control>minus), plus keypad.
	{seq = "ctrl+kp_minus",     command = keymap.Command(Action_Id.Font_Zoom_Out),         scope = keymap.ROOT},
	{seq = "ctrl+minus",        command = keymap.Command(Action_Id.Font_Zoom_Out),         scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:638 (<Control>0), plus keypad.
	{seq = "ctrl+kp_0",         command = keymap.Command(Action_Id.Font_Zoom_Reset),       scope = keymap.ROOT},
	{seq = "ctrl+0",            command = keymap.Command(Action_Id.Font_Zoom_Reset),       scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:420 (F11).
	{seq = "f11",               command = keymap.Command(Action_Id.Toggle_Fullscreen),     scope = keymap.ROOT},
	// Term-specific; parallels Mac ⇧⌘M / ⌥⌘M.
	{seq = "ctrl+shift+m",      command = keymap.Command(Action_Id.Theme_Toggle_Mode),     scope = keymap.ROOT},
	{seq = "alt+shift+m",       command = keymap.Command(Action_Id.Theme_Use_System),      scope = keymap.ROOT},
	// Term-specific; chose ctrl+shift+r (parallels Mac ⇧⌘R).
	{seq = "ctrl+shift+r",      command = keymap.Command(Action_Id.App_Reload_Config),     scope = keymap.ROOT},
	// Standard Ctrl+, settings chord (parallels Mac ⌘,).
	{seq = "ctrl+comma",        command = keymap.Command(Action_Id.Settings_Toggle),       scope = keymap.ROOT},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:396 (<Control><Shift>q, close-window).
	{seq = "ctrl+shift+q",      command = keymap.Command(Action_Id.App_Quit),              scope = keymap.ROOT},

	// Terminal pane (SCOPE_TERMINAL)
	// VTE/GNOME Terminal standard scrollback chords (Shift+PgUp/PgDn/Home/End).
	{seq = "shift+pageup",      command = keymap.Command(Action_Id.Scroll_Page_Up),        scope = SCOPE_TERMINAL},
	{seq = "shift+pagedown",    command = keymap.Command(Action_Id.Scroll_Page_Down),      scope = SCOPE_TERMINAL},
	// Follows Windows Terminal defaults.json:786,784 (ctrl+shift+up/down).
	{seq = "ctrl+shift+up",     command = keymap.Command(Action_Id.Scroll_Line_Up),        scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+down",   command = keymap.Command(Action_Id.Scroll_Line_Down),      scope = SCOPE_TERMINAL},
	{seq = "shift+home",        command = keymap.Command(Action_Id.Scroll_To_Top),         scope = SCOPE_TERMINAL},
	{seq = "shift+end",         command = keymap.Command(Action_Id.Scroll_To_Bottom),      scope = SCOPE_TERMINAL},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:432 (reset-and-clear) is 'disabled';
	// follows Windows Terminal defaults.json:790 (ctrl+shift+k).
	{seq = "ctrl+shift+k",      command = keymap.Command(Action_Id.Scroll_Clear),          scope = SCOPE_TERMINAL},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:400 (<Control><Shift>c).
	{seq = "ctrl+shift+c",      command = keymap.Command(Action_Id.Clipboard_Copy),        scope = SCOPE_TERMINAL},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:408 (<Control><Shift>v).
	{seq = "ctrl+shift+v",      command = keymap.Command(Action_Id.Clipboard_Paste),       scope = SCOPE_TERMINAL},
	// GNOME Terminal org.gnome.Terminal.gschema.xml:412 (select-all) is 'disabled';
	// follows Windows Terminal defaults.json:779 (ctrl+shift+a).
	{seq = "ctrl+shift+a",      command = keymap.Command(Action_Id.Select_All),            scope = SCOPE_TERMINAL},
	// Standard GTK/Linux keyboard selection (unbound in terminal_alt_screen).
	{seq = "shift+left",        command = keymap.Command(Action_Id.Select_Left),           scope = SCOPE_TERMINAL},
	{seq = "shift+right",       command = keymap.Command(Action_Id.Select_Right),          scope = SCOPE_TERMINAL},
	{seq = "shift+up",          command = keymap.Command(Action_Id.Select_Up),             scope = SCOPE_TERMINAL},
	{seq = "shift+down",        command = keymap.Command(Action_Id.Select_Down),           scope = SCOPE_TERMINAL},
	// GTK4 gtktext.c word movement (Ctrl+Left/Right) + Shift.
	{seq = "ctrl+shift+left",   command = keymap.Command(Action_Id.Select_Word_Left),      scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+right",  command = keymap.Command(Action_Id.Select_Word_Right),     scope = SCOPE_TERMINAL},
	// Shift+Home/End are bound to Scroll_To_Top/Bottom; chose alt+shift+left/right for line selection.
	{seq = "alt+shift+left",    command = keymap.Command(Action_Id.Select_Line_Start),     scope = SCOPE_TERMINAL},
	{seq = "alt+shift+right",   command = keymap.Command(Action_Id.Select_Line_End),       scope = SCOPE_TERMINAL},
}

TERM_ALT_SCREEN_UNBINDS_LINUX := []keymap.Binding_Spec{
	{seq = "shift+left",       command = keymap.Command(Action_Id.Select_Left),       kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+right",      command = keymap.Command(Action_Id.Select_Right),      kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+up",         command = keymap.Command(Action_Id.Select_Up),         kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+down",       command = keymap.Command(Action_Id.Select_Down),       kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "ctrl+shift+left",  command = keymap.Command(Action_Id.Select_Word_Left),  kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "ctrl+shift+right", command = keymap.Command(Action_Id.Select_Word_Right), kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "alt+shift+left",   command = keymap.Command(Action_Id.Select_Line_Start), kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "alt+shift+right",  command = keymap.Command(Action_Id.Select_Line_End),   kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
}

// Windows App layer bindings.
// Primary source: microsoft/terminal src/cascadia/TerminalSettingsModel/defaults.json (main).
// Where Windows Terminal has no binding, uses an OS-reserved chord (Alt+F4), or
// uses Ctrl+Alt+<digit> (rejected by L5 on Windows because Ctrl+Alt is AltGr),
// a documented non-conflicting choice is made. No Win/Super bindings.
TERM_KEYS_WINDOWS := []keymap.Binding_Spec{
	// App / window / chrome (ROOT)
	// Windows Terminal defaults.json:726 (Terminal.ToggleCommandPalette: ctrl+shift+p).
	{seq = "ctrl+shift+p",      command = keymap.Command(Action_Id.Command_Center_Toggle), scope = keymap.ROOT},
	// Windows Terminal defaults.json:725 (Terminal.FindText: ctrl+shift+f).
	{seq = "ctrl+shift+f",      command = keymap.Command(Action_Id.Search_Toggle),         scope = keymap.ROOT},
	// Windows Terminal defaults.json:734 (Terminal.OpenNewTab: ctrl+shift+t).
	{seq = "ctrl+shift+t",      command = keymap.Command(Action_Id.Tab_New),               scope = keymap.ROOT},
	// Windows Terminal defaults.json:732 leaves closeTab unbound and binds ctrl+shift+w to closePane (758);
	// chose ctrl+shift+x for Tab_Close to keep ctrl+shift+w on Pane_Close per WT defaults.json:758.
	{seq = "ctrl+shift+x",      command = keymap.Command(Action_Id.Tab_Close),             scope = keymap.ROOT},
	// Term-specific (no WT equivalent); chose ctrl+shift+b (parallels Mac ⌥⌘B and Linux).
	{seq = "ctrl+shift+b",      command = keymap.Command(Action_Id.Tab_Detach),            scope = keymap.ROOT},
	// Term-specific (no WT equivalent); chose ctrl+shift+s (matches Linux; ctrl+shift+a is SelectAll).
	{seq = "ctrl+shift+s",      command = keymap.Command(Action_Id.Sessions_Toggle),       scope = keymap.ROOT},
	// Term-specific; chose ctrl+shift+period (parallels Mac ⇧⌘.; WT defaults.json:729 uses it for Suggestions).
	{seq = "ctrl+shift+period", command = keymap.Command(Action_Id.Automation_Takeover),   scope = keymap.ROOT},
	// Windows Terminal defaults.json:745 (Terminal.NextTab: ctrl+tab).
	{seq = "ctrl+tab",          command = keymap.Command(Action_Id.Tab_Next),              scope = keymap.ROOT},
	// Windows Terminal defaults.json:746 (Terminal.PrevTab: ctrl+shift+tab).
	{seq = "ctrl+shift+tab",    command = keymap.Command(Action_Id.Tab_Prev),              scope = keymap.ROOT},
	// No WT equivalent; chose ctrl+shift+o (parallels Mac ⇧⌘O and Linux; ctrl+shift+a is SelectAll).
	{seq = "ctrl+shift+o",      command = keymap.Command(Action_Id.Tab_Overview_Toggle),   scope = keymap.ROOT},
	// Term-specific; chose ctrl+shift+l (matches Linux).
	{seq = "ctrl+shift+l",      command = keymap.Command(Action_Id.Tab_List_Toggle),       scope = keymap.ROOT},
	// Windows Terminal defaults.json:747-755 uses ctrl+alt+1..9, which violates L5 on Windows
	// (Ctrl+Alt+<graphic> is AltGr); chose alt+1..9 (matches GNOME Terminal gschema.xml:482-516).
	{seq = "alt+1",             command = keymap.Command(Action_Id.Tab_Select_1),          scope = keymap.ROOT},
	{seq = "alt+2",             command = keymap.Command(Action_Id.Tab_Select_2),          scope = keymap.ROOT},
	{seq = "alt+3",             command = keymap.Command(Action_Id.Tab_Select_3),          scope = keymap.ROOT},
	{seq = "alt+4",             command = keymap.Command(Action_Id.Tab_Select_4),          scope = keymap.ROOT},
	{seq = "alt+5",             command = keymap.Command(Action_Id.Tab_Select_5),          scope = keymap.ROOT},
	{seq = "alt+6",             command = keymap.Command(Action_Id.Tab_Select_6),          scope = keymap.ROOT},
	{seq = "alt+7",             command = keymap.Command(Action_Id.Tab_Select_7),          scope = keymap.ROOT},
	{seq = "alt+8",             command = keymap.Command(Action_Id.Tab_Select_8),          scope = keymap.ROOT},
	{seq = "alt+9",             command = keymap.Command(Action_Id.Tab_Select_9),          scope = keymap.ROOT},
	// Windows Terminal defaults.json:760 (Terminal.DuplicatePaneRight: alt+shift+plus) + alt+shift+equals for US keyboards.
	// Put equals last so it wins the display label ("Shift+Alt+=") over Shift+Alt+Plus.
	{seq = "alt+shift+plus",    command = keymap.Command(Action_Id.Pane_Split_Right),      scope = keymap.ROOT},
	{seq = "alt+shift+equals",  command = keymap.Command(Action_Id.Pane_Split_Right),      scope = keymap.ROOT},
	// Windows Terminal defaults.json:759 (Terminal.DuplicatePaneDown: alt+shift+-).
	{seq = "alt+shift+minus",   command = keymap.Command(Action_Id.Pane_Split_Down),       scope = keymap.ROOT},
	// Windows Terminal defaults.json:758 (Terminal.ClosePane: ctrl+shift+w).
	{seq = "ctrl+shift+w",      command = keymap.Command(Action_Id.Pane_Close),            scope = keymap.ROOT},
	// Windows Terminal defaults.json:769 (Terminal.MoveFocusPrevious: ctrl+alt+left);
	// paired with ctrl+alt+right for next pane (arrows are non-graphic, allowed by L5).
	{seq = "ctrl+alt+right",    command = keymap.Command(Action_Id.Pane_Focus_Next),       scope = keymap.ROOT},
	{seq = "ctrl+alt+left",     command = keymap.Command(Action_Id.Pane_Focus_Prev),       scope = keymap.ROOT},
	// Windows Terminal defaults.json:534 defines togglePaneZoom with no default key; chose ctrl+shift+z (matches Linux).
	{seq = "ctrl+shift+z",      command = keymap.Command(Action_Id.Pane_Toggle_Zoom),      scope = keymap.ROOT},
	// Windows Terminal defaults.json:793,795 (ctrl+plus, ctrl+numpad_plus), plus equals/shift+equals for US keyboards.
	{seq = "ctrl+kp_plus",      command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "ctrl+shift+equals", command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "ctrl+equals",       command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	{seq = "ctrl+plus",         command = keymap.Command(Action_Id.Font_Zoom_In),          scope = keymap.ROOT},
	// Windows Terminal defaults.json:794,796 (ctrl+minus, ctrl+numpad_minus).
	{seq = "ctrl+kp_minus",     command = keymap.Command(Action_Id.Font_Zoom_Out),         scope = keymap.ROOT},
	{seq = "ctrl+minus",        command = keymap.Command(Action_Id.Font_Zoom_Out),         scope = keymap.ROOT},
	// Windows Terminal defaults.json:797,798 (ctrl+0, ctrl+numpad_0).
	{seq = "ctrl+kp_0",         command = keymap.Command(Action_Id.Font_Zoom_Reset),       scope = keymap.ROOT},
	{seq = "ctrl+0",            command = keymap.Command(Action_Id.Font_Zoom_Reset),       scope = keymap.ROOT},
	// Windows Terminal defaults.json:719,720 (alt+enter, f11).
	{seq = "alt+return",        command = keymap.Command(Action_Id.Toggle_Fullscreen),     scope = keymap.ROOT},
	{seq = "f11",               command = keymap.Command(Action_Id.Toggle_Fullscreen),     scope = keymap.ROOT},
	// Term-specific; parallels Mac ⇧⌘M / ⌥⌘M and Linux.
	{seq = "ctrl+shift+m",      command = keymap.Command(Action_Id.Theme_Toggle_Mode),     scope = keymap.ROOT},
	{seq = "alt+shift+m",       command = keymap.Command(Action_Id.Theme_Use_System),      scope = keymap.ROOT},
	// Term-specific; chose ctrl+shift+r (parallels Mac ⇧⌘R and Linux).
	{seq = "ctrl+shift+r",      command = keymap.Command(Action_Id.App_Reload_Config),     scope = keymap.ROOT},
	// Windows Terminal defaults.json:715 (openSettings: ctrl+,).
	{seq = "ctrl+comma",        command = keymap.Command(Action_Id.Settings_Toggle),       scope = keymap.ROOT},
	// Windows Terminal defaults.json:718 uses alt+f4, which is a Windows system accelerator (Reserved warning;
	// OS delivers WM_CLOSE -> SDL WINDOW_CLOSE_REQUESTED); chose ctrl+shift+q as explicit app quit chord.
	{seq = "ctrl+shift+q",      command = keymap.Command(Action_Id.App_Quit),              scope = keymap.ROOT},

	// Terminal pane (SCOPE_TERMINAL)
	// Windows Terminal defaults.json:787 (ctrl+shift+pgup) + shift+pageup (Term existing).
	{seq = "shift+pageup",        command = keymap.Command(Action_Id.Scroll_Page_Up),      scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+pageup",   command = keymap.Command(Action_Id.Scroll_Page_Up),      scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:785 (ctrl+shift+pgdn) + shift+pagedown (Term existing).
	{seq = "shift+pagedown",      command = keymap.Command(Action_Id.Scroll_Page_Down),    scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+pagedown", command = keymap.Command(Action_Id.Scroll_Page_Down),    scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:786 (Terminal.ScrollUp: ctrl+shift+up).
	{seq = "ctrl+shift+up",       command = keymap.Command(Action_Id.Scroll_Line_Up),      scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:784 (Terminal.ScrollDown: ctrl+shift+down).
	{seq = "ctrl+shift+down",     command = keymap.Command(Action_Id.Scroll_Line_Down),    scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:788 (ctrl+shift+home) + shift+home (Term existing).
	{seq = "shift+home",          command = keymap.Command(Action_Id.Scroll_To_Top),       scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+home",     command = keymap.Command(Action_Id.Scroll_To_Top),       scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:789 (ctrl+shift+end) + shift+end (Term existing).
	{seq = "shift+end",           command = keymap.Command(Action_Id.Scroll_To_Bottom),    scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+end",      command = keymap.Command(Action_Id.Scroll_To_Bottom),    scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:790 (Terminal.ClearBuffer: ctrl+shift+k).
	{seq = "ctrl+shift+k",        command = keymap.Command(Action_Id.Scroll_Clear),        scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:773-774 (ctrl+shift+c, ctrl+insert; plain enter at 775 omitted so Enter goes to PTY).
	{seq = "ctrl+insert",         command = keymap.Command(Action_Id.Clipboard_Copy),      scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+c",        command = keymap.Command(Action_Id.Clipboard_Copy),      scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:776-777 (ctrl+shift+v, shift+insert).
	{seq = "shift+insert",        command = keymap.Command(Action_Id.Clipboard_Paste),     scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+v",        command = keymap.Command(Action_Id.Clipboard_Paste),     scope = SCOPE_TERMINAL},
	// Windows Terminal defaults.json:779 (Terminal.SelectAll: ctrl+shift+a).
	{seq = "ctrl+shift+a",        command = keymap.Command(Action_Id.Select_All),          scope = SCOPE_TERMINAL},
	// Standard Windows keyboard selection (unbound in terminal_alt_screen).
	{seq = "shift+left",          command = keymap.Command(Action_Id.Select_Left),         scope = SCOPE_TERMINAL},
	{seq = "shift+right",         command = keymap.Command(Action_Id.Select_Right),        scope = SCOPE_TERMINAL},
	{seq = "shift+up",            command = keymap.Command(Action_Id.Select_Up),           scope = SCOPE_TERMINAL},
	{seq = "shift+down",          command = keymap.Command(Action_Id.Select_Down),         scope = SCOPE_TERMINAL},
	// Windows text editing convention (Ctrl+Shift+Left/Right).
	{seq = "ctrl+shift+left",     command = keymap.Command(Action_Id.Select_Word_Left),    scope = SCOPE_TERMINAL},
	{seq = "ctrl+shift+right",    command = keymap.Command(Action_Id.Select_Word_Right),   scope = SCOPE_TERMINAL},
	// Shift+Home/End and Ctrl+Shift+Home/End are bound to Scroll_To_Top/Bottom; chose alt+shift+left/right (matches Linux).
	{seq = "alt+shift+left",      command = keymap.Command(Action_Id.Select_Line_Start),   scope = SCOPE_TERMINAL},
	{seq = "alt+shift+right",     command = keymap.Command(Action_Id.Select_Line_End),     scope = SCOPE_TERMINAL},
}

TERM_ALT_SCREEN_UNBINDS_WINDOWS := []keymap.Binding_Spec{
	{seq = "shift+left",       command = keymap.Command(Action_Id.Select_Left),       kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+right",      command = keymap.Command(Action_Id.Select_Right),      kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+up",         command = keymap.Command(Action_Id.Select_Up),         kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "shift+down",       command = keymap.Command(Action_Id.Select_Down),       kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "ctrl+shift+left",  command = keymap.Command(Action_Id.Select_Word_Left),  kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "ctrl+shift+right", command = keymap.Command(Action_Id.Select_Word_Right), kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "alt+shift+left",   command = keymap.Command(Action_Id.Select_Line_Start), kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
	{seq = "alt+shift+right",  command = keymap.Command(Action_Id.Select_Line_End),   kind = .Unbind, scope = SCOPE_TERMINAL_ALT_SCREEN},
}

// OVERVIEW_KEYS are only in the gui's keymap: a pane has other uses for these chords
// (Scroll_Clear on macOS, the shell's own Ctrl+K elsewhere).
OVERVIEW_KEYS := []keymap.Binding_Spec{
	{seq = "primary+k", command = keymap.Command(Action_Id.Overview_Actions), scope = keymap.ROOT},
}

term_platform_keys :: proc(platform: keymap.Platform) -> []keymap.Binding_Spec {
	switch platform {
	case .Mac:     return TERM_KEYS_MAC
	case .Windows: return TERM_KEYS_WINDOWS
	case .Linux:   return TERM_KEYS_LINUX
	}
	return nil
}

term_alt_screen_unbinds :: proc(platform: keymap.Platform) -> []keymap.Binding_Spec {
	switch platform {
	case .Mac:     return TERM_ALT_SCREEN_UNBINDS_MAC
	case .Windows: return TERM_ALT_SCREEN_UNBINDS_WINDOWS
	case .Linux:   return TERM_ALT_SCREEN_UNBINDS_LINUX
	}
	return nil
}

// term_keymap_init initializes km, registers Term's scopes and all Action_Id
// commands, and builds the App layer for platform.
term_keymap_init :: proc(km: ^keymap.Keymap, platform: keymap.Platform, allocator := context.allocator) -> (problems: []keymap.Problem, ok: bool) {
	if err := keymap.keymap_init(km, keymap.DEFAULT_CONFIG, allocator); err != nil {
		return nil, false
	}
	_term_commands_register(km)
	layers := [2]keymap.Layer{
		{source = .App, name = "term", bindings = term_platform_keys(platform)},
		{source = .App, name = "term alt_screen", bindings = term_alt_screen_unbinds(platform)},
	}
	problems = keymap.keymap_build(km, platform, layers[:])
	return problems, keymap.keymap_ready(km)
}

@(private = "file")
_term_commands_register :: proc(km: ^keymap.Keymap) {
	keymap.scope_register(km, SCOPE_TERMINAL, "terminal")
	keymap.scope_register(km, SCOPE_TERMINAL_ALT_SCREEN, "terminal_alt_screen")
	for m in ACTION_CATALOG {
		keymap.command_register(km, action_to_command(m.id), {name = m.name, repeat = m.repeat})
	}
}

// term_gui_keymap_init builds the keymap of the gui: focus and text keys, and Term's own
// shortcuts, which reach the gui's root node while a widget has focus. It is not the pane's
// keymap, because Tab moves focus here and must reach the program there.
term_gui_keymap_init :: proc(km: ^keymap.Keymap, platform: keymap.Platform, allocator := context.allocator) -> (problems: []keymap.Problem, ok: bool) {
	if err := keymap.keymap_init(km, keymap.DEFAULT_CONFIG, allocator); err != nil {
		return nil, false
	}
	gui.commands_register(km)
	gui_widgets.text_commands_register(km)
	_term_commands_register(km)
	layers := [4]keymap.Layer{
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "gui text", bindings = gui_widgets.text_keys(platform)},
		{source = .App, name = "term", bindings = term_platform_keys(platform)},
		{source = .App, name = "term overview", bindings = OVERVIEW_KEYS},
	}
	problems = keymap.keymap_build(km, platform, layers[:])
	return problems, keymap.keymap_ready(km)
}

// term_keymap_report_problems logs every build problem to stderr and, if the
// build failed (ready == false), shows an error message box so GUI launches
// fail loudly.
term_keymap_report_problems :: proc(problems: []keymap.Problem, ready: bool) {
	first_err := ""
	err_count := 0
	for p in problems {
		fmt.eprintfln("term: %s", p.message)
		if p.severity == .Error {
			if err_count == 0 do first_err = p.message
			err_count += 1
		}
	}
	if !ready {
		msg := "Failed to initialize keymap."
		if err_count == 1 {
			msg = first_err
		} else if err_count > 1 {
			msg = fmt.tprintf("%s\n\n(%d keymap errors total)", first_err, err_count)
		}
		cmsg := strings.clone_to_cstring(msg, context.temp_allocator)
		_ = sdl3.ShowSimpleMessageBox({.ERROR}, "Term: keymap error", cmsg, nil)
	}
}

// key_event_from_sdl maps an SDL3 KeyboardEvent to keymap.Key_Event.
// SDL_KMOD_MODE (AltGr on Linux) and lock keys are dropped; GUI maps to Super.
key_event_from_sdl :: proc "contextless" (ev: sdl3.KeyboardEvent) -> keymap.Key_Event {
	m: keymap.Mods
	if (ev.mod & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE do m += {.Shift}
	if (ev.mod & sdl3.KMOD_CTRL)  != sdl3.KMOD_NONE do m += {.Ctrl}
	if (ev.mod & sdl3.KMOD_ALT)   != sdl3.KMOD_NONE do m += {.Alt}
	if (ev.mod & sdl3.KMOD_GUI)   != sdl3.KMOD_NONE do m += {.Super}
	k := u32(ev.key)
	if k >= 'A' && k <= 'Z' do k += 'a' - 'A'
	return {key = keymap.Key(k), mods = m, down = ev.down, repeat = ev.repeat}
}

// term_focus_path builds the active scope path for keymap.resolve from the
// focused pane's alt-screen state.
term_focus_path :: proc "contextless" (in_alt_screen: bool, buf: ^[3]keymap.Scope) -> []keymap.Scope {
	buf[0] = keymap.ROOT
	buf[1] = SCOPE_TERMINAL
	if in_alt_screen {
		buf[2] = SCOPE_TERMINAL_ALT_SCREEN
		return buf[:3]
	}
	return buf[:2]
}

// term_action_first_binding returns the highest-precedence live binding for act
// on scope path, or ({}, false) if act has no live binding there.
term_action_first_binding :: proc(km: ^keymap.Keymap, act: Action_Id, path: []keymap.Scope) -> (seq: keymap.Sequence, ok: bool) {
	if km == nil || act == .None || !keymap.keymap_ready(km) || len(path) == 0 do return {}, false
	seqs: [1]keymap.Sequence
	if keymap.bindings_of(km, action_to_command(act), path, seqs[:]) == 0 do return {}, false
	return seqs[0], true
}

// term_action_label formats the highest-precedence live binding for act on path
// for platform into buf, returning "" when act has no live binding there.
term_action_label :: proc(km: ^keymap.Keymap, act: Action_Id, path: []keymap.Scope, platform: keymap.Platform, buf: []u8) -> string {
	seq, ok := term_action_first_binding(km, act, path)
	if !ok do return ""
	return keymap.sequence_format(seq, platform, buf)
}

action_get_metadata :: proc(id: Action_Id) -> (Action_Metadata, bool) {
	for m in ACTION_CATALOG {
		if m.id == id do return m, true
	}
	return Action_Metadata{id = .None}, false
}
