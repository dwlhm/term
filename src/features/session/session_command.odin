package feature_session

session_set_command :: proc(sess: ^Terminal_Session, cmd: string) {
	if sess == nil do return
	sess.command_len = copy(sess.command_buf[:], cmd)
}

session_command :: proc(sess: ^Terminal_Session) -> string {
	if sess == nil do return ""
	return string(sess.command_buf[:sess.command_len])
}
