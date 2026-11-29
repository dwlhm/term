#+build linux
package platform_osauth

// polkit asks a different question (an administrator's right, not this
// account's password), so it is not a substitute here: Unverified, not a
// Touch ID fallback. PAM with the `login` service is the only Linux path.

import "core:c"
import "core:sys/posix"

foreign import libc "system:c"

Passwd :: struct {
	pw_name:   cstring,
	pw_passwd: cstring,
	pw_uid:    c.uint,
	pw_gid:    c.uint,
	pw_gecos:  cstring,
	pw_dir:    cstring,
	pw_shell:  cstring,
}

@(default_calling_convention = "c")
foreign libc {
	getpwuid :: proc(uid: c.uint) -> ^Passwd ---
}

_AUTH_SERVICE :: "login"

_gui_session :: proc() -> bool { return false }

_ask_touchid :: proc(reason: string) -> (Auth_Method, Auth_Error) {
	_ = reason
	return .None, .Unavailable
}

_pam_user :: proc() -> string {
	pw := getpwuid(c.uint(posix.getuid()))
	if pw == nil || pw.pw_name == nil do return ""
	return string(pw.pw_name)
}
