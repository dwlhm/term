package feature_session_core

import proto "../../../packages/session_wire"
// core_block_command extracts the command of the active running block, if any.
// Returns empty string if idle, in alt screen, or not an OSC 133 block.
// The result is sanitized up to 256 bytes UTF-8 without control characters.
core_block_command :: proc(s: ^Core_Session) -> string {
	if s == nil || !s.block.active || s.block.alt || s.block.source != .Osc133 {
		return ""
	}
	raw := string(s.block.cmd_buf[:s.block.cmd_len])
	n := proto.sanitize_command(s.block.cmd_out_buf[:], raw)
	return string(s.block.cmd_out_buf[:n])
}
