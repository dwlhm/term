package platform_window

import "core:testing"
import "core:unicode/utf8"
import keymap "../../../packages/keymap"

@(private = "file")
_rune_str :: proc(r: rune, buf: ^[4]u8) -> string {
	enc, sz := utf8.encode_rune(r)
	copy(buf[:sz], enc[:sz])
	return string(buf[:sz])
}

@test
test_darwin_menu_key_equivalent :: proc(t: ^testing.T) {
	Case :: struct {
		name:      string,
		spec:      string,
		want_rune: rune,
		want_mask: uint,
		want_ok:   bool,
	}

	cases := [?]Case{
		// Basic letters & modifiers
		{"cmd+t",                  "cmd+t",                  't',         DARWIN_MOD_COMMAND, true},
		{"shift+cmd+w lowercase",  "shift+cmd+w",            'w',         DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"opt+cmd+b",              "alt+cmd+b",              'b',         DARWIN_MOD_OPTION | DARWIN_MOD_COMMAND, true},
		{"ctrl+cmd+f",             "ctrl+cmd+f",             'f',         DARWIN_MOD_CONTROL | DARWIN_MOD_COMMAND, true},
		{"all four modifiers",     "ctrl+alt+shift+cmd+x",   'x',         DARWIN_MOD_CONTROL | DARWIN_MOD_OPTION | DARWIN_MOD_SHIFT | DARWIN_MOD_COMMAND, true},
		{"digit with cmd",         "cmd+1",                  '1',         DARWIN_MOD_COMMAND, true},
		{"punctuation shift+cmd",  "shift+cmd+period",       '.',         DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"bracket cmd",            "cmd+rightbracket",       ']',         DARWIN_MOD_COMMAND, true},

		// C0 control & DEL (NSText.h)
		{"cmd+backspace",          "cmd+backspace",          rune(0x0008), DARWIN_MOD_COMMAND, true},
		{"ctrl+tab",               "ctrl+tab",               rune(0x0009), DARWIN_MOD_CONTROL, true},
		{"shift+cmd+return",       "shift+cmd+return",       rune(0x000d), DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"shift+cmd+kp_enter",     "shift+cmd+kp_enter",     rune(0x0003), DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"cmd+delete",             "cmd+delete",             rune(0x007f), DARWIN_MOD_COMMAND, true},

		// Arrows (NSEvent.h NS*ArrowFunctionKey)
		{"shift+up",               "shift+up",               rune(0xF700), DARWIN_MOD_SHIFT, true},
		{"shift+down",             "shift+down",             rune(0xF701), DARWIN_MOD_SHIFT, true},
		{"opt+shift+left",         "alt+shift+left",         rune(0xF702), DARWIN_MOD_OPTION | DARWIN_MOD_SHIFT, true},
		{"cmd+shift+right",        "cmd+shift+right",        rune(0xF703), DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},

		// Function keys (NSEvent.h NS*FunctionKey)
		{"f1 no mods",             "f1",                     rune(0xF704), 0, true},
		{"f11 no mods",            "f11",                    rune(0xF70E), 0, true},
		{"cmd+f12",                "cmd+f12",                rune(0xF70F), DARWIN_MOD_COMMAND, true},
		{"f13",                    "f13",                    rune(0xF710), 0, true},
		{"f24",                    "f24",                    rune(0xF71B), 0, true},

		// Navigation keys (NSEvent.h)
		{"shift+home",             "shift+home",             rune(0xF729), DARWIN_MOD_SHIFT, true},
		{"shift+end",              "shift+end",              rune(0xF72B), DARWIN_MOD_SHIFT, true},
		{"shift+pageup",           "shift+pageup",           rune(0xF72C), DARWIN_MOD_SHIFT, true},
		{"shift+pagedown",         "shift+pagedown",         rune(0xF72D), DARWIN_MOD_SHIFT, true},

		// Multi-chord cannot be represented in NSMenuItem -> none
		{"multi-chord two",        "cmd+k cmd+s",            0,            0, false},
		{"multi-chord three",      "ctrl+x ctrl+c ctrl+q",   0,            0, false},
	}

	for tc in cases {
		seq, perr := keymap.chord_parse(tc.spec, .Mac)
		testing.expectf(t, perr.kind == .None, "%s: chord_parse(%q) failed: %v", tc.name, tc.spec, perr.kind)

		buf: [8]u8
		key_eq, mask, ok := darwin_menu_key_equivalent(seq, &buf)
		testing.expectf(t, ok == tc.want_ok, "%s: ok=%v, want %v", tc.name, ok, tc.want_ok)
		if tc.want_ok {
			want_buf: [4]u8
			want_str := _rune_str(tc.want_rune, &want_buf)
			testing.expectf(t, key_eq == want_str, "%s: key_equiv=%q, want %q", tc.name, key_eq, want_str)
			testing.expectf(t, mask == tc.want_mask, "%s: mod_mask=0x%x, want 0x%x", tc.name, mask, tc.want_mask)
		} else {
			testing.expectf(t, key_eq == "" && mask == 0, "%s: failed case must return empty/zero", tc.name)
		}
	}

	// Empty sequence -> none.
	buf: [8]u8
	key_eq, mask, ok := darwin_menu_key_equivalent({}, &buf)
	testing.expect(t, !ok && key_eq == "" && mask == 0, "empty sequence produces no key equivalent")

	// Unknown / modifier key -> none.
	unk_seq := keymap.Sequence{chords = {0 = {key = keymap.K_UNKNOWN, mods = {.Super}}}, len = 1}
	key_eq, mask, ok = darwin_menu_key_equivalent(unk_seq, &buf)
	testing.expect(t, !ok && key_eq == "" && mask == 0, "unknown key produces no key equivalent")

	mod_seq := keymap.Sequence{chords = {0 = {key = keymap.K_LCTRL, mods = {.Super}}}, len = 1}
	key_eq, mask, ok = darwin_menu_key_equivalent(mod_seq, &buf)
	testing.expect(t, !ok && key_eq == "" && mask == 0, "modifier key produces no key equivalent")
}

when ODIN_OS == .Darwin {
	@(require) foreign import AppKit "system:AppKit.framework"

	@(test)
	test_darwin_main_menu_key_equivalent_does_not_double_fire :: proc(t: ^testing.T) {
		cls_app := objc_getClass("NSApplication")
		cls_menu := objc_getClass("NSMenu")
		cls_item := objc_getClass("NSMenuItem")
		cls_event := objc_getClass("NSEvent")
		testing.expect(t, cls_app != nil && cls_menu != nil && cls_item != nil && cls_event != nil, "AppKit classes available")
		if cls_app == nil || cls_menu == nil || cls_item == nil || cls_event == nil do return

		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		sel_shared := sel_registerName("sharedApplication")
		imp_shared := class_getMethodImplementation(object_getClass(id(cls_app)), sel_shared)
		_ = (Get_Obj_Proc(imp_shared))(id(cls_app), sel_shared)

		PerformKeyEquiv_Proc :: #type proc "c" (target: id, sel: SEL, ev: id) -> BOOL
		PerformActionAt_Proc :: #type proc "c" (target: id, sel: SEL, idx: int)
		KeyEvent_Proc :: #type proc "c" (
			cls: Class,
			sel: SEL,
			type: uint,
			location: [2]f64,
			flags: uint,
			timestamp: f64,
			window_number: int,
			ctx: rawptr,
			chars: id,
			unmod_chars: id,
			is_repeat: BOOL,
			key_code: u16,
		) -> id

		cmd_v, perr_v := keymap.chord_parse("cmd+v", .Mac)
		testing.expect_value(t, perr_v.kind, keymap.Parse_Error_Kind.None)
		cmd_f, perr_f := keymap.chord_parse("cmd+f", .Mac)
		testing.expect_value(t, perr_f.kind, keymap.Parse_Error_Kind.None)

		PASTE_TAG :: 202
		FIND_TAG  :: 203
		edit_items := [?]Platform_Menu_Item{
			{title = "Paste", binding = cmd_v, enabled = true, action_tag = PASTE_TAG},
			{title = "Find…", binding = cmd_f, enabled = true, action_tag = FIND_TAG},
		}

		edit_sub := _darwin_build_section_submenu(cls_item, {title = "Edit", items = edit_items[:]}, _get_menu_handler(), sel_registerName("onMainMenuItemClicked:"))
		testing.expect(t, edit_sub != nil, "Edit submenu created")
		if edit_sub == nil do return
		defer {
			sel_release := sel_registerName("release")
			if imp_rel := class_getMethodImplementation(object_getClass(edit_sub), sel_release); imp_rel != nil {
				(Release_Proc(imp_rel))(edit_sub, sel_release)
			}
		}
		cls_sub := object_getClass(edit_sub)

		// Wrap Edit inside a parent NSMenu just like NSApp.mainMenu does, so we verify
		// parent-menu performKeyEquivalent: traversal as well as direct submenu calls.
		Alloc_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
		Init_Title_Proc :: #type proc "c" (target: id, sel: SEL, title: id) -> id
		Init_Item_Proc :: #type proc "c" (target: id, sel: SEL, title: id, action: SEL, keyEq: id) -> id
		Set_Obj_Proc :: #type proc "c" (target: id, sel: SEL, obj: id)
		AddItem_Proc :: #type proc "c" (target: id, sel: SEL, item: id)
		sel_alloc := sel_registerName("alloc")
		sel_initTitle := sel_registerName("initWithTitle:")
		sel_initItem := sel_registerName("initWithTitle:action:keyEquivalent:")
		sel_setSubmenu := sel_registerName("setSubmenu:")
		sel_addItem := sel_registerName("addItem:")
		sel_release := sel_registerName("release")
		cf_empty := CFStringCreateWithCString(nil, "", kCFStringEncodingUTF8)
		defer if cf_empty != nil do CFRelease(cf_empty)
		cf_edit := CFStringCreateWithCString(nil, "Edit", kCFStringEncodingUTF8)
		defer if cf_edit != nil do CFRelease(cf_edit)
		imp_m_alloc := class_getMethodImplementation(object_getClass(id(cls_menu)), sel_alloc)
		imp_m_init := class_getMethodImplementation(cls_menu, sel_initTitle)
		parent_menu := (Init_Title_Proc(imp_m_init))((Alloc_Proc(imp_m_alloc))(cls_menu, sel_alloc), sel_initTitle, id(cf_empty))
		testing.expect(t, parent_menu != nil, "parent NSMenu created")
		if parent_menu == nil do return
		defer {
			if imp_rel := class_getMethodImplementation(object_getClass(parent_menu), sel_release); imp_rel != nil {
				(Release_Proc(imp_rel))(parent_menu, sel_release)
			}
		}
		imp_i_alloc := class_getMethodImplementation(object_getClass(id(cls_item)), sel_alloc)
		imp_i_init := class_getMethodImplementation(cls_item, sel_initItem)
		top_item := (Init_Item_Proc(imp_i_init))((Alloc_Proc(imp_i_alloc))(cls_item, sel_alloc), sel_initItem, id(cf_edit), nil, id(cf_empty))
		imp_ss := class_getMethodImplementation(object_getClass(top_item), sel_setSubmenu)
		(Set_Obj_Proc(imp_ss))(top_item, sel_setSubmenu, edit_sub)
		imp_add := class_getMethodImplementation(object_getClass(parent_menu), sel_addItem)
		(AddItem_Proc(imp_add))(parent_menu, sel_addItem, top_item)
		if imp_rel := class_getMethodImplementation(object_getClass(top_item), sel_release); imp_rel != nil {
			(Release_Proc(imp_rel))(top_item, sel_release)
		}

		for platform_poll_main_menu_action() != 0 {}

		// 1. Pressing Cmd+V or Cmd+F triggers AppKit performKeyEquivalent: on mainMenu
		// AFTER SDL3 already queued SDL_EVENT_KEY_DOWN; Term's Edit submenu must decline
		// key equivalents so actions do not run twice.
		cf_v := CFStringCreateWithCString(nil, "v", kCFStringEncodingUTF8)
		defer if cf_v != nil do CFRelease(cf_v)
		cf_f := CFStringCreateWithCString(nil, "f", kCFStringEncodingUTF8)
		defer if cf_f != nil do CFRelease(cf_f)
		sel_keyEvent := sel_registerName("keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:")
		imp_keyEvent := class_getMethodImplementation(object_getClass(id(cls_event)), sel_keyEvent)
		ev_cmd_v := (KeyEvent_Proc(imp_keyEvent))(cls_event, sel_keyEvent, 10, {0, 0}, DARWIN_MOD_COMMAND, 0, 0, nil, id(cf_v), id(cf_v), false, 9)
		ev_cmd_f := (KeyEvent_Proc(imp_keyEvent))(cls_event, sel_keyEvent, 10, {0, 0}, DARWIN_MOD_COMMAND, 0, 0, nil, id(cf_f), id(cf_f), false, 3)
		testing.expect(t, ev_cmd_v != nil && ev_cmd_f != nil, "NSEvent key events created")

		sel_pke := sel_registerName("performKeyEquivalent:")
		imp_parent_pke := class_getMethodImplementation(object_getClass(parent_menu), sel_pke)
		testing.expect(t, !(PerformKeyEquiv_Proc(imp_parent_pke))(parent_menu, sel_pke, ev_cmd_v), "parent NSMenu must not claim Cmd+V via Edit submenu")
		testing.expect(t, !(PerformKeyEquiv_Proc(imp_parent_pke))(parent_menu, sel_pke, ev_cmd_f), "parent NSMenu must not claim Cmd+F via Edit submenu")
		imp_pke := class_getMethodImplementation(cls_sub, sel_pke)
		testing.expect(t, !(PerformKeyEquiv_Proc(imp_pke))(edit_sub, sel_pke, ev_cmd_v), "Edit submenu must not claim Cmd+V via performKeyEquivalent:")
		testing.expect(t, !(PerformKeyEquiv_Proc(imp_pke))(edit_sub, sel_pke, ev_cmd_f), "Edit submenu must not claim Cmd+F via performKeyEquivalent:")
		testing.expect_value(t, platform_poll_main_menu_action(), 0)

		// 2. Shortcut badge metadata on the NSMenuItem remains intact so the menu bar
		// still renders ⌘V.
		ItemAt_Proc :: #type proc "c" (target: id, sel: SEL, idx: int) -> id
		Get_Mask_Proc :: #type proc "c" (target: id, sel: SEL) -> uint
		sel_itemAt := sel_registerName("itemAtIndex:")
		imp_itemAt := class_getMethodImplementation(cls_sub, sel_itemAt)
		paste_item := (ItemAt_Proc(imp_itemAt))(edit_sub, sel_itemAt, 0)
		testing.expect(t, paste_item != nil, "Paste menu item exists")
		if paste_item != nil {
			sel_mask := sel_registerName("keyEquivalentModifierMask")
			imp_mask := class_getMethodImplementation(object_getClass(paste_item), sel_mask)
			testing.expect_value(t, (Get_Mask_Proc(imp_mask))(paste_item, sel_mask), DARWIN_MOD_COMMAND)
		}

		// 3. Clicking Edit -> Paste / Find (direct menu activation, not performKeyEquivalent:)
		// must still dispatch each tag once.
		sel_performAction := sel_registerName("performActionForItemAtIndex:")
		imp_perf := class_getMethodImplementation(cls_sub, sel_performAction)
		(PerformActionAt_Proc(imp_perf))(edit_sub, sel_performAction, 0)
		testing.expect_value(t, platform_poll_main_menu_action(), PASTE_TAG)
		(PerformActionAt_Proc(imp_perf))(edit_sub, sel_performAction, 1)
		testing.expect_value(t, platform_poll_main_menu_action(), FIND_TAG)
		testing.expect_value(t, platform_poll_main_menu_action(), 0)
	}

	@(test)
	test_darwin_main_menu_suppress_decision :: proc(t: ^testing.T) {
		NS_KEY_DOWN :: uint(10)
		NS_LEFT_MOUSE_UP :: uint(2)

		// KeyDown while SDL already queued SDL_EVENT_KEY_DOWN -> suppress duplicate
		// (protects App menu items like Settings Cmd+, and Reload Shift+Cmd+R).
		testing.expect(t, _darwin_should_suppress_main_menu_action(NS_KEY_DOWN, true))
		// KeyDown without a pending SDL keydown (e.g. menu bar navigation Return) -> allow.
		testing.expect(t, !_darwin_should_suppress_main_menu_action(NS_KEY_DOWN, false))
		// Mouse click -> always allow even if a keydown was queued concurrently.
		testing.expect(t, !_darwin_should_suppress_main_menu_action(NS_LEFT_MOUSE_UP, true))
		testing.expect(t, !_darwin_should_suppress_main_menu_action(NS_LEFT_MOUSE_UP, false))
		// Nil / unknown event (e.g. Accessibility / AppleScript) -> always allow.
		testing.expect(t, !_darwin_should_suppress_main_menu_action(0, true))
	}
}
