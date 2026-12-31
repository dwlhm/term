package platform_window

import "core:strings"
import "core:unicode/utf8"
import "vendor:sdl3"
import keymap "../../../packages/keymap"

// AppKit NSEventModifierFlags (AppKit/NSEvent.h, macOS SDK):
//   NSEventModifierFlagShift   = 1 << 17
//   NSEventModifierFlagControl = 1 << 18
//   NSEventModifierFlagOption  = 1 << 19
//   NSEventModifierFlagCommand = 1 << 20
DARWIN_MOD_SHIFT   :: uint(1 << 17)
DARWIN_MOD_CONTROL :: uint(1 << 18)
DARWIN_MOD_OPTION  :: uint(1 << 19)
DARWIN_MOD_COMMAND :: uint(1 << 20)

// AppKit special character constants (AppKit/NSText.h and AppKit/NSEvent.h, macOS SDK):
@(private = "file")
NS_ENTER_CHAR            :: rune(0x0003) // NSEnterCharacter
@(private = "file")
NS_BACKSPACE_CHAR        :: rune(0x0008) // NSBackspaceCharacter
@(private = "file")
NS_TAB_CHAR              :: rune(0x0009) // NSTabCharacter
@(private = "file")
NS_CARRIAGE_RETURN_CHAR  :: rune(0x000d) // NSCarriageReturnCharacter
@(private = "file")
NS_ESCAPE_CHAR           :: rune(0x001b)
@(private = "file")
NS_DELETE_CHAR           :: rune(0x007f) // NSDeleteCharacter
@(private = "file")
NS_UP_ARROW_KEY          :: rune(0xF700) // NSUpArrowFunctionKey
@(private = "file")
NS_DOWN_ARROW_KEY        :: rune(0xF701) // NSDownArrowFunctionKey
@(private = "file")
NS_LEFT_ARROW_KEY        :: rune(0xF702) // NSLeftArrowFunctionKey
@(private = "file")
NS_RIGHT_ARROW_KEY       :: rune(0xF703) // NSRightArrowFunctionKey
@(private = "file")
NS_F1_KEY                :: rune(0xF704) // NSF1FunctionKey .. NSF24FunctionKey (0xF71B)
@(private = "file")
NS_INSERT_KEY            :: rune(0xF727) // NSInsertFunctionKey
@(private = "file")
NS_HOME_KEY              :: rune(0xF729) // NSHomeFunctionKey
@(private = "file")
NS_END_KEY               :: rune(0xF72B) // NSEndFunctionKey
@(private = "file")
NS_PAGE_UP_KEY           :: rune(0xF72C) // NSPageUpFunctionKey
@(private = "file")
NS_PAGE_DOWN_KEY         :: rune(0xF72D) // NSPageDownFunctionKey
@(private = "file")
NS_PRINT_SCREEN_KEY      :: rune(0xF72E) // NSPrintScreenFunctionKey
@(private = "file")
NS_PAUSE_KEY             :: rune(0xF730) // NSPauseFunctionKey

// darwin_menu_key_equivalent converts a keymap.Sequence to an AppKit NSMenuItem
// (keyEquivalent, keyEquivalentModifierMask) pair.
//
// Apple NSMenuItem.keyEquivalentModifierMask documentation
// (developer.apple.com/documentation/appkit/nsmenuitem/keyequivalentmodifiermask):
//   "NSShiftKeyMask is a valid modifier for any key equivalent in mask. This
//   allows you to specify key-equivalents such as Command-Shift-1 that are
//   consistent across all keyboards. However, with a few exceptions (such as
//   the German 'ß' character), a lowercase character with NSShiftKeyMask is
//   interpreted the same as the uppercase character without that mask. For
//   example, Command-Shift-c and Command-C are considered to be identical key
//   equivalents."
// We therefore always emit lowercase key equivalents and set DARWIN_MOD_SHIFT
// explicitly in mod_mask.
//
// Apple NSMenuItem.keyEquivalent documentation
// (developer.apple.com/documentation/appkit/nsmenuitem/keyequivalent):
//   "If you want to specify the Backspace key as the key equivalent for a menu
//   item, use a single character string with NSBackspaceCharacter (defined in
//   NSText.h as 0x08) and for the Forward Delete key, use NSDeleteCharacter
//   (defined in NSText.h as 0x7F)."
// Arrows, navigation keys, and F1..F24 use the NS*FunctionKey Unicode Private
// Use Area code points (0xF700..0xF730) from AppKit/NSEvent.h.
//
// Multi-chord sequences (seq.len > 1) cannot be represented by NSMenuItem
// (which accepts a single keyEquivalent + modifier mask), so they return
// ok = false and the menu item shows no key equivalent.
darwin_menu_key_equivalent :: proc(seq: keymap.Sequence, buf: ^[8]u8) -> (key_equiv: string, mod_mask: uint, ok: bool) {
	if seq.len != 1 || buf == nil do return "", 0, false

	c := seq.chords[0]
	if c.key == keymap.K_UNKNOWN || keymap.key_is_modifier(c.key) do return "", 0, false

	r: rune
	switch c.key {
	case keymap.K_BACKSPACE:   r = NS_BACKSPACE_CHAR
	case keymap.K_TAB:         r = NS_TAB_CHAR
	case keymap.K_RETURN:      r = NS_CARRIAGE_RETURN_CHAR
	case keymap.K_KP_ENTER:    r = NS_ENTER_CHAR
	case keymap.K_ESCAPE:      r = NS_ESCAPE_CHAR
	case keymap.K_DELETE:      r = NS_DELETE_CHAR
	case keymap.K_UP:          r = NS_UP_ARROW_KEY
	case keymap.K_DOWN:        r = NS_DOWN_ARROW_KEY
	case keymap.K_LEFT:        r = NS_LEFT_ARROW_KEY
	case keymap.K_RIGHT:       r = NS_RIGHT_ARROW_KEY
	case keymap.K_INSERT:      r = NS_INSERT_KEY
	case keymap.K_HOME:        r = NS_HOME_KEY
	case keymap.K_END:         r = NS_END_KEY
	case keymap.K_PAGEUP:      r = NS_PAGE_UP_KEY
	case keymap.K_PAGEDOWN:    r = NS_PAGE_DOWN_KEY
	case keymap.K_PRINTSCREEN: r = NS_PRINT_SCREEN_KEY
	case keymap.K_PAUSE:       r = NS_PAUSE_KEY
	case:
		kv := u32(c.key)
		if kv >= u32(keymap.K_F1) && kv <= u32(keymap.K_F12) {
			r = rune(u32(NS_F1_KEY) + (kv - u32(keymap.K_F1)))
		} else if kv >= u32(keymap.K_F13) && kv <= u32(keymap.K_F24) {
			r = rune(u32(NS_F1_KEY) + 12 + (kv - u32(keymap.K_F13)))
		} else if keymap.key_is_graphic(c.key) {
			r = rune(kv)
			if r >= 'A' && r <= 'Z' {
				r += 'a' - 'A'
			}
		} else {
			return "", 0, false
		}
	}

	enc, sz := utf8.encode_rune(r)
	if sz <= 0 || sz > len(buf) do return "", 0, false
	copy(buf[:sz], enc[:sz])

	mask: uint = 0
	if .Shift in c.mods do mask |= DARWIN_MOD_SHIFT
	if .Ctrl  in c.mods do mask |= DARWIN_MOD_CONTROL
	if .Alt   in c.mods do mask |= DARWIN_MOD_OPTION
	if .Super in c.mods do mask |= DARWIN_MOD_COMMAND

	return string(buf[:sz]), mask, true
}

when ODIN_OS == .Darwin {
	foreign import libobjc "system:objc"
	@(require) foreign import CoreFoundation "system:CoreFoundation.framework"

	@(default_calling_convention="c")
	foreign libobjc {
		objc_allocateClassPair :: proc(superclass: Class, name: cstring, extraBytes: int) -> Class ---
		objc_registerClassPair :: proc(cls: Class) ---
		class_addMethod :: proc(cls: Class, name: SEL, imp: rawptr, types: cstring) -> BOOL ---
	}

	NSRect :: struct {
		origin: [2]f64,
		size:   [2]f64,
	}

	Release_Proc :: #type proc "c" (target: id, sel: SEL)
	@(private="file")
	g_menu_handler: id = nil
	@(private="file")
	g_selected_tag: int = 0
	@(private="file")
	MAIN_MENU_RING_CAP :: 16
	@(private="file")
	MAIN_MENU_OWNED_TAG :: 0x544D_0000
	@(private="file")
	g_main_menu_ring: [MAIN_MENU_RING_CAP]int
	@(private="file")
	g_main_menu_head: int = 0
	@(private="file")
	g_main_menu_tail: int = 0

	@(private="file")
	_menu_item_action :: proc "c" (self: id, _cmd: SEL, sender: id) {
		if sender == nil do return
		cls_sender := object_getClass(sender)
		sel_tag := sel_registerName("tag")
		imp_tag := class_getMethodImplementation(cls_sender, sel_tag)
		if imp_tag != nil {
			Get_Tag_Proc :: #type proc "c" (target: id, sel: SEL) -> int
			g_selected_tag = (Get_Tag_Proc(imp_tag))(sender, sel_tag)
		}
	}

	@(private = "file")
	NS_EVENT_TYPE_KEY_DOWN :: uint(10) // AppKit/NSEvent.h: NSEventTypeKeyDown = 10

	// _darwin_should_suppress_main_menu_action reports whether a main-menu action
	// should be dropped because SDL3 already queued SDL_EVENT_KEY_DOWN for the same
	// keystroke inside -[SDL3Application sendEvent:] before [super sendEvent:] ran
	// NSMenu.performKeyEquivalent:.
	@(private)
	_darwin_should_suppress_main_menu_action :: proc "contextless" (event_type: uint, sdl_has_keydown: bool) -> bool {
		return event_type == NS_EVENT_TYPE_KEY_DOWN && sdl_has_keydown
	}

	@(private = "file")
	_darwin_is_key_equivalent_duplicate :: proc "contextless" () -> bool {
		if !sdl3.HasEvent(.KEY_DOWN) do return false
		cls_app := objc_getClass("NSApplication")
		if cls_app == nil do return false
		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		sel_shared := sel_registerName("sharedApplication")
		imp_shared := class_getMethodImplementation(object_getClass(id(cls_app)), sel_shared)
		if imp_shared == nil do return false
		nsapp := (Get_Obj_Proc(imp_shared))(id(cls_app), sel_shared)
		if nsapp == nil do return false
		sel_cur := sel_registerName("currentEvent")
		imp_cur := class_getMethodImplementation(object_getClass(nsapp), sel_cur)
		if imp_cur == nil do return false
		ev := (Get_Obj_Proc(imp_cur))(nsapp, sel_cur)
		if ev == nil do return false
		sel_type := sel_registerName("type")
		imp_type := class_getMethodImplementation(object_getClass(ev), sel_type)
		if imp_type == nil do return false
		Get_Type_Proc :: #type proc "c" (target: id, sel: SEL) -> uint
		return _darwin_should_suppress_main_menu_action((Get_Type_Proc(imp_type))(ev, sel_type), true)
	}

	// AppKit/NSMenu.h:
	//   - (BOOL)performKeyEquivalent:(NSEvent *)event;
	// TermPassiveMenu is an NSMenu subclass used for Term's File/Edit/View submenus.
	// Returning false stops AppKit's mainMenu performKeyEquivalent: traversal from
	// firing menu actions for keyboard shortcuts that SDL3's -[SDL3Application sendEvent:]
	// already delivered to SDL_EVENT_KEY_DOWN via Cocoa_HandleKeyEvent. Shortcut badges
	// still display in the menu bar, and mouse clicks / menu navigation still invoke
	// onMainMenuItemClicked: normally.
	@(private = "file")
	_passive_menu_perform_key_equivalent :: proc "c" (self: id, _cmd: SEL, event: id) -> BOOL {
		return false
	}

	@(private = "file")
	_get_passive_menu_class :: proc() -> Class {
		cls := objc_getClass("TermPassiveMenu")
		if cls != nil do return cls
		cls_nsmenu := objc_getClass("NSMenu")
		if cls_nsmenu == nil do return nil
		cls = objc_allocateClassPair(cls_nsmenu, "TermPassiveMenu", 0)
		if cls == nil do return cls_nsmenu
		sel_pke := sel_registerName("performKeyEquivalent:")
		pke_types: cstring = "B@:@" when ODIN_ARCH == .arm64 else "c@:@"
		_ = class_addMethod(cls, sel_pke, rawptr(_passive_menu_perform_key_equivalent), pke_types)
		objc_registerClassPair(cls)
		return cls
	}

	@(private="file")
	_main_menu_item_action :: proc "c" (self: id, _cmd: SEL, sender: id) {
		if sender == nil do return
		if _darwin_is_key_equivalent_duplicate() do return
		cls_sender := object_getClass(sender)
		sel_tag := sel_registerName("tag")
		imp_tag := class_getMethodImplementation(cls_sender, sel_tag)
		if imp_tag != nil {
			Get_Tag_Proc :: #type proc "c" (target: id, sel: SEL) -> int
			tag := (Get_Tag_Proc(imp_tag))(sender, sel_tag)
			if tag != 0 {
				next := (g_main_menu_tail + 1) % MAIN_MENU_RING_CAP
				if next != g_main_menu_head {
					g_main_menu_ring[g_main_menu_tail] = tag
					g_main_menu_tail = next
				}
				ev: sdl3.Event
				ev.type = .USER
				_ = sdl3.PushEvent(&ev)
			}
		}
	}

	platform_poll_main_menu_action :: proc() -> int {
		if g_main_menu_head == g_main_menu_tail do return 0
		tag := g_main_menu_ring[g_main_menu_head]
		g_main_menu_head = (g_main_menu_head + 1) % MAIN_MENU_RING_CAP
		return tag
	}

	_get_menu_handler :: proc() -> id {
		if g_menu_handler != nil do return g_menu_handler
		cls_handler := objc_getClass("TermNativeMenuHandler")
		if cls_handler == nil {
			cls_nsobject := objc_getClass("NSObject")
			cls_handler = objc_allocateClassPair(cls_nsobject, "TermNativeMenuHandler", 0)
			sel_action := sel_registerName("onMenuItemClicked:")
			_ = class_addMethod(cls_handler, sel_action, rawptr(_menu_item_action), "v@:@")
			sel_main_action := sel_registerName("onMainMenuItemClicked:")
			_ = class_addMethod(cls_handler, sel_main_action, rawptr(_main_menu_item_action), "v@:@")
			objc_registerClassPair(cls_handler)
		}

		sel_alloc := sel_registerName("alloc")
		sel_init := sel_registerName("init")
		imp_alloc := class_getMethodImplementation(object_getClass(id(cls_handler)), sel_alloc)
		imp_init := class_getMethodImplementation(cls_handler, sel_init)
		if imp_alloc != nil && imp_init != nil {
			Alloc_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
			Init_Proc :: #type proc "c" (target: id, sel: SEL) -> id
			inst := (Alloc_Proc(imp_alloc))(cls_handler, sel_alloc)
			g_menu_handler = (Init_Proc(imp_init))(inst, sel_init)
		}
		return g_menu_handler
	}

	// platform_show_context_menu displays an authentic native macOS AppKit NSMenu
	// positioned at (x, y) relative to the SDL window's content view.
	// Returns the action_tag of the selected item, or 0 if cancelled.
	platform_show_context_menu :: proc(sdl_window: ^sdl3.Window, x, y: f32, items: []Platform_Menu_Item) -> int {
		if sdl_window == nil || len(items) == 0 do return 0
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil do return 0

		cls_win := object_getClass(nswindow)
		sel_contentView := sel_registerName("contentView")
		imp_contentView := class_getMethodImplementation(cls_win, sel_contentView)
		if imp_contentView == nil do return 0
		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		contentView := (Get_Obj_Proc(imp_contentView))(nswindow, sel_contentView)
		if contentView == nil do return 0

		cls_menu := objc_getClass("NSMenu")
		cls_item := objc_getClass("NSMenuItem")
		if cls_menu == nil || cls_item == nil do return 0

		handler := _get_menu_handler()
		sel_on_click := sel_registerName("onMenuItemClicked:")

		sel_alloc := sel_registerName("alloc")
		sel_initWithTitle := sel_registerName("initWithTitle:")
		imp_menu_alloc := class_getMethodImplementation(object_getClass(id(cls_menu)), sel_alloc)
		imp_menu_init := class_getMethodImplementation(cls_menu, sel_initWithTitle)
		if imp_menu_alloc == nil || imp_menu_init == nil do return 0

		Alloc_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
		Init_Title_Proc :: #type proc "c" (target: id, sel: SEL, title: id) -> id
		menu_alloc := (Alloc_Proc(imp_menu_alloc))(cls_menu, sel_alloc)
		cf_empty := CFStringCreateWithCString(nil, "", kCFStringEncodingUTF8)
		defer if cf_empty != nil do CFRelease(cf_empty)
		menu := (Init_Title_Proc(imp_menu_init))(menu_alloc, sel_initWithTitle, id(cf_empty))
		if menu == nil do return 0

		cls_menu_inst := object_getClass(menu)
		sel_release := sel_registerName("release")
		imp_release := class_getMethodImplementation(cls_menu_inst, sel_release)
		defer {
			if imp_release != nil {
				(Release_Proc(imp_release))(menu, sel_release)
			}
		}

		sel_setAutoenables := sel_registerName("setAutoenablesItems:")
		imp_setAutoenables := class_getMethodImplementation(cls_menu_inst, sel_setAutoenables)
		if imp_setAutoenables != nil {
			Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
			(Set_Bool_Proc(imp_setAutoenables))(menu, sel_setAutoenables, false)
		}

		sel_addItem := sel_registerName("addItem:")
		imp_addItem := class_getMethodImplementation(cls_menu_inst, sel_addItem)
		AddItem_Proc :: #type proc "c" (target: id, sel: SEL, item: id)

		sel_separator := sel_registerName("separatorItem")
		imp_separator := class_getMethodImplementation(object_getClass(id(cls_item)), sel_separator)

		sel_item_alloc := sel_registerName("alloc")
		sel_item_initWithTitle := sel_registerName("initWithTitle:action:keyEquivalent:")
		imp_item_alloc := class_getMethodImplementation(object_getClass(id(cls_item)), sel_item_alloc)
		imp_item_init := class_getMethodImplementation(cls_item, sel_item_initWithTitle)
		Init_Item_Proc :: #type proc "c" (target: id, sel: SEL, title: id, action: SEL, keyEq: id) -> id

		sel_setTarget := sel_registerName("setTarget:")
		sel_setTag := sel_registerName("setTag:")
		sel_setEnabled := sel_registerName("setEnabled:")
		sel_setModifierMask := sel_registerName("setKeyEquivalentModifierMask:")

		Set_Target_Proc :: #type proc "c" (target: id, sel: SEL, tgt: id)
		Set_Tag_Proc :: #type proc "c" (target: id, sel: SEL, tag: int)
		Set_Enabled_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
		Set_Mask_Proc :: #type proc "c" (target: id, sel: SEL, mask: uint)

		for it in items {
			if it.is_separator {
				if imp_separator != nil && imp_addItem != nil {
					sep := (Get_Obj_Proc(imp_separator))(id(cls_item), sel_separator)
					if sep != nil {
						(AddItem_Proc(imp_addItem))(menu, sel_addItem, sep)
					}
				}
				continue
			}

			cstr_title := strings.clone_to_cstring(it.title, context.temp_allocator)
			cf_title := CFStringCreateWithCString(nil, cstr_title, kCFStringEncodingUTF8)
			defer if cf_title != nil do CFRelease(cf_title)

			key_buf: [8]u8
			key_equiv, mod_mask, has_key := darwin_menu_key_equivalent(it.binding, &key_buf)
			cstr_key := strings.clone_to_cstring(key_equiv if has_key else "", context.temp_allocator)
			cf_key := CFStringCreateWithCString(nil, cstr_key, kCFStringEncodingUTF8)
			defer if cf_key != nil do CFRelease(cf_key)

			if imp_item_alloc != nil && imp_item_init != nil {
				it_alloc := (Alloc_Proc(imp_item_alloc))(cls_item, sel_item_alloc)
				it_obj := (Init_Item_Proc(imp_item_init))(it_alloc, sel_item_initWithTitle, id(cf_title), sel_on_click, id(cf_key))
				if it_obj != nil {
					cls_it_inst := object_getClass(it_obj)
					imp_target := class_getMethodImplementation(cls_it_inst, sel_setTarget)
					imp_tag := class_getMethodImplementation(cls_it_inst, sel_setTag)
					imp_enabled := class_getMethodImplementation(cls_it_inst, sel_setEnabled)

					if imp_target != nil do (Set_Target_Proc(imp_target))(it_obj, sel_setTarget, handler)
					if imp_tag != nil do (Set_Tag_Proc(imp_tag))(it_obj, sel_setTag, it.action_tag)
					if imp_enabled != nil do (Set_Enabled_Proc(imp_enabled))(it_obj, sel_setEnabled, it.enabled)

					imp_mask := class_getMethodImplementation(cls_it_inst, sel_setModifierMask)
					if imp_mask != nil {
						(Set_Mask_Proc(imp_mask))(it_obj, sel_setModifierMask, mod_mask if has_key else 0)
					}

					if imp_addItem != nil do (AddItem_Proc(imp_addItem))(menu, sel_addItem, it_obj)
					if imp_release != nil do (Release_Proc(imp_release))(it_obj, sel_release)
				}
			}
		}

		cls_cv := object_getClass(contentView)
		sel_bounds := sel_registerName("bounds")
		imp_bounds := class_getMethodImplementation(cls_cv, sel_bounds)
		bounds: NSRect
		if imp_bounds != nil {
			Get_Rect_Proc :: #type proc "c" (target: id, sel: SEL) -> NSRect
			bounds = (Get_Rect_Proc(imp_bounds))(contentView, sel_bounds)
		}

		sel_is_flipped := sel_registerName("isFlipped")
		imp_flipped := class_getMethodImplementation(cls_cv, sel_is_flipped)
		is_flipped := false
		if imp_flipped != nil {
			Flipped_Proc :: #type proc "c" (target: id, sel: SEL) -> BOOL
			is_flipped = bool((Flipped_Proc(imp_flipped))(contentView, sel_is_flipped))
		}

		location: [2]f64
		location.x = f64(x)
		location.y = f64(y) if is_flipped else (bounds.size[1] - f64(y))

		g_selected_tag = 0

		sel_popup := sel_registerName("popUpMenuPositioningItem:atLocation:inView:")
		imp_popup := class_getMethodImplementation(cls_menu_inst, sel_popup)
		if imp_popup != nil {
			PopUp_Proc :: #type proc "c" (target: id, sel: SEL, item: id, loc: [2]f64, view: id) -> BOOL
			_ = (PopUp_Proc(imp_popup))(menu, sel_popup, nil, location, contentView)
		}

		return g_selected_tag
	}

	@(private = "file")
	_darwin_make_menu_item :: proc(cls_item: Class, it: Platform_Menu_Item, handler: id, action_sel: SEL) -> id {
		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		Alloc_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
		Init_Item_Proc :: #type proc "c" (target: id, sel: SEL, title: id, action: SEL, keyEq: id) -> id
		Set_Target_Proc :: #type proc "c" (target: id, sel: SEL, tgt: id)
		Set_Tag_Proc :: #type proc "c" (target: id, sel: SEL, tag: int)
		Set_Enabled_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
		Set_Mask_Proc :: #type proc "c" (target: id, sel: SEL, mask: uint)

		if it.is_separator {
			sel_sep := sel_registerName("separatorItem")
			imp_sep := class_getMethodImplementation(object_getClass(id(cls_item)), sel_sep)
			if imp_sep == nil do return nil
			sep := (Get_Obj_Proc(imp_sep))(id(cls_item), sel_sep)
			if sep != nil {
				sel_setTag := sel_registerName("setTag:")
				imp_tag := class_getMethodImplementation(object_getClass(sep), sel_setTag)
				if imp_tag != nil do (Set_Tag_Proc(imp_tag))(sep, sel_setTag, MAIN_MENU_OWNED_TAG)
			}
			return sep
		}

		cstr_title := strings.clone_to_cstring(it.title, context.temp_allocator)
		cf_title := CFStringCreateWithCString(nil, cstr_title, kCFStringEncodingUTF8)
		defer if cf_title != nil do CFRelease(cf_title)

		key_buf: [8]u8
		key_equiv, mod_mask, has_key := darwin_menu_key_equivalent(it.binding, &key_buf)
		cstr_key := strings.clone_to_cstring(key_equiv if has_key else "", context.temp_allocator)
		cf_key := CFStringCreateWithCString(nil, cstr_key, kCFStringEncodingUTF8)
		defer if cf_key != nil do CFRelease(cf_key)

		sel_alloc := sel_registerName("alloc")
		sel_init := sel_registerName("initWithTitle:action:keyEquivalent:")
		imp_alloc := class_getMethodImplementation(object_getClass(id(cls_item)), sel_alloc)
		imp_init := class_getMethodImplementation(cls_item, sel_init)
		if imp_alloc == nil || imp_init == nil do return nil

		it_alloc := (Alloc_Proc(imp_alloc))(cls_item, sel_alloc)
		it_obj := (Init_Item_Proc(imp_init))(it_alloc, sel_init, id(cf_title), action_sel, id(cf_key))
		if it_obj == nil do return nil

		cls_it := object_getClass(it_obj)
		sel_setTarget := sel_registerName("setTarget:")
		sel_setTag := sel_registerName("setTag:")
		sel_setEnabled := sel_registerName("setEnabled:")
		sel_setMask := sel_registerName("setKeyEquivalentModifierMask:")
		if imp := class_getMethodImplementation(cls_it, sel_setTarget); imp != nil do (Set_Target_Proc(imp))(it_obj, sel_setTarget, handler)
		if imp := class_getMethodImplementation(cls_it, sel_setTag); imp != nil do (Set_Tag_Proc(imp))(it_obj, sel_setTag, it.action_tag)
		if imp := class_getMethodImplementation(cls_it, sel_setEnabled); imp != nil do (Set_Enabled_Proc(imp))(it_obj, sel_setEnabled, it.enabled)
		if imp := class_getMethodImplementation(cls_it, sel_setMask); imp != nil do (Set_Mask_Proc(imp))(it_obj, sel_setMask, mod_mask if has_key else 0)
		return it_obj
	}

	@(private)
	_darwin_build_section_submenu :: proc(
		cls_item: Class,
		sec: Platform_Main_Menu_Section,
		handler: id,
		action_sel: SEL,
	) -> id {
		cls_menu := _get_passive_menu_class()
		if cls_menu == nil do return nil

		Alloc_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
		Init_Title_Proc :: #type proc "c" (target: id, sel: SEL, title: id) -> id
		Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
		AddItem_Proc :: #type proc "c" (target: id, sel: SEL, item: id)

		sel_alloc := sel_registerName("alloc")
		sel_initTitle := sel_registerName("initWithTitle:")
		sel_setAutoenables := sel_registerName("setAutoenablesItems:")
		sel_addItem := sel_registerName("addItem:")
		sel_release := sel_registerName("release")

		imp_menu_alloc := class_getMethodImplementation(object_getClass(id(cls_menu)), sel_alloc)
		imp_menu_init := class_getMethodImplementation(cls_menu, sel_initTitle)
		if imp_menu_alloc == nil || imp_menu_init == nil do return nil

		cstr_sec := strings.clone_to_cstring(sec.title, context.temp_allocator)
		cf_sec := CFStringCreateWithCString(nil, cstr_sec, kCFStringEncodingUTF8)
		defer if cf_sec != nil do CFRelease(cf_sec)

		sub_alloc := (Alloc_Proc(imp_menu_alloc))(cls_menu, sel_alloc)
		sub := (Init_Title_Proc(imp_menu_init))(sub_alloc, sel_initTitle, id(cf_sec))
		if sub == nil do return nil
		cls_sub := object_getClass(sub)
		if imp_ae := class_getMethodImplementation(cls_sub, sel_setAutoenables); imp_ae != nil {
			(Set_Bool_Proc(imp_ae))(sub, sel_setAutoenables, false)
		}
		imp_add := class_getMethodImplementation(cls_sub, sel_addItem)
		for it in sec.items {
			obj := _darwin_make_menu_item(cls_item, it, handler, action_sel)
			if obj == nil do continue
			if imp_add != nil do (AddItem_Proc(imp_add))(sub, sel_addItem, obj)
			if !it.is_separator {
				if imp_rel := class_getMethodImplementation(object_getClass(obj), sel_release); imp_rel != nil {
					(Release_Proc(imp_rel))(obj, sel_release)
				}
			}
		}
		return sub
	}

	// platform_setup_main_menu populates the macOS menu bar with App extras (Settings, Reload)
	// and File / Edit / View menus while preserving SDL's native App and Window menus.
	// Safe to call repeatedly (replaces previously installed Term-owned items/menus).
	platform_setup_main_menu :: proc(app_items: []Platform_Menu_Item, sections: []Platform_Main_Menu_Section) {
		cls_app := objc_getClass("NSApplication")
		cls_menu := objc_getClass("NSMenu")
		cls_item := objc_getClass("NSMenuItem")
		if cls_app == nil || cls_menu == nil || cls_item == nil do return

		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		Alloc_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
		Init_Item_Proc :: #type proc "c" (target: id, sel: SEL, title: id, action: SEL, keyEq: id) -> id
		Count_Proc :: #type proc "c" (target: id, sel: SEL) -> int
		ItemAt_Proc :: #type proc "c" (target: id, sel: SEL, idx: int) -> id
		RemoveAt_Proc :: #type proc "c" (target: id, sel: SEL, idx: int)
		InsertAt_Proc :: #type proc "c" (target: id, sel: SEL, item: id, idx: int)
		Set_Obj_Proc :: #type proc "c" (target: id, sel: SEL, obj: id)
		Set_Tag_Proc :: #type proc "c" (target: id, sel: SEL, tag: int)
		Get_Tag_Proc :: #type proc "c" (target: id, sel: SEL) -> int

		sel_shared := sel_registerName("sharedApplication")
		imp_shared := class_getMethodImplementation(object_getClass(id(cls_app)), sel_shared)
		if imp_shared == nil do return
		nsapp := (Get_Obj_Proc(imp_shared))(id(cls_app), sel_shared)
		if nsapp == nil do return

		sel_mainMenu := sel_registerName("mainMenu")
		imp_mainMenu := class_getMethodImplementation(object_getClass(nsapp), sel_mainMenu)
		if imp_mainMenu == nil do return
		main_menu := (Get_Obj_Proc(imp_mainMenu))(nsapp, sel_mainMenu)
		if main_menu == nil do return

		handler := _get_menu_handler()
		sel_on_main := sel_registerName("onMainMenuItemClicked:")
		sel_release := sel_registerName("release")
		sel_numItems := sel_registerName("numberOfItems")
		sel_itemAt := sel_registerName("itemAtIndex:")
		sel_removeAt := sel_registerName("removeItemAtIndex:")
		sel_insertAt := sel_registerName("insertItem:atIndex:")
		sel_submenu := sel_registerName("submenu")
		sel_setSubmenu := sel_registerName("setSubmenu:")
		sel_tag := sel_registerName("tag")
		sel_setTag := sel_registerName("setTag:")
		sel_alloc := sel_registerName("alloc")
		sel_initItem := sel_registerName("initWithTitle:action:keyEquivalent:")

		cls_mm := object_getClass(main_menu)
		imp_numItems := class_getMethodImplementation(cls_mm, sel_numItems)
		imp_itemAt := class_getMethodImplementation(cls_mm, sel_itemAt)
		imp_removeAt := class_getMethodImplementation(cls_mm, sel_removeAt)
		imp_insertAt := class_getMethodImplementation(cls_mm, sel_insertAt)
		if imp_numItems == nil || imp_itemAt == nil || imp_removeAt == nil || imp_insertAt == nil do return

		// 1. Remove any previously inserted Term-owned top-level menus (File/Edit/View).
		mm_count := (Count_Proc(imp_numItems))(main_menu, sel_numItems)
		for i := mm_count - 1; i >= 1; i -= 1 {
			it := (ItemAt_Proc(imp_itemAt))(main_menu, sel_itemAt, i)
			if it == nil do continue
			imp_tag := class_getMethodImplementation(object_getClass(it), sel_tag)
			if imp_tag != nil && (Get_Tag_Proc(imp_tag))(it, sel_tag) == MAIN_MENU_OWNED_TAG {
				(RemoveAt_Proc(imp_removeAt))(main_menu, sel_removeAt, i)
			}
		}

		// 2. Insert app_items (Settings, Reload Configuration, separator) into the App menu (index 0).
		if len(app_items) > 0 && (Count_Proc(imp_numItems))(main_menu, sel_numItems) > 0 {
			app_top := (ItemAt_Proc(imp_itemAt))(main_menu, sel_itemAt, 0)
			if app_top != nil {
				imp_sub := class_getMethodImplementation(object_getClass(app_top), sel_submenu)
				app_menu := (Get_Obj_Proc(imp_sub))(app_top, sel_submenu) if imp_sub != nil else nil
				if app_menu != nil {
					cls_am := object_getClass(app_menu)
					imp_am_count := class_getMethodImplementation(cls_am, sel_numItems)
					imp_am_item := class_getMethodImplementation(cls_am, sel_itemAt)
					imp_am_rem := class_getMethodImplementation(cls_am, sel_removeAt)
					imp_am_ins := class_getMethodImplementation(cls_am, sel_insertAt)
					if imp_am_count != nil && imp_am_item != nil && imp_am_rem != nil && imp_am_ins != nil {
						am_n := (Count_Proc(imp_am_count))(app_menu, sel_numItems)
						for i := am_n - 1; i >= 0; i -= 1 {
							it := (ItemAt_Proc(imp_am_item))(app_menu, sel_itemAt, i)
							if it == nil do continue
							imp_t := class_getMethodImplementation(object_getClass(it), sel_tag)
							if imp_t == nil do continue
							tg := (Get_Tag_Proc(imp_t))(it, sel_tag)
							owned := tg == MAIN_MENU_OWNED_TAG
							if !owned {
								for ai in app_items do if !ai.is_separator && ai.action_tag == tg { owned = true; break }
							}
							if owned do (RemoveAt_Proc(imp_am_rem))(app_menu, sel_removeAt, i)
						}
						insert_at := min(1, (Count_Proc(imp_am_count))(app_menu, sel_numItems))
						for ai in app_items {
							obj := _darwin_make_menu_item(cls_item, ai, handler, sel_on_main)
							if obj == nil do continue
							(InsertAt_Proc(imp_am_ins))(app_menu, sel_insertAt, obj, insert_at)
							insert_at += 1
							if !ai.is_separator {
								if imp_rel := class_getMethodImplementation(object_getClass(obj), sel_release); imp_rel != nil {
									(Release_Proc(imp_rel))(obj, sel_release)
								}
							}
						}
					}
				}
			}
		}

		// 3. Insert File / Edit / View sections right after the App menu (before Window).
		imp_item_alloc := class_getMethodImplementation(object_getClass(id(cls_item)), sel_alloc)
		imp_item_init := class_getMethodImplementation(cls_item, sel_initItem)
		if imp_item_alloc == nil || imp_item_init == nil do return

		cf_empty := CFStringCreateWithCString(nil, "", kCFStringEncodingUTF8)
		defer if cf_empty != nil do CFRelease(cf_empty)

		insert_idx := min(1, (Count_Proc(imp_numItems))(main_menu, sel_numItems))
		for sec in sections {
			sub := _darwin_build_section_submenu(cls_item, sec, handler, sel_on_main)
			if sub == nil do continue
			cls_sub := object_getClass(sub)

			cstr_sec := strings.clone_to_cstring(sec.title, context.temp_allocator)
			cf_sec := CFStringCreateWithCString(nil, cstr_sec, kCFStringEncodingUTF8)
			defer if cf_sec != nil do CFRelease(cf_sec)

			top_alloc := (Alloc_Proc(imp_item_alloc))(cls_item, sel_alloc)
			top_item := (Init_Item_Proc(imp_item_init))(top_alloc, sel_initItem, id(cf_sec), nil, id(cf_empty))
			if top_item != nil {
				cls_top := object_getClass(top_item)
				if imp_st := class_getMethodImplementation(cls_top, sel_setTag); imp_st != nil {
					(Set_Tag_Proc(imp_st))(top_item, sel_setTag, MAIN_MENU_OWNED_TAG)
				}
				if imp_ss := class_getMethodImplementation(cls_top, sel_setSubmenu); imp_ss != nil {
					(Set_Obj_Proc(imp_ss))(top_item, sel_setSubmenu, sub)
				}
				(InsertAt_Proc(imp_insertAt))(main_menu, sel_insertAt, top_item, insert_idx)
				insert_idx += 1
				if imp_rel := class_getMethodImplementation(cls_top, sel_release); imp_rel != nil {
					(Release_Proc(imp_rel))(top_item, sel_release)
				}
			}
			if imp_rel := class_getMethodImplementation(cls_sub, sel_release); imp_rel != nil {
				(Release_Proc(imp_rel))(sub, sel_release)
			}
		}
	}
}
