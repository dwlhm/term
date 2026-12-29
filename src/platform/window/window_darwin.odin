package platform_window

import "vendor:sdl3"

when ODIN_OS == .Darwin {
	foreign import libobjc "system:objc"
	foreign import CoreFoundation "system:CoreFoundation.framework"

	id :: distinct rawptr
	SEL :: distinct rawptr
	Class :: distinct rawptr
	BOOL :: bool
	NSSize :: struct {
		width:  f64,
		height: f64,
	}

	// AppKit/NSApplication.h presentation option flags.
	// HideMenuBar prevents the system menu bar from sliding down over Term's
	// interactive top bar (traffic lights, identity pill, popup chips); AppKit
	// requires HideDock whenever HideMenuBar is set (otherwise setPresentationOptions:
	// raises NSInvalidArgumentException). Both only apply while Term is active.
	NS_APP_PRESENTATION_DEFAULT      :: uint(0)
	NS_APP_PRESENTATION_HIDE_DOCK    :: uint(1 << 1)
	NS_APP_PRESENTATION_HIDE_MENUBAR :: uint(1 << 3)

	// AppKit/NSWindow.h collection behavior flags.
	NS_WIN_COLL_FULLSCREEN_PRIMARY   :: uint(1 << 7)
	NS_WIN_COLL_FULLSCREEN_AUXILIARY :: uint(1 << 8)
	NS_WIN_COLL_FULLSCREEN_NONE      :: uint(1 << 9)

	@(private = "file")
	_non_native_fs: bool
	@(private = "file")
	_non_native_fs_saved_frame: NSRect
	@(private = "file")
	_orig_constrain_frame_imp: rawptr

	// _darwin_constrain_frame_rect bypasses AppKit's default menu-bar clamping
	// while in non-native fullscreen so the titled window fills the full
	// NSScreen.frame and pairs with NSApplicationPresentationHideMenuBar
	// cleanly (including on notched MacBooks).
	@(private = "file")
	_darwin_constrain_frame_rect :: proc "c" (self: id, sel: SEL, frame: NSRect, screen: id) -> NSRect {
		if _non_native_fs do return frame
		if _orig_constrain_frame_imp != nil {
			Orig_Proc :: #type proc "c" (target: id, sel: SEL, frame: NSRect, screen: id) -> NSRect
			return (Orig_Proc(_orig_constrain_frame_imp))(self, sel, frame, screen)
		}
		return frame
	}

	@(private = "file")
	_install_constrain_frame_override :: proc(nswindow: id) {
		if _orig_constrain_frame_imp != nil || nswindow == nil do return
		cls_win := object_getClass(nswindow)
		sel := sel_registerName("constrainFrameRect:toScreen:")
		m := class_getInstanceMethod(cls_win, sel)
		if m == nil do return
		_orig_constrain_frame_imp = method_getImplementation(m)
		types := method_getTypeEncoding(m)
		if !class_addMethod(cls_win, sel, rawptr(_darwin_constrain_frame_rect), types) {
			_orig_constrain_frame_imp = method_setImplementation(m, rawptr(_darwin_constrain_frame_rect))
		}
	}

	Method :: distinct rawptr

	kCFStringEncodingUTF8 :: 0x08000100
	APPLE_PRESS_AND_HOLD_ENABLED_KEY :: "ApplePressAndHoldEnabled"

	@(default_calling_convention="c")
	foreign libobjc {
		objc_getClass :: proc(name: cstring) -> Class ---
		sel_registerName :: proc(name: cstring) -> SEL ---
		object_getClass :: proc(obj: id) -> Class ---
		class_getMethodImplementation :: proc(cls: Class, name: SEL) -> rawptr ---
		class_getInstanceMethod :: proc(cls: Class, name: SEL) -> Method ---
		method_getImplementation :: proc(m: Method) -> rawptr ---
		method_setImplementation :: proc(m: Method, imp: rawptr) -> rawptr ---
		method_getTypeEncoding :: proc(m: Method) -> cstring ---
	}

	@(default_calling_convention="c")
	foreign CoreFoundation {
		kCFBooleanFalse: rawptr
		kCFPreferencesCurrentApplication: rawptr

		CFStringCreateWithCString :: proc(alloc: rawptr, cstr: cstring, encoding: u32) -> rawptr ---
		CFRelease :: proc(cf: rawptr) ---
		CFPreferencesSetAppValue :: proc(key: rawptr, value: rawptr, applicationID: rawptr) ---
		CFPreferencesAppSynchronize :: proc(applicationID: rawptr) -> b8 ---
	}

	platform_disable_press_and_hold :: proc() {
		key_str := CFStringCreateWithCString(nil, APPLE_PRESS_AND_HOLD_ENABLED_KEY, kCFStringEncodingUTF8)
		if key_str == nil {
			return
		}
		defer CFRelease(key_str)

		cls_user_defaults := objc_getClass("NSUserDefaults")
		if cls_user_defaults != nil {
			meta_cls := object_getClass(id(cls_user_defaults))
			sel_standard_user_defaults := sel_registerName("standardUserDefaults")
			sel_set_bool := sel_registerName("setBool:forKey:")

			imp_standard := class_getMethodImplementation(meta_cls, sel_standard_user_defaults)
			if imp_standard != nil {
				Get_Defaults_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
				defaults := (Get_Defaults_Proc(imp_standard))(cls_user_defaults, sel_standard_user_defaults)

				if defaults != nil {
					imp_set_bool := class_getMethodImplementation(cls_user_defaults, sel_set_bool)
					if imp_set_bool != nil {
						Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, value: BOOL, key: rawptr)
						(Set_Bool_Proc(imp_set_bool))(defaults, sel_set_bool, false, key_str)
					}
				}
			}
		}

		CFPreferencesSetAppValue(key_str, kCFBooleanFalse, kCFPreferencesCurrentApplication)
		_ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
	}

	platform_disable_system_titlebar_double_click :: proc() {
		key_str := CFStringCreateWithCString(nil, "AppleActionOnDoubleClick", kCFStringEncodingUTF8)
		if key_str == nil do return
		defer CFRelease(key_str)

		val_str := CFStringCreateWithCString(nil, "None", kCFStringEncodingUTF8)
		if val_str == nil do return
		defer CFRelease(val_str)

		cls_user_defaults := objc_getClass("NSUserDefaults")
		if cls_user_defaults != nil {
			meta_cls := object_getClass(id(cls_user_defaults))
			sel_standard_user_defaults := sel_registerName("standardUserDefaults")
			sel_set_obj := sel_registerName("setObject:forKey:")

			imp_standard := class_getMethodImplementation(meta_cls, sel_standard_user_defaults)
			if imp_standard != nil {
				Get_Defaults_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
				defaults := (Get_Defaults_Proc(imp_standard))(cls_user_defaults, sel_standard_user_defaults)

				if defaults != nil {
					imp_set := class_getMethodImplementation(cls_user_defaults, sel_set_obj)
					if imp_set != nil {
						Set_Obj_Proc :: #type proc "c" (target: id, sel: SEL, value: rawptr, key: rawptr)
						(Set_Obj_Proc(imp_set))(defaults, sel_set_obj, val_str, key_str)
					}
				}
			}
		}

		CFPreferencesSetAppValue(key_str, val_str, kCFPreferencesCurrentApplication)
		_ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
	}

	platform_is_maximized :: proc(sdl_window: ^sdl3.Window) -> bool {
		if sdl_window == nil do return false
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow != nil {
			cls_win := object_getClass(nswindow)
			sel_is_zoomed := sel_registerName("isZoomed")
			imp_is_zoomed := class_getMethodImplementation(cls_win, sel_is_zoomed)
			if imp_is_zoomed != nil {
				Is_Zoomed_Proc :: #type proc "c" (target: id, sel: SEL) -> BOOL
				return bool((Is_Zoomed_Proc(imp_is_zoomed))(nswindow, sel_is_zoomed))
			}
		}
		flags := sdl3.GetWindowFlags(sdl_window)
		return .MAXIMIZED in flags
	}

	platform_set_window_movable :: proc(sdl_window: ^sdl3.Window, movable: bool) {
		if sdl_window == nil do return
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil do return

		cls_win := object_getClass(nswindow)
		sel_set_movable := sel_registerName("setMovable:")
		imp_set_movable := class_getMethodImplementation(cls_win, sel_set_movable)
		if imp_set_movable != nil {
			Set_Movable_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
			(Set_Movable_Proc(imp_set_movable))(nswindow, sel_set_movable, BOOL(movable))
		}
	}

	platform_toggle_maximize :: proc(sdl_window: ^sdl3.Window) {
		if sdl_window == nil do return
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow != nil {
			cls_win := object_getClass(nswindow)
			sel_zoom := sel_registerName("zoom:")
			imp_zoom := class_getMethodImplementation(cls_win, sel_zoom)
			if imp_zoom != nil {
				Send_Nil_Proc :: #type proc "c" (target: id, sel: SEL, arg: id)
				(Send_Nil_Proc(imp_zoom))(nswindow, sel_zoom, nil)
				return
			}
		}

		flags := sdl3.GetWindowFlags(sdl_window)
		if .MAXIMIZED in flags {
			sdl3.RestoreWindow(sdl_window)
		} else {
			sdl3.MaximizeWindow(sdl_window)
		}
	}

	// AppKit/NSVisualEffectView.h constants (macOS 10.14+ SDK).
	// Note: 2 is deprecated NSVisualEffectMaterialDark (forces dark glass even in Aqua);
	// 21 is semantic NSVisualEffectMaterialUnderWindowBackground (follows NSAppearance).
	NS_VISUAL_EFFECT_MATERIAL_UNDER_WINDOW_BACKGROUND :: 21
	NS_VISUAL_EFFECT_BLENDING_MODE_BEHIND_WINDOW      :: 0
	NS_VISUAL_EFFECT_STATE_ACTIVE                     :: 1

	// platform_prepare_fullscreen hides the windowed unified NSToolbar before
	// or upon entering macOS native fullscreen so AppKit does not render an
	// opaque 52pt empty toolbar strip above the content view. Keeping the same
	// NSToolbar attached (setVisible:NO instead of setToolbar:nil) avoids
	// AppKit briefly rendering duplicate traffic lights when exiting fullscreen.
	platform_prepare_fullscreen :: proc(sdl_window: ^sdl3.Window) {
		if sdl_window == nil do return
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil do return
		cls_win := object_getClass(nswindow)

		sel_tb := sel_registerName("toolbar")
		if imp := class_getMethodImplementation(cls_win, sel_tb); imp != nil {
			Get_Tb_Proc :: #type proc "c" (target: id, sel: SEL) -> id
			if tb := (Get_Tb_Proc(imp))(nswindow, sel_tb); tb != nil {
				sel_set_vis := sel_registerName("setVisible:")
				if imp_vis := class_getMethodImplementation(object_getClass(tb), sel_set_vis); imp_vis != nil {
					Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
					(Set_Bool_Proc(imp_vis))(tb, sel_set_vis, false)
				}
			}
		}

		sel_set_title_vis := sel_registerName("setTitleVisibility:")
		if imp := class_getMethodImplementation(cls_win, sel_set_title_vis); imp != nil {
			Set_Title_Vis_Proc :: #type proc "c" (target: id, sel: SEL, vis: int)
			(Set_Title_Vis_Proc(imp))(nswindow, sel_set_title_vis, 1) // NSWindowTitleHidden
		}

		sel_set_transparent := sel_registerName("setTitlebarAppearsTransparent:")
		if imp := class_getMethodImplementation(cls_win, sel_set_transparent); imp != nil {
			Set_Transparent_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
			(Set_Transparent_Proc(imp))(nswindow, sel_set_transparent, true)
		}
	}

	@(private = "file")
	_darwin_set_presentation_options :: proc(opts: uint) {
		app := _darwin_shared_app()
		if app == nil do return
		sel := sel_registerName("setPresentationOptions:")
		if imp := class_getMethodImplementation(object_getClass(app), sel); imp != nil {
			Set_Opts_Proc :: #type proc "c" (target: id, sel: SEL, options: uint)
			(Set_Opts_Proc(imp))(app, sel, opts)
		}
	}

	@(private = "file")
	_darwin_window_screen_fullscreen_frame :: proc(nswindow: id) -> (frame: NSRect, ok: bool) {
		if nswindow == nil do return {}, false
		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		screen: id = nil
		sel_screen := sel_registerName("screen")
		if imp := class_getMethodImplementation(object_getClass(nswindow), sel_screen); imp != nil {
			screen = (Get_Obj_Proc(imp))(nswindow, sel_screen)
		}
		if screen == nil {
			if cls_scr := objc_getClass("NSScreen"); cls_scr != nil {
				sel_main := sel_registerName("mainScreen")
				if imp := class_getMethodImplementation(object_getClass(id(cls_scr)), sel_main); imp != nil {
					screen = (Get_Obj_Proc(imp))(id(cls_scr), sel_main)
				}
			}
		}
		if screen == nil do return {}, false

		cls_scr := object_getClass(screen)
		sel_frame := sel_registerName("frame")
		imp_frame := class_getMethodImplementation(cls_scr, sel_frame)
		if imp_frame == nil do return {}, false
		Get_Rect_Proc :: #type proc "c" (target: id, sel: SEL) -> NSRect
		sf := (Get_Rect_Proc(imp_frame))(screen, sel_frame)
		return sf, sf.size[0] > 0 && sf.size[1] > 0
	}

	// platform_toggle_fullscreen uses macOS non-native fullscreen: hides Dock
	// and menu bar while Term is active (so the system menu bar never slides
	// down over Term's top bar) and fills the full screen frame with the
	// existing unified window so native traffic lights stay fused inside Term's
	// identity pill, transitions are instant, and AppKit never duplicates
	// traffic lights.
	platform_toggle_fullscreen :: proc(sdl_window: ^sdl3.Window) {
		if sdl_window == nil do return
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil do return
		_install_constrain_frame_override(nswindow)
		cls_win := object_getClass(nswindow)
		sel_frame := sel_registerName("frame")
		sel_set_frame := sel_registerName("setFrame:display:animate:")
		imp_frame := class_getMethodImplementation(cls_win, sel_frame)
		imp_set_frame := class_getMethodImplementation(cls_win, sel_set_frame)
		if imp_frame == nil || imp_set_frame == nil do return
		Get_Rect_Proc :: #type proc "c" (target: id, sel: SEL) -> NSRect
		Set_Frame_Proc :: #type proc "c" (target: id, sel: SEL, rect: NSRect, display: BOOL, animate: BOOL)

		if !_non_native_fs {
			target, ok := _darwin_window_screen_fullscreen_frame(nswindow)
			if !ok do return
			_non_native_fs_saved_frame = (Get_Rect_Proc(imp_frame))(nswindow, sel_frame)
			_non_native_fs = true
			_darwin_set_presentation_options(NS_APP_PRESENTATION_HIDE_DOCK | NS_APP_PRESENTATION_HIDE_MENUBAR)
			platform_set_window_movable(sdl_window, false)
			(Set_Frame_Proc(imp_set_frame))(nswindow, sel_set_frame, target, true, false)
		} else {
			_non_native_fs = false
			_darwin_set_presentation_options(NS_APP_PRESENTATION_DEFAULT)
			platform_set_window_movable(sdl_window, true)
			if _non_native_fs_saved_frame.size[0] > 0 && _non_native_fs_saved_frame.size[1] > 0 {
				(Set_Frame_Proc(imp_set_frame))(nswindow, sel_set_frame, _non_native_fs_saved_frame, true, false)
			}
		}
	}

	platform_is_fullscreen :: proc(sdl_window: ^sdl3.Window) -> bool {
		if _non_native_fs do return true
		if sdl_window == nil do return false
		flags := sdl3.GetWindowFlags(sdl_window)
		return .FULLSCREEN in flags
	}

	platform_fullscreen_has_chrome :: proc(sdl_window: ^sdl3.Window) -> bool {
		return _non_native_fs
	}

	platform_cleanup_fullscreen :: proc() {
		if !_non_native_fs do return
		_non_native_fs = false
		_darwin_set_presentation_options(NS_APP_PRESENTATION_DEFAULT)
	}

	platform_get_system_font_size :: proc() -> (size: f32, ok: bool) {
		cls_nsfont := objc_getClass("NSFont")
		if cls_nsfont == nil do return 0, false

		meta_cls := object_getClass(id(cls_nsfont))
		sel_system_size := sel_registerName("systemFontSize")
		imp := class_getMethodImplementation(meta_cls, sel_system_size)
		if imp == nil do return 0, false

		Get_Float_Proc :: #type proc "c" (cls: Class, sel: SEL) -> f64
		sz := (Get_Float_Proc(imp))(cls_nsfont, sel_system_size)
		if sz > 0 do return f32(sz), true
		return 0, false
	}

	// _darwin_shared_app returns [NSApplication sharedApplication] or nil.
	_darwin_shared_app :: proc() -> id {
		cls_app := objc_getClass("NSApplication")
		if cls_app == nil do return nil
		sel_shared := sel_registerName("sharedApplication")
		imp_shared := class_getMethodImplementation(object_getClass(id(cls_app)), sel_shared)
		if imp_shared == nil do return nil
		Get_App_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
		return (Get_App_Proc(imp_shared))(cls_app, sel_shared)
	}

	// _darwin_send_nil sends a one-argument selector with a nil argument.
	_darwin_send_nil :: proc(target: id, selector: cstring) {
		if target == nil do return
		sel := sel_registerName(selector)
		imp := class_getMethodImplementation(object_getClass(target), sel)
		if imp == nil do return
		Send_Nil_Proc :: #type proc "c" (target: id, sel: SEL, arg: id)
		(Send_Nil_Proc(imp))(target, sel, nil)
	}

	platform_darwin_bring_to_front :: proc(sdl_window: ^sdl3.Window) {
		if sdl_window == nil do return
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow != nil {
			_darwin_send_nil(nswindow, "makeKeyAndOrderFront:")
			// Restore SDL's content view as first responder (needed after native AppKit sheets like NSOpenPanel).
			cls_win := object_getClass(nswindow)
			sel_cv := sel_registerName("contentView")
			if imp_cv := class_getMethodImplementation(cls_win, sel_cv); imp_cv != nil {
				Get_View_Proc :: #type proc "c" (target: id, sel: SEL) -> id
				if cv := (Get_View_Proc(imp_cv))(nswindow, sel_cv); cv != nil {
					sel_fr := sel_registerName("makeFirstResponder:")
					if imp_fr := class_getMethodImplementation(cls_win, sel_fr); imp_fr != nil {
						Make_FR_Proc :: #type proc "c" (target: id, sel: SEL, resp: id) -> BOOL
						_ = (Make_FR_Proc(imp_fr))(nswindow, sel_fr, cv)
					}
				}
			}
		}

		app := _darwin_shared_app()
		if app == nil do return
		_darwin_send_nil(app, "unhide:")
		// macOS 14+ uses -[NSApplication activate] (activateIgnoringOtherApps: is deprecated).
		cls_app := object_getClass(app)
		sel_act := sel_registerName("activate")
		if imp_act := class_getMethodImplementation(cls_app, sel_act); imp_act != nil {
			Act_NoArg_Proc :: #type proc "c" (target: id, sel: SEL)
			(Act_NoArg_Proc(imp_act))(app, sel_act)
		} else {
			sel_activate := sel_registerName("activateIgnoringOtherApps:")
			if imp_activate := class_getMethodImplementation(cls_app, sel_activate); imp_activate != nil {
				Act_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
				(Act_Proc(imp_activate))(app, sel_activate, true)
			}
		}
	}

	// platform_darwin_hide_app hides the whole app ([NSApp hide:nil]); a Dock
	// click unhides it natively.
	platform_darwin_hide_app :: proc() {
		_darwin_send_nil(_darwin_shared_app(), "hide:")
	}

	_platform_configure_metal_layer :: proc(v: id, cf_top_left: rawptr, is_opaque: bool = false) {
		if v == nil do return
		cls_v := object_getClass(v)
		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		sel_layer := sel_registerName("layer")
		imp_layer := class_getMethodImplementation(cls_v, sel_layer)
		if imp_layer != nil {
			layer := (Get_Obj_Proc(imp_layer))(v, sel_layer)
			if layer != nil {
				cls_layer := object_getClass(layer)
				sel_set_gravity := sel_registerName("setContentsGravity:")
				if cf_top_left != nil {
					imp_set_gravity := class_getMethodImplementation(cls_layer, sel_set_gravity)
					if imp_set_gravity != nil {
						Set_Obj_Proc :: #type proc "c" (target: id, sel: SEL, obj: id)
						(Set_Obj_Proc(imp_set_gravity))(layer, sel_set_gravity, id(cf_top_left))
					}
				}

				sel_set_opaque := sel_registerName("setOpaque:")
				imp_set_opaque := class_getMethodImplementation(cls_layer, sel_set_opaque)
				if imp_set_opaque != nil {
					Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
					(Set_Bool_Proc(imp_set_opaque))(layer, sel_set_opaque, is_opaque)
				}

				sel_sublayers := sel_registerName("sublayers")
				imp_sublayers := class_getMethodImplementation(cls_layer, sel_sublayers)
				if imp_sublayers != nil {
					sublayers := (Get_Obj_Proc(imp_sublayers))(layer, sel_sublayers)
					if sublayers != nil {
						cls_arr := object_getClass(sublayers)
						sel_count := sel_registerName("count")
						sel_obj_at := sel_registerName("objectAtIndex:")
						imp_count := class_getMethodImplementation(cls_arr, sel_count)
						imp_obj_at := class_getMethodImplementation(cls_arr, sel_obj_at)
						if imp_count != nil && imp_obj_at != nil {
							Get_Count_Proc :: #type proc "c" (target: id, sel: SEL) -> uint
							Get_Obj_At_Proc :: #type proc "c" (target: id, sel: SEL, idx: uint) -> id
							cnt := (Get_Count_Proc(imp_count))(sublayers, sel_count)
							for i in 0..<cnt {
								sub_layer := (Get_Obj_At_Proc(imp_obj_at))(sublayers, sel_obj_at, i)
								if sub_layer != nil {
									cls_sub := object_getClass(sub_layer)
									if cf_top_left != nil {
										imp_sub_grav := class_getMethodImplementation(cls_sub, sel_set_gravity)
										if imp_sub_grav != nil {
											Set_Obj_Proc :: #type proc "c" (target: id, sel: SEL, obj: id)
											(Set_Obj_Proc(imp_sub_grav))(sub_layer, sel_set_gravity, id(cf_top_left))
										}
									}
									imp_sub_op := class_getMethodImplementation(cls_sub, sel_set_opaque)
									if imp_sub_op != nil {
										Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
										(Set_Bool_Proc(imp_sub_op))(sub_layer, sel_set_opaque, is_opaque)
									}
								}
							}
						}
					}
				}
			}
		}
		sel_subviews := sel_registerName("subviews")
		imp_subviews := class_getMethodImplementation(cls_v, sel_subviews)
		if imp_subviews != nil {
			subviews := (Get_Obj_Proc(imp_subviews))(v, sel_subviews)
			if subviews != nil {
				cls_arr := object_getClass(subviews)
				sel_count := sel_registerName("count")
				sel_obj_at := sel_registerName("objectAtIndex:")
				imp_count := class_getMethodImplementation(cls_arr, sel_count)
				imp_obj_at := class_getMethodImplementation(cls_arr, sel_obj_at)
				if imp_count != nil && imp_obj_at != nil {
					Get_Count_Proc :: #type proc "c" (target: id, sel: SEL) -> uint
					Get_Obj_At_Proc :: #type proc "c" (target: id, sel: SEL, idx: uint) -> id
					cnt := (Get_Count_Proc(imp_count))(subviews, sel_count)
					for i in 0..<cnt {
						sub := (Get_Obj_At_Proc(imp_obj_at))(subviews, sel_obj_at, i)
						_platform_configure_metal_layer(sub, cf_top_left, is_opaque)
					}
				}
			}
		}
	}

	platform_setup_metal_layer :: proc(sdl_window: ^sdl3.Window, is_opaque: bool = false) -> bool {
		if sdl_window == nil do return false
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil do return false
		cls_win := object_getClass(nswindow)

		sel_contentView := sel_registerName("contentView")
		imp_contentView := class_getMethodImplementation(cls_win, sel_contentView)
		if imp_contentView == nil do return false
		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		contentView := (Get_Obj_Proc(imp_contentView))(nswindow, sel_contentView)
		if contentView == nil do return false

		cf_top_left := CFStringCreateWithCString(nil, "topLeft", kCFStringEncodingUTF8)
		if cf_top_left != nil {
			defer CFRelease(cf_top_left)
		}

		_platform_configure_metal_layer(contentView, cf_top_left, is_opaque)
		return true
	}

	platform_setup_unified_titlebar :: proc(sdl_window: ^sdl3.Window) -> bool {
		if sdl_window == nil do return false
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil {
			cls_app := objc_getClass("NSApplication")
			if cls_app != nil {
				sel_shared := sel_registerName("sharedApplication")
				sel_key_win := sel_registerName("keyWindow")
				imp_shared := class_getMethodImplementation(object_getClass(id(cls_app)), sel_shared)
				if imp_shared != nil {
					Get_App_Proc :: #type proc "c" (cls: Class, sel: SEL) -> id
					app := (Get_App_Proc(imp_shared))(cls_app, sel_shared)
					if app != nil {
						imp_key_win := class_getMethodImplementation(object_getClass(app), sel_key_win)
						if imp_key_win != nil {
							Get_Win_Proc :: #type proc "c" (target: id, sel: SEL) -> id
							nswindow = (Get_Win_Proc(imp_key_win))(app, sel_key_win)
						}
					}
				}
			}
		}
		if nswindow == nil do return false

		cls_win := object_getClass(nswindow)

		// 1. styleMask |= NSWindowStyleMaskFullSizeContentView (1 << 15)
		sel_style_mask := sel_registerName("styleMask")
		sel_set_style_mask := sel_registerName("setStyleMask:")
		imp_style_mask := class_getMethodImplementation(cls_win, sel_style_mask)
		imp_set_style_mask := class_getMethodImplementation(cls_win, sel_set_style_mask)
		if imp_style_mask != nil && imp_set_style_mask != nil {
			Get_Mask_Proc :: #type proc "c" (target: id, sel: SEL) -> uint
			Set_Mask_Proc :: #type proc "c" (target: id, sel: SEL, mask: uint)
			current_mask := (Get_Mask_Proc(imp_style_mask))(nswindow, sel_style_mask)
			NS_WINDOW_FULLSCREEN: uint : 1 << 14
			if current_mask & NS_WINDOW_FULLSCREEN != 0 {
				return false
			}
			NSWindowStyleMaskFullSizeContentView: uint : 1 << 15
			if current_mask & NSWindowStyleMaskFullSizeContentView == 0 {
				new_mask := current_mask | NSWindowStyleMaskFullSizeContentView
				(Set_Mask_Proc(imp_set_style_mask))(nswindow, sel_set_style_mask, new_mask)
			}
		}

		// 2. titleVisibility = NSWindowTitleHidden (1)
		sel_set_title_vis := sel_registerName("setTitleVisibility:")
		imp_set_title_vis := class_getMethodImplementation(cls_win, sel_set_title_vis)
		if imp_set_title_vis != nil {
			Set_Title_Vis_Proc :: #type proc "c" (target: id, sel: SEL, vis: int)
			(Set_Title_Vis_Proc(imp_set_title_vis))(nswindow, sel_set_title_vis, 1)
		}

		// 3. titlebarAppearsTransparent = YES
		sel_set_transparent := sel_registerName("setTitlebarAppearsTransparent:")
		imp_set_transparent := class_getMethodImplementation(cls_win, sel_set_transparent)
		if imp_set_transparent != nil {
			Set_Transparent_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
			(Set_Transparent_Proc(imp_set_transparent))(nswindow, sel_set_transparent, true)
		}

		// Never drag the window from background/content views (only the top bar drags).
		sel_set_bg_move := sel_registerName("setMovableByWindowBackground:")
		if imp_bg_move := class_getMethodImplementation(cls_win, sel_set_bg_move); imp_bg_move != nil {
			Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
			(Set_Bool_Proc(imp_bg_move))(nswindow, sel_set_bg_move, false)
		}

		// 3b. Opt out of macOS Native Space Fullscreen so the green traffic light
		// zooms/tiles cleanly while Ctrl+Cmd+F owns non-native fullscreen with
		// fused traffic lights.
		sel_coll := sel_registerName("collectionBehavior")
		sel_set_coll := sel_registerName("setCollectionBehavior:")
		if imp_coll := class_getMethodImplementation(cls_win, sel_coll); imp_coll != nil {
			if imp_set_coll := class_getMethodImplementation(cls_win, sel_set_coll); imp_set_coll != nil {
				Get_Coll_Proc :: #type proc "c" (target: id, sel: SEL) -> uint
				Set_Coll_Proc :: #type proc "c" (target: id, sel: SEL, val: uint)
				cur_coll := (Get_Coll_Proc(imp_coll))(nswindow, sel_coll)
				new_coll := (cur_coll & ~(NS_WIN_COLL_FULLSCREEN_PRIMARY | NS_WIN_COLL_FULLSCREEN_AUXILIARY)) | NS_WIN_COLL_FULLSCREEN_NONE
				(Set_Coll_Proc(imp_set_coll))(nswindow, sel_set_coll, new_coll)
			}
		}

		// 4. An empty unified toolbar puts the traffic lights 26 pt below the window's top,
		// the middle of the app's 52 pt top bar (TOP_BAR_HEIGHT in src/app/term/theme.odin).
		// Reuse any existing toolbar (e.g. when returning from fullscreen) so AppKit
		// never creates duplicate traffic lights during the titlebar transition.
		existing_tb: id = nil
		sel_tb := sel_registerName("toolbar")
		if imp_tb := class_getMethodImplementation(cls_win, sel_tb); imp_tb != nil {
			Get_Tb_Proc :: #type proc "c" (target: id, sel: SEL) -> id
			existing_tb = (Get_Tb_Proc(imp_tb))(nswindow, sel_tb)
		}
		if existing_tb != nil {
			sel_set_vis := sel_registerName("setVisible:")
			if imp_vis := class_getMethodImplementation(object_getClass(existing_tb), sel_set_vis); imp_vis != nil {
				Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
				(Set_Bool_Proc(imp_vis))(existing_tb, sel_set_vis, true)
			}
			sel_set_style := sel_registerName("setToolbarStyle:")
			if imp_set_style := class_getMethodImplementation(cls_win, sel_set_style); imp_set_style != nil {
				Set_Style_Proc :: #type proc "c" (target: id, sel: SEL, style: int)
				(Set_Style_Proc(imp_set_style))(nswindow, sel_set_style, 3) // NSWindowToolbarStyleUnified
			}
		} else if cls_toolbar := objc_getClass("NSToolbar"); cls_toolbar != nil {
			sel_alloc := sel_registerName("alloc")
			sel_init := sel_registerName("initWithIdentifier:")
			imp_alloc := class_getMethodImplementation(object_getClass(id(cls_toolbar)), sel_alloc)
			if imp_alloc != nil {
				Get_Id_Proc :: #type proc "c" (target: id, sel: SEL) -> id
				tb := (Get_Id_Proc(imp_alloc))(id(cls_toolbar), sel_alloc)
				if tb != nil {
					cls_str := objc_getClass("NSString")
					sel_str := sel_registerName("stringWithUTF8String:")
					imp_str := class_getMethodImplementation(object_getClass(id(cls_str)), sel_str)
					Str_Proc :: #type proc "c" (cls: id, sel: SEL, str: cstring) -> id
					ident := (Str_Proc(imp_str))(id(cls_str), sel_str, "TermToolbar")

					imp_init := class_getMethodImplementation(object_getClass(tb), sel_init)
					if imp_init != nil {
						Init_Proc :: #type proc "c" (target: id, sel: SEL, id_str: id) -> id
						tb = (Init_Proc(imp_init))(tb, sel_init, ident)

						sel_shows_sep := sel_registerName("setShowsBaselineSeparator:")
						imp_shows_sep := class_getMethodImplementation(object_getClass(tb), sel_shows_sep)
						if imp_shows_sep != nil {
							Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
							(Set_Bool_Proc(imp_shows_sep))(tb, sel_shows_sep, false)
						}

						sel_set_tb := sel_registerName("setToolbar:")
						imp_set_tb := class_getMethodImplementation(cls_win, sel_set_tb)
						if imp_set_tb != nil {
							Set_Tb_Proc :: #type proc "c" (target: id, sel: SEL, toolbar: id)
							(Set_Tb_Proc(imp_set_tb))(nswindow, sel_set_tb, tb)

							sel_set_style := sel_registerName("setToolbarStyle:")
							imp_set_style := class_getMethodImplementation(cls_win, sel_set_style)
							if imp_set_style != nil {
								Set_Style_Proc :: #type proc "c" (target: id, sel: SEL, style: int)
								(Set_Style_Proc(imp_set_style))(nswindow, sel_set_style, 3) // NSWindowToolbarStyleUnified
							}
						}
					}
				}
			}
		}

		platform_setup_metal_layer(sdl_window)
		platform_set_resize_increments(sdl_window, 1.0, 1.0)
		platform_disable_system_titlebar_double_click()
		return true
	}

	// platform_set_resize_increments snaps live window resizing to exact cell
	// dimensions (macOS contentResizeIncrements), so windowed usage produces no
	// leftover fractional rows/columns. Passing <= 1.0 clamps to (1.0, 1.0)
	// (continuous single-pixel sizing) allowing the window to touch screen edges
	// during maximize without causing AppKit division-by-zero NaN crashes.
	platform_set_resize_increments :: proc(sdl_window: ^sdl3.Window, cell_w_points, cell_h_points: f32) -> bool {
		if sdl_window == nil do return false
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil do return false

		cls_win := object_getClass(nswindow)
		sel_set_inc := sel_registerName("setContentResizeIncrements:")
		imp_set_inc := class_getMethodImplementation(cls_win, sel_set_inc)
		if imp_set_inc == nil do return false

		inc_w := f64(max(1.0, cell_w_points))
		inc_h := f64(max(1.0, cell_h_points))

		Set_Increments_Proc :: #type proc "c" (target: id, sel: SEL, size: NSSize)
		(Set_Increments_Proc(imp_set_inc))(nswindow, sel_set_inc, NSSize{inc_w, inc_h})
		return true
	}

	platform_setup_window_vibrancy :: proc(sdl_window: ^sdl3.Window, enabled: bool) -> bool {
		if sdl_window == nil do return false
		props := sdl3.GetWindowProperties(sdl_window)
		nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if nswindow == nil do return false
		cls_win := object_getClass(nswindow)

		sel_set_opaque := sel_registerName("setOpaque:")
		imp_set_opaque := class_getMethodImplementation(cls_win, sel_set_opaque)
		if imp_set_opaque != nil {
			Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
			(Set_Bool_Proc(imp_set_opaque))(nswindow, sel_set_opaque, !enabled)
		}

		cls_nscolor := objc_getClass("NSColor")
		if cls_nscolor != nil {
			sel_clear_color := sel_registerName("clearColor")
			imp_clear_color := class_getMethodImplementation(object_getClass(id(cls_nscolor)), sel_clear_color)
			if imp_clear_color != nil {
				Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
				clear_color := (Get_Obj_Proc(imp_clear_color))(id(cls_nscolor), sel_clear_color)
				if clear_color != nil {
					sel_set_bg := sel_registerName("setBackgroundColor:")
					imp_set_bg := class_getMethodImplementation(cls_win, sel_set_bg)
					if imp_set_bg != nil {
						Set_Obj_Proc :: #type proc "c" (target: id, sel: SEL, obj: id)
						(Set_Obj_Proc(imp_set_bg))(nswindow, sel_set_bg, clear_color)
					}
				}
			}
		}

		sel_contentView := sel_registerName("contentView")
		imp_contentView := class_getMethodImplementation(cls_win, sel_contentView)
		if imp_contentView == nil do return false
		Get_Obj_Proc :: #type proc "c" (target: id, sel: SEL) -> id
		contentView := (Get_Obj_Proc(imp_contentView))(nswindow, sel_contentView)
		if contentView == nil do return false
		cls_cv := object_getClass(contentView)

		platform_setup_metal_layer(sdl_window, !enabled)

		cls_vev_base := objc_getClass("NSVisualEffectView")
		if cls_vev_base == nil do return false
		// Subclass NSVisualEffectView so mouseDownCanMoveWindow returns NO;
		// otherwise AppKit hijacks mouse-down drags inside the terminal pane to move the window.
		cls_vev := objc_getClass("TermVisualEffectView")
		if cls_vev == nil {
			_vev_no_move :: proc "c" (_self: id, _sel: SEL) -> BOOL { return false }
			if pair := objc_allocateClassPair(cls_vev_base, "TermVisualEffectView", 0); pair != nil {
				_ = class_addMethod(pair, sel_registerName("mouseDownCanMoveWindow"), rawptr(_vev_no_move), "B@:")
				objc_registerClassPair(pair)
				cls_vev = pair
			} else {
				cls_vev = cls_vev_base
			}
		}

		sel_subviews := sel_registerName("subviews")
		imp_subviews := class_getMethodImplementation(cls_cv, sel_subviews)
		if imp_subviews != nil {
			subviews := (Get_Obj_Proc(imp_subviews))(contentView, sel_subviews)
			if subviews != nil {
				cls_arr := object_getClass(subviews)
				sel_count := sel_registerName("count")
				sel_obj_at := sel_registerName("objectAtIndex:")
				imp_count := class_getMethodImplementation(cls_arr, sel_count)
				imp_obj_at := class_getMethodImplementation(cls_arr, sel_obj_at)
				if imp_count != nil && imp_obj_at != nil {
					Get_Count_Proc :: #type proc "c" (target: id, sel: SEL) -> uint
					Get_Obj_At_Proc :: #type proc "c" (target: id, sel: SEL, idx: uint) -> id
					cnt := (Get_Count_Proc(imp_count))(subviews, sel_count)
					for i in 0..<cnt {
						sub := (Get_Obj_At_Proc(imp_obj_at))(subviews, sel_obj_at, i)
						sub_cls := object_getClass(sub) if sub != nil else nil
						if sub != nil && (sub_cls == cls_vev || sub_cls == cls_vev_base) {
							sel_set_hidden := sel_registerName("setHidden:")
							imp_set_hidden := class_getMethodImplementation(sub_cls, sel_set_hidden)
							if imp_set_hidden != nil {
								Set_Bool_Proc :: #type proc "c" (target: id, sel: SEL, flag: BOOL)
								(Set_Bool_Proc(imp_set_hidden))(sub, sel_set_hidden, !enabled)
							}
							return true
						}
					}
				}
			}
		}

		if !enabled do return true

		sel_alloc := sel_registerName("alloc")
		imp_alloc := class_getMethodImplementation(object_getClass(id(cls_vev)), sel_alloc)
		if imp_alloc == nil do return false
		vev_alloc := (Get_Obj_Proc(imp_alloc))(id(cls_vev), sel_alloc)
		if vev_alloc == nil do return false

		sel_bounds := sel_registerName("bounds")
		imp_bounds := class_getMethodImplementation(cls_cv, sel_bounds)
		bounds: NSRect
		if imp_bounds != nil {
			Get_Rect_Proc :: #type proc "c" (target: id, sel: SEL) -> NSRect
			bounds = (Get_Rect_Proc(imp_bounds))(contentView, sel_bounds)
		}

		sel_initWithFrame := sel_registerName("initWithFrame:")
		imp_initWithFrame := class_getMethodImplementation(object_getClass(vev_alloc), sel_initWithFrame)
		if imp_initWithFrame == nil do return false
		Init_Frame_Proc :: #type proc "c" (target: id, sel: SEL, frame: NSRect) -> id
		vev := (Init_Frame_Proc(imp_initWithFrame))(vev_alloc, sel_initWithFrame, bounds)
		if vev == nil do return false

		cls_vev_inst := object_getClass(vev)

		// Semantic UnderWindowBackground (21) follows NSAppearance (Light Aqua / DarkAqua).
		sel_setMaterial := sel_registerName("setMaterial:")
		imp_setMaterial := class_getMethodImplementation(cls_vev_inst, sel_setMaterial)
		if imp_setMaterial != nil {
			Set_Int_Proc :: #type proc "c" (target: id, sel: SEL, val: int)
			(Set_Int_Proc(imp_setMaterial))(vev, sel_setMaterial, NS_VISUAL_EFFECT_MATERIAL_UNDER_WINDOW_BACKGROUND)
		}

		sel_setBlendingMode := sel_registerName("setBlendingMode:")
		imp_setBlendingMode := class_getMethodImplementation(cls_vev_inst, sel_setBlendingMode)
		if imp_setBlendingMode != nil {
			Set_Int_Proc :: #type proc "c" (target: id, sel: SEL, val: int)
			(Set_Int_Proc(imp_setBlendingMode))(vev, sel_setBlendingMode, NS_VISUAL_EFFECT_BLENDING_MODE_BEHIND_WINDOW)
		}

		sel_setState := sel_registerName("setState:")
		imp_setState := class_getMethodImplementation(cls_vev_inst, sel_setState)
		if imp_setState != nil {
			Set_Int_Proc :: #type proc "c" (target: id, sel: SEL, val: int)
			(Set_Int_Proc(imp_setState))(vev, sel_setState, NS_VISUAL_EFFECT_STATE_ACTIVE)
		}

		// AutoresizingMask: NSViewWidthSizable (2) | NSViewHeightSizable (16) = 18
		sel_setAutoresizingMask := sel_registerName("setAutoresizingMask:")
		imp_setAutoresizingMask := class_getMethodImplementation(cls_vev_inst, sel_setAutoresizingMask)
		if imp_setAutoresizingMask != nil {
			Set_Uint_Proc :: #type proc "c" (target: id, sel: SEL, val: uint)
			(Set_Uint_Proc(imp_setAutoresizingMask))(vev, sel_setAutoresizingMask, 18)
		}

		// Add subview positioned below all other views: NSWindowBelow = -1
		sel_addSubviewPositioned := sel_registerName("addSubview:positioned:relativeTo:")
		imp_addSubviewPositioned := class_getMethodImplementation(cls_cv, sel_addSubviewPositioned)
		if imp_addSubviewPositioned != nil {
			Add_Sub_Proc :: #type proc "c" (target: id, sel: SEL, view: id, pos: int, relativeTo: id)
			(Add_Sub_Proc(imp_addSubviewPositioned))(contentView, sel_addSubviewPositioned, vev, -1, nil)
		}

		return true
	}

	// platform_set_window_appearance binds macOS NSAppearance on the window and
	// NSApplication so vibrancy, traffic lights, context menus, and file panels
	// match Term's Dark/Light override (or follow macOS dynamically for .System).
	platform_set_window_appearance :: proc(sdl_window: ^sdl3.Window, appearance: Window_Appearance) {
		ns_appearance: id = nil
		if appearance != .System {
			name_cstr: cstring = "NSAppearanceNameAqua" if appearance == .Light else "NSAppearanceNameDarkAqua"
			cls_str := objc_getClass("NSString")
			cls_app := objc_getClass("NSAppearance")
			if cls_str != nil && cls_app != nil {
				sel_str := sel_registerName("stringWithUTF8String:")
				imp_str := class_getMethodImplementation(object_getClass(id(cls_str)), sel_str)
				sel_named := sel_registerName("appearanceNamed:")
				imp_named := class_getMethodImplementation(object_getClass(id(cls_app)), sel_named)
				if imp_str != nil && imp_named != nil {
					Str_Proc :: #type proc "c" (cls: id, sel: SEL, s: cstring) -> id
					Named_Proc :: #type proc "c" (cls: id, sel: SEL, name: id) -> id
					ns_name := (Str_Proc(imp_str))(id(cls_str), sel_str, name_cstr)
					if ns_name != nil {
						ns_appearance = (Named_Proc(imp_named))(id(cls_app), sel_named, ns_name)
					}
				}
			}
		}

		Set_App_Proc :: #type proc "c" (target: id, sel: SEL, app: id)
		sel_set_app := sel_registerName("setAppearance:")

		if sdl_window != nil {
			props := sdl3.GetWindowProperties(sdl_window)
			nswindow := id(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
			if nswindow != nil {
				if imp := class_getMethodImplementation(object_getClass(nswindow), sel_set_app); imp != nil {
					(Set_App_Proc(imp))(nswindow, sel_set_app, ns_appearance)
				}
			}
		}

		if app := _darwin_shared_app(); app != nil {
			if imp := class_getMethodImplementation(object_getClass(app), sel_set_app); imp != nil {
				(Set_App_Proc(imp))(app, sel_set_app, ns_appearance)
			}
		}
	}
}
