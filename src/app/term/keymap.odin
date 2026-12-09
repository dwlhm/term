package term

// Centralized Keyboard Keymap Registry & Action Dispatcher
// Part of Tier 3 Application Shell (src/app/term/*).
// Invariant: Zero side-effect coupling to WGPU or PTY internals.

import "vendor:sdl3"

Action_Id :: enum {
	None,
	Command_Center_Toggle,
	Search_Toggle,
	Tab_New, Tab_Close, Tab_Detach, Sessions_Toggle,
	Tab_Next, Tab_Prev, Tab_Overview_Toggle,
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
	Toggle_Fullscreen, App_Quit, App_Reload_Config, Automation_Takeover,
}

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

Action_Metadata :: struct {
	id:          Action_Id,
	title:       string,
	shortcut:    string,
	description: string,
	category:    Action_Category,
}

Key_Mod_Flag :: enum u8 {
	Cmd,
	Ctrl,
	Shift,
	Alt,
}

Key_Mod :: bit_set[Key_Mod_Flag; u8]

Key_Binding :: struct {
	key:    sdl3.Keycode,
	mod:    Key_Mod,
	action: Action_Id,
}

ACTION_CATALOG := []Action_Metadata{
	{.Command_Center_Toggle, "Search",                     "⇧⌘P",         "Search commands, tabs, and running programs", .App},
	{.Search_Toggle,         "Find in Terminal",           "⌘F",          "Search the visible grid and scrollback", .Search},
	{.Tab_New,               "New Tab",                    "⌘T",          "Open a new terminal tab", .Tabs},
	{.Tab_Close,             "Close Tab",                  "⌘W",          "Close the active tab", .Tabs},
	{.Tab_Detach,            "Keep Running in Background", "⌥⌘B",         "Close this pane; its program keeps running as a background session", .Sessions},
	{.Sessions_Toggle,       "Background Sessions",        "⌥⌘A",         "Attach, inspect or kill background sessions", .Sessions},
	{.Automation_Takeover,   "Take Back Control",          "⇧⌘.",         "Stop another program from typing in this pane", .Sessions},
	{.Tab_Next,              "Next Tab",                   "^Tab / ⇧⌘]",  "Switch to the next tab", .Tabs},
	{.Tab_Prev,              "Previous Tab",               "⇧^Tab / ⇧⌘[", "Switch to previous tab", .Tabs},
	{.Tab_Overview_Toggle,   "Show All Tabs",              "⇧⌘A / ⇧⌘O",   "Open tab overview and quick switcher", .Tabs},
	{.Tab_Select_1,          "Select Tab 1",               "⌘1",          "Switch to tab 1", .Tabs},
	{.Tab_Select_2,          "Select Tab 2",               "⌘2",          "Switch to tab 2", .Tabs},
	{.Tab_Select_3,          "Select Tab 3",               "⌘3",          "Switch to tab 3", .Tabs},
	{.Tab_Select_4,          "Select Tab 4",               "⌘4",          "Switch to tab 4", .Tabs},
	{.Tab_Select_5,          "Select Tab 5",               "⌘5",          "Switch to tab 5", .Tabs},
	{.Tab_Select_6,          "Select Tab 6",               "⌘6",          "Switch to tab 6", .Tabs},
	{.Tab_Select_7,          "Select Tab 7",               "⌘7",          "Switch to tab 7", .Tabs},
	{.Tab_Select_8,          "Select Tab 8",               "⌘8",          "Switch to tab 8", .Tabs},
	{.Tab_Select_9,          "Select Tab 9",               "⌘9",          "Switch to tab 9", .Tabs},
	{.Pane_Split_Right,      "Split Pane Right",           "⌘D",          "Split terminal horizontally", .Panes},
	{.Pane_Split_Down,       "Split Pane Down",            "⇧⌘D",         "Split terminal vertically", .Panes},
	{.Pane_Close,            "Close Pane",                 "⇧⌘W",         "Close active split pane", .Panes},
	{.Pane_Focus_Next,       "Focus Next Pane",            "⌘]",          "Move focus to next pane", .Panes},
	{.Pane_Focus_Prev,       "Focus Previous Pane",        "⌘[",          "Move focus to previous pane", .Panes},
	{.Pane_Toggle_Zoom,      "Maximize or Restore Pane",   "⇧⌘Enter",     "Show only this pane, or all panes again", .Panes},
	{.Scroll_Page_Up,        "Scroll Page Up",             "⇧PgUp",       "Scroll history page up", .Scroll},
	{.Scroll_Page_Down,      "Scroll Page Down",           "⇧PgDn",       "Scroll history page down", .Scroll},
	{.Scroll_To_Top,         "Scroll to Top",              "⇧Home",       "Scroll to top of history", .Scroll},
	{.Scroll_To_Bottom,      "Scroll to Bottom",           "⇧End",        "Scroll to bottom of history", .Scroll},
	{.Scroll_Clear,          "Clear",                      "⌘K",          "Erase the screen and the scrollback", .Scroll},
	{.Clipboard_Copy,        "Copy Text",                  "⌘C",          "Copy selected text", .Clipboard},
	{.Clipboard_Paste,       "Paste Text",                 "⌘V",          "Paste text into terminal", .Clipboard},
	{.Select_All,            "Select All Text",            "⌘A",          "Select all terminal text", .Selection},
	{.Select_Left,           "Select Character Left",      "⇧←",          "Expand selection left", .Selection},
	{.Select_Right,          "Select Character Right",     "⇧→",          "Expand selection right", .Selection},
	{.Select_Up,             "Select Line Up",             "⇧↑",          "Expand selection up", .Selection},
	{.Select_Down,           "Select Line Down",           "⇧↓",          "Expand selection down", .Selection},
	{.Select_Word_Left,      "Select Word Left",           "⇧⌥←",         "Expand selection word left", .Selection},
	{.Select_Word_Right,     "Select Word Right",          "⇧⌥→",         "Expand selection word right", .Selection},
	{.Select_Line_Start,     "Select to Line Start",       "⇧⌘←",         "Expand selection to line start", .Selection},
	{.Select_Line_End,       "Select to Line End",         "⇧⌘→",         "Expand selection to line end", .Selection},
	{.Font_Zoom_In,          "Zoom In Font",               "⌘+",          "Increase terminal text size", .View},
	{.Font_Zoom_Out,         "Zoom Out Font",              "⌘-",          "Decrease terminal text size", .View},
	{.Font_Zoom_Reset,       "Reset Font Zoom",            "⌘0",          "Reset terminal text size", .View},
	{.Toggle_Fullscreen,     "Toggle Fullscreen",          "^⌘F",         "Toggle fullscreen mode", .View},
	{.App_Reload_Config,     "Reload Configuration",       "⇧⌘R",         "Reload config.json5 from disk", .App},
	{.App_Quit,              "Quit Term",                  "⌘Q",          "Quit the app; sessions you keep stay running", .App},
}

KEY_BINDINGS := []Key_Binding{
	// macOS Cmd+Shift shortcuts
	{sdl3.K_P,            {.Cmd, .Shift}, .Command_Center_Toggle},
	{sdl3.K_A,            {.Cmd, .Shift}, .Tab_Overview_Toggle},
	{sdl3.K_O,            {.Cmd, .Shift}, .Tab_Overview_Toggle},
	{sdl3.K_D,            {.Cmd, .Shift}, .Pane_Split_Down},
	{sdl3.K_W,            {.Cmd, .Shift}, .Pane_Close},
	{sdl3.K_RETURN,       {.Cmd, .Shift}, .Pane_Toggle_Zoom},
	{sdl3.K_KP_ENTER,     {.Cmd, .Shift}, .Pane_Toggle_Zoom},
	{sdl3.K_RIGHTBRACKET, {.Cmd, .Shift}, .Tab_Next},
	{sdl3.K_LEFTBRACKET,  {.Cmd, .Shift}, .Tab_Prev},
	{sdl3.K_R,            {.Cmd, .Shift}, .App_Reload_Config},
	{sdl3.K_PERIOD,       {.Cmd, .Shift}, .Automation_Takeover},
	{sdl3.K_GREATER,      {.Cmd, .Shift}, .Automation_Takeover},
	{sdl3.K_PLUS,         {.Cmd, .Shift}, .Font_Zoom_In},
	{sdl3.K_EQUALS,       {.Cmd, .Shift}, .Font_Zoom_In},
	{sdl3.K_LEFT,         {.Cmd, .Shift}, .Select_Line_Start},
	{sdl3.K_RIGHT,        {.Cmd, .Shift}, .Select_Line_End},
	// macOS Cmd+Ctrl and Cmd+Alt shortcuts
	{sdl3.K_F,            {.Cmd, .Ctrl},  .Toggle_Fullscreen},
	{sdl3.K_B,            {.Cmd, .Alt},   .Tab_Detach},
	{sdl3.K_A,            {.Cmd, .Alt},   .Sessions_Toggle},
	// macOS Cmd shortcuts
	{sdl3.K_K,            {.Cmd},         .Scroll_Clear},
	{sdl3.K_F,            {.Cmd},         .Search_Toggle},
	{sdl3.K_T,            {.Cmd},         .Tab_New},
	{sdl3.K_W,            {.Cmd},         .Tab_Close},
	{sdl3.K_D,            {.Cmd},         .Pane_Split_Right},
	{sdl3.K_C,            {.Cmd},         .Clipboard_Copy},
	{sdl3.K_V,            {.Cmd},         .Clipboard_Paste},
	{sdl3.K_A,            {.Cmd},         .Select_All},
	{sdl3.K_PLUS,         {.Cmd},         .Font_Zoom_In},
	{sdl3.K_EQUALS,       {.Cmd},         .Font_Zoom_In},
	{sdl3.K_MINUS,        {.Cmd},         .Font_Zoom_Out},
	{sdl3.K_0,            {.Cmd},         .Font_Zoom_Reset},
	{sdl3.K_RIGHTBRACKET, {.Cmd},         .Pane_Focus_Next},
	{sdl3.K_LEFTBRACKET,  {.Cmd},         .Pane_Focus_Prev},
	{sdl3.K_1,            {.Cmd},         .Tab_Select_1},
	{sdl3.K_2,            {.Cmd},         .Tab_Select_2},
	{sdl3.K_3,            {.Cmd},         .Tab_Select_3},
	{sdl3.K_4,            {.Cmd},         .Tab_Select_4},
	{sdl3.K_5,            {.Cmd},         .Tab_Select_5},
	{sdl3.K_6,            {.Cmd},         .Tab_Select_6},
	{sdl3.K_7,            {.Cmd},         .Tab_Select_7},
	{sdl3.K_8,            {.Cmd},         .Tab_Select_8},
	{sdl3.K_9,            {.Cmd},         .Tab_Select_9},
	{sdl3.K_Q,            {.Cmd},         .App_Quit},
	// Selection & scrolling shortcuts
	{sdl3.K_LEFT,         {.Alt, .Shift}, .Select_Word_Left},
	{sdl3.K_RIGHT,        {.Alt, .Shift}, .Select_Word_Right},
	{sdl3.K_LEFT,         {.Shift},       .Select_Left},
	{sdl3.K_RIGHT,        {.Shift},       .Select_Right},
	{sdl3.K_UP,           {.Shift},       .Select_Up},
	{sdl3.K_DOWN,         {.Shift},       .Select_Down},
	{sdl3.K_PAGEUP,       {.Shift},       .Scroll_Page_Up},
	{sdl3.K_PAGEDOWN,     {.Shift},       .Scroll_Page_Down},
	{sdl3.K_HOME,         {.Shift},       .Scroll_To_Top},
	{sdl3.K_END,          {.Shift},       .Scroll_To_Bottom},
	// Tab cycling via Ctrl+Tab
	{sdl3.K_TAB,          {.Ctrl},        .Tab_Next},
	{sdl3.K_TAB,          {.Ctrl, .Shift}, .Tab_Prev},
	// Linux/Windows fallback Ctrl+Shift shortcuts
	{sdl3.K_P,            {.Ctrl, .Shift}, .Command_Center_Toggle},
	{sdl3.K_A,            {.Ctrl, .Shift}, .Tab_Overview_Toggle},
	{sdl3.K_O,            {.Ctrl, .Shift}, .Tab_Overview_Toggle},
	{sdl3.K_T,            {.Ctrl, .Shift}, .Tab_New},
	{sdl3.K_W,            {.Ctrl, .Shift}, .Tab_Close},
	{sdl3.K_C,            {.Ctrl, .Shift}, .Clipboard_Copy},
	{sdl3.K_V,            {.Ctrl, .Shift}, .Clipboard_Paste},
	{sdl3.K_D,            {.Ctrl, .Shift}, .Pane_Split_Right},
	{sdl3.K_E,            {.Ctrl, .Shift}, .Pane_Split_Down},
	{sdl3.K_Z,            {.Ctrl, .Shift}, .Pane_Toggle_Zoom},
	{sdl3.K_PLUS,         {.Ctrl, .Shift}, .Font_Zoom_In},
	{sdl3.K_EQUALS,       {.Ctrl, .Shift}, .Font_Zoom_In},
	{sdl3.K_MINUS,        {.Ctrl, .Shift}, .Font_Zoom_Out},
}

action_get_metadata :: proc(id: Action_Id) -> (Action_Metadata, bool) {
	for m in ACTION_CATALOG {
		if m.id == id do return m, true
	}
	return Action_Metadata{id = .None}, false
}

@(private = "file")
_sdl_mod_to_key_mod :: proc(mod: sdl3.Keymod) -> Key_Mod {
	out: Key_Mod
	if (mod & sdl3.KMOD_GUI)   != sdl3.KMOD_NONE do out += {.Cmd}
	if (mod & sdl3.KMOD_CTRL)  != sdl3.KMOD_NONE do out += {.Ctrl}
	if (mod & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE do out += {.Shift}
	if (mod & sdl3.KMOD_ALT)   != sdl3.KMOD_NONE do out += {.Alt}
	return out
}

keymap_evaluate :: proc(key: sdl3.Keycode, mod: sdl3.Keymod) -> (Action_Id, bool) {
	km := _sdl_mod_to_key_mod(mod)
	for b in KEY_BINDINGS {
		if b.key == key && b.mod == km {
			return b.action, true
		}
	}
	return .None, false
}

is_selection_action :: proc(act: Action_Id) -> bool {
	#partial switch act {
	case .Select_Left, .Select_Right, .Select_Up, .Select_Down,
	     .Select_Word_Left, .Select_Word_Right, .Select_Line_Start, .Select_Line_End:
		return true
	case:
		return false
	}
}
