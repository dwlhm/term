package gui_widgets

// Text-editing commands, scope, and per-platform Default key tables owned by
// gui/widgets. Platform differences are expressed as distinct Commands (data),
// never as OS branches inside the text field widget.
//
// Sources for the per-OS tables:
//   - macOS: /System/Library/Frameworks/AppKit.framework/Resources/StandardKeyBinding.dict
//     (macOS 27.2.1, build 26B131, read with plutil -p / plistlib), plus Apple HIG
//     Keyboards standard menu shortcuts
//     (https://developer.apple.com/design/human-interface-guidelines/keyboards,
//     JSON fetched 2026-12-22).
//   - Windows: Microsoft "Keyboard shortcuts in Windows" text-editing table
//     (https://support.microsoft.com/en-us/windows/keyboard-shortcuts-in-windows-dcc61a57-8ff0-cffe-9796-cb9706c75eec).
//   - Linux: GTK4 gtk/gtktext.c (GNOME/gtk commit 1e40065f6810, gtk_text_class_init
//     lines 1440-1647, https://github.com/GNOME/gtk/blob/1e40065f6810/gtk/gtktext.c).

import keymap "../../keymap"

SCOPE_TEXT_FIELD :: keymap.Scope(0x0201)

// Movement commands (collapse selection).
TEXT_MOVE_LEFT             :: keymap.Command(0x0201)
TEXT_MOVE_RIGHT            :: keymap.Command(0x0202)
TEXT_MOVE_WORD_START_LEFT  :: keymap.Command(0x0203)
TEXT_MOVE_WORD_START_RIGHT :: keymap.Command(0x0204)
TEXT_MOVE_WORD_END_LEFT    :: keymap.Command(0x0205)
TEXT_MOVE_WORD_END_RIGHT   :: keymap.Command(0x0206)
TEXT_MOVE_LINE_START       :: keymap.Command(0x0207)
TEXT_MOVE_LINE_END         :: keymap.Command(0x0208)
TEXT_MOVE_UP               :: keymap.Command(0x0209) // single-line field: move to start
TEXT_MOVE_DOWN             :: keymap.Command(0x020A) // single-line field: move to end
TEXT_SCROLL_TO_START       :: keymap.Command(0x020B) // scroll only; caret stays
TEXT_SCROLL_TO_END         :: keymap.Command(0x020C) // scroll only; caret stays

// Selection commands (extend selection).
TEXT_SELECT_LEFT             :: keymap.Command(0x0211)
TEXT_SELECT_RIGHT            :: keymap.Command(0x0212)
TEXT_SELECT_WORD_START_LEFT  :: keymap.Command(0x0213)
TEXT_SELECT_WORD_START_RIGHT :: keymap.Command(0x0214)
TEXT_SELECT_WORD_END_LEFT    :: keymap.Command(0x0215)
TEXT_SELECT_WORD_END_RIGHT   :: keymap.Command(0x0216)
TEXT_SELECT_LINE_START       :: keymap.Command(0x0217)
TEXT_SELECT_LINE_END         :: keymap.Command(0x0218)
TEXT_SELECT_UP               :: keymap.Command(0x0219) // single-line field: select to start
TEXT_SELECT_DOWN             :: keymap.Command(0x021A) // single-line field: select to end
TEXT_SELECT_ALL              :: keymap.Command(0x021B)

// Deletion commands.
TEXT_DELETE_BACK             :: keymap.Command(0x0221)
TEXT_DELETE_FORWARD          :: keymap.Command(0x0222)
TEXT_DELETE_WORD_START_LEFT  :: keymap.Command(0x0223)
TEXT_DELETE_WORD_START_RIGHT :: keymap.Command(0x0224)
TEXT_DELETE_WORD_END_RIGHT   :: keymap.Command(0x0225)
TEXT_DELETE_TO_LINE_START    :: keymap.Command(0x0226)
TEXT_DELETE_TO_LINE_END      :: keymap.Command(0x0227)

// History & clipboard commands.
TEXT_UNDO  :: keymap.Command(0x0231)
TEXT_REDO  :: keymap.Command(0x0232)
TEXT_CUT   :: keymap.Command(0x0233)
TEXT_COPY  :: keymap.Command(0x0234)
TEXT_PASTE :: keymap.Command(0x0235)

@(private)
TEXT_COMMAND_IDS := [?]keymap.Command {
	TEXT_MOVE_LEFT,
	TEXT_MOVE_RIGHT,
	TEXT_MOVE_WORD_START_LEFT,
	TEXT_MOVE_WORD_START_RIGHT,
	TEXT_MOVE_WORD_END_LEFT,
	TEXT_MOVE_WORD_END_RIGHT,
	TEXT_MOVE_LINE_START,
	TEXT_MOVE_LINE_END,
	TEXT_MOVE_UP,
	TEXT_MOVE_DOWN,
	TEXT_SCROLL_TO_START,
	TEXT_SCROLL_TO_END,
	TEXT_SELECT_LEFT,
	TEXT_SELECT_RIGHT,
	TEXT_SELECT_WORD_START_LEFT,
	TEXT_SELECT_WORD_START_RIGHT,
	TEXT_SELECT_WORD_END_LEFT,
	TEXT_SELECT_WORD_END_RIGHT,
	TEXT_SELECT_LINE_START,
	TEXT_SELECT_LINE_END,
	TEXT_SELECT_UP,
	TEXT_SELECT_DOWN,
	TEXT_SELECT_ALL,
	TEXT_DELETE_BACK,
	TEXT_DELETE_FORWARD,
	TEXT_DELETE_WORD_START_LEFT,
	TEXT_DELETE_WORD_START_RIGHT,
	TEXT_DELETE_WORD_END_RIGHT,
	TEXT_DELETE_TO_LINE_START,
	TEXT_DELETE_TO_LINE_END,
	TEXT_UNDO,
	TEXT_REDO,
	TEXT_CUT,
	TEXT_COPY,
	TEXT_PASTE,
}

// text_commands_register registers SCOPE_TEXT_FIELD ("text_field") and every
// text-editing Command on km. Call before keymap.keymap_build when using
// text_field or text_keys.
text_commands_register :: proc(km: ^keymap.Keymap) {
	keymap.scope_register(km, SCOPE_TEXT_FIELD, "text_field")

	keymap.command_register(km, TEXT_MOVE_LEFT, {name = "text.move_left", repeat = true})
	keymap.command_register(km, TEXT_MOVE_RIGHT, {name = "text.move_right", repeat = true})
	keymap.command_register(km, TEXT_MOVE_WORD_START_LEFT, {name = "text.move_word_start_left", repeat = true})
	keymap.command_register(km, TEXT_MOVE_WORD_START_RIGHT, {name = "text.move_word_start_right", repeat = true})
	keymap.command_register(km, TEXT_MOVE_WORD_END_LEFT, {name = "text.move_word_end_left", repeat = true})
	keymap.command_register(km, TEXT_MOVE_WORD_END_RIGHT, {name = "text.move_word_end_right", repeat = true})
	keymap.command_register(km, TEXT_MOVE_LINE_START, {name = "text.move_line_start", repeat = true})
	keymap.command_register(km, TEXT_MOVE_LINE_END, {name = "text.move_line_end", repeat = true})
	keymap.command_register(km, TEXT_MOVE_UP, {name = "text.move_up", repeat = true})
	keymap.command_register(km, TEXT_MOVE_DOWN, {name = "text.move_down", repeat = true})
	keymap.command_register(km, TEXT_SCROLL_TO_START, {name = "text.scroll_to_start", repeat = true})
	keymap.command_register(km, TEXT_SCROLL_TO_END, {name = "text.scroll_to_end", repeat = true})

	keymap.command_register(km, TEXT_SELECT_LEFT, {name = "text.select_left", repeat = true})
	keymap.command_register(km, TEXT_SELECT_RIGHT, {name = "text.select_right", repeat = true})
	keymap.command_register(km, TEXT_SELECT_WORD_START_LEFT, {name = "text.select_word_start_left", repeat = true})
	keymap.command_register(km, TEXT_SELECT_WORD_START_RIGHT, {name = "text.select_word_start_right", repeat = true})
	keymap.command_register(km, TEXT_SELECT_WORD_END_LEFT, {name = "text.select_word_end_left", repeat = true})
	keymap.command_register(km, TEXT_SELECT_WORD_END_RIGHT, {name = "text.select_word_end_right", repeat = true})
	keymap.command_register(km, TEXT_SELECT_LINE_START, {name = "text.select_line_start", repeat = true})
	keymap.command_register(km, TEXT_SELECT_LINE_END, {name = "text.select_line_end", repeat = true})
	keymap.command_register(km, TEXT_SELECT_UP, {name = "text.select_up", repeat = true})
	keymap.command_register(km, TEXT_SELECT_DOWN, {name = "text.select_down", repeat = true})
	keymap.command_register(km, TEXT_SELECT_ALL, {name = "text.select_all", repeat = false})

	keymap.command_register(km, TEXT_DELETE_BACK, {name = "text.delete_back", repeat = true})
	keymap.command_register(km, TEXT_DELETE_FORWARD, {name = "text.delete_forward", repeat = true})
	keymap.command_register(km, TEXT_DELETE_WORD_START_LEFT, {name = "text.delete_word_start_left", repeat = true})
	keymap.command_register(km, TEXT_DELETE_WORD_START_RIGHT, {name = "text.delete_word_start_right", repeat = true})
	keymap.command_register(km, TEXT_DELETE_WORD_END_RIGHT, {name = "text.delete_word_end_right", repeat = true})
	keymap.command_register(km, TEXT_DELETE_TO_LINE_START, {name = "text.delete_to_line_start", repeat = true})
	keymap.command_register(km, TEXT_DELETE_TO_LINE_END, {name = "text.delete_to_line_end", repeat = true})

	keymap.command_register(km, TEXT_UNDO, {name = "text.undo", repeat = true})
	keymap.command_register(km, TEXT_REDO, {name = "text.redo", repeat = true})
	keymap.command_register(km, TEXT_CUT, {name = "text.cut", repeat = false})
	keymap.command_register(km, TEXT_COPY, {name = "text.copy", repeat = false})
	keymap.command_register(km, TEXT_PASTE, {name = "text.paste", repeat = true})
}

@(private)
text_commands_registered :: proc "contextless" (km: ^keymap.Keymap) -> bool {
	if km == nil do return false
	if _, ok := keymap.scope_name(km, SCOPE_TEXT_FIELD); !ok do return false
	for id in TEXT_COMMAND_IDS {
		if !keymap.command_registered(km, id) do return false
	}
	return true
}

// macOS Default text-field bindings:
//   - Movement/deletion: /System/Library/Frameworks/AppKit.framework/Resources/StandardKeyBinding.dict
//     (macOS 27.2.1, build 26B131).
//   - Edit menu shortcuts (Select All, Cut, Copy, Paste, Undo, Redo): Apple HIG Keyboards
//     (https://developer.apple.com/design/human-interface-guidelines/keyboards).
TEXT_KEYS_MAC := []keymap.Binding_Spec {
	// Movement (StandardKeyBinding.dict)
	{seq = "left",        command = TEXT_MOVE_LEFT,            scope = SCOPE_TEXT_FIELD}, // '\uf702' => moveLeft:
	{seq = "right",       command = TEXT_MOVE_RIGHT,           scope = SCOPE_TEXT_FIELD}, // '\uf703' => moveRight:
	{seq = "alt+left",    command = TEXT_MOVE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD}, // '~\uf702' => moveWordLeft:
	{seq = "alt+right",   command = TEXT_MOVE_WORD_END_RIGHT,  scope = SCOPE_TEXT_FIELD}, // '~\uf703' => moveWordRight:
	{seq = "cmd+left",    command = TEXT_MOVE_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '@\uf702' => moveToLeftEndOfLine:
	{seq = "cmd+right",   command = TEXT_MOVE_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '@\uf703' => moveToRightEndOfLine:
	{seq = "ctrl+left",   command = TEXT_MOVE_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '^\uf702' => moveToLeftEndOfLine:
	{seq = "ctrl+right",  command = TEXT_MOVE_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '^\uf703' => moveToRightEndOfLine:
	{seq = "ctrl+a",      command = TEXT_MOVE_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '^a' => moveToBeginningOfParagraph:
	{seq = "ctrl+e",      command = TEXT_MOVE_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '^e' => moveToEndOfParagraph:
	{seq = "ctrl+b",      command = TEXT_MOVE_LEFT,            scope = SCOPE_TEXT_FIELD}, // '^b' => moveBackward:
	{seq = "ctrl+f",      command = TEXT_MOVE_RIGHT,           scope = SCOPE_TEXT_FIELD}, // '^f' => moveForward:
	{seq = "up",          command = TEXT_MOVE_UP,              scope = SCOPE_TEXT_FIELD}, // '\uf700' => moveUp: (single-line: to start)
	{seq = "down",        command = TEXT_MOVE_DOWN,            scope = SCOPE_TEXT_FIELD}, // '\uf701' => moveDown: (single-line: to end)
	{seq = "cmd+up",      command = TEXT_MOVE_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '@\uf700' => moveToBeginningOfDocument:
	{seq = "cmd+down",    command = TEXT_MOVE_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '@\uf701' => moveToEndOfDocument:
	{seq = "home",        command = TEXT_SCROLL_TO_START,      scope = SCOPE_TEXT_FIELD}, // '\uf729' => scrollToBeginningOfDocument:
	{seq = "end",         command = TEXT_SCROLL_TO_END,        scope = SCOPE_TEXT_FIELD}, // '\uf72b' => scrollToEndOfDocument:

	// Selection (StandardKeyBinding.dict + Apple HIG)
	{seq = "shift+left",       command = TEXT_SELECT_LEFT,            scope = SCOPE_TEXT_FIELD}, // '$\uf702' => moveLeftAndModifySelection:
	{seq = "shift+right",      command = TEXT_SELECT_RIGHT,           scope = SCOPE_TEXT_FIELD}, // '$\uf703' => moveRightAndModifySelection:
	{seq = "shift+alt+left",   command = TEXT_SELECT_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD}, // '~$\uf702' => moveWordLeftAndModifySelection:
	{seq = "shift+alt+right",  command = TEXT_SELECT_WORD_END_RIGHT,  scope = SCOPE_TEXT_FIELD}, // '~$\uf703' => moveWordRightAndModifySelection:
	{seq = "shift+cmd+left",   command = TEXT_SELECT_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '@$\uf702' => moveToLeftEndOfLineAndModifySelection:
	{seq = "shift+cmd+right",  command = TEXT_SELECT_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '@$\uf703' => moveToRightEndOfLineAndModifySelection:
	{seq = "shift+ctrl+left",  command = TEXT_SELECT_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '^$\uf702' => moveToLeftEndOfLineAndModifySelection:
	{seq = "shift+ctrl+right", command = TEXT_SELECT_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '^$\uf703' => moveToRightEndOfLineAndModifySelection:
	{seq = "shift+up",         command = TEXT_SELECT_UP,              scope = SCOPE_TEXT_FIELD}, // '$\uf700' => moveUpAndModifySelection:
	{seq = "shift+down",       command = TEXT_SELECT_DOWN,            scope = SCOPE_TEXT_FIELD}, // '$\uf701' => moveDownAndModifySelection:
	{seq = "shift+cmd+up",     command = TEXT_SELECT_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '@$\uf700' => moveToBeginningOfDocumentAndModifySelection:
	{seq = "shift+cmd+down",   command = TEXT_SELECT_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '@$\uf701' => moveToEndOfDocumentAndModifySelection:
	{seq = "shift+home",       command = TEXT_SELECT_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '$\uf729' => moveToBeginningOfDocumentAndModifySelection:
	{seq = "shift+end",        command = TEXT_SELECT_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '$\uf72b' => moveToEndOfDocumentAndModifySelection:
	{seq = "shift+ctrl+a",     command = TEXT_SELECT_LINE_START,      scope = SCOPE_TEXT_FIELD}, // '^A' => moveToBeginningOfParagraphAndModifySelection:
	{seq = "shift+ctrl+e",     command = TEXT_SELECT_LINE_END,        scope = SCOPE_TEXT_FIELD}, // '^E' => moveToEndOfParagraphAndModifySelection:
	{seq = "shift+ctrl+b",     command = TEXT_SELECT_LEFT,            scope = SCOPE_TEXT_FIELD}, // '^B' => moveBackwardAndModifySelection:
	{seq = "shift+ctrl+f",     command = TEXT_SELECT_RIGHT,           scope = SCOPE_TEXT_FIELD}, // '^F' => moveForwardAndModifySelection:
	{seq = "cmd+a",            command = TEXT_SELECT_ALL,             scope = SCOPE_TEXT_FIELD}, // Apple HIG: "Command-A | Select all characters in a text field."

	// Deletion (StandardKeyBinding.dict)
	{seq = "backspace",     command = TEXT_DELETE_BACK,            scope = SCOPE_TEXT_FIELD}, // '\x7f' / '\x08' => deleteBackward:
	{seq = "ctrl+h",        command = TEXT_DELETE_BACK,            scope = SCOPE_TEXT_FIELD}, // '^h' => deleteBackward:
	{seq = "delete",        command = TEXT_DELETE_FORWARD,         scope = SCOPE_TEXT_FIELD}, // '\uf728' => deleteForward:
	{seq = "ctrl+d",        command = TEXT_DELETE_FORWARD,         scope = SCOPE_TEXT_FIELD}, // '^d' => deleteForward:
	{seq = "alt+backspace", command = TEXT_DELETE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD}, // '~\x7f' => deleteWordBackward:
	{seq = "alt+delete",    command = TEXT_DELETE_WORD_END_RIGHT,  scope = SCOPE_TEXT_FIELD}, // '~\uf728' => deleteWordForward:
	{seq = "cmd+backspace", command = TEXT_DELETE_TO_LINE_START,   scope = SCOPE_TEXT_FIELD}, // '@\x7f' => deleteToBeginningOfLine:
	{seq = "ctrl+k",        command = TEXT_DELETE_TO_LINE_END,     scope = SCOPE_TEXT_FIELD}, // '^k' => deleteToEndOfParagraph:

	// Undo/Redo & Clipboard (Apple HIG Keyboards)
	{seq = "cmd+z",       command = TEXT_UNDO,  scope = SCOPE_TEXT_FIELD}, // Apple HIG: "Command-Z | Undo the previous operation."
	{seq = "shift+cmd+z", command = TEXT_REDO,  scope = SCOPE_TEXT_FIELD}, // Apple HIG: "Shift-Command-Z | Redo"
	{seq = "cmd+x",       command = TEXT_CUT,   scope = SCOPE_TEXT_FIELD}, // Apple HIG: "Command-X | Remove the selection and store on the Clipboard."
	{seq = "cmd+c",       command = TEXT_COPY,  scope = SCOPE_TEXT_FIELD}, // Apple HIG: "Command-C | Copy the selection to the Clipboard."
	{seq = "cmd+v",       command = TEXT_PASTE, scope = SCOPE_TEXT_FIELD}, // Apple HIG: "Command-V | Paste the Clipboard contents at the insertion point."
}

// Windows Default text-field bindings:
// Microsoft "Keyboard shortcuts in Windows" text-editing table
// (https://support.microsoft.com/en-us/windows/keyboard-shortcuts-in-windows-dcc61a57-8ff0-cffe-9796-cb9706c75eec).
TEXT_KEYS_WINDOWS := []keymap.Binding_Spec {
	// Movement
	{seq = "left",       command = TEXT_MOVE_LEFT,             scope = SCOPE_TEXT_FIELD}, // Move cursor left one character
	{seq = "right",      command = TEXT_MOVE_RIGHT,            scope = SCOPE_TEXT_FIELD}, // Move cursor right one character
	{seq = "ctrl+left",  command = TEXT_MOVE_WORD_START_LEFT,  scope = SCOPE_TEXT_FIELD}, // "Move the cursor backward to the beginning of the previous word"
	{seq = "ctrl+right", command = TEXT_MOVE_WORD_START_RIGHT, scope = SCOPE_TEXT_FIELD}, // "Move the cursor forward to the beginning of the next word"
	{seq = "home",       command = TEXT_MOVE_LINE_START,       scope = SCOPE_TEXT_FIELD}, // "Move the cursor to the beginning of the current line"
	{seq = "end",        command = TEXT_MOVE_LINE_END,         scope = SCOPE_TEXT_FIELD}, // "Move the cursor to the end of the current line"
	{seq = "ctrl+home",  command = TEXT_MOVE_LINE_START,       scope = SCOPE_TEXT_FIELD}, // "Move the cursor to the beginning of the document"
	{seq = "ctrl+end",   command = TEXT_MOVE_LINE_END,         scope = SCOPE_TEXT_FIELD}, // "Move the cursor to the end of the document"

	// Selection
	{seq = "shift+left",       command = TEXT_SELECT_LEFT,             scope = SCOPE_TEXT_FIELD},
	{seq = "shift+right",      command = TEXT_SELECT_RIGHT,            scope = SCOPE_TEXT_FIELD},
	{seq = "ctrl+shift+left",  command = TEXT_SELECT_WORD_START_LEFT,  scope = SCOPE_TEXT_FIELD},
	{seq = "ctrl+shift+right", command = TEXT_SELECT_WORD_START_RIGHT, scope = SCOPE_TEXT_FIELD},
	{seq = "shift+home",       command = TEXT_SELECT_LINE_START,       scope = SCOPE_TEXT_FIELD},
	{seq = "shift+end",        command = TEXT_SELECT_LINE_END,         scope = SCOPE_TEXT_FIELD},
	{seq = "ctrl+shift+home",  command = TEXT_SELECT_LINE_START,       scope = SCOPE_TEXT_FIELD},
	{seq = "ctrl+shift+end",   command = TEXT_SELECT_LINE_END,         scope = SCOPE_TEXT_FIELD},
	{seq = "ctrl+a",           command = TEXT_SELECT_ALL,              scope = SCOPE_TEXT_FIELD}, // "Select all text"

	// Deletion
	{seq = "backspace",       command = TEXT_DELETE_BACK,             scope = SCOPE_TEXT_FIELD}, // "Delete characters to the left of the cursor"
	{seq = "shift+backspace", command = TEXT_DELETE_BACK,             scope = SCOPE_TEXT_FIELD},
	{seq = "delete",          command = TEXT_DELETE_FORWARD,          scope = SCOPE_TEXT_FIELD}, // "Delete characters to the right of the cursor"
	{seq = "ctrl+backspace",  command = TEXT_DELETE_WORD_START_LEFT,  scope = SCOPE_TEXT_FIELD}, // "Delete words to the left of the cursor"
	{seq = "ctrl+delete",     command = TEXT_DELETE_WORD_START_RIGHT, scope = SCOPE_TEXT_FIELD}, // "Delete words to the right of the cursor"

	// Undo/Redo & Clipboard
	{seq = "ctrl+z",       command = TEXT_UNDO,  scope = SCOPE_TEXT_FIELD}, // "Undo the last action"
	{seq = "ctrl+y",       command = TEXT_REDO,  scope = SCOPE_TEXT_FIELD}, // "Redo an action"
	{seq = "ctrl+x",       command = TEXT_CUT,   scope = SCOPE_TEXT_FIELD}, // "Cut the selected text"
	{seq = "shift+delete", command = TEXT_CUT,   scope = SCOPE_TEXT_FIELD}, // Windows/CUA Cut
	{seq = "ctrl+c",       command = TEXT_COPY,  scope = SCOPE_TEXT_FIELD}, // "Copy the selected text"
	{seq = "ctrl+insert",  command = TEXT_COPY,  scope = SCOPE_TEXT_FIELD}, // "Ctrl + C or Ctrl + Insert: Copy the selected text"
	{seq = "ctrl+v",       command = TEXT_PASTE, scope = SCOPE_TEXT_FIELD}, // "Paste the selected text"
	{seq = "shift+insert", command = TEXT_PASTE, scope = SCOPE_TEXT_FIELD}, // "Ctrl + V or Shift + Insert: Paste the selected text"
}

// Linux Default text-field bindings:
// GTK4 gtk/gtktext.c (GNOME/gtk commit 1e40065f6810, gtk_text_class_init lines 1440-1647).
TEXT_KEYS_LINUX := []keymap.Binding_Spec {
	// Movement (add_move_binding, gtktext.c:1440-1462)
	{seq = "left",       command = TEXT_MOVE_LEFT,            scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_VISUAL_POSITIONS -1 (line 1443)
	{seq = "right",      command = TEXT_MOVE_RIGHT,           scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_VISUAL_POSITIONS 1 (line 1440)
	{seq = "ctrl+left",  command = TEXT_MOVE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_WORDS -1, is_word_start (line 1449)
	{seq = "ctrl+right", command = TEXT_MOVE_WORD_END_RIGHT,  scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_WORDS 1, is_word_end (line 1446)
	{seq = "home",       command = TEXT_MOVE_LINE_START,      scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_DISPLAY_LINE_ENDS -1 (line 1452)
	{seq = "end",        command = TEXT_MOVE_LINE_END,        scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_DISPLAY_LINE_ENDS 1 (line 1455)
	{seq = "ctrl+home",  command = TEXT_MOVE_LINE_START,      scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_BUFFER_ENDS -1 (line 1458)
	{seq = "ctrl+end",   command = TEXT_MOVE_LINE_END,        scope = SCOPE_TEXT_FIELD}, // GTK_MOVEMENT_BUFFER_ENDS 1 (line 1461)

	// Selection (add_move_binding Shift variants + gtk_text_select_all)
	{seq = "shift+left",       command = TEXT_SELECT_LEFT,            scope = SCOPE_TEXT_FIELD}, // line 1443 + GDK_SHIFT_MASK
	{seq = "shift+right",      command = TEXT_SELECT_RIGHT,           scope = SCOPE_TEXT_FIELD}, // line 1440 + GDK_SHIFT_MASK
	{seq = "ctrl+shift+left",  command = TEXT_SELECT_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD}, // line 1449 + GDK_SHIFT_MASK
	{seq = "ctrl+shift+right", command = TEXT_SELECT_WORD_END_RIGHT,  scope = SCOPE_TEXT_FIELD}, // line 1446 + GDK_SHIFT_MASK
	{seq = "shift+home",       command = TEXT_SELECT_LINE_START,      scope = SCOPE_TEXT_FIELD}, // line 1452 + GDK_SHIFT_MASK
	{seq = "shift+end",        command = TEXT_SELECT_LINE_END,        scope = SCOPE_TEXT_FIELD}, // line 1455 + GDK_SHIFT_MASK
	{seq = "ctrl+shift+home",  command = TEXT_SELECT_LINE_START,      scope = SCOPE_TEXT_FIELD}, // line 1458 + GDK_SHIFT_MASK
	{seq = "ctrl+shift+end",   command = TEXT_SELECT_LINE_END,        scope = SCOPE_TEXT_FIELD}, // line 1461 + GDK_SHIFT_MASK
	{seq = "ctrl+a",           command = TEXT_SELECT_ALL,             scope = SCOPE_TEXT_FIELD}, // gtk_text_select_all (line 1492)

	// Deletion (gtktext.c:1525-1566)
	{seq = "backspace",       command = TEXT_DELETE_BACK,            scope = SCOPE_TEXT_FIELD}, // backspace (line 1531)
	{seq = "shift+backspace", command = TEXT_DELETE_BACK,            scope = SCOPE_TEXT_FIELD}, // backspace (line 1542)
	{seq = "delete",          command = TEXT_DELETE_FORWARD,         scope = SCOPE_TEXT_FIELD}, // GTK_DELETE_CHARS 1 (line 1526)
	{seq = "ctrl+backspace",  command = TEXT_DELETE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD}, // GTK_DELETE_WORD_ENDS -1 (line 1564)
	{seq = "ctrl+delete",     command = TEXT_DELETE_WORD_END_RIGHT,  scope = SCOPE_TEXT_FIELD}, // GTK_DELETE_WORD_ENDS 1 (line 1560)
	{seq = "ctrl+u",          command = TEXT_DELETE_TO_LINE_START,   scope = SCOPE_TEXT_FIELD}, // GTK_DELETE_PARAGRAPH_ENDS -1 (line 1536)

	// Undo/Redo & Clipboard (gtktext.c:1588-1647)
	{seq = "ctrl+z",       command = TEXT_UNDO,  scope = SCOPE_TEXT_FIELD}, // text.undo (line 1637)
	{seq = "ctrl+y",       command = TEXT_REDO,  scope = SCOPE_TEXT_FIELD}, // text.redo (line 1640)
	{seq = "ctrl+shift+z", command = TEXT_REDO,  scope = SCOPE_TEXT_FIELD}, // text.redo (line 1643)
	{seq = "ctrl+x",       command = TEXT_CUT,   scope = SCOPE_TEXT_FIELD}, // cut-clipboard (line 1588)
	{seq = "shift+delete", command = TEXT_CUT,   scope = SCOPE_TEXT_FIELD}, // cut-clipboard (line 1598)
	{seq = "ctrl+c",       command = TEXT_COPY,  scope = SCOPE_TEXT_FIELD}, // copy-clipboard (line 1591)
	{seq = "ctrl+insert",  command = TEXT_COPY,  scope = SCOPE_TEXT_FIELD}, // copy-clipboard (line 1601)
	{seq = "ctrl+v",       command = TEXT_PASTE, scope = SCOPE_TEXT_FIELD}, // paste-clipboard (line 1594)
	{seq = "shift+insert", command = TEXT_PASTE, scope = SCOPE_TEXT_FIELD}, // paste-clipboard (line 1604)
}

// text_keys returns the Default text-field keymap bindings for platform p.
text_keys :: proc(p: keymap.Platform) -> []keymap.Binding_Spec {
	switch p {
	case .Mac:
		return TEXT_KEYS_MAC
	case .Windows:
		return TEXT_KEYS_WINDOWS
	case .Linux:
		return TEXT_KEYS_LINUX
	}
	return nil
}
