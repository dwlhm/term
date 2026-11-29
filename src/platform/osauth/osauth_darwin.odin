#+build darwin
package platform_osauth

// Graphical sessions: Security's SessionGetInfo (sessionHasGraphicAccess,
// AuthSession.h:94, SessionGetInfo:146) then LocalAuthentication policy 2.
// The reply block follows the IMP + typed-proc pattern in window/menu_darwin;
// objc_msgSend must not be declared again here.

import "base:intrinsics"
import "core:c"
import "core:strings"
import "core:sys/posix"

foreign import libobjc "system:objc"
foreign import Security "system:Security.framework"
foreign import CoreFoundation "system:CoreFoundation.framework"
foreign import dispatch "system:System.framework"
@(require) foreign import LocalAuth "system:LocalAuthentication.framework"
foreign import libc "system:System.framework"

@(default_calling_convention = "c")
foreign libobjc {
	objc_getClass :: proc(name: cstring) -> rawptr ---
	object_getClass :: proc(obj: rawptr) -> rawptr ---
	sel_registerName :: proc(name: cstring) -> rawptr ---
	class_getMethodImplementation :: proc(cls: rawptr, name: rawptr) -> rawptr ---
}

@(default_calling_convention = "c")
foreign Security {
	SessionGetInfo :: proc(session: c.uint, id: ^c.uint, attrs: ^c.uint) -> c.int ---
}

@(default_calling_convention = "c")
foreign CoreFoundation {
	CFStringCreateWithCString :: proc(alloc: rawptr, text: cstring, encoding: c.uint) -> rawptr ---
	CFRelease :: proc(obj: rawptr) ---
}

@(default_calling_convention = "c")
foreign dispatch {
	dispatch_semaphore_create :: proc(value: c.long) -> rawptr ---
	dispatch_semaphore_signal :: proc(sem: rawptr) -> c.long ---
	dispatch_semaphore_wait :: proc(sem: rawptr, deadline: u64) -> c.long ---
	dispatch_time :: proc(at: u64, delta: i64) -> u64 ---
	dispatch_release :: proc(obj: rawptr) ---
}

_ID :: distinct rawptr
_SEL :: distinct rawptr
Send0 :: #type proc "c" (target: rawptr, sel: _SEL) -> _ID
Can_Policy :: #type proc "c" (ctx: _ID, sel: _SEL, policy: c.int, err: ^_ID) -> bool
Evaluate :: #type proc "c" (ctx: _ID, sel: _SEL, policy: c.int, reason: _ID, reply: rawptr)
Reply_Fn :: #type proc "c" (block: rawptr, ok: bool, err: _ID)
Reply_Descriptor :: struct { reserved, size: uint }
Reply_Block :: struct {
	isa:        rawptr,
	flags:      u32,
	reserved:   u32,
	invoke:     Reply_Fn,
	descriptor: ^Reply_Descriptor,
}

POLICY_DEVICE_OWNER :: 2
SESSION_HAS_GRAPHIC_ACCESS :: 0x10
TOUCH_TIMEOUT_NS :: 120 * 1_000_000_000
_AUTH_SERVICE :: "checkpw"

_reply_ok:   i32
_reply_sem:  uintptr

_gui_session :: proc() -> bool {
	attrs: c.uint
	status := SessionGetInfo(c.uint(max(c.uint)), nil, &attrs)
	return status == 0 && attrs & SESSION_HAS_GRAPHIC_ACCESS != 0
}

_touch_reply :: proc "c" (block: rawptr, ok: bool, err: _ID) {
	_ = block
	_ = err
	intrinsics.atomic_store(&_reply_ok, 1 if ok else 0)
	sem := intrinsics.atomic_load(&_reply_sem)
	if sem != 0 do _ = dispatch_semaphore_signal(rawptr(sem))
}

_ask_touchid :: proc(reason: string) -> (Auth_Method, Auth_Error) {
	cls := objc_getClass("LAContext")
	if cls == nil do return .None, .Unavailable
	ctx := _objc_new(cls)
	if ctx == nil do return .None, .Unavailable
	can_sel := sel_registerName("canEvaluatePolicy:error:")
	err: _ID
	can := (Can_Policy(class_getMethodImplementation(cls, can_sel)))(ctx, _SEL(can_sel), POLICY_DEVICE_OWNER, &err)
	if !can do return .None, .Unavailable
	text := strings.clone_to_cstring(reason, context.temp_allocator)
	cf := CFStringCreateWithCString(nil, text, 0x08000100) // kCFStringEncodingUTF8
	if cf == nil do return .None, .Failed
	defer CFRelease(cf)
	sem := dispatch_semaphore_create(0)
	if sem == nil do return .None, .Failed
	defer dispatch_release(sem)
	intrinsics.atomic_store(&_reply_ok, 0)
	intrinsics.atomic_store(&_reply_sem, uintptr(sem))
	defer intrinsics.atomic_store(&_reply_sem, 0)
	desc := Reply_Descriptor{0, size_of(Reply_Block)}
	block := Reply_Block{
		isa     = objc_getClass("__NSGlobalBlock__"),
		flags   = 1 << 28,
		invoke  = _touch_reply,
		descriptor = &desc,
	}
	sel := sel_registerName("evaluatePolicy:localizedReason:reply:")
	(Evaluate(class_getMethodImplementation(cls, sel)))(ctx, _SEL(sel), POLICY_DEVICE_OWNER, _ID(cf), rawptr(&block))
	if dispatch_semaphore_wait(sem, dispatch_time(0, TOUCH_TIMEOUT_NS)) != 0 do return .None, .Cancelled
	if intrinsics.atomic_load(&_reply_ok) != 0 do return .Touch_Id, .None
	return .None, .Failed
}

_objc_new :: proc(cls: rawptr) -> _ID {
	meta := object_getClass(cls)
	alloc_sel := sel_registerName("alloc")
	obj := (Send0(class_getMethodImplementation(meta, alloc_sel)))(cls, _SEL(alloc_sel))
	init_sel := sel_registerName("init")
	return (Send0(class_getMethodImplementation(cls, init_sel)))(rawptr(obj), _SEL(init_sel))
}

Passwd :: struct {
	pw_name:   cstring,
	pw_passwd: cstring,
	pw_uid:    c.uint,
	pw_gid:    c.uint,
	pw_change: c.long,
	pw_class:  cstring,
	pw_gecos:  cstring,
	pw_dir:    cstring,
	pw_shell:  cstring,
	pw_expire: c.long,
}

@(default_calling_convention = "c")
foreign libc {
	getpwuid :: proc(uid: c.uint) -> ^Passwd ---
}

_pam_user :: proc() -> string {
	pw := getpwuid(c.uint(posix.getuid()))
	if pw == nil || pw.pw_name == nil do return ""
	return string(pw.pw_name)
}
